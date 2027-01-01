package test_core_compress

import "core:bytes"
import "core:compress"
import "core:compress/deflate"
import "core:io"
import "core:testing"

// Three sync-flushed parts from one Python `zlib.compressobj(9, DEFLATED, -15)` (`Z_SYNC_FLUSH`),
// each with its trailing `00 00 ff ff` removed, as WebSocket permessage-deflate sends them for
// example. The second one is only back-references into the first.
@(rodata)
continue_vector_text := [3]string{
	`{"msg":"changed","collection":"stream-room-messages","id":"id"}`,
	`{"msg":"changed","collection":"stream-room-messages","id":"id"}`,
	`{"msg":"changed","collection":"stream-notify-user","id":"id2"}`,
}
@(rodata)
continue_vector_0 := [?]u8{
	0xaa, 0x56, 0xca, 0x2d, 0x4e, 0x57, 0xb2, 0x52, 0x4a, 0xce, 0x48, 0xcc, 0x4b, 0x4f, 0x4d, 0x51,
	0xd2, 0x51, 0x4a, 0xce, 0xcf, 0xc9, 0x49, 0x4d, 0x2e, 0xc9, 0xcc, 0xcf, 0x03, 0x0a, 0x17, 0x97,
	0x14, 0xa5, 0x26, 0xe6, 0xea, 0x16, 0xe5, 0xe7, 0xe7, 0xea, 0xe6, 0xa6, 0x16, 0x17, 0x27, 0xa6,
	0xa7, 0x16, 0x03, 0xd5, 0x64, 0xa6, 0x00, 0xe5, 0x80, 0x44, 0x2d, 0x00,
}
@(rodata)
continue_vector_1 := [?]u8{0xaa, 0xa6, 0x4c, 0x3b, 0x00}
@(rodata)
continue_vector_2 := [?]u8{
	0x22, 0x4e, 0x7b, 0x5e, 0x7e, 0x49, 0x66, 0x5a, 0xa5, 0x6e, 0x69, 0x71, 0x6a, 0x11, 0x42, 0xb3,
	0x91, 0x52, 0x2d, 0x00,
}

CONTINUE_SYNC :: [4]u8{0x00, 0x00, 0xff, 0xff}

// A part with its sync marker put back
continue_part :: proc(message: []u8) -> []u8 {
	sync := CONTINUE_SYNC
	part := make([]u8, len(message) + 4)
	copy(part, message)
	copy(part[len(message):], sync[:])
	return part
}

// Reads `r` to `.EOF` in reads of `step` bytes
continue_read_all :: proc(r: ^deflate.Reader, out: ^[dynamic]u8, step: int) -> (err: compress.Error) {
	buf: [256]u8
	for {
		n, read_err := deflate.reader_read(r, buf[:min(step, len(buf))])
		append(out, ..buf[:n])
		if read_err == io.Error.EOF {
			return nil
		}
		if read_err != nil {
			return read_err
		}
	}
}

// Keeps the last progress report in `data`
continue_record_progress :: proc(p: compress.Progress, data: rawptr) -> bool {
	(^compress.Progress)(data)^ = p
	return false
}

@(test)
inflate_continue_python_vector :: proc(t: ^testing.T) {
	messages := [3][]u8{continue_vector_0[:], continue_vector_1[:], continue_vector_2[:]}
	for step in ([]int{1, 7, 256}) {
		empty: []u8
		ctx := compress.init_context_from_slice(&empty)
		r: deflate.Reader
		testing.expect_value(t, deflate.reader_init(&r, &ctx, .Raw), nil)
		defer deflate.reader_destroy(&r)

		for message, i in messages {
			part := continue_part(message)
			defer delete(part)
			testing.expect_value(t, deflate.reader_continue(&r, part), nil)
			out: [dynamic]u8
			defer delete(out)
			testing.expect_value(t, continue_read_all(&r, &out, step), nil)
			testing.expectf(t, string(out[:]) == continue_vector_text[i], "step %d, message %d: %q", step, i, string(out[:]))
		}
	}
}

