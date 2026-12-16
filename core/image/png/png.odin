// Reader and writer for `PNG` images.
// The PNG specification is at [[ https://www.w3.org/TR/PNG/ ]].
package png

/*
	Copyright 2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation.
		Ginger Bill:     Cosmetic changes.
*/

import "base:intrinsics"
import "base:runtime"
import "core:compress"
import "core:compress/deflate"
import "core:encoding/endian"
import "core:hash"
import "core:image"
import "core:io"
import "core:mem"

// Limit chunk sizes.
// By default: IDAT = 8k x 8k x 16-bits + 8k filter bytes.
// The total number of pixels defaults to 64 Megapixel and can be tuned in image/common.odin.

_MAX_IDAT_DEFAULT :: ( 8192 /* Width */ *  8192 /* Height */ * 2 /* 16-bit */) +  8192 /* Filter bytes */
_MAX_IDAT         :: (65535 /* Width */ * 65535 /* Height */ * 2 /* 16-bit */) + 65535 /* Filter bytes */

MAX_IDAT_SIZE     :: min(#config(PNG_MAX_IDAT_SIZE, _MAX_IDAT_DEFAULT), _MAX_IDAT)

/*
	Chunks other than `IDAT` with a variable size like `zTXT` and `eXIf`
	limit their size to 16 MiB each by default. Max of 256 MiB each.
*/
MAX_CHUNK_SIZE    :: min(#config(PNG_MAX_CHUNK_SIZE, 16_777_216), 268_435_456)

Error     :: image.Error
Image     :: image.Image
Options   :: image.Options

Signature :: enum u64be {
	// 0x89504e470d0a1a0a
	PNG = 0x89 << 56 | 'P' << 48 | 'N' << 40 | 'G' << 32 | '\r' << 24 | '\n' << 16 | 0x1a << 8 | '\n',
}

Row_Filter :: enum u8 {
	None    = 0,
	Sub     = 1,
	Up      = 2,
	Average = 3,
	Paeth   = 4,
}

PLTE_Entry :: image.RGB_Pixel

PLTE :: struct #packed {
	entries: [256]PLTE_Entry,
	used:    u16,
}

hIST :: struct #packed {
	entries: [256]u16,
	used:    u16,
}

sPLT :: struct #packed {
	name:    string,
	depth:   u8,
	entries: union {
		[][4]u8,
		[][4]u16,
	},
	used:    u16,
}

// Other chunks
tIME :: struct #packed {
	year:   u16be,
	month:  u8,
	day:    u8,
	hour:   u8,
	minute: u8,
	second: u8,
}
#assert(size_of(tIME) == 7)

CIE_1931_Raw :: struct #packed {
	x: u32be,
	y: u32be,
}

CIE_1931 :: struct #packed {
	x: f32,
	y: f32,
}

cHRM_Raw :: struct #packed {
	w: CIE_1931_Raw,
	r: CIE_1931_Raw,
	g: CIE_1931_Raw,
	b: CIE_1931_Raw,
}
#assert(size_of(cHRM_Raw) == 32)

cHRM :: struct #packed {
	w: CIE_1931,
	r: CIE_1931,
	g: CIE_1931,
	b: CIE_1931,
}
#assert(size_of(cHRM) == 32)

gAMA :: struct {
	gamma_100k: u32be, // Gamma * 100k
}
#assert(size_of(gAMA) == 4)

pHYs :: struct #packed {
	ppu_x: u32be,
	ppu_y: u32be,
	unit:  pHYs_Unit,
}
#assert(size_of(pHYs) == 9)

pHYs_Unit :: enum u8 {
	Unknown = 0,
	Meter   = 1,
}

Text :: struct {
	keyword:           string,
	keyword_localized: string,
	language:          string,
	text:              string,
}

iCCP :: struct {
	name:    string,
	profile: []u8,
}

sRGB_Rendering_Intent :: enum u8 {
	Perceptual            = 0,
	Relative_colorimetric = 1,
	Saturation            = 2,
	Absolute_colorimetric = 3,
}

sRGB :: struct #packed {
	intent: sRGB_Rendering_Intent,
}

ADAM7_X_ORIG    := []int{ 0,4,0,2,0,1,0 }
ADAM7_Y_ORIG    := []int{ 0,0,4,0,2,0,1 }
ADAM7_X_SPACING := []int{ 8,8,4,4,2,2,1 }
ADAM7_Y_SPACING := []int{ 8,8,8,4,4,2,2 }

