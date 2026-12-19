#+build uefi
#+private
package runtime

_heap_alloc :: proc "contextless" (size: int, zero_memory := true) -> rawptr {
	header: ^int
	if uefi_boot_services.allocate_pool(UEFI_LOADER_DATA, uint(size_of(int) + size), (^rawptr)(&header)) != 0 {
		return nil
	}
	header^ = size
	ptr := rawptr(([^]int)(header)[1:])
	if zero_memory {
		mem_zero(ptr, size)
	}
	return ptr
}

_heap_resize :: proc "contextless" (ptr: rawptr, new_size: int) -> rawptr {
	if new_size == 0 {
		_heap_free(ptr)
		return nil
	}
	if ptr == nil {
		return _heap_alloc(new_size, false)
	}
	new_ptr := _heap_alloc(new_size, false)
	if new_ptr != nil {
		mem_copy_non_overlapping(new_ptr, ptr, min(uefi_heap_header(ptr)^, new_size))
		_heap_free(ptr)
	}
	return new_ptr
}

_heap_free :: proc "contextless" (ptr: rawptr) {
	if ptr != nil {
		uefi_boot_services.free_pool(uefi_heap_header(ptr))
	}
}

@(private="file")
uefi_heap_header :: proc "contextless" (ptr: rawptr) -> ^int {
	return (^int)(uintptr(ptr) - size_of(int))
}
