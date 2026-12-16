package png

/*
	Copyright 2021-2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation.
		Ginger Bill:     Cosmetic changes.

	These are a few useful utility functions to work with PNG images.
*/

import "core:image"
import "core:compress"
import "core:compress/deflate"
import "core:hash"
import "core:math"
import coretime "core:time"
import "core:strings"
import "core:bytes"
import "core:mem"
import "base:runtime"

/*
Frees a PNG `Image`, its pixels, and any attached `PNG_Info` chunks

Uses `img.pixels.allocator` when set, falling back to `context.allocator`. Safe to call with `nil`.
There are matching `*_destroy` helpers for decoded metadata and constructed chunks.

Inputs:
- img: The image to destroy, or `nil`
*/
destroy :: proc(img: ^Image) {
	if img == nil {
		// Nothing to do. Load must've returned with an error.
		return
	}
	context.allocator = img.pixels.allocator if img.pixels.allocator.procedure != nil else context.allocator

	delete(img.pixels)

	if v, ok := img.metadata.(^image.PNG_Info); ok {
		for chunk in v.chunks {
			delete(chunk.data)
		}
		delete(v.chunks)
		free(v)
	}
	free(img)
}

// Chunk helpers

/*
Decodes a `gAMA` chunk to a floating-point gamma value

Inputs:
- c: A `gAMA` chunk

Returns:
- res: Decoded gamma (`gamma_100k / 100_000.0`)
- ok: `false` if the chunk type or length is invalid
*/
gamma :: proc(c: image.PNG_Chunk) -> (res: f32, ok: bool) {
	if c.header.type != .gAMA || len(c.data) != size_of(gAMA) {
		return {}, false
	}
	gama := (^gAMA)(raw_data(c.data))^
	return f32(gama.gamma_100k) / 100_000.0, true
}

/*
Decodes a `pHYs` chunk to pixel-per-unit dimensions

Inputs:
- c: A `pHYs` chunk

Returns:
- res: Parsed pixel density and unit
- ok: `false` if the chunk type or length is invalid
*/
phys :: proc(c: image.PNG_Chunk) -> (res: pHYs, ok: bool) {
	if c.header.type != .pHYs || len(c.data) != size_of(pHYs) {
		return {}, false
	}

	return (^pHYs)(raw_data(c.data))^, true
}

/*
Converts a `pHYs` chunk's pixels-per-meter values into horizontal and vertical DPI

Inputs:
- p: Decoded `pHYs` chunk (assumes `p.unit == .Meter`)

Returns:
- x_dpi: Horizontal dots per inch
- y_dpi: Vertical dots per inch
*/
phys_to_dpi :: proc(p: pHYs) -> (x_dpi, y_dpi: f32) {
	return f32(p.ppu_x) / INCHES_PER_METER, f32(p.ppu_y) / INCHES_PER_METER
}

/*
Decodes a `tIME` chunk to raw UTC calendar fields

Inputs:
- c: A `tIME` chunk

Returns:
- res: Parsed `tIME` fields
- ok: `false` if the chunk type or length is invalid
*/
time :: proc(c: image.PNG_Chunk) -> (res: tIME, ok: bool) {
	if c.header.type != .tIME || len(c.data) != size_of(tIME) {
		return {}, false
	}

	return (^tIME)(raw_data(c.data))^, true
}

/*
Decodes a `tIME` chunk to a `core:time.Time` in UTC

Inputs:
- c: A `tIME` chunk

Returns:
- t: Parsed UTC timestamp
- ok: `false` if the chunk type, length, or date fields are invalid
*/
core_time :: proc(c: image.PNG_Chunk) -> (t: coretime.Time, ok: bool) {
	if t, png_ok := time(c); png_ok {
		return coretime.datetime_to_time(
			int(t.year), int(t.month),  int(t.day),
			int(t.hour), int(t.minute), int(t.second),
		)
	} else {
		return {}, false
	}
}

/*
Decodes a `tEXt`, `zTXt`, or `iTXt` chunk into a `Text` struct, inflating compressed payloads

*Allocates Using Context's Allocator*

Inputs:
- c: A `tEXt`, `zTXt`, or `iTXt` chunk with `len(c.data) == int(c.header.length)`

Returns:
- res: Decoded strings, freed with `text_destroy`
- ok: `false` if the chunk type, layout, zlib stream, or allocation fails
*/
text :: proc(c: image.PNG_Chunk) -> (res: Text, ok: bool) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.temp_allocator == context.allocator)

	out: Text
	defer if !ok {
		text_destroy(out)
	}

	if len(c.data) != int(c.header.length) {
		return {}, false
	}
	#partial switch c.header.type {
	case .tEXt:
		fields := bytes.split(c.data, sep=[]u8{0}, allocator=context.temp_allocator)
		if len(fields) != 2 {
			return {}, false
		}
		kw_err, text_err: runtime.Allocator_Error
		out.keyword, kw_err   = strings.clone(string(fields[0]))
		out.text,    text_err = strings.clone(string(fields[1]))
		if kw_err != nil || text_err != nil {
			return {}, false
		}
		return out, true
	case .zTXt:
		fields := bytes.split_n(c.data, sep=[]u8{0}, n=3, allocator=context.temp_allocator)
		if len(fields) != 3 || len(fields[1]) != 0 {
			// Compression method must be 0=Deflate, which thanks to the split above turns
			// into an empty slice
			return {}, false
		}

		// Set up ZLIB context and decompress text payload.
		buf: [dynamic]u8
		zlib_error := deflate.decompress_zlib(&buf, fields[2])
		defer delete(buf)
		if zlib_error != nil {
			return {}, false
		}

		kw_err, text_err: runtime.Allocator_Error
		out.keyword, kw_err   = strings.clone(string(fields[0]))
		out.text,    text_err = strings.clone(string(buf[:]))
		if kw_err != nil || text_err != nil {
			return {}, false
		}
		return out, true
	case .iTXt:
		s := string(c.data)
		null := strings.index_byte(s, 0)
		if null == -1 {
			return {}, false
		}
		if len(c.data) < null + 4 {
			// At a minimum, including the \0 following the keyword, we require 5 more bytes.
			return {}, false
		}
		kw_err: runtime.Allocator_Error
		out.keyword, kw_err = strings.clone(string(c.data[:null]))
		if kw_err != nil {
			return {}, false
		}
		rest := c.data[null+1:]

		compression_flag := rest[:1][0]
		if compression_flag > 1 {
			return {}, false
		}
		compression_method := rest[1:2][0]
		if compression_flag == 1 && compression_method > 0 {
			// Only Deflate is supported
			return {}, false
		}
		rest = rest[2:]

		// We now expect an optional language keyword and translated keyword, both followed by a \0
		null = strings.index_byte(string(rest), 0)
		if null == -1 {
			return {}, false
		}
		lang_err: runtime.Allocator_Error
		out.language, lang_err = strings.clone(string(rest[:null]))
		if lang_err != nil {
			return {}, false
		}
		rest = rest[null+1:]

		null = strings.index_byte(string(rest), 0)
		if null == -1 {
			return {}, false
		}
		loc_err: runtime.Allocator_Error
		out.keyword_localized, loc_err = strings.clone(string(rest[:null]))
		if loc_err != nil {
			return {}, false
		}
		rest = rest[null+1:]
		if compression_flag == 0 {
			text_err: runtime.Allocator_Error
			out.text, text_err = strings.clone(string(rest))
			if text_err != nil {
				return {}, false
			}
		} else {
			// Set up ZLIB context and decompress text payload.
			buf: [dynamic]u8
			zlib_error := deflate.decompress_zlib(&buf, rest)
			defer delete(buf)
			if zlib_error != nil {
				return {}, false
			}

			text_err: runtime.Allocator_Error
			out.text, text_err = strings.clone(string(buf[:]))
			if text_err != nil {
				return {}, false
			}
		}
		return out, true
	case:
		// PNG text helper called with an unrecognized chunk type.
		return {}, false
	}
}

