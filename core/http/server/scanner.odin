#+vet explicit-allocators
package http_server

import "base:runtime"

import "core:bytes"
import "core:mem"
import "core:nbio"
import "core:strings"
import "core:time"

/*
Tokenizes buffered bytes for `Scanner`.

`procedure(user_data, data)` inspects currently buffered `data` and returns
`(offset, n, advance, ok)`: when `ok` is `true`, `data[offset:][:n]` is passed to the `Scan_Cb`
and `advance` bytes are consumed from the read head.
*/
Scan_Splitter :: struct {
	procedure: proc(user_data: rawptr, data: []byte) -> (int, int, int, bool),
	user_data: rawptr,
}

Scan_Cb :: proc(c: ^Connection, data: []byte)

Scan :: struct {
	split:     Scan_Splitter,
	allocator: ^Arena,
	callback:  Scan_Cb,
	// If > 0 (body scans), the buffer starts at `<= BODY_BUF_SIZE` and grows geometrically up to this size,
	// instead of being sized by the pending token.
	buf_cap:   i32,
	// If true, `data` passed to `callback` is only valid until it returns and the buffer is reused for later recvs.
	reuse:     bool,
}

/*
Asynchronous buffered socket reader used internally for HTTP parsing and available on upgraded
connections (when not using `connection_detach`).
*/
Scanner :: struct {
	c:          ^Connection,

	buf:        []byte,
	read_head:  int,
	write_head: int,
	allocator:  ^Arena,

	scan:       Scan,

	is_pumping:   bool,
	// Set when `buf` was allocated for a `reuse` scan and nothing handed out of it outlives a callback,
	// so it may be compacted, overwritten, and released when replaced.
	buf_reusable: bool,

	last_recv_start: time.Time,
}

_MULTIPLIER          :: 512
_BODY_BUF_SIZE       :: 16 * mem.Kilobyte - size_of(_Arena_Block)
_STREAM_MAX_BUF_SIZE :: 256 * mem.Kilobyte - size_of(_Arena_Block)
_RETAIN_MAX_BUF_SIZE :: 32 * mem.Megabyte
_MAX_CHUNK_SIZE_LINE :: 4096

// Returns a buffer size of at least `min_needed`, aiming for `want` but at most `cap` (if > 0),
// rounded to make full use of arena blocks.
_scanner_buf_size :: proc(min_needed: int, want := 0, cap := 0) -> int {
	size := max(min_needed, want)
	if cap > 0 && size > cap {
		return max(_arena_fit_size(cap, round_down = true), _arena_fit_size(min_needed))
	}
	return _arena_fit_size(size)
}

@(private="file")
_body_buf_cap :: proc(c: ^Connection, retain: bool, hint := -1) -> i32 {
	max_cap := retain ? _RETAIN_MAX_BUF_SIZE : _STREAM_MAX_BUF_SIZE
	cap := max_cap
	if hint >= 0 {
		cap = min(cap, hint)
	}
	if c.req.budget.max >= 0 {
		cap = min(cap, c.req.budget.max)
	}
	return i32(clamp(cap, _MULTIPLIER, max_cap))
}

// Moves the unconsumed bytes (from `s.read_head + offset`) into a new buffer of `size` on `allocator`,
// releasing the old buffer if reusable.
@(private="file")
_scanner_replace_buf :: proc(s: ^Scanner, allocator: ^Arena, size: int, offset := 0) -> bool {
	buf_left := s.buf[s.read_head+offset:s.write_head]
	new_buf, err := arena_alloc(allocator, size, 1, should_zero = false)
	if err != nil {
		_invalid_request(s.c, .Internal_Server_Error)
		return false
	}

	write_head := copy(new_buf, buf_left)
	assert(write_head == len(buf_left))
	if s.buf_reusable {
		_arena_release_exclusive_block(s.allocator, s.buf)
	}

	s.allocator    = allocator
	s.buf          = new_buf
	s.read_head    = 0
	s.write_head   = write_head
	s.buf_reusable = s.scan.reuse
	return true
}

