package png

/*
	Copyright 2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation.
		Ginger Bill:     Cosmetic changes.
*/

import "base:runtime"
import "core:compress"
import "core:compress/deflate"
import "core:encoding/endian"
import "core:hash"
import "core:image"
import "core:io"
import "core:mem"
import "core:strings"

/*
Decodes a PNG image from an in-memory byte slice

*Allocates Using Provided Allocator*

Inputs:
- data: Complete PNG byte stream
- options: Load and post-processing options (default: {})
- allocator: For the returned `Image`, its pixels, and metadata (default: context.allocator)

Returns:
- img: The loaded image, freed with `destroy`, or `nil` on error
- err: As `load_from_context`
*/
load_from_bytes :: proc(data: []byte, options := Options{}, allocator := context.allocator) -> (img: ^Image, err: Error) {
	data := data
	ctx  := compress.init_context_from_slice(&data)
	return load_from_context(&ctx, options, allocator)
}

/*
Decodes a PNG image from a `compress.Context`

Honors all load `options`.

*Allocates Using Provided Allocator*

Inputs:
- ctx: Input stream positioned at the 8-byte PNG signature
- options: Load and post-processing options (default: {})
- allocator: For the returned `Image`, its pixels, and metadata (default: context.allocator)

Returns:
- img: The loaded image, freed with `destroy`, or `nil` on error
- err: `.Invalid_Signature`, a `PNG_Error`, a `compress` or `io` error, an allocation error, or `nil`
*/
load_from_context :: proc(ctx: ^compress.Context, options := Options{}, allocator := context.allocator) -> (img: ^Image, err: Error) {
	context.allocator = allocator
	options := options
	options  = image.normalize_options(options) or_return

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.temp_allocator == allocator)

	signature, io_error := compress.read_data(ctx, Signature)
	if io_error != .None || signature != .PNG {
		return nil, .Invalid_Signature
	}

	loaded_img := new(Image) or_return
	loaded_img.pixels.allocator = allocator
	loaded_img.which            = .PNG
	defer if err != nil {
		destroy(loaded_img)
	}

	info: ^image.PNG_Info
	if .return_header in options || .return_metadata in options {
		info = new(image.PNG_Info) or_return
		loaded_img.metadata = info
	}

	idat: []u8
	idat_b: [dynamic]u8
	defer delete(idat_b)
	expected_size: int
	idat_length      := u64(0)
	idat_chunk_count := 0

	c:	image.PNG_Chunk
	ch:     image.PNG_Chunk_Header
	skip_chunk: bool
	skip_corrupt := .skip_corrupt_ancillary in options
	e:      io.Error

	header:	image.PNG_IHDR

	// State to ensure correct chunk ordering.
	seen: Seen_Chunks
	first := true

	_plte := PLTE{}
	trns := image.PNG_Chunk{}
	trns_gray_key: [2]u8
	splt_names := make([dynamic]string, context.temp_allocator)
	anim: Animation
	hist: []u8

	final_image_channels := 0

	for (.IEND not_in seen) {
		ch, e = compress.peek_data(ctx, image.PNG_Chunk_Header)
		if e != .None {
			return nil, compress.General_Error.Stream_Too_Short
		}

		slot, tracked := chunk_slot(ch.type)
		if tracked {
			if placement := check_chunk_placement(slot, seen, .Paletted in header.color_type); placement != .None {
				if .ignore_duplicate_chunks not_in options {
					return nil, placement
				}
				_, _ = read_ancillary_chunk(ctx, ch.type, skip_corrupt) or_return
				first = false
				continue
			}
		}

		#partial switch ch.type {
		case .IHDR:
			if .IHDR in seen || !first {
				return nil, .IHDR_Not_First_Chunk
			}
			seen += {.IHDR}

			header = read_header(ctx) or_return

			if .Paletted in header.color_type {
				// Color type 3
				loaded_img.channels = 1
				final_image_channels = 3
				loaded_img.depth    = 8
			} else if .Color in header.color_type {
				// Color image without a palette
				loaded_img.channels = 3
				final_image_channels = 3
				loaded_img.depth    = int(header.bit_depth)
			} else {
				// Grayscale
				loaded_img.channels = 1
				final_image_channels = 1
				loaded_img.depth    = int(header.bit_depth)
			}

			if .Alpha in header.color_type {
				loaded_img.channels += 1
				final_image_channels += 1
			}

			if loaded_img.channels == 0 || loaded_img.depth == 0 {
				return nil, .IHDR_Corrupt
			}

			loaded_img.width  = int(header.width)
			loaded_img.height = int(header.height)

			if info != nil {
				info.header = header
			}

			if .return_header in options && .return_metadata not_in options && .do_not_decompress_image in options {
				return loaded_img, nil
			}

			// Calculate the expected output size, to help `inflate` make better decisions about the output buffer.
			// We'll also use it to check the returned buffer size is what we expected it to be.
			// Let's calcalate the expected size of the IDAT based on its dimensions, and whether or not it's interlaced.
			if header.interlace_method != .Adam7 {
				expected_size = compute_buffer_size(int(header.width), int(header.height), int(loaded_img.channels), int(header.bit_depth), 1)
			} else {
				// Because Adam7 divides the image up into sub-images, and each scanline must start
				// with a filter byte, Adam7 interlaced images can have a larger raw size.
				for p := 0; p < 7; p += 1 {
					x := (int(header.width)  - ADAM7_X_ORIG[p] + ADAM7_X_SPACING[p] - 1) / ADAM7_X_SPACING[p]
					y := (int(header.height) - ADAM7_Y_ORIG[p] + ADAM7_Y_SPACING[p] - 1) / ADAM7_Y_SPACING[p]
					if x > 0 && y > 0 {
						expected_size += compute_buffer_size(int(x), int(y), int(loaded_img.channels), int(header.bit_depth), 1)
					}
				}
			}

		case .PLTE:
			if .PLTE in seen {
				return nil, .Duplicate_Chunk
			}
			if seen & {.tRNS, .bKGD, .hIST} != {} && .ignore_duplicate_chunks not_in options {
				return nil, .Chunk_Out_Of_Order
			}
			seen += {.PLTE}
			ct := transmute(u8)header.color_type
			if .IDAT in seen || ct == 0 || ct == 4 {
				return nil, .PLTE_Encountered_Unexpectedly
			}

			c = read_chunk(ctx) or_return

			if c.header.length == 0 || c.header.length % 3 != 0 || c.header.length > 768 {
				return nil, .PLTE_Invalid_Length
			}
			if ct == 3 && c.header.length / 3 > 1 << header.bit_depth {
				return nil, .PLTE_Invalid_Length
			}
			plte_ok: bool
			_plte, plte_ok = plte(c)
			if !plte_ok {
				return nil, .PLTE_Invalid_Length
			}

			if .return_metadata in options {
				append_chunk(&info.chunks, c) or_return
			}

		case .IDAT:
			// If we only want image metadata and don't want the pixel data, we can early out.
			if .IHDR not_in seen {
				return nil, .IHDR_Not_First_Chunk
			}
			if has_conflicting_chunks(seen) {
				return nil, .Invalid_Chunk_Data
			}

			if .return_metadata not_in options && .do_not_decompress_image in options {
				loaded_img.channels = final_image_channels
				return loaded_img, nil
			}

			// There must be at least 1 IDAT, contiguous if more.
			if .IDAT in seen {
				return nil, .IDAT_Must_Be_Contiguous
			}

			if idat_length > 0 {
				return nil, .IDAT_Must_Be_Contiguous
			}

			if info != nil {
				info.pre_idat_chunk_count = len(info.chunks)
			}

			next := ch.type
			for next == .IDAT {
				c = read_chunk(ctx) or_return

				if len(idat) == 0 {
					idat = c.data
				} else {
					if len(idat_b) == 0 {
						append(&idat_b, ..idat) or_return
					}
					append(&idat_b, ..c.data) or_return
					idat = idat_b[:]
				}
				idat_length      += u64(c.header.length)
				idat_chunk_count += 1

				if idat_length > MAX_IDAT_SIZE {
					return nil, image.PNG_Error.IDAT_Size_Too_Large
				}

				ch, e = compress.peek_data(ctx, image.PNG_Chunk_Header)
				if e != .None {
					return nil, compress.General_Error.Stream_Too_Short
				}
				next = ch.type
			}

			if int(idat_length) != len(idat) {
				return nil, .IDAT_Corrupt
			}
			if info != nil {
				info.idat_size        = idat_length
				info.idat_chunk_count = idat_chunk_count
			}
			seen += {.IDAT}

		case .IEND:
			c = read_chunk(ctx) or_return
			if len(c.data) != 0 {
				return nil, .Invalid_Chunk_Length
			}
			if _, trailing := compress.peek_data(ctx, u8); trailing == nil {
				return nil, .Data_After_IEND
			}
			seen += {.IEND}

		case .bKGD:
			c, skip_chunk = read_ancillary_chunk(ctx, ch.type, skip_corrupt) or_return
			if skip_chunk {
				break
			}
			if e := check_against_header(.bKGD, c.data, loaded_img.channels, int(header.bit_depth), .Paletted in header.color_type, int(_plte.used)); e != .None {
				return nil, e
			}
			seen += {.bKGD}
			if .return_metadata in options {
				append_chunk(&info.chunks, c) or_return
			}

			ct := transmute(u8)header.color_type
			switch ct {
			case 3:
				col := _plte.entries[c.data[0]]
				loaded_img.background = [3]u16{
					u16(col[0]) << 8 | u16(col[0]),
					u16(col[1]) << 8 | u16(col[1]),
					u16(col[2]) << 8 | u16(col[2]),
				}
			case 0, 4:
				col := endian.unchecked_get_u16be(c.data)
				if header.bit_depth < 16 {
					dsc := depth_scale_table
					v8  := u8(col & (u16(1) << header.bit_depth - 1)) * dsc[header.bit_depth]
					col  = u16(v8) << 8 | u16(v8)
				}
				loaded_img.background = [3]u16{col, col, col}
			case 2, 6:
				r := endian.unchecked_get_u16be(c.data[0:])
				g := endian.unchecked_get_u16be(c.data[2:])
				b := endian.unchecked_get_u16be(c.data[4:])
				if header.bit_depth == 8 {
					r = (r & 0xff) << 8 | (r & 0xff)
					g = (g & 0xff) << 8 | (g & 0xff)
					b = (b & 0xff) << 8 | (b & 0xff)
				}
				loaded_img.background = [3]u16{r, g, b}
			}

		case .tRNS:
			c, skip_chunk = read_ancillary_chunk(ctx, ch.type, skip_corrupt) or_return
			if skip_chunk {
				break
			}
			if e := check_against_header(.tRNS, c.data, loaded_img.channels, int(header.bit_depth), .Paletted in header.color_type, int(_plte.used)); e != .None {
				return nil, e
			}
			seen += {.tRNS}

			if .return_metadata in options {
				append_chunk(&info.chunks, c) or_return
			}

			final_image_channels += 1

			if header.bit_depth < 8 && .Paletted not_in header.color_type {
				dsc   := depth_scale_table
				scale := dsc[header.bit_depth]
				if scale != 1 {
					key := endian.unchecked_get_u16be(c.data) & (u16(1) << header.bit_depth - 1)
					trns_gray_key = {0, u8(key) * scale}
					c.data        = trns_gray_key[:]
				}
			}

			trns = c

		case .CgBI:
			// iPhone PNG bastardization that doesn't adhere to spec with broken IDAT chunk.
			// We're not going to add support for it. If you have the misfortune of coming
			// across one of these files, use a utility to defry it.
			return nil, .Image_Does_Not_Adhere_to_Spec

		case:
			// Unhandled type
			if (transmute([4]u8)ch.type)[0] & 0x20 == 0 {
				return nil, .Unknown_Critical_Chunk
			}
			if !is_valid_chunk_type(ch.type) {
				return nil, .Invalid_Chunk_Data
			}
			c, skip_chunk = read_ancillary_chunk(ctx, ch.type, skip_corrupt) or_return
			if skip_chunk {
				break
			}
			if !is_valid_chunk_data(c) {
				return nil, .Invalid_Chunk_Data
			}
			if tracked {
				if e := check_against_header(slot, c.data, loaded_img.channels, int(header.bit_depth), .Paletted in header.color_type, int(_plte.used)); e != .None {
					return nil, e
				}
			}
			if e := check_animation_chunk(&anim, c, header.width, header.height, .IDAT in seen); e != .None {
				return nil, e
			}
			check_compressed_payload(c, .Color in header.color_type || .Paletted in header.color_type) or_return
			if ch.type == .hIST {
				hist = c.data
			}
			if ch.type == .sPLT {
				name, _, _ := split_keyword(c.data)
				for other in splt_names {
					if other == name {
						return nil, .Duplicate_Chunk
					}
				}
				append(&splt_names, strings.clone(name, context.temp_allocator) or_return) or_return
			}
			if tracked {
				seen += {slot}
			}
			if .return_metadata in options {
				append_chunk(&info.chunks, c) or_return
			}
		}

		first = false
	}

	if e := check_animation_end(anim); e != .None {
		return nil, e
	}

	if .do_not_decompress_image in options {
		loaded_img.channels = final_image_channels
		return loaded_img, nil
	}

	if .IDAT not_in seen {
		return nil, .IDAT_Missing
	}

	if .Paletted in header.color_type && .PLTE not_in seen {
		return nil, .PLTE_Missing
	}

	decode_idat(loaded_img, idat, expected_size, &header, options) or_return
	post_process(loaded_img, &header, &_plte, trns.data, hist, seen, options) or_return

	return loaded_img, nil
}

