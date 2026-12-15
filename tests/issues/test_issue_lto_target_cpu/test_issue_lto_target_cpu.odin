// With -lto, the linker compiles each procedure for the CPU and features its attributes name, else for its own default.
// A procedure relying on the default -microarch had no such attributes, and the linker built it for plain `x86-64`.
// `swizzle` below has SSSE3 from `simd_runtime_swizzle`, and inlined into the test it left a shuffle LLVM could not select.
package test_issues

import "base:intrinsics"
import "core:simd"
import "core:testing"

@(private="file")
lto_table := #simd[16]u8{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}
@(private="file")
lto_indices := #simd[16]u8{15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0}

@(private="file")
swizzle :: #force_inline proc "contextless" (table, indices: #simd[16]u8) -> #simd[16]u8 {
	return intrinsics.simd_runtime_swizzle(table, indices)
}

@(test)
test_lto_target_cpu :: proc(t: ^testing.T) {
	// Loaded at run time, so the shuffle is not folded away.
	table   := intrinsics.volatile_load(&lto_table)
	indices := intrinsics.volatile_load(&lto_indices)
	testing.expect_value(t, simd.to_array(swizzle(table, indices)), [16]u8{15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0})
}
