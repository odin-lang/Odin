package os

import "base:runtime"
import "core:io"
import "core:strings"

// Operations and guarantees a VFS provider may support.
VFS_Capability :: enum u8 {
	Read,
	Write,
	Random_Read,
	Random_Write,
	Create,
	Delete,
	Rename,
	Dirs,
	Zero_Range,
}

// A set of `VFS_Capability` flags reported by `vfs_query`.
VFS_Capabilities :: bit_set[VFS_Capability; u32]

/*
	Describes a VFS provider, returned by `vfs_query`.

	`lookback_window` is the number of bytes a forward-only stream can still read backwards
	from its current position, `0` if none, or `-1` for unrestricted random reads.
*/
VFS_Info :: struct {
	name:            string,
	capabilities:    VFS_Capabilities,
	lookback_window: i64,
}

/*
	The procedures a VFS provides. `data` is the provider's state, `dir` and `h` are handles its `open`
	and `dir_open` returned (or the root handle given to `vfs_root_init`).
	A `nil` slot makes the operation return `.Unsupported`, except `flush` and `sync`, which then do nothing.
*/
VFS_VTable :: struct {
	query:      proc(data: rawptr) -> VFS_Info,
	open:       proc(data: rawptr, dir: rawptr, path: string, flags: File_Flags, perm: Permissions) -> (rawptr, Error),
	close:      proc(data: rawptr, h: rawptr) -> Error,
	read_at:    proc(data: rawptr, h: rawptr, p: []byte, offset: i64) -> (int, Error),
	write_at:   proc(data: rawptr, h: rawptr, p: []byte, offset: i64) -> (int, Error),
	truncate:   proc(data: rawptr, h: rawptr, size: i64) -> Error,
	flush:      proc(data: rawptr, h: rawptr) -> Error,
	sync:       proc(data: rawptr, h: rawptr) -> Error,
	stat:       proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (File_Info, Error),
	fstat:      proc(data: rawptr, h: rawptr, allocator: runtime.Allocator) -> (File_Info, Error),
	mkdir:      proc(data: rawptr, dir: rawptr, path: string, perm: Permissions) -> Error,
	remove:     proc(data: rawptr, dir: rawptr, path: string) -> Error,
	rename:     proc(data: rawptr, old_dir: rawptr, old_path: string, new_dir: rawptr, new_path: string) -> Error,
	abspath:    proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (string, Error),
	dir_open:   proc(data: rawptr, dir: rawptr) -> (rawptr, Error),
	dir_next:   proc(data: rawptr, dh: rawptr, allocator: runtime.Allocator) -> (File_Info, bool, Error),
	dir_close:  proc(data: rawptr, dh: rawptr) -> Error,
	zero_range: proc(data: rawptr, h: rawptr, offset, length: i64) -> Error,
}

/*
	A `^File` backed by a VFS. Providers embed one for their root (see `vfs_root_init`);
	`core:os` allocates one for every file opened through a VFS.
	A root has no `allocator`: closing it is a no-op, and the provider owns its lifetime.
*/
VFS_File :: struct {
	file:      File,
	vtable:    ^VFS_VTable,
	data:      rawptr,
	handle:    rawptr,
	name:      string,
	cursor:    i64,
	flags:     File_Flags,
	allocator: runtime.Allocator,
}

/*
	Initializes `vf` as the borrowed root directory of a VFS, and returns it as a `^File`
	that can be passed as the `vfs` argument of `open`, `stat` and the like.
*/
vfs_root_init :: proc(vf: ^VFS_File, vtable: ^VFS_VTable, data: rawptr, handle: rawptr) -> ^File {
	assert(vtable != nil)
	vf^ = {
		file   = {impl = vf, stream = {data = vf, procedure = _vfs_file_stream_proc}},
		vtable = vtable,
		data   = data,
		handle = handle,
		name   = "/",
		flags  = {.Read},
	}
	return &vf.file
}

// Describes the VFS `f` belongs to; OS files report `name = "os"`.
@(require_results)
vfs_query :: proc(f: ^File) -> VFS_Info {
	if vf := _vfs_of(f); vf != nil {
		return vf.vtable.query(vf.data) if vf.vtable.query != nil else VFS_Info{}
	}
	if f == nil {
		return {}
	}
	return {
		name            = "os",
		capabilities    = {.Read, .Write, .Random_Read, .Random_Write, .Create, .Delete, .Rename, .Dirs},
		lookback_window = -1,
	}
}

