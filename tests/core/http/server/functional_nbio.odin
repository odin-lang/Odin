#+build windows, linux, darwin
package test_core_http_server

import "base:runtime"
import "base:sanitizer"

import "core:container/xar"
import "core:log"
import "core:nbio"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

import http "core:http/server"

nbio_make_tcp_pair :: proc(t: ^testing.T, listen_sock: nbio.TCP_Socket, endpoint: nbio.Endpoint) -> (accepted, peer: nbio.TCP_Socket, ok: bool) {
	Accept_State :: struct {
		done:   bool,
		err:    nbio.Accept_Error,
		client: nbio.TCP_Socket,
	}
	Dial_State :: struct {
		done: bool,
		err:  nbio.Network_Error,
		sock: nbio.TCP_Socket,
	}
	a_st: Accept_State
	d_st: Dial_State

	nbio.accept_poly(listen_sock, &a_st, proc(op: ^nbio.Operation, st: ^Accept_State) {
		st.err    = op.accept.err
		st.client = op.accept.client
		st.done   = true
	})
	nbio.dial_poly(endpoint, &d_st, proc(op: ^nbio.Operation, st: ^Dial_State) {
		st.err  = op.dial.err
		st.sock = op.dial.socket
		st.done = true
	})
	for !a_st.done || !d_st.done {
		nbio.tick()
	}
	if !testing.expect_value(t, a_st.err, nil) || !testing.expect_value(t, d_st.err, nil) {
		return
	}
	return a_st.client, d_st.sock, true
}

nbio_close_socket :: proc(sock: nbio.TCP_Socket) {
	closed: bool
	nbio.close_poly(sock, &closed, proc(_: ^nbio.Operation, closed: ^bool) { closed^ = true })
	nbio.run_until(&closed)
}

nbio_tick_until :: proc(timeout: time.Duration, state: ^$T, done: proc(^T) -> bool) -> (completed: bool) {
	timed_out := false
	guard := nbio.timeout_poly(timeout, &timed_out, proc(_: ^nbio.Operation, timed_out: ^bool) {
		timed_out^ = true
	})
	for !timed_out && !done(state) {
		nbio.tick()
	}
	if !timed_out {
		nbio.remove(guard)
	}
	return !timed_out
}

Test_Server :: struct {
	server:      http.Server,
	thread:      ^thread.Thread,
	ready:       sync.One_Shot_Event,
	listen_err:  http.Error,
	serve_err:   http.Serve_Error,
	finished_at: time.Time,
}

start_test_server_existing :: proc(
	t:   ^testing.T,
	ts:  ^Test_Server,
	loc := #caller_location,
) -> (port: int, ok: bool) {
	ts.thread = thread.create_and_start_with_poly_data(ts, proc(ts: ^Test_Server) {
		defer if context.temp_allocator.procedure == runtime.default_temp_allocator_proc {
			runtime.default_temp_allocator_destroy(auto_cast context.temp_allocator.data)
		}

		ts.listen_err = http.listen(&ts.server)
		sync.one_shot_event_signal(&ts.ready)
		if ts.listen_err != nil {
			return
		}
		defer http.server_destroy(&ts.server)

		ts.serve_err   = http.serve(&ts.server)
		ts.finished_at = time.now()
	}, init_context = context)
	if !testing.expect(t, ts.thread != nil, "expected test server thread created", loc = loc) {
		return 0, false
	}

	sync.one_shot_event_wait(&ts.ready)
	if !testing.expect_value(t, ts.listen_err, nil, loc) {
		thread.join(ts.thread)
		thread.destroy(ts.thread)
		ts.thread = nil
		return 0, false
	}
	if !testing.expect(t, ts.server.endpoint.port > 0, "expected listen to populate bound endpoint port", loc = loc) {
		stop_test_server(t, ts, loc = loc)
		return 0, false
	}
	return ts.server.endpoint.port, true
}

start_test_server :: proc(
	t:          ^testing.T,
	ts:         ^Test_Server,
	opts:       http.Options,
	allocator  := context.allocator,
	loc        := #caller_location,
) -> (port: int, ok: bool) {
	opts := opts
	if opts.address == {} {
		opts.address = nbio.IP4_Loopback
	}
	if opts.port == nil {
		opts.port = http.OS_ASSIGNED_PORT
	}
	if opts.thread_count == 0 {
		opts.thread_count = 1
	}

	ts^ = Test_Server{
		server = http.server_make(opts, allocator),
	}
	return start_test_server_existing(t, ts, loc)
}

stop_test_server :: proc(
	t:                ^testing.T,
	ts:               ^Test_Server,
	trigger_shutdown := true,
	loc              := #caller_location,
) -> (finished_at: time.Time) {
	if ts.thread == nil {
		return ts.finished_at
	}
	if trigger_shutdown {
		http.shutdown(&ts.server)
	}
	thread.join(ts.thread)
	thread.destroy(ts.thread)
	ts.thread = nil
	testing.expect_value(t, ts.serve_err, nil, loc)
	return ts.finished_at
}

