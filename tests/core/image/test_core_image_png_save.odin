package test_core_image

import "base:runtime"
import "core:bytes"
import "core:compress"
import "core:compress/deflate"
import "core:image"
import "core:image/png"
import "core:math"
import "core:mem"
import "core:testing"
import "core:time"

@(test)
png_save_matrix :: proc(t: ^testing.T) {
	levels := [?]deflate.Deflate_Level{.Stored, .Level_1, .Default, .Best}
	widths := [?]int{1, 2, 3, 17}

	for channels in 1..=4 {
		for depth in ([?]int{8, 16}) {
			for width in widths {
				img := png_save_test_image(width, 13, channels, depth)
				defer delete(img.pixels)

				for filter in png.Filter_Strategy {
					for level in levels {
						expect_png_save_roundtrip(t, &img, level, filter)
					}
				}
			}
		}
	}
}

@(test)
png_save_invalid :: proc(t: ^testing.T) {
	buf: [dynamic]u8
	defer delete(buf)

	img := png_save_test_image(4, 4, 3, 8)
	defer delete(img.pixels)

	testing.expect_value(t, png.save(&buf, nil), image.Error(.Invalid_Input_Image))
	testing.expect_value(t, png.save(nil, &img), image.Error(.Invalid_Output))

	bad := img
	bad.width = 0
	testing.expect_value(t, png.save(&buf, &bad), image.Error(.Invalid_Image_Dimensions))

	bad = img
	bad.height = 0
	testing.expect_value(t, png.save(&buf, &bad), image.Error(.Invalid_Image_Dimensions))

	bad = img
	bad.channels = 0
	testing.expect_value(t, png.save(&buf, &bad), image.Error(.Invalid_Number_Of_Channels))

	bad = img
	bad.channels = 5
	testing.expect_value(t, png.save(&buf, &bad), image.Error(.Invalid_Number_Of_Channels))

	bad = img
	bad.depth = 1
	testing.expect_value(t, png.save(&buf, &bad), image.Error(.Invalid_Image_Depth))

	bad = img
	bad.depth = 32
	testing.expect_value(t, png.save(&buf, &bad), image.Error(.Invalid_Image_Depth))

	bad = img
	bad.width = 5
	testing.expect_value(t, png.save(&buf, &bad), image.Error(.Invalid_Input_Image))

	testing.expect_value(t, png.save(&buf, &img, filter = png.Filter_Strategy(6)), image.Error(.Unsupported_Option))
}

@(test)
png_save_low_bit_and_paletted :: proc(t: ^testing.T) {
	widths     := [?]int{1, 2, 3, 5, 7, 8, 9, 17}
	heights    := [?]int{1, 2, 7}
	interlaces := [?]image.PNG_Interlace_Method{.None, .Adam7}

	for bit_depth in ([?]u8{1, 2, 4, 8}) {
		max_entries := min(1 << uint(bit_depth), 19)
		entries     := make([]png.PLTE_Entry, max_entries)
		alphas      := make([]u8, max_entries)
		defer delete(entries)
		defer delete(alphas)
		for i in 0..<max_entries {
			entries[i] = {u8((i * 37 + 11) & 0xFF), u8((i * 73 + 29) & 0xFF), u8((i * 109 + 53) & 0xFF)}
			alphas[i]  = u8(0 if i == 0 else (255 if i == max_entries - 1 else (i * 41) & 0xFF))
		}

		plte_chunk, plte_err := png.make_plte(entries)
		defer png.chunk_destroy(plte_chunk)
		testing.expect_value(t, plte_err, nil)

		trns_chunk, trns_err := png.make_trns(alphas[:max(1, max_entries - 1)])
		defer png.chunk_destroy(trns_chunk)
		testing.expect_value(t, trns_err, nil)

		for with_trns in ([?]bool{false, true}) {
			chunks := []png.Chunk{trns_chunk, plte_chunk} if with_trns else []png.Chunk{plte_chunk}

			for w in widths {
				for h in heights {
					img := image.Image{width = w, height = h, channels = 1, depth = 8}
					resize(&img.pixels, w * h)
					defer delete(img.pixels)
					for y in 0..<h {
						for x in 0..<w {
							img.pixels[y * w + x] = u8((x * 5 + y * 3) % max_entries)
						}
					}

					for interlace in interlaces {
						buf: [dynamic]u8
						defer delete(buf)

						opts := png.Save_Options{
							interlace = interlace,
							bit_depth = bit_depth,
							chunks    = chunks,
						}
						save_err := png.save(&buf, &img, {}, .Default, .Adaptive, opts)
						testing.expectf(t, save_err == nil, "paletted b=%v %vx%v trns=%v interlace=%v: %v", bit_depth, w, h, with_trns, interlace, save_err)
						if save_err != nil {
							continue
						}

						raw_out, raw_err := png.load(buf[:], {.do_not_expand_channels, .return_metadata})
						defer png.destroy(raw_out)
						if testing.expectf(t, raw_err == nil, "paletted raw load b=%v %vx%v: %v", bit_depth, w, h, raw_err) {
							info := raw_out.metadata.(^image.PNG_Info)
							testing.expect_value(t, info.header.bit_depth, bit_depth)
							testing.expect_value(t, info.header.color_type, image.PNG_Color_Type{.Paletted, .Color})
							testing.expect_value(t, info.header.interlace_method, interlace)
							testing.expect(t, bytes.equal(raw_out.pixels[:], img.pixels[:]))
						}

						exp_out, exp_err := png.load(buf[:])
						defer png.destroy(exp_out)
						if testing.expectf(t, exp_err == nil, "paletted expand load b=%v %vx%v: %v", bit_depth, w, h, exp_err) {
							want_ch := 4 if with_trns else 3
							testing.expect_value(t, exp_out.channels, want_ch)
							for i in 0..<w * h {
								idx := int(img.pixels[i])
								c   := entries[idx]
								if with_trns {
									a := alphas[idx] if idx < len(trns_chunk.data) else u8(255)
									testing.expect_value(t, exp_out.pixels[i * 4 + 0], c.r)
									testing.expect_value(t, exp_out.pixels[i * 4 + 1], c.g)
									testing.expect_value(t, exp_out.pixels[i * 4 + 2], c.b)
									testing.expect_value(t, exp_out.pixels[i * 4 + 3], a)
								} else {
									testing.expect_value(t, exp_out.pixels[i * 3 + 0], c.r)
									testing.expect_value(t, exp_out.pixels[i * 3 + 1], c.g)
									testing.expect_value(t, exp_out.pixels[i * 3 + 2], c.b)
								}
							}
						}
					}
				}
			}
		}
	}

	scale_table := [5]u8{0, 0xFF, 0x55, 0, 0x11}
	for bit_depth in ([?]u8{1, 2, 4}) {
		levels := 1 << uint(bit_depth)
		scale  := scale_table[bit_depth]
		key    := u16(levels - 1)
		trns_g, trns_g_err := png.make_trns(key)
		defer png.chunk_destroy(trns_g)
		testing.expect_value(t, trns_g_err, nil)

		for w in widths {
			for h in heights {
				img := image.Image{width = w, height = h, channels = 1, depth = 8}
				resize(&img.pixels, w * h)
				defer delete(img.pixels)
				for y in 0..<h {
					for x in 0..<w {
						sample := u8((x * 3 + y * 5) % levels)
						img.pixels[y * w + x] = sample * scale
					}
				}

				for interlace in interlaces {
					for with_trns in ([?]bool{false, true}) {
						buf: [dynamic]u8
						defer delete(buf)
						chunks := []png.Chunk{trns_g} if with_trns else nil
						opts   := png.Save_Options{interlace = interlace, bit_depth = bit_depth, chunks = chunks}
						save_err := png.save(&buf, &img, {}, .Default, .Adaptive, opts)
						testing.expectf(t, save_err == nil, "gray b=%v %vx%v trns=%v interlace=%v: %v", bit_depth, w, h, with_trns, interlace, save_err)
						if save_err != nil {
							continue
						}

						out, load_err := png.load(buf[:], {.do_not_expand_grayscale, .return_metadata})
						defer png.destroy(out)
						if testing.expectf(t, load_err == nil, "gray load b=%v %vx%v: %v", bit_depth, w, h, load_err) {
							info := out.metadata.(^image.PNG_Info)
							testing.expect_value(t, info.header.bit_depth, bit_depth)
							testing.expect_value(t, info.header.color_type, image.PNG_Color_Type{})
							testing.expect_value(t, info.header.interlace_method, interlace)
							if !with_trns {
								testing.expect_value(t, out.channels, 1)
								testing.expect(t, bytes.equal(out.pixels[:], img.pixels[:]))
							} else {
								testing.expect_value(t, out.channels, 2)
								key_scaled := u8(key) * scale
								for i in 0..<w * h {
									want_a := u8(0) if img.pixels[i] == key_scaled else u8(255)
									testing.expect_value(t, out.pixels[i * 2 + 0], img.pixels[i])
									testing.expect_value(t, out.pixels[i * 2 + 1], want_a)
								}
							}
						}
					}
				}
			}
		}
	}

	for depth in ([?]int{8, 16}) {
		gray := png_save_test_image(9, 7, 1, depth)
		defer delete(gray.pixels)
		g_key := u16(0x0042) if depth == 8 else u16(0x4219)
		if depth == 8 {
			gray.pixels[0] = u8(g_key)
			gray.pixels[17] = u8(g_key)
		} else {
			mem.slice_data_cast([]u16, gray.pixels[:])[0]  = g_key
			mem.slice_data_cast([]u16, gray.pixels[:])[17] = g_key
		}
		trns_g, err_g := png.make_trns(g_key)
		defer png.chunk_destroy(trns_g)
		testing.expect_value(t, err_g, nil)

		rgb := png_save_test_image(9, 7, 3, depth)
		defer delete(rgb.pixels)
		rgb_key := [3]u16{0x12, 0x34, 0x56} if depth == 8 else [3]u16{0x1234, 0x5678, 0x9ABC}
		if depth == 8 {
			rgb.pixels[0] = u8(rgb_key[0])
			rgb.pixels[1] = u8(rgb_key[1])
			rgb.pixels[2] = u8(rgb_key[2])
		} else {
			p16 := mem.slice_data_cast([]u16, rgb.pixels[:])
			p16[0] = rgb_key[0]
			p16[1] = rgb_key[1]
			p16[2] = rgb_key[2]
		}
		trns_rgb, err_rgb := png.make_trns(rgb_key)
		defer png.chunk_destroy(trns_rgb)
		testing.expect_value(t, err_rgb, nil)

		for interlace in interlaces {
			g_buf: [dynamic]u8
			defer delete(g_buf)
			testing.expect_value(t, png.save(&g_buf, &gray, {}, .Default, .Adaptive, {interlace = interlace, chunks = {trns_g}}), nil)
			g_out, g_load_err := png.load(g_buf[:], {.do_not_expand_grayscale})
			defer png.destroy(g_out)
			if testing.expect_value(t, g_load_err, nil) {
				testing.expect_value(t, g_out.channels, 2)
				testing.expect_value(t, g_out.depth, depth)
				if depth == 8 {
					testing.expect_value(t, g_out.pixels[1], u8(0))
					testing.expect_value(t, g_out.pixels[17 * 2 + 1], u8(0))
				} else {
					ga16 := mem.slice_data_cast([]image.GA_Pixel_16, g_out.pixels[:])
					testing.expect_value(t, ga16[0].g, u16(0))
					testing.expect_value(t, ga16[17].g, u16(0))
				}
			}

			r_buf: [dynamic]u8
			defer delete(r_buf)
			testing.expect_value(t, png.save(&r_buf, &rgb, {}, .Default, .Adaptive, {interlace = interlace, chunks = {trns_rgb}}), nil)
			r_out, r_load_err := png.load(r_buf[:])
			defer png.destroy(r_out)
			if testing.expect_value(t, r_load_err, nil) {
				testing.expect_value(t, r_out.channels, 4)
				testing.expect_value(t, r_out.depth, depth)
				if depth == 8 {
					testing.expect_value(t, r_out.pixels[3], u8(0))
				} else {
					rgba16 := mem.slice_data_cast([]image.RGBA_Pixel_16, r_out.pixels[:])
					testing.expect_value(t, rgba16[0].a, u16(0))
				}
			}
		}
	}
}

