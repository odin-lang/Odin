package test_encoding_cbor

import "base:runtime"
import "core:encoding/cbor"
import "core:encoding/json"
import "core:io"
import "core:math"
import "core:math/big"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"

@(private="file")
Failing_Allocator :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int,
}

@(private="file")
failing_allocator_proc :: proc(
	data: rawptr, mode: runtime.Allocator_Mode,
	size, alignment: int, old_memory: rawptr, old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	fa := (^Failing_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		fa.count += 1
		if fa.count - 1 == fa.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private="file")
failing_allocator :: proc(fa: ^Failing_Allocator) -> runtime.Allocator {
	return {procedure = failing_allocator_proc, data = fa}
}

@(private="file")
track_init :: proc(track: ^mem.Tracking_Allocator) {
	mem.tracking_allocator_init(track, context.allocator)
	track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
}

@(private="file")
expect_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, what: string, loc := #caller_location) {
	testing.expectf(t, len(track.allocation_map) == 0, "%s: %d leaked", what, len(track.allocation_map), loc = loc)
	testing.expectf(t, len(track.bad_free_array) == 0, "%s: %d bad frees", what, len(track.bad_free_array), loc = loc)
	mem.tracking_allocator_clear(track)
}

@(private="file")
unsupported :: proc(err: $E) -> (id: typeid, ok: bool) {
	m := err.(Maybe(cbor.Unsupported_Type_Error)) or_return
	u := m.? or_return
	return u.id, true
}

@(private="file")
Node :: struct {
	kids: [dynamic]Node,
}

@(private="file")
node_destroy :: proc(n: ^Node) {
	for &k in n.kids {
		node_destroy(&k)
	}
	delete(n.kids)
}

@(private="file")
Nest :: union {
	int,
	Nest_Array,
}

@(private="file")
Nest_Array :: distinct [dynamic]Nest

@(private="file")
nest_destroy :: proc(n: Nest) {
	if a, ok := n.(Nest_Array); ok {
		for k in a {
			nest_destroy(k)
		}
		delete(a)
	}
}

@(test)
test_fix_indefinite_map_into_map :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	track_init(&track)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)

	free_map :: proc(m: ^map[string]int, allocator: runtime.Allocator) {
		for k in m {
			delete(k, allocator)
		}
		delete(m^)
	}

	{
		m: map[string]int
		testing.expect_value(t, cbor.unmarshal("\xbf\x61a\x01\x61b\x02\xff", &m, allocator = allocator), nil)
		testing.expect_value(t, len(m), 2)
		testing.expect_value(t, m["a"], 1)
		testing.expect_value(t, m["b"], 2)
		free_map(&m, allocator)
		expect_clean(t, &track, "indefinite map")
	}
	{
		m: map[string]int
		testing.expect_value(t, cbor.unmarshal("\xbf\x61a\x01\x61b\x1c\xff", &m, allocator = allocator), cbor.Decode_Data_Error.Bad_Argument)
		testing.expect_value(t, m["a"], 1)
		free_map(&m, allocator)
		expect_clean(t, &track, "error inside an indefinite map")
	}
}

@(test)
test_fix_skip_unknown_field_error :: proc(t: ^testing.T) {
	track, temp_track: mem.Tracking_Allocator
	track_init(&track)
	track_init(&temp_track)
	defer mem.tracking_allocator_destroy(&track)
	defer mem.tracking_allocator_destroy(&temp_track)

	S :: struct { x: int }
	s: S
	err := cbor.unmarshal("\xa1\x61\x8a\x8a\x64\xf3\xac", &s, allocator = mem.tracking_allocator(&track), temp_allocator = mem.tracking_allocator(&temp_track))
	testing.expect_value(t, err, io.Error.Unexpected_EOF)
	expect_clean(t, &track, "allocator")
	expect_clean(t, &temp_track, "temp allocator")
}

@(test)
test_fix_array_error_after_growth :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	track_init(&track)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)

	ints: [22]byte
	ints[0] = 0x9f
	for i in 1..=20 {
		ints[i] = byte(i)
	}
	ints[21] = 0x1c

	{
		s: []int
		testing.expect_value(t, cbor.unmarshal(string(ints[:]), &s, allocator = allocator), cbor.Decode_Data_Error.Bad_Argument)
		testing.expect(t, len(s) >= 20 && s[19] == 20)
		delete(s, allocator)
		expect_clean(t, &track, "[]int")
	}
	{
		d: [dynamic]int
		testing.expect_value(t, cbor.unmarshal(string(ints[:]), &d, allocator = allocator), cbor.Decode_Data_Error.Bad_Argument)
		testing.expect(t, len(d) >= 20 && d[19] == 20)
		delete(d)
		expect_clean(t, &track, "[dynamic]int")
	}
	{
		d: [dynamic]int
		testing.expect_value(t, cbor.unmarshal("\x9f\x01\x1c", &d, allocator = allocator), cbor.Decode_Data_Error.Bad_Argument)
		delete(d)
		expect_clean(t, &track, "[dynamic]int without growth")
	}
	{
		strs: [62]byte
		strs[0] = 0x9f
		for i in 0..<20 {
			strs[1 + 3*i] = 0x62
			strs[2 + 3*i] = 'a' + byte(i)
			strs[3 + 3*i] = 'a' + byte(i)
		}
		strs[61] = 0x1c

		s: []string
		testing.expect_value(t, cbor.unmarshal(string(strs[:]), &s, allocator = allocator), cbor.Decode_Data_Error.Bad_Argument)
		testing.expect(t, len(s) >= 20 && s[19] == "tt")
		for x in s {
			delete(x, allocator)
		}
		delete(s, allocator)
		expect_clean(t, &track, "[]string")
	}
}

