#+build uefi
package sys_uefi

import "base:runtime"

image_handle     := EFI_HANDLE(runtime.uefi_image_handle)
system_table     := (^EFI_SYSTEM_TABLE)(runtime.uefi_system_table)
boot_services    := system_table.BootServices
runtime_services := system_table.RuntimeServices

BOOLEAN :: b8
INTN    :: int
UINTN   :: uint
INT8    :: i8
UINT8   :: u8
INT16   :: i16
UINT16  :: u16
INT32   :: i32
UINT32  :: u32
INT64   :: i64
UINT64  :: u64
INT128  :: i128
UINT128 :: u128
CHAR8   :: u8
CHAR16  :: u16

EFI_GUID :: struct {
	Data1: UINT32,
	Data2: UINT16,
	Data3: UINT16,
	Data4: [8]UINT8,
}

EFI_STATUS :: distinct UINTN
EFI_HANDLE :: distinct rawptr
EFI_EVENT  :: distinct rawptr
EFI_LBA    :: UINT64
EFI_TPL    :: distinct UINTN

EFI_MAC_ADDRESS  :: [32]UINT8
EFI_IPv4_ADDRESS :: [4]UINT8
EFI_IPv6_ADDRESS :: [16]UINT8
EFI_IP_ADDRESS   :: struct #raw_union {
	Addr: [4]UINT32,
	v4:   EFI_IPv4_ADDRESS,
	v6:   EFI_IPv6_ADDRESS,
}

EFI_ERROR_BIT :: EFI_STATUS(1) << (8*size_of(EFI_STATUS) - 1)

EFI_SUCCESS              :: EFI_STATUS(0)
EFI_LOAD_ERROR           :: EFI_ERROR_BIT | 1
EFI_INVALID_PARAMETER    :: EFI_ERROR_BIT | 2
EFI_UNSUPPORTED          :: EFI_ERROR_BIT | 3
EFI_BAD_BUFFER_SIZE      :: EFI_ERROR_BIT | 4
EFI_BUFFER_TOO_SMALL     :: EFI_ERROR_BIT | 5
EFI_NOT_READY            :: EFI_ERROR_BIT | 6
EFI_DEVICE_ERROR         :: EFI_ERROR_BIT | 7
EFI_WRITE_PROTECTED      :: EFI_ERROR_BIT | 8
EFI_OUT_OF_RESOURCES     :: EFI_ERROR_BIT | 9
EFI_VOLUME_CORRUPTED     :: EFI_ERROR_BIT | 10
EFI_VOLUME_FULL          :: EFI_ERROR_BIT | 11
EFI_NO_MEDIA             :: EFI_ERROR_BIT | 12
EFI_MEDIA_CHANGED        :: EFI_ERROR_BIT | 13
EFI_NOT_FOUND            :: EFI_ERROR_BIT | 14
EFI_ACCESS_DENIED        :: EFI_ERROR_BIT | 15
EFI_NO_RESPONSE          :: EFI_ERROR_BIT | 16
EFI_NO_MAPPING           :: EFI_ERROR_BIT | 17
EFI_TIMEOUT              :: EFI_ERROR_BIT | 18
EFI_NOT_STARTED          :: EFI_ERROR_BIT | 19
EFI_ALREADY_STARTED      :: EFI_ERROR_BIT | 20
EFI_ABORTED              :: EFI_ERROR_BIT | 21
EFI_ICMP_ERROR           :: EFI_ERROR_BIT | 22
EFI_TFTP_ERROR           :: EFI_ERROR_BIT | 23
EFI_PROTOCOL_ERROR       :: EFI_ERROR_BIT | 24
EFI_INCOMPATIBLE_VERSION :: EFI_ERROR_BIT | 25
EFI_SECURITY_VIOLATION   :: EFI_ERROR_BIT | 26
EFI_CRC_ERROR            :: EFI_ERROR_BIT | 27
EFI_END_OF_MEDIA         :: EFI_ERROR_BIT | 28
EFI_END_OF_FILE          :: EFI_ERROR_BIT | 31
EFI_INVALID_LANGUAGE     :: EFI_ERROR_BIT | 32
EFI_COMPROMISED_DATA     :: EFI_ERROR_BIT | 33
EFI_IP_ADDRESS_CONFLICT  :: EFI_ERROR_BIT | 34
EFI_HTTP_ERROR           :: EFI_ERROR_BIT | 35

EFI_WARN_UNKNOWN_GLYPH    :: EFI_STATUS(1)
EFI_WARN_DELETE_FAILURE   :: EFI_STATUS(2)
EFI_WARN_WRITE_FAILURE    :: EFI_STATUS(3)
EFI_WARN_BUFFER_TOO_SMALL :: EFI_STATUS(4)
EFI_WARN_STALE_DATA       :: EFI_STATUS(5)
EFI_WARN_FILE_SYSTEM      :: EFI_STATUS(6)
EFI_WARN_RESET_REQUIRED   :: EFI_STATUS(7)

is_error :: #force_inline proc "contextless" (status: EFI_STATUS) -> bool {
	return status & EFI_ERROR_BIT != 0
}

