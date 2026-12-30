// #define NO_ARRAY_BOUNDS_CHECK
#include "common.cpp"
#include "timings.cpp"
#include "tokenizer.cpp"
#if defined(GB_SYSTEM_WINDOWS)
	#pragma warning(push)
	#pragma warning(disable: 4505)
#endif
#include "big_int.cpp"
#include "big_rat.cpp"
#if defined(GB_SYSTEM_WINDOWS)
	#pragma warning(pop)
#endif
#include "exact_value.cpp"
#include "build_settings.cpp"
gb_internal void init_global_thread_pool(void) {
	isize thread_count = gb_max(build_context.thread_count, 1);
	isize worker_count = thread_count; // +1
	thread_pool_init(&global_thread_pool, worker_count, "ThreadPoolWorker");
}


gb_internal i64 PRINT_PEAK_USAGE(void) {
	if (build_context.show_more_timings) {
	#if defined(GB_SYSTEM_WINDOWS)
		PROCESS_MEMORY_COUNTERS p = {sizeof(p)};
		if (GetProcessMemoryInfo(GetCurrentProcess(), &p, sizeof(p))) {
			gb_printf("\n");
			gb_printf("Peak Memory Size: %.3f MiB\n", (cast(f64)p.PeakWorkingSetSize) / cast(f64)(1024ull * 1024ull));
			return cast(i64)p.PeakWorkingSetSize;
		}
	#endif
	}
	return 0;
}


gb_global BlockingMutex debugf_mutex;

gb_internal void debugf(char const *fmt, ...) {
	if (build_context.show_debug_messages) {
		mutex_lock(&debugf_mutex);
		gb_printf_err("[DEBUG] ");
		va_list va;
		va_start(va, fmt);
		(void)gb_printf_err_va(fmt, va);
		va_end(va);
		mutex_unlock(&debugf_mutex);
	}
}

gb_global Timings global_timings = {0};

#if defined(GB_SYSTEM_WINDOWS)
#include "llvm-c/Types.h"
#else
#include <llvm-c/Types.h>
#include <signal.h>
#include <sys/resource.h>
#endif

#include "parser.hpp"
#include "checker.hpp"

#include "asm_tables.cpp"
#include "glibc.cpp"

#include "parser.cpp"
#include "checker.cpp"
#include "fingerprint.cpp"
#include "docs.cpp"
#include "semantics_writer.cpp"

#include "cached.cpp"

#include "linker.cpp"
#include "bundle_command.cpp"

#include "llvm_backend.cpp"

#include "bug_report.cpp"

#if defined(GB_SYSTEM_OSX) || defined(GB_SYSTEM_UNIX)
int run_subprocess(const char *name, const char **args, bool honor_path = false, int *term_signal = nullptr);
#endif

// NOTE(bill): 'name' is used in debugging and profiling modes
gb_internal i32 system_exec_command_line_app_internal(bool exit_on_err, char const *name, char const *fmt, va_list va) {
	isize const cmd_cap = 64<<20; // 64 MiB should be more than enough
	char *cmd_line = gb_alloc_array(gb_heap_allocator(), char, cmd_cap);
	char *cmd_buf = cmd_line;
	defer (gb_free(gb_heap_allocator(), cmd_buf));
	isize cmd_len = 0;
	i32 exit_code = 0;

	cmd_len = gb_snprintf_va(cmd_line, cmd_cap-1, fmt, va);

	if (build_context.print_linker_flags) {
		// NOTE(bill): remove the first argument (the executable) from the executable list
		// and then print it for the "linker flags"
		while (*cmd_line && gb_char_is_space(*cmd_line)) {
			cmd_line++;
		}
		if (*cmd_line == '\"') for (cmd_line++; *cmd_line; cmd_line++) {
			if (*cmd_line == '\\') {
				cmd_line++;
				if (*cmd_line == '\"') {
					cmd_line++;
				}
			} else if (*cmd_line == '\"') {
				cmd_line++;
				break;
			}
		}
		while (*cmd_line && gb_char_is_space(*cmd_line)) {
			cmd_line++;
		}

		fprintf(stdout, "%s\n", cmd_line);
		return exit_code;
	}

#if defined(GB_SYSTEM_WINDOWS)
	STARTUPINFOW start_info = {gb_size_of(STARTUPINFOW)};
	PROCESS_INFORMATION pi = {0};
	String16 wcmd = {};

	start_info.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
	start_info.wShowWindow = SW_SHOW;
	start_info.hStdInput   = GetStdHandle(STD_INPUT_HANDLE);
	start_info.hStdOutput  = GetStdHandle(STD_OUTPUT_HANDLE);
	start_info.hStdError   = GetStdHandle(STD_ERROR_HANDLE);


	if (build_context.show_system_calls) {
		gb_printf_err("[SYSTEM CALL] %s\n", name);
		gb_printf_err("%.*s\n\n", cast(int)(cmd_len-1), cmd_line);
	}

	wcmd = string_to_string16(permanent_allocator(), make_string(cast(u8 *)cmd_line, cmd_len-1));
	if (CreateProcessW(nullptr, cast(wchar_t *)wcmd.text,
	                   nullptr, nullptr, true, 0, nullptr, nullptr,
	                   &start_info, &pi)) {
		WaitForSingleObject(pi.hProcess, INFINITE);
		GetExitCodeProcess(pi.hProcess, cast(DWORD *)&exit_code);

		CloseHandle(pi.hProcess);
		CloseHandle(pi.hThread);
	} else {
		// NOTE(bill): failed to create process
		gb_printf_err("Failed to execute command:\n\t%s\n", cmd_line);
		exit_code = -1;
	}

#elif defined(GB_SYSTEM_OSX) || defined(GB_SYSTEM_UNIX)
	if (build_context.show_system_calls) {
		gb_printf_err("[SYSTEM CALL] %s\n", name);
		gb_printf_err("%s\n\n", cmd_line);
	}

	int argc;
	char **argv = command_line_to_spawn_argv(cmd_line, &argc);

	exit_code = run_subprocess(argv[0], cast(const char**)(argv), true);
	gb_free(gb_heap_allocator(), argv);
#endif

	if (exit_on_err && exit_code) {
		exit(exit_code);
	}

	return exit_code;
}

gb_internal i32 system_exec_command_line_app(char const *name, char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	i32 exit_code = system_exec_command_line_app_internal(/* exit_on_err= */ false, name, fmt, va);
	va_end(va);
	return exit_code;
}

#if !defined(GB_SYSTEM_WINDOWS)
#include <spawn.h>
extern char **environ;
#endif

#if defined(GB_SYSTEM_WINDOWS)
BOOL WINAPI run_subprocess_ctrl_c_handler(DWORD signal) {
	switch (signal) {
	case CTRL_C_EVENT:
		// The child gets this ctrl-c too; outlive it so its executable can be removed.
		return true;
	default:
		return false;
	}
}

int run_subprocess(String const &exe_name, wchar_t *after_double_dash_raw) {
	gbAllocator a = heap_allocator();

	String16 wexe_name = string_to_string16(a, exe_name);
	defer (gb_free(a, wexe_name.text));

	isize args_len = 0;
	if (after_double_dash_raw) {
		args_len = string16_len(cast(u16 *)after_double_dash_raw);
	}

	isize cmd_len = wexe_name.len + 2;
	if (args_len > 0) cmd_len += args_len + 1;

	wchar_t *cmd_line = gb_alloc_array(a, wchar_t, cmd_len + 1);
	defer (gb_free(a, cmd_line));

	isize n = 0;
	cmd_line[n++] = '"';
	gb_memmove(cmd_line + n, wexe_name.text, wexe_name.len * gb_size_of(wchar_t));
	n += wexe_name.len;
	cmd_line[n++] = '"';
	if (args_len > 0) {
		cmd_line[n++] = ' ';
		gb_memmove(cmd_line + n, after_double_dash_raw, args_len * gb_size_of(wchar_t));
		n += args_len;
	}
	cmd_line[n] = '\0';

	STARTUPINFOW start_info = {gb_size_of(STARTUPINFOW)};
	PROCESS_INFORMATION pi = {0};

	int exit_code = 0;

	SetConsoleCtrlHandler(run_subprocess_ctrl_c_handler, true);
	if (CreateProcessW(nullptr, cmd_line,
	                   nullptr, nullptr, true, 0, nullptr, nullptr,
	                   &start_info, &pi)) {
		WaitForSingleObject(pi.hProcess, INFINITE);
		GetExitCodeProcess(pi.hProcess, cast(DWORD *)&exit_code);

		CloseHandle(pi.hProcess);
		CloseHandle(pi.hThread);
	} else {
		DWORD err_code = GetLastError();
		char *err_msg = nullptr;
		FormatMessageA(
			FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS,
			nullptr,
			err_code,
			MAKELANGID(LANG_NEUTRAL, SUBLANG_DEFAULT),
			cast(LPSTR)&err_msg,
			0,
			nullptr
		);

		String cmd_line_utf8 = string16_to_string(a, make_string16(cast(u16 *)cmd_line, n));
		gb_printf_err("Failed to execute command:\n\t%.*s\n", LIT(cmd_line_utf8));

		if (err_msg) {
			gb_printf_err("Windows Error [%lu]: %s\n", err_code, err_msg);
			LocalFree(err_msg);
		}

		gb_free(a, cmd_line_utf8.text);
		exit_code = -1;
	}
	SetConsoleCtrlHandler(run_subprocess_ctrl_c_handler, false);

	return exit_code;
}
#else
int run_subprocess(const char *name, const char **args, bool honor_path, int *term_signal) {
	pid_t pid;
	int status;

	struct sigaction ignore = {};
	ignore.sa_handler = SIG_IGN;
	sigemptyset(&ignore.sa_mask);
	struct sigaction old_int  = {};
	struct sigaction old_quit = {};
	sigaction(SIGINT,  &ignore, &old_int);
	sigaction(SIGQUIT, &ignore, &old_quit);
	defer ({
		sigaction(SIGINT,  &old_int,  nullptr);
		sigaction(SIGQUIT, &old_quit, nullptr);
	});

	sigset_t child_defaults;
	sigemptyset(&child_defaults);
	if (old_int.sa_handler  != SIG_IGN) sigaddset(&child_defaults, SIGINT);
	if (old_quit.sa_handler != SIG_IGN) sigaddset(&child_defaults, SIGQUIT);

	posix_spawnattr_t attr;
	posix_spawnattr_init(&attr);
	posix_spawnattr_setsigdefault(&attr, &child_defaults);
	posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGDEF);
	defer (posix_spawnattr_destroy(&attr));

	char const *original_arg0 = args[0];
	String exec_name = make_string_c(args[0]);
	exec_name = last_path_element(exec_name);
	char *arg0 = alloc_cstring(gb_heap_allocator(), exec_name);
	args[0] = arg0;
	defer ({
		args[0] = original_arg0;
		gb_free(gb_heap_allocator(), arg0);
	});

	if (!honor_path) {
		status = posix_spawn(&pid, name, NULL, &attr, (char *const *)args, environ);
	} else {
		status = posix_spawnp(&pid, name, NULL, &attr, (char *const *)args, environ);
	}
	if (status != 0) {
		gb_printf_err("Could not spawn subprocess: %s: %s\n", args[0], strerror(status));
		return -1;
	}

	for (;;) {
		if (waitpid(pid, &status, 0) < 0) {
			if (errno == EINTR) {
				continue;
			}
			gb_printf_err("Could not wait on subprocess: (pid: %d): %s\n", pid, strerror(errno));
			return -1;
		}

		if (WIFEXITED(status)) {
			return WEXITSTATUS(status);
		} else if (WIFSIGNALED(status)) {
			if (term_signal) {
				*term_signal = WTERMSIG(status);
			} else {
				gb_printf_err("%s was terminated by signal %d\n", args[0], WTERMSIG(status));
			}
			return 128 + WTERMSIG(status);
		}
	}
	GB_PANIC("Subprocess failure");
}
#endif

#if defined(GB_SYSTEM_WINDOWS)
#define popen _popen
#define pclose _pclose
#endif

gb_internal bool system_exec_command_line_app_output(char const *command, gbString *output) {
	GB_ASSERT(output);

	u8 buffer[256];
	FILE *stream;
	stream = popen(command, "r");
	if (!stream) {
		return false;
	}

	while (!feof(stream)) {
		size_t n = fread(buffer, 1, 255, stream);
		*output = gb_string_append_length(*output, buffer, n);

		if (ferror(stream)) {
			pclose(stream);
			return false;
		}
	}
	if (pclose(stream) != 0) {
		return false;
	}

	if (build_context.show_system_calls) {
		gb_printf_err("[SYSTEM CALL OUTPUT] %s -> %s\n", command, *output);
	}

	return true;
}

gb_internal Array<String> setup_args(int argc, char const **argv, isize *double_dash_pos, wchar_t **after_double_dash_raw) {
	gbAllocator a = heap_allocator();

#if defined(GB_SYSTEM_WINDOWS)
	int wargc = 0;
	wchar_t **wargv = command_line_to_wargv(GetCommandLineW(), &wargc, double_dash_pos, after_double_dash_raw);
	auto args = array_make<String>(a, 0, wargc);
	for (isize i = 0; i < wargc; i++) {
		u16 *warg = cast(u16 *)wargv[i];
		isize wlen = string16_len(warg);
		String16 wstr = make_string16(warg, wlen);
		String arg = string16_to_string(a, wstr);
		if (arg.len > 0) {
			array_add(&args, arg);
		} else if (double_dash_pos && *double_dash_pos > 0 && args.count < *double_dash_pos) {
			*double_dash_pos -= 1;
		}
	}
	return args;
#else
	auto args = array_make<String>(a, 0, argc);
	for (isize i = 0; i < argc; i++) {
		String arg = make_string_c(argv[i]);
		if (arg.len > 0) {
			array_add(&args, arg);
		}
	}
	return args;
#endif
}

gb_internal void print_usage_line(i32 indent, char const *fmt, ...) {
	while (indent --> 0) {
		gb_printf("\t");
	}
	va_list va;
	va_start(va, fmt);
	gb_printf_va(fmt, va);
	va_end(va);
	gb_printf("\n");
}

gb_internal void usage(String argv0, String argv1 = {}) {
	if (argv1 == "run.") {
		print_usage_line(0, "Did you mean 'odin run .'?");
	} else if (argv1 == "build.") {
		print_usage_line(0, "Did you mean 'odin build .'?");
	}
	print_usage_line(0, "%.*s is a tool for managing Odin source code.", LIT(argv0));
	print_usage_line(0, "Usage:");
	print_usage_line(1, "%.*s command [arguments]", LIT(argv0));
	print_usage_line(0, "Commands:");
	print_usage_line(1, "build             Compiles directory of .odin files, as an executable.");
	print_usage_line(1, "                  One must contain the program's entry point, all must be in the same package.");
	print_usage_line(1, "run               Same as 'build', but also then runs the newly compiled executable.");
	print_usage_line(1, "bundle            Bundles a directory in a specific layout for that platform.");
	print_usage_line(1, "clear-cache       Clears an incremental compilation cache.");
	print_usage_line(1, "check             Parses and type checks a directory of .odin files.");
	print_usage_line(1, "strip-semicolon   Parses, type checks, and removes unneeded semicolons from the entire program.");
	print_usage_line(1, "test              Builds and runs procedures with the attribute @(test) in the initial package.");
	print_usage_line(1, "doc               Generates documentation from a directory of .odin files.");
	print_usage_line(1, "version           Prints version.");
	print_usage_line(1, "report            Prints information useful to reporting a bug.");
	print_usage_line(1, "root              Prints the root path where Odin looks for the builtin collections.");
	print_usage_line(0, "");
	print_usage_line(0, "For further details on a command, invoke command help:");
	print_usage_line(1, "e.g. `odin build -help` or `odin help build`");
}

enum BuildFlagKind {
	BuildFlag_Invalid,

	BuildFlag_Help,
	BuildFlag_SingleFile,

	BuildFlag_OutFile,
	BuildFlag_OptimizationMode,
	BuildFlag_ShowTimings,
	BuildFlag_ShowUnused,
	BuildFlag_ShowUnusedWithLocation,
	BuildFlag_ShowMoreTimings,
	BuildFlag_ShowImportGraph,
	BuildFlag_ExportTimings,
	BuildFlag_ExportTimingsFile,
	BuildFlag_ExportDependencies,
	BuildFlag_ExportDependenciesFile,
	BuildFlag_ShowSystemCalls,
	BuildFlag_ThreadCount,
	BuildFlag_KeepTempFiles,
	BuildFlag_Collection,
	BuildFlag_SandboxRoot,
	BuildFlag_Define,
	BuildFlag_BuildMode,
	BuildFlag_KeepExecutable,
	BuildFlag_Target,
	BuildFlag_Subtarget,
	BuildFlag_Debug,
	BuildFlag_DisableAssert,
	BuildFlag_NoBoundsCheck,
	BuildFlag_WebkitSwitchWorkaround,
	BuildFlag_NoTypeAssert,
	BuildFlag_LifetimeMarkers,
	BuildFlag_NoDynamicLiterals,
	BuildFlag_DynamicLiterals,
	BuildFlag_NoCRT,
	BuildFlag_ChainLoader,
	BuildFlag_NoRPath,
	BuildFlag_NoEntryPoint,
	BuildFlag_NoEscapeAnalysis,
	BuildFlag_NoAtomicAnalysis,
	BuildFlag_Linker,
	BuildFlag_Incremental,
	BuildFlag_VerifyIncremental,
	BuildFlag_UseSeparateModules,
	BuildFlag_UseSingleModule,
	BuildFlag_NoThreadedChecker,
	BuildFlag_ShowDebugMessages,
	BuildFlag_DidYouMeanLimit,

	BuildFlag_ShowDefineables,
	BuildFlag_ExportDefineables,
	BuildFlag_Overlay,
	BuildFlag_Workspace,
	BuildFlag_ExportSemantics,
	BuildFlag_ExportSemanticsFile,
	BuildFlag_ExportSemanticsFor,
	BuildFlag_IgnoreUnusedDefineables,

	BuildFlag_Vet,
	BuildFlag_VetShadowing,
	BuildFlag_VetUnused,
	BuildFlag_VetUnusedImports,
	BuildFlag_VetUnusedVariables,
	BuildFlag_VetUnusedProcedures,
	BuildFlag_VetUsingStmt,
	BuildFlag_VetUsingParam,
	BuildFlag_VetStyle,
	BuildFlag_VetSemicolon,
	BuildFlag_VetCast,
	BuildFlag_VetTabs,
	BuildFlag_VetWhenShadowing,
	BuildFlag_VetNilDeref,
	BuildFlag_VetUninitialized,
	BuildFlag_VetAtomicAccess,
	BuildFlag_VetPackages,

	BuildFlag_CustomAttribute,
	BuildFlag_IgnoreUnknownAttributes,
	BuildFlag_ExtraLinkerFlags,
	BuildFlag_ExtraAssemblerFlags,
	BuildFlag_Microarch,
	BuildFlag_TargetFeatures,
	BuildFlag_StrictTargetFeatures,
	BuildFlag_MinimumOSVersion,
	BuildFlag_MinimumGlibcVersion,
	BuildFlag_NoThreadLocal,

	BuildFlag_RelocMode,
	BuildFlag_StackProtector,
	BuildFlag_DisableRedZone,

	BuildFlag_DisableUnwind,

	BuildFlag_DisallowDo,
	BuildFlag_DefaultToNilAllocator,
	BuildFlag_DefaultToPanicAllocator,
	BuildFlag_StrictStyle,
	BuildFlag_StrictStylePackages,
	BuildFlag_ForeignErrorProcedures,
	BuildFlag_NoRTTI,
	BuildFlag_DynamicMapCalls,
	BuildFlag_ObfuscateSourceCodeLocations,
	BuildFlag_SourceCodeLocations,
	BuildFlag_PathPrefixMap,

	BuildFlag_Compact,
	BuildFlag_GlobalDefinitions,
	BuildFlag_GoToDefinitions,

	BuildFlag_Short,
	BuildFlag_InSourceOrder,
	BuildFlag_AllPackages,
	BuildFlag_DocFormat,

	BuildFlag_IgnoreWarnings,
	BuildFlag_WarningsAsErrors,
	BuildFlag_TerseErrors,
	BuildFlag_VerboseErrors,
	BuildFlag_JsonErrors,
	BuildFlag_ErrorPosStyle,
	BuildFlag_MaxErrorCount,

	BuildFlag_MinLinkLibs,

	BuildFlag_PrintLinkerFlags,
	BuildFlag_ExportLinkedLibraries,

	BuildFlag_IntegerDivisionByZero,

	BuildFlag_BuildDiagnostics,

	BuildFlag_Bedrock,
	BuildFlag_DisableNonConstantGlobals,
	BuildFlag_DisableInitFini,

	// internal use only
	BuildFlag_InternalFastISel,
	BuildFlag_InternalIgnoreLazy,
	BuildFlag_InternalIgnoreLLVMBuild,
	BuildFlag_InternalIgnorePanic,
	BuildFlag_InternalModulePerFile,
	BuildFlag_InternalVerifyFingerprints,
	BuildFlag_InternalProfileProcedures,
	BuildFlag_InternalShadowOverlays,
	BuildFlag_InternalReuseOverlays,
	BuildFlag_InternalVerifyOverlays,
	BuildFlag_InternalVerifyOverlayLinks,
	BuildFlag_InternalNoInline,
	BuildFlag_InternalByReference,
	BuildFlag_InternalWeakMonomorphization,
	BuildFlag_InternalLLVMVerification,
	BuildFlag_InternalLLVMNoSROA,
	BuildFlag_InternalEnableRVO,
	BuildFlag_InternalGlobalEntityGraph,
	BuildFlag_InternalShuffleGlobalEntities,
	BuildFlag_InternalCheckGlobalEdges,

	BuildFlag_Sanitize,
	BuildFlag_LTO,

#if defined(GB_SYSTEM_WINDOWS)
	BuildFlag_IgnoreVsSearch,
#endif
	BuildFlag_ResourceFile,
	BuildFlag_WindowsPdbName,
	BuildFlag_Subsystem,

	BuildFlag_AndroidKeystore,
	BuildFlag_AndroidKeystoreAlias,
	BuildFlag_AndroidKeystorePassword,

#if !defined(GB_SYSTEM_WINDOWS)
	BuildFlag_WindowsSDKRoot,
#endif

	BuildFlag_COUNT,
};

enum BuildFlagParamKind {
	BuildFlagParam_None,

	BuildFlagParam_Boolean,
	BuildFlagParam_Integer,
	BuildFlagParam_Float,
	BuildFlagParam_String,
	BuildFlagParam_OptionalString,

	BuildFlagParam_COUNT,
};

struct BuildFlag {
	BuildFlagKind      kind;
	String             name;
	BuildFlagParamKind param_kind;
	u64                command_support;
	bool               allow_multiple;
};


gb_internal void add_flag(Array<BuildFlag> *build_flags, BuildFlagKind kind, String name, BuildFlagParamKind param_kind, u64 command_support, bool allow_multiple=false) {
	BuildFlag flag = {kind, name, param_kind, command_support, allow_multiple};
	array_add(build_flags, flag);
}

// Writes a did-you-mean message for formerly deprecated flags.
gb_internal void did_you_mean_flag(String flag) {
	gbAllocator a = heap_allocator();
	String name = copy_string(a, flag);
	defer (gb_free(a, name.text));
	string_to_lower(&name);

	if (name == "opt") {
		gb_printf_err("`-opt` is an unrecognized option. Did you mean `-o`?\n");
		return;
	}
	gb_printf_err("Unknown flag: '%.*s'\n", LIT(flag));
}

// Include new flags in the object key by default.
gb_internal bool build_flag_in_fingerprint(BuildFlagKind kind) {
	switch (kind) {
	// Resolved defines and output names are tracked separately.
	case BuildFlag_Define:
	case BuildFlag_OutFile:

	// Scheduling and cache controls
	case BuildFlag_ThreadCount:
	case BuildFlag_NoThreadedChecker:
	case BuildFlag_KeepTempFiles:
	case BuildFlag_InternalShuffleGlobalEntities:
	case BuildFlag_InternalVerifyFingerprints:
	case BuildFlag_Incremental:
	case BuildFlag_VerifyIncremental:

	// Timings and reports
	case BuildFlag_InternalProfileProcedures:
	case BuildFlag_InternalShadowOverlays:
	case BuildFlag_InternalReuseOverlays:
	case BuildFlag_InternalVerifyOverlays:
	case BuildFlag_InternalVerifyOverlayLinks:
	case BuildFlag_ShowTimings:
	case BuildFlag_ShowMoreTimings:
	case BuildFlag_ExportTimings:
	case BuildFlag_ExportTimingsFile:
	case BuildFlag_ShowDebugMessages:
	case BuildFlag_ShowSystemCalls:
	case BuildFlag_ShowImportGraph:
	case BuildFlag_ShowDefineables:
	case BuildFlag_ExportDefineables:
	case BuildFlag_ExportLinkedLibraries:
	case BuildFlag_ExportDependencies:
	case BuildFlag_ExportDependenciesFile:

	// Diagnostics. Keep -error-pos-style because programs can read ODIN_ERROR_POS_STYLE.
	case BuildFlag_TerseErrors:
	case BuildFlag_VerboseErrors:
	case BuildFlag_JsonErrors:
	case BuildFlag_MaxErrorCount:
	case BuildFlag_DidYouMeanLimit:
	case BuildFlag_IgnoreWarnings:
	case BuildFlag_WarningsAsErrors:

	// Linker inputs and output
	case BuildFlag_ExtraLinkerFlags:
	case BuildFlag_PrintLinkerFlags:
	case BuildFlag_WindowsPdbName:
	case BuildFlag_ResourceFile:
		return false;
	}
	return true;
}

