package test_core_compress

import "core:bytes"
import "core:compress"
import "core:compress/deflate"
import "core:hash"
import "core:math/rand"
import "core:testing"

Deflate_Format :: enum {
	Raw,
	ZLIB,
	GZIP,
}

DEFLATE_TEST_LEVELS :: [?]deflate.Deflate_Level{.Stored, .Level_1, .Level_2, .Level_5, .Level_6, .Level_9, .Level_10}
DEFLATE_TEST_TRAILER :: [5]byte{'O', 'd', 'i', 'n', '!'}

deflate_test_pack :: proc(format: Deflate_Format, input: []byte, output: ^[dynamic]byte, level: deflate.Deflate_Level) -> compress.Error {
	switch format {
	case .Raw:  return deflate.compress_raw(output, input, level)
	case .ZLIB: return deflate.compress_zlib(output, input, level)
	case .GZIP: return deflate.compress_gzip(output, input, level)
	}
	return nil
}

deflate_test_unpack :: proc(format: Deflate_Format, ctx: ^compress.Context) -> compress.Error {
	switch format {
	case .Raw:  return deflate.decompress_raw(ctx)
	case .ZLIB: return deflate.decompress_zlib(ctx)
	case .GZIP: return deflate.decompress_gzip(ctx)
	}
	return nil
}

deflate_test_round_trip :: proc(t: ^testing.T, name: string, data: []byte) {
	for format in Deflate_Format {
		for level in DEFLATE_TEST_LEVELS {
			packed: [dynamic]byte
			defer delete(packed)
			err := deflate_test_pack(format, data, &packed, level)
			testing.expectf(t, err == nil, "%v, %v, %v: deflate returned %v", name, format, level, err)
			if err != nil {
				continue
			}
			trailer := DEFLATE_TEST_TRAILER
			append(&packed, ..trailer[:])

			for kind in Stream_Kind {
				input := packed[:]
				br: bytes.Reader
				tr: Trickle_Reader
				output: [dynamic]byte
				defer delete(output)
				ctx := stream_test_context(kind, &input, &br, &tr, &output)
				defer compress.destroy_context(&ctx)

				unpack_err := deflate_test_unpack(format, &ctx)
				testing.expectf(t, unpack_err == nil, "%v, %v, %v, %v: inflate returned %v", name, format, level, kind, unpack_err)
				testing.expectf(t, bytes.equal(output[:], data), "%v, %v, %v, %v: output differs", name, format, level, kind)

				rest: [5]byte
				rest_err := compress.read_slice(&ctx, rest[:])
				testing.expectf(t, rest_err == nil && rest == DEFLATE_TEST_TRAILER, "%v, %v, %v, %v: bytes after the stream were %v, %v", name, format, level, kind, rest, rest_err)
				sinks_check(t, name, sinks_format(format), kind, packed[:])
			}
		}
	}
}

@(test)
compress_deflate_round_trip_small :: proc(t: ^testing.T) {
	deflate_test_round_trip(t, "empty", nil)
	deflate_test_round_trip(t, "hellope", transmute([]byte)context_test_data)
}

@(test)
compress_deflate_round_trip_random :: proc(t: ^testing.T) {
	data := stream_test_data()
	defer delete(data)
	deflate_test_round_trip(t, "random", data[:70_000])
}

@(test)
compress_deflate_round_trip_matches :: proc(t: ^testing.T) {
	when SLIM_TESTS {
		return
	}
	data := stream_match_data()
	defer delete(data)
	deflate_test_round_trip(t, "matches", data)
}

@(test)
compress_deflate_output_too_short :: proc(t: ^testing.T) {
	s := new(deflate.Deflate)
	defer free(s)
	input  := transmute([]byte)context_test_data
	packed: [dynamic]byte
	defer delete(packed)
	testing.expect_value(t, deflate.compress_raw(&packed, input), nil)
	output := make([]byte, len(packed))
	defer delete(output)

	n, err := deflate.compress_raw(s, output, input)
	testing.expectf(t, err == nil && n == len(packed) && bytes.equal(output, packed[:]), "exact size: %v, %v", n, err)
	n, err = deflate.compress_raw(s, output[:len(packed) - 1], input)
	testing.expectf(t, n == 0 && err == compress.General_Error.Output_Too_Short, "one byte short: %v, %v", n, err)
}

