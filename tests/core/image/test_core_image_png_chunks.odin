package test_core_image

import "base:runtime"
import "core:bytes"
import "core:compress"
import "core:compress/deflate"
import "core:hash"
import "core:image"
import "core:image/png"
import "core:mem"
import "core:testing"

png_chunk_bytes :: proc(buf: ^[dynamic]u8, type: string, data: []u8, corrupt_crc := false) {
	length := u32(len(data))
	append(buf, u8(length >> 24), u8(length >> 16), u8(length >> 8), u8(length))
	append(buf, type)
	append(buf, ..data)
	crc := hash.crc32(transmute([]u8)type)
	crc  = hash.crc32(data, crc)
	if corrupt_crc {
		crc ~= 0xDEAD_BEEF
	}
	append(buf, u8(crc >> 24), u8(crc >> 16), u8(crc >> 8), u8(crc))
}

png_insert_after_ihdr :: proc(src: []u8, type: string, data: []u8, corrupt_crc: bool) -> (out: [dynamic]u8) {
	IHDR_END :: 8 + 12 + 13
	append(&out, ..src[:IHDR_END])
	png_chunk_bytes(&out, type, data, corrupt_crc)
	append(&out, ..src[IHDR_END:])
	return
}

png_chunk_test_image :: proc(channels: int) -> (img: image.Image) {
	img = image.Image{width = 5, height = 3, channels = channels, depth = 8}
	resize(&img.pixels, img.width * img.height * channels)
	for &v, i in img.pixels {
		v = u8(i * 37 + 11)
	}
	return
}

@(test)
png_ancillary_chunk_bad_crc_is_skipped :: proc(t: ^testing.T) {
	Case :: struct {
		channels: int,
		type:     string,
		data:     []u8,
	}
	cases := []Case{
		{3, "iCCP", {'x', 0, 0, 0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01}},
		{3, "tEXt", {'k', 0, 'v'}},
		{3, "bKGD", {0, 1, 0, 2, 0, 3}},
		{3, "tRNS", {0, 1, 0, 2, 0, 3}},
		{1, "tRNS", {0, 7}},
	}

	for c in cases {
		src := png_chunk_test_image(c.channels)
		defer delete(src.pixels)

		encoded: [dynamic]u8
		defer delete(encoded)
		testing.expect_value(t, png.save_to_buffer(&encoded, &src), nil)

		control, control_err := png.load_from_bytes(encoded[:])
		defer png.destroy(control)
		testing.expectf(t, control_err == nil, "%v: control load error %v", c.type, control_err)
		if control_err != nil {
			continue
		}

		corrupted := png_insert_after_ihdr(encoded[:], c.type, c.data, true)
		defer delete(corrupted)

		img, err := png.load_from_bytes(corrupted[:])
		testing.expectf(t, err == nil, "%v: unexpected error %v", c.type, err)
		if err == nil {
			testing.expectf(t, img.channels == control.channels, "%v: channels %v, expected %v", c.type, img.channels, control.channels)
			testing.expectf(t, string(img.pixels[:]) == string(control.pixels[:]), "%v: pixels differ", c.type)
			testing.expectf(t, img.background == nil, "%v: background %v from a discarded chunk", c.type, img.background)
		}
		png.destroy(img)
	}
}

@(test)
png_critical_chunk_bad_crc_is_rejected :: proc(t: ^testing.T) {
	src := png_chunk_test_image(3)
	defer delete(src.pixels)

	encoded: [dynamic]u8
	defer delete(encoded)
	testing.expect_value(t, png.save_to_buffer(&encoded, &src), nil)

	corrupted := png_insert_after_ihdr(encoded[:], "PLTE", {1, 2, 3}, true)
	defer delete(corrupted)

	img, err := png.load_from_bytes(corrupted[:])
	png.destroy(img)
	testing.expect(t, err != nil, "expected an error for a critical chunk with a bad CRC")
}

@(test)
png_large_rgba_dimensions_accepted :: proc(t: ^testing.T) {
	WIDTH  :: 4300
	HEIGHT :: 4300

	buf: [dynamic]u8
	defer delete(buf)
	append(&buf, "\x89PNG\r\n\x1a\n")
	ihdr := []u8{
		u8(WIDTH >> 24), u8(WIDTH >> 16), u8(WIDTH >> 8), u8(WIDTH & 0xFF),
		u8(HEIGHT >> 24), u8(HEIGHT >> 16), u8(HEIGHT >> 8), u8(HEIGHT & 0xFF),
		8, 6, 0, 0, 0,
	}
	png_chunk_bytes(&buf, "IHDR", ihdr)
	png_chunk_bytes(&buf, "IEND", {})

	img, err := png.load_from_bytes(buf[:], {.info})
	defer png.destroy(img)
	testing.expect_value(t, err, nil)
	if err == nil {
		testing.expect_value(t, img.width, WIDTH)
		testing.expect_value(t, img.height, HEIGHT)
		testing.expect_value(t, img.channels, 4)
	}
}

Png_Test_Chunk :: struct {
	type: string,
	data: []u8,
}

