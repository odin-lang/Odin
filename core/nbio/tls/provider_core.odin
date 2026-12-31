#+vet explicit-allocators
#+build !js
package nbio_tls

import "base:runtime"

import "core:crypto/cert_store"
import crypto_tls "core:crypto/tls"
import "core:io"
import "core:nbio"
import "core:net"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

/*
Configuration for Odin's built-in `core:crypto/tls` provider.
*/
Core_TLS_Config :: struct {
	// Trusted root certificate store; nil uses the OS certificate store automatically.
	cert_store:           ^cert_store.Store,
	// Optional ALPN protocols advertised during handshake (e.g. {.Http_1_1}).
	alpn_protocols:       []crypto_tls.Alpn_Protocols,
	// Debugging / local self-signed servers only — disables certificate verification!
	unsafe_skip_verify:   bool,
	// Optional SSLKEYLOGFILE for decrypting traffic in Wireshark.
	unsafe_secret_logger: ^os.File,
}

_Core_Provider_Ctx :: struct {
	allocator:            runtime.Allocator,
	cert_store:           ^cert_store.Store,
	alpn_protocols:       []crypto_tls.Alpn_Protocols,
	unsafe_skip_verify:   bool,
	unsafe_secret_logger: ^os.File,
}

_Core_Ctrl_Slot :: struct {
	op_conn: ^Connection,
	cb:      Callback,
	ud:      rawptr,
	err:     Error,
}

_Core_IO_Slot :: struct {
	op_conn: ^Connection,
	cb:      IO_Callback,
	ud:      rawptr,
	n:       int,
	err:     Error,
}

_Core_Conn_State :: struct {
	sock:       crypto_tls.Socket,
	socket:     nbio.TCP_Socket,
	allocator:  runtime.Allocator,
	hostname:   string,
	handshaked: bool,
	destroyed:  bool,
	in_cb:      bool,
	defer_op:   ^nbio.Operation,
	ctrl:       _Core_Ctrl_Slot,
	rx:         _Core_IO_Slot,
	tx:         _Core_IO_Slot,
}

/*
Creates a TLS 1.3 `Provider` backed by `core:crypto/tls`.
Delivers callbacks asynchronously via `nbio.next_tick_poly`, though underlying
`core:crypto/tls` syscalls are currently blocking.
Destroy with `destroy(&p)` (or `provider_destroy(&p)`).
*/
@(require_results)
core_tls_provider :: proc(config: Core_TLS_Config = {}, allocator := context.allocator) -> (p: Provider, err: Error) {
	ctx := new(_Core_Provider_Ctx, allocator) or_return
	alpn: []crypto_tls.Alpn_Protocols
	if len(config.alpn_protocols) > 0 {
		a, aerr := slice.clone(config.alpn_protocols, allocator)
		if aerr != nil {
			free(ctx, allocator)
			return {}, aerr
		}
		alpn = a
	}

	ctx^ = _Core_Provider_Ctx{
		allocator            = allocator,
		cert_store           = config.cert_store,
		alpn_protocols       = alpn,
		unsafe_skip_verify   = config.unsafe_skip_verify,
		unsafe_secret_logger = config.unsafe_secret_logger,
	}

	return Provider{
		ctx    = ctx,
		vtable = &_CORE_TLS_VTABLE,
	}, nil
}

@(rodata)
_CORE_TLS_VTABLE := Provider_VTable{
	provider_destroy   = _core_provider_destroy,
	connection_init    = _core_connection_init,
	connection_destroy = _core_connection_destroy,
	handshake          = _core_handshake,
	send               = _core_send,
	recv               = _core_recv,
	close              = _core_close,
	cancel             = _core_cancel,
	sendfile           = _core_sendfile,
	alpn_protocol      = _core_alpn_protocol,
}

_core_provider_destroy :: proc(ctx_raw: rawptr) {
	if ctx_raw == nil { return }
	ctx := (^_Core_Provider_Ctx)(ctx_raw)
	delete(ctx.alpn_protocols, ctx.allocator)
	free(ctx, ctx.allocator)
}

// Blocking `core:crypto/tls` syscalls freeze `nbio.now()` for the duration of the call,
// so deadlines must use wall-clock `time.now()`. Switch to `nbio.now()` once
// `core:crypto/tls` becomes non-blocking.
_core_deadline :: proc(timeout: time.Duration) -> time.Time {
	return timeout > 0 ? time.time_add(time.now(), timeout) : {}
}

_core_remaining_timeout :: proc(deadline: time.Time) -> (rem: time.Duration, expired: bool) {
	if deadline == {} {
		return nbio.NO_TIMEOUT, false
	}
	rem = time.diff(time.now(), deadline)
	if rem <= 0 {
		return 0, true
	}
	return rem, false
}

