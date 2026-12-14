package test_core_net_dns

import "core:mem"
import "core:nbio"
import "core:net"
import "core:net/dns"
import "core:testing"
import "core:time"

// --- Minimal same-loop mock UDP + TCP DNS server for deterministic offline tests ---

_Mock_Handler :: #type proc(
	srv:      ^_Mock_DNS,
	req:      []byte,
	src:      net.Endpoint,
	is_tcp:   bool,
	tcp_conn: net.TCP_Socket,
)

_Mock_DNS :: struct {
	udp_sock:  net.UDP_Socket,
	tcp_sock:  net.TCP_Socket,
	has_tcp:   bool,
	endpoint:  net.Endpoint,
	udp_op:    ^nbio.Operation,
	tcp_op:    ^nbio.Operation,
	rx_buf:    [1500]byte,
	handler:   _Mock_Handler,
	user_data: rawptr,
	udp_count: int,
	tcp_count: int,
	stopped:   bool,
}

_mock_dns_start :: proc(t: ^testing.T, srv: ^_Mock_DNS, handler: _Mock_Handler, user_data: rawptr = nil, with_tcp := false) {
	srv^ = {
		handler   = handler,
		user_data = user_data,
	}

	if with_tcp {
		// Bind TCP ephemeral port first, then bind UDP to the exact same port.
		for _ in 0 ..< 32 {
			tsock, terr := nbio.listen_tcp({address = net.IP4_Loopback, port = 0})
			if terr != nil {
				continue
			}
			ep, berr := nbio.bound_endpoint(tsock)
			if berr != nil {
				nbio.close(tsock)
				continue
			}
			usock, uerr := nbio.create_udp_socket(.IP4)
			if uerr != nil {
				nbio.close(tsock)
				continue
			}
			if nbio.bind(usock, ep) != nil {
				nbio.close(usock)
				nbio.close(tsock)
				continue
			}
			srv.tcp_sock = tsock
			srv.udp_sock = usock
			srv.has_tcp  = true
			srv.endpoint = ep
			break
		}
		testing.expect(t, srv.has_tcp, "failed to bind dual UDP+TCP mock DNS port")
		srv.tcp_op = nbio.accept_poly(srv.tcp_sock, srv, _mock_on_accept)
	} else {
		usock, uerr := nbio.create_udp_socket(.IP4)
		testing.expect_value(t, uerr, nil)
		testing.expect_value(t, nbio.bind(usock, {address = net.IP4_Loopback, port = 0}), nil)
		ep, berr := nbio.bound_endpoint(usock)
		testing.expect_value(t, berr, nil)
		srv.udp_sock = usock
		srv.endpoint = ep
	}

	srv.udp_op = nbio.recv_poly(srv.udp_sock, {srv.rx_buf[:]}, srv, _mock_on_udp_recv)
}

_mock_dns_stop :: proc(srv: ^_Mock_DNS) {
	srv.stopped = true
	if srv.udp_op != nil {
		nbio.cancel(srv.udp_op)
		srv.udp_op = nil
	} else {
		nbio.close(srv.udp_sock)
	}
	if srv.tcp_op != nil {
		nbio.remove(srv.tcp_op)
		srv.tcp_op = nil
	}
	if srv.has_tcp {
		nbio.close(srv.tcp_sock)
		srv.has_tcp = false
	}
}

_mock_on_udp_recv :: proc(op: ^nbio.Operation, srv: ^_Mock_DNS) {
	srv.udp_op = nil
	if srv.stopped || op.canceled || op.recv.err != nil {
		if srv.stopped {
			nbio.close(srv.udp_sock)
		}
		return
	}
	srv.udp_count += 1
	if srv.handler != nil {
		srv.handler(srv, srv.rx_buf[:op.recv.received], op.recv.source, false, 0)
	}
	if !srv.stopped {
		srv.udp_op = nbio.recv_poly(srv.udp_sock, {srv.rx_buf[:]}, srv, _mock_on_udp_recv)
	} else {
		nbio.close(srv.udp_sock)
	}
}

_Mock_TCP_Conn :: struct {
	srv:     ^_Mock_DNS,
	sock:    net.TCP_Socket,
	len_buf: [2]byte,
	req_buf: []byte,
}

_mock_on_accept :: proc(op: ^nbio.Operation, srv: ^_Mock_DNS) {
	srv.tcp_op = nil
	if srv.stopped || op.canceled || op.accept.err != nil {
		return
	}
	conn := new(_Mock_TCP_Conn)
	conn.srv  = srv
	conn.sock = op.accept.client
	nbio.recv_poly(conn.sock, {conn.len_buf[:]}, conn, _mock_on_tcp_len, all = true)
	if !srv.stopped {
		srv.tcp_op = nbio.accept_poly(srv.tcp_sock, srv, _mock_on_accept)
	}
}

_mock_on_tcp_len :: proc(op: ^nbio.Operation, conn: ^_Mock_TCP_Conn) {
	if op.recv.err != nil || op.recv.received != 2 {
		nbio.close(conn.sock)
		free(conn)
		return
	}
	msg_len := int(transmute(u16be)conn.len_buf)
	if msg_len < 12 {
		nbio.close(conn.sock)
		free(conn)
		return
	}
	conn.req_buf = make([]byte, msg_len)
	nbio.recv_poly(conn.sock, {conn.req_buf}, conn, _mock_on_tcp_body, all = true)
}

