package rexcode_mos65816_tests

// Allocation failures: every allocation of the builders/labels, encode, decode and
// aprint is failed in turn (also on context.allocator and context.temp_allocator).

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import m "../"
import "core:rexcode/isa"

@(private="file") oom_passes   := 0
@(private="file") oom_failures := 0

// Inputs shared by the bodies, set up once without failures.
@(private="file") oom_insts:  []m.Instruction
@(private="file") oom_labels: []m.Label_Definition
@(private="file") oom_code:   []u8
@(private="file") oom_relocs: []m.Relocation
@(private="file") oom_far:    []m.Instruction
@(private="file") oom_dec:    struct { insts: []m.Instruction, info: []m.Instruction_Info, labels: []m.Label_Definition }
@(private="file") oom_names:  m.Label_Names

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
			fmt.printfln("  [FAIL] %s: fail_at=%d of %d: reported=%v leaks=%d got %q", name, fail_at, fa.count, reported, len(track.allocation_map), got)
			oom_failures += 1
			return
		}
		if fail_at >= 0 && !injected {
			fmt.printfln("  [ok]   %s: %d allocations", name, fa.count)
			oom_passes += 1
			return
		}
	}
}

// ok = false, and every error that made it into `errors` is OUT_OF_MEMORY.
@(private="file")
oom_reported :: proc(ok: bool, errors: []m.Error) -> bool {
	for e in errors {
		if e.code != .OUT_OF_MEMORY {
			return false
		}
	}
	return !ok
}

@(private="file")
oom_build :: proc(insts: ^[dynamic]m.Instruction, labels: ^[dynamic]m.Label_Definition, lm: ^isa.Label_Map) -> (err: runtime.Allocator_Error) {
	back := isa.label(labels, insts) or_return
	fwd  := isa.label_forward(labels) or_return
	loop := isa.label_named(lm, "loop", insts) or_return
	done := isa.label_reserve(lm, "done") or_return
	m.emit_dex(insts) or_return
	m.emit_bne(insts, back) or_return
	m.emit_brl(insts, fwd) or_return
	m.emit_bpl(insts, loop) or_return
	m.emit_bmi(insts, done) or_return
	isa.label_set_at(labels, fwd, insts)
	isa.label_set(lm, "done", insts)
	return m.emit_rts(insts)
}

@(private="file")
oom_build_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]m.Instruction
	labels: [dynamic]m.Label_Definition
	lm:     isa.Label_Map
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
	labels: [8]m.Label_Definition
	copy(labels[:], oom_labels)
	code:   [dynamic]u8
	relocs: [dynamic]m.Relocation
	errors: [dynamic]m.Error
	defer delete(code)
	defer delete(relocs)
	defer delete(errors)
	if m.encode_reserve(&code, nil, oom_insts) != nil {
		return true, ""
	}
	n, ok := m.encode(oom_insts, labels[:len(oom_labels)], code[:], &relocs, &errors)
	if !ok {
		return oom_reported(ok, errors[:]), ""
	}
	return false, fmt.aprint(code[:n], relocs[:], allocator = out)
}

// BNE to a label 128 bytes past the next instruction: out of range.
@(private="file")
oom_far_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	labels := [1]m.Label_Definition{m.Label_Definition(len(oom_far) - 1)}
	code: [256]u8
	relocs: [dynamic]m.Relocation
	errors: [dynamic]m.Error
	defer delete(relocs)
	defer delete(errors)
	_, ok := m.encode(oom_far, labels[:], code[:], &relocs, &errors)
	return !ok, ""
}

@(private="file")
oom_overflow_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	code: [4]u8
	relocs: [dynamic]m.Relocation
	errors: [dynamic]m.Error
	defer delete(relocs)
	defer delete(errors)
	_, ok := m.encode(oom_insts, nil, code[:], &relocs, &errors)
	return !ok, ""
}

