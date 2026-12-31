#+build !js
package nbio_tls_test_suite

import "core:c"
import "core:dynlib"
import "core:log"
import nbio_tls "core:nbio/tls"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

Backend_Cap :: enum {
	// Async non-reentrant callbacks, concurrent timer during handshake,
	// cancel/close/destroy mid-op, full-duplex concurrent RX+TX, multiplexed connections.
	Nonblocking,
	// Supports trusting an in-memory / file PEM root CA certificate.
	Custom_CA,
	// Distinguishes `Certificate_Unknown_CA` and `Certificate_Hostname_Mismatch` from `Certificate_Invalid`.
	Detailed_Cert_Errors,
	// Supports ALPN negotiation (`nbio_tls.alpn_protocol`).
	ALPN,
	// Supports IP literal SAN verification (e.g. `"127.0.0.1"`).
	IP_SAN,
	// Optional KTLS sendfile; when absent, `sendfile` must return `TLS_Error.Unsupported`.
	Sendfile_KTLS,
}

Protocol_Version :: enum u16 {
	Default = 0,
	TLS_1_2 = 0x0303,
	TLS_1_3 = 0x0304,
}

Provider_Opts :: struct {
	unsafe_skip_verify: bool,
	ca_pem:             string,
	ca_file:            string,
	alpn_protocols:     []string,
}

// Describes a `core:nbio/tls` provider backend for the shared conformance suite.
// `extra` (returned by `make_provider` and cleaned up by `destroy_extra`) lets backends
// own auxiliary state such as a `^cert_store.Store` for the lifetime of the provider.
Backend :: struct {
	name:           string,
	caps:           bit_set[Backend_Cap],
	min_server_ver: Protocol_Version,
	make_provider:  proc(opts: Provider_Opts, allocator := context.allocator) -> (prov: nbio_tls.Provider, extra: rawptr, err: nbio_tls.Error),
	destroy_extra:  proc(extra: rawptr, allocator := context.allocator),
}

// Self-signed ECDSA P-256 test certificate for CN=localhost, SAN=DNS:localhost,IP:127.0.0.1 (valid 2020-2120).
TEST_CERT_PEM ::
	"-----BEGIN CERTIFICATE-----\n" +
	"MIIBnDCCAUGgAwIBAgIUOtTIPchx1kdVJPMD+v2qeHvL32swCgYIKoZIzj0EAwIw\n" +
	"FDESMBAGA1UEAwwJbG9jYWxob3N0MCAXDTIwMDEwMTAwMDAwMFoYDzIxMjAwMTAx\n" +
	"MDAwMDAwWjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwWTATBgcqhkjOPQIBBggqhkjO\n" +
	"PQMBBwNCAARCebwpMokh7DQUx2GzSkktNhpZl4Sj+dC35QyZyxxk9VLcEwpi7ph2\n" +
	"GHyJ5A8rDfHZwBnH6Iivy+lHewsPWOppo28wbTAdBgNVHQ4EFgQUL45i6eaw5HV6\n" +
	"7WT0HAO3ljZzWCswHwYDVR0jBBgwFoAUL45i6eaw5HV67WT0HAO3ljZzWCswDwYD\n" +
	"VR0TAQH/BAUwAwEB/zAaBgNVHREEEzARgglsb2NhbGhvc3SHBH8AAAEwCgYIKoZI\n" +
	"zj0EAwIDSQAwRgIhAOwDFj1S2svavNaZmT4dyoDEH/vDLyCK771JQGH3+iQeAiEA\n" +
	"zvc4pZeHEoTW6nLC4tIDa8Vrd3ZlV9doiFC2Eatyci0=\n" +
	"-----END CERTIFICATE-----\n"

TEST_KEY_PEM ::
	"-----BEGIN PRIVATE KEY-----\n" +
	"MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg93KahS8uPaTT3Xmv\n" +
	"PWmqr4u51FHe8kHm0AHZK1IFf/OhRANCAARCebwpMokh7DQUx2GzSkktNhpZl4Sj\n" +
	"+dC35QyZyxxk9VLcEwpi7ph2GHyJ5A8rDfHZwBnH6Iivy+lHewsPWOpp\n" +
	"-----END PRIVATE KEY-----\n"

