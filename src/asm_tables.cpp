enum AsmRegClass : u8 {
	AsmRegClass_Unknown,
	AsmRegClass_Integer,
	AsmRegClass_Float,
	AsmRegClass_Vector,
	AsmRegClass_Mask,

	AsmRegClass_COUNT
};

gb_global String const asm_reg_class_strings[AsmRegClass_COUNT] = {
	str_lit("unknown"),
	str_lit("integer"),
	str_lit("float"),
	str_lit("vector"),
	str_lit("mask"),
};

gb_global String const asm_reg_class_strings_with_article[AsmRegClass_COUNT] = {
	str_lit("an unknown"),
	str_lit("an integer"),
	str_lit("a float"),
	str_lit("a vector"),
	str_lit("a mask"),
};

enum AsmOperandKind : u8 {
	AsmOperand_Invalid,
	AsmOperand_Register,
	AsmOperand_Memory,
	AsmOperand_Register_Or_Memory,
	AsmOperand_Immediate,
	AsmOperand_Label,
	AsmOperand_RegisterGroup,
	AsmOperand_Lane,
	AsmOperand_RegisterShift,

	AsmOperand_COUNT
};

gb_global String const asm_operand_kind_strings[AsmOperand_COUNT] = {
	str_lit(""),
	str_lit("register"),
	str_lit("memory"),
	str_lit("register or memory"),
	str_lit("immediate"),
	str_lit("label"),
	str_lit("register group"),
	str_lit("lane"),
	str_lit("register shift"),
};

gb_global String const asm_operand_kind_expected_strings[AsmOperand_COUNT] = {
	str_lit(""),
	str_lit("a register"),
	str_lit("a memory"),
	str_lit("a register or memory"),
	str_lit("an immediate"),
	str_lit("a label"),
	str_lit("a register group"),
	str_lit("a lane"),
	str_lit("a register shift"),
};

enum AsmOperandConstraintKind : u32 {
	AsmOperandConstraint_None = 0,
	AsmOperandConstraint_ShiftCount,     // integer const must satisfy 0 <= v < width
	AsmOperandConstraint_NonZeroDivisor, // integer const must be != 0

	AsmOperandConstraint_COUNT
};


struct AsmOperandConstraint {
	AsmOperandConstraintKind kind;
	i32 width_operand; // ShiftCount
};

// NOTE(Jeroen): On riscv64, glibc and musl define these as plain integer macros, which break the REG_* table enums.
// On x86 they're enum constants with self-referencing macros, which the struct-scoped enums shadow harmlessly.
#undef REG_PC
#undef REG_RA
#undef REG_SP
#undef REG_TP
#undef REG_S0
#undef REG_S1
#undef REG_A0
#undef REG_S2

#include "asm_tables_amd64.cpp"
#include "asm_tables_riscv.cpp"
#include "asm_tables_arm64.cpp"

gb_internal bool asm_amd64_is_mode_32(void) {
	return build_context.metrics.arch == TargetArch_i386;
}

gb_internal bool asm_amd64_form_default_64(Asm_amd64::Encoding const &form) {
	return ((form.flags>>10u)&1) != 0;
}

gb_internal Asm_amd64::OperandType asm_amd64_mode_slot(Asm_amd64::Encoding const &form, Asm_amd64::OperandType slot) {
	if (asm_amd64_is_mode_32() && asm_amd64_form_default_64(form)) {
		switch (slot) {
		case Asm_amd64::OP_R64:  return Asm_amd64::OP_R32;
		case Asm_amd64::OP_RM64: return Asm_amd64::OP_RM32;
		}
	}
	return slot;
}

