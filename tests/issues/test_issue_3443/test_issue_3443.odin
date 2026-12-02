package test_issue_3443

Inner :: struct { inner_number_a, inner_number_b: int }
Outer :: struct { using inner: Inner }

Raw :: struct {
	using u: struct #raw_union { i: i32, f: f32 },
	k: int,
}

Pair :: struct { a: int, using inner: Inner }

MIXED :: Pair{1, inner_number_b = 2}

main :: proc() {
	_ = MIXED.inner_number_b
	_ = Outer{inner = {inner_number_a = 1, inner_number_b = 2}, inner_number_a = 3}
	_ = Outer{inner_number_a = 3, inner = {}}
	_ = Raw{i = 1, f = 2, k = 3}
}
