#+vet explicit-allocators
package http_server

import "base:intrinsics"
import "base:runtime"
import "base:sanitizer"

import "core:container/queue"
import "core:container/xar"
import "core:log"
import "core:nbio"
import "core:net"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

/*
An asynchronous HTTP/1.1 server instance.

Create with `server_make` and run with `listen_and_serve` (or `listen`, then `serve`, with
`defer server_destroy`). Do not copy once `listen` or `serve` has been called. `endpoint` is populated
once listening starts.
*/
Server :: struct {
	allocator:       runtime.Allocator,
	opts:            Options,
	socket:          nbio.TCP_Socket,
	endpoint:        Endpoint,
	threads:         []Thread,
	serve:           sync.One_Shot_Event,
	running_threads: sync.Wait_Group,
	shutting_down:   bool,
	shutdown_mutex:  sync.Mutex,
	_shutdown_op:    ^nbio.Operation,
	_has_event_loop: bool,
	_owns_socket:    bool,
	_serve_err:      Serve_Error,
	_connections:    int, // of all threads, atomic
}

Endpoint :: nbio.Endpoint

/* Configuration options for `server_make`. Zero-valued fields select sensible defaults. */
Options :: struct {
	// Bind IP address; nil defaults to `DEFAULT_ADDRESS` (`127.0.0.1`).
	address:              nbio.Address,
	// nil defaults to DEFAULT_PORT; use OS_ASSIGNED_PORT (0) for an ephemeral OS-assigned port.
	port:                 Maybe(int),
	// Listen backlog; values `<= 0` default to `DEFAULT_BACKLOG`.
	backlog:              int,
	// Number of event-loop server threads; values `<= 0` default to `os.get_processor_core_count()`.
	thread_count:         int,
	// Slice backing array must outlive `listen_and_serve` / `serve`.
	handlers:             []Handler,
	// Optional hooks invoked once per server thread when its event loop starts and shuts down.
	// Useful for thread local init/deinit.
	thread_initializer:   proc(),
	thread_deinitializer: proc(),

	// Size/timeout limits for request headers, request bodies, and responses.
	// Zero-valued structs select `DEFAULT_HEADERS_LIMITS` / `DEFAULT_BODY_LIMITS` / `DEFAULT_SEND_LIMITS`;
	// pass `NO_LIMITS` to disable limits.
	request_limits:  Limits,
	body_limits:     Limits,
	response_limits: Limits,
	// Maximum number of request headers (and chunked trailers) accepted. Zero defaults to DEFAULT_MAX_HEADERS; negative disables the limit.
	max_headers: int,
}

IP4_Any      :: nbio.IP4_Any
IP6_Any      :: nbio.IP6_Any
IP4_Loopback :: nbio.IP4_Loopback
IP6_Loopback :: nbio.IP6_Loopback

DEFAULT_BACKLOG     :: 1000
DEFAULT_ADDRESS     :: IP4_Loopback
DEFAULT_PORT        :: 8080
OS_ASSIGNED_PORT    :: 0
DEFAULT_MAX_HEADERS :: 128

// Errors regarding general usage of the server/event loop.
// On Linux, `.Unsupported` typically means `io_uring` was forced via `ODIN_NBIO_BACKEND=io_uring`
// on a kernel or environment where it is unavailable.
General_Error :: nbio.General_Error

Listen_Error :: union #shared_nil {
	nbio.Create_Socket_Error,
	nbio.Bind_Error,
	nbio.Listen_Error,
}

Serve_Error :: union #shared_nil {
	General_Error,
	nbio.Accept_Error,
}

Error :: intrinsics.type_merge(
	Listen_Error,
	Serve_Error,
)

@(private="file")
_server_record_err :: proc(s: ^Server, err: Serve_Error) {
	if err == nil {
		return
	}
	sync.mutex_lock(&s.shutdown_mutex)
	if s._serve_err == nil {
		s._serve_err = err
	}
	sync.mutex_unlock(&s.shutdown_mutex)
}

// Applies default request, body, and response limits for unset Options fields.
// Size (`max_size == 0`) and timeouts (`min == 0 && max == 0`) default independently so partial
// configs like `{max_size = X}` keep timeouts active (use `-1` or `NO_LIMITS` to disable).
@(private="file")
_limits_apply_defaults :: proc(l: ^Limits, def: Limits) {
	if l.max_size == 0 {
		l.max_size = def.max_size
	}
	if l.min == 0 && l.max == 0 {
		l.min = def.min
		l.max = def.max
		if l.min_rate == 0 { l.min_rate = def.min_rate }
		if l.rate_add == 0 { l.rate_add = def.rate_add }
	}
}

@(private="file")
_options_apply_defaults :: proc(opts: ^Options) {
	_limits_apply_defaults(&opts.request_limits, DEFAULT_HEADERS_LIMITS)
	_limits_apply_defaults(&opts.body_limits, DEFAULT_BODY_LIMITS)
	_limits_apply_defaults(&opts.response_limits, DEFAULT_SEND_LIMITS)
	if opts.max_headers == 0 {
		opts.max_headers = DEFAULT_MAX_HEADERS
	}
}

/*
Initializes a `Server` with `opts` and `allocator`, applying default limits (`DEFAULT_*_LIMITS`
and `DEFAULT_MAX_HEADERS`) for zero-valued options without binding a socket or spawning threads yet.
*/
@(require_results)
server_make :: proc(opts: Options, allocator := context.allocator) -> Server {
	s := Server{
		allocator = allocator,
		opts      = opts,
	}
	_options_apply_defaults(&s.opts)
	return s
}

@(private="file")
_acquire_event_loop :: proc(s: ^Server) -> General_Error {
	return nbio.acquire_thread_event_loop()
}

@(private="file")
_listen :: proc(s: ^Server) -> Listen_Error {
	req_ep := nbio.Endpoint{
		s.opts.address != nil ? s.opts.address : DEFAULT_ADDRESS,
		s.opts.port.? or_else DEFAULT_PORT,
	}
	socket, net_err := nbio.listen_tcp(
		req_ep,
		s.opts.backlog > 0 ? s.opts.backlog : DEFAULT_BACKLOG,
	)
	#partial switch err in net_err {
	case nbio.Create_Socket_Error: return err
	case nbio.Bind_Error:          return err
	case nbio.Listen_Error:        return err
	case nil:
	case:
		panic("unexpected nbio.listen_tcp error")
	}

	s.socket = socket
	s._owns_socket = true
	if bound_ep, ep_err := nbio.bound_endpoint(socket); ep_err == nil {
		s.endpoint = bound_ep
	} else {
		s.endpoint = req_ep
	}
	return nil
}

@(private="file")
MAX_ACCEPTS :: 32

Thread :: struct {
	s:           ^Server,
	thread:      ^thread.Thread,
	event_loop:  ^nbio.Event_Loop,
	accepts:     [MAX_ACCEPTS]^nbio.Operation,
	curr_date:   ^nbio.Operation,
	id:          int,
	connections:        xar.Freelist_Array(Connection, 8),
	active_connections: int,
	date:               [DATE_LENGTH]byte,
	free_arenas:        [BUCKETS]_Arena_Bucket,
	arena_trim_ticks:   u8,
}

