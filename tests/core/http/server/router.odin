package test_core_http_server

import "core:mem"
import "core:strings"
import "core:testing"

import http "core:http/server"

@(test)
test_route_conflicts :: proc(t: ^testing.T) {
	Case :: struct {
		a, b:     string,
		conflict: bool,
	}

	cases := [?]Case{
		{"/a/b",          "/a/b",              true},
		{"/a/:param",     "/a/:param2",        true},
		{"/a/b",          "/a/:param",         false},
		{"/a/b/c",        "/a/b/:param",       false},
		{"/a/:param",     "/:param/:param2",   false},
		{"/a/:param",     "/:param/b",         true},
		{"/a/:param/c",   "/:param/b/c",       true},
		{"/a/b/:param",   "/a/c/:param",       false},
		{"/a/:param",     "/b/:param",         false},
		{"/a/b",          "/a/b/c",            false},
		{"/:param",       "/:param/:param2",   false},
		{"/a/:param/c",   "/:param/b/:param2", false},
		{"/a/b/c",        "/a/:param/:param2", false},
		{"/:param",       "/users/:id",        false},
		{"/:param/b",     "/a/:param",         true},
		{"/v1/:id/name",  "/v1/:id/type",      false},
		{"/apple/:param", "/banana/:param",    false},
		{"/a/:year/11",   "/a/year/:month",    true},
		{"/static/*",     "/static/*",         true},
		{"/static",       "/static/*",         false},
		{"/*",            "/*",                true},
		{"*",             "*",                 true},
		{"*",             "/*",                true},
		{"/*",            "*",                 true},
	}

	noop := proc(ctx: ^http.Ctx) {}

	for tc, i in cases {
		tt: http._Route_Trie
		tt.segments.allocator = context.allocator
		defer http._route_trie_destroy(tt, context.allocator)

		http._route_trie_add(&tt, tc.a, {noop}, context.allocator)
		_, got_conflict := http._route_trie_check_conflicts(tt, tc.b).?
		testing.expectf(t, got_conflict == tc.conflict, "%d: routes %q and %q expected conflict=%v, got %v", i, tc.a, tc.b, tc.conflict, got_conflict)
	}
}

