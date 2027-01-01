package tests_core_os

import "base:runtime"
import "core:io"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(private="file")
_Mem_Node :: struct {
	path:     string,
	is_dir:   bool,
	mode:     os.Permissions,
	mtime_ns: i64,
	refs:     int,
	data:     [dynamic]u8,
	children: [dynamic]string,
}

@(private="file")
_Mem_Handle :: struct {
	node:    ^_Mem_Node,
	flags:   os.File_Flags,
	max_pos: i64,
}

@(private="file")
_Mem_Dir_Iter :: struct {
	entries: [dynamic]string,
	index:   int,
}

@(private="file")
_Mem_VFS :: struct {
	allocator:       runtime.Allocator,
	mu:              sync.RW_Mutex,
	nodes:           map[string]^_Mem_Node,
	root_handle:     _Mem_Handle,
	root_file:       os.VFS_File,
	forward_only:    bool,
	lookback_window: i64,
}

@(private="file")
_mem_node_new :: proc(m: ^_Mem_VFS, path: string, is_dir: bool) -> (node: ^_Mem_Node, err: runtime.Allocator_Error) {
	node = new(_Mem_Node, m.allocator) or_return
	cloned, cerr := strings.clone(path, m.allocator)
	if cerr != nil {
		free(node, m.allocator)
		return nil, cerr
	}
	node.path = cloned
	node.is_dir = is_dir
	node.mode = os.Permissions_Default_Directory if is_dir else os.Permissions_Default_File
	node.mtime_ns = time.now()._nsec
	node.refs = 1
	node.data.allocator = m.allocator
	node.children.allocator = m.allocator
	return node, nil
}

@(private="file")
_mem_node_release :: proc(m: ^_Mem_VFS, node: ^_Mem_Node) {
	if node == nil {
		return
	}
	node.refs -= 1
	if node.refs > 0 {
		return
	}
	delete(node.path, m.allocator)
	delete(node.data)
	delete(node.children)
	free(node, m.allocator)
}

@(private="file")
_mem_parent_path :: proc(path: string) -> string {
	idx := strings.last_index_byte(path, '/')
	if idx < 0 {
		return ""
	}
	return path[:idx]
}

@(private="file")
_mem_base_name :: proc(path: string) -> string {
	idx := strings.last_index_byte(path, '/')
	if idx < 0 {
		return path
	}
	return path[idx + 1:]
}

@(private="file")
_mem_add_child :: proc(parent: ^_Mem_Node, child: string) -> runtime.Allocator_Error {
	for c in parent.children {
		if c == child {
			return nil
		}
	}
	_, err := append(&parent.children, child)
	return err
}

@(private="file")
_mem_remove_child :: proc(parent: ^_Mem_Node, child: string) {
	for c, i in parent.children {
		if c == child {
			ordered_remove(&parent.children, i)
			return
		}
	}
}

@(private="file")
_mem_resolve :: proc(m: ^_Mem_VFS, dir: rawptr, path: string) -> (norm: string, err: os.Error) {
	dh := (^_Mem_Handle)(dir)
	if dh == nil || dh.node == nil || !dh.node.is_dir {
		return "", .Invalid_Dir
	}
	return os.vfs_resolve_subpath(dh.node.path, path, m.allocator)
}

@(private="file")
_mem_fill_info :: proc(node: ^_Mem_Node, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	fullpath: string
	if node.path == "" {
		fullpath = strings.clone("/", allocator) or_return
	} else {
		fullpath = strings.concatenate({"/", node.path}, allocator) or_return
	}
	name := "/" if node.path == "" else fullpath[len(fullpath) - len(_mem_base_name(node.path)):]
	return {
		fullpath          = fullpath,
		name              = name,
		size              = 0 if node.is_dir else i64(len(node.data)),
		mode              = node.mode,
		type              = .Directory if node.is_dir else .Regular,
		modification_time = time.Time{_nsec = node.mtime_ns},
	}, nil
}

