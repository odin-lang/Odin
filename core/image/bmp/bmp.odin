// Reader and writer for Microsoft `BMP` images.
package core_image_bmp

/*
	Copyright 2024 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation.
*/

import "core:image"
import "core:compress"
import "core:mem"
import "base:intrinsics"
import "base:runtime"

Error   :: image.Error
Image   :: image.Image
Options :: image.Options

RGB_Pixel  :: image.RGB_Pixel
RGBA_Pixel :: image.RGBA_Pixel

FILE_HEADER_SIZE :: 14
INFO_STUB_SIZE   :: FILE_HEADER_SIZE + size_of(image.BMP_Version)

save_to_buffer  :: proc(output: ^[dynamic]byte, img: ^Image, options := Options{}, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator

	if img == nil {
		return .Invalid_Input_Image
	}

	if output == nil {
		return .Invalid_Output
	}

	if img.width <= 0 || img.height <= 0 || u64(img.width) * u64(img.height) > image.MAX_DIMENSIONS {
		return .Invalid_Input_Image
	}
	pixels := img.width * img.height

	// While the BMP spec (and our loader) support more fanciful image types,
	// `bmp.save` supports only 3 and 4 channel images with a bit depth of 8.
	if img.depth != 8 || img.channels < 3 || img.channels > 4 {
		return .Invalid_Input_Image
	}

	if img.channels * pixels != len(img.pixels) {
		return .Invalid_Input_Image
	}

	header_version    := image.BMP_Version.V4 if img.channels == 4 else image.BMP_Version.V3
	header_size       := u32le(header_version)
	total_header_size := header_size + 14
	pixel_count_bytes := u32le(align4(img.width * img.channels) * img.height)

	header := image.BMP_Header{
		magic            = .Bitmap,
		size             = total_header_size + pixel_count_bytes,
		_res1            = 0,
		_res2            = 0,
		pixel_offset     = total_header_size,
		info_size        = header_version,
		width            = i32le(img.width),
		height           = i32le(img.height),
		planes           = 1,
		bpp              = u16le(8 * img.channels),
		compression      = .Bit_Fields if img.channels == 4 else .RGB,
		image_size       = pixel_count_bytes,
		pels_per_meter   = {2835, 2835},
		colors_used      = 0,
		colors_important = 0,
		masks            = {0x00FF_0000, 0x0000_FF00, 0x0000_00FF, 0xFF00_0000} if img.channels == 4 else {},
		colorspace       = .sRGB if img.channels == 4 else .CALIBRATED_RGB,
	}
	written := 0

	if non_zero_resize(output, int(header.size)) != nil {
		return .Unable_To_Allocate_Or_Resize
	}

	header_bytes := transmute([size_of(image.BMP_Header)]u8)header
	written += int(total_header_size)
	copy(output[:], header_bytes[:written])

	switch img.channels {
	case 3:
		row_bytes  := img.width * img.channels
		row_padded := align4(row_bytes)
		pixels := mem.slice_data_cast([]RGB_Pixel, img.pixels[:])
		for y in 0..<img.height {
			row_offset := row_padded * (img.height - y - 1) + written
			for x in 0..<img.width {
				pix_offset := 3 * x
				output[row_offset + pix_offset + 0] = pixels[0].b
				output[row_offset + pix_offset + 1] = pixels[0].g
				output[row_offset + pix_offset + 2] = pixels[0].r
				pixels = pixels[1:]
			}
			for p in row_bytes..<row_padded {
				output[row_offset + p] = 0
			}
		}

	case 4:
		row_bytes := img.width * img.channels
		pixels    := mem.slice_data_cast([]RGBA_Pixel, img.pixels[:])
		for y in 0..<img.height {
			row_offset := row_bytes * (img.height - y - 1) + written
			for x in 0..<img.width {
				pix_offset := 4 * x
				output[row_offset + pix_offset + 0] = pixels[0].b
				output[row_offset + pix_offset + 1] = pixels[0].g
				output[row_offset + pix_offset + 2] = pixels[0].r
				output[row_offset + pix_offset + 3] = pixels[0].a
				pixels = pixels[1:]
			}
		}
	}
	return
}