_mock_on_tcp_body :: proc(op: ^nbio.Operation, conn: ^_Mock_TCP_Conn) {
	if op.recv.err != nil || op.recv.received != len(conn.req_buf) {
		delete(conn.req_buf)
		nbio.close(conn.sock)
		free(conn)
		return
	}
	conn.srv.tcp_count += 1
	if conn.srv.handler != nil {
		conn.srv.handler(conn.srv, conn.req_buf, {}, true, conn.sock)
	}
	delete(conn.req_buf)
	free(conn)
}

// Sends a copy of `pkt` over UDP (or 2-byte length-prefixed TCP, closing `tcp_conn` on completion).
_mock_send_reply :: proc(srv: ^_Mock_DNS, pkt: []byte, dst: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
	if is_tcp {
		buf := make([]byte, 2 + len(pkt))
		l := u16be(len(pkt))
		mem.copy(&buf[0], &l, 2)
		copy(buf[2:], pkt)
		nbio.send_poly2(tcp_conn, {buf}, buf, tcp_conn, proc(_: ^nbio.Operation, buf: []byte, sock: net.TCP_Socket) {
			delete(buf)
			nbio.close(sock)
		}, all = true)
	} else {
		buf := make([]byte, len(pkt))
		copy(buf, pkt)
		nbio.send_poly(srv.udp_sock, {buf}, buf, proc(_: ^nbio.Operation, buf: []byte) {
			delete(buf)
		}, endpoint = dst)
	}
}

// Extracts transaction ID, question record type, and raw question bytes from a DNS query.
_mock_parse_query :: proc(req: []byte) -> (xid: u16be, qtype: net.DNS_Record_Type, question: []byte, ok: bool) {
	if len(req) < 12 {
		return
	}
	xid = transmute(u16be)[2]byte{req[0], req[1]}
	hn_sz, hok := net.skip_hostname(req, 12)
	if !hok || 12 + hn_sz + 4 > len(req) {
		return
	}
	qt := transmute(u16be)[2]byte{req[12 + hn_sz], req[12 + hn_sz + 1]}
	qtype = net.DNS_Record_Type(qt)
	question = req[12 : 12 + hn_sz + 4]
	ok = true
	return
}

_mock_append_u16be :: proc(b: ^[dynamic]byte, v: u16) {
	be := u16be(v)
	bytes := transmute([2]byte)be
	append(b, bytes[0], bytes[1])
}

_mock_append_u32be :: proc(b: ^[dynamic]byte, v: u32) {
	be := u32be(v)
	bytes := transmute([4]byte)be
	append(b, bytes[0], bytes[1], bytes[2], bytes[3])
}

_mock_build_header :: proc(
	b:         ^[dynamic]byte,
	xid:       u16be,
	rcode:     net.DNS_Response_Code,
	truncated: bool,
	qdcount:   u16,
	ancount:   u16,
	arcount:   u16 = 0,
) {
	hdr := net.DNS_Header{
		id                     = xid,
		is_response            = true,
		is_truncated           = truncated,
		is_recursion_desired   = true,
		is_recursion_available = true,
		response_code          = rcode,
	}
	_, bits := net.pack_dns_header(hdr)
	id_b := transmute([2]byte)xid
	bits_b := transmute([2]byte)bits
	append(b, id_b[0], id_b[1], bits_b[0], bits_b[1])
	_mock_append_u16be(b, qdcount)
	_mock_append_u16be(b, ancount)
	_mock_append_u16be(b, 0)       // nscount
	_mock_append_u16be(b, arcount) // arcount
}

_mock_append_a :: proc(b: ^[dynamic]byte, name_ptr_off: u16, ttl: u32, addr: net.IP4_Address) {
	_mock_append_u16be(b, 0xC000 | name_ptr_off)
	_mock_append_u16be(b, u16(net.DNS_Record_Type.IP4))
	_mock_append_u16be(b, 1) // IN
	_mock_append_u32be(b, ttl)
	_mock_append_u16be(b, 4)
	append(b, addr[0], addr[1], addr[2], addr[3])
}

_mock_append_aaaa :: proc(b: ^[dynamic]byte, name_ptr_off: u16, ttl: u32, addr: net.IP6_Address) {
	_mock_append_u16be(b, 0xC000 | name_ptr_off)
	_mock_append_u16be(b, u16(net.DNS_Record_Type.IP6))
	_mock_append_u16be(b, 1) // IN
	_mock_append_u32be(b, ttl)
	_mock_append_u16be(b, 16)
	raw := transmute([16]byte)addr
	append(b, ..raw[:])
}

// --- Offline non-blocking DNS tests ---

