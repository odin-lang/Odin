package archive

import "base:runtime"
import "core:io"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

_VFS_Backend :: struct {
	name:            string,
	read_ctx:        rawptr,
	write_ctx:       rawptr,
	writable:        bool,
	can_mutate_old:  bool,
	encrypts_writes: bool, // The writer encrypts what it writes, so an encrypted member may be rewritten
	serialize_reads: bool,
	open_member:     proc(read_ctx: rawptr, handle: Handle, options: Read_Options, allocator: runtime.Allocator) -> (io.Reader, Error),
	close_member:    proc(reader: io.Reader),
	extract_member:  proc(read_ctx: rawptr, handle: Handle, output: ^[dynamic]u8, options: Read_Options) -> Error,
	remove_entry:    proc(write_ctx: rawptr, path: string) -> Error,
	write_entry:     proc(write_ctx: rawptr, fi: File_Info, data: []u8, replace: bool) -> Error,
	has_existing:    proc(write_ctx: rawptr, path: string) -> bool,
}

_VFS_State :: struct {
	allocator:    runtime.Allocator,
	backend:      _VFS_Backend,
	read_options: Read_Options,
	mu:           sync.RW_Mutex,
	nodes:        map[string]^_VFS_Node,
	removed:      [dynamic]string,
	root_handle:  _VFS_Handle,
	root_file:    os.VFS_File,
	handles:      ^_VFS_Handle, // The open files, linked through `next`
	live:         int,
	closed:       bool,
}

@(private="file")
_VFS_Node :: struct {
	path:      string,
	type:      os.File_Type,
	explicit:  bool,
	member:    Handle,
	archived:  bool,
	orig_path: string,
	size:      i64,
	mode:      os.Permissions,
	mtime:     time.Time,
	ctime:     time.Time,
	atime:     time.Time,
	dirty:     bool,
	encrypted: bool,
	refs:      int,
	data:      [dynamic]u8, // A symlink's target, for a symlink
	children:  [dynamic]string,
}

@(private="file")
_VFS_Handle :: struct {
	node:        ^_VFS_Node,
	flags:       os.File_Flags,
	stream:      io.Reader,
	stream_open: bool,
	stream_pos:  i64,
	stream_mu:   sync.Mutex,
	prev, next:  ^_VFS_Handle,
}

@(private="file")
_VFS_Dir_Iter :: struct {
	entries: [dynamic]string,
	index:   int,
}

@(require_results)
_vfs_init :: proc(backend: _VFS_Backend, read_options: Read_Options, allocator: runtime.Allocator) -> (s: ^_VFS_State, err: Error) {
	s = new(_VFS_State, allocator) or_return
	defer if err != nil {
		_vfs_destroy(s)
	}
	s.allocator = allocator
	s.backend = backend
	s.read_options = read_options
	s.read_options.password = ""
	if len(read_options.password) > 0 {
		s.read_options.password = _secret_clone(read_options.password, allocator) or_return
	}
	s.nodes = make(map[string]^_VFS_Node, 16, allocator) or_return
	s.removed.allocator = allocator

	root := _vfs_node_new(s, "", true) or_return
	root.explicit = true
	s.nodes[root.path] = root
	s.root_handle = {node = root, flags = {.Read}}
	_ = os.vfs_root_init(&s.root_file, &_archive_vfs_vtable, s, &s.root_handle)
	return s, nil
}

_vfs_root :: proc "contextless" (s: ^_VFS_State) -> ^os.File {
	return &s.root_file.file
}

_vfs_set_read_options :: proc(s: ^_VFS_State, options: Read_Options) -> Error {
	sync.rw_mutex_lock(&s.mu)
	defer sync.rw_mutex_unlock(&s.mu)

	if len(options.password) > 0 {
		cloned := _secret_clone(options.password, s.allocator) or_return
		_secret_delete(transmute([]u8)s.read_options.password, s.allocator)
		s.read_options.password = cloned
	}
	if options.max_key_derivations != 0 {
		s.read_options.max_key_derivations = options.max_key_derivations
	}
	return nil
}