// Rebuilds `a` around any unread bytes remaining in `s.buf`, freeing all previous blocks in `a`.
// Returns `kept = false` with no error when nothing unread remains (leaving the caller to free `a` itself).
@(private="file")
_scanner_reset_arena :: proc(s: ^Scanner, a: ^Arena, c: ^Connection) -> (kept: bool, err: runtime.Allocator_Error) {
	to_copy := s.buf[s.read_head:s.write_head]
	if len(to_copy) == 0 {
		s.buf = {}
		s.read_head, s.write_head = 0, 0
		s.buf_reusable = false
		return false, nil
	}

	to_alloc  := _arena_fit_size(len(to_copy))
	backing   := _arena_backing(a, c)
	new_arena := _arena_block_acquire(backing, to_alloc, align = 1) or_return
	new_buf: []byte
	new_buf, err = mem.arena_alloc_bytes_non_zeroed(new_arena, to_alloc, 1)
	if err != nil {
		_arena_block_release(backing, new_arena)
		return false, err
	}
	new_arena.last = raw_data(new_buf)
	s.buf          = new_buf
	s.read_head    = 0
	s.write_head   = copy(new_buf, to_copy)
	s.buf_reusable = false

	arena_free_all(a)
	a.backing = backing
	a.tail    = new_arena
	return true, nil
}

_scanner_reset :: proc(s: ^Scanner, c: ^Connection, reuse_block := false) -> (err: runtime.Allocator_Error) {
	is_pumping := s.is_pumping
	kept := _scanner_reset_arena(s, &c.transaction_arena, c) or_return
	if !kept {
		if reuse_block &&
		   c.transaction_arena.tail != nil &&
		   c.transaction_arena.tail.prev == nil &&
		   len(c.transaction_arena.tail.data) == ARENA_SIZE {
			_arena_block_reset(c.transaction_arena.tail)
		} else {
			_transaction_allocator_destroy(c)
		}
		s^ = {
			c          = c,
			is_pumping = is_pumping,
		}
		return nil
	}

	s^ = {
		c          = c,
		buf        = s.buf,
		read_head  = s.read_head,
		write_head = s.write_head,
		allocator  = &c.transaction_arena,
		is_pumping = is_pumping,
	}
	return nil
}

@(private="file")
_scanner_pin_buf_block :: proc(s: ^Scanner, a: ^Arena) -> bool {
	if len(s.buf) == 0 {
		return false
	}

	buf_ptr := uintptr(raw_data(s.buf))
	buf_block: ^_Arena_Block
	for block := a.tail; block != nil; block = block.prev {
		block_start := uintptr(raw_data(block.data))
		block_end   := block_start + uintptr(len(block.data))
		if buf_ptr >= block_start && buf_ptr < block_end {
			assert(buf_ptr + uintptr(len(s.buf)) <= block_end)
			buf_block = block
			break
		}
	}

	if buf_block == nil {
		return false
	}

	backing := _arena_backing(a)
	block := a.tail
	a.tail = nil
	for block != nil {
		prev := block.prev
		if block != buf_block {
			_arena_block_release(backing, block)
		}
		block = prev
	}

	buf_block.prev   = nil
	buf_block.offset = int(buf_ptr - uintptr(raw_data(buf_block.data))) + len(s.buf)
	buf_block.last   = raw_data(s.buf)
	a.tail = buf_block
	return true
}

@(private)
_scanner_free_all :: proc(s: ^Scanner, a: ^Arena) -> (handled: bool) {
	if a != s.allocator {
		return false
	}

	// Never free, poison, or relocate s.buf while an nbio.recv holds a pointer into it.
	// Reclaim all other blocks in `a` and rewind the pinned block's offset to the end of s.buf.
	if s.c.curr_recv != nil {
		return _scanner_pin_buf_block(s, a)
	}

	kept, err := _scanner_reset_arena(s, a, a.c)
	if err != nil {
		return _scanner_pin_buf_block(s, a)
	}
	return kept
}

@(private="file")
_scan_bytes :: proc(s: ^Scanner, n: int, allocator: ^Arena, cb: Scan_Cb) {
	s.scan = {
		split     = split_n(n),
		allocator = allocator,
		callback  = cb,
	}
	_scanner_pump(s)
}

/* Scans exactly `n` bytes backed by `transaction_arena` (valid for the request lifetime) and invokes `cb`. */
scan_bytes :: proc(s: ^Scanner, n: int, cb: Scan_Cb) {
	_scan_bytes(s, n, &s.c.transaction_arena, cb)
}

/* Scans exactly `n` bytes backed by `temp_arena` (reclaimed on `free_all(context.temp_allocator)` or response end) and invokes `cb`. */
scan_temp_bytes :: proc(s: ^Scanner, n: int, cb: Scan_Cb) {
	_scan_bytes(s, n, &s.c.temp_arena, cb)
}

