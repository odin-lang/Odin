// rexcode  ·  Brendan Punsky (dotbmp@github), original author
//             Ginger Bill (gingerBill@github)

package rexcode_wasm

import "base:runtime"

// =============================================================================
// SECTION: Decoder  (WASM instruction byte stream -> ir.Operations / Module)
// =============================================================================
//
// Single forward pass, mirroring the encoder. Each step reads an opcode (a
// leading 0xFC/0xFD/0xFE switches to a prefix group whose sub-opcode is an
// unsigned LEB128; otherwise the single byte is the opcode), looks its form up
// in ENCODING_TABLE, and reads the immediates in declaration order, building the
// operation's variable-arity `[]Operand` as it goes.
//
// WASM control flow is structured (branches carry relative label depths, not
// byte offsets), so there is no PC-relative label inference. Object-file index
// relocations *are* re-attached: when an input relocation lands on a decoded
// index field, that operand is marked symbolic and carries the label id.

// decode_expr: parse a bare WASM `expr` byte stream (one instruction stream,
// no container) into a single-function, single-block Module (dataflow = .STACK).
// The full-container module verb is `decode` (parse.odin); the reusable
// stream-level decoder both share is `decode_ops`.
decode_expr :: proc(
	data:      []u8,
	m:         ^Module,
	errors:    ^[dynamic]Error,
	allocator := context.allocator,
) -> (byte_count: u32, ok: bool) {
	blocks, berr := make([]Block, 1, allocator)
	funcs, ferr := make([]Function, 1, allocator)
	if berr != nil || ferr != nil {
		delete(blocks, allocator)
		delete(funcs, allocator)
		append(errors, Error{location = 0, code = .OUT_OF_MEMORY})
		return 0, false
	}
	ops: []Operation
	ops, byte_count, ok = decode_ops(data, nil, errors, allocator)

	blocks[0] = Block{id = ID_NONE, ops = ops}
	funcs[0] = Function{blocks = blocks, signature = TYPE_NONE}

	m.base.dataflow  = .STACK
	m.base.functions = funcs
	m.version        = WASM_VERSION
	m.start          = -1
	return
}

// decode_ops: the reusable instruction-stream decoder. `relocs` (may be nil) are
// the input relocations to re-attach to symbolic index fields.
decode_ops :: proc(
	data:      []u8,
	relocs:    []Relocation,
	errors:    ^[dynamic]Error,
	allocator := context.allocator,
) -> (ops: []Operation, byte_count: u32, ok: bool) {
	err: runtime.Allocator_Error
	ops, byte_count, ok, err = _decode_ops(data, relocs, errors, allocator)
	if err != nil {
		append(errors, Error{location = byte_count, code = .OUT_OF_MEMORY})
	}
	return
}

// decode_ops, returning an allocation failure instead of reporting it (the
// stream stops there), so the container decode can report it once and stop.
@(private)
_decode_ops :: proc(
	data:      []u8,
	relocs:    []Relocation,
	errors:    ^[dynamic]Error,
	allocator: runtime.Allocator,
) -> (ops: []Operation, byte_count: u32, ok: bool, err: runtime.Allocator_Error) {
	ok = true
	acc := make([dynamic]Operation, allocator)
	n := u32(len(data))

	for byte_count < n {
		op, next, oerr, dok := _decode_one(data, relocs, byte_count, allocator)
		if oerr != nil {
			err = oerr
			break
		}
		if !dok {
			ok = false
			append(errors, Error{location = byte_count, code = .INVALID_OPCODE})
			if _, err = append(&acc, operation(.INVALID)); err != nil {
				break
			}
			byte_count += 1
			continue
		}
		if _, err = append(&acc, op); err != nil {
			delete(op.operands, allocator)
			break
		}
		byte_count = next
	}

	ops = acc[:]
	ok = ok && err == nil
	return
}

@(require_results)
decode_one :: proc(
	data:      []u8,
	relocs:    []Relocation,
	pc:        u32,
	allocator: runtime.Allocator,
) -> (op: Operation, next: u32, ok: bool) {
	op, next, _, ok = _decode_one(data, relocs, pc, allocator)
	return
}

