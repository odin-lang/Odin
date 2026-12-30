struct LinkerData {
	BlockingMutex foreign_mutex;
	PtrSet<Entity *> foreign_libraries_set;
	Array<Entity *>  foreign_libraries;

	Array<String> output_object_paths;
	bool     needs_system_library_linked;
};

gb_internal i32 system_exec_command_line_app(char const *name, char const *fmt, ...);
gb_internal bool system_exec_command_line_app_output(char const *command, gbString *output);

gb_global BlockingMutex build_temp_mutex;
gb_global String        build_temp_dir_path;
gb_global Array<String> build_temp_files;

gb_internal void build_temp_cleanup(void) {
	mutex_lock(&build_temp_mutex);
	if (build_context.keep_temp_files || build_context.print_linker_flags) {
		gb_printf_err("Temporary files kept in %.*s\n", LIT(build_temp_dir_path));
		mutex_unlock(&build_temp_mutex);
		return;
	}
	for (String const &file : build_temp_files) {
		gb_file_remove(cast(char const *)file.text);
	}
#if defined(GB_SYSTEM_WINDOWS)
	String16 wdir = string_to_win32_path(heap_allocator(), build_temp_dir_path);
	RemoveDirectoryW(cast(wchar_t *)wdir.text);
	gb_free(heap_allocator(), wdir.text);
#else
	rmdir(cast(char const *)build_temp_dir_path.text);
#endif
	mutex_unlock(&build_temp_mutex);
}

gb_internal String build_temp_file(String name) {
	MUTEX_GUARD(&build_temp_mutex);
	if (build_temp_dir_path.len == 0) {
		String base = path_trim_trailing_separators(temporary_directory(heap_allocator()));
		if (base.len == 0) {
			gb_printf_err("Failed to find the temporary directory\n");
			exit(1);
		}
		char const *sep = path_is_separator(base[base.len-1]) ? "" : "/";
		String dir = {};

		String output = path_to_string(heap_allocator(), build_context.build_paths[BuildPath_Output]);
		u64 output_hash = fnv64a(output.text, output.len);
		gb_free(heap_allocator(), output.text);

		for (u32 attempt = 0; attempt < 1000; attempt++) {
			gbString candidate = gb_string_make(heap_allocator(), "");
			candidate = gb_string_append_length(candidate, base.text, base.len);
			candidate = gb_string_append_fmt(candidate, "%sodin-%016llx-%u", sep, cast(unsigned long long)output_hash, attempt);
			String s = make_string(cast(u8 *)candidate, gb_string_length(candidate));
		#if defined(GB_SYSTEM_WINDOWS)
			String16 wdir = string_to_win32_path(heap_allocator(), s);
			bool created = CreateDirectoryW(cast(wchar_t *)wdir.text, nullptr) != 0;
			bool exists  = !created && GetLastError() == ERROR_ALREADY_EXISTS;
			gb_free(heap_allocator(), wdir.text);
		#else
			bool created = mkdir(candidate, 0700) == 0;
			bool exists  = !created && errno == EEXIST;
		#endif
			if (created) {
				dir = copy_string(permanent_allocator(), s);
			}
			gb_string_free(candidate);
			if (!exists) {
				break;
			}
		}
	#if !defined(GB_SYSTEM_WINDOWS)
		if (dir.len == 0) {
			gbString candidate = gb_string_make(heap_allocator(), "");
			candidate = gb_string_append_length(candidate, base.text, base.len);
			candidate = gb_string_appendc(candidate, sep);
			candidate = gb_string_appendc(candidate, "odin-XXXXXX");
			if (mkdtemp(candidate) != nullptr) {
				dir = copy_string(permanent_allocator(), make_string_c(candidate));
			}
			gb_string_free(candidate);
		}
	#endif
		if (dir.len == 0) {
			gb_printf_err("Failed to create a temporary directory in %.*s\n", LIT(base));
			exit(1);
		}
		build_temp_dir_path = dir;
		array_init(&build_temp_files, heap_allocator());
		atexit(build_temp_cleanup);
	}
	String path = concatenate3_strings(permanent_allocator(), build_temp_dir_path, str_lit("/"), name);
	array_add(&build_temp_files, path);
	return path;
}

gb_internal bool is_executable_file(String path) {
#if defined(GB_SYSTEM_WINDOWS)
	String16 wpath = string_to_win32_path(temporary_allocator(), path);
	DWORD attributes = GetFileAttributesW(cast(wchar_t *)wpath.text);
	return attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0;
#else
	char const *cpath = alloc_cstring(temporary_allocator(), path);
	struct stat s;
	return stat(cpath, &s) == 0 && S_ISREG(s.st_mode) && access(cpath, X_OK) == 0;
#endif
}

gb_internal String find_in_search_path(String name, char const *var = "PATH") {
#if defined(GB_SYSTEM_WINDOWS)
	char const separator = ';';
	wchar_t const *wvar = cast(wchar_t const *)string_to_string16(temporary_allocator(), make_string_c(var)).text;
	DWORD cap = GetEnvironmentVariableW(wvar, nullptr, 0);
	if (cap == 0) {
		return {};
	}
	wchar_t *wenv = gb_alloc_array(temporary_allocator(), wchar_t, cap);
	DWORD n = GetEnvironmentVariableW(wvar, wenv, cap);
	if (n == 0 || n >= cap) {
		return {};
	}
	String env = string16_to_string(temporary_allocator(), make_string16(cast(u16 *)wenv, n));
#else
	char const separator = ':';
	String env = make_string_c(gb_get_env(var, temporary_allocator()));
#endif
	while (env.len > 0) {
		isize end = 0;
		while (end < env.len && env[end] != separator) {
			end++;
		}
		String entry = substring(env, 0, end);
		env = substring(env, gb_min(end+1, env.len), env.len);
	#if defined(GB_SYSTEM_WINDOWS)
		if (entry.len >= 2 && entry[0] == '"' && entry[entry.len-1] == '"') {
			entry = substring(entry, 1, entry.len-1);
		}
		bool is_drive_absolute = entry.len >= 3 && entry[1] == ':' && (entry[2] == '\\' || entry[2] == '/');
		bool is_unc = entry.len >= 2 && (entry[0] == '\\' || entry[0] == '/') && (entry[1] == '\\' || entry[1] == '/');
		if (!is_drive_absolute && !is_unc) {
			continue;
		}
	#endif
		if (entry.len == 0) {
			continue;
		}
		String candidate = concatenate3_strings(temporary_allocator(), entry, SEPARATOR_STRING, name);
		if (is_executable_file(candidate)) {
			return candidate;
		}
	}
	return {};
}

enum LinkTool : u8 {
	LinkTool_clang,
	LinkTool_android_clang,
	LinkTool_ld_lld,
	LinkTool_ld64_lld,
	LinkTool_lld_link,
	LinkTool_mold,
	LinkTool_wasm_ld,
	LinkTool_radlink,
	LinkTool_msvc_link,
	LinkTool_msvc_lib,
	LinkTool_rc,
	LinkTool_llvm_rc,
	LinkTool_windows_sdk,
	LinkTool_msvc_libs,
	LinkTool_kernel32_lib,
	LinkTool_libcmt_lib,
	LinkTool_ar,
	LinkTool_as,
	LinkTool_nasm,
	LinkTool_dsymutil,
	LinkTool_orca,

	LinkTool_COUNT,
};

enum LinkToolDir : u8 {
	LinkToolDir_PATH,
	LinkToolDir_Clang,
	LinkToolDir_Odin,
	LinkToolDir_Android_NDK,
	LinkToolDir_VS_EXE,
	LinkToolDir_VS_LIB,
	LinkToolDir_Win_SDK_Bin,
	LinkToolDir_Win_SDK_Lib,
	LinkToolDir_LIB,
};

struct LinkToolInfo {
	char const *name;
	char const *purpose;
	LinkToolDir dir;
	char const *file;
	char const *env;
	char const *install;
	char const *url;
};

#if defined(GB_SYSTEM_WINDOWS)
	#define LINK_TOOL_HOST(windows, darwin, unix) windows
	#define LINK_TOOL_EXE(name) name ".exe"
#elif defined(GB_SYSTEM_OSX)
	#define LINK_TOOL_HOST(windows, darwin, unix) darwin
	#define LINK_TOOL_EXE(name) name
#else
	#define LINK_TOOL_HOST(windows, darwin, unix) unix
	#define LINK_TOOL_EXE(name) name
#endif

#define LINK_TOOL_ODIN_OR_PATH(bin_dir, file) LINK_TOOL_HOST(LinkToolDir_Odin, LinkToolDir_PATH, LinkToolDir_PATH), LINK_TOOL_HOST("bin\\" bin_dir file ".exe", file, file)

#define LINK_TOOL_XCODE      "Install the Xcode Command Line Tools with `xcode-select --install`"
#define LINK_TOOL_VS         "Install Visual Studio or its Build Tools, with the \"Desktop development with C++\" workload"
#define LINK_TOOL_VS_PROMPT  "Build from a Visual Studio developer prompt (vcvars64.bat) so LIB is set, or drop -ignore-vs-search"
#define LINK_TOOL_VS_URL     "https://visualstudio.microsoft.com/downloads/"
#define LINK_TOOL_CLANG      LINK_TOOL_HOST("Install LLVM with `winget install LLVM.LLVM`", LINK_TOOL_XCODE, "Install your system's `clang` package")
#define LINK_TOOL_LLD        LINK_TOOL_HOST(nullptr, "Install it with `brew install lld`", "Install your system's `lld` package")
#define LINK_TOOL_LLVM_URL   "https://github.com/llvm/llvm-project/releases"
#define LINK_TOOL_AR         LINK_TOOL_HOST("Put an `ar` on your PATH, such as LLVM's `llvm-ar`", LINK_TOOL_XCODE, "Install your system's `binutils` package")
#define LINK_TOOL_LLVM_RC    "Put `llvm-rc` on your path, generally bundled with your LLVM distribution"
#define LINK_TOOL_AR_URL     LINK_TOOL_HOST(LINK_TOOL_LLVM_URL, nullptr, "https://www.gnu.org/software/binutils/")
#define LINK_TOOL_NASM       LINK_TOOL_HOST(nullptr, "Install it with `brew install nasm`", "Install your system's `nasm` package")

