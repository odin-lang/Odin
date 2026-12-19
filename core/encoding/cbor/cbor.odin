package encoding_cbor

import "base:intrinsics"

import "core:encoding/base64"
import "core:encoding/json"
import "core:encoding/hex"
import "core:io"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"

// If we are decoding a stream of either a map or list, the initial capacity will be this value.
INITIAL_STREAMED_CONTAINER_CAPACITY :: 8

// If we are decoding a stream of either text or bytes, the initial capacity will be this value.
INITIAL_STREAMED_BYTES_CAPACITY :: 16

// The default maximum amount of bytes to allocate on a buffer/container at once to prevent
// malicious input from causing massive allocations.
DEFAULT_MAX_PRE_ALLOC :: mem.Kilobyte

// The maximum nesting of arrays, maps and tags when decoding or unmarshalling;
// deeper input returns `.Max_Depth_Exceeded`.
MAX_DEPTH :: #config(CBOR_MAX_DEPTH, 128)

// Known/common headers are defined, undefined headers can still be valid.
// Higher 3 bits is for the major type and lower 5 bits for the additional information.
Header :: enum u8 {
	U8  = (u8(Major.Unsigned) << 5) | u8(Add.One_Byte),
	U16 = (u8(Major.Unsigned) << 5) | u8(Add.Two_Bytes),
	U32 = (u8(Major.Unsigned) << 5) | u8(Add.Four_Bytes),
	U64 = (u8(Major.Unsigned) << 5) | u8(Add.Eight_Bytes),

	Neg_U8  = (u8(Major.Negative) << 5) | u8(Add.One_Byte),
	Neg_U16 = (u8(Major.Negative) << 5) | u8(Add.Two_Bytes),
	Neg_U32 = (u8(Major.Negative) << 5) | u8(Add.Four_Bytes),
	Neg_U64 = (u8(Major.Negative) << 5) | u8(Add.Eight_Bytes),

	False = (u8(Major.Other) << 5) | u8(Add.False),
	True  = (u8(Major.Other) << 5) | u8(Add.True),

	Nil       = (u8(Major.Other) << 5) | u8(Add.Nil),
	Undefined = (u8(Major.Other) << 5) | u8(Add.Undefined),

	Simple = (u8(Major.Other) << 5) | u8(Add.One_Byte),

	F16 = (u8(Major.Other) << 5) | u8(Add.Two_Bytes),
	F32 = (u8(Major.Other) << 5) | u8(Add.Four_Bytes),
	F64 = (u8(Major.Other) << 5) | u8(Add.Eight_Bytes),

	Break = (u8(Major.Other) << 5) | u8(Add.Break),
}

// The higher 3 bits of the header which denotes what type of value it is.
Major :: enum u8 {
	Unsigned,
	Negative,
	Bytes,
	Text,
	Array,
	Map,
	Tag,
	Other,
}

// The lower 3 bits of the header which denotes additional information for the type of value.
Add :: enum u8 {
	False     = 20,
	True      = 21,
	Nil       = 22,
	Undefined = 23,

	One_Byte    = 24,
	Two_Bytes   = 25,
	Four_Bytes  = 26,
	Eight_Bytes = 27,

	Length_Unknown = 31,
	Break          = Length_Unknown,
}

Value :: union {
	u8,
	u16,
	u32,
	u64,

	Negative_U8,
	Negative_U16,
	Negative_U32,
	Negative_U64,
	
	// Pointers so the size of the Value union stays small.
	^Bytes,
	^Text,
	^Array,
	^Map,
	^Tag,

	Simple,
	f16,
	f32,
	f64,
	bool,
	Undefined,
	Nil,
}

Bytes :: []byte
Text :: string

Array :: []Value

Map :: []Map_Entry
Map_Entry :: struct {
	key:   Value, // Can be any unsigned, negative, float, Simple, bool, Text.
	value: Value,
}

Tag :: struct {
	number: Tag_Number,
	value:  Value, // Value based on the number.
}

Tag_Number :: u64

Nil       :: distinct rawptr
Undefined :: distinct rawptr

// A distinct atom-like number, range from `0..=19` and `32..=max(u8)`.
Simple :: distinct u8
Atom   :: Simple