@(test)
test_fix_matrix_layouts :: proc(t: ^testing.T) {
	Row  :: struct { m: #row_major matrix[2, 3]f32, guard: u32 }
	Col  :: struct { m: matrix[3, 2]f32, guard: u32 }
	Flat :: struct { m: []f32, guard: u32 }

	{
		src := Row{m = {1, 2, 3, 4, 5, 6}, guard = 0xdeadbeef}
		data, err := cbor.marshal(src)
		defer delete(data)
		testing.expect_value(t, err, nil)

		flat: Flat
		testing.expect_value(t, cbor.unmarshal(string(data), &flat), nil)
		testing.expect_value(t, len(flat.m), size_of(src.m) / size_of(f32))
		delete(flat.m)

		back: Row
		testing.expect_value(t, cbor.unmarshal(string(data), &back), nil)
		testing.expect(t, back == src)
	}
	{
		src := Col{m = {1, 2, 3, 4, 5, 6}, guard = 0xdeadbeef}
		data, err := cbor.marshal(src)
		defer delete(data)
		testing.expect_value(t, err, nil)

		flat: Flat
		testing.expect_value(t, cbor.unmarshal(string(data), &flat), nil)
		testing.expect_value(t, len(flat.m), size_of(src.m) / size_of(f32))
		delete(flat.m)

		back: Col
		testing.expect_value(t, cbor.unmarshal(string(data), &back), nil)
		testing.expect(t, back == src)
	}
	{
		Long :: struct { guard: u32, m: [9]f32 }
		Box  :: struct { row: Row, after: [4]u32 }

		data, err := cbor.marshal(Long{guard = 7, m = {1, 2, 3, 4, 5, 6, 7, 8, 9}})
		defer delete(data)
		testing.expect_value(t, err, nil)

		box := Box{after = {1, 2, 3, 4}}
		_, is_unsupported := unsupported(cbor.unmarshal(string(data), &box.row))
		testing.expect(t, is_unsupported)
		testing.expect_value(t, box.after, [4]u32{1, 2, 3, 4})
	}
}

@(test)
test_fix_complex_and_quaternion_length :: proc(t: ^testing.T) {
	{
		S :: struct { c: complex128, i: int }
		s: S
		testing.expect_value(t, cbor.unmarshal("\xa2\x61c\x81\xf9\x3c\x00\x61i\x07", &s), nil)
		testing.expect_value(t, s.c, complex(1, 0))
		testing.expect_value(t, s.i, 7)

		_, is_unsupported := unsupported(cbor.unmarshal("\xa2\x61c\x83\xf9\x3c\x00\xf9\x40\x00\xf9\x42\x00\x61i\x07", &s))
		testing.expect(t, is_unsupported)
	}
	{
		a: [2]complex128
		testing.expect_value(t, cbor.unmarshal("\x82\x9f\xf9\x3c\x00\xf9\x40\x00\xff\x82\xf9\x3c\x00\xf9\x40\x00", &a), nil)
		testing.expect_value(t, a, [2]complex128{complex(1, 2), complex(1, 2)})
	}
	{
		Q :: struct { q: quaternion256, i: int }
		q: Q
		testing.expect_value(t, cbor.unmarshal("\xa2\x61q\x9f\xf9\x3c\x00\xf9\x40\x00\xf9\x42\x00\xf9\x44\x00\xff\x61i\x07", &q), nil)
		testing.expect_value(t, q.q, quaternion(w = 4, x = 1, y = 2, z = 3))
		testing.expect_value(t, q.i, 7)
	}
}

@(test)
test_fix_tiny_max_pre_alloc :: proc(t: ^testing.T) {
	inputs := [?]string{
		"\x8a\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a",
		"\x9f\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\xff",
	}
	for input in inputs {
		for n in 1..=32 {
			r: strings.Reader

			s: []int
			err := cbor.unmarshal_from_decoder(cbor.Decoder{n, {}, strings.to_reader(&r, input)}, &s)
			testing.expectf(t, err == nil && len(s) == 10 && s[9] == 10, "max_pre_alloc %d, []int: %v %v", n, err, s)
			delete(s)

			d: [dynamic]int
			err = cbor.unmarshal_from_decoder(cbor.Decoder{n, {}, strings.to_reader(&r, input)}, &d)
			testing.expectf(t, err == nil && len(d) == 10 && d[9] == 10, "max_pre_alloc %d, [dynamic]int: %v %v", n, err, d)
			delete(d)

			v, derr := cbor.decode_from_decoder(cbor.Decoder{n, {}, strings.to_reader(&r, input)})
			arr, is_arr := v.(^cbor.Array)
			testing.expectf(t, derr == nil && is_arr && len(arr^) == 10, "max_pre_alloc %d, decode: %v", n, derr)
			cbor.destroy(v)
		}
	}
}

@(test)
test_fix_nesting_limit :: proc(t: ^testing.T) {
	Shape :: struct { open, close: string }
	shapes := [?]Shape{{"\x81", ""}, {"\x9f", "\xff"}, {"\xa1\x00", ""}, {"\xbf\x00", "\xff"}, {"\xc6", ""}}

	for s in shapes {
		for depth in cbor.MAX_DEPTH ..= cbor.MAX_DEPTH + 1 {
			b := strings.builder_make()
			defer strings.builder_destroy(&b)
			for _ in 0..<depth {
				strings.write_string(&b, s.open)
			}
			strings.write_byte(&b, 0)
			for _ in 0..<depth {
				strings.write_string(&b, s.close)
			}
			input := strings.to_string(b)

			want:  cbor.Decode_Error
			uwant: cbor.Unmarshal_Error
			if depth > cbor.MAX_DEPTH {
				want  = .Max_Depth_Exceeded
				uwant = cbor.Decode_Data_Error.Max_Depth_Exceeded
			}

			v, err := cbor.decode(input)
			testing.expectf(t, err == want, "decode % x at depth %d: %v", s.open, depth, err)
			cbor.destroy(v)

			val: cbor.Value
			uerr := cbor.unmarshal(input, &val)
			testing.expectf(t, uerr == uwant, "unmarshal % x at depth %d: %v", s.open, depth, uerr)
			cbor.destroy(val)
		}
	}

	{
		deep := strings.repeat("\x81", 1_000_000)
		defer delete(deep)

		v, err := cbor.decode(deep)
		testing.expect_value(t, err, cbor.Decode_Data_Error.Max_Depth_Exceeded)
		cbor.destroy(v)

		val: cbor.Value
		testing.expect_value(t, cbor.unmarshal(deep, &val), cbor.Decode_Data_Error.Max_Depth_Exceeded)
		cbor.destroy(val)
	}

	for depth in ([?]int{cbor.MAX_DEPTH, cbor.MAX_DEPTH + 1, 1_000_000}) {
		input := strings.concatenate({strings.repeat("\xc6", depth, context.temp_allocator), "\x00"}, context.temp_allocator)

		want: cbor.Unmarshal_Error
		if depth > cbor.MAX_DEPTH {
			want = cbor.Decode_Data_Error.Max_Depth_Exceeded
		}

		n: int
		err := cbor.unmarshal(input, &n)
		testing.expectf(t, err == want, "%d tags into an int: %v", depth, err)
	}

	LEVEL :: "\xa1\x64kids\x81"
	for levels in ([?]int{cbor.MAX_DEPTH/2 - 1, cbor.MAX_DEPTH/2, 1_000_000}) {
		want: cbor.Unmarshal_Error
		if 2*levels + 1 > cbor.MAX_DEPTH {
			want = cbor.Decode_Data_Error.Max_Depth_Exceeded
		}

		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		for _ in 0..<levels {
			strings.write_string(&b, LEVEL)
		}
		strings.write_byte(&b, 0xa0)

		n: Node
		err := cbor.unmarshal(strings.to_string(b), &n)
		testing.expectf(t, err == want, "%d levels of Node: %v", levels, err)
		node_destroy(&n)

		strings.builder_reset(&b)
		strings.write_byte(&b, 0x81)
		for _ in 0..<levels - 1 {
			strings.write_string(&b, LEVEL)
		}
		strings.write_string(&b, "\xa1\x64kids\x80")

		ns: [dynamic]Node
		err = cbor.unmarshal(strings.to_string(b), &ns)
		testing.expectf(t, err == want, "an array of %d levels of Node: %v", levels, err)
		for &k in ns {
			node_destroy(&k)
		}
		delete(ns)
	}

	for top in cbor.MAX_DEPTH - 1 ..= cbor.MAX_DEPTH {
		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		for _ in 0..<(top - 2) % 3 {
			strings.write_byte(&b, 0xc6)
		}
		strings.write_byte(&b, 0x81)
		for _ in 0..<(top - 2) / 3 {
			strings.write_string(&b, "\xd9\x03\xf2\x82\x6aNest_Array\x81")
		}
		strings.write_string(&b, "\xd9\x03\xf2\x82\x63int\x00")

		want: cbor.Unmarshal_Error
		if top >= cbor.MAX_DEPTH {
			want = cbor.Decode_Data_Error.Max_Depth_Exceeded
		}

		ns: [dynamic]Nest
		err := cbor.unmarshal(strings.to_string(b), &ns)
		testing.expectf(t, err == want, "nested unions up to depth %d: %v", top, err)
		for k in ns {
			nest_destroy(k)
		}
		delete(ns)
	}
}

@(test)
test_fix_nil_destination :: proc(t: ^testing.T) {
	testing.expect_value(t, cbor.unmarshal("\x01", (^int)(nil)), cbor.Unmarshal_Data_Error.Invalid_Parameter)
	testing.expect_value(t, cbor.unmarshal("\x80", (^[]int)(nil)), cbor.Unmarshal_Data_Error.Invalid_Parameter)
	testing.expect_value(t, cbor.unmarshal("\x01", (^cbor.Value)(nil)), cbor.Unmarshal_Data_Error.Invalid_Parameter)
}

@(test)
test_fix_bit_set_128 :: proc(t: ^testing.T) {
	A :: bit_set[0..<128]
	B :: bit_set[0..<128; u128]

	{
		src := A{0, 5, 63}
		data, err := cbor.marshal(src)
		defer delete(data)
		testing.expect_value(t, err, nil)
		back: A
		testing.expect_value(t, cbor.unmarshal(string(data), &back), nil)
		testing.expect_value(t, back, src)
	}
	{
		src := B{0, 5, 63}
		data, err := cbor.marshal(src)
		defer delete(data)
		testing.expect_value(t, err, nil)
		back: B
		testing.expect_value(t, cbor.unmarshal(string(data), &back), nil)
		testing.expect_value(t, back, src)
	}
	{
		data, err := cbor.marshal(A{64})
		delete(data)
		testing.expect_value(t, err, cbor.Encode_Data_Error.Int_Too_Big)
	}
}

@(test)
test_fix_value_zero_header :: proc(t: ^testing.T) {
	{
		v: cbor.Value
		testing.expect_value(t, cbor.unmarshal("\x00", &v), nil)
		testing.expect_value(t, v, cbor.Value(u8(0)))
	}
	{
		a: [2]cbor.Value
		testing.expect_value(t, cbor.unmarshal("\x82\x00\x01", &a), nil)
		testing.expect_value(t, a[0], cbor.Value(u8(0)))
		testing.expect_value(t, a[1], cbor.Value(u8(1)))
	}
	{
		S :: struct { x: cbor.Value, y: int }
		s: S
		testing.expect_value(t, cbor.unmarshal("\xa2\x61x\x00\x61y\x07", &s), nil)
		testing.expect_value(t, s.x, cbor.Value(u8(0)))
		testing.expect_value(t, s.y, 7)
	}
}

@(test)
test_fix_nested_break :: proc(t: ^testing.T) {
	for input in ([?]string{"\x9f\x81\xff", "\x9f\xc0\xff", "\xbf\x01\x81\xff\xff", "\x9f\x82\x9f\x81\x9f\x9f\xff\xff\xff\xff"}) {
		v, err := cbor.decode(input)
		testing.expectf(t, err == cbor.Decode_Data_Error.Break, "decode % x: %v", input, err)
		cbor.destroy(v)

		val: cbor.Value
		uerr := cbor.unmarshal(input, &val)
		testing.expectf(t, uerr == cbor.Decode_Data_Error.Break, "unmarshal % x into Value: %v", input, uerr)
		cbor.destroy(val)
	}
	{
		d: [dynamic]int
		testing.expect_value(t, cbor.unmarshal("\x9f\x01\xc0\xff", &d), cbor.Decode_Data_Error.Break)
		delete(d)
	}
	{
		d: [dynamic][dynamic]int
		testing.expect_value(t, cbor.unmarshal("\x9f\x81\xff", &d), cbor.Decode_Data_Error.Break)
		for x in d {
			delete(x)
		}
		delete(d)
	}
	{
		m: map[int][dynamic]int
		testing.expect_value(t, cbor.unmarshal("\xbf\x01\x81\xff\xff", &m), cbor.Decode_Data_Error.Break)
		for _, x in m {
			delete(x)
		}
		delete(m)
	}
}

@(test)
test_fix_indefinite_into_fixed :: proc(t: ^testing.T) {
	E :: enum { A, B, C }
	FLOATS :: "\x9f\xf9\x3c\x00\xf9\x40\x00\xf9\x42\x00\xf9\x44\x00\xff"

	{
		a: [3]int
		testing.expect_value(t, cbor.unmarshal("\x9f\x01\x02\x03\xff", &a), nil)
		testing.expect_value(t, a, [3]int{1, 2, 3})
	}
	{
		a: [dynamic; 3]int
		testing.expect_value(t, cbor.unmarshal("\x9f\x01\x02\x03\xff", &a), nil)
		testing.expect_value(t, len(a), 3)
		testing.expect_value(t, a[2], 3)
	}
	{
		a: [E]int
		testing.expect_value(t, cbor.unmarshal("\x9f\x01\x02\x03\xff", &a), nil)
		testing.expect_value(t, a, [E]int{.A = 1, .B = 2, .C = 3})
	}
	{
		v: #simd[4]f32
		testing.expect_value(t, cbor.unmarshal(FLOATS, &v), nil)
		testing.expect_value(t, transmute([4]f32)v, [4]f32{1, 2, 3, 4})
	}
	{
		m: matrix[2, 2]f32
		testing.expect_value(t, cbor.unmarshal(FLOATS, &m), nil)
		testing.expect_value(t, transmute([4]f32)m, [4]f32{1, 2, 3, 4})
	}
	{
		a: [3]int
		_, is_unsupported := unsupported(cbor.unmarshal("\x9f\x01\x02\x03\x04\xff", &a))
		testing.expect(t, is_unsupported)
	}
	{
		a := [3]int{7, 8, 9}
		testing.expect_value(t, cbor.unmarshal("\x9f\xff", &a), nil)
		testing.expect_value(t, a, [3]int{})
	}
	{
		S :: struct { x, y: int }
		s: S
		testing.expect_value(t, cbor.unmarshal("\xbf\x61x\x01\x61y\x02\xff", &s), nil)
		testing.expect_value(t, s, S{1, 2})
	}
	{
		U :: union { int, string }
		u: U
		testing.expect_value(t, cbor.unmarshal("\xd9\x03\xf2\x9f\x63int\x03\xff", &u), nil)
		testing.expect_value(t, u, U(3))
		testing.expect_value(t, cbor.unmarshal("\xd9\x03\xf2\x9f\x63int\x03\x04\xff", &u), cbor.Decode_Data_Error.Bad_Tag_Value)
	}
}

@(test)
test_fix_two_byte_simple_below_32 :: proc(t: ^testing.T) {
	for i in 0..<32 {
		input := [2]byte{0xf8, byte(i)}
		v, err := cbor.decode(string(input[:]))
		testing.expectf(t, err == cbor.Decode_Data_Error.Bad_Argument, "f8 %02x: %v", i, err)
		cbor.destroy(v)
	}
	v, err := cbor.decode("\xf8\x20")
	testing.expect_value(t, err, nil)
	testing.expect_value(t, v, cbor.Value(cbor.Simple(32)))
}

@(test)
test_fix_nested_tags :: proc(t: ^testing.T) {
	INPUT :: "\xd8\x64\xd8\x65\x00"

	check :: proc(t: ^testing.T, v: cbor.Value, loc := #caller_location) {
		outer, outer_ok := v.(^cbor.Tag)
		testing.expect(t, outer_ok && outer.number == 100, loc = loc)
		if !outer_ok {
			return
		}
		inner, inner_ok := outer.value.(^cbor.Tag)
		testing.expect(t, inner_ok && inner.number == 101 && inner.value == cbor.Value(u8(0)), loc = loc)
	}

	{
		v, err := cbor.decode(INPUT)
		testing.expect_value(t, err, nil)
		check(t, v)
		cbor.destroy(v)
	}
	{
		v: cbor.Value
		testing.expect_value(t, cbor.unmarshal(INPUT, &v), nil)
		check(t, v)
		cbor.destroy(v)
	}
	{
		p: ^cbor.Tag
		testing.expect_value(t, cbor.unmarshal(INPUT, &p), nil)
		check(t, p)
		cbor.destroy(p)
	}
	{
		tag: cbor.Tag
		testing.expect_value(t, cbor.unmarshal(INPUT, &tag), nil)
		testing.expect_value(t, tag.number, 100)
		inner, inner_ok := tag.value.(^cbor.Tag)
		testing.expect(t, inner_ok && inner.number == 101)
		cbor.destroy(tag.value)
	}
	{
		i := 7
		testing.expect_value(t, cbor.unmarshal(INPUT, &i), nil)
		testing.expect_value(t, i, 0)
	}
}

@(test)
test_fix_nil_value_encodes_null :: proc(t: ^testing.T) {
	{
		data, err := cbor.encode_into_bytes(nil)
		defer delete(data)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, string(data), "\xf6")
	}
	{
		arr := cbor.Array{nil, u8(1)}
		data, err := cbor.encode_into_bytes(&arr)
		defer delete(data)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, string(data), "\x82\xf6\x01")
	}
	{
		S :: struct { v: cbor.Value }
		data, err := cbor.marshal(S{})
		defer delete(data)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, string(data), "\xa1\x61v\xf6")
	}
}

