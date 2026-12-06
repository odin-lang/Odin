#+build linux
#+private file
package nbio

import "base:intrinsics"

import "core:container/pool"
import "core:container/queue"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sys/linux"
import "core:sys/linux/uring"
import "core:time"

@(private="package")
Uring_Event_Loop :: struct {
	ring:      uring.Ring,
	// Ready to be submitted to kernel, if kernel is full.
	unqueued:  queue.Queue(^Operation),
	// Ready to run callbacks, mainly next tick, some other ops that error outside the kernel.
	completed: queue.Queue(^Operation),
	wake:      ^Operation,
}

@(private="package")
Uring_Operation :: struct {
	removal: ^Operation,
	sqe:     ^linux.IO_Uring_SQE,
	expires: linux.Time_Spec,
}

// The size of the IO Uring queues.
QUEUE_SIZE :: #config(ODIN_NBIO_QUEUE_SIZE, 2048)
#assert(QUEUE_SIZE <= uring.MAX_ENTRIES)

REMOVED :: rawptr(max(uintptr)-1)

@(private="package")
uring_init :: proc(l: ^Event_Loop, alloc: mem.Allocator) -> (err: General_Error) {
	params := uring.DEFAULT_PARAMS
	params.flags += {.SUBMIT_ALL, .SINGLE_ISSUER, .DEFER_TASKRUN}

	uerr := uring.init(&l.uring.ring, &params, QUEUE_SIZE)
	if uerr == .EINVAL {
		params = uring.DEFAULT_PARAMS
		params.flags += {.SUBMIT_ALL, .COOP_TASKRUN, .SINGLE_ISSUER}
		uerr = uring.init(&l.uring.ring, &params, QUEUE_SIZE)
	}
	used_bare_tier := false
	if uerr == .EINVAL {
		params = uring.DEFAULT_PARAMS
		uerr = uring.init(&l.uring.ring, &params, QUEUE_SIZE)
		used_bare_tier = (uerr == nil)
	}
	if uerr != nil {
		err = General_Error(uerr)
		return
	}
	defer if err != nil { uring.destroy(&l.uring.ring) }

	// On the bare tier (Linux 5.15-5.19), verify EXT_ARG (5.11+) and IORING_TIMEOUT_REALTIME (5.15+)
	// so older kernels (< 5.15) fail cleanly to epoll instead of failing at runtime.
	if used_bare_tier {
		if .EXT_ARG not_in l.uring.ring.features || !probe_realtime_timeout(&l.uring.ring) {
			err = .Unsupported
			return
		}
	}

	if perr := queue.init(&l.uring.unqueued, allocator = alloc); perr != nil {
		err = .Allocation_Failed
		return
	}
	defer if err != nil { queue.destroy(&l.uring.unqueued) }

	if perr := queue.init(&l.uring.completed, allocator = alloc); perr != nil {
		err = .Allocation_Failed
		return
	}
	defer if err != nil { queue.destroy(&l.uring.completed) }

	set_up_wake_up(l) or_return

	return

	probe_realtime_timeout :: proc(ring: ^uring.Ring) -> bool {
		ts: linux.Time_Spec
		if _, ok := uring.timeout(ring, 1, &ts, 0, {.ABS, .REALTIME}); !ok {
			return false
		}
		for {
			_, serr := uring.submit(ring, 1)
			if serr == .EINTR {
				continue
			}
			if serr != nil {
				return false
			}
			break
		}
		cqes: [1]linux.IO_Uring_CQE = ---
		for {
			n, cerr := uring.copy_cqes(ring, cqes[:], 1)
			if cerr == .EINTR {
				continue
			}
			if cerr != nil || n == 0 {
				return false
			}
			if cqes[0].res < 0 && linux.Errno(-cqes[0].res) != .ETIME {
				return false
			}
			return true
		}
	}

	set_up_wake_up :: proc(l: ^Event_Loop) -> General_Error {
		wakefd, wakefd_err := linux.eventfd(0, {.CLOEXEC, .NONBLOCK})
		if wakefd_err != nil {
			return General_Error(wakefd_err)
		}

		op, alloc_err := new(Operation, l.allocator)
		if alloc_err != nil {
			linux.close(wakefd)
			return .Allocation_Failed
		}

		l.wake_fd               = wakefd
		l.uring.wake            = op
		l.uring.wake.detached   = true
		l.uring.wake.l          = l
		l.uring.wake.type       = .Read
		l.uring.wake.cb         = wake_up_callback
		l.uring.wake.read.handle = wakefd
		l.uring.wake.read.buf   = ([^]byte)(&l.uring.wake.user_data)[:8]
		uring_exec(l.uring.wake)

		return nil
	}

	wake_up_callback :: proc(op: ^Operation) {
		assert(op.type == .Read)
		assert(op == op.l.uring.wake)
		assert(op.read.err == nil)
		assert(op.read.read == 8)
		value := intrinsics.unaligned_load((^u64)(&op.user_data))
		assert(value > 0)
		debug(int(value), "wake_up calls handled")

		op.read.read = 0
		op.user_data = {}
		uring_exec(op)
	}
}

