package test_core_http_server

import "core:encoding/json"
import "core:mem"
import "core:nbio"
import "core:strings"
import "core:testing"
import "core:time"

import http "core:http/server"

@(test)
test_resolve_dir_path_and_respond_file_content :: proc(t: ^testing.T) {
	env: Test_Env
	test_env_init(&env, with_connections = true)
	defer test_env_destroy(&env)

	// 1. Valid path resolutions.
	{
		c := test_conn_push(t, &env)
		defer http._connection_destroy(c)
		tx_alloc := http.transaction_allocator(c)

		Valid_Case :: struct {
			target:   string,
			path:     string,
			expected: string,
			redirect: bool,
		}
		valid := []Valid_Case{
			{"public",   "/js/app.js",       "public/js/app.js",       false},
			{"./public", "/js/app.js",       "public/js/app.js",       false},
			{"public",   "/hello world.txt", "public/hello world.txt", false},
			{"public",   "",                 "",                       true},
			{"public",   "/",                "public/index.html",      false},
			{"public",   "/sub/",            "public/sub/index.html",  false},
			{"public",   "/about.html",      "public/about.html",      false},
			{".",        "/README.md",       "README.md",              false},
			{"",         "/sub/file.txt",    "sub/file.txt",           false},
			{"/",        "/foo",             "/foo",                   false},
			{"/",        "/",                "/index.html",            false},
		}
		for tc in valid {
			resolved, redirect, ok, err := http._resolve_dir_path(tc.target, tc.path, tx_alloc)
			testing.expect_value(t, err, nil)
			testing.expectf(t, ok, "expected _resolve_dir_path(%q, %q) to succeed", tc.target, tc.path)
			testing.expect_value(t, redirect, tc.redirect)
			testing.expect_value(t, resolved, tc.expected)
		}

		// 2. Rejected traversal / malformed paths.
		invalid := [][2]string{
			{"public", "/../secret"},
			{"public", "/a/../b.txt"},
			{"public", "/sub/."},
			{"public", "/sub/a/.."},
			{"public", "/a/../../secret"},
			{"public", "//a.txt"},
			{"public", "/sub//"},
			{"public", "/a\\b"},
			{"public", "/a\x00.txt"},
			{"public", "/a\n.txt"},
			{"public", "/a\x7f.txt"},
			{"public", "/C:/win"},
			{"public", "no-leading-slash"},
		}
		for tc in invalid {
			resolved, _, ok, err := http._resolve_dir_path(tc[0], tc[1], tx_alloc)
			testing.expect_value(t, err, nil)
			testing.expectf(t, !ok, "expected _resolve_dir_path(%q, %q) to fail, got %q", tc[0], tc[1], resolved)
		}

		// OOM in _resolve_dir_path reports an allocator error rather than an invalid path or empty string.
		fa := Test_Fail_Allocator{backing = tx_alloc, fail = true}
		_, _, oom_ok, oom_err := http._resolve_dir_path("public", "/index.html", test_fail_allocator(&fa))
		testing.expect(t, !oom_ok, "expected _resolve_dir_path to fail on OOM")
		testing.expect_value(t, oom_err, mem.Allocator_Error.Out_Of_Memory)
	}

	// 3. respond_file_content sets Content-Type from extension when unset.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		http.respond_file_content(&c.ctx, "assets/data.json", transmute([]byte)string(`{"ok":true}`))
		testing.expect(t, strings.contains(string(c.res._buf[:]), "Content-Type: application/json\r\n"), "expected Content-Type: application/json")
	}

	// 4. respond_file_content preserves existing Content-Type.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		http.set_header(&c.ctx, "Content-Type", "application/vnd.custom+json")
		http.respond_file_content(&c.ctx, "assets/data.json", transmute([]byte)string(`{}`))
		ct, has_ct := http.headers_get(c.res.headers, "content-type")
		testing.expect(t, has_ct)
		testing.expect_value(t, ct, "application/vnd.custom+json")
		testing.expect(t, strings.contains(string(c.res._buf[:]), "Content-Type: application/vnd.custom+json\r\n"), "expected custom Content-Type in heading")
	}

	// 5. respond_file_content omits Content-Type when extension is unknown.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		http.respond_file_content(&c.ctx, "LICENSE", transmute([]byte)string("MIT"))
		_, has_ct := http.headers_get(c.res.headers, "content-type")
		testing.expect(t, !has_ct)
		testing.expect(t, !strings.contains(string(c.res._buf[:]), "Content-Type:"), "unexpected Content-Type in heading")
	}
}

