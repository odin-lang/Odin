#+private
package os

import "base:runtime"
import "core:sync"
import "core:sys/linux"

@(private="file")
_linux_openat2_disabled: bool

@(private="file")
_LINUX_OPENAT2_RETRIES :: 4

@(private="file")
_LINUX_NO_OPENAT2 :: #config(OS_LINUX_NO_OPENAT2, false)

_Confine_Handle :: linux.Fd

_confine_close :: proc(fd: linux.Fd) {
	linux.close(fd)
}

_confine_verify_dir :: proc(dir: ^File) -> (fd: linux.Fd, err: Error) {
	fd = (^File_Impl)(dir.impl).fd
	s: linux.Statx
	if errno := linux.statx(fd, "", {.EMPTY_PATH}, {.TYPE}, &s); errno != .NONE {
		return -1, _get_platform_error(errno)
	}
	if (s.mode & linux.S_IFMT) != linux.S_IFDIR {
		return -1, .Invalid_Dir
	}
	return fd, nil
}

_confine_final_link :: proc(dir_fd: linux.Fd, comp: string, allocator: runtime.Allocator) -> (target: string, is_link: bool, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	cname := clone_to_cstring(comp, temp_allocator) or_return
	buf: [4096]u8
	n, errno := linux.readlinkat(dir_fd, cname, buf[:])
	if errno != .NONE || n <= 0 || n >= len(buf) {
		return "", false, nil
	}
	raw := string(buf[:n])
	if _confine_is_abs(raw) {
		return "", false, .Permission_Denied
	}
	target = clone_string(raw, allocator) or_return
	return target, true, nil
}

_confine_step :: proc(dir_fd: linux.Fd, comp: string, allocator: runtime.Allocator) -> (fd: linux.Fd, kind: _Confine_Kind, target: string, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	cname := clone_to_cstring(comp, temp_allocator) or_return

	// `O_PATH` needs only search permission on `comp`, not read permission.
	errno: linux.Errno
	fd, errno = linux.openat(dir_fd, cname, {.PATH, .NOFOLLOW, .CLOEXEC, .DIRECTORY})
	if errno != .NONE {
		if errno == .ELOOP || errno == .ENOTDIR {
			is_link: bool
			target, is_link = _confine_final_link(dir_fd, comp, allocator) or_return
			if is_link {
				return -1, .Link, target, nil
			}
			if errno == .ELOOP {
				return -1, .File, "", .Invalid_Path
			}
		}
		return -1, .File, "", _get_platform_error(errno)
	}

	s: linux.Statx
	if serrno := linux.statx(fd, "", {.EMPTY_PATH}, {.TYPE}, &s); serrno != .NONE {
		linux.close(fd)
		return -1, .File, "", _get_platform_error(serrno)
	}
	if (s.mode & linux.S_IFMT) == linux.S_IFDIR {
		return fd, .Dir, "", nil
	}
	return fd, .File, "", nil
}

