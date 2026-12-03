#+vet explicit-allocators
package http_server

import "base:intrinsics"
import "base:runtime"

import "core:fmt"
import "core:io"
import "core:log"
import "core:net"
import "core:strconv"
import "core:time"

Handle_Proc          :: proc(ctx: ^Ctx)
Middleware_Proc      :: proc(ctx: ^Ctx, next: []Handler)
Data_Handle_Proc     :: proc(user_data: rawptr, ctx: ^Ctx)
Data_Middleware_Proc :: proc(user_data: rawptr, ctx: ^Ctx, next: []Handler)

Data_Handler :: struct {
	user_data: rawptr,
	handle:    Data_Handle_Proc,
}

Data_Middleware :: struct {
	user_data: rawptr,
	handle:    Data_Middleware_Proc,
}

/*
A request handler or middleware element in a `[]Handler` chain (`Options.handlers` or a `Router` route).

Terminal handlers (`Handle_Proc`, `Data_Handler`) must appear last in a chain; middleware
(`Middleware_Proc`, `Data_Middleware`) receive the remaining slice as `next` and either invoke
`handle(next, ctx)` to continue or respond directly to short-circuit. Calling `handle(next, ctx)`
should be the last thing a middleware does: do not touch `ctx` (or `context.temp_allocator`) after
`handle` returns, since downstream handlers may complete, detach, or abort and destroy the
connection synchronously (use `response_defer` before calling `handle` for post-response work, as
`logged` does). Every accepted request must eventually end via a `respond*` procedure,
`connection_close`, or `connection_detach`.
*/
Handler :: union {
	Handle_Proc,
	Middleware_Proc,
	Data_Handler,
	Data_Middleware,
}

@(private)
_validate_handlers :: proc(handlers: []Handler, empty_msg := "handlers cannot be empty", loc := #caller_location) {
	assert(len(handlers) > 0, empty_msg, loc)
	for elem, i in handlers {
		is_middleware := false
		switch h in elem {
		case Handle_Proc:
			assert(h != nil, "nil handler proc", loc)
		case Data_Handler:
			assert(h.handle != nil, "nil handler proc", loc)
		case Middleware_Proc:
			assert(h != nil, "nil middleware proc", loc)
			is_middleware = true
		case Data_Middleware:
			assert(h.handle != nil, "nil middleware proc", loc)
			is_middleware = true
		case nil:
			panic("nil HTTP handler", loc)
		}
		if i < len(handlers) - 1 {
			assert(is_middleware, "terminal handler cannot be followed by another handler", loc)
		} else {
			assert(!is_middleware, "handler chain must end with a terminal handler", loc)
		}
	}
}

@(require_results)
handler_with_data :: proc "contextless" (user_data: rawptr, handle: Data_Handle_Proc) -> Handler {
	return Data_Handler{user_data = user_data, handle = handle}
}

@(require_results)
middleware_with_data :: proc "contextless" (user_data: rawptr, handle: Data_Middleware_Proc) -> Handler {
	return Data_Middleware{user_data = user_data, handle = handle}
}

/* Wraps a handler or middleware procedure together with an opaque `user_data` pointer (which must outlive the handler). */
handler :: proc {
	handler_with_data,
	middleware_with_data,
}

/*
Executes the next handler in `handlers` (typically called by middleware with `next`). No-op when `handlers` is empty.

Should be the last thing a middleware does: do not access `ctx` (or `context.temp_allocator`)
after `handle` returns, as downstream handlers may destroy or detach the connection synchronously
(register a `response_defer` beforehand for post-response work).
*/
handle :: proc(handlers: []Handler, ctx: ^Ctx) {
	if len(handlers) == 0 {
		return
	}
	rest := handlers[1:]
	switch h in handlers[0] {
	case Handle_Proc:
		assert(h != nil, "nil handler proc")
		assert(len(rest) == 0, "terminal handler cannot be followed by another handler")
		h(ctx)
	case Data_Handler:
		assert(h.handle != nil, "nil handler proc")
		assert(len(rest) == 0, "terminal handler cannot be followed by another handler")
		h.handle(h.user_data, ctx)
	case Middleware_Proc:
		assert(h != nil, "nil middleware proc")
		h(ctx, rest)
	case Data_Middleware:
		assert(h.handle != nil, "nil middleware proc")
		h.handle(h.user_data, ctx, rest)
	case nil:
		panic("nil HTTP handler")
	}
}

