package test_internal

import "base:intrinsics"
import "core:c/libc"
import "core:sys/posix"
import "core:testing"

// An `#unroll(N, tail=TAIL)` loop must visit what the plain 'for' loop visits, in the same order,
// including when the body changes what the loop reads its count from.

@(private="file")
Visit :: struct {
	value: int,
	index: int,
}

// What a plain loop and its `#unroll(N, tail=TAIL)` form visited
@(private="file")
Visits :: struct {
	N:        int,
	tail:     intrinsics.Unroll_Tail,
	plain:    [dynamic]Visit,
	unrolled: [dynamic]Visit,
}

@(private="file")
Pair :: struct {
	a: int,
	b: int,
}

@(private="file")
Scattered :: enum i8 {A = 20, B = -3, C = 7, D = 8, E = 100, F = -128, G = 0, H = 9, I = 1, J = 2, K = 3}

@(private="file")
Offset :: enum {A = 3, B, C, D, E, F, G, H, I, J, K}

@(private="file")
Gappy :: enum {A = 2, B = 5, C = 6, D = 9, E = 10, F = 14}

// Expects the same visits from both loops, then clears them for the next pair
@(private="file")
expect_visits :: proc(t: ^testing.T, seen: ^Visits, loc := #caller_location) {
	defer {
		clear(&seen.plain)
		clear(&seen.unrolled)
	}
	if len(seen.plain) != len(seen.unrolled) {
		testing.expectf(t, false, "N=%d %v: %d visits, expected %d", seen.N, seen.tail, len(seen.unrolled), len(seen.plain), loc=loc)
		return
	}
	for v, i in seen.plain {
		if seen.unrolled[i] != v {
			testing.expectf(t, false, "N=%d %v: visit %d is %v, expected %v", seen.N, seen.tail, i, seen.unrolled[i], v, loc=loc)
			return
		}
	}
}

@(private="file")
unroll_array :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail, $C: int) {
	a, b: [C]int
	for &x, i in a { x = 10*i + 1 }
	b = a

	// the elements are read as the loop reaches them, so a write ahead is seen
	for x, i in a {
		append(&seen.plain, Visit{x, i})
		if i+1 < C { a[i+1] += 100 }
	}
	#unroll(N, tail=TAIL) for x, i in b {
		append(&seen.unrolled, Visit{x, i})
		if i+1 < C { b[i+1] += 100 }
	}
	expect_visits(t, seen)

	c, d: #soa[C]Pair
	for &p, i in c { p = Pair{i, 10*i} }
	d = c
	for p, i in c {
		append(&seen.plain, Visit{p.a + p.b, i})
		if i+1 < C { c[i+1].b += 100 }
	}
	#unroll(N, tail=TAIL) for p, i in d {
		append(&seen.unrolled, Visit{p.a + p.b, i})
		if i+1 < C { d[i+1].b += 100 }
	}
	expect_visits(t, seen)
}

@(private="file")
unroll_arrays :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	unroll_array(t, seen, N, TAIL, 0)
	unroll_array(t, seen, N, TAIL, 1)
	unroll_array(t, seen, N, TAIL, 2)
	unroll_array(t, seen, N, TAIL, 3)
	unroll_array(t, seen, N, TAIL, 4)
	unroll_array(t, seen, N, TAIL, 5)
	unroll_array(t, seen, N, TAIL, 7)
	unroll_array(t, seen, N, TAIL, 8)
	unroll_array(t, seen, N, TAIL, 9)
	unroll_array(t, seen, N, TAIL, 16)
	unroll_array(t, seen, N, TAIL, 17)
	unroll_array(t, seen, N, TAIL, 24)
}

@(private="file")
unroll_slices :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	for count in 0..=3*N {
		s := make([]int, count)
		defer delete(s)
		for &x, i in s { x = 10*i + 1 }

		for x, i in s { append(&seen.plain, Visit{x, i}) }
		#unroll(N, tail=TAIL) for x, i in s { append(&seen.unrolled, Visit{x, i}) }
		expect_visits(t, seen)

		for _, i in s { append(&seen.plain, Visit{0, i}) }
		#unroll(N, tail=TAIL) for _, i in s { append(&seen.unrolled, Visit{0, i}) }
		expect_visits(t, seen)

		for _ in s { append(&seen.plain, Visit{}) }
		#unroll(N, tail=TAIL) for _ in s { append(&seen.unrolled, Visit{}) }
		expect_visits(t, seen)
	}
}

@(private="file")
unroll_dynamic_arrays :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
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
		#unroll(N, tail=TAIL) for x, i in b {
			append(&seen.unrolled, Visit{x, i})
			if i == 1 { for _ in 0..<64 { append(&b, 7) } } // reallocates
			if x % 5 == 3 { pop(&b) }
		}
		expect_visits(t, seen)
	}
}

@(private="file")
unroll_fixed_capacity_arrays :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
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
		#unroll(N, tail=TAIL) for x, i in b {
			append(&seen.unrolled, Visit{x, i})
			if x % 4 == 1 { pop(&b) }
		}
		expect_visits(t, seen)
	}
}

