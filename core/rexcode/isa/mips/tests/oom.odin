package rexcode_mips_tests

// Allocation failures: every allocation of the builders/labels, encode, decode, the reserve procs and
// aprint is failed in turn (also on context.allocator and context.temp_allocator).

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import mips "../"
import "core:rexcode/isa"

@(private="file") oom_passes   := 0
@(private="file") oom_failures := 0

// Inputs shared by the bodies, set up once without failures.
@(private="file") oom_insts:  []mips.Instruction
@(private="file") oom_labels: []mips.Label_Definition
@(private="file") oom_code:   []u8
@(private="file") oom_relocs: []mips.Relocation
@(private="file") oom_dec:    struct { insts: []mips.Instruction, info: []mips.Instruction_Info, labels: []mips.Label_Definition }
@(private="file") oom_names:  mips.Label_Names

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
oom_reported :: proc(ok: bool, errors: []mips.Error) -> bool {
	for e in errors {
		if e.code != .OUT_OF_MEMORY {
			return false
		}
	}
	return !ok
}

@(private="file")
oom_build :: proc(insts: ^[dynamic]mips.Instruction, labels: ^[dynamic]mips.Label_Definition, lm: ^isa.Label_Map) -> (err: runtime.Allocator_Error) {
	back := isa.label(labels, insts) or_return
	fwd  := isa.label_forward(labels) or_return
	loop := isa.label_named(lm, "loop", insts) or_return
	done := isa.label_reserve(lm, "done") or_return
	mips.emit_addiu_r_r_i16(insts, .T0, .T0, 1) or_return
	mips.emit_bne_r_r_rel(insts, .T0, .ZERO, back) or_return
	mips.emit_jal_j(insts, fwd) or_return
	mips.emit_bne_r_r_rel(insts, .T0, .ZERO, loop) or_return
	mips.emit_bne_r_r_rel(insts, .T0, .ZERO, done) or_return
	isa.label_set_at(labels, fwd, insts)
	isa.label_set(lm, "done", insts)
	return mips.emit_jr_r(insts, .RA)
}

@(private="file")
oom_build_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]mips.Instruction
	labels: [dynamic]mips.Label_Definition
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
	labels: [8]mips.Label_Definition
	copy(labels[:], oom_labels)
	code: [64]u8
	relocs: [dynamic]mips.Relocation
	errors: [dynamic]mips.Error
	defer delete(relocs)
	defer delete(errors)
	n, ok := mips.encode(oom_insts, labels[:len(oom_labels)], code[:], &relocs, &errors)
	if !ok {
		return oom_reported(ok, errors[:]), ""
	}
	return false, fmt.aprint(code[:n], relocs[:], allocator = out)
}

// J cannot leave its 256 MB region: here the jump sits on the last word before a region boundary.
@(private="file")
oom_far_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts := [1]mips.Instruction{mips.inst_jump(.J, 0)}
	labels := [1]mips.Label_Definition{0}
	code: [8]u8
	relocs: [dynamic]mips.Relocation
	errors: [dynamic]mips.Error
	defer delete(relocs)
	defer delete(errors)
	_, ok := mips.encode(insts[:], labels[:], code[:], &relocs, &errors, base_address = 0x0FFF_FFFC)
	return !ok, ""
}

@(private="file")
oom_reserve_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	code:   [dynamic]u8
	relocs: [dynamic]mips.Relocation
	insts:  [dynamic]mips.Instruction
	info:   [dynamic]mips.Instruction_Info
	labels: [dynamic]mips.Label_Definition
	defer {
		delete(code)
		delete(relocs)
		delete(insts)
		delete(info)
		delete(labels)
	}
	if mips.encode_reserve(&code, &relocs, oom_insts) != nil || mips.decode_reserve(&insts, &info, &labels, oom_code) != nil {
		return true, ""
	}
	return false, fmt.aprint(len(code), cap(relocs), cap(insts), cap(info), cap(labels), allocator = out)
}

@(private="file")
oom_decode_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]mips.Instruction
	info:   [dynamic]mips.Instruction_Info
	labels: [dynamic]mips.Label_Definition
	errors: [dynamic]mips.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	_, ok := mips.decode(oom_code, oom_relocs, &insts, &info, &labels, &errors)
	if !ok {
		return oom_reported(ok, errors[:]) && len(insts) == len(info), "" // the parallel arrays stay in step
	}
	return false, fmt.aprint(insts[:], info[:], labels[:], allocator = out)
}

