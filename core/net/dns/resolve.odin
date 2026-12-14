#+vet explicit-allocators
#+build !js
package dns

import "base:runtime"

import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import "core:slice"

_Raw_Result :: struct {
	addrs: []net.Address,
	ttl:   time.Duration,
	err6:  Lookup_Error,
	err4:  Lookup_Error,
}

_raw_set_sub :: proc(
	raw:      ^_Raw_Result,
	rec_type: net.DNS_Record_Type,
	err:      Lookup_Error,
	prev_len: int = 0,
	new_len:  int = 0,
	ttl:      time.Duration = 0,
) {
	if rec_type == .IP6 {
		raw.err6 = err
	} else {
		raw.err4 = err
	}
	if new_len > prev_len {
		raw.ttl = ttl if prev_len == 0 else min(raw.ttl, ttl)
	}
}

_Hosts_Cache :: struct {
	mtime:   time.Time, // Zero means not yet loaded.
	entries: []net.DNS_Host_Entry,
}

_effective_timeout :: #force_inline proc(c: ^Client) -> time.Duration {
	return c.opts.timeout if c.opts.timeout > 0 else DEFAULT_TIMEOUT
}

_hosts_free_entries :: proc(entries: []net.DNS_Host_Entry, alloc: runtime.Allocator) {
	if len(entries) == 0 {
		return
	}
	for h in entries {
		delete(h.name, alloc)
	}
	delete(entries, alloc)
}

// Consults the mtime-cached OS hosts file without holding `c._mutex` across filesystem I/O.
_hosts_lookup :: proc(
	c:        ^Client,
	hostname: string,
	pref:     Address_Preference,
	alloc:    runtime.Allocator,
) -> (addrs: []net.Address, matched: bool, err: runtime.Allocator_Error) {
	if c.opts.ignore_hosts {
		return nil, false, nil
	}

	net.init_dns_configuration()
	path := net.dns_configuration.hosts_file
	if len(path) == 0 {
		return nil, false, nil
	}

	// Stat outside the lock so disk/FS syscalls never stall concurrent cache hits.
	mtime, serr := os.modification_time_by_path(path)
	if serr != nil {
		// Missing or unreadable hosts file: clear any stale cached entries.
		old: []net.DNS_Host_Entry
		c_alloc: runtime.Allocator
		sync.mutex_lock(&c._mutex)
		if c._hosts.mtime != {} {
			old = c._hosts.entries
			c_alloc = c.allocator
			c._hosts = {}
		}
		sync.mutex_unlock(&c._mutex)
		_hosts_free_entries(old, c_alloc)
		return nil, false, nil
	}

	// Fast path: check mtime and scan cached entries under a brief lock.
	need_reload := false
	c_alloc: runtime.Allocator
	sync.mutex_lock(&c._mutex)
	c_alloc = c.allocator
	if mtime != {} && c._hosts.mtime == mtime {
		addrs, matched, err = _hosts_scan_entries(c._hosts.entries, hostname, pref, alloc)
	} else {
		need_reload = true
	}
	sync.mutex_unlock(&c._mutex)

	if !need_reload {
		return addrs, matched, err
	}

	// Reload hosts file completely outside the lock.
	handle, oerr := os.open(path)
	if oerr != nil {
		return nil, false, nil
	}
	parsed, ok := net.parse_hosts(os.to_stream(handle), c_alloc)
	os.close(handle)
	if !ok {
		return nil, false, nil
	}

	// Swap in refreshed entries and scan under a brief lock, then free old entries unlocked.
	old: []net.DNS_Host_Entry
	sync.mutex_lock(&c._mutex)
	old = c._hosts.entries
	c._hosts.entries = parsed
	c._hosts.mtime   = mtime
	addrs, matched, err = _hosts_scan_entries(c._hosts.entries, hostname, pref, alloc)
	sync.mutex_unlock(&c._mutex)

	_hosts_free_entries(old, c_alloc)
	return addrs, matched, err
}

_hosts_scan_entries :: proc(
	entries:  []net.DNS_Host_Entry,
	hostname: string,
	pref:     Address_Preference,
	alloc:    runtime.Allocator,
) -> (addrs: []net.Address, matched: bool, err: runtime.Allocator_Error) {
	want_ip6 := (pref == .Any || pref == .IP6)
	want_ip4 := (pref == .Any || pref == .IP4)

	n6, n4 := 0, 0
	for h in entries {
		if !strings.equal_fold(strings.trim_suffix(h.name, "."), hostname) {
			continue
		}
		switch _ in h.addr {
		case net.IP6_Address:
			if want_ip6 { n6 += 1 }
		case net.IP4_Address:
			if want_ip4 { n4 += 1 }
		}
	}
	if n6 + n4 == 0 {
		return nil, false, nil
	}

	addrs, err = make([]net.Address, n6 + n4, alloc)
	if err != nil {
		return nil, true, err
	}

	// Partition IPv6 before IPv4 so `_interleave_addresses_in_place` can interleave directly.
	i6, i4 := 0, n6
	for h in entries {
		if !strings.equal_fold(strings.trim_suffix(h.name, "."), hostname) {
			continue
		}
		switch a in h.addr {
		case net.IP6_Address:
			if want_ip6 {
				addrs[i6] = a
				i6 += 1
			}
		case net.IP4_Address:
			if want_ip4 {
				addrs[i4] = a
				i4 += 1
			}
		}
	}

	return addrs, true, nil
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

_finalize_raw_result :: proc(pref: Address_Preference, raw: _Raw_Result) -> Error {
	if len(raw.addrs) > 0 {
		return nil
	}
	raw_err := raw.err4 if pref == .IP4 else (raw.err6 if pref == .IP6 else (raw.err4 if raw.err4 != .None else raw.err6))
	if raw_err == .None {
		raw_err = .No_Addresses
	}
	return raw_err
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

_is_ip6 :: #force_inline proc(a: net.Address) -> bool {
	_, ok := a.(net.IP6_Address)
	return ok
}

// Stably interleaves a partitioned slice (`[IP6..., IP4...]` or `[IP4..., IP6...]`)
// in place per RFC 8305 (IPv6 first). Also a no-op on already-interleaved slices.
_interleave_addresses_in_place :: proc(addrs: []net.Address) {
	if len(addrs) < 2 {
		return
	}
	first_ip6 := _is_ip6(addrs[0])
	split := 1
	for split < len(addrs) && _is_ip6(addrs[split]) == first_ip6 {
		split += 1
	}
	if split == len(addrs) {
		return
	}

	for i := 1 if first_ip6 else 0; i < split && split < len(addrs); i += 2 {
		val := addrs[split]
		copy(addrs[i+1 : split+1], addrs[i : split])
		addrs[i] = val
		split += 1
	}
}

_filter_addresses :: proc(
	addrs:     []net.Address,
	pref:      Address_Preference,
	allocator: runtime.Allocator,
) -> (res: []net.Address, err: runtime.Allocator_Error) {
	if len(addrs) == 0 {
		return nil, nil
	}
	if pref == .Any {
		return slice.clone(addrs, allocator)
	}

	want_ip6 := (pref == .IP6)
	count := 0
	for a in addrs {
		if _is_ip6(a) == want_ip6 {
			count += 1
		}
	}
	if count == 0 {
		return nil, nil
	}

	res = make([]net.Address, count, allocator) or_return
	i := 0
	for a in addrs {
		if _is_ip6(a) == want_ip6 {
			res[i] = a
			i += 1
		}
	}
	return res, nil
}