@(private="file")
_scan_at_most :: proc(s: ^Scanner, n: int, allocator: ^Arena, cb: Scan_Cb) {
	s.scan = {
		split     = split_at_most(n),
		allocator = allocator,
		callback  = cb,
	}
	_scanner_pump(s)
}

/* Scans between `1` and `n` available bytes backed by `transaction_arena` and invokes `cb`. */
scan_at_most :: proc(s: ^Scanner, n: int, cb: Scan_Cb) {
	_scan_at_most(s, n, &s.c.transaction_arena, cb)
}

/* Scans between `1` and `n` available bytes backed by `temp_arena` and invokes `cb`. */
scan_temp_at_most :: proc(s: ^Scanner, n: int, cb: Scan_Cb) {
	_scan_at_most(s, n, &s.c.temp_arena, cb)
}

@(private="file")
_scan_line :: proc(s: ^Scanner, allocator: ^Arena, cb: Scan_Cb) {
	s.scan = {
		split     = split_line(),
		allocator = allocator,
		callback  = cb,
	}
	_scanner_pump(s)
}

/* Scans a `\r\n`-terminated line (excluding the trailing `\r\n`) backed by `transaction_arena` and invokes `cb`. */
scan_line :: proc(s: ^Scanner, cb: Scan_Cb) {
	_scan_line(s, &s.c.transaction_arena, cb)
}

/* Scans a `\r\n`-terminated line (excluding the trailing `\r\n`) backed by `temp_arena` and invokes `cb`. */
scan_temp_line :: proc(s: ^Scanner, cb: Scan_Cb) {
	_scan_line(s, &s.c.temp_arena, cb)
}

@(require_results)
split_n :: proc(n: int) -> Scan_Splitter {
	return {
		procedure = proc(needed: rawptr, data: []byte) -> (offset, n, advance: int, ok: bool) {
			needed := int(uintptr(needed))
			if len(data) < needed {
				return
			}

			return 0, needed, needed, true
		},
		user_data = rawptr(uintptr(n)),
	}
}

@(require_results)
split_at_most :: proc(n: int) -> Scan_Splitter {
	return {
		procedure = proc(at_most: rawptr, data: []byte) -> (offset, n, advance: int, ok: bool) {
			at_most := int(uintptr(at_most))
			take    := min(len(data), at_most)
			return 0, take, take, take > 0
		},
		user_data = rawptr(uintptr(n)),
	}
}

@(private)
_find_crlf :: proc(data: []byte) -> int {
	start := 0
	for {
		index := bytes.index_byte(data[start:], '\r')
		if index < 0 {
			return -1
		}
		index += start

		if len(data) > index+1 && data[index+1] == '\n' {
			return index
		}

		start = index+1
	}
}

@(require_results)
split_line :: proc() -> Scan_Splitter {
	return {
		procedure = proc(_: rawptr, data: []byte) -> (offset, n, advance: int, ok: bool) {
			index := _find_crlf(data)
			if index < 0 {
				return
			}
			return 0, index, index+2, true
		},
	}
}

_scanner_pump_buffered :: proc(s: ^Scanner) -> (needs_recv: bool) {
	if s.is_pumping { return false }

	c := s.c
	context.temp_allocator = temp_allocator(c)
	s.is_pumping = true
	destroy_flag: _Destroy_Flag
	_destroy_flag_push(c, (^_Destroy_Flag)(rawptr(&destroy_flag)))
	defer if !_destroy_flag_pop(c, &destroy_flag) {
		s.is_pumping = false
	}

	for !destroy_flag.destroyed && s.scan.callback != nil {
		offset, n, advance, ok := s.scan.split.procedure(s.scan.split.user_data, s.buf[s.read_head:s.write_head])
		if !ok {
			return true
		}

		assert(offset >= 0 && n >= 0 && advance >= offset + n && advance <= s.write_head - s.read_head)

		data: []byte
		if s.scan.allocator != s.allocator {
			to_copy_len := s.write_head - (s.read_head + offset)
			if !_scanner_replace_buf(s, s.scan.allocator, _arena_fit_size(to_copy_len), offset) {
				return false
			}
			data        = s.buf[:n]
			s.read_head = advance - offset
		} else {
			// Data handed to a non-reusing callback may be retained, so the buffer must not be overwritten anymore.
			if !s.scan.reuse {
				s.buf_reusable = false
			}
			data = s.buf[s.read_head+offset:][:n]
			s.read_head += advance
		}

		cb := s.scan.callback
		s.scan = {}
		cb(s.c, data)
		if destroy_flag.destroyed { return false }
	}
	return false
}

