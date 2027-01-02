#+vet explicit-allocators
#+build !js
package nbio_tls

import "base:runtime"

import "core:log"
import "core:nbio"
import "core:net"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

TLS_DEBUG :: #config(TLS_DEBUG, false)

@(disabled=!TLS_DEBUG)
_debugf :: proc(format: string, args: ..any, location := #caller_location) {
	log.debugf(format, ..args, location = location)
}

DEFAULT_CLOSE_TIMEOUT :: 100 * time.Millisecond

TLS_Error :: enum {
	None,
	No_Provider,
	Invalid_Hostname,
	Handshake_Failed,
	Handshake_Timeout,
	Certificate_Invalid,
	Certificate_Expired,
	Certificate_Unknown_CA,
	Certificate_Hostname_Mismatch,
	Protocol_Version,
	Alert_Fatal,
	Close_Notify,
	Timeout,
	Closed,
	Canceled,
	Unsupported,
	Backend_Error,
}

Error :: union #shared_nil {
	TLS_Error,
	net.TCP_Send_Error,
	net.TCP_Recv_Error,
	runtime.Allocator_Error,
}

Callback    :: #type proc(conn: ^Connection, err: Error, user_data: rawptr)
IO_Callback :: #type proc(conn: ^Connection, n: int, err: Error, user_data: rawptr)

Provider_VTable :: struct {
	provider_destroy:   proc(ctx: rawptr),

	connection_init:    proc(conn: ^Connection, hostname: string) -> Error,
	connection_destroy: proc(conn: ^Connection),
	handshake:          proc(conn: ^Connection, cb: Callback, user_data: rawptr, timeout: time.Duration),
	send:               proc(conn: ^Connection, bufs: [][]byte, cb: IO_Callback, user_data: rawptr, timeout: time.Duration),
	recv:               proc(conn: ^Connection, buf: []byte, cb: IO_Callback, user_data: rawptr, timeout: time.Duration),
	close:              proc(conn: ^Connection, cb: Callback, user_data: rawptr, timeout: time.Duration),

	// Optional (nil is a no-op): cancels all in-flight async operations on `conn`,
	// completing their callbacks with `TLS_Error.Canceled`.
	cancel:             proc(conn: ^Connection),

	// Optional (nil if unsupported): zero-copy file TX when backend has kernel TLS (KTLS) active.
	// `nbytes` may be `nbio.SEND_ENTIRE_FILE` (-1). Loops until all requested bytes are sent
	// (or EOF / error / timeout / cancel).
	// Returns `TLS_Error.Unsupported` when KTLS TX offload is not active on `conn`.
	sendfile:           proc(conn: ^Connection, file: nbio.Handle, offset: int, nbytes: int, cb: IO_Callback, user_data: rawptr, timeout: time.Duration),

	// Optional (nil if unsupported): returns the ALPN protocol negotiated during handshake
	// (e.g. `"h2"`, `"http/1.1"`), or `""` if none was negotiated. The returned string is
	// valid until `conn` is destroyed.
	alpn_protocol:      proc(conn: ^Connection) -> string,
}

// Handle to a configured TLS backend. Safe to share across threads and connections;
// must outlive all `Connection` instances created from it. Destroy with `destroy(&p)`.
Provider :: struct {
	ctx:    rawptr,
	vtable: ^Provider_VTable,
}

// Per-socket TLS connection state bound to a single `nbio.Event_Loop`.
// May only be moved/copied by value while idle (no in-flight operations).
Connection :: struct {
	provider:  Provider,
	handle:    rawptr,
	socket:    nbio.TCP_Socket,
	allocator: runtime.Allocator,
}

destroy :: proc {
	provider_destroy,
	connection_destroy,
}

send :: proc {
	send_bytes,
	send_bufs,
}

// Releases resources associated with `p` and zeroes it.
provider_destroy :: proc(p: ^Provider) {
	if p == nil { return }
	if p.vtable != nil && p.vtable.provider_destroy != nil {
		p.vtable.provider_destroy(p.ctx)
	}
	p^ = {}
}

