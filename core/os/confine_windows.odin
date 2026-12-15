#+private
package os

import "base:runtime"
import "core:unicode/utf16"
import win32 "core:sys/windows"

@(private="file")
_WIN_SHARE_ALL :: u32(win32.FILE_SHARE_READ | win32.FILE_SHARE_WRITE | win32.FILE_SHARE_DELETE)

@(private="file")
_win_ntstatus_to_error :: proc "contextless" (status: win32.NTSTATUS) -> Error {
	switch status {
	case win32.STATUS_SUCCESS:
		return nil
	case win32.STATUS_NO_SUCH_FILE, win32.STATUS_OBJECT_NAME_NOT_FOUND, win32.STATUS_OBJECT_PATH_NOT_FOUND, win32.STATUS_DELETE_PENDING:
		return .Not_Exist
	case win32.STATUS_OBJECT_NAME_COLLISION:
		return .Exist
	case win32.STATUS_ACCESS_DENIED, win32.STATUS_SHARING_VIOLATION:
		return .Permission_Denied
	case win32.STATUS_FILE_IS_A_DIRECTORY:
		return .Is_Dir
	case win32.STATUS_NOT_A_DIRECTORY, win32.STATUS_DIRECTORY_NOT_EMPTY:
		return .Invalid_Dir
	case win32.STATUS_OBJECT_NAME_INVALID, win32.STATUS_OBJECT_PATH_SYNTAX_BAD:
		return .Invalid_Path
	}
	return Platform_Error(win32.RtlNtStatusToDosError(status))
}

@(private="file")
_Win_Open_Mode :: struct {
	inherit:      bool, // `.Inheritable`
	non_blocking: bool, // `.Non_Blocking`: overlapped I/O, like `FILE_FLAG_OVERLAPPED`
}

@(private="file")
_win_nt_create :: proc(
	dir_h: win32.HANDLE,
	comp: string,
	access: win32.ACCESS_MASK,
	attrs: win32.ULONG,
	disposition: win32.ULONG,
	options: win32.ULONG,
	mode := _Win_Open_Mode{},
) -> (h: win32.HANDLE, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	empty_w: u16 = 0
	w: []u16
	if len(comp) > 0 {
		wbuf := make([]u16, len(comp) * 2 + 1, temp_allocator) or_return
		wn := utf16.encode_string(wbuf, comp)
		if wn == 0 || wn > 32767 {
			return nil, .Invalid_Path
		}
		w = wbuf[:wn]
	}

	us := win32.UNICODE_STRING{
		Length        = u16(len(w) * 2),
		MaximumLength = u16(len(w) * 2),
		Buffer        = raw_data(w) if len(w) > 0 else &empty_w,
	}
	oa := win32.OBJECT_ATTRIBUTES{
		Length        = size_of(win32.OBJECT_ATTRIBUTES),
		RootDirectory = dir_h,
		ObjectName    = &us,
		Attributes    = win32.OBJ_CASE_INSENSITIVE | (win32.OBJ_INHERIT if mode.inherit else 0),
	}
	create_options := options | win32.FILE_OPEN_FOR_BACKUP_INTENT
	if !mode.non_blocking {
		create_options |= win32.FILE_SYNCHRONOUS_IO_NONALERT
	}
	iosb: win32.IO_STATUS_BLOCK
	status := win32.NtCreateFile(
		&h,
		access,
		&oa,
		&iosb,
		nil,
		attrs,
		_WIN_SHARE_ALL,
		disposition,
		create_options,
		nil,
		0,
	)
	if status < 0 {
		return nil, _win_ntstatus_to_error(status)
	}
	return h, nil
}

@(private="file")
_win_query_tag :: proc(h: win32.HANDLE) -> (tag: win32.FILE_ATTRIBUTE_TAG_INFO, err: Error) {
	if !win32.GetFileInformationByHandleEx(h, .FileAttributeTagInfo, &tag, size_of(tag)) {
		return {}, _get_platform_error()
	}
	return tag, nil
}

