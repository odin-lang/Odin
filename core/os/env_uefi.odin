#+private
package os

import "base:runtime"

import "core:sys/uefi"

@(private="file")
g_env: map[string]string

@(private="file")
_uefi_get_env :: proc(key: string, allocator: runtime.Allocator) -> (value: string, found: bool, err: Error) {
	if key == "" {
		return
	}
	shell := _uefi_shell()
	if shell == nil {
		value, found = g_env[key]
		if !found {
			return
		}
		value = clone_string(value, allocator) or_return
		return value, true, nil
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	w := _uefi_utf16(key, temp_allocator) or_return
	result := shell.GetEnv(w)
	if result == nil {
		return
	}
	value = _uefi_utf8(_uefi_wstring(result), allocator) or_return
	return value, true, nil
}

@(require_results)
_lookup_env_alloc :: proc(key: string, allocator: runtime.Allocator) -> (value: string, found: bool) {
	err: Error
	value, found, err = _uefi_get_env(key, allocator)
	if err != nil {
		return "", false
	}
	return
}

_lookup_env_buf :: proc(buf: []u8, key: string) -> (value: string, error: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	v, found := _uefi_get_env(key, temp_allocator) or_return
	if !found {
		return "", .Env_Var_Not_Found
	}
	if len(v) > len(buf) {
		return "", .Buffer_Full
	}
	copy(buf, v)
	return string(buf[:len(v)]), nil
}

_lookup_env :: proc{_lookup_env_alloc, _lookup_env_buf}

_set_env :: proc(key, value: string) -> (err: Error) {
	if key == "" {
		return .Invalid_Path
	}
	shell := _uefi_shell()
	if shell == nil {
		cloned_value := clone_string(value, file_allocator()) or_return
		defer if err != nil {
			delete(cloned_value, file_allocator())
		}
		key_ptr, value_ptr, just_inserted := map_entry(&g_env, key) or_return
		if just_inserted {
			cloned_key, key_err := clone_string(key, file_allocator())
			if key_err != nil {
				delete_key(&g_env, key)
				return key_err
			}
			key_ptr^ = cloned_key
		} else {
			delete(value_ptr^, file_allocator())
		}
		value_ptr^ = cloned_value
		return
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	wkey   := _uefi_utf16(key, temp_allocator) or_return
	wvalue := _uefi_utf16(value, temp_allocator) or_return
	return _get_platform_error(shell.SetEnv(wkey, wvalue, true))
}

_unset_env :: proc(key: string) -> bool {
	shell := _uefi_shell()
	if shell == nil {
		k, v := delete_key(&g_env, key)
		delete(k, file_allocator())
		delete(v, file_allocator())
		return true
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	wkey, err := _uefi_utf16(key, temp_allocator)
	if err != nil {
		return false
	}
	empty := u16(0)
	return !uefi.is_error(shell.SetEnv(wkey, cstring16(&empty), true))
}

@(private="file")
_uefi_env_names :: proc(shell: ^uefi.EFI_SHELL_PROTOCOL, allocator: runtime.Allocator) -> (names: [dynamic]string, err: Error) {
	names.allocator = allocator
	list := shell.GetEnv(nil)
	if list == nil {
		return
	}
	p := cast([^]u16)list
	for p[0] != 0 {
		n := _uefi_wlen(p)
		append(&names, _uefi_utf8(p[:n], allocator) or_return) or_return
		p = p[n+1:]
	}
	return
}

_clear_env :: proc() {
	shell := _uefi_shell()
	if shell == nil {
		for k, v in g_env {
			delete(k, file_allocator())
			delete(v, file_allocator())
		}
		clear(&g_env)
		return
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	names, err := _uefi_env_names(shell, temp_allocator)
	if err != nil {
		return
	}
	for name in names {
		_unset_env(name)
	}
}

_environ :: proc(allocator: runtime.Allocator) -> (environ: []string, err: Error) {
	envs := make([dynamic]string, allocator) or_return
	defer if err != nil {
		for env in envs {
			delete(env, allocator)
		}
		delete(envs)
	}
	shell := _uefi_shell()
	if shell == nil {
		for k, v in g_env {
			append(&envs, concatenate({k, "=", v}, allocator) or_return) or_return
		}
		return envs[:], nil
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	names := _uefi_env_names(shell, temp_allocator) or_return
	for name in names {
		value, found := _uefi_get_env(name, temp_allocator) or_return
		if found {
			append(&envs, concatenate({name, "=", value}, allocator) or_return) or_return
		}
	}
	return envs[:], nil
}
