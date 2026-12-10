package test_core_archive_sevenz

import "core:archive"
import "core:archive/sevenz"
import "core:archive/zip"
import "core:bytes"
import "core:image"
import "core:image/png"
import "core:io"
import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"
import "core:thread"

@(private="file")
_build_test_sevenz_bytes :: proc(solid := true, allocator := context.allocator) -> []u8 {
	m := Memory_File{seekable = true}
	m.data.allocator = allocator

	w: sevenz.Writer
	err := sevenz.create_from_stream(&w, memory_stream(&m), {solid = solid, method = .LZMA2, level = 1}, allocator)
	assert(err == nil)
	assert(sevenz.write_entry(&w, "hello.txt", transmute([]u8)string("hello world")) == nil)
	assert(sevenz.write_entry(&w, "sub/nested.txt", transmute([]u8)string("nested payload")) == nil)
	assert(sevenz.write_entry(&w, "sub/deep/leaf.txt", transmute([]u8)string("leaf")) == nil)
	assert(sevenz.commit(&w) == nil)
	sevenz.close(&w)
	return m.data[:]
}

@(private="file")
_expect_sevenz_member :: proc(t: ^testing.T, r: ^sevenz.Reader, name: string, expected: string) {
	fi, ferr := sevenz.find(r, name)
	testing.expect_value(t, ferr, nil)
	if ferr != nil {
		return
	}
	out: [dynamic]u8
	defer delete(out)
	testing.expect_value(t, sevenz.extract_to_dynamic(r, fi.handle, &out), nil)
	testing.expect_value(t, string(out[:]), expected)
}

@(private="file")
_expect_sevenz_missing :: proc(t: ^testing.T, r: ^sevenz.Reader, name: string) {
	_, ferr := sevenz.find(r, name)
	testing.expect(t, ferr != nil)
}

