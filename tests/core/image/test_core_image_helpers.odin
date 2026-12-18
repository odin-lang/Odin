package test_core_image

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
import "core:strings"
import "core:testing"

@(test)
image_return_single_channel :: proc(t: ^testing.T) {
	for depth in ([?]int{8, 16}) {
		for channels in 1..=4 {
			img := png_save_test_image(5, 3, channels, depth)
			defer delete(img.pixels)
			bytes_per_channel := depth / 8

			for c in image.Channel {
				src := int(c) - 1
				if channels == 2 && c == .A {
					src = 1
				}

				res, ok := image.return_single_channel(&img, c)
				testing.expectf(t, ok == (src < channels), "%vx%v %v: ok = %v", channels, depth, c, ok)
				if !ok {
					continue
				}
				defer {
					delete(res.pixels)
					free(res)
				}

				testing.expect_value(t, res.channels, 1)
				testing.expect_value(t, res.depth, depth)
				testing.expect_value(t, len(res.pixels), img.width * img.height * bytes_per_channel)

				for p in 0..<img.width * img.height {
					for b in 0..<bytes_per_channel {
						got  := res.pixels[p * bytes_per_channel + b]
						want := img.pixels[(p * channels + src) * bytes_per_channel + b]
						if got != want {
							testing.expectf(t, false, "%vx%v %v: pixel %v byte %v is %v, expected %v", channels, depth, c, p, b, got, want)
							return
						}
					}
				}
			}
		}
	}
}

@(test)
image_pixels_to_image :: proc(t: ^testing.T) {
	rgb: [6][3]u8
	img, ok := image.pixels_to_image(rgb[:], 3, 2)
	testing.expect(t, ok)
	testing.expect_value(t, img.width, 3)
	testing.expect_value(t, img.height, 2)
	testing.expect_value(t, img.channels, 3)
	testing.expect_value(t, img.depth, 8)
	testing.expect_value(t, len(img.pixels), 18)

	ga16: [6][2]u16
	img, ok = image.pixels_to_image(ga16[:], 2, 3)
	testing.expect(t, ok)
	testing.expect_value(t, img.channels, 2)
	testing.expect_value(t, img.depth, 16)
	testing.expect_value(t, len(img.pixels), 24)

	_, ok = image.pixels_to_image(rgb[:], 4, 2)
	testing.expect(t, !ok)
	_, ok = image.pixels_to_image(rgb[:], -2, -3)
	testing.expect(t, !ok)
	_, ok = image.pixels_to_image(rgb[:0], 1 << (8 * size_of(int) - 2), 4)
	testing.expect(t, !ok)
}

@(test)
image_to_pixel_views :: proc(t: ^testing.T) {
	for depth in ([?]int{8, 16}) {
		for channels in 1..=4 {
			img := png_save_test_image(5, 3, channels, depth)
			defer delete(img.pixels)

			views: [8]bool
			_, views[0] = image.to_gray(&img)
			_, views[1] = image.to_ga(&img)
			_, views[2] = image.to_rgb(&img)
			_, views[3] = image.to_rgba(&img)
			_, views[4] = image.to_gray16(&img)
			_, views[5] = image.to_ga16(&img)
			_, views[6] = image.to_rgb16(&img)
			_, views[7] = image.to_rgba16(&img)

			want := channels - 1 + (4 if depth == 16 else 0)
			for ok, i in views {
				testing.expectf(t, ok == (i == want), "%vx%v: view %v ok = %v", channels, depth, i, ok)
			}
		}
	}

	img := png_save_test_image(5, 3, 4, 8)
	defer delete(img.pixels)

	pixels, ok := image.to_rgba(&img)
	testing.expect(t, ok)
	testing.expect_value(t, len(pixels), 15)
	testing.expect_value(t, rawptr(raw_data(pixels)), rawptr(raw_data(img.pixels)))
	testing.expect_value(t, pixels[7], image.RGBA_Pixel{img.pixels[28], img.pixels[29], img.pixels[30], img.pixels[31]})

	short := img
	short.height = 4
	_, ok = image.to_rgba(&short)
	testing.expect(t, !ok)

	_, ok = image.to_rgba(nil)
	testing.expect(t, !ok)
}

