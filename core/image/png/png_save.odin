package png

import "core:compress"
import "core:compress/deflate"
import "core:encoding/endian"
import "core:hash"
import "core:image"
import "core:mem"

/*
Encodes an `Image` as PNG into a dynamic byte array

Chunks in `save_options.chunks` are validated against the image's channels and bit depth and
partitioned automatically around `PLTE` and `IDAT`. Passing a `PLTE` chunk with a 1-channel 8-bit
image selects color type 3 (paletted).

*Allocates Using Provided Allocator*

Inputs:
- output: Replaced by the encoded PNG bytes; cleared if encoding fails after resizing
- img: The image to encode (1..=4 channels, 8 or 16 bits per channel)
- options: Reserved for future save options (default: {})
- level: Deflate compression level (default: DEFAULT_LEVEL)
- filter: Per-row scanline filter strategy (default: .Adaptive)
- save_options: Strategy, interlacing, target bit depth, and extra chunks; see `Save_Options`
  (default: {})
- allocator: For temporary buffers, compressor state, and `output` if it has no allocator yet
  (default: context.allocator)

Returns:
- err: `.Invalid_*`, `.Unsupported_Option`, or `.Incompatible_Options` for invalid or
  conflicting options and malformed or conflicting chunks, `.Image_Dimensions_Too_Large`, a
  deflate error, an allocation error, or `nil`
*/
save_to_buffer :: proc(
	output:       ^[dynamic]byte,
	img:          ^Image,
	options      := Options{},
	level        := DEFAULT_LEVEL,
	filter       := Filter_Strategy.Adaptive,
	save_options := Save_Options{},
	allocator    := context.allocator,
) -> (err: Error) {
	context.allocator = allocator

	validate_save_image(img) or_return
	if output == nil {
		return .Invalid_Output
	}
	if filter > .Adaptive || save_options.interlace > .Adam7 {
		return .Unsupported_Option
	}
	if save_options.strategy > .Fixed {
		return compress.General_Error.Incompatible_Options
	}

	plan := validate_save_plan(img, save_options) or_return

	filtered_len, ok := filtered_size(img.width, img.height, img.channels, int(plan.bit_depth), save_options.interlace)
	if !ok {
		return .Image_Dimensions_Too_Large
	}
	bound := deflate.compress_zlib_bound(filtered_len)
	if bound < 0 || bound > compress.COMPRESS_OUTPUT_ALLOCATE_MAX {
		return .Image_Dimensions_Too_Large
	}

	filtered := non_zero_make([]u8, filtered_len) or_return
	defer delete(filtered)

	filter_image(filtered, img, filter, plan.bit_depth, plan.paletted, save_options.interlace, allocator) or_return

	s := new(deflate.Deflate) or_return
	defer free(s)

	header       := make_ihdr(img.width, img.height, img.channels, int(plan.bit_depth), plan.paletted, save_options.interlace)
	idat_offset  := u64(size_of(Signature)) + u64(chunk_encoded_size(image.PNG_IHDR_SIZE)) + plan.pre_idat_size
	data_offset  := idat_offset + u64(size_of(image.PNG_Chunk_Header))
	trailer_size := u64(size_of(u32be)) + plan.post_idat_size + u64(chunk_encoded_size(0))
	total_bound  := data_offset + u64(bound) + trailer_size
	if total_bound > u64(max(int)) || total_bound > u64(compress.COMPRESS_OUTPUT_ALLOCATE_MAX) {
		return .Image_Dimensions_Too_Large
	}

	non_zero_resize(output, int(total_bound)) or_return
	defer if err != nil {
		clear(output)
	}
	buf := output[:]

	signature := transmute([size_of(Signature)]u8)Signature.PNG
	copy(buf, signature[:])
	offset := size_of(Signature)

	header_bytes := transmute([image.PNG_IHDR_SIZE]u8)header
	offset = write_chunk(buf, offset, .IHDR, header_bytes[:])
	offset = write_save_chunk_bucket(buf, offset, save_options.chunks, .Pre_PLTE)
	offset = write_save_chunk_bucket(buf, offset, save_options.chunks, .PLTE)
	offset = write_save_chunk_bucket(buf, offset, save_options.chunks, .Pre_IDAT)

	written, comp_err := deflate.compress_zlib_to_slice(s, buf[int(data_offset):][:bound], filtered, level, {}, save_options.strategy)
	if comp_err != nil {
		return unwrap_compress_error(comp_err)
	}
	if u64(written) > max_chunk_payload(.IDAT) {
		return .Image_Dimensions_Too_Large
	}
	finish_chunk(buf, int(idat_offset), written, .IDAT)

	offset = int(data_offset) + written + size_of(u32be)
	offset = write_save_chunk_bucket(buf, offset, save_options.chunks, .Post_IDAT)
	final_size := write_chunk(buf, offset, .IEND, nil)

	non_zero_resize(output, final_size)
	return nil
}

