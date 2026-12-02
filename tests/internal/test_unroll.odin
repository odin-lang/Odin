package test_internal

import "core:testing"

// An `#unroll(N)` loop must visit what the plain 'for' loop visits, in the same order,
// including when the body changes what the loop reads its count from.

@(private="file")
Visit :: struct {
	value: int,
	index: int,
}

// What a plain loop and its `#unroll(N)` form visited
@(private="file")
Visits :: struct {
	N:        int,
	plain:    [dynamic]Visit,
	unrolled: [dynamic]Visit,
}

// Expects the same visits from both loops, then clears them for the next pair
@(private="file")
expect_visits :: proc(t: ^testing.T, seen: ^Visits, loc := #caller_location) {
	defer {
		clear(&seen.plain)
		clear(&seen.unrolled)
	}
	if len(seen.plain) != len(seen.unrolled) {
		testing.expectf(t, false, "N=%d: %d visits, expected %d", seen.N, len(seen.unrolled), len(seen.plain), loc=loc)
		return
	}
	for v, i in seen.plain {
		if seen.unrolled[i] != v {
			testing.expectf(t, false, "N=%d: visit %d is %v, expected %v", seen.N, i, seen.unrolled[i], v, loc=loc)
			return
		}
	}
}

@(private="file")
unroll_array :: proc(t: ^testing.T, seen: ^Visits, $N: int, $C: int) {
	a, b: [C]int
	for &x, i in a { x = 10*i + 1 }
	b = a

	// the elements are read as the loop reaches them, so a write ahead is seen
	for x, i in a {
		append(&seen.plain, Visit{x, i})
		if i+1 < C { a[i+1] += 100 }
	}
	#unroll(N) for x, i in b {
		append(&seen.unrolled, Visit{x, i})
		if i+1 < C { b[i+1] += 100 }
	}
	expect_visits(t, seen)
}

@(private="file")
unroll_arrays :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	unroll_array(t, seen, N, 0)
	unroll_array(t, seen, N, 1)
	unroll_array(t, seen, N, 2)
	unroll_array(t, seen, N, 3)
	unroll_array(t, seen, N, 4)
	unroll_array(t, seen, N, 5)
	unroll_array(t, seen, N, 7)
	unroll_array(t, seen, N, 8)
	unroll_array(t, seen, N, 9)
	unroll_array(t, seen, N, 16)
	unroll_array(t, seen, N, 17)
	unroll_array(t, seen, N, 24)
}

@(private="file")
unroll_slices :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	for count in 0..=3*N {
		s := make([]int, count)
		defer delete(s)
		for &x, i in s { x = 10*i + 1 }

		for x, i in s { append(&seen.plain, Visit{x, i}) }
		#unroll(N) for x, i in s { append(&seen.unrolled, Visit{x, i}) }
		expect_visits(t, seen)

		for _, i in s { append(&seen.plain, Visit{0, i}) }
		#unroll(N) for _, i in s { append(&seen.unrolled, Visit{0, i}) }
		expect_visits(t, seen)

		for _ in s { append(&seen.plain, Visit{}) }
		#unroll(N) for _ in s { append(&seen.unrolled, Visit{}) }
		expect_visits(t, seen)
	}
}

@(private="file")
unroll_dynamic_arrays :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	for count in 0..=3*N {
		a, b: [dynamic]int
		defer delete(a)
		defer delete(b)
		for i in 0..<count {
			append(&a, i)
			append(&b, i)
		}

		for x, i in a {
			append(&seen.plain, Visit{x, i})
			if i == 1 { for _ in 0..<64 { append(&a, 7) } } // reallocates
			if x % 5 == 3 { pop(&a) }
		}
		#unroll(N) for x, i in b {
			append(&seen.unrolled, Visit{x, i})
			if i == 1 { for _ in 0..<64 { append(&b, 7) } } // reallocates
			if x % 5 == 3 { pop(&b) }
		}
		expect_visits(t, seen)
	}
}

@(private="file")
unroll_fixed_capacity_arrays :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	for count in 0..=3*N {
		a, b: [dynamic; 32]int
		for i in 0..<count {
			append(&a, i)
			append(&b, i)
		}

		for x, i in a {
			append(&seen.plain, Visit{x, i})
			if x % 4 == 1 { pop(&a) }
		}
		#unroll(N) for x, i in b {
			append(&seen.unrolled, Visit{x, i})
			if x % 4 == 1 { pop(&b) }
		}
		expect_visits(t, seen)
	}
}

