package test_internal

import "core:testing"

// `x := []int{0}` lets the variable reuse the compound literal's storage, which is a stack saving.
// `x: U = []int{0}` is not the same thing: the variable is a union and the literal is one of its
// variants, so reusing that storage bound the variable to a bare `[]int` and never built the union.
// A later type assertion then reached the backend with the wrong operand type
@(test)
union_declared_from_a_variant_compound_literal :: proc(t: ^testing.T) {
	U :: union { []int, int }
	S :: struct { a: int }
	V :: union { S, int }
	A :: union { [2]int, int }

	x: U = []int{7}
	if v, ok := x.([]int); testing.expect(t, ok, "slice variant lost") {
		testing.expect_value(t, len(v), 1)
		testing.expect_value(t, v[0], 7)
	}

	// the same shape through a switch, which is how the union is usually consumed
	got := 0
	switch v in x {
	case []int: got = v[0]
	case int:   got = -1
	}
	testing.expect_value(t, got, 7)

	s: V = S{5}
	if v, ok := s.(S); testing.expect(t, ok, "struct variant lost") {
		testing.expect_value(t, v.a, 5)
	}

	a: A = [2]int{3, 4}
	if v, ok := a.([2]int); testing.expect(t, ok, "array variant lost") {
		testing.expect_value(t, v[1], 4)
	}

	// the reuse is still correct when the variable IS the literal
	plain := []int{1, 2}
	testing.expect_value(t, plain[1], 2)
	ps := S{9}
	testing.expect_value(t, ps.a, 9)
}

@(private="file") Broadcast_Union :: union { [4]int, string }
@(private="file") Broadcast_Struct :: struct { u: Broadcast_Union, n: int }
@(private="file") broadcast_global := Broadcast_Struct{u = 1}

@(test)
union_array_variant_broadcast_in_compound_literal :: proc(t: ^testing.T) {
	ONES :: [4]int{1, 1, 1, 1}
	Single :: struct { u: union { [4]int } }
	Floats :: struct { u: union { [4]f32, string } }
	Matrix :: struct { u: union { matrix[2, 2]f32, string } }
	Bools :: struct { u: union { [4]bool, string } }

	expect_ones :: proc(t: ^testing.T, u: Broadcast_Union, loc := #caller_location) {
		v, _ := u.([4]int)
		testing.expect_value(t, v, ONES, loc)
	}

	n := 3
	s := Broadcast_Struct{u = 1, n = n}
	expect_ones(t, s.u)
	testing.expect_value(t, s.n, 3)

	a := [2]Broadcast_Union{1, "x"}
	expect_ones(t, a[0])
	testing.expect_value(t, a[1].(string), "x")

	sl := []Broadcast_Union{1}
	expect_ones(t, sl[0])

	nested := [1]Broadcast_Struct{{u = 1}}
	expect_ones(t, nested[0].u)

	expect_ones(t, broadcast_global.u)

	single := Single{u = 1}
	testing.expect_value(t, single.u.([4]int), ONES)

	floats := Floats{u = 1.5}
	testing.expect_value(t, floats.u.([4]f32), [4]f32{1.5, 1.5, 1.5, 1.5})

	m := Matrix{u = 2}
	testing.expect_value(t, m.u.(matrix[2, 2]f32), matrix[2, 2]f32{2, 0, 0, 2})

	x, y := 1, 1
	bools := Bools{u = x == y}
	testing.expect_value(t, bools.u.([4]bool), [4]bool{true, true, true, true})
}
