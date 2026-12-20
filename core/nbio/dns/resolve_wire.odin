#+vet explicit-allocators
#+build !js
package dns

import "base:runtime"

import "core:math/rand"
import "core:mem"
import "core:nbio"
import "core:net"
import "core:slice"
import "core:time"

_UDP_RX_BUF_LEN :: 1500
_TX_BUF_LEN     :: 2 + net.DNS_PACKET_MIN_LEN

_Wire_Next :: enum u8 {
	None,
	Failover,
	Start_TCP,
	Done,
}

_Wire_Sub :: struct {
	inf:         ^_In_Flight,
	ns_idx:      u16,
	last_err:    Lookup_Error,
	next:        _Wire_Next,
	retried:     bool,
	ns_deadline: time.Time,
	sock:        net.Any_Socket,
	send_op:     ^nbio.Operation, // Active UDP send (concurrent with recv_op) or TCP dial/send.
	recv_op:     ^nbio.Operation, // Active UDP recv or TCP recv.
	tcp_rx_buf:  []byte,          // Allocated only when a TCP response exceeds len(rx_buf).
	tx_buf:      [_TX_BUF_LEN]byte, // [0:2] = u16be len, [2:4] = u16be xid, [2:2+len] = UDP packet.
	rx_buf:      [_UDP_RX_BUF_LEN]byte,
}

_Wire_Resolve :: struct {
	nameservers: []net.Endpoint,
	subs:        [2]_Wire_Sub, // [0] = IP6 (AAAA), [1] = IP4 (A).
}

_wire_init_state :: #force_inline proc(inf: ^_In_Flight) -> (res: ^_Wire_Resolve, err: runtime.Allocator_Error) {
	when _Resolve_State == _Wire_Resolve {
		// `inf` was already zero-initialized by `new(_In_Flight)`.
		return &inf.resolve, nil
	} else {
		res = new(_Wire_Resolve, inf.allocator) or_return
		inf.resolve = res
		return res, nil
	}
}

_wire_state :: #force_inline proc(inf: ^_In_Flight) -> ^_Wire_Resolve {
	when _Resolve_State == _Wire_Resolve {
		return &inf.resolve
	} else {
		return inf.resolve.(^_Wire_Resolve)
	}
}

_wire_sub_type :: #force_inline proc(sub: ^_Wire_Sub) -> net.DNS_Record_Type {
	res := _wire_state(sub.inf)
	return .IP6 if sub == &res.subs[0] else .IP4
}

_wire_sub_tx_len :: #force_inline proc(sub: ^_Wire_Sub) -> int {
	return int(transmute(u16be)[2]byte{sub.tx_buf[0], sub.tx_buf[1]})
}

_wire_sub_xid :: #force_inline proc(sub: ^_Wire_Sub) -> u16be {
	return transmute(u16be)[2]byte{sub.tx_buf[2], sub.tx_buf[3]}
}

_wire_sub_matches_header :: proc(sub: ^_Wire_Sub, pkt: []byte, allow_zero_qd := false) -> bool {
	if len(pkt) < 12 {
		return false
	}
	xid := transmute(u16be)[2]byte{pkt[0], pkt[1]}
	bits := transmute(u16be)[2]byte{pkt[2], pkt[3]}
	hdr := net.unpack_dns_header(xid, bits)
	if !hdr.is_response || hdr.id != _wire_sub_xid(sub) {
		return false
	}

	qdcount := transmute(u16be)[2]byte{pkt[4], pkt[5]}
	if qdcount == 0 {
		return allow_zero_qd
	}
	if qdcount != 1 {
		return false
	}

	// RFC 5452 §9.1: verify echoed Question section (case-insensitive QNAME + exact QTYPE/QCLASS).
	tx_len := _wire_sub_tx_len(sub)
	if tx_len < 16 {
		return false
	}
	expected_q := sub.tx_buf[14:2+tx_len]
	if len(pkt) < 12 + len(expected_q) {
		return false
	}
	resp_q := pkt[12:12+len(expected_q)]
	qname_len := len(expected_q) - 4

	off := 0
	for off < qname_len {
		lbl := int(expected_q[off])
		if resp_q[off] != expected_q[off] {
			return false
		}
		off += 1
		if lbl == 0 {
			break
		}
		if off + lbl > qname_len {
			return false
		}
		for i in 0 ..< lbl {
			a := expected_q[off+i]
			b := resp_q[off+i]
			if a != b {
				if a >= 'A' && a <= 'Z' { a += 'a' - 'A' }
				if b >= 'A' && b <= 'Z' { b += 'a' - 'A' }
				if a != b {
					return false
				}
			}
		}
		off += lbl
	}
	if off != qname_len {
		return false
	}
	return slice.equal(expected_q[qname_len:], resp_q[qname_len:])
}