load_from_bytes :: proc(data: []byte, options := Options{}, allocator := context.allocator) -> (img: ^Image, err: Error) {
	data := data
	ctx  := compress.init_context_from_slice(&data)
	return load_from_context(&ctx, options, allocator)
}

@(optimization_mode="favor_size")
load_from_context :: proc(ctx: ^compress.Context, options := Options{}, allocator := context.allocator) -> (img: ^Image, err: Error) {
	context.allocator = allocator
	options := options
	options  = image.normalize_options(options) or_return

	info_buf: [size_of(image.BMP_Header)]u8
	stub_buf: [INFO_STUB_SIZE]u8

	compress.read_ptr(ctx, &stub_buf) or_return
	copy(info_buf[:], stub_buf[:])
	stub_info := transmute(image.BMP_Header)info_buf

	if stub_info.magic != .Bitmap {
		for v in image.BMP_Magic {
			if stub_info.magic == v {
				return nil, .Unsupported_OS2_File
			}
		}
		return nil, .Invalid_Signature
	}

	info: image.BMP_Header
	switch stub_info.info_size {
	case .OS2_v1:
		os2_data := compress.read_data(ctx, image.OS2_Header) or_return

		info        = transmute(image.BMP_Header)info_buf
		info.width  = i32le(os2_data.width)
		info.height = i32le(os2_data.height)
		info.planes = os2_data.planes
		info.bpp    = os2_data.bpp

		switch info.bpp {
		case 1, 4, 8, 24:
		case:
			return nil, .Unsupported_BPP
		}

	case .ABBR_16 ..= .V5:
		buf_to_read := info_buf[INFO_STUB_SIZE:]
		to_read     := int(stub_info.info_size) - size_of(image.BMP_Version)
		if to_read > len(buf_to_read) {
			return nil, .Unsupported_BMP_Version
		}
		buf_to_read = buf_to_read[:to_read]
		compress.read_slice(ctx, buf_to_read) or_return

		info = transmute(image.BMP_Header)info_buf
	case:
		return nil, .Unsupported_BMP_Version
	}

	w := u64(abs(i64(info.width)))
	h := u64(abs(i64(info.height)))
	if w == 0 || h == 0 {
		return nil, .Invalid_Image_Dimensions
	}
	if w * h > image.MAX_DIMENSIONS {
		return nil, .Image_Dimensions_Too_Large
	}

	bm:      Bitmask
	bm_read: int
	has_alpha := false
	is_indexed := false

	switch info.compression {
	case .Bit_Fields, .Alpha_Bit_Fields:
		switch info.bpp {
		case 16, 32:
			bm, bm_read = read_or_make_bit_masks(ctx, info) or_return
			has_alpha   = bm.bits.a > 0
		case:
			if is_os2(info.info_size) {
				return nil, .Unsupported_Compression
			}
			return nil, .Unsupported_BPP
		}
	case .RGB:
		switch info.bpp {
		case 1, 2, 4, 8:
			is_indexed = true
		case 16, 32:
			bm, bm_read = read_or_make_bit_masks(ctx, info) or_return
		case 24:
		case:
			return nil, .Unsupported_BPP
		}
	case .RLE4:
		if info.bpp != 4 {
			return nil, .Unsupported_BPP
		}
		is_indexed = true
	case .RLE8:
		if info.bpp != 8 {
			return nil, .Unsupported_BPP
		}
		is_indexed = true
	case .CMYK, .CMYK_RLE4, .CMYK_RLE8: fallthrough
	case .PNG, .JPEG:                   fallthrough
	case: return nil, .Unsupported_Compression
	}

	loaded_img := new(Image) or_return
	loaded_img.pixels.allocator = allocator
	loaded_img.which            = .BMP
	loaded_img.width            = int(w)
	loaded_img.height           = int(h)
	loaded_img.depth            = 8
	defer if err != nil {
		destroy(loaded_img)
	}

	if .return_header in options || .return_metadata in options {
		bmp_info := new(image.BMP_Info) or_return
		bmp_info.info       = info
		loaded_img.metadata = bmp_info
	}

	keep_indexed := is_indexed && .do_not_expand_indexed in options
	loaded_img.channels = 1 if keep_indexed else (4 if has_alpha else 3)

	if .do_not_decompress_image in options {
		return loaded_img, nil
	}

	switch info.compression {
	case .Bit_Fields, .Alpha_Bit_Fields, .RGB:
		make_output(loaded_img, allocator, zeroed = false)                    or_return
		decode_rgb(ctx, loaded_img, info, bm, bm_read, keep_indexed, allocator) or_return
	case .RLE4, .RLE8:
		make_output(loaded_img, allocator, zeroed = true)               or_return
		decode_rle(ctx, loaded_img, info, keep_indexed, allocator)      or_return
	case .CMYK, .CMYK_RLE4, .CMYK_RLE8, .PNG, .JPEG:
		return nil, .Unsupported_Compression
	}

	if info.height < 0 {
		row_bytes := loaded_img.width * loaded_img.channels
		for y in 0..<loaded_img.height / 2 {
			top := loaded_img.pixels[y * row_bytes:][:row_bytes]
			bot := loaded_img.pixels[(loaded_img.height - y - 1) * row_bytes:][:row_bytes]
			for x in 0..<row_bytes {
				top[x], bot[x] = bot[x], top[x]
			}
		}
	}

	if .alpha_drop_if_present in options {
		if !image.alpha_drop_if_present(loaded_img, options) {
			return nil, .Post_Processing_Error
		}
	} else if .alpha_premultiply in options && (loaded_img.channels == 2 || loaded_img.channels == 4) {
		if !image.premultiply_alpha(loaded_img) {
			return nil, .Post_Processing_Error
		}
	} else if .alpha_add_if_missing in options && (loaded_img.channels == 1 || loaded_img.channels == 3) {
		if !image.alpha_add_if_missing(loaded_img) {
			return nil, runtime.Allocator_Error.Out_Of_Memory
		}
	}

	return loaded_img, nil
}