/*
Builds a `PNG_IHDR` header for the given dimensions, format, and interlace mode

Inputs:
- width: Image width in pixels
- height: Image height in pixels
- channels: Channel count (1=Gray, 2=GA, 3=RGB, 4=RGBA); ignored when `paletted` is true
- depth: Bit depth per channel (1, 2, 4, 8, or 16)
- paletted: Emit color type 3 (paletted) instead of deriving from `channels` (default: false)
- interlace: `.None` or `.Adam7` (default: .None)

Returns:
- The populated `image.PNG_IHDR` with standard Deflate compression and filter method 0
*/
make_ihdr :: proc(
	width, height, channels, depth: int,
	paletted  := false,
	interlace := image.PNG_Interlace_Method.None,
) -> image.PNG_IHDR {
	color_type := image.PNG_Color_Type{.Paletted, .Color} if paletted else (SAVE_COLOR_TYPE[channels] if channels >= 1 && channels <= 4 else {})
	return {
		width            = u32be(width),
		height           = u32be(height),
		bit_depth        = u8(depth),
		color_type       = color_type,
		interlace_method = interlace,
	}
}

/*
Returns the exact byte size of filtered scanlines (including filter bytes) before Deflate

Inputs:
- width: Image width in pixels
- height: Image height in pixels
- channels: Channel count (1..=4; sub-8-bit depths require 1)
- depth: Bit depth per sample (1, 2, 4, 8, or 16)
- interlace: `.None` or `.Adam7` (default: .None)

Returns:
- size: Total filtered byte count across all rows (or all non-empty Adam7 passes), or 0 on failure
- ok: `false` if any argument is invalid or the dimensions/size exceed limits
*/
filtered_size :: proc(
	width, height, channels, depth: int,
	interlace := image.PNG_Interlace_Method.None,
) -> (size: int, ok: bool) {
	if width <= 0 || height <= 0 || width > int(max(u32be) >> 1) || height > int(max(u32be) >> 1) || image.dimensions_too_large(width, height) {
		return 0, false
	}
	if channels < 1 || channels > 4 {
		return 0, false
	}
	switch depth {
	case 1, 2, 4:
		if channels != 1 {
			return 0, false
		}
	case 8, 16:
	case:
		return 0, false
	}
	if interlace != .None && interlace != .Adam7 {
		return 0, false
	}
	if interlace == .None {
		row_stride := (u64(width) * u64(channels) * u64(depth) + 7) >> 3
		total      := (row_stride + 1) * u64(height)
		if total > u64(max(int)) {
			return 0, false
		}
		return int(total), true
	}

	total: u64
	for p in 0..<7 {
		pass_w := (width  - ADAM7_X_ORIG[p] + ADAM7_X_SPACING[p] - 1) / ADAM7_X_SPACING[p]
		pass_h := (height - ADAM7_Y_ORIG[p] + ADAM7_Y_SPACING[p] - 1) / ADAM7_Y_SPACING[p]
		if pass_w > 0 && pass_h > 0 {
			row_stride := (u64(pass_w) * u64(channels) * u64(depth) + 7) >> 3
			pass_total := (row_stride + 1) * u64(pass_h)
			if pass_total > u64(max(int)) - total {
				return 0, false
			}
			total += pass_total
		}
	}
	return int(total), true
}

/*
Byte-swaps native-endian `u16` samples from `src` into big-endian `u16be` samples in `dest`

No-op if `len(dest) < len(src)` or `len(src)` is odd.

Inputs:
- dest: Output slice receiving big-endian 16-bit samples
- src: Source slice of native-endian 16-bit samples
*/
swap_16bit_to_be :: proc(dest, src: []u8) {
	if len(dest) < len(src) || len(src) & 1 != 0 {
		return
	}
	wide := mem.slice_data_cast([]u16,   src)
	big  := mem.slice_data_cast([]u16be, dest[:len(src)])
	for value, index in wide {
		big[index] = u16be(value)
	}
}

