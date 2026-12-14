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
DEFAULT_RESOLUTION_DELAY  :: 50 * time.Millisecond
DEFAULT_MAX_TTL           :: time.Hour
DEFAULT_NEGATIVE_TTL      :: 5 * time.Second
DEFAULT_MAX_CACHE_ENTRIES :: 1024

MAX_ADDRS :: #config(DNS_MAX_ADDRS, 8)
#assert(MAX_ADDRS >= 2, "DNS_MAX_ADDRS must be at least 2")

// Bounded inline address list returned by DNS lookups (up to `MAX_ADDRS` addresses,
// capped at `MAX_ADDRS / 2` per address family when resolving with `.Any`).
Addresses :: [dynamic; MAX_ADDRS]net.Address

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
	timeout:           time.Duration,
	// Maximum TTL cap in cache; <= 0 defaults to `DEFAULT_MAX_TTL`.
	max_ttl:           time.Duration,
	// Negative cache TTL for `Lookup_Error.No_Addresses`; 0 defaults to `DEFAULT_NEGATIVE_TTL`, < 0 disables.
	negative_ttl:      time.Duration,
	// Maximum cached hostnames (LRU eviction); <= 0 defaults to `DEFAULT_MAX_CACHE_ENTRIES`.
	max_cache_entries: int,
	// Disable caching completely.
	disable_cache:     bool,
	// Skip consulting the OS hosts file (`/etc/hosts` on Unix, `%WINDIR%\system32\drivers\etc\hosts` on Windows).
	ignore_hosts:      bool,
	// Optional custom DNS nameservers.
	// When non-empty, opts out of the OS resolver (`/etc/resolv.conf`, mDNS, Windows `DnsQueryEx`,
	// Android `android_res_nquery`) and uses the non-blocking wire resolver directly on all platforms.
	// The OS hosts file is still consulted unless `ignore_hosts` is set.
	// Backing slice must remain valid while the `Client` is in use.
	nameservers:       []net.Endpoint,
}

Query_Callback :: #type proc(q: ^Query, addrs: []net.Address, err: Error)

/*
Asynchronous DNS query handle.

A `Query` is single-threaded: `start`, `cancel`, `wait`, and `query_destroy` must all be
called on the same thread (its originating `nbio` event loop).
*/
Query :: struct {
	hostname:  string,
	pref:      Address_Preference,
	addrs:     Addresses, // Interleaved IPv6/IPv4 per RFC 8305.
	err:       Error,
	user_data: rawptr,
	cb:        Query_Callback,

	_loop:        ^nbio.Event_Loop,
	_op:          ^nbio.Operation, // Only non-nil when deferring a sync completion's callback to next_tick.
	_inflight:    ^_In_Flight,
	_next_waiter: ^Query,
	_done:        bool,
}

_Inflight_Key :: struct {
	loop:     ^nbio.Event_Loop,
	hostname: string,
	pref:     Address_Preference,
}

_In_Flight :: struct {
	client:    ^Client,           // Cleared to nil when detached/canceled or completed.
	allocator: runtime.Allocator, // Copied from Client so teardown never dereferences a destroyed Client.
	key:       _Inflight_Key,
	waiters:   ^Query,

	// Shared resolution state across all backends.
	deadline:  time.Time,
	timer_op:  ^nbio.Operation, // RFC 8305 50ms grace timer (wire/Android) or overall/grace timeout (Windows).
	raw:       _Raw_Result,
	alloc_err: runtime.Allocator_Error,
	pending:   u8,

	resolve:   _Resolve_State,
}

