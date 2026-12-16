package rexcode_rsp_tests

// Allocation failures: every allocation of the builders/labels, encode, decode and
// aprint is failed in turn (also on context.allocator and context.temp_allocator).

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import rsp "../"
import "core:rexcode/isa"

@(private="file") oom_passes   := 0
@(private="file") oom_failures := 0

// Inputs shared by the bodies, set up once without failures.
@(private="file") oom_insts:  []rsp.Instruction
@(private="file") oom_labels: []rsp.Label_Definition
@(private="file") oom_code:   []u8
@(private="file") oom_relocs: []rsp.Relocation
@(private="file") oom_far:    []rsp.Instruction
@(private="file") oom_dec:    struct { insts: []rsp.Instruction, info: []rsp.Instruction_Info, labels: []rsp.Label_Definition }
@(private="file") oom_names:  rsp.Label_Names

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
oom_reported :: proc(ok: bool, errors: []rsp.Error) -> bool {
	for e in errors {
		if e.code != .OUT_OF_MEMORY {
			return false
		}
	}
	return !ok
}

@(private="file")
oom_build :: proc(insts: ^[dynamic]rsp.Instruction, labels: ^[dynamic]rsp.Label_Definition, lm: ^isa.Label_Map) -> (err: runtime.Allocator_Error) {
	back := isa.label(labels, insts) or_return
	fwd  := isa.label_forward(labels) or_return
	loop := isa.label_named(lm, "loop", insts) or_return
	done := isa.label_reserve(lm, "done") or_return
	rsp.emit_addiu(insts, rsp.T0, rsp.T0, 1) or_return
	rsp.emit_bne(insts, rsp.T0, rsp.ZERO, back) or_return
	rsp.emit_j(insts, fwd) or_return
	rsp.emit_bne(insts, rsp.T0, rsp.T1, loop) or_return
	rsp.emit_j(insts, done) or_return
	isa.label_set_at(labels, fwd, insts)
	isa.label_set(lm, "done", insts)
	return rsp.emit_jr(insts, rsp.RA)
}

@(private="file")
oom_build_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]rsp.Instruction
	labels: [dynamic]rsp.Label_Definition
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
	labels: [8]rsp.Label_Definition
	copy(labels[:], oom_labels)
	code:   [dynamic]u8
	relocs: [dynamic]rsp.Relocation
	errors: [dynamic]rsp.Error
	defer delete(code)
	defer delete(relocs)
	defer delete(errors)
	if rsp.encode_reserve(&code, nil, oom_insts) != nil {
		return true, ""
	}
	n, ok := rsp.encode(oom_insts, labels[:len(oom_labels)], code[:], &relocs, &errors)
	if !ok {
		return oom_reported(ok, errors[:]), ""
	}
	return false, fmt.aprint(code[:n], relocs[:], allocator = out)
}

// J to a label in the next 256 MB segment: out of range.
@(private="file")
oom_far_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	labels := [1]rsp.Label_Definition{rsp.Label_Definition(len(oom_far) - 1)}
	code: [64]u8
	relocs: [dynamic]rsp.Relocation
	errors: [dynamic]rsp.Error
	defer delete(relocs)
	defer delete(errors)
	_, ok := rsp.encode(oom_far, labels[:], code[:], &relocs, &errors, base_address = 0x0FFF_FFF0)
	return !ok, ""
}

@(private="file")
oom_decode_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	insts:  [dynamic]rsp.Instruction
	info:   [dynamic]rsp.Instruction_Info
	labels: [dynamic]rsp.Label_Definition
	errors: [dynamic]rsp.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	if rsp.decode_reserve(&insts, nil, nil, oom_code) != nil {
		return true, ""
	}
	_, ok := rsp.decode(oom_code, oom_relocs, &insts, &info, &labels, &errors)
	if !ok {
		return oom_reported(ok, errors[:]) && len(insts) == len(info), "" // the parallel arrays stay in step
	}
	return false, fmt.aprint(insts[:], info[:], labels[:], allocator = out)
}

