#+build amd64
package test_internal

import "core:testing"

@(test)
asm_stack_pointer_read_by_push :: proc(t: ^testing.T) {
	f :: asm() -> (r: u64) [
		s: u64,
		#align_stack,
	] {
		mov s, %rsp
		mov %rsp, s
		push s
		pop r
	}
	testing.expect(t, f() != 0)
}

@(test)
asm_stack_pointer_read_by_pop :: proc(t: ^testing.T) {
	f :: asm() -> (r: u64) [
		s: u64,
		v: u64,
		#align_stack,
	] {
		mov v, 7
		push v
		mov s, %rsp
		mov %rsp, s
		pop r
	}
	testing.expect_value(t, f(), u64(7))
}

@(test)
asm_stack_pointer_read_by_sub :: proc(t: ^testing.T) {
	f :: asm() -> (r: u64) [
		s: u64,
		#align_stack,
	] {
		mov s, %rsp
		mov %rsp, s
		sub %rsp, 16
		add %rsp, 16
		mov r, s
	}
	testing.expect(t, f() != 0)
}

@(test)
asm_stack_pointer_read_by_call_and_ret :: proc(t: ^testing.T) {
	f :: asm(x: u64) -> (r: u64) [
		x -> r = %rax,
		s: u64,
		#align_stack,
	] {
		mov s, %rsp
		mov %rsp, s
		call .double
		jmp .done
	.double:
		add %rax, %rax
		ret
	.done:
	}
	testing.expect_value(t, f(21), u64(42))
}
