package test_core_nbio_dns

import "core:nbio"
import "core:net"
import "core:nbio/dns"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

_test_cache_store :: proc(
	c:        ^dns.Client,
	hostname: string,
	pref:     dns.Address_Preference,
	addrs:    []net.Address,
	ttl:      time.Duration,
	err:      dns.Error = nil,
) {
	raw := dns._Raw_Result{ttl = ttl}
	for a in addrs {
		append(&raw.addrs, a)
	}
	if err == nil {
		dns._interleave_addresses_in_place(raw.addrs[:])
	}

	sync.mutex_lock(&c._mutex)
	dns._ensure_ready_locked(c)
	alloc := c.allocator
	sync.mutex_unlock(&c._mutex)

	prep := dns._cache_prepare_put(c, hostname, pref, &raw, err, alloc)
	if len(prep.key.hostname) == 0 {
		return
	}

	sync.mutex_lock(&c._mutex)
	dns._cache_commit_locked(c, &prep)
	sync.mutex_unlock(&c._mutex)

	dns._cache_free_prepared(&prep, alloc)
}

_test_cache_lookup :: proc(
	c:        ^dns.Client,
	hostname: string,
	pref:     dns.Address_Preference,
) -> (addrs: dns.Addresses, err: dns.Error, hit: bool) {
	sync.mutex_lock(&c._mutex)
	defer sync.mutex_unlock(&c._mutex)
	return dns._cache_lookup_locked(c, hostname, pref)
}

@(test)
test_zero_init_client_ip_literals_and_validation :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	// Zero-initialized Client works directly without calling client_init.
	c: dns.Client
	defer dns.destroy(&c)

	a4, e4 := dns.resolve(&c, "127.0.0.1")
	testing.expect_value(t, e4, nil)
	testing.expect_value(t, len(a4), 1)
	testing.expect_value(t, a4[0], net.Address(net.IP4_Loopback))

	a6, e6 := dns.resolve(&c, "[::1]")
	testing.expect_value(t, e6, nil)
	testing.expect_value(t, len(a6), 1)
	testing.expect_value(t, a6[0], net.Address(net.IP6_Loopback))

	// Preference mismatch returns No_Addresses.
	_, em := dns.resolve(&c, "127.0.0.1", .IP6)
	testing.expect_value(t, em, dns.Error(dns.Lookup_Error.No_Addresses))

	// Invalid IP/hostname forms are rejected without hitting network.
	for bad in ([?]string{"[127.0.0.1]", "127.0.0.1.", "127.0.0.1:8080", "[::1]:8080", "[[::1]:80]", "[[::1]]", ""}) {
		_, ebad := dns.resolve(&c, bad)
		testing.expect_value(t, ebad, dns.Error(dns.Lookup_Error.Invalid_Hostname))
	}

	// 2- and 3-part all-numeric strings are not IPv4 literals (must not resolve via inet_aton shorthand).
	for shorthand in ([?]string{"100.200", "10.20.30"}) {
		_, _, is_lit := dns._try_resolve_ip_literal(shorthand, .Any)
		testing.expect(t, !is_lit)
	}

	// RFC 1035 §2.3.4: 253 presentation chars (255 wire octets) is the max; 254+ is Invalid_Hostname.
	long_254: [254]byte
	for i in 0 ..< len(long_254) {
		long_254[i] = '.' if (i > 0 && i % 64 == 63) else 'a'
	}
	_, elong := dns.resolve(&c, string(long_254[:]))
	testing.expect_value(t, elong, dns.Error(dns.Lookup_Error.Invalid_Hostname))
}