// Initializes `conn` for TLS over `socket` using `provider`.
// On success, `conn` takes exclusive ownership of `socket` (closed on `close` or `destroy`).
// `hostname` is the peer hostname or IP literal for client SNI / certificate verification
// (may be empty for server-side providers).
@(require_results)
connection_init :: proc(
	conn:      ^Connection,
	provider:  Provider,
	socket:    nbio.TCP_Socket,
	hostname:  string = "",
	allocator := context.allocator,
) -> Error {
	if conn == nil {
		return TLS_Error.Closed
	}
	if provider.vtable == nil || provider.vtable.connection_init == nil {
		conn^ = {}
		return TLS_Error.No_Provider
	}
	// Only reject embedded NUL here; empty hostnames are allowed for server-side
	// providers, while client providers enforce stricter rules via `_validate_client_hostname`.
	if strings.index_byte(hostname, 0) >= 0 {
		conn^ = {}
		return TLS_Error.Invalid_Hostname
	}
	conn^ = Connection{
		provider  = provider,
		socket    = socket,
		allocator = allocator,
	}
	if err := provider.vtable.connection_init(conn, hostname); err != nil {
		_debugf("[nbio/tls] connection_init(%q) failed: %v", hostname, err)
		conn^ = {}
		return err
	}
	_debugf("[nbio/tls] connection_init(%q) ok", hostname)
	return nil
}

// Releases resources associated with `conn`, closes `conn.socket` if still open, and zeroes `conn`.
connection_destroy :: proc(conn: ^Connection) {
	if conn == nil { return }
	if conn.provider.vtable != nil && conn.provider.vtable.connection_destroy != nil {
		conn.provider.vtable.connection_destroy(conn)
	}
	conn^ = {}
}

// Performs the TLS handshake asynchronously and invokes `cb` upon completion.
handshake :: proc(
	conn:      ^Connection,
	cb:        Callback,
	user_data: rawptr = nil,
	timeout:   time.Duration = nbio.NO_TIMEOUT,
) {
	assert(conn != nil && conn.provider.vtable != nil && conn.provider.vtable.handshake != nil)
	conn.provider.vtable.handshake(conn, cb, user_data, timeout)
}

// Encrypts and sends `buf` asynchronously. `buf` must remain valid until `cb` fires.
// A timeout or cancel mid-record marks the TX stream unusable (`TLS_Error.Closed` on subsequent sends).
send_bytes :: proc(
	conn:      ^Connection,
	buf:       []byte,
	cb:        IO_Callback,
	user_data: rawptr = nil,
	timeout:   time.Duration = nbio.NO_TIMEOUT,
) {
	bufs := [1][]byte{buf}
	send_bufs(conn, bufs[:], cb, user_data, timeout)
}

// Encrypts and sends scatter/gather `bufs` asynchronously.
// The outer `[][]byte` slice descriptor is copied internally, so callers may pass stack-allocated
// slice literals; the underlying byte buffers must remain valid until `cb` fires.
// A timeout or cancel mid-record marks the TX stream unusable (`TLS_Error.Closed` on subsequent sends).
send_bufs :: proc(
	conn:      ^Connection,
	bufs:      [][]byte,
	cb:        IO_Callback,
	user_data: rawptr = nil,
	timeout:   time.Duration = nbio.NO_TIMEOUT,
) {
	assert(conn != nil && conn.provider.vtable != nil && conn.provider.vtable.send != nil)
	conn.provider.vtable.send(conn, bufs, cb, user_data, timeout)
}

// Receives and decrypts plaintext into `buf` asynchronously. `buf` must remain valid until `cb` fires.
// Distinguishes an authenticated TLS `close_notify` (`TLS_Error.Close_Notify`) from an
// unauthenticated TCP EOF / truncation (`TLS_Error.Closed`). A `recv` timeout is non-fatal
// when no ciphertext was lost.
recv :: proc(
	conn:      ^Connection,
	buf:       []byte,
	cb:        IO_Callback,
	user_data: rawptr = nil,
	timeout:   time.Duration = nbio.NO_TIMEOUT,
) {
	assert(conn != nil && conn.provider.vtable != nil && conn.provider.vtable.recv != nil)
	conn.provider.vtable.recv(conn, buf, cb, user_data, timeout)
}

// Initiates a graceful TLS shutdown (`close_notify`), closes `conn.socket`, and invokes `cb` if non-nil.
close :: proc(
	conn:      ^Connection,
	cb:        Callback = nil,
	user_data: rawptr = nil,
	timeout:   time.Duration = DEFAULT_CLOSE_TIMEOUT,
) {
	assert(conn != nil && conn.provider.vtable != nil && conn.provider.vtable.close != nil)
	conn.provider.vtable.close(conn, cb, user_data, timeout)
}