// Size for a fresh buffer: body scans start at `<= _BODY_BUF_SIZE` rather than trusting large declared sizes up front.
@(private="file")
_scanner_initial_buf_size :: proc(s: ^Scanner) -> int {
	cap := int(s.scan.buf_cap)
	return _scanner_buf_size(s.write_head - s.read_head + _MULTIPLIER, min(cap, _BODY_BUF_SIZE), cap)
}

_scanner_prepare_recv_buf :: proc(s: ^Scanner) -> bool {
	if s.scan.allocator != s.allocator {
		return _scanner_replace_buf(s, s.scan.allocator, _scanner_initial_buf_size(s))
	}

	// A reusing scan must not overwrite a buffer that may still be referenced (e.g. by header values).
	if s.scan.reuse && !s.buf_reusable {
		return _scanner_replace_buf(s, s.allocator, _scanner_initial_buf_size(s))
	}

	// Check before compacting whether the last recv filled the buffer to the end.
	filled := s.write_head == len(s.buf)
	if s.buf_reusable && s.read_head > 0 {
		s.write_head = copy(s.buf, s.buf[s.read_head:s.write_head])
		s.read_head  = 0
	}
	if !s.scan.reuse {
		s.buf_reusable = false
	}

	needs_space := len(s.buf) - s.write_head < _MULTIPLIER
	if !needs_space && !(s.buf_reusable && filled) {
		return true
	}

	// Body scans grow geometrically (chaining new blocks when retaining), other scans size for the pending token.
	buf_left := s.write_head - s.read_head
	cap      := int(s.scan.buf_cap)
	want     := _arena_grow_size(cap > 0 ? len(s.buf) : buf_left)
	new_size := _scanner_buf_size(buf_left + _MULTIPLIER, max(want, min(cap, _BODY_BUF_SIZE)), cap)
	if !needs_space && new_size <= len(s.buf) {
		return true
	}

	resize_to := _arena_fit_size(s.read_head + new_size)
	if resized, err := _arena_block_resize_in_place(s.allocator != nil ? s.allocator.tail : nil, s.buf, resize_to, 1, false); err == nil {
		s.buf = resized
		return true
	}
	return _scanner_replace_buf(s, s.allocator, new_size)
}

@(private="file")
_is_scanning_headers :: proc(c: ^Connection) -> bool {
	return (c.res._state == .None && c.req.line.version != {}) || c.scanner.scan.callback == _body_chunked_on_trailer
}

@(private="file")
_scanner_on_timeout :: proc(c: ^Connection) {
	// Close idle connections silently without a 408 so clients reusing a pooled keep-alive socket
	// observe EOF and retry rather than receiving a spurious 408 for a new request (RFC 9112 §9.8).
	if _connection_is_idle(c) {
		_connection_abort(c)
	} else {
		_invalid_request(c, .Request_Timeout)
	}
}

_scanner_pump :: proc(s: ^Scanner) {
	if !_scanner_pump_buffered(s) {
		return
	}

	// A valid `_MAX_CHUNK_SIZE_LINE`-byte line plus a trailing `'\r'` (awaiting `'\n'`) is `_MAX_CHUNK_SIZE_LINE + 1` bytes.
	if s.scan.callback == _body_chunked_on_size && s.write_head - s.read_head > _MAX_CHUNK_SIZE_LINE + 1 {
		_invalid_request(s.c, .Bad_Request)
		return
	}

	max := s.c.req.budget.max
	if max == 0 {
		if _is_scanning_request_line(s.c) {
			_invalid_request(s.c, .URI_Too_Long)
		} else if _is_scanning_headers(s.c) {
			_invalid_request(s.c, .Request_Header_Fields_Too_Large)
		} else {
			_invalid_request(s.c, .Payload_Too_Large)
		}
		return
	}

	timeout := s.c.req.budget.timeout
	if timeout == 0 {
		_scanner_on_timeout(s.c)
		return
	} else if timeout < 0 {
		timeout = nbio.NO_TIMEOUT
	}

	if !_scanner_prepare_recv_buf(s) {
		return
	}

	dst := s.buf[s.write_head:]
	if max > 0 {
		dst = dst[:min(len(dst), max)]
	}

	s.last_recv_start = _now()
	s.c.curr_recv = nbio.recv_poly(
		s.c.socket,
		{dst},
		s,
		scanner_on_recv,
		timeout=timeout,
	)
	return

	scanner_on_recv :: proc(op: ^nbio.Operation, s: ^Scanner) {
		context.temp_allocator = temp_allocator(s.c)
		s.c.curr_recv = nil
		if op.canceled {
			_connection_on_recv_canceled(s.c)
			return
		}
		if op.recv.err != nil {
			switch op.recv.err.(nbio.TCP_Recv_Error) {
			case .Timeout:
				_scanner_on_timeout(s.c)
			case .Not_Connected, .Connection_Closed:
				_connection_abort(s.c)
			case .Network_Unreachable, .Insufficient_Resources, .Invalid_Argument, .Would_Block, .Interrupted, .Unknown, .None:
				fallthrough
			case:
				_invalid_request(s.c, .Internal_Server_Error)
			}
			return
		}

		if op.recv.received == 0 {
			_connection_abort(s.c)
			return
		}

		dur := _since(s.last_recv_start)
		budget_update(&s.c.req.budget, op.recv.received, dur)

		s.write_head += op.recv.received

		_scanner_pump(s)
	}
}

