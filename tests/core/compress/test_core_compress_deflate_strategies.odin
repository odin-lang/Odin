package test_core_compress

import "core:bytes"
import "core:compress"
import "core:compress/deflate"
import "core:testing"

@(private="file")
strategy_roundtrip_one :: proc(t: ^testing.T, name: string, input: []u8, format: deflate.Format, level: deflate.Deflate_Level, strategy: deflate.Strategy) {
	packed: [dynamic]u8
	defer delete(packed)

	err: compress.Error
	bound: int
	switch format {
	case .Raw:
		bound = deflate.compress_raw_bound(len(input))
		err   = deflate.compress_raw(&packed, input, level, strategy = strategy)
	case .Zlib:
		bound = deflate.compress_zlib_bound(len(input))
		err   = deflate.compress_zlib(&packed, input, level, strategy = strategy)
	case .Gzip:
		bound = deflate.compress_gzip_bound(len(input))
		err   = deflate.compress_gzip(&packed, input, level, strategy = strategy)
	case .Raw64:
		bound = deflate.compress_raw64_bound(len(input))
		err   = deflate.compress_raw64(&packed, input, level, strategy = strategy)
	}
	if !testing.expectf(t, err == nil, "%s %v %v %v: compress failed with %v", name, format, level, strategy, err) {
		return
	}
	testing.expectf(t, len(packed) <= bound, "%s %v %v %v: len %v > bound %v", name, format, level, strategy, len(packed), bound)

	decoded: [dynamic]u8
	defer delete(decoded)
	switch format {
	case .Raw:   err = deflate.decompress_raw(&decoded, packed[:])
	case .Zlib:  err = deflate.decompress_zlib(&decoded, packed[:])
	case .Gzip:  err = deflate.decompress_gzip(&decoded, packed[:])
	case .Raw64: err = deflate.decompress_raw64(&decoded, packed[:])
	}
	if testing.expectf(t, err == nil, "%s %v %v %v: decompress failed with %v", name, format, level, strategy, err) {
		testing.expectf(t, bytes.equal(decoded[:], input), "%s %v %v %v: roundtrip mismatch", name, format, level, strategy)
	}
}

@(test)
deflate_strategies_roundtrip_matrix :: proc(t: ^testing.T) {
	rle_long := make([]u8, 70_000)
	defer delete(rle_long)
	for i in 0..<len(rle_long) {
		rle_long[i] = 'A' if i < 66_000 else 'B'
	}

	filtered_data := make([]u8, 16_384)
	defer delete(filtered_data)
	seed := u32(0x1234_5678)
	for &b, i in filtered_data {
		seed = seed * 1664525 + 1013904223
		v := (seed >> 24) & 0x0F
		b = u8(v) if (i & 3) != 0 else 0
	}

	random_data := make([]u8, 4096)
	defer delete(random_data)
	for &b in random_data {
		seed = seed * 1664525 + 1013904223
		b = u8(seed >> 24)
	}

	multi_block := make([]u8, 140_000)
	defer delete(multi_block)
	for i in 0..<len(multi_block) {
		if (i / 1024) % 3 == 0 {
			multi_block[i] = u8('X' + (i / 400) % 4)
		} else {
			multi_block[i] = u8((i * 13 + (i >> 5)) & 0x3F)
		}
	}

	Input_Case :: struct {
		name: string,
		data: []u8,
	}
	inputs := []Input_Case{
		{"empty",    nil},
		{"1B",       []u8{42}},
		{"3B-run",   []u8{'A', 'A', 'A'}},
		{"4B-run",   []u8{'A', 'A', 'A', 'A'}},
		{"6B-match", []u8{'a', 'b', 'c', 'd', 'e', 'f', 'a', 'b', 'c', 'd', 'e', 'f'}},
		{"rle-long", rle_long},
		{"filtered", filtered_data},
		{"random",   random_data},
		{"multi",    multi_block},
	}

	levels := []deflate.Deflate_Level{.Stored, .Level_1, .Level_5, .Level_6, .Level_9, .Level_10}
	for inp in inputs {
		for format in deflate.Format {
			for level in levels {
				for strategy in deflate.Strategy {
					if len(inp.data) > 20_000 && (level == .Level_5 || level == .Level_9) {
						continue
					}
					strategy_roundtrip_one(t, inp.name, inp.data, format, level, strategy)
				}
			}
		}
	}
}

