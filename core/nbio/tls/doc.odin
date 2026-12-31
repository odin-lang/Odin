// Package `nbio/tls` defines a non-blocking TLS transport interface layered over
// `nbio.TCP_Socket`, designed as a single unified `Provider` interface suitable for
// both client and server TLS implementations.
//
// `core_tls_provider` is included out of the box and backed by `core:crypto/tls`.
// It delivers callbacks asynchronously via `nbio.next_tick_poly`, though its underlying
// `core:crypto/tls` syscalls remain blocking for now. `vendor:openssl` provides an
// optional fully non-blocking provider (`openssl.nbio_tls_provider`), and custom TLS
// backends can be plugged in by implementing `Provider_VTable`.
//
// Ownership, Concurrency, and Event-Loop Contract:
// - A `Provider` is safe to share concurrently across threads and connections once
//   created, and must outlive all `Connection` instances created from it.
// - A `Connection` is bound to a single thread / `nbio.Event_Loop` and must not be
//   accessed concurrently from multiple threads. It may only be moved/copied by value
//   while completely idle.
// - Providers expect the calling thread to have an acquired `nbio` event loop and
//   `socket` to be associated with `nbio`.
// - On success, `connection_init` takes exclusive ownership of `socket`: `close` (and
//   `connection_destroy` if `close` was not called) closes `conn.socket` and clears it
//   to `{}`. Callers must not perform raw socket I/O on or close `socket` directly
//   after a successful `connection_init`.
// - Providers deliver callbacks asynchronously without re-entering user callbacks
//   synchronously.
// - At most one in-flight `recv` and one in-flight `send`/`sendfile` per connection;
//   higher layers own send queuing).
package nbio_tls