// An #soa element is read through its columns as the loop reaches it; the length is read once
@(private="file")
unroll_soa_arrays :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	for count in 0..=3*N {
		a, _ := make(#soa[dynamic]Pair, count)
		b, _ := make(#soa[dynamic]Pair, count)
		defer delete(a)
		defer delete(b)
		for i in 0..<count {
			a[i] = Pair{i, 10*i}
			b[i] = a[i]
		}

		s, r := a[:], b[:]
		for p, i in s {
			append(&seen.plain, Visit{p.a + p.b, i})
			if i+1 < count { s[i+1].b += 100 }
		}
		#unroll(N, tail=TAIL) for p, i in r {
			append(&seen.unrolled, Visit{p.a + p.b, i})
			if i+1 < count { r[i+1].b += 100 }
		}
		expect_visits(t, seen)

		cases := branch_cases(count)
		defer delete(cases)
		for c in cases {
			for p, i in s {
				defer append(&seen.plain, Visit{-p.a, i})
				if i == c.stop { break }
				if skips(c, i) { continue }
				append(&seen.plain, Visit{p.b, i})
			}
			#unroll(N, tail=TAIL) for p, i in r {
				defer append(&seen.unrolled, Visit{-p.a, i})
				if i == c.stop { break }
				if skips(c, i) { continue }
				append(&seen.unrolled, Visit{p.b, i})
			}
			expect_visits(t, seen)
		}

		for p, i in a {
			append(&seen.plain, Visit{p.a + p.b, i})
			if i == 1 { for _ in 0..<64 { append(&a, Pair{7, 7}) } } // reallocates
			if i+1 < count { a[i+1].a += 1000 }
		}
		#unroll(N, tail=TAIL) for p, i in b {
			append(&seen.unrolled, Visit{p.a + p.b, i})
			if i == 1 { for _ in 0..<64 { append(&b, Pair{7, 7}) } } // reallocates
			if i+1 < count { b[i+1].a += 1000 }
		}
		expect_visits(t, seen)

		f, g: #soa[dynamic; 32]Pair
		for i in 0..<count {
			append(&f, Pair{i, 10*i})
			append(&g, Pair{i, 10*i})
		}
		for p, i in f {
			append(&seen.plain, Visit{p.a + p.b, i})
			if i+1 < count { f[i+1].b += 100 }
		}
		#unroll(N, tail=TAIL) for p, i in g {
			append(&seen.unrolled, Visit{p.a + p.b, i})
			if i+1 < count { g[i+1].b += 100 }
		}
		expect_visits(t, seen)
	}
}

// An enum type's values come in the order they are declared; an enumerated array's index starts from its lowest value
@(private="file")
unroll_enums :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	cases := branch_cases(11)
	defer delete(cases)
	for c in cases {
		for v, i in Scattered {
			defer append(&seen.plain, Visit{-int(v), i})
			if i == c.stop { break }
			if skips(c, i) { continue }
			append(&seen.plain, Visit{int(v), i})
		}
		#unroll(N, tail=TAIL) for v, i in Scattered {
			defer append(&seen.unrolled, Visit{-int(v), i})
			if i == c.stop { break }
			if skips(c, i) { continue }
			append(&seen.unrolled, Visit{int(v), i})
		}
		expect_visits(t, seen)
	}

	a: [Offset]int
	for &x, k in a { x = 10*int(k) + 1 }
	b := a
	for x, k in a {
		append(&seen.plain, Visit{x, int(k)})
		if k < .K { a[Offset(int(k) + 1)] += 100 }
	}
	#unroll(N, tail=TAIL) for x, k in b {
		append(&seen.unrolled, Visit{x, int(k)})
		if k < .K { b[Offset(int(k) + 1)] += 100 }
	}
	expect_visits(t, seen)

	for &x, k in a { x = 3*x + int(k) }
	#unroll(N, tail=TAIL) for &x, k in b { x = 3*x + int(k) }
	for x, k in a { append(&seen.plain, Visit{x, int(k)}) }
	for x, k in b { append(&seen.unrolled, Visit{x, int(k)}) }
	expect_visits(t, seen)

	g: #sparse[Gappy]int
	for &x, k in g { x = int(k) }
	h := g
	for &x, k in g {
		x = 5*x - int(k)
		append(&seen.plain, Visit{x, int(k)})
	}
	#unroll(N, tail=TAIL) for &x, k in h {
		x = 5*x - int(k)
		append(&seen.unrolled, Visit{x, int(k)})
	}
	expect_visits(t, seen)
}

@(private="file")
upper_bound :: proc(calls: ^int, n: int) -> int {
	calls^ += 1
	return n
}