@(private="file")
_mem_vfs_init :: proc(m: ^_Mem_VFS, allocator := context.allocator, forward_only := false, lookback_window := i64(-1)) -> ^os.File {
	m^ = {
		allocator       = allocator,
		forward_only    = forward_only,
		lookback_window = lookback_window,
	}
	m.nodes = make(map[string]^_Mem_Node, 16, allocator)
	root, _ := _mem_node_new(m, "", true)
	m.nodes[root.path] = root
	m.root_handle = {node = root, flags = {.Read}}
	return os.vfs_root_init(&m.root_file, &_mem_vfs_vtable, m, &m.root_handle)
}

@(private="file")
_mem_vfs_destroy :: proc(m: ^_Mem_VFS) {
	for _, node in m.nodes {
		_mem_node_release(m, node)
	}
	delete(m.nodes)
	m^ = {}
}

@(private="file")
_mem_query :: proc(data: rawptr) -> os.VFS_Info {
	m := (^_Mem_VFS)(data)
	caps := os.VFS_Capabilities{.Read, .Write, .Random_Write, .Create, .Delete, .Rename, .Dirs, .Zero_Range}
	if !m.forward_only {
		caps += {.Random_Read}
	}
	return {
		name            = "mem",
		capabilities    = caps,
		lookback_window = m.lookback_window if m.forward_only else -1,
	}
}

@(private="file")
_mem_open :: proc(data: rawptr, dir: rawptr, path: string, flags: os.File_Flags, perm: os.Permissions) -> (h: rawptr, err: os.Error) {
	m := (^_Mem_VFS)(data)
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	norm := _mem_resolve(m, dir, path) or_return
	defer delete(norm, m.allocator)

	wants_write := (.Write in flags) || (.Create in flags) || (.Trunc in flags) || (.Append in flags)
	node, exists := m.nodes[norm]
	if exists {
		if .Create in flags && .Excl in flags {
			return nil, .Exist
		}
		if node.is_dir && wants_write {
			return nil, .Is_Dir
		}
		if !node.is_dir && .Trunc in flags {
			clear(&node.data)
			node.mtime_ns = time.now()._nsec
		}
	} else {
		if .Create not_in flags {
			return nil, .Not_Exist
		}
		parent, pok := m.nodes[_mem_parent_path(norm)]
		if !pok {
			return nil, .Not_Exist
		}
		if !parent.is_dir {
			return nil, .Invalid_Dir
		}
		node = _mem_node_new(m, norm, false) or_return
		if perm != {} {
			node.mode = perm
		}
		m.nodes[node.path] = node
		_mem_add_child(parent, node.path) or_return
	}

	mh := new(_Mem_Handle, m.allocator) or_return
	node.refs += 1
	mh.node = node
	mh.flags = flags
	return mh, nil
}

@(private="file")
_mem_close :: proc(data: rawptr, h: rawptr) -> os.Error {
	m := (^_Mem_VFS)(data)
	mh := (^_Mem_Handle)(h)
	if mh == nil {
		return .Invalid_File
	}
	sync.rw_mutex_lock(&m.mu)
	_mem_node_release(m, mh.node)
	free(mh, m.allocator)
	sync.rw_mutex_unlock(&m.mu)
	return nil
}

@(private="file")
_mem_read_at :: proc(data: rawptr, h: rawptr, p: []byte, offset: i64) -> (int, os.Error) {
	m := (^_Mem_VFS)(data)
	mh := (^_Mem_Handle)(h)
	if mh == nil || mh.node == nil {
		return 0, .Invalid_File
	}
	if offset < 0 {
		return 0, .Invalid_Offset
	}
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	if mh.node.is_dir {
		return 0, .Is_Dir
	}
	if m.forward_only && offset < mh.max_pos {
		if m.lookback_window < 0 || (mh.max_pos - offset) > m.lookback_window {
			return 0, .Unsupported
		}
	}
	if offset >= i64(len(mh.node.data)) {
		return 0, .EOF
	}
	n := copy(p, mh.node.data[offset:])
	if offset + i64(n) > mh.max_pos {
		mh.max_pos = offset + i64(n)
	}
	return n, nil
}

