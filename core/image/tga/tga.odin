// Reader and writer for 8-bit RGB and RGBA `TGA` images.
package tga

/*
	Copyright 2022-2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation.
		Benoit Jacquier: tga loader
*/

import "base:runtime"
import "core:mem"
import "core:image"
import "core:compress"
import "core:strings"

Error   :: image.Error
Image   :: image.Image
Options :: image.Options

GA_Pixel   :: image.GA_Pixel
RGB_Pixel  :: image.RGB_Pixel
RGBA_Pixel :: image.RGBA_Pixel

save_to_buffer  :: proc(output: ^[dynamic]byte, img: ^Image, options := Options{}, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator

	if img == nil {
		return .Invalid_Input_Image
	}

	if output == nil {
		return .Invalid_Output
	}

	if img.width <= 0 || img.height <= 0 || img.width > 65535 || img.height > 65535 || u64(img.width) * u64(img.height) > image.MAX_DIMENSIONS {
		return .Invalid_Input_Image
	}
	pixels := img.width * img.height

	// Our TGA writer supports only 8-bit images with 3 or 4 channels.
	if img.depth != 8 || img.channels < 3 || img.channels > 4 {
		return .Invalid_Input_Image
	}

	if img.channels * pixels != len(img.pixels) {
		return .Invalid_Input_Image
	}

	written := 0

	// Calculate and allocate necessary space.
	necessary := pixels * img.channels + size_of(image.TGA_Header)

	if non_zero_resize(output, necessary) != nil {
		return .Unable_To_Allocate_Or_Resize
	}

	header := image.TGA_Header{
		data_type_code   = .Uncompressed_RGB,
		dimensions       = {u16le(img.width), u16le(img.height)},
		bits_per_pixel   = u8(img.depth * img.channels),
		image_descriptor = 1 << 5, // Origin is top left.
	}
	header_bytes := transmute([size_of(image.TGA_Header)]u8)header

	copy(output[written:], header_bytes[:])
	written += size_of(image.TGA_Header)

	/*
		Encode loop starts here.
	*/
	if img.channels == 3 {
		pix := mem.slice_data_cast([]RGB_Pixel, img.pixels[:])
		out := mem.slice_data_cast([]RGB_Pixel, output[written:])
		for p, i in pix {
			out[i] = p.bgr
		}
	} else if img.channels == 4 {
		pix := mem.slice_data_cast([]RGBA_Pixel, img.pixels[:])
		out := mem.slice_data_cast([]RGBA_Pixel, output[written:])
		for p, i in pix {
			out[i] = p.bgra
		}
	}
	return nil
}