@(test)
compress_gzip_multiple_members :: proc(t: ^testing.T) {
	data := stream_match_data()
	defer delete(data)
	first  := data[:12_345]
	second := data[12_345:100_000]

	packed: [dynamic]byte
	defer delete(packed)
	for part, i in ([][]byte{first, nil, second}) {
		member: [dynamic]byte
		defer delete(member)
		err := deflate.compress_gzip(&member, part, .Level_1 if i == 0 else .Level_9)
		testing.expectf(t, err == nil, "member %v: compress_gzip returned %v", i, err)
		append(&packed, ..member[:])
	}
	trailer := DEFLATE_TEST_TRAILER
	append(&packed, ..trailer[:])

	for kind in Stream_Kind {
		input := packed[:]
		br: bytes.Reader
		tr: Trickle_Reader
		output: [dynamic]byte
		defer delete(output)
		ctx := stream_test_context(kind, &input, &br, &tr, &output)
		defer compress.destroy_context(&ctx)

		err := deflate.decompress_gzip(&ctx)
		testing.expectf(t, err == nil, "%v: decompress_gzip returned %v", kind, err)
		testing.expectf(t, bytes.equal(output[:], data[:100_000]), "%v: output differs", kind)

		rest: [5]byte
		rest_err := compress.read_slice(&ctx, rest[:])
		testing.expectf(t, rest_err == nil && rest == DEFLATE_TEST_TRAILER, "%v: bytes after the stream were %v, %v", kind, rest, rest_err)
		sinks_check(t, "multiple members", .Gzip, kind, packed[:])
	}
}

@(test)
compress_gzip_bad_trailer :: proc(t: ^testing.T) {
	input := transmute([]byte)context_test_data

	packed: [dynamic]byte
	defer delete(packed)
	testing.expect_value(t, deflate.compress_gzip(&packed, input), nil)
	raw := packed[:]

	Corruption :: struct {
		offset: int,
		want:   compress.Error,
	}
	for c in ([]Corruption{
		{len(raw) - 8, compress.GZIP_Error.Payload_CRC_Invalid},
		{len(raw) - 4, compress.GZIP_Error.Payload_Length_Invalid},
		{0,            compress.GZIP_Error.Invalid_GZIP_Signature},
		{2,            compress.General_Error.Unknown_Compression_Method},
		{3,            compress.GZIP_Error.Reserved_Flag_Set},
	}) {
		raw[c.offset] ~= 0x55
		output: [dynamic]byte
		defer delete(output)
		err := deflate.decompress_gzip(&output, raw)
		testing.expectf(t, err == c.want, "corrupt byte %v: decompress_gzip returned %v, expected %v", c.offset, err, c.want)
		for kind in Stream_Kind {
			sinks_check(t, "bad trailer", .Gzip, kind, raw)
		}
		raw[c.offset] ~= 0x55
	}

	long := make([]byte, 1000)
	defer delete(long)
	for &b, i in long {
		b = u8(i)
	}
	stored: [dynamic]byte
	defer delete(stored)
	testing.expect_value(t, deflate.compress_gzip(&stored, long, .Stored), nil)
	copy(stored[len(stored) - 4:], []byte{1, 0, 0, 0})
	output: [dynamic]byte
	defer delete(output)
	testing.expect_value(t, deflate.decompress_gzip(&output, stored[:]), compress.Error(compress.GZIP_Error.Payload_Length_Invalid))

	// A size of 1 leaves 256 bytes of room, too little for the fast loop, and the match leaves
	// `written` odd, so the second literal of a pair reaches the end of the room.
	c: D64_Code
	d64_fixed_code(&c)
	b: D64_Bits
	defer delete(b.buf)
	d64_put(&b, 1, 1)
	d64_put(&b, 1, 2)
	want: [dynamic]byte
	defer delete(want)
	for x in "abc" {
		d64_put_literal(&b, &c, int(x))
		append(&want, u8(x))
	}
	d64_put_match(&b, &c, 258, 0, 0, 0, .Deflate)
	append(&want, 'c', 'c', 'c', 'c')
	for _ in 0..<300 {
		d64_put_literal(&b, &c, 'x')
		append(&want, 'x')
	}
	d64_put_literal(&b, &c, 256)
	d64_align(&b)

	short: [dynamic]byte
	defer delete(short)
	append(&short, 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 0xff)
	append(&short, ..b.buf[:])
	crc := hash.crc32(want[:])
	append(&short, u8(crc), u8(crc >> 8), u8(crc >> 16), u8(crc >> 24), 1, 0, 0, 0)
	clear(&output)
	testing.expect_value(t, deflate.decompress_gzip(&output, short[:]), compress.Error(compress.GZIP_Error.Payload_Length_Invalid))
}