/*
Frees all strings inside a `Text` returned by `text` using `context.allocator`

Inputs:
- text: The `Text` struct to destroy
*/
text_destroy :: proc(text: Text) {
	delete(text.keyword)
	delete(text.keyword_localized)
	delete(text.language)
	delete(text.text)
}

/*
Decodes an `iCCP` chunk, inflating its zlib-compressed ICC profile

*Allocates Using Provided Allocator*

Inputs:
- c: An `iCCP` chunk
- allocator: For `res.name` and `res.profile` (default: context.allocator)

Returns:
- res: Profile name and uncompressed bytes, freed with `iccp_destroy`
- ok: `false` if the chunk type, layout, zlib stream, or allocation fails
*/
iccp :: proc(c: image.PNG_Chunk, allocator := context.allocator) -> (res: iCCP, ok: bool) {
	if c.header.type != .iCCP {
		return {}, false
	}
	context.allocator = allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.temp_allocator == allocator)

	fields := bytes.split_n(c.data, sep=[]u8{0}, n=3, allocator=context.temp_allocator)
	if len(fields) != 3 {
		return
	}

	if len(fields[0]) < 1 || len(fields[0]) > 79 {
		return
	}

	if len(fields[1]) != 0 {
		return
	}

	buf: [dynamic]u8
	zlib_error := deflate.decompress_zlib(&buf, fields[2])
	if zlib_error != nil {
		delete(buf)
		return
	}

	name, clone_err := strings.clone(string(fields[0]))
	if clone_err != nil {
		delete(buf)
		return
	}
	res.name    = name
	res.profile = buf[:]
	ok          = true
	return
}

/*
Frees the name and profile buffer of an `iCCP` returned by `iccp`

Inputs:
- i: The `iCCP` struct to destroy
- allocator: Allocator passed to `iccp` (default: context.allocator)
*/
iccp_destroy :: proc(i: iCCP, allocator := context.allocator) {
	delete(i.name, allocator)
	delete(i.profile, allocator)
}

/*
Decodes an `sRGB` chunk to its rendering intent

Inputs:
- c: An `sRGB` chunk

Returns:
- res: Parsed `sRGB` intent
- ok: `false` if the chunk type, length, or intent value is invalid
*/
srgb :: proc(c: image.PNG_Chunk) -> (res: sRGB, ok: bool) {
	if c.header.type != .sRGB || len(c.data) != size_of(sRGB_Rendering_Intent) {
		return {}, false
	}

	res.intent = sRGB_Rendering_Intent(c.data[0])
	if res.intent > max(sRGB_Rendering_Intent) {
		ok = false; return
	}
	return res, true
}

/*
Decodes a `PLTE` chunk into a fixed-capacity `PLTE` table

Inputs:
- c: A `PLTE` chunk

Returns:
- res: Palette entries with `res.used` set to the entry count
- ok: `false` if the chunk type is not `.PLTE`, length is not a multiple of 3, or length exceeds 768
*/
plte :: proc(c: image.PNG_Chunk) -> (res: PLTE, ok: bool) {
	if c.header.type != .PLTE || len(c.data) % 3 != 0 || len(c.data) > 768 {
		return {}, false
	}

	plte := mem.slice_data_cast([]image.RGB_Pixel, c.data[:])
	for color, i in plte {
		res.entries[i] = color
	}
	res.used = u16(len(plte))
	return res, true
}

