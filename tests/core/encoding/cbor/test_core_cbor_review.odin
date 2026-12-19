package test_encoding_cbor

import "core:encoding/cbor"
import "core:encoding/json"
import "core:slice"
import "core:strings"
import "core:testing"

@(private="file")
unsupported :: proc(err: $E) -> bool {
	m := err.(Maybe(cbor.Unsupported_Type_Error)) or_return
	return m != nil
}

@(private="file")
Appendix_A :: struct {
	encoded:   string,
	diagnosed: string,
	preferred: bool,
}

@(private="file")
APPENDIX_A_SCALARS := [?]Appendix_A{
	{"\x00", "0", true},
	{"\x01", "1", true},
	{"\x0a", "10", true},
	{"\x17", "23", true},
	{"\x18\x18", "24", true},
	{"\x18\x19", "25", true},
	{"\x18\x64", "100", true},
	{"\x19\x03\xe8", "1000", true},
	{"\x1a\x00\x0f\x42\x40", "1000000", true},
	{"\x1b\x00\x00\x00\xe8\xd4\xa5\x10\x00", "1000000000000", true},
	{"\x1b\xff\xff\xff\xff\xff\xff\xff\xff", "18446744073709551615", true},
	{"\xc2\x49\x01\x00\x00\x00\x00\x00\x00\x00\x00", "2(h'010000000000000000')", true},
	{"\x3b\xff\xff\xff\xff\xff\xff\xff\xff", "-18446744073709551616", true},
	{"\xc3\x49\x01\x00\x00\x00\x00\x00\x00\x00\x00", "3(h'010000000000000000')", true},
	{"\x20", "-1", true},
	{"\x29", "-10", true},
	{"\x38\x63", "-100", true},
	{"\x39\x03\xe7", "-1000", true},
	{"\xf9\x00\x00", "0.0", true},
	{"\xf9\x80\x00", "-0.0", true},
	{"\xf9\x3c\x00", "1.0", true},
	{"\xfb\x3f\xf1\x99\x99\x99\x99\x99\x9a", "1.1", true},
	{"\xf9\x3e\x00", "1.5", true},
	{"\xf9\x7b\xff", "65504.0", true},
	{"\xfa\x47\xc3\x50\x00", "100000.0", true},
	{"\xfa\x7f\x7f\xff\xff", "3.4028234663852886e+38", true},
	{"\xfb\x7e\x37\xe4\x3c\x88\x00\x75\x9c", "1.0e+300", true},
	{"\xf9\x00\x01", "5.960464477539063e-8", true},
	{"\xf9\x04\x00", "0.00006103515625", true},
	{"\xf9\xc4\x00", "-4.0", true},
	{"\xfb\xc0\x10\x66\x66\x66\x66\x66\x66", "-4.1", true},
	{"\xf9\x7c\x00", "Infinity", true},
	{"\xf9\x7e\x00", "NaN", true},
	{"\xf9\xfc\x00", "-Infinity", true},
	{"\xfa\x7f\x80\x00\x00", "Infinity", false},
	{"\xfa\x7f\xc0\x00\x00", "NaN", false},
	{"\xfa\xff\x80\x00\x00", "-Infinity", false},
	{"\xfb\x7f\xf0\x00\x00\x00\x00\x00\x00", "Infinity", false},
	{"\xfb\x7f\xf8\x00\x00\x00\x00\x00\x00", "NaN", false},
	{"\xfb\xff\xf0\x00\x00\x00\x00\x00\x00", "-Infinity", false},
	{"\xf4", "false", true},
	{"\xf5", "true", true},
	{"\xf6", "null", true},
	{"\xf7", "undefined", true},
	{"\xf0", "simple(16)", true},
	{"\xf8\xff", "simple(255)", true},
	{"\xc0\x74" + "2013-03-21T20:04:00Z", `0("2013-03-21T20:04:00Z")`, true},
	{"\xc1\x1a\x51\x4b\x67\xb0", "1(1363896240)", true},
	{"\xc1\xfb\x41\xd4\x52\xd9\xec\x20\x00\x00", "1(1363896240.5)", true},
	{"\xd7\x44\x01\x02\x03\x04", "23(h'01020304')", true},
	{"\xd8\x18\x45\x64\x49\x45\x54\x46", "24(h'6449455446')", true},
	{"\xd8\x20\x76" + "http://www.example.com", `32("http://www.example.com")`, true},
	{"\x40", "h''", true},
	{"\x44\x01\x02\x03\x04", "h'01020304'", true},
	{"\x60", `""`, true},
	{"\x61\x61", `"a"`, true},
	{"\x64" + "IETF", `"IETF"`, true},
	{"\x62\x22\x5c", `"\"\\"`, true},
	{"\x62\xc3\xbc", `"ü"`, true},
	{"\x63\xe6\xb0\xb4", `"水"`, true},
	{"\x64\xf0\x90\x85\x91", `"𐅑"`, true},
}