@(test)
compress_gzip_header_crc :: proc(t: ^testing.T) {
	packed := [?]byte{
		0x1f, 0x8b, 0x08, 0x1e, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff, 0x07, 0x00, 0x4f, 0x64, 0x03, 0x00,
		0x78, 0x79, 0x7a, 0x6e, 0x61, 0x6d, 0x65, 0x2e, 0x74, 0x78, 0x74, 0x00, 0x48, 0x65, 0x6c, 0x6c,
		0x6f, 0x70, 0x65, 0x21, 0x00, 0x1f, 0x1c, 0xf3, 0x48, 0xcd, 0xc9, 0xc9, 0x2f, 0x48, 0xd5, 0x51,
		0x70, 0xf3, 0x70, 0x0e, 0x72, 0x56, 0x04, 0x00, 0x11, 0x81, 0x1d, 0xe1, 0x0f, 0x00, 0x00, 0x00,
	}
	expected := "Hellope, FHCRC!"

	for kind in Stream_Kind {
		input := packed[:]
		br: bytes.Reader
		tr: Trickle_Reader
		output: [dynamic]byte
		defer delete(output)
		ctx := stream_test_context(kind, &input, &br, &tr, &output)
		defer compress.destroy_context(&ctx)

		err := deflate.decompress_gzip(&ctx)
		testing.expectf(t, err == nil, "%v: decompress_gzip returned %v", kind, err)
		testing.expectf(t, string(output[:]) == expected, "%v: output was %q", kind, string(output[:]))
		sinks_check(t, "header crc", .Gzip, kind, packed[:])
	}

	for offset in ([]int{4, 9, 12, 17, 22, 30, 37, 38}) {
		packed[offset] ~= 0x55
		output: [dynamic]byte
		defer delete(output)
		err := deflate.decompress_gzip(&output, packed[:])
		testing.expectf(t, err == compress.GZIP_Error.Header_CRC_Invalid, "corrupt byte %v: decompress_gzip returned %v", offset, err)
		sinks_check(t, "header crc", .Gzip, .One_Byte_No_Seek, packed[:])
		packed[offset] ~= 0x55
	}

	unchecked: [dynamic]byte
	defer delete(unchecked)
	append(&unchecked, ..packed[:37])
	append(&unchecked, ..packed[39:])
	unchecked[3] &~= 0x02
	for offset in ([]int{4, 12, 17, 22, 30}) {
		unchecked[offset] ~= 0x55
		output: [dynamic]byte
		defer delete(output)
		err := deflate.decompress_gzip(&output, unchecked[:])
		testing.expectf(t, err == nil, "unchecked, corrupt byte %v: decompress_gzip returned %v", offset, err)
		testing.expectf(t, string(output[:]) == expected, "unchecked, corrupt byte %v: output was %q", offset, string(output[:]))
		unchecked[offset] ~= 0x55
	}
}