// --- Dynamically loaded OpenSSL symbols for the in-process test TLS server ---

_SSL_CTRL_SET_MIN_PROTO_VERSION :: 123
_SSL_CTRL_SET_MAX_PROTO_VERSION :: 124

_SSL_TLSEXT_ERR_OK      :: 0
_SSL_TLSEXT_ERR_NOACK   :: 3
_OPENSSL_NPN_NEGOTIATED :: 1

_SSL_alpn_select_cb :: #type proc "c" (
	ssl:    rawptr,
	out:    ^[^]u8,
	outlen: ^u8,
	in_buf: [^]u8,
	inlen:  c.uint,
	arg:    rawptr,
) -> c.int

_OpenSSL_SSL_API :: struct {
	__handle:                   dynlib.Library,
	TLS_server_method:          proc "c" () -> rawptr,
	SSL_CTX_new:                proc "c" (method: rawptr) -> rawptr,
	SSL_CTX_free:               proc "c" (ctx: rawptr),
	SSL_CTX_ctrl:               proc "c" (ctx: rawptr, cmd: c.int, larg: c.long, parg: rawptr) -> c.long,
	SSL_CTX_set_alpn_select_cb: proc "c" (ctx: rawptr, cb: _SSL_alpn_select_cb, arg: rawptr),
	SSL_select_next_proto:      proc "c" (out: ^[^]u8, outlen: ^u8, server: [^]u8, server_len: c.uint, client: [^]u8, client_len: c.uint) -> c.int,
	SSL_CTX_use_certificate:    proc "c" (ctx: rawptr, x: rawptr) -> c.int,
	SSL_CTX_use_PrivateKey:     proc "c" (ctx: rawptr, pkey: rawptr) -> c.int,
	SSL_new:                    proc "c" (ctx: rawptr) -> rawptr,
	SSL_free:                   proc "c" (ssl: rawptr),
	SSL_set_fd:                 proc "c" (ssl: rawptr, fd: c.int) -> c.int,
	SSL_accept:                 proc "c" (ssl: rawptr) -> c.int,
	SSL_read:                   proc "c" (ssl: rawptr, buf: rawptr, num: c.int) -> c.int,
	SSL_write:                  proc "c" (ssl: rawptr, buf: rawptr, num: c.int) -> c.int,
	SSL_shutdown:               proc "c" (ssl: rawptr) -> c.int,
}

_OpenSSL_Crypto_API :: struct {
	__handle:                dynlib.Library,
	BIO_new_mem_buf:         proc "c" (buf: rawptr, len: c.int) -> rawptr,
	BIO_free:                proc "c" (a: rawptr) -> c.int,
	PEM_read_bio_X509:       proc "c" (bp: rawptr, x: ^rawptr, cb: rawptr, u: rawptr) -> rawptr,
	PEM_read_bio_PrivateKey: proc "c" (bp: rawptr, x: ^rawptr, cb: rawptr, u: rawptr) -> rawptr,
	X509_free:               proc "c" (a: rawptr),
	EVP_PKEY_free:           proc "c" (pkey: rawptr),
}

_openssl_once:   sync.Once
_openssl_loaded: bool
_ssl_api:        _OpenSSL_SSL_API
_crypto_api:     _OpenSSL_Crypto_API

_try_load_symbols :: proc(table: ^$T, candidates: []string) -> bool {
	for path in candidates {
		count, ok := dynlib.initialize_symbols(table, path)
		if ok && count > 0 {
			return true
		}
		if table.__handle != nil {
			dynlib.unload_library(table.__handle)
			table^ = {}
		}
	}
	return false
}

