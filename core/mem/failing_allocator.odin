package mem

/*
The data for the failing allocator.
*/
Failing_Allocator :: struct {
	// Allocator that serves every request that does not fail.
	backing: Allocator,
	// Number of allocations and resizes seen so far, the failed one included.
	count:   int,
	// Index of the allocation or resize that fails, `-1` for none.
	fail_at: int,
}

/*
Initialize the failing allocator.

This procedure initializes the failing allocator `f` with `backing_allocator`
as the allocator that serves the requests. The allocation or resize with the
index `fail_at` fails; by default, none does.
*/
failing_allocator_init :: proc(f: ^Failing_Allocator, backing_allocator: Allocator, fail_at := -1) {
	f.backing = backing_allocator
	f.count = 0
	f.fail_at = fail_at
}

/*
Failing allocator.

The failing allocator passes every request to its backing allocator, except
the allocation or resize with the index `fail_at`, which fails with
`.Out_Of_Memory`. It is meant for testing the code paths that handle
allocation failures: set `fail_at` to `count` to fail the next request, or run
a test once for every index.
*/
@(require_results)
failing_allocator :: proc(f: ^Failing_Allocator) -> Allocator {
	return Allocator{
		procedure = failing_allocator_proc,
		data = f,
	}
}

failing_allocator_proc :: proc(
	allocator_data: rawptr,
	mode: Allocator_Mode,
	size: int,
	alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (result: []byte, err: Allocator_Error) {
	f := (^Failing_Allocator)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.count == f.fail_at {
			f.count += 1
			return nil, .Out_Of_Memory
		}
		f.count += 1
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}
