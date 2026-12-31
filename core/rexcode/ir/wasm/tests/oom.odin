package rexcode_wasm_tests

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:testing"
import wasm ".."

// Allocation failures: `body` runs once per allocation, with that one failing, until a
// run fails nothing. The allocator it gets and context.temp_allocator share one count.
// Every failed run must report the failure, the last run give the right result, and
// no run may leak (temp leftovers are freed as free_all would).

@(private="file")
Outcome :: enum {
	Right,
	Reported,
	Wrong,
}

@(private="file")
check_allocation_failures :: proc(t: ^testing.T, name: string, body: proc(allocator: mem.Allocator, data: rawptr) -> Outcome, data: rawptr) {
	for fail_at := 0; ; fail_at += 1 {
		track, temp: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		fa: mem.Failing_Allocator
		mem.failing_allocator_init(&fa, mem.tracking_allocator(&track), fail_at)
		mem.tracking_allocator_init(&temp, mem.failing_allocator(&fa))
		outcome: Outcome
		{
			context.temp_allocator = mem.tracking_allocator(&temp)
			outcome = body(mem.failing_allocator(&fa), data)
		}
		for ptr, e in temp.allocation_map {
			mem.free_with_size(ptr, e.size, temp.backing)
		}
		mem.tracking_allocator_destroy(&temp)

		done := fa.count <= fail_at
		testing.expectf(t, outcome == (.Right if done else .Reported), "%s: allocation %d failed: %v", name, fail_at, outcome)
		testing.expectf(t, len(track.allocation_map) == 0, "%s: allocation %d failed: %d allocations leaked", name, fail_at, len(track.allocation_map))
		if done {
			break
		}
	}
}

@(private="file")
same :: proc(v: any, want: string) -> bool {
	context.allocator = runtime.heap_allocator()
	got := fmt.aprintf("%v", v)
	defer delete(got)
	return got == want
}

// A failure reported as such: OUT_OF_MEMORY last, and no other code but the input's own error.
@(private="file")
reported :: proc(ok: bool, errors: []wasm.Error, input_error := wasm.Error_Code.OUT_OF_MEMORY) -> bool {
	for e in errors {
		if e.code != .OUT_OF_MEMORY && e.code != input_error {
			return false
		}
	}
	return !ok && len(errors) > 0 && errors[len(errors) - 1].code == .OUT_OF_MEMORY
}

// An object module: a relocated call, then a try_table whose catch clause outgrows the operand reserve.
@(private="file")
object_module :: proc() -> []u8 {
	return module_bytes(
		section(.TYPE, 0x01, 0x60, 0x00, 0x00),
		section(.FUNCTION, 0x02, 0x00, 0x00),
		section(.CODE, 0x02, 0x08, 0x00, 0x10, 0x80, 0x80, 0x80, 0x80, 0x00, 0x0b, 0x08, 0x00, 0x1f, 0x40, 0x01, 0x02, 0x00, 0x0b, 0x0b),
		section(.CUSTOM, 0x0a, 'r', 'e', 'l', 'o', 'c', '.', 'C', 'O', 'D', 'E', 0x02, 0x01, 0x00, 0x04, 0x07),
	)
}

