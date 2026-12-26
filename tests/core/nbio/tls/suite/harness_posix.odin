#+build !windows
#+build !js
package nbio_tls_test_suite

import "core:sys/posix"

// OpenSSL's socket BIO calls `write()` without `MSG_NOSIGNAL`; ignore `SIGPIPE`
// so server writes to clients that closed early return `EPIPE` instead of killing the test runner.
_ignore_sigpipe :: proc() {
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
}
