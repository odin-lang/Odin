// Tests issue #8545 https://github.com/odin-lang/Odin/issues/8545
// LLVM intrinsics taking or returning `bfloat` lanes failed code generation when declared with
// the `u16` lanes Odin uses in their place. Building this package is the regression check; the
// values are only checked on CPUs that support the instructions.
#+build amd64
package test_issue_8545

import "core:simd"
import "core:sys/info"
import "core:testing"

@(private="file", default_calling_convention="none")
foreign _ {
	@(link_name="llvm.x86.avx512bf16.cvtne2ps2bf16.128")
	cvtne2ps2bf16_128 :: proc(a, b: simd.f32x4) -> simd.u16x8 ---
	@(link_name="llvm.x86.avx512bf16.dpbf16ps.128")
	dpbf16ps_128 :: proc(src: simd.f32x4, a, b: simd.u16x8) -> simd.f32x4 ---
}

@(private="file", enable_target_feature="avx512bf16,avx512vl")
convert :: proc "c" (a, b: simd.f32x4) -> [8]u16 {
	return transmute([8]u16)cvtne2ps2bf16_128(a, b)
}

@(private="file", enable_target_feature="avx512bf16,avx512vl")
dot :: proc "c" (src: simd.f32x4, a, b: simd.u16x8) -> [4]f32 {
	return transmute([4]f32)dpbf16ps_128(src, a, b)
}

@(test)
test_bfloat_intrinsics :: proc(t: ^testing.T) {
	features := info.cpu_features()
	if .avx512bf16 not_in features || .avx512vl not_in features {
		return
	}

	a := simd.f32x4{178.125, 10.5, 3.75, 50.25}
	// The low lanes come from `b`, the high lanes from `a`; bf16 is the top 16 bits of the f32.
	testing.expect_value(t, convert(a, -a), [8]u16{0xc332, 0xc128, 0xc070, 0xc249, 0x4332, 0x4128, 0x4070, 0x4249})

	// bf16 1.0 through 8.0 dotted pairwise with bf16 1.0, plus 0.5.
	values := simd.u16x8{0x3f80, 0x4000, 0x4040, 0x4080, 0x40a0, 0x40c0, 0x40e0, 0x4100}
	ones   := simd.u16x8(0x3f80)
	testing.expect_value(t, dot(simd.f32x4(0.5), values, ones), [4]f32{3.5, 7.5, 11.5, 15.5})
}
