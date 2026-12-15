package test_core_archive_zip

import "core:archive"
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
_build_test_zip_bytes :: proc(allocator := context.allocator) -> []u8 {
	buf: bytes.Buffer
	bytes.buffer_init_allocator(&buf, 0, 0, allocator)

	w: zip.Writer
	err := zip.create_from_stream(&w, bytes.buffer_to_stream(&buf), {}, allocator)
	assert(err == nil)
	assert(zip.write_entry(&w, "hello.txt", transmute([]u8)string("hello world")) == nil)
	assert(zip.write_entry(&w, "sub/nested.txt", transmute([]u8)string("nested payload")) == nil)
	assert(zip.write_entry(&w, "sub/deep/leaf.txt", transmute([]u8)string("leaf")) == nil)
	assert(zip.commit(&w) == nil)
	zip.close(&w)
	return buf.buf[:]
}

@(private="file")
_expect_zip_member :: proc(t: ^testing.T, r: ^zip.Reader, name: string, expected: string) {
	fi, ferr := zip.find(r, name)
	testing.expect_value(t, ferr, nil)
	if ferr != nil {
		return
	}
	out: [dynamic]u8
	defer delete(out)
	testing.expect_value(t, zip.extract_to_dynamic(r, fi.handle, &out), nil)
	testing.expect_value(t, string(out[:]), expected)
}

@(private="file")
_expect_zip_missing :: proc(t: ^testing.T, r: ^zip.Reader, name: string) {
	_, ferr := zip.find(r, name)
	testing.expect(t, ferr != nil)
}

@(test)
test_zip_vfs_read_only :: proc(t: ^testing.T) {
	data := _build_test_zip_bytes()
	defer delete(data)

	r: zip.Reader
	testing.expect_value(t, zip.open(&r, data), nil)
	defer zip.close(&r)

	zfs, zerr := zip.to_file(&r)
	testing.expect_value(t, zerr, nil)

	info := os.vfs_query(zfs)
	testing.expect_value(t, info.name, "zip")
	testing.expect(t, .Read in info.capabilities)
	testing.expect(t, .Dirs in info.capabilities)
	testing.expect(t, .Write not_in info.capabilities)
	testing.expect_value(t, info.lookback_window, i64(0))

	testing.expect(t, os.is_dir(".", zfs))
	testing.expect_value(t, os.close(zfs), nil)
	testing.expect(t, os.is_dir(".", zfs))

	got, rerr := os.read_entire_file("hello.txt", context.allocator, vfs = zfs)
	testing.expect_value(t, rerr, nil)
	defer delete(got)
	testing.expect_value(t, string(got), "hello world")

	nested, nerr := os.read_entire_file("sub/nested.txt", context.allocator, vfs = zfs)
	testing.expect_value(t, nerr, nil)
	defer delete(nested)
	testing.expect_value(t, string(nested), "nested payload")

	fi, serr := os.stat("sub/deep/leaf.txt", context.allocator, zfs)
	testing.expect_value(t, serr, nil)
	defer os.file_info_delete(fi, context.allocator)
	testing.expect_value(t, fi.name, "leaf.txt")
	testing.expect_value(t, fi.fullpath, "/sub/deep/leaf.txt")
	testing.expect_value(t, fi.size, i64(4))
	testing.expect_value(t, fi.type, os.File_Type.Regular)

	testing.expect(t, os.is_dir("sub", zfs))
	testing.expect(t, os.is_file("hello.txt", zfs))

	entries, lerr := os.read_all_directory(zfs, context.allocator)
	testing.expect_value(t, lerr, nil)
	defer os.file_info_slice_delete(entries, context.allocator)
	testing.expect_value(t, len(entries), 2)
	testing.expect_value(t, entries[0].name, "hello.txt")
	testing.expect_value(t, entries[1].name, "sub")

	w := os.walker_create(zfs)
	defer os.walker_destroy(&w)
	walk_count := 0
	for _ in os.walker_walk(&w) {
		walk_count += 1
	}
	_, werr := os.walker_error(&w)
	testing.expect_value(t, werr, nil)
	testing.expect_value(t, walk_count, 5)

	f, oerr := os.open("hello.txt", vfs = zfs)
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

	werr2 := os.write_entire_file("new.txt", "nope", vfs = zfs)
	testing.expect_value(t, werr2, os.Error(io.Error.Permission_Denied))

	sub, soerr := os.open("sub", vfs = zfs)
	testing.expect_value(t, soerr, nil)
	defer os.close(sub)

	leaf_fi, lfserr := os.stat("deep/leaf.txt", context.allocator, sub)
	testing.expect_value(t, lfserr, nil)
	defer os.file_info_delete(leaf_fi, context.allocator)
	testing.expect_value(t, leaf_fi.name, "leaf.txt")
	testing.expect_value(t, leaf_fi.size, i64(4))

	_, esc1 := os.open("../hello.txt", vfs = sub)
	testing.expect_value(t, esc1, os.Error(.Permission_Denied))
	_, esc2 := os.stat("/hello.txt", context.allocator, zfs)
	testing.expect_value(t, esc2, os.Error(.Permission_Denied))
	_, esc3 := os.open("../outside", vfs = zfs)
	testing.expect_value(t, esc3, os.Error(.Permission_Denied))
}

