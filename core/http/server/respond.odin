#+vet explicit-allocators
package http_server

import "base:intrinsics"
import "base:runtime"

import "core:container/queue"
import "core:encoding/json"
import "core:log"
import "core:mem"
import "core:nbio"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

/*
Sets the response `Content-Length` header value directly without allocating in `res.headers`.

Must be called before sending starts and cannot be combined with `send_chunk`. Calls with
`length < 0` clear any previously set `Content-Length` back to unset (responses finalized via
`respond` without a body automatically send `Content-Length: 0` when allowed; streaming `send` /
`send_file` without framing close-delimit the response).
*/
set_content_length_header :: proc(ctx: ^Ctx, length: int, loc := #caller_location) {
	_headers_assert_writable(ctx.res.headers, loc)
	headers_delete(&ctx.res.headers, .Content_Length, loc)
	assert(length < max(int), "Content-Length overflow", loc)
	ctx.res._content_length = length >= 0 ? length + 1 : 0
}

/*
Returns the outgoing response `Content-Type` from `res.headers` or the fast-path field set by
`respond_plain`, `respond_html`, `respond_json`, or file-serving procedures.
*/
@(require_results)
response_content_type :: proc(ctx: ^Ctx) -> (string, bool) {
	if ct, ok := headers_get(ctx.res.headers, .Content_Type); ok {
		return ct, true
	}
	if ctx.res._content_type != 0 {
		return mime_to_content_type(Mime_Type(ctx.res._content_type - 1)), true
	}
	return "", false
}

/*
Returns the outgoing response `Content-Length` from `res.headers` or the fast-path field set by
`set_content_length_header` / `respond_*`.
*/
@(require_results)
response_content_length :: proc(ctx: ^Ctx) -> (int, bool) {
	if cl, ok := headers_get(ctx.res.headers, .Content_Length); ok {
		val, valid := parse_int(cl)
		return val, valid
	}
	if ctx.res._content_length > 0 {
		return ctx.res._content_length - 1, true
	}
	return 0, false
}

/*
Parses the request's `Content-Length` header as a non-negative base-10 integer.

Returns `(0, has = false, ok = true)` when the header is absent, or `(clen, has = true, ok)`
when present (`ok == false` indicates an invalid or overflowing value).
*/
@(require_results)
get_content_length_header :: proc(req: ^Request) -> (clen: int, has, ok: bool) {
	clen_str, has_clen := headers_get(req.headers, .Content_Length)
	if !has_clen {
		ok = true
		return
	}
	has = true

	clen, ok = parse_int(clen_str)
	return
}

// Sets the `Content-Range` response header for `size` total bytes.
//
// Pass `range = nil` to format `bytes */<size>` (used for `416 Range Not Satisfiable`), or
// `range = {start, end}` (inclusive byte offsets) for `bytes <start>-<end>/<size>`.
set_content_range_header :: proc(ctx: ^Ctx, range: Maybe([2]int), size: int, loc := #caller_location) -> (err: mem.Allocator_Error) {
	buf: [72]byte
	b := strings.builder_from_bytes(buf[:])

	strings.write_string(&b, "bytes ")
	if r, has_range := range.?; has_range {
		strings.write_int(&b, r.x)
		strings.write_string(&b, "-")
		strings.write_int(&b, r.y)
	} else {
		strings.write_string(&b, "*")
	}
	strings.write_string(&b, "/")
	strings.write_int(&b, size)

	val := strings.clone(strings.to_string(b), transaction_allocator(ctx), loc) or_return
	return set_header(ctx, .Content_Range, val, loc)
}

/*
Parsed HTTP `bytes=...` range specification.

When `start == nil` and `end` is present, `end` is negative (`-suffix_length`) representing a
suffix-byte-range request (`bytes=-N`). Otherwise both `start` and `end` (when set) are
non-negative inclusive byte offsets.
*/
Range :: struct {
	start: Maybe(int),
	end:   Maybe(int),
}

/*
Parses the request's `Range` header (`bytes=...`).

Returns `ok = false` if absent, malformed, not using the `"bytes="` unit, or containing multiple
comma-separated ranges (`multipart/byteranges` is not supported).
*/
@(require_results)
get_range_header :: proc(req: ^Request) -> (range: Range, ok: bool) {
	str := headers_get(req.headers, .Range) or_return

	PREFIX :: "bytes="
	if len(str) < len(PREFIX) || !_headers_eq(str[:len(PREFIX)], PREFIX) {
		return
	}
	str = str[len(PREFIX):]

	// RFC 9110 §14.2: Ignore multi-range requests (no multipart/byteranges support).
	if strings.index_byte(str, ',') >= 0 {
		return
	}

	start, dash, end := strings.partition(str, "-")
	if len(dash) == 0 {
		return
	}

	if len(end) != 0 {
		range.end = parse_int(end) or_return
	}

	if len(start) == 0 {
		if end, has_end := range.end.?; has_end {
			range.end = -end
			ok = true
		}
		return
	}

	start_val := parse_int(start) or_return
	if end_val, has_end := range.end.?; has_end && start_val > end_val {
		return
	}
	range.start = start_val
	ok = true
	return
}

/*
Resolves a parsed `Range` against a resource of `size` bytes into `(offset, nbytes)`.

Clamps `end` to `size - 1` and caps suffix lengths exceeding `size`. Returns `ok = false` when
`size <= 0`, `start >= size`, `start > end`, or a suffix length is `0`.
*/
@(require_results)
apply_range_to_size :: proc(range: Range, size: int) -> (offset, nbytes: int, ok: bool) {
	if size <= 0 {
		return
	}

	nbytes = size

	start, has_start := range.start.?
	if has_start {
		assert(start >= 0)
		if start >= nbytes {
			return
		}
		offset  = start
		nbytes -= start
	}

	if end, has_end := range.end.?; has_end {
		if has_start {
			assert(end >= 0)
			if start > end {
				return
			}
			end = min(end, size-1)
			nbytes = end - start + 1
		} else {
			suffix_length := -end
			assert(suffix_length >= 0)
			if suffix_length == 0 {
				return
			}
			if suffix_length < size {
				offset = size - suffix_length
				nbytes = suffix_length
			}
		}
	}

	ok = true
	return
}

/* Returns `true` if the request expects a response body (`false` for `HEAD`). */
@(require_results)
wants_body :: proc(ctx: ^Ctx) -> bool {
	return ctx.req.line.method != .Head
}

/*
Sets response header `key` to `value`, overwriting any existing entry for `key`.

Keeps zero-copy references to `key` and `value` until the response heading is written, so both
must outlive the heading write (use literals, globals, `transaction_allocator`, or `temp_allocator`).
Panics if called after sending has started.
*/
set_header :: proc {
	set_header_string,
	set_header_common,
}

set_header_string :: proc(ctx: ^Ctx, key, value: string, loc := #caller_location) -> mem.Allocator_Error {
	return headers_set(&ctx.res.headers, key, value, loc)
}

set_header_common :: proc(ctx: ^Ctx, key: Common_Header, value: string, loc := #caller_location) -> mem.Allocator_Error {
	return headers_set(&ctx.res.headers, key, value, loc)
}

/* Looks up the first request header matching `key` (case-insensitively). The returned slice is transaction-scoped. */
get_header :: proc {
	get_header_string,
	get_header_common,
}

