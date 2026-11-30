#+private
package os

import "base:runtime"

_lookup_env_alloc :: proc(key: string, allocator: runtime.Allocator) -> (value: string, found: bool) {
	return
}

_lookup_env_buf :: proc(buf: []u8, key: string) -> (value: string, error: Error) {
	return "", .Env_Var_Not_Found
}

_lookup_env :: proc{_lookup_env_alloc, _lookup_env_buf}

_set_env :: proc(key, value: string) -> (err: Error) {
	return .Unsupported
}

_unset_env :: proc(key: string) -> bool {
	return false
}

_clear_env :: proc() {
}

_environ :: proc(allocator: runtime.Allocator) -> (environ: []string, err: Error) {
	return
}