gb_internal bool parse_build_flags(Array<String> args, Fingerprint *args_fingerprint) {
	auto build_flags = array_make<BuildFlag>(heap_allocator(), 0, BuildFlag_COUNT);
	add_flag(&build_flags, BuildFlag_Help,                    str_lit("help"),                      BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_SingleFile,              str_lit("file"),                      BuildFlagParam_None,    Command__does_build | Command__does_check);
	add_flag(&build_flags, BuildFlag_OutFile,                 str_lit("out"),                       BuildFlagParam_String,  Command__does_build | Command_test | Command_doc | Command_bundle_android);
	add_flag(&build_flags, BuildFlag_OptimizationMode,        str_lit("o"),                         BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_ShowTimings,             str_lit("show-timings"),              BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_ShowMoreTimings,         str_lit("show-more-timings"),         BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_ShowImportGraph,         str_lit("show-import-graph"),         BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_ExportTimings,           str_lit("export-timings"),            BuildFlagParam_String,  Command__does_check);
	add_flag(&build_flags, BuildFlag_ExportTimingsFile,       str_lit("export-timings-file"),       BuildFlagParam_String,  Command__does_check);
	add_flag(&build_flags, BuildFlag_ExportDependencies,      str_lit("export-dependencies"),       BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_ExportDependenciesFile,  str_lit("export-dependencies-file"),  BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_ShowUnused,              str_lit("show-unused"),               BuildFlagParam_None,    Command_check);
	add_flag(&build_flags, BuildFlag_ShowUnusedWithLocation,  str_lit("show-unused-with-location"), BuildFlagParam_None,    Command_check);
	add_flag(&build_flags, BuildFlag_ShowSystemCalls,         str_lit("show-system-calls"),         BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_ThreadCount,             str_lit("thread-count"),              BuildFlagParam_Integer, Command_all);
	add_flag(&build_flags, BuildFlag_KeepTempFiles,           str_lit("keep-temp-files"),           BuildFlagParam_None,    Command__does_build | Command_strip_semicolon);
	add_flag(&build_flags, BuildFlag_Collection,              str_lit("collection"),                BuildFlagParam_String,  Command__does_check);
	add_flag(&build_flags, BuildFlag_SandboxRoot,             str_lit("sandbox-root"),              BuildFlagParam_String,  Command__does_check, true);
	add_flag(&build_flags, BuildFlag_Define,                  str_lit("define"),                    BuildFlagParam_String,  Command__does_check, true);
	add_flag(&build_flags, BuildFlag_BuildMode,               str_lit("build-mode"),                BuildFlagParam_String,  Command__does_build); // Commands_build is not used to allow for a better error message
	add_flag(&build_flags, BuildFlag_KeepExecutable,          str_lit("keep-executable"),           BuildFlagParam_None,    Command__does_build | Command_test);
	add_flag(&build_flags, BuildFlag_Target,                  str_lit("target"),                    BuildFlagParam_String,  Command__does_check);
	add_flag(&build_flags, BuildFlag_Subtarget,               str_lit("subtarget"),                 BuildFlagParam_String,  Command__does_check);
	add_flag(&build_flags, BuildFlag_Debug,                   str_lit("debug"),                     BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_DisableAssert,           str_lit("disable-assert"),            BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_NoBoundsCheck,           str_lit("no-bounds-check"),           BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_WebkitSwitchWorkaround,  str_lit("webkit-switch-workaround"),  BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_NoTypeAssert,            str_lit("no-type-assert"),            BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_LifetimeMarkers,         str_lit("lifetime-markers"),          BuildFlagParam_None,    Command__does_build);
	add_flag(&build_flags, BuildFlag_NoThreadLocal,           str_lit("no-thread-local"),           BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_NoDynamicLiterals,       str_lit("no-dynamic-literals"),       BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_DynamicLiterals,         str_lit("dynamic-literals"),          BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_NoCRT,                   str_lit("no-crt"),                    BuildFlagParam_None,    Command__does_build);
	add_flag(&build_flags, BuildFlag_ChainLoader,             str_lit("chain-loader"),              BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_NoRPath,                 str_lit("no-rpath"),                  BuildFlagParam_None,    Command__does_build);
	add_flag(&build_flags, BuildFlag_NoEntryPoint,            str_lit("no-entry-point"),            BuildFlagParam_None,    Command__does_check &~ Command_test);
	add_flag(&build_flags, BuildFlag_NoEscapeAnalysis,        str_lit("no-escape-analysis"),        BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_NoAtomicAnalysis,        str_lit("no-atomic-analysis"),        BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_Linker,                  str_lit("linker"),                    BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_Incremental,             str_lit("incremental"),               BuildFlagParam_OptionalString, Command__does_build);
	add_flag(&build_flags, BuildFlag_VerifyIncremental,       str_lit("verify-incremental"),        BuildFlagParam_OptionalString, Command__does_build);
	add_flag(&build_flags, BuildFlag_UseSeparateModules,      str_lit("use-separate-modules"),      BuildFlagParam_None,    Command__does_build);
	add_flag(&build_flags, BuildFlag_UseSingleModule,         str_lit("use-single-module"),         BuildFlagParam_None,    Command__does_build);
	add_flag(&build_flags, BuildFlag_NoThreadedChecker,       str_lit("no-threaded-checker"),       BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_ShowDebugMessages,       str_lit("show-debug-messages"),       BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_DidYouMeanLimit,         str_lit("did-you-mean-limit"),        BuildFlagParam_Integer, Command__does_check);

	add_flag(&build_flags, BuildFlag_ShowDefineables,         str_lit("show-defineables"),          BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_ExportDefineables,       str_lit("export-defineables"),        BuildFlagParam_String,  Command__does_check);
	add_flag(&build_flags, BuildFlag_Overlay,                 str_lit("overlay"),                   BuildFlagParam_String,  Command__does_check);
	add_flag(&build_flags, BuildFlag_Workspace,               str_lit("workspace"),                 BuildFlagParam_None,    Command_check);
	add_flag(&build_flags, BuildFlag_ExportSemantics,         str_lit("export-semantics"),          BuildFlagParam_String,  Command_check);
	add_flag(&build_flags, BuildFlag_ExportSemanticsFile,     str_lit("export-semantics-file"),     BuildFlagParam_String,  Command_check);
	add_flag(&build_flags, BuildFlag_ExportSemanticsFor,      str_lit("export-semantics-for"),      BuildFlagParam_String,  Command_check, true);
	add_flag(&build_flags, BuildFlag_IgnoreUnusedDefineables, str_lit("ignore-unused-defineables"), BuildFlagParam_None,    Command__does_check);

	add_flag(&build_flags, BuildFlag_Vet,                     str_lit("vet"),                       BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetUnused,               str_lit("vet-unused"),                BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetUnusedVariables,      str_lit("vet-unused-variables"),      BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetUnusedProcedures,     str_lit("vet-unused-procedures"),     BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetUnusedImports,        str_lit("vet-unused-imports"),        BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetShadowing,            str_lit("vet-shadowing"),             BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetUsingStmt,            str_lit("vet-using-stmt"),            BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetUsingParam,           str_lit("vet-using-param"),           BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetStyle,                str_lit("vet-style"),                 BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetSemicolon,            str_lit("vet-semicolon"),             BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetCast,                 str_lit("vet-cast"),                  BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetTabs,                 str_lit("vet-tabs"),                  BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetWhenShadowing,        str_lit("vet-when-shadowing"),        BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetNilDeref,             str_lit("vet-nil-deref"),             BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetUninitialized,        str_lit("vet-uninitialized"),         BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetAtomicAccess,         str_lit("vet-atomic-access"),         BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_VetPackages,             str_lit("vet-packages"),              BuildFlagParam_String,  Command__does_check);

	add_flag(&build_flags, BuildFlag_CustomAttribute,         str_lit("custom-attribute"),          BuildFlagParam_String,  Command__does_check, true);
	add_flag(&build_flags, BuildFlag_IgnoreUnknownAttributes, str_lit("ignore-unknown-attributes"), BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_ExtraLinkerFlags,        str_lit("extra-linker-flags"),        BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_ExtraAssemblerFlags,     str_lit("extra-assembler-flags"),     BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_Microarch,               str_lit("microarch"),                 BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_TargetFeatures,          str_lit("target-features"),           BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_StrictTargetFeatures,    str_lit("strict-target-features"),    BuildFlagParam_None,    Command__does_build);
	add_flag(&build_flags, BuildFlag_MinimumOSVersion,        str_lit("minimum-os-version"),        BuildFlagParam_String,  Command__does_check | Command_bundle_android);
	add_flag(&build_flags, BuildFlag_MinimumGlibcVersion,     str_lit("minimum-glibc-version"),     BuildFlagParam_String,  Command__does_check);

	add_flag(&build_flags, BuildFlag_RelocMode,               str_lit("reloc-mode"),                BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_StackProtector,          str_lit("stack-protector"),           BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_DisableRedZone,          str_lit("disable-red-zone"),          BuildFlagParam_None,    Command__does_build);

	add_flag(&build_flags, BuildFlag_DisableUnwind,           str_lit("disable-unwind"),          BuildFlagParam_None,    Command__does_build);

	add_flag(&build_flags, BuildFlag_DisallowDo,              str_lit("disallow-do"),               BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_DefaultToNilAllocator,   str_lit("default-to-nil-allocator"),  BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_DefaultToPanicAllocator, str_lit("default-to-panic-allocator"),BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_StrictStyle,             str_lit("strict-style"),              BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_StrictStylePackages,     str_lit("strict-style-packages"),     BuildFlagParam_String,  Command__does_check);
	add_flag(&build_flags, BuildFlag_ForeignErrorProcedures,  str_lit("foreign-error-procedures"),  BuildFlagParam_None,    Command__does_check);

	add_flag(&build_flags, BuildFlag_NoRTTI,                  str_lit("no-rtti"),                   BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_NoRTTI,                  str_lit("disallow-rtti"),             BuildFlagParam_None,    Command__does_check);

	add_flag(&build_flags, BuildFlag_DynamicMapCalls,         str_lit("dynamic-map-calls"),         BuildFlagParam_None,    Command__does_check);

	add_flag(&build_flags, BuildFlag_ObfuscateSourceCodeLocations, str_lit("obfuscate-source-code-locations"), BuildFlagParam_None,    Command__does_build);
	add_flag(&build_flags, BuildFlag_SourceCodeLocations, 		str_lit("source-code-locations"), 		BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_PathPrefixMap,           str_lit("path-prefix-map"),           BuildFlagParam_String,  Command__does_check, true);

	add_flag(&build_flags, BuildFlag_Short,                   str_lit("short"),                     BuildFlagParam_None,    Command_doc);
	add_flag(&build_flags, BuildFlag_InSourceOrder,           str_lit("in-source-order"),           BuildFlagParam_None,    Command_doc);
	add_flag(&build_flags, BuildFlag_AllPackages,             str_lit("all-packages"),              BuildFlagParam_None,    Command_doc | Command_test | Command_build);
	add_flag(&build_flags, BuildFlag_DocFormat,               str_lit("doc-format"),                BuildFlagParam_None,    Command_doc);

	add_flag(&build_flags, BuildFlag_IgnoreWarnings,          str_lit("ignore-warnings"),           BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_WarningsAsErrors,        str_lit("warnings-as-errors"),        BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_TerseErrors,             str_lit("terse-errors"),              BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_VerboseErrors,           str_lit("verbose-errors"),            BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_JsonErrors,              str_lit("json-errors"),               BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_ErrorPosStyle,           str_lit("error-pos-style"),           BuildFlagParam_String,  Command_all);
	add_flag(&build_flags, BuildFlag_MaxErrorCount,           str_lit("max-error-count"),           BuildFlagParam_Integer, Command_all);

	add_flag(&build_flags, BuildFlag_MinLinkLibs,             str_lit("min-link-libs"),             BuildFlagParam_None,    Command__does_build);
	add_flag(&build_flags, BuildFlag_ExportLinkedLibraries,   str_lit("export-linked-libs-file"),   BuildFlagParam_String,  Command__does_check);

	add_flag(&build_flags, BuildFlag_PrintLinkerFlags,        str_lit("print-linker-flags"),        BuildFlagParam_None,    Command_build);

	add_flag(&build_flags, BuildFlag_IntegerDivisionByZero,   str_lit("integer-division-by-zero"),  BuildFlagParam_String, Command__does_check);

	add_flag(&build_flags, BuildFlag_BuildDiagnostics,        str_lit("build-diagnostics"),         BuildFlagParam_None,    Command__does_build);

	add_flag(&build_flags, BuildFlag_Bedrock,                 str_lit("bedrock"),                   BuildFlagParam_None,    Command__does_check);
	add_flag(&build_flags, BuildFlag_DisableNonConstantGlobals, str_lit("disable-non-constant-globals"), BuildFlagParam_None, Command__does_check);
	add_flag(&build_flags, BuildFlag_DisableInitFini,         str_lit("disable-init-fini"),         BuildFlagParam_None,    Command__does_check);

	add_flag(&build_flags, BuildFlag_InternalFastISel,        str_lit("internal-fast-isel"),        BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_InternalIgnoreLazy,      str_lit("internal-ignore-lazy"),      BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_InternalIgnoreLLVMBuild, str_lit("internal-ignore-llvm-build"),BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_InternalIgnorePanic,     str_lit("internal-ignore-panic"),     BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_InternalModulePerFile,   str_lit("internal-module-per-file"),  BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_InternalVerifyFingerprints, str_lit("internal-verify-fingerprints"), BuildFlagParam_String,         Command_build | Command_test);
	add_flag(&build_flags, BuildFlag_InternalProfileProcedures,  str_lit("internal-profile-procedures"),  BuildFlagParam_None,           Command_build | Command_test);
	add_flag(&build_flags, BuildFlag_InternalReuseOverlays,     str_lit("internal-reuse-overlays"),      BuildFlagParam_None,           Command_build | Command_test);
	add_flag(&build_flags, BuildFlag_InternalVerifyOverlayLinks, str_lit("internal-verify-overlay-links"), BuildFlagParam_None,           Command_build | Command_test);
	add_flag(&build_flags, BuildFlag_InternalVerifyOverlays,     str_lit("internal-verify-overlays"),     BuildFlagParam_None,           Command_build | Command_test);
	add_flag(&build_flags, BuildFlag_InternalShadowOverlays,     str_lit("internal-shadow-overlays"),     BuildFlagParam_None,           Command_build | Command_test);
	add_flag(&build_flags, BuildFlag_InternalNoInline,        str_lit("internal-no-inline"),        BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_InternalByReference,     str_lit("internal-by-reference"),     BuildFlagParam_None,    Command_all);
	add_flag(&build_flags, BuildFlag_InternalWeakMonomorphization, str_lit("internal-weak-monomorphization"), BuildFlagParam_None, Command_all);
	add_flag(&build_flags, BuildFlag_InternalLLVMVerification, str_lit("internal-ignore-llvm-verification"), BuildFlagParam_None, Command_all);
	add_flag(&build_flags, BuildFlag_InternalLLVMNoSROA,      str_lit("internal-llvm-no-sroa"), BuildFlagParam_None, Command_all);
	add_flag(&build_flags, BuildFlag_InternalEnableRVO,       str_lit("internal-enable-rvo"), BuildFlagParam_None, Command_all);
	add_flag(&build_flags, BuildFlag_InternalGlobalEntityGraph, str_lit("internal-global-entity-graph"), BuildFlagParam_None, Command__does_check);
	add_flag(&build_flags, BuildFlag_InternalShuffleGlobalEntities, str_lit("internal-shuffle-global-entities"), BuildFlagParam_Integer, Command__does_check);
	add_flag(&build_flags, BuildFlag_InternalCheckGlobalEdges, str_lit("internal-check-global-edges"), BuildFlagParam_None, Command__does_check);


	add_flag(&build_flags, BuildFlag_Sanitize,                str_lit("sanitize"),                  BuildFlagParam_String,  Command__does_build, true);
	add_flag(&build_flags, BuildFlag_LTO,                     str_lit("lto"),                       BuildFlagParam_String,  Command__does_build);


#if defined(GB_SYSTEM_WINDOWS)
	add_flag(&build_flags, BuildFlag_IgnoreVsSearch,          str_lit("ignore-vs-search"),          BuildFlagParam_None,    Command__does_build);
#endif
	add_flag(&build_flags, BuildFlag_ResourceFile,            str_lit("resource"),                  BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_WindowsPdbName,          str_lit("pdb-name"),                  BuildFlagParam_String,  Command__does_build);
	add_flag(&build_flags, BuildFlag_Subsystem,               str_lit("subsystem"),                 BuildFlagParam_String,  Command__does_build);

	add_flag(&build_flags, BuildFlag_AndroidKeystore,         str_lit("android-keystore"),          BuildFlagParam_String,  Command_bundle_android);
	add_flag(&build_flags, BuildFlag_AndroidKeystoreAlias,    str_lit("android-keystore-alias"),    BuildFlagParam_String,  Command_bundle_android);
	add_flag(&build_flags, BuildFlag_AndroidKeystorePassword, str_lit("android-keystore-password"), BuildFlagParam_String,  Command_bundle_android);

#if !defined(GB_SYSTEM_WINDOWS)
	add_flag(&build_flags, BuildFlag_WindowsSDKRoot,          str_lit("windows-sdk-root"),          BuildFlagParam_String,  Command__does_build);
#endif


	isize first_flag = build_context.command_kind == Command_bundle_android ? 4 : 3;
	GB_ASSERT(args.count >= first_flag);

	// The cache flag can appear last. Start with argv[0], the command and the input path.
	for (isize i = 0; i < first_flag; i++) {
		fp_add(args_fingerprint, args[i]);
	}

	bool set_flags[BuildFlag_COUNT] = {};
	bool bad_flags = false;
	for (isize i = first_flag; i < args.count; i++) {
		String flag = args[i];
		if (flag[0] != '-') {
			gb_printf_err("Invalid flag: %.*s\n", LIT(flag));
			continue;
		}

		if (string_starts_with(flag, str_lit("--"))) {
			flag = substring(flag, 1, flag.len);
		}

		String name = substring(flag, 1, flag.len);
		isize end = 0;
		bool have_equals = false;
		for (; end < name.len; end++) {
			if (name[end] == ':') break;
			if (name[end] == '=') {
				have_equals = true;
				break;
			}
		}

		name = substring(name, 0, end);
		String param = {};
		if (end < flag.len-1) param = substring(flag, 2+end, flag.len);

		bool is_supported = true;
		bool found = false;

		BuildFlag found_bf = {};
		for (BuildFlag const &bf : build_flags) {
			if (bf.name == name) {
				found = true;
				found_bf = bf;
				if ((bf.command_support & build_context.command_kind) == 0) {
					is_supported = false;
					break;
				}

				if (set_flags[bf.kind]) {
					gb_printf_err("Previous flag set: '%.*s'\n", LIT(name));
					bad_flags = true;
				} else {
					ExactValue value = {};
					bool ok = false;
					if (bf.param_kind == BuildFlagParam_None) {
						if (param.len == 0) {
							ok = true;
						} else {
							gb_printf_err("Flag '%.*s' was not expecting a parameter '%.*s'\n", LIT(name), LIT(param));
							bad_flags = true;
						}
					} else if (param.len == 0 && bf.param_kind != BuildFlagParam_OptionalString) {
						gb_printf_err("Flag missing for '%.*s'\n", LIT(name));
						bad_flags = true;
					} else {
						ok = true;
						switch (bf.param_kind) {
						default: {
							ok = false;
						} break;
						case BuildFlagParam_Boolean: {
							if (str_eq_ignore_case(param, str_lit("t")) ||
								str_eq_ignore_case(param, str_lit("true")) ||
								param == "1") {
								value = exact_value_bool(true);
							} else if (str_eq_ignore_case(param, str_lit("f")) ||
									   str_eq_ignore_case(param, str_lit("false")) ||
									   param == "0") {
								value = exact_value_bool(false);
							} else {
								gb_printf_err("Invalid flag parameter for '%.*s' : '%.*s'\n", LIT(name), LIT(param));
							}
						} break;
						case BuildFlagParam_Integer: {
							value = exact_value_integer_from_string(param);
						} break;
						case BuildFlagParam_Float: {
							value = exact_value_float_from_string(param);
						} break;
						case BuildFlagParam_OptionalString:
						case BuildFlagParam_String: {
							value = exact_value_string(param);
							if (value.kind == ExactValue_String) {
								String s = value.value_string;
								if (s.len > 1 && s[0] == '"' && s[s.len-1] == '"') {
									value.value_string = substring(s, 1, s.len-1);
								}
							}
							break;
						}
						}
					}
					if (ok) {
						switch (bf.param_kind) {
						case BuildFlagParam_None:
							if (value.kind != ExactValue_Invalid) {
								gb_printf_err("%.*s expected no value, got %.*s\n", LIT(name), LIT(param));
								bad_flags = true;
								ok = false;
							}
							break;
						case BuildFlagParam_Boolean:
							if (value.kind != ExactValue_Bool) {
								gb_printf_err("%.*s expected a boolean, got %.*s\n", LIT(name), LIT(param));
								bad_flags = true;
								ok = false;
							}
							break;
						case BuildFlagParam_Integer:
							if (value.kind != ExactValue_Integer) {
								gb_printf_err("%.*s expected an integer, got %.*s\n", LIT(name), LIT(param));
								bad_flags = true;
								ok = false;
							}
							break;
						case BuildFlagParam_Float:
							if (value.kind != ExactValue_Float && value.kind != ExactValue_Rational) {
								gb_printf_err("%.*s expected a floating pointer number, got %.*s\n", LIT(name), LIT(param));
								bad_flags = true;
								ok = false;
							}
							break;
						case BuildFlagParam_OptionalString:
						case BuildFlagParam_String:
							if (value.kind != ExactValue_String) {
								gb_printf_err("%.*s expected a string, got %.*s\n", LIT(name), LIT(param));
								bad_flags = true;
								ok = false;
							}
							break;
						}

						if (ok) switch (bf.kind) {
						case BuildFlag_Help:
							build_context.show_help = true;
							break;
						case BuildFlag_OutFile: {
							GB_ASSERT(value.kind == ExactValue_String);
							String path = value.value_string;
							String out_name = path_last_element_spelled(path);
							char const *out_reason = nullptr;
							bool out_name_ok = out_name.len == 0 || out_name == "." || out_name == ".." || path_is_valid_file_name(out_name, &out_reason);
							if (!out_name_ok) {
								gb_printf_err("Invalid -out path %.*s: '%.*s' is not a valid file name: %s.\n", LIT(path), LIT(out_name), out_reason);
								bad_flags = true;
							} else if (is_build_flag_path_valid(path)) {
								build_context.out_filepath = path_make_absolute(heap_allocator(), path);
								if (build_context.out_filepath.len == 0) {
									gb_printf_err("Invalid -out path, got %.*s\n", LIT(path));
									bad_flags = true;
								}
							} else {
								gb_printf_err("Invalid -out path, got %.*s\n", LIT(path));
								bad_flags = true;
							}
							break;
						}
						case BuildFlag_OptimizationMode: {
							GB_ASSERT(value.kind == ExactValue_String);
							if (value.value_string == "none") {
								build_context.custom_optimization_level = true;
								build_context.optimization_level = -1;
							} else if (value.value_string == "minimal") {
								build_context.custom_optimization_level = true;
								build_context.optimization_level = 0;
							} else if (value.value_string == "size") {
								build_context.custom_optimization_level = true;
								build_context.optimization_level = 1;
							} else if (value.value_string == "speed") {
								build_context.custom_optimization_level = true;
								build_context.optimization_level = 2;
							} else if (value.value_string == "aggressive") {
								build_context.custom_optimization_level = true;
								build_context.optimization_level = 3;
							} else {
								gb_printf_err("Invalid optimization mode for -o:<string>, got %.*s\n", LIT(value.value_string));
								gb_printf_err("Valid optimization modes:\n");
								gb_printf_err("\tminimal\n");
								gb_printf_err("\tsize\n");
								gb_printf_err("\tspeed\n");
								gb_printf_err("\taggressive\n");
								gb_printf_err("\tnone (useful for -debug builds)\n");
								bad_flags = true;
							}
							break;
						}
						case BuildFlag_ShowTimings: {
							GB_ASSERT(value.kind == ExactValue_Invalid);
							build_context.show_timings = true;
							break;
						}
						case BuildFlag_ShowUnused: {
							GB_ASSERT(value.kind == ExactValue_Invalid);
							build_context.show_unused = true;
							break;
						}
						case BuildFlag_ShowUnusedWithLocation: {
							GB_ASSERT(value.kind == ExactValue_Invalid);
							build_context.show_unused = true;
							build_context.show_unused_with_location = true;
							break;
						}
						case BuildFlag_ShowMoreTimings:
							GB_ASSERT(value.kind == ExactValue_Invalid);
							build_context.show_timings = true;
							build_context.show_more_timings = true;
							break;
						case BuildFlag_ShowImportGraph:
							GB_ASSERT(value.kind == ExactValue_Invalid);
							build_context.show_import_graph = true;
							break;
						case BuildFlag_ExportTimings: {
							GB_ASSERT(value.kind == ExactValue_String);
							/*
								NOTE(Jeroen): `build_context.export_timings_format == 0` means the option wasn't used.
							*/
							if (value.value_string == "json") {
								build_context.export_timings_format = TimingsExportJson;
							} else if (value.value_string == "csv") {
								build_context.export_timings_format = TimingsExportCSV;
							} else {
								gb_printf_err("Invalid export format for -export-timings:<string>, got %.*s\n", LIT(value.value_string));
								gb_printf_err("Valid export formats:\n");
								gb_printf_err("\tjson\n");
								gb_printf_err("\tcsv\n");
								bad_flags = true;
							}

							break;
						}
						case BuildFlag_ExportTimingsFile: {
							GB_ASSERT(value.kind == ExactValue_String);

							String export_path = value.value_string;
							if (is_build_flag_path_valid(export_path)) {
								build_context.export_timings_file = path_to_full_path(heap_allocator(), export_path);
							} else {
								gb_printf_err("Invalid -export-timings-file path, got %.*s\n", LIT(export_path));
								bad_flags = true;
							}

							break;
						}
						case BuildFlag_ExportDependencies: {
							GB_ASSERT(value.kind == ExactValue_String);

							if (value.value_string == "make") {
								build_context.export_dependencies_format = DependenciesExportMake;
							} else if (value.value_string == "json") {
								build_context.export_dependencies_format = DependenciesExportJson;
							} else {
								gb_printf_err("Invalid export format for -export-dependencies:<string>, got %.*s\n", LIT(value.value_string));
								gb_printf_err("Valid export formats:\n");
								gb_printf_err("\tmake\n");
								gb_printf_err("\tjson\n");
								bad_flags = true;
							}
							break;
						}
						case BuildFlag_ExportDependenciesFile: {
							GB_ASSERT(value.kind == ExactValue_String);

							String export_path = value.value_string;
							if (is_build_flag_path_valid(export_path)) {
								build_context.export_dependencies_file = path_to_full_path(heap_allocator(), export_path);
							} else {
								gb_printf_err("Invalid -export-dependencies path, got %.*s\n", LIT(export_path));
								bad_flags = true;
							}

							break;
						}
						case BuildFlag_ShowDefineables: {
							GB_ASSERT(value.kind == ExactValue_Invalid);
							build_context.show_defineables = true;
							break;
						}
						case BuildFlag_ExportDefineables: {
							GB_ASSERT(value.kind == ExactValue_String);

							String export_path = value.value_string;
							if (is_build_flag_path_valid(export_path)) {
								build_context.export_defineables_file = path_to_full_path(heap_allocator(), export_path);
							} else {
								gb_printf_err("Invalid -export-defineables path, got %.*s\n", LIT(export_path));
								bad_flags = true;
							}

							break;
						}
						case BuildFlag_Overlay: {
							GB_ASSERT(value.kind == ExactValue_String);
							build_context.overlay_file = value.value_string;
							break;
						}
						case BuildFlag_Workspace: {
							GB_ASSERT(value.kind == ExactValue_Invalid);
							build_context.workspace = true;
							break;
						}
						case BuildFlag_ExportSemantics: {
							GB_ASSERT(value.kind == ExactValue_String);

							if (value.value_string == "json") {
								build_context.export_semantics_format = SemanticsFormat_Json;
							} else if (value.value_string == "cbor") {
								build_context.export_semantics_format = SemanticsFormat_Cbor;
							} else {
								gb_printf_err("Invalid export format for -export-semantics:<string>, got %.*s\n", LIT(value.value_string));
								gb_printf_err("Valid export formats:\n");
								gb_printf_err("\tjson\n");
								gb_printf_err("\tcbor\n");
								bad_flags = true;
							}
							break;
						}
						case BuildFlag_ExportSemanticsFile: {
							GB_ASSERT(value.kind == ExactValue_String);

							String export_path = value.value_string;
							if (is_build_flag_path_valid(export_path)) {
								build_context.export_semantics_file = path_to_full_path(heap_allocator(), export_path);
							} else {
								gb_printf_err("Invalid -export-semantics-file path, got %.*s\n", LIT(export_path));
								bad_flags = true;
							}
							break;
						}
						case BuildFlag_ExportSemanticsFor: {
							GB_ASSERT(value.kind == ExactValue_String);
							array_add(&build_context.export_semantics_for, path_to_full_path(heap_allocator(), value.value_string));
							break;
						}
						case BuildFlag_IgnoreUnusedDefineables: {
							GB_ASSERT(value.kind == ExactValue_Invalid);
							build_context.ignore_unused_defineables = true;
							break;
						}
						case BuildFlag_ShowSystemCalls: {
							GB_ASSERT(value.kind == ExactValue_Invalid);
							build_context.show_system_calls = true;
							break;
						}
						case BuildFlag_ThreadCount: {
							GB_ASSERT(value.kind == ExactValue_Integer);
							isize count = cast(isize)big_int_to_i64(&value.value_integer);
							if (count <= 0) {
								gb_printf_err("%.*s expected a positive non-zero number, got %.*s\n", LIT(name), LIT(param));
								build_context.thread_count = 1;
							} else {
								build_context.thread_count = count;
							}
							break;
						}
						case BuildFlag_KeepTempFiles: {
							GB_ASSERT(value.kind == ExactValue_Invalid);
							build_context.keep_temp_files = true;
							break;
						}
						case BuildFlag_Collection: {
							GB_ASSERT(value.kind == ExactValue_String);
							String str = value.value_string;
							isize eq_pos = -1;
							for (isize i = 0; i < str.len; i++) {
								if (str[i] == '=') {
									eq_pos = i;
									break;
								}
							}
							if (eq_pos < 0) {
								gb_printf_err("Expected 'name=path', got '%.*s'\n", LIT(param));
								bad_flags = true;
								break;
							}
							String name = substring(str, 0, eq_pos);
							String path = substring(str, eq_pos+1, str.len);
							if (name.len == 0 || path.len == 0) {
								gb_printf_err("Expected 'name=path', got '%.*s'\n", LIT(param));
								bad_flags = true;
								break;
							}

							if (!string_is_valid_identifier(name)) {
								gb_printf_err("Library collection name '%.*s' must be a valid identifier\n", LIT(name));
								bad_flags = true;
								break;
							}

							if (name == "_") {
								gb_printf_err("Library collection name cannot be an underscore\n");
								bad_flags = true;
								break;
							}

							if (name == "system") {
								gb_printf_err("Library collection name 'system' is reserved\n");
								bad_flags = true;
								break;
							}

							String prev_path = {};
							bool found = find_library_collection_path(name, &prev_path);
							if (found) {
								gb_printf_err("Library collection '%.*s' already exists with path '%.*s'\n", LIT(name), LIT(prev_path));
								bad_flags = true;
								break;
							}

							gbAllocator a = heap_allocator();
							bool path_ok = false;
							String fullpath = path_spelled_existing(a, path, &path_ok);
							if (!path_ok || !path_is_directory(fullpath)) {
								gb_printf_err("Library collection '%.*s' path must be a directory, got '%.*s'\n", LIT(name), LIT(fullpath.len > 0 ? fullpath : path));
								gb_free(a, fullpath.text);
								bad_flags = true;
								break;
							}

							add_library_collection(name, path_trim_trailing_separators(fullpath));

							// NOTE(bill): Allow for multiple library collections
							continue;
						}
						case BuildFlag_SandboxRoot: {
							GB_ASSERT(value.kind == ExactValue_String);
							String path = value.value_string;
							if (path.len == 0) {
								gb_printf_err("-sandbox-root expects a directory\n");
								bad_flags = true;
								break;
							}
							gbAllocator a = heap_allocator();
							bool path_ok = false;
							String fullpath = path_to_fullpath(a, path, &path_ok);
							bool is_dir = path_ok && path_is_directory(fullpath);
							if (!is_dir) {
								gb_printf_err("-sandbox-root must be a directory, got '%.*s'\n", LIT(path_ok ? fullpath : path));
								bad_flags = true;
							}
							gb_free(a, fullpath.text);
							if (is_dir) {
								array_add(&build_context.sandbox_roots, path_spelled(a, path));
							}
							continue;
						}
						case BuildFlag_Define: {
							GB_ASSERT(value.kind == ExactValue_String);
							String str = value.value_string;
							isize eq_pos = -1;
							for (isize i = 0; i < str.len; i++) {
								if (str[i] == '=') {
									eq_pos = i;
									break;
								}
							}
							if (eq_pos < 0) {
								gb_printf_err("Expected 'name=value', got '%.*s'\n", LIT(param));
								bad_flags = true;
								break;
							}
							String name = substring(str, 0, eq_pos);
							String value = substring(str, eq_pos+1, str.len);
							if (name.len == 0) {
								gb_printf_err("Expected 'name=value', got '%.*s'\n", LIT(param));
								bad_flags = true;
								break;
							}

							if (!string_is_valid_identifier(name)) {
								gb_printf_err("Defined constant name '%.*s' must be a valid identifier\n", LIT(name));
								bad_flags = true;
								break;
							}

							if (name == "_") {
								gb_printf_err("Defined constant name cannot be an underscore\n");
								bad_flags = true;
								break;
							}

							char const *key = string_intern_cstring(name);

							if (map_get(&build_context.defined_values, key) != nullptr) {
								gb_printf_err("Defined constant '%.*s' already exists\n", LIT(name));
								bad_flags = true;
								break;
							}

							map_set(&build_context.defined_values, key, value);

							break;
						}

						case BuildFlag_Target: {
							GB_ASSERT(value.kind == ExactValue_String);
							String str = value.value_string;
							bool found = false;

							for (isize i = 0; i < gb_count_of(named_targets); i++) {
								if (str_eq_ignore_case(str, named_targets[i].name)) {
									found = true;
									selected_target_metrics = named_targets + i;
									break;
								}
							}

							if (!found) {
							    if (str != "?") {
									struct DistanceAndTargetIndex {
										isize distance;
										isize target_index;
									};

									DistanceAndTargetIndex distances[gb_count_of(named_targets)] = {};
									for (isize i = 0; i < gb_count_of(named_targets); i++) {
										distances[i].target_index = i;
										distances[i].distance = levenstein_distance_case_insensitive(str, named_targets[i].name);
									}
									gb_sort_array(distances, gb_count_of(distances), gb_isize_cmp(gb_offset_of(DistanceAndTargetIndex, distance)));

									gb_printf_err("Unknown target '%.*s'\n", LIT(str));

									if (distances[0].distance <= MAX_SMALLEST_DID_YOU_MEAN_DISTANCE) {
										gb_printf_err("Did you mean:\n");
										for (isize i = 0; i < gb_count_of(named_targets); i++) {
											if (distances[i].distance > MAX_SMALLEST_DID_YOU_MEAN_DISTANCE) {
												break;
											}
											gb_printf_err("\t%.*s\n", LIT(named_targets[distances[i].target_index].name));
										}
									}
								}
								gb_printf_err("All supported targets:\n");
								for (isize i = 0; i < gb_count_of(named_targets); i++) {
									gb_printf_err("\t%.*s\n", LIT(named_targets[i].name));
								}
								bad_flags = true;
							}

							break;
						}

						case BuildFlag_Subtarget:
							if (selected_target_metrics == nullptr) {
								gb_printf_err("-target must be set before -subtarget is used\n");
								bad_flags = true;
							} else {
								GB_ASSERT(value.kind == ExactValue_String);
								String str = value.value_string;
								bool found = false;

								if (selected_target_metrics->metrics->os != TargetOs_darwin &&
										selected_target_metrics->metrics->os != TargetOs_linux &&
									 (selected_target_metrics->metrics->os != TargetOs_freestanding ||
										selected_target_metrics->metrics->arch != TargetArch_arm32)) {
									gb_printf_err("-subtarget can only be used with darwin, linux or freestanding_arm32 based targets at the moment\n");
									bad_flags = true;
									break;
								}

								for (u32 i = 1; i < Subtarget_COUNT; i++) {
									String name = subtarget_strings[i];
									if (str_eq_ignore_case(str, name)) {
										selected_subtarget = cast(Subtarget)i;
										found = true;
										break;
									}
								}

								if (!found) {
									gb_printf_err("Unknown subtarget '%.*s'\n", LIT(str));
									gb_printf_err("All supported subtargets:\n");
									for (u32 i = 1; i < Subtarget_COUNT; i++) {
										String name = subtarget_strings[i];
										gb_printf_err("\t%.*s\n", LIT(name));
									}
									bad_flags = true;
								}
							}
							break;

						case BuildFlag_BuildMode: {
							GB_ASSERT(value.kind == ExactValue_String);
							String str = value.value_string;

							if (build_context.command != "build" && build_context.command != "test") {
								gb_printf_err("'build-mode' can only be used with the 'build' and 'test' commands\n");
								bad_flags = true;
								break;
							}

							if (str == "dll" || str == "shared" || str == "dynamic") {
								build_context.build_mode = BuildMode_DynamicLibrary;
							} else if (str == "obj" || str == "object") {
								build_context.build_mode = BuildMode_Object;
							} else if (str == "static" || str == "lib") {
								build_context.build_mode = BuildMode_StaticLibrary;
							} else if (str == "exe") {
								build_context.build_mode = BuildMode_Executable;
							} else if (str == "asm" || str == "assembly" || str == "assembler") {
								build_context.build_mode = BuildMode_Assembly;
							} else if (str == "llvm" || str == "llvm-ir") {
								build_context.build_mode = BuildMode_LLVM_IR;
							} else if (str == "test") {
								build_context.build_mode   = BuildMode_Executable;
								build_context.command_kind = Command_test;
							} else {
								gb_printf_err("Unknown build mode '%.*s'\n", LIT(str));
								gb_printf_err("Valid build modes:\n");
								gb_printf_err("\tdll, shared, dynamic\n");
								gb_printf_err("\tlib, static\n");
								gb_printf_err("\tobj, object\n");
								gb_printf_err("\texe\n");
								gb_printf_err("\tasm, assembly, assembler\n");
								gb_printf_err("\tllvm, llvm-ir\n");
								gb_printf_err("\ttest\n");
								bad_flags = true;
								break;
							}

							break;
						}
						case BuildFlag_KeepExecutable:
							build_context.keep_executable = true;
							break;

						case BuildFlag_Debug:
							build_context.ODIN_DEBUG = true;
							break;
						case BuildFlag_DisableAssert:
							build_context.ODIN_DISABLE_ASSERT = true;
							break;
						case BuildFlag_NoBoundsCheck:
							build_context.no_bounds_check = true;
							break;
						case BuildFlag_WebkitSwitchWorkaround:
							build_context.webkit_switch_workaround = true;
							break;
						case BuildFlag_NoTypeAssert:
							build_context.no_type_assert = true;
							break;
						case BuildFlag_LifetimeMarkers:
							build_context.lifetime_markers = true;
							break;
						case BuildFlag_NoDynamicLiterals:
							gb_printf_err("Warning: Use of -no-dynamic-literals is now redundant\n");
							break;
						case BuildFlag_DynamicLiterals:
							build_context.dynamic_literals = true;
							break;
						case BuildFlag_NoCRT:
							build_context.no_crt = true;
							break;
						case BuildFlag_ChainLoader:
							build_context.chain_loader = true;
							break;
						case BuildFlag_NoRPath:
							build_context.no_rpath = true;
							break;
						case BuildFlag_NoEntryPoint:
							build_context.no_entry_point = true;
							break;
						case BuildFlag_NoEscapeAnalysis:
							build_context.no_analysis_flags |= AnalysisFlag_Escape;
							break;
						case BuildFlag_NoAtomicAnalysis:
							build_context.no_analysis_flags |= AnalysisFlag_Atomic;
							break;
						case BuildFlag_NoThreadLocal:
							build_context.no_thread_local = true;
							break;
						case BuildFlag_Linker:
							{
								GB_ASSERT(value.kind == ExactValue_String);
								LinkerChoice linker_choice = Linker_Invalid;

								for (i32 i = 0; i < Linker_COUNT; i++) {
									if (linker_choices[i] == value.value_string) {
										linker_choice = cast(LinkerChoice)i;
										break;
									}
								}

								if (linker_choice == Linker_Invalid) {
									gb_printf_err("Invalid option for -linker:<string>. Expected one of the following\n");
									for (i32 i = 0; i < Linker_COUNT; i++) {
										gb_printf_err("\t%.*s\n", LIT(linker_choices[i]));
									}
									bad_flags = true;
								} else {
									build_context.linker_choice = linker_choice;
								}
							}
							break;


						case BuildFlag_UseSeparateModules:
							if (build_context.use_single_module) {
								gb_printf_err("-use-separate-modules cannot be used with -use-single-module\n");
								bad_flags = true;
							}
							build_context.use_separate_modules = true;
							break;
						case BuildFlag_UseSingleModule:
							if (build_context.use_separate_modules) {
								gb_printf_err("-use-single-module cannot be used with -use-separate-modules\n");
								bad_flags = true;
							}
							build_context.use_single_module = true;
							break;
						case BuildFlag_NoThreadedChecker:
							build_context.no_threaded_checker = true;
							break;
						case BuildFlag_ShowDebugMessages:
							build_context.show_debug_messages = true;
							break;

						case BuildFlag_DidYouMeanLimit:
							{
								GB_ASSERT(value.kind == ExactValue_Integer);
								isize count = cast(isize)big_int_to_i64(&value.value_integer);
								if (count <= 0) {
									gb_printf_err("%.*s expected a positive non-zero number, got %.*s\n", LIT(name), LIT(param));
									build_context.did_you_mean_limit = DEFAULT_DID_YOU_MEAN_LIMIT;
								} else {
									build_context.did_you_mean_limit = (int)count;
								}
							}
							break;

						case BuildFlag_Vet:
							build_context.vet_flags |= VetFlag_All;
							break;

						case BuildFlag_VetUnusedVariables:  build_context.vet_flags |= VetFlag_UnusedVariables;  break;
						case BuildFlag_VetUnusedImports:    build_context.vet_flags |= VetFlag_UnusedImports;    break;
						case BuildFlag_VetUnused:           build_context.vet_flags |= VetFlag_Unused;           break;
						case BuildFlag_VetShadowing:        build_context.vet_flags |= VetFlag_Shadowing;        break;
						case BuildFlag_VetUsingStmt:        build_context.vet_flags |= VetFlag_UsingStmt;        break;
						case BuildFlag_VetUsingParam:       build_context.vet_flags |= VetFlag_UsingParam;       break;
						case BuildFlag_VetStyle:            build_context.vet_flags |= VetFlag_Style;            break;
						case BuildFlag_VetSemicolon:        build_context.vet_flags |= VetFlag_Semicolon;        break;
						case BuildFlag_VetCast:             build_context.vet_flags |= VetFlag_Cast;             break;
						case BuildFlag_VetTabs:             build_context.vet_flags |= VetFlag_Tabs;             break;
						case BuildFlag_VetWhenShadowing:    build_context.vet_flags |= VetFlag_WhenShadowing;    break;
						case BuildFlag_VetNilDeref:         build_context.vet_flags |= VetFlag_NilDeref;         break;
						case BuildFlag_VetUninitialized:    build_context.vet_flags |= VetFlag_Uninitialized;    break;
						case BuildFlag_VetAtomicAccess:     build_context.vet_flags |= VetFlag_AtomicAccess;     break;
						case BuildFlag_VetUnusedProcedures: build_context.vet_flags |= VetFlag_UnusedProcedures; break;

						case BuildFlag_VetPackages:
							{
								GB_ASSERT(value.kind == ExactValue_String);
								String val = value.value_string;
								String_Iterator it = {val, 0};
								String pkg = {};
								while (string_split_iterator_next(&it, ',', &pkg)) {
									pkg = string_trim_whitespace(pkg);
									if (!string_is_valid_identifier(pkg)) {
										gb_printf_err("-%.*s '%.*s' must be a valid identifier\n", LIT(name), LIT(pkg));
										bad_flags = true;
										continue;
									}

									string_set_add(&build_context.vet_packages, pkg);
								}
							}
							break;

						case BuildFlag_CustomAttribute:
							{
								GB_ASSERT(value.kind == ExactValue_String);
								String val = value.value_string;
								String_Iterator it = {val, 0};
								String attr = {};
								while (string_split_iterator_next(&it, ',', &attr)) {
									attr = string_trim_whitespace(attr);
									if (!string_is_valid_identifier(attr)) {
										gb_printf_err("-%.*s '%.*s' must be a valid identifier\n", LIT(name), LIT(attr));
										bad_flags = true;
										continue;
									}

									string_set_add(&build_context.custom_attributes, attr);
								}
							}
							break;

						case BuildFlag_IgnoreUnknownAttributes:
							build_context.ignore_unknown_attributes = true;
							break;
						case BuildFlag_ExtraLinkerFlags:
							GB_ASSERT(value.kind == ExactValue_String);
							build_context.extra_linker_flags = value.value_string;
							break;
						case BuildFlag_ExtraAssemblerFlags:
							GB_ASSERT(value.kind == ExactValue_String);
							build_context.extra_assembler_flags = value.value_string;
							break;
						case BuildFlag_Microarch: {
							GB_ASSERT(value.kind == ExactValue_String);
							build_context.microarch = value.value_string;
							string_to_lower(&build_context.microarch);
							break;
						}
						case BuildFlag_TargetFeatures: {
							GB_ASSERT(value.kind == ExactValue_String);
							build_context.target_features_string = value.value_string;
							break;
						}
					    case BuildFlag_StrictTargetFeatures:
						    build_context.strict_target_features = true;
						    break;
						case BuildFlag_MinimumOSVersion: {
							GB_ASSERT(value.kind == ExactValue_String);
							build_context.minimum_os_version_string = value.value_string;
							build_context.minimum_os_version_string_given = true;
							break;
						}
						case BuildFlag_MinimumGlibcVersion: {
							GB_ASSERT(value.kind == ExactValue_String);
							build_context.minimum_glibc_version_string = value.value_string;
							break;
						}
						case BuildFlag_RelocMode: {
							GB_ASSERT(value.kind == ExactValue_String);
							String v = value.value_string;
							if (v == "default") {
								build_context.reloc_mode = RelocMode_Default;
							} else if (v == "static") {
								build_context.reloc_mode = RelocMode_Static;
							} else if (v == "pic") {
								build_context.reloc_mode = RelocMode_PIC;
							} else if (v == "dynamic-no-pic") {
								build_context.reloc_mode = RelocMode_DynamicNoPIC;
							} else {
								gb_printf_err("-reloc-mode flag expected one of the following\n");
								gb_printf_err("\tdefault\n");
								gb_printf_err("\tstatic\n");
								gb_printf_err("\tpic\n");
								gb_printf_err("\tdynamic-no-pic\n");
								bad_flags = true;
							}

							break;
						}
						case BuildFlag_StackProtector: {
							GB_ASSERT(value.kind == ExactValue_String);
							String v = value.value_string;
							if (v == "none") {
								build_context.stack_protector = StackProtector_None;
							} else if (v == "base") {
								build_context.stack_protector = StackProtector_Ssp;
							} else if (v == "all") {
								build_context.stack_protector = StackProtector_SspReq;
							} else if (v == "strong") {
								build_context.stack_protector = StackProtector_SspStrong;
							} else {
								gb_printf_err("-stack-protector flag expected one of the following\n");
								gb_printf_err("\tnone\n");
								gb_printf_err("\tbase\n");
								gb_printf_err("\tall\n");
								gb_printf_err("\tstrong\n");
								bad_flags = true;
							}
						}
						case BuildFlag_DisableRedZone:
							build_context.disable_red_zone = true;
							break;
						case BuildFlag_DisableUnwind:
							build_context.disable_unwind = true;
							break;

						case BuildFlag_DisallowDo:
							build_context.disallow_do = true;
							break;
						case BuildFlag_NoRTTI:
							if (name == "disallow-rtti") {
								gb_printf_err("'-disallow-rtti' has been replaced with '-no-rtti'\n");
								bad_flags = true;
							}
							build_context.no_rtti = true;
							break;
						case BuildFlag_DynamicMapCalls:
							build_context.dynamic_map_calls = true;
							break;

						case BuildFlag_ObfuscateSourceCodeLocations:
							gb_printf_err("'-obfuscate-source-code-locations' is now deprecated in favor of '-source-code-locations:obfuscated'\n");
							build_context.source_code_location_info = SourceCodeLocationInfo_Obfuscated;
							break;

						case BuildFlag_SourceCodeLocations:
							if (str_eq_ignore_case(value.value_string, str_lit("normal"))) {
								build_context.source_code_location_info = SourceCodeLocationInfo_Normal;
							} else if (str_eq_ignore_case(value.value_string, str_lit("obfuscated"))) {
								build_context.source_code_location_info = SourceCodeLocationInfo_Obfuscated;
							} else if (str_eq_ignore_case(value.value_string, str_lit("filename"))) {
								build_context.source_code_location_info = SourceCodeLocationInfo_Filename;
							} else if (str_eq_ignore_case(value.value_string, str_lit("none"))) {
								build_context.source_code_location_info = SourceCodeLocationInfo_None;
							} else {
								gb_printf_err("-source-code-locations:<string> options are 'normal', 'obfuscated', 'filename', and 'none'\n");
								bad_flags = true;
							}
							break;

						case BuildFlag_PathPrefixMap: {
							GB_ASSERT(value.kind == ExactValue_String);
							String str = value.value_string;
							isize eq_pos = -1;
							for (isize i = 0; i < str.len; i++) {
								if (str[i] == '=') {
									eq_pos = i;
									break;
								}
							}
							if (eq_pos <= 0) {
								gb_printf_err("Expected -path-prefix-map:<old>=<new>, got '%.*s'\n", LIT(param));
								bad_flags = true;
								break;
							}
							String from = path_spelled(permanent_allocator(), substring(str, 0, eq_pos));
							if (from.len == 0) {
								gb_printf_err("Invalid -path-prefix-map path, got '%.*s'\n", LIT(substring(str, 0, eq_pos)));
								bad_flags = true;
								break;
							}
							if (build_context.path_prefix_maps.allocator.proc == nullptr) {
								array_init(&build_context.path_prefix_maps, heap_allocator());
							}
							PathPrefixMap m = {path_trim_trailing_separators(from), substring(str, eq_pos+1, str.len)};
							array_add(&build_context.path_prefix_maps, m);
							break;
						}

						case BuildFlag_DefaultToNilAllocator:
							if (build_context.ODIN_DEFAULT_TO_PANIC_ALLOCATOR) {
								gb_printf_err("'-default-to-panic-allocator' cannot be used with '-default-to-nil-allocator'\n");
								bad_flags = true;
							}
							build_context.ODIN_DEFAULT_TO_NIL_ALLOCATOR = true;
							break;
						case BuildFlag_DefaultToPanicAllocator:
							if (build_context.ODIN_DEFAULT_TO_NIL_ALLOCATOR) {
								gb_printf_err("'-default-to-nil-allocator' cannot be used with '-default-to-panic-allocator'\n");
								bad_flags = true;
							}
							build_context.ODIN_DEFAULT_TO_PANIC_ALLOCATOR = true;
							break;

						case BuildFlag_ForeignErrorProcedures:
							build_context.ODIN_FOREIGN_ERROR_PROCEDURES = true;
							break;
						case BuildFlag_StrictStyle:
							build_context.strict_style = true;
							break;
						case BuildFlag_StrictStylePackages:
							{
								GB_ASSERT(value.kind == ExactValue_String);
								String val = value.value_string;
								String_Iterator it = {val, 0};
								String pkg = {};
								while (string_split_iterator_next(&it, ',', &pkg)) {
									pkg = string_trim_whitespace(pkg);
									if (!string_is_valid_identifier(pkg)) {
										gb_printf_err("-%.*s '%.*s' must be a valid identifier\n", LIT(name), LIT(pkg));
										bad_flags = true;
										continue;
									}

									string_set_add(&build_context.strict_style_packages, pkg);
								}
							}
							break;
						case BuildFlag_Short:
							build_context.cmd_doc_flags |= CmdDocFlag_Short;
							break;
						case BuildFlag_InSourceOrder:
							build_context.cmd_doc_flags |= CmdDocFlag_InSourceOrder;
							break;
						case BuildFlag_AllPackages:
							build_context.cmd_doc_flags |= CmdDocFlag_AllPackages;
				   			build_context.test_all_packages = true;
							break;
						case BuildFlag_DocFormat:
							build_context.cmd_doc_flags |= CmdDocFlag_DocFormat;
							break;
						case BuildFlag_IgnoreWarnings: {
							if (build_context.warnings_as_errors) {
								gb_printf_err("-ignore-warnings cannot be used with -warnings-as-errors\n");
								bad_flags = true;
							} else {
								build_context.ignore_warnings = true;
							}
							break;
						}
						case BuildFlag_WarningsAsErrors: {
							if (build_context.ignore_warnings) {
								gb_printf_err("-warnings-as-errors cannot be used with -ignore-warnings\n");
								bad_flags = true;
							} else {
								build_context.warnings_as_errors = true;
							}
							break;
						}

						case BuildFlag_TerseErrors:
							build_context.hide_error_line = true;
							build_context.terse_errors = true;
							break;
						case BuildFlag_VerboseErrors:
							gb_printf_err("-verbose-errors is now the default, -terse-errors can disable it\n");
							build_context.hide_error_line = false;
							build_context.terse_errors = false;
							break;

						case BuildFlag_JsonErrors:
							build_context.json_errors = true;
							break;

						case BuildFlag_ErrorPosStyle:
							GB_ASSERT(value.kind == ExactValue_String);

							if (str_eq_ignore_case(value.value_string, str_lit("odin")) || str_eq_ignore_case(value.value_string, str_lit("default"))) {
								build_context.ODIN_ERROR_POS_STYLE = ErrorPosStyle_Default;
							} else if (str_eq_ignore_case(value.value_string, str_lit("unix"))) {
								build_context.ODIN_ERROR_POS_STYLE = ErrorPosStyle_Unix;
							} else {
								gb_printf_err("-error-pos-style options are 'unix', 'odin', and 'default' (odin)\n");
								bad_flags = true;
							}
							break;

						case BuildFlag_MaxErrorCount: {
							i64 count = big_int_to_i64(&value.value_integer);
							if (count <= 0) {
								gb_printf_err("-%.*s must be greater than 0", LIT(bf.name));
								bad_flags = true;
							} else {
								build_context.max_error_count = cast(isize)count;
							}
							break;
						}

						case BuildFlag_MinLinkLibs:
							build_context.min_link_libs = true;
							break;

						case BuildFlag_ExportLinkedLibraries:
							build_context.export_linked_libs_path = value.value_string;
							if (build_context.export_linked_libs_path.len == 0) {
								gb_printf_err("-%.*s specified an empty path\n", LIT(name));
								bad_flags = true;
							}
							break;

						case BuildFlag_PrintLinkerFlags:
							build_context.print_linker_flags = true;
							build_context.keep_object_files  = true;
							break;

						case BuildFlag_IntegerDivisionByZero:
							GB_ASSERT(value.kind == ExactValue_String);
							if (str_eq_ignore_case(value.value_string, "trap")) {
								build_context.integer_division_by_zero_behaviour = IntegerDivisionByZero_Trap;
							} else if (str_eq_ignore_case(value.value_string, "zero")) {
								build_context.integer_division_by_zero_behaviour = IntegerDivisionByZero_Zero;
							} else if (str_eq_ignore_case(value.value_string, "self")) {
								build_context.integer_division_by_zero_behaviour = IntegerDivisionByZero_Self;
							} else if (str_eq_ignore_case(value.value_string, "all-bits")) {
								build_context.integer_division_by_zero_behaviour = IntegerDivisionByZero_AllBits;
							} else {
								gb_printf_err("-integer-division-by-zero options are 'trap', 'zero', 'self', and 'all-bits'.\n");
								bad_flags = true;
							}
							break;

						case BuildFlag_BuildDiagnostics:
							build_context.build_diagnostics = true;
							break;

						case BuildFlag_Bedrock:
							build_context.bedrock = true;
							build_context.no_rtti = true;
							build_context.disable_non_constant_globals = true;
							build_context.disable_init_fini = true;
							break;

						case BuildFlag_DisableNonConstantGlobals:
							build_context.disable_non_constant_globals = true;
							break;
						case BuildFlag_DisableInitFini:
							build_context.disable_init_fini = true;
							break;

						case BuildFlag_InternalFastISel:
							build_context.fast_isel = true;
							break;
						case BuildFlag_InternalIgnoreLazy:
							build_context.ignore_lazy = true;
							break;
						case BuildFlag_InternalIgnoreLLVMBuild:
							build_context.ignore_llvm_build = true;
							break;
						case BuildFlag_InternalIgnorePanic:
							build_context.ignore_panic = true;
							break;
						case BuildFlag_InternalModulePerFile:
							build_context.module_per_file = true;
							build_context.use_separate_modules = true;
							break;
						case BuildFlag_InternalVerifyFingerprints:
						case BuildFlag_Incremental:
						case BuildFlag_VerifyIncremental:
							if (build_context.fingerprint_mode != Fingerprint_Disabled) {
								gb_printf_err("Choose only one of -incremental, -verify-incremental or fingerprint diagnostics\n");
								bad_flags = true;
								break;
							}

							if (bf.kind == BuildFlag_Incremental) {
								build_context.fingerprint_mode = Fingerprint_ReuseObjects;
							} else if (bf.kind == BuildFlag_VerifyIncremental) {
								build_context.fingerprint_mode = Fingerprint_VerifyObjects;
							} else {
								build_context.fingerprint_mode = Fingerprint_Diagnostics;
							}

							build_context.fingerprint_dir      = value.value_string;
							build_context.use_separate_modules = true;
							break;
						case BuildFlag_InternalReuseOverlays:
							build_context.internal_reuse_overlays = true;
							build_context.internal_shadow_overlays = true;
							break;
						case BuildFlag_InternalVerifyOverlayLinks:
							build_context.internal_verify_overlay_links = true;
							/* fallthrough */
						case BuildFlag_InternalVerifyOverlays:
							build_context.internal_verify_overlays = true;
							/* fallthrough */
						case BuildFlag_InternalShadowOverlays:
							build_context.internal_shadow_overlays = true;
							break;
						case BuildFlag_InternalProfileProcedures:
							build_context.internal_profile_procedures = true;
							break;
						case BuildFlag_InternalNoInline:
							build_context.internal_no_inline = true;
							break;
						case BuildFlag_InternalByReference:
							build_context.internal_by_reference = true;
							break;
						case BuildFlag_InternalWeakMonomorphization:
							build_context.internal_weak_monomorphization = true;
							break;
						case BuildFlag_InternalLLVMVerification:
							build_context.internal_ignore_llvm_verification = true;
							break;
						case BuildFlag_InternalLLVMNoSROA:
							build_context.internal_llvm_no_sroa = true;
							break;
						case BuildFlag_InternalEnableRVO:
							build_context.enable_rvo = true;
							break;
						case BuildFlag_InternalGlobalEntityGraph:
							build_context.internal_global_entity_graph = true;
							break;
						case BuildFlag_InternalShuffleGlobalEntities:
							GB_ASSERT(value.kind == ExactValue_Integer);
							build_context.internal_shuffle_global_entities = cast(u64)big_int_to_i64(&value.value_integer);
							break;
						case BuildFlag_InternalCheckGlobalEdges:
							build_context.internal_check_global_edges = true;
							break;


						case BuildFlag_Sanitize:
							GB_ASSERT(value.kind == ExactValue_String);

							if (build_context.sanitizer_flags != 0) {
								gb_printf_err("-sanitize:<string> may only be used once\n");
								bad_flags = true;
							}

							if (str_eq_ignore_case(value.value_string, str_lit("address"))) {
								build_context.sanitizer_flags |= SanitizerFlag_Address;
							} else if (str_eq_ignore_case(value.value_string, str_lit("memory"))) {
								build_context.sanitizer_flags |= SanitizerFlag_Memory;
							} else if (str_eq_ignore_case(value.value_string, str_lit("thread"))) {
								build_context.sanitizer_flags |= SanitizerFlag_Thread;
							} else {
								gb_printf_err("-sanitize:<string> options are 'address', 'memory', and 'thread'\n");
								bad_flags = true;
							}
							break;

						case BuildFlag_LTO:
							GB_ASSERT(value.kind == ExactValue_String);
							if (str_eq_ignore_case(value.value_string, str_lit("thin"))) {
								build_context.lto_kind = LTO_Thin;
								if (build_context.linker_choice <= Linker_Default) {
									build_context.linker_choice = Linker_lld;
								}
								if (!build_context.use_separate_modules) {
									build_context.use_separate_modules = true;
									if (build_context.use_single_module) {
										gb_printf_err("-linker:<string> cannot be used with -use-single-module\n");
										bad_flags = true;
									}
								}
							} else if (str_eq_ignore_case(value.value_string, str_lit("thin-files"))) {
								build_context.lto_kind = LTO_Thin_Files;
								if (build_context.linker_choice <= Linker_Default) {
									build_context.linker_choice = Linker_lld;
								}
								if (!build_context.use_separate_modules) {
									build_context.use_separate_modules = true;
									if (build_context.use_single_module) {
										gb_printf_err("-linker:<string> cannot be used with -use-single-module\n");
										bad_flags = true;
									}
								}
							} else {
								gb_printf_err("-lto:<string> options are 'thin' and 'thin-files'\n");
								bad_flags = true;
							}
							break;


					#if defined(GB_SYSTEM_WINDOWS)
						case BuildFlag_IgnoreVsSearch: {
							GB_ASSERT(value.kind == ExactValue_Invalid);
							build_context.ignore_microsoft_magic = true;
							break;
						}
					#endif
						case BuildFlag_ResourceFile: {
							GB_ASSERT(value.kind == ExactValue_String);
							String path = value.value_string;
							if (is_build_flag_path_valid(path)) {
								bool is_resource = string_ends_with(path, str_lit(".rc")) || string_ends_with(path, str_lit(".res"));
								if(!is_resource) {
									gb_printf_err("Invalid -resource path %.*s, missing .rc or .res file\n", LIT(path));
									bad_flags = true;
									break;
								} else if (!gb_file_exists((const char *)path.text)) {
									gb_printf_err("Invalid -resource path %.*s, file does not exist.\n", LIT(path));
									bad_flags = true;
									break;
								}
								build_context.resource_filepath = path;
								build_context.has_resource = true;
							} else {
								gb_printf_err("Invalid -resource path, got %.*s\n", LIT(path));
								bad_flags = true;
							}
							break;
						}
						case BuildFlag_WindowsPdbName: {
							GB_ASSERT(value.kind == ExactValue_String);
							String path = value.value_string;
							if (is_build_flag_path_valid(path)) {
								if (path_is_directory(path)) {
									gb_printf_err("Invalid -pdb-name path. %.*s, is a directory.\n", LIT(path));
									bad_flags = true;
									break;
								}
								// #if defined(GB_SYSTEM_WINDOWS)
								// 	String ext = path_extension(path);
								// 	if (ext != ".pdb") {
								// 		path = substring(path, 0, string_extension_position(path));
								// 	}
								// #endif
								build_context.pdb_filepath = path;
							} else {
								gb_printf_err("Invalid -pdb-name path, got %.*s\n", LIT(path));
								bad_flags = true;
							}
							break;
						}

						case BuildFlag_Subsystem: {
							// TODO(Jeroen): Parse optional "[,major[.minor]]"

							GB_ASSERT(value.kind == ExactValue_String);
							String subsystem = value.value_string;
							bool subsystem_found = false;
							for (int i = 1; i < Windows_Subsystem_COUNT; i++) {
								if (str_eq_ignore_case(subsystem, windows_subsystem_names[i])) {
									build_context.ODIN_WINDOWS_SUBSYSTEM = Windows_Subsystem(i);
									subsystem_found = true;
									break;
								}
							}

							// WINDOW is a hidden alias for WINDOWS. Check it.
							String subsystem_windows_alias = str_lit("WINDOW");
							if (!subsystem_found && str_eq_ignore_case(subsystem, subsystem_windows_alias)) {
								build_context.ODIN_WINDOWS_SUBSYSTEM = Windows_Subsystem_WINDOWS;
								subsystem_found = true;
								break;
							}

							if (!subsystem_found) {
								gb_printf_err("Invalid -subsystem string, got %.*s. Expected one of:\n", LIT(subsystem));
								gb_printf_err("\t");
								for (int i = 1; i < Windows_Subsystem_COUNT; i++) {
									if (i > 1) {
										gb_printf_err(", ");
									}
									gb_printf_err("%.*s", LIT(windows_subsystem_names[i]));
									if (i == Windows_Subsystem_CONSOLE) {
										gb_printf_err(" (default)");
									}
									if (i == Windows_Subsystem_WINDOWS) {
										gb_printf_err(" (or WINDOW)");
									}
								}
								gb_printf_err("\n");
								bad_flags = true;
							}
							break;
						}

						case BuildFlag_AndroidKeystore:
							GB_ASSERT(value.kind == ExactValue_String);
							build_context.android_keystore = value.value_string;
							break;

						case BuildFlag_AndroidKeystoreAlias:
							GB_ASSERT(value.kind == ExactValue_String);
							build_context.android_keystore_alias = value.value_string;
							break;

						case BuildFlag_AndroidKeystorePassword:
							GB_ASSERT(value.kind == ExactValue_String);
							build_context.android_keystore_password = value.value_string;
							break;

					#if !defined(GB_SYSTEM_WINDOWS)
						case BuildFlag_WindowsSDKRoot:
							GB_ASSERT(value.kind == ExactValue_String);
							build_context.windows_sdk_root = path_spelled(permanent_allocator(), value.value_string);
							if (build_context.windows_sdk_root.len == 0) {
								gb_printf_err("Invalid -windows-sdk-root path, got %.*s\n", LIT(value.value_string));
								bad_flags = true;
							}
							break;
					#endif
						}
					}

					if (!bf.allow_multiple) {
						set_flags[bf.kind] = ok;
					}
				}
				break;
			}
		}
		if (found && !is_supported) {
			gb_printf_err("Unknown flag for 'odin %.*s': '%.*s'\n", LIT(build_context.command), LIT(name));
			gb_printf_err("'%.*s' is supported with the following commands:\n", LIT(name));
			gb_printf_err("\t");
			i32 count = 0;
			for (u64 i = 0; i < 64; i++) {
				if (found_bf.command_support & (1ull<<i)) {
					if (count > 0) {
						gb_printf_err(", ");
					}
					gb_printf_err("%s", odin_command_strings[i]);
					count += 1;
				}
			}
			gb_printf_err("\n");
			bad_flags = true;
		} else if (!found) {
			did_you_mean_flag(name);
			bad_flags = true;
		} else if (build_flag_in_fingerprint(found_bf.kind)) {
			fp_add(args_fingerprint, args[i]);
		}
	}

	if (set_flags[BuildFlag_VetUnusedProcedures] && !set_flags[BuildFlag_VetPackages]) {
		gb_printf_err("-vet-unused-procedures must be used with -vet-packages\n");
		bad_flags = true;
	}

	if (set_flags[BuildFlag_NoEscapeAnalysis] && (set_flags[BuildFlag_VetNilDeref] || set_flags[BuildFlag_VetUninitialized])) {
		gb_printf_err("-vet-nil-deref and -vet-uninitialized cannot be used with -no-escape-analysis, as they are part of it\n");
		bad_flags = true;
	}

	if (set_flags[BuildFlag_NoAtomicAnalysis] && set_flags[BuildFlag_VetAtomicAccess]) {
		gb_printf_err("-vet-atomic-access cannot be used with -no-atomic-analysis, as it is part of it\n");
		bad_flags = true;
	}

	if ((!(build_context.export_timings_format == TimingsExportUnspecified)) && (build_context.export_timings_file.len == 0)) {
		gb_printf_err("`-export-timings:<format>` requires `-export-timings-file:<filename>` to be specified as well\n");
		bad_flags = true;
	} else if ((build_context.export_timings_format == TimingsExportUnspecified) && (build_context.export_timings_file.len > 0)) {
		gb_printf_err("`-export-timings-file:<filename>` requires `-export-timings:<format>` to be specified as well\n");
		bad_flags = true;
	}

	if (build_context.export_timings_format && !(build_context.show_timings || build_context.show_more_timings)) {
		gb_printf_err("`-export-timings:<format>` requires `-show-timings` or `-show-more-timings` to be present\n");
		bad_flags = true;
	}


	if (build_context.export_dependencies_format != DependenciesExportUnspecified && build_context.print_linker_flags) {
		gb_printf_err("-export-dependencies cannot be used with -print-linker-flags\n");
		bad_flags = true;
	} else if (build_context.show_timings && build_context.print_linker_flags) {
		gb_printf_err("-show-timings/-show-more-timings cannot be used with -print-linker-flags\n");
		bad_flags = true;
	}


	if ((build_context.command_kind & (Command_doc | Command_test)) == 0 && build_context.test_all_packages) {
		gb_printf_err("`-test-all-packages` can only be used with `odin build -build-mode:test`, `odin test`, or `odin doc`.\n");
		bad_flags = true;
	}

	bool overlay_link = build_context.build_mode == BuildMode_Executable &&
	                    !build_context.print_linker_flags &&
	                    build_context.extra_linker_flags.len == 0;
	FingerprintMode mode = build_context.fingerprint_mode;
	if (build_context.internal_reuse_overlays) {
		if (!overlay_link ||
		    mode != Fingerprint_ReuseObjects ||
		    build_context.internal_verify_overlays ||
		    build_context.optimization_level > OptimizationLevel_Minimal ||
		    build_context.sanitizer_flags != 0 ||
		    build_context.keep_temp_files) {
			gb_printf_err("-internal-reuse-overlays requires -incremental, -o:none or -o:minimal and an executable "
			              "without sanitizers, verification, custom linker flags or -keep-temp-files\n");
			bad_flags = true;
		}
	} else if (build_context.internal_verify_overlay_links) {
		if (!overlay_link || mode != Fingerprint_VerifyObjects) {
			gb_printf_err("-internal-verify-overlay-links requires -verify-incremental and an executable without custom linker flags\n");
			bad_flags = true;
		}
	} else if (build_context.internal_shadow_overlays && mode != Fingerprint_VerifyObjects) {
		char const *flag = build_context.internal_verify_overlays ? "internal-verify-overlays" : "internal-shadow-overlays";
		gb_printf_err("-%s requires -verify-incremental\n", flag);
		bad_flags = true;
	} else if (build_context.internal_profile_procedures && !lb_using_object_cache()) {
		gb_printf_err("-internal-profile-procedures requires -incremental or -verify-incremental\n");
		bad_flags = true;
	}

	if (mode != Fingerprint_Disabled) {
		if (build_context.use_single_module ||
		    build_context.ignore_llvm_build ||
		    build_context.lto_kind != LTO_None ||
		    build_context.build_mode == BuildMode_LLVM_IR ||
		    build_context.build_mode == BuildMode_Assembly) {
			gb_printf_err("Incremental compilation and fingerprint verification require separate native objects without LTO\n");
			bad_flags = true;
		}
	}

	if (build_context.did_you_mean_limit == 0) build_context.did_you_mean_limit = DEFAULT_DID_YOU_MEAN_LIMIT;

	return !bad_flags;
}

