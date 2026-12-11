package archive_zip

import "base:runtime"
import "core:archive"
import "core:io"
import "core:os"

// Exposes a zip reader or writer as a `^os.File` VFS root
to_file :: proc{reader_to_file, writer_to_file}

/*
Exposes an open zip reader as a read-only `^os.File` VFS root

The returned `^os.File` is borrowed from `r` and remains valid until `close(r)`; closing it is a no-op.
Files opened through it and still open at `close(r)` return `io.Error.Closed`, and must still be closed.
Calling this again on the same reader updates `options` and returns the same root.

Inputs:
- r: An open zip reader
- options: Default password and key-derivation limit for encrypted members (default: {})

Returns:
- f: The borrowed VFS root, suitable for `os.open(..., vfs = f)` and other VFS-aware procedures
- err: `io.Error.Closed` if `r` is not open, an allocator error, or `nil`
*/
@(require_results)
reader_to_file :: proc(r: ^Reader, options := archive.Read_Options{}) -> (f: ^os.File, err: Error) {
	if r == nil || r.allocator.procedure == nil {
		return nil, io.Error.Closed
	}
	if r.vfs != nil {
		archive._vfs_set_read_options(r.vfs, options) or_return
		return archive._vfs_root(r.vfs), nil
	}
	backend := archive._VFS_Backend{
		name           = "zip",
		read_ctx       = r,
		open_member    = _zip_vfs_open_member,
		close_member   = close_member,
		extract_member = _zip_vfs_extract_member,
	}
	state := archive._vfs_init(backend, options, r.allocator) or_return
	defer if err != nil {
		archive._vfs_destroy(state)
	}
	it := iterator_create(r)
	defer iterator_destroy(&it)
	for fi, _ in iterate(&it) {
		archive._vfs_add_member(state, fi) or_return
	}
	r.vfs = state
	return archive._vfs_root(state), nil
}

/*
Exposes an active zip writer as a writable `^os.File` VFS root

Changes made through the VFS are buffered in memory and flushed into `zw` on `commit(zw)`; from
then on, the VFS and the files opened through it return `io.Error.Closed`. An encrypted member
can only be changed, or renamed, if `zw` has a password to encrypt it with again; otherwise that
returns `.Permission_Denied`.
The returned `^os.File` is borrowed from `zw` and remains valid until `close(zw)`; closing it is a no-op.
Calling this again on the same writer updates `options` and returns the same root.

Inputs:
- zw: An active zip writer
- options: Default password and key-derivation limit when reading existing encrypted members during an update (default: {})

Returns:
- f: The borrowed VFS root, suitable for `os.open(..., vfs = f)` and other VFS-aware procedures
- err: An error if `zw` is not ready, an allocator error, or `nil`
*/
@(require_results)
writer_to_file :: proc(zw: ^Writer, options := archive.Read_Options{}) -> (f: ^os.File, err: Error) {
	_writer_ready(zw) or_return
	if zw.vfs != nil {
		archive._vfs_set_read_options(zw.vfs, options) or_return
		return archive._vfs_root(zw.vfs), nil
	}
	has_old := zw.mode == .Update_Path || zw.mode == .Update_Stream
	backend := archive._VFS_Backend{
		name            = "zip",
		read_ctx        = &zw.old,
		write_ctx       = zw,
		writable        = true,
		can_mutate_old  = zw.mode != .Update_Stream,
		encrypts_writes = len(zw.password) > 0,
		open_member     = _zip_vfs_open_member if has_old else nil,
		close_member    = close_member if has_old else nil,
		extract_member  = _zip_vfs_extract_member if has_old else nil,
		remove_entry    = _zip_vfs_remove,
		write_entry     = _zip_vfs_write,
		has_existing    = _zip_vfs_has_existing,
	}
	state := archive._vfs_init(backend, options, zw.allocator) or_return
	defer if err != nil {
		archive._vfs_destroy(state)
	}
	if has_old {
		it := iterator_create(&zw.old)
		defer iterator_destroy(&it)
		for fi, _ in iterate(&it) {
			archive._vfs_add_member(state, fi) or_return
		}
	}
	zw.vfs = state
	return archive._vfs_root(state), nil
}

@(private="file")
_zip_vfs_open_member :: proc(read_ctx: rawptr, handle: archive.Handle, options: archive.Read_Options, allocator: runtime.Allocator) -> (io.Reader, Error) {
	return open_member((^Reader)(read_ctx), handle, options, allocator)
}

@(private="file")
_zip_vfs_extract_member :: proc(read_ctx: rawptr, handle: archive.Handle, output: ^[dynamic]u8, options: archive.Read_Options) -> Error {
	return extract_to_dynamic((^Reader)(read_ctx), handle, output, options)
}

@(private="file")
_zip_vfs_remove :: proc(write_ctx: rawptr, path: string) -> Error {
	return remove_entry((^Writer)(write_ctx), path)
}

@(private="file")
_zip_vfs_write :: proc(write_ctx: rawptr, fi: archive.File_Info, data: []u8, replace: bool) -> Error {
	zw := (^Writer)(write_ctx)
	if fi.type != .Regular {
		return write_entry_with_info(zw, fi, nil, {replace = replace}) // no `Entry_Data`, not an empty `[]u8`
	}
	return write_entry_with_info(zw, fi, data, {replace = replace})
}

@(private="file")
_zip_vfs_has_existing :: proc(write_ctx: rawptr, path: string) -> bool {
	return path in (^Writer)(write_ctx).heads
}
