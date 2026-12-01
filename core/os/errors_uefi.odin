#+private
package os

import "core:sys/uefi"

_Platform_Error :: enum i32 {}

_get_platform_error :: proc(status: uefi.EFI_STATUS) -> Error {
	switch status {
	case uefi.EFI_SUCCESS:
		return nil
	case uefi.EFI_NOT_FOUND:
		return .Not_Exist
	case uefi.EFI_ACCESS_DENIED, uefi.EFI_WRITE_PROTECTED:
		return .Permission_Denied
	case uefi.EFI_UNSUPPORTED:
		return .Unsupported
	case uefi.EFI_OUT_OF_RESOURCES:
		return .Out_Of_Memory
	}
	if uefi.is_error(status) {
		return Platform_Error(i32(status & ~uefi.EFI_ERROR_BIT))
	}
	return Platform_Error(-i32(status))
}

_error_string :: proc(errno: i32) -> string {
	if errno < 0 {
		return uefi.status_string(uefi.EFI_STATUS(-errno))
	}
	return uefi.status_string(uefi.EFI_ERROR_BIT | uefi.EFI_STATUS(errno))
}
