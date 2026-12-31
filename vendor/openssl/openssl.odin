#+build !js
package openssl

import "base:intrinsics"
import "core:c"

when ODIN_OS == .Windows {
	_DEFAULT_SSL_LIB    :: "system:libssl.lib"
	_DEFAULT_CRYPTO_LIB :: "system:libcrypto.lib"
} else {
	_DEFAULT_SSL_LIB    :: "system:ssl"
	_DEFAULT_CRYPTO_LIB :: "system:crypto"
}

// Library names passed to `foreign import`. Override with `-define:OPENSSL_SSL_LIB=...`
// and `-define:OPENSSL_CRYPTO_LIB=...`.
OPENSSL_SSL_LIB    :: #config(OPENSSL_SSL_LIB, _DEFAULT_SSL_LIB)
OPENSSL_CRYPTO_LIB :: #config(OPENSSL_CRYPTO_LIB, _DEFAULT_CRYPTO_LIB)

@(export)
foreign import libssl { OPENSSL_SSL_LIB }
@(export)
foreign import libcrypto { OPENSSL_CRYPTO_LIB }

// Opaque OpenSSL types.
SSL_CTX           :: struct {}
SSL               :: struct {}
SSL_METHOD        :: struct {}
BIO               :: struct {}
X509_VERIFY_PARAM :: struct {}
X509_STORE_CTX    :: struct {}

SSL_verify_cb :: #type proc "c" (preverify_ok: c.int, x509_ctx: ^X509_STORE_CTX) -> c.int

// Protocol version constants (`tls1.h` / `prov_ssl.h`).
Protocol_Version :: enum u16 {
	Default = 0,
	TLS_1_0 = 0x0301,
	TLS_1_1 = 0x0302,
	TLS_1_2 = 0x0303,
	TLS_1_3 = 0x0304,
}

// Peer verification flags (`ssl.h`, `SSL_VERIFY_*`).
// An empty `Verify_Mode` (`{}`) corresponds to `SSL_VERIFY_NONE`.
Verify_Flag :: enum c.int {
	Peer                 = intrinsics.constant_log2(0x01),
	Fail_If_No_Peer_Cert = intrinsics.constant_log2(0x02),
	Client_Once          = intrinsics.constant_log2(0x04),
	Post_Handshake       = intrinsics.constant_log2(0x08),
}
Verify_Mode :: bit_set[Verify_Flag; c.int]

// Context/connection option bits (`ssl.h`, `SSL_OP_*` / `SSL_OP_BIT(n)`, OpenSSL 3+ `uint64_t`).
Option :: enum u64 {
	Enable_KTLS                      = 3,
	No_Compression                   = 17,
	No_SSLv3                         = 25,
	No_TLSv1                         = 26,
	No_TLSv1_2                       = 27,
	No_TLSv1_1                       = 28,
	No_TLSv1_3                       = 29,
	Enable_KTLS_TX_Zerocopy_Sendfile = 34,
}
Options :: bit_set[Option; u64]

// Mode bits (`ssl.h`, `SSL_MODE_*`).
Mode_Flag :: enum c.long {
	Enable_Partial_Write       = intrinsics.constant_log2(0x00000001),
	Accept_Moving_Write_Buffer = intrinsics.constant_log2(0x00000002),
	Auto_Retry                 = intrinsics.constant_log2(0x00000004),
}
Modes :: bit_set[Mode_Flag; c.long]

// Shutdown state bits (`ssl.h`, `SSL_SENT_SHUTDOWN` / `SSL_RECEIVED_SHUTDOWN`).
Shutdown_Flag :: enum c.int {
	Sent     = intrinsics.constant_log2(1),
	Received = intrinsics.constant_log2(2),
}
Shutdown_State :: bit_set[Shutdown_Flag; c.int]

// `SSL_get_error` return codes (`ssl.h`).
SSL_Error :: enum c.int {
	None             = 0,
	SSL              = 1,
	Want_Read        = 2,
	Want_Write       = 3,
	Want_X509_Lookup = 4,
	Syscall          = 5,
	Zero_Return      = 6,
	Want_Connect     = 7,
	Want_Accept      = 8,
	Want_Async       = 9,
	Want_Async_Job   = 10,
}

// `SSL_ctrl` / `SSL_CTX_ctrl` commands (`ssl.h`).
SSL_Ctrl :: enum c.int {
	Mode                  = 33,
	Set_TLSEXT_Hostname   = 55,
	Set_Min_Proto_Version = 123,
	Set_Max_Proto_Version = 124,
}

TLSEXT_Name_Type :: enum c.long {
	Host_Name = 0,
}