@(test)
test_accept_error_recovery_and_oom_cleanup :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second)

	if acq_err := nbio.acquire_thread_event_loop(); !testing.expect_value(t, acq_err, nil) {
		return
	}
	defer nbio.release_thread_event_loop()

	listen_sock, listen_err := nbio.listen_tcp(nbio.Endpoint{nbio.IP4_Loopback, 0})
	if !testing.expect_value(t, listen_err, nil) {
		return
	}
	defer nbio_close_socket(listen_sock)

	s := http.server_make({})
	thread := http.Thread{s = &s, id = 1}
	s.socket = listen_sock

	// 1. Transient error (.Aborted) immediately re-arms .Accept.
	{
		op: nbio.Operation
		op.accept.err = .Aborted
		http._on_accept(&op, &thread, 0)
		testing.expect(t, thread.accepts[0] != nil && thread.accepts[0].type == .Accept, "expected .Aborted to immediately re-arm accept")
		if thread.accepts[0] != nil {
			nbio.remove(thread.accepts[0])
			thread.accepts[0] = nil
		}
		nbio.tick(timeout = 0)
	}

	// With 16 connections per thread, one with more than that keeps 1 accept in flight and the others 3.
	s._connections = 16
	for c in ([][2]int{{17, 1}, {16, 3}}) {
		thread.active_connections = c[0]
		op: nbio.Operation
		op.accept.err = .Aborted
		http._on_accept(&op, &thread, 0)
		armed := 0
		for &accept in thread.accepts {
			if accept != nil {
				armed += 1
				nbio.remove(accept)
				accept = nil
			}
		}
		testing.expect_value(t, armed, c[1])
		nbio.tick(timeout = 0)
	}
	s._connections = 0
	thread.active_connections = 0

	// 2. Resource error (.Insufficient_Resources) schedules backoff timeout in accepts[0] and then re-arms .Accept.
	{
		op: nbio.Operation
		op.accept.err = .Insufficient_Resources
		http._on_accept(&op, &thread, 0)
		testing.expect(t, thread.accepts[0] != nil && thread.accepts[0].type == .Timeout, "expected .Insufficient_Resources to schedule backoff timer")

		done := nbio_tick_until(2 * time.Second, &thread, proc(th: ^http.Thread) -> bool {
			return th.accepts[0] != nil && th.accepts[0].type == .Accept
		})
		testing.expect(t, done, "timed out waiting for accept backoff timer to re-arm accept")
		testing.expect(t, thread.accepts[0] != nil && thread.accepts[0].type == .Accept, "expected backoff timer callback to re-arm accept")
		if thread.accepts[0] != nil {
			nbio.remove(thread.accepts[0])
			thread.accepts[0] = nil
		}
		nbio.tick(timeout = 0)
	}

	// 3. Permanent error (.Not_Listening) stops the accept loop, records the error, and triggers shutdown.
	{
		op: nbio.Operation
		op.accept.err = .Not_Listening
		prev_logger := context.logger
		context.logger = log.nil_logger()
		http._on_accept(&op, &thread, 0)
		context.logger = prev_logger
		testing.expect(t, thread.accepts[0] == nil, "expected fatal accept error not to re-arm accept")
		testing.expect(t, sync.atomic_load(&s.shutting_down), "expected fatal accept error to trigger shutdown")
		testing.expect_value(t, s._serve_err, http.Serve_Error(nbio.Accept_Error.Not_Listening))
		sync.atomic_store(&s.shutting_down, false)
		s._serve_err = nil
	}

	// 4. xar.push OOM closes accepted client socket (peer sees EOF) while keeping accept loop armed.
	{
		endpoint, endpoint_err := nbio.bound_endpoint(listen_sock)
		if !testing.expect_value(t, endpoint_err, nil) {
			return
		}

		Accept_State :: struct {
			done:   bool,
			err:    nbio.Accept_Error,
			client: nbio.TCP_Socket,
			ep:     nbio.Endpoint,
		}
		Dial_State :: struct {
			done: bool,
			err:  nbio.Network_Error,
			sock: nbio.TCP_Socket,
		}
		accept_st: Accept_State
		dial_st: Dial_State

		nbio.accept_poly(listen_sock, &accept_st, proc(op: ^nbio.Operation, st: ^Accept_State) {
			st.err    = op.accept.err
			st.client = op.accept.client
			st.ep     = op.accept.client_endpoint
			st.done   = true
		})
		nbio.dial_poly(endpoint, &dial_st, proc(op: ^nbio.Operation, st: ^Dial_State) {
			st.err  = op.dial.err
			st.sock = op.dial.socket
			st.done = true
		})
		for !accept_st.done || !dial_st.done {
			nbio.tick()
		}
		if !testing.expect_value(t, accept_st.err, nil) || !testing.expect_value(t, dial_st.err, nil) {
			return
		}
		defer nbio_close_socket(dial_st.sock)

		fa := Test_Fail_Allocator{fail = true}
		oom_thread := http.Thread{s = &s, id = 2}
		xar.init(&oom_thread.connections, test_fail_allocator(&fa))
		defer xar.freelist_destroy(&oom_thread.connections)

		fake_op: nbio.Operation
		fake_op.accept.client          = accept_st.client
		fake_op.accept.client_endpoint = accept_st.ep

		prev_logger := context.logger
		context.logger = log.nil_logger()
		http._on_accept(&fake_op, &oom_thread, 0)
		context.logger = prev_logger

		testing.expect(t, oom_thread.accepts[0] != nil && oom_thread.accepts[0].type == .Accept, "expected OOM on xar.push to keep accept armed")
		if oom_thread.accepts[0] != nil {
			nbio.remove(oom_thread.accepts[0])
			oom_thread.accepts[0] = nil
		}

		// Peer socket should immediately observe EOF/closed because _on_accept closed accept_st.client.
		Recv_State :: struct {
			done:     bool,
			received: int,
			err:      nbio.Recv_Error,
		}
		recv_st: Recv_State
		buf: [16]byte
		nbio.recv_poly(dial_st.sock, {buf[:]}, &recv_st, proc(op: ^nbio.Operation, st: ^Recv_State) {
			st.received = op.recv.received
			st.err      = op.recv.err
			st.done     = true
		}, timeout = time.Second)
		for !recv_st.done {
			nbio.tick()
		}
		testing.expect(t, recv_st.received == 0 && recv_st.err != nbio.Recv_Error(nbio.TCP_Recv_Error.Timeout), "expected peer socket to observe closed accepted connection")
	}
}