@(test)
test_fix_self_described_head :: proc(t: ^testing.T) {
	data, err := cbor.encode_into_bytes(u8(1), {.Self_Described_CBOR})
	defer delete(data)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, string(data), "\xd9\xd9\xf7\x01")

	mdata, merr := cbor.marshal(u8(1), {.Self_Described_CBOR})
	defer delete(mdata)
	testing.expect_value(t, merr, nil)
	testing.expect_value(t, string(mdata), "\xd9\xd9\xf7\x01")
}

@(test)
test_fix_nan_shortened :: proc(t: ^testing.T) {
	quiet64: f64 = 0h7ff8000000000000
	quiet32: f32 = 0h7fc00000
	quiet16: f16 = 0h7e00
	payload: f64 = 0h7ff8000020000000

	Case :: struct { v: cbor.Value, want: string }
	cases := [?]Case{
		{quiet64, "\xf9\x7e\x00"},
		{quiet32, "\xf9\x7e\x00"},
		{quiet16, "\xf9\x7e\x00"},
		{payload, "\xfa\x7f\xc0\x00\x01"},
	}
	for flags in ([?]cbor.Encoder_Flags{cbor.ENCODE_SMALL, cbor.ENCODE_FULLY_DETERMINISTIC}) {
		for c in cases {
			data, err := cbor.encode_into_bytes(c.v, flags)
			testing.expectf(t, err == nil && string(data) == c.want, "%v with %v: % x", c.v, flags, data)
			delete(data)
		}
	}
}

