#+private
package archive

import "base:runtime"
import "core:io"
import "core:os"
import "core:strings"
import win32 "core:sys/windows"

_FILE_LOCKS_SUPPORTED :: true

_os_lock_open :: proc(path: string, kind: Lock_Kind, create: bool, allocator: runtime.Allocator, dir: ^os.File) -> (f: ^os.File, err: Error) {
	access      := win32.GENERIC_READ
	share       := win32.FILE_SHARE_READ
	disposition := win32.OPEN_EXISTING
	if kind == .Exclusive {
		access |= win32.GENERIC_WRITE
		share   = 0
		if create {
			disposition = win32.OPEN_ALWAYS
		}
	}
	h: win32.HANDLE
	if dir != nil {
		h = _lock_open_leaf(path, access, share, disposition == win32.OPEN_ALWAYS, dir, allocator) or_return
	} else {
		wide := _wide_path(path, allocator) or_return
		h = win32.CreateFileW(wide, access, share, nil, disposition, win32.FILE_ATTRIBUTE_NORMAL, nil)
		last_error := win32.GetLastError()
		free(rawptr(wide), allocator)
		if h == win32.INVALID_HANDLE_VALUE {
			return nil, _windows_error(last_error)
		}
	}
	f = os.new_file(uintptr(h), path)
	if f == nil {
		win32.CloseHandle(h)
		return nil, runtime.Allocator_Error.Out_Of_Memory
	}
	return f, nil
}

_replace :: proc(from, to: string, write_through: bool, allocator: runtime.Allocator) -> (err: Error) {
	wide_from := _wide_path(from, allocator) or_return
	defer free(rawptr(wide_from), allocator)
	wide_to := _wide_path(to, allocator) or_return
	defer free(rawptr(wide_to), allocator)
	flags := win32.DWORD(win32.MOVEFILE_REPLACE_EXISTING)
	if write_through {
		flags |= win32.MOVEFILE_WRITE_THROUGH
	}
	if !win32.MoveFileExW(wide_from, wide_to, flags) {
		return _windows_error(win32.GetLastError())
	}
	return nil
}

