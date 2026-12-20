#+private file
#+no-instrumentation
package runtime

// NOTE(bill): Before glibc 2.33, libc.so.6 had no `stat`, `fstat`, `lstat`, `fstatat`, `mknod`, or `mknodat`, nor
// `stat64` and the other `64` forms. `libc_nonshared.a` held them as wrappers around `__xstat` and the others, which
// take the version of `struct stat` or of mknod's interface. From 2.33 on, libc has them and `libc_nonshared.a` does
// not. C code built with a newer glibc calls them as functions, and libc below a 2.33 floor has none of them: these
// take their place. Like glibc's own, they are weak and hidden. Odin has no attribute for hidden, and the compiler
// hides them itself (`glibc_stat_wrappers`).
when ODIN_MINIMUM_GLIBC_VERSION != 0 && ODIN_MINIMUM_GLIBC_VERSION < 2_33_00 && !ODIN_NO_CRT {
	// `_STAT_VER` and `_MKNOD_VER` from glibc 2.32's bits/stat.h, as core:sys/posix has them
	when ODIN_ARCH == .amd64 {
		STAT_VER  :: 1
		MKNOD_VER :: 0
	} else when ODIN_ARCH == .i386 || ODIN_ARCH == .arm32 {
		STAT_VER  :: 3
		MKNOD_VER :: 1
	} else {
		STAT_VER  :: 0
		MKNOD_VER :: 0
	}

	@(link_name="stat", linkage="weak", require)
	glibc_stat :: proc "c" (path: cstring, buf: rawptr) -> i32 {
		return __xstat(STAT_VER, path, buf)
	}

	@(link_name="fstat", linkage="weak", require)
	glibc_fstat :: proc "c" (fd: i32, buf: rawptr) -> i32 {
		return __fxstat(STAT_VER, fd, buf)
	}

	@(link_name="lstat", linkage="weak", require)
	glibc_lstat :: proc "c" (path: cstring, buf: rawptr) -> i32 {
		return __lxstat(STAT_VER, path, buf)
	}

	@(link_name="fstatat", linkage="weak", require)
	glibc_fstatat :: proc "c" (fd: i32, path: cstring, buf: rawptr, flag: i32) -> i32 {
		return __fxstatat(STAT_VER, fd, path, buf, flag)
	}

	@(link_name="stat64", linkage="weak", require)
	glibc_stat64 :: proc "c" (path: cstring, buf: rawptr) -> i32 {
		return __xstat64(STAT_VER, path, buf)
	}

	@(link_name="fstat64", linkage="weak", require)
	glibc_fstat64 :: proc "c" (fd: i32, buf: rawptr) -> i32 {
		return __fxstat64(STAT_VER, fd, buf)
	}

	@(link_name="lstat64", linkage="weak", require)
	glibc_lstat64 :: proc "c" (path: cstring, buf: rawptr) -> i32 {
		return __lxstat64(STAT_VER, path, buf)
	}

	@(link_name="fstatat64", linkage="weak", require)
	glibc_fstatat64 :: proc "c" (fd: i32, path: cstring, buf: rawptr, flag: i32) -> i32 {
		return __fxstatat64(STAT_VER, fd, path, buf, flag)
	}

	@(link_name="mknod", linkage="weak", require)
	glibc_mknod :: proc "c" (path: cstring, mode: u32, dev: u64) -> i32 {
		dev := dev
		return __xmknod(MKNOD_VER, path, mode, &dev)
	}

	@(link_name="mknodat", linkage="weak", require)
	glibc_mknodat :: proc "c" (fd: i32, path: cstring, mode: u32, dev: u64) -> i32 {
		dev := dev
		return __xmknodat(MKNOD_VER, fd, path, mode, &dev)
	}

	foreign {
		__xstat    :: proc "c" (ver: i32, path: cstring, buf: rawptr) -> i32 ---
		__fxstat   :: proc "c" (ver: i32, fd: i32, buf: rawptr) -> i32 ---
		__lxstat   :: proc "c" (ver: i32, path: cstring, buf: rawptr) -> i32 ---
		__fxstatat :: proc "c" (ver: i32, fd: i32, path: cstring, buf: rawptr, flag: i32) -> i32 ---
		__xmknod   :: proc "c" (ver: i32, path: cstring, mode: u32, dev: ^u64) -> i32 ---
		__xmknodat :: proc "c" (ver: i32, fd: i32, path: cstring, mode: u32, dev: ^u64) -> i32 ---
	}

	// On a 64-bit target, glibc's `__xstat64` and the others are other names of the same functions, and musl
	// (-chain-loader) has only the first names
	when size_of(rawptr) == 8 {
		__xstat64    :: __xstat
		__fxstat64   :: __fxstat
		__lxstat64   :: __lxstat
		__fxstatat64 :: __fxstatat
	} else {
		foreign {
			__xstat64    :: proc "c" (ver: i32, path: cstring, buf: rawptr) -> i32 ---
			__fxstat64   :: proc "c" (ver: i32, fd: i32, buf: rawptr) -> i32 ---
			__lxstat64   :: proc "c" (ver: i32, path: cstring, buf: rawptr) -> i32 ---
			__fxstatat64 :: proc "c" (ver: i32, fd: i32, path: cstring, buf: rawptr, flag: i32) -> i32 ---
		}
	}
}