@(private="file")
oom_invalid_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	invalid := [?]u8{0, 0, 0, 0, 0xEC, 0, 0, 0, 0, 0, 0, 0} // nop; <invalid>; nop
	insts:  [dynamic]mips.Instruction
	info:   [dynamic]mips.Instruction_Info
	labels: [dynamic]mips.Label_Definition
	errors: [dynamic]mips.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	_, ok := mips.decode(invalid[:], nil, &insts, &info, &labels, &errors)
	return !ok, ""
}

@(private="file")
oom_print_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	text, err := mips.aprint(oom_dec.insts, oom_dec.info, oom_dec.labels, nil, nil, &oom_names)
	if err != nil {
		return err == .Out_Of_Memory && text == "", ""
	}
	got = strings.clone(text, out)
	delete(text)
	return
}

run_oom_tests :: proc() {
	fmt.println()
	fmt.println("=== MIPS allocation failures ===")

	insts := [?]mips.Instruction{
		mips.inst_r_r_i(.ADDIU, mips.T0, mips.T0, 1),   // L0
		mips.inst_branch2(.BNE, mips.T0, mips.ZERO, 0), // -> L0
		mips.inst_none(.NOP),
		mips.inst_branch2(.BEQ, mips.T0, mips.ZERO, 1), // -> L1, undefined: relocation
		mips.inst_branch2(.BEQ, mips.T0, mips.T1, 2),   // -> L2
		mips.inst_r(.JR, mips.RA),                      // L2
	}
	labels := [?]mips.Label_Definition{0, mips.LABEL_UNDEFINED, 5}
	oom_insts, oom_labels = insts[:], labels[:]
	defer oom_insts, oom_labels, oom_code, oom_relocs = nil, nil, nil, nil
	encoded := labels
	code: [64]u8
	relocs: [dynamic]mips.Relocation
	errors: [dynamic]mips.Error
	defer delete(relocs)
	defer delete(errors)
	n, _ := mips.encode(oom_insts, encoded[:], code[:], &relocs, &errors)
	oom_code = code[:n]
	// BNE's target gets a new label; the decoder names the first BEQ's target with this id, past the end of label_defs.
	decode_relocs := [?]mips.Relocation{{offset = 16, label_id = 20}}
	oom_relocs = decode_relocs[:]
	d_insts:  [dynamic]mips.Instruction
	d_info:   [dynamic]mips.Instruction_Info
	d_labels: [dynamic]mips.Label_Definition
	defer {
		delete(d_insts)
		delete(d_info)
		delete(d_labels)
	}
	mips.decode(oom_code, nil, &d_insts, &d_info, &d_labels, &errors)
	oom_dec = {d_insts[:], d_info[:], d_labels[:]}
	oom_names[4] = "middle" // past label_defs' capacity
	defer delete(oom_names)

	oom_sweep("labels + emit_*", oom_build_body)
	oom_sweep("encode", oom_encode_body)
	oom_sweep("encode(label out of range)", oom_far_body, must_fail = true)
	oom_sweep("encode_reserve + decode_reserve", oom_reserve_body)
	oom_sweep("decode", oom_decode_body)
	oom_sweep("decode(invalid word)", oom_invalid_body, must_fail = true)
	oom_sweep("aprint(label_names)", oom_print_body)

	// Label inference used to retry a failed append forever: label_defs here can never grow.
	{
		stuck := make([dynamic]mips.Label_Definition, runtime.nil_allocator())
		first_target := [?]mips.Relocation{{offset = 0, label_id = 4}} // BNE's target: the first append pads label_defs
		clear(&errors)
		clear(&d_insts)
		clear(&d_info)
		_, ok := mips.decode(oom_code, first_target[:], &d_insts, &d_info, &stuck, &errors)
		if !ok && len(errors) == 1 && errors[0].code == .OUT_OF_MEMORY {
			fmt.println("  [ok]   decode: label_defs that cannot grow")
			oom_passes += 1
		} else {
			fmt.printfln("  [FAIL] decode: label_defs that cannot grow: ok=%v errors=%v", ok, errors[:])
			oom_failures += 1
		}
	}

	fmt.println()
	fmt.printfln("==> mips oom: %d passed, %d failed", oom_passes, oom_failures)
	if oom_failures > 0 { os.exit(1) }
}
