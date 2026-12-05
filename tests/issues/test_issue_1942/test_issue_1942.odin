package test_issue_1942

import "core:testing"

@(test)
test_issue_1942 :: proc(t: ^testing.T) {
	total := 0
	{
		defer {
			add := proc(n: ^int) {
				INNER :: 5
				Local :: struct { v: int }
				n^ += Local{INNER}.v
			}
			add(&total)
		}
		defer proc(n: ^int) {
			K :: 6
			n^ += K
		}(&total)
	}
	testing.expect_value(t, total, 11)

	if x := 2; x > 1 {
		total += x
	}
	for i := 0; i < 1; i += 1 {
		total += i
	}
	switch s := 4; s {
	case 4:
		total += s
	}
	testing.expect_value(t, total, 17)
}