// Frees everything wasm.decode stores in `m`.
@(private="file")
free_module :: proc(m: ^wasm.Module, a: mem.Allocator) {
	// sub_types' params/results/fields/supertypes are windows into pools: free each pool by its lowest pointer.
	lowest :: proc(p: ^rawptr, s: rawptr, n: int) {
		if n > 0 && (p^ == nil || uintptr(s) < uintptr(p^)) {
			p^ = s
		}
	}
	values, fields, supers: rawptr
	for st in m.sub_types {
		lowest(&supers, raw_data(st.supertypes), len(st.supertypes))
		switch c in st.composite {
		case wasm.Func_Type:
			lowest(&values, raw_data(c.params), len(c.params))
			lowest(&values, raw_data(c.results), len(c.results))
		case wasm.Struct_Type:
			lowest(&fields, raw_data(c.fields), len(c.fields))
		case wasm.Array_Type:
		}
	}
	free(values, a)
	free(fields, a)
	free(supers, a)
	delete(m.sub_types, a)
	delete(m.rec_groups, a)
	delete(m.sections, a)
	delete(m.tags, a)
	delete(m.imports, a)
	delete(m.exports, a)
	for c in m.customs {
		switch v in c.variant {
		case wasm.Custom_Section_Name:
			delete(v.functions, a)
			for l in v.locals {
				delete(l.locals, a)
			}
			delete(v.locals, a)
		case wasm.Custom_Section_Target_Features:
			delete(v.features, a)
		}
	}
	delete(m.customs, a)
	for l in m.function_locals {
		delete(l, a)
	}
	delete(m.function_locals, a)
	for g in m.relocations {
		delete(g.relocs, a)
	}
	delete(m.relocations, a)
	for f in m.functions {
		for b in f.blocks {
			free_ops(b.ops, a)
		}
		delete(f.blocks, a)
	}
	delete(m.functions, a)
	m^ = {}
}

@(private="file")
free_ops :: proc(ops: []wasm.Operation, a: mem.Allocator) {
	for op in ops {
		delete(op.operands, a)
	}
	delete(ops, a)
}

@(private="file")
Decode_Case :: struct {
	input:       []u8,
	input_error: wasm.Error_Code,
	ok:          bool,
	want:        string,
}

@(test)
test_decode_allocation_failures :: proc(t: ^testing.T) {
	body :: proc(allocator: mem.Allocator, data: rawptr) -> Outcome {
		c := (^Decode_Case)(data)
		m: wasm.Module
		errors := make([dynamic]wasm.Error, allocator)
		defer delete(errors)
		_, ok := wasm.decode(c.input, &m, &errors, allocator)
		defer free_module(&m, allocator)
		if reported(ok, errors[:], c.input_error) {
			return .Reported
		}
		return .Right if ok == c.ok && same(m, c.want) else .Wrong
	}
	cases := [?]Decode_Case{
		{input = sample_module()},
		{input = object_module()},
		// an invalid opcode: rejecting it is the right result, even when its error cannot be stored
		{input = module_bytes(section(.TYPE, 0x01, 0x60, 0x00, 0x00), section(.FUNCTION, 0x01, 0x00), section(.CODE, 0x01, 0x03, 0x00, 0xFF, 0x0B)), input_error = .INVALID_OPCODE},
	}
	for &c in cases {
		m: wasm.Module
		errors := make([dynamic]wasm.Error, context.temp_allocator)
		_, c.ok = wasm.decode(c.input, &m, &errors, context.temp_allocator)
		c.want = fmt.tprintf("%v", m)
		check_allocation_failures(t, "decode", body, &c)
	}

	// A bare expr: try_table (catch_all 0) with br_table 0 0 0 inside.
	expr_body :: proc(allocator: mem.Allocator, data: rawptr) -> Outcome {
		c := (^Decode_Case)(data)
		m: wasm.Module
		errors := make([dynamic]wasm.Error, allocator)
		defer delete(errors)
		_, ok := wasm.decode_expr(c.input, &m, &errors, allocator)
		defer {
			for f in m.functions {
				for b in f.blocks {
					free_ops(b.ops, allocator)
				}
				delete(f.blocks, allocator)
			}
			delete(m.functions, allocator)
		}
		if reported(ok, errors[:]) {
			return .Reported
		}
		return .Right if ok && same(m.functions, c.want) else .Wrong
	}
	c := Decode_Case{input = {0x1f, 0x40, 0x01, 0x02, 0x00, 0x41, 0x01, 0x0e, 0x02, 0x00, 0x00, 0x00, 0x0b, 0x0b}}
	m: wasm.Module
	errors := make([dynamic]wasm.Error, context.temp_allocator)
	_, c.ok = wasm.decode_expr(c.input, &m, &errors, context.temp_allocator)
	c.want = fmt.tprintf("%v", m.functions)
	check_allocation_failures(t, "decode_expr", expr_body, &c)
}