gb_internal void json_escape_string(gbString *s, String str) {
	*s = gb_string_appendc(*s, "\"");
	for (isize i = 0; i < str.len; i++) {
		*s = json_escape_char(*s, str[i]);
	}
	*s = gb_string_appendc(*s, "\"");
}

gb_internal void timings_export_all(Timings *t, Checker *c, bool timings_are_finalized = false) {
	GB_ASSERT((!(build_context.export_timings_format == TimingsExportUnspecified) && build_context.export_timings_file.len > 0));

	/*
		NOTE(Jeroen): Whether we call `timings_print_all()`, then `timings_export_all()`, the other way around,
		or just one of them, we only need to stop the clock once.
	*/
	if (!timings_are_finalized) {
		timings__stop_current_section(t);
		t->total.finish = time_stamp_time_now();
	}

	TimingUnit unit = TimingUnit_Millisecond;

	/*
		Prepare file for export.
	*/
	gbFile f = {};
	char * fileName = (char *)build_context.export_timings_file.text;
	gbFileError err = gb_file_open_mode(&f, gbFileMode_Write, fileName);
	if (err != gbFileError_None) {
		gb_printf_err("Failed to export timings to: %s\n", fileName);
		exit_with_errors();
		return;
	} else {
		gb_printf("\nExporting timings to '%s'... ", fileName);
	}
	defer (gb_file_close(&f));

	if (build_context.export_timings_format == TimingsExportJson) {
		/*
			JSON export
		*/
		Parser *p             = c->parser;
		isize lines           = p->total_line_count;
		isize tokens          = p->total_token_count;
		isize files           = 0;
		isize packages        = p->packages.count;
		isize total_file_size = 0;
		for (AstPackage *pkg : p->packages) {
			files += pkg->files.count;
			for (AstFile *file : pkg->files) {
				total_file_size += file->tokenizer.end - file->tokenizer.start;
			}
		}

		gb_fprintf(&f, "{\n");
		gb_fprintf(&f, "\t\"totals\": [\n");

		gb_fprintf(&f, "\t\t{\"name\": \"total_packages\",  \"count\": %td},\n", packages);
		gb_fprintf(&f, "\t\t{\"name\": \"total_files\",     \"count\": %td},\n", files);
		gb_fprintf(&f, "\t\t{\"name\": \"total_lines\",     \"count\": %td},\n", lines);
		gb_fprintf(&f, "\t\t{\"name\": \"total_tokens\",    \"count\": %td},\n", tokens);
		gb_fprintf(&f, "\t\t{\"name\": \"total_file_size\", \"count\": %td}\n", total_file_size);

		gb_fprintf(&f, "\t],\n");

		gb_fprintf(&f, "\t\"timings\": [\n");

		t->total_time_seconds = time_stamp_as_s(t->total, t->freq);
		gbString label = gb_string_make(heap_allocator(), "");
		defer (gb_string_free(label));
		auto write_timing = [&](TimeStamp const &ts) {
			gb_string_clear(label);
			json_escape_string(&label, ts.label);
			gb_fprintf(&f, "\t\t{\"name\": %s, \"millis\": %.3f}", label, time_stamp(ts, t->freq, unit));
		};

		write_timing(t->total);
		for (TimeStamp const &ts : t->sections) {
			gb_fprintf(&f, ",\n");
			write_timing(ts);
		}

		gb_fprintf(&f, "\n\t]\n");

		gb_fprintf(&f, "}\n");
	} else if (build_context.export_timings_format == TimingsExportCSV) {
		/*
			CSV export
		*/
		t->total_time_seconds = time_stamp_as_s(t->total, t->freq);
		f64 total_time = time_stamp(t->total, t->freq, unit);

		/*
			CSV doesn't really like floating point values. Cast to `int`.
		*/
		gb_fprintf(&f, "\"%.*s\", %d\n", LIT(t->total.label), int(total_time));

		for (TimeStamp const &ts : t->sections) {
			f64 section_time = time_stamp(ts, t->freq, unit);
			gb_fprintf(&f, "\"%.*s\", %d\n", LIT(ts.label), int(section_time));
		}
	}

	gb_printf("Done.\n");
}

