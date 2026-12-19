package test_core_runtime

import "base:intrinsics"
import "core:testing"

@(test)
test_runtime_fma_f32 :: proc(t: ^testing.T) {
	pos_inf := transmute(f32)u32(0x7F80_0000)
	neg_inf := transmute(f32)u32(0xFF80_0000)
	pos_zero := transmute(f32)u32(0x0000_0000)
	neg_zero := transmute(f32)u32(0x8000_0000)
	max_f32 := transmute(f32)u32(0x7F7F_FFFF)
	min_sub := transmute(f32)u32(0x0000_0001)

	Case :: struct {
		a, b, c, want: f32,
	}

	cases := [?]Case{
		{transmute(f32)u32(0x3F80_0001), transmute(f32)u32(0x3F80_0001), -transmute(f32)u32(0x3F80_0002), transmute(f32)u32(0x2880_0000)},
		{transmute(f32)u32(0x3F80_0001), transmute(f32)u32(0x3F80_0001), transmute(f32)u32(0x3380_0000), transmute(f32)u32(0x3F80_0003)},
		{max_f32, 2.0, -max_f32, max_f32},
		{max_f32, max_f32, neg_inf, neg_inf},
		{pos_zero, pos_zero, neg_zero, pos_zero},
		{neg_zero, pos_zero, neg_zero, neg_zero},
		{1.5, 2.0, -3.0, pos_zero},
		{-1.5, 2.0, 3.0, pos_zero},
		{-min_sub, min_sub, pos_zero, neg_zero},
		{min_sub, min_sub, neg_zero, pos_zero},
		{transmute(f32)u32(0x1A00_0000), transmute(f32)u32(0x1A00_0000), pos_zero, pos_zero},
		{transmute(f32)u32(0x1A00_0000), transmute(f32)u32(0x1A00_0001), pos_zero, min_sub},
		{pos_inf, 1.0, 0.0, pos_inf},
		{neg_inf, 1.0, 0.0, neg_inf},
	}

	for tc in cases {
		got := intrinsics.fused_mul_add(tc.a, tc.b, tc.c)
		testing.expect_value(t, transmute(u32)got, transmute(u32)tc.want)
	}

	va := #simd[4]f32{transmute(f32)u32(0x3F80_0001), max_f32, 1.5, -min_sub}
	vb := #simd[4]f32{transmute(f32)u32(0x3F80_0001), 2.0, 2.0, min_sub}
	vc := #simd[4]f32{-transmute(f32)u32(0x3F80_0002), -max_f32, -3.0, pos_zero}
	vr := intrinsics.fused_mul_add(va, vb, vc)
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(vr, 0), u32(0x2880_0000))
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(vr, 1), transmute(u32)max_f32)
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(vr, 2), u32(0x0000_0000))
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(vr, 3), u32(0x8000_0000))
}

