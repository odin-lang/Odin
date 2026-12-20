// NOTE(bill): `-minimum-glibc-version:<major>.<minor>` makes a Linux build run on any glibc at or above that version,
// whichever glibc the build host has:
//
//   * every glibc reference is pinned with `.symver` to the newest version at or below the floor (llvm_backend.cpp)
//   * an executable starts through Odin's own `_start`, whose `__libc_start_main` is pinned like the rest,
//     instead of the host's `Scrt1.o`, which needs `__libc_start_main@GLIBC_2.34` on a glibc 2.34+ host
//   * a glibc binding with no version at or below the floor is a compile-time error (checker.cpp)
//   * after the link, every glibc version the output needs is checked against the floor (linker.cpp)
//   * libcrypt counts as glibc: it was part of glibc until 2.39, and libxcrypt's `libcrypt.so.1` keeps its versions.
//     It links by that name, never as libxcrypt's `libcrypt.so.2`, which has none of them (linker.cpp)
//
// The versions come from glibc's own `*.abilist` files, through `src/gen/glibc_abi.cpp`.

struct GlibcAbiVersion {
	u32 version; // 2.2.5 is 20205
	u16 name;    // where its name starts in glibc_abi_names
	u16 libs;    // the `GlibcLib` libraries that exported it, in any release read
};

struct GlibcAbiArch {
	u32                          base_version;
	Slice<GlibcAbiVersion const> versions; // sorted by name, then version
};

// A version node with no symbols, such as `GLIBC_ABI_DT_RELR`, which a link can still need
struct GlibcAbiMarker {
	char const *name;
	u32         version; // the first release that has it
};

#include "glibc_abi_tables.cpp"

// The oldest floor accepted. glibc 2.17 is arm64's base version, and the release that moved `clock_gettime` into libc
#define GLIBC_OLDEST_MINIMUM_VERSION 21700

// The `GlibcLib` bits of every version pinned, which say what the link needs below glibc 2.34 (linker.cpp)
gb_global u16 glibc_pinned_libs;

gb_internal bool glibc_version_is_given(void) {
	return build_context.minimum_glibc_version != 0;
}

// An executable starts through Odin's own `_start` (`glibc_start_asm`), unless -chain-loader gives it another, which
// starts libc through the system's dynamic loader (base/runtime/entry_chain_loader_linux.odin)
gb_internal bool glibc_has_own_start(void) {
	return glibc_version_is_given() && build_context.build_mode == BuildMode_Executable && !build_context.no_crt && !build_context.chain_loader;
}

// "2.2.5" -> 20205: from two to `max_parts` numbers, each below 100
gb_internal bool glibc_parse_version(String s, isize max_parts, u32 *version_) {
	u32 parts[3] = {};
	isize count = 1;
	isize digits = 0;
	for (isize i = 0; i < s.len; i++) {
		if (s[i] == '.' && digits != 0 && count < max_parts) {
			count += 1;
			digits = 0;
		} else if (gb_char_is_digit(s[i]) && parts[count-1] < 10) {
			parts[count-1] = parts[count-1]*10 + (s[i] - '0');
			digits += 1;
		} else {
			return false;
		}
	}
	if (count < 2 || digits == 0) {
		return false;
	}
	*version_ = parts[0]*10000 + parts[1]*100 + parts[2];
	return true;
}

// "GLIBC_2.2.5" -> 20205, a node with no symbols, such as "GLIBC_ABI_DT_RELR", -> the first release that has it,
// and anything else, such as "GLIBC_PRIVATE", -> 0
gb_internal u32 glibc_node_version(String node) {
	for (GlibcAbiMarker const &m : glibc_abi_markers) {
		if (node == make_string_c(m.name)) {
			return m.version;
		}
	}
	String prefix = str_lit("GLIBC_");
	u32 version = 0;
	if (string_starts_with(node, prefix)) {
		glibc_parse_version(substring(node, prefix.len, node.len), 3, &version);
	}
	return version;
}

