package test_core_image

import "base:runtime"
import "core:bytes"
import "core:compress"
import "core:image"
import "core:image/bmp"
import "core:image/bng"
import "core:image/jpeg"
import pbm "core:image/netpbm"
import "core:image/png"
import "core:image/qoi"
import "core:image/tga"
import "core:mem"
import "core:testing"

@(private="file")
Junk_Allocator :: struct {
	backing: runtime.Allocator,
	fill:    u8,
}

@(private="file")
junk_allocator_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> (mem_slice: []byte, err: runtime.Allocator_Error) {
	ja := (^Junk_Allocator)(data)
	mem_slice, err = ja.backing.procedure(ja.backing.data, mode, size, alignment, old_memory, old_size, loc)
	if err != nil {
		return
	}
	#partial switch mode {
	case .Alloc_Non_Zeroed:
		mem.set(raw_data(mem_slice), ja.fill, len(mem_slice))
	case .Resize_Non_Zeroed:
		if len(mem_slice) > old_size {
			mem.set(raw_data(mem_slice[old_size:]), ja.fill, len(mem_slice) - old_size)
		}
	}
	return
}

@(private="file")
junk_allocator :: proc(ja: ^Junk_Allocator) -> runtime.Allocator {
	return {procedure = junk_allocator_proc, data = ja}
}

make_test_bmp_rle8 :: proc() -> [dynamic]u8 {
	out: [dynamic]u8
	palette := [4]image.RGBA_Pixel{
		{30, 20, 10, 0},
		{60, 50, 40, 0},
		{90, 80, 70, 0},
		{120, 110, 100, 0},
	}
	rle := []u8{
		2, 1,
		0, 2, 1, 1,
		1, 2,
		0, 1,
	}
	pixel_offset := u32le(14 + 40 + len(palette) * 4)
	header := image.BMP_Header{
		magic        = .Bitmap,
		size         = pixel_offset + u32le(len(rle)),
		pixel_offset = pixel_offset,
		info_size    = .V3,
		width        = 4,
		height       = 2,
		planes       = 1,
		bpp          = 8,
		compression  = .RLE8,
		image_size   = u32le(len(rle)),
		colors_used  = 4,
	}
	header_bytes := transmute([size_of(image.BMP_Header)]u8)header
	append(&out, ..header_bytes[:54])
	for c in palette {
		append(&out, c.r, c.g, c.b, c.a)
	}
	append(&out, ..rle)
	return out
}

make_test_bmp_indexed8 :: proc(top_down: bool) -> [dynamic]u8 {
	out: [dynamic]u8
	palette := [3]image.RGBA_Pixel{
		{30, 20, 10, 0},
		{60, 50, 40, 0},
		{90, 80, 70, 0},
	}
	rows := []u8{
		0, 1, 2, 0,
		2, 0, 1, 0,
	}
	pixel_offset := u32le(14 + 40 + len(palette) * 4)
	header := image.BMP_Header{
		magic        = .Bitmap,
		size         = pixel_offset + u32le(len(rows)),
		pixel_offset = pixel_offset,
		info_size    = .V3,
		width        = 3,
		height       = -2 if top_down else 2,
		planes       = 1,
		bpp          = 8,
		compression  = .RGB,
		image_size   = u32le(len(rows)),
		colors_used  = 3,
	}
	header_bytes := transmute([size_of(image.BMP_Header)]u8)header
	append(&out, ..header_bytes[:54])
	for c in palette {
		append(&out, c.r, c.g, c.b, c.a)
	}
	append(&out, ..rows)
	return out
}

make_test_tga_colormapped :: proc(color_map_depth: u8, rle: bool) -> [dynamic]u8 {
	out: [dynamic]u8
	id := "test-id"
	header := image.TGA_Header{
		id_length        = u8(len(id)),
		color_map_type   = 1,
		data_type_code   = .Compressed_Color_Mapped if rle else .Uncompressed_Color_Mapped,
		color_map_origin = 0,
		color_map_length = 3,
		color_map_depth  = color_map_depth,
		dimensions       = {2, 2},
		bits_per_pixel   = 8,
		image_descriptor = 1 << 5,
	}
	header_bytes := transmute([size_of(image.TGA_Header)]u8)header
	append(&out, ..header_bytes[:])
	append(&out, id)
	switch color_map_depth {
	case 15, 16:
		c0 := u16le((u16(31) << 10) | (u16(0) << 5) | u16(0))
		c1 := u16le((u16(0) << 10) | (u16(31) << 5) | u16(0))
		c2 := u16le((u16(0) << 10) | (u16(0) << 5) | u16(31))
		for v in ([3]u16le{c0, c1, c2}) {
			b := transmute([2]u8)v
			append(&out, b[0], b[1])
		}
	case 24:
		append(&out, 30, 20, 10, 60, 50, 40, 90, 80, 70)
	case 32:
		append(&out, 30, 20, 10, 128, 60, 50, 40, 255, 90, 80, 70, 64)
	}
	if rle {
		append(&out, 0x81, 0, 0x01, 1, 2)
	} else {
		append(&out, 0, 0, 1, 2)
	}
	return out
}

