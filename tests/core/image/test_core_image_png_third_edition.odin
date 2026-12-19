package test_core_image

import "core:bytes"
import "core:compress"
import "core:compress/deflate"
import "core:image"
import "core:image/png"
import "core:mem"
import "core:slice"
import "core:testing"

@(test)
png_third_edition_colour_chunks :: proc(t: ^testing.T) {
	cicp_ok_cases := []struct {
		raw:  [4]u8,
		want: png.cICP,
	}{
		{{9, 16, 0, 1}, {9, 16, 0, 1}},
		{{1, 13, 0, 1}, {1, 13, 0, 1}},
		{{9, 18, 0, 0}, {9, 18, 0, 0}},
	}
	for &c in cicp_ok_cases {
		chunk := image.PNG_Chunk{header = {length = 4, type = .cICP}, data = c.raw[:]}
		got, ok := png.cicp(chunk)
		testing.expect(t, ok)
		testing.expect_value(t, got, c.want)
	}

	cicp_bad_cases := []image.PNG_Chunk{
		{header = {length = 4, type = .sRGB}, data = []u8{1, 13, 0, 1}},
		{header = {length = 3, type = .cICP}, data = []u8{1, 13, 0}},
		{header = {length = 5, type = .cICP}, data = []u8{1, 13, 0, 1, 0}},
		{header = {length = 4, type = .cICP}, data = []u8{1, 13, 1, 1}},
		{header = {length = 4, type = .cICP}, data = []u8{1, 13, 0, 2}},
	}
	for c in cicp_bad_cases {
		_, ok := png.cicp(c)
		testing.expect(t, !ok)
	}

	mdcv_raw := png.mDCV_Raw{
		r             = {34_000, 16_000},
		g             = {13_250, 34_500},
		b             = { 7_500,  3_000},
		w             = {15_635, 16_450},
		max_luminance = 10_000_000,
		min_luminance = 50,
	}
	mdcv_bytes := transmute([size_of(png.mDCV_Raw)]u8)mdcv_raw
	mdcv_chunk := image.PNG_Chunk{header = {length = size_of(png.mDCV_Raw), type = .mDCV}, data = mdcv_bytes[:]}
	got_mdcv, mdcv_ok := png.mdcv(mdcv_chunk)
	if testing.expect(t, mdcv_ok) {
		testing.expect_value(t, got_mdcv.r.x, f32(34_000) / 50_000.0)
		testing.expect_value(t, got_mdcv.r.y, f32(16_000) / 50_000.0)
		testing.expect_value(t, got_mdcv.g.x, f32(13_250) / 50_000.0)
		testing.expect_value(t, got_mdcv.g.y, f32(34_500) / 50_000.0)
		testing.expect_value(t, got_mdcv.b.x, f32( 7_500) / 50_000.0)
		testing.expect_value(t, got_mdcv.b.y, f32( 3_000) / 50_000.0)
		testing.expect_value(t, got_mdcv.w.x, f32(15_635) / 50_000.0)
		testing.expect_value(t, got_mdcv.w.y, f32(16_450) / 50_000.0)
		testing.expect_value(t, got_mdcv.max_luminance, f32(0h447a0000))
		testing.expect_value(t, got_mdcv.min_luminance, f32(50) / 10_000.0)
	}
	_, bad_mdcv_type := png.mdcv({header = {length = size_of(png.mDCV_Raw), type = .cHRM}, data = mdcv_bytes[:]})
	_, bad_mdcv_len  := png.mdcv({header = {length = 23, type = .mDCV}, data = mdcv_bytes[:23]})
	testing.expect(t, !bad_mdcv_type && !bad_mdcv_len)

	clli_raw   := png.cLLI_Raw{max_content_light_level = 10_000_000, max_frame_average_light_level = 4_000_000}
	clli_bytes := transmute([size_of(png.cLLI_Raw)]u8)clli_raw
	clli_chunk := image.PNG_Chunk{header = {length = size_of(png.cLLI_Raw), type = .cLLI}, data = clli_bytes[:]}
	got_clli, clli_ok := png.clli(clli_chunk)
	if testing.expect(t, clli_ok) {
		testing.expect_value(t, got_clli.max_content_light_level,       f32(0h447a0000))
		testing.expect_value(t, got_clli.max_frame_average_light_level, f32(0h43c80000))
	}
	_, bad_clli_type := png.clli({header = {length = size_of(png.cLLI_Raw), type = .gAMA}, data = clli_bytes[:]})
	_, bad_clli_len  := png.clli({header = {length = 7, type = .cLLI}, data = clli_bytes[:7]})
	testing.expect(t, !bad_clli_type && !bad_clli_len)

	PLTE :: []u8{10, 20, 30}
	CICP :: []u8{9, 16, 0, 1}
	EXIF :: []u8{'I', 'I', 42, 0, 8, 0, 0, 0}
	DSIG :: []u8{0x30, 0x03, 0x02, 0x01, 0x01}

	Place_Case :: struct {
		name:       string,
		color_type: u8,
		chunks:     []Png_Test_Chunk,
		want:       image.PNG_Error,
	}
	place_cases := []Place_Case{
		{"cICP/mDCV/cLLI before PLTE", 3, {{"cICP", CICP}, {"mDCV", mdcv_bytes[:]}, {"cLLI", clli_bytes[:]}, {"PLTE", PLTE}, {"IDAT", nil}, {"IEND", nil}}, .None},
		{"cICP after PLTE",            3, {{"PLTE", PLTE}, {"cICP", CICP}, {"IDAT", nil}, {"IEND", nil}},                                                   .Chunk_Out_Of_Order},
		{"mDCV after IDAT",            2, {{"IDAT", nil}, {"mDCV", mdcv_bytes[:]}, {"IEND", nil}},                                                          .Chunk_Out_Of_Order},
		{"cLLI after IDAT",            2, {{"IDAT", nil}, {"cLLI", clli_bytes[:]}, {"IEND", nil}},                                                          .Chunk_Out_Of_Order},
		{"duplicate cICP",             2, {{"cICP", CICP}, {"cICP", CICP}, {"IDAT", nil}, {"IEND", nil}},                                                   .Duplicate_Chunk},
		{"eXIf before IDAT",           2, {{"eXIf", EXIF}, {"IDAT", nil}, {"IEND", nil}},                                                                   .None},
		{"eXIf after IDAT",            2, {{"IDAT", nil}, {"eXIf", EXIF}, {"IEND", nil}},                                                                   .Chunk_Out_Of_Order},
		{"duplicate eXIf",             2, {{"eXIf", EXIF}, {"IDAT", nil}, {"eXIf", EXIF}, {"IEND", nil}},                                                   .Duplicate_Chunk},
		{"paired dSIG chunks",         2, {{"dSIG", DSIG}, {"IDAT", nil}, {"dSIG", DSIG}, {"IEND", nil}},                                                   .None},
		{"stacked dSIG chunks",        2, {{"dSIG", DSIG}, {"dSIG", DSIG}, {"IDAT", nil}, {"dSIG", DSIG}, {"dSIG", DSIG}, {"IEND", nil}},                   .None},
	}
	for c in place_cases {
		data := png_build_1x1(c.color_type, c.chunks)
		defer delete(data)
		img, err := png.load_from_bytes(data[:], {.return_metadata})
		defer png.destroy(img)
		testing.expectf(t, err == c.want, "%s: got %v, want %v", c.name, err, c.want)
		if err == nil && c.name == "paired dSIG chunks" {
			info, ok := img.metadata.(^image.PNG_Info)
			if testing.expect(t, ok) {
				testing.expect_value(t, len(info.chunks), 2)
				testing.expect_value(t, info.chunks[0].header.type, image.PNG_Chunk_Type.dSIG)
				testing.expect_value(t, info.chunks[1].header.type, image.PNG_Chunk_Type.dSIG)
				testing.expect_value(t, info.pre_idat_chunk_count, 1)
			}
		}
	}
}

