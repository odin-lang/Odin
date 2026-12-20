#+vet explicit-allocators
#+build !js
package dns

import "base:runtime"

import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"

_Raw_Result :: struct {
	addrs: Addresses,
	ttl:   time.Duration,
	err6:  Error,
	err4:  Error,
}

_max_addrs_for_pref :: #force_inline proc(pref: Address_Preference) -> int {
	return MAX_ADDRS / 2 if pref == .Any else MAX_ADDRS
}

_raw_set_err :: proc(raw: ^_Raw_Result, rec_type: net.DNS_Record_Type, err: Error) {
	if rec_type == .IP6 {
		raw.err6 = err
	} else {
		raw.err4 = err
	}
}

// Merges the TTL of a family whose answers grew the shared address list from `prev_len` to
// `new_len`: the result TTL is the minimum across families that returned addresses.
_raw_merge_ttl :: proc(raw: ^_Raw_Result, prev_len, new_len: int, ttl: time.Duration) {
	if new_len > prev_len {
		raw.ttl = ttl if prev_len == 0 else min(raw.ttl, ttl)
	}
}

_Hosts_Cache :: struct {
	loaded:  bool,
	mtime:   time.Time,
	entries: []net.DNS_Host_Entry,
}

_effective_timeout :: #force_inline proc(c: ^Client) -> time.Duration {
	if c.opts.timeout < 0 {
		return -1
	}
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
) -> (addrs: Addresses, matched: bool) {
	net.init_dns_configuration()
	path := net.dns_configuration.hosts_file
	if len(path) == 0 {
		return {}, false
	}

	// Stat outside the lock so disk/FS syscalls never stall concurrent cache hits.
	mtime, serr := os.modification_time_by_path(path)
	if serr != nil {
		// Missing or unreadable hosts file: clear any stale cached entries.
		old: []net.DNS_Host_Entry
		c_alloc: runtime.Allocator
		sync.mutex_lock(&c._mutex)
		if c._hosts.loaded {
			old = c._hosts.entries
			c_alloc = c.allocator
			c._hosts = {}
		}
		sync.mutex_unlock(&c._mutex)
		_hosts_free_entries(old, c_alloc)
		return {}, false
	}

	// Fast path: check mtime and scan cached entries under a brief lock.
	need_reload := false
	c_alloc: runtime.Allocator
	sync.mutex_lock(&c._mutex)
	c_alloc = c.allocator
	if c._hosts.loaded && c._hosts.mtime == mtime {
		addrs, matched = _hosts_scan_entries(c._hosts.entries, hostname, pref)
	} else {
		need_reload = true
	}
	sync.mutex_unlock(&c._mutex)

	if !need_reload {
		return addrs, matched
	}

	// Reload hosts file completely outside the lock.
	handle, oerr := os.open(path)
	if oerr != nil {
		return {}, false
	}
	parsed, ok := net.parse_hosts(os.to_stream(handle), c_alloc)
	os.close(handle)
	if !ok {
		return {}, false
	}

	// Swap in refreshed entries and scan under a brief lock, then free old entries unlocked.
	old: []net.DNS_Host_Entry
	sync.mutex_lock(&c._mutex)
	old = c._hosts.entries
	c._hosts.entries = parsed
	c._hosts.mtime   = mtime
	c._hosts.loaded  = true
	addrs, matched = _hosts_scan_entries(c._hosts.entries, hostname, pref)
	sync.mutex_unlock(&c._mutex)

	_hosts_free_entries(old, c_alloc)
	return addrs, matched
}

// Partition IPv6 before IPv4 so `_interleave_addresses_in_place` can interleave directly.
_hosts_scan_entries :: proc(
	entries:  []net.DNS_Host_Entry,
	hostname: string,
	pref:     Address_Preference,
) -> (addrs: Addresses, matched: bool) {
	limit := _max_addrs_for_pref(pref)
	if pref == .Any || pref == .IP6 {
		n6 := 0
		for h in entries {
			if a, ok := h.addr.(net.IP6_Address); ok && strings.equal_fold(strings.trim_suffix(h.name, "."), hostname) {
				if n6 >= limit {
					_debugf("[dns] hosts truncated %q pref=%v at %d (MAX_ADDRS=%d)", hostname, pref, limit, MAX_ADDRS)
					break
				}
				append(&addrs, a)
				n6 += 1
			}
		}
	}
	if pref == .Any || pref == .IP4 {
		n4 := 0
		for h in entries {
			if a, ok := h.addr.(net.IP4_Address); ok && strings.equal_fold(strings.trim_suffix(h.name, "."), hostname) {
				if n4 >= limit {
					_debugf("[dns] hosts truncated %q pref=%v at %d (MAX_ADDRS=%d)", hostname, pref, limit, MAX_ADDRS)
					break
				}
				append(&addrs, a)
				n4 += 1
			}
		}
	}
	return addrs, len(addrs) > 0
}

_try_resolve_ip_literal :: proc(
	hostname: string,
	pref:     Address_Preference,
) -> (addrs: Addresses, err: Error, is_literal: bool) {
	bracketed := len(hostname) >= 2 && hostname[0] == '[' && hostname[len(hostname)-1] == ']'
	if !bracketed && (strings.has_prefix(hostname, "[") || strings.has_suffix(hostname, "]")) {
		return {}, Lookup_Error.Invalid_Hostname, true
	}
	lit_str := hostname[1:len(hostname)-1] if bracketed else hostname
	if strings.index_any(lit_str, "[]") >= 0 {
		return {}, Lookup_Error.Invalid_Hostname, true
	}
	if strings.has_suffix(lit_str, ".") {
		return {}, nil, false
	}
	addr := net.parse_address(lit_str)
	if addr == nil {
		return {}, nil, false
	}

	// Brackets are only valid around IPv6 literals (RFC 3986), not IPv4 like "[127.0.0.1]".
	// Also reject IPv4-with-port (e.g. "127.0.0.1:80") since `net.parse_address` accepts ports.
	if _, is_ip4 := addr.(net.IP4_Address); is_ip4 && (bracketed || strings.index_byte(lit_str, ':') >= 0) {
		return {}, Lookup_Error.Invalid_Hostname, true
	}

	switch _ in addr {
	case net.IP4_Address:
		if pref == .IP6 {
			return {}, Lookup_Error.No_Addresses, true
		}
	case net.IP6_Address:
		if pref == .IP4 {
			return {}, Lookup_Error.No_Addresses, true
		}
	}

	append(&addrs, addr)
	return addrs, nil, true
}

_finalize_raw_result :: proc(pref: Address_Preference, raw: ^_Raw_Result) -> Error {
	if len(raw.addrs) > 0 {
		return nil
	}
	raw_err := raw.err4 if pref == .IP4 else (raw.err6 if pref == .IP6 else (raw.err4 if raw.err4 != nil else raw.err6))
	if raw_err == nil {
		raw_err = Lookup_Error.No_Addresses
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

_filter_addresses :: proc(addrs: []net.Address, pref: Address_Preference) -> (res: Addresses) {
	for a in addrs {
		if a == nil {
			continue
		}
		if len(res) >= MAX_ADDRS {
			break
		}
		if pref == .Any || _is_ip6(a) == (pref == .IP6) {
			append(&res, a)
		}
	}
	return res
}
