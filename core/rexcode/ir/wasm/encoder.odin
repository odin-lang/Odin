// rexcode  ·  Brendan Punsky (dotbmp@github), original author
//             Ginger Bill (gingerBill@github)

package rexcode_wasm

// =============================================================================
// SECTION: Encoder  (Module -> WASM instruction byte stream)
// =============================================================================
//
// Variable-length, byte-oriented, LEB128-heavy. Encoding is a single forward
// pass: each operation writes its opcode (a byte, or a prefix byte plus an
// unsigned-LEB sub-opcode) followed by its immediates, advancing a byte cursor.
//
// WASM has no PC-relative branches (control flow uses structured label depths),
// so there is no second resolution pass -- which is exactly why the ir verbs
// (docs/ir_design.md §4) drop the ISA `label_defs`/`resolve`/`base_address`.
// Relocations *are* produced, for symbolic index references (see op_label), and
// returned for a linker to patch; symbolic indices are laid down as fixed-width
// 5-byte LEB placeholders so the patched value always fits.
//
// The reusable core is `encode_ops` (an operation stream = a WASM `expr`). The
// container `encode` verb (write.odin) wraps those bodies in the CODE-section
// framing and emits the surrounding sections, producing a whole `.wasm` file;
// this file owns only the instruction-stream level.

MAX_OPCODE_SIZE :: 3   // prefix byte + two-byte unsigned-LEB sub-opcode (SIMD reaches 0x113)

@(require_results)
encode_max_code_size :: #force_inline proc "contextless" (n: int) -> int {
	// Worst case per op without a br_table: a 3-byte opcode plus the largest
	// single immediate, v128.const's 16 raw bytes. br_table is unbounded in its
	// target count; callers encoding those should size from the target totals.
	return n * 24
}
@(require_results)
encode_max_relocation_count :: #force_inline proc "contextless" (n: int) -> int {
	return n
}

// encode_ops: the reusable instruction-stream encoder (a WASM `expr`).
encode_ops :: proc(ops: []Operation, code: []u8, relocs: ^[dynamic]Relocation, errors: ^[dynamic]Error) -> (byte_count: u32, ok: bool) {
	for &op, i in ops {
		n := encode_operation(&op, byte_count, u16(i), code, relocs, errors) or_return
		byte_count += n
	}
	ok = true
	return
}

encode_operation :: proc(
	op:       ^Operation,
	pc:       u32,
	op_index: u16,
	code:     []u8,
	relocs:   ^[dynamic]Relocation,
	errors:   ^[dynamic]Error,
) -> (size: u32, ok: bool) {
	opcode := Opcode(op.opcode)
	if opcode == .INVALID || op.opcode > u16(max(Opcode)) {
		append(errors, Error{location = u32(op_index), code = .INVALID_OPCODE})
		return
	}
	form := encoding_form(opcode)

	if code := check_operands(op, form); code != .NONE {
		append(errors, Error{location = u32(op_index), code = code})
		return
	}

	need := encoded_size(op, form)
	if pc + need > u32(len(code)) {
		append(errors, Error{location = u32(op_index), code = .BUFFER_OVERFLOW})
		return
	}

	off := pc

	// Opcode (and prefix sub-opcode).
	if form.prefix == PREFIX_NONE {
		code[off] = u8(form.opcode)
		off += 1
	} else {
		code[off] = form.prefix
		off += 1
		write_uleb(code, &off, u64(form.opcode))
	}

	// Immediates, walked in declaration order with an operand cursor.
	opi := 0
	for k in form.imm {
		switch k {
		case .NONE:
			// nothing

		case .BLOCKTYPE:
			switch bt in operand_block_type(op.operands[opi]) {
			case Value_Type: write_value_type(code, &off, bt)
			case u32:        write_sleb(code, &off, i64(bt))
			case:
				code[off] = 0x40
				off += 1
			}
			opi += 1

		case .I32, .I64:
			write_sleb(code, &off, op.operands[opi].imm)
			opi += 1

		case .U32:
			write_uleb(code, &off, u64(op.operands[opi].imm))
			opi += 1

		case .HEAPTYPE:
			write_heap_type(code, &off, operand_heap_type(op.operands[opi]))
			opi += 1

		case .CATCHES:
			clauses := op.operands[opi:]
			write_uleb(code, &off, u64(catch_count(clauses)))
			for i := 0; i < len(clauses); i += catch_clause_len(clauses[i]) {
				code[off] = u8(clauses[i].imm)
				off += 1
				for o in clauses[i + 1:][:catch_clause_len(clauses[i]) - 1] {
					write_uleb(code, &off, u64(operand_index(o)))
				}
			}
			opi = len(op.operands)

		case .BR_ON_CAST:
			from := operand_value_type(op.operands[opi + 1])
			to   := operand_value_type(op.operands[opi + 2])
			code[off] = u8(from.nullable) | u8(to.nullable) << 1
			off += 1
			write_uleb(code, &off, u64(operand_index(op.operands[opi])))
			write_heap_type(code, &off, from.heap)
			write_heap_type(code, &off, to.heap)
			opi += 3

		case .F32:
			write_u32_block(code, &off, u32(op.operands[opi].imm))
			opi += 1

		case .F64:
			write_u64_block(code, &off, u64(op.operands[opi].imm))
			opi += 1

		case .IDX:
			o := op.operands[opi]
			if operand_symbolic(o) {
				if _, err := append(relocs, Relocation{
					offset = off, label_id = operand_index(o), addend = 0,
					type = reloc_type_for(operand_index_kind(o)), size = 5, inst_idx = op_index,
				}); err != nil {
					append(errors, Error{location = u32(op_index), code = .OUT_OF_MEMORY})
					return
				}
				write_uleb_padded5(code, &off, u64(operand_index(o)))
			} else {
				write_uleb(code, &off, u64(operand_index(o)))
			}
			opi += 1

		case .MEMARG:
			ma := operand_memarg(op.operands[opi])
			// NOTE(bill): stored as log2 even though the spec text reads otherwise.
			if ma.memory != 0 {
				write_uleb(code, &off, u64(ma.align) | 64)
				write_uleb(code, &off, u64(ma.memory))
			} else {
				write_uleb(code, &off, u64(ma.align))
			}
			write_uleb(code, &off, ma.offset)
			opi += 1

		case .BR_TABLE:
			// operands = [default, case0, case1, ...] -- every entry a label depth.
			cases := op.operands[opi + 1:]
			write_uleb(code, &off, u64(len(cases)))
			for c in cases {
				write_uleb(code, &off, u64(operand_index(c)))
			}
			write_uleb(code, &off, u64(operand_index(op.operands[opi])))   // default
			opi = len(op.operands)

		case .ZERO_BYTE:
			code[off] = 0x00
			off += 1

		case .LANE:
			code[off] = u8(op.operands[opi].imm)
			off += 1
			opi += 1

		case .LANES16:
			bytes := operand_v128(op.operands[opi], op.operands[opi + 1])
			for bb in bytes {
				code[off] = bb
				off += 1
			}
			opi += 2

		case .VALTYPES:
			types := op.operands[opi:]
			write_uleb(code, &off, u64(len(types)))
			for t in types {
				write_value_type(code, &off, operand_value_type(t))
			}
			opi = len(op.operands)
		}
	}

	return off - pc, true
}

