package test_issue_1942_errors

main :: proc() {
	defer {
		N :: 3
		T :: struct { x: int }
		foo :: proc(x: int) -> int { return x }
		{
			inner :: proc() {}
		}
	}
	defer if K :: 1; true {
	}

	if A :: 1; true {
	}
	for B :: 1; false; {
	}
	switch C :: 1; C {
	case:
	}
}