@(private="file")
_mem_write_at :: proc(data: rawptr, h: rawptr, p: []byte, offset: i64) -> (n: int, err: os.Error) {
	m := (^_Mem_VFS)(data)
	mh := (^_Mem_Handle)(h)
	if mh == nil || mh.node == nil {
		return 0, .Invalid_File
	}
	if offset < 0 {
		return 0, .Invalid_Offset
	}
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	if mh.node.is_dir {
		return 0, .Is_Dir
	}
	end := offset + i64(len(p))
	if end > i64(len(mh.node.data)) {
		resize(&mh.node.data, int(end)) or_return
	}
	n = copy(mh.node.data[offset:], p)
	mh.node.mtime_ns = time.now()._nsec
	return n, nil
}

@(private="file")
_mem_truncate :: proc(data: rawptr, h: rawptr, size: i64) -> os.Error {
	m := (^_Mem_VFS)(data)
	mh := (^_Mem_Handle)(h)
	if mh == nil || mh.node == nil {
		return .Invalid_File
	}
	if size < 0 {
		return .Invalid_Offset
	}
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	if mh.node.is_dir {
		return .Is_Dir
	}
	resize(&mh.node.data, int(size)) or_return
	mh.node.mtime_ns = time.now()._nsec
	return nil
}

@(private="file")
_mem_stat :: proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	m := (^_Mem_VFS)(data)
	sync.rw_mutex_shared_lock(&m.mu)
	defer sync.rw_mutex_shared_unlock(&m.mu)

	norm := _mem_resolve(m, dir, path) or_return
	defer delete(norm, m.allocator)
	node, ok := m.nodes[norm]
	if !ok {
		return {}, .Not_Exist
	}
	return _mem_fill_info(node, allocator)
}

@(private="file")
_mem_fstat :: proc(data: rawptr, h: rawptr, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	m := (^_Mem_VFS)(data)
	mh := (^_Mem_Handle)(h)
	if mh == nil || mh.node == nil {
		return {}, .Invalid_File
	}
	sync.rw_mutex_shared_lock(&m.mu)
	defer sync.rw_mutex_shared_unlock(&m.mu)
	return _mem_fill_info(mh.node, allocator)
}

@(private="file")
_mem_mkdir :: proc(data: rawptr, dir: rawptr, path: string, perm: os.Permissions) -> os.Error {
	m := (^_Mem_VFS)(data)
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	norm := _mem_resolve(m, dir, path) or_return
	defer delete(norm, m.allocator)
	if norm == "" {
		return .Exist
	}
	if _, exists := m.nodes[norm]; exists {
		return .Exist
	}
	parent, pok := m.nodes[_mem_parent_path(norm)]
	if !pok {
		return .Not_Exist
	}
	if !parent.is_dir {
		return .Invalid_Dir
	}
	node := _mem_node_new(m, norm, true) or_return
	if perm != {} {
		node.mode = perm
	}
	m.nodes[node.path] = node
	_mem_add_child(parent, node.path) or_return
	return nil
}

@(private="file")
_mem_remove :: proc(data: rawptr, dir: rawptr, path: string) -> os.Error {
	m := (^_Mem_VFS)(data)
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	dh := (^_Mem_Handle)(dir)
	norm := _mem_resolve(m, dir, path) or_return
	defer delete(norm, m.allocator)
	if norm == "" || (dh != nil && dh.node != nil && norm == dh.node.path) {
		return .Permission_Denied
	}
	node, ok := m.nodes[norm]
	if !ok {
		return .Not_Exist
	}
	if node.is_dir && len(node.children) > 0 {
		return .Invalid_Dir
	}
	if parent, pok := m.nodes[_mem_parent_path(norm)]; pok {
		_mem_remove_child(parent, node.path)
	}
	delete_key(&m.nodes, node.path)
	_mem_node_release(m, node)
	return nil
}