@(private="file")
oom_decode_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]m.Instruction
	info:   [dynamic]m.Instruction_Info
	labels: [dynamic]m.Label_Definition
	errors: [dynamic]m.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	if m.decode_reserve(&insts, nil, nil, oom_code) != nil {
		return true, ""
	}
	_, ok := m.decode(oom_code, oom_relocs, &insts, &info, &labels, &errors)
	if !ok {
		return oom_reported(ok, errors[:]) && len(insts) == len(info), "" // the parallel arrays stay in step
	}
	return false, fmt.aprint(insts[:], info[:], labels[:], allocator = out)
}

@(private="file")
oom_invalid_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	invalid := [?]u8{0xEA, 0xA9} // nop; lda #imm16 cut off by the end of the data
	insts:  [dynamic]m.Instruction
	info:   [dynamic]m.Instruction_Info
	labels: [dynamic]m.Label_Definition
	errors: [dynamic]m.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	_, ok := m.decode(invalid[:], nil, &insts, &info, &labels, &errors)
	return !ok, ""
}

@(private="file")
oom_print_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	text, err := m.aprint(oom_dec.insts, oom_dec.info, oom_dec.labels, nil, nil, &oom_names)
	if err != nil {
		return err == .Out_Of_Memory && text == "", ""
	}
	got = strings.clone(text, out)
	delete(text)
	return
}

run_oom_tests :: proc() {
	fmt.println()
	fmt.println("=== W65C816S allocation failures ===")

	insts := [?]m.Instruction{
		m.inst_m(.LDA, m.mem_dp(0x42)), // L0, offset 0
		m.inst_none(.DEX),
		m.inst_rel(.BNE, 0),            // -> L0
		m.inst_rel_long(.BRL, 1),       // -> L1, undefined: relocation; decodes to a branch to offset 8
		{mnemonic = .JMP, operand_count = 1, ops = {m.op_label(2, 2), {}}}, // -> L2 (ABS16), offset 8
		m.inst_none(.RTS),              // L2
	}
	labels := [?]m.Label_Definition{0, m.LABEL_UNDEFINED, 5}
	far: [130]m.Instruction
	far[0] = m.inst_rel(.BNE, 0)
	for &inst in far[1:] {
		inst = m.inst_none(.NOP)
	}
	oom_insts, oom_labels, oom_far = insts[:], labels[:], far[:]
	defer oom_insts, oom_labels, oom_far, oom_code, oom_relocs = nil, nil, nil, nil, nil
	encoded := labels
	code: [64]u8
	relocs: [dynamic]m.Relocation
	errors: [dynamic]m.Error
	defer delete(relocs)
	defer delete(errors)
	n, _ := m.encode(oom_insts, encoded[:], code[:], &relocs, &errors)
	oom_code = code[:n]
	// BNE's target gets a new label; the decoder names BRL's target with this id, past the end of label_defs.
	decode_relocs := [?]m.Relocation{{offset = 8, label_id = 20}}
	oom_relocs = decode_relocs[:]
	d_insts:  [dynamic]m.Instruction
	d_info:   [dynamic]m.Instruction_Info
	d_labels: [dynamic]m.Label_Definition
	defer {
		delete(d_insts)
		delete(d_info)
		delete(d_labels)
	}
	m.decode(oom_code, nil, &d_insts, &d_info, &d_labels, &errors)
	oom_dec = {d_insts[:], d_info[:], d_labels[:]}
	oom_names[5] = "branch" // sorts between the two decoded labels, past label_defs' capacity
	defer delete(oom_names)

	oom_sweep("labels + emit_*", oom_build_body)
	oom_sweep("encode_reserve + encode", oom_encode_body)
	oom_sweep("encode(label out of range)", oom_far_body, must_fail = true)
	oom_sweep("encode(buffer too small)", oom_overflow_body, must_fail = true)
	oom_sweep("decode_reserve + decode", oom_decode_body)
	oom_sweep("decode(truncated)", oom_invalid_body, must_fail = true)
	oom_sweep("aprint(label_names)", oom_print_body)

	fmt.println()
	fmt.printfln("==> mos65816 oom: %d passed, %d failed", oom_passes, oom_failures)
	if oom_failures > 0 { os.exit(1) }
}
