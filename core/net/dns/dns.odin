#+vet explicit-allocators
#+build !js
package dns

import "base:runtime"

import "core:container/lru"
import "core:log"
import "core:nbio"
import "core:net"
import "core:strings"
import "core:sync"
import "core:time"

DNS_DEBUG :: #config(DNS_DEBUG, false)

@(disabled=!DNS_DEBUG)
_debugf :: proc(format: string, args: ..any, location := #caller_location) {
	log.debugf(format, ..args, location = location)
}

DEFAULT_TIMEOUT           :: 5 * time.Second
DEFAULT_MAX_TTL           :: time.Hour
DEFAULT_NEGATIVE_TTL      :: 5 * time.Second
DEFAULT_MAX_CACHE_ENTRIES :: 1024

Lookup_Error :: enum {
	None,
	Canceled,
	Timeout,
	No_Addresses,
	Invalid_Hostname,
	Invalid_Config,
	Server_Error,
	Connection_Error,
}

Error :: union #shared_nil {
	Lookup_Error,
	runtime.Allocator_Error,
	nbio.General_Error,
}

Address_Preference :: enum u8 {
	Any, // Resolve both IPv6 (AAAA) and IPv4 (A), interleaved per RFC 8305 Happy Eyeballs.
	IP4,
	IP6,
}

Options :: struct {
	// Query timeout per resolution; <= 0 defaults to `DEFAULT_TIMEOUT`.
	// TODO: enforced once switched to non-blocking `nbio` UDP queries.
	timeout:           time.Duration,
	// Maximum TTL cap in cache; <= 0 defaults to `DEFAULT_MAX_TTL`.
	max_ttl:           time.Duration,
	// Negative cache TTL for `Lookup_Error.No_Addresses`; 0 defaults to `DEFAULT_NEGATIVE_TTL`, < 0 disables.
	negative_ttl:      time.Duration,
	// Maximum cached hostnames (LRU eviction); <= 0 defaults to `DEFAULT_MAX_CACHE_ENTRIES`.
	max_cache_entries: int,
	// Disable caching completely.
	disable_cache:     bool,
}

Query_Callback :: #type proc(q: ^Query, addrs: []net.Address, err: Error)

_Query_State :: enum u8 {
	Idle,
	Scheduled,
	In_Flight,
	Done,
	Canceled,
}

/*
Asynchronous DNS query handle.

A `Query` is single-threaded: `start`, `cancel`, `wait`, and `query_destroy` must all be
called on the same thread (its originating `nbio` event loop).
*/
Query :: struct {
	hostname:  string,
	pref:      Address_Preference,
	addrs:     []net.Address, // Owned by `q` until `destroy(q)`, interleaved IPv6/IPv4 per RFC 8305.
	err:       Error,
	user_data: rawptr,
	cb:        Query_Callback,

	_client:      ^Client,
	_allocator:   runtime.Allocator,
	_loop:        ^nbio.Event_Loop,
	_op:          ^nbio.Operation,
	_inflight:    ^_In_Flight,
	_next_waiter: ^Query,
	_state:       _Query_State,
	_done:        bool,
	_addrs_owned: bool,
}

_Inflight_Key :: struct {
	loop:     ^nbio.Event_Loop,
	hostname: string,
}

_In_Flight :: struct {
	client:       ^Client,
	key:          _Inflight_Key,
	pref:         Address_Preference,
	waiters_head: ^Query,
	waiters_tail: ^Query,
}

/*
Thread-safe, LRU + TTL-caching DNS client.

Zero-initialized `Client{}` is valid with default options; call `client_init` only when custom
options or a specific allocator are needed. Destroy with `destroy(&c)` (or `client_destroy(&c)`).
Do not copy once in use.
*/
Client :: struct {
	allocator:    runtime.Allocator,
	opts:         Options,
	_mutex:       sync.Mutex,
	_cache:       lru.Cache(string, _Cache_Entry),
	_inflight:    map[_Inflight_Key]^_In_Flight,
	_cache_ready: bool,
}

destroy :: proc {
	client_destroy,
	query_destroy,
}

