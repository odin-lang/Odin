#+feature dynamic-literals
#+feature using-stmt
package test_core_runtime

import "base:intrinsics"
import "core:mem"
import "core:mem/virtual"
import "base:runtime"
import "core:slice"
import "core:testing"
@(require) import "core:time"

// Tests that having space for the allocation, but not for the allocation and alignment
// is handled correctly.
@(test)
test_temp_allocator_alignment_boundary :: proc(t: ^testing.T) {
	arena: runtime.Arena
	context.allocator = runtime.arena_allocator(&arena)
	defer runtime.arena_destroy(&arena)

	_, _ = mem.alloc(int(runtime.DEFAULT_ARENA_GROWING_MINIMUM_BLOCK_SIZE)-120)
	_, err := mem.alloc(112, 32)
	testing.expect(t, err == nil)
}

// Tests that big allocations with big alignments are handled correctly.
@(test)
test_temp_allocator_big_alloc_and_alignment :: proc(t: ^testing.T) {
	arena: runtime.Arena
	context.allocator = runtime.arena_allocator(&arena)
	defer runtime.arena_destroy(&arena)

	mappy: map[[8]int]int
	err := reserve(&mappy, 50000)
	testing.expect(t, err == nil)
}

@(test)
test_align_bumping_block_limit :: proc(t: ^testing.T) {
	a: runtime.Arena
	a.minimum_block_size = 8*mem.Megabyte
	defer runtime.arena_destroy(&a)

	data, err := runtime.arena_alloc(&a, 4193371, 1)
	testing.expect_value(t, err, nil)
	testing.expect(t, len(data) == 4193371)

	data, err = runtime.arena_alloc(&a, 896, 64)
	testing.expect_value(t, err, nil)
	testing.expect(t, len(data) == 896)
}

@(test)
test_arena_temp_end_without_block :: proc(t: ^testing.T) {
	a: runtime.Arena
	a.minimum_block_size = 64*mem.Kilobyte
	defer runtime.arena_destroy(&a)

	temp  := runtime.arena_temp_begin(&a)
	first := []byte{}
	for i in 0..<3 {
		data, err := runtime.arena_alloc(&a, 40*mem.Kilobyte, 16)
		testing.expect_value(t, err, nil)
		mem.set(raw_data(data), 0xAA, len(data))
		if i == 0 {
			first = data
		}
	}
	runtime.arena_temp_end(temp)
	testing.expect_value(t, a.total_used, 0)
	testing.expect(t, a.curr_block.prev == nil, "the temp kept the blocks it chained")

	again, err := runtime.arena_alloc(&a, 40*mem.Kilobyte, 16)
	testing.expect_value(t, err, nil)
	testing.expect(t, raw_data(again) == raw_data(first), "the first block was not reused")
	testing.expect(t, slice.all_of(again, 0), "the reused memory is not zero")
}

@(test)
test_arena_temp_end_frees_later_blocks :: proc(t: ^testing.T) {
	a: runtime.Arena
	a.minimum_block_size = 64*mem.Kilobyte
	defer runtime.arena_destroy(&a)

	_, err := runtime.arena_alloc(&a, mem.Kilobyte, 16)
	testing.expect_value(t, err, nil)
	block := a.curr_block
	used  := a.total_used

	temp := runtime.arena_temp_begin(&a)
	for _ in 0..<3 {
		_, err = runtime.arena_alloc(&a, 40*mem.Kilobyte, 16)
		testing.expect_value(t, err, nil)
	}
	testing.expect(t, a.curr_block != block, "the allocations chained no block")
	runtime.arena_temp_end(temp)
	testing.expect(t, a.curr_block == block, "the temp kept the blocks it chained")
	testing.expect_value(t, a.total_used, used)
}

@(test)
test_arena_zero_alignment :: proc(t: ^testing.T) {
	a: runtime.Arena
	testing.expect_value(t, runtime.arena_init(&a, 64*mem.Kilobyte, runtime.default_allocator()), nil)
	defer runtime.arena_destroy(&a)

	block := a.curr_block
	data, err := runtime.arena_alloc(&a, 64, 0)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(data), 64)
	testing.expect(t, a.curr_block == block, "an alignment of 0 chained a new block")
}

@(test)
test_temp_allocator_returns_correct_size :: proc(t: ^testing.T) {
	arena: runtime.Arena
	context.allocator = runtime.arena_allocator(&arena)
	defer runtime.arena_destroy(&arena)

	bytes, err := mem.alloc_bytes(10, 16)
	testing.expect(t, err == nil)
	testing.expect(t, len(bytes) == 10)
}

when ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32 {
	@(test)
	test_wasm_allocator_out_of_memory :: proc(t: ^testing.T) {
		a := runtime.default_wasm_allocator()
		for size in ([?]int{-1, min(int), max(int)}) {
			data, err := runtime.mem_alloc(size, 16, a)
			testing.expectf(t, err == .Out_Of_Memory && data == nil, "alloc(%v) = %v bytes, %v", size, len(data), err)
		}

		data, err := runtime.mem_alloc(64, 16, a)
		testing.expect_value(t, err, nil)
		for size in ([?]int{-1, min(int)}) {
			grown, grow_err := runtime.mem_resize(raw_data(data), 64, size, 16, a)
			testing.expectf(t, grow_err == .Out_Of_Memory && grown == nil, "resize(64 -> %v) = %v bytes, %v", size, len(grown), grow_err)
		}
		runtime.mem_free(raw_data(data), a)
	}
}

@(test)
test_read_cycle_counter :: proc(t: ^testing.T) {
	start := intrinsics.read_cycle_counter()
	now   := start
	for _ in 0..<1_000_000 {
		now = intrinsics.read_cycle_counter()
		if now != start {
			break
		}
	}
	testing.expectf(t, now > start, "read_cycle_counter stayed at %v", start)

	when ODIN_OS == .WASI {
		tick_start  := time.tick_now()
		cycle_start := intrinsics.read_cycle_counter()
		time.sleep(20 * time.Millisecond)
		cycles := time.Duration(intrinsics.read_cycle_counter() - cycle_start)
		ticks  := time.tick_since(tick_start)
		testing.expectf(t, cycles >= 20 * time.Millisecond && abs(cycles - ticks) < 5 * time.Millisecond, "read_cycle_counter advanced %v over a %v sleep", cycles, ticks)

		hz, hz_ok := time.tsc_frequency()
		testing.expectf(t, hz_ok && hz == 1_000_000_000, "tsc_frequency returned %v, %v", hz, hz_ok)
	}
}

@(test)
test_overflow_mul_i128 :: proc(t: ^testing.T) {
	Case :: struct {
		a, b, product: i128,
		overflow:      bool,
	}
	cases := [?]Case{
		{0,                min(i128),     0,              false},
		{-1,               -1,            1,              false},
		{max(i128),        -1,            min(i128) + 1,  false},
		{min(i128),        1,             min(i128),      false},
		{min(i128),        -1,            min(i128),      true},
		{max(i128),        2,             -2,             true},
		{i128(1) << 63,    i128(1) << 63, i128(1) << 126, false},
		{i128(1) << 64,    i128(1) << 63, min(i128),      true},
		{-(i128(1) << 64), i128(1) << 63, min(i128),      false},
	}
	for c in cases {
		product, overflow := intrinsics.overflow_mul(c.a, c.b)
		testing.expectf(t, product == c.product && overflow == c.overflow, "overflow_mul(%v, %v) = %v, %v", c.a, c.b, product, overflow)
	}
}

@(test)
test_init_cap_map_dynarray :: proc(t: ^testing.T) {
	m1 := make(map[int]string)
	defer delete(m1)
	testing.expect(t, cap(m1) == 0)
	testing.expect(t, m1.allocator.procedure == context.allocator.procedure)

	ally := context.temp_allocator
	m2 := make(map[int]string, ally)
	defer delete(m2)
	testing.expect(t, cap(m2) == 0)
	testing.expect(t, m2.allocator.procedure == ally.procedure)

	d1 := make([dynamic]string)
	defer delete(d1)
	testing.expect(t, cap(d1) == 0)
	testing.expect(t, d1.allocator.procedure == context.allocator.procedure)

	d2 := make([dynamic]string, ally)
	defer delete(d2)
	testing.expect(t, cap(d2) == 0)
	testing.expect(t, d2.allocator.procedure == ally.procedure)
}

@(test)
test_map_get :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, m: map[$K]$V, loc := #caller_location) {
		for k, v in m {
			got_key, got_val, ok := runtime.map_get(m, k)
			testing.expect_value(t, got_key, k, loc = loc)
			testing.expect_value(t, got_val, v, loc = loc)
			testing.expect(t, ok, loc = loc)
		}
	}

	// small keys & values
	{
		m := map[int]int{
			1 = 10,
			2 = 20,
			3 = 30,
		}
		defer delete(m)
		check(t, m)
	}

	// small keys; 2 values per cell
	{
		m := map[int][3]int{
			1 = [3]int{10, 100, 1000},
			2 = [3]int{20, 200, 2000},
			3 = [3]int{30, 300, 3000},
		}
		defer delete(m)
		check(t, m)
	}

	// 2 keys per cell; small values
	{
		m := map[[3]int]int{
			[3]int{10, 100, 1000} = 1,
			[3]int{20, 200, 2000} = 2,
			[3]int{30, 300, 3000} = 3,
		}
		defer delete(m)
		check(t, m)
	}


	// small keys; 3 values per cell
	{
		val :: struct #packed {
			a, b: int,
			c:    i32,
		}
		m := map[int]val{
			1 = val{10, 100, 1000},
			2 = val{20, 200, 2000},
			3 = val{30, 300, 3000},
		}
		defer delete(m)
		check(t, m)
	}

	// 3 keys per cell; small values
	{
		key :: struct #packed {
			a, b: int,
			c:    i32,
		}
		m := map[key]int{
			key{10, 100, 1000} = 1,
			key{20, 200, 2000} = 2,
			key{30, 300, 3000} = 3,
		}
		defer delete(m)
		check(t, m)
	}

	// small keys; value bigger than a chacheline
	{
		m := map[int][9]i64{
			1 = [9]i64{10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000},
			2 = [9]i64{20, 200, 2000, 20000, 200000, 2000000, 20000000, 200000000, 2000000000},
			3 = [9]i64{30, 300, 3000, 30000, 300000, 3000000, 30000000, 300000000, 3000000000},
		}
		defer delete(m)
		check(t, m)
	}
	// keys bigger than a chacheline; small values
	{
		m := map[[9]i64]int{
			[9]i64{10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000} = 1,
			[9]i64{20, 200, 2000, 20000, 200000, 2000000, 20000000, 200000000, 2000000000} = 2,
			[9]i64{30, 300, 3000, 30000, 300000, 3000000, 30000000, 300000000, 3000000000} = 3,
		}
		defer delete(m)
		check(t, m)
	}
}