@(private="package")
uring_destroy :: proc(l: ^Event_Loop) {
	linux.close(l.wake_fd)
	free(l.uring.wake, l.allocator)

	queue.destroy(&l.uring.unqueued)
	queue.destroy(&l.uring.completed)
	uring.destroy(&l.uring.ring)
}

@(private="package")
uring_tick :: proc(l: ^Event_Loop, timeout: time.Duration) -> General_Error {
	debug("tick")

	// Execute completed operations, mostly next tick ops, also some other ops that may error before
	// adding it to the Uring.
	n := queue.len(l.uring.completed)
	if n > 0 {
		l.now = time.now()
		for _ in 0 ..< n {
			completed := queue.pop_front(&l.uring.completed)
			if completed._impl.uring.removal == nil {
				completed.cb(completed)
			} else if completed._impl.uring.removal != (^Operation)(REMOVED) {
				completed._impl.uring.removal._remove.target = nil
			}
			recycle(completed)
		}

		if pool.num_outstanding(&l.operation_pool) == 0 { return nil }
	}

	submit_timeout := timeout
	if n > 0 || queue.len(l.uring.completed) > 0 {
		submit_timeout = 0
	}

	err := _flush_submissions(l, submit_timeout)
	if err != nil { return General_Error(err) }

	l.now = time.now()

	err = _flush_completions(l, false)
	if err != nil { return General_Error(err) }

	return nil

	_flush_completions :: proc(l: ^Event_Loop, wait: bool) -> linux.Errno {
		wait := wait
		cqes: [128]linux.IO_Uring_CQE = ---
		for {
			completed, err := uring.copy_cqes(&l.uring.ring, cqes[:], 1 if wait else 0)
			if err == .EINTR {
				continue
			} else if err != nil {
				return err
			}

			_flush_unqueued(l)

			if completed > 0 {
				debug(int(completed), "operations returned from uring")
			}

			for cqe in cqes[:completed] {
				assert(cqe.user_data != 0)
				op, is_timeout := unpack_operation(cqe.user_data)
				if is_timeout {
					link_timeout_callback(op, cqe.res)
				} else {
					handle_completed(op, cqe.res)
				}
			}

			if completed < len(cqes) && !uring.cq_ring_needs_flush(&l.uring.ring) { break }

			debug("more events ready than our results buffer handles, getting more")
			wait = false
		}

		return nil
	}

	_flush_submissions :: proc(l: ^Event_Loop, timeout: time.Duration) -> linux.Errno {
		if timeout == 0 && uring.sq_ready(&l.uring.ring) == 0 && !uring.cq_ring_needs_flush(&l.uring.ring) {
			return nil
		}

		for {
			ts: linux.Time_Spec
			ts.time_nsec = uint(timeout)
			_, err := uring.submit(&l.uring.ring, 0 if timeout == 0 else 1, nil if timeout <= 0 else &ts)
			#partial switch err {
			case .NONE, .ETIME:
			case .EINTR:
				debug("uring interrupted")
				continue
			case .ENOMEM:
				// It's full, wait for at least one operation to complete and try again.
				warn("could not flush submissions, ENOMEM, waiting for operations to complete before continuing")
				ferr := _flush_completions(l, true)
				if ferr != nil { return ferr }
				continue
			case:
				return err
			}

			break
		}

		return nil
	}

	_flush_unqueued :: proc(l: ^Event_Loop) {
		n := queue.len(l.uring.unqueued)
		for _ in 0..<n {
			unqueued := queue.pop_front(&l.uring.unqueued)

			if unqueued._impl.uring.removal != nil {
				debug(unqueued.type, "was removed and has not been on the ring yet")
				handle_completed(unqueued, -i32(linux.Errno.ECANCELED))
				continue
			} else if unqueued.type == ._Remove {
				if unqueued._remove.target == nil {
					// If the removal was set to nil by the branch above, we don't need to do anything.
					debug("removal target was nil, skipping remove")
					recycle(unqueued)
					continue
				} else {
					debug("removal was added to ring later")
					enqueue(unqueued, uring.async_cancel(
						&unqueued.l.uring.ring,
						u64(uintptr(unqueued._remove.target)),
						u64(uintptr(unqueued)),
					))
					continue
				}
			}
			uring_exec(unqueued)
		}
	}
}

@(private="package")
uring_exec :: proc(op: ^Operation) {
	assert(op.l == &_tls_event_loop)
	switch op.type {
	case .Accept:        accept_exec(op)
	case .Dial:          dial_exec(op)
	case .Read:          read_exec(op)
	case .Write:         write_exec(op)
	case .Recv:          recv_exec(op)
	case .Send:          send_exec(op)
	case .Poll:          poll_exec(op)
	case .Close:         close_exec(op)
	case .Timeout:       timeout_exec(op)
	case .Send_File:     sendfile_exec(op)
	case .Open:          open_exec(op)
	case .Stat:          stat_exec(op)
	case ._Splice:
		// This is only reachable when the queue was full the last tick.
		// And if that's the case, it would still be full for the real sendfile (splice B) and will be enqueued there.
		// So it is safe to do nothing here.
	case ._Remove:       unreachable()
	case ._Link_Timeout: unreachable()
	case .None:          unreachable()
	}
}