@(test)
test_wire_parallel_aaaa_and_a_and_interleaving :: proc(t: ^testing.T) {
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	Pending_Reply :: struct {
		srv: ^_Mock_DNS,
		pkt: []byte,
		dst: net.Endpoint,
	}
	State :: struct {
		saw_aaaa:         bool,
		saw_a:            bool,
		both_before_send: bool,
		pending:          [dynamic]Pending_Reply,
	}
	st: State
	defer delete(st.pending)

	srv: _Mock_DNS
	_mock_dns_start(t, &srv, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		st := (^State)(srv.user_data)
		xid, qtype, q, ok := _mock_parse_query(req)
		if !ok { return }

		b: [dynamic]byte
		defer delete(b)

		ip6_1 := net.IP6_Address{0x2001, 0x0db8, 0, 0, 0, 0, 0, 1}
		ip6_2 := net.IP6_Address{0x2001, 0x0db8, 0, 0, 0, 0, 0, 2}
		ip4_1 := net.IP4_Address{203, 0, 113, 10}

		if qtype == .IP6 {
			st.saw_aaaa = true
			_mock_build_header(&b, xid, .No_Error, false, 1, 2)
			append(&b, ..q)
			_mock_append_aaaa(&b, 12, 120, ip6_1)
			_mock_append_aaaa(&b, 12, 60, ip6_2)
		} else if qtype == .IP4 {
			st.saw_a = true
			_mock_build_header(&b, xid, .No_Error, false, 1, 1)
			append(&b, ..q)
			_mock_append_a(&b, 12, 90, ip4_1)
		}

		pkt_copy := make([]byte, len(b))
		copy(pkt_copy, b[:])
		append(&st.pending, Pending_Reply{srv = srv, pkt = pkt_copy, dst = src})

		// Wait until BOTH AAAA and A have arrived before sending either reply!
		// A sequential resolver would deadlock and time out here.
		if st.saw_aaaa && st.saw_a {
			st.both_before_send = true
			for p in st.pending {
				_mock_send_reply(p.srv, p.pkt, p.dst, false, 0)
				delete(p.pkt)
			}
			clear(&st.pending)
		}
	}, &st)
	defer _mock_dns_stop(&srv)

	ns := [?]net.Endpoint{srv.endpoint}
	c: dns.Client
	dns.client_init(&c, {timeout = 2 * time.Second, nameservers = ns[:]})
	defer dns.destroy(&c)

	addrs, err := dns.resolve(&c, "dual.test", .Any)
	testing.expect_value(t, err, nil)
	defer delete(addrs)

	testing.expect(t, st.both_before_send, "expected AAAA and A queries to be issued concurrently")
	testing.expect_value(t, len(addrs), 3)
	if len(addrs) == 3 {
		testing.expect_value(t, addrs[0], net.Address(net.IP6_Address{0x2001, 0x0db8, 0, 0, 0, 0, 0, 1}))
		testing.expect_value(t, addrs[1], net.Address(net.IP4_Address{203, 0, 113, 10}))
		testing.expect_value(t, addrs[2], net.Address(net.IP6_Address{0x2001, 0x0db8, 0, 0, 0, 0, 0, 2}))
	}

	// Second call must hit the cache (no additional UDP queries).
	count_before := srv.udp_count
	addrs2, err2 := dns.resolve(&c, "DUAL.TEST.", .Any)
	testing.expect_value(t, err2, nil)
	defer delete(addrs2)
	testing.expect_value(t, srv.udp_count, count_before)
}

@(test)
test_wire_inflight_coalescing_and_partial_cancel :: proc(t: ^testing.T) {
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	Delayed :: struct {
		srv: ^_Mock_DNS,
		pkt: []byte,
		dst: net.Endpoint,
	}

	srv: _Mock_DNS
	_mock_dns_start(t, &srv, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		xid, qtype, q, ok := _mock_parse_query(req)
		if !ok { return }

		b: [dynamic]byte
		defer delete(b)
		if qtype == .IP6 {
			_mock_build_header(&b, xid, .No_Error, false, 1, 1)
			append(&b, ..q)
			_mock_append_aaaa(&b, 12, 60, net.IP6_Loopback)
		} else {
			_mock_build_header(&b, xid, .No_Error, false, 1, 1)
			append(&b, ..q)
			_mock_append_a(&b, 12, 60, net.IP4_Address{192, 0, 2, 42})
		}

		d := new(Delayed)
		d.srv = srv
		d.pkt = make([]byte, len(b))
		copy(d.pkt, b[:])
		d.dst = src
		nbio.timeout_poly(40 * time.Millisecond, d, proc(_: ^nbio.Operation, d: ^Delayed) {
			if !d.srv.stopped {
				_mock_send_reply(d.srv, d.pkt, d.dst, false, 0)
			}
			delete(d.pkt)
			free(d)
		})
	})
	defer _mock_dns_stop(&srv)

	ns := [?]net.Endpoint{srv.endpoint}
	c: dns.Client
	dns.client_init(&c, {timeout = 2 * time.Second, nameservers = ns[:]})
	defer dns.destroy(&c)

	q_any, q_ip4, q_ip6: dns.Query
	dns.start(&c, &q_any, "coalesce.test", .Any)
	defer dns.destroy(&q_any)
	dns.start(&c, &q_ip4, "coalesce.test", .IP4)
	defer dns.destroy(&q_ip4)
	dns.start(&c, &q_ip6, "coalesce.test", .IP6)
	defer dns.destroy(&q_ip6)

	// Tick once so all three hit _query_tick and coalesce onto the single `.Any` in-flight op.
	testing.expect_value(t, nbio.tick(0), nil)

	// Cancel one coalesced waiter while in flight; the other two must still finish cleanly.
	dns.cancel(&q_ip4)
	testing.expect_value(t, q_ip4.err, dns.Error(dns.Lookup_Error.Canceled))

	dns.wait(&q_any, &q_ip6)
	testing.expect_value(t, q_any.err, nil)
	testing.expect_value(t, len(q_any.addrs), 2)
	testing.expect_value(t, q_ip6.err, nil)
	testing.expect_value(t, len(q_ip6.addrs), 1)
	if len(q_ip6.addrs) == 1 {
		testing.expect_value(t, q_ip6.addrs[0], net.Address(net.IP6_Loopback))
	}

	// Only 1 AAAA + 1 A packet should have hit the wire for all three queries combined.
	testing.expect_value(t, srv.udp_count, 2)
}

