#+private
#+build darwin, netbsd, freebsd, openbsd
package os

import "base:runtime"
import "core:sys/posix"

_Confine_Handle :: posix.FD

_confine_close :: proc(fd: posix.FD) {
	posix.close(fd)
}

_confine_verify_dir :: proc(dir: ^File) -> (fd: posix.FD, err: Error) {
	fd = (^File_Impl)(dir.impl).fd
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK {
		return -1, _get_platform_error()
	}
	if !posix.S_ISDIR(st.st_mode) {
		return -1, .Invalid_Dir
	}
	return fd, nil
}

_confine_final_link :: proc(dir_fd: posix.FD, comp: string, allocator: runtime.Allocator) -> (target: string, is_link: bool, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	cname := clone_to_cstring(comp, temp_allocator) or_return
	buf: [4096]u8
	n := posix.readlinkat(dir_fd, cname, raw_data(buf[:]), len(buf))
	if n <= 0 || int(n) >= len(buf) {
		return "", false, nil
	}
	raw := string(buf[:n])
	if _confine_is_abs(raw) {
		return "", false, .Permission_Denied
	}
	target = clone_string(raw, allocator) or_return
	return target, true, nil
}

_confine_step :: proc(dir_fd: posix.FD, comp: string, allocator: runtime.Allocator) -> (fd: posix.FD, kind: _Confine_Kind, target: string, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	cname := clone_to_cstring(comp, temp_allocator) or_return

	// `O_SEARCH` needs only search permission on `comp`, not read permission. OpenBSD lacks it.
	fd = posix.openat(dir_fd, cname, {.NOFOLLOW, .CLOEXEC, .NONBLOCK, .DIRECTORY} + posix.O_SEARCH)
	if fd < 0 {
		e := posix.get_errno() // before `readlinkat` overwrites it
		is_link: bool
		target, is_link = _confine_final_link(dir_fd, comp, allocator) or_return
		if is_link {
			return -1, .Link, target, nil
		}
		if e == .ELOOP {
			return -1, .File, "", .Invalid_Path
		}
		return -1, .File, "", _get_platform_error(e)
	}

	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK {
		perr := _get_platform_error()
		posix.close(fd)
		return -1, .File, "", perr
	}
	if posix.S_ISDIR(st.st_mode) {
		return fd, .Dir, "", nil
	}
	return fd, .File, "", nil
}

@(private="file")
_posix_confined_path :: proc(dir: ^File, p: _Confine_Parent, allocator: runtime.Allocator) -> (path: string, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	parent_name := name(dir)
	if p.rel != "" {
		parent_name = join_path({parent_name, p.rel}, temp_allocator) or_return
	}
	if p.leaf == "" {
		parent_c := _posix_absolute_path(p.h, parent_name, allocator) or_return
		return string(parent_c), nil
	}
	parent_c := _posix_absolute_path(p.h, parent_name, temp_allocator) or_return
	return join_path({string(parent_c), p.leaf}, allocator)
}

_open_at :: proc(dir: ^File, path: string, flags: File_Flags, perm: Permissions) -> (f: ^File, err: Error) {
	sys_flags := _posix_open_flags(flags) + {.NOFOLLOW}
	// The walk drops a trailing separator, so ask for a directory as the kernel would.
	if _confine_wants_dir(path) {
		if .Create in flags {
			return nil, .Is_Dir
		}
		sys_flags += {.DIRECTORY}
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	p := _confine_resolve(dir, path, _confine_open_follows(flags), temp_allocator) or_return
	defer _confine_release(p)

	cname := clone_to_cstring(p.leaf if len(p.leaf) > 0 else ".", temp_allocator) or_return
	fd := posix.openat(p.h, cname, sys_flags, transmute(posix.mode_t)posix._mode_t(transmute(u32)perm))
	if fd < 0 {
		e := posix.get_errno()
		if e == .ELOOP {
			return nil, .Invalid_Path
		}
		return nil, _get_platform_error(e)
	}

	display, derr := _posix_confined_path(dir, p, temp_allocator)
	if derr != nil {
		display = p.leaf if len(p.leaf) > 0 else "."
	}
	f, err = _new_file(uintptr(fd), display, file_allocator())
	if err != nil {
		posix.close(fd)
	}
	return f, err
}

_stat_at :: proc(dir: ^File, path: string, follow: bool, allocator: runtime.Allocator) -> (fi: File_Info, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	p := _confine_resolve(dir, path, follow, temp_allocator) or_return
	defer _confine_release(p)

	st: posix.stat_t
	if p.leaf == "" {
		if posix.fstat(p.h, &st) != .OK {
			return {}, _get_platform_error()
		}
	} else {
		cname := clone_to_cstring(p.leaf, temp_allocator) or_return
		if posix.fstatat(p.h, cname, &st, {.SYMLINK_NOFOLLOW}) != .OK {
			return {}, _get_platform_error()
		}
	}
	fullpath := _posix_confined_path(dir, p, allocator) or_return
	return internal_stat(st, fullpath), nil
}

_mkdir_at :: proc(dir: ^File, path: string, perm: Permissions) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	p := _confine_resolve(dir, path, false, temp_allocator) or_return
	defer _confine_release(p)
	if p.leaf == "" {
		return .Exist
	}
	cname := clone_to_cstring(p.leaf, temp_allocator) or_return
	if posix.mkdirat(p.h, cname, transmute(posix.mode_t)posix._mode_t(transmute(u32)perm)) != .OK {
		return _get_platform_error()
	}
	return nil
}

_remove_at :: proc(dir: ^File, path: string) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	p := _confine_resolve(dir, path, false, temp_allocator) or_return
	defer _confine_release(p)
	if p.leaf == "" {
		return .Permission_Denied
	}
	cname := clone_to_cstring(p.leaf, temp_allocator) or_return
	if posix.unlinkat(p.h, cname, {}) == .OK {
		return nil
	}
	e := posix.get_errno()
	if e != .EISDIR && e != .EPERM {
		return _get_platform_error(e)
	}
	if posix.unlinkat(p.h, cname, {.REMOVEDIR}) != .OK {
		return _get_platform_error()
	}
	return nil
}

_rename_at :: proc(old_dir: ^File, old_path: string, new_dir: ^File, new_path: string) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	src := _confine_resolve(old_dir, old_path, false, temp_allocator) or_return
	defer _confine_release(src)
	dst := _confine_resolve(new_dir, new_path, false, temp_allocator) or_return
	defer _confine_release(dst)
	if src.leaf == "" || dst.leaf == "" {
		return .Invalid_Path
	}
	src_c := clone_to_cstring(src.leaf, temp_allocator) or_return
	dst_c := clone_to_cstring(dst.leaf, temp_allocator) or_return
	if posix.renameat(src.h, src_c, dst.h, dst_c) != .OK {
		return _get_platform_error()
	}
	return nil
}

_get_absolute_path_at :: proc(dir: ^File, path: string, allocator: runtime.Allocator) -> (res: string, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	p := _confine_resolve(dir, path, true, temp_allocator) or_return
	defer _confine_release(p)
	return _posix_confined_path(dir, p, allocator)
}