// decode_one, also telling a failed allocation apart from invalid input.
@(private, require_results)
_decode_one :: proc(
	data:      []u8,
	relocs:    []Relocation,
	pc:        u32,
	allocator: runtime.Allocator,
) -> (op: Operation, next: u32, err: runtime.Allocator_Error, ok: bool) {
	off := pc
	if off >= u32(len(data)) {
		next = pc
		return
	}

	b0 := data[off]
	off += 1

	m: Opcode = .INVALID
	switch b0 {
	case PREFIX_MISC:
		sub := read_uleb(data, &off, 32) or_return
		if sub < u64(DECODE_MISC_COUNT)   { m = DECODE_MISC[sub] }
	case PREFIX_SIMD:
		sub := read_uleb(data, &off, 32) or_return
		if sub < u64(DECODE_SIMD_COUNT)   { m = DECODE_SIMD[sub] }
	case PREFIX_ATOM:
		sub := read_uleb(data, &off, 32) or_return
		if sub < u64(DECODE_ATOMIC_COUNT) { m = DECODE_ATOMIC[sub] }
	case PREFIX_GC:
		sub := read_uleb(data, &off, 32) or_return
		if sub < u64(DECODE_GC_COUNT)     { m = DECODE_GC[sub] }
	case:
		m = DECODE_MAIN[b0]
	}
	if m == .INVALID {
		next = pc
		return
	}

	form := encoding_form(m)
	operands := make([dynamic]Operand, allocator)
	defer if !ok {
		delete(operands)
	}
	if err = reserve(&operands, imm_operand_count(form)); err != nil {
		next = pc
		return
	}

	for k, ki in form.imm {
		switch k {
		case .NONE:
			// nothing

		case .BLOCKTYPE:
			bt := read_block_type(data, &off) or_return
			append(&operands, op_blocktype(bt))

		case .I32:
			v := read_sleb(data, &off, 32) or_return
			append(&operands, op_int(v))

		case .I64:
			v := read_sleb(data, &off, 64) or_return
			append(&operands, op_int(v))

		case .F32:
			b := read_u32_block(data, &off) or_return
			append(&operands, op_float(u64(b), 32))

		case .F64:
			b := read_u64_block(data, &off) or_return
			append(&operands, op_float(b, 64))

		case .IDX:
			field := off
			raw := read_uleb(data, &off, 32) or_return
			kind := idx_kind_for(m, ki)
			o := op_wasm_index(kind, u32(raw))
			// An index is symbolic only when an input relocation actually lands
			// on this field; otherwise it is a concrete, self-contained index
			// (so a relocation-free stream round-trips byte-for-byte).
			if lid, found := reloc_label_at(relocs, field); found {
				o = op_wasm_index(kind, lid, symbolic = true)
			}
			append(&operands, o)

		case .MEMARG:
			flags := read_uleb(data, &off, 32) or_return
			if flags >= 128 {
				next = pc
				return
			}
			memory: u64
			if flags >= 64 {
				memory = read_uleb(data, &off, 32) or_return
				flags -= 64
			}
			offset := read_uleb(data, &off, 64) or_return
			append(&operands, op_memarg(Memarg{align = u8(flags), offset = offset, memory = u32(memory)}))

		case .HEAPTYPE:
			heap := read_heap_type(data, &off) or_return
			append(&operands, op_heaptype(heap))

		case .U32:
			v := read_uleb(data, &off, 32) or_return
			append(&operands, op_int(i64(v)))

		case .CATCHES:
			count := read_uleb(data, &off, 32) or_return
			if count > u64(u32(len(data)) - off) {
				next = pc
				return
			}
			// imm_operand_count does not count the clauses: up to 3 operands each
			if err = reserve(&operands, len(operands) + 3 * int(count)); err != nil {
				next = pc
				return
			}
			for _ in 0..<count {
				if off >= u32(len(data)) || data[off] > u8(max(Catch_Kind)) {
					next = pc
					return
				}
				kind := Catch_Kind(data[off])
				off += 1
				append(&operands, op_catch(kind))
				if kind == .CATCH || kind == .CATCH_REF {
					tag := read_uleb(data, &off, 32) or_return
					append(&operands, op_tag(u32(tag)))
				}
				label := read_uleb(data, &off, 32) or_return
				append(&operands, op_labelidx(u32(label)))
			}

		case .BR_ON_CAST:
			if off >= u32(len(data)) || data[off] > 3 {
				next = pc
				return
			}
			flags := data[off]
			off += 1
			label := read_uleb(data, &off, 32) or_return
			from  := read_heap_type(data, &off) or_return
			to    := read_heap_type(data, &off) or_return
			append(&operands, op_labelidx(u32(label)))
			append(&operands, op_reftype(ref_type(from, flags & 1 != 0)))
			append(&operands, op_reftype(ref_type(to,   flags & 2 != 0)))

		case .BR_TABLE:
			count := read_uleb(data, &off, 32) or_return
			if count >= u64(u32(len(data)) - off) {
				next = pc
				return
			}
			default_index := len(operands)
			if err = reserve(&operands, len(operands) + int(count) + 1); err != nil {
				next = pc
				return
			}
			append(&operands, Operand{}) // dummy for default
			for _ in 0..<count {
				t := read_uleb(data, &off, 32) or_return
				append(&operands, op_labelidx(u32(t)))
			}
			def := read_uleb(data, &off, 32) or_return
			operands[default_index] = op_labelidx(u32(def)) // default first

		case .ZERO_BYTE:
			if off >= u32(len(data)) || data[off] != 0 {
				next = pc
				return
			}
			off += 1 // reserved 0x00, consumes no operand

		case .LANE:
			if off >= u32(len(data)) {
				next = pc
				return
			}
			l := data[off]
			off += 1
			append(&operands, Operand{kind = .ATTRIBUTE, imm = i64(l), aux = u16(Attr.LANE)})

		case .LANES16:
			if off + 16 > u32(len(data)) {
				next = pc
				return
			}
			bytes: [16]u8
			copy(bytes[:], data[off:][:16])
			off += 16
			lo, hi := op_v128(bytes)
			append(&operands, lo)
			append(&operands, hi)

		case .VALTYPES:
			count := read_uleb(data, &off, 32) or_return
			if count > u64(u32(len(data)) - off) {
				next = pc
				return
			}
			if err = reserve(&operands, len(operands) + int(count)); err != nil {
				next = pc
				return
			}
			for _ in 0..<count {
				t := read_value_type(data, &off) or_return
				append(&operands, op_valtype(t))
			}
		}
	}

	op = operation(m, operands[:])
	next = off
	ok = true
	return
}

