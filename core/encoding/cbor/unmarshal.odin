package encoding_cbor

import "base:intrinsics"
import "base:runtime"

import "core:io"
import "core:mem"
import "core:reflect"
import "core:strings"
import "core:unicode/utf8"

/*
Unmarshals the given CBOR into the given pointer using reflection.
Types that require allocation are allocated using the given allocator.

On error, everything allocated so far stays reachable from the destination, so freeing the
destination as usual frees it; nothing is freed behind the caller's back.

Some temporary allocations are done on the given `temp_allocator`, but, if you want to,
this can be set to a "normal" allocator, because the necessary `delete` and `free` calls are still made.
This is helpful when the CBOR size is so big that you don't want to collect all the temporary allocations until the end.

Disable streaming/indeterminate lengths with the `.Disallow_Streaming` flag.

Shrink excess bytes in buffers and containers with the `.Shrink_Excess` flag.

Mark the input as trusted input with the `.Trusted_Input` flag, this turns off the safety feature
of not pre-allocating more than `max_pre_alloc` bytes before reading into the bytes. You should only
do this when you own both sides of the encoding and are sure there can't be malicious bytes used as
an input.
*/
unmarshal :: proc {
	unmarshal_from_reader,
	unmarshal_from_string,
	unmarshal_from_bytes,
}

unmarshal_from_reader :: proc(r: io.Reader, ptr: ^$T, flags := Decoder_Flags{}, allocator := context.allocator, temp_allocator := context.temp_allocator, loc := #caller_location) -> (err: Unmarshal_Error) {
	return unmarshal_from_decoder(Decoder{ DEFAULT_MAX_PRE_ALLOC, flags, r }, ptr, allocator, temp_allocator, loc)
}

// Unmarshals from a string, see docs on the proc group `Unmarshal` for more info.
unmarshal_from_string :: proc(s: string, ptr: ^$T, flags := Decoder_Flags{}, allocator := context.allocator, temp_allocator := context.temp_allocator, loc := #caller_location) -> (err: Unmarshal_Error) {
	sr: strings.Reader
	r := strings.to_reader(&sr, s)
	return unmarshal_from_reader(r, ptr, flags, allocator, temp_allocator, loc)
}

// Unmarshals from a slice of bytes, see docs on the proc group `Unmarshal` for more info.
unmarshal_from_bytes :: proc(bytes: []byte, ptr: ^$T, flags := Decoder_Flags{}, allocator := context.allocator, temp_allocator := context.temp_allocator, loc := #caller_location) -> (err: Unmarshal_Error) {
	return unmarshal_from_string(string(bytes), ptr, flags, allocator, temp_allocator, loc)
}

unmarshal_from_decoder :: proc(d: Decoder, ptr: ^$T, allocator := context.allocator, temp_allocator := context.temp_allocator, loc := #caller_location) -> (err: Unmarshal_Error) {
	d := d

	if d.max_pre_alloc <= 0 {
		d.max_pre_alloc = DEFAULT_MAX_PRE_ALLOC
	}

	err = _unmarshal_any_ptr(d, ptr, nil, allocator, temp_allocator, loc)

	// Normal EOF does not exist here, we try to read the exact amount that is said to be provided.
	if err == .EOF { err = .Unexpected_EOF }
	return

}

_unmarshal_any_ptr :: proc(d: Decoder, v: any, hdr: Maybe(Header) = nil, allocator := context.allocator, temp_allocator := context.temp_allocator, loc := #caller_location) -> Unmarshal_Error {
	context.allocator = allocator
	context.temp_allocator = temp_allocator
	v := v

	if v == nil || v.id == nil {
		return .Invalid_Parameter
	}

	v = reflect.any_base(v)
	ti := type_info_of(v.id)
	if !reflect.is_pointer(ti) || ti.id == rawptr {
		return .Non_Pointer_Parameter
	}

	data := (^rawptr)(v.data)^
	if data == nil {
		return .Invalid_Parameter
	}
	return _unmarshal_value(d, any{data, ti.variant.(^reflect.Type_Info_Pointer).elem.id}, hdr.? or_else (_decode_header(d.reader) or_return), 0, loc)
}