@(test)
test_zip_vfs_create_and_verify :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "odin-zip-vfs-create-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	zip_path, jerr := filepath.join({tmp_dir, "created.zip"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(zip_path)

	w: zip.Writer
	testing.expect_value(t, zip.create(&w, zip_path), nil)
	zfs, zerr := zip.to_file(&w)
	testing.expect_value(t, zerr, nil)

	testing.expect_value(t, os.make_directory_all("dir/sub", vfs = zfs), nil)
	testing.expect_value(t, os.write_entire_file("root.txt", "root data", vfs = zfs), nil)
	testing.expect_value(t, os.write_entire_file("dir/sub/item.txt", "sub data", vfs = zfs), nil)

	f, oerr := os.open("streamed.txt", {.Read, .Write, .Create, .Trunc}, vfs = zfs)
	testing.expect_value(t, oerr, nil)
	_, w1err := os.write_string(f, "abcdef")
	testing.expect_value(t, w1err, nil)
	testing.expect_value(t, os.zero_range(f, 1, 1), nil)
	testing.expect_value(t, os.truncate(f, 4), nil)
	testing.expect_value(t, os.close(f), nil)

	before_commit, berr := os.read_entire_file("streamed.txt", context.allocator, vfs = zfs)
	testing.expect_value(t, berr, nil)
	defer delete(before_commit)
	testing.expect_value(t, len(before_commit), 4)
	testing.expect_value(t, before_commit[0], u8('a'))
	testing.expect_value(t, before_commit[1], u8(0))
	testing.expect_value(t, before_commit[2], u8('c'))
	testing.expect_value(t, before_commit[3], u8('d'))

	testing.expect_value(t, zip.commit(&w), nil)
	zip.close(&w)

	r: zip.Reader
	testing.expect_value(t, zip.open(&r, zip_path), nil)
	defer zip.close(&r)

	_expect_zip_member(t, &r, "root.txt", "root data")
	_expect_zip_member(t, &r, "dir/sub/item.txt", "sub data")
	_expect_zip_member(t, &r, "streamed.txt", "a\x00cd")
}

