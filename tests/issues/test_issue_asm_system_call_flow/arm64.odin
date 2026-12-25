#+build arm64
package test_issue_asm_system_call_flow

sys_getpid :: asm() -> (r: i64) [
	r = %x0,
	#volatile,
] {
	mov %x8, 172
	svc 0
}

hypervisor_call :: asm() [
	#volatile,
] {
	hvc 0
}

secure_monitor_call :: asm() [
	#volatile,
] {
	smc 0
}

sys_exit :: asm(code: i64) -> ! [
	code = %x0,
] {
	mov %x8, 93
	svc 0
	brk 0
}

sys_exit_falls_through :: asm(code: i64) -> ! [
	code = %x0,
] {
	mov %x8, 93
	svc 0
}