@(private="file")
_mem_rename :: proc(data: rawptr, old_dir: rawptr, old_path: string, new_dir: rawptr, new_path: string) -> os.Error {
	m := (^_Mem_VFS)(data)
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	old_norm := _mem_resolve(m, old_dir, old_path) or_return
	defer delete(old_norm, m.allocator)
	new_norm := _mem_resolve(m, new_dir, new_path) or_return
	defer delete(new_norm, m.allocator)
	if old_norm == "" || new_norm == "" {
		return .Invalid_Path
	}
	if old_norm == new_norm {
		return nil
	}
	node, ok := m.nodes[old_norm]
	if !ok {
		return .Not_Exist
	}
	dst_parent, dpok := m.nodes[_mem_parent_path(new_norm)]
	if !dpok {
		return .Not_Exist
	}
	if !dst_parent.is_dir {
		return .Invalid_Dir
	}
	if existing, eok := m.nodes[new_norm]; eok {
		if existing.is_dir {
			return .Is_Dir
		}
		_mem_remove_child(dst_parent, existing.path)
		delete_key(&m.nodes, existing.path)
		_mem_node_release(m, existing)
	}

	to_move := make([dynamic]^_Mem_Node, m.allocator) or_return
	defer delete(to_move)
	append(&to_move, node) or_return
	if node.is_dir {
		prefix := strings.concatenate({old_norm, "/"}, m.allocator) or_return
		defer delete(prefix, m.allocator)
		for p, n in m.nodes {
			if strings.has_prefix(p, prefix) {
				append(&to_move, n) or_return
			}
		}
	}

	if old_parent, opok := m.nodes[_mem_parent_path(old_norm)]; opok {
		_mem_remove_child(old_parent, node.path)
	}
	for n in to_move {
		delete_key(&m.nodes, n.path)
	}
	for n in to_move {
		suffix := n.path[len(old_norm):]
		updated := strings.concatenate({new_norm, suffix}, m.allocator) or_return
		delete(n.path, m.allocator)
		n.path = updated
		m.nodes[n.path] = n
	}
	for n in to_move {
		if n.is_dir {
			clear(&n.children)
		}
	}
	for n in to_move {
		if n == node {
			_ = _mem_add_child(dst_parent, n.path)
		} else if p, pok := m.nodes[_mem_parent_path(n.path)]; pok {
			_ = _mem_add_child(p, n.path)
		}
	}
	return nil
}

@(private="file")
_mem_abspath :: proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (res: string, err: os.Error) {
	m := (^_Mem_VFS)(data)
	sync.rw_mutex_shared_lock(&m.mu)
	defer sync.rw_mutex_shared_unlock(&m.mu)

	norm := _mem_resolve(m, dir, path) or_return
	defer delete(norm, m.allocator)
	if norm == "" {
		return strings.clone("/", allocator)
	}
	return strings.concatenate({"/", norm}, allocator)
}

@(private="file")
_mem_dir_open :: proc(data: rawptr, dir: rawptr) -> (dh: rawptr, err: os.Error) {
	m := (^_Mem_VFS)(data)
	mh := (^_Mem_Handle)(dir)
	if mh == nil || mh.node == nil || !mh.node.is_dir {
		return nil, .Invalid_Dir
	}
	sync.rw_mutex_shared_lock(&m.mu)
	defer sync.rw_mutex_shared_unlock(&m.mu)

	it := new(_Mem_Dir_Iter, m.allocator) or_return
	it.entries.allocator = m.allocator
	for child in mh.node.children {
		cloned := strings.clone(child, m.allocator) or_return
		append(&it.entries, cloned) or_return
	}
	slice.sort(it.entries[:])
	return it, nil
}

@(private="file")
_mem_dir_next :: proc(data: rawptr, dh: rawptr, allocator: runtime.Allocator) -> (fi: os.File_Info, ok: bool, err: os.Error) {
	m := (^_Mem_VFS)(data)
	it := (^_Mem_Dir_Iter)(dh)
	if it == nil {
		return {}, false, .Invalid_Dir
	}
	sync.rw_mutex_shared_lock(&m.mu)
	defer sync.rw_mutex_shared_unlock(&m.mu)

	for it.index < len(it.entries) {
		path := it.entries[it.index]
		it.index += 1
		node, exists := m.nodes[path]
		if !exists {
			continue
		}
		fi, err = _mem_fill_info(node, allocator)
		if err != nil {
			return {}, false, err
		}
		return fi, true, nil
	}
	return {}, false, nil
}

@(private="file")
_mem_dir_close :: proc(data: rawptr, dh: rawptr) -> os.Error {
	m := (^_Mem_VFS)(data)
	it := (^_Mem_Dir_Iter)(dh)
	if it == nil {
		return nil
	}
	for e in it.entries {
		delete(e, m.allocator)
	}
	delete(it.entries)
	free(it, m.allocator)
	return nil
}

