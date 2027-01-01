#+build amd64
package test_issue_asm_system_call_flow

sys_getpid :: asm() -> (r: i64) [
	r = %rax,
	#volatile,
] {
	mov %rax, 39
	syscall
}

sys_write :: asm(fd: i64, buf: [^]u8, n: i64) -> (r: i64) [
	r = %rax, fd = %rdi, buf = %rsi, n = %rdx,
	#volatile,
] {
	mov %rax, 1
	syscall
}

sys_enter :: asm() [
	#volatile,
] {
	sysenter
}

sys_exit :: asm(code: i64) -> ! [
	code = %rdi,
] {
	mov %rax, 60
	syscall
	hlt
}

sys_exit_falls_through :: asm(code: i64) -> ! [
	code = %rdi,
] {
	mov %rax, 60
	syscall
}
