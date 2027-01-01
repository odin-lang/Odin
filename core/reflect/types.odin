package reflect

import "core:io"
import "core:strings"


// Returns true when the `^Type_Info`s are semantically equivalent types
// Note: The pointers being identical should be enough to check but this is done to make sure in certain cases where it is non-trivial
// and each value wants to be checked directly.
@(require_results)
are_types_identical :: proc(a, b: ^Type_Info) -> bool {
	if a == b {
		return true
	}

	if a == nil || b == nil {
		return false
	}

	switch {
	case a.size != b.size, a.align != b.align:
		return false
	}

	switch x in a.variant {
	case ^Type_Info_Named:
		y := b.variant.(^Type_Info_Named) or_return
		return x.base == y.base

	case ^Type_Info_Integer:
		y := b.variant.(^Type_Info_Integer) or_return
		return x.signed == y.signed && x.endianness == y.endianness

	case ^Type_Info_Rune:
		_ = b.variant.(^Type_Info_Rune) or_return
		return true

	case ^Type_Info_Float:
		y := b.variant.(^Type_Info_Float) or_return
		return x.endianness == y.endianness

	case ^Type_Info_Complex:
		_ = b.variant.(^Type_Info_Complex) or_return
		return true

	case ^Type_Info_Quaternion:
		_ = b.variant.(^Type_Info_Quaternion) or_return
		return true

	case ^Type_Info_Type_Id:
		_ = b.variant.(^Type_Info_Type_Id) or_return
		return true

	case ^Type_Info_String:
		y := b.variant.(^Type_Info_String) or_return
		return x.is_cstring == y.is_cstring && x.encoding == y.encoding

	case ^Type_Info_Boolean:
		_ = b.variant.(^Type_Info_Boolean) or_return
		return true

	case ^Type_Info_Any:
		_ = b.variant.(^Type_Info_Any) or_return
		return true

	case ^Type_Info_Pointer:
		y := b.variant.(^Type_Info_Pointer) or_return
		return are_types_identical(x.elem, y.elem)

	case ^Type_Info_Multi_Pointer:
		y := b.variant.(^Type_Info_Multi_Pointer) or_return
		return are_types_identical(x.elem, y.elem)

	case ^Type_Info_Soa_Pointer:
		y := b.variant.(^Type_Info_Soa_Pointer) or_return
		return are_types_identical(x.elem, y.elem)


	case ^Type_Info_Procedure:
		y := b.variant.(^Type_Info_Procedure) or_return
		(x.variadic   == y.variadic)         or_return
		(x.convention == y.convention)       or_return

		return are_types_identical(x.params, y.params) && are_types_identical(x.results, y.results)

	case ^Type_Info_Array:
		y := b.variant.(^Type_Info_Array) or_return
		(x.count == y.count)             or_return
		return are_types_identical(x.elem, y.elem)

	case ^Type_Info_Enumerated_Array:
		y := b.variant.(^Type_Info_Enumerated_Array) or_return
		(x.count == y.count)                        or_return
		return are_types_identical(x.index, y.index) &&
		       are_types_identical(x.elem, y.elem)

	case ^Type_Info_Dynamic_Array:
		y := b.variant.(^Type_Info_Dynamic_Array) or_return
		return are_types_identical(x.elem, y.elem)

	case ^Type_Info_Slice:
		y := b.variant.(^Type_Info_Slice) or_return
		return are_types_identical(x.elem, y.elem)

	case ^Type_Info_Fixed_Capacity_Dynamic_Array:
		y := b.variant.(^Type_Info_Fixed_Capacity_Dynamic_Array) or_return
		(x.capacity == y.capacity)                              or_return
		return are_types_identical(x.elem, y.elem)

	case ^Type_Info_Parameters:
		y := b.variant.(^Type_Info_Parameters) or_return
		(len(x.types) == len(y.types))        or_return
		for _, i in x.types {
			xt, yt := x.types[i], y.types[i]
			are_types_identical(xt, yt) or_return
		}
		return true

	case ^Type_Info_Struct:
		y := b.variant.(^Type_Info_Struct) or_return
		switch {
		case x.field_count   != y.field_count,
		     x.flags         != y.flags,
		     x.soa_kind      != y.soa_kind,
		     x.soa_base_type != y.soa_base_type,
		     x.soa_len       != y.soa_len:
			return false
		}
		for i in 0..<x.field_count {
			xn, yn := x.names[i], y.names[i]
			xt, yt := x.types[i], y.types[i]
			xl, yl := x.tags[i],  y.tags[i]

			(xn == yn)                  or_return
			are_types_identical(xt, yt) or_return
			(xl == yl)                  or_return
		}
		return true

	case ^Type_Info_Union:
		y := b.variant.(^Type_Info_Union)     or_return
		(len(x.variants) == len(y.variants)) or_return

		for _, i in x.variants {
			xv, yv := x.variants[i], y.variants[i]
			are_types_identical(xv, yv) or_return
		}
		return true

	case ^Type_Info_Enum:
		y := b.variant.(^Type_Info_Enum)     or_return
		are_types_identical(x.base, y.base) or_return
		(len(x.names) == len(y.names))      or_return

		for _, i in x.names {
			(x.names[i]  == y.names[i])  or_return
			(x.values[i] == y.values[i]) or_return
		}
		return true

	case ^Type_Info_Map:
		y := b.variant.(^Type_Info_Map) or_return
		return are_types_identical(x.key, y.key) && are_types_identical(x.value, y.value)

	case ^Type_Info_Bit_Set:
		y := b.variant.(^Type_Info_Bit_Set)              or_return
		are_types_identical(x.underlying, y.underlying) or_return
		are_types_identical(x.elem, y.elem)             or_return

		return x.lower == y.lower && x.upper == y.upper

	case ^Type_Info_Simd_Vector:
		y := b.variant.(^Type_Info_Simd_Vector) or_return
		return x.count == y.count && x.elem == y.elem

	case ^Type_Info_Matrix:
		y := b.variant.(^Type_Info_Matrix)  or_return
		(x.row_count    == y.row_count)    or_return
		(x.column_count == y.column_count) or_return
		(x.layout       == y.layout)       or_return
		return are_types_identical(x.elem, y.elem)

	case ^Type_Info_Bit_Field:
		y := b.variant.(^Type_Info_Bit_Field)                or_return
		are_types_identical(x.backing_type, y.backing_type) or_return
		(x.field_count == y.field_count)                    or_return

		for _, i in x.names[:x.field_count] {
			(x.names[i] == y.names[i])                  or_return
			are_types_identical(x.types[i], y.types[i]) or_return
			(x.bit_sizes[i] == y.bit_sizes[i])          or_return
		}
		return true
	}

	return false
}

