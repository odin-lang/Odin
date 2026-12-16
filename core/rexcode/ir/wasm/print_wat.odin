package rexcode_wasm

import "base:runtime"
import "core:fmt"
import "core:io"
import "core:os"
import "core:rexcode/ir"
import "core:strings"

// =============================================================================
// WebAssembly TEXT (WAT) PRINTER
// =============================================================================
//
// `print.odin` emits a compact, custom *disassembly* of a parsed `Module`.
// This file emits the standard WebAssembly text format (`.wat`): the nested
// s-expression module that `wat2wasm` consumes and that `wasm2wat` produces.
//
//   (module
//     (type (;0;) (func (param i32 i32) (result i32)))
//     (func $add (type 0) (param i32 i32) (result i32)
//       (i32.add
//         (local.get 0)
//         (local.get 1)))
//     (export "add" (func 0)))
//
// Folding
// -------
// A WASM code section is a *linear* stack-machine stream; WAT bodies are
// *folded* operator trees. Reconstructing the trees needs each instruction's
// stack arity (operands consumed / results produced), which the linear stream
// does not carry, so it is recovered here:
//   * fixed for the numeric / memory / variable / parametric / reference /
//     bulk-memory operators (`instruction_arity`),
//   * computed from the module's own type table for `call` (callee signature),
//     `call_indirect` (the referenced type), and `block`/`loop`/`if` results.
//
// The folder is the algorithm `wat2wasm`/`wasm2wat` use: keep a stack of
// partially built operand trees; an operator with N operands claims the top N
// trees as children; an operator that yields no value (a "statement", e.g. a
// store / drop / void call) flushes the stack so nothing is reordered. Where
// folding would be unsound (not enough operands contiguously on top, e.g.
// across a side-effecting statement) it degrades to flat folded exprs such as
// `(i32.add)` whose operands are the preceding sibling exprs -- still valid,
// still correct, just less nested. SIMD / atomic operators are conservatively
// treated as statements (rendered flat) rather than risk an incorrect tree.
//
// Index operands print numerically (`call 3`, `local.get 0`): the decoder
// marks `call` targets `symbolic` (which would print `$3`); that flag is
// cleared per-instruction so references always resolve. Names from the "name"
// custom section are attached to *definitions* as `$name` (or kept as an index
// comment when the text would not be a legal WAT identifier).
//
// Coverage: TYPE (with recursion groups, subtypes, struct and array types),
// IMPORT (all five kinds), TAG, FUNCTION/CODE, TABLE (with initialisers),
// MEMORY, GLOBAL, EXPORT, START, ELEMENT (all eight segment forms), DATA.

WAT_Options :: struct {
	indent_unit: string, // one indentation step; default "  "
}

DEFAULT_WAT_OPTIONS :: WAT_Options{
	indent_unit = "  ",
}

// Writes nothing if an allocation failed.
print_wat :: proc(m: Module, file: ^os.File, opts := DEFAULT_WAT_OPTIONS) -> (err: runtime.Allocator_Error) {
	text := aprint_wat(m, opts, context.allocator) or_return
	defer delete(text)
	os.write_string(file, text)
	return
}

// Writes nothing if an allocation failed.
fprint_wat :: proc(w: io.Writer, m: Module, opts := DEFAULT_WAT_OPTIONS) -> (err: runtime.Allocator_Error) {
	io.write_string(w, tprint_wat(m, opts) or_return)
	return
}

// Allocates the result with `allocator` (caller owns it).
// "" and .Out_Of_Memory if an allocation failed.
aprint_wat :: proc(m: Module, opts := DEFAULT_WAT_OPTIONS, allocator := context.allocator) -> (res: string, err: runtime.Allocator_Error) #optional_allocator_error {
	checked: ir.Checked_Allocator
	sb := strings.builder_make(ir.checked_allocator(&checked, allocator))
	if sbprint_wat(&sb, m, opts) != nil || checked.failed {
		strings.builder_destroy(&sb)
		return "", .Out_Of_Memory
	}
	return strings.to_string(sb), nil
}