@(test)
test_runtime_fma_f64 :: proc(t: ^testing.T) {
	pos_inf := transmute(f64)u64(0x7FF0_0000_0000_0000)
	neg_inf := transmute(f64)u64(0xFFF0_0000_0000_0000)
	pos_zero := transmute(f64)u64(0x0000_0000_0000_0000)
	neg_zero := transmute(f64)u64(0x8000_0000_0000_0000)
	max_f64 := transmute(f64)u64(0x7FEF_FFFF_FFFF_FFFF)
	min_sub := transmute(f64)u64(0x0000_0000_0000_0001)

	Case :: struct {
		a, b, c, want: f64,
	}

	cases := [?]Case{
		{transmute(f64)u64(0x3FF0_0000_0000_0001), transmute(f64)u64(0x3FF0_0000_0000_0001), -transmute(f64)u64(0x3FF0_0000_0000_0002), transmute(f64)u64(0x3970_0000_0000_0000)},
		{max_f64, 2.0, -max_f64, max_f64},
		{max_f64, max_f64, neg_inf, neg_inf},
		{pos_zero, pos_zero, neg_zero, pos_zero},
		{neg_zero, pos_zero, neg_zero, neg_zero},
		{1.5, 2.0, -3.0, pos_zero},
		{-1.5, 2.0, 3.0, pos_zero},
		{-min_sub, min_sub, pos_zero, neg_zero},
		{min_sub, min_sub, neg_zero, pos_zero},
		{transmute(f64)u64(0x1E50_0000_0000_0000), transmute(f64)u64(0x1E60_0000_0000_0000), pos_zero, pos_zero},
		{transmute(f64)u64(0x1E50_0000_0000_0000), transmute(f64)u64(0x1E60_0000_0000_0001), pos_zero, min_sub},
		{pos_inf, 1.0, 0.0, pos_inf},
		{neg_inf, 1.0, 0.0, neg_inf},
	}

	for tc in cases {
		got := intrinsics.fused_mul_add(tc.a, tc.b, tc.c)
		testing.expect_value(t, transmute(u64)got, transmute(u64)tc.want)
	}

	va := #simd[2]f64{transmute(f64)u64(0x3FF0_0000_0000_0001), max_f64}
	vb := #simd[2]f64{transmute(f64)u64(0x3FF0_0000_0000_0001), 2.0}
	vc := #simd[2]f64{-transmute(f64)u64(0x3FF0_0000_0000_0002), -max_f64}
	vr := intrinsics.fused_mul_add(va, vb, vc)
	testing.expect_value(t, transmute(u64)intrinsics.simd_extract(vr, 0), u64(0x3970_0000_0000_0000))
	testing.expect_value(t, transmute(u64)intrinsics.simd_extract(vr, 1), transmute(u64)max_f64)
}

@(test)
test_runtime_simd_round :: proc(t: ^testing.T) {
	neg_zero32 := transmute(f32)u32(0x8000_0000)
	neg_zero64 := transmute(f64)u64(0x8000_0000_0000_0000)

	v32 := #simd[4]f32{-2.5, -0.5, 0.5, 1.5}
	tr32 := intrinsics.simd_trunc(v32)
	fl32 := intrinsics.simd_floor(v32)
	ce32 := intrinsics.simd_ceil(v32)
	nr32 := intrinsics.simd_nearest(v32)

	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(tr32, 0), transmute(u32)f32(-2.0))
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(tr32, 1), transmute(u32)neg_zero32)
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(tr32, 2), u32(0))
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(tr32, 3), transmute(u32)f32(1.0))

	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(fl32, 0), transmute(u32)f32(-3.0))
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(fl32, 1), transmute(u32)f32(-1.0))
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(fl32, 2), u32(0))
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(fl32, 3), transmute(u32)f32(1.0))

	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(ce32, 0), transmute(u32)f32(-2.0))
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(ce32, 1), transmute(u32)neg_zero32)
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(ce32, 2), transmute(u32)f32(1.0))
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(ce32, 3), transmute(u32)f32(2.0))

	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(nr32, 0), transmute(u32)f32(-2.0))
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(nr32, 1), transmute(u32)neg_zero32)
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(nr32, 2), u32(0))
	testing.expect_value(t, transmute(u32)intrinsics.simd_extract(nr32, 3), transmute(u32)f32(2.0))

	v64a := #simd[2]f64{-2.5, -0.5}
	v64b := #simd[2]f64{0.5, 1.5}
	testing.expect_value(t, transmute(u64)intrinsics.simd_extract(intrinsics.simd_trunc(v64a), 1), transmute(u64)neg_zero64)
	testing.expect_value(t, transmute(u64)intrinsics.simd_extract(intrinsics.simd_floor(v64a), 1), transmute(u64)f64(-1.0))
	testing.expect_value(t, transmute(u64)intrinsics.simd_extract(intrinsics.simd_ceil(v64a), 1), transmute(u64)neg_zero64)
	testing.expect_value(t, transmute(u64)intrinsics.simd_extract(intrinsics.simd_nearest(v64a), 0), transmute(u64)f64(-2.0))
	testing.expect_value(t, transmute(u64)intrinsics.simd_extract(intrinsics.simd_nearest(v64a), 1), transmute(u64)neg_zero64)
	testing.expect_value(t, transmute(u64)intrinsics.simd_extract(intrinsics.simd_nearest(v64b), 0), u64(0))
	testing.expect_value(t, transmute(u64)intrinsics.simd_extract(intrinsics.simd_nearest(v64b), 1), transmute(u64)f64(2.0))
}