/*
Configures `c` with custom `opts` and `allocator`. Not required when using default options
(a zero-initialized `Client{}` works directly).
*/
client_init :: proc(c: ^Client, opts: Options = {}, allocator := context.allocator) {
	assert(c != nil)

	c^ = Client{
		allocator = allocator,
		opts      = opts,
	}
}

client_destroy :: proc(c: ^Client) {
	if c == nil {
		return
	}

	sync.mutex_lock(&c._mutex)
	if c._cache_ready {
		if _effective_cache_capacity(c) > 0 {
			c._cache.on_remove_user_data = c
			lru.destroy(&c._cache, true)
		}

		for k, inf in c._inflight {
			for w := inf.waiters_head; w != nil; {
				next := w._next_waiter
				w._next_waiter = nil
				w._inflight    = nil
				if !w._done {
					_debugf("[dns] client_destroy canceling orphaned in-flight query %q", k.hostname)
					w._state = .Canceled
					w.err    = Lookup_Error.Canceled
					w._done  = true
				}
				w = next
			}
			delete(k.hostname, c.allocator)
			free(inf, c.allocator)
		}
		delete(c._inflight)
		c._cache_ready = false
	}
	sync.mutex_unlock(&c._mutex)

	c.opts = {}
	c.allocator = {}
}

/*
Starts an asynchronous DNS resolution query on the current thread's `nbio` event loop
using the caller-provided `q: ^Query`.

`q` and `hostname` must remain valid until `q` completes, is canceled, or is destroyed
with `destroy(q)` (or `query_destroy(q)`). `query_destroy` cleans up `q`'s internal
resources and owned `addrs` slice without freeing `q` itself.
*/
start :: proc(
	c:         ^Client,
	q:         ^Query,
	hostname:  string,
	pref      := Address_Preference.Any,
	cb:        Query_Callback = nil,
	user_data: rawptr = nil,
	allocator := context.allocator,
) {
	assert(c != nil)
	assert(q != nil)
	q^ = Query{
		hostname   = hostname,
		pref       = pref,
		user_data  = user_data,
		cb         = cb,
		_client    = c,
		_allocator = allocator,
	}

	if err := nbio.ensure_thread_event_loop(); err != nil {
		_query_finish(q, nil, err)
		return
	}
	q._loop  = nbio.current_thread_event_loop()
	q._state = .Scheduled

	q._op = nbio.next_tick_poly(q, _query_tick)
}

/*
Cancels an in-flight `Query`. Safe to call multiple times or after completion.
Must be called on the same thread as `start`.
*/
cancel :: proc(q: ^Query) {
	if q == nil || q._done {
		return
	}
	assert(
		q._loop == nil || q._loop == nbio.current_thread_event_loop(),
		"dns.cancel must be called on the same thread as dns.start",
	)

	switch q._state {
	case .Idle, .Done, .Canceled:
		return
	case .Scheduled:
		if q._op != nil {
			nbio.remove(q._op)
			q._op = nil
		}
	case .In_Flight:
		if q._inflight != nil {
			_unlink_waiter(q._inflight, q)
			q._inflight = nil
		}
	}

	q._state = .Canceled
	q.err    = Lookup_Error.Canceled
	q._done  = true
	if q.cb != nil {
		q.cb(q, nil, q.err)
	}
}

/*
Blocks the current thread's `nbio` event loop until the given query or queries finish.
Resolved addresses are stored on `q.addrs` (and any error on `q.err`) until `destroy(q)`.
Must be called on the same thread as `start`.
*/
wait :: proc {
	wait_one,
	wait_all,
}

wait_one :: proc(q: ^Query) {
	assert(q != nil && q._state != .Idle, "dns.wait called on nil or unstarted dns.Query")
	if !q._done {
		assert(
			q._loop == nbio.current_thread_event_loop(),
			"dns.wait must be called on the same thread as dns.start",
		)
		loop_err := nbio.run_until(&q._done)
		if q.err == nil && loop_err != nil {
			q.err = loop_err
		}
	}
}

