#+private
package os

import "base:runtime"

import "core:sys/uefi"

_fstat :: proc(f: ^File, allocator: runtime.Allocator) -> (fi: File_Info, err: Error) {
	if f == nil || f.impl == nil {
		err = .Invalid_File
		return
	}
	impl := (^File_Impl)(f.impl)
	if impl.handle == nil {
		fi.fullpath = clone_string(impl.name, allocator) or_return
		fi.name     = fi.fullpath
		fi.type     = .Character_Device
		fi.mode     = Permissions_Read_Write_All
		return
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	info := _uefi_get_info(impl.handle, temp_allocator) or_return
	fullpath := clone_string(impl.fullpath, allocator) or_return
	return _uefi_file_info(info, fullpath), nil
}

_stat :: proc(name: string, allocator: runtime.Allocator) -> (fi: File_Info, err: Error) {
	h := _uefi_open_path(name, uefi.EFI_FILE_MODE_READ, 0) or_return
	defer h.Close(h)
	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	info := _uefi_get_info(h, temp_allocator) or_return
	fullpath := _get_absolute_path(name, allocator) or_return
	return _uefi_file_info(info, fullpath), nil
}

_lstat :: _stat

_same_file :: proc(fi1, fi2: File_Info) -> bool {
	return _are_paths_identical(fi1.fullpath, fi2.fullpath)
}

_is_reserved_name :: proc(path: string) -> bool {
	return false
}