gb_global LinkToolInfo const link_tool_infos[LinkTool_COUNT] = {
	{"`clang`",                   "link",                                      LinkToolDir_PATH,        LINK_TOOL_EXE("clang"),     "ODIN_CLANG_PATH",
	 LINK_TOOL_CLANG,                                                  LINK_TOOL_LLVM_URL},
	{"the Android NDK's `clang`", "link",                                      LinkToolDir_Android_NDK, LINK_TOOL_EXE("bin/clang"), nullptr,
	 "Install the Android NDK and set ODIN_ANDROID_NDK to its folder", "https://developer.android.com/ndk/downloads"},
	{"`ld.lld`",                  "link with -linker:lld",                     LinkToolDir_Clang,       LINK_TOOL_EXE("ld.lld"),    nullptr,
	 LINK_TOOL_LLD,                                                    LINK_TOOL_LLVM_URL},
	{"`ld64.lld`",                "link with -linker:lld",                     LinkToolDir_Clang,       "ld64.lld",                 nullptr,
	 LINK_TOOL_LLD,                                                    LINK_TOOL_LLVM_URL},
	{"`lld-link`",                "link",                                      LINK_TOOL_ODIN_OR_PATH("", "lld-link"),              "ODIN_LLD_PATH",
	 LINK_TOOL_LLD,                                                    LINK_TOOL_LLVM_URL},
	{"`mold`",                    "link with -linker:mold",                    LinkToolDir_Clang,       "mold",                     nullptr,
	 "Install your system's `mold` package",                           "https://github.com/rui314/mold/releases"},
	{"`wasm-ld`",                 "link",                                      LINK_TOOL_ODIN_OR_PATH("", "wasm-ld"),               nullptr,
	 LINK_TOOL_LLD,                                                    LINK_TOOL_LLVM_URL},
	{"`radlink`",                 "link",                                      LinkToolDir_Odin,        "bin\\radlink.exe",         nullptr,
	 nullptr,                                                          nullptr},
	{"`link.exe`",                "link with -linker:msvc",                    LinkToolDir_VS_EXE,      "link.exe",                 nullptr,
	 LINK_TOOL_VS,                                                     LINK_TOOL_VS_URL},
	{"`lib.exe`",                 "create a static library with -linker:msvc", LinkToolDir_VS_EXE,      "lib.exe",                  nullptr,
	 LINK_TOOL_VS,                                                     LINK_TOOL_VS_URL},
	{"`rc.exe`",                  "compile the -resource file",                LinkToolDir_Win_SDK_Bin, "rc.exe",                   nullptr,
	 LINK_TOOL_VS,                                                     LINK_TOOL_VS_URL},
	{"`llvm-rc`",                 "compile the -resource file",                LinkToolDir_PATH,        "llvm-rc",                  nullptr,
	 LINK_TOOL_LLVM_RC,                                                nullptr},
	{"the Windows SDK",           "link",                                      LinkToolDir_Win_SDK_Lib, "",                         nullptr,
	 LINK_TOOL_VS,                                                     LINK_TOOL_VS_URL},
	{"the MSVC libraries",        "link",                                      LinkToolDir_VS_LIB,      "",                         nullptr,
	 LINK_TOOL_VS,                                                     LINK_TOOL_VS_URL},
	{"`kernel32.lib`",            "link with -ignore-vs-search",               LinkToolDir_LIB,         "kernel32.lib",             nullptr,
	 LINK_TOOL_VS_PROMPT,                                              LINK_TOOL_VS_URL},
	{"`libcmt.lib`",              "link with -ignore-vs-search",               LinkToolDir_LIB,         "libcmt.lib",               nullptr,
	 LINK_TOOL_VS_PROMPT,                                              LINK_TOOL_VS_URL},
	{"`ar`",                      "create a static library",                   LinkToolDir_PATH,        LINK_TOOL_EXE("ar"),        nullptr,
	 LINK_TOOL_AR,                                                     LINK_TOOL_AR_URL},
	{"`as`",                      "assemble foreign imported assembly",        LinkToolDir_PATH,        "as",                       nullptr,
	 LINK_TOOL_XCODE,                                                  nullptr},
	{"`nasm`",                    "assemble foreign imported assembly",        LINK_TOOL_ODIN_OR_PATH("nasm\\windows\\", "nasm"),   "ODIN_NASM_PATH",
	 LINK_TOOL_NASM,                                                   "https://www.nasm.us/"},
	{"`dsymutil`",                "write the .dSYM debug symbols",             LinkToolDir_PATH,        "dsymutil",                 nullptr,
	 LINK_TOOL_XCODE,                                                  nullptr},
	{"`orca`",                    "find the Orca SDK",                         LinkToolDir_PATH,        LINK_TOOL_EXE("orca"),      nullptr,
	 "Install Orca and add it to your PATH",                           "https://github.com/orca-app/orca"},
};

gb_internal bool link_tool_is_folder(LinkTool t) {
	return link_tool_infos[t].file[0] == 0;
}

gb_internal String link_tool_dir(BuildContext *bc, LinkTool t);

gb_internal String link_tool_path(BuildContext *bc, LinkTool t) {
	LinkToolInfo const &info = link_tool_infos[t];
	if (info.env != nullptr) {
		char const *env = gb_get_env(info.env, permanent_allocator());
		if (env != nullptr && env[0] != 0) {
			return make_string_c(env);
		}
	}
	String dir = link_tool_dir(bc, t);
	if (dir.len == 0) {
		return make_string_c(info.file);
	}
	return concatenate_strings(permanent_allocator(), dir, make_string_c(info.file));
}

gb_internal String link_tool_find(BuildContext *bc, LinkTool t) {
	String path = link_tool_path(bc, t);
	if (link_tool_is_folder(t)) {
		return path.len > 0 && path_is_directory(path) ? path : String{};
	}
	if (link_tool_infos[t].dir == LinkToolDir_LIB) {
		return find_in_search_path(path, "LIB");
	}
	if (string_contains_char(path, '/') || string_contains_char(path, '\\')) {
		if (is_executable_file(path)) {
			return path;
		}
		if (link_tool_infos[t].dir != LinkToolDir_Clang) {
			return {};
		}
		path = make_string_c(link_tool_infos[t].file);
	}
	return find_in_search_path(path);
}

gb_internal String link_tool_dir(BuildContext *bc, LinkTool t) {
	switch (link_tool_infos[t].dir) {
	case LinkToolDir_PATH:        return {};
	case LinkToolDir_LIB:         return {};
	case LinkToolDir_Odin:
		if (string_ends_with(bc->ODIN_ROOT, str_lit("\\")) || string_ends_with(bc->ODIN_ROOT, str_lit("/"))) {
			return bc->ODIN_ROOT;
		}
		return concatenate_strings(permanent_allocator(), bc->ODIN_ROOT, str_lit("\\"));
	case LinkToolDir_Android_NDK: return bc->ODIN_ANDROID_NDK_TOOLCHAIN;
	case LinkToolDir_VS_EXE:      return path_to_string(permanent_allocator(), bc->build_paths[BuildPath_VS_EXE]);
	case LinkToolDir_VS_LIB:      return path_to_string(permanent_allocator(), bc->build_paths[BuildPath_VS_LIB]);
	case LinkToolDir_Win_SDK_Bin: return path_to_string(permanent_allocator(), bc->build_paths[BuildPath_Win_SDK_Bin_Path]);
	case LinkToolDir_Win_SDK_Lib: return path_to_string(permanent_allocator(), bc->build_paths[BuildPath_Win_SDK_UM_Lib]);
	case LinkToolDir_Clang: {
		String clang = link_tool_find(bc, selected_subtarget == Subtarget_Android ? LinkTool_android_clang : LinkTool_clang);
	#if !defined(GB_SYSTEM_WINDOWS)
		if (char *real = realpath(alloc_cstring(temporary_allocator(), clang), nullptr)) {
			clang = copy_string(permanent_allocator(), make_string_c(real));
			free(real);
		}
	#endif
		String dir = directory_from_path(clang);
		return dir.len > 0 ? concatenate_strings(permanent_allocator(), dir, SEPARATOR_STRING) : String{};
	}
	}
	return {};
}

gb_internal void link_tool_report_missing(BuildContext *bc, LinkTool t) {
	LinkToolInfo const &info = link_tool_infos[t];
	String path = link_tool_path(bc, t);
	char const *env = info.env != nullptr ? gb_get_env(info.env, permanent_allocator()) : nullptr;
	bool env_set = env != nullptr && env[0] != 0;
	gb_printf_err("%s is needed to %s for %.*s_%.*s, but ", info.name, info.purpose,
		LIT(target_os_names[bc->metrics.os]), LIT(target_arch_names[bc->metrics.arch]));
	if (env_set) {
		gb_printf_err("%s is set to %s, which was not found\n", info.env, env);
	} else if (info.dir == LinkToolDir_Clang) {
		gb_printf_err("it is neither next to `clang` nor on your PATH\n");
	} else if (info.dir == LinkToolDir_LIB) {
		gb_printf_err("it is not in any folder on LIB\n");
	} else if (link_tool_is_folder(t) && path.len == 0) {
		gb_printf_err("it was not found\n");
	} else if (string_contains_char(path, '/') || string_contains_char(path, '\\')) {
		gb_printf_err("it was not found at %.*s\n", LIT(path));
	} else {
		gb_printf_err("it is not on your PATH\n");
	}
	if (env_set) {
		gb_printf_err("\tPoint %s at an existing %s, or unset it\n", info.env, info.name);
	}
	if (info.install != nullptr) {
		gb_printf_err("\t%s\n", info.install);
	} else if (!env_set) {
		gb_printf_err("\tIt ships with Odin; reinstall Odin to restore it\n");
	}
	if (info.url != nullptr) {
		gb_printf_err("\tDownload: %s\n", info.url);
	}
}

gb_internal bool link_tool_require(BuildContext *bc, LinkTool t, String *quoted_path = nullptr) {
	if (quoted_path != nullptr) {
		*quoted_path = quote_arg(permanent_allocator(), link_tool_path(bc, t));
	}
	if (bc->print_linker_flags || link_tool_find(bc, t).len > 0) {
		return true;
	}
	link_tool_report_missing(bc, t);
	return false;
}

