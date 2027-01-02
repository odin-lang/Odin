package test_internal

import "core:testing"

// p[low:] on a multi-pointer used to sign-extend an unsigned low, so p[u8(128):] was the same as p[-128:].
@(test)
test_multi_pointer_slice_low_signedness :: proc(t: ^testing.T) {
	data: [^]u8 = nil
	idx_u16: u16 = 128
	idx_u8:  u8  = 128

	testing.expect_value(t, uintptr(data[idx_u16:]), 128)
	testing.expect_value(t, uintptr(data[idx_u8:]),  128)
}
