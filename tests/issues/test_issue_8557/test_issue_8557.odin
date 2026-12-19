// Tests issue #8557 https://github.com/odin-lang/Odin/issues/8557
// A shallower array is broadcast to every element, so it only casts when the whole array casts to the element
package test_issue_8557

main :: proc() {
	a: [2]int
	c: [2][1]int

	// valid: element by element at equal depth, broadcast of the whole array otherwise
	_ = cast([2][1]f32)c
	_ = cast([2][2]int)a
	_ = cast([2][2]f32)a

	// invalid: '[2]int' does not cast to '[1]int', '[1]u8' or '[3][1]int'
	_ = cast([2][1]int)a
	_ = cast([2][1]u8)((a + 255) & 255)
	_ = cast([2][3][1]int)a
}
