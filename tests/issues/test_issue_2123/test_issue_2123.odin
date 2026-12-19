package test_issue_2123

import "core:testing"

E :: enum {a, b, c}
B :: bit_set[E]
W :: bit_set[0..<8; u8]
L :: bit_set[0..<64]

C :: B{.a, .c}

#assert(transmute(u8)C == 5)
#assert(transmute(B)u8(5) == C)
#assert(transmute(i8)W{7} == -128)
#assert(transmute(W)i8(-128) == W{7})
#assert(transmute(u64)L{63} == 1 << 63)
#assert(transmute(i64)L{63} == min(i64))

@(test)
test_issue_2123 :: proc(t: ^testing.T) {
	b := B{.a, .c}
	testing.expect_value(t, transmute(u8)b, 5)
	w := W{7}
	testing.expect_value(t, transmute(i8)w, -128)
	n := u64(5)
	testing.expect_value(t, transmute(L)n, L{0, 2})
}
