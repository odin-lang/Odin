#+private
package os

import "base:runtime"

import "core:strings"
import "core:sys/uefi"

_Path_Separator        :: '\\'
_Path_Separator_String :: "\\"
_Path_List_Separator   :: ';'

_is_path_separator :: proc(c: byte) -> bool {
	return c == '\\' || c == '/'
}

_mkdir :: proc(name: string, perm: Permissions) -> Error {
	if existing, err := _uefi_open_path(name, uefi.EFI_FILE_MODE_READ, 0); err == nil {
		existing.Close(existing)
		return .Exist
	}
	mode := uefi.EFI_FILE_MODE_READ | uefi.EFI_FILE_MODE_WRITE | uefi.EFI_FILE_MODE_CREATE
	h := _uefi_open_path(name, mode, uefi.EFI_FILE_DIRECTORY) or_return
	h.Close(h)
	return nil
}

_mkdir_all :: proc(path: string, perm: Permissions) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})

	if dir_stat, err := stat(path, temp_allocator); err == nil {
		return nil if dir_stat.type == .Directory else .Exist
	}

	i := len(path)
	for i > 0 && is_path_separator(path[i-1]) {
		i -= 1
	}
	j := i
	for j > 0 && !is_path_separator(path[j-1]) {
		j -= 1
	}
	if j > 1 {
		mkdir_all(path[:j-1], perm) or_return
	}

	if err := mkdir(path, perm); err != nil {
		if new_stat, err1 := stat(path, temp_allocator); err1 == nil && new_stat.type == .Directory {
			return nil
		}
		return err
	}
	return nil
}

_Remove_All_Dir :: string

@(private="file")
_uefi_join :: proc(parent: string, name: []u8, allocator: runtime.Allocator) -> (string, runtime.Allocator_Error) {
	if len(parent) > 0 && _is_path_separator(parent[len(parent)-1]) {
		return concatenate({parent, string(name)}, allocator)
	}
	return concatenate({parent, _Path_Separator_String, string(name)}, allocator)
}

_remove_all_root :: proc(path: string, allocator: runtime.Allocator) -> (parent: _Remove_All_Dir, name: []u8, err: Error) {
	absolute := _get_absolute_path(path, allocator) or_return
	dir, file := split_path(absolute)
	if file == "" {
		return "", nil, .Invalid_Path
	}
	return dir, transmute([]u8)file, nil
}

_remove_all_open :: proc(parent: _Remove_All_Dir, name: []u8) -> (dir: _Remove_All_Dir, is_dir: bool, err: Error) {
	path := _uefi_join(parent, name, file_allocator()) or_return
	defer if !is_dir {
		delete(path, file_allocator())
	}
	h := _uefi_open_path(path, uefi.EFI_FILE_MODE_READ | uefi.EFI_FILE_MODE_WRITE, 0) or_return
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	info, info_err := _uefi_get_info(h, temp_allocator)
	if info_err != nil {
		h.Close(h)
		return "", false, info_err
	}
	if info.Attribute & uefi.EFI_FILE_DIRECTORY == 0 {
		if status := h.Delete(h); status != uefi.EFI_SUCCESS {
			err = _get_platform_error(status)
		}
		return
	}
	h.Close(h)
	return path, true, nil
}

_remove_all_read :: proc(dir: _Remove_All_Dir, names: ^[dynamic]u8, entries: ^[dynamic]_Remove_All_Entry) -> Error {
	h := _uefi_open_path(dir, uefi.EFI_FILE_MODE_READ, 0) or_return
	defer h.Close(h)
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	for {
		info := _uefi_read_dir_entry(h, temp_allocator) or_return
		if info == nil {
			return nil
		}
		name := _uefi_utf8(_uefi_info_name(info), temp_allocator) or_return
		if name == "." || name == ".." {
			continue
		}
		kind := _Remove_All_Kind.Directory if info.Attribute & uefi.EFI_FILE_DIRECTORY != 0 else .Other
		_remove_all_add(names, entries, transmute([]u8)name, kind) or_return
	}
}

_remove_all_unlink :: proc(parent: _Remove_All_Dir, name: []u8, _: _Remove_All_Kind) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	return _remove(_uefi_join(parent, name, temp_allocator) or_return)
}

