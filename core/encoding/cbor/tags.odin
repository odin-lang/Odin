package encoding_cbor

import "base:runtime"

import "core:encoding/base64"
import "core:io"
import "core:math"
import "core:math/big"
import "core:mem"
import "core:reflect"
import "core:strings"
import "core:time"

// Tags defined in RFC 8949 that we provide implementations for.

// UTC time in seconds, unmarshalled into a `core:time` `time.Time` or integer.
// Use the struct tag `cbor_tag:"1"` or `cbor_tag:"epoch"` to have your `time.Time` field en/decoded as epoch time.
TAG_EPOCH_TIME_NR :: 1
TAG_EPOCH_TIME_ID :: "epoch"

// Using `core:math/big`, big integers are properly encoded and decoded during marshal and unmarshal.
// These fields use this tag by default, no struct tag required.
TAG_UNSIGNED_BIG_NR :: 2
// Using `core:math/big`, big integers are properly encoded and decoded during marshal and unmarshal.
// These fields use this tag by default, no struct tag required.
TAG_NEGATIVE_BIG_NR :: 3

// TAG_DECIMAL_FRACTION :: 4  // NOTE: We could probably implement this with `math/fixed`.

// Sometimes it is beneficial to carry an embedded CBOR data item that is not meant to be decoded
// immediately at the time the enclosing data item is being decoded. Tag number 24 (CBOR data item)
// can be used to tag the embedded byte string as a single data item encoded in CBOR format.
// Use the struct tag `cbor_tag:"24"` or `cbor_tag:"cbor"` to keep a non-decoded field (string or bytes) of raw CBOR.
TAG_CBOR_NR :: 24
TAG_CBOR_ID :: "cbor"

// The contents of this tag are base64 encoded during marshal and decoded during unmarshal.
// Use the struct tag `cbor_tag:"34"` or `cbor_tag:"base64"` to have your field string or bytes field en/decoded as base64.
TAG_BASE64_NR :: 34
TAG_BASE64_ID :: "base64"

// A tag that is used to detect the contents of a binary buffer (like a file) are CBOR.
// This tag would wrap everything else, decoders can then check for this header and see if the
// given content is definitely CBOR.
// Added by the encoder if it has the flag `.Self_Described_CBOR`, decoded by default.
TAG_SELF_DESCRIBED_CBOR :: 55799

// A tag that is used to assign a textual type to the object following it.
// The tag's value must be an array of 2 items, where the first is text (describing the following type)
// and the second is any valid CBOR value.
//
// See the registration: https://datatracker.ietf.org/doc/draft-rundgren-cotx/05/
//
// We use this in Odin to marshal and unmarshal unions.
TAG_OBJECT_TYPE :: 1010

// A tag implementation that handles marshals and unmarshals for the tag it is registered on.
Tag_Implementation :: struct {
	data:      rawptr,
	unmarshal: Tag_Unmarshal_Proc,
	marshal:   Tag_Marshal_Proc,
}

// Procedure responsible for umarshalling the tag out of the reader into the given `any`.
Tag_Unmarshal_Proc :: #type proc(self: ^Tag_Implementation, d: Decoder, tag_nr: Tag_Number, v: any) -> Unmarshal_Error

// Procedure responsible for marshalling the tag in the given `any` into the given encoder.
Tag_Marshal_Proc   :: #type proc(self: ^Tag_Implementation, e: Encoder, v: any) -> Marshal_Error

// When encountering a tag in the CBOR being unmarshalled, the implementation is used to unmarshal it.
// When encountering a struct tag like `cbor_tag:"Tag_Number"`, the implementation is used to marshal it. 
_tag_implementations_nr: map[Tag_Number]Tag_Implementation

// Same as the number implementations but friendlier to use as a struct tag.
// Instead of `cbor_tag:"34"` you can use `cbor_tag:"base64"`.
_tag_implementations_id: map[string]Tag_Implementation

// Tag implementations that are always used by a type, if that type is encountered in marshal it
// will rely on the implementation to marshal it.
//
// This is good for types that don't make sense or can't marshal in its default form.
_tag_implementations_type: map[typeid]Tag_Implementation

// Register a custom tag implementation to be used when marshalling that type and unmarshalling that tag number.
tag_register_type :: proc "contextless" (impl: Tag_Implementation, nr: Tag_Number, type: typeid) {
	context = runtime.default_context()
	_tag_implementations_nr[nr] = impl
	_tag_implementations_type[type] = impl
}

// Register a custom tag implementation to be used when marshalling that tag number or marshalling
// a field with the struct tag `cbor_tag:"nr"`.
tag_register_number :: proc "contextless" (impl: Tag_Implementation, nr: Tag_Number, id: string) {
	context = runtime.default_context()
	_tag_implementations_nr[nr] = impl
	_tag_implementations_id[id] = impl
}