@(test)
test_respond_helpers_and_send_chunk :: proc(t: ^testing.T) {
	env: Test_Env
	test_env_init(&env, with_connections = true)
	defer test_env_destroy(&env)

	// 1. respond_plain sets Content-Type: text/plain; charset=utf-8 and Content-Length without allocating res.headers, and coalesces small body.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		http.respond_plain(&c.ctx, "hello world")
		testing.expect_value(t, http.response_content_type(&c.ctx) or_else "", "text/plain; charset=utf-8")
		cl, has_cl := http.response_content_length(&c.ctx)
		testing.expect(t, has_cl && cl == 11, "expected response_content_length == 11")
		testing.expect_value(t, http.headers_len(c.res.headers), 0)
		wire := string(c.res._buf[:])
		testing.expect(t, strings.contains(wire, "Content-Type: text/plain; charset=utf-8\r\n"), "expected Content-Type: text/plain; charset=utf-8")
		testing.expect(t, strings.contains(wire, "Content-Length: 11\r\n"), "expected Content-Length: 11")
		testing.expect(t, strings.has_suffix(wire, "\r\n\r\nhello world"), "expected small body coalesced into res._buf")
	}

	// 2. respond_html sets Content-Type: text/html; charset=utf-8 and preserves pre-set Content-Type.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		http.respond_html(&c.ctx, "<p>hi</p>")
		testing.expect_value(t, http.response_content_type(&c.ctx) or_else "", "text/html; charset=utf-8")
		cl, has_cl := http.response_content_length(&c.ctx)
		testing.expect(t, has_cl && cl == 9, "expected response_content_length == 9")
		testing.expect_value(t, http.headers_len(c.res.headers), 0)
		wire := string(c.res._buf[:])
		testing.expect(t, strings.contains(wire, "Content-Type: text/html; charset=utf-8\r\n"), "expected Content-Type: text/html; charset=utf-8")
		testing.expect(t, strings.contains(wire, "Content-Length: 9\r\n"), "expected Content-Length: 9")
	}
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		http.set_header(&c.ctx, "Content-Type", "application/xhtml+xml")
		http.respond_html(&c.ctx, "<p>hi</p>")
		ct, _ := http.headers_get(c.res.headers, "content-type")
		testing.expect_value(t, ct, "application/xhtml+xml")
		testing.expect(t, strings.contains(string(c.res._buf[:]), "Content-Type: application/xhtml+xml\r\n"), "expected pre-set Content-Type in heading")
	}

	// 3. respond_json sets Content-Type: application/json and Content-Length, preserves HEAD Content-Length without body.
	{
		Payload :: struct {
			name: string `json:"name"`,
			n:    int    `json:"n"`,
		}

		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)
		c.req.line.method = .Head

		err := http.respond_json(&c.ctx, Payload{name = "odin", n = 42})
		testing.expect_value(t, err, nil)
		testing.expect_value(t, http.response_content_type(&c.ctx) or_else "", "application/json")
		cl, has_cl := http.response_content_length(&c.ctx)
		testing.expect(t, has_cl && cl == 22, "expected response_content_length == 22")
		testing.expect_value(t, http.headers_len(c.res.headers), 0)
		wire := string(c.res._buf[:])
		testing.expect(t, strings.contains(wire, "Content-Type: application/json\r\n"), "expected Content-Type: application/json")
		testing.expect(t, strings.contains(wire, "Content-Length: 22\r\n"), "expected Content-Length: 22")
		testing.expect(t, strings.has_suffix(wire, "\r\n\r\n"), "expected HEAD response not to coalesce body")
	}

	// 4. respond_json returns error cleanly before touching headers or response buffer.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		bad := proc() {}
		err := http.respond_json(&c.ctx, bad)
		testing.expect_value(t, err, json.Marshal_Error(json.Marshal_Data_Error.Unsupported_Type))
		testing.expect(t, c.res._state == .Handling, "expected state to remain .Handling on marshal error")
		testing.expect_value(t, len(c.res._buf), 0)
		_, has_ct := http.headers_get(c.res.headers, "content-type")
		testing.expect(t, !has_ct)
	}

	// 5. _write_chunk_header formats hex length + CRLF cleanly.
	{
		buf: [20]byte
		testing.expect_value(t, string(http._write_chunk_header(buf[:], 1)),    "1\r\n")
		testing.expect_value(t, string(http._write_chunk_header(buf[:], 15)),   "f\r\n")
		testing.expect_value(t, string(http._write_chunk_header(buf[:], 255)),  "ff\r\n")
		testing.expect_value(t, string(http._write_chunk_header(buf[:], 4096)), "1000\r\n")
	}

	// 6. send_chunk sets Transfer-Encoding: chunked without Content-Length when writing headers.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		http.send_chunk(&c.ctx, {transmute([]byte)string("hi!")})
		te, has_te := http.headers_get(c.res.headers, "transfer-encoding")
		testing.expect(t, has_te)
		testing.expect_value(t, te, "chunked")
		testing.expect(t, strings.contains(string(c.res._buf[:]), "Transfer-Encoding: chunked\r\n"), "expected Transfer-Encoding: chunked")
		testing.expect(t, !strings.contains(string(c.res._buf[:]), "Content-Length:"), "unexpected Content-Length in chunked response")
	}

	// 7. set_content_length_header and set_header("Content-Length", ...) override in either order.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		http.set_content_length_header(&c.ctx, 10)
		http.set_header(&c.ctx, "Content-Length", "20")
		http._write_response_heading(&c.ctx)
		wire := string(c.res._buf[:])
		testing.expect(t, strings.contains(wire, "Content-Length: 20\r\n"), "expected set_header to override set_content_length_header")
		testing.expect(t, !strings.contains(wire, "Content-Length: 10\r\n"), "unexpected stale Content-Length: 10")
	}
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		http.set_header(&c.ctx, "Content-Length", "20")
		http.set_content_length_header(&c.ctx, 10)
		http._write_response_heading(&c.ctx)
		wire := string(c.res._buf[:])
		testing.expect(t, strings.contains(wire, "Content-Length: 10\r\n"), "expected set_content_length_header to override set_header")
		testing.expect(t, !strings.contains(wire, "Content-Length: 20\r\n"), "unexpected stale Content-Length: 20")
	}

	// 8. Large response bodies (> SMALL_BODY_COALESCE_LIMIT) are not coalesced into res._buf.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		big := make([]byte, http._SMALL_BODY_COALESCE_LIMIT + 1, http.transaction_allocator(c))
		for &b in big { b = 'x' }
		http.respond_bytes(&c.ctx, big)
		wire := string(c.res._buf[:])
		testing.expect(t, strings.contains(wire, "Content-Length: 1025\r\n"), "expected Content-Length: 1025")
		testing.expect(t, strings.has_suffix(wire, "\r\n\r\n"), "expected large body not to coalesce into res._buf")
	}
}