_open_at :: proc(dir: ^File, path: string, flags: File_Flags, perm: Permissions) -> (f: ^File, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	sys_flags := _linux_open_flags(flags)
	mode := transmute(linux.Mode)transmute(u32)perm

	// `-define:OS_LINUX_NO_OPENAT2=true` always walks, as on a kernel without `openat2`, so tests cover the walk.
	if !_LINUX_NO_OPENAT2 && !sync.atomic_load_explicit(&_linux_openat2_disabled, .Relaxed) {
		root_fd := _confine_verify_dir(dir) or_return
		_confine_validate_input(path) or_return
		cname := clone_to_cstring(path if len(path) > 0 else ".", temp_allocator) or_return
		how := linux.Open_How{
			flags   = u64(transmute(u32)sys_flags),
			mode    = u64(transmute(u32)mode) if (.Create in flags) else 0,
			resolve = {.BENEATH, .NO_MAGICLINKS},
		}
		// `EAGAIN`: a concurrent rename raced the kernel's `RESOLVE_BENEATH` check; retry a few
		// times, then let the walk below settle it. `ENOSYS`: no `openat2` (pre-5.6 kernel); stop
		// trying. `EPERM`: a seccomp filter may refuse unknown syscalls with it, but so does a real
		// permission problem, so only this call falls back, and the walk reports the real error.
		openat2_loop: for _ in 0..<_LINUX_OPENAT2_RETRIES {
			fd, errno := linux.openat2(root_fd, cname, &how)
			#partial switch errno {
			case .NONE:
				return _linux_file_from_fd(fd)
			case .EAGAIN:
				continue
			case .ENOSYS:
				sync.atomic_store_explicit(&_linux_openat2_disabled, true, .Relaxed)
			case .EPERM:
			case .EXDEV:
				return nil, .Permission_Denied
			case .ELOOP:
				return nil, .Invalid_Path
			case:
				return nil, _get_platform_error(errno)
			}
			break openat2_loop
		}
	}

	// The walk drops a trailing separator, so ask for a directory as the kernel would.
	if _confine_wants_dir(path) {
		if .Create in flags {
			return nil, .Is_Dir
		}
		sys_flags += {.DIRECTORY}
	}
	p := _confine_resolve(dir, path, _confine_open_follows(flags), temp_allocator) or_return
	defer _confine_release(p)

	cname := clone_to_cstring(p.leaf if len(p.leaf) > 0 else ".", temp_allocator) or_return
	fd, errno := linux.openat(p.h, cname, sys_flags + {.NOFOLLOW}, mode)
	if errno == .ELOOP {
		return nil, .Invalid_Path
	}
	if errno != .NONE {
		return nil, _get_platform_error(errno)
	}
	return _linux_file_from_fd(fd)
}

_stat_at :: proc(dir: ^File, path: string, follow: bool, allocator: runtime.Allocator) -> (fi: File_Info, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	p := _confine_resolve(dir, path, follow, temp_allocator) or_return
	defer _confine_release(p)
	if p.leaf == "" {
		return _fstat_internal(p.h, allocator)
	}
	cname := clone_to_cstring(p.leaf, temp_allocator) or_return
	fd, errno := linux.openat(p.h, cname, {.PATH, .NOFOLLOW, .CLOEXEC})
	if errno != .NONE {
		return {}, _get_platform_error(errno)
	}
	defer linux.close(fd)
	return _fstat_internal(fd, allocator)
}

_mkdir_at :: proc(dir: ^File, path: string, perm: Permissions) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	p := _confine_resolve(dir, path, false, temp_allocator) or_return
	defer _confine_release(p)
	if p.leaf == "" {
		return .Exist
	}
	cname := clone_to_cstring(p.leaf, temp_allocator) or_return
	return _get_platform_error(linux.mkdirat(p.h, cname, transmute(linux.Mode)transmute(u32)perm))
}

_remove_at :: proc(dir: ^File, path: string) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	p := _confine_resolve(dir, path, false, temp_allocator) or_return
	defer _confine_release(p)
	if p.leaf == "" {
		return .Permission_Denied
	}
	cname := clone_to_cstring(p.leaf, temp_allocator) or_return
	errno := linux.unlinkat(p.h, cname, {})
	if errno == .EISDIR {
		errno = linux.unlinkat(p.h, cname, {.REMOVEDIR})
	}
	return _get_platform_error(errno)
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
	return _get_platform_error(linux.renameat(src.h, src_c, dst.h, dst_c))
}

_get_absolute_path_at :: proc(dir: ^File, path: string, allocator: runtime.Allocator) -> (res: string, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	p := _confine_resolve(dir, path, true, temp_allocator) or_return
	defer _confine_release(p)
	if p.leaf == "" {
		return _get_full_path(p.h, allocator)
	}
	parent_path := _get_full_path(p.h, temp_allocator) or_return
	return join_path({parent_path, p.leaf}, allocator)
}