// `BIO_ctrl` commands (`bio.h`).
BIO_Ctrl :: enum c.int {
	Get_KTLS_Send = 73,
}

// X.509 verification result codes (`x509_vfy.h`, `X509_V_*`).
X509_Verify_Result :: enum c.long {
	OK                                = 0,
	Unable_To_Get_Issuer_Cert         = 2,
	Cert_Not_Yet_Valid                = 9,
	Cert_Has_Expired                  = 10,
	Depth_Zero_Self_Signed_Cert       = 18,
	Self_Signed_Cert_In_Chain         = 19,
	Unable_To_Get_Issuer_Cert_Locally = 20,
	Unable_To_Verify_Leaf_Signature   = 21,
	Cert_Revoked                      = 23,
	Cert_Untrusted                    = 27,
	Cert_Rejected                     = 28,
	Hostname_Mismatch                 = 62,
	IP_Address_Mismatch               = 64,
}

// OpenSSL error library codes (`err.h`, `ERR_LIB_*`).
Err_Lib :: enum c.int {
	Sys = 2,
	SSL = 20,
}

// SSL reason codes (`sslerr.h`, `SSL_R_*`).
SSL_Reason :: enum c.int {
	Certificate_Verify_Failed          = 134,
	No_Protocols_Available             = 191,
	Unsupported_Protocol               = 258,
	Wrong_Version_Number               = 267,
	Unexpected_EOF_While_Reading       = 294,
	Version_Too_Low                    = 396,
	Version_Too_High                   = 397,
	TLSv1_Alert_Protocol_Version       = 1070,
	TLSv1_Alert_Insufficient_Security  = 1071,
	TLSv1_Alert_Inappropriate_Fallback = 1086,
	TLSv1_Unrecognized_Name            = 1112,
}

// OpenSSL error bit-field masks (`err.h`, OpenSSL 3+ / 4+).
ERR_SYSTEM_FLAG :: c.ulong(0x80000000)
ERR_SYSTEM_MASK :: c.ulong(0x7FFFFFFF)
ERR_LIB_OFFSET  :: 23
ERR_LIB_MASK    :: c.ulong(0xFF)
ERR_REASON_MASK :: c.ulong(0x7FFFFF)

foreign libssl {
	TLS_client_method :: proc() -> ^SSL_METHOD ---
	TLS_server_method :: proc() -> ^SSL_METHOD ---

	@(link_name="SSL_CTX_new")
	_SSL_CTX_new                     :: proc(meth: ^SSL_METHOD) -> ^SSL_CTX ---
	SSL_CTX_free                     :: proc(ctx: ^SSL_CTX) ---
	SSL_CTX_set_options              :: proc(ctx: ^SSL_CTX, op: Options) -> Options ---
	SSL_CTX_ctrl                     :: proc(ctx: ^SSL_CTX, cmd: SSL_Ctrl, larg: c.long, parg: rawptr) -> c.long ---
	SSL_CTX_set_verify               :: proc(ctx: ^SSL_CTX, mode: Verify_Mode, callback: SSL_verify_cb) ---
	SSL_CTX_set_default_verify_paths :: proc(ctx: ^SSL_CTX) -> c.int ---
	SSL_CTX_load_verify_locations    :: proc(ctx: ^SSL_CTX, ca_file: cstring, ca_path: cstring) -> c.int ---
	SSL_CTX_set_alpn_protos          :: proc(ctx: ^SSL_CTX, protos: [^]u8, protos_len: c.uint) -> c.int ---

	SSL_new                :: proc(ctx: ^SSL_CTX) -> ^SSL ---
	SSL_free               :: proc(ssl: ^SSL) ---
	SSL_set_fd             :: proc(ssl: ^SSL, fd: c.int) -> c.int ---
	SSL_set_options        :: proc(ssl: ^SSL, op: Options) -> Options ---
	SSL_ctrl               :: proc(ssl: ^SSL, cmd: SSL_Ctrl, larg: c.long, parg: rawptr) -> c.long ---
	SSL_get0_param         :: proc(ssl: ^SSL) -> ^X509_VERIFY_PARAM ---
	SSL_get_rbio           :: proc(ssl: ^SSL) -> ^BIO ---
	SSL_get_wbio           :: proc(ssl: ^SSL) -> ^BIO ---
	SSL_set_alpn_protos    :: proc(ssl: ^SSL, protos: [^]u8, protos_len: c.uint) -> c.int ---
	SSL_get0_alpn_selected :: proc(ssl: ^SSL, data: ^[^]u8, len: ^c.uint) ---

	SSL_connect           :: proc(ssl: ^SSL) -> c.int ---
	SSL_accept            :: proc(ssl: ^SSL) -> c.int ---
	SSL_read              :: proc(ssl: ^SSL, buf: rawptr, num: c.int) -> c.int ---
	SSL_write             :: proc(ssl: ^SSL, buf: rawptr, num: c.int) -> c.int ---
	SSL_shutdown          :: proc(ssl: ^SSL) -> c.int ---
	SSL_get_shutdown      :: proc(ssl: ^SSL) -> Shutdown_State ---
	SSL_get_error         :: proc(ssl: ^SSL, ret_code: c.int) -> SSL_Error ---
	SSL_get_verify_result :: proc(ssl: ^SSL) -> X509_Verify_Result ---
}