@(test)
test_zip_vfs_update_path_and_stream :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "odin-zip-vfs-upd-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	initial := _build_test_zip_bytes()
	defer delete(initial)

	zip_path, jerr := filepath.join({tmp_dir, "update.zip"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(zip_path)
	testing.expect_value(t, os.write_entire_file(zip_path, initial), nil)

	w: zip.Writer
	testing.expect_value(t, zip.update(&w, zip_path), nil)
	zfs, zerr := zip.to_file(&w)
	testing.expect_value(t, zerr, nil)

	testing.expect_value(t, os.write_entire_file("hello.txt", "updated hello", vfs = zfs), nil)
	testing.expect_value(t, os.write_entire_file("added.txt", "brand new", vfs = zfs), nil)
	testing.expect_value(t, os.remove("sub/deep/leaf.txt", zfs), nil)
	testing.expect_value(t, os.rename("sub", "moved", zfs, zfs), nil)
	testing.expect_value(t, zip.commit(&w), nil)
	zip.close(&w)

	r: zip.Reader
	testing.expect_value(t, zip.open(&r, zip_path), nil)
	defer zip.close(&r)

	_expect_zip_member(t, &r, "hello.txt", "updated hello")
	_expect_zip_member(t, &r, "added.txt", "brand new")
	_expect_zip_missing(t, &r, "sub/deep/leaf.txt")
	_expect_zip_missing(t, &r, "sub/nested.txt")
	_expect_zip_member(t, &r, "moved/nested.txt", "nested payload")

	stream_path, sjerr := filepath.join({tmp_dir, "stream_upd.zip"}, context.allocator)
	testing.expect_value(t, sjerr, nil)
	defer delete(stream_path)
	testing.expect_value(t, os.write_entire_file(stream_path, initial), nil)

	sf, sferr := os.open(stream_path, {.Read, .Write})
	testing.expect_value(t, sferr, nil)
	sw: zip.Writer
	testing.expect_value(t, zip.update(&sw, os.to_stream(sf)), nil)
	szfs, szerr := zip.to_file(&sw)
	testing.expect_value(t, szerr, nil)

	testing.expect_value(t, os.write_entire_file("appended.txt", "appended", vfs = szfs), nil)
	testing.expect_value(t, os.remove("hello.txt", szfs), os.Error(io.Error.Unsupported))
	testing.expect_value(t, zip.commit(&sw), nil)
	zip.close(&sw)
	testing.expect_value(t, os.close(sf), nil)

	sr: zip.Reader
	testing.expect_value(t, zip.open(&sr, stream_path), nil)
	defer zip.close(&sr)
	_expect_zip_member(t, &sr, "hello.txt", "hello world")
	_expect_zip_member(t, &sr, "appended.txt", "appended")
}

// A handle opened read-only must not modify its member, even in a writable archive.
@(test)
test_zip_vfs_read_only_handle_in_writable_archive :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "odin-zip-vfs-ro-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	initial := _build_test_zip_bytes()
	defer delete(initial)
	zip_path, jerr := filepath.join({tmp_dir, "ro.zip"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(zip_path)
	testing.expect_value(t, os.write_entire_file(zip_path, initial), nil)

	w: zip.Writer
	testing.expect_value(t, zip.update(&w, zip_path), nil)
	defer zip.close(&w)
	zfs, zerr := zip.to_file(&w)
	testing.expect_value(t, zerr, nil)

	f, ferr := os.open("hello.txt", vfs = zfs)
	testing.expect_value(t, ferr, nil)
	denied := os.Error(io.Error.Permission_Denied)
	_, werr := os.write_at(f, transmute([]u8)string("X"), 0)
	testing.expect_value(t, werr, denied)
	testing.expect_value(t, os.truncate(f, 0), denied)
	testing.expect_value(t, os.zero_range(f, 0, 4), denied)
	testing.expect_value(t, os.close(f), nil)

	data, rerr := os.read_entire_file("hello.txt", context.allocator, vfs = zfs)
	testing.expect_value(t, rerr, nil)
	defer delete(data)
	testing.expect_value(t, string(data), "hello world")
}

@(test)
test_zip_vfs_removed_while_open :: proc(t: ^testing.T) {
	initial := _build_test_zip_bytes()
	defer delete(initial)
	tmp_dir, zip_path := _zip_temp_archive(t, "removed.zip", initial)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
		delete(zip_path)
	}

	w: zip.Writer
	testing.expect_value(t, zip.update(&w, zip_path), nil)
	zfs, zerr := zip.to_file(&w)
	testing.expect_value(t, zerr, nil)

	removed, rerr := os.open("hello.txt", vfs = zfs)
	testing.expect_value(t, rerr, nil)
	testing.expect_value(t, os.remove("hello.txt", zfs), nil)
	removed_data, rderr := os.read_entire_file(removed, context.allocator)
	testing.expect_value(t, rderr, nil)
	testing.expect_value(t, string(removed_data), "hello world")
	delete(removed_data)
	testing.expect_value(t, os.close(removed), nil)

	replaced, perr := os.open("sub/nested.txt", vfs = zfs)
	testing.expect_value(t, perr, nil)
	testing.expect_value(t, os.rename("sub/deep/leaf.txt", "sub/nested.txt", zfs, zfs), nil)
	replaced_data, pderr := os.read_entire_file(replaced, context.allocator)
	testing.expect_value(t, pderr, nil)
	testing.expect_value(t, string(replaced_data), "nested payload")
	delete(replaced_data)
	testing.expect_value(t, os.close(replaced), nil)

	written, werr := os.open("sub/nested.txt", {.Read, .Write}, vfs = zfs)
	testing.expect_value(t, werr, nil)
	testing.expect_value(t, os.remove("sub/nested.txt", zfs), nil)
	_, wrerr := os.write_at(written, transmute([]u8)string("L"), 0)
	testing.expect_value(t, wrerr, nil)
	buf: [4]u8
	rn, rberr := os.read_at(written, buf[:], 0)
	testing.expect_value(t, rberr, nil)
	testing.expect_value(t, string(buf[:rn]), "Leaf")
	testing.expect_value(t, os.close(written), nil)

	testing.expect_value(t, zip.commit(&w), nil)
	zip.close(&w)

	r: zip.Reader
	testing.expect_value(t, zip.open(&r, zip_path), nil)
	defer zip.close(&r)
	testing.expect_value(t, _zip_member_count(&r), 0)
}

@(private="file")
_Zip_Shared_Reader :: struct {
	f:      ^os.File,
	failed: ^int,
}

@(test)
test_zip_vfs_shared_handle_threads :: proc(t: ^testing.T) {
	when !thread.IS_SUPPORTED {
		return
	}
	data := _build_test_zip_bytes()
	defer delete(data)

	r: zip.Reader
	testing.expect_value(t, zip.open(&r, data), nil)
	defer zip.close(&r)
	zfs, zerr := zip.to_file(&r)
	testing.expect_value(t, zerr, nil)
	f, ferr := os.open("sub/nested.txt", vfs = zfs)
	testing.expect_value(t, ferr, nil)
	defer os.close(f)

	failed := 0
	shared := _Zip_Shared_Reader{f = f, failed = &failed}
	threads: [4]^thread.Thread

	reader_proc :: proc(th: ^thread.Thread) {
		sr := (^_Zip_Shared_Reader)(th.data)
		payload := "nested payload"
		for offset in 0 ..< len(payload) {
			b: [1]u8
			n, err := os.read_at(sr.f, b[:], i64(offset))
			switch {
			case err == nil && n == 1 && b[0] == payload[offset]:
			case err == os.Error(io.Error.Unsupported):
			case:
				sync.atomic_add(sr.failed, 1)
			}
		}
	}

	for &th in threads {
		th = thread.create(reader_proc)
		th.data = &shared
		thread.start(th)
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	testing.expect_value(t, failed, 0)
}

@(test)
test_zip_vfs_offset_overflow :: proc(t: ^testing.T) {
	w: zip.Writer
	buf: bytes.Buffer
	defer bytes.buffer_destroy(&buf)
	testing.expect_value(t, zip.create(&w, bytes.buffer_to_stream(&buf)), nil)
	defer zip.close(&w)
	zfs, zerr := zip.to_file(&w)
	testing.expect_value(t, zerr, nil)

	f, ferr := os.open("a.txt", {.Read, .Write, .Create}, vfs = zfs)
	testing.expect_value(t, ferr, nil)
	defer os.close(f)
	_, werr := os.write_at(f, transmute([]u8)string("abc"), 0)
	testing.expect_value(t, werr, nil)

	// `offset + length` would wrap: refused, not a wild write past the buffer.
	invalid := os.Error(io.Error.Invalid_Offset)
	testing.expect_value(t, os.zero_range(f, 8, max(i64)), invalid)
	_, oerr := os.write_at(f, transmute([]u8)string("xy"), max(i64) - 1)
	testing.expect_value(t, oerr, invalid)

	size, serr := os.file_size(f)
	testing.expect_value(t, serr, nil)
	testing.expect_value(t, size, i64(3))
}

@(test)
test_zip_vfs_png_load_and_save :: proc(t: ^testing.T) {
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

	zip_buf: bytes.Buffer
	bytes.buffer_init_allocator(&zip_buf, 0, 0, context.allocator)
	defer bytes.buffer_destroy(&zip_buf)

	w: zip.Writer
	testing.expect_value(t, zip.create(&w, bytes.buffer_to_stream(&zip_buf)), nil)
	wzfs, wzerr := zip.to_file(&w)
	testing.expect_value(t, wzerr, nil)

	testing.expect_value(t, png.save("foo.png", &img, vfs = wzfs), nil)
	testing.expect_value(t, zip.commit(&w), nil)
	zip.close(&w)

	r: zip.Reader
	testing.expect_value(t, zip.open(&r, zip_buf.buf[:]), nil)
	defer zip.close(&r)
	rzfs, rzerr := zip.to_file(&r)
	testing.expect_value(t, rzerr, nil)

	testing.expect_value(t, image.which("foo.png", rzfs), image.Which_File_Type.PNG)

	loaded, lerr := png.load("foo.png", vfs = rzfs)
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
test_zip_vfs_cross_copy_and_nested :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "odin-zip-vfs-nest-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	os_dir, oderr := os.open(tmp_dir)
	testing.expect_value(t, oderr, nil)
	defer os.close(os_dir)

	testing.expect_value(t, os.write_entire_file("disk.txt", "from disk", vfs = os_dir), nil)

	inner_bytes := _build_test_zip_bytes()
	defer delete(inner_bytes)

	outer_path, ojerr := filepath.join({tmp_dir, "outer.zip"}, context.allocator)
	testing.expect_value(t, ojerr, nil)
	defer delete(outer_path)

	w: zip.Writer
	testing.expect_value(t, zip.create(&w, outer_path), nil)
	wzfs, wzerr := zip.to_file(&w)
	testing.expect_value(t, wzerr, nil)

	testing.expect_value(t, os.copy_file("packed.txt", "disk.txt", wzfs, os_dir), nil)
	testing.expect_value(t, os.write_entire_file("nested.zip", inner_bytes, vfs = wzfs), nil)
	testing.expect_value(t, os.rename("packed.txt", "nope.txt", wzfs, os_dir), os.Error(io.Error.Unsupported))
	testing.expect_value(t, zip.commit(&w), nil)
	zip.close(&w)

	outer_r: zip.Reader
	testing.expect_value(t, zip.open(&outer_r, "outer.zip", vfs = os_dir), nil)
	defer zip.close(&outer_r)
	outer_zfs, ozerr := zip.to_file(&outer_r)
	testing.expect_value(t, ozerr, nil)

	testing.expect_value(t, os.copy_file("unpacked.txt", "packed.txt", os_dir, outer_zfs), nil)
	unpacked, uerr := os.read_entire_file("unpacked.txt", context.allocator, vfs = os_dir)
	testing.expect_value(t, uerr, nil)
	defer delete(unpacked)
	testing.expect_value(t, string(unpacked), "from disk")

	inner_r: zip.Reader
	testing.expect_value(t, zip.open(&inner_r, "nested.zip", vfs = outer_zfs), nil)
	defer zip.close(&inner_r)
	inner_zfs, izerr := zip.to_file(&inner_r)
	testing.expect_value(t, izerr, nil)

	leaf, lerr := os.read_entire_file("sub/deep/leaf.txt", context.allocator, vfs = inner_zfs)
	testing.expect_value(t, lerr, nil)
	defer delete(leaf)
	testing.expect_value(t, string(leaf), "leaf")
}

@(test)
test_zip_vfs_encrypted :: proc(t: ^testing.T) {
	buf: bytes.Buffer
	bytes.buffer_init_allocator(&buf, 0, 0, context.allocator)
	defer bytes.buffer_destroy(&buf)

	w: zip.Writer
	testing.expect_value(t, zip.create(&w, bytes.buffer_to_stream(&buf), {password = "secret"}), nil)
	testing.expect_value(t, zip.write_entry(&w, "secret.txt", transmute([]u8)string("top secret")), nil)
	testing.expect_value(t, zip.commit(&w), nil)
	zip.close(&w)

	r_ok: zip.Reader
	testing.expect_value(t, zip.open(&r_ok, buf.buf[:]), nil)
	defer zip.close(&r_ok)
	zfs_ok, err_ok := zip.to_file(&r_ok, {password = "secret"})
	testing.expect_value(t, err_ok, nil)
	got, rerr := os.read_entire_file("secret.txt", context.allocator, vfs = zfs_ok)
	testing.expect_value(t, rerr, nil)
	defer delete(got)
	testing.expect_value(t, string(got), "top secret")

	r_no: zip.Reader
	testing.expect_value(t, zip.open(&r_no, buf.buf[:]), nil)
	defer zip.close(&r_no)
	zfs_no, err_no := zip.to_file(&r_no)
	testing.expect_value(t, err_no, nil)
	_, rerr2 := os.read_entire_file("secret.txt", context.allocator, vfs = zfs_no)
	testing.expect(t, rerr2 != nil)
}

@(private="file")
_zip_member_count :: proc(r: ^zip.Reader) -> (n: int) {
	it := zip.iterator_create(r)
	defer zip.iterator_destroy(&it)
	for _, _ in zip.iterate(&it) {
		n += 1
	}
	return
}

@(private="file")
_zip_temp_archive :: proc(t: ^testing.T, name: string, data: []u8) -> (dir, path: string) {
	err: os.Error
	dir, err = os.make_directory_temp("", "odin-zip-vfs-*", context.allocator)
	testing.expect_value(t, err, nil)
	path, err = filepath.join({dir, name}, context.allocator)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, os.write_entire_file(path, data), nil)
	return
}

// What an update through the VFS must keep: a symlink stays a link, an untouched member isn't
// rewritten, an encrypted one isn't rewritten in plain, and a failed rename changes nothing.
@(test)
test_zip_vfs_update_keeps_members :: proc(t: ^testing.T) {
	buf: bytes.Buffer
	defer bytes.buffer_destroy(&buf)
	{
		w: zip.Writer
		testing.expect_value(t, zip.create(&w, bytes.buffer_to_stream(&buf)), nil)
		testing.expect_value(t, zip.write_entry(&w, "stored.txt", transmute([]u8)string("stored data"), {method = .Store}), nil)
		testing.expect_value(t, zip.write_entry(&w, "sealed.txt", transmute([]u8)string("sealed"), {password = "pw"}), nil)
		testing.expect_value(t, zip.write_entry(&w, "victim.txt", transmute([]u8)string("victim")), nil)
		testing.expect_value(t, zip.write_entry_with_info(&w, {path = "link", type = .Symlink, link_target = "stored.txt"}), nil)
		testing.expect_value(t, zip.write_entry(&w, "ab:c.txt", transmute([]u8)string("colon")), nil)
		testing.expect_value(t, zip.commit(&w), nil)
		zip.close(&w)
	}
	tmp_dir, zip_path := _zip_temp_archive(t, "keep.zip", buf.buf[:])
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
		delete(zip_path)
	}

	w: zip.Writer
	testing.expect_value(t, zip.update(&w, zip_path), nil)
	zfs, zerr := zip.to_file(&w, {password = "pw"})
	testing.expect_value(t, zerr, nil)

	// A member whose name has a `:` is listed, not hidden.
	testing.expect(t, os.is_file("ab:c.txt", zfs))

	// Opened for writing, but never written: left as it was.
	f, ferr := os.open("stored.txt", {.Read, .Write, .Create}, vfs = zfs)
	testing.expect_value(t, ferr, nil)
	testing.expect_value(t, os.close(f), nil)

	// The writer has no password, so the encrypted member can't be rewritten, nor renamed over another.
	_, serr := os.open("sealed.txt", {.Read, .Write}, vfs = zfs)
	testing.expect_value(t, serr, os.Error(io.Error.Permission_Denied))
	testing.expect_value(t, os.rename("sealed.txt", "victim.txt", zfs, zfs), os.Error(io.Error.Permission_Denied))
	testing.expect(t, os.is_file("victim.txt", zfs))

	testing.expect_value(t, os.rename("link", "moved_link", zfs, zfs), nil)
	testing.expect_value(t, zip.commit(&w), nil)

	// Committed: the VFS is done.
	_, cerr := os.open("victim.txt", vfs = zfs)
	testing.expect_value(t, cerr, os.Error(io.Error.Closed))
	zip.close(&w)

	r: zip.Reader
	testing.expect_value(t, zip.open(&r, zip_path), nil)
	defer zip.close(&r)
	testing.expect_value(t, _zip_member_count(&r), 5)
	_expect_zip_member(t, &r, "victim.txt", "victim")

	stored, sterr := zip.find(&r, "stored.txt")
	testing.expect_value(t, sterr, nil)
	testing.expect_value(t, stored.method, archive.Method.Store)

	sealed, seerr := zip.find(&r, "sealed.txt")
	testing.expect_value(t, seerr, nil)
	testing.expect(t, sealed.encrypted)

	link, lerr := zip.find(&r, "moved_link")
	testing.expect_value(t, lerr, nil)
	testing.expect_value(t, link.type, archive.Entry_Type.Symlink)
	_expect_zip_missing(t, &r, "link")
}