// A renamed symlink stays a link, and closing the archive before its files leaves them closed, not dangling.
@(test)
test_sevenz_vfs_link_rename_and_close_first :: proc(t: ^testing.T) {
	m := Memory_File{seekable = true}
	defer delete(m.data)
	{
		w: sevenz.Writer
		testing.expect_value(t, sevenz.create(&w, memory_stream(&m), {method = .LZMA2, level = 1}), nil)
		testing.expect_value(t, sevenz.write_entry(&w, "target.txt", transmute([]u8)string("target")), nil)
		testing.expect_value(t, sevenz.write_entry_with_info(&w, {path = "link", type = .Symlink, link_target = "target.txt"}), nil)
		testing.expect_value(t, sevenz.commit(&w), nil)
		sevenz.close(&w)
	}
	tmp_dir, terr := os.make_directory_temp("", "odin-7z-vfs-link-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	arc_path, jerr := filepath.join({tmp_dir, "link.7z"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(arc_path)
	testing.expect_value(t, os.write_entire_file(arc_path, m.data[:]), nil)

	w: sevenz.Writer
	testing.expect_value(t, sevenz.update(&w, arc_path, {method = .LZMA2, level = 1}), nil)
	sfs, serr := sevenz.to_file(&w)
	testing.expect_value(t, serr, nil)
	testing.expect_value(t, os.rename("link", "moved_link", sfs, sfs), nil)
	testing.expect_value(t, sevenz.commit(&w), nil)
	sevenz.close(&w)

	r: sevenz.Reader
	testing.expect_value(t, sevenz.open(&r, arc_path), nil)
	link, lerr := sevenz.find(&r, "moved_link")
	testing.expect_value(t, lerr, nil)
	testing.expect_value(t, link.type, archive.Entry_Type.Symlink)
	_expect_sevenz_missing(t, &r, "link")

	rfs, rerr := sevenz.to_file(&r)
	testing.expect_value(t, rerr, nil)
	f, ferr := os.open("target.txt", vfs = rfs)
	testing.expect_value(t, ferr, nil)
	buf: [3]u8
	_, r1err := os.read(f, buf[:])
	testing.expect_value(t, r1err, nil)

	sevenz.close(&r)
	_, r2err := os.read(f, buf[:])
	testing.expect_value(t, r2err, os.Error(io.Error.Closed))
	testing.expect_value(t, os.close(f), nil)
}

@(test)
test_sevenz_vfs_read_only_solid :: proc(t: ^testing.T) {
	data := _build_test_sevenz_bytes(solid = true)
	defer delete(data)

	r: sevenz.Reader
	testing.expect_value(t, sevenz.open(&r, data), nil)
	defer sevenz.close(&r)

	sfs, serr := sevenz.to_file(&r)
	testing.expect_value(t, serr, nil)

	info := os.vfs_query(sfs)
	testing.expect_value(t, info.name, "sevenz")
	testing.expect(t, .Read in info.capabilities)
	testing.expect(t, .Dirs in info.capabilities)
	testing.expect(t, .Write not_in info.capabilities)
	testing.expect_value(t, info.lookback_window, i64(0))

	testing.expect(t, os.is_dir(".", sfs))
	testing.expect_value(t, os.close(sfs), nil)
	testing.expect(t, os.is_dir(".", sfs))

	leaf, lerr := os.read_entire_file("sub/deep/leaf.txt", context.allocator, vfs = sfs)
	testing.expect_value(t, lerr, nil)
	defer delete(leaf)
	testing.expect_value(t, string(leaf), "leaf")

	got, rerr := os.read_entire_file("hello.txt", context.allocator, vfs = sfs)
	testing.expect_value(t, rerr, nil)
	defer delete(got)
	testing.expect_value(t, string(got), "hello world")

	nested, nerr := os.read_entire_file("sub/nested.txt", context.allocator, vfs = sfs)
	testing.expect_value(t, nerr, nil)
	defer delete(nested)
	testing.expect_value(t, string(nested), "nested payload")

	fi, sterr := os.stat("sub/deep/leaf.txt", context.allocator, sfs)
	testing.expect_value(t, sterr, nil)
	defer os.file_info_delete(fi, context.allocator)
	testing.expect_value(t, fi.name, "leaf.txt")
	testing.expect_value(t, fi.fullpath, "/sub/deep/leaf.txt")
	testing.expect_value(t, fi.size, i64(4))
	testing.expect_value(t, fi.type, os.File_Type.Regular)

	entries, derr := os.read_all_directory(sfs, context.allocator)
	testing.expect_value(t, derr, nil)
	defer os.file_info_slice_delete(entries, context.allocator)
	testing.expect_value(t, len(entries), 2)
	testing.expect_value(t, entries[0].name, "hello.txt")
	testing.expect_value(t, entries[1].name, "sub")

	w := os.walker_create(sfs)
	defer os.walker_destroy(&w)
	walk_count := 0
	for _ in os.walker_walk(&w) {
		walk_count += 1
	}
	_, werr := os.walker_error(&w)
	testing.expect_value(t, werr, nil)
	testing.expect_value(t, walk_count, 5)

	f, oerr := os.open("hello.txt", vfs = sfs)
	testing.expect_value(t, oerr, nil)
	defer os.close(f)
	buf: [5]u8
	rn, r1err := os.read_at(f, buf[:], 0)
	testing.expect_value(t, r1err, nil)
	testing.expect_value(t, rn, 5)
	testing.expect_value(t, string(buf[:]), "hello")

	rn2, r2err := os.read_at(f, buf[:], 6)
	testing.expect_value(t, r2err, nil)
	testing.expect_value(t, rn2, 5)
	testing.expect_value(t, string(buf[:]), "world")

	_, back_err := os.read_at(f, buf[:], 0)
	testing.expect_value(t, back_err, os.Error(io.Error.Unsupported))

	testing.expect_value(t, os.write_entire_file("new.txt", "nope", vfs = sfs), os.Error(io.Error.Permission_Denied))

	sub, sub_err := os.open("sub", vfs = sfs)
	testing.expect_value(t, sub_err, nil)
	defer os.close(sub)
	_, esc1 := os.open("../hello.txt", vfs = sub)
	testing.expect_value(t, esc1, os.Error(os.General_Error.Invalid_Path))
	_, esc2 := os.stat("/hello.txt", context.allocator, sfs)
	testing.expect_value(t, esc2, os.Error(os.General_Error.Invalid_Path))
}

@(test)
test_sevenz_vfs_create_and_verify :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "odin-7z-vfs-create-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	arc_path, jerr := filepath.join({tmp_dir, "created.7z"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(arc_path)

	w: sevenz.Writer
	testing.expect_value(t, sevenz.create(&w, arc_path, {solid = true, method = .LZMA2, level = 1}), nil)
	sfs, serr := sevenz.to_file(&w)
	testing.expect_value(t, serr, nil)

	testing.expect_value(t, os.make_directory_all("dir/sub", vfs = sfs), nil)
	testing.expect_value(t, os.write_entire_file("root.txt", "root data", vfs = sfs), nil)
	testing.expect_value(t, os.write_entire_file("dir/sub/item.txt", "sub data", vfs = sfs), nil)

	f, oerr := os.open("streamed.txt", {.Read, .Write, .Create, .Trunc}, vfs = sfs)
	testing.expect_value(t, oerr, nil)
	_, w1err := os.write_string(f, "abcdef")
	testing.expect_value(t, w1err, nil)
	testing.expect_value(t, os.zero_range(f, 1, 1), nil)
	testing.expect_value(t, os.truncate(f, 4), nil)
	testing.expect_value(t, os.close(f), nil)

	before_commit, berr := os.read_entire_file("streamed.txt", context.allocator, vfs = sfs)
	testing.expect_value(t, berr, nil)
	defer delete(before_commit)
	testing.expect_value(t, string(before_commit), "a\x00cd")

	testing.expect_value(t, sevenz.commit(&w), nil)
	sevenz.close(&w)

	r: sevenz.Reader
	testing.expect_value(t, sevenz.open(&r, arc_path), nil)
	defer sevenz.close(&r)

	_expect_sevenz_member(t, &r, "root.txt", "root data")
	_expect_sevenz_member(t, &r, "dir/sub/item.txt", "sub data")
	_expect_sevenz_member(t, &r, "streamed.txt", "a\x00cd")
}

