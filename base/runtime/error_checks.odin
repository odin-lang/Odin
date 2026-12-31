package runtime

@(no_instrumentation)
bounds_trap :: proc "contextless" () -> ! {
	when ODIN_OS == .Windows {
		windows_trap_array_bounds()
	} else when ODIN_OS == .Orca {
		abort_ext("", "", 0, "bounds trap")
	} else {
		trap()
	}
}

@(no_instrumentation)
type_assertion_trap_contextless :: proc "contextless" () -> ! {
	when ODIN_OS == .Windows {
		windows_trap_type_assertion()
	} else when ODIN_OS == .Orca {
		abort_ext("", "", 0, "type assertion trap")
	} else {
		trap()
	}
}


@(disabled=ODIN_NO_BOUNDS_CHECK)
bounds_check_error_contextless :: #force_inline proc "contextless" (file: string, line, column: i32, index, count: int) {
	if uint(index) < uint(count) {
		return
	}
	bounds_handle_error_contextless(file, line, column, index, count)
}

@(private="file", cold, no_instrumentation)
bounds_handle_error_contextless :: #force_no_inline proc "contextless" (file: string, line, column: i32, index, count: int) -> ! {
	print_caller_location(Source_Code_Location{file, line, column, ""})
	print_string(" Index ")
	print_i64(i64(index))
	print_string(" is out of range 0..<")
	print_i64(i64(count))
	print_byte('\n')
	bounds_trap()
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
bounds_check_error_with_context :: #force_inline proc (file: string, line, column: i32, index, count: int) {
	if uint(index) < uint(count) {
		return
	}
	bounds_handle_error_with_context(file, line, column, index, count)
}

@(private="file", cold, no_instrumentation)
bounds_handle_error_with_context :: #force_no_inline proc (file: string, line, column: i32, index, count: int) -> ! {
	buf: [128]byte = ---
	i := 0
	_ = write_i64(&i, buf[:], i64(index))
	_ = write_string(&i, buf[:], " is out of range 0..<")
	_ = write_i64(&i, buf[:], i64(count))

	p := context.assertion_failure_proc
	if p == nil {
		p = default_assertion_failure_proc
	}
	p("Bounds check failed", string(buf[:i]), Source_Code_Location{file, line, column, ""})
}

@(cold, no_instrumentation)
slice_handle_error_contextless :: #force_no_inline proc "contextless" (file: string, line, column: i32, lo, hi: int, len: int) -> ! {
	print_caller_location(Source_Code_Location{file, line, column, ""})
	print_string(" Invalid slice indices ")
	print_i64(i64(lo))
	print_string(":")
	print_i64(i64(hi))
	print_string(" is out of range 0..<")
	print_i64(i64(len))
	print_byte('\n')
	bounds_trap()
}

@(cold, disabled=ODIN_NO_BOUNDS_CHECK)
slice_handle_error_with_context :: #force_no_inline proc (file: string, line, column: i32, lo, hi: int, len: int) -> ! {
	buf: [128]byte = ---
	i := 0
	_ = write_i64(&i, buf[:], i64(lo))
	_ = write_string(&i, buf[:], ":")
	_ = write_i64(&i, buf[:], i64(hi))
	_ = write_string(&i, buf[:], " is out of range 0..<")
	_ = write_i64(&i, buf[:], i64(len))

	p := context.assertion_failure_proc
	if p == nil {
		p = default_assertion_failure_proc
	}
	p("Invalid slice indices", string(buf[:i]), Source_Code_Location{file, line, column, ""})
}

@(cold, no_instrumentation)
multi_pointer_slice_handle_error_contextless :: #force_no_inline proc "contextless" (file: string, line, column: i32, lo, hi: int) -> ! {
	print_caller_location(Source_Code_Location{file, line, column, ""})
	print_string(" Invalid slice indices ")
	print_i64(i64(lo))
	print_string(":")
	print_i64(i64(hi))
	print_byte('\n')
	bounds_trap()
}