@(private="file")
APPENDIX_A_CONTAINERS := [?]string{
	"\x80",
	"\x83\x01\x02\x03",
	"\x83\x01\x82\x02\x03\x82\x04\x05",
	"\x98\x19\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x18\x18\x19",
	"\xa0",
	"\xa2\x01\x02\x03\x04",
	"\xa2\x61\x61\x01\x61\x62\x82\x02\x03",
	"\x82\x61\x61\xa1\x61\x62\x61\x63",
	"\xa5\x61\x61\x61\x41\x61\x62\x61\x42\x61\x63\x61\x43\x61\x64\x61\x44\x61\x65\x61\x45",
}

@(private="file")
Appendix_A_Streamed :: struct {
	streamed: string,
	definite: string,
}

@(private="file")
APPENDIX_A_STREAMED := [?]Appendix_A_Streamed{
	{"\x5f\x42\x01\x02\x43\x03\x04\x05\xff", "\x45\x01\x02\x03\x04\x05"},
	{"\x7f\x65" + "strea" + "\x64" + "ming" + "\xff", "\x69" + "streaming"},
	{"\x9f\xff", "\x80"},
	{"\x9f\x01\x82\x02\x03\x9f\x04\x05\xff\xff", "\x83\x01\x82\x02\x03\x82\x04\x05"},
	{"\x9f\x01\x82\x02\x03\x82\x04\x05\xff", "\x83\x01\x82\x02\x03\x82\x04\x05"},
	{"\x83\x01\x82\x02\x03\x9f\x04\x05\xff", "\x83\x01\x82\x02\x03\x82\x04\x05"},
	{"\x83\x01\x9f\x02\x03\xff\x82\x04\x05", "\x83\x01\x82\x02\x03\x82\x04\x05"},
	{
		"\x9f\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x18\x18\x19\xff",
		"\x98\x19\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x18\x18\x19",
	},
	{"\xbf\x61\x61\x01\x61\x62\x9f\x02\x03\xff\xff", "\xa2\x61\x61\x01\x61\x62\x82\x02\x03"},
	{"\x82\x61\x61\xbf\x61\x62\x61\x63\xff", "\x82\x61\x61\xa1\x61\x62\x61\x63"},
	{"\xbf\x63" + "Fun" + "\xf5\x63" + "Amt" + "\x21\xff", "\xa2\x63" + "Fun" + "\xf5\x63" + "Amt" + "\x21"},
}

@(private="file")
APPENDIX_F := [?]string{
	"\x18", "\x19", "\x1a", "\x1b", "\x19\x01", "\x1a\x01\x02", "\x1b\x01\x02\x03\x04\x05\x06\x07",
	"\x38", "\x58", "\x78", "\x98", "\x9a\x01\xff\x00", "\xb8", "\xd8", "\xf8", "\xf9\x00", "\xfa\x00\x00", "\xfb\x00\x00\x00",
	"\x41", "\x61", "\x5a\xff\xff\xff\xff\x00", "\x5b\xff\xff\xff\xff\xff\xff\xff\xff\x01\x02\x03",
	"\x7a\xff\xff\xff\xff\x00", "\x7b\x7f\xff\xff\xff\xff\xff\xff\xff\x01\x02\x03",
	"\x81", "\x81\x81\x81\x81\x81\x81\x81\x81\x81", "\x82\x00", "\xa1", "\xa2\x01\x02", "\xa1\x00", "\xa2\x00\x00\x00",
	"\xc0",
	"\x5f\x41\x00", "\x7f\x61\x00",
	"\x9f", "\x9f\x01\x02", "\xbf", "\xbf\x01\x02\x01\x02", "\x81\x9f", "\x9f\x80\x00",
	"\x9f\x9f\x9f\x9f\x9f\xff\xff\xff\xff", "\x9f\x81\x9f\x81\x9f\x9f\xff\xff\xff",
	"\x1c", "\x1d", "\x1e", "\x3c", "\x3d", "\x3e", "\x5c", "\x5d", "\x5e", "\x7c", "\x7d", "\x7e",
	"\x9c", "\x9d", "\x9e", "\xbc", "\xbd", "\xbe", "\xdc", "\xdd", "\xde", "\xfc", "\xfd", "\xfe",
	"\xf8\x00", "\xf8\x01", "\xf8\x18", "\xf8\x1f",
	"\x5f\x00\xff", "\x5f\x21\xff", "\x5f\x61\x00\xff", "\x5f\x80\xff", "\x5f\xa0\xff", "\x5f\xc0\x00\xff", "\x5f\xe0\xff", "\x7f\x41\x00\xff",
	"\x5f\x5f\x41\x00\xff\xff", "\x7f\x7f\x61\x00\xff\xff",
	"\xff",
	"\x81\xff", "\x82\x00\xff", "\xa1\xff", "\xa1\xff\x00", "\xa1\x00\xff", "\xa2\x00\x00\xff", "\x9f\x81\xff", "\x9f\x82\x9f\x81\x9f\x9f\xff\xff\xff\xff",
	"\xbf\x00\xff", "\xbf\x00\x00\x00\xff",
	"\x1f", "\x3f", "\xdf",
}

