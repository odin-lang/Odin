/*
Reader and writer for Portable Network Graphics (`PNG`) images, supporting the
[W3C PNG Third Edition](https://www.w3.org/TR/PNG/) specification (excluding APNG animation frames).

The `load` and `save` procedures handle the full set of PNG color types, bit depths, Adam7
interlacing, transparency, and Deflate compression levels and strategies, with `Save_Options`
handling encoder settings and automatic chunk ordering.

Complementary helpers are provided for both reading and creating PNG metadata chunks, resolving
Third Edition color-space precedence (`color_info`), and freeing allocated metadata.

The lower-level chunk, filtering, defiltering, and stream assembly procedures are exposed alongside
`PNG_Info` stream statistics for building custom PNG tools such as recompressors and optimizers.
*/
package png

/*
	Copyright 2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation.
		Ginger Bill:     Cosmetic changes.
*/

import "base:runtime"
import "core:bytes"
import "core:compress"
import "core:compress/deflate"
import "core:image"
import "core:strings"
import "core:unicode/utf8"

// Limit chunk sizes.
// By default: IDAT = 8k x 8k x 16-bits + 8k filter bytes.
// The total number of pixels defaults to 64 Megapixel and can be tuned in image/common.odin.

_MAX_IDAT_DEFAULT :: ( 8192 /* Width */ *  8192 /* Height */ * 2 /* 16-bit */) +  8192 /* Filter bytes */
_MAX_IDAT         :: (65535 /* Width */ * 65535 /* Height */ * 2 /* 16-bit */) + 65535 /* Filter bytes */

MAX_IDAT_SIZE     :: min(#config(PNG_MAX_IDAT_SIZE, _MAX_IDAT_DEFAULT), _MAX_IDAT)

// Chunks other than `IDAT` with a variable size like `zTXT` and `eXIf` limit their size to 16 MiB
// each by default, on load and on save. Max of 256 MiB each. The `text` and `iccp` readers, and
// `save` and `assemble` when checking an `iCCP` profile, cap inflated payloads the same way.
MAX_CHUNK_SIZE    :: min(#config(PNG_MAX_CHUNK_SIZE, 16_777_216), 268_435_456)

DEFAULT_LEVEL     :: deflate.Deflate_Level.Level_5

@(private)
ICC_COLOR_SPACE_OFFSET :: 16

// Physical pixel density conversion factor for `phys_to_dpi`
INCHES_PER_METER  :: 1000.0 / 25.4

Error   :: image.Error
Image   :: image.Image
Options :: image.Options
Chunk   :: image.PNG_Chunk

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

// Per-row PNG scanline filter choice used when encoding
Filter_Strategy :: enum u8 {
	None     = 0, // Always filter 0 (None)
	Sub      = 1, // Always filter 1 (Sub)
	Up       = 2, // Always filter 2 (Up)
	Average  = 3, // Always filter 3 (Average)
	Paeth    = 4, // Always filter 4 (Paeth)
	Adaptive = 5, // Pick the lowest-magnitude filter per row
}

// Optional PNG encoder settings passed to `save_to_buffer` and `save_to_file`
Save_Options :: struct {
	strategy:  deflate.Strategy,           // Deflate compression strategy (default: .Default)
	interlace: image.PNG_Interlace_Method, // `.None` or `.Adam7` (default: .None)
	bit_depth: u8,                         // 0 uses `img.depth`; 1, 2, 4, or 8 for grayscale/paletted
	chunks:    []Chunk,                    // `PLTE`, `tRNS`, and ancillary chunks; ordered automatically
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

PLTE_Entry :: image.RGB_Pixel

PLTE :: struct #packed {
	entries: [256]PLTE_Entry,
	used:    u16,
}

hIST :: struct #packed {
	entries: [256]u16,
	used:    u16,
}

sPLT_Entry_8 :: struct #packed {
	color:     image.RGBA_Pixel,
	frequency: u16be,
}
#assert(size_of(sPLT_Entry_8) == 6)

sPLT_Entry_16 :: struct #packed {
	color:     [4]u16be,
	frequency: u16be,
}
#assert(size_of(sPLT_Entry_16) == 10)

