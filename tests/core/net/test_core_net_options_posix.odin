#+build darwin, linux
package test_core_net

import "core:net"
import "core:sys/posix"
import "core:testing"

read_socket_option :: proc(t: ^testing.T, sock: net.TCP_Socket, option: net.Socket_Option) -> i32 {
	value: i32
	size := posix.socklen_t(size_of(value))
	rc := posix.getsockopt(posix.FD(sock), posix.SOL_SOCKET, posix.Sock_Option(option), &value, &size)
	testing.expect_value(t, rc, .OK)
	return value
}