// Implementation starts here

read_chunk :: proc(ctx: ^compress.Context, allocator := context.temp_allocator, loc := #caller_location) -> (chunk: image.PNG_Chunk, err: Error) {
	ch, e := compress.read_data(ctx, image.PNG_Chunk_Header)
	if e != .None {
		return {}, compress.General_Error.Stream_Too_Short
	}
	c: image.PNG_Chunk
	c.header = ch

	// Sanity check chunk size
	#partial switch ch.type {
	case .IDAT:
		if ch.length > MAX_IDAT_SIZE {
			return {}, image.PNG_Error.IDAT_Size_Too_Large
		}
	case:
		if ch.length > MAX_CHUNK_SIZE {
			return {}, image.PNG_Error.Invalid_Chunk_Length
		}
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
		c.data = make([]byte, int(ch.length), allocator=allocator, loc=loc) or_return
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

read_ancillary_chunk :: proc(ctx: ^compress.Context, type: image.PNG_Chunk_Type, allocator := context.temp_allocator, loc := #caller_location) -> (chunk: image.PNG_Chunk, skip: bool, err: Error) {
	chunk, err = read_chunk(ctx, allocator, loc)
	if err == compress.General_Error.Checksum_Failed && (transmute([4]u8)type)[0] & 0x20 != 0 {
		return {}, true, nil
	}
	return
}

copy_chunk :: proc(src: image.PNG_Chunk, allocator := context.allocator) -> (dest: image.PNG_Chunk, err: Error) {
	if int(src.header.length) != len(src.data) {
		return {}, .Invalid_Chunk_Length
	}

	dest.header = src.header
	dest.crc    = src.crc
	dest.data   = make([]u8, dest.header.length, allocator) or_return

	copy(dest.data[:], src.data[:])
	return
}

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
	// Validate IHDR
	if header.width == 0 || header.height == 0 {
		return {}, .Invalid_Image_Dimensions
	}

	if u128(header.width) * u128(header.height) > image.MAX_DIMENSIONS {
		return {}, .Image_Dimensions_Too_Large
	}

	if header.compression_method != 0 {
		return {}, compress.General_Error.Unknown_Compression_Method
	}

	if header.filter_method != 0 {
		return {}, .Unknown_Filter_Method
	}

	if header.interlace_method != .None && header.interlace_method != .Adam7 {
		return {}, .Unknown_Interlace_Method

	}

	switch transmute(u8)header.color_type {
	case 0:
		/*
			Grayscale.
			Allowed bit depths: 1, 2, 4, 8 and 16.
		*/
		allowed := false
		for i in ([]u8{1, 2, 4, 8, 16}) {
			if header.bit_depth == i {
				allowed = true
				break
			}
		}
		if !allowed {
			return {}, .Invalid_Color_Bit_Depth_Combo
		}
	case 2, 4, 6:
		/*
			RGB, Grayscale+Alpha, RGBA.
			Allowed bit depths: 8 and 16
		*/
		if header.bit_depth != 8 && header.bit_depth != 16 {
			return {}, .Invalid_Color_Bit_Depth_Combo
		}
	case 3:
		/*
			Paletted. PLTE chunk must appear.
			Allowed bit depths: 1, 2, 4 and 8.
		*/
		allowed := false
		for i in ([]u8{1, 2, 4, 8}) {
			if header.bit_depth == i {
				allowed = true
				break
			}
		}
		if !allowed {
			return {}, .Invalid_Color_Bit_Depth_Combo
		}

	case:
		return {}, .Unknown_Color_Type
	}

	return header, nil
}

@(private)
Seen_Chunk :: enum u8 {
	IHDR,
	PLTE,
	IDAT,
	IEND,
	tRNS,
	bKGD,
	hIST,
	cHRM,
	cICP,
	gAMA,
	iCCP,
	mDCV,
	cLLI,
	sBIT,
	sRGB,
	eXIf,
	pHYs,
	sPLT,
	tIME,
	acTL,
}

@(private)
Seen_Chunks :: bit_set[Seen_Chunk; u32]

@(private)
Chunk_Rule :: struct {
	before:         Seen_Chunks,
	after:          Seen_Chunks,
	after_paletted: Seen_Chunks,
	repeatable:     bool,
}