@(private="file")
_win_file_id :: proc(h: win32.HANDLE) -> (id: win32.FILE_ID_INFO, err: Error) {
	if !win32.GetFileInformationByHandleEx(h, .FileIdInfo, &id, size_of(id)) {
		return {}, _get_platform_error()
	}
	return id, nil
}

@(private="file")
_win_is_name_surrogate :: proc "contextless" (tag: win32.FILE_ATTRIBUTE_TAG_INFO) -> bool {
	return (tag.FileAttributes & win32.FILE_ATTRIBUTE_REPARSE_POINT) != 0 && win32.IsReparseTagNameSurrogate(tag.ReparseTag)
}

@(private="file")
_win_refuse_surrogate :: proc(h: win32.HANDLE) -> Error {
	tag := _win_query_tag(h) or_return // Fail closed: an unreadable tag is an error, not "no link".
	if _win_is_name_surrogate(tag) {
		return .Invalid_Path
	}
	return nil
}

@(private="file")
_win_reopen_reparse :: proc(dir_h: win32.HANDLE, comp: string, h: win32.HANDLE, access: win32.ACCESS_MASK, options: win32.ULONG, mode: _Win_Open_Mode) -> (reopened: win32.HANDLE, err: Error) {
	defer win32.CloseHandle(h)
	id := _win_file_id(h) or_return
	reopened = _win_nt_create(dir_h, comp, access, 0, win32.FILE_OPEN, options, mode) or_return
	reopened_id, id_err := _win_file_id(reopened)
	if id_err == nil && reopened_id != id {
		id_err = .Invalid_Path
	}
	if id_err != nil {
		win32.CloseHandle(reopened)
		return nil, id_err
	}
	return reopened, nil
}

@(private="file")
_win_reparse_target :: proc(h: win32.HANDLE, tag: u32, allocator: runtime.Allocator) -> (target: string, err: Error) {
	if tag == win32.IO_REPARSE_TAG_MOUNT_POINT {
		return "", .Permission_Denied
	}
	buf: [win32.MAXIMUM_REPARSE_DATA_BUFFER_SIZE / 8]u64
	got: win32.DWORD
	if !win32.DeviceIoControl(h, win32.FSCTL_GET_REPARSE_POINT, nil, 0, &buf[0], size_of(buf), &got, nil) {
		return "", _get_platform_error()
	}
	if got < 8 {
		return "", .Invalid_Path
	}
	b := ([^]u8)(&buf[0])
	data_len := (^u16)(b[4:])^
	if (^u32)(b)^ != tag || 8 + win32.DWORD(data_len) > got {
		return "", .Invalid_Path
	}

	switch tag {
	case win32.IO_REPARSE_TAG_LX_SYMLINK:
		if data_len <= 4 {
			return "", .Invalid_Path
		}
		raw := string(b[12:12 + int(data_len) - 4])
		if _confine_is_abs(raw) {
			return "", .Permission_Denied
		}
		return clone_string(raw, allocator)

	case win32.IO_REPARSE_TAG_SYMLINK:
		if data_len < 12 {
			return "", .Invalid_Path
		}
		sub_off := (^u16)(b[8:])^
		sub_len := (^u16)(b[10:])^
		flags := (^u32)(b[16:])^
		if (sub_off & 1) != 0 || (sub_len & 1) != 0 || sub_len == 0 || int(sub_off) + int(sub_len) > int(data_len) - 12 {
			return "", .Invalid_Path
		}
		if (flags & win32.SYMLINK_FLAG_RELATIVE) == 0 {
			return "", .Permission_Denied
		}
		path_buf := b[8 + 12:]
		wslice := ([^]u16)(path_buf[sub_off:])[:sub_len / 2]
		target = win32_utf16_to_utf8(wslice, allocator) or_return
		switch {
		case len(target) == 0:
			err = .Invalid_Path
		case _confine_is_abs(target):
			err = .Permission_Denied
		case:
			return target, nil
		}
		delete(target, allocator)
		return "", err
	}
	// Other surrogates can't be followed.
	return "", .Invalid_Path
}