/*
Reads and validates a 13-byte `IHDR` chunk from `ctx`

Inputs:
- ctx: Input stream positioned at the `IHDR` chunk header
- allocator: Scratch allocator when `ctx` is not a memory context (default: context.temp_allocator)

Returns:
- header: The validated `image.PNG_IHDR`
- err: A header validation error, any `read_chunk` error, or `nil`
*/
read_header :: proc(ctx: ^compress.Context, allocator := context.temp_allocator) -> (image.PNG_IHDR, Error) {
	c, e := read_chunk(ctx, allocator)
	if e != nil {
		return {}, e
	}
	defer if !compress.is_memory_context(ctx) {
		delete(c.data, allocator)
	}
	if len(c.data) != image.PNG_IHDR_SIZE {
		return {}, .IHDR_Corrupt
	}

	header := (^image.PNG_IHDR)(raw_data(c.data))^
	if err := validate_ihdr(header); err != nil {
		return {}, err
	}
	return header, nil
}

/*
Reads one PNG chunk from `ctx` and verifies its CRC-32

When `ctx` is backed by an in-memory slice, `chunk.data` borrows directly from `ctx.window` without
allocating; otherwise `chunk.data` is allocated with `allocator`.

*Allocates Using Provided Allocator*

Inputs:
- ctx: Input stream positioned at the chunk header
- allocator: For `chunk.data` when `ctx` is not a memory context (default: context.temp_allocator)
- loc: Caller location for allocations (default: #caller_location)

Returns:
- chunk: The parsed chunk with verified CRC
- err: A stream, chunk-size, checksum, or allocation error, or `nil`
*/
read_chunk :: proc(ctx: ^compress.Context, allocator := context.temp_allocator, loc := #caller_location) -> (chunk: image.PNG_Chunk, err: Error) {
	ch, e := compress.read_data(ctx, image.PNG_Chunk_Header)
	if e != .None {
		return {}, compress.General_Error.Stream_Too_Short
	}
	c: image.PNG_Chunk
	c.header = ch

	// Sanity check chunk size
	if u64(ch.length) > max_chunk_payload(ch.type) {
		if ch.type == .IDAT {
			return {}, image.PNG_Error.IDAT_Size_Too_Large
		}
		return {}, image.PNG_Error.Invalid_Chunk_Length
	}

	allocated := false
	if compress.is_memory_context(ctx) {
		length := int(ch.length)
		data := &ctx.window
		if len(data) < length {
			return {}, io.Error.Short_Buffer
		}
		c.data = data[:length]
		data^ = data[length:]
	} else {
		c.data = non_zero_make([]byte, int(ch.length), allocator=allocator, loc=loc) or_return
		allocated = true
	}
	defer if err != nil && allocated {
		delete(c.data, allocator)
	}

	if allocated {
		compress.read_slice(ctx, c.data) or_return
	}

	// Compute CRC over chunk type + data
	type := (^[4]byte)(&ch.type)^
	computed_crc := hash.crc32(type[:])
	computed_crc =  hash.crc32(c.data, computed_crc)
	c.crc        = compress.read_data(ctx, u32be) or_return

	if c.crc != u32be(computed_crc) {
		return {}, compress.General_Error.Checksum_Failed
	}
	return c, nil
}

