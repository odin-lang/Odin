// rexcode  ·  Brendan Punsky (dotbmp@github), original author

package rexcode_ir

import "base:runtime"

// =============================================================================
// ERROR / RESULT TYPES (shared by every IR codec)
// =============================================================================
//
// Parallels isa.status. The `Error` struct shape is intentionally identical to
// `isa.Error` (8 bytes: a u32 location + a 1-byte code) so a tool can surface
// ISA and IR diagnostics through one path. `Error_Code` keeps the encode/decode
// codes shared with the ISA side, then adds the codes only a *typed, structured*
// IR can produce. Per-IR codecs emit the subset that applies to them.

Error_Code :: enum u8 {
	NONE = 0,

	// Shared with the ISA side (encode/decode of the byte/word stream).
	INVALID_OPCODE,
	NO_MATCHING_ENCODING,
	OPERAND_MISMATCH,
	IMMEDIATE_OUT_OF_RANGE,
	BUFFER_OVERFLOW,
	BUFFER_TOO_SHORT,

	// IR-specific (no ISA analog -- these need a type system / SSA / a module).
	INVALID_TYPE,         // malformed or out-of-range Type_Ref
	TYPE_MISMATCH,        // an operand/result type disagrees with the op signature
	UNDEFINED_REF,        // a Ref to an id/symbol that is never defined
	DUPLICATE_DEFINITION, // an id/symbol defined twice
	MALFORMED_MODULE,     // structural violation (block without terminator, ...)
	UNSUPPORTED_FEATURE,  // a capability/extension the codec does not implement
	OUT_OF_MEMORY,        // an allocation failed; the output is incomplete
}

// `location` is the operation index on encode, or the byte offset on decode --
// mirroring isa.Error.inst_idx.
Error :: struct #packed {
	location: u32,
	code:     Error_Code,
	_:        [3]u8 `fmt:"-"`,
}
#assert(size_of(Error) == 8)

// An allocator that remembers whether an allocation through it ran out of memory,
// so a codec or printer that writes through many unchecked appends (a builder, a
// scratch buffer) can still report OUT_OF_MEMORY instead of a cut-short result.
// Keep it alive while anything allocated through it is still resized or freed.
Checked_Allocator :: struct {
	backing: runtime.Allocator,
	failed:  bool,
}

@(require_results)
checked_allocator :: proc(c: ^Checked_Allocator, backing: runtime.Allocator) -> runtime.Allocator {
	c^ = {backing = backing}
	return {procedure = checked_allocator_proc, data = c}
}

checked_allocator_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	c := (^Checked_Allocator)(data)
	res, err := c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
	if err == .Out_Of_Memory {
		c.failed = true
	}
	return res, err
}