_remove_all_close :: proc(dir: _Remove_All_Dir) {
	delete(dir, file_allocator())
}

_get_working_directory :: proc(allocator: runtime.Allocator) -> (dir: string, err: Error) {
	_uefi_fs_init()
	if _uefi_fs.cwd == "" {
		return "", .Not_Exist
	}
	return clone_string(_uefi_fs.cwd, allocator)
}

_set_working_directory :: proc(dir: string) -> (err: Error) {
	absolute := _get_absolute_path(dir, file_allocator()) or_return
	defer if err != nil {
		delete(absolute, file_allocator())
	}
	h := _uefi_open_path(absolute, uefi.EFI_FILE_MODE_READ, 0) or_return
	defer h.Close(h)
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	info := _uefi_get_info(h, temp_allocator) or_return
	if info.Attribute & uefi.EFI_FILE_DIRECTORY == 0 {
		return .Invalid_Dir
	}
	delete(_uefi_fs.cwd, file_allocator())
	_uefi_fs.cwd = absolute
	return nil
}

_get_executable_path :: proc(allocator: runtime.Allocator) -> (path: string, err: Error) {
	_uefi_fs_init()
	if _uefi_fs.boot < 0 {
		return "", .Not_Exist
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	file := _uefi_image_file_path(_uefi_loaded_image(), temp_allocator) or_return
	joined := concatenate({_uefi_fs.volumes[_uefi_fs.boot].name, _Path_Separator_String, file}, temp_allocator) or_return
	return clean_path(joined, allocator)
}

_get_absolute_path :: proc(path: string, allocator: runtime.Allocator) -> (absolute_path: string, err: Error) {
	_uefi_fs_init()
	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	cwd := _uefi_fs.cwd
	cwd_volume := cwd[:_volume_name_len(cwd)]
	volume_len := _volume_name_len(path)
	volume, rest := path[:volume_len], path[volume_len:]

	joined: string
	switch {
	case len(rest) > 0 && _is_path_separator(rest[0]):
		if volume == "" {
			volume = cwd_volume
		}
		joined = concatenate({volume, rest}, temp_allocator) or_return
	case volume == "" || strings.equal_fold(volume, cwd_volume):
		joined = concatenate({cwd, _Path_Separator_String, rest}, temp_allocator) or_return
	case:
		joined = concatenate({volume, _Path_Separator_String, rest}, temp_allocator) or_return
	}
	if _volume_name_len(joined) == 0 {
		return "", .Invalid_Path
	}
	return clean_path(joined, allocator)
}

_are_paths_identical :: strings.equal_fold

_clean_path_handle_start :: proc(path: string, buffer: []u8) -> (rooted: bool, start: int) {
	start = _volume_name_len(path)
	copy(buffer, path[:start])
	if start < len(path) && _is_path_separator(path[start]) {
		buffer[start] = _Path_Separator
		start += 1
	}
	return start > 0, start
}

_is_absolute_path :: proc(path: string) -> bool {
	vol := _volume_name_len(path)
	return vol < len(path) && _is_path_separator(path[vol])
}

_get_relative_path_handle_start :: proc(base, target: string) -> bool {
	return strings.equal_fold(base[:_volume_name_len(base)], target[:_volume_name_len(target)])
}

_get_common_path_len :: proc(base, target: string) -> int {
	i := 0
	end := min(len(base), len(target))
	for j in 0..=end {
		if j == end || _is_path_separator(base[j]) {
			if i < end && _is_path_separator(base[i]) && _is_path_separator(target[i]) {
				i += 1
			}
			if strings.equal_fold(base[i:j], target[i:j]) {
				i = j
			} else {
				break
			}
		}
	}
	return i
}

_split_path :: proc(path: string) -> (dir, file: string) {
	vol := _volume_name_len(path)
	i := len(path) - 1
	for i >= vol && !_is_path_separator(path[i]) {
		i -= 1
	}
	if i == vol {
		return path[:i+1], path[i+1:]
	} else if i > vol {
		return path[:i], path[i+1:]
	}
	return "", path
}

_volume_name_len :: proc(path: string) -> int {
	for c, i in transmute([]u8)path {
		if c == ':' {
			return i + 1
		}
		if _is_path_separator(c) {
			break
		}
	}
	return 0
}