/*
Reads a chunk via `read_chunk`, turning a CRC mismatch on an ancillary chunk into `skip = true`
when `skip_corrupt` is set

*Allocates Using Provided Allocator*

Inputs:
- ctx: Input stream positioned at the chunk header
- type: Peeked chunk type used to distinguish ancillary from critical chunks
- skip_corrupt: Skip an ancillary chunk with a bad CRC instead of returning `.Checksum_Failed`
  (default: true)
- allocator: For `chunk.data` when `ctx` is not a memory context (default: context.temp_allocator)
- loc: Caller location for allocations (default: #caller_location)

Returns:
- chunk: The parsed chunk, or zeroed when skipped or on error
- skip: `true` if `skip_corrupt` is set and an ancillary chunk failed its CRC check
- err: Any non-skipped error from `read_chunk`, or `nil`
*/
read_ancillary_chunk :: proc(ctx: ^compress.Context, type: image.PNG_Chunk_Type, skip_corrupt := true, allocator := context.temp_allocator, loc := #caller_location) -> (chunk: image.PNG_Chunk, skip: bool, err: Error) {
	chunk, err = read_chunk(ctx, allocator, loc)
	if skip_corrupt && err == compress.General_Error.Checksum_Failed && (transmute([4]u8)type)[0] & 0x20 != 0 {
		return {}, true, nil
	}
	return
}