_init_openssl :: proc() {
	when ODIN_OS == .Darwin {
		crypto_candidates := []string{
			"libcrypto.4.dylib",
			"/opt/homebrew/opt/openssl@4/lib/libcrypto.4.dylib",
			"/usr/local/opt/openssl@4/lib/libcrypto.4.dylib",
			"libcrypto.3.dylib",
			"/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib",
			"/usr/local/opt/openssl@3/lib/libcrypto.3.dylib",
			"libcrypto.dylib",
		}
		ssl_candidates := []string{
			"libssl.4.dylib",
			"/opt/homebrew/opt/openssl@4/lib/libssl.4.dylib",
			"/usr/local/opt/openssl@4/lib/libssl.4.dylib",
			"libssl.3.dylib",
			"/opt/homebrew/opt/openssl@3/lib/libssl.3.dylib",
			"/usr/local/opt/openssl@3/lib/libssl.3.dylib",
			"libssl.dylib",
		}
	} else when ODIN_OS == .Windows {
		when ODIN_ARCH == .amd64 {
			crypto_candidates := []string{
				"libcrypto-4-x64.dll",
				"libcrypto-4.dll",
				"libcrypto-3-x64.dll",
				"libcrypto-3.dll",
				"libcrypto-1_1-x64.dll",
				`C:\Program Files\OpenSSL-Win64\bin\libcrypto-4-x64.dll`,
				`C:\Program Files\OpenSSL\bin\libcrypto-4-x64.dll`,
				`C:\Program Files\OpenSSL-Win64\bin\libcrypto-3-x64.dll`,
				`C:\Program Files\OpenSSL\bin\libcrypto-3-x64.dll`,
			}
			ssl_candidates := []string{
				"libssl-4-x64.dll",
				"libssl-4.dll",
				"libssl-3-x64.dll",
				"libssl-3.dll",
				"libssl-1_1-x64.dll",
				`C:\Program Files\OpenSSL-Win64\bin\libssl-4-x64.dll`,
				`C:\Program Files\OpenSSL\bin\libssl-4-x64.dll`,
				`C:\Program Files\OpenSSL-Win64\bin\libssl-3-x64.dll`,
				`C:\Program Files\OpenSSL\bin\libssl-3-x64.dll`,
			}
		} else when ODIN_ARCH == .i386 {
			crypto_candidates := []string{
				"libcrypto-4.dll",
				"libcrypto-3.dll",
				"libcrypto-1_1.dll",
				`C:\Program Files (x86)\OpenSSL-Win32\bin\libcrypto-4.dll`,
				`C:\Program Files (x86)\OpenSSL\bin\libcrypto-4.dll`,
				`C:\Program Files (x86)\OpenSSL-Win32\bin\libcrypto-3.dll`,
				`C:\Program Files (x86)\OpenSSL\bin\libcrypto-3.dll`,
			}
			ssl_candidates := []string{
				"libssl-4.dll",
				"libssl-3.dll",
				"libssl-1_1.dll",
				`C:\Program Files (x86)\OpenSSL-Win32\bin\libssl-4.dll`,
				`C:\Program Files (x86)\OpenSSL\bin\libssl-4.dll`,
				`C:\Program Files (x86)\OpenSSL-Win32\bin\libssl-3.dll`,
				`C:\Program Files (x86)\OpenSSL\bin\libssl-3.dll`,
			}
		} else {
			crypto_candidates := []string{
				"libcrypto-4-arm64.dll",
				"libcrypto-4.dll",
				"libcrypto-3-arm64.dll",
				"libcrypto-3.dll",
				`C:\Program Files\OpenSSL-Win64-ARM\bin\libcrypto-4-arm64.dll`,
				`C:\Program Files\OpenSSL-Win64\bin\libcrypto-4-arm64.dll`,
				`C:\Program Files\OpenSSL-Win64-ARM\bin\libcrypto-3-arm64.dll`,
				`C:\Program Files\OpenSSL-Win64\bin\libcrypto-3-arm64.dll`,
			}
			ssl_candidates := []string{
				"libssl-4-arm64.dll",
				"libssl-4.dll",
				"libssl-3-arm64.dll",
				"libssl-3.dll",
				`C:\Program Files\OpenSSL-Win64-ARM\bin\libssl-4-arm64.dll`,
				`C:\Program Files\OpenSSL-Win64\bin\libssl-4-arm64.dll`,
				`C:\Program Files\OpenSSL-Win64-ARM\bin\libssl-3-arm64.dll`,
				`C:\Program Files\OpenSSL-Win64\bin\libssl-3-arm64.dll`,
			}
		}
	} else {
		crypto_candidates := []string{
			"libcrypto.so.4",
			"libcrypto.so.3",
			"libcrypto.so",
			"libcrypto.so.1.1",
		}
		ssl_candidates := []string{
			"libssl.so.4",
			"libssl.so.3",
			"libssl.so",
			"libssl.so.1.1",
		}
	}

	// Load libcrypto before libssl so Windows resolves libssl's libcrypto dependency
	// even when loaded from an explicit install path outside PATH.
	if !_try_load_symbols(&_crypto_api, crypto_candidates) {
		return
	}
	if !_try_load_symbols(&_ssl_api, ssl_candidates) {
		dynlib.unload_library(_crypto_api.__handle)
		_crypto_api = {}
		return
	}
	_ignore_sigpipe()
	_openssl_loaded = true
}

