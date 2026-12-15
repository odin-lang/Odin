#+private
package archive

import "base:runtime"
import "core:os"
import "core:sys/linux"

_FILE_LOCKS_SUPPORTED :: true

_os_lock_open :: proc(path: string, kind: Lock_Kind, create: bool, allocator: runtime.Allocator, dir: ^os.File) -> (f: ^os.File, err: Error) {
	op := linux.FLock_Op{.EX, .NB} if kind == .Exclusive else {.SH, .NB}
	f = os.open(path, _lock_open_flags(kind, create), os.Permissions_Default_File, dir) or_return
	errno := linux.flock(linux.Fd(os.fd(f)), op)
	for errno == .EINTR {
		errno = linux.flock(linux.Fd(os.fd(f)), op)
	}
	if errno != .NONE {
		os.close(f)
		if errno == .EWOULDBLOCK {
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
