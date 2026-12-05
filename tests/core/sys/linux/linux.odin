#+build linux
package tests_core_sys_linux

import "core:sys/linux"
import "core:testing"

@(test)
test_fcntl_getfl :: proc(t: ^testing.T) {
	// A descriptor that is not open must report EBADF, not success with every flag bit set.
	{
		flags, errno := linux.fcntl_getfl(linux.Fd(-1), .GETFL)
		testing.expect_value(t, errno, linux.Errno.EBADF)
		testing.expect_value(t, flags, linux.Open_Flags{})
	}

	// A valid descriptor still returns its access mode and flags.
	{
		fds: [2]linux.Fd
		testing.expect_value(t, linux.pipe2(&fds, {.NONBLOCK}), linux.Errno.NONE)
		defer {
			linux.close(fds[0])
			linux.close(fds[1])
		}

		flags, errno := linux.fcntl_getfl(fds[1], .GETFL)
		testing.expect_value(t, errno, linux.Errno.NONE)
		testing.expect(t, .WRONLY in flags, "write end of a pipe should be WRONLY")
		testing.expect(t, .NONBLOCK in flags, "pipe2 was given NONBLOCK")
	}
}
