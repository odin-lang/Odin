// Tests issue #8721 https://github.com/odin-lang/Odin/issues/8721
package test_issue_8721

import "core:testing"

Inner :: struct {
	k: int,
	s: string,
}

A :: struct {
	str:     string,
	fail:    int,
	using c: Inner,
	p:       proc() -> int,
}

B :: struct {
	z:       f32,
	using u: A,
}

// A constant of the embedded type, given a literal of a type that embeds it
B_AS_A : A : B{str = "sub", fail = 3, k = 8}

forty_two :: proc() -> int { return 42 }

// Fields promoted through `using` are set by name in these constants
B_SHORT_STRING :: B{str = " ", fail = 5}
B_NESTED       :: B{z = 2, k = 9, s = "deep"}
B_PROC         :: B{fail = 1, p = forty_two}
B_DIRECT       :: B{u = {str = "direct", fail = 6}}

#assert(B_SHORT_STRING.fail == 5)
#assert(B_SHORT_STRING.u.fail == 5)
#assert(B_SHORT_STRING.str == " ")
#assert(B_NESTED.k == 9 && B_NESTED.c.k == 9 && B_NESTED.u.c.k == 9)
#assert(B_NESTED.s == "deep" && B_NESTED.z == 2)
#assert(B_DIRECT.fail == 6 && B_DIRECT.str == "direct")
#assert(B_AS_A.str == "sub" && B_AS_A.fail == 3 && B_AS_A.k == 8)

@(test)
test_using_fields_of_constant :: proc(t: ^testing.T) {
	fail := B_SHORT_STRING.fail
	testing.expect_value(t, fail, 5)

	u := B_SHORT_STRING.u
	testing.expect_value(t, u.str, " ")
	testing.expect_value(t, u.fail, 5)

	c := B_NESTED.c
	testing.expect_value(t, c.k, 9)
	testing.expect_value(t, c.s, "deep")

	nested := B_NESTED.u
	testing.expect_value(t, nested.fail, 0)
	testing.expect_value(t, nested.k, 9)

	testing.expect_value(t, B_PROC.p(), 42)
	testing.expect_value(t, B_PROC.fail, 1)

	direct := B_DIRECT.u
	testing.expect_value(t, direct.str, "direct")

	sub := B_AS_A.c
	testing.expect_value(t, sub.k, 8)
}
