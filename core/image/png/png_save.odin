package png

import "core:compress"
import "core:compress/deflate"
import "core:encoding/endian"
import "core:hash"
import "core:image"
import "core:mem"

DEFAULT_LEVEL :: deflate.Deflate_Level.Level_5

Filter_Strategy :: enum u8 {
	None     = 0,
	Sub      = 1,
	Up       = 2,
	Average  = 3,
	Paeth    = 4,
	Adaptive = 5,
}

save_to_buffer :: proc(output: ^[dynamic]byte, img: ^Image, options := Options{}, level := DEFAULT_LEVEL, filter := Filter_Strategy.Adaptive, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator

	validate_save_image(img) or_return
	if output == nil {
		return .Invalid_Output
	}
	if filter > .Adaptive {
		return .Unsupported_Option
	}

	filtered_len, ok := filtered_size(img.width, img.height, img.channels, img.depth)
	if !ok {
		return .Image_Dimensions_Too_Large
	}
	bound := deflate.compress_zlib_bound(filtered_len)
	if bound < 0 || bound > compress.COMPRESS_OUTPUT_ALLOCATE_MAX {
		return .Image_Dimensions_Too_Large
	}

	filtered := non_zero_make([]u8, filtered_len) or_return
	defer delete(filtered)

	filter_image(filtered, img, filter, allocator) or_return

	header       := make_ihdr(img.width, img.height, img.channels, img.depth)
	idat_offset  := size_of(Signature) + chunk_encoded_size(image.PNG_IHDR_SIZE)
	data_offset  := idat_offset + size_of(image.PNG_Chunk_Header)
	trailer_size := size_of(u32be) + chunk_encoded_size(0)

	non_zero_resize(output, data_offset + bound + trailer_size) or_return
	buf := output[:]

	signature := transmute([size_of(Signature)]u8)Signature.PNG
	copy(buf, signature[:])

	header_bytes := transmute([image.PNG_IHDR_SIZE]u8)header
	write_chunk(buf, size_of(Signature), .IHDR, header_bytes[:])

	s := new(deflate.Deflate) or_return
	defer free(s)

	written := deflate.compress_zlib_to_slice(s, buf[data_offset:][:bound], filtered, level) or_return
	if written > int(max(i32)) {
		return .Image_Dimensions_Too_Large
	}
	finish_chunk(buf, idat_offset, written, .IDAT)

	iend_offset := data_offset + written + size_of(u32be)
	final_size  := write_chunk(buf, iend_offset, .IEND, nil)

	non_zero_resize(output, final_size)
	return nil
}

make_ihdr :: proc(width, height, channels, depth: int) -> image.PNG_IHDR {
	return {
		width      = u32be(width),
		height     = u32be(height),
		bit_depth  = u8(depth),
		color_type = SAVE_COLOR_TYPE[channels],
	}
}

filtered_size :: proc(width, height, channels, depth: int) -> (size: int, ok: bool) {
	if width <= 0 || height <= 0 || width > int(max(u32be) >> 1) || height > int(max(u32be) >> 1) {
		return 0, false
	}
	if u64(width) * u64(height) > u64(image.MAX_DIMENSIONS) {
		return 0, false
	}
	if channels < 1 || channels > 4 || (depth != 8 && depth != 16) {
		return 0, false
	}
	bytes_per_pixel := channels * (depth / 8)
	row_stride      := u64(width) * u64(bytes_per_pixel)
	total           := (row_stride + 1) * u64(height)
	if total > u64(max(int)) {
		return 0, false
	}
	return int(total), true
}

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

filter_image :: proc(filtered: []u8, img: ^Image, filter: Filter_Strategy, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator

	validate_save_image(img) or_return
	if filter > .Adaptive {
		return .Unsupported_Option
	}

	bytes_per_pixel := img.channels * (img.depth / 8)
	row_stride      := img.width * bytes_per_pixel
	if len(filtered) != (row_stride + 1) * img.height {
		return .Invalid_Output
	}

	if img.depth == 8 {
		return filter_scanlines(filtered, img.pixels[:], img.width, img.height, bytes_per_pixel, filter, allocator)
	}

	scratch := make([]u8, 3 * row_stride) or_return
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

filter_row :: proc(dest, current, prev: []u8, bytes_per_pixel: int, filter: Row_Filter) -> (ok: bool) {
	if bytes_per_pixel <= 0 || bytes_per_pixel > len(current) || len(prev) < len(current) || len(dest) < len(current) + 1 || filter > .Paeth {
		return false
	}
	filter_row_unchecked(dest, current, prev, bytes_per_pixel, filter)
	return true
}

filter_choose :: proc(current, prev: []u8, bytes_per_pixel: int) -> (best: Row_Filter) {
	if bytes_per_pixel <= 0 || bytes_per_pixel > len(current) || len(prev) < len(current) {
		return .None
	}
	return filter_choose_unchecked(current, prev, bytes_per_pixel)
}

filter_row_costs :: proc(current, prev: []u8, bytes_per_pixel: int) -> (costs: [Row_Filter]u32, ok: bool) {
	if bytes_per_pixel <= 0 || bytes_per_pixel > len(current) || len(prev) < len(current) {
		return {}, false
	}
	return filter_row_costs_unchecked(current, prev, bytes_per_pixel), true
}

chunk_encoded_size :: proc(payload_len: int) -> int {
	return size_of(image.PNG_Chunk_Header) + payload_len + size_of(u32be)
}

finish_chunk :: proc(buf: []u8, offset, length: int, type: image.PNG_Chunk_Type) -> (ok: bool) {
	if offset < 0 || length < 0 || length > int(max(i32)) || u64(offset) + u64(chunk_encoded_size(length)) > u64(len(buf)) {
		return false
	}
	finish_chunk_unchecked(buf, offset, length, type)
	return true
}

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
	if len(idat) > int(max(i32)) {
		return .Image_Dimensions_Too_Large
	}

	total_size := u64(size_of(Signature)) + u64(chunk_encoded_size(image.PNG_IHDR_SIZE)) + u64(chunk_encoded_size(len(idat))) + u64(chunk_encoded_size(0))
	for chunk in pre_idat {
		if len(chunk.data) > int(max(i32)) {
			return .Invalid_Chunk_Length
		}
		total_size += u64(chunk_encoded_size(len(chunk.data)))
	}
	for chunk in post_idat {
		if len(chunk.data) > int(max(i32)) {
			return .Invalid_Chunk_Length
		}
		total_size += u64(chunk_encoded_size(len(chunk.data)))
	}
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

	for chunk in pre_idat {
		offset = write_chunk(buf, offset, chunk.header.type, chunk.data)
	}

	offset = write_chunk(buf, offset, .IDAT, idat)

	for chunk in post_idat {
		offset = write_chunk(buf, offset, chunk.header.type, chunk.data)
	}

	write_chunk(buf, offset, .IEND, nil)
	return nil
}

@(private, rodata)
SAVE_COLOR_TYPE := [5]image.PNG_Color_Type{
	{},
	{},
	{.Alpha},
	{.Color},
	{.Color, .Alpha},
}

@(private)
validate_save_image :: proc(img: ^Image) -> Error {
	if img == nil {
		return .Invalid_Input_Image
	}
	if img.width <= 0 || img.height <= 0 || img.width > int(max(u32be) >> 1) || img.height > int(max(u32be) >> 1) || u64(img.width) * u64(img.height) > u64(image.MAX_DIMENSIONS) {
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
