package png

/*
	Copyright 2021-2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's BSD-2 license.

	List of contributors:
		Jeroen van Rijn: Initial implementation.
		Ginger Bill:     Cosmetic changes.

	These are a few useful utility functions to work with PNG images.
*/

import "core:image"
import "core:compress/deflate"
import coretime "core:time"
import "core:strings"
import "core:bytes"
import "core:mem"
import "base:runtime"

/*
	Cleanup of image-specific data.
	There are other helpers for cleanup of PNG-specific data.
	Those are named *_destroy, where * is the name of the helper.
*/

destroy :: proc(img: ^Image) {
	if img == nil {
		/*
			Nothing to do.
			Load must've returned with an error.
		*/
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

/*
	Chunk helpers
*/

gamma :: proc(c: image.PNG_Chunk) -> (res: f32, ok: bool) {
	if c.header.type != .gAMA || len(c.data) != size_of(gAMA) {
		return {}, false
	}
	gama := (^gAMA)(raw_data(c.data))^
	return f32(gama.gamma_100k) / 100_000.0, true
}

INCHES_PER_METER :: 1000.0 / 25.4

phys :: proc(c: image.PNG_Chunk) -> (res: pHYs, ok: bool) {
	if c.header.type != .pHYs || len(c.data) != size_of(pHYs) {
		return {}, false
	}

	return (^pHYs)(raw_data(c.data))^, true 
}

phys_to_dpi :: proc(p: pHYs) -> (x_dpi, y_dpi: f32) {
	return f32(p.ppu_x) / INCHES_PER_METER, f32(p.ppu_y) / INCHES_PER_METER
}

time :: proc(c: image.PNG_Chunk) -> (res: tIME, ok: bool) {
	if c.header.type != .tIME || len(c.data) != size_of(tIME) {
		return {}, false
	}

	return (^tIME)(raw_data(c.data))^, true
}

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

text_destroy :: proc(text: Text) {
	delete(text.keyword)
	delete(text.keyword_localized)
	delete(text.language)
	delete(text.text)
}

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

iccp_destroy :: proc(i: iCCP, allocator := context.allocator) {
	delete(i.name, allocator)
	delete(i.profile, allocator)
}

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

splt_destroy :: proc(s: sPLT, allocator := context.allocator) {
	delete(s.name, allocator)
}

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

clli :: proc(c: image.PNG_Chunk) -> (res: cLLI, ok: bool) {
	if c.header.type != .cLLI || len(c.data) != size_of(cLLI_Raw) {
		return {}, false
	}
	raw := (^cLLI_Raw)(raw_data(c.data))^
	res.max_content_light_level       = f32(raw.max_content_light_level)       / 10_000.0
	res.max_frame_average_light_level = f32(raw.max_frame_average_light_level) / 10_000.0
	return res, true
}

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

color_info_destroy :: proc(ci: Color_Info, allocator := context.allocator) {
	if profile, ok := ci.space.(iCCP); ok {
		iccp_destroy(profile, allocator)
	}
}

/*
	General helper functions
*/

compute_buffer_size :: image.compute_buffer_size