Unmarshal_Error :: union #shared_nil {
	io.Error,
	mem.Allocator_Error,
	Decode_Data_Error,
	Unmarshal_Data_Error,
	Maybe(Unsupported_Type_Error),
}

Marshal_Error :: union #shared_nil {
	io.Error,
	mem.Allocator_Error,
	Encode_Data_Error,
	Marshal_Data_Error,
	Maybe(Unsupported_Type_Error),
}

Decode_Error :: union #shared_nil {
	io.Error,
	mem.Allocator_Error,
	Decode_Data_Error,
}

Encode_Error :: union #shared_nil {
	io.Error,
	mem.Allocator_Error,
	Encode_Data_Error,
}

Decode_Data_Error :: enum {
	None,
	Bad_Major,                // An invalid major type was encountered.
	Bad_Argument,             // A general unexpected value (most likely invalid additional info in header).
	Bad_Tag_Value,            // When the type of value for the given tag is not valid.
	Nested_Indefinite_Length, // When a chunk of an indefinite-length string is itself indefinite-length.
	Length_Too_Big,           // When the length of a container (map, array, bytes, string) is more than `max(int)`.
	Disallowed_Streaming,     // When the `.Disallow_Streaming` flag is set and a streaming header is encountered.
	Break,                    // When the `break` header was found without any stream to break off.
	Max_Depth_Exceeded,       // When arrays, maps and tags nest deeper than `MAX_DEPTH`.
}

Encode_Data_Error :: enum {
	None,
	Invalid_Simple, // When a simple is being encoded that is out of the range `0..=19` and `32..=max(u8)`.
	Int_Too_Big,    // When an int is being encoded that is larger than `max(u64)` or smaller than `-max(u64) - 1`.
	Bad_Tag_Value,  // When the type of value is not supported by the tag implementation.
}

Unmarshal_Data_Error :: enum {
	None,
	Invalid_Parameter,     // When the given `any` can not be unmarshalled into.
	Non_Pointer_Parameter, // When the given `any` is not a pointer.
	Multiple_Use_Field,    // When a map key or struct field occurs twice, without `.Allow_Duplicate_Fields`.
}

Marshal_Data_Error :: enum {
	None,
	Invalid_CBOR_Tag, // When the struct tag `cbor_tag:""` is not a registered name or number.
}

// Error that is returned when a type couldn't be marshalled into or out of, as much information
// as possible/available is added.
Unsupported_Type_Error :: struct {
	id:  typeid,
	hdr: Header,
	add: Add,
}

_unsupported :: proc(v: any, hdr: Header, add: Add = nil) -> Maybe(Unsupported_Type_Error) {
	return Unsupported_Type_Error{
		id = v.id,
		hdr = hdr,
		add = add,
	}
}

// Actual value is `-1 - x` (be careful of overflows).

Negative_U8  :: distinct u8
Negative_U16 :: distinct u16
Negative_U32 :: distinct u32
Negative_U64 :: distinct u64

// Turns the CBOR negative unsigned int type into a signed integer type.
negative_to_int :: proc {
	negative_u8_to_int,
	negative_u16_to_int,
	negative_u32_to_int,
	negative_u64_to_int,
}

negative_u8_to_int :: #force_inline proc(u: Negative_U8) -> i16 {
	return -1 - i16(u)
}

negative_u16_to_int :: #force_inline proc(u: Negative_U16) -> i32 {
	return -1 - i32(u)
}

negative_u32_to_int :: #force_inline proc(u: Negative_U32) -> i64 {
	return -1 - i64(u)
}

negative_u64_to_int :: #force_inline proc(u: Negative_U64) -> i128 {
	return -1 - i128(u)
}

// Utility for converting between the different errors when they are subsets of the other.
err_conv :: proc {
	encode_to_marshal_err,
	encode_to_marshal_err_p2,
	decode_to_unmarshal_err,
	decode_to_unmarshal_err_p,
	decode_to_unmarshal_err_p2,
}