@(private="file", require_results)
catch_clause_len :: #force_inline proc "contextless" (o: Operand) -> int {
	kind := Catch_Kind(o.imm)
	return 3 if kind == .CATCH || kind == .CATCH_REF else 2
}

@(private="file", require_results)
catch_count :: proc "contextless" (clauses: []Operand) -> (n: int) {
	for i := 0; i < len(clauses); i += catch_clause_len(clauses[i]) {
		n += 1
	}
	return
}

@(private)
encode_ops_size :: proc(ops: []Operation) -> (size: u32) {
	for &op in ops {
		opcode := Opcode(op.opcode)
		if opcode == .INVALID || op.opcode > u16(max(Opcode)) {
			continue
		}
		form := encoding_form(opcode)
		if check_operands(&op, form) == .NONE {
			size += encoded_size(&op, form)
		}
	}
	return
}

@(private="file", require_results)
check_operands :: proc(op: ^Operation, form: ^Encoding) -> Error_Code {
	need := 0
	variadic := false
	for k in form.imm {
		switch k {
		case .NONE, .ZERO_BYTE:
		case .BLOCKTYPE, .I32, .I64, .F32, .F64, .IDX, .MEMARG, .HEAPTYPE, .LANE, .U32:
			need += 1
		case .LANES16:
			need += 2
		case .BR_ON_CAST:
			need += 3
		case .BR_TABLE:
			need += 1
			variadic = true
		case .VALTYPES, .CATCHES:
			variadic = true
		}
	}
	if len(op.operands) < need || (!variadic && len(op.operands) != need) {
		return .OPERAND_MISMATCH
	}

	opi := 0
	for k in form.imm {
		#partial switch k {
		case .F32, .F64:
			opi += 1
		case .BLOCKTYPE:
			o := op.operands[opi]
			if o.flags > BLOCK_TYPE_INDEX || o.imm < 0 || o.imm > i64(max(u32)) {
				return .IMMEDIATE_OUT_OF_RANGE
			}
			if t, is_value := operand_block_type(o).(Value_Type); is_value && !value_type_valid(t) {
				return .IMMEDIATE_OUT_OF_RANGE
			}
			opi += 1
		case .IDX, .U32:
			v := op.operands[opi].imm
			if v < 0 || v > i64(max(u32)) {
				return .IMMEDIATE_OUT_OF_RANGE
			}
			opi += 1
		case .HEAPTYPE:
			v := op.operands[opi].imm
			if v < i64(min(i32)) || v > i64(max(i32)) || !heap_type_valid(i32(v)) {
				return .IMMEDIATE_OUT_OF_RANGE
			}
			opi += 1
		case .BR_ON_CAST:
			for o in op.operands[opi + 1:][:2] {
				if t := operand_value_type(o); t.kind != .REF || !value_type_valid(t) {
					return .IMMEDIATE_OUT_OF_RANGE
				}
			}
			opi += 3
		case .CATCHES:
			clauses := op.operands[opi:]
			for i := 0; i < len(clauses); i += catch_clause_len(clauses[i]) {
				if clauses[i].imm < 0 || clauses[i].imm > i64(max(Catch_Kind)) || i + catch_clause_len(clauses[i]) > len(clauses) {
					return .OPERAND_MISMATCH
				}
			}
			opi = len(op.operands)
		case .LANE:
			v := op.operands[opi].imm
			if v < 0 || v > 0xFF {
				return .IMMEDIATE_OUT_OF_RANGE
			}
			opi += 1
		case .BR_TABLE:
			for t in op.operands[opi:] {
				if t.imm < 0 || t.imm > i64(max(u32)) {
					return .IMMEDIATE_OUT_OF_RANGE
				}
			}
			opi = len(op.operands)
		case .VALTYPES:
			for t in op.operands[opi:] {
				if t.imm < 0 || t.imm > i64(max(u32)) || !value_type_valid(operand_value_type(t)) {
					return .IMMEDIATE_OUT_OF_RANGE
				}
			}
			opi = len(op.operands)
		case .I32:
			v := op.operands[opi].imm
			if v < i64(min(i32)) || v > i64(max(i32)) {
				return .IMMEDIATE_OUT_OF_RANGE
			}
			opi += 1
		case .I64:
			opi += 1
		case .MEMARG:
			if operand_memarg(op.operands[opi]).align >= 64 {
				return .IMMEDIATE_OUT_OF_RANGE
			}
			opi += 1
		case .LANES16:
			opi += 2
		}
	}
	return .NONE
}

