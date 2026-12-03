#+build uefi
package test_core_sys_uefi

import uefi "core:sys/uefi"
import "core:testing"

@(test)
status_strings :: proc(t: ^testing.T) {
	testing.expect_value(t, uefi.status_string(uefi.EFI_SUCCESS), "EFI_SUCCESS")
	testing.expect_value(t, uefi.status_string(uefi.EFI_NOT_FOUND), "EFI_NOT_FOUND")
	testing.expect_value(t, uefi.status_string(uefi.EFI_WARN_RESET_REQUIRED), "EFI_WARN_RESET_REQUIRED")
	testing.expect_value(t, uefi.status_string(uefi.EFI_ERROR_BIT | 1000), "EFI_ERROR")
	testing.expect_value(t, uefi.status_string(1000), "EFI_WARN")
	testing.expect(t, uefi.is_error(uefi.EFI_BUFFER_TOO_SMALL))
	testing.expect(t, !uefi.is_error(uefi.EFI_WARN_BUFFER_TOO_SMALL))
	testing.expect_value(t, u64(uefi.EFI_NOT_FOUND), 0x800000000000000e)
}

@(test)
utf8_to_ucs2 :: proc(t: ^testing.T) {
	buf: [8]u16
	for &c in buf {
		c = 0xaaaa
	}
	n, ok := uefi.utf8_to_ucs2(buf[:], "aü€😀")
	testing.expect_value(t, n, 4)
	testing.expect(t, ok)
	testing.expect_value(t, buf[0], 'a')
	testing.expect_value(t, buf[1], 0xfc)
	testing.expect_value(t, buf[2], 0x20ac)
	testing.expect_value(t, buf[3], 0xfffd)
	testing.expect_value(t, buf[4], 0)

	n, ok = uefi.utf8_to_ucs2(buf[:3], "abcd")
	testing.expect_value(t, n, 2)
	testing.expect(t, !ok)
	testing.expect_value(t, buf[2], 0)

	n, ok = uefi.utf8_to_ucs2(buf[:1], "")
	testing.expect_value(t, n, 0)
	testing.expect(t, ok)
	testing.expect_value(t, buf[0], 0)

	n, ok = uefi.utf8_to_ucs2(buf[:0], "a")
	testing.expect_value(t, n, 0)
	testing.expect(t, !ok)
}

@(test)
ucs2_to_utf8 :: proc(t: ^testing.T) {
	src := [?]u16{'a', 0xfc, 0x20ac, 0xd800, 0, 'x'}
	buf: [16]u8
	s, ok := uefi.ucs2_to_utf8(buf[:], src[:])
	testing.expect(t, ok)
	testing.expect_value(t, s, "aü€�")

	s, ok = uefi.ucs2_to_utf8(buf[:3], src[:])
	testing.expect(t, !ok)
	testing.expect_value(t, s, "aü")

	s, ok = uefi.ucs2_to_utf8(buf[:], nil)
	testing.expect(t, ok)
	testing.expect_value(t, s, "")
}
