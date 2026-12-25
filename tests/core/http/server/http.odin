package test_core_http_server

import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"

import http "core:http/server"

@(test)
test_request_line_and_header_parse_validation :: proc(t: ^testing.T) {
	// Valid request lines.
	{
		rl, err := http.request_line_parse("GET /path?a=1 HTTP/1.1")
		testing.expect_value(t, err, http.Request_Line_Error.None)
		testing.expect_value(t, rl.method, http.Method.Get)
		testing.expect_value(t, rl.target, "/path?a=1")
		testing.expect_value(t, rl.version, http.Version{1, 1})
	}
	{
		rl, err := http.request_line_parse("POST / HTTP/1.0")
		testing.expect_value(t, err, http.Request_Line_Error.None)
		testing.expect_value(t, rl.method, http.Method.Post)
		testing.expect_value(t, rl.target, "/")
		testing.expect_value(t, rl.version, http.Version{1, 0})
	}
	{
		rl, err := http.request_line_parse("GET /a%23b HTTP/1.1")
		testing.expect_value(t, err, http.Request_Line_Error.None)
		testing.expect_value(t, rl.target, "/a%23b")
	}
	{
		_, err := http.request_line_parse("BREW / HTTP/1.1")
		testing.expect_value(t, err, http.Request_Line_Error.Method_Not_Implemented)
	}
	{
		_, err := http.request_line_parse("BAD/METH / HTTP/1.1")
		testing.expect_value(t, err, http.Request_Line_Error.Invalid_Method)
	}
	{
		_, err := http.request_line_parse(" / HTTP/1.1")
		testing.expect_value(t, err, http.Request_Line_Error.Invalid_Method)
	}

	// Reject malformed request-targets (empty, whitespace, bare CR/LF, NUL, CTL, DEL, raw '#').
	bad_targets := []string{
		"GET  HTTP/1.1",
		"GET /a\rb HTTP/1.1",
		"GET /a\nb HTTP/1.1",
		"GET /a\x00b HTTP/1.1",
		"GET /a\tb HTTP/1.1",
		"GET /a\x07b HTTP/1.1",
		"GET /a\x7fb HTTP/1.1",
		"GET /a#b HTTP/1.1",
	}
	for raw in bad_targets {
		_, err := http.request_line_parse(raw)
		testing.expectf(t, err == .Invalid_Target, "expected .Invalid_Target for %q, got %v", raw, err)
	}

	// Reject non-digit or malformed HTTP versions.
	bad_versions := []string{
		"GET / HTTP/1",
		"GET / HTTP/1.\r",
		"GET / HTTP/a.1",
		"GET / HTTP/1.a",
		"GET / HTTP/1.",
		"GET / HTTP/1.12",
		"GET / HTTX/1.1",
		"GET / HTTP/1.1\n",
	}
	for raw in bad_versions {
		_, err := http.request_line_parse(raw)
		testing.expectf(t, err == .Invalid_Version_Format, "expected .Invalid_Version_Format for %q, got %v", raw, err)
	}

	// HTTP/1.2 parses cleanly and is treated as HTTP/1.1 by the server; HTTP/2.0 returns 505.
	{
		rl, err := http.request_line_parse("GET / HTTP/1.2")
		testing.expect_value(t, err, http.Request_Line_Error.None)
		testing.expect_value(t, rl.version, http.Version{1, 2})

		env: Test_Env
		test_env_init(&env, opts = {handlers = {proc(ctx: ^http.Ctx) {
			ctx.res.status = http.Status(599)
			http.respond(ctx)
		}}})
		defer test_env_destroy(&env)

		// HTTP/1.2 with Host succeeds and unlisted status 599 includes required trailing space.
		{
			c: http.Connection
			test_conn_init(t, &c, &env, payload = "GET / HTTP/1.2\r\nHost: localhost\r\n\r\n", mock_send = true)
			defer test_conn_destroy(&c)
			http.scan_line(&c.scanner, http._on_rline1)
			testing.expect_value(t, c.res.status, http.Status(599))
			testing.expect(t, strings.has_prefix(string(c.res._buf[:]), "HTTP/1.1 599 \r\n"), "expected 'HTTP/1.1 599 \\r\\n' status line")
		}

		// HTTP/1.2 without Host is rejected as 400 (same as HTTP/1.1).
		{
			c: http.Connection
			test_conn_init(t, &c, &env, payload = "GET / HTTP/1.2\r\n\r\n", mock_send = true)
			defer test_conn_destroy(&c)
			http.scan_line(&c.scanner, http._on_rline1)
			testing.expect_value(t, c.res.status, http.Status.Bad_Request)
		}

		// HTTP/2.0 returns 505 HTTP Version Not Supported.
		{
			c: http.Connection
			test_conn_init(t, &c, &env, payload = "GET / HTTP/2.0\r\nHost: localhost\r\n\r\n", mock_send = true)
			defer test_conn_destroy(&c)
			http.scan_line(&c.scanner, http._on_rline1)
			testing.expect_value(t, c.res.status, http.Status.HTTP_Version_Not_Supported)
		}
	}

	// Valid headers: OWS (' ' and '\t') trimmed at edges, internal HTAB and obs-text permitted.
	valid_headers := [][3]string{
		{"Host: example.com",  "Host",    "example.com"},
		{"X-Tab: \ta\tb \t",   "X-Tab",   "a\tb"},
		{"X-Empty: \t ",       "X-Empty", ""},
		{"X-Obs: caf\xc3\xa9", "X-Obs",   "caf\xc3\xa9"},
	}
	for tc in valid_headers {
		k, v, ok := http.header_parse(tc[0])
		testing.expectf(t, ok, "expected header_parse(%q) to succeed", tc[0])
		testing.expect_value(t, k, tc[1])
		testing.expect_value(t, v, tc[2])
	}

	// Invalid header names & values (non-token key, spaces around colon, CTLs, NUL, bare CR/LF).
	bad_headers := []string{
		": val",
		" Host: localhost",
		"Host : localhost",
		"Bad Key: val",
		"Bad\rKey: val",
		"Bad\x00Key: val",
		"X-Test: a\rb",
		"X-Test: a\nb",
		"X-Test: \ra",
		"X-Test: a\n",
		"X-Test: a\x00b",
		"X-Test: a\x07b",
		"X-Test: a\vb",
		"X-Test: a\fb",
		"X-Test: a\x7fb",
	}
	for raw in bad_headers {
		_, _, ok := http.header_parse(raw)
		testing.expectf(t, !ok, "expected header_parse(%q) to fail", raw)
	}
}