@(test)
compress_gzip_header_max_extra :: proc(t: ^testing.T) {
	match_data := stream_match_data()
	defer delete(match_data)
	data := match_data[:10_000]

	body: [dynamic]byte
	defer delete(body)
	testing.expect_value(t, deflate.compress_raw(&body, data), nil)

	for checked in ([]bool{false, true}) {
		packed: [dynamic]byte
		defer delete(packed)
		flags: u8 = 0x04 | 0x08 | (0x02 if checked else 0)
		append(&packed, 0x1f, 0x8b, 0x08, flags, 0, 0, 0, 0, 0, 0xff)
		append(&packed, 0xff, 0xff, 'O', 'd', 0xfb, 0xff)
		for i in 0..<65531 {
			append(&packed, byte(i * 7))
		}
		append(&packed, ..transmute([]byte)string("big-extra.bin\x00"))
		if checked {
			crc := hash.crc32(packed[:])
			append(&packed, byte(crc), byte(crc >> 8))
		}
		append(&packed, ..body[:])
		crc  := hash.crc32(data)
		size := u32(len(data))
		append(&packed, byte(crc), byte(crc >> 8), byte(crc >> 16), byte(crc >> 24))
		append(&packed, byte(size), byte(size >> 8), byte(size >> 16), byte(size >> 24))

		for kind in Stream_Kind {
			input := packed[:]
			br: bytes.Reader
			tr: Trickle_Reader
			output: [dynamic]byte
			defer delete(output)
			ctx := stream_test_context(kind, &input, &br, &tr, &output)
			defer compress.destroy_context(&ctx)

			err := deflate.decompress_gzip(&ctx)
			testing.expectf(t, err == nil, "checked %v, %v: decompress_gzip returned %v", checked, kind, err)
			testing.expectf(t, bytes.equal(output[:], data), "checked %v, %v: output differs", checked, kind)
			sinks_check(t, "max extra", .Gzip, kind, packed[:])
		}

		packed[40_000] ~= 0x55
		output: [dynamic]byte
		defer delete(output)
		err := deflate.decompress_gzip(&output, packed[:])
		want := compress.Error(compress.GZIP_Error.Header_CRC_Invalid) if checked else nil
		testing.expectf(t, err == want, "checked %v, corrupt extra: decompress_gzip returned %v", checked, err)
	}
}

@(test)
compress_deflate_round_trip_mixed :: proc(t: ^testing.T) {
	when SLIM_TESTS {
		return
	}
	words := [?]string{"deflate ", "odin ", "huffman ", "window ", "match ", "literal ", "block "}
	data: [dynamic]byte
	defer delete(data)

	for len(data) < 300_000 {
		switch (len(data) / 23_000) % 4 {
		case 0:
			append(&data, words[rand.int_max(len(words))])
		case 1:
			append(&data, u8(rand.uint32()))
		case 2:
			r := rand.uint32()
			append(&data, u8(r), u8(r >> 8), 'x', 'y', 'z', u8(r >> 16))
		case 3:
			append(&data, u8(len(data) / 97))
		}
	}
	deflate_test_round_trip(t, "mixed", data[:])
}

De_Bruijn :: struct {
	k, n:     int,
	a:        [8]int,
	sequence: [dynamic]byte,
}

de_bruijn_step :: proc(d: ^De_Bruijn, t, p: int) {
	if t > d.n {
		if d.n % p == 0 {
			for i in 1..=p {
				append(&d.sequence, byte('a' + d.a[i]))
			}
		}
		return
	}
	d.a[t] = d.a[t - p]
	de_bruijn_step(d, t + 1, p)
	for j := d.a[t - p] + 1; j < d.k; j += 1 {
		d.a[t] = j
		de_bruijn_step(d, t + 1, t)
	}
}

