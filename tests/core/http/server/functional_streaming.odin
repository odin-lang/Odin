// The vendored libcurl binaries are Windows/amd64-only, so skip these
// curl-based tests when targeting 32-bit Windows.
#+build linux, darwin, windows amd64
package test_core_http_server

import "base:sanitizer"

import c "core:c/libc"
import "core:fmt"
import "core:io"
import "core:mem"
import "core:nbio"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import http "core:http/server"
import "vendor:curl"

FNV1A_OFFSET :: u64(14695981039346656037)
FNV1A_PRIME  :: u64(1099511628211)

fnv1a_step :: proc(h: u64, data: []byte) -> u64 {
	res := h
	for b in data {
		res = (res ~ u64(b)) * FNV1A_PRIME
	}
	return res
}

write_test_pattern :: proc(buf: []byte, start_pos: int) {
	for i in 0..<len(buf) {
		buf[i] = u8(((start_pos + i) * 31 + 7) & 0xFF)
	}
}

expected_pattern_hash :: proc(total: int) -> u64 {
	h := FNV1A_OFFSET
	buf: [16 * 1024]byte
	pos := 0
	for pos < total {
		n := min(len(buf), total - pos)
		write_test_pattern(buf[:n], pos)
		h = fnv1a_step(h, buf[:n])
		pos += n
	}
	return h
}

Stream_Hash_Result :: struct {
	setopt_ok:   bool,
	perform_err: curl.code,
	getinfo_err: curl.code,
	status:      c.long,
	count:       int,
	hash:        u64,
	small_buf:   [64]byte,
	small_len:   int,
}

curl_write_hash :: proc "c" (contents: [^]byte, size: c.size_t, nmemb: c.size_t, userp: rawptr) -> c.size_t {
	r := (^Stream_Hash_Result)(userp)
	n := int(size) * int(nmemb)
	for i in 0..<n {
		r.hash = (r.hash ~ u64(contents[i])) * FNV1A_PRIME
	}
	if r.count < len(r.small_buf) {
		copied := copy(r.small_buf[r.small_len:], contents[:min(n, len(r.small_buf) - r.small_len)])
		r.small_len += copied
	}
	r.count += n
	return c.size_t(n)
}

expect_stream_hash :: proc(t: ^testing.T, name: string, got: ^Stream_Hash_Result, exp_len: int, exp_hash: u64, loc := #caller_location) {
	testing.expectf(t, got.setopt_ok, "%s: setopt failed", name, loc = loc)
	testing.expectf(t, got.perform_err == .E_OK, "%s: curl failed: %s", name, curl.easy_strerror(got.perform_err), loc = loc)
	testing.expect_value(t, got.getinfo_err, curl.code.E_OK, loc = loc)
	testing.expect_value(t, got.status, c.long(200), loc = loc)
	testing.expect_value(t, got.count, exp_len, loc = loc)
	testing.expect_value(t, got.hash, exp_hash, loc = loc)
}