// Cancels all in-flight operations on `conn`, completing their callbacks with `TLS_Error.Canceled`.
cancel :: proc(conn: ^Connection) {
	if conn == nil || conn.provider.vtable == nil || conn.provider.vtable.cancel == nil {
		return
	}
	conn.provider.vtable.cancel(conn)
}

_Sendfile_Err_Args :: struct {
	conn: ^Connection,
	cb:   IO_Callback,
	ud:   rawptr,
	err:  TLS_Error,
}

// Suppresses the deferred error callback if `conn` was destroyed before the tick ran.
_on_sendfile_err_tick :: proc(_: ^nbio.Operation, args: _Sendfile_Err_Args) {
	if args.conn != nil && args.conn.handle != nil && args.cb != nil {
		args.cb(args.conn, 0, args.err, args.ud)
	}
}

// Delivers `sendfile` dispatch/validation errors asynchronously via `nbio.next_tick_poly`
// to preserve the non-reentrant callback contract even when `vtable.sendfile == nil`.
_defer_sendfile_err :: proc(conn: ^Connection, cb: IO_Callback, user_data: rawptr, err: TLS_Error) {
	if cb == nil { return }
	if nbio.current_thread_event_loop() != nil {
		args := _Sendfile_Err_Args{conn = conn, cb = cb, ud = user_data, err = err}
		nbio.next_tick_poly(args, _on_sendfile_err_tick)
		return
	}
	cb(conn, 0, err, user_data)
}

// Zero-copy file transmission when the provider supports kernel TLS (KTLS) TX offload.
// `nbytes` may be `nbio.SEND_ENTIRE_FILE` (-1), looping until all requested bytes are sent
// (or EOF, error, timeout, or cancel). Completes with `TLS_Error.Unsupported` when unavailable.
sendfile :: proc(
	conn:      ^Connection,
	file:      nbio.Handle,
	cb:        IO_Callback,
	user_data: rawptr = nil,
	offset:    int = 0,
	nbytes:    int = nbio.SEND_ENTIRE_FILE,
	timeout:   time.Duration = nbio.NO_TIMEOUT,
) {
	assert(conn != nil && conn.provider.vtable != nil)
	if conn.provider.vtable.sendfile == nil {
		_defer_sendfile_err(conn, cb, user_data, .Unsupported)
		return
	}
	if offset < 0 || (nbytes < 0 && nbytes != nbio.SEND_ENTIRE_FILE) {
		_defer_sendfile_err(conn, cb, user_data, .Backend_Error)
		return
	}
	conn.provider.vtable.sendfile(conn, file, offset, nbytes, cb, user_data, timeout)
}

// Returns the ALPN protocol negotiated during handshake (e.g. `"h2"`, `"http/1.1"`),
// or `""` if none was negotiated. The returned string is valid until `conn` is destroyed.
@(require_results)
alpn_protocol :: proc(conn: ^Connection) -> string {
	if conn == nil || conn.provider.vtable == nil || conn.provider.vtable.alpn_protocol == nil {
		return ""
	}
	return conn.provider.vtable.alpn_protocol(conn)
}

// --- Shared internal helpers for providers ---
// Reusable state-machine, scatter/gather, timeout, and error-mapping primitives shared
// by non-blocking `Provider_VTable` implementations (both built-in and external).

_Conn_Phase :: enum u8 {
	Init,          // Initialized; handshake not yet started.
	Handshaking,   // Initial TLS handshake in progress.
	Open,          // Handshake complete; full-duplex RX/TX allowed.
	Renegotiating, // Post-handshake renegotiation / TLS 1.3 key update.
	Closing,       // Graceful shutdown in flight (or draining canceled TX).
	Closed,        // Socket closed; no further I/O.
}

_Op_State :: enum u8 {
	Idle,
	Active,
	Done,
}

_Callback_Slot :: struct {
	state:    _Op_State,
	deadline: time.Time,
	cb:       Callback,
	ud:       rawptr,
	err:      Error,
}

_IO_Slot :: struct {
	state:    _Op_State,
	deadline: time.Time,
	cb:       IO_Callback,
	ud:       rawptr,
	n:        int,
	err:      Error,
}