// Returns true if OpenSSL shared libraries were loaded for the in-process test TLS server.
// When false, E2E tests skip cleanly rather than failing to link or run.
openssl_server_available :: proc() -> bool {
	sync.once_do(&_openssl_once, _init_openssl)
	return _openssl_loaded
}

// --- In-process OpenSSL TLS test server ---

Server_Mode :: enum {
	Echo_Clean_Close,     // Echoes all bytes until client closes, then sends clean SSL_shutdown.
	Send_And_Clean_Close, // Sends payload then sends clean SSL_shutdown.
	Send_And_Abrupt_Drop, // Sends payload then closes TCP socket immediately without SSL_shutdown.
	Delayed_Send,         // Waits `delay` after handshake, then sends payload and shuts down cleanly.
	Drain_And_Echo_Count, // Reads `expect_bytes`, replies with fixed "OK" marker, clean shutdown.
	Stall_Reads,           // Completes handshake then sleeps `delay` without reading (fills client TX buffer).
	Slow_Drain_No_Reply,   // Reads chunks with `delay` sleep between chunks and never replies (keeps client TX waking up).
	HTTP_101_Upgrade_Echo, // Reads HTTP request, replies 101 Switching Protocols, then echoes encrypted bytes.
}

Test_TLS_Server :: struct {
	listener:     net.TCP_Socket,
	ep:           net.Endpoint,
	ssl_ctx:      rawptr,
	th:           ^thread.Thread,
	mode:         Server_Mode,
	num_conns:    int,
	payload:      string,
	delay:        time.Duration,
	expect_bytes: int,
	stop:         sync.Futex,
}

@(rodata)
_TEST_SERVER_ALPN := [?]u8{8, 'h', 't', 't', 'p', '/', '1', '.', '1'}

_test_alpn_select_cb :: proc "c" (
	_:      rawptr,
	out:    ^[^]u8,
	outlen: ^u8,
	in_buf: [^]u8,
	inlen:  c.uint,
	_:      rawptr,
) -> c.int {
	if _ssl_api.SSL_select_next_proto(out, outlen, raw_data(_TEST_SERVER_ALPN[:]), c.uint(len(_TEST_SERVER_ALPN)), in_buf, inlen) == _OPENSSL_NPN_NEGOTIATED {
		return _SSL_TLSEXT_ERR_OK
	}
	return _SSL_TLSEXT_ERR_NOACK
}

