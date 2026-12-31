package test_issue_polymorphic_defer

end_one :: proc(x: int) {}
end_two :: proc(x, y: int) {}
end_ptr :: proc(x: ^int) {}
end_ptr_pair :: proc(x, y: ^int) {}

@(deferred_in=end_one)
begin_pair :: proc(x: $T, y: int) {}

@(deferred_in=end_one)
begin_one :: proc(x: $T) {}

@(deferred_out=end_one)
begin_out :: proc(x: $T) -> T {return x}

@(deferred_in_out=end_two)
begin_both :: proc(x: $T) -> int {return 0}

@(deferred_in_by_ptr=end_ptr)
begin_ptr :: proc(x: $T) {}

@(deferred_out_by_ptr=end_ptr)
begin_out_ptr :: proc(x: $T) -> T {return x}

@(deferred_in_out_by_ptr=end_ptr_pair)
begin_both_ptr :: proc(x: $T) -> int {return 0}

main :: proc() {
	begin_pair(1, 2)
	begin_one(1) // Matches end_one
	begin_one(i32(1))
	_ = begin_out("wrong")
	_ = begin_both("wrong")
	begin_ptr(i32(1))
	_ = begin_out_ptr("wrong")
	_ = begin_both_ptr("wrong")
}