_unmarshal_value :: proc(d: Decoder, v: any, hdr: Header, depth: int, loc := #caller_location) -> (err: Unmarshal_Error) {
	v := v
	ti := reflect.type_info_base(type_info_of(v.id))

	// If it's a union with only one variant, then treat it as that variant
	if u, ok := ti.variant.(^reflect.Type_Info_Union); ok && len(u.variants) == 1 {
		#partial switch hdr {
		case .Nil, .Undefined: // no-op.
		case:
			variant := u.variants[0]
			v.id = variant.id
			ti = reflect.type_info_base(variant)
			if !reflect.is_pointer_internally(variant) {
				tag := any{rawptr(uintptr(v.data) + u.tag_offset), u.tag_type.id}
				assigned := _assign_int(tag, 1)
				assert(assigned)
			}
		}
	}

	// Allow generic unmarshal by doing it into a `Value`.
	switch &dst in v {
	case Value:
		dst = err_conv(_decode_from_decoder(d, hdr, depth, context.allocator, loc)) or_return
		return
	}

	maj, add := _header_split(hdr)
	switch maj {
	case .Unsigned, .Negative, .Other:
		return _unmarshal_scalar(d, v, ti, hdr)
	case .Tag:   return _unmarshal_tagged(d, v, ti, hdr, add, depth, loc)
	case .Bytes: return _unmarshal_bytes(d, v, ti, hdr, add, loc)
	case .Text:  return _unmarshal_string(d, v, ti, hdr, add, loc)
	case .Array: return _unmarshal_array(d, v, ti, hdr, add, depth, loc)
	case .Map:   return _unmarshal_map(d, v, ti, hdr, add, depth, loc)
	}

	return .Bad_Major
}

_unmarshal_tagged :: #force_no_inline proc(d: Decoder, v: any, ti: ^reflect.Type_Info, hdr: Header, add: Add, depth: int, loc := #caller_location) -> (err: Unmarshal_Error) {
	switch &dst in v {
	case ^Tag:
		dst = _unmarshal_tag(d, add, depth, loc) or_return
		return
	case Tag:
		t := _unmarshal_tag(d, add, depth, loc) or_return
		dst = t^
		free(t)
		return
	}

	if depth >= MAX_DEPTH { return .Max_Depth_Exceeded }

	nr := err_conv(_decode_uint_as_u64(d.reader, add)) or_return

	// Custom tag implementations.
	if impl, ok := _tag_implementations_nr[nr]; ok {
		return impl->unmarshal(d, nr, v)
	} else if nr == TAG_OBJECT_TYPE {
		return _unmarshal_union(d, v, ti, hdr, depth + 1, loc)
	} else {
		// Discard the tag info and unmarshal as its value.
		return _unmarshal_value(d, v, _decode_header(d.reader) or_return, depth + 1, loc)
	}
}

_unmarshal_scalar :: #force_no_inline proc(d: Decoder, v: any, ti: ^reflect.Type_Info, hdr: Header) -> (err: Unmarshal_Error) {
	r := d.reader
	fits_only := .Disallow_Integer_Wrap in d.flags
	maj, add := _header_split(hdr)
	#partial switch maj {
	case .Unsigned:
		n := err_conv(_decode_uint_as_u64(r, add)) or_return
		if handled := _unmarshal_big_int(v, i128(n)) or_return; handled { return }
		if !_assign_int(v, n, fits_only) { return _unsupported(v, hdr, add) }
		return

	case .Negative:
		n := err_conv(_decode_uint_as_u64(r, add)) or_return

		switch &dst in v {
		case Negative_U8:
			if n > u64(max(u8))  { return _unsupported(v, hdr, add) }
			dst = Negative_U8(n)
			return
		case Negative_U16:
			if n > u64(max(u16)) { return _unsupported(v, hdr, add) }
			dst = Negative_U16(n)
			return
		case Negative_U32:
			if n > u64(max(u32)) { return _unsupported(v, hdr, add) }
			dst = Negative_U32(n)
			return
		case Negative_U64:
			dst = Negative_U64(n)
			return
		}

		if handled := _unmarshal_big_int(v, -1 - i128(n)) or_return; handled { return }

		if reflect.is_unsigned(ti) { return _unsupported(v, hdr, add) }

		if !_assign_int(v, -1 - i128(n), fits_only) { return _unsupported(v, hdr, add) }
		return

	case .Other:
		switch add {
		case .False, .True:
			if !_assign_bool(v, add == .True) { return _unsupported(v, hdr) }

		case .Nil, .Undefined:
			mem.zero(v.data, ti.size)

		case .Two_Bytes:
			decoded := _decode_f16(r) or_return
			if !_assign_float(v, decoded) { return _unsupported(v, hdr) }

		case .Four_Bytes:
			decoded := _decode_f32(r) or_return
			if !_assign_float(v, decoded) { return _unsupported(v, hdr) }

		case .Eight_Bytes:
			decoded := _decode_f64(r) or_return
			if !_assign_float(v, decoded) { return _unsupported(v, hdr) }

		case .Break:
			return .Break

		case .One_Byte:
			decoded := err_conv(_decode_simple(r)) or_return

			// NOTE: Because this is a special type and not to be treated as a general integer,
			// We only put the value of it in fields that are explicitly of type `Simple`.
			switch &dst in v {
			case Simple: dst = decoded
			case:        return _unsupported(v, hdr)
			}

		case:
			decoded := err_conv(_decode_tiny_simple(add)) or_return
			switch &dst in v {
			case Simple: dst = decoded
			case:        return _unsupported(v, hdr, add)
			}
		}
	}
	return
}

