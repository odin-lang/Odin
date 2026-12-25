#+build darwin, freebsd, openbsd, netbsd
#+private file
package nbio

import    "core:c"
import    "core:container/queue"
import    "core:mem"
import    "core:net"
import    "core:strings"
import    "core:sys/posix"
import    "core:time"
import kq "core:sys/kqueue"

@(private="package")
_FULLY_SUPPORTED :: true

#assert(
	_BACKEND_CONFIG == "auto" || _BACKEND_CONFIG == "kqueue",
	"unsupported ODIN_NBIO_BACKEND for this platform (expected \"auto\" or \"kqueue\")",
)

@(private="package")
_backend :: proc(l: ^Event_Loop) -> Backend {
	return .KQueue
}

@(private="package")
_Event_Loop :: struct {
	// kqueue does not permit multiple {ident, filter} pairs in the kqueue.
	// We have to keep record of what we currently have in the kqueue, and if we get an operation
	// that would be the same (ident, filter) pair we need to bundle the operations under one kevent.
	submitted: map[Queue_Identifier]Submitted_Entry,
	// Holds all events we want to flush. Flushing is done each tick at which point this is emptied.
	pending:   [dynamic]kq.KEvent,
	// Contains all operations that were immediately completed in `exec`.
	// These ops did not block so can call back next tick.
	completed: queue.Queue(^Operation),
	// Deduplicated scratch list of operations ready to complete in `handle_results`.
	ready_ops: [dynamic]^Operation,
	kqueue:    kq.KQ,
}

@(private="package")
_Handle :: posix.FD

@(private="package")
_CWD :: posix.AT_FDCWD

@(private="package")
MAX_RW :: mem.Gigabyte

@(private="package")
_Operation :: struct {
	// Linked list of operations that are bundled (same {ident, filter} pair) with this one.
	next:   ^Operation,
	prev:   ^Operation,

	flags:  Operation_Flags,
	result: i64,
}

@(private="package")
_Accept :: struct {}

@(private="package")
_Close :: struct {}

@(private="package")
_Dial :: struct {}

@(private="package")
_Recv :: struct {
	bufs: Bufs(1),
}

@(private="package")
_Send :: struct {
	bufs: Bufs(1),
}

@(private="package")
_Read :: struct {}

@(private="package")
_Write :: struct {}

@(private="package")
_Timeout :: struct {}

@(private="package")
_Poll :: struct {
	// Secondary links used for the `.Write` list when polling both `{.Receive, .Send}`.
	write_prev: ^Operation,
	write_next: ^Operation,
}

@(private="package")
_Send_File :: struct {
	mapping: []byte, // `mmap`'d buffer (if native `sendfile` is not supported).
}

@(private="package")
_Open :: struct {}

@(private="package")
_Stat :: struct {}

@(private="package")
_Splice :: struct {}

@(private="package")
_init :: proc(l: ^Event_Loop, allocator: mem.Allocator) -> (rerr: General_Error) {
	kqueue, err := kq.kqueue()
	if err != nil {
		return General_Error(posix.errno())
	}

	l.submitted.allocator = allocator
	l.pending.allocator = allocator
	l.completed.data.allocator = allocator
	l.ready_ops.allocator = allocator
	l.kqueue = kqueue

	if aerr := reserve(&l.pending, QUEUE_SIZE); aerr != nil {
		posix.close(l.kqueue)
		return .Allocation_Failed
	}

	_, aerr := append(&l.pending, kq.KEvent{
		ident  = IDENT_WAKE_UP,
		filter = .User,
		flags  = {.Add, .Enable, .Clear},
	})
	ensure(aerr == nil, "allocation failure")
	__tick(l, 0) // Tick to enqueue wake up, allowing wake ups before the user's first tick.

	return nil
}

@(private="package")
_destroy :: proc(l: ^Event_Loop) {
	for op in queue.pop_front_safe(&l.completed) {
		if op.type == .Close && !op.canceled {
			close_exec(op)
		} else {
			cleanup_op_handles(op)
		}
		_bufs_delete_op(op)
	}
	for _, entry in l.submitted {
		for op := entry.head; op != nil; op = op._impl.next {
			cleanup_op_handles(op)
			_bufs_delete_op(op)
		}
	}

	delete(l.submitted)
	delete(l.pending)
	delete(l.ready_ops)
	queue.destroy(&l.completed)
	posix.close(l.kqueue)
}