@(test)
test_constraint_bufs :: proc(t: ^testing.T) {
	backing: [128]byte

	Case :: struct {
		desc:  string,
		bufs:  [2][]byte,
		count: int,
		max:   int,
		want:  []int,
	}

	cases := [?]Case{
		{"single slice larger than max",      {backing[:100], nil},             1, 80, {80}},
		{"exact boundary drops second slice", {backing[:50], backing[50:100]},  2, 50, {50}},
		{"truncates into first slice",        {backing[:50], backing[50:100]},  2, 30, {30}},
		{"partial trim of second slice",      {backing[:50], backing[50:100]},  2, 70, {50, 20}},
		{"trailing nil slice dropped",        {backing[:100], nil},             2, 80, {80}},
		{"no-op when total <= max",           {backing[:40], backing[40:60]},   2, 60, {40, 20}},
	}

	for &tc in cases {
		out := http._constraint_bufs(tc.bufs[:tc.count], tc.max)
		testing.expectf(t, len(out) == len(tc.want), "%s: expected %d slices, got %d", tc.desc, len(tc.want), len(out))
		for i in 0 ..< min(len(out), len(tc.want)) {
			testing.expect_value(t, len(out[i]), tc.want[i])
		}
	}
}

@(test)
test_response_body_rules_limits_and_header_helpers :: proc(t: ^testing.T) {
	env: Test_Env
	test_env_init(&env, with_connections = true)
	defer test_env_destroy(&env)

	// 1. set_content_length_header(ctx, 0) sets explicit 0; length < 0 clears back to unset.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		http.set_content_length_header(&c.ctx, 50)
		cl1, ok1 := http.response_content_length(&c.ctx)
		testing.expect(t, ok1 && cl1 == 50)
		http.set_content_length_header(&c.ctx, 0)
		cl2, ok2 := http.response_content_length(&c.ctx)
		testing.expect(t, ok2 && cl2 == 0)
		http.set_content_length_header(&c.ctx, -1)
		_, ok2b := http.response_content_length(&c.ctx)
		testing.expect(t, !ok2b)

		http.set_header(&c.ctx, .Content_Length, "75")
		cl3, ok3 := http.response_content_length(&c.ctx)
		testing.expect(t, ok3 && cl3 == 75)
		http.set_content_length_header(&c.ctx, -1)
		_, ok4 := http.response_content_length(&c.ctx)
		testing.expect(t, !ok4)

		http.set_header(&c.ctx, .Content_Type, "application/custom")
		ct, ct_ok := http.response_content_type(&c.ctx)
		testing.expect(t, ct_ok && ct == "application/custom")
	}

	// 1b. Unframed send close-delimits (no Content-Length, Connection: close); empty respond emits Content-Length: 0;
	// HTTP/1.0 send_chunk writes raw close-delimited body without Transfer-Encoding or terminator.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		http.send(&c.ctx, {transmute([]byte)string("unframed")})
		wire := string(c.res._buf[:])
		testing.expect(t, !strings.contains(wire, "Content-Length:"), "expected unframed send to omit Content-Length")
		testing.expect(t, strings.contains(wire, "Connection: close\r\n"), "expected unframed send to emit Connection: close")
		testing.expect(t, strings.has_suffix(wire, "\r\n\r\nunframed"), "expected unframed body bytes")
	}
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)
		c.req.has_consumed_body = true

		http.respond(&c.ctx)
		wire := string(c.res._buf[:])
		testing.expect(t, strings.contains(wire, "Content-Length: 0\r\n"), "expected empty respond to emit Content-Length: 0")
		testing.expect(t, !strings.contains(wire, "Connection: close"), "expected empty respond to keep connection alive")
	}
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)
		c.req.line.version = {1, 0}

		http.send_chunk(&c.ctx, {transmute([]byte)string("raw10")})
		http.respond(&c.ctx)
		wire := string(c.res._buf[:])
		testing.expect(t, !strings.contains(wire, "Transfer-Encoding:"), "unexpected Transfer-Encoding on HTTP/1.0")
		testing.expect(t, !strings.contains(wire, "Content-Length:"), "unexpected Content-Length on HTTP/1.0 send_chunk")
		testing.expect(t, strings.contains(wire, "Connection: close\r\n"), "expected Connection: close on HTTP/1.0")
		testing.expect(t, strings.has_suffix(wire, "\r\n\r\nraw10"), "expected raw unframed body without chunked framing on HTTP/1.0")
	}
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)
		c.req.line.version = {1, 0}
		c.res._state = .Sending
		c.res.budget.max = -1

		Empty_Flag :: distinct ^bool
		empty_cb_called := false
		http.context_add(&c.ctx, Empty_Flag(&empty_cb_called))
		sends_before := c.res._sends
		http.send_chunk(&c.ctx, {{}}, proc(ctx: ^http.Ctx, err: http.Send_Error) {
			if err == nil {
				(^bool)(http.context_get(ctx, Empty_Flag)^)^ = true
			}
		})
		testing.expect(t, empty_cb_called, "expected empty HTTP/1.0 send_chunk to invoke on_sent")
		testing.expect_value(t, c.res._sends, sends_before)
	}

	// 2. 304 Not Modified omits Content-Length: 0; 204 No Content suppresses body & Transfer-Encoding: chunked.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		c.res.status = .Not_Modified
		http.respond(&c.ctx)
		wire := string(c.res._buf[:])
		testing.expect(t, strings.has_prefix(wire, "HTTP/1.1 304 Not Modified\r\n"), "expected 304 heading")
		testing.expect(t, !strings.contains(wire, "Content-Length:"), "unexpected Content-Length in 304 response")
	}
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		c.res.status = .No_Content
		http.respond_plain(&c.ctx, "ignored body")
		wire := string(c.res._buf[:])
		testing.expect(t, strings.has_suffix(wire, "\r\n\r\n"), "expected 204 not to write body bytes")
		testing.expect(t, !strings.contains(wire, "Content-Length:"), "unexpected Content-Length in 204 response")
	}
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		c.res.status = .No_Content
		http.send_chunk(&c.ctx, {transmute([]byte)string("ignored")})
		http.respond(&c.ctx)
		wire := string(c.res._buf[:])
		testing.expect(t, !strings.contains(wire, "Transfer-Encoding:"), "unexpected Transfer-Encoding in 204 response")
		testing.expect(t, strings.has_suffix(wire, "\r\n\r\n"), "expected no chunked terminator on 204")
	}

	// 3. _invalid_request clears prior handler Content-Length, Content-Type, and res.headers.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		c.res._content_type = u8(http.Mime_Type.Json) + 1
		http.set_content_length_header(&c.ctx, 999)
		http.set_header(&c.ctx, "X-Stale", "remove-me")
		http._invalid_request(c, .Bad_Request)
		wire := string(c.res._buf[:])
		testing.expect(t, strings.has_prefix(wire, "HTTP/1.1 400 Bad Request\r\n"), "expected 400 heading")
		testing.expect(t, strings.contains(wire, "Content-Length: 0\r\n"), "expected Content-Length: 0 on error response")
		testing.expect(t, strings.contains(wire, "Connection: close\r\n"), "expected Connection: close on error response")
		testing.expect(t, !strings.contains(wire, "999"), "unexpected stale Content-Length")
		testing.expect(t, !strings.contains(wire, "X-Stale"), "unexpected stale response header")
		testing.expect(t, !strings.contains(wire, "application/json"), "unexpected stale Content-Type")
	}

	// 4. _send_chunk_limit derives piece size from response timeout & min_rate (floored at 1 byte),
	// and disables chunking when no rate-extended timeout is active.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		// Unlimited timeout -> no chunking.
		testing.expect_value(t, http._send_chunk_limit(c, nbio.NO_TIMEOUT), max(int))

		// Fixed timeout with no min_rate -> no chunking.
		l_fixed := http.Limits{min = 10 * time.Second}
		c.res.budget.limits = &l_fixed
		testing.expect_value(t, http._send_chunk_limit(c, 10 * time.Second), max(int))

		// Low min_rate (500 B/s over 20s -> half = 5000 B) is not overstated by an artificial floor.
		l_low := http.Limits{min = 20 * time.Second, min_rate = 500, rate_add = time.Second}
		c.res.budget.limits = &l_low
		testing.expect_value(t, http._send_chunk_limit(c, 20 * time.Second), 5000)

		// Sub-byte target floors to 1 byte (never 0).
		testing.expect_value(t, http._send_chunk_limit(c, time.Millisecond), 1)

		// DEFAULT_SEND_LIMITS (4 KiB/s over 20s -> half = 40 KiB; over 2s -> half = 4 KiB).
		l_def := http.DEFAULT_SEND_LIMITS
		c.res.budget.limits = &l_def
		testing.expect_value(t, http._send_chunk_limit(c, 20 * time.Second), 40 * mem.Kilobyte)
		testing.expect_value(t, http._send_chunk_limit(c, 2 * time.Second), 4 * mem.Kilobyte)

		// High min_rate (10 MiB/s over 10s -> half = 50 MiB) scales proportionally without artificial cap.
		l_high := http.Limits{min = 10 * time.Second, min_rate = 10 * mem.Megabyte, rate_add = time.Second}
		c.res.budget.limits = &l_high
		testing.expect_value(t, http._send_chunk_limit(c, 10 * time.Second), 50 * mem.Megabyte)

		// Overflow guard returns max(int).
		l_huge := http.Limits{min = time.Hour, min_rate = max(int), rate_add = time.Nanosecond}
		c.res.budget.limits = &l_huge
		testing.expect_value(t, http._send_chunk_limit(c, time.Hour), max(int))
	}
}

