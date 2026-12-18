package test_core_mem

import "core:mem"
import "core:mem/tlsf"
import "core:mem/virtual"
import "core:testing"
import "core:slice"

@test
test_tlsf_bitscan :: proc(t: ^testing.T) {
	Vector :: struct {
		op:  enum{ffs, fls, fls_uint},
		v:   union{u32, uint},
		exp: i32,
	}
	Tests := []Vector{
		{.ffs,      u32 (0x0000_0000_0000_0000), -1},
		{.ffs,      u32 (0x0000_0000_0000_0000), -1},
		{.fls,      u32 (0x0000_0000_0000_0000), -1},
		{.ffs,      u32 (0x0000_0000_0000_0001),  0},
		{.fls,      u32 (0x0000_0000_0000_0001),  0},
		{.ffs,      u32 (0x0000_0000_8000_0000), 31},
		{.ffs,      u32 (0x0000_0000_8000_8000), 15},
		{.fls,      u32 (0x0000_0000_8000_0008), 31},
		{.fls,      u32 (0x0000_0000_7FFF_FFFF), 30},
		{.fls_uint, uint(0x0000_0000_8000_0000), 31},
		{.fls_uint, uint(1) << (size_of(uint) * 4), size_of(uint) * 4},
		{.fls_uint, max(uint),                      size_of(uint) * 8 - 1},
	}

	for test in Tests {
		switch test.op {
		case .ffs:
			res := tlsf.ffs(test.v.?)
			testing.expectf(t, res == test.exp, "Expected tlsf.ffs(0x%08x) == %v, got %v", test.v, test.exp, res)
		case .fls:
			res := tlsf.fls(test.v.?)
			testing.expectf(t, res == test.exp, "Expected tlsf.fls(0x%08x) == %v, got %v", test.v, test.exp, res)
		case .fls_uint:
			res := tlsf.fls_uint(test.v.?)
			testing.expectf(t, res == test.exp, "Expected tlsf.fls_uint(0x%016x) == %v, got %v", test.v, test.exp, res)
		}
	}
}

@(test)
test_align_bumping_block_limit :: proc(t: ^testing.T) {
	a: virtual.Arena
	defer virtual.arena_destroy(&a)

	data, err := virtual.arena_alloc(&a, 4193371, 1)
	testing.expect_value(t, err, nil)
	testing.expect(t, len(data) == 4193371)

	data, err = virtual.arena_alloc(&a, 896, 64)
	testing.expect_value(t, err, nil)
	testing.expect(t, len(data) == 896)
}

@(test)
test_large_minimum_block_size :: proc(t: ^testing.T) {
	a: virtual.Arena
	defer virtual.arena_destroy(&a)

	init_err := virtual.arena_init_growing(&a, 16*mem.Megabyte)
	testing.expect_value(t, init_err, nil)

	align : uint = 4
	for _ in 0..<6 {
		data, err := virtual.arena_alloc(&a, 18874368, align)
		testing.expect_value(t, err, nil)
		testing.expect(t, len(data) == 18874368)
		testing.expect(t, uintptr(raw_data(data)) & uintptr(align-1) == 0)
		align *= 2
		virtual.arena_free_all(&a)
	}

	align = 4
	for _ in 0..<32 {
		data, err := virtual.arena_alloc(&a, 1048576, align)
		testing.expect_value(t, err, nil)
		testing.expect(t, len(data) == 1048576)
		testing.expect(t, uintptr(raw_data(data)) & uintptr(align-1) == 0)
	}
}

@(test)
test_virtual_arena_temp_end_without_block :: proc(t: ^testing.T) {
	for kind in ([?]virtual.Arena_Kind{.Growing, .Static}) {
		a: virtual.Arena
		a.kind               = kind
		a.minimum_block_size = 64*mem.Kilobyte if kind == .Growing else 1*mem.Megabyte
		defer virtual.arena_destroy(&a)

		temp  := virtual.arena_temp_begin(&a)
		first := []byte{}
		for i in 0..<3 {
			data, err := virtual.arena_alloc(&a, 40*mem.Kilobyte, 16)
			testing.expect_value(t, err, nil)
			mem.set(raw_data(data), 0xAA, len(data))
			if i == 0 {
				first = data
			}
		}
		virtual.arena_temp_end(temp)
		testing.expect_value(t, a.total_used, 0)
		testing.expect(t, a.curr_block.prev == nil, "the temp kept the blocks it chained")

		again, err := virtual.arena_alloc(&a, 40*mem.Kilobyte, 16)
		testing.expect_value(t, err, nil)
		testing.expect(t, raw_data(again) == raw_data(first), "the first block was not reused")
		testing.expect_value(t, count_byte(again, 0), len(again))
	}
}