// Parts from our own `Writer` (one stream, `writer_flush` after each), larger than the window and
// with a small chunk so the window slides, read back in several step sizes
@(test)
inflate_continue_writer_round_trip :: proc(t: ^testing.T) {
	g := Lz4_Test_Lcg{state = 0xc0de}
	text := lz4_test_lcg_text(&g, 400_000)
	defer delete(text)
	sizes := []int{0, 1, 63, 5_000, 40_000, 70_000, 1, 100_000, 3, 32_768, 65_536}

	for format in ([]deflate.Format{.Raw, .Raw64}) {
		packed: bytes.Buffer
		defer bytes.buffer_destroy(&packed)
		w: deflate.Writer
		testing.expect_value(t, deflate.writer_init(&w, bytes.buffer_to_stream(&packed), format), nil)
		defer deflate.writer_destroy(&w)

		parts: [dynamic][]u8
		defer {
			for p in parts {delete(p)}
			delete(parts)
		}
		at := 0
		for size in sizes {
			_, werr := deflate.writer_write(&w, text[at:][:size])
			testing.expect_value(t, werr, nil)
			testing.expect_value(t, deflate.writer_flush(&w), nil)
			flushed := bytes.buffer_to_bytes(&packed)
			testing.expect(t, deflate_writer_synced(flushed))
			append(&parts, continue_part(flushed[:len(flushed) - 4]))
			bytes.buffer_reset(&packed)
			at += size
		}

		for step in ([]int{1, 100, 256}) {
			empty: []u8
			ctx := compress.init_context_from_slice(&empty)
			r: deflate.Reader
			testing.expect_value(t, deflate.reader_init(&r, &ctx, format, options = {chunk_size = 1024}), nil)
			defer deflate.reader_destroy(&r)
			at = 0
			for part, i in parts {
				testing.expect_value(t, deflate.reader_continue(&r, part), nil)
				out: [dynamic]u8
				defer delete(out)
				testing.expect_value(t, continue_read_all(&r, &out, step), nil)
				testing.expectf(t, bytes.equal(out[:], text[at:][:sizes[i]]), "%v step %d part %d: %d bytes", format, step, i, len(out))
				at += sizes[i]
			}
		}
	}
}

// A part that ends inside a block is still an error, not a pause
@(test)
inflate_continue_truncated_part :: proc(t: ^testing.T) {
	cut := continue_vector_0[:30]
	empty: []u8
	ctx := compress.init_context_from_slice(&empty)
	r: deflate.Reader
	testing.expect_value(t, deflate.reader_init(&r, &ctx, .Raw), nil)
	defer deflate.reader_destroy(&r)
	testing.expect_value(t, deflate.reader_continue(&r, cut), nil)
	out: [dynamic]u8
	defer delete(out)
	testing.expect_value(t, continue_read_all(&r, &out, 256), compress.General_Error.Stream_Too_Short)
	// and the reader stays failed
	testing.expect_value(t, deflate.reader_continue(&r, continue_vector_1[:]), compress.General_Error.Stream_Too_Short)
}

// Without `reader_continue` a stream that ends at a block boundary is still too short, and a final
// block ends it; `reader_continue` can go on from there
@(test)
inflate_continue_opt_in :: proc(t: ^testing.T) {
	part := continue_part(continue_vector_0[:])
	defer delete(part)
	ctx := compress.init_context_from_slice(&part)
	r: deflate.Reader
	testing.expect_value(t, deflate.reader_init(&r, &ctx, .Raw), nil)
	defer deflate.reader_destroy(&r)
	out: [dynamic]u8
	defer delete(out)
	testing.expect_value(t, continue_read_all(&r, &out, 256), compress.General_Error.Stream_Too_Short)

	final: [dynamic]u8
	defer delete(final)
	testing.expect_value(t, deflate.compress_raw_to_dynamic(&final, transmute([]u8)continue_vector_text[0]), nil)
	next := continue_part(continue_vector_1[:])
	defer delete(next)
	last: compress.Progress
	ended := final[:]
	ended_ctx := compress.init_context_from_slice(&ended)
	e: deflate.Reader
	testing.expect_value(t, deflate.reader_init(&e, &ended_ctx, .Raw, options = {progress = continue_record_progress, progress_data = &last}), nil)
	defer deflate.reader_destroy(&e)
	clear(&out)
	testing.expect_value(t, continue_read_all(&e, &out, 256), nil)
	testing.expect_value(t, string(out[:]), continue_vector_text[0])
	testing.expect_value(t, deflate.reader_continue(&e, next), nil)
	clear(&out)
	testing.expect_value(t, continue_read_all(&e, &out, 256), nil)
	testing.expect_value(t, string(out[:]), continue_vector_text[1])
	testing.expect_value(t, last.bytes_in, i64(len(final) + len(next)))
}

