package test_core_nbio_dns

import "core:nbio"
import "core:net"
import "core:nbio/dns"
import "core:testing"
import "core:time"

_Test_TCP_Server :: struct {
	sock:      nbio.TCP_Socket,
	endpoint:  net.Endpoint,
	accept_op: ^nbio.Operation,
	accepted:  int,
	send_byte: byte,
	stopped:   bool,
}

_test_tcp_server_start :: proc(srv: ^_Test_TCP_Server, ep: net.Endpoint, send_byte: byte = 0) -> bool {
	sock, err := nbio.listen_tcp(ep)
	if err != nil {
		return false
	}
	bound, berr := nbio.bound_endpoint(sock)
	if berr != nil {
		nbio.close(sock)
		return false
	}
	srv^ = {
		sock      = sock,
		endpoint  = bound,
		send_byte = send_byte,
	}
	srv.accept_op = nbio.accept_poly(srv.sock, srv, _test_tcp_on_accept)
	return true
}

_test_tcp_server_stop :: proc(srv: ^_Test_TCP_Server) {
	if srv.stopped {
		return
	}
	srv.stopped = true
	if srv.accept_op != nil {
		nbio.remove(srv.accept_op)
		srv.accept_op = nil
	}
	if srv.sock != 0 {
		nbio.close(srv.sock)
		srv.sock = 0
	}
}

_test_tcp_on_accept :: proc(op: ^nbio.Operation, srv: ^_Test_TCP_Server) {
	srv.accept_op = nil
	if srv.stopped || op.canceled || op.accept.err != nil {
		return
	}
	srv.accepted += 1
	client := op.accept.client
	if srv.send_byte != 0 {
		buf := new([1]byte)
		buf[0] = srv.send_byte
		nbio.send_poly2(client, {buf[:]}, buf, client, proc(_: ^nbio.Operation, buf: ^[1]byte, sock: nbio.TCP_Socket) {
			free(buf)
			nbio.close(sock)
		}, all = true)
	} else {
		nbio.close(client)
	}
	if !srv.stopped {
		srv.accept_op = nbio.accept_poly(srv.sock, srv, _test_tcp_on_accept)
	}
}

_recv_single_byte :: proc(sock: nbio.TCP_Socket) -> (b: byte, ok: bool) {
	State :: struct {
		buf:  [1]byte,
		done: bool,
		ok:   bool,
	}
	st: State
	nbio.recv_poly(sock, {st.buf[:]}, &st, proc(op: ^nbio.Operation, st: ^State) {
		st.ok   = op.recv.err == nil && op.recv.received == 1
		st.done = true
	}, all = true)
	_ = nbio.run_until(&st.done)
	return st.buf[0], st.ok
}