@(test)
test_query_parsing :: proc(t: ^testing.T) {
	testing.expect_value(t, http.query_of_url("/a?b=1"), "b=1")
	testing.expect_value(t, http.query_of_url("?a=1"), "a=1")
	testing.expect_value(t, http.query_of_url("/a?"), "")
	testing.expect_value(t, http.query_of_url("/a"), "")
	testing.expect_value(t, http.query_of_url(""), "")

	{
		q := "flag&a=1&b=2=3&&c=&=val&tail"
		expected := [?]http.Query_Entry{
			{"flag", "", false},
			{"a", "1", true},
			{"b", "2=3", true},
			{"c", "", true},
			{"", "val", true},
			{"tail", "", false},
		}
		i := 0
		for entry in http.query_iter(&q) {
			testing.expect(t, i < len(expected), "more query entries than expected")
			if i < len(expected) {
				testing.expect_value(t, entry, expected[i])
			}
			i += 1
		}
		testing.expect_value(t, i, len(expected))
	}

	for empty in ([?]string{"", "&&&"}) {
		q := empty
		_, ok := http.query_iter(&q)
		testing.expectf(t, !ok, "expected %q to yield nothing", empty)
	}

	ctx_with_target :: proc(target: string) -> http.Ctx {
		return http.Ctx{req = {line = {target = target}}}
	}

	{
		ctx := ctx_with_target("/p?flag&x=42")
		testing.expect_value(t, http.query(&ctx), "flag&x=42")

		val, ok := http.query_get(&ctx, "x")
		testing.expect(t, ok)
		testing.expect_value(t, val, "42")

		flag_val, flag_ok := http.query_get(&ctx, "flag")
		testing.expect(t, flag_ok)
		testing.expect_value(t, flag_val, "")
	}

	{
		ctx := ctx_with_target("?a=1")
		_, missing_ok := http.query_get(&ctx, "b")
		testing.expect(t, !missing_ok)
	}

	// query_get: form-style decoding (+ -> space, %XX -> byte), zero-copy undecoded, and leak-free errors.
	{
		track: mem.Tracking_Allocator
		test_tracking_init(&track)
		defer mem.tracking_allocator_destroy(&track)
		alloc := mem.tracking_allocator(&track)

		// Undecoded value aliases the input without allocating.
		raw_ctx := ctx_with_target("/search?q=plain&space=hello+world%20%2B&utf8=%C3%A9&raw=%FF%FE")
		plain_val, plain_ok := http.query_get(&raw_ctx, "q", alloc)
		testing.expect(t, plain_ok)
		testing.expect_value(t, plain_val, "plain")
		testing.expect_value(t, len(track.allocation_map), 0)

		space_val, space_ok := http.query_get(&raw_ctx, "space", alloc)
		testing.expect(t, space_ok)
		testing.expect_value(t, space_val, "hello world +")
		delete(space_val, alloc)

		utf8_val, utf8_ok := http.query_get(&raw_ctx, "utf8", alloc)
		testing.expect(t, utf8_ok)
		testing.expect_value(t, utf8_val, "é")
		delete(utf8_val, alloc)

		raw_val, raw_ok := http.query_get(&raw_ctx, "raw", alloc)
		testing.expect(t, raw_ok)
		testing.expect_value(t, raw_val, "\xff\xfe")
		delete(raw_val, alloc)

		_, miss_ok := http.query_get(&raw_ctx, "missing", alloc)
		testing.expect(t, !miss_ok)

		for bad_url in ([?]string{"?q=%", "?q=%2", "?q=%ZZ", "?q=%%", "?q=%0x1"}) {
			bad_ctx := ctx_with_target(bad_url)
			_, bad_ok := http.query_get(&bad_ctx, "q", alloc)
			testing.expectf(t, !bad_ok, "expected query_get(%q) to fail", bad_url)
		}

		// Encoded keys (+ and %XX) are matched without allocating; malformed keys are ignored.
		key_ctx := ctx_with_target("/search?bad%ZZkey=1&filter%5Bname%5D=alice&a+b=hello+world&%2520=pct")
		filter_val, filter_ok := http.query_get(&key_ctx, "filter[name]", alloc)
		testing.expect(t, filter_ok)
		testing.expect_value(t, filter_val, "alice")
		testing.expect_value(t, len(track.allocation_map), 0)

		plus_val, plus_ok := http.query_get(&key_ctx, "a b", alloc)
		testing.expect(t, plus_ok)
		testing.expect_value(t, plus_val, "hello world")
		delete(plus_val, alloc)

		pct_val, pct_ok := http.query_get(&key_ctx, "%20", alloc)
		testing.expect(t, pct_ok)
		testing.expect_value(t, pct_val, "pct")
		testing.expect_value(t, len(track.allocation_map), 0)

		_, raw_key_ok := http.query_get(&key_ctx, "filter%5Bname%5D", alloc)
		testing.expect(t, !raw_key_ok)

		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}

	// query_get_bool: bare flag -> true, case-insensitive truthy/falsy, decoded keys/values, invalid/empty -> (false, false, true).
	{
		Bool_Case :: struct {
			url:    string,
			key:    string,
			result: bool,
			ok:     bool,
			set:    bool,
		}
		cases := [?]Bool_Case{
			{"/p",                      "debug",       false, false, false},
			{"/p?other=1",              "debug",       false, false, false},
			{"/p?debug",                "debug",       true,  true,  true},
			{"/p?debug&x=1",            "debug",       true,  true,  true},
			{"/p?debug=1",              "debug",       true,  true,  true},
			{"/p?debug=t",              "debug",       true,  true,  true},
			{"/p?debug=TRUE",           "debug",       true,  true,  true},
			{"/p?debug=Yes",            "debug",       true,  true,  true},
			{"/p?debug=on",             "debug",       true,  true,  true},
			{"/p?debug=0",              "debug",       false, true,  true},
			{"/p?debug=F",              "debug",       false, true,  true},
			{"/p?debug=FALSE",          "debug",       false, true,  true},
			{"/p?debug=No",             "debug",       false, true,  true},
			{"/p?debug=OFF",            "debug",       false, true,  true},
			{"/p?debug=",               "debug",       false, false, true},
			{"/p?debug=banana",         "debug",       false, false, true},
			{"/p?debug=fasle",          "debug",       false, false, true},
			{"/p?debug=toolongval",     "debug",       false, false, true},
			{"/p?debug=%74rue",         "debug",       true,  true,  true},
			{"/p?debug=%ZZ",            "debug",       false, false, true},
			{"/p?my+flag=1",            "my flag",     true,  true,  true},
			{"/p?filter%5Bactive%5D",   "filter[active]", true, true, true},
		}
		for tc in cases {
			ctx := ctx_with_target(tc.url)
			res, ok, set := http.query_get_bool(&ctx, tc.key)
			testing.expectf(t, res == tc.result && ok == tc.ok && set == tc.set,
				"query_get_bool(%q, %q): got (%v, %v, %v), want (%v, %v, %v)",
				tc.url, tc.key, res, ok, set, tc.result, tc.ok, tc.set)
		}
	}

	// query_get_int / query_get_uint: decoded keys and values.
	{
		ctx := ctx_with_target("/p?filter%5Bpage%5D=2&pos=%2B5&space=+5&bad=%ZZ&u=%34%32")

		page, page_ok, page_set := http.query_get_int(&ctx, "filter[page]")
		testing.expect(t, page_set && page_ok && page == 2)

		pos, pos_ok, pos_set := http.query_get_int(&ctx, "pos")
		testing.expect(t, pos_set && pos_ok && pos == 5)

		_, space_ok, space_set := http.query_get_int(&ctx, "space")
		testing.expect(t, space_set && !space_ok)

		_, bad_ok, bad_set := http.query_get_int(&ctx, "bad")
		testing.expect(t, bad_set && !bad_ok)

		u, u_ok, u_set := http.query_get_uint(&ctx, "u")
		testing.expect(t, u_set && u_ok && u == 42)
	}
}

