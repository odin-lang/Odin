package test_issue_2975

foreign import missing_lib "system:odin_test_issue_2975_missing"

Pair :: struct {
	a, b: i32,
}

@(default_calling_convention="c")
foreign missing_lib {
	missing_proc :: proc(x: i32) -> i32 ---
	missing_var:  Pair
}

State :: struct {
	library: rawptr,
	call:    type_of(missing_proc),
	value:   type_of(missing_var),
}

main :: proc() {
	state: State
	assert(state.call == nil)
	assert(size_of(missing_proc) == size_of(rawptr))
	assert(align_of(missing_var) == align_of(i32))
	assert(size_of(missing_var)  == size_of(Pair))
	assert(offset_of(missing_var.b) == 4)
}