@(require_results)
get_header_string :: proc(ctx: ^Ctx, key: string) -> (string, bool) #optional_ok {
	return headers_get(ctx.req.headers, key)
}

@(require_results)
get_header_common :: proc(ctx: ^Ctx, key: Common_Header) -> (string, bool) #optional_ok {
	return headers_get(ctx.req.headers, key)
}

Cookie_Error :: enum {
	None,
	Invalid_Name,
	Invalid_Value,
	Invalid_Domain,
	Invalid_Path,
}

Set_Cookie_Error :: union #shared_nil {
	mem.Allocator_Error,
	Cookie_Error,
}

@(private="file")
_valid_cookie_field :: proc(s: string) -> bool {
	for b in transmute([]byte)s {
		if b < 0x20 || b == 0x7f || b == ';' {
			return false
		}
	}
	return true
}

/*
Appends a `Set-Cookie` response header formatted from `c` onto `transaction_allocator(ctx)`.

Validates `c.name` as an HTTP token and rejects `;` or control characters in `name`, `value`,
`domain`, and `path`. Safe to call multiple times to emit multiple cookies. `c.expires_gmt`
(when non-zero) is written in GMT. Must be called before sending starts.
*/
@(require_results)
set_cookie :: proc(ctx: ^Ctx, c: Cookie, loc := #caller_location) -> Set_Cookie_Error {
	if !headers_valid_key(c.name) {
		return Cookie_Error.Invalid_Name
	}
	if !_valid_cookie_field(c.value) {
		return Cookie_Error.Invalid_Value
	}
	if c.domain != "" && !_valid_cookie_field(c.domain) {
		return Cookie_Error.Invalid_Domain
	}
	if c.path != "" && !_valid_cookie_field(c.path) {
		return Cookie_Error.Invalid_Path
	}

	b := strings.builder_make(0, 64, transaction_allocator(ctx)) or_return
	strings.write_string(&b, c.name)
	strings.write_byte(&b, '=')
	strings.write_string(&b, c.value)

	if c.domain != "" {
		strings.write_string(&b, "; Domain=")
		strings.write_string(&b, c.domain)
	}

	if c.expires_gmt != {} {
		strings.write_string(&b, "; Expires=")
		date_buf: [DATE_LENGTH]byte
		date_write(date_buf[:], c.expires_gmt)
		strings.write_bytes(&b, date_buf[:])
	}

	if a, ok := c.max_age_secs.(int); ok {
		strings.write_string(&b, "; Max-Age=")
		strings.write_int(&b, a)
	}

	if c.path != "" {
		strings.write_string(&b, "; Path=")
		strings.write_string(&b, c.path)
	}

	switch c.same_site {
	case .None:        strings.write_string(&b, "; SameSite=None")
	case .Lax:         strings.write_string(&b, "; SameSite=Lax")
	case .Strict:      strings.write_string(&b, "; SameSite=Strict")
	case .Unspecified:
	}

	if c.secure {
		strings.write_string(&b, "; Secure")
	}

	if c.partitioned {
		strings.write_string(&b, "; Partitioned")
	}

	if c.http_only {
		strings.write_string(&b, "; HttpOnly")
	}

	return headers_add(&ctx.res.headers, .Set_Cookie, strings.to_string(b), loc)
}

@(private="file")
_is_strong_etag :: proc(etag: string) -> bool {
	return len(etag) >= 2 && etag[0] == '"' && etag[len(etag)-1] == '"'
}

@(private="file")
_etag_opaque :: proc(etag: string) -> (opaque: string, ok: bool) {
	s := etag
	if strings.has_prefix(s, "W/") {
		s = s[2:]
	}
	if len(s) < 2 || s[0] != '"' || s[len(s)-1] != '"' {
		return
	}
	if strings.index_byte(s[1:len(s)-1], '"') >= 0 {
		return
	}
	return s, true
}

@(private="file")
_if_none_match_matches :: proc(req: ^Request, res: ^Response) -> (has_header, matched: bool) {
	res_opaque, has_res_etag := _etag_opaque(headers_get(res.headers, .ETag) or_else "")

	iter := headers_get_all_iterator(&req.headers, .If_None_Match)
	for raw in headers_get_all_iter(&iter) {
		has_header = true
		s := strings.trim(raw, " \t")
		if s == "*" {
			return true, true
		}
		if !has_res_etag {
			continue
		}

		for {
			s = strings.trim_left(s, " \t,")
			if len(s) == 0 {
				break
			}

			s = strings.trim_prefix(s, "W/")
			if len(s) < 2 || s[0] != '"' {
				_, _, s = strings.partition(s, ",")
				continue
			}

			close_rel := strings.index_byte(s[1:], '"')
			if close_rel < 0 {
				break
			}
			cand_opaque := s[:close_rel+2]
			s = strings.trim_left(s[close_rel+2:], " \t")
			if len(s) > 0 && s[0] != ',' {
				_, _, s = strings.partition(s, ",")
				continue
			}

			if cand_opaque == res_opaque {
				return true, true
			}
			s = strings.trim_prefix(s, ",")
		}
	}
	return has_header, false
}

@(private="file")
_response_last_modified :: proc(res: ^Response, last_modified: Maybe(time.Time)) -> (lm_time: time.Time, ok: bool) {
	if lm_hdr, has_lm := headers_get(res.headers, .Last_Modified); has_lm {
		return date_parse(lm_hdr)
	}
	lm_time = last_modified.? or_return
	return lm_time, lm_time != {}
}

@(private="file")
_is_not_modified :: proc(ctx: ^Ctx, last_modified: Maybe(time.Time)) -> bool {
	if ctx.res.status != .OK {
		return false
	}
	if ctx.req.line.method != .Get && ctx.req.line.method != .Head {
		return false
	}

	// RFC 9110 §13.1.3: Ignore If-Modified-Since whenever If-None-Match is present.
	if has_inm, inm_matched := _if_none_match_matches(&ctx.req, &ctx.res); has_inm {
		return inm_matched
	}

	ims_str  := headers_get(ctx.req.headers, .If_Modified_Since) or_return
	ims_time := date_parse(ims_str) or_return
	lm_time  := _response_last_modified(&ctx.res, last_modified) or_return
	return time.to_unix_seconds(lm_time) <= time.to_unix_seconds(ims_time)
}

@(private="file")
_check_not_modified :: proc(ctx: ^Ctx, last_modified: Maybe(time.Time) = nil) -> bool {
	if !_is_not_modified(ctx, last_modified) {
		return false
	}
	ctx.res.status = .Not_Modified
	respond(ctx)
	return true
}

@(private="file")
_if_range_matches :: proc(res: ^Response, condition: string, last_modified: Maybe(time.Time)) -> bool {
	if len(condition) == 0 {
		return false
	}

	if condition[0] == '"' || strings.has_prefix(condition, "W/") || strings.has_prefix(condition, "w/") {
		if !_is_strong_etag(condition) {
			return false
		}

		// User can set etag header in their handler and we will check it.
		etag := headers_get(res.headers, .ETag) or_return
		return _is_strong_etag(etag) && condition == etag
	}

	condition_time := date_parse(condition) or_return
	lm_time := _response_last_modified(res, last_modified) or_return
	return time.to_unix_seconds(condition_time) == time.to_unix_seconds(lm_time)
}