sPLT :: struct {
	name:    string,
	depth:   u8,
	entries: union {
		[]sPLT_Entry_8,
		[]sPLT_Entry_16,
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

cICP :: struct #packed {
	color_primaries:          u8,
	transfer_characteristics: u8,
	matrix_coefficients:      u8,
	video_full_range_flag:    u8,
}
#assert(size_of(cICP) == 4)

CIE_1931_16_Raw :: struct #packed {
	x: u16be,
	y: u16be,
}

mDCV_Raw :: struct #packed {
	r:             CIE_1931_16_Raw,
	g:             CIE_1931_16_Raw,
	b:             CIE_1931_16_Raw,
	w:             CIE_1931_16_Raw,
	max_luminance: u32be,
	min_luminance: u32be,
}
#assert(size_of(mDCV_Raw) == 24)

mDCV :: struct {
	r:             CIE_1931,
	g:             CIE_1931,
	b:             CIE_1931,
	w:             CIE_1931,
	max_luminance: f32,
	min_luminance: f32,
}

cLLI_Raw :: struct #packed {
	max_content_light_level:       u32be,
	max_frame_average_light_level: u32be,
}
#assert(size_of(cLLI_Raw) == 8)

cLLI :: struct {
	max_content_light_level:       f32,
	max_frame_average_light_level: f32,
}

Color_Chromaticity_Gamma :: struct {
	chrm:  Maybe(cHRM),
	gamma: Maybe(f32),
}

Color_Space :: union {
	cICP,
	iCCP,
	sRGB,
	Color_Chromaticity_Gamma,
}

Color_Info :: struct {
	space: Color_Space,
	mdcv:  Maybe(mDCV),
	clli:  Maybe(cLLI),
}

ADAM7_X_ORIG      := []int{ 0,4,0,2,0,1,0 }
ADAM7_Y_ORIG      := []int{ 0,0,4,0,2,0,1 }
ADAM7_X_SPACING   := []int{ 8,8,4,4,2,2,1 }
ADAM7_Y_SPACING   := []int{ 8,8,8,4,4,2,2 }
depth_scale_table :: []u8{0, 0xff, 0x55, 0, 0x11, 0,0,0, 0x01}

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
acTL :: struct #packed {
	num_frames: u32be,
	num_plays:  u32be,
}
#assert(size_of(acTL) == 8)

@(private)
fcTL :: struct #packed {
	sequence_number: u32be,
	width:           u32be,
	height:          u32be,
	x_offset:        u32be,
	y_offset:        u32be,
	delay_num:       u16be,
	delay_den:       u16be,
	dispose_op:      u8,
	blend_op:        u8,
}
#assert(size_of(fcTL) == 26)

@(private)
Animation :: struct {
	frames:     u32be,
	fctl_count: u32be,
	next_seq:   u32be,
	in_frame:   bool,
	frame_data: bool,
}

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

