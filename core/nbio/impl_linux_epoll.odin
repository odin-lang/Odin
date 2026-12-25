#+build linux
#+private file
package nbio

import "core:container/queue"
import "core:mem"
import "core:net"
import "core:sys/linux"
import "core:time"

@(private="package")
Epoll_Event_Loop :: struct {
	epfd:           linux.Fd,
	use_epoll_wait: bool,
	gen:            u32,
	fds:            map[linux.Fd]Epoll_Fd_State,
	dirty_fds:      [dynamic]linux.Fd,
	completed:      queue.Queue(^Operation),
}

@(private="package")
Epoll_Operation :: struct {
	next:  ^Operation,
	prev:  ^Operation,
	flags: Epoll_Op_Flags,
	gen:   u32,
}

Epoll_Op_Flag :: enum u32 {
	Owns_Fd,
	In_Readers,
	In_Writers,
	In_Both,
}
Epoll_Op_Flags :: bit_set[Epoll_Op_Flag; u32]

Watch_Mode :: enum {
	Read,
	Write,
	Read_Write,
}

Epoll_Op_List :: struct {
	head: ^Operation,
	tail: ^Operation,
}

Epoll_Fd_State :: struct {
	readers:    Epoll_Op_List,
	writers:    Epoll_Op_List,
	poll_both:  Epoll_Op_List,
	registered: linux.EPoll_Event_Set,
	dirty:      bool,
}

Op_Result :: enum {
	Done,
	Pending,
}

@(private="package")
epoll_init :: proc(l: ^Event_Loop, alloc: mem.Allocator) -> (err: General_Error) {
	// Zero union storage in case a failed `uring_init` partially populated `l.uring`.
	l.epoll = {}

	epfd, eerr := linux.epoll_create1({.FDCLOEXEC})
	if eerr != nil {
		err = General_Error(eerr)
		return
	}
	defer if err != nil { linux.close(epfd) }

	wake_fd, werr := linux.eventfd(0, {.CLOEXEC, .NONBLOCK})
	if werr != nil {
		err = General_Error(werr)
		return
	}
	defer if err != nil { linux.close(wake_fd) }

	wake_ev := linux.EPoll_Event{
		events = {.IN},
		data   = {fd = wake_fd},
	}
	if cerr := linux.epoll_ctl(epfd, .ADD, wake_fd, &wake_ev); cerr != nil {
		err = General_Error(cerr)
		return
	}

	if qerr := queue.init(&l.epoll.completed, allocator = alloc); qerr != nil {
		err = .Allocation_Failed
		return
	}
	defer if err != nil { queue.destroy(&l.epoll.completed) }

	l.wake_fd                   = wake_fd
	l.epoll.epfd                = epfd
	l.epoll.fds.allocator       = alloc
	l.epoll.dirty_fds.allocator = alloc

	return nil
}

@(private="package")
epoll_destroy :: proc(l: ^Event_Loop) {
	for op in queue.pop_front_safe(&l.epoll.completed) {
		if op.type == .Close && !op.canceled {
			if fd, ok := closable_to_fd(op.close.subject); ok {
				_ = linux.close(fd)
			}
		} else {
			cleanup_op_handles(op, destroy = true)
		}
		_bufs_delete_op(op)
	}
	for _, state in l.epoll.fds {
		for op := state.readers.head; op != nil; op = op._impl.epoll.next {
			cleanup_op_handles(op, destroy = true)
			_bufs_delete_op(op)
		}
		for op := state.writers.head; op != nil; op = op._impl.epoll.next {
			cleanup_op_handles(op, destroy = true)
			_bufs_delete_op(op)
		}
		for op := state.poll_both.head; op != nil; op = op._impl.epoll.next {
			cleanup_op_handles(op, destroy = true)
			_bufs_delete_op(op)
		}
	}

	queue.destroy(&l.epoll.completed)
	delete(l.epoll.dirty_fds)
	delete(l.epoll.fds)
	linux.close(l.wake_fd)
	linux.close(l.epoll.epfd)
}