@(test)
test_wire_full_cancel_and_client_destroy_inflight :: proc(t: ^testing.T) {
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	// Silent blackhole UDP server (never replies).
	srv: _Mock_DNS
	_mock_dns_start(t, &srv, nil)
	defer _mock_dns_stop(&srv)

	ns := [?]net.Endpoint{srv.endpoint}

	// 1. Canceling the last waiter cancels the underlying 5s UDP recv immediately.
	{
		c: dns.Client
		dns.client_init(&c, {timeout = 5 * time.Second, nameservers = ns[:]})
		defer dns.destroy(&c)

		start := time.tick_now()
		q: dns.Query
		dns.start(&c, &q, "blackhole.test", .Any)
		defer dns.destroy(&q)

		// Tick twice so `_query_tick` runs and arms UDP send+recv in kernel.
		testing.expect_value(t, nbio.tick(0), nil)
		testing.expect_value(t, nbio.tick(0), nil)

		dns.cancel(&q)
		testing.expect_value(t, q.err, dns.Error(dns.Lookup_Error.Canceled))

		// Drain canceled nbio ops; must finish well under the 5s timeout.
		testing.expect_value(t, nbio.tick(100 * time.Millisecond), nil)
		testing.expect(t, time.tick_since(start) < time.Second, "cancel took too long to abort in-flight recv")
	}

	// 2. Destroying Client directly while an async query is in flight must not UAF or leak.
	{
		q: dns.Query
		{
			c: dns.Client
			dns.client_init(&c, {timeout = 5 * time.Second, nameservers = ns[:]})

			dns.start(&c, &q, "destroy-inflight.test", .Any)
			testing.expect_value(t, nbio.tick(0), nil)
			testing.expect_value(t, nbio.tick(0), nil)

			dns.destroy(&c)
			// `c` goes out of scope immediately while canceled nbio ops drain below.
		}
		testing.expect_value(t, q.err, dns.Error(dns.Lookup_Error.Canceled))
		dns.destroy(&q)
		testing.expect_value(t, nbio.tick(100 * time.Millisecond), nil)
	}
}

@(test)
test_wire_timeout_and_nameserver_failover :: proc(t: ^testing.T) {
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	srv_silent: _Mock_DNS
	_mock_dns_start(t, &srv_silent, nil)
	defer _mock_dns_stop(&srv_silent)

	srv_servfail: _Mock_DNS
	_mock_dns_start(t, &srv_servfail, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		xid, _, q, ok := _mock_parse_query(req)
		if !ok { return }
		b: [dynamic]byte
		defer delete(b)
		_mock_build_header(&b, xid, .Server_Failure, false, 1, 0)
		append(&b, ..q)
		_mock_send_reply(srv, b[:], src, false, 0)
	})
	defer _mock_dns_stop(&srv_servfail)

	srv_good: _Mock_DNS
	_mock_dns_start(t, &srv_good, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		xid, _, q, ok := _mock_parse_query(req)
		if !ok { return }
		b: [dynamic]byte
		defer delete(b)
		_mock_build_header(&b, xid, .No_Error, false, 1, 1)
		append(&b, ..q)
		_mock_append_a(&b, 12, 60, net.IP4_Address{198, 51, 100, 7})
		_mock_send_reply(srv, b[:], src, false, 0)
	})
	defer _mock_dns_stop(&srv_good)

	// 1. Silent primary fails over to good secondary within overall timeout.
	{
		ns := [?]net.Endpoint{srv_silent.endpoint, srv_good.endpoint}
		c: dns.Client
		dns.client_init(&c, {timeout = 400 * time.Millisecond, nameservers = ns[:]})
		defer dns.destroy(&c)

		addrs, err := dns.resolve(&c, "failover-timeout.test", .IP4)
		testing.expect_value(t, err, nil)
		defer delete(addrs)
		testing.expect_value(t, len(addrs), 1)
		if len(addrs) == 1 {
			testing.expect_value(t, addrs[0], net.Address(net.IP4_Address{198, 51, 100, 7}))
		}
		testing.expect(t, srv_silent.udp_count >= 1)
		testing.expect_value(t, srv_good.udp_count, 1)
	}

	// 2. SERVFAIL primary immediately fails over to good secondary.
	{
		ns := [?]net.Endpoint{srv_servfail.endpoint, srv_good.endpoint}
		c: dns.Client
		dns.client_init(&c, {timeout = 2 * time.Second, nameservers = ns[:]})
		defer dns.destroy(&c)

		start := time.tick_now()
		addrs, err := dns.resolve(&c, "failover-servfail.test", .IP4)
		testing.expect_value(t, err, nil)
		defer delete(addrs)
		testing.expect(t, time.tick_since(start) < 500 * time.Millisecond)
		testing.expect_value(t, srv_servfail.udp_count, 1)
		testing.expect_value(t, srv_good.udp_count, 2)
	}

	// 3. All silent -> returns Timeout (and does NOT negatively cache).
	{
		ns := [?]net.Endpoint{srv_silent.endpoint}
		c: dns.Client
		dns.client_init(&c, {timeout = 80 * time.Millisecond, nameservers = ns[:]})
		defer dns.destroy(&c)

		_, err := dns.resolve(&c, "only-silent.test", .IP4)
		testing.expect_value(t, err, dns.Error(dns.Lookup_Error.Timeout))

		_, _, cached := dns._cache_lookup(&c, "only-silent.test", .IP4, context.allocator)
		testing.expect(t, !cached, "timeout must not be negatively cached")
	}
}

