package image

/*
	Copyright 2021-2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation, optimization.
		Ginger Bill:     Cosmetic changes.
*/

import "core:compress"
import "core:mem"
import "core:slice"
import "base:runtime"

normalize_options :: proc(options: Options) -> (normalized: Options, err: Error) {
	if .alpha_add_if_missing in options && .alpha_drop_if_present in options {
		return {}, compress.General_Error.Incompatible_Options
	}
	normalized = options
	if .info in normalized {
		normalized += {.return_metadata, .do_not_decompress_image}
		normalized -= {.info}
	}
	if .return_header in normalized && .return_metadata in normalized {
		normalized -= {.return_header}
	}
	if .do_not_expand_channels in normalized {
		normalized += {.do_not_expand_grayscale, .do_not_expand_indexed}
	}
	return normalized, nil
}

// Function to help with image buffer calculations
compute_buffer_size :: proc(width, height, channels, depth: int, extra_row_bytes := int(0)) -> (size: int) {
	row_bits  := i64(channels) * i64(width) * i64(depth)
	row_bytes := (row_bits + 7) >> 3 + i64(extra_row_bytes)
	return int(row_bytes * i64(height))
}

dimensions_too_large :: proc(width, height: int) -> bool {
	return u64(width) > MAX_DIMENSIONS || u64(height) > MAX_DIMENSIONS || u64(width) * u64(height) > MAX_DIMENSIONS
}

// Take a slice of pixels (`[]RGBA_Pixel`, etc), and return an `Image`
// Don't call `destroy` on the resulting `Image`. Instead, delete the original `pixels` slice.
pixels_to_image :: proc(pixels: [][$N]$E, width: int, height: int) -> (img: Image, ok: bool) where E == u8 || E == u16, N >= 1, N <= 4 {
	if width < 0 || height < 0 || i128(width) * i128(height) != i128(len(pixels)) {
		return {}, false
	}

	img.height   = height
	img.width    = width
	img.depth    = 8 when E == u8 else 16
	img.channels = N

	s := transmute(mem.Raw_Slice)pixels
	d := mem.Raw_Dynamic_Array{
		data = s.data,
		len  = s.len * size_of(E) * N,
		cap  = s.len * size_of(E) * N,
		allocator = mem.nil_allocator(),
	}
	img.pixels = transmute([dynamic]u8)d

	return img, true
}

to_gray :: proc(img: ^Image) -> (pixels: []G_Pixel, ok: bool) {
	return reinterpret_pixels(img, G_Pixel)
}

to_gray16 :: proc(img: ^Image) -> (pixels: []G_Pixel_16, ok: bool) {
	return reinterpret_pixels(img, G_Pixel_16)
}

to_ga :: proc(img: ^Image) -> (pixels: []GA_Pixel, ok: bool) {
	return reinterpret_pixels(img, GA_Pixel)
}

to_ga16 :: proc(img: ^Image) -> (pixels: []GA_Pixel_16, ok: bool) {
	return reinterpret_pixels(img, GA_Pixel_16)
}

to_rgb :: proc(img: ^Image) -> (pixels: []RGB_Pixel, ok: bool) {
	return reinterpret_pixels(img, RGB_Pixel)
}

to_rgb16 :: proc(img: ^Image) -> (pixels: []RGB_Pixel_16, ok: bool) {
	return reinterpret_pixels(img, RGB_Pixel_16)
}

to_rgba :: proc(img: ^Image) -> (pixels: []RGBA_Pixel, ok: bool) {
	return reinterpret_pixels(img, RGBA_Pixel)
}

to_rgba16 :: proc(img: ^Image) -> (pixels: []RGBA_Pixel_16, ok: bool) {
	return reinterpret_pixels(img, RGBA_Pixel_16)
}

@(private)
reinterpret_pixels :: proc(img: ^Image, $T: typeid/[$N]$E) -> (pixels: []T, ok: bool) {
	if img == nil || img.channels != N || img.depth != 8 * size_of(E) || dimensions_too_large(img.width, img.height) {
		return nil, false
	}
	if len(img.pixels) != compute_buffer_size(img.width, img.height, N, 8 * size_of(E)) {
		return nil, false
	}
	return slice.reinterpret([]T, img.pixels[:]), true
}

