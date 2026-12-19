package test_core_compress

import "core:bytes"
import "core:compress"
import "core:compress/bzip2"
import "core:compress/deflate"
import "core:compress/filters"
import "core:compress/lz4"
import "core:compress/lzma"
import "core:compress/shoco"
import "core:compress/xz"
import "core:io"
import "core:testing"

@(test)
shoco_api_fixes :: proc(t: ^testing.T) {
	packed, err := shoco.compress_string("")
	testing.expectf(t, err == nil && len(packed) == 0, "compress empty: %v, %v bytes", err, len(packed))
	unpacked: string
	unpacked, err = shoco.decompress_slice_to_string(nil)
	testing.expectf(t, err == nil && unpacked == "", "decompress empty: %v, %q", err, unpacked)

	testing.expect_value(t, shoco.validate_model(shoco.DEFAULT_MODEL), nil)
	no_packs := shoco.DEFAULT_MODEL
	no_packs.packs = nil
	testing.expect_value(t, shoco.validate_model(no_packs), compress.Error(compress.General_Error.Unknown_Compression_Method))
	_, err = shoco.compress_string("Odin", no_packs)
	testing.expect_value(t, err, compress.Error(compress.General_Error.Unknown_Compression_Method))

	short := shoco.DEFAULT_MODEL
	short.max_successor_n = 2
	testing.expect_value(t, shoco.validate_model(short), compress.Error(compress.General_Error.Unknown_Compression_Method))

	indices := [1]i16{0}
	testing.expect_value(t, shoco.find_best_encoding(indices[:], 8), -1)
}

@(test)
xz_options_buffer :: proc(t: ^testing.T) {
	text := "Odin! Odin! Odin! Odin! Odin! Odin! Odin! Odin!"
	tiny: [16]byte

	sink: bytes.Buffer
	defer bytes.buffer_destroy(&sink)
	xw: xz.Writer
	err := xz.writer_init(&xw, bytes.buffer_to_stream(&sink), .Default, {}, {buffer = tiny[:]})
	xz.writer_destroy(&xw)
	testing.expect_value(t, err, compress.Error(compress.General_Error.Incompatible_Options))

	packed: [dynamic]byte
	defer delete(packed)
	testing.expect_value(t, xz.compress(&packed, transmute([]byte)text), nil)
	for buffer_size in ([]int{len(tiny), 1 << 20}) {
		buffer := make([]byte, buffer_size)
		defer delete(buffer)
		input := packed[:]
		ctx := compress.init_context(&input)
		r: xz.Reader
		defer xz.reader_destroy(&r)
		testing.expect_value(t, xz.reader_init(&r, &ctx, {}, -1, {buffer = buffer}), nil)
		out: [256]byte
		n := 0
		read_err: compress.Error
		for read_err == nil {
			k: int
			k, read_err = xz.reader_read(&r, out[n:])
			n += k
		}
		if buffer_size == len(tiny) {
			testing.expectf(t, read_err == compress.General_Error.Memory_Limit_Exceeded, "tiny buffer: %v", read_err)
		} else {
			testing.expectf(t, read_err == io.Error.EOF && string(out[:n]) == text, "1 MiB buffer: %v, %q", read_err, string(out[:n]))
		}
	}
}

api_fixes_cancel :: proc(progress: compress.Progress, user_data: rawptr) -> (cancel: bool) {
	return true
}

@(test)
lz4_option_fixes :: proc(t: ^testing.T) {
	text := "Odin! Odin! Odin! Odin! Odin! Odin! Odin! Odin!"

	output: [dynamic]byte
	defer delete(output)
	err := lz4.compress_block_to_dynamic(&output, transmute([]byte)text, .Default, {progress = api_fixes_cancel})
	testing.expectf(t, err == compress.General_Error.Canceled && len(output) == 0, "block cancel: %v, %v bytes", err, len(output))

	packed: [dynamic]byte
	defer delete(packed)
	testing.expect_value(t, lz4.compress_frame_to_dynamic(&packed, transmute([]byte)text), nil)
	input := packed[:]
	ctx := compress.init_context(&input)
	r: lz4.Frame_Reader
	err = lz4.frame_reader_init(&r, &ctx, -1, {max_output_size = -1})
	lz4.frame_reader_destroy(&r)
	testing.expect_value(t, err, compress.Error(compress.General_Error.Incompatible_Options))

	buffer := make([]byte, 5 << 20)
	defer delete(buffer)
	sink: bytes.Buffer
	defer bytes.buffer_destroy(&sink)
	fw: lz4.Frame_Writer
	err = lz4.frame_writer_init(&fw, bytes.buffer_to_stream(&sink), .Default, {flags = lz4.DEFAULT_FRAME_FLAGS}, -1, {buffer = buffer, max_memory = 1024})
	testing.expect_value(t, err, compress.Error(compress.General_Error.Memory_Limit_Exceeded))
}