@(test)
test_streaming_body_bounded_memory :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)

	UPLOAD_SIZE :: 2 * mem.Megabyte
	PARSED_SIZE :: 128 * mem.Kilobyte
	CHUNK_SIZE  :: 16 * mem.Kilobyte

	Stream_State :: struct {
		count:    int,
		hash:     u64,
		track:    ^mem.Tracking_Allocator,
		peak_out: ^i64,
		sentinel: []byte,
	}

	Server_Check :: struct {
		track:              ^mem.Tracking_Allocator,
		peak_after_cl:      i64,
		peak_after_chunked: i64,
		cl_temp_ok:         bool,
		chunked_temp_ok:    bool,
	}

	server_track: mem.Tracking_Allocator
	test_tracking_init(&server_track)
	defer mem.tracking_allocator_destroy(&server_track)

	srv_check := Server_Check{track = &server_track}

	r: http.Router
	defer http.router_destroy(r)

	http.route_post(&r, "/stream-cl", http.handler(&srv_check, proc(user_data: rawptr, ctx: ^http.Ctx) {
		chk := (^Server_Check)(user_data)
		sentinel, serr := make([]byte, 128, context.temp_allocator)
		if serr != nil {
			ctx.res.status = .Internal_Server_Error
			http.respond(ctx)
			return
		}
		for &b in sentinel { b = 0x5A }

		http.context_add(ctx, Stream_State{
			hash     = FNV1A_OFFSET,
			track    = chk.track,
			peak_out = &chk.peak_after_cl,
			sentinel = sentinel,
		})
		http.context_add(ctx, chk)

		http.body(ctx, proc(ctx: ^http.Ctx, body: []byte, is_partial: bool) {
			st := http.context_get(ctx, Stream_State)
			st.hash = fnv1a_step(st.hash, body)
			st.count += len(body)

			if !is_partial {
				chk := http.context_get(ctx, ^Server_Check)^
				st.peak_out^ = st.track.peak_memory_allocated
				temp_ok := len(st.sentinel) == 128 && sanitizer.address_region_is_poisoned(st.sentinel) == nil
				for b in st.sentinel {
					if b != 0x5A { temp_ok = false }
				}
				chk.cl_temp_ok = temp_ok
				tag, _ := http.get_header(ctx, "X-Request-Tag")
				http.set_header(ctx, "connection", "close")
				http.respond_plain(ctx, fmt.aprintf("%d:%d:%s", st.count, st.hash, tag, allocator = http.transaction_allocator(ctx)))
			}
		})
	}))

	http.route_post(&r, "/stream-chunked", http.handler(&srv_check, proc(user_data: rawptr, ctx: ^http.Ctx) {
		chk := (^Server_Check)(user_data)
		sentinel, serr := make([]byte, 128, context.temp_allocator)
		if serr != nil {
			ctx.res.status = .Internal_Server_Error
			http.respond(ctx)
			return
		}
		for &b in sentinel { b = 0xA5 }

		http.context_add(ctx, Stream_State{
			hash     = FNV1A_OFFSET,
			track    = chk.track,
			peak_out = &chk.peak_after_chunked,
			sentinel = sentinel,
		})
		http.context_add(ctx, chk)

		http.body(ctx, proc(ctx: ^http.Ctx, body: []byte, is_partial: bool) {
			st := http.context_get(ctx, Stream_State)
			st.hash = fnv1a_step(st.hash, body)
			st.count += len(body)

			if !is_partial {
				chk := http.context_get(ctx, ^Server_Check)^
				st.peak_out^ = st.track.peak_memory_allocated
				temp_ok := len(st.sentinel) == 128 && sanitizer.address_region_is_poisoned(st.sentinel) == nil
				for b in st.sentinel {
					if b != 0xA5 { temp_ok = false }
				}
				chk.chunked_temp_ok = temp_ok
				tag, _ := http.get_header(ctx, "X-Request-Tag")
				tr, _  := http.get_trailer(ctx, "X-Trailer-Check")
				http.set_header(ctx, "connection", "close")
				http.respond_plain(ctx, fmt.aprintf("%d:%d:%s:%s", st.count, st.hash, tag, tr, allocator = http.transaction_allocator(ctx)))
			}
		})
	}))

	http.route_post(&r, "/parsed", http.body_parser, proc(ctx: ^http.Ctx) {
		bps: http.Body_Parser_Stream
		http.body_parser_stream_init(&bps, ctx)
		stream := http.body_parser_stream(&bps)

		h := FNV1A_OFFSET
		total := 0
		buf: [4096]byte
		for {
			n, rerr := io.read(stream, buf[:])
			if n > 0 {
				h = fnv1a_step(h, buf[:n])
				total += n
			}
			if rerr == .EOF { break }
			if rerr != nil {
				ctx.res.status = .Internal_Server_Error
				http.respond(ctx)
				return
			}
		}
		http.set_header(ctx, "connection", "close")
		http.respond_plain(ctx, fmt.aprintf("%d:%d", total, h, allocator = http.transaction_allocator(ctx)))
	})

	ts: Test_Server
	port, ok := start_test_server(
		t,
		&ts,
		{body_limits = {max_size = 4 * mem.Megabyte, min = 5 * time.Second}, handlers = {http.router(&r)}},
		allocator = mem.tracking_allocator(&server_track),
	)
	if !ok { return }
	defer stop_test_server(t, &ts)

	endpoint := net.Endpoint{net.IP4_Loopback, port}

	send_all :: proc(sock: net.TCP_Socket, bytes: []byte) -> bool {
		sent := 0
		for sent < len(bytes) {
			n, serr := test_send_tcp(sock, bytes[sent:])
			if serr != nil || n <= 0 { return false }
			sent += n
		}
		return true
	}

	recv_body :: proc(sock: net.TCP_Socket, out_body: []byte) -> (n: int, ok: bool) {
		resp_buf: [2048]byte
		total := 0
		for total < len(resp_buf) {
			rn, rerr := test_recv_tcp(sock, resp_buf[total:])
			if rn > 0 { total += rn }
			if rn == 0 || rerr != nil { break }
		}
		sep := strings.index(string(resp_buf[:total]), "\r\n\r\n")
		if sep < 0 || !strings.has_prefix(string(resp_buf[:total]), "HTTP/1.1 200 ") {
			return 0, false
		}
		body := resp_buf[sep+4:total]
		return copy(out_body, body), len(body) <= len(out_body)
	}

	WRITE_SIZE :: 64 * mem.Kilobyte
	payload: [WRITE_SIZE]byte
	hdr_buf: [512]byte

	// 1. 2 MiB Content-Length upload (64 KiB TCP writes to exercise adaptive .Reuse ramp-up).
	cl_body: [256]byte
	cl_len: int
	cl_ok: bool
	if sock, derr := net.dial_tcp(endpoint); derr == nil {
		defer net.close(sock)
		hdr := fmt.bprintf(hdr_buf[:], "POST /stream-cl HTTP/1.1\r\nHost: localhost\r\nX-Request-Tag: keep-me\r\nContent-Length: %d\r\n\r\n", UPLOAD_SIZE)
		send_ok := send_all(sock, transmute([]byte)hdr)
		for pos := 0; send_ok && pos < UPLOAD_SIZE; {
			n := min(len(payload), UPLOAD_SIZE - pos)
			write_test_pattern(payload[:n], pos)
			send_ok = send_all(sock, payload[:n])
			pos += n
		}
		if send_ok { cl_len, cl_ok = recv_body(sock, cl_body[:]) }
	}

	// 2. 2 MiB Transfer-Encoding: chunked upload with trailer.
	chunked_body: [256]byte
	chunked_len: int
	chunked_ok: bool
	if sock, derr := net.dial_tcp(endpoint); derr == nil {
		defer net.close(sock)
		hdr := "POST /stream-chunked HTTP/1.1\r\nHost: localhost\r\nX-Request-Tag: keep-me\r\nTransfer-Encoding: chunked\r\nTrailer: X-Trailer-Check\r\n\r\n"
		send_ok := send_all(sock, transmute([]byte)hdr)
		for pos := 0; send_ok && pos < UPLOAD_SIZE; {
			n := min(CHUNK_SIZE, UPLOAD_SIZE - pos)
			chunk_hdr := fmt.bprintf(hdr_buf[:], "%x\r\n", n)
			write_test_pattern(payload[:n], pos)
			send_ok = send_all(sock, transmute([]byte)chunk_hdr) &&
				send_all(sock, payload[:n]) &&
				send_all(sock, transmute([]byte)string("\r\n"))
			pos += n
		}
		if send_ok { send_ok = send_all(sock, transmute([]byte)string("0\r\nX-Trailer-Check: ok-trailer\r\n\r\n")) }
		if send_ok { chunked_len, chunked_ok = recv_body(sock, chunked_body[:]) }
	}

	// 3. 128 KiB body_parser upload across multiple writes.
	parsed_body: [256]byte
	parsed_len: int
	parsed_ok: bool
	if sock, derr := net.dial_tcp(endpoint); derr == nil {
		defer net.close(sock)
		hdr := fmt.bprintf(hdr_buf[:], "POST /parsed HTTP/1.1\r\nHost: localhost\r\nContent-Length: %d\r\n\r\n", PARSED_SIZE)
		send_ok := send_all(sock, transmute([]byte)hdr)
		for pos := 0; send_ok && pos < PARSED_SIZE; {
			n := min(4096, PARSED_SIZE - pos)
			write_test_pattern(payload[:n], pos)
			send_ok = send_all(sock, payload[:n])
			pos += n
		}
		if send_ok { parsed_len, parsed_ok = recv_body(sock, parsed_body[:]) }
	}

	stop_test_server(t, &ts)

	expected_2m  := expected_pattern_hash(UPLOAD_SIZE)
	expected_128 := expected_pattern_hash(PARSED_SIZE)

	testing.expect(t, cl_ok, "expected 2 MiB Content-Length streaming upload to succeed")
	testing.expect_value(t, string(cl_body[:cl_len]), fmt.tprintf("%d:%d:keep-me", UPLOAD_SIZE, expected_2m))
	testing.expect(t, chunked_ok, "expected 2 MiB chunked streaming upload to succeed")
	testing.expect_value(t, string(chunked_body[:chunked_len]), fmt.tprintf("%d:%d:keep-me:ok-trailer", UPLOAD_SIZE, expected_2m))
	testing.expect(t, parsed_ok, "expected 128 KiB body_parser upload to succeed")
	testing.expect_value(t, string(parsed_body[:parsed_len]), fmt.tprintf("%d:%d", PARSED_SIZE, expected_128))

	testing.expect(t, srv_check.cl_temp_ok, "expected temp_allocator data preserved during Content-Length streaming")
	testing.expect(t, srv_check.chunked_temp_ok, "expected temp_allocator data preserved during chunked streaming")
	testing.expect(t, srv_check.peak_after_cl > 0 && srv_check.peak_after_cl < 768 * mem.Kilobyte, "expected O(1) bounded peak memory during 2 MiB Content-Length streaming")
	testing.expect(t, srv_check.peak_after_chunked > 0 && srv_check.peak_after_chunked < 768 * mem.Kilobyte, "expected O(1) bounded peak memory during 2 MiB chunked streaming")
	testing.expect(t, server_track.peak_memory_allocated < 768 * mem.Kilobyte, "expected bounded peak memory after 128 KiB body_parser upload")

	testing.expect_value(t, server_track.current_memory_allocated, 0)
	testing.expect_value(t, len(server_track.bad_free_array), 0)
}