_vfs_add_member :: proc(s: ^_VFS_State, fi: File_Info) -> (err: Error) {
	if fi.type == .Anti {
		return nil
	}
	cleaned := _clean_member_path(fi.path)
	if cleaned == "" {
		return nil
	}
	norm, nerr := os.vfs_clean_relative_path(cleaned, s.allocator)
	if nerr != nil || norm == "" {
		delete(norm, s.allocator)
		return nil
	}
	defer delete(norm, s.allocator)

	if existing, exists := s.nodes[norm]; exists {
		// A directory implied by an earlier member's path, now listed itself.
		if fi.type == .Directory && existing.type == .Directory && !existing.explicit {
			_vfs_node_set_member(s, existing, fi) or_return
		}
		return nil
	}

	parent := _vfs_ensure_dir(s, _vfs_parent_path(norm)) or_return
	if parent.type != .Directory {
		return nil
	}
	node := _vfs_node_new(s, norm, fi.type == .Directory) or_return
	s.nodes[node.path] = node
	_vfs_node_set_member(s, node, fi) or_return
	_vfs_add_child(parent, node.path) or_return
	return nil
}

_vfs_flush_writer :: proc(s: ^_VFS_State) -> (err: Error) {
	if s == nil || !s.backend.writable {
		return nil
	}
	sync.rw_mutex_lock(&s.mu)
	defer sync.rw_mutex_unlock(&s.mu)

	if s.backend.can_mutate_old && s.backend.remove_entry != nil {
		// Each path leaves the list as it is freed, so a failure leaves only the unprocessed ones,
		// for `_vfs_destroy` or a retried commit.
		for len(s.removed) > 0 {
			orig := s.removed[len(s.removed) - 1]
			rerr := s.backend.remove_entry(s.backend.write_ctx, orig)
			if rerr != nil && rerr != General_Error.Not_Found {
				return rerr
			}
			pop(&s.removed)
			delete(orig, s.allocator)
		}
	}

	dirty_nodes := make([dynamic]^_VFS_Node, s.allocator) or_return
	defer delete(dirty_nodes)
	for path, node in s.nodes {
		if path != "" && node.dirty {
			append(&dirty_nodes, node) or_return
		}
	}
	slice.sort_by(dirty_nodes[:], proc(a, b: ^_VFS_Node) -> bool {
		return a.path < b.path
	})

	for node in dirty_nodes {
		fi := File_Info{
			path              = node.path,
			unix_mode         = transmute(u32)node.mode & UNIX_PERMISSION_MASK,
			modification_time = node.mtime,
			creation_time     = node.ctime,
			access_time       = node.atime,
		}
		data: []u8
		#partial switch node.type {
		case .Directory:
			fi.type = .Directory
		case .Symlink:
			fi.type = .Symlink
			fi.link_target = string(node.data[:])
			fi.size = i64(len(node.data))
		case .Regular:
			fi.type = .Regular
			fi.size = i64(len(node.data))
			data = node.data[:]
		case:
			return General_Error.Unsupported_Entry // `_vfs_check_mutable` keeps these clean
		}
		replace := s.backend.can_mutate_old && s.backend.has_existing != nil && s.backend.has_existing(s.backend.write_ctx, node.path)
		s.backend.write_entry(s.backend.write_ctx, fi, data, replace) or_return
		node.size = fi.size
		node.dirty = false
	}
	// The writer is done with the old archive members are read from: no more reads or changes.
	_vfs_close_locked(s)
	return nil
}

_vfs_destroy :: proc(s: ^_VFS_State) {
	if s == nil {
		return
	}
	sync.rw_mutex_lock(&s.mu)
	_vfs_close_locked(s)
	free_now := s.live == 0
	sync.rw_mutex_unlock(&s.mu)
	if free_now {
		_vfs_free(s)
	}
}

@(private="file")
_vfs_close_locked :: proc(s: ^_VFS_State) {
	s.closed = true
	for ah := s.handles; ah != nil; ah = ah.next {
		if ah.stream_open && s.backend.close_member != nil {
			s.backend.close_member(ah.stream)
			ah.stream_open = false
		}
	}
}

@(private="file")
_vfs_free :: proc(s: ^_VFS_State) {
	alloc := s.allocator
	for _, node in s.nodes {
		_vfs_node_release(s, node)
	}
	delete(s.nodes)
	for orig in s.removed {
		delete(orig, alloc)
	}
	delete(s.removed)
	_secret_delete(transmute([]u8)s.read_options.password, alloc)
	free(s, alloc)
}

