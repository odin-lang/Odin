#+private
package nbio

import "base:runtime"
import "base:intrinsics"

import "core:container/pool"
import "core:net"
import "core:reflect"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

@(private="file")
_cleanup_thread_event_loop :: proc() {
	l := &_tls_event_loop
	if l.refs > 0 {
		l.refs = 1
		_release_thread_event_loop()
	}
}

@(init, private)
init_thread_local_cleaner :: proc "contextless" () {
	runtime.add_thread_local_cleaner(_cleanup_thread_event_loop)
}

@(fini, private)
fini_thread_event_loop :: proc "contextless" () {
	if _tls_event_loop.refs > 0 {
		context = runtime.default_context()
		_cleanup_thread_event_loop()
	}
}

@(thread_local)
_tls_event_loop: Event_Loop

_acquire_thread_event_loop :: proc() -> General_Error {
	l := &_tls_event_loop
	if l.err == nil && l.refs == 0 {
		when ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32 && ODIN_OS != .Orca {
			allocator := runtime.default_wasm_allocator()
		} else {
			allocator := runtime.heap_allocator()
		}

		l.allocator = allocator

		if alloc_err := mpsc_init(&l.queue, 128, l.allocator); alloc_err != nil {
			l.err = .Allocation_Failed
			return l.err
		}
		defer if l.err != nil { mpsc_destroy(&l.queue, l.allocator) }

		if pool_err := pool.init(&l.operation_pool, "_pool_link"); pool_err != nil {
			l.err = .Allocation_Failed
			return l.err
		}
		defer if l.err != nil { pool.destroy(&l.operation_pool) }

		timers_init(&l.timers, l.allocator)
		defer if l.err != nil { timers_destroy(&l.timers) }

		l.err = _init(l, allocator)
	}

	if l.err != nil {
		return l.err
	}

	l.refs += 1
	return nil
}

_ensure_thread_event_loop :: proc() -> General_Error {
	l := &_tls_event_loop
	if l.refs > 0 {
		return l.err
	}
	return _acquire_thread_event_loop()
}

_release_thread_event_loop :: proc() {
	l := &_tls_event_loop
	if l.err != nil {
		assert(l.refs == 0)
		return
	}

	if l.refs > 0 {
		if l.refs == 1 {
			// Drain registered external work (e.g. cross-thread completions holding `l`)
			// before destroying `l.queue` and `l.operation_pool`.
			for sync.atomic_load_explicit(&l.external_work, .Acquire) > 0 {
				if err := _tick(l, NO_TIMEOUT); err != nil {
					break
				}
			}
		}
		l.refs -= 1
		if l.refs == 0 {
			_destroy(l)
			timers_destroy(&l.timers)
			mpsc_destroy(&l.queue, l.allocator)
			pool.destroy(&l.operation_pool)
			l^ = {}
		}
	}
}

_current_thread_event_loop :: #force_inline proc(loc := #caller_location) -> (^Event_Loop) {
	l := &_tls_event_loop

	if intrinsics.expect(l.refs == 0, false) {
		return nil
	}

	return l
}

_tick :: proc(l: ^Event_Loop, timeout: time.Duration, loc := #caller_location) -> (err: General_Error) {
	assert(l.now == {}, "cannot re-enter nbio event loop from inside a tick callback (avoid calling nbio.run/tick inside an event-loop callback)", loc)
	l.now = time.now()
	defer l.now = {}

	// Receive operations queued from other threads first.
	for {
		op := (^Operation)(mpsc_dequeue(&l.queue))
		if op == nil { break }
		_exec(op)
	}

	return __tick(l, timeout)
}

_num_waiting :: #force_inline proc(l: ^Event_Loop) -> int {
	return sync.atomic_load_explicit(&l.active_ops, .Acquire) + sync.atomic_load_explicit(&l.external_work, .Acquire)
}

_activate_op :: #force_inline proc(op: ^Operation) {
	op._state = .Active
	sync.atomic_add_explicit(&op.l.active_ops, 1, .Relaxed)
}

_pool_put :: #force_inline proc(op: ^Operation) {
	_bufs_delete_op(op)
	pool.put(&op.l.operation_pool, op)
}

recycle :: #force_inline proc(op: ^Operation) {
	if op._state == .Active {
		prev := sync.atomic_sub_explicit(&op.l.active_ops, 1, .Release)
		assert(prev > 0)
	}
	op._state = .Finished
	if !op.detached {
		_pool_put(op)
	}
}

