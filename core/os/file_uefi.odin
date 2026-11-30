#+private
package os

import "base:runtime"

import "core:io"
import "core:time"

File_Impl :: struct {
	file:    File,
	name:    string,
	console: Maybe(runtime.UEFI_Console_Stream),
}

@(init)
init_std_files :: proc "contextless" () {
	new_std :: proc "contextless" (impl: ^File_Impl, name: string, console: Maybe(runtime.UEFI_Console_Stream)) -> ^File {
		impl.file.impl   = impl
		impl.name        = name
		impl.console     = console
		impl.file.stream = {data = impl, procedure = _file_stream_proc}
		return &impl.file
	}

	@(static) files: [3]File_Impl
	stdin  = new_std(&files[0], "stdin",  nil)
	stdout = new_std(&files[1], "stdout", .Stdout)
	stderr = new_std(&files[2], "stderr", .Stderr)
}

_open :: proc(name: string, flags: File_Flags, perm: Permissions) -> (f: ^File, err: Error) {
	return nil, .Unsupported
}

_new_file :: proc(handle: uintptr, name: string, allocator: runtime.Allocator) -> (f: ^File, err: Error) {
	return nil, .Unsupported
}

_clone :: proc(f: ^File) -> (clone: ^File, err: Error) {
	return nil, .Unsupported
}

_close :: proc(f: ^File_Impl) -> (err: Error) {
	return nil
}

_fd :: proc(f: ^File) -> uintptr {
	return 0
}

_is_tty :: proc "contextless" (f: ^File) -> bool {
	return true
}

_name :: proc(f: ^File) -> string {
	if f != nil && f.impl != nil {
		return (^File_Impl)(f.impl).name
	}
	return ""
}

_sync :: proc(f: ^File) -> Error {
	return nil
}

_truncate :: proc(f: ^File, size: i64) -> Error {
	return .Unsupported
}

_remove :: proc(name: string) -> Error {
	return .Unsupported
}

_rename :: proc(old_path, new_path: string) -> Error {
	return .Unsupported
}

_link :: proc(old_name, new_name: string) -> Error {
	return .Unsupported
}

_symlink :: proc(old_name, new_name: string) -> Error {
	return .Unsupported
}

_read_link :: proc(name: string, allocator: runtime.Allocator) -> (s: string, err: Error) {
	return "", .Unsupported
}

_chdir :: proc(name: string) -> Error {
	return .Unsupported
}

_fchdir :: proc(f: ^File) -> Error {
	return .Unsupported
}

_fchmod :: proc(f: ^File, mode: Permissions) -> Error {
	return .Unsupported
}

_chmod :: proc(name: string, mode: Permissions) -> Error {
	return .Unsupported
}

_fchown :: proc(f: ^File, uid, gid: int) -> Error {
	return .Unsupported
}

_chown :: proc(name: string, uid, gid: int) -> Error {
	return .Unsupported
}

_lchown :: proc(name: string, uid, gid: int) -> Error {
	return .Unsupported
}

_chtimes :: proc(name: string, atime, mtime: time.Time) -> Error {
	return .Unsupported
}

_fchtimes :: proc(f: ^File, atime, mtime: time.Time) -> Error {
	return .Unsupported
}

_exists :: proc(path: string) -> bool {
	return false
}

_file_stream_proc :: proc(stream_data: rawptr, mode: File_Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From, allocator: runtime.Allocator) -> (n: i64, err: Error) {
	f := (^File_Impl)(stream_data)
	#partial switch mode {
	case .Write:
		console, is_console := f.console.?
		if !is_console {
			return 0, .Unsupported
		}
		written, ok := runtime.uefi_console_write(p, console)
		return i64(written), nil if ok else .Unknown
	case .Flush, .Close, .Destroy:
		return
	case .Query:
		return io.query_utility({.Write, .Flush, .Close, .Destroy, .Query})
	}
	return 0, .Unsupported
}