gb_internal bool linker_section_name(BuildContext *bc, String *name) {
	switch (bc->linker_choice) {
#if defined(GB_SYSTEM_WINDOWS)
	case Linker_Default:  *name = str_lit("rad-link");  return true;
	case Linker_radlink:  *name = str_lit("radlink");   return true;
#else
	case Linker_Default:  *name = str_lit("ld-link");   return true;
#endif
	case Linker_lld:      *name = str_lit("lld-link");  return true;
#if defined(GB_SYSTEM_LINUX) || defined(GB_SYSTEM_FREEBSD) || defined(GB_SYSTEM_NETBSD)
	case Linker_mold:     *name = str_lit("mold-link"); return true;
#endif
	case Linker_msvc:     *name = str_lit("msvc-link"); return true;
	}
	gb_printf_err("'%.*s' linker is not supported on this platform\n", LIT(linker_choices[bc->linker_choice]));
	return false;
}

// NOTE(bill): Odin gives clang no `-target` on Linux and it links against whichever libc its toolchain has
gb_internal bool clang_links_for_musl(BuildContext *bc, String *triple) {
	String clang = quote_arg(temporary_allocator(), link_tool_path(bc, LinkTool_clang));
	gbString output = gb_string_make(heap_allocator(), "");
	defer (gb_string_free(output));
	char const *cmd = alloc_cstring(temporary_allocator(), concatenate_strings(temporary_allocator(), clang, str_lit(" -dumpmachine")));
	if (!system_exec_command_line_app_output(cmd, &output) || !string_contains_string(make_string_c(output), str_lit("musl"))) {
		return false;
	}
	*triple = copy_string(temporary_allocator(), string_trim_whitespace(make_string_c(output)));
	return true;
}

gb_internal bool link_tools_check(BuildContext *bc) {
	if ((bc->command_kind & Command__does_build) == 0 || bc->print_linker_flags) {
		return true;
	}
	switch (bc->build_mode) {
	case BuildMode_Executable:
	case BuildMode_StaticLibrary:
	case BuildMode_DynamicLibrary:
		break;
	default:
		return true;
	}

	LinkTool needed[LinkTool_COUNT] = {};
	isize count = 0;
	bool is_android = selected_subtarget == Subtarget_Android;
	bool is_static  = bc->build_mode == BuildMode_StaticLibrary;
	String section_name = {};

	if (is_arch_wasm()) {
		needed[count++] = LinkTool_wasm_ld;
		if (bc->metrics.os == TargetOs_orca) {
			needed[count++] = LinkTool_orca;
		}
	} else if (!linker_section_name(bc, &section_name)) {
		return false;
	} else if (bc->metrics.os == TargetOs_uefi) {
		needed[count++] = bc->linker_choice == Linker_msvc ? LinkTool_msvc_link : LinkTool_lld_link;
	} else if (bc->metrics.os == TargetOs_windows && bc->cross_compiling && bc->different_os) {
		if (bc->linker_choice == Linker_lld) {
			needed[count++] = LinkTool_lld_link;
		}
	} else if (bc->metrics.os == TargetOs_windows) {
		if (!bc->ignore_microsoft_magic) {
			needed[count++] = LinkTool_windows_sdk;
			needed[count++] = LinkTool_msvc_libs;
		} else {
			needed[count++] = LinkTool_kernel32_lib;
			if (!bc->no_crt) {
				needed[count++] = LinkTool_libcmt_lib;
			}
		}
		if (bc->has_resource && bc->build_paths[BuildPath_RC].basename != "") {
			needed[count++] = LinkTool_rc;
		}
		switch (bc->linker_choice) {
		case Linker_lld:  needed[count++] = LinkTool_lld_link; break;
		case Linker_msvc: needed[count++] = is_static ? LinkTool_msvc_lib : LinkTool_msvc_link; break;
		default:          needed[count++] = LinkTool_radlink; break;
		}
	} else if (bc->cross_compiling && (bc->different_os || selected_subtarget != Subtarget_Default) && !is_android) {
	} else if (is_static) {
		needed[count++] = LinkTool_ar;
	} else {
		needed[count++] = is_android ? LinkTool_android_clang : LinkTool_clang;
		if (bc->linker_choice == Linker_lld) {
			needed[count++] = bc->metrics.os == TargetOs_darwin ? LinkTool_ld64_lld : LinkTool_ld_lld;
		} else if (bc->linker_choice == Linker_mold) {
			needed[count++] = LinkTool_mold;
		}
		if (bc->metrics.os == TargetOs_darwin && bc->ODIN_DEBUG) {
			needed[count++] = LinkTool_dsymutil;
		}
	}

	bool ok = true;
	bool links_with_clang = false;
	for (isize i = 0; i < count; i++) {
		ok &= link_tool_require(bc, needed[i]);
		links_with_clang |= needed[i] == LinkTool_clang;
	}

	// NOTE(bill): musl has no symbol versions to pin
	String triple = {};
	if (ok && links_with_clang && bc->minimum_glibc_version != 0 && clang_links_for_musl(bc, &triple)) {
		gb_printf_err("-minimum-glibc-version needs a glibc toolchain, but clang links for %.*s, which uses musl\n", LIT(triple));
		return false;
	}
	return ok;
}

gb_internal i32 system_exec_msvc_linker_app(char const *name, char const *fmt, ...) {
	isize const cmd_cap = 64<<20;
	char *cmd = gb_alloc_array(heap_allocator(), char, cmd_cap);
	defer (gb_free(heap_allocator(), cmd));

	va_list va;
	va_start(va, fmt);
	isize cmd_len = gb_snprintf_va(cmd, cmd_cap-1, fmt, va) - 1;
	va_end(va);

#if defined(GB_SYSTEM_WINDOWS)
	// NOTE(bill, 2026-10-03): CreateProcessW limits the command line to 32767 UTF-16 code units so we need to pass the arguments into a response file
	if (cmd_len >= 32767 && !build_context.print_linker_flags) {
		char const *exe_end = cmd[0] == '"' ? gb_char_first_occurence(cmd+1, '"') : nullptr;
		GB_ASSERT(exe_end != nullptr);
		isize exe_len = exe_end+1 - cmd;
		if (gb_strncmp(cmd+exe_len, " /lib ", 6) == 0) {
			exe_len += 5;
		}

		gbString rsp = gb_string_make_reserve(heap_allocator(), cmd_len);
		defer (gb_string_free(rsp));

		// NOTE(bill): link.exe rejects response file lines of 128 KiB or more
		bool  in_quotes   = false;
		bool  separate    = false;
		isize backslashes = 0;
		for (char const *c = cmd+exe_len; *c; c++) {
			if (!in_quotes && (*c == ' ' || *c == '\t')) {
				separate = gb_string_length(rsp) > 0;
				continue;
			}
			if (separate) {
				rsp = gb_string_appendc(rsp, "\n");
				separate = false;
			}
			if (*c == '"' && (backslashes & 1) == 0) {
				in_quotes = !in_quotes;
			}
			backslashes = *c == '\\' ? backslashes+1 : 0;
			rsp = gb_string_append_length(rsp, c, 1);
		}

		char const *rsp_path = cast(char const *)build_temp_file(str_lit("link.rsp")).text;

		{
			gbFile f = {};
			if (gb_file_create(&f, rsp_path) != gbFileError_None) {
				gb_printf_err("Failed to create linker response file: %s\n", rsp_path);
				return -1;
			}
			if (build_context.linker_choice != Linker_radlink && build_context.linker_choice != Linker_Default) {
				// NOTE(bill): link.exe reads a response file without a BOM in the ANSI code page but radlink does not skip a BOM
				gb_file_write(&f, "\xef\xbb\xbf", 3);
			}
			gb_file_write(&f, rsp, gb_string_length(rsp));
			gb_file_close(&f);
		}

		if (build_context.show_system_calls) {
			gb_printf_err("[RESPONSE FILE] %s\n%s\n\n", rsp_path, rsp);
		}

		String quoted_rsp = quote_arg(temporary_allocator(), make_string_c(rsp_path));
		return system_exec_command_line_app(name, "%.*s @%.*s", cast(int)exe_len, cmd, LIT(quoted_rsp));
	}
#endif

	return system_exec_command_line_app(name, "%.*s", cast(int)cmd_len, cmd);
}

// No longer required not that LLVM 14 is removed(?)
gb_internal void linker_enable_system_library_linking(LinkerData *ld) {
	ld->needs_system_library_linked = true;
}

gb_internal void linker_data_init(LinkerData *ld, CheckerInfo *info, String const &init_fullpath) {
	gbAllocator ha = heap_allocator();
	array_init(&ld->output_object_paths, ha);
	array_init(&ld->foreign_libraries,   ha, 0, 1024);
	ptr_set_init(&ld->foreign_libraries_set, 1024);

	ld->needs_system_library_linked = false;
}

// NOTE(bill): Under LTO, the linker does the optimizing, and lld uses O2 unless told otherwise.
// At O0 it runs no optimization passes and generates code like `-o:none` and `-o:minimal` do.
gb_internal i32 linker_lto_optimization_level(void) {
	switch (build_context.optimization_level) {
	case OptimizationLevel_None:
	case OptimizationLevel_Minimal:
		return 0;
	case OptimizationLevel_Aggressive:
		return 3;
	}
	return 2;
}