/*
Packs, byte-swaps (for 16-bit), optionally Adam7-interlaces, and filters `img` into `filtered`

*Allocates Using Provided Allocator*

Inputs:
- filtered: Caller-owned buffer of exact length `filtered_size(...)`
- img: The source image (1..=4 channels, 8 or 16 bits per channel)
- filter: Per-row scanline filter strategy
- bit_depth: Target PNG bit depth; 0 uses `img.depth` (default: 0)
- paletted: Treat 1-channel pixels as unscaled palette indices instead of greyscale (default: false)
- interlace: `.None` or `.Adam7` (default: .None)
- allocator: For temporary row scratch buffers (default: context.allocator)

Returns:
- err: `.Invalid_*`, `.Unsupported_Option`, `.Incompatible_Options`, an allocation error, or `nil`
*/
filter_image :: proc(
	filtered:  []u8,
	img:       ^Image,
	filter:    Filter_Strategy,
	bit_depth := u8(0),
	paletted  := false,
	interlace := image.PNG_Interlace_Method.None,
	allocator := context.allocator,
) -> (err: Error) {
	context.allocator = allocator

	validate_save_image(img) or_return
	if filter > .Adaptive || interlace > .Adam7 {
		return .Unsupported_Option
	}

	out_depth := int(bit_depth) if bit_depth != 0 else img.depth
	if !is_valid_save_depth(img.channels, img.depth, out_depth, paletted) {
		return compress.General_Error.Incompatible_Options
	}
	if paletted && out_depth < 8 {
		limit := u8(1 << uint(out_depth))
		for px in img.pixels {
			if px >= limit {
				return compress.General_Error.Incompatible_Options
			}
		}
	}

	expected_len, ok := filtered_size(img.width, img.height, img.channels, out_depth, interlace)
	if !ok || len(filtered) != expected_len {
		return .Invalid_Output
	}

	if interlace == .Adam7 {
		return filter_image_adam7(filtered, img, filter, out_depth, paletted, allocator)
	}

	if out_depth == 8 {
		return filter_scanlines(filtered, img.pixels[:], img.width, img.height, img.channels, filter, allocator)
	}

	if out_depth == 16 {
		bytes_per_pixel := img.channels * 2
		row_stride      := img.width * bytes_per_pixel
		scratch         := make([]u8, 3 * row_stride) or_return
		defer delete(scratch)

		prev  := scratch[:row_stride]
		swap  := scratch[row_stride:][:row_stride]
		other := scratch[2 * row_stride:]
		dest  := filtered

		for y in 0..<img.height {
			swap_16bit_to_be(swap, img.pixels[y * row_stride:][:row_stride])
			row_filter := filter_choose_unchecked(swap, prev, bytes_per_pixel) if filter == .Adaptive else Row_Filter(filter)
			filter_row_unchecked(dest[:row_stride + 1], swap, prev, bytes_per_pixel, row_filter)
			dest        = dest[row_stride + 1:]
			prev        = swap
			swap, other = other, swap
		}
		return nil
	}

	row_stride := (img.width * out_depth + 7) >> 3
	scratch    := make([]u8, 3 * row_stride) or_return
	defer delete(scratch)

	prev  := scratch[:row_stride]
	cur   := scratch[row_stride:][:row_stride]
	other := scratch[2 * row_stride:]
	shift := uint(0) if paletted else uint(8 - out_depth)
	dest  := filtered

	for y in 0..<img.height {
		pack_sub8_row(cur, img.pixels[y * img.width:][:img.width], out_depth, shift)
		row_filter := filter_choose_unchecked(cur, prev, 1) if filter == .Adaptive else Row_Filter(filter)
		filter_row_unchecked(dest[:row_stride + 1], cur, prev, 1, row_filter)
		dest       = dest[row_stride + 1:]
		prev       = cur
		cur, other = other, cur
	}
	return nil
}

/*
Filters packed byte-aligned scanlines into `filtered`, prefixing each row with its filter byte

*Allocates Using Provided Allocator*

Inputs:
- filtered: Caller-owned buffer of exact length `(width * bytes_per_pixel + 1) * height`
- scanlines: Raw row bytes of exact length `width * bytes_per_pixel * height`
- width: Image width in pixels
- height: Image height in pixels
- bytes_per_pixel: Filter byte stride per pixel (`>= 1`)
- filter: Per-row scanline filter strategy
- allocator: For one zeroed previous-row scratch buffer (default: context.allocator)

Returns:
- err: `.Invalid_*`, `.Unsupported_Option`, an allocation error, or `nil`
*/
filter_scanlines :: proc(filtered, scanlines: []u8, width, height, bytes_per_pixel: int, filter: Filter_Strategy, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator

	if width <= 0 || height <= 0 || bytes_per_pixel <= 0 {
		return .Invalid_Input_Image
	}
	if filter > .Adaptive {
		return .Unsupported_Option
	}
	row_stride_u64 := u64(width) * u64(bytes_per_pixel)
	if row_stride_u64 > u64(max(int)) || row_stride_u64 * u64(height) != u64(len(scanlines)) {
		return .Invalid_Input_Image
	}
	row_stride := int(row_stride_u64)
	if (row_stride_u64 + 1) * u64(height) != u64(len(filtered)) {
		return .Invalid_Output
	}

	zero_row := make([]u8, row_stride) or_return
	defer delete(zero_row)

	prev := zero_row
	dest := filtered
	for y in 0..<height {
		current    := scanlines[y * row_stride:][:row_stride]
		row_filter := filter_choose_unchecked(current, prev, bytes_per_pixel) if filter == .Adaptive else Row_Filter(filter)
		filter_row_unchecked(dest[:row_stride + 1], current, prev, bytes_per_pixel, row_filter)
		dest = dest[row_stride + 1:]
		prev = current
	}
	return nil
}