@(test)
png_save_adam7_all_modes :: proc(t: ^testing.T) {
	dims := [?][2]int{{1, 1}, {1, 5}, {5, 1}, {2, 2}, {3, 3}, {7, 9}, {17, 13}}

	for channels in 1..=4 {
		for depth in ([?]int{8, 16}) {
			for dim in dims {
				img := png_save_test_image(dim[0], dim[1], channels, depth)
				defer delete(img.pixels)

				for filter in png.Filter_Strategy {
					buf: [dynamic]u8
					defer delete(buf)

					save_err := png.save(&buf, &img, {}, .Default, filter, {interlace = .Adam7})
					testing.expectf(t, save_err == nil, "adam7 %vx%vx%v@%v %v: %v", dim[0], dim[1], channels, depth, filter, save_err)
					if save_err != nil {
						continue
					}

					out, load_err := png.load(buf[:], {.do_not_expand_channels, .return_metadata})
					defer png.destroy(out)
					if testing.expectf(t, load_err == nil, "adam7 load %vx%vx%v@%v %v: %v", dim[0], dim[1], channels, depth, filter, load_err) {
						info := out.metadata.(^image.PNG_Info)
						testing.expect_value(t, info.header.interlace_method, image.PNG_Interlace_Method.Adam7)
						testing.expect(t, bytes.equal(out.pixels[:], img.pixels[:]))
						expect_stream_loads(t, "png_save_adam7", buf[:], png_context_loader, {.do_not_expand_channels}, out, load_err)
					}
				}
			}
		}
	}
}

@(test)
png_save_strategies :: proc(t: ^testing.T) {
	rgba := png_save_test_image(19, 13, 4, 8)
	defer delete(rgba.pixels)

	for strategy in deflate.Strategy {
		for interlace in ([?]image.PNG_Interlace_Method{.None, .Adam7}) {
			buf: [dynamic]u8
			defer delete(buf)

			save_err := png.save(&buf, &rgba, {}, .Level_6, .Adaptive, {strategy = strategy, interlace = interlace})
			testing.expectf(t, save_err == nil, "strategy=%v interlace=%v: %v", strategy, interlace, save_err)
			if save_err != nil {
				continue
			}

			out, load_err := png.load(buf[:])
			defer png.destroy(out)
			if testing.expect_value(t, load_err, nil) {
				testing.expect(t, bytes.equal(out.pixels[:], rgba.pixels[:]))
			}
		}
	}
}

