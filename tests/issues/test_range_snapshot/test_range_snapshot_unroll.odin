// With optimizations, an `#unroll(N)` loop over a `[dynamic]T` or `[dynamic; N]T`, or over a range whose upper bound reads variables,
// reads them once when its body cannot change them, and still reads them for each element when what the body writes may hold them
package test_range_snapshot

import "core:testing"

@(private="file")
Items :: struct {
	items: [dynamic]int,
}

@(private="file")
Link :: struct {
	items: [dynamic]Link,
	v:     int,
}

@(private="file")
Limit :: struct {
	n: int,
}

@(private="file")
g_n: int

@(private="file")
sum_below :: proc(n: int) -> (sum: int) {
	k := 3
	#unroll(4) for i in 0..<n+k {
		sum += i
	}
	return
}

// Loops which read the array once give the same results as before
@(test)
test_unroll_dynamic :: proc(t: ^testing.T) {
	h: Items
	defer delete(h.items)
	append(&h.items, 1, 2, 3, 4, 5, 6, 7)

	sum := 0
	#unroll(4) for &x, i in h.items {
		x += i
		sum += x
	}
	testing.expect_value(t, sum, 49)
	testing.expect_value(t, h.items[6], 13)

	sum = 0
	#unroll(4, tail=.Unrolled) for x, i in h.items {
		if i == 1 {
			continue
		}
		if i == 5 {
			break
		}
		sum += x
	}
	testing.expect_value(t, sum, 22)

	lanes: [4]int
	#unroll(4) for x, _, lane in h.items {
		lanes[lane] += x
	}
	testing.expect_value(t, lanes, [4]int{10, 14, 18, 7})

	fixed: [dynamic; 8]f32
	append(&fixed, 1, 2, 3, 4, 5)
	#unroll(2) for &x in fixed {
		x *= 2
	}
	testing.expect_value(t, fixed[4], 10)
}

// The header is inside the elements: zeroing the first element ends the loop
@(test)
test_unroll_header_in_elements :: proc(t: ^testing.T) {
	root: Link
	defer delete(root.items)
	append(&root.items, Link{v = 1}, Link{v = 2}, Link{v = 3})
	h := &root.items[0]
	h.items = root.items

	n := 0
	#unroll(2) for &x in h.items {
		x = {}
		n += 1
	}
	testing.expect_value(t, n, 1)
}

// Overwriting the array being ranged over ends the loop
@(test)
test_unroll_overwritten_array :: proc(t: ^testing.T) {
	local: [dynamic]int
	append(&local, 1, 2, 3, 4, 5)
	saved := local
	defer delete(saved)
	n := 0
	#unroll(4) for &x in local {
		x += 1
		n += 1
		if n == 2 {
			local = {}
		}
	}
	testing.expect_value(t, n, 2)
	testing.expect_value(t, saved[1], 3)
}

// Bounds which read a local, a field, a global, a length, or through a pointer give the same results as before
@(test)
test_unroll_range_bounds :: proc(t: ^testing.T) {
	k := 7
	sum := 0
	#unroll(4) for i in 0..<k {
		sum += i
	}
	testing.expect_value(t, sum, 21)

	l := Limit{n = 5}
	sum = 0
	#unroll(2) for i in 1..=l.n {
		sum += i
	}
	testing.expect_value(t, sum, 15)

	g_n = 6
	sum = 0
	#unroll(4, tail=.Unrolled) for i in 0..<g_n {
		sum += i
	}
	testing.expect_value(t, sum, 15)

	s := []int{1, 2, 3, 4, 5}
	#unroll(4) for i in 0..<len(s) {
		s[i] *= 2
	}
	testing.expect_value(t, s[4], 10)

	pl := &l
	sum = 0
	#unroll(3) for i in 0..<min(pl.n, k) {
		sum += i
	}
	testing.expect_value(t, sum, 10)

	testing.expect_value(t, sum_below(4), 21)
}

// Changing the bound in the body, directly or through a pointer, ends the loop where the new bound does
@(test)
test_unroll_bound_written :: proc(t: ^testing.T) {
	k := 10
	count := 0
	#unroll(4) for i in 0..<k {
		count += 1
		if i == 2 {
			k = 5
		}
	}
	testing.expect_value(t, count, 5)

	n := 10
	pn := &n
	lanes: [4]int
	#unroll(4) for i, _, lane in 0..<n {
		lanes[lane] += 1
		if i == 2 {
			pn^ = 5
		}
	}
	testing.expect_value(t, lanes, [4]int{2, 1, 1, 1})

	l := Limit{n = 10}
	pl := &l
	count = 0
	#unroll(4, tail=.Unrolled) for i in 0..<l.n {
		count += 1
		if i == 2 {
			pl.n = 6
		}
	}
	testing.expect_value(t, count, 6)
}