@(test)
test_dead_socket_send_error_skips_graceful_close :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second)

	if acq_err := nbio.acquire_thread_event_loop(); !testing.expect_value(t, acq_err, nil) {
		return
	}
	defer nbio.release_thread_event_loop()

	listen_sock, listen_err := nbio.listen_tcp(nbio.Endpoint{nbio.IP4_Loopback, 0})
	if !testing.expect_value(t, listen_err, nil) {
		return
	}
	defer nbio_close_socket(listen_sock)

	endpoint, endpoint_err := nbio.bound_endpoint(listen_sock)
	if !testing.expect_value(t, endpoint_err, nil) {
		return
	}

	env: Test_Env
	test_env_init(&env, with_connections = true)
	defer {
		nbio.tick(timeout = 0)
		test_env_destroy(&env)
	}

	// 1. Dead-socket TCP_Send_Error (.Connection_Closed) skips 500ms drain and destroys immediately.
	{
		accepted, peer, ok := nbio_make_tcp_pair(t, listen_sock, endpoint)
		if !ok { return }
		defer nbio_close_socket(peer)

		c := test_conn_push(t, &env, socket = accepted)
		c.res._state = .Sending
		c.res._sends = 1

		Defer_Flag :: distinct ^bool
		defer_ran := false
		http.context_add(&c.ctx, Defer_Flag(&defer_ran))
		http.response_defer(&c.ctx, proc(ctx: ^http.Ctx) {
			flag := http.context_get(ctx, Defer_Flag)^
			(^bool)(flag)^ = true
		})

		op := nbio.Operation{
			type = .Send,
			send = {err = nbio.TCP_Send_Error.Connection_Closed},
		}
		http._on_send(&op, c, nil)

		testing.expect_value(t, active_connection_count(&env.thread), 0)
		testing.expect(t, defer_ran, "expected response_defer to run during immediate connection_destroy")
	}

	// 2. Multiple in-flight sends wait for sends == 0 before destroying immediately.
	{
		accepted, peer, ok := nbio_make_tcp_pair(t, listen_sock, endpoint)
		if !ok { return }
		defer nbio_close_socket(peer)

		c := test_conn_push(t, &env, socket = accepted)
		c.res._state = .Sending
		c.res._sends = 2

		op := nbio.Operation{
			type = .Send,
			send = {err = nbio.TCP_Send_Error.Connection_Closed},
		}
		http._on_send(&op, c, nil)
		testing.expect_value(t, active_connection_count(&env.thread), 1)
		testing.expect_value(t, c.res._sends, 1)
		testing.expect(t, c.res._state == .Error, "expected state to transition to .Error")

		http._on_send(&op, c, nil)
		testing.expect_value(t, active_connection_count(&env.thread), 0)
	}

	// 3. FS_Error on Send_File (socket still usable) preserves graceful connection_close drain.
	{
		accepted, peer, ok := nbio_make_tcp_pair(t, listen_sock, endpoint)
		if !ok { return }
		peer_closed := false
		defer if !peer_closed {
			nbio_close_socket(peer)
		}

		c := test_conn_push(t, &env, socket = accepted)
		c.res._state = .Sending
		c.res._sends = 1

		op := nbio.Operation{
			type     = .Send_File,
			sendfile = {err = nbio.FS_Error.EOF},
		}
		http._on_send(&op, c, nil)

		testing.expect_value(t, active_connection_count(&env.thread), 1)
		testing.expect(t, c.curr_recv != nil, "expected connection_close to arm drain recv on non-dead-socket error")

		nbio_close_socket(peer)
		peer_closed = true

		completed := nbio_tick_until(2 * time.Second, &env.thread, proc(th: ^http.Thread) -> bool {
			return active_connection_count(th) == 0
		})
		testing.expect(t, completed, "timed out waiting for graceful connection_close drain to finish")
		testing.expect_value(t, active_connection_count(&env.thread), 0)
	}

	// 4. Dropped queued send after max_size truncation (state == .Error, err == nil) receives a non-nil error
	// while still preserving graceful connection_close drain.
	{
		accepted, peer, ok := nbio_make_tcp_pair(t, listen_sock, endpoint)
		if !ok { return }
		peer_closed := false
		defer if !peer_closed {
			nbio_close_socket(peer)
		}

		c := test_conn_push(t, &env, socket = accepted)
		c.res._state = .Sending
		c.res._sends = 1

		Queued_Cb_State :: struct {
			called: bool,
			err:    http.Send_Error,
		}
		cb_state, _ := http.context_add(&c.ctx, Queued_Cb_State{})
		http.send(&c.ctx, {transmute([]byte)string("dropped")}, proc(ctx: ^http.Ctx, err: http.Send_Error) {
			st := http.context_get(ctx, Queued_Cb_State)
			st.called = true
			st.err    = err
		})
		testing.expect_value(t, c.res._sends, 2)

		// Simulate prior truncated send completing with op.send.err == nil after setting .Error.
		// Both the truncated send's own callback and any dropped queued send must receive a non-nil error.
		Trunc_Cb_State :: struct {
			called: bool,
			err:    http.Send_Error,
		}
		trunc_state, _ := http.context_add(&c.ctx, Trunc_Cb_State{})
		c.res._state = .Error
		op := nbio.Operation{type = .Send}
		http._on_send(&op, c, proc(ctx: ^http.Ctx, err: http.Send_Error) {
			st := http.context_get(ctx, Trunc_Cb_State)
			st.called = true
			st.err    = err
		})

		testing.expect(t, trunc_state.called, "expected truncated send callback to be invoked")
		testing.expect_value(t, trunc_state.err, http.Send_Error(nbio.TCP_Send_Error.Connection_Closed))
		testing.expect(t, cb_state.called, "expected dropped queued send callback to be invoked")
		testing.expect_value(t, cb_state.err, http.Send_Error(nbio.TCP_Send_Error.Connection_Closed))
		testing.expect_value(t, c.res._sends, 0)
		testing.expect_value(t, active_connection_count(&env.thread), 1)
		testing.expect(t, c.curr_recv != nil, "expected graceful connection_close drain after max_size truncation")

		nbio_close_socket(peer)
		peer_closed = true

		completed := nbio_tick_until(2 * time.Second, &env.thread, proc(th: ^http.Thread) -> bool {
			return active_connection_count(th) == 0
		})
		testing.expect(t, completed, "timed out waiting for graceful connection_close drain to finish")
		testing.expect_value(t, active_connection_count(&env.thread), 0)
	}

	// 5. Early send aborts (budget.max == 0, budget.timeout == 0, .Error state) still invoke on_sent with an error.
	{
		Early_State :: struct {
			called: bool,
			err:    http.Send_Error,
		}
		cases := [?]struct {
			state:   type_of(http.Response{}._state),
			max:     int,
			timeout: time.Duration,
			want:    http.Send_Error,
		}{
			{.Sending, 0,  -1, nbio.TCP_Send_Error.Connection_Closed},
			{.Sending, -1, 0,  nbio.TCP_Send_Error.Timeout},
			{.Error,   -1, -1, nbio.TCP_Send_Error.Connection_Closed},
		}
		for tc in cases {
			c: http.Connection
			test_conn_init(t, &c, &env, mock_send = true, init_budgets = false)
			defer test_conn_destroy(&c)

			c.res._state         = tc.state
			c.res._sends         = 1 // Keep connection alive so we can inspect state after abort.
			c.res.budget.max     = tc.max
			c.res.budget.timeout = tc.timeout

			st, _ := http.context_add(&c.ctx, Early_State{})
			http.send(&c.ctx, {transmute([]byte)string("data")}, proc(ctx: ^http.Ctx, err: http.Send_Error) {
				st := http.context_get(ctx, Early_State)
				st.called = true
				st.err    = err
			})
			testing.expect(t, st.called, "expected on_sent to be invoked on early send abort")
			testing.expect_value(t, st.err, tc.want)
			c.res._sends = 0
		}

		// Queue allocation OOM on queued send also invokes on_sent with Connection_Closed.
		{
			fa := Test_Fail_Allocator{backing = context.allocator, fail = false}
			oom_env: Test_Env
			test_env_init(&oom_env, allocator = test_fail_allocator(&fa))
			defer test_env_destroy(&oom_env)

			c: http.Connection
			test_conn_init(t, &c, &oom_env, mock_send = true, init_budgets = false)
			defer test_conn_destroy(&c)

			c.res._state         = .Sending
			c.res._sends         = 1
			c.res.budget.max     = -1
			c.res.budget.timeout = -1
			st, _ := http.context_add(&c.ctx, Early_State{})

			// Exhaust transaction arena block so _reserve_send_queue fails to allocate.
			fa.fail = true
			for {
				if _, err := make([]byte, 64, http.transaction_allocator(&c)); err != nil {
					break
				}
			}

			http.send(&c.ctx, {transmute([]byte)string("oom")}, proc(ctx: ^http.Ctx, err: http.Send_Error) {
				st := http.context_get(ctx, Early_State)
				st.called = true
				st.err    = err
			})
			testing.expect(t, st.called, "expected on_sent to be invoked on send queue OOM")
			testing.expect_value(t, st.err, http.Send_Error(nbio.TCP_Send_Error.Connection_Closed))
			c.res._sends = 0
		}
	}

	// 6. Synchronous send budget timeout defers destruction to next tick so user code after
	// send/send_chunk/send_file does not use-after-free, while still cleaning up without respond().
	{
		for with_respond in ([?]bool{true, false}) {
			accepted, peer, ok := nbio_make_tcp_pair(t, listen_sock, endpoint)
			if !ok { return }
			defer nbio_close_socket(peer)

			c := test_conn_push(t, &env, socket = accepted)
			c.req.line           = {method = .Get, target = "/", version = {1, 1}}
			c.res._state         = .Handling
			c.res._sends         = 0
			c.res.budget.max     = -1
			c.res.budget.timeout = 0

			Defer_Flag :: distinct ^bool
			defer_ran := false
			http.context_add(&c.ctx, Defer_Flag(&defer_ran))
			http.response_defer(&c.ctx, proc(ctx: ^http.Ctx) {
				flag := http.context_get(ctx, Defer_Flag)^
				(^bool)(flag)^ = true
			})

			http.send_chunk(&c.ctx, {transmute([]byte)string("part1")})
			testing.expect_value(t, active_connection_count(&env.thread), 1)
			testing.expect(t, !defer_ran, "expected connection destruction to be deferred past send_chunk")
			testing.expect(t, c.res._state == .Error, "expected state to be .Error after budget timeout")

			if with_respond {
				http.send_chunk(&c.ctx, {transmute([]byte)string("part2")})
				http.respond(&c.ctx)
				testing.expect_value(t, active_connection_count(&env.thread), 1)
			}

			completed := nbio_tick_until(2 * time.Second, &env.thread, proc(th: ^http.Thread) -> bool {
				return active_connection_count(th) == 0
			})
			testing.expect(t, completed, "timed out waiting for deferred connection destroy")
			testing.expect(t, defer_ran, "expected response_defer to run on deferred destroy")
		}
	}
}