@(test)
test_body_url_encoded :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Empty and separator-only bodies yield empty maps.
	for empty in ([?]string{"", "&&&"}) {
		m, ok := http.body_url_encoded(empty, context.temp_allocator)
		testing.expect(t, ok)
		testing.expect_value(t, len(m), 0)
	}

	// WHATWG URL 5.1 decoding cases and edge cases.
	{
		body := "msg=hello+world%20%2B+%3D+%26&utf8=%C3%A9%F0%9F%98%80&bom=%EF%BB%BFhi&raw=%FF%FE&flag&empty=&=val&eq=1=2&dup=first&dup=second"
		m, ok := http.body_url_encoded(body, context.temp_allocator)
		testing.expect(t, ok)
		testing.expect_value(t, m["msg"], "hello world + = &")
		testing.expect_value(t, m["utf8"], "é😀")
		testing.expect_value(t, m["bom"], "\ufeffhi")
		testing.expect_value(t, m["raw"], "\xff\xfe")
		testing.expect(t, "flag" in m)
		testing.expect_value(t, m["flag"], "")
		testing.expect(t, "empty" in m)
		testing.expect_value(t, m["empty"], "")
		testing.expect(t, "" in m)
		testing.expect_value(t, m[""], "val")
		testing.expect_value(t, m["eq"], "1=2")
		testing.expect_value(t, m["dup"], "second")

		// Duplicate keys are preserved via query_iter + url_encoded_decode.
		q := body
		dups := make([dynamic]string, context.temp_allocator)
		for entry in http.query_iter(&q) {
			k, kok := http.url_encoded_decode(entry.key, context.temp_allocator)
			v, vok := http.url_encoded_decode(entry.value, context.temp_allocator)
			testing.expect(t, kok && vok)
			if k == "dup" {
				append(&dups, v)
			}
		}
		expect_slice(t, dups[:], []string{"first", "second"})
	}

	// Invalid percent escapes fail without leaking.
	invalid_inputs := [?]string{
		"a=%2",
		"a=%",
		"a=%ZZ",
		"a=%%",
		"a=%0x1",
		"ok=%20&bad=%ZZ",
		"bad=%ZZ&ok=%20",
		"k%ZZ=ok",
		"ok=1&ok+2=hello+world&bad=%2",
	}
	for input in invalid_inputs {
		track: mem.Tracking_Allocator
		test_tracking_init(&track)
		defer mem.tracking_allocator_destroy(&track)

		_, ok := http.body_url_encoded(input, mem.tracking_allocator(&track))
		testing.expectf(t, !ok, "expected failure for invalid form input %q", input)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
}