@(test)
inflate_continue_rejected :: proc(t: ^testing.T) {
	empty: []u8
	{
		// zlib (a header only)
		header := [?]u8{0x78, 0x9c}
		data := header[:]
		ctx := compress.init_context_from_slice(&data)
		r: deflate.Reader
		testing.expect_value(t, deflate.reader_init(&r, &ctx, .Zlib), nil)
		testing.expect_value(t, deflate.reader_continue(&r, empty), compress.General_Error.Incompatible_Options)
		deflate.reader_destroy(&r)
	}
	{
		// with the declared size
		ctx := compress.init_context_from_slice(&empty)
		r: deflate.Reader
		testing.expect_value(t, deflate.reader_init(&r, &ctx, .Raw, expected_output_size = 10), nil)
		testing.expect_value(t, deflate.reader_continue(&r, empty), compress.General_Error.Incompatible_Options)
		deflate.reader_destroy(&r)
	}
	{
		// in the middle of a part: its input isn't used up yet
		part := continue_part(continue_vector_0[:])
		defer delete(part)
		ctx := compress.init_context_from_slice(&empty)
		r: deflate.Reader
		testing.expect_value(t, deflate.reader_init(&r, &ctx, .Raw), nil)
		defer deflate.reader_destroy(&r)
		testing.expect_value(t, deflate.reader_continue(&r, part), nil)
		testing.expect_value(t, deflate.reader_continue(&r, part), compress.General_Error.Incompatible_Options)
		// Once the part is decoded (here in one go) the next one may come before all of the output
		// is read; that output is read first
		buf: [8]u8
		n, _ := deflate.reader_read(&r, buf[:])
		testing.expect_value(t, n, 8)
		next := continue_part(continue_vector_1[:])
		defer delete(next)
		testing.expect_value(t, deflate.reader_continue(&r, next), nil)
		out: [dynamic]u8
		defer delete(out)
		testing.expect_value(t, continue_read_all(&r, &out, 256), nil)
		rest := len(continue_vector_text[0]) - 8
		testing.expect_value(t, len(out), rest + len(continue_vector_text[1]))
		if len(out) == rest + len(continue_vector_text[1]) {
			testing.expect_value(t, string(out[:rest]), continue_vector_text[0][8:])
			testing.expect_value(t, string(out[rest:]), continue_vector_text[1])
		}
	}
	{
		// a stream context
		data := continue_vector_0[:]
		src: bytes.Reader
		bytes.reader_init(&src, data)
		ctx, cerr := compress.init_context(bytes.reader_to_stream(&src))
		testing.expect_value(t, cerr, nil)
		defer compress.destroy_context(&ctx)
		r: deflate.Reader
		testing.expect_value(t, deflate.reader_init(&r, &ctx, .Raw), nil)
		defer deflate.reader_destroy(&r)
		testing.expect_value(t, deflate.reader_continue(&r, empty), compress.General_Error.Incompatible_Options)
	}
}

// `max_output_size` caps the total over all parts
@(test)
inflate_continue_total_limit :: proc(t: ^testing.T) {
	empty: []u8
	ctx := compress.init_context_from_slice(&empty)
	r: deflate.Reader
	testing.expect_value(t, deflate.reader_init(&r, &ctx, .Raw, options = {max_output_size = 100}), nil)
	defer deflate.reader_destroy(&r)
	for message, i in ([][]u8{continue_vector_0[:], continue_vector_1[:]}) {
		part := continue_part(message)
		defer delete(part)
		testing.expect_value(t, deflate.reader_continue(&r, part), nil)
		out: [dynamic]u8
		defer delete(out)
		err := continue_read_all(&r, &out, 256)
		if i == 0 {
			testing.expect_value(t, err, nil)
		} else {
			testing.expect_value(t, err, compress.General_Error.Output_Too_Short)
		}
	}
}

// Progress counts each part's input once, also after a final block, and the total is unknown
@(test)
inflate_continue_progress :: proc(t: ^testing.T) {
	first := transmute([]u8)continue_vector_text[0]
	final: [dynamic]u8
	defer delete(final)
	testing.expect_value(t, deflate.compress_raw_to_dynamic(&final, first), nil)
	part0 := continue_part(continue_vector_0[:])
	defer delete(part0)
	part1 := continue_part(final[:]) // the `00 00 ff ff` after the final block isn't input
	defer delete(part1)
	part2 := continue_part(continue_vector_1[:])
	defer delete(part2)

	last: compress.Progress
	empty: []u8
	ctx := compress.init_context_from_slice(&empty)
	r: deflate.Reader
	testing.expect_value(t, deflate.reader_init(&r, &ctx, .Raw, options = {progress = continue_record_progress, progress_data = &last}), nil)
	defer deflate.reader_destroy(&r)
	for part in ([][]u8{part0, part1, part2}) {
		testing.expect_value(t, deflate.reader_continue(&r, part), nil)
		out: [dynamic]u8
		defer delete(out)
		testing.expect_value(t, continue_read_all(&r, &out, 256), nil)
	}
	testing.expect_value(t, last.bytes_in, i64(len(part0) + len(final) + len(part2)))
	testing.expect_value(t, last.bytes_out, i64(2 * len(continue_vector_text[0]) + len(continue_vector_text[1])))
	testing.expect_value(t, last.total_in, -1)
}

