#+private
package os

import "base:runtime"

import "core:strconv"
import "core:sys/linux"
import "core:strings"

_Path_Separator        :: '/'
_Path_Separator_String :: "/"
_Path_List_Separator   :: ':'

_OPENDIR_FLAGS : linux.Open_Flags : {.NONBLOCK, .DIRECTORY, .LARGEFILE, .CLOEXEC}

_is_path_separator :: proc(c: byte) -> bool {
	return c == _Path_Separator
}

_mkdir :: proc(path: string, perm: Permissions) -> Error {
	if path == "" {
		return .Invalid_Path
	}

	temp_allocator := TEMP_ALLOCATOR_GUARD({})

	path_cstr := clone_to_cstring(path, temp_allocator) or_return
	errno := linux.mkdir(path_cstr, transmute(linux.Mode)transmute(u32)perm)
	if errno != .NONE {
		if errno == .EEXIST {
			// check for race and make sure result is directory
			return mkdir_check_directory(path)
		}
		return _get_platform_error(errno)
	}
	return nil
}

_mkdir_all :: proc(path: string, perm: Permissions) -> Error {
	// The descriptors are only used as the base for the next *at() call. .PATH needs
	// no read permission, so directories that can be searched but not listed work.
	DIR_FLAGS :: linux.Open_Flags{.PATH, .DIRECTORY, .CLOEXEC}

	if path == "" {
		return .Invalid_Path
	}

	temp_allocator := TEMP_ALLOCATOR_GUARD({})

	clean_path := clean_path(path, temp_allocator) or_return
	root_dir: cstring
	if clean_path[0] == '/' {
		root_dir = "/"
		clean_path = clean_path[1:]
	} else {
		root_dir = "."
	}

	root_dfd, errno := linux.open(root_dir, DIR_FLAGS)
	if errno != .NONE {
		return _get_platform_error(errno)
	}

	mode := transmute(linux.Mode)transmute(u32)perm
	return mkdirat_all(root_dfd, clean_path, mode)

	mkdirat_all :: proc(parent_dfd: linux.Fd, path: string, mode: linux.Mode) -> (err: Error) {
		path := path
		parent_dfd := parent_dfd

		defer if err != nil {
			linux.close(parent_dfd)
		}

		if dir, ok := strings.split_iterator(&path, _Path_Separator_String); ok {
			temp_allocator := TEMP_ALLOCATOR_GUARD({})
			dir_cstr := clone_to_cstring(dir, temp_allocator) or_return

			errno := linux.mkdirat(parent_dfd, dir_cstr, mode)
			if errno != .NONE && errno != .EEXIST {
				return _get_platform_error(errno)
			}

			cur_dfd: linux.Fd
			cur_dfd, errno = linux.openat(parent_dfd, dir_cstr, DIR_FLAGS)
			if errno != .NONE {
				if errno == .ENOTDIR {
					// race at mkdirat(), remap error to be consistent
					return .Exist
				}
				return _get_platform_error(errno)
			}
			// close before recursion to not exhaust the available descriptor count!
			// *must* mark the descriptor as invalid to not accidentaly double close
			// on error unwind from recursed call.
			linux.close(parent_dfd)
			parent_dfd = linux.Fd(-1)
			return mkdirat_all(cur_dfd, path, mode)
		}

		linux.close(parent_dfd)
		return nil
	}
}

_Remove_All_Dir :: linux.Fd

@(private="file")
_REMOVE_ALL_OPEN_FLAGS :: linux.Open_Flags{.NONBLOCK, .DIRECTORY, .LARGEFILE, .CLOEXEC, .NOFOLLOW}

_remove_all_root :: proc(path: string, allocator: runtime.Allocator) -> (parent: _Remove_All_Dir, name: []u8, err: Error) {
	root := path
	for len(root) > 1 && root[len(root)-1] == '/' {
		root = root[:len(root)-1]
	}
	croot := clone_to_cstring(root, allocator) or_return
	return linux.AT_FDCWD, ([^]u8)(croot)[:len(root)], nil
}

_remove_all_open :: proc(parent: _Remove_All_Dir, name: []u8) -> (dir: _Remove_All_Dir, is_dir: bool, err: Error) {
	cname := cstring(raw_data(name))
	fd, errno := linux.openat(parent, cname, _REMOVE_ALL_OPEN_FLAGS)
	if errno == .NONE {
		return fd, true, nil
	}
	if errno == .ENOENT {
		return -1, false, .Not_Exist
	}
	st: linux.Stat
	if stat_errno := linux.fstatat(parent, cname, &st, {.SYMLINK_NOFOLLOW}); stat_errno != .NONE {
		return -1, false, _get_platform_error(stat_errno)
	}
	if !linux.S_ISDIR(st.mode) {
		return -1, false, _get_platform_error(linux.unlinkat(parent, cname, {}))
	}
	if linux.unlinkat(parent, cname, {.REMOVEDIR}) == .NONE {
		return -1, false, nil
	}
	return -1, false, _get_platform_error(errno)
}