@(test)
png_save_chunk_builders_and_ordering :: proc(t: ^testing.T) {
	entries := [?]png.PLTE_Entry{
		{10, 20, 30},
		{40, 50, 60},
		{200, 150, 100},
		{255, 255, 255},
	}
	alphas := [?]u8{0, 128, 255}

	img := image.Image{width = 6, height = 5, channels = 1, depth = 8}
	resize(&img.pixels, 30)
	defer delete(img.pixels)
	for i in 0..<30 {
		img.pixels[i] = u8(i % len(entries))
	}

	c_plte, e1  := png.make_plte(entries[:])
	c_trns, e2  := png.make_trns(alphas[:])
	c_bkgd, e3  := png.make_bkgd(u8(2))
	c_hist, e4  := png.make_hist([]u16{100, 200, 300, 400})
	c_sbit, e5  := png.make_sbit([]u8{8, 8, 8})
	c_gama, e6  := png.make_gamma(0.45455)
	c_chrm, e7  := png.make_chrm({
		w = {0.3127, 0.3290},
		r = {0.6400, 0.3300},
		g = {0.3000, 0.6000},
		b = {0.1500, 0.0600},
	})
	iccp_payload := []u8{0, 0, 0, 128, 0, 0, 0, 0, 0, 0, 0, 0, 'm', 'n', 't', 'r', 'R', 'G', 'B', ' ', 'X', 'Y', 'Z', ' '}
	c_iccp, e8  := png.make_iccp("Test Profile", iccp_payload)
	c_cicp, e9  := png.make_cicp({1, 13, 0, 1})
	c_mdcv, e10 := png.make_mdcv({
		r             = {0.6800, 0.3200},
		g             = {0.2650, 0.6900},
		b             = {0.1500, 0.0600},
		w             = {0.3127, 0.3290},
		max_luminance = 1000.0,
		min_luminance = 0.0050,
	})
	c_clli, e11 := png.make_clli({
		max_content_light_level       = 1000.0,
		max_frame_average_light_level = 400.0,
	})
	c_phys, e12 := png.make_phys({ppu_x = 2835, ppu_y = 2835, unit = .Meter})
	t_val, _    := time.datetime_to_time(2026, 12, 16, 10, 30, 45)
	c_time, e13 := png.make_time(t_val)
	exif_be     := []u8{'M', 'M', 0, 42, 0, 0, 0, 8}
	c_exif, e14 := png.make_exif(exif_be)
	c_text, e15 := png.make_text("Author", "Odin Test")
	c_ztxt, e16 := png.make_ztxt("Comment", "Compressed comment payload repeated repeated repeated")
	c_itxt1, e17 := png.make_itxt({
		keyword           = "Description",
		language          = "en-US",
		keyword_localized = "Description",
		text              = "Hello UTF-8 \xc3\xa9",
	}, compressed = false)
	c_itxt2, e18 := png.make_itxt({
		keyword           = "Title",
		language          = "ja",
		keyword_localized = "\xe3\x82\xbf\xe3\x82\xa4\xe3\x83\x88\xe3\x83\xab",
		text              = "Compressed UTF-8 \xe6\x97\xa5\xe6\x9c\xac\xe8\xaa\x9e",
	}, compressed = true)
	splt8_entries := [?]png.sPLT_Entry_8{
		{color = {4, 5, 6, 128}, frequency = 20},
		{color = {1, 2, 3, 255}, frequency = 10},
	}
	splt16_entries := [?]png.sPLT_Entry_16{
		{color = {1000, 2000, 3000, 65535}, frequency = 5},
	}
	c_splt1, e19 := png.make_splt({name = "pal8",  depth = 8,  entries = splt8_entries[:]})
	c_splt2, e20 := png.make_splt({name = "pal16", depth = 16, entries = splt16_entries[:]})
	custom_type  := image.PNG_Chunk_Type('t' << 24 | 'E' << 16 | 'S' << 8 | 't')
	c_cust, e21  := png.make_chunk(custom_type, []u8{1, 2, 3, 4})

	scrambled := [?]png.Chunk{
		c_cust, c_itxt2, c_itxt1, c_ztxt, c_text, c_exif, c_time,
		c_splt2, c_splt1, c_phys, c_trns, c_hist, c_bkgd,
		c_plte,
		c_sbit, c_clli, c_mdcv, c_cicp, c_iccp, c_chrm, c_gama,
	}
	defer png.chunks_destroy(scrambled[:])

	errs := [?]image.Error{e1, e2, e3, e4, e5, e6, e7, e8, e9, e10, e11, e12, e13, e14, e15, e16, e17, e18, e19, e20, e21}
	for e, idx in errs {
		testing.expectf(t, e == nil, "builder %v failed: %v", idx + 1, e)
	}

	encoded: [dynamic]u8
	defer delete(encoded)
	save_err := png.save(&encoded, &img, {}, .Default, .Adaptive, {bit_depth = 2, chunks = scrambled[:]})
	testing.expect_value(t, save_err, nil)

	loaded, load_err := png.load(encoded[:], {.do_not_expand_channels, .return_metadata})
	defer png.destroy(loaded)
	if !testing.expect_value(t, load_err, nil) {
		return
	}

	testing.expect(t, bytes.equal(loaded.pixels[:], img.pixels[:]))
	bg, has_bg := loaded.background.?
	testing.expect(t, has_bg && bg == [3]u16{200 * 0x0101, 150 * 0x0101, 100 * 0x0101})

	info := loaded.metadata.(^image.PNG_Info)
	testing.expect_value(t, info.header.bit_depth, u8(2))
	testing.expect_value(t, len(info.chunks), len(scrambled))
	testing.expect_value(t, info.pre_idat_chunk_count, 15)

	ci, ci_ok := png.color_info(info)
	defer png.color_info_destroy(ci)
	testing.expect(t, ci_ok)
	_, is_cicp := ci.space.(png.cICP)
	testing.expect(t, is_cicp)
	testing.expect(t, ci.mdcv != nil && ci.clli != nil)

	text_count := 0
	splt_count := 0
	for c in info.chunks {
		#partial switch c.header.type {
		case .PLTE:
			p, ok := png.plte(c)
			testing.expect(t, ok && p.used == 4 && p.entries[2] == entries[2])
		case .hIST:
			h, ok := png.hist(c)
			testing.expect(t, ok && h.used == 4 && h.entries[3] == 400)
		case .sBIT:
			sb, ok := png.sbit(c)
			testing.expect(t, ok && sb == {8, 8, 8, 0})
		case .gAMA:
			g, ok := png.gamma(c)
			testing.expect(t, ok && abs(g - 0.45455) < 1e-5)
		case .cHRM:
			ch, ok := png.chrm(c)
			testing.expect(t, ok && abs(ch.w.x - 0.3127) < 1e-5 && abs(ch.b.y - 0.0600) < 1e-5)
		case .iCCP:
			ic, ok := png.iccp(c)
			defer png.iccp_destroy(ic)
			testing.expect(t, ok && ic.name == "Test Profile" && bytes.equal(ic.profile, iccp_payload))
		case .cICP:
			cp, ok := png.cicp(c)
			testing.expect(t, ok && cp == {1, 13, 0, 1})
		case .mDCV:
			md, ok := png.mdcv(c)
			testing.expect(t, ok && abs(md.max_luminance - 1000.0) < 1e-4 && abs(md.min_luminance - 0.0050) < 1e-4)
		case .cLLI:
			cl, ok := png.clli(c)
			testing.expect(t, ok && abs(cl.max_content_light_level - 1000.0) < 1e-4 && abs(cl.max_frame_average_light_level - 400.0) < 1e-4)
		case .pHYs:
			ph, ok := png.phys(c)
			testing.expect(t, ok && ph.ppu_x == 2835 && ph.unit == .Meter)
		case .tIME:
			tm, ok := png.core_time(c)
			testing.expect(t, ok && tm == t_val)
		case .eXIf:
			ex, ok := png.exif(c)
			testing.expect(t, ok && ex.byte_order == .big_endian && bytes.equal(ex.data, exif_be))
		case .tEXt, .zTXt, .iTXt:
			tx, ok := png.text(c)
			defer png.text_destroy(tx)
			testing.expect(t, ok)
			text_count += 1
		case .sPLT:
			sp, ok := png.splt(c)
			defer png.splt_destroy(sp)
			testing.expect(t, ok)
			splt_count += 1
		}
	}
	testing.expect_value(t, text_count, 4)
	testing.expect_value(t, splt_count, 2)

	reencoded: [dynamic]u8
	defer delete(reencoded)
	testing.expect_value(t, png.save(&reencoded, loaded, {}, .Default, .Adaptive, {bit_depth = info.header.bit_depth, chunks = info.chunks[:]}), nil)
	reloaded, reload_err := png.load(reencoded[:], {.do_not_expand_channels, .return_metadata})
	defer png.destroy(reloaded)
	if testing.expect_value(t, reload_err, nil) {
		testing.expect(t, bytes.equal(reloaded.pixels[:], img.pixels[:]))
		reinfo := reloaded.metadata.(^image.PNG_Info)
		testing.expect_value(t, len(reinfo.chunks), len(info.chunks))
	}

	rgb := png_save_test_image(4, 4, 3, 8)
	defer delete(rgb.pixels)
	c_srgb, srgb_err    := png.make_srgb(.Relative_colorimetric)
	c_exif_le, exle_err := png.make_exif([]u8{'I', 'I', 42, 0, 8, 0, 0, 0})
	c_bkgd_rgb, bgr_err := png.make_bkgd([3]u16{10, 20, 30})
	rgb_chunks          := [?]png.Chunk{c_exif_le, c_bkgd_rgb, c_srgb}
	defer png.chunks_destroy(rgb_chunks[:])
	testing.expect(t, srgb_err == nil && exle_err == nil && bgr_err == nil)

	rgb_buf: [dynamic]u8
	defer delete(rgb_buf)
	testing.expect_value(t, png.save(&rgb_buf, &rgb, {}, .Default, .Adaptive, {chunks = rgb_chunks[:]}), nil)
	rgb_out, rgb_err := png.load(rgb_buf[:], {.return_metadata})
	defer png.destroy(rgb_out)
	if testing.expect_value(t, rgb_err, nil) {
		rinfo := rgb_out.metadata.(^image.PNG_Info)
		rci, rci_ok := png.color_info(rinfo)
		defer png.color_info_destroy(rci)
		testing.expect(t, rci_ok)
		sv, is_srgb := rci.space.(png.sRGB)
		testing.expect(t, is_srgb && sv.intent == .Relative_colorimetric)
		rbg, has_rbg := rgb_out.background.?
		testing.expect(t, has_rbg && rbg == [3]u16{10 * 0x0101, 20 * 0x0101, 30 * 0x0101})
	}
}

