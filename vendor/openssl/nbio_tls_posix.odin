#+vet explicit-allocators
#+build darwin, linux, freebsd, openbsd, netbsd
package openssl

import nbio_tls "core:nbio/tls"
import "core:net"
import "core:sync"
import "core:sys/posix"

_sigpipe_once: sync.Once

// OpenSSL's socket BIO uses `write()` without `MSG_NOSIGNAL`; ignore `SIGPIPE` when still at
// `SIG_DFL` so peer disconnects return `EPIPE` instead of terminating the process.
_suppress_sigpipe :: proc() {
	sync.once_do(&_sigpipe_once, proc() {
		old: posix.sigaction_t
		if posix.sigaction(.SIGPIPE, nil, &old) == .OK && rawptr(old.sa_handler) == posix.SIG_DFL {
			act: posix.sigaction_t
			act.sa_handler = auto_cast posix.SIG_IGN
			_ = posix.sigaction(.SIGPIPE, &act, nil)
		}
	})
}

_OS_Socket_Error :: posix.Errno

_clear_os_socket_error :: proc() {
	posix.set_errno(.NONE)
}

_capture_os_socket_error :: proc() -> _OS_Socket_Error {
	return posix.errno()
}

_os_socket_error_is_would_block :: proc(e: _OS_Socket_Error) -> bool {
	return e == .EAGAIN || e == .EWOULDBLOCK
}

_os_socket_error_is_interrupted :: proc(e: _OS_Socket_Error) -> bool {
	return e == .EINTR
}

_map_os_socket_error :: proc(e: _OS_Socket_Error, is_send, is_handshake: bool) -> nbio_tls.Error {
	#partial switch e {
	case .EPIPE, .ECONNRESET, .ECONNABORTED:
		return is_handshake ? nbio_tls.TLS_Error.Handshake_Failed : nbio_tls.TLS_Error.Closed
	case .ENOTCONN:
		return is_send ? net.TCP_Send_Error.Not_Connected : net.TCP_Recv_Error.Not_Connected
	case .ENETDOWN, .ENETUNREACH:
		return is_send ? net.TCP_Send_Error.Network_Unreachable : net.TCP_Recv_Error.Network_Unreachable
	case .EHOSTUNREACH:
		return is_send ? net.TCP_Send_Error.Host_Unreachable : net.TCP_Recv_Error.Network_Unreachable
	case .ENOMEM, .ENOBUFS:
		return is_send ? net.TCP_Send_Error.Insufficient_Resources : net.TCP_Recv_Error.Insufficient_Resources
	case .EBADF, .EINVAL, .ENOTSOCK:
		return is_send ? net.TCP_Send_Error.Invalid_Argument : net.TCP_Recv_Error.Invalid_Argument
	}
	return nil
}