@(test)
png_color_info_precedence :: proc(t: ^testing.T) {
	_, nil_ok := png.color_info(nil)
	testing.expect(t, !nil_ok)

	zprofile: [dynamic]u8
	defer delete(zprofile)
	profile_bytes := []u8{0, 0, 0, 24, 0, 0, 0, 0, 0, 0, 0, 0, 'm', 'n', 't', 'r', 'R', 'G', 'B', ' ', 'X', 'Y', 'Z', ' '}
	testing.expect_value(t, deflate.compress_zlib(&zprofile, profile_bytes), nil)

	iccp_data: [dynamic]u8
	defer delete(iccp_data)
	append(&iccp_data, "DisplayP3")
	append(&iccp_data, 0, 0)
	append(&iccp_data, ..zprofile[:])

	CICP      :: []u8{9, 16, 0, 1}
	CICP_BAD  :: []u8{9, 16, 1, 1}
	SRGB      :: []u8{0}
	GAMA      :: []u8{0, 0, 0xB1, 0x8F}
	chrm_raw  := png.cHRM_Raw{
		w = {31_270, 32_900},
		r = {64_000, 33_000},
		g = {30_000, 60_000},
		b = {15_000,  6_000},
	}
	chrm_bytes := transmute([size_of(png.cHRM_Raw)]u8)chrm_raw
	mdcv_raw   := png.mDCV_Raw{
		r = {34_000, 16_000}, g = {13_250, 34_500}, b = {7_500, 3_000}, w = {15_635, 16_450},
		max_luminance = 10_000_000, min_luminance = 50,
	}
	mdcv_bytes := transmute([size_of(png.mDCV_Raw)]u8)mdcv_raw
	clli_raw   := png.cLLI_Raw{max_content_light_level = 5_000_000, max_frame_average_light_level = 2_000_000}
	clli_bytes := transmute([size_of(png.cLLI_Raw)]u8)clli_raw

	{
		data := png_build_1x1(2, {
			{"cICP", CICP},
			{"iCCP", iccp_data[:]},
			{"cHRM", chrm_bytes[:]},
			{"gAMA", GAMA},
			{"mDCV", mdcv_bytes[:]},
			{"cLLI", clli_bytes[:]},
			{"IDAT", nil},
			{"IEND", nil},
		})
		defer delete(data)
		img, err := png.load_from_bytes(data[:], {.return_metadata})
		defer png.destroy(img)
		if testing.expect_value(t, err, nil) {
			info := img.metadata.(^image.PNG_Info)
			track: mem.Tracking_Allocator
			mem.tracking_allocator_init(&track, context.allocator)
			defer mem.tracking_allocator_destroy(&track)
			ci, ok := png.color_info(info, mem.tracking_allocator(&track))
			defer png.color_info_destroy(ci, mem.tracking_allocator(&track))
			testing.expect(t, ok)
			testing.expect_value(t, len(track.allocation_map), 0)
			got_cicp, is_cicp := ci.space.(png.cICP)
			testing.expect(t, is_cicp && got_cicp == png.cICP{9, 16, 0, 1})
			testing.expect(t, ci.mdcv != nil && ci.clli != nil)
		}
	}

	{
		data := png_build_1x1(2, {{"cICP", CICP_BAD}, {"iCCP", iccp_data[:]}, {"IDAT", nil}, {"IEND", nil}})
		defer delete(data)
		img, err := png.load_from_bytes(data[:], {.return_metadata})
		png.destroy(img)
		testing.expect_value(t, err, image.Error(image.PNG_Error.Invalid_Chunk_Data))

		chunks: [dynamic]image.PNG_Chunk
		defer delete(chunks)
		for c in ([]Png_Test_Chunk{{"cICP", CICP_BAD}, {"iCCP", iccp_data[:]}, {"sRGB", SRGB}}) {
			type := transmute(image.PNG_Chunk_Type)[4]u8{c.type[0], c.type[1], c.type[2], c.type[3]}
			append(&chunks, image.PNG_Chunk{header = {length = u32be(len(c.data)), type = type}, data = c.data})
		}
		info := image.PNG_Info{chunks = chunks}
		ci, ok := png.color_info(&info)
		defer png.color_info_destroy(ci)
		testing.expect(t, ok)
		got_iccp, is_iccp := ci.space.(png.iCCP)
		testing.expect(t, is_iccp && got_iccp.name == "DisplayP3" && bytes.equal(got_iccp.profile, profile_bytes))
	}

	{
		data := png_build_1x1(2, {{"sRGB", SRGB}, {"cHRM", chrm_bytes[:]}, {"gAMA", GAMA}, {"IDAT", nil}, {"IEND", nil}})
		defer delete(data)
		img, err := png.load_from_bytes(data[:], {.return_metadata})
		defer png.destroy(img)
		if testing.expect_value(t, err, nil) {
			ci, ok := png.color_info(img.metadata.(^image.PNG_Info))
			defer png.color_info_destroy(ci)
			testing.expect(t, ok)
			got_srgb, is_srgb := ci.space.(png.sRGB)
			testing.expect(t, is_srgb && got_srgb.intent == .Perceptual)
		}
	}

	{
		data := png_build_1x1(2, {{"cHRM", chrm_bytes[:]}, {"gAMA", GAMA}, {"IDAT", nil}, {"IEND", nil}})
		defer delete(data)
		img, err := png.load_from_bytes(data[:], {.return_metadata})
		defer png.destroy(img)
		if testing.expect_value(t, err, nil) {
			ci, ok := png.color_info(img.metadata.(^image.PNG_Info))
			defer png.color_info_destroy(ci)
			testing.expect(t, ok)
			cg, is_cg := ci.space.(png.Color_Chromaticity_Gamma)
			testing.expect(t, is_cg && cg.chrm != nil && cg.gamma != nil)
		}
	}

	{
		data := png_build_1x1(2, {{"gAMA", GAMA}, {"IDAT", nil}, {"IEND", nil}})
		defer delete(data)
		img, err := png.load_from_bytes(data[:], {.return_metadata})
		defer png.destroy(img)
		if testing.expect_value(t, err, nil) {
			ci, ok := png.color_info(img.metadata.(^image.PNG_Info))
			defer png.color_info_destroy(ci)
			testing.expect(t, ok)
			cg, is_cg := ci.space.(png.Color_Chromaticity_Gamma)
			testing.expect(t, is_cg && cg.chrm == nil && cg.gamma != nil)
		}
	}

	{
		data := png_build_1x1(2, {{"mDCV", mdcv_bytes[:]}, {"IDAT", nil}, {"IEND", nil}})
		defer delete(data)
		img, err := png.load_from_bytes(data[:], {.return_metadata})
		png.destroy(img)
		testing.expect_value(t, err, image.Error(image.PNG_Error.Invalid_Chunk_Data))

		chunks := []image.PNG_Chunk{{header = {length = size_of(png.mDCV_Raw), type = .mDCV}, data = mdcv_bytes[:]}}
		ci, ok := png.color_info(&image.PNG_Info{chunks = slice.clone_to_dynamic(chunks, context.temp_allocator)})
		defer png.color_info_destroy(ci)
		testing.expect(t, ok && ci.space == nil && ci.mdcv != nil)
	}

	{
		data := png_build_1x1(2, {{"IDAT", nil}, {"IEND", nil}})
		defer delete(data)
		img, err := png.load_from_bytes(data[:], {.return_metadata})
		defer png.destroy(img)
		if testing.expect_value(t, err, nil) {
			_, ok := png.color_info(img.metadata.(^image.PNG_Info))
			testing.expect(t, !ok)
		}
	}

	{
		data := png_build_1x1(2, {{"iCCP", iccp_data[:]}, {"IDAT", nil}, {"IEND", nil}})
		defer delete(data)
		img, err := png.load_from_bytes(data[:], {.return_metadata})
		defer png.destroy(img)
		if testing.expect_value(t, err, nil) {
			info := img.metadata.(^image.PNG_Info)
			for fail_at in 0..<4 {
				track: mem.Tracking_Allocator
				mem.tracking_allocator_init(&track, context.allocator)
				defer mem.tracking_allocator_destroy(&track)
				fa := Leak_Failing_Allocator{backing = mem.tracking_allocator(&track), fail_at = fail_at}
				ci, ok := png.color_info(info, leak_failing_allocator(&fa))
				if ok {
					png.color_info_destroy(ci, leak_failing_allocator(&fa))
				}
				testing.expect_value(t, len(track.allocation_map), 0)
			}
		}
	}
}