// A member stored under `a\b.txt` shows up as `a/b.txt`; rewriting it must replace it, not add a second.
@(test)
test_zip_vfs_backslash_member :: proc(t: ^testing.T) {
	when ODIN_OS == .Windows {
		return // The writer stores `\` as `/` there, so the name can't be made.
	}
	buf: bytes.Buffer
	defer bytes.buffer_destroy(&buf)
	{
		w: zip.Writer
		testing.expect_value(t, zip.create(&w, bytes.buffer_to_stream(&buf)), nil)
		testing.expect_value(t, zip.write_entry(&w, "a\\b.txt", transmute([]u8)string("old")), nil)
		testing.expect_value(t, zip.commit(&w), nil)
		zip.close(&w)
	}
	tmp_dir, zip_path := _zip_temp_archive(t, "slash.zip", buf.buf[:])
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
		delete(zip_path)
	}

	w: zip.Writer
	testing.expect_value(t, zip.update(&w, zip_path), nil)
	zfs, zerr := zip.to_file(&w)
	testing.expect_value(t, zerr, nil)
	testing.expect_value(t, os.write_entire_file("a/b.txt", "new", vfs = zfs), nil)
	testing.expect_value(t, zip.commit(&w), nil)
	zip.close(&w)

	r: zip.Reader
	testing.expect_value(t, zip.open(&r, zip_path), nil)
	defer zip.close(&r)
	testing.expect_value(t, _zip_member_count(&r), 1)
	_expect_zip_member(t, &r, "a/b.txt", "new")
}