@(private="package")
uring_remove :: proc(target: ^Operation) {
	target := target
	assert(target != nil)

	if target._impl.uring.removal != nil {
		return
	}

	// If `sendfile` is waiting on its helper `stat` or `poll` op, `target` itself is not in the
	// ring; cancel the child op and tear down `target` directly instead of spinning on ENOENT.
	if target.type == .Send_File && target.sendfile._impl.child != nil {
		target._impl.uring.removal = (^Operation)(REMOVED)
		child := target.sendfile._impl.child
		target.sendfile._impl.child = nil
		uring_remove(child)
		sendfile_cleanup(target)
		recycle(target)
		return
	}

	// If the op is in `completed` or `unqueued` (not submitted to the ring), no cancel SQE is needed.
	if target._impl.uring.sqe == nil {
		target._impl.uring.removal = (^Operation)(REMOVED)
		return
	}

	op := _prep(target.l, proc(_: ^Operation) {}, ._Remove)
	op._remove.target = target

	target._impl.uring.removal = op

	enqueue(op, uring.async_cancel(
		&op.l.uring.ring,
		u64(uintptr(target)),
		u64(uintptr(op)),
	))
}

handle_completed :: proc(op: ^Operation, res: i32) {
	debug("handling", op.type, "result", int(res))

	switch op.type {
	case .Accept:
		accept_callback(op, res)
	case .Dial:
		dial_callback(op, res)
	case .Timeout:
		timeout_callback(op, res)
	case .Write:
		if !write_callback(op, res) { return }
	case .Read:
		if !read_callback(op, res) { return }
	case .Close:
		close_callback(op, res)
	case .Poll:
		poll_callback(op, res)
	case .Send:
		if !send_callback(op, res) { return }
		maybe_callback(op)
		bufs_delete(&op.send._impl.bufs, op.send.bufs, op.l.allocator)
		recycle(op)
		return
	case .Recv:
		if !recv_callback(op, res) { return }
		maybe_callback(op)
		bufs_delete(&op.recv._impl.bufs, op.recv.bufs, op.l.allocator)
		recycle(op)
		return
	case .Open:
		open_callback(op, res)
	case .Stat:
		stat_callback(op, res)
	case .Send_File:
		if !sendfile_callback(op, res) { return }
	case ._Splice:
		if !splice_callback(op, res) { return }
	case ._Remove:
		if !remove_callback(op, res) { return }
	case ._Link_Timeout:
		unreachable()
	case .None:
		fallthrough
	case:
		panic("corrupted operation")
	}

	maybe_callback(op)
	recycle(op)

	maybe_callback :: proc(op: ^Operation) {
		if op._impl.uring.removal == nil {
			debug("done, calling back", op.type)
			op.cb(op)
		} else if op._impl.uring.removal == (^Operation)(REMOVED) {
			debug("done but was cancelled by remove", op.type)
		} else {
			debug("done but has removal pending", op.type)
			// If the remove callback sees their target is nil, they know it is done already.
			op._impl.uring.removal._remove.target = nil
		}
	}
}

enqueue :: proc(op: ^Operation, sqe: ^linux.IO_Uring_SQE, ok: bool) {
	assert(uintptr(op) & LINK_TIMEOUT_MASK == 0)
	debug("enqueue", op.type)
	if !ok {
		op._impl.uring.sqe = nil
		warn("queueing for next tick because the ring is full, queue size may need increasing")
		pok, _ := queue.push_back(&op.l.uring.unqueued, op)
		ensure(pok, "unqueued queue allocation failure")
		return
	}

	op._impl.uring.sqe = sqe
}

LINK_TIMEOUT_MASK :: 1

link_timeout :: proc(target: ^Operation, expires: time.Time) {
	if expires == {} {
		return
	}

	// If the last op was queued because kernel is full, return.
	if target._impl.uring.sqe == nil {
		assert(queue.len(target.l.uring.unqueued) > 0 && queue.back_ptr(&target.l.uring.unqueued)^ == target)
		return
	}

	target._impl.uring.sqe.flags += {.IO_LINK}
	target._impl.uring.expires = ns_to_time_spec(expires._nsec)

	// Tag the pointer as a timeout.
	p := uintptr(target)
	assert(p & LINK_TIMEOUT_MASK == 0)
	p |= LINK_TIMEOUT_MASK

	_, ok := uring.link_timeout(
		&target.l.uring.ring,
		u64(p),
		&target._impl.uring.expires,
		{.ABS, .REALTIME},
	)
	// If the target wasn't queued, the link timeout should not need to be queued, because uring
	// leaves one spot specifically for a link.
	assert(ok)
}