@(private="file")
_win_file_from_handle :: proc(h: win32.HANDLE) -> (f: ^File, err: Error) {
	defer if err != nil {
		win32.CloseHandle(h)
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	display := _cleanpath_from_handle(h, temp_allocator) or_return
	return _new_file(uintptr(h), display, file_allocator())
}

_Confine_Handle :: win32.HANDLE

_confine_close :: proc(h: win32.HANDLE) {
	win32.CloseHandle(h)
}

_confine_verify_dir :: proc(dir: ^File) -> (h: win32.HANDLE, err: Error) {
	h = _handle(dir)
	info: win32.BY_HANDLE_FILE_INFORMATION
	if !win32.GetFileInformationByHandle(h, &info) {
		return nil, _get_platform_error()
	}
	if (info.dwFileAttributes & win32.FILE_ATTRIBUTE_DIRECTORY) == 0 {
		return nil, .Invalid_Dir
	}
	return h, nil
}

_confine_step :: proc(dir_h: win32.HANDLE, comp: string, allocator: runtime.Allocator) -> (h: win32.HANDLE, kind: _Confine_Kind, target: string, err: Error) {
	access := win32.ACCESS_MASK(win32.FILE_READ_ATTRIBUTES | win32.SYNCHRONIZE)
	h = _win_nt_create(dir_h, comp, access, 0, win32.FILE_OPEN, win32.FILE_OPEN_REPARSE_POINT) or_return
	defer if err != nil && h != nil {
		win32.CloseHandle(h)
		h = nil
	}

	tag := _win_query_tag(h) or_return

	if (tag.FileAttributes & win32.FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
		if win32.IsReparseTagNameSurrogate(tag.ReparseTag) {
			t, terr := _win_reparse_target(h, tag.ReparseTag, allocator)
			win32.CloseHandle(h)
			h = nil
			return nil, .Link, t, terr
		}
		reparse := h
		h = nil
		h = _win_reopen_reparse(dir_h, comp, reparse, access, 0, {}) or_return
		tag = _win_query_tag(h) or_return
	}

	kind = .Dir if (tag.FileAttributes & win32.FILE_ATTRIBUTE_DIRECTORY) != 0 else .File
	return h, kind, "", nil
}

_confine_final_link :: proc(dir_h: win32.HANDLE, comp: string, allocator: runtime.Allocator) -> (target: string, is_link: bool, err: Error) {
	h, kind, t, serr := _confine_step(dir_h, comp, allocator)
	switch {
	case serr == .Not_Exist:
		return "", false, nil
	case serr != nil:
		return "", false, serr
	case kind == .Link:
		return t, true, nil
	}
	win32.CloseHandle(h)
	return "", false, nil
}

_open_at :: proc(dir: ^File, path: string, flags: File_Flags, perm: Permissions) -> (f: ^File, err: Error) {
	flags := flags if flags != nil else {.Read}
	wants_write := (.Write in flags) || (.Create in flags) || (.Trunc in flags) || (.Append in flags)

	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	p := _confine_resolve(dir, path, _confine_open_follows(flags), temp_allocator) or_return
	defer _confine_release(p)

	mode := _Win_Open_Mode{inherit = .Inheritable in flags, non_blocking = .Non_Blocking in flags}
	if p.leaf == "" {
		if wants_write {
			return nil, .Is_Dir
		}
		h := _win_nt_create(p.h, "", win32.FILE_GENERIC_READ | win32.SYNCHRONIZE, 0, win32.FILE_OPEN, 0, mode) or_return
		return _win_file_from_handle(h)
	}

	// The same access and dispositions as `_open_internal`'s `CreateFileW`. `FILE_READ_ATTRIBUTES`
	// lets the reparse tag be read even on a write-only handle.
	access := win32.ACCESS_MASK(_win_access_from_flags(flags)) | win32.SYNCHRONIZE | win32.FILE_READ_ATTRIBUTES
	disposition: win32.ULONG = win32.FILE_OPEN
	switch {
	case flags & {.Create, .Excl} == {.Create, .Excl}:
		disposition = win32.FILE_CREATE
	case flags & {.Create, .Trunc} == {.Create, .Trunc}:
		disposition = win32.FILE_OVERWRITE_IF
	case flags & {.Create} == {.Create}:
		disposition = win32.FILE_OPEN_IF
	case flags & {.Trunc} == {.Trunc}:
		disposition = win32.FILE_OVERWRITE
		if .Write in flags && .Append not_in flags {
			access |= win32.GENERIC_WRITE
		}
	}

	// Opening the reparse point itself means a link swapped in can't redirect the open out of the root.
	opts := win32.ULONG(win32.FILE_OPEN_REPARSE_POINT)
	switch {
	case _confine_wants_dir(path):
		// The walk drops a trailing separator; as on POSIX, only a directory may be named so.
		if wants_write {
			return nil, .Is_Dir
		}
		opts |= win32.FILE_DIRECTORY_FILE
	case wants_write:
		opts |= win32.FILE_NON_DIRECTORY_FILE
	}

	h: win32.HANDLE
	attrs := win32.ULONG(win32.FILE_ATTRIBUTE_NORMAL)
	if .Write_User not_in perm {
		attrs = win32.FILE_ATTRIBUTE_READONLY
		if disposition == win32.FILE_OVERWRITE_IF {
			// As in `_open_internal`: an existing file is truncated but keeps its attributes,
			// like a POSIX `open`, rather than becoming read-only.
			herr: Error
			h, herr = _win_nt_create(p.h, p.leaf, access | win32.FILE_GENERIC_WRITE, 0, win32.FILE_OVERWRITE, opts, mode)
			if herr != nil && herr != .Not_Exist {
				return nil, herr
			}
		}
	}
	if h == nil {
		herr: Error
		h, herr = _win_nt_create(p.h, p.leaf, access, attrs, disposition, opts, mode)
		if herr == .Is_Dir && disposition == win32.FILE_CREATE {
			herr = .Exist // As `O_CREAT|O_EXCL`: the name is taken, whatever it names.
		}
		if herr != nil {
			return nil, herr
		}
	}

	tag, terr := _win_query_tag(h)
	if terr == nil && (tag.FileAttributes & win32.FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
		if win32.IsReparseTagNameSurrogate(tag.ReparseTag) {
			terr = .Invalid_Path
		} else {
			// Not a link (e.g. a deduplicated or cloud file): read and write what it stands for.
			return _win_file_from_handle(_win_reopen_reparse(p.h, p.leaf, h, access, opts &~ win32.FILE_OPEN_REPARSE_POINT, mode) or_return)
		}
	}
	if terr != nil {
		win32.CloseHandle(h)
		return nil, terr
	}
	return _win_file_from_handle(h)
}

_stat_at :: proc(dir: ^File, path: string, follow: bool, allocator: runtime.Allocator) -> (fi: File_Info, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	p := _confine_resolve(dir, path, follow, temp_allocator) or_return
	defer _confine_release(p)

	h := p.h
	if p.leaf != "" {
		h = _win_nt_create(p.h, p.leaf, win32.FILE_READ_ATTRIBUTES | win32.SYNCHRONIZE, 0, win32.FILE_OPEN, win32.FILE_OPEN_REPARSE_POINT) or_return
	}
	defer if h != p.h {
		win32.CloseHandle(h)
	}

	fullpath: string
	switch {
	case p.leaf == "":
		fullpath = _cleanpath_from_handle(h, allocator) or_return
	case follow:
		_win_refuse_surrogate(h) or_return
		fullpath = _cleanpath_from_handle(h, allocator) or_return
	case:
		parent_path := _cleanpath_from_handle(p.h, temp_allocator) or_return
		fullpath = join_path({parent_path, p.leaf}, allocator) or_return
	}
	fi, err = _file_info_from_get_file_information_by_handle(fullpath, h)
	if err != nil {
		delete(fullpath, allocator)
	}
	return
}

_mkdir_at :: proc(dir: ^File, path: string, perm: Permissions) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	p := _confine_resolve(dir, path, false, temp_allocator) or_return
	defer _confine_release(p)
	if p.leaf == "" {
		return .Exist
	}
	h := _win_nt_create(
		p.h,
		p.leaf,
		win32.FILE_LIST_DIRECTORY | win32.SYNCHRONIZE,
		win32.FILE_ATTRIBUTE_DIRECTORY,
		win32.FILE_CREATE,
		win32.FILE_DIRECTORY_FILE | win32.FILE_OPEN_REPARSE_POINT,
	) or_return
	win32.CloseHandle(h)
	return nil
}