// Result lives in the temp allocator.
// "" and .Out_Of_Memory if an allocation failed.
tprint_wat :: proc(m: Module, opts := DEFAULT_WAT_OPTIONS) -> (res: string, err: runtime.Allocator_Error) #optional_allocator_error {
	return aprint_wat(m, opts, context.temp_allocator)
}

// .Out_Of_Memory if its scratch on the temp allocator (constant expressions) failed.
// Like fmt.sbprint, a failed write to `sb` itself is not reported.
sbprint_wat :: proc(sb: ^strings.Builder, m: Module, opts := DEFAULT_WAT_OPTIONS) -> (err: runtime.Allocator_Error) {
	scratch: ir.Checked_Allocator
	context.temp_allocator = ir.checked_allocator(&scratch, context.temp_allocator)

	unit := opts.indent_unit
	if unit == "" {
		unit = "  "
	}

	strings.write_string(sb, "(module")
	defer strings.write_string(sb, ")\n")

	if name, ok := module_name(m); ok {
		if ident_ok(name) {
			strings.write_string(sb, " $")
			strings.write_string(sb, name)
		} else if !strings.contains(name, "(;") && !strings.contains(name, ";)") {
			fmt.sbprintf(sb, " (;%q;)", name)
		}
	}
	strings.write_byte(sb, '\n')

	for g in m.rec_groups {
		if g.count != 1 {
			fmt.sbprintf(sb, "%s(rec\n", unit)
		}
		for i in g.first..<g.first + g.count {
			if g.count != 1 {
				strings.write_string(sb, unit)
			}
			fmt.sbprintf(sb, "%s(type (;%d;) ", unit, i)
			wat_write_sub_type(sb, m.sub_types[i])
			strings.write_string(sb, ")\n")
		}
		if g.count != 1 {
			fmt.sbprintf(sb, "%s)\n", unit)
		}
	}

	wat_write_imports(sb, m, unit)

	for t, i in m.tags {
		fmt.sbprintf(sb, "%s(tag (;%d;) (type %d))\n", unit, int(count_import_kind(m, .TAG)) + i, t)
	}

	func_relocs := relocations_for_section(m.relocations, .FUNCTION)

	for f in m.functions {
		if len(f.blocks) == 0 {
			// assume this is the equivalent of an imported block
			continue
		}
		wat_write_function(sb, m, func_relocs, f, unit)
	}

	wat_write_tables  (sb, m, unit)
	wat_write_memories(sb, m, unit)
	wat_write_globals (sb, m, unit)

	for e in m.exports {
		strings.write_string(sb, unit)
		strings.write_string(sb, "(export ")
		wat_write_quoted_string(sb, transmute([]u8)e.name)
		fmt.sbprintf(sb, " (%s %d))\n", external_kind_name(e.kind), e.index)
	}

	if m.start >= 0 {
		fmt.sbprintf(sb, "%s(start %d)\n", unit, m.start)
	}

	wat_write_elements(sb, m, unit)
	wat_write_data    (sb, m, unit)

	if scratch.failed {
		return .Out_Of_Memory
	}
	return
}

wat_write_sub_type :: proc(sb: ^strings.Builder, t: Sub_Type) {
	plain := t.final && len(t.supertypes) == 0
	if !plain {
		strings.write_string(sb, "(sub final " if t.final else "(sub ")
		for s in t.supertypes {
			fmt.sbprintf(sb, "%d ", s)
		}
	}
	switch c in t.composite {
	case Func_Type:
		wat_write_functype(sb, c)
	case Struct_Type:
		strings.write_string(sb, "(struct")
		for f in c.fields {
			strings.write_string(sb, " (field ")
			wat_write_field_type(sb, f)
			strings.write_byte(sb, ')')
		}
		strings.write_byte(sb, ')')
	case Array_Type:
		strings.write_string(sb, "(array ")
		wat_write_field_type(sb, c.element)
		strings.write_byte(sb, ')')
	}
	if !plain {
		strings.write_byte(sb, ')')
	}
}