// When you have an RGB(A) image, but want a particular channel.
return_single_channel :: proc(img: ^Image, channel: Channel) -> (res: ^Image, ok: bool) {
	if !is_valid_image(img) {
		return nil, false
	}

	idx := int(channel)

	if img.channels == 2 && idx == 4 {
		idx = 2
	}

	if idx < 1 || idx > img.channels {
		return nil, false
	}

	buffer_size := compute_buffer_size(img.width, img.height, 1, img.depth)
	t: [dynamic]u8
	if non_zero_resize(&t, buffer_size) != nil {
		delete(t)
		return nil, false
	}

	switch img.depth {
	case 8:
		i := img.pixels[:]
		o := t[:]

		for len(i) > 0 {
			o[0] = i[idx - 1]
			i = i[img.channels:]
			o = o[1:]
		}
	case 16:
		i := mem.slice_data_cast([]u16, img.pixels[:])
		o := mem.slice_data_cast([]u16, t[:])

		for len(i) > 0 {
			o[0] = i[idx - 1]
			i = i[img.channels:]
			o = o[1:]
		}
	case:
		delete(t)
		return nil, false
	}

	alloc_err: runtime.Allocator_Error
	res, alloc_err = new(Image)
	if alloc_err != nil {
		delete(t)
		return nil, false
	}
	res.width      = img.width
	res.height     = img.height
	res.channels   = 1
	res.depth      = img.depth
	res.pixels     = t
	res.background = img.background
	res.metadata   = nil
	res.which      = .Unknown

	return res, true
}

// Does the image have 1 or 2 channels, a valid bit depth (8 or 16),
// Is the pointer valid, are the dimensions valid?
is_valid_grayscale_image :: proc(img: ^Image) -> (ok: bool) {
	// Were we actually given a valid image?
	if img == nil {
		return false
	}

	// Are we a Gray or Gray + Alpha image?
	if img.channels != 1 && img.channels != 2 {
		return false
	}

	// Do we have an acceptable bit depth?
	if img.depth != 8 && img.depth != 16 {
		return false
	}

	if img.width <= 0 || img.height <= 0 || dimensions_too_large(img.width, img.height) {
		return false
	}
	bytes_expected := compute_buffer_size(img.width, img.height, img.channels, img.depth)
	if bytes_expected == 0 || bytes_expected != len(img.pixels) {
		return false
	}

	return true
}

// Does the image have 3 or 4 channels, a valid bit depth (8 or 16),
// Is the pointer valid, are the dimensions valid?
is_valid_color_image :: proc(img: ^Image) -> (ok: bool) {
	// Were we actually given a valid image?
	if img == nil {
		return false
	}

	// Are we an RGB or RGBA image?
	if img.channels != 3 && img.channels != 4 {
		return false
	}

	// Do we have an acceptable bit depth?
	if img.depth != 8 && img.depth != 16 {
		return false
	}

	if img.width <= 0 || img.height <= 0 || dimensions_too_large(img.width, img.height) {
		return false
	}
	bytes_expected := compute_buffer_size(img.width, img.height, img.channels, img.depth)
	if bytes_expected == 0 || bytes_expected != len(img.pixels) {
		return false
	}

	return true
}

// Does the image have 1..=4 channels, a valid bit depth (8 or 16),
// Is the pointer valid, are the dimensions valid?
is_valid_image :: proc(img: ^Image) -> (ok: bool) {
	// Were we actually given a valid image?
	if img == nil {
		return false
	}

	return is_valid_color_image(img) || is_valid_grayscale_image(img)
}