/*
	Zeroes `length` bytes of `f` starting at `offset`.

	Delegates to the VFS's `zero_range` slot when available; otherwise writes zero bytes via `write_at`.

	Inputs:
	- f: The open file to write zeroes into
	- offset: Byte offset to start zeroing at (must be non-negative)
	- length: Number of bytes to zero (must be non-negative)

	Returns:
	- err: `.Invalid_File`, `.Invalid_Offset`, `.Short_Write`, any error from the VFS or `write_at`, or `nil`
*/
zero_range :: proc(f: ^File, offset, length: i64) -> Error {
	if f == nil {
		return .Invalid_File
	}
	if offset < 0 || length < 0 || length > max(i64) - offset {
		return .Invalid_Offset
	}
	if length == 0 {
		return nil
	}
	if vf := _vfs_of(f); vf != nil && vf.vtable.zero_range != nil {
		return vf.vtable.zero_range(vf.data, vf.handle, offset, length)
	}
	zeros: [4096]byte
	rem := length
	pos := offset
	for rem > 0 {
		chunk := min(i64(len(zeros)), rem)
		n := write_at(f, zeros[:chunk], pos) or_return
		if n == 0 {
			return .Short_Write
		}
		pos += i64(n)
		rem -= i64(n)
	}
	return nil
}

/*
	Normalizes a VFS-relative path to forward-slash form and rejects paths that escape the root.

	Leading `/` or `\` and `..` segments that step above the root return `.Permission_Denied`,
	and NUL bytes `.Invalid_Path`.
	Empty segments and `.` are collapsed; a path referring to the root itself returns `""`.
	Other characters, such as `:`, are kept: a VFS path never reaches the OS as is.

	*Allocates Using Provided Allocator*

	Inputs:
	- path: The relative path to normalize
	- allocator: Allocator for the returned string

	Returns:
	- rel: The cleaned `/`-separated relative path, or `""` for the root
	- err: `.Permission_Denied`, `.Invalid_Path`, an allocator error, or `nil`
*/
@(require_results)
vfs_clean_relative_path :: proc(path: string, allocator: runtime.Allocator) -> (rel: string, err: Error) {
	if len(path) > 0 && (path[0] == '/' || path[0] == '\\') {
		return "", .Permission_Denied
	}
	if strings.index_byte(path, 0) >= 0 {
		return "", .Invalid_Path
	}

	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	parts := make([dynamic]string, 0, 16, temp_allocator) or_return
	rest := path
	for len(rest) > 0 {
		sep := strings.index_any(rest, "/\\")
		seg := rest if sep < 0 else rest[:sep]
		if sep < 0 {
			rest = ""
		} else {
			rest = rest[sep + 1:]
		}
		if seg == "" || seg == "." {
			continue
		}
		if seg == ".." {
			if len(parts) == 0 {
				return "", .Permission_Denied
			}
			pop(&parts)
			continue
		}
		append(&parts, seg) or_return
	}
	if len(parts) == 0 {
		return "", nil
	}
	return strings.join(parts[:], "/", allocator)
}

/*
	Resolves a relative `path` beneath an already-cleaned VFS directory path `base`.

	`path` is validated with `vfs_clean_relative_path`, so it cannot escape `base` via `..` or absolute prefixes.

	*Allocates Using Provided Allocator*

	Inputs:
	- base: The already-cleaned directory path (or `""` for the VFS root)
	- path: The relative path to resolve inside `base`
	- allocator: Allocator for the returned string

	Returns:
	- resolved: The cleaned `/`-separated path inside the VFS, or `""` for the root
	- err: `.Permission_Denied`, `.Invalid_Path`, an allocator error, or `nil`
*/
@(require_results)
vfs_resolve_subpath :: proc(base, path: string, allocator: runtime.Allocator) -> (resolved: string, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	rel := vfs_clean_relative_path(path, temp_allocator) or_return
	if rel == "" {
		return clone_string(base, allocator)
	}
	if base == "" {
		return clone_string(rel, allocator)
	}
	return strings.concatenate({base, "/", rel}, allocator)
}

