package rexcode_riscv_tests

// Allocation failures: every allocation of the builders/labels, encode, decode and
// aprint is failed in turn (also on context.allocator and context.temp_allocator).

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import rv "../"
import "core:rexcode/isa"

@(private="file") oom_passes   := 0
@(private="file") oom_failures := 0

// Inputs shared by the bodies, set up once without failures.
@(private="file") oom_insts:  []rv.Instruction
@(private="file") oom_labels: []rv.Label_Definition
@(private="file") oom_code:   []u8
@(private="file") oom_relocs: []rv.Relocation
@(private="file") oom_far:    []rv.Instruction
@(private="file") oom_dec:    struct { insts: []rv.Instruction, info: []rv.Instruction_Info, labels: []rv.Label_Definition }
@(private="file") oom_names:  rv.Label_Names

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
oom_reported :: proc(ok: bool, errors: []rv.Error) -> bool {
	for e in errors {
		if e.code != .OUT_OF_MEMORY {
			return false
		}
	}
	return !ok
}

@(private="file")
oom_build :: proc(insts: ^[dynamic]rv.Instruction, labels: ^[dynamic]rv.Label_Definition, lm: ^isa.Label_Map) -> (err: runtime.Allocator_Error) {
	// The other order than in the arm64 test, so the first allocation of each array is in the other proc.
	fwd  := isa.label_forward(labels) or_return
	back := isa.label(labels, insts) or_return
	done := isa.label_reserve(lm, "done") or_return
	loop := isa.label_named(lm, "loop", insts) or_return
	rv.emit_addi(insts, .T0, .T0, 1) or_return
	rv.emit_bne(insts, .T0, .ZERO, back) or_return
	rv.emit_jal(insts, .RA, fwd) or_return
	rv.emit_bne(insts, .T0, .ZERO, loop) or_return
	rv.emit_jal(insts, .ZERO, done) or_return
	isa.label_set_at(labels, fwd, insts)
	isa.label_set(lm, "done", insts)
	return rv.emit_jalr(insts, .ZERO, .RA, 0)
}

@(private="file")
oom_build_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]rv.Instruction
	labels: [dynamic]rv.Label_Definition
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
	labels: [8]rv.Label_Definition
	copy(labels[:], oom_labels)
	code: [64]u8
	relocs: [dynamic]rv.Relocation
	errors: [dynamic]rv.Error
	defer delete(relocs)
	defer delete(errors)
	n, ok := rv.encode(oom_insts, labels[:len(oom_labels)], code[:], &relocs, &errors)
	if !ok {
		return oom_reported(ok, errors[:]), ""
	}
	return false, fmt.aprint(code[:n], relocs[:], allocator = out)
}

// C.BEQZ to a label 258 bytes ahead: out of range.
@(private="file")
oom_far_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	labels := [1]rv.Label_Definition{rv.Label_Definition(len(oom_far) - 1)}
	code: [512]u8
	relocs: [dynamic]rv.Relocation
	errors: [dynamic]rv.Error
	defer delete(relocs)
	defer delete(errors)
	_, ok := rv.encode(oom_far, labels[:], code[:], &relocs, &errors)
	return !ok, ""
}

@(private="file")
oom_decode_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]rv.Instruction
	info:   [dynamic]rv.Instruction_Info
	labels: [dynamic]rv.Label_Definition
	errors: [dynamic]rv.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	_, ok := rv.decode(oom_code, oom_relocs, &insts, &info, &labels, &errors)
	if !ok {
		return oom_reported(ok, errors[:]) && len(insts) == len(info), "" // the parallel arrays stay in step
	}
	return false, fmt.aprint(insts[:], info[:], labels[:], allocator = out)
}

@(private="file")
oom_invalid_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	invalid := [?]u8{0x93, 0x82, 0x12, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0x93, 0x82, 0x12, 0x00} // addi; <invalid>; addi
	insts:  [dynamic]rv.Instruction
	info:   [dynamic]rv.Instruction_Info
	labels: [dynamic]rv.Label_Definition
	errors: [dynamic]rv.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	_, ok := rv.decode(invalid[:], nil, &insts, &info, &labels, &errors)
	return !ok, ""
}

@(private="file")
oom_print_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	text, err := rv.aprint(oom_dec.insts, oom_dec.info, oom_dec.labels, nil, nil, &oom_names)
	if err != nil {
		return err == .Out_Of_Memory && text == "", ""
	}
	got = strings.clone(text, out)
	delete(text)
	return
}

run_oom_tests :: proc() {
	fmt.println()
	fmt.println("=== RISC-V allocation failures ===")

	insts := [?]rv.Instruction{
		rv.inst_r_r_i(.ADDI, rv.T0, rv.T0, 1),   // L0
		rv.inst_branch(.BNE, rv.T0, rv.ZERO, 0), // -> L0
		rv.inst_jal(rv.GPR.RA, 1),               // -> L1, undefined: relocation
		rv.inst_jalr(rv.GPR.ZERO, rv.GPR.RA, 0),
	}
	labels := [?]rv.Label_Definition{0, rv.LABEL_UNDEFINED}
	far: [66]rv.Instruction
	far[0] = {mnemonic = .C_BEQZ, operand_count = 2, length = 2, ops = {rv.op_reg(rv.A5), rv.op_label(0), {}, {}}}
	for &inst in far[1:65] {
		inst = rv.inst_r_r_i(.ADDI, rv.ZERO, rv.ZERO, 0)
	}
	far[65] = rv.inst_none(.C_NOP)
	oom_insts, oom_labels, oom_far = insts[:], labels[:], far[:]
	defer oom_insts, oom_labels, oom_far, oom_code, oom_relocs = nil, nil, nil, nil, nil
	encoded := labels
	code: [64]u8
	relocs: [dynamic]rv.Relocation
	errors: [dynamic]rv.Error
	defer delete(relocs)
	defer delete(errors)
	n, _ := rv.encode(oom_insts, encoded[:], code[:], &relocs, &errors)
	oom_code = code[:n]
	// BNE's target gets a new label; the decoder names JAL's target with this id, past the end of label_defs.
	decode_relocs := [?]rv.Relocation{{offset = 8, label_id = 20}}
	oom_relocs = decode_relocs[:]
	d_insts:  [dynamic]rv.Instruction
	d_info:   [dynamic]rv.Instruction_Info
	d_labels: [dynamic]rv.Label_Definition
	defer {
		delete(d_insts)
		delete(d_info)
		delete(d_labels)
	}
	rv.decode(oom_code, nil, &d_insts, &d_info, &d_labels, &errors)
	oom_dec = {d_insts[:], d_info[:], d_labels[:]}
	oom_names[4] = "branch" // sorts between the two decoded labels, past label_defs' capacity
	defer delete(oom_names)

	oom_sweep("labels + emit_*", oom_build_body)
	oom_sweep("encode", oom_encode_body)
	oom_sweep("encode(label out of range)", oom_far_body, must_fail = true)
	oom_sweep("decode", oom_decode_body)
	oom_sweep("decode(invalid word)", oom_invalid_body, must_fail = true)
	oom_sweep("aprint(label_names)", oom_print_body)

	fmt.println()
	fmt.printfln("==> riscv oom: %d passed, %d failed", oom_passes, oom_failures)
	if oom_failures > 0 { os.exit(1) }
}
