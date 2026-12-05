package test_issue_2123_errors

E :: enum {a, b, c}
B :: bit_set[E]
L :: bit_set[0..<64]

C :: B{.a, .c}

main :: proc() {
	b := B{.a}
	n := 5
	_ = cast(int)C
	_ = cast(int)b
	_ = cast(f64)C
	_ = cast(B)n
	_ = cast(u8)(L{3})
}