@(private="file")
_apply_request_range :: proc(ctx: ^Ctx, size: int, last_modified: Maybe(time.Time) = nil) -> (offset, nbytes: int, responded: bool) {
	nbytes = size

	if ctx.res.status != .OK {
		return
	}

	if accept_ranges, has_ar := headers_get(ctx.res.headers, .Accept_Ranges); has_ar {
		// User can set this to none in their handler to disable our ranges functionality.
		if _headers_eq(accept_ranges, "none") {
			return
		}
	} else if set_header(ctx, .Accept_Ranges, "bytes") != nil {
		_connection_abort(_connection_of_context(ctx))
		return 0, 0, true
	}

	if ctx.req.line.method != .Get && ctx.req.line.method != .Head {
		return
	}

	if condition, has_condition := headers_get(ctx.req.headers, .If_Range); has_condition {
		if !_if_range_matches(&ctx.res, condition, last_modified) {
			return
		}
	}

	range, has_range := get_range_header(&ctx.req)
	if !has_range {
		return
	}

	range_ok: bool
	if offset, nbytes, range_ok = apply_range_to_size(range, size); !range_ok {
		ctx.res.status = .Range_Not_Satisfiable
		if set_content_range_header(ctx, nil, size) != nil {
			_connection_abort(_connection_of_context(ctx))
			return 0, 0, true
		}
		respond(ctx)
		return 0, 0, true
	}

	ctx.res.status = .Partial_Content
	if set_content_range_header(ctx, [2]int{offset, offset + max(0, nbytes - 1)}, size) != nil {
		_connection_abort(_connection_of_context(ctx))
		return 0, 0, true
	}
	return offset, nbytes, false
}

// send_ procs are primitives which can be called multiple times
// respond_ procs finalize the response, called once per response

SEND_ENTIRE_FILE :: nbio.SEND_ENTIRE_FILE

_send_chunk_limit :: proc(c: ^Connection, timeout: time.Duration) -> int {
	if timeout == nbio.NO_TIMEOUT {
		return max(int)
	}
	l := c.res.budget.limits
	if l == nil || l.min <= 0 || l.min_rate <= 0 || l.rate_add <= 0 {
		// Fixed deadline without rate refill cannot be extended by chunking.
		return max(int)
	}
	// Target half the current timeout at the minimum allowed rate so slow clients near min_rate
	// finish a piece before timing out.
	bytes := (f64(timeout) * 0.5 / f64(l.rate_add)) * f64(l.min_rate)
	if bytes >= f64(max(int)) {
		return max(int)
	}
	return max(1, int(bytes))
}

@(private)
_Send_Queue :: queue.Queue(_Pending_Send)

@(private="file")
_Pending_Bufs :: struct {
	bufs: [4][]byte,
	len:  int,
}

@(private="file")
_Pending_File :: struct {
	file:   nbio.Handle,
	offset: int,
	nbytes: int,
}

@(private)
_Pending_Send :: struct {
	on_sent: Send_Callback,
	kind:    union {
		_Pending_Bufs,
		_Pending_File,
	},
}

@(private="file")
_reserve_send_queue :: proc(c: ^Connection, count: int) -> ^_Send_Queue {
	q := context_get(&c.ctx, _Send_Queue)
	if q == nil {
		err: runtime.Allocator_Error
		q, err = context_add(&c.ctx, _Send_Queue{})
		if err != nil || queue.init(q, capacity = max(4, count), allocator = transaction_allocator(c)) != nil {
			return nil
		}
		return q
	}
	if queue.reserve(q, count) != nil {
		return nil
	}
	return q
}

@(private="file")
_prepare_dispatch :: proc(c: ^Connection) -> (max: int, timeout: time.Duration, err: Send_Error, ok: bool) {
	max     = c.res.budget.max
	timeout = c.res.budget.timeout
	if max == 0 || timeout == 0 {
		c.res._state = .Error
		if timeout == 0 {
			err = nbio.TCP_Send_Error.Timeout
		}
		return 0, 0, err, false
	}
	if timeout < 0 {
		timeout = nbio.NO_TIMEOUT
	}
	c.res._last_send = _now()
	return max, timeout, nil, true
}

@(private)
_dispatch_bufs :: proc(c: ^Connection, bufs: [][]byte, on_sent: Send_Callback, allow_chunk := true) -> (err: Send_Error, ok: bool) {
	max_bytes, timeout, derr, prepared := _prepare_dispatch(c)
	if !prepared {
		return derr, false
	}

	total := 0
	for buf in bufs {
		total += len(buf)
	}

	chunk_limit := _send_chunk_limit(c, timeout) if allow_chunk else max(int)
	limit := chunk_limit
	truncated := false
	if max_bytes > 0 && max_bytes < total && max_bytes <= chunk_limit {
		limit = max_bytes
		truncated = true
	}

	send_bufs := bufs
	if total > limit {
		buf_copy := ([^][]byte)(intrinsics.alloca(size_of([]byte) * len(bufs), align_of([]byte)))[:len(bufs)]
		copy(buf_copy, bufs)
		send_bufs = _constraint_bufs(buf_copy, limit)
		if truncated {
			c.res._state = .Error
		}
	}

	nbio.send_poly2(c.socket, send_bufs, c, on_sent, _on_send, all=false, timeout=timeout)
	return nil, true
}

@(private="file")
_on_sendfile_stat :: proc(op: ^nbio.Operation, c: ^Connection) {
	context.temp_allocator = temp_allocator(c)
	q := context_get(&c.ctx, _Send_Queue)
	front := queue.front_ptr(q)
	f := &front.kind.(_Pending_File)

	if op.stat.err != nil {
		_finish_send(c, front.on_sent, op.stat.err)
		return
	}
	if op.stat.type != .Regular {
		_finish_send(c, front.on_sent, nbio.FS_Error.Invalid_Argument)
		return
	}
	remaining := op.stat.size - i64(f.offset)
	if remaining < 0 || remaining > i64(max(int)) {
		_finish_send(c, front.on_sent, nbio.FS_Error.Invalid_Argument)
		return
	}
	if remaining == 0 {
		_finish_send(c, front.on_sent, nil)
		return
	}
	f.nbytes = int(remaining)

	if c.res._state == .Error {
		_finish_send(c, front.on_sent, nbio.TCP_Send_Error.Connection_Closed, skip_graceful_override = false)
		return
	}
	if derr, ok := _dispatch_front(c, front); !ok {
		_finish_send(c, front.on_sent, derr if derr != nil else nbio.TCP_Send_Error.Connection_Closed, skip_graceful_override = _send_error_skip_graceful_close(derr))
	}
}

@(private)
_dispatch_front :: proc(c: ^Connection, pending: ^_Pending_Send) -> (err: Send_Error, ok: bool) {
	switch &k in pending.kind {
	case _Pending_Bufs:
		return _dispatch_bufs(c, k.bufs[:k.len], pending.on_sent)
	case _Pending_File:
		max, timeout, derr, prepared := _prepare_dispatch(c)
		if !prepared {
			return derr, false
		}
		if k.nbytes == SEND_ENTIRE_FILE {
			nbio.stat_poly(k.file, c, _on_sendfile_stat)
			return nil, true
		}
		chunk_limit := _send_chunk_limit(c, timeout)
		chunk := min(k.nbytes, chunk_limit)
		if max > 0 && max < k.nbytes && max <= chunk_limit {
			chunk = max
			c.res._state = .Error
		}
		nbio.sendfile_poly2(c.socket, k.file, c, pending.on_sent, _on_send, offset=k.offset, nbytes=chunk, timeout=timeout)
		return nil, true
	}
	unreachable()
}

