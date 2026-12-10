package test_issue_2042

import "core:testing"

different :: proc(a: $S, b: $T) -> string where S != T { return "different" }
same      :: proc(a: $T, b: T) -> string { return "same" }
pair      :: proc {different, same}

same_ptr      :: proc(p: ^$T, q: ^T) -> string { return "same" }
different_ptr :: proc(p: ^$S, q: ^$T) -> string where S != T { return "different" }
pair_ptr      :: proc {same_ptr, different_ptr}

same_slice      :: proc(a: []$T, b: []T) -> string { return "same" }
different_slice :: proc(a: []$S, b: []$T) -> string where S != T { return "different" }
pair_slice      :: proc {same_slice, different_slice}

@(test)
test_issue_2042 :: proc(t: ^testing.T) {
	testing.expect_value(t, pair(1, 1), "same")
	testing.expect_value(t, pair(1, "a"), "different")
	testing.expect_value(t, pair(i32(1), i64(2)), "different")

	a, b: int
	c: f32
	testing.expect_value(t, pair_ptr(&a, &b), "same")
	testing.expect_value(t, pair_ptr(&a, &c), "different")

	xs := []int{1}
	ys := []f32{1}
	testing.expect_value(t, pair_slice(xs, xs), "same")
	testing.expect_value(t, pair_slice(xs, ys), "different")
}