@(private="file")
_vfs_node_new :: proc(s: ^_VFS_State, path: string, is_dir: bool) -> (node: ^_VFS_Node, err: runtime.Allocator_Error) {
	node = new(_VFS_Node, s.allocator) or_return
	defer if err != nil {
		free(node, s.allocator)
	}
	node.path = strings.clone(path, s.allocator) or_return
	node.type = .Directory if is_dir else .Regular
	node.mode = os.Permissions_Default_Directory if is_dir else os.Permissions_Default_File
	node.refs = 1
	node.data.allocator = s.allocator
	node.children.allocator = s.allocator
	return node, nil
}

@(private="file")
_vfs_node_set_member :: proc(s: ^_VFS_State, node: ^_VFS_Node, fi: File_Info) -> runtime.Allocator_Error {
	if node.orig_path == "" {
		node.orig_path = strings.clone(fi.path, s.allocator) or_return
	}
	node.explicit = true
	node.member = fi.handle
	node.archived = true
	node.encrypted = fi.encrypted
	node.size = fi.size
	node.mtime = fi.modification_time
	node.ctime = fi.creation_time
	node.atime = fi.access_time
	if fi.unix_mode != 0 {
		node.mode = to_os_permissions(fi)
	}
	if ft := to_os_file_type(fi); ft != .Undetermined {
		node.type = ft
	}
	return nil
}

@(private="file")
_vfs_create_node :: proc(s: ^_VFS_State, norm: string, is_dir: bool, perm: os.Permissions) -> (node: ^_VFS_Node, err: os.Error) {
	parent, pok := s.nodes[_vfs_parent_path(norm)]
	if !pok {
		return nil, .Not_Exist
	}
	if parent.type != .Directory {
		return nil, .Invalid_Dir
	}
	node = _vfs_node_new(s, norm, is_dir) or_return
	node.explicit = true
	node.dirty = true
	if perm != {} {
		node.mode = perm
	}
	now := time.now()
	node.mtime, node.ctime, node.atime = now, now, now
	s.nodes[node.path] = node
	if cerr := _vfs_add_child(parent, node.path); cerr != nil {
		delete_key(&s.nodes, node.path)
		_vfs_node_release(s, node)
		return nil, cerr
	}
	return node, nil
}

@(private="file")
_vfs_node_release :: proc(s: ^_VFS_State, node: ^_VFS_Node) {
	node.refs -= 1
	if node.refs > 0 {
		return
	}
	delete(node.path, s.allocator)
	delete(node.orig_path, s.allocator)
	delete(node.data)
	delete(node.children)
	free(node, s.allocator)
}

@(private="file")
_vfs_parent_path :: proc(path: string) -> string {
	idx := strings.last_index_byte(path, '/')
	if idx < 0 {
		return ""
	}
	return path[:idx]
}

@(private="file")
_vfs_base_name :: proc(path: string) -> string {
	idx := strings.last_index_byte(path, '/')
	if idx < 0 {
		return path
	}
	return path[idx + 1:]
}

@(private="file")
_vfs_add_child :: proc(parent: ^_VFS_Node, child_path: string) -> runtime.Allocator_Error {
	for c in parent.children {
		if c == child_path {
			return nil
		}
	}
	_, err := append(&parent.children, child_path)
	return err
}

@(private="file")
_vfs_remove_child :: proc(parent: ^_VFS_Node, child_path: string) {
	for c, i in parent.children {
		if c == child_path {
			ordered_remove(&parent.children, i)
			return
		}
	}
}

@(private="file")
_vfs_ensure_dir :: proc(s: ^_VFS_State, path: string) -> (dir: ^_VFS_Node, err: runtime.Allocator_Error) {
	if existing, ok := s.nodes[path]; ok {
		return existing, nil
	}
	parent := _vfs_ensure_dir(s, _vfs_parent_path(path)) or_return
	node := _vfs_node_new(s, path, true) or_return
	s.nodes[node.path] = node
	_vfs_add_child(parent, node.path) or_return
	return node, nil
}

@(private="file")
_vfs_resolve :: proc(s: ^_VFS_State, dir: rawptr, path: string) -> (norm: string, err: os.Error) {
	if s.closed {
		return "", io.Error.Closed
	}
	dh := (^_VFS_Handle)(dir)
	if dh.node.type != .Directory {
		return "", .Invalid_Dir
	}
	return os.vfs_resolve_subpath(dh.node.path, path, s.allocator)
}