status_string :: proc "contextless" (status: EFI_STATUS) -> string {
	switch status {
	case EFI_SUCCESS:               return "EFI_SUCCESS"
	case EFI_LOAD_ERROR:            return "EFI_LOAD_ERROR"
	case EFI_INVALID_PARAMETER:     return "EFI_INVALID_PARAMETER"
	case EFI_UNSUPPORTED:           return "EFI_UNSUPPORTED"
	case EFI_BAD_BUFFER_SIZE:       return "EFI_BAD_BUFFER_SIZE"
	case EFI_BUFFER_TOO_SMALL:      return "EFI_BUFFER_TOO_SMALL"
	case EFI_NOT_READY:             return "EFI_NOT_READY"
	case EFI_DEVICE_ERROR:          return "EFI_DEVICE_ERROR"
	case EFI_WRITE_PROTECTED:       return "EFI_WRITE_PROTECTED"
	case EFI_OUT_OF_RESOURCES:      return "EFI_OUT_OF_RESOURCES"
	case EFI_VOLUME_CORRUPTED:      return "EFI_VOLUME_CORRUPTED"
	case EFI_VOLUME_FULL:           return "EFI_VOLUME_FULL"
	case EFI_NO_MEDIA:              return "EFI_NO_MEDIA"
	case EFI_MEDIA_CHANGED:         return "EFI_MEDIA_CHANGED"
	case EFI_NOT_FOUND:             return "EFI_NOT_FOUND"
	case EFI_ACCESS_DENIED:         return "EFI_ACCESS_DENIED"
	case EFI_NO_RESPONSE:           return "EFI_NO_RESPONSE"
	case EFI_NO_MAPPING:            return "EFI_NO_MAPPING"
	case EFI_TIMEOUT:               return "EFI_TIMEOUT"
	case EFI_NOT_STARTED:           return "EFI_NOT_STARTED"
	case EFI_ALREADY_STARTED:       return "EFI_ALREADY_STARTED"
	case EFI_ABORTED:               return "EFI_ABORTED"
	case EFI_ICMP_ERROR:            return "EFI_ICMP_ERROR"
	case EFI_TFTP_ERROR:            return "EFI_TFTP_ERROR"
	case EFI_PROTOCOL_ERROR:        return "EFI_PROTOCOL_ERROR"
	case EFI_INCOMPATIBLE_VERSION:  return "EFI_INCOMPATIBLE_VERSION"
	case EFI_SECURITY_VIOLATION:    return "EFI_SECURITY_VIOLATION"
	case EFI_CRC_ERROR:             return "EFI_CRC_ERROR"
	case EFI_END_OF_MEDIA:          return "EFI_END_OF_MEDIA"
	case EFI_END_OF_FILE:           return "EFI_END_OF_FILE"
	case EFI_INVALID_LANGUAGE:      return "EFI_INVALID_LANGUAGE"
	case EFI_COMPROMISED_DATA:      return "EFI_COMPROMISED_DATA"
	case EFI_IP_ADDRESS_CONFLICT:   return "EFI_IP_ADDRESS_CONFLICT"
	case EFI_HTTP_ERROR:            return "EFI_HTTP_ERROR"
	case EFI_WARN_UNKNOWN_GLYPH:    return "EFI_WARN_UNKNOWN_GLYPH"
	case EFI_WARN_DELETE_FAILURE:   return "EFI_WARN_DELETE_FAILURE"
	case EFI_WARN_WRITE_FAILURE:    return "EFI_WARN_WRITE_FAILURE"
	case EFI_WARN_BUFFER_TOO_SMALL: return "EFI_WARN_BUFFER_TOO_SMALL"
	case EFI_WARN_STALE_DATA:       return "EFI_WARN_STALE_DATA"
	case EFI_WARN_FILE_SYSTEM:      return "EFI_WARN_FILE_SYSTEM"
	case EFI_WARN_RESET_REQUIRED:   return "EFI_WARN_RESET_REQUIRED"
	}
	return "EFI_ERROR" if is_error(status) else "EFI_WARN"
}

utf8_to_ucs2 :: proc "contextless" (dst: []CHAR16, src: string) -> (n: int, ok: bool) {
	if len(dst) == 0 {
		return 0, false
	}
	for r in src {
		if n+1 == len(dst) {
			dst[n] = 0
			return n, false
		}
		dst[n] = CHAR16(r) if r < 0x10000 && (r < 0xd800 || r > 0xdfff) else 0xfffd
		n += 1
	}
	dst[n] = 0
	return n, true
}

ucs2_to_utf8 :: proc "contextless" (dst: []u8, src: []CHAR16) -> (s: string, ok: bool) {
	n := 0
	ok = true
	for c in src {
		if c == 0 {
			break
		}
		r := rune(c) if c < 0xd800 || c > 0xdfff else 0xfffd
		w := 1 if r < 0x80 else 2 if r < 0x800 else 3
		if n+w > len(dst) {
			ok = false
			break
		}
		switch w {
		case 1:
			dst[n] = u8(r)
		case 2:
			dst[n]   = u8(0xc0 | r>>6)
			dst[n+1] = u8(0x80 | r&0x3f)
		case 3:
			dst[n]   = u8(0xe0 | r>>12)
			dst[n+1] = u8(0x80 | (r>>6)&0x3f)
			dst[n+2] = u8(0x80 | r&0x3f)
		}
		n += w
	}
	return string(dst[:n]), ok
}
