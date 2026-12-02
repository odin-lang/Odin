package test_core_hxa

import "core:encoding/hxa"
import "core:mem"
import "core:os"
import "core:testing"

review_nodes := []hxa.Node{
	{meta_data = []hxa.Meta{
		{"int64",  []i64le{0, 1, min(i64le), max(i64le)}},
		{"double", []f64le{0, -0.5, 0h7ff0000000000000}},
		{"node",   []hxa.Node_Index{0, 3, max(hxa.Node_Index)}},
		{"text",   "teapot"},
		{"binary", []byte{0, 0xFF}},
		{"meta",   []hxa.Meta{{"inner", []i64le{-1}}, {"empty", []hxa.Meta{}}}},
		{"",       []byte{}},
	}},
	{content = hxa.Node_Geometry{
		vertex_count      = 2,
		vertex_stack      = {{"vertex", 3, []f64le{1, 2, 3, 4, 5, 6}}, {"select", 1, []u8{1, 0}}},
		edge_corner_count = 3,
		corner_stack      = {{"reference", 1, []i32le{0, 1, -2}}, {"uv", 2, []f32le{0, 0, 1, 0, 1, 1}}},
		edge_stack        = {{"neighbour", 1, []i32le{-1, -1, -1}}},
		face_count        = 1,
		face_stack        = {{"material", 1, []i32le{7}}},
	}},
	{content = hxa.Node_Image{.Image_Cube, {1, 2, 9}, {{"albedo", 1, []u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}}}}},
	{content = hxa.Node_Image{.Image_1D,   {3, 9, 9}, {{"light", 2, []f32le{1, 2, 3, 4, 5, 6}}}}},
	{content = hxa.Node_Image{.Image_2D,   {2, 2, 9}, {{"displacement", 1, []f64le{1, 2, 3, 4}}}}},
	{content = hxa.Node_Image{.Image_3D,   {1, 2, 2}, {{"distortion", 1, []i32le{1, 2, 3, 4}}, {"empty", 0, []u8{}}}}},
	{meta_data = []hxa.Meta{{"x", []hxa.Meta{}}}, content = hxa.Node_Image{.Image_2D, {0, 5, 9}, {}}},
}

review_file :: proc() -> hxa.File {
	return {nodes = review_nodes}
}

expect_meta_equal :: proc(t: ^testing.T, got, want: []hxa.Meta, loc := #caller_location) {
	if !testing.expect_value(t, len(got), len(want), loc) {
		return
	}
	for w, i in want {
		g := got[i]
		testing.expect_value(t, g.name, w.name, loc)
		switch wv in w.value {
		case []i64le:
			gv, ok := g.value.([]i64le)
			testing.expectf(t, ok && slice_equal(gv, wv), "meta %q: %v, want %v", w.name, g.value, wv, loc = loc)
		case []f64le:
			gv, ok := g.value.([]f64le)
			testing.expectf(t, ok && slice_equal(gv, wv), "meta %q: %v, want %v", w.name, g.value, wv, loc = loc)
		case []hxa.Node_Index:
			gv, ok := g.value.([]hxa.Node_Index)
			testing.expectf(t, ok && slice_equal(gv, wv), "meta %q: %v, want %v", w.name, g.value, wv, loc = loc)
		case string:
			gv, ok := g.value.(string)
			testing.expectf(t, ok && gv == wv, "meta %q: %v, want %v", w.name, g.value, wv, loc = loc)
		case []byte:
			gv, ok := g.value.([]byte)
			testing.expectf(t, ok && slice_equal(gv, wv), "meta %q: %v, want %v", w.name, g.value, wv, loc = loc)
		case []hxa.Meta:
			gv, ok := g.value.([]hxa.Meta)
			if testing.expectf(t, ok, "meta %q: %v, want nested meta", w.name, g.value, loc = loc) {
				expect_meta_equal(t, gv, wv, loc)
			}
		}
	}
}