@(test)
test_interleaving_cache_normalization_and_lru_eviction :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	ip6_2 := net.IP6_Address{0, 0, 0, 0, 0, 0, 0, 2}
	raw_addrs := [?]net.Address{net.IP6_Loopback, ip6_2, net.IP4_Loopback}

	c: dns.Client
	dns.client_init(&c, {max_cache_entries = 2})
	defer dns.destroy(&c)

	// 1. Seed "a.example" and resolve via unnormalized "A.Example." -> verifies normalization + RFC 8305 interleaving.
	_test_cache_store(&c, "a.example", .Any, raw_addrs[:], 60 * time.Second)

	r1, e1 := dns.resolve(&c, "A.Example.")
	testing.expect_value(t, e1, nil)
	testing.expect_value(t, len(r1), 3)
	if len(r1) == 3 {
		testing.expect_value(t, r1[0], net.Address(net.IP6_Loopback))
		testing.expect_value(t, r1[1], net.Address(net.IP4_Loopback))
		testing.expect_value(t, r1[2], net.Address(ip6_2))
	}

	// 2. Seed "b.example" -> Cache: [b, a].
	_test_cache_store(&c, "b.example", .Any, raw_addrs[:], 60 * time.Second)

	// 3. Touch "a.example" -> moves a to MRU. Cache: [a, b].
	_, e2 := dns.resolve(&c, "a.example")
	testing.expect_value(t, e2, nil)

	// 4. Seed "c.example" -> evicts LRU "b.example". Cache: [c, a].
	_test_cache_store(&c, "c.example", .Any, raw_addrs[:], 60 * time.Second)

	_, a_err, a_hit := _test_cache_lookup(&c, "a.example", .Any)
	testing.expect(t, a_hit)
	testing.expect_value(t, a_err, nil)

	_, _, b_hit := _test_cache_lookup(&c, "b.example", .Any)
	testing.expect(t, !b_hit)

	_, c_err, c_hit := _test_cache_lookup(&c, "c.example", .Any)
	testing.expect(t, c_hit)
	testing.expect_value(t, c_err, nil)

	// 5. Evict and clear.
	dns.cache_evict(&c, "A.Example.")
	_, _, a_after_evict := _test_cache_lookup(&c, "a.example", .Any)
	testing.expect(t, !a_after_evict)

	dns.cache_clear(&c)
	_, _, c_after_clear := _test_cache_lookup(&c, "c.example", .Any)
	testing.expect(t, !c_after_clear)
}

@(test)
test_cache_shared_across_preferences_and_min_ttl :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	c: dns.Client
	defer dns.destroy(&c)

	// 1. `.Any` caches both IPv6 and IPv4 -> `.IP4` and `.IP6` hit the `.Any` cache entry.
	dual := [?]net.Address{net.IP6_Loopback, net.IP4_Address{127, 0, 0, 2}}
	_test_cache_store(&c, "dual.example", .Any, dual[:], 60 * time.Second)

	a_any, e_any := dns.resolve(&c, "dual.example", .Any)
	testing.expect_value(t, e_any, nil)
	testing.expect_value(t, len(a_any), 2)

	a4, e4 := dns.resolve(&c, "dual.example", .IP4)
	testing.expect_value(t, e4, nil)
	testing.expect_value(t, len(a4), 1)
	testing.expect_value(t, a4[0], net.Address(net.IP4_Address{127, 0, 0, 2}))

	a6, e6 := dns.resolve(&c, "dual.example", .IP6)
	testing.expect_value(t, e6, nil)
	testing.expect_value(t, len(a6), 1)
	testing.expect_value(t, a6[0], net.Address(net.IP6_Loopback))

	// 2. Independent `.IP4` and `.IP6` entries do not clobber each other, and `cache_evict` removes all prefs.
	_test_cache_store(&c, "split.example", .IP4, {net.IP4_Loopback}, 60 * time.Second)
	_test_cache_store(&c, "split.example", .IP6, {net.IP6_Loopback}, 60 * time.Second)

	_, es4, hs4 := _test_cache_lookup(&c, "split.example", .IP4)
	testing.expect(t, hs4)
	testing.expect_value(t, es4, nil)

	_, es6, hs6 := _test_cache_lookup(&c, "split.example", .IP6)
	testing.expect(t, hs6)
	testing.expect_value(t, es6, nil)

	dns.cache_evict(&c, "SPLIT.EXAMPLE.")
	_, _, hs4_after := _test_cache_lookup(&c, "split.example", .IP4)
	_, _, hs6_after := _test_cache_lookup(&c, "split.example", .IP6)
	testing.expect(t, !hs4_after)
	testing.expect(t, !hs6_after)

	// 3. `_raw_merge_ttl` takes min TTL across families, ignores NODATA (0 added), and preserves 0 TTL.
	r_min: dns._Raw_Result
	dns._raw_merge_ttl(&r_min, 0, 1, 120 * time.Second)
	dns._raw_merge_ttl(&r_min, 1, 2, 30 * time.Second)
	testing.expect_value(t, r_min.ttl, 30 * time.Second)

	r_nodata: dns._Raw_Result
	dns._raw_merge_ttl(&r_nodata, 0, 0, 0)
	dns._raw_merge_ttl(&r_nodata, 0, 1, 45 * time.Second)
	testing.expect_value(t, r_nodata.ttl, 45 * time.Second)

	r_zero: dns._Raw_Result
	dns._raw_merge_ttl(&r_zero, 0, 1, 0)
	dns._raw_merge_ttl(&r_zero, 1, 2, 60 * time.Second)
	testing.expect_value(t, r_zero.ttl, time.Duration(0))
}