@(private="file")
upper_bound :: proc(calls: ^int, n: int) -> int {
	calls^ += 1
	return n
}

@(private="file")
unroll_ranges :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	for lo in -2..=2 {
		for count in 0..=3*N {
			hi := lo + count

			for v, i in lo..<hi { append(&seen.plain, Visit{v, i}) }
			#unroll(N) for v, i in lo..<hi { append(&seen.unrolled, Visit{v, i}) }
			expect_visits(t, seen)

			for v, i in lo..=hi { append(&seen.plain, Visit{v, i}) }
			#unroll(N) for v, i in lo..=hi { append(&seen.unrolled, Visit{v, i}) }
			expect_visits(t, seen)

			// the upper bound is read again for each element
			n := hi
			for v, i in lo..<n {
				append(&seen.plain, Visit{v, i})
				if v % 3 == 1 { n -= 1 } else if v % 3 == 2 && n < hi + 2 { n += 1 }
			}
			n = hi
			#unroll(N) for v, i in lo..<n {
				append(&seen.unrolled, Visit{v, i})
				if v % 3 == 1 { n -= 1 } else if v % 3 == 2 && n < hi + 2 { n += 1 }
			}
			expect_visits(t, seen)

			// and evaluated again, calls included
			plain_calls, unrolled_calls := 0, 0
			for v, i in lo..=upper_bound(&plain_calls, hi) { append(&seen.plain, Visit{v, i}) }
			#unroll(N) for v, i in lo..=upper_bound(&unrolled_calls, hi) { append(&seen.unrolled, Visit{v, i}) }
			expect_visits(t, seen)
			testing.expect_value(t, unrolled_calls, plain_calls)
		}
	}

	// constant ranges
	for v, i in 3..<17 { append(&seen.plain, Visit{v, i}) }
	#unroll(N) for v, i in 3..<17 { append(&seen.unrolled, Visit{v, i}) }
	expect_visits(t, seen)

	for v, i in -4..=11 { append(&seen.plain, Visit{v, i}) }
	#unroll(N) for v, i in -4..=11 { append(&seen.unrolled, Visit{v, i}) }
	expect_visits(t, seen)
}

// an upper bound made of parameters cannot change, so it is read once
@(private="file")
param_bounds_plain :: proc(lo, hi: int, lo8, hi8: u8, visits: ^[dynamic]Visit) {
	for v, i in lo..<hi { append(visits, Visit{v, i}) }
	for v, i in lo..=hi-1 { append(visits, Visit{v, i}) }
	for v, i in lo8..=hi8 { append(visits, Visit{int(v), i}) }
	for v, i in lo..<int(hi8)*2 { append(visits, Visit{v, i}) }
}

@(private="file")
param_bounds_unrolled :: proc(lo, hi: int, lo8, hi8: u8, visits: ^[dynamic]Visit, $N: int) {
	#unroll(N) for v, i in lo..<hi { append(visits, Visit{v, i}) }
	#unroll(N) for v, i in lo..=hi-1 { append(visits, Visit{v, i}) }
	#unroll(N) for v, i in lo8..=hi8 { append(visits, Visit{int(v), i}) }
	#unroll(N) for v, i in lo..<int(hi8)*2 { append(visits, Visit{v, i}) }
}

@(private="file")
unroll_param_bounds :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	for lo in -1..=1 {
		for count in 0..=3*N {
			for top in ([]u8{0, 1, 7, 254, 255}) {
				param_bounds_plain(lo, lo + count, top - min(top, u8(count)), top, &seen.plain)
				param_bounds_unrolled(lo, lo + count, top - min(top, u8(count)), top, &seen.unrolled, N)
				expect_visits(t, seen)
			}
		}
	}
}