expect_layers_equal :: proc(t: ^testing.T, got, want: hxa.Layer_Stack, loc := #caller_location) {
	if !testing.expect_value(t, len(got), len(want), loc) {
		return
	}
	for w, i in want {
		g := got[i]
		testing.expect_value(t, g.name, w.name, loc)
		testing.expect_value(t, g.components, w.components, loc)
		switch wv in w.data {
		case []u8:
			gv, ok := g.data.([]u8)
			testing.expectf(t, ok && slice_equal(gv, wv), "layer %q: %v, want %v", w.name, g.data, wv, loc = loc)
		case []i32le:
			gv, ok := g.data.([]i32le)
			testing.expectf(t, ok && slice_equal(gv, wv), "layer %q: %v, want %v", w.name, g.data, wv, loc = loc)
		case []f32le:
			gv, ok := g.data.([]f32le)
			testing.expectf(t, ok && slice_equal(gv, wv), "layer %q: %v, want %v", w.name, g.data, wv, loc = loc)
		case []f64le:
			gv, ok := g.data.([]f64le)
			testing.expectf(t, ok && slice_equal(gv, wv), "layer %q: %v, want %v", w.name, g.data, wv, loc = loc)
		}
	}
}

expect_nodes_equal :: proc(t: ^testing.T, got, want: []hxa.Node, loc := #caller_location) {
	if !testing.expect_value(t, len(got), len(want), loc) {
		return
	}
	for w, i in want {
		g := got[i]
		expect_meta_equal(t, g.meta_data, w.meta_data, loc)
		switch wc in w.content {
		case nil:
			testing.expectf(t, g.content == nil, "node %v: %v, want no content", i, g.content, loc = loc)
		case hxa.Node_Geometry:
			gc, ok := g.content.(hxa.Node_Geometry)
			if !testing.expectf(t, ok, "node %v: %v, want geometry", i, g.content, loc = loc) {
				continue
			}
			testing.expect_value(t, gc.vertex_count, wc.vertex_count, loc)
			testing.expect_value(t, gc.edge_corner_count, wc.edge_corner_count, loc)
			testing.expect_value(t, gc.face_count, wc.face_count, loc)
			expect_layers_equal(t, gc.vertex_stack, wc.vertex_stack, loc)
			expect_layers_equal(t, gc.corner_stack, wc.corner_stack, loc)
			expect_layers_equal(t, gc.edge_stack, wc.edge_stack, loc)
			expect_layers_equal(t, gc.face_stack, wc.face_stack, loc)
		case hxa.Node_Image:
			gc, ok := g.content.(hxa.Node_Image)
			if !testing.expectf(t, ok, "node %v: %v, want image", i, g.content, loc = loc) {
				continue
			}
			testing.expect_value(t, gc.type, wc.type, loc)
			want_resolution := [3]u32le{1, 1, 1}
			switch wc.type {
			case .Image_1D:              want_resolution[0] = wc.resolution[0]
			case .Image_2D, .Image_Cube: want_resolution.xy = wc.resolution.xy
			case .Image_3D:              want_resolution = wc.resolution
			}
			testing.expect_value(t, gc.resolution, want_resolution, loc)
			expect_layers_equal(t, gc.image_stack, wc.image_stack, loc)
		}
	}
}

slice_equal :: proc(a, b: []$T) -> bool {
	if len(a) != len(b) {
		return false
	}
	for x, i in a {
		if x != b[i] {
			return false
		}
	}
	return true
}

@(test)
test_review_round_trip :: proc(t: ^testing.T) {
	want := review_file()
	buf, write_err := write_buffer(want)
	defer delete(buf)
	testing.expect_value(t, write_err, hxa.Write_Error.None)
	testing.expect_value(t, len(buf), hxa.required_write_size(want))

	file, err := hxa.read(buf)
	defer hxa.file_destroy(file)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, file.magic_number, hxa.MAGIC_NUMBER)
	testing.expect_value(t, file.version, hxa.LATEST_VERSION)
	testing.expect_value(t, int(file.internal_node_count), len(want.nodes))
	expect_nodes_equal(t, file.nodes, want.nodes)

	again, again_err := write_buffer(file)
	defer delete(again)
	testing.expect_value(t, again_err, hxa.Write_Error.None)
	testing.expectf(t, string(again) == string(buf), "writing the read file back changed it")
}