png_build_1x1 :: proc(color_type: u8, chunks: []Png_Test_Chunk) -> (buf: [dynamic]u8) {
	raw: []u8
	switch color_type {
	case 2:  raw = {0, 1, 2, 3}
	case:    raw = {0, 0}
	}
	idat: [dynamic]u8
	defer delete(idat)
	length := u16(len(raw))
	append(&idat, 0x78, 0x01, 0x01, u8(length), u8(length >> 8), u8(~length), u8(~length >> 8))
	append(&idat, ..raw)
	adler := hash.adler32(raw)
	append(&idat, u8(adler >> 24), u8(adler >> 16), u8(adler >> 8), u8(adler))

	append(&buf, "\x89PNG\r\n\x1a\n")
	png_chunk_bytes(&buf, "IHDR", {0, 0, 0, 1, 0, 0, 0, 1, 8, color_type, 0, 0, 0})
	for c in chunks {
		png_chunk_bytes(&buf, c.type, c.type == "IDAT" ? idat[:] : c.data)
	}
	return
}

@(test)
png_chunk_order_and_duplicates :: proc(t: ^testing.T) {
	PLTE :: []u8{10, 20, 30}
	GAMA :: []u8{0, 0, 0xB1, 0x8F}
	TIME :: []u8{0x07, 0xEA, 11, 7, 12, 0, 0}
	PHYS :: []u8{0, 0, 0x0B, 0x13, 0, 0, 0x0B, 0x13, 1}

	Case :: struct {
		name:       string,
		color_type: u8,
		chunks:     []Png_Test_Chunk,
		strict:     image.PNG_Error,
		ignored:    image.PNG_Error,
	}
	cases := []Case{
		{"unknown ancillary",         0, {{"teST", {1}}, {"IDAT", nil}, {"IEND", nil}},                                                       .None,                   .None},
		{"unknown critical",          0, {{"ABCD", {1}}, {"IDAT", nil}, {"IEND", nil}},                                                       .Unknown_Critical_Chunk, .Unknown_Critical_Chunk},
		{"duplicate PLTE",            3, {{"PLTE", PLTE}, {"PLTE", PLTE}, {"IDAT", nil}, {"IEND", nil}},                                      .Duplicate_Chunk,        .Duplicate_Chunk},
		{"duplicate tRNS",            0, {{"tRNS", {0, 5}}, {"tRNS", {0, 6}}, {"IDAT", nil}, {"IEND", nil}},                                  .Duplicate_Chunk,        .None},
		{"tRNS before PLTE",          3, {{"tRNS", {0x80}}, {"PLTE", PLTE}, {"IDAT", nil}, {"IEND", nil}},                                    .Chunk_Out_Of_Order,     .None},
		{"bKGD after IDAT",           3, {{"PLTE", PLTE}, {"IDAT", nil}, {"bKGD", {0}}, {"IEND", nil}},                                       .Chunk_Out_Of_Order,     .None},
		{"hIST without PLTE",         0, {{"hIST", {0, 1}}, {"IDAT", nil}, {"IEND", nil}},                                                    .Chunk_Out_Of_Order,     .None},
		{"gAMA after PLTE",           3, {{"PLTE", PLTE}, {"gAMA", GAMA}, {"IDAT", nil}, {"IEND", nil}},                                      .Chunk_Out_Of_Order,     .None},
		{"duplicate gAMA",            0, {{"gAMA", GAMA}, {"gAMA", GAMA}, {"IDAT", nil}, {"IEND", nil}},                                      .Duplicate_Chunk,        .None},
		{"pHYs after IDAT",           0, {{"IDAT", nil}, {"pHYs", PHYS}, {"IEND", nil}},                                                      .Chunk_Out_Of_Order,     .None},
		{"tIME after IDAT",           0, {{"IDAT", nil}, {"tIME", TIME}, {"IEND", nil}},                                                      .None,                   .None},
		{"duplicate tIME",            0, {{"tIME", TIME}, {"IDAT", nil}, {"tIME", TIME}, {"IEND", nil}},                                      .Duplicate_Chunk,        .None},
		{"repeated tEXt",             0, {{"IDAT", nil}, {"tEXt", {'k', 0, 'v'}}, {"tEXt", {'k', 0, 'w'}}, {"IEND", nil}},                    .None,                   .None},
		{"RGB tRNS before PLTE",      2, {{"tRNS", {0, 1, 0, 2, 0, 3}}, {"PLTE", PLTE}, {"IDAT", nil}, {"IEND", nil}},                        .Chunk_Out_Of_Order,     .None},
		{"palette chunks in order",   3, {{"gAMA", GAMA}, {"PLTE", PLTE}, {"tRNS", {0x80}}, {"hIST", {0, 1}}, {"bKGD", {0}}, {"IDAT", nil}, {"IEND", nil}}, .None, .None},
	}

	for c in cases {
		data := png_build_1x1(c.color_type, c.chunks)
		defer delete(data)

		img, err := png.load_from_bytes(data[:])
		png.destroy(img)
		testing.expectf(t, err == c.strict, "%v: strict load returned %v, expected %v", c.name, err, c.strict)

		img, err = png.load_from_bytes(data[:], {.ignore_duplicate_chunks})
		png.destroy(img)
		testing.expectf(t, err == c.ignored, "%v: lenient load returned %v, expected %v", c.name, err, c.ignored)
	}
}

