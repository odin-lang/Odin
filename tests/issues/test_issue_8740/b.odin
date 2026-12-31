package test_issue_8740

apply_b :: proc(x: int, $f: proc(v: int) -> int) -> int {
	return f(x)
}

declared_outside_b :: proc(x: int) -> int {
	negate :: proc(v: int) -> int { return -v }
	return apply_a(x, proc(v: int) -> int { return negate(v)*2 })
}

declared_inside_b :: proc(x: int) -> int {
	return apply_a(x, proc(v: int) -> int {
		negate :: proc(v: int) -> int { return -v }
		return negate(v)*2
	})
}

polymorphic_b :: proc(x: int) -> int {
	negate :: proc(v: $T) -> T { return -v }
	return apply_a(x, proc(v: int) -> int { return negate(v)*2 })
}