@(private="file")
_win_open_for_delete :: proc(p: _Confine_Parent) -> (win32.HANDLE, Error) {
	return _win_nt_create(p.h, p.leaf, win32.DELETE | win32.SYNCHRONIZE, 0, win32.FILE_OPEN, win32.FILE_OPEN_REPARSE_POINT)
}

_remove_at :: proc(dir: ^File, path: string) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	p := _confine_resolve(dir, path, false, temp_allocator) or_return
	defer _confine_release(p)
	if p.leaf == "" {
		return .Permission_Denied
	}
	h := _win_open_for_delete(p) or_return
	defer win32.CloseHandle(h)

	disp := win32.FILE_DISPOSITION_INFO{DeleteFile = true}
	if !win32.SetFileInformationByHandle(h, .FileDispositionInfo, &disp, size_of(disp)) {
		return _get_platform_error()
	}
	return nil
}

_rename_at :: proc(old_dir: ^File, old_path: string, new_dir: ^File, new_path: string) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	src := _confine_resolve(old_dir, old_path, false, temp_allocator) or_return
	defer _confine_release(src)
	dst := _confine_resolve(new_dir, new_path, false, temp_allocator) or_return
	defer _confine_release(dst)
	if src.leaf == "" || dst.leaf == "" {
		return .Invalid_Path
	}

	h := _win_open_for_delete(src) or_return
	defer win32.CloseHandle(h)

	wbuf := make([]u16, len(dst.leaf) * 2 + 1, temp_allocator) or_return
	wn := utf16.encode_string(wbuf, dst.leaf)
	if wn == 0 {
		return .Invalid_Path
	}

	name_bytes := wn * size_of(u16)
	total_size := int(offset_of(win32.FILE_RENAME_INFORMATION, FileName)) + name_bytes + size_of(u16)
	raw := make([]u64, (total_size + 7) / 8, temp_allocator) or_return
	info := (^win32.FILE_RENAME_INFORMATION)(raw_data(raw))
	info.ReplaceIfExists = true
	info.RootDirectory = dst.h
	info.FileNameLength = win32.ULONG(name_bytes)
	dst_name := ([^]u16)(&info.FileName[0])
	runtime.mem_copy_non_overlapping(dst_name, raw_data(wbuf), name_bytes)
	dst_name[wn] = 0

	iosb: win32.IO_STATUS_BLOCK
	return _win_ntstatus_to_error(win32.NtSetInformationFile(h, &iosb, info, win32.ULONG(total_size), .FileRenameInformation))
}

_get_absolute_path_at :: proc(dir: ^File, path: string, allocator: runtime.Allocator) -> (res: string, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	p := _confine_resolve(dir, path, true, temp_allocator) or_return
	defer _confine_release(p)
	if p.leaf == "" {
		return _cleanpath_from_handle(p.h, allocator)
	}
	parent_path := _cleanpath_from_handle(p.h, temp_allocator) or_return
	return join_path({parent_path, p.leaf}, allocator)
}