// Controls initialization of default tag implementations.
INITIALIZE_DEFAULT_TAGS :: #config(CBOR_INITIALIZE_DEFAULT_TAGS, !ODIN_DEFAULT_TO_PANIC_ALLOCATOR && !ODIN_DEFAULT_TO_NIL_ALLOCATOR)

@(private, init, disabled=!INITIALIZE_DEFAULT_TAGS)
tags_initialize_defaults :: proc "contextless" () {
	tags_register_defaults()
}

// Registers tags that have implementations provided by this package.
// This is done by default and can be controlled with the `CBOR_INITIALIZE_DEFAULT_TAGS` define.
tags_register_defaults :: proc "contextless" () {
	tag_register_number({nil, tag_time_unmarshal,   tag_time_marshal},   TAG_EPOCH_TIME_NR, TAG_EPOCH_TIME_ID)
	tag_register_number({nil, tag_base64_unmarshal, tag_base64_marshal}, TAG_BASE64_NR,     TAG_BASE64_ID)
	tag_register_number({nil, tag_cbor_unmarshal,   tag_cbor_marshal},   TAG_CBOR_NR,       TAG_CBOR_ID)

	// These following tags are registered at the type level and don't require an opt-in struct tag.
	// Encoding these types on its own make no sense or no data is lost to encode it.
	
	// En/Decoding of `big.Int` fields by default.
	tag_register_type({nil, tag_big_unmarshal, tag_big_marshal}, TAG_UNSIGNED_BIG_NR, big.Int)
	tag_register_type({nil, tag_big_unmarshal, tag_big_marshal}, TAG_NEGATIVE_BIG_NR, big.Int)
}

// Tag number 1 contains a numerical value counting the number of seconds from 1970-01-01T00:00Z
// in UTC time to the represented point in civil time.
//
// See RFC 8949 section 3.4.2.
@(private)
tag_time_unmarshal :: proc(_: ^Tag_Implementation, d: Decoder, _: Tag_Number, v: any) -> (err: Unmarshal_Error) {
	hdr := _decode_header(d.reader) or_return
	#partial switch hdr {
	case .F16, .F32, .F64:
		switch &dst in v {
		case time.Time:
			f: f64
			_unmarshal_any_ptr(d, &f, hdr) or_return
			whole, fract := math.modf(f)
			if !(abs(whole) < 1 << 64) {
				return .Bad_Tag_Value
			}
			nsecs := i128(whole) * 1e9 + i128(fract * 1e9)
			if nsecs < i128(min(i64)) || nsecs > i128(max(i64)) {
				return .Bad_Tag_Value
			}
			dst = time.from_nanoseconds(i64(nsecs))
			return
		}

	case:
		if maj, _ := _header_split(hdr); maj != .Unsigned && maj != .Negative {
			return .Bad_Tag_Value
		}

		switch &dst in v {
		case time.Time:
			secs: i128
			_unmarshal_any_ptr(d, &secs, hdr) or_return
			nsecs := secs * 1e9
			if nsecs < i128(min(i64)) || nsecs > i128(max(i64)) {
				return .Bad_Tag_Value
			}
			dst = time.from_nanoseconds(i64(nsecs))
			return
		}
	}

	return _unmarshal_value(d, v, hdr, 0)
}

@(private)
tag_time_marshal :: proc(_: ^Tag_Implementation, e: Encoder, v: any) -> Marshal_Error {
	switch vv in v {
	case time.Time:
		// NOTE: we lose precision here, which is one of the reasons for this tag being opt-in.
		i := time.time_to_unix(vv)

		_encode_u8(e.writer, TAG_EPOCH_TIME_NR, .Tag) or_return
		return err_conv(_encode_uint(e, _int_to_uint(i)))
	case:
		unreachable()
	}
}

@(private)
tag_big_unmarshal :: proc(_: ^Tag_Implementation, d: Decoder, tnr: Tag_Number, v: any) -> (err: Unmarshal_Error) {
	hdr := _decode_header(d.reader) or_return
	maj, add := _header_split(hdr)
	if maj != .Bytes {
		// Only bytes are supported in this tag.
		return .Bad_Tag_Value
	}

	switch &dst in v {
	case big.Int:
		bytes := err_conv(_decode_bytes(d, add)) or_return
		defer delete(bytes)

		if err := big.int_from_bytes_big(&dst, bytes); err != nil {
			return _big_unmarshal_error(err)
		}

		if tnr ==  TAG_NEGATIVE_BIG_NR {
			if err := big.int_add_digit(&dst, &dst, 1); err != nil {
				return _big_unmarshal_error(err)
			}
			dst.sign = .Negative
		}

		return
	}

	return _unsupported(v, hdr)
}