@(test)
test_review_appendix_a_scalars :: proc(t: ^testing.T) {
	for c in APPENDIX_A_SCALARS {
		v, err := cbor.decode(c.encoded)
		defer cbor.destroy(v)
		testing.expectf(t, err == nil, "% x: %v", c.encoded, err)

		s, serr := cbor.to_diagnostic_format(v)
		testing.expectf(t, serr == nil && s == c.diagnosed, "% x: got %s, want %s", c.encoded, s, c.diagnosed)
		delete(s)

		data, eerr := cbor.encode_into_bytes(v, {.Deterministic_Int_Size})
		testing.expectf(t, eerr == nil && string(data) == c.encoded, "% x: shortest heads gave % x", c.encoded, data)
		delete(data)

		if c.preferred {
			small, serr2 := cbor.encode_into_bytes(v, cbor.ENCODE_SMALL)
			testing.expectf(t, serr2 == nil && string(small) == c.encoded, "% x: ENCODE_SMALL gave % x", c.encoded, small)
			delete(small)
		}
	}
}

@(test)
test_review_appendix_a_containers :: proc(t: ^testing.T) {
	for encoded in APPENDIX_A_CONTAINERS {
		v, err := cbor.decode(encoded)
		testing.expectf(t, err == nil, "% x: %v", encoded, err)
		for flags in ([?]cbor.Encoder_Flags{{.Deterministic_Int_Size}, cbor.ENCODE_SMALL}) {
			data, eerr := cbor.encode_into_bytes(v, flags)
			testing.expectf(t, eerr == nil && string(data) == encoded, "% x: %v gave % x", encoded, flags, data)
			delete(data)
		}
		cbor.destroy(v)
	}
	for c in APPENDIX_A_STREAMED {
		v, err := cbor.decode(c.streamed)
		testing.expectf(t, err == nil, "% x: %v", c.streamed, err)
		data, eerr := cbor.encode_into_bytes(v, {.Deterministic_Int_Size})
		testing.expectf(t, eerr == nil && string(data) == c.definite, "% x: gave % x, want % x", c.streamed, data, c.definite)
		delete(data)
		cbor.destroy(v)

		val: cbor.Value
		testing.expectf(t, cbor.unmarshal(c.streamed, &val) == nil, "% x into Value", c.streamed)
		cbor.destroy(val)
	}

	{
		S :: struct { Fun: bool, Amt: int }
		s: S
		testing.expect_value(t, cbor.unmarshal("\xbf\x63" + "Fun" + "\xf5\x63" + "Amt" + "\x21\xff", &s), nil)
		testing.expect_value(t, s, S{true, -2})
	}
	{
		S :: struct { a: int, b: [dynamic]int }
		s: S
		testing.expect_value(t, cbor.unmarshal("\xbf\x61\x61\x01\x61\x62\x9f\x02\x03\xff\xff", &s), nil)
		testing.expect_value(t, s.a, 1)
		testing.expect(t, slice.equal(s.b[:], []int{2, 3}))
		delete(s.b)
	}
	{
		a: [3][]int
		testing.expect_value(t, cbor.unmarshal("\x9f\x81\x01\x82\x02\x03\x9f\x04\x05\xff\xff", &a), nil)
		testing.expect(t, slice.equal(a[2], []int{4, 5}))
		for x in a {
			delete(x)
		}
	}
	{
		s: string
		testing.expect_value(t, cbor.unmarshal("\x7f\x65" + "strea" + "\x64" + "ming" + "\xff", &s), nil)
		testing.expect_value(t, s, "streaming")
		delete(s)
	}
}

