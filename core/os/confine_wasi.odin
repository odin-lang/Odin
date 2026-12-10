#+private
package os

import "base:runtime"
import "core:sys/wasm/wasi"

@(private="file")
_wasi_verify_dir :: proc(dir: ^File) -> (root_fd: wasi.fd_t, err: Error) {
	root_fd = __fd(dir)
	st, serr := wasi.fd_filestat_get(root_fd)
	if serr != .SUCCESS {
		return 0, _get_platform_error(serr)
	}
	if st.filetype != .DIRECTORY {
		return 0, .Invalid_Dir
	}
	return root_fd, nil
}

@(private="file")
_wasi_confined_error :: proc(errno: wasi.errno_t) -> Error {
	#partial switch errno {
	case .SUCCESS:
		return nil
	case .NOTCAPABLE, .PERM:
		// The runtime refused to leave the directory (wasmtime says `PERM`); a denial is `ACCES`.
		return .Invalid_Path
	}
	return _get_platform_error(errno)
}

@(private="file")
_wasi_normalize_rel :: proc "contextless" (path: string) -> (rel: string, is_self: bool, err: Error) {
	_confine_validate_input(path) or_return
	todo := path
	for {
		comp, _, ok := _confine_next_component(&todo)
		if !ok {
			return ".", true, nil
		}
		if comp != "." {
			return path, false, nil
		}
	}
}

_open_at :: proc(dir: ^File, path: string, flags: File_Flags, perm: Permissions) -> (f: ^File, err: Error) {
	root_fd := _wasi_verify_dir(dir) or_return
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	rel, _ := _wasi_normalize_rel(path) or_return

	oflags: wasi.oflags_t
	if .Create in flags { oflags += {.CREATE} }
	if .Excl   in flags { oflags += {.EXCL} }
	if .Trunc  in flags { oflags += {.TRUNC} }
	// As on the other backends, whatever the host: a trailing separator can only name a directory.
	if _confine_wants_dir(path) {
		if .Create in flags {
			return nil, .Is_Dir
		}
		oflags += {.DIRECTORY}
	}

	fdflags: wasi.fdflags_t
	if .Append       in flags { fdflags += {.APPEND} }
	if .Sync         in flags { fdflags += {.SYNC} }
	if .Non_Blocking in flags { fdflags += {.NONBLOCK} }

	rights := wasi.rights_t{
		.FD_FILESTAT_GET,
		.FD_SEEK,
		.FD_TELL,
		.FD_FDSTAT_SET_FLAGS,
		.FD_SYNC,
		.FD_ADVISE,
		.FD_DATASYNC,
		.FD_FILESTAT_SET_TIMES,
		.PATH_OPEN,
		.PATH_FILESTAT_GET,
		.PATH_CREATE_DIRECTORY,
		.PATH_CREATE_FILE,
		.PATH_UNLINK_FILE,
		.PATH_REMOVE_DIRECTORY,
		.PATH_RENAME_SOURCE,
		.PATH_RENAME_TARGET,
		.FD_READDIR,
	}
	if .Read in flags {
		rights += {.FD_READ}
	}
	if .Write in flags {
		rights += {.FD_WRITE, .FD_FILESTAT_SET_SIZE}
	}

	fd, fderr := wasi.path_open(root_fd, {.SYMLINK_FOLLOW}, rel, oflags, rights, rights, fdflags)
	if fderr != .SUCCESS {
		return nil, _wasi_confined_error(fderr)
	}

	display := name(dir)
	if rel != "." {
		if joined, jerr := join_path({display, rel}, temp_allocator); jerr == nil {
			display = joined
		}
	}
	f, err = _new_file(uintptr(fd), display, file_allocator())
	if err != nil {
		wasi.fd_close(fd)
	}
	return f, err
}

_stat_at :: proc(dir: ^File, path: string, follow: bool, allocator: runtime.Allocator) -> (fi: File_Info, err: Error) {
	root_fd := _wasi_verify_dir(dir) or_return
	rel, is_self := _wasi_normalize_rel(path) or_return
	if is_self {
		return _fstat(dir, allocator)
	}
	lookup: wasi.lookupflags_t = {.SYMLINK_FOLLOW} if follow else {}
	st, serr := wasi.path_filestat_get(root_fd, lookup, rel)
	if serr != .SUCCESS {
		return {}, _wasi_confined_error(serr)
	}
	fullpath := join_path({name(dir), rel}, allocator) or_return
	return internal_stat(st, fullpath), nil
}

_mkdir_at :: proc(dir: ^File, path: string, perm: Permissions) -> Error {
	root_fd := _wasi_verify_dir(dir) or_return
	rel, is_self := _wasi_normalize_rel(path) or_return
	if is_self {
		return .Exist
	}
	return _wasi_confined_error(wasi.path_create_directory(root_fd, rel))
}

_remove_at :: proc(dir: ^File, path: string) -> Error {
	root_fd := _wasi_verify_dir(dir) or_return
	rel, is_self := _wasi_normalize_rel(path) or_return
	if is_self {
		return .Permission_Denied
	}
	werr := wasi.path_remove_directory(root_fd, rel)
	if werr == .NOTDIR {
		werr = wasi.path_unlink_file(root_fd, rel)
	}
	return _wasi_confined_error(werr)
}

_rename_at :: proc(old_dir: ^File, old_path: string, new_dir: ^File, new_path: string) -> Error {
	old_root := _wasi_verify_dir(old_dir) or_return
	new_root := _wasi_verify_dir(new_dir) or_return
	old_rel, old_self := _wasi_normalize_rel(old_path) or_return
	new_rel, new_self := _wasi_normalize_rel(new_path) or_return
	if old_self || new_self {
		return .Invalid_Path
	}
	return _wasi_confined_error(wasi.path_rename(old_root, old_rel, new_root, new_rel))
}

_get_absolute_path_at :: proc(dir: ^File, path: string, allocator: runtime.Allocator) -> (res: string, err: Error) {
	_ = _wasi_verify_dir(dir) or_return
	_confine_validate_input(path) or_return
	// WASI can't ask a descriptor for its path, so this one is joined, and its `..` resolved, by name.
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	rel := vfs_clean_relative_path(path, temp_allocator) or_return
	if rel == "" {
		return clone_string(name(dir), allocator)
	}
	return join_path({name(dir), rel}, allocator)
}
