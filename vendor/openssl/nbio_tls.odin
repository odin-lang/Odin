#+vet explicit-allocators
#+build !js
package openssl

import "base:runtime"

import "core:c"
import "core:nbio"
import nbio_tls "core:nbio/tls"
import "core:net"
import "core:strings"
import "core:time"

/*
Configuration for the non-blocking OpenSSL `core:nbio/tls` provider (`nbio_tls_provider`).

Attaches the non-blocking socket directly via `SSL_set_fd` (preserving KTLS / `SSL_sendfile`
and avoiding ciphertext copies) and drives readiness with a single multi-event `nbio.poll`.
*/
Provider_Config :: struct {
	// Path to a PEM file of trusted CA certificates. When both `ca_file` and `ca_path`
	// are empty, OpenSSL's default system verification paths are used.
	ca_file:            string,
	// Path to a directory of hashed PEM CA certificates.
	ca_path:            string,
	// Optional ALPN protocol names advertised during handshake (e.g. `{"h2", "http/1.1"}`).
	alpn_protocols:     []string,
	// Minimum TLS protocol version (`.Default` uses `.TLS_1_2`).
	min_version:        Protocol_Version,
	// Maximum TLS protocol version (`.Default` leaves OpenSSL's default upper bound).
	max_version:        Protocol_Version,
	// Disables kernel TLS (KTLS) and zero-copy `SSL_sendfile` offload when true.
	disable_ktls:       bool,
	// Debugging / local self-signed servers only: disables certificate verification!
	unsafe_skip_verify: bool,
}

_OpenSSL_Flag  :: enum u8 { Handshaked, Destroyed, In_Callback, TX_Corrupted, Fatal }
_OpenSSL_Flags :: bit_set[_OpenSSL_Flag; u8]

_Tx_Send :: struct {
	bufs:    nbio_tls._Buf_List,
	buf_idx: int,
}

_Tx_Sendfile :: struct {
	file:    nbio.Handle,
	offset:  int,
	nbytes:  int,
	stat_op: ^nbio.Operation,
}

_OpenSSL_Provider_Ctx :: struct {
	allocator:          runtime.Allocator,
	ssl_ctx:            ^SSL_CTX,
	unsafe_skip_verify: bool,
}

_OpenSSL_Conn_State :: struct {
	conn:      ^nbio_tls.Connection,
	socket:    nbio.TCP_Socket,
	allocator: runtime.Allocator,
	ssl:       ^SSL,

	phase:     nbio_tls._Conn_Phase,
	flags:     _OpenSSL_Flags,

	poll_op:   ^nbio.Operation, // Events & deadline live on `poll_op.poll`.
	defer_op:  ^nbio.Operation, // Non-reentrant delivery for `.Done` slots.
	ctrl_want: nbio.Poll_Events,
	rx_want:   nbio.Poll_Events,
	tx_want:   nbio.Poll_Events,

	hs:        nbio_tls._Callback_Slot,
	close_op:  nbio_tls._Callback_Slot,

	rx:        nbio_tls._IO_Slot,
	rx_buf:    []byte,

	tx:        nbio_tls._IO_Slot,
	tx_data:   union { _Tx_Send, _Tx_Sendfile },
}