wait_all :: proc(qs: ..^Query) {
	l := nbio.current_thread_event_loop()
	for q in qs {
		assert(q != nil && q._state != .Idle, "dns.wait called on nil or unstarted dns.Query")
		if !q._done {
			assert(q._loop == l, "dns.wait must be called on the same thread as dns.start")
		}
	}

	for {
		all_done := true
		for q in qs {
			if !q._done {
				all_done = false
				break
			}
		}
		if all_done {
			return
		}
		if err := nbio.tick(); err != nil {
			for q in qs {
				if !q._done && q.err == nil {
					q.err = err
				}
			}
			return
		}
	}
}

query_destroy :: proc(q: ^Query) {
	if q == nil {
		return
	}
	if !q._done {
		// Silently cancel without invoking user callback on destroy.
		q.cb = nil
		cancel(q)
	}
	if q._addrs_owned {
		delete(q.addrs, q._allocator)
		q.addrs = nil
		q._addrs_owned = false
	}
	q._loop = nil
}

/*
Blocking one-shot DNS resolution convenience wrapper.
Returns addresses interleaved IPv6/IPv4 per RFC 8305 Happy Eyeballs.
Caller must free the returned slice with `delete(addrs, allocator)`.
*/
@(require_results)
resolve :: proc(
	c:         ^Client,
	hostname:  string,
	pref      := Address_Preference.Any,
	allocator := context.allocator,
) -> (addrs: []net.Address, err: Error) {
	assert(c != nil)

	q: Query
	start(c, &q, hostname, pref, allocator = allocator)
	defer query_destroy(&q)

	wait(&q)
	err = q.err
	if err == nil {
		// Transfer slice ownership to caller.
		addrs = q.addrs
		q.addrs = nil
		q._addrs_owned = false
	}
	return addrs, err
}

// --- Internal execution & same-loop coalescing ---

_query_tick :: proc(op: ^nbio.Operation, q: ^Query) {
	q._op = nil
	if q._state != .Scheduled {
		return
	}

	c := q._client

	// Fast path: IP literal (including bracketed IPv6 like "[::1]").
	if lit_addrs, lit_err, is_lit := _try_resolve_ip_literal(q.hostname, q.pref, q._allocator); is_lit {
		_query_finish(q, lit_addrs, lit_err)
		return
	}

	norm_buf: [net.NAME_MAX]byte
	norm, ok := _normalize_hostname(q.hostname, &norm_buf)
	if !ok {
		_query_finish(q, nil, Lookup_Error.Invalid_Hostname)
		return
	}
	inflight_key := _Inflight_Key{loop = q._loop, hostname = norm}

	// Check shared cache and same-loop in-flight table under lock.
	cache_hit := false
	cached_addrs: []net.Address
	cached_err: Error
	joined_inflight := false
	inflight: ^_In_Flight
	alloc: runtime.Allocator

	sync.mutex_lock(&c._mutex)
	_ensure_ready_locked(c)
	alloc = c.allocator
	cached_addrs, cached_err, cache_hit = _cache_lookup_locked(c, norm, q.pref, q._allocator)

	if !cache_hit {
		if existing, found := c._inflight[inflight_key]; found && (existing.pref == .Any || existing.pref == q.pref) {
			// Same event loop (same thread): append waiter in FIFO order.
			q._state       = .In_Flight
			q._inflight    = existing
			q._next_waiter = nil
			if existing.waiters_tail != nil {
				existing.waiters_tail._next_waiter = q
				existing.waiters_tail = q
			} else {
				existing.waiters_head = q
				existing.waiters_tail = q
			}
			joined_inflight = true
		} else if !found {
			if rerr := reserve(&c._inflight, len(c._inflight) + 1); rerr != nil {
				sync.mutex_unlock(&c._mutex)
				_query_finish(q, nil, rerr)
				return
			}
			inf, inf_err := new(_In_Flight, alloc)
			if inf_err != nil {
				sync.mutex_unlock(&c._mutex)
				_query_finish(q, nil, inf_err)
				return
			}
			key_copy, kerr := strings.clone(norm, alloc)
			if kerr != nil {
				free(inf, alloc)
				sync.mutex_unlock(&c._mutex)
				_query_finish(q, nil, kerr)
				return
			}
			inf.client       = c
			inf.key          = {loop = q._loop, hostname = key_copy}
			inf.pref         = q.pref
			inf.waiters_head = q
			inf.waiters_tail = q
			q._state         = .In_Flight
			q._inflight      = inf
			q._next_waiter   = nil
			c._inflight[inf.key] = inf
			inflight = inf
		}
	}
	sync.mutex_unlock(&c._mutex)

	if cache_hit {
		_debugf("[dns] cache hit %q pref=%v addrs=%d err=%v", norm, q.pref, len(cached_addrs), cached_err)
		_query_finish(q, cached_addrs, cached_err)
		return
	}
	if joined_inflight {
		_debugf("[dns] coalesced %q pref=%v", norm, q.pref)
		return
	}

	_debugf("[dns] resolve miss %q pref=%v", norm, q.pref)
	if inflight != nil {
		raw, rerr := _builtin_resolve(c, inflight.key.hostname, inflight.pref, alloc)
		_on_resolve_done(inflight, raw, rerr)
	} else {
		// Another incompatible preference was already in-flight on this loop; resolve directly.
		raw, rerr := _builtin_resolve(c, norm, q.pref, alloc)
		defer {
			delete(raw.ip6, alloc)
			delete(raw.ip4, alloc)
		}
		_store_raw_in_cache(c, norm, q.pref, raw, rerr)
		if rerr != nil {
			_query_finish(q, nil, rerr)
			return
		}
		addrs, aerr := _interleave_addresses(raw.ip6, raw.ip4, q._allocator)
		_query_finish(q, addrs, aerr)
	}
}