@(private="package")
epoll_tick :: proc(l: ^Event_Loop, timeout: time.Duration) -> General_Error {
	debug("tick")

	completed_n := queue.len(l.epoll.completed)
	if completed_n > 0 {
		for _ in 0 ..< completed_n {
			op := queue.pop_front(&l.epoll.completed)

			if op.canceled {
				cleanup_op_handles(op)
				_finish_op(op)
				continue
			}

			#partial switch op.type {
			case .Stat:  stat_exec(op)
			case .Close: close_exec(op)
			}

			_finish_op(op)
		}
	}

	expired_n := check_timeouts(l)
	flush_dirty_fds(l)

	if _num_waiting(l) == 0 && mpsc_count(&l.queue) == 0 {
		return nil
	}

	wait_timeout: time.Duration
	if completed_n > 0 || expired_n > 0 || queue.len(l.epoll.completed) > 0 || mpsc_count(&l.queue) > 0 {
		wait_timeout = 0
	} else {
		wait_timeout = timers_next_timeout(l, timeout)
	}

	wait_end: time.Time
	if wait_timeout > 0 {
		wait_end = time.time_add(l.now, wait_timeout)
	}

	l.epoll.gen += 1

	events_buf: [128]linux.EPoll_Event = ---
	for {
		count, werr := epoll_wait_timeout(l, events_buf[:], wait_timeout)
		if werr == .EINTR {
			if mpsc_count(&l.queue) > 0 {
				if wait_timeout != 0 {
					l.now = time.now()
				}
				break
			}
			if wait_timeout > 0 {
				now := time.now()
				wait_timeout = max(time.Duration(0), time.diff(now, wait_end))
				if wait_timeout == 0 {
					l.now = now
					break
				}
			}
			continue
		} else if werr != nil {
			return General_Error(werr)
		}

		if wait_timeout != 0 {
			l.now = time.now()
		}

		for ev in events_buf[:count] {
			if ev.data.fd == l.wake_fd {
				for {
					buf: [8]byte
					_, rerr := linux.read(l.wake_fd, buf[:])
					if rerr == .EINTR {
						continue
					}
					break
				}
				debug("woken up")
				continue
			}

			handle_fd_ready(l, ev.data.fd, ev.events)
		}

		break
	}

	check_timeouts(l)
	return nil
}

@(private="package")
epoll_exec :: proc(op: ^Operation) {
	assert(op.l == &_tls_event_loop)
	debug("exec", op.type)

	result: Op_Result
	switch op.type {
	case .Accept:    result = accept_exec(op)
	case .Dial:      result = dial_exec(op)
	case .Recv:      result = recv_exec(op)
	case .Send:      result = send_exec(op)
	case .Send_File: result = sendfile_exec(op, allow_progress_cb = false)
	case .Read:      result = read_exec(op)
	case .Write:     result = write_exec(op)
	case .Poll:
		if op.poll.events == {} {
			op.poll.result = .Invalid_Argument
			result = .Done
		} else {
			result = .Pending
		}
	case .Timeout:   result = timeout_exec(op)
	case .Open:
		open_exec(op)
		result = .Done
	case .Stat, .Close:
		// Executed in completed drain on the next tick so immediate remove() skips the syscall.
		result = .Done
	case .None, ._Splice:
		unreachable()
	}

	if result == .Done {
		push_completed(op.l, op)
	} else if op.type != .Timeout {
		fd, mode, expires, ok := op_watch_info(op)
		assert(ok)
		watch_fd(op.l, fd, mode, op)
		timers_add(op.l, op, expires)
	}
}

push_completed :: proc(l: ^Event_Loop, op: ^Operation) {
	_, qerr := queue.push_back(&l.epoll.completed, op)
	ensure(qerr == nil, "completed queue allocation failure")
}