@(test)
test_head_method_preserved_and_router_fallback :: proc(t: ^testing.T) {
	// 1. Direct handler on Options.handlers sees .Head (not rewritten to .Get).
	{
		Direct_State :: struct {
			called:     bool,
			method:     http.Method,
			wants_body: bool,
		}

		state: Direct_State
		h := http.handler(&state, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Direct_State)(user_data)
			st.called = true
			st.method = ctx.req.line.method
			st.wants_body = http.wants_body(ctx)

			ctx.res.budget.max = 0
			ctx.res._sends = 1
			http._write_response_heading(ctx)
			ctx.res._state = .Sending
			http.respond(ctx)
		})

		env: Test_Env
		test_env_init(&env, opts = {handlers = {h}})
		defer test_env_destroy(&env)

		c: http.Connection
		test_conn_init(t, &c, &env, payload = "HEAD /direct HTTP/1.1\r\nHost: localhost\r\n\r\n", mock_send = true, init_budgets = false)
		defer test_conn_destroy(&c)

		http._serve_connection(&c)
		testing.expect(t, state.called, "expected direct handler to run")
		testing.expect_value(t, state.method, http.Method.Head)
		testing.expect(t, !state.wants_body, "expected wants_body to be false for HEAD")
	}

	env: Test_Env
	test_env_init(&env)
	defer test_env_destroy(&env)

	// 2. Router falls back from .Head to .Get (before route_all), preserves .Head, and extracts :param.
	{
		Fallback_State :: struct {
			get_called: bool,
			all_called: bool,
			method:     http.Method,
			wants_body: bool,
			param_buf:  [16]byte,
			param_len:  int,
		}

		state: Fallback_State
		r: http.Router
		defer http.router_destroy(r)

		http.route_get(&r, "/users/:id", http.handler(&state, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Fallback_State)(user_data)
			st.get_called = true
			st.method = ctx.req.line.method
			st.wants_body = http.wants_body(ctx)
			id := http.route_param(ctx, "id")
			st.param_len = copy(st.param_buf[:], id)

			ctx.res.budget.max = 0
			ctx.res._sends = 1
			http.respond_bytes(ctx, transmute([]byte)string("hello"))
		}))
		http.route_all(&r, "/*", http.handler(&state, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Fallback_State)(user_data)
			st.all_called = true
			ctx.res.budget.max = 0
			ctx.res._sends = 1
			http.respond(ctx)
		}))

		env.s.opts.handlers = {http.router(&r)}

		c: http.Connection
		test_conn_init(t, &c, &env, payload = "HEAD /users/42 HTTP/1.1\r\nHost: localhost\r\n\r\n", mock_send = true, init_budgets = false)
		defer test_conn_destroy(&c)

		http._serve_connection(&c)
		testing.expect(t, state.get_called, "expected HEAD to fall back to GET route")
		testing.expect(t, !state.all_called, "expected HEAD fallback to match GET route before route_all")
		testing.expect_value(t, state.method, http.Method.Head)
		testing.expect(t, !state.wants_body, "expected wants_body to be false for HEAD")
		testing.expect_value(t, string(state.param_buf[:state.param_len]), "42")
		testing.expect(t, strings.contains(string(c.res._buf[:]), "Content-Length: 5\r\n"), "expected Content-Length: 5 header")
	}

	// 3. Explicit route_head takes precedence over route_get for HEAD requests.
	{
		Custom_State :: struct {
			head_called: bool,
			get_called:  bool,
			head_method: http.Method,
			get_method:  http.Method,
		}

		state: Custom_State
		r: http.Router
		defer http.router_destroy(r)

		http.route_head(&r, "/custom", http.handler(&state, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Custom_State)(user_data)
			st.head_called = true
			st.head_method = ctx.req.line.method
			ctx.res.budget.max = 0
			ctx.res._sends = 1
			http.respond(ctx)
		}))
		http.route_get(&r, "/custom", http.handler(&state, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Custom_State)(user_data)
			st.get_called = true
			st.get_method = ctx.req.line.method
			ctx.res.budget.max = 0
			ctx.res._sends = 1
			http.respond(ctx)
		}))

		env.s.opts.handlers = {http.router(&r)}

		{
			c: http.Connection
			test_conn_init(t, &c, &env, payload = "HEAD /custom HTTP/1.1\r\nHost: localhost\r\n\r\n", mock_send = true, init_budgets = false)
			defer test_conn_destroy(&c)

			http._serve_connection(&c)
			testing.expect(t, state.head_called, "expected explicit route_head handler")
			testing.expect(t, !state.get_called, "expected HEAD not to invoke route_get when route_head exists")
			testing.expect_value(t, state.head_method, http.Method.Head)
		}

		state = {}
		{
			c: http.Connection
			test_conn_init(t, &c, &env, payload = "GET /custom HTTP/1.1\r\nHost: localhost\r\n\r\n", mock_send = true, init_budgets = false)
			defer test_conn_destroy(&c)

			http._serve_connection(&c)
			testing.expect(t, state.get_called, "expected GET handler")
			testing.expect(t, !state.head_called, "expected GET not to invoke route_head")
			testing.expect_value(t, state.get_method, http.Method.Get)
		}
	}

	// 4. Nested sub-router mounted via route_all("/api/*", ...) falls back HEAD -> GET in sub-router.
	{
		Nested_State :: struct {
			called: bool,
			method: http.Method,
		}

		state: Nested_State
		api: http.Router
		defer http.router_destroy(api)
		http.route_get(&api, "/items", http.handler(&state, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Nested_State)(user_data)
			st.called = true
			st.method = ctx.req.line.method
			ctx.res.budget.max = 0
			ctx.res._sends = 1
			http.respond(ctx)
		}))

		root: http.Router
		defer http.router_destroy(root)
		http.route_all(&root, "/api/*", http.router(&api))

		env.s.opts.handlers = {http.router(&root)}

		c: http.Connection
		test_conn_init(t, &c, &env, payload = "HEAD /api/items HTTP/1.1\r\nHost: localhost\r\n\r\n", mock_send = true, init_budgets = false)
		defer test_conn_destroy(&c)

		http._serve_connection(&c)
		testing.expect(t, state.called, "expected nested sub-router GET route to handle HEAD")
		testing.expect_value(t, state.method, http.Method.Head)
	}

	// 5. Router with only route_post returns 405 Method Not Allowed (+ Allow: POST) on HEAD.
	{
		r: http.Router
		defer http.router_destroy(r)
		http.route_post(&r, "/only-post", proc(ctx: ^http.Ctx) {})

		c: http.Connection
		test_conn_init(t, &c, &env, mock_send = true, init_budgets = false)
		defer test_conn_destroy(&c)
		c.req.line = {method = .Head, target = "/only-post", version = {1, 1}}

		http.handle({http.router(&r)}, &c.ctx)
		testing.expect_value(t, c.res.status, http.Status.Method_Not_Allowed)
		allow, has_allow := http.headers_get(c.res.headers, .Allow)
		testing.expect(t, has_allow && allow == "POST", "expected Allow: POST header")
	}
}