/*
Tracks whether a `Connection` is destroyed or detached while a user callback is on the call stack.

Callbacks (`Scan_Cb`, `Body_Cb`, `Send_Callback`) may synchronously release `c` back to the thread's
connection freelist (via `connection_detach` or an OOM path calling `_connection_destroy`). Because `c`
itself is freed/reusable once released, callers that touch `c` after invoking a callback link a
stack-allocated `_Destroy_Flag` onto `c._destroy_flag` before the call. If `_connection_release` runs
at any nesting depth, it walks `c._destroy_flag` and marks every active stack frame's `destroyed = true`
so outer frames can abort immediately on unwind without dereferencing `c`.
*/
@(private)
_Destroy_Flag :: struct {
	destroyed: bool,
	prev:      ^_Destroy_Flag,
}

@(private)
_destroy_flag_push :: #force_inline proc(c: ^Connection, flag: ^_Destroy_Flag) {
	flag^ = {prev = c._destroy_flag}
	c._destroy_flag = flag
}

@(private)
_destroy_flag_pop :: #force_inline proc(c: ^Connection, flag: ^_Destroy_Flag) -> (destroyed: bool) {
	if flag.destroyed {
		return true
	}
	c._destroy_flag = flag.prev
	return false
}

Connection :: struct {
	socket:            nbio.TCP_Socket,
	remote:            nbio.Endpoint,
	scanner:           Scanner,
	curr_recv:         ^nbio.Operation,
	_destroy_flag:     ^_Destroy_Flag,
	_graceful_close:   bool,
	transaction_arena: Arena,
	temp_arena:        Arena,
	using ctx:         Ctx,
}

_transaction_allocator_destroy :: proc(c: ^Connection) {
	arena_destroy(&c.transaction_arena)
}

_temp_allocator_destroy :: proc(c: ^Connection) {
	arena_destroy(&c.temp_arena)
}

@(require_results)
transaction_allocator_from_connection :: proc(c: ^Connection) -> runtime.Allocator {
	return _arena_allocator(&c.transaction_arena, false)
}

@(require_results)
transaction_allocator_from_ctx :: proc(ctx: ^Ctx) -> runtime.Allocator {
	return transaction_allocator_from_connection(_connection_of_context(ctx))
}

/*
Returns the transaction-scoped arena allocator for the current request/response.

Memory allocated here stays valid until the response finishes (reclaimed before the next keep-alive
request or on connection close). Supports tail-only `free`; does not support `free_all` from user code.
*/
transaction_allocator :: proc {
	transaction_allocator_from_connection,
	transaction_allocator_from_ctx,
}

@(require_results)
temp_allocator_from_connection :: proc(c: ^Connection) -> runtime.Allocator {
	return arena_allocator(&c.temp_arena)
}

@(require_results)
temp_allocator_from_ctx :: proc(ctx: ^Ctx) -> runtime.Allocator {
	return temp_allocator_from_connection(_connection_of_context(ctx))
}

/*
Returns the request-scoped temporary arena allocator (bound automatically to `context.temp_allocator`
inside handlers, `Body_Cb`, `Send_Callback`, `Scan_Cb`, and `response_defer` callbacks).

Supports `free_all` at any point.

When registering raw `core:nbio` callbacks directly,
rebind `context.temp_allocator = temp_allocator(ctx)` inside the callback before
allocating response data on `context.temp_allocator`.
*/
temp_allocator :: proc {
	temp_allocator_from_connection,
	temp_allocator_from_ctx,
}

/*
Per-request context passed to HTTP handlers and middleware.

Read request metadata from `req` and configure `res.status` / `res.headers` before sending starts.
All slices owned by `req` and `res` are transaction-scoped and invalidated once the response finishes.
*/
Ctx :: struct {
	req:   Request,
	res:   Response,
	_vars: [dynamic]_Context_Var,
}

@(private="file")
_Context_Var :: struct {
	id:  typeid,
	val: rawptr,
}

/*
Clones `var` onto `transaction_allocator(ctx)` and attaches it to `ctx` under type `T` for the
duration of the current request (retrieved via `context_get(ctx, T)`).
*/
context_add :: proc(ctx: ^Ctx, var: $T) -> (val: ^T, err: runtime.Allocator_Error) #optional_allocator_error {
	val = new_clone(var, transaction_allocator(ctx)) or_return
	_, err = append(&ctx._vars, _Context_Var{
		id  = T,
		val = val,
	})
	if err != nil {
		return nil, err
	}
	return val, nil
}

/* Returns the most recently added value of type `T` attached via `context_add`, or `nil` if absent. */
@(require_results)
context_get :: proc(ctx: ^Ctx, $T: typeid) -> ^T {
	#reverse for var in ctx._vars {
		if var.id == T {
			return (^T)(var.val)
		}
	}

	return nil
}

/* Parsed HTTP/1.1 request state for the current transaction. `headers` is read-only inside handlers. */
Request :: struct {
	budget:            Budget,
	line:              Request_Line,
	has_consumed_body: bool,
	headers:           Headers,
}

@(private)
_Deferred :: struct {
	trampoline: proc(ctx: ^Ctx, cb: rawptr, data: rawptr),
	cb:         rawptr,
	data:       rawptr,
}

/*
Outgoing HTTP/1.1 response state for the current transaction.

Set `status` and `headers` (via `set_header`) before calling `send`, `send_heading`, `send_file`,
`send_chunk`, or any `respond_*` procedure; `headers` becomes read-only once the heading is written.
`respond_plain`, `respond_html`, `respond_json`, `respond_file*`, and `set_content_length_header`
store default `Content-Type` / `Content-Length` in fast-path fields rather than `headers`, so
use `response_content_type` and `response_content_length` (instead of `headers_get`) to inspect them.
*/
Response :: struct {
	budget:   Budget,
	status:   Status,
	headers:  Headers,
	sent:     int,

	_buf:            [dynamic]byte,
	_deferred:       [dynamic]_Deferred,
	_last_send:      time.Time,
	_content_length: int, // 0 = unset, otherwise length + 1
	_sends:          i32,
	_state:          enum u8 {
		None,
		Handling,
		Sending,  // send or send_file is called at least once (and heading is sent).
		Sent,     // respond was called.
		Error,
	},
	_content_type:   u8, // 0 = unset, otherwise u8(Mime_Type) + 1
	_close_announced: bool, // `Connection: close` was written in the heading, so the connection must be closed.
}

#assert(len(Mime_Type) < 255)
when size_of(int) == 8 {
	#assert(size_of(Response) == 208)
}

// Overrides the limits applied to receiving the remaining request headers/body.
// The given pointer must live as long as the transaction.
request_set_limits :: proc(req: ^Request, limits: ^Limits) {
	budget_set_limits(&req.budget, limits)
}