handler_404 :: proc(ctx: ^Ctx) {
	ctx.res.status = .Not_Found
	respond(ctx)
}

@(private="file")
_logged_write :: proc(ctx: ^Ctx, start: time.Time) {
	status_buf: [20]byte
	status := status_string(ctx.res.status)
	if status == "" {
		status = strconv.write_int(status_buf[:], i64(ctx.res.status), 10)
	}

	if context.logger.procedure == runtime.default_logger_proc {
		date: [DATE_LENGTH]byte
		date_write(date[:], _now())
		fmt.eprintfln(
			"[%v] %v - %v %q %v.%v -> %v %m %v",
			string(date[:]),
			net.endpoint_to_string(remote_endpoint(ctx), transaction_allocator(ctx)),
			method_string(ctx.req.line.method),
			ctx.req.line.target,
			ctx.req.line.version.major,
			ctx.req.line.version.minor,
			status,
			ctx.res.sent,
			_since(start),
		)
	} else {
		context.logger.options -= {.Line, .Short_File_Path, .Long_File_Path, .Procedure}
		log.infof(
			"%v - %v %q %v.%v -> %v %m %v",
			net.endpoint_to_string(remote_endpoint(ctx), transaction_allocator(ctx)),
			method_string(ctx.req.line.method),
			ctx.req.line.target,
			ctx.req.line.version.major,
			ctx.req.line.version.minor,
			status,
			ctx.res.sent,
			_since(start),
		)
	}
}

/*
A middleware that logs requests.

If no `context.logger` is set up, it is logged to stderr.

Rather than providing tons of configuration options,
you are encouraged to copy+paste the implementation allowing you to configure it exactly as wanted.
*/
logged :: proc(ctx: ^Ctx, next: []Handler) {
	response_defer(ctx, _now(), _logged_write)

	handle(next, ctx)
}

_Body_Parser_State :: struct {
	next:  []Handler,
	parts: [dynamic][]byte,
}

/*
Middleware that buffers the entire request body (`body(..., retain = true)`) onto `transaction_allocator(ctx)`
under `body_limits` before invoking `next`.

Requires a non-empty `next` handler chain. Downstream handlers can read the buffered body with
`body_parser_collect`, `body_parser_iterator`, or `body_parser_stream`. For large uploads or
bounded-memory streaming, use `body` directly instead.
*/
body_parser :: proc(ctx: ^Ctx, next: []Handler) {
	assert(len(next) > 0, "body_parser requires a non-empty next handler chain")
	s, add_err := context_add(ctx, _Body_Parser_State{
		next = next,
	})
	if add_err != nil {
		_invalid_request(_connection_of_context(ctx), .Internal_Server_Error)
		return
	}
	s.parts.allocator = transaction_allocator(ctx)

	body(ctx, on_body, retain = true)

	on_body :: proc(ctx: ^Ctx, body: []byte, is_partial: bool) {
		s := context_get(ctx, _Body_Parser_State)
		assert(s != nil)

		if len(body) > 0 {
			if _, app_err := append(&s.parts, body); app_err != nil {
				_invalid_request(_connection_of_context(ctx), .Internal_Server_Error)
				return
			}
		}

		if !is_partial {
			handle(s.next, ctx)
		}
	}
}

/*
Returns the full request body buffered by `body_parser` (returning `false` if `body_parser` was
not run, on size overflow, or on OOM).

Returns `nil` without allocating when the body is empty, and aliases the buffered chunk directly
without allocating when the body arrived in a single chunk; otherwise concatenates chunks into
a slice allocated with `allocator`. The returned slice is request-scoped. Clone it to retain
beyond the response or before mutating.
*/
@(require_results)
body_parser_collect :: proc(ctx: ^Ctx, allocator := context.temp_allocator, loc := #caller_location) -> ([]byte, bool) {
	state := context_get(ctx, _Body_Parser_State)
	if state == nil {
		return nil, false
	}

	switch len(state.parts) {
	case 0:
		return nil, true
	case 1:
		return state.parts[0], true
	}

	overflown: bool
	n: int
	for part in state.parts {
		n, overflown = intrinsics.overflow_add(n, len(part))
		if overflown {
			return nil, false
		}
	}

	buf, err := make([]byte, n, allocator, loc)
	if err != nil {
		return nil, false
	}

	n = 0
	for part in state.parts {
		n += copy(buf[n:], part)
	}

	return buf, true
}

