package test_unroll_missing_return

// A labelled `break` within an `#unroll` loop leaves the loop it names, so that loop can end and a return must follow it

lookup :: proc(x: int) -> (int, bool) {
	return x, x != 0
}

full_unroll :: proc(arr: [4]int, key: int) -> int {
	outer: for {
		#unroll for x in arr {
			if x == key { break outer }
		}
	}
} // missing return

unroll_n :: proc(s: []int, key: int) -> int {
	outer: for {
		#unroll(2) for x in s {
			if x == key { break outer }
		}
	}
} // missing return

unroll_or_break :: proc(s: []int) -> int {
	outer: for {
		#unroll(2) for x in s {
			_ = lookup(x) or_break outer
		}
	}
} // missing return

// an unlabelled `break` leaves only the `#unroll` loop, so the outer loop never ends
never_ends :: proc(arr: [4]int) -> int {
	for {
		#unroll for x in arr {
			if x == 0 { break }
		}
	}
}

main :: proc() {
	arr := [4]int{1, 2, 3, 4}
	_ = full_unroll(arr, 2)
	_ = unroll_n(arr[:], 2)
	_ = unroll_or_break(arr[:])
	_ = never_ends(arr)
}