@(private="file")
unroll_range_ends :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	// ..= up to the largest value must not wrap
	for lo in u8(240)..=255 {
		hi := u8(255)
		for v, i in lo..=hi { append(&seen.plain, Visit{int(v), i}) }
		#unroll(N) for v, i in lo..=hi { append(&seen.unrolled, Visit{int(v), i}) }
		expect_visits(t, seen)

		for v, i in lo..=255 { append(&seen.plain, Visit{int(v), i}) }
		#unroll(N) for v, i in lo..=255 { append(&seen.unrolled, Visit{int(v), i}) }
		expect_visits(t, seen)
	}

	for v, i in u8(0)..=255 { append(&seen.plain, Visit{int(v), i}) }
	#unroll(N) for v, i in u8(0)..=255 { append(&seen.unrolled, Visit{int(v), i}) }
	expect_visits(t, seen)

	lo, hi := i8(-128), i8(127)
	for v, i in lo..=hi { append(&seen.plain, Visit{int(v), i}) }
	#unroll(N) for v, i in lo..=hi { append(&seen.unrolled, Visit{int(v), i}) }
	expect_visits(t, seen)

	for v, i in lo..<hi { append(&seen.plain, Visit{int(v), i}) }
	#unroll(N) for v, i in lo..<hi { append(&seen.unrolled, Visit{int(v), i}) }
	expect_visits(t, seen)

	Letter :: enum u8 {A, B, C, D, E, F, G}
	first, last := Letter.B, Letter.G
	for v, i in first..=last { append(&seen.plain, Visit{int(v), i}) }
	#unroll(N) for v, i in first..=last { append(&seen.unrolled, Visit{int(v), i}) }
	expect_visits(t, seen)

	for v, i in Letter.B..=Letter.G { append(&seen.plain, Visit{int(v), i}) }
	#unroll(N) for v, i in Letter.B..=Letter.G { append(&seen.unrolled, Visit{int(v), i}) }
	expect_visits(t, seen)

	top := max(u128)
	for v, i in top-9..=top { append(&seen.plain, Visit{int(top - v), i}) }
	#unroll(N) for v, i in top-9..=top { append(&seen.unrolled, Visit{int(top - v), i}) }
	expect_visits(t, seen)

	for v, i in max(u128)-9..=max(u128) { append(&seen.plain, Visit{int(top - v), i}) }
	#unroll(N) for v, i in max(u128)-9..=max(u128) { append(&seen.unrolled, Visit{int(top - v), i}) }
	expect_visits(t, seen)
}

@(private="file")
unroll_find :: proc(s: []int, key: int, $N: int) -> int {
	#unroll(N) for x, i in s {
		if x == key {
			return i
		}
	}
	return -1
}

@(private="file")
unroll_first :: proc(s: []int, $N: int) -> int {
	#unroll(N) for x in s {
		return x
	}
	return -1
}

@(private="file")
unroll_full_first :: proc(a: [3]int) -> int {
	#unroll for x in a {
		return x
	}
	return -1
}

@(private="file")
unroll_full_first_in_range :: proc() -> int {
	#unroll for i in 4..<7 {
		return i
	}
	return -1
}

// a body which always returns leaves the rest of the unrolled loop unreachable
@test
unroll_body_always_returns :: proc(t: ^testing.T) {
	testing.expect_value(t, unroll_full_first({7, 8, 9}), 7)
	testing.expect_value(t, unroll_full_first_in_range(), 4)
}

@(private="file")
unroll_bodies :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	s := []int{5, 6, 7, 8, 9, 10, 11}
	for x, i in s {
		testing.expect_value(t, unroll_find(s, x, N), i)
	}
	testing.expect_value(t, unroll_find(s, 100, N), -1)
	testing.expect_value(t, unroll_first(s, N), 5)
	testing.expect_value(t, unroll_first(s[:0], N), -1)

	for x, i in s {
		defer append(&seen.plain, Visit{x, i})
		append(&seen.plain, Visit{-x, i})
	}
	#unroll(N) for x, i in s {
		defer append(&seen.unrolled, Visit{x, i})
		append(&seen.unrolled, Visit{-x, i})
	}
	expect_visits(t, seen)

	for x in s[:3] {
		for y in 0..<5 { append(&seen.plain, Visit{x, y}) }
	}
	#unroll(N) for x in s[:3] {
		#unroll(3) for y in 0..<5 { append(&seen.unrolled, Visit{x, y}) }
	}
	expect_visits(t, seen)

	xyzw := [4]int{1, 2, 3, 4}
	for x, i in xyzw.zyx { append(&seen.plain, Visit{x, i}) }
	#unroll(N) for x, i in xyzw.zyx { append(&seen.unrolled, Visit{x, i}) }
	expect_visits(t, seen)
}