// Overrides the limits applied to sending the response.
// The given pointer must live as long as the transaction.
response_set_limits :: proc(res: ^Response, limits: ^Limits) {
	budget_set_limits(&res.budget, limits)
}

/*
Registers a callback to run in LIFO order once all response sends finish (or when the connection
is closed/detached), before the transaction arenas are destroyed.

Use this to close file handles passed to `respond_file` / `respond_handle`, log completed
requests, or release non-arena resources. Do not close, destroy, or detach the connection
(`connection_close`, `connection_detach`) from inside a deferred callback.
*/
response_defer :: proc {
	response_defer_proc,
	response_defer_with_data,
}

response_defer_proc :: proc(ctx: ^Ctx, deferred: proc(ctx: ^Ctx)) -> runtime.Allocator_Error {
	assert(deferred != nil, "nil response_defer proc")
	trampoline :: proc(ctx: ^Ctx, cb: rawptr, _: rawptr) {
		(proc(ctx: ^Ctx))(cb)(ctx)
	}
	_, err := append(&ctx.res._deferred, _Deferred{
		trampoline = trampoline,
		cb         = rawptr(deferred),
	})
	return err
}

response_defer_with_data :: proc(ctx: ^Ctx, data: $T, deferred: proc(ctx: ^Ctx, data: T)) -> runtime.Allocator_Error {
	assert(deferred != nil, "nil response_defer proc")
	when size_of(T) <= size_of(rawptr) {
		packed: rawptr
		when size_of(T) > 0 {
			data := data
			intrinsics.mem_copy(&packed, &data, size_of(T))
		}
		trampoline :: proc(ctx: ^Ctx, cb: rawptr, data: rawptr) {
			val: T
			when size_of(T) > 0 {
				data := data
				intrinsics.mem_copy(&val, &data, size_of(T))
			}
			(proc(ctx: ^Ctx, data: T))(cb)(ctx, val)
		}
		_, err := append(&ctx.res._deferred, _Deferred{
			trampoline = trampoline,
			cb         = rawptr(deferred),
			data       = packed,
		})
		return err
	} else {
		copy_ptr := new_clone(data, transaction_allocator(ctx)) or_return
		trampoline :: proc(ctx: ^Ctx, cb: rawptr, data: rawptr) {
			(proc(ctx: ^Ctx, data: T))(cb)(ctx, (^T)(data)^)
		}
		_, err := append(&ctx.res._deferred, _Deferred{
			trampoline = trampoline,
			cb         = rawptr(deferred),
			data       = copy_ptr,
		})
		return err
	}
}

@(thread_local)
_td: ^Thread

@(private="file")
_setup_threads :: proc(s: ^Server) -> runtime.Allocator_Error {
	thread_count := max(1, s.opts.thread_count > 0 ? s.opts.thread_count : os.get_processor_core_count())
	s.threads = make([]Thread, thread_count, s.allocator) or_return

	for &server_thread in s.threads {
		xar.init(&server_thread.connections, s.allocator)
	}

	for &server_thread, i in s.threads[1:] {
		sync.wait_group_add(&s.running_threads, 1)
		server_thread.thread = thread.create_and_start_with_poly_data3(s, &server_thread, i+2, _server_thread, context)
		if server_thread.thread == nil {
			sync.wait_group_done(&s.running_threads)
			return .Out_Of_Memory
		}
	}

	main_thread := &s.threads[0]
	main_thread.id = 1
	main_thread.s = s
	_td = main_thread

	return nil
}

@(private="file")
_server_thread :: proc(s: ^Server, thread: ^Thread, id: int) {
	defer sync.wait_group_done(&s.running_threads)
	defer if context.temp_allocator.procedure == runtime.default_temp_allocator_proc {
		runtime.default_temp_allocator_destroy(auto_cast context.temp_allocator.data)
	}

	thread.s = s
	thread.id = id
	_td = thread
	defer _td = nil

	if err := nbio.acquire_thread_event_loop(); err != nil {
		// Should not happen AFAIK, the main thread has already successfully
		// done this, so .Unsupported is handled, could fail to allocate so lets
		// just record it and exit the thread.
		_server_record_err(s, err)
		shutdown(s)
		return
	}
	defer nbio.release_thread_event_loop()

	_server_thread_serve(thread)
}

@(private="file")
_server_thread_serve :: proc(thread: ^Thread) {
	if thread.s.opts.thread_initializer != nil {
		thread.s.opts.thread_initializer()
	}

	sync.one_shot_event_wait(&thread.s.serve)

	sync.mutex_lock(&thread.s.shutdown_mutex)
	thread.event_loop = nbio.current_thread_event_loop()
	sync.mutex_unlock(&thread.s.shutdown_mutex)

	if sync.atomic_load(&thread.s.shutting_down) {
		_server_thread_shutdown(thread)
		return
	}

	_arm_accepts(thread)

	_date_update(nil)

	for {
		if sync.atomic_load(&thread.s.shutting_down) {
			_server_thread_shutdown(thread)
			break
		}

		err := nbio.tick()
		free_all(context.temp_allocator)
		if err != nil {
			_server_record_err(thread.s, err)
			shutdown(thread.s)
			_server_thread_shutdown(thread)
			break
		}
	}
}

@(private)
_is_scanning_request_line :: proc(c: ^Connection) -> bool {
	return c.res._state == .None && c.req.line.version == {}
}

@(private)
_connection_is_idle :: proc(c: ^Connection) -> bool {
	return _is_scanning_request_line(c) && c.scanner.read_head == c.scanner.write_head && c.res._sends == 0
}

@(private="file")
_server_thread_shutdown :: proc(thread: ^Thread) {
	for &op in thread.accepts {
		nbio.remove(op)
		op = nil
	}

	nbio.remove(thread.curr_date)
	thread.curr_date = nil

	if thread.active_connections > 0 {
		iter := xar.freelist_iterator(&thread.connections)
		for c, _ in xar.freelist_iterate_by_ptr(&iter) {
			if _connection_is_idle(c) {
				_connection_destroy(c)
			}
		}
	}

	drain_err := false
	for thread.active_connections > 0 {
		err := nbio.tick()
		free_all(context.temp_allocator)
		if err != nil {
			_server_record_err(thread.s, err)
			drain_err = true
			break
		}
	}

	if drain_err {
		if thread.active_connections > 0 {
			iter := xar.freelist_iterator(&thread.connections)
			for c, _ in xar.freelist_iterate_by_ptr(&iter) {
				sock := c.socket
				_connection_release(c)
				if sock != {} {
					net.close(sock)
				}
			}
		}
	} else {
		if err := nbio.tick(timeout = 0); err != nil {
			_server_record_err(thread.s, err)
		}
		free_all(context.temp_allocator)
	}

	if thread.s.opts.thread_deinitializer != nil {
		thread.s.opts.thread_deinitializer()
	}

	sync.mutex_lock(&thread.s.shutdown_mutex)
	thread.event_loop = nil
	sync.mutex_unlock(&thread.s.shutdown_mutex)
}