@(private="package")
__tick :: proc(l: ^Event_Loop, timeout: time.Duration) -> General_Error {
	debug("tick")

	completed_n := queue.len(l.completed)
	if completed_n > 0 {
		debug("processing", completed_n, "already completed")

		for _ in 0 ..< completed_n {
			op := queue.pop_front(&l.completed)
			handle_completed(op)
		}
	}

	expired_n := check_timeouts(l)

	if _num_waiting(l) == 0 && mpsc_count(&l.queue) == 0 && len(l.pending) == 0 {
		return nil
	}

	if NBIO_DEBUG {
		npending := len(l.pending)
		if npending > 0 {
			debug("queueing", npending, "new events, there are", int(len(l.submitted)), "events pending")
		} else {
			debug("there are", int(len(l.submitted)), "events pending")
		}
	}

	wait_timeout: time.Duration
	if completed_n == 0 && expired_n == 0 && queue.len(l.completed) == 0 && mpsc_count(&l.queue) == 0 && _num_waiting(l) > 0 {
		wait_timeout = timers_next_timeout(l, timeout)
	}

	wait_end: time.Time
	if wait_timeout > 0 {
		wait_end = time.time_add(l.now, wait_timeout)
	}

	ts_backing: posix.timespec
	ts_pointer: ^posix.timespec // nil means forever.
	if wait_timeout >= 0 {
		debug("timeout", wait_timeout)
		ts_backing = {tv_sec=posix.time_t(wait_timeout/time.Second), tv_nsec=c.long(wait_timeout%time.Second)}
		ts_pointer = &ts_backing
	} else {
		debug("timeout forever")
	}

	for {
		results_buf: [128]kq.KEvent
		results := kevent(l, results_buf[:], ts_pointer, wait_timeout > 0, wait_end) or_return

		for ev in l.pending {
			if .Add in ev.flags {
				if entry, ok := &l.submitted[{ ident = ev.ident, filter = ev.filter }]; ok {
					entry.in_kernel = true
				}
			}
		}
		clear(&l.pending)

		if wait_timeout != 0 {
			l.now = time.now()
		}

		handle_results(l, results)

		if len(results) < len(results_buf) {
			break
		}

		debug("more events ready than our results buffer handles, getting more")

		// No timeout for the next call.
		wait_timeout = 0
		ts_backing = {}
		ts_pointer = &ts_backing
	}

	check_timeouts(l)

	return nil

	kevent :: proc(l: ^Event_Loop, buf: []kq.KEvent, ts: ^posix.timespec, has_deadline: bool, wait_end: time.Time) -> ([]kq.KEvent, General_Error) {
		ts := ts
		ts_local: posix.timespec
		for {
			new_events, err := kq.kevent(l.kqueue, l.pending[:], buf, ts)
			#partial switch err {
			case nil:
				assert(new_events >= 0)
				return buf[:new_events], nil
			case .EINTR:
				debug("kevent interrupted")
				if mpsc_count(&l.queue) > 0 {
					ts_local = {}
					ts = &ts_local
				} else if has_deadline {
					rem := max(time.Duration(0), time.diff(time.now(), wait_end))
					ts_local = {tv_sec=posix.time_t(rem/time.Second), tv_nsec=c.long(rem%time.Second)}
					ts = &ts_local
				}
			case:
				warn("kevent error")
				warn(string(posix.strerror(err)))
				return nil, General_Error(err)
			}
		}
	}

	check_timeouts :: proc(l: ^Event_Loop) -> (expired: int) {
		for expired < MAX_TIMERS_PER_TICK {
			op := timers_pop_expired(l) or_break
			expired += 1
			if op.type == .Timeout {
				handle_completed(op)
				continue
			}
			timeout_and_delete(op)
			handle_completed(op)
		}
		return
	}

	handle_results :: proc(l: ^Event_Loop, results: []kq.KEvent) {
		if len(results) > 0 {
			debug(len(results), "events completed")
		}

		// Pass 1a: remove all returned (ident, filter) keys from `l.submitted`, clear kernel flags,
		// and record event status / poll readiness before any operation can be completed or recycled.
		for &event in results {
			if ODIN_OS != .Darwin {
				// On the BSDs, a `.Delete` that results in an `.Error` does not keep the `.Delete` flag in the result.
				// We only have `udata == nil` when we do a delete, so we can add it back here to keep consistent.
				if .Error in event.flags && event.udata == nil {
					event.flags += {.Delete}
				}
			}

			if .Delete in event.flags {
				continue
			}

			if event.filter == .User && event.ident == IDENT_WAKE_UP {
				continue
			}

			op := cast(^Operation)event.udata
			assert(op != nil)
			assert(op.type != .None)

			_, del := delete_key(&l.submitted, Queue_Identifier{ ident = event.ident, filter = event.filter })
			assert(del.head != nil)

			for curr := op; curr != nil; curr = op_next(curr, event.filter)^ {
				kflag := op_kernel_flag(curr, event.filter)
				assert(kflag in curr._impl.flags)
				curr._impl.flags -= {kflag}

				if .Error in event.flags {
					curr._impl.flags += {.Error}
					curr._impl.result = event.data
				} else {
					if .EOF in event.flags { curr._impl.flags += {.EOF} }
					if .Error not_in curr._impl.flags {
						curr._impl.result = event.data
					}
					if curr.type == .Poll {
						#partial switch event.filter {
						case .Read:  curr.poll.ready += {.Receive}
						case .Write: curr.poll.ready += {.Send}
						}
					}
				}
			}
		}

		// Pass 1b: unlink fired chains, deduplicate dual-event polls that fired on both filters,
		// and cancel any still-pending sibling filter on dual-event polls before callbacks run.
		ready_start := len(l.ready_ops)
		defer resize(&l.ready_ops, ready_start)

		for event in results {
			if event.filter == .User && event.ident == IDENT_WAKE_UP {
				debug("woken up")
				continue
			}

			if .Delete in event.flags {
				assert(.Error in event.flags)
				// Seems to happen when you delete at the same time or just after a close.
				debug("delete error", int(event.data))
				if err := posix.Errno(event.data); err != .ENOENT && err != .EBADF {
					warn("unexpected delete error")
					warn(string(posix.strerror(err)))
				}
				continue
			}

			op := cast(^Operation)event.udata
			assert(op != nil)
			assert(op.type != .None)

			for curr := op; curr != nil; {
				next_ptr := op_next(curr, event.filter)
				prev_ptr := op_prev(curr, event.filter)
				next := next_ptr^
				prev_ptr^ = nil
				next_ptr^ = nil

				if .Queued_Complete not_in curr._impl.flags {
					curr._impl.flags += {.Queued_Complete}
					if is_dual_poll(curr) {
						ident := uintptr(net.any_socket_to_socket(curr.poll.socket))
						if .For_Kernel in curr._impl.flags {
							unlink_submitted_filter(curr, ident, .Read)
						}
						if .For_Kernel_Write in curr._impl.flags {
							unlink_submitted_filter(curr, ident, .Write)
						}
					}
					_, aerr := append(&l.ready_ops, curr)
					ensure(aerr == nil, "allocation failure")
				}

				curr = next
			}
		}

		// Pass 2: complete each deduplicated operation once.
		for i := ready_start; i < len(l.ready_ops); i += 1 {
			curr := l.ready_ops[i]
			curr._impl.flags -= {.Queued_Complete}
			handle_completed(curr)
		}
	}
}