@(test)
compress_deflate_literal_only_blocks :: proc(t: ^testing.T) {
	for k in ([]int{4, 8, 16}) {
		d := De_Bruijn{k = k, n = 3}
		defer delete(d.sequence)
		de_bruijn_step(&d, 1, 1)
		append(&d.sequence, d.sequence[0], d.sequence[1])

		for level in deflate.Deflate_Level {
			if level == .Stored {
				continue
			}
			for format in 0..<2 {
				packed: [dynamic]byte
				defer delete(packed)
				err := deflate.compress_raw(&packed, d.sequence[:], level) if format == 0 else deflate.compress_raw64(&packed, d.sequence[:], level)
				testing.expectf(t, err == nil, "k=%v %v format %v: %v", k, level, format, err)
				if err != nil || len(packed) < 2 {
					continue
				}

				header := u32(packed[0]) | u32(packed[1]) << 8
				block_type := (header >> 1) & 3
				distances  := (header >> 8 & 31) + 1
				testing.expectf(t, block_type == 2, "k=%v %v format %v: block type %v, expected dynamic", k, level, format, block_type)
				testing.expectf(t, distances >= 2, "k=%v %v format %v: %v distance code lengths, expected at least 2", k, level, format, distances)

				unpacked: [dynamic]byte
				defer delete(unpacked)
				unpack_err := deflate.decompress_raw(&unpacked, packed[:], len(d.sequence)) if format == 0 else deflate.decompress_raw64(&unpacked, packed[:], len(d.sequence))
				testing.expectf(t, unpack_err == nil && bytes.equal(unpacked[:], d.sequence[:]), "k=%v %v format %v: round trip failed: %v", k, level, format, unpack_err)
			}
		}
	}
}

@(test)
compress_deflate_optimal_round_trip :: proc(t: ^testing.T) {
	state := rand.create(0xDEADBEEF1234)
	rng   := rand.default_random_generator(&state)

	rle := make([]byte, 100_000)
	defer delete(rle)
	for &b in rle {
		b = 'A'
	}

	noise := make([]byte, 80_000)
	defer delete(noise)
	for &b in noise {
		b = u8(rand.uint32(rng))
	}

	mixed: [dynamic]byte
	defer delete(mixed)
	reserve(&mixed, 180_000)
	for i in 0 ..< 45_000 {
		append(&mixed, u8(i & 3))
	}
	phrase := "The quick brown fox jumps over the lazy dog. 0123456789 "
	for len(mixed) < 95_000 {
		for b in transmute([]byte)phrase {
			append(&mixed, b)
		}
		append(&mixed, u8(rand.uint32(rng) & 15))
	}
	for len(mixed) < 135_000 {
		append(&mixed, u8(rand.uint32(rng)))
	}
	for len(mixed) < 180_000 {
		v := u8((len(mixed) * 7) & 0x3F)
		append(&mixed, v, v, v, v ~ 1)
	}

	Case :: struct {
		name: string,
		data: []byte,
	}
	cases := [?]Case{
		{"empty", {}},
		{"one",   {42}},
		{"tiny",  transmute([]byte)string("hello optimal deflate!")},
		{"rle",   rle},
		{"noise", noise},
		{"mixed", mixed[:]},
	}

	for tc in cases {
		for format in Deflate_Format {
			packed: [dynamic]byte
			defer delete(packed)
			err: compress.Error
			switch format {
			case .Raw:  err = deflate.compress_raw_optimal(&packed, tc.data, {iterations = 5})
			case .ZLIB: err = deflate.compress_zlib_optimal(&packed, tc.data, {iterations = 5})
			case .GZIP: err = deflate.compress_gzip_optimal(&packed, tc.data, {iterations = 5})
			}
			testing.expectf(t, err == nil, "%v %v: optimal compress failed: %v", tc.name, format, err)
			if err != nil {
				continue
			}

			unpacked: [dynamic]byte
			defer delete(unpacked)
			unpack_err: compress.Error
			switch format {
			case .Raw:  unpack_err = deflate.decompress_raw(&unpacked, packed[:], len(tc.data))
			case .ZLIB: unpack_err = deflate.decompress_zlib(&unpacked, packed[:], len(tc.data))
			case .GZIP: unpack_err = deflate.decompress_gzip(&unpacked, packed[:], len(tc.data))
			}
			testing.expectf(t, unpack_err == nil && bytes.equal(unpacked[:], tc.data), "%v %v: round trip mismatch: %v", tc.name, format, unpack_err)

			if tc.name == "mixed" && format == .ZLIB {
				level10: [dynamic]byte
				defer delete(level10)
				testing.expect_value(t, deflate.compress_zlib(&level10, tc.data, .Level_10), nil)
				testing.expectf(t, len(packed) < len(level10), "mixed zlib: optimal (%v) should beat Level_10 (%v)", len(packed), len(level10))
			}
		}
	}
}

