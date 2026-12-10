package test_core_hxa

import "base:runtime"
import "core:encoding/hxa"
import "core:mem"
import "core:os"
import "core:testing"

put_u8 :: proc(b: ^[dynamic]byte, v: u8) {
	append(b, v)
}

put_u32 :: proc(b: ^[dynamic]byte, v: u32) {
	x := transmute([4]byte)u32le(v)
	append(b, ..x[:])
}

put_header :: proc(b: ^[dynamic]byte, version, nodes: u32) {
	put_u32(b, hxa.MAGIC_NUMBER)
	put_u32(b, version)
	put_u32(b, nodes)
}

put_name :: proc(b: ^[dynamic]byte, name: string) {
	put_u8(b, u8(len(name)))
	append(b, name)
}

put_layer :: proc(b: ^[dynamic]byte, name: string, components: u8, type: hxa.Layer_Data_Type, data_bytes: int) {
	put_name(b, name)
	put_u8(b, components)
	put_u8(b, u8(type))
	resize(b, len(b) + data_bytes)
}

two_node_file :: proc(version: u32) -> (b: [dynamic]byte) {
	put_header(&b, version, 2)
	put_u8(&b, u8(hxa.Node_Type.Geometry))
	put_u32(&b, 2)
	put_name(&b, "a")
	put_u8(&b, u8(hxa.Meta_Value_Type.Int64))
	put_u32(&b, 1)
	put_u32(&b, 7)
	put_u32(&b, 0)
	put_name(&b, "n")
	put_u8(&b, u8(hxa.Meta_Value_Type.Meta))
	put_u32(&b, 1)
	put_name(&b, "t")
	put_u8(&b, u8(hxa.Meta_Value_Type.Text))
	put_u32(&b, 3)
	append(&b, "abc")
	put_u32(&b, 2)
	put_u32(&b, 1)
	put_layer(&b, "vertex", 3, .Double, 2 * 3 * 8)
	put_u32(&b, 3)
	put_u32(&b, 1)
	put_layer(&b, "reference", 1, .Int32, 3 * 4)
	if version > 2 {
		put_u32(&b, 1)
		put_layer(&b, "neighbour", 1, .Int32, 3 * 4)
	}
	put_u32(&b, 1)
	put_u32(&b, 1)
	put_layer(&b, "material", 1, .Int32, 4)
	put_u8(&b, u8(hxa.Node_Type.Image))
	put_u32(&b, 0)
	put_u8(&b, u8(hxa.Image_Type.Image_2D))
	put_u32(&b, 2)
	put_u32(&b, 2)
	put_u32(&b, 1)
	put_layer(&b, "albedo", 4, .Uint8, 2 * 2 * 4)
	return
}

meta_file :: proc(type: hxa.Meta_Value_Type, length: u32, data_bytes: int) -> (b: [dynamic]byte) {
	put_header(&b, 3, 1)
	put_u8(&b, u8(hxa.Node_Type.Meta_Only))
	put_u32(&b, 1)
	put_name(&b, "m")
	put_u8(&b, u8(type))
	put_u32(&b, length)
	resize(&b, len(b) + data_bytes)
	return
}

image_file :: proc(type: u8, resolution: []u32, components: u8, data_bytes: int) -> (b: [dynamic]byte) {
	put_header(&b, 3, 1)
	put_u8(&b, u8(hxa.Node_Type.Image))
	put_u32(&b, 0)
	put_u8(&b, type)
	for r in resolution {
		put_u32(&b, r)
	}
	put_u32(&b, 1)
	put_layer(&b, "albedo", components, .Uint8, data_bytes)
	return
}

deep_meta_file :: proc(depth: int) -> (b: [dynamic]byte) {
	put_header(&b, 3, 1)
	put_u8(&b, u8(hxa.Node_Type.Meta_Only))
	put_u32(&b, 1 if depth > 1 else 0)
	for d in 2..=depth {
		put_name(&b, "")
		put_u8(&b, u8(hxa.Meta_Value_Type.Meta))
		put_u32(&b, 1 if d < depth else 0)
	}
	return
}

expect_read :: proc(t: ^testing.T, data: []byte, want: hxa.Error, loc := #caller_location) -> bool {
	file, err := hxa.read(data)
	hxa.file_destroy(file)
	return testing.expect_value(t, err, want, loc)
}

write_buffer :: proc(file: hxa.File) -> ([]byte, hxa.Write_Error) {
	buf := make([]byte, hxa.required_write_size(file))
	n, err := hxa.write(buf, file)
	return buf[:n], err
}