@(test)
png_save_conflicts_and_builder_validation :: proc(t: ^testing.T) {
	incompat := image.Error(compress.General_Error.Incompatible_Options)
	buf: [dynamic]u8
	defer delete(buf)

	g8   := png_save_test_image(4, 4, 1, 8)
	g16  := png_save_test_image(4, 4, 1, 16)
	ga8  := png_save_test_image(4, 4, 2, 8)
	rgb8 := png_save_test_image(4, 4, 3, 8)
	rgba := png_save_test_image(4, 4, 4, 8)
	defer {
		delete(g8.pixels)
		delete(g16.pixels)
		delete(ga8.pixels)
		delete(rgb8.pixels)
		delete(rgba.pixels)
	}

	testing.expect_value(t, png.save(&buf, &rgb8, save_options = {interlace = image.PNG_Interlace_Method(9)}), image.Error(.Unsupported_Option))
	testing.expect_value(t, png.save(&buf, &rgb8, save_options = {strategy = deflate.Strategy(9)}), incompat)
	testing.expect_value(t, png.save(&buf, &rgb8, save_options = {bit_depth = 4}), incompat)
	testing.expect_value(t, png.save(&buf, &ga8,  save_options = {bit_depth = 4}), incompat)
	testing.expect_value(t, png.save(&buf, &rgba, save_options = {bit_depth = 4}), incompat)
	testing.expect_value(t, png.save(&buf, &g16,  save_options = {bit_depth = 4}), incompat)
	testing.expect_value(t, png.save(&buf, &g8,   save_options = {bit_depth = 3}), incompat)

	plte5, _ := png.make_plte([]png.PLTE_Entry{{1, 2, 3}, {4, 5, 6}, {7, 8, 9}, {10, 11, 12}, {13, 14, 15}})
	defer png.chunk_destroy(plte5)

	testing.expect_value(t, png.save(&buf, &ga8,  save_options = {chunks = {plte5}}), incompat)
	testing.expect_value(t, png.save(&buf, &g16,  save_options = {chunks = {plte5}}), incompat)
	testing.expect_value(t, png.save(&buf, &rgb8, save_options = {chunks = {plte5, plte5}}), incompat)
	testing.expect_value(t, png.save(&buf, &g8,   save_options = {bit_depth = 2, chunks = {plte5}}), incompat)

	pal_oob := image.Image{width = 2, height = 2, channels = 1, depth = 8}
	resize(&pal_oob.pixels, 4)
	defer delete(pal_oob.pixels)
	pal_oob.pixels[0] = 5
	testing.expect_value(t, png.save(&buf, &pal_oob, save_options = {bit_depth = 4, chunks = {plte5}}), incompat)

	trns_g, _   := png.make_trns(u16(16))
	trns_rgb, _ := png.make_trns([3]u16{0, 0, 256})
	trns_pal, _ := png.make_trns([]u8{0, 1, 2, 3, 4, 5})
	defer {
		png.chunk_destroy(trns_g)
		png.chunk_destroy(trns_rgb)
		png.chunk_destroy(trns_pal)
	}

	testing.expect_value(t, png.save(&buf, &ga8,  save_options = {chunks = {trns_g}}), incompat)
	testing.expect_value(t, png.save(&buf, &rgba, save_options = {chunks = {trns_rgb}}), incompat)
	testing.expect_value(t, png.save(&buf, &g8,   save_options = {bit_depth = 4, chunks = {trns_g}}), incompat)
	testing.expect_value(t, png.save(&buf, &g8,   save_options = {chunks = {trns_rgb}}), incompat)
	testing.expect_value(t, png.save(&buf, &rgb8, save_options = {chunks = {trns_g}}), incompat)
	testing.expect_value(t, png.save(&buf, &rgb8, save_options = {chunks = {trns_rgb}}), incompat)

	pal_ok := image.Image{width = 2, height = 2, channels = 1, depth = 8}
	resize(&pal_ok.pixels, 4)
	defer delete(pal_ok.pixels)
	testing.expect_value(t, png.save(&buf, &pal_ok, save_options = {bit_depth = 4, chunks = {plte5, trns_pal}}), incompat)

	bkgd_pal_oob, _ := png.make_bkgd(u8(5))
	bkgd_g_oob, _   := png.make_bkgd(u16(16))
	bkgd_rgb_oob, _ := png.make_bkgd([3]u16{0, 256, 0})
	defer {
		png.chunk_destroy(bkgd_pal_oob)
		png.chunk_destroy(bkgd_g_oob)
		png.chunk_destroy(bkgd_rgb_oob)
	}
	testing.expect_value(t, png.save(&buf, &pal_ok, save_options = {bit_depth = 4, chunks = {plte5, bkgd_pal_oob}}), incompat)
	testing.expect_value(t, png.save(&buf, &pal_ok, save_options = {bit_depth = 4, chunks = {plte5, bkgd_g_oob}}), incompat)
	testing.expect_value(t, png.save(&buf, &g8,     save_options = {bit_depth = 4, chunks = {bkgd_g_oob}}), incompat)
	testing.expect_value(t, png.save(&buf, &rgb8,   save_options = {chunks = {bkgd_rgb_oob}}), incompat)

	sbit1, _  := png.make_sbit([]u8{8})
	sbit3, _  := png.make_sbit([]u8{8, 9, 8})
	hist3, _  := png.make_hist([]u16{1, 2, 3})
	gama, _   := png.make_gamma(0.45455)
	defer {
		png.chunk_destroy(sbit1)
		png.chunk_destroy(sbit3)
		png.chunk_destroy(hist3)
		png.chunk_destroy(gama)
	}
	testing.expect_value(t, png.save(&buf, &rgb8,   save_options = {chunks = {sbit1}}), incompat)
	testing.expect_value(t, png.save(&buf, &rgb8,   save_options = {chunks = {sbit3}}), incompat)
	testing.expect_value(t, png.save(&buf, &g8,     save_options = {bit_depth = 4, chunks = {sbit1}}), incompat)
	testing.expect_value(t, png.save(&buf, &rgb8,   save_options = {chunks = {hist3}}), incompat)
	testing.expect_value(t, png.save(&buf, &pal_ok, save_options = {bit_depth = 4, chunks = {plte5, hist3}}), incompat)
	testing.expect_value(t, png.save(&buf, &rgb8,   save_options = {chunks = {gama, gama}}), incompat)

	bad_chunks := [?]png.Chunk{
		{header = {type = .IHDR}, data = []u8{0}},
		{header = {type = .IDAT}, data = []u8{0}},
		{header = {type = .IEND}},
		{header = {type = .CgBI}, data = []u8{0}},
		{header = {type = image.PNG_Chunk_Type(0)}, data = []u8{0}},
		{header = {type = image.PNG_Chunk_Type('t' << 24 | '1' << 16 | 's' << 8 | 't')}, data = []u8{0}},
		{header = {type = .PLTE}, data = []u8{1, 2}},
	}
	for bc in bad_chunks {
		testing.expect_value(t, png.save(&buf, &rgb8, save_options = {chunks = {bc}}), incompat)
	}

	_, e := png.make_chunk(image.PNG_Chunk_Type(0), nil)
	testing.expect_value(t, e, incompat)
	_, e = png.make_plte(nil)
	testing.expect_value(t, e, incompat)
	_, e = png.make_sbit(nil)
	testing.expect_value(t, e, incompat)
	_, e = png.make_sbit([]u8{0})
	testing.expect_value(t, e, incompat)
	_, e = png.make_sbit([]u8{17})
	testing.expect_value(t, e, incompat)
	_, e = png.make_gamma(0)
	testing.expect_value(t, e, incompat)
	_, e = png.make_gamma(-1)
	testing.expect_value(t, e, incompat)
	_, e = png.make_gamma(1e-9)
	testing.expect_value(t, e, incompat)
	_, e = png.make_gamma(math.nan_f32())
	testing.expect_value(t, e, incompat)
	_, e = png.make_gamma(math.inf_f32(1))
	testing.expect_value(t, e, incompat)
	_, e = png.make_chrm({w = {-0.1, 0.3}})
	testing.expect_value(t, e, incompat)
	_, e = png.make_srgb(png.sRGB_Rendering_Intent(9))
	testing.expect_value(t, e, incompat)
	_, e = png.make_cicp({1, 13, 1, 1})
	testing.expect_value(t, e, incompat)
	_, e = png.make_cicp({1, 13, 0, 2})
	testing.expect_value(t, e, incompat)
	_, e = png.make_mdcv({r = {2.0, 0.3}})
	testing.expect_value(t, e, incompat)
	_, e = png.make_clli({max_content_light_level = -1})
	testing.expect_value(t, e, incompat)
	_, e = png.make_clli({max_content_light_level = 300_000})
	testing.expect_value(t, e, incompat)
	_, e = png.make_gamma(30_000)
	testing.expect_value(t, e, incompat)
	_, e = png.make_phys({unit = png.pHYs_Unit(9)})
	testing.expect_value(t, e, incompat)
	_, e = png.make_phys({ppu_x = 0x8000_0000, ppu_y = 1})
	testing.expect_value(t, e, incompat)
	_, e = png.make_time(png.tIME{year = 2026, month = 0, day = 1})
	testing.expect_value(t, e, incompat)
	_, e = png.make_time(png.tIME{year = 2026, month = 12, day = 32})
	testing.expect_value(t, e, incompat)
	_, e = png.make_time(png.tIME{year = 2026, month = 12, day = 16, hour = 24})
	testing.expect_value(t, e, incompat)
	_, e = png.make_time(png.tIME{year = 2026, month = 12, day = 16, second = 61})
	testing.expect_value(t, e, incompat)
	_, e = png.make_exif([]u8{'M', 'M', 0})
	testing.expect_value(t, e, incompat)
	_, e = png.make_exif([]u8{'X', 'Y', 0, 42})
	testing.expect_value(t, e, incompat)
	_, e = png.make_iccp("bad  name", []u8{1})
	testing.expect_value(t, e, incompat)
	_, e = png.make_iccp("valid", nil)
	testing.expect_value(t, e, incompat)
	_, e = png.make_text("", "v")
	testing.expect_value(t, e, incompat)
	_, e = png.make_text(" lead", "v")
	testing.expect_value(t, e, incompat)
	_, e = png.make_text("trail ", "v")
	testing.expect_value(t, e, incompat)
	_, e = png.make_text("double  space", "v")
	testing.expect_value(t, e, incompat)
	_, e = png.make_text("ctrl\x1fchar", "v")
	testing.expect_value(t, e, incompat)
	_, e = png.make_text("k", "has\x00nul")
	testing.expect_value(t, e, incompat)
	_, e = png.make_ztxt("k", "has\x00nul")
	testing.expect_value(t, e, incompat)
	_, e = png.make_text("k", "tab\tchar")
	testing.expect_value(t, e, incompat)
	_, e = png.make_text("k", "crlf\r\n")
	testing.expect_value(t, e, incompat)
	_, e = png.make_text("k", "nbsp\xa0")
	testing.expect_value(t, e, incompat)
	_, e = png.make_ztxt("k", "tab\tchar")
	testing.expect_value(t, e, incompat)
	_, e = png.make_itxt({keyword = "k", language = "e\x00n", text = "v"})
	testing.expect_value(t, e, incompat)
	_, e = png.make_hist(nil)
	testing.expect_value(t, e, incompat)
	_, e = png.make_splt({name = "p", depth = 8})
	testing.expect_value(t, e, incompat)
	_, e = png.make_splt({name = "p", depth = 16, entries = []png.sPLT_Entry_8{{color = {1, 2, 3, 4}, frequency = 1}}})
	testing.expect_value(t, e, incompat)
}

