package test_core_uuid

import "base:runtime"
import "core:crypto"
import "core:crypto/hash"
import "core:encoding/uuid"
import uuid_legacy "core:encoding/uuid/legacy"
import "core:strings"
import "core:testing"
import "core:time"

@(private="file")
lower :: proc(s: []u8) {
	for &c in s {
		if c >= 'A' && c <= 'F' {
			c += 'a' - 'A'
		}
	}
}

@(test)
test_review_rfc_vectors :: proc(t: ^testing.T) {
	context.random_generator = crypto.random_generator()
	buf: [uuid.EXPECTED_LENGTH]u8

	v3 := uuid_legacy.generate_v3(uuid.Namespace_DNS, "www.example.com")
	testing.expect_value(t, uuid.to_string(v3, buf[:]), "5df41881-3aed-3515-88a7-2f4a814cf09e")
	v5 := uuid_legacy.generate_v5(uuid.Namespace_DNS, "www.example.com")
	testing.expect_value(t, uuid.to_string(v5, buf[:]), "2ed6657d-e927-568b-95e1-2665a8aea6a2")

	v6 := uuid.generate_v6(0x33C8, RFC_NODE, RFC_TIME)
	testing.expect_value(t, uuid.to_string(v6, buf[:]), "1ec9414c-232a-6b00-b3c8-9f6bdeced846")
	testing.expect_value(t, uuid.raw_time_v6(v6), RFC_TIMESTAMP)
	v6_time, v6_ok := uuid.time_v6(v6)
	testing.expect(t, v6_ok && v6_time == RFC_TIME, "time_v6 of RFC 9562 A.5")

	v7_time := time.Time{_nsec = 0x017F22E279B0 * 1e6}
	v7 := uuid.generate_v7(0xCC3, v7_time)
	testing.expect_value(t, uuid.to_string(v7, buf[:])[:19], "017f22e2-79b0-7cc3-")
	testing.expect_value(t, uuid.variant(v7), uuid.Variant_Type.RFC_4122)
	rfc_v7, err := uuid.read("017F22E2-79B0-7CC3-98C4-DC0C0C07398F")
	testing.expect_value(t, err, nil)
	testing.expect_value(t, uuid.raw_time_v7(rfc_v7), 0x017F22E279B0)
	testing.expect_value(t, uuid.counter_v7(rfc_v7), 0xCC3)
	rfc_v7_time, rfc_v7_ok := uuid.time_v7(rfc_v7)
	testing.expect(t, rfc_v7_ok && rfc_v7_time == v7_time, "time_v7 of RFC 9562 A.6")

	v8 := uuid.stamp_v8(0x2489E9AD2EE28E008EC932D5F69181C0)
	testing.expect_value(t, uuid.to_string(v8, buf[:]), "2489e9ad-2ee2-8e00-8ec9-32d5f69181c0")
}

@(test)
test_review_nil_and_max :: proc(t: ^testing.T) {
	cases := []struct {
		text: string,
		id:   uuid.Identifier,
	}{
		{"00000000-0000-0000-0000-000000000000", {}},
		{"ffffffff-ffff-ffff-ffff-ffffffffffff", transmute(uuid.Identifier)max(u128)},
	}
	for c in cases {
		id, err := uuid.read(c.text)
		testing.expectf(t, err == nil && id == c.id, "read(%q): %x, %v", c.text, id, err)
		buf: [uuid.EXPECTED_LENGTH]u8
		testing.expect_value(t, uuid.to_string(c.id, buf[:]), c.text)
	}
}

@(test)
test_review_read_every_byte_everywhere :: proc(t: ^testing.T) {
	VALID :: "0123abcd-4567-89EF-ABCD-0123456789ef"
	for pos in 0 ..< len(VALID) {
		separator := pos == 8 || pos == 13 || pos == 18 || pos == 23
		for b in 0 ..< 256 {
			text: [uuid.EXPECTED_LENGTH]u8
			copy(text[:], VALID)
			text[pos] = u8(b)
			hex_digit := (b >= '0' && b <= '9') || (b >= 'a' && b <= 'f') || (b >= 'A' && b <= 'F')

			want_err: uuid.Read_Error
			switch {
			case separator && b != '-': want_err = .Invalid_Separator
			case !separator && !hex_digit: want_err = .Invalid_Hexadecimal
			}

			id, err := uuid.read(string(text[:]))
			if want_err != nil {
				testing.expectf(t, err == want_err && id == {}, "read(%q): %x, %v, want %v", text[:], id, err, want_err)
				continue
			}
			lower(text[:])
			buf: [uuid.EXPECTED_LENGTH]u8
			testing.expectf(t, err == nil && uuid.to_string(id, buf[:]) == string(text[:]), "read(%q): %x, %v", text[:], id, err)
		}
	}

	for text in ([]string{"", "0123abcd-4567-89ef-abcd-0123456789e", "0123abcd-4567-89ef-abcd-0123456789eff"}) {
		id, err := uuid.read(text)
		testing.expectf(t, err == .Invalid_Length && id == {}, "read(%q): %v", text, err)
	}
	id, err := uuid.read("g123abcd_4567-89ef-abcd-0123456789ef")
	testing.expectf(t, err == .Invalid_Separator && id == {}, "separators are checked before digits: %v", err)
}

