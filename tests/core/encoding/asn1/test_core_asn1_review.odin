package test_core_asn1

import "core:bytes"
import "core:encoding/asn1"
import "core:fmt"
import "core:math/rand"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

@(private = "file")
review_instant :: proc(y, m, d, h, mi, s: int) -> time.Time {
	t, ok := time.datetime_to_time(y, m, d, h, mi, s)
	assert(ok)
	return t
}

@(test)
test_review_round_trip :: proc(t: ^testing.T) {
	oid := []byte{0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01}
	inner_der := []byte{0x02, 0x01, 0x07}
	at_utc := review_instant(2026, 11, 30, 23, 59, 58)
	at_gen := review_instant(2150, 2, 28, 1, 2, 3)
	wrapped := []asn1.Value{asn1.integer_unsigned({0x05})}
	explicit := []asn1.Value{asn1.boolean(true)}
	set_items := []asn1.Value{asn1.null()}
	children := []asn1.Value{
		asn1.boolean(false),
		asn1.integer_unsigned({0x00, 0x00, 0x80, 0x01}),
		asn1.integer_raw({0xFF, 0x7F}),
		asn1.octet_string({0xDE, 0xAD}),
		asn1.octet_string_wrap(wrapped),
		asn1.null(),
		asn1.object_identifier(oid),
		asn1.bit_string_octets({0x01, 0x02}),
		asn1.bit_string_wrap(wrapped),
		asn1.utc_time(at_utc),
		asn1.generalized_time(at_gen),
		asn1.time(at_utc),
		asn1.time(at_gen),
		asn1.context_primitive(2, {0x61, 0x62}),
		asn1.context_explicit(0, explicit),
		asn1.set(set_items),
		asn1.raw(inner_der),
		asn1.primitive(asn1.universal(.UTF8_String), {0x68, 0x69}),
	}
	der, err := asn1.marshal(asn1.sequence(children))
	testing.expect_value(t, err, asn1.Error.None)
	defer delete(der)
	testing.expect_value(t, len(der), asn1.encoded_len(asn1.sequence(children)))

	top: asn1.Cursor
	asn1.cursor_init(&top, der)
	c, serr := asn1.read_sequence(&top)
	testing.expect_value(t, serr, asn1.Error.None)
	testing.expect_value(t, asn1.done(&top), asn1.Error.None)

	b, berr := asn1.read_boolean(&c)
	testing.expect(t, berr == .None && !b)
	mag, merr := asn1.read_unsigned_integer_bytes(&c)
	testing.expect(t, merr == .None && bytes.equal(mag, {0x80, 0x01}), "integer_unsigned")
	i, ierr := asn1.read_i64(&c)
	testing.expect(t, ierr == .None && i == -129, "integer_raw")
	os, oerr := asn1.read_octet_string(&c)
	testing.expect(t, oerr == .None && bytes.equal(os, {0xDE, 0xAD}), "octet_string")
	ow, owerr := asn1.read_octet_string(&c)
	testing.expect(t, owerr == .None && bytes.equal(ow, {0x02, 0x01, 0x05}), "octet_string_wrap")
	testing.expect_value(t, asn1.read_null(&c), asn1.Error.None)
	o, oiderr := asn1.read_oid(&c)
	testing.expect(t, oiderr == .None && bytes.equal(o, oid), "object_identifier")
	bits, bserr := asn1.read_bit_string_octets(&c)
	testing.expect(t, bserr == .None && bytes.equal(bits, {0x01, 0x02}), "bit_string_octets")
	bw, bwerr := asn1.read_bit_string_octets(&c)
	testing.expect(t, bwerr == .None && bytes.equal(bw, {0x02, 0x01, 0x05}), "bit_string_wrap")
	for want in ([]time.Time{at_utc, at_gen, at_utc, at_gen}) {
		got, terr := asn1.read_time(&c)
		testing.expect(t, terr == .None && time.to_unix_seconds(got) == time.to_unix_seconds(want), "time")
	}
	cp, cperr := asn1.expect(&c, asn1.context_specific(2, false))
	testing.expect(t, cperr == .None && string(cp) == "ab", "context_primitive")
	ce, present, ceerr := asn1.read_explicit(&c, 0)
	testing.expect(t, ceerr == .None && present, "context_explicit")
	eb, eberr := asn1.read_boolean(&ce)
	testing.expect(t, eberr == .None && eb && asn1.done(&ce) == .None, "context_explicit content")
	st, sterr := asn1.read_set(&c)
	testing.expect(t, sterr == .None && asn1.read_null(&st) == .None && asn1.done(&st) == .None, "set")
	r, rerr := asn1.read_i64(&c)
	testing.expect(t, rerr == .None && r == 7, "raw")
	u, uerr := asn1.expect(&c, asn1.universal(.UTF8_String))
	testing.expect(t, uerr == .None && string(u) == "hi", "primitive")
	testing.expect_value(t, asn1.done(&c), asn1.Error.None)
}

