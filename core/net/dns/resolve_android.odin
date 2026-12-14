#+vet explicit-allocators
#+build linux:android
package dns

import "base:runtime"

import "core:c"
import "core:nbio"
import "core:net"
import "core:sys/android"
import "core:sys/linux"
import "core:time"

_OS_Config :: struct {}

_os_config_destroy :: proc(_: ^_OS_Config, _: runtime.Allocator) {}

_Resolve_State :: union {
	_Wire_Resolve,
	_Android_Resolve,
}

_Android_Sub :: struct {
	inf:     ^_In_Flight,
	fd:      i32, // >= 0 while an `android_res_nquery` fd is open and owned.
	poll_op: ^nbio.Operation,
}

_Android_Resolve :: struct {
	subs: [2]_Android_Sub, // [0] = IP6 (AAAA), [1] = IP4 (A).
}

_android_init_state :: #force_inline proc(inf: ^_In_Flight) -> ^_Android_Resolve {
	inf.resolve = _Android_Resolve{}
	return &inf.resolve.(_Android_Resolve)
}

_android_state :: #force_inline proc(inf: ^_In_Flight) -> ^_Android_Resolve {
	return &inf.resolve.(_Android_Resolve)
}

_android_sub_type :: #force_inline proc(sub: ^_Android_Sub) -> net.DNS_Record_Type {
	res := _android_state(sub.inf)
	return .IP6 if sub == &res.subs[0] else .IP4
}

_android_sub_close :: proc(sub: ^_Android_Sub) {
	if sub.poll_op != nil {
		nbio.remove(sub.poll_op)
		sub.poll_op = nil
	}
	if sub.fd >= 0 {
		nbio.disassociate_socket(net.TCP_Socket(sub.fd))
		android.android_res_cancel(sub.fd)
		sub.fd = -1
	}
}

_resolve_cancel :: proc(inf: ^_In_Flight) {
	switch _ in inf.resolve {
	case _Wire_Resolve:
		_wire_resolve_cancel(inf)
	case _Android_Resolve:
		_android_resolve_cancel(inf)
	}
}

_resolve_start :: proc(inf: ^_In_Flight) {
	c := inf.client
	timeout := _effective_timeout(c)

	if len(c.opts.nameservers) > 0 {
		_wire_resolve_start(inf, c.opts.nameservers, timeout)
		return
	}

	_android_resolve_start(inf, timeout)
}

_android_resolve_start :: proc(inf: ^_In_Flight, timeout: time.Duration) {
	res := _android_init_state(inf)
	res.subs[0].fd = -1
	res.subs[1].fd = -1

	// Build null-terminated hostname on the stack (validated <= net.NAME_MAX = 255).
	host_buf: [net.NAME_MAX + 1]byte
	copy(host_buf[:], inf.key.hostname)
	host_buf[len(inf.key.hostname)] = 0
	host_cstr := cstring(raw_data(host_buf[:]))

	want_ip6, want_ip4 := _inflight_begin(inf, timeout)
	if want_ip6 {
		_android_sub_start(inf, &res.subs[0], host_cstr, timeout)
	}
	if want_ip4 {
		_android_sub_start(inf, &res.subs[1], host_cstr, timeout)
	}

	inf.pending -= 1
	if inf.pending == 0 {
		_inflight_finish(inf)
	}
}

_android_sub_start :: proc(inf: ^_In_Flight, sub: ^_Android_Sub, host_cstr: cstring, timeout: time.Duration) {
	CLASS_IN :: 1

	sub.inf = inf
	rec_type := _android_sub_type(sub)
	fd := android.android_res_nquery(android.NETWORK_UNSPECIFIED, host_cstr, CLASS_IN, c.int(rec_type), {})
	if fd < 0 {
		err: Lookup_Error = .Timeout if linux.Errno(-fd) == .ETIMEDOUT else .Connection_Error
		_raw_set_sub(&inf.raw, rec_type, err)
		inf.pending -= 1
		return
	}

	sub.fd      = fd
	sub.poll_op = nbio.poll_poly(net.TCP_Socket(fd), .Receive, sub, _on_android_poll, timeout = timeout)
}