@(private="file")
unroll_ranges :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	for lo in -2..=2 {
		for count in 0..=3*N {
			hi := lo + count

			for v, i in lo..<hi { append(&seen.plain, Visit{v, i}) }
			#unroll(N, tail=TAIL) for v, i in lo..<hi { append(&seen.unrolled, Visit{v, i}) }
			expect_visits(t, seen)

			for v, i in lo..=hi { append(&seen.plain, Visit{v, i}) }
			#unroll(N, tail=TAIL) for v, i in lo..=hi { append(&seen.unrolled, Visit{v, i}) }
			expect_visits(t, seen)

			// the upper bound is read again for each element
			n := hi
			for v, i in lo..<n {
				append(&seen.plain, Visit{v, i})
				if v % 3 == 1 { n -= 1 } else if v % 3 == 2 && n < hi + 2 { n += 1 }
			}
			n = hi
			#unroll(N, tail=TAIL) for v, i in lo..<n {
				append(&seen.unrolled, Visit{v, i})
				if v % 3 == 1 { n -= 1 } else if v % 3 == 2 && n < hi + 2 { n += 1 }
			}
			expect_visits(t, seen)

			// and evaluated again, calls included
			plain_calls, unrolled_calls := 0, 0
			for v, i in lo..=upper_bound(&plain_calls, hi) { append(&seen.plain, Visit{v, i}) }
			#unroll(N, tail=TAIL) for v, i in lo..=upper_bound(&unrolled_calls, hi) { append(&seen.unrolled, Visit{v, i}) }
			expect_visits(t, seen)
			testing.expect_value(t, unrolled_calls, plain_calls)
		}
	}

	// constant ranges
	for v, i in 3..<17 { append(&seen.plain, Visit{v, i}) }
	#unroll(N, tail=TAIL) for v, i in 3..<17 { append(&seen.unrolled, Visit{v, i}) }
	expect_visits(t, seen)

	for v, i in -4..=11 { append(&seen.plain, Visit{v, i}) }
	#unroll(N, tail=TAIL) for v, i in -4..=11 { append(&seen.unrolled, Visit{v, i}) }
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
param_bounds_unrolled :: proc(lo, hi: int, lo8, hi8: u8, visits: ^[dynamic]Visit, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	#unroll(N, tail=TAIL) for v, i in lo..<hi { append(visits, Visit{v, i}) }
	#unroll(N, tail=TAIL) for v, i in lo..=hi-1 { append(visits, Visit{v, i}) }
	#unroll(N, tail=TAIL) for v, i in lo8..=hi8 { append(visits, Visit{int(v), i}) }
	#unroll(N, tail=TAIL) for v, i in lo..<int(hi8)*2 { append(visits, Visit{v, i}) }
}

@(private="file")
unroll_param_bounds :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	for lo in -1..=1 {
		for count in 0..=3*N {
			for top in ([]u8{0, 1, 7, 254, 255}) {
				param_bounds_plain(lo, lo + count, top - min(top, u8(count)), top, &seen.plain)
				param_bounds_unrolled(lo, lo + count, top - min(top, u8(count)), top, &seen.unrolled, N, TAIL)
				expect_visits(t, seen)
			}
		}
	}
}

@(private="file")
unroll_range_ends :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	// ..= up to the largest value must not wrap
	for lo in u8(240)..=255 {
		hi := u8(255)
		for v, i in lo..=hi { append(&seen.plain, Visit{int(v), i}) }
		#unroll(N, tail=TAIL) for v, i in lo..=hi { append(&seen.unrolled, Visit{int(v), i}) }
		expect_visits(t, seen)

		for v, i in lo..=255 { append(&seen.plain, Visit{int(v), i}) }
		#unroll(N, tail=TAIL) for v, i in lo..=255 { append(&seen.unrolled, Visit{int(v), i}) }
		expect_visits(t, seen)
	}

	for v, i in u8(0)..=255 { append(&seen.plain, Visit{int(v), i}) }
	#unroll(N, tail=TAIL) for v, i in u8(0)..=255 { append(&seen.unrolled, Visit{int(v), i}) }
	expect_visits(t, seen)

	lo, hi := i8(-128), i8(127)
	for v, i in lo..=hi { append(&seen.plain, Visit{int(v), i}) }
	#unroll(N, tail=TAIL) for v, i in lo..=hi { append(&seen.unrolled, Visit{int(v), i}) }
	expect_visits(t, seen)

	for v, i in lo..<hi { append(&seen.plain, Visit{int(v), i}) }
	#unroll(N, tail=TAIL) for v, i in lo..<hi { append(&seen.unrolled, Visit{int(v), i}) }
	expect_visits(t, seen)

	Letter :: enum u8 {A, B, C, D, E, F, G}
	first, last := Letter.B, Letter.G
	for v, i in first..=last { append(&seen.plain, Visit{int(v), i}) }
	#unroll(N, tail=TAIL) for v, i in first..=last { append(&seen.unrolled, Visit{int(v), i}) }
	expect_visits(t, seen)

	for v, i in Letter.B..=Letter.G { append(&seen.plain, Visit{int(v), i}) }
	#unroll(N, tail=TAIL) for v, i in Letter.B..=Letter.G { append(&seen.unrolled, Visit{int(v), i}) }
	expect_visits(t, seen)

	top := max(u128)
	for v, i in top-9..=top { append(&seen.plain, Visit{int(top - v), i}) }
	#unroll(N, tail=TAIL) for v, i in top-9..=top { append(&seen.unrolled, Visit{int(top - v), i}) }
	expect_visits(t, seen)

	for v, i in max(u128)-9..=max(u128) { append(&seen.plain, Visit{int(top - v), i}) }
	#unroll(N, tail=TAIL) for v, i in max(u128)-9..=max(u128) { append(&seen.unrolled, Visit{int(top - v), i}) }
	expect_visits(t, seen)
}