// Creates a fully non-blocking `core:nbio/tls.Provider` backed by OpenSSL 3+.
// Requires non-blocking sockets associated with `nbio`. Destroy with `nbio_tls.destroy(&p)`.
@(require_results)
nbio_tls_provider :: proc(config: Provider_Config = {}, allocator := context.allocator) -> (p: nbio_tls.Provider, err: nbio_tls.Error) {
	_suppress_sigpipe()
	ctx := new(_OpenSSL_Provider_Ctx, allocator) or_return

	ERR_clear_error()
	method := TLS_client_method()
	ssl_ctx := method != nil ? SSL_CTX_new(method) : nil
	if ssl_ctx == nil {
		free(ctx, allocator)
		return {}, nbio_tls.TLS_Error.Backend_Error
	}
	defer if err != nil {
		SSL_CTX_free(ssl_ctx)
		free(ctx, allocator)
	}

	min_ver := config.min_version != .Default ? config.min_version : .TLS_1_2
	if SSL_CTX_set_min_proto_version(ssl_ctx, min_ver) != 1 {
		return {}, nbio_tls.TLS_Error.Protocol_Version
	}
	if config.max_version != .Default && SSL_CTX_set_max_proto_version(ssl_ctx, config.max_version) != 1 {
		return {}, nbio_tls.TLS_Error.Protocol_Version
	}

	opts := Options{.No_Compression}
	if !config.disable_ktls { opts += {.Enable_KTLS, .Enable_KTLS_TX_Zerocopy_Sendfile} }
	_ = SSL_CTX_set_options(ssl_ctx, opts)
	// `Enable_Partial_Write` + `Accept_Moving_Write_Buffer` let us advance `bufs[buf_idx]`
	// across partial writes and tolerate slice moves across `Want_Write` retries.
	_ = SSL_CTX_set_mode(ssl_ctx, {.Auto_Retry, .Enable_Partial_Write, .Accept_Moving_Write_Buffer})

	if config.unsafe_skip_verify {
		SSL_CTX_set_verify(ssl_ctx, {}, nil)
	} else {
		SSL_CTX_set_verify(ssl_ctx, {.Peer}, nil)
		if len(config.ca_file) > 0 || len(config.ca_path) > 0 {
			ca_file_c, ca_path_c: cstring
			if len(config.ca_file) > 0 { ca_file_c = strings.clone_to_cstring(config.ca_file, allocator) or_return }
			defer if ca_file_c != nil { delete(ca_file_c, allocator) }
			if len(config.ca_path) > 0 { ca_path_c = strings.clone_to_cstring(config.ca_path, allocator) or_return }
			defer if ca_path_c != nil { delete(ca_path_c, allocator) }
			if SSL_CTX_load_verify_locations(ssl_ctx, ca_file_c, ca_path_c) != 1 {
				return {}, nbio_tls.TLS_Error.Certificate_Invalid
			}
		} else if SSL_CTX_set_default_verify_paths(ssl_ctx) != 1 {
			return {}, nbio_tls.TLS_Error.Backend_Error
		}
	}

	if len(config.alpn_protocols) > 0 {
		wire_len := 0
		for proto in config.alpn_protocols {
			if len(proto) == 0 || len(proto) > 255 { return {}, nbio_tls.TLS_Error.Backend_Error }
			wire_len += 1 + len(proto)
		}
		wire := make([]u8, wire_len, allocator) or_return
		defer delete(wire, allocator)
		off := 0
		for proto in config.alpn_protocols {
			wire[off] = u8(len(proto))
			off += 1 + copy(wire[off + 1:], proto)
		}
		// Note: unlike most OpenSSL APIs, `SSL_CTX_set_alpn_protos` returns 0 on success.
		if SSL_CTX_set_alpn_protos(ssl_ctx, raw_data(wire), c.uint(len(wire))) != 0 {
			return {}, nbio_tls.TLS_Error.Backend_Error
		}
	}

	ctx^ = {allocator = allocator, ssl_ctx = ssl_ctx, unsafe_skip_verify = config.unsafe_skip_verify}
	return {ctx = ctx, vtable = &_OPENSSL_VTABLE}, nil
}

// Returns the underlying `^SSL_CTX` for an OpenSSL `nbio_tls.Provider` (or nil if `p` is
// not an OpenSSL provider), enabling direct OpenSSL customization (e.g. client certificates,
// keylog callbacks, or custom cipher suites).
@(require_results)
provider_ssl_ctx :: proc(p: nbio_tls.Provider) -> ^SSL_CTX {
	if p.vtable != &_OPENSSL_VTABLE || p.ctx == nil { return nil }
	return (^_OpenSSL_Provider_Ctx)(p.ctx).ssl_ctx
}

// Returns the underlying `^SSL` handle for an OpenSSL `nbio_tls.Connection` (or nil if
// `conn` is nil, destroyed, or backed by another provider).
@(require_results)
connection_ssl :: proc(conn: ^nbio_tls.Connection) -> ^SSL {
	if conn == nil || conn.provider.vtable != &_OPENSSL_VTABLE || conn.handle == nil { return nil }
	return (^_OpenSSL_Conn_State)(conn.handle).ssl
}

@(rodata)
_OPENSSL_VTABLE := nbio_tls.Provider_VTable{
	provider_destroy   = _openssl_provider_destroy,
	connection_init    = _openssl_connection_init,
	connection_destroy = _openssl_connection_destroy,
	handshake          = _openssl_handshake,
	send               = _openssl_send,
	recv               = _openssl_recv,
	close              = _openssl_close,
	cancel             = _openssl_cancel,
	sendfile           = _openssl_sendfile,
	alpn_protocol      = _openssl_alpn_protocol,
}

_openssl_provider_destroy :: proc(ctx_raw: rawptr) {
	if ctx_raw == nil { return }
	ctx := (^_OpenSSL_Provider_Ctx)(ctx_raw)
	if ctx.ssl_ctx != nil { SSL_CTX_free(ctx.ssl_ctx) }
	free(ctx, ctx.allocator)
}