@(test)
test_ttl_expiry_zero_ttl_disable_cache_and_negative_ttl :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	v4_ok := [?]net.Address{net.IP4_Loopback}

	// 1. max_ttl clamps 60s TTL to 25ms and expires lazily on lookup.
	c_short: dns.Client
	dns.client_init(&c_short, {max_ttl = 25 * time.Millisecond})
	defer dns.destroy(&c_short)

	_test_cache_store(&c_short, "short.example", .IP4, v4_ok[:], 60 * time.Second)
	_, e1, h1 := _test_cache_lookup(&c_short, "short.example", .IP4)
	testing.expect(t, h1)
	testing.expect_value(t, e1, nil)

	time.sleep(40 * time.Millisecond)

	_, _, h2 := _test_cache_lookup(&c_short, "short.example", .IP4)
	testing.expect(t, !h2)

	// 2. RFC 1035: TTL == 0 must NOT be cached.
	c_main: dns.Client
	defer dns.destroy(&c_main)

	_test_cache_store(&c_main, "zero-ttl.example", .IP4, v4_ok[:], 0)
	_, _, hz := _test_cache_lookup(&c_main, "zero-ttl.example", .IP4)
	testing.expect(t, !hz)

	// 3. disable_cache skips caching even with positive TTL.
	c_nocache: dns.Client
	dns.client_init(&c_nocache, {disable_cache = true})
	defer dns.destroy(&c_nocache)

	_test_cache_store(&c_nocache, "nocache.example", .IP4, v4_ok[:], 60 * time.Second)
	_, _, hnc := _test_cache_lookup(&c_nocache, "nocache.example", .IP4)
	testing.expect(t, !hnc)

	// 4. Default negative caching (DEFAULT_NEGATIVE_TTL) caches No_Addresses...
	_test_cache_store(&c_main, "nxdomain.example", .IP4, nil, 0, dns.Lookup_Error.No_Addresses)
	_, en := dns.resolve(&c_main, "nxdomain.example", .IP4)
	testing.expect_value(t, en, dns.Error(dns.Lookup_Error.No_Addresses))

	// ...and negative_ttl < 0 disables negative caching.
	c_noneg: dns.Client
	dns.client_init(&c_noneg, {negative_ttl = -1})
	defer dns.destroy(&c_noneg)

	_test_cache_store(&c_noneg, "nxdomain-nocache.example", .IP4, nil, 0, dns.Lookup_Error.No_Addresses)
	_, _, hnn := _test_cache_lookup(&c_noneg, "nxdomain-nocache.example", .IP4)
	testing.expect(t, !hnn)

	// 5. Transient errors (Server_Error, Timeout, Connection_Error) are NEVER negatively cached.
	for terr in ([?]dns.Error{
		dns.Lookup_Error.Server_Error,
		dns.Lookup_Error.Timeout,
		dns.Lookup_Error.Connection_Error,
	}) {
		_test_cache_store(&c_main, "transient.example", .IP4, nil, 0, terr)
		_, _, ht := _test_cache_lookup(&c_main, "transient.example", .IP4)
		testing.expect(t, !ht)
	}
}

@(test)
test_start_wait_all_cancel_and_event_loop_control :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	c: dns.Client
	defer dns.destroy(&c)

	_test_cache_store(&c, "cached-a.example", .IP4, {net.IP4_Loopback}, 60 * time.Second)
	_test_cache_store(&c, "cached-b.example", .IP6, {net.IP6_Loopback}, 60 * time.Second)

	Check :: struct {
		c:  ^dns.Client,
		ok: bool,
	}
	chk := Check{c = &c}

	// Run on a dedicated fresh thread so event-loop lifecycle assertions start clean.
	th := thread.create_and_start_with_poly_data(&chk, proc(ch: ^Check) {
		if nbio.current_thread_event_loop() != nil { return }

		// 1. `start` + `wait` (wait_one & wait_all) + `cancel` ensures the thread's loop once and keeps it warm.
		//    Using a deferred callback on an IP literal exercises async loop scheduling and cancel 100% offline.
		q1, q2, q_cancel: dns.Query
		dns.start(ch.c, &q1, "cached-a.example", .IP4)
		defer dns.destroy(&q1)
		dns.start(ch.c, &q2, "cached-b.example", .IP6)
		defer dns.destroy(&q2)
		dns.start(ch.c, &q_cancel, "127.0.0.1", .IP4, proc(_: ^dns.Query, _: []net.Address, _: dns.Error) {})
		defer dns.destroy(&q_cancel)
		dns.cancel(&q_cancel)

		dns.wait(&q1, &q2, &q_cancel)
		if q1.err != nil || len(q1.addrs) != 1 || q1.addrs[0] != net.IP4_Loopback { return }
		if q2.err != nil || len(q2.addrs) != 1 || q2.addrs[0] != net.IP6_Loopback { return }
		if q_cancel.err != dns.Lookup_Error.Canceled { return }
		if nbio.current_thread_event_loop() == nil { return }

		// Drain canceled background ops from `q_cancel` before tearing down the loop.
		if nbio.run() != nil { return }
		nbio.release_thread_event_loop()
		if nbio.current_thread_event_loop() != nil { return }

		// 2. Explicit acquire/release keeps full teardown control.
		if nbio.acquire_thread_event_loop() != nil { return }
		q3: dns.Query
		dns.start(ch.c, &q3, "127.0.0.1")
		dns.wait(&q3)
		eq3 := q3.err
		dns.destroy(&q3)
		if eq3 != nil { return }
		nbio.release_thread_event_loop()
		if nbio.current_thread_event_loop() != nil { return }

		ch.ok = true
	})
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, chk.ok, "expected async start/wait/cancel and event-loop lifecycle checks to pass")
}