@(private="file")
_vfs_materialize :: proc(s: ^_VFS_State, node: ^_VFS_Node, discard := false) -> os.Error {
	if node.dirty {
		return nil
	}
	_vfs_check_mutable(s, node) or_return
	if node.archived && !discard {
		if s.backend.extract_member == nil {
			return .Unsupported
		}
		clear(&node.data)
		if err := s.backend.extract_member(s.backend.read_ctx, node.member, &node.data, s.read_options); err != nil {
			return _archive_error_to_os_error(err)
		}
	}
	// `commit` writes the node anew, so the old member goes, whatever path the writer files it under.
	_vfs_record_removed(s, node) or_return
	node.dirty = true
	return nil
}

@(private="file")
_vfs_check_mutable :: proc(s: ^_VFS_State, node: ^_VFS_Node) -> os.Error {
	if !s.backend.can_mutate_old {
		return .Unsupported
	}
	#partial switch node.type {
	case .Regular, .Directory, .Symlink:
	case:
		return .Unsupported
	}
	if node.encrypted && !s.backend.encrypts_writes {
		return .Permission_Denied
	}
	return nil
}

@(private="file")
_vfs_span_end :: proc "contextless" (offset, length: i64) -> (end: int, err: os.Error) {
	if offset < 0 || length < 0 || offset > i64(max(int)) || length > i64(max(int)) - offset {
		return 0, .Invalid_Offset
	}
	return int(offset + length), nil
}

@(private="file")
_vfs_mutable_node :: proc(s: ^_VFS_State, ah: ^_VFS_Handle) -> (node: ^_VFS_Node, err: os.Error) {
	if s.closed {
		return nil, io.Error.Closed
	}
	if .Write not_in ah.flags && .Append not_in ah.flags {
		return nil, .Permission_Denied
	}
	node = ah.node
	if node.type == .Directory {
		return nil, .Is_Dir
	}
	_vfs_materialize(s, node) or_return
	return node, nil
}

@(private="file")
_vfs_record_removed :: proc(s: ^_VFS_State, node: ^_VFS_Node) -> os.Error {
	if node.orig_path == "" {
		return nil
	}
	append(&s.removed, node.orig_path) or_return
	node.orig_path = ""
	return nil
}

@(private="file")
_vfs_fill_info :: proc(node: ^_VFS_Node, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	fullpath: string
	if node.path == "" {
		fullpath = strings.clone("/", allocator) or_return
	} else {
		fullpath = strings.concatenate({"/", node.path}, allocator) or_return
	}
	name := "/" if node.path == "" else fullpath[len(fullpath) - len(_vfs_base_name(node.path)):]
	size := i64(len(node.data)) if node.dirty && node.type != .Directory else node.size
	return {
		fullpath          = fullpath,
		name              = name,
		size              = size,
		mode              = node.mode,
		type              = node.type,
		creation_time     = node.ctime,
		modification_time = node.mtime,
		access_time       = node.atime,
	}, nil
}

@(private="file")
_archive_error_to_os_error :: proc(err: Error) -> os.Error {
	if err == nil {
		return nil
	}
	#partial switch e in err {
	case os.Error:
		return e
	case io.Error:
		return e
	case runtime.Allocator_Error:
		return e
	case General_Error:
		#partial switch e {
		case .None:                 return nil
		case .Not_Found:            return .Not_Exist
		case .Exists:               return .Exist
		case .Unsafe_Path:          return .Invalid_Path
		case .Not_Seekable, .Incompatible_Options, .Unsupported_Method, .Unsupported_Entry, .Encrypted:
			return .Unsupported
		case .Wrong_Password, .Authentication_Failed:
			return .Permission_Denied
		}
	}
	return .Unknown
}

@(private="file")
_avfs_query :: proc(data: rawptr) -> (info: os.VFS_Info) {
	s := (^_VFS_State)(data)
	info.name = s.backend.name
	info.capabilities = {.Read, .Dirs}
	if s.backend.writable {
		// Changes are kept in memory until `commit`.
		info.capabilities += {.Write, .Create, .Random_Write}
		if s.backend.can_mutate_old {
			info.capabilities += {.Delete, .Rename, .Zero_Range}
		}
	}
	if s.backend.open_member == nil {
		// No old members to stream: every file's contents are in memory.
		info.capabilities += {.Random_Read}
		info.lookback_window = -1
	}
	return
}

