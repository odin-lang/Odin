#+vet explicit-allocators
#+build !js
package dns

import "base:runtime"

import "core:container/lru"
import "core:nbio"
import "core:net"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

_Cache_Entry :: struct {
	ip6:         []net.IP6_Address,
	ip4:         []net.IP4_Address,
	ip6_expires: time.Time, // Zero means IPv6 side is not cached.
	ip4_expires: time.Time, // Zero means IPv4 side is not cached.
}

cache_clear :: proc(c: ^Client) {
	if c == nil || c.opts.disable_cache { return }
	sync.mutex_lock(&c._mutex)
	defer sync.mutex_unlock(&c._mutex)
	if !c._cache_ready { return }
	c._cache.on_remove_user_data = c
	lru.clear(&c._cache, true)
}

cache_evict :: proc(c: ^Client, hostname: string) {
	if c == nil || c.opts.disable_cache { return }
	norm_buf: [net.NAME_MAX]byte
	norm, ok := _normalize_hostname(hostname, &norm_buf)
	if !ok { return }

	sync.mutex_lock(&c._mutex)
	defer sync.mutex_unlock(&c._mutex)
	if !c._cache_ready { return }
	c._cache.on_remove_user_data = c
	lru.remove(&c._cache, norm)
}

_effective_max_ttl :: #force_inline proc(c: ^Client) -> time.Duration {
	return c.opts.max_ttl if c.opts.max_ttl > 0 else DEFAULT_MAX_TTL
}

_effective_negative_ttl :: #force_inline proc(c: ^Client) -> time.Duration {
	if c.opts.negative_ttl < 0 {
		return 0
	}
	ttl := c.opts.negative_ttl if c.opts.negative_ttl > 0 else DEFAULT_NEGATIVE_TTL
	return _clamp_ttl(c, ttl)
}

_effective_cache_capacity :: #force_inline proc(c: ^Client) -> int {
	if c.opts.disable_cache {
		return 0
	}
	return c.opts.max_cache_entries if c.opts.max_cache_entries > 0 else DEFAULT_MAX_CACHE_ENTRIES
}

_clamp_ttl :: #force_inline proc(c: ^Client, ttl: time.Duration) -> time.Duration {
	if ttl <= 0 {
		return 0
	}
	max_ttl := _effective_max_ttl(c)
	return min(ttl, max_ttl)
}

_ensure_ready_locked :: proc(c: ^Client) {
	if c.allocator.procedure == nil {
		c.allocator = context.allocator
	}
	if !c._cache_ready {
		cap := _effective_cache_capacity(c)
		if cap > 0 {
			lru.init(&c._cache, cap, c.allocator, c.allocator)
			c._cache.on_remove = _on_cache_remove
		}
		c._inflight.allocator = c.allocator
		c._cache_ready = true
	}
	c._cache.on_remove_user_data = c
}

_cache_lookup :: proc(
	c:         ^Client,
	hostname:  string,
	pref:      Address_Preference,
	allocator: runtime.Allocator,
) -> (addrs: []net.Address, err: Error, hit: bool) {
	if c.opts.disable_cache {
		return nil, nil, false
	}
	sync.mutex_lock(&c._mutex)
	defer sync.mutex_unlock(&c._mutex)
	if !c._cache_ready {
		return nil, nil, false
	}
	c._cache.on_remove_user_data = c
	return _cache_lookup_locked(c, hostname, pref, allocator)
}

_cache_lookup_locked :: proc(
	c:         ^Client,
	hostname:  string,
	pref:      Address_Preference,
	allocator: runtime.Allocator,
) -> (addrs: []net.Address, err: Error, hit: bool) {
	if _effective_cache_capacity(c) <= 0 || !c._cache_ready {
		return nil, nil, false
	}
	entry, found := lru.get_ptr(&c._cache, hostname)
	if !found {
		return nil, nil, false
	}

	now := nbio.now()
	ip6_valid := entry.ip6_expires != {} && time.diff(now, entry.ip6_expires) > 0
	ip4_valid := entry.ip4_expires != {} && time.diff(now, entry.ip4_expires) > 0
	if !ip6_valid && !ip4_valid {
		lru.remove(&c._cache, hostname)
		return nil, nil, false
	}

	switch pref {
	case .IP6:
		if !ip6_valid { return nil, nil, false }
		if len(entry.ip6) == 0 { return nil, Lookup_Error.No_Addresses, true }
		res, aerr := _interleave_addresses(entry.ip6, nil, allocator)
		return res, aerr, true
	case .IP4:
		if !ip4_valid { return nil, nil, false }
		if len(entry.ip4) == 0 { return nil, Lookup_Error.No_Addresses, true }
		res, aerr := _interleave_addresses(nil, entry.ip4, allocator)
		return res, aerr, true
	case .Any:
		if !ip6_valid || !ip4_valid { return nil, nil, false }
		if len(entry.ip6) == 0 && len(entry.ip4) == 0 { return nil, Lookup_Error.No_Addresses, true }
		res, aerr := _interleave_addresses(entry.ip6, entry.ip4, allocator)
		return res, aerr, true
	}
	return nil, nil, false
}