@(test)
test_streaming_response_bounded_memory :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)

	STREAM_SIZE      :: 2 * mem.Megabyte
	CHUNK_SIZE       :: 4 * mem.Kilobyte
	BURST_CHUNKS     :: 4
	BURST_CHUNK_SIZE :: 1024

	server_track: mem.Tracking_Allocator
	test_tracking_init(&server_track)
	defer mem.tracking_allocator_destroy(&server_track)

	Server_Peak_Check :: struct {
		track:                ^mem.Tracking_Allocator,
		peak_seq:             i64,
		peak_burst:           i64,
		seq_zero_tx_growth:   bool,
		burst_zero_tx_growth: bool,
		burst_saw_multi:      bool,
	}
	srv_check := Server_Peak_Check{track = &server_track}

	r: http.Router
	defer http.router_destroy(r)

	// 1. Sequential send_chunk streaming (depth=1, reusing one 4 KiB buffer and inline_hdr).
	Seq_State :: struct {
		buf:         [CHUNK_SIZE]byte,
		pos:         int,
		chunks:      int,
		tx_tail_1:   rawptr,
		tx_offset_1: int,
		chk:         ^Server_Peak_Check,
	}
	http.route_get(&r, "/seq", http.handler(&srv_check, proc(user_data: rawptr, ctx: ^http.Ctx) {
		chk := (^Server_Peak_Check)(user_data)
		if _, err := http.context_add(ctx, Seq_State{chk = chk}); err != nil {
			ctx.res.status = .Internal_Server_Error
			http.respond(ctx)
			return
		}

		send_next :: proc(ctx: ^http.Ctx, err: http.Send_Error) {
			if err != nil || ctx.res._state == .Error { return }
			c  := http._connection_of_context(ctx)
			st := http.context_get(ctx, Seq_State)
			if st.pos >= STREAM_SIZE {
				st.chk.peak_seq = st.chk.track.peak_memory_allocated
				st.chk.seq_zero_tx_growth =
					st.tx_tail_1 != nil &&
					rawptr(c.transaction_arena.tail) == st.tx_tail_1 &&
					c.transaction_arena.tail.offset == st.tx_offset_1
				http.respond(ctx)
				return
			}
			n := min(len(st.buf), STREAM_SIZE - st.pos)
			write_test_pattern(st.buf[:n], st.pos)
			st.pos    += n
			st.chunks += 1
			http.send_chunk(ctx, {st.buf[:n]}, send_next)
			if st.chunks == 1 && c.transaction_arena.tail != nil {
				st.tx_tail_1   = c.transaction_arena.tail
				st.tx_offset_1 = c.transaction_arena.tail.offset
			}
		}

		send_next(ctx, nil)
	}))

	// 2. Bursty send_chunk streaming (4 x 1 KiB chunks per burst, draining to _sends == 0 between bursts).
	Burst_State :: struct {
		bufs:        [BURST_CHUNKS][BURST_CHUNK_SIZE]byte,
		pos:         int,
		bursts:      int,
		tx_tail_1:   rawptr,
		tx_offset_1: int,
		chk:         ^Server_Peak_Check,
	}
	http.route_get(&r, "/burst", http.handler(&srv_check, proc(user_data: rawptr, ctx: ^http.Ctx) {
		chk := (^Server_Peak_Check)(user_data)
		if _, err := http.context_add(ctx, Burst_State{chk = chk}); err != nil {
			ctx.res.status = .Internal_Server_Error
			http.respond(ctx)
			return
		}

		send_burst :: proc(ctx: ^http.Ctx) {
			if ctx.res._state == .Error { return }
			c  := http._connection_of_context(ctx)
			st := http.context_get(ctx, Burst_State)
			if st.pos >= STREAM_SIZE {
				st.chk.peak_burst = st.chk.track.peak_memory_allocated
				st.chk.burst_zero_tx_growth =
					st.tx_tail_1 != nil &&
					rawptr(c.transaction_arena.tail) == st.tx_tail_1 &&
					c.transaction_arena.tail.offset == st.tx_offset_1
				http.respond(ctx)
				return
			}

			st.bursts += 1
			for i in 0..<BURST_CHUNKS {
				if st.pos >= STREAM_SIZE { break }
				n := min(len(st.bufs[i]), STREAM_SIZE - st.pos)
				write_test_pattern(st.bufs[i][:n], st.pos)
				st.pos += n
				if ctx.res._sends > 0 {
					st.chk.burst_saw_multi = true
				}
				http.send_chunk(ctx, {st.bufs[i][:n]}, on_burst_part)
			}
			if st.bursts == 1 && c.transaction_arena.tail != nil {
				st.tx_tail_1   = c.transaction_arena.tail
				st.tx_offset_1 = c.transaction_arena.tail.offset
			}
		}

		on_burst_part :: proc(ctx: ^http.Ctx, err: http.Send_Error) {
			if err != nil || ctx.res._state == .Error || ctx.res._sends > 0 { return }
			send_burst(ctx)
		}

		send_burst(ctx)
	}))

	http.route_get(&r, "/after", proc(ctx: ^http.Ctx) {
		http.respond_plain(ctx, "still-alive")
	})

	ts: Test_Server
	port, ok := start_test_server(
		t,
		&ts,
		{response_limits = http.NO_LIMITS, handlers = {http.router(&r)}},
		allocator = mem.tracking_allocator(&server_track),
	)
	if !ok { return }
	defer stop_test_server(t, &ts)

	handle := curl.easy_init()
	if !testing.expect(t, handle != nil, "curl.easy_init failed") { return }
	defer curl.easy_cleanup(handle)

	do_req :: proc(handle: ^curl.CURL, port: int, path: string, out: ^Stream_Hash_Result) {
		out.hash = FNV1A_OFFSET
		url := fmt.ctprintf("http://127.0.0.1:%d%s", port, path)
		out.setopt_ok =
			curl.easy_setopt(handle, .HTTPGET, c.long(1)) == .E_OK &&
			curl.easy_setopt(handle, .URL, url) == .E_OK &&
			curl.easy_setopt(handle, .WRITEFUNCTION, curl_write_hash) == .E_OK &&
			curl.easy_setopt(handle, .WRITEDATA, out) == .E_OK
		if !out.setopt_ok { return }
		out.perform_err = curl.easy_perform(handle)
		out.getinfo_err = curl.easy_getinfo(handle, .RESPONSE_CODE, &out.status)
	}

	seq, burst, after: Stream_Hash_Result
	do_req(handle, port, "/seq",   &seq)
	do_req(handle, port, "/burst", &burst)
	do_req(handle, port, "/after", &after)

	stop_test_server(t, &ts)

	expected_hash := expected_pattern_hash(STREAM_SIZE)
	expect_stream_hash(t, "seq",   &seq,   STREAM_SIZE, expected_hash)
	expect_stream_hash(t, "burst", &burst, STREAM_SIZE, expected_hash)

	testing.expect_value(t, after.perform_err, curl.code.E_OK)
	testing.expect_value(t, after.status, c.long(200))
	testing.expect_value(t, string(after.small_buf[:after.small_len]), "still-alive")

	testing.expect(t, srv_check.seq_zero_tx_growth, "expected zero transaction_arena growth after first sequential chunk")
	testing.expect(t, srv_check.burst_saw_multi, "expected bursty send_chunk to have overlapping sends in flight")
	testing.expect(t, srv_check.burst_zero_tx_growth, "expected zero transaction_arena growth after first drained burst")
	testing.expect(t, srv_check.peak_seq > 0 && srv_check.peak_seq < 256 * mem.Kilobyte, "expected O(1) bounded peak memory during 2 MiB sequential send_chunk")
	testing.expect(t, srv_check.peak_burst > 0 && srv_check.peak_burst < 256 * mem.Kilobyte, "expected O(max_burst) bounded peak memory during 2 MiB bursty send_chunk")
	testing.expect(t, server_track.peak_memory_allocated < 256 * mem.Kilobyte, "expected O(1) bounded overall server peak memory across all 2 MiB streams")

	testing.expect_value(t, server_track.current_memory_allocated, 0)
	testing.expect_value(t, len(server_track.bad_free_array), 0)
}