@(test)
test_router_method_not_allowed_and_allow_header :: proc(t: ^testing.T) {
	env: Test_Env
	test_env_init(&env)
	defer test_env_destroy(&env)

	track: mem.Tracking_Allocator
	test_tracking_init(&track)
	defer mem.tracking_allocator_destroy(&track)

	run_req :: proc(t: ^testing.T, env: ^Test_Env, r: ^http.Router, method: http.Method, target: string) -> (status: http.Status, allow: string, has_allow: bool, params_len: int, suffix: string) {
		c: http.Connection
		test_conn_init(t, &c, env, mock_send = true, init_budgets = false)
		defer test_conn_destroy(&c)
		c.req.has_consumed_body = true
		c.req.line = {method = method, target = target, version = {1, 1}}

		http.handle({http.router(r)}, &c.ctx)
		allow_val, ok := http.headers_get(c.res.headers, .Allow)
		if ok {
			allow = strings.clone(allow_val, context.temp_allocator)
		}
		return c.res.status, allow, ok, len(http.route_params(&c.ctx)), strings.clone(http.route_suffix(&c.ctx), context.temp_allocator)
	}

	noop := proc(ctx: ^http.Ctx) {
		ctx.res.status = .OK
		http.respond(ctx)
	}

	// 1. Multi-method routes, GET implying HEAD, param/wildcard probing, and 404 when no method matches.
	{
		r := http.router_make(mem.tracking_allocator(&track))
		defer http.router_destroy(r)

		http.route_get(&r, "/items", noop)
		http.route_post(&r, "/items", noop)
		http.route_delete(&r, "/items", noop)
		http.route_get(&r, "/users/:id", noop)
		http.route_get(&r, "/files/*", noop)

		st1, allow1, has1, _, _ := run_req(t, &env, &r, .Put, "/items")
		testing.expect_value(t, st1, http.Status.Method_Not_Allowed)
		testing.expect(t, has1 && allow1 == "GET, HEAD, POST, DELETE", "expected Allow: GET, HEAD, POST, DELETE")

		// Param probe on 405 must not pollute route_params.
		st2, allow2, has2, plen2, _ := run_req(t, &env, &r, .Post, "/users/42")
		testing.expect_value(t, st2, http.Status.Method_Not_Allowed)
		testing.expect(t, has2 && allow2 == "GET, HEAD", "expected Allow: GET, HEAD for param route")
		testing.expect_value(t, plen2, 0)

		// Wildcard probe on 405 must not pollute route_suffix.
		st3, allow3, has3, _, suf3 := run_req(t, &env, &r, .Delete, "/files/a/b.txt")
		testing.expect_value(t, st3, http.Status.Method_Not_Allowed)
		testing.expect(t, has3 && allow3 == "GET, HEAD", "expected Allow: GET, HEAD for wildcard route")
		testing.expect_value(t, suf3, "")

		// Truly missing path still returns 404 without Allow.
		st4, _, has4, _, _ := run_req(t, &env, &r, .Get, "/missing")
		testing.expect_value(t, st4, http.Status.Not_Found)
		testing.expect(t, !has4, "unexpected Allow header on 404")
	}

	// 2. route_all prevents 405; sub-router produces 405 on matching sub-path and 404 otherwise.
	{
		sub := http.router_make(mem.tracking_allocator(&track))
		defer http.router_destroy(sub)
		http.route_post(&sub, "/submit", noop)

		root := http.router_make(mem.tracking_allocator(&track))
		defer http.router_destroy(root)
		http.route_all(&root, "/any", noop)
		http.route_all(&root, "/api/*", http.router(&sub))

		st1, _, has1, _, _ := run_req(t, &env, &root, .Patch, "/any")
		testing.expect_value(t, st1, http.Status.OK)
		testing.expect(t, !has1)

		st2, allow2, has2, _, _ := run_req(t, &env, &root, .Get, "/api/submit")
		testing.expect_value(t, st2, http.Status.Method_Not_Allowed)
		testing.expect(t, has2 && allow2 == "POST", "expected sub-router Allow: POST")

		st3, _, has3, _, _ := run_req(t, &env, &root, .Get, "/api/unknown")
		testing.expect_value(t, st3, http.Status.Not_Found)
		testing.expect(t, !has3)
	}

	testing.expect_value(t, track.current_memory_allocated, 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_router_target_and_suffix :: proc(t: ^testing.T) {
	env: Test_Env
	test_env_init(&env)
	defer test_env_destroy(&env)

	Capture :: struct {
		matched:    string,
		target_buf: [128]byte,
		target_len: int,
		suffix_buf: [128]byte,
		suffix_len: int,
		id_buf:     [32]byte,
		id_len:     int,
	}

	dispatch :: proc(t: ^testing.T, env: ^Test_Env, r: ^http.Router, raw_target: string, cap: ^Capture) {
		cap^ = {}
		c: http.Connection
		test_conn_init(t, &c, env, mock_send = true, init_budgets = false)
		defer test_conn_destroy(&c)
		c.req.line = {method = .Get, target = raw_target, version = {1, 1}}
		http.handle({http.router(r)}, &c.ctx)
	}

	// 1. Prefix wildcard (/static/*) and bare prefix (/static).
	{
		cap: Capture
		r: http.Router
		defer http.router_destroy(r)

		http.route_get(&r, "/static", http.handler(&cap, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(user_data)
			st.matched    = "bare"
			st.target_len = copy(st.target_buf[:], http.route_target(ctx))
			st.suffix_len = copy(st.suffix_buf[:], http.route_suffix(ctx))
		}))
		http.route_get(&r, "/static/*", http.handler(&cap, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(user_data)
			st.matched    = "wild"
			st.target_len = copy(st.target_buf[:], http.route_target(ctx))
			st.suffix_len = copy(st.suffix_buf[:], http.route_suffix(ctx))
		}))

		Case :: struct {
			raw, matched, target, suffix: string,
		}
		for tc in ([?]Case{
			{"/static",                   "bare", "/static",                 ""},
			{"/static/",                  "wild", "/static/",                "/"},
			{"/static/a",                 "wild", "/static/a",               "/a"},
			{"/static/a/b/c?x=1",         "wild", "/static/a/b/c",           "/a/b/c"},
			{"/static/hello%20world.txt", "wild", "/static/hello world.txt", "/hello world.txt"},
			{"/static/a+b.txt",           "wild", "/static/a+b.txt",         "/a+b.txt"},
			{"/static/a+b%20c.txt",       "wild", "/static/a+b c.txt",       "/a+b c.txt"},
			{"/static/caf%C3%A9.txt",     "wild", "/static/café.txt",        "/café.txt"},
			{"/static/raw%FF%FE.bin",     "wild", "/static/raw\xff\xfe.bin", "/raw\xff\xfe.bin"},
		}) {
			dispatch(t, &env, &r, tc.raw, &cap)
			testing.expect_value(t, cap.matched, tc.matched)
			testing.expect_value(t, string(cap.target_buf[:cap.target_len]), tc.target)
			testing.expect_value(t, string(cap.suffix_buf[:cap.suffix_len]), tc.suffix)
		}
	}

	// 2. Root wildcard (/*) without explicit "/" vs with explicit "/".
	{
		cap: Capture
		r: http.Router
		defer http.router_destroy(r)

		http.route_get(&r, "/*", http.handler(&cap, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(user_data)
			st.matched    = "root-wild"
			st.target_len = copy(st.target_buf[:], http.route_target(ctx))
			st.suffix_len = copy(st.suffix_buf[:], http.route_suffix(ctx))
		}))

		dispatch(t, &env, &r, "/", &cap)
		testing.expect_value(t, cap.matched, "root-wild")
		testing.expect_value(t, string(cap.target_buf[:cap.target_len]), "/")
		testing.expect_value(t, string(cap.suffix_buf[:cap.suffix_len]), "/")

		dispatch(t, &env, &r, "/file.txt", &cap)
		testing.expect_value(t, cap.matched, "root-wild")
		testing.expect_value(t, string(cap.target_buf[:cap.target_len]), "/file.txt")
		testing.expect_value(t, string(cap.suffix_buf[:cap.suffix_len]), "/file.txt")

		http.route_get(&r, "/", http.handler(&cap, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(user_data)
			st.matched    = "root-exact"
			st.target_len = copy(st.target_buf[:], http.route_target(ctx))
			st.suffix_len = copy(st.suffix_buf[:], http.route_suffix(ctx))
		}))

		dispatch(t, &env, &r, "/", &cap)
		testing.expect_value(t, cap.matched, "root-exact")
		testing.expect_value(t, string(cap.target_buf[:cap.target_len]), "/")
		testing.expect_value(t, string(cap.suffix_buf[:cap.suffix_len]), "")
	}

	// 3. Bare wildcard (*).
	{
		cap: Capture
		r: http.Router
		defer http.router_destroy(r)

		http.route_get(&r, "*", http.handler(&cap, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(user_data)
			st.matched    = "star"
			st.target_len = copy(st.target_buf[:], http.route_target(ctx))
			st.suffix_len = copy(st.suffix_buf[:], http.route_suffix(ctx))
		}))

		dispatch(t, &env, &r, "/", &cap)
		testing.expect_value(t, cap.matched, "star")
		testing.expect_value(t, string(cap.suffix_buf[:cap.suffix_len]), "/")

		dispatch(t, &env, &r, "/foo/bar", &cap)
		testing.expect_value(t, cap.matched, "star")
		testing.expect_value(t, string(cap.suffix_buf[:cap.suffix_len]), "/foo/bar")
	}

	// 4. Nested sub-router mounted at /api/*.
	{
		cap: Capture
		api: http.Router
		defer http.router_destroy(api)

		http.route_get(&api, "/users/:id", http.handler(&cap, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(user_data)
			st.matched    = "api-user"
			st.target_len = copy(st.target_buf[:], http.route_target(ctx))
			st.suffix_len = copy(st.suffix_buf[:], http.route_suffix(ctx))
			st.id_len     = copy(st.id_buf[:],     http.route_param(ctx, "id"))
		}))
		http.route_get(&api, "/files/*", http.handler(&cap, proc(user_data: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(user_data)
			st.matched    = "api-files"
			st.target_len = copy(st.target_buf[:], http.route_target(ctx))
			st.suffix_len = copy(st.suffix_buf[:], http.route_suffix(ctx))
		}))

		root: http.Router
		defer http.router_destroy(root)
		http.route_all(&root, "/api/*", http.router(&api))

		dispatch(t, &env, &root, "/api/users/42", &cap)
		testing.expect_value(t, cap.matched, "api-user")
		testing.expect_value(t, string(cap.target_buf[:cap.target_len]), "/api/users/42")
		testing.expect_value(t, string(cap.suffix_buf[:cap.suffix_len]), "")
		testing.expect_value(t, string(cap.id_buf[:cap.id_len]), "42")

		dispatch(t, &env, &root, "/api/files/dir/a.txt", &cap)
		testing.expect_value(t, cap.matched, "api-files")
		testing.expect_value(t, string(cap.target_buf[:cap.target_len]), "/api/files/dir/a.txt")
		testing.expect_value(t, string(cap.suffix_buf[:cap.suffix_len]), "/dir/a.txt")
	}
}