@(private="file")
unroll_find :: proc(s: []int, key: int, $N: int, $TAIL: intrinsics.Unroll_Tail) -> int {
	#unroll(N, tail=TAIL) for x, i in s {
		if x == key {
			return i
		}
	}
	return -1
}

@(private="file")
unroll_first :: proc(s: []int, $N: int, $TAIL: intrinsics.Unroll_Tail) -> int {
	#unroll(N, tail=TAIL) for x in s {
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
unroll_bodies :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	s := []int{5, 6, 7, 8, 9, 10, 11}
	for x, i in s {
		testing.expect_value(t, unroll_find(s, x, N, TAIL), i)
	}
	testing.expect_value(t, unroll_find(s, 100, N, TAIL), -1)
	testing.expect_value(t, unroll_first(s, N, TAIL), 5)
	testing.expect_value(t, unroll_first(s[:0], N, TAIL), -1)

	for x, i in s {
		defer append(&seen.plain, Visit{x, i})
		append(&seen.plain, Visit{-x, i})
	}
	#unroll(N, tail=TAIL) for x, i in s {
		defer append(&seen.unrolled, Visit{x, i})
		append(&seen.unrolled, Visit{-x, i})
	}
	expect_visits(t, seen)

	for x in s[:3] {
		for y in 0..<5 { append(&seen.plain, Visit{x, y}) }
	}
	#unroll(N, tail=TAIL) for x in s[:3] {
		#unroll(3) for y in 0..<5 { append(&seen.unrolled, Visit{x, y}) }
	}
	expect_visits(t, seen)

	xyzw := [4]int{1, 2, 3, 4}
	for x, i in xyzw.zyx { append(&seen.plain, Visit{x, i}) }
	#unroll(N, tail=TAIL) for x, i in xyzw.zyx { append(&seen.unrolled, Visit{x, i}) }
	expect_visits(t, seen)
}

// an #soa element with an array type has no address of its own; its components are read as the loop reaches them
@(private="file")
unroll_soa_elem :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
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
	#unroll(N, tail=TAIL) for x, i in b[1] {
		append(&seen.unrolled, Visit{x, i})
		if i+1 < 4 { b[1][i+1] += 100 }
	}
	expect_visits(t, seen)
}

@(private="file")
log_elems :: proc(visits: ^[dynamic]Visit, s: []int) {
	for x, i in s { append(visits, Visit{x, i}) }
}

@(private="file")
log_pairs :: proc(visits: ^[dynamic]Visit, s: #soa[]Pair) {
	for p, i in s { append(visits, Visit{p.a, i}, Visit{p.b, i}) }
}

// &x refers to the element itself: a write through it lands in what the loop iterates over
@(private="file")
unroll_by_ref :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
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
		#unroll(N, tail=TAIL) for &x, i in b { x = 3*x + i }
		log_elems(&seen.plain, a)
		log_elems(&seen.unrolled, b)
		expect_visits(t, seen)

		c, d: [dynamic]int
		defer delete(c)
		defer delete(d)
		append(&c, ..a)
		append(&d, ..a)
		for &x, i in c { x = 3*x + i }
		#unroll(N, tail=TAIL) for &x, i in d { x = 3*x + i }
		log_elems(&seen.plain, c[:])
		log_elems(&seen.unrolled, d[:])
		expect_visits(t, seen)

		e, f: [dynamic; 32]int
		append(&e, ..a)
		append(&f, ..a)
		for &x, i in e { x = 3*x + i }
		#unroll(N, tail=TAIL) for &x, i in f { x = 3*x + i }
		log_elems(&seen.plain, e[:])
		log_elems(&seen.unrolled, f[:])
		expect_visits(t, seen)

		// an #soa element refers to its place in each column
		sa, _ := make(#soa[dynamic]Pair, count)
		sb, _ := make(#soa[dynamic]Pair, count)
		defer delete(sa)
		defer delete(sb)
		for i in 0..<count {
			sa[i] = Pair{a[i], -a[i]}
			sb[i] = sa[i]
		}
		for &p, i in sa { p.a = 3*p.a + i; p.b -= p.a }
		#unroll(N, tail=TAIL) for &p, i in sb { p.a = 3*p.a + i; p.b -= p.a }
		log_pairs(&seen.plain, sa[:])
		log_pairs(&seen.unrolled, sb[:])
		expect_visits(t, seen)

		for &p, i in sa[:] { p = Pair{p.b, p.a + i} }
		#unroll(N, tail=TAIL) for &p, i in sb[:] { p = Pair{p.b, p.a + i} }
		log_pairs(&seen.plain, sa[:])
		log_pairs(&seen.unrolled, sb[:])
		expect_visits(t, seen)
	}

	g := [9]int{1, 2, 3, 4, 5, 6, 7, 8, 9}
	h := g
	for &x, i in g { x = 3*x + i }
	#unroll(N, tail=TAIL) for &x, i in h { x = 3*x + i }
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
	#unroll(N, tail=TAIL) for &x, i in soa_b[1] { x = 3*x + i }
	for x, i in soa_a[1] { append(&seen.plain, Visit{x, i}) }
	for x, i in soa_b[1] { append(&seen.unrolled, Visit{x, i}) }
	expect_visits(t, seen)

	s := []int{5, 6, 7, 8, 9, 10, 11}
	ptr := unroll_find_ptr(s, 9, N, TAIL)
	testing.expect(t, ptr == &s[4])

	ps, _ := make(#soa[]Pair, 7)
	defer delete(ps)
	for i in 0..<7 { ps[i] = Pair{i + 5, i} }
	soa_ptr := unroll_find_soa_ptr(&ps, 9, N, TAIL)
	testing.expect(t, soa_ptr == &ps[4])
}

// &p of an #soa element is an #soa pointer to it. It holds the address of `s^`, the caller's #soa slice.
@(private="file")
unroll_find_soa_ptr :: proc(s: ^#soa[]Pair, key: int, $N: int, $TAIL: intrinsics.Unroll_Tail) -> #soa^#soa[]Pair {
	#unroll(N, tail=TAIL) for &p in s^ {
		if p.a == key {
			return &p
		}
	}
	return nil
}