@(test)
test_fix_tag_cbor_on_strings :: proc(t: ^testing.T) {
	S :: struct {
		s: string `cbor_tag:"cbor"`,
		b: []byte `cbor_tag:"cbor"`,
	}
	data, err := cbor.marshal(S{s = "\x01", b = {0x02}})
	defer delete(data)
	testing.expect_value(t, err, nil)
	testing.expect(t, strings.contains(string(data), "\xd8\x18\x41\x01"))
	testing.expect(t, strings.contains(string(data), "\xd8\x18\x41\x02"))

	back: S
	testing.expect_value(t, cbor.unmarshal(string(data), &back), nil)
	testing.expect_value(t, back.s, "\x01")
	testing.expect(t, slice.equal(back.b, []byte{0x02}))
	delete(back.s)
	delete(back.b)
}

@(test)
test_fix_epoch_small_negative :: proc(t: ^testing.T) {
	S :: struct { at: time.Time `cbor_tag:"epoch"` }

	for secs in -24 ..= -1 {
		src := S{time.unix(i64(secs), 0)}
		data, err := cbor.marshal(src)
		back: S
		uerr := cbor.unmarshal(string(data), &back)
		testing.expectf(t, err == nil && uerr == nil && back == src, "%d s: %v %v %v", secs, err, uerr, back)
		delete(data)
	}
	for input in ([?]string{"\xa1\x62at\xc1\xe5", "\xa1\x62at\xc1\xf5"}) {
		back: S
		testing.expect_value(t, cbor.unmarshal(input, &back), cbor.Decode_Data_Error.Bad_Tag_Value)
	}
}

