package nbio

import "base:intrinsics"
import "base:runtime"

import "core:container/pool"
import "core:net"
import "core:sync"
import "core:time"

/*
If the package is fully supported on the current target. If it is not it will compile but work
in a matter where things are unimplemented.

Additionally if it is `FULLY_SUPPORTED` it may still return `.Unsupported` in `acquire_thread_event_loop`
If the target does not support the needed syscalls for operating the package.
*/
FULLY_SUPPORTED :: _FULLY_SUPPORTED

/*
The underlying platform I/O backend used by an event loop.
*/
Backend :: enum {
	None,     // No event loop acquired on the thread.
	IO_Uring, // Linux io_uring.
	EPoll,    // Linux epoll.
	KQueue,   // Darwin / FreeBSD / OpenBSD / NetBSD kqueue.
	IOCP,     // Windows I/O Completion Ports.
	Fallback, // Timer-only fallback stub for unsupported targets.
}

/*
An event loop, one per thread, consider the fields private.
Do not copy.
*/
Event_Loop :: struct {
	using impl:  _Event_Loop,
	allocator:   runtime.Allocator,
	err:         General_Error,
	refs:        int,
	now:         time.Time,

	// Queue that is used to queue operations from another thread to be executed on this thread.
	queue: Multi_Producer_Single_Consumer,

	timers:         Timers,
	operation_pool: pool.Pool(Operation),
	active_ops:     int,
	external_work:  int,
}

Handle :: _Handle

// The maximum size of user arguments for an operation, can be increased at the cost of more RAM.
MAX_USER_ARGUMENTS :: #config(NBIO_MAX_USER_ARGUMENTS, 4)
#assert(MAX_USER_ARGUMENTS >= 4)

_Operation_State :: enum u8 {
	Prepared,
	Active,
	Finished,
}

Operation :: struct {
	cb:              Callback,
	user_data:       [MAX_USER_ARGUMENTS + 1]rawptr,
	detached:        bool,
	_state:          _Operation_State `fmt:"-"`,
	canceled:        bool,
	type:            Operation_Type,
	using specifics: Specifics,

	_impl:        _Operation `fmt:"-"`,
	_timer_index: u32        `fmt:"-"`,
	using _: struct #raw_union {
		_pool_link: ^Operation,
		l:          ^Event_Loop,
	},
}

Specifics :: struct #raw_union {
	accept:   Accept    `raw_union_tag:"type=.Accept"`,
	close:    Close     `raw_union_tag:"type=.Close"`,
	dial:     Dial      `raw_union_tag:"type=.Dial"`,
	read:     Read      `raw_union_tag:"type=.Read"`,
	recv:     Recv      `raw_union_tag:"type=.Recv"`,
	send:     Send      `raw_union_tag:"type=.Send"`,
	write:    Write     `raw_union_tag:"type=.Write"`,
	timeout:  Timeout   `raw_union_tag:"type=.Timeout"`,
	poll:     Poll      `raw_union_tag:"type=.Poll"`,
	sendfile: Send_File `raw_union_tag:"type=.Send_File"`,
	open:     Open      `raw_union_tag:"type=.Open"`,
	stat:     Stat      `raw_union_tag:"type=.Stat"`,

	_splice: _Splice `raw_union_tag:"type=._Splice"`,
}

Operation_Type :: enum i32 {
	None,
	Accept,
	Close,
	Dial,
	Read,
	Recv,
	Send,
	Write,
	Timeout,
	Poll,
	Send_File,
	Open,
	Stat,

	_Splice,
}

Callback :: #type proc(op: ^Operation)

/*
Initialize or increment the reference counted event loop for the current thread.
*/
acquire_thread_event_loop :: proc() -> General_Error {
	return _acquire_thread_event_loop()
}

/*
Ensures the current thread has an initialized event loop without adding a reference if one
is already active.

- If the caller already acquired the loop via `acquire_thread_event_loop`, this is a no-op,
  so their matching `release_thread_event_loop` retains full control over teardown.
- If no loop is active yet, initializes one (refs = 1) that stays alive across calls on this
  thread until thread exit (or an explicit `release_thread_event_loop`).
*/
ensure_thread_event_loop :: proc() -> General_Error {
	return _ensure_thread_event_loop()
}