@(test)
test_review_appendix_f_rejected :: proc(t: ^testing.T) {
	for input in APPENDIX_F {
		v, err := cbor.decode(input)
		testing.expectf(t, err != nil, "decode % x: no error", input)
		cbor.destroy(v)

		val: cbor.Value
		testing.expectf(t, cbor.unmarshal(input, &val) != nil, "unmarshal % x into Value: no error", input)
		cbor.destroy(val)
	}
}

@(test)
test_review_stream_encoding :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	w := strings.to_writer(&b)
	e := cbor.Encoder{cbor.ENCODE_SMALL, w, context.temp_allocator}

	{
		strings.builder_reset(&b)
		a, bb := cbor.Text("a"), cbor.Text("b")
		testing.expect_value(t, cbor.encode_stream_begin(w, .Map), nil)
		testing.expect_value(t, cbor.encode_stream_map_entry(e, &a, u8(1)), nil)
		testing.expect_value(t, cbor.encode_stream_map_entry(e, &bb, u8(2)), nil)
		testing.expect_value(t, cbor.encode_stream_end(w), nil)
		data := strings.to_string(b)
		testing.expect_value(t, data, "\xbf\x61\x61\x01\x61\x62\x02\xff")

		v, err := cbor.decode(data)
		m, is_map := v.(^cbor.Map)
		testing.expect(t, err == nil && is_map && len(m^) == 2)
		cbor.destroy(v)

		into_map: map[string]int
		testing.expect_value(t, cbor.unmarshal(data, &into_map), nil)
		testing.expect_value(t, len(into_map), 2)
		testing.expect_value(t, into_map["b"], 2)
		for k in into_map {
			delete(k)
		}
		delete(into_map)

		S :: struct { a, b: int }
		s: S
		testing.expect_value(t, cbor.unmarshal(data, &s), nil)
		testing.expect_value(t, s, S{1, 2})
	}
	{
		strings.builder_reset(&b)
		testing.expect_value(t, cbor.encode_stream_begin(w, .Array), nil)
		testing.expect_value(t, cbor.encode_stream_array_item(e, u8(1)), nil)
		testing.expect_value(t, cbor.encode_stream_array_item(e, u8(2)), nil)
		testing.expect_value(t, cbor.encode_stream_end(w), nil)
		data := strings.to_string(b)
		testing.expect_value(t, data, "\x9f\x01\x02\xff")

		a: [2]int
		testing.expect_value(t, cbor.unmarshal(data, &a), nil)
		testing.expect_value(t, a, [2]int{1, 2})
	}
	{
		strings.builder_reset(&b)
		testing.expect_value(t, cbor.encode_stream_begin(w, .Bytes), nil)
		testing.expect_value(t, cbor.encode_stream_bytes(e, {1, 2}), nil)
		testing.expect_value(t, cbor.encode_stream_bytes(e, {3}), nil)
		testing.expect_value(t, cbor.encode_stream_end(w), nil)
		data := strings.to_string(b)
		testing.expect_value(t, data, "\x5f\x42\x01\x02\x41\x03\xff")

		bytes: []byte
		testing.expect_value(t, cbor.unmarshal(data, &bytes), nil)
		testing.expect(t, slice.equal(bytes, []byte{1, 2, 3}))
		delete(bytes)
	}
	{
		strings.builder_reset(&b)
		testing.expect_value(t, cbor.encode_stream_begin(w, .Text), nil)
		testing.expect_value(t, cbor.encode_stream_text(e, "ab"), nil)
		testing.expect_value(t, cbor.encode_stream_text(e, "c"), nil)
		testing.expect_value(t, cbor.encode_stream_end(w), nil)
		data := strings.to_string(b)
		testing.expect_value(t, data, "\x7f\x62\x61\x62\x61\x63\xff")

		s: string
		testing.expect_value(t, cbor.unmarshal(data, &s), nil)
		testing.expect_value(t, s, "abc")
		delete(s)
	}
}