@(test)
test_range_header_and_apply :: proc(t: ^testing.T) {
	// Valid Range header parsing.
	Valid_Parse_Case :: struct {
		header:     string,
		want_range: http.Range,
	}
	for tc in ([?]Valid_Parse_Case{
		{"bytes=0-9", {start = 0, end = 9}},
		{"BYTES=0-9", {start = 0, end = 9}},
		{"bytes=5-",  {start = 5}},
		{"bytes=-10", {end = -10}},
		{"bytes=-0",  {end = 0}},
	}) {
		req: http.Request
		req.headers.allocator = context.allocator
		defer http.headers_destroy(req.headers)
		http.headers_set(&req.headers, "Range", tc.header)

		r, ok := http.get_range_header(&req)
		testing.expectf(t, ok, "expected %q to parse", tc.header)
		testing.expect_value(t, r, tc.want_range)
	}

	// Ignored / invalid Range headers.
	for bad in ([?]string{
		"bytes=0-1, 2-3",
		"bytes=5-3",
		"items=0-5",
		"bytes=-",
		"bytes=abc-def",
		"bytes=0-1-2",
		"bytes",
	}) {
		req: http.Request
		req.headers.allocator = context.allocator
		defer http.headers_destroy(req.headers)
		http.headers_set(&req.headers, "Range", bad)

		_, ok := http.get_range_header(&req)
		testing.expectf(t, !ok, "expected %q to be ignored/rejected", bad)
	}

	// apply_range_to_size valid cases.
	Apply_Case :: struct {
		r:       http.Range,
		size:    int,
		want_off: int,
		want_n:  int,
	}
	for tc in ([?]Apply_Case{
		{{start = 10, end = 19},  100, 10, 10},
		{{start = 90, end = 200}, 100, 90, 10},
		{{start = 90},            100, 90, 10},
		{{end = -10},             100, 90, 10},
		{{end = -200},            100,  0, 100},
	}) {
		off, n, ok := http.apply_range_to_size(tc.r, tc.size)
		testing.expect(t, ok)
		testing.expect_value(t, off, tc.want_off)
		testing.expect_value(t, n, tc.want_n)
	}

	// Unsatisfiable ranges.
	Unsat_Case :: struct {
		r:    http.Range,
		size: int,
	}
	for tc in ([?]Unsat_Case{
		{{start = 100, end = 110}, 100},
		{{start = 20, end = 10},   100},
		{{end = 0},                100},
		{{start = 0, end = 0},     0},
	}) {
		_, _, ok := http.apply_range_to_size(tc.r, tc.size)
		testing.expectf(t, !ok, "expected %v on size %d to be unsatisfiable", tc.r, tc.size)
	}
}