make_test_tga_grayscale :: proc() -> [dynamic]u8 {
	out: [dynamic]u8
	header := image.TGA_Header{
		data_type_code   = .Uncompressed_Black_White,
		dimensions       = {2, 2},
		bits_per_pixel   = 8,
		image_descriptor = 1 << 5,
	}
	header_bytes := transmute([size_of(image.TGA_Header)]u8)header
	append(&out, ..header_bytes[:])
	append(&out, 10, 20, 30, 40)
	return out
}

@(private="file")
Codec_Fixture :: struct {
	name:      string,
	data:      []u8,
	loader:    Context_Loader,
	has_alpha: bool,
	native_ch: int,
}

@(private="file")
load_with_loader :: proc(data: []u8, loader: Context_Loader, options: image.Options, allocator := context.allocator) -> (^image.Image, image.Error) {
	buf := data
	ctx := compress.init_context_from_slice(&buf)
	return loader(&ctx, options, allocator)
}

@(test)
image_options_matrix_all_codecs :: proc(t: ^testing.T) {
	rgb_src := png_save_test_image(4, 3, 3, 8)
	defer delete(rgb_src.pixels)
	rgba_src := png_save_test_image(4, 3, 4, 8)
	defer delete(rgba_src.pixels)

	bmp_rgb, bmp_rgba, bng_rgba, jpg_rgb, png_rgba, qoi_rgb, qoi_rgba, tga_rgb, tga_rgba: [dynamic]u8
	defer {
		delete(bmp_rgb)
		delete(bmp_rgba)
		delete(bng_rgba)
		delete(jpg_rgb)
		delete(png_rgba)
		delete(qoi_rgb)
		delete(qoi_rgba)
		delete(tga_rgb)
		delete(tga_rgba)
	}

	testing.expect_value(t, bmp.save_to_buffer(&bmp_rgb, &rgb_src), nil)
	testing.expect_value(t, bmp.save_to_buffer(&bmp_rgba, &rgba_src), nil)
	testing.expect_value(t, bng.save_to_buffer(&bng_rgba, &rgba_src), nil)
	testing.expect_value(t, jpeg.save_to_buffer(&jpg_rgb, &rgb_src), nil)
	testing.expect_value(t, png.save_to_buffer(&png_rgba, &rgba_src), nil)
	testing.expect_value(t, qoi.save_to_buffer(&qoi_rgb, &rgb_src), nil)
	testing.expect_value(t, qoi.save_to_buffer(&qoi_rgba, &rgba_src), nil)
	testing.expect_value(t, tga.save_to_buffer(&tga_rgb, &rgb_src), nil)
	testing.expect_value(t, tga.save_to_buffer(&tga_rgba, &rgba_src), nil)

	pam_rgba := "P7\nWIDTH 2\nHEIGHT 2\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n\x80\x40\x20\x80\xff\x80\x40\x40\x10\x20\x30\xff\x40\x50\x60\x00"
	ppm_rgb  := "P6 2 2 255\n\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c"

	fixtures := []Codec_Fixture{
		{"bmp-rgb",  bmp_rgb[:],                        bmp_context_loader,  false, 3},
		{"bmp-rgba", bmp_rgba[:],                       bmp_context_loader,  true,  4},
		{"bng-rgba", bng_rgba[:],                       bng_context_loader,  true,  4},
		{"jpg-rgb",  jpg_rgb[:],                        jpeg_context_loader, false, 3},
		{"pbm-rgb",  transmute([]u8)string(ppm_rgb),    pbm_context_loader,  false, 3},
		{"pbm-rgba", transmute([]u8)string(pam_rgba),   pbm_context_loader,  true,  4},
		{"png-rgba", png_rgba[:],                       png_context_loader,  true,  4},
		{"qoi-rgb",  qoi_rgb[:],                        qoi_context_loader,  false, 3},
		{"qoi-rgba", qoi_rgba[:],                       qoi_context_loader,  true,  4},
		{"tga-rgb",  tga_rgb[:],                        tga_context_loader,  false, 3},
		{"tga-rgba", tga_rgba[:],                       tga_context_loader,  true,  4},
	}

	for f in fixtures {
		bad_img, bad_err := load_with_loader(f.data, f.loader, {.alpha_add_if_missing, .alpha_drop_if_present})
		testing.expectf(t, bad_err == image.Error(compress.General_Error.Incompatible_Options) && bad_img == nil, "%s: incompatible options returned (%v, %v)", f.name, bad_img, bad_err)
		if bad_img != nil {
			image.destroy(bad_img)
		}

		def_img, def_err := load_with_loader(f.data, f.loader, {})
		if testing.expectf(t, def_err == nil && def_img != nil, "%s default: %v", f.name, def_err) {
			testing.expectf(t, def_img.metadata == nil, "%s default: expected nil metadata", f.name)
			testing.expectf(t, len(def_img.pixels) > 0, "%s default: expected decoded pixels", f.name)
			testing.expectf(t, def_img.channels == f.native_ch, "%s default: got %v ch, expected %v", f.name, def_img.channels, f.native_ch)
		}
		image.destroy(def_img)

		hdr_img, hdr_err := load_with_loader(f.data, f.loader, {.return_header})
		if testing.expectf(t, hdr_err == nil && hdr_img != nil, "%s return_header: %v", f.name, hdr_err) {
			testing.expectf(t, hdr_img.metadata != nil, "%s return_header: expected metadata", f.name)
			testing.expectf(t, len(hdr_img.pixels) > 0, "%s return_header: expected decoded pixels", f.name)
		}
		image.destroy(hdr_img)

		hdr_only, hdr_only_err := load_with_loader(f.data, f.loader, {.return_header, .do_not_decompress_image})
		if testing.expectf(t, hdr_only_err == nil && hdr_only != nil, "%s return_header+no_decomp: %v", f.name, hdr_only_err) {
			testing.expectf(t, hdr_only.metadata != nil, "%s return_header+no_decomp: expected metadata", f.name)
			testing.expectf(t, len(hdr_only.pixels) == 0, "%s return_header+no_decomp: expected no pixels", f.name)
		}
		image.destroy(hdr_only)

		info_img, info_err := load_with_loader(f.data, f.loader, {.info})
		if testing.expectf(t, info_err == nil && info_img != nil, "%s info: %v", f.name, info_err) {
			testing.expectf(t, info_img.metadata != nil, "%s info: expected metadata", f.name)
			testing.expectf(t, len(info_img.pixels) == 0, "%s info: expected no pixels", f.name)
		}
		image.destroy(info_img)

		nodec_img, nodec_err := load_with_loader(f.data, f.loader, {.do_not_decompress_image})
		if testing.expectf(t, nodec_err == nil && nodec_img != nil, "%s no_decomp: %v", f.name, nodec_err) {
			testing.expectf(t, nodec_img.metadata == nil, "%s no_decomp: expected nil metadata", f.name)
			testing.expectf(t, len(nodec_img.pixels) == 0, "%s no_decomp: expected no pixels", f.name)
		}
		image.destroy(nodec_img)

		add_img, add_err := load_with_loader(f.data, f.loader, {.alpha_add_if_missing})
		if testing.expectf(t, add_err == nil && add_img != nil, "%s alpha_add: %v", f.name, add_err) {
			testing.expectf(t, add_img.channels == 4, "%s alpha_add: got %v ch", f.name, add_img.channels)
		}
		image.destroy(add_img)

		drop_img, drop_err := load_with_loader(f.data, f.loader, {.alpha_drop_if_present})
		if testing.expectf(t, drop_err == nil && drop_img != nil, "%s alpha_drop: %v", f.name, drop_err) {
			testing.expectf(t, drop_img.channels == 3, "%s alpha_drop: got %v ch", f.name, drop_img.channels)
		}
		image.destroy(drop_img)

		if f.has_alpha {
			premul_img, premul_err := load_with_loader(f.data, f.loader, {.alpha_premultiply})
			if testing.expectf(t, premul_err == nil && premul_img != nil, "%s premultiply: %v", f.name, premul_err) {
				testing.expectf(t, premul_img.channels == 4, "%s premultiply: expected 4 ch, got %v", f.name, premul_img.channels)
			}
			image.destroy(premul_img)

			pd_img, pd_err := load_with_loader(f.data, f.loader, {.alpha_premultiply, .alpha_drop_if_present})
			if testing.expectf(t, pd_err == nil && pd_img != nil, "%s premul+drop: %v", f.name, pd_err) {
				testing.expectf(t, pd_img.channels == 3, "%s premul+drop: expected 3 ch, got %v", f.name, pd_img.channels)
			}
			image.destroy(pd_img)
		}
	}

	qoi_premul, qoi_premul_err := qoi.load_from_bytes(qoi_rgba[:], {.alpha_premultiply})
	defer image.destroy(qoi_premul)
	if testing.expect_value(t, qoi_premul_err, nil) {
		testing.expect_value(t, qoi_premul.channels, 4)
		for i in 0..<rgba_src.width * rgba_src.height {
			a := rgba_src.pixels[4 * i + 3]
			for c in 0..<3 {
				want := image.blend(rgba_src.pixels[4 * i + c], a, u8(0))
				testing.expect_value(t, qoi_premul.pixels[4 * i + c], want)
			}
			testing.expect_value(t, qoi_premul.pixels[4 * i + 3], a)
		}
	}

	bmp_rt, bmp_rt_err := bmp.load_from_bytes(bmp_rgba[:])
	defer image.destroy(bmp_rt)
	if testing.expect_value(t, bmp_rt_err, nil) {
		testing.expect_value(t, bmp_rt.channels, 4)
		testing.expect(t, bytes.equal(bmp_rt.pixels[:], rgba_src.pixels[:]))
	}

	testing.expect_value(t, image.which_bytes(transmute([]u8)string(ppm_rgb)), image.Which_File_Type.NetPBM)
}