@(test)
png_palette_index_past_plte_is_opaque_black :: proc(t: ^testing.T) {
	data := png_test_build_fixture(2, 1, 8, 3, 0, {0, 0, 1}, {{"PLTE", {10, 20, 30}}, {"tRNS", {0x80}}})
	defer delete(data)

	img, err := png.load_from_bytes(data[:])
	defer png.destroy(img)
	if testing.expect_value(t, err, nil) {
		testing.expect_value(t, img.channels, 4)
		testing.expect(t, bytes.equal(img.pixels[:], []u8{10, 20, 30, 0x80, 0, 0, 0, 0xFF}))
	}
}

@(test)
png_ignored_chunks_are_dropped :: proc(t: ^testing.T) {
	GAMA :: []u8{0, 0, 0xB1, 0x8F}

	data := png_build_1x1(0, {{"gAMA", GAMA}, {"tRNS", {0, 5}}, {"tRNS", {0, 6}}, {"gAMA", GAMA}, {"IDAT", nil}, {"IEND", nil}})
	defer delete(data)

	control_data := png_build_1x1(0, {{"gAMA", GAMA}, {"tRNS", {0, 5}}, {"IDAT", nil}, {"IEND", nil}})
	defer delete(control_data)

	control, control_err := png.load_from_bytes(control_data[:])
	defer png.destroy(control)
	testing.expect_value(t, control_err, nil)

	img, err := png.load_from_bytes(data[:], {.ignore_duplicate_chunks, .return_metadata})
	defer png.destroy(img)
	testing.expect_value(t, err, nil)
	if err != nil || control_err != nil {
		return
	}
	testing.expect_value(t, img.channels, control.channels)
	testing.expect(t, string(img.pixels[:]) == string(control.pixels[:]), "pixels differ from the control image")

	info, ok := img.metadata.(^image.PNG_Info)
	testing.expect(t, ok, "expected PNG metadata")
	if !ok {
		return
	}
	gama, trns := 0, 0
	for chunk in info.chunks {
		#partial switch chunk.header.type {
		case .gAMA: gama += 1
		case .tRNS: trns += 1
		}
	}
	testing.expect_value(t, gama, 1)
	testing.expect_value(t, trns, 1)
}

@(private="file")
PNG_GUARD_SIZE :: 16
@(private="file")
PNG_GUARD_BYTE :: u8(0xA5)

@(private="file")
Png_Guard_Allocator :: struct {
	backing:  runtime.Allocator,
	entries:  map[rawptr]int,
	overruns: int,
}

@(private="file")
png_guard_init :: proc(g: ^Png_Guard_Allocator, backing: runtime.Allocator) {
	g.backing  = backing
	g.entries  = make(map[rawptr]int, backing)
	g.overruns = 0
}

@(private="file")
png_guard_destroy :: proc(g: ^Png_Guard_Allocator, free_remaining := false) {
	if free_remaining {
		for ptr, recorded in g.entries {
			png_guard_check(g, ptr, recorded)
			g.backing.procedure(g.backing.data, .Free, 0, runtime.DEFAULT_ALIGNMENT, ptr, recorded + PNG_GUARD_SIZE)
		}
	}
	delete(g.entries)
}

@(private="file")
png_guard_check :: proc(g: ^Png_Guard_Allocator, ptr: rawptr, size: int) {
	if ptr == nil || size <= 0 {
		return
	}
	guard := ([^]u8)(ptr)[size:size + PNG_GUARD_SIZE]
	for b in guard {
		if b != PNG_GUARD_BYTE {
			g.overruns += 1
			return
		}
	}
}