// 20205 -> "2.2.5", 21700 -> "2.17"
gb_internal String glibc_version_to_string(u32 version) {
	u32 major = version / 10000;
	u32 minor = (version / 100) % 100;
	u32 patch = version % 100;
	char *buf = gb_alloc_array(temporary_allocator(), char, 16);
	if (patch != 0) {
		gb_snprintf(buf, 16, "%u.%u.%u", major, minor, patch);
	} else {
		gb_snprintf(buf, 16, "%u.%u", major, minor);
	}
	return make_string_c(buf);
}

// Parses and validates `-minimum-glibc-version`, which is `major.minor` only
gb_internal bool glibc_init_minimum_version(BuildContext *bc) {
	String s = bc->minimum_glibc_version_string;
	if (s.len == 0) {
		return true;
	}

	u32 version = 0;
	if (!glibc_parse_version(s, 2, &version) || version/10000 != 2) {
		gb_printf_err("-minimum-glibc-version:%.*s must be a glibc version as <major>.<minor>, such as 2.17\n", LIT(s));
		return false;
	}

	if (bc->metrics.os != TargetOs_linux) {
		gb_printf_err("-minimum-glibc-version is only for Linux targets, not %.*s\n", LIT(target_os_names[bc->metrics.os]));
		return false;
	}
	if (selected_subtarget == Subtarget_Android) {
		gb_printf_err("-minimum-glibc-version is not for -subtarget:android, whose libc is bionic; -minimum-os-version sets its API level\n");
		return false;
	}
	GlibcAbiArch table = glibc_abi_arch(bc->metrics.arch);
	if (table.versions.count == 0) {
		gb_printf_err("-minimum-glibc-version is not supported on %.*s\n", LIT(target_arch_names[bc->metrics.arch]));
		return false;
	}

	u32 oldest = gb_max(table.base_version, cast(u32)GLIBC_OLDEST_MINIMUM_VERSION);
	if (version < oldest) {
		gb_printf_err("-minimum-glibc-version:%.*s is older than glibc %.*s, the oldest supported on %.*s\n",
		              LIT(s), LIT(glibc_version_to_string(oldest)), LIT(target_arch_names[bc->metrics.arch]));
		return false;
	}
	if (version > GLIBC_ABI_NEWEST_VERSION) {
		gb_printf_err("-minimum-glibc-version:%.*s is newer than glibc %.*s, the newest this compiler knows\n",
		              LIT(s), LIT(glibc_version_to_string(GLIBC_ABI_NEWEST_VERSION)));
		return false;
	}

	bc->minimum_glibc_version = version;
	return true;
}

// A `system:` library that is part of glibc, as the linker names it: `system:pthread` is "pthread"
gb_internal bool glibc_is_library(String lib) {
	return lib == "c"       ||
	       lib == "m"       ||
	       lib == "pthread" ||
	       lib == "dl"      ||
	       lib == "rt"      ||
	       lib == "util"    ||
	       lib == "anl"     ||
	       lib == "crypt";
}

gb_internal String glibc_abi_name(GlibcAbiVersion const &v) {
	return make_string_c(glibc_abi_names + v.name);
}

// Every version of a glibc symbol on the target architecture, oldest first, and none when it is no glibc symbol
gb_internal Slice<GlibcAbiVersion const> glibc_symbol_versions(String name) {
	Slice<GlibcAbiVersion const> table = glibc_abi_arch(build_context.metrics.arch).versions;
	isize lo = 0, hi = table.count;
	while (lo < hi) {
		isize mid = lo + (hi-lo)/2;
		if (glibc_abi_name(table[mid]) < name) {
			lo = mid+1;
		} else {
			hi = mid;
		}
	}
	isize end = lo;
	while (end < table.count && glibc_abi_name(table[end]) == name) {
		end += 1;
	}
	return slice(table, lo, end);
}