@(test)
test_conditional_get_not_modified :: proc(t: ^testing.T) {
	env: Test_Env
	test_env_init(&env, with_connections = true)
	defer test_env_destroy(&env)

	payload := transmute([]byte)string("0123456789")
	lm_hdr  := "Wed, 21 Oct 2015 07:28:00 GMT"

	// 1. If-None-Match matching (exact strong, weak comparison, quoted comma, multi-header, '*').
	inm_match_cases := [?][2]string{
		{`"v1"`, `"v1"`},
		{`"v1"`, `W/"v1"`},
		{`W/"v1"`, `"v1"`},
		{`"a,b"`, `"nope", "a,b", W/"z"`},
		{`"v1"`, `"other"`}, // Second header added below will match.
		{`"v1"`, `*`},
		{"", `*`},
	}
	for tc, idx in inm_match_cases {
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		c.req.line = {method = .Get, target = "/f.txt", version = {1, 1}}
		if tc[0] != "" {
			http.set_header(&c.ctx, .ETag, tc[0])
		}
		http.set_header(&c.ctx, .Last_Modified, lm_hdr)
		http.headers_set(&c.req.headers, .If_None_Match, tc[1])
		if idx == 4 {
			http.headers_add(&c.req.headers, .If_None_Match, `"v1"`)
		}
		// Conditional GET must win over Range (RFC 9110 §13.2.2).
		http.headers_set(&c.req.headers, .Range, "bytes=0-3")

		http.respond_file_content(&c.ctx, "f.txt", payload)
		testing.expect_value(t, c.res.status, http.Status.Not_Modified)
		wire := string(c.res._buf[:])
		testing.expect(t, strings.has_prefix(wire, "HTTP/1.1 304 Not Modified\r\n"), "expected 304 heading")
		testing.expect(t, strings.has_suffix(wire, "\r\n\r\n"), "expected empty 304 body")
		testing.expect(t, !strings.contains(wire, "Content-Length:"), "unexpected Content-Length in 304")
		testing.expect(t, !strings.contains(wire, "Accept-Ranges:"), "unexpected Accept-Ranges in 304")
		testing.expect(t, !strings.contains(wire, "Content-Type:"), "unexpected Content-Type in 304")
		testing.expect(t, strings.contains(wire, "Last-Modified: Wed, 21 Oct 2015 07:28:00 GMT\r\n"), "expected Last-Modified preserved in 304")
		if tc[0] != "" {
			testing.expect(t, strings.contains(wire, "ETag:"), "expected ETag preserved in 304")
		}
	}

	// 2. Non-matching If-None-Match overrides matching If-Modified-Since (must send 200).
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		c.req.line = {method = .Get, target = "/f.txt", version = {1, 1}}
		http.set_header(&c.ctx, .ETag, `"v2"`)
		http.set_header(&c.ctx, .Last_Modified, lm_hdr)
		http.headers_set(&c.req.headers, .If_None_Match, `"v1"`)
		http.headers_set(&c.req.headers, .If_Modified_Since, "Thu, 22 Oct 2015 07:28:00 GMT")

		http.respond_file_content(&c.ctx, "f.txt", payload)
		testing.expect_value(t, c.res.status, http.Status.OK)
		testing.expect(t, strings.has_suffix(string(c.res._buf[:]), "\r\n\r\n0123456789"), "expected 200 body when If-None-Match mismatches despite If-Modified-Since")
	}

	// 3. If-Modified-Since matching (equal or newer -> 304; older or invalid -> 200).
	for ims in ([?]string{lm_hdr, "Wed, 21 Oct 2015 08:00:00 GMT"}) {
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		c.req.line = {method = .Head, target = "/f.txt", version = {1, 1}}
		http.set_header(&c.ctx, .Last_Modified, lm_hdr)
		http.headers_set(&c.req.headers, .If_Modified_Since, ims)

		http.respond_file_content(&c.ctx, "f.txt", payload)
		testing.expect_value(t, c.res.status, http.Status.Not_Modified)
	}
	for ims in ([?]string{"Wed, 21 Oct 2015 07:27:59 GMT", "not-a-valid-date"}) {
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		c.req.line = {method = .Get, target = "/f.txt", version = {1, 1}}
		http.set_header(&c.ctx, .Last_Modified, lm_hdr)
		http.headers_set(&c.req.headers, .If_Modified_Since, ims)

		http.respond_file_content(&c.ctx, "f.txt", payload)
		testing.expect_value(t, c.res.status, http.Status.OK)
		testing.expect(t, strings.has_suffix(string(c.res._buf[:]), "\r\n\r\n0123456789"), "expected 200 body for older/invalid If-Modified-Since")
	}

	// 4. Non-GET/HEAD method ignores conditional GET headers.
	{
		c := test_conn_push(t, &env, mock_handling = true)
		defer test_conn_destroy_pooled(c)

		c.req.line = {method = .Post, target = "/f.txt", version = {1, 1}}
		http.set_header(&c.ctx, .ETag, `"v1"`)
		http.headers_set(&c.req.headers, .If_None_Match, `"v1"`)

		http.respond_file_content(&c.ctx, "f.txt", payload)
		testing.expect_value(t, c.res.status, http.Status.OK)
		testing.expect(t, strings.has_suffix(string(c.res._buf[:]), "\r\n\r\n0123456789"), "expected 200 body for POST")
	}
}

