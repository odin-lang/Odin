#+build linux
package tests_core_sys_linux

import "core:log"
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

// Exit code the traced child uses when it is not allowed to call `ptrace`
// (for example under a sandbox that blocks it), so the parent can skip.
@(private="file")
PTRACE_CHILD_NO_PTRACE :: 100

// The child's exit code in the exit-event test.
@(private="file")
PTRACE_CHILD_EXIT_CODE :: 7

// Forks a child that asks to be traced and then stops itself with SIGSTOP. After the
// child's exit_group it never returns to the test runner, it only makes raw system calls.
// Returns `ok = false`, with no child left running, when ptrace is not permitted here (the test
// is then skipped) or the child did not stop.
@(private="file")
ptrace_fork_stopped_child :: proc(t: ^testing.T) -> (pid: linux.Pid, ok: bool) {
	errno: linux.Errno
	pid, errno = linux.fork()
	testing.expect_value(t, errno, linux.Errno.NONE)
	if errno != .NONE {
		return
	}

	if pid == 0 {
		if linux.ptrace_traceme(linux.PTRACE_TRACEME) != .NONE {
			linux.exit_group(PTRACE_CHILD_NO_PTRACE)
		}
		linux.kill(linux.getpid(), .SIGSTOP)
		linux.exit_group(PTRACE_CHILD_EXIT_CODE)
	}

	status: u32
	waited, werr := linux.wait4(pid, &status, {}, nil)
	testing.expect_value(t, werr, linux.Errno.NONE)
	testing.expect_value(t, waited, pid)
	if werr != .NONE {
		ptrace_kill_and_reap(pid)
		return
	}

	if linux.WIFEXITED(status) && linux.WEXITSTATUS(status) == PTRACE_CHILD_NO_PTRACE {
		log.info("ptrace is not permitted here, skipping")
		return
	}

	testing.expect(t, linux.WIFSTOPPED(status), "the traced child should be stopped by its SIGSTOP")
	testing.expect_value(t, linux.WSTOPSIG(status), u32(linux.Signal.SIGSTOP))
	ok = linux.WIFSTOPPED(status)
	return
}

@(private="file")
ptrace_kill_and_reap :: proc(pid: linux.Pid) {
	linux.kill(pid, .SIGKILL)
	// A tracee that is stopped at its exit event is not woken by SIGKILL, so resume it as well.
	linux.ptrace_cont(linux.PTRACE_CONT, pid, linux.Signal(0))
	status: u32
	linux.wait4(pid, &status, {}, nil)
}

@(test)
test_ptrace_getsiginfo :: proc(t: ^testing.T) {
	pid, ok := ptrace_fork_stopped_child(t)
	if !ok {
		return
	}
	defer ptrace_kill_and_reap(pid)

	// The kernel copies the siginfo to `data`, `addr` is ignored.
	si: linux.Sig_Info
	errno := linux.ptrace_getsiginfo(linux.PTRACE_GETSIGINFO, pid, &si)
	testing.expect_value(t, errno, linux.Errno.NONE)
	testing.expect_value(t, si.signo, linux.Signal.SIGSTOP)
	// The child sent the SIGSTOP to itself with kill(2).
	testing.expect_value(t, si.pid, pid)
}

@(test)
test_ptrace_geteventmsg :: proc(t: ^testing.T) {
	pid, ok := ptrace_fork_stopped_child(t)
	if !ok {
		return
	}
	reaped := false
	defer if !reaped {
		ptrace_kill_and_reap(pid)
	}

	errno := linux.ptrace_setoptions(linux.PTRACE_SETOPTIONS, pid, {.TRACEEXIT})
	testing.expect_value(t, errno, linux.Errno.NONE)

	// Resume without delivering the SIGSTOP, the child then exits and stops at the exit event.
	errno = linux.ptrace_cont(linux.PTRACE_CONT, pid, linux.Signal(0))
	testing.expect_value(t, errno, linux.Errno.NONE)
	if errno != .NONE {
		return
	}

	status: u32
	waited, werr := linux.wait4(pid, &status, {}, nil)
	testing.expect_value(t, werr, linux.Errno.NONE)
	testing.expect_value(t, waited, pid)
	testing.expect(t, linux.WIFSTOPPED(status), "the child should stop at the exit event")
	testing.expect_value(t, status >> 16, u32(linux.PTrace_Event_Code.EVENT_EXIT))

	// The message is placed at `data` and for the exit event holds the child's wait status.
	msg: uint
	errno = linux.ptrace_geteventmsg(linux.PTRACE_GETEVENTMSG, pid, &msg)
	testing.expect_value(t, errno, linux.Errno.NONE)
	testing.expect_value(t, msg, uint(PTRACE_CHILD_EXIT_CODE) << 8)

	// Let the child finish exiting and reap it.
	errno = linux.ptrace_cont(linux.PTRACE_CONT, pid, linux.Signal(0))
	testing.expect_value(t, errno, linux.Errno.NONE)
	waited, werr = linux.wait4(pid, &status, {}, nil)
	testing.expect_value(t, werr, linux.Errno.NONE)
	testing.expect_value(t, waited, pid)
	reaped = werr == .NONE
	testing.expect(t, linux.WIFEXITED(status), "the child should have exited")
	testing.expect_value(t, linux.WEXITSTATUS(status), u32(PTRACE_CHILD_EXIT_CODE))
}
