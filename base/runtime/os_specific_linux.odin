#+private
package runtime

import "base:intrinsics"

_HAS_RAND_BYTES :: true

_stderr_write :: proc "contextless" (data: []byte) -> (int, _OS_Errno) {
	when ODIN_ARCH == .amd64 {
		SYS_write :: uintptr(1)
	} else when ODIN_ARCH == .arm64 {
		SYS_write :: uintptr(64)
	} else when ODIN_ARCH == .i386 {
		SYS_write :: uintptr(4)
	} else when ODIN_ARCH == .arm32 {
		SYS_write :: uintptr(4)
	} else when ODIN_ARCH == .riscv64 {
		SYS_write :: uintptr(64)
	}

	stderr :: 2

	ret := int(intrinsics.syscall(SYS_write, uintptr(stderr), uintptr(raw_data(data)), uintptr(len(data))))
	if ret < 0 && ret > -4096 {
		return 0, _OS_Errno(-ret)
	}
	return ret, 0
}

_rand_bytes :: proc "contextless" (dst: []byte) {
	when ODIN_ARCH == .amd64 {
		SYS_getrandom :: uintptr(318)
	} else when ODIN_ARCH == .arm64 {
		SYS_getrandom :: uintptr(278)
	} else when ODIN_ARCH == .i386 {
		SYS_getrandom :: uintptr(355)
	} else when ODIN_ARCH == .arm32 {
		SYS_getrandom :: uintptr(384)
	} else when ODIN_ARCH == .riscv64 {
		SYS_getrandom :: uintptr(278)
	} else {
		#panic("base/runtime: no SYS_getrandom definition for target")
	}

	ERR_EINTR :: 4
	ERR_ENOSYS :: 38

	MAX_PER_CALL_BYTES :: 33554431 // 2^25 - 1

	dst := dst
	l := len(dst)

	for l > 0 {
		to_read := min(l, MAX_PER_CALL_BYTES)
		ret := int(intrinsics.syscall(SYS_getrandom, uintptr(raw_data(dst[:to_read])), uintptr(to_read), uintptr(0)))
		switch ret {
		case -ERR_EINTR:
			// Call interupted by a signal handler, just retry the
			// request.
			continue
		case -ERR_ENOSYS:
			// Linux before 3.17 has no getrandom.
			_urandom_bytes(dst)
			return
		case:
			if ret < 0 {
				// All other failures are things that should NEVER happen
				// unless the kernel interface changes (ie: the Linux
				// developers break userland).
				panic_contextless("base/runtime: getrandom failed")
			}
		}
		l -= ret
		dst = dst[ret:]
	}
}

// Before getrandom, the kernel's random pool was read through /dev/urandom
@(private="file")
_urandom_bytes :: proc "contextless" (dst: []byte) {
	when ODIN_ARCH == .amd64 {
		SYS_read   :: uintptr(0)
		SYS_close  :: uintptr(3)
		SYS_openat :: uintptr(257)
	} else when ODIN_ARCH == .arm64 || ODIN_ARCH == .riscv64 {
		SYS_read   :: uintptr(63)
		SYS_close  :: uintptr(57)
		SYS_openat :: uintptr(56)
	} else when ODIN_ARCH == .i386 {
		SYS_read   :: uintptr(3)
		SYS_close  :: uintptr(6)
		SYS_openat :: uintptr(295)
	} else when ODIN_ARCH == .arm32 {
		SYS_read   :: uintptr(3)
		SYS_close  :: uintptr(6)
		SYS_openat :: uintptr(322)
	} else {
		#panic("base/runtime: no SYS_openat definition for target")
	}

	AT_FDCWD  :: ~uintptr(99) // -100
	O_CLOEXEC :: 0x80000      // with O_RDONLY, which is 0
	ERR_EINTR :: 4

	path := cstring("/dev/urandom")
	fd := int(intrinsics.syscall(SYS_openat, AT_FDCWD, uintptr(rawptr(path)), O_CLOEXEC))
	if fd < 0 {
		panic_contextless("base/runtime: no getrandom in the kernel, and /dev/urandom cannot be opened")
	}

	dst := dst
	for len(dst) > 0 {
		ret := int(intrinsics.syscall(SYS_read, uintptr(fd), uintptr(raw_data(dst)), uintptr(len(dst))))
		if ret == -ERR_EINTR {
			continue
		}
		if ret <= 0 {
			panic_contextless("base/runtime: reading /dev/urandom failed")
		}
		dst = dst[ret:]
	}

	intrinsics.syscall(SYS_close, uintptr(fd))
}

when ODIN_PLATFORM_SUBTARGET == .Android {
	// An Android app's arguments: its package name. zygote writes it over the process's own arguments, but a native
	// bridge passes a library the originals. `/proc/self/cmdline` has the name either way.
	_android_args :: proc "contextless" () -> []cstring {
		GENERIC :: ODIN_ARCH == .arm64 || ODIN_ARCH == .riscv64

		SYS_openat :: 257 when ODIN_ARCH == .amd64 else 56 when GENERIC else 295 when ODIN_ARCH == .i386 else 322
		SYS_read   :: 0   when ODIN_ARCH == .amd64 else 63 when GENERIC else 3
		SYS_close  :: 3   when ODIN_ARCH == .amd64 else 57 when GENERIC else 6

		AT_FDCWD  :: ~uintptr(99) // -100
		O_CLOEXEC :: 0o2000000

		@(static) name: [256]byte
		@(static) args: [1]cstring

		path: cstring = "/proc/self/cmdline"
		fd := int(intrinsics.syscall(SYS_openat, AT_FDCWD, uintptr(rawptr(path)), O_CLOEXEC))
		if fd < 0 {
			return nil
		}
		// The last byte stays 0, ending a name that does not fit.
		n := int(intrinsics.syscall(SYS_read, uintptr(fd), uintptr(&name[0]), len(name)-1))
		intrinsics.syscall(SYS_close, uintptr(fd))
		if n <= 0 || name[0] == 0 {
			return nil
		}
		args[0] = cstring(&name[0])
		return args[:]
	}
}

_exit :: proc "contextless" (code: int) -> ! {
	when ODIN_SANITIZER_FLAGS != {} && !ODIN_NO_CRT {
		// NOTE: The sanitizer runtimes depend on libc and finalise (e.g. set the exit code, check for leaks) in
		// `atexit` handlers, which libc's `exit` runs and `exit_group` does not
		@(default_calling_convention="c")
		foreign {
			exit :: proc(status: i32) -> ! ---
		}
		exit(i32(code))
	} else {
		SYS_exit_group ::
			231 when ODIN_ARCH == .amd64 else
			248 when ODIN_ARCH == .arm32 else
			94  when ODIN_ARCH == .arm64 else
			252 when ODIN_ARCH == .i386  else
			94  when ODIN_ARCH == .riscv64 else
			0

		intrinsics.syscall(uintptr(SYS_exit_group), uintptr(i32(code)))
		unreachable()
	}
}