_wire_resolve_start :: proc(
	inf:             ^_In_Flight,
	nameservers:     []net.Endpoint,
	timeout:         time.Duration,
	take_ownership := false,
) {
	alloc := inf.allocator
	if len(nameservers) == 0 {
		if take_ownership {
			delete(nameservers, alloc)
		}
		_on_resolve_done(inf, Lookup_Error.Invalid_Config)
		return
	}

	res, rerr := _wire_init_state(inf)
	if rerr != nil {
		if take_ownership {
			delete(nameservers, alloc)
		}
		_on_resolve_done(inf, rerr)
		return
	}

	ns_copy := nameservers
	if !take_ownership {
		nerr: runtime.Allocator_Error
		ns_copy, nerr = slice.clone(nameservers, alloc)
		if nerr != nil {
			when _Resolve_State != _Wire_Resolve {
				free(res, alloc)
				inf.resolve = nil
			}
			_on_resolve_done(inf, nerr)
			return
		}
	}

	res.nameservers = ns_copy
	want_ip6, want_ip4 := _inflight_begin(inf, timeout)

	if want_ip6 {
		res.subs[0].inf = inf
		_wire_sub_start_ns(&res.subs[0])
	}
	if want_ip4 {
		res.subs[1].inf = inf
		_wire_sub_start_ns(&res.subs[1])
	}

	inf.pending -= 1
	if inf.pending == 0 {
		_wire_finish(inf)
	}
}

_wire_resolve_cancel :: proc(inf: ^_In_Flight) {
	res := _wire_state(inf)
	_wire_sub_cancel(&res.subs[0])
	_wire_sub_cancel(&res.subs[1])
}

_wire_sub_cancel :: proc(sub: ^_Wire_Sub) {
	if sub.send_op == nil && sub.recv_op == nil {
		return
	}
	sub.next = .Done
	if sub.send_op != nil {
		nbio.cancel(sub.send_op)
	}
	if sub.recv_op != nil {
		nbio.cancel(sub.recv_op)
	}
}

_wire_sub_cleanup :: proc(sub: ^_Wire_Sub) {
	switch s in sub.sock {
	case net.TCP_Socket: nbio.close(s)
	case net.UDP_Socket: nbio.close(s)
	}
	sub.sock = nil
	if sub.tcp_rx_buf != nil {
		delete(sub.tcp_rx_buf, sub.inf.allocator)
		sub.tcp_rx_buf = nil
	}
}

// Coordinates concurrent UDP `send_op` + `recv_op` lifetimes so sockets and buffers are never
// closed or reused until both operations have left the kernel.
_wire_sub_transition :: proc(sub: ^_Wire_Sub, action: _Wire_Next) {
	if sub.next == .None || action == .Done {
		sub.next = action
	}
	if sub.send_op != nil {
		nbio.cancel(sub.send_op)
		return
	}
	if sub.recv_op != nil {
		nbio.cancel(sub.recv_op)
		return
	}

	next := sub.next
	sub.next = .None
	switch next {
	case .None:
	case .Failover:
		sub.ns_idx += 1
		_wire_sub_start_ns(sub)
	case .Start_TCP:
		_wire_sub_start_tcp(sub)
	case .Done:
		_wire_sub_finish(sub)
	}
}

_wire_sub_check_stopped :: proc(sub: ^_Wire_Sub, op: ^nbio.Operation) -> bool {
	if op.canceled || sub.inf.client == nil {
		if sub.inf.client == nil {
			_raw_set_err(&sub.inf.raw, _wire_sub_type(sub), Lookup_Error.Canceled)
		}
		_wire_sub_transition(sub, sub.next if sub.next != .None else .Done)
		return true
	}
	if sub.next != .None {
		_wire_sub_transition(sub, sub.next)
		return true
	}
	return false
}