@(test)
test_fix_integer_wrap_flag :: proc(t: ^testing.T) {
	FLAG :: cbor.Decoder_Flags{.Disallow_Integer_Wrap}

	{
		u: u8
		testing.expect_value(t, cbor.unmarshal("\x19\x01\x2c", &u), nil)
		testing.expect_value(t, u, 44)
		_, is_unsupported := unsupported(cbor.unmarshal("\x19\x01\x2c", &u, flags = FLAG))
		testing.expect(t, is_unsupported)
	}
	{
		i: i64
		testing.expect_value(t, cbor.unmarshal("\x1b\x80\x00\x00\x00\x00\x00\x00\x00", &i), nil)
		testing.expect_value(t, i, min(i64))
		_, is_unsupported := unsupported(cbor.unmarshal("\x1b\x80\x00\x00\x00\x00\x00\x00\x00", &i, flags = FLAG))
		testing.expect(t, is_unsupported)
	}
	{
		i: i8
		testing.expect_value(t, cbor.unmarshal("\x38\xc7", &i), nil)
		testing.expect_value(t, i, 56)
		_, is_unsupported := unsupported(cbor.unmarshal("\x38\xc7", &i, flags = FLAG))
		testing.expect(t, is_unsupported)
		testing.expect_value(t, cbor.unmarshal("\x38\x7f", &i, flags = FLAG), nil)
		testing.expect_value(t, i, -128)
	}
	{
		u: u8
		_, is_unsupported := unsupported(cbor.unmarshal("\x20", &u))
		testing.expect(t, is_unsupported)
		_, is_unsupported = unsupported(cbor.unmarshal("\x20", &u, flags = FLAG))
		testing.expect(t, is_unsupported)
	}
	{
		u: u64
		testing.expect_value(t, cbor.unmarshal("\x1b\xff\xff\xff\xff\xff\xff\xff\xff", &u, flags = FLAG), nil)
		testing.expect_value(t, u, max(u64))
	}
	{
		B :: bit_set[0..<4]
		b: B
		_, is_unsupported := unsupported(cbor.unmarshal("\x10", &b))
		testing.expect(t, is_unsupported)
	}
}

