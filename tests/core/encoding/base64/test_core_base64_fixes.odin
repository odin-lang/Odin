package test_encoding_base64

import "base:runtime"
import "core:encoding/base64"
import "core:io"
import "core:strings"
import "core:testing"

@(private="file")
fail_alloc :: proc(allocator_data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	#partial switch mode {
	case .Free, .Free_All:
		return nil, nil
	}
	return nil, .Out_Of_Memory
}

// A slice of `n` bytes with no data behind it, for procedures that fail on its
// length before reading it.
@(private="file")
fake_slice :: proc(n: int) -> []byte {
	return transmute([]byte)runtime.Raw_Slice{nil, n}
}

@(private="file")
Write_Counter :: struct {
	calls: int,
	sb:    strings.Builder,
}

@(private="file")
write_counter_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	c := (^Write_Counter)(stream_data)
	#partial switch mode {
	case .Write:
		c.calls += 1
		strings.write_bytes(&c.sb, p)
		return i64(len(p)), nil
	case .Query:
		return io.query_utility({.Write, .Query})
	}
	return 0, .Unsupported
}

@(test)
test_fix_encoded_len_overflow :: proc(t: ^testing.T) {
	n := 536_870_912
	testing.expect_value(t, base64.encoded_len(fake_slice(n)), 715_827_884)
	testing.expect_value(t, base64.encoded_len(fake_slice(n), {.No_Padding}), 715_827_883)

	largest := max(int) / 4 * 3
	testing.expect_value(t, base64.encoded_len(fake_slice(largest)), largest / 3 * 4)
	testing.expect_value(t, base64.encoded_len(fake_slice(largest + 1)), max(int))
	testing.expect_value(t, base64.encoded_len(fake_slice(max(int))), max(int))
}

@(test)
test_fix_encode_huge_input :: proc(t: ^testing.T) {
	buf: [8]byte
	for n in ([]int{536_870_912, 1_073_741_825, max(int) / 4 * 3 + 1, max(int)}) {
		encoded, err := base64.encode_into_buf(buf[:], fake_slice(n))
		testing.expectf(t, err == io.Error.Short_Buffer && encoded == nil, "encode_into_buf(%d bytes): %v", n, err)
	}

	failing := runtime.Allocator{fail_alloc, nil}
	encoded, err := base64.encode(fake_slice(max(int) / 4 * 3 + 1), allocator = failing)
	testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
	testing.expect_value(t, encoded, "")
}

@(test)
test_fix_writer_chunks :: proc(t: ^testing.T) {
	data: [3000]byte
	for &b, i in data {
		b = byte(i * 7)
	}
	want := base64.encode(data[:])
	defer delete(want)

	c: Write_Counter
	strings.builder_init(&c.sb)
	defer strings.builder_destroy(&c.sb)
	w := io.Writer{procedure = write_counter_proc, data = &c}

	testing.expect_value(t, base64.encode_into(w, data[:]), nil)
	testing.expect_value(t, strings.to_string(c.sb), want)
	testing.expect_value(t, c.calls, 4)

	c.calls = 0
	strings.builder_reset(&c.sb)
	testing.expect_value(t, base64.decode_into(w, want), nil)
	testing.expect(t, strings.to_string(c.sb) == string(data[:]))
	testing.expect_value(t, c.calls, 3)
}

@(test)
test_fix_writer_chunk_boundaries :: proc(t: ^testing.T) {
	data: [2800]byte
	for &b, i in data {
		b = byte(i * 13 + 5)
	}

	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	w := strings.to_writer(&sb)

	for n in 0 ..= len(data) {
		for options in ([]base64.Encode_Options{{}, {.No_Padding}}) {
			want := base64.encode(data[:n], options = options)
			defer delete(want)

			strings.builder_reset(&sb)
			err := base64.encode_into(w, data[:n], options = options)
			if !testing.expectf(t, err == nil && strings.to_string(sb) == want, "encode_into(%d bytes, %v): %v", n, options, err) {
				return
			}

			strings.builder_reset(&sb)
			derr := base64.decode_into(w, want)
			if !testing.expectf(t, derr == nil && strings.to_string(sb) == string(data[:n]), "decode_into(%d chars, %v): %v", len(want), options, derr) {
				return
			}
		}
	}
}