_wire_sub_failover :: proc(sub: ^_Wire_Sub, err: Lookup_Error) {
	sub.last_err = err
	_wire_sub_transition(sub, .Failover)
}

_wire_sub_rem_or_failover :: proc(sub: ^_Wire_Sub) -> (rem: time.Duration, ok: bool) {
	rem = time.diff(nbio.now(), sub.ns_deadline)
	if rem <= 0 {
		_wire_sub_failover(sub, .Timeout)
		return 0, false
	}
	return rem, true
}

_wire_sub_finish :: proc(sub: ^_Wire_Sub) {
	_wire_sub_cleanup(sub)
	inf := sub.inf
	inf.pending -= 1
	if inf.pending == 0 {
		_wire_finish(inf)
		return
	}
	_inflight_arm_grace_timer(inf, _on_wire_grace_timeout)
}

_on_wire_grace_timeout :: proc(_: ^nbio.Operation, inf: ^_In_Flight) {
	inf.timer_op = nil
	if inf.client == nil {
		return
	}
	res := _wire_state(inf)
	for i in 0 ..< 2 {
		sub := &res.subs[i]
		if sub.send_op != nil || sub.recv_op != nil {
			_raw_set_err(&inf.raw, _wire_sub_type(sub), Lookup_Error.Timeout)
			_wire_sub_cancel(sub)
		}
	}
}

_wire_sub_start_ns :: proc(sub: ^_Wire_Sub) {
	inf := sub.inf
	res := _wire_state(inf)
	rec_type := _wire_sub_type(sub)

	for {
		_wire_sub_cleanup(sub)

		if inf.client == nil {
			_raw_set_err(&inf.raw, rec_type, Lookup_Error.Canceled)
			_wire_sub_finish(sub)
			return
		}

		now := nbio.now()
		has_deadline := inf.deadline != {}
		remaining := time.diff(now, inf.deadline) if has_deadline else DEFAULT_TIMEOUT
		if has_deadline && remaining <= 0 {
			_raw_set_err(&inf.raw, rec_type, Lookup_Error.Timeout)
			_wire_sub_finish(sub)
			return
		}

		if int(sub.ns_idx) >= len(res.nameservers) {
			// On UDP timeout (possible single-packet loss), allow one retry round while time remains.
			if !sub.retried && sub.last_err == .Timeout && remaining > 0 {
				sub.retried = true
				sub.ns_idx  = 0
			} else {
				err := sub.last_err if sub.last_err != .None else Lookup_Error.Connection_Error
				_raw_set_err(&inf.raw, rec_type, err)
				_wire_sub_finish(sub)
				return
			}
		}

		left := len(res.nameservers) - int(sub.ns_idx)
		ns_budget: time.Duration
		if !has_deadline {
			ns_budget = DEFAULT_TIMEOUT / 2 if (!sub.retried && len(res.nameservers) == 1) else DEFAULT_TIMEOUT
		} else if !sub.retried && len(res.nameservers) == 1 && remaining > time.Second {
			// Leave room for one UDP retransmission if the first datagram is dropped.
			ns_budget = min(remaining / 2, 1500 * time.Millisecond)
		} else {
			ns_budget = max(remaining / time.Duration(left), time.Millisecond)
		}
		sub.ns_deadline = time.time_add(now, ns_budget)

		ns := res.nameservers[sub.ns_idx]
		xid := u16be(rand.uint32())
		if xid == 0 { xid = 1 }

		pkt, perr := net.make_dns_packet(sub.tx_buf[2:], xid, inf.key.hostname, rec_type)
		if perr != nil {
			_raw_set_err(&inf.raw, rec_type, Lookup_Error.Invalid_Hostname)
			_wire_sub_finish(sub)
			return
		}
		len_be := u16be(len(pkt))
		mem.copy(&sub.tx_buf[0], &len_be, 2)

		fam := net.family_from_endpoint(ns)
		udp_sock, serr := nbio.create_udp_socket(fam)
		if serr != nil {
			sub.last_err = .Connection_Error
			sub.ns_idx += 1
			continue
		}

		bind_ep := net.Endpoint{
			address = net.IP6_Any if fam == .IP6 else net.IP4_Any,
			port    = 0,
		}
		if berr := nbio.bind(udp_sock, bind_ep); berr != nil {
			nbio.close(udp_sock)
			sub.last_err = .Connection_Error
			sub.ns_idx += 1
			continue
		}

		sub.sock = udp_sock
		// Arm UDP recv and send concurrently on the bound socket to avoid an extra tick between
		// send completion and posting recv (and to batch both in one submission on io_uring).
		sub.recv_op = nbio.recv_poly(
			udp_sock,
			{sub.rx_buf[:]},
			sub,
			_on_udp_recv,
			timeout = ns_budget,
		)
		sub.send_op = nbio.send_poly(
			udp_sock,
			{sub.tx_buf[2 : 2 + len(pkt)]},
			sub,
			_on_udp_send,
			endpoint = ns,
			timeout  = ns_budget,
		)
		return
	}
}