// Returns true if the base-type is a signed integer or just a float, false otherwise.
@(require_results)
is_signed :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	#partial switch i in type_info_base(info).variant {
	case ^Type_Info_Integer: return i.signed
	case ^Type_Info_Float:   return true
	}
	return false
}
// Returns true if the base-type is an usigned integer, false otherwise.
@(require_results)
is_unsigned :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	#partial switch i in type_info_base(info).variant {
	case ^Type_Info_Integer: return !i.signed
	case ^Type_Info_Float:   return false
	}
	return false
}

// Returns true when it is a 1-byte wide integer type, false otherwise.
@(require_results)
is_byte :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	#partial switch i in type_info_base(info).variant {
	case ^Type_Info_Integer: return info.size == 1
	}
	return false
}


// Returns true the base-type is an integer of any kind, false otherwise.
@(require_results)
is_integer :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Integer)
	return ok
}
// Returns true the base-type is a rune, false otherwise.
@(require_results)
is_rune :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Rune)
	return ok
}
// Returns true the base-type is a float of any kind, false otherwise.
@(require_results)
is_float :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Float)
	return ok
}
// Returns true the base-type is a complex-type of any kind, false otherwise.
@(require_results)
is_complex :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Complex)
	return ok
}
// Returns true the base-type is a quaternions any kind, false otherwise.
@(require_results)
is_quaternion :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Quaternion)
	return ok
}
// Returns true the base-type is an `any`, false otherwise.
@(require_results)
is_any :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Any)
	return ok
}