@(private, rodata)
IRREGULAR_LANGUAGE_TAGS := [?]string{
	"en-GB-oed", "i-ami", "i-bnn", "i-default", "i-enochian", "i-hak", "i-klingon", "i-lux", "i-mingo",
	"i-navajo", "i-pwn", "i-tao", "i-tay", "i-tsu", "sgn-BE-FR", "sgn-BE-NL", "sgn-CH-DE",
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
Save_Chunk_Bucket :: enum u8 {
	Pre_PLTE,
	PLTE,
	Pre_IDAT,
	Post_IDAT,
}

@(private)
Save_Chunk_Set :: struct {
	seen:      Seen_Chunks,
	data:      [Seen_Chunk][]u8,
	icc_space: [4]u8,
}

@(private)
Save_Plan :: struct {
	bit_depth:      u8,
	paletted:       bool,
	pre_idat_size:  u64,
	post_idat_size: u64,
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

@(private)
check_against_header :: proc(slot: Seen_Chunk, data: []u8, channels, depth: int, paletted: bool, plte_entries: int) -> image.PNG_Error {
	sample_size := 2 if channels <= 2 else 6
	#partial switch slot {
	case .tRNS:
		switch {
		case channels == 2 || channels == 4:
			return .TRNS_Encountered_Unexpectedly
		case paletted && len(data) > plte_entries, !paletted && len(data) != sample_size:
			return .TNRS_Invalid_Length
		}
	case .bKGD:
		switch {
		case len(data) != (1 if paletted else sample_size):
			return .BKGD_Invalid_Length
		case paletted && int(data[0]) >= plte_entries:
			return .Invalid_Chunk_Data
		}
	case .sBIT:
		if len(data) != (3 if paletted else channels) {
			return .Invalid_Chunk_Length
		}
		for b in data {
			if b == 0 || int(b) > (8 if paletted else depth) {
				return .Invalid_Chunk_Data
			}
		}
	case .hIST:
		if len(data) != plte_entries * 2 {
			return .Invalid_Chunk_Length
		}
	}
	return .None
}

@(private)
unwrap_compress_error :: proc(e: compress.Error) -> Error {
	if alloc_err, ok := e.(runtime.Allocator_Error); ok {
		return alloc_err
	}
	return e
}

@(private)
is_valid_chunk_type :: proc(type: image.PNG_Chunk_Type) -> bool {
	letters := transmute([4]u8)type
	for b in letters {
		upper := b & ~u8(0x20)
		if upper < 'A' || upper > 'Z' {
			return false
		}
	}
	return letters[2] & 0x20 == 0
}

@(private)
is_writable_chunk_type :: proc(type: image.PNG_Chunk_Type) -> bool {
	ancillary := (transmute([4]u8)type)[0] & 0x20 != 0
	return is_valid_chunk_type(type) && (ancillary || type == .PLTE)
}

@(private)
is_valid_chunk_data :: proc(chunk: Chunk) -> bool {
	data := chunk.data
	#partial switch chunk.header.type {
	case .cHRM: return len(data) == size_of(cHRM_Raw) && are_png_u32s(data)
	case .gAMA: return len(data) == size_of(gAMA)     && are_png_u32s(data) && (^gAMA)(raw_data(data)).gamma_100k != 0
	case .mDCV: return len(data) == size_of(mDCV_Raw) && are_png_u32s(data[offset_of(mDCV_Raw, max_luminance):])
	case .cLLI: return len(data) == size_of(cLLI_Raw) && are_png_u32s(data)
	case .acTL: return len(data) == size_of(acTL)     && are_png_u32s(data) && (^acTL)(raw_data(data)).num_frames != 0
	case .fdAT: return len(data) >= 4                 && are_png_u32s(data[:4])
	case .fcTL:
		if len(data) != size_of(fcTL) || !are_png_u32s(data[:offset_of(fcTL, delay_num)]) {
			return false
		}
		f := (^fcTL)(raw_data(data))^
		return f.width != 0 && f.height != 0 && f.dispose_op <= 2 && f.blend_op <= 1
	case .pHYs: return len(data) == size_of(pHYs) && are_png_u32s(data[:8]) && data[8] <= u8(max(pHYs_Unit))
	case .sRGB: return len(data) == size_of(sRGB) && data[0] <= u8(max(sRGB_Rendering_Intent))
	case .cICP: return len(data) == size_of(cICP) && data[2] == 0 && data[3] <= 1
	case .eXIf: return len(data) >= 4 && (string(data[:4]) == "MM\x00\x2A" || string(data[:4]) == "II\x2A\x00")
	case .tIME:
		if len(data) != size_of(tIME) {
			return false
		}
		t := (^tIME)(raw_data(data))^
		return t.month >= 1 && t.month <= 12 && t.day >= 1 && t.day <= 31 && t.hour <= 23 && t.minute <= 59 && t.second <= 60
	case .iCCP, .zTXt:
		_, rest, ok := split_keyword(data)
		return ok && len(rest) > 1 && rest[0] == 0
	case .tEXt:
		_, rest, ok := split_keyword(data)
		return ok && is_valid_latin1_text(string(rest))
	case .iTXt:
		_, rest, ok := split_keyword(data)
		if !ok || len(rest) < 2 || rest[0] > 1 || rest[1] != 0 {
			return false
		}
		fields       := rest[2:]
		language_end := bytes.index_byte(fields, 0)
		if language_end < 0 {
			return false
		}
		language := string(fields[:language_end])
		fields    = fields[language_end + 1:]
		translated_end := bytes.index_byte(fields, 0)
		if translated_end < 0 {
			return false
		}
		translated := string(fields[:translated_end])
		text       := string(fields[translated_end + 1:])
		return is_valid_language_tag(language) && is_valid_utf8_text(translated) && (rest[0] == 1 || is_valid_utf8_text(text))
	case .sPLT:
		_, rest, ok := split_keyword(data)
		if !ok || len(rest) < 1 {
			return false
		}
		entry_size: int
		switch rest[0] {
		case 8:  entry_size = size_of(sPLT_Entry_8)
		case 16: entry_size = size_of(sPLT_Entry_16)
		case:    return false
		}
		entries := rest[1:]
		if len(entries) % entry_size != 0 || len(entries) / entry_size > int(max(u16)) {
			return false
		}
		previous := max(u16)
		for end := entry_size; end <= len(entries); end += entry_size {
			frequency := u16(entries[end - 2]) << 8 | u16(entries[end - 1])
			if frequency > previous {
				return false
			}
			previous = frequency
		}
	case .bKGD: return len(data) == 1 || len(data) == 2 || len(data) == 6
	case .tRNS: return len(data) <= 256
	case .PLTE: return len(data) >= 3 && len(data) <= 768 && len(data) % 3 == 0
	case .hIST: return len(data) >= 2 && len(data) <= 512 && len(data) % 2 == 0
	case .sBIT:
		if len(data) < 1 || len(data) > 4 {
			return false
		}
		for bits in data {
			if bits < 1 || bits > 16 {
				return false
			}
		}
	}
	return true
}

