#+build !windows
#+build !darwin
#+build !linux
#+build !freebsd
#+build !netbsd
#+build !openbsd
#+private
package cert_store

import "base:runtime"
import "core:crypto/x509"
import "core:time"

_verify_system :: proc(
	leaf:          ^x509.Certificate,
	intermediates: []^x509.Certificate,
	host_name:     string,
	now:           time.Time,
	allocator:     runtime.Allocator,
) -> x509.Error {
	return .Unknown_Authority
}
