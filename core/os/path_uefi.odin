#+private
package os

import "base:runtime"

import "core:strings"

_Path_Separator        :: '\\'
_Path_Separator_String :: "\\"
_Path_List_Separator   :: ';'

_is_path_separator :: proc(c: byte) -> bool {
	return c == '\\' || c == '/'
}

_mkdir :: proc(name: string, perm: Permissions) -> Error {
	return .Unsupported
}

_mkdir_all :: proc(path: string, perm: Permissions) -> Error {
	return .Unsupported
}

_Remove_All_Dir :: struct {}

_remove_all_root :: proc(path: string, _: runtime.Allocator) -> (parent: _Remove_All_Dir, name: []u8, err: Error) {
	err = .Unsupported
	return
}

_remove_all_open :: proc(parent: _Remove_All_Dir, name: []u8) -> (dir: _Remove_All_Dir, is_dir: bool, err: Error) {
	err = .Unsupported
	return
}

_remove_all_read :: proc(dir: _Remove_All_Dir, names: ^[dynamic]u8, entries: ^[dynamic]_Remove_All_Entry) -> Error {
	return .Unsupported
}

_remove_all_unlink :: proc(parent: _Remove_All_Dir, name: []u8, kind: _Remove_All_Kind) -> Error {
	return .Unsupported
}

_remove_all_close :: proc(dir: _Remove_All_Dir) {
}

_get_working_directory :: proc(allocator: runtime.Allocator) -> (dir: string, err: Error) {
	return "", .Unsupported
}

_set_working_directory :: proc(dir: string) -> (err: Error) {
	return .Unsupported
}

_get_executable_path :: proc(allocator: runtime.Allocator) -> (path: string, err: Error) {
	return "", .Unsupported
}

_get_absolute_path :: proc(path: string, allocator: runtime.Allocator) -> (absolute_path: string, err: Error) {
	return "", .Unsupported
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