/*
Initiates a graceful shutdown of `s`: stops accepting new connections, closes idle keep-alive
connections immediately, drains in-flight requests, and runs each server thread's
`thread_deinitializer` before `serve` / `listen_and_serve` returns.

Safe to call from any normal thread, including a request handler or worker thread.
Not safe to call directly from a POSIX signal handler because it acquires `s.shutdown_mutex`;
use `shutdown_async` from signal handlers instead.
*/
shutdown :: proc(s: ^Server) {
	sync.mutex_lock(&s.shutdown_mutex)
	defer sync.mutex_unlock(&s.shutdown_mutex)

	sync.atomic_store(&s.shutting_down, true)
	for &thread in s.threads {
		if thread.event_loop != nil {
			nbio.wake_up(thread.event_loop)
		}
	}
}

/*
Contextless, async-signal-safe version of `shutdown`.

Enqueues a graceful shutdown onto the server's main event loop via `nbio.exec_urgent` without
locking mutexes or allocating, making it signal safe.

Returns `true` if shutdown was triggered by this call, or `false` if the server is not currently
listening/serving, shutdown was already requested (e.g. a second Ctrl-C), or the event loop queue
is full.

Example:
	import "core:terminal"

	server := http.server_make({handlers = {http.handler_404}})

	terminal.set_termination_handler(proc "contextless" (server: rawptr) -> bool {
		return http.shutdown_async((^http.Server)(server))
	}, rawptr(&server))
	defer terminal.set_termination_handler(nil, nil)
*/
shutdown_async :: proc "contextless" (s: ^Server) -> bool {
	if sync.atomic_load(&s.shutting_down) {
		return false
	}
	if op := sync.atomic_exchange(&s._shutdown_op, nil); op != nil {
		if nbio.exec_urgent(op) {
			return true
		}
		sync.atomic_compare_exchange_strong(&s._shutdown_op, nil, op)
	}
	return false
}

@(private="file")
ACCEPT_RETRY_DELAY :: 50 * time.Millisecond

// An accept gives one connection per tick, so with long ticks a single one leaves connections waiting.
// Threads with no more connections than the average keep several in flight, the others one, which also
// keeps the connections spread evenly over the threads.
@(private="file")
_arm_accepts :: proc(thread: ^Thread) {
	n := 1
	average := sync.atomic_load_explicit(&thread.s._connections, .Relaxed) / max(1, len(thread.s.threads))
	if thread.active_connections <= average {
		n = min(1 + average / 8, MAX_ACCEPTS)
	}
	for &op, i in thread.accepts[:n] {
		if op == nil {
			op = nbio.accept_poly2(thread.s.socket, thread, i, _on_accept)
		}
	}
}

_on_accept :: proc(op: ^nbio.Operation, thread: ^Thread, i: int) {
	thread.accepts[i] = nil

	if sync.atomic_load(&thread.s.shutting_down) {
		if op.accept.err == nil && op.accept.client != {} {
			nbio.close(op.accept.client)
		}
		return
	}

	if op.accept.err != nil {
		switch op.accept.err {
		case .None:
			unreachable()
		case .Aborted, .Interrupted, .Would_Block, .Timeout:
			_arm_accepts(thread)
		case .Insufficient_Resources, .Network_Unreachable, .Unknown:
			if i > 0 {
				return // The first one, which is always armed, backs off for all.
			}
			log.warnf("http[t=%v]: msg=\"accept error, backing off\", err=%v, retry_in=%v", thread.id, op.accept.err, ACCEPT_RETRY_DELAY)
			thread.accepts[0] = nbio.timeout_poly(ACCEPT_RETRY_DELAY, thread, proc(_: ^nbio.Operation, thread: ^Thread) {
				thread.accepts[0] = nil
				if sync.atomic_load(&thread.s.shutting_down) {
					return
				}
				_arm_accepts(thread)
			})
		case .Invalid_Argument, .Unsupported_Socket, .Not_Listening:
			log.errorf("http[t=%v]: msg=\"fatal accept error, stopping accept loop\", err=%v", thread.id, op.accept.err)
			_server_record_err(thread.s, op.accept.err)
			shutdown(thread.s)
		}
		return
	}

	_arm_accepts(thread)

	c, err := xar.push(&thread.connections, Connection{
		socket = op.accept.client,
		remote = op.accept.client_endpoint,
	})
	if err != nil {
		log.errorf("http[t=%v][c=%v]: msg=\"failed to push connection\", err=%v", thread.id, op.accept.client, err)
		nbio.close(op.accept.client)
		return
	}
	thread.active_connections += 1
	sync.atomic_add_explicit(&thread.s._connections, 1, .Relaxed)

	_ = net.set_option(c.socket, .TCP_Nodelay, true)
	_serve_connection(c)
}

// How long to wait before actually closing a connection.
// This is to make sure the client can fully receive the response.
@(private="file")
CONN_CLOSE_DELAY :: time.Millisecond * 500

// Sends a FIN, receives for at most CONN_CLOSE_DELAY (making sure the client gets our close / waiting for it to close too).
// Ultimately destroying the connection.
connection_close :: proc {
	connection_close_connection,
	connection_close_ctx,
}

connection_close_ctx :: proc(ctx: ^Ctx) {
	connection_close_connection(_connection_of_context(ctx))
}

connection_close_connection :: proc(c: ^Connection) {
	c.res._state   = .Error
	c.scanner.scan = {}
	if _cancel_curr_recv(c, graceful = true) {
		return
	}
	if c.res._sends > 0 {
		return
	}
	if c.socket == {} {
		_connection_destroy(c)
		return
	}

	nbio.shutdown(c.socket, .Send)

	@(thread_local) junk: [1024]byte
	c.req.budget.timeout = CONN_CLOSE_DELAY
	c.scanner.last_recv_start = _now()
	c.curr_recv = nbio.recv_poly(c.socket, {junk[:]}, c, on_recv, all=true, timeout=c.req.budget.timeout)

	on_recv :: proc(op: ^nbio.Operation, c: ^Connection) {
		context.temp_allocator = temp_allocator(c)
		c.curr_recv = nil
		if !op.canceled && op.recv.err == nil && op.recv.received > 0 {
			c.req.budget.timeout -= _since(c.scanner.last_recv_start)
			if c.req.budget.timeout > 0 {
				c.scanner.last_recv_start = _now()
				c.curr_recv = nbio.recv_poly(c.socket, {junk[:]}, c, on_recv, all=true, timeout=c.req.budget.timeout)
				return
			}
		}

		_connection_destroy(c)
	}
}