// Returns true the base-type is a string of any kind (string, cstring, string16, cstring16), false otherwise.
@(require_results)
is_string :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_String)
	return ok
}
// Returns true the base-type is a cstring of any kind (cstring, cstring16), false otherwise.
@(require_results)
is_cstring :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	v, ok := type_info_base(info).variant.(^Type_Info_String)
	return ok && v.is_cstring
}

// Returns true the base-type is a string of any kind (string16, cstring16), false otherwise.
@(require_results)
is_string16 :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	v, ok := type_info_base(info).variant.(^Type_Info_String)
	return ok && v.encoding == .UTF_16
}
// Returns true the base-type is a cstring of any kind (cstring16), false otherwise.
@(require_results)
is_cstring16 :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	v, ok := type_info_base(info).variant.(^Type_Info_String)
	return ok && v.is_cstring && v.encoding == .UTF_16
}

// Returns true the base-type is a boolean of any kind, false otherwise.
@(require_results)
is_boolean :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Boolean)
	return ok
}
// Returns true the base-type is a pointer-type of any kind (^T or rawptr), false otherwise.
@(require_results)
is_pointer :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Pointer)
	return ok
}
// Returns true the base-type is a pointer-type of any kind ([^]T), false otherwise.
@(require_results)
is_multi_pointer :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Multi_Pointer)
	return ok
}
// Returns true the base-type is a pointer-type of any kind (#soa^T), false otherwise.
@(require_results)
is_soa_pointer :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Soa_Pointer)
	return ok
}
// Returns true when the type is a pointer-like type, false otherwise.
@(require_results)
is_pointer_internally :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	#partial switch v in type_info_base(info).variant {
	case ^Type_Info_Pointer,
	     ^Type_Info_Multi_Pointer,
	     ^Type_Info_Procedure:
		return true
	case ^Type_Info_String:
		return v.is_cstring
	}
	return false
}
// Returns true when the type is a procedure type, false otherwise.
@(require_results)
is_procedure :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Procedure)
	return ok
}
// Returns true when the type is a fixed-array type ([N]T), false otherwise.
@(require_results)
is_array :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Array)
	return ok
}
// Returns true when the type is an enumerated-array type ([Enum]T), false otherwise.
@(require_results)
is_enumerated_array :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Enumerated_Array)
	return ok
}
// Returns true when the type is a dynamic-array type ([dynamic]T), false otherwise.
@(require_results)
is_dynamic_array :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Dynamic_Array)
	return ok
}
// Returns true when the type is a map type (map[K]V), false otherwise.
@(require_results)
is_dynamic_map :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Map)
	return ok
}
// Returns true when the type is a bit_set type, false otherwise.
@(require_results)
is_bit_set :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Bit_Set)
	return ok
}
// Returns true when the type is a slice type ([]T), false otherwise.
@(require_results)
is_slice :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Slice)
	return ok
}
// Returns true when the type represents a set of parameters for a procedure (inputs or outputs), false otherwise.
@(require_results)
is_parameters :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Parameters)
	return ok
}
// Returns true when the type is a struct type, `#raw_union` will be false. All other types will be false otherwise.
@(require_results)
is_struct :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	s, ok := type_info_base(info).variant.(^Type_Info_Struct)
	return ok && .raw_union not_in s.flags
}
// Returns true when the type is a struct type with `#raw_union` applied, when `#raw_union` is not applied, the value will be false. All other types will be false otherwise.
@(require_results)
is_raw_union :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	s, ok := type_info_base(info).variant.(^Type_Info_Struct)
	return ok && .raw_union in s.flags
}
// Returns true when the type is a union type (not `#raw_union`), false otherwise.
@(require_results)
is_union :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Union)
	return ok
}
// Returns true when the type is an enum type, false otherwise.
@(require_results)
is_enum :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Enum)
	return ok
}
// Returns true when the type is a #simd-array type (#simd[N]T), false otherwise.
@(require_results)
is_simd_vector :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Simd_Vector)
	return ok
}
// Returns true when the type is a fixed-capacity dynamic-array type ([dynamic; N]T), false otherwise.
@(require_results)
is_fixed_capacity_dynamic_array :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false }
	_, ok := type_info_base(info).variant.(^Type_Info_Fixed_Capacity_Dynamic_Array)
	return ok
}