/*
Decodes an `sPLT` suggested-palette chunk

`res.name` is cloned with `allocator`; `res.entries` aliases `c.data` and remains valid only while
`c.data` is alive.

*Allocates Using Provided Allocator*

Inputs:
- c: An `sPLT` chunk
- allocator: For `res.name` (default: context.allocator)

Returns:
- res: Parsed suggested palette, whose name is freed with `splt_destroy`
- ok: `false` if the chunk type, depth, entry alignment, or allocation fails
*/
splt :: proc(c: image.PNG_Chunk, allocator := context.allocator) -> (res: sPLT, ok: bool) {
	if c.header.type != .sPLT {
		return
	}
	context.allocator = allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = context.temp_allocator == allocator)

	fields := bytes.split_n(c.data, sep=[]u8{0}, n=2, allocator=context.temp_allocator)
	if len(fields) != 2 || len(fields[0]) < 1 || len(fields[0]) > 79 || len(fields[1]) < 1 {
		return
	}

	res.depth = fields[1][0]
	if res.depth != 8 && res.depth != 16 {
		return
	}

	data := fields[1][1:]
	count: int

	if res.depth == 8 {
		if len(data) % size_of(sPLT_Entry_8) != 0 {
			return
		}
		count = len(data) / size_of(sPLT_Entry_8)
		if count > int(max(u16)) {
			return
		}

		res.entries = mem.slice_data_cast([]sPLT_Entry_8, data)
	} else {
		if len(data) % size_of(sPLT_Entry_16) != 0 {
			return
		}
		count = len(data) / size_of(sPLT_Entry_16)
		if count > int(max(u16)) {
			return
		}

		res.entries = mem.slice_data_cast([]sPLT_Entry_16, data)
	}

	name, clone_err := strings.clone(string(fields[0]))
	if clone_err != nil {
		return {}, false
	}
	res.name = name
	res.used = u16(count)
	ok       = true
	return
}

/*
Frees `s.name` allocated by `splt`

Inputs:
- s: The `sPLT` struct to destroy
- allocator: Allocator passed to `splt` (default: context.allocator)
*/
splt_destroy :: proc(s: sPLT, allocator := context.allocator) {
	delete(s.name, allocator)
}

/*
Decodes an `sBIT` chunk to per-channel significant bit counts

Channels not applicable to the image's color type are set to 0.

Inputs:
- c: An `sBIT` chunk

Returns:
- res: Significant bit count for each channel
- ok: `false` if the chunk type is not `.sBIT` or `len(c.data)` is not in `1..=4`
*/
sbit :: proc(c: image.PNG_Chunk) -> (res: [4]u8, ok: bool) {
	/*
		Returns [4]u8 with the significant bits in each channel.
		A channel will contain zero if not applicable to the PNG color type.
	*/

	if c.header.type != .sBIT || len(c.data) < 1 || len(c.data) > 4 {
		ok = false; return
	}
	ok = true

	for i := 0; i < len(c.data); i += 1 {
		res[i] = c.data[i]
	}
	return

}

/*
Decodes an `hIST` palette-histogram chunk to native-endian `u16` frequencies

Inputs:
- c: An `hIST` chunk

Returns:
- res: Unpacked entry frequencies with `res.used` set to the entry count
- ok: `false` if the chunk type is not `.hIST`, length is odd, or length exceeds 512 bytes
*/
hist :: proc(c: image.PNG_Chunk) -> (res: hIST, ok: bool) {
	if c.header.type != .hIST {
		return {}, false
	}
	if len(c.data) & 1 == 1 || len(c.data) > 512 {
		// The entries are u16be, so the length must be even.
		// At most 256 entries must be present
		return {}, false
	}

	ok = true
	data := mem.slice_data_cast([]u16be, c.data)
	i := 0
	for len(data) > 0 {
		// HIST entries are u16be, we unpack them to machine format
		res.entries[i] = u16(data[0])
		i += 1; data = data[1:]
	}
	res.used = u16(i)
	return
}

/*
Decodes a `cHRM` chunk to CIE 1931 chromaticity coordinates

Inputs:
- c: A `cHRM` chunk

Returns:
- res: White point and RGB primary coordinates divided by 100,000
- ok: `false` if the chunk type or length is invalid
*/
chrm :: proc(c: image.PNG_Chunk) -> (res: cHRM, ok: bool) {
	if c.header.type != .cHRM || len(c.data) != size_of(cHRM_Raw) {
		return {}, false
	}
	ok = true
	chrm := (^cHRM_Raw)(raw_data(c.data))^

	res.w.x = f32(chrm.w.x) / 100_000.0
	res.w.y = f32(chrm.w.y) / 100_000.0
	res.r.x = f32(chrm.r.x) / 100_000.0
	res.r.y = f32(chrm.r.y) / 100_000.0
	res.g.x = f32(chrm.g.x) / 100_000.0
	res.g.y = f32(chrm.g.y) / 100_000.0
	res.b.x = f32(chrm.b.x) / 100_000.0
	res.b.y = f32(chrm.b.y) / 100_000.0
	return
}

/*
Validates an `eXIf` chunk's byte-order header (`MM` or `II`) and returns a view aliasing `c.data`

Inputs:
- c: An `eXIf` chunk

Returns:
- res: Parsed byte order and raw Exif slice aliasing `c.data`
- ok: `false` if the chunk type, length, or Exif header signature is invalid
*/
exif :: proc(c: image.PNG_Chunk) -> (res: image.Exif, ok: bool) {
	if c.header.type != .eXIf || len(c.data) < 4 {
		return {}, false
	}
	ok = true

	if c.data[0] == 'M' && c.data[1] == 'M' {
		res.byte_order = .big_endian
		if c.data[2] != 0 || c.data[3] != 42 {
			ok = false; return
		}
	} else if c.data[0] == 'I' && c.data[1] == 'I' {
		res.byte_order = .little_endian
		if c.data[2] != 42 || c.data[3] != 0 {
			ok = false; return
		}
	} else {
		ok = false; return
	}

	res.data = c.data
	return
}

/*
Decodes a PNG Third Edition `cICP` coding-independent code points chunk

Inputs:
- c: A `cICP` chunk

Returns:
- res: Parsed CICP fields
- ok: `false` if the chunk type, length, `matrix_coefficients`, or `video_full_range_flag` is invalid
*/
cicp :: proc(c: image.PNG_Chunk) -> (res: cICP, ok: bool) {
	if c.header.type != .cICP || len(c.data) != size_of(cICP) {
		return {}, false
	}
	parsed := (^cICP)(raw_data(c.data))^
	if parsed.matrix_coefficients != 0 || parsed.video_full_range_flag > 1 {
		return {}, false
	}
	return parsed, true
}