@(test)
test_soa_array_resize :: proc(t: ^testing.T) {

	V :: struct {x: int, y: u8}

	array := make(#soa[dynamic]V, 0, 2)
	defer delete(array)

	append(&array, V{1, 2}, V{3, 4})

	testing.expect_value(t, len(array), 2)
	testing.expect_value(t, array[0], V{1, 2})
	testing.expect_value(t, array[1], V{3, 4})

	resize(&array, 1)

	testing.expect_value(t, len(array), 1)
	testing.expect_value(t, array[0], V{1, 2})

	resize(&array, 2)

	testing.expect_value(t, len(array), 2)
	testing.expect_value(t, array[0], V{1, 2})
	testing.expect_value(t, array[1], V{0, 0})

	resize(&array, 0)
	resize(&array, 3)

	testing.expect_value(t, len(array), 3)
	testing.expect_value(t, array[0], V{0, 0})
	testing.expect_value(t, array[1], V{0, 0})
	testing.expect_value(t, array[2], V{0, 0})
}

// Power-of-two capacities would start every column at the same offset modulo 4 KiB
@(test)
test_soa_columns_staggered :: proc(t: ^testing.T) {
	V :: struct {a, b, c, d, e, f: f32}

	check :: proc(t: ^testing.T, columns: []uintptr, loc := #caller_location) {
		for i in 1..<len(columns) {
			for j in 0..<i {
				apart := (columns[i] - columns[j]) % 4096
				testing.expectf(t, apart >= 128 && apart <= 4096-128, "columns %d and %d start %d bytes apart, modulo 4 KiB", j, i, apart, loc=loc)
			}
		}
	}

	array := make(#soa[dynamic]V, 0, 4096)
	defer delete(array)
	check(t, ([^]uintptr)(&array)[:6])

	slice := make(#soa[]V, 1 << 16)
	defer delete(slice)
	check(t, ([^]uintptr)(&slice)[:6])
}

// Growing in place moves columns up and down, as the padding between them changes
@(test)
test_soa_reserve_in_place :: proc(t: ^testing.T) {
	V :: struct {a: u8, b: f64, c: u16, d: f32}
	N :: 3000

	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_static(&arena), nil)
	defer virtual.arena_destroy(&arena)

	array := make(#soa[dynamic]V, virtual.arena_allocator(&arena))
	for i in 0..<N {
		reserve(&array, len(array) + 1 + i%5)
		append(&array, V{u8(i), f64(i), u16(i), f32(i)})
	}
	resize(&array, N + 100)

	for i in 0..<N {
		if !testing.expect_value(t, array[i], V{u8(i), f64(i), u16(i), f32(i)}) {
			return
		}
	}
	for i in N..<N + 100 {
		if !testing.expect_value(t, array[i], V{}) {
			return
		}
	}
}

// Growing a few elements at a time grows the capacity as `append` does, not to the exact length
@(test)
test_grow_like_append :: proc(t: ^testing.T) {
	V :: struct {x: int, y: u8}

	soa: #soa[dynamic]V
	defer delete(soa)
	append_nothing_soa(&soa)
	testing.expect_value(t, cap(soa), 8)
	for len(soa) < 9 {
		inject_at_soa(&soa, len(soa), V{})
	}
	testing.expect_value(t, cap(soa), 24)

	array: [dynamic]V
	defer delete(array)
	append_nothing(&array)
	testing.expect_value(t, cap(array), 8)
	for len(array) < 9 {
		assign_at(&array, len(array), V{})
	}
	testing.expect_value(t, cap(array), 16)
}

when !testing.INLINE {
	// Through a pointer, indexing an #soa column is still bounds checked
	@(test)
	test_soa_column_index_through_slice_pointer :: proc(t: ^testing.T) {
		V :: struct {x, y: f32}
		fixed: #soa[4]V
		slice := fixed[:]
		p := &slice
		n := len(slice)
		testing.expect_assert(t, "4 is out of range 0..<4")
		_ = p.x[n]
	}

	@(test)
	test_soa_column_index_through_dynamic_pointer :: proc(t: ^testing.T) {
		V :: struct {x, y: f32}
		fixed: #soa[4]V
		array := runtime.into_dynamic_soa(fixed[:])
		p := &array
		n := len(array)
		testing.expect_assert(t, "0 is out of range 0..<0")
		_ = p.x[n]
	}

	// A field of `#soa[dynamic; N]T` is indexed within its length, not its capacity
	@(test)
	test_soa_fixed_capacity_field_index :: proc(t: ^testing.T) {
		V :: struct {x, y: f32}
		array := #soa[dynamic; 8]V{{1, 2}, {3, 4}}
		n := len(array)
		testing.expect_assert(t, "2 is out of range 0..<2")
		array.y[n] = 1
	}

	@(test)
	test_soa_fixed_capacity_field_slice :: proc(t: ^testing.T) {
		V :: struct {x, y: f32}
		array := #soa[dynamic; 8]V{{1, 2}, {3, 4}}
		testing.expect_value(t, len(array.x[:]), 2)
		hi := 3
		testing.expect_assert(t, "0:3 is out of range 0..<2")
		_ = array.x[0:hi]
	}

	// A field of an #soa slice is sliced within the slice's length
	@(test)
	test_soa_slice_field_slice :: proc(t: ^testing.T) {
		V :: struct {x, y: f32}
		fixed: #soa[4]V
		slice := fixed[:2]
		testing.expect_value(t, len(slice.x[0:2]), 2)
		hi := 3
		testing.expect_assert(t, "0:3 is out of range 0..<2")
		_ = slice.x[0:hi]
	}
}

// `copy` copies between #soa slices, and between a slice and an #soa slice, up to the shorter length
@(test)
test_copy_soa :: proc(t: ^testing.T) {
	V :: struct {
		a: f32,
		b: u8,
		c: f64,
	}

	aos := []V{{1, 2, 3}, {4, 5, 6}, {7, 8, 9}}
	soa := make(#soa[]V, 4)
	defer delete(soa)

	testing.expect_value(t, copy(soa, aos), 3)
	testing.expect_value(t, soa[2], V{7, 8, 9})
	testing.expect_value(t, soa[3], V{})

	back: [2]V
	testing.expect_value(t, copy(back[:], soa), 2)
	testing.expect_value(t, back, [2]V{{1, 2, 3}, {4, 5, 6}})

	other := make(#soa[]V, 2)
	defer delete(other)
	testing.expect_value(t, copy(other, soa[1:]), 2)
	testing.expect_value(t, other[0], V{4, 5, 6})
	testing.expect_value(t, other[1], V{7, 8, 9})

	// Overlapping #soa slices are copied as if through a temporary
	testing.expect_value(t, copy(soa[1:], soa[:3]), 3)
	testing.expect_value(t, soa[1], V{1, 2, 3})
	testing.expect_value(t, soa[3], V{7, 8, 9})

	lanes: #soa[dynamic; 4][3]f32
	resize(&lanes, 2)
	testing.expect_value(t, copy(lanes[:], [][3]f32{{1, 2, 3}, {4, 5, 6}, {7, 8, 9}}), 2)
	testing.expect_value(t, lanes[1], [3]f32{4, 5, 6})

	empty: #soa[]V
	testing.expect_value(t, copy(empty, aos), 0)
	testing.expect_value(t, copy(aos, empty), 0)
}

// `shrink` moves the elements of an #soa dynamic array into a layout for the smaller capacity
@(test)
test_shrink_soa :: proc(t: ^testing.T) {
	V :: struct {
		a: f32,
		b: u8,
		c: f64,
	}
	v :: proc(i: int) -> V {
		return {f32(i), u8(i), f64(i)}
	}
	expect_elements :: proc(t: ^testing.T, d: #soa[dynamic]V, loc := #caller_location) {
		for i in 0..<len(d) {
			if !testing.expect_value(t, d[i], v(i), loc=loc) {
				return
			}
		}
	}

	d: #soa[dynamic]V
	defer delete(d)
	for i in 0..<3000 {
		append(&d, v(i))
	}
	resize(&d, 1000)

	did_shrink, err := shrink(&d)
	testing.expect(t, did_shrink)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, cap(d), 1000)
	expect_elements(t, d)

	did_shrink, _ = shrink(&d, 2000)
	testing.expect(t, !did_shrink)

	did_shrink, _ = shrink(&d, 300)
	testing.expect(t, did_shrink)
	testing.expect_value(t, len(d), 300)
	testing.expect_value(t, cap(d), 300)
	expect_elements(t, d)

	append(&d, v(300))
	expect_elements(t, d)

	did_shrink, _ = shrink(&d, 0)
	testing.expect(t, did_shrink)
	testing.expect_value(t, cap(d), 0)
	append(&d, v(0))
	expect_elements(t, d)
}

// Resizes always move, and the memory left behind is overwritten
@(private="file")
moving_allocator_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> (bytes: []byte, err: runtime.Allocator_Error) {
	parent := (^runtime.Allocator)(data)^
	#partial switch mode {
	case .Resize, .Resize_Non_Zeroed:
		bytes = parent.procedure(parent.data, .Alloc, size, alignment, nil, 0, loc) or_return
		if old_memory != nil {
			mem.copy(raw_data(bytes), old_memory, min(size, old_size))
			mem.set(old_memory, 0xcd, old_size)
			parent.procedure(parent.data, .Free, 0, 0, old_memory, old_size, loc) or_return
		}
		return
	}
	return parent.procedure(parent.data, mode, size, alignment, old_memory, old_size, loc)
}

// The elements `append` and `inject_at` take may be a part of the array itself
@(test)
test_append_inject_from_itself :: proc(t: ^testing.T) {
	parent := context.allocator
	context.allocator = {moving_allocator_proc, &parent}

	d := make([dynamic]int, 0, 3)
	defer delete(d)
	append(&d, 1, 2, 3)
	append(&d, ..d[:])
	testing.expect_value(t, len(d), 6)
	testing.expect_value(t, d[5], 3)

	clear(&d)
	append(&d, 1, 2, 3, 4)
	inject_at(&d, 0, ..d[2:4])
	for v, i in ([?]int{3, 4, 1, 2, 3, 4}) {
		testing.expect_value(t, d[i], v)
	}

	shrink(&d)
	inject_at(&d, 1, ..d[:2])
	for v, i in ([?]int{3, 3, 4, 4, 1, 2, 3, 4}) {
		testing.expect_value(t, d[i], v)
	}

	f: [dynamic; 8]int
	append(&f, 1, 2, 3, 4)
	inject_at(&f, 1, ..f[2:4])
	for v, i in ([?]int{1, 3, 4, 2, 3, 4}) {
		testing.expect_value(t, f[i], v)
	}
}

// `append` and `inject_at` take the elements of an #soa slice, which may be a part of the array itself
@(test)
test_append_inject_soa_slice :: proc(t: ^testing.T) {
	V :: struct {
		a: f32,
		b: u8,
	}
	v :: proc(i: int) -> V {
		return {f32(i), u8(i)}
	}

	other := make(#soa[]V, 3)
	defer delete(other)
	for i in 0..<3 {
		other[i] = v(10 + i)
	}

	d := make(#soa[dynamic]V, 0, 3)
	defer delete(d)
	testing.expect_value(t, append(&d, other), 3)
	testing.expect_value(t, d[2], v(12))

	// Growing moves the array, and the elements being appended with it
	testing.expect_value(t, append(&d, d[:]), 3)
	testing.expect_value(t, len(d), 6)
	testing.expect_value(t, d[5], v(12))

	// [10 11 12 10 11 12] with [11 12 10] injected at 2, which it straddles
	testing.expect(t, inject_at(&d, 2, d[1:4]))
	want := [?]V{v(10), v(11), v(11), v(12), v(10), v(12), v(10), v(11), v(12)}
	for w, i in want {
		testing.expect_value(t, d[i], w)
	}

	c: #soa[dynamic; 4]V
	testing.expect_value(t, append(&c, other), 3)
	testing.expect_value(t, append(&c, c[:]), 1)
	testing.expect_value(t, c[3], v(10))
	testing.expect(t, !inject_at(&c, 0, other[:1]))

	resize(&c, 2)
	testing.expect(t, inject_at(&c, 0, c[1:2]))
	testing.expect_value(t, len(c), 3)
	testing.expect_value(t, c[0], v(11))
	testing.expect_value(t, c[1], v(10))
	testing.expect_value(t, c[2], v(11))
}

// Elements whose fields are all 4 or 8 bytes are copied in blocks, with the rest one at a time.
// With AVX2 a block is 8 elements of 5 or more 4-byte fields, or 4 of 3 or more 8-byte fields: the issue tests run this with `-microarch:native`.
// On arm64 with `-o:speed`, 3 or 4 fields use NEON's structured loads and stores.
// Some blocks read or write past the elements they copy, into elements which must exist.
// The slice copied from ends at an inaccessible page, and what lies past the slice copied to must stay as it is.
@(test)
test_copy_soa_blocks :: proc(t: ^testing.T) {
	// `n` elements ending where an inaccessible page starts
	guarded :: proc($E: typeid, n: int) -> (s: []E, region: []byte) {
		page := mem.PAGE_SIZE
		size := mem.align_forward_int(n*size_of(E), page)
		region, _ = virtual.reserve_and_commit(uint(size + page))
		virtual.protect(&region[size], uint(page), virtual.Protect_No_Access)
		s = ([^]E)(&region[size - n*size_of(E)])[:n]
		return
	}

	check :: proc(t: ^testing.T, $E: typeid, loc := #caller_location) {
		past: E
		for &b in ([^]u8)(&past)[:size_of(E)] {
			b = 0xab
		}

		for n in 0..=25 {
			n := n if n < 25 else 100

			aos, region := guarded(E, n)
			defer virtual.release(raw_data(region), len(region))
			for &b, i in slice.to_bytes(aos) {
				b = u8(i*7 + 3)
			}

			soa := make(#soa[]E, n+3)
			defer delete(soa)
			for i in n..<n+3 {
				soa[i] = past
			}
			testing.expect_value(t, copy(soa, aos), n, loc=loc)
			for i in 0..<n {
				if !testing.expect_value(t, soa[i], aos[i], loc=loc) {
					return
				}
			}
			for i in n..<n+3 {
				testing.expect_value(t, soa[i], past, loc=loc)
			}

			back := make([]E, n+3)
			defer delete(back)
			for i in n..<n+3 {
				back[i] = past
			}
			testing.expect_value(t, copy(back, soa[:n]), n, loc=loc)
			for i in 0..<n {
				if !testing.expect_value(t, back[i], aos[i], loc=loc) {
					return
				}
			}
			for i in n..<n+3 {
				testing.expect_value(t, back[i], past, loc=loc)
			}
		}
	}

	check(t, struct {a, b: u32})
	check(t, struct {a, b, c: f32})
	check(t, struct {a, b, c, d: i32})
	check(t, struct {a, b, c, d, e: u32})
	check(t, struct {a, b, c, d, e, f: f32})
	check(t, struct {a, b, c, d, e, f, g: u32})
	check(t, struct {a, b, c, d, e, f, g, h: u32})
	check(t, struct {a, b, c, d, e, f, g, h, i: u32})
	check(t, struct {a, b, c, d, e, f, g, h, i, j, k, l: u32})
	check(t, struct {a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q: u32})
	check(t, struct {a, b, c: f64})
	check(t, struct {a, b, c, d: u64})
	check(t, struct {a, b, c, d, e: u64})
	check(t, struct {a, b, c, d, e, f: u64})
	check(t, struct {a: f32, b: u8, c: f64})
	check(t, [3]f32)
	check(t, [2]u64)
	check(t, [4]u64)
}

// With optimizations `append` copies its elements in blocks, in column loops, or one at a time, depending on their fields and count
@(test)
test_append_soa_elems_by_count :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, $E: typeid, loc := #caller_location) {
		for n in ([?]int{1, 3, 4, 5, 7, 8, 9, 100}) {
			aos := make([]E, n)
			defer delete(aos)
			for &b, i in slice.to_bytes(aos) {
				b = u8(i*7 + 3)
			}

			d: #soa[dynamic]E
			defer delete(d)
			append(&d, E{}) // so the elements start at an offset
			testing.expect_value(t, append(&d, ..aos), n, loc=loc)
			testing.expect_value(t, len(d), n+1, loc=loc)
			testing.expect_value(t, d[0], E{}, loc=loc)
			for i in 0..<n {
				if !testing.expect_value(t, d[i+1], aos[i], loc=loc) {
					return
				}
			}
		}
	}

	Six      :: struct {a, b, c, d, e, f: f32}
	Wide     :: struct {a, b, c: f64}
	Mixed    :: struct {a: f32, b: u8, c: f64}
	Eighteen :: struct {a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r: u32}
	Odd      :: struct {a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p: u32, q: u64} // over 16 fields, not uniform

	check(t, Six)
	check(t, Wide)
	check(t, Mixed)
	check(t, Eighteen)
	check(t, Odd)
	check(t, [3]f32)
}

// `#soa[dynamic; N]T` holds its elements inline like `#soa[N]T`, with a length like `[dynamic; N]T`
@(test)
test_soa_fixed_capacity_dynamic_array :: proc(t: ^testing.T) {
	V :: struct {x: f32, y: u8}

	a: #soa[dynamic; 4]V
	testing.expect_value(t, len(a), 0)
	testing.expect_value(t, cap(a), 4)
	testing.expect_value(t, typeid_of(type_of(a.x)), typeid_of([]f32))

	testing.expect_value(t, append(&a, V{1, 1}), 1)
	testing.expect_value(t, append(&a, V{2, 2}, V{3, 3}, V{4, 4}, V{5, 5}), 3)
	testing.expect_value(t, append(&a, V{6, 6}), 0)
	testing.expect_value(t, len(a), 4)
	testing.expect_value(t, a[3], V{4, 4})

	testing.expect_value(t, pop(&a), V{4, 4})
	testing.expect_value(t, pop_front(&a), V{1, 1})
	testing.expect_value(t, len(a), 2)
	testing.expect_value(t, a[0], V{2, 2})

	testing.expect(t, inject_at(&a, 0, V{7, 7}))
	testing.expect(t, !inject_at(&a, 0, V{8, 8}, V{9, 9}))
	testing.expect_value(t, len(a), 3)
	testing.expect_value(t, a[0], V{7, 7})
	testing.expect_value(t, a[1], V{2, 2})

	ordered_remove(&a, 0)
	testing.expect_value(t, a[0], V{2, 2})
	testing.expect_value(t, a[1], V{3, 3})
	unordered_remove(&a, 0)
	testing.expect_value(t, len(a), 1)
	testing.expect_value(t, a[0], V{3, 3})

	resize(&a, 3)
	testing.expect_value(t, len(a), 3)
	testing.expect_value(t, a[2], V{})
	resize(&a, 10)
	testing.expect_value(t, len(a), 4)

	s := a[1:3]
	testing.expect_value(t, len(s), 2)
	s.x[0] = 2.5
	testing.expect_value(t, a.x[1], 2.5)

	sum: f32
	for v in a {
		sum += v.x
	}
	testing.expect_value(t, sum, 5.5)

	clear(&a)
	testing.expect_value(t, len(a), 0)

	x := f32(3)
	b := #soa[dynamic; 4]V{{1, 2}, {x, 4}}
	testing.expect_value(t, len(b), 2)
	testing.expect_value(t, b[0], V{1, 2})
	testing.expect_value(t, b[1], V{3, 4})

	c := #soa[dynamic; 4]V{2 = {5, 6}}
	testing.expect_value(t, len(c), 3)
	testing.expect_value(t, c[2], V{5, 6})

	total :: proc(a: ^#soa[dynamic; $N]$T) -> (int, f32) {
		sum: f32
		for v in a {
			sum += v.x
		}
		return N, sum
	}
	n, total_x := total(&b)
	testing.expect_value(t, n, 4)
	testing.expect_value(t, total_x, 4)
}

// Ranging over a field of `#soa[dynamic; N]T` stops at its length, as ranging over the array does
@(test)
test_soa_fixed_capacity_field_range :: proc(t: ^testing.T) {
	V :: struct {x: f32, y: u8}
	array := #soa[dynamic; 8]V{{1, 1}, {2, 2}, {3, 3}}

	count := 0
	for _ in array.x {
		count += 1
	}
	testing.expect_value(t, count, 3)

	last: f32
	#reverse for v in array.x {
		last = v
	}
	testing.expect_value(t, last, 1)

	p := &array
	for &v in p.y {
		v += 10
	}
	testing.expect_value(t, array.y[2], 13)

	count = 0
	#unroll(2) for _ in array.x {
		count += 1
	}
	testing.expect_value(t, count, 3)
}

@(test)
test_soa_make_len :: proc(t: ^testing.T) {

	array, err := make(#soa[dynamic][2]int, 2)
	defer delete(array)
	array[0] = [2]int{1, 2}
	array[1] = [2]int{3, 4}

	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(array), 2)
	testing.expect_value(t, cap(array), 2)

	testing.expect_value(t, array[0], [2]int{1, 2})
	testing.expect_value(t, array[1], [2]int{3, 4})
}

// storing an all-zero constant into a slice/dynamic #soa element
@(test)
test_soa_zero_elem_store :: proc(t: ^testing.T) {

	V :: struct {a: u8, b: u16, c: u32, d: u64, e: u128}
	one := V{1, 2, 3, 4, 5}

	array := make(#soa[dynamic]V, 0, 8)
	defer delete(array)
	for _ in 0 ..< 8 {
		append(&array, one)
	}

	array[2] = {}
	array[5] = V{0, 0, 0, 0, 0}

	s: #soa[]V = array[:]
	s[7] = V{}

	for i in 0 ..< 8 {
		expected := one if i != 2 && i != 5 && i != 7 else V{}
		testing.expect_value(t, array[i], expected)
	}
}


V_Padded :: struct {a: i32, b: f64, c: f32}
soa_padded_global := #soa[3]V_Padded{
	{a = 1, b = 1.0, c = 1.0},
	{a = 2, b = 2.0, c = 1.0},
	{a = 3, b = 3.0, c = 1.0},
}

// fixed #soa compound literals with a padded element struct
@(test)
test_soa_fixed_compound_literal :: proc(t: ^testing.T) {
	for i in 0 ..< 3 {
		testing.expect_value(t, soa_padded_global[i], V_Padded{i32(i + 1), f64(i + 1), 1.0})
	}

	local := #soa[3]V_Padded{
		{a = 1, b = 1.0, c = 1.0},
		{a = 2, b = 2.0, c = 1.0},
		{a = 3, b = 3.0, c = 1.0},
	}
	for i in 0 ..< 3 {
		testing.expect_value(t, local[i], V_Padded{i32(i + 1), f64(i + 1), 1.0})
	}

	sparse := #soa[4]V_Padded{
		0 ..= 1 = {a = 7, b = 7.0, c = 7.0},
		3 = {a = 9, b = 9.0, c = 9.0},
	}
	testing.expect_value(t, sparse[0], V_Padded{7, 7.0, 7.0})
	testing.expect_value(t, sparse[1], V_Padded{7, 7.0, 7.0})
	testing.expect_value(t, sparse[2], V_Padded{})
	testing.expect_value(t, sparse[3], V_Padded{9, 9.0, 9.0})
}