_bufs_delete_op :: #force_inline proc(op: ^Operation) {
	#partial switch op.type {
	case .Send: bufs_delete(&op.send._impl.bufs, op.send.bufs, op.l.allocator)
	case .Recv: bufs_delete(&op.recv._impl.bufs, op.recv.bufs, op.l.allocator)
	}
}

_set_canceled_err :: proc(op: ^Operation) {
	switch op.type {
	case .Accept:
		op.accept.err = .Interrupted
	case .Close:
		op.close.err = .Canceled
	case .Dial:
		op.dial.err = Dial_Error.Interrupted
	case .Read:
		op.read.err = .Canceled
	case .Recv:
		switch _ in op.recv.socket {
		case TCP_Socket: op.recv.err = TCP_Recv_Error.Interrupted
		case UDP_Socket: op.recv.err = UDP_Recv_Error.Interrupted
		}
	case .Send:
		switch _ in op.send.socket {
		case TCP_Socket: op.send.err = TCP_Send_Error.Interrupted
		case UDP_Socket: op.send.err = UDP_Send_Error.Interrupted
		}
	case .Write:
		op.write.err = .Canceled
	case .Poll:
		op.poll.result = .Canceled
		op.poll.ready  = {}
	case .Send_File:
		op.sendfile.err = FS_Error.Canceled
	case .Open:
		op.open.err = .Canceled
	case .Stat:
		op.stat.err = .Canceled
	case .Timeout, ._Splice, .None:
	}
}

_finish_op :: proc(op: ^Operation) {
	if op.cb != nil {
		if op.canceled {
			_set_canceled_err(op)
		}
		op.cb(op)
	}
	recycle(op)
}

_listen_tcp :: proc(
	l: ^Event_Loop,
	endpoint: Endpoint,
	backlog := 1000,
	loc := #caller_location,
) -> (
	socket: TCP_Socket,
	err: Network_Error,
) {
	family := family_from_endpoint(endpoint)
	socket = create_tcp_socket(family, l, loc) or_return
	defer if err != nil { close(socket, l=l) }

	when ODIN_OS == .Windows {
		// On Windows, SO_REUSEADDR lets a second socket bind to a port that is already
		// being listened on, which would allow another process to hijack the endpoint.
		// Use SO_EXCLUSIVEADDRUSE instead, matching core:net's listen_tcp.
		_ = net.set_option(socket, .Exclusive_Addr_Use, true)
	} else {
		// Allow immediate rebinding after a crash while the old socket is in TIME_WAIT.
		_ = net.set_option(socket, .Reuse_Address, true)
	}

	bind(socket, endpoint) or_return

	_listen(socket, backlog) or_return
	return
}

_read_entire_file :: proc(l: ^Event_Loop, path: string, user_data: rawptr, cb: Read_Entire_File_Callback, allocator := context.allocator, dir := CWD) {
	open_poly3(path, user_data, cb, allocator, on_open, dir=dir, l=l)

	on_open :: proc(op: ^Operation, user_data: rawptr, cb: Read_Entire_File_Callback, allocator: runtime.Allocator) {
		if op.open.err != nil {
			cb(user_data, nil, {.Open, op.open.err})
			return
		}

		stat_poly3(op.open.handle, user_data, cb, allocator, on_stat)
	}

	on_stat :: proc(op: ^Operation, user_data: rawptr, cb: Read_Entire_File_Callback, allocator: runtime.Allocator) {
		if op.stat.err != nil {
			close(op.stat.handle)
			cb(user_data, nil, {.Stat, op.stat.err})
			return
		}

		if op.stat.type != .Regular {
			close(op.stat.handle)
			cb(user_data, nil, {.Stat, .Unsupported})
			return
		}

		buf, err := make([]byte, op.stat.size, allocator)
		if err != nil {
			close(op.stat.handle)
			cb(user_data, nil, {.Read, .Allocation_Failed})
			return
		}

		read_poly3(op.stat.handle, 0, buf, user_data, cb, allocator, on_read, all=true)
	}

	on_read :: proc(op: ^Operation, user_data: rawptr, cb: Read_Entire_File_Callback, allocator: runtime.Allocator) {
		close(op.read.handle)

		if op.read.err != nil {
			delete(op.read.buf, allocator)
			cb(user_data, nil, {.Read, op.read.err})
			return
		}

		assert(op.read.read == len(op.read.buf))
		cb(user_data, op.read.buf, {})
	}
}

_BACKEND_CONFIG :: #config(ODIN_NBIO_BACKEND, "auto")

NBIO_DEBUG :: #config(NBIO_DEBUG, false)

Debuggable :: union {
	Operation_Type,
	string,
	int,
	time.Time,
	time.Duration,
}