_make_server_ssl_ctx :: proc(min_ver := Protocol_Version.TLS_1_2, max_ver := Protocol_Version.Default) -> rawptr {
	method := _ssl_api.TLS_server_method()
	if method == nil { return nil }
	ctx := _ssl_api.SSL_CTX_new(method)
	if ctx == nil { return nil }

	_ = _ssl_api.SSL_CTX_ctrl(ctx, _SSL_CTRL_SET_MIN_PROTO_VERSION, c.long(min_ver), nil)
	if max_ver != .Default {
		_ = _ssl_api.SSL_CTX_ctrl(ctx, _SSL_CTRL_SET_MAX_PROTO_VERSION, c.long(max_ver), nil)
	}
	_ssl_api.SSL_CTX_set_alpn_select_cb(ctx, _test_alpn_select_cb, nil)

	cert_pem := TEST_CERT_PEM
	cert_bio := _crypto_api.BIO_new_mem_buf(raw_data(cert_pem), c.int(len(cert_pem)))
	if cert_bio == nil { _ssl_api.SSL_CTX_free(ctx); return nil }
	defer _crypto_api.BIO_free(cert_bio)

	cert := _crypto_api.PEM_read_bio_X509(cert_bio, nil, nil, nil)
	if cert == nil { _ssl_api.SSL_CTX_free(ctx); return nil }
	defer _crypto_api.X509_free(cert)

	key_pem := TEST_KEY_PEM
	key_bio := _crypto_api.BIO_new_mem_buf(raw_data(key_pem), c.int(len(key_pem)))
	if key_bio == nil { _ssl_api.SSL_CTX_free(ctx); return nil }
	defer _crypto_api.BIO_free(key_bio)

	pkey := _crypto_api.PEM_read_bio_PrivateKey(key_bio, nil, nil, nil)
	if pkey == nil { _ssl_api.SSL_CTX_free(ctx); return nil }
	defer _crypto_api.EVP_PKEY_free(pkey)

	if _ssl_api.SSL_CTX_use_certificate(ctx, cert) != 1 || _ssl_api.SSL_CTX_use_PrivateKey(ctx, pkey) != 1 {
		_ssl_api.SSL_CTX_free(ctx)
		return nil
	}
	return ctx
}