link_timeout_callback :: proc(op: ^Operation, res: i32) {
	err := linux.Errno(-res)
	if err != nil && err != .ETIME && err != .ECANCELED && err != .EALREADY && err != .ENOENT {
		panic("unexpected nbio.link_timeout() error")
	}
}

unpack_operation :: #force_inline proc(user_data: u64) -> (op: ^Operation, timed_out: bool) {
	p := uintptr(user_data)
	return (^Operation)(p &~ LINK_TIMEOUT_MASK), bool(p & LINK_TIMEOUT_MASK)
}

@(require_results)
remove_callback :: proc(op: ^Operation, res: i32) -> bool {
	assert(op.type == ._Remove)
	err := linux.Errno(-res)

	target := op._remove.target
	if target == nil {
		debug("remove target nil, already handled")
		return true
	}

	assert(target.type != .None)
	assert(target._impl.uring.removal == op)

	if err == .ENOENT {
		debug("remove ENOENT, trying again")

		enqueue(op, uring.async_cancel(
			&op.l.uring.ring,
			u64(uintptr(target)),
			u64(uintptr(op)),
		))

		return false
	} else if err == .EALREADY {
		debug("remove is accepted and will be tried")
	} else if err != nil {
		assert(false, "unexpected nbio.remove() error")
	}

	// Set to sentinel so nothing references the operation that will be reused.
	target._impl.uring.removal = (^Operation)(REMOVED)
	return true
}

accept_exec :: proc(op: ^Operation) {
	assert(op.type == .Accept)
	op.accept._impl.sockaddr_len = size_of(op.accept._impl.sockaddr)
	enqueue(op, uring.accept(
		&op.l.uring.ring,
		u64(uintptr(op)),
		linux.Fd(op.accept.socket),
		&op.accept._impl.sockaddr,
		&op.accept._impl.sockaddr_len,
		{.NONBLOCK},
	))
	link_timeout(op, op.accept.expires)
}

accept_callback :: proc(op: ^Operation, res: i32) {
	assert(op.type == .Accept)
	if res < 0 {
		errno := linux.Errno(-res)
		#partial switch errno {
		case .ECANCELED:
			op.accept.err = .Timeout
		case:
			op.accept.err = net._accept_error(errno)
		}

		return
	}

	op.accept.client = TCP_Socket(res)
	op.accept.client_endpoint = sockaddr_to_endpoint(&op.accept._impl.sockaddr)
}

dial_exec :: proc(op: ^Operation) {
	assert(op.type == .Dial)
	if !op.dial._impl.has_socket {
		if op.dial.endpoint.port == 0 {
			op.dial.err = .Port_Required
			pok, _ := queue.push_back(&op.l.uring.completed, op)
			ensure(pok, "completed queue allocation failure")
			return
		}

		sock, err := create_socket(net.family_from_endpoint(op.dial.endpoint), .TCP)
		if err != nil {
			op.dial.err = err
			pok, _ := queue.push_back(&op.l.uring.completed, op)
			ensure(pok, "completed queue allocation failure")
			return
		}

		op.dial.socket = sock.(TCP_Socket)
		op.dial._impl.has_socket = true
		op.dial._impl.sockaddr = endpoint_to_sockaddr(linux.Sock_Addr_Any, op.dial.endpoint)
	}

	enqueue(op, uring.connect(
		&op.l.uring.ring,
		u64(uintptr(op)),
		linux.Fd(op.dial.socket),
		&op.dial._impl.sockaddr,
	))
	link_timeout(op, op.dial.expires)
}

dial_callback :: proc(op: ^Operation, res: i32) {
	assert(op.type == .Dial)
	errno := linux.Errno(-res)
	if errno != nil {
		#partial switch errno {
		case .ECANCELED:
			op.dial.err = Dial_Error.Timeout
		case:
			op.dial.err = net._dial_error(errno)
		}
		close(op.dial.socket)
	}
}

timeout_exec :: proc(op: ^Operation) {
	assert(op.type == .Timeout)
	if op.timeout.duration <= 0 {
		pok, _ := queue.push_back(&op.l.uring.completed, op)
		ensure(pok, "completed queue allocation failure")
		return
	}

	expires := time.time_add(op.l.now, op.timeout.duration)
	op.timeout._impl.expires = ns_to_time_spec(expires._nsec)

	enqueue(op, uring.timeout(
		&op.l.uring.ring,
		u64(uintptr(op)),
		&op.timeout._impl.expires,
		0,
		{.ABS, .REALTIME},
	))
}

timeout_callback :: proc(op: ^Operation, res: i32) {
	if res < 0 {
		errno := linux.Errno(-res)
		#partial switch errno {
		case .ETIME, .ECANCELED: // OK.
		case:
			debug("unexpected timeout error:", int(errno))
			panic("unexpected timeout error")
		}
	}
}