@(test)
test_review_zero_copy :: proc(t: ^testing.T) {
	buf, _ := write_buffer(review_file())
	defer delete(buf)
	file, err := hxa.read(buf)
	defer hxa.file_destroy(file)
	if !testing.expect_value(t, err, nil) {
		return
	}

	inside :: proc(p: rawptr, buf: []byte) -> bool {
		return uintptr(p) >= uintptr(raw_data(buf)) && uintptr(p) <= uintptr(raw_data(buf)) + uintptr(len(buf))
	}
	text := file.nodes[0].meta_data[3]
	testing.expect(t, inside(raw_data(text.name), buf))
	testing.expect(t, inside(raw_data(text.value.(string)), buf))
	g := file.nodes[1].content.(hxa.Node_Geometry)
	testing.expect(t, inside(raw_data(g.vertex_stack[0].data.([]f64le)), buf))
	testing.expect(t, inside(raw_data(g.corner_stack[0].data.([]i32le)), buf))
}

@(test)
test_review_older_versions :: proc(t: ^testing.T) {
	for version in ([]u32{1, 2, 3}) {
		b := two_node_file(version)
		defer delete(b)
		file, err := hxa.read(b[:])
		defer hxa.file_destroy(file)
		if !testing.expectf(t, err == nil, "version %v: %v", version, err) {
			continue
		}
		testing.expect_value(t, len(file.nodes), 2)

		expect_meta_equal(t, file.nodes[0].meta_data, {
			{"a", []i64le{7}},
			{"n", []hxa.Meta{{"t", "abc"}}},
		})
		g := file.nodes[0].content.(hxa.Node_Geometry)
		testing.expect_value(t, g.vertex_count, 2)
		testing.expect_value(t, g.edge_corner_count, 3)
		testing.expect_value(t, g.face_count, 1)
		testing.expect_value(t, len(g.vertex_stack[0].data.([]f64le)), 6)
		testing.expect_value(t, len(g.corner_stack[0].data.([]i32le)), 3)
		testing.expect_value(t, len(g.edge_stack), 1 if version > 2 else 0)
		testing.expect_value(t, g.face_stack[0].name, "material")

		img := file.nodes[1].content.(hxa.Node_Image)
		testing.expect_value(t, img.resolution, [3]u32le{2, 2, 1})
		testing.expect_value(t, len(img.image_stack[0].data.([]u8)), 16)
	}
}

@(test)
test_review_truncated :: proc(t: ^testing.T) {
	buf, _ := write_buffer(review_file())
	defer delete(buf)
	for n in 0..<len(buf) {
		file, err := hxa.read(buf[:n])
		testing.expectf(t, err == hxa.Read_Error.Short_Read, "prefix %v of %v: %v", n, len(buf), err)
		hxa.file_destroy(file)
	}
}