// The newest version at or below the floor, which is the one to pin to: older versions of a symbol are
// compatibility shims that keep old behaviour, such as `memcpy@GLIBC_2.2.5` being `memmove`
gb_internal GlibcAbiVersion const *glibc_symbol_pin(Slice<GlibcAbiVersion const> versions, u32 floor) {
	GlibcAbiVersion const *pin = nullptr;
	for (GlibcAbiVersion const &v : versions) {
		if (v.version > floor) {
			break;
		}
		pin = &v;
	}
	return pin;
}

// Calls LLVM makes by itself when it lowers instructions and intrinsics. They are no declarations in the IR,
// so every module pins them
//
// NOTE(bill): not `__tls_get_addr`: it has one version on every architecture, and GNU ld only relaxes
// a thread-local access whose call names it plainly, not as `__tls_get_addr@GLIBC_2.3`
gb_global char const *const glibc_libcalls[] = {
	"memcpy", "memmove", "memset", "memcmp", "bcmp",
	"__stack_chk_fail",

	"fmod",      "fmodf",
	"sqrt",      "sqrtf",
	"sin",       "sinf",       "cos",       "cosf",       "tan",   "tanf",
	"sincos",    "sincosf",
	"asin",      "asinf",      "acos",      "acosf",      "atan",  "atanf", "atan2", "atan2f",
	"sinh",      "sinhf",      "cosh",      "coshf",      "tanh",  "tanhf",
	"pow",       "powf",
	"exp",       "expf",       "exp2",      "exp2f",      "exp10", "exp10f",
	"log",       "logf",       "log2",      "log2f",      "log10", "log10f",
	"fma",       "fmaf",
	"floor",     "floorf",     "ceil",      "ceilf",      "trunc", "truncf",
	"round",     "roundf",     "roundeven", "roundevenf",
	"rint",      "rintf",      "nearbyint", "nearbyintf",
	"lround",    "lroundf",    "llround",   "llroundf",
	"lrint",     "lrintf",     "llrint",    "llrintf",
	"fmin",      "fminf",      "fmax",      "fmaxf",
	"fminimum",  "fminimumf",  "fmaximum",  "fmaximumf",
	"fminimum_num", "fminimum_numf", "fmaximum_num", "fmaximum_numf",
	"ldexp",     "ldexpf",     "frexp",     "frexpf",     "modf",  "modff",
};

