package test_issue_2221

import "core:testing"

D32 :: #load("eight.txt", []u32)

@(test)
test_issue_2221 :: proc(t: ^testing.T) {
	d32 := D32
	testing.expect_value(t, len(d32), 2)
	testing.expect_value(t, d32[0], 0x34333231)
	testing.expect_value(t, d32[1], 0x38373635)

	hinted: []u32 = #load("eight.txt")
	testing.expect_value(t, len(hinted), 2)

	bytes := #load("eight.txt")
	testing.expect_value(t, len(bytes), 8)
	words := transmute([]u32)bytes
	testing.expect_value(t, len(words), 8)
}
