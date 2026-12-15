#+private
package os

import "base:runtime"
import "core:strings"

_CONFINE_MAX_LINKS :: 40

_Confine_Kind :: enum u8 {
	File,
	Dir,
	Link,
}

_confine_is_sep :: proc "contextless" (c: u8) -> bool {
	when ODIN_OS == .Windows || ODIN_OS == .UEFI {
		return c == '/' || c == '\\'
	} else {
		return c == '/'
	}
}

_confine_is_abs :: proc "contextless" (path: string) -> bool {
	if len(path) == 0 {
		return false
	}
	if _confine_is_sep(path[0]) {
		return true
	}
	when ODIN_OS == .Windows {
		if len(path) >= 2 && path[1] == ':' {
			return true
		}
	}
	return false
}

_confine_validate_input :: proc "contextless" (path: string) -> Error {
	if _confine_is_abs(path) {
		return .Permission_Denied
	}
	for i in 0 ..< len(path) {
		c := path[i]
		if c == 0 {
			return .Invalid_Path
		}
		when ODIN_OS == .Windows || ODIN_OS == .UEFI {
			if c == ':' {
				return .Invalid_Path
			}
		}
	}
	return nil
}

_confine_wants_dir :: proc "contextless" (path: string) -> bool {
	return len(path) > 0 && _confine_is_sep(path[len(path) - 1])
}

_confine_open_follows :: proc "contextless" (flags: File_Flags) -> bool {
	return flags & {.Create, .Excl} != {.Create, .Excl}
}

_confine_next_component :: proc "contextless" (todo: ^string) -> (comp: string, has_more: bool, ok: bool) {
	s := todo^
	for len(s) > 0 && _confine_is_sep(s[0]) {
		s = s[1:]
	}
	if len(s) == 0 {
		todo^ = ""
		return "", false, false
	}
	n := 0
	for n < len(s) && !_confine_is_sep(s[n]) {
		n += 1
	}
	comp = s[:n]
	rest := s[n:]
	for len(rest) > 0 && _confine_is_sep(rest[0]) {
		rest = rest[1:]
	}
	todo^ = rest
	return comp, len(rest) > 0, true
}

_confine_join_symlink :: proc(target, rest: string, allocator: runtime.Allocator) -> (string, runtime.Allocator_Error) {
	if len(rest) == 0 {
		return clone_string(target, allocator)
	}
	return strings.concatenate({target, "/", rest}, allocator)
}
