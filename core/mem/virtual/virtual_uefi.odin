#+private
package mem_virtual

import "base:intrinsics"
import "core:sys/uefi"

@(private="file")
UEFI_PAGE_SIZE :: 4096

@(private="file")
uefi_pages :: proc "contextless" (size: uint) -> uint {
	return (size + UEFI_PAGE_SIZE - 1) / UEFI_PAGE_SIZE
}

_reserve :: proc "contextless" (size: uint, address_hint: uintptr) -> (data: []byte, err: Allocator_Error) {
	if size == 0 || size > uint(max(int)) - UEFI_PAGE_SIZE {
		return nil, .Out_Of_Memory
	}
	pages := uefi_pages(size)
	address := uefi.EFI_PHYSICAL_ADDRESS(address_hint)
	if address_hint == 0 || address_hint % UEFI_PAGE_SIZE != 0 || uefi.is_error(uefi.boot_services.AllocatePages(.Address, .LoaderData, pages, &address)) {
		address = 0
		if uefi.is_error(uefi.boot_services.AllocatePages(.AnyPages, .LoaderData, pages, &address)) {
			return nil, .Out_Of_Memory
		}
	}
	intrinsics.mem_zero(rawptr(uintptr(address)), int(pages * UEFI_PAGE_SIZE))
	return ([^]byte)(uintptr(address))[:size], nil
}

_commit :: proc "contextless" (data: rawptr, size: uint) -> Allocator_Error {
	return nil
}

_decommit :: proc "contextless" (data: rawptr, size: uint) {
	intrinsics.mem_zero(data, int(size))
}

_release :: proc "contextless" (data: rawptr, size: uint) {
	if data != nil {
		uefi.boot_services.FreePages(uefi.EFI_PHYSICAL_ADDRESS(uintptr(data)), uefi_pages(size))
	}
}

_protect :: proc "contextless" (data: rawptr, size: uint, flags: Protect_Flags) -> bool {
	return true
}

_map_file :: proc "contextless" (f: any, size: i64, flags: Map_File_Flags) -> (data: []byte, error: Map_File_Error) {
	return nil, .Map_Failure
}

_unmap_file :: proc "contextless" (data: []byte) {
}