@(test)
test_wire_nxdomain_stops_failover_and_negative_caches :: proc(t: ^testing.T) {
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	srv_nx: _Mock_DNS
	_mock_dns_start(t, &srv_nx, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		xid, _, q, ok := _mock_parse_query(req)
		if !ok { return }
		b: [dynamic]byte
		defer delete(b)
		_mock_build_header(&b, xid, .Name_Error, false, 1, 0)
		append(&b, ..q)
		_mock_send_reply(srv, b[:], src, false, 0)
	})
	defer _mock_dns_stop(&srv_nx)

	srv_backup: _Mock_DNS
	_mock_dns_start(t, &srv_backup, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		xid, _, q, ok := _mock_parse_query(req)
		if !ok { return }
		b: [dynamic]byte
		defer delete(b)
		_mock_build_header(&b, xid, .No_Error, false, 1, 1)
		append(&b, ..q)
		_mock_append_a(&b, 12, 60, net.IP4_Address{198, 51, 100, 99})
		_mock_send_reply(srv, b[:], src, false, 0)
	})
	defer _mock_dns_stop(&srv_backup)

	ns := [?]net.Endpoint{srv_nx.endpoint, srv_backup.endpoint}
	c: dns.Client
	dns.client_init(&c, {timeout = 2 * time.Second, negative_ttl = 5 * time.Second, nameservers = ns[:]})
	defer dns.destroy(&c)

	_, err1 := dns.resolve(&c, "does-not-exist.test", .IP4)
	testing.expect_value(t, err1, dns.Error(dns.Lookup_Error.No_Addresses))
	testing.expect_value(t, srv_nx.udp_count, 1)
	testing.expect_value(t, srv_backup.udp_count, 0)

	// Repeat lookup must hit negative cache without sending any packet.
	_, err2 := dns.resolve(&c, "does-not-exist.test", .IP4)
	testing.expect_value(t, err2, dns.Error(dns.Lookup_Error.No_Addresses))
	testing.expect_value(t, srv_nx.udp_count, 1)
}

@(test)
test_wire_spoofed_packet_ignored :: proc(t: ^testing.T) {
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()

	spoofer_sock, serr := nbio.create_udp_socket(.IP4)
	testing.expect_value(t, serr, nil)
	testing.expect_value(t, nbio.bind(spoofer_sock, {address = net.IP4_Loopback, port = 0}), nil)
	defer nbio.close(spoofer_sock)
	defer _ = nbio.run()

	srv: _Mock_DNS
	_mock_dns_start(t, &srv, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		spoofer := (^net.UDP_Socket)(srv.user_data)^
		xid, _, q, ok := _mock_parse_query(req)
		if !ok { return }

		// 1. Spoofed source endpoint (wrong port, right xid) with poisoned IP.
		{
			b: [dynamic]byte
			defer delete(b)
			_mock_build_header(&b, xid, .No_Error, false, 1, 1)
			append(&b, ..q)
			_mock_append_a(&b, 12, 60, net.IP4_Address{6, 6, 6, 6})
			buf := make([]byte, len(b))
			copy(buf, b[:])
			nbio.send_poly(spoofer, {buf}, buf, proc(_: ^nbio.Operation, buf: []byte) { delete(buf) }, endpoint = src)
		}

		// 2. Right source endpoint, wrong xid, with poisoned IP.
		{
			b: [dynamic]byte
			defer delete(b)
			_mock_build_header(&b, xid ~ 0x00FF, .No_Error, false, 1, 1)
			append(&b, ..q)
			_mock_append_a(&b, 12, 60, net.IP4_Address{7, 7, 7, 7})
			_mock_send_reply(srv, b[:], src, false, 0)
		}

		// 3. Legitimate reply from right source with right xid.
		{
			b: [dynamic]byte
			defer delete(b)
			_mock_build_header(&b, xid, .No_Error, false, 1, 1)
			append(&b, ..q)
			_mock_append_a(&b, 12, 60, net.IP4_Address{203, 0, 113, 55})
			_mock_send_reply(srv, b[:], src, false, 0)
		}
	}, &spoofer_sock)
	defer _mock_dns_stop(&srv)

	ns := [?]net.Endpoint{srv.endpoint}
	c: dns.Client
	dns.client_init(&c, {timeout = 2 * time.Second, nameservers = ns[:]})
	defer dns.destroy(&c)

	addrs, err := dns.resolve(&c, "spoof.test", .IP4)
	testing.expect_value(t, err, nil)
	defer delete(addrs)
	testing.expect_value(t, len(addrs), 1)
	if len(addrs) == 1 {
		testing.expect_value(t, addrs[0], net.Address(net.IP4_Address{203, 0, 113, 55}))
	}
}