/*
Returns a deep copy of `src` with its payload allocated using `allocator`

*Allocates Using Provided Allocator*

Inputs:
- src: Source chunk whose `header.length` must match `len(src.data)`
- allocator: For `dest.data` (default: context.allocator)

Returns:
- dest: The copied chunk, freed with `chunk_destroy`
- err: `.Invalid_Chunk_Length`, an allocation error, or `nil`
*/
copy_chunk :: proc(src: image.PNG_Chunk, allocator := context.allocator) -> (dest: image.PNG_Chunk, err: Error) {
	if int(src.header.length) != len(src.data) {
		return {}, .Invalid_Chunk_Length
	}

	dest.header = src.header
	dest.crc    = src.crc
	dest.data   = non_zero_make([]u8, dest.header.length, allocator) or_return

	copy(dest.data[:], src.data[:])
	return
}

/*
Deep-copies `src` with `allocator` and appends it to `list`

*Allocates Using Provided Allocator*

Inputs:
- list: Destination chunk array
- src: Source chunk whose `header.length` must match `len(src.data)`
- allocator: For the copied chunk payload (default: context.allocator)

Returns:
- err: `.Invalid_Chunk_Length`, an allocation error, or `nil`
*/
append_chunk :: proc(list: ^[dynamic]image.PNG_Chunk, src: image.PNG_Chunk, allocator := context.allocator) -> (err: Error) {
	if int(src.header.length) != len(src.data) {
		return .Invalid_Chunk_Length
	}

	c := copy_chunk(src, allocator) or_return
	if _, append_err := append(list, c); append_err != nil {
		// Resize during append failed.
		delete(c.data, allocator)
		return append_err
	}

	return
}

/*
Returns a 4-byte ASCII string view over the chunk type stored in `type^`

Inputs:
- type: Pointer to the chunk type (must outlive the returned string)

Returns:
- Four-character chunk name aliasing `type^`
*/
chunk_type_to_name :: proc(type: ^image.PNG_Chunk_Type) -> string {
	return string(([^]u8)(type)[:4])
}

/*
Evaluates the PNG Paeth predictor over three neighbor bytes

Inputs:
- left: Byte to the left (`a`)
- up: Byte above (`b`)
- up_left: Byte above and to the left (`c`)

Returns:
- Predicted byte value (`left`, `up`, or `up_left`)
*/
filter_paeth :: #force_inline proc "contextless" (left, up, up_left: u8) -> u8 {
	aa, bb, cc := i16(left), i16(up), i16(up_left)
	p  := aa + bb - cc
	pa := abs(p - aa)
	pb := abs(p - bb)
	pc := abs(p - cc)
	if pa <= pb && pa <= pc {
		return left
	}
	if pb <= pc {
		return up
	}
	return up_left
}