@(private="file")
png_guard_allocator_proc :: proc(
	data:       rawptr,
	mode:       runtime.Allocator_Mode,
	size:       int,
	alignment:  int,
	old_memory: rawptr,
	old_size:   int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	g := (^Png_Guard_Allocator)(data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if size == 0 {
			return nil, nil
		}
		raw, err := g.backing.procedure(g.backing.data, mode, size + PNG_GUARD_SIZE, alignment, nil, 0, loc)
		if err != nil {
			return nil, err
		}
		mem.set(raw_data(raw[size:]), PNG_GUARD_BYTE, PNG_GUARD_SIZE)
		g.entries[raw_data(raw)] = size
		return raw[:size], nil

	case .Resize, .Resize_Non_Zeroed:
		if old_memory != nil {
			if recorded, ok := g.entries[old_memory]; ok {
				png_guard_check(g, old_memory, recorded)
			}
		}
		if size == 0 {
			if old_memory != nil {
				if recorded, ok := g.entries[old_memory]; ok {
					delete_key(&g.entries, old_memory)
					g.backing.procedure(g.backing.data, .Free, 0, alignment, old_memory, recorded + PNG_GUARD_SIZE, loc)
				}
			}
			return nil, nil
		}
		alloc_mode: runtime.Allocator_Mode = .Alloc if mode == .Resize else .Alloc_Non_Zeroed
		raw, err := g.backing.procedure(g.backing.data, alloc_mode, size + PNG_GUARD_SIZE, alignment, nil, 0, loc)
		if err != nil {
			return nil, err
		}
		if old_memory != nil && old_size > 0 {
			copy_len := min(old_size, size)
			mem.copy(raw_data(raw), old_memory, copy_len)
		}
		mem.set(raw_data(raw[size:]), PNG_GUARD_BYTE, PNG_GUARD_SIZE)
		if old_memory != nil {
			if recorded, ok := g.entries[old_memory]; ok {
				delete_key(&g.entries, old_memory)
				g.backing.procedure(g.backing.data, .Free, 0, alignment, old_memory, recorded + PNG_GUARD_SIZE, loc)
			}
		}
		g.entries[raw_data(raw)] = size
		return raw[:size], nil

	case .Free:
		if old_memory == nil {
			return nil, nil
		}
		if recorded, ok := g.entries[old_memory]; ok {
			png_guard_check(g, old_memory, recorded)
			delete_key(&g.entries, old_memory)
			return g.backing.procedure(g.backing.data, .Free, 0, alignment, old_memory, recorded + PNG_GUARD_SIZE, loc)
		}
		return g.backing.procedure(g.backing.data, .Free, 0, alignment, old_memory, old_size, loc)

	case .Free_All:
		for ptr, recorded in g.entries {
			png_guard_check(g, ptr, recorded)
		}
		clear(&g.entries)
		return g.backing.procedure(g.backing.data, mode, size, alignment, old_memory, old_size, loc)

	case .Query_Features, .Query_Info:
		return g.backing.procedure(g.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return nil, .Mode_Not_Implemented
}

@(private="file")
png_guard_allocator :: proc(g: ^Png_Guard_Allocator) -> runtime.Allocator {
	return {procedure = png_guard_allocator_proc, data = g}
}

@(private="file")
png_test_paeth :: proc(left, up, up_left: u8) -> u8 {
	a  := i16(left)
	b  := i16(up)
	c  := i16(up_left)
	p  := a + b - c
	pa := abs(p - a)
	pb := abs(p - b)
	pc := abs(p - c)
	if pa <= pb && pa <= pc {
		return left
	}
	if pb <= pc {
		return up
	}
	return up_left
}

@(private="file")
png_test_filter_rows :: proc(packed: []u8, row_stride, height, bpp: int, filter: png.Row_Filter) -> (out: [dynamic]u8) {
	resize(&out, (row_stride + 1) * height)
	zero_row := make([]u8, row_stride)
	defer delete(zero_row)

	prev := zero_row
	for y in 0..<height {
		cur  := packed[y * row_stride:][:row_stride]
		dest := out[y * (row_stride + 1):][:row_stride + 1]
		dest[0] = u8(filter)
		for i in 0..<row_stride {
			left    := cur[i - bpp]  if i >= bpp else 0
			up      := prev[i]
			up_left := prev[i - bpp] if i >= bpp else 0
			pred: u8
			switch filter {
			case .None:    pred = 0
			case .Sub:     pred = left
			case .Up:      pred = up
			case .Average: pred = u8((u16(left) + u16(up)) >> 1)
			case .Paeth:   pred = png_test_paeth(left, up, up_left)
			}
			dest[1 + i] = cur[i] - pred
		}
		prev = cur
	}
	return
}

@(private="file")
png_test_pack_sub8 :: proc(samples: []u8, width, height, depth: int) -> (out: [dynamic]u8) {
	row_stride := (width * depth + 7) >> 3
	resize(&out, row_stride * height)
	mask := u8((1 << u8(depth)) - 1)
	for y in 0..<height {
		row := out[y * row_stride:][:row_stride]
		for x in 0..<width {
			bit_pos := x * depth
			shift   := u8(8 - depth - (bit_pos & 7))
			row[bit_pos >> 3] |= (samples[y * width + x] & mask) << shift
		}
	}
	return
}

png_test_build_fixture :: proc(
	width, height: int,
	depth:         u8,
	color_type:    u8,
	interlace:     u8,
	filtered:      []u8,
	pre_idat:      []Png_Test_Chunk,
) -> (buf: [dynamic]u8) {
	idat: [dynamic]u8
	defer delete(idat)
	err := deflate.compress_zlib(&idat, filtered)
	assert(err == nil)

	append(&buf, "\x89PNG\r\n\x1a\n")
	ihdr := []u8{
		u8(width >> 24),  u8(width >> 16),  u8(width >> 8),  u8(width),
		u8(height >> 24), u8(height >> 16), u8(height >> 8), u8(height),
		depth, color_type, 0, 0, interlace,
	}
	png_chunk_bytes(&buf, "IHDR", ihdr)
	for chunk in pre_idat {
		png_chunk_bytes(&buf, chunk.type, chunk.data)
	}
	png_chunk_bytes(&buf, "IDAT", idat[:])
	png_chunk_bytes(&buf, "IEND", {})
	return
}

@(private="file")
png_test_adam7_filtered_sub8 :: proc(samples: []u8, width, height, depth: int, filter: png.Row_Filter) -> (out: [dynamic]u8) {
	for pass in 0..<7 {
		pass_width  := (width  - png.ADAM7_X_ORIG[pass] + png.ADAM7_X_SPACING[pass] - 1) / png.ADAM7_X_SPACING[pass]
		pass_height := (height - png.ADAM7_Y_ORIG[pass] + png.ADAM7_Y_SPACING[pass] - 1) / png.ADAM7_Y_SPACING[pass]
		if pass_width <= 0 || pass_height <= 0 {
			continue
		}
		pass_samples := make([]u8, pass_width * pass_height)
		defer delete(pass_samples)
		for y in 0..<pass_height {
			for x in 0..<pass_width {
				src_x := x * png.ADAM7_X_SPACING[pass] + png.ADAM7_X_ORIG[pass]
				src_y := y * png.ADAM7_Y_SPACING[pass] + png.ADAM7_Y_ORIG[pass]
				pass_samples[y * pass_width + x] = samples[src_y * width + src_x]
			}
		}
		packed := png_test_pack_sub8(pass_samples, pass_width, pass_height, depth)
		defer delete(packed)
		row_stride := (pass_width * depth + 7) >> 3
		filtered   := png_test_filter_rows(packed[:], row_stride, pass_height, 1, filter)
		defer delete(filtered)
		append(&out, ..filtered[:])
	}
	return
}

@(test)
png_defilter_less_than_8_filters :: proc(t: ^testing.T) {
	palette_bytes: [16 * 3]u8
	for i in 0..<16 {
		palette_bytes[i * 3 + 0] = u8(i * 17)
		palette_bytes[i * 3 + 1] = u8(255 - i * 15)
		palette_bytes[i * 3 + 2] = u8((i * 53 + 29) & 0xFF)
	}

	widths      := [?]int{1, 2, 3, 5, 7, 9}
	depths      := [?]int{1, 2, 4}
	depth_scale := png.depth_scale_table

	for depth in depths {
		max_val := u8((1 << u8(depth)) - 1)
		scale   := depth_scale[depth]
		for width in widths {
			for height in ([?]int{1, 2, 3}) {
				samples := make([]u8, width * height)
				defer delete(samples)
				for y in 0..<height {
					for x in 0..<width {
						samples[y * width + x] = u8((x * 5 + y * 3 + 1) & int(max_val))
					}
				}
				packed := png_test_pack_sub8(samples, width, height, depth)
				defer delete(packed)
				row_stride := (width * depth + 7) >> 3

				for filter in png.Row_Filter {
					filtered := png_test_filter_rows(packed[:], row_stride, height, 1, filter)
					defer delete(filtered)

					backing := make([]u8, width * height + PNG_GUARD_SIZE)
					defer delete(backing)
					mem.set(raw_data(backing[width * height:]), PNG_GUARD_BYTE, PNG_GUARD_SIZE)

					params := png.Filter_Params{
						src      = filtered[:],
						dest     = backing[:width * height],
						width    = width,
						height   = height,
						depth    = depth,
						channels = 1,
						rescale  = true,
					}
					ok := png.defilter_less_than_8(&params)
					testing.expectf(t, ok, "direct depth=%v %vx%v %v: returned false", depth, width, height, filter)
					for b in backing[width * height:] {
						testing.expectf(t, b == PNG_GUARD_BYTE, "direct depth=%v %vx%v %v: overran dest guard byte", depth, width, height, filter)
						if b != PNG_GUARD_BYTE {
							break
						}
					}
					for s, idx in samples {
						expected := s * scale
						if backing[idx] != expected {
							testing.expectf(t, false, "direct depth=%v %vx%v %v: pixel %v got %v, expected %v", depth, width, height, filter, idx, backing[idx], expected)
							break
						}
					}

					for interlace in ([?]u8{0, 1}) {
						idat_raw := filtered[:]
						adam7_buf: [dynamic]u8
						defer delete(adam7_buf)
						if interlace == 1 {
							adam7_buf = png_test_adam7_filtered_sub8(samples, width, height, depth, filter)
							idat_raw  = adam7_buf[:]
						}

						for color_type in ([?]u8{0, 3}) {
							chunks: []Png_Test_Chunk
							plte_chunks := [1]Png_Test_Chunk{{"PLTE", palette_bytes[:(1 << u8(depth)) * 3]}}
							if color_type == 3 {
								chunks = plte_chunks[:]
							}
							fixture := png_test_build_fixture(width, height, u8(depth), color_type, interlace, idat_raw, chunks)
							defer delete(fixture)

							guard: Png_Guard_Allocator
							png_guard_init(&guard, context.allocator)
							defer png_guard_destroy(&guard)

							temp_guard: Png_Guard_Allocator
							png_guard_init(&temp_guard, context.allocator)

							img: ^image.Image
							err: image.Error
							{
								context.allocator      = png_guard_allocator(&guard)
								context.temp_allocator = png_guard_allocator(&temp_guard)
								img, err = png.load_from_bytes(fixture[:])
								if err == nil {
									testing.expect_value(t, img.width, width)
									testing.expect_value(t, img.height, height)
									testing.expect_value(t, img.channels, 3)
									testing.expect_value(t, img.depth, 8)
									for s, idx in samples {
										r, g, b: u8
										if color_type == 0 {
											r = s * scale
											g = r
											b = r
										} else {
											r = palette_bytes[int(s) * 3 + 0]
											g = palette_bytes[int(s) * 3 + 1]
											b = palette_bytes[int(s) * 3 + 2]
										}
										got := img.pixels[idx * 3:][:3]
										if got[0] != r || got[1] != g || got[2] != b {
											testing.expectf(t, false, "load ct=%v depth=%v %vx%v interlace=%v %v: pixel %v got %v, expected {%v, %v, %v}", color_type, depth, width, height, interlace, filter, idx, got, r, g, b)
											break
										}
									}
									png.destroy(img)
								}
							}
							png_guard_destroy(&temp_guard, true)
							testing.expectf(t, err == nil, "load ct=%v depth=%v %vx%v interlace=%v %v: err %v", color_type, depth, width, height, interlace, filter, err)
							testing.expectf(t, guard.overruns == 0, "load ct=%v depth=%v %vx%v interlace=%v %v: %v heap overruns", color_type, depth, width, height, interlace, filter, guard.overruns)
							testing.expectf(t, temp_guard.overruns == 0, "load ct=%v depth=%v %vx%v interlace=%v %v: %v temp overruns", color_type, depth, width, height, interlace, filter, temp_guard.overruns)
						}
					}
				}
			}
		}
	}
}

@(test)
png_defilter_invalid_params :: proc(t: ^testing.T) {
	testing.expect(t, !png.defilter_8(nil))
	testing.expect(t, !png.defilter_less_than_8(nil))
	testing.expect(t, !png.defilter_16(nil))

	zero := png.Filter_Params{}
	testing.expect(t, !png.defilter_8(&zero))
	testing.expect(t, !png.defilter_less_than_8(&zero))
	testing.expect(t, !png.defilter_16(&zero))

	src  := [8]u8{}
	dest := [8]u8{}

	bad_depth := png.Filter_Params{src = src[:], dest = dest[:], width = 2, height = 1, depth = 3, channels = 1}
	testing.expect(t, !png.defilter_less_than_8(&bad_depth))

	bad_channels := png.Filter_Params{src = src[:], dest = dest[:], width = 1, height = 1, depth = 1, channels = 2}
	testing.expect(t, !png.defilter_less_than_8(&bad_channels))

	short_src := png.Filter_Params{src = src[:1], dest = dest[:], width = 4, height = 2, depth = 4, channels = 1}
	testing.expect(t, !png.defilter_less_than_8(&short_src))

	short_dest := png.Filter_Params{src = src[:], dest = dest[:2], width = 4, height = 2, depth = 4, channels = 1}
	testing.expect(t, !png.defilter_less_than_8(&short_dest))

	short_8 := png.Filter_Params{src = src[:2], dest = dest[:], width = 2, height = 2, depth = 8, channels = 1}
	testing.expect(t, !png.defilter_8(&short_8))

	short_16 := png.Filter_Params{src = src[:2], dest = dest[:], width = 2, height = 1, depth = 16, channels = 1}
	testing.expect(t, !png.defilter_16(&short_16))

	bad_adam7_raw := []u8{
		5, 0x00,
		0, 0x00,
		0, 0x00, 0x00,
	}
	fixture := png_test_build_fixture(2, 2, 8, 0, 1, bad_adam7_raw, nil)
	defer delete(fixture)
	img, err := png.load_from_bytes(fixture[:])
	png.destroy(img)
	testing.expect_value(t, err, image.Error(.Unknown_Filter_Method))
}

@(private="file")
expect_trns_16_modes :: proc(
	t:          ^testing.T,
	name:       string,
	png_bytes:  []u8,
	expected:   [4]image.RGBA_Pixel_16,
	background: image.RGB_Pixel_16,
	loc := #caller_location,
) {
	img, err := png.load_from_bytes(png_bytes)
	defer png.destroy(img)
	testing.expect_value(t, err, nil, loc = loc)
	if err == nil {
		testing.expect_value(t, img.channels, 4, loc = loc)
		testing.expect_value(t, img.depth, 16, loc = loc)
		pixels, ok := image.to_rgba16(img)
		testing.expect(t, ok, loc = loc)
		if ok {
			for want, i in expected {
				testing.expect_value(t, pixels[i], want, loc = loc)
			}
		}
		expect_stream_loads(t, name, png_bytes, png_context_loader, {}, img, err, loc = loc)
	}

	blend_img, blend_err := png.load_from_bytes(png_bytes, {.blend_background})
	defer png.destroy(blend_img)
	testing.expect_value(t, blend_err, nil, loc = loc)
	if blend_err == nil {
		pixels, ok := image.to_rgb16(blend_img)
		testing.expect(t, ok, loc = loc)
		if ok {
			testing.expect_value(t, pixels[0], background, loc = loc)
			testing.expect_value(t, pixels[1], expected[1].rgb, loc = loc)
		}
	}

	keep_img, keep_err := png.load_from_bytes(png_bytes, {.blend_background, .alpha_add_if_missing})
	defer png.destroy(keep_img)
	testing.expect_value(t, keep_err, nil, loc = loc)
	if keep_err == nil {
		pixels, ok := image.to_rgba16(keep_img)
		testing.expect(t, ok, loc = loc)
		if ok {
			testing.expect_value(t, pixels[0], image.RGBA_Pixel_16{background.r, background.g, background.b, 0xFFFF}, loc = loc)
			testing.expect_value(t, pixels[1], expected[1], loc = loc)
		}
	}

	premul_img, premul_err := png.load_from_bytes(png_bytes, {.alpha_premultiply, .alpha_drop_if_present})
	defer png.destroy(premul_img)
	testing.expect_value(t, premul_err, nil, loc = loc)
	if premul_err == nil {
		pixels, ok := image.to_rgb16(premul_img)
		testing.expect(t, ok, loc = loc)
		if ok {
			testing.expect_value(t, pixels[0], image.RGB_Pixel_16{0x0000, 0x0000, 0x0000}, loc = loc)
			testing.expect_value(t, pixels[1], expected[1].rgb, loc = loc)
		}
	}
}

@(test)
png_trns_16bit_endianness :: proc(t: ^testing.T) {
	gray_pixels := [4]u16{0x1234, 0x3412, 0x00FF, 0xFF00}
	gray_raw    := [1 + 4 * 2]u8{}
	gray_raw[0] = 0
	for value, i in gray_pixels {
		gray_raw[1 + i * 2 + 0] = u8(value >> 8)
		gray_raw[1 + i * 2 + 1] = u8(value)
	}
	gray_chunks := []Png_Test_Chunk{
		{"tEXt", {'k', 0, 'v'}},
		{"tRNS", {0x12, 0x34}},
		{"bKGD", {0x56, 0x78}},
	}
	gray_png := png_test_build_fixture(4, 1, 16, 0, 0, gray_raw[:], gray_chunks)
	defer delete(gray_png)

	expect_trns_16_modes(t, "gray16_trns", gray_png[:], {
		{0x1234, 0x1234, 0x1234, 0x0000},
		{0x3412, 0x3412, 0x3412, 0xFFFF},
		{0x00FF, 0x00FF, 0x00FF, 0xFFFF},
		{0xFF00, 0xFF00, 0xFF00, 0xFFFF},
	}, {0x5678, 0x5678, 0x5678})

	rgb_pixels := [4][3]u16{
		{0x1234, 0x5678, 0x9ABC},
		{0x3412, 0x7856, 0xBC9A},
		{0x1234, 0x5678, 0x0000},
		{0xABCD, 0xEF01, 0x2345},
	}
	rgb_raw := [1 + 4 * 6]u8{}
	rgb_raw[0] = 0
	for pixel, i in rgb_pixels {
		for channel, c in pixel {
			offset := 1 + (i * 3 + c) * 2
			rgb_raw[offset + 0] = u8(channel >> 8)
			rgb_raw[offset + 1] = u8(channel)
		}
	}
	rgb_chunks := []Png_Test_Chunk{
		{"tEXt", {'k', 0, 'v'}},
		{"tRNS", {0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC}},
		{"bKGD", {0x11, 0x22, 0x33, 0x44, 0x55, 0x66}},
	}
	rgb_png := png_test_build_fixture(4, 1, 16, 2, 0, rgb_raw[:], rgb_chunks)
	defer delete(rgb_png)

	expect_trns_16_modes(t, "rgb16_trns", rgb_png[:], {
		{0x1234, 0x5678, 0x9ABC, 0x0000},
		{0x3412, 0x7856, 0xBC9A, 0xFFFF},
		{0x1234, 0x5678, 0x0000, 0xFFFF},
		{0xABCD, 0xEF01, 0x2345, 0xFFFF},
	}, {0x1122, 0x3344, 0x5566})
}

@(test)
png_error_paths_no_leak_and_nil_img :: proc(t: ^testing.T) {
	Case :: struct {
		name:     string,
		data:     [dynamic]u8,
		expected: image.Error,
	}

	make_raw_png :: proc(chunks: []Png_Test_Chunk, corrupt_last_crc := false) -> (buf: [dynamic]u8) {
		append(&buf, "\x89PNG\r\n\x1a\n")
		for c, i in chunks {
			png_chunk_bytes(&buf, c.type, c.data, corrupt_last_crc && i == len(chunks) - 1)
		}
		return
	}

	ihdr_rgb     := []u8{0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0}
	ihdr_palette := []u8{0, 0, 0, 1, 0, 0, 0, 1, 8, 3, 0, 0, 0}

	bad_sig: [dynamic]u8
	append(&bad_sig, "NOT_A_PNG")

	truncated := make_raw_png({{"IHDR", ihdr_rgb}, {"tEXt", {'k', 0, 'v'}}})

	cases := []Case{
		{"bad signature",      bad_sig, .Invalid_Signature},
		{"empty IHDR",         make_raw_png({{"IHDR", {}}}), .IHDR_Corrupt},
		{"short IHDR",         make_raw_png({{"IHDR", {0, 0, 0, 1, 0}}}), .IHDR_Corrupt},
		{"IHDR not first",     make_raw_png({{"tEXt", {'k', 0, 'v'}}, {"IHDR", ihdr_rgb}}), .IHDR_Not_First_Chunk},
		{"invalid bKGD",       make_raw_png({{"IHDR", ihdr_rgb}, {"tEXt", {'k', 0, 'v'}}, {"bKGD", {1, 2}}, {"IEND", {}}}), .BKGD_Invalid_Length},
		{"invalid PLTE",       make_raw_png({{"IHDR", ihdr_rgb}, {"tEXt", {'k', 0, 'v'}}, {"PLTE", {1, 2}}, {"IEND", {}}}), .PLTE_Invalid_Length},
		{"invalid tRNS",       make_raw_png({{"IHDR", ihdr_rgb}, {"tEXt", {'k', 0, 'v'}}, {"tRNS", {1, 2}}, {"IEND", {}}}), .TNRS_Invalid_Length},
		{"empty PLTE",         make_raw_png({{"IHDR", ihdr_palette}, {"PLTE", {}}, {"IEND", {}}}), .PLTE_Invalid_Length},
		{"tRNS past PLTE",     make_raw_png({{"IHDR", ihdr_palette}, {"PLTE", {1, 2, 3}}, {"tRNS", {1, 2}}, {"IEND", {}}}), .TNRS_Invalid_Length},
		{"short hIST",         make_raw_png({{"IHDR", ihdr_palette}, {"PLTE", {1, 2, 3}}, {"hIST", {1}}, {"IEND", {}}}), .Invalid_Chunk_Length},
		{"long hIST",          make_raw_png({{"IHDR", ihdr_palette}, {"PLTE", {1, 2, 3}}, {"hIST", {0, 1, 0, 2}}, {"IEND", {}}}), .Invalid_Chunk_Length},
		{"unknown critical",   make_raw_png({{"IHDR", ihdr_rgb}, {"tEXt", {'k', 0, 'v'}}, {"ABCD", {1}}, {"IEND", {}}}), .Unknown_Critical_Chunk},
		{"missing IDAT",       make_raw_png({{"IHDR", ihdr_rgb}, {"tEXt", {'k', 0, 'v'}}, {"IEND", {}}}), .IDAT_Missing},
		{"bad IDAT CRC",       make_raw_png({{"IHDR", ihdr_rgb}, {"tEXt", {'k', 0, 'v'}}, {"IDAT", {0x78, 0x01}}}, true), compress.General_Error.Checksum_Failed},
		{"corrupt zlib IDAT",  make_raw_png({{"IHDR", ihdr_rgb}, {"tEXt", {'k', 0, 'v'}}, {"IDAT", {0x00, 0x01, 0x02, 0x03}}, {"IEND", {}}}), compress.Error(compress.General_Error.Unknown_Compression_Method)},
		{"truncated stream",   truncated, compress.General_Error.Stream_Too_Short},
	}
	defer for &c in cases {
		delete(c.data)
	}

	kinds := []Stream_Kind{.Memory, .One_Byte_No_Seek}
	for c in cases {
		for kind in kinds {
			track: mem.Tracking_Allocator
			mem.tracking_allocator_init(&track, context.allocator)
			track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
			defer mem.tracking_allocator_destroy(&track)

			input := c.data[:]
			br: bytes.Reader
			tr: Trickle_Reader
			ctx := stream_test_context(kind, &input, &br, &tr)
			defer compress.destroy_context(&ctx)

			img, err := png.load_from_context(&ctx, {.return_metadata}, mem.tracking_allocator(&track))
			testing.expectf(t, err == c.expected, "%v (%v): got error %v, expected %v", c.name, kind, err, c.expected)
			testing.expectf(t, img == nil, "%v (%v): expected nil img on error %v", c.name, kind, err)
			if img != nil {
				png.destroy(img)
			}
			testing.expectf(t, len(track.allocation_map) == 0, "%v (%v): leaked %v allocations", c.name, kind, len(track.allocation_map))
			testing.expectf(t, len(track.bad_free_array) == 0, "%v (%v): %v bad frees", c.name, kind, len(track.bad_free_array))
		}
	}
}

@(test)
png_chunk_helpers_malformed_no_leak :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
	defer mem.tracking_allocator_destroy(&track)

	bad_itxt := [][]u8{
		{'k', 0, 2, 0, 0, 0},
		{'k', 0, 1, 1, 0, 0},
		{'k', 0, 0, 0, 'e', 'n'},
		{'k', 0, 0, 0, 'e', 'n', 0, 't'},
		{'k', 0, 1, 0, 'e', 'n', 0, 'k', 0, 0x00, 0x01, 0x02},
	}
	for payload in bad_itxt {
		c := image.PNG_Chunk{
			header = {length = u32be(len(payload)), type = .iTXt},
			data   = payload,
		}
		context.allocator = mem.tracking_allocator(&track)
		res, ok := png.text(c)
		testing.expect(t, !ok, "expected malformed iTXt to fail")
		if ok {
			png.text_destroy(res)
		}
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	short_chrm := image.PNG_Chunk{header = {length = u32be(size_of(png.cHRM_Raw)), type = .cHRM}, data = {1, 2, 3}}
	_, chrm_ok := png.chrm(short_chrm)
	testing.expect(t, !chrm_ok, "expected short cHRM data to fail")

	oversized_plte_data: [771]u8
	oversized_plte := image.PNG_Chunk{header = {length = 3, type = .PLTE}, data = oversized_plte_data[:]}
	_, plte_ok := png.plte(oversized_plte)
	testing.expect(t, !plte_ok, "expected oversized PLTE data to fail")

	oversized_hist_data: [514]u8
	oversized_hist := image.PNG_Chunk{header = {length = 2, type = .hIST}, data = oversized_hist_data[:]}
	_, hist_ok := png.hist(oversized_hist)
	testing.expect(t, !hist_ok, "expected oversized hIST data to fail")
}