/*
Decodes a PNG Third Edition `mDCV` mastering-display color volume chunk

Inputs:
- c: An `mDCV` chunk

Returns:
- res: Chromaticities (divided by 50,000) and min/max luminances in cd/m^2 (divided by 10,000)
- ok: `false` if the chunk type or length is invalid
*/
mdcv :: proc(c: image.PNG_Chunk) -> (res: mDCV, ok: bool) {
	if c.header.type != .mDCV || len(c.data) != size_of(mDCV_Raw) {
		return {}, false
	}
	raw := (^mDCV_Raw)(raw_data(c.data))^
	res.r             = {f32(raw.r.x) / 50_000.0, f32(raw.r.y) / 50_000.0}
	res.g             = {f32(raw.g.x) / 50_000.0, f32(raw.g.y) / 50_000.0}
	res.b             = {f32(raw.b.x) / 50_000.0, f32(raw.b.y) / 50_000.0}
	res.w             = {f32(raw.w.x) / 50_000.0, f32(raw.w.y) / 50_000.0}
	res.max_luminance = f32(raw.max_luminance) / 10_000.0
	res.min_luminance = f32(raw.min_luminance) / 10_000.0
	return res, true
}

/*
Decodes a PNG Third Edition `cLLI` content light level information chunk

Inputs:
- c: A `cLLI` chunk

Returns:
- res: Max content and frame-average light levels in cd/m^2 (divided by 10,000)
- ok: `false` if the chunk type or length is invalid
*/
clli :: proc(c: image.PNG_Chunk) -> (res: cLLI, ok: bool) {
	if c.header.type != .cLLI || len(c.data) != size_of(cLLI_Raw) {
		return {}, false
	}
	raw := (^cLLI_Raw)(raw_data(c.data))^
	res.max_content_light_level       = f32(raw.max_content_light_level)       / 10_000.0
	res.max_frame_average_light_level = f32(raw.max_frame_average_light_level) / 10_000.0
	return res, true
}

/*
Resolves the effective color space and HDR metadata from `info.chunks`

Applies PNG Third Edition color-chunk precedence (`cICP` > `iCCP` > `sRGB` > `cHRM`+`gAMA`) and
extracts `mDCV` and `cLLI` when present.

*Allocates Using Provided Allocator*

Inputs:
- info: Parsed `PNG_Info` metadata from a loaded image
- allocator: Used if an `iCCP` chunk is selected (default: context.allocator)

Returns:
- res: Resolved color info, freed with `color_info_destroy`
- ok: `true` if any color-space or HDR metadata chunk was parsed
*/
color_info :: proc(info: ^image.PNG_Info, allocator := context.allocator) -> (res: Color_Info, ok: bool) {
	if info == nil {
		return {}, false
	}

	cicp_chunk: Maybe(image.PNG_Chunk)
	iccp_chunk: Maybe(image.PNG_Chunk)
	srgb_chunk: Maybe(image.PNG_Chunk)
	chrm_chunk: Maybe(image.PNG_Chunk)
	gama_chunk: Maybe(image.PNG_Chunk)

	for chunk in info.chunks {
		#partial switch chunk.header.type {
		case .cICP:
			if cicp_chunk == nil {
				cicp_chunk = chunk
			}
		case .iCCP:
			if iccp_chunk == nil {
				iccp_chunk = chunk
			}
		case .sRGB:
			if srgb_chunk == nil {
				srgb_chunk = chunk
			}
		case .cHRM:
			if chrm_chunk == nil {
				chrm_chunk = chunk
			}
		case .gAMA:
			if gama_chunk == nil {
				gama_chunk = chunk
			}
		case .mDCV:
			if res.mdcv == nil {
				if parsed, parsed_ok := mdcv(chunk); parsed_ok {
					res.mdcv = parsed
				}
			}
		case .cLLI:
			if res.clli == nil {
				if parsed, parsed_ok := clli(chunk); parsed_ok {
					res.clli = parsed
				}
			}
		}
	}

	if chunk, has := cicp_chunk.?; has {
		if parsed, parsed_ok := cicp(chunk); parsed_ok {
			res.space = parsed
		}
	}
	if res.space == nil {
		if chunk, has := iccp_chunk.?; has {
			if parsed, parsed_ok := iccp(chunk, allocator); parsed_ok {
				res.space = parsed
			}
		}
	}
	if res.space == nil {
		if chunk, has := srgb_chunk.?; has {
			if parsed, parsed_ok := srgb(chunk); parsed_ok {
				res.space = parsed
			}
		}
	}
	if res.space == nil {
		cg: Color_Chromaticity_Gamma
		if chunk, has := chrm_chunk.?; has {
			if parsed, parsed_ok := chrm(chunk); parsed_ok {
				cg.chrm = parsed
			}
		}
		if chunk, has := gama_chunk.?; has {
			if parsed, parsed_ok := gamma(chunk); parsed_ok {
				cg.gamma = parsed
			}
		}
		if cg.chrm != nil || cg.gamma != nil {
			res.space = cg
		}
	}

	return res, res.space != nil || res.mdcv != nil || res.clli != nil
}

/*
Frees any `iCCP` profile owned by a `Color_Info` returned by `color_info`

Inputs:
- ci: The `Color_Info` struct to destroy
- allocator: Allocator passed to `color_info` (default: context.allocator)
*/
color_info_destroy :: proc(ci: Color_Info, allocator := context.allocator) {
	if profile, ok := ci.space.(iCCP); ok {
		iccp_destroy(profile, allocator)
	}
}

/*
Frees `chunk.data` allocated by `make_*` or `copy_chunk`

Inputs:
- chunk: The chunk to destroy
- allocator: Allocator used to create `chunk` (default: context.allocator)
*/
chunk_destroy :: proc(chunk: Chunk, allocator := context.allocator) {
	delete(chunk.data, allocator)
}

/*
Frees `chunk.data` for every chunk in `chunks`

Does not free the `chunks` slice itself.

Inputs:
- chunks: Slice of chunks whose data buffers should be freed
- allocator: Allocator used to create the chunks (default: context.allocator)
*/
chunks_destroy :: proc(chunks: []Chunk, allocator := context.allocator) {
	for chunk in chunks {
		delete(chunk.data, allocator)
	}
}