@(test)
test_subrouter_middleware_user_data_preserved :: proc(t: ^testing.T) {
	Mw_State :: struct {
		orig_user_data: rawptr,
		inner_called:   bool,
		defer_called:   bool,
		after_ud_ok:    bool,
		defer_ud_ok:    bool,
	}

	env: Test_Env
	test_env_init(&env)
	defer test_env_destroy(&env)

	st: Mw_State
	st.orig_user_data = &st

	api: http.Router
	defer http.router_destroy(api)
	http.route_get(&api, "/items", http.handler(&st, proc(user_data: rawptr, ctx: ^http.Ctx) {
		st := (^Mw_State)(user_data)
		st.inner_called = true
		ctx.res.status  = .OK
		http.set_content_length_header(ctx, 0)
		http._write_response_heading(ctx)
		ctx.res._state = .Sent
	}))

	mw := http.handler(&st, proc(user_data: rawptr, ctx: ^http.Ctx, next: []http.Handler) {
		st := (^Mw_State)(user_data)

		_ = http.context_add(ctx, user_data)
		_ = http.response_defer(ctx, proc(ctx: ^http.Ctx) {
			ud := http.context_get(ctx, rawptr)^
			st := (^Mw_State)(ud)
			st.defer_called = true
			st.defer_ud_ok  = ud == st.orig_user_data
		})

		http.handle(next, ctx)

		st.after_ud_ok = user_data == st.orig_user_data
	})

	root: http.Router
	defer http.router_destroy(root)
	http.route_all(&root, "/api/*", mw, http.router(&api))

	c: http.Connection
	test_conn_init(t, &c, &env, init_budgets = false)
	defer test_conn_destroy(&c)

	c.scanner.is_pumping    = true
	c.res._state            = .Handling
	c.res.budget.max        = 0
	c.res._sends            = 0
	c.req.has_consumed_body = true
	c.req.line = {method = .Get, target = "/api/items", version = {1, 1}}

	http.handle({http.router(&root)}, &c.ctx)
	http._check_send_done(&c)

	testing.expect(t, st.inner_called, "expected inner sub-router route to execute")
	testing.expect(t, st.defer_called, "expected response_defer to execute")
	testing.expect(t, st.after_ud_ok, "expected middleware user_data preserved after sub-router dispatch")
	testing.expect(t, st.defer_ud_ok, "expected middleware user_data preserved in response_defer")
}