@(test)
test_mime_from_extension_and_content_type :: proc(t: ^testing.T) {
	Known_Case :: struct {
		input:        string,
		mime:         http.Mime_Type,
		content_type: string,
	}

	known := []Known_Case{
		{"notes.txt",        .Plain,       "text/plain; charset=utf-8"},
		{"dir/index.html",   .Html,        "text/html; charset=utf-8"},
		{"dir/page.htm",     .Html,        "text/html; charset=utf-8"},
		{"app.js",           .Js,          "text/javascript; charset=utf-8"},
		{"mod.mjs",          .Js,          "text/javascript; charset=utf-8"},
		{"style.css",        .Css,         "text/css; charset=utf-8"},
		{"data.csv",         .Csv,         "text/csv; charset=utf-8"},
		{"feed.xml",         .Xml,         "text/xml; charset=utf-8"},
		{"archive.zip",      .Zip,         "application/zip"},
		{"api.json",         .Json,        "application/json"},
		{"favicon.ico",      .Ico,         "image/vnd.microsoft.icon"},
		{"anim.gif",         .Gif,         "image/gif"},
		{"photo.jpeg",       .Jpeg,        "image/jpeg"},
		{"photo.jpg",        .Jpeg,        "image/jpeg"},
		{"PHOTO.JPG",        .Jpeg,        "image/jpeg"},
		{"DIR/INDEX.HTML",   .Html,        "text/html; charset=utf-8"},
		{".CSS",             .Css,         "text/css; charset=utf-8"},
		{"img.png",          .Png,         "image/png"},
		{"icon.svg",         .Svg,         "image/svg+xml"},
		{"main.wasm",        .Wasm,        "application/wasm"},
		{"README.md",        .Md,          "text/markdown; charset=utf-8"},
		{"hero.webp",        .Webp,        "image/webp"},
		{"IMG.WEBP",         .Webp,        "image/webp"},
		{"hero.avif",        .Avif,        "image/avif"},
		{"FONT.WOFF2",       .Woff2,       "font/woff2"},
		{"font.woff",        .Woff,        "font/woff"},
		{"font.ttf",         .Ttf,         "font/ttf"},
		{"doc.pdf",          .Pdf,         "application/pdf"},
		{"clip.mp4",         .Mp4,         "video/mp4"},
		{"clip.webm",        .Webm,        "video/webm"},
		{"song.mp3",         .Mp3,         "audio/mpeg"},
		{"song.ogg",         .Ogg,         "audio/ogg"},
		{"sound.wav",        .Wav,         "audio/wav"},
		{"site.webmanifest", .Webmanifest, "application/manifest+json"},
		{"SITE.WEBMANIFEST", .Webmanifest, "application/manifest+json"},
		{"html",             .Html,        "text/html; charset=utf-8"},
		{".html",            .Html,        "text/html; charset=utf-8"},
	}

	for tc in known {
		mime, ok := http.mime_from_extension(tc.input)
		testing.expectf(t, ok, "expected mime_from_extension(%q) to succeed", tc.input)
		testing.expect_value(t, mime, tc.mime)
		testing.expect_value(t, http.mime_to_content_type(mime), tc.content_type)
	}

	testing.expect_value(t, http.mime_to_content_type(.Url_Encoded), "application/x-www-form-urlencoded")

	unknown := []string{"", "LICENSE", "dir/Makefile", "dir/html", ".gitignore", "file.bin", "archive.tar.gz"}
	for input in unknown {
		_, ok := http.mime_from_extension(input)
		testing.expectf(t, !ok, "expected mime_from_extension(%q) to return false", input)
	}
}