@(test)
test_wire_truncated_tcp_fallback_cname_and_glue_ignored :: proc(t: ^testing.T) {
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	srv: _Mock_DNS
	_mock_dns_start(t, &srv, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		xid, _, q, ok := _mock_parse_query(req)
		if !ok { return }

		b: [dynamic]byte
		defer delete(b)

		if !is_tcp {
			// UDP reply sets TC=1 (truncated) with a partial decoy record that must be discarded.
			_mock_build_header(&b, xid, .No_Error, true, 1, 1)
			append(&b, ..q)
			_mock_append_a(&b, 12, 60, net.IP4_Address{198, 51, 100, 1})
			_mock_send_reply(srv, b[:], src, false, 0)
			return
		}

		// TCP reply: 1 CNAME + 18 A records (> 256 bytes, testing compression pointer >= 256!)
		// + 1 decoy A record in the Additional section (must be ignored).
		N_ADDRS :: 18
		_mock_build_header(&b, xid, .No_Error, false, 1, 1 + N_ADDRS, arcount = 1)
		append(&b, ..q)

		// Answer 1: CNAME pointing to "target.example" (embedded uncompressed in rdata).
		_mock_append_u16be(&b, 0xC000 | 12)
		_mock_append_u16be(&b, u16(net.DNS_Record_Type.CNAME))
		_mock_append_u16be(&b, 1)
		_mock_append_u32be(&b, 300)
		cname_rdata := [?]byte{6, 't', 'a', 'r', 'g', 'e', 't', 7, 'e', 'x', 'a', 'm', 'p', 'l', 'e', 0}
		_mock_append_u16be(&b, u16(len(cname_rdata)))
		cname_off := u16(len(b))
		append(&b, ..cname_rdata[:])

		// Answers 2..19: 18 A records. The 17th record uses an uncompressed name at offset >= 256,
		// and the 18th points to it via a compression pointer with high byte 0xC1 (>= 256)!
		high_name_off: u16 = cname_off
		for i in 0 ..< N_ADDRS {
			if i == N_ADDRS - 2 {
				high_name_off = u16(len(b))
				append(&b, ..cname_rdata[:])
				_mock_append_u16be(&b, u16(net.DNS_Record_Type.IP4))
				_mock_append_u16be(&b, 1)
				_mock_append_u32be(&b, 60)
				_mock_append_u16be(&b, 4)
				append(&b, 203, 0, 113, u8(i + 1))
			} else if i == N_ADDRS - 1 {
				_mock_append_a(&b, high_name_off, 60, net.IP4_Address{203, 0, 113, u8(i + 1)})
			} else {
				_mock_append_a(&b, cname_off, 60, net.IP4_Address{203, 0, 113, u8(i + 1)})
			}
		}

		// Additional section decoy glue A record (must NOT be returned as an answer).
		_mock_append_a(&b, 12, 60, net.IP4_Address{198, 51, 100, 250})

		_mock_send_reply(srv, b[:], {}, true, tcp_conn)
	}, with_tcp = true)
	defer _mock_dns_stop(&srv)

	ns := [?]net.Endpoint{srv.endpoint}
	c: dns.Client
	dns.client_init(&c, {timeout = 2 * time.Second, nameservers = ns[:]})
	defer dns.destroy(&c)

	addrs, err := dns.resolve(&c, "large.test", .IP4)
	testing.expect_value(t, err, nil)
	defer delete(addrs)

	testing.expect_value(t, srv.udp_count, 1)
	testing.expect_value(t, srv.tcp_count, 1)
	testing.expect_value(t, len(addrs), 18)
	if len(addrs) == 18 {
		testing.expect_value(t, addrs[0], net.Address(net.IP4_Address{203, 0, 113, 1}))
		testing.expect_value(t, addrs[17], net.Address(net.IP4_Address{203, 0, 113, 18}))
	}
}

