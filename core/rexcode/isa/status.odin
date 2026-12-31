// rexcode  ·  Brendan Punsky (dotbmp@github), original author

package rexcode_isa

import "base:runtime"

// =============================================================================
// ERROR / RESULT TYPES (shared by encoder and decoder, all architectures)
// =============================================================================
//
// The struct shapes are universal. Error_Code holds the full set of codes
// any architecture may produce; per-arch encoders/decoders only emit the
// subset that applies to them. When an arch needs a new code (e.g.
// RISC-V's MISALIGNED_IMMEDIATE), add it here.

Error_Code :: enum u8 {
	NONE = 0,

	// Shared encoding errors
	INVALID_MNEMONIC,
	NO_MATCHING_ENCODING,
	OPERAND_MISMATCH,
	IMMEDIATE_OUT_OF_RANGE,
	BUFFER_OVERFLOW,
	LABEL_OUT_OF_RANGE,
	INVALID_OPERAND_COUNT,        // operand_count > 4 or doesn't match operands

	// Shared decoding errors
	BUFFER_TOO_SHORT,
	INVALID_OPCODE,

	// x86-specific decoding errors
	INVALID_MODRM,
	INVALID_SIB,
	INVALID_PREFIX,
	INVALID_VEX,
	INVALID_EVEX,
	TOO_MANY_PREFIXES,

	// An allocation failed; the output is incomplete.
	OUT_OF_MEMORY,
}

Error :: struct #packed {
	inst_idx: u32,    // Which instruction failed (or byte offset for decode)
	code:     Error_Code,
	_:        [3]u8,
}
#assert(size_of(Error) == 8)

// Appends an error and sets `ok` to false. Clear `ok` here, not from len(errors): that append can fail too.
report_error :: proc(errors: ^[dynamic]Error, inst_idx: u32, code: Error_Code, ok: ^bool) {
	ok^ = false
	append(errors, Error{inst_idx = inst_idx, code = code})
}

// Appends `value` to `array`. If that allocation fails, reports OUT_OF_MEMORY at `inst_idx` and returns false.
append_or_report :: proc(array: ^[dynamic]$T, value: T, errors: ^[dynamic]Error, inst_idx: u32, ok: ^bool) -> bool {
	if _, err := append(array, value); err != nil {
		report_error(errors, inst_idx, .OUT_OF_MEMORY, ok)
		return false
	}
	return true
}

// Appends a decoded instruction and its info to both parallel arrays or to neither; fails like append_or_report.
append_decoded :: proc(instructions: ^[dynamic]$I, inst_info: ^[dynamic]$D, inst: I, info: D, errors: ^[dynamic]Error, inst_idx: u32, ok: ^bool) -> bool {
	if !append_or_report(instructions, inst, errors, inst_idx, ok) {
		return false
	}
	if !append_or_report(inst_info, info, errors, inst_idx, ok) {
		pop(instructions)
		return false
	}
	return true
}

// Appends `inst`, for the emit_* builders, which return the allocation error.
emit :: #force_inline proc(instructions: ^[dynamic]$T, inst: T) -> runtime.Allocator_Error {
	_, err := append(instructions, inst)
	return err
}
