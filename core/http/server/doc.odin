// Package `http_server` implements an asynchronous HTTP/1.1 server built on `core:nbio`.
//
// It handles HTTP/1.1 only (no built-in TLS; terminate TLS in front of the
// server or layer it externally), runs one event loop per server thread, manages
// per-request memory automatically, and applies default size and timeout limits.
//
// You can run the package directly to serve files from the current working directory:
// 	odin run core:http/server
//
// **Quick Start**:
//
// Create a `Router`, register routes, configure `Options`, and call
// `listen_and_serve`. Use `core:terminal.set_termination_handler` with
// `shutdown_async` to drain in-flight requests cleanly on Ctrl-C/SIGTERM (or
// call `shutdown` from any normal thread or handler).
//
// If you need to do work between binding the socket and starting the accept loop
// (such as reading `s.endpoint` when using `OS_ASSIGNED_PORT`, dropping OS
// privileges while single-threaded, or signaling readiness), use `listen(&s)` ->
// `serve(&s)` (or pass a pre-bound `nbio.TCP_Socket` to `serve(&s, socket)`)
// with `defer server_destroy(&s)` on the same thread.
//
// Example:
// 	package main
//
// 	import "core:fmt"
// 	import "core:terminal"
// 	import http "core:http/server"
//
// 	main :: proc() {
// 		r := http.router_make()
// 		defer http.router_destroy(r)
//
// 		http.route_get(&r, "/", proc(ctx: ^http.Ctx) {
// 			http.respond_plain(ctx, "Hellope!\n")
// 		})
// 		http.route_get(&r, "/hello/:name", proc(ctx: ^http.Ctx) {
// 			name := http.route_param(ctx, "name")
// 			http.respond_plain(ctx, fmt.tprintf("Hello, %s!\n", name))
// 		})
//
// 		s := http.server_make({
// 			handlers = {http.logged, http.router(&r)},
// 		})
//
// 		terminal.set_termination_handler(proc "contextless" (server: rawptr) -> bool {
// 			return http.shutdown_async((^http.Server)(server))
// 		}, rawptr(&s))
// 		defer terminal.set_termination_handler(nil, nil)
//
// 		err := http.listen_and_serve(&s)
// 		fmt.assertf(err == nil, "server error: %v", err)
// 	}
//
//
// **Routing, Middleware, and Request Context**:
//
// Requests flow through a `[]Handler` chain (`Options.handlers`).
// Each `Handler` is either a terminal `proc(ctx: ^Ctx)`
// or middleware `proc(ctx: ^Ctx, next: []Handler)` (or a user-data variant created with `handler`).
// Middleware continues the chain with `handle(next, ctx)` or short-circuits by responding directly.
// `handle(next, ctx)` should be the last thing a middleware does, do not access `ctx` afterwards
// because downstream handlers may complete, detach, or abort the connection synchronously
// (register a `response_defer` beforehand for post-response work, as `logged` does).
// Every accepted request must eventually finish by calling a `respond*` procedure, `connection_close`,
// or `connection_detach` (failing to respond leaves the connection open and blocks `shutdown`).
//
// `Router` matches methods and percent-decoded paths with static segments,
// `:param` captures, `*` prefix wildcards, and mounted sub-routers. Built-in
// helpers cover request logging (`logged`), per-request state (`context_add` /
// `context_get`), post-response cleanup (`response_defer`), headers, cookies,
// query strings, and URL-encoded forms.
//
// Example: [[ core/http/server/examples/json_api ; https://github.com/odin-lang/Odin/tree/master/core/http/server/examples/json_api ]]
//
//
// **Memory and Lifetimes**:
//
// Handlers and HTTP callbacks run with a per-request `context.temp_allocator`
// (and `transaction_allocator(ctx)`) whose memory is reclaimed automatically when
// the response finishes.
//
// - *Async responses do not copy*: `respond_bytes`, `respond_plain`, `respond_html`,
//   `send`, `send_chunk`, `set_header`, and `respond_file_path` keep references to
//   the slices you pass until I/O completes. Use literals, globals,
//   `context.temp_allocator` (without freeing it early), or `transaction_allocator(ctx)`
// - *Request data is request-scoped*: slices from the request line, headers, route
//   parameters, cookies, and `body_parser` are invalidated once the response
//   completes (including across keep-alive requests). Clone anything you retain
//   beyond the request.
// - *Raw `core:nbio` callbacks*: callbacks registered directly with `nbio` run with
//   the thread's tick-scoped temp allocator rather than the request's; rebind
//   `context.temp_allocator = http.temp_allocator(ctx)` inside them before using
//   `context.temp_allocator` for response data.
//
//
// **Responses and File Serving**:
//
// Call a `respond_*` procedure (`respond`, `respond_plain`, `respond_html`,
// `respond_bytes`, `respond_json`, `respond_file`, `respond_handle`,
// `respond_file_path`, `respond_file_content`, `respond_dir`) once to finish a
// response, or stream data incrementally with `send`, `send_chunk`, and `send_file`
// before calling `respond`.
//
// File-serving procedures detect MIME types, handle conditional GET requests
// (`If-None-Match` / `If-Modified-Since` -> `304 Not Modified`), and handle
// `Range` / `If-Range` automatically; pre-set `Content-Type`,
// `Accept-Ranges: none`, `ETag`, or `Last-Modified` before responding to
// override that behavior. When serving an already-open file with `respond_file`
// or `respond_handle`, keep it open until the response completes using
// `response_defer` — never close it with `defer os.close(f)`.
//
// Example: [[ core/http/server/examples/static_files ; https://github.com/odin-lang/Odin/tree/master/core/http/server/examples/static_files ]]
//
//
// **Request Bodies**:
//
// Use the `body_parser` middleware when you want the full body buffered before
// your handler runs (`body_parser_collect`, `body_parser_iterator`,
// `body_parser_stream`). For large uploads or streaming, call `body(ctx, cb)`
// directly: by default (`retain = false`) the chunk slice is reused across
// callbacks, so async consumers must either copy it before returning or pause
// reads with `body_pause` / `body_resume`.
//
// Example: [[ core/http/server/examples/file_upload ; https://github.com/odin-lang/Odin/tree/master/core/http/server/examples/file_upload ]]
//
//
// **Limits**:
//
// Default size, timeout, and minimum transfer-rate limits apply to headers,
// bodies, and responses (`DEFAULT_HEADERS_LIMITS`, `DEFAULT_BODY_LIMITS`,
// `DEFAULT_SEND_LIMITS`, `DEFAULT_MAX_HEADERS`). Pass `NO_LIMITS` in
// `Options` to disable limits, or override them per request/response with
// `request_set_limits` / `response_set_limits` (the `^Limits` pointer must
// outlive the request).
//
//
// **Threading and Worker Pools**:
//
// `Server` runs one event loop per server thread (`Options.thread_count`,
// with optional `thread_initializer` / `thread_deinitializer` hooks). Handlers run
// concurrently across threads, so synchronize shared state and avoid blocking
// server threads.
//
// To offload blocking or CPU-heavy work to a worker pool, capture
// `nbio.current_thread_event_loop()` before offloading; a worker thread may read
// request state and allocate response data on the request's allocators while only
// one thread touches `ctx`, then post the `respond*` / `send*` call back to that
// event loop with `nbio.next_tick_poly`.
//
// Examples:
// - [[ core/http/server/examples/worker_pool ; https://github.com/odin-lang/Odin/tree/master/core/http/server/examples/worker_pool ]]
// - [[ core/http/server/examples/graceful_shutdown ; https://github.com/odin-lang/Odin/tree/master/core/http/server/examples/graceful_shutdown ]]
//
//
// **Protocol Upgrades**:
//
// To upgrade a connection (e.g. WebSockets or a custom protocol), set status
// `.Switching_Protocols` and call `send_heading` without calling `respond`. You
// can keep the connection managed by the server to continue using `Scanner` and
// `send`, or take direct ownership of the socket and any unread bytes with
// `connection_detach`.
//
// Example: [[ core/http/server/examples/upgrade ; https://github.com/odin-lang/Odin/tree/master/core/http/server/examples/upgrade ]]
package http_server
