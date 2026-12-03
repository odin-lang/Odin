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
	if (build_context.keep_temp_files) {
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
	#if defined(GB_SYSTEM_WINDOWS)
		for (u32 attempt = 0; attempt < 1000; attempt++) {
			gbString candidate = gb_string_make(heap_allocator(), "");
			candidate = gb_string_append_length(candidate, base.text, base.len);
			candidate = gb_string_append_fmt(candidate, "%sodin-%lu-%u", sep, GetCurrentProcessId(), attempt);
			String s = make_string(cast(u8 *)candidate, gb_string_length(candidate));
			String16 wdir = string_to_win32_path(heap_allocator(), s);
			bool created = CreateDirectoryW(cast(wchar_t *)wdir.text, nullptr) != 0;
			DWORD err = GetLastError();
			if (created) {
				dir = copy_string(permanent_allocator(), s);
			}
			gb_free(heap_allocator(), wdir.text);
			gb_string_free(candidate);
			if (created || err != ERROR_ALREADY_EXISTS) {
				break;
			}
		}
	#else
		gbString candidate = gb_string_make(heap_allocator(), "");
		candidate = gb_string_append_length(candidate, base.text, base.len);
		candidate = gb_string_appendc(candidate, sep);
		candidate = gb_string_appendc(candidate, "odin-XXXXXX");
		if (mkdtemp(candidate) != nullptr) {
			dir = copy_string(permanent_allocator(), make_string_c(candidate));
		}
		gb_string_free(candidate);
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

gb_internal String windows_find_tool(String dir, String name) {
	if (dir.len > 0) {
		return concatenate_strings(temporary_allocator(), dir, name);
	}
#if !defined(GB_SYSTEM_WINDOWS)
	return name;
#else
	DWORD cap = GetEnvironmentVariableW(L"PATH", nullptr, 0);
	if (cap == 0) {
		return {};
	}
	wchar_t *wenv = gb_alloc_array(temporary_allocator(), wchar_t, cap);
	DWORD n = GetEnvironmentVariableW(L"PATH", wenv, cap);
	if (n == 0 || n >= cap) {
		return {};
	}
	String env = string16_to_string(temporary_allocator(), make_string16(cast(u16 *)wenv, n));
	while (env.len > 0) {
		isize end = 0;
		while (end < env.len && env[end] != ';') {
			end++;
		}
		String entry = substring(env, 0, end);
		env = substring(env, gb_min(end+1, env.len), env.len);
		if (entry.len >= 2 && entry[0] == '"' && entry[entry.len-1] == '"') {
			entry = substring(entry, 1, entry.len-1);
		}
		bool is_drive_absolute = entry.len >= 3 && entry[1] == ':' && (entry[2] == '\\' || entry[2] == '/');
		bool is_unc = entry.len >= 2 && (entry[0] == '\\' || entry[0] == '/') && (entry[1] == '\\' || entry[1] == '/');
		if (!is_drive_absolute && !is_unc) {
			continue;
		}
		String candidate = concatenate3_strings(temporary_allocator(), entry, str_lit("\\"), name);
		String16 wcandidate = string_to_win32_path(temporary_allocator(), candidate);
		DWORD attributes = GetFileAttributesW(cast(wchar_t *)wcandidate.text);
		if (attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
			return candidate;
		}
	}
	return {};
#endif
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

gb_internal i32 linker_stage(LinkerData *gen) {
	i32 result = 0;
	Timings *timings = &global_timings;

	String output_filename = path_to_string(heap_allocator(), build_context.build_paths[BuildPath_Output]);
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

		if (build_context.metrics.os == TargetOs_orca) {
			gbString orca_sdk_path = gb_string_make(temporary_allocator(), "");
			if (!system_exec_command_line_app_output("orca sdk-path", &orca_sdk_path)) {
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
	#if defined(GB_SYSTEM_WINDOWS)
		String wasm_ld_path = quote_arg(temporary_allocator(), concatenate_strings(temporary_allocator(), build_context.ODIN_ROOT, str_lit("\\bin\\wasm-ld")));
		result = system_exec_command_line_app("wasm-ld",
			"%.*s %s -o %.*s %.*s %.*s %s %s",
			LIT(wasm_ld_path),
			inputs, LIT(quoted_output), LIT(build_context.link_flags), LIT(build_context.extra_linker_flags),
			lib_str,
			extra_orca_flags);
	#else
		result = system_exec_command_line_app("wasm-ld",
			"wasm-ld %s -o %.*s %.*s %.*s %s %s",
			inputs, LIT(quoted_output),
			LIT(build_context.link_flags),
			LIT(build_context.extra_linker_flags),
			lib_str,
			extra_orca_flags);
	#endif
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
		String section_name = str_lit("rad-link");
		bool is_windows = build_context.metrics.os == TargetOs_windows || is_windows_cross;
	#else
		String section_name = str_lit("ld-link");
		bool is_windows = is_windows_cross;
	#endif

		bool is_osx = build_context.metrics.os == TargetOs_darwin;


		switch (build_context.linker_choice) {
		case Linker_Default:  break;
	#if defined(GB_SYSTEM_WINDOWS)
		case Linker_radlink:  section_name = str_lit("radlink"); break; // the default on Windows
	#endif
		case Linker_lld:      section_name = str_lit("lld-link"); break;
	#if defined(GB_SYSTEM_LINUX) || defined(GB_SYSTEM_FREEBSD) || defined(GB_SYSTEM_NETBSD)
		case Linker_mold:     section_name = str_lit("mold-link"); break;
	#endif
		case Linker_msvc:     section_name = str_lit("msvc-link"); break;
		default:
			gb_printf_err("'%.*s' linker is not supported on this platform\n", LIT(linker_choices[build_context.linker_choice]));
			return 1;
		}


		if (is_windows) {
			timings_start_section(timings, section_name);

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
							obj_name = gb_string_append_fmt(obj_name, "-%p.obj", asm_file.text);
							String obj_file = build_temp_file(make_string(cast(u8 *)obj_name, gb_string_length(obj_name)));

							String obj_format = str_lit("win64");
						#if defined(GB_ARCH_32_BIT)
							obj_format = str_lit("win32");
						#endif

						#if defined(GB_SYSTEM_WINDOWS)
							char nasm_path[4096] = {0};
							gb_snprintf(
								nasm_path,
								gb_count_of(nasm_path) - 1,
								"%.*s\\bin\\nasm\\windows\\nasm.exe",
								LIT(build_context.ODIN_ROOT)
							);
						#else
							const char *nasm_path = gb_get_env("ODIN_NASM_PATH", permanent_allocator());
							if (nasm_path == nullptr) {
								nasm_path = "nasm";
							}
						#endif
							String quoted_nasm = quote_arg(temporary_allocator(), make_string_c(nasm_path));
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

			if (build_context.build_paths[BuildPath_Symbols].name != "") {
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
				if (build_context.build_mode != BuildMode_StaticLibrary) {
					// NOTE(bill): `/opt:ref` would also fold identical functions, which is slow and confuses the debugger
					link_settings = gb_string_append_fmt(link_settings, " /OPT:NOICF");
				}
			}

			gbString object_files = gb_string_make(heap_allocator(), "");
			defer (gb_string_free(object_files));
			for (String const &object_path : gen->output_object_paths) {
				object_files = append_quoted(object_files, object_path);
				object_files = gb_string_appendc(object_files, " ");
			}

			String vs_exe_path = path_to_string(heap_allocator(), build_context.build_paths[BuildPath_VS_EXE]);
			defer (gb_free(heap_allocator(), vs_exe_path.text));

			String windows_sdk_bin_path = path_to_string(heap_allocator(), build_context.build_paths[BuildPath_Win_SDK_Bin_Path]);
			defer (gb_free(heap_allocator(), windows_sdk_bin_path.text));

			gbString lld_lto_flags = gb_string_make(heap_allocator(), "");
			defer (gb_string_free(lld_lto_flags));
			if (build_context.lto_kind != LTO_None) {
				lld_lto_flags = gb_string_append_fmt(lld_lto_flags, "/opt:lldltojobs=%d ", build_context.thread_count);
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

					String rc_exe_path = windows_find_tool(windows_sdk_bin_path, str_lit("rc.exe"));
					if (rc_exe_path.len == 0) {
						gb_printf_err("Could not find rc.exe in the Windows SDK or in an absolute PATH entry\n");
						return 1;
					}
					String rc_exe = quote_arg(temporary_allocator(), rc_exe_path);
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
				#if defined(GB_SYSTEM_WINDOWS)
					char linker_path[4096] = {0};
					gb_snprintf(
						linker_path,
						gb_count_of(linker_path) - 1,
						"%.*s\\bin\\lld-link",
						LIT(build_context.ODIN_ROOT)
					);
				#else
					const char *linker_path = gb_get_env("ODIN_LLD_PATH", permanent_allocator());
					if (linker_path == nullptr) {
						linker_path = "lld-link";
					}
				#endif
					String quoted_linker = quote_arg(temporary_allocator(), make_string_c(linker_path));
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
				String linker_name = str_lit("link.exe");
				switch (build_context.build_mode) {
				case BuildMode_Executable:
					link_settings = gb_string_append_fmt(link_settings, " /NOIMPLIB /NOEXP");
					break;
				}

				switch (build_context.build_mode) {
				case BuildMode_StaticLibrary:
					linker_name = str_lit("lib.exe");
					break;
				default:
					link_settings = gb_string_append_fmt(link_settings, " /incremental:no /opt:ref");
					break;
				}

				String linker_path = windows_find_tool(vs_exe_path, linker_name);
				if (linker_path.len == 0) {
					gb_printf_err("Could not find %.*s in Visual Studio or in an absolute PATH entry\n", LIT(linker_name));
					return 1;
				}
				String quoted_linker = quote_arg(temporary_allocator(), linker_path);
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
				String quoted_linker = quote_arg(temporary_allocator(), concatenate_strings(temporary_allocator(), build_context.ODIN_ROOT, str_lit("\\bin\\radlink")));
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
			const char* clang_path = gb_get_env("ODIN_CLANG_PATH", permanent_allocator());
			bool has_odin_clang_path_env = true;
			if (clang_path == NULL) {
			#if defined(GB_SYSTEM_WINDOWS)
				String found_clang = windows_find_tool({}, str_lit("clang.exe"));
				if (found_clang.len > 0) {
					clang_path = cast(char const *)quote_arg(permanent_allocator(), found_clang).text;
				}
			#else
				clang_path = "clang";
			#endif
				has_odin_clang_path_env = false;
			}

			gbString lib_str = gb_string_make(heap_allocator(), "");
			defer (gb_string_free(lib_str));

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
						obj_name = gb_string_append_fmt(obj_name, "-%p.o", asm_file.text);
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
						bool uses_clang = build_context.metrics.arch == TargetArch_riscv64 || (!is_osx && build_context.metrics.arch == TargetArch_arm64);
						if (uses_clang && clang_path == nullptr) {
							gb_printf_err("Could not find clang.exe in an absolute PATH entry; set ODIN_CLANG_PATH\n");
							return 1;
						}
						if (build_context.metrics.arch == TargetArch_riscv64) {
							result = system_exec_command_line_app("clang",
								"%s %.*s "
								"-c -o %.*s "
								"-target %.*s -march=rv64gc "
								"%.*s "
								"",
								clang_path,
								LIT(quoted_asm),
								LIT(quoted_obj),
								LIT(build_context.metrics.target_triplet),
								LIT(build_context.extra_assembler_flags)
							);
						} else if (is_osx) {
							// `as` comes with MacOS.
							result = system_exec_command_line_app("as",
								"as %.*s "
								"-o %.*s "
								"%.*s "
								"",
								LIT(quoted_asm),
								LIT(quoted_obj),
								LIT(build_context.extra_assembler_flags)
							);
						} else if (build_context.metrics.arch == TargetArch_arm64) {
							result = system_exec_command_line_app("clang",
								"%s %.*s "
								"-c -o %.*s "
								"-target %.*s "
								"%.*s "
								"",
								clang_path,
								LIT(quoted_asm),
								LIT(quoted_obj),
								LIT(build_context.metrics.target_triplet),
								LIT(build_context.extra_assembler_flags)
							);
						} else {
							// Note(bumbread): I'm assuming nasm is installed on the host machine.
							// Shipping binaries on unix-likes gets into the weird territorry of
							// "which version of glibc" is it linked with.
						#if defined(GB_SYSTEM_WINDOWS)
							String quoted_nasm = quote_arg(temporary_allocator(), concatenate_strings(temporary_allocator(), build_context.ODIN_ROOT, str_lit("\\bin\\nasm\\windows\\nasm.exe")));
						#else
							String quoted_nasm = str_lit("nasm");
						#endif
							result = system_exec_command_line_app("nasm",
								"%.*s %.*s "
								"-f %.*s "
								"-o %.*s "
								"%.*s "
								"",
								LIT(quoted_nasm),
								LIT(quoted_asm),
								LIT(obj_format),
								LIT(quoted_obj),
								LIT(build_context.extra_assembler_flags)
							);
							if (result) {
								gb_printf_err("executing `nasm` to assemble foreing import of %.*s failed.\n\tSuggestion: `nasm` does not ship with the compiler and should be installed with your system's package manager.\n", LIT(asm_file));
								return result;
							}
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

				gbString ar_command = gb_string_make(heap_allocator(), "");
				defer (gb_string_free(ar_command));

				ar_command = gb_string_appendc(ar_command, "ar rcs ");
				ar_command = append_quoted(ar_command, output_filename);
				ar_command = gb_string_appendc(ar_command, " ");
				ar_command = gb_string_appendc(ar_command, object_files);

				result = system_exec_command_line_app("ar", "%s", ar_command);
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

				bool sdk_found = system_exec_command_line_app_output(darwin_find_sdk_cmd, &darwin_sdk_path);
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
				link_command_line = append_quoted(link_command_line, concatenate_strings(temporary_allocator(), ODIN_ANDROID_NDK_TOOLCHAIN, str_lit("bin/clang")));
				link_command_line = gb_string_append_fmt(link_command_line, " --target=%.*s%d ", LIT(build_context.metrics.target_triplet),  ODIN_ANDROID_API_LEVEL);
			} else {
				if (clang_path == nullptr) {
					gb_printf_err("Could not find clang.exe in an absolute PATH entry; set ODIN_CLANG_PATH\n");
					return 1;
				}
				link_command_line = gb_string_appendc(link_command_line, clang_path);
			}
			link_command_line = gb_string_appendc(link_command_line, " -Wno-unused-command-line-argument ");

			if (build_context.lto_kind != LTO_None) {
				link_command_line = gb_string_appendc(link_command_line, " -flto=thin");
				link_command_line = gb_string_append_fmt(link_command_line, " -flto-jobs=%d ", build_context.thread_count);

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
				link_command_line = gb_string_append_fmt(link_command_line, " -fuse-ld=lld");
				result = system_exec_command_line_app("lld-link", "%s", link_command_line);
			} else if (build_context.linker_choice == Linker_mold) {
				link_command_line = gb_string_append_fmt(link_command_line, " -fuse-ld=mold");
				result = system_exec_command_line_app("mold-link", "%s", link_command_line);
			} else {
				result = system_exec_command_line_app("ld-link", "%s", link_command_line);
			}

			if (result) {
				return result;
			}

			if (is_osx && build_context.ODIN_DEBUG) {
				// NOTE: macOS links DWARF symbols dynamically. Dsymutil will map the stubs in the exe
				// to the symbols in the object file
				String quoted_output = quote_arg(temporary_allocator(), output_filename);
				result = system_exec_command_line_app("dsymutil", "dsymutil %.*s", LIT(quoted_output));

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