@(test)
png_info_stream_stats :: proc(t: ^testing.T) {
	raw := []u8{0, 10, 20, 30, 40, 50, 60}
	zbuf: [dynamic]u8
	defer delete(zbuf)
	testing.expect_value(t, deflate.compress_zlib(&zbuf, raw), nil)

	split := len(zbuf) / 2
	buf: [dynamic]u8
	defer delete(buf)
	append(&buf, "\x89PNG\r\n\x1a\n")
	png_chunk_bytes(&buf, "IHDR", {0, 0, 0, 2, 0, 0, 0, 1, 8, 2, 0, 0, 0})
	png_chunk_bytes(&buf, "gAMA", {0, 0, 0xB1, 0x8F})
	png_chunk_bytes(&buf, "cICP", {1, 13, 0, 1})
	png_chunk_bytes(&buf, "IDAT", zbuf[:split])
	png_chunk_bytes(&buf, "IDAT", zbuf[split:])
	png_chunk_bytes(&buf, "tEXt", {'k', 0, 'v'})
	png_chunk_bytes(&buf, "tIME", {0x07, 0xEA, 12, 19, 10, 0, 0})
	png_chunk_bytes(&buf, "IEND", {})

	for opts in ([?]image.Options{{.return_metadata}, {.info}}) {
		for kind in ([?]Stream_Kind{.Memory, .One_Byte_No_Seek}) {
			input := buf[:]
			br: bytes.Reader
			tr: Trickle_Reader
			ctx := stream_test_context(kind, &input, &br, &tr)
			defer compress.destroy_context(&ctx)

			img, err := png.load_from_context(&ctx, opts)
			defer png.destroy(img)
			if testing.expectf(t, err == nil, "%v %v: %v", opts, kind, err) {
				info, ok := img.metadata.(^image.PNG_Info)
				if testing.expect(t, ok) {
					testing.expect_value(t, info.pre_idat_chunk_count, 2)
					testing.expect_value(t, info.idat_chunk_count, 2)
					testing.expect_value(t, info.idat_size, u64(len(zbuf)))
					testing.expect_value(t, len(info.chunks), 4)
				}
			}
		}
	}
}

