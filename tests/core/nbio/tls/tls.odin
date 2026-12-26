#+build !js
package test_core_nbio_tls

import "core:bytes"
import "core:crypto/cert_store"
import crypto_tls "core:crypto/tls"
import "core:nbio"
import nbio_tls "core:nbio/tls"
import "core:net"
import "core:strings"
import "core:testing"
import "core:time"

import "suite"

// --- Generic `Provider_VTable` dispatch & validation ---

Mock_TLS_Ctx :: struct {
	destroy_calls:  int,
	handshakes:     int,
	cancel_calls:   int,
	sendfile_calls: int,
	last_sf_offset: int,
	last_sf_nbytes: int,
	last_init_host: string,
	echo_buf:       bytes.Buffer,
}

mock_tls_provider :: proc(ctx: ^Mock_TLS_Ctx) -> nbio_tls.Provider {
	@(static, rodata)
	VTABLE := nbio_tls.Provider_VTable{
		provider_destroy = proc(raw: rawptr) {
			(^Mock_TLS_Ctx)(raw).destroy_calls += 1
		},
		connection_init = proc(conn: ^nbio_tls.Connection, hostname: string) -> nbio_tls.Error {
			ctx := (^Mock_TLS_Ctx)(conn.provider.ctx)
			ctx.last_init_host = hostname
			conn.handle = rawptr(uintptr(1))
			return nil
		},
		connection_destroy = proc(conn: ^nbio_tls.Connection) {
			conn.handle = nil
		},
		handshake = proc(conn: ^nbio_tls.Connection, cb: nbio_tls.Callback, ud: rawptr, timeout: time.Duration) {
			ctx := (^Mock_TLS_Ctx)(conn.provider.ctx)
			ctx.handshakes += 1
			cb(conn, nil, ud)
		},
		send = proc(conn: ^nbio_tls.Connection, bufs: [][]byte, cb: nbio_tls.IO_Callback, ud: rawptr, timeout: time.Duration) {
			ctx := (^Mock_TLS_Ctx)(conn.provider.ctx)
			total := 0
			for b in bufs {
				bytes.buffer_write(&ctx.echo_buf, b)
				total += len(b)
			}
			cb(conn, total, nil, ud)
		},
		recv = proc(conn: ^nbio_tls.Connection, buf: []byte, cb: nbio_tls.IO_Callback, ud: rawptr, timeout: time.Duration) {
			ctx := (^Mock_TLS_Ctx)(conn.provider.ctx)
			n, _ := bytes.buffer_read(&ctx.echo_buf, buf)
			if n == 0 {
				cb(conn, 0, nbio_tls.TLS_Error.Close_Notify, ud)
				return
			}
			cb(conn, n, nil, ud)
		},
		close = proc(conn: ^nbio_tls.Connection, cb: nbio_tls.Callback, ud: rawptr, timeout: time.Duration) {
			if cb != nil { cb(conn, nil, ud) }
		},
		cancel = proc(conn: ^nbio_tls.Connection) {
			ctx := (^Mock_TLS_Ctx)(conn.provider.ctx)
			ctx.cancel_calls += 1
		},
		sendfile = proc(conn: ^nbio_tls.Connection, file: nbio.Handle, offset, nbytes: int, cb: nbio_tls.IO_Callback, ud: rawptr, timeout: time.Duration) {
			ctx := (^Mock_TLS_Ctx)(conn.provider.ctx)
			ctx.sendfile_calls += 1
			ctx.last_sf_offset = offset
			ctx.last_sf_nbytes = nbytes
			sent := nbytes == nbio.SEND_ENTIRE_FILE ? 1234 : nbytes
			cb(conn, sent, nil, ud)
		},
		alpn_protocol = proc(_: ^nbio_tls.Connection) -> string {
			return "http/1.1"
		},
	}

	return {ctx = ctx, vtable = &VTABLE}
}