close_exec :: proc(op: ^Operation) {
	assert(op.type == .Close)

	fd, ok := closable_to_fd(op.close.subject)
	if !ok {
		op.close.err = .Invalid_Argument
		pok, _ := queue.push_back(&op.l.uring.completed, op)
		ensure(pok, "completed queue allocation failure")
		return
	}

	enqueue(op, uring.close(
		&op.l.uring.ring,
		u64(uintptr(op)),
		fd,
	))
}

close_callback :: proc(op: ^Operation, res: i32) {
	assert(op.type == .Close)
	op.close.err = FS_Error(linux.Errno(-res))
}

recv_exec :: proc(op: ^Operation) {
	assert(op.type == .Recv)

	if op.recv.err != nil {
		pok, _ := queue.push_back(&op.l.uring.completed, op)
		ensure(pok, "completed queue allocation failure")
		return
	}

	bufs, _ := bufs_to_process(&op.recv._impl.bufs, op.recv.bufs, op.recv.received)

	switch socket in op.recv.socket {
	case TCP_Socket:
		if len(bufs) == 1 {
			enqueue(op, uring.recv(
				&op.l.uring.ring,
				u64(uintptr(op)),
				linux.Fd(socket),
				bufs[0],
				{.NOSIGNAL},
			))
		} else {
			op.recv._impl.msghdr.iov = transmute([]linux.IO_Vec)bufs
			enqueue(op, uring.recvmsg(
				&op.l.uring.ring,
				u64(uintptr(op)),
				linux.Fd(socket),
				&op.recv._impl.msghdr,
				{.NOSIGNAL},
			))
		}
	case UDP_Socket:
		op.recv._impl.msghdr.iov     = transmute([]linux.IO_Vec)bufs
		op.recv._impl.msghdr.name    = &op.recv._impl.addr_out
		op.recv._impl.msghdr.namelen = size_of(op.recv._impl.addr_out)
		enqueue(op, uring.recvmsg(
			&op.l.uring.ring,
			u64(uintptr(op)),
			linux.Fd(socket),
			&op.recv._impl.msghdr,
			{.NOSIGNAL},
		))
	}
	link_timeout(op, op.recv.expires)
}

@(require_results)
recv_callback :: proc(op: ^Operation, res: i32) -> bool {
	assert(op.type == .Recv)

	if res < 0 {
		errno := linux.Errno(-res)
		switch sock in op.recv.socket {
		case TCP_Socket:
			#partial switch errno {
			case .ECANCELED:
				op.recv.err = TCP_Recv_Error.Timeout
			case:
				op.recv.err = net._tcp_recv_error(errno)
			}
		case UDP_Socket:
			#partial switch errno {
			case .ECANCELED:
				op.recv.err = UDP_Recv_Error.Timeout
			case:
				op.recv.err = net._udp_recv_error(errno)
			}
		}

		return true
	}

	op.recv.received += int(res)

	switch sock in op.recv.socket {
	case TCP_Socket:
		if res == 0 {
			// Connection closed.
			return true
		}

		if op.recv.all {
			total: int
			for buf in op.recv.bufs {
				total += len(buf)
			}

			if op.recv.received < total {
				recv_exec(op)
				return false
			}
		}

	case UDP_Socket:
		op.recv.source = sockaddr_to_endpoint(&op.recv._impl.addr_out)
	}

	return true
}

send_exec :: proc(op: ^Operation) {
	assert(op.type == .Send)

	if op.send.err != nil {
		pok, _ := queue.push_back(&op.l.uring.completed, op)
		ensure(pok, "completed queue allocation failure")
		return
	}

	bufs, _ := bufs_to_process(&op.send._impl.bufs, op.send.bufs, op.send.sent)

	switch socket in op.send.socket {
	case TCP_Socket:
		if len(bufs) == 1 {
			enqueue(op, uring.send(
				&op.l.uring.ring,
				u64(uintptr(op)),
				linux.Fd(socket),
				bufs[0],
				{.NOSIGNAL},
			))
		} else {
			op.send._impl.msghdr.iov = transmute([]linux.IO_Vec)bufs
			enqueue(op, uring.sendmsg(
				&op.l.uring.ring,
				u64(uintptr(op)),
				linux.Fd(socket),
				&op.send._impl.msghdr,
				{.NOSIGNAL},
			))
		}
	case UDP_Socket:
		op.send._impl.msghdr.iov     = transmute([]linux.IO_Vec)bufs
		op.send._impl.endpoint       = endpoint_to_sockaddr(Sock_Addr_Ip, op.send.endpoint)
		op.send._impl.msghdr.name    = &op.send._impl.endpoint
		op.send._impl.msghdr.namelen = size_of(op.send._impl.endpoint)
		enqueue(op, uring.sendmsg(
			&op.l.uring.ring,
			u64(uintptr(op)),
			linux.Fd(socket),
			&op.send._impl.msghdr,
			{.NOSIGNAL},
		))
	}
	link_timeout(op, op.send.expires)
}