/*
Callback invoked with request body chunks from `body`.

Both `Content-Length` and `Transfer-Encoding: chunked` follow the same stream contract:
every data chunk invokes `is_partial = true` with a non-empty `body` slice, and the final EOF
invocation passes `body == nil` and `is_partial = false`. `cb` will not be invoked if the client
disconnects, times out, exceeds limits, or sends a malformed body (register cleanup with
`response_defer`).

With `retain = false` (default), `body` is a slice into the connection's reusable streaming buffer
(starting at `<= 16 KiB` and ramping up to `<= 256 KiB` when recvs fill it). Unless paused via
`body_pause`, returning from this callback lets the scanner compact or overwrite that live buffer
in place — a silent data corruption bug that ASAN cannot detect because the allocation is reused
rather than freed.

For async consumers (`send`, `send_chunk`, `nbio.write`, etc.) with `retain = false`, either:
1. Copy/clone `body` before returning, or
2. Call `body_pause(ctx)` inside this callback before issuing the async operation, keeping `body`
   valid zero-copy until the async completion calls `body_resume(ctx)` (which then continues
   scanning or delivers the final `(nil, is_partial = false)` callback).

When `body` is called with `retain = true`, chunks live on `transaction_arena` for the duration of
the request.
*/
Body_Cb :: proc(ctx: ^Ctx, body: []byte, is_partial: bool)

_Body_Request :: struct {
	cb:         Body_Cb,
	curr_size:  int,
	total_size: int,
	retain:     bool,
	paused:     bool,
	trailers:   Headers,
}

// Scans the next part of the request body into `transaction_arena`, honouring `body(..., retain)`.
// `hint` is the number of body bytes known to remain (-1 if unknown) to avoid oversized buffers.
@(private="file")
_scan_body :: proc(c: ^Connection, split: Scan_Splitter, cb: Scan_Cb, hint := -1) {
	body_req := context_get(&c.ctx, _Body_Request)
	c.scanner.scan = {
		split     = split,
		allocator = &c.transaction_arena,
		callback  = cb,
		buf_cap   = _body_buf_cap(c, body_req.retain, hint),
		reuse     = !body_req.retain,
	}
	_scanner_pump(&c.scanner)
}

@(private="file")
_request_is_chunked :: proc(req: ^Request) -> bool {
	enc_header, ok := headers_get(req.headers, .Transfer_Encoding)
	return ok && _headers_eq(enc_header, "chunked")
}

/*
Streams the request body to `cb`.

Each data chunk passes `is_partial = true` with `len(body) > 0`; once all body bytes (and any
chunked trailers) are consumed, a final EOF invocation passes `nil, is_partial = false`. `cb` will
not be invoked if the client disconnects, times out, exceeds `body_limits`, or sends a malformed body;
use `response_defer` for cleanup.

With `retain = false` (default), chunks are scanned into a single O(1) reusable buffer on
`transaction_arena` (starting at `<= 16 KiB` and adaptively scaling up to `256 KiB` when recvs fill
it). Returning from `cb` without calling `body_pause` allows subsequent reads to compact or
overwrite that live buffer in place (undetectable by ASAN), so async consumers (`send`,
`send_chunk`, `nbio.write`, etc.) must either copy `body` before returning or call `body_pause(ctx)`
until their async work completes and calls `body_resume(ctx)`.

With `retain = true`, chunks are scanned zero-copy into chained buffers on `transaction_arena`
(starting at `<= 16 KiB` and progressively scaling up to `32 MiB` as blocks fill) and remain
valid for the lifetime of the request transaction.
*/
body :: proc(ctx: ^Ctx, cb: Body_Cb, retain := false, loc := #caller_location) {
	assert(context_get(ctx, _Body_Request) == nil, "body already consumed", loc)
	c := _connection_of_context(ctx)
	if _, err := context_add(ctx, _Body_Request{
		cb       = cb,
		retain   = retain,
		trailers = {allocator = transaction_allocator(ctx)},
	}); err != nil {
		_invalid_request(c, .Internal_Server_Error)
		return
	}

	if ctx.req.has_consumed_body {
		_body_cb(c, nil, is_partial=false)
		return
	}

	if _request_is_chunked(&ctx.req) {
		_body_chunked(c)
	} else {
		_body_length(c)
	}
}