_core_free_state :: proc(state: ^_Core_Conn_State) {
	alloc := state.allocator
	delete(state.hostname, alloc)
	free(state, alloc)
}

// `crypto_tls.close` is only valid after `client_handshake` succeeds and initializes
// `state.sock` (and its worker threads); otherwise close the raw TCP socket directly.
_core_close_socket :: proc(state: ^_Core_Conn_State, conn: ^Connection = nil, close_timeout: time.Duration = DEFAULT_CLOSE_TIMEOUT) {
	if state.socket != {} {
		if state.handshaked {
			wait_dur := close_timeout > 0 ? close_timeout : DEFAULT_CLOSE_TIMEOUT
			crypto_tls.close(&state.sock, wait_dur)
			state.handshaked = false
		} else {
			_close_socket(state.socket)
		}
		state.socket = {}
	}
	if conn != nil {
		conn.socket = {}
	}
}

_core_arm_defer :: proc(state: ^_Core_Conn_State) {
	if state.defer_op == nil && !state.destroyed {
		state.defer_op = nbio.next_tick_poly(state, _core_on_defer)
	}
}

_core_on_defer :: proc(_: ^nbio.Operation, state: ^_Core_Conn_State) {
	state.defer_op = nil
	if state.destroyed { return }

	// Pin `state` while user callbacks run; if a callback calls `connection_destroy`,
	// `_core_connection_destroy` marks `destroyed = true` and leaves freeing to this defer.
	state.in_cb = true
	defer {
		state.in_cb = false
		if state.destroyed {
			_core_free_state(state)
		}
	}

	// Copy and clear each slot before invoking so callbacks may safely start a new op,
	// and re-check `state.destroyed` before delivering subsequent slots.
	if state.ctrl.cb != nil {
		slot := state.ctrl
		state.ctrl = {}
		slot.cb(slot.op_conn, slot.err, slot.ud)
	}
	if !state.destroyed && state.rx.cb != nil {
		slot := state.rx
		state.rx = {}
		slot.cb(slot.op_conn, slot.n, slot.err, slot.ud)
	}
	if !state.destroyed && state.tx.cb != nil {
		slot := state.tx
		state.tx = {}
		slot.cb(slot.op_conn, slot.n, slot.err, slot.ud)
	}
}

_core_queue_ctrl :: proc(state: ^_Core_Conn_State, conn: ^Connection, cb: Callback, ud: rawptr, err: Error) {
	if cb == nil { return }
	state.ctrl = {op_conn = conn, cb = cb, ud = ud, err = err}
	_core_arm_defer(state)
}

_core_queue_io :: proc(state: ^_Core_Conn_State, slot: ^_Core_IO_Slot, conn: ^Connection, cb: IO_Callback, ud: rawptr, n: int, err: Error) {
	if cb == nil { return }
	slot^ = {op_conn = conn, cb = cb, ud = ud, n = n, err = err}
	_core_arm_defer(state)
}

_core_connection_init :: proc(conn: ^Connection, hostname: string) -> Error {
	if _, ok := _validate_client_hostname(hostname); !ok {
		return TLS_Error.Invalid_Hostname
	}
	state := new(_Core_Conn_State, conn.allocator) or_return
	cloned_host, herr := strings.clone(hostname, conn.allocator)
	if herr != nil {
		free(state, conn.allocator)
		return herr
	}
	// `core:crypto/tls` switches `conn.socket` to blocking mode and drives it from
	// dedicated worker threads; disassociate from `nbio` (critical on Linux `epoll`)
	// immediately upon taking ownership.
	if conn.socket != {} && nbio.backend() != .None {
		nbio.disassociate_socket(conn.socket)
	}
	state.socket    = conn.socket
	state.allocator = conn.allocator
	state.hostname  = cloned_host
	conn.handle     = state
	return nil
}

_core_connection_destroy :: proc(conn: ^Connection) {
	if conn.handle == nil { return }
	state := (^_Core_Conn_State)(conn.handle)
	conn.handle = nil
	state.destroyed = true

	if state.defer_op != nil {
		nbio.remove(state.defer_op)
		state.defer_op = nil
	}
	state.ctrl, state.rx, state.tx = {}, {}, {}
	_core_close_socket(state, conn)
	if !state.in_cb {
		_core_free_state(state)
	}
}