gb_internal i32 linker_stage(LinkerData *gen, String verify_image = {}, String verify_map = {}) {
	i32 result = 0;
	Timings *timings = &global_timings;

	String output_filename = verify_image.len != 0 ? verify_image : path_to_string(heap_allocator(), build_context.build_paths[BuildPath_Output]);
	debugf("Linking %.*s\n", LIT(output_filename));

	if (is_arch_wasm()) {
		timings_start_section(timings, str_lit("wasm-ld"));

		gbString lib_str = gb_string_make(heap_allocator(), "");

		gbString extra_orca_flags = gb_string_make(temporary_allocator(), "");

		gbString inputs = gb_string_make(temporary_allocator(), "");
		for (String const &object_path : gen->output_object_paths) {
			inputs = gb_string_appendc(inputs, " ");
			inputs = append_quoted(inputs, object_path);
		}


		for (Entity *e : gen->foreign_libraries) {
			GB_ASSERT(e->kind == Entity_LibraryName);
			// NOTE(bill): Add these before the linking values
			String extra_linker_flags = string_trim_whitespace(e->LibraryName.extra_linker_flags);
			if (extra_linker_flags.len != 0) {
				lib_str = gb_string_append_fmt(lib_str, " %.*s", LIT(extra_linker_flags));
			}

			for_array(i, e->LibraryName.paths) {
				String lib = e->LibraryName.paths[i];

				if (lib.len == 0) {
					continue;
				}

				if (!string_ends_with(lib, str_lit(".o"))) {
					continue;
				}

				inputs = gb_string_appendc(inputs, " ");
				inputs = append_quoted(inputs, lib);
			}
		}

		String wasm_ld = {};
		if (!link_tool_require(&build_context, LinkTool_wasm_ld, &wasm_ld)) {
			return 1;
		}

		if (build_context.metrics.os == TargetOs_orca) {
			String orca = {};
			if (!link_tool_require(&build_context, LinkTool_orca, &orca)) {
				return 1;
			}
			gbString orca_sdk_path = gb_string_make(temporary_allocator(), "");
			if (!system_exec_command_line_app_output(alloc_cstring(temporary_allocator(), concatenate_strings(temporary_allocator(), orca, str_lit(" sdk-path"))), &orca_sdk_path)) {
				gb_printf_err("executing `orca sdk-path` failed, make sure Orca is installed and added to your path\n");
				return 1;
			}
			if (gb_string_length(orca_sdk_path) == 0) {
				gb_printf_err("executing `orca sdk-path` did not produce output\n");
				return 1;
			}
			orca_sdk_path = gb_string_trim(orca_sdk_path, "\r\n");
			String orca_sdk = make_string(cast(u8 *)orca_sdk_path, gb_string_length(orca_sdk_path));
			inputs = gb_string_appendc(inputs, " ");
			inputs = append_quoted(inputs, concatenate_strings(temporary_allocator(), orca_sdk, str_lit("/orca-libc/lib/crt1.o")));
			inputs = gb_string_appendc(inputs, " ");
			inputs = append_quoted(inputs, concatenate_strings(temporary_allocator(), orca_sdk, str_lit("/orca-libc/lib/libc.a")));

			extra_orca_flags = gb_string_appendc(extra_orca_flags, " -L ");
			extra_orca_flags = append_quoted(extra_orca_flags, concatenate_strings(temporary_allocator(), orca_sdk, str_lit("/bin")));
			extra_orca_flags = gb_string_appendc(extra_orca_flags, " -lorca_wasm --export-dynamic");
		}


		String quoted_output = quote_arg(temporary_allocator(), output_filename);
		result = system_exec_command_line_app("wasm-ld",
			"%.*s %s -o %.*s %.*s %.*s %s %s",
			LIT(wasm_ld),
			inputs, LIT(quoted_output), LIT(build_context.link_flags), LIT(build_context.extra_linker_flags),
			lib_str,
			extra_orca_flags);
		return result;
	}

	bool is_android = false;
	bool is_windows_cross = false;
	if (build_context.metrics.os == TargetOs_uefi) {
		switch (build_context.linker_choice) {
		case Linker_Default: build_context.linker_choice = Linker_lld; break;
		case Linker_lld:
		case Linker_msvc:    break;
		default:
			gb_printf_err("'%.*s' linker cannot link for UEFI; use lld or msvc\n", LIT(linker_choices[build_context.linker_choice]));
			return 1;
		}
		is_windows_cross = true;
		goto try_cross_linking;
	} else if (build_context.cross_compiling && build_context.different_os && build_context.metrics.os == TargetOs_windows) {
		if (build_context.linker_choice != Linker_lld) {
			gb_printf_err("Cannot link for Windows without LLD (%.*s %.*s)\n",
				LIT(target_os_names[build_context.metrics.os]),
				LIT(target_arch_names[build_context.metrics.arch])
			);
			build_context.keep_object_files = true;
		} else {
			is_windows_cross = true;
			goto try_cross_linking;
		}
	} else if (selected_subtarget == Subtarget_Android || (build_context.cross_compiling && (build_context.different_os || selected_subtarget != Subtarget_Default))) {
		switch (selected_subtarget) {
		case Subtarget_Android:
			// NOTE(bill): Android always links with the NDK's toolchain, even when the host has the target's OS and
			// architecture (linux_amd64 on an x86-64 Linux host), which does not count as cross compiling.
			is_android = true;
			goto try_cross_linking;
		default:
			gb_printf_err("Linking for cross compilation for this platform is not yet supported (%.*s %.*s)\n",
				LIT(target_os_names[build_context.metrics.os]),
				LIT(target_arch_names[build_context.metrics.arch])
			);
			build_context.keep_object_files = true;
			break;
		}
	} else {
try_cross_linking:;

	#if defined(GB_SYSTEM_WINDOWS)
		bool is_windows = build_context.metrics.os == TargetOs_windows || is_windows_cross;
	#else
		bool is_windows = is_windows_cross;
	#endif

		bool is_osx = build_context.metrics.os == TargetOs_darwin;

		String section_name = {};
		if (!linker_section_name(&build_context, &section_name)) {
			return 1;
		}


		if (is_windows) {
			timings_start_section(timings, verify_image.len != 0 ? str_lit("Verify overlay link") : section_name);

			gbString lib_str = gb_string_make(heap_allocator(), "");
			defer (gb_string_free(lib_str));

			gbString link_settings = gb_string_make_reserve(heap_allocator(), 256);
			defer (gb_string_free(link_settings));

			// Add library search paths.
			if (build_context.build_paths[BuildPath_VS_LIB].basename.len > 0) {
				String path = {};
				auto add_path = [&](String path) {
					if (path[path.len-1] == '\\') {
						path.len -= 1;
					}
					link_settings = gb_string_appendc(link_settings, " /LIBPATH:");
					link_settings = append_quoted(link_settings, path);
				};
				add_path(build_context.build_paths[BuildPath_Win_SDK_UM_Lib].basename);
				add_path(build_context.build_paths[BuildPath_Win_SDK_UCRT_Lib].basename);
				add_path(build_context.build_paths[BuildPath_VS_LIB].basename);
			}
			int const lib_paths_len = cast(int)gb_string_length(link_settings);

			StringSet min_libs_set = {};
			string_set_init(&min_libs_set, 64);
			defer (string_set_destroy(&min_libs_set));

			String prev_lib = {};

			StringSet asm_files = {};
			string_set_init(&asm_files, 64);
			defer (string_set_destroy(&asm_files));

		#if !defined(GB_SYSTEM_WINDOWS)
			StringMap<String> libs_normalized = {};
			string_map_init(&libs_normalized);
			defer (string_map_destroy(&libs_normalized));
			Array<FileInfo> walker_list = {};
			defer (array_free(&walker_list));
			StringSet walker_visited = {};
			string_set_init(&walker_visited, 64);
			defer (string_set_destroy(&walker_visited));
			file_id_visit(&walker_visited, build_context.windows_sdk_root);
			ReadDirectoryError rd_err = read_directory(build_context.windows_sdk_root, &walker_list);
			for_array(i, walker_list) {
				FileInfo entry = walker_list[i];
				if (entry.is_dir) {
					if (!file_id_visit(&walker_visited, entry.fullpath)) {
						continue;
					}
					Array<FileInfo> walker_children = {};
					ReadDirectoryError child_rd_err = read_directory(entry.fullpath, &walker_children);
					for_array(j, walker_children) {
						array_add(&walker_list, walker_children[j]);
					}
					array_free(&walker_children);
					continue;
				}
				String lowered_name = copy_string(permanent_allocator(), entry.name);
				string_to_lower(&lowered_name);
				string_map_set(&libs_normalized, lowered_name, entry.name);
			}
		#endif

			for (Entity *e : gen->foreign_libraries) {
				GB_ASSERT(e->kind == Entity_LibraryName);
				// NOTE(bill): Add these before the linking values
				String extra_linker_flags = string_trim_whitespace(e->LibraryName.extra_linker_flags);
				if (extra_linker_flags.len != 0) {
					lib_str = gb_string_append_fmt(lib_str, " %.*s", LIT(extra_linker_flags));
				}
				for_array(i, e->LibraryName.paths) {
					String lib = e->LibraryName.paths[i];
					if (lib.len == 0) {
						continue;
					}

				#if defined(GB_SYSTEM_WINDOWS)
					lib = copy_string(temporary_allocator(), lib);
					string_to_lower(&lib);
				#else
					if (lib[0] != '/') {
						String lowered_name = copy_string(permanent_allocator(), lib);
						string_to_lower(&lowered_name);
						String *fixed_lib = string_map_get(&libs_normalized, lowered_name);
						if (fixed_lib != nullptr) {
							lib = *fixed_lib;
						}
					}
				#endif

					if (has_asm_extension(lib)) {
						if (!string_set_update(&asm_files, lib)) {
							String asm_file = lib;
							String filename = filename_without_directory(asm_file);
							gbString obj_name = gb_string_make(temporary_allocator(), "");
							obj_name = gb_string_append_length(obj_name, filename.text, filename.len);

							// NOTE(bill): numbered in the (sorted) order of the foreign libraries and not by an address, as the path is recorded in the PDB
							obj_name = gb_string_append_fmt(obj_name, "-%td.obj", asm_files.entries.count);
							String obj_file = build_temp_file(make_string(cast(u8 *)obj_name, gb_string_length(obj_name)));

							String obj_format = str_lit("win64");
						#if defined(GB_ARCH_32_BIT)
							obj_format = str_lit("win32");
						#endif

							String quoted_nasm = {};
							if (!link_tool_require(&build_context, LinkTool_nasm, &quoted_nasm)) {
								return 1;
							}
							String quoted_asm  = quote_arg(temporary_allocator(), asm_file);
							String quoted_obj  = quote_arg(temporary_allocator(), obj_file);
							result = system_exec_command_line_app("nasm",
								"%.*s %.*s "
								"-f %.*s "
								"-o %.*s "
								"%.*s "
								"",
								LIT(quoted_nasm), LIT(quoted_asm),
								LIT(obj_format),
								LIT(quoted_obj),
								LIT(build_context.extra_assembler_flags)
							);

							if (result) {
								return result;
							}
							array_add(&gen->output_object_paths, obj_file);
						}
					} else if (!string_set_update(&min_libs_set, lib) ||
					           !build_context.min_link_libs) {
						if (prev_lib != lib) {
							lib_str = gb_string_appendc(lib_str, " ");
							lib_str = append_quoted(lib_str, lib);
						}
						prev_lib = lib;
					}
				}
			}

			if (build_context.build_mode == BuildMode_DynamicLibrary) {
				link_settings = gb_string_append_fmt(link_settings, " /DLL");
				if (build_context.no_entry_point) {
					link_settings = gb_string_append_fmt(link_settings, " /NOENTRY");
				} else if (build_context.no_crt) {
					link_settings = gb_string_append_fmt(link_settings, " /ENTRY:DllMain");
				}
			} else if (build_context.metrics.os == TargetOs_uefi) {
				link_settings = gb_string_append_fmt(link_settings, " /ENTRY:efi_main");
			} else if (build_context.no_crt || build_context.no_entry_point) {
				link_settings = gb_string_append_fmt(link_settings, " /ENTRY:mainCRTStartup");
			} else {
				// NOTE(bill): The CRT's `wmainCRTStartup` passes the arguments to the runtime's `wmain` in UTF-16
				link_settings = gb_string_append_fmt(link_settings, " /ENTRY:wmainCRTStartup");
			}

			if (verify_image.len != 0) {
				// Keep the verification image, map and implicit PDB separate from user outputs.
				link_settings = gb_string_appendc(link_settings, " /MAP:");
				link_settings = append_quoted(link_settings, verify_map);
			} else if (build_context.build_paths[BuildPath_Symbols].name != "") {
				String symbol_path = path_to_string(heap_allocator(), build_context.build_paths[BuildPath_Symbols]);
				link_settings = gb_string_appendc(link_settings, " /PDB:");
				link_settings = append_quoted(link_settings, symbol_path);
			}

			if (build_context.build_mode != BuildMode_StaticLibrary) {
				if (build_context.no_crt) {
					link_settings = gb_string_append_fmt(link_settings, " /nodefaultlib");
				} else {
					link_settings = gb_string_append_fmt(link_settings, " /defaultlib:libcmt");
				}

				// radlink writes 0 (as '/RAD_TIME_STAMP:0'), lld-link and link.exe write a hash of the image.
				link_settings = gb_string_append_fmt(link_settings, " /BREPRO");

				// Folding identical procedures is expensive for overlays and confuses the debugger.
				if (build_context.ODIN_DEBUG || build_context.procedure_overlays || verify_image.len != 0) {
					link_settings = gb_string_appendc(link_settings, " /OPT:NOICF");
				}
			}

			if (build_context.windows_sdk_root.len > 0) {
				link_settings = gb_string_appendc(link_settings, " /winsysroot:");
				link_settings = append_quoted(link_settings, build_context.windows_sdk_root);
			}

			if (build_context.ODIN_DEBUG) {
				link_settings = gb_string_append_fmt(link_settings, " /DEBUG");
				if (build_context.metrics.os == TargetOs_uefi && build_context.linker_choice == Linker_lld) {
					link_settings = gb_string_append_fmt(link_settings, " /ignore:longsections");
				}
			}

			gbString object_files = gb_string_make(heap_allocator(), "");
			defer (gb_string_free(object_files));
			for (String const &object_path : gen->output_object_paths) {
				object_files = append_quoted(object_files, object_path);
				object_files = gb_string_appendc(object_files, " ");
			}

			gbString lld_lto_flags = gb_string_make(heap_allocator(), "");
			defer (gb_string_free(lld_lto_flags));
			if (build_context.lto_kind != LTO_None) {
				lld_lto_flags = gb_string_append_fmt(lld_lto_flags, "/opt:lldltojobs=%d ", build_context.thread_count);
				lld_lto_flags = gb_string_append_fmt(lld_lto_flags, "/opt:lldlto=%d ", linker_lto_optimization_level());
			}

			String res_path = {};
			String rc_path  = {};
			defer (gb_free(heap_allocator(), res_path.text));
			defer (gb_free(heap_allocator(), rc_path.text));

			if (build_context.has_resource) {
				rc_path  = quote_path(heap_allocator(), build_context.build_paths[BuildPath_RC]);

				if (build_context.build_paths[BuildPath_RC].basename == "")  {
					res_path = quote_path(heap_allocator(), build_context.build_paths[BuildPath_RES]);
					debugf("Using precompiled resource %.*s\n", LIT(res_path));
				} else {
					res_path = quote_arg(heap_allocator(), build_temp_file(str_lit("resource.res")));
					debugf("Compiling resource %.*s\n", LIT(res_path));

					String rc_exe = {};
					LinkTool resource_compiler;
				#if defined(GB_SYSTEM_WINDOWS)
					resource_compiler = LinkTool_rc;
				#else
					resource_compiler = LinkTool_llvm_rc;
				#endif
					if (!link_tool_require(&build_context, resource_compiler, &rc_exe)) {
						return 1;
					}
					result = system_exec_command_line_app("resource compiler",
						"%.*s /nologo /fo %.*s %.*s",
						LIT(rc_exe),
						LIT(res_path),
						LIT(rc_path)
					);

					if (result) {
						return result;
					}
				}
			}

			String quoted_output = quote_arg(temporary_allocator(), output_filename);

			switch (build_context.linker_choice) {
			case Linker_lld:
				{
					String quoted_linker = {};
					if (!link_tool_require(&build_context, LinkTool_lld_link, &quoted_linker)) {
						return 1;
					}
					if (build_context.build_mode == BuildMode_StaticLibrary) {
						result = system_exec_msvc_linker_app("lld-link",
							"%.*s /lib /nologo %s -OUT:%.*s %.*s %.*s %.*s %s",
							LIT(quoted_linker), object_files, LIT(quoted_output),
							lib_paths_len, link_settings,
							LIT(build_context.link_flags),
							LIT(build_context.extra_linker_flags),
							lib_str
						);
						if (result) {
							return result;
						}
						break;
					}
					result = system_exec_msvc_linker_app("lld-link",
						"%.*s %s %.*s -OUT:%.*s %s "
						"/nologo /incremental:no /opt:ref /subsystem:%.*s "
						"%.*s "
						"%.*s "
						"%s "
						"%s "
						"",
						LIT(quoted_linker), object_files, LIT(res_path), LIT(quoted_output),
						link_settings,
						LIT(windows_subsystem_names[build_context.ODIN_WINDOWS_SUBSYSTEM]),
						LIT(build_context.link_flags),
						LIT(build_context.extra_linker_flags),
						lib_str,
						lld_lto_flags
					);

					if (result) {
						return result;
					}
					break;
				}
			case Linker_msvc: {
				LinkTool linker = LinkTool_msvc_link;
				if (build_context.build_mode == BuildMode_StaticLibrary) {
					linker = LinkTool_msvc_lib;
				} else {
					if (build_context.build_mode == BuildMode_Executable) {
						link_settings = gb_string_append_fmt(link_settings, " /NOIMPLIB /NOEXP");
					}
					link_settings = gb_string_append_fmt(link_settings, " /incremental:no /opt:ref");
				}

				String quoted_linker = {};
				if (!link_tool_require(&build_context, linker, &quoted_linker)) {
					return 1;
				}
				result = system_exec_msvc_linker_app("msvc-link",
					"%.*s %s %.*s -OUT:%.*s %s "
					"/nologo /subsystem:%.*s "
					"%.*s "
					"%.*s "
					"%s "
					"",
					LIT(quoted_linker), object_files, LIT(res_path), LIT(quoted_output),
					link_settings,
					LIT(windows_subsystem_names[build_context.ODIN_WINDOWS_SUBSYSTEM]),
					LIT(build_context.link_flags),
					LIT(build_context.extra_linker_flags),
					lib_str
				);

				if (result) {
					return result;
				}
				break;
			}

			default: { // radlink
				String quoted_linker = {};
				if (!link_tool_require(&build_context, LinkTool_radlink, &quoted_linker)) {
					return 1;
				}
				result = system_exec_msvc_linker_app("msvc-rad-link",
					"%.*s %s %.*s -OUT:%.*s %s "
					"/nologo /incremental:no /opt:ref /subsystem:%.*s "
					"%.*s "
					"%.*s "
					"%s "
					"",
					LIT(quoted_linker), object_files, LIT(res_path), LIT(quoted_output),
					link_settings,
					LIT(windows_subsystem_names[build_context.ODIN_WINDOWS_SUBSYSTEM]),
					LIT(build_context.link_flags),
					LIT(build_context.extra_linker_flags),
					lib_str
				);

				if (result) {
					return result;
				}
				break;

			}
			}
		} else {

			timings_start_section(timings, section_name);

			int const ODIN_ANDROID_API_LEVEL = build_context.ODIN_ANDROID_API_LEVEL;

			String ODIN_ANDROID_NDK_TOOLCHAIN           = build_context.ODIN_ANDROID_NDK_TOOLCHAIN;
			String ODIN_ANDROID_NDK_TOOLCHAIN_LIB       = build_context.ODIN_ANDROID_NDK_TOOLCHAIN_LIB;
			String ODIN_ANDROID_NDK_TOOLCHAIN_LIB_LEVEL = build_context.ODIN_ANDROID_NDK_TOOLCHAIN_LIB_LEVEL;
			String ODIN_ANDROID_NDK_TOOLCHAIN_SYSROOT   = build_context.ODIN_ANDROID_NDK_TOOLCHAIN_SYSROOT;

			// Link using `clang`, unless overridden by `ODIN_CLANG_PATH` environment variable.
			bool has_odin_clang_path_env = gb_get_env("ODIN_CLANG_PATH", permanent_allocator()) != nullptr;
			const char *clang_path = cast(char const *)quote_arg(permanent_allocator(), link_tool_path(&build_context, LinkTool_clang)).text;

			gbString lib_str = gb_string_make(heap_allocator(), "");
			defer (gb_string_free(lib_str));

			Array<String> shared_libraries = array_make<String>(heap_allocator());
			defer (array_free(&shared_libraries));

			StringSet asm_files = {};
			string_set_init(&asm_files, 64);
			defer (string_set_destroy(&asm_files));

			StringSet min_libs_set = {};
			string_set_init(&min_libs_set, 64);
			defer (string_set_destroy(&min_libs_set));

			String prev_lib = {};

			for (Entity *e : gen->foreign_libraries) {
				GB_ASSERT(e->kind == Entity_LibraryName);
				// NOTE(bill): Add these before the linking values
				String extra_linker_flags = string_trim_whitespace(e->LibraryName.extra_linker_flags);
				if (extra_linker_flags.len != 0) {
					lib_str = gb_string_append_fmt(lib_str, " %.*s", LIT(extra_linker_flags));
				}

				if (build_context.metrics.os == TargetOs_darwin) {
					// Print frameworks first
					for (String lib : e->LibraryName.paths) {
						if (lib.len == 0) {
							continue;
						}
						if (string_ends_with(lib, str_lit(".framework"))) {
							if (string_set_update(&min_libs_set, lib)) {
								continue;
							}

							String lib_name = lib;
							lib_name = remove_extension_from_path(lib_name);
							lib_str = gb_string_appendc(lib_str, " -framework ");
							lib_str = append_quoted(lib_str, lib_name);
							lib_str = gb_string_appendc(lib_str, " ");
						}
					}
				}

				for (String lib : e->LibraryName.paths) {
					if (lib.len == 0) {
						continue;
					}
					if (has_asm_extension(lib)) {
						if (string_set_update(&asm_files, lib)) {
							continue; // already handled
						}
						String asm_file = lib;
						String filename = filename_without_directory(asm_file);
						gbString obj_name = gb_string_make(temporary_allocator(), "");
						obj_name = gb_string_append_length(obj_name, filename.text, filename.len);

						// NOTE(bill): Numbered in the (sorted) order of the foreign libraries and not by an address
						obj_name = gb_string_append_fmt(obj_name, "-%td.o", asm_files.entries.count);
						String obj_file = build_temp_file(make_string(cast(u8 *)obj_name, gb_string_length(obj_name)));

						String obj_format;
						if (build_context.metrics.ptr_size == 8) {
							if (is_osx) {
								obj_format = str_lit("macho64");
							} else {
								obj_format = str_lit("elf64");
							}
						} else {
							GB_ASSERT(build_context.metrics.ptr_size == 4);
							if (is_osx) {
								obj_format = str_lit("macho32");
							} else {
								obj_format = str_lit("elf32");
							}
						}

						String quoted_asm = quote_arg(temporary_allocator(), asm_file);
						String quoted_obj = quote_arg(temporary_allocator(), obj_file);
						LinkTool assembler = LinkTool_nasm;
						if (build_context.metrics.arch == TargetArch_riscv64 || (!is_osx && build_context.metrics.arch == TargetArch_arm64)) {
							assembler = LinkTool_clang;
						} else if (is_osx) {
							assembler = LinkTool_as;
						}
						String assembler_path = {};
						if (!link_tool_require(&build_context, assembler, &assembler_path)) {
							return 1;
						}
						if (build_context.metrics.arch == TargetArch_riscv64) {
							result = system_exec_command_line_app("clang",
								"%.*s %.*s "
								"-c -o %.*s "
								"-target %.*s -march=rv64gc "
								"%.*s "
								"",
								LIT(assembler_path),
								LIT(quoted_asm),
								LIT(quoted_obj),
								LIT(build_context.metrics.target_triplet),
								LIT(build_context.extra_assembler_flags)
							);
						} else if (is_osx) {
							// `as` comes with MacOS.
							result = system_exec_command_line_app("as",
								"%.*s %.*s "
								"-o %.*s "
								"%.*s "
								"",
								LIT(assembler_path),
								LIT(quoted_asm),
								LIT(quoted_obj),
								LIT(build_context.extra_assembler_flags)
							);
						} else if (build_context.metrics.arch == TargetArch_arm64) {
							result = system_exec_command_line_app("clang",
								"%.*s %.*s "
								"-c -o %.*s "
								"-target %.*s "
								"%.*s "
								"",
								LIT(assembler_path),
								LIT(quoted_asm),
								LIT(quoted_obj),
								LIT(build_context.metrics.target_triplet),
								LIT(build_context.extra_assembler_flags)
							);
						} else {
							// Note(Jeroen): nasm is not bundled on unix-likes, `link_tool_require` checks for it.
							// Shipping binaries on unix-likes gets into the weird territorry of
							// "which version of glibc" is it linked with.
							result = system_exec_command_line_app("nasm",
								"%.*s %.*s "
								"-f %.*s "
								"-o %.*s "
								"%.*s "
								"",
								LIT(assembler_path),
								LIT(quoted_asm),
								LIT(obj_format),
								LIT(quoted_obj),
								LIT(build_context.extra_assembler_flags)
							);
						}
						if (result) {
							return result;
						}
						array_add(&gen->output_object_paths, obj_file);
					} else {
						bool short_circuit = false;
						if (string_ends_with(lib, str_lit(".framework"))) {
							short_circuit = true;
						} else if (string_ends_with(lib, str_lit(".dylib"))) {
							short_circuit = true;
						} else if (string_ends_with(lib, str_lit(".so"))) {
							short_circuit = true;
						} else if (e->LibraryName.ignore_duplicates) {
							short_circuit = true;
						}

						if (string_set_update(&min_libs_set, lib) && (build_context.min_link_libs || short_circuit)) {
							continue;
						}

						if (prev_lib == lib) {
							continue;
						}
						prev_lib = lib;

						// Do not add libc again, this is added later already, and omitted with
						// the `-no-crt` flag, not skipping here would cause duplicate library
						// warnings when linking on darwin and might link libc silently even with `-no-crt`.
						if (lib == str_lit("System.framework") || lib == str_lit("System") || lib == str_lit("c")) {
							continue;
						}

						if (build_context.metrics.os == TargetOs_darwin) {
							if (string_ends_with(lib, str_lit(".framework"))) {
								// framework thingie
								String lib_name = lib;
								lib_name = remove_extension_from_path(lib_name);
								lib_str = gb_string_appendc(lib_str, " -framework ");
								lib_str = append_quoted(lib_str, lib_name);
								lib_str = gb_string_appendc(lib_str, " ");
							} else if (string_ends_with(lib, str_lit(".a")) || string_ends_with(lib, str_lit(".o")) || string_ends_with(lib, str_lit(".dylib"))) {
								// For:
								// object
								// dynamic lib
								// static libs, absolute full path relative to the file in which the lib was imported from
								// `system:libfoo.dylib`, searched for as `-lfoo`
								bool has_dir = string_contains_char(lib, '/') || string_contains_char(lib, '\\');
								String name = remove_extension_from_path(lib);
								if (!has_dir && string_ends_with(lib, str_lit(".dylib")) && string_starts_with(name, str_lit("lib"))) {
									lib_str = gb_string_appendc(lib_str, " -l");
									lib_str = append_quoted(lib_str, substring(name, 3, name.len));
									lib_str = gb_string_appendc(lib_str, " ");
								} else {
									lib_str = gb_string_appendc(lib_str, " ");
									lib_str = append_quoted(lib_str, lib);
									lib_str = gb_string_appendc(lib_str, " ");
								}
							} else {
								// dynamic or static system lib, just link regularly searching system library paths
								lib_str = gb_string_appendc(lib_str, " -l");
								lib_str = append_quoted(lib_str, lib);
								lib_str = gb_string_appendc(lib_str, " ");
							}
						} else {
							// NOTE(vassvik): static libraries (.a files) in linux can be linked to directly using the full path,
							//                since those are statically linked to at link time. shared libraries (.so) has to be
							//                available at runtime wherever the executable is run, so we make require those to be
							//                local to the executable (unless the system collection is used, in which case we search
							//                the system library paths for the library file).
							bool is_static = string_ends_with(lib, str_lit(".a")) || string_ends_with(lib, str_lit(".o"));
							bool is_shared = string_ends_with(lib, str_lit(".so")) || string_contains_string(lib, str_lit(".so."));
							bool has_dir = string_contains_char(lib, '/') || string_contains_char(lib, '\\');
							// NOTE(jeroen): Archives are passed by path. Shared libraries are passed as `-L<dir>
							// -l:<name>`, so `DT_NEEDED` is a bare file name whichever host links them.
							if (is_static && has_dir) {
								lib_str = gb_string_appendc(lib_str, " ");
								lib_str = append_quoted(lib_str, lib);
								lib_str = gb_string_appendc(lib_str, " ");
							} else if (is_shared && has_dir) {
								String dir  = directory_from_path(lib);
								String name = filename_without_directory(lib);
								if (dir.len == 0) {
									dir = str_lit("/");
								}
								lib_str = gb_string_appendc(lib_str, " -L");
								lib_str = append_quoted(lib_str, dir);
								lib_str = gb_string_appendc(lib_str, " -l:");
								lib_str = append_quoted(lib_str, name);
								lib_str = gb_string_appendc(lib_str, " ");
								array_add(&shared_libraries, lib);
							} else if (is_static || is_shared) {
								lib_str = gb_string_appendc(lib_str, " -l:");
								lib_str = append_quoted(lib_str, lib);
								lib_str = gb_string_appendc(lib_str, " ");
							} else {
								// dynamic or static system lib, just link regularly searching system library paths
								lib_str = gb_string_appendc(lib_str, " -l");
								lib_str = append_quoted(lib_str, lib);
								lib_str = gb_string_appendc(lib_str, " ");
							}
						}
					}
				}
			}

			gbString object_files = gb_string_make(heap_allocator(), "");
			defer (gb_string_free(object_files));


			// NOTE(bill): Android's `ANativeActivity_onCreate` now comes from `core:sys/android/native_app_glue`, and only
			// when a program imports it. Programs using SDL, raylib or their own activity no longer get the NDK's C glue.

			for (String object_path : gen->output_object_paths) {
				object_files = append_quoted(object_files, object_path);
				object_files = gb_string_appendc(object_files, " ");
			}

			gbString link_settings = gb_string_make_reserve(heap_allocator(), 32);

			if (build_context.no_crt) {
				link_settings = gb_string_append_fmt(link_settings, "-nostdlib ");
			}

			if (build_context.build_mode == BuildMode_StaticLibrary) {
				TIME_SECTION("Static Library Creation");

				String ar = {};
				if (!link_tool_require(&build_context, LinkTool_ar, &ar)) {
					return 1;
				}
				String quoted_output = quote_arg(temporary_allocator(), output_filename);
				result = system_exec_command_line_app("ar", "%.*s rcs %.*s %s", LIT(ar), LIT(quoted_output), object_files);
				if (result) {
					return result;
				}

				return result;
			}

			// NOTE(dweiler): We use clang as a frontend for the linker as there are
			// other runtime and compiler support libraries that need to be linked in
			// very specific orders such as libgcc_s, ld-linux-so, unwind, etc.
			// These are not always typically inside /lib, /lib64, or /usr versions
			// of that, e.g libgcc.a is in /usr/lib/gcc/{version}, and can vary on
			// the distribution of Linux even. The gcc or clang specs is the only
			// reliable way to query this information to call ld directly.
			if (build_context.build_mode == BuildMode_DynamicLibrary) {
				// NOTE(dweiler): Let the frontend know we're building a shared library
				// so it doesn't generate symbols which cannot be relocated.
				link_settings = gb_string_appendc(link_settings, "-shared ");

				// NOTE(dweiler): _odin_entry_point must be called at initialization
				// time of the shared object, similarly, _odin_exit_point must be called
				// at deinitialization. We can pass both -init and -fini to the linker by
				// using a comma separated list of arguments to -Wl.
				//
				// This previously used ld but ld cannot actually build a shared library
				// correctly this way since all the other dependencies provided implicitly
				// by the compiler frontend are still needed and most of the command
				// line arguments prepared previously are incompatible with ld.
				if (build_context.metrics.os == TargetOs_darwin) {
					link_settings = gb_string_appendc(link_settings, "-Wl,-init,__odin_entry_point ");
					// NOTE(weshardee): __odin_exit_point should also be added, but -fini
					// does not exist on MacOS
				} else {
					link_settings = gb_string_appendc(link_settings, "-Wl,-init,_odin_entry_point ");
					link_settings = gb_string_appendc(link_settings, "-Wl,-fini,_odin_exit_point ");
				}
			} else if (is_android) {
				// Always shared even in android!
				link_settings = gb_string_appendc(link_settings, "-shared ");
			}

			if (build_context.build_mode == BuildMode_Executable && build_context.reloc_mode == RelocMode_PIC) {
				if (build_context.metrics.os == TargetOs_linux) {
					// Linux does not enable PIE by default but required for ASLR
					link_settings = gb_string_appendc(link_settings, "-pie ");
				} else {
					// Do not disable PIE, let the linker choose. (most likely you want it enabled)
				}
			} else if (build_context.build_mode != BuildMode_DynamicLibrary) {
				if (build_context.metrics.os != TargetOs_openbsd
					&& build_context.metrics.os != TargetOs_darwin
					&& build_context.metrics.arch != TargetArch_riscv64
					&& !is_android
				) {
					// OpenBSD defaults to PIE executable, do not pass -no-pie for it.
					link_settings = gb_string_appendc(link_settings, "-no-pie ");
				}
			}

			gbString platform_lib_str = gb_string_make(heap_allocator(), "");
			defer (gb_string_free(platform_lib_str));
			if (build_context.metrics.os == TargetOs_darwin) {
				// Get the SDK path.
				gbString darwin_sdk_path = gb_string_make(temporary_allocator(), "");

				char const* darwin_platform_name  = "MacOSX";
				char const* darwin_xcrun_sdk_name = "macosx";
				char const* darwin_min_version_id = "macosx";

				const char* original_clang_path = clang_path;

				// NOTE(harold): We set the clang_path to run through xcrun because otherwise it complaints about the the sysroot
				//               being set to 'MacOSX' even though we've set the sysroot to the correct SDK (-Wincompatible-sysroot).
				//               This is because it is likely not using the SDK's toolchain Apple Clang but another one installed in the system.
				switch (selected_subtarget) {
				case Subtarget_iPhone:
					darwin_platform_name  = "iPhoneOS";
					darwin_xcrun_sdk_name = "iphoneos";
					darwin_min_version_id = "ios";
					if (!has_odin_clang_path_env) {
						clang_path = "xcrun --sdk iphoneos clang";
					}
					break;
				case Subtarget_iPhoneSimulator:
					darwin_platform_name  = "iPhoneSimulator";
					darwin_xcrun_sdk_name = "iphonesimulator";
					darwin_min_version_id = "ios-simulator";
					if (!has_odin_clang_path_env) {
						clang_path = "xcrun --sdk iphonesimulator clang";
					}
					break;
				}

				gbString darwin_find_sdk_cmd = gb_string_make(temporary_allocator(), "");
				darwin_find_sdk_cmd = gb_string_append_fmt(darwin_find_sdk_cmd, "xcrun --sdk %s --show-sdk-path", darwin_xcrun_sdk_name);

				bool sdk_found = find_in_search_path(str_lit("xcrun")).len > 0 && system_exec_command_line_app_output(darwin_find_sdk_cmd, &darwin_sdk_path);
				if (sdk_found) {
					// Trim the trailing newline.
					darwin_sdk_path = gb_string_trim_space(darwin_sdk_path);
					sdk_found = gb_string_length(darwin_sdk_path) > 0;
				}
				if (!sdk_found) {

					// Fallback to default clang, since `xcrun --sdk` did not work.
					clang_path = original_clang_path;

					// Best-effort fallback to known locations
					gb_string_clear(darwin_sdk_path);
					darwin_sdk_path = gb_string_append_fmt(darwin_sdk_path, "/Library/Developer/CommandLineTools/SDKs/%s.sdk", darwin_platform_name);

					if (!path_is_directory(make_string_c(darwin_sdk_path))) {
						gb_string_clear(darwin_sdk_path);
						darwin_sdk_path = gb_string_append_fmt(darwin_sdk_path, "/Applications/Xcode.app/Contents/Developer/Platforms/%s.platform/Developer/SDKs/%s.sdk", darwin_platform_name, darwin_platform_name);

						if (!path_is_directory(make_string_c(darwin_sdk_path))) {
							gb_printf_err("Failed to find %s SDK\n", darwin_platform_name);
							return -1;
						}
					}
				}
				platform_lib_str = gb_string_appendc(platform_lib_str, "--sysroot ");
				platform_lib_str = append_quoted(platform_lib_str, make_string(cast(u8 *)darwin_sdk_path, gb_string_length(darwin_sdk_path)));
				platform_lib_str = gb_string_appendc(platform_lib_str, " ");

				platform_lib_str = gb_string_appendc(platform_lib_str, "-L/usr/local/lib ");

				// Homebrew's default library path, checking if it exists to avoid linking warnings.
				if (gb_file_exists("/opt/homebrew/lib")) {
					platform_lib_str = gb_string_appendc(platform_lib_str, "-L/opt/homebrew/lib ");
				}

				// MacPort's default library path, checking if it exists to avoid linking warnings.
				if (gb_file_exists("/opt/local/lib")) {
					platform_lib_str = gb_string_appendc(platform_lib_str, "-L/opt/local/lib ");
				}

				// Only specify this flag if the user has given a minimum version to target.
				// This will cause warnings to show up for mismatched libraries.
				// NOTE(harold): For device subtargets we have to explicitly set the default version to
				//               avoid the same warning since we configure our own minimum version when compiling for devices.
				if (build_context.minimum_os_version_string_given || selected_subtarget != Subtarget_Default) {
					link_settings = gb_string_append_fmt(link_settings, "-m%s-version-min=%.*s ", darwin_min_version_id, LIT(build_context.minimum_os_version_string));
				}

				if (build_context.build_mode != BuildMode_DynamicLibrary) {
					// This points the linker to where the entry point is
					link_settings = gb_string_appendc(link_settings, "-e _main ");
				}
			} else if (build_context.metrics.os == TargetOs_freebsd) {
				if (build_context.sanitizer_flags & (SanitizerFlag_Address | SanitizerFlag_Memory)) {
					// It's imperative that `pthread` is linked before `libc`,
					// otherwise ASan/MSan will be unable to call `pthread_key_create`
					// because FreeBSD's `libthr` implementation of `pthread`
					// needs to replace the relevant stubs first.
					//
					// (Presumably TSan implements its own `pthread` interface,
					//  which is why it isn't required.)
					//
					// See: https://reviews.llvm.org/D39254
					platform_lib_str = gb_string_appendc(platform_lib_str, "-lpthread ");
				}
				// FreeBSD pkg installs third-party shared libraries in /usr/local/lib.
				platform_lib_str = gb_string_appendc(platform_lib_str, "-Wl,-L/usr/local/lib ");
			} else if (build_context.metrics.os == TargetOs_openbsd) {
				// OpenBSD ports install shared libraries in /usr/local/lib. Also, we must explicitly link libpthread.
				platform_lib_str = gb_string_appendc(platform_lib_str, "-lpthread -Wl,-L/usr/local/lib ");
				// Until the LLVM back-end can be adapted to emit endbr64 instructions on amd64, we
				// need to pass -z nobtcfi in order to allow the resulting program to run under
				// OpenBSD 7.4 and newer. Once support is added at compile time, this can be dropped.
				platform_lib_str = gb_string_appendc(platform_lib_str, "-Wl,-z,nobtcfi ");
			} else if (build_context.metrics.os == TargetOs_linux) {
				// required for RELRO
				platform_lib_str = gb_string_appendc(platform_lib_str, "-Wl,-z,now -Wl,-z,relro ");

				if (glibc_has_own_start()) {
					// NOTE(bill): Odin's own `_start` replaces the host's `Scrt1.o`, see glibc.cpp
					link_settings = gb_string_appendc(link_settings, "-nostartfiles ");
				}

				if (glibc_version_is_given()) {
					// NOTE(bill): the link sees glibc through stub libraries for the floor, see glibc.cpp. The host's other
					// shared libraries can need newer glibc versions than the stubs have, which is for the system that runs the program
					String stubs = glibc_write_stub_libraries();
					if (stubs.len == 0) {
						return 1;
					}
					platform_lib_str = gb_string_appendc(platform_lib_str, "-L");
					platform_lib_str = append_quoted(platform_lib_str, stubs);
					platform_lib_str = gb_string_appendc(platform_lib_str, " -Wl,--allow-shlib-undefined ");

					if (build_context.minimum_glibc_version < 23600) {
						// NOTE(bill): packed relative relocations need `GLIBC_ABI_DT_RELR`, which is glibc 2.36's
						platform_lib_str = gb_string_appendc(platform_lib_str, "-Wl,-z,nopack-relative-relocs ");
					}
				}

				if (build_context.chain_loader) {
					// NOTE(bill): no PT_INTERP: the kernel starts the executable at the compiler's own `_start`,
					// which maps the system's dynamic loader itself (base/runtime/entry_chain_loader_linux.odin).
					// The shared libraries are linked as usual, which leaves dynamic relocations for the runtime to resolve,
					// apart from copy relocations, which the loader applies
					platform_lib_str = gb_string_appendc(platform_lib_str, "-Wl,--no-dynamic-linker ");
				}
			}

			if (is_android) {
				GB_ASSERT(ODIN_ANDROID_NDK_TOOLCHAIN_LIB.len != 0);
				GB_ASSERT(ODIN_ANDROID_NDK_TOOLCHAIN_LIB_LEVEL.len != 0);
				GB_ASSERT(ODIN_ANDROID_NDK_TOOLCHAIN_SYSROOT.len != 0);

				gbString android_lib_dir = gb_string_make(temporary_allocator(), "-L");
				android_lib_dir = gb_string_append_length(android_lib_dir, ODIN_ANDROID_NDK_TOOLCHAIN_SYSROOT.text, ODIN_ANDROID_NDK_TOOLCHAIN_SYSROOT.len);
				android_lib_dir = gb_string_appendc(android_lib_dir, "usr/lib/");
				android_lib_dir = gb_string_append_length(android_lib_dir, ODIN_ANDROID_NDK_TOOLCHAIN_LIB.text, ODIN_ANDROID_NDK_TOOLCHAIN_LIB.len);
				android_lib_dir = gb_string_append_fmt(android_lib_dir, "/%d", ODIN_ANDROID_API_LEVEL);
				platform_lib_str = append_quoted(platform_lib_str, make_string(cast(u8 *)android_lib_dir, gb_string_length(android_lib_dir)));
				platform_lib_str = gb_string_appendc(platform_lib_str, " ");

				platform_lib_str = gb_string_appendc(platform_lib_str, "-landroid ");
				platform_lib_str = gb_string_appendc(platform_lib_str, "-llog ");

				platform_lib_str = append_quoted(platform_lib_str, concatenate_strings(temporary_allocator(), str_lit("--sysroot="), ODIN_ANDROID_NDK_TOOLCHAIN_SYSROOT));
				platform_lib_str = gb_string_appendc(platform_lib_str, " ");

				// NOTE(bill): To match the NDK's own build systems.
				// A symbol missing at the target API level is a link error rather than a failure when the device loads the library.
				// `-extra-linker-flags:"-Wl,-z,undefs"` turns this off.
				platform_lib_str = gb_string_appendc(platform_lib_str, "-Wl,--no-undefined ");
			}

			if (!build_context.no_rpath) {
				// Set the rpath to the $ORIGIN/@loader_path (the path of the executable),
				// so that dynamic libraries are looked for at that path.
				if (build_context.metrics.os == TargetOs_darwin) {
					link_settings = gb_string_appendc(link_settings, "-Wl,-rpath,@loader_path ");
				} else {
					if (is_android) {
						// ignore
					} else {
						link_settings = gb_string_appendc(link_settings, "-Wl,-rpath,$ORIGIN ");
					}
				}
			}

			if (!build_context.no_crt) {
				lib_str = gb_string_appendc(lib_str, "-lm ");
				if (build_context.metrics.os == TargetOs_darwin) {
					// NOTE: adding this causes a warning about duplicate libraries, I think it is
					// automatically assumed/added by clang when you don't do `-nostdlib`.
					// lib_str = gb_string_appendc(lib_str, "-lSystem ");
				} else {
					lib_str = gb_string_appendc(lib_str, "-lc ");
				}
			}

			gbString link_command_line = gb_string_make(heap_allocator(), "");
			defer (gb_string_free(link_command_line));

			if (is_android) {
				String android_clang = {};
				if (!link_tool_require(&build_context, LinkTool_android_clang, &android_clang)) {
					return 1;
				}
				link_command_line = gb_string_append_length(link_command_line, android_clang.text, android_clang.len);
				link_command_line = gb_string_append_fmt(link_command_line, " --target=%.*s%d ", LIT(build_context.metrics.target_triplet),  ODIN_ANDROID_API_LEVEL);
			} else {
				if (!link_tool_require(&build_context, LinkTool_clang)) {
					return 1;
				}
				link_command_line = gb_string_appendc(link_command_line, clang_path);
			}
			link_command_line = gb_string_appendc(link_command_line, " -Wno-unused-command-line-argument ");

			if (build_context.lto_kind != LTO_None) {
				link_command_line = gb_string_appendc(link_command_line, " -flto=thin");
				link_command_line = gb_string_append_fmt(link_command_line, " -flto-jobs=%d ", build_context.thread_count);
				link_command_line = gb_string_append_fmt(link_command_line, " -O%d ", linker_lto_optimization_level());

				if (build_context.ODIN_DEBUG) {
					link_command_line = gb_string_appendc(link_command_line, " -g ");
				}

				if (is_osx && !build_context.minimum_os_version_string_given) {
					link_command_line = gb_string_appendc(link_command_line, " -Wno-override-module ");
				}
			}

			link_command_line = gb_string_appendc(link_command_line, object_files);
			link_command_line = gb_string_appendc(link_command_line, " -o ");
			link_command_line = append_quoted(link_command_line, output_filename);
			link_command_line = gb_string_appendc(link_command_line, " ");
			link_command_line = gb_string_append_fmt(link_command_line, " %s ", platform_lib_str);
			link_command_line = gb_string_append_fmt(link_command_line, " %s ", lib_str);
			link_command_line = gb_string_append_fmt(link_command_line, " %.*s ", LIT(build_context.link_flags));
			link_command_line = gb_string_append_fmt(link_command_line, " %.*s ", LIT(build_context.extra_linker_flags));
			link_command_line = gb_string_append_fmt(link_command_line, " %s ", link_settings);


			if (is_android) {
				TIME_SECTION("Linking");
			}

			if (build_context.linker_choice == Linker_lld) {
				if (!link_tool_require(&build_context, is_osx ? LinkTool_ld64_lld : LinkTool_ld_lld)) {
					return 1;
				}
				link_command_line = gb_string_append_fmt(link_command_line, " -fuse-ld=lld");
				result = system_exec_command_line_app("lld-link", "%s", link_command_line);
			} else if (build_context.linker_choice == Linker_mold) {
				if (!link_tool_require(&build_context, LinkTool_mold)) {
					return 1;
				}
				link_command_line = gb_string_append_fmt(link_command_line, " -fuse-ld=mold");
				result = system_exec_command_line_app("mold-link", "%s", link_command_line);
			} else {
				result = system_exec_command_line_app("ld-link", "%s", link_command_line);
			}

			if (result) {
				// NOTE(bill): on i386 and arm32, `core:sys/posix` and `core:c/libc` link glibc's names for its 64-bit time
				// functions, such as `__stat64_time64`, which musl names differently
				String triple = {};
				if (build_context.metrics.os == TargetOs_linux && !is_android &&
				    (build_context.metrics.arch == TargetArch_i386 || build_context.metrics.arch == TargetArch_arm32) &&
				    clang_links_for_musl(&build_context, &triple)) {
					gb_printf_err("32-bit musl is not supported: clang links for %.*s, but core:sys/posix and core:c/libc link glibc's 64-bit time functions\n", LIT(triple));
				}
				return result;
			}

			if (glibc_version_is_given() && !build_context.print_linker_flags) {
				// NOTE(bill): the floor cannot change a shared library that ships with the program, but its vendor's glibc can be too new for it
				if (!global_ignore_warnings()) {
					bool libraries_ok = true;
					for (String lib : shared_libraries) {
						libraries_ok = glibc_check_versions(lib, true) && libraries_ok;
					}
					if (!libraries_ok && global_warnings_as_errors()) {
						return 1;
					}
				}
				// NOTE(bill): the pins only cover what Odin references
				// this also sees C code in archives and the toolchain's own libraries
				if (!glibc_check_versions(output_filename, false)) {
					return 1;
				}
			}

			if (is_osx && build_context.ODIN_DEBUG) {
				// NOTE: macOS links DWARF symbols dynamically. Dsymutil will map the stubs in the exe
				// to the symbols in the object file
				String dsymutil = {};
				if (!link_tool_require(&build_context, LinkTool_dsymutil, &dsymutil)) {
					return 1;
				}
				String quoted_output = quote_arg(temporary_allocator(), output_filename);
				result = system_exec_command_line_app("dsymutil", "%.*s %.*s", LIT(dsymutil), LIT(quoted_output));

				if (result) {
					return result;
				}

				// NOTE(bill): lldb runs the pretty printers of `base/runtime/odin_debugger.py` from the dSYM,
				// once the user sets `target.load-script-from-symbol-file`. lldb looks for the binary's name with
				// `.`, ` ` and `-` replaced by `_`, and `_` put before a Python keyword.
				String script = concatenate_strings(temporary_allocator(), odin_root_dir(), str_lit("base/runtime/odin_debugger.py"));
				if (gb_file_exists(alloc_cstring(temporary_allocator(), script))) {
					String name = copy_string(temporary_allocator(), filename_without_directory(output_filename));
					for (isize i = 0; i < name.len; i++) {
						switch (name.text[i]) {
						case '.':
						case ' ':
						case '-':
							name.text[i] = '_';
							break;
						}
					}
					gb_local_persist char const *keywords[] = {
						"False", "None", "True", "and", "as", "assert", "async", "await", "break", "class", "continue",
						"def", "del", "elif", "else", "except", "finally", "for", "from", "global", "if", "import", "in",
						"is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return", "try", "while", "with", "yield",
					};
					for (char const *keyword : keywords) {
						if (name == make_string_c(keyword)) {
							name = concatenate_strings(temporary_allocator(), str_lit("_"), name);
							break;
						}
					}

					String dir = concatenate_strings(temporary_allocator(), output_filename, str_lit(".dSYM/Contents/Resources/Python"));
					check_if_exists_directory_otherwise_create(dir);

					String dst = concatenate4_strings(temporary_allocator(), dir, str_lit("/"), name, str_lit(".py"));

					if (!gb_file_copy(alloc_cstring(temporary_allocator(), script), alloc_cstring(temporary_allocator(), dst), false)) {
						gb_printf_err("Warning: could not copy the debugger script into the dSYM, %.*s\n", LIT(dst));
					}
				}
			}
		}
	}

	return result;
}