_openssl_connection_init :: proc(conn: ^nbio_tls.Connection, hostname: string) -> (err: nbio_tls.Error) {
	addr, host_ok := nbio_tls._validate_client_hostname(hostname)
	if !host_ok {
		return nbio_tls.TLS_Error.Invalid_Hostname
	}

	ctx   := (^_OpenSSL_Provider_Ctx)(conn.provider.ctx)
	is_ip := addr != nil

	c_host: cstring
	if !is_ip {
		c_host = strings.clone_to_cstring(hostname, conn.allocator) or_return
	}
	defer if c_host != nil { delete(c_host, conn.allocator) }

	ERR_clear_error()
	ssl := SSL_new(ctx.ssl_ctx)
	if ssl == nil { return nbio_tls.TLS_Error.Backend_Error }
	defer if err != nil { SSL_free(ssl) }

	if !is_ip && SSL_set_tlsext_host_name(ssl, c_host) != 1 {
		return nbio_tls.TLS_Error.Invalid_Hostname
	}
	if !ctx.unsafe_skip_verify {
		param := SSL_get0_param(ssl)
		if param == nil { return nbio_tls.TLS_Error.Backend_Error }
		ok: c.int
		switch ip in addr {
		case net.IP4_Address:
			ip4_bytes := ([4]u8)(ip)
			ok = X509_VERIFY_PARAM_set1_ip(param, &ip4_bytes[0], 4)
		case net.IP6_Address:
			ip6_bytes := transmute([16]u8)ip
			ok = X509_VERIFY_PARAM_set1_ip(param, &ip6_bytes[0], 16)
		case nil:
			ok = X509_VERIFY_PARAM_set1_host(param, c_host, c.size_t(len(hostname)))
		}
		if ok != 1 { return nbio_tls.TLS_Error.Invalid_Hostname }
	}
	if conn.socket != {} && SSL_set_fd(ssl, c.int(uintptr(conn.socket))) != 1 {
		return nbio_tls.TLS_Error.Backend_Error
	}

	state := new(_OpenSSL_Conn_State, conn.allocator) or_return
	state.conn      = conn
	state.socket    = conn.socket
	state.allocator = conn.allocator
	state.ssl       = ssl
	conn.handle     = state
	return nil
}

_openssl_clear_tx_data :: proc(state: ^_OpenSSL_Conn_State) {
	switch &d in state.tx_data {
	case _Tx_Send:
		nbio_tls._buf_list_destroy(&d.bufs, state.allocator)
	case _Tx_Sendfile:
		if d.stat_op != nil {
			nbio.remove(d.stat_op)
			d.stat_op = nil
		}
	}
	state.tx_data = nil
}

_openssl_free_state :: proc(state: ^_OpenSSL_Conn_State) {
	alloc := state.allocator
	_openssl_clear_tx_data(state)
	if state.ssl != nil { SSL_free(state.ssl) }
	free(state, alloc)
}

_openssl_close_socket :: proc(state: ^_OpenSSL_Conn_State) {
	if state.poll_op != nil {
		nbio.remove(state.poll_op)
		state.poll_op = nil
	}
	if state.socket != {} {
		nbio_tls._close_socket(state.socket)
		state.socket = {}
	}
	if state.conn != nil {
		state.conn.socket = {}
	}
}

_openssl_connection_destroy :: proc(conn: ^nbio_tls.Connection) {
	if conn.handle == nil { return }
	state := (^_OpenSSL_Conn_State)(conn.handle)
	// Refresh `state.conn` on every entry point because `nbio_tls.Connection` may be
	// moved by value while idle.
	state.conn  = conn
	conn.handle = nil
	state.flags += {.Destroyed}

	if state.defer_op != nil {
		nbio.remove(state.defer_op)
		state.defer_op = nil
	}
	_openssl_close_socket(state)
	_openssl_clear_tx_data(state)
	state.conn = nil
	state.hs, state.close_op, state.rx, state.tx = {}, {}, {}, {}

	if .In_Callback not_in state.flags { _openssl_free_state(state) }
}

// --- Non-reentrant completion & single multi-event poll ---

_openssl_arm_defer :: proc(state: ^_OpenSSL_Conn_State) {
	if state.defer_op == nil && (.Destroyed not_in state.flags) {
		state.defer_op = nbio.next_tick_poly(state, _openssl_on_defer)
	}
}

_openssl_finish_cb :: proc(state: ^_OpenSSL_Conn_State, slot: ^nbio_tls._Callback_Slot, err: nbio_tls.Error, defer_cb: bool) {
	if defer_cb {
		if slot.cb == nil { slot^ = {}; return }
		slot.state = .Done
		slot.err   = err
		_openssl_arm_defer(state)
		return
	}
	cb, ud := slot.cb, slot.ud
	slot^ = {}
	if cb != nil && (.Destroyed not_in state.flags) { cb(state.conn, err, ud) }
}

_openssl_finish_io :: proc(state: ^_OpenSSL_Conn_State, slot: ^nbio_tls._IO_Slot, is_tx: bool, n: int, err: nbio_tls.Error, defer_cb: bool) {
	if is_tx {
		state.tx_want = {}
		_openssl_clear_tx_data(state)
	} else {
		state.rx_want = {}
	}
	if defer_cb {
		if slot.cb == nil { slot^ = {}; return }
		slot.state = .Done
		slot.n     = n
		slot.err   = err
		_openssl_arm_defer(state)
		return
	}
	cb, ud := slot.cb, slot.ud
	slot^ = {}
	if cb != nil && (.Destroyed not_in state.flags) { cb(state.conn, n, err, ud) }
}

_openssl_finish_handshake :: proc(state: ^_OpenSSL_Conn_State, err: nbio_tls.Error, defer_cb: bool) {
	state.ctrl_want = {}
	if err == nil {
		state.phase  = .Open
		state.flags += {.Handshaked}
	} else {
		state.flags += {.Fatal}
	}
	_openssl_finish_cb(state, &state.hs, err, defer_cb)
}

