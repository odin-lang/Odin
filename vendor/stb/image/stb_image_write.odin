package stb_image

import "core:c"

@(private)
WRITE_LIB :: (
	     "../lib/android/" + ANDROID_ABI + "/stb_image_write.a" when ODIN_PLATFORM_SUBTARGET == .Android
	else "../lib/stb_image_write.lib"      when ODIN_OS == .Windows
	else "../lib/stb_image_write.a"        when ODIN_OS == .Linux || ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD
	else "../lib/darwin/stb_image_write.a" when ODIN_OS == .Darwin
	else "../lib/stb_image_write_wasm.o"   when ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32
	else ""
)

when WRITE_LIB != "" {
	when !#exists(WRITE_LIB) {
		when ODIN_PLATFORM_SUBTARGET == .Android {
			#panic("Could not find the compiled STB libraries for Android, they can be compiled by running `\"" + ODIN_ROOT + "vendor/stb/src/build_stb_android.sh\"` (or `build_stb_android.bat` on Windows) with ODIN_ANDROID_NDK set")
		} else {
			// The STB libraries are shipped with the compiler on Windows so a Windows specific message should not be needed.
			#panic("Could not find the compiled STB libraries, they can be compiled by running `\"" + ODIN_ROOT + "vendor/stb/src/build_stb.sh\"`")
		}
	}
}

foreign import stbiw {
	WRITE_LIB when WRITE_LIB != "" else "system:stb_image_write",
}

write_func :: proc "c" (ctx: rawptr, data: rawptr, size: c.int)

@(default_calling_convention="c", link_prefix="stbi_")
foreign stbiw {
	write_png_to_func :: proc(func: write_func, ctx: rawptr, w, h, comp: c.int, data: rawptr, stride_in_bytes: c.ptrdiff_t) -> c.int ---
	write_bmp_to_func :: proc(func: write_func, ctx: rawptr, w, h, comp: c.int, data: rawptr)                                -> c.int ---
	write_tga_to_func :: proc(func: write_func, ctx: rawptr, w, h, comp: c.int, data: rawptr)                                -> c.int ---
	write_hdr_to_func :: proc(func: write_func, ctx: rawptr, w, h, comp: c.int, data: [^]f32)                                -> c.int ---
	write_jpg_to_func :: proc(func: write_func, ctx: rawptr, x, y, comp: c.int, data: rawptr, quality: c.int /*0..=100*/)    -> c.int ---

	write_bmp_strided_to_func :: proc(func: write_func, ctx: rawptr, w, h, comp: c.int, data: rawptr, stride_in_bytes: c.ptrdiff_t)                      -> c.int ---
	write_tga_strided_to_func :: proc(func: write_func, ctx: rawptr, w, h, comp: c.int, data: rawptr, stride_in_bytes: c.ptrdiff_t)                      -> c.int ---
	write_hdr_strided_to_func :: proc(func: write_func, ctx: rawptr, w, h, comp: c.int, data: [^]f32, stride_in_bytes: c.ptrdiff_t)                      -> c.int ---
	write_jpg_strided_to_func :: proc(func: write_func, ctx: rawptr, x, y, comp: c.int, data: rawptr, stride_in_bytes: c.ptrdiff_t, quality: c.int) -> c.int ---
	
	flip_vertically_on_write :: proc(flip_boolean: b32) ---
}

when !NO_STDIO {
	@(default_calling_convention="c", link_prefix="stbi_")
	foreign stbiw {
		write_png :: proc(filename: cstring, w, h, comp: c.int, data: rawptr, stride_in_bytes: c.ptrdiff_t) -> c.int ---
		write_bmp :: proc(filename: cstring, w, h, comp: c.int, data: rawptr)                                -> c.int ---
		write_tga :: proc(filename: cstring, w, h, comp: c.int, data: rawptr)                                -> c.int ---
		write_hdr :: proc(filename: cstring, w, h, comp: c.int, data: [^]f32)                                -> c.int ---
		write_jpg :: proc(filename: cstring, w, h, comp: c.int, data: rawptr, quality: c.int /*0..=100*/)    -> c.int ---

		write_bmp_strided :: proc(filename: cstring, w, h, comp: c.int, data: rawptr, stride_in_bytes: c.ptrdiff_t)                      -> c.int ---
		write_tga_strided :: proc(filename: cstring, w, h, comp: c.int, data: rawptr, stride_in_bytes: c.ptrdiff_t)                      -> c.int ---
		write_hdr_strided :: proc(filename: cstring, w, h, comp: c.int, data: [^]f32, stride_in_bytes: c.ptrdiff_t)                      -> c.int ---
		write_jpg_strided :: proc(filename: cstring, w, h, comp: c.int, data: rawptr, stride_in_bytes: c.ptrdiff_t, quality: c.int) -> c.int ---
	}
}