@(test)
test_wire_separate_prefs_inflight_and_nodata_cache :: proc(t: ^testing.T) {
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	srv: _Mock_DNS
	_mock_dns_start(t, &srv, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		xid, qtype, q, ok := _mock_parse_query(req)
		if !ok { return }

		b: [dynamic]byte
		defer delete(b)

		// Distinguish "v4only.test" (NODATA for AAAA) vs "split.test" (both A and AAAA).
		is_v4only := len(q) >= 7 && string(q[1:7]) == "v4only"
		if qtype == .IP6 {
			if is_v4only {
				_mock_build_header(&b, xid, .No_Error, false, 1, 0)
				append(&b, ..q)
			} else {
				_mock_build_header(&b, xid, .No_Error, false, 1, 1)
				append(&b, ..q)
				_mock_append_aaaa(&b, 12, 60, net.IP6_Address{0x2001, 0x0db8, 0, 0, 0, 0, 0, 9})
			}
		} else {
			_mock_build_header(&b, xid, .No_Error, false, 1, 1)
			append(&b, ..q)
			_mock_append_a(&b, 12, 60, net.IP4_Address{203, 0, 113, 88})
		}
		_mock_send_reply(srv, b[:], src, false, 0)
	})
	defer _mock_dns_stop(&srv)

	ns := [?]net.Endpoint{srv.endpoint}
	c: dns.Client
	dns.client_init(&c, {timeout = 2 * time.Second, nameservers = ns[:]})
	defer dns.destroy(&c)

	// 1. Concurrent `.IP4` and `.IP6` queries for the same host track separate in-flight keys,
	//    complete concurrently, and cache independently without clobbering each other.
	q4, q6: dns.Query
	dns.start(&c, &q4, "split.test", .IP4)
	defer dns.destroy(&q4)
	dns.start(&c, &q6, "split.test", .IP6)
	defer dns.destroy(&q6)

	dns.wait(&q4, &q6)
	testing.expect_value(t, q4.err, nil)
	testing.expect_value(t, len(q4.addrs), 1)
	testing.expect_value(t, q6.err, nil)
	testing.expect_value(t, len(q6.addrs), 1)
	testing.expect_value(t, srv.udp_count, 2)

	c4, ce4 := dns.resolve(&c, "split.test", .IP4)
	testing.expect_value(t, ce4, nil)
	defer delete(c4)
	testing.expect_value(t, len(c4), 1)
	c6, ce6 := dns.resolve(&c, "split.test", .IP6)
	testing.expect_value(t, ce6, nil)
	defer delete(c6)
	testing.expect_value(t, len(c6), 1)
	testing.expect_value(t, srv.udp_count, 2) // Both cached!

	// 2. IPv4-only host (NODATA on AAAA, A present) resolves via `.Any` and caches empty AAAA.
	v4_addrs, v4_err := dns.resolve(&c, "v4only.test", .Any)
	testing.expect_value(t, v4_err, nil)
	defer delete(v4_addrs)
	testing.expect_value(t, len(v4_addrs), 1)
	testing.expect_value(t, srv.udp_count, 4)

	v4_cached, v4_cerr := dns.resolve(&c, "v4only.test", .Any)
	testing.expect_value(t, v4_cerr, nil)
	defer delete(v4_cached)
	testing.expect_value(t, srv.udp_count, 4)

	_, v6_cached_err := dns.resolve(&c, "v4only.test", .IP6)
	testing.expect_value(t, v6_cached_err, dns.Error(dns.Lookup_Error.No_Addresses))
	testing.expect_value(t, srv.udp_count, 4)
}

@(test)
test_wire_resolution_delay_cancels_blackholed_family :: proc(t: ^testing.T) {
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	// Answers A immediately, drops AAAA completely (simulating blackholed IPv6 DNS).
	srv: _Mock_DNS
	_mock_dns_start(t, &srv, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		xid, qtype, q, ok := _mock_parse_query(req)
		if !ok || qtype != .IP4 { return }
		b: [dynamic]byte
		defer delete(b)
		_mock_build_header(&b, xid, .No_Error, false, 1, 1)
		append(&b, ..q)
		_mock_append_a(&b, 12, 60, net.IP4_Address{203, 0, 113, 77})
		_mock_send_reply(srv, b[:], src, false, 0)
	})
	defer _mock_dns_stop(&srv)

	ns := [?]net.Endpoint{srv.endpoint}
	c: dns.Client
	dns.client_init(&c, {timeout = 5 * time.Second, nameservers = ns[:]})
	defer dns.destroy(&c)

	start := time.tick_now()
	addrs, err := dns.resolve(&c, "v6-blackhole.test", .Any)
	elapsed := time.tick_since(start)

	testing.expect_value(t, err, nil)
	defer delete(addrs)
	testing.expect(t, elapsed < time.Second, "expected 50ms resolution delay to cut off blackholed AAAA well before 5s timeout")
	testing.expect_value(t, len(addrs), 1)
	if len(addrs) == 1 {
		testing.expect_value(t, addrs[0], net.Address(net.IP4_Address{203, 0, 113, 77}))
	}

	// A side is cached, but timed-out AAAA side must NOT be falsely cached as empty.
	a4, e4, h4 := dns._cache_lookup(&c, "v6-blackhole.test", .IP4, context.allocator)
	testing.expect(t, h4)
	testing.expect_value(t, e4, nil)
	delete(a4)

	_, _, h6 := dns._cache_lookup(&c, "v6-blackhole.test", .IP6, context.allocator)
	testing.expect(t, !h6, "timed-out AAAA family must not be cached as empty")

	_, _, hany := dns._cache_lookup(&c, "v6-blackhole.test", .Any, context.allocator)
	testing.expect(t, !hany, "partial result must not be cached under .Any")
}