@(cold, no_instrumentation)
multi_pointer_slice_handle_error_with_context :: #force_no_inline proc (file: string, line, column: i32, lo, hi: int) -> ! {
	buf: [64]byte = ---
	i := 0
	_ = write_i64(&i, buf[:], i64(lo))
	_ = write_string(&i, buf[:], ":")
	_ = write_i64(&i, buf[:], i64(hi))

	p := context.assertion_failure_proc
	if p == nil {
		p = default_assertion_failure_proc
	}
	p("Invalid slice indices", string(buf[:i]), Source_Code_Location{file, line, column, ""})
}


@(disabled=ODIN_NO_BOUNDS_CHECK)
multi_pointer_slice_expr_error_contextless :: #force_inline proc "contextless" (file: string, line, column: i32, lo, hi: int) {
	if lo <= hi {
		return
	}
	multi_pointer_slice_handle_error_contextless(file, line, column, lo, hi)
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
multi_pointer_slice_expr_error_with_context :: #force_inline proc (file: string, line, column: i32, lo, hi: int) {
	if lo <= hi {
		return
	}
	multi_pointer_slice_handle_error_with_context(file, line, column, lo, hi)
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
slice_expr_error_hi_contextless :: #force_inline proc "contextless" (file: string, line, column: i32, hi: int, len: int) {
	if 0 <= hi && hi <= len {
		return
	}
	slice_handle_error_contextless(file, line, column, 0, hi, len)
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
slice_expr_error_hi_with_context :: #force_inline proc (file: string, line, column: i32, hi: int, len: int) {
	if 0 <= hi && hi <= len {
		return
	}
	slice_handle_error_with_context(file, line, column, 0, hi, len)
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
slice_expr_error_lo_hi_contextless :: #force_inline proc "contextless" (file: string, line, column: i32, lo, hi: int, len: int) {
	if 0 <= lo && lo <= len && lo <= hi && hi <= len {
		return
	}
	slice_handle_error_contextless(file, line, column, lo, hi, len)
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
slice_expr_error_lo_hi_with_context :: #force_inline proc (file: string, line, column: i32, lo, hi: int, len: int) {
	if 0 <= lo && lo <= len && lo <= hi && hi <= len {
		return
	}
	slice_handle_error_with_context(file, line, column, lo, hi, len)
}


@(disabled=ODIN_NO_BOUNDS_CHECK)
matrix_bounds_check_error_contextless :: #force_inline proc "contextless" (file: string, line, column: i32, row_index, column_index, row_count, column_count: int) {
	if uint(row_index) < uint(row_count) &&
	   uint(column_index) < uint(column_count) {
		return
	}
	matrix_bounds_handle_error_contextless(file, line, column, row_index, column_index, row_count, column_count)
}

@(private="file", cold, no_instrumentation)
matrix_bounds_handle_error_contextless :: #force_no_inline proc "contextless" (file: string, line, column: i32, row_index, column_index, row_count, column_count: int) -> ! {
	print_caller_location(Source_Code_Location{file, line, column, ""})
	print_string(" Matrix indices [")
	print_i64(i64(row_index))
	print_string(", ")
	print_i64(i64(column_index))
	print_string("] is out of range [0..<")
	print_i64(i64(row_count))
	print_string(", 0..<")
	print_i64(i64(column_count))
	print_string("]")
	print_byte('\n')
	bounds_trap()
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
matrix_bounds_check_error_with_context :: #force_inline proc (file: string, line, column: i32, row_index, column_index, row_count, column_count: int) {
	if uint(row_index) < uint(row_count) &&
	   uint(column_index) < uint(column_count) {
		return
	}
	matrix_bounds_handle_error_with_context(file, line, column, row_index, column_index, row_count, column_count)
}

