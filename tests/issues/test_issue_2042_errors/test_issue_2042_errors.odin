package test_issue_2042_errors

dup_1 :: proc(a: $T) {}
dup_2 :: proc(b: $U) {}
dup   :: proc {dup_1, dup_2}

any_two  :: proc(a: $S, b: $T) {}
same_two :: proc(a: $T, b: T) {}
two      :: proc {any_two, same_two}

main :: proc() {
	dup(1)
	two(1, "a")
	two(1, 1)
}
