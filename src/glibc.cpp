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

struct GlibcAbiVersion {
	u32 version; // 2.2.5 is 20205
	u16 name;    // where its name starts in glibc_abi_names
	u16 libs;    // the `GlibcLib` libraries that export it in the first release with the version
};

// A data object among the versions, whose size a copy relocation of it takes from the stub libraries
struct GlibcAbiData {
	u32 version;
	u16 name;
	u16 size;
};

// A release that changed the libraries that export a version, such as glibc 2.34 moving `pthread_create` into libc
struct GlibcAbiChange {
	u32 version;
	u16 name;
	u16 libs;  // from `since` on
	u32 since;
};

struct GlibcAbiArch {
	u32                          base_version;
	Slice<GlibcAbiVersion const> versions; // sorted by name, then version
	Slice<GlibcAbiData const>    data;     // in the same order
	Slice<GlibcAbiChange const>  changes;  // in the same order, then oldest first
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
	String prefix = str_lit("GLIBC_");
	return string_starts_with(node, prefix) ? glibc_parse_version(substring(node, prefix.len, node.len), 3) : 0;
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

// A version as the floor's release has it
struct GlibcFloorVersion {
	u16 libs;  // the `GlibcLib` libraries that export it, none before `since`
	u16 size;  // a data object's size, 0 for a function
	u32 since; // the first release that has it in a library, which every later one keeps (gen/glibc_abi.cpp)
};

// The target's versions, and each as the floor's release has it, in the same order. The checker, the pins, and the
// stub libraries all go by these: a version the checker accepts is one the pins bind and the stubs export
gb_global GlibcAbiArch             glibc_abi;
gb_global Array<GlibcFloorVersion> glibc_at_floor;

gb_internal void glibc_init_floor_versions(GlibcAbiArch const &table, u32 floor) {
	glibc_abi      = table;
	glibc_at_floor = array_make<GlibcFloorVersion>(heap_allocator(), table.versions.count);
	GlibcAbiData   const *data        = table.data.data;
	GlibcAbiData   const *data_end    = data + table.data.count;
	GlibcAbiChange const *change      = table.changes.data;
	GlibcAbiChange const *changes_end = change + table.changes.count;
	for (isize i = 0; i < table.versions.count; i++) {
		GlibcAbiVersion const &v = table.versions[i];
		GlibcFloorVersion &out = glibc_at_floor[i];
		out.libs  = v.version <= floor ? v.libs : 0;
		out.since = v.libs != 0 ? v.version : 0;
		if (data < data_end && data->name == v.name && data->version == v.version) {
			out.size = data->size;
			data += 1;
		}
		for (/**/; change < changes_end && change->name == v.name && change->version == v.version; change++) {
			out.since = out.since != 0 ? out.since : change->since;
			if (change->since <= floor) {
				out.libs = change->libs;
			}
		}
	}
}

gb_internal GlibcFloorVersion glibc_floor_version(GlibcAbiVersion const &v) {
	return glibc_at_floor[&v - glibc_abi.versions.data];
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
	glibc_init_floor_versions(table, version);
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

gb_internal String glibc_abi_name(GlibcAbiVersion const &v) {
	return make_string_c(glibc_abi_names + v.name);
}

// Every version of a glibc symbol on the target architecture, oldest first, and none when it is no glibc symbol
gb_internal Slice<GlibcAbiVersion const> glibc_symbol_versions(String name) {
	Slice<GlibcAbiVersion const> table = glibc_abi.versions;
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

// The newest version the floor's release has, which is the one to pin to: older versions of a symbol are
// compatibility shims that keep old behaviour, such as `memcpy@GLIBC_2.2.5` being `memmove`
gb_internal GlibcAbiVersion const *glibc_symbol_pin(Slice<GlibcAbiVersion const> versions) {
	GlibcAbiVersion const *pin = nullptr;
	for (GlibcAbiVersion const &v : versions) {
		if (glibc_floor_version(v).libs != 0) {
			pin = &v;
		}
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

// The functions `libc_nonshared.a` held before glibc 2.33, which base:runtime defines below a 2.33 floor
// (glibc_stat_linux.odin). They are hidden, as glibc's own were: a shared library never exports them
gb_global char const *const glibc_stat_wrappers[] = {
	"stat", "fstat", "lstat", "fstatat", "stat64", "fstat64", "lstat64", "fstatat64", "mknod", "mknodat",
};

// A function of module asm
gb_internal gbString glibc_asm_function(gbString s, char const *name, char const *code) {
	return gb_string_append_fmt(s,
		".pushsection .text\n"
		".globl %s\n"
		".hidden %s\n"
		".type %s, %%function\n"
		".p2align 4\n"
		"%s:\n"
		"%s"
		".size %s, .-%s\n"
		".popsection\n",
		name, name, name, name, code, name, name);
}

// `-nostartfiles` drops `crtbegin.o` as well, so an executable with its own `_start` also defines `__dso_handle`,
// which C and C++ code passes to `__cxa_atexit`, and `_IO_stdin_used`, which tells glibc that the program uses the
// current `FILE` (0x20001, csu/init.c)
gb_internal gbString glibc_asm_crt_symbols(gbString s) {
	int ptr_size = cast(int)build_context.metrics.ptr_size;
	return gb_string_append_fmt(s,
		".pushsection .data.rel.ro,\"aw\"\n"
		".weak __dso_handle\n"
		".hidden __dso_handle\n"
		".type __dso_handle, %%object\n"
		".balign %d\n"
		"__dso_handle:\n"
		"\t.%dbyte __dso_handle\n"
		".size __dso_handle, %d\n"
		".popsection\n"
		".pushsection .rodata\n"
		".globl _IO_stdin_used\n"
		".type _IO_stdin_used, %%object\n"
		".balign 4\n"
		"_IO_stdin_used:\n"
		"\t.4byte 0x20001\n"
		".size _IO_stdin_used, 4\n"
		".popsection\n",
		ptr_size, ptr_size, ptr_size);
}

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

	gbString s = gb_string_make(heap_allocator(), "");
	if (arch == TargetArch_arm32) {
		s = gb_string_appendc(s, ".arm\n"); // whichever instruction set the module asm starts in
	}
	s = glibc_asm_function(s, "_start", code);
	return glibc_asm_crt_symbols(s);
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
		entry =
			"\txorl %ebp, %ebp\n"
			"\tmovq %rdx, %r9\n"                                        // rtld_fini
			"\tmovq %rsp, %r10\n"                                       // argc, argv..., envp...
			"\tmovq (%r10), %rsi\n"                                     // argc
			"\tleaq 8(%r10), %rdx\n"                                    // argv
			"\tandq $-16, %rsp\n"
			"\tpushq %r10\n"                                            // keeps %rsp 16-byte aligned at the call
			"\tpushq %r10\n"                                            // stack_end, the seventh argument
			"\txorl %r8d, %r8d\n"                                       // fini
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
		entry =
			"\tmov x29, #0\n"
			"\tmov x30, #0\n"
			"\tmov x5, x0\n"                                            // rtld_fini
			"\tmov x6, sp\n"                                            // stack_end: argc, argv..., envp...
			"\tldr x1, [x6]\n"                                          // argc
			"\tadd x2, x6, #8\n"                                        // argv
			"\tadr x0, _odin_chain_loader_main\n"                       // main
			"\tmov x3, #0\n"                                            // init
			"\tmov x4, #0\n"                                            // fini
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
	s = glibc_asm_function(s, "_odin_chain_loader_entry", entry);
	s = glibc_asm_function(s, "_odin_chain_loader_main",  main);
	if (sync != nullptr) {
		s = glibc_asm_function(s, "_odin_chain_loader_sync_code", sync);
	}
	return glibc_asm_crt_symbols(s);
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

gb_internal void glibc_elf_put(Array<u8> *b, u64 value, isize size) {
	for (isize i = 0; i < size; i++) {
		array_add(b, cast(u8)(value >> (8*i))); // little-endian, as glibc_elf_read reads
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

gb_internal void glibc_elf_symbol(Array<u8> *b, bool is_64, u32 name, u8 info, u16 section, u64 value, u64 size) {
	glibc_elf_put(b, name, 4);
	if (is_64) {
		glibc_elf_put(b, info,    1);
		glibc_elf_put(b, 0,       1); // st_other: default visibility
		glibc_elf_put(b, section, 2);
		glibc_elf_put(b, value,   8);
		glibc_elf_put(b, size,    8);
	} else {
		glibc_elf_put(b, value,   4);
		glibc_elf_put(b, size,    4);
		glibc_elf_put(b, info,    1);
		glibc_elf_put(b, 0,       1);
		glibc_elf_put(b, section, 2);
	}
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

// The sections of a stub, as their indices
enum GlibcStubSection : u16 {
	GlibcStubSection_null,
	GlibcStubSection_dynsym,
	GlibcStubSection_dynstr,
	GlibcStubSection_versym,
	GlibcStubSection_verdef,
	GlibcStubSection_dynamic,
	GlibcStubSection_text,
	GlibcStubSection_data,
	GlibcStubSection_shstrtab,

	GlibcStubSection_COUNT,
};

gb_global char const *const glibc_stub_section_names[GlibcStubSection_COUNT] = {
	"", ".dynsym", ".dynstr", ".gnu.version", ".gnu.version_d", ".dynamic", ".text", ".data", ".shstrtab",
};

struct GlibcElfOutputSection {
	u32       type;
	u64       flags;
	u32       link;
	u32       info;
	i64       align;
	i64       entsize;
	Array<u8> contents; // none for SHT_NOBITS
	i64       size;
	i64       offset;
	i64       addr;
};

// A version node of a stub. Index 1 is the library itself
struct GlibcStubNode {
	u32 version; // 0 when no symbol has it
	u32 name;    // in .dynstr
	u32 hash;
};

struct GlibcStubSymbol {
	u32              name;    // in .dynstr
	u16              versym;  // the index of its version node, with VERSYM_HIDDEN unless it is the default version
	u8               info;    // binding and type
	GlibcStubSection section; // .text or .data
	i64              value;   // from the start of its section
	i64              size;
};

gb_internal Array<u8> glibc_stub_library(GlibcLib lib, char const *soname) {
	u32 const SHT_STRTAB       = 3;
	u32 const SHT_DYNAMIC      = 6;
	u32 const SHT_NOBITS       = 8;
	u32 const SHT_DYNSYM       = 11;
	u32 const SHT_GNU_verdef   = 0x6ffffffd;
	u32 const SHT_GNU_versym   = 0x6fffffff;
	u64 const SHF_WRITE        = 1;
	u64 const SHF_ALLOC        = 2;
	u64 const SHF_EXECINSTR    = 4;
	u8  const STB_GLOBAL       = 1;
	u8  const STB_WEAK         = 2;
	u8  const STT_OBJECT       = 1;
	u8  const STT_FUNC         = 2;
	u16 const VERSYM_HIDDEN    = 0x8000;
	u16 const VER_FLG_BASE     = 1;
	u64 const DT_SONAME        = 14;

	gbAllocator a = temporary_allocator();
	u32 floor = build_context.minimum_glibc_version;
	GlibcAbiArch const &table = glibc_abi;
	bool is_64 = build_context.metrics.ptr_size == 8;
	isize word = cast(isize)build_context.metrics.ptr_size;
	i64 sym_size = is_64 ? 24 : 16; // Elf64_Sym and Elf32_Sym

	auto in_stub = [&](isize i) -> bool {
		return (glibc_at_floor[i].libs & lib) != 0;
	};

	auto dynstr = array_make<u8>(a);
	array_add(&dynstr, cast(u8)0);

	auto nodes = array_make<GlibcStubNode>(a);
	auto add_node = [&](u32 version, String name) {
		array_add(&nodes, GlibcStubNode{version, glibc_elf_add_string(&dynstr, name), glibc_elf_hash(name)});
	};
	auto node_of = [&](u32 version) -> u16 {
		for (isize i = 1; i < nodes.count; i++) {
			if (nodes[i].version == version) {
				return cast(u16)(i+1);
			}
		}
		return 0;
	};
	add_node(0, make_string_c(soname));
	for (isize i = 0; i < table.versions.count; i++) {
		u32 version = table.versions[i].version;
		if (in_stub(i) && node_of(version) == 0) {
			add_node(version, concatenate_strings(a, str_lit("GLIBC_"), glibc_version_to_string(version)));
		}
	}
	if (lib == GlibcLib_c) {
		for (GlibcAbiMarker const &m : glibc_abi_markers) {
			if (m.version <= floor) {
				add_node(0, make_string_c(m.name));
			}
		}
	}

	auto symbols = array_make<GlibcStubSymbol>(a);
	StringMap<i64> objects = {}; // where each data object is in .data, by its first name
	string_map_init(&objects);
	defer (string_map_destroy(&objects));
	i64 text_size = 0;
	i64 data_size = 0;
	u32 named = U32_MAX; // the last name put in .dynstr, and where
	u32 name_offset = 0;
	for (isize i = 0; i < table.versions.count; i++) {
		GlibcAbiVersion const &v = table.versions[i];
		if (!in_stub(i)) {
			continue;
		}

		String name = glibc_abi_name(v);
		if (v.name != named) {
			named = v.name;
			name_offset = glibc_elf_add_string(&dynstr, name);
		}
		bool is_default = true;
		for (isize j = i+1; j < table.versions.count && table.versions[j].name == v.name; j++) {
			is_default &= !in_stub(j);
		}

		GlibcStubSymbol s = {name_offset, node_of(v.version), 0, GlibcStubSection_text, text_size, 0};
		s.versym |= is_default ? 0 : VERSYM_HIDDEN;
		if (glibc_at_floor[i].size != 0) {
			String object = glibc_data_object(name);
			s.info    = cast(u8)((object == name ? STB_GLOBAL : STB_WEAK) << 4 | STT_OBJECT);
			s.section = GlibcStubSection_data;
			s.size    = glibc_at_floor[i].size;
			if (i64 *found = string_map_get(&objects, object)) {
				s.value = *found;
			} else {
				s.value = align_formula(data_size, gb_min(next_pow2(s.size), cast(i64)16));
				string_map_set(&objects, object, s.value);
				data_size = s.value + s.size;
			}
		} else {
			s.info = STB_GLOBAL << 4 | STT_FUNC;
			text_size += 4; // each at an address of its own
		}
		array_add(&symbols, s);
	}

	auto versym = array_make<u8>(a);
	glibc_elf_put(&versym, 0, 2);
	for (GlibcStubSymbol const &s : symbols) {
		glibc_elf_put(&versym, s.versym, 2);
	}

	auto verdef = array_make<u8>(a);
	for (isize i = 0; i < nodes.count; i++) {
		glibc_elf_put(&verdef, 1,                             2); // vd_version
		glibc_elf_put(&verdef, i == 0 ? VER_FLG_BASE : 0,     2); // vd_flags
		glibc_elf_put(&verdef, i+1,                           2); // vd_ndx
		glibc_elf_put(&verdef, 1,                             2); // vd_cnt
		glibc_elf_put(&verdef, nodes[i].hash,                 4); // vd_hash
		glibc_elf_put(&verdef, 20,                            4); // vd_aux: its Elf_Verdaux follows it
		glibc_elf_put(&verdef, i+1 < nodes.count ? 28 : 0,    4); // vd_next
		glibc_elf_put(&verdef, nodes[i].name,                 4); // vda_name
		glibc_elf_put(&verdef, 0,                             4); // vda_next
	}

	auto dynamic = array_make<u8>(a);
	glibc_elf_put(&dynamic, DT_SONAME,     word);
	glibc_elf_put(&dynamic, nodes[0].name, word);
	glibc_elf_put(&dynamic, 0,             word); // DT_NULL
	glibc_elf_put(&dynamic, 0,             word);

	u32 section_names[GlibcStubSection_COUNT] = {};
	auto shstrtab = array_make<u8>(a);
	array_add(&shstrtab, cast(u8)0);
	for (isize i = 1; i < GlibcStubSection_COUNT; i++) {
		section_names[i] = glibc_elf_add_string(&shstrtab, make_string_c(glibc_stub_section_names[i]));
	}

	GlibcElfOutputSection sections[GlibcStubSection_COUNT] = {};
	sections[GlibcStubSection_dynsym]   = {SHT_DYNSYM,     SHF_ALLOC,                 GlibcStubSection_dynstr, 1,                   word, sym_size, {}, (symbols.count+1)*sym_size};
	sections[GlibcStubSection_dynstr]   = {SHT_STRTAB,     SHF_ALLOC,                 0,                       0,                   1,    0,        dynstr,   dynstr.count};
	sections[GlibcStubSection_versym]   = {SHT_GNU_versym, SHF_ALLOC,                 GlibcStubSection_dynsym, 0,                   2,    2,        versym,   versym.count};
	sections[GlibcStubSection_verdef]   = {SHT_GNU_verdef, SHF_ALLOC,                 GlibcStubSection_dynstr, cast(u32)nodes.count, word, 0,       verdef,   verdef.count};
	sections[GlibcStubSection_dynamic]  = {SHT_DYNAMIC,    SHF_WRITE|SHF_ALLOC,       GlibcStubSection_dynstr, 0,                   word, 2*word,   dynamic,  dynamic.count};
	sections[GlibcStubSection_text]     = {SHT_NOBITS,     SHF_ALLOC|SHF_EXECINSTR,   0,                       0,                   4,    0,        {},       text_size};
	sections[GlibcStubSection_data]     = {SHT_NOBITS,     SHF_WRITE|SHF_ALLOC,       0,                       0,                   16,   0,        {},       data_size};
	sections[GlibcStubSection_shstrtab] = {SHT_STRTAB,     0,                         0,                       0,                   1,    0,        shstrtab, shstrtab.count};

	// An allocated section's address is its offset, and the two with no contents are after them all
	i64 const ehdr_size = is_64 ? 64 : 52;
	i64 const shdr_size = is_64 ? 64 : 40;
	i64 offset = ehdr_size;
	i64 addr   = ehdr_size;
	for (isize i = 1; i < GlibcStubSection_COUNT; i++) {
		GlibcElfOutputSection &s = sections[i];
		if (s.type == SHT_NOBITS) {
			s.offset = offset;
			s.addr   = align_formula(addr, s.align);
			addr     = s.addr + s.size;
			continue;
		}
		s.offset = align_formula(offset, s.align);
		offset   = s.offset + s.size;
		if (s.flags & SHF_ALLOC) {
			s.addr = s.offset;
			addr   = offset;
		}
	}
	i64 shoff = align_formula(offset, word);

	Array<u8> &dynsym = sections[GlibcStubSection_dynsym].contents;
	dynsym = array_make<u8>(a, 0, sections[GlibcStubSection_dynsym].size);
	glibc_elf_symbol(&dynsym, is_64, 0, 0, 0, 0, 0);
	for (GlibcStubSymbol const &s : symbols) {
		glibc_elf_symbol(&dynsym, is_64, s.name, s.info, s.section, sections[s.section].addr + s.value, s.size);
	}

	GlibcStubTarget target = glibc_stub_target(build_context.metrics.arch);
	auto out = array_make<u8>(a, 0, shoff + GlibcStubSection_COUNT*shdr_size);
	array_add_elems(&out, cast(u8 const *)"\x7f" "ELF", 4);
	glibc_elf_put(&out, is_64 ? 2 : 1, 1);                 // EI_CLASS
	glibc_elf_put(&out, 1, 1);                             // EI_DATA: little-endian
	glibc_elf_put(&out, 1, 1);                             // EI_VERSION
	glibc_elf_pad(&out, 16);                               // EI_OSABI: System V, and padding
	glibc_elf_put(&out, 3, 2);                             // e_type: ET_DYN
	glibc_elf_put(&out, target.machine, 2);
	glibc_elf_put(&out, 1, 4);                             // e_version
	glibc_elf_put(&out, 0, word);                          // e_entry
	glibc_elf_put(&out, 0, word);                          // e_phoff: no program headers
	glibc_elf_put(&out, shoff, word);
	glibc_elf_put(&out, target.flags, 4);
	glibc_elf_put(&out, ehdr_size, 2);
	glibc_elf_put(&out, 0, 2);                             // e_phentsize
	glibc_elf_put(&out, 0, 2);                             // e_phnum
	glibc_elf_put(&out, shdr_size, 2);
	glibc_elf_put(&out, GlibcStubSection_COUNT, 2);
	glibc_elf_put(&out, GlibcStubSection_shstrtab, 2);

	for (GlibcElfOutputSection const &s : sections) {
		if (s.type != SHT_NOBITS) {
			glibc_elf_pad(&out, s.offset);
			array_add_elems(&out, s.contents.data, s.contents.count);
		}
	}
	glibc_elf_pad(&out, shoff);
	for (isize i = 0; i < GlibcStubSection_COUNT; i++) {
		GlibcElfOutputSection const &s = sections[i];
		glibc_elf_put(&out, section_names[i], 4);
		glibc_elf_put(&out, s.type,           4);
		glibc_elf_put(&out, s.flags,          word);
		glibc_elf_put(&out, s.addr,           word);
		glibc_elf_put(&out, s.offset,         word);
		glibc_elf_put(&out, s.size,           word);
		glibc_elf_put(&out, s.link,           4);
		glibc_elf_put(&out, s.info,           4);
		glibc_elf_put(&out, s.align,          word);
		glibc_elf_put(&out, s.entsize,        word);
	}
	return out;
}

gb_internal bool glibc_write_file(String path, void const *data, isize size) {
	gbFile f = {};
	if (gb_file_create(&f, alloc_cstring(temporary_allocator(), path)) != gbFileError_None) {
		return false;
	}
	defer (gb_file_close(&f));
	return gb_file_write(&f, data, size);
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

	GlibcElfReader r = {cast(u8 const *)fc.data, fc.size, true};
	if (r.size < 0x34 || memcmp(r.data, "\x7f" "ELF", 4) != 0 || r.data[5] != 1 /*ELFDATA2LSB*/) {
		if (is_library) {
			return true; // such as a linker script, which names other libraries
		}
		gb_printf_err("Error: %.*s is no little-endian ELF file, so its glibc versions cannot be checked\n", LIT(path));
		return false;
	}
	bool is_64 = r.data[4] == 2; // ELFCLASS64

	u64 shoff     = is_64 ? glibc_elf_read(&r, 0x28, 8) : glibc_elf_read(&r, 0x20, 4);
	u64 shentsize = glibc_elf_read(&r, is_64 ? 0x3a : 0x2e, 2);
	u64 shnum     = glibc_elf_read(&r, is_64 ? 0x3c : 0x30, 2);

	auto sections = array_make<GlibcElfSection>(temporary_allocator(), 0, cast(isize)shnum);
	for (u64 i = 0; i < shnum && r.ok; i++) {
		u64 sh = shoff + i*shentsize;
		GlibcElfSection s = {};
		s.type = cast(u32)glibc_elf_read(&r, sh+4, 4);
		if (is_64) {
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
	// The version needs are found through the section headers, which `llvm-objcopy --strip-sections` and `sstrip` remove
	if (r.ok && sections.count == 0) {
		gb_printf_err("%s: %.*s has no section headers, so its glibc versions cannot be checked\n", severity, LIT(path));
		return false;
	}

	u32 const SHT_RELA        = 4;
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
	u32 floor = build_context.minimum_glibc_version;
	auto too_new = array_make<GlibcVersionNeed>(temporary_allocator());

	// Every offset only moves forward and every read is bounds checked, so a malformed chain ends in `!r.ok`
	if (verneed != nullptr) { // none when nothing is versioned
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
	// The x86-64 psABI binds GLOB_DAT and JUMP_SLOT to the symbol alone, and GNU ld's `-z mark-plt` puts each PLT entry's offset in their addends; glibc before 2.36 adds them to what it binds
	bool has_got_addends = false;
	if (build_context.metrics.arch == TargetArch_amd64 && floor < 23600) {
		for (GlibcElfSection const &s : sections) {
			for (u64 rela = s.offset; s.type == SHT_RELA && r.ok && rela + 24 <= s.offset + s.size; rela += 24) {
				u64 type   = glibc_elf_read(&r, rela+8, 4);
				u64 addend = glibc_elf_read(&r, rela+16, 8);
				has_got_addends |= (type == 6 /*R_X86_64_GLOB_DAT*/ || type == 7 /*R_X86_64_JUMP_SLOT*/) && addend != 0;
			}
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

	GlibcElfSection dynstr = {};
	u64 const sym_size = is_64 ? 24 : 16; // Elf64_Sym and Elf32_Sym
	u64 sym_count = 0;
	if (dynsym != nullptr && versym != nullptr) {
		dynstr    = glibc_elf_section(&r, sections, dynsym->link);
		sym_count = gb_min(dynsym->size / sym_size, versym->size / 2);
	}

	if (is_library) {
		gb_printf_err("%s: the shared library %.*s needs a glibc newer than -minimum-glibc-version:%.*s and will not load on an older one\n",
		              severity, LIT(path), LIT(build_context.minimum_glibc_version_string));
	} else {
		gb_printf_err("Error: %.*s needs a glibc newer than -minimum-glibc-version:%.*s\n",
		              LIT(path), LIT(build_context.minimum_glibc_version_string));
	}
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