@(test)
test_set_cookie_and_heading_serialization :: proc(t: ^testing.T) {
	env: Test_Env
	test_env_init(&env, with_connections = true)
	defer test_env_destroy(&env)

	c := test_conn_push(t, &env)
	defer http._connection_destroy(c)

	c.req.line.version      = {1, 1}
	c.req.has_consumed_body = true
	c.res.status            = .OK

	expires, ok := time.datetime_to_time(2026, 11, 21, 15, 30, 0)
	testing.expect(t, ok, "expected valid datetime")

	testing.expect_value(t, http.set_cookie(&c.ctx, {
		name  = "session",
		value = "abc123",
	}), nil)
	testing.expect_value(t, http.set_cookie(&c.ctx, {
		name         = "prefs",
		value        = "dark_mode",
		domain       = "example.com",
		path         = "/app",
		expires_gmt  = expires,
		max_age_secs = 3600,
		same_site    = .Lax,
		secure       = true,
		partitioned  = true,
		http_only    = true,
	}), nil)
	testing.expect_value(t, http.set_cookie(&c.ctx, {
		name      = "strict_tok",
		value     = "s",
		same_site = .Strict,
	}), nil)
	testing.expect_value(t, http.set_cookie(&c.ctx, {
		name      = "cross_tok",
		value     = "n",
		same_site = .None,
		secure    = true,
	}), nil)

	// Invalid cookie fields are rejected without mutating res.headers.
	testing.expect_value(t, http.set_cookie(&c.ctx, {name = "", value = "v"}), http.Set_Cookie_Error(http.Cookie_Error.Invalid_Name))
	testing.expect_value(t, http.set_cookie(&c.ctx, {name = "bad name", value = "v"}), http.Set_Cookie_Error(http.Cookie_Error.Invalid_Name))
	testing.expect_value(t, http.set_cookie(&c.ctx, {name = "k", value = "a;b"}), http.Set_Cookie_Error(http.Cookie_Error.Invalid_Value))
	testing.expect_value(t, http.set_cookie(&c.ctx, {name = "k", value = "a\r\nb"}), http.Set_Cookie_Error(http.Cookie_Error.Invalid_Value))
	testing.expect_value(t, http.set_cookie(&c.ctx, {name = "k", value = "a\x00b"}), http.Set_Cookie_Error(http.Cookie_Error.Invalid_Value))
	testing.expect_value(t, http.set_cookie(&c.ctx, {name = "k", value = "v", domain = "evil.com; Path=/"}), http.Set_Cookie_Error(http.Cookie_Error.Invalid_Domain))
	testing.expect_value(t, http.set_cookie(&c.ctx, {name = "k", value = "v", path = "/app\nX-Injected: 1"}), http.Set_Cookie_Error(http.Cookie_Error.Invalid_Path))

	http.set_header(&c.ctx, "X-Esc", "hell\rope\r\n\x00\x07\x7f!")
	http.headers_add(&c.ctx.res.headers, "X-Multi", "one")
	http.headers_add(&c.ctx.res.headers, "X-Multi", "two")
	http.headers_add(&c.ctx.res.headers, .Vary, "Accept-Encoding")
	http.headers_add(&c.ctx.res.headers, .Vary, "Origin")

	values := make([dynamic]string, context.allocator)
	defer delete(values)
	iter := http.headers_get_all_iterator(&c.res.headers, "set-cookie")
	for v in http.headers_get_all_iter(&iter) {
		append(&values, v)
	}

	testing.expect_value(t, len(values), 4)
	testing.expect_value(t, values[0], "session=abc123")
	testing.expect_value(t, values[1], "prefs=dark_mode; Domain=example.com; Expires=Sat, 21 Nov 2026 15:30:00 GMT; Max-Age=3600; Path=/app; SameSite=Lax; Secure; Partitioned; HttpOnly")
	testing.expect_value(t, values[2], "strict_tok=s; SameSite=Strict")
	testing.expect_value(t, values[3], "cross_tok=n; SameSite=None; Secure")

	http._write_response_heading(&c.ctx)
	heading := string(c.res._buf[:])
	testing.expect(t, strings.contains(heading, "Set-Cookie: session=abc123\r\n"), "expected first Set-Cookie header line")
	testing.expect(t, strings.contains(heading, "Set-Cookie: prefs=dark_mode; Domain=example.com; Expires=Sat, 21 Nov 2026 15:30:00 GMT; Max-Age=3600; Path=/app; SameSite=Lax; Secure; Partitioned; HttpOnly\r\n"), "expected second Set-Cookie header line")
	testing.expect(t, strings.contains(heading, "Set-Cookie: strict_tok=s; SameSite=Strict\r\n"), "expected strict Set-Cookie header line")
	testing.expect(t, strings.contains(heading, "Set-Cookie: cross_tok=n; SameSite=None; Secure\r\n"), "expected none Set-Cookie header line")
	testing.expect(t, strings.contains(heading, "X-Esc: hell ope     !\r\n"), "expected CRLF and CTLs sanitized in outgoing header")
	testing.expect(t, strings.contains(heading, "X-Multi: one\r\n"), "expected first add_header value")
	testing.expect(t, strings.contains(heading, "X-Multi: two\r\n"), "expected second add_header value")
	testing.expect(t, strings.contains(heading, "Vary: Accept-Encoding\r\n"), "expected first Common_Header add_header value")
	testing.expect(t, strings.contains(heading, "Vary: Origin\r\n"), "expected second Common_Header add_header value")
}