@(private)
_advance_pending :: proc(pending: ^_Pending_Send, sent: int) -> bool {
	switch &k in pending.kind {
	case _Pending_Bufs:
		rem := slice.advance_slices(k.bufs[:k.len], sent)
		for len(rem) > 0 && len(rem[0]) == 0 {
			rem = rem[1:]
		}
		k.len = len(rem)
		copy(k.bufs[:], rem)
		return k.len > 0
	case _Pending_File:
		k.offset += sent
		k.nbytes -= sent
		return k.nbytes > 0
	}
	unreachable()
}

_SMALL_BODY_COALESCE_LIMIT :: 1024

@(private="file")
_abort_send :: proc(c: ^Connection, on_sent: Send_Callback, err: Send_Error, skip_graceful := true) {
	c.scanner.scan = {}
	c.res._state   = .Error
	if on_sent != nil {
		destroy_flag: _Destroy_Flag
		_destroy_flag_push(c, &destroy_flag)
		on_sent(&c.ctx, err)
		if _destroy_flag_pop(c, &destroy_flag) {
			return
		}
	}
	if c.res._sends > 0 { return }
	if skip_graceful {
		_connection_destroy_deferred(c)
	} else {
		connection_close(c)
	}
}

@(private="file")
_budget_send_error :: proc(c: ^Connection) -> (err: Send_Error, skip_graceful: bool) {
	if c.res.budget.timeout == 0 {
		return nbio.TCP_Send_Error.Timeout, true
	}
	return nbio.TCP_Send_Error.Connection_Closed, false
}

@(private="file")
_begin_heading :: proc(ctx: ^Ctx, extra_cap := 0, on_sent: Send_Callback = nil) -> bool {
	c := _connection_of_context(ctx)
	if err := _write_response_heading(ctx, extra_cap); err != nil {
		_abort_send(c, on_sent, nbio.TCP_Send_Error.Connection_Closed)
		return false
	}
	ctx.res._state = .Sending
	return true
}

/*
Streams `nbytes` from `file` starting at `offset` zero-copy, flushing the response heading first
if not yet sent.

Does not finalize the response — call `respond(ctx)` once all sends are issued. Skips the file
body on `HEAD` requests and body-less statuses (still flushing headers and invoking `on_sent`).
The caller must keep `file` open until `on_sent` runs or the response completes (typically via
`response_defer`).
*/
send_file :: proc(ctx: ^Ctx, file: nbio.Handle, offset: int = 0, nbytes: int = SEND_ENTIRE_FILE, on_sent: Send_Callback = nil) {
	c := _connection_of_context(ctx)

	switch ctx.res._state {
	case .Error:
		if on_sent != nil {
			on_sent(ctx, nbio.TCP_Send_Error.Connection_Closed)
		}
		return
	case .None, .Handling, .Sending:
	case .Sent:
		panic("response has been sent already")
	case:
		unreachable()
	}

	will_send := _should_send_payload(c) && (nbytes == SEND_ENTIRE_FILE || nbytes > 0)
	if !will_send {
		if ctx.res._state == .None || ctx.res._state == .Handling {
			send_heading(ctx, on_sent)
		} else if on_sent != nil {
			on_sent(ctx, nil)
		}
		return
	}

	if c.res.budget.max == 0 || c.res.budget.timeout == 0 {
		err, skip_graceful := _budget_send_error(c)
		_abort_send(c, on_sent, err, skip_graceful)
		return
	}

	need_heading := ctx.res._state == .None || ctx.res._state == .Handling
	was_idle := c.res._sends == 0
	q := _reserve_send_queue(c, need_heading ? 2 : 1)
	if q == nil {
		_abort_send(c, on_sent, nbio.TCP_Send_Error.Connection_Closed)
		return
	}
	if need_heading {
		if !_begin_heading(ctx, on_sent = on_sent) {
			return
		}
		queue.push_back(q, _Pending_Send{
			kind = _Pending_Bufs{bufs = {0 = ctx.res._buf[:]}, len = 1},
		})
		c.res._sends += 1
	}
	queue.push_back(q, _Pending_Send{
		on_sent = on_sent,
		kind    = _Pending_File{file = file, offset = offset, nbytes = nbytes},
	})
	c.res._sends += 1
	if was_idle {
		front := queue.front_ptr(q)
		if derr, ok := _dispatch_front(c, front); !ok {
			_finish_send(c, front.on_sent, derr)
		}
	}
}

/*
Asynchronously sends `bufs` to the client without finalizing the response (call `respond(ctx)` when
done).

Automatically writes and sends the response heading on the first call, skips body bytes on `HEAD`
requests and body-less statuses, and coalesces small initial payloads (`<= _SMALL_BODY_COALESCE_LIMIT`).
The outer `bufs` slice may be temporary, but the underlying byte slices are sent zero-copy (unless
coalesced) and must remain valid until `on_sent` runs or the response finishes.
*/
send :: proc(ctx: ^Ctx, bufs: [][]byte, on_sent: Send_Callback = nil) {
	c := _connection_of_context(ctx)
	switch ctx.res._state {
	case .Error:
		if on_sent != nil {
			on_sent(ctx, nbio.TCP_Send_Error.Connection_Closed)
		}
		return
	case .None, .Handling:
		if !_should_send_payload(c) || len(bufs) == 0 {
			if !_begin_heading(ctx, on_sent = on_sent) {
				return
			}
			_do_send(c, {ctx.res._buf[:]}, on_sent)
			return
		}

		total := 0
		for b in bufs {
			total += len(b)
		}
		if total <= _SMALL_BODY_COALESCE_LIMIT {
			if !_begin_heading(ctx, extra_cap = total, on_sent = on_sent) {
				return
			}
			heading_len := len(ctx.res._buf)
			appended := true
			for b in bufs {
				if len(b) > 0 {
					if _, err := append(&ctx.res._buf, ..b); err != nil {
						appended = false
						break
					}
				}
			}
			if appended {
				_do_send(c, {ctx.res._buf[:]}, on_sent)
				return
			}
			resize(&ctx.res._buf, heading_len)
		} else if !_begin_heading(ctx, on_sent = on_sent) {
			return
		}

		new_bufs := ([^][]byte)(intrinsics.alloca(size_of([]byte) * (len(bufs) + 1), align_of([]byte)))[:len(bufs)+1]
		new_bufs[0] = ctx.res._buf[:]
		copy(new_bufs[1:], bufs)
		_do_send(c, new_bufs, on_sent)
	case .Sending:
		if !_should_send_payload(c) || len(bufs) == 0 {
			if on_sent != nil {
				on_sent(ctx, nil)
			}
			return
		}
		_do_send(c, bufs, on_sent)
	case .Sent:
		panic("response has been sent already")
	case:
		unreachable()
	}
}

_constraint_bufs :: proc(bufs: [][]byte, max: int) -> [][]byte {
	total: int
	for buf in bufs {
		total += len(buf)
	}

	constrained := bufs
	for n := total; n > max; {
		last := &constrained[len(constrained)-1]
		take := min(len(last), n-max)
		last^ = last[:len(last)-take]
		if len(last) == 0 {
			constrained = constrained[:len(constrained)-1]
		}
		n -= take
	}

	return constrained
}