Body_Parser_Iterator :: struct {
	state: ^_Body_Parser_State,
	i:     int,
}

/* Zero-copy iterator over the raw body chunks buffered by `body_parser`. */
@(require_results)
body_parser_iterator :: proc(ctx: ^Ctx) -> Body_Parser_Iterator {
	return {
		state = context_get(ctx, _Body_Parser_State),
		i     = 0,
	}
}

/* Advances `s`, returning the next `(chunk, index, ok)` slice zero-copy. */
@(require_results)
body_parser_iter :: proc(s: ^Body_Parser_Iterator) -> ([]byte, int, bool) {
	if s.state == nil || len(s.state.parts) <= s.i {
		return nil, 0, false
	}

	defer s.i += 1
	part := s.state.parts[s.i]
	return part, s.i, true
}

Body_Parser_Stream :: struct {
	state: ^_Body_Parser_State,
	off:   i64,
}

/* Initializes a read-only seekable `Body_Parser_Stream` over the chunks buffered by `body_parser` (must be called after `body_parser`). */
body_parser_stream_init :: proc(s: ^Body_Parser_Stream, ctx: ^Ctx) {
	s.state = context_get(ctx, _Body_Parser_State)
	assert(s.state != nil)
	s.off = 0
}

/* Returns an `io.Stream` (`Read`, `Read_At`, `Seek`, `Size`) backed zero-copy by `s` (which must outlive the stream). */
@(require_results)
body_parser_stream :: proc(s: ^Body_Parser_Stream) -> io.Stream {
	return {
		data = s,
		procedure = proc(s: rawptr, mode: io.Stream_Mode, buf: []byte, off: i64, from: io.Seek_From) -> (i64, io.Error) {
			s := (^Body_Parser_Stream)(s)

			switch mode {
			case .Read:
				n, err := read_at(s, buf, s.off)
				s.off += n
				return n, err

			case .Read_At:
				return read_at(s, buf, off)

			case .Seek:
				new_off: i64
				switch from {
				case .Start:
					new_off = off
				case .Current:
					new_off = s.off + off
				case .End:
					size: i64
					for part in s.state.parts {
						size += i64(len(part))
					}
					new_off = size + off
				case:
					return 0, .Invalid_Whence
				}
				if new_off < 0 {
					return 0, .Invalid_Offset
				}
				s.off = new_off
				return s.off, nil

			case .Size:
				size: i64
				for part in s.state.parts {
					size += i64(len(part))
				}
				return size, nil

			case .Query:
				return io.query_utility({.Read, .Read_At, .Seek, .Size, .Query})

			case .Close, .Flush, .Write, .Write_At, .Destroy:
				return 0, .Unsupported

			case:
				return 0, .Unsupported
			}

			read_at :: proc(s: ^Body_Parser_Stream, buf: []byte, off: i64) -> (i64, io.Error) {
				if len(buf) == 0 {
					return 0, nil
				}
				if off < 0 {
					return 0, .Invalid_Offset
				}

				curr: i64
				start_idx: int
				start_part := -1
				for part, i in s.state.parts {
					if curr + i64(len(part)) > off {
						start_part = i
						start_idx  = int(off - curr)
						break
					}

					curr += i64(len(part))
				}

				if start_part == -1 {
					if off == curr {
						return 0, .EOF
					}
					return 0, .Invalid_Offset
				}

				n := copy(buf, s.state.parts[start_part][start_idx:])
				if n < len(buf) {
					for part in s.state.parts[start_part+1:] {
						n += copy(buf[n:], part)
						if n == len(buf) { break }
					}
				}

				return i64(n), nil
			}
		},
	}
}