is_os2 :: proc(version: image.BMP_Version) -> (res: bool) {
	#partial switch version {
	case .OS2_v1, .OS2_v2: return true
	case: return false
	}
}

make_output :: proc(img: ^Image, allocator := context.allocator, zeroed := true) -> (err: Error) {
	assert(img != nil)
	bytes_needed := img.channels * img.height * img.width
	if zeroed {
		img.pixels = make([dynamic]u8, bytes_needed, allocator) or_return
	} else {
		img.pixels = non_zero_make([dynamic]u8, bytes_needed, allocator) or_return
	}
	return nil
}

write :: proc(img: ^Image, x, y: int, pix: RGB_Pixel) -> (err: Error) {
	if y >= img.height || x >= img.width {
		return .Corrupt
	}
	out := mem.slice_data_cast([]RGB_Pixel, img.pixels[:])
	assert(img.height >= 1 && img.width >= 1)
	out[(img.height - y - 1) * img.width + x] = pix
	return
}

@(private)
write_rgba :: proc(img: ^Image, x, y: int, pix: RGBA_Pixel) -> (err: Error) {
	if y >= img.height || x >= img.width {
		return .Corrupt
	}
	out := mem.slice_data_cast([]RGBA_Pixel, img.pixels[:])
	out[(img.height - y - 1) * img.width + x] = pix
	return
}

@(private)
write_indexed :: proc(img: ^Image, x, y: int, pix: u8) -> (err: Error) {
	if y >= img.height || x >= img.width {
		return .Corrupt
	}
	img.pixels[(img.height - y - 1) * img.width + x] = pix
	return
}

Bitmask :: struct {
	mask:  [4]u32le `fmt:"b"`,
	shift: [4]u32le,
	bits:  [4]u32le,
}

