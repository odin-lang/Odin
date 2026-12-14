#+vet explicit-allocators
#+build !js
package dns

import "base:runtime"

import "core:container/lru"
import "core:nbio"
import "core:net"
import "core:strings"
import "core:sync"
import "core:time"

_Cache_Key :: struct {
	hostname: string,
	pref:     Address_Preference,
}

_Cache_Entry :: struct {
	addrs:   []net.Address, // Already interleaved IPv6/IPv4 per RFC 8305.
	expires: time.Time,
}

_Cache_Prepared :: struct {
	key:     _Cache_Key, // Non-empty `key.hostname` indicates an entry ready to commit.
	addrs:   []net.Address,
	expires: time.Time,
}

cache_clear :: proc(c: ^Client) {
	if c == nil { return }
	sync.mutex_lock(&c._mutex)
	defer sync.mutex_unlock(&c._mutex)
	if c._cache.capacity == 0 { return }
	c._cache.on_remove_user_data = c
	lru.clear(&c._cache, true)
}

cache_evict :: proc(c: ^Client, hostname: string) {
	if c == nil { return }
	norm_buf: [net.NAME_MAX]byte
	norm, ok := _normalize_hostname(hostname, &norm_buf)
	if !ok { return }

	sync.mutex_lock(&c._mutex)
	defer sync.mutex_unlock(&c._mutex)
	if c._cache.capacity == 0 { return }
	c._cache.on_remove_user_data = c
	for pref in Address_Preference {
		lru.remove(&c._cache, _Cache_Key{norm, pref})
	}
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
	if c._inflight.allocator.procedure == nil {
		c._inflight.allocator = c.allocator
	}
	if c._cache.capacity == 0 {
		if cap := _effective_cache_capacity(c); cap > 0 {
			lru.init(&c._cache, cap, c.allocator, c.allocator)
			c._cache.on_remove = _on_cache_remove
		}
	}
	c._cache.on_remove_user_data = c
}

_cache_lookup :: proc(
	c:         ^Client,
	hostname:  string,
	pref:      Address_Preference,
	allocator: runtime.Allocator,
) -> (addrs: []net.Address, err: Error, hit: bool) {
	sync.mutex_lock(&c._mutex)
	defer sync.mutex_unlock(&c._mutex)
	if c._cache.capacity == 0 {
		return nil, nil, false
	}
	c._cache.on_remove_user_data = c
	return _cache_lookup_locked(c, hostname, pref, allocator)
}

_cache_lookup_entry_locked :: proc(
	c:   ^Client,
	key: _Cache_Key,
	now: time.Time,
) -> (entry: ^_Cache_Entry, valid: bool) {
	e, found := lru.get_ptr(&c._cache, key)
	if !found {
		return nil, false
	}
	if time.diff(now, e.expires) <= 0 {
		lru.remove(&c._cache, key)
		return nil, false
	}
	return e, true
}

_cache_lookup_locked :: proc(
	c:         ^Client,
	hostname:  string,
	pref:      Address_Preference,
	allocator: runtime.Allocator,
) -> (addrs: []net.Address, err: Error, hit: bool) {
	if c._cache.capacity == 0 {
		return nil, nil, false
	}

	now := nbio.now()
	// An `.Any` cache entry satisfies `.Any`, `.IP4`, and `.IP6`.
	entry, valid := _cache_lookup_entry_locked(c, {hostname, .Any}, now)
	if !valid && pref != .Any {
		entry, valid = _cache_lookup_entry_locked(c, {hostname, pref}, now)
	}
	if !valid {
		return nil, nil, false
	}

	res, aerr := _filter_addresses(entry.addrs, pref, allocator)
	if aerr != nil {
		return nil, aerr, true
	}
	if len(res) == 0 {
		return nil, Lookup_Error.No_Addresses, true
	}
	return res, nil, true
}

// Clones slices and computes the expiration timestamp outside `c._mutex`.
_cache_prepare_put :: proc(
	c:        ^Client,
	hostname: string,
	pref:     Address_Preference,
	raw:      _Raw_Result,
	err:      Error,
	alloc:    runtime.Allocator,
) -> (prep: _Cache_Prepared) {
	if c.opts.disable_cache || _effective_cache_capacity(c) <= 0 {
		return
	}

	ttl: time.Duration
	if err == nil {
		ttl = _clamp_ttl(c, raw.ttl)
	} else if err == Lookup_Error.No_Addresses {
		ttl = _effective_negative_ttl(c)
	}
	if ttl <= 0 {
		return
	}

	store_pref := pref
	if pref == .Any {
		// If one family errored/timed out (e.g. 50ms RFC 8305 grace cutoff), cache only the
		// clean family so the other family is not falsely cached as empty.
		ip6_ok := raw.err6 == .None || (err != nil && raw.err6 == .No_Addresses)
		ip4_ok := raw.err4 == .None || (err != nil && raw.err4 == .No_Addresses)
		if ip6_ok && ip4_ok {
			store_pref = .Any
		} else if ip6_ok {
			store_pref = .IP6
		} else if ip4_ok {
			store_pref = .IP4
		} else {
			return
		}
	}

	if err == nil {
		cloned, cerr := _filter_addresses(raw.addrs, store_pref, alloc)
		if cerr != nil {
			return {}
		}
		if store_pref == .Any {
			_interleave_addresses_in_place(cloned)
		}
		prep.addrs = cloned
	}

	host_copy, herr := strings.clone(hostname, alloc)
	if herr != nil {
		delete(prep.addrs, alloc)
		return {}
	}

	prep.key     = {hostname = host_copy, pref = store_pref}
	prep.expires = time.time_add(nbio.now(), ttl)
	_debugf("[dns] cache store %q pref=%v addrs=%d ttl=%v", hostname, store_pref, len(prep.addrs), ttl)
	return prep
}

// Commits a prepared cache entry while `c._mutex` is held; transfers ownership of stored
// slices out of `prep`. Existing entries for the same key are freed via `_on_cache_remove`.
_cache_commit_locked :: proc(c: ^Client, prep: ^_Cache_Prepared) {
	if len(prep.key.hostname) == 0 || c._cache.capacity == 0 {
		return
	}
	entry := _Cache_Entry{
		addrs   = prep.addrs,
		expires = prep.expires,
	}
	if lru.set(&c._cache, prep.key, entry) == nil {
		prep.key.hostname = ""
		prep.addrs        = nil
	}
}

_cache_free_prepared :: proc(prep: ^_Cache_Prepared, alloc: runtime.Allocator) {
	delete(prep.key.hostname, alloc)
	delete(prep.addrs, alloc)
	prep^ = {}
}

_store_raw_in_cache :: proc(c: ^Client, hostname: string, pref: Address_Preference, raw: _Raw_Result, err: Error) {
	if c.opts.disable_cache {
		return
	}

	sync.mutex_lock(&c._mutex)
	_ensure_ready_locked(c)
	alloc := c.allocator
	sync.mutex_unlock(&c._mutex)

	prep := _cache_prepare_put(c, hostname, pref, raw, err, alloc)
	if len(prep.key.hostname) == 0 {
		return
	}

	sync.mutex_lock(&c._mutex)
	c._cache.on_remove_user_data = c
	_cache_commit_locked(c, &prep)
	sync.mutex_unlock(&c._mutex)

	_cache_free_prepared(&prep, alloc)
}

_on_cache_remove :: proc(key: _Cache_Key, entry: _Cache_Entry, user_data: rawptr) {
	c := (^Client)(user_data)
	delete(key.hostname, c.allocator)
	delete(entry.addrs, c.allocator)
}