encode_to_marshal_err :: #force_inline proc(err: Encode_Error) -> Marshal_Error {
	switch e in err {
	case nil:                 return nil
	case io.Error:            return e
	case mem.Allocator_Error: return e
	case Encode_Data_Error:   return e
	case:                     return nil
	}
}

encode_to_marshal_err_p2 :: #force_inline proc(v: $T, v2: $T2, err: Encode_Error) -> (T, T2, Marshal_Error) {
	return v, v2, err_conv(err)
}

decode_to_unmarshal_err :: #force_inline proc(err: Decode_Error) -> Unmarshal_Error {
	switch e in err {
	case nil:                 return nil
	case io.Error:            return e
	case mem.Allocator_Error: return e
	case Decode_Data_Error:   return e
	case:                     return nil
	}
}

decode_to_unmarshal_err_p :: #force_inline proc(v: $T, err: Decode_Error) -> (T, Unmarshal_Error) {
	return v, err_conv(err)
}

decode_to_unmarshal_err_p2 :: #force_inline proc(v: $T, v2: $T2, err: Decode_Error) -> (T, T2, Unmarshal_Error) {
	return v, v2, err_conv(err)
}

@(private)
_builder_err :: proc(err: $E) -> E {
	if err == io.Error.Short_Write {
		return mem.Allocator_Error.Out_Of_Memory
	}
	return err
}

// Recursively frees all memory allocated when decoding the passed value.
destroy :: proc(val: Value, allocator := context.allocator) {
	context.allocator = allocator
	#partial switch v in val {
	case ^Map:
		if v == nil { return }
		for entry in v {
			destroy(entry.key)
			destroy(entry.value)
		}
		delete(v^)
		free(v)
	case ^Array:
		if v == nil { return }
		for entry in v {
			destroy(entry)
		}
		delete(v^)
		free(v)
	case ^Text:
		if v == nil { return }
		delete(v^)
		free(v)
	case ^Bytes:
		if v == nil { return }
		delete(v^)
		free(v)
	case ^Tag:
		if v == nil { return }
		destroy(v.value)
		free(v)
	}
}

/*
to_diagnostic_format either writes or returns a human-readable representation of the value,
optionally formatted, defined as the diagnostic format in [[RFC 8949 Section 8;https://www.rfc-editor.org/rfc/rfc8949.html#name-diagnostic-notation]].

Incidentally, if the CBOR does not contain any of the additional types defined on top of JSON
this will also be valid JSON.
*/
to_diagnostic_format :: proc {
	to_diagnostic_format_string,
	to_diagnostic_format_writer,
}

// Turns the given CBOR value into a human-readable string.
// See docs on the proc group `to_diagnostic_format` for more info.
to_diagnostic_format_string :: proc(val: Value, padding := 0, allocator := context.allocator, loc := #caller_location) -> (string, mem.Allocator_Error) #optional_allocator_error {
	b := strings.builder_make(allocator, loc)
	w := strings.to_stream(&b)
	err := to_diagnostic_format_writer(w, val, padding)
	if err == .Short_Write {
		// The string builder stream only returns .Short_Write, and only if it can't write
		// (out of memory).
		strings.builder_destroy(&b)
		return "", .Out_Of_Memory
	}
	assert(err == nil)

	return strings.to_string(b), nil
}

