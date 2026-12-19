package test_issue_2959

with_y :: proc(x: bool, y: string, items: ..string) -> int {
	return 2
}

without_y :: proc(x: bool, items: ..string) -> int {
	return 1
}

group :: proc{with_y, without_y}

main :: proc() {
	va := []string{"a"}
	assert(group(false, ..va)      == 1)
	assert(group(false, "y", ..va) == 2)
}
