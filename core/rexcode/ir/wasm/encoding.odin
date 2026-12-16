// rexcode  ·  Brendan Punsky (dotbmp@github), original author
//             Ginger Bill (gingerBill@github)

package rexcode_wasm

import "base:runtime"

// =============================================================================
// SECTION: Encoding fundamentals  (the table-driven codec vocabulary)
// =============================================================================
//
// An instruction is:  [prefix?] opcode  immediate*
//
//   * `prefix` is 0 for the single-byte core opcodes, or one of 0xFC (misc),
//     0xFD (SIMD), 0xFE (threads). When present, the *sub*-opcode that follows
//     is an unsigned LEB128 (so SIMD's 0..0x113 fit).
//   * Integer immediates use LEB128 (unsigned for indices/alignment, signed for
//     i32.const/i64.const and the s33 blocktype).
//   * Float constants are raw little-endian IEEE-754 (4 or 8 bytes).
//
// There is at most one encoding form per opcode, so dispatch is a direct
// `ENCODING_TABLE[opcode]` lookup (O(1)) -- the docs/ir_design.md §5 "table-
// driven" strategy, literally the ISA `ENCODING_TABLE` shape. The immediate
// layout is described declaratively by `imm: [2]Imm_Kind`, walked in order by
// the encoder and decoder, each kind consuming zero or more `ir.Operand`s (see
// operands.odin for how a WASM immediate maps onto an `ir.Operand`).

Encoding_Flags :: bit_field u8 {
	control: bool | 1,   // structured control flow (block/loop/if/else/end/br*)
	memory:  bool | 1,   // touches linear memory
	_:       u8   | 6,
}

// How one immediate field is laid down after the opcode.
Imm_Kind :: enum u8 {
	NONE,
	BLOCKTYPE,    // 0x40, a value type, or a signed LEB128 s33 type index
	I32,          // signed LEB128 (i32.const)
	I64,          // signed LEB128 (i64.const)
	F32,          // 4 little-endian bytes
	F64,          // 8 little-endian bytes
	IDX,          // unsigned LEB128 index (space comes from the operand)
	MEMARG,       // unsigned LEB128 align exponent (bit 6: a memory index follows),
	              // the memory index if so, then unsigned LEB128 u64 offset
	HEAPTYPE,
	BR_TABLE,     // unsigned LEB128 count, that many label depths, default depth
	ZERO_BYTE,    // a single reserved 0x00 byte (atomic.fence)
	LANE,         // single byte lane index (SIMD extract/replace/load/store lane)
	LANES16,      // sixteen raw bytes (v128.const value / i8x16.shuffle mask)
	VALTYPES,
	U32,
	CATCHES,
	BR_ON_CAST,
}

Encoding :: struct #packed {
	mnemonic: Opcode,         // 2 -- redundant w/ table index, kept for parity
	prefix:   u8,             // 1 -- PREFIX_NONE / PREFIX_MISC / PREFIX_SIMD / PREFIX_ATOM
	opcode:   u16,            // 2 -- primary opcode, or sub-opcode within a prefix group
	imm:      [2]Imm_Kind,    // 2 -- immediate layout, walked in order
	flags:    Encoding_Flags, // 1
	inputs:   i8,             // 1 -- stack operands consumed;  -1 when it varies
	outputs:  i8,             // 1 -- stack results produced;   -1 when it varies
}
#assert(size_of(Encoding) == 10)

// `inputs`/`outputs` give an instruction's fixed stack arity: how many values
// it pops and pushes. They are -1 when the count is not a constant of the opcode
// -- i.e. it depends on a type/blocktype immediate or the surrounding control
// frame (call/call_indirect, block/loop/if/else/end, br*/return, unreachable).

// =============================================================================
// SECTION: Value types  (number, vector, packed and reference types). A
// reference type is a heap type -- abstract (negative, its s33 code) or a type
// index -- plus nullability. Shorthands such as `funcref` decode to the same
// value as their long form; the encoder writes the shorthand when one exists.
// =============================================================================

Value_Kind :: enum u8 {
	I32, I64, F32, F64, V128, I8, I16, REF,
}

Heap_Type :: enum i32 {
	NOEXN    = -12,
	NOFUNC   = -13,
	NOEXTERN = -14,
	NONE     = -15,
	FUNC     = -16,
	EXTERN   = -17,
	ANY      = -18,
	EQ       = -19,
	I31      = -20,
	STRUCT   = -21,
	ARRAY    = -22,
	EXN      = -23,
}

Value_Type :: bit_field u32 {
	kind:     Value_Kind | 4,
	nullable: bool       | 1,
	heap:     i32        | 27,
}
#assert(size_of(Value_Type) == 4)

MAX_HEAP_TYPE_INDEX :: 1 << 26 - 1