@(private)
_do_send :: proc(c: ^Connection, bufs: [][]byte, on_sent: Send_Callback) {
	if c.res.budget.max == 0 || c.res.budget.timeout == 0 {
		err, skip_graceful := _budget_send_error(c)
		_abort_send(c, on_sent, err, skip_graceful)
		return
	}

	// Fast path: idle connection and payload fits in a single send piece (no queue allocation).
	if c.res._sends == 0 {
		total := 0
		for buf in bufs {
			total += len(buf)
		}
		timeout := c.res.budget.timeout if c.res.budget.timeout >= 0 else nbio.NO_TIMEOUT
		if total <= _send_chunk_limit(c, timeout) {
			c.res._sends = 1
			if derr, ok := _dispatch_bufs(c, bufs, on_sent, allow_chunk = false); !ok {
				_finish_send(c, on_sent, derr)
			}
			return
		}
	}

	assert(len(bufs) > 0)
	was_idle := c.res._sends == 0
	q := _reserve_send_queue(c, (len(bufs) + 3) / 4)
	if q == nil {
		_abort_send(c, on_sent, nbio.TCP_Send_Error.Connection_Closed)
		return
	}
	for i := 0; i < len(bufs); i += 4 {
		end := min(i + 4, len(bufs))
		pb := _Pending_Bufs{len = end - i}
		copy(pb.bufs[:], bufs[i:end])
		cb := on_sent if end == len(bufs) else nil
		queue.push_back(q, _Pending_Send{on_sent = cb, kind = pb})
		c.res._sends += 1
	}
	if was_idle {
		front := queue.front_ptr(q)
		if derr, ok := _dispatch_front(c, front); !ok {
			_finish_send(c, front.on_sent, derr)
		}
	}
}

@(private="file")
_Chunk_Header :: struct {
	buf:  [20]byte,
	next: ^_Chunk_Header,
}

@(private="file")
_Chunked_State :: struct {
	inline_hdr: _Chunk_Header,
	in_flight:  ^_Chunk_Header,
	free:       ^_Chunk_Header,
}

@(private)
_response_has_framing :: proc(res: ^Response) -> bool {
	return res._content_length > 0 || headers_has(res.headers, .Content_Length) || headers_has(res.headers, .Transfer_Encoding)
}

@(private)
_response_allows_body :: proc(c: ^Connection) -> bool {
	if status_is_informational(c.res.status) || c.res.status == .No_Content || c.res.status == .Not_Modified {
		return false
	}
	if status_is_success(c.res.status) && c.req.line.method == .Connect {
		return false
	}
	return true
}

@(private)
_response_switches_protocol :: proc(c: ^Connection) -> bool {
	return c.res.status == .Switching_Protocols || (status_is_success(c.res.status) && c.req.line.method == .Connect)
}

@(private="file")
_should_send_body :: proc(c: ^Connection) -> bool {
	return wants_body(&c.ctx) && _response_allows_body(c)
}

@(private="file")
_should_send_payload :: proc(c: ^Connection) -> bool {
	return _should_send_body(c) || _response_switches_protocol(c)
}

@(private="file")
_begin_chunked :: proc(ctx: ^Ctx, on_sent: Send_Callback = nil) -> ^_Chunked_State {
	if state := context_get(ctx, _Chunked_State); state != nil {
		return state
	}

	assert(ctx.res._state == .None || ctx.res._state == .Handling, "cannot begin chunked response after headers have been sent")
	assert(ctx.res._content_length == 0 && !headers_has(ctx.res.headers, .Content_Length), "cannot use chunked encoding with Content-Length header")

	c := _connection_of_context(ctx)
	if _response_allows_body(c) && !headers_has(ctx.res.headers, .Transfer_Encoding) {
		if err := set_header(ctx, .Transfer_Encoding, "chunked"); err != nil {
			_abort_send(c, on_sent, nbio.TCP_Send_Error.Connection_Closed)
			return nil
		}
	}

	state, err := context_add(ctx, _Chunked_State{})
	if err != nil {
		_abort_send(c, on_sent, nbio.TCP_Send_Error.Connection_Closed)
		return nil
	}
	state.free = &state.inline_hdr
	return state
}

_write_chunk_header :: proc(dst: []byte, size: int) -> []byte {
	assert(size > 0)
	hex := strconv.write_int(dst[:len(dst)-2], i64(size), 16)
	dst[len(hex)]   = '\r'
	dst[len(hex)+1] = '\n'
	return dst[:len(hex)+2]
}

@(private="file")
_set_default_content_type :: proc(ctx: ^Ctx, mime: Mime_Type, loc := #caller_location) {
	_headers_assert_writable(ctx.res.headers, loc)
	if ctx.res._content_type == 0 && !headers_has(ctx.res.headers, .Content_Type) {
		ctx.res._content_type = u8(mime) + 1
	}
}

/*
Finalizes the response. Call once per request after all `send` / `send_chunk` / `send_file` calls
(or standalone to send just `res.status` and `res.headers`).

Sends the response heading if not yet sent, emits the final `"0\r\n\r\n"` terminator when `send_chunk`
was used, and transitions the connection to keep-alive or close once all in-flight sends complete.
*/
respond :: proc(ctx: ^Ctx) {
	c := _connection_of_context(ctx)
	is_chunked := context_get(ctx, _Chunked_State) != nil

	switch ctx.res._state {
	case .Error:
		return
	case .None, .Handling, .Sending:
		if is_chunked && _should_send_body(c) {
			send(ctx, {transmute([]byte)string("0\r\n\r\n")})
		} else if ctx.res._state != .Sending {
			if _response_allows_body(c) && !_response_has_framing(&ctx.res) {
				ctx.res._content_length = 1 // Content-Length: 0 for body-less finalize.
			}
			send_heading(ctx)
		}
		if ctx.res._state == .Error {
			return
		}
	case .Sent:
		panic("response has been sent already")
	case:
		unreachable()
	}

	ctx.res._state = .Sent
	_check_send_done(c)
}

/*
Sets `Content-Length`, sends `bytes` (if non-empty and allowed for the request/status), and
finalizes the response.

`bytes` is sent zero-copy asynchronously (unless coalesced when `<= _SMALL_BODY_COALESCE_LIMIT`),
so its backing memory must stay valid until the response finishes (do not pass stack buffers or
prematurely freed memory; use literals, globals, `transaction_allocator`, or `temp_allocator`).
*/
respond_bytes :: proc(ctx: ^Ctx, bytes: []byte) {
	switch ctx.res._state {
	case .Error:
		return
	case .None, .Handling:
	case .Sent, .Sending:
		panic("response has been sent already")
	case:
		unreachable()
	}

	c := _connection_of_context(ctx)
	set_content_length_header(ctx, len(bytes))
	if len(bytes) > 0 && _should_send_body(c) {
		send(ctx, {bytes})
	}
	respond(ctx)
}

/*
Sets `Content-Type: text/plain; charset=utf-8` (if unset) and responds with `text` via `respond_bytes`.
`text` must outlive the async send (do not pass stack buffers or prematurely freed memory).
*/
respond_plain :: proc(ctx: ^Ctx, text: string) {
	if ctx.res._state == .Error { return }
	_set_default_content_type(ctx, .Plain)
	respond_bytes(ctx, transmute([]byte)text)
}

