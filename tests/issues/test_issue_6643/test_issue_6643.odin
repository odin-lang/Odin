// Tests issue #6643 https://github.com/odin-lang/Odin/issues/6643
package test_issue_6643

import "core:testing"

VALUES :: [3]f32{42, 777, 12}

Dummy :: struct {
	v: [3]f32,
}

@(test)
negated_array_in_struct_literal :: proc(t: ^testing.T) {
	dummy := Dummy{v = -VALUES}
	testing.expect_value(t, dummy.v, [3]f32{-42, -777, -12})
}