@(private="package", require_results)
_vfs_of :: proc "contextless" (f: ^File) -> ^VFS_File {
	if f != nil && f.stream.procedure == _vfs_file_stream_proc {
		return (^VFS_File)(f.impl)
	}
	return nil
}

@(private="package", require_results)
_vfs_open_file :: proc(dir: ^VFS_File, name: string, flags: File_Flags, perm: Permissions) -> (f: ^File, err: Error) {
	vt := dir.vtable
	if vt.open == nil {
		return nil, .Unsupported
	}
	h := vt.open(dir.data, dir.handle, name, flags, perm) or_return
	defer if err != nil && vt.close != nil {
		_ = vt.close(dir.data, h)
	}

	alloc := file_allocator()
	vf := new(VFS_File, alloc) or_return
	defer if err != nil {
		free(vf, alloc)
	}
	vf^ = {
		file      = {impl = vf, stream = {data = vf, procedure = _vfs_file_stream_proc}},
		vtable    = vt,
		data      = dir.data,
		handle    = h,
		name      = clone_string(name, alloc) or_return,
		flags     = flags,
		allocator = alloc,
	}
	return &vf.file, nil
}

@(private="file")
_vfs_file_stream_proc :: proc(
	stream_data: rawptr,
	mode:        File_Stream_Mode,
	p:           []byte,
	offset:      i64,
	whence:      io.Seek_From,
	allocator:   runtime.Allocator,
) -> (n: i64, err: Error) {
	vf := (^VFS_File)((^File)(stream_data).impl)
	vt := vf.vtable

	switch mode {
	case .Close, .Destroy:
		if vf.allocator.procedure == nil {
			return 0, nil // borrowed root
		}
		if vt.close != nil {
			err = vt.close(vf.data, vf.handle)
		}
		delete(vf.name, vf.allocator)
		free(vf, vf.allocator)
		return 0, err

	case .Flush:
		return 0, vt.flush(vf.data, vf.handle) if vt.flush != nil else nil

	case .Read:
		if vt.read_at == nil {
			return 0, .Unsupported
		}
		rn, rerr := vt.read_at(vf.data, vf.handle, p, vf.cursor)
		vf.cursor += i64(rn)
		return i64(rn), rerr

	case .Read_At:
		if vt.read_at == nil {
			return 0, .Unsupported
		}
		rn, rerr := vt.read_at(vf.data, vf.handle, p, offset)
		return i64(rn), rerr

	case .Write:
		if vt.write_at == nil {
			return 0, .Unsupported
		}
		write_off := vf.cursor
		if .Append in vf.flags && vt.fstat != nil {
			temp_allocator := TEMP_ALLOCATOR_GUARD({})
			fi := vt.fstat(vf.data, vf.handle, temp_allocator) or_return
			write_off = fi.size
		}
		wn, werr := vt.write_at(vf.data, vf.handle, p, write_off)
		vf.cursor = write_off + i64(wn)
		return i64(wn), werr

	case .Write_At:
		if vt.write_at == nil {
			return 0, .Unsupported
		}
		wn, werr := vt.write_at(vf.data, vf.handle, p, offset)
		return i64(wn), werr

	case .Seek:
		target: i64
		switch whence {
		case .Start:
			target = offset
		case .Current:
			target = vf.cursor + offset
		case .End:
			if vt.fstat == nil {
				return vf.cursor, .No_Size
			}
			temp_allocator := TEMP_ALLOCATOR_GUARD({})
			fi, serr := vt.fstat(vf.data, vf.handle, temp_allocator)
			if serr != nil {
				return vf.cursor, serr
			}
			target = fi.size + offset
		case:
			return vf.cursor, .Invalid_Whence
		}
		if target < 0 {
			return vf.cursor, .Invalid_Offset
		}
		vf.cursor = target
		return vf.cursor, nil

	case .Size:
		if vt.fstat == nil {
			return 0, .No_Size
		}
		temp_allocator := TEMP_ALLOCATOR_GUARD({})
		fi := vt.fstat(vf.data, vf.handle, temp_allocator) or_return
		return fi.size, nil

	case .Query:
		// A forward-only provider (no `.Random_Read`/`.Random_Write`) offers only sequential `.Read`/`.Write`.
		modes := io.Stream_Mode_Set{.Close, .Destroy, .Query}
		caps := vt.query(vf.data).capabilities if vt.query != nil else {}
		if vt.read_at != nil {
			modes += {.Read}
			if .Random_Read in caps {
				modes += {.Read_At, .Seek}
			}
		}
		if vt.write_at != nil {
			modes += {.Write}
			if .Random_Write in caps {
				modes += {.Write_At, .Seek}
			}
		}
		if vt.flush != nil {
			modes += {.Flush}
		}
		if vt.fstat != nil {
			modes += {.Size}
		}
		return io.query_utility(modes)

	case .Fstat:
		if vt.fstat == nil {
			return 0, .Unsupported
		}
		if len(p) < size_of(File_Info) {
			return 0, .Short_Buffer
		}
		fi := vt.fstat(vf.data, vf.handle, allocator) or_return
		runtime.mem_copy_non_overlapping(raw_data(p), &fi, size_of(fi))
		return 0, nil
	}

	return 0, .Unsupported
}

