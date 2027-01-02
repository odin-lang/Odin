#+build windows
package test_core_net

import "core:net"
import win "core:sys/windows"
import "core:testing"

read_socket_option :: proc(t: ^testing.T, sock: net.TCP_Socket, option: net.Socket_Option) -> i32 {
	value: i32
	size := i32(size_of(value))
	rc := win.getsockopt(win.SOCKET(sock), win.SOL_SOCKET, i32(option), cast([^]win.c_char)&value, &size)
	testing.expect_value(t, rc, 0)
	return value
}
