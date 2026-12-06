#+build i386, amd64
package test_issue_8199

import "core:simd"
import "core:sys/info"
import "core:testing"

// A procedure enabling AVX2 or AVX-512BW of its own uses `vpshufb` for the wide swizzles

@(enable_target_feature="avx2")
swizzle_32_avx2 :: #force_no_inline proc(table, indices: #simd[32]u8) -> #simd[32]u8 {
	return simd.runtime_swizzle(table, indices)
}

@(enable_target_feature="avx512bw")
swizzle_64_avx512bw :: #force_no_inline proc(table, indices: #simd[64]u8) -> #simd[64]u8 {
	return simd.runtime_swizzle(table, indices)
}

@(test)
test_runtime_swizzle_reads_whole_table_with_target_features :: proc(t: ^testing.T) {
	features := info.cpu_features()
	if .avx2 in features {
		testing.expect_value(t, simd.to_array(swizzle_32_avx2(TABLE_32, REVERSE_32)), EXPECT_32)
	}
	if .avx512bw in features {
		testing.expect_value(t, simd.to_array(swizzle_64_avx512bw(TABLE_64, REVERSE_64)), EXPECT_64)
	}
}
