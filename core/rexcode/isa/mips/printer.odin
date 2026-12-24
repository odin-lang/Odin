// rexcode  ·  Brendan Punsky (dotbmp@github), original author

package rexcode_mips

import "base:runtime"
import "core:strings"
import "core:reflect"
import "core:os"
import "core:io"
import "core:rexcode/isa"

// =============================================================================
// MIPS PRINTER
// =============================================================================
//
// Classical MIPS assembly syntax: lowercase mnemonics with `.suffix` for
// typed variants (`add.s`, `c.eq.d`, `paddw`), GPRs printed by ABI name
// (`$zero`, `$t0`, `$sp`), FPRs as `$f0..$f31`, and memory operands as
// `disp(base)`.
//
// Architecture-independent scaffolding (Token types, Print_Options sink
// table, hex/decimal number formatting) lives in `isa/print.odin` and is
// re-exported below so consumers only ever import `mips`. The seven sink
// families (sbprint / print / aprint / tprint / bprint / fprint / wprint
// + their `ln` variants) mirror the x86 contract exactly.

// Re-exports.
Token                 :: isa.Token
Token_Kind            :: isa.Token_Kind
Print_Options         :: isa.Print_Options
Print_Result          :: isa.Print_Result
DEFAULT_PRINT_OPTIONS :: isa.DEFAULT_PRINT_OPTIONS

// ---- ABI register name tables ----------------------------------------------

@(rodata, private="file")
GPR_NAMES_ABI := [32]string{
	"zero", "at",
	"v0", "v1",
	"a0", "a1", "a2", "a3",
	"t0", "t1", "t2", "t3", "t4", "t5", "t6", "t7",
	"s0", "s1", "s2", "s3", "s4", "s5", "s6", "s7",
	"t8", "t9",
	"k0", "k1",
	"gp", "sp", "fp", "ra",
}

// =============================================================================
// Public string accessors
// =============================================================================

// Canonical mnemonic spelling (lowercase; `_` maps to `.`, except in MSA).
// Canonical mnemonic spelling (lowercase; `_` maps to `.`, except in MSA).
mnemonic_to_string :: proc(m: Mnemonic, lowercase: bool = true, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(allocator)
	write_mnemonic(&sb, m, !lowercase)
	return strings.to_string(sb)
}

// Canonical register name with leading `$`.
register_name :: proc(r: Register, lowercase: bool = true, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(allocator)
	write_register(&sb, r, !lowercase)
	return strings.to_string(sb)
}

// =============================================================================
// Core: sbprint (everything else is a sink wrapper)
// =============================================================================