I32           :: Value_Type{kind = .I32}
I64           :: Value_Type{kind = .I64}
F32           :: Value_Type{kind = .F32}
F64           :: Value_Type{kind = .F64}
V128          :: Value_Type{kind = .V128}
I8            :: Value_Type{kind = .I8}
I16           :: Value_Type{kind = .I16}
FUNCREF       :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.FUNC)}
EXTERNREF     :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.EXTERN)}
ANYREF        :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.ANY)}
EQREF         :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.EQ)}
I31REF        :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.I31)}
STRUCTREF     :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.STRUCT)}
ARRAYREF      :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.ARRAY)}
EXNREF        :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.EXN)}
NULLREF       :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.NONE)}
NULLFUNCREF   :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.NOFUNC)}
NULLEXTERNREF :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.NOEXTERN)}
NULLEXNREF    :: Value_Type{kind = .REF, nullable = true, heap = i32(Heap_Type.NOEXN)}

@(require_results)
ref_type :: #force_inline proc "contextless" (heap: i32, nullable: bool) -> Value_Type {
	return Value_Type{kind = .REF, nullable = nullable, heap = heap}
}

@(require_results)
value_type_is_num :: #force_inline proc "contextless" (t: Value_Type) -> bool {
	#partial switch t.kind {
	case .I32, .I64, .F32, .F64: return true
	}
	return false
}

@(require_results)
value_type_is_ref :: #force_inline proc "contextless" (t: Value_Type) -> bool {
	return t.kind == .REF
}

@(require_results)
value_type_is_packed :: #force_inline proc "contextless" (t: Value_Type) -> bool {
	return t.kind == .I8 || t.kind == .I16
}

@(require_results)
heap_type_valid :: #force_inline proc "contextless" (heap: i32) -> bool {
	return heap >= i32(Heap_Type.EXN) && (heap >= 0 || heap <= i32(Heap_Type.NOEXN))
}

@(require_results)
value_type_valid :: #force_inline proc "contextless" (t: Value_Type, packed := false) -> bool {
	switch t.kind {
	case .I32, .I64, .F32, .F64, .V128: return !t.nullable && t.heap == 0
	case .I8, .I16:                     return packed && !t.nullable && t.heap == 0
	case .REF:                          return heap_type_valid(t.heap)
	}
	return false
}

@(require_results)
abstract_heap_type :: #force_inline proc "contextless" (b: u8) -> (heap: i32, ok: bool) {
	if b < 0x69 || b > 0x74 {
		return
	}
	return i32(b) - 0x80, true
}

@(require_results)
read_heap_type :: proc "contextless" (data: []u8, offset: ^u32) -> (heap: i32, ok: bool) {
	if offset^ >= u32(len(data)) {
		return
	}
	if h, abstract := abstract_heap_type(data[offset^]); abstract {
		offset^ += 1
		return h, true
	}
	v := read_sleb(data, offset, 33) or_return
	if v < 0 || v > MAX_HEAP_TYPE_INDEX {
		return
	}
	return i32(v), true
}

@(require_results)
read_value_type :: proc "contextless" (data: []u8, offset: ^u32, packed := false) -> (t: Value_Type, ok: bool) {
	if offset^ >= u32(len(data)) {
		return
	}
	b := data[offset^]
	offset^ += 1
	switch b {
	case 0x7F: return I32, true
	case 0x7E: return I64, true
	case 0x7D: return F32, true
	case 0x7C: return F64, true
	case 0x7B: return V128, true
	case 0x78: return I8, packed
	case 0x77: return I16, packed
	case 0x63, 0x64:
		heap := read_heap_type(data, offset) or_return
		return ref_type(heap, b == 0x63), true
	}
	heap := abstract_heap_type(b) or_return
	return ref_type(heap, true), true
}

@(require_results)
value_type_bytes :: proc "contextless" (t: Value_Type) -> (bytes: [6]u8, n: u32) {
	@(rodata, static)
	KIND_BYTE := [Value_Kind]u8{.I32 = 0x7F, .I64 = 0x7E, .F32 = 0x7D, .F64 = 0x7C, .V128 = 0x7B, .I8 = 0x78, .I16 = 0x77, .REF = 0x64}
	if t.kind != .REF {
		bytes[0], n = KIND_BYTE[t.kind], 1
		return
	}
	if t.nullable && t.heap < 0 {
		bytes[0], n = u8(t.heap + 0x80), 1
		return
	}
	bytes[0], n = 0x63 if t.nullable else 0x64, 1
	write_heap_type(bytes[:], &n, t.heap)
	return
}

write_heap_type :: #force_inline proc "contextless" (code: []u8, offset: ^u32, heap: i32) {
	if heap < 0 {
		code[offset^] = u8(heap + 0x80)
		offset^ += 1
	} else {
		write_sleb(code, offset, i64(heap))
	}
}

@(require_results)
heap_type_size :: #force_inline proc "contextless" (heap: i32) -> u32 {
	return 1 if heap < 0 else sleb_size(i64(heap))
}

write_value_type :: proc "contextless" (code: []u8, offset: ^u32, t: Value_Type) {
	bytes, n := value_type_bytes(t)
	copy(code[offset^:], bytes[:n])
	offset^ += n
}

append_value_type :: proc(b: ^[dynamic]u8, t: Value_Type) -> (err: runtime.Allocator_Error) {
	bytes, n := value_type_bytes(t)
	_, err = append(b, ..bytes[:n])
	return
}

@(require_results)
value_type_size :: proc "contextless" (t: Value_Type) -> u32 {
	_, n := value_type_bytes(t)
	return n
}