@(private="package")
_create_socket :: proc(l: ^Event_Loop, family: Address_Family, protocol: Socket_Protocol) -> (socket: Any_Socket, err: Create_Socket_Error) {
	socket = net.create_socket(family, protocol) or_return

	berr := net.set_blocking(socket, false)
	// This shouldn't be able to fail.
	assert(berr == nil)

	return
}

@(private="package")
_listen :: proc(socket: TCP_Socket, backlog := 1000) -> Listen_Error {
	if res := posix.listen(posix.FD(socket), i32(backlog)); res != .OK {
		return posix_listen_error()
	}
	return nil
}

@(private="package")
_exec :: proc(op: ^Operation) {
	assert(op.l == &_tls_event_loop)

	debug("exec", op.type)

	result: Op_Result
	switch op.type {
	case .Accept:
		result = accept_exec(op)
	case .Close:
		// no-op
	case .Timeout:
		result = timeout_exec(op)
	case .Dial:
		result = dial_exec(op)
	case .Recv:
		result = recv_exec(op)
	case .Send:
		result = send_exec(op)
	case .Send_File:
		result = sendfile_exec(op, allow_progress_cb = false)
	case .Read:
		result = read_exec(op)
	case .Write:
		result = write_exec(op)
	case .Poll:
		result = poll_exec(op)
	case .Open:
		open_exec(op)
	case .Stat:
		stat_exec(op)
	case .None, ._Splice:
		fallthrough
	case:
		unreachable()
	}

	switch result {
	case .Pending:
		// no-op, in kernel.
		debug(op.type, "pending")
	case .Done:
		debug(op.type, "done immediately")
		op._impl.flags += {.Done}
		push_completed(op.l, op) // Got result, handle it next tick.
	}
}

push_completed :: proc(l: ^Event_Loop, op: ^Operation) {
	_, err := queue.push_back(&l.completed, op)
	ensure(err == nil, "allocation failure")
}

@(private="package")
_cancel :: proc(target: ^Operation, was_submitted: bool) {
	assert(target != nil)

	debug("cancel", target.type)

	if !was_submitted {
		target._impl.flags += {.Done}
		push_completed(target.l, target)
		return
	}

	was_armed := timers_remove(target.l, target)

	if .For_Kernel in target._impl.flags || .For_Kernel_Write in target._impl.flags {
		unlink_submitted(target)
		if target.cb == nil {
			cleanup_op_handles(target)
			_finish_op(target)
		} else {
			target._impl.flags += {.Done}
			push_completed(target.l, target)
		}
		return
	}

	if target.type == .Timeout && was_armed {
		if target.cb == nil {
			recycle(target)
		} else {
			push_completed(target.l, target)
		}
		return
	}

	// If already in `l.completed` or in the active `handle_results` chain, `handle_completed`
	// will observe `target.canceled` and clean up / invoke `target.cb` if non-nil.
}

@(private="package")
_open_sync :: proc(l: ^Event_Loop, path: string, dir: Handle, mode: File_Flags, perm: Permissions) -> (handle: Handle, err: FS_Error) {
	if path == "" {
		err = .Invalid_Argument
		return
	}

	cpath, cerr := strings.clone_to_cstring(path, l.allocator)
	if cerr != nil {
		err = .Allocation_Failed
		return
	}
	defer delete(cpath, l.allocator)

	sys_flags := posix.O_Flags{.NOCTTY, .CLOEXEC, .NONBLOCK}

	if .Write in mode {
		if .Read in mode {
			sys_flags += {.RDWR}
		} else {
			sys_flags += {.WRONLY}
		}
	}

	if .Append      in mode { sys_flags += {.APPEND} }
	if .Create      in mode { sys_flags += {.CREAT} }
	if .Excl        in mode { sys_flags += {.EXCL} }
	if .Sync        in mode { sys_flags += {.DSYNC} }
	if .Trunc       in mode { sys_flags += {.TRUNC} }

	handle = posix.openat(dir, cpath, sys_flags, transmute(posix.mode_t)posix._mode_t(transmute(u32)perm))
	if handle < 0 {
		err = FS_Error(posix.errno())
	}

	return
}

@(private="package")
_associate_handle :: proc(handle: uintptr, l: ^Event_Loop) -> (Handle, Association_Error) {
	flags_ := posix.fcntl(posix.FD(handle), .GETFL)
	if flags_ < 0 {
		#partial switch errno := posix.errno(); errno {
		case .EBADF: return -1, .Invalid_Handle
		case:        return -1, Association_Error(errno)
		}
	}
	flags := transmute(posix.O_Flags)(flags_)

	if .NONBLOCK in flags {
		return Handle(handle), nil
	}

	flags += {.NONBLOCK}
	if posix.fcntl(posix.FD(handle), .SETFL, flags) < 0 {
		#partial switch errno := posix.errno(); errno {
		case .EBADF: return -1, .Invalid_Handle
		case:        return -1, Association_Error(errno)
		}
	}

	return Handle(handle), nil
}

@(private="package")
_associate_socket :: proc(socket: Any_Socket, l: ^Event_Loop) -> Association_Error {
	if err := net.set_blocking(socket, false); err != nil {
		switch err {
		case .None:                unreachable()
		case .Network_Unreachable: return .Network_Unreachable
		case .Invalid_Argument:    return .Invalid_Handle
		case .Unknown:             fallthrough
		case:                      return Association_Error(net.last_platform_error())
		}
	}

	return nil
}