// Writes the given CBOR value into the writer as human-readable text.
// See docs on the proc group `to_diagnostic_format` for more info.
to_diagnostic_format_writer :: proc(w: io.Writer, val: Value, padding := 0) -> io.Error {
	@(require_results)
	indent :: proc(padding: int) -> int {
		padding := padding
		if padding != -1 {
			padding += 1
		}
		return padding
	}

	@(require_results)
	dedent :: proc(padding: int) -> int {
		padding := padding
		if padding != -1 {
			padding -= 1
		}
		return padding
	}

	comma :: proc(w: io.Writer, padding: int) -> io.Error {
		_ = io.write_string(w, ", " if padding == -1 else ",") or_return
		return nil
	}

	newline :: proc(w: io.Writer, padding: int) -> io.Error {
		if padding != -1 {
			io.write_string(w, "\n") or_return
			for _ in 0..<padding {
				io.write_string(w, "\t") or_return
			}
		}
		return nil
	}

	padding := padding
	switch v in val {
	case u8:  io.write_u64(w, u64(v)) or_return
	case u16: io.write_u64(w, u64(v)) or_return
	case u32: io.write_u64(w, u64(v)) or_return
	case u64: io.write_u64(w, v) or_return
	case Negative_U8:  io.write_i64(w, i64(negative_to_int(v))) or_return
	case Negative_U16: io.write_i64(w, i64(negative_to_int(v))) or_return
	case Negative_U32: io.write_i64(w, negative_to_int(v)) or_return
	case Negative_U64: io.write_i128(w, negative_to_int(v)) or_return

	case f16: _write_diagnostic_float(w, f64(v)) or_return
	case f32: _write_diagnostic_float(w, f64(v)) or_return
	case f64: _write_diagnostic_float(w, v) or_return

	case bool: io.write_string(w, "true" if v else "false") or_return
	case Nil: io.write_string(w, "null") or_return
	case Undefined: io.write_string(w, "undefined") or_return
	case ^Bytes:
		io.write_string(w, "h'") or_return
		hex.encode_into_writer(w, v^) or_return
		io.write_string(w, "'") or_return
	case ^Text:
		json.write_quoted_json_string(w, v^) or_return
	case ^Array:
		if v == nil || len(v) == 0 {
			io.write_string(w, "[]") or_return
			return nil
		}

		io.write_string(w, "[") or_return

		padding = indent(padding)
		newline(w, padding) or_return

		for entry, i in v {
			to_diagnostic_format(w, entry, padding) or_return
			if i != len(v)-1 {
				comma(w, padding) or_return
				newline(w, padding) or_return
			}
		}

		padding = dedent(padding)
		newline(w, padding) or_return

		io.write_string(w, "]") or_return
	case ^Map:
		if v == nil || len(v) == 0 {
			io.write_string(w, "{}") or_return
			return nil
		}

		io.write_string(w, "{") or_return

		padding = indent(padding)
		newline(w, padding) or_return

		for entry, i in v {
			to_diagnostic_format(w, entry.key, padding) or_return
			io.write_string(w, ": ") or_return
			to_diagnostic_format(w, entry.value, padding) or_return
			if i != len(v)-1 {
				comma(w, padding) or_return
				newline(w, padding) or_return
			}
		}

		padding = dedent(padding)
		newline(w, padding) or_return

		io.write_string(w, "}") or_return
	case ^Tag:
		io.write_u64(w, v.number) or_return
		io.write_string(w, "(") or_return
		to_diagnostic_format(w, v.value, padding) or_return
		io.write_string(w, ")") or_return
	case Simple:
		io.write_string(w, "simple(") or_return
		io.write_uint(w, uint(v)) or_return
		io.write_string(w, ")") or_return
	}
	return nil
}

_write_diagnostic_float :: proc(w: io.Writer, f: f64) -> io.Error {
	switch {
	case math.is_nan(f):     _ = io.write_string(w, "NaN") or_return
	case math.is_inf(f,  1): _ = io.write_string(w, "Infinity") or_return
	case math.is_inf(f, -1): _ = io.write_string(w, "-Infinity") or_return
	case:
		buf: [64]byte
		a := abs(f)
		if a != 0 && (a < 1e-6 || a >= 1e21) {
			mantissa, _, exponent := strings.partition(strconv.write_float(buf[:], f, 'e', -1, 64, flags = {}), "e")
			io.write_string(w, mantissa) or_return
			if strings.index_byte(mantissa, '.') < 0 {
				io.write_string(w, ".0") or_return
			}
			io.write_byte(w, 'e') or_return
			io.write_string(w, exponent[:1]) or_return
			io.write_string(w, strings.trim_left(exponent[1:], "0")) or_return
		} else {
			s := strconv.write_float(buf[:], f, 'f', -1, 64, flags = {})
			io.write_string(w, s) or_return
			if strings.index_byte(s, '.') < 0 {
				io.write_string(w, ".0") or_return
			}
		}
	}
	return nil
}