@(private="file")
encoded_size :: proc(op: ^Operation, form: ^Encoding) -> u32 {
	size: u32 = 1
	if form.prefix != PREFIX_NONE {
		size += uleb_size(u64(form.opcode))
	}
	opi := 0
	for k in form.imm {
		switch k {
		case .NONE:
		case .BLOCKTYPE:
			switch bt in operand_block_type(op.operands[opi]) {
			case Value_Type: size += value_type_size(bt)
			case u32:        size += sleb_size(i64(bt))
			case:            size += 1
			}
			opi += 1
		case .I32, .I64:
			size += sleb_size(op.operands[opi].imm)
			opi  += 1
		case .U32:
			size += uleb_size(u64(op.operands[opi].imm))
			opi  += 1
		case .HEAPTYPE:
			size += heap_type_size(operand_heap_type(op.operands[opi]))
			opi  += 1
		case .CATCHES:
			clauses := op.operands[opi:]
			size += uleb_size(u64(catch_count(clauses)))
			for o in clauses {
				size += 1 if operand_attr(o) == .CATCH else uleb_size(u64(operand_index(o)))
			}
			opi = len(op.operands)
		case .BR_ON_CAST:
			size += 1 + uleb_size(u64(operand_index(op.operands[opi])))
			size += heap_type_size(operand_value_type(op.operands[opi + 1]).heap)
			size += heap_type_size(operand_value_type(op.operands[opi + 2]).heap)
			opi  += 3
		case .F32:
			size += 4
			opi  += 1
		case .F64:
			size += 8
			opi  += 1
		case .IDX:
			o := op.operands[opi]
			size += operand_symbolic(o) ? 5 : uleb_size(u64(operand_index(o)))
			opi  += 1
		case .MEMARG:
			ma := operand_memarg(op.operands[opi])
			size += uleb_size(u64(ma.align)) + uleb_size(ma.offset)
			if ma.memory != 0 {
				size += uleb_size(u64(ma.memory))
			}
			opi  += 1
		case .BR_TABLE:
			cases := op.operands[opi + 1:]
			size += uleb_size(u64(len(cases)))
			for c in cases {
				size += uleb_size(u64(operand_index(c)))
			}
			size += uleb_size(u64(operand_index(op.operands[opi])))
			opi = len(op.operands)
		case .ZERO_BYTE:
			size += 1
		case .LANE:
			size += 1
			opi  += 1
		case .LANES16:
			size += 16
			opi  += 2
		case .VALTYPES:
			types := op.operands[opi:]
			size += uleb_size(u64(len(types)))
			for t in types {
				size += value_type_size(operand_value_type(t))
			}
			opi = len(op.operands)
		}
	}
	return size
}

@(private="file")
reloc_type_for :: #force_inline proc "contextless" (k: Index_Kind) -> Relocation_Type {
	#partial switch k {
	case .FUNC:   return .FUNCTION_INDEX_LEB
	case .TYPE:   return .TYPE_INDEX_LEB
	case .GLOBAL: return .GLOBAL_INDEX_LEB
	case .TABLE:  return .TABLE_NUMBER_LEB
	}
	return .FUNCTION_INDEX_LEB
}