gb_internal void check_defines(BuildContext *bc, Checker *c) {
	for (auto const &entry : bc->defined_values) {
		String name = make_string_c(entry.key);

		bool found = false;
		for_array(i, c->info.defineables) {
			Defineable *def = &c->info.defineables[i];
			if (def->name == name) {
				found = true;
				break;
			}
		}

		if (!found) {
			ERROR_BLOCK();
			warning(nullptr, "given -define:%.*s is unused in the project", LIT(name));

			if (!global_ignore_warnings()) {
				error_line("\tSuggestion: use the -show-defineables flag for an overview of the possible defines\n");
			}
		}
	}
}

gb_internal void temp_alloc_defineable_strings(Checker *c) {
	for_array(i, c->info.defineables) {
		Defineable *def = &c->info.defineables[i];
		def->default_value_str = make_string_c(write_exact_value_to_string(gb_string_make(temporary_allocator(), ""), def->default_value));
		def->pos_str           = make_string_c(token_pos_to_string(def->pos));
	}
}

gb_internal GB_COMPARE_PROC(defineables_cmp) {
	Defineable *x = (Defineable *)a;
	Defineable *y = (Defineable *)b;

	int cmp = 0;

	String x_file = get_file_path_string(x->pos.file_id);
	String y_file = get_file_path_string(y->pos.file_id);
	cmp = string_compare(x_file, y_file);
	if (cmp) {
		return cmp;
	}

	return i32_cmp(x->pos.offset, y->pos.offset);
}

gb_internal void sort_defineables_and_remove_duplicates(Checker *c) {
	if (c->info.defineables.count == 0) {
		return;
	}
	gb_sort_array(c->info.defineables.data, c->info.defineables.count, defineables_cmp);

	Defineable prev = c->info.defineables[0];
	for (isize i = 1; i < c->info.defineables.count; ) {
		Defineable curr = c->info.defineables[i];
		if (prev.pos == curr.pos) {
			array_ordered_remove(&c->info.defineables, i);
			continue;
		}
		prev = curr;
		i++;
	}
}

gb_internal void export_defineables(Checker *c, String path) {
	gbFile f = {};
	gbFileError err = gb_file_open_mode(&f, gbFileMode_Write, (char *)path.text);
	if (err != gbFileError_None) {
		gb_printf_err("Failed to export defineables to: %.*s\n", LIT(path));
		gb_exit(1);
		return;
	} else {
		gb_printf("Exporting defineables to '%.*s'...\n", LIT(path));
	}
	defer (gb_file_close(&f));

	gbString docs = gb_string_make(heap_allocator(), "");
	defer (gb_string_free(docs));

	gb_fprintf(&f, "Defineable,Default Value,Docs,Location\n");
	for_array(i, c->info.defineables) {
		Defineable *def = &c->info.defineables[i];

		gb_string_clear(docs);
		if (def->docs) {
			docs = gb_string_appendc(docs, "\"");
			for (Token const &token : def->docs->list) {
				for (isize i = 0; i < token.string.len; i++) {
					u8 c = token.string.text[i];
				   	if (c == '"') {
				   		docs = gb_string_appendc(docs, "\"\"");
				   	} else {
						docs = gb_string_append_length(docs, &c, 1);
					}
				}
			}
			docs = gb_string_appendc(docs, "\"");
		}

		gb_fprintf(&f,"%.*s,%.*s,%s,%.*s\n", LIT(def->name), LIT(def->default_value_str), docs, LIT(def->pos_str));
	}
}

