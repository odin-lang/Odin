package rexcode_spirv_tests
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import spirv ".."

@(private="file")
put :: proc(w: ^[dynamic]u32, opcode: spirv.Opcode, operands: ..u32) {
	append(w, u32(len(operands) + 1) << 16 | u32(opcode))
	append(w, ..operands)
}

@(private="file")
str :: proc(s: string) -> []u32 {
	out := make([]u32, (len(s) + 4) / 4, context.temp_allocator)
	for i in 0 ..< len(s) {
		out[i / 4] |= u32(s[i]) << uint((i % 4) * 8)
	}
	return out
}

@(private="file")
cat :: proc(parts: ..[]u32) -> []u32 {
	out := make([dynamic]u32, context.temp_allocator)
	for p in parts {
		append(&out, ..p)
	}
	return out[:]
}

@(private="file")
header :: proc() -> [dynamic]u32 {
	w := make([dynamic]u32, context.temp_allocator)
	append(&w, spirv.MAGIC, 0x0001_0500, 0, 100, 0)
	return w
}

@(private="file")
preamble :: proc(w: ^[dynamic]u32) {
	put(w, .OpCapability, 1)
	put(w, .OpExtension, ..str("SPV_KHR_storage_buffer_storage_class"))
	put(w, .OpExtInstImport, ..cat({1}, str("GLSL.std.450")))
	put(w, .OpMemoryModel, 0, 1)
	put(w, .OpEntryPoint, ..cat({5, 10}, str("main"), {30, 31}))
	put(w, .OpExecutionMode, 10, 17, 8, 8, 1)
	put(w, .OpString, ..cat({2}, str("file.glsl")))
	put(w, .OpSource, 2, 450, 2)
	put(w, .OpName, ..cat({10}, str("main")))
	put(w, .OpMemberName, ..cat({22, 0}, str("field")))
	put(w, .OpDecorate, 30, 30, 0)
	put(w, .OpMemberDecorate, 22, 0, 35, 0)
	put(w, .OpTypeVoid, 20)
	put(w, .OpTypeBool, 21)
	put(w, .OpTypeInt, 23, 32, 1)
	put(w, .OpTypeFloat, 24, 32)
	put(w, .OpTypeVector, 25, 24, 4)
	put(w, .OpTypeStruct, 22, 23, 24)
	put(w, .OpTypePointer, 26, 6, 23)
	put(w, .OpTypeFunction, 27, 20)
	put(w, .OpTypeFunction, 28, 23, 23, 23)
	put(w, .OpConstant, 23, 40, 4)
	put(w, .OpTypeArray, 29, 23, 40)
	put(w, .OpTypeRuntimeArray, 32, 24)
	put(w, .OpTypeImage, 33, 24, 1, 0, 0, 0, 1, 0)
	put(w, .OpConstantTrue, 21, 41)
	put(w, .OpConstant, 23, 42, 7)
	put(w, .OpTypeVector, 34, 23, 2)
	put(w, .OpConstantComposite, 34, 43, 40, 42)
	put(w, .OpConstantNull, 23, 44)
	put(w, .OpVariable, 26, 30, 6, 42)
	put(w, .OpVariable, 26, 31, 6)
}

@(private="file")
functions :: proc(w: ^[dynamic]u32) {
	put(w, .OpFunction, 20, 10, 0, 27)
	put(w, .OpLabel, 11)
	put(w, .OpVariable, 26, 50, 7)
	put(w, .OpLoad, 23, 51, 30, 2, 4)
	put(w, .OpBranch, 12)
	put(w, .OpLabel, 12)
	put(w, .OpPhi, 23, 52, 51, 11)
	put(w, .OpReturn)
	put(w, .OpFunctionEnd)
	put(w, .OpFunction, 23, 13, 0, 28)
	put(w, .OpFunctionParameter, 23, 14)
	put(w, .OpFunctionParameter, 23, 15)
	put(w, .OpLabel, 16)
	put(w, .OpIAdd, 23, 53, 14, 15)
	put(w, .OpReturnValue, 53)
	put(w, .OpFunctionEnd)
}

@(private="file")
encode_module :: proc(m: spirv.Module) -> (out: []u8, ok: bool) {
	buf := make([]u8, spirv.encoded_size(m), context.temp_allocator)
	relocs := make([dynamic]spirv.Relocation, context.temp_allocator)
	errors := make([dynamic]spirv.Error, context.temp_allocator)
	n: u32
	n, ok = spirv.encode(m, buf, &relocs, &errors)
	return buf[:n], ok
}

@(test)
test_encode_out_of_range_indices :: proc(t: ^testing.T) {
	m := spirv.make_module()
	m.types = {{kind = .FUNCTION, fields = {spirv.Type_Ref(0)}, count = 0x8000_0000}}
	m.type_ids = {spirv.Id(1)}
	m.defs = {{.TYPE, 0}, {.TYPE, 0x8000_0000}, {.CONSTANT, 0xffff_ffff}, {.GLOBAL, 0x8000_0001}}
	m.functions = {{signature = spirv.Type_Ref(0)}, {signature = spirv.TYPE_NONE}}
	m.function_ids = {spirv.Id(2), spirv.Id(3)}
	m.constants = {{result = {spirv.Id(4), spirv.TYPE_NONE}, opcode = .OpConstant, value = 1}}
	m.globals = {{type = spirv.TYPE_NONE}}
	m.global_ids = {spirv.Id(5)}
	out, ok := encode_module(m)
	testing.expect(t, ok && len(out) > 20)
	m.defs = nil
	out, ok = encode_module(m)
	testing.expect(t, ok && len(out) > 20)
}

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