@(private="package")
epoll_cancel :: proc(target: ^Operation, was_submitted: bool) {
	assert(target != nil)
	debug("cancel", target.type)

	if !was_submitted {
		push_completed(target.l, target)
		return
	}

	was_armed := timers_remove(target.l, target)

	if target._impl.epoll.flags & {.In_Readers, .In_Writers, .In_Both} != {} {
		unwatch_op(target.l, target)
		if target.cb == nil {
			cleanup_op_handles(target)
			_finish_op(target)
		} else {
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

	// If in completed queue or currently executing, `epoll_tick` / `run_ready_list` will finish it.
}

epoll_wait_timeout :: proc(l: ^Event_Loop, events: []linux.EPoll_Event, timeout: time.Duration) -> (i32, linux.Errno) {
	if !l.epoll.use_epoll_wait {
		ts: linux.Time_Spec
		ts_ptr: ^linux.Time_Spec
		if timeout >= 0 {
			ts = ns_to_time_spec(i64(timeout))
			ts_ptr = &ts
		}
		n, err := linux.epoll_pwait2(l.epoll.epfd, raw_data(events), i32(len(events)), ts_ptr, nil)
		if err != .ENOSYS && err != .EPERM && err != .EACCES {
			return n, err
		}
		l.epoll.use_epoll_wait = true
	}

	timeout_ms: i32 = -1
	if timeout == 0 {
		timeout_ms = 0
	} else if timeout > 0 {
		timeout_ms = i32(min(timers_duration_ceil_ms(timeout), i64(max(i32))))
	}
	return linux.epoll_wait(l.epoll.epfd, raw_data(events), i32(len(events)), timeout_ms)
}

op_list_push_front :: proc(list: ^Epoll_Op_List, op: ^Operation) {
	assert(op._impl.epoll.next == nil)
	assert(op._impl.epoll.prev == nil)
	op._impl.epoll.next = list.head
	if list.head != nil {
		list.head._impl.epoll.prev = op
	} else {
		list.tail = op
	}
	list.head = op
}

op_list_push_back :: proc(list: ^Epoll_Op_List, op: ^Operation) {
	assert(op._impl.epoll.next == nil)
	assert(op._impl.epoll.prev == nil)
	op._impl.epoll.prev = list.tail
	if list.tail != nil {
		list.tail._impl.epoll.next = op
	} else {
		list.head = op
	}
	list.tail = op
}

op_list_remove :: proc(list: ^Epoll_Op_List, op: ^Operation) {
	if op._impl.epoll.prev != nil {
		op._impl.epoll.prev._impl.epoll.next = op._impl.epoll.next
	} else {
		list.head = op._impl.epoll.next
	}
	if op._impl.epoll.next != nil {
		op._impl.epoll.next._impl.epoll.prev = op._impl.epoll.prev
	} else {
		list.tail = op._impl.epoll.prev
	}
	op._impl.epoll.prev = nil
	op._impl.epoll.next = nil
}

fd_desired_events :: #force_inline proc(state: ^Epoll_Fd_State) -> (desired: linux.EPoll_Event_Set) {
	if state.readers.head != nil || state.poll_both.head != nil { desired += {.IN} }
	if state.writers.head != nil || state.poll_both.head != nil { desired += {.OUT} }
	return
}

mark_dirty :: proc(l: ^Event_Loop, fd: linux.Fd, state: ^Epoll_Fd_State) {
	if !state.dirty {
		state.dirty = true
		_, err := append(&l.epoll.dirty_fds, fd)
		ensure(err == nil, "dirty_fds allocation failure")
	}
}

watch_fd :: proc(l: ^Event_Loop, fd: linux.Fd, mode: Watch_Mode, op: ^Operation, push_front := false) {
	_, state, _, err := map_entry(&l.epoll.fds, fd)
	ensure(err == nil, "fds map allocation failure")

	op._impl.epoll.gen = l.epoll.gen
	list: ^Epoll_Op_List
	needed: linux.EPoll_Event_Set
	switch mode {
	case .Read:
		list = &state.readers
		op._impl.epoll.flags += {.In_Readers}
		needed = {.IN}
	case .Write:
		list = &state.writers
		op._impl.epoll.flags += {.In_Writers}
		needed = {.OUT}
	case .Read_Write:
		list = &state.poll_both
		op._impl.epoll.flags += {.In_Both}
		needed = {.IN, .OUT}
	}

	if push_front {
		op_list_push_front(list, op)
	} else {
		op_list_push_back(list, op)
	}

	if needed & state.registered != needed {
		mark_dirty(l, fd, state)
	}
}

unwatch_op :: proc(l: ^Event_Loop, op: ^Operation) {
	fd, _, _, ok := op_watch_info(op)
	assert(ok)
	state := &l.epoll.fds[fd]
	assert(state != nil)

	list: ^Epoll_Op_List
	switch {
	case .In_Both in op._impl.epoll.flags:
		list = &state.poll_both
	case .In_Writers in op._impl.epoll.flags:
		list = &state.writers
	case:
		list = &state.readers
	}
	op_list_remove(list, op)
	op._impl.epoll.flags -= {.In_Readers, .In_Writers, .In_Both}

	if list.head == nil {
		if fd_desired_events(state) != state.registered {
			mark_dirty(l, fd, state)
		}
	}
}

@(private="package")
epoll_forget_fd :: proc(l: ^Event_Loop, fd: linux.Fd) {
	forget_fd(l, fd)
}

forget_fd :: proc(l: ^Event_Loop, fd: linux.Fd) {
	state := &l.epoll.fds[fd]
	if state == nil {
		return
	}
	if state.registered != {} {
		_ = linux.epoll_ctl(l.epoll.epfd, .DEL, fd, nil)
	}
	readers   := state.readers.head
	writers   := state.writers.head
	poll_both := state.poll_both.head
	delete_key(&l.epoll.fds, fd)
	fail_fd_ops(l, readers, .EBADF)
	fail_fd_ops(l, writers, .EBADF)
	fail_fd_ops(l, poll_both, .EBADF)
}

close_fd :: proc(l: ^Event_Loop, fd: linux.Fd) -> linux.Errno {
	forget_fd(l, fd)
	return linux.close(fd)
}

close_dial_socket :: proc(op: ^Operation, destroy := false) {
	if .Owns_Fd in op._impl.epoll.flags {
		op._impl.epoll.flags -= {.Owns_Fd}
		if destroy {
			_ = linux.close(linux.Fd(op.dial.socket))
		} else {
			_ = close_fd(op.l, linux.Fd(op.dial.socket))
		}
		op.dial.socket = 0
	}
}

flush_dirty_fds :: proc(l: ^Event_Loop) {
	if len(l.epoll.dirty_fds) == 0 {
		return
	}

	for i := 0; i < len(l.epoll.dirty_fds); i += 1 {
		fd := l.epoll.dirty_fds[i]
		state := &l.epoll.fds[fd]
		if state == nil {
			continue
		}
		state.dirty = false

		desired := fd_desired_events(state)

		if desired != state.registered {
			ev := linux.EPoll_Event{
				events = desired,
				data   = {fd = fd},
			}
			cerr: linux.Errno
			if state.registered == {} {
				cerr = linux.epoll_ctl(l.epoll.epfd, .ADD, fd, &ev)
				if cerr == .EEXIST {
					cerr = linux.epoll_ctl(l.epoll.epfd, .MOD, fd, &ev)
				}
			} else if desired == {} {
				cerr = linux.epoll_ctl(l.epoll.epfd, .DEL, fd, nil)
				if cerr == .ENOENT || cerr == .EBADF {
					cerr = nil
				}
			} else {
				cerr = linux.epoll_ctl(l.epoll.epfd, .MOD, fd, &ev)
				if cerr == .ENOENT {
					cerr = linux.epoll_ctl(l.epoll.epfd, .ADD, fd, &ev)
				}
			}

			if cerr != nil {
				// Fail all pending operations on this invalid/unpollable fd so the loop never hangs.
				readers   := state.readers.head
				writers   := state.writers.head
				poll_both := state.poll_both.head
				delete_key(&l.epoll.fds, fd)
				fail_fd_ops(l, readers, cerr)
				fail_fd_ops(l, writers, cerr)
				fail_fd_ops(l, poll_both, cerr)
				continue
			}

			state.registered = desired
		}

		if state.registered == {} && state.readers.head == nil && state.writers.head == nil && state.poll_both.head == nil {
			delete_key(&l.epoll.fds, fd)
		}
	}

	clear(&l.epoll.dirty_fds)
}

fail_fd_ops :: proc(l: ^Event_Loop, head: ^Operation, errno: linux.Errno) {
	for op := head; op != nil; {
		next := op._impl.epoll.next
		op._impl.epoll.next = nil
		op._impl.epoll.prev = nil
		op._impl.epoll.flags -= {.In_Readers, .In_Writers, .In_Both}
		timers_remove(l, op)

		set_op_errno(op, errno)
		push_completed(l, op)
		op = next
	}
}

handle_fd_ready :: proc(l: ^Event_Loop, fd: linux.Fd, events: linux.EPoll_Event_Set) {
	if events & {.IN, .OUT, .ERR, .HUP} != {} {
		run_poll_both_list(l, fd, events)
	}
	if events & {.IN, .ERR, .HUP} != {} {
		run_ready_list(l, fd, is_write = false)
	}
	if events & {.OUT, .ERR, .HUP} != {} {
		run_ready_list(l, fd, is_write = true)
	}
}

run_poll_both_list :: proc(l: ^Event_Loop, fd: linux.Fd, events: linux.EPoll_Event_Set) {
	ready: Poll_Events
	if events & {.IN, .ERR, .HUP}  != {} { ready += {.Receive} }
	if events & {.OUT, .ERR, .HUP} != {} { ready += {.Send} }

	for {
		state := &l.epoll.fds[fd]
		if state == nil {
			break
		}
		op := state.poll_both.head
		if op == nil {
			if fd_desired_events(state) != state.registered {
				mark_dirty(l, fd, state)
			}
			break
		}
		if op._impl.epoll.gen == l.epoll.gen {
			break
		}

		op_list_remove(&state.poll_both, op)
		op._impl.epoll.flags -= {.In_Both}
		op.poll.result = .Ready
		op.poll.ready  = ready & op.poll.events

		timers_remove(l, op)
		_finish_op(op)
	}
}

run_ready_list :: proc(l: ^Event_Loop, fd: linux.Fd, is_write: bool) {
	for {
		// Re-lookup every iteration: callbacks may insert other fds and rehash `l.epoll.fds`.
		state := &l.epoll.fds[fd]
		if state == nil {
			break
		}
		list := &state.writers if is_write else &state.readers
		op := list.head
		if op == nil {
			flag := linux.EPoll_Event_Kind.OUT if is_write else .IN
			if flag in state.registered && state.poll_both.head == nil {
				mark_dirty(l, fd, state)
			}
			break
		}
		if op._impl.epoll.gen == l.epoll.gen {
			break
		}

		op_list_remove(list, op)
		op._impl.epoll.flags -= {.In_Readers, .In_Writers, .In_Both}

		result: Op_Result
		#partial switch op.type {
		case .Accept:    result = accept_exec(op)
		case .Dial:      result = dial_exec(op)
		case .Recv:      result = recv_exec(op)
		case .Send:      result = send_exec(op)
		case .Send_File: result = sendfile_exec(op, allow_progress_cb = true)
		case .Read:      result = read_exec(op)
		case .Write:     result = write_exec(op)
		case .Poll:
			op.poll.result = .Ready
			op.poll.ready  = {.Send} if is_write else {.Receive}
			result = .Done
		case:
			unreachable()
		}

		if result == .Pending && !op.canceled {
			watch_fd(l, fd, .Write if is_write else .Read, op, push_front = true)
			break
		}

		timers_remove(l, op)
		_finish_op(op)
	}
}

