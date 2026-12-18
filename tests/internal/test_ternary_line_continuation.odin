package test_internal

import "core:testing"

@(test)
ternary_after_line_continuation :: proc(t: ^testing.T) {
	yes, no := true, false
	a := 1 \
		if yes else 2
	b := 1 \
		if no else 2
	c := 3 \
		when true else 4
	d := "x" \
		if no \
		else "y"
	e := a + b
	if e > 0 {
		e = 10
	}

	testing.expect_value(t, a, 1)
	testing.expect_value(t, b, 2)
	testing.expect_value(t, c, 3)
	testing.expect_value(t, d, "y")
	testing.expect_value(t, e, 10)
}

@(test)
explicit_semicolon_before_line_continuation :: proc(t: ^testing.T) {
	a := 1; \
	b := 2
	testing.expect_value(t, a + b, 3)
}