// an #soa element with an array type has no address of its own; its components are read as the loop reaches them
@(private="file")
unroll_soa_elem :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	a, _ := make(#soa[dynamic][4]int, 3)
	b, _ := make(#soa[dynamic][4]int, 3)
	defer delete(a)
	defer delete(b)
	for i in 0..<3 {
		a[i] = [4]int{10*i, 10*i + 1, 10*i + 2, 10*i + 3}
		b[i] = a[i]
	}

	for x, i in a[1] {
		append(&seen.plain, Visit{x, i})
		if i+1 < 4 { a[1][i+1] += 100 }
	}
	#unroll(N) for x, i in b[1] {
		append(&seen.unrolled, Visit{x, i})
		if i+1 < 4 { b[1][i+1] += 100 }
	}
	expect_visits(t, seen)
}

@(private="file")
log_elems :: proc(visits: ^[dynamic]Visit, s: []int) {
	for x, i in s { append(visits, Visit{x, i}) }
}

// &x refers to the element itself: a write through it lands in what the loop iterates over
@(private="file")
unroll_by_ref :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	for count in 0..=3*N {
		a := make([]int, count)
		b := make([]int, count)
		defer delete(a)
		defer delete(b)
		for i in 0..<count {
			a[i] = i
			b[i] = i
		}
		for &x, i in a { x = 3*x + i }
		#unroll(N) for &x, i in b { x = 3*x + i }
		log_elems(&seen.plain, a)
		log_elems(&seen.unrolled, b)
		expect_visits(t, seen)

		c, d: [dynamic]int
		defer delete(c)
		defer delete(d)
		append(&c, ..a)
		append(&d, ..a)
		for &x, i in c { x = 3*x + i }
		#unroll(N) for &x, i in d { x = 3*x + i }
		log_elems(&seen.plain, c[:])
		log_elems(&seen.unrolled, d[:])
		expect_visits(t, seen)

		e, f: [dynamic; 32]int
		append(&e, ..a)
		append(&f, ..a)
		for &x, i in e { x = 3*x + i }
		#unroll(N) for &x, i in f { x = 3*x + i }
		log_elems(&seen.plain, e[:])
		log_elems(&seen.unrolled, f[:])
		expect_visits(t, seen)
	}

	g := [9]int{1, 2, 3, 4, 5, 6, 7, 8, 9}
	h := g
	for &x, i in g { x = 3*x + i }
	#unroll(N) for &x, i in h { x = 3*x + i }
	log_elems(&seen.plain, g[:])
	log_elems(&seen.unrolled, h[:])
	expect_visits(t, seen)

	// the components of an #soa element
	soa_a, _ := make(#soa[dynamic][4]int, 2)
	soa_b, _ := make(#soa[dynamic][4]int, 2)
	defer delete(soa_a)
	defer delete(soa_b)
	soa_a[1] = [4]int{1, 2, 3, 4}
	soa_b[1] = soa_a[1]
	for &x, i in soa_a[1] { x = 3*x + i }
	#unroll(N) for &x, i in soa_b[1] { x = 3*x + i }
	for x, i in soa_a[1] { append(&seen.plain, Visit{x, i}) }
	for x, i in soa_b[1] { append(&seen.unrolled, Visit{x, i}) }
	expect_visits(t, seen)

	s := []int{5, 6, 7, 8, 9, 10, 11}
	ptr := unroll_find_ptr(s, 9, N)
	testing.expect(t, ptr == &s[4])
}

// what &x refers to is the slice's element, not a copy on the stack, so it may be returned
@(private="file")
unroll_find_ptr :: proc(s: []int, key: int, $N: int) -> ^int {
	#unroll(N) for &x in s {
		if x == key {
			return &x
		}
	}
	return nil
}

@(private="file")
Branches :: struct {
	skip: u64,
	stop: int,
}

@(private="file")
skips :: proc(b: Branches, i: int) -> bool {
	return b.skip & (1 << uint(i)) != 0
}

// `ok` is false where the body is to leave, for `or_break` and `or_continue`
@(private="file")
leave_if :: proc(leave: bool) -> (int, bool) {
	return 0, !leave
}

