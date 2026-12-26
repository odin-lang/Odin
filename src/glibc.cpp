// NOTE(bill): `-minimum-glibc-version:<major>.<minor>` makes a Linux build run on any glibc at or above that version,
// whichever glibc the build host has:
//
//   * every glibc reference is pinned with `.symver` to the newest version the floor's release has (llvm_backend.cpp)
//   * an executable starts through Odin's own `_start`, whose `__libc_start_main` is pinned like the rest,
//     instead of the host's `Scrt1.o`, which needs `__libc_start_main@GLIBC_2.34` on a glibc 2.34+ host
//   * a glibc binding the floor's release has no version of is a compile-time error (checker.cpp)
//   * the link sees glibc through stub libraries for the floor, not the host's, so a reference the pins cannot see,
//     such as one from C code in a static archive, gets the floor's version too (glibc_write_stub_libraries)
//   * below 2.33, base:runtime defines `stat` and the others that `libc_nonshared.a` held until then, which C code
//     built with a newer glibc calls as functions (glibc_stat_wrappers)
//   * after the link, every glibc version the output needs is checked against the floor (linker.cpp)
//   * libcrypt counts as glibc: it was part of glibc until 2.39, and libxcrypt's `libcrypt.so.1` keeps its versions.
//     Its stub is `libcrypt.so.1`, never libxcrypt's `libcrypt.so.2`, which has none of them
//
// The versions, the sizes of the data objects, and the libraries that export them in each release come from glibc's
// own `*.abilist` files, through `src/gen/glibc_abi.cpp`.

// A row of the generated table: symbols that the same architectures have at the same version, in the same libraries
struct GlibcAbiRow {
	u32         arches;     // bit per entry of glibc_abi_arches
	u32         version;    // 2.2.5 is 20205. An architecture whose first glibc is newer has that version instead
	u16         size;       // a data object's size, which a copy relocation of it takes from the stub libraries, or 0
	u16         libs;       // the `GlibcLib` libraries that export them in the first release with the version
	u32         moved;      // the release that changed those, as 2.34 moved `pthread_create` into libc, or 0
	u16         moved_libs; // the libraries from `moved` on
	char const *names;      // separated by spaces
};

struct GlibcAbiArch {
	TargetArchKind arch;
	u32            base_version; // of its first glibc
};

// A version node with no symbols, such as `GLIBC_ABI_DT_RELR`, which a link can still need
struct GlibcAbiMarker {
	char const *name;
	u32         version; // the first release that has it
};

#include "glibc_abi_tables.cpp"
#include "glibc_version.cpp"

// The oldest floor accepted. glibc 2.17 is arm64's base version, and the release that moved `clock_gettime` into libc
#define GLIBC_OLDEST_MINIMUM_VERSION 21700

gb_internal bool glibc_version_is_given(void) {
	return build_context.minimum_glibc_version != 0;
}

// An executable starts through Odin's own `_start`: `glibc_start_asm`'s with a floor, and `chain_loader_start_asm`'s
// with -chain-loader, which starts libc through the system's dynamic loader (base/runtime/entry_chain_loader_linux.odin)
gb_internal bool glibc_has_own_start(void) {
	return build_context.chain_loader || (glibc_version_is_given() && build_context.build_mode == BuildMode_Executable && !build_context.no_crt);
}

// "GLIBC_2.2.5" -> 20205, a node with no symbols, such as "GLIBC_ABI_DT_RELR", -> the first release that has it,
// and anything else, such as "GLIBC_PRIVATE", -> 0
gb_internal u32 glibc_node_version(String node) {
	for (GlibcAbiMarker const &m : glibc_abi_markers) {
		if (node == make_string_c(m.name)) {
			return m.version;
		}
	}
	return glibc_parse_node(node);
}

// 20205 -> "2.2.5", 21700 -> "2.17"
gb_internal String glibc_version_to_string(u32 version) {
	u32 patch = version % 100;
	char *buf = gb_alloc_array(temporary_allocator(), char, 16);
	gb_snprintf(buf, 16, patch != 0 ? "%u.%u.%u" : "%u.%u", version/10000, (version/100) % 100, patch);
	return make_string_c(buf);
}

// A version of a symbol on the target's architecture, as the floor's release has it
struct GlibcSymbol {
	String name;
	u32    version;
	u32    since; // the first release that has it in a library, which every later one keeps (gen/glibc_abi.cpp)
	u16    libs;  // the `GlibcLib` libraries that export it, none before `since`
	u16    size;  // a data object's size, 0 for a function
};

// By name, then newest version first. The checker, the pins, and the stub libraries all go by these: a version the
// checker accepts is one the pins bind and the stubs export
gb_global Array<GlibcSymbol> glibc_symbols;

gb_internal void glibc_init_symbols(u32 arch_bit, u32 base_version, u32 floor) {
	glibc_symbols = array_make<GlibcSymbol>(heap_allocator(), 0, 1<<12);
	for (GlibcAbiRow const &row : glibc_abi_rows) {
		if ((row.arches & arch_bit) == 0) {
			continue;
		}
		GlibcSymbol s = {};
		s.version = gb_max(row.version, base_version);
		s.since   = row.libs != 0 ? s.version : row.moved;
		s.size    = row.size;
		if (s.since <= floor) {
			s.libs = row.moved != 0 && row.moved <= floor ? row.moved_libs : row.libs;
		}
		String_Iterator names = {make_string_c(row.names)};
		while (string_split_iterator_next(&names, ' ', &s.name)) {
			array_add(&glibc_symbols, s);
		}
	}
	natural_merge_sort(glibc_symbols.data, glibc_symbols.count, [](GlibcSymbol const &x, GlibcSymbol const &y) -> int {
		int cmp = string_compare(x.name, y.name);
		return cmp != 0 ? cmp : u64_cmp(y.version, x.version);
	});
}