/*
Converts from JSON to CBOR.

Everything is copied to the given allocator, the passed in JSON value can be deleted after.
*/
from_json :: proc(val: json.Value, allocator := context.allocator) -> (Value, mem.Allocator_Error) #optional_allocator_error {
	internal :: proc(val: json.Value) -> (ret: Value, err: mem.Allocator_Error) {
		switch v in val {
		case json.Null: return Nil{}, nil
		case json.Integer:
			i, major := _int_to_uint(v)
			#partial switch major {
			case .Unsigned: return i, nil
			case .Negative: return Negative_U64(i), nil
			case:           unreachable()
			}
		case json.Float:   return v, nil
		case json.Boolean: return v, nil
		case json.String:
			container := new(Text) or_return

			// We need the string to have a nil byte at the end so we clone to cstring.
			text, text_err := strings.clone_to_cstring(v)
			if text_err != nil {
				free(container)
				return nil, text_err
			}
			container^ = string(text)
			return container, nil
		case json.Array:
			arr := new(Array) or_return
			defer if err != nil { destroy(arr) }
			arr^ = make([]Value, len(v)) or_return
			for _, i in arr {
				arr[i] = internal(v[i]) or_return
			}
			return arr, nil
		case json.Object:
			m := new(Map) or_return
			defer if err != nil { destroy(m) }
			m^ = make([]Map_Entry, len(v)) or_return
			i := 0
			for mkey, mval in v {
				m[i].key   = internal(mkey) or_return
				m[i].value = internal(mval) or_return
				i += 1
			}
			return m, nil
		}
		return nil, nil
	}

	context.allocator = allocator
	return internal(val)
}