gb_internal void show_defineables(Checker *c) {
	for_array(i, c->info.defineables) {
		Defineable *def = &c->info.defineables[i];
		if (has_ansi_terminal_colours()) {
			gb_printf("\x1b[0;90m");
		}
		printf("%.*s\n", LIT(def->pos_str));
		if (def->docs) {
			for (Token const &token : def->docs->list) {
				gb_printf("%.*s\n", LIT(token.string));
			}
		}
		if (has_ansi_terminal_colours()) {
			gb_printf("\x1b[0m");
		}
		gb_printf("%.*s :: %.*s\n\n", LIT(def->name), LIT(def->default_value_str));
	}
}

gb_internal void show_import_graph(Checker *c) {
	Parser *p = c->parser;

	gb_printf("digraph odin_import_graph {\n\tnode [shape=box];\n");

	int cluster_counter = 0;
	for (LibraryCollections coll : library_collections) {
		gb_printf("\tsubgraph cluster_%i {\n", cluster_counter);
		gb_printf("\t\tlabel = \"%.*s\";\n", LIT(coll.name));
		gb_printf("\t\tnode [style=filled, fillcolor=white];\n");
		if (coll.name =="core") {
			gb_printf("\t\tbgcolor = lightsalmon;\n");
		} else if (coll.name =="vendor") {
			gb_printf("\t\tbgcolor = lightblue;\n");
		} else if (coll.name =="base") {
			gb_printf("\t\tbgcolor = lightcoral;\n");
			gb_printf("\t\tintrinsics;\n");
			gb_printf("\t\tbuiltin;\n");
		}
		for (AstPackage *pkg : p->packages) {
			if (string_starts_with(pkg->fullpath, coll.path)) {
				gb_printf("\t\t\"%.*s\";\n", LIT(pkg->fullpath));
			}
		}
		gb_printf("\t}\n");
		cluster_counter += 1;
	}

	for (AstPackage *pkg : p->packages) {
		for (int i = 0; i < pkg->files.count; i++) {
			AstFile *file = pkg->files[i];
			for(Ast *imp : file->imports) {
				GB_ASSERT(imp->kind == Ast_ImportDecl);

				bool exists = false;
				for (int j = i + 1; j < pkg->files.count; j++) {
					AstFile *other_file = pkg->files[j];
					for(Ast *other_imp : other_file->imports) {
						GB_ASSERT(other_imp->kind == Ast_ImportDecl);
						if (0 == string_compare(imp->ImportDecl.fullpath, other_imp->ImportDecl.fullpath)) {
							exists = true;
							break;
						}
					}
					if (exists) {
						break;
					}
				}

				if (exists) {
					continue;
				}

				String path = imp->ImportDecl.fullpath;
				if (imp->ImportDecl.package != nullptr) {
					path = imp->ImportDecl.package->fullpath;
				}

				gb_printf("\t\"%.*s\" -> \"%.*s\";\n", LIT(pkg->fullpath), LIT(path));
			}
		}
	}

	gb_printf("}\n\n");
}

gb_internal void add_time_to_tokenize_only(AstFile *f, f64 *time, u64 *cpu_time) {
	isize size = f->tokenizer.end - f->tokenizer.start;
	if (size <= 0) {
		return;
	}
	Tokenizer t = {};
	t.curr_file_id = f->id;
	init_tokenizer_with_data(&t, f->fullpath, f->tokenizer.start, size);

	u64 start     = time_stamp_time_now();
	u64 cpu_start = thread_cpu_time_now();
	Token token = {};
	do {
		tokenizer_get_token(&t, &token);
	} while (token.kind != Token_EOF && token.kind != Token_Invalid);
	*cpu_time += thread_cpu_time_now()-cpu_start;
	*time     += cast(f64)(time_stamp_time_now()-start)/cast(f64)time_stamp__freq();
}

gb_internal GB_COMPARE_PROC(file_cpu_time_to_parse_cmp) {
	AstFile *x = *(AstFile **)a;
	AstFile *y = *(AstFile **)b;
	if (x->cpu_time_to_parse != y->cpu_time_to_parse) {
		return x->cpu_time_to_parse > y->cpu_time_to_parse ? -1 : +1;
	}
	return string_compare(x->fullpath, y->fullpath);
}

gb_internal void show_parse_timings(Parser *p, Timings *t) {
	auto all_files = array_make<AstFile *>(heap_allocator(), 0, p->packages.count*8);
	defer (array_free(&all_files));
	for (AstPackage *pkg : p->packages) {
		for (AstFile *file : pkg->files) {
			array_add(&all_files, file);
		}
	}

	isize tokens = p->total_token_count;
	isize lines  = p->total_line_count;
	isize total_file_size = 0;

	f64 load_time          = 0;
	u64 load_cpu_ticks     = 0;
	f64 parse_time         = 0;
	u64 parse_cpu_ticks    = 0;
	f64 setup_time         = 0;
	u64 setup_cpu_ticks    = 0;
	f64 tokenize_time      = 0;
	u64 tokenize_cpu_ticks = 0;

	for (AstFile *file : all_files) {
		total_file_size += file->tokenizer.end - file->tokenizer.start;
		load_time       += file->time_to_load;
		parse_time      += file->time_to_parse;
		setup_time      += file->time_to_setup_decls;
		load_cpu_ticks  += file->cpu_time_to_load;
		parse_cpu_ticks += file->cpu_time_to_parse;
		setup_cpu_ticks += file->cpu_time_to_setup_decls;

		add_time_to_tokenize_only(file, &tokenize_time, &tokenize_cpu_ticks);
	}

	f64 wall_time = 0;
	for (TimeStamp const &s : t->sections) {
		if (s.label == "parse files") {
			wall_time = time_stamp_as_s(s, t->freq);
			break;
		}
	}

	isize thread_count = gb_max(global_thread_pool.threads.count, 1);
	f64 task_time      = load_time + parse_time + setup_time;
	u64 task_cpu_ticks = load_cpu_ticks + parse_cpu_ticks + setup_cpu_ticks;
	f64 mib = cast(f64)total_file_size/(1024.0*1024.0);

	// A million ticks is a million cycles on Windows and a millisecond elsewhere.
#if defined(GB_SYSTEM_WINDOWS)
	bool const cpu_cycles = true;
#else
	bool const cpu_cycles = false;
#endif
	char const *cpu_unit  = cpu_cycles ? "Mcycles" : "ms";
	char const *cost_unit = cpu_cycles ? "cycles"  : "us";
	f64 const cost_scale  = cpu_cycles ? 1.0 : 1.0e-3;

	auto const &row = [&](char const *label, f64 time, f64 ticks, bool rates) {
		gb_printf_err("    %s - %9.3f ms  %9.3f %s", label, 1.0e3*time, 1.0e-6*ticks, cpu_unit);
		f64 seconds = cpu_cycles ? time : 1.0e-9*ticks;
		if (rates && seconds > 0 && tokens > 0 && lines > 0) {
			f64 lines_per_second = cast(f64)lines/seconds;
			char const *loc = "  LOC/s";
			if (lines_per_second >= 1.0e6) {
				lines_per_second /= 1.0e6;
				loc = " MLOC/s";
			} else if (lines_per_second >= 1.0e3) {
				lines_per_second /= 1.0e3;
				loc = " kLOC/s";
			}
			gb_printf_err("  %7.3f %s/token  %7.3f %s/line  %8.2f MiB/s  %7.2f%s",
			              cost_scale*ticks/cast(f64)tokens, cost_unit, cost_scale*ticks/cast(f64)lines, cost_unit,
			              mib/seconds, lines_per_second, loc);
		}
		gb_printf_err("\n");
	};

	gb_printf_err("Parsing (%td files, %td lines, %td tokens, %.2f MiB, %td threads)\n", all_files.count, lines, tokens, mib, thread_count);
	gb_printf_err("    parse files                      - %9.3f ms (wall time)\n", 1.0e3*wall_time);
	if (cpu_cycles) {
		gb_printf_err("                                         wall time    CPU cycles   (throughput from summed wall time)\n");
	} else {
		gb_printf_err("                                         wall time   CPU time  (rates from the CPU time)\n");
	}
	row(          "file tasks                      ", task_time, cast(f64)task_cpu_ticks, false);
	row(          "  loading files                 ", load_time, cast(f64)load_cpu_ticks, false);
	row(          "  tokenizing and parsing        ", parse_time, cast(f64)parse_cpu_ticks, true);
	row(          "  setting up decls and imports  ", setup_time, cast(f64)setup_cpu_ticks, false);
	row(          "tokenizing alone, 1 thread      ", tokenize_time, cast(f64)tokenize_cpu_ticks, true);
	if (build_context.thread_count == 1) {
		row(      "parsing alone (estimated)       ", parse_time-tokenize_time, cast(f64)parse_cpu_ticks-cast(f64)tokenize_cpu_ticks, true);
	} else {
		gb_printf_err("    parsing alone                    - estimated with -thread-count:1\n");
	}
	gb_printf_err("    the file tasks kept the threads %.0f%% busy", 100.0*task_time/(wall_time*cast(f64)thread_count));
	if (!cpu_cycles) {
		gb_printf_err(" and %.0f%% of their time was spent running", 100.0e-9*cast(f64)task_cpu_ticks/task_time);
	}
	gb_printf_err("\n\n");

	array_sort(all_files, file_cpu_time_to_parse_cmp);
	gb_printf_err("Slowest files to tokenize and parse, by CPU %s\n", cpu_cycles ? "cycles" : "time");
	for (isize i = 0; i < gb_min(all_files.count, 8); i++) {
		AstFile *file = all_files[i];
		f64 ticks = cast(f64)file->cpu_time_to_parse;
		gb_printf_err("    %9.3f %s  %9.3f ms (wall)  %8td tokens  %7.3f %s/token  %.*s\n",
		              1.0e-6*ticks, cpu_unit, 1.0e3*file->time_to_parse, file->token_count,
		              cost_scale*ticks/cast(f64)gb_max(file->token_count, 1), cost_unit, LIT(file->fullpath));
	}
	gb_printf_err("\n");
}

gb_internal void show_timings(Checker *c, Timings *t) {
	Parser *p      = c->parser;
	isize lines    = p->total_line_count;
	isize tokens   = p->total_token_count;
	isize files    = 0;
	isize packages = p->packages.count;
	isize total_file_size = 0;
	for (AstPackage *pkg : p->packages) {
		files += pkg->files.count;
		for (AstFile *file : pkg->files) {
			total_file_size += file->tokenizer.end - file->tokenizer.start;
		}
	}

	timings_print_all(t);

	PRINT_PEAK_USAGE();

	if (!(build_context.export_timings_format == TimingsExportUnspecified)) {
		timings_export_all(t, c, true);
	}

	if (build_context.show_debug_messages && build_context.show_more_timings) {
		{
			gb_printf_err("\n");
			gb_printf_err("Total Lines     - %td\n", lines);
			gb_printf_err("Total Tokens    - %td\n", tokens);
			gb_printf_err("Total Files     - %td\n", files);
			gb_printf_err("Total Packages  - %td\n", packages);
			gb_printf_err("Total File Size - %td\n", total_file_size);
			gb_printf_err("\n");
		}
		{
			isize total = 0;
			isize total_bytes = 0;
			gb_printf_err("     Count     Size  Type Kind\n");
			for (isize kind = 1; kind < Type_Count; kind++) {
				isize count = global_type_kind_counts[kind].load(std::memory_order_relaxed);
				isize size = type_alloc_size(cast(TypeKind)kind);
				total += count;
				total_bytes += count*size;
				gb_printf_err("%10td %8td  %.*s\n", count, size, LIT(type_strings[kind]));
			}
			gb_printf_err("Total Types     - %td (%td bytes)\n", total, total_bytes);
			gb_printf_err("\n");
		}
		show_parse_timings(p, t);
		{
			TimeStamp ts = {};
			TimeStamp ts_end = {};
			for (TimeStamp const &s : t->sections) {
				if (s.label == "type check") {
					ts = s;
				}
				if (s.label == "type check finish") {
					GB_ASSERT(ts.label != "");
					ts_end = s;
					break;
				}
			}
			GB_ASSERT(ts.label != "");
			GB_ASSERT(ts_end.label != "");

			ts.finish = ts_end.finish;

			f64 parse_time = time_stamp_as_s(ts, t->freq);
			gb_printf_err("Checker pass\n");
			gb_printf_err("LOC/s        - %.3f\n", cast(f64)lines/parse_time);
			gb_printf_err("us/LOC       - %.3f\n", 1.0e6*parse_time/cast(f64)lines);
			gb_printf_err("Tokens/s     - %.3f\n", cast(f64)tokens/parse_time);
			gb_printf_err("us/Token     - %.3f\n", 1.0e6*parse_time/cast(f64)tokens);
			gb_printf_err("bytes/s      - %.3f\n", cast(f64)total_file_size/parse_time);
			gb_printf_err("MiB/s        - %.3f\n", (cast(f64)total_file_size/parse_time)/(1024*1024));
			gb_printf_err("us/bytes     - %.3f\n", 1.0e6*parse_time/cast(f64)total_file_size);
			gb_printf_err("\n");
		}
		{
			f64 total_time = t->total_time_seconds;
			gb_printf_err("Total pass\n");
			gb_printf_err("LOC/s        - %.3f\n", cast(f64)lines/total_time);
			gb_printf_err("us/LOC       - %.3f\n", 1.0e6*total_time/cast(f64)lines);
			gb_printf_err("Tokens/s     - %.3f\n", cast(f64)tokens/total_time);
			gb_printf_err("us/Token     - %.3f\n", 1.0e6*total_time/cast(f64)tokens);
			gb_printf_err("bytes/s      - %.3f\n", cast(f64)total_file_size/total_time);
			gb_printf_err("MiB/s        - %.3f\n", cast(f64)(total_file_size/total_time)/(1024*1024));
			gb_printf_err("us/bytes     - %.3f\n", 1.0e6*total_time/cast(f64)total_file_size);
			gb_printf_err("\n");
		}
	}
}

gb_internal GB_COMPARE_PROC(file_path_cmp) {
	AstFile *x = *(AstFile **)a;
	AstFile *y = *(AstFile **)b;
	return string_compare(x->fullpath, y->fullpath);
}

gb_internal bool make_escape_path(gbString *s, String path) {
	for (isize i = 0; i < path.len; i++) {
		u8 c = path[i];
		if (c == '\n' || c == '\r' || c == 0) {
			return false;
		}
		if (c == ' ' || c == '\t' || c == '#') {
			for (isize k = i; k > 0 && path[k-1] == '\\'; k--) {
				*s = gb_string_appendc(*s, "\\");
			}
			*s = gb_string_appendc(*s, "\\");
		} else if (c == '$') {
			*s = gb_string_appendc(*s, "$");
		}
		*s = gb_string_append_length(*s, &c, 1);
	}
	return true;
}

gb_internal void export_dependencies(Checker *c) {
	GB_ASSERT(build_context.export_dependencies_format != DependenciesExportUnspecified);

	if (build_context.export_dependencies_file.len <= 0) {
		gb_printf_err("No dependency file specified with `-export-dependencies-file`\n");
		exit_with_errors();
		return;
	}

	Parser *p = c->parser;

	gbFile f = {};
	char * fileName = (char *)build_context.export_dependencies_file.text;
	gbFileError err = gb_file_open_mode(&f, gbFileMode_Write, fileName);
	if (err != gbFileError_None) {
		gb_printf_err("Failed to export dependencies to: %s\n", fileName);
		exit_with_errors();
		return;
	}
	defer (gb_file_close(&f));


	auto files = array_make<AstFile *>(heap_allocator());
	for (AstPackage *pkg : p->packages) {
		for (AstFile *f : pkg->files) {
			array_add(&files, f);
		}
	}
	array_sort(files, file_path_cmp);


	auto load_files = array_make<LoadFileCache *>(heap_allocator());
	for (auto const &entry : c->info.load_file_cache) {
		auto *cache = entry.value;
		if (!cache || !cache->exists) {
			continue;
		}
		array_add(&load_files, cache);
	}
	array_sort(load_files, file_cache_sort_cmp);

	if (build_context.export_dependencies_format == DependenciesExportMake) {
		String exe_name = path_to_string(heap_allocator(), build_context.build_paths[BuildPath_Output]);
		defer (gb_free(heap_allocator(), exe_name.text));

		auto paths = array_make<String>(heap_allocator(), 0, files.count + load_files.count);
		defer (array_free(&paths));
		for (AstFile *file : files) {
			array_add(&paths, file->fullpath);
		}
		for (LoadFileCache *cache : load_files) {
			array_add(&paths, cache->path);
		}

		gbString line = gb_string_make(heap_allocator(), "");
		defer (gb_string_free(line));

		if (!make_escape_path(&line, exe_name)) {
			gb_printf_err("Cannot write %.*s to a make dependency file\n", LIT(exe_name));
			exit_with_errors();
			return;
		}
		line = gb_string_appendc(line, ":");

		isize current_line_length = gb_string_length(line);

		for (String const &path : paths) {
			/* Arbitrary line break value. Maybe make this better? */
			if (current_line_length >= 80-2) {
				line = gb_string_appendc(line, " \\\n ");
				current_line_length = 1;
			}

			line = gb_string_appendc(line, " ");
			isize before = gb_string_length(line);
			if (!make_escape_path(&line, path)) {
				gb_printf_err("Cannot write %.*s to a make dependency file\n", LIT(path));
				exit_with_errors();
				return;
			}
			current_line_length += 1 + gb_string_length(line) - before;
		}

		line = gb_string_appendc(line, "\n");
		gb_file_write(&f, line, gb_string_length(line));
	} else if (build_context.export_dependencies_format == DependenciesExportJson) {
		gbString out = gb_string_make(heap_allocator(), "");
		defer (gb_string_free(out));

		out = gb_string_appendc(out, "{\n");

		out = gb_string_appendc(out, "\t\"source_files\": [\n");

		for_array(i, files) {
			out = gb_string_appendc(out, "\t\t");
			json_escape_string(&out, files[i]->fullpath);
			if (i+1 < files.count) {
				out = gb_string_appendc(out, ",");
			}
			out = gb_string_appendc(out, "\n");
		}

		out = gb_string_appendc(out, "\t],\n");

		out = gb_string_appendc(out, "\t\"load_files\": [\n");

		for_array(i, load_files) {
			out = gb_string_appendc(out, "\t\t");
			json_escape_string(&out, load_files[i]->path);
			if (i+1 < load_files.count) {
				out = gb_string_appendc(out, ",");
			}
			out = gb_string_appendc(out, "\n");
		}

		out = gb_string_appendc(out, "\t]\n");

		out = gb_string_appendc(out, "}\n");
		gb_file_write(&f, out, gb_string_length(out));
	}
}

gb_internal void export_linked_libraries(LinkerData *gen) {
	gbFile f = {};
	char * fileName = (char *)build_context.export_linked_libs_path.text;
	gbFileError err = gb_file_open_mode(&f, gbFileMode_Write, fileName);
	if (err != gbFileError_None) {
		gb_printf_err("Failed to export linked library list to: %s\n", fileName);
		exit_with_errors();
		return;
	}
	defer (gb_file_close(&f));

	StringSet min_libs_set = {};
	string_set_init(&min_libs_set, 64);
	defer (string_set_destroy(&min_libs_set));

	for (auto *e : gen->foreign_libraries) {
		GB_ASSERT(e->kind == Entity_LibraryName);
		ast_node(imp, ForeignImportDecl, e->LibraryName.decl);

		for (isize i = 0; i < e->LibraryName.paths.count; i++) {
			String lib_path = e->LibraryName.paths[i];
			if (lib_path.len == 0) {
				continue;
			}

			if (string_set_update(&min_libs_set, lib_path)) {
				continue;
			}

			gb_fprintf(&f, "%.*s\t", LIT(lib_path));

			String ext = path_extension(lib_path, false);
			if (str_eq_ignore_case(ext, "a") || str_eq_ignore_case(ext, "lib") ||
				str_eq_ignore_case(ext, "o") || str_eq_ignore_case(ext, "obj")
			) {
				gb_fprintf(&f, "static");
			} else {
				gb_fprintf(&f, "dynamic");
			}

			gb_fprintf(&f, "\t");

			Ast *file_path = imp->filepaths[i];
			GB_ASSERT(file_path->tav.mode == Addressing_Constant && file_path->tav.value().kind == ExactValue_String);
			String file_path_str = file_path->tav.value().value_string;

			if (string_starts_with(file_path_str, str_lit("system:"))) {
				gb_fprintf(&f, "system");
			} else {
				gb_fprintf(&f, "user");
			}

			gb_fprintf(&f, "\n");
		}
	}
}

gb_internal bool output_overwrites_an_input(Parser *p) {
	if (build_context.build_paths.count <= BuildPath_Output) {
		return false;
	}
	Path const &out = build_context.build_paths[BuildPath_Output];
	if (out.name.len == 0) {
		return false;
	}
	String output_file = path_to_string(heap_allocator(), out);
	defer (gb_free(heap_allocator(), output_file.text));

	FileId out_id = {};
	if (!path_file_id(output_file, &out_id)) {
		return false;
	}
	for (AstPackage *pkg : p->packages) {
		for (AstFile *f : pkg->files) {
			FileId id = {};
			if (path_file_id(f->fullpath, &id) && file_id_equal(id, out_id)) {
				gb_printf_err("Output path %.*s would overwrite the input %.*s.\n", LIT(output_file), LIT(f->fullpath));
				return true;
			}
		}
	}
	return false;
}


