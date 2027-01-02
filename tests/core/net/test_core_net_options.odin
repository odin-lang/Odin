#+build windows, darwin, linux
package test_core_net

import "core:net"
import "core:testing"

// Read back the kernel value. A successful setsockopt alone does not mean
// the requested integer or boolean was passed to the OS.
@(test)
test_set_option_values :: proc(t: ^testing.T) {
	s, err := net.create_socket(.IP4, .TCP)
	if !testing.expect_value(t, err, nil) {
		return
	}
	defer net.close(s)
	sock := s.(net.TCP_Socket)

	for option in ([2]net.Socket_Option{.Receive_Buffer_Size, .Send_Buffer_Size}) {
		for value, i in ([3]any{int(16384), u32(32768), i64(65536)}) {
			if !testing.expect_value(t, net.set_option(sock, option, value), nil) {
				return
			}
			expected := i32(16384 << uint(i))
			when ODIN_OS == .Linux {
				// Linux doubles the requested buffer size for bookkeeping.
				expected *= 2
			}
			testing.expect_value(t, read_socket_option(t, sock, option), expected)
		}
	}

	for value, i in ([4]any{true, false, b8(true), b8(false)}) {
		if !testing.expect_value(t, net.set_option(sock, .Keep_Alive, value), nil) {
			return
		}
		testing.expect_value(t, read_socket_option(t, sock, .Keep_Alive) != 0, i%2 == 0)
	}
}
