package rexcode_arm32_tests

// Allocation failures: every allocation of the builders/labels, encode, decode, the reserve procs and
// aprint is failed in turn (also on context.allocator and context.temp_allocator).

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import a "../"
import "core:rexcode/isa"

@(private="file") oom_passes   := 0
@(private="file") oom_failures := 0

// Inputs shared by the bodies, set up once without failures.
@(private="file") oom_insts:  []a.Instruction
@(private="file") oom_labels: []a.Label_Definition
@(private="file") oom_code:   []u8
@(private="file") oom_relocs: []a.Relocation
@(private="file") oom_dec:    struct { insts: []a.Instruction, info: []a.Instruction_Info, labels: []a.Label_Definition }
@(private="file") oom_names:  a.Label_Names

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
oom_reported :: proc(ok: bool, errors: []a.Error) -> bool {
	for e in errors {
		if e.code != .OUT_OF_MEMORY {
			return false
		}
	}
	return !ok
}

@(private="file")
oom_build :: proc(insts: ^[dynamic]a.Instruction, labels: ^[dynamic]a.Label_Definition, lm: ^isa.Label_Map) -> (err: runtime.Allocator_Error) {
	back := isa.label(labels, insts) or_return
	fwd  := isa.label_forward(labels) or_return
	loop := isa.label_named(lm, "loop", insts) or_return
	done := isa.label_reserve(lm, "done") or_return
	a.emit_add_r_r_immm(insts, a.R0, a.R0, 1) or_return
	a.emit_b_rel(insts, i64(back)) or_return
	a.emit_bl_rel(insts, i64(fwd)) or_return
	a.emit_b_rel(insts, i64(loop)) or_return
	a.emit_b_rel(insts, i64(done)) or_return
	isa.label_set_at(labels, fwd, insts)
	isa.label_set(lm, "done", insts)
	return a.emit_bx_r(insts, a.LR)
}

@(private="file")
oom_build_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]a.Instruction
	labels: [dynamic]a.Label_Definition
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
	labels: [8]a.Label_Definition
	copy(labels[:], oom_labels)
	code: [64]u8
	relocs: [dynamic]a.Relocation
	errors: [dynamic]a.Error
	defer delete(relocs)
	defer delete(errors)
	n, ok := a.encode(oom_insts, labels[:len(oom_labels)], code[:], &relocs, &errors)
	if !ok {
		return oom_reported(ok, errors[:]), ""
	}
	return false, fmt.aprint(code[:n], relocs[:], allocator = out)
}

// CBZ can only branch forward: one to itself is out of range.
@(private="file")
oom_far_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts := [1]a.Instruction{a.inst_cbz(a.R0, 0)}
	labels := [1]a.Label_Definition{0}
	code: [8]u8
	relocs: [dynamic]a.Relocation
	errors: [dynamic]a.Error
	defer delete(relocs)
	defer delete(errors)
	_, ok := a.encode(insts[:], labels[:], code[:], &relocs, &errors)
	return !ok, ""
}

@(private="file")
oom_reserve_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	code:   [dynamic]u8
	relocs: [dynamic]a.Relocation
	insts:  [dynamic]a.Instruction
	info:   [dynamic]a.Instruction_Info
	labels: [dynamic]a.Label_Definition
	defer {
		delete(code)
		delete(relocs)
		delete(insts)
		delete(info)
		delete(labels)
	}
	if a.encode_reserve(&code, &relocs, oom_insts) != nil || a.decode_reserve(&insts, &info, &labels, oom_code) != nil {
		return true, ""
	}
	return false, fmt.aprint(len(code), cap(relocs), cap(insts), cap(info), cap(labels), allocator = out)
}

@(private="file")
oom_decode_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]a.Instruction
	info:   [dynamic]a.Instruction_Info
	labels: [dynamic]a.Label_Definition
	errors: [dynamic]a.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	_, ok := a.decode(oom_code, oom_relocs, &insts, &info, &labels, &errors)
	if !ok {
		return oom_reported(ok, errors[:]) && len(insts) == len(info), "" // the parallel arrays stay in step
	}
	return false, fmt.aprint(insts[:], info[:], labels[:], allocator = out)
}

@(private="file")
oom_invalid_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	invalid := [?]u8{0x01, 0x00, 0x80, 0xE0, 0x00, 0x00, 0x00, 0xEC, 0x01, 0x00, 0x80, 0xE0} // add; <invalid>; add
	insts:  [dynamic]a.Instruction
	info:   [dynamic]a.Instruction_Info
	labels: [dynamic]a.Label_Definition
	errors: [dynamic]a.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	_, ok := a.decode(invalid[:], nil, &insts, &info, &labels, &errors)
	return !ok, ""
}

@(private="file")
oom_print_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	text, err := a.aprint(oom_dec.insts, oom_dec.info, oom_dec.labels, nil, nil, &oom_names)
	if err != nil {
		return err == .Out_Of_Memory && text == "", ""
	}
	got = strings.clone(text, out)
	delete(text)
	return
}

run_oom_tests :: proc() {
	fmt.println()
	fmt.println("=== AArch32 allocation failures ===")

	insts := [?]a.Instruction{
		a.inst_branch(.B, 0),                   // -> L0
		a.inst_r_r_i(.ADD, a.R0, a.R0, 1),
		a.inst_branch(.BL, 1),                  // -> L1, undefined: relocation
		a.inst_r(.BX, a.LR),                    // L0
		a.inst_branch(.B, 0),                   // -> L0
	}
	labels := [?]a.Label_Definition{3, a.LABEL_UNDEFINED}
	oom_insts, oom_labels = insts[:], labels[:]
	defer oom_insts, oom_labels, oom_code, oom_relocs = nil, nil, nil, nil
	encoded := labels
	code: [64]u8
	relocs: [dynamic]a.Relocation
	errors: [dynamic]a.Error
	defer delete(relocs)
	defer delete(errors)
	n, _ := a.encode(oom_insts, encoded[:], code[:], &relocs, &errors)
	oom_code = code[:n]
	// B's target gets a new label; the decoder names BL's target with this id, past the end of label_defs.
	// (The decoder reports a branch's raw displacement as its target: 4 for B, 0 for BL.)
	decode_relocs := [?]a.Relocation{{offset = 0, label_id = 20}}
	oom_relocs = decode_relocs[:]
	d_insts:  [dynamic]a.Instruction
	d_info:   [dynamic]a.Instruction_Info
	d_labels: [dynamic]a.Label_Definition
	defer {
		delete(d_insts)
		delete(d_info)
		delete(d_labels)
	}
	a.decode(oom_code, nil, &d_insts, &d_info, &d_labels, &errors)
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
		stuck := make([dynamic]a.Label_Definition, runtime.nil_allocator())
		first_target := [?]a.Relocation{{offset = 4, label_id = 4}} // B's target: the first append pads label_defs
		clear(&errors)
		clear(&d_insts)
		clear(&d_info)
		_, ok := a.decode(oom_code, first_target[:], &d_insts, &d_info, &stuck, &errors)
		if !ok && len(errors) == 1 && errors[0].code == .OUT_OF_MEMORY {
			fmt.println("  [ok]   decode: label_defs that cannot grow")
			oom_passes += 1
		} else {
			fmt.printfln("  [FAIL] decode: label_defs that cannot grow: ok=%v errors=%v", ok, errors[:])
			oom_failures += 1
		}
	}

	fmt.println()
	fmt.printfln("==> arm32 oom: %d passed, %d failed", oom_passes, oom_failures)
	if oom_failures > 0 { os.exit(1) }
}
