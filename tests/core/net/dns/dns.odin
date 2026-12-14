package test_core_net_dns

import "core:mem"
import "core:nbio"
import "core:net"
import "core:net/dns"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(test)
test_zero_init_client_ip_literals_and_validation :: proc(t: ^testing.T) {
	// Zero-initialized Client works directly without calling client_init.
	c: dns.Client
	defer dns.destroy(&c)

	a4, e4 := dns.resolve(&c, "127.0.0.1")
	testing.expect_value(t, e4, nil)
	defer delete(a4)
	testing.expect_value(t, len(a4), 1)
	testing.expect_value(t, a4[0], net.Address(net.IP4_Loopback))

	a6, e6 := dns.resolve(&c, "[::1]")
	testing.expect_value(t, e6, nil)
	defer delete(a6)
	testing.expect_value(t, len(a6), 1)
	testing.expect_value(t, a6[0], net.Address(net.IP6_Loopback))

	// Preference mismatch returns No_Addresses.
	_, em := dns.resolve(&c, "127.0.0.1", .IP6)
	testing.expect_value(t, em, dns.Error(dns.Lookup_Error.No_Addresses))

	// Invalid IP/hostname forms are rejected without hitting network.
	for bad in ([?]string{"[127.0.0.1]", "127.0.0.1.", "127.0.0.1:8080", "[::1]:8080", ""}) {
		_, ebad := dns.resolve(&c, bad)
		testing.expect_value(t, ebad, dns.Error(dns.Lookup_Error.Invalid_Hostname))
	}
}

@(test)
test_interleaving_cache_normalization_and_lru_eviction :: proc(t: ^testing.T) {
	ip6_2 := net.IP6_Address{0, 0, 0, 0, 0, 0, 0, 2}
	raw := dns._Raw_Result{
		addrs = {net.IP6_Loopback, ip6_2, net.IP4_Loopback},
		ttl   = 60 * time.Second,
	}

	c: dns.Client
	dns.client_init(&c, {max_cache_entries = 2})
	defer dns.destroy(&c)

	// 1. Seed "a.example" and resolve via unnormalized "A.Example." -> verifies normalization + RFC 8305 interleaving.
	dns._store_raw_in_cache(&c, "a.example", .Any, raw, nil)

	r1, e1 := dns.resolve(&c, "A.Example.")
	testing.expect_value(t, e1, nil)
	defer delete(r1)
	testing.expect_value(t, len(r1), 3)
	if len(r1) == 3 {
		testing.expect_value(t, r1[0], net.Address(net.IP6_Loopback))
		testing.expect_value(t, r1[1], net.Address(net.IP4_Loopback))
		testing.expect_value(t, r1[2], net.Address(ip6_2))
	}

	// 2. Seed "b.example" -> Cache: [b, a].
	dns._store_raw_in_cache(&c, "b.example", .Any, raw, nil)

	// 3. Touch "a.example" -> moves a to MRU. Cache: [a, b].
	r2, e2 := dns.resolve(&c, "a.example")
	testing.expect_value(t, e2, nil)
	defer delete(r2)

	// 4. Seed "c.example" -> evicts LRU "b.example". Cache: [c, a].
	dns._store_raw_in_cache(&c, "c.example", .Any, raw, nil)

	a_addrs, a_err, a_hit := dns._cache_lookup(&c, "a.example", .Any, context.allocator)
	testing.expect(t, a_hit)
	testing.expect_value(t, a_err, nil)
	delete(a_addrs)

	_, _, b_hit := dns._cache_lookup(&c, "b.example", .Any, context.allocator)
	testing.expect(t, !b_hit)

	c_addrs, c_err, c_hit := dns._cache_lookup(&c, "c.example", .Any, context.allocator)
	testing.expect(t, c_hit)
	testing.expect_value(t, c_err, nil)
	delete(c_addrs)

	// 5. Evict and clear.
	dns.cache_evict(&c, "A.Example.")
	_, _, a_after_evict := dns._cache_lookup(&c, "a.example", .Any, context.allocator)
	testing.expect(t, !a_after_evict)

	dns.cache_clear(&c)
	_, _, c_after_clear := dns._cache_lookup(&c, "c.example", .Any, context.allocator)
	testing.expect(t, !c_after_clear)
}