/*
Destroy or decrease the reference counted event loop for the current thread.
*/
release_thread_event_loop :: proc() {
	_release_thread_event_loop()
}

current_thread_event_loop :: proc(loc := #caller_location) -> ^Event_Loop {
	return _current_thread_event_loop(loc)
}

/*
Returns the active I/O backend for the given event loop (or the current thread's event loop if `l` is nil),
or `.None` if no event loop is currently acquired.
*/
backend :: proc(l: ^Event_Loop = nil) -> Backend {
	l_ := l if l != nil else &_tls_event_loop
	if l_.refs == 0 {
		return .None
	}
	return _backend(l_)
}

/*
Each time you call this the implementation checks its state
and calls any callbacks which are ready. You would typically call this in a loop.

Blocks for up-to timeout waiting for events if there is nothing to do.
*/
tick :: proc(timeout: time.Duration = NO_TIMEOUT, loc := #caller_location) -> General_Error {
	l := &_tls_event_loop
	if l.refs == 0 { return nil }
	return _tick(l, timeout, loc)
}

/*
Runs the event loop by ticking in a loop until there is no more work to be done.
*/
run :: proc(loc := #caller_location) -> General_Error {
	l := &_tls_event_loop
	if l.refs == 0 { return nil }

	acquire_thread_event_loop()
	defer release_thread_event_loop()

	for num_waiting() > 0 {
		if errno := _tick(l, NO_TIMEOUT, loc); errno != nil {
			return errno
		}
	}
	return nil
}

/*
Runs the event loop by ticking in a loop until there is no more work to be done, or the flag `done` is `true`.
*/
run_until :: proc(done: ^bool, loc := #caller_location) -> General_Error {
	l := &_tls_event_loop
	if l.refs == 0 { return nil }

	acquire_thread_event_loop()
	defer release_thread_event_loop()

	for num_waiting() > 0 && !intrinsics.volatile_load(done) {
		if errno := _tick(l, NO_TIMEOUT, loc); errno != nil {
			return errno
		}
	}
	return nil
}

/*
Returns the number of in-progress operations to be completed on the event loop.
*/
num_waiting :: proc(l: Maybe(^Event_Loop) = nil) -> int {
	l_ := l.? or_else &_tls_event_loop
	if l_.refs == 0 { return 0 }
	return _num_waiting(l_)
}

/*
Registers a unit of external (non-nbio) pending work on `l` (defaults to the current
thread's event loop), keeping `num_waiting(l) > 0` so `run`, `run_until`, and blocking
`tick` stay alive until a matching `work_release` is called.

Thread-safe; pairs with `work_release`.
*/
work_acquire :: proc(l: ^Event_Loop = nil) {
	l_ := l if l != nil else _current_thread_event_loop()
	assert(l_ != nil && l_.refs > 0, "nbio.work_acquire called without an acquired event loop")
	sync.atomic_add_explicit(&l_.external_work, 1, .Relaxed)
}

/*
Releases a unit of external work previously registered with `work_acquire`.
If `l` is on another thread, wakes `l` (from a blocking `tick`, `run`, or `run_until`) when
`trigger_wake_up` is true, or when the external work count reaches zero.

Thread-safe.
*/
work_release :: proc(l: ^Event_Loop = nil, trigger_wake_up := true) {
	l_ := l if l != nil else _current_thread_event_loop()
	assert(l_ != nil && l_.refs > 0, "nbio.work_release called without an acquired event loop")
	prev := sync.atomic_sub_explicit(&l_.external_work, 1, .Release)
	assert(prev > 0, "nbio.work_release called more times than work_acquire")
	if (trigger_wake_up || prev == 1) && l_ != &_tls_event_loop {
		wake_up(l_)
	}
}

/*
Returns the current time (cached during an event loop tick, fresh `time.now()` outside a tick).
*/
now :: proc() -> time.Time {
	if _tls_event_loop.now == {} {
		return time.now()
	}
	return _tls_event_loop.now
}