@(test)
png_decomposed_save_pipeline :: proc(t: ^testing.T) {
	for depth in ([?]int{8, 16}) {
		src := png_save_test_image(7, 5, 4, depth)
		defer delete(src.pixels)

		flen, ok := png.filtered_size(src.width, src.height, src.channels, src.depth)
		if !testing.expect(t, ok) {
			continue
		}
		filtered := make([]u8, flen)
		defer delete(filtered)
		testing.expect_value(t, png.filter_image(filtered, &src, .Adaptive), nil)

		bound := deflate.compress_zlib_bound(flen)
		idat  := make([]u8, bound)
		defer delete(idat)
		s := new(deflate.Deflate)
		defer free(s)
		written, comp_err := deflate.compress_zlib_to_slice(s, idat, filtered, .Default)
		testing.expect_value(t, comp_err, nil)

		cicp_data := []u8{1, 13, 0, 1}
		text_data := []u8{'a', 0, 'b'}
		plte_data := []u8{1, 2, 3}
		pre := []image.PNG_Chunk{
			{header = {length = u32be(len(text_data)), type = .tEXt}, data = text_data},
			{header = {length = u32be(len(plte_data)), type = .PLTE}, data = plte_data},
			{header = {length = u32be(len(cicp_data)), type = .cICP}, data = cicp_data},
		}
		post := []image.PNG_Chunk{
			{header = {length = u32be(len(text_data)), type = .tEXt}, data = text_data},
		}

		assembled: [dynamic]u8
		defer delete(assembled)
		header := png.make_ihdr(src.width, src.height, src.channels, src.depth)
		testing.expect_value(t, png.assemble(&assembled, header, idat[:written], pre, post), nil)

		loaded, load_err := png.load_from_bytes(assembled[:], {.return_metadata})
		defer png.destroy(loaded)
		if testing.expect_value(t, load_err, nil) {
			testing.expect(t, bytes.equal(loaded.pixels[:], src.pixels[:]))
			info := loaded.metadata.(^image.PNG_Info)
			testing.expect_value(t, info.pre_idat_chunk_count, 3)
			testing.expect_value(t, info.idat_chunk_count, 1)
			testing.expect_value(t, info.idat_size, u64(written))
			if testing.expect_value(t, len(info.chunks), 4) {
				testing.expect_value(t, info.chunks[0].header.type, image.PNG_Chunk_Type.cICP)
				testing.expect_value(t, info.chunks[1].header.type, image.PNG_Chunk_Type.PLTE)
				testing.expect_value(t, info.chunks[2].header.type, image.PNG_Chunk_Type.tEXt)
				testing.expect_value(t, info.chunks[3].header.type, image.PNG_Chunk_Type.tEXt)
			}
		}
	}

	{
		incompat  := image.Error(compress.General_Error.Incompatible_Options)
		gama_data := []u8{0, 0, 0xB1, 0x8F}
		trns_data := []u8{0, 1, 0, 2, 0, 3}
		plte_data := []u8{1, 2, 3}
		hist_data := []u8{0, 1, 0, 2}
		gama      := image.PNG_Chunk{header = {length = u32be(len(gama_data)), type = .gAMA}, data = gama_data}
		trns      := image.PNG_Chunk{header = {length = u32be(len(trns_data)), type = .tRNS}, data = trns_data}
		plte      := image.PNG_Chunk{header = {length = u32be(len(plte_data)), type = .PLTE}, data = plte_data}
		hist      := image.PNG_Chunk{header = {length = u32be(len(hist_data)), type = .hIST}, data = hist_data}
		idat      := image.PNG_Chunk{header = {type = .IDAT}}

		rgb     := png.make_ihdr(1, 1, 3, 8)
		rgba    := png.make_ihdr(1, 1, 4, 8)
		gray    := png.make_ihdr(1, 1, 1, 8)
		palette := png.make_ihdr(1, 1, 1, 8, paletted = true)

		assembled: [dynamic]u8
		defer delete(assembled)
		testing.expect_value(t, png.assemble(&assembled, rgb,     nil, {trns, plte}), nil)
		testing.expect_value(t, png.assemble(&assembled, rgb,     nil, nil, {gama}), incompat)
		testing.expect_value(t, png.assemble(&assembled, rgb,     nil, nil, {plte}), incompat)
		testing.expect_value(t, png.assemble(&assembled, rgb,     nil, {gama, gama}), incompat)
		testing.expect_value(t, png.assemble(&assembled, rgb,     nil, {idat}), incompat)
		testing.expect_value(t, png.assemble(&assembled, rgba,    nil, {trns}), incompat)
		testing.expect_value(t, png.assemble(&assembled, gray,    nil, {plte}), incompat)
		testing.expect_value(t, png.assemble(&assembled, palette, nil), incompat)
		testing.expect_value(t, png.assemble(&assembled, palette, nil, {plte, hist}), incompat)
	}

	cur  := []u8{10, 20, 30, 40, 50, 60}
	prev := []u8{5, 10, 15, 20, 25, 30}
	costs, costs_ok := png.filter_row_costs(cur, prev, 3)
	testing.expect(t, costs_ok)
	chosen := png.filter_choose(cur, prev, 3)
	for f in png.Row_Filter {
		testing.expect(t, costs[chosen] <= costs[f])
	}
	row_out: [7]u8
	testing.expect(t, png.filter_row(row_out[:], cur, prev, 3, chosen))
	testing.expect_value(t, row_out[0], u8(chosen))

	_, bad_size := png.filtered_size(0, 5, 3, 8)
	testing.expect(t, !bad_size)
	_, bad_depth := png.filtered_size(5, 5, 3, 4)
	testing.expect(t, !bad_depth)
	_, bad_costs := png.filter_row_costs(cur, prev[:2], 3)
	testing.expect(t, !bad_costs)
	testing.expect(t, !png.filter_row(row_out[:6], cur, prev, 3, .Sub))
	testing.expect(t, !png.filter_row(row_out[:], cur, prev, 3, png.Row_Filter(9)))
	testing.expect(t, !png.finish_chunk(row_out[:], 0, 1, .IEND))
	testing.expect(t, !png.finish_chunk(row_out[:], -1, 0, .IEND))
	testing.expect_value(t, png.write_chunk(row_out[:], 0, .IEND, nil), 0)
	testing.expect_value(t, png.assemble(nil, png.make_ihdr(1, 1, 3, 8), nil), image.Error(.Invalid_Output))

	dummy := png_save_test_image(2, 2, 3, 8)
	defer delete(dummy.pixels)
	short_filtered: [4]u8
	testing.expect_value(t, png.filter_image(short_filtered[:], &dummy, .None), image.Error(.Invalid_Output))
	testing.expect_value(t, png.filter_scanlines(short_filtered[:], dummy.pixels[:], 2, 2, 3, .None), image.Error(.Invalid_Output))
	testing.expect_value(t, png.filter_scanlines(short_filtered[:], dummy.pixels[:], 0, 2, 3, .None), image.Error(.Invalid_Input_Image))
}

