package os

import "base:runtime"

when ODIN_OS == .Freestanding {
	heap_allocator_override: runtime.Allocator
}

/*
	Returns the default `heap_allocator` for this specific platform.
	On freestanding, returns `heap_allocator_override` if it is set; `core:os` allocates its
	`^File`s and temporary buffers from it.
*/
@(require_results)
heap_allocator :: proc() -> runtime.Allocator {
	when ODIN_OS == .Freestanding {
		if heap_allocator_override.procedure != nil {
			return heap_allocator_override
		}
	}
	return runtime.Allocator{
		procedure = heap_allocator_proc,
		data = nil,
	}
}


@(require_results)
heap_allocator_proc :: proc(allocator_data: rawptr, mode: runtime.Allocator_Mode,
                            size, alignment: int,
                            old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	return _heap_allocator_proc(allocator_data, mode, size, alignment, old_memory, old_size, loc)
}
