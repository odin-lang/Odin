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
	addrs:   Addresses, // Already interleaved IPv6/IPv4 per RFC 8305.
	expires: time.Time,
}

_Cache_Prepared :: struct {
	key:   _Cache_Key, // Non-empty `key.hostname` indicates an entry ready to commit.
	entry: _Cache_Entry,
}

cache_clear :: proc(c: ^Client) {
	if c == nil { return }
	sync.mutex_lock(&c._mutex)
	defer sync.mutex_unlock(&c._mutex)
	if c._cache.capacity == 0 { return }
	lru.clear(&c._cache, true)
}

// Evicts `hostname` across all address preferences.
cache_evict :: proc(c: ^Client, hostname: string) {
	if c == nil { return }
	norm_buf: [net.NAME_MAX]byte
	norm, ok := _normalize_hostname(hostname, &norm_buf)
	if !ok { return }

	sync.mutex_lock(&c._mutex)
	defer sync.mutex_unlock(&c._mutex)
	if c._cache.capacity == 0 { return }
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
			c._cache.on_remove           = _on_cache_remove
			c._cache.on_remove_user_data = c // `Client` must not be copied once in use.
		}
	}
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
	c:        ^Client,
	hostname: string,
	pref:     Address_Preference,
) -> (addrs: Addresses, err: Error, hit: bool) {
	if c._cache.capacity == 0 {
		return {}, nil, false
	}

	now := nbio.now()
	// An `.Any` cache entry satisfies `.Any`, `.IP4`, and `.IP6`.
	entry, valid := _cache_lookup_entry_locked(c, {hostname, .Any}, now)
	if !valid && pref != .Any {
		entry, valid = _cache_lookup_entry_locked(c, {hostname, pref}, now)
	}
	if !valid {
		return {}, nil, false
	}

	res := _filter_addresses(entry.addrs[:], pref)
	if len(res) == 0 {
		return {}, Lookup_Error.No_Addresses, true
	}
	return res, nil, true
}

// Clones the hostname key and computes the expiration timestamp outside `c._mutex`.
_cache_prepare_put :: proc(
	c:        ^Client,
	hostname: string,
	pref:     Address_Preference,
	raw:      ^_Raw_Result,
	err:      Error,
	alloc:    runtime.Allocator,
) -> (prep: _Cache_Prepared) {
	if _effective_cache_capacity(c) <= 0 {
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

	host_copy, herr := strings.clone(hostname, alloc)
	if herr != nil {
		return {}
	}

	if err == nil {
		prep.entry.addrs = _filter_addresses(raw.addrs[:], store_pref)
		if store_pref == .Any {
			_interleave_addresses_in_place(prep.entry.addrs[:])
		}
	}

	prep.key           = {hostname = host_copy, pref = store_pref}
	prep.entry.expires = time.time_add(nbio.now(), ttl)
	_debugf("[dns] cache store %q pref=%v addrs=%d ttl=%v", hostname, store_pref, len(prep.entry.addrs), ttl)
	return prep
}

// Commits a prepared cache entry while `c._mutex` is held; transfers ownership of the key
// string out of `prep`. Existing entries for the same key are freed via `_on_cache_remove`.
_cache_commit_locked :: proc(c: ^Client, prep: ^_Cache_Prepared) {
	if len(prep.key.hostname) == 0 || c._cache.capacity == 0 {
		return
	}
	if lru.set(&c._cache, prep.key, prep.entry) == nil {
		prep^ = {}
	}
}

_cache_free_prepared :: proc(prep: ^_Cache_Prepared, alloc: runtime.Allocator) {
	delete(prep.key.hostname, alloc)
	prep^ = {}
}

_on_cache_remove :: proc(key: _Cache_Key, _: _Cache_Entry, user_data: rawptr) {
	c := (^Client)(user_data)
	delete(key.hostname, c.allocator)
}