/*
Sets `Content-Type: text/html; charset=utf-8` (if unset) and responds with `html` via `respond_bytes`.
`html` must outlive the async send (do not pass stack buffers or prematurely freed memory).
*/
respond_html :: proc(ctx: ^Ctx, html: string) {
	if ctx.res._state == .Error { return }
	_set_default_content_type(ctx, .Html)
	respond_bytes(ctx, transmute([]byte)html)
}

/*
Marshals `v` as JSON into the transaction arena and sends the response with `Content-Type: application/json` (if unset).
Buffering the serialized JSON sets an exact `Content-Length` and returns any marshal error before headers are sent.
For custom streaming or incremental formatting without buffering the whole payload, write into a reusable
`strings.Builder` (or buffer) and emit chunks with `send_chunk(..., on_sent)`, or build into `transaction_allocator`
with `strings.to_writer` and finish with `respond_bytes`.
*/
@(require_results)
respond_json :: proc(ctx: ^Ctx, v: any, opt: json.Marshal_Options = {}, loc := #caller_location) -> json.Marshal_Error {
	if ctx.res._state == .Error { return nil }
	data := json.marshal(v, opt, transaction_allocator(ctx), loc) or_return
	_set_default_content_type(ctx, .Json, loc)
	respond_bytes(ctx, data)
	return nil
}

/*
Streams HTTP/1.1 `Transfer-Encoding: chunked` body data.

`bufs` are sent zero-copy (underlying memory must remain valid until `on_sent` runs or the response
completes; the outer `bufs` slice itself may be temporary). Chunk headers are pooled per response and
recycled lazily whenever `res._sends == 0` (O(1) memory for sequential `on_sent` streaming and
O(max_burst) memory for bursty streams that drain between bursts). Pass `on_sent` for async
backpressure so a producer can wait for the previous chunk to drain before generating or reusing buffers.
Streaming loops should check `wants_body(ctx)` to avoid generating bodies for `HEAD`.
*/
send_chunk :: proc(ctx: ^Ctx, bufs: [][]byte, on_sent: Send_Callback = nil) {
	if ctx.res._state == .Error {
		if on_sent != nil {
			on_sent(ctx, nbio.TCP_Send_Error.Connection_Closed)
		}
		return
	}

	c := _connection_of_context(ctx)
	total, non_empty := 0, 0
	for buf in bufs {
		if len(buf) > 0 {
			total += len(buf)
			non_empty += 1
		}
	}

	// Never send Transfer-Encoding to HTTP/1.0 clients; stream raw close-delimited bytes.
	if c.req.line.version == {1, 0} {
		assert(ctx.res._content_length == 0 && !headers_has(ctx.res.headers, .Content_Length), "cannot use chunked encoding with Content-Length header")
		if total == 0 || !_should_send_body(c) {
			send(ctx, nil, on_sent)
		} else {
			send(ctx, bufs, on_sent)
		}
		return
	}

	state := _begin_chunked(ctx, on_sent)
	if state == nil {
		return
	}

	// Never emit a 0-length terminating chunk mid-stream; still flush headers or invoke `on_sent`.
	if total == 0 || !_should_send_body(c) {
		send(ctx, nil, on_sent)
		return
	}

	if ctx.res._sends == 0 {
		for state.in_flight != nil {
			node := state.in_flight
			state.in_flight = node.next
			node.next = state.free
			state.free = node
		}
	}

	node := state.free
	if node != nil {
		state.free = node.next
	} else {
		alloc_err: runtime.Allocator_Error
		node, alloc_err = new(_Chunk_Header, transaction_allocator(ctx))
		if alloc_err != nil {
			_abort_send(c, on_sent, nbio.TCP_Send_Error.Connection_Closed)
			return
		}
	}
	node.next = state.in_flight
	state.in_flight = node

	hdr := _write_chunk_header(node.buf[:], total)

	framed_bufs := ([^][]byte)(intrinsics.alloca(size_of([]byte) * (non_empty + 2), align_of([]byte)))[:non_empty + 2]
	framed_bufs[0] = hdr
	idx := 1
	for buf in bufs {
		if len(buf) > 0 {
			framed_bufs[idx] = buf
			idx += 1
		}
	}
	framed_bufs[idx] = transmute([]byte)string("\r\n")

	send(ctx, framed_bufs, on_sent)
}

/*
Flushes the response status line and headers without sending a body or finalizing the response.

Useful for protocol upgrades (`.Switching_Protocols` followed by `connection_detach` or `Scanner`)
or streaming handlers that want headers sent before body chunks are ready.
*/
send_heading :: proc(ctx: ^Ctx, on_sent: Send_Callback = nil) {
	switch ctx.res._state {
	case .Error:
		if on_sent != nil {
			on_sent(ctx, nbio.TCP_Send_Error.Connection_Closed)
		}
		return
	case .None, .Handling:
		if !_begin_heading(ctx, on_sent = on_sent) {
			return
		}
		_do_send(_connection_of_context(ctx), {ctx.res._buf[:]}, on_sent)
	case .Sent, .Sending:
		panic("response has been sent already")
	case:
		unreachable()
	}
}

/*
Responds with `307 Temporary Redirect` to the current request target with a trailing `'/'`.
*/
respond_redirect_trailing_slash :: proc(ctx: ^Ctx) {
	if ctx.res._state == .Error { return }
	c := _connection_of_context(ctx)
	allocator := transaction_allocator(ctx)
	path_part, qmark, query_part := strings.partition(ctx.req.line.target, "?")
	trimmed_lead := strings.trim_left(path_part, "/\\")

	b, berr := strings.builder_make(0, len(ctx.req.line.target) + 2, allocator)
	if berr != nil {
		_connection_abort(c)
		return
	}
	strings.write_byte(&b, '/')
	strings.write_string(&b, trimmed_lead)
	if len(trimmed_lead) > 0 && trimmed_lead[len(trimmed_lead)-1] != '/' {
		strings.write_byte(&b, '/')
	}
	if qmark != "" {
		strings.write_byte(&b, '?')
		strings.write_string(&b, query_part)
	}

	ctx.res.status = .Temporary_Redirect
	if set_header(ctx, .Location, strings.to_string(b)) != nil {
		_connection_abort(c)
		return
	}
	respond(ctx)
}

/*
Serves an already-open `nbio.Handle` (or `Dir_File`), supporting conditional GET (`If-None-Match` /
`If-Modified-Since` -> `304 Not Modified`) and `Range` / `If-Range` requests.

Pre-set `Content-Type`, `Accept-Ranges: none`, `ETag`, or `Last-Modified` before calling to override
defaults. Handles must remain open until `response_defer` runs (never close them right after calling
`respond_handle`).
*/
respond_handle :: proc {
	respond_handle_stat,
	respond_handle_with_size,
	respond_dir_file,
}

/*
Stats and serves an already-open `nbio.Handle`, responding with `404 Not Found` if stat fails or the
handle is not a regular file.
*/
respond_handle_stat :: proc(ctx: ^Ctx, file: nbio.Handle, mime: Maybe(Mime_Type) = nil) {
	if ctx.res._state == .Error { return }
	nbio.stat_poly2(file, _connection_of_context(ctx), mime, on_stat)

	on_stat :: proc(op: ^nbio.Operation, c: ^Connection, mime: Maybe(Mime_Type)) {
		context.temp_allocator = temp_allocator(c)

		if op.stat.err != nil {
			log.errorf("http[t=%v][c=%v]: msg=\"failed to stat\", err=%v", _td.id, c.socket, op.stat.err)
			handler_404(&c.ctx)
			return
		}

		if op.stat.type != .Regular || op.stat.size < 0 || op.stat.size > i64(max(int)) {
			handler_404(&c.ctx)
			return
		}

		respond_handle_with_size(&c.ctx, op.stat.handle, int(op.stat.size), op.stat.last_modified, mime)
	}
}