@(test)
image_wrapping_dimensions_rejected :: proc(t: ^testing.T) {
	out: [dynamic]u8
	defer delete(out)

	wrapping := image.Image{width = 1 << (8 * size_of(int) - 2) + 1, height = 4, channels = 3, depth = 8}
	resize(&wrapping.pixels, 12)
	defer delete(wrapping.pixels)

	testing.expect(t, !image.is_valid_image(&wrapping))
	_, ok := image.to_rgb(&wrapping)
	testing.expect(t, !ok)
	testing.expect(t, bmp.save_to_buffer(&out, &wrapping) != nil)
	testing.expect(t, bng.save_to_buffer(&out, &wrapping) != nil)
	testing.expect(t, png.save_to_buffer(&out, &wrapping) != nil)
	testing.expect(t, qoi.save_to_buffer(&out, &wrapping) != nil)
	testing.expect(t, tga.save_to_buffer(&out, &wrapping) != nil)

	short := image.Image{width = 2, height = 2, channels = 3, depth = 8}
	resize(&short.pixels, 3)
	defer delete(short.pixels)

	for img in ([?]^image.Image{&wrapping, &short}) {
		pbm_buf, pbm_err := pbm.save_to_buffer(img)
		delete(pbm_buf)
		testing.expect_value(t, pbm_err, image.Error(.Invalid_Input_Image))
	}

	huge := image.Image{width = 65535, height = 65535, channels = 3, depth = 8}
	testing.expect_value(t, jpeg.save_to_buffer(&out, &huge), image.Error(.Invalid_Image_Dimensions))
}

@(test)
image_blend_partial_alpha :: proc(t: ^testing.T) {
	for fg in 0..<256 {
		for a in 0..<256 {
			got  := int(image.blend(u8(fg), u8(a), u8(0)))
			want := (fg * a + 127) / 255
			if got != want {
				testing.expectf(t, false, "blend(%v, %v, 0) = %v, expected %v", fg, a, got, want)
				return
			}
		}
	}
	for fg := 0; fg < 256; fg += 5 {
		for bg := 0; bg < 256; bg += 7 {
			for a in 0..<256 {
				got  := int(image.blend(u8(fg), u8(a), u8(bg)))
				want := (fg * a + bg * (255 - a) + 127) / 255
				if got != want {
					testing.expectf(t, false, "blend(%v, %v, %v) = %v, expected %v", fg, a, bg, got, want)
					return
				}
			}
		}
	}
	for fg := 0; fg < 65536; fg += 4099 {
		for bg := 0; bg < 65536; bg += 5003 {
			for a := 0; a < 65536; a += 97 {
				got  := i64(image.blend(u16(fg), u16(a), u16(bg)))
				want := (i64(fg) * i64(a) + i64(bg) * i64(65535 - a) + 32767) / 65535
				if got != want {
					testing.expectf(t, false, "blend(%v, %v, %v) = %v, expected %v", fg, a, bg, got, want)
					return
				}
			}
		}
	}
	px := image.blend(image.RGBA_Pixel{200, 100, 0, 7}, 128, image.RGBA_Pixel{0, 100, 200, 9})
	testing.expect_value(t, px, image.RGBA_Pixel{100, 100, 100, 255})
}