@(test)
test_review_short_buffers :: proc(t: ^testing.T) {
	kids := []asn1.Value{asn1.integer_unsigned({0xFF}), asn1.octet_string(make([]byte, 200, context.temp_allocator)), asn1.time(review_instant(2077, 1, 2, 3, 4, 5))}
	v := asn1.sequence(kids)
	want, err := asn1.marshal(v)
	testing.expect_value(t, err, asn1.Error.None)
	defer delete(want)
	buf := make([]byte, len(want) + 4)
	defer delete(buf)
	for size in 0 ..= len(buf) {
		slice.fill(buf, 0xAA)
		n, eerr := asn1.encode(v, buf[:size])
		if size < len(want) {
			testing.expectf(t, eerr == .Buffer_Too_Small && n == 0, "size %d: %v %d", size, eerr, n)
			testing.expectf(t, slice.all_of(buf, 0xAA), "size %d: wrote into a short buffer", size)
		} else {
			testing.expectf(t, eerr == .None && n == len(want) && bytes.equal(buf[:n], want), "size %d: %v %d", size, eerr, n)
			testing.expectf(t, slice.all_of(buf[n:], 0xAA), "size %d: wrote past the encoding", size)
		}
	}
}

@(private = "file")
padded_less :: proc(a, b: []byte) -> bool {
	for i in 0 ..< max(len(a), len(b)) {
		x := a[i] if i < len(a) else 0
		y := b[i] if i < len(b) else 0
		if x != y {
			return x < y
		}
	}
	return false
}

@(test)
test_review_set_of_order :: proc(t: ^testing.T) {
	for _ in 0 ..< 500 {
		n := 2 + rand.int_max(6)
		contents := make([][]byte, n, context.temp_allocator)
		kids := make([]asn1.Value, n, context.temp_allocator)
		for &k, i in kids {
			contents[i] = make([]byte, rand.int_max(4), context.temp_allocator)
			for &b in contents[i] {
				b = u8(rand.int_max(3))
			}
			switch rand.int_max(3) {
			case 0: k = asn1.octet_string(contents[i])
			case 1: k = asn1.integer_unsigned(contents[i])
			case 2: k = asn1.raw(contents[i])
			}
		}
		encs := make([][]byte, n, context.temp_allocator)
		for k, i in kids {
			e, err := asn1.marshal(k, context.temp_allocator)
			testing.expect_value(t, err, asn1.Error.None)
			encs[i] = e
		}
		slice.stable_sort_by(encs, padded_less)

		set, err := asn1.set_of(kids)
		testing.expect_value(t, err, asn1.Error.None)
		der, merr := asn1.marshal(set, context.temp_allocator)
		testing.expect_value(t, merr, asn1.Error.None)
		want := make([dynamic]byte, context.temp_allocator)
		for e in encs {
			append(&want, ..e)
		}
		testing.expectf(t, bytes.equal(der[len(der) - len(want):], want[:]), "set_of order: % x, want % x", der, want[:])
	}
}