@(test)
test_virtual_arena_static_reset_to_forward :: proc(t: ^testing.T) {
	a: virtual.Arena
	testing.expect_value(t, virtual.arena_init_static(&a, reserved=16*mem.Megabyte, commit_size=64*mem.Kilobyte), nil)
	defer virtual.arena_destroy(&a)

	POS :: 4*mem.Megabyte
	testing.expect(t, virtual.arena_static_reset_to(&a, POS))
	testing.expect_value(t, a.total_used, POS)
	testing.expect_value(t, count_byte(a.curr_block.base[:POS], 0), POS)

	data, err := virtual.arena_alloc(&a, 4096, 1)
	testing.expect_value(t, err, nil)
	testing.expect(t, raw_data(data) == a.curr_block.base[POS:], "the allocation is not at the new position")
	mem.set(raw_data(data), 0xAA, len(data))

	// Moving back zeroes what was used.
	testing.expect(t, virtual.arena_static_reset_to(&a, 0))
	testing.expect_value(t, count_byte(a.curr_block.base[:POS+4096], 0), POS+4096)
}

@(test)
test_virtual_arena_zero_alignment :: proc(t: ^testing.T) {
	a: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&a), nil)
	defer virtual.arena_destroy(&a)

	block := a.curr_block
	data, err := virtual.arena_alloc(&a, 64, 0)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(data), 64)
	testing.expect(t, a.curr_block == block, "an alignment of 0 chained a new block")
}

@(test)
tlsf_test_overlap_and_zero :: proc(t: ^testing.T) {
	default_allocator := context.allocator
	alloc: tlsf.Allocator
	defer tlsf.destroy(&alloc)

	NUM_ALLOCATIONS :: 1_000
	BACKING_SIZE    :: NUM_ALLOCATIONS * (1_000 + size_of(uintptr))

	if err := tlsf.init_from_allocator(&alloc, default_allocator, BACKING_SIZE); err != .None {
		testing.fail_now(t, "TLSF init error")
	}
	context.allocator = tlsf.allocator(&alloc)

	allocations := make([dynamic][]byte, 0, NUM_ALLOCATIONS, default_allocator)
	defer delete(allocations)

	err: mem.Allocator_Error
	s:   []byte

	for size := 1; err == .None && size <= NUM_ALLOCATIONS; size += 1 {
		s, err = make([]byte, size)
		append(&allocations, s)
	}

	slice.sort_by(allocations[:], proc(a, b: []byte) -> bool {
		return uintptr(raw_data(a)) < uintptr(raw_data((b)))
	})

	for i in 0..<len(allocations) - 1 {
		fail_if_allocations_overlap(t, allocations[i], allocations[i + 1])
		fail_if_not_zeroed(t, allocations[i])
	}
}

@(test)
tlsf_test_grow_pools :: proc(t: ^testing.T) {
	default_allocator := context.allocator
	alloc: tlsf.Allocator
	defer tlsf.destroy(&alloc)

	NUM_ALLOCATIONS    :: 10
	ALLOC_SIZE         :: mem.Megabyte
	BACKING_SIZE_INIT  := tlsf.estimate_pool_size(1, ALLOC_SIZE, 64)
	BACKING_SIZE_GROW  := tlsf.estimate_pool_size(1, ALLOC_SIZE, 64)

	allocations := make([dynamic][]byte, 0, NUM_ALLOCATIONS, default_allocator)
	defer delete(allocations)

	if err := tlsf.init_from_allocator(&alloc, default_allocator, BACKING_SIZE_INIT, BACKING_SIZE_GROW); err != .None {
		testing.fail_now(t, "TLSF init error")
	}
	context.allocator = tlsf.allocator(&alloc)

	for len(allocations) < NUM_ALLOCATIONS {
		s := make([]byte, ALLOC_SIZE) or_break
		testing.expect_value(t, len(s), ALLOC_SIZE)
		append(&allocations, s)
	}

	testing.expect_value(t, len(allocations), NUM_ALLOCATIONS)

	slice.sort_by(allocations[:], proc(a, b: []byte) -> bool {
		return uintptr(raw_data(a)) < uintptr(raw_data((b)))
	})

	for i in 0..<len(allocations) - 1 {
		fail_if_allocations_overlap(t, allocations[i], allocations[i + 1])
		fail_if_not_zeroed(t, allocations[i])
	}
}