_unmarshal_tag :: proc(d: Decoder, add: Add, depth: int, loc := #caller_location) -> (t: ^Tag, err: Unmarshal_Error) {
	tval := err_conv(_decode_tag_ptr(d, add, depth, context.allocator, loc)) or_return
	if tag, is_tag := tval.(^Tag); is_tag {
		return tag, nil
	}

	destroy(tval)
	return nil, .Bad_Tag_Value
}

_unmarshal_text :: proc(d: Decoder, v: any, t: ^reflect.Type_Info_String, major: Major, add: Add, loc := #caller_location) -> Unmarshal_Error {
	text := string(err_conv(_decode_bytes(d, add, major, context.allocator, loc)) or_return)

	if t.is_cstring {
		assert_safe_for_cstring(text)
		(^cstring)(v.data)^ = cstring(raw_data(text))
	} else {
		(^string)(v.data)^ = text
	}
	return nil
}

_unmarshal_bytes :: proc(d: Decoder, v: any, ti: ^reflect.Type_Info, hdr: Header, add: Add, loc := #caller_location) -> (err: Unmarshal_Error) {
	#partial switch t in ti.variant {
	case ^reflect.Type_Info_String:
		if t.encoding != .UTF_8 { break }
		return _unmarshal_text(d, v, t, .Bytes, add, loc)

	case ^reflect.Type_Info_Slice:
		elem_base := reflect.type_info_base(t.elem)

		if elem_base.id != byte { return _unsupported(v, hdr) }

		bytes := err_conv(_decode_bytes(d, add, allocator=context.allocator, loc=loc)) or_return
		raw   := (^mem.Raw_Slice)(v.data)
		raw^   = transmute(mem.Raw_Slice)bytes
		return

	case ^reflect.Type_Info_Dynamic_Array:
		elem_base := reflect.type_info_base(t.elem)

		if elem_base.id != byte { return _unsupported(v, hdr) }

		bytes         := err_conv(_decode_bytes(d, add, allocator=context.allocator, loc=loc)) or_return
		raw           := (^mem.Raw_Dynamic_Array)(v.data)
		raw.data       = raw_data(bytes)
		raw.len        = len(bytes)
		raw.cap        = len(bytes)
		raw.allocator  = context.allocator
		return

	case ^reflect.Type_Info_Array:
		elem_base := reflect.type_info_base(t.elem)

		if elem_base.id != byte { return _unsupported(v, hdr) }

		bytes := err_conv(_decode_bytes(d, add, allocator=context.temp_allocator)) or_return
		defer delete(bytes, context.temp_allocator)

		if len(bytes) > t.count { return _unsupported(v, hdr) }

		// Copy into array type, delete original.
		mem.zero(v.data, ti.size)
		copy(([^]byte)(v.data)[:t.count], bytes)
		return

	case ^reflect.Type_Info_Fixed_Capacity_Dynamic_Array:
		elem_base := reflect.type_info_base(t.elem)

		if elem_base.id != byte { return _unsupported(v, hdr) }

		bytes := err_conv(_decode_bytes(d, add, allocator=context.temp_allocator)) or_return
		defer delete(bytes, context.temp_allocator)

		if len(bytes) > t.capacity { return _unsupported(v, hdr) }

		// Copy into array type, delete original.
		mem.zero(v.data, ti.size)
		(^int)(uintptr(v.data) + t.len_offset)^ = copy(([^]byte)(v.data)[:t.capacity], bytes)
		return
	}

	return _unsupported(v, hdr)
}