// A failed allocation (builder growth, labels) is returned as err; the text is then incomplete.
sbprint :: proc(
	sb:           ^strings.Builder,
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (err: runtime.Allocator_Error) {
	check: isa.Print_Check
	isa.print_check_begin(&check, sb, nil)
	defer isa.print_check_end(&check)

	opts := options
	if opts == nil {
		// Local copy so we can take address.
		@(static) defaults := DEFAULT_PRINT_OPTIONS
		opts = &defaults
	}

	// Display-side label naming: numbers in ADDRESS order (independent of the internal ids'
	// allocation order), caller names keyed by byte offset (isa.Label_Display).
	display: isa.Label_Display
	defer isa.label_display_destroy(&display)
	isa.label_display_init(&display, label_defs, label_names) or_return

	for i in 0..<len(instructions) {
		inst := &instructions[i]
		offset := u32(i) * 4
		if i < len(inst_info) {
			offset = inst_info[i].offset
		}

		// A displayable label at this offset — a definition, or a caller-named offset?
		if isa.label_display_at(&display, offset) {
			isa.label_display_write(&display, sb, offset, opts.label_prefix)
			strings.write_byte(sb, ':')
			strings.write_string(sb, opts.separator)
		}

		strings.write_string(sb, opts.indent)
		if opts.show_offsets {
			isa.print_hex(sb, u64(offset), opts)
			strings.write_string(sb, ": ")
		}

		write_mnemonic(sb, inst.mnemonic, opts.uppercase)

		if inst.operand_count > 0 {
			strings.write_byte(sb, ' ')
			for slot in 0..<int(inst.operand_count) {
				if slot > 0 {
					strings.write_byte(sb, ',')
					if opts.space_after_comma {
						strings.write_byte(sb, ' ')
					}
				}
				write_operand(sb, &inst.ops[slot], &display, opts)
			}
		}
		strings.write_string(sb, opts.separator)
	}
	return .Out_Of_Memory if check.failed else nil
}

sbprintln :: proc(
	sb:           ^strings.Builder,
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (err: runtime.Allocator_Error) {
	sbprint(sb, instructions, inst_info, label_defs, tokens, options, label_names) or_return
	strings.write_byte(sb, '\n') or_return
	return
}

// =============================================================================
// Sink wrappers
// =============================================================================

print :: proc(
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (err: runtime.Allocator_Error) {
	sb := strings.builder_make(context.temp_allocator) or_return
	sbprint(&sb, instructions, inst_info, label_defs, tokens, options, label_names) or_return
	os.write_string(os.stdout, strings.to_string(sb))
	return
}

println :: proc(
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (err: runtime.Allocator_Error) {
	sb := strings.builder_make(context.temp_allocator) or_return
	sbprintln(&sb, instructions, inst_info, label_defs, tokens, options, label_names) or_return
	os.write_string(os.stdout, strings.to_string(sb))
	return
}

aprint :: proc(
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
	allocator := context.allocator,
) -> (res: string, err: runtime.Allocator_Error) #optional_allocator_error {
	sb := strings.builder_make(allocator) or_return
	return isa.print_result(&sb, sbprint(&sb, instructions, inst_info, label_defs, tokens, options, label_names))
}

aprintln :: proc(
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
	allocator := context.allocator,
) -> (res: string, err: runtime.Allocator_Error) #optional_allocator_error {
	sb := strings.builder_make(allocator) or_return
	return isa.print_result(&sb, sbprintln(&sb, instructions, inst_info, label_defs, tokens, options, label_names))
}

tprint :: proc(
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (res: string, err: runtime.Allocator_Error) #optional_allocator_error {
	sb := strings.builder_make(context.temp_allocator) or_return
	return isa.print_result(&sb, sbprint(&sb, instructions, inst_info, label_defs, tokens, options, label_names))
}

tprintln :: proc(
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (res: string, err: runtime.Allocator_Error) #optional_allocator_error {
	sb := strings.builder_make(context.temp_allocator) or_return
	return isa.print_result(&sb, sbprintln(&sb, instructions, inst_info, label_defs, tokens, options, label_names))
}

bprint :: proc(
	buf:          []u8,
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (res: string, err: runtime.Allocator_Error) #optional_allocator_error {
	sb := strings.builder_from_bytes(buf)
	err = sbprint(&sb, instructions, inst_info, label_defs, tokens, options, label_names)
	return strings.to_string(sb), err
}

bprintln :: proc(
	buf:          []u8,
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (res: string, err: runtime.Allocator_Error) #optional_allocator_error {
	sb := strings.builder_from_bytes(buf)
	err = sbprintln(&sb, instructions, inst_info, label_defs, tokens, options, label_names)
	return strings.to_string(sb), err
}

fprint :: proc(
	fd:           ^os.File,
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (err: runtime.Allocator_Error) {
	sb := strings.builder_make(context.temp_allocator) or_return
	sbprint(&sb, instructions, inst_info, label_defs, tokens, options, label_names) or_return
	os.write_string(fd, strings.to_string(sb))
	return
}

fprintln :: proc(
	fd:           ^os.File,
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (err: runtime.Allocator_Error) {
	sb := strings.builder_make(context.temp_allocator) or_return
	sbprintln(&sb, instructions, inst_info, label_defs, tokens, options, label_names) or_return
	os.write_string(fd, strings.to_string(sb))
	return
}

wprint :: proc(
	w:            io.Writer,
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (err: runtime.Allocator_Error) {
	sb := strings.builder_make(context.temp_allocator) or_return
	sbprint(&sb, instructions, inst_info, label_defs, tokens, options, label_names) or_return
	io.write_string(w, strings.to_string(sb))
	return
}

wprintln :: proc(
	w:            io.Writer,
	instructions: []Instruction,
	inst_info:    []Instruction_Info,
	label_defs:   []Label_Definition,
	tokens:       ^[dynamic]Token = nil,
	options:      ^Print_Options  = nil,
	label_names:  ^isa.Label_Names = nil,
) -> (err: runtime.Allocator_Error) {
	sb := strings.builder_make(context.temp_allocator) or_return
	sbprintln(&sb, instructions, inst_info, label_defs, tokens, options, label_names) or_return
	io.write_string(w, strings.to_string(sb))
	return
}

// =============================================================================
// Internal: token-by-token writers
// =============================================================================

@(private="file")
write_mnemonic :: proc(sb: ^strings.Builder, m: Mnemonic, uppercase: bool) {
	// No disambiguator overrides any more: the enum holds assembler
	// mnemonics, and the ISA-variant encodings that used to need a suffix
	// (pre-R6 vs R6 MUL, the PS2 MMI MADD, the PS1 GTE OP) are now forms of
	// one mnemonic, picked by operand shape or by the caller's Feature_Set.
	name, ok := reflect.enum_name_from_value(m)
	if !ok {
		strings.write_string(sb, "<?>")
		return
	}
	// Underscores become dots -- except in MSA, which spells the sign
	// qualifier with an underscore and only the element size with a dot:
	// `adds_s.b`, `max_s.h`, `copy_u.w`. An assembler rejects `adds.s.b`.
	// Nothing in the NAME distinguishes the two: MSA's ADDS_S_D and the FP
	// convert CVT_S_D have the same shape and need opposite treatment, so
	// the family has to come from the form's feature. Only the LAST
	// underscore is a dot for MSA; every underscore is a dot elsewhere.
	dot_only_last := is_msa(m)
	last_underscore := -1
	if dot_only_last {
		for i in 0..<len(name) {
			if name[i] == '_' { last_underscore = i }
		}
	}
	for i in 0..<len(name) {
		c := name[i]
		if c == '_' && (!dot_only_last || i == last_underscore) {
			strings.write_byte(sb, '.')
		} else if c == '_' {
			strings.write_byte(sb, '_')
		} else if !uppercase && c >= 'A' && c <= 'Z' {
			strings.write_byte(sb, c + 32)
		} else {
			strings.write_byte(sb, c)
		}
	}
}

// Is this mnemonic an MSA (MIPS SIMD) instruction? Read off the form table
// rather than the name, which cannot tell MSA apart from the FP converts.
@(private="file", require_results)
is_msa :: proc(m: Mnemonic) -> bool {
	r := ENCODE_RUNS[u16(m)]
	if r.count == 0 { return false }
	return ENCODE_FORMS[r.start].feature == .MSA
}

@(private="file")
write_register :: proc(sb: ^strings.Builder, r: Register, uppercase: bool) {
	if r == NONE {
		strings.write_string(sb, "<none>")
		return
	}
	cls := reg_class(r)
	hw  := reg_hw(r)

	// HI/LO have no `$` prefix in canonical syntax.
	if cls == REG_HILO {
		switch hw {
		case 0: strings.write_string(sb, uppercase ? "HI"  : "hi")
		case 1: strings.write_string(sb, uppercase ? "LO"  : "lo")
		case 2: strings.write_string(sb, uppercase ? "HI1" : "hi1")
		case 3: strings.write_string(sb, uppercase ? "LO1" : "lo1")
		}
		return
	}

	strings.write_byte(sb, '$')
	switch cls {
	case REG_GPR:
		name := GPR_NAMES_ABI[hw]
		if uppercase {
			for i in 0..<len(name) {
				c := name[i]
				if c >= 'a' && c <= 'z' {
					strings.write_byte(sb, c - 32)
				} else {
					strings.write_byte(sb, c)
				}
			}
		} else {
			strings.write_string(sb, name)
		}
	case REG_FPR:
		strings.write_byte(sb, uppercase ? 'F' : 'f')
		write_decimal_u32(sb, u32(hw))
	case REG_FCR:
		strings.write_string(sb, uppercase ? "FCR" : "fcr")
		write_decimal_u32(sb, u32(hw))
	case REG_MSA:
		strings.write_byte(sb, uppercase ? 'W' : 'w')
		write_decimal_u32(sb, u32(hw))
	case:
		// CP0/CP2D/CP2C/VFPU printed numerically for now.
		write_decimal_u32(sb, u32(hw))
	}
}

@(private="file")
write_operand :: proc(
	sb:      ^strings.Builder,
	op:      ^Operand,
	display: ^isa.Label_Display,
	opts:    ^Print_Options,
) {
	switch op.kind {
	case .NONE:
		// Shouldn't appear inside operand_count, but harmless.

	case .REGISTER:
		write_register(sb, op.reg, opts.uppercase)

	case .IMMEDIATE:
		write_signed_decimal(sb, op.immediate)

	case .MEMORY:
		write_signed_decimal(sb, i64(op.mem.disp))
		strings.write_byte(sb, '(')
		write_register(sb, op.mem.base, opts.uppercase)
		strings.write_byte(sb, ')')

	case .RELATIVE:
		target := u32(op.relative)
		if isa.label_display_at(display, target) {
			isa.label_display_write(display, sb, target, opts.label_prefix)
		} else {
			// No label discovered at this target -- fall back to absolute hex.
			isa.print_hex(sb, u64(target), opts)
		}
	}
}

@(private="file")
write_decimal_u32 :: proc(sb: ^strings.Builder, v: u32) {
	if v == 0 {
		strings.write_byte(sb, '0')
		return
	}
	buf: [10]u8
	i := 0
	n := v
	for n > 0 {
		buf[i] = '0' + u8(n % 10)
		n /= 10
		i += 1
	}
	for j := i - 1; j >= 0; j -= 1 {
		strings.write_byte(sb, buf[j])
	}
}

@(private="file")
write_signed_decimal :: proc(sb: ^strings.Builder, v: i64) {
	if v < 0 {
		strings.write_byte(sb, '-')
		// Avoid i64.min overflow by going through u64.
		n := u64(-(v + 1)) + 1
		write_decimal_u64(sb, n)
	} else {
		write_decimal_u64(sb, u64(v))
	}
}

@(private="file")
write_decimal_u64 :: proc(sb: ^strings.Builder, v: u64) {
	if v == 0 {
		strings.write_byte(sb, '0')
		return
	}
	buf: [20]u8
	i := 0
	n := v
	for n > 0 {
		buf[i] = '0' + u8(n % 10)
		n /= 10
		i += 1
	}
	for j := i - 1; j >= 0; j -= 1 {
		strings.write_byte(sb, buf[j])
	}
}