// what &x refers to is the slice's element, not a copy on the stack, so it may be returned
@(private="file")
unroll_find_ptr :: proc(s: []int, key: int, $N: int, $TAIL: intrinsics.Unroll_Tail) -> ^int {
	#unroll(N, tail=TAIL) for &x in s {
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
range_branches :: proc(t: ^testing.T, seen: ^Visits, lo, hi: int, b: Branches, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	for v, i in lo..<hi {
		defer append(&seen.plain, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.plain, Visit{v, i})
	}
	#unroll(N, tail=TAIL) for v, i in lo..<hi {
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
	#unroll(N, tail=TAIL) for v, i in lo..=hi {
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
	#unroll(N, tail=TAIL) for v, i in lo..=n {
		defer append(&seen.unrolled, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.unrolled, Visit{v, i})
	}
	expect_visits(t, seen)
}

// `break` and `continue` from each copy, in a group and in the tail, with a defer which runs on both
@(private="file")
unroll_branches :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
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
			#unroll(N, tail=TAIL) for x, i in s {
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
			#unroll(N, tail=TAIL) for x, i in d {
				defer append(&seen.unrolled, Visit{-x, i})
				_ = leave_if(i == b.stop) or_break
				_ = leave_if(skips(b, i)) or_continue
				append(&seen.unrolled, Visit{x, i})
			}
			expect_visits(t, seen)

			range_branches(t, seen, -1, count-1, b, N, TAIL)
		}
	}

	// a body which always leaves makes the rest of its copy unreachable
	s := []int{1, 2, 3, 4, 5}
	for x, i in s { append(&seen.plain, Visit{x, i}); break }
	#unroll(N, tail=TAIL) for x, i in s { append(&seen.unrolled, Visit{x, i}); break }
	expect_visits(t, seen)

	for x, i in s { append(&seen.plain, Visit{x, i}); continue }
	#unroll(N, tail=TAIL) for x, i in s { append(&seen.unrolled, Visit{x, i}); continue }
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
		#unroll(N, tail=TAIL) for v, i in u8(250)..=255 {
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
unroll_labelled_branches :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail) {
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

		unrolled_in_unrolled: #unroll(N, tail=TAIL) for x, i in s {
			#unroll(2) for y in 0..<3 {
				defer append(&seen.unrolled, Visit{-x, y})
				if y == 1 && i == b.stop { break unrolled_in_unrolled }
				if y == 1 && skips(b, i) { continue unrolled_in_unrolled }
				append(&seen.unrolled, Visit{x, y})
			}
		}
		append(&seen.plain, ..want[:])
		expect_visits(t, seen)

		plain_in_unrolled: #unroll(N, tail=TAIL) for x, i in s {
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
			#unroll(N, tail=TAIL) for y in 0..<3 {
				defer append(&seen.unrolled, Visit{-x, y})
				if y == 1 && i == b.stop { break unrolled_in_plain }
				if y == 1 && skips(b, i) { continue unrolled_in_plain }
				append(&seen.unrolled, Visit{x, y})
			}
		}
		append(&seen.plain, ..want[:])
		expect_visits(t, seen)

		full_in_unrolled: #unroll(N, tail=TAIL) for x, i in s {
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

// The lane is the index modulo N, in the groups and in the tail
@(private="file")
unroll_lanes :: proc(t: ^testing.T, seen: ^Visits, count: int, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	s := make([]int, count)
	defer delete(s)
	d: [dynamic]int
	defer delete(d)
	append(&d, ..s)
	f: [dynamic; 32]int
	append(&f, ..s)

	for _, i in s { append(&seen.plain, Visit{i % N, i}) }
	#unroll(N, tail=TAIL) for _, i, lane in s { append(&seen.unrolled, Visit{lane, i}) }
	expect_visits(t, seen)

	for _, i in d { append(&seen.plain, Visit{i % N, i}) }
	#unroll(N, tail=TAIL) for _, i, lane in d { append(&seen.unrolled, Visit{lane, i}) }
	expect_visits(t, seen)

	for _, i in f { append(&seen.plain, Visit{i % N, i}) }
	#unroll(N, tail=TAIL) for _, i, lane in f { append(&seen.unrolled, Visit{lane, i}) }
	expect_visits(t, seen)

	ps, _ := make(#soa[]Pair, count)
	defer delete(ps)
	for p, i in ps { append(&seen.plain, Visit{i % N + p.a, i}) }
	#unroll(N, tail=TAIL) for p, i, lane in ps { append(&seen.unrolled, Visit{lane + p.a, i}) }
	expect_visits(t, seen)

	for _, i in -1..<count-1 { append(&seen.plain, Visit{i % N, i}) }
	#unroll(N, tail=TAIL) for _, i, lane in -1..<count-1 { append(&seen.unrolled, Visit{lane, i}) }
	expect_visits(t, seen)

	n := count
	for _, i in 0..<n { append(&seen.plain, Visit{i % N, i}) }
	#unroll(N, tail=TAIL) for _, i, lane in 0..<n { append(&seen.unrolled, Visit{lane, i}) }
	expect_visits(t, seen)

	for _, i in s {
		if i % 3 == 1 { continue }
		append(&seen.plain, Visit{i % N, i})
	}
	#unroll(N, tail=TAIL) for _, i, lane in s {
		if i % 3 == 1 { continue }
		append(&seen.unrolled, Visit{lane, i})
	}
	expect_visits(t, seen)
}