@(private="package")
_disassociate_socket :: proc(socket: Any_Socket, l: ^Event_Loop) {
}

@(private="package")
_wake_up :: proc "contextless" (l: ^Event_Loop) {
	// TODO: only if we are sleeping (like Windows).
	ev := [1]kq.KEvent{
		{
			ident  = IDENT_WAKE_UP,
			filter = .User,
			flags  = {},
			fflags = {
				user = {.Trigger},
			},
		},
	}
	t: posix.timespec
	for {
		n, err := kq.kevent(l.kqueue, ev[:], nil, &t)
		if err == .EINTR {
			continue
		}
		assert_contextless(err == nil)
		assert_contextless(n == 0)
		break
	}
}

@(private="package")
_yield :: proc() {
	posix.sched_yield()
}

// Start file private.

// Max operations that can be enqueued per tick.
QUEUE_SIZE :: #config(ODIN_NBIO_QUEUE_SIZE, 256)

IDENT_WAKE_UP :: 69

Op_Result :: enum {
	Done,
	Pending,
}

Operation_Flag :: enum {
	Done,
	For_Kernel,
	For_Kernel_Write,
	Queued_Complete,
	EOF,
	Error,
	Non_Seekable,
	Owns_Fd,
}
Operation_Flags :: bit_set[Operation_Flag]

// Operations in the kqueue are uniquely identified using these 2 fields. You may not have more
// than one operation with the same identity submitted.
// So we need to keep track of the operations we have submitted, and if we add another, link it to a previously
// added operation.
Queue_Identifier :: struct {
	filter: kq.Filter,
	ident:  uintptr,
}

Submitted_Entry :: struct {
	head:      ^Operation,
	in_kernel: bool,
}

handle_completed :: proc(op: ^Operation) {
	debug("handling", op.type)

	if op.canceled {
		debug("done canceled", op.type)
		timers_remove(op.l, op)
		cleanup_op_handles(op)
		_finish_op(op)
		return
	}

	result: Op_Result
	#partial switch op.type {
	case .Accept:
		result = accept_exec(op)
	case .Dial:
		result = dial_exec(op)
	case .Send:
		result = send_exec(op)
	case .Recv:
		result = recv_exec(op)
	case .Send_File:
		result = sendfile_exec(op, allow_progress_cb = true)
	case .Read:
		result = read_exec(op)
	case .Write:
		result = write_exec(op)
	case .Poll:
		result = poll_exec(op)
	case .Open:
		open_exec(op)
	case .Close:
		close_exec(op)
	case .Timeout, .Stat:
		// no-op
	case:
		unimplemented()
	}

	if result == .Done {
		timers_remove(op.l, op)
		_finish_op(op)
	}
}

cleanup_op_handles :: proc(op: ^Operation) {
	#partial switch op.type {
	case .Dial:
		if .Owns_Fd in op._impl.flags && op.dial.err == nil {
			op._impl.flags -= {.Owns_Fd}
			posix.close(posix.FD(op.dial.socket))
		}
		op.dial.socket = 0
	case .Accept:
		if .Owns_Fd in op._impl.flags && op.accept.err == nil {
			op._impl.flags -= {.Owns_Fd}
			posix.close(posix.FD(op.accept.client))
		}
		op.accept.client = 0
	case .Open:
		if .Owns_Fd in op._impl.flags && op.open.err == nil {
			op._impl.flags -= {.Owns_Fd}
			posix.close(op.open.handle)
		}
		op.open.handle = 0
	case .Send_File:
		if op.sendfile._impl.mapping != nil {
			posix.munmap(raw_data(op.sendfile._impl.mapping), len(op.sendfile._impl.mapping))
			op.sendfile._impl.mapping = nil
		}
	}
}

@(require_results)
accept_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Accept)

	defer if op.accept.err != nil && .Owns_Fd in op._impl.flags {
		op._impl.flags -= {.Owns_Fd}
		posix.close(posix.FD(op.accept.client))
	}

	if op.accept.err != nil || .Done in op._impl.flags {
		return .Done
	}

	op.accept.client, op.accept.client_endpoint, op.accept.err = net.accept_tcp(op.accept.socket)
	if op.accept.err != nil {
		if op.accept.err == .Would_Block {
			op.accept.err = nil
			add_pending(op, .Read, uintptr(op.accept.socket))
			timers_add(op.l, op, op.accept.expires)
			return .Pending
		}

		return .Done
	}
	op._impl.flags += {.Owns_Fd}

	if err := net.set_blocking(op.accept.client, false); err != nil {
		op.accept.err = posix_accept_error()
	}

	return .Done
}

@(require_results)
dial_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Dial)

	defer if op.dial.err != nil && .Owns_Fd in op._impl.flags {
		op._impl.flags -= {.Owns_Fd}
		posix.close(posix.FD(op.dial.socket))
	}

	if op.dial.err != nil || .Done in op._impl.flags {
		return .Done
	}

	if .Owns_Fd in op._impl.flags {
		// We have already called connect, retrieve potential error number only.
		err: posix.Errno
		size := posix.socklen_t(size_of(err))
		posix.getsockopt(posix.FD(op.dial.socket), posix.SOL_SOCKET, .ERROR, &err, &size)
		if err != nil {
			posix.errno(err)
			op.dial.err = posix_dial_error()
		}
		return .Done
	}

	if op.dial.endpoint.port == 0 {
		op.dial.err = .Port_Required
		return .Done
	}

	family := family_from_endpoint(op.dial.endpoint)
	osocket, socket_err := _create_socket(op.l, family, .TCP)
	if socket_err != nil {
		op.dial.err = socket_err
		return .Done
	}

	op.dial.socket = osocket.(TCP_Socket)
	op._impl.flags += {.Owns_Fd}

	sockaddr := endpoint_to_sockaddr(op.dial.endpoint)
	if posix.connect(posix.FD(op.dial.socket), (^posix.sockaddr)(&sockaddr), posix.socklen_t(sockaddr.ss_len)) != .OK {
		if posix.errno() == .EINPROGRESS {
			add_pending(op, .Write, uintptr(op.dial.socket))
			timers_add(op.l, op, op.dial.expires)
			return .Pending
		}

		op.dial.err = posix_dial_error()
		return .Done
	}

	return .Done
}

