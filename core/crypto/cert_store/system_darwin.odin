#+private
package cert_store

import "base:runtime"
import "core:crypto/x509"
import CF "core:sys/darwin/CoreFoundation"
import Sec "core:sys/darwin/Security"
import "core:time"

_verify_system :: proc(
	leaf:          ^x509.Certificate,
	intermediates: []^x509.Certificate,
	host_name:     string,
	now:           time.Time,
	allocator:     runtime.Allocator,
) -> x509.Error {
	release :: proc(ref: CF.TypeRef) {
		if ref != nil {
			CF.Release(ref)
		}
	}

	refs, refs_err := make([]rawptr, 1 + len(intermediates), allocator)
	if refs_err != nil {
		return .Allocation_Failed
	}
	defer {
		for ref in refs {
			release(ref)
		}
		delete(refs, allocator)
	}
	for &ref, i in refs {
		der := leaf.raw if i == 0 else intermediates[i - 1].raw
		data := CF.DataCreate(nil, raw_data(der), CF.Index(len(der)))
		if data == nil {
			return .Allocation_Failed
		}
		ref = rawptr(Sec.SecCertificateCreateWithData(nil, data))
		release(data)
		if ref == nil {
			return .Malformed
		}
	}

	certs := CF.ArrayCreate(nil, raw_data(refs), CF.Index(len(refs)), &CF.kTypeArrayCallBacks)
	defer release(certs)
	host: CF.StringRef
	if host_name != "" {
		host = CF.StringCreateWithBytes(nil, raw_data(host_name), CF.Index(len(host_name)), CF.StringEncoding(CF.StringBuiltInEncodings.UTF8), false)
		if host == nil {
			return .Hostname_Mismatch
		}
	}
	defer release(host)
	policy := Sec.SecPolicyCreateSSL(true, host)
	defer release(rawptr(policy))
	if certs == nil || policy == nil {
		return .Allocation_Failed
	}

	trust: Sec.SecTrustRef
	if Sec.SecTrustCreateWithCertificates(certs, rawptr(policy), &trust) != 0 {
		return .Rejected
	}
	defer release(rawptr(trust))
	date := CF.DateCreate(nil, f64(time.to_unix_nanoseconds(now)) / 1e9 - CF.kAbsoluteTimeIntervalSince1970)
	defer release(date)
	if date == nil || Sec.SecTrustSetVerifyDate(trust, date) != 0 {
		return .Rejected
	}

	cf_err: CF.ErrorRef
	if Sec.SecTrustEvaluateWithError(trust, &cf_err) {
		return nil
	}
	code := CF.ErrorGetCode(cf_err)
	release(cf_err)

	switch code {
	case Sec.errSecNotTrusted, Sec.errSecCreateChainFailed:
		return .Unknown_Authority
	case Sec.errSecCertificateExpired:
		return .Expired
	case Sec.errSecCertificateNotValidYet:
		return .Not_Yet_Valid
	case Sec.errSecHostNameMismatch:
		return .Hostname_Mismatch
	case Sec.errSecInvalidExtendedKeyUsage:
		return .Incompatible_Usage
	case Sec.errSecInvalidSignature:
		return .Signature_Invalid
	case Sec.errSecCertificateRevoked:
		return .Revoked
	case Sec.errSecTrustSettingDeny:
		return .Distrusted
	}
	return .Rejected
}