// Returns true when the core-type is represented with a platform-native endian type, and returns false otherwise.
// This will also return false when the type is not an integer, pointer, or bit_set.
// If the type is the same as the platform-native endian type (e.g. `u32le` on a little-endian system), this will return false.
@(require_results)
is_endian_platform :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false}
	info := info
	info = type_info_core(info)
	#partial switch v in info.variant {
	case ^Type_Info_Integer:
		return v.endianness == .Platform
	case ^Type_Info_Float:
		return v.endianness == .Platform
	case ^Type_Info_Bit_Set:
		return is_endian_platform(v.underlying)
	case ^Type_Info_Pointer:
		return true
	}
	return false
}

// Returns true when the core-type is represented with a platform-native endian type or the same endianness as the system.
// This will also return false when the type is not an integer, pointer, or bit_set.
// If the type is the same as the platform-native endian type (e.g. `u32le` on a little-endian system), this will return true.
@(require_results)
is_endian_little :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false}
	info := info
	info = type_info_core(info)
	#partial switch v in info.variant {
	case ^Type_Info_Integer:
		if v.endianness == .Platform {
			return ODIN_ENDIAN == .Little
		}
		return v.endianness == .Little
	case ^Type_Info_Float:
		if v.endianness == .Platform {
			return ODIN_ENDIAN == .Little
		}
		return v.endianness == .Little
	case ^Type_Info_Bit_Set:
		return is_endian_little(v.underlying)
	case ^Type_Info_Pointer:
		return ODIN_ENDIAN == .Little
	}
	return ODIN_ENDIAN == .Little
}

// Returns true when the core-type is represented with a platform-native endian type or the same endianness as the system.
// This will also return false when the type is not an integer, pointer, or bit_set.
// If the type is the same as the platform-native endian type (e.g. `u32be` on a big-endian system), this will return true.
@(require_results)
is_endian_big :: proc(info: ^Type_Info) -> bool {
	if info == nil { return false}
	info := info
	info = type_info_core(info)
	#partial switch v in info.variant {
	case ^Type_Info_Integer:
		if v.endianness == .Platform {
			return ODIN_ENDIAN == .Big
		}
		return v.endianness == .Big
	case ^Type_Info_Float:
		if v.endianness == .Platform {
			return ODIN_ENDIAN == .Big
		}
		return v.endianness == .Big
	case ^Type_Info_Bit_Set:
		return is_endian_big(v.underlying)
	case ^Type_Info_Pointer:
		return ODIN_ENDIAN == .Big
	}
	return ODIN_ENDIAN == .Big
}




// Writes a typeid in standard (non-canonical) form to a `strings.Builder`
write_typeid_builder :: proc(buf: ^strings.Builder, id: typeid, n_written: ^int = nil) -> (n: int, err: io.Error) {
	return write_type_writer(strings.to_writer(buf), type_info_of(id))
}
// Writes a typeid in standard (non-canonical) form to an `io.Writer`
write_typeid_writer :: proc(writer: io.Writer, id: typeid, n_written: ^int = nil) -> (n: int, err: io.Error) {
	return write_type_writer(writer, type_info_of(id), n_written)
}

// Writes a typeid in standard (non-canonical) form
write_typeid :: proc{
	write_typeid_builder,
	write_typeid_writer,
}

// Writes a `^Type_Info` in standard (non-canonical) form
write_type :: proc{
	write_type_builder,
	write_type_writer,
}