/*
Applies a single PNG `Row_Filter` to `current` against `prev`, writing the filter byte and row into `dest`

Inputs:
- dest: Output slice of at least `len(current) + 1` bytes
- current: Current unfiltered scanline
- prev: Previous unfiltered scanline (at least `len(current)` bytes; zeros for row 0)
- bytes_per_pixel: Filter byte stride (`1..=len(current)`)
- filter: Row filter to apply

Returns:
- ok: `false` if dimensions, slices, or `filter` are invalid
*/
filter_row :: proc(dest, current, prev: []u8, bytes_per_pixel: int, filter: Row_Filter) -> (ok: bool) {
	if bytes_per_pixel <= 0 || bytes_per_pixel > len(current) || len(prev) < len(current) || len(dest) < len(current) + 1 || filter > .Paeth {
		return false
	}
	filter_row_unchecked(dest, current, prev, bytes_per_pixel, filter)
	return true
}

/*
Chooses the `Row_Filter` with the smallest sum of signed byte magnitudes for `current`

Inputs:
- current: Current unfiltered scanline
- prev: Previous unfiltered scanline (at least `len(current)` bytes; zeros for row 0)
- bytes_per_pixel: Filter byte stride (`1..=len(current)`)

Returns:
- best: Winning filter, or `.None` if inputs are invalid
*/
filter_choose :: proc(current, prev: []u8, bytes_per_pixel: int) -> (best: Row_Filter) {
	if bytes_per_pixel <= 0 || bytes_per_pixel > len(current) || len(prev) < len(current) {
		return .None
	}
	return filter_choose_unchecked(current, prev, bytes_per_pixel)
}

/*
Computes the sum of signed byte magnitudes for every `Row_Filter` on `current`

Inputs:
- current: Current unfiltered scanline
- prev: Previous unfiltered scanline (at least `len(current)` bytes; zeros for row 0)
- bytes_per_pixel: Filter byte stride (`1..=len(current)`)

Returns:
- costs: Total signed-magnitude cost per `Row_Filter`
- ok: `false` if `bytes_per_pixel` or `prev` is invalid
*/
filter_row_costs :: proc(current, prev: []u8, bytes_per_pixel: int) -> (costs: [Row_Filter]u32, ok: bool) {
	if bytes_per_pixel <= 0 || bytes_per_pixel > len(current) || len(prev) < len(current) {
		return {}, false
	}
	return filter_row_costs_unchecked(current, prev, bytes_per_pixel), true
}

/*
Returns the total on-wire byte length of a PNG chunk (header + payload + CRC)

Inputs:
- payload_len: Length of the chunk's data payload in bytes

Returns:
- Total encoded byte count (`size_of(image.PNG_Chunk_Header) + payload_len + size_of(u32be)`)
*/
chunk_encoded_size :: proc(payload_len: int) -> int {
	return size_of(image.PNG_Chunk_Header) + payload_len + size_of(u32be)
}

/*
Writes a chunk's length, type, and CRC-32 around payload bytes already written in `buf`

Inputs:
- buf: Output buffer containing the payload at `buf[offset + 8 : offset + 8 + length]`
- offset: Byte offset of the chunk header in `buf`
- length: Payload length in bytes (`0..=max(i32)`)
- type: 4-byte chunk type

Returns:
- ok: `false` if `offset`, `length`, or `buf` bounds are invalid
*/
finish_chunk :: proc(buf: []u8, offset, length: int, type: image.PNG_Chunk_Type) -> (ok: bool) {
	if offset < 0 || length < 0 || length > int(max(i32)) || u64(offset) + u64(chunk_encoded_size(length)) > u64(len(buf)) {
		return false
	}
	finish_chunk_unchecked(buf, offset, length, type)
	return true
}

/*
Copies `data` into `buf` at `offset` and writes the chunk header and CRC-32

Inputs:
- buf: Destination buffer
- offset: Byte offset where the chunk starts
- type: 4-byte chunk type
- data: Chunk payload bytes

Returns:
- next_offset: Offset immediately after the chunk, or `offset` unchanged if out of bounds
*/
write_chunk :: proc(buf: []u8, offset: int, type: image.PNG_Chunk_Type, data: []u8) -> (next_offset: int) {
	length := len(data)
	if offset < 0 || length > int(max(i32)) || u64(offset) + u64(chunk_encoded_size(length)) > u64(len(buf)) {
		return offset
	}
	if length > 0 {
		copy(buf[offset + size_of(image.PNG_Chunk_Header):], data)
	}
	finish_chunk_unchecked(buf, offset, length, type)
	return offset + chunk_encoded_size(length)
}