@(private="file")
oom_invalid_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	invalid := [?]u8{0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0} // nop; <invalid>; nop
	insts:  [dynamic]rsp.Instruction
	info:   [dynamic]rsp.Instruction_Info
	labels: [dynamic]rsp.Label_Definition
	errors: [dynamic]rsp.Error
	defer {
		delete(insts)
		delete(info)
		delete(labels)
		delete(errors)
	}
	_, ok := rsp.decode(invalid[:], nil, &insts, &info, &labels, &errors)
	return !ok, ""
}

@(private="file")
oom_print_body :: proc(out: mem.Allocator) -> (reported: bool, got: string) {
	text, err := rsp.aprint(oom_dec.insts, oom_dec.info, oom_dec.labels, nil, nil, &oom_names)
	if err != nil {
		return err == .Out_Of_Memory && text == "", ""
	}
	got = strings.clone(text, out)
	delete(text)
	return
}

run_oom_tests :: proc() {
	fmt.println()
	fmt.println("=== N64 RSP allocation failures ===")

	insts := [?]rsp.Instruction{
		rsp.inst_r_r_i(.ADDIU, rsp.T0, rsp.T0, 1),   // L0
		rsp.inst_branch2(.BNE, rsp.T0, rsp.ZERO, 0), // -> L0
		rsp.inst_jump(.J, 1),                        // -> L1, undefined: relocation
		rsp.inst_branch2(.BNE, rsp.T0, rsp.T1, 2),   // -> L2, offset 20
		rsp.inst_none(.NOP),
		rsp.inst_r(.JR, rsp.RA),                     // L2
	}
	labels := [?]rsp.Label_Definition{0, rsp.LABEL_UNDEFINED, 5}
	far: [5]rsp.Instruction
	far[0] = rsp.inst_jump(.J, 0)
	for &inst in far[1:] {
		inst = rsp.inst_none(.NOP)
	}
	oom_insts, oom_labels, oom_far = insts[:], labels[:], far[:]
	defer oom_insts, oom_labels, oom_far, oom_code, oom_relocs = nil, nil, nil, nil, nil
	encoded := labels
	code: [64]u8
	relocs: [dynamic]rsp.Relocation
	errors: [dynamic]rsp.Error
	defer delete(relocs)
	defer delete(errors)
	n, _ := rsp.encode(oom_insts, encoded[:], code[:], &relocs, &errors)
	oom_code = code[:n]
	// The first BNE's target gets a new label; the decoder names the second's with this id, past the end of label_defs.
	decode_relocs := [?]rsp.Relocation{{offset = 20, label_id = 20}}
	oom_relocs = decode_relocs[:]
	d_insts:  [dynamic]rsp.Instruction
	d_info:   [dynamic]rsp.Instruction_Info
	d_labels: [dynamic]rsp.Label_Definition
	defer {
		delete(d_insts)
		delete(d_info)
		delete(d_labels)
	}
	rsp.decode(oom_code, nil, &d_insts, &d_info, &d_labels, &errors)
	oom_dec = {d_insts[:], d_info[:], d_labels[:]}
	oom_names[16] = "slot" // sorts between the two decoded labels, past label_defs' capacity
	defer delete(oom_names)

	oom_sweep("labels + emit_*", oom_build_body)
	oom_sweep("encode_reserve + encode", oom_encode_body)
	oom_sweep("encode(label out of range)", oom_far_body, must_fail = true)
	oom_sweep("decode_reserve + decode", oom_decode_body)
	oom_sweep("decode(invalid word)", oom_invalid_body, must_fail = true)
	oom_sweep("aprint(label_names)", oom_print_body)

	fmt.println()
	fmt.printfln("==> rsp oom: %d passed, %d failed", oom_passes, oom_failures)
	if oom_failures > 0 { os.exit(1) }
}