check_timeouts :: proc(l: ^Event_Loop) -> (expired: int) {
	for expired < MAX_TIMERS_PER_TICK {
		op := timers_pop_expired(l) or_break
		expired += 1
		if op.type != .Timeout {
			if op._impl.epoll.flags & {.In_Readers, .In_Writers, .In_Both} != {} {
				unwatch_op(l, op)
			}
			timers_set_op_timeout(op)
			if op.type == .Dial {
				close_dial_socket(op)
			}
		}
		_finish_op(op)
	}
	return
}

cleanup_op_handles :: proc(op: ^Operation, destroy := false) {
	#partial switch op.type {
	case .Dial:
		if op.dial.err == nil {
			close_dial_socket(op, destroy)
		}
		op.dial.socket = 0
	case .Accept:
		if .Owns_Fd in op._impl.epoll.flags && op.accept.err == nil {
			op._impl.epoll.flags -= {.Owns_Fd}
			if destroy {
				_ = linux.close(linux.Fd(op.accept.client))
			} else {
				_ = close_fd(op.l, linux.Fd(op.accept.client))
			}
		}
		op.accept.client = 0
	case .Open:
		if .Owns_Fd in op._impl.epoll.flags && op.open.err == nil {
			op._impl.epoll.flags -= {.Owns_Fd}
			if destroy {
				_ = linux.close(op.open.handle)
			} else {
				_ = close_fd(op.l, op.open.handle)
			}
		}
		op.open.handle = 0
	}
}

