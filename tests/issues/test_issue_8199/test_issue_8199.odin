// Tests issue #8199 https://github.com/odin-lang/Odin/issues/8199
// A runtime swizzle wider than 16 bytes must read the whole table, even where the hardware
// table lookup only reads within each 16-byte lane, as x86 `pshufb` does
package test_issue_8199

import "core:simd"
import "core:testing"

TABLE_32   :: #simd[32]u8{1, 3, 5, 7, 9, 11, 13, 15, 17, 19, 21, 23, 25, 27, 29, 31, 33, 35, 37, 39, 41, 43, 45, 47, 49, 51, 53, 55, 57, 59, 61, 63}
REVERSE_32 :: #simd[32]u8{31, 30, 29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 19, 18, 17, 16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0}
EXPECT_32  :: [32]u8{63, 61, 59, 57, 55, 53, 51, 49, 47, 45, 43, 41, 39, 37, 35, 33, 31, 29, 27, 25, 23, 21, 19, 17, 15, 13, 11, 9, 7, 5, 3, 1}

TABLE_64 :: #simd[64]u8{
	100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 115,
	116, 117, 118, 119, 120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131,
	132, 133, 134, 135, 136, 137, 138, 139, 140, 141, 142, 143, 144, 145, 146, 147,
	148, 149, 150, 151, 152, 153, 154, 155, 156, 157, 158, 159, 160, 161, 162, 163,
}
REVERSE_64 :: #simd[64]u8{
	63, 62, 61, 60, 59, 58, 57, 56, 55, 54, 53, 52, 51, 50, 49, 48,
	47, 46, 45, 44, 43, 42, 41, 40, 39, 38, 37, 36, 35, 34, 33, 32,
	31, 30, 29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 19, 18, 17, 16,
	15, 14, 13, 12, 11, 10,  9,  8,  7,  6,  5,  4,  3,  2,  1,  0,
}
EXPECT_64 :: [64]u8{
	163, 162, 161, 160, 159, 158, 157, 156, 155, 154, 153, 152, 151, 150, 149, 148,
	147, 146, 145, 144, 143, 142, 141, 140, 139, 138, 137, 136, 135, 134, 133, 132,
	131, 130, 129, 128, 127, 126, 125, 124, 123, 122, 121, 120, 119, 118, 117, 116,
	115, 114, 113, 112, 111, 110, 109, 108, 107, 106, 105, 104, 103, 102, 101, 100,
}

swizzle_32 :: #force_no_inline proc(table, indices: #simd[32]u8) -> #simd[32]u8 {
	return simd.runtime_swizzle(table, indices)
}

swizzle_64 :: #force_no_inline proc(table, indices: #simd[64]u8) -> #simd[64]u8 {
	return simd.runtime_swizzle(table, indices)
}

@(test)
test_runtime_swizzle_reads_whole_table :: proc(t: ^testing.T) {
	testing.expect_value(t, simd.to_array(swizzle_32(TABLE_32, REVERSE_32)), EXPECT_32)
	testing.expect_value(t, simd.to_array(swizzle_64(TABLE_64, REVERSE_64)), EXPECT_64)
}