wat_write_field_type :: proc(sb: ^strings.Builder, f: Field_Type) {
	if f.mutable {
		strings.write_string(sb, "(mut ")
	}
	write_value_type_text(sb, f.storage)
	if f.mutable {
		strings.write_byte(sb, ')')
	}
}

wat_write_functype :: proc(sb: ^strings.Builder, t: Func_Type) {
	strings.write_string(sb, "(func")
	defer strings.write_byte(sb, ')')
	wat_write_params_results(sb, t)
}

wat_write_params_results :: proc(sb: ^strings.Builder, t: Func_Type) {
	wat_write_value_types(sb, " (param", t.params)
	wat_write_value_types(sb, " (result", t.results)
}

wat_write_value_types :: proc(sb: ^strings.Builder, prefix: string, types: []Value_Type) {
	if len(types) == 0 {
		return
	}
	strings.write_string(sb, prefix)
	for t in types {
		strings.write_byte(sb, ' ')
		write_value_type_text(sb, t)
	}
	strings.write_byte(sb, ')')
}

wat_write_imports :: proc(sb: ^strings.Builder, m: Module, unit: string) -> Parse_Error {
	sec: Section
	{
		found := false
		for s in m.sections {
			if s.id == .IMPORT {
				sec = s
				found = true
				break
			}
		}
		if !found {
			return nil
		}
	}

	r := section_reader(m.data, sec)
	count := rd_u32(&r) or_return

	fi: u32
	ti: u32
	mi: u32
	gi: u32
	tgi: u32

	for _ in 0..<count {
		mod := rd_name(&r) or_return
		fld := rd_name(&r) or_return
		kb  := rd_byte(&r) or_return

		strings.write_string(sb, unit)
		strings.write_string(sb, "(import ")
		wat_write_quoted_string(sb, transmute([]u8)mod)
		strings.write_byte(sb, ' ')
		wat_write_quoted_string(sb, transmute([]u8)fld)
		strings.write_string(sb, " (")
		defer strings.write_string(sb, "))\n")

		switch External_Kind(kb) {
		case .FUNC:
			tidx, _ := rd_u32(&r)
			strings.write_string(sb, "func")
			name := ""
			if int(fi) < len(m.functions) {
				name = m.functions[fi].name
			}
			write_id_or_comment(sb, name, Id(fi))
			fmt.sbprintf(sb, " (type %d)", tidx)
			fi += 1
		case .TABLE:
			rt := rd_reftype(&r) or_return
			min, max, flags := rd_limits(&r, true) or_return
			fmt.sbprintf(sb, "table (;%d;)", ti)
			wat_write_limits(sb, min, max, flags)
			strings.write_byte(sb, ' ')
			write_value_type_text(sb, rt)
			ti += 1
		case .MEMORY:
			min, max, flags := rd_limits(&r, false) or_return
			fmt.sbprintf(sb, "memory (;%d;)", mi)
			wat_write_limits(sb, min, max, flags)
			mi += 1
		case .GLOBAL:
			vt  := rd_valtype(&r) or_return
			mut := rd_byte(&r) or_return
			fmt.sbprintf(sb, "global (;%d;) ", gi)
			wat_write_field_type(sb, Field_Type{storage = vt, mutable = mut == 1})
			gi += 1
		case .TAG:
			tidx := rd_tag_type(&r) or_return
			fmt.sbprintf(sb, "tag (;%d;) (type %d)", tgi, tidx)
			tgi += 1
		}
	}

	return nil
}