@(private="file")
Encode_Case :: struct {
	m:                  wasm.Module,
	want, ops_want:     []u8,
	relocs, ops_relocs: string,
}

@(test)
test_encode_allocation_failures :: proc(t: ^testing.T) {
	// encode_size, encode and encode_ops (of the first body): the one failed
	// allocation is in one of them, which reports it; the others are right.
	body :: proc(allocator: mem.Allocator, data: rawptr) -> Outcome {
		c := (^Encode_Case)(data)
		relocs, ops_relocs := make([dynamic]wasm.Relocation, allocator), make([dynamic]wasm.Relocation, allocator)
		errors, ops_errors := make([dynamic]wasm.Error, allocator), make([dynamic]wasm.Error, allocator)
		defer {
			delete(relocs)
			delete(ops_relocs)
			delete(errors)
			delete(ops_errors)
		}
		size, serr := wasm.encode_size(c.m)
		buf, ops_buf: [256]u8
		n, ok := wasm.encode(c.m, buf[:], &relocs, &errors)
		ops_n, ops_ok := wasm.encode_ops(c.m.functions[0].blocks[0].ops, ops_buf[:], &ops_relocs, &ops_errors)

		rights := int(serr == nil && int(size) == len(c.want))
		rights += int(ok && slice.equal(buf[:n], c.want) && same(relocs[:], c.relocs))
		rights += int(ops_ok && slice.equal(ops_buf[:ops_n], c.ops_want) && same(ops_relocs[:], c.ops_relocs))
		reports := int(serr == .Out_Of_Memory && size == 0) + int(reported(ok, errors[:])) + int(reported(ops_ok, ops_errors[:]))
		if rights == 3 {
			return .Right
		}
		return .Reported if rights == 2 && reports == 1 else .Wrong
	}
	c: Encode_Case
	errors := make([dynamic]wasm.Error, context.temp_allocator)
	_, ok := wasm.decode(object_module(), &c.m, &errors, context.temp_allocator)
	assert(ok)
	buf := make([]u8, 256, context.temp_allocator)
	relocs := make([dynamic]wasm.Relocation, context.temp_allocator)
	n, eok := wasm.encode(c.m, buf, &relocs, &errors)
	assert(eok && len(relocs) == 1)
	c.want = buf[:n]
	c.relocs = fmt.tprintf("%v", relocs[:])
	ops_buf := make([]u8, 256, context.temp_allocator)
	clear(&relocs)
	n, eok = wasm.encode_ops(c.m.functions[0].blocks[0].ops, ops_buf, &relocs, &errors)
	assert(eok && len(relocs) == 1)
	c.ops_want = ops_buf[:n]
	c.ops_relocs = fmt.tprintf("%v", relocs[:])
	check_allocation_failures(t, "encode", body, &c)

	// An invalid op is rejected, even when its error cannot be stored.
	invalid_body :: proc(allocator: mem.Allocator, data: rawptr) -> Outcome {
		relocs := make([dynamic]wasm.Relocation, allocator)
		errors := make([dynamic]wasm.Error, allocator)
		defer delete(relocs)
		defer delete(errors)
		buf: [64]u8
		_, ok := wasm.encode((^wasm.Module)(data)^, buf[:], &relocs, &errors)
		switch {
		case ok:
			return .Wrong
		case len(errors) == 1 && errors[0].code == .INVALID_OPCODE:
			return .Right
		}
		return .Reported if len(errors) == 0 || reported(ok, errors[:], .INVALID_OPCODE) else .Wrong
	}
	synth := wasm.make_module()
	synth.sub_types = c.m.sub_types
	synth.functions = {{blocks = {{ops = {wasm.operation(.INVALID), wasm.operation(.END)}}}}}
	check_allocation_failures(t, "encode(invalid op)", invalid_body, &synth)
}

