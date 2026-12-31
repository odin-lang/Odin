package rexcode_x86_tests

// Allocation failures: every allocation of the builders/labels, encode, decode and
// aprint is failed in turn (also on context.allocator and context.temp_allocator).

import "base:runtime"
import "core:fmt"
import "core:mem"
import x86 "../"
import "core:rexcode/isa"

// Inputs shared by the bodies, set up once without failures.
@(private="file") oom_insts:  []x86.Instruction
@(private="file") oom_labels: []x86.Label_Definition
@(private="file") oom_code:   []u8
@(private="file") oom_relocs: []x86.Relocation
@(private="file") oom_dec:    struct { insts: []x86.Instruction, info: []x86.Instruction_Info, labels: []x86.Label_Definition }
@(private="file") oom_names:  x86.Label_Names

// A body runs one entry point with the failing allocator as context.allocator and context.temp_allocator.
// It returns whether the call reported a failure, else its result formatted with `out`.
@(private="file")
Oom_Body :: #type proc(out: mem.Allocator) -> (reported: bool, got: string)

// Fails allocation 0, 1, ... until none fails: each failure must be reported, the run without one must give
// the result of the first run, and nothing may be left allocated (temp scratch excepted) or freed twice.
// `must_fail`: invalid input, which must be rejected even when appending its error fails.
@(private="file")
oom_sweep :: proc(name: string, body: Oom_Body, must_fail := false) {
	out := context.temp_allocator
	want: string
	for fail_at := -1; ; fail_at += 1 {
		track, temp: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		fa: mem.Failing_Allocator
		mem.failing_allocator_init(&fa, mem.tracking_allocator(&track), fail_at)
		mem.tracking_allocator_init(&temp, mem.failing_allocator(&fa))
		reported: bool
		got: string
		{
			context.allocator = mem.failing_allocator(&fa)
			context.temp_allocator = mem.tracking_allocator(&temp)
			reported, got = body(out)
		}
		for ptr, e in temp.allocation_map {
			mem.free_with_size(ptr, e.size, temp.backing)
		}
		mem.tracking_allocator_destroy(&temp)

		injected := fail_at >= 0 && fail_at < fa.count
		good := len(track.allocation_map) == 0 && len(track.bad_free_array) == 0
		switch {
		case fail_at < 0:      good = good && reported == must_fail; want = got
		case injected:         good = good && reported
		case:                  good = good && reported == must_fail && got == want
		}
		if !good {
			fmt.printf("%s[FAIL]%s %s: fail_at=%d of %d: reported=%v leaks=%d got %q\n", RED, RESET, name, fail_at, fa.count, reported, len(track.allocation_map), got)
			g_stats.failed += 1
			return
		}
		if fail_at >= 0 && !injected {
			fmt.printf("%s[PASS]%s %s: %d allocations\n", GREEN, RESET, name, fa.count)
			g_stats.passed += 1
			return
		}
	}
}

// ok = false, and every error that made it into `errors` is OUT_OF_MEMORY.
@(private="file")
oom_reported :: proc(ok: bool, errors: []x86.Error) -> bool {
	for e in errors {
		if e.code != .OUT_OF_MEMORY {
			return false
		}
	}
	return !ok
}

@(private="file")
oom_build :: proc(insts: ^[dynamic]x86.Instruction, labels: ^[dynamic]x86.Label_Definition, lm: ^x86.Label_Map) -> (err: runtime.Allocator_Error) {
	back := isa.label(labels, insts) or_return
	fwd  := isa.label_forward(labels) or_return
	loop := isa.label_named(lm, "loop", insts) or_return
	done := isa.label_reserve(lm, "done") or_return
	x86.emit_r(insts, .DEC, x86.RDI) or_return
	x86.emit_rel(insts, .JNZ, back) or_return
	x86.emit_rel(insts, .JMP, fwd) or_return
	x86.emit_rel(insts, .JNZ, loop) or_return
	x86.emit_rel(insts, .JMP, done) or_return
	isa.label_set_at(labels, fwd, insts)
	isa.label_set(lm, "done", insts)
	x86.emit_mov(insts, x86.GPR32.EAX, i32(42)) or_return
	return x86.emit_none(insts, .RET)
}

@(private="file")
oom_build_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]x86.Instruction
	labels: [dynamic]x86.Label_Definition
	lm:     x86.Label_Map
	isa.label_map_init(&lm)
	defer {
		delete(insts)
		delete(labels)
		isa.label_map_destroy(&lm)
	}
	if oom_build(&insts, &labels, &lm) != nil {
		return true, ""
	}
	return false, fmt.aprint(insts[:], labels[:], lm.labels[:], lm.names["loop"], lm.names["done"], allocator = out)
}

