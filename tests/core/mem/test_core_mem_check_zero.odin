package test_core_mem

import "core:mem"
import "core:testing"

/*
Check every short length at every offset, with non-zero bytes on both sides of
the range, so that a read outside of it changes the result.
*/
@(test)
test_check_zero_stays_in_bounds :: proc(t: ^testing.T) {
	buf: [64]byte

	for offset in 1..=16 {
		for length in 0..=32 {
			mem.set(&buf, 0xFF, len(buf))
			data := buf[offset:][:length]
			mem.zero_slice(data)
			testing.expectf(t, mem.check_zero(data), "offset %d, length %d: expected true", offset, length)

			for &b, i in data {
				b = 1
				testing.expectf(t, !mem.check_zero(data), "offset %d, length %d, non-zero byte at %d: expected false", offset, length, i)
				b = 0
			}
		}
	}
}