_unmarshal_string :: proc(d: Decoder, v: any, ti: ^reflect.Type_Info, hdr: Header, add: Add, loc := #caller_location) -> (err: Unmarshal_Error) {
	#partial switch t in ti.variant {
	case ^reflect.Type_Info_String:
		if t.encoding != .UTF_8 { break }
		return _unmarshal_text(d, v, t, .Text, add, loc)

	// Enum by its variant name.
	case ^reflect.Type_Info_Enum:
		text := err_conv(_decode_text(d, add, allocator=context.temp_allocator, loc=loc)) or_return
		defer delete(text, context.temp_allocator, loc)

		for name, i in t.names {
			if name == text {
				if !_assign_int(any{v.data, ti.id}, t.values[i]) { return _unsupported(v, hdr) }
				return
			}
		}

	case ^reflect.Type_Info_Rune:
		text := err_conv(_decode_text(d, add, allocator=context.temp_allocator, loc=loc)) or_return
		defer delete(text, context.temp_allocator, loc)

		r := (^rune)(v.data)
		dr, n := utf8.decode_rune(text)
		if n == 0 || n < len(text) || (dr == utf8.RUNE_ERROR && n == 1) {
			return _unsupported(v, hdr)
		}

		r^ = dr
		return
	}

	return _unsupported(v, hdr)
}

_unmarshal_array :: proc(d: Decoder, v: any, ti: ^reflect.Type_Info, hdr: Header, add: Add, depth: int, loc := #caller_location) -> (err: Unmarshal_Error) {
	// Allow generically storing the values array.
	switch &dst in v {
	case ^Array:
		dst = err_conv(_decode_array_ptr(d, add, depth, context.allocator, loc)) or_return
		return
	case Array:
		dst = err_conv(_decode_array(d, add, depth, context.allocator, loc)) or_return
		return
	}

	if depth >= MAX_DEPTH { return .Max_Depth_Exceeded }

	fixed :: #force_no_inline proc(d: Decoder, v: any, size: int, elem: ^reflect.Type_Info, count: int, hdr: Header, add: Add, depth: int, loc: runtime.Source_Code_Location, len_ptr: ^int = nil) -> (err: Unmarshal_Error) {
		length, _ := err_conv(_decode_len_container(d, add, elem.size)) or_return
		if length > count {
			return _unsupported(v, hdr)
		}

		mem.zero(v.data, size)
		da := mem.Raw_Dynamic_Array{v.data, 0, count, {}}
		err = _unmarshal_elements(d, v, hdr, &da, elem, length, false, depth, loc)
		if len_ptr != nil {
			len_ptr^ = da.len
		}
		return
	}

	float_of_size :: proc(size: int) -> ^reflect.Type_Info {
		switch size {
		case 2:  return type_info_of(f16)
		case 4:  return type_info_of(f32)
		case:    return type_info_of(f64)
		}
	}

	#partial switch t in ti.variant {
	case ^reflect.Type_Info_Slice:
		return _unmarshal_growable(d, v, hdr, add, t.elem, true, depth, loc)

	case ^reflect.Type_Info_Dynamic_Array:
		return _unmarshal_growable(d, v, hdr, add, t.elem, false, depth, loc)

	case ^reflect.Type_Info_Array:
		return fixed(d, v, ti.size, t.elem, t.count, hdr, add, depth, loc)

	case ^reflect.Type_Info_Enumerated_Array:
		return fixed(d, v, ti.size, t.elem, t.count, hdr, add, depth, loc)

	case ^reflect.Type_Info_Fixed_Capacity_Dynamic_Array:
		return fixed(d, v, ti.size, t.elem, t.capacity, hdr, add, depth, loc, (^int)(uintptr(v.data) + t.len_offset))

	case ^reflect.Type_Info_Complex:
		return fixed(d, v, ti.size, float_of_size(ti.size / 2), 2, hdr, add, depth, loc)

	case ^reflect.Type_Info_Quaternion:
		return fixed(d, v, ti.size, float_of_size(ti.size / 4), 4, hdr, add, depth, loc)

	case ^reflect.Type_Info_Matrix:
		count := (t.row_count if t.layout == .Row_Major else t.column_count) * t.elem_stride
		return fixed(d, v, ti.size, t.elem, count, hdr, add, depth, loc)

	case ^reflect.Type_Info_Simd_Vector:
		return fixed(d, v, ti.size, t.elem, t.count, hdr, add, depth, loc)
	}

	return _unsupported(v, hdr)
}