/*
Defilters inflated `IDAT` scanlines into `img.pixels`, deinterlacing Adam7 and byte-swapping 16-bit samples

Sub-8-bit images are unpacked to 1 byte per pixel (`img.depth = 8`), rescaling grayscale samples to
`0..=255` while keeping palette indices unscaled.

Inputs:
- img: Target image whose `pixels` array is resized and populated
- filter_bytes: Inflated scanline bytes matching `header`
- header: Validated `IHDR` header describing dimensions, depth, color type, and interlacing
- options: Load options

Returns:
- err: `.Unknown_Filter_Method`, an allocation error, or `nil`
*/
defilter :: proc(img: ^Image, filter_bytes: []u8, header: ^image.PNG_IHDR, options: Options) -> (err: Error) {
	input    := filter_bytes
	width    := int(header.width)
	height   := int(header.height)
	channels := int(img.channels)
	depth    := int(header.bit_depth)
	rescale  := .Color not_in header.color_type

	bytes_per_channel := depth == 16 ? 2 : 1

	num_bytes := compute_buffer_size(width, height, channels, depth == 16 ? 16 : 8)
	non_zero_resize(&img.pixels, num_bytes) or_return

	filter_ok: bool

	if header.interlace_method != .Adam7 {
		params := Filter_Params{
			src      = input,
			width    = width,
			height   = height,
			channels = channels,
			depth    = depth,
			rescale  = rescale,
			dest     = img.pixels[:],
		}

		if depth == 8 {
			filter_ok = defilter_8(&params)
		} else if depth < 8 {
			filter_ok = defilter_less_than_8(&params)
			img.depth = 8
		} else {
			filter_ok = defilter_16(&params)
		}
		if !filter_ok {
			// Caller will destroy buffer for us.
			return .Unknown_Filter_Method
		}
	} else {
		/*
			For deinterlacing we need to make a temporary buffer, defiilter part of the image,
			and copy that back into the actual output buffer.
		*/

		for p := 0; p < 7; p += 1 {
			i,j,x,y: int
			x = (width  - ADAM7_X_ORIG[p] + ADAM7_X_SPACING[p] - 1) / ADAM7_X_SPACING[p]
			y = (height - ADAM7_Y_ORIG[p] + ADAM7_Y_SPACING[p] - 1) / ADAM7_Y_SPACING[p]
			if x > 0 && y > 0 {
				temp: [dynamic]u8
				defer delete(temp)
				temp_len := compute_buffer_size(x, y, channels, depth == 16 ? 16 : 8)
				non_zero_resize(&temp, temp_len) or_return

				params := Filter_Params{
					src      = input,
					width    = x,
					height   = y,
					channels = channels,
					depth    = depth,
					rescale  = rescale,
					dest     = temp[:],
				}

				if depth == 8 {
					filter_ok = defilter_8(&params)
				} else if depth < 8 {
					filter_ok = defilter_less_than_8(&params)
					img.depth = 8
				} else {
					filter_ok = defilter_16(&params)
				}

				if !filter_ok {
					// Caller will destroy buffer for us.
					return .Unknown_Filter_Method
				}

				t := temp[:]
				for j = 0; j < y; j += 1 {
					for i = 0; i < x; i += 1 {
						out_y := j * ADAM7_Y_SPACING[p] + ADAM7_Y_ORIG[p]
						out_x := i * ADAM7_X_SPACING[p] + ADAM7_X_ORIG[p]

						out_off := out_y * width * channels * bytes_per_channel
						out_off += out_x * channels * bytes_per_channel

						for z := 0; z < channels * bytes_per_channel; z += 1 {
							img.pixels[out_off + z] = t[z]
						}
						t = t[channels * bytes_per_channel:]
					}
				}
				input_stride := compute_buffer_size(x, y, channels, depth, 1)
				input = input[input_stride:]
			}
		}
	}
	when ODIN_ENDIAN == .Little {
		if img.depth == 16 {
			// The pixel components are in Big Endian. Let's byteswap.
			input  := mem.slice_data_cast([]u16be, img.pixels[:])
			output := mem.slice_data_cast([]u16  , img.pixels[:])
			#no_bounds_check for v, i in input {
				output[i] = u16(v)
			}
		}
	}

	return nil
}

/*
Defilters 8-bit PNG scanlines from `params.src` into `params.dest`

Inputs:
- params: Dimensions, channel count, filtered `src`, and destination `dest`

Returns:
- ok: `false` if `params` is nil, dimensions or buffers are invalid, or an unknown filter byte is
  encountered
*/
defilter_8 :: proc(params: ^Filter_Params) -> (ok: bool) {
	if params == nil || params.width <= 0 || params.height <= 0 || params.channels <= 0 {
		return false
	}

	row_stride_128 := i128(params.channels) * i128(params.width)
	if i128(len(params.src)) < (row_stride_128 + 1) * i128(params.height) || i128(len(params.dest)) < row_stride_128 * i128(params.height) {
		return false
	}
	row_stride := int(row_stride_128)
	return defilter_rows(params.dest, params.src, row_stride, params.height, params.channels, 0, row_stride)
}