_on_udp_send :: proc(op: ^nbio.Operation, sub: ^_Wire_Sub) {
	sub.send_op = nil
	if _wire_sub_check_stopped(sub, op) {
		return
	}
	if op.send.err != nil {
		_wire_sub_failover(sub, .Timeout if op.send.err == net.UDP_Send_Error.Timeout else .Connection_Error)
	}
}

_on_udp_recv :: proc(op: ^nbio.Operation, sub: ^_Wire_Sub) {
	sub.recv_op = nil
	if _wire_sub_check_stopped(sub, op) {
		return
	}
	if op.recv.err != nil {
		_wire_sub_failover(sub, .Timeout if op.recv.err == net.UDP_Recv_Error.Timeout else .Connection_Error)
		return
	}

	res := _wire_state(sub.inf)
	ns := res.nameservers[sub.ns_idx]
	is_mdns := net.is_multicast(ns.address)
	src := op.recv.source
	pkt := sub.rx_buf[:op.recv.received]

	src_ok := (src == ns) || (is_mdns && src.port == ns.port)
	if !src_ok || !_wire_sub_matches_header(sub, pkt, allow_zero_qd = is_mdns) {
		// Ignore stray or spoofed UDP datagrams and keep waiting until ns_deadline.
		rem, ok := _wire_sub_rem_or_failover(sub)
		if !ok { return }
		sub.recv_op = nbio.recv_poly(
			sub.sock.(net.UDP_Socket),
			{sub.rx_buf[:]},
			sub,
			_on_udp_recv,
			timeout = rem,
		)
		return
	}

	_wire_sub_handle_response(sub, pkt, allow_tcp_fallback = !is_mdns, allow_zero_qd = is_mdns)
}

_wire_sub_start_tcp :: proc(sub: ^_Wire_Sub) {
	inf := sub.inf
	res := _wire_state(inf)
	_wire_sub_cleanup(sub)

	if inf.client == nil {
		_raw_set_err(&inf.raw, _wire_sub_type(sub), Lookup_Error.Canceled)
		_wire_sub_finish(sub)
		return
	}

	now := nbio.now()
	has_deadline := inf.deadline != {}
	overall_rem := time.diff(now, inf.deadline) if has_deadline else DEFAULT_TIMEOUT
	if has_deadline && overall_rem <= 0 {
		_raw_set_err(&inf.raw, _wire_sub_type(sub), Lookup_Error.Timeout)
		_wire_sub_finish(sub)
		return
	}

	ns_rem := time.diff(now, sub.ns_deadline)
	tcp_budget := max(ns_rem, min(overall_rem, 500 * time.Millisecond))
	sub.ns_deadline = time.time_add(now, tcp_budget)

	sub.send_op = nbio.dial_poly(res.nameservers[sub.ns_idx], sub, _on_tcp_dial, timeout = tcp_budget)
}