@(private="file")
oom_encode_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	labels: [8]x86.Label_Definition
	copy(labels[:], oom_labels)
	code: [256]u8
	relocs: [dynamic]x86.Relocation
	errors: [dynamic]x86.Error
	defer delete(relocs)
	defer delete(errors)
	n, ok := x86.encode(oom_insts, labels[:len(oom_labels)], code[:], &relocs, &errors)
	if !ok {
		return oom_reported(ok, errors[:]), ""
	}
	return false, fmt.aprint(code[:n], relocs[:], allocator = out)
}

@(private="file")
oom_decode_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]x86.Instruction
	info:   [dynamic]x86.Instruction_Info
	labels: [dynamic]x86.Label_Definition
	errors: [dynamic]x86.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	_, ok := x86.decode(oom_code, oom_relocs, &insts, &info, &labels, &errors)
	if !ok {
		return oom_reported(ok, errors[:]) && len(insts) == len(info), "" // the parallel arrays stay in step
	}
	return false, fmt.aprint(insts[:], info[:], labels[:], allocator = out)
}

@(private="file")
oom_invalid_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	invalid := [?]u8{0x90, 0x06, 0x90} // nop; push es (invalid in 64-bit mode); nop
	insts:  [dynamic]x86.Instruction
	info:   [dynamic]x86.Instruction_Info
	labels: [dynamic]x86.Label_Definition
	errors: [dynamic]x86.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	_, ok := x86.decode(invalid[:], nil, &insts, &info, &labels, &errors)
	return !ok, ""
}

@(private="file")
oom_print_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	tokens: [dynamic]x86.Token
	defer delete(tokens)
	text, err := x86.aprint(oom_dec.insts, oom_dec.info, oom_dec.labels, &tokens, nil, &oom_names)
	if err != nil {
		return err == .Out_Of_Memory && text == "", ""
	}
	got = fmt.aprint(text, tokens[:], allocator = out)
	delete(text)
	return
}

run_oom_tests :: proc() {
	insts := [?]x86.Instruction{
		x86.inst_r(.DEC, x86.RDI),          // L0
		x86.inst_rel(.JNZ, 0, 1),           // -> L0 (rel8)
		x86.inst_rel(.JMP, 1, 4),           // -> L1 (rel32)
		x86.inst_rel(.CALL, 2, 4),          // -> L2, undefined: relocation
		x86.inst_r_i(.MOV, x86.EAX, 42, 4), // L1
		x86.inst_none(.RET),
	}
	labels := [?]x86.Label_Definition{0, 4, x86.LABEL_UNDEFINED}
	oom_insts, oom_labels = insts[:], labels[:]
	defer oom_insts, oom_labels, oom_code, oom_relocs = nil, nil, nil, nil
	encoded := labels
	code: [256]u8
	relocs: [dynamic]x86.Relocation
	errors: [dynamic]x86.Error
	defer delete(relocs)
	defer delete(errors)
	n, _ := x86.encode(oom_insts, encoded[:], code[:], &relocs, &errors)
	oom_code = code[:n]
	// JNZ's target gets a new label; the decoder names the MOV (the target of JMP) with this id, past the end of label_defs.
	decode_relocs := [?]x86.Relocation{{offset = u32(encoded[1]), label_id = 20}}
	oom_relocs = decode_relocs[:]
	d_insts:  [dynamic]x86.Instruction
	d_info:   [dynamic]x86.Instruction_Info
	d_labels: [dynamic]x86.Label_Definition
	defer {
		delete(d_insts)
		delete(d_info)
		delete(d_labels)
	}
	x86.decode(oom_code, nil, &d_insts, &d_info, &d_labels, &errors)
	oom_dec = {d_insts[:], d_info[:], d_labels[:]}
	oom_names[x86.Label_Offset(d_info[2].offset)] = "jump" // sorts between the two decoded labels, past label_defs' capacity
	defer delete(oom_names)

	oom_sweep("labels + emit_*", oom_build_body)
	oom_sweep("encode", oom_encode_body)
	oom_sweep("decode", oom_decode_body)
	oom_sweep("decode(invalid opcode)", oom_invalid_body, must_fail = true)
	oom_sweep("aprint(tokens, label_names)", oom_print_body)
}