@(private="file")
_mem_zero_range :: proc(data: rawptr, h: rawptr, offset, length: i64) -> os.Error {
	m := (^_Mem_VFS)(data)
	mh := (^_Mem_Handle)(h)
	if mh == nil || mh.node == nil {
		return .Invalid_File
	}
	if offset < 0 || length < 0 {
		return .Invalid_Offset
	}
	sync.rw_mutex_lock(&m.mu)
	defer sync.rw_mutex_unlock(&m.mu)

	if mh.node.is_dir {
		return .Is_Dir
	}
	end := offset + length
	if end > i64(len(mh.node.data)) {
		resize(&mh.node.data, int(end)) or_return
	}
	runtime.mem_zero(raw_data(mh.node.data[offset:]), int(length))
	mh.node.mtime_ns = time.now()._nsec
	return nil
}

@(private="file", rodata)
_mem_vfs_vtable := os.VFS_VTable{
	query      = _mem_query,
	open       = _mem_open,
	close      = _mem_close,
	read_at    = _mem_read_at,
	write_at   = _mem_write_at,
	truncate   = _mem_truncate,
	stat       = _mem_stat,
	fstat      = _mem_fstat,
	mkdir      = _mem_mkdir,
	remove     = _mem_remove,
	rename     = _mem_rename,
	abspath    = _mem_abspath,
	dir_open   = _mem_dir_open,
	dir_next   = _mem_dir_next,
	dir_close  = _mem_dir_close,
	zero_range = _mem_zero_range,
}

@(test)
test_vfs_mem_basic_io :: proc(t: ^testing.T) {
	m: _Mem_VFS
	root := _mem_vfs_init(&m)
	defer _mem_vfs_destroy(&m)

	info := os.vfs_query(root)
	testing.expect_value(t, info.name, "mem")
	testing.expect(t, .Read in info.capabilities)
	testing.expect(t, .Write in info.capabilities)
	testing.expect(t, .Random_Read in info.capabilities)
	testing.expect(t, .Zero_Range in info.capabilities)
	testing.expect_value(t, info.lookback_window, i64(-1))

	testing.expect(t, os.is_dir(".", root))
	testing.expect(t, !os.is_file(".", root))
	testing.expect_value(t, os.close(root), nil)
	testing.expect(t, os.is_dir(".", root))

	testing.expect_value(t, os.make_directory_all("a/b", vfs = root), nil)
	testing.expect(t, os.is_dir("a/b", root))

	// As without `vfs`: an existing directory is not an error, an existing file is `.Exist`.
	testing.expect_value(t, os.make_directory("a", vfs = root), nil)
	testing.expect_value(t, os.make_directory_all("a/b", vfs = root), nil)
	testing.expect_value(t, os.write_entire_file("a/file", "x", vfs = root), nil)
	testing.expect_value(t, os.make_directory("a/file", vfs = root), os.Error(os.General_Error.Exist))
	testing.expect_value(t, os.make_directory_all("a/file/below", vfs = root), os.Error(os.General_Error.Exist))
	testing.expect_value(t, os.make_directory("", vfs = root), os.Error(os.General_Error.Invalid_Path))
	testing.expect_value(t, os.remove("a/file", root), nil)

	f, oerr := os.open("a/b/file.txt", {.Read, .Write, .Create, .Trunc}, vfs = root)
	testing.expect_value(t, oerr, nil)
	testing.expect(t, os.is_file("a/b/file.txt", root))

	s := os.to_stream(f)
	_, werr := io.write_string(s, "hello world")
	testing.expect_value(t, werr, nil)
	testing.expect_value(t, os.flush(f), nil)
	testing.expect_value(t, os.sync(f), nil)

	pos, serr := os.seek(f, 0, .Start)
	testing.expect_value(t, serr, nil)
	testing.expect_value(t, pos, i64(0))

	buf: [11]u8
	rn, rerr := io.read_full(s, buf[:])
	testing.expect_value(t, rerr, nil)
	testing.expect_value(t, rn, 11)
	testing.expect_value(t, string(buf[:]), "hello world")

	testing.expect_value(t, os.zero_range(f, 5, 1), nil)
	zbuf: [1]u8
	zn, zerr := os.read_at(f, zbuf[:], 5)
	testing.expect_value(t, zerr, nil)
	testing.expect_value(t, zn, 1)
	testing.expect_value(t, zbuf[0], u8(0))

	testing.expect_value(t, os.truncate(f, 5), nil)
	sz, szerr := os.file_size(f)
	testing.expect_value(t, szerr, nil)
	testing.expect_value(t, sz, i64(5))
	testing.expect_value(t, os.close(f), nil)

	abs_p, aerr := os.get_absolute_path("a/b/file.txt", context.allocator, root)
	testing.expect_value(t, aerr, nil)
	defer delete(abs_p)
	testing.expect_value(t, abs_p, "/a/b/file.txt")

	testing.expect_value(t, os.rename("a/b/file.txt", "renamed.txt", root, root), nil)
	testing.expect(t, !os.exists("a/b/file.txt", root))
	got, gerr := os.read_entire_file("renamed.txt", context.allocator, vfs = root)
	testing.expect_value(t, gerr, nil)
	defer delete(got)
	testing.expect_value(t, string(got), "hello")

	testing.expect_value(t, os.remove_all("a", root), nil)
	testing.expect(t, !os.exists("a", root))
}