@(private="package")
_vfs_dir_iter_init :: proc(it: ^Read_Directory_Iterator, vf: ^VFS_File) {
	if vf.vtable.dir_open == nil || vf.vtable.dir_next == nil {
		read_directory_iterator_set_error(it, vf.name, .Unsupported)
		return
	}
	dh, err := vf.vtable.dir_open(vf.data, vf.handle)
	if err != nil {
		read_directory_iterator_set_error(it, vf.name, err)
		return
	}
	it.vfs_dir = dh
}

@(private="package")
_vfs_dir_iter_next :: proc(it: ^Read_Directory_Iterator, vf: ^VFS_File) -> (fi: File_Info, index: int, ok: bool) {
	if it.vfs_dir == nil {
		return
	}
	file_info_delete(it.vfs_info, file_allocator())
	it.vfs_info = {}
	info, more, err := vf.vtable.dir_next(vf.data, it.vfs_dir, file_allocator())
	if err != nil {
		read_directory_iterator_set_error(it, vf.name, err)
		return
	}
	if !more {
		return
	}
	it.vfs_info = info
	index = it.index
	it.index += 1
	return info, index, true
}

@(private="package")
_vfs_dir_iter_destroy :: proc(it: ^Read_Directory_Iterator, vf: ^VFS_File) {
	file_info_delete(it.vfs_info, file_allocator())
	it.vfs_info = {}
	if it.vfs_dir != nil && vf.vtable.dir_close != nil {
		_ = vf.vtable.dir_close(vf.data, it.vfs_dir)
	}
	it.vfs_dir = nil
}

@(private="package")
_vfs_mkdir_all :: proc(dir: ^File, path: string, perm: Permissions) -> Error {
	if path == "" {
		return .Invalid_Path
	}
	if path == "." || path == "/" {
		return nil
	}
	if err := mkdir_check_directory(path, dir); err == nil || err == .Exist {
		return err
	}
	trimmed := strings.trim_right(path, "/\\")
	if trimmed == "" {
		return nil
	}
	if sep := strings.last_index_any(trimmed, "/\\"); sep > 0 {
		_vfs_mkdir_all(dir, trimmed[:sep], perm) or_return
	}
	return make_directory(trimmed, perm, dir)
}

@(private="package")
_vfs_remove_all :: proc(dir: ^File, path: string) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	fi: File_Info
	serr: Error
	if _vfs_of(dir) != nil {
		fi, serr = stat(path, temp_allocator, dir)
	} else {
		fi, serr = _stat_at(dir, path, false, temp_allocator)
	}
	if serr != nil {
		return nil if serr == .Not_Exist else serr
	}
	if fi.type != .Directory {
		return remove(path, dir)
	}
	df := open(path, {.Read}, Permissions_Default, dir) or_return
	children, cerr := read_all_directory(df, temp_allocator)
	_ = close(df)
	if cerr != nil {
		return cerr
	}
	for child in children {
		sub_path := child.name
		if path != "" {
			sub_path = strings.concatenate({path, "/", child.name}, temp_allocator) or_return
		}
		_vfs_remove_all(dir, sub_path) or_return
	}
	return remove(path, dir)
}