// Odin's own `_start` for an executable, which replaces the host's `Scrt1.o` (`-nostartfiles`):
//
//     __libc_start_main(main, argc, argv, init, fini, rtld_fini, stack_end)
//
// `__libc_start_main` is pinned like every other glibc reference. From glibc 2.34 on, `Scrt1.o` calls
// `__libc_start_main@GLIBC_2.34` with `init` set to nil, which older glibc cannot start.
//
//   * `init` is `_odin_glibc_init` (base:runtime), which runs `.init_array`. glibc before 2.34 ran the executable's
//     constructors only through `init`, and glibc 2.34 on calls a non-nil `init` instead of running them itself.
//     ld.so runs `.preinit_array` on every version.
//   * `fini` is nil. ld.so runs the executable's `.fini_array` when the program exits, on every version
//   * `rtld_fini` is what ld.so leaves in a register at the entry point
//   * `stack_end` is where the stack started: argc, then argv and envp
//
// The ABI of each architecture says what is in the registers and on the stack at the entry point.
//
// `-nostartfiles` drops `crtbegin.o` as well, so this also defines `__dso_handle`, which C and C++ code
// passes to `__cxa_atexit`, and `_IO_stdin_used`, which tells glibc that the program uses the current `FILE`
// (0x20001, csu/init.c).
gb_internal gbString glibc_start_asm(void) {
	TargetArchKind arch = build_context.metrics.arch;
	char const *code = nullptr;
	switch (arch) {
	case TargetArch_amd64:
		code =
			"\txorl %ebp, %ebp\n"                                 // the outermost frame
			"\tmovq %rdx, %r9\n"                                  // rtld_fini
			"\tmovq %rsp, %r10\n"                                 // argc, argv..., envp...
			"\tmovq (%r10), %rsi\n"                               // argc
			"\tleaq 8(%r10), %rdx\n"                              // argv
			"\tandq $-16, %rsp\n"
			"\tpushq %r10\n"                                      // keeps %rsp 16-byte aligned at the call
			"\tpushq %r10\n"                                      // stack_end, the seventh argument
			"\txorl %r8d, %r8d\n"                                 // fini
			"\tmovq _odin_glibc_init@GOTPCREL(%rip), %rcx\n"      // init
			"\tmovq main@GOTPCREL(%rip), %rdi\n"                  // main
			"\tcall *__libc_start_main@GOTPCREL(%rip)\n"
			"\thlt\n";
		break;

	case TargetArch_i386:
		code =
			"\txorl %ebp, %ebp\n"                                 // the outermost frame
			"\tmovl %esp, %edi\n"                                 // argc, argv..., envp...
			"\tmovl (%edi), %esi\n"                               // argc
			"\tleal 4(%edi), %ecx\n"                              // argv
			"\tandl $-16, %esp\n"
			"\tsubl $4, %esp\n"                                   // with seven arguments, %esp is 16-byte aligned at the call
			"\tcall 1f\n"
			"1:\tpopl %ebx\n"
			"\taddl $_GLOBAL_OFFSET_TABLE_+(.-1b), %ebx\n"
			"\tpushl %edi\n"                                      // stack_end
			"\tpushl %edx\n"                                      // rtld_fini
			"\tpushl $0\n"                                        // fini
			"\tpushl _odin_glibc_init@GOT(%ebx)\n"                // init
			"\tpushl %ecx\n"                                      // argv
			"\tpushl %esi\n"                                      // argc
			"\tpushl main@GOT(%ebx)\n"                            // main
			"\tcall *__libc_start_main@GOT(%ebx)\n"
			"\thlt\n";
		break;

	case TargetArch_arm64:
		code =
			"\tmov x29, #0\n"                                     // the outermost frame
			"\tmov x30, #0\n"
			"\tmov x5, x0\n"                                      // rtld_fini
			"\tmov x6, sp\n"                                      // stack_end: argc, argv..., envp...
			"\tldr x1, [x6]\n"                                    // argc
			"\tadd x2, x6, #8\n"                                  // argv
			"\tadrp x0, :got:main\n"                              // main
			"\tldr x0, [x0, :got_lo12:main]\n"
			"\tadrp x3, :got:_odin_glibc_init\n"                  // init
			"\tldr x3, [x3, :got_lo12:_odin_glibc_init]\n"
			"\tmov x4, #0\n"                                      // fini
			"\tbl __libc_start_main\n"
			"\tbrk #0\n";
		break;

	case TargetArch_arm32:
		// NOTE(bill): in ARM state, the PC reads as the address of the instruction plus 8
		code =
			"\tmov fp, #0\n"                                      // the outermost frame
			"\tmov lr, #0\n"
			"\tmov r4, sp\n"                                      // stack_end: argc, argv..., envp...
			"\tldr r1, [r4]\n"                                    // argc
			"\tadd r2, r4, #4\n"                                  // argv
			"\tbic r5, r4, #15\n"
			"\tsub sp, r5, #16\n"                                 // the three stack arguments and a pad: 8-byte aligned
			"\tstr r0, [sp, #4]\n"                                // rtld_fini
			"\tstr r4, [sp, #8]\n"                                // stack_end
			"\tmov r3, #0\n"
			"\tstr r3, [sp]\n"                                    // fini
			"\tldr r0, 3f\n"
			"1:\tadd r0, pc, r0\n"                                // main
			"\tldr r3, 4f\n"
			"2:\tadd r3, pc, r3\n"                                // init
			"\tbl __libc_start_main\n"
			"\tb .\n"                                             // `__libc_start_main` never returns
			"3:\t.word main - (1b + 8)\n"
			"4:\t.word _odin_glibc_init - (2b + 8)\n";
		break;

	case TargetArch_riscv64:
		// NOTE(bill): `gp` is set first, as the linker may have relaxed accesses in the executable to be relative to it
		code =
			".option push\n"
			".option norelax\n"
			"\tlla gp, __global_pointer$\n"
			".option pop\n"
			"\tli s0, 0\n"                                        // the outermost frame
			"\tli ra, 0\n"
			"\tmv a5, a0\n"                                       // rtld_fini
			"\tmv a6, sp\n"                                       // stack_end: argc, argv..., envp...
			"\tld a1, 0(a6)\n"                                    // argc
			"\taddi a2, a6, 8\n"                                  // argv
			"\tandi sp, sp, -16\n"
			"\tlla a0, main\n"                                    // main
			"\tlla a3, _odin_glibc_init\n"                        // init
			"\tli a4, 0\n"                                        // fini
			"\tcall __libc_start_main\n"
			"\tebreak\n";
		break;
	}
	GB_ASSERT(code != nullptr);

	gbString s = gb_string_make(heap_allocator(), ".pushsection .text\n");
	if (arch == TargetArch_arm32) {
		s = gb_string_appendc(s, ".arm\n"); // whichever instruction set the module asm starts in
	}
	s = gb_string_appendc(s,
		".globl _start\n"
		".type _start, %function\n"
		".p2align 4\n"
		"_start:\n");
	s = gb_string_appendc(s, code);
	s = gb_string_appendc(s,
		".size _start, .-_start\n"
		".popsection\n");

	int ptr_size = cast(int)build_context.metrics.ptr_size;
	s = gb_string_append_fmt(s,
		".pushsection .data.rel.ro,\"aw\"\n"
		".weak __dso_handle\n"
		".hidden __dso_handle\n"
		".type __dso_handle, %%object\n"
		".balign %d\n"
		"__dso_handle:\n"
		"\t.%dbyte __dso_handle\n"
		".size __dso_handle, %d\n"
		".popsection\n",
		ptr_size, ptr_size, ptr_size);

	return gb_string_appendc(s,
		".pushsection .rodata\n"
		".globl _IO_stdin_used\n"
		".type _IO_stdin_used, %object\n"
		".balign 4\n"
		"_IO_stdin_used:\n"
		"\t.4byte 0x20001\n"
		".size _IO_stdin_used, 4\n"
		".popsection\n");
}