/*
	Add alpha channel if missing, in-place.

	Expects 1..=4 channels (Gray, Gray + Alpha, RGB, RGBA).
	Any other number of channels will be considered an error, returning `false` without modifying the image.
	If the input image already has an alpha channel, it'll return `true` early (without considering optional keyed alpha).

	If an image doesn't already have an alpha channel:
	If the optional `alpha_key` is provided, it will be resolved as follows:
		- For RGB,  if pix = key.rgb -> pix = {0, 0, 0, key.a}
		- For Gray, if pix = key.r  -> pix = {0, key.g}
	Otherwise, an opaque alpha channel will be added.
*/
alpha_add_if_missing :: proc(img: ^Image, alpha_key := Alpha_Key{}) -> (ok: bool) {
	if !is_valid_image(img) {
		return false
	}
	context.allocator = _pixels_allocator(img)

	// We should now have a valid Image with 1..=4 channels. Do we already have alpha?
	if img.channels == 2 || img.channels == 4 {
		// We're done.
		return true
	}

	channels     := img.channels + 1
	bytes_wanted := compute_buffer_size(img.width, img.height, channels, img.depth)

	buf := [dynamic]u8{}

	// Can we allocate the return buffer?
	if non_zero_resize(&buf, bytes_wanted) != nil {
		delete(buf)
		return false
	}

	switch img.depth {
	case 8:
		switch channels {
		case 2:
			// Turn Gray into Gray + Alpha
			inp := mem.slice_data_cast([]G_Pixel,  img.pixels[:])
			out := mem.slice_data_cast([]GA_Pixel, buf[:])

			if key, key_ok := alpha_key.(GA_Pixel); key_ok {
				// We have keyed alpha.
				o: GA_Pixel
				for p in inp {
					if p.r == key.r {
						o = GA_Pixel{0, key.g}
					} else {
						o = GA_Pixel{p.r, 255}
					}
					out[0] = o
					out = out[1:]
				}
			} else {
				// No keyed alpha, just make all pixels opaque.
				o := GA_Pixel{0, 255}
				for p in inp {
					o.r    = p.r
					out[0] = o
					out = out[1:]
				}
			}

		case 4:
			// Turn RGB into RGBA
			inp := mem.slice_data_cast([]RGB_Pixel,  img.pixels[:])
			out := mem.slice_data_cast([]RGBA_Pixel, buf[:])

			if key, key_ok := alpha_key.(RGBA_Pixel); key_ok {
				// We have keyed alpha.
				o: RGBA_Pixel
				for p in inp {
					if p == key.rgb {
						o = RGBA_Pixel{0, 0, 0, key.a}
					} else {
						o = RGBA_Pixel{p.r, p.g, p.b, 255}
					}
					out[0] = o
					out = out[1:]
				}
			} else {
				// No keyed alpha, just make all pixels opaque.
				o := RGBA_Pixel{0, 0, 0, 255}
				for p in inp {
					o.rgb  = p
					out[0] = o
					out = out[1:]
				}
			}
		case:
			// We shouldn't get here.
			unreachable()
		}
	case 16:
		switch channels {
		case 2:
			// Turn Gray into Gray + Alpha
			inp := mem.slice_data_cast([]G_Pixel_16,  img.pixels[:])
			out := mem.slice_data_cast([]GA_Pixel_16, buf[:])

			if key, key_ok := alpha_key.(GA_Pixel_16); key_ok {
				// We have keyed alpha.
				o: GA_Pixel_16
				for p in inp {
					if p.r == key.r {
						o = GA_Pixel_16{0, key.g}
					} else {
						o = GA_Pixel_16{p.r, 65535}
					}
					out[0] = o
					out = out[1:]
				}
			} else {
				// No keyed alpha, just make all pixels opaque.
				o := GA_Pixel_16{0, 65535}
				for p in inp {
					o.r    = p.r
					out[0] = o
					out = out[1:]
				}
			}

		case 4:
			// Turn RGB into RGBA
			inp := mem.slice_data_cast([]RGB_Pixel_16,  img.pixels[:])
			out := mem.slice_data_cast([]RGBA_Pixel_16, buf[:])

			if key, key_ok := alpha_key.(RGBA_Pixel_16); key_ok {
				// We have keyed alpha.
				o: RGBA_Pixel_16
				for p in inp {
					if p == key.rgb {
						o = RGBA_Pixel_16{0, 0, 0, key.a}
					} else {
						o = RGBA_Pixel_16{p.r, p.g, p.b, 65535}
					}
					out[0] = o
					out = out[1:]
				}
			} else {
				// No keyed alpha, just make all pixels opaque.
				o := RGBA_Pixel_16{0, 0, 0, 65535}
				for p in inp {
					o.rgb  = p
					out[0] = o
					out = out[1:]
				}
			}
		case:
			// We shouldn't get here.
			unreachable()
		}
	}

	// If we got here, that means we've now got a buffer with the alpha channel added.
	// Destroy the old pixel buffer and replace it with the new one, and update the channel count.
	delete(img.pixels)
	img.pixels   = buf
	img.channels = channels
	return true
}
alpha_apply_keyed_alpha :: alpha_add_if_missing