/*
Thread-safe, LRU + TTL-caching DNS client.

Zero-initialized `Client{}` is valid with default options; call `client_init` only when custom
options or a specific allocator are needed. Destroy with `destroy(&c)` (or `client_destroy(&c)`).
Do not copy once in use.
*/
Client :: struct {
	allocator:  runtime.Allocator,
	opts:       Options,
	_mutex:     sync.Mutex,
	_cache:     lru.Cache(_Cache_Key, _Cache_Entry),
	_inflight:  map[_Inflight_Key]^_In_Flight,
	_hosts:     _Hosts_Cache,
	_os_config: _OS_Config,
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

	alloc: runtime.Allocator
	orphaned: map[_Inflight_Key]^_In_Flight
	old_hosts: []net.DNS_Host_Entry
	old_os_cfg: _OS_Config

	sync.mutex_lock(&c._mutex)
	alloc = c.allocator
	if c._cache.capacity > 0 {
		lru.destroy(&c._cache, true)
	}
	orphaned = c._inflight
	c._inflight = {}
	for k, inf in orphaned {
		for w := inf.waiters; w != nil; {
			next := w._next_waiter
			w._next_waiter = nil
			w._inflight    = nil
			if !w._done {
				_debugf("[dns] client_destroy canceling orphaned in-flight query %q", k.hostname)
				w.err   = Lookup_Error.Canceled
				w._done = true
			}
			w = next
		}
		inf.waiters = nil
		inf.client  = nil
	}
	old_hosts   = c._hosts.entries
	c._hosts    = {}
	old_os_cfg  = c._os_config
	c._os_config = {}
	sync.mutex_unlock(&c._mutex)

	_hosts_free_entries(old_hosts, alloc)
	_os_config_destroy(&old_os_cfg, alloc)

	cur_loop := nbio.current_thread_event_loop()
	for _, inf in orphaned {
		if inf.key.loop == cur_loop && inf.pending > 0 {
			_inflight_cancel(inf)
		} else if inf.pending == 0 {
			ia := inf.allocator
			delete(inf.key.hostname, ia)
			free(inf, ia)
		}
	}
	delete(orphaned)

	c.opts = {}
	c.allocator = {}
}

/*
Starts an asynchronous DNS resolution query on the current thread's `nbio` event loop
using the caller-provided `q: ^Query`.

`q` must remain valid until it completes, is canceled, or is destroyed with `destroy(q)`
(or `query_destroy(q)`). `hostname` is consumed synchronously during `start` and does not
need to outlive the call unless the caller reads `q.hostname` later.

Work begins immediately (without an extra tick). If the query completes synchronously
(IP literal, cache hit, hosts-file hit, or synchronous OS hit) and `cb != nil`, `cb` is
deferred to the next event-loop tick so `start` never re-enters callbacks.
*/
start :: proc(
	c:         ^Client,
	q:         ^Query,
	hostname:  string,
	pref      := Address_Preference.Any,
	cb:        Query_Callback = nil,
	user_data: rawptr = nil,
) {
	assert(c != nil)
	assert(q != nil)

	// `cb` is installed only once `start` is done: the only query that can complete while
	// `start` is on the stack is `q` itself, so leaving `q.cb` nil keeps every synchronous
	// completion path from re-entering user code.
	q^ = Query{
		hostname  = hostname,
		pref      = pref,
		user_data = user_data,
	}
	defer _start_install_callback(q, cb)

	// Fast path: IP literal (including bracketed IPv6 like "[::1]").
	if lit_addrs, lit_err, is_lit := _try_resolve_ip_literal(hostname, pref); is_lit {
		_query_finish(q, lit_addrs, lit_err)
		return
	}

	norm_buf: [net.NAME_MAX]byte
	norm, ok := _normalize_hostname(hostname, &norm_buf)
	if !ok {
		_query_finish(q, {}, Lookup_Error.Invalid_Hostname)
		return
	}

	// Fast path: shared LRU cache lookup under brief lock (no event loop needed if cb == nil).
	sync.mutex_lock(&c._mutex)
	_ensure_ready_locked(c)
	cached_addrs, cached_err, cache_hit := _cache_lookup_locked(c, norm, pref)
	sync.mutex_unlock(&c._mutex)

	if cache_hit {
		_debugf("[dns] cache hit %q pref=%v addrs=%d err=%v", norm, pref, len(cached_addrs), cached_err)
		_query_finish(q, cached_addrs, cached_err)
		return
	}

	// Fast path: OS hosts file (0 `_In_Flight` allocations, 0 ticks when cb == nil).
	// On Windows with default OS resolution, `DnsQueryEx` consults the hosts file natively.
	if !c.opts.ignore_hosts && (ODIN_OS != .Windows || len(c.opts.nameservers) > 0) {
		if hosts_addrs, matched := _hosts_lookup(c, norm, pref); matched {
			_interleave_addresses_in_place(hosts_addrs[:])
			_query_finish(q, hosts_addrs, nil)
			return
		}
	}

	if err := nbio.ensure_thread_event_loop(); err != nil {
		_query_finish(q, {}, err)
		return
	}
	q._loop = nbio.current_thread_event_loop()

	// Join a same-loop in-flight resolution or register a new one. In-flight keys are per-loop
	// (and so per-thread), so no other thread can register this key since the cache miss; another
	// thread committing to the cache in that window only costs a redundant resolution.
	// An in-flight `.Any` resolution satisfies `.Any`, `.IP4`, and `.IP6`; otherwise match exact pref.
	key := _Inflight_Key{loop = q._loop, hostname = norm, pref = pref}

	sync.mutex_lock(&c._mutex)
	inf, joined := c._inflight[{loop = q._loop, hostname = norm, pref = .Any}]
	if !joined && pref != .Any {
		inf, joined = c._inflight[key]
	}
	err: Error
	if !joined {
		inf, err = _inflight_new_locked(c, key)
	}
	if err == nil {
		q._inflight    = inf
		q._next_waiter = inf.waiters
		inf.waiters    = q
	}
	sync.mutex_unlock(&c._mutex)

	switch {
	case err != nil:
		_query_finish(q, {}, err)
	case joined:
		_debugf("[dns] coalesced %q pref=%v", norm, pref)
	case:
		_debugf("[dns] resolve miss %q pref=%v", norm, pref)
		_resolve_start(inf)
	}
}