wat_write_function :: proc(sb: ^strings.Builder, m: Module, func_relocs: []Relocation, f: Function, unit: string) {
	strings.write_string(sb, unit)
	strings.write_string(sb, "(func")
	defer strings.write_string(sb, ")\n")
	write_id_or_comment(sb, f.name, f.id)
	fmt.sbprintf(sb, " (type %d)", f.signature)

	if type, ok := func_type(m, u32(f.signature)); ok {
		wat_write_params_results(sb, type^)
	}
	if u32(f.id) < u32(len(m.function_locals)) && len(m.function_locals[f.id]) > 0 {
		strings.write_string(sb, "\n   ")
		wat_write_value_types(sb, " (local", m.function_locals[f.id])
	}
	strings.write_byte(sb, '\n')

	m := m

	opts := DEFAULT_PRINT_OPTIONS
	opts.indent = "    "
	assert(len(f.blocks) <= 1)
	for blk in f.blocks {
		level := 0
		ops := blk.ops
		if len(ops) > 0 && Opcode(ops[len(ops) - 1].opcode) == .END {
			ops = ops[:len(ops) - 1]
		}
		for &op in ops {
			opcode := Opcode(op.opcode)
			#partial switch opcode {
			case .END, .ELSE:
				level -= 1
			}
			level = max(level, 0)

			indent_str(sb, "  ", level)
			write_operation(sb, &op, &opts, &m)
			strings.write_string(sb, opts.separator)

			#partial switch opcode {
			case .BLOCK, .LOOP, .IF, .ELSE, .TRY_TABLE:
				level += 1
			}
		}
	}

	strings.write_string(sb, unit)
}

wat_write_tables :: proc(sb: ^strings.Builder, m: Module, unit: string) {
	idx := count_import_kind(m, .TABLE)
	for sec in m.sections {
		if sec.id != .TABLE {
			continue
		}
		r := section_reader(m.data, sec)
		count := rd_u32(&r) or_break
		for _ in 0..<count {
			init := r.off + 1 < u32(len(r.data)) && r.data[r.off] == 0x40
			if init {
				r.off += 2
			}
			rt := rd_reftype(&r) or_break
			min, max, flags := rd_limits(&r, true) or_break
			fmt.sbprintf(sb, "%s(table (;%d;)", unit, idx)
			wat_write_limits(sb, min, max, flags)
			strings.write_byte(sb, ' ')
			write_value_type_text(sb, rt)
			if init {
				strings.write_byte(sb, ' ')
				wat_write_const_expr(sb, &r)
			}
			strings.write_string(sb, ")\n")
			idx += 1
		}
	}
}

wat_write_memories :: proc(sb: ^strings.Builder, m: Module, unit: string) {
	idx := count_import_kind(m, .MEMORY)
	for sec in m.sections {
		if sec.id != .MEMORY {
			continue
		}
		r := section_reader(m.data, sec)
		count := rd_u32(&r) or_break
		for _ in 0..<count {
			min, max, flags := rd_limits(&r, false) or_break
			fmt.sbprintf(sb, "%s(memory (;%d;)", unit, idx)
			wat_write_limits(sb, min, max, flags)
			strings.write_string(sb, ")\n")
			idx += 1
		}
	}
}

wat_write_globals :: proc(sb: ^strings.Builder, m: Module, unit: string) {
	idx := count_import_kind(m, .GLOBAL)
	for sec in m.sections {
		if sec.id != .GLOBAL {
			continue
		}
		r := section_reader(m.data, sec)
		count := rd_u32(&r) or_break
		for _ in 0..<count {
			vt  := rd_valtype(&r) or_break
			mut := rd_byte(&r) or_break

			fmt.sbprintf(sb, "%s(global (;%d;) ", unit, idx)
			defer strings.write_string(sb, ")\n")

			wat_write_field_type(sb, Field_Type{storage = vt, mutable = mut == 1})
			strings.write_byte(sb, ' ')
			wat_write_const_expr(sb, &r)
			idx += 1
		}
	}
}