@(require_results)
send_callback :: proc(op: ^Operation, res: i32) -> bool {
	assert(op.type == .Send)
	if res < 0 {
		errno := linux.Errno(-res)
		switch sock in op.send.socket {
		case TCP_Socket:
			#partial switch errno {
			case .ECANCELED:
				op.send.err = TCP_Send_Error.Timeout
			case:
				op.send.err = net._tcp_send_error(errno)
			}
		case UDP_Socket:
			#partial switch errno {
			case .ECANCELED:
				op.send.err = UDP_Send_Error.Timeout
			case:
				op.send.err = net._udp_send_error(errno)
			}
		case: panic("corrupted socket")
		}

		return true
	}

	op.send.sent += int(res)

	if op.send.all {
		total: int
		for buf in op.send.bufs {
			total += len(buf)
		}

		if op.send.sent < total {
			assert(res > 0)
			send_exec(op)
			return false
		}
	}

	return true
}

write_exec :: proc(op: ^Operation) {
	assert(op.type == .Write)

	buf := op.write.buf[op.write.written:]
	buf  = buf[:min(MAX_RW, len(buf))]

	offset := max(u64) if op.write._impl.non_seekable else u64(op.write.offset) + u64(op.write.written)
	enqueue(op, uring.write(
		&op.l.uring.ring,
		u64(uintptr(op)),
		op.write.handle,
		buf,
		offset,
	))
	link_timeout(op, op.write.expires)
}

@(require_results)
write_callback :: proc(op: ^Operation, res: i32) -> bool {
	if res < 0 {
		errno := linux.Errno(-res)
		if errno == .ESPIPE && op.write.offset == 0 && !op.write._impl.non_seekable {
			op.write._impl.non_seekable = true
			write_exec(op)
			return false
		}
		op.write.err = FS_Error(errno)
		return true
	}

	op.write.written += int(res)

	if op.write.all && op.write.written < len(op.write.buf) {
		write_exec(op)
		return false
	}

	return true
}

read_exec :: proc(op: ^Operation) {
	assert(op.type == .Read)

	buf := op.read.buf[op.read.read:]
	buf  = buf[:min(MAX_RW, len(buf))]

	offset := max(u64) if op.read._impl.non_seekable else u64(op.read.offset) + u64(op.read.read)
	enqueue(op, uring.read(
		&op.l.uring.ring,
		u64(uintptr(op)),
		op.read.handle,
		buf,
		offset,
	))
	link_timeout(op, op.read.expires)
}

@(require_results)
read_callback :: proc(op: ^Operation, res: i32) -> bool {
	if res < 0 {
		errno := linux.Errno(-res)
		if errno == .ESPIPE && op.read.offset == 0 && !op.read._impl.non_seekable {
			op.read._impl.non_seekable = true
			read_exec(op)
			return false
		}
		op.read.err = FS_Error(errno)
		return true
	} else if res == 0 {
		if op.read.read == 0 {
			op.read.err = .EOF
		}
		return true
	}

	op.read.read += int(res)

	if op.read.all && op.read.read < len(op.read.buf) {
		read_exec(op)
		return false
	}

	return true
}

poll_exec :: proc(op: ^Operation) {
	assert(op.type == .Poll)

	events: linux.Fd_Poll_Events
	switch op.poll.event {
	case .Receive: events = { .IN }
	case .Send:    events = { .OUT }
	}

	fd: linux.Fd
	switch sock in op.poll.socket {
	case TCP_Socket: fd = linux.Fd(sock)
	case UDP_Socket: fd = linux.Fd(sock)
	}

	enqueue(op, uring.poll_add(
		&op.l.uring.ring,
		u64(uintptr(op)),
		fd,
		events,
		{},
	))
	link_timeout(op, op.poll.expires)
}

poll_callback :: proc(op: ^Operation, res: i32) {
	if res < 0 {
		errno := linux.Errno(-res)
		#partial switch errno {
		case .NONE: // no-op
		case .ECANCELED:
			op.poll.result = .Timeout
		case .EINVAL, .EFAULT, .EBADF:
			op.poll.result = .Invalid_Argument
		case:
			op.poll.result = .Error
		}

		return
	}

	op.poll.result = .Ready
}