/*
	Drop alpha channel if present, in-place.

	Expects 1..=4 channels (Gray, Gray + Alpha, RGB, RGBA).
	Any other number of channels will be considered an error, returning `false` without modifying the image.

	Of the `options`, the following are considered:
	`.alpha_premultiply`
		If the image has an alpha channel, returns image data as follows:
			RGB *= A, Gray = Gray *= A

	`.blend_background`
		If `img.background` is set, it'll be blended in like this:
			RGB = (1 - A) * Background + A * RGB

	If an image has 1 (Gray) or 3 (RGB) channels, it'll return early without modifying the image,
	with one exception: `alpha_key` and `img.background` are present, and `.blend_background` is set.

	In this case a keyed alpha pixel will be replaced with the background color.
*/
alpha_drop_if_present :: proc(img: ^Image, options := Options{}, alpha_key := Alpha_Key{}) -> (ok: bool) {
	if !is_valid_image(img) {
		return false
	}
	context.allocator = _pixels_allocator(img)

	will_it_blend := false
	bg16: RGB_Pixel_16
	if temp_bg, temp_bg_ok := img.background.(RGB_Pixel_16); temp_bg_ok {
		bg16          = temp_bg
		will_it_blend = .blend_background in options
	}

	keyed := false
	switch _ in alpha_key {
	case GA_Pixel:      keyed = img.channels == 1 && img.depth ==  8
	case RGBA_Pixel:    keyed = img.channels == 3 && img.depth ==  8
	case GA_Pixel_16:   keyed = img.channels == 1 && img.depth == 16
	case RGBA_Pixel_16: keyed = img.channels == 3 && img.depth == 16
	}

	if img.channels == 1 || img.channels == 3 {
		if !(will_it_blend && keyed) {
			return true
		}
	}

	channels     := 1 if img.channels < 3 else 3
	bytes_wanted := compute_buffer_size(img.width, img.height, channels, img.depth)

	switch img.depth {
	case 8:
		bg8 := RGB_Pixel{u8(bg16.r >> 8), u8(bg16.g >> 8), u8(bg16.b >> 8)}
		switch img.channels {
		case 1:
			pixels := mem.slice_data_cast([]G_Pixel, img.pixels[:])
			key    := alpha_key.(GA_Pixel).r
			for &p in pixels {
				if p.r == key {
					p.r = bg8.r
				}
			}

		case 2:
			inp := mem.slice_data_cast([]GA_Pixel, img.pixels[:])
			out := mem.slice_data_cast([]G_Pixel,  img.pixels[:bytes_wanted])
			if will_it_blend {
				for p, i in inp {
					out[i].r = blend_single_channel(p.r, p.g, bg8.r)
				}
			} else if .alpha_premultiply in options {
				for p, i in inp {
					out[i].r = blend_single_channel(p.r, p.g, u8(0))
				}
			} else {
				for p, i in inp {
					out[i].r = p.r
				}
			}

		case 3:
			pixels := mem.slice_data_cast([]RGB_Pixel, img.pixels[:])
			key    := alpha_key.(RGBA_Pixel).rgb
			for &p in pixels {
				if p == key {
					p = bg8
				}
			}

		case 4:
			inp := mem.slice_data_cast([]RGBA_Pixel, img.pixels[:])
			out := mem.slice_data_cast([]RGB_Pixel,  img.pixels[:bytes_wanted])
			if will_it_blend {
				for p, i in inp {
					out[i] = {
						blend_single_channel(p.r, p.a, bg8.r),
						blend_single_channel(p.g, p.a, bg8.g),
						blend_single_channel(p.b, p.a, bg8.b),
					}
				}
			} else if .alpha_premultiply in options {
				for p, i in inp {
					out[i] = {
						blend_single_channel(p.r, p.a, u8(0)),
						blend_single_channel(p.g, p.a, u8(0)),
						blend_single_channel(p.b, p.a, u8(0)),
					}
				}
			} else {
				for p, i in inp {
					out[i] = p.rgb
				}
			}
		}

	case 16:
		switch img.channels {
		case 1:
			pixels := mem.slice_data_cast([]G_Pixel_16, img.pixels[:])
			key    := alpha_key.(GA_Pixel_16).r
			for &p in pixels {
				if p.r == key {
					p.r = bg16.r
				}
			}

		case 2:
			inp := mem.slice_data_cast([]GA_Pixel_16, img.pixels[:])
			out := mem.slice_data_cast([]G_Pixel_16,  img.pixels[:bytes_wanted])
			if will_it_blend {
				for p, i in inp {
					out[i].r = blend_single_channel(p.r, p.g, bg16.r)
				}
			} else if .alpha_premultiply in options {
				for p, i in inp {
					out[i].r = blend_single_channel(p.r, p.g, u16(0))
				}
			} else {
				for p, i in inp {
					out[i].r = p.r
				}
			}

		case 3:
			pixels := mem.slice_data_cast([]RGB_Pixel_16, img.pixels[:])
			key    := alpha_key.(RGBA_Pixel_16).rgb
			for &p in pixels {
				if p == key {
					p = bg16
				}
			}

		case 4:
			inp := mem.slice_data_cast([]RGBA_Pixel_16, img.pixels[:])
			out := mem.slice_data_cast([]RGB_Pixel_16,  img.pixels[:bytes_wanted])
			if will_it_blend {
				for p, i in inp {
					out[i] = {
						blend_single_channel(p.r, p.a, bg16.r),
						blend_single_channel(p.g, p.a, bg16.g),
						blend_single_channel(p.b, p.a, bg16.b),
					}
				}
			} else if .alpha_premultiply in options {
				for p, i in inp {
					out[i] = {
						blend_single_channel(p.r, p.a, u16(0)),
						blend_single_channel(p.g, p.a, u16(0)),
						blend_single_channel(p.b, p.a, u16(0)),
					}
				}
			} else {
				for p, i in inp {
					out[i] = p.rgb
				}
			}
		}

	case:
		unreachable()
	}

	resize(&img.pixels, bytes_wanted)
	img.channels = channels
	return true
}