@(test)
test_cache_shared_across_preferences_and_min_ttl :: proc(t: ^testing.T) {
	c: dns.Client
	defer dns.destroy(&c)

	// 1. `.Any` caches both IPv6 and IPv4 -> `.IP4` and `.IP6` hit the `.Any` cache entry.
	dual := dns._Raw_Result{
		addrs = {net.IP6_Loopback, net.IP4_Address{127, 0, 0, 2}},
		ttl   = 60 * time.Second,
	}
	dns._store_raw_in_cache(&c, "dual.example", .Any, dual, nil)

	a_any, e_any := dns.resolve(&c, "dual.example", .Any)
	testing.expect_value(t, e_any, nil)
	defer delete(a_any)
	testing.expect_value(t, len(a_any), 2)

	a4, e4 := dns.resolve(&c, "dual.example", .IP4)
	testing.expect_value(t, e4, nil)
	defer delete(a4)
	testing.expect_value(t, len(a4), 1)
	testing.expect_value(t, a4[0], net.Address(net.IP4_Address{127, 0, 0, 2}))

	a6, e6 := dns.resolve(&c, "dual.example", .IP6)
	testing.expect_value(t, e6, nil)
	defer delete(a6)
	testing.expect_value(t, len(a6), 1)
	testing.expect_value(t, a6[0], net.Address(net.IP6_Loopback))

	// 2. Independent `.IP4` and `.IP6` entries do not clobber each other, and `cache_evict` removes all prefs.
	dns._store_raw_in_cache(&c, "split.example", .IP4, {addrs = {net.IP4_Loopback}, ttl = 60 * time.Second}, nil)
	dns._store_raw_in_cache(&c, "split.example", .IP6, {addrs = {net.IP6_Loopback}, ttl = 60 * time.Second}, nil)

	s4, es4, hs4 := dns._cache_lookup(&c, "split.example", .IP4, context.allocator)
	testing.expect(t, hs4)
	testing.expect_value(t, es4, nil)
	delete(s4)

	s6, es6, hs6 := dns._cache_lookup(&c, "split.example", .IP6, context.allocator)
	testing.expect(t, hs6)
	testing.expect_value(t, es6, nil)
	delete(s6)

	dns.cache_evict(&c, "SPLIT.EXAMPLE.")
	_, _, hs4_after := dns._cache_lookup(&c, "split.example", .IP4, context.allocator)
	_, _, hs6_after := dns._cache_lookup(&c, "split.example", .IP6, context.allocator)
	testing.expect(t, !hs4_after)
	testing.expect(t, !hs6_after)

	// 3. IPv4-only host resolved via `.Any` caches empty AAAA -> repeat `.Any` hits cache
	//    and `.IP6` returns cached No_Addresses.
	dns._store_raw_in_cache(&c, "v4only.example", .Any, {addrs = {net.IP4_Loopback}, ttl = 60 * time.Second}, nil)

	v4, ev4 := dns.resolve(&c, "v4only.example", .Any)
	testing.expect_value(t, ev4, nil)
	defer delete(v4)
	testing.expect_value(t, len(v4), 1)

	_, ev6 := dns.resolve(&c, "v4only.example", .IP6)
	testing.expect_value(t, ev6, dns.Error(dns.Lookup_Error.No_Addresses))

	// 4. `_raw_set_sub` takes min TTL across families, ignores NODATA (0 added), and preserves 0 TTL.
	r_min: dns._Raw_Result
	dns._raw_set_sub(&r_min, .IP6, .None, 0, 1, 120 * time.Second)
	dns._raw_set_sub(&r_min, .IP4, .None, 1, 2, 30 * time.Second)
	testing.expect_value(t, r_min.ttl, 30 * time.Second)

	r_nodata: dns._Raw_Result
	dns._raw_set_sub(&r_nodata, .IP6, .None, 0, 0, 0)
	dns._raw_set_sub(&r_nodata, .IP4, .None, 0, 1, 45 * time.Second)
	testing.expect_value(t, r_nodata.ttl, 45 * time.Second)

	r_zero: dns._Raw_Result
	dns._raw_set_sub(&r_zero, .IP6, .None, 0, 1, 0)
	dns._raw_set_sub(&r_zero, .IP4, .None, 1, 2, 60 * time.Second)
	testing.expect_value(t, r_zero.ttl, time.Duration(0))
}