_openssl_finish_close :: proc(state: ^_OpenSSL_Conn_State, err: nbio_tls.Error, defer_cb: bool) {
	state.ctrl_want = {}
	_openssl_close_socket(state)
	state.phase = .Closed
	_openssl_finish_cb(state, &state.close_op, err, defer_cb)
}

_openssl_on_defer :: proc(_: ^nbio.Operation, state: ^_OpenSSL_Conn_State) {
	state.defer_op = nil
	if .Destroyed in state.flags { return }

	state.flags += {.In_Callback}
	defer {
		state.flags -= {.In_Callback}
		if .Destroyed in state.flags { _openssl_free_state(state) }
	}

	if state.hs.state == .Done                                          { _openssl_finish_cb(state, &state.hs, state.hs.err, false) }
	if (.Destroyed not_in state.flags) && state.rx.state       == .Done { _openssl_finish_io(state, &state.rx, false, state.rx.n, state.rx.err, false) }
	if (.Destroyed not_in state.flags) && state.tx.state       == .Done { _openssl_finish_io(state, &state.tx, true, state.tx.n, state.tx.err, false) }
	if (.Destroyed not_in state.flags) && state.close_op.state == .Done { _openssl_finish_cb(state, &state.close_op, state.close_op.err, false) }
}

_openssl_sync_poll :: proc(state: ^_OpenSSL_Conn_State) {
	needed: nbio.Poll_Events
	min_dl: time.Time
	consider :: #force_inline proc(needed: ^nbio.Poll_Events, min_dl: ^time.Time, w: nbio.Poll_Events, dl: time.Time) {
		if w == {} { return }
		needed^ += w
		if dl != {} && (min_dl^ == {} || time.diff(min_dl^, dl) < 0) { min_dl^ = dl }
	}

	if state.socket != {} {
		switch state.phase {
		case .Init, .Renegotiating, .Closed:
		case .Handshaking: consider(&needed, &min_dl, state.ctrl_want, state.hs.deadline)
		case .Closing:     consider(&needed, &min_dl, state.ctrl_want, state.close_op.deadline)
		case .Open:
			if state.rx.state == .Active { consider(&needed, &min_dl, state.rx_want, state.rx.deadline) }
			if state.tx.state == .Active { consider(&needed, &min_dl, state.tx_want, state.tx.deadline) }
		}
	}

	if needed == {} {
		if state.poll_op != nil { nbio.remove(state.poll_op); state.poll_op = nil }
		return
	}
	if state.poll_op != nil && state.poll_op.poll.events == needed && state.poll_op.poll.expires == min_dl {
		return
	}
	if state.poll_op != nil { nbio.remove(state.poll_op) }

	rem, expired := nbio_tls._remaining_timeout(min_dl)
	// `timeout = 0` means `nbio.NO_TIMEOUT`; pass `1` (1ns) for an already-expired deadline.
	state.poll_op = nbio.poll_poly(state.socket, needed, state, _openssl_on_poll, timeout = expired ? 1 : rem)
}

// Once `SSL_write` returns `Want_Write`/`Want_Read`, OpenSSL has already encrypted and
// buffered a partial TLS record internally; aborting mid-record makes the TX stream
// unusable for subsequent sends (which would flush stale ciphertext or hit BAD_WRITE_RETRY).
_openssl_abort_tx_send :: #force_inline proc(state: ^_OpenSSL_Conn_State) {
	if _, is_send := state.tx_data.(_Tx_Send); is_send && (state.tx_want != {} || state.tx.n > 0) {
		state.flags += {.TX_Corrupted}
	}
}

_openssl_on_poll :: proc(op: ^nbio.Operation, state: ^_OpenSSL_Conn_State) {
	state.poll_op = nil
	if (.Destroyed in state.flags) || op.poll.result == .Canceled { return }

	state.flags += {.In_Callback}
	defer {
		state.flags -= {.In_Callback}
		if .Destroyed in state.flags { _openssl_free_state(state) } else { _openssl_sync_poll(state) }
	}

	switch state.phase {
	case .Init, .Renegotiating, .Closed:

	case .Handshaking:
		#partial switch op.poll.result {
		case .Invalid_Argument: _openssl_finish_handshake(state, nbio_tls.TLS_Error.Handshake_Failed, false)
		case .Timeout:          _openssl_finish_handshake(state, nbio_tls.TLS_Error.Handshake_Timeout, false)
		case:
			state.ctrl_want = {}
			_openssl_step_handshake(state, false)
		}

	case .Closing:
		if op.poll.result == .Invalid_Argument || op.poll.result == .Timeout {
			_openssl_finish_close(state, nil, false)
		} else {
			state.ctrl_want = {}
			_openssl_step_close(state, false)
		}

	case .Open:
		if op.poll.result == .Invalid_Argument {
			if state.rx.state == .Active { _openssl_finish_io(state, &state.rx, false, 0, nbio_tls.TLS_Error.Closed, false) }
			if (.Destroyed not_in state.flags) && state.tx.state == .Active {
				_openssl_finish_io(state, &state.tx, true, state.tx.n, nbio_tls.TLS_Error.Closed, false)
			}
			return
		}

		// Step each active direction if its event is ready OR its deadline expired
		// (so a continuously ready TX cannot starve an expired RX timeout or vice versa).
		ready := op.poll.ready if op.poll.result == .Ready else (nbio.Poll_Events{.Receive, .Send} if op.poll.result == .Error else {})
		if state.rx.state == .Active {
			if _, exp := nbio_tls._remaining_timeout(state.rx.deadline); exp || (state.rx_want & ready) != {} {
				state.rx_want = {}
				_openssl_step_rx(state, false)
			}
		}
		if (.Destroyed not_in state.flags) && state.tx.state == .Active {
			if _, exp := nbio_tls._remaining_timeout(state.tx.deadline); exp || (state.tx_want & ready) != {} {
				_openssl_step_tx(state, false)
			}
		}
	}
}