@(test)
image_options_grayscale_and_indexed_composition :: proc(t: ^testing.T) {
	tga_gray := make_test_tga_grayscale()
	defer delete(tga_gray)

	g_exp, err := tga.load_from_bytes(tga_gray[:])
	defer image.destroy(g_exp)
	if testing.expect_value(t, err, nil) {
		testing.expect_value(t, g_exp.channels, 3)
		testing.expect(t, bytes.equal(g_exp.pixels[:6], []u8{10, 10, 10, 20, 20, 20}))
	}

	g_keep, g_keep_err := tga.load_from_bytes(tga_gray[:], {.do_not_expand_grayscale, .alpha_add_if_missing})
	defer image.destroy(g_keep)
	if testing.expect_value(t, g_keep_err, nil) {
		testing.expect_value(t, g_keep.channels, 2)
		testing.expect(t, bytes.equal(g_keep.pixels[:], []u8{10, 255, 20, 255, 30, 255, 40, 255}))
	}

	for depth in ([?]u8{15, 16, 24, 32}) {
		for rle in ([?]bool{false, true}) {
			tga_pal := make_test_tga_colormapped(depth, rle)
			defer delete(tga_pal)

			pal_img, pal_err := tga.load_from_bytes(tga_pal[:])
			defer image.destroy(pal_img)
			if testing.expectf(t, pal_err == nil, "tga pal depth=%v rle=%v: %v", depth, rle, pal_err) {
				want_ch := 4 if depth == 32 else 3
				testing.expect_value(t, pal_img.channels, want_ch)
				if depth == 32 {
					testing.expect(t, bytes.equal(pal_img.pixels[:8], []u8{10, 20, 30, 128, 10, 20, 30, 128}))
				} else if depth == 24 {
					testing.expect(t, bytes.equal(pal_img.pixels[:6], []u8{10, 20, 30, 10, 20, 30}))
				} else {
					testing.expect(t, bytes.equal(pal_img.pixels[:3], []u8{248, 0, 0}))
				}
			}

			idx_img, idx_err := tga.load_from_bytes(tga_pal[:], {.do_not_expand_indexed})
			defer image.destroy(idx_img)
			if testing.expectf(t, idx_err == nil, "tga idx depth=%v rle=%v: %v", depth, rle, idx_err) {
				testing.expect_value(t, idx_img.channels, 1)
				testing.expect(t, bytes.equal(idx_img.pixels[:], []u8{0, 0, 1, 2}))
			}
		}
	}

	for top_down in ([?]bool{false, true}) {
		bmp_idx := make_test_bmp_indexed8(top_down)
		defer delete(bmp_idx)

		idx_img, idx_err := bmp.load_from_bytes(bmp_idx[:], {.do_not_expand_indexed})
		defer image.destroy(idx_img)
		if testing.expect_value(t, idx_err, nil) {
			testing.expect_value(t, idx_img.channels, 1)
			want := []u8{0, 1, 2, 2, 0, 1} if top_down else []u8{2, 0, 1, 0, 1, 2}
			testing.expect(t, bytes.equal(idx_img.pixels[:], want))
		}
	}

	bmp_rle := make_test_bmp_rle8()
	defer delete(bmp_rle)
	rle_idx, rle_idx_err := bmp.load_from_bytes(bmp_rle[:], {.do_not_expand_indexed})
	defer image.destroy(rle_idx)
	if testing.expect_value(t, rle_idx_err, nil) {
		testing.expect_value(t, rle_idx.channels, 1)
		testing.expect(t, bytes.equal(rle_idx.pixels[:], []u8{0, 0, 0, 2, 1, 1, 0, 0}))
	}

	P4 :: "P4\n10 1\n\xaa\x80"
	p4_img, p4_err := pbm.load_from_bytes(transmute([]u8)string(P4), {.do_not_expand_grayscale})
	defer image.destroy(p4_img)
	if testing.expect_value(t, p4_err, nil) {
		testing.expect_value(t, p4_img.channels, 1)
		testing.expect(t, bytes.equal(p4_img.pixels[:], []u8{1, 0, 1, 0, 1, 0, 1, 0, 1, 0}))
	}

	PAM_GA :: "P7\nWIDTH 2\nHEIGHT 1\nDEPTH 2\nMAXVAL 255\nTUPLTYPE GRAYSCALE_ALPHA\nENDHDR\n\xc8\x80\x64\xff"
	ga_premul, ga_err := pbm.load_from_bytes(transmute([]u8)string(PAM_GA), {.do_not_expand_grayscale, .alpha_premultiply})
	defer image.destroy(ga_premul)
	if testing.expect_value(t, ga_err, nil) {
		testing.expect_value(t, ga_premul.channels, 2)
		testing.expect(t, bytes.equal(ga_premul.pixels[:], []u8{image.blend(u8(0xc8), u8(0x80), u8(0)), 0x80, 0x64, 0xff}))
	}

	ga_drop, ga_drop_err := pbm.load_from_bytes(transmute([]u8)string(PAM_GA), {.do_not_expand_grayscale, .alpha_premultiply, .alpha_drop_if_present})
	defer image.destroy(ga_drop)
	if testing.expect_value(t, ga_drop_err, nil) {
		testing.expect_value(t, ga_drop.channels, 1)
		testing.expect(t, bytes.equal(ga_drop.pixels[:], []u8{image.blend(u8(0xc8), u8(0x80), u8(0)), 0x64}))
	}

	ga_png_raw := []u8{0, 200, 128, 100, 255}
	ga_png := png_test_build_fixture(2, 1, 8, 4, 0, ga_png_raw, nil)
	defer delete(ga_png)

	png_ga_drop, png_ga_err := png.load_from_bytes(ga_png[:], {.do_not_expand_grayscale, .alpha_premultiply, .alpha_drop_if_present})
	defer image.destroy(png_ga_drop)
	if testing.expect_value(t, png_ga_err, nil) {
		testing.expect_value(t, png_ga_drop.channels, 1)
		testing.expect(t, bytes.equal(png_ga_drop.pixels[:], []u8{image.blend(u8(200), u8(128), u8(0)), 100}))
	}
}