@(test)
image_helpers_safety_and_in_place :: proc(t: ^testing.T) {
	opts, err := image.normalize_options({.alpha_add_if_missing, .alpha_drop_if_present})
	testing.expect_value(t, err, image.Error(compress.General_Error.Incompatible_Options))
	testing.expect_value(t, opts, image.Options{})

	opts, err = image.normalize_options({.info, .return_header, .do_not_expand_channels})
	testing.expect_value(t, err, nil)
	testing.expect(t, .return_metadata in opts)
	testing.expect(t, .do_not_decompress_image in opts)
	testing.expect(t, .info not_in opts)
	testing.expect(t, .return_header not_in opts)
	testing.expect(t, .do_not_expand_grayscale in opts)
	testing.expect(t, .do_not_expand_indexed in opts)

	testing.expect(t, !image.premultiply_alpha(nil))
	testing.expect(t, !image.blend_background(nil))
	testing.expect(t, !image.alpha_drop_if_present(nil))
	testing.expect(t, !image.alpha_add_if_missing(nil))

	bad := image.Image{width = -2, height = -2, channels = 4, depth = 8}
	resize(&bad.pixels, 16)
	defer delete(bad.pixels)
	testing.expect(t, !image.is_valid_image(&bad))
	testing.expect(t, !image.premultiply_alpha(&bad))
	_, bad_view := image.to_rgba(&bad)
	testing.expect(t, !bad_view)

	meta_img := png_save_test_image(3, 2, 4, 8)
	meta_img.which    = .PNG
	meta_img.metadata = new(image.PNG_Info)
	defer {
		delete(meta_img.pixels)
		if info, ok := meta_img.metadata.(^image.PNG_Info); ok {
			free(info)
		}
	}
	ch, ch_ok := image.return_single_channel(&meta_img, .G)
	if testing.expect(t, ch_ok) {
		testing.expect(t, ch.metadata == nil)
		testing.expect_value(t, ch.which, image.Which_File_Type.Unknown)
		image.destroy(ch)
	}
	_, oob_ok := image.return_single_channel(&meta_img, image.Channel(0))
	testing.expect(t, !oob_ok)

	for fail_at in 0..<2 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		fa := Leak_Failing_Allocator{backing = mem.tracking_allocator(&track), fail_at = fail_at}
		{
			context.allocator = leak_failing_allocator(&fa)
			oom_ch, oom_ok := image.return_single_channel(&meta_img, .R)
			testing.expect(t, !oom_ok && oom_ch == nil)
		}
		testing.expect_value(t, len(track.allocation_map), 0)
	}

	drop_img := png_save_test_image(4, 3, 4, 8)
	defer delete(drop_img.pixels)
	drop_img.background = image.RGB_Pixel_16{0x2020, 0x4040, 0x6060}
	want_rgb: [12]image.RGB_Pixel
	for i in 0..<12 {
		r := drop_img.pixels[4 * i + 0]
		g := drop_img.pixels[4 * i + 1]
		b := drop_img.pixels[4 * i + 2]
		a := drop_img.pixels[4 * i + 3]
		want_rgb[i] = {
			image.blend(r, a, u8(0x20)),
			image.blend(g, a, u8(0x40)),
			image.blend(b, a, u8(0x60)),
		}
	}
	orig_ptr := raw_data(drop_img.pixels)
	testing.expect(t, image.alpha_drop_if_present(&drop_img, {.blend_background}))
	testing.expect_value(t, drop_img.channels, 3)
	testing.expect_value(t, raw_data(drop_img.pixels), orig_ptr)
	testing.expect(t, bytes.equal(drop_img.pixels[:], mem.slice_to_bytes(want_rgb[:])))

	bg_img := png_save_test_image(3, 2, 4, 16)
	defer delete(bg_img.pixels)
	bg_img.background = image.RGB_Pixel_16{1000, 2000, 3000}
	src16, _ := image.to_rgba16(&bg_img)
	want16: [6]image.RGBA_Pixel_16
	for p, i in src16 {
		want16[i] = {
			image.blend(p.r, p.a, u16(1000)),
			image.blend(p.g, p.a, u16(2000)),
			image.blend(p.b, p.a, u16(3000)),
			65535,
		}
	}
	testing.expect(t, image.blend_background(&bg_img))
	got16, _ := image.to_rgba16(&bg_img)
	testing.expect(t, bytes.equal(mem.slice_to_bytes(got16), mem.slice_to_bytes(want16[:])))

	key_img := image.Image{width = 2, height = 1, channels = 3, depth = 8, background = image.RGB_Pixel_16{0xAAAA, 0xBBBB, 0xCCCC}}
	append(&key_img.pixels, 10, 20, 30, 40, 50, 60)
	defer delete(key_img.pixels)
	testing.expect(t, image.blend_background(&key_img, image.RGBA_Pixel{10, 20, 30, 0}))
	testing.expect(t, bytes.equal(key_img.pixels[:], []u8{0xAA, 0xBB, 0xCC, 40, 50, 60}))
}

@(test)
png_paletted_premultiply :: proc(t: ^testing.T) {
	for name in ([?]string{"tm3n3p02", "tbbn3p08"}) {
		file := fmt_path(name)
		defer delete(file)

		ref, ref_err := png.load(file)
		defer png.destroy(ref)
		testing.expectf(t, ref_err == nil && ref.channels == 4, "%v: reference load failed with %v", name, ref_err)
		if ref_err != nil {
			continue
		}
		rgba, _ := image.to_rgba(ref)

		partial := false
		for p in rgba {
			partial |= p.a != 0 && p.a != 255
		}

		for options in ([?]image.Options{{.alpha_premultiply}, {.alpha_premultiply, .alpha_drop_if_present}}) {
			img, err := png.load(file, options)
			defer png.destroy(img)
			testing.expectf(t, err == nil, "%v %v: load failed with %v", name, options, err)
			if err != nil {
				continue
			}
			want_channels := 3 if .alpha_drop_if_present in options else 4
			testing.expectf(t, img.channels == want_channels, "%v %v: %v channels, expected %v", name, options, img.channels, want_channels)

			for p, i in rgba {
				got: [4]u8
				if want_channels == 3 {
					px, _ := image.to_rgb(img)
					got = {px[i].r, px[i].g, px[i].b, p.a}
				} else {
					px, _ := image.to_rgba(img)
					got = px[i]
				}
				for c in 0..<3 {
					want := int(p[c]) * int(p.a) / 255
					if abs(int(got[c]) - want) > 1 || got.a != p.a {
						testing.expectf(t, false, "%v %v: pixel %v is %v, expected premultiplied %v (partial alpha: %v)", name, options, i, got, p, partial)
						return
					}
				}
			}
		}
	}
}

fmt_path :: proc(name: string) -> string {
	return strings.concatenate({TEST_SUITE_PATH_PNG, "/", name, ".png"})
}