// Stops `c.curr_recv` before tearing down `c`.
// If a `.Recv` is in flight, cancels it asynchronously and returns `true` so the caller yields
// teardown to the recv callback; otherwise removes any non-recv op synchronously and returns `false`.
@(private="file")
_cancel_curr_recv :: proc(c: ^Connection, graceful := false) -> (pending: bool) {
	if c.curr_recv != nil {
		if c.curr_recv.type == .Recv {
			c._graceful_close = graceful
			c.res._state      = .Error
			c.scanner.scan    = {}
			nbio.cancel(c.curr_recv)
			return true
		}
		nbio.remove(c.curr_recv)
		c.curr_recv = nil
	}
	c._graceful_close = false
	return false
}

@(private)
_connection_on_recv_canceled :: proc(c: ^Connection) {
	if c.res._sends == 0 {
		if c._graceful_close {
			connection_close(c)
		} else {
			_connection_destroy(c)
		}
	}
}

@(private="file")
_connection_run_deferred :: proc(c: ^Connection) {
	if len(c.res._deferred) == 0 {
		return
	}

	prev_temp := context.temp_allocator
	context.temp_allocator = temp_allocator(c)
	defer context.temp_allocator = prev_temp

	destroy_flag: _Destroy_Flag
	_destroy_flag_push(c, &destroy_flag)

	for len(c.res._deferred) > 0 {
		deferred := pop(&c.res._deferred)
		deferred.trampoline(&c.ctx, deferred.cb, deferred.data)
		assert(!destroy_flag.destroyed, "cannot destroy or detach connection inside response_defer")
	}

	_destroy_flag_pop(c, &destroy_flag)
}

@(private="file")
_connection_release :: proc(c: ^Connection) {
	if c.curr_recv != nil && c.curr_recv.type != .Recv {
		nbio.remove(c.curr_recv)
	}
	c.curr_recv = nil
	c.scanner.scan = {}
	for flag := c._destroy_flag; flag != nil; flag = flag.prev {
		flag.destroyed = true
	}
	c._destroy_flag = nil

	_connection_run_deferred(c)

	_temp_allocator_destroy(c)
	_transaction_allocator_destroy(c)

	// `xar.linear_search` checks chunk pointer ranges (O(log N)), not individual connections.
	idx, ok := xar.linear_search(&_td.connections, c)
	assert(ok)
	xar.release(&_td.connections, idx)
	_td.active_connections -= 1
	assert(_td.active_connections >= 0)
	sync.atomic_sub_explicit(&_td.s._connections, 1, .Relaxed)
}

@(private)
_connection_abort :: proc(c: ^Connection, skip_graceful := true) {
	c.scanner.scan = {}
	c.res._state   = .Error
	_check_send_done(c, skip_graceful = skip_graceful)
}

@(private)
_connection_destroy_deferred :: proc(c: ^Connection) {
	if _cancel_curr_recv(c) {
		return
	}
	if c.socket == {} {
		_connection_destroy(c)
		return
	}
	c.curr_recv = nbio.next_tick_poly(c, proc(_: ^nbio.Operation, c: ^Connection) {
		c.curr_recv = nil
		if c.res._sends > 0 { return }
		_connection_destroy(c)
	})
}

_connection_destroy :: proc(c: ^Connection) {
	assert(c.res._sends == 0, "cannot destroy connection while sends are in flight")
	if _cancel_curr_recv(c) {
		return
	}
	sock := c.socket
	_connection_release(c)
	if sock != {} {
		nbio.close(sock)
	}
}

@(require_results)
remote_endpoint :: proc(ctx: ^Ctx) -> nbio.Endpoint {
	return _connection_of_context(ctx).remote
}

/*
Removes the connection from the server pool without closing the socket, returning the underlying
`socket` and a copy of any unread bytes still buffered in `c.scanner`.

Requires no in-flight sends (`res._sends == 0`), and `allocator` must not be the connection's
`transaction_allocator` or `temp_allocator` (both are destroyed on detach). Runs any registered
`response_defer` callbacks; on success, the caller takes ownership of closing `socket` and freeing
`buffered`. On allocation error, the connection is closed and destroyed so it cannot be orphaned;
in either case `ctx` must not be touched afterwards.
*/
@(require_results)
connection_detach :: proc(ctx: ^Ctx, allocator := context.allocator) -> (socket: nbio.TCP_Socket, buffered: []byte, err: runtime.Allocator_Error) {
	c := _connection_of_context(ctx)
	assert(c.res._sends == 0, "cannot detach connection while sends are in flight")
	assert(c.curr_recv == nil || c.curr_recv.type != .Recv, "cannot detach connection while a recv is in flight")
	assert(allocator.data != &c.temp_arena && allocator.data != &c.transaction_arena, "cannot allocate detached buffer from connection's arena")

	unread := c.scanner.buf[c.scanner.read_head:c.scanner.write_head]
	if len(unread) > 0 {
		buffered, err = make([]byte, len(unread), allocator)
		if err != nil {
			_connection_destroy(c)
			return
		}
		copy(buffered, unread)
	}

	socket = c.socket
	_connection_release(c)
	return
}

_invalid_request :: proc(c: ^Connection, status: Status) {
	c.scanner.scan = {}
	if c.res._state != .None && c.res._state != .Handling {
		c.res._state = .Error
		_check_send_done(c)
		return
	}
	// Force `_response_must_close` so `Connection: close` is emitted without allocating a header table.
	c.req.has_consumed_body = false
	c.res._content_length   = 0
	c.res._content_type     = 0
	c.res.headers           = {allocator = transaction_allocator(c)}
	c.res.status            = status
	respond(&c.ctx)
}

_serve_connection :: proc(c: ^Connection) {
	backing := _arena_backing_allocator(_td.s)
	c.temp_arena.c              = c
	c.temp_arena.backing        = backing
	c.transaction_arena.c       = c
	c.transaction_arena.backing = backing

	if err := _scanner_reset(&c.scanner, c, reuse_block = true); err != nil {
		log.errorf("http[t=%v][c=%v]: msg=\"scanner_reset allocation error\", err=%v", _td.id, c.socket, err)
		_connection_destroy(c)
		return
	}
	_temp_allocator_destroy(c)

	c.ctx = {}

	allocator := transaction_allocator(c)

	budget_init(&c.req.budget, &_td.s.opts.request_limits)
	if c.scanner.write_head > 0 {
		budget_update(&c.req.budget, c.scanner.write_head, 0)
	}
	budget_init(&c.res.budget, &_td.s.opts.response_limits)

	c.req.headers.allocator  = allocator
	c.res.headers.allocator  = allocator
	c._vars.allocator         = allocator
	c.res._buf.allocator      = allocator
	c.res._deferred.allocator = allocator

	scan_line(&c.scanner, _on_rline1)
}

_on_rline1 :: proc(c: ^Connection, line: []byte) {
	if len(line) == 0 {
		scan_line(&c.scanner, _on_rline)
		return
	}

	_on_rline(c, line)
}

@(private="file")
_on_rline :: proc(c: ^Connection, line: []byte) {
	line, err := request_line_parse(string(line))
	if err != nil {
		#partial switch err {
		case .Method_Not_Implemented: _invalid_request(c, .Not_Implemented)
		case:                         _invalid_request(c, .Bad_Request)
		}
		return
	}

	if line.version.major != 1 {
		_invalid_request(c, .HTTP_Version_Not_Supported)
		return
	}

	c.req.line = line

	_consume_buffered_headers(c)
}