// Writes a `^Type_Info` in standard (non-canonical) form to a `strings.Builder`
write_type_builder :: proc(buf: ^strings.Builder, ti: ^Type_Info) -> int {
	n, _ := write_type_writer(strings.to_writer(buf), ti)
	return n
}
// Writes a `^Type_Info` in standard (non-canonical) form to an `io.Writer`
write_type_writer :: #force_no_inline proc(w: io.Writer, ti: ^Type_Info, n_written: ^int = nil) -> (n: int, err: io.Error) {
	defer if n_written != nil {
		n_written^ += n
	}
	if ti == nil {
		io.write_string(w, "nil", &n) or_return
		return
	}

	switch info in ti.variant {
	case ^Type_Info_Named:
		io.write_string(w, info.name, &n) or_return
	case ^Type_Info_Integer:
		switch ti.id {
		case int:     io.write_string(w, "int",     &n) or_return
		case uint:    io.write_string(w, "uint",    &n) or_return
		case uintptr: io.write_string(w, "uintptr", &n) or_return
		case:
			io.write_byte(w, 'i' if info.signed else 'u', &n) or_return
			io.write_i64(w, i64(8*ti.size), 10,           &n) or_return
			switch info.endianness {
			case .Platform: // Okay
			case .Little: io.write_string(w, "le", &n) or_return
			case .Big:    io.write_string(w, "be", &n) or_return
			}
		}
	case ^Type_Info_Rune:
		io.write_string(w, "rune", &n) or_return
	case ^Type_Info_Float:
		io.write_byte(w, 'f', &n)               or_return
		io.write_i64(w, i64(8*ti.size), 10, &n) or_return
		switch info.endianness {
		case .Platform: // Okay
		case .Little: io.write_string(w, "le", &n) or_return
		case .Big:    io.write_string(w, "be", &n) or_return
		}
	case ^Type_Info_Complex:
		io.write_string(w, "complex", &n)       or_return
		io.write_i64(w, i64(8*ti.size), 10, &n) or_return
	case ^Type_Info_Quaternion:
		io.write_string(w, "quaternion", &n)    or_return
		io.write_i64(w, i64(8*ti.size), 10, &n) or_return
	case ^Type_Info_String:
		if info.is_cstring {
			io.write_byte(w, 'c', &n) or_return
		}
		io.write_string(w, "string", &n)  or_return
		switch info.encoding {
		case .UTF_8:  /**/
		case .UTF_16: io.write_string(w, "16", &n) or_return
		}
	case ^Type_Info_Boolean:
		switch ti.id {
		case bool: io.write_string(w, "bool", &n) or_return
		case:
			io.write_byte(w, 'b', &n)               or_return
			io.write_i64(w, i64(8*ti.size), 10, &n) or_return
		}
	case ^Type_Info_Any:
		io.write_string(w, "any", &n) or_return

	case ^Type_Info_Type_Id:
		io.write_string(w, "typeid", &n) or_return

	case ^Type_Info_Pointer:
		if info.elem == nil {
			io.write_string(w, "rawptr", &n) or_return
		} else {
			io.write_string(w, "^", &n) or_return
			write_type(w, info.elem, &n) or_return
		}
	case ^Type_Info_Multi_Pointer:
		io.write_string(w, "[^]", &n) or_return
		write_type(w, info.elem, &n) or_return
	case ^Type_Info_Soa_Pointer:
		io.write_string(w, "#soa ^", &n) or_return
		write_type(w, info.elem, &n) or_return
	case ^Type_Info_Procedure:
		io.write_string(w, "proc", &n) or_return
		if info.params == nil {
			io.write_string(w, "()", &n) or_return
		} else {
			t := info.params.variant.(^Type_Info_Parameters)
			io.write_string(w, "(", &n) or_return
			for t, i in t.types {
				if i > 0 {
					io.write_string(w, ", ", &n) or_return
				}
				write_type(w, t, &n) or_return
			}
			io.write_string(w, ")", &n) or_return
		}
		if info.results != nil {
			io.write_string(w, " -> ", &n)  or_return
			write_type(w, info.results, &n) or_return
		}
	case ^Type_Info_Parameters:
		count := len(info.names)
		if count != 1 {
			io.write_string(w, "(", &n) or_return
		}
		for name, i in info.names {
			if i > 0 { io.write_string(w, ", ", &n) or_return }

			t := info.types[i]

			if len(name) > 0 {
				io.write_string(w, name, &n) or_return
				io.write_string(w, ": ", &n) or_return
			}
			write_type(w, t, &n) or_return
		}
		if count != 1 {
			io.write_string(w, ")", &n) or_return
		}

	case ^Type_Info_Array:
		io.write_string(w, "[",              &n) or_return
		io.write_i64(w, i64(info.count), 10, &n) or_return
		io.write_string(w, "]",              &n) or_return
		write_type(w, info.elem,             &n) or_return

	case ^Type_Info_Enumerated_Array:
		if info.is_sparse {
			io.write_string(w, "#sparse", &n) or_return
		}
		io.write_string(w, "[",   &n) or_return
		write_type(w, info.index, &n) or_return
		io.write_string(w, "]",   &n) or_return
		write_type(w, info.elem,  &n) or_return

	case ^Type_Info_Dynamic_Array:
		io.write_string(w, "[dynamic]", &n) or_return
		write_type(w, info.elem,        &n) or_return
	case ^Type_Info_Slice:
		io.write_string(w, "[]", &n) or_return
		write_type(w, info.elem, &n) or_return

	case ^Type_Info_Fixed_Capacity_Dynamic_Array:
		io.write_string(w, "[dynamic; ",        &n) or_return
		io.write_i64(w, i64(info.capacity), 10, &n) or_return
		io.write_string(w, "]",                 &n) or_return
		write_type(w, info.elem,                &n) or_return

	case ^Type_Info_Map:
		io.write_string(w, "map[", &n) or_return
		write_type(w, info.key,    &n) or_return
		io.write_byte(w, ']',      &n) or_return
		write_type(w, info.value,  &n) or_return

	case ^Type_Info_Struct:
		switch info.soa_kind {
		case .None: // Ignore
		case .Fixed:
			io.write_string(w, "#soa[",            &n) or_return
			io.write_i64(w, i64(info.soa_len), 10, &n) or_return
			io.write_byte(w, ']',                  &n) or_return
			write_type(w, info.soa_base_type,      &n) or_return
			return
		case .Slice:
			io.write_string(w, "#soa[]",      &n) or_return
			write_type(w, info.soa_base_type, &n) or_return
			return
		case .Dynamic:
			io.write_string(w, "#soa[dynamic]", &n) or_return
			write_type(w, info.soa_base_type,   &n) or_return
			return
		case .Fixed_Capacity_Dynamic:
			io.write_string(w, "#soa[dynamic; ",   &n) or_return
			io.write_i64(w, i64(info.soa_len), 10, &n) or_return
			io.write_byte(w, ']',                  &n) or_return
			write_type(w, info.soa_base_type,      &n) or_return
			return
		}

		io.write_string(w, "struct ", &n) or_return
		if .packed      in info.flags { io.write_string(w, "#packed ",      &n) or_return }
		if .raw_union   in info.flags { io.write_string(w, "#raw_union ",   &n) or_return }
		if .all_or_none in info.flags { io.write_string(w, "#all_or_none ", &n) or_return }
		if .simple      in info.flags { io.write_string(w, "#simple ",      &n) or_return }
		if .align in info.flags {
			io.write_string(w, "#align(",      &n) or_return
			io.write_i64(w, i64(ti.align), 10, &n) or_return
			io.write_string(w, ") ",           &n) or_return
		}
		io.write_byte(w, '{', &n) or_return
		for name, i in info.names[:info.field_count] {
			if i > 0 { io.write_string(w, ", ", &n) or_return }
			io.write_string(w, name,     &n) or_return
			io.write_string(w, ": ",     &n) or_return
			write_type(w, info.types[i], &n) or_return
		}
		io.write_byte(w, '}', &n) or_return

	case ^Type_Info_Union:
		io.write_string(w, "union ", &n) or_return
		if info.no_nil     { io.write_string(w, "#no_nil ", &n)     or_return }
		if info.shared_nil { io.write_string(w, "#shared_nil ", &n) or_return }
		if info.custom_align {
			io.write_string(w, "#align(",      &n) or_return
			io.write_i64(w, i64(ti.align), 10, &n) or_return
			io.write_string(w, ") ",           &n) or_return
		}
		io.write_byte(w, '{', &n) or_return
		for variant, i in info.variants {
			if i > 0 { io.write_string(w, ", ", &n) or_return }
			write_type(w, variant, &n) or_return
		}
		io.write_byte(w, '}', &n) or_return

	case ^Type_Info_Enum:
		io.write_string(w, "enum ", &n) or_return
		write_type(w, info.base, &n) or_return
		io.write_string(w, " {", &n) or_return
		for name, i in info.names {
			if i > 0 { io.write_string(w, ", ", &n) or_return }
			io.write_string(w, name, &n) or_return
		}
		io.write_byte(w, '}', &n) or_return

	case ^Type_Info_Bit_Set:
		io.write_string(w, "bit_set[", &n) or_return
		switch {
		case is_enum(info.elem):
			write_type(w, info.elem, &n) or_return
		case is_rune(info.elem):
			io.write_encoded_rune(w, rune(info.lower), true, &n) or_return
			io.write_string(w, "..=",                        &n) or_return
			io.write_encoded_rune(w, rune(info.upper), true, &n) or_return
		case:
			io.write_i64(w, info.lower, 10, &n) or_return
			io.write_string(w, "..=",       &n) or_return
			io.write_i64(w, info.upper, 10, &n) or_return
		}
		if info.explicit_underlying {
			io.write_string(w, "; ",       &n) or_return
			write_type(w, info.underlying, &n) or_return
		}
		io.write_byte(w, ']', &n) or_return

	case ^Type_Info_Bit_Field:
		io.write_string(w, "bit_field ", &n) or_return
		write_type(w, info.backing_type, &n) or_return
		io.write_string(w, " {",         &n) or_return
		for name, i in info.names[:info.field_count] {
			if i > 0 { io.write_string(w, ", ", &n) or_return }
			io.write_string(w, name,     &n) or_return
			io.write_string(w, ": ",     &n) or_return
			write_type(w, info.types[i], &n) or_return
			io.write_string(w, " | ",    &n) or_return
			io.write_u64(w, u64(info.bit_sizes[i]), 10, &n) or_return
		}
		io.write_string(w, "}", &n) or_return

	case ^Type_Info_Simd_Vector:
		io.write_string(w, "#simd[",         &n) or_return
		io.write_i64(w, i64(info.count), 10, &n) or_return
		io.write_byte(w, ']',                &n) or_return
		write_type(w, info.elem,             &n) or_return

	case ^Type_Info_Matrix:
		if info.layout == .Row_Major {
			io.write_string(w, "#row_major ",   &n) or_return
		}
		io.write_string(w, "matrix[",               &n) or_return
		io.write_i64(w, i64(info.row_count), 10,    &n) or_return
		io.write_string(w, ", ",                    &n) or_return
		io.write_i64(w, i64(info.column_count), 10, &n) or_return
		io.write_string(w, "]",                     &n) or_return
		write_type(w, info.elem,                    &n) or_return
	
	case nil:
		io.write_string(w, "nil", &n) or_return
	}

	return
}