@(private)
_unmarshal_big_int :: proc(v: any, n: i128) -> (handled: bool, err: Unmarshal_Error) {
	switch &dst in v {
	case big.Int:
		if berr := big.int_set_from_integer(&dst, n); berr != nil {
			return true, _big_unmarshal_error(berr)
		}
		return true, nil
	}
	return false, nil
}

@(private)
_big_unmarshal_error :: proc(err: big.Error) -> Unmarshal_Error {
	#partial switch err {
	case .Out_Of_Memory, .Invalid_Pointer, .Invalid_Argument, .Mode_Not_Implemented:
		return runtime.Allocator_Error(u8(err))
	}
	return .Bad_Tag_Value
}

@(private)
tag_big_marshal :: proc(_: ^Tag_Implementation, e: Encoder, v: any) -> Marshal_Error {
	switch &vv in v {
	case big.Int:
		if .NaN in vv.flags || .Inf in vv.flags {
			return .Bad_Tag_Value
		}

		if bits, _ := big.count_bits(&vv); bits <= 65 {
			x, _ := big.int_get(&vv, i128)
			if u, major := _int_to_uint(x); u <= u128(max(u64)) {
				return err_conv(_encode_u64(e, u64(u), major))
			}
		}

		is_neg, err := big.is_negative(&vv)
		assert(err == nil, "should only error if not initialized, which has been checked")
		
		tnr: u8 = TAG_NEGATIVE_BIG_NR if is_neg else TAG_UNSIGNED_BIG_NR
		_encode_u8(e.writer, tnr, .Tag) or_return

		size_in_bytes, berr := big.int_to_bytes_size(&vv, false)
		assert(berr == nil, "should only error if not initialized, which has been checked")
		assert(size_in_bytes >= 0)

		borrow_byte := -1
		if is_neg {
			lsb, lerr := big.int_count_lsb(&vv)
			assert(lerr == nil, "should only error if not initialized, which has been checked")
			borrow_byte = lsb / 8

			top, terr := big.int_bitfield_extract(&vv, (size_in_bytes - 1) * 8, 8)
			assert(terr == nil, "should only error if not initialized or invalid argument (offset and count), which won't happen")
			if borrow_byte == size_in_bytes - 1 && top & 255 == 1 {
				size_in_bytes -= 1
			}
		}

		err_conv(_encode_u64(e, u64(size_in_bytes), .Bytes)) or_return

		for offset := (size_in_bytes*8)-8; offset >= 0; offset -= 8 {
			bits, derr := big.int_bitfield_extract(&vv, offset, 8)
			assert(derr == nil, "should only error if not initialized or invalid argument (offset and count), which won't happen")

			b := u8(bits & 255)
			switch {
			case offset / 8 == borrow_byte: b -= 1
			case offset / 8 <  borrow_byte: b  = 255
			}
			io.write_full(e.writer, {b}) or_return
		}
		return nil

	case: unreachable()
	}
}

@(private)
tag_cbor_unmarshal :: proc(_: ^Tag_Implementation, d: Decoder, _: Tag_Number, v: any) -> Unmarshal_Error {
	hdr := _decode_header(d.reader) or_return
	major, add := _header_split(hdr)
	#partial switch major {
	case .Bytes:
		ti := reflect.type_info_base(type_info_of(v.id))
		return _unmarshal_bytes(d, v, ti, hdr, add)
		
	case: return .Bad_Tag_Value
	}
}

@(private)
tag_cbor_marshal :: proc(_: ^Tag_Implementation, e: Encoder, v: any) -> Marshal_Error {
	_encode_u8(e.writer, TAG_CBOR_NR, .Tag) or_return
	ti := runtime.type_info_base(type_info_of(v.id))
	#partial switch t in ti.variant {
	case ^runtime.Type_Info_String:
		a := any{v.data, ti.id}
		switch s in a {
		case string:  return err_conv(_encode_bytes(e, transmute([]byte)s))
		case cstring: return err_conv(_encode_bytes(e, transmute([]byte)string(s)))
		}
		return .Bad_Tag_Value
	case ^runtime.Type_Info_Array:
		elem_base := reflect.type_info_base(t.elem)
		if elem_base.id != byte { return .Bad_Tag_Value }
		return marshal_into(e, v)
	case ^runtime.Type_Info_Slice:
		elem_base := reflect.type_info_base(t.elem)
		if elem_base.id != byte { return .Bad_Tag_Value }
		return marshal_into(e, v)
	case ^runtime.Type_Info_Dynamic_Array:
		elem_base := reflect.type_info_base(t.elem)
		if elem_base.id != byte { return .Bad_Tag_Value }
		return marshal_into(e, v)
	case:
		return .Bad_Tag_Value
	}
}