_remove_all_read :: proc(dir: _Remove_All_Dir, names: ^[dynamic]u8, entries: ^[dynamic]_Remove_All_Entry) -> Error {
	if _, errno := linux.lseek(dir, 0, .SET); errno != .NONE {
		return _get_platform_error(errno)
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	buf := make([]u8, 8192, temp_allocator) or_return
	for {
		n, errno := linux.getdents(dir, buf)
		if errno == .EINVAL {
			buf = make([]u8, 2 * len(buf), temp_allocator) or_return
			continue
		}
		if errno != .NONE {
			return _get_platform_error(errno)
		}
		if n == 0 {
			return nil
		}
		offset: int
		for d in linux.dirent_iterate_buf(buf[:n], &offset) {
			name := linux.dirent_name(d)
			if name == "." || name == ".." {
				continue
			}
			kind := _Remove_All_Kind.Other
			if d.type == .DIR || d.type == .UNKNOWN {
				kind = .Directory
			}
			_remove_all_add(names, entries, transmute([]u8)name, kind) or_return
		}
	}
}

_remove_all_unlink :: proc(parent: _Remove_All_Dir, name: []u8, kind: _Remove_All_Kind) -> Error {
	flags: linux.FD_Flags
	if kind == .Directory {
		flags = {.REMOVEDIR}
	}
	return _get_platform_error(linux.unlinkat(parent, cstring(raw_data(name)), flags))
}

_remove_all_close :: proc(dir: _Remove_All_Dir) {
	linux.close(dir)
}

_get_working_directory :: proc(allocator: runtime.Allocator) -> (path: string, err: Error) {
	// NOTE(tetra): I would use PATH_MAX here, but I was not able to find
	// an authoritative value for it across all systems.
	// The largest value I could find was 4096, so might as well use the page size.
	// NOTE(jason): Avoiding libc, so just use 4096 directly
	PATH_MAX :: 4096
	buf := make([dynamic]u8, PATH_MAX, allocator) or_return
	for {
		#no_bounds_check n, errno := linux.getcwd(buf[:])
		if errno == .NONE {
			return string(buf[:n-1]), nil
		}
		if errno != .ERANGE {
			delete(buf)
			return "", _get_platform_error(errno)
		}
		if resize_err := resize(&buf, len(buf)+PATH_MAX); resize_err != nil {
			delete(buf)
			return "", resize_err
		}
	}
	unreachable()
}

_set_working_directory :: proc(dir: string) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})

	dir_cstr := clone_to_cstring(dir, temp_allocator) or_return
	return _get_platform_error(linux.chdir(dir_cstr))
}

_get_executable_path :: proc(allocator: runtime.Allocator) -> (path: string, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })

	buf := make([dynamic]byte, 1024, temp_allocator) or_return
	for {
		n, errno := linux.readlink("/proc/self/exe", buf[:])
		if errno != .NONE {
			err = _get_platform_error(errno)
			return
		}

		if n < len(buf) {
			return clone_string(string(buf[:n]), allocator)
		}

		resize(&buf, len(buf)*2) or_return
	}
}

_get_full_path :: proc(fd: linux.Fd, allocator: runtime.Allocator) -> (fullpath: string, err: Error) {
	PROC_FD_PATH :: "/proc/self/fd/"

	buf: [32]u8
	copy(buf[:], PROC_FD_PATH)

	strconv.write_int(buf[len(PROC_FD_PATH):], i64(fd), 10)

	if fullpath, err = _read_link_cstr(cstring(&buf[0]), allocator); err != nil || len(fullpath) == 0 || fullpath[0] != '/' {
		delete(fullpath, allocator)
		fullpath = ""
	}
	return
}

_get_absolute_path :: proc(path: string, allocator: runtime.Allocator) -> (absolute_path: string, err: Error) {
	rel := path
	if rel == "" {
		rel = "."
	}

	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })

	fd, errno := linux.open(clone_to_cstring(rel, temp_allocator) or_return, {.PATH, .CLOEXEC})
	if errno != nil {
		err = _get_platform_error(errno)
		return
	}
	defer linux.close(fd)

	return _get_full_path(fd, allocator)
}