// Starts an in-process OpenSSL TLS test server.
// If OpenSSL shared libraries are not installed on this machine, logs a skip note and returns `(nil, false)`
// without failing `t`.
test_server_start :: proc(
	t: ^testing.T,
	mode: Server_Mode,
	num_conns := 1,
	payload := "",
	delay: time.Duration = 0,
	expect_bytes := 0,
	min_ver := Protocol_Version.TLS_1_2,
	max_ver := Protocol_Version.Default,
) -> (srv: ^Test_TLS_Server, ok: bool) {
	if !openssl_server_available() {
		log.info("[nbio/tls tests] OpenSSL shared library not found; skipping E2E TLS server test")
		return nil, false
	}

	listener, lerr := net.listen_tcp({address = net.IP4_Loopback, port = 0})
	testing.expect_value(t, lerr, nil)
	if lerr != nil { return nil, false }

	ep, berr := net.bound_endpoint(listener)
	testing.expect_value(t, berr, nil)
	if berr != nil { net.close(listener); return nil, false }

	ssl_ctx := _make_server_ssl_ctx(min_ver, max_ver)
	testing.expect(t, ssl_ctx != nil)
	if ssl_ctx == nil { net.close(listener); return nil, false }

	srv = new(Test_TLS_Server)
	srv^ = Test_TLS_Server{
		listener     = listener,
		ep           = ep,
		ssl_ctx      = ssl_ctx,
		mode         = mode,
		num_conns    = num_conns,
		payload      = payload,
		delay        = delay,
		expect_bytes = expect_bytes,
	}

	srv.th = thread.create_and_start_with_poly_data(srv, proc(s: ^Test_TLS_Server) {
		for _ in 0 ..< s.num_conns {
			client_sock, _, aerr := net.accept_tcp(s.listener)
			if aerr != nil { break }

			ssl := _ssl_api.SSL_new(s.ssl_ctx)
			if ssl == nil {
				net.close(client_sock)
				continue
			}
			_ = _ssl_api.SSL_set_fd(ssl, c.int(uintptr(client_sock)))
			if _ssl_api.SSL_accept(ssl) == 1 {
				switch s.mode {
				case .Echo_Clean_Close:
					buf: [16 * 1024]byte
					for {
						n := _ssl_api.SSL_read(ssl, &buf[0], c.int(len(buf)))
						if n <= 0 { break }
						off := 0
						for off < int(n) {
							w := _ssl_api.SSL_write(ssl, &buf[off], c.int(int(n) - off))
							if w <= 0 { break }
							off += int(w)
						}
					}
					_ = _ssl_api.SSL_shutdown(ssl)

				case .HTTP_101_Upgrade_Echo:
					buf: [16 * 1024]byte
					// Read request headers (single read is sufficient for test GET /upgrade).
					if _ssl_api.SSL_read(ssl, &buf[0], c.int(len(buf))) > 0 {
						resp := "HTTP/1.1 101 Switching Protocols\r\nUpgrade: raw-echo\r\nConnection: Upgrade\r\n\r\n"
						_ = _ssl_api.SSL_write(ssl, raw_data(resp), c.int(len(resp)))
						for {
							n := _ssl_api.SSL_read(ssl, &buf[0], c.int(len(buf)))
							if n <= 0 { break }
							off := 0
							for off < int(n) {
								w := _ssl_api.SSL_write(ssl, &buf[off], c.int(int(n) - off))
								if w <= 0 { break }
								off += int(w)
							}
						}
					}
					_ = _ssl_api.SSL_shutdown(ssl)

				case .Send_And_Clean_Close:
					if len(s.payload) > 0 {
						_ = _ssl_api.SSL_write(ssl, raw_data(s.payload), c.int(len(s.payload)))
					}
					_ = _ssl_api.SSL_shutdown(ssl)

				case .Send_And_Abrupt_Drop:
					if len(s.payload) > 0 {
						_ = _ssl_api.SSL_write(ssl, raw_data(s.payload), c.int(len(s.payload)))
					}
					// Intentionally omit SSL_shutdown to test unauthenticated TCP EOF (`TLS_Error.Closed`).

				case .Delayed_Send:
					if s.delay > 0 {
						_ = sync.futex_wait_with_timeout(&s.stop, 0, s.delay)
					}
					if sync.atomic_load(&s.stop) == 0 {
						if len(s.payload) > 0 {
							_ = _ssl_api.SSL_write(ssl, raw_data(s.payload), c.int(len(s.payload)))
						}
						_ = _ssl_api.SSL_shutdown(ssl)
					}

				case .Drain_And_Echo_Count:
					buf: [32 * 1024]byte
					total := 0
					for total < s.expect_bytes {
						n := _ssl_api.SSL_read(ssl, &buf[0], c.int(len(buf)))
						if n <= 0 { break }
						total += int(n)
					}
					if total == s.expect_bytes {
						ok_msg := "OK"
						_ = _ssl_api.SSL_write(ssl, raw_data(ok_msg), c.int(len(ok_msg)))
					}
					_ = _ssl_api.SSL_shutdown(ssl)

				case .Stall_Reads:
					if s.delay > 0 {
						_ = sync.futex_wait_with_timeout(&s.stop, 0, s.delay)
					} else {
						for sync.atomic_load(&s.stop) == 0 {
							sync.futex_wait(&s.stop, 0)
						}
					}

				case .Slow_Drain_No_Reply:
					buf: [16 * 1024]byte
					total := 0
					for s.expect_bytes == 0 || total < s.expect_bytes {
						n := _ssl_api.SSL_read(ssl, &buf[0], c.int(len(buf)))
						if n <= 0 { break }
						total += int(n)
						if s.delay > 0 {
							time.sleep(s.delay)
						}
					}
					_ = _ssl_api.SSL_shutdown(ssl)
				}
			}
			_ssl_api.SSL_free(ssl)
			net.close(client_sock)
		}
	})
	return srv, true
}

test_server_destroy :: proc(srv: ^Test_TLS_Server) {
	if srv == nil { return }
	sync.atomic_store(&srv.stop, 1)
	sync.futex_broadcast(&srv.stop)
	net.close(srv.listener)
	if srv.th != nil {
		thread.join(srv.th)
		thread.destroy(srv.th)
	}
	if srv.ssl_ctx != nil {
		_ssl_api.SSL_CTX_free(srv.ssl_ctx)
	}
	free(srv)
}

// Helper to write `TEST_CERT_PEM` to a temporary file for backends that load CA certs from disk.
write_temp_ca_file :: proc(t: ^testing.T, name: string) -> (path: string, ok: bool) {
	tmp_dir, terr := os.temp_dir(context.allocator)
	testing.expect_value(t, terr, nil)
	if terr != nil { return "", false }
	defer delete(tmp_dir)

	ca_path, jerr := filepath.join({tmp_dir, name}, context.allocator)
	testing.expect_value(t, jerr, nil)
	if jerr != nil { return "", false }

	werr := os.write_entire_file(ca_path, transmute([]byte)string(TEST_CERT_PEM))
	testing.expect_value(t, werr, nil)
	if werr != nil {
		delete(ca_path)
		return "", false
	}
	return ca_path, true
}
