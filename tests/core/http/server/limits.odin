package test_core_http_server

import "core:log"
import "core:mem"
import "core:testing"
import "core:time"

import http "core:http/server"

@(test)
test_budget_init_and_queries :: proc(t: ^testing.T) {
	l := http.Limits{max_size = 100, min = 2 * time.Second, max = 10 * time.Second}
	b: http.Budget
	http.budget_init(&b, &l)

	testing.expect_value(t, b.limits, &l)
	testing.expect_value(t, b.max, 100)
	testing.expect_value(t, b.timeout, 2 * time.Second)

	http.budget_reset(&b, nil)
	testing.expect_value(t, b.max, -1)
	testing.expect_value(t, b.timeout, time.Duration(-1))
}

@(test)
test_budget_update :: proc(t: ^testing.T) {
	Test_Case :: struct {
		description:  string,
		input_budget: http.Budget,
		input_limits: http.Limits,
		transferred:  int,
		dur:          time.Duration,
		output:       http.Budget,
	}

	cases := [?]Test_Case{
		{
			description  = "1. Max size decreases correctly (not exhausted)",
			input_budget = {transferred = 0, total = 0, max = 1000, timeout = -1},
			input_limits = {max_size = 1000},
			transferred  = 400,
			dur          = time.Second,
			output       = {transferred = 400, total = time.Second, max = 600, timeout = -1},
		},
		{
			description  = "2. Max size hits zero when limit is exceeded",
			input_budget = {transferred = 500, total = time.Second, max = 200, timeout = -1},
			input_limits = {max_size = 700},
			transferred  = 300,
			dur          = time.Second,
			output       = {transferred = 800, total = 2 * time.Second, max = 0, timeout = -1},
		},
		{
			description  = "3. Slow burst below min_rate drains leaky bucket gradually without instant kill",
			input_budget = {transferred = 0, total = 0, max = -1, timeout = 20 * time.Second},
			input_limits = {min = 20 * time.Second, min_rate = 500, rate_add = time.Second},
			transferred  = 400, // Grants +800ms, consumed 1s -> net -200ms.
			dur          = time.Second,
			output       = {transferred = 400, total = time.Second, max = -1, timeout = 19 * time.Second + 800 * time.Millisecond},
		},
		{
			description  = "4. Meets min rate from partially drained bucket, timeout refills by net credit",
			input_budget = {transferred = 0, total = 5 * time.Second, max = -1, timeout = 15 * time.Second},
			input_limits = {min = 20 * time.Second, min_rate = 500, rate_add = time.Second},
			transferred  = 1000, // Grants +2 seconds, consumed 1 second. Net +1.
			dur          = time.Second,
			output       = {transferred = 1000, total = 6 * time.Second, max = -1, timeout = 16 * time.Second},
		},
		{
			description  = "4b. Large fast burst cannot bank credit beyond min",
			input_budget = {transferred = 0, total = 0, max = 10 * mem.Megabyte, timeout = 20 * time.Second},
			input_limits = {max_size = 10 * mem.Megabyte, min = 20 * time.Second, min_rate = 500, rate_add = time.Second},
			transferred  = 9_900_000,
			dur          = 10 * time.Millisecond,
			output       = {transferred = 9_900_000, total = 10 * time.Millisecond, max = 10 * mem.Megabyte - 9_900_000, timeout = 20 * time.Second},
		},
		{
			description  = "5. Timeout completely consumed (hits zero and returns)",
			input_budget = {transferred = 0, total = 0, max = -1, timeout = 5 * time.Second},
			input_limits = {min = 5 * time.Second},
			transferred  = 1000,
			dur          = 6 * time.Second,
			output       = {transferred = 1000, total = 6 * time.Second, max = -1, timeout = 0},
		},
		{
			description  = "6. Timeout bonus granted but clamped by absolute max total",
			input_budget = {transferred = 0, total = 30 * time.Second, max = -1, timeout = 20 * time.Second},
			input_limits = {min = 20 * time.Second, max = 40 * time.Second, min_rate = 500, rate_add = time.Second},
			transferred  = 5000,
			dur          = 5 * time.Second,
			output       = {transferred = 5000, total = 35 * time.Second, max = -1, timeout = 5 * time.Second},
		},
		{
			description  = "7. Immediate transfer (dur=0) grants fractional time up to min",
			input_budget = {transferred = 0, total = 0, max = -1, timeout = 15 * time.Second},
			input_limits = {min = 20 * time.Second, min_rate = 500, rate_add = time.Second},
			transferred  = 100,
			dur          = 0,
			output       = {transferred = 100, total = 0, max = -1, timeout = 15 * time.Second + 200 * time.Millisecond},
		},
		{
			description  = "8. Absolute max perfectly exhausted (timeout goes to 0)",
			input_budget = {transferred = 0, total = 38 * time.Second, max = -1, timeout = 5 * time.Second},
			input_limits = {max = 40 * time.Second},
			transferred  = 1000,
			dur          = 2 * time.Second,
			output       = {transferred = 1000, total = 40 * time.Second, max = -1, timeout = 0},
		},
	}

	for &c in cases {
		c.input_budget.limits = &c.input_limits
		c.output.limits       = &c.input_limits
		http.budget_update(&c.input_budget, c.transferred, c.dur)
		if !testing.expect_value(t, c.input_budget, c.output) {
			log.errorf("FAIL: %s", c.description)
		}
	}
}