@(private="file")
_parse_and_add_header :: proc(c: ^Connection, line: []byte) -> bool {
	key, value, ok := header_parse(string(line))
	if !ok {
		_invalid_request(c, .Bad_Request)
		return false
	}
	return _request_add_header(c, key, value)
}

@(private="file")
_consume_buffered_headers :: proc(c: ^Connection) {
	s := &c.scanner
	if s.allocator != &c.transaction_arena || s.buf_reusable {
		scan_line(s, _on_header)
		return
	}

	for {
		avail := s.buf[s.read_head:s.write_head]
		idx := _find_crlf(avail)
		if idx < 0 {
			scan_line(s, _on_header)
			return
		}

		line := avail[:idx]
		s.read_head += idx + 2

		if len(line) == 0 {
			_on_headers(c)
			return
		}

		if !_parse_and_add_header(c, line) {
			return
		}
	}
}

@(private="file")
_on_header :: proc(c: ^Connection, line: []byte) {
	if len(line) == 0 {
		_on_headers(c)
		return
	}

	if !_parse_and_add_header(c, line) {
		return
	}

	_consume_buffered_headers(c)
}

// Enforces max_headers and appends a parsed header/trailer to c.req.headers.
@(private)
_request_add_header :: proc(c: ^Connection, key, val: string) -> bool {
	if _td.s.opts.max_headers > 0 && headers_len(c.req.headers) >= _td.s.opts.max_headers {
		_invalid_request(c, .Request_Header_Fields_Too_Large)
		return false
	}

	if alloc_err := headers_add(&c.req.headers, key, val); alloc_err != nil {
		_invalid_request(c, .Internal_Server_Error)
		return false
	}

	return true
}

@(private="file")
_on_headers :: proc(c: ^Connection) {
	if !_validate_headers(c) {
		_invalid_request(c, .Bad_Request)
		return
	}

	c.res._state = .Handling
	budget_reset(&c.req.budget, &_td.s.opts.body_limits)
	_headers_set_readonly(&c.req.headers)

	// An options request with the "*" is a no-op/ping request to
	// check for server capabilities and should not be sent to handlers.
	if c.req.line.method == .Options && c.req.line.target == "*" {
		c.res.status = .OK
		respond(&c.ctx)
	} else {
		context.temp_allocator = temp_allocator(c)
		c.ctx._vars.allocator   = transaction_allocator(c)
		c.res.status = .OK
		assert(len(_td.s.opts.handlers) > 0, "HTTP server does not have a request handler set")
		handle(_td.s.opts.handlers, &c.ctx)
	}
}

_validate_headers :: proc(c: ^Connection) -> bool {
	// RFC 9112 6.1 / 6.3: Inspect all Transfer-Encoding headers; accept only a single "chunked" coding on HTTP/1.1.
	te_n := 0
	{
		iter := headers_get_all_iterator(&c.req.headers, .Transfer_Encoding)
		for enc_header in headers_get_all_iter(&iter) {
			te_n += 1
			if te_n > 1 {
				return false
			}

			if !_headers_eq(enc_header, "chunked") {
				return false
			}
		}
	}

	if te_n > 0 && c.req.line.version == {1, 0} {
		return false
	}

	// RFC 9112 6.3: Reject requests containing both Transfer-Encoding and Content-Length,
	// multiple Content-Length headers, or an invalid Content-Length value.
	clen := 0
	{
		content_length_n := 0
		iter := headers_get_all_iterator(&c.req.headers, .Content_Length)
		for cl_val in headers_get_all_iter(&iter) {
			if te_n > 0 {
				return false
			}

			content_length_n += 1
			if content_length_n > 1 {
				return false
			}

			parsed_cl, ok := parse_int(cl_val)
			if !ok {
				return false
			}
			clen = parsed_cl
		}
	}

	// RFC 7230 5.4: Server MUST respond with 400 to any request
	// with multiple "Host" header fields.
	{
		host_n := 0
		iter := headers_get_all_iterator(&c.req.headers, .Host)
		for _ in headers_get_all_iter(&iter) {
			host_n += 1
			if host_n > 1 {
				break
			}
		}

		// RFC 9112 §3.2: A server MUST respond with a 400 (Bad Request) status code to any
		// HTTP/1.1 request message that lacks a Host header field, or any request with multiple Host headers.
		if host_n > 1 || (c.req.line.version != {1, 0} && host_n != 1) {
			return false
		}
	}

	c.req.has_consumed_body = te_n == 0 && clen == 0
	return true
}

@(private="file")
_prep_shutdown_op :: proc(s: ^Server) {
	shutdown_op := nbio.prep_next_tick(proc(op: ^nbio.Operation) {
		shutdown((^Server)(op.user_data[0]))
	})
	shutdown_op.user_data[0] = s
	sync.atomic_store(&s._shutdown_op, shutdown_op)
}

/*
Acquires the calling thread's `nbio` event loop, binds and starts listening on the configured
endpoint (populating `s.endpoint`), and prepares `shutdown_async` without spawning worker threads
yet.

Use together with `serve` and `server_destroy` when you need to run code between binding the socket and
starting the accept loop — for example to inspect an `OS_ASSIGNED_PORT` on `s.endpoint`, drop OS
privileges while still single-threaded, or signal readiness. `listen`, `serve`, and `server_destroy` must
be called on the same thread.
*/
@(require_results)
listen :: proc(s: ^Server) -> (err: Error) {
	if s.allocator.procedure == nil {
		s.allocator = context.allocator
	}
	_options_apply_defaults(&s.opts)
	s._serve_err = nil

	_acquire_event_loop(s) or_return
	s._has_event_loop = true
	defer if err != nil {
		server_destroy(s)
	}

	if listen_err := _listen(s); listen_err != nil {
		switch lerr in listen_err {
		case nbio.Listen_Error:        return lerr
		case nbio.Create_Socket_Error: return lerr
		case nbio.Bind_Error:          return lerr
		}
	}

	_prep_shutdown_op(s)
	return nil
}