@(private="file")
Save_OOM_Allocator :: struct {
	backing:  runtime.Allocator,
	fail_at:  int,
	attempts: int,
}

@(private="file")
save_oom_allocator_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	a := (^Save_OOM_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if a.attempts == a.fail_at {
			a.attempts += 1
			return nil, .Out_Of_Memory
		}
		a.attempts += 1
	}
	return a.backing.procedure(a.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private="file")
Save_Junk_Allocator :: struct {
	backing: runtime.Allocator,
	fill:    u8,
}

@(private="file")
save_junk_allocator_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> (mem_slice: []byte, err: runtime.Allocator_Error) {
	ja := (^Save_Junk_Allocator)(data)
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

@(test)
png_save_junk_and_oom :: proc(t: ^testing.T) {
	ja   := Save_Junk_Allocator{backing = context.allocator, fill = 0xAA}
	junk := runtime.Allocator{procedure = save_junk_allocator_proc, data = &ja}

	pal_img := image.Image{width = 11, height = 9, channels = 1, depth = 8}
	resize(&pal_img.pixels, 99)
	defer delete(pal_img.pixels)
	for i in 0..<99 {
		pal_img.pixels[i] = u8(i % 7)
	}
	entries := [7]png.PLTE_Entry{
		{0, 0, 0}, {50, 10, 20}, {100, 20, 40}, {150, 30, 60},
		{200, 40, 80}, {220, 50, 100}, {255, 255, 255},
	}
	c_plte, _ := png.make_plte(entries[:])
	c_trns, _ := png.make_trns([]u8{0, 128, 255})
	c_ztxt, _ := png.make_ztxt("Note", "junk and oom check payload")
	chunks    := [?]png.Chunk{c_ztxt, c_trns, c_plte}
	defer png.chunks_destroy(chunks[:])

	save_opts := png.Save_Options{
		strategy  = .Filtered,
		interlace = .Adam7,
		bit_depth = 4,
		chunks    = chunks[:],
	}

	clean_buf, junk_buf: [dynamic]u8
	defer delete(clean_buf)
	defer delete(junk_buf)
	testing.expect_value(t, png.save(&clean_buf, &pal_img, {}, .Default, .Adaptive, save_opts), nil)
	testing.expect_value(t, png.save(&junk_buf,  &pal_img, {}, .Default, .Adaptive, save_opts, junk), nil)
	testing.expect(t, bytes.equal(clean_buf[:], junk_buf[:]))

	for fail_at in 0..<24 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)

		oom_state := Save_OOM_Allocator{backing = mem.tracking_allocator(&track), fail_at = fail_at}
		oom_alloc := runtime.Allocator{procedure = save_oom_allocator_proc, data = &oom_state}

		out: [dynamic]u8
		err := png.save(&out, &pal_img, {}, .Default, .Adaptive, save_opts, oom_alloc)
		delete(out)

		testing.expectf(t, len(track.allocation_map) == 0, "png.save OOM fail_at=%v leaked %v allocs", fail_at, len(track.allocation_map))
		if err == nil {
			break
		}
		testing.expect_value(t, err, image.Error(runtime.Allocator_Error.Out_Of_Memory))
	}

	for fail_at in 0..<12 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)

		oom_state := Save_OOM_Allocator{backing = mem.tracking_allocator(&track), fail_at = fail_at}
		oom_alloc := runtime.Allocator{procedure = save_oom_allocator_proc, data = &oom_state}

		c, err := png.make_ztxt("Comment", "some text to compress under oom", allocator = oom_alloc)
		png.chunk_destroy(c, oom_alloc)

		testing.expectf(t, len(track.allocation_map) == 0, "make_ztxt OOM fail_at=%v leaked %v allocs", fail_at, len(track.allocation_map))
		if err == nil {
			break
		}
		testing.expect_value(t, err, image.Error(runtime.Allocator_Error.Out_Of_Memory))
	}
}

