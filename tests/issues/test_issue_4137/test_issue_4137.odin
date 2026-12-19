// Also covers #5947, #6007, #6966 and #8721.
package test_issue_4137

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

B_AS_A : A : B{str = "sub", fail = 3, k = 8}

forty_two :: proc() -> int { return 42 }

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
test_8721_using_fields_of_constant :: proc(t: ^testing.T) {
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

Child :: struct {
	width:  int,
	height: string,
}

Parent :: struct {
	using c: Child,
}

PARENT :: Parent{width = 256, height = "64"}

#assert(PARENT.height == "64")
#assert(PARENT.c.height == "64")

@(test)
test_4137_promoted_field_of_constant :: proc(t: ^testing.T) {
	testing.expect_value(t, PARENT.height, "64")
	testing.expect_value(t, PARENT.c.width, 256)
}

Bits :: struct {
	using a: bit_field u32 {
		x: u32 | 16,
		y: u32 | 16,
	},
	w: int,
}

BITS :: Bits{y = 2, x = 1, w = 3}

#assert(BITS.x == 1 && BITS.y == 2)

@(test)
test_6966_promoted_bit_field_member :: proc(t: ^testing.T) {
	v := BITS
	testing.expect_value(t, v.x, 1)
	testing.expect_value(t, v.y, 2)
	testing.expect_value(t, v.w, 3)

	n := u32(7)
	r := Bits{x = n, w = int(n)}
	testing.expect_value(t, r.x, 7)
	testing.expect_value(t, r.y, 0)
	testing.expect_value(t, r.w, 7)
}

Surface_RGBA :: struct #raw_union {
	using _: struct {
		B, G, R, A: u8,
	},
	e: [4]u8,
}

@(test)
test_6007_promoted_members_of_raw_union :: proc(t: ^testing.T) {
	blah := Surface_RGBA{R = 192, G = 182, B = 255, A = 0}
	testing.expect_value(t, blah.e, [4]u8{255, 182, 192, 0})
}

All :: struct #all_or_none { a, b: int }
Plain :: struct { a, b: int }
Embeds_Plain :: struct #all_or_none { using s: Plain }
Leaf :: struct { y: int }
Embeds_Leaf :: struct #all_or_none { x: int, using l: Leaf }

@(test)
test_5947_all_or_none_through_using :: proc(t: ^testing.T) {
	p := Embeds_Plain{a = 1, b = 2}
	testing.expect_value(t, p.b, 2)
	l := Embeds_Leaf{x = 1, y = 2}
	testing.expect_value(t, l.y, 2)
}

Vec :: struct {
	using p: [3]f32,
	w:       f32,
}

L3 :: struct { c: int }
L2 :: struct { using l3: L3, b: int }
L1 :: struct { using l2: L2, a: int }

Two_Blanks :: struct {
	using _: struct { a: int },
	using _: struct { b: int },
}

VEC :: Vec{y = 2, w = 4}
L1_CONST :: L1{c = 7, a = 1}
TWO_BLANKS :: Two_Blanks{b = 2, a = 1}

#assert(VEC.y == 2 && VEC.w == 4)
#assert(L1_CONST.c == 7 && L1_CONST.l2.l3.c == 7)
#assert(TWO_BLANKS.a == 1 && TWO_BLANKS.b == 2)

@(test)
test_promoted_fields_of_arrays_and_nested_structs :: proc(t: ^testing.T) {
	n := 5
	v := Vec{x = 1, z = f32(n), w = 4}
	testing.expect_value(t, v.p, [3]f32{1, 0, 5})
	testing.expect_value(t, VEC.p, [3]f32{0, 2, 0})

	l := L1{c = n, b = 2, a = 3}
	testing.expect_value(t, l.l2.l3.c, 5)
	testing.expect_value(t, l.b, 2)
	testing.expect_value(t, L1_CONST.c, 7)

	d := Two_Blanks{b = 2, a = n}
	testing.expect_value(t, d.a, 5)
	testing.expect_value(t, d.b, 2)
	testing.expect_value(t, TWO_BLANKS.b, 2)
}