@(require_results)
poll_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Poll)

	if .Error in op._impl.flags {
		op.poll.ready = {}
		#partial switch posix.Errno(op._impl.result) {
		case .EBADF: op.poll.result = .Invalid_Argument
		case:        op.poll.result = .Error
		}
		return .Done
	}

	if op.poll.result != .Ready {
		return .Done
	}

	if op.poll.ready != {} {
		op.poll.result = .Ready
		return .Done
	}

	if op.poll.events == {} {
		op.poll.result = .Invalid_Argument
		return .Done
	}

	ident := uintptr(net.any_socket_to_socket(op.poll.socket))
	if .Receive in op.poll.events {
		add_pending(op, .Read, ident)
	}
	if .Send in op.poll.events {
		add_pending(op, .Write, ident)
	}
	timers_add(op.l, op, op.poll.expires)
	return .Pending
}

@(private="package")
_close_no_loop :: proc(op: ^Operation) {
	close_exec(op)
}

close_exec :: proc(op: ^Operation) {
	assert(op.type == .Close)

	if op.close.err != nil || op.close.subject == nil {
		return
	}

	fd: posix.FD
	switch subject in op.close.subject {
	case TCP_Socket: fd = posix.FD(subject)
	case UDP_Socket: fd = posix.FD(subject)
	case Handle:     fd = posix.FD(subject)
	case:            op.close.err = .Invalid_Argument; return
	}

	if posix.close(fd) != .OK {
		op.close.err = FS_Error(posix.errno())
	}
}

@(require_results)
send_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Send)

	if op.send.err != nil || .Done in op._impl.flags {
		return .Done
	}

	bufs, total := bufs_to_process(&op.send._impl.bufs, op.send.bufs, op.send.sent)
	sock, n := sendv(op.send.socket, bufs, op.send.endpoint)
	if n < 0 {
		if posix.errno() == .EWOULDBLOCK {
			if !op.send.all && op.send.sent > 0 {
				return .Done
			}

			add_pending(op, .Write, uintptr(sock))
			timers_add(op.l, op, op.send.expires)
			return .Pending
		}

		switch _ in op.send.socket {
		case TCP_Socket: op.send.err = posix_tcp_send_error()
		case UDP_Socket: op.send.err = posix_udp_send_error()
		}
		return .Done
	}

	op.send.sent += n

	if n < total {
		return send_exec(op)
	}

	return .Done

	sendv :: proc(socket: Any_Socket, bufs: [][]byte, to: net.Endpoint) -> (posix.FD, int) {
		assert(len(bufs) < int(max(i32)))

		msg: posix.msghdr
		msg.msg_iov    = cast([^]posix.iovec)raw_data(bufs)
		msg.msg_iovlen = i32(len(bufs))

		toaddr: posix.sockaddr_storage
		fd: posix.FD
		switch sock in socket {
		case TCP_Socket:
			fd = posix.FD(sock)
		case UDP_Socket:
			fd = posix.FD(sock)
			toaddr = endpoint_to_sockaddr(to)
			msg.msg_name    = &toaddr
			msg.msg_namelen = posix.socklen_t(toaddr.ss_len)
		}

		return fd, posix.sendmsg(fd, &msg, {.NOSIGNAL})
	}
}

@(require_results)
recv_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Recv)

	if op.recv.err != nil || .Done in op._impl.flags {
		return .Done
	}

	bufs, total := bufs_to_process(&op.recv._impl.bufs, op.recv.bufs, op.recv.received)
	_, is_tcp := op.recv.socket.(net.TCP_Socket)

	sock, n := recvv(op.recv.socket, bufs, &op.recv.source)
	if n < 0 {
		if posix.errno() == .EWOULDBLOCK {
			if is_tcp && !op.recv.all && op.recv.received > 0 {
				return .Done
			}

			add_pending(op, .Read, uintptr(sock))
			timers_add(op.l, op, op.recv.expires)
			return .Pending
		}

		if is_tcp {
			op.recv.err = posix_tcp_recv_error()
		} else {
			op.recv.err = posix_udp_recv_error()
		}

		return .Done
	}

	assert(is_tcp || op.recv.received == 0)
	op.recv.received += n

	if is_tcp && n != 0 && n < total {
		return recv_exec(op)
	}

	return .Done

	recvv :: proc(socket: Any_Socket, bufs: [][]byte, from: ^Endpoint) -> (fd: posix.FD, n: int) {
		assert(len(bufs) < int(max(i32)))

		msg: posix.msghdr
		msg.msg_iov    = cast([^]posix.iovec)raw_data(bufs)
		msg.msg_iovlen = i32(len(bufs))

		udp: bool
		fromaddr: posix.sockaddr_storage
		switch sock in socket {
		case TCP_Socket:
			fd = posix.FD(sock)
		case UDP_Socket:
			fd = posix.FD(sock)
			udp = true
			msg.msg_name    = &fromaddr
			msg.msg_namelen = posix.socklen_t(size_of(fromaddr))
		}

		n = posix.recvmsg(fd, &msg, {.NOSIGNAL})
		if n >= 0 && udp {
			from^ = sockaddr_to_endpoint(&fromaddr)
		}

		return
	}
}