// Allocates and registers a new `_In_Flight` for `key` (cloning `key.hostname`). Caller holds `c._mutex`.
_inflight_new_locked :: proc(c: ^Client, key: _Inflight_Key) -> (inf: ^_In_Flight, err: runtime.Allocator_Error) {
	reserve(&c._inflight, len(c._inflight) + 1) or_return
	inf = new(_In_Flight, c.allocator) or_return
	inf.client    = c
	inf.allocator = c.allocator
	inf.key       = key
	inf.key.hostname, err = strings.clone(key.hostname, c.allocator)
	if err != nil {
		free(inf, c.allocator)
		return nil, err
	}
	c._inflight[inf.key] = inf
	return
}

// Installs `cb` at the end of `start`. If `q` already completed synchronously, its callback is
// deferred to the next tick so `start` never re-enters user code.
_start_install_callback :: proc(q: ^Query, cb: Query_Callback) {
	q.cb = cb
	if !q._done || cb == nil {
		return
	}
	if lerr := nbio.ensure_thread_event_loop(); lerr != nil {
		clear(&q.addrs)
		q.err = lerr
		cb(q, nil, lerr)
		return
	}
	q._loop = nbio.current_thread_event_loop()
	q._done = false
	q._op   = nbio.next_tick_poly(q, _deliver_sync_cb)
}