@(test)
png_canonical_16bit_background :: proc(t: ^testing.T) {
	Case :: struct {
		depth:      u8,
		color_type: u8,
		raw:        []u8,
		bkgd:       []u8,
		want_bg:    image.RGB_Pixel_16,
	}
	cases := []Case{
		{1,  0, {0, 0x80},                                     {0, 1},                         {0xFFFF, 0xFFFF, 0xFFFF}},
		{2,  0, {0, 0x40},                                     {0, 1},                         {0x5555, 0x5555, 0x5555}},
		{2,  0, {0, 0x80},                                     {0, 2},                         {0xAAAA, 0xAAAA, 0xAAAA}},
		{4,  0, {0, 0xA0},                                     {0, 0x0A},                      {0xAAAA, 0xAAAA, 0xAAAA}},
		{8,  0, {0, 0x12},                                     {0, 0x12},                      {0x1212, 0x1212, 0x1212}},
		{16, 0, {0, 0x12, 0x34},                               {0x12, 0x34},                   {0x1234, 0x1234, 0x1234}},
		{8,  2, {0, 0x10, 0x20, 0x30},                         {0, 0x10, 0, 0x20, 0, 0x30},    {0x1010, 0x2020, 0x3030}},
		{16, 2, {0, 0x10, 0x11, 0x20, 0x22, 0x30, 0x33},       {0x10, 0x11, 0x20, 0x22, 0x30, 0x33}, {0x1011, 0x2022, 0x3033}},
	}
	for c in cases {
		chunks := []Png_Test_Chunk{{"bKGD", c.bkgd}}
		data := png_test_build_fixture(1, 1, c.depth, c.color_type, 0, c.raw, chunks)
		defer delete(data)

		img, err := png.load_from_bytes(data[:])
		defer image.destroy(img)
		if testing.expectf(t, err == nil, "depth=%v ct=%v: %v", c.depth, c.color_type, err) {
			bg, ok := img.background.?
			testing.expectf(t, ok && bg == c.want_bg, "depth=%v ct=%v: got bg=%v (ok=%v), want %v", c.depth, c.color_type, bg, ok, c.want_bg)
		}
	}

	pal_raw := []u8{0, 0}
	pal_chunks := []Png_Test_Chunk{
		{"PLTE", {0x12, 0x34, 0x56}},
		{"bKGD", {0}},
	}
	pal_png := png_test_build_fixture(1, 1, 8, 3, 0, pal_raw, pal_chunks)
	defer delete(pal_png)
	pal_img, pal_err := png.load_from_bytes(pal_png[:])
	defer image.destroy(pal_img)
	if testing.expect_value(t, pal_err, nil) {
		bg, ok := pal_img.background.?
		testing.expect(t, ok && bg == image.RGB_Pixel_16{0x1212, 0x3434, 0x5656})
	}
}