// --- Operations ---

_openssl_handshake :: proc(conn: ^nbio_tls.Connection, cb: nbio_tls.Callback, user_data: rawptr, timeout: time.Duration) {
	if conn.handle == nil { if cb != nil { cb(conn, nbio_tls.TLS_Error.Closed, user_data) }; return }
	state := (^_OpenSSL_Conn_State)(conn.handle)
	assert(state.phase == .Init && state.hs.state == .Idle, "concurrent or duplicate handshake on same TLS connection")

	state.conn = conn
	state.hs   = {state = .Active, deadline = nbio_tls._deadline(timeout), cb = cb, ud = user_data}
	if state.socket == {} {
		_openssl_finish_handshake(state, nbio_tls.TLS_Error.Closed, true)
		return
	}
	state.phase = .Handshaking
	_openssl_step_handshake(state, true)
	_openssl_sync_poll(state)
}

_openssl_step_handshake :: proc(state: ^_OpenSSL_Conn_State, defer_cb: bool) {
	if _, exp := nbio_tls._remaining_timeout(state.hs.deadline); exp {
		_openssl_finish_handshake(state, nbio_tls.TLS_Error.Handshake_Timeout, defer_cb)
		return
	}
	// Clear the thread-local OpenSSL error queue and OS socket error before each `SSL_*`
	// call, and capture `os_err` before `SSL_get_error` (which may clobber errno/WSA error).
	ERR_clear_error()
	_clear_os_socket_error()
	ret := SSL_connect(state.ssl)
	if ret == 1 {
		_openssl_finish_handshake(state, nil, defer_cb)
		return
	}

	os_err  := _capture_os_socket_error()
	ssl_err := SSL_get_error(state.ssl, ret)
	#partial switch ssl_err {
	case .Want_Read:  state.ctrl_want = {.Receive}
	case .Want_Write: state.ctrl_want = {.Send}
	case:
		_openssl_finish_handshake(state, _map_openssl_error(state.ssl, ret, ssl_err, os_err, false, true), defer_cb)
	}
}

_openssl_send :: proc(conn: ^nbio_tls.Connection, bufs: [][]byte, cb: nbio_tls.IO_Callback, user_data: rawptr, timeout: time.Duration) {
	if conn.handle == nil { if cb != nil { cb(conn, 0, nbio_tls.TLS_Error.Closed, user_data) }; return }
	state := (^_OpenSSL_Conn_State)(conn.handle)
	assert(state.tx.state == .Idle, "concurrent send/sendfile on same TLS connection; queue sends at a higher layer")

	state.conn = conn
	state.tx   = {cb = cb, ud = user_data}
	if state.socket == {} || state.phase != .Open || (.TX_Corrupted in state.flags) || (.Fatal in state.flags) {
		_openssl_finish_io(state, &state.tx, true, 0, nbio_tls.TLS_Error.Closed, true)
		return
	}

	s: _Tx_Send
	if berr := nbio_tls._buf_list_init(&s.bufs, bufs, state.allocator); berr != nil {
		_openssl_finish_io(state, &state.tx, true, 0, berr, true)
		return
	}
	state.tx.state    = .Active
	state.tx.deadline = nbio_tls._deadline(timeout)
	state.tx_data     = s
	_openssl_step_tx(state, true)
	_openssl_sync_poll(state)
}