@(test)
test_streaming_body_backpressure_zero_copy :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)

	// Large enough that even if the server coalesces recvs into full ~256 KiB scanner
	// buffers (which used to make the steady-chunk count flaky on slower CI machines),
	// there are still plenty of chunks after the buffer has stopped growing.
	STREAM_SIZE :: 4 * mem.Megabyte

	server_track: mem.Tracking_Allocator
	test_tracking_init(&server_track)
	defer mem.tracking_allocator_destroy(&server_track)

	Echo_Stats :: struct {
		track:                    ^mem.Tracking_Allocator,
		cl_pauses:                int,
		chunked_pauses:           int,
		cl_steady_chunks:         int,
		chunked_steady:           int,
		cl_unexpected_alloc:      bool,
		chunked_unexpected_alloc: bool,
	}
	stats := Echo_Stats{track = &server_track}

	Echo_Kind :: enum {
		Content_Length,
		Chunked,
	}
	Echo_Req :: struct {
		stats:      ^Echo_Stats,
		kind:       Echo_Kind,
		chunks:     int,
		prev_buf:   int,
		prev_alloc: i64,
	}

	handle_echo :: proc(ctx: ^http.Ctx, stats: ^Echo_Stats, kind: Echo_Kind) {
		if _, err := http.context_add(ctx, Echo_Req{stats = stats, kind = kind}); err != nil {
			ctx.res.status = .Internal_Server_Error
			http.respond(ctx)
			return
		}

		on_echo_sent :: proc(ctx: ^http.Ctx, err: http.Send_Error) {
			if err != nil || ctx.res._state == .Error { return }
			http.body_resume(ctx)
		}

		http.body(ctx, proc(ctx: ^http.Ctx, body: []byte, is_partial: bool) {
			c  := http._connection_of_context(ctx)
			er := http.context_get(ctx, Echo_Req)
			st := er.stats

			if !is_partial {
				if er.chunks >= 2 && st.track.total_memory_allocated != er.prev_alloc {
					switch er.kind {
					case .Content_Length: st.cl_unexpected_alloc = true
					case .Chunked:        st.chunked_unexpected_alloc = true
					}
				}
				http.respond(ctx)
				return
			}

			er.chunks += 1
			cur_buf   := len(c.scanner.buf)
			cur_alloc := st.track.total_memory_allocated
			if er.chunks >= 2 && cur_buf == er.prev_buf {
				if cur_alloc != er.prev_alloc {
					switch er.kind {
					case .Content_Length: st.cl_unexpected_alloc = true
					case .Chunked:        st.chunked_unexpected_alloc = true
					}
				}
				switch er.kind {
				case .Content_Length: st.cl_steady_chunks += 1
				case .Chunked:        st.chunked_steady += 1
				}
			}
			er.prev_buf = cur_buf

			http.body_pause(ctx)
			switch er.kind {
			case .Content_Length: st.cl_pauses += 1
			case .Chunked:        st.chunked_pauses += 1
			}
			// Zero-copy pass of `retain = false` scanner slice directly into async `send_chunk`.
			http.send_chunk(ctx, {body}, on_echo_sent)
			er.prev_alloc = st.track.total_memory_allocated
		}, retain = false)
	}

	r: http.Router
	defer http.router_destroy(r)

	http.route_post(&r, "/echo-cl", http.handler(&stats, proc(user_data: rawptr, ctx: ^http.Ctx) {
		handle_echo(ctx, (^Echo_Stats)(user_data), .Content_Length)
	}))
	http.route_post(&r, "/echo-chunked", http.handler(&stats, proc(user_data: rawptr, ctx: ^http.Ctx) {
		handle_echo(ctx, (^Echo_Stats)(user_data), .Chunked)
	}))
	http.route_get(&r, "/after", proc(ctx: ^http.Ctx) {
		http.respond_plain(ctx, "still-alive")
	})

	Upload_State :: struct {
		sent:  int,
		total: int,
	}

	ts: Test_Server
	port, ok := start_test_server(
		t,
		&ts,
		{body_limits = http.NO_LIMITS, response_limits = http.NO_LIMITS, handlers = {http.router(&r)}},
		allocator = mem.tracking_allocator(&server_track),
	)
	if !ok { return }
	defer stop_test_server(t, &ts)

	handle := curl.easy_init()
	if !testing.expect(t, handle != nil, "curl.easy_init failed") { return }
	defer curl.easy_cleanup(handle)

	read_pattern :: proc "c" (ptr: [^]byte, size: c.size_t, nmemb: c.size_t, userdata: rawptr) -> c.size_t {
		st := (^Upload_State)(userdata)
		if st.sent >= st.total { return 0 }
		max_n := min(int(size) * int(nmemb), 16 * 1024)
		n := min(max_n, st.total - st.sent)
		for i in 0..<n {
			ptr[i] = u8(((st.sent + i) * 31 + 7) & 0xFF)
		}
		st.sent += n
		return c.size_t(n)
	}

	cl, chunked, after: Stream_Hash_Result

	// NOTE(Jeroen): 1. POST /echo-cl with Content-Length: 8 MiB.
	{
		up := Upload_State{total = STREAM_SIZE}
		cl.hash = FNV1A_OFFSET
		hdrs := curl.slist_append(nil, "Expect:")
		defer curl.slist_free_all(hdrs)
		url := fmt.ctprintf("http://127.0.0.1:%d/echo-cl", port)
		cl.setopt_ok =
			curl.easy_setopt(handle, .URL, url) == .E_OK &&
			curl.easy_setopt(handle, .POST, c.long(1)) == .E_OK &&
			curl.easy_setopt(handle, .POSTFIELDSIZE, c.long(STREAM_SIZE)) == .E_OK &&
			curl.easy_setopt(handle, .HTTPHEADER, hdrs) == .E_OK &&
			curl.easy_setopt(handle, .READFUNCTION, read_pattern) == .E_OK &&
			curl.easy_setopt(handle, .READDATA, &up) == .E_OK &&
			curl.easy_setopt(handle, .WRITEFUNCTION, curl_write_hash) == .E_OK &&
			curl.easy_setopt(handle, .WRITEDATA, &cl) == .E_OK
		if cl.setopt_ok {
			cl.perform_err = curl.easy_perform(handle)
			cl.getinfo_err = curl.easy_getinfo(handle, .RESPONSE_CODE, &cl.status)
		}
	}

	// NOTE(Jeroen): 2. POST /echo-chunked with Transfer-Encoding: chunked (8 MiB).
	{
		up := Upload_State{total = STREAM_SIZE}
		chunked.hash = FNV1A_OFFSET
		hdrs := curl.slist_append(nil, "Transfer-Encoding: chunked")
		hdrs = curl.slist_append(hdrs, "Expect:")
		defer curl.slist_free_all(hdrs)
		url := fmt.ctprintf("http://127.0.0.1:%d/echo-chunked", port)
		chunked.setopt_ok =
			curl.easy_setopt(handle, .URL, url) == .E_OK &&
			curl.easy_setopt(handle, .POST, c.long(1)) == .E_OK &&
			curl.easy_setopt(handle, .POSTFIELDSIZE, c.long(-1)) == .E_OK &&
			curl.easy_setopt(handle, .HTTPHEADER, hdrs) == .E_OK &&
			curl.easy_setopt(handle, .READFUNCTION, read_pattern) == .E_OK &&
			curl.easy_setopt(handle, .READDATA, &up) == .E_OK &&
			curl.easy_setopt(handle, .WRITEFUNCTION, curl_write_hash) == .E_OK &&
			curl.easy_setopt(handle, .WRITEDATA, &chunked) == .E_OK
		if chunked.setopt_ok {
			chunked.perform_err = curl.easy_perform(handle)
			chunked.getinfo_err = curl.easy_getinfo(handle, .RESPONSE_CODE, &chunked.status)
		}
	}

	// 3. GET /after verifying server stays healthy.
	{
		curl.easy_reset(handle)
		after.hash = FNV1A_OFFSET
		url := fmt.ctprintf("http://127.0.0.1:%d/after", port)
		after.setopt_ok =
			curl.easy_setopt(handle, .URL, url) == .E_OK &&
			curl.easy_setopt(handle, .HTTPGET, c.long(1)) == .E_OK &&
			curl.easy_setopt(handle, .WRITEFUNCTION, curl_write_hash) == .E_OK &&
			curl.easy_setopt(handle, .WRITEDATA, &after) == .E_OK
		if after.setopt_ok {
			after.perform_err = curl.easy_perform(handle)
			after.getinfo_err = curl.easy_getinfo(handle, .RESPONSE_CODE, &after.status)
		}
	}

	stop_test_server(t, &ts)

	expected_hash := expected_pattern_hash(STREAM_SIZE)
	expect_stream_hash(t, "echo-cl",      &cl,      STREAM_SIZE, expected_hash)
	expect_stream_hash(t, "echo-chunked", &chunked, STREAM_SIZE, expected_hash)

	testing.expect(t, after.setopt_ok, "after: setopt failed")
	testing.expectf(t, after.perform_err == .E_OK, "after: curl failed: %s", curl.easy_strerror(after.perform_err))
	testing.expect_value(t, after.status, c.long(200))
	testing.expect_value(t, string(after.small_buf[:after.small_len]), "still-alive")

	testing.expect(t, stats.cl_pauses > 10, "expected Content-Length echo to pause across many chunks")
	testing.expect(t, stats.chunked_pauses > 10, "expected chunked echo to pause across many chunks")
	testing.expectf(t, stats.cl_steady_chunks > 10, "expected many steady Content-Length chunks, got %d", stats.cl_steady_chunks)
	testing.expect(t, !stats.cl_unexpected_alloc, "expected zero per-chunk allocations during paused Content-Length echo")
	testing.expectf(t, stats.chunked_steady > 10, "expected many steady chunked chunks, got %d", stats.chunked_steady)
	testing.expect(t, !stats.chunked_unexpected_alloc, "expected zero per-chunk allocations during paused chunked echo")
	testing.expectf(t, server_track.peak_memory_allocated < 768 * mem.Kilobyte, "expected O(1) bounded peak server memory across paused zero-copy echoes, got %d bytes", server_track.peak_memory_allocated)

	testing.expect_value(t, server_track.current_memory_allocated, 0)
	testing.expect_value(t, len(server_track.bad_free_array), 0)
}