_store_raw_in_cache :: proc(c: ^Client, hostname: string, pref: Address_Preference, raw: _Raw_Result, err: Error) {
	if c.opts.disable_cache {
		return
	}

	update_ip6 := false
	update_ip4 := false
	ttl6: time.Duration
	ttl4: time.Duration
	ip6_to_store: []net.IP6_Address
	ip4_to_store: []net.IP4_Address

	if err == nil {
		raw_ttl6 := _clamp_ttl(c, raw.ttl6)
		raw_ttl4 := _clamp_ttl(c, raw.ttl4)

		if (pref == .Any || pref == .IP6) && raw.err6 == .None {
			if len(raw.ip6) > 0 {
				if raw_ttl6 > 0 {
					update_ip6   = true
					ttl6         = raw_ttl6
					ip6_to_store = raw.ip6
				}
			} else if pref == .Any && len(raw.ip4) > 0 && raw_ttl4 > 0 {
				// IPv4-only host resolved via `.Any`: cache the empty AAAA side for the A record's TTL
				// so subsequent `.Any` lookups don't miss the cache on every call.
				update_ip6 = true
				ttl6       = raw_ttl4
			}
		}

		if (pref == .Any || pref == .IP4) && raw.err4 == .None {
			if len(raw.ip4) > 0 {
				if raw_ttl4 > 0 {
					update_ip4   = true
					ttl4         = raw_ttl4
					ip4_to_store = raw.ip4
				}
			} else if pref == .Any && len(raw.ip6) > 0 && raw_ttl6 > 0 {
				// IPv6-only host resolved via `.Any`: cache the empty A side for the AAAA record's TTL.
				update_ip4 = true
				ttl4       = raw_ttl6
			}
		}
	} else if err == Lookup_Error.No_Addresses {
		neg_ttl := _effective_negative_ttl(c)
		if neg_ttl > 0 {
			if pref == .Any || pref == .IP6 {
				update_ip6 = true
				ttl6       = neg_ttl
			}
			if pref == .Any || pref == .IP4 {
				update_ip4 = true
				ttl4       = neg_ttl
			}
		}
	}

	if !update_ip6 && !update_ip4 {
		return
	}

	now := nbio.now()
	ip6_exp := time.time_add(now, ttl6) if update_ip6 else time.Time{}
	ip4_exp := time.time_add(now, ttl4) if update_ip4 else time.Time{}
	_debugf("[dns] cache store %q ip6=%d (ttl=%v) ip4=%d (ttl=%v)", hostname, len(ip6_to_store), ttl6, len(ip4_to_store), ttl4)
	sync.mutex_lock(&c._mutex)
	_ensure_ready_locked(c)
	_cache_put_locked(
		c, hostname,
		update_ip6, ip6_to_store, ip6_exp,
		update_ip4, ip4_to_store, ip4_exp,
	)
	sync.mutex_unlock(&c._mutex)
}

_on_cache_remove :: proc(key: string, entry: _Cache_Entry, user_data: rawptr) {
	c := (^Client)(user_data)
	delete(key, c.allocator)
	delete(entry.ip6, c.allocator)
	delete(entry.ip4, c.allocator)
}

_cache_put_locked :: proc(
	c:           ^Client,
	hostname:    string,
	update_ip6:  bool,
	ip6:         []net.IP6_Address,
	ip6_expires: time.Time,
	update_ip4:  bool,
	ip4:         []net.IP4_Address,
	ip4_expires: time.Time,
) {
	cloned_ip6: []net.IP6_Address
	cloned_ip4: []net.IP4_Address
	if update_ip6 && len(ip6) > 0 {
		c6, e6 := slice.clone(ip6, c.allocator)
		if e6 != nil { return }
		cloned_ip6 = c6
	}
	if update_ip4 && len(ip4) > 0 {
		c4, e4 := slice.clone(ip4, c.allocator)
		if e4 != nil {
			delete(cloned_ip6, c.allocator)
			return
		}
		cloned_ip4 = c4
	}

	// Merge into an existing host entry in place so independent AAAA / A caches don't wipe each other.
	if existing, found := lru.get_ptr(&c._cache, hostname); found {
		if update_ip6 {
			delete(existing.ip6, c.allocator)
			existing.ip6         = cloned_ip6
			existing.ip6_expires = ip6_expires
		}
		if update_ip4 {
			delete(existing.ip4, c.allocator)
			existing.ip4         = cloned_ip4
			existing.ip4_expires = ip4_expires
		}
		return
	}

	host_copy, herr := strings.clone(hostname, c.allocator)
	if herr != nil {
		delete(cloned_ip6, c.allocator)
		delete(cloned_ip4, c.allocator)
		return
	}

	entry := _Cache_Entry{
		ip6         = cloned_ip6,
		ip4         = cloned_ip4,
		ip6_expires = ip6_expires,
		ip4_expires = ip4_expires,
	}

	if lerr := lru.set(&c._cache, host_copy, entry); lerr != nil {
		delete(host_copy, c.allocator)
		delete(cloned_ip6, c.allocator)
		delete(cloned_ip4, c.allocator)
	}
}