@(private="file", cold, no_instrumentation)
matrix_bounds_handle_error_with_context :: #force_no_inline proc (file: string, line, column: i32, row_index, column_index, row_count, column_count: int) -> ! {
	buf: [128]u8 = ---
	i := 0
	_ = write_string(&i, buf[:], "[")
	_ = write_i64(&i, buf[:], i64(row_index))
	_ = write_string(&i, buf[:], ", ")
	_ = write_i64(&i, buf[:], i64(column_index))
	_ = write_string(&i, buf[:], "] is out of range [0..<")
	_ = write_i64(&i, buf[:], i64(row_count))
	_ = write_string(&i, buf[:], ", 0..<")
	_ = write_i64(&i, buf[:], i64(column_count))
	_ = write_string(&i, buf[:], "]")

	p := context.assertion_failure_proc
	if p == nil {
		p = default_assertion_failure_proc
	}
	p("Invalid matrix indices", string(buf[:i]), Source_Code_Location{file, line, column, ""})
}


@(disabled=ODIN_NO_BOUNDS_CHECK)
unroll_tail_error_contextless :: #force_inline proc "contextless" (file: string, line, column: i32, left, n: int) {
	if left == 0 {
		return
	}
	unroll_tail_handle_error_contextless(file, line, column, left, n)
}

@(private="file", cold, no_instrumentation)
unroll_tail_handle_error_contextless :: #force_no_inline proc "contextless" (file: string, line, column: i32, left, n: int) -> ! {
	print_caller_location(Source_Code_Location{file, line, column, ""})
	print_string(" #unroll(")
	print_i64(i64(n))
	print_string(", tail=.None): ")
	print_i64(i64(left))
	print_string(" left over after the last group")
	print_byte('\n')
	bounds_trap()
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
unroll_tail_error_with_context :: #force_inline proc (file: string, line, column: i32, left, n: int) {
	if left == 0 {
		return
	}
	unroll_tail_handle_error_with_context(file, line, column, left, n)
}

@(private="file", cold, no_instrumentation)
unroll_tail_handle_error_with_context :: #force_no_inline proc (file: string, line, column: i32, left, n: int) -> ! {
	buf: [128]u8 = ---
	i := 0
	_ = write_string(&i, buf[:], "#unroll(")
	_ = write_i64(&i, buf[:], i64(n))
	_ = write_string(&i, buf[:], ", tail=.None): ")
	_ = write_i64(&i, buf[:], i64(left))
	_ = write_string(&i, buf[:], " left over after the last group")

	p := context.assertion_failure_proc
	if p == nil {
		p = default_assertion_failure_proc
	}
	p("Unroll tail check failed", string(buf[:i]), Source_Code_Location{file, line, column, ""})
}