@(test)
test_respond_header_oom_aborts_instead_of_sending_incomplete_response :: proc(t: ^testing.T) {
	payload := transmute([]byte)string("0123456789")

	// 1. OOM setting Content-Range on 206 Partial Content aborts instead of sending 206 without Content-Range.
	{
		fa := Test_Fail_Allocator{backing = context.allocator, fail = false}
		env: Test_Env
		test_env_init(&env, allocator = test_fail_allocator(&fa))
		defer test_env_destroy(&env)

		c: http.Connection
		test_conn_init(t, &c, &env, mock_send = true, init_budgets = false)
		defer test_conn_destroy(&c)

		c.req.line = {method = .Get, target = "/f.txt", version = {1, 1}}
		c.res.status = .OK
		c.res._sends = 1 // Keep connection alive so we can inspect aborted state.
		http.headers_set(&c.req.headers, .Range, "bytes=0-3")

		fa.fail = true
		for {
			if _, err := make([]byte, 32, http.transaction_allocator(&c)); err != nil {
				break
			}
		}

		http.respond_file_content(&c.ctx, "f.txt", payload)
		testing.expect_value(t, c.res._state, type_of(c.res._state).Error)
		testing.expect_value(t, len(c.res._buf), 0)
		c.res._sends = 0
	}

	// 2. OOM building/setting Location on 307 trailing-slash redirect aborts instead of sending 307 without Location.
	{
		fa := Test_Fail_Allocator{backing = context.allocator, fail = false}
		env: Test_Env
		test_env_init(&env, allocator = test_fail_allocator(&fa))
		defer test_env_destroy(&env)

		c: http.Connection
		test_conn_init(t, &c, &env, mock_send = true, init_budgets = false)
		defer test_conn_destroy(&c)

		c.req.line = {method = .Get, target = "/static", version = {1, 1}}
		c.res.status = .OK
		c.res._sends = 1

		fa.fail = true
		for {
			if _, err := make([]byte, 32, http.transaction_allocator(&c)); err != nil {
				break
			}
		}

		http.respond_dir(&c.ctx, "public", "")
		testing.expect_value(t, c.res._state, type_of(c.res._state).Error)
		testing.expect_value(t, len(c.res._buf), 0)
		c.res._sends = 0
	}
}