// Validates a client TLS target hostname or IP literal.
// Returns `addr != nil` when `hostname` is an IPv4 or IPv6 literal.
_validate_client_hostname :: proc(hostname: string) -> (addr: net.Address, ok: bool) {
	if len(hostname) == 0 || !utf8.valid_string(hostname) {
		return nil, false
	}
	if strings.index_byte(hostname, 0) >= 0 || strings.index_byte(hostname, '[') >= 0 || strings.index_byte(hostname, ']') >= 0 {
		return nil, false
	}
	if strings.index_byte(hostname, ':') >= 0 {
		if ip6, ok6 := net.parse_ip6_address(hostname); ok6 {
			return ip6, true
		}
		// Reject unbracketed `host:port` strings (including `127.0.0.1:443`).
		return nil, false
	}
	if ip4, ok4 := net.parse_ip4_address(hostname); ok4 {
		return ip4, true
	}
	return nil, true
}

// Inline scatter/gather descriptor copy (3 inline slots, matching `core:nbio`'s `Bufs(3)`).
_BUF_LIST_INLINE :: 3

_Buf_List :: struct {
	inline_bufs: [_BUF_LIST_INLINE][]byte,
	heap_bufs:   [^][]byte,
	count:       int,
}

_buf_list_init :: proc(dst: ^_Buf_List, bufs: [][]byte, allocator: runtime.Allocator) -> runtime.Allocator_Error {
	dst^ = {}
	if len(bufs) == 0 {
		return nil
	}
	if len(bufs) <= _BUF_LIST_INLINE {
		copy(dst.inline_bufs[:], bufs)
		dst.count = len(bufs)
		return nil
	}
	cloned, err := make([][]byte, len(bufs), allocator)
	if err != nil {
		return err
	}
	copy(cloned, bufs)
	dst.heap_bufs = raw_data(cloned)
	dst.count     = len(bufs)
	return nil
}

_buf_list_slice :: proc(bl: ^_Buf_List) -> [][]byte {
	if bl.heap_bufs != nil {
		return bl.heap_bufs[:bl.count]
	}
	return bl.inline_bufs[:bl.count]
}

_buf_list_destroy :: proc(bl: ^_Buf_List, allocator: runtime.Allocator) {
	if bl.heap_bufs != nil {
		delete(bl.heap_bufs[:bl.count], allocator)
	}
	bl^ = {}
}

// Closes `sock` via `nbio.close`, which handles active event loops (including Linux
// `epoll` cleanup) and falls back to synchronous close when no loop is active.
_close_socket :: proc(sock: nbio.TCP_Socket) {
	if sock != {} {
		nbio.close(sock)
	}
}

_apply_socket_timeout :: proc(sock: net.TCP_Socket, opt: net.Socket_Option, timeout: time.Duration) {
	if timeout > 0 {
		// Windows SO_RCVTIMEO/SO_SNDTIMEO uses millisecond precision where 0 means infinite.
		effective := timeout < time.Millisecond ? time.Millisecond : timeout
		_ = net.set_option(sock, opt, effective)
	} else {
		_ = net.set_option(sock, opt, time.Duration(0))
	}
}

_map_nbio_send_err :: proc(err: nbio.Send_Error, is_hs: bool) -> Error {
	#partial switch e in err {
	case net.TCP_Send_Error:
		if e == .Timeout           { return is_hs ? TLS_Error.Handshake_Timeout : TLS_Error.Timeout }
		if e == .Connection_Closed { return is_hs ? TLS_Error.Handshake_Failed : TLS_Error.Closed }
		return e
	}
	return is_hs ? TLS_Error.Handshake_Failed : TLS_Error.Backend_Error
}

_map_nbio_recv_err :: proc(err: nbio.Recv_Error, is_hs: bool) -> Error {
	#partial switch e in err {
	case net.TCP_Recv_Error:
		if e == .Timeout           { return is_hs ? TLS_Error.Handshake_Timeout : TLS_Error.Timeout }
		if e == .Connection_Closed { return is_hs ? TLS_Error.Handshake_Failed : TLS_Error.Closed }
		return e
	}
	return is_hs ? TLS_Error.Handshake_Failed : TLS_Error.Backend_Error
}

_deadline :: proc(timeout: time.Duration) -> time.Time {
	return timeout > 0 ? time.time_add(nbio.now(), timeout) : {}
}

_remaining_timeout :: proc(deadline: time.Time) -> (rem: time.Duration, expired: bool) {
	if deadline == {} {
		return nbio.NO_TIMEOUT, false
	}
	rem = time.diff(nbio.now(), deadline)
	if rem <= 0 {
		return 0, true
	}
	return rem, false
}