@(test)
test_route_middleware_chain_order_short_circuit_and_cleanup :: proc(t: ^testing.T) {
	env: Test_Env
	test_env_init(&env)
	defer test_env_destroy(&env)

	Chain_Log :: struct {
		events: [8]string,
		count:  int,
		block:  bool,
	}

	record :: proc(log_st: ^Chain_Log, label: string) {
		log_st.events[log_st.count] = label
		log_st.count += 1
	}

	mw1 := proc(user_data: rawptr, ctx: ^http.Ctx, next: []http.Handler) {
		st := (^Chain_Log)(user_data)
		record(st, "mw1:before")
		http.handle(next, ctx)
		record(st, "mw1:after")
	}
	mw2 := proc(user_data: rawptr, ctx: ^http.Ctx, next: []http.Handler) {
		st := (^Chain_Log)(user_data)
		record(st, "mw2:before")
		if st.block {
			ctx.res.status = .Forbidden
			http._write_response_heading(ctx)
			ctx.res._state = .Sent
			return
		}
		http.handle(next, ctx)
		record(st, "mw2:after")
	}
	endpoint := proc(user_data: rawptr, ctx: ^http.Ctx) {
		st := (^Chain_Log)(user_data)
		record(st, "endpoint")
		ctx.res.status = .OK
		http._write_response_heading(ctx)
		ctx.res._state = .Sent
	}

	track: mem.Tracking_Allocator
	test_tracking_init(&track)
	defer mem.tracking_allocator_destroy(&track)

	st: Chain_Log
	{
		r := http.router_make(mem.tracking_allocator(&track))
		defer http.router_destroy(r)

		http.route_get(&r, "/chain", http.handler(&st, mw1), http.handler(&st, mw2), http.handler(&st, endpoint))
		http.route_all(&r, "/prefix/*", http.handler(&st, mw1), http.handler(&st, endpoint))

		run_req :: proc(t: ^testing.T, env: ^Test_Env, r: ^http.Router, target: string) -> http.Status {
			c: http.Connection
			test_conn_init(t, &c, env, mock_send = true, init_budgets = false)
			defer test_conn_destroy(&c)
			c.req.has_consumed_body = true
			c.req.line = {method = .Get, target = target, version = {1, 1}}

			http.handle({http.router(r)}, &c.ctx)
			return c.res.status
		}

		// 1. Full middleware chain runs in order (before -> inner -> after).
		testing.expect_value(t, run_req(t, &env, &r, "/chain"), http.Status.OK)
		expect_slice(t, st.events[:st.count], []string{"mw1:before", "mw2:before", "endpoint", "mw2:after", "mw1:after"})

		// 2. Short-circuiting in mw2 skips endpoint and mw2:after while mw1:after still runs.
		st = {block = true}
		testing.expect_value(t, run_req(t, &env, &r, "/chain"), http.Status.Forbidden)
		expect_slice(t, st.events[:st.count], []string{"mw1:before", "mw2:before", "mw1:after"})

		// 3. Prefix wildcard route also runs multi-handler chain.
		st = {}
		testing.expect_value(t, run_req(t, &env, &r, "/prefix/hello"), http.Status.OK)
		expect_slice(t, st.events[:st.count], []string{"mw1:before", "endpoint", "mw1:after"})

		// 4. Non-origin-form targets and malformed percent-escapes respond 404 without panicking or leaking.
		for target in ([?]string{"?", "", "foo", "http://example.com/a", "*", "/prefix/%%", "/prefix/%2", "/prefix/%ZZ", "/prefix/%0x1"}) {
			testing.expect_value(t, run_req(t, &env, &r, target), http.Status.Not_Found)
		}
	}

	// 5. Registering a :param node interleaved with another :param name reuses the existing node.
	{
		r := http.router_make(mem.tracking_allocator(&track))
		defer http.router_destroy(r)

		matched: [2]string
		h_a1 := http.handler(&matched, proc(ud: rawptr, ctx: ^http.Ctx) {
			(^[2]string)(ud)^ = {"a1", http.route_param(ctx, "a")}
			ctx.res.status = .OK
		})
		h_b2 := http.handler(&matched, proc(ud: rawptr, ctx: ^http.Ctx) {
			(^[2]string)(ud)^ = {"b2", http.route_param(ctx, "b")}
			ctx.res.status = .OK
		})
		h_a3 := http.handler(&matched, proc(ud: rawptr, ctx: ^http.Ctx) {
			(^[2]string)(ud)^ = {"a3", http.route_param(ctx, "a")}
			ctx.res.status = .OK
		})

		http.route_get(&r, "/:a/1", h_a1)
		http.route_get(&r, "/:b/2", h_b2)
		http.route_get(&r, "/:a/3", h_a3)

		// Exactly two param children (":a" and ":b") rather than duplicate ":a" siblings.
		testing.expect_value(t, len(r.routes[.Get].segments[0].segments), 2)

		run_param_req :: proc(t: ^testing.T, env: ^Test_Env, r: ^http.Router, target: string) -> http.Status {
			c: http.Connection
			test_conn_init(t, &c, env, mock_send = true, init_budgets = false)
			defer test_conn_destroy(&c)
			c.req.has_consumed_body = true
			c.req.line = {method = .Get, target = target, version = {1, 1}}
			http.handle({http.router(r)}, &c.ctx)
			return c.res.status
		}

		testing.expect_value(t, run_param_req(t, &env, &r, "/x/1"), http.Status.OK)
		testing.expect_value(t, matched, [2]string{"a1", "x"})
		testing.expect_value(t, run_param_req(t, &env, &r, "/y/2"), http.Status.OK)
		testing.expect_value(t, matched, [2]string{"b2", "y"})
		testing.expect_value(t, run_param_req(t, &env, &r, "/z/3"), http.Status.OK)
		testing.expect_value(t, matched, [2]string{"a3", "z"})
	}

	testing.expect_value(t, track.current_memory_allocated, 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_router_dotdot_and_encoded_slash :: proc(t: ^testing.T) {
	env: Test_Env
	test_env_init(&env)
	defer test_env_destroy(&env)

	track: mem.Tracking_Allocator
	test_tracking_init(&track)
	defer mem.tracking_allocator_destroy(&track)

	Capture :: struct {
		matched:    string,
		param_buf:  [64]byte,
		param_len:  int,
		param2_buf: [64]byte,
		param2_len: int,
		target_buf: [128]byte,
		target_len: int,
		suffix_buf: [128]byte,
		suffix_len: int,
	}

	dispatch :: proc(t: ^testing.T, env: ^Test_Env, r: ^http.Router, method: http.Method, raw_target: string, cap: ^Capture) -> (status: http.Status, allow: string, has_allow: bool) {
		cap^ = {}
		c: http.Connection
		test_conn_init(t, &c, env, mock_send = true, init_budgets = false)
		defer test_conn_destroy(&c)
		c.req.has_consumed_body = true
		c.req.line = {method = method, target = raw_target, version = {1, 1}}

		http.handle({http.router(r)}, &c.ctx)
		allow_val, ok := http.headers_get(c.res.headers, .Allow)
		if ok {
			allow = strings.clone(allow_val, context.temp_allocator)
		}
		return c.res.status, allow, ok
	}

	// 1. ".." segments (raw and percent-encoded) are rejected with 404 across static, param, wildcard, and sub-router routes,
	// while legitimate dot-containing names still match.
	{
		cap: Capture
		api := http.router_make(mem.tracking_allocator(&track))
		defer http.router_destroy(api)
		http.route_get(&api, "/users/:id", http.handler(&cap, proc(ud: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(ud)
			st.matched   = "api-user"
			st.param_len = copy(st.param_buf[:], http.route_param(ctx, "id"))
			ctx.res.status = .OK
			http.respond(ctx)
		}))

		r := http.router_make(mem.tracking_allocator(&track))
		defer http.router_destroy(r)
		http.route_get(&r, "/a/b", http.handler(&cap, proc(ud: rawptr, ctx: ^http.Ctx) {
			(^Capture)(ud).matched = "static"
			ctx.res.status = .OK
			http.respond(ctx)
		}))
		http.route_get(&r, "/users/:id", http.handler(&cap, proc(ud: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(ud)
			st.matched   = "user"
			st.param_len = copy(st.param_buf[:], http.route_param(ctx, "id"))
			ctx.res.status = .OK
			http.respond(ctx)
		}))
		http.route_get(&r, "/static/*", http.handler(&cap, proc(ud: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(ud)
			st.matched    = "static-wild"
			st.suffix_len = copy(st.suffix_buf[:], http.route_suffix(ctx))
			ctx.res.status = .OK
			http.respond(ctx)
		}))
		http.route_all(&r, "/api/*", http.router(&api))

		for target in ([?]string{
			"/..",
			"/a/..",
			"/a/../b",
			"/a/../",
			"/users/..",
			"/users/%2e%2e",
			"/users/%2E%2E",
			"/users/.%2e",
			"/users/%2e.",
			"/static/../secret",
			"/static/a/../b",
			"/static/a/%2e%2e/b",
			"/api/users/..",
			"/users/.",
			"/users/%2e",
			"/users/a%2F.%2Fb",
			"/users/..%2F..%2Fetc%2Fpasswd",
			"/users/..%5C..%5CWindows%5Cwin.ini",
			"/users/..\\secret",
			"/users/a%5Cb",
			"/users/foo%00bar",
			"/users/foo%0abar",
			"/users/foo%7fbar",
		}) {
			st, _, has_allow := dispatch(t, &env, &r, .Get, target, &cap)
			testing.expectf(t, st == .Not_Found, "expected 404 for %q, got %v", target, st)
			testing.expectf(t, !has_allow, "unexpected Allow header for %q", target)
			testing.expectf(t, cap.matched == "", "expected no handler invoked for %q, got %q", target, cap.matched)

			post_st, _, post_allow := dispatch(t, &env, &r, .Post, target, &cap)
			testing.expectf(t, post_st == .Not_Found, "expected 404 on POST for %q, got %v", target, post_st)
			testing.expectf(t, !post_allow, "unexpected Allow header on POST for %q", target)
		}

		for tc in ([?]struct{target, matched, param, suffix: string}{
			{"/users/...",          "user",        "...",     ""},
			{"/users/a..b",         "user",        "a..b",    ""},
			{"/users/..hidden",     "user",        "..hidden",""},
			{"/static/foo..bar.txt","static-wild", "",        "/foo..bar.txt"},
		}) {
			st, _, _ := dispatch(t, &env, &r, .Get, tc.target, &cap)
			testing.expect_value(t, st, http.Status.OK)
			testing.expect_value(t, cap.matched, tc.matched)
			testing.expect_value(t, string(cap.param_buf[:cap.param_len]), tc.param)
			testing.expect_value(t, string(cap.suffix_buf[:cap.suffix_len]), tc.suffix)
		}
	}

	// 2. %2F stays within a single segment (split before percent-decoding).
	{
		cap: Capture
		r := http.router_make(mem.tracking_allocator(&track))
		defer http.router_destroy(r)

		http.route_get(&r, "/repos/:owner/:name", http.handler(&cap, proc(ud: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(ud)
			st.matched    = "owner-name"
			st.param_len  = copy(st.param_buf[:],  http.route_param(ctx, "owner"))
			st.param2_len = copy(st.param2_buf[:], http.route_param(ctx, "name"))
			st.target_len = copy(st.target_buf[:], http.route_target(ctx))
			ctx.res.status = .OK
			http.respond(ctx)
		}))

		st_ok, _, _ := dispatch(t, &env, &r, .Get, "/repos/a/b", &cap)
		testing.expect_value(t, st_ok, http.Status.OK)
		testing.expect_value(t, cap.matched, "owner-name")
		testing.expect_value(t, string(cap.param_buf[:cap.param_len]), "a")
		testing.expect_value(t, string(cap.param2_buf[:cap.param2_len]), "b")

		for target in ([?]string{"/repos/a%2Fb", "/repos/a%2fb"}) {
			st, _, has_allow := dispatch(t, &env, &r, .Get, target, &cap)
			testing.expectf(t, st == .Not_Found, "expected 404 for %q against :owner/:name, got %v", target, st)
			testing.expect(t, !has_allow)
		}
		st_post_404, _, has_post_allow := dispatch(t, &env, &r, .Post, "/repos/a%2Fb", &cap)
		testing.expect_value(t, st_post_404, http.Status.Not_Found)
		testing.expect(t, !has_post_allow)

		// Add single-segment /repos/:repo route; %2F now matches :repo with decoded "a/b".
		http.route_get(&r, "/repos/:repo", http.handler(&cap, proc(ud: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(ud)
			st.matched    = "single-repo"
			st.param_len  = copy(st.param_buf[:],  http.route_param(ctx, "repo"))
			st.target_len = copy(st.target_buf[:], http.route_target(ctx))
			ctx.res.status = .OK
			http.respond(ctx)
		}))

		for target in ([?]string{"/repos/a%2Fb", "/repos/a%2Fb/"}) {
			st, _, _ := dispatch(t, &env, &r, .Get, target, &cap)
			testing.expect_value(t, st, http.Status.OK)
			testing.expect_value(t, cap.matched, "single-repo")
			testing.expect_value(t, string(cap.param_buf[:cap.param_len]), "a/b")
			testing.expect_value(t, string(cap.target_buf[:cap.target_len]), "/repos/a/b/" if strings.has_suffix(target, "/") else "/repos/a/b")
		}

		st_post_405, allow_405, has_405 := dispatch(t, &env, &r, .Post, "/repos/a%2Fb", &cap)
		testing.expect_value(t, st_post_405, http.Status.Method_Not_Allowed)
		testing.expect(t, has_405 && allow_405 == "GET, HEAD")

		st_enc_static, _, _ := dispatch(t, &env, &r, .Get, "/%72epos/a%2Fb", &cap)
		testing.expect_value(t, st_enc_static, http.Status.OK)
		testing.expect_value(t, cap.matched, "single-repo")
		testing.expect_value(t, string(cap.param_buf[:cap.param_len]), "a/b")

		st_dotdot_slash, _, has_dotdot_allow := dispatch(t, &env, &r, .Get, "/repos/..%2Fb", &cap)
		testing.expect_value(t, st_dotdot_slash, http.Status.Not_Found)
		testing.expect(t, !has_dotdot_allow)

		st_two_seg, _, _ := dispatch(t, &env, &r, .Get, "/repos/a/b", &cap)
		testing.expect_value(t, st_two_seg, http.Status.OK)
		testing.expect_value(t, cap.matched, "owner-name")
		testing.expect_value(t, string(cap.param_buf[:cap.param_len]), "a")
		testing.expect_value(t, string(cap.param2_buf[:cap.param2_len]), "b")

		// Wildcard route_suffix decodes %2F on access.
		http.route_get(&r, "/static/*", http.handler(&cap, proc(ud: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(ud)
			st.matched    = "wild"
			st.suffix_len = copy(st.suffix_buf[:], http.route_suffix(ctx))
			ctx.res.status = .OK
			http.respond(ctx)
		}))
		st_wild, _, _ := dispatch(t, &env, &r, .Get, "/static/a%2Fb.txt", &cap)
		testing.expect_value(t, st_wild, http.Status.OK)
		testing.expect_value(t, cap.matched, "wild")
		testing.expect_value(t, string(cap.suffix_buf[:cap.suffix_len]), "/a/b.txt")
	}

	// 3. Sub-router mounted at /api/* preserves %2F across the outer wildcard boundary.
	{
		cap: Capture
		api := http.router_make(mem.tracking_allocator(&track))
		defer http.router_destroy(api)

		http.route_get(&api, "/repos/:repo", http.handler(&cap, proc(ud: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(ud)
			st.matched   = "sub-repo"
			st.param_len = copy(st.param_buf[:], http.route_param(ctx, "repo"))
			ctx.res.status = .OK
			http.respond(ctx)
		}))
		http.route_get(&api, "/repos/:owner/:name", http.handler(&cap, proc(ud: rawptr, ctx: ^http.Ctx) {
			st := (^Capture)(ud)
			st.matched    = "sub-owner-name"
			st.param_len  = copy(st.param_buf[:],  http.route_param(ctx, "owner"))
			st.param2_len = copy(st.param2_buf[:], http.route_param(ctx, "name"))
			ctx.res.status = .OK
			http.respond(ctx)
		}))

		root := http.router_make(mem.tracking_allocator(&track))
		defer http.router_destroy(root)
		http.route_all(&root, "/api/*", http.router(&api))

		st1, _, _ := dispatch(t, &env, &root, .Get, "/api/repos/a%2Fb", &cap)
		testing.expect_value(t, st1, http.Status.OK)
		testing.expect_value(t, cap.matched, "sub-repo")
		testing.expect_value(t, string(cap.param_buf[:cap.param_len]), "a/b")

		st2, _, _ := dispatch(t, &env, &root, .Get, "/api/repos/a/b", &cap)
		testing.expect_value(t, st2, http.Status.OK)
		testing.expect_value(t, cap.matched, "sub-owner-name")
		testing.expect_value(t, string(cap.param_buf[:cap.param_len]), "a")
		testing.expect_value(t, string(cap.param2_buf[:cap.param2_len]), "b")
	}

	testing.expect_value(t, track.current_memory_allocated, 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