/*
Pauses streaming body reads for `ctx` until `body_resume` is called.

Call from within a `Body_Cb` (before dispatching any async operation that will call `body_resume`)
to apply backpressure while an async consumer drains the current `body` chunk (e.g. `nbio.write`
to disk or `send_chunk` to the socket). While paused, the scanner stops issuing `nbio.recv` and
does not compact, overwrite, or reallocate its buffer, so `body` remains valid zero-copy (even
with `retain = false`) until `body_resume` is called. When resuming after the final data chunk,
`body_resume` invokes the final `(nil, is_partial = false)` EOF callback.

No-op if `body` has not been called or the body has already been consumed (`is_partial == false`).
*/
body_pause :: proc(ctx: ^Ctx) {
	if ctx.req.has_consumed_body {
		return
	}
	body_req := context_get(ctx, _Body_Request)
	if body_req == nil {
		return
	}
	body_req.paused = true
}

/*
Resumes streaming body reads previously paused with `body_pause`.

Calling `body_resume` hands the current `body` slice back to the scanner: with `retain = false`,
its bytes may be compacted or overwritten immediately, so any async consumer holding `body` must
have finished reading it first.

Safe to call redundantly, synchronously inside `Body_Cb` (cancelling an earlier `body_pause`
without recursion), after the body has finished, or after the response has ended/errored.
*/
body_resume :: proc(ctx: ^Ctx) {
	if ctx.req.has_consumed_body {
		return
	}
	body_req := context_get(ctx, _Body_Request)
	if body_req == nil || !body_req.paused {
		return
	}
	body_req.paused = false

	c := _connection_of_context(ctx)
	// If called synchronously while the scanner pump is active (e.g. inside `Body_Cb`, or from a
	// synchronous `on_sent` on a `HEAD` request), let the active continuation schedule the next
	// scan iteratively upon return.
	if c.scanner.is_pumping {
		return
	}
	if c.res._state == .Sent || c.res._state == .Error || c.scanner.scan.callback != nil || c.curr_recv != nil {
		return
	}

	if _request_is_chunked(&ctx.req) {
		_body_chunked_continue(c)
	} else {
		_body_length_continue(c)
	}
}

/*
Returns the read-only chunked trailer headers received after a chunked request body completes
(`is_partial == false` in `Body_Cb`, or in handlers after `body_parser`).

Returns an empty read-only `Headers` table if the body has not finished or no trailers were sent.
Trailers are kept separate from `ctx.req.headers` so clients cannot spoof request headers.
*/
@(require_results)
body_trailers :: proc(ctx: ^Ctx) -> Headers {
	if ctx.req.has_consumed_body {
		if body_req := context_get(ctx, _Body_Request); body_req != nil {
			return body_req.trailers
		}
	}
	empty: Headers
	_headers_set_readonly(&empty)
	return empty
}

/*
Looks up a chunked request trailer header by name (case-insensitively) after the body has been
consumed. Returns `("", false)` if absent or before the body completes.
*/
get_trailer :: proc {
	get_trailer_string,
	get_trailer_common,
}

@(require_results)
get_trailer_string :: proc(ctx: ^Ctx, key: string) -> (string, bool) #optional_ok {
	return headers_get(body_trailers(ctx), key)
}

@(require_results)
get_trailer_common :: proc(ctx: ^Ctx, key: Common_Header) -> (string, bool) #optional_ok {
	return headers_get(body_trailers(ctx), key)
}