/*
Defilters 1-, 2-, or 4-bit single-channel PNG scanlines into 1-byte-per-pixel output in `params.dest`

Rescales unpacked samples to `0..=255` when `params.rescale` is true; leaves indices unscaled when
false.

Inputs:
- params: Dimensions, depth (1, 2, or 4), channel count (1), rescale flag, `src`, and `dest`

Returns:
- `false` if `params` is nil, dimensions/depth/buffers are invalid, or an unknown filter byte is
  encountered
*/
defilter_less_than_8 :: proc(params: ^Filter_Params) -> bool {
	if params == nil || params.width <= 0 || params.height <= 0 || params.channels != 1 {
		return false
	}

	depth := params.depth
	if depth != 1 && depth != 2 && depth != 4 {
		return false
	}

	row_stride_in_128  := (i128(params.width) * i128(depth) + 7) >> 3
	row_stride_out_128 := i128(params.width)
	if i128(len(params.src)) < (row_stride_in_128 + 1) * i128(params.height) || i128(len(params.dest)) < row_stride_out_128 * i128(params.height) {
		return false
	}

	row_stride_in  := int(row_stride_in_128)
	row_stride_out := int(row_stride_out_128)
	row_offset     := row_stride_out - row_stride_in

	if !defilter_rows(params.dest, params.src, row_stride_in, params.height, 1, row_offset, row_stride_out) {
		return false
	}

	dest  := params.dest
	dsc   := depth_scale_table
	scale := dsc[depth] if params.rescale else 1

	for _ in 0..<params.height {
		src := dest[row_offset:]

		switch depth {
		case 4:
			k := row_stride_out
			for ; k >= 2; k -= 2 {
				c := src[0]
				dest[0] = scale * (c >> 4)
				dest[1] = scale * (c & 15)
				dest = dest[2:]
				src  = src[1:]
			}
			if k > 0 {
				c := src[0]
				dest[0] = scale * (c >> 4)
				dest = dest[1:]
			}
		case 2:
			k := row_stride_out
			for ; k >= 4; k -= 4 {
				c := src[0]
				dest[0] = scale * ((c >> 6)    )
				dest[1] = scale * ((c >> 4) & 3)
				dest[2] = scale * ((c >> 2) & 3)
				dest[3] = scale * ((c     ) & 3)
				dest = dest[4:]
				src  = src[1:]
			}
			if k > 0 {
				c := src[0]
				dest[0] = scale * ((c >> 6)    )
				if k > 1 {
					dest[1] = scale * ((c >> 4) & 3)
				}
				if k > 2 {
					dest[2] = scale * ((c >> 2) & 3)
				}
				dest = dest[k:]
			}
		case 1:
			k := row_stride_out
			for ; k >= 8; k -= 8 {
				c := src[0]
				dest[0] = scale * ((c >> 7)    )
				dest[1] = scale * ((c >> 6) & 1)
				dest[2] = scale * ((c >> 5) & 1)
				dest[3] = scale * ((c >> 4) & 1)
				dest[4] = scale * ((c >> 3) & 1)
				dest[5] = scale * ((c >> 2) & 1)
				dest[6] = scale * ((c >> 1) & 1)
				dest[7] = scale * ((c     ) & 1)
				dest = dest[8:]
				src  = src[1:]
			}
			if k > 0 {
				c := src[0]
				dest[0] = scale * ((c >> 7)    )
				if k > 1 {
					dest[1] = scale * ((c >> 6) & 1)
				}
				if k > 2 {
					dest[2] = scale * ((c >> 5) & 1)
				}
				if k > 3 {
					dest[3] = scale * ((c >> 4) & 1)
				}
				if k > 4 {
					dest[4] = scale * ((c >> 3) & 1)
				}
				if k > 5 {
					dest[5] = scale * ((c >> 2) & 1)
				}
				if k > 6 {
					dest[6] = scale * ((c >> 1) & 1)
				}
				dest = dest[k:]
			}
		}
	}

	return true
}

/*
Defilters 16-bit PNG scanlines from `params.src` into `params.dest` without endian swapping

Inputs:
- params: Dimensions, channel count, filtered `src`, and destination `dest`

Returns:
- `false` if `params` is nil, dimensions or buffers are invalid, or an unknown filter byte is
  encountered
*/
defilter_16 :: proc(params: ^Filter_Params) -> bool {
	if params == nil || params.width <= 0 || params.height <= 0 || params.channels <= 0 {
		return false
	}

	stride_128     := i128(params.channels) * 2
	row_stride_128 := i128(params.width) * stride_128
	if i128(len(params.src)) < (row_stride_128 + 1) * i128(params.height) || i128(len(params.dest)) < row_stride_128 * i128(params.height) {
		return false
	}
	stride     := int(stride_128)
	row_stride := int(row_stride_128)
	return defilter_rows(params.dest, params.src, row_stride, params.height, stride, 0, row_stride)
}

@(private)
decode_idat :: proc(img: ^Image, idat: []u8, expected_size: int, header: ^image.PNG_IHDR, options: Options) -> (err: Error) {
	buf: [dynamic]u8
	defer delete(buf)
	reservation := min(u64(expected_size), u64(len(idat)) * compress.DEFLATE_EXPANSION_MAX, u64(MAX_IDAT_SIZE))
	non_zero_reserve(&buf, int(reservation)) or_return
	zlib_error := deflate.decompress_zlib(&buf, idat, expected_size)

	if zlib_error == compress.General_Error.Size_Mismatch {
		return .IDAT_Corrupt
	}
	if zlib_error != nil {
		return zlib_error
	}

	if expected_size != len(buf) {
		return .IDAT_Corrupt
	}

	return defilter(img, buf[:], header, options)
}