// Each place a loop of `count` elements can leave from: one `continue`, one `break`, and every other `continue` before a `break`
@(private="file")
branch_cases :: proc(count: int) -> (cases: [dynamic]Branches) {
	for p in 0..=count {
		append(&cases, Branches{1 << uint(p), -1}, Branches{0, p}, Branches{0x5555_5555_5555_5555, p})
	}
	return
}

// a range's upper bound made of parameters is read once; a local one is read again for each element
@(private="file")
range_branches :: proc(t: ^testing.T, seen: ^Visits, lo, hi: int, b: Branches, $N: int) {
	for v, i in lo..<hi {
		defer append(&seen.plain, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.plain, Visit{v, i})
	}
	#unroll(N) for v, i in lo..<hi {
		defer append(&seen.unrolled, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.unrolled, Visit{v, i})
	}
	expect_visits(t, seen)

	for v, i in lo..=hi {
		defer append(&seen.plain, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.plain, Visit{v, i})
	}
	#unroll(N) for v, i in lo..=hi {
		defer append(&seen.unrolled, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.unrolled, Visit{v, i})
	}
	expect_visits(t, seen)

	n := hi
	for v, i in lo..=n {
		defer append(&seen.plain, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.plain, Visit{v, i})
	}
	#unroll(N) for v, i in lo..=n {
		defer append(&seen.unrolled, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.unrolled, Visit{v, i})
	}
	expect_visits(t, seen)
}

// `break` and `continue` from each copy, in a group and in the tail, with a defer which runs on both
@(private="file")
unroll_branches :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	for count in 0..=3*N {
		s := make([]int, count)
		defer delete(s)
		for &x, i in s { x = 10*i + 1 }
		d: [dynamic]int
		defer delete(d)
		append(&d, ..s)

		cases := branch_cases(count)
		defer delete(cases)
		for b in cases {
			for x, i in s {
				defer append(&seen.plain, Visit{-x, i})
				if i == b.stop { break }
				if skips(b, i) { continue }
				append(&seen.plain, Visit{x, i})
			}
			#unroll(N) for x, i in s {
				defer append(&seen.unrolled, Visit{-x, i})
				if i == b.stop { break }
				if skips(b, i) { continue }
				append(&seen.unrolled, Visit{x, i})
			}
			expect_visits(t, seen)

			for x, i in d {
				defer append(&seen.plain, Visit{-x, i})
				if i == b.stop { break }
				if skips(b, i) { continue }
				append(&seen.plain, Visit{x, i})
			}
			#unroll(N) for x, i in d {
				defer append(&seen.unrolled, Visit{-x, i})
				_ = leave_if(i == b.stop) or_break
				_ = leave_if(skips(b, i)) or_continue
				append(&seen.unrolled, Visit{x, i})
			}
			expect_visits(t, seen)

			range_branches(t, seen, -1, count-1, b, N)
		}
	}

	// a body which always leaves makes the rest of its copy unreachable
	s := []int{1, 2, 3, 4, 5}
	for x, i in s { append(&seen.plain, Visit{x, i}); break }
	#unroll(N) for x, i in s { append(&seen.unrolled, Visit{x, i}); break }
	expect_visits(t, seen)

	for x, i in s { append(&seen.plain, Visit{x, i}); continue }
	#unroll(N) for x, i in s { append(&seen.unrolled, Visit{x, i}); continue }
	expect_visits(t, seen)

	// `continue` from the last copy still stops a ..= range at the largest value of its type
	cases := branch_cases(6)
	defer delete(cases)
	for b in cases {
		for v, i in u8(250)..=255 {
			defer append(&seen.plain, Visit{-int(v), i})
			if i == b.stop { break }
			if skips(b, i) { continue }
			append(&seen.plain, Visit{int(v), i})
		}
		#unroll(N) for v, i in u8(250)..=255 {
			defer append(&seen.unrolled, Visit{-int(v), i})
			if i == b.stop { break }
			if skips(b, i) { continue }
			append(&seen.unrolled, Visit{int(v), i})
		}
		expect_visits(t, seen)
	}
}