blend_background :: proc(img: ^Image, alpha_key := Alpha_Key{}) -> (ok: bool) {
	if !is_valid_image(img) {
		return false
	}

	bg16, has_bg := img.background.(RGB_Pixel_16)
	if !has_bg {
		return true
	}

	switch img.depth {
	case 8:
		bg8 := RGB_Pixel{u8(bg16.r >> 8), u8(bg16.g >> 8), u8(bg16.b >> 8)}
		switch img.channels {
		case 1:
			if key, key_ok := alpha_key.(GA_Pixel); key_ok {
				pixels := mem.slice_data_cast([]G_Pixel, img.pixels[:])
				for &p in pixels {
					if p.r == key.r {
						p.r = bg8.r
					}
				}
			}
		case 2:
			pixels := mem.slice_data_cast([]GA_Pixel, img.pixels[:])
			for &p in pixels {
				p.r = blend_single_channel(p.r, p.g, bg8.r)
				p.g = 255
			}
		case 3:
			if key, key_ok := alpha_key.(RGBA_Pixel); key_ok {
				pixels := mem.slice_data_cast([]RGB_Pixel, img.pixels[:])
				for &p in pixels {
					if p == key.rgb {
						p = bg8
					}
				}
			}
		case 4:
			pixels := mem.slice_data_cast([]RGBA_Pixel, img.pixels[:])
			for &p in pixels {
				p.r = blend_single_channel(p.r, p.a, bg8.r)
				p.g = blend_single_channel(p.g, p.a, bg8.g)
				p.b = blend_single_channel(p.b, p.a, bg8.b)
				p.a = 255
			}
		}

	case 16:
		switch img.channels {
		case 1:
			if key, key_ok := alpha_key.(GA_Pixel_16); key_ok {
				pixels := mem.slice_data_cast([]G_Pixel_16, img.pixels[:])
				for &p in pixels {
					if p.r == key.r {
						p.r = bg16.r
					}
				}
			}
		case 2:
			pixels := mem.slice_data_cast([]GA_Pixel_16, img.pixels[:])
			for &p in pixels {
				p.r = blend_single_channel(p.r, p.g, bg16.r)
				p.g = 65535
			}
		case 3:
			if key, key_ok := alpha_key.(RGBA_Pixel_16); key_ok {
				pixels := mem.slice_data_cast([]RGB_Pixel_16, img.pixels[:])
				for &p in pixels {
					if p == key.rgb {
						p = bg16
					}
				}
			}
		case 4:
			pixels := mem.slice_data_cast([]RGBA_Pixel_16, img.pixels[:])
			for &p in pixels {
				p.r = blend_single_channel(p.r, p.a, bg16.r)
				p.g = blend_single_channel(p.g, p.a, bg16.g)
				p.b = blend_single_channel(p.b, p.a, bg16.b)
				p.a = 65535
			}
		}
	}
	return true
}