/*
Assembles a complete PNG byte stream from a header, compressed `IDAT` payload, and chunk slices

*Allocates Using Provided Allocator*

Inputs:
- output: Replaced by the assembled PNG (`Signature`, `IHDR`, `pre_idat`, `IDAT`, `post_idat`, `IEND`)
- header: The `IHDR` header to write
- idat: Zlib-compressed `IDAT` payload
- pre_idat: Chunks to emit between `IHDR` and `IDAT`; ordered automatically (default: nil)
- post_idat: Chunks to emit between `IDAT` and `IEND`, in slice order; only chunks allowed
  after `IDAT` (default: nil)
- allocator: For `output` if it has no allocator yet, and for scratch while checking an `iCCP`
  profile (default: context.allocator)

Returns:
- err: `.Invalid_*`, `.Incompatible_Options` for malformed chunks or chunks that conflict with
  `header` or each other, the `load` error for an invalid `header`, `.Image_Dimensions_Too_Large`,
  an allocation error, or `nil`
*/
assemble :: proc(
	output:    ^[dynamic]byte,
	header:    image.PNG_IHDR,
	idat:      []u8,
	pre_idat:  []image.PNG_Chunk = nil,
	post_idat: []image.PNG_Chunk = nil,
	allocator := context.allocator,
) -> (err: Error) {
	context.allocator = allocator

	if output == nil {
		return .Invalid_Output
	}
	validate_ihdr(header) or_return
	if u64(len(idat)) > max_chunk_payload(.IDAT) {
		return .Image_Dimensions_Too_Large
	}

	set: Save_Chunk_Set
	total_size := u64(size_of(Signature)) + u64(chunk_encoded_size(image.PNG_IHDR_SIZE)) + u64(chunk_encoded_size(len(idat))) + u64(chunk_encoded_size(0))
	for chunk in pre_idat {
		add_save_chunk(&set, chunk) or_return
		total_size += u64(chunk_encoded_size(len(chunk.data)))
	}
	for chunk in post_idat {
		add_save_chunk(&set, chunk) or_return
		if save_chunk_bucket(chunk.header.type) != .Post_IDAT {
			return compress.General_Error.Incompatible_Options
		}
		total_size += u64(chunk_encoded_size(len(chunk.data)))
	}
	if has_duplicate_palette_names(pre_idat) {
		return compress.General_Error.Incompatible_Options
	}

	paletted := .Paletted in header.color_type
	channels := 3 if .Color in header.color_type && !paletted else 1
	if .Alpha in header.color_type {
		channels += 1
	}
	validate_save_chunks(set, channels, int(header.bit_depth), paletted) or_return

	if total_size > u64(max(int)) {
		return .Image_Dimensions_Too_Large
	}

	non_zero_resize(output, int(total_size)) or_return
	buf := output[:]

	signature := transmute([size_of(Signature)]u8)Signature.PNG
	copy(buf, signature[:])
	offset := size_of(Signature)

	header_bytes := transmute([image.PNG_IHDR_SIZE]u8)header
	offset = write_chunk(buf, offset, .IHDR, header_bytes[:])

	for bucket in Save_Chunk_Bucket {
		offset = write_save_chunk_bucket(buf, offset, pre_idat, bucket)
	}

	offset = write_chunk(buf, offset, .IDAT, idat)

	for chunk in post_idat {
		offset = write_chunk(buf, offset, chunk.header.type, chunk.data)
	}

	write_chunk(buf, offset, .IEND, nil)
	return nil
}

@(private)
save_chunk_bucket :: proc(type: image.PNG_Chunk_Type) -> Save_Chunk_Bucket {
	#partial switch type {
	case .PLTE:
		return .PLTE
	case .cHRM, .cICP, .gAMA, .iCCP, .mDCV, .cLLI, .sBIT, .sRGB:
		return .Pre_PLTE
	case .bKGD, .hIST, .tRNS, .pHYs, .sPLT, .acTL:
		return .Pre_IDAT
	}
	return .Post_IDAT
}

@(private)
write_save_chunk_bucket :: proc(buf: []u8, offset: int, chunks: []Chunk, bucket: Save_Chunk_Bucket) -> int {
	offset := offset
	for chunk in chunks {
		if save_chunk_bucket(chunk.header.type) == bucket {
			offset = write_chunk(buf, offset, chunk.header.type, chunk.data)
		}
	}
	return offset
}

@(private)
is_valid_save_depth :: proc(channels, img_depth, out_depth: int, paletted: bool) -> bool {
	if paletted {
		if channels != 1 || img_depth != 8 {
			return false
		}
		return out_depth == 1 || out_depth == 2 || out_depth == 4 || out_depth == 8
	}
	if channels == 1 && img_depth == 8 {
		return out_depth == 1 || out_depth == 2 || out_depth == 4 || out_depth == 8
	}
	return out_depth == img_depth
}

