#+vet explicit-allocators
#+build windows
package dns

import "base:runtime"

import "core:nbio"
import "core:net"
import "core:strings"
import win "core:sys/windows"
import "core:time"

_OS_Config :: struct {}

_os_config_destroy :: proc(_: ^_OS_Config, _: runtime.Allocator) {}

_Resolve_State :: union {
	^_Wire_Resolve,
	_Win_Resolve,
}

_Win_Sub :: struct {
	inf:     ^_In_Flight,
	request: win.DNS_QUERY_REQUEST, // QueryType stores AAAA vs A.
	result:  win.DNS_QUERY_RESULT,
	cancel:  win.DNS_QUERY_CANCEL,
	pending: bool,
}

_Win_Resolve :: struct {
	host_buf: [net.NAME_MAX + 1]u16,
	subs:     [2]_Win_Sub, // [0] = IP6 (AAAA), [1] = IP4 (A).
}

_win_init_state :: #force_inline proc(inf: ^_In_Flight) -> ^_Win_Resolve {
	inf.resolve = _Win_Resolve{}
	return &inf.resolve.(_Win_Resolve)
}

_win_state :: #force_inline proc(inf: ^_In_Flight) -> ^_Win_Resolve {
	return &inf.resolve.(_Win_Resolve)
}

_resolve_cancel :: proc(inf: ^_In_Flight) {
	switch _ in inf.resolve {
	case ^_Wire_Resolve:
		_wire_resolve_cancel(inf)
	case _Win_Resolve:
		_win_resolve_cancel(inf)
	}
}

_resolve_start :: proc(inf: ^_In_Flight) {
	c := inf.client
	timeout := _effective_timeout(c)

	if len(c.opts.nameservers) > 0 {
		_wire_resolve_start(inf, c.opts.nameservers, timeout)
		return
	}

	_win_resolve_start(inf, timeout, c.opts.ignore_hosts)
}

_win_resolve_start :: proc(inf: ^_In_Flight, timeout: time.Duration, ignore_hosts: bool) {
	res := _win_init_state(inf)

	wname := win.utf8_to_wstring_buf(res.host_buf[:], inf.key.hostname)
	if wname == nil {
		_on_resolve_done(inf, Lookup_Error.Invalid_Hostname)
		return
	}

	options: win.DNS_QUERY_OPTIONS
	if strings.has_suffix(inf.key.hostname, ".local") {
		options += {.MULTICAST_ONLY, .MULTICAST_WAIT}
	}
	if ignore_hosts {
		options += {.NO_HOSTS_FILE}
	}
	opts_u64 := u64(transmute(win.DWORD)options)

	want_ip6, want_ip4 := _inflight_begin(inf, timeout)
	if want_ip6 {
		_win_sub_start(inf, &res.subs[0], .IP6, wname, opts_u64)
	}
	if want_ip4 {
		_win_sub_start(inf, &res.subs[1], .IP4, wname, opts_u64)
	}

	inf.pending -= 1
	if inf.pending == 0 {
		_inflight_finish(inf)
		return
	}

	// DnsQueryEx has no timeout of its own: arm the RFC 8305 Resolution Delay if one family already
	// returned addresses synchronously, otherwise the overall timeout (when enabled).
	_inflight_arm_grace_timer(inf, _on_win_timeout)
	if inf.timer_op == nil && timeout > 0 {
		inf.timer_op = nbio.timeout_poly(timeout, inf, _on_win_timeout)
	}
}

_win_sub_start :: proc(
	inf:      ^_In_Flight,
	sub:      ^_Win_Sub,
	rec_type: net.DNS_Record_Type,
	wname:    win.LPCWSTR,
	options:  u64,
) {
	sub.inf     = inf
	sub.request = win.DNS_QUERY_REQUEST{
		Version                  = win.DNS_QUERY_REQUEST_VERSION1,
		QueryName                = wname,
		QueryType                = u16(rec_type),
		QueryOptions             = options,
		pQueryCompletionCallback = _win_dns_completion,
		pQueryContext            = sub,
	}
	sub.result = win.DNS_QUERY_RESULT{
		Version = win.DNS_QUERY_RESULTS_VERSION1,
	}

	status := win.DnsQueryEx(&sub.request, &sub.result, &sub.cancel)
	if u32(status) == win.DNS_REQUEST_PENDING {
		sub.pending = true
		// Safe to acquire after DnsQueryEx: we are on `inf.key.loop`'s thread, so the loop cannot
		// drain `_on_win_sub_done` (which calls `work_release`) until we return.
		nbio.work_acquire(inf.key.loop)
		return
	}

	// Synchronous completion (Windows DNS Client cache hit or immediate error):
	// zero nbio operations allocated, zero atomics.
	_win_sub_collect(sub, status)
}

// Invoked on a Windows threadpool thread; posts completion back to the owning `nbio` event loop.
_win_dns_completion :: proc "system" (ctx: win.PVOID, _: ^win.DNS_QUERY_RESULT) {
	context = runtime.default_context()
	sub := (^_Win_Sub)(ctx)
	nbio.next_tick_poly(sub, _on_win_sub_done, l = sub.inf.key.loop)
}