@(test)
test_dial_validation_and_sync_callback_deferral :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	c: dns.Client
	defer dns.destroy(&c)

	// Invalid ports fail synchronously without touching the network.
	_, _, e0 := dns.dial(&c, "127.0.0.1", 0)
	testing.expect_value(t, e0, dns.Dial_Error(net.Dial_Error.Port_Required))

	_, _, eneg := dns.dial(&c, "127.0.0.1", -1)
	testing.expect_value(t, eneg, dns.Dial_Error(net.Dial_Error.Invalid_Argument))

	_, _, ehi := dns.dial(&c, "127.0.0.1", 70000)
	testing.expect_value(t, ehi, dns.Dial_Error(net.Dial_Error.Invalid_Argument))

	// Invalid hostnames fail with Lookup_Error.Invalid_Hostname.
	for bad in ([?]string{"", "[127.0.0.1]", "127.0.0.1:80"}) {
		_, _, ebad := dns.dial(&c, bad, 80)
		testing.expect_value(t, ebad, dns.Dial_Error(dns.Lookup_Error.Invalid_Hostname))
	}

	// Empty or all-nil address list and preference mismatch return Lookup_Error.No_Addresses.
	_, _, eempty := dns.dial(nil, 80)
	testing.expect_value(t, eempty, dns.Dial_Error(dns.Lookup_Error.No_Addresses))

	nil_addrs := [?]net.Address{nil, nil}
	_, _, enil := dns.dial(nil_addrs[:], 80)
	testing.expect_value(t, enil, dns.Dial_Error(dns.Lookup_Error.No_Addresses))

	_, _, emismatch := dns.dial(&c, "127.0.0.1", 80, {pref = .IP6})
	testing.expect_value(t, emismatch, dns.Dial_Error(dns.Lookup_Error.No_Addresses))

	// Zero-initialized Dial cancel/destroy is a safe no-op.
	d_zero: dns.Dial
	dns.cancel(&d_zero)
	dns.destroy(&d_zero)
	dns.destroy(&d_zero)

	// Error prioritization prefers peer responses (Refused/Reset) over local routing/socket errors.
	d_err1: dns.Dial
	dns._dial_record_attempt_err(&d_err1, nbio.Dial_Error.Refused)
	dns._dial_record_attempt_err(&d_err1, nbio.Dial_Error.Network_Unreachable)
	dns._dial_record_attempt_err(&d_err1, nbio.Create_Socket_Error.Network_Unreachable)
	testing.expect_value(t, d_err1.err, dns.Dial_Error(nbio.Dial_Error.Refused))

	d_err2: dns.Dial
	dns._dial_record_attempt_err(&d_err2, nbio.Dial_Error.Network_Unreachable)
	dns._dial_record_attempt_err(&d_err2, nbio.Dial_Error.Refused)
	testing.expect_value(t, d_err2.err, dns.Dial_Error(nbio.Dial_Error.Refused))

	// Synchronous error with cb != nil must defer callback to next_tick (never re-enter dial_start).
	Cb_State :: struct {
		called: bool,
		err:    dns.Dial_Error,
	}
	st: Cb_State
	d: dns.Dial
	dns.start(&c, &d, "127.0.0.1", 0, {}, proc(d: ^dns.Dial, _: nbio.TCP_Socket, _: net.Endpoint, err: dns.Dial_Error) {
		st := (^Cb_State)(d.user_data)
		st.called = true
		st.err    = err
	}, &st)
	defer dns.destroy(&d)

	testing.expect(t, !st.called, "dial_start must not synchronously re-enter callback")
	dns.wait(&d)
	testing.expect(t, st.called, "deferred callback should have run")
	testing.expect_value(t, st.err, dns.Dial_Error(net.Dial_Error.Port_Required))

	// Canceling a deferred sync callback delivers Lookup_Error.Canceled instead of the original error.
	st2: Cb_State
	d2: dns.Dial
	dns.start(&c, &d2, "127.0.0.1", 0, {}, proc(d: ^dns.Dial, _: nbio.TCP_Socket, _: net.Endpoint, err: dns.Dial_Error) {
		st := (^Cb_State)(d.user_data)
		st.called = true
		st.err    = err
	}, &st2)
	defer dns.destroy(&d2)
	dns.cancel(&d2)
	testing.expect(t, st2.called)
	testing.expect_value(t, st2.err, dns.Dial_Error(dns.Lookup_Error.Canceled))
}

@(test)
test_dial_loopback_ip_literals_and_addrs :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	srv4: _Test_TCP_Server
	testing.expect(t, _test_tcp_server_start(&srv4, {address = net.IP4_Loopback, port = 0}, send_byte = 0x42))
	defer _test_tcp_server_stop(&srv4)

	c: dns.Client
	defer dns.destroy(&c)

	// Dial via IPv4 literal on zero-initialized Client.
	sock, ep, err := dns.dial(&c, "127.0.0.1", srv4.endpoint.port)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, ep, srv4.endpoint)
	if err == nil {
		defer nbio.close(sock)
		b, ok := _recv_single_byte(sock)
		testing.expect(t, ok, "expected byte from accepted TCP server")
		testing.expect_value(t, b, byte(0x42))
	}

	// Dial via pre-resolved []net.Address (no Client needed), including > MAX_ADDRS truncation safety.
	many_addrs: [dns.MAX_ADDRS + 2]net.Address
	for i in 0 ..< len(many_addrs) {
		many_addrs[i] = net.IP4_Loopback
	}
	sock2, ep2, err2 := dns.dial(many_addrs[:], srv4.endpoint.port)
	testing.expect_value(t, err2, nil)
	testing.expect_value(t, ep2, srv4.endpoint)
	if err2 == nil {
		defer nbio.close(sock2)
		b, ok := _recv_single_byte(sock2)
		testing.expect(t, ok)
		testing.expect_value(t, b, byte(0x42))
	}

	// Dial via IPv6 literal when IPv6 loopback is available on this host.
	srv6: _Test_TCP_Server
	if _test_tcp_server_start(&srv6, {address = net.IP6_Loopback, port = 0}, send_byte = 0x66) {
		defer _test_tcp_server_stop(&srv6)

		sock6, ep6, err6 := dns.dial(&c, "[::1]", srv6.endpoint.port)
		testing.expect_value(t, err6, nil)
		testing.expect_value(t, ep6, srv6.endpoint)
		if err6 == nil {
			defer nbio.close(sock6)
			b, ok := _recv_single_byte(sock6)
			testing.expect(t, ok)
			testing.expect_value(t, b, byte(0x66))
		}
	}
}