@(test)
test_free_all_during_inflight_temp_recv :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second)

	if acq_err := nbio.acquire_thread_event_loop(); !testing.expect_value(t, acq_err, nil) {
		return
	}
	defer nbio.release_thread_event_loop()

	listen_sock, listen_err := nbio.listen_tcp(nbio.Endpoint{nbio.IP4_Loopback, 0})
	if !testing.expect_value(t, listen_err, nil) {
		return
	}
	defer nbio_close_socket(listen_sock)

	endpoint, endpoint_err := nbio.bound_endpoint(listen_sock)
	if !testing.expect_value(t, endpoint_err, nil) {
		return
	}

	env: Test_Env
	test_env_init(&env, with_connections = true)
	defer {
		nbio.tick(timeout = 0)
		test_env_destroy(&env)
	}

	accepted, peer, ok := nbio_make_tcp_pair(t, listen_sock, endpoint)
	if !ok { return }
	defer nbio_close_socket(peer)

	c := test_conn_push(t, &env, socket = accepted)
	c_destroyed := false
	defer if !c_destroyed {
		http._connection_destroy(c)
	}
	http.budget_init(&c.req.budget, &http.NO_LIMITS)
	http.budget_init(&c.res.budget, &http.NO_LIMITS)
	c.res._state = .Sending

	Frame_State :: struct {
		got:     [8]byte,
		got_len: int,
		called:  bool,
	}
	frame_state: Frame_State
	http.context_add(&c.ctx, &frame_state)

	http.scan_temp_bytes(&c.scanner, 8, proc(c: ^http.Connection, data: []byte) {
		st := http.context_get(&c.ctx, ^Frame_State)^
		st.called  = true
		st.got_len = copy(st.got[:], data)
	})

	testing.expect(t, c.curr_recv != nil, "expected active recv op in flight")
	testing.expect(t, c.scanner.allocator == &c.temp_arena, "expected scanner buffer allocated in temp_arena")

	orig_buf_ptr := raw_data(c.scanner.buf)
	orig_block   := c.temp_arena.tail

	nbio.tick(timeout = 10 * time.Millisecond)

	scratch1, err1 := make([]byte, 128, http.temp_allocator(c))
	testing.expect_value(t, err1, nil)
	scratch1[0] = 1
	scratch2, err2 := make([]byte, 5000, http.temp_allocator(c))
	testing.expect_value(t, err2, nil)
	scratch2[0] = 2
	testing.expect(t, c.temp_arena.tail != orig_block, "expected overflow block pushed into temp_arena")

	free_all(http.temp_allocator(c))

	testing.expect(t, raw_data(c.scanner.buf) == orig_buf_ptr, "expected scanner buffer pointer preserved across free_all")
	testing.expect(t, c.temp_arena.tail == orig_block, "expected pinned block retained as tail")
	testing.expect(t, orig_block.prev == nil, "expected overflow block unlinked")
	testing.expect(t, env.thread.free_arenas[1].head != nil, "expected 8 KiB overflow block returned to thread freelist")
	testing.expect(t, sanitizer.address_region_is_poisoned(c.scanner.buf) == nil, "expected scanner buffer unpoisoned")

	expected_offset := int(uintptr(raw_data(c.scanner.buf)) - uintptr(raw_data(orig_block.data))) + len(c.scanner.buf)
	testing.expect_value(t, orig_block.offset, expected_offset)
	testing.expect(t, orig_block.last == raw_data(c.scanner.buf), "expected orig_block.last set to scanner buffer")

	// Trailing space in the pinned block can still be reused while recv is in flight.
	reused, reuse_err := make([]byte, 64, http.temp_allocator(c))
	testing.expect_value(t, reuse_err, nil)
	reused[0] = 3
	testing.expect(t, c.temp_arena.tail == orig_block, "expected trailing space in pinned block to be reused after rewind")

	Send_State :: struct {
		done: bool,
		err:  nbio.TCP_Send_Error,
	}
	s_st: Send_State
	payload := transmute([]byte)string("abcdefgh")
	nbio.send_poly(peer, {payload}, &s_st, proc(op: ^nbio.Operation, st: ^Send_State) {
		st.err  = op.send.err.(nbio.TCP_Send_Error) or_else nil
		st.done = true
	})

	Wait_State :: struct {
		frame: ^Frame_State,
		send:  ^Send_State,
	}
	wait_st := Wait_State{frame = &frame_state, send = &s_st}
	done := nbio_tick_until(2 * time.Second, &wait_st, proc(ws: ^Wait_State) -> bool {
		return ws.frame.called && ws.send.done
	})

	testing.expect(t, done, "timed out waiting for peer send / scanner recv")
	testing.expect_value(t, s_st.err, nil)
	testing.expect(t, frame_state.called, "expected scan_temp_bytes callback to receive peer data")
	testing.expect_value(t, string(frame_state.got[:frame_state.got_len]), "abcdefgh")

	// Once recv completes (curr_recv == nil) and buffer is consumed, free_all releases it cleanly.
	testing.expect(t, c.curr_recv == nil, "expected curr_recv cleared after recv completion")
	free_all(http.temp_allocator(c))
	testing.expect(t, c.scanner.buf == nil, "expected empty scanner buf cleared once curr_recv == nil")
	testing.expect(t, c.temp_arena.tail == nil, "expected temp_arena freed once curr_recv == nil")

	http._connection_destroy(c)
	c_destroyed = true
	testing.expect_value(t, active_connection_count(&env.thread), 0)
}