@(private="file")
unroll_constant_lanes :: proc(t: ^testing.T, seen: ^Visits, $N: int, $TAIL: intrinsics.Unroll_Tail, $L: int) {
	a: [L]int
	for _, i in a { append(&seen.plain, Visit{i % N, i}) }
	#unroll(N, tail=TAIL) for _, i, lane in a { append(&seen.unrolled, Visit{lane, i}) }
	expect_visits(t, seen)

	c: #soa[L]Pair
	for _, i in c { append(&seen.plain, Visit{i % N, i}) }
	#unroll(N, tail=TAIL) for _, i, lane in c { append(&seen.unrolled, Visit{lane, i}) }
	expect_visits(t, seen)

	for _, i in 0..<L { append(&seen.plain, Visit{i % N, i}) }
	#unroll(N, tail=TAIL) for _, i, lane in 0..<L { append(&seen.unrolled, Visit{lane, i}) }
	expect_visits(t, seen)

	when TAIL != .None || 5 % N == 0 {
		Letter :: enum {A, B, C, D, E}
		for _, i in Letter { append(&seen.plain, Visit{i % N, i}) }
		#unroll(N, tail=TAIL) for _, i, lane in Letter { append(&seen.unrolled, Visit{lane, i}) }
		expect_visits(t, seen)

		e: [Letter]int
		for _, k in e { append(&seen.plain, Visit{int(k) % N, int(k)}) }
		#unroll(N, tail=TAIL) for _, k, lane in e { append(&seen.unrolled, Visit{lane, int(k)}) }
		expect_visits(t, seen)
	}
}

@(private="file")
unroll_all :: proc(t: ^testing.T, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	seen := Visits{N = N, tail = TAIL}
	defer delete(seen.plain)
	defer delete(seen.unrolled)

	unroll_arrays(t, &seen, N, TAIL)
	unroll_slices(t, &seen, N, TAIL)
	unroll_dynamic_arrays(t, &seen, N, TAIL)
	unroll_fixed_capacity_arrays(t, &seen, N, TAIL)
	unroll_soa_arrays(t, &seen, N, TAIL)
	unroll_enums(t, &seen, N, TAIL)
	unroll_ranges(t, &seen, N, TAIL)
	unroll_param_bounds(t, &seen, N, TAIL)
	unroll_range_ends(t, &seen, N, TAIL)
	unroll_bodies(t, &seen, N, TAIL)
	unroll_soa_elem(t, &seen, N, TAIL)
	unroll_by_ref(t, &seen, N, TAIL)
	unroll_branches(t, &seen, N, TAIL)
	unroll_labelled_branches(t, &seen, N, TAIL)
	for count in 0..=3*N {
		unroll_lanes(t, &seen, count, N, TAIL)
	}
	unroll_constant_lanes(t, &seen, N, TAIL, 3*N + 1)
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

	c: #soa[5]Pair
	for i in 0..<5 { c[i] = Pair{i + 1, 10*i} }
	d := c
	for &p, i in c { p.a = 3*p.a + i; p.b -= p.a }
	#unroll for &p, i in d { p.a = 3*p.a + i; p.b -= p.a }
	for i in 0..<5 { testing.expect_value(t, d[i], c[i]) }

	plain, unrolled = 0, 0
	for p, i in c {
		plain = 7*plain + p.a*i - p.b
		if i+1 < 5 { c[i+1].b += 100 }
	}
	#unroll for p, i in d {
		unrolled = 7*unrolled + p.a*i - p.b
		if i+1 < 5 { d[i+1].b += 100 }
	}
	testing.expect_value(t, unrolled, plain)

	soa_ptrs: [5]#soa^#soa[5]Pair
	#unroll for &p, i in d { soa_ptrs[i] = &p }
	for q, i in soa_ptrs { testing.expect(t, q == &d[i]) }
}

@(private="file")
unroll_full_sum :: proc(a: [$N]int) -> (sum: int) {
	#unroll for x, i in a { sum += x*(i+1) }
	return
}