@(require_results)
sendfile_exec :: proc(op: ^Operation, allow_progress_cb: bool) -> (result: Op_Result) {
	assert(op.type == .Send_File)

	defer if result == .Done && op.sendfile._impl.mapping != nil {
		posix.munmap(raw_data(op.sendfile._impl.mapping), len(op.sendfile._impl.mapping))
		op.sendfile._impl.mapping = nil
	}

	if op.sendfile.err != nil || .Done in op._impl.flags {
		return .Done
	}

	when ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD {
		// Doesn't have `sendfile`, emulate it with `mmap` + normal `send`.
		return sendfile_exec_emulated(op, allow_progress_cb)
	} else {
		return sendfile_exec_native(op, allow_progress_cb)

		@(require_results)
		sendfile_exec_native :: proc(op: ^Operation, allow_progress_cb: bool) -> Op_Result {
			nbytes := op.sendfile.nbytes
			assert(nbytes != 0)
			if nbytes == SEND_ENTIRE_FILE {
				nbytes = 0 // special value for entire file.

				// If we want progress updates we need nbytes to be the actual size, or the user
				// won't be able to check `sent < nbytes` to know if it's the final callback.
				if op.sendfile.progress_updates {
					stat: posix.stat_t
					if posix.fstat(op.sendfile.file, &stat) != .OK {
						op.sendfile.err = FS_Error(posix.errno())
						return .Done
					}
					op.sendfile.nbytes = int(stat.st_size - posix.off_t(op.sendfile.offset))
					if op.sendfile.nbytes <= 0 {
						op.sendfile.err = FS_Error.Invalid_Argument
						return .Done
					}
					nbytes = op.sendfile.nbytes
				}
			} else {
				nbytes -= op.sendfile.sent
				assert(nbytes > 0)
			}

			n, ok := posix_sendfile(op.sendfile.file, op.sendfile.socket, op.sendfile.offset + op.sendfile.sent, nbytes)

			assert(n >= 0)
			op.sendfile.sent += n

			if !ok {
				op.sendfile.err = posix_tcp_send_error()
				if op.sendfile.err == .Would_Block {
					op.sendfile.err = nil
					// Darwin's `sendfile` can return EAGAIN even after sending all requested bytes
					// (e.g. when the final byte fills the socket send buffer). Continuing would pass
					// `nbytes = 0` on the next tick, which means "send until EOF" on Darwin/FreeBSD.
					if op.sendfile.nbytes != SEND_ENTIRE_FILE && op.sendfile.sent >= op.sendfile.nbytes {
						return .Done
					}
					if allow_progress_cb && op.sendfile.progress_updates && !op.canceled {
						op.cb(op)
					}
					if op.canceled {
						return .Done
					}
					add_pending(op, .Write, uintptr(op.sendfile.socket))
					timers_add(op.l, op, op.sendfile.expires)
					return .Pending
				}

				return .Done
			}

			if op.sendfile.nbytes != SEND_ENTIRE_FILE && op.sendfile.sent < op.sendfile.nbytes {
				op.sendfile.err = FS_Error.EOF
			} else {
				assert(op.sendfile.nbytes == SEND_ENTIRE_FILE || op.sendfile.sent == op.sendfile.nbytes)
			}
			return .Done
		}
	}

	@(require_results)
	sendfile_exec_emulated :: proc(op: ^Operation, allow_progress_cb: bool) -> Op_Result {
		if op.sendfile.nbytes == SEND_ENTIRE_FILE {
			stat: posix.stat_t
			if posix.fstat(op.sendfile.file, &stat) != .OK {
				op.sendfile.err = FS_Error(posix.errno())
				return .Done
			}
			op.sendfile.nbytes = int(stat.st_size - posix.off_t(op.sendfile.offset))
			if op.sendfile.nbytes <= 0 {
				op.sendfile.err = FS_Error.Invalid_Argument
				return .Done
			}
		}

		if op.sendfile._impl.mapping == nil {
			addr := posix.mmap(nil, uint(op.sendfile.nbytes), {.READ}, {}, op.sendfile.file, posix.off_t(op.sendfile.offset))
			if addr == posix.MAP_FAILED {
				op.sendfile.err = FS_Error(posix.errno())
				return .Done
			}
			op.sendfile._impl.mapping = ([^]byte)(addr)[:op.sendfile.nbytes]
		}

		n := posix.send(
			posix.FD(op.sendfile.socket),
			raw_data(op.sendfile._impl.mapping)[op.sendfile.sent:],
			uint(min(MAX_RW, op.sendfile.nbytes - op.sendfile.sent)),
			{.NOSIGNAL},
		)
		if n < 0 {
			op.sendfile.err = posix_tcp_send_error()
			if op.sendfile.err == .Would_Block {
				op.sendfile.err = nil
				add_pending(op, .Write, uintptr(op.sendfile.socket))
				timers_add(op.l, op, op.sendfile.expires)
				return .Pending
			}

			return .Done
		}

		op.sendfile.sent += n

		if op.sendfile.sent < op.sendfile.nbytes {
			if allow_progress_cb && op.sendfile.progress_updates && !op.canceled {
				op.cb(op)
			}
			if op.canceled {
				return .Done
			}
			return sendfile_exec_emulated(op, allow_progress_cb)
		}

		return .Done
	}
}