gb_internal bool asm_amd64_form_exists_in_mode(Asm_amd64::Encoding const &form) {
	bool force_rex_w  = ((form.flags>>11u)&1) != 0;
	bool mode_32_only = ((form.flags>>17u)&1) != 0;
	u32  addr_size    = (form.flags>>18u)&3;
	if (!asm_amd64_is_mode_32()) {
		switch (form.mnemonic) {
		case Asm_amd64::M_PUSHFD:
		case Asm_amd64::M_POPFD:
		case Asm_amd64::M_INTO:
		case Asm_amd64::M_ARPL:
		case Asm_amd64::M_BOUND:
			return false;
		case Asm_amd64::M_INVPCID:
			if (form.ops[0] == Asm_amd64::OP_R32) {
				return false;
			}
			break;
		}
		return !mode_32_only;
	}
	if (force_rex_w || addr_size == 3) {
		return false;
	}
	switch (form.mnemonic) {
	case Asm_amd64::M_PUSHFQ:
	case Asm_amd64::M_POPFQ:
	case Asm_amd64::M_RDFSBASE:
	case Asm_amd64::M_RDGSBASE:
	case Asm_amd64::M_WRFSBASE:
	case Asm_amd64::M_WRGSBASE:
	case Asm_amd64::M_SWAPGS:
	case Asm_amd64::M_RMPUPDATE:
	case Asm_amd64::M_RMPADJUST:
	case Asm_amd64::M_PSMASH:
		return false;
	}
	for (Asm_amd64::OperandType slot : form.ops) {
		switch (asm_amd64_mode_slot(form, slot)) {
		case Asm_amd64::OP_R64:
		case Asm_amd64::OP_RM64:
		case Asm_amd64::OP_IMM64:
		case Asm_amd64::OP_RAX_IMPL:
		case Asm_amd64::OP_MOFFS64:
		case Asm_amd64::OP_PTR16_64:
		case Asm_amd64::OP_M16_64:
			return false;
		}
	}
	return true;
}

template <typename AsmCtx>
gb_internal char const *asm_reg_bit_spelling(AsmCtx *asm_ctx, u16 bit) {
	return asm_ctx->clobber_reg_bit_name(bit);
}
gb_internal char const *asm_reg_bit_spelling(Asm_amd64 *asm_ctx, u16 bit) {
	if (asm_amd64_is_mode_32()) {
		switch (bit) {
		case Asm_amd64::ClobberReg_RAX: return "eax";
		case Asm_amd64::ClobberReg_RBX: return "ebx";
		case Asm_amd64::ClobberReg_RCX: return "ecx";
		case Asm_amd64::ClobberReg_RDX: return "edx";
		case Asm_amd64::ClobberReg_RSI: return "esi";
		case Asm_amd64::ClobberReg_RDI: return "edi";
		case Asm_amd64::ClobberReg_RSP: return "esp";
		case Asm_amd64::ClobberReg_RBP: return "ebp";
		}
	}
	return asm_ctx->clobber_reg_bit_name(bit);
}

gb_internal bool asm_amd64_register_exists_in_mode(Asm_amd64::Register r) {
	if (!asm_amd64_is_mode_32()) {
		return true;
	}
	if (r == Asm_amd64::REG_RIP) {
		return false;
	}
	u16 code = Asm_amd64::register_codes[r];
	u16 num  = code & 0xFF;
	switch (code & 0xFF00) {
	case Asm_amd64::REG_CLASS_GPR64:
		return false;
	case Asm_amd64::REG_CLASS_GPR32:
	case Asm_amd64::REG_CLASS_GPR16:
	case Asm_amd64::REG_CLASS_XMM:
	case Asm_amd64::REG_CLASS_YMM:
	case Asm_amd64::REG_CLASS_ZMM:
		return num < 8;
	case Asm_amd64::REG_CLASS_GPR8:
		return num < 4;
	case Asm_amd64::REG_CLASS_CR:
		return num != 8;
	}
	return true;
}

void init_asm_tables(i64 word_size_bytes) {
	g_asm_amd64.init(word_size_bytes*8);
	g_asm_riscv.init(word_size_bytes*8);
	g_asm_arm64.init(word_size_bytes*8);
}