@(test)
image_non_zeroed_junk_allocator :: proc(t: ^testing.T) {
	ja := Junk_Allocator{backing = context.allocator, fill = 0xA5}
	junk := junk_allocator(&ja)

	rgb_src := png_save_test_image(7, 5, 3, 8)
	defer delete(rgb_src.pixels)
	rgba_src := png_save_test_image(7, 5, 4, 8)
	defer delete(rgba_src.pixels)
	rgba16_src := png_save_test_image(5, 4, 4, 16)
	defer delete(rgba16_src.pixels)

	check_save_pair :: proc(t: ^testing.T, name: string, save_proc: proc(^[dynamic]u8, ^image.Image, image.Options, runtime.Allocator) -> image.Error, src: ^image.Image, junk: runtime.Allocator) -> [dynamic]u8 {
		clean_out, junk_out: [dynamic]u8
		defer delete(junk_out)
		e1 := save_proc(&clean_out, src, {}, context.allocator)
		e2 := save_proc(&junk_out, src, {}, junk)
		testing.expectf(t, e1 == nil && e2 == nil, "%s save: clean=%v junk=%v", name, e1, e2)
		testing.expectf(t, bytes.equal(clean_out[:], junk_out[:]), "%s save differs under junk allocator", name)
		return clean_out
	}

	png_save_wrap :: proc(out: ^[dynamic]u8, img: ^image.Image, opts: image.Options, allocator: runtime.Allocator) -> image.Error {
		return png.save_to_buffer(out, img, opts, allocator = allocator)
	}

	bmp_rgb  := check_save_pair(t, "bmp rgb",  bmp.save_to_buffer, &rgb_src,  junk)
	bmp_rgba := check_save_pair(t, "bmp rgba", bmp.save_to_buffer, &rgba_src, junk)
	bng_rgba := check_save_pair(t, "bng rgba", bng.save_to_buffer, &rgba_src, junk)
	png_rgb  := check_save_pair(t, "png rgb",  png_save_wrap,      &rgb_src,  junk)
	png_rgba := check_save_pair(t, "png rgba16", png_save_wrap,    &rgba16_src, junk)
	qoi_rgb  := check_save_pair(t, "qoi rgb",  qoi.save_to_buffer, &rgb_src,  junk)
	qoi_rgba := check_save_pair(t, "qoi rgba", qoi.save_to_buffer, &rgba_src, junk)
	tga_rgb  := check_save_pair(t, "tga rgb",  tga.save_to_buffer, &rgb_src,  junk)
	tga_rgba := check_save_pair(t, "tga rgba", tga.save_to_buffer, &rgba_src, junk)
	defer {
		delete(bmp_rgb)
		delete(bmp_rgba)
		delete(bng_rgba)
		delete(png_rgb)
		delete(png_rgba)
		delete(qoi_rgb)
		delete(qoi_rgba)
		delete(tga_rgb)
		delete(tga_rgba)
	}

	jpg_clean, jpg_junk: [dynamic]u8
	defer {
		delete(jpg_clean)
		delete(jpg_junk)
	}
	testing.expect_value(t, jpeg.save_to_buffer(&jpg_clean, &rgb_src), nil)
	{
		context.allocator = junk
		testing.expect_value(t, jpeg.save_to_buffer(&jpg_junk, &rgb_src, allocator = junk), nil)
	}
	testing.expect(t, bytes.equal(jpg_clean[:], jpg_junk[:]))

	bmp_rle  := make_test_bmp_rle8()
	tga_pal  := make_test_tga_colormapped(32, true)
	adam7    := png_test_build_fixture(2, 2, 8, 0, 1, []u8{0, 10, 0, 20, 0, 30, 40}, nil)
	ppm_bin  := "P6\n2 2\n255\n\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c"
	defer {
		delete(bmp_rle)
		delete(tga_pal)
		delete(adam7)
	}

	Load_Case :: struct {
		name:   string,
		data:   []u8,
		loader: Context_Loader,
		opts:   image.Options,
	}
	load_cases := []Load_Case{
		{"bmp-rgb",       bmp_rgb[:],                   bmp_context_loader,  {.alpha_add_if_missing}},
		{"bmp-rgba",      bmp_rgba[:],                  bmp_context_loader,  {.alpha_premultiply}},
		{"bmp-rle8",      bmp_rle[:],                   bmp_context_loader,  {}},
		{"bng-rgba",      bng_rgba[:],                  bng_context_loader,  {}},
		{"jpg-rgb",       jpg_clean[:],                 jpeg_context_loader, {}},
		{"pbm-p6",        transmute([]u8)string(ppm_bin), pbm_context_loader, {.alpha_add_if_missing}},
		{"png-rgb",       png_rgb[:],                   png_context_loader,  {.alpha_add_if_missing}},
		{"png-rgba16",    png_rgba[:],                  png_context_loader,  {.alpha_premultiply}},
		{"png-adam7",     adam7[:],                     png_context_loader,  {}},
		{"qoi-rgb",       qoi_rgb[:],                   qoi_context_loader,  {.alpha_add_if_missing}},
		{"qoi-rgba",      qoi_rgba[:],                  qoi_context_loader,  {.alpha_premultiply}},
		{"tga-rgb",       tga_rgb[:],                   tga_context_loader,  {.alpha_add_if_missing}},
		{"tga-rgba",      tga_rgba[:],                  tga_context_loader,  {.alpha_premultiply}},
		{"tga-pal32-rle", tga_pal[:],                   tga_context_loader,  {}},
	}

	for c in load_cases {
		clean_img, e1 := load_with_loader(c.data, c.loader, c.opts, context.allocator)
		junk_img,  e2 := load_with_loader(c.data, c.loader, c.opts, junk)
		defer {
			image.destroy(clean_img)
			image.destroy(junk_img)
		}
		if testing.expectf(t, e1 == nil && e2 == nil, "%s load: clean=%v junk=%v", c.name, e1, e2) {
			testing.expectf(t, bytes.equal(clean_img.pixels[:], junk_img.pixels[:]), "%s load pixels differ under junk allocator", c.name)
		}
	}

	g_clean := png_save_test_image(5, 3, 1, 8)
	g_junk  := png_save_test_image(5, 3, 1, 8)
	g_junk.pixels.allocator = junk
	defer {
		delete(g_clean.pixels)
		delete(g_junk.pixels)
	}
	pal_rgb: [256]image.RGB_Pixel
	for &p, i in pal_rgb {
		p = {u8(i), u8(255 - i), u8(i * 3)}
	}
	testing.expect(t, image.apply_palette(&g_clean, pal_rgb))
	testing.expect(t, image.apply_palette(&g_junk, pal_rgb))
	testing.expect(t, bytes.equal(g_clean.pixels[:], g_junk.pixels[:]))
}