gb_internal int print_show_help(String const arg0, String command, String optional_flag = {}) {
	bool help_resolved = false;
	bool printed_usage_header = false;
	bool printed_flags_header = false;

	if (command == "help" && optional_flag.len != 0 && optional_flag[0] != '-') {
		command = optional_flag;
		optional_flag = {};
	}

	auto const print_usage_header_once = [&help_resolved, &printed_usage_header, arg0, command]() {
		if (printed_usage_header) {
			return;
		}
		print_usage_line(0, "%.*s is a tool for managing Odin source code.", LIT(arg0));
		print_usage_line(0, "Usage:");
		print_usage_line(1, "%.*s %.*s [arguments]", LIT(arg0), LIT(command));
		print_usage_line(0, "");
		help_resolved = true;
		printed_usage_header = true;
	};

	if (command == "build") {
		print_usage_header_once();
		print_usage_line(1, "build   Compiles directory of .odin files as an executable.");
		print_usage_line(2, "One must contain the program's entry point, all must be in the same package.");
		print_usage_line(2, "Use `-file` to build a single file instead.");
		print_usage_line(2, "Examples:");
		print_usage_line(3, "odin build .                     Builds package in current directory.");
		print_usage_line(3, "odin build <dir>                 Builds package in <dir>.");
		print_usage_line(3, "odin build filename.odin -file   Builds single-file package, must contain entry point.");
	} else if (command == "run") {
		print_usage_header_once();
		print_usage_line(1, "run     Same as 'build', but also then runs the newly compiled executable.");
		print_usage_line(2, "Append an empty flag and then the args, '-- <args>', to specify args for the output.");
		print_usage_line(2, "Examples:");
		print_usage_line(3, "odin run .                     Builds and runs package in current directory.");
		print_usage_line(3, "odin run <dir>                 Builds and runs package in <dir>.");
		print_usage_line(3, "odin run filename.odin -file   Builds and runs single-file package, must contain entry point.");
	} else if (command == "check") {
		print_usage_header_once();
		print_usage_line(1, "check   Parses and type checks directory of .odin files.");
		print_usage_line(2, "Examples:");
		print_usage_line(3, "odin check .                     Type checks package in current directory.");
		print_usage_line(3, "odin check <dir>                 Type checks package in <dir>.");
		print_usage_line(3, "odin check <dir> <dir2> ... -workspace   Type checks the packages in <dir>, <dir2>, and so on, together.");
		print_usage_line(3, "odin check filename.odin -file   Type checks single-file package, must contain entry point.");
	} else if (command == "test") {
		print_usage_header_once();
		print_usage_line(1, "test    Builds and runs procedures with the attribute @(test) in the initial package.");
	} else if (command == "doc") {
		print_usage_header_once();
		print_usage_line(1, "doc     Generates documentation from a directory of .odin files.");
		print_usage_line(2, "Examples:");
		print_usage_line(3, "odin doc .                     Generates documentation on package in current directory.");
		print_usage_line(3, "odin doc <dir>                 Generates documentation on package in <dir>.");
		print_usage_line(3, "odin doc filename.odin -file   Generates documentation on single-file package.");
	} else if (command == "version") {
		print_usage_header_once();
		print_usage_line(1, "version   Prints version.");
	} else if (command == "strip-semicolon") {
		print_usage_header_once();
		print_usage_line(1, "strip-semicolon");
		print_usage_line(2, "Parses and type checks .odin file(s) and then removes unneeded semicolons from the entire project.");
	} else if (command == "bundle")  {
		print_usage_header_once();
		print_usage_line(1, "bundle <platform>   Bundles a directory in a specific layout for that platform");
		print_usage_line(2, "Supported platforms:");
		print_usage_line(3, "android");
		print_usage_line(0, "");
		print_usage_line(2, "odin bundle android <dir> makes an .apk, or an Android App Bundle with -out:<name>.aab, from:");
		print_usage_line(3, "<dir>/AndroidManifest.xml");
		print_usage_line(3, "<dir>/res/      (optional) resources, compiled with aapt2");
		print_usage_line(3, "<dir>/assets/   (optional)");
		print_usage_line(3, "<dir>/lib/<abi>/*.so, e.g. lib/arm64-v8a/libmain.so");
		print_usage_line(2, "It adds Odin's classes.dex, with the activity org.odin_lang.OdinActivity, and signs the result.");
		print_usage_line(2, "Needs ODIN_ANDROID_SDK (build-tools and a platform), a JDK (JAVA_HOME or PATH),");
		print_usage_line(2, "and for an .aab, ODIN_ANDROID_BUNDLETOOL set to bundletool's .jar.");
	} else if (command == "report") {
		print_usage_header_once();
		print_usage_line(1, "report  Prints information useful to reporting a bug.");
	} else if (command == "clear-cache") {
		print_usage_header_once();
		print_usage_line(1, "clear-cache [directory]   Clears all projects in an incremental compilation cache.");
		print_usage_line(2, "Defaults to .odin-cache in the current directory.");
		print_usage_line(2, "For -incremental:<directory>, pass that directory directly.");
		print_usage_line(2, "Build outputs and unrelated files are left intact.");
	} else if (command == "root") {
		print_usage_header_once();
		print_usage_line(1, "root    Prints the root path where Odin looks for the builtin collections.");
	}

	bool doc             = command == "doc";
	bool build           = command == "build";
	bool run_or_build    = command == "run" || command == "build" || command == "test";
	bool test_only       = command == "test";
	bool strip_semicolon = command == "strip-semicolon";
	bool check_only      = command == "check" || strip_semicolon;
	bool check           = run_or_build || check_only;
	bool bundle          = command == "bundle";

	if (command == "help") {
		doc             = true;
		build           = true;
		run_or_build    = true;
		test_only       = true;
		strip_semicolon = true;
		check_only      = true;
		check           = true;
	}




	auto const print_flag = [&optional_flag, &help_resolved, &printed_flags_header, print_usage_header_once](char const *flag) -> bool {
		if (optional_flag.len != 0) {
			String f = make_string_c(flag);
			isize i = string_index_byte(f, ':');
			if (i >= 0) {
				f.len = i;
			}
			if (optional_flag != f) {
				return false;
			}
		}
		print_usage_header_once();
		if (!printed_flags_header) {
			print_usage_line(0, "");
			print_usage_line(1, "Flags");
			print_usage_line(0, "");
			printed_flags_header = true;
		}
		help_resolved = true;
		print_usage_line(0, "");
		print_usage_line(1, flag);
		return true;
	};


	if (doc) {
		if (print_flag("-all-packages")) {
			print_usage_line(2, "Generates documentation for all packages used in the current project.");
		}
	}
	if (test_only) {
		if (print_flag("-all-packages")) {
			print_usage_line(2, "Tests all packages imported into the given initial package.");
		}
	}

	if (check) {
		if (print_flag("-bedrock")) {
			print_usage_line(2, "Disables numerous features. List of disabled features:");
			print_usage_line(3, "`map` types");
			print_usage_line(3, "128-bit integer types");
			print_usage_line(3, "runtime type information (-no-rtti)");
			print_usage_line(3, "non-constant global variables (-disable-non-constant-globals)");
			print_usage_line(3, "@(init) @(fini) (-disable-init-fini)");
			print_usage_line(3, "Anything Objective-C related");
			print_usage_line(3, "The default paths to the library collections 'core' and 'vendor'");
		}
	}

	if (build) {
		if (print_flag("-build-mode:<mode>")) {
			print_usage_line(2, "Sets the build mode.");
			print_usage_line(2, "Available options:");
				print_usage_line(3, "-build-mode:exe         Builds as an executable.");
				print_usage_line(3, "-build-mode:test        Builds as an executable that executes tests.");
				print_usage_line(3, "-build-mode:dll         Builds as a dynamically linked library.");
				print_usage_line(3, "-build-mode:shared      Builds as a dynamically linked library.");
				print_usage_line(3, "-build-mode:dynamic     Builds as a dynamically linked library.");
				print_usage_line(3, "-build-mode:lib         Builds as a statically linked library.");
				print_usage_line(3, "-build-mode:static      Builds as a statically linked library.");
				print_usage_line(3, "-build-mode:obj         Builds as an object file.");
				print_usage_line(3, "-build-mode:object      Builds as an object file.");
				print_usage_line(3, "-build-mode:assembly    Builds as an assembly file.");
				print_usage_line(3, "-build-mode:assembler   Builds as an assembly file.");
				print_usage_line(3, "-build-mode:asm         Builds as an assembly file.");
				print_usage_line(3, "-build-mode:llvm-ir     Builds as an LLVM IR file.");
				print_usage_line(3, "-build-mode:llvm        Builds as an LLVM IR file.");
		}
	}

	if (check) {
		if (print_flag("-collection:<name>=<filepath>")) {
			print_usage_line(2, "Defines a library collection used for imports and foreign imports.");
			print_usage_line(2, "Example: -collection:shared=dir/to/shared");
			print_usage_line(2, "Usage in Code:");
				print_usage_line(3, "import \"shared:foo\"");
				print_usage_line(3, "foreign import lib \"shared:libfoo.a\"");
		}

		if (print_flag("-sandbox-root:<dirpath>")) {
			print_usage_line(2, "Confines import, foreign import and #load paths. May be given more than once.");
			print_usage_line(2, "The main package must lie inside a sandbox root. Plain paths must resolve inside one;");
			print_usage_line(2, "a collection path (e.g. \"core:fmt\") may lie outside them, but may not leave its collection.");
			print_usage_line(2, "Without this flag, paths are not confined.");
			print_usage_line(2, "Example: -sandbox-root:. -sandbox-root:../shared");
		}

		if (print_flag("-custom-attribute:<string>")) {
			print_usage_line(2, "Add a custom attribute which will be ignored if it is unknown.");
			print_usage_line(2, "This can be used with metaprogramming tools.");
			print_usage_line(2, "Examples:");
				print_usage_line(3, "-custom-attribute:my_tag");
				print_usage_line(3, "-custom-attribute:my_tag,the_other_thing");
				print_usage_line(3, "-custom-attribute:my_tag -custom-attribute:the_other_thing");
		}
	}

	if (run_or_build) {
		if (print_flag("-debug")) {
			print_usage_line(2, "Enables debug information, and defines the global constant ODIN_DEBUG to be 'true'. Sets -o:none by default.");
		}
	}

	if (check) {
		if (print_flag("-default-to-nil-allocator")) {
			print_usage_line(2, "Sets the default allocator to be the nil_allocator, an allocator which does nothing.");
		}

		if (print_flag("-default-to-panic-allocator")) {
			print_usage_line(2, "Sets the default allocator to be the panic_allocator, an allocator which calls panic() on any allocation attempt.");
		}

		if (print_flag("-define:<name>=<value>")) {
			print_usage_line(2, "Sets the value of '#config(<name>, default_value)'.");
			print_usage_line(2, "The value is kept as text, and each '#config' parses it by the type of its default value:");
				print_usage_line(3, "string: the text as given, which may be empty");
				print_usage_line(3, "boolean: 'true' or 'false'");
				print_usage_line(3, "integer or float: an Odin number literal, e.g. 123, -0x7f, 1_000, 1.5e3");
				print_usage_line(3, "enum: the name of one of its fields");
			print_usage_line(2, "Example: -define:SPAM=123");
			print_usage_line(2, "Usage in code:");
				print_usage_line(3, "#config(SPAM, default_value)");
		}
	}

	if (run_or_build) {
		if (print_flag("-disable-assert")) {
			print_usage_line(2, "Disables the code generation of the built-in run-time 'assert' procedure, and defines the global constant ODIN_DISABLE_ASSERT to be 'true'.");
		}
	}

	if (check) {
		if (print_flag("-disable-init-fini")) {
			print_usage_line(2, "Disables the ability to use @(init) and @(fini) procedures");
		}
	}

	if (run_or_build) {
		if (print_flag("-disable-red-zone")) {
			print_usage_line(2, "Disables red zone on a supported freestanding target.");
		}
	}

	if (check) {
		if (print_flag("-disallow-do")) {
			print_usage_line(2, "Disallows the 'do' keyword in the project.");
		}

		if (print_flag("-disable-non-constant-globals")) {
			print_usage_line(2, "Disables any global variables which are not initialized with global constants");
		}
	}


	if (doc) {
		if (print_flag("-doc-format")) {
			print_usage_line(2, "Generates documentation as the .odin-doc format (useful for external tooling).");
		}
	}

	if (run_or_build) {
		if (print_flag("-dynamic-map-calls")) {
			print_usage_line(2, "Uses dynamic map calls to minimize code generation at the cost of runtime execution.");
		}
	}

	if (check) {
		if (print_flag("-error-pos-style:<string>")) {
			print_usage_line(2, "Available options:");
				print_usage_line(3, "-error-pos-style:unix      file/path:45:3:");
				print_usage_line(3, "-error-pos-style:odin      file/path(45:3)");
				print_usage_line(3, "-error-pos-style:default   (Defaults to 'odin'.)");
		}

		if (print_flag("-export-defineables:<filename>")) {
			print_usage_line(2, "Exports an overview of all the #config/#defined usages in CSV format to the given file path.");
			print_usage_line(2, "Example: -export-defineables:defineables.csv");
		}

		if (print_flag("-export-dependencies:<format>")) {
			print_usage_line(2, "Exports dependencies to one of a few formats. Requires `-export-dependencies-file`.");
			print_usage_line(2, "Available options:");
				print_usage_line(3, "-export-dependencies:make   Exports in Makefile format");
				print_usage_line(3, "-export-dependencies:json   Exports in JSON format");
		}

		if (print_flag("-export-dependencies-file:<filename>")) {
			print_usage_line(2, "Specifies the filename for `-export-dependencies`.");
			print_usage_line(2, "Example: -export-dependencies-file:dependencies.d");
		}
	}

	if (check_only) {
		if (print_flag("-export-semantics:<format>")) {
			print_usage_line(2, "Exports what each identifier refers to, its entity's kind, type, and definition, for editors and other tools.");
			print_usage_line(2, "Also exports type layouts and the branches of 'when' statements not taken. Requires `-export-semantics-file`.");
			print_usage_line(2, "It covers the packages named on the command line, or only the files given with `-export-semantics-for`.");
			print_usage_line(2, "It is written once type checking finishes, even with type errors, but not when the errors reach `-max-error-count`.");
			print_usage_line(2, "Tools should raise that, and remove the file before each run, as a previous one is otherwise left in place.");
			print_usage_line(2, "Available options:");
				print_usage_line(3, "-export-semantics:json   Exports in JSON format");
				print_usage_line(3, "-export-semantics:cbor   Exports in CBOR format");
		}

		if (print_flag("-export-semantics-file:<filename>")) {
			print_usage_line(2, "Specifies the filename for `-export-semantics`.");
			print_usage_line(2, "Example: -export-semantics-file:semantics.json");
		}

		if (print_flag("-export-semantics-for:<filename>")) {
			print_usage_line(2, "Exports the semantics of only this file. Can be given several times.");
			print_usage_line(2, "Example: -export-semantics-for:src/main.odin");
		}
	}

	if (check) {

		if (print_flag("-export-timings:<format>")) {
			print_usage_line(2, "Exports timings to one of a few formats. Requires `-show-timings` or `-show-more-timings`.");
			print_usage_line(2, "Available options:");
				print_usage_line(3, "-export-timings:json   Exports compile time stats to JSON.");
				print_usage_line(3, "-export-timings:csv    Exports compile time stats to CSV.");
		}

		if (print_flag("-export-timings-file:<filename>")) {
			print_usage_line(2, "Specifies the filename for `-export-timings`.");
			print_usage_line(2, "Example: -export-timings-file:timings.json");
		}
	}

	if (run_or_build) {
		if (print_flag("-extra-assembler-flags:<string>")) {
		print_usage_line(2, "Adds extra assembler specific flags in a string.");
		}

		if (print_flag("-extra-linker-flags:<string>")) {
		print_usage_line(2, "Adds extra linker specific flags in a string.");
		}
	}

	if (check) {
		if (print_flag("-file")) {
			print_usage_line(2, "Tells `%.*s %.*s` to treat the given file as a self-contained package.", LIT(arg0), LIT(command));
			print_usage_line(2, "This means that `<dir>/a.odin` won't have access to `<dir>/b.odin`'s contents.");
		}

		if (print_flag("-foreign-error-procedures")) {
			print_usage_line(2, "States that the error procedures used in the runtime are defined in a separate translation unit.");
		}

		if (print_flag("-ignore-unknown-attributes")) {
			print_usage_line(2, "Ignores unknown attributes.");
			print_usage_line(2, "This can be used with metaprogramming tools.");
		}
	}

	if (run_or_build) {
	#if defined(GB_SYSTEM_WINDOWS)
		if (print_flag("-ignore-vs-search")) {
			print_usage_line(2, "[Windows only]");
			print_usage_line(2, "Ignores the Visual Studio search for library paths.");
		}
	#endif
	}

	if (check) {
		if (print_flag("-ignore-warnings")) {
			print_usage_line(2, "Ignores warning messages.");
		}
	}

	if (run_or_build && print_flag("-incremental")) {
		print_usage_line(2, "Reuses unchanged object files after type checking.");
		print_usage_line(2, "The default cache is .odin-cache in the output directory.");
		print_usage_line(2, "Use -incremental:<directory> to choose a different cache directory.");
		print_usage_line(2, "Requires separate modules and native object files without LTO.");
		print_usage_line(2, "Use -show-timings to see cache statistics or 'odin clear-cache [directory]' to clear the cache.");
	}

	if (run_or_build && print_flag("-verify-incremental")) {
		print_usage_line(2, "Rebuilds all objects and compares each cache hit byte for byte with the fresh object.");
		print_usage_line(2, "Fails the build on a mismatch. Use this flag in place of -incremental.");
		print_usage_line(2, "Use -verify-incremental:<directory> to verify a custom cache.");
	}

	if (check) {
		if (print_flag("-integer-division-by-zero:<string>")) {
			print_usage_line(2, "Specifies the default behaviour for integer division by zero.");
			print_usage_line(2, "Available Options:");
			print_usage_line(3, "-integer-division-by-zero:trap        Trap on division/modulo/remainder by zero");
			print_usage_line(3, "-integer-division-by-zero:zero        x/0 == 0 and x%%0 == x and x%%%%0 == x");
			print_usage_line(3, "-integer-division-by-zero:self        x/0 == x and x%%0 == 0 and x%%%%0 == 0");
			print_usage_line(3, "-integer-division-by-zero:all-bits    x/0 == ~T(0) and x%%0 == x and x%%%%0 == x");
		}
	}

	if (check) {
		if (print_flag("-json-errors")) {
			print_usage_line(2, "Prints the error messages as json to stderr.");
		}
	}

	if (run_or_build) {
		if (print_flag("-keep-temp-files")) {
			print_usage_line(2, "Keeps the temporary files generated during compilation.");
		}
	} else if (strip_semicolon) {
		if (print_flag("-keep-temp-files")) {
			print_usage_line(2, "Keeps the temporary files generated during stripping the unneeded semicolons from files.");
		}
	}

	if (test_only || run_or_build) {
		if (print_flag("-keep-executable")) {
			print_usage_line(2, "Keep the executable generated by `odin test` or `odin run` after running it. We clean it up by default.");
			print_usage_line(2, "If you build your program or test using `odin build`, the compiler does not automatically execute");
			print_usage_line(2, "the resulting program, and this option is not applicable.");
		}
	}

	if (run_or_build) {
		if (print_flag("-lifetime-markers")) {
			print_usage_line(2, "Emits lifetime markers for named locals, so that locals from");
			print_usage_line(2, "non-overlapping scopes may reuse stack.");
			print_usage_line(2, "Requires '-o:size' or above. No effect with '-sanitize:address' on LLVM < 21.");
			print_usage_line(2, "Warning: this applies to every package in the build; using the address");
			print_usage_line(2, "of a local after the local's declaring scope ended can miscompile.");
		}

		if (print_flag("-linker:<string>")) {
			print_usage_line(2, "Specify the linker to use.");
			print_usage_line(2, "Choices:");
			for (i32 i = 0; i < Linker_COUNT; i++) {
				#if !defined(GB_SYSTEM_WINDOWS)
				if (linker_choices[i] == "msvc") continue;
				#endif
				print_usage_line(3, "%.*s", LIT(linker_choices[i]));
			}
		}

		if (print_flag("-lto:<string>")) {
			print_usage_line(2, "States that the project is to be build with link-time optimizations.");
			print_usage_line(2, "This also enables '-use-separate-modules' (if not already set) and `-linker:lld");
			print_usage_line(2, "Choices:");
			print_usage_line(3, "thin       (one module per package)");
			print_usage_line(3, "thin-files (one module file)");
		}
	}

	if (check) {
		if (print_flag("-max-error-count:<integer>")) {
			print_usage_line(2, "Sets the maximum number of errors that can be displayed before the compiler terminates.");
			print_usage_line(2, "Must be an integer >0.");
			print_usage_line(2, "If not set, the default max error count is %d.", DEFAULT_MAX_ERROR_COLLECTOR_COUNT);
		}

		if (print_flag("-did-you-mean-limit:<integer>")) {
			print_usage_line(2, "Sets the maximum number of suggestions the compiler provides.");
			print_usage_line(2, "Must be an integer >0.");
			print_usage_line(2, "If not set, the default limit is %d.", DEFAULT_DID_YOU_MEAN_LIMIT);
		}
	}

	if (run_or_build) {
		if (print_flag("-microarch:<string>")) {
			print_usage_line(2, "Specifies the specific micro-architecture for the build in a string.");
			print_usage_line(2, "Examples:");
				print_usage_line(3, "-microarch:sandybridge");
				print_usage_line(3, "-microarch:native");
				print_usage_line(3, "-microarch:\"?\" for a list");
		}
	}

	if (check) {
		if (print_flag("-min-link-libs")) {
			print_usage_line(2, "If set, the number of linked libraries will be minimized to prevent duplications.");
			print_usage_line(2, "This is useful for so called \"dumb\" linkers compared to \"smart\" linkers.");
		}
	}

	if (check || bundle) {
		if (print_flag("-minimum-os-version:<string>")) {
			print_usage_line(2, "Sets the minimum OS version targeted by the application, and so ODIN_MINIMUM_OS_VERSION.");
			print_usage_line(2, "Default: 11.0.0 for macOS, 17.4.0 for iOS, and 34 for Android (29 is the lowest).");
			print_usage_line(2, "Only used when target is Darwin or subtarget is Android, if given, linking mismatched versions will emit a warning.");
		}

		if (print_flag("-minimum-glibc-version:<major>.<minor>")) {
			print_usage_line(2, "Sets the oldest glibc a Linux build runs on, and so ODIN_MINIMUM_GLIBC_VERSION (2.17 is 21700).");
			print_usage_line(2, "Default: the build host's glibc. The lowest is 2.17 (2.27 on riscv64).");
			print_usage_line(2, "glibc references are pinned to versions at or below it, and an executable starts through Odin's own _start.");
			print_usage_line(2, "A binding that needs a newer glibc is an error, and so is an output that needs one after linking.");
			print_usage_line(2, "A shared library linked by path that needs one is a warning: it ships as its vendor built it.");
		}
	}

	if (run_or_build) {
		if (print_flag("-no-bounds-check")) {
			print_usage_line(2, "Disables bounds checking program wide.");
		}

		if (print_flag("-webkit-switch-workaround")) {
			print_usage_line(2, "Constrains 'typeid' values to 63 bits to avoid an OMG JIT crash in WebKit when running WASM builds.");
			print_usage_line(2, "Only needed for 'js_wasm32'/'js_wasm64p32' targets run in Safari/WebKit. See: https://github.com/odin-lang/Odin/issues/6810");
		}

		if (print_flag("-no-crt")) {
			print_usage_line(2, "Disables automatic linking with the C Run Time.");
		}

		if (print_flag("-chain-loader")) {
			print_usage_line(2, "Linux amd64 and arm64 executables only. Links the executable without a dynamic loader (no PT_INTERP).");
			print_usage_line(2, "At startup it maps the system's own loader, glibc's or musl's, and enters it as the kernel would.");
			print_usage_line(2, "It then binds its references to shared libraries: on glibc to the versions it was linked against, on musl by name.");
			print_usage_line(2, "Combine it with -minimum-glibc-version to run on a glibc older than the build machine's.");
		}
	}

	if (check && command != "test") {
		if (print_flag("-no-entry-point")) {
			print_usage_line(2, "Removes default requirement of an entry point (e.g. main procedure).");
		}
	}

	if (check) {
		if (print_flag("-no-atomic-analysis")) {
			print_usage_line(2, "Disables the analysis of atomic memory orderings, except in files with '#+analysis atomic'.");
			print_usage_line(2, "It warns where what is written with release ordering is only loaded with relaxed ordering, or the reverse.");
			print_usage_line(2, "Cannot be used with -vet-atomic-access.");
		}

		if (print_flag("-no-escape-analysis")) {
			print_usage_line(2, "Disables the escape analysis of stack memory, except in files with '#+analysis escape'.");
			print_usage_line(2, "Where it is disabled, by this or by '#+analysis !escape', only returning the address of a local or similar is an error.");
			print_usage_line(2, "Cannot be used with -vet-nil-deref or -vet-uninitialized.");
		}
	}

	if (run_or_build) {
		if (print_flag("-no-rpath")) {
			print_usage_line(2, "Disables automatic addition of an rpath linked to the executable directory.");
		}

		if (print_flag("-no-thread-local")) {
			print_usage_line(2, "Ignores @thread_local attribute, effectively treating the program as if it is single-threaded.");
		}

		if (print_flag("-no-threaded-checker")) {
			print_usage_line(2, "Disables multithreading in the semantic checker stage.");
		}

		if (print_flag("-no-type-assert")) {
			print_usage_line(2, "Disables type assertion checking program wide.");
		}
	}

	if (run_or_build) {
		if (print_flag("-o:<string>")) {
			print_usage_line(2, "Sets the optimization mode for compilation.");
			print_usage_line(2, "Available options:");
				print_usage_line(3, "-o:none");
				print_usage_line(3, "-o:minimal");
				print_usage_line(3, "-o:size");
				print_usage_line(3, "-o:speed");
				print_usage_line(3, "-o:aggressive (use this with caution)");
			print_usage_line(2, "The default is -o:minimal. If -debug is set, the default is -o:none.");
		}


		if (print_flag("-source-code-locations:<string>")) {
			print_usage_line(2, "Processes the file and procedure strings, and line and column numbers, stored with a 'runtime.Source_Code_Location' value.");
			print_usage_line(2, "Available options:");
				print_usage_line(3, "-source-code-locations:normal");
				print_usage_line(3, "-source-code-locations:obfuscated");
				print_usage_line(3, "-source-code-locations:filename");
				print_usage_line(3, "-source-code-locations:none");
			print_usage_line(2, "The default is -source-code-locations:normal.");
		}


		if (print_flag("-out:<filepath>")) {
			print_usage_line(2, "Sets the file name of the outputted executable.");
			print_usage_line(2, "Example: -out:foo.exe");
		}
	}

	if (check) {
		if (print_flag("-overlay:<filename>")) {
			print_usage_line(2, "Reads some files from elsewhere instead, as for an editor's unsaved files.");
			print_usage_line(2, "The file holds JSON in the form Go's -overlay takes: {\"Replace\": {\"<path>\": \"<replacement path>\", ...}}");
			print_usage_line(2, "An empty replacement path treats the file as deleted.");
			print_usage_line(2, "Example: -overlay:overlay.json");
		}
	}

	if (doc) {
		if (print_flag("-out:<filepath>")) {
			print_usage_line(2, "Sets the base name of the resulting .odin-doc file.");
			print_usage_line(2, "The extension can be optionally included; the resulting file will always have an extension of '.odin-doc'.");
			print_usage_line(2, "Example: -out:foo");
		}
	}

	if (check) {
		if (print_flag("-path-prefix-map:<old>=<new>")) {
			print_usage_line(2, "Replaces the directory <old> with <new> at the start of the paths stored in the output:");
			print_usage_line(2, "#file, #directory, source code locations, debug info and ODIN_ROOT.");
			print_usage_line(2, "May be given more than once; the last one that matches a path wins.");
			print_usage_line(2, "Example: -path-prefix-map:C:/work/project=.");
		}
	}

	if (run_or_build) {
		if (print_flag("-pdb-name:<filepath>")) {
			print_usage_line(2, "[Windows only]");
			print_usage_line(2, "Defines the generated PDB name when -debug is enabled.");
			print_usage_line(2, "Example: -pdb-name:different.pdb");
		}
	}

	if (build) {
		if (print_flag("-print-linker-flags")) {
			print_usage_line(2, "Prints all of the flags/arguments that will be passed to the linker.");
			print_usage_line(2, "Keeps the files they name: the objects next to the output, and the others in the temporary directory it reports.");
		}
	}

	if (run_or_build) {
		if (print_flag("-reloc-mode:<string>")) {
			print_usage_line(2, "Specifies the reloc mode.");
			print_usage_line(2, "Available options:");
				print_usage_line(3, "-reloc-mode:default");
				print_usage_line(3, "-reloc-mode:static");
				print_usage_line(3, "-reloc-mode:pic");
				print_usage_line(3, "-reloc-mode:dynamic-no-pic");
		}

		if (print_flag("-stack-protector:<string>")) {
			print_usage_line(2, "Specifies the stack protector.");
			print_usage_line(2, "Available options:");
				print_usage_line(3, "-stack-protector:none");
				print_usage_line(3, "-stack-protector:base");
				print_usage_line(3, "-stack-protector:all");
				print_usage_line(3, "-stack-protector:strong");
		}

		if (print_flag("-resource:<filepath>")) {
			print_usage_line(2, "[Windows only]");
			print_usage_line(2, "Defines the resource file for the executable.");
			print_usage_line(2, "Example: -resource:path/to/file.rc");
			print_usage_line(2, "or:      -resource:path/to/file.res for a precompiled one.");
		}

		if (print_flag("-sanitize:<string>")) {
			print_usage_line(2, "Enables sanitization analysis.");
			print_usage_line(2, "Available options:");
				print_usage_line(3, "-sanitize:address");
				print_usage_line(3, "-sanitize:memory");
				print_usage_line(3, "-sanitize:thread");
		}
	}

	if (doc) {
		if (print_flag("-short")) {
			print_usage_line(2, "Shows shortened documentation for the packages.");
		}
		if (print_flag("-in-source-order")) {
			print_usage_line(2, "Shows documentation for the packages in source order within each file.");
		}
	}

	if (check) {
		if (print_flag("-show-defineables")) {
			print_usage_line(2, "Shows an overview of all the #config/#defined usages in the project.");
		}

		if (print_flag("-ignore-unused-defineables")) {
			print_usage_line(2, "Silence warning/error if a -define doesn't have at least one #config/#defined usage.");
		}

		if (print_flag("-show-system-calls")) {
			print_usage_line(2, "Prints the whole command and arguments for calls to external tools like linker and assembler.");
		}

		if (print_flag("-show-import-graph")) {
			print_usage_line(2, "Shows dot graph text format of the import graph of a project.");
		}

		if (print_flag("-show-timings")) {
			print_usage_line(2, "Shows basic overview of the timings of different stages within the compiler in milliseconds.");
		}

		if (print_flag("-show-more-timings")) {
			print_usage_line(2, "Shows an advanced overview of the timings of different stages within the compiler in milliseconds.");
		}
	}

	if (check_only) {
		if (print_flag("-workspace")) {
			print_usage_line(2, "Type checks several packages together, given before the flags, as editors and other tools need.");
			print_usage_line(2, "The packages may be of different programs, so names and link names may repeat across them.");
			print_usage_line(2, "They all share one target and set of defines.");
			print_usage_line(2, "Example: odin check game tools -workspace");
		}
		if (print_flag("-show-unused")) {
			print_usage_line(2, "Shows unused package declarations within the current project.");
		}
		if (print_flag("-show-unused-with-location")) {
			print_usage_line(2, "Shows unused package declarations within the current project with the declarations source location.");
		}
	}

	if (check) {
		if (print_flag("-strict-style")) {
			print_usage_line(2, "This enforces parts of same style as the Odin compiler, prefer '-vet-style -vet-semicolon' if you do not want to match it exactly.");
			print_usage_line(2, "");
			print_usage_line(2, "Errs on unneeded tokens, such as unneeded semicolons.");
			print_usage_line(2, "Errs on missing trailing commas followed by a newline.");
			print_usage_line(2, "Errs on deprecated syntax.");
			print_usage_line(2, "Errs when the attached-brace style is not adhered to (also known as 1TBS).");
			print_usage_line(2, "Errs when 'case' labels are not in the same column as the associated 'switch' token.");
		}
		if (print_flag("-strict-style-packages:<comma-separated-strings>")) {
			print_usage_line(2, "Sets which packages by name will be checked against with '-strict-style'.");
			print_usage_line(2, "Files with specific +vet tags will not be ignored if they are not in the packages set.");
		}
	}

	if (run_or_build) {
		if (print_flag("-strict-target-features")) {
			print_usage_line(2, "Makes @(enable_target_features=\"...\") behave the same way as @(require_target_features=\"...\").");
			print_usage_line(2, "This enforces that all generated code uses features supported by the combination of -target, -microarch, and -target-features.");
		}

		if (print_flag("-subsystem:<option>")) {
			print_usage_line(2, "[Windows only]");
			print_usage_line(2, "Defines the subsystem for the application.");
			print_usage_line(2, "Available options:");
				print_usage_line(3, "-subsystem:console");
				print_usage_line(3, "-subsystem:windows");
		}
	}

	if (build) {
		if (print_flag("-subtarget:<subtarget>")) {
			print_usage_line(2, "[Darwin, Linux and Freestanding ARM32 only]");
			print_usage_line(2, "Available subtargets:");
			String prefix = str_lit("-subtarget:");
			for (u32 i = 1; i < Subtarget_COUNT; i++) {
				String name   = subtarget_strings[i];
				String help_string = concatenate_strings(temporary_allocator(), prefix, name);
				print_usage_line(3, (const char *)help_string.text);
			}
		}
	}

#if !defined(GB_SYSTEM_WINDOWS)
	if (run_or_build) {
		if (print_flag("-windows-sdk-root:<string>")) {
			print_usage_line(2, "Path to the root directory of the Windows SDK for cross-linking.");
			print_usage_line(2, "Requires '-linker:lld' flag and 'lld-link' installation.");
			print_usage_line(2, "Example: -windows-sdk-root:~/windows-sdk");
		}
	}
#endif

	if (run_or_build) {
		if (print_flag("-target-features:<string>")) {
			print_usage_line(2, "Specifies CPU features to enable on top of the enabled features implied by -microarch.");
			print_usage_line(2, "Examples:");
				print_usage_line(3, "-target-features:atomics");
				print_usage_line(3, "-target-features:\"sse2,aes\"");
				print_usage_line(3, "-target-features:\"?\" for a list");
		}
	}

	if (check) {
		if (print_flag("-target:<string>")) {
			print_usage_line(2, "Sets the target for the executable to be built in.");
			print_usage_line(2, "Examples:");
				print_usage_line(3, "-target:linux_amd64");
				print_usage_line(3, "-target:windows_amd64");
				print_usage_line(3, "-target:\"?\" for a list");
		}

		if (print_flag("-terse-errors")) {
			print_usage_line(2, "Prints a terse error message without showing the code on that line and the location in that line.");
		}

		if (print_flag("-thread-count:<integer>")) {
			print_usage_line(2, "Overrides the number of threads the compiler will use to compile with.");
			print_usage_line(2, "Example: -thread-count:2");
		}
	}

	if (run_or_build) {
		if (print_flag("-use-separate-modules")) {
			print_usage_line(2, "The backend generates multiple build units which are then linked together.");
			print_usage_line(2, "This is the default behaviour for '-o:none' and '-o:minimal' builds.");
			print_usage_line(2, "Normally, a single build unit is generated for a standard project for '-o:speed' or '-o:size'.");
		}
		if (print_flag("-use-single-module")) {
			print_usage_line(2, "The backend generates only a single build unit.");
			print_usage_line(2, "This is the default behaviour for '-o:speed' or '-o:size'.");
		}

	}


	if (check) {
		if (print_flag("-vet")) {
			print_usage_line(2, "Does extra checks on the code.");
			print_usage_line(2, "Extra checks include:");
				print_usage_line(3, "-vet-cast");
				print_usage_line(3, "-vet-shadowing");
				print_usage_line(3, "-vet-unused-imports");
				print_usage_line(3, "-vet-unused-variables");
				print_usage_line(3, "-vet-using-stmt");
				print_usage_line(3, "-vet-when-shadowing");
		}

		if (print_flag("-vet-atomic-access")) {
			print_usage_line(2, "Errs on a plain read of a variable or field which is accessed atomically elsewhere, except in procedures which take a lock.");
		}

		if (print_flag("-vet-cast")) {
			print_usage_line(2, "Errs on casting a value to its own type or using `transmute` rather than `cast`.");
		}

		if (print_flag("-vet-nil-deref")) {
			print_usage_line(2, "Errs on dereferencing a pointer, or calling a procedure value, which is nil on every path reaching it.");
			print_usage_line(2, "A pointer made through an explicit conversion to 'rawptr' or 'uintptr', or a 'transmute', is never assumed to be nil.");
		}

		if (print_flag("-vet-packages:<comma-separated-strings>")) {
			print_usage_line(2, "Sets which packages by name will be vetted.");
			print_usage_line(2, "Files with specific +vet tags will not be ignored if they are not in the packages set.");
		}

		if (print_flag("-vet-semicolon")) {
			print_usage_line(2, "Errs on unneeded semicolons.");
		}


		if (print_flag("-vet-shadowing")) {
			print_usage_line(2, "Checks for variable shadowing within procedures.");
		}

		if (print_flag("-vet-style")) {
			print_usage_line(2, "Errs on missing trailing commas followed by a newline.");
			print_usage_line(2, "Errs on deprecated syntax.");
			print_usage_line(2, "Does not err on unneeded tokens (unlike -strict-style).");
		}


		if (print_flag("-vet-tabs")) {
			print_usage_line(2, "Errs when the use of tabs has not been used for indentation.");
		}


		if (print_flag("-vet-unused")) {
			print_usage_line(2, "Checks for unused declarations (variables and imports).");
		}

		if (print_flag("-vet-unused-imports")) {
			print_usage_line(2, "Checks for unused import declarations.");
		}

		if (print_flag("-vet-unused-procedures")) {
			print_usage_line(2, "Checks for unused procedures.");
			print_usage_line(2, "Must be used with -vet-packages or specified on a per file with +vet tags.");
		}

		if (print_flag("-vet-unused-variables")) {
			print_usage_line(2, "Checks for unused variable declarations.");
		}


		if (print_flag("-vet-uninitialized")) {
			print_usage_line(2, "Errs on reading a variable declared with '---', or a part of it, before anything is stored in it on every path reaching it.");
			print_usage_line(2, "Taking its address, e.g. to pass it to a procedure which fills it in, counts as storing into it.");
		}

		if (print_flag("-vet-using-param")) {
			print_usage_line(2, "Checks for the use of 'using' on procedure parameters.");
			print_usage_line(2, "'using' is considered bad practice outside of immediate refactoring.");
		}

		if (print_flag("-vet-using-stmt")) {
			print_usage_line(2, "Checks for the use of 'using' as a statement.");
			print_usage_line(2, "'using' is considered bad practice outside of immediate refactoring.");
		}

		if (print_flag("-vet-when-shadowing")) {
			print_usage_line(2, "Checks for declarations within a global 'when' that shadow a builtin or package-level name.");
		}
	}

	if (check) {
		if (print_flag("-warnings-as-errors")) {
			print_usage_line(2, "Treats warning messages as error messages.");
		}
	}

	if (bundle) {
		if (print_flag("-out:<filepath>")) {
			print_usage_line(2, "Sets the file name of the .apk or .aab.");
			print_usage_line(2, "The default is the directory's name with .apk.");
			print_usage_line(2, "Example: -out:game.aab");
		}

		print_usage_line(0, "");
		print_usage_line(1, "Android-specific flags");
		print_usage_line(0, "");
		if (print_flag("-android-keystore:<string>")) {
			print_usage_line(2, "Specifies the keystore file to use to sign the apk or aab.");
			print_usage_line(2, "The default is the debug keystore, ~/.android/debug.keystore.");
		}

		if (print_flag("-android-keystore-alias:<string>")) {
			print_usage_line(2, "Specifies the key alias to use when signing the apk or aab");
			print_usage_line(2, "Can be omitted for an apk if the keystore only contains one key");
		}

		if (print_flag("-android-keystore-password:<string>")) {
			print_usage_line(2, "Sets the password to use to unlock the keystore");
			print_usage_line(2, "If this is omitted, the terminal will prompt you to provide it.");
		}
	}

	if (!help_resolved) {
		usage(arg0);
		print_usage_line(0, "");
		if (command == "help") {
			print_usage_line(0, "'%.*s' is not a recognized flag.", LIT(optional_flag));
		} else {
			print_usage_line(0, "'%.*s' is not a recognized command.", LIT(command));
		}
		return 1;
	}

	print_usage_line(0, "");

	return 0;
}