/*
Converts from CBOR to JSON, as RFC 8949 section 6.1 advises.

Byte strings become base64url strings without padding, or as a tag 21, 22 or 23 around them
hints. Bignums (tags 2 and 3) become base64url strings of their bytes, negative ones with a
leading `~`; any other tag becomes its content. Integers outside `i64` become floats.
Non-finite floats, `undefined` and simple values become `null`.

Everything is copied to the given allocator, the passed in CBOR value can be `destroy`'ed after.

If a CBOR map with non-string keys is encountered it is turned into an array of tuples.
*/
to_json :: proc(val: Value, allocator := context.allocator) -> (json.Value, mem.Allocator_Error) #optional_allocator_error {
	insert :: proc(obj: ^json.Object, key: string, elem: json.Value) -> mem.Allocator_Error {
		key_ptr, value_ptr, just_inserted, err := map_entry(obj, key)
		if err != nil {
			json.destroy_value(elem)
			return err
		}
		if !just_inserted {
			json.destroy_value(value_ptr^)
			value_ptr^ = elem
			return nil
		}
		owned, clone_err := strings.clone(key)
		if clone_err != nil {
			delete_key(obj, key)
			json.destroy_value(elem)
			return clone_err
		}
		key_ptr^   = owned
		value_ptr^ = elem
		return nil
	}

	BASE64URL_HINT :: 21
	BASE64_HINT    :: 22
	BASE16_HINT    :: 23

	encode_bytes :: proc(b: []byte, hint: Tag_Number) -> (s: string, err: mem.Allocator_Error) {
		switch hint {
		case BASE64_HINT: return base64.encode(b)
		case BASE16_HINT: return string(hex.encode_upper(b) or_return), nil
		case:             return base64.encode(b, base64.ENC_URL_TABLE, options = {.No_Padding})
		}
	}

	number :: proc(f: f64) -> json.Value {
		if math.is_nan(f) || math.is_inf(f) {
			return json.Null{}
		}
		return json.Float(f)
	}

	internal :: proc(val: Value, hint: Tag_Number) -> (ret: json.Value, err: mem.Allocator_Error) {
		switch v in val {
		case u8:  return json.Integer(v), nil
		case u16: return json.Integer(v), nil
		case u32: return json.Integer(v), nil
		case u64: return json.Integer(v) if v <= u64(max(i64)) else json.Float(v), nil

		case Negative_U8:  return json.Integer(negative_to_int(v)), nil
		case Negative_U16: return json.Integer(negative_to_int(v)), nil
		case Negative_U32: return json.Integer(negative_to_int(v)), nil
		case Negative_U64:
			i := negative_to_int(v)
			return json.Integer(i) if i >= i128(min(i64)) else json.Float(i), nil

		case f16: return number(f64(v)), nil
		case f32: return number(f64(v)), nil
		case f64: return number(v), nil

		case bool: return json.Boolean(v), nil

		case Simple, Undefined, Nil: return json.Null{}, nil

		case ^Bytes: return json.String(encode_bytes(v^, hint) or_return), nil
		case ^Text:  return json.String(strings.clone(v^) or_return), nil

		case ^Map:
			keys_all_strings :: proc(m: ^Map) -> bool {
				for entry in m {
					#partial switch kv in entry.key {
					case ^Bytes:
					case ^Text:
					case: return false
					}
				}
				return true
			}

			if keys_all_strings(v) {
				obj := make(json.Object, len(v)) or_return
				defer if err != nil { json.destroy_value(obj) }
				for entry in v {
					#partial switch kv in entry.key {
					case ^Bytes:
						k := encode_bytes(kv^, hint) or_return
						defer delete(k)
						insert(&obj, k, internal(entry.value, hint) or_return) or_return
					case ^Text:
						insert(&obj, kv^, internal(entry.value, hint) or_return) or_return
					}
				}
				return obj, nil
			} else {
				// Resort to an array of tuples if keys aren't all strings.
				arr := make(json.Array, 0, len(v)) or_return
				defer if err != nil { json.destroy_value(arr) }
				for entry in v {
					entry_arr := make(json.Array, 0, 2) or_return
					key, key_err := internal(entry.key, hint)
					if key_err != nil {
						json.destroy_value(entry_arr)
						return nil, key_err
					}
					append(&entry_arr, key)
					value, value_err := internal(entry.value, hint)
					if value_err != nil {
						json.destroy_value(entry_arr)
						return nil, value_err
					}
					append(&entry_arr, value)
					if _, append_err := append(&arr, entry_arr); append_err != nil {
						json.destroy_value(entry_arr)
						return nil, append_err
					}
				}
				return arr, nil
			}

		case ^Array:
			arr := make(json.Array, 0, len(v)) or_return
			defer if err != nil { json.destroy_value(arr) }
			for entry in v {
				elem := internal(entry, hint) or_return
				if _, append_err := append(&arr, elem); append_err != nil {
					json.destroy_value(elem)
					return nil, append_err
				}
			}
			return arr, nil

		case ^Tag:
			if b, is_bytes := v.value.(^Bytes); is_bytes && (v.number == TAG_UNSIGNED_BIG_NR || v.number == TAG_NEGATIVE_BIG_NR) {
				prefix := 1 if v.number == TAG_NEGATIVE_BIG_NR else 0
				s := make([]byte, prefix + base64.encoded_len(b^, {.No_Padding})) or_return
				if prefix == 1 {
					s[0] = '~'
				}
				_, _ = base64.encode_into_buf(s[prefix:], b^, base64.ENC_URL_TABLE, {.No_Padding})
				return json.String(string(s)), nil
			}
			if v.number >= BASE64URL_HINT && v.number <= BASE16_HINT {
				return internal(v.value, v.number)
			}
			return internal(v.value, hint)

		case: return json.Null{}, nil
		}
	}

	context.allocator = allocator
	return internal(val, BASE64URL_HINT)
}

_int_to_uint :: #force_inline proc "contextless" (v: $T) -> (u: intrinsics.type_integer_to_unsigned(T), m: Major) where intrinsics.type_is_integer(T) {
	if v < 0 {
		return intrinsics.type_integer_to_unsigned(T)(~v), .Negative
	}
	return intrinsics.type_integer_to_unsigned(T)(v), .Unsigned
}

_u128_to_u64 :: #force_inline proc(v: u128) -> (u64, Encode_Data_Error) {
	if v > u128(max(u64)) {
		return 0, .Int_Too_Big
	}

	return u64(v), nil
}

_encode_i128 :: proc(e: Encoder, v: i128) -> Encode_Error {
	u, major := _int_to_uint(v)
	return _encode_u64(e, _u128_to_u64(u) or_return, major)
}