op_watch_info :: proc(op: ^Operation) -> (fd: linux.Fd, mode: Watch_Mode, expires: time.Time, ok: bool) {
	#partial switch op.type {
	case .Accept:    return linux.Fd(op.accept.socket), .Read, op.accept.expires, true
	case .Dial:      return linux.Fd(op.dial.socket), .Write, op.dial.expires, true
	case .Read:      return op.read.handle, .Read, op.read.expires, true
	case .Write:     return op.write.handle, .Write, op.write.expires, true
	case .Recv:      return linux.Fd(net.any_socket_to_socket(op.recv.socket)), .Read, op.recv.expires, true
	case .Send:      return linux.Fd(net.any_socket_to_socket(op.send.socket)), .Write, op.send.expires, true
	case .Send_File: return linux.Fd(op.sendfile.socket), .Write, op.sendfile.expires, true
	case .Poll:
		poll_mode: Watch_Mode
		switch op.poll.events {
		case {.Receive}:        poll_mode = .Read
		case {.Send}:           poll_mode = .Write
		case {.Receive, .Send}: poll_mode = .Read_Write
		case:                   return -1, .Read, {}, false
		}
		return linux.Fd(net.any_socket_to_socket(op.poll.socket)), poll_mode, op.poll.expires, true
	}
	return -1, .Read, {}, false
}

