package test_core_uuid

import "core:crypto"
import "core:encoding/uuid"
import "core:io"
import "core:strings"
import "core:testing"
import "core:time"

GREGORIAN_TO_UNIX_OFFSET :: 0x01B21DD213814000

RFC_TIME :: time.Time{_nsec = 1645557742000000000}

RFC_TIMESTAMP :: 0x1EC9414C232AB00

RFC_NODE :: [6]u8{0x9F, 0x6B, 0xDE, 0xCE, 0xD8, 0x46}

@(private="file")
EARLY_V7_MESSAGE :: "The version 7 UUID timestamp counts milliseconds since 1970-01-01, therefore no time before then."

@(private="file")
Stingy_Writer :: struct {
	sb:       strings.Builder,
	per_call: int,
	err:      io.Error,
}

@(private="file")
stingy_writer_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	w := (^Stingy_Writer)(stream_data)
	#partial switch mode {
	case .Write:
		k := min(len(p), w.per_call)
		strings.write_bytes(&w.sb, p[:k])
		return i64(k), w.err
	case .Query:
		return io.query_utility({.Write, .Query})
	}
	return 0, .Unsupported
}

@(test)
test_fix_v1_rfc_layout :: proc(t: ^testing.T) {
	buf: [uuid.EXPECTED_LENGTH]u8
	testing.expect_value(t, uuid.to_string(uuid.generate_v1(0x33C8, RFC_NODE, RFC_TIME), buf[:]), "c232ab00-9414-11ec-b3c8-9f6bdeced846")

	id, err := uuid.read("C232AB00-9414-11EC-B3C8-9F6BDECED846")
	testing.expect_value(t, err, nil)
	testing.expect_value(t, uuid.raw_time_v1(id), RFC_TIMESTAMP)
	got, ok := uuid.time_v1(id)
	testing.expect(t, ok && got == RFC_TIME, "time_v1 of RFC 9562 A.1")
	testing.expect_value(t, uuid.clock_seq(id), 0x33C8)
	testing.expect_value(t, uuid.node(id), RFC_NODE)
}

@(test)
test_fix_random_node_multicast_bit :: proc(t: ^testing.T) {
	context.random_generator = crypto.random_generator()
	for _ in 0 ..< 1000 {
		v1 := uuid.generate_v1(0)
		v6 := uuid.generate_v6()
		testing.expectf(t, uuid.node(v1)[0] & 1 == 1, "v1 random node without the multicast bit: %x", v1)
		testing.expectf(t, uuid.node(v6)[0] & 1 == 1, "v6 random node without the multicast bit: %x", v6)
	}
}

@(test)
test_fix_times_before_1970 :: proc(t: ^testing.T) {
	cases := []struct {
		ns, want: i64,
	}{
		{-1,   -100},
		{-100, -100},
		{-101, -200},
		{-150, -200},
		{-200, -200},
		{-201, -300},
	}
	node := [6]u8{}
	for c in cases {
		v1 := uuid.generate_v1(0, node, time.Time{_nsec = c.ns})
		v6 := uuid.generate_v6(0, node, time.Time{_nsec = c.ns})
		testing.expectf(t, uuid.raw_time_v1(v1) == u64(GREGORIAN_TO_UNIX_OFFSET + c.want / 100), "v1 at %d ns: raw %x", c.ns, uuid.raw_time_v1(v1))
		testing.expectf(t, uuid.raw_time_v6(v6) == u64(GREGORIAN_TO_UNIX_OFFSET + c.want / 100), "v6 at %d ns: raw %x", c.ns, uuid.raw_time_v6(v6))
		back1, ok1 := uuid.time_v1(v1)
		back6, ok6 := uuid.time_v6(v6)
		testing.expectf(t, ok1 && back1._nsec == c.want, "v1 at %d ns reads back as %d", c.ns, back1._nsec)
		testing.expectf(t, ok6 && back6._nsec == c.want, "v6 at %d ns reads back as %d", c.ns, back6._nsec)
	}
}

when !testing.INLINE {
	@(test)
	test_fix_v7_before_1970 :: proc(t: ^testing.T) {
		testing.expect_assert(t, EARLY_V7_MESSAGE)
		_ = uuid.generate_v7(time.Time{_nsec = -1})
	}

	@(test)
	test_fix_v7_with_counter_before_1970 :: proc(t: ^testing.T) {
		testing.expect_assert(t, EARLY_V7_MESSAGE)
		_ = uuid.generate_v7(0, time.Time{_nsec = -1_000_000})
	}
}