// Apply palette to 8-bit single-channel image and return an 8-bit RGB image, in-place.
// If the image given is not a valid 8-bit single channel image, the procedure will return `false` early.
apply_palette_rgb :: proc(img: ^Image, palette: [256]RGB_Pixel) -> (ok: bool) {
	if img == nil || img.channels != 1 || img.depth != 8 || !is_valid_grayscale_image(img) {
		return false
	}
	context.allocator = _pixels_allocator(img)

	// Can we allocate the return buffer?
	buf := [dynamic]u8{}
	bytes_wanted := compute_buffer_size(img.width, img.height, 3, 8)
	if non_zero_resize(&buf, bytes_wanted) != nil {
		delete(buf)
		return false
	}

	out := mem.slice_data_cast([]RGB_Pixel, buf[:])

	// Apply the palette
	for p, i in img.pixels {
		out[i] = palette[p]
	}

	// If we got here, that means we've now got a buffer with the alpha channel dropped.
	// Destroy the old pixel buffer and replace it with the new one, and update the channel count.
	delete(img.pixels)
	img.pixels   = buf
	img.channels = 3
	return true
}

// Apply palette to 8-bit single-channel image and return an 8-bit RGBA image, in-place.
// If the image given is not a valid 8-bit single channel image, the procedure will return `false` early.
apply_palette_rgba :: proc(img: ^Image, palette: [256]RGBA_Pixel) -> (ok: bool) {
	if img == nil || img.channels != 1 || img.depth != 8 || !is_valid_grayscale_image(img) {
		return false
	}
	context.allocator = _pixels_allocator(img)

	// Can we allocate the return buffer?
	buf := [dynamic]u8{}
	bytes_wanted := compute_buffer_size(img.width, img.height, 4, 8)
	if non_zero_resize(&buf, bytes_wanted) != nil {
		delete(buf)
		return false
	}

	out := mem.slice_data_cast([]RGBA_Pixel, buf[:])

	// Apply the palette
	for p, i in img.pixels {
		out[i] = palette[p]
	}

	// If we got here, that means we've now got a buffer with the alpha channel dropped.
	// Destroy the old pixel buffer and replace it with the new one, and update the channel count.
	delete(img.pixels)
	img.pixels   = buf
	img.channels = 4
	return true
}
apply_palette :: proc{apply_palette_rgb, apply_palette_rgba}

blend_single_channel :: #force_inline proc(fg, alpha, bg: $T) -> (res: T) where T == u8 || T == u16 {
	when T == u8 {
		t := u32(fg) * u32(alpha) + u32(bg) * u32(255 - alpha) + 128
		return u8((t + (t >> 8)) >> 8)
	} else {
		t := u64(fg) * u64(alpha) + u64(bg) * u64(65535 - alpha) + 32768
		return u16((t + (t >> 16)) >> 16)
	}
}

blend_pixel :: #force_inline proc(fg: [$N]$T, alpha: T, bg: [N]T) -> (res: [N]T) where (T == u8 || T == u16), N >= 1, N <= 4 {
	when N == 4 {
		for i in 0..<3 {
			res[i] = blend_single_channel(fg[i], alpha, bg[i])
		}
		res[3] = max(T)
	} else {
		for i in 0..<N {
			res[i] = blend_single_channel(fg[i], alpha, bg[i])
		}
	}
	return
}
blend :: proc{blend_single_channel, blend_pixel}