read_or_make_bit_masks :: proc(ctx: ^compress.Context, info: image.BMP_Header) -> (res: Bitmask, read: int, err: Error) {
	ctz :: intrinsics.count_trailing_zeros
	c1s :: intrinsics.count_ones

	#partial switch info.compression {
	case .RGB:
		switch info.bpp {
		case 16:
			return {
				mask  = {31 << 10, 31 << 5, 31, 0},
				shift = {      10,       5,  0, 0},
				bits  = {       5,       5,  5, 0},
			}, int(4 * info.colors_used), nil

		case 32:
			return {
				mask  = {255 << 16, 255 << 8, 255, 255 << 24},
				shift = {       16,        8,        0,   24},
				bits  = {        8,        8,        8,    8},
			}, int(4 * info.colors_used), nil

		case: return {}, 0, .Unsupported_BPP
		}
	case .Bit_Fields, .Alpha_Bit_Fields:
		bf := info.masks
		alpha_mask := false
		bit_count: u32le

		#partial switch info.info_size {
		case .ABBR_52 ..= .V5:
			// All possible BMP header sizes 52+ bytes long, includes V4 + V5
			// Bit fields were read as part of the header
			// V3 header is 40 bytes. We need 56 at a minimum for RGBA bit fields in the next section.
			if info.info_size >= .ABBR_56 {
				alpha_mask = true
			}

		case .V3:
			// Version 3 doesn't have a bit field embedded, but can still have a 3 or 4 color bit field.
			// Because it wasn't read as part of the header, we need to read it now.

			if info.compression == .Alpha_Bit_Fields {
				bf = compress.read_data(ctx, [4]u32le) or_return
				alpha_mask = true
				read = 16
			} else {
				bf.xyz = compress.read_data(ctx, [3]u32le) or_return
				read = 12
			}

		case:
			// Bit fields are unhandled for this BMP version
			return {}, 0, .Bitfield_Version_Unhandled
		}

		if alpha_mask {
			res = {
				mask  = {bf.r,      bf.g,      bf.b,      bf.a},
				shift = {ctz(bf.r), ctz(bf.g), ctz(bf.b), ctz(bf.a)},
				bits  = {c1s(bf.r), c1s(bf.g), c1s(bf.b), c1s(bf.a)},
			}

			bit_count = res.bits.r + res.bits.g + res.bits.b + res.bits.a
		} else {
			res = {
				mask  = {bf.r,      bf.g,      bf.b,      0},
				shift = {ctz(bf.r), ctz(bf.g), ctz(bf.b), 0},
				bits  = {c1s(bf.r), c1s(bf.g), c1s(bf.b), 0},
			}

			bit_count = res.bits.r + res.bits.g + res.bits.b
		}

		if bit_count > u32le(info.bpp) {
			err = .Bitfield_Sum_Exceeds_BPP
		}

		overlapped := res.mask.r | res.mask.g | res.mask.b | res.mask.a
		if c1s(overlapped) < bit_count {
			err = .Bitfield_Overlapped
		}
		return res, read, err

	case:
		return {}, 0, .Unsupported_Compression
	}
	return
}

scale :: proc(val: $T, mask, shift, bits: u32le) -> (res: u8) {
	if bits == 0 { return 0 } // Guard against malformed bit fields
	v := (u32le(val) & mask) >> shift
	mask_in := u32le(1 << bits) - 1
	return u8(v * 255 / mask_in)
}