// Parses and validates `-minimum-glibc-version`, which is `major.minor` only
gb_internal bool glibc_init_minimum_version(BuildContext *bc) {
	String s = bc->minimum_glibc_version_string;
	if (s.len == 0) {
		return true;
	}

	u32 version = glibc_parse_version(s, 2);
	if (version/10000 != 2) {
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
	isize arch = 0;
	while (arch < gb_count_of(glibc_abi_arches) && glibc_abi_arches[arch].arch != bc->metrics.arch) {
		arch += 1;
	}
	if (arch == gb_count_of(glibc_abi_arches)) {
		gb_printf_err("-minimum-glibc-version is not supported on %.*s\n", LIT(target_arch_names[bc->metrics.arch]));
		return false;
	}

	u32 base   = glibc_abi_arches[arch].base_version;
	u32 oldest = gb_max(base, cast(u32)GLIBC_OLDEST_MINIMUM_VERSION);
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
	glibc_init_symbols(1u << arch, base, version);
	return true;
}

struct GlibcLibrary {
	char const *name;   // as the linker names it: `system:pthread` is "pthread"
	char const *soname;
};

// In the order of the `GlibcLib` bits. ld.so has an architecture's own name (glibc_stub_target)
gb_global GlibcLibrary const glibc_libraries[] = {
	{"c",       "libc.so.6"},
	{"m",       "libm.so.6"},
	{nullptr,   nullptr},
	{"pthread", "libpthread.so.0"},
	{"dl",      "libdl.so.2"},
	{"rt",      "librt.so.1"},
	{"util",    "libutil.so.1"},
	{"anl",     "libanl.so.1"},
	{"crypt",   "libcrypt.so.1"},
};

// The libraries glibc 2.34 moved into libc
gb_global u16 const GLIBC_LIBS_MOVED_INTO_LIBC = GlibcLib_pthread | GlibcLib_dl | GlibcLib_rt | GlibcLib_util | GlibcLib_anl;

// A `system:` library that is part of glibc
gb_internal bool glibc_is_library(String lib) {
	for (GlibcLibrary const &l : glibc_libraries) {
		if (l.name != nullptr && lib == make_string_c(l.name)) {
			return true;
		}
	}
	return false;
}

// Every version of a glibc symbol on the target architecture, newest first, and none when it is no glibc symbol
gb_internal Slice<GlibcSymbol> glibc_symbol_versions(String name) {
	isize lo = 0, hi = glibc_symbols.count;
	while (lo < hi) {
		isize mid = lo + (hi-lo)/2;
		if (glibc_symbols[mid].name < name) {
			lo = mid+1;
		} else {
			hi = mid;
		}
	}
	isize end = lo;
	while (end < glibc_symbols.count && glibc_symbols[end].name == name) {
		end += 1;
	}
	return slice(slice_from_array(glibc_symbols), lo, end);
}

// The newest version the floor's release has, which is the one to pin to: older versions of a symbol are
// compatibility shims that keep old behaviour, such as `memcpy@GLIBC_2.2.5` being `memmove`
gb_internal GlibcSymbol const *glibc_symbol_pin(Slice<GlibcSymbol> versions) {
	for (GlibcSymbol const &s : versions) {
		if (s.libs != 0) {
			return &s;
		}
	}
	return nullptr;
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

// The functions `libc_nonshared.a` held before glibc 2.33, which base:runtime defines below a 2.33 floor
// (glibc_stat_linux.odin). They are hidden, as glibc's own were: a shared library never exports them
gb_global char const *const glibc_stat_wrappers[] = {
	"stat", "fstat", "lstat", "fstatat", "stat64", "fstat64", "lstat64", "fstatat64", "mknod", "mknodat",
};

// A function of module asm, whose code is `code` then `more_code`
gb_internal gbString glibc_asm_function(gbString s, char const *name, char const *code, char const *more_code = "") {
	return gb_string_append_fmt(s,
		".pushsection .text\n"
		".globl %s\n"
		".hidden %s\n"
		".type %s, %%function\n"
		".p2align 4\n"
		"%s:\n"
		"%s%s"
		".size %s, .-%s\n"
		".popsection\n",
		name, name, name, name, code, more_code, name, name);
}

// How the two entry points that call `__libc_start_main` begin (glibc_start_asm, chain_loader_start_asm): every
// argument but `main` and `init`, from what the architecture's ABI has in registers and on the stack there
gb_global char const glibc_entry_asm_amd64[] =
	"\txorl %ebp, %ebp\n"                                 // the outermost frame
	"\tmovq %rdx, %r9\n"                                  // rtld_fini
	"\tmovq %rsp, %r10\n"                                 // argc, argv..., envp...
	"\tmovq (%r10), %rsi\n"                               // argc
	"\tleaq 8(%r10), %rdx\n"                              // argv
	"\tandq $-16, %rsp\n"
	"\tpushq %r10\n"                                      // keeps %rsp 16-byte aligned at the call
	"\tpushq %r10\n"                                      // stack_end, the seventh argument
	"\txorl %r8d, %r8d\n";                                // fini

gb_global char const glibc_entry_asm_arm64[] =
	"\tmov x29, #0\n"                                     // the outermost frame
	"\tmov x30, #0\n"
	"\tmov x5, x0\n"                                      // rtld_fini
	"\tmov x6, sp\n"                                      // stack_end: argc, argv..., envp...
	"\tldr x1, [x6]\n"                                    // argc
	"\tadd x2, x6, #8\n"                                  // argv
	"\tmov x4, #0\n";                                     // fini

// `-nostartfiles` drops `crtbegin.o` as well, so an executable with its own `_start` also defines `__dso_handle`,
// which C and C++ code passes to `__cxa_atexit`, and `_IO_stdin_used`, which tells glibc that the program uses the
// current `FILE` (0x20001, csu/init.c)
gb_global char const glibc_asm_crt_symbols[] =
	".pushsection .data.rel.ro,\"aw\"\n"
	".weak __dso_handle\n"
	".hidden __dso_handle\n"
	".type __dso_handle, %object\n"
	".balign 8\n"
	"__dso_handle:\n"
	"\t.dc.a __dso_handle\n"                               // the size of an address
	".size __dso_handle, .-__dso_handle\n"
	".popsection\n"
	".pushsection .rodata\n"
	".globl _IO_stdin_used\n"
	".type _IO_stdin_used, %object\n"
	".balign 4\n"
	"_IO_stdin_used:\n"
	"\t.4byte 0x20001\n"
	".size _IO_stdin_used, 4\n"
	".popsection\n";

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
gb_internal gbString glibc_start_asm(void) {
	TargetArchKind arch = build_context.metrics.arch;
	char const *entry = "";
	char const *code  = nullptr;
	switch (arch) {
	case TargetArch_amd64:
		entry = glibc_entry_asm_amd64;
		code =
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
		entry = glibc_entry_asm_arm64;
		code =
			"\tadrp x0, :got:main\n"                              // main
			"\tldr x0, [x0, :got_lo12:main]\n"
			"\tadrp x3, :got:_odin_glibc_init\n"                  // init
			"\tldr x3, [x3, :got_lo12:_odin_glibc_init]\n"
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

	gbString s = gb_string_make(heap_allocator(), "");
	if (arch == TargetArch_arm32) {
		s = gb_string_appendc(s, ".arm\n"); // whichever instruction set the module asm starts in
	}
	s = glibc_asm_function(s, "_start", entry, code);
	return gb_string_appendc(s, glibc_asm_crt_symbols);
}

// -chain-loader's entry points, around base/runtime/entry_chain_loader_linux.odin:
//
//   * `_start`, where the kernel starts the executable. It has no PT_INTERP, so nothing is loaded or relocated yet.
//     `_odin_chain_loader_start` maps the system's dynamic loader, which `_start` then enters with the stack the
//     kernel gave it. The kernel leaves no `rtld_fini` for a loader
//   * `_odin_chain_loader_entry`, where the loader enters the program, at AT_ENTRY. As `glibc_start_asm`'s `_start`
//     does, it calls `__libc_start_main`, which the loader looked up for the stub, but with no `init`: the runtime
//     runs `.init_array` itself
//   * `_odin_chain_loader_main(argc, argv, envp)`, which `__libc_start_main` calls: `_odin_chain_loader_link`, then
//     `main`
//   * `_odin_chain_loader_sync_code(start, end)`, on arm64 only, which makes code the runtime wrote visible to
//     instruction fetches, as `__clear_cache` would
gb_internal gbString chain_loader_start_asm(void) {
	char const *start = nullptr;
	char const *entry = nullptr;
	char const *call  = nullptr;
	char const *main  = nullptr;
	char const *sync  = nullptr;
	switch (build_context.metrics.arch) {
	case TargetArch_amd64:
		start =
			"\txorl %ebp, %ebp\n"                                       // the outermost frame
			"\tmovq %rsp, %rbx\n"                                       // the kernel's stack, which the loader gets
			"\tmovq %rsp, %rdi\n"                                       // argc, argv..., envp..., auxv...
			"\tleaq __ehdr_start(%rip), %rsi\n"                         // where the kernel mapped the executable
			"\tleaq _DYNAMIC(%rip), %rdx\n"
			"\tleaq _odin_chain_loader_entry(%rip), %rcx\n"             // for AT_ENTRY, as the GOT isn't relocated yet
			"\tandq $-16, %rsp\n"
			"\tcall _odin_chain_loader_start\n"
			"\tmovq %rbx, %rsp\n"
			"\txorl %edx, %edx\n"                                       // rtld_fini
			"\tjmp *%rax\n";
		entry = glibc_entry_asm_amd64;
		call =
			"\txorl %ecx, %ecx\n"                                       // init
			"\tleaq _odin_chain_loader_main(%rip), %rdi\n"              // main
			"\tcall *_odin_chain_loader_got(%rip)\n"                    // `__libc_start_main`, from the stub's GOT
			"\thlt\n";
		main =
			"\tpushq %rdi\n"
			"\tpushq %rsi\n"
			"\tpushq %rdx\n"                                            // with the return address, %rsp is 16-byte aligned at the call
			"\tcall _odin_chain_loader_link\n"
			"\tpopq %rdx\n"
			"\tpopq %rsi\n"
			"\tpopq %rdi\n"
			"\tjmp main\n";
		break;

	case TargetArch_arm64:
		start =
			"\tmov x29, #0\n"                                           // the outermost frame
			"\tmov x30, #0\n"
			"\tmov x0, sp\n"                                            // argc, argv..., envp..., auxv...
			"\tadrp x1, __ehdr_start\n"                                 // where the kernel mapped the executable
			"\tadd x1, x1, :lo12:__ehdr_start\n"
			"\tadrp x2, _DYNAMIC\n"
			"\tadd x2, x2, :lo12:_DYNAMIC\n"
			"\tadrp x3, _odin_chain_loader_entry\n"                     // for AT_ENTRY, as the GOT isn't relocated yet
			"\tadd x3, x3, :lo12:_odin_chain_loader_entry\n"
			"\tmov x19, sp\n"                                           // the kernel's stack, which the loader gets
			"\tbl _odin_chain_loader_start\n"
			"\tmov sp, x19\n"
			"\tmov x30, #0\n"
			"\tmov x16, x0\n"
			"\tmov x0, #0\n"                                            // rtld_fini
			"\tbr x16\n";
		entry = glibc_entry_asm_arm64;
		call =
			"\tadr x0, _odin_chain_loader_main\n"                       // main
			"\tmov x3, #0\n"                                            // init
			"\tadrp x7, _odin_chain_loader_got\n"                       // `__libc_start_main`, from the stub's GOT
			"\tldr x7, [x7, :lo12:_odin_chain_loader_got]\n"
			"\tblr x7\n"
			"\tbrk #0\n";
		main =
			"\tstp x29, x30, [sp, #-48]!\n"
			"\tstp x0, x1, [sp, #16]\n"
			"\tstr x2, [sp, #32]\n"
			"\tbl _odin_chain_loader_link\n"
			"\tldp x0, x1, [sp, #16]\n"
			"\tldr x2, [sp, #32]\n"
			"\tldp x29, x30, [sp], #48\n"
			"\tb main\n";
		// NOTE(bill): the data cache is cleaned to where instruction fetches see it, then the instruction cache is
		// invalidated, a line at a time. CTR_EL0 gives the lines' sizes, in log2 words
		sync =
			"\tmrs x3, ctr_el0\n"
			"\tmov x4, #4\n"
			"\tubfx x5, x3, #16, #4\n"
			"\tlsl x5, x4, x5\n"                                        // the data cache's line size
			"\tsub x6, x5, #1\n"
			"\tbic x2, x0, x6\n"
			"1:\tdc cvau, x2\n"
			"\tadd x2, x2, x5\n"
			"\tcmp x2, x1\n"
			"\tb.lo 1b\n"
			"\tdsb ish\n"
			"\tand x5, x3, #15\n"
			"\tlsl x5, x4, x5\n"                                        // the instruction cache's line size
			"\tsub x6, x5, #1\n"
			"\tbic x2, x0, x6\n"
			"2:\tic ivau, x2\n"
			"\tadd x2, x2, x5\n"
			"\tcmp x2, x1\n"
			"\tb.lo 2b\n"
			"\tdsb ish\n"
			"\tisb\n"
			"\tret\n";
		break;
	}
	GB_ASSERT(start != nullptr);

	gbString s = gb_string_make(heap_allocator(), "");
	s = glibc_asm_function(s, "_start",                   start);
	s = glibc_asm_function(s, "_odin_chain_loader_entry", entry, call);
	s = glibc_asm_function(s, "_odin_chain_loader_main",  main);
	if (sync != nullptr) {
		s = glibc_asm_function(s, "_odin_chain_loader_sync_code", sync);
	}
	return gb_string_appendc(s, glibc_asm_crt_symbols);
}


////////////////////////////////////////////////////////////////
// Stub libraries
//
// The link sees glibc through stub libraries for the floor, which the compiler writes into the build's temporary
// directory, and not through the host's own. A stub has every version at or below the floor of the symbols its
// library had at the floor, the newest being the default. A reference with no version, such as one from C code
// in a static archive, gets the version a host with the floor's glibc would give it. The lists do not say which
// symbols glibc keeps only for old programs, so those have a default too.
//
// A stub is an ELF shared object of dynamic symbols and their versions (the ELF gABI and the LSB's symbol
// versioning), with no code and no program headers, as it is never loaded. libc.so is a linker script, as glibc's
// own is: libc, the host's `libc_nonshared.a`, and as needed, ld.so and the libraries glibc 2.34 moved into libc.

// glibc's data objects with more than one name, the name glibc itself uses first. The first is strong and the
// others are weak, at the same address, which is how GNU ld and lld find the names a copy relocation moves together
gb_global char const *const glibc_data_aliases[][3] = {
	{"__environ",       "_environ", "environ"},
	{"__daylight",      "daylight"},
	{"__timezone",      "timezone"},
	{"__tzname",        "tzname"},
	{"__progname",      "program_invocation_short_name"},
	{"__progname_full", "program_invocation_name"},
	{"__signgam",       "signgam"},
	{"_sys_errlist",    "sys_errlist"},
	{"_sys_nerr",       "sys_nerr"},
	{"_sys_siglist",    "sys_siglist"},
};

// The first name of the data object that `name` names
gb_internal String glibc_data_object(String name) {
	for (auto const &names : glibc_data_aliases) {
		for (char const *alias : names) {
			if (alias != nullptr && name == make_string_c(alias)) {
				return make_string_c(names[0]);
			}
		}
	}
	return name;
}

struct GlibcStubTarget {
	u16         machine;
	u32         flags;
	char const *ld_soname;
};

gb_internal GlibcStubTarget glibc_stub_target(TargetArchKind arch) {
	switch (arch) {
	case TargetArch_amd64:   return {62,  0,          "ld-linux-x86-64.so.2"};        // EM_X86_64
	case TargetArch_i386:    return {3,   0,          "ld-linux.so.2"};               // EM_386
	case TargetArch_arm32:   return {40,  0x05000400, "ld-linux-armhf.so.3"};         // EM_ARM, EF_ARM_EABI_VER5 | EF_ARM_ABI_FLOAT_HARD
	case TargetArch_arm64:   return {183, 0,          "ld-linux-aarch64.so.1"};       // EM_AARCH64
	case TargetArch_riscv64: return {243, 0x5,        "ld-linux-riscv64-lp64d.so.1"}; // EM_RISCV, EF_RISCV_RVC | EF_RISCV_FLOAT_ABI_DOUBLE
	}
	return {};
}

// Appends `values`, each in as many bytes as its digit in `sizes` says, or in a word of the target for a 'w':
// little-endian, as glibc_elf_read reads
template <isize N>
gb_internal void glibc_elf_put(Array<u8> *b, char const (&sizes)[N+1], i64 const (&values)[N]) {
	for (isize i = 0; i < N; i++) {
		isize size = sizes[i] == 'w' ? cast(isize)build_context.metrics.ptr_size : sizes[i] - '0';
		for (isize j = 0; j < size; j++) {
			array_add(b, cast(u8)(values[i] >> (8*j)));
		}
	}
}

gb_internal void glibc_elf_pad(Array<u8> *b, i64 offset) {
	while (b->count < offset) {
		array_add(b, cast(u8)0);
	}
}

gb_internal u32 glibc_elf_add_string(Array<u8> *strtab, String s) {
	u32 offset = cast(u32)strtab->count;
	array_add_elems(strtab, s.text, s.len);
	array_add(strtab, cast(u8)0);
	return offset;
}

// The hash of a version name in `.gnu.version_d`, the ELF gABI's symbol hash
gb_internal u32 glibc_elf_hash(String s) {
	u32 h = 0;
	for (isize i = 0; i < s.len; i++) {
		h = (h << 4) + s[i];
		u32 g = h & 0xf0000000;
		h ^= g >> 24;
		h &= ~g;
	}
	return h;
}

struct GlibcStubSection {
	char const *name;
	u32         type;
	u32         flags;
	i64         link;
	i64         info; // .dynsym's first global symbol, and how many versions .gnu.version_d has
	i64         align;
	i64         entsize;
	i64         addr; // only for those without contents: the others' is their offset
	i64         size;
	Array<u8>   contents;
	u32         name_offset;
};

// A version node of a stub. The first is the library itself
struct GlibcStubNode {
	String name;
	u32    version; // 0 when no symbol has it
};

gb_internal Array<u8> glibc_stub_library(GlibcLib lib, char const *soname) {
	enum : u32 {SHT_STRTAB = 3, SHT_DYNAMIC = 6, SHT_NOBITS = 8, SHT_DYNSYM = 11, SHT_GNU_verdef = 0x6ffffffd, SHT_GNU_versym = 0x6fffffff};
	enum : u32 {SHF_WRITE = 1, SHF_ALLOC = 2, SHF_EXECINSTR = 4};
	enum : u32 {STB_GLOBAL = 1<<4, STB_WEAK = 2<<4, STT_OBJECT = 1, STT_FUNC = 2};
	enum : u32 {VERSYM_HIDDEN = 0x8000, VER_FLG_BASE = 1, DT_SONAME = 14, ET_DYN = 3};
	enum : u32 {DYNSYM = 1, DYNSTR, VERSYM, VERDEF, DYNAMIC, TEXT, DATA, SHSTRTAB, SECTION_COUNT}; // the sections' indices

	gbAllocator a = temporary_allocator();
	i64  const word      = build_context.metrics.ptr_size;
	bool const is_64     = word == 8;
	i64  const sym_size  = is_64 ? 24 : 16; // Elf64_Sym and Elf32_Sym
	i64  const ehdr_size = is_64 ? 64 : 52;
	i64  const shdr_size = is_64 ? 64 : 40;

	// Each function has an address of its own, and each data object, by its first name, a page, both past the contents
	i64 const text = 0x01000000, function_size = 4;
	i64 const data = 0x02000000, object_size   = 4096;

	GlibcStubSection sections[SECTION_COUNT] = {
		{""},
		{".dynsym",        SHT_DYNSYM,     SHF_ALLOC,               DYNSTR, 1, word, sym_size},
		{".dynstr",        SHT_STRTAB,     SHF_ALLOC,               0,      0, 1},
		{".gnu.version",   SHT_GNU_versym, SHF_ALLOC,               DYNSYM, 0, 2,    2},
		{".gnu.version_d", SHT_GNU_verdef, SHF_ALLOC,               DYNSTR, 0, word},
		{".dynamic",       SHT_DYNAMIC,    SHF_WRITE|SHF_ALLOC,     DYNSTR, 0, word, 2*word},
		{".text",          SHT_NOBITS,     SHF_ALLOC|SHF_EXECINSTR, 0,      0, 4,    0, text, function_size*glibc_symbols.count},
		{".data",          SHT_NOBITS,     SHF_WRITE|SHF_ALLOC,     0,      0, 16,   0, data, object_size*glibc_symbols.count},
		{".shstrtab",      SHT_STRTAB,     0,                       0,      0, 1},
	};
	for (GlibcStubSection &s : sections) {
		s.contents = array_make<u8>(a);
	}
	for (GlibcStubSection &s : sections) {
		s.name_offset = glibc_elf_add_string(&sections[SHSTRTAB].contents, make_string_c(s.name));
	}
	Array<u8> *dynsym = &sections[DYNSYM].contents;
	Array<u8> *dynstr = &sections[DYNSTR].contents;
	Array<u8> *versym = &sections[VERSYM].contents;

	auto nodes = array_make<GlibcStubNode>(a);
	array_add(&nodes, GlibcStubNode{make_string_c(soname)});

	glibc_elf_add_string(dynstr, {});
	glibc_elf_pad(dynsym, sym_size); // the null symbol
	glibc_elf_pad(versym, 2);

	String name = {}; // the last one in .dynstr, and where
	u32 name_offset = 0;
	for (isize i = 0; i < glibc_symbols.count; i++) {
		GlibcSymbol const &s = glibc_symbols[i];
		if ((s.libs & lib) == 0) {
			continue;
		}
		bool is_default = s.name != name; // the newest version of a name comes first
		if (is_default) {
			name        = s.name;
			name_offset = glibc_elf_add_string(dynstr, name);
		}
		isize node = 1;
		while (node < nodes.count && nodes[node].version != s.version) {
			node += 1;
		}
		if (node == nodes.count) {
			array_add(&nodes, GlibcStubNode{concatenate_strings(a, str_lit("GLIBC_"), glibc_version_to_string(s.version)), s.version});
		}

		u32 info    = STB_GLOBAL|STT_FUNC;
		i64 section = TEXT;
		i64 value   = text + function_size*i;
		if (s.size != 0) {
			String object = glibc_data_object(name);
			info    = (object == name ? STB_GLOBAL : STB_WEAK) | STT_OBJECT;
			section = DATA;
			value   = data + object_size*(glibc_symbol_versions(object).data - glibc_symbols.data);
		}
		glibc_elf_put(versym, "2", {(node+1) | (is_default ? 0 : VERSYM_HIDDEN)});
		// st_name, st_info, st_other, st_shndx, st_value, and st_size, which Elf32_Sym has in another order
		if (is_64) {
			glibc_elf_put(dynsym, "411288", {name_offset, info, 0, section, value, s.size});
		} else {
			glibc_elf_put(dynsym, "444112", {name_offset, value, s.size, info, 0, section});
		}
	}
	if (lib == GlibcLib_c) {
		for (GlibcAbiMarker const &m : glibc_abi_markers) {
			if (m.version <= build_context.minimum_glibc_version) {
				array_add(&nodes, GlibcStubNode{make_string_c(m.name)});
			}
		}
	}

	sections[VERDEF].info = nodes.count;
	for (isize i = 0; i < nodes.count; i++) {
		// vd_version, vd_flags, vd_ndx, vd_cnt, vd_hash, vd_aux, and vd_next, then its one Elf_Verdaux: vda_name and vda_next
		u32 node_name = glibc_elf_add_string(dynstr, nodes[i].name);
		glibc_elf_put(&sections[VERDEF].contents, "222244444",
		              {1, i == 0 ? VER_FLG_BASE : 0, i+1, 1, glibc_elf_hash(nodes[i].name), 20, i+1 < nodes.count ? 28 : 0, node_name, 0});
		if (i == 0) {
			glibc_elf_put(&sections[DYNAMIC].contents, "wwww", {DT_SONAME, node_name, 0, 0}); // and DT_NULL
		}
	}

	// The ELF header, with no program headers: e_ident, e_type, e_machine, e_version, e_entry, e_phoff, e_shoff, e_flags,
	// e_ehsize, e_phentsize, e_phnum, e_shentsize, e_shnum, and e_shstrndx
	GlibcStubTarget target = glibc_stub_target(build_context.metrics.arch);
	auto out = array_make<u8>(a);
	array_add_elems(&out, cast(u8 const *)"\x7f" "ELF", 4);
	glibc_elf_put(&out, "11118" "224www4222222",
	              {is_64 ? 2 : 1, 1, 1, 0, 0, ET_DYN, target.machine, 1, 0, 0, ehdr_size, target.flags, ehdr_size, 0, 0, shdr_size, SECTION_COUNT, SHSTRTAB});
	glibc_elf_pad(&out, ehdr_size + shdr_size); // section 0's header is all zeros

	i64 offset = ehdr_size + SECTION_COUNT*shdr_size;
	for (isize i = 1; i < SECTION_COUNT; i++) {
		GlibcStubSection &s = sections[i];
		offset = align_formula(offset, s.align);
		if (s.type != SHT_NOBITS) {
			s.addr = s.flags & SHF_ALLOC ? offset : 0;
			s.size = s.contents.count;
		}
		glibc_elf_put(&out, "44wwww44ww", {s.name_offset, s.type, s.flags, s.addr, offset, s.size, s.link, s.info, s.align, s.entsize});
		offset += s.contents.count;
	}
	for (isize i = 1; i < SECTION_COUNT; i++) {
		glibc_elf_pad(&out, align_formula(out.count, sections[i].align));
		array_add_elems(&out, sections[i].contents.data, sections[i].contents.count);
	}
	return out;
}

gb_internal bool glibc_write_file(String path, void const *data, isize size) {
	gbFile f = {};
	if (gb_file_create(&f, alloc_cstring(temporary_allocator(), path)) != gbFileError_None) {
		return false;
	}
	bool ok = gb_file_write(&f, data, size);
	return gb_file_close(&f) == gbFileError_None && ok;
}

gb_internal String build_temp_file(String name); // linker.cpp

// Writes the stub libraries into the build's temporary directory and returns it, or nothing when it cannot
gb_internal String glibc_write_stub_libraries(void) {
	gbAllocator a = temporary_allocator();
	u32 floor = build_context.minimum_glibc_version;
	char const *ld_soname = glibc_stub_target(build_context.metrics.arch).ld_soname;

	// libc.so is a linker script that takes libc.so.6, and `-lm` finds libm.so
	gbString script = gb_string_make(a, "");
	script = gb_string_append_fmt(script, "/* glibc %.*s for -minimum-glibc-version */\n", LIT(build_context.minimum_glibc_version_string));
	bool ok = true;
	for (isize i = 0; ok && i < gb_count_of(glibc_libraries); i++) {
		GlibcLib lib = cast(GlibcLib)(1u << i);
		bool moved = (lib & GLIBC_LIBS_MOVED_INTO_LIBC) != 0;
		if (moved && floor >= 23400) {
			// An empty archive, as the host's own is from glibc 2.34 on
			String path = build_temp_file(concatenate3_strings(a, str_lit("lib"), make_string_c(glibc_libraries[i].name), str_lit(".a")));
			ok = glibc_write_file(path, "!<arch>\n", 8);
			continue;
		}

		char const *soname = lib == GlibcLib_ld ? ld_soname : glibc_libraries[i].soname;
		String file = make_string_c(soname);
		if (lib != GlibcLib_c && lib != GlibcLib_ld) {
			file = concatenate3_strings(a, str_lit("lib"), make_string_c(glibc_libraries[i].name), str_lit(".so"));
		}
		String path = build_temp_file(file);
		Array<u8> stub = glibc_stub_library(lib, soname);
		ok = glibc_write_file(path, stub.data, stub.count);
		if (lib == GlibcLib_c) {
			script = gb_string_append_fmt(script, "GROUP ( \"%.*s\" libc_nonshared.a AS_NEEDED (", LIT(path));
		} else if (lib == GlibcLib_ld || moved) {
			script = gb_string_append_fmt(script, " \"%.*s\"", LIT(path));
		}
	}
	script = gb_string_appendc(script, " ) )\n");

	String path = build_temp_file(str_lit("libc.so"));
	String dir  = directory_from_path(path);
	if (!ok || !glibc_write_file(path, script, gb_string_length(script))) {
		gb_printf_err("Error: could not write the glibc stub libraries into %.*s\n", LIT(dir));
		return {};
	}
	return dir;
}


////////////////////////////////////////////////////////////////
// Post-link check
//
// Reads the version needs of the output (`.gnu.version_r`), and the symbols that need each
// (`.dynsym` and `.gnu.version`), as the ELF gABI and the LSB's symbol versioning define them.
// This catches what the pins cannot see: C code in static archives, and the host toolchain's own libraries.
// The shared libraries the output is linked against by path are read the same way: they ship with the program as their vendor built them, which the floor cannot change.

struct GlibcElfReader {
	u8 const *data;
	isize     size;
	isize     word; // in bytes, by which the fields of ELFCLASS32 and ELFCLASS64 are at different offsets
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

gb_internal u64 glibc_elf_section_count(GlibcElfReader *r) {
	return glibc_elf_read(r, 36 + 3*r->word, 2); // e_shnum
}

gb_internal GlibcElfSection glibc_elf_section(GlibcElfReader *r, u64 index) {
	isize w = r->word;
	u64 shoff     = glibc_elf_read(r, 24 + 2*w, w);
	u64 shentsize = glibc_elf_read(r, 34 + 3*w, 2);
	if (index >= glibc_elf_section_count(r)) {
		r->ok = false;
		return {};
	}
	u64 sh = shoff + index*shentsize;
	GlibcElfSection s = {};
	s.type   = cast(u32)glibc_elf_read(r, sh + 4, 4);
	s.offset = glibc_elf_read(r, sh + 8 + 2*w, w);
	s.size   = glibc_elf_read(r, sh + 8 + 3*w, w);
	s.link   = cast(u32)glibc_elf_read(r, sh + 8 + 4*w, 4);
	return s;
}

gb_internal String glibc_elf_string(GlibcElfReader *r, GlibcElfSection const &strtab, u64 index) {
	u64 size = cast(u64)r->size;
	if (index >= strtab.size || strtab.offset > size || strtab.size > size - strtab.offset) {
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

// Returns false, after reporting it, when `path` needs a glibc newer than the floor: an error for the output, and a
// warning for a shared library it is linked against, unless warnings are errors
gb_internal bool glibc_check_versions(String path, bool is_library) {
	char const *severity = is_library && !global_warnings_as_errors() ? "Warning" : "Error";
	gbFileContents fc = gb_file_read_contents(heap_allocator(), false, alloc_cstring(temporary_allocator(), path));
	if (fc.data == nullptr) {
		gb_printf_err("%s: could not read %.*s to check its glibc versions\n", severity, LIT(path));
		return false;
	}
	defer (gb_file_free_contents(&fc));

	GlibcElfReader r = {cast(u8 const *)fc.data, fc.size, 0, true};
	if (r.size < 0x34 || memcmp(r.data, "\x7f" "ELF", 4) != 0 || r.data[5] != 1 /*ELFDATA2LSB*/) {
		if (is_library) {
			return true; // such as a linker script, which names other libraries
		}
		gb_printf_err("Error: %.*s is no little-endian ELF file, so its glibc versions cannot be checked\n", LIT(path));
		return false;
	}
	r.word = r.data[4] == 2 /*ELFCLASS64*/ ? 8 : 4;

	// The version needs are found through the section headers, which `llvm-objcopy --strip-sections` and `sstrip` remove
	if (r.ok && glibc_elf_section_count(&r) == 0) {
		gb_printf_err("%s: %.*s has no section headers, so its glibc versions cannot be checked\n", severity, LIT(path));
		return false;
	}

	u32 const SHT_RELA        = 4;
	u32 const SHT_DYNSYM      = 11;
	u32 const SHT_GNU_verneed = 0x6ffffffe;
	u32 const SHT_GNU_versym  = 0x6fffffff;

	// The x86-64 psABI binds GLOB_DAT and JUMP_SLOT to the symbol alone, and GNU ld's `-z mark-plt` puts each PLT entry's
	// offset in their addends; glibc before 2.36 adds them to what it binds
	u32 floor = build_context.minimum_glibc_version;
	bool addends_matter  = build_context.metrics.arch == TargetArch_amd64 && floor < 23600;
	bool has_got_addends = false;

	GlibcElfSection verneed = {}, versym = {}, dynsym = {};
	for (u64 i = 0; r.ok && i < glibc_elf_section_count(&r); i++) {
		GlibcElfSection s = glibc_elf_section(&r, i);
		switch (s.type) {
		case SHT_GNU_verneed: verneed = s; break;
		case SHT_GNU_versym:  versym  = s; break;
		case SHT_DYNSYM:      dynsym  = s; break;
		case SHT_RELA:
			for (u64 rela = s.offset; addends_matter && r.ok && rela + 24 <= s.offset + s.size; rela += 24) {
				u64 type   = glibc_elf_read(&r, rela+8, 4);
				u64 addend = glibc_elf_read(&r, rela+16, 8);
				has_got_addends |= (type == 6 /*R_X86_64_GLOB_DAT*/ || type == 7 /*R_X86_64_JUMP_SLOT*/) && addend != 0;
			}
			break;
		}
	}
	auto too_new = array_make<GlibcVersionNeed>(temporary_allocator());

	// Every offset only moves forward and every read is bounds checked, so a malformed chain ends in `!r.ok`
	if (verneed.type != 0) { // none when nothing is versioned
		GlibcElfSection strtab = glibc_elf_section(&r, verneed.link);
		for (u64 vn = verneed.offset; r.ok; /**/) {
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
				u32  version  = glibc_node_version(node); // 0 for another library's own nodes too
				bool is_glibc = string_starts_with(node, str_lit("GLIBC_")) || string_starts_with(file, str_lit("libcrypt.so"));
				if (version > floor || (version == 0 && is_glibc)) {
					array_add(&too_new, GlibcVersionNeed{file, node, version, cast(u16)vna_other});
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
	}
	if (!r.ok) {
		gb_printf_err("%s: %.*s has malformed sections, so its glibc versions cannot be checked\n", severity, LIT(path));
		return false;
	}
	if (has_got_addends) {
		gb_printf_err("%s: %.*s has GOT relocations with addends, as GNU ld's -z mark-plt gives them, and a glibc older than 2.36 binds them to the wrong address\n",
		              severity, LIT(path));
		if (!is_library) {
			gb_printf_err("\tLink with -extra-linker-flags:\"-Wl,-z,nomark-plt\"\n");
		}
	}
	if (too_new.count == 0) {
		return !has_got_addends;
	}

	GlibcElfSection dynstr = glibc_elf_section(&r, dynsym.link);
	u64 const sym_size = r.word == 8 ? 24 : 16; // Elf64_Sym and Elf32_Sym
	u64 sym_count = gb_min(dynsym.size / sym_size, versym.size / 2);

	if (is_library) {
		gb_printf_err("%s: the shared library %.*s needs a glibc newer than -minimum-glibc-version:%.*s and will not load on an older one\n",
		              severity, LIT(path), LIT(build_context.minimum_glibc_version_string));
	} else {
		gb_printf_err("Error: %.*s needs a glibc newer than -minimum-glibc-version:%.*s\n",
		              LIT(path), LIT(build_context.minimum_glibc_version_string));
	}
	for (GlibcVersionNeed const &need : too_new) {
		String why = {};
		if (need.node == "GLIBC_PRIVATE") {
			why = str_lit("glibc's internals, which change with every release");
		} else if (!string_starts_with(need.node, str_lit("GLIBC_"))) {
			why = str_lit("libxcrypt's own, which glibc's libcrypt never had");
		} else if (need.version == 0) {
			why = str_lit("unknown to this compiler");
		} else {
			why = concatenate_strings(temporary_allocator(), str_lit("glibc "), glibc_version_to_string(need.version));
		}
		gb_printf_err("\t%.*s (%.*s), %.*s:", LIT(need.node), LIT(need.file), LIT(why));

		isize printed = 0;
		for (u64 i = 1; r.ok && i < sym_count; i++) {
			u64 index = glibc_elf_read(&r, versym.offset + i*2, 2) & 0x7fff;
			if (index != need.index) {
				continue;
			}
			u64 st_name = glibc_elf_read(&r, dynsym.offset + i*sym_size, 4);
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
