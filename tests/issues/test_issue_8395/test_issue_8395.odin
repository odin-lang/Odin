// Tests issue #8395 https://github.com/odin-lang/Odin/issues/8395
// bit_field fields have no byte offset, so 'offset_of' and 'offset_of_by_string' must reject them rather than crash
package test_issue_8395

B :: bit_field u32 {
	a: u32 | 8,
	b: u32 | 24,
}

S :: struct {
	x: u8,
	using bf: B,
}

main :: proc() {
	// valid: the bit_field itself is an ordinary struct field
	#assert(offset_of(S, bf) == 4)
	#assert(offset_of_by_string(S, "bf") == 4)

	// invalid: a bit_field type, queried directly
	_ = offset_of_by_string(B, "a")
	_ = offset_of_by_string(B, "b")

	// invalid: bit_field fields reached through 'using'
	s: S
	_ = offset_of(S, b)
	_ = offset_of(s.a)
	_ = offset_of_by_string(S, "b")
}
