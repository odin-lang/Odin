package test_core_asn1

import "base:runtime"
import "core:encoding/asn1"
import "core:fmt"
import "core:testing"
import "core:time"
import "core:time/datetime"

@(private = "file")
fake :: proc(length: int) -> []byte {
	return transmute([]byte)runtime.Raw_Slice{nil, length}
}

@(private = "file")
tlv :: proc(tag: byte, content: string) -> []byte {
	b := make([dynamic]byte, context.temp_allocator)
	append(&b, tag, byte(len(content)))
	append(&b, content)
	return b[:]
}

@(private = "file")
instant :: proc(y, m, d, h, mi, s: int, nsec := 0) -> time.Time {
	t, ok := time.datetime_to_time(y, m, d, h, mi, s, nsec)
	assert(ok)
	return t
}

@(private = "file")
expect_rejected :: proc(t: ^testing.T, v: asn1.Value, want: asn1.Error, loc := #caller_location) {
	buf: [64]byte
	n, err := asn1.encode(v, buf[:])
	testing.expect_value(t, err, want, loc)
	testing.expect_value(t, n, 0, loc)
	out, merr := asn1.marshal(v)
	testing.expect_value(t, merr, want, loc)
	testing.expect(t, out == nil, "marshal returned bytes with an error", loc = loc)
	testing.expect_value(t, asn1.encoded_len(v), max(int), loc)
}

@(test)
test_fix_impossible_dates :: proc(t: ^testing.T) {
	for year in ([]int{1999, 2000, 2024, 2100}) {
		for month in 1 ..= 12 {
			for day in 1 ..= 32 {
				valid := datetime.validate(year, month, day) == .None
				want: i64
				if valid {
					want = time.to_unix_seconds(instant(year, month, day, 12, 0, 0))
				}
				c: asn1.Cursor
				asn1.cursor_init(&c, tlv(0x18, fmt.tprintf("%04d%02d%02d120000Z", year, month, day)))
				got, err := asn1.read_generalized_time(&c)
				testing.expectf(t, (err == .None) == valid, "%04d-%02d-%02d GeneralizedTime: %v", year, month, day, err)
				if valid {
					testing.expect_value(t, time.to_unix_seconds(got), want)
				}
				if year > 2049 {
					continue
				}
				asn1.cursor_init(&c, tlv(0x17, fmt.tprintf("%02d%02d%02d120000Z", year % 100, month, day)))
				got, err = asn1.read_utc_time(&c)
				testing.expectf(t, (err == .None) == valid, "%04d-%02d-%02d UTCTime: %v", year, month, day, err)
				if valid {
					testing.expect_value(t, time.to_unix_seconds(got), want)
				}
			}
		}
	}
	for s in ([]string{"990101240000Z", "990101236000Z", "990101235960Z", "991301000000Z", "990001000000Z", "990100000000Z"}) {
		c: asn1.Cursor
		asn1.cursor_init(&c, tlv(0x17, s))
		_, err := asn1.read_utc_time(&c)
		testing.expectf(t, err == .Invalid_Time, "%s: %v", s, err)
	}
}