_on_tcp_dial :: proc(op: ^nbio.Operation, sub: ^_Wire_Sub) {
	sub.send_op = nil
	if _wire_sub_check_stopped(sub, op) {
		return
	}
	if op.dial.err != nil {
		_wire_sub_failover(sub, .Timeout if op.dial.err == nbio.Dial_Error.Timeout else .Connection_Error)
		return
	}

	sub.sock = op.dial.socket
	rem, ok := _wire_sub_rem_or_failover(sub)
	if !ok { return }
	sub.send_op = nbio.send_poly(
		op.dial.socket,
		{sub.tx_buf[:2 + _wire_sub_tx_len(sub)]},
		sub,
		_on_tcp_send,
		all     = true,
		timeout = rem,
	)
}

_on_tcp_send :: proc(op: ^nbio.Operation, sub: ^_Wire_Sub) {
	sub.send_op = nil
	if _wire_sub_check_stopped(sub, op) {
		return
	}
	if op.send.err != nil || op.send.sent != 2 + _wire_sub_tx_len(sub) {
		_wire_sub_failover(sub, .Timeout if op.send.err == net.TCP_Send_Error.Timeout else .Connection_Error)
		return
	}

	rem, ok := _wire_sub_rem_or_failover(sub)
	if !ok { return }
	// Reuse rx_buf[:2] for the 2-byte big-endian TCP DNS length prefix.
	sub.recv_op = nbio.recv_poly(
		sub.sock.(net.TCP_Socket),
		{sub.rx_buf[:2]},
		sub,
		_on_tcp_len,
		all     = true,
		timeout = rem,
	)
}

_on_tcp_len :: proc(op: ^nbio.Operation, sub: ^_Wire_Sub) {
	sub.recv_op = nil
	if _wire_sub_check_stopped(sub, op) {
		return
	}
	if op.recv.err != nil || op.recv.received != 2 {
		_wire_sub_failover(sub, .Timeout if op.recv.err == net.TCP_Recv_Error.Timeout else .Connection_Error)
		return
	}

	msg_len := int(transmute(u16be)[2]byte{sub.rx_buf[0], sub.rx_buf[1]})
	if msg_len < 12 {
		_wire_sub_failover(sub, .Server_Error)
		return
	}

	rem, ok := _wire_sub_rem_or_failover(sub)
	if !ok { return }

	// Avoid heap allocation when the TCP response fits in the inline rx_buf.
	dst_buf: []byte
	if msg_len <= len(sub.rx_buf) {
		dst_buf = sub.rx_buf[:msg_len]
	} else {
		inf := sub.inf
		buf, aerr := make([]byte, msg_len, inf.allocator)
		if aerr != nil {
			_raw_set_err(&inf.raw, _wire_sub_type(sub), aerr)
			_wire_sub_finish(sub)
			return
		}
		sub.tcp_rx_buf = buf
		dst_buf = buf
	}

	sub.recv_op = nbio.recv_poly(
		sub.sock.(net.TCP_Socket),
		{dst_buf},
		sub,
		_on_tcp_body,
		all     = true,
		timeout = rem,
	)
}

_on_tcp_body :: proc(op: ^nbio.Operation, sub: ^_Wire_Sub) {
	sub.recv_op = nil
	if _wire_sub_check_stopped(sub, op) {
		return
	}

	pkt := op.recv.bufs[0]
	if op.recv.err != nil || op.recv.received != len(pkt) {
		_wire_sub_failover(sub, .Timeout if op.recv.err == net.TCP_Recv_Error.Timeout else .Connection_Error)
		return
	}
	if !_wire_sub_matches_header(sub, pkt) {
		_wire_sub_failover(sub, .Server_Error)
		return
	}

	_wire_sub_handle_response(sub, pkt, allow_tcp_fallback = false, allow_zero_qd = false)
}

_wire_sub_handle_response :: proc(
	sub:                ^_Wire_Sub,
	pkt:                []byte,
	allow_tcp_fallback: bool,
	allow_zero_qd:      bool,
) {
	inf := sub.inf
	rec_type := _wire_sub_type(sub)

	prev_len := len(inf.raw.addrs)
	ttl, err, truncated := _parse_response(pkt, inf.key.hostname, rec_type, allow_zero_qd, &inf.raw.addrs, _max_addrs_for_pref(inf.key.pref))
	switch {
	case truncated && allow_tcp_fallback:
		_wire_sub_transition(sub, .Start_TCP)
		return
	case err == .Server_Error:
		_wire_sub_failover(sub, .Server_Error)
		return
	case:
		// Success, or authoritative NXDOMAIN: stop failing over so negative caching can record No_Addresses.
		_raw_set_err(&inf.raw, rec_type, nil if err == .None else err)
		_raw_merge_ttl(&inf.raw, prev_len, len(inf.raw.addrs), ttl)
	}
	_wire_sub_transition(sub, .Done)
}