@(test)
test_date_write_and_parse :: proc(t: ^testing.T) {
	tm, dt_ok := time.datetime_to_time(2023, 2, 5, 9, 1, 10)
	testing.expect(t, dt_ok)

	buf: [http.DATE_LENGTH]byte
	http.date_write(buf[:], tm)
	formatted := string(buf[:])
	testing.expect_value(t, formatted, "Sun, 05 Feb 2023 09:01:10 GMT")

	// Earliest full year representable by time.Time formats cleanly without trailing NULs.
	tm_early, early_ok := time.datetime_to_time(1678, 2, 5, 9, 1, 10)
	testing.expect(t, early_ok)
	early_buf: [http.DATE_LENGTH]byte
	http.date_write(early_buf[:], tm_early)
	testing.expect(t, strings.contains(string(early_buf[:]), " 05 Feb 1678 09:01:10 GMT"), "expected 4-digit year for 1678")
	testing.expect(t, strings.index_byte(string(early_buf[:]), 0) < 0, "unexpected NUL byte in formatted date")

	parsed, parse_ok := http.date_parse(formatted)
	testing.expect(t, parse_ok)
	testing.expect_value(t, parsed, tm)

	// Deprecated -Month- delimiter is still accepted.
	dep, dep_ok := http.date_parse("Sun, 05-Feb-2023 09:01:10 GMT")
	testing.expect(t, dep_ok)
	testing.expect_value(t, dep, tm)

	for bad in ([?]string{
		"",
		"short",
		"Sun, 05 Xxx 2023 09:01:10 GMT",
		"Sun, 05 Feb 2023 09:01:10 UTC",
		"Sun, 99 Feb 2023 09:01:10 GMT",
		"Xxx, 05 Feb 2023 09:01:10 GMT",
		"Sun! 05 Feb 2023 09:01:10 GMT",
		"Sun, 05-Feb 2023 09:01:10 GMT",
		"Sun, 05 Feb 2023X09:01:10 GMT",
		"Sun, 05 Feb 2023 09.01.10 GMT",
	}) {
		_, ok := http.date_parse(bad)
		testing.expectf(t, !ok, "expected date_parse(%q) to fail", bad)
	}
}