when ODIN_OS == .Linux || ODIN_OS == .FreeBSD {
	Off_T :: i64

	@(default_calling_convention="c")
	foreign libssl {
		SSL_sendfile :: proc(ssl: ^SSL, fd: c.int, offset: Off_T, size: c.size_t, flags: c.int) -> c.ssize_t ---
	}
}

foreign libcrypto {
	BIO_ctrl :: proc(bp: ^BIO, cmd: BIO_Ctrl, larg: c.long, parg: rawptr) -> c.long ---

	X509_VERIFY_PARAM_set1_host   :: proc(param: ^X509_VERIFY_PARAM, name: cstring, namelen: c.size_t) -> c.int ---
	X509_VERIFY_PARAM_set1_ip     :: proc(param: ^X509_VERIFY_PARAM, ip: [^]u8, iplen: c.size_t) -> c.int ---
	X509_VERIFY_PARAM_set1_ip_asc :: proc(param: ^X509_VERIFY_PARAM, ipasc: cstring) -> c.int ---

	OpenSSL_version_num :: proc() -> c.ulong ---

	ERR_get_error      :: proc() -> c.ulong ---
	ERR_peek_error     :: proc() -> c.ulong ---
	ERR_clear_error    :: proc() ---
	ERR_error_string_n :: proc(e: c.ulong, buf: [^]u8, len: c.size_t) ---
}

// Guards against accidentally linking an incompatible older library (such as OpenSSL 1.1 or LibreSSL).
SSL_CTX_new :: proc "c" (meth: ^SSL_METHOD) -> ^SSL_CTX {
	if OpenSSL_version_num() < 0x30000000 {
		panic_contextless("openssl version mismatch: bindings require OpenSSL 3.0+, but linked against an older version")
	}
	return _SSL_CTX_new(meth)
}

// Inline wrappers for OpenSSL's standard C control macros.

SSL_CTX_set_mode :: #force_inline proc "c" (ctx: ^SSL_CTX, mode: Modes) -> Modes {
	return transmute(Modes)SSL_CTX_ctrl(ctx, .Mode, transmute(c.long)mode, nil)
}

SSL_set_mode :: #force_inline proc "c" (ssl: ^SSL, mode: Modes) -> Modes {
	return transmute(Modes)SSL_ctrl(ssl, .Mode, transmute(c.long)mode, nil)
}

SSL_CTX_set_min_proto_version :: #force_inline proc "c" (ctx: ^SSL_CTX, version: Protocol_Version) -> c.long {
	return SSL_CTX_ctrl(ctx, .Set_Min_Proto_Version, c.long(version), nil)
}

SSL_CTX_set_max_proto_version :: #force_inline proc "c" (ctx: ^SSL_CTX, version: Protocol_Version) -> c.long {
	return SSL_CTX_ctrl(ctx, .Set_Max_Proto_Version, c.long(version), nil)
}

SSL_set_tlsext_host_name :: #force_inline proc "c" (ssl: ^SSL, name: cstring) -> c.long {
	return SSL_ctrl(ssl, .Set_TLSEXT_Hostname, c.long(TLSEXT_Name_Type.Host_Name), rawptr(name))
}

BIO_get_ktls_send :: #force_inline proc "c" (b: ^BIO) -> bool {
	return b != nil && BIO_ctrl(b, .Get_KTLS_Send, 0, nil) > 0
}

ERR_GET_LIB :: #force_inline proc "c" (errcode: c.ulong) -> Err_Lib {
	if (errcode & ERR_SYSTEM_FLAG) != 0 {
		return .Sys
	}
	return Err_Lib((errcode >> ERR_LIB_OFFSET) & ERR_LIB_MASK)
}

ERR_GET_REASON :: #force_inline proc "c" (errcode: c.ulong) -> c.int {
	if (errcode & ERR_SYSTEM_FLAG) != 0 {
		return c.int(errcode & ERR_SYSTEM_MASK)
	}
	return c.int(errcode & ERR_REASON_MASK)
}