@(test)
test_server_options_default_and_no_limits :: proc(t: ^testing.T) {
	default_server := http.server_make({})
	testing.expect_value(t, http.DEFAULT_HEADERS_LIMITS.max_size, 64 * mem.Kilobyte)
	testing.expect_value(t, http.DEFAULT_BODY_LIMITS.max_size, 10 * mem.Megabyte)
	testing.expect_value(t, default_server.opts.request_limits, http.DEFAULT_HEADERS_LIMITS)
	testing.expect_value(t, default_server.opts.body_limits, http.DEFAULT_BODY_LIMITS)
	testing.expect_value(t, default_server.opts.response_limits, http.DEFAULT_SEND_LIMITS)
	testing.expect_value(t, default_server.opts.max_headers, http.DEFAULT_MAX_HEADERS)

	custom_limits := http.Limits{max_size = 1234, min = 5 * time.Second}
	unlimited_server := http.server_make({
		request_limits  = custom_limits,
		body_limits     = http.NO_LIMITS,
		response_limits = http.NO_LIMITS,
	})
	testing.expect_value(t, unlimited_server.opts.request_limits, custom_limits)
	testing.expect_value(t, unlimited_server.opts.body_limits, http.NO_LIMITS)
	testing.expect_value(t, unlimited_server.opts.response_limits, http.NO_LIMITS)

	b: http.Budget
	http.budget_init(&b, &http.NO_LIMITS)
	testing.expect_value(t, b.max, -1)
	testing.expect_value(t, b.timeout, time.Duration(-1))

	http.budget_update(&b, 1_000_000, 10 * time.Minute)
	testing.expect_value(t, b.max, -1)
	testing.expect_value(t, b.timeout, time.Duration(-1))

	// Partial Limits keep defaults for unset groups (size vs timeouts) and allow -1 to opt out individually.
	partial_server := http.server_make({
		request_limits  = {min = 5 * time.Second},
		body_limits     = {max_size = 50 * mem.Megabyte},
		response_limits = {max_size = 1024, min = -1},
	})
	testing.expect_value(t, partial_server.opts.request_limits, http.Limits{
		max_size = http.DEFAULT_HEADERS_LIMITS.max_size,
		min      = 5 * time.Second,
	})
	testing.expect_value(t, partial_server.opts.body_limits, http.Limits{
		max_size = 50 * mem.Megabyte,
		min      = http.DEFAULT_BODY_LIMITS.min,
		max      = http.DEFAULT_BODY_LIMITS.max,
		min_rate = http.DEFAULT_BODY_LIMITS.min_rate,
		rate_add = http.DEFAULT_BODY_LIMITS.rate_add,
	})
	testing.expect_value(t, partial_server.opts.response_limits, http.Limits{
		max_size = 1024,
		min      = -1,
	})

	rate_only_server := http.server_make({
		body_limits = {min_rate = 10 * mem.Kilobyte},
	})
	testing.expect_value(t, rate_only_server.opts.body_limits, http.Limits{
		max_size = http.DEFAULT_BODY_LIMITS.max_size,
		min      = http.DEFAULT_BODY_LIMITS.min,
		max      = http.DEFAULT_BODY_LIMITS.max,
		min_rate = 10 * mem.Kilobyte,
		rate_add = http.DEFAULT_BODY_LIMITS.rate_add,
	})
}