_openssl_sendfile :: proc(conn: ^nbio_tls.Connection, file: nbio.Handle, offset, nbytes: int, cb: nbio_tls.IO_Callback, user_data: rawptr, timeout: time.Duration) {
	if conn.handle == nil { if cb != nil { cb(conn, 0, nbio_tls.TLS_Error.Closed, user_data) }; return }
	state := (^_OpenSSL_Conn_State)(conn.handle)
	assert(state.tx.state == .Idle, "concurrent send/sendfile on same TLS connection; queue sends at a higher layer")

	state.conn = conn
	state.tx   = {cb = cb, ud = user_data}
	when ODIN_OS == .Linux || ODIN_OS == .FreeBSD {
		if state.socket == {} || state.phase != .Open || (.TX_Corrupted in state.flags) || (.Fatal in state.flags) {
			_openssl_finish_io(state, &state.tx, true, 0, nbio_tls.TLS_Error.Closed, true)
			return
		}
		if !BIO_get_ktls_send(SSL_get_wbio(state.ssl)) {
			_openssl_finish_io(state, &state.tx, true, 0, nbio_tls.TLS_Error.Unsupported, true)
			return
		}
		state.tx.state    = .Active
		state.tx.deadline = nbio_tls._deadline(timeout)
		if nbytes == nbio.SEND_ENTIRE_FILE {
			state.tx_data = _Tx_Sendfile{
				file    = file,
				offset  = offset,
				nbytes  = nbytes,
				stat_op = nbio.stat_poly(file, state, _openssl_on_sendfile_stat),
			}
			return
		}
		state.tx_data = _Tx_Sendfile{file = file, offset = offset, nbytes = nbytes}
		_openssl_step_tx(state, true)
		_openssl_sync_poll(state)
	} else {
		_openssl_finish_io(state, &state.tx, true, 0, nbio_tls.TLS_Error.Unsupported, true)
	}
}

_openssl_alpn_protocol :: proc(conn: ^nbio_tls.Connection) -> string {
	if conn.handle == nil { return "" }
	state := (^_OpenSSL_Conn_State)(conn.handle)
	if state.ssl == nil || (.Handshaked not_in state.flags) { return "" }
	data: [^]u8
	n: c.uint
	SSL_get0_alpn_selected(state.ssl, &data, &n)
	if data == nil || n == 0 { return "" }
	return string(data[:n])
}

when ODIN_OS == .Linux || ODIN_OS == .FreeBSD {
	_openssl_on_sendfile_stat :: proc(op: ^nbio.Operation, state: ^_OpenSSL_Conn_State) {
		if (.Destroyed in state.flags) || state.tx.state != .Active { return }
		sf, ok := &state.tx_data.(_Tx_Sendfile)
		if !ok { return }
		sf.stat_op = nil

		state.flags += {.In_Callback}
		defer {
			state.flags -= {.In_Callback}
			if .Destroyed in state.flags { _openssl_free_state(state) } else { _openssl_sync_poll(state) }
		}

		if op.stat.err != nil || op.stat.type != .Regular {
			_openssl_finish_io(state, &state.tx, true, 0, nbio_tls.TLS_Error.Backend_Error, false)
			return
		}
		sf.nbytes = int(max(op.stat.size - i64(sf.offset), 0))
		_openssl_step_tx(state, false)
	}
}

_openssl_step_tx :: proc(state: ^_OpenSSL_Conn_State, defer_cb: bool) {
	if _, exp := nbio_tls._remaining_timeout(state.tx.deadline); exp {
		_openssl_abort_tx_send(state)
		_openssl_finish_io(state, &state.tx, true, state.tx.n, nbio_tls.TLS_Error.Timeout, defer_cb)
		return
	}
	state.tx_want = {}

	switch &k in state.tx_data {
	case _Tx_Send:
		bufs := nbio_tls._buf_list_slice(&k.bufs)
		for k.buf_idx < len(bufs) {
			if len(bufs[k.buf_idx]) == 0 { k.buf_idx += 1; continue }
			rem := bufs[k.buf_idx]
			ERR_clear_error()
			_clear_os_socket_error()
			n := SSL_write(state.ssl, raw_data(rem), c.int(min(len(rem), int(max(i32)))))
			if n > 0 { state.tx.n += int(n); bufs[k.buf_idx] = rem[int(n):]; continue }

			os_err  := _capture_os_socket_error()
			ssl_err := SSL_get_error(state.ssl, n)
			#partial switch ssl_err {
			case .Want_Write: state.tx_want = {.Send};    return
			case .Want_Read:  state.tx_want = {.Receive}; return
			case:
				if ssl_err == .SSL || ssl_err == .Syscall { state.flags += {.Fatal, .TX_Corrupted} }
				_openssl_finish_io(state, &state.tx, true, state.tx.n, _map_openssl_error(state.ssl, n, ssl_err, os_err, true, false), defer_cb)
				return
			}
		}
		_openssl_finish_io(state, &state.tx, true, state.tx.n, nil, defer_cb)

	case _Tx_Sendfile:
		when ODIN_OS == .Linux || ODIN_OS == .FreeBSD {
			for k.nbytes > 0 {
				ERR_clear_error()
				_clear_os_socket_error()
				sent := SSL_sendfile(state.ssl, c.int(uintptr(k.file)), Off_T(k.offset), c.size_t(k.nbytes), 0)
				if sent > 0 {
					state.tx.n += int(sent)
					k.offset   += int(sent)
					k.nbytes   -= int(sent)
					continue
				}
				if sent == 0 { break }

				// `SSL_sendfile` returns `ssize_t`, so pass `-1` to `SSL_get_error`; on Linux/FreeBSD
				// KTLS, `EAGAIN`/`EINTR` from `sendfile(2)` can surface as `SSL_ERROR_SYSCALL`.
				os_err  := _capture_os_socket_error()
				ssl_err := SSL_get_error(state.ssl, -1)
				if ssl_err == .Syscall && _os_socket_error_is_interrupted(os_err) { continue }
				if ssl_err == .Want_Write || (ssl_err == .Syscall && _os_socket_error_is_would_block(os_err)) {
					state.tx_want = {.Send}; return
				}
				if ssl_err == .Want_Read { state.tx_want = {.Receive}; return }
				if ssl_err == .SSL || ssl_err == .Syscall { state.flags += {.Fatal, .TX_Corrupted} }
				_openssl_finish_io(state, &state.tx, true, state.tx.n, _map_openssl_error(state.ssl, -1, ssl_err, os_err, true, false), defer_cb)
				return
			}
			_openssl_finish_io(state, &state.tx, true, state.tx.n, nil, defer_cb)
		}
	}
}