fake_slice :: proc($T: typeid, length: int) -> []T {
	return transmute([]T)runtime.Raw_Slice{nil, length}
}

fail_alloc :: proc(allocator_data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	#partial switch mode {
	case .Free, .Free_All:
		return nil, nil
	}
	return nil, .Out_Of_Memory
}

Fail_After :: struct {
	backing: runtime.Allocator,
	left:    int,
}

fail_after_proc :: proc(allocator_data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := (^Fail_After)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.left == 0 {
			return nil, .Out_Of_Memory
		}
		f.left -= 1
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_fix_image_type :: proc(t: ^testing.T) {
	b := image_file(4, {1, 1, 1, 1}, 1, 1)
	defer delete(b)
	expect_read(t, b[:], hxa.Read_Error.Invalid_Data)

	f: hxa.File
	f.nodes = []hxa.Node{{content = hxa.Node_Image{type = hxa.Image_Type(4)}}}
	testing.expect(t, hxa.required_write_size(f) > 0)
	buf: [64]byte
	n, err := hxa.write(buf[:], f)
	testing.expect_value(t, err, hxa.Write_Error.Invalid_Data)
	testing.expect_value(t, n, 0)
}

@(test)
test_fix_size_overflow :: proc(t: ^testing.T) {
	cases := []struct {
		type:   hxa.Meta_Value_Type,
		length: u32,
		bytes:  int,
	}{
		{.Int64,  0x2000_0001, 8},
		{.Double, 0x2000_0001, 8},
		{.Node,   0x4000_0001, 4},
		{.Binary, 0x8000_0000, 0},
		{.Text,   0xFFFF_FFFF, 1},
		{.Int64,  2,           8},
		{.Double, 3,           16},
		{.Node,   3,           11},
	}
	for c in cases {
		b := meta_file(c.type, c.length, c.bytes)
		expect_read(t, b[:], hxa.Read_Error.Short_Read)
		delete(b)
	}

	nodes: [dynamic]byte
	defer delete(nodes)
	put_header(&nodes, 3, 0x8000_0000)
	expect_read(t, nodes[:], hxa.Read_Error.Short_Read)

	layer: [dynamic]byte
	defer delete(layer)
	put_header(&layer, 3, 1)
	put_u8(&layer, u8(hxa.Node_Type.Geometry))
	put_u32(&layer, 0)
	put_u32(&layer, 0x8000_0001)
	put_u32(&layer, 1)
	put_layer(&layer, "vertex", 255, .Double, 8)
	expect_read(t, layer[:], hxa.Read_Error.Short_Read)
}

@(test)
test_fix_image_pixel_count :: proc(t: ^testing.T) {
	cases := []struct {
		type:       hxa.Image_Type,
		resolution: []u32,
		components: u8,
		bytes:      int,
		err:        hxa.Read_Error,
	}{
		{.Image_2D,   {65536, 65536},                         1, 0, .Short_Read},
		{.Image_Cube, {1, 0x2AAA_AAAB},                       1, 2, .Short_Read},
		{.Image_3D,   {0xFFFF_FFFF, 0xFFFF_FFFF, 1},          2, 0, .Short_Read},
		{.Image_3D,   {0xFFFF_FFFF, 0xFFFF_FFFF, 0xFFFF_FFFF}, 1, 0, .Invalid_Data},
		{.Image_Cube, {0xFFFF_FFFF, 0xFFFF_FFFF},             1, 0, .Invalid_Data},
	}
	for c in cases {
		b := image_file(u8(c.type), c.resolution, c.components, c.bytes)
		expect_read(t, b[:], c.err)
		delete(b)
	}

	f: hxa.File
	f.nodes = []hxa.Node{{content = hxa.Node_Image{type = .Image_3D, resolution = max(u32le)}}}
	buf: [64]byte
	_, err := hxa.write(buf[:], f)
	testing.expect_value(t, err, hxa.Write_Error.Invalid_Data)
}

@(test)
test_fix_untrusted_counts :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	nodes: [dynamic]byte
	put_header(&nodes, 3, 0xFFFF_FFFF)
	meta: [dynamic]byte
	put_header(&meta, 3, 1)
	put_u8(&meta, u8(hxa.Node_Type.Meta_Only))
	put_u32(&meta, 50_000_000)
	stack: [dynamic]byte
	put_header(&stack, 3, 1)
	put_u8(&stack, u8(hxa.Node_Type.Geometry))
	put_u32(&stack, 0)
	put_u32(&stack, 0)
	put_u32(&stack, 0xFFFF_FFFF)
	for _ in 0..<5 {
		put_u32(&stack, 0)
	}
	peak := track.peak_memory_allocated

	for b in ([][]byte{nodes[:], meta[:], stack[:]}) {
		expect_read(t, b, hxa.Read_Error.Short_Read)
	}
	testing.expectf(t, track.peak_memory_allocated - peak < 1024, "peak allocation grew by %v bytes", track.peak_memory_allocated - peak)

	delete(nodes)
	delete(meta)
	delete(stack)
}