_on_resolve_done :: proc(inf: ^_In_Flight, raw: _Raw_Result, err: Error) {
	c := inf.client
	alloc := c.allocator

	sync.mutex_lock(&c._mutex)
	delete_key(&c._inflight, inf.key)
	sync.mutex_unlock(&c._mutex)

	_store_raw_in_cache(c, inf.key.hostname, inf.pref, raw, err)

	// Complete each waiter synchronously on this thread (the originating event loop).
	// Popping one-by-one ensures re-entrant `cancel()`/`query_destroy()` on later waiters
	// from inside an earlier waiter's callback cleanly unlinks them without double delivery.
	for inf.waiters_head != nil {
		w := inf.waiters_head
		inf.waiters_head = w._next_waiter
		if inf.waiters_head == nil {
			inf.waiters_tail = nil
		}
		w._next_waiter = nil
		w._inflight    = nil

		w_addrs: []net.Address
		w_err := err
		if w_err == nil {
			w_ip6 := raw.ip6 if (w.pref == .Any || w.pref == .IP6) else nil
			w_ip4 := raw.ip4 if (w.pref == .Any || w.pref == .IP4) else nil
			if len(w_ip6) == 0 && len(w_ip4) == 0 {
				w_err = Lookup_Error.No_Addresses
			} else {
				addrs, aerr := _interleave_addresses(w_ip6, w_ip4, w._allocator)
				if aerr != nil {
					w_err = aerr
				} else {
					w_addrs = addrs
				}
			}
		}

		_query_finish(w, w_addrs, w_err)
	}

	delete(raw.ip6, alloc)
	delete(raw.ip4, alloc)
	delete(inf.key.hostname, alloc)
	free(inf, alloc)
}

_query_finish :: proc(q: ^Query, addrs: []net.Address, err: Error) {
	if q._done {
		delete(addrs, q._allocator)
		return
	}
	q.addrs        = addrs
	q._addrs_owned = (err == nil)
	q.err          = err
	q._state       = .Done
	q._done        = true
	if q.cb != nil {
		q.cb(q, q.addrs, q.err)
	}
}

_unlink_waiter :: proc(inf: ^_In_Flight, target: ^Query) -> bool {
	prev: ^Query
	for w := inf.waiters_head; w != nil; w = w._next_waiter {
		if w == target {
			if prev != nil {
				prev._next_waiter = w._next_waiter
			} else {
				inf.waiters_head = w._next_waiter
			}
			if inf.waiters_tail == w {
				inf.waiters_tail = prev
			}
			w._next_waiter = nil
			return true
		}
		prev = w
	}
	return false
}