_unmarshal_growable :: #force_no_inline proc(d: Decoder, v: any, hdr: Header, add: Add, elem: ^reflect.Type_Info, is_slice: bool, depth: int, loc := #caller_location) -> (err: Unmarshal_Error) {
	length, scap := err_conv(_decode_len_container(d, add, elem.size)) or_return

	da := mem.Raw_Dynamic_Array{nil, 0, 0, context.allocator}
	if !runtime.__dynamic_array_reserve(&da, elem.size, elem.align, scap, loc) {
		return .Out_Of_Memory
	}

	err = _unmarshal_elements(d, v, hdr, &da, elem, length, true, depth, loc)
	if err == nil && .Shrink_Excess in d.flags {
		// Ignoring an error here, but this is not critical to succeed.
		_ = runtime.__dynamic_array_shrink(&da, elem.size, elem.align, da.len, loc=loc)
	}

	if is_slice {
		(^mem.Raw_Slice)(v.data)^ = {da.data, da.len}
	} else {
		(^mem.Raw_Dynamic_Array)(v.data)^ = da
	}
	return
}

_unmarshal_elements :: proc(d: Decoder, v: any, hdr: Header, da: ^mem.Raw_Dynamic_Array, elem: ^reflect.Type_Info, length: int, growable: bool, depth: int, loc := #caller_location) -> Unmarshal_Error {
	for idx := 0; length == -1 || idx < length; idx += 1 {
		elem_hdr := _decode_header(d.reader) or_return
		if length == -1 && elem_hdr == .Break { break }

		if da.len >= da.cap {
			if !growable { return _unsupported(v, hdr) }
			if !runtime.__dynamic_array_reserve(da, elem.size, elem.align, max(2 * da.cap, 8), loc) {
				return .Out_Of_Memory
			}
		}

		elem_ptr := rawptr(uintptr(da.data) + uintptr(da.len * elem.size))
		mem.zero(elem_ptr, elem.size)
		da.len += 1
		_unmarshal_value(d, any{elem_ptr, elem.id}, elem_hdr, depth + 1, loc) or_return
	}
	return nil
}

_unmarshal_map :: proc(d: Decoder, v: any, ti: ^reflect.Type_Info, hdr: Header, add: Add, depth: int, loc := #caller_location) -> (err: Unmarshal_Error) {
	// Allow generically storing the map array.
	switch &dst in v {
	case ^Map:
		dst = err_conv(_decode_map_ptr(d, add, depth, context.allocator, loc)) or_return
		return
	case Map:
		dst = err_conv(_decode_map(d, add, depth, context.allocator, loc)) or_return
		return
	}

	if depth >= MAX_DEPTH { return .Max_Depth_Exceeded }

	#partial switch t in ti.variant {
	case ^reflect.Type_Info_Struct: return _unmarshal_struct(d, v, ti, t, hdr, add, depth, loc)
	case ^reflect.Type_Info_Map:    return _unmarshal_map_entries(d, v, t, add, depth, loc)
	}
	return _unsupported(v, hdr)
}