@(private = "file")
encode_arc :: proc(b: ^[dynamic]byte, arc: u64) {
	groups: [10]byte
	n := 0
	for x := arc; ; x >>= 7 {
		groups[n] = byte(x & 0x7F)
		n += 1
		if x < 0x80 {
			break
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		append(b, groups[i] | (0x80 if i > 0 else 0))
	}
}

@(test)
test_review_oid_random :: proc(t: ^testing.T) {
	for _ in 0 ..< 2000 {
		arcs := make([dynamic]u64, context.temp_allocator)
		append(&arcs, u64(rand.int_max(3)))
		second := rand.uint64() >> uint(rand.int_max(64))
		if arcs[0] < 2 {
			second %= 40
		} else if second > max(u64) - 80 {
			second -= 80
		}
		append(&arcs, second)
		for _ in 0 ..< rand.int_max(6) {
			append(&arcs, rand.uint64() >> uint(rand.int_max(64)))
		}
		raw := make([dynamic]byte, context.temp_allocator)
		encode_arc(&raw, arcs[0] * 40 + arcs[1])
		for a in arcs[2:] {
			encode_arc(&raw, a)
		}
		got, err := asn1.oid_components(raw[:], context.temp_allocator)
		testing.expectf(t, err == .None && slice.equal(got, arcs[:]), "oid_components(% x) = %v %v, want %v", raw[:], got, err, arcs[:])
		parts := make([dynamic]string, context.temp_allocator)
		for a in arcs {
			append(&parts, fmt.tprint(a))
		}
		str, serr := asn1.oid_to_string(raw[:], context.temp_allocator)
		testing.expect_value(t, serr, asn1.Error.None)
		testing.expect_value(t, str, strings.join(parts[:], ".", context.temp_allocator))
	}

	interesting := [?]byte{0x00, 0x01, 0x7F, 0x80, 0x81, 0xFF}
	for _ in 0 ..< 5000 {
		raw := make([]byte, rand.int_max(8), context.temp_allocator)
		for &b in raw {
			b = interesting[rand.int_max(6)] if rand.int_max(2) == 0 else u8(rand.uint32())
		}
		enc := make([dynamic]byte, context.temp_allocator)
		append(&enc, 0x06, byte(len(raw)))
		append(&enc, ..raw)
		c: asn1.Cursor
		asn1.cursor_init(&c, enc[:])
		_, rerr := asn1.read_oid(&c)
		arcs, aerr := asn1.oid_components(raw, context.temp_allocator)
		str, serr := asn1.oid_to_string(raw, context.temp_allocator)
		if rerr != .None {
			testing.expectf(t, aerr == rerr && serr == rerr && arcs == nil && str == "", "% x: read_oid %v, oid_components %v, oid_to_string %v", raw, rerr, aerr, serr)
		} else {
			testing.expectf(t, aerr == serr && (aerr == .None || aerr == .Arc_Overflow), "% x: oid_components %v, oid_to_string %v", raw, aerr, serr)
		}
	}
}

@(test)
test_review_time_round_trip :: proc(t: ^testing.T) {
	lo := time.to_unix_seconds(review_instant(1678, 1, 1, 0, 0, 0))
	hi := time.to_unix_seconds(review_instant(2262, 1, 1, 0, 0, 0))
	for i in 0 ..< 20000 {
		secs := lo + rand.int63_max(hi - lo)
		if i % 4 == 0 {
			secs = time.to_unix_seconds(review_instant(1949 + rand.int_max(3) * 50, 12, 31, 23, 59, 59)) + rand.int63_max(3)
		}
		at := time.unix(secs, 0)
		der, err := asn1.marshal(asn1.time(at), context.temp_allocator)
		testing.expect_value(t, err, asn1.Error.None)
		y, _, _ := time.date(at)
		testing.expectf(t, (der[0] == 0x17) == (1950 <= y && y <= 2049), "%v written with tag %02x", at, der[0])
		c: asn1.Cursor
		asn1.cursor_init(&c, der)
		got, rerr := asn1.read_time(&c)
		testing.expectf(t, rerr == .None && time.to_unix_seconds(got) == secs, "%v read back as %v %v", at, got, rerr)
		gen, gerr := asn1.marshal(asn1.generalized_time(at), context.temp_allocator)
		testing.expect_value(t, gerr, asn1.Error.None)
		asn1.cursor_init(&c, gen)
		got, rerr = asn1.read_generalized_time(&c)
		testing.expectf(t, rerr == .None && time.to_unix_seconds(got) == secs, "generalized %v read back as %v %v", at, got, rerr)
	}
}

@(test)
test_review_length_limits :: proc(t: ^testing.T) {
	cases := []struct {
		input: []byte,
		want:  asn1.Error,
	}{
		{{0x04, 0x80}, .Invalid_Length},
		{{0x04, 0x85, 0x01, 0x00, 0x00, 0x00, 0x00}, .Invalid_Length},
		{{0x04, 0x81, 0x7F}, .Invalid_Length},
		{{0x04, 0x82, 0x00, 0xFF}, .Invalid_Length},
		{{0x04, 0x84, 0x7F, 0xFF, 0xFF, 0xFF}, .Truncated},
		{{0x04, 0x84, 0xFF, 0xFF, 0xFF, 0xFF}, .Truncated when size_of(int) == 8 else .Invalid_Length},
		{{0x04, 0x81, 0x80}, .Truncated},
	}
	for c in cases {
		r: asn1.Cursor
		asn1.cursor_init(&r, c.input)
		_, _, err := asn1.read_any(&r)
		testing.expectf(t, err == c.want, "% x: %v, want %v", c.input, err, c.want)
	}
}

@(test)
test_review_enter_errors :: proc(t: ^testing.T) {
	cases := []struct {
		input:                   []byte,
		sequence, set, explicit: asn1.Error,
	}{
		{{0x30, 0x01, 0x05, 0x00},       .None,           .Unexpected_Tag, .None},
		{{0x31, 0x02, 0x05, 0x00},       .Unexpected_Tag, .None,           .None},
		{{0xA0, 0x02, 0x05, 0x00},       .Unexpected_Tag, .Unexpected_Tag, .None},
		{{0x10, 0x00},                   .Unexpected_Tag, .Unexpected_Tag, .None},
		{{0x80, 0x01, 0x00},             .Unexpected_Tag, .Unexpected_Tag, .None},
		{{0x20, 0x00},                   .Unexpected_Tag, .Unexpected_Tag, .None},
		{{0x02, 0x01, 0x00},             .Unexpected_Tag, .Unexpected_Tag, .None},
		{{0x30, 0x05, 0x00},             .Truncated,      .Truncated,      .None},
		{{0x31, 0x81, 0x05, 0, 0, 0, 0}, .Invalid_Length, .Invalid_Length, .None},
		{{0xA0, 0x05, 0x00},             .Truncated,      .Truncated,      .Truncated},
		{{0xA0, 0x81, 0x01, 0x00},       .Invalid_Length, .Invalid_Length, .Invalid_Length},
		{{0xA0},                         .Truncated,      .Truncated,      .Truncated},
	}
	for c in cases {
		r: asn1.Cursor
		asn1.cursor_init(&r, c.input)
		seq, serr := asn1.read_sequence(&r)
		testing.expectf(t, serr == c.sequence && (serr == .None) == (len(seq.data) > 0), "read_sequence(% x): %v %v, want %v", c.input, seq, serr, c.sequence)
		asn1.cursor_init(&r, c.input)
		set, terr := asn1.read_set(&r)
		testing.expectf(t, terr == c.set && (terr == .None) == (len(set.data) > 0), "read_set(% x): %v %v, want %v", c.input, set, terr, c.set)

		asn1.cursor_init(&r, c.input)
		inner, present, eerr := asn1.read_explicit(&r, 0)
		want_present := c.input[0] == 0xA0 && c.explicit == .None
		testing.expectf(t, eerr == c.explicit && present == want_present && (len(inner.data) > 0) == present, "read_explicit(% x): %v %v %v, want %v", c.input, inner, present, eerr, c.explicit)
		testing.expectf(t, present || eerr != .None || r.pos == 0, "read_explicit(% x) consumed an absent element", c.input)
	}
}