@(test)
test_dial_happy_eyeballs_failover_stagger_and_preference :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	// Listen ONLY on IPv4 loopback.
	srv4: _Test_TCP_Server
	testing.expect(t, _test_tcp_server_start(&srv4, {address = net.IP4_Loopback, port = 0}, send_byte = 0x44))
	defer _test_tcp_server_stop(&srv4)

	port := srv4.endpoint.port

	// 1. Staggered Happy Eyeballs over [unroutable/blackhole, IP4_Loopback]:
	//    Either 192.0.2.1 fails immediately (fast failover) or hangs until the 25ms stagger
	//    launches 127.0.0.1 and cancels the losing attempt.
	blackhole_addrs := [?]net.Address{net.IP4_Address{192, 0, 2, 1}, net.IP4_Loopback}
	t0 := time.tick_now()
	sock, ep, err := dns.dial(blackhole_addrs[:], port, {
		attempt_delay = 25 * time.Millisecond,
		timeout       = 2 * time.Second,
	})
	elapsed := time.tick_since(t0)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, ep, srv4.endpoint)
	testing.expect(t, elapsed < time.Second, "Happy Eyeballs should not wait for blackholed candidate timeout")
	if err == nil {
		defer nbio.close(sock)
		b, ok := _recv_single_byte(sock)
		testing.expect(t, ok)
		testing.expect_value(t, b, byte(0x44))
	}

	// 2. Failover from closed [::1]:port to open 127.0.0.1:port.
	//    On POSIX, ::1 refuses immediately (no stagger wait); on Windows, the 25ms stagger wins.
	dual_addrs := [?]net.Address{net.IP6_Loopback, net.IP4_Loopback}
	sock2, ep2, err2 := dns.dial(dual_addrs[:], port, {
		attempt_delay = 25 * time.Millisecond,
		timeout       = 2 * time.Second,
	})
	testing.expect_value(t, err2, nil)
	testing.expect_value(t, ep2, srv4.endpoint)
	if err2 == nil {
		nbio.close(sock2)
	}

	// 3. Sequential mode (`attempt_delay < 0`) still fails over on error without staggering.
	//    Only test sequential failover with ::1 on POSIX where loopback refusal is instant.
	when ODIN_OS != .Windows {
		sock_seq, ep_seq, err_seq := dns.dial(dual_addrs[:], port, {
			attempt_delay = -1,
			timeout       = 2 * time.Second,
		})
		testing.expect_value(t, err_seq, nil)
		testing.expect_value(t, ep_seq, srv4.endpoint)
		if err_seq == nil {
			nbio.close(sock_seq)
		}
	}

	// 4. Dual-stack listeners on the same port: `.Any` prefers IPv6 (first in interleaved order),
	//    while `.IP4` selects IPv4.
	srv6: _Test_TCP_Server
	if _test_tcp_server_start(&srv6, {address = net.IP6_Loopback, port = port}, send_byte = 0x66) {
		defer _test_tcp_server_stop(&srv6)

		s_any, ep_any, e_any := dns.dial(dual_addrs[:], port, {pref = .Any})
		testing.expect_value(t, e_any, nil)
		testing.expect_value(t, ep_any, srv6.endpoint)
		if e_any == nil {
			nbio.close(s_any)
		}

		s_v4, ep_v4, e_v4 := dns.dial(dual_addrs[:], port, {pref = .IP4})
		testing.expect_value(t, e_v4, nil)
		testing.expect_value(t, ep_v4, srv4.endpoint)
		if e_v4 == nil {
			nbio.close(s_v4)
		}
	}
}

