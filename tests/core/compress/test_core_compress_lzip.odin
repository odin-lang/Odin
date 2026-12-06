package test_core_compress

import "core:bytes"
import "core:compress"
import "core:compress/lzma"
import "core:fmt"
import "core:io"
import "core:math/rand"
import "core:strings"
import "core:testing"

LZIP_VECTOR_SEQ     :: #load("lzip_vector_seq.lz")
LZIP_VECTOR_MEMBERS :: #load("lzip_vector_members.lz")
LZIP_VECTOR_EMPTY   :: #load("lzip_vector_empty.lz")

lzip_test_seq :: proc(from, to: int) -> []byte {
	b := strings.builder_make()
	for i in from..=to {
		fmt.sbprintf(&b, "%d\n", i)
	}
	return b.buf[:]
}

lzip_test_unpack :: proc(t: ^testing.T, name: string, packed, want: []byte, loc := #caller_location) {
	data: [dynamic]byte
	defer delete(data)
	append(&data, ..packed)
	tail := LZMA_TEST_TRAILER
	append(&data, ..tail[:])

	for kind in Stream_Kind {
		input := data[:]
		br: bytes.Reader
		tr: Trickle_Reader
		output: [dynamic]byte
		defer delete(output)
		ctx := stream_test_context(kind, &input, &br, &tr, &output)
		defer compress.destroy_context(&ctx)

		err := lzma.decompress_lzip(&ctx)
		testing.expectf(t, err == nil, "%v, %v: decompress returned %v", name, kind, err, loc = loc)
		testing.expectf(t, bytes.equal(output[:], want), "%v, %v: output differs (%v vs %v bytes)", name, kind, len(output), len(want), loc = loc)
		rest: [5]byte
		rest_err := compress.read_slice(&ctx, rest[:])
		testing.expectf(t, rest_err == nil && rest == LZMA_TEST_TRAILER, "%v, %v: bytes after the stream were %v, %v", name, kind, rest, rest_err, loc = loc)
	}

	for read_size in ([?]int{1, 7, 4096}) {
		input := data[:]
		tr := Trickle_Reader{data = input, chunk = 1 + rand.int_max(64)}
		ctx := compress.init_context(trickle_stream(&tr))
		defer compress.destroy_context(&ctx)
		r: lzma.Reader
		init_err := lzma.reader_init_lzip(&r, &ctx, -1, {chunk_size = 1})
		defer lzma.reader_destroy(&r)
		testing.expectf(t, init_err == nil, "%v: reader_init_lzip returned %v", name, init_err, loc = loc)
		if init_err != nil {
			continue
		}
		got: [dynamic]byte
		defer delete(got)
		buf: [4096]byte
		read_err: lzma.Error
		for {
			n: int
			n, read_err = lzma.reader_read(&r, buf[:read_size])
			append(&got, ..buf[:n])
			if read_err != nil {
				break
			}
		}
		testing.expectf(t, read_err == io.Error.EOF, "%v, reads of %v: reader ended with %v", name, read_size, read_err, loc = loc)
		testing.expectf(t, bytes.equal(got[:], want), "%v, reads of %v: output differs (%v vs %v bytes)", name, read_size, len(got), len(want), loc = loc)
	}

	sink: bytes.Buffer
	defer bytes.buffer_destroy(&sink)
	input := data[:]
	ctx := compress.init_context(&input)
	writer_err := lzma.decompress_lzip_to_writer(bytes.buffer_to_stream(&sink), &ctx)
	testing.expectf(t, writer_err == nil, "%v: decompress_lzip_to_writer returned %v", name, writer_err, loc = loc)
	testing.expectf(t, bytes.equal(bytes.buffer_to_bytes(&sink), want), "%v: writer output differs", name, loc = loc)
}

@(test)
lzip_vectors :: proc(t: ^testing.T) {
	seq := lzip_test_seq(1, 2000)
	defer delete(seq)
	lzip_test_unpack(t, "lzip -6", LZIP_VECTOR_SEQ, seq)
	lzip_test_unpack(t, "two members", LZIP_VECTOR_MEMBERS, seq)
	lzip_test_unpack(t, "empty", LZIP_VECTOR_EMPTY, nil)

	output: [dynamic]byte
	defer delete(output)
	testing.expect_value(t, lzma.decompress_lzip(&output, LZIP_VECTOR_SEQ, len(seq)), nil)
	testing.expect_value(t, lzma.decompress_lzip(&output, LZIP_VECTOR_MEMBERS, len(seq)), nil)
	testing.expect_value(t, lzma.decompress_lzip(&output, LZIP_VECTOR_SEQ, len(seq) - 1), compress.Error(compress.General_Error.Size_Mismatch))
	testing.expect_value(t, lzma.decompress_lzip(&output, LZIP_VECTOR_MEMBERS, len(seq) + 1), compress.Error(compress.General_Error.Size_Mismatch))
	testing.expect_value(t, compress.which(LZIP_VECTOR_SEQ), compress.Stream_Format.Lzip)
}

