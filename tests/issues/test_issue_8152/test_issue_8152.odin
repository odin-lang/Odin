// Tests issue #8152 https://github.com/odin-lang/Odin/issues/8152
// Iterating over a `bit_set` with an array backing type.
package test_issues

import "core:testing"

Key :: enum {
	A = 0,
	B = 63,
	C = 64,
	D = 200,
	E = 348,
}

Set :: bit_set[Key; [6]u64]

@(test)
test_issue_8152 :: proc(t: ^testing.T) {
	set := Set{.A, .B, .C, .E}

	expected := [?]Key{.A, .B, .C, .E}
	i := 0
	for key in set {
		testing.expect_value(t, key, expected[i])
		i += 1
	}
	testing.expect_value(t, i, len(expected))

	#reverse for key in set {
		i -= 1
		testing.expect_value(t, key, expected[i])
	}
	testing.expect_value(t, i, 0)

	empty: Set
	for key in empty {
		testing.expectf(t, false, "unexpected %v", key)
	}

	// `continue` and `break`
	count := 0
	for key in set {
		if key == .A {
			continue
		}
		if key == .E {
			break
		}
		count += 1
	}
	testing.expect_value(t, count, 2)
}

@(test)
test_issue_8152_lower_bound :: proc(t: ^testing.T) {
	Number :: bit_set[5..<130; [3]u64]

	set := Number{5, 69, 129}
	expected := [?]int{5, 69, 129}
	i := 0
	for n in set {
		testing.expect_value(t, n, expected[i])
		i += 1
	}
	testing.expect_value(t, i, len(expected))

	#reverse for n in set {
		i -= 1
		testing.expect_value(t, n, expected[i])
	}
	testing.expect_value(t, i, 0)
}

@(test)
test_issue_8152_byte_words :: proc(t: ^testing.T) {
	set := bit_set[Key; [44]u8]{.B, .C, .D, .E}

	expected := [?]Key{.B, .C, .D, .E}
	i := 0
	for key in set {
		testing.expect_value(t, key, expected[i])
		i += 1
	}
	testing.expect_value(t, i, len(expected))

	#reverse for key in set {
		i -= 1
		testing.expect_value(t, key, expected[i])
	}
	testing.expect_value(t, i, 0)
}
