package test_internal

import "core:testing"

// A variable holding a procedure is not a constant. Called first, it must not bind to the constant parameter, and the
// procedure's own call must not reuse its lookup.

@(test)
test_proc_group_constant_variable :: proc(t: ^testing.T) {
	Less :: proc(a, b: int) -> bool

	by_runtime  :: proc(less: Less) -> string { return "runtime" }
	by_constant :: proc($less: Less) -> string { return "constant" }
	by :: proc{by_runtime, by_constant}

	less_int :: proc(a, b: int) -> bool { return a < b }
	less := less_int

	testing.expect_value(t, by(less),     "runtime")
	testing.expect_value(t, by(less_int), "constant")
}

@(test)
test_proc_group_constant_variable_other_parameter :: proc(t: ^testing.T) {
	Less :: proc(a, b: int) -> bool

	// both members take the procedure and differ in the other parameter's type
	by_constant :: proc($less: Less, x: int) -> string { return "constant" }
	by_float    :: proc(less: Less, x: f32) -> string { return "float" }
	by :: proc{by_constant, by_float}

	less_int :: proc(a, b: int) -> bool { return a < b }
	less := less_int

	testing.expect_value(t, by(less, 1),     "float")
	testing.expect_value(t, by(less_int, 1), "constant")
}