set_op_errno :: proc(op: ^Operation, errno: linux.Errno) {
	#partial switch op.type {
	case .Poll:
		#partial switch errno {
		case .EBADF, .EINVAL: op.poll.result = .Invalid_Argument
		case:                 op.poll.result = .Error
		}
	case .Accept:
		op.accept.err = net._accept_error(errno)
	case .Dial:
		op.dial.err = net._dial_error(errno)
		close_dial_socket(op)
	case .Read:
		op.read.err = FS_Error(errno)
	case .Write:
		op.write.err = FS_Error(errno)
	case .Recv:
		switch _ in op.recv.socket {
		case TCP_Socket: op.recv.err = net._tcp_recv_error(errno)
		case UDP_Socket: op.recv.err = net._udp_recv_error(errno)
		}
	case .Send:
		switch _ in op.send.socket {
		case TCP_Socket: op.send.err = net._tcp_send_error(errno)
		case UDP_Socket: op.send.err = net._udp_send_error(errno)
		}
	case .Send_File:
		op.sendfile.err = net._tcp_send_error(errno)
	}
}

@(require_results)
accept_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Accept)

	for {
		sockaddr: linux.Sock_Addr_Any
		client, err := linux.accept(linux.Fd(op.accept.socket), &sockaddr, {.NONBLOCK})
		if err == .EINTR {
			continue
		}
		if err == .EAGAIN {
			return .Pending
		}
		if err != nil {
			set_op_errno(op, err)
			return .Done
		}

		forget_fd(op.l, client)
		op.accept.client = TCP_Socket(client)
		op._impl.epoll.flags += {.Owns_Fd}
		op.accept.client_endpoint = sockaddr_to_endpoint(&sockaddr)
		return .Done
	}
}

@(require_results)
dial_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Dial)

	if .Owns_Fd in op._impl.epoll.flags {
		// Connect completed asynchronously; check SO_ERROR.
		so_err: linux.Errno
		_, gerr := linux.getsockopt(linux.Fd(op.dial.socket), linux.SOL_SOCKET, .ERROR, &so_err)
		if gerr != nil {
			so_err = gerr
		}
		if so_err != nil {
			set_op_errno(op, so_err)
		}
		return .Done
	}

	if op.dial.endpoint.port == 0 {
		op.dial.err = .Port_Required
		return .Done
	}

	sock, serr := _create_socket(op.l, family_from_endpoint(op.dial.endpoint), .TCP)
	if serr != nil {
		op.dial.err = serr
		return .Done
	}
	op.dial.socket = sock.(TCP_Socket)
	op._impl.epoll.flags += {.Owns_Fd}

	sockaddr := endpoint_to_sockaddr(linux.Sock_Addr_Any, op.dial.endpoint)
	err := linux.connect(linux.Fd(op.dial.socket), &sockaddr)
	if err == .EINPROGRESS || err == .EINTR {
		return .Pending
	}
	if err != nil {
		set_op_errno(op, err)
	}
	return .Done
}