load_from_context :: proc(ctx: ^compress.Context, options := Options{}, allocator := context.allocator) -> (img: ^Image, err: Error) {
	context.allocator = allocator
	options := options
	options  = image.normalize_options(options) or_return

	footer:               image.TGA_Footer
	have_valid_footer    := false
	extension:            image.TGA_Extension
	have_valid_extension := false

	filesize, size_err := compress.size(ctx)
	if .return_metadata in options && size_err == nil && filesize >= size_of(image.TGA_Header) + size_of(image.TGA_Footer) {
		if f, f_err := compress.peek_data(ctx, image.TGA_Footer, filesize - i64(size_of(image.TGA_Footer))); f_err == .None {
			if string(f.signature[:]) == image.New_TGA_Signature {
				have_valid_footer = true
				footer            = f

				if i64(footer.extension_area_offset) + i64(size_of(image.TGA_Extension)) < filesize {
					if e, e_err := compress.peek_data(ctx, image.TGA_Extension, footer.extension_area_offset); e_err == .None {
						if e.extension_size == size_of(image.TGA_Extension) {
							have_valid_extension = true
							extension            = e
						}
					}
				}
			}
		}
	}

	header := compress.read_data(ctx, image.TGA_Header) or_return

	rle_encoding  := false
	color_mapped  := false
	black_white   := false
	src_channels  := 0
	dest_depth    := header.bits_per_pixel
	dest_channels := 0

	#partial switch header.data_type_code {
	case .Compressed_RGB:
		rle_encoding = true
	case .Uncompressed_RGB:
	case .Uncompressed_Black_White:
		black_white = true
		dest_depth  = 8 if .do_not_expand_grayscale in options else 24
	case .Uncompressed_Color_Mapped:
		color_mapped = true
	case .Compressed_Color_Mapped:
		color_mapped = true
		rle_encoding = true
	case .Compressed_Black_White:
		black_white  = true
		rle_encoding = true
		dest_depth   = 8 if .do_not_expand_grayscale in options else 24
	case:
		return nil, .Unsupported_Format
	}

	if color_mapped {
		if header.color_map_type != 1 {
			return nil, .Unsupported_Format
		}
		dest_depth = header.color_map_depth

		if header.bits_per_pixel != 8 || header.color_map_origin != 0 || header.color_map_length > 256 {
			return nil, .Unsupported_Format
		}
	}

	switch dest_depth {
	case 8:
		src_channels  = 1
		dest_channels = 1
	case 15:
		src_channels  = 1 if color_mapped else 2
		dest_channels = 3
	case 16:
		src_channels  = 1 if color_mapped else 2
		dest_channels = 3
	case 24:
		src_channels  = 1 if (color_mapped || black_white) else 3
		dest_channels = 3
	case 32:
		src_channels  = 1 if color_mapped else 4
		dest_channels = 4
	case:
		return nil, .Unsupported_Format
	}

	if color_mapped && .do_not_expand_indexed in options {
		dest_channels = 1
	}

	if header.image_descriptor & IMAGE_DESCRIPTOR_INTERLEAVING_MASK != 0 {
		return nil, .Unsupported_Format
	}

	if header.dimensions[0] == 0 || header.dimensions[1] == 0 {
		return nil, .Invalid_Image_Dimensions
	}

	if u64(header.dimensions[0]) * u64(header.dimensions[1]) > image.MAX_DIMENSIONS {
		return nil, .Image_Dimensions_Too_Large
	}

	loaded_img := new(Image) or_return
	loaded_img.pixels.allocator = allocator
	loaded_img.which            = .TGA
	loaded_img.channels         = dest_channels
	loaded_img.depth            = 8
	loaded_img.width            = int(header.dimensions[0])
	loaded_img.height           = int(header.dimensions[1])
	defer if err != nil {
		destroy(loaded_img)
	}

	image_id_buf: [255]u8
	image_id := ""
	defer if err != nil {
		delete(image_id)
	}
	if e := compress.read_slice(ctx, image_id_buf[:header.id_length]); e != nil {
		return nil, .Corrupt
	}
	if .return_metadata in options {
		id := strings.trim_right_null(string(image_id_buf[:header.id_length]))
		image_id = strings.clone(id) or_return
	}

	if .return_header in options || .return_metadata in options {
		info := new(image.TGA_Info) or_return
		info.header = header
		if .return_metadata in options {
			info.image_id = image_id
			image_id      = ""
			if have_valid_footer {
				info.footer = footer
			}
			if have_valid_extension {
				info.extension = extension
			}
		}
		loaded_img.metadata = info
	}

	if .do_not_decompress_image in options {
		if black_white {
			loaded_img.channels = 1
		}
		return loaded_img, nil
	}

	color_map: []RGBA_Pixel
	if color_mapped {
		color_map = non_zero_make([]RGBA_Pixel, header.color_map_length) or_return
	}
	defer delete(color_map)

	if color_mapped {
		switch header.color_map_depth {
		case 15, 16:
			for i in 0..<header.color_map_length {
				if lut, lut_err := compress.read_data(ctx, GA_Pixel); lut_err != .None {
					return nil, .Corrupt
				} else {
					color_map[i].rg = lut
					color_map[i].ba = 255
				}
			}

		case 24:
			for i in 0..<header.color_map_length {
				if lut, lut_err := compress.read_data(ctx, RGB_Pixel); lut_err != .None {
					return nil, .Corrupt
				} else {
					color_map[i].rgb = lut
					color_map[i].a   = 255
				}
			}

		case 32:
			for i in 0..<header.color_map_length {
				if lut, lut_err := compress.read_data(ctx, RGBA_Pixel); lut_err != .None {
					return nil, .Corrupt
				} else {
					color_map[i] = lut
				}
			}
		}
	}

	non_zero_resize(&loaded_img.pixels, loaded_img.channels * loaded_img.width * loaded_img.height) or_return

	origin_is_top        := header.image_descriptor & IMAGE_DESCRIPTOR_TOP_MASK   != 0
	origin_is_left       := header.image_descriptor & IMAGE_DESCRIPTOR_RIGHT_MASK == 0
	rle_repetition_count := 0
	read_pixel           := true
	is_packet_rle        := false

	pixel: RGBA_Pixel

	stride := loaded_img.width * loaded_img.channels
	line   := 0 if origin_is_top else loaded_img.height - 1

	for _ in 0..<loaded_img.height {
		offset := line * stride + (0 if origin_is_left else (stride - loaded_img.channels))
		for _ in 0..<loaded_img.width {
			if rle_encoding {
				if rle_repetition_count == 0 {
					rle_cmd, rle_err := compress.read_u8(ctx)
					if rle_err != .None {
						return nil, .Corrupt
					}
					is_packet_rle        = (rle_cmd >> 7) != 0
					rle_repetition_count = 1 + int(rle_cmd & 0x7F)
					read_pixel           = true
				} else if !is_packet_rle {
					read_pixel = rle_repetition_count > 0
				} else {
					read_pixel = false
				}
			}
			if read_pixel {
				src: [4]u8
				if compress.read_slice(ctx, src[:src_channels]) != nil {
					return nil, .Corrupt
				}
				switch src_channels {
				case 1:
					if black_white {
						pixel = {src[0], src[0], src[0], 255}
					} else if .do_not_expand_indexed in options {
						pixel = {src[0], 0, 0, 255}
					} else {
						if int(src[0]) >= len(color_map) {
							return nil, .Corrupt
						}
						switch header.color_map_depth {
						case 24, 32:
							pixel = color_map[src[0]].bgra
						case 15, 16:
							lut := color_map[src[0]]
							v := u16(lut.r) | u16(lut.g) << 8
							b := u8( v        & 31) << 3
							g := u8((v >>  5) & 31) << 3
							r := u8((v >> 10) & 31) << 3
							pixel = {r, g, b, 255}
						}
					}

				case 2:
					v := u16(src[0]) | u16(src[1]) << 8
					b := u8( v        & 31) << 3
					g := u8((v >>  5) & 31) << 3
					r := u8((v >> 10) & 31) << 3
					pixel = {r, g, b, 255}

				case 3:
					pixel = {src[2], src[1], src[0], 255}
				case 4:
					pixel = {src[2], src[1], src[0], src[3]}
				case:
					return nil, .Corrupt
				}
			}

			copy(loaded_img.pixels[offset:], pixel[:loaded_img.channels])
			offset += loaded_img.channels if origin_is_left else -loaded_img.channels
			rle_repetition_count -= 1
		}
		line += 1 if origin_is_top else -1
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

load_from_bytes :: proc(data: []byte, options := Options{}, allocator := context.allocator) -> (img: ^Image, err: Error) {
	data := data
	ctx  := compress.init_context_from_slice(&data)
	return load_from_context(&ctx, options, allocator)
}


destroy :: proc(img: ^Image) {
	if img == nil {
		return
	}
	context.allocator = img.pixels.allocator if img.pixels.allocator.procedure != nil else context.allocator

	delete(img.pixels)
	if v, ok := img.metadata.(^image.TGA_Info); ok {
		delete(v.image_id)
		free(v)
	}

	free(img)
}

IMAGE_DESCRIPTOR_INTERLEAVING_MASK :: (1<<6) | (1<<7)
IMAGE_DESCRIPTOR_RIGHT_MASK :: 1<<4
IMAGE_DESCRIPTOR_TOP_MASK   :: 1<<5

@(init, private)
_register :: proc "contextless" () {
	image.register(.TGA, load_from_bytes, destroy, load_from_context)
}