@(private)
validate_save_plan :: proc(img: ^Image, save_options: Save_Options) -> (plan: Save_Plan, err: Error) {
	set: Save_Chunk_Set
	for chunk in save_options.chunks {
		add_save_chunk(&set, chunk) or_return
		encoded := u64(chunk_encoded_size(len(chunk.data)))
		if save_chunk_bucket(chunk.header.type) == .Post_IDAT {
			plan.post_idat_size += encoded
		} else {
			plan.pre_idat_size += encoded
		}
	}
	if has_duplicate_palette_names(save_options.chunks) {
		return {}, compress.General_Error.Incompatible_Options
	}

	paletted  := .PLTE in set.seen && img.channels == 1
	out_depth := int(save_options.bit_depth) if save_options.bit_depth != 0 else img.depth
	if !is_valid_save_depth(img.channels, img.depth, out_depth, paletted) {
		return {}, compress.General_Error.Incompatible_Options
	}
	validate_save_chunks(set, img.channels, out_depth, paletted) or_return

	if paletted {
		plte_entries := len(set.data[.PLTE]) / 3
		for px in img.pixels {
			if int(px) >= plte_entries {
				return {}, compress.General_Error.Incompatible_Options
			}
		}
	}

	plan.bit_depth = u8(out_depth)
	plan.paletted  = paletted
	return plan, nil
}

@(private)
add_save_chunk :: proc(set: ^Save_Chunk_Set, chunk: Chunk) -> Error {
	type := chunk.header.type
	if !is_writable_chunk_type(type) {
		return compress.General_Error.Incompatible_Options
	}
	if u64(len(chunk.data)) > max_chunk_payload(type) {
		return .Invalid_Chunk_Length
	}
	if !is_valid_chunk_data(chunk) {
		return compress.General_Error.Incompatible_Options
	}
	if type == .iCCP {
		read_icc_space(chunk, &set.icc_space) or_return
	}
	slot, tracked := chunk_slot(type)
	if type == .PLTE {
		slot, tracked = .PLTE, true
	}
	if !tracked {
		return nil
	}
	if slot in set.seen && !CHUNK_RULES[slot].repeatable {
		return compress.General_Error.Incompatible_Options
	}
	set.seen      += {slot}
	set.data[slot] = chunk.data
	return nil
}

@(private)
validate_save_chunks :: proc(set: Save_Chunk_Set, channels, depth: int, paletted: bool) -> Error {
	plte_entries := len(set.data[.PLTE]) / 3
	if .PLTE in set.seen && !paletted && channels < 3 {
		return compress.General_Error.Incompatible_Options
	}
	if paletted && (.PLTE not_in set.seen || plte_entries > (1 << uint(depth))) {
		return compress.General_Error.Incompatible_Options
	}

	if .tRNS in set.seen {
		trns := set.data[.tRNS]
		if channels == 2 || channels == 4 {
			return compress.General_Error.Incompatible_Options
		}
		if paletted {
			if len(trns) == 0 || len(trns) > plte_entries {
				return compress.General_Error.Incompatible_Options
			}
		} else if !is_valid_save_sample(trns, channels, depth) {
			return compress.General_Error.Incompatible_Options
		}
	}

	if .bKGD in set.seen {
		bkgd := set.data[.bKGD]
		if paletted {
			if len(bkgd) != 1 || int(bkgd[0]) >= plte_entries {
				return compress.General_Error.Incompatible_Options
			}
		} else if !is_valid_save_sample(bkgd, channels, depth) {
			return compress.General_Error.Incompatible_Options
		}
	}

	if .sBIT in set.seen {
		sbit          := set.data[.sBIT]
		expected_sbit := 3 if paletted else channels
		max_bits      := u8(8) if paletted else u8(depth)
		if len(sbit) != expected_sbit {
			return compress.General_Error.Incompatible_Options
		}
		for b in sbit {
			if b > max_bits {
				return compress.General_Error.Incompatible_Options
			}
		}
	}

	if .hIST in set.seen && (.PLTE not_in set.seen || len(set.data[.hIST]) != plte_entries * 2) {
		return compress.General_Error.Incompatible_Options
	}

	icc_space := set.icc_space
	if .iCCP in set.seen && string(icc_space[:]) != ("RGB " if paletted || channels >= 3 else "GRAY") {
		return compress.General_Error.Incompatible_Options
	}
	return nil
}

@(private)
is_valid_save_sample :: proc(sample: []u8, channels, depth: int) -> bool {
	if channels <= 2 {
		return len(sample) == 2 && int(endian.unchecked_get_u16be(sample)) < 1 << uint(depth)
	}
	if len(sample) != 6 {
		return false
	}
	if depth == 8 {
		for i in 0..<3 {
			if endian.unchecked_get_u16be(sample[2 * i:]) > 255 {
				return false
			}
		}
	}
	return true
}