// swizzling an element of an #soa container with an array element type
@(test)
test_soa_array_elem_swizzle :: proc(t: ^testing.T) {

	ref := [4]u16{1, 2, 3, 4} // reference

	fixed: #soa[3][4]u16
	fixed.x[0], fixed.y[0], fixed.z[0], fixed.w[0] = 90, 91, 92, 93
	fixed.x[1], fixed.y[1], fixed.z[1], fixed.w[1] = 1, 2, 3, 4

	testing.expect_value(t, fixed[1].x, ref.x)
	testing.expect_value(t, fixed[1].xy, ref.xy)
	testing.expect_value(t, fixed[1].xyz, ref.xyz)
	testing.expect_value(t, fixed[1].xyzw, ref.xyzw)
	testing.expect_value(t, fixed[1].yx, ref.yx)   // permuted
	testing.expect_value(t, fixed[1].xx, ref.xx)   // repeated
	testing.expect_value(t, fixed[1].wzyx, ref.wzyx)

	// swizzle may repeat components and count can go > the array len
	testing.expect_value(t, swizzle(fixed[1], 0, 1), swizzle(ref, 0, 1))
	testing.expect_value(t, swizzle(fixed[1], 3, 0, 1), swizzle(ref, 3, 0, 1))
	testing.expect_value(t, swizzle(fixed[1], 0, 1, 0, 1, 0), swizzle(ref, 0, 1, 0, 1, 0))
	testing.expect_value(t, swizzle(fixed[1], 3, 3, 3, 3, 3, 3), swizzle(ref, 3, 3, 3, 3, 3, 3))

	// runtime element index
	i := 1
	testing.expect_value(t, fixed[i].xy, ref.xy)

	// scatter writes
	fixed[1].xy = [2]u16{10, 11}
	testing.expect_value(t, fixed.x[1], 10)
	testing.expect_value(t, fixed.y[1], 11)
	testing.expect_value(t, fixed.z[1], 3)
	// scatter writes permuted
	fixed[1].yx = [2]u16{20, 21}
	testing.expect_value(t, fixed.y[1], 20)
	testing.expect_value(t, fixed.x[1], 21)
	testing.expect_value(t, fixed.x[0], 90)
	testing.expect_value(t, fixed.w[0], 93)

	// dynamic and slice kinds
	dyn := make(#soa[dynamic][4]u16, 2)
	defer delete(dyn)
	dyn[0] = [4]u16{1, 2, 3, 4}
	dyn[1] = [4]u16{5, 6, 7, 8}

	testing.expect_value(t, dyn[0].xy, ref.xy)
	testing.expect_value(t, dyn[0].zx, ref.zx)
	dyn[1].xy = [2]u16{40, 41}
	testing.expect_value(t, dyn.x[1], 40)
	testing.expect_value(t, dyn.y[1], 41)
	testing.expect_value(t, dyn.x[0], 1)

	s := dyn[:]
	testing.expect_value(t, s[0].zw, ref.zw)
	s[0].zw = [2]u16{50, 51}
	testing.expect_value(t, dyn.z[0], 50)
	testing.expect_value(t, dyn.w[0], 51)

	// through #soa pointer
	p := &dyn[0]
	testing.expect_value(t, p^.x, u16(1))
	testing.expect_value(t, p^.xy, [2]u16{1, 2})
	
	// auto-deref through the #soa pointer
	testing.expect_value(t, p.x, u16(1))
	testing.expect_value(t, p.xy, [2]u16{1, 2})
	testing.expect_value(t, p.yx, [2]u16{2, 1})
	p.zw = [2]u16{60, 61}
	testing.expect_value(t, dyn.z[0], 60)
	testing.expect_value(t, dyn.w[0], 61)
	p.xy += [2]u16{1, 1}
	testing.expect_value(t, dyn.x[0], 2)
	testing.expect_value(t, dyn.y[0], 3)

	// read-modify-write
	fixed[1].xy += [2]u16{9, 10}
	testing.expect_value(t, fixed.x[1], 30)
	testing.expect_value(t, fixed.y[1], 30)
	// a repeated component keeps its last occurrence, like `fixed[1].xx = fixed[1].xx + {5, 100}`
	fixed[1].xx += [2]u16{5, 100}
	testing.expect_value(t, fixed.x[1], 130)
	fixed[1].xxy += [3]u16{1, 2, 3}
	testing.expect_value(t, fixed.x[1], 132)
	testing.expect_value(t, fixed.y[1], 33)

	// range over an element swizzle
	sum: u16
	for c in fixed[1].wz {
		sum += c
	}
	testing.expect_value(t, sum, u16(7))

	// shuffle
	fixed[1].xy = [2]u16{9, 10}
	fixed[1].xy = fixed[1].yx
	testing.expect_value(t, fixed[1].xy, [2]u16{10, 9})
}

// chained indexing of #soa container when element type is an array -> soa[i][j]
@(test)
test_soa_array_elem_chained_indexing :: proc(t: ^testing.T) {

	fixed: #soa[3][4]u16
	for i in 0 ..< 3 {
		fixed.x[i] = u16(i*10 + 0)
		fixed.y[i] = u16(i*10 + 1)
		fixed.z[i] = u16(i*10 + 2)
		fixed.w[i] = u16(i*10 + 3)
	}

	// const inner index
	testing.expect_value(t, fixed[1][0], 10)
	testing.expect_value(t, fixed[2][3], 23)

	// var inner index
	for i in 0 ..< 3 {
		tmp := fixed[i]
		for j in 0 ..< 4 {
			testing.expect_value(t, fixed[i][j], tmp[j])
			testing.expect_value(t, fixed[i][j], u16(i*10 + j))
		}
	}

	// index and the .x/y/z/w name must agree
	for i in 0 ..< 3 {
		testing.expect_value(t, fixed[i][0], fixed[i].x)
		testing.expect_value(t, fixed[i][3], fixed[i].w)
	}

	// dynamic + slice
	dyn := make(#soa[dynamic][4]u16, 2)
	defer delete(dyn)
	dyn[0] = [4]u16{10, 11, 12, 13}
	dyn[1] = [4]u16{20, 21, 22, 23}

	testing.expect_value(t, dyn[0][3], 13)
	testing.expect_value(t, dyn[1][0], 20)

	slice := dyn[:]
	testing.expect_value(t, slice[0][3], 13)
	testing.expect_value(t, slice[1][2], 22)

	for i in 0 ..< 2 {
		dyn_tmp := dyn[i]
		slice_tmp := slice[i]
		for j in 0 ..< 4 {
			testing.expect_value(t, dyn[i][j], dyn_tmp[j])
			testing.expect_value(t, slice[i][j], dyn_tmp[j])
			testing.expect_value(t, dyn[i][j], slice_tmp[j])
			testing.expect_value(t, slice[i][j], slice_tmp[j])
		}
	}

	// soa[i][j] must equal v[j] where v is the for-in looping variable
	// test fixed, dynamic and sliec
	for v, i in fixed {
		testing.expect_value(t, v[3], u16(i*10 + 3))
		for j in 0 ..< 4 {
			testing.expect_value(t, v[j], fixed[i][j])
		}
	}
	for &v, i in fixed {
		testing.expect_value(t, v[1], u16(i*10 + 1))
		j := 2
		testing.expect_value(t, v[j], u16(i*10 + j))
	}
	for v, i in dyn {
		for j in 0 ..< 4 {
			testing.expect_value(t, v[j], u16((i + 1)*10 + j))
		}
	}
	for &v, i in dyn {
		testing.expect_value(t, v[1], u16((i + 1)*10 + 1))
		j := 3
		testing.expect_value(t, v[j], u16((i + 1)*10 + j))
	}	
	for v, i in slice {
		testing.expect_value(t, v[2], slice[i][2])
	}
	for &v, i in slice {
		testing.expect_value(t, v[2], slice[i][2])
		j := 0
		testing.expect_value(t, v[j], u16((i + 1)*10 + j))
	}		

	// write access must work through the looping var
	fixed_scatter: #soa[2][4]u16
	for &v, i in fixed_scatter {
		v[0] = u16(i)
		for j in 1 ..< 4 {
			v[j] = u16(i*10 + j)
		}
		v[3] += 5
	}
	for i in 0 ..< 2 {
		testing.expect_value(t, fixed_scatter.x[i], u16(i))
		testing.expect_value(t, fixed_scatter.y[i], u16(i*10 + 1))
		testing.expect_value(t, fixed_scatter.z[i], u16(i*10 + 2))
		testing.expect_value(t, fixed_scatter.w[i], u16(i*10 + 3 + 5))
	}
	// for fixed soa you can get fancy and select a whole .x/y/z/w lane
	testing.expect_value(t, fixed_scatter.x, [2]u16{0, 1})
	testing.expect_value(t, fixed_scatter.y, [2]u16{1, 11})
	testing.expect_value(t, fixed_scatter.z, [2]u16{2, 12})
	testing.expect_value(t, fixed_scatter.w, [2]u16{3 + 5, 13 + 5})

	dyn_scatter := make(#soa[dynamic][4]u16, 2)
	defer delete(dyn_scatter)
	for &v, i in dyn_scatter {
		v[0] = u16(i + 1)
		for j in 1 ..< 4 {
			v[j] = u16((i + 1)*10 + j)
		}
		v[3] += 5
	}
	for i in 0 ..< 2 {
		testing.expect_value(t, dyn_scatter.x[i], u16(i + 1))
		testing.expect_value(t, dyn_scatter.y[i], u16((i + 1)*10 + 1))
		testing.expect_value(t, dyn_scatter.z[i], u16((i + 1)*10 + 2))
		testing.expect_value(t, dyn_scatter.w[i], u16((i + 1)*10 + 3 + 5))
	}

	slice_scatter := dyn_scatter[:]
	for &v in slice_scatter {
		v[1] += 100
	}
	testing.expect_value(t, dyn_scatter.y[0], 111)
	testing.expect_value(t, dyn_scatter.y[1], 121)
	testing.expect_value(t, dyn_scatter.x[0], 1)

	// soa[i][j] writes
	fixed_write: #soa[3][4]u16
	fixed_write[1][0] = 5
	k := 2
	fixed_write[1][k] = 6
	fixed_write[1][1] += 7
	fixed_write[1][0], fixed_write[1][3] = fixed_write[1][3], fixed_write[1][0]
	testing.expect_value(t, fixed_write.x, [3]u16{0, 0, 0})
	testing.expect_value(t, fixed_write.y, [3]u16{0, 7, 0})
	testing.expect_value(t, fixed_write.z, [3]u16{0, 6, 0})
	testing.expect_value(t, fixed_write.w, [3]u16{0, 5, 0})

	dyn_write := make(#soa[dynamic][4]u16, 2)
	defer delete(dyn_write)
	dyn_write[0][3] = 41
	dyn_write[1][k] = 42
	slice_write := dyn_write[:]
	slice_write[0][1] = 43
	slice_write[0][k] = 44
	testing.expect_value(t, dyn_write.w[0], 41)
	testing.expect_value(t, dyn_write.z[1], 42)
	testing.expect_value(t, dyn_write.y[0], 43)
	testing.expect_value(t, dyn_write.z[0], 44)
	testing.expect_value(t, dyn_write.x[0], 0)

	// a single component has a real address
	testing.expect_value(t, &fixed_write[1][2], &fixed_write.z[1])
	pw := &fixed_write[1][2]
	pw^ = 60
	testing.expect_value(t, fixed_write.z[1], 60)
	for j in 0 ..< 4 {
		p := &fixed_write[1][j]
		p^ = u16(70 + j)
	}
	testing.expect_value(t, fixed_write.x, [3]u16{0, 70, 0})
	testing.expect_value(t, fixed_write.y, [3]u16{0, 71, 0})
	testing.expect_value(t, fixed_write.z, [3]u16{0, 72, 0})
	testing.expect_value(t, fixed_write.w, [3]u16{0, 73, 0})

	for j in 0 ..< 4 {
		p := &dyn_write[0][j]
		p^ = u16(80 + j)
	}
	testing.expect_value(t, dyn_write.x[0], 80)
	testing.expect_value(t, dyn_write.w[0], 83)
	for j in 0 ..< 4 {
		p := &slice_write[1][j]
		p^ = u16(90 + j)
	}
	testing.expect_value(t, dyn_write.x[1], 90)
	testing.expect_value(t, dyn_write.w[1], 93)

	// through a pointer to the element
	ep := &fixed_write[1]
	k = 2
	testing.expect_value(t, ep[k], 72)
	testing.expect_value(t, ep[1], ep^[1])
	ep[0] = 100
	testing.expect_value(t, fixed_write.x[1], 100)
	ep[k] = 102
	testing.expect_value(t, fixed_write.z[1], 102)
	pe := &ep[3]
	pe^ = 103
	testing.expect_value(t, fixed_write.w[1], 103)

	eps := &slice_write[0]
	eps[1] = 143
	testing.expect_value(t, dyn_write.y[0], 143)
	epd := &dyn_write[1]
	testing.expect_value(t, epd[k], 92)
	epd[0] = 190
	testing.expect_value(t, dyn_write.x[1], 190)

	// multi dim array element type, only the outer index is scattered
	nested: #soa[2][3][2]u16
	nested[1].x = {1, 3}
	nested[1].z = {7, 11}
	testing.expect_value(t, nested[1][0][1], 3)
	testing.expect_value(t, nested[1][2][0], 7)	

	nested[1][0][1] = 8
	nested[1][2][0] = 9
	testing.expect_value(t, nested[1][0], [2]u16{1, 8})
	testing.expect_value(t, nested[1][2], [2]u16{9, 11})

	for j in 0 ..< 3 {
		nested[1][j][0] = u16(50 + j)
	}
	for j in 0 ..< 3 {
		testing.expect_value(t, nested[1][j][0], u16(50 + j))
	}
	testing.expect_value(t, nested.x[1][0], 50)
	testing.expect_value(t, nested.y[1][0], 51)
	testing.expect_value(t, nested.z[1][0], 52)
	testing.expect_value(t, nested[0][0], [2]u16{0, 0})

	pn := &nested[1]
	testing.expect_value(t, pn[0][0], 50)
	pn[0][1] = 60
	testing.expect_value(t, nested.x[1][1], 60)
}

// ranging over an element of array-element typed #soa,
// for v in soa[i], or for &v in soa[i]
@(test)
test_soa_array_elem_range :: proc(t: ^testing.T) {
	fixed: #soa[3][4]u16
	fixed[0] = [4]u16{90, 91, 92, 93}
	fixed[1] = [4]u16{10, 11, 12, 13}

	for v, j in fixed[1] {
		testing.expect_value(t, v, fixed[1][j])
	}

	#reverse for v, j in fixed[0] {
		testing.expect_value(t, v, fixed[0][j])
	}

	got: [4]u16
	i := 0
	for v in fixed[1] {
		got[i] = v
		i += 1
	}
	testing.expect_value(t, got, [4]u16{10, 11, 12, 13})

	// double loop
	sum : u16 = 0
	for e in fixed {
		for v in e {
			sum += v
		}
	}
	testing.expect_value(t, sum, 90 + 91 + 92 + 93 + 10 + 11 + 12 + 13)

	// through pointer to the container
	got = {}
	i = 0
	p := &fixed
	k := 1
	for v in p[k] {
		got[i] = v
		i += 1
	}
	testing.expect_value(t, got, [4]u16{10, 11, 12, 13})

	// slice
	slice := fixed[:]
	got = {}
	i = 0
	for v in slice[1] {
		got[i] = v
		i += 1
	}
	testing.expect_value(t, got, [4]u16{10, 11, 12, 13})

	// dynamic
	dyn: #soa[dynamic][4]u16
	defer delete(dyn)
	append_soa(&dyn, [4]u16{20, 21, 22, 23})
	append_soa(&dyn, [4]u16{30, 31, 32, 33})
	got = {}
	i = 0
	for v in dyn[1] {
		got[i] = v
		i += 1
	}
	testing.expect_value(t, got, [4]u16{30, 31, 32, 33})

	// multi dim array type
	nested: #soa[2][3][2]u16
	nested[1] = [3][2]u16{{1, 2}, {3, 4}, {5, 6}}
	flat: [6]u16
	n := 0
	for row in nested[1] {
		for v in row {
			flat[n] = v
			n += 1
		}
	}
	testing.expect_value(t, flat, [6]u16{1, 2, 3, 4, 5, 6})

	// a write during the loop is visible to later iterations
	// (same as normal arrays)
	live: #soa[2][4]u16
	live[0] = [4]u16{1, 2, 3, 4}
	seen: [4]u16
	for v, j in live[0] {
		if j == 0 {
			live.z[0] = 99
		}
		seen[j] = v
	}
	testing.expect_value(t, seen, [4]u16{1, 2, 99, 4})

	//////////////////////////
	// for &v in soa[i]
	//////////////////////////

	// fixed: #soa[3][4]u16
	fixed[1] = [4]u16{1, 2, 3, 4}
	for &v in fixed[1] {
		v *= 10
	}
	testing.expect_value(t, fixed[1], [4]u16{10, 20, 30, 40})
	testing.expect_value(t, fixed.x[1], 10)
	testing.expect_value(t, fixed.w[1], 40)

	fixed[1] = [4]u16{1, 2, 3, 4}
	for &v, j in fixed[1] {
		v += u16(j)
	}
	testing.expect_value(t, fixed[1], [4]u16{1, 3, 5, 7})

	fixed[1] = [4]u16{1, 2, 3, 4}
	#reverse for &v in fixed[1] {
		v *= 2
	}
	testing.expect_value(t, fixed[1], [4]u16{2, 4, 6, 8})

	// through pointer to the container
	fixed[1] = [4]u16{1, 2, 3, 4}
	k = 1
	p = &fixed
	for &v in p[k] {
		v += 100
	}
	testing.expect_value(t, fixed[1], [4]u16{101, 102, 103, 104})

	// slice
	fixed[1] = [4]u16{1, 2, 3, 4}
	slice = fixed[:]
	for &v in slice[1] {
		v *= 3
	}
	testing.expect_value(t, fixed[1], [4]u16{3, 6, 9, 12})

	// dynamic
	dyn[0] = [4]u16{1, 2, 3, 4}
	for &v in dyn[0] {
		v += 5
	}
	testing.expect_value(t, dyn[0], [4]u16{6, 7, 8, 9})

	// multi dim array type
	nested[0] = [2]u16{1, 2}
	nested[1] = [2]u16{5, 6}
	for &e in nested {
		for &v in e {
			v += 1
		}
	}
	testing.expect_value(t, nested[0], [2]u16{2, 3})
	testing.expect_value(t, nested[1], [2]u16{6, 7})

	//////////////////////////
	// through a pointer to the element
	// for v in ep^, or for v in ep
	//////////////////////////

	fixed[1] = [4]u16{1, 2, 3, 4}
	ep := &fixed[1]

	got = {}
	i = 0
	for v in ep^ {
		got[i] = v
		i += 1
	}
	testing.expect_value(t, got, [4]u16{1, 2, 3, 4})

	for &v, j in ep^ {
		v += u16(10 * (j + 1))
	}
	testing.expect_value(t, fixed[1], [4]u16{11, 22, 33, 44})

	// auto-deref
	fixed[1] = [4]u16{1, 2, 3, 4}
	got = {}
	i = 0
	for v in ep {
		got[i] = v
		i += 1
	}
	testing.expect_value(t, got, [4]u16{1, 2, 3, 4})

	for &v in ep {
		v *= 2
	}
	testing.expect_value(t, fixed[1], [4]u16{2, 4, 6, 8})

	// a [0]T element has no components; the loop must not run
	// (and the compiler must not crash :)
	c0: #soa[2][0]u16
	n = 0
	for v in c0[0] {
		_ = v
		n += 1
	}
	testing.expect_value(t, n, 0)
}

// "using" on an #soa for-in looping variable
@(test)
test_soa_for_in_using :: proc(t: ^testing.T) {
	S :: struct {
		a: int,
		b: int,
		c: int,
	}
	s: #soa[2]S = {{a = 1, b = 2, c = 3}, {a = 4, b = 5, c = 6}}

	sum := 0
	for v in s {
		using v
		sum += a + c
	}
	testing.expect_value(t, sum, 14)

	for &v in s {
		using v
		b += 10
	}
	testing.expect_value(t, s.b[0], 12)
	testing.expect_value(t, s.b[1], 15)
}

// &v in for-in over soa container
@(test)
test_soa_for_in_addr :: proc(t: ^testing.T) {
	S :: struct {
		a: int,
		b: int,
	}
	s: #soa[2]S = {{a = 1, b = 2}, {a = 3, b = 4}}

	for &v, i in s {
		p := &v
		testing.expect_value(t, p.a, s.a[i])
		p.b += 10 * (i + 1)
	}
	testing.expect_value(t, s.b[0], 12)
	testing.expect_value(t, s.b[1], 24)

	// &v is the same type as &s[i]
	q := &s[0]
	for &v in s {
		q = &v
	}

	// still valid
	testing.expect_value(t, q.a, 3)
	q.a = 30
	testing.expect_value(t, s.a[1], 30)

	// array element type
	arr: #soa[2][4]u16
	arr[1] = [4]u16{1, 2, 3, 4}
	for &v, i in arr {
		pv := &v
		if i == 1 {
			testing.expect_value(t, pv.x, u16(1))
			pv.y = 20
		}
	}
	testing.expect_value(t, arr.y[1], 20)
}

// field access through an #soa pointer when the field is reached via `using`
@(test)
test_soa_pointer_using_field :: proc(t: ^testing.T) {
	fixed: #soa[3]struct {
		using foo: struct {
			bar: int,
		},
	}
	fixed[1].bar = 2
	testing.expect_value(t, fixed.foo[1].bar, 2)

	p := &fixed[1]
	testing.expect_value(t, p.bar, 2)
	p.bar = 3
	testing.expect_value(t, fixed[1].bar, 3)
	testing.expect_value(t, p^.bar, 3)
	testing.expect_value(t, p.foo.bar, 3)

	// nested using
	nested: #soa[2]struct {
		using inner: struct {
			using mid: struct {
				x: int,
			},
			y: int,
		},
		z: int,
	}
	nested[0] = {x = 1, y = 2, z = 3}
	np := &nested[0]
	testing.expect_value(t, np.x, 1)
	testing.expect_value(t, np.y, 2)
	testing.expect_value(t, np.z, 3)
	np.x = 10
	np.y = 20
	np.z = 30
	testing.expect_value(t, nested.inner[0].mid.x, 10)
	testing.expect_value(t, nested.inner[0].y, 20)
	testing.expect_value(t, nested.z[0], 30)

	// slice / dynamic kinds use a different column representation
	dyn := make(#soa[dynamic]struct {
		using foo: struct {
			bar: int,
		},
	}, 2)
	defer delete(dyn)
	dp := &dyn[1]
	dp.bar = 7
	testing.expect_value(t, dyn[1].bar, 7)
	testing.expect_value(t, dyn.foo[1].bar, 7)
}

