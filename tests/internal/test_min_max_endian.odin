package test_internal

import "core:testing"

@test
test_min_max_clamp_of_endian_floats_9042 :: proc(t: ^testing.T) {
	// See: https://github.com/odin-lang/Odin/issues/9042
	check :: proc(t: ^testing.T, $T: typeid, loc := #caller_location) {
		a, b, c: T = 1, 2, 1.5
		testing.expect_value(t, min(a, b), a, loc)
		testing.expect_value(t, max(a, b), b, loc)
		testing.expect_value(t, min(b, c, a), a, loc)
		testing.expect_value(t, max(a, c, b), b, loc)
		testing.expect_value(t, clamp(c, a, b), c, loc)
		testing.expect_value(t, clamp(a, c, b), c, loc)
		testing.expect_value(t, clamp(b, a, c), c, loc)
	}
	check(t, f16le)
	check(t, f16be)
	check(t, f32le)
	check(t, f32be)
	check(t, f64le)
	check(t, f64be)
}