@(private="file")
_avfs_open :: proc(data: rawptr, dir: rawptr, path: string, flags: os.File_Flags, perm: os.Permissions) -> (h: rawptr, err: os.Error) {
	s := (^_VFS_State)(data)
	wants_write := (.Write in flags) || (.Create in flags) || (.Trunc in flags) || (.Append in flags)
	if wants_write && !s.backend.writable {
		return nil, .Permission_Denied
	}

	sync.rw_mutex_lock(&s.mu)
	defer sync.rw_mutex_unlock(&s.mu)

	norm := _vfs_resolve(s, dir, path) or_return
	defer delete(norm, s.allocator)

	node, exists := s.nodes[norm]
	switch {
	case exists && .Create in flags && .Excl in flags:
		return nil, .Exist
	case exists && wants_write:
		if node.type == .Directory {
			return nil, .Is_Dir
		}
		if .Trunc in flags {
			_vfs_materialize(s, node, discard = true) or_return
			clear(&node.data)
			node.mtime = time.now()
		} else if !node.dirty {
			// Fail now rather than at the first write, but leave the member unchanged until then.
			_vfs_check_mutable(s, node) or_return
		}
	case exists:
	case .Create not_in flags:
		return nil, .Not_Exist
	case norm == "":
		return nil, .Is_Dir
	case:
		node = _vfs_create_node(s, norm, false, perm) or_return
	}

	ah := new(_VFS_Handle, s.allocator) or_return
	node.refs += 1
	ah.node = node
	ah.flags = flags
	ah.next = s.handles
	if s.handles != nil {
		s.handles.prev = ah
	}
	s.handles = ah
	s.live += 1
	return ah, nil
}

@(private="file")
_avfs_close :: proc(data: rawptr, h: rawptr) -> os.Error {
	s := (^_VFS_State)(data)
	ah := (^_VFS_Handle)(h)
	sync.rw_mutex_lock(&s.mu)
	if ah.stream_open && s.backend.close_member != nil {
		s.backend.close_member(ah.stream)
	}
	if ah.prev != nil {
		ah.prev.next = ah.next
	} else {
		s.handles = ah.next
	}
	if ah.next != nil {
		ah.next.prev = ah.prev
	}
	_vfs_node_release(s, ah.node)
	free(ah, s.allocator)
	free_now := _vfs_unlive(s)
	sync.rw_mutex_unlock(&s.mu)
	if free_now {
		_vfs_free(s)
	}
	return nil
}

@(private="file")
_vfs_unlive :: proc "contextless" (s: ^_VFS_State) -> bool {
	s.live -= 1
	return s.closed && s.live == 0
}

@(private="file")
_avfs_read_at :: proc(data: rawptr, h: rawptr, p: []byte, offset: i64) -> (int, os.Error) {
	s := (^_VFS_State)(data)
	ah := (^_VFS_Handle)(h)
	if offset < 0 {
		return 0, .Invalid_Offset
	}

	if s.backend.serialize_reads {
		sync.rw_mutex_lock(&s.mu)
	} else {
		sync.rw_mutex_shared_lock(&s.mu)
	}
	defer {
		if s.backend.serialize_reads {
			sync.rw_mutex_unlock(&s.mu)
		} else {
			sync.rw_mutex_shared_unlock(&s.mu)
		}
	}
	sync.mutex_lock(&ah.stream_mu)
	defer sync.mutex_unlock(&ah.stream_mu)

	if s.closed {
		return 0, io.Error.Closed
	}
	node := ah.node
	if node.type == .Directory {
		return 0, .Is_Dir
	}
	if node.dirty || !node.archived {
		if offset >= i64(len(node.data)) {
			return 0, .EOF
		}
		return copy(p, node.data[offset:]), nil
	}
	if node.size >= 0 && offset >= node.size {
		return 0, .EOF
	}
	if !ah.stream_open {
		if s.backend.open_member == nil {
			return 0, .Unsupported
		}
		stream, merr := s.backend.open_member(s.backend.read_ctx, node.member, s.read_options, s.allocator)
		if merr != nil {
			return 0, _archive_error_to_os_error(merr)
		}
		ah.stream = stream
		ah.stream_open = true
		ah.stream_pos = 0
	}
	if offset < ah.stream_pos {
		return 0, .Unsupported
	}
	if offset > ah.stream_pos {
		skip_buf: [4096]u8
		for ah.stream_pos < offset {
			want := min(i64(len(skip_buf)), offset - ah.stream_pos)
			sn, serr := io.read(ah.stream, skip_buf[:want])
			ah.stream_pos += i64(sn)
			if serr == .EOF {
				return 0, .EOF
			}
			if serr != nil {
				return 0, serr
			}
			if sn == 0 {
				return 0, .EOF
			}
		}
	}
	n, rerr := io.read(ah.stream, p)
	ah.stream_pos += i64(n)
	return n, rerr
}