@(private)
tag_base64_unmarshal :: proc(_: ^Tag_Implementation, d: Decoder, _: Tag_Number, v: any) -> (err: Unmarshal_Error) {
	hdr        := _decode_header(d.reader) or_return
	major, add := _header_split(hdr)
	ti         := reflect.type_info_base(type_info_of(v.id))

	if major != .Text && major != .Bytes {
		return .Bad_Tag_Value
	}

	bytes := string(err_conv(_decode_bytes(d, add, major, context.temp_allocator)) or_return)
	defer delete(bytes, context.temp_allocator)

	#partial switch t in ti.variant {
	case ^reflect.Type_Info_String:
		if t.encoding != .UTF_8 { return _unsupported(v, hdr) }
		if t.is_cstring {
			// Convert this using an auxiliary builder so we get a terminating null character.
			length, derr := base64.decoded_len(bytes)
			if derr != nil {
				err = err_from_b64(derr)
				return
			}
			builder := strings.builder_make(0, length+1) or_return
			if derr := b64_decode_into(strings.to_stream(&builder), bytes); derr != nil {
				strings.builder_destroy(&builder)
				return _builder_err(derr)
			}

			raw  := (^cstring)(v.data)
			raw^  = cstring(raw_data(builder.buf))
		} else {
			raw  := (^string)(v.data)
			raw^  = string(b64_decode(bytes) or_return)
		}

		return

	case ^reflect.Type_Info_Slice:
		elem_base := reflect.type_info_base(t.elem)

		if elem_base.id != byte { return _unsupported(v, hdr) }

		raw  := (^[]byte)(v.data)
		raw^  = b64_decode(bytes) or_return
		return

	case ^reflect.Type_Info_Dynamic_Array:
		elem_base := reflect.type_info_base(t.elem)

		if elem_base.id != byte { return _unsupported(v, hdr) }

		decoded := b64_decode(bytes) or_return

		raw           := (^mem.Raw_Dynamic_Array)(v.data)
		raw.data       = raw_data(decoded)
		raw.len        = len(decoded)
		raw.cap        = len(decoded)
		raw.allocator  = context.allocator
		return

	case ^reflect.Type_Info_Array:
		elem_base := reflect.type_info_base(t.elem)

		if elem_base.id != byte { return _unsupported(v, hdr) }

		decoded_length, derr := base64.decoded_len(bytes)
		if derr != nil {
			err = err_from_b64(derr)
			return
		}
		if decoded_length > t.count { return _unsupported(v, hdr) }

		slice := ([^]byte)(v.data)[:t.count]
		// TODO: base64 can decode directly into a byte buffer.
		decoded := b64_decode(bytes) or_return
		defer delete(decoded)
		mem.zero_slice(slice)
		copy(slice, decoded)
		return
	}

	return _unsupported(v, hdr)
}

@(private)
tag_base64_marshal :: proc(_: ^Tag_Implementation, e: Encoder, v: any) -> Marshal_Error {
	_encode_u8(e.writer, TAG_BASE64_NR, .Tag) or_return

	ti := runtime.type_info_base(type_info_of(v.id))
	a := any{v.data, ti.id}

	bytes: []byte
	switch val in a {
	case string:        bytes = transmute([]byte)val
	case cstring:       bytes = transmute([]byte)string(val)
	case []byte:        bytes = val
	case [dynamic]byte: bytes = val[:]
	case:
		#partial switch t in ti.variant {
		case ^runtime.Type_Info_Array:
			if t.elem.id != byte { return .Bad_Tag_Value }
			bytes = ([^]byte)(v.data)[:t.count]
		case:
			return .Bad_Tag_Value
		}
	}

	out_len := base64.encoded_len(bytes)
	err_conv(_encode_u64(e, u64(out_len), .Text)) or_return
	return base64.encode_into(e.writer, bytes)
}

@(private="file")
err_from_b64 :: proc(err: base64.Error) -> Unmarshal_Error {
	switch e in err {
	case runtime.Allocator_Error:
		return e
	case io.Error:
		return e
	case base64.Decode_Error:
		return Decode_Data_Error.Bad_Tag_Value
	}

	// Should NEVER happen, but fail gracefully.
	return io.Error.Unknown
}

@(private="file")
b64_decode :: proc(data: string) -> ([]byte, Unmarshal_Error) {
	decoded, err := base64.decode(data)
	if err == nil {
		return decoded, nil
	}

	return nil, err_from_b64(err)
}

@(private="file")
b64_decode_into :: proc(w: io.Writer, data: string) -> Unmarshal_Error {
	if err := base64.decode_into(w, data); err != nil {
		return err_from_b64(err)
	}
	return nil
}