@(test)
test_sync_start_defers_cb_and_cancel_frees_addrs :: proc(t: ^testing.T) {
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	c: dns.Client
	defer dns.destroy(&c)

	// 1. With cb == nil, IP literal completes synchronously in 0 ticks.
	q_sync: dns.Query
	dns.start(&c, &q_sync, "127.0.0.1")
	defer dns.destroy(&q_sync)
	testing.expect_value(t, q_sync.err, nil)
	testing.expect_value(t, len(q_sync.addrs), 1)
	testing.expect_value(t, nbio.num_waiting(), 0)

	// 2. With cb != nil, IP literal does NOT fire re-entrantly inside start(); delivers on next tick.
	Cb_State :: struct {
		called: int,
		err:    dns.Error,
		naddrs: int,
	}
	st1: Cb_State
	q_cb: dns.Query
	dns.start(&c, &q_cb, "127.0.0.1", .Any, proc(q: ^dns.Query, addrs: []net.Address, err: dns.Error) {
		st := (^Cb_State)(q.user_data)
		st.called += 1
		st.err     = err
		st.naddrs  = len(addrs)
	}, &st1)
	defer dns.destroy(&q_cb)
	testing.expect_value(t, st1.called, 0)
	dns.wait(&q_cb)
	testing.expect_value(t, st1.called, 1)
	testing.expect_value(t, st1.err, nil)
	testing.expect_value(t, st1.naddrs, 1)

	// 3. Canceling a deferred sync callback before next tick cancels cleanly without leaking addrs.
	st2: Cb_State
	q_cancel: dns.Query
	dns.start(&c, &q_cancel, "127.0.0.1", .Any, proc(q: ^dns.Query, addrs: []net.Address, err: dns.Error) {
		st := (^Cb_State)(q.user_data)
		st.called += 1
		st.err     = err
		st.naddrs  = len(addrs)
	}, &st2)
	defer dns.destroy(&q_cancel)
	dns.cancel(&q_cancel)
	testing.expect_value(t, st2.called, 1)
	testing.expect_value(t, st2.err, dns.Error(dns.Lookup_Error.Canceled))
	testing.expect_value(t, st2.naddrs, 0)
}

@(test)
test_nameservers_respect_hosts_and_ignore_hosts_opt :: proc(t: ^testing.T) {
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	srv: _Mock_DNS
	_mock_dns_start(t, &srv, proc(srv: ^_Mock_DNS, req: []byte, src: net.Endpoint, is_tcp: bool, tcp_conn: net.TCP_Socket) {
		xid, qtype, q, ok := _mock_parse_query(req)
		if !ok { return }
		b: [dynamic]byte
		defer delete(b)
		if qtype == .IP4 {
			_mock_build_header(&b, xid, .No_Error, false, 1, 1)
			append(&b, ..q)
			_mock_append_a(&b, 12, 60, net.IP4_Address{203, 0, 113, 123})
		} else {
			_mock_build_header(&b, xid, .No_Error, false, 1, 0)
			append(&b, ..q)
		}
		_mock_send_reply(srv, b[:], src, false, 0)
	})
	defer _mock_dns_stop(&srv)

	ns := [?]net.Endpoint{srv.endpoint}

	// 1. Custom nameservers with ignore_hosts=true bypasses OS hosts file and hits mock server.
	{
		c: dns.Client
		dns.client_init(&c, {timeout = 2 * time.Second, nameservers = ns[:], ignore_hosts = true})
		defer dns.destroy(&c)

		addrs, err := dns.resolve(&c, "localhost", .IP4)
		testing.expect_value(t, err, nil)
		defer delete(addrs)
		testing.expect_value(t, srv.udp_count, 1)
		testing.expect_value(t, len(addrs), 1)
		if len(addrs) == 1 {
			testing.expect_value(t, addrs[0], net.Address(net.IP4_Address{203, 0, 113, 123}))
		}
	}

	// 2. On Unix (where /etc/hosts always defines localhost), default ignore_hosts=false
	//    resolves localhost from /etc/hosts without querying the custom nameserver.
	when ODIN_OS != .Windows {
		count_before := srv.udp_count
		c: dns.Client
		dns.client_init(&c, {timeout = 2 * time.Second, nameservers = ns[:]})
		defer dns.destroy(&c)

		addrs, err := dns.resolve(&c, "localhost", .IP4)
		testing.expect_value(t, err, nil)
		defer delete(addrs)
		testing.expect_value(t, srv.udp_count, count_before)
		testing.expect(t, len(addrs) >= 1 && addrs[0] == net.IP4_Loopback)
	}
}