@(test)
test_setup_failure_cleanup_and_worker_join :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second)

	if acq_err := nbio.acquire_thread_event_loop(); !testing.expect_value(t, acq_err, nil) {
		return
	}
	defer nbio.release_thread_event_loop()

	// 1. listen bind failure on a fresh thread closes any socket state and releases thread event loop.
	{
		holder, listen_err := nbio.listen_tcp(nbio.Endpoint{nbio.IP4_Loopback, 0})
		if !testing.expect_value(t, listen_err, nil) {
			return
		}
		defer nbio_close_socket(holder)

		ep, ep_err := nbio.bound_endpoint(holder)
		if !testing.expect_value(t, ep_err, nil) {
			return
		}

		Bind_Result :: struct {
			allocator:              runtime.Allocator,
			port:                   int,
			listen_err:             http.Error,
			socket_cleared:         bool,
			threads_nil:            bool,
			loop_nil:               bool,
			loop_nil_after_destroy: bool,
		}
		res := Bind_Result{allocator = context.allocator, port = ep.port}

		worker := thread.create_and_start_with_data(&res, proc(data: rawptr) {
			res := (^Bind_Result)(data)
			context.allocator = res.allocator
			s := http.server_make(http.Options{
				address      = nbio.IP4_Loopback,
				port         = res.port,
				thread_count = 1,
			})
			res.listen_err     = http.listen(&s)
			res.socket_cleared = s.socket == {}
			res.threads_nil    = s.threads == nil
			res.loop_nil       = nbio.current_thread_event_loop() == nil
			http.server_destroy(&s)
			res.loop_nil_after_destroy = nbio.current_thread_event_loop() == nil
		})
		testing.expect(t, worker != nil, "expected helper thread created")
		thread.destroy(worker)

		testing.expect(t, res.listen_err != nil, "expected listen to fail when port is already in use")
		testing.expect(t, res.socket_cleared, "expected s.socket cleared on listen bind failure")
		testing.expect(t, res.threads_nil, "expected s.threads nil on listen bind failure")
		testing.expect(t, res.loop_nil, "expected thread event loop released on listen bind failure")
		testing.expect(t, res.loop_nil_after_destroy, "expected destroy after failed listen to leave event loop released")
	}

	// 2. listen_and_serve OOM during _setup_threads returns .Allocation_Failed, closes s.socket, and releases loop.
	{
		OOM_Result :: struct {
			allocator:      runtime.Allocator,
			err:            http.Error,
			socket_cleared: bool,
			threads_nil:    bool,
			loop_nil:       bool,
		}
		res := OOM_Result{allocator = context.allocator}

		worker := thread.create_and_start_with_data(&res, proc(data: rawptr) {
			res := (^OOM_Result)(data)
			context.allocator = res.allocator
			fa := Test_Fail_Allocator{fail = true}
			s := http.server_make(http.Options{
				address      = nbio.IP4_Loopback,
				port         = http.OS_ASSIGNED_PORT,
				thread_count = 1,
				handlers     = {http.handler_404},
			}, test_fail_allocator(&fa))

			res.err            = http.listen_and_serve(&s)
			res.socket_cleared = s.socket == {}
			res.threads_nil    = s.threads == nil
			res.loop_nil       = nbio.current_thread_event_loop() == nil
		})
		testing.expect(t, worker != nil, "expected helper thread created")
		thread.destroy(worker)

		testing.expect_value(t, res.err, http.Error(http.General_Error.Allocation_Failed))
		testing.expect(t, res.socket_cleared, "expected s.socket closed and cleared on _setup_threads OOM")
		testing.expect(t, res.threads_nil, "expected s.threads nil on _setup_threads OOM")
		testing.expect(t, res.loop_nil, "expected thread event loop released on _setup_threads OOM")
	}

	// 3. listen populates s.endpoint without spawning worker threads, and destroy without serve cleans up cleanly.
	{
		NoServe_Result :: struct {
			allocator:            runtime.Allocator,
			listen_err:           http.Error,
			endpoint_port:        int,
			threads_nil_pre:      bool,
			socket_cleared:       bool,
			threads_nil:          bool,
			shutdown_op_cleared:  bool,
			loop_nil:             bool,
		}
		res := NoServe_Result{allocator = context.allocator}

		worker := thread.create_and_start_with_data(&res, proc(data: rawptr) {
			res := (^NoServe_Result)(data)
			context.allocator = res.allocator
			s := http.server_make(http.Options{
				address      = nbio.IP4_Loopback,
				port         = http.OS_ASSIGNED_PORT,
				thread_count = 2,
				handlers     = {http.handler_404},
			})
			res.listen_err      = http.listen(&s)
			res.endpoint_port   = s.endpoint.port
			res.threads_nil_pre = s.threads == nil
			http.server_destroy(&s)
			res.socket_cleared      = s.socket == {}
			res.threads_nil         = s.threads == nil
			res.shutdown_op_cleared = s._shutdown_op == nil
			res.loop_nil            = nbio.current_thread_event_loop() == nil
		})
		testing.expect(t, worker != nil, "expected helper thread created")
		thread.destroy(worker)

		testing.expect_value(t, res.listen_err, nil)
		testing.expect(t, res.endpoint_port > 0, "expected listen to populate s.endpoint.port for OS_ASSIGNED_PORT")
		testing.expect(t, res.threads_nil_pre, "expected listen not to spawn worker threads before serve")
		testing.expect(t, res.socket_cleared, "expected s.socket closed and cleared by destroy")
		testing.expect(t, res.threads_nil, "expected s.threads cleaned up and nil after destroy")
		testing.expect(t, res.shutdown_op_cleared, "expected s._shutdown_op cleaned up by destroy")
		testing.expect(t, res.loop_nil, "expected event loop released cleanly")
	}

	// 4. Recorded _serve_err is returned by serve and cleared on fresh listen.
	{
		Serve_Err_Result :: struct {
			allocator:            runtime.Allocator,
			listen_err:           http.Error,
			cleared_after_listen: bool,
			serve_err:            http.Serve_Error,
		}
		res := Serve_Err_Result{allocator = context.allocator}

		worker := thread.create_and_start_with_data(&res, proc(data: rawptr) {
			res := (^Serve_Err_Result)(data)
			context.allocator = res.allocator
			s := http.server_make(http.Options{
				address      = nbio.IP4_Loopback,
				port         = http.OS_ASSIGNED_PORT,
				thread_count = 2,
				handlers     = {http.handler_404},
			})
			s._serve_err = http.General_Error.Allocation_Failed
			res.listen_err = http.listen(&s)
			res.cleared_after_listen = s._serve_err == nil
			if res.listen_err == nil {
				s._serve_err = http.General_Error.Allocation_Failed
				http.shutdown(&s)
				res.serve_err = http.serve(&s)
				http.server_destroy(&s)
			}
		})
		testing.expect(t, worker != nil, "expected helper thread created")
		thread.destroy(worker)

		testing.expect_value(t, res.listen_err, nil)
		testing.expect(t, res.cleared_after_listen, "expected listen to clear stale _serve_err")
		testing.expect_value(t, res.serve_err, http.Serve_Error(http.General_Error.Allocation_Failed))
	}

	// 5. Bring-your-own pre-bound socket via serve(&s, sock) populates s.endpoint and leaves socket open across destroy.
	{
		BYO_Result :: struct {
			allocator:      runtime.Allocator,
			bound_port:     int,
			server_port:    int,
			serve_err:      http.Serve_Error,
			socket_cleared: bool,
			still_open:     bool,
			loop_nil:       bool,
		}
		res := BYO_Result{allocator = context.allocator}

		worker := thread.create_and_start_with_data(&res, proc(data: rawptr) {
			res := (^BYO_Result)(data)
			context.allocator = res.allocator
			if err := nbio.acquire_thread_event_loop(); err != nil {
				res.serve_err = err
				return
			}
			defer nbio.release_thread_event_loop()

			sock, listen_err := nbio.listen_tcp(nbio.Endpoint{nbio.IP4_Loopback, 0})
			if listen_err != nil {
				return
			}
			defer nbio_close_socket(sock)

			bound_ep, ep_err := nbio.bound_endpoint(sock)
			if ep_err != nil {
				return
			}
			res.bound_port = bound_ep.port

			s := http.server_make(http.Options{
				thread_count = 1,
				handlers     = {http.handler_404},
			})
			http.shutdown(&s)
			res.serve_err      = http.serve(&s, sock)
			res.server_port    = s.endpoint.port
			http.server_destroy(&s)
			res.socket_cleared = s.socket == {}

			after_ep, after_err := nbio.bound_endpoint(sock)
			res.still_open = after_err == nil && after_ep.port == bound_ep.port
			res.loop_nil   = nbio.current_thread_event_loop() != nil // Helper thread holds its own loop ref until defer releases it.
		})
		testing.expect(t, worker != nil, "expected helper thread created")
		thread.destroy(worker)

		testing.expect(t, res.bound_port > 0, "expected pre-bound socket port")
		testing.expect_value(t, res.serve_err, nil)
		testing.expect_value(t, res.server_port, res.bound_port)
		testing.expect(t, res.socket_cleared, "expected destroy to clear s.socket")
		testing.expect(t, res.still_open, "expected destroy not to close caller-owned pre-bound socket")
		testing.expect(t, res.loop_nil, "expected helper thread event loop ref balance preserved")
	}
}