@(test)
png_save_rejects_malformed_ancillary_chunks :: proc(t: ^testing.T) {
	Raw_Chunk :: struct {
		type: image.PNG_Chunk_Type,
		data: []u8,
	}
	raw_chunk :: proc(c: Raw_Chunk) -> image.PNG_Chunk {
		return {header = {length = u32be(len(c.data)), type = c.type}, data = c.data}
	}
	reader_accepts :: proc(c: image.PNG_Chunk) -> (ok: bool) {
		#partial switch c.header.type {
		case .gAMA: _, ok = png.gamma(c)
		case .cHRM: _, ok = png.chrm(c)
		case .mDCV: _, ok = png.mdcv(c)
		case .cLLI: _, ok = png.clli(c)
		case .sRGB: _, ok = png.srgb(c)
		case .pHYs: _, ok = png.phys(c)
		case .cICP: _, ok = png.cicp(c)
		case .eXIf: _, ok = png.exif(c)
		case .tIME: _, ok = png.time(c)
		case .PLTE: _, ok = png.plte(c)
		case .hIST: _, ok = png.hist(c)
		case .sBIT: _, ok = png.sbit(c)
		case .tEXt, .zTXt, .iTXt:
			res: png.Text
			res, ok = png.text(c)
			png.text_destroy(res)
		case .iCCP:
			res: png.iCCP
			res, ok = png.iccp(c)
			png.iccp_destroy(res)
		case .sPLT:
			res: png.sPLT
			res, ok = png.splt(c)
			png.splt_destroy(res)
		case:
			ok = true
		}
		return
	}

	loads :: proc(data: []u8) -> bool {
		loaded, err := png.load_from_bytes(data, {.return_metadata})
		png.destroy(loaded)
		return err == nil
	}

	incompat := image.Error(compress.General_Error.Incompatible_Options)
	header   := png.make_ihdr(2, 2, 3, 8)
	img      := png_save_test_image(2, 2, 3, 8)
	defer delete(img.pixels)
	buf: [dynamic]u8
	defer delete(buf)

	bad := [?]Raw_Chunk{
		{.gAMA, {0, 0, 0xB1}},
		{.gAMA, {0, 0, 0, 0}},
		{.tEXt, {'a', 0, 'b', '\t'}},
		{.cHRM, {1, 2, 3}},
		{.mDCV, {1, 2, 3}},
		{.cLLI, {1, 2, 3}},
		{.sRGB, {4}},
		{.sRGB, {0, 0}},
		{.pHYs, {0, 0, 0, 1, 0, 0, 0, 1, 2}},
		{.pHYs, {0, 0, 0, 1}},
		{.cICP, {1, 13, 1, 1}},
		{.eXIf, {'I', 'I', 0, 42}},
		{.tIME, {0x07, 0xEA, 12, 32, 0, 0, 0}},
		{.tIME, {0x07, 0xEA, 12}},
		{.tEXt, {'a', 0x1E, 0, 'b'}},
		{.tEXt, {' ', 'a', 0, 'b'}},
		{.tEXt, {'a', 0, 'b', 0, 'c'}},
		{.tEXt, {'a', 'b'}},
		{.zTXt, {'a', 0, 1, 0x78}},
		{.iCCP, {0, 0, 0x78}},
		{.iCCP, {'a', 0, 0}},
		{.iTXt, {'a', 0, 2, 0, 0, 0}},
		{.iTXt, {'a', 0, 0, 0, 0}},
		{.iTXt, {'a', 0, 0, 0, 0, 0, 'b', 0}},
		{.sPLT, {'a', 0, 4, 1, 2, 3, 4, 0, 1}},
		{.sPLT, {'a', 0, 8, 1, 2, 3, 4, 0}},
		{.sPLT, {0x16, 0, 8, 1, 2, 3, 4, 0, 1}},
		{.PLTE, {}},
		{.PLTE, {1, 2, 3, 4}},
		{.hIST, {}},
		{.hIST, {0, 1, 2}},
		{.sBIT, {0, 8, 8}},
		{.sBIT, {17, 8, 8}},
		{.sBIT, {8, 8, 8, 8, 8}},
	}
	for c in bad {
		chunk, err := png.make_chunk(c.type, c.data)
		png.chunk_destroy(chunk)
		testing.expectf(t, err == incompat, "make_chunk(%v, %v) = %v", c.type, c.data, err)
		testing.expectf(t, png.save(&buf, &img, save_options = {chunks = {raw_chunk(c)}}) == incompat, "save accepted %v %v", c.type, c.data)
		testing.expectf(t, png.assemble(&buf, header, nil, {raw_chunk(c)}) == incompat, "assemble accepted %v %v", c.type, c.data)
		testing.expectf(t, !reader_accepts(raw_chunk(c)), "reader accepted %v %v", c.type, c.data)
	}

	corrupt := [?]Raw_Chunk{
		{.zTXt, {'a', 0, 0, 0x78, 0x9C, 1}},
		{.iTXt, {'a', 0, 1, 0, 0, 0, 0x78, 0x9C, 1}},
		{.iCCP, {'a', 0, 0, 0x78, 0x9C, 1}},
	}
	for c in corrupt {
		testing.expectf(t, !reader_accepts(raw_chunk(c)), "reader accepted %v %v", c.type, c.data)
	}

	good := [?]Raw_Chunk{
		{.gAMA, {0, 0, 0xB1, 0x8F}},
		{.pHYs, {0, 0, 0, 1, 0, 0, 0, 1, 1}},
		{.eXIf, {'M', 'M', 0, 42}},
		{.tIME, {0x07, 0xEA, 12, 31, 23, 59, 60}},
		{.tEXt, {'a', ' ', 'b', 0, 'c', 0x0A}},
		{.zTXt, {'a', 0, 0, 0x78, 0x9C, 0x03, 0, 0, 0, 0, 1}},
		{.iTXt, {'a', 0, 1, 0, 'e', 'n', 0, 0, 0x78, 0x9C, 0x03, 0, 0, 0, 0, 1}},
		{.iTXt, {'a', 0, 0, 0, 0, 0, 'b'}},
		{.sPLT, {'a', 0, 8, 1, 2, 3, 4, 0, 1}},
		{.sPLT, {'b', 0, 16, 0, 1, 0, 2, 0, 3, 0, 4, 0, 1}},
		{transmute(image.PNG_Chunk_Type)[4]u8{'a', 'b', 'C', 'd'}, {1}},
	}
	good_chunks: [len(good)]image.PNG_Chunk
	for c, i in good {
		chunk, err := png.make_chunk(c.type, c.data)
		png.chunk_destroy(chunk)
		testing.expectf(t, err == nil, "make_chunk(%v, %v) = %v", c.type, c.data, err)
		testing.expectf(t, reader_accepts(raw_chunk(c)), "reader rejected %v %v", c.type, c.data)
		good_chunks[i] = raw_chunk(c)
	}
	testing.expect_value(t, png.save(&buf, &img, save_options = {chunks = good_chunks[:]}), nil)
	testing.expect(t, loads(buf[:]))
	testing.expect_value(t, png.assemble(&buf, header, nil, good_chunks[:]), nil)

	reserved := transmute(image.PNG_Chunk_Type)[4]u8{'a', 'b', 'c', 'd'}
	_, reserved_err := png.make_chunk(reserved, {1})
	testing.expect_value(t, reserved_err, incompat)
	testing.expect_value(t, png.save(&buf, &img, save_options = {chunks = {raw_chunk({reserved, {1}})}}), incompat)
	critical := [?]Raw_Chunk{
		{.IHDR, {0, 0, 0, 2, 0, 0, 0, 2, 8, 2, 0, 0, 0}},
		{.IDAT, {0x78, 0x9C, 0x03, 0, 0, 0, 0, 1}},
		{.IEND, {}},
		{transmute(image.PNG_Chunk_Type)[4]u8{'A', 'B', 'C', 'D'}, {1}},
	}
	for c in critical {
		_, critical_err := png.make_chunk(c.type, c.data)
		testing.expectf(t, critical_err == incompat, "make_chunk(%v) = %v", c.type, critical_err)
		testing.expectf(t, png.assemble(&buf, header, nil, {raw_chunk(c)}) == incompat, "assemble accepted %v", c.type)
	}
	testing.expect_value(t, png.assemble(&buf, header, nil, {raw_chunk({reserved, {1}})}), incompat)

	Bad_Header :: struct {
		header: image.PNG_IHDR,
		err:    image.Error,
	}
	bad_headers := [?]Bad_Header{
		{png.make_ihdr(2, 2, 1, 16, paletted = true), image.PNG_Error.Invalid_Color_Bit_Depth_Combo},
		{png.make_ihdr(0, 2, 3, 8), image.General_Image_Error.Invalid_Image_Dimensions},
		{png.make_ihdr(2, 2, 3, 4), image.PNG_Error.Invalid_Color_Bit_Depth_Combo},
		{{width = 2, height = 2, bit_depth = 8, color_type = transmute(image.PNG_Color_Type)u8(1)}, image.PNG_Error.Unknown_Color_Type},
		{{width = 2, height = 2, bit_depth = 8, color_type = {.Color}, filter_method = 1}, image.PNG_Error.Unknown_Filter_Method},
	}
	for h in bad_headers {
		err := png.assemble(&buf, h.header, nil)
		testing.expectf(t, err == h.err, "assemble(%v) = %v, expected %v", h.header, err, h.err)
	}
	testing.expect(t, !reader_accepts(raw_chunk({.iTXt, {'a', 0, 1, 1, 0, 0, 0x78, 0x9C, 0x03, 0, 0, 0, 0, 1}})))

	leap, leap_ok := png.core_time(raw_chunk({.tIME, {0x07, 0xEA, 12, 31, 23, 59, 60}}))
	testing.expect(t, leap_ok)
	_, _, leap_second := time.clock_from_time(leap)
	testing.expect_value(t, leap_second, 59)

	ignored_method := raw_chunk({.iTXt, {'a', 0, 0, 5, 0, 0, 'b'}})
	_, ignored_err := png.make_chunk(.iTXt, ignored_method.data)
	testing.expect_value(t, ignored_err, incompat)
	testing.expect(t, !reader_accepts(ignored_method))

	same_name := [?]image.PNG_Chunk{raw_chunk(good[8]), raw_chunk(good[8])}
	testing.expect_value(t, png.save(&buf, &img, save_options = {chunks = same_name[:]}), incompat)
	testing.expect_value(t, png.assemble(&buf, header, nil, same_name[:]), incompat)

	rgb_profile  := []u8{0, 0, 0, 24, 0, 0, 0, 0, 0, 0, 0, 0, 'm', 'n', 't', 'r', 'R', 'G', 'B', ' ', 'X', 'Y', 'Z', ' '}
	gray_profile := []u8{0, 0, 0, 24, 0, 0, 0, 0, 0, 0, 0, 0, 'm', 'n', 't', 'r', 'G', 'R', 'A', 'Y', 'X', 'Y', 'Z', ' '}
	rgb_iccp,  rgb_err  := png.make_iccp("rgb",  rgb_profile)
	gray_iccp, gray_err := png.make_iccp("gray", gray_profile)
	defer png.chunk_destroy(rgb_iccp)
	defer png.chunk_destroy(gray_iccp)
	testing.expect(t, rgb_err == nil && gray_err == nil)

	gray_img := png_save_test_image(2, 2, 1, 8)
	defer delete(gray_img.pixels)
	testing.expect_value(t, png.save(&buf, &img,      save_options = {chunks = {rgb_iccp}}),  nil)
	testing.expect(t, loads(buf[:]))
	testing.expect_value(t, png.save(&buf, &img,      save_options = {chunks = {gray_iccp}}), incompat)
	testing.expect_value(t, png.save(&buf, &gray_img, save_options = {chunks = {gray_iccp}}), nil)
	testing.expect(t, loads(buf[:]))
	testing.expect_value(t, png.save(&buf, &gray_img, save_options = {chunks = {rgb_iccp}}),  incompat)

	cmyk_profile := []u8{0, 0, 0, 24, 0, 0, 0, 0, 0, 0, 0, 0, 'p', 'r', 't', 'r', 'C', 'M', 'Y', 'K', 'L', 'a', 'b', ' '}
	_, cmyk_err := png.make_iccp("cmyk", cmyk_profile)
	_, short_err := png.make_iccp("short", rgb_profile[:19])
	testing.expect_value(t, cmyk_err, incompat)
	testing.expect_value(t, short_err, incompat)
	cmyk_packed: [dynamic]u8
	defer delete(cmyk_packed)
	testing.expect_value(t, deflate.compress_zlib(&cmyk_packed, cmyk_profile), nil)
	cmyk_data: [dynamic]u8
	defer delete(cmyk_data)
	append(&cmyk_data, "cmyk")
	append(&cmyk_data, 0, 0)
	append(&cmyk_data, ..cmyk_packed[:])
	cmyk_iccp := raw_chunk({.iCCP, cmyk_data[:]})
	testing.expect(t, !reader_accepts(cmyk_iccp))
	testing.expect_value(t, png.save(&buf, &img, save_options = {chunks = {cmyk_iccp}}), incompat)
	testing.expect_value(t, png.assemble(&buf, png.make_ihdr(2, 2, 1, 8, paletted = true), nil, {rgb_iccp, raw_chunk({.PLTE, {1, 2, 3}})}), nil)
	testing.expect_value(t, png.assemble(&buf, png.make_ihdr(2, 2, 1, 8, paletted = true), nil, {gray_iccp, raw_chunk({.PLTE, {1, 2, 3}})}), incompat)
	testing.expect_value(t, png.assemble(&buf, header, nil, {raw_chunk({.iCCP, {'a', 0, 0, 0x78, 0x9C, 1}})}), incompat)

	too_long  := image.Error(image.PNG_Error.Invalid_Chunk_Length)
	oversized := make([]u8, png.MAX_CHUNK_SIZE + 1)
	defer delete(oversized)
	for &b in oversized {
		b = 'a'
	}
	copy(oversized[16:], "RGB ")
	_, long_err := png.make_chunk(.tEXt, oversized)
	testing.expect_value(t, long_err, too_long)
	testing.expect_value(t, png.save(&buf, &img, save_options = {chunks = {raw_chunk({.tEXt, oversized})}}), too_long)
	testing.expect_value(t, png.assemble(&buf, header, nil, {raw_chunk({.tEXt, oversized})}), too_long)
	_, long_iccp_err := png.make_iccp("long", oversized)
	_, long_ztxt_err := png.make_ztxt("long", string(oversized))
	_, long_itxt_err := png.make_itxt({keyword = "long", text = string(oversized)}, compressed = true)
	testing.expect_value(t, long_iccp_err, too_long)
	testing.expect_value(t, long_ztxt_err, too_long)
	testing.expect_value(t, long_itxt_err, too_long)

	fit_iccp, fit_err := png.make_iccp("fit", oversized[:png.MAX_CHUNK_SIZE])
	defer png.chunk_destroy(fit_iccp)
	testing.expect_value(t, fit_err, nil)
	testing.expect(t, reader_accepts(fit_iccp))
	testing.expect_value(t, png.save(&buf, &img, save_options = {chunks = {fit_iccp}}), nil)
	testing.expect(t, loads(buf[:]))

	packed: [dynamic]u8
	defer delete(packed)
	testing.expect_value(t, deflate.compress_zlib(&packed, oversized), nil)
	bomb: [dynamic]u8
	defer delete(bomb)
	append(&bomb, "bomb")
	append(&bomb, 0, 0)
	append(&bomb, ..packed[:])
	testing.expect(t, !reader_accepts(raw_chunk({.iCCP, bomb[:]})))
	testing.expect(t, !reader_accepts(raw_chunk({.zTXt, bomb[:]})))
	testing.expect_value(t, png.save(&buf, &img, save_options = {chunks = {raw_chunk({.iCCP, bomb[:]})}}), incompat)

	itxt_bomb: [dynamic]u8
	defer delete(itxt_bomb)
	append(&itxt_bomb, "bomb")
	append(&itxt_bomb, 0, 1, 0, 0, 0)
	append(&itxt_bomb, ..packed[:])
	testing.expect(t, !reader_accepts(raw_chunk({.iTXt, itxt_bomb[:]})))

	splt := make([]u8, 3 + 65536 * 6)
	defer delete(splt)
	splt[0], splt[2] = 'p', 8
	splt_max := splt[:3 + 65535 * 6]
	max_chunk, max_err := png.make_chunk(.sPLT, splt_max)
	defer png.chunk_destroy(max_chunk)
	_, over_err := png.make_chunk(.sPLT, splt)
	testing.expect_value(t, max_err, nil)
	testing.expect_value(t, over_err, incompat)
	testing.expect(t, reader_accepts(raw_chunk({.sPLT, splt_max})))
	testing.expect(t, !reader_accepts(raw_chunk({.sPLT, splt})))
	testing.expect_value(t, png.save(&buf, &img, save_options = {chunks = {raw_chunk({.sPLT, splt_max})}}), nil)
	testing.expect(t, loads(buf[:]))
	testing.expect_value(t, png.save(&buf, &img, save_options = {chunks = {raw_chunk({.sPLT, splt})}}), incompat)

	when png.MAX_IDAT_SIZE < 256 * 1024 * 1024 {
		idat := make([]u8, png.MAX_IDAT_SIZE + 1)
		defer delete(idat)
		testing.expect_value(t, png.assemble(&buf, header, idat), image.Error(image.General_Image_Error.Image_Dimensions_Too_Large))
	}
}