/*
`sendfile` is implemented with 2 splices over a pipe.

Splice A: from file to pipe
Splice B: from pipe to socket (non-blocking)

The splices are hard-linked which means A completes before B in a single submission.
Because Linux's `sock_splice_write` ignores `SPLICE_F_NONBLOCK` and checks `O_NONBLOCK` on the
socket instead, all sockets are non-blocking: if the socket send buffer is full, B immediately
returns `EAGAIN` and we enqueue a poll on the socket linked to `op.sendfile.expires` to wait
until it becomes writable (or times out).
A shouldn't get `EAGAIN` unless the pipe is still full, in which case B will drain it.
*/
sendfile_exec :: proc(op: ^Operation, splice := true) {
	assert(op.type == .Send_File)

	if op.sendfile.err != nil {
		handle_completed(op, 0)
		return
	}

	debug("sendfile_exec")

	if op.sendfile._impl.len == 0 {
		// First stat for the file size.
		if op.sendfile.nbytes == SEND_ENTIRE_FILE {
			debug("sendfile SEND_ENTIRE_FILE, doing stat")

			op.sendfile._impl.child = stat_poly(op.sendfile.file, op, proc(stat_op: ^Operation, sendfile_op: ^Operation) {
				sendfile_op.sendfile._impl.child = nil
				if stat_op.stat.err != nil {
					sendfile_op.sendfile.err = stat_op.stat.err
				} else if stat_op.stat.type != .Regular {
					sendfile_op.sendfile.err = FS_Error.Invalid_Argument
				} else {
					sendfile_op.sendfile.nbytes = int(i64(stat_op.stat.size) - i64(sendfile_op.sendfile.offset))
					if sendfile_op.sendfile.nbytes <= 0 {
						sendfile_op.sendfile.err = FS_Error.Invalid_Argument
					}
				}

				if sendfile_op.sendfile.err != nil {
					handle_completed(sendfile_op, 0)
					return
				}

				sendfile_exec(sendfile_op)
			})
			return
		}

		debug("sendfile setting up")

		rw: [2]linux.Fd
		err := linux.pipe2(&rw, {.NONBLOCK, .CLOEXEC})
		if err != nil {
			op.sendfile.err = FS_Error(err)
			pok, _ := queue.push_back(&op.l.uring.completed, op)
			ensure(pok, "completed queue allocation failure")
			return
		}

		splice_op := _prep(op.l, proc(_: ^Operation) { debug("sendfile splice helper callback") }, ._Splice)
		splice_op._splice.sendfile = op
		splice_op._splice.file     = op.sendfile.file
		splice_op._splice.pipe     = rw[1]
		splice_op._splice.off      = op.sendfile.offset
		splice_op._splice.len      = op.sendfile.nbytes

		op.sendfile._impl.splice = splice_op
		op.sendfile._impl.pipe   = rw[0]
		op.sendfile._impl.len    = op.sendfile.nbytes
	}

	splice_done := !splice
	if splice_op := op.sendfile._impl.splice; splice_op == nil {
		splice_done = true
	} else if splice {
		splice_done = splice_op._splice.in_flight || splice_op._splice.written == splice_op._splice.len
	}

	splice_op: ^Operation
	if !splice_done {
		splice_op = op.sendfile._impl.splice
		a, a_added := uring.splice(
			&splice_op.l.uring.ring,
			u64(uintptr(splice_op)),
			splice_op._splice.file,
			i64(splice_op._splice.off) + i64(splice_op._splice.written),
			splice_op._splice.pipe,
			-1,
			u32(min(splice_op._splice.len - splice_op._splice.written, MAX_RW)),
			{.NONBLOCK},
		)
		if !a_added {
			// Queue main sendfile op so both splices retry together next tick.
			enqueue(op, nil, false)
			return
		}
		splice_op._impl.uring.sqe = a
		splice_op._splice.in_flight = true
	}

	b, b_added := uring.splice(
		&op.l.uring.ring,
		u64(uintptr(op)),
		op.sendfile._impl.pipe,
		-1,
		linux.Fd(op.sendfile.socket),
		-1,
		u32(min(op.sendfile._impl.len - op.sendfile.sent, MAX_RW)),
		{.NONBLOCK},
	)
	if !splice_done && b_added {
		assert(splice_op._impl.uring.sqe != nil) // if b was added successfully, a should've been too.
		// Makes sure splice A (file to pipe) completes before splice B (pipe to socket).
		splice_op._impl.uring.sqe.flags += {.IO_HARDLINK}
	}
	enqueue(op, b, b_added)
}

@(require_results)
splice_callback :: proc(op: ^Operation, res: i32) -> bool {
	assert(op.type == ._Splice)
	op._splice.in_flight = false

	sendfile_op := op._splice.sendfile
	if sendfile_op == nil {
		close(op._splice.pipe)
		return true
	}

	if res < 0 {
		errno := linux.Errno(-res)
		#partial switch errno {
		case .EAGAIN:
			// Splice A (from file to pipe) would block because the pipe is full; the hardlinked
			// splice B will drain it to the socket, so keep this helper op alive for the next chunk.
			return false

		case:
			// Splice A (from file to pipe) error, close the pipe and fail the hardlinked splice B.
			debug("sendfile helper splice error, closing pipe")

			close(op._splice.pipe)

			debug("sendfile helper splice error, cancelling main sendfile")
			assert(sendfile_op.type == .Send_File)

			sendfile_op.sendfile._impl.splice = nil
			sendfile_op.sendfile.err = FS_Error(errno)
			return true
		}
	}

	if res == 0 {
		// Unexpected EOF (file truncated while sending).
		close(op._splice.pipe)
		assert(sendfile_op.type == .Send_File)
		sendfile_op.sendfile._impl.splice = nil
		sendfile_op.sendfile.err = FS_Error.EOF
		return true
	}

	op._splice.written += int(res)
	if op._splice.written < sendfile_op.sendfile._impl.len {
		return false
	}

	sendfile_op.sendfile._impl.splice = nil
	assert(op._splice.pipe >= 0)
	close(op._splice.pipe)

	debug("sendfile helper splice completely done")
	return true
}