/*
Serves an already-open regular-file `nbio.Handle` whose `size` and `last_modified` are already known
(for example, after calling `nbio.stat`), supporting conditional GET (`If-None-Match` /
`If-Modified-Since` -> `304 Not Modified`) and `Range` / `If-Range` requests.

Pre-set `Content-Type`, `Accept-Ranges: none`, `ETag`, or `Last-Modified` before calling to override
defaults. Pass `last_modified = {}` to omit `Last-Modified`. The handle must remain open until
`response_defer` runs.
*/
respond_handle_with_size :: proc(ctx: ^Ctx, file: nbio.Handle, size: int, last_modified: time.Time = {}, mime: Maybe(Mime_Type) = nil) {
	switch ctx.res._state {
	case .Error:
		return
	case .None, .Handling:
	case .Sent, .Sending:
		panic("response has been sent already")
	case:
		unreachable()
	}

	assert(size >= 0)
	c := _connection_of_context(ctx)

	if last_modified != {} && !headers_has(ctx.res.headers, .Last_Modified) {
		last_modified_buf, err := make([]byte, DATE_LENGTH, transaction_allocator(ctx))
		if err != nil {
			_connection_abort(c)
			return
		}
		date_write(last_modified_buf, last_modified)
		if set_header(ctx, .Last_Modified, string(last_modified_buf)) != nil {
			_connection_abort(c)
			return
		}
	}

	if _check_not_modified(ctx, last_modified) {
		return
	}

	if m, ok := mime.?; ok {
		_set_default_content_type(ctx, m)
	}

	offset, nbytes, responded := _apply_request_range(ctx, size, last_modified)
	if responded {
		return
	}

	set_content_length_header(ctx, nbytes)
	if nbytes > 0 && _should_send_body(c) {
		send_file(ctx, file, offset, nbytes)
	}
	respond(ctx)
}

/* Serves a `Dir_File` produced by `open_dir_file` via `respond_handle_with_size`. */
respond_dir_file :: proc(ctx: ^Ctx, file: Dir_File) {
	respond_handle_with_size(ctx, file.handle, file.size, file.last_modified, file.mime)
}

/*
Associates `file` with the current thread's `nbio` event loop, sets `Content-Type` from `os.name(file)`
(if unset and recognized), and serves it via `respond_handle`.

The file must remain open until `response_defer` runs — do not close it with `defer os.close(file)`
in the handler.
*/
@(require_results)
respond_file :: proc(ctx: ^Ctx, file: ^os.File) -> nbio.Association_Error {
	if ctx.res._state == .Error { return nil }
	handle := nbio.associate_handle(os.fd(file)) or_return
	m, has_mime := mime_from_extension(os.name(file))
	respond_handle_stat(ctx, handle, has_mime ? m : nil)
	return nil
}

/*
Asynchronously opens `file` (relative to `dir`), detects `Content-Type` from its extension if unset,
and serves it with conditional GET (`If-None-Match` / `If-Modified-Since` -> `304 Not Modified`) and
`Range` / `If-Range` support (closing the opened handle automatically via `response_defer`).

Opens `file` as-is without path-traversal checks, do not pass untrusted request paths directly
(use `respond_dir` to serve files under a root directory).

Responds with `404 Not Found` if opening fails or the target is not a regular file.
`file` must stay valid until `nbio.open` completes.
*/
respond_file_path :: proc(ctx: ^Ctx, file: string, dir := nbio.CWD) {
	if ctx.res._state == .Error { return }
	nbio.open_poly(file, _connection_of_context(ctx), on_open, dir=dir)

	on_open :: proc(op: ^nbio.Operation, c: ^Connection) {
		context.temp_allocator = temp_allocator(c)

		if op.open.err != nil {
			handler_404(&c.ctx)
			return
		}

		if def_err := response_defer(&c.ctx, op.open.handle, proc(_: ^Ctx, handle: nbio.Handle) {
			nbio.close(handle)
		}); def_err != nil {
			nbio.close(op.open.handle)
			_connection_abort(c)
			return
		}

		m, has_mime := mime_from_extension(op.open.path)
		respond_handle_stat(&c.ctx, op.open.handle, has_mime ? m : nil)
	}
}

/*
Responds with the given content, automatically setting `Content-Type` from `file`'s extension if not already set.
Supports conditional GET (`If-None-Match` / `If-Modified-Since` -> `304 Not Modified`) and `Range` / `If-Range`
requests (disable ranges with `Accept-Ranges: none`, or pre-set `ETag` / `Last-Modified` before calling).
Useful when serving files embedded at compile time with `#load(path)`.
*/
respond_file_content :: proc(ctx: ^Ctx, file: string, content: []byte) {
	if ctx.res._state == .Error { return }
	if _check_not_modified(ctx) {
		return
	}

	if mime, ok := mime_from_extension(file); ok {
		_set_default_content_type(ctx, mime)
	}

	offset, nbytes, responded := _apply_request_range(ctx, len(content))
	if responded {
		return
	}

	respond_bytes(ctx, content[offset:offset+nbytes])
}

_resolve_dir_path :: proc(target, path: string, allocator: runtime.Allocator, index := "index.html") -> (resolved: string, is_dir_redirect: bool, ok: bool, err: mem.Allocator_Error) {
	if path == "" {
		return "", true, true, nil
	}
	if path[0] != '/' {
		return
	}

	rel := path[1:]

	// Reject decoded ASCII control characters (including NUL/CR/LF) and DEL,
	// backslashes (Windows path separators), and colons (drive letters / NTFS alternate data streams).
	for b in transmute([]byte)rel {
		if b < 0x20 || b == 0x7f || b == '\\' || b == ':' {
			return
		}
	}

	rem := rel
	for seg in strings.split_iterator(&rem, "/") {
		if seg == "" || seg == "." || seg == ".." {
			return
		}
	}

	clean_target: string
	if target == "/" {
		clean_target = "/"
	} else {
		clean_target = strings.trim_prefix(strings.trim_right(target, "/"), "./")
		if clean_target == "." {
			clean_target = ""
		}
	}
	wants_index := (len(rel) == 0 || rel[len(rel)-1] == '/') && index != ""

	b, berr := strings.builder_make(0, len(clean_target) + 1 + len(rel) + len(index), allocator)
	if berr != nil {
		return "", false, false, berr
	}
	if clean_target != "" {
		strings.write_string(&b, clean_target)
		if clean_target != "/" && (len(rel) > 0 || wants_index) {
			strings.write_byte(&b, '/')
		}
	}
	strings.write_string(&b, rel)
	if wants_index {
		strings.write_string(&b, index)
	}
	if strings.builder_len(b) == 0 {
		strings.write_byte(&b, '.')
	}

	return strings.to_string(b), false, true, nil
}

