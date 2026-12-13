#+vet explicit-allocators
#+build !js
package dns

import "base:runtime"

import "core:nbio"
import "core:net"
import "core:strings"
import "core:time"

_Raw_Result :: struct {
	ip6:  []net.IP6_Address,
	ip4:  []net.IP4_Address,
	ttl6: time.Duration,
	ttl4: time.Duration,
	err6: Lookup_Error,
	err4: Lookup_Error,
}

_effective_timeout :: #force_inline proc(c: ^Client) -> time.Duration {
	return c.opts.timeout if c.opts.timeout > 0 else DEFAULT_TIMEOUT
}

_try_resolve_ip_literal :: proc(
	hostname:  string,
	pref:      Address_Preference,
	allocator: runtime.Allocator,
) -> (addrs: []net.Address, err: Error, is_literal: bool) {
	bracketed := len(hostname) >= 2 && hostname[0] == '[' && hostname[len(hostname)-1] == ']'
	if !bracketed && (strings.has_prefix(hostname, "[") || strings.has_suffix(hostname, "]")) {
		return nil, Lookup_Error.Invalid_Hostname, true
	}
	lit_str := hostname[1:len(hostname)-1] if bracketed else hostname
	if strings.has_suffix(lit_str, ".") {
		return nil, nil, false
	}
	addr := net.parse_address(lit_str)
	if addr == nil {
		return nil, nil, false
	}

	// Brackets are only valid around IPv6 literals (RFC 3986), not IPv4 like "[127.0.0.1]".
	// Also reject IPv4-with-port (e.g. "127.0.0.1:80") since `net.parse_address` accepts ports.
	if _, is_ip4 := addr.(net.IP4_Address); is_ip4 && (bracketed || strings.index_byte(lit_str, ':') >= 0) {
		return nil, Lookup_Error.Invalid_Hostname, true
	}

	switch _ in addr {
	case net.IP4_Address:
		if pref == .IP6 {
			return nil, Lookup_Error.No_Addresses, true
		}
	case net.IP6_Address:
		if pref == .IP4 {
			return nil, Lookup_Error.No_Addresses, true
		}
	}

	list, aerr := make([]net.Address, 1, allocator)
	if aerr != nil {
		return nil, aerr, true
	}
	list[0] = addr
	return list, nil, true
}

_builtin_resolve :: proc(
	c:         ^Client,
	hostname:  string,
	pref:      Address_Preference,
	allocator: runtime.Allocator,
) -> (raw: _Raw_Result, err: Error) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)

	ip6_list: [dynamic]net.IP6_Address
	ip4_list: [dynamic]net.IP4_Address
	ip6_list.allocator = allocator
	ip4_list.allocator = allocator
	defer if err != nil {
		delete(ip6_list)
		delete(ip4_list)
	}

	query_one :: proc(
		c: ^Client,
		hostname: string,
		rec_type: net.DNS_Record_Type,
		timeout: time.Duration,
		alloc: runtime.Allocator,
	) -> ([]net.DNS_Record, Lookup_Error) {
		// TODO: use timeout when we switch to nbio.

		recs, qerr := net.get_dns_records_from_os(hostname, rec_type, alloc)
		if qerr != nil {
			return recs, _map_net_dns_error(qerr)
		}
		return recs, .None
	}

	timeout := _effective_timeout(c)
	overall_deadline := time.time_add(nbio.now(), timeout)

	if pref == .Any || pref == .IP6 {
		q_timeout := timeout
		if pref == .Any {
			q_timeout = max(timeout / 2, time.Millisecond)
		}
		recs, qerr := query_one(c, hostname, .IP6, q_timeout, allocator)
		raw.err6 = qerr
		defer net.destroy_dns_records(recs, allocator)
		min_ttl6: u32 = max(u32)
		has_ttl6 := false
		for r in recs {
			if r6, ok := r.(net.DNS_Record_IP6); ok {
				if _, aerr := append(&ip6_list, r6.address); aerr != nil {
					return {}, aerr
				}
				if !has_ttl6 || r6.ttl_seconds < min_ttl6 {
					min_ttl6 = r6.ttl_seconds
					has_ttl6 = true
				}
			}
		}
		if has_ttl6 {
			raw.ttl6 = time.Duration(min_ttl6) * time.Second
		}
	}

	if pref == .Any || pref == .IP4 {
		q_timeout := timeout
		if pref == .Any {
			q_timeout = max(time.diff(nbio.now(), overall_deadline), time.Millisecond)
		}
		recs, qerr := query_one(c, hostname, .IP4, q_timeout, allocator)
		raw.err4 = qerr
		defer net.destroy_dns_records(recs, allocator)
		min_ttl4: u32 = max(u32)
		has_ttl4 := false
		for r in recs {
			if r4, ok := r.(net.DNS_Record_IP4); ok {
				if _, aerr := append(&ip4_list, r4.address); aerr != nil {
					return {}, aerr
				}
				if !has_ttl4 || r4.ttl_seconds < min_ttl4 {
					min_ttl4 = r4.ttl_seconds
					has_ttl4 = true
				}
			}
		}
		if has_ttl4 {
			raw.ttl4 = time.Duration(min_ttl4) * time.Second
		}
	}

	if len(ip6_list) == 0 && len(ip4_list) == 0 {
		raw_err := raw.err4 if pref == .IP4 else (raw.err6 if pref == .IP6 else (raw.err4 if raw.err4 != .None else raw.err6))
		if raw_err == .None {
			raw_err = .No_Addresses
		}
		return {}, raw_err
	}

	raw.ip6 = ip6_list[:]
	raw.ip4 = ip4_list[:]
	return raw, nil
}

_map_net_dns_error :: proc(e: net.DNS_Error) -> Lookup_Error {
	switch e {
	case .None:                        return .No_Addresses
	case .Invalid_Hostname_Error:      return .Invalid_Hostname
	case .Invalid_Hosts_Config_Error:  return .Invalid_Config
	case .Invalid_Resolv_Config_Error: return .Invalid_Config
	case .Connection_Error:            return .Connection_Error
	case .Server_Error:                return .Server_Error
	case .System_Error:                return .Connection_Error
	}
	return .No_Addresses
}

_normalize_hostname :: proc(hostname: string, buf: ^[net.NAME_MAX]byte) -> (norm: string, ok: bool) {
	s := strings.trim_suffix(hostname, ".")
	if !net.validate_hostname(s) || net.parse_address(s) != nil {
		return "", false
	}
	for i in 0 ..< len(s) {
		b := s[i]
		if b >= 'A' && b <= 'Z' {
			b += 'a' - 'A'
		}
		buf[i] = b
	}
	return string(buf[:len(s)]), true
}

_interleave_addresses :: proc(
	ip6:       []net.IP6_Address,
	ip4:       []net.IP4_Address,
	allocator: runtime.Allocator,
) -> (addrs: []net.Address, err: runtime.Allocator_Error) {
	total := len(ip6) + len(ip4)
	if total == 0 {
		return nil, nil
	}
	addrs = make([]net.Address, total, allocator) or_return
	i, i6, i4 := 0, 0, 0
	for i6 < len(ip6) || i4 < len(ip4) {
		if i6 < len(ip6) {
			addrs[i] = ip6[i6]
			i  += 1
			i6 += 1
		}
		if i4 < len(ip4) {
			addrs[i] = ip4[i4]
			i  += 1
			i4 += 1
		}
	}
	return addrs, nil
}