// For all pixels of the image, multiplies R, G and B by Alpha. This is useful mainly for games rendering anti-aliased transparent sprites.
// Grayscale with alpha images are supported as well.
// Note that some image formats like QOI explicitly do NOT support premultiplied alpha, so you will end up with a non-standard file.
premultiply_alpha :: proc(img: ^Image) -> (ok: bool) {
	if !is_valid_image(img) {
		return false
	}
	switch {
	case img.channels == 2 && img.depth == 8:
		pixels := mem.slice_data_cast([]GA_Pixel, img.pixels[:])
		for &pixel in pixels {
			pixel.r = blend_single_channel(pixel.r, pixel.g, u8(0))
		}
		return true
	case img.channels == 2 && img.depth == 16:
		pixels := mem.slice_data_cast([]GA_Pixel_16, img.pixels[:])
		for &pixel in pixels {
			pixel.r = blend_single_channel(pixel.r, pixel.g, u16(0))
		}
		return true
	case img.channels == 4 && img.depth == 8:
		pixels := mem.slice_data_cast([]RGBA_Pixel, img.pixels[:])
		for &pixel in pixels {
			pixel.r = blend_single_channel(pixel.r, pixel.a, u8(0))
			pixel.g = blend_single_channel(pixel.g, pixel.a, u8(0))
			pixel.b = blend_single_channel(pixel.b, pixel.a, u8(0))
		}
		return true
	case img.channels == 4 && img.depth == 16:
		pixels := mem.slice_data_cast([]RGBA_Pixel_16, img.pixels[:])
		for &pixel in pixels {
			pixel.r = blend_single_channel(pixel.r, pixel.a, u16(0))
			pixel.g = blend_single_channel(pixel.g, pixel.a, u16(0))
			pixel.b = blend_single_channel(pixel.b, pixel.a, u16(0))
		}
		return true
	case:
		return false
	}
}

// Replicates grayscale values into RGB(A) 8- or 16-bit images as appropriate.
// Returns early with `false` if already an RGB(A) image.
expand_grayscale :: proc(img: ^Image) -> (ok: bool) {
	if !is_valid_grayscale_image(img) {
		return false
	}
	context.allocator = _pixels_allocator(img)

	// We should have 1 or 2 channels of 8- or 16 bits now. We need to turn that into 3 or 4.
	// Can we allocate the return buffer?
	buf := [dynamic]u8{}
	bytes_wanted := compute_buffer_size(img.width, img.height, img.channels + 2, img.depth)
	if non_zero_resize(&buf, bytes_wanted) != nil {
		delete(buf)
		return false
	}

	switch img.depth {
	case 8:
		switch img.channels {
		case 1: // Turn Gray into RGB
			out := mem.slice_data_cast([]RGB_Pixel, buf[:])

			for p in img.pixels {
				out[0] = p // Broadcast gray value into RGB components.
				out    = out[1:]
			}

		case 2: // Turn Gray + Alpha into RGBA
			inp := mem.slice_data_cast([]GA_Pixel,   img.pixels[:])
			out := mem.slice_data_cast([]RGBA_Pixel, buf[:])

			for p in inp {
				out[0].rgb = p.r // Gray component.
				out[0].a   = p.g // Alpha component.
				out    = out[1:]
			}

		case:
			unreachable()
		}

	case 16:
		switch img.channels {
		case 1: // Turn Gray into RGB
			inp := mem.slice_data_cast([]u16, img.pixels[:])
			out := mem.slice_data_cast([]RGB_Pixel_16, buf[:])

			for p in inp {
				out[0] = p // Broadcast gray value into RGB components.
				out    = out[1:]
			}

		case 2: // Turn Gray + Alpha into RGBA
			inp := mem.slice_data_cast([]GA_Pixel_16,   img.pixels[:])
			out := mem.slice_data_cast([]RGBA_Pixel_16, buf[:])

			for p in inp {
				out[0].rgb = p.r // Gray component.
				out[0].a   = p.g // Alpha component.
				out    = out[1:]
			}

		case:
			unreachable()
		}

	case:
		unreachable()
	}


	// If we got here, that means we've now got a buffer with the extra alpha channel.
	// Destroy the old pixel buffer and replace it with the new one, and update the channel count.
	delete(img.pixels)
	img.pixels   = buf
	img.channels += 2
	return true
}

@(private)
_pixels_allocator :: proc(img: ^Image) -> runtime.Allocator {
	allocator := img.pixels.allocator
	if allocator.procedure == nil || allocator.procedure == mem.nil_allocator_proc || allocator.procedure == runtime.nil_allocator_proc {
		return context.allocator
	}
	return allocator
}