@(test)
test_review_invalid :: proc(t: ^testing.T) {
	bad_magic: [dynamic]byte
	defer delete(bad_magic)
	put_u32(&bad_magic, 0x00427848)
	put_u32(&bad_magic, 3)
	put_u32(&bad_magic, 0)
	expect_read(t, bad_magic[:], hxa.Read_Error.Invalid_Data)

	bad_node: [dynamic]byte
	defer delete(bad_node)
	put_header(&bad_node, 3, 1)
	put_u8(&bad_node, 3)
	put_u32(&bad_node, 0)
	expect_read(t, bad_node[:], hxa.Read_Error.Invalid_Data)

	bad_meta := meta_file(hxa.Meta_Value_Type(6), 0, 0)
	defer delete(bad_meta)
	expect_read(t, bad_meta[:], hxa.Read_Error.Invalid_Data)

	bad_layer: [dynamic]byte
	defer delete(bad_layer)
	put_header(&bad_layer, 3, 1)
	put_u8(&bad_layer, u8(hxa.Node_Type.Geometry))
	put_u32(&bad_layer, 0)
	put_u32(&bad_layer, 0)
	put_u32(&bad_layer, 1)
	put_name(&bad_layer, "vertex")
	put_u8(&bad_layer, 3)
	put_u8(&bad_layer, 4)
	expect_read(t, bad_layer[:], hxa.Read_Error.Invalid_Data)

	zero_components := image_file(u8(hxa.Image_Type.Image_2D), {65536, 65536}, 0, 0)
	defer delete(zero_components)
	expect_read(t, zero_components[:], nil)
}

@(test)
test_review_minimal :: proc(t: ^testing.T) {
	files := []hxa.File{
		{nodes = []hxa.Node{{}}},
		{nodes = []hxa.Node{{meta_data = []hxa.Meta{{"", []i64le{}}}}}},
		{nodes = []hxa.Node{{content = hxa.Node_Geometry{face_stack = {{"", 0, []u8{}}}}}}},
	}
	for f, i in files {
		buf, write_err := write_buffer(f)
		testing.expect_value(t, write_err, hxa.Write_Error.None)
		file, err := hxa.read(buf)
		if testing.expectf(t, err == nil, "file %v (%v bytes): %v", i, len(buf), err) {
			expect_nodes_equal(t, file.nodes, f.nodes)
		}
		hxa.file_destroy(file)
		delete(buf)
	}
}

@(test)
test_review_buffer_too_small :: proc(t: ^testing.T) {
	f := review_file()
	size := hxa.required_write_size(f)
	buf := make([]byte, size + 1)
	defer delete(buf)

	n, err := hxa.write(buf[:size - 1], f)
	testing.expect_value(t, err, hxa.Write_Error.Buffer_Too_Small)
	testing.expect_value(t, n, 0)

	buf[size] = 0x5A
	n, err = hxa.write(buf, f)
	testing.expect_value(t, err, hxa.Write_Error.None)
	testing.expect_value(t, n, size)
	testing.expect_value(t, buf[size], 0x5A)
}

@(test)
test_review_files :: proc(t: ^testing.T) {
	dir, dir_err := os.make_directory_temp("", "odin_hxa_review_*", context.temp_allocator)
	if dir_err == .Unsupported {
		return
	}
	if !testing.expect_value(t, dir_err, nil) {
		return
	}
	defer os.remove_all(dir)
	path, _ := os.join_path({dir, "review.hxa"}, context.temp_allocator)

	want := review_file()
	testing.expect_value(t, hxa.write_to_file(path, want), nil)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	file, err := hxa.read_from_file(path, allocator = mem.tracking_allocator(&track))
	if testing.expect_value(t, err, nil) {
		testing.expect_value(t, len(file.backing), hxa.required_write_size(want))
		expect_nodes_equal(t, file.nodes, want.nodes)
	}
	hxa.file_destroy(file)
	testing.expect_value(t, len(track.allocation_map), 0)

	missing, _ := os.join_path({dir, "missing.hxa"}, context.temp_allocator)
	_, missing_err := hxa.read_from_file(missing)
	testing.expect_value(t, missing_err, hxa.Error(hxa.Read_Error.Unable_To_Read_File))

	bad := hxa.File{nodes = []hxa.Node{{meta_data = []hxa.Meta{{"m", []hxa.Meta{{"n", []u8{}}}}}, content = hxa.Node_Image{type = hxa.Image_Type(9)}}}}
	testing.expect_value(t, hxa.write_to_file(path, bad), hxa.Error(hxa.Write_Error.Invalid_Data))
}