@(test)
compress_deflate_optimal_options_and_errors :: proc(t: ^testing.T) {
	sample := make([]byte, 40_000)
	defer delete(sample)
	for &b, i in sample {
		b = u8((i * 13 + i / 257) & 0xFF)
	}

	out: [dynamic]byte
	defer delete(out)

	testing.expect_value(t, deflate.compress_raw_optimal(nil, sample), compress.Error(compress.General_Error.Incompatible_Options))
	testing.expect_value(t, deflate.compress_raw_optimal(&out, sample, {iterations = -1}), compress.Error(compress.General_Error.Incompatible_Options))
	testing.expect_value(t, deflate.compress_raw_optimal(&out, sample, {max_block_splits = -1}), compress.Error(compress.General_Error.Incompatible_Options))
	testing.expect_value(t, deflate.compress_zlib_optimal(&out, sample, {}, {max_output_size = -1}), compress.Error(compress.General_Error.Incompatible_Options))
	testing.expect_value(t, deflate.compress_gzip_optimal(&out, sample, {}, {max_memory = -1}), compress.Error(compress.General_Error.Incompatible_Options))

	testing.expect_value(t, deflate.compress_zlib_optimal(&out, sample, {iterations = 2}, {max_output_size = 4}), compress.Error(compress.General_Error.Output_Too_Short))
	testing.expect_value(t, len(out), 0)

	testing.expect_value(t, deflate.compress_zlib_optimal(&out, sample, {iterations = 2}, {max_memory = 1024}), compress.Error(compress.General_Error.Memory_Limit_Exceeded))
	testing.expect_value(t, len(out), 0)

	cancel_progress :: proc(p: compress.Progress, user_data: rawptr) -> bool {
		return true
	}
	testing.expect_value(t, deflate.compress_raw_optimal(&out, sample, {iterations = 2}, {progress = cancel_progress}), compress.Error(compress.General_Error.Canceled))
}

@(test)
compress_deflate_optimal_progress :: proc(t: ^testing.T) {
	Log :: struct {
		calls:     int,
		cancel_at: int,
		last_in:   i64,
		monotone:  bool,
		total_in:  i64,
	}
	log_progress :: proc(p: compress.Progress, user_data: rawptr) -> bool {
		l := (^Log)(user_data)
		l.calls   += 1
		l.monotone = l.monotone && p.bytes_in >= l.last_in && p.bytes_in <= p.total_in
		l.last_in  = p.bytes_in
		l.total_in = p.total_in
		return l.calls == l.cancel_at
	}

	sample := make([]byte, 40_000)
	defer delete(sample)
	for &b, i in sample {
		b = u8((i * 13 + i / 257) & 0xFF)
	}

	plain: [dynamic]byte
	defer delete(plain)
	testing.expect_value(t, deflate.compress_zlib_optimal(&plain, sample, {iterations = 5}), nil)

	l := Log{monotone = true}
	logged: [dynamic]byte
	defer delete(logged)
	testing.expect_value(t, deflate.compress_zlib_optimal(&logged, sample, {iterations = 5}, {progress = log_progress, progress_data = &l, progress_interval = 4096}), nil)
	testing.expect(t, bytes.equal(plain[:], logged[:]))
	testing.expect(t, l.monotone)
	testing.expect(t, l.calls > 10)
	testing.expect_value(t, l.last_in, i64(len(sample)))
	testing.expect_value(t, l.total_in, i64(len(sample)))

	for cancel_at in 1 ..= l.calls {
		canceled := Log{monotone = true, cancel_at = cancel_at}
		out: [dynamic]byte
		err := deflate.compress_zlib_optimal(&out, sample, {iterations = 5}, {progress = log_progress, progress_data = &canceled, progress_interval = 4096})
		testing.expectf(t, err == compress.General_Error.Canceled && len(out) == 0, "cancel at %d: %v, %d bytes", cancel_at, err, len(out))
		delete(out)
	}
}