@(test)
png_idot_ancillary_and_cgbi_rejected :: proc(t: ^testing.T) {
	src := png_save_test_image(4, 4, 4, 8)
	defer delete(src.pixels)

	flen, ok := png.filtered_size(src.width, src.height, src.channels, src.depth)
	testing.expect(t, ok)
	filtered := make([]u8, flen)
	defer delete(filtered)
	testing.expect_value(t, png.filter_image(filtered, &src, .Adaptive), nil)

	idat: [dynamic]u8
	defer delete(idat)
	testing.expect_value(t, deflate.compress_zlib(&idat, filtered), nil)

	idot_payload := [28]u8{0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 40, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 0}
	idot_chunk, idot_err := png.make_chunk(.iDOT, idot_payload[:])
	defer png.chunk_destroy(idot_chunk)
	testing.expect_value(t, idot_err, nil)

	with_idot: [dynamic]u8
	defer delete(with_idot)
	header := png.make_ihdr(src.width, src.height, src.channels, src.depth)
	testing.expect_value(t, png.assemble(&with_idot, header, idat[:], {idot_chunk}), nil)

	loaded, load_err := png.load(with_idot[:], {.return_metadata})
	defer png.destroy(loaded)
	if testing.expect_value(t, load_err, nil) {
		testing.expect(t, bytes.equal(loaded.pixels[:], src.pixels[:]))
		info := loaded.metadata.(^image.PNG_Info)
		testing.expect_value(t, len(info.chunks), 1)
		testing.expect_value(t, info.chunks[0].header.type, image.PNG_Chunk_Type.iDOT)
	}

	cgbi_buf: [dynamic]u8
	defer delete(cgbi_buf)
	resize(&cgbi_buf, size_of(png.Signature) + png.chunk_encoded_size(4))
	sig := transmute([size_of(png.Signature)]u8)png.Signature.PNG
	copy(cgbi_buf[:], sig[:])
	png.write_chunk(cgbi_buf[:], size_of(png.Signature), .CgBI, []u8{0x30, 0, 0x20, 2})

	cgbi_img, cgbi_err := png.load(cgbi_buf[:])
	defer png.destroy(cgbi_img)
	testing.expect(t, cgbi_img == nil)
	testing.expect_value(t, cgbi_err, image.Error(.Image_Does_Not_Adhere_to_Spec))
}

