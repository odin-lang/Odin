#+build riscv64
package test_issue_asm_system_call_flow

sys_getpid :: asm() -> (r: i64) [
	r = %a0,
	#volatile,
] {
	li %a7, 172
	ecall
}

sys_exit :: asm(code: i64) -> ! [
	code = %a0,
] {
	li %a7, 93
	ecall
	ebreak
}

sys_exit_falls_through :: asm(code: i64) -> ! [
	code = %a0,
] {
	li %a7, 93
	ecall
}