_unmarshal_struct :: #force_no_inline proc(d: Decoder, v: any, ti: ^reflect.Type_Info, t: ^reflect.Type_Info_Struct, hdr: Header, add: Add, depth: int, loc := #caller_location) -> (err: Unmarshal_Error) {
	r := d.reader
	if .raw_union in t.flags {
		return _unsupported(v, hdr)
	}

	length, _ := err_conv(_decode_len_container(d, add)) or_return
	fields := reflect.struct_fields_zipped(ti.id)

	seen := make([]bool, len(fields), context.temp_allocator) or_return
	defer delete(seen, context.temp_allocator)

	for idx := 0; length == -1 || idx < length; idx += 1 {
		key_hdr := _decode_header(r) or_return
		if length == -1 && key_hdr == .Break { break }

		// Decode key, keys can only be strings.
		key_maj, key_add := _header_split(key_hdr)
		if key_maj != .Text && key_maj != .Bytes {
			return _unsupported(v, key_hdr)
		}
		key := string(err_conv(_decode_bytes(d, key_add, key_maj, context.temp_allocator, loc)) or_return)
		defer delete(key, context.temp_allocator)

		// Find matching field.
		use_field_idx := -1
		{
			for field, field_idx in fields {
				tag_value := string(reflect.struct_tag_get(field.tag, "cbor"))
				if tag_value == "-" {
					continue
				}

				if key == tag_value {
					use_field_idx = field_idx
					break
				}

				if key == field.name {
					// No break because we want to still check remaining struct tags.
					use_field_idx = field_idx
				}
			}

			if use_field_idx >= 0 && seen[use_field_idx] {
				if .Allow_Duplicate_Fields not_in d.flags {
					return .Multiple_Use_Field
				}
				use_field_idx = -1
			}

			// Skips unused map entries.
			if use_field_idx < 0 {
				_skip_value(d, depth + 1, loc) or_return
				continue
			}
		}

		seen[use_field_idx] = true
		field := fields[use_field_idx]
		ptr   := rawptr(uintptr(v.data) + field.offset)
		fany  := any{ptr, field.type.id}
		_unmarshal_value(d, fany, _decode_header(r) or_return, depth + 1, loc) or_return
	}

	return
}

_unmarshal_map_entries :: #force_no_inline proc(d: Decoder, v: any, t: ^reflect.Type_Info_Map, add: Add, depth: int, loc := #caller_location) -> (err: Unmarshal_Error) {
	r := d.reader
	raw_map := (^mem.Raw_Map)(v.data)
	if raw_map.allocator.procedure == nil {
		raw_map.allocator = context.allocator
	}

	length, scap := err_conv(_decode_len_container(d, add, t.key.size + t.value.size)) or_return
	if length > 0 {
		// Reserve space before setting so we can return allocation errors and be efficient on big maps.
		runtime.map_reserve_dynamic(raw_map, t.map_info, uintptr(runtime.map_len(raw_map^) + scap), loc) or_return
	}

	had_keys := runtime.map_len(raw_map^) > 0
	seen := mem.Raw_Map{allocator = context.temp_allocator}
	defer _ = runtime.map_free_dynamic(seen, t.map_info)

	key_backing := mem.alloc_bytes(t.key.size, t.key.align, context.temp_allocator) or_return
	defer delete(key_backing, context.temp_allocator)
	key := any{raw_data(key_backing), t.key.id}

	zero_value := mem.alloc_bytes(t.value.size, t.value.align, context.temp_allocator) or_return
	defer delete(zero_value, context.temp_allocator)

	for idx := 0; length == -1 || idx < length; idx += 1 {
		key_hdr := _decode_header(r) or_return
		if length == -1 && key_hdr == .Break { break }

		mem.zero_slice(key_backing)
		if err = _unmarshal_value(d, key, key_hdr, depth + 1, loc); err != nil {
			_destroy_key(key)
			return
		}

		if runtime.map_exists_dynamic(seen if had_keys else raw_map^, t.map_info, uintptr(key.data)) {
			_destroy_key(key)
			if .Allow_Duplicate_Fields not_in d.flags {
				return .Multiple_Use_Field
			}
			_skip_value(d, depth + 1, loc) or_return
			continue
		}

		key_ptr, value_ptr: rawptr
		if had_keys {
			hash := t.map_info.key_hasher(key.data, runtime.map_seed(raw_map^))
			key_ptr, value_ptr = runtime.__dynamic_map_get_key_and_value(raw_map, t.map_info, hash, key.data)
		}

		if value_ptr != nil {
			_destroy_key(key)
			mem.zero(value_ptr, t.value.size)
		} else {
			serr: runtime.Allocator_Error
			value_ptr, serr = runtime.__dynamic_map_set_without_hash(raw_map, t.map_info, key.data, raw_data(zero_value), loc)
			if serr != nil {
				_destroy_key(key)
				return serr
			}
			key_ptr = key.data
		}

		if had_keys {
			_ = runtime.__dynamic_map_set_without_hash(&seen, t.map_info, key_ptr, raw_data(zero_value), loc) or_return
		}

		_unmarshal_value(d, any{value_ptr, t.value.id}, _decode_header(r) or_return, depth + 1, loc) or_return
	}

	if .Shrink_Excess in d.flags {
		_, _ = runtime.map_shrink_dynamic(raw_map, t.map_info)
	}
	return
}

