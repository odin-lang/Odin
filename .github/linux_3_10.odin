// Runs a program with the system calls of an x86_64 Linux 3.10 kernel, CentOS 7's own. The floor CI jobs run their
// CentOS 7 tests under it. Its seccomp filter makes every system call newer than 3.10's last, finit_module, fail with
// ENOSYS, and madvise(MADV_FREE) (Linux 4.5) fail with EINVAL, like any advice the kernel doesn't know. The filter
// outlives execve: it covers the program and everything the program starts.
//
// Docker's `--security-opt seccomp=<profile>` can't do this. Docker applies the profile to runc while runc is still
// setting up the container, and runc calls statx.
//
// Usage: linux_3_10 <program path> [arguments...]
package linux_3_10

import "base:runtime"
import "core:fmt"
import "core:sys/linux"

#assert(ODIN_OS == .Linux && ODIN_ARCH == .amd64)

// struct sock_filter and struct sock_fprog, from <linux/filter.h>
Sock_Filter :: struct {
	code: u16,
	jt:   u8,
	jf:   u8,
	k:    u32,
}

Sock_Fprog :: struct {
	len:    u16,
	filter: [^]Sock_Filter,
}

BPF_LD_W_ABS :: 0x20 // BPF_LD  | BPF_W   | BPF_ABS
BPF_JEQ_K    :: 0x15 // BPF_JMP | BPF_JEQ | BPF_K
BPF_JGE_K    :: 0x35 // BPF_JMP | BPF_JGE | BPF_K
BPF_RET_K    :: 0x06 // BPF_RET | BPF_K

AUDIT_ARCH_X86_64 :: 0xc000003e
SECCOMP_RET_ALLOW :: 0x7fff0000
SECCOMP_RET_ERRNO :: 0x00050000

PR_SET_SECCOMP      :: 22
PR_SET_NO_NEW_PRIVS :: 38
SECCOMP_MODE_FILTER :: 2

main :: proc() {
	args := runtime.args__.([]cstring)
	if len(args) < 2 {
		fmt.eprintln("Usage: linux_3_10 <program path> [arguments...]")
		linux.exit_group(2)
	}

	// struct seccomp_data has the system call's number at 0, the architecture at 4, and the arguments from 16.
	// A jump skips its offset in instructions.
	filter := [?]Sock_Filter{
		{BPF_LD_W_ABS, 0, 0, 4},                                           // 0: the architecture
		{BPF_JEQ_K,    0, 5, AUDIT_ARCH_X86_64},                           // 1: not x86_64: allow (7)
		{BPF_LD_W_ABS, 0, 0, 0},                                           // 2: the number
		{BPF_JGE_K,    4, 0, u32(linux.SYS_finit_module) + 1},             // 3: newer than 3.10: ENOSYS (8)
		{BPF_JEQ_K,    0, 2, u32(linux.SYS_madvise)},                      // 4: not madvise: allow (7)
		{BPF_LD_W_ABS, 0, 0, 16 + 2*8},                                    // 5: the advice, the low half of the third argument
		{BPF_JEQ_K,    2, 0, u32(linux.MAdvice.FREE)},                     // 6: MADV_FREE: EINVAL (9)
		{BPF_RET_K,    0, 0, SECCOMP_RET_ALLOW},                           // 7
		{BPF_RET_K,    0, 0, SECCOMP_RET_ERRNO | u32(linux.Errno.ENOSYS)}, // 8
		{BPF_RET_K,    0, 0, SECCOMP_RET_ERRNO | u32(linux.Errno.EINVAL)}, // 9
	}
	prog := Sock_Fprog{len = len(filter), filter = &filter[0]}

	// Without privileges, a process may only install a filter once it can't gain any
	if errno := linux.prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0); errno != .NONE {
		fmt.eprintln("linux_3_10: PR_SET_NO_NEW_PRIVS:", errno)
		linux.exit_group(1)
	}
	if errno := linux.prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, uint(uintptr(&prog)), 0, 0); errno != .NONE {
		fmt.eprintln("linux_3_10: PR_SET_SECCOMP:", errno)
		linux.exit_group(1)
	}

	// The process's own argv ends in a null, and its environment follows
	argv := raw_data(args)
	errno := linux.execve(argv[1], argv[1:], argv[len(args) + 1:])
	fmt.eprintln("linux_3_10: execve:", argv[1], errno)
	linux.exit_group(127)
}
