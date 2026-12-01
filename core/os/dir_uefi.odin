#+private
package os

import "base:runtime"

import "core:sys/uefi"

Read_Directory_Iterator_Impl :: struct {
	handle:  ^uefi.EFI_FILE_PROTOCOL,
	prev_fi: File_Info,
}

@(private="package")
_uefi_read_dir_entry :: proc(h: ^uefi.EFI_FILE_PROTOCOL, allocator: runtime.Allocator) -> (info: ^uefi.EFI_FILE_INFO, err: Error) {
	size := uint(size_of(uefi.EFI_FILE_INFO) + 256)
	for {
		buf := runtime.mem_alloc(int(size), align_of(uefi.EFI_FILE_INFO), allocator) or_return
		status := h.Read(h, &size, raw_data(buf))
		if !uefi.is_error(status) {
			if size == 0 {
				runtime.mem_free(raw_data(buf), allocator)
				return nil, nil
			}
			return (^uefi.EFI_FILE_INFO)(raw_data(buf)), nil
		}
		runtime.mem_free(raw_data(buf), allocator)
		if status != uefi.EFI_BUFFER_TOO_SMALL {
			return nil, _get_platform_error(status)
		}
	}
}

@(require_results)
_read_directory_iterator :: proc(it: ^Read_Directory_Iterator) -> (fi: File_Info, index: int, ok: bool) {
	h := it.impl.handle
	if h == nil {
		return
	}
	file_info_delete(it.impl.prev_fi, file_allocator())
	it.impl.prev_fi = {}

	impl := (^File_Impl)(it.f.impl)
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	for {
		info, err := _uefi_read_dir_entry(h, temp_allocator)
		if err != nil {
			read_directory_iterator_set_error(it, impl.fullpath, err)
			it.impl.handle = nil
			return
		}
		if info == nil {
			it.impl.handle = nil
			return
		}
		name, name_err := _uefi_utf8(_uefi_info_name(info), temp_allocator)
		if name_err != nil {
			read_directory_iterator_set_error(it, impl.fullpath, name_err)
			it.impl.handle = nil
			return
		}
		if name == "." || name == ".." {
			continue
		}
		separator := "" if _is_path_separator(impl.fullpath[len(impl.fullpath)-1]) else _Path_Separator_String
		fullpath, path_err := concatenate({impl.fullpath, separator, name}, file_allocator())
		if path_err != nil {
			read_directory_iterator_set_error(it, impl.fullpath, path_err)
			it.impl.handle = nil
			return
		}
		fi = _uefi_file_info(info, fullpath)
		it.impl.prev_fi = fi
		index = it.index
		it.index += 1
		ok = true
		return
	}
}

_read_directory_iterator_init :: proc(it: ^Read_Directory_Iterator, f: ^File) {
	it.impl.handle = nil
	if f == nil || f.impl == nil {
		read_directory_iterator_set_error(it, "", .Invalid_File)
		return
	}
	impl := (^File_Impl)(f.impl)
	if impl.handle == nil || !impl.is_dir {
		read_directory_iterator_set_error(it, impl.name, .Invalid_Dir)
		return
	}
	if status := impl.handle.SetPosition(impl.handle, 0); uefi.is_error(status) {
		read_directory_iterator_set_error(it, impl.name, _get_platform_error(status))
		return
	}
	it.impl.handle = impl.handle
}

_read_directory_iterator_destroy :: proc(it: ^Read_Directory_Iterator) {
	file_info_delete(it.impl.prev_fi, file_allocator())
	it.impl.prev_fi = {}
	it.impl.handle  = nil
}