@(test)
test_fix_allocation_failure :: proc(t: ^testing.T) {
	failing := runtime.Allocator{fail_alloc, nil}
	b := two_node_file(3)
	defer delete(b)

	file, err := hxa.read(b[:], allocator = failing)
	testing.expect_value(t, err, hxa.Error(runtime.Allocator_Error.Out_Of_Memory))
	testing.expect(t, file.nodes == nil)

	_, file_err := hxa.read_from_file(TEAPOT_PATH, allocator = failing)
	testing.expect_value(t, file_err, hxa.Error(runtime.Allocator_Error.Out_Of_Memory))

	dir, dir_err := os.make_directory_temp("", "odin_hxa_fixes_*", context.temp_allocator)
	if dir_err == .Unsupported {
		return
	}
	if !testing.expect_value(t, dir_err, nil) {
		return
	}
	defer os.remove_all(dir)
	path, _ := os.join_path({dir, "out.hxa"}, context.temp_allocator)

	f: hxa.File
	f.nodes = []hxa.Node{{}}
	testing.expect_value(t, hxa.write_to_file(path, f, failing), hxa.Error(runtime.Allocator_Error.Out_Of_Memory))
}

@(test)
test_fix_error_cleanup :: proc(t: ^testing.T) {
	b := two_node_file(3)
	defer delete(b)

	for n in 0..<len(b) {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array

		file, err := hxa.read(b[:n], allocator = mem.tracking_allocator(&track))
		testing.expectf(t, err != nil, "prefix %v: no error", n)
		testing.expectf(t, file.nodes == nil, "prefix %v: %v nodes returned with %v", n, len(file.nodes), err)
		testing.expectf(t, len(track.allocation_map) == 0, "prefix %v: %v allocations leaked", n, len(track.allocation_map))
		hxa.file_destroy(file)
		testing.expectf(t, len(track.bad_free_array) == 0, "prefix %v: %v bad frees", n, len(track.bad_free_array))
		mem.tracking_allocator_destroy(&track)
	}

	for limit := 0; ; limit += 1 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail := Fail_After{mem.tracking_allocator(&track), limit}

		file, err := hxa.read(b[:], allocator = {fail_after_proc, &fail})
		if err == nil {
			hxa.file_destroy(file)
			testing.expectf(t, len(track.allocation_map) == 0, "%v allocations leaked after file_destroy", len(track.allocation_map))
			mem.tracking_allocator_destroy(&track)
			break
		}
		testing.expectf(t, err == runtime.Allocator_Error.Out_Of_Memory, "failing allocation %v: %v", limit, err)
		testing.expectf(t, len(track.allocation_map) == 0, "failing allocation %v: %v allocations leaked", limit, len(track.allocation_map))
		mem.tracking_allocator_destroy(&track)
		if !testing.expect(t, limit < 100) {
			break
		}
	}
}

@(test)
test_fix_max_depth :: proc(t: ^testing.T) {
	for c in ([]struct{depth: int, err: hxa.Read_Error}{
		{hxa.MAX_DEPTH,     .None},
		{hxa.MAX_DEPTH + 1, .Max_Depth_Exceeded},
		{100_000,           .Max_Depth_Exceeded},
	}) {
		b := deep_meta_file(c.depth)
		expect_read(t, b[:], c.err)
		delete(b)
	}

	chain: [hxa.MAX_DEPTH + 1]hxa.Meta
	for i in 0..<len(chain) - 1 {
		chain[i].value = chain[i + 1:][:1]
	}
	chain[len(chain) - 1].value = []hxa.Meta{}

	f: hxa.File
	f.nodes = []hxa.Node{{meta_data = chain[2:][:1]}}
	buf, err := write_buffer(f)
	testing.expect_value(t, err, hxa.Write_Error.None)
	expect_read(t, buf, nil)
	delete(buf)

	f.nodes[0].meta_data = chain[1:][:1]
	buf, err = write_buffer(f)
	testing.expect_value(t, err, hxa.Write_Error.Invalid_Data)
	delete(buf)
}