@(test)
test_review_json_round_trip :: proc(t: ^testing.T) {
	SRC :: `{"a":[1,2.5,"x",true,null],"b":{"c":-7}}`

	j, perr := json.parse_string(SRC, parse_integers = true)
	defer json.destroy_value(j)
	testing.expect_value(t, perr, nil)

	v, ferr := cbor.from_json(j)
	defer cbor.destroy(v)
	testing.expect_value(t, ferr, nil)

	back, terr := cbor.to_json(v)
	defer json.destroy_value(back)
	testing.expect_value(t, terr, nil)

	out, merr := json.marshal(back, {sort_maps_by_key = true})
	defer delete(out)
	testing.expect_value(t, merr, nil)
	testing.expect_value(t, string(out), SRC)
}

@(test)
test_review_base64_tag :: proc(t: ^testing.T) {
	S :: struct {
		b: []byte `cbor_tag:"base64"`,
		s: string `cbor_tag:"base64"`,
	}
	data, err := cbor.marshal(S{b = {1, 2, 3}, s = "hi"})
	defer delete(data)
	testing.expect_value(t, err, nil)
	testing.expect(t, strings.contains(string(data), "\x61\x62\xd8\x22\x64" + "AQID"))
	testing.expect(t, strings.contains(string(data), "\x61\x73\xd8\x22\x64" + "aGk="))

	back: S
	testing.expect_value(t, cbor.unmarshal(string(data), &back), nil)
	testing.expect(t, slice.equal(back.b, []byte{1, 2, 3}))
	testing.expect_value(t, back.s, "hi")
	delete(back.b)
	delete(back.s)

	fixed: struct { b: [3]byte `cbor_tag:"base64"` }
	fixed.b = {7, 7, 7}
	testing.expect_value(t, cbor.unmarshal("\xa1\x61\x62\xd8\x22\x64" + "AQ==", &fixed), nil)
	testing.expect_value(t, fixed.b, [3]byte{1, 0, 0})
}

@(test)
test_review_decoder_flags :: proc(t: ^testing.T) {
	{
		v, err := cbor.decode("\x9f\xff", {.Disallow_Streaming})
		testing.expect_value(t, err, cbor.Decode_Data_Error.Disallowed_Streaming)
		cbor.destroy(v)

		d: [dynamic]int
		testing.expect_value(t, cbor.unmarshal("\x9f\xff", &d, flags = {.Disallow_Streaming}), cbor.Decode_Data_Error.Disallowed_Streaming)
		delete(d)
	}
	{
		s: []int
		testing.expect_value(t, cbor.unmarshal("\x83\x01\x02\x03", &s, flags = {.Trusted_Input}), nil)
		testing.expect(t, slice.equal(s, []int{1, 2, 3}))
		delete(s)
	}
	{
		d: [dynamic]int
		testing.expect_value(t, cbor.unmarshal("\x9f\x01\x02\x03\xff", &d, flags = {.Shrink_Excess}), nil)
		testing.expect_value(t, len(d), 3)
		testing.expect_value(t, cap(d), 3)
		delete(d)
	}
}

@(test)
test_review_encoder_flags :: proc(t: ^testing.T) {
	a, bb := cbor.Text("a"), cbor.Text("bb")
	m := cbor.Map{{&bb, u8(1)}, {&a, u8(2)}}

	Case :: struct { v: cbor.Value, flags: cbor.Encoder_Flags, want: string }
	cases := [?]Case{
		{u64(1), {}, "\x1b\x00\x00\x00\x00\x00\x00\x00\x01"},
		{u64(1), {.Deterministic_Int_Size}, "\x01"},
		{f64(1), {}, "\xfb\x3f\xf0\x00\x00\x00\x00\x00\x00"},
		{f64(1), {.Deterministic_Float_Size}, "\xf9\x3c\x00"},
		{u8(1), {.Self_Described_CBOR}, "\xd9\xd9\xf7\x01"},
		{&m, {.Deterministic_Int_Size}, "\xa2\x62\x62\x62\x01\x61\x61\x02"},
		{&m, {.Deterministic_Int_Size, .Deterministic_Map_Sorting}, "\xa2\x61\x61\x02\x62\x62\x62\x01"},
	}
	for c in cases {
		data, err := cbor.encode_into_bytes(c.v, c.flags)
		testing.expectf(t, err == nil && string(data) == c.want, "%v: got % x, want % x", c.flags, data, c.want)
		delete(data)
	}
}

@(test)
test_review_integer_into_float_rejected :: proc(t: ^testing.T) {
	f: f64
	testing.expect(t, unsupported(cbor.unmarshal("\x01", &f)))
	testing.expect(t, unsupported(cbor.unmarshal("\x20", &f)))
}