@test
unroll_full_zero_length :: proc(t: ^testing.T) {
	testing.expect_value(t, unroll_full_sum([0]int{}), 0)
	testing.expect_value(t, unroll_full_sum([3]int{1, 2, 3}), 14)

	Empty :: enum {}
	e: [Empty]int
	p: #soa[0]Pair
	copies := 0
	#unroll for &x in e { x += 1; copies += 1 }
	#unroll for q in p { copies += 1 + q.a }
	#unroll for c in "" { copies += 1 + int(c) }
	#unroll for c in string16("") { copies += 1 + int(c) }
	testing.expect_value(t, copies, 0)
}

@test
unroll_full_strings :: proc(t: ^testing.T) {
	seen: Visits
	defer delete(seen.plain)
	defer delete(seen.unrolled)

	for c, i in "a😀é" { append(&seen.plain, Visit{int(c), i}) }
	#unroll for c, i in "a😀é" { append(&seen.unrolled, Visit{int(c), i}) }
	expect_visits(t, &seen)

	S :: string16("a😀é")
	for c, i in S { append(&seen.plain, Visit{int(c), i}) }
	#unroll for c, i in S { append(&seen.unrolled, Visit{int(c), i}) }
	expect_visits(t, &seen)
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
	unroll_all(t, 1, .Loop)
	unroll_all(t, 2, .Loop)
	unroll_all(t, 3, .Loop)
	unroll_all(t, 4, .Loop)
	unroll_all(t, 5, .Loop)
	unroll_all(t, 7, .Loop)
	unroll_all(t, 8, .Loop)
}

@test
unroll_n_unrolled_tail_matches_plain_loop :: proc(t: ^testing.T) {
	unroll_all(t, 1, .Unrolled)
	unroll_all(t, 2, .Unrolled)
	unroll_all(t, 3, .Unrolled)
	unroll_all(t, 4, .Unrolled)
	unroll_all(t, 5, .Unrolled)
	unroll_all(t, 7, .Unrolled)
	unroll_all(t, 8, .Unrolled)
}

@(private="file")
range_without_tail :: proc(t: ^testing.T, seen: ^Visits, lo, hi: int, b: Branches, $N: int) {
	for v, i in lo..<hi {
		defer append(&seen.plain, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.plain, Visit{v, i})
	}
	#unroll(N, tail=.None) for v, i in lo..<hi {
		defer append(&seen.unrolled, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.unrolled, Visit{v, i})
	}
	expect_visits(t, seen)

	n := hi
	for v, i in lo..=n-1 {
		defer append(&seen.plain, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.plain, Visit{v, i})
	}
	#unroll(N, tail=.None) for v, i in lo..=n-1 {
		defer append(&seen.unrolled, Visit{-v, i})
		if i == b.stop { break }
		if skips(b, i) { continue }
		append(&seen.unrolled, Visit{v, i})
	}
	expect_visits(t, seen)
}

@(private="file")
unroll_without_tail :: proc(t: ^testing.T, $N: int) {
	seen := Visits{N = N, tail = .None}
	defer delete(seen.plain)
	defer delete(seen.unrolled)

	for groups in 0..=3 {
		count := groups*N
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
			#unroll(N, tail=.None) for x, i in s {
				defer append(&seen.unrolled, Visit{-x, i})
				if i == b.stop { break }
				if skips(b, i) { continue }
				append(&seen.unrolled, Visit{x, i})
			}
			expect_visits(t, &seen)

			for x, i in d {
				defer append(&seen.plain, Visit{-x, i})
				if i == b.stop { break }
				if skips(b, i) { continue }
				append(&seen.plain, Visit{x, i})
			}
			#unroll(N, tail=.None) for x, i in d {
				defer append(&seen.unrolled, Visit{-x, i})
				if i == b.stop { break }
				if skips(b, i) { continue }
				append(&seen.unrolled, Visit{x, i})
			}
			expect_visits(t, &seen)

			range_without_tail(t, &seen, -2, count-2, b, N)
		}
		unroll_lanes(t, &seen, count, N, .None)
	}
	unroll_constant_lanes(t, &seen, N, .None, 3*N)

	a: [3*N]int
	for &x, i in a { x = 10*i + 1 }
	for x, i in a { append(&seen.plain, Visit{x, i}) }
	#unroll(N, tail=.None) for x, i in a { append(&seen.unrolled, Visit{x, i}) }
	expect_visits(t, &seen)

	when 256 % N == 0 {
		for v, i in u8(0)..=255 { append(&seen.plain, Visit{int(v), i}) }
		#unroll(N, tail=.None) for v, i in u8(0)..=255 { append(&seen.unrolled, Visit{int(v), i}) }
		expect_visits(t, &seen)
	}
}

@test
unroll_n_without_tail_matches_plain_loop :: proc(t: ^testing.T) {
	unroll_without_tail(t, 1)
	unroll_without_tail(t, 2)
	unroll_without_tail(t, 3)
	unroll_without_tail(t, 4)
	unroll_without_tail(t, 5)
	unroll_without_tail(t, 7)
	unroll_without_tail(t, 8)
}

// leftovers are skipped where bounds checks are off
@test
unroll_without_tail_or_bounds_checks :: proc(t: ^testing.T) {
	s := []int{1, 2, 3, 4, 5, 6, 7}
	d: [dynamic]int
	defer delete(d)
	append(&d, ..s)

	sum := 0
	#no_bounds_check #unroll(4, tail=.None) for x in s { sum += x }
	testing.expect_value(t, sum, 10)

	sum = 0
	#no_bounds_check #unroll(4, tail=.None) for x in d { sum += x }
	testing.expect_value(t, sum, 10)
}