@(test)
test_fix_read_from_file_error :: proc(t: ^testing.T) {
	dir, dir_err := os.make_directory_temp("", "odin_hxa_fixes_*", context.temp_allocator)
	if dir_err == .Unsupported {
		return
	}
	if !testing.expect_value(t, dir_err, nil) {
		return
	}
	defer os.remove_all(dir)
	path, _ := os.join_path({dir, "bad.hxa"}, context.temp_allocator)

	bad := [12]byte{'H', 'x', 'B', 0, 3, 0, 0, 0, 0, 0, 0, 0}
	testing.expect_value(t, os.write_entire_file(path, bad[:]), nil)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	file, err := hxa.read_from_file(path, allocator = mem.tracking_allocator(&track))
	testing.expect_value(t, err, hxa.Error(hxa.Read_Error.Invalid_Data))
	testing.expect(t, file.backing == nil)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
test_fix_write_byte_order :: proc(t: ^testing.T) {
	f: hxa.File
	f.nodes = []hxa.Node{{
		meta_data = []hxa.Meta{{"a", []byte{0xAB}}},
		content   = hxa.Node_Geometry{vertex_count = 1, vertex_stack = {{"v", 1, []u8{0xCD}}}},
	}}
	want := []byte{
		'H', 'x', 'A', 0,   3, 0, 0, 0,   1, 0, 0, 0,
		1,   1, 0, 0, 0,
		1, 'a',   4,   1, 0, 0, 0,   0xAB,
		1, 0, 0, 0,   1, 0, 0, 0,   1, 'v',   1,   0,   0xCD,
		0, 0, 0, 0,   0, 0, 0, 0,   0, 0, 0, 0,
		0, 0, 0, 0,   0, 0, 0, 0,
	}
	buf, err := write_buffer(f)
	defer delete(buf)
	testing.expect_value(t, err, hxa.Write_Error.None)
	testing.expectf(t, string(buf) == string(want), "write: %v, want %v", buf, want)
}

@(test)
test_fix_write_limits :: proc(t: ^testing.T) {
	long: [256]byte
	for &c in long {
		c = 'x'
	}
	f: hxa.File
	f.nodes = []hxa.Node{{meta_data = []hxa.Meta{{string(long[:]), []i64le{1}}}}}
	buf, err := write_buffer(f)
	testing.expect_value(t, err, hxa.Write_Error.Invalid_Data)
	delete(buf)

	f.nodes[0].meta_data[0].name = string(long[:255])
	buf, err = write_buffer(f)
	testing.expect_value(t, err, hxa.Write_Error.None)
	file, read_err := hxa.read(buf)
	testing.expect_value(t, read_err, nil)
	if read_err == nil {
		testing.expect_value(t, file.nodes[0].meta_data[0].name, string(long[:255]))
	}
	hxa.file_destroy(file)
	delete(buf)

	for data_len in ([]int{2, 4}) {
		g: hxa.File
		g.nodes = []hxa.Node{{content = hxa.Node_Geometry{
			vertex_count = 1,
			vertex_stack = {{"vertex", 3, make([]f32le, data_len, context.temp_allocator)}},
		}}}
		buf, err = write_buffer(g)
		testing.expectf(t, err == .Invalid_Data, "1 vertex, 3 components, %v values: %v", data_len, err)
		delete(buf)
	}

	when size_of(int) == 8 {
		f.nodes[0].meta_data[0].value = fake_slice(i64le, 1 << 32)
		_, err = hxa.write(nil, f)
		testing.expect_value(t, err, hxa.Write_Error.Invalid_Data)
	}

	f.nodes[0].meta_data[0].value = fake_slice(f64le, max(int) / 4 + 1)
	testing.expect_value(t, hxa.required_write_size(f), max(int))
	_, err = hxa.write(nil, f)
	testing.expect(t, err != nil)
}

@(test)
test_fix_version :: proc(t: ^testing.T) {
	for version in ([]u32{0, 1, 2, 3, 4, 99, 0xFFFF_FFFF}) {
		b: [dynamic]byte
		put_header(&b, version, 0)
		want: hxa.Error
		if version > hxa.LATEST_VERSION {
			want = hxa.Read_Error.Invalid_Data
		}
		expect_read(t, b[:], want)
		delete(b)
	}
}
