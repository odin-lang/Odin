package test_internal

import "core:testing"

// `for in` over a `bit_set`, directly and through a pointer, for integer and array backings.

@(private="file")
Bsi_E :: enum u8 { A = 1, B = 9, C = 19 }

@(private="file")
bsi_collect :: proc(set: $S/bit_set[$E; $U], reverse: bool) -> (out: [8]E, n: int) {
	if reverse {
		#reverse for e in set {
			out[n] = e
			n += 1
		}
	} else {
		for e in set {
			out[n] = e
			n += 1
		}
	}
	return
}

@(test)
bit_set_iteration_single_word_array :: proc(t: ^testing.T) {
	empty: bit_set[0..<8; [1]u8]
	for i in empty {
		testing.expectf(t, false, "unexpected %v", i)
	}

	b := bit_set[0..<8; [1]u8]{0, 3, 7}
	got: [dynamic; 8]int
	for i in b {
		append(&got, i)
	}
	testing.expect_value(t, len(got), 3)
	testing.expect_value(t, got[0], 0)
	testing.expect_value(t, got[1], 3)
	testing.expect_value(t, got[2], 7)

	clear(&got)
	#reverse for i in b {
		append(&got, i)
	}
	testing.expect_value(t, len(got), 3)
	testing.expect_value(t, got[0], 7)
	testing.expect_value(t, got[1], 3)
	testing.expect_value(t, got[2], 0)
}

@(test)
bit_set_iteration_partial_last_word :: proc(t: ^testing.T) {
	// 65 elements over two u64 words, so only the lowest bit of the second word is in the set
	empty: bit_set[0..<65; [2]u64]
	for i in empty {
		testing.expectf(t, false, "unexpected %v", i)
	}

	b := bit_set[0..<65; [2]u64]{0, 1, 63, 64}
	got: [dynamic; 8]int
	for i in b {
		append(&got, i)
	}
	testing.expect_value(t, len(got), 4)
	testing.expect_value(t, got[0], 0)
	testing.expect_value(t, got[1], 1)
	testing.expect_value(t, got[2], 63)
	testing.expect_value(t, got[3], 64)

	// bits past the last element are not members, and are skipped
	full := transmute(bit_set[0..<65; [2]u64])[2]u64{max(u64), max(u64)}
	n := 0
	for i in full {
		testing.expect_value(t, i, n)
		n += 1
	}
	testing.expect_value(t, n, 65)
}

@(test)
bit_set_iteration_through_pointer :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, p: ^$S/bit_set[$E; $U], loc := #caller_location) {
		forward: [dynamic; 8]E
		for e in p {
			append(&forward, e)
		}
		backward: [dynamic; 8]E
		#reverse for e in p {
			append(&backward, e)
		}

		want, n := bsi_collect(p^, false)
		testing.expect_value(t, len(forward), n, loc=loc)
		testing.expect_value(t, len(backward), n, loc=loc)
		for i in 0..<min(n, len(forward), len(backward)) {
			testing.expect_value(t, forward[i], want[i], loc=loc)
			testing.expect_value(t, backward[n-1-i], want[i], loc=loc)
		}
	}

	int_backed := bit_set[Bsi_E; u32]{.A, .B, .C}
	u8_words   := bit_set[Bsi_E; [3]u8]{.A, .B, .C}
	u16_words  := bit_set[Bsi_E; [2]u16]{.A, .C}
	runes      := bit_set['A'..='Z'; [4]u8]{'A', 'Q', 'Z'}
	check(t, &int_backed)
	check(t, &u8_words)
	check(t, &u16_words)
	check(t, &runes)

	want, n := bsi_collect(u8_words, false)
	testing.expect_value(t, n, 3)
	testing.expect_value(t, want[0], Bsi_E.A)
	testing.expect_value(t, want[1], Bsi_E.B)
	testing.expect_value(t, want[2], Bsi_E.C)
}