/*
Builds a `Chunk` with a copied payload, length header, and computed CRC-32

*Allocates Using Provided Allocator*

Inputs:
- type: 4-byte ASCII-letter chunk type
- data: Raw payload bytes to copy
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `type` is not four ASCII letters, `.Invalid_Chunk_Length` if
  `len(data) > max(i32)`, an allocation error, or `nil`
*/
make_chunk :: proc(type: image.PNG_Chunk_Type, data: []u8, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if !is_valid_chunk_type(type) {
		return {}, compress.General_Error.Incompatible_Options
	}
	if len(data) > int(max(i32)) {
		return {}, .Invalid_Chunk_Length
	}
	buf := non_zero_make([]u8, len(data), allocator) or_return
	copy(buf, data)
	return finish_built_chunk(type, buf), nil
}

/*
Builds a `PLTE` palette chunk from 1..=256 RGB entries

*Allocates Using Provided Allocator*

Inputs:
- entries: Palette entries (`1..=256`)
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `PLTE` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `len(entries)` is 0 or above 256, an allocation error, or `nil`
*/
make_plte :: proc(entries: []PLTE_Entry, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if len(entries) == 0 || len(entries) > 256 {
		return {}, compress.General_Error.Incompatible_Options
	}
	return make_chunk(.PLTE, mem.slice_to_bytes(entries), allocator)
}

/*
Builds a `tRNS` transparency chunk for a palette, grayscale key, or RGB key
*/
make_trns :: proc{make_trns_palette, make_trns_gray, make_trns_rgb}

/*
Builds a `tRNS` chunk of per-entry alpha values for a paletted image

*Allocates Using Provided Allocator*

Inputs:
- alphas: Alpha values (`1..=256`); omitted trailing palette entries default to 255
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `tRNS` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `len(alphas)` is 0 or above 256, an allocation error, or `nil`
*/
make_trns_palette :: proc(alphas: []u8, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if len(alphas) == 0 || len(alphas) > 256 {
		return {}, compress.General_Error.Incompatible_Options
	}
	return make_chunk(.tRNS, alphas, allocator)
}

/*
Builds a `tRNS` chunk holding a single transparent greyscale sample key

*Allocates Using Provided Allocator*

Inputs:
- gray: Unscaled transparent greyscale sample value for the target bit depth
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `tRNS` chunk, freed with `chunk_destroy`
- err: An allocation error or `nil`
*/
make_trns_gray :: proc(gray: u16, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	return make_fixed_chunk(.tRNS, u16be(gray), allocator)
}

/*
Builds a `tRNS` chunk holding a single transparent RGB sample key

*Allocates Using Provided Allocator*

Inputs:
- rgb: Transparent RGB sample values (`0..=255` for 8-bit, `0..=65535` for 16-bit)
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `tRNS` chunk, freed with `chunk_destroy`
- err: An allocation error or `nil`
*/
make_trns_rgb :: proc(rgb: [3]u16, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	raw := [3]u16be{u16be(rgb[0]), u16be(rgb[1]), u16be(rgb[2])}
	return make_fixed_chunk(.tRNS, raw, allocator)
}

/*
Builds a `bKGD` background-color chunk for a palette index, grayscale sample, or RGB sample
*/
make_bkgd :: proc{make_bkgd_palette, make_bkgd_gray, make_bkgd_rgb}

/*
Builds a `bKGD` chunk referencing a palette index

*Allocates Using Provided Allocator*

Inputs:
- index: Palette index to use as the background color
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `bKGD` chunk, freed with `chunk_destroy`
- err: An allocation error or `nil`
*/
make_bkgd_palette :: proc(index: u8, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	return make_fixed_chunk(.bKGD, index, allocator)
}

/*
Builds a `bKGD` chunk holding a greyscale background sample

*Allocates Using Provided Allocator*

Inputs:
- gray: Unscaled greyscale background sample for the target bit depth
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `bKGD` chunk, freed with `chunk_destroy`
- err: An allocation error or `nil`
*/
make_bkgd_gray :: proc(gray: u16, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	return make_fixed_chunk(.bKGD, u16be(gray), allocator)
}

/*
Builds a `bKGD` chunk holding an RGB background sample

*Allocates Using Provided Allocator*

Inputs:
- rgb: Background RGB sample values (`0..=255` for 8-bit, `0..=65535` for 16-bit)
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `bKGD` chunk, freed with `chunk_destroy`
- err: An allocation error or `nil`
*/
make_bkgd_rgb :: proc(rgb: [3]u16, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	raw := [3]u16be{u16be(rgb[0]), u16be(rgb[1]), u16be(rgb[2])}
	return make_fixed_chunk(.bKGD, raw, allocator)
}

/*
Builds an `sBIT` significant-bits chunk

*Allocates Using Provided Allocator*

Inputs:
- bits: Per-channel significant bit counts (`1..=4` entries, each `1..=16`)
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `sBIT` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if length or bit counts are out of range, an allocation error, or `nil`
*/
make_sbit :: proc(bits: []u8, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if len(bits) < 1 || len(bits) > 4 {
		return {}, compress.General_Error.Incompatible_Options
	}
	for b in bits {
		if b < 1 || b > 16 {
			return {}, compress.General_Error.Incompatible_Options
		}
	}
	return make_chunk(.sBIT, bits, allocator)
}

/*
Builds a `gAMA` chunk from a floating-point gamma value, scaled by 100,000

*Allocates Using Provided Allocator*

Inputs:
- value: Finite positive gamma value whose rounded `value * 100_000` fits in `1..=max(u32)`
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `gAMA` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `value` is non-finite or out of range, an allocation error, or `nil`
*/
make_gamma :: proc(value: f32, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	scaled, ok := scale_f32_to_u32be(value, 100_000.0, allow_zero = false)
	if !ok {
		return {}, compress.General_Error.Incompatible_Options
	}
	return make_fixed_chunk(.gAMA, gAMA{gamma_100k = scaled}, allocator)
}