@(test)
test_pipelining_and_smuggling_over_tcp :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second)

	r: http.Router
	defer http.router_destroy(r)
	http.route_get(&r, "/a", proc(ctx: ^http.Ctx) { http.respond_plain(ctx, "a") })
	http.route_get(&r, "/b", proc(ctx: ^http.Ctx) { http.respond_plain(ctx, "b") })

	ts: Test_Server
	port, ok := start_test_server(t, &ts, {handlers = {http.router(&r)}})
	if !ok { return }
	defer stop_test_server(t, &ts)

	endpoint := net.Endpoint{net.IP4_Loopback, port}

	send_and_read_all :: proc(endpoint: net.Endpoint, req: string, out: []byte) -> (n: int, ok: bool) {
		sock, derr := net.dial_tcp(endpoint)
		if derr != nil { return }
		defer net.close(sock)
		_ = net.set_option(sock, .Receive_Timeout, 2 * time.Second)

		sent := 0
		bytes := transmute([]byte)req
		for sent < len(bytes) {
			sn, serr := test_send_tcp(sock, bytes[sent:])
			if serr != nil || sn <= 0 { return }
			sent += sn
		}
		for n < len(out) {
			rn, rerr := test_recv_tcp(sock, out[n:])
			if rn > 0 { n += rn }
			if rn == 0 || rerr != nil { break }
		}
		return n, true
	}

	// 1. Two pipelined HTTP/1.1 requests in one write.
	pipe_buf: [1024]byte
	pipe_len, pipe_ok := send_and_read_all(
		endpoint,
		"GET /a HTTP/1.1\r\nHost: localhost\r\n\r\n" +
		"GET /b HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
		pipe_buf[:],
	)
	testing.expect(t, pipe_ok, "expected pipelined TCP round-trip to succeed")
	pipe_resp := string(pipe_buf[:pipe_len])
	testing.expect_value(t, strings.count(pipe_resp, "HTTP/1.1 200 OK\r\n"), 2)
	testing.expect(t, strings.contains(pipe_resp, "\r\n\r\na"), "expected first pipelined body 'a'")
	testing.expect(t, strings.has_suffix(pipe_resp, "\r\n\r\nb"), "expected second pipelined body 'b'")

	// 2. CL.TE smuggling attempt -> 400 Bad Request + Connection: close.
	clte_buf: [512]byte
	clte_len, clte_ok := send_and_read_all(
		endpoint,
		"POST /a HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
		clte_buf[:],
	)
	testing.expect(t, clte_ok, "expected CL.TE smuggling connection to close cleanly")
	clte_resp := string(clte_buf[:clte_len])
	testing.expect(t, strings.has_prefix(clte_resp, "HTTP/1.1 400 Bad Request\r\n"), "expected 400 for CL.TE")
	testing.expect(t, strings.contains(strings.to_lower(clte_resp, context.temp_allocator), "connection: close\r\n"), "expected Connection: close for CL.TE")

	// 3. TE.TE duplicate Transfer-Encoding -> 400 Bad Request + Connection: close.
	tete_buf: [512]byte
	tete_len, tete_ok := send_and_read_all(
		endpoint,
		"POST /a HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\nTransfer-Encoding: gzip\r\n\r\n0\r\n\r\n",
		tete_buf[:],
	)
	testing.expect(t, tete_ok, "expected TE.TE smuggling connection to close cleanly")
	tete_resp := string(tete_buf[:tete_len])
	testing.expect(t, strings.has_prefix(tete_resp, "HTTP/1.1 400 Bad Request\r\n"), "expected 400 for TE.TE")
	testing.expect(t, strings.contains(strings.to_lower(tete_resp, context.temp_allocator), "connection: close\r\n"), "expected Connection: close for TE.TE")
}