@(test)
test_pluggable_provider_vtable :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	ctx: Mock_TLS_Ctx
	bytes.buffer_init_allocator(&ctx.echo_buf, 0, 64, context.allocator)
	defer bytes.buffer_destroy(&ctx.echo_buf)

	prov := mock_tls_provider(&ctx)

	// Embedded NUL is rejected in `connection_init`, while empty hostname is allowed
	// (enabling future server-side providers using the same unified interface).
	conn: nbio_tls.Connection
	nul_err := nbio_tls.connection_init(&conn, prov, {}, "bad\x00host")
	testing.expect_value(t, nul_err, nbio_tls.Error(nbio_tls.TLS_Error.Invalid_Hostname))
	testing.expect_value(t, conn.provider.vtable, nil)

	srv_err := nbio_tls.connection_init(&conn, prov, {})
	testing.expect_value(t, srv_err, nil)
	testing.expect_value(t, ctx.last_init_host, "")
	nbio_tls.destroy(&conn)

	init_err := nbio_tls.connection_init(&conn, prov, {}, "example.com")
	testing.expect_value(t, init_err, nil)
	testing.expect_value(t, ctx.last_init_host, "example.com")

	hs_ok := false
	nbio_tls.handshake(&conn, proc(_: ^nbio_tls.Connection, err: nbio_tls.Error, ud: rawptr) {
		if err == nil { (^bool)(ud)^ = true }
	}, &hs_ok)
	testing.expect(t, hs_ok)
	testing.expect_value(t, ctx.handshakes, 1)
	testing.expect_value(t, nbio_tls.alpn_protocol(&conn), "http/1.1")

	// Scatter/gather `send` overload (`[][]byte`).
	sent := 0
	bufs := [2][]byte{transmute([]byte)string("hello "), transmute([]byte)string("tls")}
	nbio_tls.send(&conn, bufs[:], proc(_: ^nbio_tls.Connection, n: int, err: nbio_tls.Error, ud: rawptr) {
		if err == nil { (^int)(ud)^ = n }
	}, &sent)
	testing.expect_value(t, sent, 9)

	// Single-slice `send` overload (`[]byte`).
	sent2 := 0
	nbio_tls.send(&conn, transmute([]byte)string("!"), proc(_: ^nbio_tls.Connection, n: int, err: nbio_tls.Error, ud: rawptr) {
		if err == nil { (^int)(ud)^ = n }
	}, &sent2)
	testing.expect_value(t, sent2, 1)

	recv_buf: [32]byte
	got := 0
	nbio_tls.recv(&conn, recv_buf[:], proc(_: ^nbio_tls.Connection, n: int, err: nbio_tls.Error, ud: rawptr) {
		if err == nil { (^int)(ud)^ = n }
	}, &got)
	testing.expect_value(t, string(recv_buf[:got]), "hello tls!")

	// EOF / Close_Notify on empty buffer.
	eof_err: nbio_tls.Error
	nbio_tls.recv(&conn, recv_buf[:], proc(_: ^nbio_tls.Connection, _: int, err: nbio_tls.Error, ud: rawptr) {
		(^nbio_tls.Error)(ud)^ = err
	}, &eof_err)
	testing.expect_value(t, eof_err, nbio_tls.Error(nbio_tls.TLS_Error.Close_Notify))

	// Optional sendfile with default `SEND_ENTIRE_FILE` and explicit range.
	sf_sent := 0
	nbio_tls.sendfile(&conn, {}, proc(_: ^nbio_tls.Connection, n: int, err: nbio_tls.Error, ud: rawptr) {
		if err == nil { (^int)(ud)^ = n }
	}, &sf_sent)
	testing.expect_value(t, sf_sent, 1234)
	testing.expect_value(t, ctx.last_sf_offset, 0)
	testing.expect_value(t, ctx.last_sf_nbytes, nbio.SEND_ENTIRE_FILE)

	nbio_tls.sendfile(&conn, {}, proc(_: ^nbio_tls.Connection, n: int, err: nbio_tls.Error, ud: rawptr) {
		if err == nil { (^int)(ud)^ = n }
	}, &sf_sent, offset = 64, nbytes = 4096, timeout = time.Second)
	testing.expect_value(t, sf_sent, 4096)
	testing.expect_value(t, ctx.last_sf_offset, 64)
	testing.expect_value(t, ctx.last_sf_nbytes, 4096)
	testing.expect_value(t, ctx.sendfile_calls, 2)

	// Invalid negative sendfile arguments (other than SEND_ENTIRE_FILE).
	sf_err: nbio_tls.Error
	nbio_tls.sendfile(&conn, {}, proc(_: ^nbio_tls.Connection, _: int, err: nbio_tls.Error, ud: rawptr) {
		(^nbio_tls.Error)(ud)^ = err
	}, &sf_err, offset = -1, nbytes = 16)
	testing.expect_value(t, sf_err, nbio_tls.Error(nbio_tls.TLS_Error.Backend_Error))

	sf_err = nil
	nbio_tls.sendfile(&conn, {}, proc(_: ^nbio_tls.Connection, _: int, err: nbio_tls.Error, ud: rawptr) {
		(^nbio_tls.Error)(ud)^ = err
	}, &sf_err, offset = 0, nbytes = -2)
	testing.expect_value(t, sf_err, nbio_tls.Error(nbio_tls.TLS_Error.Backend_Error))

	// Optional cancel hook.
	nbio_tls.cancel(&conn)
	testing.expect_value(t, ctx.cancel_calls, 1)

	nbio_tls.close(&conn)
	nbio_tls.destroy(&conn)
	nbio_tls.destroy(&conn) // Double destroy is safe.
	nbio_tls.destroy(&prov)
	nbio_tls.destroy(&prov) // Double destroy is safe (provider zeroed).
	testing.expect_value(t, ctx.destroy_calls, 1)
}

