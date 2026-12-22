#+vet explicit-allocators
#+build windows
package openssl

import nbio_tls "core:nbio/tls"
import "core:net"
import win32 "core:sys/windows"

_OS_Socket_Error :: win32.c_int

_suppress_sigpipe :: proc() {}

_clear_os_socket_error :: proc() {
	win32.WSASetLastError(0)
}

_capture_os_socket_error :: proc() -> _OS_Socket_Error {
	return win32.WSAGetLastError()
}

_os_socket_error_is_would_block :: proc(e: _OS_Socket_Error) -> bool {
	return e == win32.WSAEWOULDBLOCK
}

_os_socket_error_is_interrupted :: proc(e: _OS_Socket_Error) -> bool {
	return false
}

_map_os_socket_error :: proc(e: _OS_Socket_Error, is_send, is_handshake: bool) -> nbio_tls.Error {
	switch e {
	case win32.WSAECONNRESET, win32.WSAECONNABORTED, win32.WSAESHUTDOWN:
		return is_handshake ? nbio_tls.TLS_Error.Handshake_Failed : nbio_tls.TLS_Error.Closed
	case win32.WSAENOTCONN:
		return is_send ? net.TCP_Send_Error.Not_Connected : net.TCP_Recv_Error.Not_Connected
	case win32.WSAENETDOWN, win32.WSAENETUNREACH:
		return is_send ? net.TCP_Send_Error.Network_Unreachable : net.TCP_Recv_Error.Network_Unreachable
	case win32.WSAEHOSTUNREACH:
		return is_send ? net.TCP_Send_Error.Host_Unreachable : net.TCP_Recv_Error.Network_Unreachable
	case win32.WSAENOBUFS:
		return is_send ? net.TCP_Send_Error.Insufficient_Resources : net.TCP_Recv_Error.Insufficient_Resources
	case win32.WSAENOTSOCK, win32.WSAEINVAL:
		return is_send ? net.TCP_Send_Error.Invalid_Argument : net.TCP_Recv_Error.Invalid_Argument
	}
	return nil
}