sendfile_cleanup :: proc(op: ^Operation) {
	if op.sendfile._impl.len > 0 {
		close(op.sendfile._impl.pipe)
		op.sendfile._impl.len = 0
	}
	if splice_op := op.sendfile._impl.splice; splice_op != nil {
		assert(splice_op.type == ._Splice)
		op.sendfile._impl.splice = nil
		splice_op._splice.sendfile = nil
		if !splice_op._splice.in_flight {
			close(splice_op._splice.pipe)
			recycle(splice_op)
		}
	}
}

@(require_results)
sendfile_callback :: proc(op: ^Operation, res: i32) -> bool {
	assert(op.type == .Send_File)

	if op.sendfile.err == nil && res < 0 {
		errno := linux.Errno(-res)
		#partial switch errno {
		case .EAGAIN:
			if op._impl.uring.removal != nil {
				break
			}
			// Splice B (from pipe to socket) would block. We are waiting on the remote to read more
			// of our buffer before we can send more to it.
			// We use a poll to find out when this is.

			debug("sendfile needs to poll")

			poll_op := prep_poll(op.sendfile.socket, .Send, proc(poll_op: ^Operation) {
				sendfile_op := (^Operation)(poll_op.user_data[0])
				sendfile_op.sendfile._impl.child = nil
				#partial switch poll_op.poll.result {
				case .Ready:
					// Do not enqueue a splice right away, we know there is at least one splice call worth of data in the kernel buffer.
					sendfile_exec(sendfile_op, splice=false)
					return

				case .Timeout:
					sendfile_op.sendfile.err = TCP_Send_Error.Timeout
				case:
					sendfile_op.sendfile.err = TCP_Send_Error.Unknown
				}

				debug("sendfile poll error")
				handle_completed(sendfile_op, 0)
			})
			poll_op.user_data[0] = op
			poll_op.poll.expires = op.sendfile.expires
			op._impl.uring.sqe = nil
			op.sendfile._impl.child = poll_op
			exec(poll_op)
			return false

		case .ECANCELED:
			op.sendfile.err = TCP_Send_Error.Timeout
		case:
			op.sendfile.err = net._tcp_send_error(errno)
		}
	}

	if op.sendfile.err == nil {
		op.sendfile.sent += int(res)
		if op.sendfile.sent < op.sendfile._impl.len {
			debug("sendfile not completely done yet")
			if op.sendfile.progress_updates && op._impl.uring.removal == nil {
				op.cb(op)
			}
			if op._impl.uring.removal == nil {
				sendfile_exec(op)
				return false
			}
		}
	}

	sendfile_cleanup(op)

	debug("sendfile done")
	return true
}

open_exec :: proc(op: ^Operation) {
	assert(op.type == .Open)

	sys_flags := open_flags_from_mode(op.open.mode)

	if op.open._impl.cpath == nil {
		cpath, err := strings.clone_to_cstring(op.open.path, op.l.allocator)
		if err != nil {
			op.open.err = .Allocation_Failed
			pok, _ := queue.push_back(&op.l.uring.completed, op)
			ensure(pok, "completed queue allocation failure")
			return
		}
		op.open._impl.cpath = cpath
	}

	enqueue(op, uring.openat(
		&op.l.uring.ring,
		u64(uintptr(op)),
		linux.Fd(op.open.dir),
		op.open._impl.cpath,
		transmute(linux.Mode)op.open.perm,
		sys_flags,
	))
}

open_callback :: proc(op: ^Operation, res: i32) {
	assert(op.type == .Open)

	delete(op.open._impl.cpath, op.l.allocator)

	if res < 0 {
		errno := linux.Errno(-res)
		op.open.err = FS_Error(errno)
		return
	}

	op.open.handle = Handle(res)
}

stat_exec :: proc(op: ^Operation) {
	assert(op.type == .Stat)

	enqueue(op, uring.statx(
		&op.l.uring.ring,
		u64(uintptr(op)),
		op.stat.handle,
		"",
		{.EMPTY_PATH},
		{.TYPE, .SIZE, .MTIME},
		&op.stat._impl.buf,
	))
}

stat_callback :: proc(op: ^Operation, res: i32) {
	assert(op.type == .Stat)

	if res < 0 {
		errno := linux.Errno(-res)
		op.stat.err = FS_Error(errno)
		return
	}

	op.stat.type = file_type_from_mode(op.stat._impl.buf.mode)
	op.stat.size = i64(op.stat._impl.buf.size)
	op.stat.last_modified = time.unix(op.stat._impl.buf.mtime.sec, i64(op.stat._impl.buf.mtime.nsec))
}