@(private="file")
_avfs_write_at :: proc(data: rawptr, h: rawptr, p: []byte, offset: i64) -> (n: int, err: os.Error) {
	s := (^_VFS_State)(data)
	end := _vfs_span_end(offset, i64(len(p))) or_return
	sync.rw_mutex_lock(&s.mu)
	defer sync.rw_mutex_unlock(&s.mu)

	node := _vfs_mutable_node(s, (^_VFS_Handle)(h)) or_return
	if end > len(node.data) {
		resize(&node.data, end) or_return
	}
	n = copy(node.data[offset:], p)
	node.mtime = time.now()
	return n, nil
}

@(private="file")
_avfs_truncate :: proc(data: rawptr, h: rawptr, size: i64) -> os.Error {
	s := (^_VFS_State)(data)
	end := _vfs_span_end(size, 0) or_return
	sync.rw_mutex_lock(&s.mu)
	defer sync.rw_mutex_unlock(&s.mu)

	node := _vfs_mutable_node(s, (^_VFS_Handle)(h)) or_return
	resize(&node.data, end) or_return
	node.mtime = time.now()
	return nil
}

@(private="file")
_avfs_zero_range :: proc(data: rawptr, h: rawptr, offset, length: i64) -> os.Error {
	s := (^_VFS_State)(data)
	end := _vfs_span_end(offset, length) or_return
	sync.rw_mutex_lock(&s.mu)
	defer sync.rw_mutex_unlock(&s.mu)

	node := _vfs_mutable_node(s, (^_VFS_Handle)(h)) or_return
	if end > len(node.data) {
		resize(&node.data, end) or_return
	}
	runtime.mem_zero(raw_data(node.data[offset:]), int(length))
	node.mtime = time.now()
	return nil
}

@(private="file")
_avfs_stat :: proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	s := (^_VFS_State)(data)
	sync.rw_mutex_shared_lock(&s.mu)
	defer sync.rw_mutex_shared_unlock(&s.mu)

	norm := _vfs_resolve(s, dir, path) or_return
	defer delete(norm, s.allocator)
	node, ok := s.nodes[norm]
	if !ok {
		return {}, .Not_Exist
	}
	return _vfs_fill_info(node, allocator)
}

@(private="file")
_avfs_fstat :: proc(data: rawptr, h: rawptr, allocator: runtime.Allocator) -> (fi: os.File_Info, err: os.Error) {
	s := (^_VFS_State)(data)
	sync.rw_mutex_shared_lock(&s.mu)
	defer sync.rw_mutex_shared_unlock(&s.mu)
	if s.closed {
		return {}, io.Error.Closed
	}
	return _vfs_fill_info((^_VFS_Handle)(h).node, allocator)
}

@(private="file")
_avfs_mkdir :: proc(data: rawptr, dir: rawptr, path: string, perm: os.Permissions) -> os.Error {
	s := (^_VFS_State)(data)
	if !s.backend.writable {
		return .Permission_Denied
	}
	sync.rw_mutex_lock(&s.mu)
	defer sync.rw_mutex_unlock(&s.mu)

	norm := _vfs_resolve(s, dir, path) or_return
	defer delete(norm, s.allocator)
	if _, exists := s.nodes[norm]; exists {
		return .Exist
	}
	_, err := _vfs_create_node(s, norm, true, perm)
	return err
}