////////////////////////////////////////////////////////////////
// Post-link check
//
// Reads the version needs of the output (`.gnu.version_r`), and the symbols that need each
// (`.dynsym` and `.gnu.version`), as the ELF gABI and the LSB's symbol versioning define them.
// This catches what the pins cannot see: C code in static archives, and the host toolchain's own libraries.

struct GlibcElfReader {
	u8 const *data;
	isize     size;
	bool      is_64;
	bool      ok;
};

gb_internal u64 glibc_elf_read(GlibcElfReader *r, u64 offset, isize size) {
	if (offset > cast(u64)r->size || cast(u64)size > cast(u64)r->size - offset) {
		r->ok = false;
		return 0;
	}
	u64 value = 0;
	for (isize i = size-1; i >= 0; i--) { // little-endian, which every architecture with a glibc table is
		value = (value << 8) | r->data[offset + i];
	}
	return value;
}

struct GlibcElfSection {
	u32 type;
	u64 offset;
	u64 size;
	u32 link;
};

// The section another one links to
gb_internal GlibcElfSection glibc_elf_section(GlibcElfReader *r, Array<GlibcElfSection> const &sections, u32 index) {
	if (index >= sections.count) {
		r->ok = false;
		return {};
	}
	return sections[index];
}

gb_internal String glibc_elf_string(GlibcElfReader *r, GlibcElfSection const &strtab, u64 index) {
	if (index >= strtab.size || strtab.offset + strtab.size > cast(u64)r->size) {
		r->ok = false;
		return {};
	}
	u8 const *start = r->data + strtab.offset + index;
	isize max = cast(isize)(strtab.size - index);
	isize len = 0;
	while (len < max && start[len] != 0) {
		len += 1;
	}
	return make_string(start, len);
}