@(private="file")
sum_without_tail :: proc(lo, hi: int) -> (sum: int) {
	#unroll(4, tail=.None) for v in lo..=hi { sum += v }
	return
}

_ :: libc
_ :: posix

when !testing.INLINE {
	@test
	unroll_without_tail_left_over :: proc(t: ^testing.T) {
		testing.expect_assert(t, "#unroll(4, tail=.None): 3 left over after the last group")
		s := []int{1, 2, 3, 4, 5, 6, 7}
		sum := 0
		#unroll(4, tail=.None) for x in s { sum += x }
	}

	@test
	unroll_without_tail_left_over_reread :: proc(t: ^testing.T) {
		testing.expect_assert(t, "#unroll(4, tail=.None): 3 left over after the last group")
		d: [dynamic; 8]int
		append(&d, 1, 2, 3, 4, 5, 6, 7)
		sum := 0
		#unroll(4, tail=.None) for x in d { sum += x }
	}

	@test
	unroll_without_tail_left_over_inclusive :: proc(t: ^testing.T) {
		testing.expect_assert(t, "#unroll(4, tail=.None): 2 left over after the last group")
		_ = sum_without_tail(1, 6)
	}

	// The bound is read again before each copy; the check proven for the first read must not cover the later ones.
	// `backing` keeps the unchecked read in memory, so a missing check ends the loop instead of trapping.
	@test
	unroll_reread_bound_keeps_bounds_check :: proc(t: ^testing.T) {
		// A trap is `brk` on arm64, which raises SIGTRAP, and an illegal instruction elsewhere, which raises SIGILL.
		when ODIN_ARCH == .arm64 {
			testing.expect_signal(t, posix.SIGTRAP)
		} else {
			testing.expect_signal(t, libc.SIGILL)
		}
		backing := [8]int{0 = 3}
		a := backing[:2]
		j := 0
		if len(a) <= j { return }
		#unroll(2) for _ in 0..<a[j] { j = 7 }
	}
}

@(private="file")
unroll_c_style :: proc(t: ^testing.T, $N: int, $TAIL: intrinsics.Unroll_Tail) {
	seen := Visits{N = N, tail = TAIL}
	defer delete(seen.plain)
	defer delete(seen.unrolled)

	for count in 0..=5 {
		cases := branch_cases(count)
		defer delete(cases)
		for b in cases {
			for i := 0; i < count; i += 1 {
				defer append(&seen.plain, Visit{-i, i})
				if i == b.stop { break }
				if skips(b, i) { continue }
				append(&seen.plain, Visit{i, i})
			}
			#unroll(N, tail=TAIL) for i := 0; i < count; i += 1 {
				defer append(&seen.unrolled, Visit{-i, i})
				if i == b.stop { break }
				if skips(b, i) { continue }
				append(&seen.unrolled, Visit{i, i})
			}
			expect_visits(t, &seen)

			i := 0
			for i < count {
				defer i += 1
				if i == b.stop { break }
				if skips(b, i) { continue }
				append(&seen.plain, Visit{i, i})
			}
			i = 0
			#unroll(N, tail=TAIL) for i < count {
				defer i += 1
				_ = leave_if(i == b.stop) or_break
				_ = leave_if(skips(b, i)) or_continue
				append(&seen.unrolled, Visit{i, i})
			}
			expect_visits(t, &seen)

			i = 0
			for {
				defer i += 1
				if i == count || i == b.stop { break }
				if skips(b, i) { continue }
				append(&seen.plain, Visit{i, i})
			}
			i = 0
			#unroll(N, tail=TAIL) for {
				defer i += 1
				if i == count || i == b.stop { break }
				if skips(b, i) { continue }
				append(&seen.unrolled, Visit{i, i})
			}
			expect_visits(t, &seen)
		}
	}

	cases := branch_cases(4)
	defer delete(cases)
	for b in cases {
		plain: for i := 0; i < 4; i += 1 {
			for y in 0..<3 {
				defer append(&seen.plain, Visit{-i, y})
				if y == 1 && i == b.stop { break plain }
				if y == 1 && skips(b, i) { continue plain }
				append(&seen.plain, Visit{i, y})
			}
		}
		unrolled: #unroll(N, tail=TAIL) for i := 0; i < 4; i += 1 {
			#unroll(2) for y in 0..<3 {
				defer append(&seen.unrolled, Visit{-i, y})
				if y == 1 && i == b.stop { break unrolled }
				if y == 1 && skips(b, i) { continue unrolled }
				append(&seen.unrolled, Visit{i, y})
			}
		}
		expect_visits(t, &seen)
	}
}

@(private="file")
unroll_one_forever :: proc(n: int) -> int {
	i := 0
	#unroll(1) for {
		if i*i >= n { return i }
		i += 1
	}
}

@test
unroll_one_c_style_matches_plain_loop :: proc(t: ^testing.T) {
	unroll_c_style(t, 1, .Loop)
	unroll_c_style(t, 1, .Unrolled)
	unroll_c_style(t, 1, .None)
	testing.expect_value(t, unroll_one_forever(10), 4)
}