@(private="file", require_results)
read_block_type :: proc "contextless" (data: []u8, offset: ^u32) -> (bt: Block_Type, ok: bool) {
	if offset^ >= u32(len(data)) {
		return
	}
	switch b := data[offset^]; b {
	case 0x40:
		offset^ += 1
		return nil, true
	case 0x63, 0x64, 0x69..=0x74, 0x7B..=0x7F:
		t := read_value_type(data, offset) or_return
		return t, true
	}
	v := read_sleb(data, offset, 33) or_return
	if v < 0 {
		return
	}
	return u32(v), true
}

// Which index space the IDX immediate in operand slot `which` addresses, by
// opcode. Mirrors how the builders tag each operand.
@(private="file", require_results)
idx_kind_for :: #force_inline proc "contextless" (m: Opcode, which: int) -> Index_Kind {
	#partial switch m {
	case .BR, .BR_IF, .BR_ON_NULL, .BR_ON_NON_NULL:          return .LABEL
	case .CALL, .RETURN_CALL, .REF_FUNC:                     return .FUNC
	case .THROW:                                             return .TAG
	case .CALL_REF, .RETURN_CALL_REF, .ARRAY_COPY,
	     .ARRAY_NEW, .ARRAY_NEW_DEFAULT, .ARRAY_NEW_FIXED, .ARRAY_GET, .ARRAY_GET_S,
	     .ARRAY_GET_U, .ARRAY_SET, .ARRAY_FILL, .STRUCT_NEW, .STRUCT_NEW_DEFAULT: return .TYPE
	case .STRUCT_GET, .STRUCT_GET_S, .STRUCT_GET_U, .STRUCT_SET: return .TYPE if which == 0 else .FIELD
	case .ARRAY_NEW_DATA, .ARRAY_INIT_DATA:                  return .TYPE if which == 0 else .DATA
	case .ARRAY_NEW_ELEM, .ARRAY_INIT_ELEM:                  return .TYPE if which == 0 else .ELEM
	case .CALL_INDIRECT, .RETURN_CALL_INDIRECT:              return .TYPE if which == 0 else .TABLE
	case .LOCAL_GET, .LOCAL_SET, .LOCAL_TEE:                 return .LOCAL
	case .GLOBAL_GET, .GLOBAL_SET:                           return .GLOBAL
	case .TABLE_GET, .TABLE_SET:                             return .TABLE
	case .MEMORY_INIT:                                       return .DATA if which == 0 else .MEMORY
	case .DATA_DROP:                                         return .DATA
	case .MEMORY_SIZE, .MEMORY_GROW, .MEMORY_COPY, .MEMORY_FILL: return .MEMORY
	case .TABLE_INIT:                                        return .ELEM if which == 0 else .TABLE
	case .ELEM_DROP:                                         return .ELEM
	case .TABLE_COPY:                                        return .TABLE
	case .TABLE_GROW, .TABLE_SIZE, .TABLE_FILL:              return .TABLE
	}
	return .NONE
}

@(private="file", require_results)
imm_operand_count :: proc "contextless" (form: ^Encoding) -> int {
	n := 0
	for k in form.imm {
		#partial switch k {
		case .BLOCKTYPE, .I32, .I64, .F32, .F64, .IDX, .MEMARG, .HEAPTYPE, .LANE, .U32:
			n += 1
		case .LANES16:
			n += 2
		case .BR_ON_CAST:
			n += 3
		}
	}
	return n
}

@(private="file", require_results)
reloc_label_at :: #force_inline proc "contextless" (relocs: []Relocation, offset: u32) -> (label_id: u32, found: bool) {
	for r in relocs {
		if r.offset == offset {
			return r.label_id, true
		}
	}
	return
}