@(private="file")
_body_cb :: proc(c: ^Connection, body: []byte, is_partial: bool) -> (destroyed: bool) {
	body_req := context_get(&c.ctx, _Body_Request)
	assert(body_req != nil)

	if !is_partial {
		c.req.has_consumed_body = true
		_headers_set_readonly(&body_req.trailers)
		body_req.cb(&c.ctx, body, false)
		return false
	}

	destroy_flag: _Destroy_Flag
	_destroy_flag_push(c, &destroy_flag)
	body_req.cb(&c.ctx, body, true)
	return _destroy_flag_pop(c, &destroy_flag)
}

/*
"Decodes" a chunked transfer encoded request body.

RFC 7230 4.1.3 pseudo-code:

length := 0
read chunk-size, chunk-ext (if any), and CRLF
while (chunk-size > 0) {
   read chunk-data and CRLF
   append chunk-data to decoded-body
   length := length + chunk-size
   read chunk-size, chunk-ext (if any), and CRLF
}
read trailer field
while (trailer field is not empty) {
   if (trailer field is allowed to be sent in a trailer) {
   	append trailer field to existing header fields
   }
   read trailer-field
}
Content-Length := length
Remove "chunked" from Transfer-Encoding
Remove Trailer from existing header fields
*/
@(private="file")
_body_chunked :: proc(c: ^Connection) {
	if !_maybe_send_continue(c) {
		return
	}
	_scan_body(c, split_line(), _body_chunked_on_size)
}

@(private="file")
_body_chunked_continue :: proc(c: ^Connection) {
	body_req := context_get(&c.ctx, _Body_Request)
	if body_req.curr_size > 0 {
		_scan_body(c, split_at_most(body_req.curr_size), _body_chunked_on_body)
		return
	}
	_scan_body(c, split_n(2), _body_chunked_on_crlf)
}

@(private="file")
_body_chunked_on_size :: proc(c: ^Connection, data: []byte) {
	if len(data) > _MAX_CHUNK_SIZE_LINE || !_valid_field_bytes(data) {
		_invalid_request(c, .Bad_Request)
		return
	}

	size_line := string(data)

	// If there is a semicolon, discard everything after it (chunk extensions)
	// and trim optional BWS (SP / HTAB) before ';'.
	if semi := strings.index_byte(size_line, ';'); semi > -1 {
		size_line = strings.trim_right(size_line[:semi], " \t")
	}

	size, ok := parse_hex_int(size_line)
	if !ok {
		_invalid_request(c, .Bad_Request)
		return
	}

	body_req := context_get(&c.ctx, _Body_Request)
	buffered := c.scanner.write_head - c.scanner.read_head
	if (c.req.budget.max >= 0 && size - buffered > c.req.budget.max) ||
	   (c.req.budget.limits != nil && c.req.budget.limits.max_size > 0 && size > c.req.budget.limits.max_size - body_req.total_size) {
		_invalid_request(c, .Payload_Too_Large)
		return
	}

	if size == 0 {
		// Trailers reuse request_limits and scan non-reusably so headers can store zero-copy slices.
		budget_reset(&c.req.budget, &_td.s.opts.request_limits)
		if buffered > 0 {
			budget_update(&c.req.budget, buffered, 0)
		}
		scan_line(&c.scanner, _body_chunked_on_trailer)
		return
	}

	body_req.total_size += size
	body_req.curr_size = size
	_scan_body(c, split_at_most(size), _body_chunked_on_body)
}

@(private="file")
_body_chunked_on_body :: proc(c: ^Connection, data: []byte) {
	body_req := context_get(&c.ctx, _Body_Request)
	body_req.curr_size -= len(data)

	if _body_cb(c, data, is_partial=true) {
		return
	}
	if c.res._state == .Sent || c.res._state == .Error || c.scanner.scan.callback != nil || body_req.paused {
		return
	}

	_body_chunked_continue(c)
}

@(private="file")
_body_chunked_on_crlf :: proc(c: ^Connection, data: []byte) {
	if len(data) != 2 || data[0] != '\r' || data[1] != '\n' {
		_invalid_request(c, .Bad_Request)
		return
	}

	_scan_body(c, split_line(), _body_chunked_on_size)
}

@(private="file")
_body_chunked_on_trailer :: proc(c: ^Connection, data: []byte) {
	if len(data) == 0 {
		_body_cb(c, nil, is_partial=false)
		return
	}

	key, val, ok := header_parse(string(data))
	if !ok {
		_invalid_request(c, .Bad_Request)
		return
	}

	// A recipient MUST ignore (or consider as an error) any fields that are forbidden to be sent in a trailer.
	// Store allowed trailers on `_Body_Request` rather than merging into `c.req.headers` (RFC 9110 §6.5.1).
	if header_allowed_trailer(key) {
		body_req := context_get(&c.ctx, _Body_Request)
		if _td.s.opts.max_headers > 0 && headers_len(c.req.headers) + headers_len(body_req.trailers) >= _td.s.opts.max_headers {
			_invalid_request(c, .Request_Header_Fields_Too_Large)
			return
		}
		if alloc_err := headers_add(&body_req.trailers, key, val); alloc_err != nil {
			_invalid_request(c, .Internal_Server_Error)
			return
		}
	}

	scan_line(&c.scanner, _body_chunked_on_trailer)
}