// `using` on an #soa pointer, as a field, a parameter and a statement
@(test)
test_soa_pointer_using :: proc(t: ^testing.T) {
	Base :: struct {
		id:  int,
		tag: u8,
	}
	Entity :: struct {
		translation: [3]f32,
		using base:  Base,
		velocity:    [1]f32,
	}
	Player :: struct {
		foo:          i32,
		using entity: #soa^#soa[dynamic]Entity,
	}
	Boss :: struct {
		using player: Player,
	}
	Fixed_Player :: struct {
		using entity: #soa^#soa[4]Entity,
	}

	entities: #soa[dynamic]Entity
	defer delete(entities)
	for i in 0..<3 {
		append_soa(&entities, Entity{base = {id = i}})
	}

	player := Player{foo = 3, entity = &entities[1]}
	player.velocity = 2
	player.translation.y = 9
	player.id += 100
	v := &player.translation
	v.z = 7
	pp := &player
	pp.tag = 99
	testing.expect_value(t, entities[1].velocity, [1]f32{2})
	testing.expect_value(t, entities[1].translation, [3]f32{0, 9, 7})
	testing.expect_value(t, entities[1].id, 101)
	testing.expect_value(t, entities[1].tag, 99)
	testing.expect_value(t, entities[0].velocity, [1]f32{0})
	testing.expect_value(t, entities[0].id, 0)

	boss := Boss{player = {entity = &entities[2]}}
	boss.velocity = 4
	testing.expect_value(t, entities[2].velocity, [1]f32{4})

	get_id :: proc(e: #soa^#soa[dynamic]Entity) -> int {
		return e.id
	}
	testing.expect_value(t, get_id(player), 101)
	testing.expect_value(t, get_id(boss), 2)

	step :: proc(using e: #soa^#soa[dynamic]Entity) {
		velocity = 5
		translation.x = 1
	}
	step(&entities[0])
	testing.expect_value(t, entities[0].velocity, [1]f32{5})
	testing.expect_value(t, entities[0].translation.x, 1)

	step_stmt :: proc(e: #soa^#soa[dynamic]Entity) {
		using e
		tag = 7
	}
	step_stmt(&entities[0])
	testing.expect_value(t, entities[0].tag, 7)

	fixed: #soa[4]Entity
	fp := Fixed_Player{entity = &fixed[3]}
	fp.velocity = 6
	testing.expect_value(t, fixed[3].velocity, [1]f32{6})
	testing.expect_value(t, fixed[2].velocity, [1]f32{0})
}

