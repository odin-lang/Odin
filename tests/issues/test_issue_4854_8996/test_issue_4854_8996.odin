// Tests issues #4854 https://github.com/odin-lang/Odin/issues/4854 and #8996 https://github.com/odin-lang/Odin/issues/8996
package test_issue_4854_8996

import "core:testing"

WEIGHT: f32 : 0.25

@(test)
test_typed_constant_times_square_matrix :: proc(t: ^testing.T) {
	m := matrix[2, 2]f32{1, 2, 3, 4}
	testing.expect_value(t, f32(2) * m, matrix[2, 2]f32{2, 4, 6, 8})
}

@(test)
test_typed_constant_times_nonsquare_matrix :: proc(t: ^testing.T) {
	a := matrix[2, 3]f32{4, 8, 12, 16, 20, 24}
	b := matrix[2, 3]f32{0, 4, 0, 4, 0, 4}
	blend: matrix[2, 3]f32 = WEIGHT * a + (1 - WEIGHT) * b
	testing.expect_value(t, blend, matrix[2, 3]f32{1, 5, 3, 7, 5, 9})
}

@(test)
test_typed_constant_times_matrix_vector_as_array :: proc(t: ^testing.T) {
	m := matrix[3, 2]f32{1, 2, 3, 4, 5, 6}
	v := [2]f32{1, 1}
	r: [3]f32 = f32(2) * (m * v)
	testing.expect_value(t, r, [3]f32{6, 14, 22})
}