@(require_results)
send_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Send)

	if op.send.err != nil {
		return .Done
	}

	for {
		bufs, total := bufs_to_process(&op.send._impl.bufs, op.send.bufs, op.send.sent)

		n: int
		err: linux.Errno
		switch sock in op.send.socket {
		case TCP_Socket:
			fd := linux.Fd(sock)
			if len(bufs) == 1 {
				n, err = linux.send(fd, bufs[0], {.NOSIGNAL})
			} else {
				msg := linux.Msg_Hdr{iov = transmute([]linux.IO_Vec)bufs}
				n, err = linux.sendmsg(fd, &msg, {.NOSIGNAL})
			}
		case UDP_Socket:
			fd := linux.Fd(sock)
			endpoint := endpoint_to_sockaddr(Sock_Addr_Ip, op.send.endpoint)
			msg := linux.Msg_Hdr{
				iov     = transmute([]linux.IO_Vec)bufs,
				name    = &endpoint,
				namelen = size_of(endpoint),
			}
			n, err = linux.sendmsg(fd, &msg, {.NOSIGNAL})
		}

		if err == .EINTR {
			continue
		}
		if err == .EAGAIN {
			return .Pending
		}
		if err != nil {
			set_op_errno(op, err)
			return .Done
		}

		op.send.sent += n
		if op.send.all && n > 0 && n < total {
			continue
		}
		return .Done
	}
}

@(require_results)
recv_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Recv)

	if op.recv.err != nil {
		return .Done
	}

	_, is_tcp := op.recv.socket.(TCP_Socket)

	for {
		bufs, total := bufs_to_process(&op.recv._impl.bufs, op.recv.bufs, op.recv.received)

		n: int
		err: linux.Errno
		addr_out: Sock_Addr_Ip
		switch sock in op.recv.socket {
		case TCP_Socket:
			fd := linux.Fd(sock)
			if len(bufs) == 1 {
				n, err = linux.recv(fd, bufs[0], {.NOSIGNAL})
			} else {
				msg := linux.Msg_Hdr{iov = transmute([]linux.IO_Vec)bufs}
				n, err = linux.recvmsg(fd, &msg, {.NOSIGNAL})
			}
		case UDP_Socket:
			fd := linux.Fd(sock)
			msg := linux.Msg_Hdr{
				iov     = transmute([]linux.IO_Vec)bufs,
				name    = &addr_out,
				namelen = size_of(addr_out),
			}
			n, err = linux.recvmsg(fd, &msg, {.NOSIGNAL})
		}

		if err == .EINTR {
			continue
		}
		if err == .EAGAIN {
			return .Pending
		}
		if err != nil {
			set_op_errno(op, err)
			return .Done
		}

		op.recv.received += n
		if !is_tcp {
			op.recv.source = sockaddr_to_endpoint(&addr_out)
			return .Done
		}
		if n == 0 {
			return .Done
		}
		if op.recv.all && n < total {
			continue
		}
		return .Done
	}
}