@(test)
test_request_cookies :: proc(t: ^testing.T) {
	env: Test_Env
	test_env_init(&env)
	defer test_env_destroy(&env)

	c: http.Connection
	test_conn_init(t, &c, &env)
	defer test_conn_destroy(&c)

	test_req_set_headers(t, &c, {{"Cookie", "a=1; malformed; dup=first; b=two=2; dup=second"}})

	val_a, ok_a := http.get_cookie(&c.ctx, "a")
	testing.expect(t, ok_a)
	testing.expect_value(t, val_a, "1")

	val_b, ok_b := http.get_cookie(&c.ctx, "b")
	testing.expect(t, ok_b)
	testing.expect_value(t, val_b, "two=2")

	// Duplicate keys return the rightmost (last) value.
	val_dup, ok_dup := http.get_cookie(&c.ctx, "dup")
	testing.expect(t, ok_dup)
	testing.expect_value(t, val_dup, "second")

	_, ok_missing := http.get_cookie(&c.ctx, "missing")
	testing.expect(t, !ok_missing)

	all := http.cookies(&c.ctx, http.transaction_allocator(&c))
	testing.expect_value(t, len(all), 3)
	testing.expect_value(t, all["a"], "1")
	testing.expect_value(t, all["b"], "two=2")
	testing.expect_value(t, all["dup"], "second")

	// Compact semicolons without space, trailing semicolons, and extra whitespace.
	{
		raw := " a=1 ;b=2; c = 3 ;"
		pairs: [3][2]string
		n := 0
		for k, v in http.cookies_iter(&raw) {
			pairs[n] = {k, v}
			n += 1
		}
		testing.expect_value(t, n, 3)
		testing.expect_value(t, pairs[0], [2]string{"c", "3"})
		testing.expect_value(t, pairs[1], [2]string{"b", "2"})
		testing.expect_value(t, pairs[2], [2]string{"a", "1"})
	}

	// Multiple Cookie headers: later Cookie header overrides earlier one.
	{
		mc: http.Connection
		test_conn_init(t, &mc, &env)
		defer test_conn_destroy(&mc)

		testing.expect_value(t, http.headers_add(&mc.req.headers, .Cookie, "a=1; b=2"), nil)
		testing.expect_value(t, http.headers_add(&mc.req.headers, .Cookie, "b=3; c=4"), nil)

		v_a, ok1 := http.get_cookie(&mc.ctx, "a")
		v_b, ok2 := http.get_cookie(&mc.ctx, "b")
		v_c, ok3 := http.get_cookie(&mc.ctx, "c")
		testing.expect(t, ok1 && v_a == "1")
		testing.expect(t, ok2 && v_b == "3")
		testing.expect(t, ok3 && v_c == "4")

		m_all := http.cookies(&mc.ctx, http.transaction_allocator(&mc))
		testing.expect_value(t, len(m_all), 3)
		testing.expect_value(t, m_all["a"], "1")
		testing.expect_value(t, m_all["b"], "3")
		testing.expect_value(t, m_all["c"], "4")
	}
}