@(test)
test_soa_array_allocator_resize :: proc(t: ^testing.T) {

	arena: runtime.Arena
	context.allocator = runtime.arena_allocator(&arena)
	defer runtime.arena_destroy(&arena)

	// |1 3 _ 2 4 _|
	// |1 3 _ _ 2 4 _ _|

	array, err := make(#soa[dynamic][2]int, 2, 3)
	defer delete(array)
	array[0] = [2]int{1, 2}
	array[1] = [2]int{3, 4}

	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(array), 2)
	testing.expect_value(t, cap(array), 3)

	err = resize(&array, 4)

	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(array), 4)
	testing.expect_value(t, cap(array), 4)

	testing.expect_value(t, array[0], [2]int{1, 2})
	testing.expect_value(t, array[1], [2]int{3, 4})
	testing.expect_value(t, array[2], [2]int{0, 0})
	testing.expect_value(t, array[3], [2]int{0, 0})
}


@(test)
test_soa_array_allocator_resize_overlapping :: proc(t: ^testing.T) {

	arena: runtime.Arena
	context.allocator = runtime.arena_allocator(&arena)
	defer runtime.arena_destroy(&arena)

	// |1 4 2 5 3 6|
	// |1 4 _ _ 2 5 _ _ 3 6 _ _|

	array, err := make(#soa[dynamic][3]int, 2, 2)
	defer delete(array)
	array[0] = [3]int{1, 2, 3}
	array[1] = [3]int{4, 5, 6}

	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(array), 2)
	testing.expect_value(t, cap(array), 2)

	err = resize(&array, 4)

	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(array), 4)
	testing.expect_value(t, cap(array), 4)

	testing.expect_value(t, array[0], [3]int{1, 2, 3})
	testing.expect_value(t, array[1], [3]int{4, 5, 6})
	testing.expect_value(t, array[2], [3]int{0, 0, 0})
	testing.expect_value(t, array[3], [3]int{0, 0, 0})
}