@(test)
test_vfs_mem_append_seek_fstat :: proc(t: ^testing.T) {
	m: _Mem_VFS
	root := _mem_vfs_init(&m)
	defer _mem_vfs_destroy(&m)

	testing.expect_value(t, os.write_entire_file("log.txt", "abc", vfs = root), nil)
	f, oerr := os.open("log.txt", {.Read, .Write, .Append}, vfs = root)
	testing.expect_value(t, oerr, nil)
	defer os.close(f)

	// `.Append` writes at the end, wherever the cursor is.
	_, s0err := os.seek(f, 0, .Start)
	testing.expect_value(t, s0err, nil)
	_, werr := os.write_string(f, "de")
	testing.expect_value(t, werr, nil)

	end, eerr := os.seek(f, 0, .End)
	testing.expect_value(t, eerr, nil)
	testing.expect_value(t, end, i64(5))
	back, berr := os.seek(f, -2, .Current)
	testing.expect_value(t, berr, nil)
	testing.expect_value(t, back, i64(3))
	buf: [2]u8
	n, rerr := os.read(f, buf[:])
	testing.expect_value(t, rerr, nil)
	testing.expect_value(t, string(buf[:n]), "de")
	_, neg_err := os.seek(f, -1, .Start)
	testing.expect_value(t, neg_err, os.Error(io.Error.Invalid_Offset))

	fi, ferr := os.fstat(f, context.allocator)
	testing.expect_value(t, ferr, nil)
	defer os.file_info_delete(fi, context.allocator)
	testing.expect_value(t, fi.size, i64(5))
	testing.expect_value(t, fi.type, os.File_Type.Regular)
	testing.expect_value(t, fi.name, "log.txt")

	modes := io.query(os.to_stream(f))
	testing.expect(t, modes >= {.Read, .Read_At, .Write, .Write_At, .Seek, .Size})
}