wat_write_elements :: proc(sb: ^strings.Builder, m: Module, unit: string) -> Parse_Error {
	elem_idx := 0
	for sec in m.sections {
		if sec.id != .ELEMENT {
			continue
		}

		r := section_reader(m.data, sec)
		count := rd_u32(&r) or_break
		for _ in 0..<count {
			flags := rd_u32(&r) or_break
			if flags > 7 {
				fmt.sbprintf(sb, "%s(; elem segment %d: unsupported flags=%d ;)\n", unit, elem_idx, flags)
				return nil
			}
			exprs := flags & 4 != 0

			fmt.sbprintf(sb, "%s(elem (;%d;)", unit, elem_idx)
			defer strings.write_string(sb, ")\n")

			if flags & 3 == 3 {
				strings.write_string(sb, " declare")
			}
			if flags & 3 == 2 {
				fmt.sbprintf(sb, " (table %d)", rd_u32(&r) or_return)
			}
			if flags & 1 == 0 {
				strings.write_string(sb, " (offset ")
				wat_write_const_expr(sb, &r)
				strings.write_byte(sb, ')')
			}
			strings.write_byte(sb, ' ')
			switch {
			case flags & 3 == 0:
				strings.write_string(sb, "funcref" if exprs else "func")
			case exprs:
				write_value_type_text(sb, rd_reftype(&r) or_return)
			case:
				_ = rd_byte(&r) or_return
				strings.write_string(sb, "func")
			}
			n := rd_u32(&r) or_break
			for _ in 0..<n {
				if exprs {
					strings.write_string(sb, " (item ")
					wat_write_const_expr(sb, &r)
					strings.write_byte(sb, ')')
				} else {
					fmt.sbprintf(sb, " %d", rd_u32(&r) or_return)
				}
			}
			elem_idx += 1
		}
	}
	return nil
}

wat_write_data :: proc(sb: ^strings.Builder, m: Module, unit: string) -> Parse_Error {
	data_idx := 0
	for sec in m.sections {
		if sec.id != .DATA {
			continue
		}
		r := section_reader(m.data, sec)
		count := rd_u32(&r) or_break
		for _ in 0..<count {
			kind := rd_u32(&r) or_return

			fmt.sbprintf(sb, "%s(data (;%d;)", unit, data_idx)
			defer strings.write_string(sb, ")\n")

			memidx: u32 = 0
			switch kind {
			case 2:
				// memidx + expr + bytes
				memidx = rd_u32(&r) or_return
				fallthrough
			case 0:
				// expr + bytes
				if memidx != 0 {
					fmt.sbprintf(sb, " (memory %d)", memidx)
				}
				strings.write_string(sb, " (offset ")
				wat_write_const_expr(sb, &r)
				strings.write_byte(sb, ')')
			case 1:
				// bytes
			case:
				fmt.sbprintf(sb, "%s(; data segment %d: unsupported kind=%d ;)\n", unit, data_idx, kind)
				return nil
			}

			size := rd_count(&r) or_return
			strings.write_byte(sb, ' ')
			wat_write_quoted_string(sb, r.data[r.off:][:size])
			r.off += size

			data_idx += 1
		}
	}
	return nil
}

// Decode a constant expression at `r.off` (advancing past its `end`) and print
// its instructions flat, on one line, with their indices as they are in the
// binary.
wat_write_const_expr :: proc(sb: ^strings.Builder, r: ^Reader) {
	ops: [dynamic]Operation
	ops.allocator = context.temp_allocator
	defer delete(ops)

	for r.off < u32(len(r.data)) {
		op, next := decode_one(r.data, nil, r.off, context.temp_allocator) or_break
		r.off = next
		if Opcode(op.opcode) == .END {
			break
		}
		append(&ops, op)
	}
	opts := DEFAULT_PRINT_OPTIONS
	opts.indent = ""
	for &op, i in ops {
		if i > 0 {
			strings.write_byte(sb, ' ')
		}
		write_operation(sb, &op, &opts, nil)
	}

	// i := 0
	// stmts, _ := wat_fold_region(exprs[:], m, &i)
	// for &s, k in stmts {
	// 	if k > 0 { strings.write_byte(sb, ' ') }
	// 	wat_render(sb, &s, 0, unit)
	// }
}