// Blocks after a final block in the same part are decoded too, and are history for the next part
@(test)
inflate_continue_blocks_after_final :: proc(t: ^testing.T) {
	final: [dynamic]u8
	defer delete(final)
	testing.expect_value(t, deflate.compress_raw_to_dynamic(&final, transmute([]u8)continue_vector_text[0]), nil)
	bare := continue_part(final[:])
	defer delete(bare)
	back := continue_part(continue_vector_1[:])
	defer delete(back)

	parts := [][]u8{
		// stored: final "Hello", then " world", then the sync flush
		{0x01, 0x05, 0x00, 0xfa, 0xff, 'H', 'e', 'l', 'l', 'o', 0x00, 0x06, 0x00, 0xf9, 0xff, ' ', 'w', 'o', 'r', 'l', 'd', 0x00, 0x00, 0x00, 0xff, 0xff},
		// RFC 7692 7.2.3.4: a final fixed block, padded, and the empty block's header byte
		{0xf3, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff},
		// RFC 7692 7.2.3.2: "Hello" as a back-reference
		{0xf2, 0x00, 0x11, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff},
		// a final block with only the receiver's `00 00 ff ff` after it, which is dropped
		bare,
		// the Python vector's second message refers back into the same text
		back,
	}
	texts := []string{"Hello world", "Hello", "Hello", continue_vector_text[0], continue_vector_text[1]}
	for format in ([]deflate.Format{.Raw, .Raw64}) {
		for step in ([]int{1, 5, 256}) {
			empty: []u8
			ctx := compress.init_context_from_slice(&empty)
			r: deflate.Reader
			testing.expect_value(t, deflate.reader_init(&r, &ctx, format), nil)
			defer deflate.reader_destroy(&r)
			for part, i in parts {
				testing.expect_value(t, deflate.reader_continue(&r, part), nil)
				out: [dynamic]u8
				defer delete(out)
				testing.expect_value(t, continue_read_all(&r, &out, step), nil)
				testing.expectf(t, string(out[:]) == texts[i], "%v, step %d, part %d: %q", format, step, i, string(out[:]))
			}
		}
	}

	// anything else after a final block is an error, not dropped
	empty: []u8
	ctx := compress.init_context_from_slice(&empty)
	r: deflate.Reader
	testing.expect_value(t, deflate.reader_init(&r, &ctx, .Raw), nil)
	defer deflate.reader_destroy(&r)
	testing.expect_value(t, deflate.reader_continue(&r, []u8{0x01, 0x01, 0x00, 0xfe, 0xff, 'x', 0x07}), nil)
	out: [dynamic]u8
	defer delete(out)
	testing.expect_value(t, continue_read_all(&r, &out, 256), deflate.Deflate_Error.BType_3)
	testing.expect_value(t, string(out[:]), "x")
}

// A caller that knows the length may stop at the last byte of output, without reading the `.EOF`,
// wherever that falls in the window; the part isn't needed any more then
@(test)
inflate_continue_exact_length :: proc(t: ^testing.T) {
	CHUNK :: 1024
	HIGH_WATER :: 32_768 + CHUNK // where the window slides
	g := Lz4_Test_Lcg{state = 0xc0de}
	text := lz4_test_lcg_text(&g, 40_000)
	defer delete(text)

	for size in ([]int{1, HIGH_WATER - 1, HIGH_WATER, HIGH_WATER + 1, HIGH_WATER + 300, 40_000}) {
		packed: bytes.Buffer
		defer bytes.buffer_destroy(&packed)
		w: deflate.Writer
		testing.expect_value(t, deflate.writer_init(&w, bytes.buffer_to_stream(&packed), .Raw), nil)
		defer deflate.writer_destroy(&w)

		empty: []u8
		ctx := compress.init_context_from_slice(&empty)
		r: deflate.Reader
		testing.expect_value(t, deflate.reader_init(&r, &ctx, .Raw, options = {chunk_size = CHUNK}), nil)
		defer deflate.reader_destroy(&r)

		out := make([]u8, size)
		defer delete(out)
		for part in 0 ..< 3 {
			_, werr := deflate.writer_write(&w, text[:size])
			testing.expect_value(t, werr, nil)
			testing.expect_value(t, deflate.writer_flush(&w), nil)
			input := bytes.buffer_to_bytes(&packed)
			cerr := deflate.reader_continue(&r, input)
			testing.expectf(t, cerr == nil, "size %d, part %d: %v", size, part, cerr)
			if cerr != nil {
				break
			}
			n, rerr := deflate.reader_read(&r, out)
			testing.expect_value(t, rerr, nil)
			testing.expectf(t, n == size && bytes.equal(out, text[:size]), "size %d, part %d: %d bytes", size, part, n)
			for &b in input {
				b = 0xff
			}
			bytes.buffer_reset(&packed)
		}
	}
}