_openssl_recv :: proc(conn: ^nbio_tls.Connection, buf: []byte, cb: nbio_tls.IO_Callback, user_data: rawptr, timeout: time.Duration) {
	if conn.handle == nil { if cb != nil { cb(conn, 0, nbio_tls.TLS_Error.Closed, user_data) }; return }
	state := (^_OpenSSL_Conn_State)(conn.handle)
	assert(state.rx.state == .Idle, "concurrent recv on same TLS connection")

	state.conn = conn
	state.rx   = {cb = cb, ud = user_data}
	if state.socket == {} || state.phase != .Open || (.Fatal in state.flags) {
		_openssl_finish_io(state, &state.rx, false, 0, nbio_tls.TLS_Error.Closed, true)
		return
	}
	if len(buf) == 0 { _openssl_finish_io(state, &state.rx, false, 0, nil, true); return }

	state.rx.state    = .Active
	state.rx.deadline = nbio_tls._deadline(timeout)
	state.rx_buf      = buf
	_openssl_step_rx(state, true)
	_openssl_sync_poll(state)
}

_openssl_step_rx :: proc(state: ^_OpenSSL_Conn_State, defer_cb: bool) {
	if _, exp := nbio_tls._remaining_timeout(state.rx.deadline); exp {
		_openssl_finish_io(state, &state.rx, false, 0, nbio_tls.TLS_Error.Timeout, defer_cb)
		return
	}
	ERR_clear_error()
	_clear_os_socket_error()
	n := SSL_read(state.ssl, raw_data(state.rx_buf), c.int(min(len(state.rx_buf), int(max(i32)))))
	if n > 0 { _openssl_finish_io(state, &state.rx, false, int(n), nil, defer_cb); return }

	os_err  := _capture_os_socket_error()
	ssl_err := SSL_get_error(state.ssl, n)
	#partial switch ssl_err {
	case .Want_Read:  state.rx_want = {.Receive}
	case .Want_Write: state.rx_want = {.Send}
	case:
		if ssl_err == .SSL || ssl_err == .Syscall { state.flags += {.Fatal} }
		_openssl_finish_io(state, &state.rx, false, 0, _map_openssl_error(state.ssl, n, ssl_err, os_err, false, false), defer_cb)
	}
}

_openssl_cancel_active :: proc(state: ^_OpenSSL_Conn_State, include_close: bool) {
	if state.poll_op != nil { nbio.remove(state.poll_op); state.poll_op = nil }
	if state.tx.state == .Active { _openssl_abort_tx_send(state) }
	state.ctrl_want, state.rx_want, state.tx_want = {}, {}, {}

	if state.hs.state == .Active {
		_openssl_finish_cb(state, &state.hs, nbio_tls.TLS_Error.Canceled, true)
	}
	if state.rx.state == .Active {
		_openssl_finish_io(state, &state.rx, false, 0, nbio_tls.TLS_Error.Canceled, true)
	}
	if state.tx.state == .Active {
		_openssl_finish_io(state, &state.tx, true, state.tx.n, nbio_tls.TLS_Error.Canceled, true)
	}
	if include_close && state.close_op.state == .Active {
		_openssl_finish_close(state, nbio_tls.TLS_Error.Canceled, true)
	}
}

_openssl_cancel :: proc(conn: ^nbio_tls.Connection) {
	if conn == nil || conn.handle == nil { return }
	state := (^_OpenSSL_Conn_State)(conn.handle)
	state.conn = conn
	_openssl_cancel_active(state, include_close = true)
}

_openssl_close :: proc(conn: ^nbio_tls.Connection, cb: nbio_tls.Callback, user_data: rawptr, timeout: time.Duration) {
	if conn.handle == nil { if cb != nil { cb(conn, nil, user_data) }; return }
	state := (^_OpenSSL_Conn_State)(conn.handle)
	state.conn = conn

	if state.socket == {} || state.phase == .Closed {
		state.phase    = .Closed
		state.close_op = {state = .Active, cb = cb, ud = user_data}
		_openssl_finish_close(state, nil, true)
		return
	}
	assert(state.phase != .Closing, "duplicate close on same TLS connection")

	// Per OpenSSL `SSL_shutdown(3)`, never call `SSL_shutdown` before handshake completes
	// or after a fatal `SSL_ERROR_SSL` / `SSL_ERROR_SYSCALL` or aborted mid-record send.
	can_shutdown := (state.phase == .Open) && (.TX_Corrupted not_in state.flags) && (.Fatal not_in state.flags)
	_openssl_cancel_active(state, include_close = false)

	wait_dur       := timeout > 0 ? timeout : nbio_tls.DEFAULT_CLOSE_TIMEOUT
	state.phase     = .Closing
	state.close_op  = {state = .Active, deadline = nbio_tls._deadline(wait_dur), cb = cb, ud = user_data}
	if !can_shutdown { _openssl_finish_close(state, nil, true); return }

	_openssl_step_close(state, true)
	_openssl_sync_poll(state)
}