gb_internal void print_show_unused(Checker *c) {
	CheckerInfo *info = &c->info;

	auto unused = array_make<Entity *>(permanent_allocator(), 0, info->entities.count);
	for (Entity *e : info->entities) {
		if (e == nullptr) {
			continue;
		}
		if (e->pkg == nullptr || e->pkg->scope == nullptr) {
			continue;
		}
		if (e->pkg->scope->flags & ScopeFlag_Builtin) {
			continue;
		}
		switch (e->kind) {
		case Entity_Invalid:
		case Entity_Builtin:
		case Entity_Nil:
		case Entity_Label:
			continue;
		case Entity_Constant:
		case Entity_Variable:
		case Entity_TypeName:
		case Entity_Procedure:
		case Entity_ProcGroup:
		case Entity_ImportName:
		case Entity_LibraryName:
		case Entity_AsmTemplate:
			// Fine
			break;
		}
		if ((e->scope->flags & (ScopeFlag_Pkg|ScopeFlag_File)) == 0) {
			continue;
		}
		if (e->token.string.len == 0) {
			continue;
		}
		if (e->token.string == "_") {
			continue;
		}

		if (e->min_dep_count.load(std::memory_order_relaxed) > 0) {
			continue;
		}
		array_add(&unused, e);
	}

	array_sort(unused, cmp_entities_for_printing);

	print_usage_line(0, "Unused Package Declarations");

	AstPackage *curr_pkg = nullptr;
	EntityKind curr_entity_kind = Entity_Invalid;
	for (Entity *e : unused) {
		if (curr_pkg != e->pkg) {
			curr_pkg = e->pkg;
			curr_entity_kind = Entity_Invalid;
			print_usage_line(0, "");
			print_usage_line(0, "package %.*s", LIT(curr_pkg->name));
		}
		if (curr_entity_kind != e->kind) {
			curr_entity_kind = e->kind;
			print_usage_line(1, "%s", print_entity_names[e->kind]);
		}
		if (build_context.show_unused_with_location) {
			TokenPos pos = e->token.pos;
			print_usage_line(2, "%s %.*s", token_pos_to_string(pos), LIT(e->token.string));
		} else {
			print_usage_line(2, "%.*s", LIT(e->token.string));
		}
	}
	print_usage_line(0, "");
}

gb_internal bool check_env(void) {
	TIME_SECTION("init check env");

	gbAllocator a = heap_allocator();
	char const *odin_root = gb_get_env("ODIN_ROOT", a);
	defer (gb_free(a, cast(void *)odin_root));
	if (odin_root) {
		String path = path_spelled(a, make_string_c(odin_root));
		defer (gb_free(a, path.text));
		FileId id = {};
		if (path.len == 0 || !path_file_id(path, &id)) {
			gb_printf_err("Invalid ODIN_ROOT, directory does not exist, got %s\n", odin_root);
			return false;
		}
		if (!path_is_directory(path)) {
			gb_printf_err("Invalid ODIN_ROOT, expected a directory, got %s\n", odin_root);
			return false;
		}
	}
	if (odin_root_dir().len == 0) {
		gb_printf_err("Cannot find the Odin root directory; set ODIN_ROOT\n");
		return false;
	}
	return true;
}

struct StripSemicolonFile {
	String old_fullpath;
	String old_fullpath_backup;
	String new_fullpath;
	AstFile *file;
	i64 written;
};

gb_internal gbFileError write_file_with_stripped_tokens(gbFile *f, AstFile *file, i64 *written_) {
	i64 written = 0;
	gbFileError err = gbFileError_None;
	u8 const *file_data = file->tokenizer.start;
	i32 prev_offset = 0;
	i32 const end_offset = cast(i32)(file->tokenizer.end - file->tokenizer.start);
	for (Token const &token : file->token_edits) {
		if (token.flags & (TokenFlag_Remove|TokenFlag_Replace)) {
			i32 offset = token.pos.offset;
			i32 to_write = offset-prev_offset;
			if (!gb_file_write(f, file_data+prev_offset, to_write)) {
				return gbFileError_Invalid;
			}
			written += to_write;
			prev_offset = token_pos_end(token).offset;
		}
		if (token.flags & TokenFlag_Replace) {
			if (token.kind == Token_Ellipsis) {
				if (!gb_file_write(f, "..=", 3)) {
					return gbFileError_Invalid;
				}
				written += 3;
			} else {
				return gbFileError_Invalid;
			}
		}
	}
	if (end_offset > prev_offset) {
		i32 to_write = end_offset-prev_offset;
		if (!gb_file_write(f, file_data+prev_offset, end_offset-prev_offset)) {
			return gbFileError_Invalid;
		}
		written += to_write;
	}

	if (written_) *written_ = written;
	return err;
}

gb_internal int strip_semicolons(Parser *parser) {
	isize file_count = 0;
	for (AstPackage *pkg : parser->packages) {
		file_count += pkg->files.count;
	}

	auto generated_files = array_make<StripSemicolonFile>(permanent_allocator(), 0, file_count);

	for (AstPackage *pkg : parser->packages) {
		for (AstFile *file : pkg->files) {
			if (file->token_edits.count == 0) {
				continue;
			}

			String old_fullpath = copy_string(permanent_allocator(), file->fullpath);

			// assumes .odin extension
			String fullpath_base = substring(old_fullpath, 0, old_fullpath.len-5);

			String old_fullpath_backup = concatenate_strings(permanent_allocator(), fullpath_base, str_lit("~backup.odin-temp"));
			String new_fullpath = concatenate_strings(permanent_allocator(), fullpath_base, str_lit("~temp.odin-temp"));

			array_add(&generated_files, StripSemicolonFile{old_fullpath, old_fullpath_backup, new_fullpath, file});
		}
	}

	gb_printf_err("File count to be stripped of unneeded tokens: %td\n", generated_files.count);


	isize generated_count = 0;
	bool failed = false;

	for (StripSemicolonFile &file : generated_files) {
		char const *filename = cast(char const *)file.new_fullpath.text;
		gbFileError err = gbFileError_None;
		defer (if (err != gbFileError_None) {
			failed = true;
		});

		gbFile f = {};
		err = gb_file_create(&f, filename);
		if (err) {
			break;
		}
		defer (err = gb_file_close(&f));
		generated_count += 1;

		i64 written = 0;
		defer (err = gb_file_truncate(&f, written));

		debugf("Write file with stripped tokens: %s\n", filename);
		err = write_file_with_stripped_tokens(&f, file.file, &written);
		if (err) {
			break;
		}
		file.written = written;
	}

	if (failed) {
		for (isize i = 0; i < generated_count; i++) {
			auto *file = &generated_files[i];
			char const *filename = nullptr;
			filename = cast(char const *)file->new_fullpath.text;
			GB_ASSERT_MSG(gb_file_remove(filename), "unable to delete file %s", filename);
		}
		return 1;
	}

	isize overwritten_files = 0;

	for (StripSemicolonFile const &file : generated_files) {
		char const *old_fullpath = cast(char const *)file.old_fullpath.text;
		char const *old_fullpath_backup = cast(char const *)file.old_fullpath_backup.text;
		char const *new_fullpath = cast(char const *)file.new_fullpath.text;

		debugf("Copy '%s' to '%s'\n", old_fullpath, old_fullpath_backup);
		if (!gb_file_copy(old_fullpath, old_fullpath_backup, false)) {
			gb_printf_err("failed to copy '%s' to '%s'\n", old_fullpath, old_fullpath_backup);
			failed = true;
			break;
		}

		debugf("Copy '%s' to '%s'\n", new_fullpath, old_fullpath);

		if (!gb_file_copy(new_fullpath, old_fullpath, false)) {
			gb_printf_err("failed to copy '%s' to '%s'\n", old_fullpath, new_fullpath);
			debugf("Copy '%s' to '%s'\n", old_fullpath_backup, old_fullpath);
			if (!gb_file_copy(old_fullpath_backup, old_fullpath, false)) {
				gb_printf_err("failed to restore '%s' from '%s'\n", old_fullpath, old_fullpath_backup);
			}
			failed = true;
			break;
		}

		debugf("Remove '%s'\n", old_fullpath_backup);
		if (!gb_file_remove(old_fullpath_backup)) {
			gb_printf_err("failed to remove '%s'\n", old_fullpath_backup);
		}

		overwritten_files++;
	}

	if (!build_context.keep_temp_files) {
		for_array(i, generated_files) {
			auto *file = &generated_files[i];
			char const *filename = nullptr;
			filename = cast(char const *)file->new_fullpath.text;

			debugf("Remove '%s'\n", filename);
			GB_ASSERT_MSG(gb_file_remove(filename), "unable to delete file %s", filename);

			filename = cast(char const *)file->old_fullpath_backup.text;
			debugf("Remove '%s'\n", filename);
			if (gb_file_exists(filename) && !gb_file_remove(filename)) {
				if (i < overwritten_files) {
					gb_printf_err("unable to delete file %s", filename);
					failed = true;
				}
			}
		}
	}

	gb_printf_err("Files stripped of unneeded token: %td\n", generated_files.count);


	return cast(int)failed;
}

gb_internal void setup_bedrock_mode(void) {
	if (!build_context.bedrock) {
		return;
	}

	bool seen_core = false;
	bool seen_vendor = false;
	for (isize i = 0; i < library_collections.count; /**/) {
		if (!seen_core && library_collections[i].name == "core") {
			array_ordered_remove(&library_collections, i);
			seen_core = true;
			continue;
		}

		if (!seen_vendor && library_collections[i].name == "vendor") {
			array_ordered_remove(&library_collections, i);
			seen_vendor = true;
			continue;
		}

		i += 1;
	}

	build_context.ODIN_DEFAULT_TO_NIL_ALLOCATOR = true;
}

gb_internal void init_terminal(void) {
	TIME_SECTION("init terminal");
	build_context.has_ansi_terminal_colours = false;

	gbAllocator a = heap_allocator();

	char const *no_color = gb_get_env("NO_COLOR", a);
	defer (gb_free(a, cast(void *)no_color));
	if (no_color != nullptr) {
		return;
	}

	char const *force_color = gb_get_env("FORCE_COLOR", a);
	defer (gb_free(a, cast(void *)force_color));
	if (force_color != nullptr) {
		build_context.has_ansi_terminal_colours = true;
		return;
	}

#if defined(GB_SYSTEM_WINDOWS)
	HANDLE hnd = GetStdHandle(STD_ERROR_HANDLE);
	DWORD mode = 0;
	if (GetConsoleMode(hnd, &mode)) {
		enum {FLAG_ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004};
		if (SetConsoleMode(hnd, mode|FLAG_ENABLE_VIRTUAL_TERMINAL_PROCESSING)) {
			build_context.has_ansi_terminal_colours = true;
		}
	}
#elif defined(GB_SYSTEM_OSX) || defined(GB_SYSTEM_UNIX)
	char const *term_ = gb_get_env("TERM", a);
	defer (gb_free(a, cast(void *)term_));
	String term = make_string_c(term_);
	if (!str_eq(term, str_lit("dumb")) && isatty(STDERR_FILENO)) {
		build_context.has_ansi_terminal_colours = true;
	}
#endif

	if (!build_context.has_ansi_terminal_colours) {
		char const *odin_terminal_ = gb_get_env("ODIN_TERMINAL", a);
		defer (gb_free(a, cast(void *)odin_terminal_));
		String odin_terminal = make_string_c(odin_terminal_);
		if (str_eq_ignore_case(odin_terminal, str_lit("ansi"))) {
			build_context.has_ansi_terminal_colours = true;
		}
	}
}

gb_internal bool load_overlays(String overlay_file) {
	gbFileContents fc = gb_file_read_contents(permanent_allocator(), true, alloc_cstring(temporary_allocator(), overlay_file));
	if (fc.data == nullptr) {
		error(TokenPos{}, "Unable to read the overlay file '%.*s'", LIT(overlay_file));
		return false;
	}

	JsonValue *root = nullptr;
	JsonError json_err = {};
	if (!json_parse(permanent_allocator(), make_string(cast(u8 *)fc.data, fc.size), &root, &json_err)) {
		error(TokenPos{}, "%.*s(%d:%d) %s", LIT(overlay_file), json_err.line, json_err.column, json_err.message);
		return false;
	}

	JsonValue *replace = nullptr;
	if (root->kind == Json_Object) {
		for_array(i, root->object) {
			if (root->object[i].key == "Replace") {
				replace = root->object[i].value;
			}
		}
	}
	if (replace == nullptr || replace->kind != Json_Object) {
		error(TokenPos{}, "%.*s: expected an object with a \"Replace\" object", LIT(overlay_file));
		return false;
	}

	array_init(&global_overlays, heap_allocator(), 0, replace->object.count);
	for_array(i, replace->object) {
		JsonObjectEntry const &entry = replace->object[i];
		if (entry.value->kind != Json_String) {
			error(TokenPos{}, "%.*s: expected the replacement for '%.*s' to be a string", LIT(overlay_file), LIT(entry.key));
			return false;
		}
		OverlayEntry e = {};
		e.path = path_spelled(permanent_allocator(), entry.key);
		if (entry.value->string.len != 0) {
			e.replacement = path_spelled(permanent_allocator(), entry.value->string);
		}
		array_add(&global_overlays, e);
	}
	return true;
}