@(test)
test_fix_oid_helpers :: proc(t: ^testing.T) {
	invalid := [][]byte{{}, {0x81}, {0x2A, 0x86}, {0x80, 0x01}, {0x2A, 0x80, 0x01}, {0x2A, 0xFF}}
	for raw in invalid {
		arcs, aerr := asn1.oid_components(raw)
		testing.expectf(t, aerr == .Invalid_Object_Identifier && arcs == nil, "oid_components(% x): %v %v", raw, arcs, aerr)
		str, serr := asn1.oid_to_string(raw)
		testing.expectf(t, serr == .Invalid_Object_Identifier && str == "", "oid_to_string(% x): %q %v", raw, str, serr)
	}

	valid := []struct {
		raw:  []byte,
		arcs: []u64,
		str:  string,
	}{
		{{0x00}, {0, 0}, "0.0"},
		{{0x27}, {0, 39}, "0.39"},
		{{0x28}, {1, 0}, "1.0"},
		{{0x4F}, {1, 39}, "1.39"},
		{{0x50}, {2, 0}, "2.0"},
		{{0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01}, {1, 2, 840, 113549, 1, 1, 1}, "1.2.840.113549.1.1.1"},
		{{0x88, 0x37, 0x03}, {2, 999, 3}, "2.999.3"},
		{{0x81, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F}, {2, max(u64) - 80}, "2.18446744073709551535"},
		{{0x2A, 0x81, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F}, {1, 2, max(u64)}, "1.2.18446744073709551615"},
	}
	for c in valid {
		arcs, aerr := asn1.oid_components(c.raw)
		testing.expect_value(t, aerr, asn1.Error.None)
		testing.expectf(t, slice_equal(arcs, c.arcs), "oid_components(% x) = %v, want %v", c.raw, arcs, c.arcs)
		delete(arcs)
		str, serr := asn1.oid_to_string(c.raw)
		testing.expect_value(t, serr, asn1.Error.None)
		testing.expect_value(t, str, c.str)
		delete(str)
	}

	overflow := []byte{0x2A, 0x82, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x00}
	arcs, aerr := asn1.oid_components(overflow)
	testing.expect_value(t, aerr, asn1.Error.Arc_Overflow)
	testing.expect(t, arcs == nil)
	str, serr := asn1.oid_to_string(overflow)
	testing.expect_value(t, serr, asn1.Error.Arc_Overflow)
	testing.expect_value(t, str, "")
}

@(private = "file")
slice_equal :: proc(a, b: []u64) -> bool {
	if len(a) != len(b) {
		return false
	}
	for x, i in a {
		if x != b[i] {
			return false
		}
	}
	return true
}

@(test)
test_fix_time_forms :: proc(t: ^testing.T) {
	cases := []struct {
		y, m, d, h, mi, s, nsec: int,
		tag:  byte,
		text: string,
	}{
		{1900, 1, 1, 0, 0, 0, 0,                0x18, "19000101000000Z"},
		{1949, 12, 31, 23, 59, 59, 0,           0x18, "19491231235959Z"},
		{1949, 12, 31, 23, 59, 59, 999_999_999, 0x18, "19491231235959Z"},
		{1950, 1, 1, 0, 0, 0, 0,                0x17, "500101000000Z"},
		{2049, 12, 31, 23, 59, 59, 999_999_999, 0x17, "491231235959Z"},
		{2050, 1, 1, 0, 0, 0, 0,                0x18, "20500101000000Z"},
	}
	for c in cases {
		der, err := asn1.marshal(asn1.time(instant(c.y, c.m, c.d, c.h, c.mi, c.s, c.nsec)))
		testing.expect_value(t, err, asn1.Error.None)
		testing.expectf(t, len(der) == 2 + len(c.text) && der[0] == c.tag && string(der[2:]) == c.text, "time(%v) wrote % x, want %02x %s", c, der, c.tag, c.text)
		cur: asn1.Cursor
		asn1.cursor_init(&cur, der)
		got, rerr := asn1.read_time(&cur)
		testing.expect_value(t, rerr, asn1.Error.None)
		testing.expect_value(t, time.to_unix_seconds(got), time.to_unix_seconds(instant(c.y, c.m, c.d, c.h, c.mi, c.s)))
		delete(der)
	}

	for at in ([]time.Time{instant(1949, 12, 31, 23, 59, 59, 500_000_000), instant(1940, 6, 1, 0, 0, 0), instant(2050, 1, 1, 0, 0, 0), instant(2060, 6, 1, 0, 0, 0)}) {
		expect_rejected(t, asn1.utc_time(at), .Invalid_Time)
		inner := []asn1.Value{asn1.null(), asn1.utc_time(at)}
		expect_rejected(t, asn1.sequence(inner), .Invalid_Time)
	}
}