@(test)
bzip2_memory_fixes :: proc(t: ^testing.T) {
	text := make([]byte, 400_000)
	defer delete(text)
	for &b, i in text {
		b = u8(i * 7 + i / 251)
	}
	packed: [dynamic]byte
	defer delete(packed)
	testing.expect_value(t, bzip2.compress(&packed, text, .Level_1), nil)

	output: [dynamic]byte
	defer delete(output)
	for memory in ([]int{0, 5 * 100_000, 2 * 5 * 100_000}) {
		err := bzip2.decompress(&output, packed[:], -1, {max_memory = memory})
		testing.expectf(t, err == nil && bytes.equal(output[:], text), "max_memory %v: %v", memory, err)
	}
	err := bzip2.decompress(&output, packed[:], -1, {max_memory = 1000})
	testing.expect_value(t, err, compress.Error(compress.General_Error.Memory_Limit_Exceeded))
	err = bzip2.decompress(&output, packed[:], -1, {max_memory = -1})
	testing.expect_value(t, err, compress.Error(compress.General_Error.Incompatible_Options))

	testing.expect_value(t, bzip2.writer_buffer_size(bzip2.Level(0)), -1)
	for level in ([]bzip2.Level{.Level_1, .Level_9}) {
		size := bzip2.writer_buffer_size(level)
		for buffer_size in ([]int{size - 1, size}) {
			buffer := make([]byte, buffer_size)
			defer delete(buffer)
			sink: bytes.Buffer
			defer bytes.buffer_destroy(&sink)
			bw: bzip2.Writer
			err = bzip2.writer_init(&bw, bytes.buffer_to_stream(&sink), level, {buffer = buffer})
			want := compress.Error(nil) if buffer_size == size else compress.Error(compress.General_Error.Incompatible_Options)
			testing.expectf(t, err == want, "%v with a %v-byte buffer: %v", level, buffer_size, err)
			bzip2.writer_destroy(&bw)
		}
	}
}

@(test)
zlib_header_level :: proc(t: ^testing.T) {
	text := "Odin! Odin! Odin! Odin! Odin! Odin! Odin! Odin!"
	Case :: struct {
		level:  deflate.Deflate_Level,
		flevel: u8,
	}
	for c in ([]Case{{.Stored, 0}, {.Level_1, 0}, {.Level_2, 1}, {.Level_5, 1}, {.Level_6, 2}, {.Level_7, 3}, {.Level_10, 3}}) {
		packed: [dynamic]byte
		defer delete(packed)
		testing.expect_value(t, deflate.compress_zlib(&packed, transmute([]byte)text, c.level), nil)

		sink: bytes.Buffer
		defer bytes.buffer_destroy(&sink)
		dw: deflate.Writer
		testing.expect_value(t, deflate.writer_init(&dw, bytes.buffer_to_stream(&sink), .Zlib, c.level), nil)
		_, write_err := deflate.writer_write(&dw, transmute([]byte)text)
		testing.expect_value(t, write_err, nil)
		testing.expect_value(t, deflate.writer_finish(&dw), nil)
		deflate.writer_destroy(&dw)

		for out in ([][]byte{packed[:], bytes.buffer_to_bytes(&sink)}) {
			testing.expectf(t, len(out) > 2 && out[0] == 0x78 && out[1] >> 6 == c.flevel && (u16(out[0]) << 8 | u16(out[1])) % 31 == 0, "%v: header %x", c.level, out[:2])
			unpacked: [dynamic]byte
			defer delete(unpacked)
			err := deflate.decompress_zlib(&unpacked, out)
			testing.expectf(t, err == nil && string(unpacked[:]) == text, "%v: %v", c.level, err)
		}
	}
}

@(test)
branch_init_bad_arch :: proc(t: ^testing.T) {
	state: filters.Branch_State
	testing.expect(t, !filters.branch_init(&state, filters.Branch_Arch(255)), "arch 255 accepted")
	testing.expect(t, filters.branch_init(&state, .ARM64, 8), "aligned ARM64 rejected")
	testing.expect(t, !filters.branch_init(&state, .ARM64, 2), "misaligned ARM64 accepted")
}

@(test)
lzma2_append_zero_decoder :: proc(t: ^testing.T) {
	text := "Odin! Odin! Odin! Odin! Odin! Odin! Odin! Odin!"
	packed: [dynamic]byte
	defer delete(packed)
	props, pack_err := lzma_test_pack(&packed, transmute([]byte)text, .Lzma2)
	testing.expect_value(t, pack_err, nil)

	dec: lzma.LZMA2_Decoder
	defer lzma.lzma2_decoder_destroy(&dec)
	output: [dynamic]byte
	defer delete(output)
	consumed, err := lzma.decompress_lzma2_append(&dec, &output, packed[:], props.dict_size)
	testing.expectf(t, err == nil && consumed == len(packed) && bytes.equal(output[:], transmute([]byte)text), "zero decoder: %v, %v consumed", err, consumed)

	_, err = lzma.decompress_lzma2_append(&dec, nil, packed[:], props.dict_size)
	testing.expect_value(t, err, compress.Error(compress.General_Error.Incompatible_Options))
	_, err = lzma.decompress_lzma2_append(nil, &output, packed[:], props.dict_size)
	testing.expect_value(t, err, compress.Error(compress.General_Error.Incompatible_Options))
}