@(test)
test_dial_mock_dns_end_to_end_and_timeouts :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	// Listen ONLY on IPv4 loopback.
	srv4: _Test_TCP_Server
	testing.expect(t, _test_tcp_server_start(&srv4, {address = net.IP4_Loopback, port = 0}, send_byte = 0x55))
	defer _test_tcp_server_stop(&srv4)

	// 1. Mock DNS returns both AAAA (::1, not listening) and A (127.0.0.1, listening).
	dns_srv: _Mock_DNS
	_mock_dns_start(t, &dns_srv, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		xid, qtype, q, ok := _mock_parse_query(req)
		if !ok { return }

		b: [dynamic]byte
		defer delete(b)

		_mock_build_header(&b, xid, .No_Error, false, 1, 1)
		append(&b, ..q)
		if qtype == .IP6 {
			_mock_append_aaaa(&b, 12, 60, net.IP6_Loopback)
		} else {
			_mock_append_a(&b, 12, 60, net.IP4_Loopback)
		}
		_mock_send_reply(srv, b[:], src, is_tcp, tcp_conn)
	})
	defer _mock_dns_stop(&dns_srv)

	ns := [?]net.Endpoint{dns_srv.endpoint}
	c: dns.Client
	dns.client_init(&c, {nameservers = ns[:], ignore_hosts = true})
	defer dns.destroy(&c)

	sock, ep, err := dns.dial(&c, "happy.test", srv4.endpoint.port, {
		attempt_delay = 25 * time.Millisecond,
		timeout       = 2 * time.Second,
	})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, ep, srv4.endpoint)
	if err == nil {
		defer nbio.close(sock)
		b, ok := _recv_single_byte(sock)
		testing.expect(t, ok)
		testing.expect_value(t, b, byte(0x55))
	}

	// 2. Overall Dial timeout bounds a slow/silent DNS server even when Client timeout is 5s.
	silent_dns: _Mock_DNS
	_mock_dns_start(t, &silent_dns, nil) // Drops all DNS packets.
	defer _mock_dns_stop(&silent_dns)

	silent_ns := [?]net.Endpoint{silent_dns.endpoint}
	c_slow: dns.Client
	dns.client_init(&c_slow, {
		nameservers  = silent_ns[:],
		ignore_hosts = true,
		timeout      = 5 * time.Second,
	})
	defer dns.destroy(&c_slow)

	t0 := time.tick_now()
	_, _, terr := dns.dial(&c_slow, "timeout.test", srv4.endpoint.port, {
		timeout = 60 * time.Millisecond,
	})
	elapsed := time.tick_since(t0)
	testing.expect_value(t, terr, dns.Dial_Error(dns.Lookup_Error.Timeout))
	testing.expect(t, elapsed < time.Second, "Dial overall timeout should fire well before Client DNS timeout")

	// 3. Closed loopback port returns net.Dial_Error.Refused (POSIX) or Refused/Timeout (Windows).
	tmp_sock, tmp_err := nbio.listen_tcp({address = net.IP4_Loopback, port = 0})
	testing.expect_value(t, tmp_err, nil)
	closed_ep, cep_err := nbio.bound_endpoint(tmp_sock)
	testing.expect_value(t, cep_err, nil)
	nbio.close(tmp_sock)
	_ = nbio.tick(0)

	_, _, rerr := dns.dial(&c, "127.0.0.1", closed_ep.port, {timeout = 500 * time.Millisecond})
	when ODIN_OS == .Windows {
		testing.expect(
			t,
			rerr == net.Dial_Error.Refused || rerr == net.Dial_Error.Timeout,
			"expected Refused or Timeout dialing closed port on Windows",
		)
	} else {
		testing.expect_value(t, rerr, dns.Dial_Error(net.Dial_Error.Refused))
	}
}