@(test)
lzip_round_trip :: proc(t: ^testing.T) {
	inputs := lzma_test_inputs()
	defer lzma_test_inputs_destroy(inputs)
	sources := [?][]byte{{}, {'A'}, inputs.text, inputs.random, inputs.repeat, inputs.mixed}

	for source, i in sources {
		for level in ([?]lzma.Level{.Fastest, .Default}) {
			packed: [dynamic]byte
			defer delete(packed)
			testing.expect_value(t, lzma.compress_lzip(&packed, source, level), nil)
			lzip_test_unpack(t, fmt.tprintf("dynamic %v at %v", i, level), packed[:], source)

			slice := make([]byte, lzma.compress_lzip_bound(len(source)))
			defer delete(slice)
			written, slice_err := lzma.compress_lzip(slice, source, level)
			testing.expect_value(t, slice_err, nil)
			testing.expectf(t, bytes.equal(slice[:written], packed[:]), "source %v at %v: slice and dynamic output differ", i, level)

			for input_size in ([?]i64{-1, i64(len(source))}) {
				sink: bytes.Buffer
				defer bytes.buffer_destroy(&sink)
				w: lzma.Writer
				testing.expect_value(t, lzma.writer_init_lzip(&w, bytes.buffer_to_stream(&sink), level, input_size), nil)
				for k := 0; k < len(source); k += 1000 {
					_, write_err := lzma.writer_write(&w, source[k:min(k + 1000, len(source))])
					testing.expect_value(t, write_err, nil)
				}
				testing.expect_value(t, lzma.writer_finish(&w), nil)
				lzma.writer_destroy(&w)
				lzip_test_unpack(t, fmt.tprintf("writer %v at %v, size %v", i, level, input_size), bytes.buffer_to_bytes(&sink), source)
			}
		}
	}
}

@(test)
lzip_corrupt :: proc(t: ^testing.T) {
	seq := lzip_test_seq(1, 2000)
	defer delete(seq)
	vector := LZIP_VECTOR_SEQ
	size   := len(vector)

	Case :: struct {
		name: string,
		at:   int,
		xor:  u8,
		err:  compress.Error,
	}
	cases := [?]Case{
		{"magic",           0,         0x01, compress.LZIP_Error.Invalid_Magic},
		{"version",         4,         0x01, compress.LZIP_Error.Unsupported_Version},
		{"dictionary",      5,         0x05, compress.LZIP_Error.Invalid_Dictionary_Size},
		{"crc",             size - 20, 0x01, compress.LZIP_Error.Data_CRC_Invalid},
		{"data size",       size - 16, 0x01, compress.LZIP_Error.Data_Size_Invalid},
		{"member size",     size - 8,  0x01, compress.LZIP_Error.Member_Size_Invalid},
	}
	for c in cases {
		data := make([]byte, size)
		defer delete(data)
		copy(data, vector)
		data[c.at] ~= c.xor
		output: [dynamic]byte
		defer delete(output)
		err := lzma.decompress_lzip(&output, data)
		testing.expectf(t, err == c.err, "%v: got %v, want %v", c.name, err, c.err)
	}

	output: [dynamic]byte
	defer delete(output)
	for cut in ([?]int{0, 3, 6, 11, size - 21, size - 1}) {
		err := lzma.decompress_lzip(&output, vector[:cut])
		testing.expectf(t, err == compress.General_Error.Stream_Too_Short, "cut at %v: got %v", cut, err)
	}

	Trailing :: struct {
		name: string,
		tail: []byte,
		err:  compress.Error,
	}
	trailing := [?]Trailing{
		{"zero padding",     {0, 0, 0, 0, 0, 0, 0, 0},      nil},
		{"text",             {'O', 'd', 'i', 'n', '!'},     nil},
		{"truncated header", {'L', 'Z'},                    compress.General_Error.Stream_Too_Short},
		{"two magic bytes",  {'L', 'Z', 'X', 'Y', 1, 2},    nil},
		{"corrupt header",   {'L', 'Z', 'X', 'Y', 1, 2, 3}, compress.LZIP_Error.Invalid_Magic},
		{"three of seven",   {'X', 'Z', 'I', 'P', 1, 2, 3}, compress.LZIP_Error.Invalid_Magic},
		{"one of seven",     {'L', 'x', 'y', 'z', 1, 2, 3}, nil},
		{"bad version",      {'L', 'Z', 'I', 'P', 2, 0x0C}, compress.LZIP_Error.Unsupported_Version},
		{"one magic byte",   {'L', 'x', 'y', 'z', 1},       nil},
		{"empty member",     LZIP_VECTOR_EMPTY,             compress.LZIP_Error.Empty_Member},
	}
	for c in trailing {
		data: [dynamic]byte
		defer delete(data)
		append(&data, ..vector)
		append(&data, ..c.tail)
		err := lzma.decompress_lzip(&output, data[:])
		testing.expectf(t, err == c.err, "%v: got %v, want %v", c.name, err, c.err)
		if c.err == nil {
			testing.expectf(t, bytes.equal(output[:], seq), "%v: output differs", c.name)
		}
	}

	leading: [dynamic]byte
	defer delete(leading)
	append(&leading, ..LZIP_VECTOR_EMPTY)
	append(&leading, ..vector)
	err := lzma.decompress_lzip(&output, leading[:])
	testing.expectf(t, err == compress.LZIP_Error.Empty_Member, "leading empty member: got %v", err)
}