// The `^Type_Info` type refers to absolutely no internal pointers, meaning it can be trivially copied
has_no_indirections :: proc(ti: ^Type_Info) -> bool {
	if ti == nil {
		return true
	}

	#partial switch info in ti.variant {
	case ^Type_Info_Named:
		return has_no_indirections(info.base)

	case ^Type_Info_Integer,
	     ^Type_Info_Rune,
	     ^Type_Info_Boolean,
	     ^Type_Info_Float,
	     ^Type_Info_Complex,
	     ^Type_Info_Quaternion,
	     ^Type_Info_Type_Id:
		return true
	case ^Type_Info_String,
	     ^Type_Info_Any:
		return false

	case ^Type_Info_Enum:
		return has_no_indirections(info.base)

	case ^Type_Info_Pointer,
	     ^Type_Info_Multi_Pointer,
	     ^Type_Info_Soa_Pointer,
	     ^Type_Info_Procedure,
	     ^Type_Info_Slice,
	     ^Type_Info_Dynamic_Array,
	     ^Type_Info_Map:
		return false

	case ^Type_Info_Parameters:
		// If you have gotten here, it's a procedure
		return false

	case ^Type_Info_Array:
		return has_no_indirections(info.elem)
	case ^Type_Info_Enumerated_Array:
		return has_no_indirections(info.elem)
	case ^Type_Info_Fixed_Capacity_Dynamic_Array:
		return has_no_indirections(info.elem)

	case ^Type_Info_Simd_Vector:
		return true
	case ^Type_Info_Matrix:
		return true
	case ^Type_Info_Bit_Set:
		return true
	case ^Type_Info_Bit_Field:
		return true

	case ^Type_Info_Struct:
		for i in 0..<info.field_count {
			has_no_indirections(info.types[i]) or_return
		}
		return true
	case ^Type_Info_Union:
		for v in info.variants {
			has_no_indirections(v) or_return
		}
		return true
	}

	return false
}