@(test)
test_send_queue_and_large_slow_responses :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)

	PAYLOAD_SIZE :: 6 * mem.Megabyte
	CHUNK_SIZE   :: 128 * mem.Kilobyte
	NUM_CHUNKS   :: PAYLOAD_SIZE / CHUNK_SIZE

	payload := make([]byte, PAYLOAD_SIZE, context.allocator)
	defer delete(payload)
	write_test_pattern(payload, 0)

	tmp_dir, _ := os.temp_dir(context.temp_allocator)
	file_path, _ := os.join_path({tmp_dir, "odin-http-large-slow-test.bin"}, context.temp_allocator)
	write_err := os.write_entire_file(file_path, payload)
	if !testing.expect_value(t, write_err, nil) {
		return
	}
	defer _ = os.remove(file_path)

	Route_State :: struct {
		payload:      []byte,
		file_path:    string,
		stall_done:   sync.Sema,
		stall_err:    http.Send_Error,
		stall_budget: time.Duration,
	}
	rs := Route_State{
		payload   = payload,
		file_path = file_path,
	}

	r: http.Router
	defer http.router_destroy(r)

	// Overlapping send_chunk burst + respond() without waiting for on_sent.
	// Shrink SO_SNDBUF to force real short writes and backpressure even on loopback.
	http.route_get(&r, "/burst-chunked", http.handler(&rs, proc(ud: rawptr, ctx: ^http.Ctx) {
		_ = net.set_option(http._connection_of_context(ctx).socket, .Send_Buffer_Size, 64 * 1024)
		s := (^Route_State)(ud)
		for i in 0..<NUM_CHUNKS {
			off := i * CHUNK_SIZE
			http.send_chunk(ctx, {s.payload[off:off+CHUNK_SIZE]})
		}
		http.respond(ctx)
	}))

	// Large single respond_bytes transfer.
	http.route_get(&r, "/large-bytes", http.handler(&rs, proc(ud: rawptr, ctx: ^http.Ctx) {
		_ = net.set_option(http._connection_of_context(ctx).socket, .Send_Buffer_Size, 64 * 1024)
		s := (^Route_State)(ud)
		http.respond_bytes(ctx, s.payload)
	}))

	// Large send_file (respond_file_path overlaps send_heading + sendfile).
	http.route_get(&r, "/large-file", http.handler(&rs, proc(ud: rawptr, ctx: ^http.Ctx) {
		_ = net.set_option(http._connection_of_context(ctx).socket, .Send_Buffer_Size, 64 * 1024)
		s := (^Route_State)(ud)
		http.respond_file_path(ctx, s.file_path)
	}))

	// 48 MiB queued send_file stream (exceeds even Linux's 32 MiB loopback tcp_rmem) to test stall timeout.
	STALL_REPEATS :: 8
	http.route_get(&r, "/stall-file", http.handler(&rs, proc(ud: rawptr, ctx: ^http.Ctx) {
		_ = net.set_option(http._connection_of_context(ctx).socket, .Send_Buffer_Size, 64 * 1024)
		s := (^Route_State)(ud)
		http.response_defer(ctx, s, proc(ctx: ^http.Ctx, s: ^Route_State) {
			s.stall_budget = http._connection_of_context(ctx).res.budget.timeout
			sync.sema_post(&s.stall_done)
		})
		f, err := os.open(s.file_path, {.Read, .Non_Blocking})
		if err != nil {
			ctx.res.status = .Internal_Server_Error
			http.respond(ctx)
			return
		}
		handle, aerr := nbio.associate_handle(os.fd(f))
		if aerr != nil {
			os.close(f)
			ctx.res.status = .Internal_Server_Error
			http.respond(ctx)
			return
		}
		http.response_defer(ctx, f, proc(_: ^http.Ctx, f: ^os.File) { os.close(f) })
		if _, cerr := http.context_add(ctx, s); cerr != nil {
			ctx.res.status = .Internal_Server_Error
			http.respond(ctx)
			return
		}
		http.set_content_length_header(ctx, PAYLOAD_SIZE * STALL_REPEATS)
		for i in 0..<STALL_REPEATS {
			on_sent: http.Send_Callback
			if i == STALL_REPEATS - 1 {
				on_sent = proc(ctx: ^http.Ctx, err: http.Send_Error) {
					http.context_get(ctx, ^Route_State)^.stall_err = err
				}
			}
			http.send_file(ctx, handle, 0, PAYLOAD_SIZE, on_sent)
		}
		http.respond(ctx)
	}))

	// Tight 500ms response min timeout so any response taking >500ms would fail unless
	// incremental budget/deadline refreshes work properly.
	ts: Test_Server
	port, ok := start_test_server(t, &ts, {
		thread_count = 1,
		response_limits = {
			min      = 500 * time.Millisecond,
			min_rate = 64 * mem.Kilobyte,
			rate_add = time.Second,
		},
		handlers = {http.router(&r)},
	})
	if !ok { return }
	defer stop_test_server(t, &ts)

	Throttled_Result :: struct {
		using base:     Stream_Hash_Result,
		since_sleep:    int,
		sleep_interval: int,
		sleep_dur:      time.Duration,
	}

	curl_write_throttled :: proc "c" (contents: [^]byte, size: c.size_t, nmemb: c.size_t, userp: rawptr) -> c.size_t {
		r := (^Throttled_Result)(userp)
		n := curl_write_hash(contents, size, nmemb, &r.base)
		r.since_sleep += int(n)
		if r.sleep_interval > 0 && r.since_sleep >= r.sleep_interval {
			r.since_sleep = 0
			time.sleep(r.sleep_dur)
		}
		return n
	}

	handle := curl.easy_init()
	if !testing.expect(t, handle != nil, "curl.easy_init failed") { return }
	defer curl.easy_cleanup(handle)

	expected_hash := expected_pattern_hash(PAYLOAD_SIZE)

	// 1-3. Throttled (>500ms min timeout) transfers succeed for overlapping send_chunk burst,
	// large respond_bytes, and large respond_file_path.
	for route in ([3]string{"burst-chunked", "large-bytes", "large-file"}) {
		curl.easy_reset(handle)
		res := Throttled_Result{
			base           = {hash = FNV1A_OFFSET},
			sleep_interval = 128 * mem.Kilobyte,
			sleep_dur      = 15 * time.Millisecond,
		}
		url := fmt.ctprintf("http://127.0.0.1:%d/%s", port, route)
		start := time.now()
		res.setopt_ok =
			curl.easy_setopt(handle, .URL, url) == .E_OK &&
			curl.easy_setopt(handle, .HTTPGET, c.long(1)) == .E_OK &&
			curl.easy_setopt(handle, .WRITEFUNCTION, curl_write_throttled) == .E_OK &&
			curl.easy_setopt(handle, .WRITEDATA, &res) == .E_OK
		if res.setopt_ok {
			res.perform_err = curl.easy_perform(handle)
			res.getinfo_err = curl.easy_getinfo(handle, .RESPONSE_CODE, &res.status)
		}
		elapsed := time.since(start)
		expect_stream_hash(t, route, &res.base, PAYLOAD_SIZE, expected_hash)
		testing.expectf(t, elapsed > 550 * time.Millisecond, "expected throttled %s to exceed 500ms min timeout, took %v", route, elapsed)
	}

	// 4. Stalled client on /stall-file is disconnected shortly after the 500ms min timeout (no credit hoarding).
	// Skipped on Windows: loopback TransmitFile buffers >128 MiB in AFD even with small SO_SNDBUF/SO_RCVBUF.
	when ODIN_OS != .Windows {
		sock, derr := net.dial_tcp(net.Endpoint{net.IP4_Loopback, port})
		if testing.expect_value(t, derr, nil) {
			defer net.close(sock)
			_ = net.set_option(sock, .Receive_Buffer_Size, 32 * 1024)
			_ = net.set_option(sock, .Receive_Timeout, 2 * time.Second)

			req := transmute([]byte)string("GET /stall-file HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
			_, serr := test_send_tcp(sock, req)
			testing.expect_value(t, serr, nil)

			// Read one small buffer, then stall completely until the server times out and tears down the response.
			buf: [4096]byte
			rn, rerr := test_recv_tcp(sock, buf[:])
			testing.expect(t, rerr == nil && rn > 0, "expected initial response bytes before stall")
			testing.expect(t, strings.has_prefix(string(buf[:rn]), "HTTP/1.1 200 OK\r\n"), "expected 200 OK from /stall-file")

			timed_out := sync.sema_wait_with_timeout(&rs.stall_done, 5 * time.Second)
			testing.expect(t, timed_out, "expected stalled /stall-file client to be disconnected by server timeout")
			if timed_out {
				testing.expect_value(t, rs.stall_err, http.Send_Error(nbio.TCP_Send_Error.Timeout))
				testing.expectf(t, rs.stall_budget <= 500 * time.Millisecond, "expected response budget timeout to stay capped at 500ms (no credit hoarding), got %v", rs.stall_budget)

				// Drain whatever remained in kernel buffers and verify connection was cut short of full 48 MiB.
				total := rn
				for {
					n, err := test_recv_tcp(sock, buf[:])
					if n > 0 { total += n }
					if n == 0 || err != nil { break }
				}
				testing.expectf(t, total < PAYLOAD_SIZE * STALL_REPEATS, "expected stalled client to be cut off before full %d bytes, got %d", PAYLOAD_SIZE * STALL_REPEATS, total)
			}
		}
	}
}
