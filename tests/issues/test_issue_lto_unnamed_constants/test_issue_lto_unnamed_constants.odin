// At -o:none, a large constant stored to memory is copied out of a private global.
// Those globals had no names, and ThinLTO tells globals apart by name: lld-link crashed linking them.
// Each case below with an empty `extra` is such a constant.
package test_issues

import "core:testing"

@(private="file")
Lto_Case :: struct {
	name:  string,
	table: [32]int,
	extra: []string,
	value: int,
}

@(test)
test_lto_unnamed_constants :: proc(t: ^testing.T) {
	cases := []Lto_Case{
		{"a", {0 = 1},  {},    1},
		{"b", {1 = 2},  {},    2},
		{"c", {2 = 3},  {"x"}, 3},
		{"d", {3 = 4},  {},    4},
		{"e", {4 = 5},  {},    5},
		{"f", {5 = 6},  {"y"}, 6},
		{"g", {6 = 7},  {},    7},
		{"h", {7 = 8},  {},    8},
	}
	sum := 0
	for c in cases {
		for x in c.table {
			sum += x
		}
		sum += c.value + len(c.extra)
	}
	testing.expect_value(t, sum, 2*(1+2+3+4+5+6+7+8) + 2)
}