@(private)
pack_sub8_row :: proc(dest, src: []u8, bit_depth: int, shift: uint) #no_bounds_check {
	pixels_per_byte := 8 / bit_depth
	full_bytes      := len(src) / pixels_per_byte
	s               := 0

	switch bit_depth {
	case 4:
		for b in 0..<full_bytes {
			dest[b] = ((src[s] >> shift) << 4) | (src[s + 1] >> shift)
			s += 2
		}
		if s < len(src) {
			dest[full_bytes] = (src[s] >> shift) << 4
		}
	case 2:
		for b in 0..<full_bytes {
			dest[b] = ((src[s] >> shift) << 6) | ((src[s + 1] >> shift) << 4) | ((src[s + 2] >> shift) << 2) | (src[s + 3] >> shift)
			s += 4
		}
		if s < len(src) {
			acc: u8
			for k := 0; s < len(src); k += 1 {
				acc |= (src[s] >> shift) << uint(6 - 2 * k)
				s += 1
			}
			dest[full_bytes] = acc
		}
	case 1:
		for b in 0..<full_bytes {
			dest[b] = ((src[s]     >> shift) << 7) | ((src[s + 1] >> shift) << 6) |
			          ((src[s + 2] >> shift) << 5) | ((src[s + 3] >> shift) << 4) |
			          ((src[s + 4] >> shift) << 3) | ((src[s + 5] >> shift) << 2) |
			          ((src[s + 6] >> shift) << 1) |  (src[s + 7] >> shift)
			s += 8
		}
		if s < len(src) {
			acc: u8
			for k := 0; s < len(src); k += 1 {
				acc |= (src[s] >> shift) << uint(7 - k)
				s += 1
			}
			dest[full_bytes] = acc
		}
	}
}

@(private)
filter_image_adam7 :: proc(
	filtered:  []u8,
	img:       ^Image,
	filter:    Filter_Strategy,
	out_depth: int,
	paletted:  bool,
	allocator := context.allocator,
) -> (err: Error) {
	context.allocator = allocator

	src_bpp        := img.channels * (img.depth / 8)
	filter_bpp     := max(1, (img.channels * out_depth) / 8)
	max_row_stride := (img.width * img.channels * out_depth + 7) >> 3
	gather_size    := img.width if out_depth < 8 else 0
	scratch        := make([]u8, 3 * max_row_stride + gather_size) or_return
	defer delete(scratch)

	buf_a  := scratch[:max_row_stride]
	buf_b  := scratch[max_row_stride:][:max_row_stride]
	buf_c  := scratch[2 * max_row_stride:][:max_row_stride]
	gather := scratch[3 * max_row_stride:]
	shift  := uint(0) if paletted else uint(8 - out_depth)
	dest   := filtered

	for p in 0..<7 {
		pass_w := (img.width  - ADAM7_X_ORIG[p] + ADAM7_X_SPACING[p] - 1) / ADAM7_X_SPACING[p]
		pass_h := (img.height - ADAM7_Y_ORIG[p] + ADAM7_Y_SPACING[p] - 1) / ADAM7_Y_SPACING[p]
		if pass_w <= 0 || pass_h <= 0 {
			continue
		}

		pass_stride := (pass_w * img.channels * out_depth + 7) >> 3
		prev        := buf_a[:pass_stride]
		cur         := buf_b[:pass_stride]
		other       := buf_c[:pass_stride]
		mem.zero_slice(prev)

		x_orig    := ADAM7_X_ORIG[p]
		y_orig    := ADAM7_Y_ORIG[p]
		x_spacing := ADAM7_X_SPACING[p]
		y_spacing := ADAM7_Y_SPACING[p]

		for py in 0..<pass_h {
			sy      := py * y_spacing + y_orig
			src_row := img.pixels[sy * img.width * src_bpp:]

			if out_depth < 8 {
				for px in 0..<pass_w {
					gather[px] = src_row[px * x_spacing + x_orig]
				}
				pack_sub8_row(cur, gather[:pass_w], out_depth, shift)
			} else if out_depth == 8 {
				for px in 0..<pass_w {
					sx := (px * x_spacing + x_orig) * src_bpp
					copy(cur[px * src_bpp:][:src_bpp], src_row[sx:][:src_bpp])
				}
			} else {
				for px in 0..<pass_w {
					sx := (px * x_spacing + x_orig) * src_bpp
					swap_16bit_to_be(cur[px * src_bpp:][:src_bpp], src_row[sx:][:src_bpp])
				}
			}

			row_filter := filter_choose_unchecked(cur, prev, filter_bpp) if filter == .Adaptive else Row_Filter(filter)
			filter_row_unchecked(dest[:pass_stride + 1], cur, prev, filter_bpp, row_filter)
			dest       = dest[pass_stride + 1:]
			prev       = cur
			cur, other = other, cur
		}
	}
	return nil
}