@(disabled=!NBIO_DEBUG)
debug :: proc(contents: ..Debuggable, location := #caller_location) {
	if context.logger.procedure == nil || .Debug < context.logger.lowest_level {
		return
	}

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	b: strings.Builder
	b.buf.allocator = context.temp_allocator

	strings.write_string(&b, "[nbio] ")

	for content, i in contents {
		switch val in content {
		case Operation_Type:
			name, _ := reflect.enum_name_from_value(val)
			strings.write_string(&b, name)
		case string:
			strings.write_string(&b, val)
		case int:
			strings.write_int(&b, val)
		case time.Duration:
			ms := time.duration_milliseconds(val)
			strings.write_f64(&b, ms, 'f')
			strings.write_string(&b, "ms")

		case time.Time:
			buf: [time.MIN_HMS_LEN+1]byte
			h, m, s, ns := time.precise_clock_from_time(val)
			buf[8] = '.'
			buf[7] = '0' + u8(s % 10); s /= 10
			buf[6] = '0' + u8(s)
			buf[5] = ':'
			buf[4] = '0' + u8(m % 10); m /= 10
			buf[3] = '0' + u8(m)
			buf[2] = ':'
			buf[1] = '0' + u8(h % 10); h /= 10
			buf[0] = '0' + u8(h)

			strings.write_string(&b, string(buf[:]))
			strings.write_int(&b, ns)
		}

		if i < len(contents)-1 {
			strings.write_byte(&b, ' ')
		}
	}

	context.logger.procedure(context.logger.data, .Debug, strings.to_string(b), context.logger.options, location)
}

warn :: proc(text: string, location := #caller_location) {
	if context.logger.procedure == nil || .Warning < context.logger.lowest_level {
		return
	}

	context.logger.procedure(context.logger.data, .Warning, text, context.logger.options, location)
}

/*
In order to:
1. Not require the caller to allocate their buffers (`op.send.bufs` and `op.recv.bufs` can be stack allocated)
2. Have `op.send.bufs` and `op.recv.bufs` be valid and the same content in the callback as when called
3. Be able to facilitate the `all` option, which requires mutating the slices (advancing them)
4. Constraint single send/recv syscalls to MAX_RW bytes

We need to copy the input buffers twice, once for a stable copy returned to the user,
and one for the working copy that we mutate with `all` set.
*/

Bufs :: struct($N: int) {
	backing: [N][]byte,
	working: struct #raw_union {
		small: [N][]byte,
		big:   [][]byte,
	},
	total:   int,
}

bufs_init :: proc(bufs: ^Bufs($N), orig: ^[][]byte, allocator: runtime.Allocator) -> runtime.Allocator_Error {
	total := 0
	for buf in orig^ {
		total += len(buf)
	}
	bufs.total = total

	if len(orig) > N {
		backing := make([][]byte, len(orig)*2, allocator) or_return
		bufs.working.big = backing[len(orig):]
		copy(bufs.working.big, orig^)
		copy(backing, orig^)
		orig^ = backing[:len(orig)]
		return nil
	}

	copy(bufs.backing[:], orig^)
	orig^ = bufs.backing[:len(orig)]
	return nil
}

bufs_delete :: proc(bufs: ^Bufs($N), orig: [][]byte, allocator: runtime.Allocator) {
	if len(orig) > N && raw_data(bufs.working.big) != nil {
		backing := raw_data(orig)[:len(orig)*2]
		delete(backing, allocator)
	}
}

@(require_results)
bufs_to_process :: proc(bufs: ^Bufs($N), orig: [][]byte, processed: int) -> (working: [][]byte, total: int) {
	if len(orig) > N {
		// Reset to length and contents of backing, so a previous modification is removed.
		(^runtime.Raw_Slice)(&bufs.working.big).len = len(orig)
		copy(bufs.working.big, orig)
		working = bufs.working.big
	} else {
		copy(bufs.working.small[:], orig)
		working = bufs.working.small[:len(orig)]
	}

	return advance_and_constrain_bufs(working, processed)
}

@(require_results)
advance_and_constrain_bufs :: proc(bufs: [][]byte, processed: int) -> (constrained: [][]byte, total: int) {
	constrained = slice.advance_slices(bufs, processed)
	for buf in constrained {
		total += len(buf)
	}

	for n := total; n > MAX_RW; {
		last := &constrained[len(constrained)-1]
		take := min(len(last), n-MAX_RW)
		last^ = last[:len(last)-take]
		if len(last) == 0 {
			constrained = constrained[:len(constrained)-1]
		}
		n -= take
	}

	return
}