@(test)
test_send_file_empty_file_methods_and_response_max_size_over_tcp :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second)

	tmp_dir, _ := os.temp_dir(context.temp_allocator)
	empty_path, _ := os.join_path({tmp_dir, "odin-http-empty-test.txt"}, context.temp_allocator)
	full_path,  _ := os.join_path({tmp_dir, "odin-http-full-test.txt"}, context.temp_allocator)
	_ = os.write_entire_file(empty_path, nil)
	_ = os.write_entire_file(full_path, transmute([]byte)string("entire-file-payload"))
	defer {
		_ = os.remove(empty_path)
		_ = os.remove(full_path)
	}

	State :: struct {
		head_on_sent_called: bool,
		full_on_sent_called: bool,
		empty_path:          string,
		full_path:           string,
	}
	st := State{
		empty_path = empty_path,
		full_path  = full_path,
	}

	r: http.Router
	defer http.router_destroy(r)

	http.route_get(&r, "/empty", http.handler(&st, proc(ud: rawptr, ctx: ^http.Ctx) {
		s := (^State)(ud)
		http.respond_file_path(ctx, s.empty_path)
	}))

	http.route_get(&r, "/send-entire", http.handler(&st, proc(ud: rawptr, ctx: ^http.Ctx) {
		s := (^State)(ud)
		nbio.open_poly2(s.full_path, ctx, s, proc(op: ^nbio.Operation, ctx: ^http.Ctx, s: ^State) {
			context.temp_allocator = http.temp_allocator(ctx)
			if op.open.err != nil {
				ctx.res.status = .Internal_Server_Error
				http.respond(ctx)
				return
			}
			http.response_defer(ctx, op.open.handle, proc(_: ^http.Ctx, h: nbio.Handle) { nbio.close(h) })
			http.set_content_length_header(ctx, 19)
			http.context_add(ctx, s)
			http.send_file(ctx, op.open.handle, on_sent = proc(ctx: ^http.Ctx, err: http.Send_Error) {
				sp := http.context_get(ctx, ^State)
				if err == nil {
					if !http.wants_body(ctx) {
						sp^.head_on_sent_called = true
					} else {
						sp^.full_on_sent_called = true
					}
				}
			})
			http.respond(ctx)
		})
	}))

	http.route_get(&r, "/truncated", proc(ctx: ^http.Ctx) {
		@(static, rodata) SMALL_SEND := http.Limits{max_size = 100, min = 5 * time.Second}
		http.response_set_limits(&ctx.res, &SMALL_SEND)
		payload := make([]byte, 300, http.transaction_allocator(ctx))
		for &b in payload { b = 'Z' }
		http.respond_bytes(ctx, payload)
	})

	http.route_get(&r, "/unframed-send", proc(ctx: ^http.Ctx) {
		http.send(ctx, {transmute([]byte)string("hello ")})
		http.send(ctx, {transmute([]byte)string("world")})
		http.respond(ctx)
	})

	http.route_get(&r, "/unframed-file", http.handler(&st, proc(ud: rawptr, ctx: ^http.Ctx) {
		s := (^State)(ud)
		nbio.open_poly(s.full_path, ctx, proc(op: ^nbio.Operation, ctx: ^http.Ctx) {
			context.temp_allocator = http.temp_allocator(ctx)
			if op.open.err != nil {
				ctx.res.status = .Internal_Server_Error
				http.respond(ctx)
				return
			}
			http.response_defer(ctx, op.open.handle, proc(_: ^http.Ctx, h: nbio.Handle) { nbio.close(h) })
			http.send_file(ctx, op.open.handle)
			http.respond(ctx)
		})
	}))

	http.route_get(&r, "/send-entire-under-max", http.handler(&st, proc(ud: rawptr, ctx: ^http.Ctx) {
		@(static, rodata) LARGER_MAX := http.Limits{max_size = 1024, min = 5 * time.Second}
		http.response_set_limits(&ctx.res, &LARGER_MAX)
		s := (^State)(ud)
		nbio.open_poly(s.full_path, ctx, proc(op: ^nbio.Operation, ctx: ^http.Ctx) {
			context.temp_allocator = http.temp_allocator(ctx)
			if op.open.err != nil {
				ctx.res.status = .Internal_Server_Error
				http.respond(ctx)
				return
			}
			http.response_defer(ctx, op.open.handle, proc(_: ^http.Ctx, h: nbio.Handle) { nbio.close(h) })
			http.set_content_length_header(ctx, 19)
			http.send_file(ctx, op.open.handle)
			http.respond(ctx)
		})
	}))

	http.route_get(&r, "/chunked", proc(ctx: ^http.Ctx) {
		http.send_chunk(ctx, {transmute([]byte)string("part1-")})
		http.send_chunk(ctx, {transmute([]byte)string("part2")})
		http.respond(ctx)
	})

	ts: Test_Server
	port, ok := start_test_server(t, &ts, {handlers = {http.router(&r)}})
	if !ok { return }

	endpoint := net.Endpoint{net.IP4_Loopback, port}

	raw_exchange :: proc(endpoint: net.Endpoint, req: string, out: []byte) -> (n: int, closed_cleanly: bool) {
		sock, derr := net.dial_tcp(endpoint)
		if derr != nil { return }
		defer net.close(sock)
		_ = net.set_option(sock, .Receive_Timeout, 2 * time.Second)

		bytes := transmute([]byte)req
		for sent := 0; sent < len(bytes); {
			sn, serr := test_send_tcp(sock, bytes[sent:])
			if serr != nil || sn <= 0 { return }
			sent += sn
		}
		for n < len(out) {
			rn, rerr := test_recv_tcp(sock, out[n:])
			if rn > 0 { n += rn }
			if rerr != nil { break }
			if rn == 0 {
				closed_cleanly = true
				break
			}
		}
		return
	}

	buf: [1024]byte

	// 1. 0-byte regular file returns 200 OK + Content-Length: 0; Range on empty file returns 416.
	n1, _ := raw_exchange(endpoint, "GET /empty HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n", buf[:])
	resp1 := string(buf[:n1])
	testing.expect(t, strings.has_prefix(resp1, "HTTP/1.1 200 OK\r\n"), "expected 200 OK for 0-byte file")
	testing.expect(t, strings.contains(resp1, "Content-Length: 0\r\n"), "expected Content-Length: 0 for 0-byte file")

	n2, _ := raw_exchange(endpoint, "GET /empty HTTP/1.1\r\nHost: localhost\r\nRange: bytes=0-0\r\nConnection: close\r\n\r\n", buf[:])
	resp2 := string(buf[:n2])
	testing.expect(t, strings.has_prefix(resp2, "HTTP/1.1 416 Range Not Satisfiable\r\n"), "expected 416 for Range on 0-byte file")

	// 2. send_file with default SEND_ENTIRE_FILE streams the whole file; HEAD invokes on_sent.
	n3, _ := raw_exchange(endpoint, "GET /send-entire HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n", buf[:])
	resp3 := string(buf[:n3])
	testing.expect(t, strings.has_prefix(resp3, "HTTP/1.1 200 OK\r\n"), "expected 200 OK for send_file(SEND_ENTIRE_FILE)")
	testing.expect(t, strings.has_suffix(resp3, "\r\n\r\nentire-file-payload"), "expected full file body from send_file")

	n4, _ := raw_exchange(endpoint, "HEAD /send-entire HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n", buf[:])
	resp4 := string(buf[:n4])
	testing.expect(t, strings.has_prefix(resp4, "HTTP/1.1 200 OK\r\n"), "expected 200 OK for HEAD send_file")
	testing.expect(t, strings.has_suffix(resp4, "\r\n\r\n"), "expected no body for HEAD send_file")

	// 3. Unknown valid token method returns 501; invalid method returns 400.
	n5, _ := raw_exchange(endpoint, "BREW /empty HTTP/1.1\r\nHost: localhost\r\n\r\n", buf[:])
	testing.expect(t, strings.has_prefix(string(buf[:n5]), "HTTP/1.1 501 Not Implemented\r\n"), "expected 501 for unknown token method")

	n6, _ := raw_exchange(endpoint, "BAD/METH /empty HTTP/1.1\r\nHost: localhost\r\n\r\n", buf[:])
	testing.expect(t, strings.has_prefix(string(buf[:n6]), "HTTP/1.1 400 Bad Request\r\n"), "expected 400 for invalid method")

	// 4. Response hitting response_limits.max_size closes connection cleanly even without Connection: close.
	n7, closed7 := raw_exchange(endpoint, "GET /truncated HTTP/1.1\r\nHost: localhost\r\n\r\n", buf[:])
	testing.expect(t, n7 <= 100, "expected truncated response <= 100 bytes")
	testing.expect(t, closed7, "expected connection closed after response_limits.max_size truncation")

	// 5. Unframed send and send_file(SEND_ENTIRE_FILE) close-delimit without Content-Length: 0.
	n8, closed8 := raw_exchange(endpoint, "GET /unframed-send HTTP/1.1\r\nHost: localhost\r\n\r\n", buf[:])
	resp8 := string(buf[:n8])
	testing.expect(t, closed8, "expected unframed send to close connection")
	testing.expect(t, strings.has_prefix(resp8, "HTTP/1.1 200 OK\r\n"), "expected 200 OK for unframed send")
	testing.expect(t, !strings.contains(resp8, "Content-Length:"), "unexpected Content-Length on unframed send")
	testing.expect(t, strings.contains(resp8, "Connection: close\r\n"), "expected Connection: close on unframed send")
	testing.expect(t, strings.has_suffix(resp8, "\r\n\r\nhello world"), "expected unframed send body")

	n9, closed9 := raw_exchange(endpoint, "GET /unframed-file HTTP/1.1\r\nHost: localhost\r\n\r\n", buf[:])
	resp9 := string(buf[:n9])
	testing.expect(t, closed9, "expected unframed send_file to close connection")
	testing.expect(t, strings.has_prefix(resp9, "HTTP/1.1 200 OK\r\n"), "expected 200 OK for unframed send_file")
	testing.expect(t, !strings.contains(resp9, "Content-Length:"), "unexpected Content-Length on unframed send_file")
	testing.expect(t, strings.contains(resp9, "Connection: close\r\n"), "expected Connection: close on unframed send_file")
	testing.expect(t, strings.has_suffix(resp9, "\r\n\r\nentire-file-payload"), "expected full file body from unframed send_file")

	// 6. HTTP/1.0 without Host works and send_chunk emits raw close-delimited body (no Transfer-Encoding).
	n10, closed10 := raw_exchange(endpoint, "GET /chunked HTTP/1.0\r\n\r\n", buf[:])
	resp10 := string(buf[:n10])
	testing.expect(t, closed10, "expected HTTP/1.0 chunked response to close connection")
	testing.expect(t, strings.has_prefix(resp10, "HTTP/1.1 200 OK\r\n"), "expected 200 OK for HTTP/1.0 without Host")
	testing.expect(t, !strings.contains(resp10, "Transfer-Encoding:"), "unexpected Transfer-Encoding on HTTP/1.0 response")
	testing.expect(t, !strings.contains(resp10, "Content-Length:"), "unexpected Content-Length on HTTP/1.0 send_chunk response")
	testing.expect(t, strings.contains(resp10, "Connection: close\r\n"), "expected Connection: close on HTTP/1.0 response")
	testing.expect(t, strings.has_suffix(resp10, "\r\n\r\npart1-part2"), "expected raw unframed body on HTTP/1.0 send_chunk")

	// 7. send_file(SEND_ENTIRE_FILE) when response_limits.max_size exceeds the file size sends only the actual file.
	n11, closed11 := raw_exchange(endpoint, "GET /send-entire-under-max HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n", buf[:])
	resp11 := string(buf[:n11])
	testing.expect(t, closed11, "expected send_file(SEND_ENTIRE_FILE) under max_size to complete cleanly")
	testing.expect(t, strings.has_prefix(resp11, "HTTP/1.1 200 OK\r\n"), "expected 200 OK for send_file under max_size")
	testing.expect(t, strings.has_suffix(resp11, "\r\n\r\nentire-file-payload"), "expected full file body under max_size")

	stop_test_server(t, &ts)

	testing.expect(t, st.full_on_sent_called, "expected send_file(SEND_ENTIRE_FILE) on_sent callback")
	testing.expect(t, st.head_on_sent_called, "expected send_file on HEAD to invoke on_sent callback")
}