@(require_results)
read_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Read)

	if op.read.err != nil || .Done in op._impl.flags {
		return .Done
	}

	to_read := op.read.buf[op.read.read:]
	to_read  = to_read[:min(MAX_RW, len(to_read))]

	res: int
	if .Non_Seekable in op._impl.flags {
		res = posix.read(op.read.handle, raw_data(to_read), len(to_read))
	} else {
		res = posix.pread(op.read.handle, raw_data(to_read), len(to_read), posix.off_t(op.read.offset) + posix.off_t(op.read.read))
		if res < 0 && posix.errno() == .ESPIPE && op.read.offset == 0 {
			op._impl.flags += {.Non_Seekable}
			res = posix.read(op.read.handle, raw_data(to_read), len(to_read))
		}
	}
	if res < 0 {
		errno := posix.errno()
		if errno == .EWOULDBLOCK {
			if !op.read.all && op.read.read > 0 {
				return .Done
			}

			add_pending(op, .Read, uintptr(op.read.handle))
			timers_add(op.l, op, op.read.expires)
			return .Pending
		}

		op.read.err = FS_Error(errno)
		return .Done
	} else if res == 0 {
		if op.read.read == 0 {
			op.read.err = .EOF
		}
		return .Done
	}

	op.read.read += res

	if op.read.read < len(op.read.buf) {
		return read_exec(op)
	}

	return .Done
}

@(require_results)
write_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Write)

	if op.write.err != nil || .Done in op._impl.flags {
		return .Done
	}

	to_write := op.write.buf[op.write.written:]
	to_write  = to_write[:min(MAX_RW, len(to_write))]

	res: int
	if .Non_Seekable in op._impl.flags {
		res = posix.write(op.write.handle, raw_data(to_write), len(to_write))
	} else {
		res = posix.pwrite(op.write.handle, raw_data(to_write), len(to_write), posix.off_t(op.write.offset) + posix.off_t(op.write.written))
		if res < 0 && posix.errno() == .ESPIPE && op.write.offset == 0 {
			op._impl.flags += {.Non_Seekable}
			res = posix.write(op.write.handle, raw_data(to_write), len(to_write))
		}
	}
	if res < 0 {
		errno := posix.errno()
		if errno == .EWOULDBLOCK {
			if !op.write.all && op.write.written > 0 {
				return .Done
			}

			add_pending(op, .Write, uintptr(op.write.handle))
			timers_add(op.l, op, op.write.expires)
			return .Pending
		}

		op.write.err = FS_Error(errno)
		return .Done
	}

	op.write.written += res

	if op.write.written < len(op.write.buf) {
		return write_exec(op)
	}

	return .Done
}

timeout_exec :: proc(op: ^Operation) -> Op_Result {
	return .Pending if timers_arm_timeout_op(op) else .Done
}

open_exec :: proc(op: ^Operation) {
	assert(op.type == .Open)

	if op.open.err != nil && .Owns_Fd in op._impl.flags {
		op._impl.flags -= {.Owns_Fd}
		posix.close(op.open.handle)
		return
	}

	if .Done in op._impl.flags {
		return
	}

	op.open.handle, op.open.err = _open_sync(op.l, op.open.path, op.open.dir, op.open.mode, op.open.perm)
	if op.open.err == nil {
		op._impl.flags += {.Owns_Fd}
	}
}

stat_exec :: proc(op: ^Operation) {
	assert(op.type == .Stat)

	stat: posix.stat_t
	if posix.fstat(op.stat.handle, &stat) != .OK {
		op.stat.err = FS_Error(posix.errno())
		return
	}

	op.stat.type = .Undetermined
	switch {
	case posix.S_ISBLK(stat.st_mode) || posix.S_ISCHR(stat.st_mode):
		op.stat.type = .Device
	case posix.S_ISDIR(stat.st_mode):
		op.stat.type = .Directory
	case posix.S_ISFIFO(stat.st_mode) || posix.S_ISSOCK(stat.st_mode):
		op.stat.type = .Pipe_Or_Socket
	case posix.S_ISLNK(stat.st_mode):
		op.stat.type = .Symlink
	case posix.S_ISREG(stat.st_mode):
		op.stat.type = .Regular
	}

	op.stat.size = i64(stat.st_size)

	op.stat.last_modified = time.unix(i64(stat.st_mtim.tv_sec), i64(stat.st_mtim.tv_nsec))
}

is_dual_poll :: #force_inline proc(op: ^Operation) -> bool {
	return op.type == .Poll && op.poll.events == {.Receive, .Send}
}

op_next :: #force_inline proc(op: ^Operation, filter: kq.Filter) -> ^^Operation {
	if filter == .Write && is_dual_poll(op) {
		return &op.poll._impl.write_next
	}
	return &op._impl.next
}

op_prev :: #force_inline proc(op: ^Operation, filter: kq.Filter) -> ^^Operation {
	if filter == .Write && is_dual_poll(op) {
		return &op.poll._impl.write_prev
	}
	return &op._impl.prev
}

op_kernel_flag :: #force_inline proc(op: ^Operation, filter: kq.Filter) -> Operation_Flag {
	if filter == .Write && is_dual_poll(op) {
		return .For_Kernel_Write
	}
	return .For_Kernel
}

add_pending :: proc(op: ^Operation, filter: kq.Filter, ident: uintptr) {
	debug("adding pending", op.type)
	assert(op_next(op, filter)^ == nil)
	assert(op_prev(op, filter)^ == nil)
	op._impl.flags += {op_kernel_flag(op, filter)}

	_, val, just_inserted, err := map_entry(&op.l.submitted, Queue_Identifier{ ident = ident, filter = filter })
	ensure(err == nil, "allocation failure")
	if just_inserted {
		val^ = { head = op }

		append_pending(op.l, kq.KEvent {
			filter = filter,
			ident  = ident,
			flags  = {.Add, .Enable, .One_Shot},
			udata  = op,
		})
	} else {
		debug("already have this operation on the kqueue, bundling it")

		last := val.head
		for op_next(last, filter)^ != nil {
			last = op_next(last, filter)^
		}
		op_next(last, filter)^ = op
		op_prev(op, filter)^   = last
	}
}

append_pending :: #force_inline proc(l: ^Event_Loop, ev: kq.KEvent) {
	_, err := append(&l.pending, ev)
	ensure(err == nil, "allocation failure")
}