// --- `core_tls_provider` shared conformance tests ---

_core_tls_backend :: proc() -> suite.Backend {
	return {
		name           = "core_tls",
		caps           = {.Custom_CA, .ALPN},
		min_server_ver = .TLS_1_3,
		make_provider  = proc(opts: suite.Provider_Opts, allocator := context.allocator) -> (prov: nbio_tls.Provider, extra: rawptr, err: nbio_tls.Error) {
			store: ^cert_store.Store
			if len(opts.ca_pem) > 0 {
				store = new(cert_store.Store, allocator)
				cert_store.init(store, allocator)
				if aerr := cert_store.append_pem(store, transmute([]byte)opts.ca_pem); aerr != nil {
					cert_store.destroy(store)
					free(store, allocator)
					return {}, nil, nbio_tls.TLS_Error.Certificate_Invalid
				}
			}

			alpn: [dynamic]crypto_tls.Alpn_Protocols
			defer delete(alpn)
			for proto in opts.alpn_protocols {
				switch proto {
				case "http/1.1": append(&alpn, crypto_tls.Alpn_Protocols.Http_1_1)
				case "h2":       append(&alpn, crypto_tls.Alpn_Protocols.Http_2)
				}
			}

			prov, err = nbio_tls.core_tls_provider({
				cert_store         = store,
				alpn_protocols     = alpn[:],
				unsafe_skip_verify = opts.unsafe_skip_verify,
			}, allocator)
			if err != nil && store != nil {
				cert_store.destroy(store)
				free(store, allocator)
				return {}, nil, err
			}
			return prov, store, err
		},
		destroy_extra = proc(extra: rawptr, allocator := context.allocator) {
			store := (^cert_store.Store)(extra)
			cert_store.destroy(store)
			free(store, allocator)
		},
	}
}

@(test)
test_core_tls_provider_lifecycle :: proc(t: ^testing.T) {
	suite.run_provider_lifecycle(t, _core_tls_backend())
}

@(test)
test_core_tls_handshake_timeout :: proc(t: ^testing.T) {
	suite.run_handshake_timeout(t, _core_tls_backend())
}

@(test)
test_core_tls_echo_scatter_and_pipelined_sends :: proc(t: ^testing.T) {
	suite.run_echo_scatter_and_pipelined_sends(t, _core_tls_backend())
}