@(require_results)
sendfile_exec :: proc(op: ^Operation, allow_progress_cb: bool) -> Op_Result {
	assert(op.type == .Send_File)

	if op.sendfile.err != nil {
		return .Done
	}

	if op.sendfile.nbytes == SEND_ENTIRE_FILE {
		st: linux.Stat
		if serr := linux.fstat(op.sendfile.file, &st); serr != nil {
			op.sendfile.err = FS_Error(serr)
			return .Done
		}
		if !linux.S_ISREG(st.mode) {
			op.sendfile.err = FS_Error.Invalid_Argument
			return .Done
		}
		op.sendfile.nbytes = int(i64(st.size) - i64(op.sendfile.offset))
		if op.sendfile.nbytes <= 0 {
			op.sendfile.err = FS_Error.Invalid_Argument
			return .Done
		}
	}

	for op.sendfile.sent < op.sendfile.nbytes {
		off := i64(op.sendfile.offset + op.sendfile.sent)
		rem := uint(min(op.sendfile.nbytes - op.sendfile.sent, MAX_RW))

		n, err := linux.sendfile(linux.Fd(op.sendfile.socket), op.sendfile.file, &off, rem)
		if err == .EINTR {
			continue
		}
		if err == .EAGAIN {
			return .Pending
		}
		if err != nil {
			set_op_errno(op, err)
			return .Done
		}
		if n == 0 {
			op.sendfile.err = FS_Error.EOF
			return .Done
		}

		op.sendfile.sent += n
		if op.sendfile.sent < op.sendfile.nbytes && allow_progress_cb && op.sendfile.progress_updates && !op.canceled {
			op.cb(op)
			if op.canceled {
				return .Done
			}
		}
	}

	return .Done
}

@(require_results)
read_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Read)

	for {
		to_read := op.read.buf[op.read.read:]
		to_read  = to_read[:min(MAX_RW, len(to_read))]

		n: int
		err: linux.Errno
		if op.read._impl.non_seekable {
			n, err = linux.read(op.read.handle, to_read)
		} else {
			n, err = linux.pread(op.read.handle, to_read, i64(op.read.offset) + i64(op.read.read))
			if err == .ESPIPE && op.read.offset == 0 {
				op.read._impl.non_seekable = true
				n, err = linux.read(op.read.handle, to_read)
			}
		}

		if err == .EINTR {
			continue
		}
		if err == .EAGAIN {
			return .Pending
		}
		if err != nil {
			set_op_errno(op, err)
			return .Done
		}
		if n == 0 {
			if op.read.read == 0 {
				op.read.err = .EOF
			}
			return .Done
		}

		op.read.read += n
		if op.read.all && op.read.read < len(op.read.buf) {
			continue
		}
		return .Done
	}
}

@(require_results)
write_exec :: proc(op: ^Operation) -> Op_Result {
	assert(op.type == .Write)

	for {
		to_write := op.write.buf[op.write.written:]
		to_write  = to_write[:min(MAX_RW, len(to_write))]

		n: int
		err: linux.Errno
		if op.write._impl.non_seekable {
			n, err = linux.write(op.write.handle, to_write)
		} else {
			n, err = linux.pwrite(op.write.handle, to_write, i64(op.write.offset) + i64(op.write.written))
			if err == .ESPIPE && op.write.offset == 0 {
				op.write._impl.non_seekable = true
				n, err = linux.write(op.write.handle, to_write)
			}
		}

		if err == .EINTR {
			continue
		}
		if err == .EAGAIN {
			return .Pending
		}
		if err != nil {
			set_op_errno(op, err)
			return .Done
		}

		op.write.written += n
		if op.write.all && op.write.written < len(op.write.buf) {
			continue
		}
		return .Done
	}
}

@(require_results)
timeout_exec :: proc(op: ^Operation) -> Op_Result {
	return .Pending if timers_arm_timeout_op(op) else .Done
}

open_exec :: proc(op: ^Operation) {
	assert(op.type == .Open)
	op.open.handle, op.open.err = _open_sync(op.l, op.open.path, op.open.dir, op.open.mode, op.open.perm)
	if op.open.err == nil {
		op._impl.epoll.flags += {.Owns_Fd}
	}
}

stat_exec :: proc(op: ^Operation) {
	assert(op.type == .Stat)

	st: linux.Stat
	if err := linux.fstat(op.stat.handle, &st); err != nil {
		op.stat.err = FS_Error(err)
		return
	}

	op.stat.type = file_type_from_mode(st.mode)
	op.stat.size = i64(st.size)
	op.stat.last_modified = time.unix(i64(st.mtime.time_sec), i64(st.mtime.time_nsec))
}

close_exec :: proc(op: ^Operation) {
	assert(op.type == .Close)

	fd, ok := closable_to_fd(op.close.subject)
	if !ok {
		op.close.err = .Invalid_Argument
		return
	}

	if err := close_fd(op.l, fd); err != nil {
		op.close.err = FS_Error(err)
	}
}