decode_rgb :: proc(ctx: ^compress.Context, img: ^Image, info: image.BMP_Header, bm: Bitmask, bm_read: int, keep_indexed: bool, allocator := context.allocator) -> (err: Error) {
	pixel_offset := int(info.pixel_offset)
	pixel_offset -= int(info.info_size) + FILE_HEADER_SIZE

	palette: [256]RGBA_Pixel

	colors_used := min(256, 1 << info.bpp if info.colors_used == 0 else info.colors_used)
	max_colors  := max(0, pixel_offset / 3 if info.info_size == .OS2_v1 else pixel_offset / 4)
	colors_used  = min(colors_used, u32le(max_colors))

	switch info.bpp {
	case 1:
		if info.info_size == .OS2_v1 {
			for i in 0..<colors_used {
				palette[i].rgb = compress.read_data(ctx, RGB_Pixel) or_return
			}
			pixel_offset -= int(3 * colors_used)
		} else {
			for i in 0..<colors_used {
				palette[i] = compress.read_data(ctx, RGBA_Pixel) or_return
			}
			pixel_offset -= int(4 * colors_used)
		}
		skip_space(ctx, pixel_offset)

		data := non_zero_make([]byte, (img.width + 7) / 8, allocator) or_return
		defer delete(data, allocator)

		for y in 0..<img.height {
			compress.read_slice(ctx, data) or_return
			for x in 0..<img.width {
				shift := u8(7 - (x & 0x07))
				p := (data[x / 8] >> shift) & 0x01
				if keep_indexed {
					write_indexed(img, x, y, p) or_return
				} else {
					write(img, x, y, palette[p].bgr) or_return
				}
			}
		}

	case 2:
		for i in 0..<colors_used {
			palette[i] = compress.read_data(ctx, RGBA_Pixel) or_return
		}
		pixel_offset -= int(4 * colors_used)
		skip_space(ctx, pixel_offset)

		data := non_zero_make([]byte, (img.width + 3) / 4, allocator) or_return
		defer delete(data, allocator)

		for y in 0..<img.height {
			compress.read_slice(ctx, data) or_return
			for x in 0..<img.width {
				shift := 6 - (x & 0x03) << 1
				p := (data[x / 4] >> u8(shift)) & 0x03
				if keep_indexed {
					write_indexed(img, x, y, p) or_return
				} else {
					write(img, x, y, palette[p].bgr) or_return
				}
			}
		}

	case 4:
		if info.info_size == .OS2_v1 {
			for i in 0..<colors_used {
				palette[i].rgb = compress.read_data(ctx, RGB_Pixel) or_return
			}
			pixel_offset -= int(3 * colors_used)
		} else {
			for i in 0..<colors_used {
				palette[i] = compress.read_data(ctx, RGBA_Pixel) or_return
			}
			pixel_offset -= int(4 * colors_used)
		}
		skip_space(ctx, pixel_offset)

		data := non_zero_make([]byte, (img.width + 1) / 2, allocator) or_return
		defer delete(data, allocator)

		for y in 0..<img.height {
			compress.read_slice(ctx, data) or_return
			for x in 0..<img.width {
				p := (data[x / 2] >> 4 if x & 1 == 0 else data[x / 2]) & 0x0f
				if keep_indexed {
					write_indexed(img, x, y, p) or_return
				} else {
					write(img, x, y, palette[p].bgr) or_return
				}
			}
		}

	case 8:
		if info.info_size == .OS2_v1 {
			for i in 0..<colors_used {
				palette[i].rgb = compress.read_data(ctx, RGB_Pixel) or_return
			}
			pixel_offset -= int(3 * colors_used)
		} else {
			for i in 0..<colors_used {
				palette[i] = compress.read_data(ctx, RGBA_Pixel) or_return
			}
			pixel_offset -= int(4 * colors_used)
		}
		skip_space(ctx, pixel_offset)

		data := non_zero_make([]byte, align4(img.width), allocator) or_return
		defer delete(data, allocator)

		for y in 0..<img.height {
			compress.read_slice(ctx, data) or_return
			for x in 0..<img.width {
				if keep_indexed {
					write_indexed(img, x, y, data[x]) or_return
				} else {
					write(img, x, y, palette[data[x]].bgr) or_return
				}
			}
		}

	case 16:
		pixel_offset -= bm_read
		skip_space(ctx, pixel_offset)

		data := non_zero_make([]byte, align4(img.width * 2), allocator) or_return
		defer delete(data, allocator)

		for y in 0..<img.height {
			compress.read_slice(ctx, data) or_return
			pixels := mem.slice_data_cast([]u16le, data)
			for x in 0..<img.width {
				v := pixels[x]
				r := scale(v, bm.mask.r, bm.shift.r, bm.bits.r)
				g := scale(v, bm.mask.g, bm.shift.g, bm.bits.g)
				b := scale(v, bm.mask.b, bm.shift.b, bm.bits.b)
				if img.channels == 4 {
					a := scale(v, bm.mask.a, bm.shift.a, bm.bits.a)
					write_rgba(img, x, y, RGBA_Pixel{r, g, b, a}) or_return
				} else {
					write(img, x, y, RGB_Pixel{r, g, b}) or_return
				}
			}
		}

	case 24:
		skip_space(ctx, pixel_offset)

		data := non_zero_make([]byte, align4(img.width * 3), allocator) or_return
		defer delete(data, allocator)

		for y in 0..<img.height {
			compress.read_slice(ctx, data) or_return
			pixels := mem.slice_data_cast([]RGB_Pixel, data)
			for x in 0..<img.width {
				write(img, x, y, pixels[x].bgr) or_return
			}
		}

	case 32:
		pixel_offset -= bm_read
		skip_space(ctx, pixel_offset)

		data := non_zero_make([]byte, img.width * size_of(RGBA_Pixel), allocator) or_return
		defer delete(data, allocator)

		for y in 0..<img.height {
			compress.read_slice(ctx, data) or_return
			pixels := mem.slice_data_cast([]u32le, data)
			for x in 0..<img.width {
				v := pixels[x]
				r := scale(v, bm.mask.r, bm.shift.r, bm.bits.r)
				g := scale(v, bm.mask.g, bm.shift.g, bm.bits.g)
				b := scale(v, bm.mask.b, bm.shift.b, bm.bits.b)
				if img.channels == 4 {
					a := scale(v, bm.mask.a, bm.shift.a, bm.bits.a)
					write_rgba(img, x, y, RGBA_Pixel{r, g, b, a}) or_return
				} else {
					write(img, x, y, RGB_Pixel{r, g, b}) or_return
				}
			}
		}

	case:
		return .Unsupported_BPP
	}
	return nil
}