@(test)
test_soa_array_inject_at_elem :: proc(t: ^testing.T) {

	V :: struct {a: u8, b: f32}

	array := make(#soa[dynamic]V, 0, 2)
	defer delete(array)

	append(&array, V{1, 1.5}, V{2, 2.5}, V{3, 3.5})

	expect_inject(t, &array, 0, {0, 0.5}, {{0, 0.5}, {1, 1.5}, {2, 2.5}, {3, 3.5}})
	expect_inject(t, &array, 2, {5, 5.5}, {{0, 0.5}, {1, 1.5}, {5, 5.5}, {2, 2.5}, {3, 3.5}})
	expect_inject(t, &array, 5, {9, 9.5}, {{0, 0.5}, {1, 1.5}, {5, 5.5}, {2, 2.5}, {3, 3.5}, {9, 9.5}})

	expect_inject :: proc(t: ^testing.T, arr: ^#soa[dynamic]V, index: int, arg: V, expected_slice: []V) {
		ok, err := inject_at_soa(arr, index, arg)
		testing.expectf(t, ok == true, "Injection of %v at index %d failed", arg, index)
		testing.expectf(t, err == nil, "Injection allocation of %v at index %d failed: %v", arg, index, err)
		equals := len(arr) == len(expected_slice)
		for e, i in expected_slice {
			if arr[i] != e {
				equals = false
				break
			}
		}
		testing.expectf(t, equals, "After injection of %v at index %d, expected array to be\n&%v, got\n%v", arg, index, expected_slice, arr)
	}
}

@(test)
test_soa_array_inject_at_elems :: proc(t: ^testing.T) {

	V :: struct {a: u8, b: f32}

	array := make(#soa[dynamic]V, 0, 2)
	defer delete(array)

	append(&array, V{1, 1.5}, V{2, 2.5}, V{3, 3.5})

	expect_inject(t, &array, 0, {{0, 0.5}}, {{0, 0.5}, {1, 1.5}, {2, 2.5}, {3, 3.5}})
	expect_inject(t, &array, 2, {{5, 5.5}, {6, 6.5}}, {{0, 0.5}, {1, 1.5}, {5, 5.5}, {6, 6.5}, {2, 2.5}, {3, 3.5}})
	expect_inject(t, &array, 6, {{9, 9.5}, {10, 10.5}}, {{0, 0.5}, {1, 1.5}, {5, 5.5}, {6, 6.5}, {2, 2.5}, {3, 3.5}, {9, 9.5}, {10, 10.5}})
	expect_inject(t, &array, 6, {}, {{0, 0.5}, {1, 1.5}, {5, 5.5}, {6, 6.5}, {2, 2.5}, {3, 3.5}, {9, 9.5}, {10, 10.5}})

	expect_inject :: proc(t: ^testing.T, arr: ^#soa[dynamic]V, index: int, args: []V, expected_slice: []V) {
		ok, err := inject_at_soa(arr, index, ..args)
		testing.expectf(t, ok == true, "Injection of %v at index %d failed", args, index)
		testing.expectf(t, err == nil, "Injection allocation of %v at index %d failed: %v", args, index, err)
		equals := len(arr) == len(expected_slice)
		for e, i in expected_slice {
			if arr[i] != e {
				equals = false
				break
			}
		}
		testing.expectf(t, equals, "After injection of %v at index %d, expected array to be\n&%v, got\n%v", args, index, expected_slice, arr)
	}
}

@(test)
test_memory_equal :: proc(t: ^testing.T) {
	data: [256]u8
	cmp: [256]u8

	slice.fill(data[:], 0xAA)
	slice.fill(cmp[:], 0xAA)

	for offset in 0..<len(data) {
		subdata := data[offset:]
		subcmp := cmp[offset:]
		for idx in 0..<len(subdata) {
			if !testing.expect_value(t, runtime.memory_equal(&subdata[0], &subcmp[0], len(subdata)), true) {
				return
			}

			subcmp[idx] = 0x55
			if !testing.expect_value(t, runtime.memory_equal(&subdata[0], &subcmp[0], len(subdata)), false) {
				return
			}
			subcmp[idx] = 0xAA
		}
	}
}

@(test)
test_memory_compare :: proc(t: ^testing.T) {
	data: [256]u8
	cmp: [256]u8

	for offset in 0..<len(data) {
		subdata := data[offset:]
		subcmp := cmp[offset:]
		for idx in 0..<len(subdata) {
			if !testing.expect_value(t, runtime.memory_compare(&subdata[0], &subcmp[0], len(subdata)), 0) {
				return
			}

			subdata[idx] = 0x7F
			subcmp[idx] = 0xFF
			if !testing.expect_value(t, runtime.memory_compare(&subdata[0], &subcmp[0], len(subdata)), -1) {
				return
			}

			subdata[idx] = 0xFF
			subcmp[idx] = 0x7F
			if !testing.expect_value(t, runtime.memory_compare(&subdata[0], &subcmp[0], len(subdata)), 1) {
				return
			}

			subdata[idx] = 0
			subcmp[idx] = 0
		}
	}
}

@(test)
test_memory_compare_empty :: proc(t: ^testing.T) {
	data: [1]u8

	testing.expect_value(t, runtime.memory_compare(nil, &data[0], 0), 0)
	testing.expect_value(t, runtime.memory_compare(&data[0], nil, 0), 0)
}

// The first differing byte decides, even when a later one differs the other way: in the same vector,
// the same eight-byte chunk, or the overlapping last chunk.
@(test)
test_memory_compare_first_difference :: proc(t: ^testing.T) {
	data: [128]u8
	cmp:  [128]u8

	for n in 1..=100 {
		for first in 0..<n {
			for later in first+1..<n {
				slice.fill(data[:n], 0x40)
				slice.fill(cmp[:n], 0x40)
				data[first], cmp[first] = 0x7F, 0x80
				data[later], cmp[later] = 0xFF, 0x00
				if !testing.expectf(t, runtime.memory_compare(&data[0], &cmp[0], n) == -1, "n = %d, first = %d, later = %d", n, first, later) ||
				   !testing.expectf(t, runtime.memory_compare(&cmp[0], &data[0], n) == +1, "n = %d, first = %d, later = %d", n, first, later) {
					return
				}
			}
		}
	}
}

// The first differing byte decides, whichever eight-byte chunk it falls in, and a string that is a prefix
// of the other comes first.
@(test)
test_string_cmp :: proc(t: ^testing.T) {
	reference :: proc(a, b: string) -> int {
		for i in 0..<min(len(a), len(b)) {
			if a[i] != b[i] {
				return -1 if a[i] < b[i] else +1
			}
		}
		return -1 if len(a) < len(b) else +1 if len(a) > len(b) else 0
	}

	data: [80]u8
	cmp:  [80]u8
	for i in 0..<len(data) {
		data[i] = u8(i*7 + 0x41)
		cmp[i]  = data[i]
	}
	for la in 0..=72 {
		for lb in max(la-2, 0)..=min(la+2, 72) {
			for diff in -1..<min(la, lb) {
				if diff >= 0 {
					cmp[diff] ~= 0x80
				}
				a, b := string(data[:la]), string(cmp[:lb])
				ok := testing.expectf(t, runtime.string_cmp(a, b) == reference(a, b), "len %d and %d, first difference %d", la, lb, diff) &&
				      testing.expectf(t, runtime.string_cmp(b, a) == reference(b, a), "len %d and %d, first difference %d", lb, la, diff)
				if diff >= 0 {
					cmp[diff] ~= 0x80
				}
				if !ok {
					return
				}
			}
		}
	}
}

// UTF-16 code units order by value. Each pair below orders the other way by little-endian bytes, low byte first.
@(test)
test_string16_cmp :: proc(t: ^testing.T) {
	reference :: proc(a, b: []u16) -> int {
		for i in 0..<min(len(a), len(b)) {
			if a[i] != b[i] {
				return -1 if a[i] < b[i] else +1
			}
		}
		return -1 if len(a) < len(b) else +1 if len(a) > len(b) else 0
	}
	pairs := [?][2]u16{{0x00FF, 0x0100}, {0x01FF, 0x0200}, {0x7FFF, 0x8000}, {0x0080, 0xD800}}

	data: [16]u16
	cmp:  [16]u16
	zdata: [17]u16
	zcmp:  [17]u16
	for i in 0..<len(data) {
		data[i] = u16(0x0041 + i)
		cmp[i]  = data[i]
	}
	for pair in pairs {
		for la in 0..=13 {
			for lb in max(la-1, 0)..=min(la+1, 13) {
				for diff in -1..<min(la, lb) {
					if diff >= 0 {
						data[diff], cmp[diff] = pair[0], pair[1]
					}
					a, b := string16(data[:la]), string16(cmp[:lb])
					want := reference(data[:la], cmp[:lb])
					copy(zdata[:], data[:la])
					copy(zcmp[:], cmp[:lb])
					zdata[la], zcmp[lb] = 0, 0
					za, zb := cstring16(&zdata[0]), cstring16(&zcmp[0])
					ok := testing.expectf(t, runtime.string16_cmp(a, b) == want, "string16 %x vs %x, len %d and %d, first difference %d", pair[0], pair[1], la, lb, diff) &&
					      testing.expectf(t, runtime.string16_cmp(b, a) == -want, "string16 reversed, %x vs %x, len %d and %d, first difference %d", pair[0], pair[1], la, lb, diff) &&
					      testing.expectf(t, runtime.cstring16_cmp(za, zb) == want, "cstring16 %x vs %x, len %d and %d, first difference %d", pair[0], pair[1], la, lb, diff) &&
					      testing.expectf(t, runtime.cstring16_cmp(zb, za) == -want, "cstring16 reversed, %x vs %x, len %d and %d, first difference %d", pair[0], pair[1], la, lb, diff)
					if diff >= 0 {
						data[diff] = u16(0x0041 + diff)
						cmp[diff]  = data[diff]
					}
					if !ok {
						return
					}
				}
			}
		}
	}
}

@(test)
test_memory_prefix_length :: proc(t: ^testing.T) {
	data: [256]u8
	cmp:  [256]u8

	for offset in 0..<64 {
		subdata := data[offset:]
		subcmp  := cmp[offset:]
		for n in 0..=100 {
			if !testing.expect_value(t, runtime.memory_prefix_length(&subdata[0], &subcmp[0], n), n) {
				return
			}
			for idx in 0..<n {
				subcmp[idx] = 0xFF
				if !testing.expect_value(t, runtime.memory_prefix_length(&subdata[0], &subcmp[0], n), idx) {
					return
				}
				subcmp[idx] = 0
			}
		}
	}
}

@(test)
test_memory_compare_zero :: proc(t: ^testing.T) {
	data: [256]u8

	for offset in 0..<len(data) {
		subdata := data[offset:]
		for idx in 0..<len(subdata) {
			if !testing.expect_value(t, runtime.memory_compare_zero(&subdata[0], len(subdata)), 0) {
				return
			}
			subdata[idx] = 0xFF
			if !testing.expect_value(t, runtime.memory_compare_zero(&subdata[0], len(subdata)), 1) {
				return
			}
			subdata[idx] = 0
		}
	}
}

// Runs identical append/inject/remove/pop sequences for a #soa[dynamic] array
// and an AoS [dynamic] reference, comparing all elements after each
// stage. Covers appends, injections, pops, unordered and ordered removes.
@(test)
test_soa_array_append_inject_remove :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, $E: typeid, mk: proc(i: int) -> E) {
		expect_same :: proc(t: ^testing.T, soa: #soa[dynamic]$T, model: [dynamic]T) {
			testing.expect_value(t, len(soa), len(model))
			for i in 0..<min(len(soa), len(model)) {
				testing.expect_value(t, soa[i], model[i])
			}
		}

		soa: #soa[dynamic]E
		defer delete(soa)
		ref: [dynamic]E
		defer delete(ref)

		// single appends
		for i in 0..<10 {
			n, err := append(&soa, mk(i))
			testing.expect_value(t, n, 1)
			testing.expect_value(t, err, nil)
			append(&ref, mk(i))
		}
		expect_same(t, soa, ref)

		// batch appends
		buf: [32]E
		for i in 0..<32 { buf[i] = mk(123 + i) }
		BATCH_LEN :: 5
		n, err := append(&soa, ..buf[:BATCH_LEN])
		testing.expect_value(t, n, BATCH_LEN)
		testing.expect_value(t, err, nil)
		append(&ref, ..buf[:BATCH_LEN])
		expect_same(t, soa, ref)

		n, err = append(&soa, ..buf[:])
		testing.expect_value(t, n, 32)
		testing.expect_value(t, err, nil)
		append(&ref, ..buf[:])
		expect_same(t, soa, ref)

		// single injections
		ok: bool
		ok, err = inject_at_soa(&soa, 0, mk(300))
		testing.expect(t, ok)
		testing.expect_value(t, err, nil)
		inject_at(&ref, 0, mk(300))
		expect_same(t, soa, ref)

		ok, err = inject_at_soa(&soa, len(soa)/2, mk(301))
		testing.expect(t, ok)
		testing.expect_value(t, err, nil)
		inject_at(&ref, len(ref)/2, mk(301))
		expect_same(t, soa, ref)

		// inject at the end
		ok, err = inject_at_soa(&soa, len(soa), mk(302))
		testing.expect(t, ok)
		testing.expect_value(t, err, nil)
		inject_at(&ref, len(ref), mk(302))
		expect_same(t, soa, ref)

		// batch injections
		ok, err = inject_at_soa(&soa, 3, ..buf[:BATCH_LEN])
		testing.expect(t, ok)
		testing.expect_value(t, err, nil)
		inject_at(&ref, 3, ..buf[:BATCH_LEN])
		expect_same(t, soa, ref)

		ok, err = inject_at_soa(&soa, len(soa), ..buf[:])
		testing.expect(t, ok)
		testing.expect_value(t, err, nil)
		inject_at(&ref, len(ref), ..buf[:])
		expect_same(t, soa, ref)

		// injecting nothing is a no-op
		ok, err = inject_at_soa(&soa, 4, ..buf[:0])
		testing.expect(t, ok)
		testing.expect_value(t, err, nil)
		inject_at(&ref, 4, ..buf[:0])
		expect_same(t, soa, ref)

		// single injection past the end: the gap [len, index) reads as zero
		// elements. Poison the spare capacity first (fresh heap pages are
		// already zero, which would hide a missing gap zero), then shrink back.
		for i in 0..<8 {
			n, err = append(&soa, mk(900 + i))
			testing.expect_value(t, n, 1)
			testing.expect_value(t, err, nil)
		}
		testing.expect_value(t, resize_soa(&soa, len(soa) - 8), nil)
		ok, err = inject_at_soa(&soa, len(soa) + 3, mk(500))
		testing.expect(t, ok)
		testing.expect_value(t, err, nil)
		inject_at(&ref, len(ref) + 3, mk(500))
		expect_same(t, soa, ref)

		// batch injection past the end (its gap slots reuse the poison above)
		ok, err = inject_at_soa(&soa, len(soa) + 2, ..buf[:BATCH_LEN])
		testing.expect(t, ok)
		testing.expect_value(t, err, nil)
		inject_at(&ref, len(ref) + 2, ..buf[:BATCH_LEN])
		expect_same(t, soa, ref)

		// unordered removes
		unordered_remove_soa(&soa, 20)
		unordered_remove(&ref, 20)
		unordered_remove_soa(&soa, 0)
		unordered_remove(&ref, 0)
		unordered_remove_soa(&soa, len(soa)-1)
		unordered_remove(&ref, len(ref)-1)
		expect_same(t, soa, ref)

		// ordered removes
		ordered_remove_soa(&soa, 17)
		ordered_remove(&ref, 17)
		ordered_remove_soa(&soa, 0)
		ordered_remove(&ref, 0)
		ordered_remove_soa(&soa, len(soa)-1)
		ordered_remove(&ref, len(ref)-1)
		expect_same(t, soa, ref)

		// interleaved removes, appends and injections
		for i in 0..<8 {
			unordered_remove_soa(&soa, i)
			unordered_remove(&ref, i)
			n, err = append(&soa, mk(200 + i))
			testing.expect_value(t, n, 1)
			testing.expect_value(t, err, nil)
			append(&ref, mk(200 + i))
			ok, err = inject_at_soa(&soa, i, mk(400 + i))
			testing.expect(t, ok)
			testing.expect_value(t, err, nil)
			inject_at(&ref, i, mk(400 + i))
		}
		expect_same(t, soa, ref)

		// remove till empty, then reuse
		for len(soa) > 0 {
			unordered_remove_soa(&soa, 0)
			unordered_remove(&ref, 0)
		}
		testing.expect_value(t, len(soa), 0)

		// inject into an empty array
		ok, err = inject_at_soa(&soa, 0, mk(998))
		testing.expect(t, ok)
		testing.expect_value(t, err, nil)
		inject_at(&ref, 0, mk(998))
		expect_same(t, soa, ref)

		// non-zero append
		n, err = non_zero_append(&soa, mk(42))
		testing.expect_value(t, n, 1)
		testing.expect_value(t, err, nil)
		non_zero_append(&ref, mk(42))
		expect_same(t, soa, ref)

		// interleave pops from both ends
		n, err = append(&soa, ..buf[:])
		testing.expect_value(t, n, 32)
		testing.expect_value(t, err, nil)
		append(&ref, ..buf[:])
		for _ in 0..<8 {
			testing.expect_value(t, pop_soa(&soa), pop(&ref))
			testing.expect_value(t, pop_front_soa(&soa), pop_front(&ref))
		}
		expect_same(t, soa, ref)

		// safe pops from both ends, down to empty
		popped: E
		for len(ref) > 0 {
			popped, ok = pop_safe_soa(&soa)
			testing.expect(t, ok)
			testing.expect_value(t, popped, pop(&ref))
			if len(ref) == 0 {
				break
			}
			popped, ok = pop_front_safe_soa(&soa)
			testing.expect(t, ok)
			testing.expect_value(t, popped, pop_front(&ref))
		}
		expect_same(t, soa, ref)
		testing.expect_value(t, len(soa), 0)

		// safe pops must report failure on an empty array
		_, ok = pop_safe_soa(&soa)
		testing.expect(t, !ok)
		_, ok = pop_front_safe_soa(&soa)
		testing.expect(t, !ok)

		// test procedure groups resolution for the builtin names
		for i in 0..<10 {
			append(&soa, mk(700 + i))
			append(&ref, mk(700 + i))
		}
		ok, err = inject_at(&soa, 3, mk(800))
		testing.expect(t, ok)
		testing.expect_value(t, err, nil)
		inject_at(&ref, 3, mk(800))
		expect_same(t, soa, ref)

		ok, err = inject_at(&soa, 2, ..buf[:BATCH_LEN])
		testing.expect(t, ok)
		testing.expect_value(t, err, nil)
		inject_at(&ref, 2, ..buf[:BATCH_LEN])
		expect_same(t, soa, ref)

		ordered_remove(&soa, 4)
		ordered_remove(&ref, 4)
		unordered_remove(&soa, 1)
		unordered_remove(&ref, 1)
		expect_same(t, soa, ref)

		testing.expect_value(t, pop(&soa), pop(&ref))
		testing.expect_value(t, pop_front(&soa), pop_front(&ref))
		expect_same(t, soa, ref)

		popped, ok = pop_safe(&soa)
		testing.expect(t, ok)
		testing.expect_value(t, popped, pop(&ref))
		popped, ok = pop_front_safe(&soa)
		testing.expect(t, ok)
		testing.expect_value(t, popped, pop_front(&ref))
		expect_same(t, soa, ref)
	}

	// mixed field widths + padding
	Padded :: struct { a: u8, b: u64, c: u16 }
	check(t, Padded, proc(i: int) -> Padded { return {u8(i*3), u64(i)*257 + 7, u16(i*5 + 1)} })
	// array element type
	check(t, [4]u16, proc(i: int) -> [4]u16 { return {u16(i), u16(i + 1), u16(i*3), u16(i*7)} })
	// eight fields at varying widths, no two neighbouring fields share a stride
	Eight :: struct { a: u8, b: u16, c: u32, d: u64, e: i8, f: i16, g: f32, h: f64 }
	check(t, Eight, proc(i: int) -> Eight {
		return {
			u8(i), u16(i*3 + 1), u32(i)*5 + 2, u64(i)*7 + 3,
			i8(i >> 1), i16(i*11 + 4), f32(i)*1.5, f64(i)*2.25,
		}
	})
	// #packed struct with > 16 fields, field offsets diverging from default
	// layout (u8/u64 alternate, align_of == 1), and the field count takes
	// the type-erased batch appends compile time branch.
	Packed17 :: struct #packed {
		f0: u8, f1: u64, f2: u8, f3: u64, f4: u8, f5: u64, f6: u8, f7: u64,
		f8: u8, f9: u64, f10: u8, f11: u64, f12: u8, f13: u64, f14: u8, f15: u64,
		f16: u8,
	}
	check(t, Packed17, proc(i: int) -> Packed17 {
		return {
			u8(i), u64(i)*3 + 1, u8(i >> 1), u64(i)*5 + 2, u8(i >> 2), u64(i)*7 + 3, u8(i >> 3), u64(i)*11 + 4,
			u8(i >> 4), u64(i)*13 + 5, u8(i >> 5), u64(i)*17 + 6, u8(i >> 6), u64(i)*19 + 7, u8(i >> 7), u64(i)*23 + 8,
			u8(i*3),
		}
	})
}