@(private="file")
_avfs_remove :: proc(data: rawptr, dir: rawptr, path: string) -> os.Error {
	s := (^_VFS_State)(data)
	if !s.backend.writable {
		return .Permission_Denied
	}
	if !s.backend.can_mutate_old {
		return .Unsupported
	}
	sync.rw_mutex_lock(&s.mu)
	defer sync.rw_mutex_unlock(&s.mu)

	norm := _vfs_resolve(s, dir, path) or_return
	defer delete(norm, s.allocator)
	if norm == "" || norm == (^_VFS_Handle)(dir).node.path {
		return .Permission_Denied
	}
	node, ok := s.nodes[norm]
	if !ok {
		return .Not_Exist
	}
	if node.type == .Directory && len(node.children) > 0 {
		return .Invalid_Dir
	}
	_vfs_record_removed(s, node) or_return
	if parent, pok := s.nodes[_vfs_parent_path(norm)]; pok {
		_vfs_remove_child(parent, node.path)
	}
	delete_key(&s.nodes, node.path)
	_vfs_node_release(s, node)
	return nil
}

@(private="file")
_avfs_rename :: proc(data: rawptr, old_dir: rawptr, old_path: string, new_dir: rawptr, new_path: string) -> (err: os.Error) {
	s := (^_VFS_State)(data)
	if !s.backend.writable {
		return .Permission_Denied
	}
	if !s.backend.can_mutate_old {
		return .Unsupported
	}
	sync.rw_mutex_lock(&s.mu)
	defer sync.rw_mutex_unlock(&s.mu)

	old_norm := _vfs_resolve(s, old_dir, old_path) or_return
	defer delete(old_norm, s.allocator)
	new_norm := _vfs_resolve(s, new_dir, new_path) or_return
	defer delete(new_norm, s.allocator)

	if old_norm == "" || new_norm == "" {
		return .Invalid_Path
	}
	if old_norm == new_norm {
		return nil
	}
	node, ok := s.nodes[old_norm]
	if !ok {
		return .Not_Exist
	}
	is_dir := node.type == .Directory
	if is_dir && strings.has_prefix(new_norm, old_norm) && len(new_norm) > len(old_norm) && new_norm[len(old_norm)] == '/' {
		return .Invalid_Path
	}
	dst_parent, dpok := s.nodes[_vfs_parent_path(new_norm)]
	if !dpok {
		return .Not_Exist
	}
	if dst_parent.type != .Directory {
		return .Invalid_Dir
	}
	existing, has_existing := s.nodes[new_norm]
	if has_existing && existing.type == .Directory {
		return .Is_Dir
	}

	// Everything that can fail comes first, so a failed rename changes nothing the caller can see.
	// (A member it already read stays where it was, its contents unchanged.)
	to_move := make([dynamic]^_VFS_Node, s.allocator) or_return
	defer delete(to_move)
	append(&to_move, node) or_return
	if is_dir {
		prefix := strings.concatenate({old_norm, "/"}, s.allocator) or_return
		defer delete(prefix, s.allocator)
		for p, n in s.nodes {
			if strings.has_prefix(p, prefix) {
				append(&to_move, n) or_return
			}
		}
	}
	for n in to_move {
		if !n.dirty {
			_vfs_check_mutable(s, n) or_return
		}
	}
	for n in to_move {
		if n.type != .Directory {
			_vfs_materialize(s, n) or_return
		}
	}
	new_paths := make([]string, len(to_move), s.allocator) or_return
	defer delete(new_paths, s.allocator)
	defer if err != nil {
		for p in new_paths {
			delete(p, s.allocator)
		}
	}
	for n, i in to_move {
		new_paths[i] = strings.concatenate({new_norm, n.path[len(old_norm):]}, s.allocator) or_return
	}
	reserve(&s.removed, len(s.removed) + len(to_move) + 1) or_return
	reserve(&dst_parent.children, len(dst_parent.children) + 1) or_return

	// From here on, nothing allocates beyond what was reserved: each map key is deleted before one
	// is added, and each moved directory gets back as many children as it had.
	if has_existing {
		_ = _vfs_record_removed(s, existing)
		_vfs_remove_child(dst_parent, existing.path)
		delete_key(&s.nodes, existing.path)
		_vfs_node_release(s, existing)
	}
	if old_parent, opok := s.nodes[_vfs_parent_path(old_norm)]; opok {
		_vfs_remove_child(old_parent, node.path)
	}
	for n in to_move {
		_ = _vfs_record_removed(s, n)
		n.dirty = true
		delete_key(&s.nodes, n.path)
		if n.type == .Directory {
			clear(&n.children)
		}
	}
	for n, i in to_move {
		delete(n.path, s.allocator)
		n.path = new_paths[i]
		s.nodes[n.path] = n
	}
	for n in to_move {
		if n == node {
			_ = _vfs_add_child(dst_parent, n.path)
		} else if p, pok := s.nodes[_vfs_parent_path(n.path)]; pok {
			_ = _vfs_add_child(p, n.path)
		}
	}
	return nil
}