@(private, rodata)
CHUNK_RULES := #partial [Seen_Chunk]Chunk_Rule{
	.tRNS = {before = {.IDAT},        after_paletted = {.PLTE}},
	.bKGD = {before = {.IDAT},        after_paletted = {.PLTE}},
	.hIST = {before = {.IDAT},        after          = {.PLTE}},
	.cHRM = {before = {.PLTE, .IDAT}},
	.cICP = {before = {.PLTE, .IDAT}},
	.gAMA = {before = {.PLTE, .IDAT}},
	.iCCP = {before = {.PLTE, .IDAT}},
	.mDCV = {before = {.PLTE, .IDAT}},
	.cLLI = {before = {.PLTE, .IDAT}},
	.sBIT = {before = {.PLTE, .IDAT}},
	.sRGB = {before = {.PLTE, .IDAT}},
	.eXIf = {before = {.IDAT}},
	.pHYs = {before = {.IDAT}},
	.acTL = {before = {.IDAT}},
	.sPLT = {before = {.IDAT}, repeatable = true},
	.tIME = {},
}

@(private)
chunk_slot :: proc(type: image.PNG_Chunk_Type) -> (slot: Seen_Chunk, tracked: bool) {
	#partial switch type {
	case .tRNS: return .tRNS, true
	case .bKGD: return .bKGD, true
	case .hIST: return .hIST, true
	case .cHRM: return .cHRM, true
	case .cICP: return .cICP, true
	case .gAMA: return .gAMA, true
	case .iCCP: return .iCCP, true
	case .mDCV: return .mDCV, true
	case .cLLI: return .cLLI, true
	case .sBIT: return .sBIT, true
	case .sRGB: return .sRGB, true
	case .eXIf: return .eXIf, true
	case .pHYs: return .pHYs, true
	case .sPLT: return .sPLT, true
	case .tIME: return .tIME, true
	case .acTL: return .acTL, true
	}
	return
}

@(private)
check_chunk_placement :: proc(slot: Seen_Chunk, seen: Seen_Chunks, paletted: bool) -> (err: image.PNG_Error) {
	rule  := CHUNK_RULES[slot]
	after := rule.after
	if paletted {
		after += rule.after_paletted
	}

	if slot in seen && !rule.repeatable {
		return .Duplicate_Chunk
	}
	if seen & rule.before != {} || after - seen != {} {
		return .Chunk_Out_Of_Order
	}
	return .None
}

chunk_type_to_name :: proc(type: ^image.PNG_Chunk_Type) -> string {
	return string(([^]u8)(type)[:4])
}