@(test)
test_per_request_and_response_limits_overrides :: proc(t: ^testing.T) {
	// 1. Fresh state with pointer overload (zero-alloc, points directly to caller's Limits).
	req: http.Request
	l_fresh := http.Limits{
		max_size = 1000,
		min      = 10 * time.Second,
		max      = 30 * time.Second,
		min_rate = 500,
		rate_add = time.Second,
	}
	http.request_set_limits(&req, &l_fresh)
	testing.expect_value(t, req.budget.limits, &l_fresh)
	testing.expect_value(t, req.budget.limits^, l_fresh)
	testing.expect_value(t, req.budget.max, 1000)
	testing.expect_value(t, req.budget.timeout, 10 * time.Second)

	res: http.Response
	http.response_set_limits(&res, &l_fresh)
	testing.expect_value(t, res.budget.limits, &l_fresh)
	testing.expect_value(t, res.budget.limits^, l_fresh)
	testing.expect_value(t, res.budget.max, 1000)
	testing.expect_value(t, res.budget.timeout, 10 * time.Second)

	// 2. Partially transferred state accounts for transferred bytes & elapsed duration.
	req.budget.transferred = 1000
	req.budget.total = 3 * time.Second
	l_override := http.Limits{
		max_size = 5000,
		min      = 10 * time.Second,
		max      = 20 * time.Second,
		min_rate = 500,
		rate_add = time.Second,
	}
	http.request_set_limits(&req, &l_override)
	testing.expect_value(t, req.budget.limits, &l_override)
	testing.expect_value(t, req.budget.max, 4000)
	testing.expect_value(t, req.budget.timeout, 9 * time.Second)

	// Large prior transfer cannot push recomputed timeout above limits.min.
	req.budget.transferred = 10 * mem.Megabyte
	req.budget.total = time.Second
	l_no_max := http.Limits{min = 10 * time.Second, min_rate = 500, rate_add = time.Second}
	http.request_set_limits(&req, &l_no_max)
	testing.expect_value(t, req.budget.timeout, 10 * time.Second)

	// Overriding to a smaller max_size than already transferred floors max at 0.
	l_small := http.Limits{max_size = 500, min = 5 * time.Second, max = 4 * time.Second}
	res.budget.transferred = 600
	res.budget.total = 5 * time.Second
	http.response_set_limits(&res, &l_small)
	testing.expect_value(t, res.budget.limits, &l_small)
	testing.expect_value(t, res.budget.max, 0)
	testing.expect_value(t, res.budget.timeout, time.Duration(0))

	// Overriding to NO_LIMITS via pointer clears both limits regardless of prior usage.
	l_unlimited := http.NO_LIMITS
	http.request_set_limits(&req, &l_unlimited)
	testing.expect_value(t, req.budget.max, -1)
	testing.expect_value(t, req.budget.timeout, time.Duration(-1))

	// 3. Body size checks honor request_set_limits overrides in both directions.
	env: Test_Env
	test_env_init(&env)
	defer test_env_destroy(&env)

	Body_Check :: struct {
		done: bool,
		len:  int,
	}

	// Loosening: initial tight limit (8 bytes) lifted via request_set_limits allows 16-byte body.
	{
		c: http.Connection
		test_conn_init(t, &c, &env, payload = "0123456789abcdef", mock_handling = true, init_budgets = false)
		defer test_conn_destroy(&c)

		tight := http.Limits{max_size = 8}
		http.budget_reset(&c.req.budget, &tight)
		test_req_set_headers(t, &c, {{"Host", "localhost"}, {"Content-Length", "16"}})

		req_unlimited := http.NO_LIMITS
		http.request_set_limits(&c.req, &req_unlimited)
		testing.expect_value(t, c.req.budget.limits, &req_unlimited)
		testing.expect_value(t, c.req.budget.max, -1)

		res_custom := http.Limits{max_size = 42, min = 3 * time.Second}
		http.response_set_limits(&c.res, &res_custom)
		testing.expect_value(t, c.res.budget.limits, &res_custom)
		testing.expect_value(t, c.res.budget.max, 42)
		testing.expect_value(t, c.res.budget.timeout, 3 * time.Second)

		chk := http.context_add(&c.ctx, Body_Check{})
		http.body(&c.ctx, proc(ctx: ^http.Ctx, body: []byte, is_partial: bool) {
			chk := http.context_get(ctx, Body_Check)
			chk.len += len(body)
			if !is_partial {
				chk.done = true
			}
		})
		testing.expect(t, chk.done)
		testing.expect_value(t, chk.len, 16)
	}

	// Tightening: DEFAULT_BODY_LIMITS reduced via request_set_limits rejects 16-byte body with 413.
	{
		c: http.Connection
		test_conn_init(t, &c, &env, mock_handling = true, init_budgets = false)
		defer test_conn_destroy(&c)

		default_body := http.DEFAULT_BODY_LIMITS
		http.budget_reset(&c.req.budget, &default_body)
		test_req_set_headers(t, &c, {{"Host", "localhost"}, {"Content-Length", "16"}})

		req_tight := http.Limits{max_size = 8}
		http.request_set_limits(&c.req, &req_tight)
		testing.expect_value(t, c.req.budget.limits, &req_tight)
		http.body(&c.ctx, proc(ctx: ^http.Ctx, body: []byte, is_partial: bool) {})
		testing.expect_value(t, c.res.status, http.Status.Payload_Too_Large)
		testing.expect(t, c.res._state == .Error)
	}
}