// labelled `break` and `continue` from an inner loop, plain or unrolled, to an outer one
@(private="file")
unroll_labelled_branches :: proc(t: ^testing.T, seen: ^Visits, $N: int) {
	s := []int{1, 2, 3, 4, 5, 6, 7}
	cases := branch_cases(len(s))
	defer delete(cases)

	want: [dynamic]Visit
	defer delete(want)

	for b in cases {
		clear(&want)
		plain: for x, i in s {
			for y in 0..<3 {
				defer append(&want, Visit{-x, y})
				if y == 1 && i == b.stop { break plain }
				if y == 1 && skips(b, i) { continue plain }
				append(&want, Visit{x, y})
			}
		}

		unrolled_in_unrolled: #unroll(N) for x, i in s {
			#unroll(2) for y in 0..<3 {
				defer append(&seen.unrolled, Visit{-x, y})
				if y == 1 && i == b.stop { break unrolled_in_unrolled }
				if y == 1 && skips(b, i) { continue unrolled_in_unrolled }
				append(&seen.unrolled, Visit{x, y})
			}
		}
		append(&seen.plain, ..want[:])
		expect_visits(t, seen)

		plain_in_unrolled: #unroll(N) for x, i in s {
			for y in 0..<3 {
				defer append(&seen.unrolled, Visit{-x, y})
				_ = leave_if(y == 1 && i == b.stop) or_break plain_in_unrolled
				_ = leave_if(y == 1 && skips(b, i)) or_continue plain_in_unrolled
				append(&seen.unrolled, Visit{x, y})
			}
		}
		append(&seen.plain, ..want[:])
		expect_visits(t, seen)

		unrolled_in_plain: for x, i in s {
			#unroll(N) for y in 0..<3 {
				defer append(&seen.unrolled, Visit{-x, y})
				if y == 1 && i == b.stop { break unrolled_in_plain }
				if y == 1 && skips(b, i) { continue unrolled_in_plain }
				append(&seen.unrolled, Visit{x, y})
			}
		}
		append(&seen.plain, ..want[:])
		expect_visits(t, seen)

		full_in_unrolled: #unroll(N) for x, i in s {
			#unroll for y in 0..<3 {
				defer append(&seen.unrolled, Visit{-x, y})
				if y == 1 && i == b.stop { break full_in_unrolled }
				if y == 1 && skips(b, i) { continue full_in_unrolled }
				append(&seen.unrolled, Visit{x, y})
			}
		}
		append(&seen.plain, ..want[:])
		expect_visits(t, seen)
	}
}

@(private="file")
unroll_all :: proc(t: ^testing.T, $N: int) {
	seen := Visits{N = N}
	defer delete(seen.plain)
	defer delete(seen.unrolled)

	unroll_arrays(t, &seen, N)
	unroll_slices(t, &seen, N)
	unroll_dynamic_arrays(t, &seen, N)
	unroll_fixed_capacity_arrays(t, &seen, N)
	unroll_ranges(t, &seen, N)
	unroll_param_bounds(t, &seen, N)
	unroll_range_ends(t, &seen, N)
	unroll_bodies(t, &seen, N)
	unroll_soa_elem(t, &seen, N)
	unroll_by_ref(t, &seen, N)
	unroll_branches(t, &seen, N)
	unroll_labelled_branches(t, &seen, N)
}

