#+private
#+build linux, darwin, freebsd, openbsd, netbsd
#+no-instrumentation
package runtime

import "base:intrinsics"

// NOTE(bill): With -minimum-glibc-version, an executable starts through the compiler's own `_start`, which passes this
// to `__libc_start_main` as `init`. glibc before 2.34 runs the executable's constructors only through `init`,
// and glibc from 2.34 on calls a non-nil `init` instead of running them itself. With -chain-loader,
// `_odin_chain_loader_link` runs them instead.
when ODIN_MINIMUM_GLIBC_VERSION != 0 && ODIN_BUILD_MODE == .Executable && !ODIN_NO_CRT && !ODIN_CHAIN_LOADER {
	@(link_name="_odin_glibc_init", linkage="strong", require)
	_odin_glibc_init :: proc "c" (argc: i32, argv: [^]cstring, envp: [^]cstring) {
		start := uintptr(&__init_array_start)
		end   := uintptr(&__init_array_end)
		for p := start; p < end; p += size_of(Glibc_Init_Proc) {
			(^Glibc_Init_Proc)(p)^(argc, argv, envp)
		}
	}

	Glibc_Init_Proc :: #type proc "c" (argc: i32, argv: [^]cstring, envp: [^]cstring)

	// The linker defines these around `.init_array`
	foreign {
		__init_array_start: Glibc_Init_Proc
		__init_array_end:   Glibc_Init_Proc
	}
}

when ODIN_BUILD_MODE == .Dynamic {
	@(link_name="_odin_entry_point", linkage="strong", require/*, link_section=".init"*/)
	_odin_entry_point :: proc "c" () {
		context = default_context()
		when ODIN_PLATFORM_SUBTARGET == .Android {
			args__ = _android_args()
		}
		when !ODIN_BEDROCK { #force_no_inline _startup_runtime() }
		// NOTE(bill): An Android app's library is loaded by `System.loadLibrary` on the UI thread, before its
		// activity exists. `core:sys/android/native_app_glue` calls `main` on a thread of its own instead.
		when ODIN_PLATFORM_SUBTARGET != .Android {
			intrinsics.__entry_point()
		}
	}
	@(link_name="_odin_exit_point", linkage="strong", require/*, link_section=".fini"*/)
	_odin_exit_point :: proc "c" () {
		context = default_context()
		when !ODIN_BEDROCK {
			#force_no_inline _cleanup_runtime()
		}
	}
	@(link_name="main", linkage="strong", require)
	main :: proc "c" (argc: i32, argv: [^]cstring) -> i32 {
		return 0
	}
} else when !ODIN_TEST && !ODIN_NO_ENTRY_POINT {
	when ODIN_NO_CRT {
		// NOTE(flysand): We need to start from assembly because we need
		// to retrieve argc and argv from the stack
		// NOTE(bill): `SYS_exit` must end the whole process and not just this thread.
		// On Linux that is `exit_group`. Darwin's `exit` already ends the process.
		when ODIN_ARCH == .amd64 {
			@require foreign import entry "entry_unix_no_crt_amd64.asm"
			SYS_exit :: 231 // exit_group
		} else when ODIN_ARCH == .i386 {
			@require foreign import entry "entry_unix_no_crt_i386.asm"
			SYS_exit :: 252 // exit_group
		} else when ODIN_ARCH == .arm64 {
			when ODIN_OS == .Darwin {
				@require foreign import entry "entry_unix_no_crt_darwin_arm64.asm"
				SYS_exit :: 1
			} else {
				@require foreign import entry "entry_unix_no_crt_arm64.asm"
				SYS_exit :: 94 // exit_group
			}
		} else when ODIN_ARCH == .riscv64 {
			@require foreign import entry "entry_unix_no_crt_riscv64.asm"
			SYS_exit :: 94 // exit_group
		}
		@(link_name="_start_odin", linkage="strong", require)
		_start_odin :: proc "c" (argc: i32, argv: [^]cstring) -> ! {
			args__ = argv[:argc]
			context = default_context()
			when !ODIN_BEDROCK { #force_no_inline _startup_runtime() }
			intrinsics.__entry_point()
			when !ODIN_BEDROCK { #force_no_inline _cleanup_runtime() }
			intrinsics.syscall(SYS_exit, 0)
			unreachable()
		}
	} else {
		@(link_name="main", linkage="strong", require)
		main :: proc "c" (argc: i32, argv: [^]cstring) -> i32 {
			args__ = argv[:argc]
			context = default_context()
			when !ODIN_BEDROCK { #force_no_inline _startup_runtime() }
			intrinsics.__entry_point()
			when !ODIN_BEDROCK { #force_no_inline _cleanup_runtime() }
			return 0
		}
	}
}