png_save_test_image :: proc(width, height, channels, depth: int) -> (img: image.Image) {
	img = image.Image{width = width, height = height, channels = channels, depth = depth}
	resize(&img.pixels, width * height * channels * depth / 8)

	seed := u32(0x9e3779b9)
	for y in 0..<height {
		for x in 0..<width {
			for c in 0..<channels {
				seed = seed * 1664525 + 1013904223
				v := u32(x * 7 + y * 13 + c * 61 + (x * y) >> 2) + (seed >> 29)
				i := (y * width + x) * channels + c
				if depth == 16 {
					(^u16)(&img.pixels[2 * i])^ = u16(v * 257 + (seed >> 16))
				} else {
					img.pixels[i] = u8(v)
				}
			}
		}
	}
	return
}

expect_png_save_roundtrip :: proc(t: ^testing.T, img: ^image.Image, level: deflate.Deflate_Level, filter: png.Filter_Strategy, loc := #caller_location) {
	buf: [dynamic]u8
	defer delete(buf)

	save_err := png.save(&buf, img, {}, level, filter)
	testing.expectf(t, save_err == nil, "%vx%vx%v@%v %v %v: save failed with %v", img.width, img.height, img.channels, img.depth, level, filter, save_err, loc=loc)
	if save_err != nil {
		return
	}

	out, load_err := png.load(buf[:], {.do_not_expand_channels})
	defer png.destroy(out)
	testing.expectf(t, load_err == nil, "%vx%vx%v@%v %v %v: load failed with %v", img.width, img.height, img.channels, img.depth, level, filter, load_err, loc=loc)
	if load_err != nil {
		return
	}

	same := out.width == img.width && out.height == img.height && out.channels == img.channels && out.depth == img.depth && bytes.equal(out.pixels[:], img.pixels[:])
	testing.expectf(t, same, "%vx%vx%v@%v %v %v: round trip mismatch, got %vx%vx%v@%v", img.width, img.height, img.channels, img.depth, level, filter, out.width, out.height, out.channels, out.depth, loc=loc)

	expect_stream_loads(t, "png_save", buf[:], png_context_loader, {.do_not_expand_channels}, out, load_err, loc=loc)
}