@(private)
check_animation_chunk :: proc(anim: ^Animation, chunk: Chunk, width, height: u32be, after_idat: bool) -> image.PNG_Error {
	#partial switch chunk.header.type {
	case .acTL:
		anim.frames = (^acTL)(raw_data(chunk.data)).num_frames
		return .None
	case .fcTL, .fdAT:
	case:
		return .None
	}
	if anim.frames == 0 || (^u32be)(raw_data(chunk.data))^ != anim.next_seq {
		return .Chunk_Out_Of_Order
	}
	anim.next_seq += 1

	if chunk.header.type == .fdAT {
		if !anim.in_frame {
			return .Chunk_Out_Of_Order
		}
		anim.frame_data = true
		return .None
	}

	f := (^fcTL)(raw_data(chunk.data))^
	switch {
	case anim.in_frame && !anim.frame_data, anim.fctl_count == anim.frames:
		return .Invalid_Chunk_Data
	case !after_idat && anim.fctl_count != 0:
		return .Duplicate_Chunk
	case !after_idat && (f.x_offset != 0 || f.y_offset != 0 || f.width != width || f.height != height):
		return .Invalid_Chunk_Data
	case u64(f.x_offset) + u64(f.width) > u64(width) || u64(f.y_offset) + u64(f.height) > u64(height):
		return .Invalid_Chunk_Data
	}
	anim.fctl_count += 1
	anim.in_frame    = after_idat
	anim.frame_data  = false
	return .None
}

@(private)
check_animation_end :: proc(anim: Animation) -> image.PNG_Error {
	if anim.fctl_count != anim.frames || anim.in_frame && !anim.frame_data {
		return .Invalid_Chunk_Data
	}
	return .None
}

@(private)
check_saved_animation :: proc(set: Save_Chunk_Set, pre_idat, post_idat: []Chunk, width, height: u32be) -> Error {
	anim: Animation
	if .acTL in set.seen {
		anim.frames = (^acTL)(raw_data(set.data[.acTL])).num_frames
	}
	for chunks, i in ([][]Chunk{pre_idat, post_idat}) {
		for chunk in chunks {
			if chunk.header.type != .acTL && check_animation_chunk(&anim, chunk, width, height, i == 1) != .None {
				return compress.General_Error.Incompatible_Options
			}
		}
	}
	if check_animation_end(anim) != .None {
		return compress.General_Error.Incompatible_Options
	}
	return nil
}