@(test)
deflate_strategies_writer_and_slice :: proc(t: ^testing.T) {
	data := make([]u8, 80_000)
	defer delete(data)
	for i in 0..<len(data) {
		if i % 200 < 50 {
			data[i] = u8('Z')
		} else {
			data[i] = u8((i * 7) & 0x1F)
		}
	}

	s   := new(deflate.Deflate)
	s64 := new(deflate.Deflate64)
	defer free(s)
	defer free(s64)

	for strategy in deflate.Strategy {
		for format in deflate.Format {
			sink: bytes.Buffer
			defer bytes.buffer_destroy(&sink)

			dw: deflate.Writer
			err := deflate.writer_init(&dw, bytes.buffer_to_stream(&sink), format, .Level_6, strategy = strategy)
			defer deflate.writer_destroy(&dw)
			if !testing.expectf(t, err == nil, "writer_init %v %v: %v", format, strategy, err) {
				continue
			}

			pos := 0
			for pos < len(data) {
				chunk := min(17_777, len(data) - pos)
				n, w_err := deflate.writer_write(&dw, data[pos:][:chunk])
				testing.expectf(t, w_err == nil && n == chunk, "writer_write %v %v: %v", format, strategy, w_err)
				pos += chunk
				if pos == 17_777 {
					testing.expect_value(t, deflate.writer_flush(&dw), nil)
				}
			}
			testing.expect_value(t, deflate.writer_finish(&dw), nil)

			decoded: [dynamic]u8
			defer delete(decoded)
			packed := bytes.buffer_to_bytes(&sink)
			switch format {
			case .Raw:   err = deflate.decompress_raw(&decoded, packed)
			case .Zlib:  err = deflate.decompress_zlib(&decoded, packed)
			case .Gzip:  err = deflate.decompress_gzip(&decoded, packed)
			case .Raw64: err = deflate.decompress_raw64(&decoded, packed)
			}
			testing.expectf(t, err == nil && bytes.equal(decoded[:], data), "writer roundtrip %v %v: err=%v", format, strategy, err)
		}

		ref: [dynamic]u8
		defer delete(ref)
		testing.expect_value(t, deflate.compress_raw(&ref, data[:1024], .Level_6, strategy = strategy), nil)

		exact := make([]u8, len(ref))
		defer delete(exact)
		written, slice_err := deflate.compress_raw(s, exact, data[:1024], .Level_6, strategy = strategy)
		testing.expectf(t, slice_err == nil && written == len(ref) && bytes.equal(exact[:written], ref[:]), "exact slice %v: err=%v", strategy, slice_err)

		if len(ref) > 1 {
			_, short_err := deflate.compress_raw(s, exact[:len(ref) - 1], data[:1024], .Level_6, strategy = strategy)
			testing.expect_value(t, short_err, compress.Error(compress.General_Error.Output_Too_Short))
		}

		ref64: [dynamic]u8
		defer delete(ref64)
		testing.expect_value(t, deflate.compress_raw64(&ref64, data[:1024], .Level_6, strategy = strategy), nil)
		exact64 := make([]u8, len(ref64))
		defer delete(exact64)
		w64, s64_err := deflate.compress_raw64(s64, exact64, data[:1024], .Level_6, strategy = strategy)
		testing.expectf(t, s64_err == nil && w64 == len(ref64) && bytes.equal(exact64[:w64], ref64[:]), "exact slice64 %v: err=%v", strategy, s64_err)
	}
}