load_from_bytes :: proc(data: []byte, options := Options{}, allocator := context.allocator) -> (img: ^Image, err: Error) {
	/*
		TODO: Add a flag to tell the PNG loader that the stream is backed by a slice.
		This way the stream reader could avoid the copy into the temp memory returned by it,
		and instead return a slice into the original memory that's already owned by the caller.
	*/
	data := data
	ctx  := compress.init_context_from_slice(&data)
	return load_from_context(&ctx, options, allocator)
}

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
	expected_size: int // Expected size of pixel buffer
	idat_length := u64(0)

	c:	image.PNG_Chunk
	ch:     image.PNG_Chunk_Header
	skip_chunk: bool
	e:      io.Error

	header:	image.PNG_IHDR

	// State to ensure correct chunk ordering.
	seen: Seen_Chunks
	first := true

	_plte := PLTE{}
	trns := image.PNG_Chunk{}
	trns_gray_key: [2]u8

	final_image_channels := 0

	read_error: io.Error
	// 12 bytes is the size of a chunk with a zero-length payload.
	for read_error == .None && (.IEND not_in seen) {
		// Peek at next chunk's length and type.
		// TODO: Some streams may not provide seek/read_at

		ch, e = compress.peek_data(ctx, image.PNG_Chunk_Header)
		if e != .None {
			return nil, compress.General_Error.Stream_Too_Short
		}
		// name := chunk_type_to_name(&ch.type); // Only used for debug prints during development.

		slot, tracked := chunk_slot(ch.type)
		if tracked {
			if placement := check_chunk_placement(slot, seen, .Paletted in header.color_type); placement != .None {
				if .ignore_duplicate_chunks not_in options {
					return nil, placement
				}
				_, _ = read_ancillary_chunk(ctx, ch.type) or_return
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

			/*
				Calculate the expected output size, to help `inflate` make better decisions about the output buffer.
				We'll also use it to check the returned buffer size is what we expected it to be.

				Let's calcalate the expected size of the IDAT based on its dimensions, and whether or not it's interlaced.
			*/
			if header.interlace_method != .Adam7 {
				expected_size = compute_buffer_size(int(header.width), int(header.height), int(loaded_img.channels), int(header.bit_depth), 1)
			} else {
				/*
					Because Adam7 divides the image up into sub-images, and each scanline must start
					with a filter byte, Adam7 interlaced images can have a larger raw size.
				*/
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

			if c.header.length % 3 != 0 || c.header.length > 768 {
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
				idat_length += u64(c.header.length)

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
			seen += {.IDAT}

		case .IEND:
			c = read_chunk(ctx) or_return
			seen += {.IEND}

		case .bKGD:
			c, skip_chunk = read_ancillary_chunk(ctx, ch.type) or_return
			if skip_chunk {
				break
			}
			seen += {.bKGD}
			if .return_metadata in options {
				append_chunk(&info.chunks, c) or_return
			}

			ct := transmute(u8)header.color_type
			switch ct {
			case 3:
				if c.header.length != 1 {
					return nil, .BKGD_Invalid_Length
				}
				col := _plte.entries[c.data[0]]
				loaded_img.background = [3]u16{
					u16(col[0]) << 8 | u16(col[0]),
					u16(col[1]) << 8 | u16(col[1]),
					u16(col[2]) << 8 | u16(col[2]),
				}
			case 0, 4:
				if c.header.length != 2 {
					return nil, .BKGD_Invalid_Length
				}
				col := endian.unchecked_get_u16be(c.data)
				if header.bit_depth < 16 {
					dsc := depth_scale_table
					v8  := u8((col * u16(dsc[header.bit_depth])) & 0xff)
					col  = u16(v8) << 8 | u16(v8)
				}
				loaded_img.background = [3]u16{col, col, col}
			case 2, 6:
				if c.header.length != 6 {
					return nil, .BKGD_Invalid_Length
				}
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
			c, skip_chunk = read_ancillary_chunk(ctx, ch.type) or_return
			if skip_chunk {
				break
			}
			seen += {.tRNS}

			if .Alpha in header.color_type {
				return nil, .TRNS_Encountered_Unexpectedly
			}

			if .return_metadata in options {
				append_chunk(&info.chunks, c) or_return
			}

			final_image_channels += 1

			if .Paletted in header.color_type {
				if len(c.data) > 256 {
					return nil, .TNRS_Invalid_Length
				}
			} else if .Color in header.color_type {
				if len(c.data) != 6 {
					return nil, .TNRS_Invalid_Length
				}
			} else if len(c.data) != 2 {
				return nil, .TNRS_Invalid_Length
			}

			if header.bit_depth < 8 && .Paletted not_in header.color_type {
				dsc   := depth_scale_table
				scale := dsc[header.bit_depth]
				if scale != 1 {
					key := endian.unchecked_get_u16be(c.data) * u16(scale)
					trns_gray_key = {0, u8(key & 255)}
					c.data        = trns_gray_key[:]
				}
			}

			trns = c

		case .iDOT, .CgBI:
			/*
				iPhone PNG bastardization that doesn't adhere to spec with broken IDAT chunk.
				We're not going to add support for it. If you have the misfortune of coming
				across one of these files, use a utility to defry it.
			*/
			return nil, .Image_Does_Not_Adhere_to_Spec

		case:
			// Unhandled type
			if (transmute([4]u8)ch.type)[0] & 0x20 == 0 {
				return nil, .Unknown_Critical_Chunk
			}
			c, skip_chunk = read_ancillary_chunk(ctx, ch.type) or_return
			if skip_chunk {
				break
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

	buf: [dynamic]u8
	defer delete(buf)
	reservation := min(u64(expected_size), idat_length * compress.DEFLATE_EXPANSION_MAX, u64(MAX_IDAT_SIZE))
	non_zero_reserve(&buf, int(reservation)) or_return
	zlib_error := deflate.decompress_zlib(&buf, idat, expected_size)

	if zlib_error == compress.General_Error.Size_Mismatch {
		return nil, .IDAT_Corrupt
	}
	if zlib_error != nil {
		return nil, zlib_error
	}

	buf_len := len(buf)
	if expected_size != buf_len {
		return nil, .IDAT_Corrupt
	}

	/*
		Defilter just cares about the raw number of image channels present.
		So, we'll save the old value of img.channels we return to the user
		as metadata, and set it instead to the raw number of channels.
	*/
	defilter(loaded_img, buf[:], &header, options) or_return

	seen_bkgd := .bKGD in seen && .blend_background in options
	seen_trns := .tRNS in seen
	if !seen_bkgd {
		options -= {.blend_background}
	}

	if .Paletted in header.color_type {
		if .do_not_expand_indexed in options {
			if .alpha_add_if_missing in options {
				if !image.alpha_add_if_missing(loaded_img) {
					return nil, runtime.Allocator_Error.Out_Of_Memory
				}
			}
			return loaded_img, nil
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

		temp := loaded_img.pixels
		defer delete(temp)
		loaded_img.pixels   = t
		loaded_img.channels = out_channels

		skip_trns := !seen_trns || (.alpha_drop_if_present in options && .alpha_premultiply not_in options && !seen_bkgd)
		if skip_trns && out_channels == 3 {
			output, _ := image.to_rgb(loaded_img)
			for pal_idx, idx in temp {
				output[idx] = _plte.entries[pal_idx]
			}
		} else {
			bg := PLTE_Entry{0, 0, 0}
			if seen_bkgd {
				c16 := loaded_img.background.([3]u16)
				bg = {u8(c16.r >> 8), u8(c16.g >> 8), u8(c16.b >> 8)}
			}
			premultiply := .alpha_premultiply in options
			if out_channels == 3 {
				output, _ := image.to_rgb(loaded_img)
				for orig, idx in temp {
					c := _plte.entries[orig]
					a := trns.data[orig] if seen_trns && int(orig) < len(trns.data) else 255
					if seen_bkgd {
						output[idx] = image.blend(c, a, bg)
					} else if premultiply {
						output[idx] = image.blend(c, a, PLTE_Entry{})
					} else {
						output[idx] = c
					}
				}
			} else {
				output, _ := image.to_rgba(loaded_img)
				for orig, idx in temp {
					c := _plte.entries[orig]
					a := trns.data[orig] if seen_trns && int(orig) < len(trns.data) else 255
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
		return loaded_img, nil
	}

	if seen_trns {
		alpha_key := make_trns_key(loaded_img, trns.data)
		if seen_bkgd {
			if !image.blend_background(loaded_img, alpha_key) {
				return nil, .Post_Processing_Error
			}
			if .alpha_add_if_missing in options {
				if !image.alpha_add_if_missing(loaded_img) {
					return nil, runtime.Allocator_Error.Out_Of_Memory
				}
			}
		} else if .alpha_drop_if_present in options {
			if .alpha_premultiply in options {
				zero_trns_key(loaded_img, trns.data)
			}
		} else {
			apply_trns_alpha(loaded_img, trns.data, .alpha_premultiply in options) or_return
		}
	} else if loaded_img.channels == 2 || loaded_img.channels == 4 {
		if seen_bkgd {
			if .alpha_add_if_missing in options {
				if !image.blend_background(loaded_img) {
					return nil, .Post_Processing_Error
				}
			} else {
				if !image.alpha_drop_if_present(loaded_img, options) {
					return nil, .Post_Processing_Error
				}
			}
		} else if .alpha_drop_if_present in options {
			if !image.alpha_drop_if_present(loaded_img, options) {
				return nil, .Post_Processing_Error
			}
		} else if .alpha_premultiply in options {
			if !image.premultiply_alpha(loaded_img) {
				return nil, .Post_Processing_Error
			}
		}
	} else if .alpha_add_if_missing in options {
		if !image.alpha_add_if_missing(loaded_img) {
			return nil, runtime.Allocator_Error.Out_Of_Memory
		}
	}

	if .Color not_in header.color_type && .do_not_expand_grayscale not_in options {
		if !image.expand_grayscale(loaded_img) {
			return nil, runtime.Allocator_Error.Out_Of_Memory
		}
	}

	return loaded_img, nil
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

filter_paeth :: #force_inline proc(left, up, up_left: u8) -> u8 {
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

Filter_Params :: struct #packed {
	src:      []u8,
	dest:     []u8,
	width:    int,
	height:   int,
	depth:    int,
	channels: int,
	rescale:  bool,
}

depth_scale_table :: []u8{0, 0xff, 0x55, 0, 0x11, 0,0,0, 0x01}

defilter_8 :: proc(params: ^Filter_Params) -> (ok: bool) {
	if params == nil || params.width <= 0 || params.height <= 0 || params.channels <= 0 {
		return false
	}

	src, dest               := params.src, params.dest
	width, height, channels := params.width, params.height, params.channels
	row_stride_128          := i128(channels) * i128(width)
	if i128(len(src)) < (row_stride_128 + 1) * i128(height) || i128(len(dest)) < row_stride_128 * i128(height) {
		return false
	}
	row_stride := int(row_stride_128)

	// TODO: See about doing a Duff's #unroll where practicable

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	// Apron so we don't need to special case first rows.
	up_buf, up_err := make([]u8, row_stride, context.temp_allocator)
	if up_err != nil {
		return false
	}
	defer delete(up_buf, context.temp_allocator)
	up := up_buf
	ok = true

	for _ in 0..<height {
		nk := row_stride - channels

		filter := Row_Filter(src[0]); src = src[1:]
		switch filter {
		case .None:
			copy(dest, src[:row_stride])
		case .Sub:
			for i := 0; i < channels; i += 1 {
				dest[i] = src[i]
			}
			for k := 0; k < nk; k += 1 {
				dest[channels+k] = (src[channels+k] + dest[k]) & 255
			}
		case .Up:
			for k := 0; k < row_stride; k += 1 {
				dest[k] = (src[k] + up[k]) & 255
			}
		case .Average:
			for i := 0; i < channels; i += 1 {
				avg := up[i] >> 1
				dest[i] = (src[i] + avg) & 255
			}
			for k := 0; k < nk; k += 1 {
				avg := u8((u16(up[channels+k]) + u16(dest[k])) >> 1)
				dest[channels+k] = (src[channels+k] + avg) & 255
			}
		case .Paeth:
			for i := 0; i < channels; i += 1 {
				paeth := filter_paeth(0, up[i], 0)
				dest[i] = (src[i] + paeth) & 255
			}
			for k := 0; k < nk; k += 1 {
				paeth := filter_paeth(dest[k], up[channels+k], up[k])
				dest[channels+k] = (src[channels+k] + paeth) & 255
			}
		case:
			return false
		}

		src     = src[row_stride:]
		up      = dest
		dest    = dest[row_stride:]
	}
	return
}

defilter_less_than_8 :: proc(params: ^Filter_Params) -> bool {
	if params == nil || params.width <= 0 || params.height <= 0 || params.channels != 1 {
		return false
	}

	src, dest               := params.src, params.dest
	width, height, channels := params.width, params.height, params.channels
	depth, rescale          := params.depth, params.rescale
	if depth != 1 && depth != 2 && depth != 4 {
		return false
	}

	row_stride_in_128  := (i128(channels) * i128(width) * i128(depth) + 7) >> 3
	row_stride_out_128 := i128(channels) * i128(width)
	if i128(len(src)) < (row_stride_in_128 + 1) * i128(height) || i128(len(dest)) < row_stride_out_128 * i128(height) {
		return false
	}

	row_stride_in  := int(row_stride_in_128)
	row_stride_out := int(row_stride_out_128)

	// Store defiltered bytes rightmost so we can widen in-place.
	row_offset := row_stride_out - row_stride_in
	// Save original dest because we'll need it for the bit widening.
	orig_dest := dest

	// TODO: See about doing a Duff's #unroll where practicable

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	// Apron so we don't need to special case first rows.
	up_buf, up_err := make([]u8, row_stride_in, context.temp_allocator)
	if up_err != nil {
		return false
	}
	defer delete(up_buf, context.temp_allocator)
	up := up_buf

	for _ in 0..<height {
		nk := row_stride_in - channels

		dest = dest[row_offset:]

		filter := Row_Filter(src[0]); src = src[1:]
		switch filter {
		case .None:
			copy(dest, src[:row_stride_in])
		case .Sub:
			for i in 0..<channels {
				dest[i] = src[i]
			}
			for k in 0..<nk {
				dest[channels+k] = (src[channels+k] + dest[k]) & 255
			}
		case .Up:
			for k in 0..<row_stride_in {
				dest[k] = (src[k] + up[k]) & 255
			}
		case .Average:
			for i in 0..<channels {
				avg := up[i] >> 1
				dest[i] = (src[i] + avg) & 255
			}
			for k in 0..<nk {
				avg := u8((u16(up[channels+k]) + u16(dest[k])) >> 1)
				dest[channels+k] = (src[channels+k] + avg) & 255
			}
		case .Paeth:
			for i in 0..<channels {
				paeth := filter_paeth(0, up[i], 0)
				dest[i] = (src[i] + paeth) & 255
			}
			for k in 0..<nk {
				paeth := filter_paeth(dest[k], up[channels+k], up[k])
				dest[channels+k] = (src[channels+k] + paeth) & 255
			}
		case:
			return false
		}

		src  = src[row_stride_in:]
		up   = dest
		dest = dest[row_stride_in:]
	}

	// Let's expand the bits
	dest = orig_dest

	// Don't rescale the bits if we're a paletted image.
	dsc := depth_scale_table
	scale := rescale ? dsc[depth] : 1

	/*
		For sBIT support we should probably set scale to 1 and mask the significant bits.
		Seperately, do we want to support packed pixels? i.e defiltering only, no expansion?
		If so, all we have to do is call defilter_8 for that case and not set img.depth to 8.
	*/

	for j := 0; j < height; j += 1 {
		src = dest[row_offset:]

		switch depth {
		case 4:
			k := row_stride_out
			for ; k >= 2; k -= 2 {
				c := src[0]
				dest[0] = scale * (c >> 4)
				dest[1] = scale * (c & 15)
				dest = dest[2:]; src = src[1:]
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
				dest = dest[4:]; src = src[1:]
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
				dest = dest[8:]; src = src[1:]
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

defilter_16 :: proc(params: ^Filter_Params) -> bool {
	if params == nil || params.width <= 0 || params.height <= 0 || params.channels <= 0 {
		return false
	}

	src, dest               := params.src, params.dest
	width, height, channels := params.width, params.height, params.channels

	stride_128     := i128(channels) * 2
	row_stride_128 := i128(width) * stride_128
	if i128(len(src)) < (row_stride_128 + 1) * i128(height) || i128(len(dest)) < row_stride_128 * i128(height) {
		return false
	}
	stride     := int(stride_128)
	row_stride := int(row_stride_128)

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	// TODO: See about doing a Duff's #unroll where practicable
	// Apron so we don't need to special case first rows.
	up_buf, up_err := make([]u8, row_stride, context.temp_allocator)
	if up_err != nil {
		return false
	}
	defer delete(up_buf, context.temp_allocator)
	up := up_buf

	for y := 0; y < height; y += 1 {
		nk := row_stride - stride

		filter := Row_Filter(src[0]); src = src[1:]
		switch filter {
		case .None:
			copy(dest, src[:row_stride])
		case .Sub:
			for i := 0; i < stride; i += 1 {
				dest[i] = src[i]
			}
			for k := 0; k < nk; k += 1 {
				dest[stride+k] = (src[stride+k] + dest[k]) & 255
			}
		case .Up:
			for k := 0; k < row_stride; k += 1 {
				dest[k] = (src[k] + up[k]) & 255
			}
		case .Average:
			for i := 0; i < stride; i += 1 {
				avg := up[i] >> 1
				dest[i] = (src[i] + avg) & 255
			}
			for k := 0; k < nk; k += 1 {
				avg := u8((u16(up[stride+k]) + u16(dest[k])) >> 1)
				dest[stride+k] = (src[stride+k] + avg) & 255
			}
		case .Paeth:
			for i := 0; i < stride; i += 1 {
				paeth := filter_paeth(0, up[i], 0)
				dest[i] = (src[i] + paeth) & 255
			}
			for k := 0; k < nk; k += 1 {
				paeth := filter_paeth(dest[k], up[stride+k], up[k])
				dest[stride+k] = (src[stride+k] + paeth) & 255
			}
		case:
			return false
		}

		src     = src[row_stride:]
		up      = dest
		dest    = dest[row_stride:]
	}

	return true
}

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

@(init, private)
_register :: proc "contextless" () {
	image.register(.PNG, load_from_bytes, destroy, load_from_context)
}
