package test_issue_2678

Raw :: struct {
	p: rawptr,
}

Callback :: struct {
	p: proc "c" (),
}

Index :: enum {
	A,
}

the_proc :: proc() {}

global_struct := Raw{cast(rawptr)the_proc}
global_named  := Raw{p = cast(rawptr)the_proc}
global_array  := [1]rawptr{cast(rawptr)the_proc}
global_proc   := Callback{cast(proc "c" ())the_proc}

main :: proc() {
	want := rawptr(the_proc)

	local_struct := Raw{cast(rawptr)the_proc}
	local_named  := Raw{p = cast(rawptr)the_proc}
	local_paren  := Raw{(cast(rawptr)the_proc)}
	local_array  := [1]rawptr{cast(rawptr)the_proc}
	local_enum   := [Index]rawptr{.A = cast(rawptr)the_proc}
	local_slice  := []rawptr{cast(rawptr)the_proc}
	local_proc   := Callback{cast(proc "c" ())the_proc}

	assert(local_struct.p == want)
	assert(local_named.p  == want)
	assert(local_paren.p  == want)
	assert(local_array[0] == want)
	assert(local_enum[.A] == want)
	assert(local_slice[0] == want)
	assert(rawptr(local_proc.p) == want)

	assert(global_struct.p == want)
	assert(global_named.p  == want)
	assert(global_array[0] == want)
	assert(rawptr(global_proc.p) == want)
}