when ODIN_NO_RTTI {
	type_assertion_check_with_context :: proc "odin" (ok: bool, file: string, line, column: i32) {
		if ok {
			return
		}
		@(cold, no_instrumentation)
		handle_error :: proc "odin" (file: string, line, column: i32) -> ! {
			p := context.assertion_failure_proc
			if p == nil {
				p = default_assertion_failure_proc
			}
			p("type assertion", "Invalid type assertion", Source_Code_Location{file, line, column, ""})
		}
		handle_error(file, line, column)
	}

	type_assertion_check_contextless :: proc "contextless" (ok: bool, file: string, line, column: i32) {
		if ok {
			return
		}
		@(cold, no_instrumentation)
		handle_error :: proc "contextless" (file: string, line, column: i32) -> ! {
			print_caller_location(Source_Code_Location{file, line, column, ""})
			print_string(" Invalid type assertion\n")
			type_assertion_trap_contextless()
		}
		handle_error(file, line, column)
	}

	type_assertion_check2_with_context :: proc "odin" (ok: bool, file: string, line, column: i32) {
		if ok {
			return
		}
		@(cold, no_instrumentation)
		handle_error :: proc "odin" (file: string, line, column: i32) -> ! {
			p := context.assertion_failure_proc
			if p == nil {
				p = default_assertion_failure_proc
			}
			p("type assertion", "Invalid type assertion", Source_Code_Location{file, line, column, ""})
		}

		handle_error(file, line, column)
	}

	type_assertion_check2_contextless :: proc "contextless" (ok: bool, file: string, line, column: i32) {
		if ok {
			return
		}
		@(cold, no_instrumentation)
		handle_error :: proc "contextless" (file: string, line, column: i32) -> ! {
			print_caller_location(Source_Code_Location{file, line, column, ""})
			print_string(" Invalid type assertion\n")
			type_assertion_trap_contextless()
		}
		handle_error(file, line, column)
	}
} else {
	@(private="file")
	TYPE_ASSERTION_BUFFER_SIZE :: 1024

	type_assertion_check_with_context :: proc "odin" (ok: bool, file: string, line, column: i32, from, to: typeid) {
		if ok {
			return
		}
		@(cold, no_instrumentation)
		handle_error :: proc "odin" (file: string, line, column: i32, from, to: typeid) -> ! {
			do_msg :: proc "contextless" (i: ^int, buf: []byte, file: string, line, column: i32, from, to: typeid) -> bool {
				write_string(i, buf, "Invalid type assertion from ") or_return
				write_typeid(i, buf, from)                           or_return
				write_string(i, buf, " to ")                         or_return
				write_typeid(i, buf, to)                             or_return
				return true
			}

			buf: [TYPE_ASSERTION_BUFFER_SIZE]byte
			i := 0
			_ = do_msg(&i, buf[:], file, line, column, from, to)

			p := context.assertion_failure_proc
			if p == nil {
				p = default_assertion_failure_proc
			}
			p("type assertion", string(buf[:i]), Source_Code_Location{file, line, column, ""})
		}
		handle_error(file, line, column, from, to)
	}

	type_assertion_check_contextless :: proc "contextless" (ok: bool, file: string, line, column: i32, from, to: typeid) {
		if ok {
			return
		}
		@(cold, no_instrumentation)
		handle_error :: proc "contextless" (file: string, line, column: i32, from, to: typeid) -> ! {
			print_caller_location(Source_Code_Location{file, line, column, ""})
			print_string(" Invalid type assertion from ")
			print_typeid(from)
			print_string(" to ")
			print_typeid(to)
			print_byte('\n')
			type_assertion_trap_contextless()
		}
		handle_error(file, line, column, from, to)
	}

	@(private="file")
	type_assertion_variant_type :: proc "contextless" (id: typeid, data: rawptr) -> typeid {
		if id == nil || data == nil {
			return id
		}
		ti := type_info_base(type_info_of(id))
		#partial switch v in ti.variant {
		case ^Type_Info_Any:
			return (^any)(data).id
		case ^Type_Info_Union:
			if v.tag_type == nil {
				if (^rawptr)(data)^ == nil {
					return nil
				}
				return v.variants[0].id

			}

			tag_ptr := uintptr(data) + v.tag_offset
			idx := 0
			switch v.tag_type.size {
			case 1:  idx = int(  (^u8)(tag_ptr)^); if !v.no_nil { idx -= 1 }
			case 2:  idx = int( (^u16)(tag_ptr)^); if !v.no_nil { idx -= 1 }
			case 4:  idx = int( (^u32)(tag_ptr)^); if !v.no_nil { idx -= 1 }
			case 8:  idx = int( (^u64)(tag_ptr)^); if !v.no_nil { idx -= 1 }
			case 16: idx = int((^u128)(tag_ptr)^); if !v.no_nil { idx -= 1 }
			}
			if idx < 0 {
				return nil
			} else if idx < len(v.variants) {
				return v.variants[idx].id
			}
		}
		return id
	}

	type_assertion_check2_with_context :: proc "odin" (ok: bool, file: string, line, column: i32, from, to: typeid, from_data: rawptr) {
		if ok {
			return
		}

		@(cold, no_instrumentation)
		handle_error :: proc "odin" (file: string, line, column: i32, from, to: typeid, from_data: rawptr) -> ! {
			do_msg :: proc "contextless" (i: ^int, buf: []byte, file: string, line, column: i32, from, to, actual: typeid) -> bool {
				write_string(i, buf, "Invalid type assertion from ") or_return
				write_typeid(i, buf, from)                           or_return
				write_string(i, buf, " to ")                         or_return
				write_typeid(i, buf, to)                             or_return
				if actual != from {
					write_string(i, buf, ", actual type: ") or_return
					write_typeid(i, buf, actual)            or_return
				}
				return true
			}

			actual := type_assertion_variant_type(from, from_data)

			buf: [TYPE_ASSERTION_BUFFER_SIZE]byte
			i := 0
			_ = do_msg(&i, buf[:], file, line, column, from, to, actual)

			p := context.assertion_failure_proc
			if p == nil {
				p = default_assertion_failure_proc
			}
			p("type assertion", string(buf[:i]), Source_Code_Location{file, line, column, ""})
		}
		handle_error(file, line, column, from, to, from_data)
	}

	type_assertion_check2_contextless :: proc "contextless" (ok: bool, file: string, line, column: i32, from, to: typeid, from_data: rawptr) {
		if ok {
			return
		}

		@(cold, no_instrumentation)
		handle_error :: proc "contextless" (file: string, line, column: i32, from, to: typeid, from_data: rawptr) -> ! {

			actual := type_assertion_variant_type(from, from_data)

			print_caller_location(Source_Code_Location{file, line, column, ""})
			print_string(" Invalid type assertion from ")
			print_typeid(from)
			print_string(" to ")
			print_typeid(to)
			if actual != from {
				print_string(", actual type: ")
				print_typeid(actual)
			}
			print_byte('\n')
			type_assertion_trap_contextless()
		}
		handle_error(file, line, column, from, to, from_data)
	}
}


