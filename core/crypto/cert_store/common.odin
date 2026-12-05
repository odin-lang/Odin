package cert_store

import "base:runtime"
import "core:crypto/x509"
import "core:encoding/pem"
import "core:time"

/*
	Copyright 2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation.
*/

Error :: union #shared_nil {
	runtime.Allocator_Error,
	pem.Decode_Error,
	x509.Error,
}

Store :: struct {
	roots: [dynamic]^x509.Certificate,
	seen:  map[string]struct{},
}

when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET == .Android {
	@(private, rodata)
	SYSTEM_ROOT_FILES := []string{}
	@(private, rodata)
	SYSTEM_ROOT_DIRS := []string{
		"/apex/com.android.conscrypt/cacerts",
		"/system/etc/security/cacerts",
	}
} else when ODIN_OS == .Linux {
	@(private, rodata)
	SYSTEM_ROOT_FILES := []string{
		"/etc/ssl/certs/ca-certificates.crt",
		"/etc/pki/tls/certs/ca-bundle.crt",
		"/etc/ssl/ca-bundle.pem",
		"/etc/pki/tls/cacert.pem",
		"/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem",
		"/etc/ssl/cert.pem",
	}
	@(private, rodata)
	SYSTEM_ROOT_DIRS := []string{
		"/etc/ssl/certs",
		"/etc/pki/tls/certs",
	}
} else when ODIN_OS == .FreeBSD {
	@(private, rodata)
	SYSTEM_ROOT_FILES := []string{
		"/etc/ssl/cert.pem",
		"/usr/local/etc/ssl/cert.pem",
		"/usr/local/share/certs/ca-root-nss.crt",
	}
	@(private, rodata)
	SYSTEM_ROOT_DIRS := []string{
		"/etc/ssl/certs",
		"/usr/local/share/certs",
	}
} else when ODIN_OS == .NetBSD {
	@(private, rodata)
	SYSTEM_ROOT_FILES := []string{
		"/etc/openssl/certs/ca-certificates.crt",
	}
	@(private, rodata)
	SYSTEM_ROOT_DIRS := []string{
		"/etc/openssl/certs",
	}
} else when ODIN_OS == .OpenBSD {
	@(private, rodata)
	SYSTEM_ROOT_FILES := []string{
		"/etc/ssl/cert.pem",
	}
	@(private, rodata)
	SYSTEM_ROOT_DIRS := []string{}
}

@(private, require_results)
check_leaf :: proc(leaf: ^x509.Certificate, host_name: string, now: time.Time) -> x509.Error {
	switch {
	case time.diff(now, leaf.not_before) > 0:
		return .Not_Yet_Valid
	case time.diff(leaf.not_after, now) > 0:
		return .Expired
	case host_name != "":
		return x509.verify_hostname(leaf, host_name)
	}
	return nil
}

@(private, require_results)
verify_x509 :: proc(
	roots:         []^x509.Certificate,
	leaf:          ^x509.Certificate,
	intermediates: []^x509.Certificate,
	host_name:     string,
	now:           time.Time,
	allocator:     runtime.Allocator,
) -> x509.Error {
	opts := x509.Verify_Options{
		roots         = roots,
		intermediates = intermediates,
		current_time  = now,
		dns_name      = host_name,
		required_eku  = .Server_Auth,
	}
	chain := x509.verify_chain(leaf, opts, allocator) or_return
	delete(chain, allocator)
	return nil
}