// RFC 2181 §8: TTL values with the high bit set MUST be treated as 0.
_dns_ttl_seconds :: #force_inline proc(raw_ttl: u32) -> u32 {
	return 0 if (raw_ttl & 0x8000_0000) != 0 else raw_ttl
}

/*
Parses a DNS response and appends up to `limit` IN-class `rec_type` (A/AAAA) Answer records to `out`.
Shared by the wire resolver and Android `android_res_nresult`.

`err` is `.None` on success, `.No_Addresses` for NXDOMAIN, and `.Server_Error` for a malformed,
truncated (also sets `truncated`), or otherwise failed response. `ttl` is the minimum TTL of the
appended records (including any CNAME chain records in the Answer section), or 0 if none were appended.
Nothing is appended unless `err == .None`.
*/
_parse_response :: proc(
	pkt:           []byte,
	hostname:      string,
	rec_type:      net.DNS_Record_Type,
	allow_zero_qd: bool,
	out:           ^Addresses,
	limit:         int,
) -> (ttl: time.Duration, err: Lookup_Error, truncated: bool) {
	it, ok := net._dns_response_iter_init(pkt, allow_zero_questions = allow_zero_qd)
	if !ok {
		return 0, .Server_Error, false
	}
	if it.header.is_truncated {
		return 0, .Server_Error, true
	}
	#partial switch it.header.response_code {
	case .No_Error:
	case .Name_Error:
		return 0, .No_Addresses, false
	case:
		return 0, .Server_Error, false
	}

	prev_len := len(out^)
	defer if err != .None {
		resize(out, prev_len)
	}

	added := 0
	truncated_addrs := false
	min_ttl_s := max(u32)
	for {
		rec, more, rok := net._dns_response_iter_next(&it)
		if !rok {
			return 0, .Server_Error, false
		}
		if !more {
			break
		}

		// Class IN (1), masking off the mDNS cache-flush top bit (0x8000).
		if (u16(rec.header.class) & 0x7FFF) != 1 {
			continue
		}
		if rec.header.type == u16be(net.DNS_Record_Type.CNAME) {
			min_ttl_s = min(min_ttl_s, _dns_ttl_seconds(u32(rec.header.ttl)))
			continue
		}
		if rec.header.type != u16be(rec_type) {
			continue
		}

		addr: net.Address
		#partial switch rec_type {
		case .IP4:
			if len(rec.data) != 4 {
				return 0, .Server_Error, false
			}
			addr = net.IP4_Address{rec.data[0], rec.data[1], rec.data[2], rec.data[3]}
		case .IP6:
			if len(rec.data) != 16 {
				return 0, .Server_Error, false
			}
			a6: net.IP6_Address
			mem.copy(&a6, raw_data(rec.data), 16)
			addr = a6
		}
		if added < limit {
			append(out, addr)
			added += 1
			min_ttl_s = min(min_ttl_s, _dns_ttl_seconds(u32(rec.header.ttl)))
		} else {
			truncated_addrs = true
		}
	}
	if truncated_addrs {
		_debugf("[dns] truncated %q type=%v at %d (MAX_ADDRS=%d)", hostname, rec_type, limit, MAX_ADDRS)
	}
	return time.Duration(min_ttl_s) * time.Second if added > 0 else 0, .None, false
}

_wire_finish :: proc(inf: ^_In_Flight) {
	res := _wire_state(inf)
	_wire_sub_cleanup(&res.subs[0])
	_wire_sub_cleanup(&res.subs[1])
	delete(res.nameservers, inf.allocator)
	res.nameservers = nil
	when _Resolve_State != _Wire_Resolve {
		free(res, inf.allocator)
		inf.resolve = nil
	}
	_inflight_finish(inf)
}