/*
Builds a `cHRM` primary-chromaticities chunk, scaling coordinates by 100,000

*Allocates Using Provided Allocator*

Inputs:
- value: White-point and RGB CIE 1931 coordinates (finite and non-negative)
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `cHRM` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if any coordinate is non-finite or out of range, an allocation error,
  or `nil`
*/
make_chrm :: proc(value: cHRM, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	raw: cHRM_Raw
	ok:  bool
	if raw.w.x, ok = scale_f32_to_u32be(value.w.x, 100_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.w.y, ok = scale_f32_to_u32be(value.w.y, 100_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.r.x, ok = scale_f32_to_u32be(value.r.x, 100_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.r.y, ok = scale_f32_to_u32be(value.r.y, 100_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.g.x, ok = scale_f32_to_u32be(value.g.x, 100_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.g.y, ok = scale_f32_to_u32be(value.g.y, 100_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.b.x, ok = scale_f32_to_u32be(value.b.x, 100_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.b.y, ok = scale_f32_to_u32be(value.b.y, 100_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	return make_fixed_chunk(.cHRM, raw, allocator)
}

/*
Builds an `sRGB` chunk for a standard sRGB rendering intent

*Allocates Using Provided Allocator*

Inputs:
- intent: Rendering intent enum value
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `sRGB` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `intent` is out of range, an allocation error, or `nil`
*/
make_srgb :: proc(intent: sRGB_Rendering_Intent, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if intent > max(sRGB_Rendering_Intent) {
		return {}, compress.General_Error.Incompatible_Options
	}
	return make_fixed_chunk(.sRGB, sRGB{intent = intent}, allocator)
}

/*
Builds an `iCCP` chunk, zlib-compressing `profile`

*Allocates Using Provided Allocator*

Inputs:
- name: PNG keyword (1..=79 printable Latin-1 bytes, no leading, trailing, or consecutive spaces)
- profile: Non-empty uncompressed ICC profile bytes
- level: Deflate compression level (default: DEFAULT_LEVEL)
- allocator: For temporary compression buffers and `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `iCCP` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `name` is invalid or `profile` is empty, `.Invalid_Chunk_Length`,
  a deflate error, an allocation error, or `nil`
*/
make_iccp :: proc(name: string, profile: []u8, level := DEFAULT_LEVEL, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if !is_valid_png_keyword(name) || len(profile) == 0 {
		return {}, compress.General_Error.Incompatible_Options
	}
	compressed: [dynamic]u8
	defer delete(compressed)
	if comp_err := deflate.compress_zlib(&compressed, profile, level, allocator = allocator); comp_err != nil {
		return {}, unwrap_compress_error(comp_err)
	}

	total_len := u64(len(name)) + 2 + u64(len(compressed))
	if total_len > u64(max(i32)) {
		return {}, .Invalid_Chunk_Length
	}
	buf := non_zero_make([]u8, int(total_len), allocator) or_return
	copy(buf, name)
	buf[len(name)]     = 0
	buf[len(name) + 1] = 0
	copy(buf[len(name) + 2:], compressed[:])
	return finish_built_chunk(.iCCP, buf), nil
}

/*
Builds a PNG Third Edition `cICP` coding-independent code points chunk

*Allocates Using Provided Allocator*

Inputs:
- value: CICP values (`matrix_coefficients` must be 0 and `video_full_range_flag` must be 0 or 1)
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `cICP` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `value` violates PNG constraints, an allocation error, or `nil`
*/
make_cicp :: proc(value: cICP, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if value.matrix_coefficients != 0 || value.video_full_range_flag > 1 {
		return {}, compress.General_Error.Incompatible_Options
	}
	return make_fixed_chunk(.cICP, value, allocator)
}

/*
Builds a PNG Third Edition `mDCV` mastering-display color volume chunk

Scales chromaticities by 50,000 (`u16be`) and luminances by 10,000 (`u32be`).

*Allocates Using Provided Allocator*

Inputs:
- value: Display primaries, white point, and min/max luminance in cd/m^2
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `mDCV` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if any field is non-finite or out of range, an allocation error, or `nil`
*/
make_mdcv :: proc(value: mDCV, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	raw: mDCV_Raw
	ok:  bool
	if raw.r.x, ok = scale_f32_to_u16be(value.r.x, 50_000.0); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.r.y, ok = scale_f32_to_u16be(value.r.y, 50_000.0); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.g.x, ok = scale_f32_to_u16be(value.g.x, 50_000.0); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.g.y, ok = scale_f32_to_u16be(value.g.y, 50_000.0); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.b.x, ok = scale_f32_to_u16be(value.b.x, 50_000.0); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.b.y, ok = scale_f32_to_u16be(value.b.y, 50_000.0); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.w.x, ok = scale_f32_to_u16be(value.w.x, 50_000.0); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.w.y, ok = scale_f32_to_u16be(value.w.y, 50_000.0); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.max_luminance, ok = scale_f32_to_u32be(value.max_luminance, 10_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.min_luminance, ok = scale_f32_to_u32be(value.min_luminance, 10_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	return make_fixed_chunk(.mDCV, raw, allocator)
}

/*
Builds a PNG Third Edition `cLLI` content light level information chunk

Scales light levels in cd/m^2 by 10,000 (`u32be`).

*Allocates Using Provided Allocator*

Inputs:
- value: Maximum content and frame-average light levels (finite and non-negative)
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `cLLI` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if any field is non-finite or out of range, an allocation error, or `nil`
*/
make_clli :: proc(value: cLLI, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	raw: cLLI_Raw
	ok:  bool
	if raw.max_content_light_level,       ok = scale_f32_to_u32be(value.max_content_light_level,       10_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	if raw.max_frame_average_light_level, ok = scale_f32_to_u32be(value.max_frame_average_light_level, 10_000.0, true); !ok { return {}, compress.General_Error.Incompatible_Options }
	return make_fixed_chunk(.cLLI, raw, allocator)
}

/*
Builds a `pHYs` physical pixel dimensions chunk

*Allocates Using Provided Allocator*

Inputs:
- value: Pixels per unit and unit specifier (`.Unknown` or `.Meter`)
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `pHYs` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `value.unit` is unknown, an allocation error, or `nil`
*/
make_phys :: proc(value: pHYs, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if value.unit > .Meter {
		return {}, compress.General_Error.Incompatible_Options
	}
	return make_fixed_chunk(.pHYs, value, allocator)
}

/*
Builds a `tIME` modification-time chunk from a `tIME` struct or `core:time.Time`
*/
make_time :: proc{make_time_raw, make_time_core}

/*
Builds a `tIME` chunk from raw UTC calendar fields

*Allocates Using Provided Allocator*

Inputs:
- value: UTC timestamp (`month` 1..=12, `day` 1..=31, `hour` 0..=23, `minute` 0..=59, `second` 0..=60)
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `tIME` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if any field is out of range, an allocation error, or `nil`
*/
make_time_raw :: proc(value: tIME, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if value.month < 1 || value.month > 12 || value.day < 1 || value.day > 31 || value.hour > 23 || value.minute > 59 || value.second > 60 {
		return {}, compress.General_Error.Incompatible_Options
	}
	return make_fixed_chunk(.tIME, value, allocator)
}

/*
Builds a `tIME` chunk from a UTC `core:time.Time`

*Allocates Using Provided Allocator*

Inputs:
- value: Timestamp whose UTC year fits in `0..=65535`
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `tIME` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if the year is out of range, an allocation error, or `nil`
*/
make_time_core :: proc(value: coretime.Time, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	year, month, day    := coretime.date(value)
	hour, minute, second := coretime.clock(value)
	if year < 0 || year > int(max(u16)) {
		return {}, compress.General_Error.Incompatible_Options
	}
	raw := tIME{
		year   = u16be(year),
		month  = u8(month),
		day    = u8(day),
		hour   = u8(hour),
		minute = u8(minute),
		second = u8(second),
	}
	return make_time_raw(raw, allocator)
}

/*
Builds an `eXIf` chunk from raw Exif bytes, validating the byte-order header (`MM` or `II`)

*Allocates Using Provided Allocator*

Inputs:
- data: Exif payload beginning with `MM\x00\x2A` or `II\x2A\x00`
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `eXIf` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if the header is missing or invalid, `.Invalid_Chunk_Length`,
  an allocation error, or `nil`
*/
make_exif :: proc(data: []u8, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if len(data) < 4 {
		return {}, compress.General_Error.Incompatible_Options
	}
	valid_be := data[0] == 'M' && data[1] == 'M' && data[2] == 0  && data[3] == 42
	valid_le := data[0] == 'I' && data[1] == 'I' && data[2] == 42 && data[3] == 0
	if !valid_be && !valid_le {
		return {}, compress.General_Error.Incompatible_Options
	}
	return make_chunk(.eXIf, data, allocator)
}

/*
Builds an uncompressed Latin-1 `tEXt` chunk

*Allocates Using Provided Allocator*

Inputs:
- keyword: PNG keyword (1..=79 printable Latin-1 bytes, no leading, trailing, or consecutive spaces)
- value: Text string containing no NUL bytes
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `tEXt` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `keyword` is invalid or `value` contains NUL,
  `.Invalid_Chunk_Length`, an allocation error, or `nil`
*/
make_text :: proc(keyword, value: string, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if !is_valid_png_keyword(keyword) || strings.index_byte(value, 0) != -1 {
		return {}, compress.General_Error.Incompatible_Options
	}
	total_len := u64(len(keyword)) + 1 + u64(len(value))
	if total_len > u64(max(i32)) {
		return {}, .Invalid_Chunk_Length
	}
	buf := non_zero_make([]u8, int(total_len), allocator) or_return
	copy(buf, keyword)
	buf[len(keyword)] = 0
	copy(buf[len(keyword) + 1:], value)
	return finish_built_chunk(.tEXt, buf), nil
}

/*
Builds a zlib-compressed Latin-1 `zTXt` chunk

*Allocates Using Provided Allocator*

Inputs:
- keyword: PNG keyword (1..=79 printable Latin-1 bytes, no leading, trailing, or consecutive spaces)
- value: Text string to compress (must contain no NUL bytes)
- level: Deflate compression level (default: DEFAULT_LEVEL)
- allocator: For temporary compression buffers and `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `zTXt` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `keyword` is invalid or `value` contains NUL,
  `.Invalid_Chunk_Length`, a deflate error, an allocation error, or `nil`
*/
make_ztxt :: proc(keyword, value: string, level := DEFAULT_LEVEL, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if !is_valid_png_keyword(keyword) || strings.index_byte(value, 0) != -1 {
		return {}, compress.General_Error.Incompatible_Options
	}
	compressed: [dynamic]u8
	defer delete(compressed)
	if comp_err := deflate.compress_zlib(&compressed, transmute([]u8)value, level, allocator = allocator); comp_err != nil {
		return {}, unwrap_compress_error(comp_err)
	}

	total_len := u64(len(keyword)) + 2 + u64(len(compressed))
	if total_len > u64(max(i32)) {
		return {}, .Invalid_Chunk_Length
	}
	buf := non_zero_make([]u8, int(total_len), allocator) or_return
	copy(buf, keyword)
	buf[len(keyword)]     = 0
	buf[len(keyword) + 1] = 0
	copy(buf[len(keyword) + 2:], compressed[:])
	return finish_built_chunk(.zTXt, buf), nil
}

/*
Builds an international UTF-8 `iTXt` chunk, optionally zlib-compressing `value.text`

*Allocates Using Provided Allocator*

Inputs:
- value: Keyword (valid PNG keyword), optional language tag, optional localized keyword, and UTF-8
  text; none may contain NUL bytes
- compressed: Zlib-compress `value.text` when true (default: false)
- level: Deflate compression level when `compressed` is true (default: DEFAULT_LEVEL)
- allocator: For temporary compression buffers and `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `iTXt` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `keyword` is invalid or any field contains NUL,
  `.Invalid_Chunk_Length`, a deflate error, an allocation error, or `nil`
*/
make_itxt :: proc(value: Text, compressed := false, level := DEFAULT_LEVEL, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if !is_valid_png_keyword(value.keyword) ||
	   strings.index_byte(value.language, 0) != -1 ||
	   strings.index_byte(value.keyword_localized, 0) != -1 ||
	   strings.index_byte(value.text, 0) != -1 {
		return {}, compress.General_Error.Incompatible_Options
	}

	zbuf: [dynamic]u8
	defer delete(zbuf)
	payload := transmute([]u8)value.text
	if compressed {
		if comp_err := deflate.compress_zlib(&zbuf, payload, level, allocator = allocator); comp_err != nil {
			return {}, unwrap_compress_error(comp_err)
		}
		payload = zbuf[:]
	}

	total_len := u64(len(value.keyword)) + 1 + 2 + u64(len(value.language)) + 1 + u64(len(value.keyword_localized)) + 1 + u64(len(payload))
	if total_len > u64(max(i32)) {
		return {}, .Invalid_Chunk_Length
	}
	buf    := non_zero_make([]u8, int(total_len), allocator) or_return
	offset := 0

	copy(buf[offset:], value.keyword)
	offset += len(value.keyword)
	buf[offset]     = 0
	buf[offset + 1] = 1 if compressed else 0
	buf[offset + 2] = 0
	offset += 3

	copy(buf[offset:], value.language)
	offset += len(value.language)
	buf[offset] = 0
	offset += 1

	copy(buf[offset:], value.keyword_localized)
	offset += len(value.keyword_localized)
	buf[offset] = 0
	offset += 1

	copy(buf[offset:], payload)
	return finish_built_chunk(.iTXt, buf), nil
}

/*
Builds an `hIST` palette-histogram chunk from 1..=256 entry frequencies

*Allocates Using Provided Allocator*

Inputs:
- entries: Per-palette-entry frequencies (`1..=256`), encoded as `u16be`
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `hIST` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if `len(entries)` is 0 or above 256, an allocation error, or `nil`
*/
make_hist :: proc(entries: []u16, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if len(entries) == 0 || len(entries) > 256 {
		return {}, compress.General_Error.Incompatible_Options
	}
	buf := non_zero_make([]u8, len(entries) * size_of(u16be), allocator) or_return
	out := mem.slice_data_cast([]u16be, buf)
	for entry, i in entries {
		out[i] = u16be(entry)
	}
	return finish_built_chunk(.hIST, buf), nil
}

/*
Builds an `sPLT` suggested-palette chunk

*Allocates Using Provided Allocator*

Inputs:
- value: Palette name (valid PNG keyword), `depth` (8 or 16), and matching non-empty `entries` slice;
  if `value.used` is non-zero it must equal `len(entries)`
- allocator: For `chunk.data` (default: context.allocator)

Returns:
- chunk: Ready-to-save `sPLT` chunk, freed with `chunk_destroy`
- err: `.Incompatible_Options` if name, depth, entries, or count are invalid,
  `.Invalid_Chunk_Length`, an allocation error, or `nil`
*/
make_splt :: proc(value: sPLT, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	if !is_valid_png_keyword(value.name) {
		return {}, compress.General_Error.Incompatible_Options
	}
	entry_bytes: []u8
	count:       int
	switch entries in value.entries {
	case []sPLT_Entry_8:
		if value.depth != 8 {
			return {}, compress.General_Error.Incompatible_Options
		}
		count       = len(entries)
		entry_bytes = mem.slice_to_bytes(entries)
	case []sPLT_Entry_16:
		if value.depth != 16 {
			return {}, compress.General_Error.Incompatible_Options
		}
		count       = len(entries)
		entry_bytes = mem.slice_to_bytes(entries)
	case:
		return {}, compress.General_Error.Incompatible_Options
	}
	if count == 0 || count > int(max(u16)) || (value.used != 0 && int(value.used) != count) {
		return {}, compress.General_Error.Incompatible_Options
	}

	total_len := u64(len(value.name)) + 2 + u64(len(entry_bytes))
	if total_len > u64(max(i32)) {
		return {}, .Invalid_Chunk_Length
	}
	buf := non_zero_make([]u8, int(total_len), allocator) or_return
	copy(buf, value.name)
	buf[len(value.name)]     = 0
	buf[len(value.name) + 1] = value.depth
	copy(buf[len(value.name) + 2:], entry_bytes)
	return finish_built_chunk(.sPLT, buf), nil
}

/*
	General helper functions
*/

// Computes the byte size of an image buffer; alias of `image.compute_buffer_size`
compute_buffer_size :: image.compute_buffer_size

@(private)
finish_built_chunk :: proc(type: image.PNG_Chunk_Type, data: []u8) -> Chunk {
	type_bytes := transmute([4]u8)type
	crc        := hash.crc32(type_bytes[:])
	crc         = hash.crc32(data, crc)
	return Chunk{
		header = {
			length = u32be(len(data)),
			type   = type,
		},
		data = data,
		crc  = u32be(crc),
	}
}

@(private)
make_fixed_chunk :: proc(type: image.PNG_Chunk_Type, value: $T, allocator := context.allocator) -> (chunk: Chunk, err: Error) {
	v := value
	return make_chunk(type, mem.ptr_to_bytes(&v), allocator)
}

@(private)
is_valid_png_keyword :: proc(keyword: string) -> bool {
	if len(keyword) < 1 || len(keyword) > 79 {
		return false
	}
	if keyword[0] == ' ' || keyword[len(keyword) - 1] == ' ' {
		return false
	}
	prev_space := false
	for b in transmute([]u8)keyword {
		if !((b >= 0x20 && b <= 0x7E) || b >= 0xA1) {
			return false
		}
		if b == ' ' && prev_space {
			return false
		}
		prev_space = b == ' '
	}
	return true
}

@(private)
scale_f32_to_u32be :: proc(v: f32, scale: f64, allow_zero: bool) -> (res: u32be, ok: bool) {
	if math.is_nan(v) || math.is_inf(v) {
		return 0, false
	}
	if allow_zero {
		if v < 0 {
			return 0, false
		}
	} else if v <= 0 {
		return 0, false
	}
	scaled := math.round(f64(v) * scale)
	if (!allow_zero && scaled < 1.0) || scaled > f64(max(u32)) {
		return 0, false
	}
	return u32be(u32(scaled)), true
}

@(private)
scale_f32_to_u16be :: proc(v: f32, scale: f64) -> (res: u16be, ok: bool) {
	if math.is_nan(v) || math.is_inf(v) || v < 0 {
		return 0, false
	}
	scaled := math.round(f64(v) * scale)
	if scaled > f64(max(u16)) {
		return 0, false
	}
	return u16be(u16(scaled)), true
}