@(test)
test_fix_times_out_of_range :: proc(t: ^testing.T) {
	cases := []struct {
		id:      string,
		raw:     u64,
		version: int,
	}{
		{"ffffffff-ffff-1fff-bfff-ffffffffffff", 1 << 60 - 1, 1},
		{"00000000-0000-1000-8000-000000000000", 0,           1},
		{"ffffffff-ffff-6fff-bfff-ffffffffffff", 1 << 60 - 1, 6},
		{"00000000-0000-6000-8000-000000000000", 0,           6},
		{"ffffffff-ffff-7fff-bfff-ffffffffffff", 1 << 48 - 1, 7},
	}
	for c in cases {
		id, err := uuid.read(c.id)
		testing.expect_value(t, err, nil)
		got: time.Time
		ok:  bool
		raw: u64
		switch c.version {
		case 1:
			got, ok = uuid.time_v1(id)
			raw = uuid.raw_time_v1(id)
		case 6:
			got, ok = uuid.time_v6(id)
			raw = uuid.raw_time_v6(id)
		case 7:
			got, ok = uuid.time_v7(id)
			raw = uuid.raw_time_v7(id)
		}
		testing.expectf(t, !ok && got == {}, "time_v%d(%s): %v, %v", c.version, c.id, got, ok)
		testing.expectf(t, raw == c.raw, "raw_time_v%d(%s): %x", c.version, c.id, raw)
	}

	node := [6]u8{}
	earliest := uuid.generate_v1(0, node, time.Time{_nsec = min(i64)})
	got, ok := uuid.time_v1(earliest)
	testing.expectf(t, !ok && got == {}, "time_v1 of the earliest time.Time, floored: %v, %v", got, ok)
	got, ok = uuid.time_v1(uuid.generate_v1(0, node, time.Time{_nsec = min(i64) + 8}))
	testing.expectf(t, ok && got._nsec == min(i64) + 8, "time_v1 of the earliest whole interval: %v, %v", got, ok)

	in_range := transmute(uuid.Identifier)(u128be(max(i64) / 1e6) << 80)
	got, ok = uuid.time_v7(in_range)
	testing.expectf(t, ok && got._nsec == max(i64) / 1e6 * 1e6, "time_v7 of the last millisecond time.Time holds: %v, %v", got, ok)
	got, ok = uuid.time_v7(transmute(uuid.Identifier)(u128be(max(i64) / 1e6 + 1) << 80))
	testing.expectf(t, !ok && got == {}, "time_v7 past time.Time: %v, %v", got, ok)
}

@(test)
test_fix_stamp_v8_short_slices :: proc(t: ^testing.T) {
	buf: [uuid.EXPECTED_LENGTH]u8
	testing.expect_value(t, uuid.to_string(uuid.stamp_v8([]u8{}), buf[:]), "00000000-0000-8000-8000-000000000000")
	testing.expect_value(t, uuid.to_string(uuid.stamp_v8([]u8{1, 2, 3}), buf[:]), "01020300-0000-8000-8000-000000000000")
}

@(test)
test_fix_variant_every_value :: proc(t: ^testing.T) {
	for b in 0 ..< 256 {
		id: uuid.Identifier
		id[uuid.VARIANT_BYTE_INDEX] = u8(b)
		want: uuid.Variant_Type
		switch {
		case b >> 7 == 0b0:   want = .Reserved_Apollo_NCS
		case b >> 6 == 0b10:  want = .RFC_4122
		case b >> 5 == 0b110: want = .Reserved_Microsoft_COM
		case:                 want = .Reserved_Future
		}
		testing.expectf(t, uuid.variant(id) == want, "variant of octet 8 = %02x: %v, want %v", b, uuid.variant(id), want)
	}
	testing.expect_value(t, uuid.variant(transmute(uuid.Identifier)max(u128)), uuid.Variant_Type.Reserved_Future)
}

@(test)
test_fix_write_errors :: proc(t: ^testing.T) {
	id, _ := uuid.read("00112233-4455-6677-8899-aabbccddeeff")
	cases := []struct {
		per_call: int,
		err:      io.Error,
		want_err: io.Error,
		want:     string,
	}{
		{0,  nil,  .Short_Write, ""},
		{0,  .EOF, .EOF,         ""},
		{1,  nil,  nil,          "00112233-4455-6677-8899-aabbccddeeff"},
		{7,  nil,  nil,          "00112233-4455-6677-8899-aabbccddeeff"},
		{36, nil,  nil,          "00112233-4455-6677-8899-aabbccddeeff"},
	}
	for c in cases {
		w := Stingy_Writer{per_call = c.per_call, err = c.err}
		strings.builder_init(&w.sb)
		defer strings.builder_destroy(&w.sb)
		err := uuid.write(io.Writer{procedure = stingy_writer_proc, data = &w}, id)
		testing.expectf(t, err == c.want_err && strings.to_string(w.sb) == c.want, "write, %d bytes per call, %v: %v, %q", c.per_call, c.err, err, strings.to_string(w.sb))
	}
}
