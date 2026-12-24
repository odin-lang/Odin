package stb_sprintf

import "core:c"

@(private)
ANDROID_ABI :: "arm64-v8a" when ODIN_ARCH == .arm64 else "x86_64" when ODIN_ARCH == .amd64 else "armeabi-v7a" when ODIN_ARCH == .arm32 else "x86"

@(private)
LIB :: (
	     "../lib/android/" + ANDROID_ABI + "/stb_sprintf.a" when ODIN_PLATFORM_SUBTARGET == .Android
	else "../lib/stb_sprintf.lib"      when ODIN_OS == .Windows
	else "../lib/stb_sprintf.a"        when ODIN_OS == .Linux || ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD
	else "../lib/darwin/stb_sprintf.a" when ODIN_OS == .Darwin
	else "../lib/stb_sprintf_wasm.o"   when ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32
	else ""
)

when LIB != "" {
	when !#exists(LIB) {
		when ODIN_PLATFORM_SUBTARGET == .Android {
			#panic("Could not find the compiled STB libraries for Android, they can be compiled by running `\"" + ODIN_ROOT + "vendor/stb/src/build_stb_android.sh\"` (or `build_stb_android.bat` on Windows) with ODIN_ANDROID_NDK set")
		} else {
			#panic("Could not find the compiled STB libraries, they can be compiled by running `\"" + ODIN_ROOT + "vendor/stb/src/build_stb.sh\"`")
		}
	}
}

when ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32 {
	foreign import stbpf "../lib/stb_sprintf_wasm.o"
} else when LIB != "" {
	foreign import stbpf { LIB }
} else {
	foreign import stbpf "system:stb_sprintf"
}

@(link_prefix="stbsp_", default_calling_convention="c")
foreign stbpf {
	sprintf        :: proc(buf: [^]byte, fmt: cstring, #c_vararg args: ..any) -> i32 ---
	snprintf       :: proc(buf: [^]byte, count: c.size_t, fmt: cstring, #c_vararg args: ..any) -> i32 ---
	vsprintf       :: proc(buf: [^]byte, fmt: cstring, va: ^c.va_list) -> i32 ---
	vsnprintf      :: proc(buf: [^]byte, count: c.size_t, fmt: cstring, va: ^c.va_list) -> i32 ---
	vsprintfcb     :: proc(callback: SPRINTFCB, user: rawptr, buf: [^]byte, fmt: cstring, va: ^c.va_list) -> i32 ---
	set_separators :: proc(comma, period: c.char) ---
}

SPRINTFCB :: #type proc "c" (buf: [^]byte, user: rawptr, len: i32) -> cstring