@(test)
test_non_zero_make :: proc(t: ^testing.T) {
	// counts allocation requests by mode and serves .Alloc_Non_Zeroed ones
	// filled with a pattern, so that the test can see whether the returned
	// memory was left untouched
	Counting_Allocator :: struct {
		base:       runtime.Allocator,
		zeroed:     int, // .Alloc requests seen
		non_zeroed: int, // .Alloc_Non_Zeroed requests seen
	}
	counting_allocator_proc :: proc(allocator_data: rawptr, mode: runtime.Allocator_Mode,
	                                size, alignment: int,
	                                old_memory: rawptr, old_size: int,
	                                loc := #caller_location) -> (data: []byte, err: runtime.Allocator_Error) {
		c := (^Counting_Allocator)(allocator_data)
		data, err = c.base.procedure(c.base.data, mode, size, alignment, old_memory, old_size, loc)
		#partial switch mode {
		case .Alloc:
			c.zeroed += 1
		case .Alloc_Non_Zeroed:
			c.non_zeroed += 1
			if err == nil {
				for &b in data {
					b = 0xAA
				}
			}
		}
		return
	}

	c := Counting_Allocator{base = context.allocator}
	allocator := runtime.Allocator{procedure = counting_allocator_proc, data = &c}

	s := non_zero_make([]u8, 7, allocator)
	defer delete(s, allocator)
	testing.expect_value(t, len(s), 7)
	testing.expect_value(t, s[6], 0xAA)
	testing.expect_value(t, c.non_zeroed, 1)

	d1 := non_zero_make([dynamic]u8, 3, allocator)
	defer delete(d1)
	testing.expect_value(t, len(d1), 3)
	testing.expect_value(t, cap(d1), 3)
	testing.expect_value(t, d1[2], 0xAA)
	testing.expect(t, d1.allocator.procedure == allocator.procedure)
	testing.expect_value(t, c.non_zeroed, 2)

	d2 := non_zero_make([dynamic]u8, 3, 10, allocator)
	defer delete(d2)
	testing.expect_value(t, len(d2), 3)
	testing.expect_value(t, cap(d2), 10)
	testing.expect_value(t, d2[2], 0xAA)
	testing.expect_value(t, raw_data(d2)[9], 0xAA) // the spare capacity is not zeroed either
	testing.expect_value(t, c.non_zeroed, 3)

	mp := non_zero_make([^]u8, 5, allocator)
	defer free(mp, allocator)
	testing.expect(t, mp != nil)
	testing.expect_value(t, mp[4], 0xAA)
	testing.expect_value(t, c.non_zeroed, 4)

	// a zero-len allocation doesn't reach the allocator
	e := non_zero_make([]u8, 0, allocator)
	testing.expect_value(t, len(e), 0)
	testing.expect_value(t, c.non_zeroed, 4)
	testing.expect_value(t, c.zeroed, 0)

	// make still asks for zeroed memory
	z1 := make([]u8, 7, allocator)
	defer delete(z1, allocator)
	z2 := make([dynamic]u8, 3, 10, allocator)
	defer delete(z2)
	z3 := make([^]u8, 5, allocator)
	defer free(z3, allocator)
	z4 := make_aligned([]u8, 7, 16, allocator)
	defer delete(z4, allocator)
	testing.expect_value(t, c.zeroed, 4)
	testing.expect_value(t, c.non_zeroed, 4)
	testing.expect_value(t, z1[6], 0)
	testing.expect_value(t, z2[2], 0)
	testing.expect_value(t, z3[4], 0)
	testing.expect_value(t, z4[6], 0)
}