int main(int arg_count, char const **arg_ptr) {
	if (arg_count < 2) {
		usage(make_string_c(arg_ptr[0]));
		return 1;
	}
	virtual_memory_init();

	timings_init(&global_timings, str_lit("Total Time"), 2048);
	defer (timings_destroy(&global_timings));

	MAIN_TIME_SECTION("initialization");
	// NOTE(Jeroen): Set codepage to UTF-8 (Windows only) and restore on exit.
	//               Keep in mind this is for the compiler's own output only.
	//               Like error messages on lines containing unicode.
	//               Child processes will inherit the default codepage,
	//               and so must do their own codepage management if they want.
	set_utf8_codepage();
	defer (restore_old_codepage());

	init_string_interner();
	init_global_error_collector();
	init_keyword_hash_table();
	init_terminal();

	if (!check_env()) {
		return 1;
	}

	TIME_SECTION("init default library collections");
	array_init(&library_collections, heap_allocator());
	// NOTE(bill): 'core' cannot be (re)defined by the user

	auto const &add_collection = [](String const &name) {
		bool ok = false;
		add_library_collection(name, get_fullpath_relative(heap_allocator(), odin_root_dir(), name, &ok));
		if (!ok) {
			compiler_error("Cannot find the library collection '%.*s'. Is the ODIN_ROOT set up correctly?", LIT(name));
		}
	};

	add_collection(str_lit("base"));
	add_collection(str_lit("core"));

	TIME_SECTION("init args");
	map_init(&build_context.defined_values);
	build_context.extra_packages.allocator = heap_allocator();
	build_context.sandbox_roots.allocator  = heap_allocator();
	build_context.export_semantics_for.allocator = heap_allocator();

	init_build_context_error_pos_style();

	isize double_dash_pos = -1;
	wchar_t *after_double_dash_raw = nullptr;
	Array<String> args = setup_args(arg_count, arg_ptr, &double_dash_pos, &after_double_dash_raw);
#if !defined(GB_SYSTEM_WINDOWS)
	Array<String> run_args = array_make<String>(heap_allocator(), 0, arg_count);
	defer (array_free(&run_args));
#endif

	String command = args[1];
	String init_filename = {};
	isize  last_non_run_arg = args.count;

	for_array(i, args) {
		if (args[i] == "--") {
#if defined(GB_SYSTEM_WINDOWS)
			GB_ASSERT(double_dash_pos == i);
#endif
			double_dash_pos = i;
			break;
		}

		if (args[i] == "-help" || args[i] == "--help") {
			build_context.show_help = true;
			return print_show_help(args[0], command);
		}
	}

	if (args.count > 2) {
		// NOTE(bill): Allow for both `odin command path -flags` and `odin command -flags path`
		// To do this, if the first argument after the command and last argument is NOT a flag,
		// then put that last parameter first
		isize end_arg = (double_dash_pos >= 0 ? double_dash_pos : args.count) - 1;
		if (args[1] == "bundle" && end_arg > 3) {
			if (string_starts_with(args[3], str_lit("-")) &&
			    !string_starts_with(args[end_arg], str_lit("-"))) {
				String possible_path = args[end_arg];
				array_ordered_remove(&args, end_arg);
				array_inject_at(&args, 3, possible_path);
			}
		} else if (end_arg > 2) {
			if (string_starts_with(args[2], str_lit("-")) &&
			    !string_starts_with(args[end_arg], str_lit("-"))) {
				String possible_path = args[end_arg];
				array_ordered_remove(&args, end_arg);
				array_inject_at(&args, 2, possible_path);
			}
		}
	}

	bool run_output = false;
	if (command == "run" || command == "test") {
		if (args.count < 3) {
			usage(args[0]);
			return 1;
		}
		build_context.command_kind = Command_run;
		if (command == "test") {
			build_context.command_kind = Command_test;
		}

		if (double_dash_pos != -1) {
			last_non_run_arg = double_dash_pos;

			if (double_dash_pos == 2) {
				// missing src path on argv[2], invocation: odin [run|test] --
				usage(args[0]);
				return 1;
			}

#if !defined(GB_SYSTEM_WINDOWS)
			for(isize i = double_dash_pos+1; i < args.count; ++i) {
				array_add(&run_args, args[i]);
			}
#endif
		}
		args = array_slice(args, 0, last_non_run_arg);

		init_filename = args[2];
		run_output = true;

	} else if (command == "build") {
		if (args.count < 3) {
			usage(args[0]);
			return 1;
		}
		build_context.command_kind = Command_build;
		init_filename = args[2];
	} else if (command == "check") {
		if (args.count < 3) {
			usage(args[0]);
			return 1;
		}
		build_context.command_kind = Command_check;
		build_context.no_output_files = true;
		init_filename = args[2];
	} else if (command == "strip-semicolon") {
		if (args.count < 3) {
			usage(args[0]);
			return 1;
		}
		build_context.command_kind = Command_strip_semicolon;
		build_context.no_output_files = true;
		init_filename = args[2];
	} else if (command == "doc") {
		if (args.count < 3) {
			usage(args[0]);
			return 1;
		}

		build_context.command_kind = Command_doc;
		init_filename = args[2];

		build_context.no_output_files = true;
		build_context.generate_docs = true;
		build_context.no_entry_point = true; // ignore entry point
		#if 0
		print_usage_line(0, "Documentation generation is not yet supported");
		return 1;
		#endif
	} else if (command == "version") {
		if (args.count != 2) {
			usage(args[0]);
			return 1;
		}
		build_context.command_kind = Command_version;
		gb_printf("%.*s version %.*s", LIT(args[0]), LIT(ODIN_VERSION));

		#ifdef NIGHTLY
		gb_printf("-nightly");
		#endif

		#ifdef GIT_SHA
		gb_printf(":%s", GIT_SHA);
		#endif

		gb_printf("\n");
		return 0;
	} else if (command == "report") {
		if (args.count != 2) {
			usage(args[0]);
			return 1;
		}
		build_context.command_kind = Command_bug_report;
		print_bug_report_help();
		return 0;
	} else if (command == "help") {
		if (args.count <= 2) {
			usage(args[0]);
			return 1;
		} else {
			return print_show_help(args[0], args[1], args[2]);
		}
	} else if (command == "bundle") {
		if (args.count < 4) {
			usage(args[0]);
			return 1;
		}
		if (args[2] == "android") {
			build_context.command_kind = Command_bundle_android;
		} else {
			gb_printf_err("Unknown package command: '%.*s'\n", LIT(args[2]));
			usage(args[0]);
			return 1;
		}
		init_filename = args[3];
	} else if (command == "root") {
		if (args.count != 2) {
			usage(args[0]);
			return 1;
		}
		// NOTE(Jeroen): `odin root` omits a newline on purpose so that it can be used in scripts.
		//               e.g. `ODIN_CORE="$(odin root)core"`.
		//               Human convenience is not a consideration.
		//               Further pull requests to add a newline will be closed without comment.
		gb_printf("%.*s", LIT(odin_root_dir()));
		return 0;
	} else if (command == "clear-cache") {
		// setup_args drops empty arguments. An empty path must not clear the default cache.
		bool has_path = args.count == 3;
		if (args.count != arg_count ||
		    args.count > 3 ||
		    (has_path && args[2][0] == '-')) {
			gb_printf_err("Usage: odin clear-cache [directory]\n");
			return 1;
		}
		String path = has_path ? args[2] : str_lit(".odin-cache");
		return try_clear_cache(path) ? 0 : 1;
	} else {
		String argv1 = {};
		if (args.count > 1) {
			argv1 = args[1];
		}
		usage(args[0], argv1);
		return 1;
	}

	if (build_context.command_kind == Command_doc || build_context.command_kind == Command_check) {
		for (isize i = 3; i < args.count; i++) {
			if (string_starts_with(args[i], str_lit("-"))) {
				break;
			}
			array_add(&build_context.extra_packages, args[i]);
		}
		isize extra_count = build_context.extra_packages.count;
		if (extra_count > 0) {
			gb_memmove(args.data + 3, args.data + 3 + extra_count, (args.count - 3 - extra_count) * gb_size_of(*args.data));
			args.count -= extra_count;
		}
	}

	init_filename = copy_string(permanent_allocator(), init_filename);

	build_context.command = command;

	string_set_init(&build_context.custom_attributes);
	string_set_init(&build_context.vet_packages);

	Fingerprint args_fingerprint = {};
	if (!parse_build_flags(args, &args_fingerprint)) {
		return 1;
	}

	if (build_context.export_semantics_format != SemanticsFormat_Invalid && build_context.export_semantics_file.len == 0) {
		gb_printf_err("No semantics file specified with `-export-semantics-file`\n");
		return 1;
	}
	if (build_context.export_semantics_format == SemanticsFormat_Invalid &&
	    (build_context.export_semantics_file.len != 0 || build_context.export_semantics_for.count != 0)) {
		gb_printf_err("`-export-semantics-file` and `-export-semantics-for` need `-export-semantics:<format>`\n");
		return 1;
	}

	if (build_context.command_kind == Command_check && build_context.extra_packages.count > 0 && !build_context.workspace) {
		gb_printf_err("`%.*s check` takes one package; use -workspace to check several together\n", LIT(args[0]));
		return 1;
	}

	if (build_context.overlay_file.len != 0 && !load_overlays(build_context.overlay_file)) {
		print_all_errors();
		return 1;
	}

	if (build_context.show_help) {
		return print_show_help(args[0], command);
	}

	if (build_context.bedrock) {
		setup_bedrock_mode();
	}

	if (init_filename.len > 0 && !build_context.show_help) {
		// The command must be build, run, test, check, or another that takes a directory or filename.
		if (!path_is_directory(init_filename)) {
			// Input package is a filename. We allow this only if `-file` was given, otherwise we exit with an error message.
			bool single_file_package = false;
			for_array(i, args) {
				if (i >= 3 && i <= last_non_run_arg && args[i] == "-file") {
					single_file_package = true;
					break;
				}
			}
			if (!single_file_package) {
				isize colon_pos = -1;
				for (isize j = 0; j < init_filename.len; j++) {
					if (init_filename[j] == ':') {
						colon_pos = j;
						break;
					}
				}
				if (colon_pos > 0) {
					String collection_name = substring(init_filename, 0, colon_pos);
					String file_str = substring(init_filename, colon_pos+1, init_filename.len);

					if (collection_name == "core") {
						bool replace_with_base = false;
						if (string_starts_with(file_str, str_lit("runtime"))) {
							replace_with_base = true;
						} else if (string_starts_with(file_str, str_lit("intrinsics"))) {
							replace_with_base = true;
						} if (string_starts_with(file_str, str_lit("builtin"))) {
							replace_with_base = true;
						}

						if (replace_with_base) {
							collection_name = str_lit("base");
						}
					}

					String base_dir = {};
					if (find_library_collection_path(collection_name, &base_dir)) {
						bool ok = false;
						String fullpath = get_fullpath_relative(permanent_allocator(), base_dir, file_str, &ok);
						if (ok) {
							init_filename = fullpath;
							if (path_is_directory(init_filename)) {
								goto filename_check_success;
							}
						}
					}
				}

			}

			if (!single_file_package) {
				gb_printf_err("ERROR: `%.*s %.*s` takes a package/directory as its first argument.\n", LIT(args[0]), LIT(command));
				if (init_filename == "-file") {
					gb_printf_err("Did you mean `%.*s %.*s <filename.odin> -file`?\n", LIT(args[0]), LIT(command));
				} else {
					if (!gb_file_exists(cast(const char*)init_filename.text)) {
						gb_printf_err("The file '%.*s' was not found.\n", LIT(init_filename));
						return 1;
					}
					gb_printf_err("Did you mean `%.*s %.*s %.*s -file`?\n", LIT(args[0]), LIT(command), LIT(init_filename));
				}

				gb_printf_err("The `-file` flag tells it to treat a file as a self-contained package.\n");
				return 1;
			} else {
				String const ext = str_lit(".odin");
				if (!string_ends_with(init_filename, ext)) {
					gb_printf_err("Expected either a directory or a .odin file, got '%.*s'\n", LIT(init_filename));
					return 1;
				}
				if (!gb_file_exists(cast(const char*)init_filename.text) &&
				    overlay_find(path_to_full_path(temporary_allocator(), init_filename)) == nullptr) {
					gb_printf_err("The file '%.*s' was not found.\n", LIT(init_filename));
					return 1;
				}
			}

		filename_check_success:;
		}
	}

	if (command == "bundle") {
		return bundle(init_filename);
	}

	// NOTE(bill): add 'vendor' and 'shared' collections if they are not already set
	if (!find_library_collection_path(str_lit("vendor"), nullptr)) {
		add_library_collection(str_lit("vendor"),
			get_fullpath_relative(heap_allocator(), odin_root_dir(), str_lit("vendor"), nullptr));
	}
	if (!find_library_collection_path(str_lit("shared"), nullptr)) {
		add_library_collection(str_lit("shared"),
			get_fullpath_relative(heap_allocator(), odin_root_dir(), str_lit("shared"), nullptr));
	}

	init_build_context(selected_target_metrics ? selected_target_metrics->metrics : nullptr, selected_subtarget);
	if (build_context.fingerprint_mode != Fingerprint_Disabled && !build_context.use_separate_modules) {
		gb_printf_err("Fingerprinting and object caching require a target that supports separate modules\n");
		return 1;
	}
	// if (build_context.word_size == 4 && build_context.metrics.os != TargetOs_js) {
	// 	print_usage_line(0, "%.*s 32-bit is not yet supported for this platform", LIT(args[0]));
	// 	return 1;
	// }

#if !defined(GB_SYSTEM_WINDOWS)
	if (build_context.metrics.os == TargetOs_windows && build_context.windows_sdk_root.len == 0 &&
	    (build_context.command_kind & Command__does_build) != 0) {
		switch (build_context.build_mode) {
		case BuildMode_Executable:
		case BuildMode_StaticLibrary:
		case BuildMode_DynamicLibrary:
			gb_printf_err("-windows-sdk-root:<path> must be used to target Windows\n");
			gb_exit(1);
			break;
		}
	}
#endif

	// Check chosen microarchitecture. If not found or ?, print list.
	bool print_microarch_list = true;
	if (build_context.microarch.len == 0 || build_context.microarch == str_lit("native")) {
		// Autodetect, no need to print list.
		print_microarch_list = false;
	} else {
		String march_list = target_microarch_list[build_context.metrics.arch];
		String_Iterator it = {march_list, 0};
		String str = {};
		while (string_split_iterator_next(&it, ',', &str)) {
			if (str == build_context.microarch) {
				// Found matching microarch
				print_microarch_list = false;
				break;
			}
		}
	}

	// Set and check build paths...
	if (!init_build_paths(init_filename)) {
		return 1;
	}

	String default_march = get_default_microarchitecture();
	if (print_microarch_list) {
		if (build_context.microarch != "?") {
			gb_printf("Unknown microarchitecture '%.*s'.\n", LIT(build_context.microarch));
		}
		gb_printf("Possible -microarch values for target %.*s are:\n", LIT(target_arch_names[build_context.metrics.arch]));
		gb_printf("\n");

		String march_list  = target_microarch_list[build_context.metrics.arch];
		String_Iterator it = {march_list, 0};

		String str = {};
		while (string_split_iterator_next(&it, ',', &str)) {
			if (str == default_march) {
				gb_printf("\t%.*s (default)\n", LIT(str));
			} else {
				gb_printf("\t%.*s\n", LIT(str));
			}
		}
		return 0;
	}

	if (!link_tools_check(&build_context)) {
		return 1;
	}

	String march = get_final_microarchitecture();
	String default_features = get_default_features();
	{
		String_Iterator it = {default_features, 0};
		String str = {};
		while (string_split_iterator_next(&it, ',', &str)) {
			string_set_add(&build_context.target_features_set, str);
		}
	}

	#if defined(GB_CPU_X86)
	// We've detected that the CPU doesn't support popcnt, or another reason to use `-microarch:native`,
	// and that no custom microarch was chosen.
	if (should_use_march_native() && march == get_default_microarchitecture()) {
		if (command == "run" || command == "test") {
			gb_printf_err("Error: Try using '-microarch:native' as Odin defaults to %.*s (close to Nehalem), and your CPU seems to be older.\n", LIT(march));
			gb_exit(1);
		} else if (command == "build") {
			gb_printf("Suggestion: Try using '-microarch:native' as Odin defaults to %.*s (close to Nehalem), and your CPU seems to be older.\n", LIT(march));
		}
	}
	#endif

	if (build_context.target_features_string.len != 0) {
		String target_feature_list = target_features_list[build_context.metrics.arch];
		gbString canonical_features = gb_string_make(permanent_allocator(), "");
		String_Iterator target_it = {build_context.target_features_string, 0};
		String item = {};
		while (string_split_iterator_next(&target_it, ',', &item)) {
			if (item.len == 0) {
				continue;
			}
			String sign = {};
			String stripped_item = item;
			if (string_starts_with(stripped_item, '+') || string_starts_with(stripped_item, '-')) {
				sign = substring(stripped_item, 0, 1);
				stripped_item = substring(stripped_item, 1, stripped_item.len);
			}

			String canonical = find_target_feature_ignore_case(target_feature_list, stripped_item);
			if (canonical.len == 0 && str_eq_ignore_case(stripped_item, str_lit("help"))) {
				canonical = str_lit("help");
			}
			if (canonical.len == 0) {
				if (!str_eq_ignore_case(stripped_item, str_lit("?"))) {
					gb_printf_err("Unknown target feature '%.*s'.\n", LIT(item));
				}
				gb_printf("Possible -target-features for target %.*s are:\n", LIT(target_arch_names[build_context.metrics.arch]));
				gb_printf("\n");

				String_Iterator it = {target_feature_list, 0};
				String str = {};
				while (string_split_iterator_next(&it, ',', &str)) {
					String plus_str = concatenate_strings(temporary_allocator(), str_lit("+"), str);
					if (check_single_target_feature_is_valid(default_features, str) || check_single_target_feature_is_valid(default_features, plus_str)) {
						if (has_ansi_terminal_colours()) {
							gb_printf("\t%.*s\x1b[38;5;244m (implied by target microarch %.*s)\x1b[0m\n", LIT(str), LIT(march));
						} else {
							gb_printf("\t%.*s (implied by current microarch %.*s)\n", LIT(str), LIT(march));
						}
					} else {
						gb_printf("\t%.*s\n", LIT(str));
					}
				}

				return 1;
			}

			// Ensure the feature name always has +/- prefix. If there isn't, default to '+'
			if (sign.len == 0) {
				sign = str_lit("+");
			}
			String feature_str = concatenate_strings(permanent_allocator(), sign, canonical);

			// Ensure there is only a single entry for each feature in the target set.
			// If the negative exists, override the existing value with the current one.
			String neg_feature_str = clone_string(temporary_allocator(), feature_str);
			switch (*neg_feature_str.text) {
				case '+': *neg_feature_str.text = '-'; break;
				case '-': *neg_feature_str.text = '+'; break;
				default: GB_ASSERT(false); break;
			}

			string_set_remove(&build_context.target_features_set, neg_feature_str);

			string_set_add(&build_context.target_features_set, feature_str);

			if (gb_string_length(canonical_features) != 0) {
				canonical_features = gb_string_appendc(canonical_features, ",");
			}
			canonical_features = gb_string_append_length(canonical_features, feature_str.text, feature_str.len);
		}
		build_context.target_features_string = make_string(cast(u8 *)canonical_features, gb_string_length(canonical_features));
	}

	// NOTE(laytan): on riscv64 we want to enforce some features.
	if (build_context.metrics.arch == TargetArch_riscv64) {
		String disabled;
		if (!check_target_feature_is_enabled(str_lit("64bit,f,d,m"), &disabled)) { // 64bit, floats, doubles, integer multiplication.
			gb_printf_err("missing required target feature: \"%.*s\", enable it by setting a different -microarch or explicitly adding it through -target-features\n", LIT(disabled));
			gb_exit(1);
		}
	}

	if (build_context.show_debug_messages) {
		debugf("Selected microarch: %.*s\n", LIT(march));
		debugf("Default microarch features: %.*s\n", LIT(default_features));
		debugf("Target triplet: %.*s\n", LIT(build_context.metrics.target_triplet));
		for_array(i, build_context.build_paths) {
			String build_path = path_to_string(heap_allocator(), build_context.build_paths[i]);
			debugf("build_paths[%ld]: %.*s\n", i, LIT(build_path));
		}
	}

	TIME_SECTION("init thread pool");
	init_global_thread_pool();
	defer (thread_pool_destroy(&global_thread_pool));

	TIME_SECTION("init universal");
	init_universal();
	// TODO(bill): prevent compiling without a linker

	Parser * parser  = permanent_alloc_item<Parser>();
	Checker *checker = permanent_alloc_item<Checker>();

	TIME_SECTION("init asm tables");
	init_asm_tables(build_context.metrics.ptr_size);

	checker->parser = parser;
	init_checker(checker);

	MAIN_TIME_SECTION("parse files");

	if (!init_parser(parser)) {
		return 1;
	}
	defer (destroy_parser(parser));
	parser->package_parsed_proc = check_collect_package_entities_worker_proc;

	// TODO(jeroen): Remove the `init_filename` param.
	// Let's put that on `build_context.build_paths[0]` instead.
	if (parse_packages(parser, init_filename) != ParseFile_None) {
		GB_ASSERT_MSG(any_errors(), "parse_packages failed but no error was reported.");
		// We depend on the next conditional block to return 1, after printing errors.
	}

	if (any_errors()) {
		print_all_errors();
		return 1;
	}
	release_held_errors();
	defer (destroy_checker(checker));

	if (output_overwrites_an_input(parser)) {
		return 1;
	}

	MAIN_TIME_SECTION("type check");
	check_parsed_files(checker);
	if (!build_context.ignore_unused_defineables) {
		check_defines(&build_context, checker);
	}

	if (build_context.export_semantics_format != SemanticsFormat_Invalid) {
		MAIN_TIME_SECTION("export semantics");
		export_semantics(checker);
	}

	if (any_errors()) {
		print_all_errors();
		return 1;
	}
	if (any_warnings()) {
		print_all_errors();
	}

	if (build_context.command_kind == Command_test && checker->info.testing_procedures.count == 0) {
		gb_printf_err("Cannot test package; no procedures with @(test) attribute found.\n");
		return 1;
	}

	if (build_context.show_defineables || build_context.export_defineables_file != "") {
		TEMPORARY_ALLOCATOR_GUARD();
		temp_alloc_defineable_strings(checker);
		sort_defineables_and_remove_duplicates(checker);

		if (build_context.show_defineables) {
			show_defineables(checker);
		}

		if (build_context.export_defineables_file != "") {
			export_defineables(checker, build_context.export_defineables_file);
		}
	}

	if (build_context.command_kind == Command_strip_semicolon) {
		return strip_semicolons(parser);
	}

	if (build_context.generate_docs) {
		MAIN_TIME_SECTION("generate documentation");
		if (global_error_collector.count != 0) {
			return 1;
		}
		generate_documentation(checker);

		if (build_context.show_timings) {
			show_timings(checker, &global_timings);
		}
		if (build_context.show_import_graph) {
			show_import_graph(checker);
		}
		return 0;
	}

	if (build_context.no_output_files) {
		if (build_context.show_unused) {
			print_show_unused(checker);
		}

		if (build_context.show_timings) {
			show_timings(checker, &global_timings);
		}
		if (build_context.show_import_graph) {
			show_import_graph(checker);
		}

		if (global_error_collector.count != 0) {
			return 1;
		}

		return 0;
	}

	{
		lbGenerator *gen = permanent_alloc_item<lbGenerator>();
		if (!lb_init_generator(gen, checker)) {
			return 1;
		}

		if (build_context.fingerprint_mode != Fingerprint_Disabled) {
			MAIN_TIME_SECTION("Fingerprint modules");
			if (!lb_fingerprint_modules(gen, args_fingerprint)) {
				return 1;
			}
		}

		// NOTE(bill): The linker reads cache hits directly.
		// Hold the lock across retries and until the linker has finished consuming this snapshot.
		lbProjectCache cache = {};
		bool use_cache = lb_using_object_cache() && !fp_incomplete.load();
		if (use_cache) {
			if (!lb_cache_open(&cache, checker)) {
				return 1;
			}
			gen->cache = &cache;
		}
		defer (if (use_cache) {
			gb_file_close(&cache.lock);
		});

		gbString label_code_gen = gb_string_make(heap_allocator(), "LLVM API Code Gen");
		if (gen->all_modules.count > 1) {
			label_code_gen = gb_string_append_fmt(label_code_gen, " ( %4td modules )", gen->all_modules.count);
		}
		MAIN_TIME_SECTION_WITH_LEN(label_code_gen, gb_string_length(label_code_gen));
		bool generated = lb_generate_code(gen);
		while (gen->retry && build_context.fingerprint_mode == Fingerprint_ReuseObjects) {
			// Retry once for changed consumers.
			// Either attempt may discover a reason to regenerate the whole program.
			if (gen->cache == nullptr || (gen->previous != nullptr && !cache.rebuild && !fp_incomplete.load())) {
				return 1;
			}
			for (Entity *e : gen->info->entities) {
				e->code_gen_module = nullptr;
			}
			lbGenerator *previous = gen;
			gen = permanent_alloc_item<lbGenerator>();
			gen->previous = previous;
			gen->cache = previous->cache;
			if (!lb_init_generator(gen, checker) || !lb_fingerprint_modules(gen, args_fingerprint)) {
				return 1;
			}
			generated = lb_generate_code(gen);
		}
		if (generated) {
			switch (build_context.build_mode) {
			case BuildMode_Executable:
			case BuildMode_StaticLibrary:
			case BuildMode_DynamicLibrary:
				i32 result = linker_stage(gen);
				if (result) {
					if (build_context.show_timings) {
						show_timings(checker, &global_timings);
					}
					if (build_context.show_import_graph) {
						show_import_graph(checker);
					}

					if (build_context.export_dependencies_format != DependenciesExportUnspecified) {
						export_dependencies(checker);
					}
					return result;
				} else {
					if (build_context.export_linked_libs_path != "") {
						export_linked_libraries(gen);
					}
				}
				break;
			}
		} else if (build_context.fingerprint_mode != Fingerprint_Disabled) {
			return 1;
		}
	}

	if (any_errors()) {
		print_all_errors();
		return 1;
	}
	if (any_warnings()) {
		print_all_errors();
	}

	if (build_context.export_dependencies_format != DependenciesExportUnspecified) {
		export_dependencies(checker);
	}

	if (build_context.show_timings) {
		show_timings(checker, &global_timings);
	}
	if (build_context.show_import_graph) {
		show_import_graph(checker);
	}

	if (run_output && build_context.build_mode == BuildMode_Executable) {
		String exe_name = path_to_string(heap_allocator(), build_context.build_paths[BuildPath_Output]);
		defer (gb_free(heap_allocator(), exe_name.text));

#if defined(GB_SYSTEM_WINDOWS)
		int subprocess_res = run_subprocess(exe_name, after_double_dash_raw);
#else
		int term_signal = 0;
		const char* exe_name_cstring = alloc_cstring(heap_allocator(), exe_name);
		Array<const char *> run_args_cstring = array_make<const char *>(heap_allocator(), 0, run_args.count);
		defer({
			for_array(i, run_args_cstring) { gb_free(heap_allocator(), (void*)run_args_cstring[i]);	}
			array_free(&run_args_cstring);
		});

		array_add(&run_args_cstring, exe_name_cstring);
		for_array(i, run_args) {
			array_add(&run_args_cstring, alloc_cstring(heap_allocator(), run_args[i]));
		}
		array_add(&run_args_cstring, NULL);

		int subprocess_res = run_subprocess(exe_name_cstring, run_args_cstring.data, false, &term_signal);
#endif
		if (!build_context.keep_executable) {
			char const *filename = cast(char const *)exe_name.text;
			gb_file_remove(filename);

			if (build_context.ODIN_DEBUG) {
				if (build_context.metrics.os == TargetOs_windows || build_context.metrics.os == TargetOs_darwin) {
					String symbol_path = path_to_string(heap_allocator(), build_context.build_paths[BuildPath_Symbols]);
					defer (gb_free(heap_allocator(), symbol_path.text));

					filename = cast(char const *)symbol_path.text;
					gb_file_remove(filename);
				}
			}
		}
#if !defined(GB_SYSTEM_WINDOWS)
		if (term_signal) {
			struct rlimit limit = { 0, 0, };
			setrlimit(RLIMIT_CORE, &limit);
			raise(term_signal);
		}
#endif
		if (subprocess_res) {
			gb_exit(subprocess_res);
		}
	}
	return 0;
}
