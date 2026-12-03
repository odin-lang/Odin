#+build uefi
#+private
#+no-instrumentation
package runtime

import "base:intrinsics"

@(export, link_name="_fltused") _fltused: i32 = 0x9875

uefi_enable_avx :: proc "contextless" () {
	CR4_OSXSAVE :: 1 << 18
	XCR0_AVX    :: 0b0000_0111
	XCR0_AVX512 :: 0b1110_0000

	max_leaf, _, _, _ := intrinsics.x86_cpuid(0, 0)
	if max_leaf < 0xd {
		return
	}
	_, _, ecx1, _ := intrinsics.x86_cpuid(1, 0)
	if ecx1 & (1 << 26) == 0 || ecx1 & (1 << 28) == 0 {
		return
	}
	supported, _, _, _ := intrinsics.x86_cpuid(0xd, 0)
	if supported & XCR0_AVX != XCR0_AVX {
		return
	}
	want := u32(XCR0_AVX)
	if supported & XCR0_AVX512 == XCR0_AVX512 {
		want |= XCR0_AVX512
	}

	if read_cr4() & CR4_OSXSAVE == 0 {
		write_cr4(read_cr4() | CR4_OSXSAVE)
	}
	xcr0_lo, xcr0_hi := intrinsics.x86_xgetbv(0)
	if xcr0_lo & want != want {
		xsetbv(0, xcr0_lo | want, xcr0_hi)
	}
}

uefi_call_on_stack :: asm(top: uintptr, f: proc "contextless" ()) [
	top = %rcx,
	f = %rdx,
	#volatile,
	#align_stack,
] {
	mov %rbx, %rsp
	sub top, 32
	xchg %rsp, top
	call f
	mov %rsp, %rbx
}

@(private="file")
read_cr4 :: asm() -> (r: u64) [#volatile] {
	mov r, %cr4
}

@(private="file")
write_cr4 :: asm(v: u64) [#volatile] {
	mov %cr4, v
}

@(private="file")
xsetbv :: asm(xcr, lo, hi: u32) [xcr = %ecx, lo = %eax, hi = %edx, #volatile] {
	xsetbv
}