decode_rle :: proc(ctx: ^compress.Context, img: ^Image, info: image.BMP_Header, keep_indexed: bool, allocator := context.allocator) -> (err: Error) {
	pixel_offset := int(info.pixel_offset)
	pixel_offset -= int(info.info_size) + FILE_HEADER_SIZE

	palette: [256]RGBA_Pixel

	switch info.bpp {
	case 4:
		colors_used := info.colors_used if info.colors_used > 0 else 16
		colors_used  = min(colors_used, 16)

		for i in 0..<colors_used {
			palette[i] = compress.read_data(ctx, RGBA_Pixel) or_return
			pixel_offset -= size_of(RGBA_Pixel)
		}
		skip_space(ctx, pixel_offset)

		if info.size < info.pixel_offset {
			return .Corrupt
		}
		pixel_size := info.size - info.pixel_offset
		if u64(pixel_size) > u64(max(int)) - 4 {
			return .Corrupt
		}
		if remaining, size_err := compress.size(ctx); size_err == nil && remaining < i64(pixel_size) {
			return .Corrupt
		}

		data := make([]u8, int(pixel_size) + 4, allocator) or_return
		defer delete(data, allocator)

		if compress.read_slice(ctx, data[:pixel_size]) != nil {
			return .Corrupt
		}

		y, x  := 0, 0
		index := 0
		for {
			if len(data[index:]) < 2 {
				return .Corrupt
			}

			if data[index] > 0 {
				for count in 0..<data[index] {
					val := (data[index + 1] >> 0) & 0x0f if count & 1 == 1 else (data[index + 1] >> 4) & 0x0f
					if keep_indexed {
						write_indexed(img, x, y, val)
					} else {
						write(img, x, y, palette[val].bgr)
					}
					x += 1
				}
				index += 2
			} else {
				switch data[index + 1] {
				case 0:
					x = 0; y += 1
					index += 2
				case 1:
					return nil
				case 2:
					if len(data[index:]) < 4 {
						return .Corrupt
					}
					x += int(data[index + 2])
					y += int(data[index + 3])
					index += 4
				case:
					run_length := int(data[index + 1])
					aligned    := (align4(run_length) >> 1) + 2

					if index + aligned >= len(data) {
						return .Corrupt
					}

					for count in 0..<run_length {
						val := data[index + 2 + count / 2]
						if count & 1 == 1 {
							val &= 0xf
						} else {
							val = val >> 4
						}
						if keep_indexed {
							write_indexed(img, x, y, val)
						} else {
							write(img, x, y, palette[val].bgr)
						}
						x += 1
					}
					index += aligned
				}
			}
		}

	case 8:
		colors_used := info.colors_used if info.colors_used > 0 else 256
		colors_used  = min(colors_used, 256)

		for i in 0..<colors_used {
			palette[i] = compress.read_data(ctx, RGBA_Pixel) or_return
			pixel_offset -= size_of(RGBA_Pixel)
		}
		skip_space(ctx, pixel_offset)

		if info.size < info.pixel_offset {
			return .Corrupt
		}
		pixel_size := info.size - info.pixel_offset
		if u64(pixel_size) > u64(max(int)) - 4 {
			return .Corrupt
		}
		if remaining, size_err := compress.size(ctx); size_err == nil && remaining < i64(pixel_size) {
			return .Corrupt
		}

		data := make([]u8, int(pixel_size) + 4, allocator) or_return
		defer delete(data, allocator)

		if compress.read_slice(ctx, data[:pixel_size]) != nil {
			return .Corrupt
		}

		y, x  := 0, 0
		index := 0
		for {
			if len(data[index:]) < 2 {
				return .Corrupt
			}

			if data[index] > 0 {
				for _ in 0..<data[index] {
					if keep_indexed {
						write_indexed(img, x, y, data[index + 1])
					} else {
						write(img, x, y, palette[data[index + 1]].bgr)
					}
					x += 1
				}
				index += 2
			} else {
				switch data[index + 1] {
				case 0:
					x = 0; y += 1
					index += 2
				case 1:
					return nil
				case 2:
					if len(data[index:]) < 4 {
						return .Corrupt
					}
					x += int(data[index + 2])
					y += int(data[index + 3])
					index += 4
				case:
					run_length := int(data[index + 1])
					aligned    := align2(run_length) + 2

					if index + aligned >= len(data) {
						return .Corrupt
					}
					for count in 0..<run_length {
						if keep_indexed {
							write_indexed(img, x, y, data[index + 2 + count])
						} else {
							write(img, x, y, palette[data[index + 2 + count]].bgr)
						}
						x += 1
					}
					index += aligned
				}
			}
		}

	case:
		return .Unsupported_BPP
	}
	return nil
}

align2 :: proc(width: int) -> (stride: int) {
	stride = width
	if width & 1 != 0 {
		stride += 2 - (width & 1)
	}
	return
}

align4 :: proc(width: int) -> (stride: int) {
	stride = width
	if width & 3 != 0 {
		stride += 4 - (width & 3)
	}
	return
}

skip_space :: proc(ctx: ^compress.Context, bytes_to_skip: int) -> (err: Error) {
	if bytes_to_skip < 0 {
		return .Corrupt
	}
	for _ in 0..<bytes_to_skip {
		compress.read_u8(ctx) or_return
	}
	return
}

// Cleanup of image-specific data.
destroy :: proc(img: ^Image) {
	if img == nil {
		// Nothing to do. Load must've returned with an error.
		return
	}
	context.allocator = img.pixels.allocator if img.pixels.allocator.procedure != nil else context.allocator

	delete(img.pixels)
	if v, ok := img.metadata.(^image.BMP_Info); ok {
		free(v)
	}
	free(img)
}

@(init, private)
_register :: proc "contextless" () {
	image.register(.BMP, load_from_bytes, destroy, load_from_context)
}