@(test)
test_dial_async_wait_all_cancel_and_destroy_in_cb :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	srv: _Test_TCP_Server
	testing.expect(t, _test_tcp_server_start(&srv, {address = net.IP4_Loopback, port = 0}))
	defer _test_tcp_server_stop(&srv)

	c: dns.Client
	defer dns.destroy(&c)

	// 1. Concurrent async dials waited with `dns.wait(&d1, &d2)`.
	d1, d2: dns.Dial
	dns.start(&c, &d1, "127.0.0.1", srv.endpoint.port)
	defer dns.destroy(&d1)
	dns.start(&c, &d2, "127.0.0.1", srv.endpoint.port)
	defer dns.destroy(&d2)

	dns.wait(&d1, &d2)
	testing.expect_value(t, d1.err, nil)
	testing.expect_value(t, d2.err, nil)
	if d1.err == nil { nbio.close(d1.socket) }
	if d2.err == nil { nbio.close(d2.socket) }

	// 2. Cancel during async connect phase (before loop ticks); verifies no leaked ops on loop.
	Cb_Info :: struct {
		called: bool,
		err:    dns.Dial_Error,
	}
	info_conn: Cb_Info
	d_conn: dns.Dial
	addrs := [?]net.Address{net.IP4_Loopback, net.IP6_Loopback}
	dns.start(&d_conn, addrs[:], srv.endpoint.port, {attempt_delay = 50 * time.Millisecond}, proc(d: ^dns.Dial, sock: nbio.TCP_Socket, _: net.Endpoint, err: dns.Dial_Error) {
		info := (^Cb_Info)(d.user_data)
		info.called = true
		info.err    = err
		if err == nil { nbio.close(sock) }
	}, &info_conn)
	dns.cancel(&d_conn)
	dns.cancel(&d_conn) // Idempotent second cancel.
	dns.destroy(&d_conn)
	testing.expect(t, info_conn.called)
	testing.expect_value(t, info_conn.err, dns.Dial_Error(dns.Lookup_Error.Canceled))

	// Drain canceled ops; only `srv.accept_op` should remain on the loop.
	drain_conn := time.time_add(time.now(), 500 * time.Millisecond)
	for nbio.num_waiting() > 1 && time.diff(time.now(), drain_conn) > 0 {
		testing.expect_value(t, nbio.tick(10 * time.Millisecond), nil)
	}
	testing.expect_value(t, nbio.num_waiting(), 1)

	// 3. Cancel during async DNS phase (silent mock DNS server).
	silent_dns: _Mock_DNS
	_mock_dns_start(t, &silent_dns, nil)
	defer _mock_dns_stop(&silent_dns)

	silent_ns := [?]net.Endpoint{silent_dns.endpoint}
	c_silent: dns.Client
	dns.client_init(&c_silent, {nameservers = silent_ns[:], ignore_hosts = true})
	defer dns.destroy(&c_silent)

	info_dns: Cb_Info
	d_dns: dns.Dial
	dns.start(&c_silent, &d_dns, "cancel-dns.test", srv.endpoint.port, {}, proc(d: ^dns.Dial, sock: nbio.TCP_Socket, _: net.Endpoint, err: dns.Dial_Error) {
		info := (^Cb_Info)(d.user_data)
		info.called = true
		info.err    = err
		if err == nil { nbio.close(sock) }
	}, &info_dns)
	dns.cancel(&d_dns)
	dns.destroy(&d_dns)
	testing.expect(t, info_dns.called)
	testing.expect_value(t, info_dns.err, dns.Dial_Error(dns.Lookup_Error.Canceled))

	// Only `srv.accept_op` + `silent_dns.udp_op` should remain.
	drain_dns := time.time_add(time.now(), 500 * time.Millisecond)
	for nbio.num_waiting() > 2 && time.diff(time.now(), drain_dns) > 0 {
		testing.expect_value(t, nbio.tick(10 * time.Millisecond), nil)
	}
	testing.expect_value(t, nbio.num_waiting(), 2)

	// 4. `destroy(&d)` while in flight cancels silently without invoking user callback.
	silent_called := false
	d_silent: dns.Dial
	dns.start(&c_silent, &d_silent, "destroy-inflight.test", srv.endpoint.port, {}, proc(d: ^dns.Dial, sock: nbio.TCP_Socket, _: net.Endpoint, err: dns.Dial_Error) {
		called := (^bool)(d.user_data)
		called^ = true
		if err == nil { nbio.close(sock) }
	}, &silent_called)
	dns.destroy(&d_silent)
	testing.expect(t, !silent_called, "destroy on in-flight Dial must not invoke callback")

	// 5. Destroying Client while Dial is in DNS phase surfaces Lookup_Error.Canceled on timeout (no UAF).
	{
		d_orphan: dns.Dial
		{
			c_tmp: dns.Client
			dns.client_init(&c_tmp, {nameservers = silent_ns[:], ignore_hosts = true})
			dns.start(&c_tmp, &d_orphan, "orphan-dns.test", srv.endpoint.port, {timeout = 30 * time.Millisecond})
			dns.destroy(&c_tmp)
		}
		dns.wait(&d_orphan)
		testing.expect_value(t, d_orphan.err, dns.Dial_Error(dns.Lookup_Error.Canceled))
		dns.destroy(&d_orphan)
	}

	// 6. `destroy(d)` + `free(d)` called inside callback must be UAF-safe (verified under ASan).
	done_self := false
	d_heap := new(dns.Dial)
	dns.start(&c, d_heap, "127.0.0.1", srv.endpoint.port, {}, proc(d: ^dns.Dial, sock: nbio.TCP_Socket, _: net.Endpoint, err: dns.Dial_Error) {
		done := (^bool)(d.user_data)
		done^ = true
		if err == nil {
			nbio.close(sock)
		}
		dns.destroy(d)
		free(d)
	}, &done_self)
	_ = nbio.run_until(&done_self)
	testing.expect(t, done_self)
}