// A provider without `dir_next` can't be listed; one iterator moves from an OS directory to a VFS one without leaking.
@(test)
test_vfs_mem_dir_iterators :: proc(t: ^testing.T) {
	m: _Mem_VFS
	root := _mem_vfs_init(&m)
	defer _mem_vfs_destroy(&m)
	testing.expect_value(t, os.write_entire_file("one.txt", "1", vfs = root), nil)

	no_next := _mem_vfs_vtable
	no_next.dir_next = nil
	limited: os.VFS_File
	limited_root := os.vfs_root_init(&limited, &no_next, &m, &m.root_handle)
	_, lerr := os.read_all_directory(limited_root, context.allocator)
	testing.expect_value(t, lerr, os.Error(io.Error.Unsupported))

	tmp_dir, terr := os.make_directory_temp("", "odin-vfs-iter-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	os_dir, oerr := os.open(tmp_dir)
	testing.expect_value(t, oerr, nil)
	defer os.close(os_dir)
	testing.expect_value(t, os.write_entire_file("disk.txt", "d", vfs = os_dir), nil)

	it := os.read_directory_iterator_create(os_dir)
	defer os.read_directory_iterator_destroy(&it)
	for _ in os.read_directory_iterator(&it) {
	}
	os.read_directory_iterator_init(&it, root)
	names := 0
	for fi in os.read_directory_iterator(&it) {
		testing.expect_value(t, fi.name, "one.txt")
		names += 1
	}
	testing.expect_value(t, names, 1)
}

@(test)
test_vfs_mem_dirs_walker_and_confinement :: proc(t: ^testing.T) {
	m: _Mem_VFS
	root := _mem_vfs_init(&m)
	defer _mem_vfs_destroy(&m)

	testing.expect_value(t, os.make_directory_all("sub/deep", vfs = root), nil)
	testing.expect_value(t, os.write_entire_file("top.txt", "top", vfs = root), nil)
	testing.expect_value(t, os.write_entire_file("sub/mid.txt", "mid", vfs = root), nil)
	testing.expect_value(t, os.write_entire_file("sub/deep/leaf.txt", "leaf", vfs = root), nil)

	entries, lerr := os.read_all_directory(root, context.allocator)
	testing.expect_value(t, lerr, nil)
	defer os.file_info_slice_delete(entries, context.allocator)
	testing.expect_value(t, len(entries), 2)
	testing.expect_value(t, entries[0].name, "sub")
	testing.expect_value(t, entries[1].name, "top.txt")

	w := os.walker_create(root)
	defer os.walker_destroy(&w)
	count := 0
	for _ in os.walker_walk(&w) {
		count += 1
	}
	_, werr := os.walker_error(&w)
	testing.expect_value(t, werr, nil)
	testing.expect_value(t, count, 5)

	sub, serr := os.open("sub", vfs = root)
	testing.expect_value(t, serr, nil)
	defer os.close(sub)

	sw := os.walker_create(sub)
	defer os.walker_destroy(&sw)
	sub_count := 0
	for _ in os.walker_walk(&sw) {
		sub_count += 1
	}
	_, swerr := os.walker_error(&sw)
	testing.expect_value(t, swerr, nil)
	testing.expect_value(t, sub_count, 3)

	denied := os.Error(.Permission_Denied)
	_, esc1 := os.open("../top.txt", vfs = sub)
	testing.expect_value(t, esc1, denied)
	_, esc2 := os.stat("..", context.allocator, sub)
	testing.expect_value(t, esc2, denied)
	testing.expect_value(t, os.remove("../top.txt", sub), denied)
	for bp in ([]string{"/top.txt", "\\top.txt", "/\\top.txt", "\\/top.txt"}) {
		_, esc := os.open(bp, vfs = root)
		testing.expect_value(t, esc, denied)
	}
	_, nul_err := os.open("foo\x00bar", vfs = root)
	testing.expect_value(t, nul_err, os.Error(os.General_Error.Invalid_Path))
	// A VFS path never reaches the OS as is, so a `:` is just a character: no drive, no stream.
	for name in ([]string{"C:\\Windows", "top.txt:stream"}) {
		_, nerr := os.open(name, vfs = root)
		testing.expect_value(t, nerr, os.Error(os.General_Error.Not_Exist))
	}

	in_bounds, ierr := os.read_entire_file("deep/../mid.txt", context.allocator, vfs = sub)
	testing.expect_value(t, ierr, nil)
	defer delete(in_bounds)
	testing.expect_value(t, string(in_bounds), "mid")
}

@(test)
test_copy_close :: proc(t: ^testing.T) {
	src, dst: _Mem_VFS
	r1 := _mem_vfs_init(&src)
	defer _mem_vfs_destroy(&src)
	r2 := _mem_vfs_init(&dst)
	defer _mem_vfs_destroy(&dst)

	vt := _mem_vfs_vtable
	vt.close = proc(data: rawptr, h: rawptr) -> os.Error {
		_mem_close(data, h) or_return
		return .Invalid_File
	}
	dst.root_file.vtable = &vt

	testing.expect_value(t, os.write_entire_file("input", "data", vfs = r1), nil)
	testing.expect_value(t, os.copy_file("out", "input", r2, r1), os.Error(os.General_Error.Invalid_File))

	vt.write_at = nil
	testing.expect_value(t, os.copy_file("out", "input", r2, r1), os.Error(io.Error.Unsupported))
}

@(test)
test_vfs_mem_cross_vfs_and_forward_only :: proc(t: ^testing.T) {
	m1, m2: _Mem_VFS
	r1 := _mem_vfs_init(&m1)
	defer _mem_vfs_destroy(&m1)
	r2 := _mem_vfs_init(&m2, context.allocator, forward_only = true, lookback_window = 4)
	defer _mem_vfs_destroy(&m2)

	testing.expect_value(t, os.write_entire_file("hello.txt", "0123456789", vfs = r1), nil)

	testing.expect_value(t, os.copy_file("copied.txt", "hello.txt", r2, r1), nil)
	testing.expect_value(t, os.rename("hello.txt", "moved.txt", r1, r2), os.Error(io.Error.Unsupported))

	tmp_dir, terr := os.make_directory_temp("", "odin-vfs-cross-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	os_dir, oerr := os.open(tmp_dir)
	testing.expect_value(t, oerr, nil)
	defer os.close(os_dir)

	testing.expect_value(t, os.copy_file("from_mem.txt", "hello.txt", os_dir, r1), nil)
	testing.expect_value(t, os.rename("hello.txt", "nope.txt", r1, os_dir), os.Error(io.Error.Unsupported))

	disk_bytes, derr := os.read_entire_file("from_mem.txt", context.allocator, vfs = os_dir)
	testing.expect_value(t, derr, nil)
	defer delete(disk_bytes)
	testing.expect_value(t, string(disk_bytes), "0123456789")

	f, ferr := os.open("copied.txt", vfs = r2)
	testing.expect_value(t, ferr, nil)
	defer os.close(f)

	buf: [4]u8
	_, r1err := os.read_at(f, buf[:], 0)
	testing.expect_value(t, r1err, nil)
	_, r2err := os.read_at(f, buf[:], 4)
	testing.expect_value(t, r2err, nil)
	_, lb_ok := os.read_at(f, buf[:], 4)
	testing.expect_value(t, lb_ok, nil)
	_, lb_fail := os.read_at(f, buf[:], 0)
	testing.expect_value(t, lb_fail, os.Error(io.Error.Unsupported))
}

@(private="file")
_Mem_Worker :: struct {
	root:   ^os.File,
	id:     int,
	failed: ^int,
}

@(test)
test_vfs_mem_concurrent_threads :: proc(t: ^testing.T) {
	when !thread.IS_SUPPORTED {
		return
	}
	m: _Mem_VFS
	root := _mem_vfs_init(&m)
	defer _mem_vfs_destroy(&m)

	testing.expect_value(t, os.write_entire_file("shared.txt", "shared payload", vfs = root), nil)

	failed := 0
	workers: [4]_Mem_Worker
	threads: [4]^thread.Thread

	worker_proc :: proc(th: ^thread.Thread) {
		w := (^_Mem_Worker)(th.data)
		names := [4]string{"t0.txt", "t1.txt", "t2.txt", "t3.txt"}
		my_name := names[w.id]
		_ = os.close(w.root)
		for _ in 0 ..< 40 {
			data, rerr := os.read_entire_file("shared.txt", context.allocator, vfs = w.root)
			if rerr != nil || string(data) != "shared payload" {
				sync.atomic_add(w.failed, 1)
			}
			delete(data)

			if werr := os.write_entire_file(my_name, "thread data", vfs = w.root); werr != nil {
				sync.atomic_add(w.failed, 1)
			}
			got, gerr := os.read_entire_file(my_name, context.allocator, vfs = w.root)
			if gerr != nil || string(got) != "thread data" {
				sync.atomic_add(w.failed, 1)
			}
			delete(got)
			if derr := os.remove(my_name, w.root); derr != nil {
				sync.atomic_add(w.failed, 1)
			}
		}
	}

	for i in 0 ..< 4 {
		workers[i] = {root = root, id = i, failed = &failed}
		threads[i] = thread.create(worker_proc)
		threads[i].data = &workers[i]
		thread.start(threads[i])
	}
	for i in 0 ..< 4 {
		thread.join(threads[i])
		thread.destroy(threads[i])
	}

	testing.expect_value(t, failed, 0)
}