@(private)
wat_write_limits :: proc(sb: ^strings.Builder, min: u64, max: Maybe(u64), flags: Limits_Flags) {
	if .Address_64 in flags {
		strings.write_string(sb, " i64")
	}
	fmt.sbprintf(sb, " %d", min)
	if v, ok := max.?; ok {
		fmt.sbprintf(sb, " %d", v)
	}
	if .Shared in flags {
		strings.write_string(sb, " shared")
	}
}


@(private)
indent_str :: proc(sb: ^strings.Builder, unit: string, level: int) {
	for _ in 0..<level {
		strings.write_string(sb, unit)
	}
}


wat_write_quoted_string :: proc(sb: ^strings.Builder, bytes: []u8) {
	@(rodata, static)
	HEX := "0123456789abcdef"
	strings.write_byte(sb, '"')
	for b in bytes {
		switch b {
		case '"':         strings.write_string(sb, "\\\"")
		case '\\':        strings.write_string(sb, "\\\\")
		case 0x20..<0x7F: strings.write_byte(sb, b)
		case:
			strings.write_byte(sb, '\\')
			strings.write_byte(sb, HEX[b >> 4])
			strings.write_byte(sb, HEX[b & 0xF])
		}
	}
	strings.write_byte(sb, '"')
}


write_value_type_text :: proc(sb: ^strings.Builder, t: Value_Type) {
	@(rodata, static)
	KIND_NAME := [Value_Kind]string{.I32 = "i32", .I64 = "i64", .F32 = "f32", .F64 = "f64", .V128 = "v128", .I8 = "i8", .I16 = "i16", .REF = ""}
	if t.kind != .REF {
		strings.write_string(sb, KIND_NAME[t.kind])
		return
	}
	if name := ref_shorthand_name(t.heap); t.nullable && name != "" {
		strings.write_string(sb, name)
		return
	}
	strings.write_string(sb, "(ref null " if t.nullable else "(ref ")
	write_heap_type_text(sb, t.heap)
	strings.write_byte(sb, ')')
}

write_heap_type_text :: proc(sb: ^strings.Builder, heap: i32) {
	if name := heap_type_name(heap); name != "" {
		strings.write_string(sb, name)
	} else {
		strings.write_u64(sb, u64(u32(heap)))
	}
}

@(require_results)
heap_type_name :: proc "contextless" (heap: i32) -> string {
	#partial switch Heap_Type(heap) {
	case .FUNC:     return "func"
	case .EXTERN:   return "extern"
	case .ANY:      return "any"
	case .EQ:       return "eq"
	case .I31:      return "i31"
	case .STRUCT:   return "struct"
	case .ARRAY:    return "array"
	case .EXN:      return "exn"
	case .NONE:     return "none"
	case .NOFUNC:   return "nofunc"
	case .NOEXTERN: return "noextern"
	case .NOEXN:    return "noexn"
	}
	return ""
}

@(require_results)
ref_shorthand_name :: proc "contextless" (heap: i32) -> string {
	#partial switch Heap_Type(heap) {
	case .FUNC:     return "funcref"
	case .EXTERN:   return "externref"
	case .ANY:      return "anyref"
	case .EQ:       return "eqref"
	case .I31:      return "i31ref"
	case .STRUCT:   return "structref"
	case .ARRAY:    return "arrayref"
	case .EXN:      return "exnref"
	case .NONE:     return "nullref"
	case .NOFUNC:   return "nullfuncref"
	case .NOEXTERN: return "nullexternref"
	case .NOEXN:    return "nullexnref"
	}
	return ""
}

@(require_results)
external_kind_name :: #force_inline proc "contextless" (k: External_Kind) -> string {
	switch k {
	case .FUNC:   return "func"
	case .TABLE:  return "table"
	case .MEMORY: return "memory"
	case .GLOBAL: return "global"
	case .TAG:    return "tag"
	}
	return "?"
}