@(private="file")
_body_length :: proc(c: ^Connection) {
	clen, has_clen, ok := get_content_length_header(&c.req)
	if !ok {
		_invalid_request(c, .Bad_Request)
		return
	}

	if !has_clen || clen == 0 {
		_body_cb(c, nil, is_partial=false)
		return
	}

	if c.req.budget.max >= 0 && clen > c.req.budget.max {
		_invalid_request(c, .Payload_Too_Large)
		return
	}

	if !_maybe_send_continue(c) {
		return
	}

	body_req := context_get(&c.ctx, _Body_Request)
	body_req.curr_size = clen
	_scan_body(c, split_at_most(clen), _body_length_on_body, hint = clen)
}

@(private="file")
_body_length_continue :: proc(c: ^Connection) {
	body_req := context_get(&c.ctx, _Body_Request)
	if body_req.curr_size <= 0 {
		_body_cb(c, nil, is_partial=false)
		return
	}
	_scan_body(c, split_at_most(body_req.curr_size), _body_length_on_body, hint = body_req.curr_size)
}

@(private="file")
_body_length_on_body :: proc(c: ^Connection, data: []byte) {
	body_req := context_get(&c.ctx, _Body_Request)
	body_req.curr_size -= len(data)
	if _body_cb(c, data, is_partial=true) {
		return
	}
	if c.res._state == .Sent || c.res._state == .Error || c.scanner.scan.callback != nil || body_req.paused {
		return
	}
	_body_length_continue(c)
}

@(private="file")
_maybe_send_continue :: proc(c: ^Connection) -> bool {
	if c.res._state != .Handling {
		return true
	}
	if c.req.line.version == {1, 0} {
		return true
	}
	if c.scanner.write_head > c.scanner.read_head {
		return true
	}
	if c.req.budget.max == 0 || c.req.budget.timeout == 0 {
		return true
	}
	if expect, ok := headers_get(c.req.headers, .Expect); ok && _headers_eq(expect, "100-continue") {
		CONTINUE_RESPONSE :: "HTTP/1.1 100 Continue\r\n\r\n"
		_do_send(c, {transmute([]byte)string(CONTINUE_RESPONSE)}, nil)
		return c.res._state != .Error
	}
	return true
}

@(private="file", rodata)
FORBIDDEN_TRAILERS := [?]Common_Header{
	// Message framing & connection control:
	.Transfer_Encoding,
	.Content_Length,
	.Connection,
	.Upgrade,
	// Routing:
	.Host,
	// Request modifiers:
	.Expect,
	.Range,
	.If_Match,
	.If_None_Match,
	.If_Modified_Since,
	.If_Unmodified_Since,
	.If_Range,
	// Authentication:
	.WWW_Authenticate,
	.Authorization,
	.Proxy_Authenticate,
	.Proxy_Authorization,
	.Cookie,
	.Set_Cookie,
	// Control data:
	.Age,
	.Cache_Control,
	.Expires,
	.Date,
	.Location,
	.Retry_After,
	.Vary,
	.Warning,
	// How to process:
	.Content_Encoding,
	.Content_Type,
	.Trailer,
	.Content_Range,
}

// Returns if this is a valid trailer header.
//
// RFC 9110 6.5.1 / RFC 7230 4.1.2:
// A sender MUST NOT generate a trailer that contains a field necessary
// for message framing (e.g., Transfer-Encoding, Content-Length, Connection, Upgrade, TE),
// routing (e.g., Host), request modifiers (e.g., Expect, Range, and conditionals),
// authentication, response control data, or determining how to process the payload
// (e.g., Content-Encoding, Content-Type, Content-Range, and Trailer).
@(require_results)
header_allowed_trailer :: proc(key: string) -> bool {
	if _headers_eq(key, "TE") {
		return false
	}
	for forbidden in FORBIDDEN_TRAILERS {
		if _headers_eq(key, common_header_string(forbidden)) {
			return false
		}
	}
	return true
}