op_kq_ident_filter :: proc(target: ^Operation) -> (ident: uintptr, filter: kq.Filter, ok: bool) {
	#partial switch target.type {
	case .Accept:    return uintptr(target.accept.socket), .Read, true
	case .Dial:      return uintptr(target.dial.socket), .Write, true
	case .Read:      return uintptr(target.read.handle), .Read, true
	case .Write:     return uintptr(target.write.handle), .Write, true
	case .Recv:      return uintptr(net.any_socket_to_socket(target.recv.socket)), .Read, true
	case .Send:      return uintptr(net.any_socket_to_socket(target.send.socket)), .Write, true
	case .Send_File: return uintptr(target.sendfile.socket), .Write, true
	case .Poll:
		ident = uintptr(net.any_socket_to_socket(target.poll.socket))
		switch target.poll.events {
		case {.Receive}: return ident, .Read, true
		case {.Send}:    return ident, .Write, true
		}
	}
	return 0, .Read, false
}

unlink_submitted :: proc(target: ^Operation) {
	if is_dual_poll(target) {
		ident := uintptr(net.any_socket_to_socket(target.poll.socket))
		if .For_Kernel in target._impl.flags {
			unlink_submitted_filter(target, ident, .Read)
		}
		if .For_Kernel_Write in target._impl.flags {
			unlink_submitted_filter(target, ident, .Write)
		}
		return
	}

	ident, filter, ok := op_kq_ident_filter(target)
	if !ok {
		return
	}
	unlink_submitted_filter(target, ident, filter)
}

unlink_submitted_filter :: proc(target: ^Operation, ident: uintptr, filter: kq.Filter) {
	next_ptr := op_next(target, filter)
	prev_ptr := op_prev(target, filter)
	kflag    := op_kernel_flag(target, filter)

	// If there are other ops linked to this kevent, pull target out of the list instead of deleting.
	if next_ptr^ != nil || prev_ptr^ != nil {
		debug("removing target by pulling it out of the linked list, other ops depend on the kevent")

		if next_ptr^ != nil {
			op_prev(next_ptr^, filter)^ = prev_ptr^
		}

		if prev_ptr^ != nil {
			op_next(prev_ptr^, filter)^ = next_ptr^
		} else {
			debug("target was the head of the list, updating map to point at new head")

			_, vp, _, err := map_entry(&target.l.submitted, Queue_Identifier{ ident = ident, filter = filter })
			ensure(err == nil, "allocation failure")
			assert(vp.head == target)
			vp.head = next_ptr^

			updated := false
			for i := len(target.l.pending) - 1; i >= 0; i -= 1 {
				if target.l.pending[i].ident == ident && target.l.pending[i].filter == filter {
					if .Add in target.l.pending[i].flags {
						target.l.pending[i].udata = next_ptr^
						updated = true
					}
					break
				}
			}

			if !updated {
				append_pending(target.l, kq.KEvent{
					filter = filter,
					ident  = ident,
					flags  = {.Add, .Enable, .One_Shot},
					udata  = next_ptr^,
				})
			}
		}

		next_ptr^ = nil
		prev_ptr^ = nil
		target._impl.flags -= {kflag}
	} else if kflag in target._impl.flags {
		debug("adding delete event")

		_, entry := delete_key(&target.l.submitted, Queue_Identifier{ ident = ident, filter = filter })
		assert(entry.head == target)
		target._impl.flags -= {kflag}

		// Strip any unflushed .Add for this (ident, filter) so we never submit a stale udata.
		for i := len(target.l.pending) - 1; i >= 0; i -= 1 {
			ev := target.l.pending[i]
			if ev.ident == ident && ev.filter == filter {
				if .Add in ev.flags {
					ordered_remove(&target.l.pending, i)
				}
				break
			}
		}

		if entry.in_kernel {
			append_pending(target.l, kq.KEvent{
				ident  = ident,
				filter = filter,
				flags  = {.Delete, .Disable, .One_Shot},
			})
		}
	} else {
		debug("remove without delete event, because target is not in kernel")
	}
}

timeout_and_delete :: proc(target: ^Operation) {
	timers_set_op_timeout(target)
	unlink_submitted(target)
}

@(require_results)
endpoint_to_sockaddr :: proc(ep: Endpoint) -> (sockaddr: posix.sockaddr_storage) {
	switch a in ep.address {
	case IP4_Address:
		(^posix.sockaddr_in)(&sockaddr)^ = posix.sockaddr_in {
			sin_port = u16be(ep.port),
			sin_addr = transmute(posix.in_addr)a,
			sin_family = .INET,
			sin_len = size_of(posix.sockaddr_in),
		}
		return
	case IP6_Address:
		(^posix.sockaddr_in6)(&sockaddr)^ = posix.sockaddr_in6 {
			sin6_port = u16be(ep.port),
			sin6_addr = transmute(posix.in6_addr)a,
			sin6_family = .INET6,
			sin6_len = size_of(posix.sockaddr_in6),
		}
		return
	}
	unreachable()
}

@(require_results)
sockaddr_to_endpoint :: proc(native_addr: ^posix.sockaddr_storage) -> (ep: Endpoint) {
	#partial switch native_addr.ss_family {
	case .INET:
		addr := cast(^posix.sockaddr_in)native_addr
		port := int(addr.sin_port)
		ep = Endpoint {
			address = IP4_Address(transmute([4]byte)addr.sin_addr),
			port    = port,
		}
	case .INET6:
		addr := cast(^posix.sockaddr_in6)native_addr
		port := int(addr.sin6_port)
		ep = Endpoint {
			address = IP6_Address(transmute([8]u16be)addr.sin6_addr),
			port    = port,
		}
	case:
		panic("native_addr is neither IP4 or IP6 address")
	}
	return
}
