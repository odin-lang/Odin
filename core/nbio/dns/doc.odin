/*
Non-blocking DNS resolution and Happy Eyeballs TCP dialing over `core:nbio`.

Behavior:
- IP literals: IPv4 and IPv6 literals (including bracketed IPv6 like `"[::1]"`) are returned
  directly without DNS lookup or caching.
- Caching and coalescing: lookups are cached on `Client` (LRU + TTL, including negative
  `No_Addresses` caching), and concurrent queries for the same hostname on the same event loop
  coalesce onto one resolution.
- Dual-stack resolution (RFC 8305): `.Any` queries AAAA and A concurrently and interleaves
  IPv6-first. Once one family returns addresses, the other is given at most
  `DEFAULT_RESOLUTION_DELAY` (50ms) before being canceled.
- Address cap: results are capped at `-define:DNS_MAX_ADDRS=8`; up to `MAX_ADDRS / 2` per
  family for `.Any`.
- Dial racing (RFC 8305): `dial` starts the first candidate immediately and launches subsequent
  candidates every `attempt_delay` (250ms default), or immediately on attempt failure. The first
  connected socket wins and all remaining attempts are canceled.

Lifetime and Threading:
- A zero-initialized `Client{}` is valid with default options; call `client_init` for custom
  `Options` or a custom allocator.
- `Client` is thread-safe, must not be copied once in use, and must outlive in-flight queries
  and dials started on it (`client_destroy` must not be called while queries or dials are still
  in flight; cancel/destroy or wait for them first).
- `Query` and `Dial` are single-threaded handles bound to the originating thread's `nbio` event
  loop (`start`, `wait`, `cancel`, and `destroy` must be called on that thread).
- Operations lazily ensure the current thread's `nbio` event loop; call
  `nbio.acquire_thread_event_loop` / `nbio.release_thread_event_loop` when explicit teardown is
  needed (e.g. short-lived worker threads).
- `dial` returns an `nbio`-associated non-blocking `nbio.TCP_Socket`; close it with
  `nbio.close`. `dial_destroy` cancels in-flight work and does not close an already-connected
  socket.

Overrides:
- `Options.nameservers`: bypasses the OS resolver on all platforms and uses the wire resolver
  directly.
- `Options.ignore_hosts`: skips the OS hosts file.

Backends:
- Windows: `DnsQueryEx`, used over the wire resolver to respect OS DNS features (VPN/NRPT
  split-DNS, mDNS, DoH, and the system cache).
- Android: `android_res_nquery`, used over the wire resolver because Android has no
  `/etc/resolv.conf` and routes DNS (including Private DNS and VPNs) through `netd`.
- Unix (Linux, macOS, FreeBSD, OpenBSD, NetBSD): UDP wire resolver (with TCP fallback on
  truncated responses) using `/etc/resolv.conf` and `/etc/hosts`. Note that `/etc/resolv.conf`
  `search`, `domain`, and `ndots` directives are not expanded (unlike Windows `DnsQueryEx`).
- Other non-JS targets: wire resolver when `Options.nameservers` is set.

Example:
	package main

	import "core:fmt"
	import "core:nbio"
	import "core:nbio/dns"

	main :: proc() {
		c: dns.Client
		defer dns.destroy(&c)

		// First resolves the hostname to addresses and then Happy Eyeballs races a connection.
		sock, ep, err := dns.dial(&c, "example.com", 443)
		if err != nil {
			fmt.eprintfln("dial failed: %v", err)
			return
		}
		defer nbio.close(sock)
		fmt.printfln("connected to %v", ep)

		// Just a DNS query for A/AAAA addresses (up to -define:DNS_MAX_ADDRS=8).
		q: dns.Query
		dns.start(&c, &q, "example.com")
		defer dns.destroy(&q)
		dns.wait(&q)
		if q.err == nil {
			fmt.println("addresses:", q.addrs[:])
		}
	}
*/
package dns