@(test)
test_idle_keepalive_timeout_closes_silently :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second)

	ts: Test_Server
	port, ok := start_test_server(t, &ts, {
		handlers = {proc(ctx: ^http.Ctx) {
			http.respond_plain(ctx, "ok")
		}},
		request_limits = {
			min = 100 * time.Millisecond,
			max = 200 * time.Millisecond,
		},
	})
	if !ok { return }
	defer stop_test_server(t, &ts)

	endpoint := net.Endpoint{net.IP4_Loopback, port}

	// 1. Idle keep-alive connection after a completed request closes silently (0 bytes, no 408).
	{
		sock, dial_err := net.dial_tcp(endpoint)
		testing.expect_value(t, dial_err, nil)
		defer net.close(sock)
		_ = net.set_option(sock, .Receive_Timeout, 2 * time.Second)

		req := "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n"
		_, send_err := test_send_tcp(sock, transmute([]byte)req)
		testing.expect_value(t, send_err, nil)

		resp_buf: [512]byte
		got := 0
		for got < len(resp_buf) && !strings.has_suffix(string(resp_buf[:got]), "\r\n\r\nok") {
			n, rerr := test_recv_tcp(sock, resp_buf[got:])
			testing.expectf(t, rerr == nil && n > 0, "expected keep-alive response, got n=%d err=%v", n, rerr)
			if rerr != nil || n <= 0 { break }
			got += n
		}
		testing.expect(t, strings.has_prefix(string(resp_buf[:got]), "HTTP/1.1 200 OK\r\n"), "expected 200 OK")

		// Now sit idle past request_limits.min; server must close silently without sending 408.
		eof_buf: [64]byte
		eof_n, eof_err := test_recv_tcp(sock, eof_buf[:])
		testing.expectf(t, eof_n == 0 && eof_err == nil, "expected silent EOF on idle keep-alive timeout, got n=%d err=%v data=%q", eof_n, eof_err, string(eof_buf[:max(0, eof_n)]))
	}

	// 2. Partial request that stalls still receives 408 Request Timeout.
	{
		sock, dial_err := net.dial_tcp(endpoint)
		testing.expect_value(t, dial_err, nil)
		defer net.close(sock)
		_ = net.set_option(sock, .Receive_Timeout, 2 * time.Second)

		partial := "GET /partial"
		_, send_err := test_send_tcp(sock, transmute([]byte)partial)
		testing.expect_value(t, send_err, nil)

		buf: [512]byte
		total := 0
		for total < len(buf) {
			n, rerr := test_recv_tcp(sock, buf[total:])
			if n <= 0 || rerr != nil { break }
			total += n
		}
		testing.expectf(t, strings.has_prefix(string(buf[:total]), "HTTP/1.1 408 "), "expected 408 Request Timeout on stalled partial request, got %q", string(buf[:total]))
	}
}

@(test)
test_announced_close_is_honored_after_body_read :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second)

	// The handler sends the heading and body before reading the request body, so the heading
	// carries `Connection: close` (unread body). The connection must close even though the body
	// is fully consumed by the time `respond` is called.
	handler :: proc(ctx: ^http.Ctx) {
		if ctx.req.line.target == "/second" {
			http.respond_plain(ctx, "second")
			return
		}
		http.set_content_length_header(ctx, 2)
		http.send(ctx, {transmute([]byte)string("ok")})
		http.body(ctx, proc(ctx: ^http.Ctx, body: []byte, is_partial: bool) {
			if !is_partial {
				http.respond(ctx)
			}
		})
	}

	ts: Test_Server
	port, ok := start_test_server(t, &ts, {handlers = {handler}})
	if !ok { return }
	defer stop_test_server(t, &ts)

	sock, derr := net.dial_tcp(net.Endpoint{net.IP4_Loopback, port})
	if !testing.expect(t, derr == nil, "dial failed") { return }
	defer net.close(sock)
	_ = net.set_option(sock, .Receive_Timeout, 2 * time.Second)

	req := transmute([]byte)string(
		"POST /upload HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\n\r\nhello" +
		"GET /second HTTP/1.1\r\nHost: localhost\r\n\r\n",
	)
	for sent := 0; sent < len(req); {
		sn, serr := test_send_tcp(sock, req[sent:])
		if serr != nil || sn <= 0 { break }
		sent += sn
	}

	buf: [2048]byte
	n := 0
	for n < len(buf) {
		rn, rerr := test_recv_tcp(sock, buf[n:])
		if rn > 0 { n += rn }
		if rerr != nil || rn == 0 { break }
	}
	resp := string(buf[:n])

	testing.expect(t, strings.contains(resp, "Connection: close\r\n"), "expected Connection: close in the heading")
	testing.expect_value(t, strings.count(resp, "HTTP/1.1 200 OK\r\n"), 1)
	testing.expect(t, !strings.contains(resp, "second"), "request after an announced close must not be served")
}

@(test)
test_send_after_upgrade :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5 * time.Second)

	handler :: proc(ctx: ^http.Ctx) {
		ctx.res.status = .Switching_Protocols
		http.set_header(ctx, .Connection, "upgrade")
		http.set_header(ctx, .Upgrade, "test")
		http.send_heading(ctx, proc(ctx: ^http.Ctx, err: http.Send_Error) {
			http.send(ctx, {transmute([]byte)string("hello")}, proc(ctx: ^http.Ctx, err: http.Send_Error) {
				http.connection_close(ctx)
			})
		})
	}

	ts: Test_Server
	port, ok := start_test_server(t, &ts, {handlers = {handler}})
	if !ok { return }
	defer stop_test_server(t, &ts)

	sock, derr := net.dial_tcp(net.Endpoint{net.IP4_Loopback, port})
	if !testing.expect(t, derr == nil, "dial failed") { return }
	defer net.close(sock)
	_ = net.set_option(sock, .Receive_Timeout, 2 * time.Second)

	req := "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: upgrade\r\nUpgrade: test\r\n\r\n"
	_, send_err := test_send_tcp(sock, transmute([]byte)req)
	testing.expect_value(t, send_err, nil)

	buf: [512]byte
	n := 0
	for n < len(buf) {
		rn, rerr := test_recv_tcp(sock, buf[n:])
		if rn > 0 { n += rn }
		if rerr != nil || rn == 0 { break }
	}
	resp := string(buf[:n])

	testing.expect(t, strings.has_prefix(resp, "HTTP/1.1 101 Switching Protocols\r\n"), "expected 101 status line")
	testing.expectf(t, strings.has_suffix(resp, "\r\n\r\nhello"), "expected the data sent after the upgrade, got %q", resp)
}