// a full unroll reads its elements, or refers to them, where they are
@test
unroll_full_arrays :: proc(t: ^testing.T) {
	a := [5]int{1, 2, 3, 4, 5}
	b := a
	for &x, i in a { x = 3*x + i }
	#unroll for &x, i in b { x = 3*x + i }
	testing.expect_value(t, b, a)

	ptrs: [5]^int
	#unroll for &x, i in b { ptrs[i] = &x }
	for p, i in ptrs { testing.expect(t, p == &b[i]) }

	Letter :: enum {A, B, C, D}
	e := [Letter]int{.A = 1, .B = 2, .C = 3, .D = 4}
	f := e
	for &x, k in e { x = 10*x + int(k) }
	#unroll for &x, k in f { x = 10*x + int(k) }
	testing.expect_value(t, f, e)

	plain, unrolled := 0, 0
	for x, k in e { plain = 7*plain + x*int(k) }
	#unroll for x, k in f { unrolled = 7*unrolled + x*int(k) }
	testing.expect_value(t, unrolled, plain)

	Gappy :: enum {A = 2, B = 5, C = 6}
	g := #sparse[Gappy]int{.A = 1, .B = 2, .C = 3}
	h := g
	for &x, k in g { x = 10*x + int(k) }
	#unroll for &x, k in h { x = 10*x + int(k) }
	testing.expect_value(t, h, g)

	soa_a, _ := make(#soa[dynamic][4]int, 2)
	soa_b, _ := make(#soa[dynamic][4]int, 2)
	defer delete(soa_a)
	defer delete(soa_b)
	soa_a[1] = [4]int{1, 2, 3, 4}
	soa_b[1] = soa_a[1]
	for &x, i in soa_a[1] { x = 3*x + i }
	#unroll for &x, i in soa_b[1] { x = 3*x + i }
	testing.expect_value(t, soa_b[1], soa_a[1])
}

// `break` and `continue` in a full unroll, which has no loop of its own
@test
unroll_full_branches :: proc(t: ^testing.T) {
	seen: Visits
	defer delete(seen.plain)
	defer delete(seen.unrolled)

	Letter :: enum {A, B, C, D, E, F, G}
	a := [7]int{1, 2, 3, 4, 5, 6, 7}
	cases := branch_cases(len(a))
	defer delete(cases)

	for b in cases {
		for x, i in a {
			defer append(&seen.plain, Visit{-x, i})
			if i == b.stop { break }
			if skips(b, i) { continue }
			append(&seen.plain, Visit{x, i})
		}
		#unroll for x, i in a {
			defer append(&seen.unrolled, Visit{-x, i})
			if i == b.stop { break }
			if skips(b, i) { continue }
			append(&seen.unrolled, Visit{x, i})
		}
		expect_visits(t, &seen)

		for v, i in 3..<10 {
			defer append(&seen.plain, Visit{-v, i})
			if i == b.stop { break }
			if skips(b, i) { continue }
			append(&seen.plain, Visit{v, i})
		}
		#unroll for v, i in 3..<10 {
			defer append(&seen.unrolled, Visit{-v, i})
			_ = leave_if(i == b.stop) or_break
			_ = leave_if(skips(b, i)) or_continue
			append(&seen.unrolled, Visit{v, i})
		}
		expect_visits(t, &seen)

		for e, i in Letter {
			defer append(&seen.plain, Visit{-int(e), i})
			if i == b.stop { break }
			if skips(b, i) { continue }
			append(&seen.plain, Visit{int(e), i})
		}
		#unroll for e, i in Letter {
			defer append(&seen.unrolled, Visit{-int(e), i})
			if i == b.stop { break }
			if skips(b, i) { continue }
			append(&seen.unrolled, Visit{int(e), i})
		}
		expect_visits(t, &seen)

		for r, i in "abcdefg" {
			defer append(&seen.plain, Visit{-int(r), i})
			if i == b.stop { break }
			if skips(b, i) { continue }
			append(&seen.plain, Visit{int(r), i})
		}
		#unroll for r, i in "abcdefg" {
			defer append(&seen.unrolled, Visit{-int(r), i})
			if i == b.stop { break }
			if skips(b, i) { continue }
			append(&seen.unrolled, Visit{int(r), i})
		}
		expect_visits(t, &seen)

		plain: for x, i in a {
			for y in 0..<3 {
				defer append(&seen.plain, Visit{-x, y})
				if y == 1 && i == b.stop { break plain }
				if y == 1 && skips(b, i) { continue plain }
				append(&seen.plain, Visit{x, y})
			}
		}
		full_in_full: #unroll for x, i in a {
			#unroll for y in 0..<3 {
				defer append(&seen.unrolled, Visit{-x, y})
				if y == 1 && i == b.stop { break full_in_full }
				if y == 1 && skips(b, i) { continue full_in_full }
				append(&seen.unrolled, Visit{x, y})
			}
		}
		expect_visits(t, &seen)
	}

	// a body which always leaves makes the rest of the copies unreachable
	for x, i in a { append(&seen.plain, Visit{x, i}); break }
	#unroll for x, i in a { append(&seen.unrolled, Visit{x, i}); break }
	expect_visits(t, &seen)

	for x, i in a { append(&seen.plain, Visit{x, i}); continue }
	#unroll for x, i in a { append(&seen.unrolled, Visit{x, i}); continue }
	expect_visits(t, &seen)
}

@test
unroll_n_matches_plain_loop :: proc(t: ^testing.T) {
	unroll_all(t, 1)
	unroll_all(t, 2)
	unroll_all(t, 3)
	unroll_all(t, 4)
	unroll_all(t, 5)
	unroll_all(t, 7)
	unroll_all(t, 8)
}
