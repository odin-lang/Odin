package test_unroll_by_ref_errors

// `#unroll for &x` refers to each element, so it is allowed only where a plain 'for' loop allows it

Letter :: enum {A, B, C}

TABLE :: [3]int{1, 2, 3}

table :: proc() -> [3]int {
	return TABLE
}

main :: proc() {
	arr := [3]int{1, 2, 3}
	lo, hi := 0, 3

	#unroll for &i in 0..<3 { _ = i }                 // a range's values
	#unroll(2) for &i in lo..<hi { _ = i }            // a range's values
	#unroll for _, &i in arr { _ = i }                // the index
	#unroll for &r in "abc" { _ = r }                 // a string's runes
	#unroll for &l in Letter { _ = l }                // an enum's values
	#unroll for &x in TABLE { _ = x }                 // a constant
	#unroll(2) for &x in table() { _ = x }            // a call's result
}