@(test)
test_cstring_len :: proc(t: ^testing.T) {
	testing.expect_value(t, runtime.cstring_len(nil), 0)

	buf: [512]byte
	for offset in 0..<64 {
		for n in 0..<300 {
			slice.fill(buf[:], 'x')
			buf[offset+n] = 0

			got := runtime.cstring_len(cstring(&buf[offset]))
			if !testing.expectf(t, got == n, "offset %d, length %d: got %d", offset, n, got) {
				return
			}
		}
	}
}

// Two pages with only the first committed. Reading past it faults, except on wasm, where nothing
// is protected and an overread goes unnoticed.
@(private="file", require_results)
guarded_pages :: proc(t: ^testing.T) -> (data: []byte, ok: bool) {
	page := uint(mem.PAGE_SIZE)
	err: runtime.Allocator_Error
	data, err = virtual.reserve(2*page)
	if !testing.expect_value(t, err, nil) || len(data) == 0 {
		return
	}
	ok = testing.expect_value(t, virtual.commit(raw_data(data), page), nil)
	return
}

// The NUL is the last byte before a page that is reserved but not committed.
@(test)
test_cstring_len_at_end_of_page :: proc(t: ^testing.T) {
	data, ok := guarded_pages(t)
	defer virtual.release(raw_data(data), uint(len(data)))
	if !ok {
		return
	}

	page := uint(mem.PAGE_SIZE)
	for n in 0..<300 {
		slice.fill(data[:page], 'x')
		data[page-1] = 0

		got := runtime.cstring_len(cstring(&data[page-1-uint(n)]))
		if !testing.expectf(t, got == n, "length %d: got %d", n, got) {
			return
		}
	}
}

@(private="file")
cstring_fill :: proc(buf: []byte, n: int) {
	for i in 0..<n {
		buf[i] = byte(1 + i*37%255)
	}
	buf[n] = 0
}

@(private="file", require_results)
cstring_check_cmp :: proc(t: ^testing.T, a, b: []byte) -> bool {
	@(require_results)
	reference :: proc(a, b: []byte) -> int {
		for i := 0; /**/; i += 1 {
			switch {
			case a[i] < b[i]: return -1
			case a[i] > b[i]: return +1
			case a[i] == 0:   return 0
			}
		}
	}

	want := reference(a, b)
	x    := cstring(raw_data(a))
	y    := cstring(raw_data(b))
	return testing.expectf(t, runtime.cstring_cmp(x, y) == want,  "cstring_cmp(%q, %q) should be %d", x, y, want)  &&
	       testing.expectf(t, runtime.cstring_cmp(y, x) == -want, "cstring_cmp(%q, %q) should be %d", y, x, -want) &&
	       testing.expectf(t, (x == y) == (want == 0),             "%q == %q should be %v", x, y, want == 0)        &&
	       testing.expectf(t, (x < y) == (want < 0),               "%q < %q should be %v", x, y, want < 0)
}

@(test)
test_cstring_cmp :: proc(t: ^testing.T) {
	testing.expect_value(t, runtime.cstring_cmp(nil, nil), 0)
	testing.expect_value(t, runtime.cstring_cmp(nil, ""), -1)
	testing.expect_value(t, runtime.cstring_cmp("", nil), +1)
	testing.expect(t, runtime.cstring_eq(nil, nil))
	testing.expect(t, !runtime.cstring_eq(nil, ""))

	long_lengths := [?]int{100, 255, 256, 300}
	buf_a: [512]byte
	buf_b: [512]byte
	loop: for a_offset in 0..<32 {
		for b_offset in 0..<32 {
			for i in 0..<70+len(long_lengths) {
				n := i
				if i >= 70 {
					n = long_lengths[i-70]
				}

				a := buf_a[a_offset:]
				b := buf_b[b_offset:]
				cstring_fill(a, n)
				cstring_fill(b, n)
				cstring_check_cmp(t, a, b) or_break loop

				if n > 0 {
					for k in ([?]int{0, n/2, n-1}) {
						old := b[k]
						b[k] = old+1 if old < 255 else 1
						cstring_check_cmp(t, a, b) or_break loop
						b[k] = old-1 if old > 1 else 255
						cstring_check_cmp(t, a, b) or_break loop
						b[k] = old
					}
				}

				b[n], b[n+1] = 'x', 0
				cstring_check_cmp(t, a, b) or_break loop
				b[n] = 0
			}
		}
	}
}

// One string ends with the last byte before a page that is reserved but not committed.
@(test)
test_cstring_cmp_at_end_of_page :: proc(t: ^testing.T) {
	data_a, ok_a := guarded_pages(t)
	data_b, ok_b := guarded_pages(t)
	defer virtual.release(raw_data(data_a), uint(len(data_a)))
	defer virtual.release(raw_data(data_b), uint(len(data_b)))
	if !ok_a || !ok_b {
		return
	}

	page := uint(mem.PAGE_SIZE)
	other: [512]byte
	loop: for n in 0..<300 {
		a := data_a[page-1-uint(n):]
		cstring_fill(a, n)

		for offset in 0..<32 {
			b := other[offset:]
			cstring_fill(b, n)
			cstring_check_cmp(t, a, b) or_break loop

			b[n], b[n+1] = 'x', 0
			cstring_check_cmp(t, a, b) or_break loop
		}

		b := data_b[page-1-uint(n):]
		cstring_fill(b, n)
		cstring_check_cmp(t, a, b) or_break loop

		if n > 0 {
			shorter := data_b[page-uint(n):]
			cstring_fill(shorter, n-1)
			cstring_check_cmp(t, a, shorter) or_break loop
		}
	}
}

// Code units with a zero byte that are not a NUL code unit.
@(private="file", rodata)
CSTRING16_UNITS := [?]u16{0x0041, 0x4100, 0x0100, 0xffff, 0x00ff, 0xff00, 0x1234, 0x8000, 0x0001}

@(private="file")
cstring16_store :: proc(buf: []byte, i: int, unit: u16) {
	intrinsics.unaligned_store((^u16)(&buf[2*i]), unit)
}

@(private="file", require_results)
cstring16_load :: proc(buf: []byte, i: int) -> u16 {
	return intrinsics.unaligned_load((^u16)(&buf[2*i]))
}

@(private="file")
cstring16_fill :: proc(buf: []byte, n: int) {
	for i in 0..<n {
		cstring16_store(buf, i, CSTRING16_UNITS[i%len(CSTRING16_UNITS)])
	}
	cstring16_store(buf, n, 0)
}

@(private="file", require_results)
cstring16_check_eq :: proc(t: ^testing.T, a, b: []byte) -> bool {
	@(require_results)
	reference :: proc(a, b: []byte) -> bool {
		for i := 0; /**/; i += 1 {
			x := cstring16_load(a, i)
			y := cstring16_load(b, i)
			switch {
			case x != y: return false
			case x == 0: return true
			}
		}
	}

	want := reference(a, b)
	x    := cstring16((^u16)(raw_data(a)))
	y    := cstring16((^u16)(raw_data(b)))
	return testing.expectf(t, runtime.cstring16_eq(x, y) == want, "cstring16_eq(%p, %p) should be %v", x, y, want) &&
	       testing.expectf(t, runtime.cstring16_eq(y, x) == want, "cstring16_eq(%p, %p) should be %v", y, x, want) &&
	       testing.expectf(t, (x == y) == want,                    "%p == %p should be %v", x, y, want)
}

@(test)
test_cstring16_len :: proc(t: ^testing.T) {
	testing.expect_value(t, runtime.cstring16_len(nil), 0)

	buf: [1024]byte
	for offset in 0..<64 {
		for n in 0..<300 {
			cstring16_fill(buf[offset:], n)

			got := runtime.cstring16_len(cstring16((^u16)(&buf[offset])))
			if !testing.expectf(t, got == n, "offset %d, length %d: got %d", offset, n, got) {
				return
			}
		}
	}
}

// The NUL ends at the last byte before a page that is reserved but not committed, or one byte earlier (an odd address).
@(test)
test_cstring16_len_at_end_of_page :: proc(t: ^testing.T) {
	data, ok := guarded_pages(t)
	defer virtual.release(raw_data(data), uint(len(data)))
	if !ok {
		return
	}

	page := uint(mem.PAGE_SIZE)
	for n in 0..<300 {
		for end in ([?]uint{page, page-1}) {
			start := end - 2 - 2*uint(n)
			cstring16_fill(data[start:end], n)

			got := runtime.cstring16_len(cstring16((^u16)(&data[start])))
			if !testing.expectf(t, got == n, "end %d, length %d: got %d", end, n, got) {
				return
			}
		}
	}
}

@(test)
test_cstring16_eq :: proc(t: ^testing.T) {
	testing.expect(t, runtime.cstring16_eq(nil, nil))
	testing.expect(t, !runtime.cstring16_eq(nil, ""))
	testing.expect(t, !runtime.cstring16_eq("", nil))

	long_lengths := [?]int{100, 255, 256, 300}
	buf_a: [1024]byte
	buf_b: [1024]byte
	loop: for a_offset in 0..<32 {
		for b_offset in 0..<32 {
			for i in 0..<70+len(long_lengths) {
				n := i
				if i >= 70 {
					n = long_lengths[i-70]
				}

				a := buf_a[a_offset:]
				b := buf_b[b_offset:]
				cstring16_fill(a, n)
				cstring16_fill(b, n)
				cstring16_check_eq(t, a, b) or_break loop

				if n > 0 {
					for k in ([?]int{0, n/2, n-1}) {
						for flip in ([?]u16{0x0001, 0x0100}) {
							old := cstring16_load(b, k)
							cstring16_store(b, k, old ~ flip)
							cstring16_check_eq(t, a, b) or_break loop
							cstring16_store(b, k, old)
						}
					}
				}

				cstring16_store(b, n, 'x')
				cstring16_store(b, n+1, 0)
				cstring16_check_eq(t, a, b) or_break loop
				cstring16_store(b, n, 0)
			}
		}
	}
}

// One string ends at the last byte before a page that is reserved but not committed, or one byte earlier (an odd address).
@(test)
test_cstring16_eq_at_end_of_page :: proc(t: ^testing.T) {
	data_a, ok_a := guarded_pages(t)
	data_b, ok_b := guarded_pages(t)
	defer virtual.release(raw_data(data_a), uint(len(data_a)))
	defer virtual.release(raw_data(data_b), uint(len(data_b)))
	if !ok_a || !ok_b {
		return
	}

	page := uint(mem.PAGE_SIZE)
	other: [1024]byte
	loop: for n in 0..<300 {
		for end in ([?]uint{page, page-1}) {
			a := data_a[end-2-2*uint(n):]
			cstring16_fill(a, n)

			for offset in 0..<32 {
				b := other[offset:]
				cstring16_fill(b, n)
				cstring16_check_eq(t, a, b) or_break loop

				cstring16_store(b, n, 'x')
				cstring16_store(b, n+1, 0)
				cstring16_check_eq(t, a, b) or_break loop
			}

			b := data_b[end-2-2*uint(n):]
			cstring16_fill(b, n)
			cstring16_check_eq(t, a, b) or_break loop

			if n > 0 {
				shorter := data_b[end-2*uint(n):]
				cstring16_fill(shorter, n-1)
				cstring16_check_eq(t, a, shorter) or_break loop
			}
		}
	}
}