/*
Remove the given operation from the event loop. The callback of it won't be called and resources are freed.

Calling `remove`:
- Cancels the operation if it has not yet completed
- Prevents the callback from being called

Cancellation via `remove` is *final* and silent:
- The callback will never be invoked
- No error is delivered
- The operation must be considered dead after removal

NOTE: `remove` cannot be called on submitted `.Send`, `.Recv`, `.Read`, or `.Write` operations
(the kernel may still access caller-owned buffers until the cancellation completes asynchronously). 
Use `cancel` for those; unsubmitted `prep_*` operations may still be removed before `exec`.

WARN: once an operation's callback is called it can not be removed anymore (use after free).

WARN: needs to be called from the thread of the event loop the target belongs to.

Common use would be to cancel a timeout, remove a polling, or remove an `accept` before calling `close` on its socket.
*/
remove :: proc(target: ^Operation) {
	if target == nil {
		return
	}

	assert(target.type != .None)

	if target.l != &_tls_event_loop {
		panic("nbio.remove called on different thread")
	}

	if target._state == .Finished {
		return
	}

	if target._state == .Active {
		#partial switch target.type {
		case .Send, .Recv, .Read, .Write:
			panic("nbio.remove cannot be used on submitted send/recv/read/write operations (the kernel may still access caller buffers); use nbio.cancel instead")
		}
	}

	target.cb = nil
	cancel(target)
}

/*
Cancels an in-progress operation and still invokes its callback once the kernel is finished with it.

Unlike `remove` (which silently suppresses the callback), `cancel` guarantees `target.cb` will still
be called asynchronously once any kernel I/O referencing caller-owned buffers (such as `recv`, `send`,
`read`, or `write` slices) has finished. This makes it safe to free or reuse those buffers inside the
callback.

Semantics:
- `target.canceled` is set to `true` before `target.cb` runs.
- The operation's error/result field is also populated before `target.cb` runs (`.Interrupted` for
  network error types, `FS_Error.Canceled` for file/close/stat/sendfile ops, `Poll_Result.Canceled`
  for `poll`), so callbacks checking only `err != nil` or `result == .Ready` never mistake a
  canceled operation for a success or EOF.
- Any socket or file handle created by the operation (`accept`, `dial`, `open`) is closed before
  `target.cb` runs, so teardown paths checking `if op.canceled` will not leak descriptors.
- Calling `cancel` more than once on the same in-progress operation is a no-op.
- If `target` was prepared (`prep_*`) but not yet submitted with `exec`, `cancel` schedules it to
  deliver `target.cb` with `target.canceled == true` on the next tick.

WARN: once an operation's callback is called it can not be canceled anymore (use after free).

WARN: needs to be called from the thread of the event loop the target belongs to.
*/
cancel :: proc(target: ^Operation) {
	if target == nil {
		return
	}

	assert(target.type != .None)

	if target.l != &_tls_event_loop {
		panic("nbio.cancel called on different thread")
	}

	if target.canceled || target._state == .Finished {
		return
	}

	was_submitted := target._state == .Active
	target.canceled = true

	if !was_submitted {
		if target.cb == nil {
			_finish_op(target)
			return
		}
		_activate_op(target)
	}

	_cancel(target, was_submitted)
}

/*
Creates a socket for use in `nbio` and relates it to the given event loop.

Inputs:
- family:   Should this be an IP4 or IP6 socket
- protocol: The type of socket (TCP or UDP)
- l:        The event loop to associate it with, defaults to the current thread's loop

Returns:
- socket: The created socket, consider `create_{udp|tcp}_socket` for a typed socket instead of the union
- err:    A network error (`Create_Socket_Error`, or `Set_Blocking_Error`) which happened while opening
*/
create_socket :: proc(
	family:   Address_Family,
	protocol: Socket_Protocol,
	l:        ^Event_Loop = nil,
	loc       := #caller_location,
) -> (
	socket: Any_Socket,
	err:    Create_Socket_Error,
) {
	return _create_socket(l if l != nil else _current_thread_event_loop(loc), family, protocol)
}

/*
Creates a UDP socket for use in `nbio` and relates it to the given event loop.

Inputs:
- family: Should this be an IP4 or IP6 socket
- l:      The event loop to associate it with, defaults to the current thread's loop

Returns:
- socket: The created UDP socket
- err:    A network error (`Create_Socket_Error`, or `Set_Blocking_Error`) which happened while opening
*/
create_udp_socket :: proc(family: Address_Family, l: ^Event_Loop = nil, loc := #caller_location) -> (net.UDP_Socket, Create_Socket_Error) {
	socket, err := create_socket(family, .UDP, l, loc)
	if err != nil {
		return -1, err
	}

	return socket.(UDP_Socket), nil
}

