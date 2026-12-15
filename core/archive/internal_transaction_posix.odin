#+private
#+build darwin, freebsd, netbsd, openbsd
package archive

import "base:runtime"
import "core:c"
import "core:os"
import "core:sys/posix"

_FILE_LOCKS_SUPPORTED :: true

when ODIN_OS == .Darwin {
	foreign import libc "system:System"
} else {
	foreign import libc "system:c"
}

LOCK_SH :: 1
LOCK_EX :: 2
LOCK_NB :: 4

@(default_calling_convention = "c")
foreign libc {
	flock :: proc(fd: c.int, operation: c.int) -> c.int ---
}

_os_lock_open :: proc(path: string, kind: Lock_Kind, create: bool, allocator: runtime.Allocator, dir: ^os.File) -> (f: ^os.File, err: Error) {
	op := c.int(LOCK_EX | LOCK_NB) if kind == .Exclusive else LOCK_SH | LOCK_NB
	f = os.open(path, _lock_open_flags(kind, create), os.Permissions_Default_File, dir) or_return
	result := flock(c.int(os.fd(f)), op)
	errno  := posix.errno()
	for result != 0 && errno == .EINTR {
		result = flock(c.int(os.fd(f)), op)
		errno  = posix.errno()
	}
	if result != 0 {
		os.close(f)
		if errno == .EWOULDBLOCK || errno == .EAGAIN {
			return nil, General_Error.Busy
		}
		return nil, os.Error(os.Platform_Error(errno))
	}
	return f, nil
}

_replace :: proc(from, to: string, allocator: runtime.Allocator) -> (err: Error) {
	if rename_err := os.rename(from, to); rename_err != nil {
		return rename_err
	}
	return nil
}