// Closing the archive first leaves its files closed, not dangling; ASan catches a use after free.
@(test)
test_zip_vfs_close_archive_first :: proc(t: ^testing.T) {
	data := _build_test_zip_bytes()
	defer delete(data)

	r: zip.Reader
	testing.expect_value(t, zip.open(&r, data), nil)
	zfs, zerr := zip.to_file(&r)
	testing.expect_value(t, zerr, nil)

	f, ferr := os.open("hello.txt", vfs = zfs)
	testing.expect_value(t, ferr, nil)
	buf: [5]u8
	_, rerr := os.read(f, buf[:])
	testing.expect_value(t, rerr, nil)

	// A forward-only member stream: no `.Read_At` or `.Seek`.
	modes := io.query(os.to_stream(f))
	testing.expect(t, .Read in modes)
	testing.expect(t, .Read_At not_in modes)
	testing.expect(t, .Seek not_in modes)

	sub, serr := os.open("sub", vfs = zfs)
	testing.expect_value(t, serr, nil)
	it := os.read_directory_iterator_create(sub)

	zip.close(&r)

	_, r2err := os.read(f, buf[:])
	testing.expect_value(t, r2err, os.Error(io.Error.Closed))
	_, _, ok := os.read_directory_iterator(&it)
	testing.expect(t, !ok)
	os.read_directory_iterator_destroy(&it)
	testing.expect_value(t, os.close(sub), nil)
	testing.expect_value(t, os.close(f), nil)
}