@(private)
post_process :: proc(img: ^Image, header: ^image.PNG_IHDR, pal: ^PLTE, trns_data, hist_data: []u8, seen: Seen_Chunks, options: Options) -> (err: Error) {
	options   := options
	seen_bkgd := .bKGD in seen && .blend_background in options
	seen_trns := .tRNS in seen
	if !seen_bkgd {
		options -= {.blend_background}
	}

	if .Paletted in header.color_type {
		for index in img.pixels {
			if u16(index) >= pal.used {
				return .Invalid_Palette_Index
			}
			if len(hist_data) != 0 && hist_data[2 * int(index)] | hist_data[2 * int(index) + 1] == 0 {
				return .Invalid_Chunk_Data
			}
		}
		if .do_not_expand_indexed in options {
			if .alpha_add_if_missing in options {
				if !image.alpha_add_if_missing(img) {
					return runtime.Allocator_Error.Out_Of_Memory
				}
			}
			return nil
		}

		out_channels := 4 if (seen_trns || .alpha_add_if_missing in options) else 3
		if .alpha_drop_if_present in options {
			out_channels = 3
		}
		if seen_bkgd && .alpha_add_if_missing not_in options {
			out_channels = 3
		}

		dest_raw_size := compute_buffer_size(int(header.width), int(header.height), out_channels, 8)
		t := [dynamic]u8{}
		non_zero_resize(&t, dest_raw_size) or_return

		temp := img.pixels
		defer delete(temp)
		img.pixels   = t
		img.channels = out_channels

		skip_trns := !seen_trns || (.alpha_drop_if_present in options && .alpha_premultiply not_in options && !seen_bkgd)
		if skip_trns && out_channels == 3 {
			output, _ := image.to_rgb(img)
			for pal_idx, idx in temp {
				output[idx] = pal.entries[pal_idx]
			}
		} else {
			bg := PLTE_Entry{0, 0, 0}
			if seen_bkgd {
				c16 := img.background.([3]u16)
				bg = {u8(c16.r >> 8), u8(c16.g >> 8), u8(c16.b >> 8)}
			}
			premultiply := .alpha_premultiply in options
			if out_channels == 3 {
				output, _ := image.to_rgb(img)
				for orig, idx in temp {
					c := pal.entries[orig]
					a := trns_data[orig] if seen_trns && int(orig) < len(trns_data) else 255
					if seen_bkgd {
						output[idx] = image.blend(c, a, bg)
					} else if premultiply {
						output[idx] = image.blend(c, a, PLTE_Entry{})
					} else {
						output[idx] = c
					}
				}
			} else {
				output, _ := image.to_rgba(img)
				for orig, idx in temp {
					c := pal.entries[orig]
					a := trns_data[orig] if seen_trns && int(orig) < len(trns_data) else 255
					if seen_bkgd {
						c = image.blend(c, a, bg)
						a = 255
					} else if premultiply {
						c = image.blend(c, a, PLTE_Entry{})
					}
					output[idx] = {c.r, c.g, c.b, a}
				}
			}
		}
		return nil
	}

	if seen_trns {
		alpha_key := make_trns_key(img, trns_data)
		if seen_bkgd {
			if !image.blend_background(img, alpha_key) {
				return .Post_Processing_Error
			}
			if .alpha_add_if_missing in options {
				if !image.alpha_add_if_missing(img) {
					return runtime.Allocator_Error.Out_Of_Memory
				}
			}
		} else if .alpha_drop_if_present in options {
			if .alpha_premultiply in options {
				zero_trns_key(img, trns_data)
			}
		} else {
			apply_trns_alpha(img, trns_data, .alpha_premultiply in options) or_return
		}
	} else if img.channels == 2 || img.channels == 4 {
		if seen_bkgd {
			if .alpha_add_if_missing in options {
				if !image.blend_background(img) {
					return .Post_Processing_Error
				}
			} else {
				if !image.alpha_drop_if_present(img, options) {
					return .Post_Processing_Error
				}
			}
		} else if .alpha_drop_if_present in options {
			if !image.alpha_drop_if_present(img, options) {
				return .Post_Processing_Error
			}
		} else if .alpha_premultiply in options {
			if !image.premultiply_alpha(img) {
				return .Post_Processing_Error
			}
		}
	} else if .alpha_add_if_missing in options {
		if !image.alpha_add_if_missing(img) {
			return runtime.Allocator_Error.Out_Of_Memory
		}
	}

	if .Color not_in header.color_type && .do_not_expand_grayscale not_in options {
		if !image.expand_grayscale(img) {
			return runtime.Allocator_Error.Out_Of_Memory
		}
	}

	return nil
}

@(private="file")
make_trns_key :: proc(img: ^Image, trns_data: []u8) -> image.Alpha_Key {
	switch img.depth {
	case 8:
		if img.channels == 1 {
			return image.GA_Pixel{trns_data[1], 0}
		}
		return image.RGBA_Pixel{trns_data[1], trns_data[3], trns_data[5], 0}
	case 16:
		if img.channels == 1 {
			return image.GA_Pixel_16{endian.unchecked_get_u16be(trns_data), 0}
		}
		return image.RGBA_Pixel_16{
			endian.unchecked_get_u16be(trns_data[0:]),
			endian.unchecked_get_u16be(trns_data[2:]),
			endian.unchecked_get_u16be(trns_data[4:]),
			0,
		}
	}
	return nil
}