@(test)
test_fix_replacement_character_rune :: proc(t: ^testing.T) {
	r: rune
	testing.expect_value(t, cbor.unmarshal("\x63\xef\xbf\xbd", &r), nil)
	testing.expect_value(t, r, 0xFFFD)

	data, err := cbor.marshal(rune(0xFFFD))
	defer delete(data)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, string(data), "\x63\xef\xbf\xbd")

	_, is_unsupported := unsupported(cbor.unmarshal("\x61\xff", &r))
	testing.expect(t, is_unsupported)
}

@(test)
test_fix_big_int_preferred :: proc(t: ^testing.T) {
	v: big.Int
	defer big.destroy(&v)
	testing.expect_value(t, big.int_set_from_integer(&v, 5), nil)
	data, err := cbor.marshal(v)
	defer delete(data)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, string(data), "\x05")

	Case :: struct { input, want: string }
	cases := [?]Case{
		{"\x05", "5"},
		{"\xc2\x41\x05", "5"},
		{"\x20", "-1"},
		{"\xc3\x40", "-1"},
		{"\x1b\xff\xff\xff\xff\xff\xff\xff\xff", "18446744073709551615"},
		{"\x3b\xff\xff\xff\xff\xff\xff\xff\xff", "-18446744073709551616"},
	}
	for c in cases {
		back: big.Int
		uerr := cbor.unmarshal(c.input, &back)
		s, _ := big.itoa(&back, 10, false, context.temp_allocator)
		testing.expectf(t, uerr == nil && s == c.want, "% x: %v %s", c.input, uerr, s)
		big.destroy(&back)
	}
}

@(test)
test_fix_decode_error_leaks :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	track_init(&track)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)

	for input in ([?]string{"\xa1\x60", "\xa1\x61a\x1c", "\xa1\x61a\x82\x61b", "\x9f\x33\xb2\xc3\x19\x01\x00\xff"}) {
		v, err := cbor.decode(input, allocator = allocator)
		testing.expectf(t, err != nil, "% x: no error", input)
		cbor.destroy(v, allocator)
		expect_clean(t, &track, input)
	}

	INPUT :: "\xa2\x61a\x82\x61b\x61c\x61d\xa1\x61e\xc6\x61f"
	for fail_at in 0..<64 {
		fa := Failing_Allocator{backing = allocator, fail_at = fail_at}
		v, err := cbor.decode(INPUT, allocator = failing_allocator(&fa))
		cbor.destroy(v, failing_allocator(&fa))
		expect_clean(t, &track, "allocation failure")
		if err == nil {
			break
		}
		testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
	}
}

@(test)
test_fix_duplicate_keys :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	track_init(&track)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)

	DUP :: "\xa2\x61b\x61x\x61b\x61y"
	S :: struct { b: string }

	free_map :: proc(m: ^map[string]string, allocator: runtime.Allocator) {
		for k, v in m {
			delete(k, allocator)
			delete(v, allocator)
		}
		delete(m^)
	}

	{
		s: S
		testing.expect_value(t, cbor.unmarshal(DUP, &s, allocator = allocator), cbor.Unmarshal_Data_Error.Multiple_Use_Field)
		delete(s.b, allocator)
		expect_clean(t, &track, "struct field twice")
	}
	{
		s: S
		testing.expect_value(t, cbor.unmarshal(DUP, &s, flags = {.Allow_Duplicate_Fields}, allocator = allocator), nil)
		testing.expect_value(t, s.b, "x")
		delete(s.b, allocator)
		expect_clean(t, &track, "struct field twice, allowed")
	}
	{
		m: map[string]string
		testing.expect_value(t, cbor.unmarshal(DUP, &m, allocator = allocator), cbor.Unmarshal_Data_Error.Multiple_Use_Field)
		free_map(&m, allocator)
		expect_clean(t, &track, "map key twice")
	}
	{
		m: map[string]string
		testing.expect_value(t, cbor.unmarshal(DUP, &m, flags = {.Allow_Duplicate_Fields}, allocator = allocator), nil)
		testing.expect_value(t, len(m), 1)
		testing.expect_value(t, m["b"], "x")
		free_map(&m, allocator)
		expect_clean(t, &track, "map key twice, allowed")
	}
	{
		m := make(map[string]int, allocator)
		m["b"] = 1
		m["c"] = 3
		testing.expect_value(t, cbor.unmarshal("\xa1\x61b\x02", &m, allocator = allocator), nil)
		testing.expect_value(t, len(m), 2)
		testing.expect_value(t, m["b"], 2)
		testing.expect_value(t, m["c"], 3)
		testing.expect_value(t, cbor.unmarshal("\xa2\x61b\x04\x61b\x05", &m, allocator = allocator), cbor.Unmarshal_Data_Error.Multiple_Use_Field)
		testing.expect_value(t, m["b"], 4)
		delete(m)
		expect_clean(t, &track, "key already in the map")
	}
}

