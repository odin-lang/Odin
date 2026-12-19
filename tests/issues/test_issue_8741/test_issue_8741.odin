package test_issue_8741

import "core:slice"

main :: proc() {
	{
		a, b, c: int = -3, 0, 7
		assert(min(b, a, c) == -3)
		assert(max(a, c, b) == 7)
		assert(max(-5, b, 2) == 2)
		assert(clamp(c, a, b) == 0)
		assert(clamp(a, b, c) == 0)
		assert(clamp(b, a, c) == 0)
	}
	{
		a, b, c: u8 = 0, 128, 255
		assert(min(b, a, c) == 0)
		assert(max(a, c, b) == 255)
		assert(clamp(c, a, b) == 128)
	}
	{
		a, b, c: i64 = min(i64), 0, max(i64)
		assert(min(b, a, c) == min(i64))
		assert(max(a, c, b) == max(i64))
		assert(clamp(c, a, b) == 0)
	}
	{
		a, b, c: f32 = -1.5, 0.25, 3
		assert(min(b, a, c) == -1.5)
		assert(max(a, c, b) == 3)
		assert(max(-2, b, 1) == 1)
		assert(clamp(c, a, b) == 0.25)
		assert(clamp(a, b, c) == 0.25)
	}
	{
		a, b, c: f64 = -1e300, 1e-300, 1e300
		assert(min(b, a, c) == -1e300)
		assert(max(a, c, b) == 1e300)
		assert(clamp(c, a, b) == 1e-300)
	}
	{
		a, b, c: f16 = -2, 0.5, 4
		assert(min(b, a, c) == -2)
		assert(max(a, c, b) == 4)
		assert(clamp(c, a, b) == 0.5)
	}
	{
		a, b, c: string = "a", "b", "c"
		assert(min(b, a, c) == "a")
		assert(max(a, c, b) == "c")
		assert(max("a", c, "b") == "c")
		assert(clamp(c, a, b) == "b")
		assert(clamp(a, b, c) == "b")
	}
	{
		a, b, c: string16 = "a", "b", "c"
		assert(min(b, a, c) == "a")
		assert(max(a, c, b) == "c")
		assert(clamp(c, a, b) == "b")
	}
	{
		a, b, c: cstring = "a", "b", "c"
		assert(min(b, a, c) == "a")
		assert(max(a, c, b) == "c")
		assert(clamp(c, a, b) == "b")
	}
	{
		a, b, c: cstring16 = "a", "b", "c"
		assert(min(b, a, c) == "a")
		assert(max(a, c, b) == "c")
		assert(clamp(c, a, b) == "b")
	}
	{
		l := []string{"b", "c", "a"}
		assert(slice.min(l) == "a")
		assert(slice.max(l) == "c")
		lo, hi, ok := slice.min_max(l)
		assert(ok && lo == "a" && hi == "c")
		_, empty_ok := slice.max([]string{})
		assert(!empty_ok)
	}
}