@(private="file")
_Zip_Worker :: struct {
	root:   ^os.File,
	id:     int,
	write:  bool,
	failed: ^int,
}

@(test)
test_zip_vfs_concurrent_threads :: proc(t: ^testing.T) {
	when !thread.IS_SUPPORTED {
		return
	}
	tmp_dir, terr := os.make_directory_temp("", "odin-zip-vfs-mt-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	zip_path, jerr := filepath.join({tmp_dir, "shared.zip"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(zip_path)

	initial := _build_test_zip_bytes()
	defer delete(initial)
	testing.expect_value(t, os.write_entire_file(zip_path, initial), nil)

	w: zip.Writer
	testing.expect_value(t, zip.update(&w, zip_path), nil)
	zfs, zerr := zip.to_file(&w)
	testing.expect_value(t, zerr, nil)

	failed := 0
	workers: [4]_Zip_Worker
	threads: [4]^thread.Thread

	worker_proc :: proc(th: ^thread.Thread) {
		wk := (^_Zip_Worker)(th.data)
		_ = os.close(wk.root)
		names := [4]string{"log0.txt", "log1.txt", "log2.txt", "log3.txt"}
		for _ in 0 ..< 25 {
			data, rerr := os.read_entire_file("hello.txt", context.allocator, vfs = wk.root)
			if rerr != nil || string(data) != "hello world" {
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
		workers[i] = {root = zfs, id = i, write = (i % 2 == 1), failed = &failed}
		threads[i] = thread.create(worker_proc)
		threads[i].data = &workers[i]
		thread.start(threads[i])
	}
	for i in 0 ..< 4 {
		thread.join(threads[i])
		thread.destroy(threads[i])
	}

	testing.expect_value(t, failed, 0)
	testing.expect_value(t, zip.commit(&w), nil)
	zip.close(&w)

	r: zip.Reader
	testing.expect_value(t, zip.open(&r, zip_path), nil)
	defer zip.close(&r)
	_expect_zip_member(t, &r, "hello.txt", "hello world")
	_expect_zip_member(t, &r, "log1.txt", "log line")
	_expect_zip_member(t, &r, "log3.txt", "log line")
}