/*
Creates a TCP socket for use in `nbio` and relates it to the given event loop.

Inputs:
- family: Should this be an IP4 or IP6 socket
- l:      The event loop to associate it with, defaults to the current thread's loop

Returns:
- socket: The created TCP socket
- err:    A network error (`Create_Socket_Error`, or `Set_Blocking_Error`) which happened while opening
*/
create_tcp_socket :: proc(family: Address_Family, l: ^Event_Loop = nil, loc := #caller_location) -> (net.TCP_Socket, Create_Socket_Error) {
	socket, err := create_socket(family, .TCP, l, loc)
	if err != nil {
		return -1, err
	}

	return socket.(TCP_Socket), nil
}

/*
Creates a socket, sets non blocking mode, relates it to the given IO, binds the socket to the given endpoint and starts listening.

Inputs:
- endpoint: Where to bind the socket to
- backlog:  The maximum length to which the queue of pending connections may grow, before refusing connections
- l:        The event loop to associate the socket with, defaults to the current thread's loop

Returns:
- socket: The opened, bound and listening socket
- err:    A network error (`Create_Socket_Error`, `Bind_Error`, or `Listen_Error`) that has happened
*/
listen_tcp :: proc(endpoint: Endpoint, backlog := 1000, l: ^Event_Loop = nil, loc := #caller_location) -> (socket: TCP_Socket, err: net.Network_Error) {
	assert(backlog > 0 && backlog < int(max(i32)))
	return _listen_tcp(l if l != nil else _current_thread_event_loop(loc), endpoint, backlog)
}

/*
Opens a file and associates it with the event loop.

Inputs:
- path: path to the file, if not absolute: relative from `dir`
- dir:  directory that `path` is relative from (if it is relative), defaults to the current working directory
- mode: open mode, defaults to read-only
- perm: permissions to use when creating a file, defaults to read+write for everybody
- l:    event loop to associate the file with, defaults to the current thread's

Returns:
- handle: The file handle
- err:    An error if it occurred
*/
open_sync :: proc(path: string, dir: Handle = CWD, mode: File_Flags = {.Read}, perm := Permissions_Default_File, l: ^Event_Loop = nil, loc := #caller_location) -> (handle: Handle, err: FS_Error) {
	return _open_sync(l if l != nil else _current_thread_event_loop(loc), path, dir, mode, perm)
}

Association_Error :: enum {
	None,
	// The given file/handle/socket was not opened in a mode that it can be made non-blocking afterwards.
	//
	// On Windows, this can happen when a file is not opened with the `FILE_FLAG_OVERLAPPED` flag.
	// If using `core:os`, that is set when you specify the `O_NONBLOCK` flag.
	// There is no way to add that after the fact.
	Not_Possible_To_Associate,
	// The given handle is not a valid handle.
	Invalid_Handle,
	// No network connection, or the network stack is not initialized.
	Network_Unreachable,
}

/*
Associate the given OS handle, not opened through this package, with the event loop.

Consider using this package's `open` or `open_sync` directly instead.

The handle returned is for convenience, it is actually still the same handle as given.
Thus you should not close the given handle.

On Windows, this can error when a file is not opened with the `FILE_FLAG_OVERLAPPED` flag.
If using `core:os`, that is set when you specify the `O_NONBLOCK` flag.
There is no way to add that after the fact.
*/
associate_handle :: proc(handle: uintptr, l: ^Event_Loop = nil, loc := #caller_location) -> (Handle, Association_Error) {
	return _associate_handle(handle, l if l != nil else _current_thread_event_loop(loc))
}

/*
Associate the given socket, not created through this package, with the event loop.

Consider using this package's `create_socket` directly instead.
*/
associate_socket :: proc(socket: Any_Socket, l: ^Event_Loop = nil, loc := #caller_location) -> Association_Error {
	return _associate_socket(socket, l if l != nil else _current_thread_event_loop(loc))
}

/*
Disassociate an externally-owned socket/fd from the event loop before an external library closes it.
*/
disassociate_socket :: proc(socket: Any_Socket, l: ^Event_Loop = nil, loc := #caller_location) {
	_disassociate_socket(socket, l if l != nil else _current_thread_event_loop(loc))
}