_on_android_poll :: proc(op: ^nbio.Operation, sub: ^_Android_Sub) {
	sub.poll_op = nil
	inf := sub.inf
	rec_type := _android_sub_type(sub)
	fd := sub.fd
	sub.fd = -1

	if fd >= 0 {
		// Clear epoll's cached fd state before `android_res_nresult` / `android_res_cancel` closes `fd`.
		nbio.disassociate_socket(net.TCP_Socket(fd))
	}

	if op.canceled || inf.client == nil {
		if fd >= 0 {
			android.android_res_cancel(fd)
		}
		_raw_set_sub(&inf.raw, rec_type, .Canceled)
		_android_sub_done(sub)
		return
	}

	if op.poll.result != .Ready {
		if fd >= 0 {
			android.android_res_cancel(fd)
		}
		_raw_set_sub(&inf.raw, rec_type, .Timeout if op.poll.result == .Timeout else .Connection_Error)
		_android_sub_done(sub)
		return
	}

	// `android_res_nresult` reads the DNS wire response and closes `fd`.
	answer: [4096]u8 = ---
	rcode: c.int
	size := android.android_res_nresult(fd, &rcode, raw_data(answer[:]), len(answer))
	if size < 0 {
		_raw_set_sub(&inf.raw, rec_type, .Timeout if linux.Errno(-size) == .ETIMEDOUT else .Connection_Error)
		_android_sub_done(sub)
		return
	}
	if int(size) > len(answer) {
		_raw_set_sub(&inf.raw, rec_type, .Server_Error)
		_android_sub_done(sub)
		return
	}
	if size == 0 {
		_raw_set_sub(&inf.raw, rec_type, .No_Addresses if net.DNS_Response_Code(rcode) == .Name_Error else .Server_Error)
		_android_sub_done(sub)
		return
	}

	it, ok := net._dns_response_iter_init(answer[:size], allow_zero_questions = true)
	if !ok {
		_raw_set_sub(&inf.raw, rec_type, .Server_Error)
		_android_sub_done(sub)
		return
	}

	#partial switch it.header.response_code {
	case .No_Error:
	case .Name_Error:
		_raw_set_sub(&inf.raw, rec_type, .No_Addresses)
		_android_sub_done(sub)
		return
	case:
		_raw_set_sub(&inf.raw, rec_type, .Server_Error)
		_android_sub_done(sub)
		return
	}

	prev_len := len(inf.addrs)
	min_ttl, parse_ok, aerr := _parse_addr_answer_records(&it, rec_type, &inf.addrs)
	if aerr != nil {
		inf.alloc_err = aerr
		_raw_set_sub(&inf.raw, rec_type, .Connection_Error)
		_android_sub_done(sub)
		return
	}
	if !parse_ok {
		_raw_set_sub(&inf.raw, rec_type, .Server_Error)
		_android_sub_done(sub)
		return
	}

	_raw_set_sub(&inf.raw, rec_type, .None, prev_len, len(inf.addrs), min_ttl)
	_android_sub_done(sub)
}

_android_sub_done :: proc(sub: ^_Android_Sub) {
	inf := sub.inf
	inf.pending -= 1
	if inf.pending == 0 {
		_inflight_finish(inf)
		return
	}
	_inflight_arm_grace_timer(inf, _on_android_grace_timeout)
}

_on_android_grace_timeout :: proc(_: ^nbio.Operation, inf: ^_In_Flight) {
	inf.timer_op = nil
	if inf.client == nil {
		return
	}
	res := _android_state(inf)
	for i in 0 ..< 2 {
		sub := &res.subs[i]
		if sub.poll_op != nil {
			_android_sub_close(sub)
			_raw_set_sub(&inf.raw, _android_sub_type(sub), .Timeout)
			inf.pending -= 1
		}
	}
	if inf.pending == 0 {
		_inflight_finish(inf)
	}
}

_android_resolve_cancel :: proc(inf: ^_In_Flight) {
	res := _android_state(inf)
	// `nbio.poll` holds no caller buffer in the kernel, so `remove` + `android_res_cancel`
	// tears down cleanly right away.
	_android_sub_close(&res.subs[0])
	_android_sub_close(&res.subs[1])
	inf.pending = 0
	_inflight_finish(inf)
}
