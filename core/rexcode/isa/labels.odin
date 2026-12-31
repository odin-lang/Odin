// rexcode  ·  Brendan Punsky (dotbmp@github), original author

package rexcode_isa

import "base:runtime"

// =============================================================================
// LABELS (architecture-independent bookkeeping)
// =============================================================================
//
// The *array-index* label model lives here -- it's genuinely universal:
// every arch's `encode()` consumes a `[]Label_Definition` and `decode()`
// populates one identically. The procedures are parametric over the
// Instruction type (`$T`), so each arch calls them as `isa.label(...)`
// without per-arch re-exports.

// -----------------------------------------------------------------------------
// Array-index model (used by every arch's encode/decode hot path)
// -----------------------------------------------------------------------------
//
// Label_Definition maps a label ID to:
//   - the instruction index where it's defined (input to encode), then
//   - the byte offset of that instruction (rewritten in place by encode).
Label_Definition :: distinct u32

LABEL_UNDEFINED :: Label_Definition(0xFFFFFFFF)

// Define a label at the current instruction position. Parametric on $T so
// any arch's Instruction type works.
@(require_results)
label :: #force_inline proc(labels: ^[dynamic]Label_Definition, instructions: ^[dynamic]$T) -> (id: u32, err: runtime.Allocator_Error) #optional_allocator_error {
	id = u32(len(labels))
	_, err = append(labels, Label_Definition(len(instructions)))
	return
}

// Reserve a label slot for forward references.
@(require_results)
label_forward :: #force_inline proc(labels: ^[dynamic]Label_Definition) -> (id: u32, err: runtime.Allocator_Error) #optional_allocator_error {
	id = u32(len(labels))
	_, err = append(labels, LABEL_UNDEFINED)
	return
}

// Define a previously reserved (anonymous) label's position. Pairs with
// `label_forward` to support `1: ... jlt <1` / `... jlt 1> ... 1:` style
// forward and backward local labels:
//
//   fwd := label_forward(&labels)
//   ... encode body that references fwd ...
//   label_set_at(&labels, fwd, &instructions)
label_set_at :: #force_inline proc(labels: ^[dynamic]Label_Definition, id: u32, instructions: ^[dynamic]$T) {
	labels[id] = Label_Definition(len(instructions))
}

// Label_Map: named labels.
Label_Map :: struct {
	labels: [dynamic]Label_Definition,
	names:  map[string]u32,
}

label_map_init :: #force_inline proc(lm: ^Label_Map, allocator := context.allocator) {
	lm.labels = make([dynamic]Label_Definition, allocator)
	lm.names  = make(map[string]u32, allocator = allocator)
}

label_map_destroy :: #force_inline proc(lm: ^Label_Map) {
	delete(lm.labels)
	delete(lm.names)
}

// Define a named label at the current instruction position.
@(require_results)
label_named :: #force_inline proc(lm: ^Label_Map, name: string, instructions: ^[dynamic]$T) -> (id: u32, err: runtime.Allocator_Error) #optional_allocator_error {
	id = u32(len(lm.labels))
	append(&lm.labels, Label_Definition(len(instructions))) or_return
	if _, err = map_insert(&lm.names, name, id); err != nil {
		pop(&lm.labels) // keep labels and names in step
	}
	return
}

// Reserve a named label for forward reference.
@(require_results)
label_reserve :: #force_inline proc(lm: ^Label_Map, name: string) -> (id: u32, err: runtime.Allocator_Error) #optional_allocator_error {
	id = u32(len(lm.labels))
	append(&lm.labels, LABEL_UNDEFINED) or_return
	if _, err = map_insert(&lm.names, name, id); err != nil {
		pop(&lm.labels) // keep labels and names in step
	}
	return
}

// Define a previously reserved named label's position. false if `name` was never reserved (e.g. its label_reserve failed).
label_set :: #force_inline proc(lm: ^Label_Map, name: string, instructions: ^[dynamic]$T) -> (ok: bool) {
	id: u32
	if id, ok = lm.names[name]; ok {
		lm.labels[id] = Label_Definition(len(instructions))
	}
	return
}

// -----------------------------------------------------------------------------
// Encoder helper: rewrite label_defs from instruction indices to byte
// offsets in place. Called between pass 1 (encoding) and pass 2
// (relocation resolution). Pure bookkeeping, arch-independent.
// -----------------------------------------------------------------------------

rewrite_label_defs_to_offsets :: #force_inline proc(label_defs: []Label_Definition, inst_offsets: []u32) {
	for &label in label_defs {
		if label != LABEL_UNDEFINED {
			inst_idx := u32(label)
			if inst_idx < u32(len(inst_offsets)) {
				label = Label_Definition(inst_offsets[inst_idx])
			} else {
				label = LABEL_UNDEFINED
			}
		}
	}
}