@(test)
tlsf_test_free_all :: proc(t: ^testing.T) {
	default_allocator := context.allocator
	alloc: tlsf.Allocator
	defer tlsf.destroy(&alloc)

	NUM_ALLOCATIONS :: 10
	ALLOCATION_SIZE :: mem.Megabyte
	BACKING_SIZE    :: NUM_ALLOCATIONS * (ALLOCATION_SIZE + size_of(uintptr))

	if init_err := tlsf.init_from_allocator(&alloc, default_allocator, BACKING_SIZE); init_err != .None {
		testing.fail_now(t, "TLSF init error")
	}
	context.allocator = tlsf.allocator(&alloc)

	allocations: [2][dynamic][]byte
	allocations[0] = make([dynamic][]byte, 0, NUM_ALLOCATIONS, default_allocator) // After `init`
	allocations[1] = make([dynamic][]byte, 0, NUM_ALLOCATIONS, default_allocator) // After `free_all`
	defer {
		delete(allocations[0])
		delete(allocations[1])
	}

	for {
		s := make([]byte, ALLOCATION_SIZE) or_break
		append(&allocations[0], s)
	}
	testing.expect(t, len(allocations[0]) >= 10)

	free_all(tlsf.allocator(&alloc))

	for {
		s := make([]byte, ALLOCATION_SIZE) or_break
		append(&allocations[1], s)
	}
	testing.expect(t, len(allocations[1]) >= 10)

	for i in 0..<len(allocations[0]) {
		s0, s1 := allocations[0][i], allocations[1][i]
		assert(raw_data(s0) ==  raw_data((s1)))
		assert(len(s0)      ==  len((s1)))
	}
}

fail_if_not_zeroed :: proc(t: ^testing.T, a: []byte) {
	for b in a {
		if b != 0 {
			testing.fail_now(t, "Allocation wasn't zeroed")
		}
	}
}

fail_if_allocations_overlap :: proc(t: ^testing.T, a, b: []byte) {
	a, b := a, b

	a_start := uintptr(raw_data(a))
	a_end   := a_start + uintptr(len(a))
	b_start := uintptr(raw_data(b))
	b_end   := b_start + uintptr(len(b))

	if a_end >= b_end && b_end >= a_start {
		testing.fail_now(t, "Allocations overlapped")
	}
}


// This merely does a few simple operations to test basic sanity.
//
// A serious test of an allocator would require hooking it up to a benchmark or
// a large, complicated program in order to get all manner of usage patterns.
basic_sanity_test :: proc(t: ^testing.T, allocator: mem.Allocator, limit: int, loc := #caller_location) -> bool {
	context.allocator = allocator

	{
		a := make([dynamic]u8)
		for i in 0..<limit {
			append(&a, u8(i))
		}
		testing.expect_value(t, len(a), limit, loc) or_return
		for i in 0..<limit {
			testing.expect_value(t, a[i], u8(i), loc) or_return
		}
		delete(a)
	}

	{
		v := make([]u8, limit)
		testing.expect_value(t, len(v), limit, loc) or_return
		for i in 0..<limit {
			v[i] = u8(i)
			testing.expect_value(t, v[i], u8(i), loc) or_return
		}
		delete(v)
	}

	{
		for i in 0..<limit {
			v := make([]u8, 1)
			v[0] = u8(i)
			testing.expect_value(t, v[0], u8(i), loc) or_return
			delete(v)
		}
	}

	return true
}

@test
test_scratch :: proc(t: ^testing.T) {
	N :: 4096
	sa: mem.Scratch_Allocator
	mem.scratch_init(&sa, N)
	defer mem.scratch_destroy(&sa)
	basic_sanity_test(t, mem.scratch_allocator(&sa), N / 4)
	basic_sanity_test(t, mem.scratch_allocator(&sa), N / 4)
}

@test
test_stack :: proc(t: ^testing.T) {
	N :: 4096
	buf: [N]u8

	sa: mem.Stack
	mem.stack_init(&sa, buf[:])
	basic_sanity_test(t, mem.stack_allocator(&sa), N / 4)
	basic_sanity_test(t, mem.stack_allocator(&sa), N / 4)
}