@(private="file")
_avfs_abspath :: proc(data: rawptr, dir: rawptr, path: string, allocator: runtime.Allocator) -> (res: string, err: os.Error) {
	s := (^_VFS_State)(data)
	sync.rw_mutex_shared_lock(&s.mu)
	defer sync.rw_mutex_shared_unlock(&s.mu)

	norm := _vfs_resolve(s, dir, path) or_return
	defer delete(norm, s.allocator)
	if norm == "" {
		return strings.clone("/", allocator)
	}
	return strings.concatenate({"/", norm}, allocator)
}

@(private="file")
_avfs_dir_open :: proc(data: rawptr, dir: rawptr) -> (dh: rawptr, err: os.Error) {
	s := (^_VFS_State)(data)
	node := (^_VFS_Handle)(dir).node
	if node.type != .Directory {
		return nil, .Invalid_Dir
	}
	sync.rw_mutex_lock(&s.mu)
	defer sync.rw_mutex_unlock(&s.mu)
	if s.closed {
		return nil, io.Error.Closed
	}

	it := new(_VFS_Dir_Iter, s.allocator) or_return
	it.entries.allocator = s.allocator
	defer if err != nil {
		_vfs_dir_iter_free(s, it)
	}
	reserve(&it.entries, len(node.children)) or_return
	for child in node.children {
		append(&it.entries, strings.clone(child, s.allocator) or_return)
	}
	slice.sort(it.entries[:])
	s.live += 1
	return it, nil
}

@(private="file")
_avfs_dir_next :: proc(data: rawptr, dh: rawptr, allocator: runtime.Allocator) -> (fi: os.File_Info, ok: bool, err: os.Error) {
	s := (^_VFS_State)(data)
	it := (^_VFS_Dir_Iter)(dh)
	sync.rw_mutex_shared_lock(&s.mu)
	defer sync.rw_mutex_shared_unlock(&s.mu)
	if s.closed {
		return {}, false, io.Error.Closed
	}

	for it.index < len(it.entries) {
		path := it.entries[it.index]
		it.index += 1
		if node, exists := s.nodes[path]; exists {
			fi = _vfs_fill_info(node, allocator) or_return
			return fi, true, nil
		}
	}
	return {}, false, nil
}

@(private="file")
_avfs_dir_close :: proc(data: rawptr, dh: rawptr) -> os.Error {
	s := (^_VFS_State)(data)
	sync.rw_mutex_lock(&s.mu)
	_vfs_dir_iter_free(s, (^_VFS_Dir_Iter)(dh))
	free_now := _vfs_unlive(s)
	sync.rw_mutex_unlock(&s.mu)
	if free_now {
		_vfs_free(s)
	}
	return nil
}

@(private="file")
_vfs_dir_iter_free :: proc(s: ^_VFS_State, it: ^_VFS_Dir_Iter) {
	for e in it.entries {
		delete(e, s.allocator)
	}
	delete(it.entries)
	free(it, s.allocator)
}

@(private="file", rodata)
_archive_vfs_vtable := os.VFS_VTable{
	query      = _avfs_query,
	open       = _avfs_open,
	close      = _avfs_close,
	read_at    = _avfs_read_at,
	write_at   = _avfs_write_at,
	truncate   = _avfs_truncate,
	stat       = _avfs_stat,
	fstat      = _avfs_fstat,
	mkdir      = _avfs_mkdir,
	remove     = _avfs_remove,
	rename     = _avfs_rename,
	abspath    = _avfs_abspath,
	dir_open   = _avfs_dir_open,
	dir_next   = _avfs_dir_next,
	dir_close  = _avfs_dir_close,
	zero_range = _avfs_zero_range,
}