_wide_path :: proc(path: string, allocator: runtime.Allocator) -> (wide: win32.wstring, err: Error) {
	full, full_err := os.get_absolute_path(path, allocator)
	if full_err != nil {
		return nil, full_err
	}
	defer delete(full, allocator)
	b := strings.builder_make(0, len(full) + 8, allocator) or_return
	defer strings.builder_destroy(&b)
	separator :: proc(c: u8) -> bool {
		return c == '\\' || c == '/'
	}
	switch {
	case len(full) < 248:
		strings.write_string(&b, full)
	case len(full) >= 4 && separator(full[0]) && separator(full[1]) && (full[2] == '?' || full[2] == '.') && separator(full[3]):
		strings.write_string(&b, full)
	case len(full) >= 2 && separator(full[0]) && separator(full[1]):
		strings.write_string(&b, `\\?\UNC\`)
		strings.write_string(&b, full[2:])
	case:
		strings.write_string(&b, `\\?\`)
		strings.write_string(&b, full)
	}
	buf := b.buf[:]
	for &c in buf {
		if c == '/' {
			c = '\\'
		}
	}
	wide = win32.utf8_to_wstring(string(buf), allocator)
	if wide == nil {
		return nil, runtime.Allocator_Error.Out_Of_Memory
	}
	return wide, nil
}

_lock_open_leaf :: proc(path: string, access, share: win32.DWORD, create: bool, dir: ^os.File, allocator: runtime.Allocator) -> (h: win32.HANDLE, err: Error) {
	parent_path, leaf := "", path
	if sep := strings.last_index_any(path, `/\`); sep >= 0 {
		parent_path, leaf = path[:max(sep, 1)], path[sep + 1:]
	}
	if leaf == "" || leaf == "." || leaf == ".." {
		return nil, os.Error(os.General_Error.Is_Dir)
	}
	if strings.index_any(leaf, ":\x00") >= 0 {
		return nil, os.Error(os.General_Error.Invalid_Path)
	}
	parent := dir
	if parent_path != "" {
		parent = os.open(parent_path, {.Read}, vfs = dir) or_return
	}
	defer if parent != dir {
		os.close(parent)
	}

	wide := win32.utf8_to_utf16(leaf, allocator)
	if wide == nil {
		return nil, runtime.Allocator_Error.Out_Of_Memory
	}
	defer delete(wide, allocator)
	name := win32.UNICODE_STRING{
		Length        = u16(len(wide) * size_of(u16)),
		MaximumLength = u16(len(wide) * size_of(u16)),
		Buffer        = raw_data(wide),
	}
	attributes := win32.OBJECT_ATTRIBUTES{
		Length        = size_of(win32.OBJECT_ATTRIBUTES),
		RootDirectory = win32.HANDLE(os.fd(parent)),
		ObjectName    = &name,
		Attributes    = win32.OBJ_CASE_INSENSITIVE,
	}
	options := win32.ULONG(win32.FILE_NON_DIRECTORY_FILE | win32.FILE_SYNCHRONOUS_IO_NONALERT)

	nt_open :: proc(attributes: ^win32.OBJECT_ATTRIBUTES, access, share, disposition, options: win32.ULONG) -> (h: win32.HANDLE, err: Error) {
		iosb: win32.IO_STATUS_BLOCK
		status := win32.NtCreateFile(&h, access | win32.SYNCHRONIZE, attributes, &iosb, nil, win32.FILE_ATTRIBUTE_NORMAL, share, disposition, options, nil, 0)
		if status < 0 {
			return nil, _windows_error(win32.RtlNtStatusToDosError(status))
		}
		return h, nil
	}
	file_id :: proc(h: win32.HANDLE) -> (id: win32.FILE_ID_INFO, err: Error) {
		if !win32.GetFileInformationByHandleEx(h, .FileIdInfo, &id, size_of(id)) {
			return {}, _windows_error(win32.GetLastError())
		}
		return id, nil
	}

	disposition := win32.ULONG(win32.FILE_OPEN_IF if create else win32.FILE_OPEN)
	h = nt_open(&attributes, access, share, disposition, options | win32.FILE_OPEN_REPARSE_POINT) or_return
	tag: win32.FILE_ATTRIBUTE_TAG_INFO
	if !win32.GetFileInformationByHandleEx(h, .FileAttributeTagInfo, &tag, size_of(tag)) {
		err = _windows_error(win32.GetLastError())
		win32.CloseHandle(h)
		return nil, err
	}
	if tag.FileAttributes & win32.FILE_ATTRIBUTE_REPARSE_POINT == 0 {
		return h, nil
	}
	if win32.IsReparseTagNameSurrogate(tag.ReparseTag) {
		win32.CloseHandle(h)
		return nil, os.Error(os.General_Error.Invalid_Path)
	}

	id, id_err := file_id(h)
	win32.CloseHandle(h)
	if id_err != nil {
		return nil, id_err
	}
	h = nt_open(&attributes, access, share, win32.FILE_OPEN, options) or_return
	reopened_id, reopened_err := file_id(h)
	if reopened_err == nil && reopened_id != id {
		reopened_err = os.Error(os.General_Error.Invalid_Path)
	}
	if reopened_err != nil {
		win32.CloseHandle(h)
		return nil, reopened_err
	}
	return h, nil
}

_windows_error :: proc(code: win32.DWORD) -> Error {
	switch code {
	case win32.ERROR_SHARING_VIOLATION, win32.ERROR_LOCK_VIOLATION:
		return General_Error.Busy
	case win32.ERROR_FILE_NOT_FOUND, win32.ERROR_PATH_NOT_FOUND:
		return os.Error(os.General_Error.Not_Exist)
	case win32.ERROR_ACCESS_DENIED:
		return os.Error(io.Error.Permission_Denied)
	case win32.ERROR_FILE_EXISTS, win32.ERROR_ALREADY_EXISTS:
		return os.Error(os.General_Error.Exist)
	}
	return os.Error(os.Platform_Error(code))
}