struct GlibcVersionNeed {
	String file;
	String node;
	u32    version; // 0 when unknown, such as `GLIBC_PRIVATE` or libxcrypt's `XCRYPT_2.0`
	u16    index;   // what `.gnu.version` holds for the symbols that need it
};

// Returns false, after reporting it, when the output needs a glibc newer than the floor
gb_internal bool glibc_check_output_versions(String path) {
	gbFileContents fc = gb_file_read_contents(heap_allocator(), false, alloc_cstring(temporary_allocator(), path));
	if (fc.data == nullptr) {
		gb_printf_err("Error: could not read %.*s to check its glibc versions\n", LIT(path));
		return false;
	}
	defer (gb_file_free_contents(&fc));

	GlibcElfReader r = {cast(u8 const *)fc.data, fc.size, false, true};
	if (r.size < 0x34 || memcmp(r.data, "\x7f" "ELF", 4) != 0 || r.data[5] != 1 /*ELFDATA2LSB*/) {
		gb_printf_err("Error: %.*s is no little-endian ELF file, so its glibc versions cannot be checked\n", LIT(path));
		return false;
	}
	r.is_64 = r.data[4] == 2; // ELFCLASS64

	u64 shoff     = r.is_64 ? glibc_elf_read(&r, 0x28, 8) : glibc_elf_read(&r, 0x20, 4);
	u64 shentsize = glibc_elf_read(&r, r.is_64 ? 0x3a : 0x2e, 2);
	u64 shnum     = glibc_elf_read(&r, r.is_64 ? 0x3c : 0x30, 2);

	auto sections = array_make<GlibcElfSection>(heap_allocator(), 0, cast(isize)shnum);
	defer (array_free(&sections));
	for (u64 i = 0; i < shnum && r.ok; i++) {
		u64 sh = shoff + i*shentsize;
		GlibcElfSection s = {};
		s.type = cast(u32)glibc_elf_read(&r, sh+4, 4);
		if (r.is_64) {
			s.offset = glibc_elf_read(&r, sh+24, 8);
			s.size   = glibc_elf_read(&r, sh+32, 8);
			s.link   = cast(u32)glibc_elf_read(&r, sh+40, 4);
		} else {
			s.offset = glibc_elf_read(&r, sh+16, 4);
			s.size   = glibc_elf_read(&r, sh+20, 4);
			s.link   = cast(u32)glibc_elf_read(&r, sh+24, 4);
		}
		array_add(&sections, s);
	}

	u32 const SHT_DYNSYM      = 11;
	u32 const SHT_GNU_verneed = 0x6ffffffe;
	u32 const SHT_GNU_versym  = 0x6fffffff;

	GlibcElfSection *verneed = nullptr, *versym = nullptr, *dynsym = nullptr;
	for (GlibcElfSection &s : sections) {
		switch (s.type) {
		case SHT_GNU_verneed: verneed = &s; break;
		case SHT_GNU_versym:  versym  = &s; break;
		case SHT_DYNSYM:      dynsym  = &s; break;
		}
	}
	if (verneed == nullptr) {
		return r.ok; // no versioned references at all
	}

	u32 floor = build_context.minimum_glibc_version;
	auto too_new = array_make<GlibcVersionNeed>(heap_allocator());
	defer (array_free(&too_new));

	// Every offset only moves forward and every read is bounds checked, so a malformed chain ends in `!r.ok`
	GlibcElfSection strtab = glibc_elf_section(&r, sections, verneed->link);
	for (u64 vn = verneed->offset; r.ok; /**/) {
		u64 vn_cnt  = glibc_elf_read(&r, vn+2, 2);
		u64 vn_file = glibc_elf_read(&r, vn+4, 4);
		u64 vn_aux  = glibc_elf_read(&r, vn+8, 4);
		u64 vn_next = glibc_elf_read(&r, vn+12, 4);
		String file = glibc_elf_string(&r, strtab, vn_file);

		u64 vna = vn + vn_aux;
		for (u64 j = 0; r.ok && j < vn_cnt; j++) {
			u64 vna_other = glibc_elf_read(&r, vna+6, 2);
			u64 vna_name  = glibc_elf_read(&r, vna+8, 4);
			u64 vna_next  = glibc_elf_read(&r, vna+12, 4);
			String node = glibc_elf_string(&r, strtab, vna_name);
			if (string_starts_with(node, str_lit("GLIBC_"))) {
				u32 version = glibc_node_version(node);
				if (version == 0 || version > floor) {
					array_add(&too_new, GlibcVersionNeed{file, node, version, cast(u16)vna_other});
				}
			} else if (string_starts_with(file, str_lit("libcrypt.so"))) {
				array_add(&too_new, GlibcVersionNeed{file, node, 0, cast(u16)vna_other});
			}
			if (vna_next == 0) {
				break;
			}
			vna += vna_next;
		}
		if (vn_next == 0) {
			break;
		}
		vn += vn_next;
	}
	if (!r.ok) {
		gb_printf_err("Error: %.*s has malformed version sections, so its glibc versions cannot be checked\n", LIT(path));
		return false;
	}
	if (too_new.count == 0) {
		return true;
	}

	GlibcElfSection dynstr = {};
	u64 const sym_size = r.is_64 ? 24 : 16; // Elf64_Sym and Elf32_Sym
	u64 sym_count = 0;
	if (dynsym != nullptr && versym != nullptr) {
		dynstr    = glibc_elf_section(&r, sections, dynsym->link);
		sym_count = gb_min(dynsym->size / sym_size, versym->size / 2);
	}

	gb_printf_err("Error: %.*s needs a glibc newer than -minimum-glibc-version:%.*s\n",
	              LIT(path), LIT(build_context.minimum_glibc_version_string));
	for (GlibcVersionNeed const &need : too_new) {
		if (need.node == "GLIBC_PRIVATE") {
			gb_printf_err("\t%.*s (%.*s), glibc's internals, which change with every release:", LIT(need.node), LIT(need.file));
		} else if (!string_starts_with(need.node, str_lit("GLIBC_"))) {
			gb_printf_err("\t%.*s (%.*s), libxcrypt's own, which glibc's libcrypt never had:", LIT(need.node), LIT(need.file));
		} else if (need.version == 0) {
			gb_printf_err("\t%.*s (%.*s), unknown to this compiler:", LIT(need.node), LIT(need.file));
		} else {
			gb_printf_err("\t%.*s (%.*s), glibc %.*s:", LIT(need.node), LIT(need.file), LIT(glibc_version_to_string(need.version)));
		}

		isize printed = 0;
		for (u64 i = 1; r.ok && i < sym_count; i++) {
			u64 index = glibc_elf_read(&r, versym->offset + i*2, 2) & 0x7fff;
			if (index != need.index) {
				continue;
			}
			u64 st_name = glibc_elf_read(&r, dynsym->offset + i*sym_size, 4);
			String name = glibc_elf_string(&r, dynstr, st_name);
			gb_printf_err("%s %.*s", printed == 0 ? "" : ",", LIT(name));
			printed += 1;
		}
		if (printed == 0) {
			gb_printf_err(" no symbol, the link itself needs it");
		}
		gb_printf_err("\n");
	}
	return false;
}