@(private="file")
module_words :: proc() -> []u8 {
	w := header()
	preamble(&w)
	functions(&w)
	return transmute([]u8)runtime.Raw_Slice{raw_data(w), len(w) * 4}
}

// Frees everything spirv.decode stores in `m`.
@(private="file")
free_module :: proc(m: ^spirv.Module, a: mem.Allocator) {
	context.allocator = a
	delete(m.capabilities)
	for s in m.extensions { delete(s) }
	delete(m.extensions)
	for e in m.ext_imports { delete(e.name) }
	delete(m.ext_imports)
	for e in m.entry_points { delete(e.name); delete(e.interface) }
	delete(m.entry_points)
	for e in m.exec_modes { delete(e.operands) }
	delete(m.exec_modes)
	for c in m.constants { delete(c.elements) }
	delete(m.constants)
	for n in m.debug.names { delete(n.text) }
	delete(m.debug.names)
	for s in m.debug.strings { delete(s.text) }
	delete(m.debug.strings)
	for d in m.decorations { delete(d.operands) }
	delete(m.decorations)
	for ty in m.types { delete(ty.fields) }
	delete(m.types)
	delete(m.type_ids)
	delete(m.globals)
	delete(m.global_ids)
	for f in m.functions {
		for b in f.blocks {
			free_ops(b.ops, a)
			delete(b.params)
		}
		delete(f.blocks)
	}
	delete(m.functions)
	delete(m.function_ids)
	delete(m.defs)
	for o in m.opaque_info { delete(o.words) }
	delete(m.opaque_info)
	m^ = {}
}

@(private="file")
free_ops :: proc(ops: []spirv.Operation, a: mem.Allocator) {
	for op in ops {
		delete(op.operands, a)
	}
	delete(ops, a)
}

@(private="file")
Decode_Case :: struct {
	input: []u8,
	want:  string,
}

@(test)
test_decode_allocation_failures :: proc(t: ^testing.T) {
	body :: proc(allocator: mem.Allocator, data: rawptr) -> Outcome {
		c := (^Decode_Case)(data)
		m: spirv.Module
		errors := make([dynamic]spirv.Error, allocator)
		defer delete(errors)
		_, ok := spirv.decode(c.input, &m, &errors, allocator)
		defer free_module(&m, allocator)
		if !ok {
			return .Reported if len(errors) > 0 && errors[len(errors) - 1].code == .OUT_OF_MEMORY else .Wrong
		}
		return .Right if same(m, c.want) else .Wrong
	}
	c := Decode_Case{input = module_words()}
	m: spirv.Module
	errors := make([dynamic]spirv.Error, context.temp_allocator)
	_, ok := spirv.decode(c.input, &m, &errors, context.temp_allocator)
	assert(ok)
	c.want = fmt.tprintf("%v", m)
	check_allocation_failures(t, "decode", body, &c)
}

@(private="file")
Print_Case :: struct {
	m:    spirv.Module,
	want: string,
}

@(test)
test_print_allocation_failures :: proc(t: ^testing.T) {
	// Its scratch is on the temp allocator; the caller's builder is not under test.
	body :: proc(allocator: mem.Allocator, data: rawptr) -> Outcome {
		c := (^Print_Case)(data)
		sb := strings.builder_make(runtime.heap_allocator())
		defer strings.builder_destroy(&sb)
		if err := spirv.print(c.m, &sb); err != nil {
			return .Reported if err == .Out_Of_Memory else .Wrong
		}
		return .Right if strings.to_string(sb) == c.want else .Wrong
	}
	c: Print_Case
	errors := make([dynamic]spirv.Error, context.temp_allocator)
	_, ok := spirv.decode(module_words(), &c.m, &errors, context.temp_allocator)
	assert(ok)
	sb := strings.builder_make(context.temp_allocator)
	spirv.print(c.m, &sb)
	c.want = strings.to_string(sb)
	check_allocation_failures(t, "print", body, &c)
}

@(private="file")
build :: proc(allocator: mem.Allocator) -> (spirv.Block, runtime.Allocator_Error) {
	emit_all :: proc(b: ^spirv.Builder) -> runtime.Allocator_Error {
		spirv.name(b, spirv.Id(4), "a fairly long name") or_return
		x := spirv.i_add(b, spirv.Type_Ref(1), spirv.Id(5), spirv.Id(6)) or_return
		spirv.phi(b, spirv.Type_Ref(1), {{x, spirv.Id(7)}, {spirv.Id(5), spirv.Id(9)}}) or_return
		spirv.nop(b) or_return
		return spirv.return_(b)
	}
	b := spirv.builder_make(8, allocator)
	err := emit_all(&b)
	return spirv.take_block(&b, spirv.Id(7)), err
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