_skip_value :: proc(d: Decoder, depth: int, loc := #caller_location) -> Unmarshal_Error {
	val := err_conv(_decode_from_decoder(d, nil, depth, context.temp_allocator, loc)) or_return
	destroy(val, context.temp_allocator)
	return nil
}

_destroy_key :: proc(key: any) {
	switch k in key {
	case Value:  destroy(k);         return
	case ^Tag:   destroy(Value(k));  return
	case ^Array: destroy(Value(k));  return
	case ^Map:   destroy(Value(k));  return
	}

	#partial switch t in reflect.type_info_base(type_info_of(key.id)).variant {
	case ^reflect.Type_Info_String:
		if t.is_cstring {
			delete((^cstring)(key.data)^)
		} else {
			delete((^string)(key.data)^)
		}
	case ^reflect.Type_Info_Array:
		for i in 0..<t.count {
			_destroy_key(any{rawptr(uintptr(key.data) + uintptr(i * t.elem_size)), t.elem.id})
		}
	case ^reflect.Type_Info_Enumerated_Array:
		for i in 0..<t.count {
			_destroy_key(any{rawptr(uintptr(key.data) + uintptr(i * t.elem_size)), t.elem.id})
		}
	case ^reflect.Type_Info_Struct:
		for i in 0..<int(t.field_count) {
			_destroy_key(any{rawptr(uintptr(key.data) + t.offsets[i]), t.types[i].id})
		}
	case ^reflect.Type_Info_Union:
		if id := reflect.union_variant_typeid(key); id != nil {
			_destroy_key(any{key.data, id})
		}
	}
}

// Unmarshal into a union, based on the `TAG_OBJECT_TYPE` tag of the spec, it denotes a tag which
// contains an array of exactly two elements, the first is a textual representation of the following
// CBOR value's type.
_unmarshal_union :: proc(d: Decoder, v: any, ti: ^reflect.Type_Info, hdr: Header, depth: int, loc := #caller_location) -> (err: Unmarshal_Error) {
	r := d.reader
	#partial switch t in ti.variant {
	case ^reflect.Type_Info_Union:
		if depth >= MAX_DEPTH { return .Max_Depth_Exceeded }

		n_items: int
		idhdr: Header
		target_name: string
		{
			vhdr := _decode_header(r) or_return
			vmaj, vadd := _header_split(vhdr)
			if vmaj != .Array {
				return .Bad_Tag_Value
			}

			n_items, _ = err_conv(_decode_len_container(d, vadd)) or_return
			if n_items != 2 && n_items != -1 {
				return .Bad_Tag_Value
			}

			idhdr = _decode_header(r) or_return
			idmaj, idadd := _header_split(idhdr)
			if idmaj != .Text {
				return .Bad_Tag_Value
			}

			target_name = err_conv(_decode_text(d, idadd, context.temp_allocator)) or_return
		}
		defer delete(target_name, context.temp_allocator)

		for variant, i in t.variants {
			tag := i64(i)
			if !t.no_nil {
				tag += 1
			}

			matches: bool
			#partial switch vti in variant.variant {
			case ^reflect.Type_Info_Named:
				matches = vti.name == target_name
			case:
				builder := strings.builder_make(context.temp_allocator)
				defer strings.builder_destroy(&builder)

				reflect.write_type(&builder, variant)
				matches = strings.to_string(builder) == target_name
			}
			if !matches {
				continue
			}

			reflect.set_union_variant_raw_tag(v, tag)
			_unmarshal_value(d, any{v.data, variant.id}, _decode_header(r) or_return, depth + 1, loc) or_return
			if n_items == -1 {
				if end := _decode_header(r) or_return; end != .Break {
					return .Bad_Tag_Value
				}
			}
			return
		}

		// No variant matched.
		return _unsupported(v, idhdr)

	case:
		// Not a union.
		return _unsupported(v, hdr)
	}
}