@(test)
test_review_to_string :: proc(t: ^testing.T) {
	id, _ := uuid.read("00112233-4455-6677-8899-aabbccddeeff")
	want := "00112233-4455-6677-8899-aabbccddeeff"

	buf: [40]u8 = 'X'
	got := uuid.to_string(id, buf[:])
	testing.expect_value(t, got, want)
	testing.expect(t, raw_data(got) == raw_data(buf[:]), "to_string_buffer's result isn't in the buffer")
	testing.expect_value(t, string(buf[uuid.EXPECTED_LENGTH:]), "XXXX")

	allocated, alloc_err := uuid.to_string(id)
	testing.expect(t, alloc_err == nil && allocated == want, "to_string_allocated")
	delete(allocated)

	failed, failed_err := uuid.to_string(id, runtime.nil_allocator())
	testing.expect(t, failed_err == .Out_Of_Memory && failed == "", "to_string_allocated with a failing allocator")

	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	uuid.unsafe_write(strings.to_writer(&sb), id)
	testing.expect_value(t, strings.to_string(sb), want)
}

@(test)
test_review_clock_seq_and_node :: proc(t: ^testing.T) {
	for c in 0 ..= 0x3FFF {
		node := [6]u8{u8(c), u8(c >> 8), 0xA5, 0x5A, 0xFF, 0x00}
		when_ := time.Time{_nsec = i64(c) * 1e9}
		v1 := uuid.generate_v1(u16(c), node, when_)
		v6 := uuid.generate_v6(u16(c), node, when_)
		for id, i in ([]uuid.Identifier{v1, v6}) {
			testing.expectf(t, uuid.clock_seq(id) == u16(c) && uuid.node(id) == node, "clock sequence %x: %x", c, id)
			testing.expectf(t, uuid.version(id) == (i == 0 ? 1 : 6) && uuid.variant(id) == .RFC_4122, "version and variant: %x", id)
		}
		back1, ok1 := uuid.time_v1(v1)
		back6, ok6 := uuid.time_v6(v6)
		testing.expectf(t, ok1 && ok6 && back1 == when_ && back6 == when_, "time at %d s: %v, %v", c, back1, back6)
	}
}

@(test)
test_review_counter_v7 :: proc(t: ^testing.T) {
	context.random_generator = crypto.random_generator()
	when_ := time.Time{_nsec = 1_700_000_000_123 * 1e6}
	for c in 0 ..= 0xFFF {
		id := uuid.generate_v7(u16(c), when_)
		back, ok := uuid.time_v7(id)
		testing.expectf(t, uuid.counter_v7(id) == u16(c) && ok && back == when_, "counter %x: %x", c, id)
		testing.expectf(t, uuid.version(id) == 7 && uuid.variant(id) == .RFC_4122, "version and variant: %x", id)
	}
}

@(test)
test_review_v8_hash_every_algorithm :: proc(t: ^testing.T) {
	name := "www.example.com"
	namespace := uuid.Namespace_DNS
	message: [16 + len("www.example.com")]u8
	copy(message[:], namespace[:])
	copy(message[16:], name)
	for algorithm in hash.Algorithm {
		if hash.DIGEST_SIZES[algorithm] < 16 {
			continue
		}
		digest: [hash.MAX_DIGEST_SIZE]u8
		hash.hash_bytes_to_buffer(algorithm, message[:], digest[:])
		got := uuid.generate_v8_hash(uuid.Namespace_DNS, name, algorithm)
		testing.expectf(t, got == uuid.stamp_v8(digest[:]), "generate_v8_hash with %v: %x", algorithm, got)
	}
}