@(test)
png_chunk_helpers_type_and_length_guards :: proc(t: ^testing.T) {
	bad_len_text := image.PNG_Chunk{header = {length = 99, type = .tEXt}, data = []u8{'k', 0, 'v'}}
	_, text_ok := png.text(bad_len_text)
	testing.expect(t, !text_ok)

	_, iccp_ok := png.iccp({header = {length = 3, type = .tEXt}, data = []u8{'a', 0, 0}})
	testing.expect(t, !iccp_ok)

	_, sbit_ok := png.sbit({header = {length = 3, type = .tEXt}, data = []u8{8, 8, 8}})
	testing.expect(t, !sbit_ok)

	chrm_dummy: [32]u8
	_, chrm_ok := png.chrm({header = {length = 32, type = .tEXt}, data = chrm_dummy[:]})
	testing.expect(t, !chrm_ok)

	_, exif_ok := png.exif({header = {length = 4, type = .tEXt}, data = []u8{'I', 'I', 42, 0}})
	testing.expect(t, !exif_ok)

	_, splt_empty := png.splt({header = {length = 2, type = .sPLT}, data = []u8{0, 8}})
	testing.expect(t, !splt_empty)

	splt8_data := []u8{
		'p', '8', 0,
		8,
		10, 20, 30, 255, 0x01, 0x2C,
		40, 50, 60, 128, 0x00, 0x0A,
	}
	s8, s8_ok := png.splt({header = {length = u32be(len(splt8_data)), type = .sPLT}, data = splt8_data})
	defer png.splt_destroy(s8)
	if testing.expect(t, s8_ok) {
		testing.expect_value(t, s8.name, "p8")
		testing.expect_value(t, s8.depth, u8(8))
		testing.expect_value(t, s8.used, u16(2))
		entries, is_8 := s8.entries.([]png.sPLT_Entry_8)
		if testing.expect(t, is_8 && len(entries) == 2) {
			testing.expect_value(t, entries[0].color, image.RGBA_Pixel{10, 20, 30, 255})
			testing.expect_value(t, entries[0].frequency, u16be(300))
			testing.expect_value(t, entries[1].color, image.RGBA_Pixel{40, 50, 60, 128})
			testing.expect_value(t, entries[1].frequency, u16be(10))
		}
	}

	splt16_data := []u8{
		'p', '1', '6', 0,
		16,
		0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0xFF, 0xFF, 0x03, 0xE8,
		0x00, 0x10, 0x00, 0x20, 0x00, 0x30, 0x80, 0x00, 0x00, 0x05,
	}
	s16, s16_ok := png.splt({header = {length = u32be(len(splt16_data)), type = .sPLT}, data = splt16_data})
	defer png.splt_destroy(s16)
	if testing.expect(t, s16_ok) {
		testing.expect_value(t, s16.name, "p16")
		testing.expect_value(t, s16.depth, u8(16))
		testing.expect_value(t, s16.used, u16(2))
		entries, is_16 := s16.entries.([]png.sPLT_Entry_16)
		if testing.expect(t, is_16 && len(entries) == 2) {
			testing.expect_value(t, entries[0].color, [4]u16be{0x1234, 0x5678, 0x9ABC, 0xFFFF})
			testing.expect_value(t, entries[0].frequency, u16be(1000))
			testing.expect_value(t, entries[1].color, [4]u16be{0x0010, 0x0020, 0x0030, 0x8000})
			testing.expect_value(t, entries[1].frequency, u16be(5))
		}
	}
}
