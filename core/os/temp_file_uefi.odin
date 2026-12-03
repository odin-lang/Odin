#+private
package os

import "base:runtime"

_temp_dir :: proc(allocator: runtime.Allocator) -> (string, runtime.Allocator_Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	for key in ([]string{"TMP", "TEMP"}) {
		if dir, found := _lookup_env_alloc(key, temp_allocator); found && dir != "" {
			absolute, err := _get_absolute_path(dir, allocator)
			if err == nil {
				return absolute, nil
			}
			if alloc_err, is_alloc := err.(runtime.Allocator_Error); is_alloc {
				return "", alloc_err
			}
		}
	}
	absolute, err := _get_absolute_path("\\tmp", allocator)
	if err != nil {
		if alloc_err, is_alloc := err.(runtime.Allocator_Error); is_alloc {
			return "", alloc_err
		}
		return "", nil
	}
	_mkdir(absolute, Permissions_Default_Directory)
	return absolute, nil
}