@(test)
test_fix_map_allocation_failure :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	track_init(&track)
	defer mem.tracking_allocator_destroy(&track)

	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "\xb8\x64")
	for i in 0..<100 {
		if i >= 24 {
			strings.write_byte(&b, 0x18)
		}
		strings.write_byte(&b, byte(i))
		strings.write_byte(&b, 0x01)
	}
	input := strings.to_string(b)

	for fail_at in 0..<64 {
		fa := Failing_Allocator{backing = mem.tracking_allocator(&track), fail_at = fail_at}
		m: map[int]int
		err := cbor.unmarshal(input, &m, allocator = failing_allocator(&fa))
		n := len(m)
		delete(m)
		expect_clean(t, &track, "map[int]int")
		if err == nil {
			testing.expect_value(t, n, 100)
			break
		}
		testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
	}
}

@(test)
test_fix_diagnostic_notation :: proc(t: ^testing.T) {
	text := cbor.Text("\"\\")
	neg_zero: f16 = 0h8000

	Case :: struct { v: cbor.Value, want: string }
	cases := [?]Case{
		{f64(1.1), "1.1"},
		{f64(1e-20), "1.0e-20"},
		{f64(1e300), "1.0e+300"},
		{f64(1e21), "1.0e+21"},
		{f64(1e20), "100000000000000000000.0"},
		{f64(1e-7), "1.0e-7"},
		{f64(0.000001), "0.000001"},
		{f16(5.960464477539063e-8), "5.960464477539063e-8"},
		{f16(0.00006103515625), "0.00006103515625"},
		{f16(65504), "65504.0"},
		{f32(100000), "100000.0"},
		{f32(3.4028234663852886e+38), "3.4028234663852886e+38"},
		{f64(-4.1), "-4.1"},
		{neg_zero, "-0.0"},
		{math.inf_f64(1), "Infinity"},
		{math.inf_f64(-1), "-Infinity"},
		{math.nan_f64(), "NaN"},
		{&text, `"\"\\"`},
		{cbor.Negative_U32(max(u32)), "-4294967296"},
		{cbor.Negative_U64(max(u64)), "-18446744073709551616"},
	}
	for c in cases {
		s, err := cbor.to_diagnostic_format(c.v)
		testing.expectf(t, err == nil && s == c.want, "got %q, want %q", s, c.want)
		delete(s)
	}
}

@(test)
test_fix_to_json :: proc(t: ^testing.T) {
	INPUT :: "\xac" +
		"\x42\x01\x02" + "\x42\x01\x02" +
		"\x61n" + "\xf9\x7e\x00" +
		"\x61u" + "\x1b\xff\xff\xff\xff\xff\xff\xff\xff" +
		"\x61m" + "\x3b\xff\xff\xff\xff\xff\xff\xff\xff" +
		"\x62b2" + "\xc2\x49\x01\x00\x00\x00\x00\x00\x00\x00\x00" +
		"\x62b3" + "\xc3\x49\x01\x00\x00\x00\x00\x00\x00\x00\x00" +
		"\x63h21" + "\xd5\x42\x01\x02" +
		"\x63h22" + "\xd6\x81\x42\x01\x02" +
		"\x63h23" + "\xd7\xa1\x41\x01\x42\x01\x02" +
		"\x61t" + "\xc6\x01" +
		"\x61s" + "\xf0" +
		"\x61x" + "\xf7"

	str :: proc(v: json.Value) -> string {
		s, _ := v.(json.String)
		return string(s)
	}
	is_null :: proc(v: json.Value) -> bool {
		_, ok := v.(json.Null)
		return ok
	}

	v, err := cbor.decode(INPUT)
	defer cbor.destroy(v)
	testing.expect_value(t, err, nil)

	j, jerr := cbor.to_json(v)
	defer json.destroy_value(j)
	testing.expect_value(t, jerr, nil)

	obj, is_obj := j.(json.Object)
	testing.expect(t, is_obj)
	testing.expect_value(t, len(obj), 12)
	testing.expect_value(t, str(obj["AQI"]), "AQI")
	testing.expect(t, is_null(obj["n"]))
	testing.expect_value(t, obj["u"].(json.Float) or_else 0, 18446744073709551615.0)
	testing.expect_value(t, obj["m"].(json.Float) or_else 0, -18446744073709551616.0)
	testing.expect_value(t, str(obj["b2"]), "AQAAAAAAAAAA")
	testing.expect_value(t, str(obj["b3"]), "~AQAAAAAAAAAA")
	testing.expect_value(t, str(obj["h21"]), "AQI")
	h22, h22_ok := obj["h22"].(json.Array)
	testing.expect(t, h22_ok && len(h22) == 1 && str(h22[0]) == "AQI=")
	h23, h23_ok := obj["h23"].(json.Object)
	testing.expect(t, h23_ok && len(h23) == 1 && str(h23["01"]) == "0102")
	testing.expect_value(t, obj["t"].(json.Integer) or_else 0, 1)
	testing.expect(t, is_null(obj["s"]))
	testing.expect(t, is_null(obj["x"]))
}