@(private="file")
build :: proc(allocator: mem.Allocator) -> (wasm.Block, runtime.Allocator_Error) {
	emit_all :: proc(b: ^wasm.Builder) -> runtime.Allocator_Error {
		wasm.emit_block(b) or_return
		wasm.emit_local_get(b, 0) or_return
		wasm.emit_br_table(b, {0, 1, 0}, 1) or_return
		wasm.emit_call_indirect(b, 2, 0) or_return
		wasm.emit_v128_const(b, {0 = 1, 15 = 2}) or_return
		return wasm.emit_end(b)
	}
	b := wasm.builder_make(allocator)
	err := emit_all(&b)
	return wasm.take_block(&b), err
}

@(test)
test_builder_allocation_failures :: proc(t: ^testing.T) {
	body :: proc(allocator: mem.Allocator, data: rawptr) -> Outcome {
		blk, err := build(allocator)
		defer free_ops(blk.ops, allocator)
		if err != nil {
			return .Reported if err == .Out_Of_Memory else .Wrong
		}
		return .Right if same(blk.ops, (^string)(data)^) else .Wrong
	}
	blk, _ := build(context.temp_allocator)
	want := fmt.tprintf("%v", blk.ops)
	check_allocation_failures(t, "builder", body, &want)
}

@(private="file")
Print_Case :: struct {
	ops:      []wasm.Operation,
	m:        wasm.Module,
	ops_text: string,
	wat:      string,
}

@(test)
test_print_allocation_failures :: proc(t: ^testing.T) {
	// aprint, then aprint_wat (its constant expressions decode on the temp allocator).
	body :: proc(allocator: mem.Allocator, data: rawptr) -> Outcome {
		c := (^Print_Case)(data)
		text, terr := wasm.aprint(c.ops, nil, allocator)
		defer delete(text, allocator)
		wat, werr := wasm.aprint_wat(c.m, allocator = allocator)
		defer delete(wat, allocator)
		switch {
		case terr != nil:
			return .Reported if terr == .Out_Of_Memory && text == "" && wat == c.wat else .Wrong
		case werr != nil:
			return .Reported if werr == .Out_Of_Memory && wat == "" && text == c.ops_text else .Wrong
		}
		return .Right if text == c.ops_text && wat == c.wat else .Wrong
	}
	c: Print_Case
	blk, _ := build(context.temp_allocator)
	c.ops = blk.ops
	c.ops_text = wasm.tprint(c.ops)
	errors := make([dynamic]wasm.Error, context.temp_allocator)
	_, ok := wasm.decode(sample_module(), &c.m, &errors, context.temp_allocator)
	assert(ok)
	c.wat = wasm.tprint_wat(c.m)
	check_allocation_failures(t, "print", body, &c)
}

// The shared ir symbol table, re-exported by wasm. The map grows at the 1st, 7th
// and 13th insert: symbol_define does the first two, symbol_reserve the third.
@(test)
test_symbol_table_allocation_failures :: proc(t: ^testing.T) {
	body :: proc(allocator: mem.Allocator, data: rawptr) -> Outcome {
		names := [?]string{"a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q", "r", "s", "t"}
		st: wasm.Symbol_Table
		wasm.symbol_table_init(&st, allocator = allocator)
		defer wasm.symbol_table_destroy(&st)
		for name, i in names {
			err: runtime.Allocator_Error
			if i < 10 {
				err = wasm.symbol_define(&st, name, wasm.Id(i))
			} else {
				_, err = wasm.symbol_reserve(&st, name)
			}
			if err != nil {
				return .Reported if err == .Out_Of_Memory else .Wrong
			}
		}
		for name, i in names {
			id, ok := wasm.symbol_lookup(&st, name)
			if !ok || id != (wasm.Id(i) if i < 10 else wasm.ID_NONE) {
				return .Wrong
			}
		}
		return .Right
	}
	check_allocation_failures(t, "symbol table", body, nil)
}