@(private="file")
_request_has_encoded_slash :: proc(ctx: ^Ctx) -> bool {
	raw_part, has_suffix := _route_raw_suffix(ctx)
	if !has_suffix {
		raw_part, _, _ = strings.partition(ctx.req.line.target, "?")
	}
	// Reject percent-encoded slashes on the raw path segment(s) being served: decoding turns
	// %2f into a '/' directory separator, whereas browsers still treat %2f as part of a single
	// path segment (breaking relative URL resolution on directory redirects).
	return strings.contains(raw_part, "%2f") || strings.contains(raw_part, "%2F")
}

/*
Safely resolves a percent-decoded request `path` (such as `route_suffix(ctx)`) under `target`,
allocating the resolved path on `transaction_allocator(ctx)`.

Appends `index` (default `"index.html"`, pass `""` to disable) for trailing-slash paths, and returns
`is_dir_redirect = true` when `path == ""` (indicating the caller should redirect to a trailing slash,
e.g. with `respond_redirect_trailing_slash`).
*/
@(require_results)
resolve_dir_path :: proc(ctx: ^Ctx, target, path: string, index := "index.html") -> (resolved: string, is_dir_redirect: bool, ok: bool) {
	if path != "" && _request_has_encoded_slash(ctx) {
		return "", false, false
	}

	resolved, is_dir_redirect, ok, _ = _resolve_dir_path(target, path, transaction_allocator(ctx), index = index)
	return
}

/* A regular file opened and statted by `open_dir_file` (automatically closed via `response_defer`). */
Dir_File :: struct {
	handle:        nbio.Handle,
	size:          int,
	last_modified: time.Time,
	mime:          Maybe(Mime_Type),
}

/* Indicates the requested path is a bare prefix or directory without a trailing slash. */
Dir_Redirect :: struct {}

/* Reason `open_dir_file` did not yield a servable regular file. */
Dir_Open_Error :: enum {
	Invalid_Path,      // Traversal, `%2f`, or disallowed characters during path resolution.
	Not_Found,         // Target file does not exist.
	Permission_Denied, // Insufficient permissions to open or stat the target.
	Not_Regular,       // Target is not a regular file (e.g. directory without redirect, FIFO, or invalid size).
	IO_Error,          // Other filesystem open/stat error.
}

Dir_Open_Result :: union #no_nil {
	Dir_File,
	Dir_Redirect,
	Dir_Open_Error,
}

Dir_Open_Callback :: proc(ctx: ^Ctx, res: Dir_Open_Result)

@(private="file")
_fs_err_to_dir_open_error :: proc(err: nbio.FS_Error) -> Dir_Open_Error {
	#partial switch err {
	case .Not_Found, .Not_A_Directory:
		return .Not_Found
	case .Permission_Denied:
		return .Permission_Denied
	case:
		when ODIN_OS == .Windows {
			// Opening a regular file with a trailing slash (e.g. `index = ""` on `/file/`)
			// yields ERROR_INVALID_NAME from NtCreateFile.
			if nbio.Platform_Error(err) == .INVALID_NAME {
				return .Not_Found
			}
		}
		return .IO_Error
	}
}

@(private="file")
_Dir_Stat_Info :: struct {
	cb:              Dir_Open_Callback,
	mime_plus_one:   u8,
	redirect_if_dir: bool,
}

/*
Safely resolves, opens, and stats a static file under `target` (optionally relative to `dir`) for
the percent-decoded request `path` (such as `route_suffix(ctx)`), then invokes `cb` with the result.

Any opened `nbio.Handle` is automatically closed via `response_defer` when the response completes —
do not close `Dir_File.handle` manually. `respond_dir` is a thin wrapper around this procedure;
use `open_dir_file` directly to customize its logic.
*/
open_dir_file :: proc(ctx: ^Ctx, target, path: string, cb: Dir_Open_Callback, dir := nbio.CWD, index := "index.html") {
	assert(cb != nil)
	if ctx.res._state == .Error { return }

	if path != "" && _request_has_encoded_slash(ctx) {
		cb(ctx, Dir_Open_Error.Invalid_Path)
		return
	}

	resolved, is_dir_redirect, ok, alloc_err := _resolve_dir_path(target, path, transaction_allocator(ctx), index = index)
	if alloc_err != nil {
		_connection_abort(_connection_of_context(ctx))
		return
	}
	if !ok {
		cb(ctx, Dir_Open_Error.Invalid_Path)
		return
	}
	if is_dir_redirect {
		cb(ctx, Dir_Redirect{})
		return
	}

	has_trailing_slash := len(path) > 0 && path[len(path)-1] == '/'
	nbio.open_poly3(resolved, _connection_of_context(ctx), !has_trailing_slash, cb, on_open, dir=dir)

	on_open :: proc(op: ^nbio.Operation, c: ^Connection, redirect_if_dir: bool, cb: Dir_Open_Callback) {
		context.temp_allocator = temp_allocator(c)

		if op.open.err != nil {
			cb(&c.ctx, _fs_err_to_dir_open_error(op.open.err))
			return
		}

		if def_err := response_defer(&c.ctx, op.open.handle, proc(_: ^Ctx, handle: nbio.Handle) {
			nbio.close(handle)
		}); def_err != nil {
			nbio.close(op.open.handle)
			_connection_abort(c)
			return
		}

		m, has_mime := mime_from_extension(op.open.path)
		info := _Dir_Stat_Info{
			cb              = cb,
			mime_plus_one   = has_mime ? u8(m) + 1 : 0,
			redirect_if_dir = redirect_if_dir,
		}
		nbio.stat_poly2(op.open.handle, c, info, on_stat)
	}

	on_stat :: proc(op: ^nbio.Operation, c: ^Connection, info: _Dir_Stat_Info) {
		context.temp_allocator = temp_allocator(c)

		if op.stat.err != nil {
			info.cb(&c.ctx, _fs_err_to_dir_open_error(op.stat.err))
			return
		}

		if op.stat.type == .Directory && info.redirect_if_dir {
			info.cb(&c.ctx, Dir_Redirect{})
			return
		}

		if op.stat.type != .Regular || op.stat.size < 0 || op.stat.size > i64(max(int)) {
			info.cb(&c.ctx, Dir_Open_Error.Not_Regular)
			return
		}

		mime: Maybe(Mime_Type)
		if info.mime_plus_one != 0 {
			mime = Mime_Type(info.mime_plus_one - 1)
		}
		info.cb(&c.ctx, Dir_File{
			handle        = op.stat.handle,
			size          = int(op.stat.size),
			last_modified = op.stat.last_modified,
			mime          = mime,
		})
	}
}

/*
Serves a static file from `target` (optionally relative to `dir`) for the already percent-decoded request `path`
(such as `route_suffix(ctx)` from a wildcard route). Redirects bare-prefix (`""`) and directory paths without a
trailing slash using `307 Temporary Redirect`. Symlinks inside `target` are followed.

For custom behavior like custom 404 handling, use `open_dir_file` directly.
*/
respond_dir :: proc(ctx: ^Ctx, target, path: string, dir := nbio.CWD, index := "index.html") {
	open_dir_file(ctx, target, path, proc(ctx: ^Ctx, res: Dir_Open_Result) {
		switch r in res {
		case Dir_File:
			respond_handle(ctx, r)
		case Dir_Redirect:
			respond_redirect_trailing_slash(ctx)
		case Dir_Open_Error:
			handler_404(ctx)
		}
	}, dir = dir, index = index)
}