Read_Entire_File_Error :: struct {
	operation: Operation_Type,
	value:     FS_Error,
}

Read_Entire_File_Callback :: #type proc(user_data: rawptr, data: []byte, err: Read_Entire_File_Error)

/*
Combines multiple operations (open, stat, read, close) into one that reads an entire regular file.

The error contains the `operation` that the error happened on.

Inputs:
- path:      path to the file, if not absolute: relative from `dir`
- user_data: a pointer passed through into the callback
- cb:        the callback to call once completed, called with the user data, file data, and an optional error
- allocator: the allocator to allocate the file's contents onto
- dir:       directory that `path` is relative from (if it is relative), defaults to the current working directory
- l:         event loop to execute the operation on
*/
read_entire_file :: proc(path: string, user_data: rawptr, cb: Read_Entire_File_Callback, allocator := context.allocator, dir := CWD, l: ^Event_Loop = nil, loc := #caller_location) {
	_read_entire_file(l if l != nil else _current_thread_event_loop(loc), path, user_data, cb, allocator, dir)
}

/*
Detach an operation from the package's lifetime management.

By default the operation's lifetime (including any internal buffer copies for `send`/`recv`)
is managed by the package and freed after its callback is called.
Calling this function detaches the operation from this lifetime so it remains valid after completion.
Once completed, a detached operation no longer counts toward `num_waiting` or keeps `tick`/`run` alive.
You are expected to call `reattach` to give the package back this operation.
*/
detach :: proc(op: ^Operation) {
	op.detached = true
}

/*
Reattach an operation to the package's lifetime management, releasing any internal buffer copies
and returning it to the operation pool.
*/
reattach :: proc(op: ^Operation) {
	assert(op != nil)
	assert(op._state != .Active, "nbio.reattach cannot be called on an in-progress operation")
	_pool_put(op)
}

/*
Execute an operation.

If the operation is attached to another thread's event loop, it is queued to be executed on that event loop,
optionally waking that loop up (from a blocking `tick`) with `trigger_wake_up`.
*/
exec :: proc(op: ^Operation, trigger_wake_up := true) {
	assert(op._state == .Prepared, "nbio.exec called on an already submitted or completed operation")
	if op.l == &_tls_event_loop {
		_activate_op(op)
		_exec(op)
	} else {
		// Capture the loop pointer before the enqueue publishes `op`: the
		// target loop can complete the operation and return it to the
		// operation pool before `op.l` is re-read below, and `l` is in a
		// raw union with the pool's free-list link.
		l := op.l
		op._state = .Active
		sync.atomic_add_explicit(&l.active_ops, 1, .Release)
		for !mpsc_enqueue(&l.queue, op, reserve = 4) {
			warn("operation queue on event loop filled up")
			wake_up(l)
			_yield()
		}
		if trigger_wake_up {
			wake_up(l)
		}
	}
}

/*
Non-blocking, contextless, and async-signal-safe variant of `exec`.

Always enqueues a pre-prepared operation (e.g. from `prep_next_tick`) onto its event loop's queue
to be executed on the next tick, rather than executing immediately on the calling thread or spinning
when the queue is full. Can use slots in the event loop queue reserved from normal `exec` calls so
worker-thread traffic cannot starve urgent wakeups (such as signal handlers). Returns `false` only
if all slots (including reserved ones) are currently occupied.
*/
exec_urgent :: proc "contextless" (op: ^Operation, trigger_wake_up := true) -> (ok: bool) {
	// Capture the loop pointer before the enqueue publishes `op`: the target loop can complete
	// the operation and return it to the operation pool before `op.l` is re-read below.
	l := op.l
	op._state = .Active
	intrinsics.atomic_add_explicit(&l.active_ops, 1, .Release)
	ok = mpsc_enqueue(&l.queue, op)
	if !ok {
		intrinsics.atomic_sub_explicit(&l.active_ops, 1, .Relaxed)
		op._state = .Prepared
	} else if trigger_wake_up {
		_wake_up(l)
	}
	return
}

/*
Wake up an event loop which may be blocking for completed operations.

Commonly used with `exec` from a worker thread (which calls this by default) or from a signal
handler. Contextless and safe to call even when `l` is the current thread's event loop.
*/
wake_up :: proc "contextless" (l: ^Event_Loop) {
	_wake_up(l)
}