_on_win_sub_done :: proc(_: ^nbio.Operation, sub: ^_Win_Sub) {
	sub.pending = false
	nbio.work_release()
	_win_sub_collect(sub, sub.result.QueryStatus)

	inf := sub.inf
	if inf.pending == 0 {
		_inflight_finish(inf)
		return
	}
	_inflight_arm_grace_timer(inf, _on_win_timeout)
}

_on_win_timeout :: proc(_: ^nbio.Operation, inf: ^_In_Flight) {
	inf.timer_op = nil
	if inf.client == nil {
		return
	}
	_win_resolve_cancel(inf)
}

_win_resolve_cancel :: proc(inf: ^_In_Flight) {
	res := _win_state(inf)
	for i in 0 ..< 2 {
		if res.subs[i].pending {
			_ = win.DnsCancelQuery(&res.subs[i].cancel)
		}
	}
}

_win_sub_collect :: proc(sub: ^_Win_Sub, status: win.DNS_STATUS) {
	inf := sub.inf
	rec_type := net.DNS_Record_Type(sub.request.QueryType)
	defer {
		if sub.result.pQueryRecords != nil {
			win.DnsRecordListFree(sub.result.pQueryRecords, win.DNS_FREE_RECORD_LIST)
			sub.result.pQueryRecords = nil
		}
		inf.pending -= 1
	}

	if inf.client == nil {
		_raw_set_err(&inf.raw, rec_type, Lookup_Error.Canceled)
		return
	}

	DNSREC_SECTION_MASK :: 0x0000_0003
	DNSREC_ANSWER       :: 0x0000_0001

	switch u32(status) {
	case 0:
		prev_len := len(inf.raw.addrs)
		limit := _max_addrs_for_pref(inf.key.pref)
		added := 0
		min_ttl_s := max(u32)
		for r := sub.result.pQueryRecords; r != nil; r = r.pNext {
			// Ignore Authority and Additional (e.g. nameserver glue) sections.
			if (r.Flags & DNSREC_SECTION_MASK) != DNSREC_ANSWER {
				continue
			}
			if r.wType == u16(net.DNS_Record_Type.CNAME) {
				min_ttl_s = min(min_ttl_s, _dns_ttl_seconds(u32(r.dwTtl)))
				continue
			}
			if r.wType != sub.request.QueryType {
				continue
			}
			if added >= limit {
				_debugf("[dns] truncated %q type=%v at %d (MAX_ADDRS=%d)", inf.key.hostname, rec_type, limit, MAX_ADDRS)
				break
			}
			addr: net.Address
			#partial switch rec_type {
			case .IP4:
				addr = net.IP4_Address(transmute([4]u8)r.Data.A)
			case .IP6:
				addr = net.IP6_Address(transmute([8]u16be)r.Data.AAAA)
			}
			append(&inf.raw.addrs, addr)
			added += 1
			min_ttl_s = min(min_ttl_s, _dns_ttl_seconds(u32(r.dwTtl)))
		}
		_raw_set_err(&inf.raw, rec_type, nil)
		_raw_merge_ttl(&inf.raw, prev_len, len(inf.raw.addrs), time.Duration(min_ttl_s) * time.Second if added > 0 else 0)

	case win.DNS_INFO_NO_RECORDS:
		_raw_set_err(&inf.raw, rec_type, nil)

	case u32(win.System_Error.DNS_ERROR_RCODE_NAME_ERROR):
		_raw_set_err(&inf.raw, rec_type, Lookup_Error.No_Addresses)

	case win.ERROR_INVALID_NAME, u32(win.System_Error.DNS_ERROR_INVALID_NAME_CHAR):
		_raw_set_err(&inf.raw, rec_type, Lookup_Error.Invalid_Hostname)

	case win.ERROR_TIMEOUT, u32(win.System_Error.DNS_ERROR_RECORD_TIMED_OUT), u32(win.System_Error.CANCELLED):
		// User cancellation already returned above (`inf.client == nil`), so `CANCELLED` here
		// came from `_on_win_timeout`.
		_raw_set_err(&inf.raw, rec_type, Lookup_Error.Timeout)

	case u32(win.System_Error.DNS_ERROR_RCODE_SERVER_FAILURE),
	     u32(win.System_Error.DNS_ERROR_RCODE_FORMAT_ERROR),
	     u32(win.System_Error.DNS_ERROR_RCODE_NOT_IMPLEMENTED),
	     u32(win.System_Error.DNS_ERROR_RCODE_REFUSED),
	     u32(win.System_Error.DNS_ERROR_BAD_PACKET):
		_raw_set_err(&inf.raw, rec_type, Lookup_Error.Server_Error)

	case:
		_raw_set_err(&inf.raw, rec_type, Lookup_Error.Connection_Error)
	}
}