@(disabled=ODIN_NO_BOUNDS_CHECK)
make_slice_error_loc :: #force_inline proc "contextless" (loc := #caller_location, len: int) {
	if 0 <= len {
		return
	}
	@(cold, no_instrumentation)
	handle_error :: proc "contextless" (loc: Source_Code_Location, len: int) -> ! {
		print_caller_location(loc)
		print_string(" Invalid slice length for make: ")
		print_i64(i64(len))
		print_byte('\n')
		bounds_trap()
	}
	handle_error(loc, len)
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
make_dynamic_array_error_loc :: #force_inline proc "contextless" (loc := #caller_location, len, cap: int) {
	if 0 <= len && len <= cap {
		return
	}
	@(cold, no_instrumentation)
	handle_error :: proc "contextless" (loc: Source_Code_Location, len, cap: int)  -> ! {
		print_caller_location(loc)
		print_string(" Invalid dynamic array parameters for make: ")
		print_i64(i64(len))
		print_byte(':')
		print_i64(i64(cap))
		print_byte('\n')
		bounds_trap()
	}
	handle_error(loc, len, cap)
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
make_map_expr_error_loc :: #force_inline proc "contextless" (loc := #caller_location, cap: int) {
	if 0 <= cap {
		return
	}
	@(cold, no_instrumentation)
	handle_error :: proc "contextless" (loc: Source_Code_Location, cap: int)  -> ! {
		print_caller_location(loc)
		print_string(" Invalid map capacity for make: ")
		print_i64(i64(cap))
		print_byte('\n')
		bounds_trap()
	}
	handle_error(loc, cap)
}




@(disabled=ODIN_NO_BOUNDS_CHECK)
bounds_check_error_loc :: #force_inline proc "contextless" (loc := #caller_location, index, count: int) {
	bounds_check_error_contextless(loc.file_path, loc.line, loc.column, index, count)
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
slice_expr_error_hi_loc :: #force_inline proc "contextless" (loc := #caller_location, hi: int, len: int) {
	slice_expr_error_hi_contextless(loc.file_path, loc.line, loc.column, hi, len)
}

@(disabled=ODIN_NO_BOUNDS_CHECK)
slice_expr_error_lo_hi_loc :: #force_inline proc "contextless" (loc := #caller_location, lo, hi: int, len: int) {
	slice_expr_error_lo_hi_contextless(loc.file_path, loc.line, loc.column, lo, hi, len)
}

