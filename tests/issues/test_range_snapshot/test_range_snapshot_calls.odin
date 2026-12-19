// A range loop whose body calls procedures by name reads the header once when those procedures write nothing,
// and reads it for each element otherwise
package test_range_snapshot

import "core:strings"
import "core:testing"

@(private="file")
count_matches :: proc(names: [dynamic]string, key: string) -> (n: int) {
	for s in names {
		if strings.equal_fold(s, key) {
			n += 1
		}
	}
	return
}

@(private="file")
square_sum :: proc(d: [dynamic]int) -> (sum: int) {
	square :: #force_no_inline proc(x: int) -> int {
		return x*x
	}
	for x in d {
		sum += square(x)
	}
	return
}

@(private="file")
checked_sum :: proc(d: [dynamic]int) -> (sum: int) {
	for x in d {
		if x < 0 {
			panic("negative")
		}
		sum += x
	}
	return
}

@(private="file")
depth :: proc(d: [dynamic]int, level: int) -> (n: int) {
	for x in d {
		if level > 0 {
			n += depth(d, level-1)
		}
		n += x
	}
	return
}

@(test)
test_read_only_calls :: proc(t: ^testing.T) {
	names: [dynamic]string
	defer delete(names)
	append(&names, "Odin", "ODIN", "thor", "odin")
	testing.expect_value(t, count_matches(names, "odin"), 3)

	d: [dynamic]int
	defer delete(d)
	append(&d, 1, 2, 3, 4)
	testing.expect_value(t, square_sum(d), 30)
	testing.expect_value(t, checked_sum(d), 10)
	testing.expect_value(t, depth(d, 2), 210)
}

@(private="file")
g_items: [dynamic]int

@(private="file")
shorten :: #force_no_inline proc(d: ^[dynamic]int) {
	(^int)(uintptr(d) + size_of(rawptr))^ = 3 // its length
}

// The procedure called shortens the array: the loop sees the new length
@(test)
test_shortening_call :: proc(t: ^testing.T) {
	defer delete(g_items)
	append(&g_items, 0, 1, 2, 3, 4, 5, 6, 7)

	n := 0
	for _, i in g_items {
		n += 1
		if i == 1 {
			shorten(&g_items)
		}
	}
	testing.expect_value(t, n, 3)
}

@(private="file")
g_count: int

@(private="file")
bump :: #force_no_inline proc() {
	g_count += 1
}

@(test)
test_writing_call :: proc(t: ^testing.T) {
	d: [dynamic]int
	defer delete(d)
	append(&d, 1, 2, 3)
	g_count = 0

	n := 0
	for _ in d {
		bump()
		n += 1
	}
	testing.expect_value(t, n, 3)
	testing.expect_value(t, g_count, 3)
}