_openssl_step_close :: proc(state: ^_OpenSSL_Conn_State, defer_cb: bool) {
	if _, exp := nbio_tls._remaining_timeout(state.close_op.deadline); exp {
		_openssl_finish_close(state, nil, defer_cb); return
	}
	ERR_clear_error()
	_clear_os_socket_error()
	ret := SSL_shutdown(state.ssl)
	if ret >= 0 { _openssl_finish_close(state, nil, defer_cb); return }

	#partial switch SSL_get_error(state.ssl, ret) {
	case .Want_Write: state.ctrl_want = {.Send}
	case .Want_Read:  state.ctrl_want = {.Receive}
	case:             _openssl_finish_close(state, nil, defer_cb)
	}
}

// --- Error mapping ---

_map_openssl_error :: proc(ssl: ^SSL, ret: c.int, ssl_err: SSL_Error, os_err: _OS_Socket_Error, is_send, is_handshake: bool) -> nbio_tls.Error {
	defer ERR_clear_error()

	if ssl_err != .None {
		nbio_tls._debugf("[nbio/tls:openssl] ssl_err=%v ret=%d os_err=%v peek=0x%x (hs=%v send=%v)", ssl_err, ret, os_err, ERR_peek_error(), is_handshake, is_send)
	}

	#partial switch ssl_err {
	case .None:        return nil
	case .Zero_Return: return nbio_tls.TLS_Error.Close_Notify
	case .Syscall:
		eff_os := os_err
		if eff_os == {} {
			if code := ERR_get_error(); code != 0 && ERR_GET_LIB(code) == .Sys {
				eff_os = _OS_Socket_Error(ERR_GET_REASON(code))
			}
		}
		if mapped := _map_os_socket_error(eff_os, is_send, is_handshake); mapped != nil { return mapped }
		if ret == 0 && eff_os == {} && ERR_peek_error() == 0 {
			return is_handshake ? nbio_tls.TLS_Error.Handshake_Failed : nbio_tls.TLS_Error.Closed
		}
		return is_handshake ? nbio_tls.TLS_Error.Handshake_Failed : nbio_tls.TLS_Error.Backend_Error
	case .SSL:
		if is_handshake {
			if vr := SSL_get_verify_result(ssl); vr != .OK { return _map_x509_verify_error(vr) }
		}
		if code := ERR_get_error(); code != 0 && ERR_GET_LIB(code) == .SSL {
			#partial switch SSL_Reason(ERR_GET_REASON(code)) {
			case .Certificate_Verify_Failed:
				if vr := SSL_get_verify_result(ssl); vr != .OK { return _map_x509_verify_error(vr) }
				return nbio_tls.TLS_Error.Certificate_Invalid
			case .Unsupported_Protocol, .Version_Too_Low, .Version_Too_High,
			     .Wrong_Version_Number, .No_Protocols_Available,
			     .TLSv1_Alert_Protocol_Version, .TLSv1_Alert_Insufficient_Security, .TLSv1_Alert_Inappropriate_Fallback:
				return nbio_tls.TLS_Error.Protocol_Version
			case .TLSv1_Unrecognized_Name:
				return nbio_tls.TLS_Error.Certificate_Hostname_Mismatch
			case .Unexpected_EOF_While_Reading:
				return is_handshake ? nbio_tls.TLS_Error.Handshake_Failed : nbio_tls.TLS_Error.Closed
			}
		}
		return is_handshake ? nbio_tls.TLS_Error.Handshake_Failed : nbio_tls.TLS_Error.Alert_Fatal
	}
	return is_handshake ? nbio_tls.TLS_Error.Handshake_Failed : nbio_tls.TLS_Error.Backend_Error
}

_map_x509_verify_error :: proc(vr: X509_Verify_Result) -> nbio_tls.Error {
	#partial switch vr {
	case .OK:                                return nil
	case .Cert_Has_Expired, .Cert_Not_Yet_Valid:
		return nbio_tls.TLS_Error.Certificate_Expired
	case .Depth_Zero_Self_Signed_Cert, .Self_Signed_Cert_In_Chain,
	     .Unable_To_Get_Issuer_Cert, .Unable_To_Get_Issuer_Cert_Locally, .Unable_To_Verify_Leaf_Signature:
		return nbio_tls.TLS_Error.Certificate_Unknown_CA
	case .Hostname_Mismatch, .IP_Address_Mismatch:
		return nbio_tls.TLS_Error.Certificate_Hostname_Mismatch
	case:
		return nbio_tls.TLS_Error.Certificate_Invalid
	}
}