_core_cancel :: proc(conn: ^Connection) {
	if conn == nil || conn.handle == nil { return }
	state := (^_Core_Conn_State)(conn.handle)
	if state.defer_op == nil { return }
	if state.ctrl.cb != nil { state.ctrl.err = TLS_Error.Canceled }
	if state.rx.cb   != nil { state.rx.err   = TLS_Error.Canceled }
	if state.tx.cb   != nil { state.tx.err   = TLS_Error.Canceled }
}

_core_handshake :: proc(conn: ^Connection, cb: Callback, user_data: rawptr, timeout: time.Duration) {
	if conn.handle == nil || conn.socket == {} {
		if conn.handle != nil {
			_core_queue_ctrl((^_Core_Conn_State)(conn.handle), conn, cb, user_data, TLS_Error.Closed)
		} else if cb != nil {
			cb(conn, TLS_Error.Closed, user_data)
		}
		return
	}
	ctx   := (^_Core_Provider_Ctx)(conn.provider.ctx)
	state := (^_Core_Conn_State)(conn.handle)
	assert(!state.handshaked, "duplicate handshake on same TLS connection")

	deadline := _core_deadline(timeout)
	rem, expired := _core_remaining_timeout(deadline)
	if expired {
		_core_queue_ctrl(state, conn, cb, user_data, TLS_Error.Handshake_Timeout)
		return
	}

	_apply_socket_timeout(state.socket, .Receive_Timeout, rem)
	_apply_socket_timeout(state.socket, .Send_Timeout, rem)

	cerr := crypto_tls.client_handshake(
		socket               = &state.sock,
		net_socket           = state.socket,
		host_name            = state.hostname,
		store                = ctx.cert_store,
		alpn_protocols       = ctx.alpn_protocols,
		unsafe_skip_verify   = ctx.unsafe_skip_verify,
		unsafe_secret_logger = ctx.unsafe_secret_logger,
		allocator            = state.allocator,
	)

	if cerr != nil {
		err := _map_crypto_tls_error(cerr, is_handshake = true, has_timeout = deadline != {})
		_core_queue_ctrl(state, conn, cb, user_data, err)
		return
	}

	state.handshaked = true
	_core_queue_ctrl(state, conn, cb, user_data, nil)
}

_core_send :: proc(conn: ^Connection, bufs: [][]byte, cb: IO_Callback, user_data: rawptr, timeout: time.Duration) {
	if conn.handle == nil || conn.socket == {} {
		if conn.handle != nil {
			state := (^_Core_Conn_State)(conn.handle)
			_core_queue_io(state, &state.tx, conn, cb, user_data, 0, TLS_Error.Closed)
		} else if cb != nil {
			cb(conn, 0, TLS_Error.Closed, user_data)
		}
		return
	}
	state := (^_Core_Conn_State)(conn.handle)
	if !state.handshaked {
		_core_queue_io(state, &state.tx, conn, cb, user_data, 0, TLS_Error.Closed)
		return
	}

	deadline := _core_deadline(timeout)

	total_sent := 0
	for buf in bufs {
		if len(buf) == 0 { continue }
		rem, expired := _core_remaining_timeout(deadline)
		if expired {
			_core_queue_io(state, &state.tx, conn, cb, user_data, total_sent, TLS_Error.Timeout)
			return
		}
		_apply_socket_timeout(state.socket, .Send_Timeout, rem)

		n, cerr := crypto_tls.send(&state.sock, buf)
		total_sent += n
		if cerr != nil {
			_core_queue_io(state, &state.tx, conn, cb, user_data, total_sent, _map_crypto_tls_error(cerr, has_timeout = deadline != {}))
			return
		}
	}

	_core_queue_io(state, &state.tx, conn, cb, user_data, total_sent, nil)
}

_core_sendfile :: proc(conn: ^Connection, _: nbio.Handle, _, _: int, cb: IO_Callback, user_data: rawptr, _: time.Duration) {
	if conn.handle == nil {
		if cb != nil { cb(conn, 0, TLS_Error.Closed, user_data) }
		return
	}
	state := (^_Core_Conn_State)(conn.handle)
	_core_queue_io(state, &state.tx, conn, cb, user_data, 0, TLS_Error.Unsupported)
}

