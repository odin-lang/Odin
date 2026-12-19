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

@(private="file")
fail_write_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	#partial switch mode {
	case .Write:
		return 0, .Unexpected_EOF
	case .Query:
		return io.query_utility({.Write, .Query})
	}
	return 0, .Unsupported
}

@(private="file")
Alphabet :: struct {
	enc: [64]byte,
	dec: [256]i8,
}

@(private="file")
alphabets :: proc() -> [2]Alphabet {
	return {
		{base64.ENC_TABLE,     base64.DEC_TABLE},
		{base64.ENC_URL_TABLE, base64.DEC_URL_TABLE},
	}
}

@(test)
test_review_tables :: proc(t: ^testing.T) {
	symbols := [2]string{
		"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/",
		"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_",
	}
	tables := alphabets()
	for &a, ai in tables {
		testing.expect_value(t, string(a.enc[:]), symbols[ai])
		for c in 0 ..< 256 {
			want := i8(strings.index_byte(symbols[ai], byte(c)))
			testing.expectf(t, a.dec[c] == want, "alphabet %d: dec[%d] = %d, want %d", ai, c, a.dec[c], want)
		}
	}
}

@(test)
test_review_paths_agree :: proc(t: ^testing.T) {
	data: [64]byte
	for &b, i in data {
		b = byte(i * 37 + 11)
	}

	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	w := strings.to_writer(&sb)

	buf: [128]byte
	for a, ai in alphabets() {
		for options in ([]base64.Encode_Options{{}, {.No_Padding}}) {
			for n in 0 ..= len(data) {
				encoded := base64.encode(data[:n], a.enc, options = options)
				defer delete(encoded)
				testing.expectf(t, len(encoded) == base64.encoded_len(data[:n], options), "alphabet %d %v n=%d: encoded_len", ai, options, n)

				into_buf, err := base64.encode_into_buf(buf[:], data[:n], a.enc, options)
				testing.expectf(t, err == nil && string(into_buf) == encoded, "alphabet %d %v n=%d: encode_into_buf %v", ai, options, n, err)

				strings.builder_reset(&sb)
				testing.expectf(t, base64.encode_into(w, data[:n], a.enc, options) == nil && strings.to_string(sb) == encoded, "alphabet %d %v n=%d: encode_into", ai, options, n)

				decoded, derr := base64.decode(encoded, a.dec)
				defer delete(decoded)
				testing.expectf(t, derr == nil && string(decoded) == string(data[:n]), "alphabet %d %v n=%d: decode %v", ai, options, n, derr)

				decoded_buf, berr := base64.decode_into_buf(buf[:], encoded, a.dec)
				testing.expectf(t, berr == nil && string(decoded_buf) == string(data[:n]), "alphabet %d %v n=%d: decode_into_buf %v", ai, options, n, berr)

				strings.builder_reset(&sb)
				testing.expectf(t, base64.decode_into(w, encoded, a.dec) == nil && strings.to_string(sb) == string(data[:n]), "alphabet %d %v n=%d: decode_into", ai, options, n)
			}
		}
	}
}

@(test)
test_review_decoded_len :: proc(t: ^testing.T) {
	data: [40]byte
	for &b, i in data {
		b = byte(i * 5 + 3)
	}

	for n in 0 ..= len(data) {
		padded := base64.encode(data[:n])
		defer delete(padded)
		raw := base64.encode(data[:n], options = {.No_Padding})
		defer delete(raw)

		cases := []struct {
			src:     string,
			options: base64.Decode_Options,
		}{
			{padded, {}},
			{padded, {.Strict}},
			{raw,    {}},
			{raw,    {.No_Padding}},
			{raw,    {.Strict, .No_Padding}},
		}
		for c in cases {
			length, err := base64.decoded_len(c.src, options = c.options)
			testing.expectf(t, err == nil && length == n, "decoded_len(%q, %v) = %d %v, want %d", c.src, c.options, length, err, n)
		}
	}

	length, err := base64.decoded_len("!!!!")
	testing.expect_value(t, length, 3)
	testing.expect_value(t, err, nil)

	_, err = base64.decoded_len("QUJDQ")
	testing.expect_value(t, err, base64.Decode_Error.Malformed_Quantum)

	_, err = base64.decoded_len("QQ", options = {.Strict})
	testing.expect_value(t, err, base64.Decode_Error.Invalid_Padding)

	_, err = base64.decoded_len("QR==", options = {.Strict})
	testing.expect_value(t, err, base64.Decode_Error.Non_Canonical)
}

@(test)
test_review_short_buffer :: proc(t: ^testing.T) {
	buf: [8]byte
	foo := "foo"
	f := "f"

	_, err := base64.encode_into_buf(buf[:3], transmute([]byte)foo)
	testing.expect(t, err == io.Error.Short_Buffer)
	_, err = base64.encode_into_buf(buf[:3], transmute([]byte)f)
	testing.expect(t, err == io.Error.Short_Buffer)
	encoded, eerr := base64.encode_into_buf(buf[:4], transmute([]byte)f)
	testing.expect(t, eerr == nil && string(encoded) == "Zg==")

	_, err = base64.decode_into_buf(buf[:2], "Zm9v")
	testing.expect(t, err == io.Error.Short_Buffer)
	decoded, derr := base64.decode_into_buf(buf[:3], "Zm9v")
	testing.expect(t, derr == nil && string(decoded) == "foo")
}

@(test)
test_review_writer_error :: proc(t: ^testing.T) {
	w := io.Writer{procedure = fail_write_proc}
	foo := "foo"
	testing.expect_value(t, base64.encode_into(w, transmute([]byte)foo), io.Error.Unexpected_EOF)
	testing.expect(t, base64.decode_into(w, "Zm9v") == io.Error.Unexpected_EOF)
}

@(test)
test_review_allocation_failure :: proc(t: ^testing.T) {
	failing := runtime.Allocator{fail_alloc, nil}
	foo := "foo"

	encoded, enc_err := base64.encode(transmute([]byte)foo, allocator = failing)
	testing.expect_value(t, enc_err, runtime.Allocator_Error.Out_Of_Memory)
	testing.expect_value(t, encoded, "")

	decoded, dec_err := base64.decode("Zm9v", allocator = failing)
	testing.expect(t, dec_err == runtime.Allocator_Error.Out_Of_Memory)
	testing.expect(t, decoded == nil)
}
