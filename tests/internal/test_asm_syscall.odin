#+build linux amd64
package test_internal

import "core:sys/linux"
import "core:testing"

@(private="file")
asm_syscall_getpid :: asm() -> (r: i64) [
	r = %rax,
	#volatile,
] {
	mov %rax, 39 // SYS_getpid
	syscall
}

@(private="file")
asm_syscall_write :: asm(fd: i64, buf: [^]u8, n: i64) -> (r: i64) [
	r = %rax, fd = %rdi, buf = %rsi, n = %rdx,
	#volatile,
] {
	mov %rax, 1 // SYS_write
	syscall
}

@(private="file")
asm_syscall_exit :: asm(code: i64) -> ! [
	code = %rdi,
] {
	mov %rax, 60 // SYS_exit
	syscall
	hlt
}

@(test)
asm_syscall_returns :: proc(t: ^testing.T) {
	testing.expect_value(t, asm_syscall_getpid(), i64(linux.getpid()))

	buf: [1]u8
	testing.expect_value(t, asm_syscall_write(1, &buf[0], 0), i64(0))
}