_core_recv :: proc(conn: ^Connection, buf: []byte, cb: IO_Callback, user_data: rawptr, timeout: time.Duration) {
	if conn.handle == nil || conn.socket == {} {
		if conn.handle != nil {
			state := (^_Core_Conn_State)(conn.handle)
			_core_queue_io(state, &state.rx, conn, cb, user_data, 0, TLS_Error.Closed)
		} else if cb != nil {
			cb(conn, 0, TLS_Error.Closed, user_data)
		}
		return
	}
	state := (^_Core_Conn_State)(conn.handle)
	if !state.handshaked {
		_core_queue_io(state, &state.rx, conn, cb, user_data, 0, TLS_Error.Closed)
		return
	}
	if len(buf) == 0 {
		_core_queue_io(state, &state.rx, conn, cb, user_data, 0, nil)
		return
	}

	deadline := _core_deadline(timeout)
	rem, expired := _core_remaining_timeout(deadline)
	if expired {
		_core_queue_io(state, &state.rx, conn, cb, user_data, 0, TLS_Error.Timeout)
		return
	}

	_apply_socket_timeout(state.socket, .Receive_Timeout, rem)

	n, cerr := crypto_tls.recv(&state.sock, buf)
	if cerr != nil {
		_core_queue_io(state, &state.rx, conn, cb, user_data, n, _map_crypto_tls_error(cerr, has_timeout = deadline != {}))
		return
	}

	_core_queue_io(state, &state.rx, conn, cb, user_data, n, nil)
}

_core_alpn_protocol :: proc(conn: ^Connection) -> string {
	if conn.handle == nil { return "" }
	state := (^_Core_Conn_State)(conn.handle)
	if !state.handshaked { return "" }
	return crypto_tls.alpn_protocol_string(state.sock.alpn_protocol)
}

_core_close :: proc(conn: ^Connection, cb: Callback, user_data: rawptr, timeout: time.Duration) {
	if conn.handle == nil {
		if cb != nil { cb(conn, nil, user_data) }
		return
	}
	state := (^_Core_Conn_State)(conn.handle)
	_core_close_socket(state, conn, timeout)
	_core_queue_ctrl(state, conn, cb, user_data, nil)
}

_map_crypto_tls_error :: proc(err: crypto_tls.Error, is_handshake := false, has_timeout := false) -> Error {
	if err == nil { return nil }
	_debugf("[nbio/tls:core] raw error (handshake=%v): %v", is_handshake, err)
	switch e in err {
	case runtime.Allocator_Error:
		return e
	case net.TCP_Send_Error:
		// On POSIX, `SO_SNDTIMEO` expiration on a blocking socket returns `EAGAIN`/`EWOULDBLOCK`.
		if e == .Timeout || (e == .Would_Block && has_timeout) {
			return is_handshake ? TLS_Error.Handshake_Timeout : TLS_Error.Timeout
		}
		if e == .Connection_Closed {
			return is_handshake ? TLS_Error.Handshake_Failed : TLS_Error.Closed
		}
		return e
	case net.TCP_Recv_Error:
		// On POSIX, `SO_RCVTIMEO` expiration on a blocking socket returns `EAGAIN`/`EWOULDBLOCK`.
		if e == .Timeout || (e == .Would_Block && has_timeout) {
			return is_handshake ? TLS_Error.Handshake_Timeout : TLS_Error.Timeout
		}
		if e == .Connection_Closed {
			return is_handshake ? TLS_Error.Handshake_Failed : TLS_Error.Closed
		}
		return e
	case io.Error:
		if e == .Closed || e == .EOF || e == .Unexpected_EOF {
			return is_handshake ? TLS_Error.Handshake_Failed : TLS_Error.Closed
		}
		return TLS_Error.Backend_Error
	case crypto_tls.General_Error:
		switch e {
		case .Invalid_SNI_Hostname:
			return TLS_Error.Invalid_Hostname
		case .Nonblocking_Socket, .Failed_Key_Share_Generation, .Unsupported_Client_Certificate_Requested:
			return is_handshake ? TLS_Error.Handshake_Failed : TLS_Error.Backend_Error
		}
	case crypto_tls.Protocol_Error:
		#partial switch e {
		case .Close_Notify:
			return TLS_Error.Close_Notify
		case .Handshake_Failure, .Missing_Extension, .Unsupported_Extension, .No_Application_Protocol:
			return TLS_Error.Handshake_Failed
		case .Bad_Certificate, .Unsupported_Certificate, .Certificate_Revoked, .Certificate_Unknown, .Certificate_Required:
			return TLS_Error.Certificate_Invalid
		case .Certificate_Expired:
			return TLS_Error.Certificate_Expired
		case .Unknown_Ca:
			return TLS_Error.Certificate_Unknown_CA
		case .Unrecognized_Name:
			return TLS_Error.Certificate_Hostname_Mismatch
		case .Protocol_Version, .Inappropriate_Fallback, .Insufficient_Security:
			return TLS_Error.Protocol_Version
		case:
			return is_handshake ? TLS_Error.Handshake_Failed : TLS_Error.Alert_Fatal
		}
	}
	return TLS_Error.Backend_Error
}
