#+private
#+build !windows
#+build !linux
#+build !darwin
#+build !freebsd
#+build !netbsd
#+build !openbsd
package archive

import "base:runtime"
import "core:os"

_FILE_LOCKS_SUPPORTED :: false

_os_lock_open :: proc(path: string, kind: Lock_Kind, create: bool, allocator: runtime.Allocator, dir: ^os.File) -> (f: ^os.File, err: Error) {
	return os.open(path, _lock_open_flags(kind, create), os.Permissions_Default_File, dir)
}

_replace :: proc(from, to: string, allocator: runtime.Allocator) -> (err: Error) {
	if rename_err := os.rename(from, to); rename_err != nil {
		return rename_err
	}
	return nil
}