@(test)
test_fix_high_tags :: proc(t: ^testing.T) {
	expect_rejected(t, asn1.context_primitive(31, {0xAB}), .Invalid_Tag)
	expect_rejected(t, asn1.context_explicit(255, {}), .Invalid_Tag)
	expect_rejected(t, asn1.primitive({.Private, false, max(u32)}, nil), .Invalid_Tag)
	inner := []asn1.Value{asn1.context_primitive(31, nil)}
	expect_rejected(t, asn1.sequence(inner), .Invalid_Tag)
	expect_rejected(t, asn1.bit_string_wrap(inner), .Invalid_Tag)

	der, err := asn1.marshal(asn1.context_primitive(30, {0xAB}))
	testing.expect_value(t, err, asn1.Error.None)
	testing.expectf(t, string(der) == "\x9E\x01\xAB", "context_primitive(30) wrote % x", der)
	delete(der)

	for input in ([][]byte{{0x9F, 0x1F, 0x00}, {0x1F, 0x1F, 0x00}, {0xBF, 0x81, 0x00, 0x00}, {0xDF, 0x80, 0x1F, 0x00}, {0x9F}}) {
		c: asn1.Cursor
		asn1.cursor_init(&c, input)
		_, perr := asn1.peek_tag(&c)
		testing.expectf(t, perr == .Invalid_Tag, "peek_tag(% x): %v", input, perr)
		_, _, rerr := asn1.read_any(&c)
		testing.expectf(t, rerr == .Invalid_Tag, "read_any(% x): %v", input, rerr)
		asn1.cursor_init(&c, input)
		_, present, eerr := asn1.read_explicit(&c, 31)
		testing.expectf(t, eerr == .Invalid_Tag && !present, "read_explicit(% x): %v %v", input, present, eerr)
	}
	c: asn1.Cursor
	asn1.cursor_init(&c, {0x9E, 0x01, 0xAB})
	tag, content, rerr := asn1.read_any(&c)
	testing.expect_value(t, rerr, asn1.Error.None)
	testing.expect_value(t, tag, asn1.Tag{.Context_Specific, false, 30})
	testing.expect_value(t, len(content), 1)
}

@(test)
test_fix_sizes :: proc(t: ^testing.T) {
	expect_rejected(t, asn1.octet_string(fake(max(int) - 3)), .Invalid_Length)
	expect_rejected(t, asn1.bit_string_octets(fake(max(int))), .Invalid_Length)

	gib := asn1.octet_string(fake(1 << 30))
	two := []asn1.Value{gib, gib}
	when size_of(int) == 4 {
		testing.expect_value(t, asn1.encoded_len(gib), 1 << 30 + 6)
		expect_rejected(t, asn1.sequence(two), .Invalid_Length)
		expect_rejected(t, asn1.octet_string(fake(max(int) - 5)), .Invalid_Length)
		testing.expect_value(t, asn1.encoded_len(asn1.octet_string(fake(max(int) - 6))), max(int))
	} else {
		testing.expect_value(t, asn1.encoded_len(asn1.sequence(two)), 2 * (1 << 30 + 6) + 6)
		testing.expect_value(t, asn1.encoded_len(asn1.octet_string(fake(int(max(u32))))), int(max(u32)) + 6)
		expect_rejected(t, asn1.octet_string(fake(int(max(u32)) + 1)), .Invalid_Length)
		expect_rejected(t, asn1.bit_string_octets(fake(int(max(u32)))), .Invalid_Length)
		four := []asn1.Value{gib, gib, gib, gib}
		expect_rejected(t, asn1.sequence(four), .Invalid_Length)
		nested := []asn1.Value{asn1.sequence(two), asn1.sequence(two)}
		expect_rejected(t, asn1.sequence(nested), .Invalid_Length)
	}

	small: [3]byte
	n, err := asn1.encode(asn1.octet_string(fake(1 << 30)), small[:])
	testing.expect_value(t, err, asn1.Error.Buffer_Too_Small)
	testing.expect_value(t, n, 0)
}
