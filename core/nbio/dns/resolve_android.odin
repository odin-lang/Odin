#+vet explicit-allocators
#+build linux:android
package dns

import "base:runtime"

import "core:c"
import "core:nbio"
import "core:net"
import "core:strings"
import "core:sys/android"
import "core:sys/linux"
import "core:time"

_OS_Config :: struct {}

_os_config_destroy :: proc(_: ^_OS_Config, _: runtime.Allocator) {}

_Resolve_State :: union {
	^_Wire_Resolve,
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
	case ^_Wire_Resolve:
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

	// `android_res_nquery` queries unicast DNS servers via netd, so route `.local` over mDNS.
	if strings.has_suffix(inf.key.hostname, ".local") {
		if inf.key.pref == .IP6 {
			mdns_ns := [?]net.Endpoint{net.IP6_mDNS_Broadcast, net.IP4_mDNS_Broadcast}
			_wire_resolve_start(inf, mdns_ns[:], timeout)
		} else {
			mdns_ns := [?]net.Endpoint{net.IP4_mDNS_Broadcast, net.IP6_mDNS_Broadcast}
			_wire_resolve_start(inf, mdns_ns[:], timeout)
		}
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
		_raw_set_err(&inf.raw, rec_type, err)
		inf.pending -= 1
		return
	}

	sub.fd      = fd
	sub.poll_op = nbio.poll_poly(net.TCP_Socket(fd), {.Receive}, sub, _on_android_poll, timeout = timeout if timeout > 0 else nbio.NO_TIMEOUT)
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

	err := _android_read_result(op, inf, rec_type, fd)
	_raw_set_err(&inf.raw, rec_type, nil if err == .None else err)
	_android_sub_done(sub)
}

// Consumes `fd` (via `android_res_nresult` or `android_res_cancel`) and appends any answers to `inf.addrs`.
_android_read_result :: proc(op: ^nbio.Operation, inf: ^_In_Flight, rec_type: net.DNS_Record_Type, fd: i32) -> Lookup_Error {
	if op.canceled || inf.client == nil || op.poll.result != .Ready {
		if fd >= 0 {
			android.android_res_cancel(fd)
		}
		switch {
		case op.canceled || inf.client == nil: return .Canceled
		case op.poll.result == .Timeout:       return .Timeout
		case:                                  return .Connection_Error
		}
	}

	// `android_res_nresult` reads the DNS wire response (up to 64 KiB for TCP) and closes `fd`.
	fallback_buf: [4096]u8 = ---
	heap_buf, aerr := make([]u8, 65536, inf.allocator)
	defer if aerr == nil { delete(heap_buf, inf.allocator) }
	answer := heap_buf if aerr == nil else fallback_buf[:]

	rcode: c.int
	size := android.android_res_nresult(fd, &rcode, raw_data(answer), len(answer))
	switch {
	case size < 0:               return .Timeout if linux.Errno(-size) == .ETIMEDOUT else .Connection_Error
	case int(size) > len(answer): return .Server_Error
	case size == 0:              return .No_Addresses if net.DNS_Response_Code(rcode) == .Name_Error else .Server_Error
	}

	// netd performs TCP fallback itself, so a truncated response is treated as a server error.
	prev_len := len(inf.raw.addrs)
	ttl, err, _ := _parse_response(answer[:size], inf.key.hostname, rec_type, true, &inf.raw.addrs, _max_addrs_for_pref(inf.key.pref))
	_raw_merge_ttl(&inf.raw, prev_len, len(inf.raw.addrs), ttl)
	return err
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
			_raw_set_err(&inf.raw, _android_sub_type(sub), Lookup_Error.Timeout)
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