@(test)
test_core_tls_large_send_backpressure :: proc(t: ^testing.T) {
	suite.run_large_send_backpressure(t, _core_tls_backend())
}

@(test)
test_core_tls_close_notify_vs_abrupt_eof :: proc(t: ^testing.T) {
	suite.run_close_notify_vs_abrupt_eof(t, _core_tls_backend())
}

@(test)
test_core_tls_nonfatal_recv_timeout :: proc(t: ^testing.T) {
	suite.run_nonfatal_recv_timeout(t, _core_tls_backend())
}

@(test)
test_core_tls_certificate_verification :: proc(t: ^testing.T) {
	suite.run_certificate_verification(t, _core_tls_backend())
}

@(test)
test_core_tls_alpn :: proc(t: ^testing.T) {
	suite.run_alpn_and_ip_san(t, _core_tls_backend())
}

// --- `core_tls_provider`-specific tests ---

@(test)
test_core_tls_early_handshake_failure_closes_socket :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	listener, lerr := net.listen_tcp({address = net.IP4_Loopback, port = 0})
	testing.expect_value(t, lerr, nil)
	if lerr != nil { return }
	defer net.close(listener)

	ep, berr := net.bound_endpoint(listener)
	testing.expect_value(t, berr, nil)
	if berr != nil { return }

	client_sock, derr := net.dial_tcp(ep)
	testing.expect_value(t, derr, nil)
	if derr != nil { return }

	server_sock, _, aerr := net.accept_tcp(listener)
	testing.expect_value(t, aerr, nil)
	defer if aerr == nil { net.close(server_sock) }

	prov, perr := nbio_tls.core_tls_provider({unsafe_skip_verify = true})
	testing.expect_value(t, perr, nil)
	defer nbio_tls.destroy(&prov)

	// >255-byte hostname fails inside `crypto_tls.client_handshake` before `socket.fd` is assigned.
	// `destroy(&conn)` must close `client_sock` directly rather than calling `crypto_tls.close` on fd 0.
	long_host := strings.repeat("a", 300)
	defer delete(long_host)

	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()

	conn: nbio_tls.Connection
	cerr := nbio_tls.connection_init(&conn, prov, client_sock, long_host)
	testing.expect_value(t, cerr, nil)

	hs_err: nbio_tls.Error
	nbio_tls.handshake(&conn, proc(_: ^nbio_tls.Connection, err: nbio_tls.Error, ud: rawptr) {
		(^nbio_tls.Error)(ud)^ = err
	}, &hs_err, timeout = 50 * time.Millisecond)
	testing.expect_value(t, nbio.run(), nil)
	testing.expect_value(t, hs_err, nbio_tls.Error(nbio_tls.TLS_Error.Invalid_Hostname))

	nbio_tls.destroy(&conn)
	testing.expect_value(t, conn.socket, net.TCP_Socket{})
	testing.expect_value(t, nbio.run(), nil)

	// Verify server observes client socket close (EOF, 0 bytes read) rather than hanging.
	_ = net.set_option(server_sock, .Receive_Timeout, 200 * time.Millisecond)
	probe: [1]byte
	n, rerr := net.recv_tcp(server_sock, probe[:])
	testing.expect_value(t, rerr, nil)
	testing.expect_value(t, n, 0)
}

@(test)
test_core_tls_destroy_cancels_pending_tick :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()

	prov, perr := nbio_tls.core_tls_provider({unsafe_skip_verify = true})
	testing.expect_value(t, perr, nil)
	defer nbio_tls.destroy(&prov)

	conn: nbio_tls.Connection
	testing.expect_value(t, nbio_tls.connection_init(&conn, prov, {}, "localhost"), nil)

	called := false
	nbio_tls.send(&conn, transmute([]byte)string("hello"), proc(_: ^nbio_tls.Connection, _: int, _: nbio_tls.Error, ud: rawptr) {
		(^bool)(ud)^ = true
	}, &called)
	buf: [16]byte
	nbio_tls.recv(&conn, buf[:], proc(_: ^nbio_tls.Connection, _: int, _: nbio_tls.Error, ud: rawptr) {
		(^bool)(ud)^ = true
	}, &called)

	nbio_tls.destroy(&conn)
	testing.expect_value(t, nbio.run(), nil)
	testing.expect(t, !called)
}