@(private)
are_png_u32s :: proc(data: []u8) -> bool {
	for i := 0; i < len(data); i += 4 {
		if data[i] & 0x80 != 0 {
			return false
		}
	}
	return true
}

@(private)
has_duplicate_palette_names :: proc(chunks: []Chunk) -> bool {
	for chunk, i in chunks {
		if chunk.header.type == .sPLT && has_palette_named(chunks[i + 1:], chunk) {
			return true
		}
	}
	return false
}

@(private)
has_palette_named :: proc(chunks: []Chunk, palette: Chunk) -> bool {
	name, _, _ := split_keyword(palette.data)
	for chunk in chunks {
		other, _, _ := split_keyword(chunk.data)
		if chunk.header.type == .sPLT && other == name {
			return true
		}
	}
	return false
}

@(private)
validate_ihdr :: proc(header: image.PNG_IHDR) -> Error {
	if header.width == 0 || header.height == 0 || header.width > u32be(max(i32)) || header.height > u32be(max(i32)) {
		return .Invalid_Image_Dimensions
	}
	if u128(header.width) * u128(header.height) > image.MAX_DIMENSIONS {
		return .Image_Dimensions_Too_Large
	}
	if header.compression_method != 0 {
		return compress.General_Error.Unknown_Compression_Method
	}
	if header.filter_method != 0 {
		return .Unknown_Filter_Method
	}
	if header.interlace_method != .None && header.interlace_method != .Adam7 {
		return .Unknown_Interlace_Method
	}

	allowed: bit_set[0..=16]
	switch transmute(u8)header.color_type {
	case 0:       allowed = {1, 2, 4, 8, 16}
	case 2, 4, 6: allowed = {8, 16}
	case 3:       allowed = {1, 2, 4, 8}
	case:         return .Unknown_Color_Type
	}
	if int(header.bit_depth) > 16 || int(header.bit_depth) not_in allowed {
		return .Invalid_Color_Bit_Depth_Combo
	}
	return nil
}

@(private)
max_chunk_payload :: proc(type: image.PNG_Chunk_Type) -> u64 {
	limit := u64(MAX_IDAT_SIZE) if type == .IDAT else u64(MAX_CHUNK_SIZE)
	return min(limit, u64(max(i32)))
}

@(private)
inflate_chunk_payload :: proc(output: ^[dynamic]u8, input: []u8) -> Error {
	err := deflate.decompress_zlib(output, input, options = {max_output_size = MAX_CHUNK_SIZE})
	if err == nil {
		return nil
	}
	if alloc_err, is_alloc := err.(runtime.Allocator_Error); is_alloc {
		return alloc_err
	}
	return compress.General_Error.Incompatible_Options
}

@(private)
check_compressed_payload :: proc(chunk: Chunk, color: bool) -> Error {
	_, rest, _ := split_keyword(chunk.data)
	payload: []u8
	#partial switch chunk.header.type {
	case .iCCP:
		icc_space: [4]u8
		err := read_icc_space(chunk, &icc_space)
		if _, is_alloc := err.(runtime.Allocator_Error); is_alloc {
			return err
		}
		if err != nil || string(icc_space[:]) != ("RGB " if color else "GRAY") {
			return image.PNG_Error.Invalid_Chunk_Data
		}
		return nil
	case .iTXt:
		if rest[0] == 0 {
			return nil
		}
		fields := rest[2:]
		fields  = fields[bytes.index_byte(fields, 0) + 1:]
		payload = fields[bytes.index_byte(fields, 0) + 1:]
	case .zTXt:
		payload = rest[1:]
	case:
		return nil
	}
	text: [dynamic]u8
	defer delete(text)
	err := inflate_chunk_payload(&text, payload)
	if _, is_alloc := err.(runtime.Allocator_Error); is_alloc {
		return err
	}
	valid := is_valid_latin1_text(string(text[:])) if chunk.header.type == .zTXt else is_valid_utf8_text(string(text[:]))
	if err != nil || !valid {
		return image.PNG_Error.Invalid_Chunk_Data
	}
	return nil
}