@(private)
validate_save_image :: proc(img: ^Image) -> Error {
	if img == nil {
		return .Invalid_Input_Image
	}
	if img.width <= 0 || img.height <= 0 || img.width > int(max(u32be) >> 1) || img.height > int(max(u32be) >> 1) || image.dimensions_too_large(img.width, img.height) {
		return .Invalid_Image_Dimensions
	}
	if img.channels < 1 || img.channels > 4 {
		return .Invalid_Number_Of_Channels
	}
	if img.depth != 8 && img.depth != 16 {
		return .Invalid_Image_Depth
	}
	bytes_per_pixel := img.channels * (img.depth / 8)
	if u64(img.width) * u64(bytes_per_pixel) * u64(img.height) != u64(len(img.pixels)) {
		return .Invalid_Input_Image
	}
	return nil
}

@(private)
finish_chunk_unchecked :: proc(buf: []u8, offset, length: int, type: image.PNG_Chunk_Type) #no_bounds_check {
	(^image.PNG_Chunk_Header)(&buf[offset])^ = {length = u32be(length), type = type}
	crc := hash.crc32(buf[offset + size_of(u32be):][:size_of(image.PNG_Chunk_Type) + length])
	endian.unchecked_put_u32be(buf[offset + size_of(image.PNG_Chunk_Header) + length:], crc)
}

@(private)
filter_row_costs_unchecked :: proc(current, prev: []u8, bytes_per_pixel: int) -> (costs: [Row_Filter]u32) #no_bounds_check {
	for i in 0..<bytes_per_pixel {
		filter_cost_add(&costs, current[i], 0, prev[i], 0)
	}
	for i in bytes_per_pixel..<len(current) {
		filter_cost_add(&costs, current[i], current[i - bytes_per_pixel], prev[i], prev[i - bytes_per_pixel])
	}
	return
}

@(private)
filter_choose_unchecked :: proc(current, prev: []u8, bytes_per_pixel: int) -> (best: Row_Filter) #no_bounds_check {
	costs := filter_row_costs_unchecked(current, prev, bytes_per_pixel)
	best   = .None
	for filter in Row_Filter.Sub..=Row_Filter.Paeth {
		if costs[filter] < costs[best] {
			best = filter
		}
	}
	return
}

@(private)
filter_cost_add :: #force_inline proc "contextless" (costs: ^[Row_Filter]u32, x, left, up, up_left: u8) {
	costs[.None]    += filter_magnitude(x)
	costs[.Sub]     += filter_magnitude(x - left)
	costs[.Up]      += filter_magnitude(x - up)
	costs[.Average] += filter_magnitude(x - u8((u16(left) + u16(up)) >> 1))
	costs[.Paeth]   += filter_magnitude(x - filter_paeth(left, up, up_left))
}

@(private)
filter_magnitude :: #force_inline proc "contextless" (v: u8) -> u32 {
	return u32(min(v, 0 - v))
}

@(private)
filter_row_unchecked :: proc(dest, current, prev: []u8, bytes_per_pixel: int, filter: Row_Filter) #no_bounds_check {
	dest[0] = u8(filter)
	switch filter {
	case .None:    copy(dest[1:], current)
	case .Sub:     filter_apply(dest[1:], current, prev, bytes_per_pixel, .Sub)
	case .Up:      filter_apply(dest[1:], current, prev, bytes_per_pixel, .Up)
	case .Average: filter_apply(dest[1:], current, prev, bytes_per_pixel, .Average)
	case .Paeth:   filter_apply(dest[1:], current, prev, bytes_per_pixel, .Paeth)
	}
}

@(private)
filter_apply :: proc(dest, current, prev: []u8, bytes_per_pixel: int, $FILTER: Row_Filter) #no_bounds_check {
	for i in 0..<bytes_per_pixel {
		dest[i] = current[i] - filter_predict(0, prev[i], 0, FILTER)
	}
	for i in bytes_per_pixel..<len(current) {
		dest[i] = current[i] - filter_predict(current[i - bytes_per_pixel], prev[i], prev[i - bytes_per_pixel], FILTER)
	}
}

@(private)
filter_predict :: #force_inline proc(left, up, up_left: u8, $FILTER: Row_Filter) -> u8 {
	when FILTER == .None {
		return 0
	} else when FILTER == .Sub {
		return left
	} else when FILTER == .Up {
		return up
	} else when FILTER == .Average {
		return u8((u16(left) + u16(up)) >> 1)
	} else {
		return filter_paeth(left, up, up_left)
	}
}