@(test)
test_core_tls_idle_value_move :: proc(t: ^testing.T) {
	suite.run_idle_value_move(t, _core_tls_backend())
}

@(test)
test_core_tls_stalled_recv_and_send_timeout :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()

	srv, srv_ok := suite.test_server_start(t, .Stall_Reads, num_conns = 1, delay = 2 * time.Second, min_ver = .TLS_1_3)
	if !srv_ok { return }
	defer suite.test_server_destroy(srv)

	prov, perr := nbio_tls.core_tls_provider({unsafe_skip_verify = true})
	testing.expect_value(t, perr, nil)
	defer nbio_tls.destroy(&prov)

	chunk := make([]byte, 256 * 1024)
	defer delete(chunk)

	Ctx :: struct {
		t:            ^testing.T,
		prov:         nbio_tls.Provider,
		conn:         nbio_tls.Connection,
		chunk:        []byte,
		rbuf:         [16]byte,
		recv_err:     nbio_tls.Error,
		send_err:     nbio_tls.Error,
		recv_elapsed: time.Duration,
		send_elapsed: time.Duration,
		start:        time.Time,
	}

	pump_send :: proc(conn: ^nbio_tls.Connection, _: int, serr: nbio_tls.Error, ud: rawptr) {
		ctx := (^Ctx)(ud)
		if serr != nil {
			ctx.send_elapsed = time.since(ctx.start)
			ctx.send_err     = serr
			nbio_tls.destroy(conn)
			return
		}
		if time.since(ctx.start) > 3 * time.Second {
			nbio_tls.destroy(conn)
			return
		}
		nbio_tls.send(conn, ctx.chunk, pump_send, ctx, timeout = 30 * time.Millisecond)
	}
	on_recv :: proc(conn: ^nbio_tls.Connection, _: int, err: nbio_tls.Error, ud: rawptr) {
		ctx := (^Ctx)(ud)
		ctx.recv_elapsed = time.since(ctx.start)
		ctx.recv_err     = err

		ctx.start = time.now()
		nbio_tls.send(conn, ctx.chunk, pump_send, ctx, timeout = 30 * time.Millisecond)
	}
	on_handshake :: proc(conn: ^nbio_tls.Connection, err: nbio_tls.Error, ud: rawptr) {
		ctx := (^Ctx)(ud)
		testing.expect_value(ctx.t, err, nil)
		if err != nil { nbio_tls.destroy(conn); return }

		ctx.start = time.now()
		nbio_tls.recv(conn, ctx.rbuf[:], on_recv, ctx, timeout = 40 * time.Millisecond)
	}
	on_dial :: proc(op: ^nbio.Operation, ctx: ^Ctx) {
		testing.expect_value(ctx.t, op.dial.err, nil)
		if op.dial.err != nil { return }
		if nbio_tls.connection_init(&ctx.conn, ctx.prov, op.dial.socket, "localhost") != nil {
			nbio.close(op.dial.socket)
			return
		}
		nbio_tls.handshake(&ctx.conn, on_handshake, ctx, timeout = 2 * time.Second)
	}

	ctx := Ctx{t = t, prov = prov, chunk = chunk}
	nbio.dial_poly(srv.ep, &ctx, on_dial)

	testing.expect_value(t, nbio.run(), nil)
	testing.expect_value(t, ctx.recv_err, nbio_tls.Error(nbio_tls.TLS_Error.Timeout))
	testing.expect(t, ctx.recv_elapsed < time.Second)
	testing.expect_value(t, ctx.send_err, nbio_tls.Error(nbio_tls.TLS_Error.Timeout))
	testing.expect(t, ctx.send_elapsed < 3 * time.Second)
}