/*
Spawns the server's worker threads and serves requests on `s` until `shutdown` or `shutdown_async`
is called (or a fatal event-loop error occurs).

Call after `listen`, or pass a pre-bound listening `socket` (must already be associated with the
calling thread's event loop on Windows). When passing a custom `socket`, the caller retains
ownership and is responsible for closing it (`server_destroy` only closes sockets opened by `listen`).
Always defer `server_destroy(&s)` to clean up worker threads, arenas, and event-loop references.
Must be called on the same thread as `listen` (if called) and `server_destroy`. Calls
`free_all(context.temp_allocator)` on the calling thread every event-loop tick, so do not retain
temp-allocated data across `serve`.
*/
@(require_results)
serve :: proc(s: ^Server, socket: nbio.TCP_Socket = {}) -> (err: Serve_Error) {
	if socket != {} {
		assert(s.socket == {}, "server is already listening on a socket")
		s.socket = socket
		s._owns_socket = false
		if bound_ep, ep_err := nbio.bound_endpoint(socket); ep_err == nil {
			s.endpoint = bound_ep
		}
	}
	assert(s.socket != {}, "server is not listening; call listen first or pass a pre-bound socket")
	_validate_handlers(s.opts.handlers, "HTTP server does not have a request handler set")

	if s.allocator.procedure == nil {
		s.allocator = context.allocator
	}
	_options_apply_defaults(&s.opts)

	if !s._has_event_loop {
		_acquire_event_loop(s) or_return
		s._has_event_loop = true
	}

	if sync.atomic_load(&s._shutdown_op) == nil && !sync.atomic_load(&s.shutting_down) {
		_prep_shutdown_op(s)
	}

	if thread_err := _setup_threads(s); thread_err != nil {
		return General_Error.Allocation_Failed
	}

	sync.one_shot_event_signal(&s.serve)
	_server_thread_serve(_td)
	if op := sync.atomic_exchange(&s._shutdown_op, nil); op != nil {
		nbio.reattach(op)
	}
	sync.wait(&s.running_threads)
	return s._serve_err
}

/*
Cleans up all resources owned by `s` (worker threads, connection pools, arenas, listener socket
created by `listen`, and event-loop reference).

Safe and idempotent to defer immediately after `server_make` (even if `listen` fails or `serve`
is not called). Must be called on the same thread as `listen` and `serve`.
*/
server_destroy :: proc(s: ^Server) {
	if s.threads != nil {
		sync.atomic_store(&s.shutting_down, true)
		sync.one_shot_event_signal(&s.serve)
		for &t in s.threads[1:] {
			if t.thread != nil {
				thread.destroy(t.thread)
				t.thread = nil
			}
		}
	}

	if op := sync.atomic_exchange(&s._shutdown_op, nil); op != nil {
		nbio.reattach(op)
	}

	if s.socket != {} {
		if s._owns_socket {
			net.close(s.socket)
		}
		s.socket = {}
		s._owns_socket = false
	}

	if s._has_event_loop {
		nbio.release_thread_event_loop()
		s._has_event_loop = false
	}

	if s.threads != nil {
		for &t in s.threads {
			xar.freelist_destroy(&t.connections)
			_server_thread_free_arenas_destroy(&t)
		}
		if len(s.threads) > 0 && _td == &s.threads[0] {
			_td = nil
		}
		delete(s.threads, s.allocator)
		s.threads = nil
	}

	s.endpoint        = {}
	s.serve           = {}
	s.running_threads = {}
	s._serve_err      = nil
	sync.atomic_store(&s.shutting_down, false)
}

/*
Binds `s`, starts worker threads, and blocks serving requests until `shutdown` or `shutdown_async`
is called (or a fatal event-loop error occurs), cleaning up all resources before returning.

Calls `free_all(context.temp_allocator)` on the calling thread every event-loop tick, so do not
retain temp-allocated data across `listen_and_serve`.
*/
@(require_results)
listen_and_serve :: proc(s: ^Server) -> Error {
	listen(s) or_return
	defer server_destroy(s)
	if err := serve(s); err != nil {
		switch serr in err {
		case General_Error:     return serr
		case nbio.Accept_Error: return serr
		}
	}
	return nil
}

// Validates HTTP field-value / chunk-line bytes, rejecting CTLs (< 0x20 except HTAB) and DEL (0x7F).
@(private)
_valid_field_bytes :: proc(data: []byte) -> bool {
	for b in data {
		if (b < 0x20 && b != '\t') || b == 0x7f {
			return false
		}
	}
	return true
}

// Parses a header line into a validated token key and trimmed field value.
@(require_results)
header_parse :: proc(line: string) -> (key, value: string, ok: bool) #no_bounds_check {
	colon := strings.index_byte(line, ':')
	(colon > 0) or_return

	key = line[:colon]
	headers_valid_key(key) or_return

	value = strings.trim(line[colon + 1:], " \t")
	_valid_field_bytes(transmute([]byte)value) or_return
	ok = true
	return
}

// PERF: we could read the next request after "consume body" is done already, while response is still being sent

_write_response_heading :: proc(ctx: ^Ctx, extra_cap := 0) -> (err: runtime.Allocator_Error) {
	append_str :: #force_inline proc(buf: ^[dynamic]byte, s: string) -> runtime.Allocator_Error {
		_, aerr := append(buf, s)
		return aerr
	}

	res := &ctx.res
	assert(len(res._buf) == 0)
	defer if err != nil {
		clear(&res._buf)
	}

	c := _connection_of_context(ctx)

	// PERF: to avoid resizes and reallocs of the buffer.
	// We could keep a list of buffers instead.

	MIN             :: len("HTTP/1.1 200 \r\ndate: \r\ncontent-length: 1000\r\n") + DATE_LENGTH
	AVG_HEADER_SIZE :: 20
	reserve_size    := MIN + (AVG_HEADER_SIZE * headers_len(res.headers)) + (res._content_type != 0 ? 40 : 0) + extra_cap
	_ = reserve(&res._buf, reserve_size)

	append_str(&res._buf, "HTTP/1.1 ") or_return

	status := status_string(res.status)
	if status == "" {
		buf: [20]byte
		append_str(&res._buf, strconv.write_int(buf[:], i64(res.status), 10)) or_return
		append_str(&res._buf, " \r\n") or_return
	} else {
		append_str(&res._buf, status) or_return
		append_str(&res._buf, "\r\n") or_return
	}

	// Per RFC 9910 6.6.1 a Date header must be added in 2xx, 3xx, 4xx responses.
	if !headers_has(res.headers, .Date) {
		append_str(&res._buf, "Date: ") or_return
		if _, aerr := append(&res._buf, .._td.date[:]); aerr != nil {
			return aerr
		}
		append_str(&res._buf, "\r\n") or_return
	}

	if _response_allows_body(c) && res._content_length > 0 && !headers_has(res.headers, .Content_Length) && !headers_has(res.headers, .Transfer_Encoding) {
		append_str(&res._buf, "Content-Length: ") or_return
		buf: [20]byte
		append_str(&res._buf, strconv.write_int(buf[:], i64(res._content_length - 1), 10)) or_return
		append_str(&res._buf, "\r\n") or_return
	}

	if res._content_type != 0 && !headers_has(res.headers, .Content_Type) {
		append_str(&res._buf, "Content-Type: ") or_return
		append_str(&res._buf, mime_to_content_type(Mime_Type(res._content_type - 1))) or_return
		append_str(&res._buf, "\r\n") or_return
	}

	if !_response_switches_protocol(c) && _response_must_close(c) && !headers_has_token(&res.headers, .Connection, "close") {
		append_str(&res._buf, "Connection: close\r\n") or_return
		res._close_announced = true
	}

	for i := 0; header, value in headers_iter(&res.headers, &i) {
		headers_valid_key(header) or_continue
		append_str(&res._buf, header) or_return
		append_str(&res._buf, ": ") or_return

		for value := value; part in header_value_iterator(&value) {
			append_str(&res._buf, part) or_return
		}

		append_str(&res._buf, "\r\n") or_return
	}

	append_str(&res._buf, "\r\n") or_return

	_headers_set_readonly(&res.headers)
	return nil
}