_assign_int :: proc(val: any, i: $T, fits_only := false) -> bool {
	v: any
	if _, is_bit_set := type_info_of(val.id).variant.(^runtime.Type_Info_Bit_Set); is_bit_set {
		v = val
	} else {
		v = reflect.any_core(val)
	}
	ti := type_info_of(v.id)
	n := i128(i)

	swap: bool
	#partial switch t in ti.variant {
	case ^runtime.Type_Info_Integer:
		if fits_only && ti.size < 16 {
			bits := uint(ti.size * 8) - (1 if t.signed else 0)
			lo   := -(i128(1) << bits) if t.signed else 0
			if n < lo || n >= i128(1) << bits {
				return false
			}
		}
		swap = t.endianness != .Platform && (t.endianness == .Big) != (ODIN_ENDIAN == .Big)

	case ^runtime.Type_Info_Bit_Set:
		width := uint(t.upper - t.lower + 1)
		if width < 128 && u128(n) >> width != 0 {
			return false
		}
		swap = reflect.bit_set_is_big_endian(v) != (ODIN_ENDIAN == .Big)

	case:
		return false
	}

	x := u128(n)
	switch ti.size {
	case 0:
	case 1:  (^u8)(v.data)^   = u8(x)
	case 2:  (^u16)(v.data)^  = intrinsics.byte_swap(u16(x)) if swap else u16(x)
	case 4:  (^u32)(v.data)^  = intrinsics.byte_swap(u32(x)) if swap else u32(x)
	case 8:  (^u64)(v.data)^  = intrinsics.byte_swap(u64(x)) if swap else u64(x)
	case 16: (^u128)(v.data)^ = intrinsics.byte_swap(x)      if swap else x
	case:    return false
	}
	return true
}

_assign_float :: proc(val: any, f: $T) -> bool {
	v := reflect.any_core(val)

	// NOTE: should under/over flow be checked here? `encoding/json` doesn't, but maybe that is a
	// less strict encoding?.

	switch &dst in v {
	case f16:     dst = f16  (f)
	case f16le:   dst = f16le(f)
	case f16be:   dst = f16be(f)
	case f32:     dst = f32  (f)
	case f32le:   dst = f32le(f)
	case f32be:   dst = f32be(f)
	case f64:     dst = f64  (f)
	case f64le:   dst = f64le(f)
	case f64be:   dst = f64be(f)

	case complex32:  dst = complex(f16(f), 0)
	case complex64:  dst = complex(f32(f), 0)
	case complex128: dst = complex(f64(f), 0)

	case quaternion64:  dst = quaternion(w=f16(f), x=0, y=0, z=0)
	case quaternion128: dst = quaternion(w=f32(f), x=0, y=0, z=0)
	case quaternion256: dst = quaternion(w=f64(f), x=0, y=0, z=0)

	case: return false
	}
	return true
}

_assign_bool :: proc(val: any, b: bool) -> bool {
	v := reflect.any_core(val)
	switch &dst in v {
	case bool: dst = bool(b)
	case b8:   dst = b8  (b)
	case b16:  dst = b16 (b)
	case b32:  dst = b32 (b)
	case b64:  dst = b64 (b)
	case: return false
	}
	return true
}

// Sanity check that the decoder added a nil byte to the end.
@(private, disabled=ODIN_DISABLE_ASSERT)
assert_safe_for_cstring :: proc(s: string, loc := #caller_location) {
	assert(([^]byte)(raw_data(s))[len(s)] == 0, loc = loc)
}