@(private="file")
zero_trns_key :: proc(img: ^Image, trns_data: []u8) {
	switch img.depth {
	case 8:
		if img.channels == 1 {
			key    := trns_data[1]
			pixels := mem.slice_data_cast([]image.G_Pixel, img.pixels[:])
			for &p in pixels {
				if p.r == key {
					p.r = 0
				}
			}
		} else {
			key    := image.RGB_Pixel{trns_data[1], trns_data[3], trns_data[5]}
			pixels := mem.slice_data_cast([]image.RGB_Pixel, img.pixels[:])
			for &p in pixels {
				if p == key {
					p = {}
				}
			}
		}
	case 16:
		if img.channels == 1 {
			key    := endian.unchecked_get_u16be(trns_data)
			pixels := mem.slice_data_cast([]image.G_Pixel_16, img.pixels[:])
			for &p in pixels {
				if p.r == key {
					p.r = 0
				}
			}
		} else {
			key := image.RGB_Pixel_16{
				endian.unchecked_get_u16be(trns_data[0:]),
				endian.unchecked_get_u16be(trns_data[2:]),
				endian.unchecked_get_u16be(trns_data[4:]),
			}
			pixels := mem.slice_data_cast([]image.RGB_Pixel_16, img.pixels[:])
			for &p in pixels {
				if p == key {
					p = {}
				}
			}
		}
	}
}

@(private="file")
apply_trns_alpha :: proc(img: ^Image, trns_data: []u8, premultiply: bool) -> (err: Error) {
	new_channels := img.channels + 1
	dest_size    := compute_buffer_size(img.width, img.height, new_channels, img.depth)
	buf          := [dynamic]u8{}
	buf.allocator = img.pixels.allocator
	non_zero_resize(&buf, dest_size) or_return

	switch img.depth {
	case 8:
		if img.channels == 1 {
			key := trns_data[1]
			inp := mem.slice_data_cast([]image.G_Pixel,  img.pixels[:])
			out := mem.slice_data_cast([]image.GA_Pixel, buf[:])
			for p, i in inp {
				if p.r == key {
					out[i] = {0, 0} if premultiply else {p.r, 0}
				} else {
					out[i] = {p.r, 255}
				}
			}
		} else {
			key := image.RGB_Pixel{trns_data[1], trns_data[3], trns_data[5]}
			inp := mem.slice_data_cast([]image.RGB_Pixel,  img.pixels[:])
			out := mem.slice_data_cast([]image.RGBA_Pixel, buf[:])
			for p, i in inp {
				if p == key {
					out[i] = {0, 0, 0, 0} if premultiply else {p.r, p.g, p.b, 0}
				} else {
					out[i] = {p.r, p.g, p.b, 255}
				}
			}
		}
	case 16:
		if img.channels == 1 {
			key := endian.unchecked_get_u16be(trns_data)
			inp := mem.slice_data_cast([]image.G_Pixel_16,  img.pixels[:])
			out := mem.slice_data_cast([]image.GA_Pixel_16, buf[:])
			for p, i in inp {
				if p.r == key {
					out[i] = {0, 0} if premultiply else {p.r, 0}
				} else {
					out[i] = {p.r, 65535}
				}
			}
		} else {
			key := image.RGB_Pixel_16{
				endian.unchecked_get_u16be(trns_data[0:]),
				endian.unchecked_get_u16be(trns_data[2:]),
				endian.unchecked_get_u16be(trns_data[4:]),
			}
			inp := mem.slice_data_cast([]image.RGB_Pixel_16,  img.pixels[:])
			out := mem.slice_data_cast([]image.RGBA_Pixel_16, buf[:])
			for p, i in inp {
				if p == key {
					out[i] = {0, 0, 0, 0} if premultiply else {p.r, p.g, p.b, 0}
				} else {
					out[i] = {p.r, p.g, p.b, 65535}
				}
			}
		}
	}

	delete(img.pixels)
	img.pixels   = buf
	img.channels = new_channels
	return nil
}

@(private)
defilter_rows :: proc(dest, src: []u8, row_stride, height, bytes_per_pixel, dest_offset, dest_pitch: int) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	up_buf, up_err := make([]u8, row_stride, context.temp_allocator)
	if up_err != nil {
		return false
	}
	defer delete(up_buf, context.temp_allocator)

	src  := src
	dest := dest
	up   := up_buf
	nk   := row_stride - bytes_per_pixel

	for _ in 0..<height {
		row    := dest[dest_offset:][:row_stride]
		filter := Row_Filter(src[0])
		src     = src[1:]

		switch filter {
		case .None:
			copy(row, src[:row_stride])
		case .Sub:
			for i in 0..<bytes_per_pixel {
				row[i] = src[i]
			}
			for k in 0..<nk {
				row[bytes_per_pixel + k] = src[bytes_per_pixel + k] + row[k]
			}
		case .Up:
			for k in 0..<row_stride {
				row[k] = src[k] + up[k]
			}
		case .Average:
			for i in 0..<bytes_per_pixel {
				row[i] = src[i] + (up[i] >> 1)
			}
			for k in 0..<nk {
				avg := u8((u16(up[bytes_per_pixel + k]) + u16(row[k])) >> 1)
				row[bytes_per_pixel + k] = src[bytes_per_pixel + k] + avg
			}
		case .Paeth:
			for i in 0..<bytes_per_pixel {
				row[i] = src[i] + up[i]
			}
			for k in 0..<nk {
				paeth := filter_paeth(row[k], up[bytes_per_pixel + k], up[k])
				row[bytes_per_pixel + k] = src[bytes_per_pixel + k] + paeth
			}
		case:
			return false
		}

		src  = src[row_stride:]
		up   = row
		dest = dest[dest_pitch:]
	}
	return true
}

@(init, private)
_register :: proc "contextless" () {
	image.register(.PNG, load_from_bytes, destroy, load_from_context)
}
