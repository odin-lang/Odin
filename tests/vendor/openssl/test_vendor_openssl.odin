#+build !js
package test_vendor_openssl

import "core:nbio"
import nbio_tls "core:nbio/tls"
import "core:os"
import "core:path/filepath"
import "core:testing"
import "core:time"
import "vendor:openssl"

import suite "../../core/nbio/tls/suite"

_openssl_backend :: proc() -> suite.Backend {
	return {
		name           = "openssl",
		caps           = {.Nonblocking, .Custom_CA, .Detailed_Cert_Errors, .ALPN, .IP_SAN, .Sendfile_KTLS},
		min_server_ver = .TLS_1_2,
		make_provider  = proc(opts: suite.Provider_Opts, allocator := context.allocator) -> (prov: nbio_tls.Provider, extra: rawptr, err: nbio_tls.Error) {
			prov, err = openssl.nbio_tls_provider({
				ca_file            = opts.ca_file,
				alpn_protocols     = opts.alpn_protocols,
				unsafe_skip_verify = opts.unsafe_skip_verify,
			}, allocator)
			return prov, nil, err
		},
	}
}

// --- Shared `nbio/tls` conformance suite ---

@(test)
test_openssl_provider_lifecycle :: proc(t: ^testing.T) {
	suite.run_provider_lifecycle(t, _openssl_backend())
}

@(test)
test_openssl_nonblocking_handshake_timeout_and_timer :: proc(t: ^testing.T) {
	suite.run_handshake_timeout(t, _openssl_backend())
}

@(test)
test_openssl_cancel_close_destroy_mid_handshake :: proc(t: ^testing.T) {
	suite.run_cancel_close_destroy_mid_handshake(t, _openssl_backend())
}

@(test)
test_openssl_nonblocking_echo_scatter_and_pipelined_sends :: proc(t: ^testing.T) {
	suite.run_echo_scatter_and_pipelined_sends(t, _openssl_backend())
}

@(test)
test_openssl_nonblocking_large_send_backpressure :: proc(t: ^testing.T) {
	suite.run_large_send_backpressure(t, _openssl_backend())
}

@(test)
test_openssl_close_notify_vs_abrupt_eof :: proc(t: ^testing.T) {
	suite.run_close_notify_vs_abrupt_eof(t, _openssl_backend())
}

@(test)
test_openssl_nonfatal_recv_timeout :: proc(t: ^testing.T) {
	suite.run_nonfatal_recv_timeout(t, _openssl_backend())
}

@(test)
test_openssl_cancel_and_destroy_mid_io :: proc(t: ^testing.T) {
	suite.run_cancel_and_destroy_mid_io(t, _openssl_backend())
}

@(test)
test_openssl_certificate_verification :: proc(t: ^testing.T) {
	suite.run_certificate_verification(t, _openssl_backend())
}

@(test)
test_openssl_alpn_and_ip_san_verification :: proc(t: ^testing.T) {
	suite.run_alpn_and_ip_san(t, _openssl_backend())
}

@(test)
test_openssl_concurrent_connections :: proc(t: ^testing.T) {
	suite.run_concurrent_connections(t, _openssl_backend())
}

@(test)
test_openssl_send_timeout_at_zero_marks_tx_corrupted :: proc(t: ^testing.T) {
	suite.run_send_timeout_at_zero_marks_tx_corrupted(t, _openssl_backend())
}

@(test)
test_openssl_rx_timeout_not_starved_by_ready_tx :: proc(t: ^testing.T) {
	suite.run_rx_timeout_not_starved_by_ready_tx(t, _openssl_backend())
}

@(test)
test_openssl_idle_value_move :: proc(t: ^testing.T) {
	suite.run_idle_value_move(t, _openssl_backend())
}

// --- `vendor:openssl`-specific tests ---