/*
Cancels an in-flight `Query`. Safe to call multiple times or after completion.
Must be called on the same thread as `start`.
*/
cancel :: proc(q: ^Query) {
	if q == nil || q._done || q._loop == nil {
		return
	}
	assert(
		q._loop == nbio.current_thread_event_loop(),
		"dns.cancel must be called on the same thread as dns.start",
	)

	if q._op != nil {
		nbio.remove(q._op)
		q._op = nil
		clear(&q.addrs)
	} else if inf := q._inflight; inf != nil {
		q._inflight = nil
		_unlink_waiter(inf, q)
		if inf.waiters == nil && inf.client != nil {
			c := inf.client
			sync.mutex_lock(&c._mutex)
			if cur, ok := c._inflight[inf.key]; ok && cur == inf {
				delete_key(&c._inflight, inf.key)
			}
			inf.client = nil
			sync.mutex_unlock(&c._mutex)
			_inflight_cancel(inf)
		}
	}

	q.err   = Lookup_Error.Canceled
	q._done = true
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
	assert(q != nil && (q._done || q._loop != nil), "dns.wait called on nil or unstarted dns.Query")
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
		assert(q != nil && (q._done || q._loop != nil), "dns.wait called on nil or unstarted dns.Query")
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
		if all_done || nbio.num_waiting() == 0 {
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
	clear(&q.addrs)
	q._loop = nil
}

/*
Blocking one-shot DNS resolution convenience wrapper.
Returns addresses interleaved IPv6/IPv4 per RFC 8305 Happy Eyeballs.
*/
@(require_results)
resolve :: proc(
	c:        ^Client,
	hostname: string,
	pref     := Address_Preference.Any,
) -> (addrs: Addresses, err: Error) {
	assert(c != nil)

	q: Query
	start(c, &q, hostname, pref)
	defer query_destroy(&q)

	wait(&q)
	if q.err == nil {
		addrs = q.addrs
	}
	return addrs, q.err
}

// --- Internal completion & waiter management ---

_inflight_begin :: proc(inf: ^_In_Flight, timeout: time.Duration) -> (want_ip6, want_ip4: bool) {
	inf.deadline = time.time_add(nbio.now(), timeout)
	want_ip6 = inf.key.pref == .Any || inf.key.pref == .IP6
	want_ip4 = inf.key.pref == .Any || inf.key.pref == .IP4
	// Start guard (+1) prevents synchronous sub-query completion from finishing `inf` before both start.
	inf.pending = 1
	if want_ip6 { inf.pending += 1 }
	if want_ip4 { inf.pending += 1 }
	return
}

_inflight_arm_grace_timer :: proc(
	inf:        ^_In_Flight,
	on_timeout: proc(op: ^nbio.Operation, inf: ^_In_Flight),
) {
	// RFC 8305 §3 Resolution Delay: once one family yields at least one address, wait at most
	// `DEFAULT_RESOLUTION_DELAY` (50ms) for the other family before canceling it and returning.
	// Replaces an already armed (overall) timer, but never extends past `inf.deadline`.
	if inf.pending != 1 || inf.client == nil || len(inf.raw.addrs) == 0 {
		return
	}
	if time.diff(nbio.now(), inf.deadline) <= DEFAULT_RESOLUTION_DELAY {
		return
	}
	if inf.timer_op != nil {
		nbio.remove(inf.timer_op)
	}
	inf.timer_op = nbio.timeout_poly(DEFAULT_RESOLUTION_DELAY, inf, on_timeout)
}

_inflight_cancel :: proc(inf: ^_In_Flight) {
	if inf.timer_op != nil {
		nbio.remove(inf.timer_op)
		inf.timer_op = nil
	}
	_resolve_cancel(inf)
}

_inflight_finish :: proc(inf: ^_In_Flight) {
	if inf.timer_op != nil {
		nbio.remove(inf.timer_op)
		inf.timer_op = nil
	}
	if inf.client == nil {
		_on_resolve_done(inf, Lookup_Error.Canceled)
		return
	}
	if inf.alloc_err != nil {
		_on_resolve_done(inf, inf.alloc_err)
		return
	}

	err := _finalize_raw_result(inf.key.pref, &inf.raw)
	if err != nil {
		clear(&inf.raw.addrs)
	}
	_on_resolve_done(inf, err)
}

_on_resolve_done :: proc(inf: ^_In_Flight, err: Error) {
	alloc := inf.allocator
	c := inf.client

	if c == nil {
		// All waiters were canceled or Client was destroyed while this resolution was in flight.
		delete(inf.key.hostname, alloc)
		free(inf, alloc)
		return
	}

	if err == nil {
		_interleave_addresses_in_place(inf.raw.addrs[:])
	}

	// Prepare cache key outside `c._mutex`, then remove from `_inflight` and commit cache
	// in a single brief lock acquisition.
	prep := _cache_prepare_put(c, inf.key.hostname, inf.key.pref, &inf.raw, err, alloc)

	sync.mutex_lock(&c._mutex)
	if cur, ok := c._inflight[inf.key]; ok && cur == inf {
		delete_key(&c._inflight, inf.key)
	}
	inf.client = nil
	_cache_commit_locked(c, &prep)
	sync.mutex_unlock(&c._mutex)

	_cache_free_prepared(&prep, alloc)

	// Complete each waiter synchronously on this thread (the originating event loop).
	// Popping one-by-one ensures re-entrant `cancel()`/`query_destroy()` on later waiters
	// from inside an earlier waiter's callback cleanly unlinks them without double delivery.
	for inf.waiters != nil {
		w := inf.waiters
		inf.waiters    = w._next_waiter
		w._next_waiter = nil
		w._inflight    = nil

		w_addrs: Addresses
		w_err := err
		if w_err == nil {
			w_addrs = _filter_addresses(inf.raw.addrs[:], w.pref)
			if len(w_addrs) == 0 {
				w_err = Lookup_Error.No_Addresses
			}
		}

		_query_finish(w, w_addrs, w_err)
	}

	delete(inf.key.hostname, alloc)
	free(inf, alloc)
}

_query_finish :: proc(q: ^Query, addrs: Addresses, err: Error) {
	if q._done {
		return
	}
	q.addrs = addrs
	q.err   = err
	q._done = true
	if q.cb != nil {
		q.cb(q, q.addrs[:], q.err)
	}
}

_deliver_sync_cb :: proc(_: ^nbio.Operation, q: ^Query) {
	q._op = nil
	if q._done {
		return
	}
	q._done = true
	if q.cb != nil {
		q.cb(q, q.addrs[:], q.err)
	}
}

_unlink_waiter :: proc(inf: ^_In_Flight, target: ^Query) {
	prev: ^Query
	for w := inf.waiters; w != nil; w = w._next_waiter {
		if w == target {
			if prev != nil {
				prev._next_waiter = w._next_waiter
			} else {
				inf.waiters = w._next_waiter
			}
			w._next_waiter = nil
			return
		}
		prev = w
	}
}
