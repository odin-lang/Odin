#+build darwin, linux, openbsd, freebsd, netbsd
package posix

import "core:c"

when ODIN_OS == .Darwin {
	foreign import lib "system:System"
} else {
	foreign import lib "system:c"
}

// ftw.h - file tree traversal

@(default_calling_convention="system")
foreign lib {
	/*
	Walks through the directory tree that is located under the directory `path`, and calls `fn()` once for each
	entry in the tree. By default, directories are handled before the files and subdirectories they contain
	(preorder traversal).

	Inputs:
	- path: The directory to start iterating from.
	- fn: The procedure to call on each entry.
	- fd_limit: The maximum number of file descriptors available to use. At most one file descriptor is used
		for each directory level.
	- flags: See `FTW_Flags`

	NOTE: use `ftw_type` to interpret the flag given to fn, its raw value differs between libcs.

	Returns: 0 when the tree is exhausted, the result of fn if it returned non-zero, -1 (setting errno) on failure.

	Example:
		visit :: proc "c" (path: cstring, stat: ^posix.stat_t, type: c.int, ftw: ^posix.FTW) -> c.int {
			context = runtime.default_context()
			#partial switch posix.ftw_type(type) {
			case .F: fmt.println("file:", path)
			case .D: fmt.println("directory:", path)
			}
			return 0
		}

		if posix.nftw(".", visit, 16, { .PHYS }) == -1 {
			panic(string(posix.strerror(posix.errno())))
		}

	[[ More; https://pubs.opengroup.org/onlinepubs/9699919799/functions/nftw.html ]]
	*/
	@(link_name="__nftw64_time64" when GLIBC_TIME64 else "nftw" + INODE_SUFFIX)
	nftw :: proc(
		path:     cstring,
		fn:       proc "c" (path: cstring, stat: ^stat_t, type: c.int, ftw: ^FTW) -> c.int,
		fd_limit: c.int,
		flags:    FTW_Flags,
	) -> c.int ---
}

/*
Converts the flag given to the callback of `nftw` into an `FTW_Type`.

This is needed because the values are not specified in the spec and can differ between libcs.
*/
ftw_type :: proc "contextless" (type: c.int) -> FTW_Type {
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		prev := errno()
		is_glibc := confstr(CS(_CS_GNU_LIBC_VERSION), nil, 0) != 0
		errno(prev)
		if !is_glibc {
			return FTW_Type(type - 1)
		}
	}
	return FTW_Type(type)
}

FTW :: struct {
	base:  c.int, /* [PSX] offset of the filename in the path */
	level: c.int, /* [PSX] depth relative to the root of the walk, which is 0 */
}

FTW_Type :: enum c.int {
	// Non-directory file.
	F   = FTW_F,
	// Directory, visited before its contents.
	D   = FTW_D,
	// Directory that can not be read, its contents are not visited.
	DNR = FTW_DNR,
	// Directory, visited after its contents (only with DEPTH).
	DP  = FTW_DP,
	// stat() failed, the contents of the stat buffer are undefined.
	NS  = FTW_NS,
	// Symbolic link.
	SL  = FTW_SL,
	// Symbolic link that names a non-existent file.
	SLN = FTW_SLN,
}

FTW_Flag_Bits :: enum c.int {
	// Change the working directory to each directory as its contents are reported.
	CHDIR = log2(FTW_CHDIR),
	// Report the contents of a directory before the directory itself.
	DEPTH = log2(FTW_DEPTH),
	// Only report files on the same file system as path.
	MOUNT = log2(FTW_MOUNT),
	// Do not follow symbolic links.
	PHYS  = log2(FTW_PHYS),
}
FTW_Flags :: bit_set[FTW_Flag_Bits; c.int]

// Bionic (Android) uses the BSD values.
when ODIN_OS == .Darwin || ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD || ODIN_PLATFORM_SUBTARGET == .Android {
	FTW_F     :: 0
	FTW_D     :: 1
	FTW_DNR   :: 2
	FTW_DP    :: 3
	FTW_NS    :: 4
	FTW_SL    :: 5
	FTW_SLN   :: 6

	FTW_PHYS  :: 0x01
	FTW_MOUNT :: 0x02
	FTW_DEPTH :: 0x04
	FTW_CHDIR :: 0x08
} else when ODIN_OS == .Linux {
	// NOTE: these are the glibc values, musl's are one higher, see `ftw_type`.
	FTW_F     :: 0
	FTW_D     :: 1
	FTW_DNR   :: 2
	FTW_NS    :: 3
	FTW_SL    :: 4
	FTW_DP    :: 5
	FTW_SLN   :: 6

	FTW_PHYS  :: 0x01
	FTW_MOUNT :: 0x02
	FTW_CHDIR :: 0x04
	FTW_DEPTH :: 0x08
}