@(test)
test_openssl_hostnames_and_escape_hatches :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	prov, err := openssl.nbio_tls_provider({unsafe_skip_verify = true})
	testing.expect_value(t, err, nil)
	defer nbio_tls.destroy(&prov)

	// Invalid hostnames (host:port, bracketed IP) are rejected cleanly with zero leaks.
	bad_conn: nbio_tls.Connection
	testing.expect_value(t, nbio_tls.connection_init(&bad_conn, prov, {}, "127.0.0.1:443"), nbio_tls.Error(nbio_tls.TLS_Error.Invalid_Hostname))
	testing.expect_value(t, nbio_tls.connection_init(&bad_conn, prov, {}, "example.com:443"), nbio_tls.Error(nbio_tls.TLS_Error.Invalid_Hostname))
	testing.expect_value(t, nbio_tls.connection_init(&bad_conn, prov, {}, "[::1]"), nbio_tls.Error(nbio_tls.TLS_Error.Invalid_Hostname))
	testing.expect_value(t, nbio_tls.connection_init(&bad_conn, prov, {}, "[::1]:443"), nbio_tls.Error(nbio_tls.TLS_Error.Invalid_Hostname))

	// Escape hatches return the underlying OpenSSL handles.
	testing.expect(t, openssl.provider_ssl_ctx(prov) != nil)
	testing.expect(t, openssl.provider_ssl_ctx({}) == nil)

	conn: nbio_tls.Connection
	testing.expect_value(t, nbio_tls.connection_init(&conn, prov, {}, "example.com"), nil)
	testing.expect(t, openssl.connection_ssl(&conn) != nil)
	nbio_tls.destroy(&conn)

	// IP literals init (must not set SNI).
	ip_conn: nbio_tls.Connection
	testing.expect_value(t, nbio_tls.connection_init(&ip_conn, prov, {}, "127.0.0.1"), nil)
	nbio_tls.destroy(&ip_conn)
	testing.expect_value(t, nbio_tls.connection_init(&ip_conn, prov, {}, "::1"), nil)
	nbio_tls.destroy(&ip_conn)
}

@(test)
test_openssl_sendfile_ktls_or_unsupported :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 15 * time.Second)
	testing.expect_value(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()

	CONTENT :: "hello-ktls-sendfile-world!"
	tmp_dir, terr := os.temp_dir(context.allocator)
	testing.expect_value(t, terr, nil)
	defer delete(tmp_dir)
	file_path, jerr := filepath.join({tmp_dir, "odin_test_openssl_sf.txt"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(file_path)
	testing.expect_value(t, os.write_entire_file(file_path, transmute([]byte)string(CONTENT)), nil)
	defer os.remove(file_path)

	fh, ferr := nbio.open_sync(file_path)
	testing.expect_value(t, ferr, nil)
	if ferr != nil { return }
	defer {
		nbio.close(fh)
		_ = nbio.run()
	}

	srv, ok := suite.test_server_start(t, .Echo_Clean_Close, num_conns = 1)
	if !ok { return }
	defer suite.test_server_destroy(srv)

	prov, perr := openssl.nbio_tls_provider({unsafe_skip_verify = true})
	testing.expect_value(t, perr, nil)
	defer nbio_tls.destroy(&prov)

	Ctx :: struct {
		t:           ^testing.T,
		prov:        nbio_tls.Provider,
		conn:        nbio_tls.Connection,
		file:        nbio.Handle,
		sent:        int,
		unsupported: bool,
		rbuf:        [64]byte,
		got:         int,
		done:        bool,
	}
	ctx := Ctx{t = t, prov = prov, file = fh}

	nbio.dial_poly(srv.ep, &ctx, proc(op: ^nbio.Operation, ctx: ^Ctx) {
		if op.dial.err != nil { return }
		if nbio_tls.connection_init(&ctx.conn, ctx.prov, op.dial.socket, "localhost") != nil {
			nbio.close(op.dial.socket)
			return
		}
		nbio_tls.handshake(&ctx.conn, proc(conn: ^nbio_tls.Connection, err: nbio_tls.Error, ud: rawptr) {
			ctx := (^Ctx)(ud)
			testing.expect_value(ctx.t, err, nil)
			if err != nil { nbio_tls.destroy(conn); return }

			// Exercise `nbio.SEND_ENTIRE_FILE` default: either sends via KTLS or cleanly returns `.Unsupported`.
			nbio_tls.sendfile(conn, ctx.file, proc(conn: ^nbio_tls.Connection, n: int, err: nbio_tls.Error, ud: rawptr) {
				ctx := (^Ctx)(ud)
				if err == nbio_tls.Error(nbio_tls.TLS_Error.Unsupported) {
					ctx.unsupported = true
					ctx.done        = true
					nbio_tls.destroy(conn)
					return
				}
				testing.expect_value(ctx.t, err, nil)
				ctx.sent = n
				if n == 0 || err != nil {
					ctx.done = true
					nbio_tls.destroy(conn)
					return
				}
				nbio_tls.recv(conn, ctx.rbuf[:], proc(conn: ^nbio_tls.Connection, rn: int, rerr: nbio_tls.Error, ud: rawptr) {
					ctx := (^Ctx)(ud)
					testing.expect_value(ctx.t, rerr, nil)
					ctx.got  = rn
					ctx.done = true
					nbio_tls.destroy(conn)
				}, ctx, timeout = 2 * time.Second)
			}, ctx, timeout = 2 * time.Second)
		}, ctx, timeout = 2 * time.Second)
	})

	testing.expect_value(t, nbio.run(), nil)
	testing.expect(t, ctx.done)
	if !ctx.unsupported {
		expected := CONTENT
		testing.expect_value(t, ctx.sent, len(expected))
		testing.expect_value(t, string(ctx.rbuf[:ctx.got]), expected[:ctx.got])
	}
}