@test
test_small_stack :: proc(t: ^testing.T) {
	N :: 4096
	buf: [N]u8

	ss: mem.Small_Stack
	mem.small_stack_init(&ss, buf[:])
	basic_sanity_test(t, mem.small_stack_allocator(&ss), N / 4)
	// The test cannot be run a second time on top of the last for a Small
	// Stack because the dynamic array inside will resize and leave a gap, thus
	// limiting the amount of space.
	basic_sanity_test(t, mem.small_stack_allocator(&ss), N / 8)
}

@test
test_dynamic_arena :: proc(t: ^testing.T) {
	da: mem.Dynamic_Arena
	mem.dynamic_arena_init(&da)
	defer mem.dynamic_arena_destroy(&da)
	basic_sanity_test(t, mem.dynamic_arena_allocator(&da), da.block_size / 4)
	basic_sanity_test(t, mem.dynamic_arena_allocator(&da), da.block_size / 4)
}

@test
test_buddy :: proc(t: ^testing.T) {
	N :: 8192
	buf: [N]u8

	base := &buf[0]
	address := mem.align_forward(base, size_of(mem.Buddy_Block))
	delta := uintptr(address) - uintptr(base)

	ba: mem.Buddy_Allocator

	mem.buddy_allocator_init(&ba, buf[delta:delta+N/2], size_of(mem.Buddy_Block))
	basic_sanity_test(t, mem.buddy_allocator(&ba), N / 16)
	basic_sanity_test(t, mem.buddy_allocator(&ba), N / 16)
}

@test
test_scratch_memory_reuse :: proc(t: ^testing.T) {
	SIZE :: 8192

	sa : mem.Scratch_Allocator

	// The scratch allocator should not use the backing allocator, since all
	// allocation sizes are less than SIZE.
	mem.scratch_init(&sa, SIZE)
	defer mem.scratch_destroy(&sa)

	a, a_err := mem.scratch_alloc_bytes(&sa, 4096)
	testing.expect(t, a_err == nil)

	b, b_err := mem.scratch_alloc_bytes(&sa, 2048)
	testing.expect(t, b_err == nil)

	// Will cause a memory reset, reusing the backing memory at offset 0.
	c, c_err := mem.scratch_alloc_bytes(&sa, 4096)
	testing.expect(t, c_err == nil)

	fail_if_allocations_overlap(t, a, b)
	testing.expect(t, raw_data(a) == raw_data(c), "Memory not reused")
	testing.expect(t, len(sa.leaked_allocations) == 0, "Backing allocator used")
}

@test
test_scratch_backing_allocator :: proc(t: ^testing.T) {
	SIZE :: 8192

	sa : mem.Scratch_Allocator
	mem.scratch_init(&sa, SIZE)
	defer mem.scratch_destroy(&sa)

	// Will be allocated in the scratch memory
	a, a_err := mem.scratch_alloc(&sa, 4096)
	testing.expect(t, a_err == nil)

	// Will be allocated by the backing allocator
	b, b_err := mem.scratch_alloc(&sa, 8193)
	testing.expect(t, b_err == nil)

	testing.expect(t, a == raw_data(sa.data))
	testing.expect(
		t,
		len(sa.leaked_allocations) == 1 && raw_data(sa.leaked_allocations[0]) == b,
		"Backing allocator not used",
	)
}

@test
test_rollback :: proc(t: ^testing.T) {
	N :: 4096
	buf: [N]u8

	rb: mem.Rollback_Stack
	mem.rollback_stack_init(&rb, buf[:])
	basic_sanity_test(t, mem.rollback_stack_allocator(&rb), N / 8)
	basic_sanity_test(t, mem.rollback_stack_allocator(&rb), N / 8)
}

@(test)
test_failing_allocator :: proc(t: ^testing.T) {
	fa: mem.Failing_Allocator
	mem.failing_allocator_init(&fa, context.allocator, fail_at = 1)
	allocator := mem.failing_allocator(&fa)

	a, a_err := mem.alloc_bytes(8, allocator = allocator)
	testing.expect_value(t, a_err, nil)
	b, b_err := mem.alloc_bytes(8, allocator = allocator)
	testing.expect_value(t, b_err, mem.Allocator_Error.Out_Of_Memory)
	testing.expect_value(t, len(b), 0)
	c, c_err := mem.alloc_bytes(8, allocator = allocator)
	testing.expect_value(t, c_err, nil)

	mem.free_bytes(a, allocator)
	mem.free_bytes(c, allocator)
	testing.expect_value(t, fa.count, 3)
}