@(test)
test_ttl_expiry_zero_ttl_disable_cache_and_negative_ttl :: proc(t: ^testing.T) {
	raw_ok := dns._Raw_Result{
		addrs = {net.IP4_Loopback},
		ttl   = 60 * time.Second,
	}

	// 1. max_ttl clamps 60s TTL to 25ms and expires lazily on lookup.
	c_short: dns.Client
	dns.client_init(&c_short, {max_ttl = 25 * time.Millisecond})
	defer dns.destroy(&c_short)

	dns._store_raw_in_cache(&c_short, "short.example", .IP4, raw_ok, nil)
	r1, e1, h1 := dns._cache_lookup(&c_short, "short.example", .IP4, context.allocator)
	testing.expect(t, h1)
	testing.expect_value(t, e1, nil)
	delete(r1)

	time.sleep(40 * time.Millisecond)

	_, _, h2 := dns._cache_lookup(&c_short, "short.example", .IP4, context.allocator)
	testing.expect(t, !h2)

	// 2. RFC 1035: TTL == 0 must NOT be cached.
	c_main: dns.Client
	defer dns.destroy(&c_main)

	dns._store_raw_in_cache(&c_main, "zero-ttl.example", .IP4, {addrs = {net.IP4_Loopback}, ttl = 0}, nil)
	_, _, hz := dns._cache_lookup(&c_main, "zero-ttl.example", .IP4, context.allocator)
	testing.expect(t, !hz)

	// 3. disable_cache skips caching even with positive TTL.
	c_nocache: dns.Client
	dns.client_init(&c_nocache, {disable_cache = true})
	defer dns.destroy(&c_nocache)

	dns._store_raw_in_cache(&c_nocache, "nocache.example", .IP4, raw_ok, nil)
	_, _, hnc := dns._cache_lookup(&c_nocache, "nocache.example", .IP4, context.allocator)
	testing.expect(t, !hnc)

	// 4. Default negative caching (DEFAULT_NEGATIVE_TTL) caches No_Addresses...
	dns._store_raw_in_cache(&c_main, "nxdomain.example", .IP4, {}, dns.Lookup_Error.No_Addresses)
	_, en := dns.resolve(&c_main, "nxdomain.example", .IP4)
	testing.expect_value(t, en, dns.Error(dns.Lookup_Error.No_Addresses))

	// ...and negative_ttl < 0 disables negative caching.
	c_noneg: dns.Client
	dns.client_init(&c_noneg, {negative_ttl = -1})
	defer dns.destroy(&c_noneg)

	dns._store_raw_in_cache(&c_noneg, "nxdomain-nocache.example", .IP4, {}, dns.Lookup_Error.No_Addresses)
	_, _, hnn := dns._cache_lookup(&c_noneg, "nxdomain-nocache.example", .IP4, context.allocator)
	testing.expect(t, !hnn)

	// 5. Transient errors (Server_Error, Timeout, Connection_Error) are NEVER negatively cached.
	for terr in ([?]dns.Error{
		dns.Lookup_Error.Server_Error,
		dns.Lookup_Error.Timeout,
		dns.Lookup_Error.Connection_Error,
	}) {
		dns._store_raw_in_cache(&c_main, "transient.example", .IP4, {}, terr)
		_, _, ht := dns._cache_lookup(&c_main, "transient.example", .IP4, context.allocator)
		testing.expect(t, !ht)
	}
}

@(test)
test_start_wait_all_cancel_and_event_loop_control :: proc(t: ^testing.T) {
	c: dns.Client
	defer dns.destroy(&c)

	dns._store_raw_in_cache(&c, "cached-a.example", .IP4, {addrs = {net.IP4_Loopback}, ttl = 60 * time.Second}, nil)
	dns._store_raw_in_cache(&c, "cached-b.example", .IP6, {addrs = {net.IP6_Loopback}, ttl = 60 * time.Second}, nil)

	Check :: struct {
		c:  ^dns.Client,
		ok: bool,
	}
	chk := Check{c = &c}

	// Run on a dedicated fresh thread so event-loop lifecycle assertions start clean.
	th := thread.create_and_start_with_poly_data(&chk, proc(ch: ^Check) {
		if nbio.current_thread_event_loop() != nil { return }

		// 1. `start` + `wait` (wait_one & wait_all) + `cancel` ensures the thread's loop once and keeps it warm.
		q1, q2, q_cancel: dns.Query
		dns.start(ch.c, &q1, "cached-a.example", .IP4)
		defer dns.destroy(&q1)
		dns.start(ch.c, &q2, "cached-b.example", .IP6)
		defer dns.destroy(&q2)
		dns.start(ch.c, &q_cancel, "canceled.example", .IP4)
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
test_multithreaded_shared_client_and_per_thread_allocator :: proc(t: ^testing.T) {
	c: dns.Client
	defer dns.destroy(&c)

	dns._store_raw_in_cache(&c, "shared.example", .Any, {
		addrs = {net.IP6_Loopback, net.IP4_Loopback},
		ttl   = 60 * time.Second,
	}, nil)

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
			arena_buf: [2048]byte
			arena: mem.Arena
			mem.arena_init(&arena, arena_buf[:])
			arena_alloc := mem.arena_allocator(&arena)

			sync.barrier_wait(w.barrier)

			q: dns.Query
			dns.start(w.c, &q, "shared.example", allocator = arena_alloc)
			defer dns.destroy(&q)
			dns.wait(&q)
			if q.err != nil || len(q.addrs) != 2 {
				return
			}

			for _ in 0 ..< 16 {
				addrs, err := dns.resolve(w.c, "shared.example", allocator = arena_alloc)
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