@(test)
deflate_strategies_behavior :: proc(t: ^testing.T) {
	runs := make([]u8, 10_000)
	defer delete(runs)
	for &b in runs {
		b = 'A'
	}

	pairs := make([]u8, 10_000)
	defer delete(pairs)
	for &b, i in pairs {
		b = 'A' if (i & 1) == 0 else 'B'
	}

	def_runs, huff_runs, rle_runs, fix_runs: [dynamic]u8
	def_pairs, rle_pairs: [dynamic]u8
	defer {
		delete(def_runs)
		delete(huff_runs)
		delete(rle_runs)
		delete(fix_runs)
		delete(def_pairs)
		delete(rle_pairs)
	}

	testing.expect_value(t, deflate.compress_raw(&def_runs,  runs, .Level_6, strategy = .Default),      nil)
	testing.expect_value(t, deflate.compress_raw(&huff_runs, runs, .Level_6, strategy = .Huffman_Only), nil)
	testing.expect_value(t, deflate.compress_raw(&rle_runs,  runs, .Level_6, strategy = .RLE),          nil)
	testing.expect_value(t, deflate.compress_raw(&fix_runs,  runs, .Level_6, strategy = .Fixed),        nil)
	testing.expect_value(t, deflate.compress_raw(&def_pairs, pairs, .Level_6, strategy = .Default),     nil)
	testing.expect_value(t, deflate.compress_raw(&rle_pairs, pairs, .Level_6, strategy = .RLE),         nil)

	testing.expectf(t, len(rle_runs) < 100, "RLE on 10k run was %v bytes", len(rle_runs))
	testing.expectf(t, len(huff_runs) > 1000 && len(huff_runs) < 2000, "Huffman_Only on 10k run was %v bytes", len(huff_runs))
	testing.expectf(t, len(def_pairs) < 100, "Default on 10k AB pairs was %v bytes", len(def_pairs))
	testing.expectf(t, len(rle_pairs) > 1000, "RLE on 10k AB pairs was %v bytes, expected no dist-2 matches", len(rle_pairs))

	testing.expect_value(t, (fix_runs[0] >> 1) & 3, u8(1))

	fix_l10: [dynamic]u8
	defer delete(fix_l10)
	testing.expect_value(t, deflate.compress_raw(&fix_l10, runs, .Level_10, strategy = .Fixed), nil)
	testing.expect_value(t, (fix_l10[0] >> 1) & 3, u8(1))

	for strategy in deflate.Strategy {
		stored: [dynamic]u8
		defer delete(stored)
		testing.expect_value(t, deflate.compress_raw(&stored, runs[:64], .Stored, strategy = strategy), nil)
		testing.expect_value(t, (stored[0] >> 1) & 3, u8(0))
	}

	short_match_data: [dynamic]u8
	defer delete(short_match_data)
	for i in 0..<200 {
		append(&short_match_data, 10, 20, 30, 40, u8(i + 50))
	}
	def_sm, filt_sm, huff_sm: [dynamic]u8
	defer {
		delete(def_sm)
		delete(filt_sm)
		delete(huff_sm)
	}
	testing.expect_value(t, deflate.compress_raw(&def_sm,  short_match_data[:], .Level_6, strategy = .Default),      nil)
	testing.expect_value(t, deflate.compress_raw(&filt_sm, short_match_data[:], .Level_6, strategy = .Filtered),     nil)
	testing.expect_value(t, deflate.compress_raw(&huff_sm, short_match_data[:], .Level_6, strategy = .Huffman_Only), nil)
	testing.expectf(t, bytes.equal(filt_sm[:], huff_sm[:]), "Filtered should reject 4-byte matches (matching Huffman_Only)")
	testing.expectf(t, len(def_sm) < len(filt_sm), "Default (%v B) should take 4-byte matches rejected by Filtered (%v B)", len(def_sm), len(filt_sm))

	long_match_data: [dynamic]u8
	defer delete(long_match_data)
	for i in 0..<200 {
		append(&long_match_data, 10, 20, 30, 40, 50, 60, u8(i + 70))
	}
	filt_lm, huff_lm: [dynamic]u8
	defer {
		delete(filt_lm)
		delete(huff_lm)
	}
	testing.expect_value(t, deflate.compress_raw(&filt_lm, long_match_data[:], .Level_6, strategy = .Filtered),     nil)
	testing.expect_value(t, deflate.compress_raw(&huff_lm, long_match_data[:], .Level_6, strategy = .Huffman_Only), nil)
	testing.expectf(t, len(filt_lm) < len(huff_lm), "Filtered (%v B) should accept 6-byte matches vs Huffman_Only (%v B)", len(filt_lm), len(huff_lm))

	def_implicit: [dynamic]u8
	defer delete(def_implicit)
	testing.expect_value(t, deflate.compress_raw(&def_implicit, short_match_data[:], .Level_6), nil)
	testing.expect(t, bytes.equal(def_implicit[:], def_sm[:]))

	bad := deflate.Strategy(99)
	out: [dynamic]u8
	defer delete(out)
	testing.expect_value(t, deflate.compress_raw(&out,   runs[:16], strategy = bad), compress.Error(compress.General_Error.Incompatible_Options))
	testing.expect_value(t, deflate.compress_zlib(&out,  runs[:16], strategy = bad), compress.Error(compress.General_Error.Incompatible_Options))
	testing.expect_value(t, deflate.compress_gzip(&out,  runs[:16], strategy = bad), compress.Error(compress.General_Error.Incompatible_Options))
	testing.expect_value(t, deflate.compress_raw64(&out, runs[:16], strategy = bad), compress.Error(compress.General_Error.Incompatible_Options))

	s   := new(deflate.Deflate)
	s64 := new(deflate.Deflate64)
	defer free(s)
	defer free(s64)
	buf: [128]u8
	_, err := deflate.compress_raw(s, buf[:], runs[:16], strategy = bad)
	testing.expect_value(t, err, compress.Error(compress.General_Error.Incompatible_Options))
	_, err = deflate.compress_zlib(s, buf[:], runs[:16], strategy = bad)
	testing.expect_value(t, err, compress.Error(compress.General_Error.Incompatible_Options))
	_, err = deflate.compress_gzip(s, buf[:], runs[:16], strategy = bad)
	testing.expect_value(t, err, compress.Error(compress.General_Error.Incompatible_Options))
	_, err = deflate.compress_raw64(s64, buf[:], runs[:16], strategy = bad)
	testing.expect_value(t, err, compress.Error(compress.General_Error.Incompatible_Options))

	sink: bytes.Buffer
	defer bytes.buffer_destroy(&sink)
	dw: deflate.Writer
	testing.expect_value(t, deflate.writer_init(&dw, bytes.buffer_to_stream(&sink), .Raw, strategy = bad), compress.Error(compress.General_Error.Incompatible_Options))
}