@(test)
image_hostile_and_api_edge_cases :: proc(t: ^testing.T) {
	bad_dim := image.Image{width = -2, height = -2, channels = 4, depth = 8}
	resize(&bad_dim.pixels, 16)
	defer delete(bad_dim.pixels)
	out: [dynamic]u8
	defer delete(out)

	testing.expect_value(t, bmp.save_to_buffer(&out, &bad_dim), image.Error(.Invalid_Input_Image))
	testing.expect_value(t, bng.save_to_buffer(&out, &bad_dim), image.Error(.Invalid_Input_Image))
	testing.expect_value(t, qoi.save_to_buffer(&out, &bad_dim), image.Error(.Invalid_Input_Image))
	testing.expect_value(t, tga.save_to_buffer(&out, &bad_dim), image.Error(.Invalid_Input_Image))

	bmp_min := image.BMP_Header{
		magic        = .Bitmap,
		size         = 54,
		pixel_offset = 54,
		info_size    = .V3,
		width        = i32le(min(i32)),
		height       = 1,
		planes       = 1,
		bpp          = 24,
		compression  = .RGB,
	}
	bmp_min_bytes := transmute([size_of(image.BMP_Header)]u8)bmp_min
	img, err := bmp.load_from_bytes(bmp_min_bytes[:54])
	testing.expect(t, err == .Image_Dimensions_Too_Large && img == nil)

	bmp_underflow := make_test_bmp_rle8()
	defer delete(bmp_underflow)
	bmp_underflow[2] = 10
	bmp_underflow[3] = 0
	bmp_underflow[4] = 0
	bmp_underflow[5] = 0
	img, err = bmp.load_from_bytes(bmp_underflow[:])
	testing.expect(t, err == .Corrupt && img == nil)

	bmp_trunc_delta: [dynamic]u8
	defer delete(bmp_trunc_delta)
	delta_hdr := image.BMP_Header{
		magic        = .Bitmap,
		size         = 54 + 4 + 2,
		pixel_offset = 54 + 4,
		info_size    = .V3,
		width        = 2,
		height       = 2,
		planes       = 1,
		bpp          = 8,
		compression  = .RLE8,
		colors_used  = 1,
	}
	delta_bytes := transmute([size_of(image.BMP_Header)]u8)delta_hdr
	append(&bmp_trunc_delta, ..delta_bytes[:54])
	append(&bmp_trunc_delta, 0, 0, 0, 0, 0, 2)
	img, err = bmp.load_from_bytes(bmp_trunc_delta[:])
	testing.expect(t, err == .Corrupt && img == nil)

	tga_zero := image.TGA_Header{data_type_code = .Uncompressed_RGB, dimensions = {0, 4}, bits_per_pixel = 24}
	tga_zero_bytes := transmute([size_of(image.TGA_Header)]u8)tga_zero
	img, err = tga.load_from_bytes(tga_zero_bytes[:])
	testing.expect(t, err == .Invalid_Image_Dimensions && img == nil)

	tga_oob := make_test_tga_colormapped(24, false)
	defer delete(tga_oob)
	tga_oob[len(tga_oob) - 1] = 200
	img, err = tga.load_from_bytes(tga_oob[:])
	testing.expect(t, err == .Corrupt && img == nil)

	qoi_ovf := image.QOI_Header{magic = image.QOI_Magic, width = 0x10000, height = 0x10000, channels = 4, color_space = .sRGB}
	qoi_ovf_bytes := transmute([size_of(image.QOI_Header)]u8)qoi_ovf
	img, err = qoi.load_from_bytes(qoi_ovf_bytes[:])
	testing.expect(t, err == .Image_Dimensions_Too_Large && img == nil)

	P4_SHORT :: "P4\n10 2\n\xaa\x80\xaa"
	img, err = pbm.load_from_bytes(transmute([]u8)string(P4_SHORT))
	testing.expect(t, err != nil && img == nil)

	P6_HUGE :: "P6\n100000 100000\n255\n"
	img, err = pbm.load_from_bytes(transmute([]u8)string(P6_HUGE))
	testing.expect(t, err == .Image_Dimensions_Too_Large && img == nil)
}