@(test)
test_sevenz_vfs_update_path_and_stream :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "odin-7z-vfs-upd-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	initial := _build_test_sevenz_bytes(solid = true)
	defer delete(initial)

	arc_path, jerr := filepath.join({tmp_dir, "update.7z"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(arc_path)
	testing.expect_value(t, os.write_entire_file(arc_path, initial), nil)

	w: sevenz.Writer
	testing.expect_value(t, sevenz.update(&w, arc_path, {method = .LZMA2, level = 1}), nil)
	sfs, serr := sevenz.to_file(&w)
	testing.expect_value(t, serr, nil)

	testing.expect_value(t, os.write_entire_file("hello.txt", "updated hello", vfs = sfs), nil)
	testing.expect_value(t, os.write_entire_file("added.txt", "brand new", vfs = sfs), nil)
	testing.expect_value(t, os.remove("sub/deep/leaf.txt", sfs), nil)
	testing.expect_value(t, os.rename("sub", "moved", sfs, sfs), nil)
	testing.expect_value(t, sevenz.commit(&w), nil)
	sevenz.close(&w)

	r: sevenz.Reader
	testing.expect_value(t, sevenz.open(&r, arc_path), nil)
	defer sevenz.close(&r)

	_expect_sevenz_member(t, &r, "hello.txt", "updated hello")
	_expect_sevenz_member(t, &r, "added.txt", "brand new")
	_expect_sevenz_missing(t, &r, "sub/deep/leaf.txt")
	_expect_sevenz_missing(t, &r, "sub/nested.txt")
	_expect_sevenz_member(t, &r, "moved/nested.txt", "nested payload")

	stream_path, sjerr := filepath.join({tmp_dir, "stream_upd.7z"}, context.allocator)
	testing.expect_value(t, sjerr, nil)
	defer delete(stream_path)
	testing.expect_value(t, os.write_entire_file(stream_path, initial), nil)

	sf, sferr := os.open(stream_path, {.Read, .Write})
	testing.expect_value(t, sferr, nil)
	sw: sevenz.Writer
	testing.expect_value(t, sevenz.update(&sw, os.to_stream(sf), {method = .LZMA2, level = 1}), nil)
	ssfs, sserr := sevenz.to_file(&sw)
	testing.expect_value(t, sserr, nil)

	testing.expect_value(t, os.write_entire_file("appended.txt", "appended", vfs = ssfs), nil)
	testing.expect_value(t, os.remove("hello.txt", ssfs), os.Error(io.Error.Unsupported))
	testing.expect_value(t, sevenz.commit(&sw), nil)
	sevenz.close(&sw)
	testing.expect_value(t, os.close(sf), nil)

	sr: sevenz.Reader
	testing.expect_value(t, sevenz.open(&sr, stream_path), nil)
	defer sevenz.close(&sr)
	_expect_sevenz_member(t, &sr, "hello.txt", "hello world")
	_expect_sevenz_member(t, &sr, "appended.txt", "appended")
}

// A handle opened read-only must not modify its member, even in a writable archive.
@(test)
test_sevenz_vfs_read_only_handle_in_writable_archive :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "odin-7z-vfs-ro-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	initial := _build_test_sevenz_bytes(solid = true)
	defer delete(initial)
	arc_path, jerr := filepath.join({tmp_dir, "ro.7z"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(arc_path)
	testing.expect_value(t, os.write_entire_file(arc_path, initial), nil)

	w: sevenz.Writer
	testing.expect_value(t, sevenz.update(&w, arc_path, {method = .LZMA2, level = 1}), nil)
	defer sevenz.close(&w)
	sfs, serr := sevenz.to_file(&w)
	testing.expect_value(t, serr, nil)

	f, ferr := os.open("hello.txt", vfs = sfs)
	testing.expect_value(t, ferr, nil)
	denied := os.Error(io.Error.Permission_Denied)
	_, werr := os.write_at(f, transmute([]u8)string("X"), 0)
	testing.expect_value(t, werr, denied)
	testing.expect_value(t, os.truncate(f, 0), denied)
	testing.expect_value(t, os.zero_range(f, 0, 4), denied)
	testing.expect_value(t, os.close(f), nil)

	data, rerr := os.read_entire_file("hello.txt", context.allocator, vfs = sfs)
	testing.expect_value(t, rerr, nil)
	defer delete(data)
	testing.expect_value(t, string(data), "hello world")
}

@(test)
test_sevenz_vfs_png_load_and_save :: proc(t: ^testing.T) {
	img: image.Image
	img.width = 2
	img.height = 2
	img.channels = 4
	img.depth = 8
	pixels := [16]u8{
		255, 0,   0,   255,
		0,   255, 0,   255,
		0,   0,   255, 255,
		255, 255, 0,   255,
	}
	append(&img.pixels, ..pixels[:])
	defer delete(img.pixels)

	m := Memory_File{seekable = true}
	defer delete(m.data)

	w: sevenz.Writer
	testing.expect_value(t, sevenz.create(&w, memory_stream(&m), {method = .LZMA2, level = 1}), nil)
	wsfs, wserr := sevenz.to_file(&w)
	testing.expect_value(t, wserr, nil)

	testing.expect_value(t, png.save("foo.png", &img, vfs = wsfs), nil)
	testing.expect_value(t, sevenz.commit(&w), nil)
	sevenz.close(&w)

	r: sevenz.Reader
	testing.expect_value(t, sevenz.open(&r, m.data[:]), nil)
	defer sevenz.close(&r)
	rsfs, rserr := sevenz.to_file(&r)
	testing.expect_value(t, rserr, nil)

	testing.expect_value(t, image.which("foo.png", rsfs), image.Which_File_Type.PNG)

	loaded, lerr := png.load("foo.png", vfs = rsfs)
	testing.expect_value(t, lerr, nil)
	defer image.destroy(loaded)
	testing.expect_value(t, loaded.width, 2)
	testing.expect_value(t, loaded.height, 2)
	testing.expect_value(t, loaded.channels, 4)
	testing.expect_value(t, loaded.depth, 8)
	testing.expect_value(t, len(loaded.pixels), len(pixels))
	for i in 0 ..< len(pixels) {
		testing.expect_value(t, loaded.pixels[i], pixels[i])
	}
}

@(test)
test_sevenz_vfs_cross_zip_repack_and_nested :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "odin-7z-vfs-cross-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	os_dir, oderr := os.open(tmp_dir)
	testing.expect_value(t, oderr, nil)
	defer os.close(os_dir)

	zip_buf: bytes.Buffer
	bytes.buffer_init_allocator(&zip_buf, 0, 0, context.allocator)
	defer bytes.buffer_destroy(&zip_buf)
	zw: zip.Writer
	testing.expect_value(t, zip.create(&zw, bytes.buffer_to_stream(&zip_buf)), nil)
	testing.expect_value(t, zip.write_entry(&zw, "from_zip.txt", transmute([]u8)string("zip to 7z")), nil)
	testing.expect_value(t, zip.commit(&zw), nil)
	zip.close(&zw)

	zr: zip.Reader
	testing.expect_value(t, zip.open(&zr, zip_buf.buf[:]), nil)
	defer zip.close(&zr)
	zfs, zerr := zip.to_file(&zr)
	testing.expect_value(t, zerr, nil)

	inner_bytes := _build_test_sevenz_bytes(solid = true)
	defer delete(inner_bytes)

	outer_path, ojerr := filepath.join({tmp_dir, "outer.7z"}, context.allocator)
	testing.expect_value(t, ojerr, nil)
	defer delete(outer_path)

	sw: sevenz.Writer
	testing.expect_value(t, sevenz.create(&sw, outer_path, {method = .LZMA2, level = 1}), nil)
	wsfs, wserr := sevenz.to_file(&sw)
	testing.expect_value(t, wserr, nil)

	testing.expect_value(t, os.copy_file("repacked.txt", "from_zip.txt", wsfs, zfs), nil)
	testing.expect_value(t, os.write_entire_file("nested.7z", inner_bytes, vfs = wsfs), nil)
	testing.expect_value(t, os.rename("repacked.txt", "nope.txt", wsfs, zfs), os.Error(io.Error.Unsupported))
	testing.expect_value(t, sevenz.commit(&sw), nil)
	sevenz.close(&sw)

	outer_r: sevenz.Reader
	testing.expect_value(t, sevenz.open(&outer_r, "outer.7z", vfs = os_dir), nil)
	defer sevenz.close(&outer_r)
	outer_sfs, oserr := sevenz.to_file(&outer_r)
	testing.expect_value(t, oserr, nil)

	repacked, rperr := os.read_entire_file("repacked.txt", context.allocator, vfs = outer_sfs)
	testing.expect_value(t, rperr, nil)
	defer delete(repacked)
	testing.expect_value(t, string(repacked), "zip to 7z")

	inner_r: sevenz.Reader
	testing.expect_value(t, sevenz.open(&inner_r, "nested.7z", vfs = outer_sfs), nil)
	defer sevenz.close(&inner_r)
	inner_sfs, iserr := sevenz.to_file(&inner_r)
	testing.expect_value(t, iserr, nil)

	leaf, lerr := os.read_entire_file("sub/deep/leaf.txt", context.allocator, vfs = inner_sfs)
	testing.expect_value(t, lerr, nil)
	defer delete(leaf)
	testing.expect_value(t, string(leaf), "leaf")
}

@(test)
test_sevenz_vfs_encrypted :: proc(t: ^testing.T) {
	m := Memory_File{seekable = true}
	defer delete(m.data)

	w: sevenz.Writer
	testing.expect_value(t, sevenz.create(&w, memory_stream(&m), {password = "secret", kdf_power = 4, unencrypted_header = true, method = .LZMA2, level = 1}), nil)
	testing.expect_value(t, sevenz.write_entry(&w, "secret.txt", transmute([]u8)string("top secret 7z")), nil)
	testing.expect_value(t, sevenz.commit(&w), nil)
	sevenz.close(&w)

	r_ok: sevenz.Reader
	testing.expect_value(t, sevenz.open(&r_ok, m.data[:]), nil)
	defer sevenz.close(&r_ok)
	sfs_ok, err_ok := sevenz.to_file(&r_ok, {password = "secret"})
	testing.expect_value(t, err_ok, nil)
	got, rerr := os.read_entire_file("secret.txt", context.allocator, vfs = sfs_ok)
	testing.expect_value(t, rerr, nil)
	defer delete(got)
	testing.expect_value(t, string(got), "top secret 7z")

	r_no: sevenz.Reader
	testing.expect_value(t, sevenz.open(&r_no, m.data[:]), nil)
	defer sevenz.close(&r_no)
	sfs_no, err_no := sevenz.to_file(&r_no)
	testing.expect_value(t, err_no, nil)
	_, rerr2 := os.read_entire_file("secret.txt", context.allocator, vfs = sfs_no)
	testing.expect(t, rerr2 != nil)
}

@(private="file")
_SevenZ_Worker :: struct {
	root:   ^os.File,
	id:     int,
	write:  bool,
	failed: ^int,
}

@(test)
test_sevenz_vfs_concurrent_threads :: proc(t: ^testing.T) {
	when !thread.IS_SUPPORTED {
		return
	}
	tmp_dir, terr := os.make_directory_temp("", "odin-7z-vfs-mt-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	arc_path, jerr := filepath.join({tmp_dir, "shared.7z"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(arc_path)

	initial := _build_test_sevenz_bytes(solid = true)
	defer delete(initial)
	testing.expect_value(t, os.write_entire_file(arc_path, initial), nil)

	w: sevenz.Writer
	testing.expect_value(t, sevenz.update(&w, arc_path, {method = .LZMA2, level = 1}), nil)
	sfs, serr := sevenz.to_file(&w)
	testing.expect_value(t, serr, nil)

	failed := 0
	workers: [4]_SevenZ_Worker
	threads: [4]^thread.Thread

	worker_proc :: proc(th: ^thread.Thread) {
		wk := (^_SevenZ_Worker)(th.data)
		_ = os.close(wk.root)
		names := [4]string{"log0.txt", "log1.txt", "log2.txt", "log3.txt"}
		for _ in 0 ..< 20 {
			data, rerr := os.read_entire_file("sub/deep/leaf.txt", context.allocator, vfs = wk.root)
			if rerr != nil || string(data) != "leaf" {
				sync.atomic_add(wk.failed, 1)
			}
			delete(data)

			if wk.write {
				if werr := os.write_entire_file(names[wk.id], "log line", vfs = wk.root); werr != nil {
					sync.atomic_add(wk.failed, 1)
				}
				got, gerr := os.read_entire_file(names[wk.id], context.allocator, vfs = wk.root)
				if gerr != nil || string(got) != "log line" {
					sync.atomic_add(wk.failed, 1)
				}
				delete(got)
			}
		}
	}

	for i in 0 ..< 4 {
		workers[i] = {root = sfs, id = i, write = (i % 2 == 1), failed = &failed}
		threads[i] = thread.create(worker_proc)
		threads[i].data = &workers[i]
		thread.start(threads[i])
	}
	for i in 0 ..< 4 {
		thread.join(threads[i])
		thread.destroy(threads[i])
	}

	testing.expect_value(t, failed, 0)
	testing.expect_value(t, sevenz.commit(&w), nil)
	sevenz.close(&w)

	r: sevenz.Reader
	testing.expect_value(t, sevenz.open(&r, arc_path), nil)
	defer sevenz.close(&r)
	_expect_sevenz_member(t, &r, "hello.txt", "hello world")
	_expect_sevenz_member(t, &r, "log1.txt", "log line")
	_expect_sevenz_member(t, &r, "log3.txt", "log line")
}