Send_Error :: nbio.Send_File_Error

/*
Callback invoked on the owning server thread when a `send`, `send_chunk`, `send_file`, or
`send_heading` operation completes.

May be invoked synchronously (e.g. on `HEAD`, empty post-heading sends, or immediate send
errors / already-errored connections); stop sending when `err != nil`.
*/
Send_Callback :: proc(ctx: ^Ctx, err: Send_Error)

@(private)
_send_error_skip_graceful_close :: proc(err: Send_Error) -> bool {
	tcp_err, is_tcp := err.(nbio.TCP_Send_Error)
	if !is_tcp {
		return false
	}

	#partial switch tcp_err {
	case .Connection_Closed, .Not_Connected, .Network_Unreachable, .Host_Unreachable, .Timeout, .Invalid_Argument:
		return true
	}
	return false
}

_on_send :: proc(op: ^nbio.Operation, c: ^Connection, on_sent: Send_Callback) {
	context.temp_allocator = temp_allocator(c)

	sent:  int
	total: int
	err:   Send_Error
	#partial switch op.type {
	case .Send:
		sent = op.send.sent
		if op.send.err != nil {
			err = op.send.err.(nbio.TCP_Send_Error)
		}

		// Make sure the buffers given to the send are still not poisoned.
		// Hard to catch without it because there is no direct use after the `send` call.
		for buf in op.send.bufs {
			assert(sanitizer.address_region_is_poisoned(buf) == nil)
			total += len(buf)
		}

	case .Send_File:
		sent  = op.sendfile.sent
		total = op.sendfile.nbytes
		err   = op.sendfile.err

	case:
		unimplemented("_on_send type")
	}

	if sent > 0 {
		budget_update(&c.res.budget, sent, _since(c.res._last_send))
		c.res.sent += sent
	}

	if err == nil && sent == 0 && total > 0 {
		err = nbio.TCP_Send_Error.Connection_Closed
	}

	if err == nil && c.res._state != .Error {
		if q := context_get(&c.ctx, _Send_Queue); q != nil && queue.len(q^) == int(c.res._sends) {
			front := queue.front_ptr(q)
			if sent > 0 && _advance_pending(front, sent) {
				derr, ok := _dispatch_front(c, front)
				if ok {
					return
				}
				err = derr
				if err == nil {
					_finish_send(c, on_sent, nbio.TCP_Send_Error.Connection_Closed, skip_graceful_override = false)
					return
				}
			}
		} else if op.type == .Send && sent < total {
			derr, ok := _dispatch_bufs(c, slice.advance_slices(op.send.bufs, sent), on_sent, allow_chunk = false)
			if ok {
				return
			}
			err = derr
		}
	}

	_finish_send(c, on_sent, err)
}

@(private)
_finish_send :: proc(c: ^Connection, on_sent: Send_Callback, err: Send_Error, skip_graceful_override: Maybe(bool) = nil) {
	err := err
	if err != nil {
		c.res._state = .Error
	}
	skip_graceful := skip_graceful_override.? or_else _send_error_skip_graceful_close(err)

	cb := on_sent
	cb_err := err
	if cb_err == nil && c.res._state == .Error {
		cb_err = nbio.TCP_Send_Error.Connection_Closed
	}
	for {
		if q := context_get(&c.ctx, _Send_Queue); q != nil && queue.len(q^) == int(c.res._sends) {
			_ = queue.pop_front(q)
		}
		c.res._sends -= 1
		had_queued := c.res._sends > 0

		if cb != nil {
			destroy_flag: _Destroy_Flag
			_destroy_flag_push(c, &destroy_flag)

			cb(&c.ctx, cb_err)
			if _destroy_flag_pop(c, &destroy_flag) {
				return
			}
		}

		if !had_queued {
			break
		}
		q := context_get(&c.ctx, _Send_Queue)
		if q == nil || queue.len(q^) == 0 {
			break
		}
		front := queue.front_ptr(q)

		if c.res._state != .Error {
			derr, ok := _dispatch_front(c, front)
			if ok {
				return
			}
			if derr != nil {
				err = derr
				if _send_error_skip_graceful_close(derr) {
					skip_graceful = true
				}
			}
		}
		cb = front.on_sent
		cb_err = err if err != nil else nbio.TCP_Send_Error.Connection_Closed
	}

	_check_send_done(c, skip_graceful)
}

_check_send_done :: proc(c: ^Connection, skip_graceful := false) {
	assert(c.res._sends >= 0)
	if (c.res._state != .Sent && c.res._state != .Error) || c.res._sends > 0 {
		return
	}

	if c.res._state == .Error && skip_graceful {
		_connection_destroy(c)
		return
	}

	if c.res._state == .Error || _response_switches_protocol(c) || _response_must_close(c) || _response_has_close(&c.res) {
		connection_close(c)
		return
	}

	_connection_run_deferred(c)

	_serve_connection(c)
}

@(private="file")
_response_has_close :: proc(res: ^Response) -> bool {
	return res._close_announced || headers_has_token(&res.headers, .Connection, "close")
}

// Determines if the connection needs to be closed after sending the response.
_response_must_close :: proc(c: ^Connection) -> bool {
	if sync.atomic_load(&_td.s.shutting_down) {
		return true
	}

	// If the request we are responding to indicates it is closing the connection, close our side too.
	if headers_has_token(&c.req.headers, .Connection, "close") {
		return true
	}

	// HTTP 1.0 does not have persistent connections.
	line := c.req.line
	if line.version == {1, 0} {
		return true
	}

	// A body-allowing response with neither Content-Length nor Transfer-Encoding is close-delimited (RFC 9112 §6.3).
	if _response_allows_body(c) && !_response_has_framing(&c.res) {
		return true
	}

	// If the request had a body that was not fully consumed, close the connection
	// so leftover body bytes on the wire are not misparsed as the next request.
	if !c.req.has_consumed_body {
		return true
	}

	return false
}

@(private="file")
_date_update :: proc(_: ^nbio.Operation) {
	_td.curr_date = nbio.timeout(time.Second, _date_update)
	date_write(_td.date[:], nbio.now())
	_td.arena_trim_ticks += 1
	if _td.arena_trim_ticks >= ARENA_TRIM_INTERVAL {
		_td.arena_trim_ticks = 0
		_server_thread_free_arenas_trim(_td)
	}
}

@(private)
_now :: #force_inline proc() -> time.Time {
	return nbio.now()
}

@(private)
_since :: proc(t: time.Time) -> time.Duration {
	return max(0, time.diff(t, _now()))
}
