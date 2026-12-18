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
import "core:compress"
import "core:compress/deflate"
import "core:image"

// Limit chunk sizes.
// By default: IDAT = 8k x 8k x 16-bits + 8k filter bytes.
// The total number of pixels defaults to 64 Megapixel and can be tuned in image/common.odin.

_MAX_IDAT_DEFAULT :: ( 8192 /* Width */ *  8192 /* Height */ * 2 /* 16-bit */) +  8192 /* Filter bytes */
_MAX_IDAT         :: (65535 /* Width */ * 65535 /* Height */ * 2 /* 16-bit */) + 65535 /* Filter bytes */

MAX_IDAT_SIZE     :: min(#config(PNG_MAX_IDAT_SIZE, _MAX_IDAT_DEFAULT), _MAX_IDAT)

// Chunks other than `IDAT` with a variable size like `zTXT` and `eXIf`
// limit their size to 16 MiB each by default. Max of 256 MiB each.
MAX_CHUNK_SIZE    :: min(#config(PNG_MAX_CHUNK_SIZE, 16_777_216), 268_435_456)

DEFAULT_LEVEL     :: deflate.Deflate_Level.Level_5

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
	.eXIf = {},
	.pHYs = {before = {.IDAT}},
	.acTL = {before = {.IDAT}},
	.sPLT = {before = {.IDAT}, repeatable = true},
	.tIME = {},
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
	seen: Seen_Chunks,
	data: [Seen_Chunk][]u8,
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
unwrap_compress_error :: proc(e: compress.Error) -> Error {
	if alloc_err, ok := e.(runtime.Allocator_Error); ok {
		return alloc_err
	}
	return e
}

@(private)
is_valid_chunk_type :: proc(type: image.PNG_Chunk_Type) -> bool {
	bytes := transmute([4]u8)type
	for b in bytes {
		upper := b & ~u8(0x20)
		if upper < 'A' || upper > 'Z' {
			return false
		}
	}
	return true
}