@(test)
test_fix_pre_alloc_by_element_size :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	track_init(&track)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)

	{
		s: [][1024]u64
		testing.expect_value(t, cbor.unmarshal("\x99\xff\xff", &s, allocator = allocator), io.Error.Unexpected_EOF)
		testing.expectf(t, track.peak_memory_allocated <= cbor.DEFAULT_MAX_PRE_ALLOC, "[][1024]u64: %d bytes up front", track.peak_memory_allocated)
		delete(s, allocator)
		expect_clean(t, &track, "[][1024]u64")
	}
	track.peak_memory_allocated = 0
	{
		d: [dynamic][1024]u64
		testing.expect_value(t, cbor.unmarshal("\x99\xff\xff", &d, allocator = allocator), io.Error.Unexpected_EOF)
		testing.expectf(t, track.peak_memory_allocated <= cbor.DEFAULT_MAX_PRE_ALLOC, "[dynamic][1024]u64: %d bytes up front", track.peak_memory_allocated)
		delete(d)
		expect_clean(t, &track, "[dynamic][1024]u64")
	}
	track.peak_memory_allocated = 0
	{
		m: map[int][1024]u64
		testing.expect_value(t, cbor.unmarshal("\xb9\xff\xff", &m, allocator = allocator), io.Error.Unexpected_EOF)
		testing.expectf(t, track.peak_memory_allocated <= cbor.DEFAULT_MAX_PRE_ALLOC, "map[int][1024]u64: %d bytes up front", track.peak_memory_allocated)
		delete(m)
		expect_clean(t, &track, "map[int][1024]u64")
	}
}

@(test)
test_fix_marshal_unsupported_id :: proc(t: ^testing.T) {
	x := 1
	data, err := cbor.marshal(&x)
	delete(data)
	id, ok := unsupported(err)
	testing.expect(t, ok)
	testing.expect_value(t, id, typeid_of(^int))
}

@(test)
test_fix_short_array_zeroes_tail :: proc(t: ^testing.T) {
	E :: enum { A, B, C }
	ONE_INT   :: "\x81\x01"
	ONE_FLOAT :: "\x81\xf9\x3c\x00"

	{
		a := [3]int{7, 8, 9}
		testing.expect_value(t, cbor.unmarshal(ONE_INT, &a), nil)
		testing.expect_value(t, a, [3]int{1, 0, 0})
	}
	{
		a := [E]int{.A = 7, .B = 8, .C = 9}
		testing.expect_value(t, cbor.unmarshal(ONE_INT, &a), nil)
		testing.expect_value(t, a, [E]int{.A = 1, .B = 0, .C = 0})
	}
	{
		a: [dynamic; 3]int
		append(&a, 7, 8, 9)
		testing.expect_value(t, cbor.unmarshal(ONE_INT, &a), nil)
		testing.expect_value(t, len(a), 1)
		testing.expect_value(t, a[0], 1)
	}
	{
		v := transmute(#simd[4]f32)[4]f32{7, 7, 7, 7}
		testing.expect_value(t, cbor.unmarshal(ONE_FLOAT, &v), nil)
		testing.expect_value(t, transmute([4]f32)v, [4]f32{1, 0, 0, 0})
	}
	{
		m := transmute(matrix[2, 2]f32)[4]f32{7, 7, 7, 7}
		testing.expect_value(t, cbor.unmarshal(ONE_FLOAT, &m), nil)
		testing.expect_value(t, transmute([4]f32)m, [4]f32{1, 0, 0, 0})
	}
	{
		c: complex128 = complex(7, 7)
		testing.expect_value(t, cbor.unmarshal(ONE_FLOAT, &c), nil)
		testing.expect_value(t, c, complex(1, 0))
	}
	{
		q: quaternion256 = quaternion(w = 7, x = 7, y = 7, z = 7)
		testing.expect_value(t, cbor.unmarshal(ONE_FLOAT, &q), nil)
		testing.expect_value(t, q, quaternion(w = 0, x = 1, y = 0, z = 0))
	}
}

@(test)
test_fix_tiny_negative_into_negative_types :: proc(t: ^testing.T) {
	{
		n: cbor.Negative_U16
		testing.expect_value(t, cbor.unmarshal("\x20", &n), nil)
		testing.expect_value(t, n, 0)
		testing.expect_value(t, cbor.unmarshal("\x37", &n), nil)
		testing.expect_value(t, n, 23)
	}
	{
		n: cbor.Negative_U32
		testing.expect_value(t, cbor.unmarshal("\x37", &n), nil)
		testing.expect_value(t, n, 23)
	}
	{
		n: cbor.Negative_U64
		testing.expect_value(t, cbor.unmarshal("\x37", &n), nil)
		testing.expect_value(t, n, 23)
	}
}

@(test)
test_fix_utf16_destinations :: proc(t: ^testing.T) {
	for input in ([?]string{"\x61a", "\x41a", "\x7f\x61a\xff"}) {
		s: string16
		_, s_unsupported := unsupported(cbor.unmarshal(input, &s))
		testing.expectf(t, s_unsupported, "% x into string16", input)

		c: cstring16
		_, c_unsupported := unsupported(cbor.unmarshal(input, &c))
		testing.expectf(t, c_unsupported, "% x into cstring16", input)
	}

	S :: struct { s: string16 `cbor_tag:"base64"` }
	s: S
	_, is_unsupported := unsupported(cbor.unmarshal("\xa1\x61s\xd8\x22\x64QQ==", &s))
	testing.expect(t, is_unsupported)
}

@(test)
test_fix_base64_indefinite_text :: proc(t: ^testing.T) {
	S :: struct { b: []byte `cbor_tag:"base64"` }
	s: S
	testing.expect_value(t, cbor.unmarshal("\xa1\x61b\xd8\x22\x7f\x62AQ\x62==\xff", &s), nil)
	testing.expect(t, slice.equal(s.b, []byte{1}))
	delete(s.b)
}