@(test)
test_multithreaded_shared_client :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	c: dns.Client
	defer dns.destroy(&c)

	_test_cache_store(&c, "shared.example", .Any, {net.IP6_Loopback, net.IP4_Loopback}, 60 * time.Second)

	Worker :: struct {
		c:       ^dns.Client,
		barrier: ^sync.Barrier,
		ok:      bool,
	}

	barrier: sync.Barrier
	sync.barrier_init(&barrier, 4)

	workers: [4]Worker
	threads: [4]^thread.Thread
	for i in 0 ..< len(workers) {
		workers[i] = {c = &c, barrier = &barrier}
		threads[i] = thread.create_and_start_with_poly_data(&workers[i], proc(w: ^Worker) {
			sync.barrier_wait(w.barrier)

			q: dns.Query
			dns.start(w.c, &q, "shared.example")
			defer dns.destroy(&q)
			dns.wait(&q)
			if q.err != nil || len(q.addrs) != 2 {
				return
			}

			for _ in 0 ..< 16 {
				addrs, err := dns.resolve(w.c, "shared.example")
				if err != nil || len(addrs) != 2 {
					return
				}
			}
			w.ok = true
		})
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	for w in workers {
		testing.expect(t, w.ok, "expected worker DNS lookups to succeed")
	}
}

@(test)
test_sync_start_defers_cb_and_cancel :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	defer _ = nbio.run()

	c: dns.Client
	defer dns.destroy(&c)

	// 1. With cb == nil, IP literal completes synchronously in 0 ticks.
	q_sync: dns.Query
	dns.start(&c, &q_sync, "127.0.0.1")
	defer dns.destroy(&q_sync)
	testing.expect_value(t, q_sync.err, nil)
	testing.expect_value(t, len(q_sync.addrs), 1)
	testing.expect_value(t, nbio.num_waiting(), 0)

	// 2. With cb != nil, IP literal does NOT fire re-entrantly inside start(); delivers on next tick.
	Cb_State :: struct {
		called: int,
		err:    dns.Error,
		naddrs: int,
	}
	st1: Cb_State
	q_cb: dns.Query
	dns.start(&c, &q_cb, "127.0.0.1", .Any, proc(q: ^dns.Query, addrs: []net.Address, err: dns.Error) {
		st := (^Cb_State)(q.user_data)
		st.called += 1
		st.err     = err
		st.naddrs  = len(addrs)
	}, &st1)
	defer dns.destroy(&q_cb)
	testing.expect_value(t, st1.called, 0)
	dns.wait(&q_cb)
	testing.expect_value(t, st1.called, 1)
	testing.expect_value(t, st1.err, nil)
	testing.expect_value(t, st1.naddrs, 1)

	// 3. Canceling a deferred sync callback before next tick delivers Canceled with empty addrs.
	st2: Cb_State
	q_cancel: dns.Query
	dns.start(&c, &q_cancel, "127.0.0.1", .Any, proc(q: ^dns.Query, addrs: []net.Address, err: dns.Error) {
		st := (^Cb_State)(q.user_data)
		st.called += 1
		st.err     = err
		st.naddrs  = len(addrs)
	}, &st2)
	defer dns.destroy(&q_cancel)
	dns.cancel(&q_cancel)
	testing.expect_value(t, st2.called, 1)
	testing.expect_value(t, st2.err, dns.Error(dns.Lookup_Error.Canceled))
	testing.expect_value(t, st2.naddrs, 0)
}