@(private)
has_conflicting_chunks :: proc(seen: Seen_Chunks) -> bool {
	return .mDCV in seen && .cICP not_in seen || .sRGB in seen && .iCCP in seen
}

@(private)
is_printable_latin1 :: proc(b: u8) -> bool {
	return b >= 0x20 && b <= 0x7E || b >= 0xA1
}

@(private)
is_valid_latin1_text :: proc(text: string) -> bool {
	for b in transmute([]u8)text {
		if b != '\n' && !is_printable_latin1(b) {
			return false
		}
	}
	return true
}

@(private)
is_valid_utf8_text :: proc(text: string) -> bool {
	return strings.index_byte(text, 0) == -1 && utf8.valid_string(text)
}

@(private)
is_valid_language_tag :: proc(tag: string) -> bool {
	if tag == "" {
		return true
	}
	if tag[len(tag) - 1] == '-' {
		return false
	}
	for irregular in IRREGULAR_LANGUAGE_TAGS {
		if strings.equal_fold(tag, irregular) {
			return true
		}
	}
	Part :: enum {Language, Extlang, Script, Region, Variant, Extension, Private}
	part     := Part.Language
	extlangs := 0
	needed   := false
	first    := true
	rest     := tag
	for subtag in strings.split_iterator(&rest, "-") {
		n := len(subtag)
		alpha, digit, alnum := ascii_class(subtag)
		singleton := n == 1 && alnum
		private   := singleton && subtag[0] | 0x20 == 'x'
		switch {
		case n == 0 || n > 8 || !alnum:
			return false
		case first:
			switch {
			case private:
				part, needed = .Private, true
			case alpha && n >= 2:
				extlangs = 0 if n <= 3 else 3
			case:
				return false
			}
			first = false
		case part == .Private:
			needed = false
		case singleton:
			part, needed = .Private if private else .Extension, true
		case part == .Extension:
			if n < 2 {
				return false
			}
			needed = false
		case alpha && n == 3 && part <= .Extlang && extlangs < 3:
			part      = .Extlang
			extlangs += 1
		case alpha && n == 4 && part < .Script:
			part = .Script
		case (alpha && n == 2 || digit && n == 3) && part < .Region:
			part = .Region
		case (n >= 5 || n == 4 && subtag[0] >= '0' && subtag[0] <= '9') && part <= .Variant:
			part = .Variant
		case:
			return false
		}
	}
	return !needed
}

@(private)
ascii_class :: proc(s: string) -> (alpha, digit, alnum: bool) {
	alpha, digit, alnum = true, true, true
	for c in transmute([]u8)s {
		is_alpha := c | 0x20 >= 'a' && c | 0x20 <= 'z'
		is_digit := c >= '0' && c <= '9'
		alpha = alpha && is_alpha
		digit = digit && is_digit
		alnum = alnum && (is_alpha || is_digit)
	}
	return
}

@(private)
read_icc_space :: proc(chunk: Chunk, icc_space: ^[4]u8) -> Error {
	_, rest, _ := split_keyword(chunk.data)
	profile: [dynamic]u8
	defer delete(profile)
	inflate_chunk_payload(&profile, rest[1:]) or_return
	if !is_valid_icc_profile(profile[:]) {
		return compress.General_Error.Incompatible_Options
	}
	copy(icc_space[:], profile[ICC_COLOR_SPACE_OFFSET:])
	return nil
}

@(private)
is_valid_icc_profile :: proc(profile: []u8) -> bool {
	if len(profile) < ICC_COLOR_SPACE_OFFSET + 4 {
		return false
	}
	space := string(profile[ICC_COLOR_SPACE_OFFSET:][:4])
	return space == "RGB " || space == "GRAY"
}

@(private)
split_keyword :: proc(data: []u8) -> (keyword: string, rest: []u8, ok: bool) {
	end := bytes.index_byte(data, 0)
	if end < 0 {
		return
	}
	keyword = string(data[:end])
	return keyword, data[end + 1:], is_valid_png_keyword(keyword)
}
