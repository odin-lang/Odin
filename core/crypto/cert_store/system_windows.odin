#+private
package cert_store

import "base:runtime"
import "core:crypto/x509"
import win "core:sys/windows"
import "core:time"

_verify_system :: proc(
	leaf:          ^x509.Certificate,
	intermediates: []^x509.Certificate,
	host_name:     string,
	now:           time.Time,
	allocator:     runtime.Allocator,
) -> x509.Error {
	leaf_context := win.CertCreateCertificateContext(win.X509_ASN_ENCODING, ([^]win.BYTE)(raw_data(leaf.raw)), win.DWORD(len(leaf.raw)))
	if leaf_context == nil {
		return .Malformed
	}
	defer win.CertFreeCertificateContext(leaf_context)

	extra := win.CertOpenStore(win.CERT_STORE_PROV_MEMORY, 0, nil, win.CERT_STORE_CREATE_NEW_FLAG, nil)
	if extra == nil {
		return .Allocation_Failed
	}
	defer win.CertCloseStore(extra, 0)
	for cert in intermediates {
		if !win.CertAddEncodedCertificateToStore(extra, win.X509_ASN_ENCODING, ([^]win.BYTE)(raw_data(cert.raw)), win.DWORD(len(cert.raw)), win.CERT_STORE_ADD_ALWAYS, nil) {
			return .Malformed
		}
	}

	server_auth := transmute(win.LPSTR)cstring(win.szOID_PKIX_KP_SERVER_AUTH)
	chain_para := win.CERT_CHAIN_PARA{
		cbSize         = size_of(win.CERT_CHAIN_PARA),
		RequestedUsage = {
			dwType = win.USAGE_MATCH_TYPE_AND,
			Usage  = {cUsageIdentifier = 1, rgpszUsageIdentifier = &server_auth},
		},
	}
	ticks := u64(time.to_unix_nanoseconds(now) / 100) + 116444736000000000
	file_time := win.FILETIME{win.DWORD(ticks), win.DWORD(ticks >> 32)}
	chain: ^win.CERT_CHAIN_CONTEXT
	if !win.CertGetCertificateChain(nil, leaf_context, &file_time, extra, &chain_para, 0, nil, &chain) {
		return .Rejected
	}
	defer win.CertFreeCertificateChain(chain)

	host_buf: [256]u16
	ssl_para := win.SSL_EXTRA_CERT_CHAIN_POLICY_PARA{
		cbSize     = size_of(win.SSL_EXTRA_CERT_CHAIN_POLICY_PARA),
		dwAuthType = win.AUTHTYPE_SERVER,
	}
	if host_name != "" {
		host := win.utf8_to_wstring(host_buf[:], host_name)
		if host == nil {
			return .Hostname_Mismatch
		}
		ssl_para.pwszServerName = raw_data(host_buf[:])
	}
	policy_para := win.CERT_CHAIN_POLICY_PARA{
		cbSize            = size_of(win.CERT_CHAIN_POLICY_PARA),
		pvExtraPolicyPara = &ssl_para,
	}
	status := win.CERT_CHAIN_POLICY_STATUS{cbSize = size_of(win.CERT_CHAIN_POLICY_STATUS)}
	if !win.CertVerifyCertificateChainPolicy(win.CERT_CHAIN_POLICY_SSL, chain, &policy_para, &status) {
		return .Rejected
	}

	switch status.dwError {
	case 0:
		return nil
	case win.CERT_E_UNTRUSTEDROOT, win.CERT_E_CHAINING, win.CERT_E_UNTRUSTEDTESTROOT:
		return .Unknown_Authority
	case win.CERT_E_EXPIRED:
		return .Expired
	case win.CERT_E_CN_NO_MATCH:
		return .Hostname_Mismatch
	case win.CERT_E_WRONG_USAGE, win.CERT_E_PURPOSE:
		return .Incompatible_Usage
	case win.TRUST_E_CERT_SIGNATURE:
		return .Signature_Invalid
	case win.CRYPT_E_REVOKED, win.CERT_E_REVOKED:
		return .Revoked
	case win.TRUST_E_EXPLICIT_DISTRUST:
		return .Distrusted
	}
	return .Rejected
}
