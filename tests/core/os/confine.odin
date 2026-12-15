package tests_core_os

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"

Confine_Bad_Path :: struct {
	path: string,
	err:  os.Error,
}

@(test)
test_confine_os_dir_basic :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "odin-confine-basic-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	root_path, jerr := filepath.join({tmp_dir, "sandbox"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(root_path)
	testing.expect_value(t, os.make_directory(root_path), nil)

	outside_path, ojerr := filepath.join({tmp_dir, "outside.txt"}, context.allocator)
	testing.expect_value(t, ojerr, nil)
	defer delete(outside_path)
	testing.expect_value(t, os.write_entire_file(outside_path, "secret"), nil)

	dir, oerr := os.open(root_path)
	testing.expect_value(t, oerr, nil)
	defer os.close(dir)

	testing.expect(t, os.is_dir(".", dir))
	testing.expect(t, !os.is_file(".", dir))

	testing.expect_value(t, os.make_directory("sub", vfs = dir), nil)
	testing.expect_value(t, os.make_directory_all("a/b/c", vfs = dir), nil)
	testing.expect(t, os.is_dir("a/b/c", dir))

	testing.expect_value(t, os.write_entire_file("root.txt", "hello root", vfs = dir), nil)
	testing.expect(t, os.exists("root.txt", dir))
	testing.expect(t, os.is_file("root.txt", dir))

	got, rerr := os.read_entire_file("root.txt", context.allocator, vfs = dir)
	testing.expect_value(t, rerr, nil)
	defer delete(got)
	testing.expect_value(t, string(got), "hello root")

	f, ferr := os.open("a/b/c/leaf.txt", {.Read, .Write, .Create, .Trunc}, vfs = dir)
	testing.expect_value(t, ferr, nil)
	_, werr := os.write_string(f, "abcdef")
	testing.expect_value(t, werr, nil)
	testing.expect_value(t, os.truncate(f, 4), nil)
	testing.expect_value(t, os.close(f), nil)

	leaf, lerr := os.read_entire_file("a/b/../b/c/leaf.txt", context.allocator, vfs = dir)
	testing.expect_value(t, lerr, nil)
	defer delete(leaf)
	testing.expect_value(t, string(leaf), "abcd")

	fi, serr := os.stat("a/b/c/leaf.txt", context.allocator, dir)
	testing.expect_value(t, serr, nil)
	defer os.file_info_delete(fi, context.allocator)
	testing.expect_value(t, fi.name, "leaf.txt")
	testing.expect_value(t, fi.size, i64(4))
	testing.expect_value(t, fi.type, os.File_Type.Regular)

	self_fi, sserr := os.stat(".", context.allocator, dir)
	testing.expect_value(t, sserr, nil)
	defer os.file_info_delete(self_fi, context.allocator)
	testing.expect_value(t, self_fi.type, os.File_Type.Directory)

	reopened, roerr := os.open(".", vfs = dir)
	testing.expect_value(t, roerr, nil)
	testing.expect(t, os.is_dir(".", reopened))
	testing.expect_value(t, os.close(reopened), nil)

	_, wr_dir_err := os.open(".", {.Write}, vfs = dir)
	testing.expect_value(t, wr_dir_err, os.Error(os.General_Error.Is_Dir))

	testing.expect_value(t, os.rename("root.txt", "sub/moved.txt", dir, dir), nil)
	testing.expect(t, !os.exists("root.txt", dir))
	testing.expect(t, os.exists("sub/moved.txt", dir))

	testing.expect_value(t, os.write_entire_file("sub/target.txt", "old", vfs = dir), nil)
	testing.expect_value(t, os.rename("sub/moved.txt", "sub/target.txt", dir, dir), nil)
	replaced, rperr := os.read_entire_file("sub/target.txt", context.allocator, vfs = dir)
	testing.expect_value(t, rperr, nil)
	defer delete(replaced)
	testing.expect_value(t, string(replaced), "hello root")

	testing.expect_value(t, os.copy_file("copied.txt", "sub/target.txt", dir, dir), nil)
	copied, cperr := os.read_entire_file("copied.txt", context.allocator, vfs = dir)
	testing.expect_value(t, cperr, nil)
	defer delete(copied)
	testing.expect_value(t, string(copied), "hello root")

	{
		w := os.walker_create(".", dir)
		defer os.walker_destroy(&w)
		seen := 0
		for wfi in os.walker_walk(&w) {
			seen += 1
			_ = wfi
		}
		_, wwalk_err := os.walker_error(&w)
		testing.expect_value(t, wwalk_err, nil)
		testing.expect(t, seen >= 6)
	}

	abs_p, aerr := os.get_absolute_path("sub/target.txt", context.allocator, dir)
	testing.expect_value(t, aerr, nil)
	defer delete(abs_p)
	testing.expect(t, strings.has_suffix(abs_p, "target.txt"))

	testing.expect_value(t, os.remove("copied.txt", dir), nil)
	testing.expect(t, !os.exists("copied.txt", dir))

	testing.expect_value(t, os.remove_all("a", dir), nil)
	testing.expect(t, !os.exists("a", dir))
}

@(test)
test_confine_os_dir_escapes :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "odin-confine-esc-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	root_path, jerr := filepath.join({tmp_dir, "sandbox"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(root_path)
	testing.expect_value(t, os.make_directory(root_path), nil)

	outside_path, ojerr := filepath.join({tmp_dir, "outside.txt"}, context.allocator)
	testing.expect_value(t, ojerr, nil)
	defer delete(outside_path)
	testing.expect_value(t, os.write_entire_file(outside_path, "top secret"), nil)

	dir, oerr := os.open(root_path)
	testing.expect_value(t, oerr, nil)
	defer os.close(dir)

	testing.expect_value(t, os.make_directory("sub", vfs = dir), nil)
	testing.expect_value(t, os.write_entire_file("parent.txt", "parent data", vfs = dir), nil)

	bad_paths := []Confine_Bad_Path{
		{"..",                    .Permission_Denied},
		{"../outside.txt",        .Permission_Denied},
		{"sub/../../outside.txt", .Permission_Denied},
		{"/outside.txt",          .Permission_Denied},
		{"foo\x00bar",            .Invalid_Path},
	}
	for bp in bad_paths {
		_, err := os.open(bp.path, vfs = dir)
		testing.expect_value(t, err, bp.err)
		_, serr := os.stat(bp.path, context.allocator, dir)
		testing.expect_value(t, serr, bp.err)
		testing.expect_value(t, os.remove(bp.path, dir), bp.err)
		testing.expect_value(t, os.make_directory(bp.path, vfs = dir), bp.err)
		testing.expect_value(t, os.rename("parent.txt", bp.path, dir, dir), bp.err)
		_, aerr := os.get_absolute_path(bp.path, context.allocator, dir)
		testing.expect_value(t, aerr, bp.err)
	}
	testing.expect(t, os.is_file("parent.txt", dir))

	// A trailing separator names a directory, as on POSIX: it never creates a file.
	_, ts_create := os.open("fresh/", {.Write, .Create}, vfs = dir)
	testing.expect_value(t, ts_create, os.Error(os.General_Error.Is_Dir))
	testing.expect(t, !os.exists("fresh", dir))
	_, ts_file := os.open("parent.txt/", vfs = dir)
	testing.expect(t, ts_file != nil)
	ts_dir, ts_dir_err := os.open("sub/", vfs = dir)
	testing.expect_value(t, ts_dir_err, nil)
	testing.expect_value(t, os.close(ts_dir), nil)

	// `.Excl` without `.Create` means nothing, as on POSIX; with it, an existing file is refused.
	excl, excl_err := os.open("parent.txt", {.Read, .Excl}, vfs = dir)
	testing.expect_value(t, excl_err, nil)
	testing.expect_value(t, os.close(excl), nil)
	_, create_excl_err := os.open("parent.txt", {.Write, .Create, .Excl}, vfs = dir)
	testing.expect_value(t, create_excl_err, os.Error(os.General_Error.Exist))

	when ODIN_OS == .Windows {
		win_bad := []Confine_Bad_Path{
			{"\\outside.txt",        .Permission_Denied},
			{"C:\\Windows\\win.ini", .Permission_Denied},
			{"C:foo",                .Permission_Denied},
			{"\\\\localhost\\c$",    .Permission_Denied},
			{"parent.txt:stream",    .Invalid_Path},
		}
		for bp in win_bad {
			_, err := os.open(bp.path, vfs = dir)
			testing.expect_value(t, err, bp.err)
		}
	}

	sub, sub_err := os.open("sub", vfs = dir)
	testing.expect_value(t, sub_err, nil)
	defer os.close(sub)
	_, up_err := os.open("../parent.txt", vfs = sub)
	testing.expect_value(t, up_err, os.Error(.Permission_Denied))

	file_h, fh_err := os.open("parent.txt", vfs = dir)
	testing.expect_value(t, fh_err, nil)
	defer os.close(file_h)
	_, not_dir_err := os.open("child", vfs = file_h)
	testing.expect_value(t, not_dir_err, os.Error(os.General_Error.Invalid_Dir))

	// As without `vfs`: an existing directory is not an error, an existing file is `.Exist`.
	testing.expect_value(t, os.make_directory(".", vfs = dir), nil)
	testing.expect_value(t, os.make_directory("sub", vfs = dir), nil)
	testing.expect_value(t, os.make_directory_all("sub", vfs = dir), nil)
	testing.expect_value(t, os.make_directory("parent.txt", vfs = dir), os.Error(os.General_Error.Exist))
	testing.expect_value(t, os.make_directory_all("parent.txt/below", vfs = dir), os.Error(os.General_Error.Exist))
	testing.expect_value(t, os.make_directory("", vfs = dir), os.Error(os.General_Error.Invalid_Path))
	testing.expect_value(t, os.make_directory_all("", vfs = dir), os.Error(os.General_Error.Invalid_Path))
	testing.expect_value(t, os.remove(".", dir), os.Error(os.Error(.Permission_Denied)))
	testing.expect_value(t, os.rename(".", "x", dir, dir), os.Error(os.General_Error.Invalid_Path))
	testing.expect_value(t, os.rename("parent.txt", ".", dir, dir), os.Error(os.General_Error.Invalid_Path))

	testing.expect(t, os.exists(outside_path))
}

when ODIN_OS == .Windows {
	@(test)
	test_confine_os_dir_windows_junction :: proc(t: ^testing.T) {
		tmp_dir, terr := os.make_directory_temp("", "odin-confine-junc-*", context.allocator)
		testing.expect_value(t, terr, nil)
		defer {
			_ = os.remove_all(tmp_dir)
			delete(tmp_dir)
		}

		sandbox_path, sjerr := filepath.join({tmp_dir, "sandbox"}, context.allocator)
		testing.expect_value(t, sjerr, nil)
		defer delete(sandbox_path)
		testing.expect_value(t, os.make_directory(sandbox_path), nil)

		outside_dir, odjerr := filepath.join({tmp_dir, "outside"}, context.allocator)
		testing.expect_value(t, odjerr, nil)
		defer delete(outside_dir)
		testing.expect_value(t, os.make_directory(outside_dir), nil)

		secret_path, spjerr := filepath.join({outside_dir, "secret.txt"}, context.allocator)
		testing.expect_value(t, spjerr, nil)
		defer delete(secret_path)
		testing.expect_value(t, os.write_entire_file(secret_path, "do not touch"), nil)

		junc_path, jjerr := filepath.join({sandbox_path, "junc"}, context.allocator)
		testing.expect_value(t, jjerr, nil)
		defer delete(junc_path)

		state, stdout, stderr, perr := os.process_exec({
			command = {"cmd.exe", "/c", "mklink", "/J", junc_path, outside_dir},
		}, context.allocator)
		delete(stdout)
		delete(stderr)
		// `mklink /J` needs no privileges, so not making one is a failure, not a reason to skip.
		if !testing.expectf(t, perr == nil && state.exit_code == 0, "mklink /J failed: %v, exit code %v", perr, state.exit_code) {
			return
		}

		dir, oerr := os.open(sandbox_path)
		testing.expect_value(t, oerr, nil)
		defer os.close(dir)

		denied := os.Error(.Permission_Denied)

		_, e1 := os.open("junc/secret.txt", vfs = dir)
		testing.expect_value(t, e1, denied)

		_, e2 := os.stat("junc/secret.txt", context.allocator, dir)
		testing.expect_value(t, e2, denied)

		_, e3 := os.stat("junc", context.allocator, dir)
		testing.expect_value(t, e3, denied)

		_, e4 := os.open("junc/escape_create.txt", {.Write, .Create}, vfs = dir)
		testing.expect_value(t, e4, denied)

		// `.Excl` alone means nothing, so this follows the junction, which must be refused.
		_, e5 := os.open("junc", {.Read, .Excl}, vfs = dir)
		testing.expect_value(t, e5, denied)

		// `.Create` + `.Excl` doesn't follow it: the name is taken.
		_, e6 := os.open("junc", {.Write, .Create, .Excl}, vfs = dir)
		testing.expect_value(t, e6, os.Error(os.General_Error.Exist))

		testing.expect_value(t, os.make_directory("junc/newdir", vfs = dir), denied)
		testing.expect_value(t, os.rename("junc/secret.txt", "stolen.txt", dir, dir), denied)
		_, e7 := os.get_absolute_path("junc/secret.txt", context.allocator, dir)
		testing.expect_value(t, e7, denied)

		testing.expect_value(t, os.remove("junc/secret.txt", dir), denied)
		testing.expect(t, os.exists(secret_path))

		testing.expect_value(t, os.remove_all("junc", dir), nil)
		testing.expect(t, os.exists(secret_path))
		still, srerr := os.read_entire_file(secret_path, context.allocator)
		testing.expect_value(t, srerr, nil)
		defer delete(still)
		testing.expect_value(t, string(still), "do not touch")
	}
}

when ODIN_OS == .Linux || ODIN_OS == .Darwin || ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD {
	@(test)
	test_confine_os_dir_posix_symlinks :: proc(t: ^testing.T) {
		tmp_dir, terr := os.make_directory_temp("", "odin-confine-link-*", context.allocator)
		testing.expect_value(t, terr, nil)
		defer {
			_ = os.remove_all(tmp_dir)
			delete(tmp_dir)
		}
		join :: proc(t: ^testing.T, parts: ..string) -> string {
			p, err := filepath.join(parts, context.allocator)
			testing.expect_value(t, err, nil)
			return p
		}
		sandbox_path := join(t, tmp_dir, "sandbox")
		defer delete(sandbox_path)
		outside_dir := join(t, tmp_dir, "outside")
		defer delete(outside_dir)
		secret_path := join(t, outside_dir, "secret.txt")
		defer delete(secret_path)
		testing.expect_value(t, os.make_directory(sandbox_path), nil)
		testing.expect_value(t, os.make_directory(outside_dir), nil)
		testing.expect_value(t, os.write_entire_file(secret_path, "do not touch"), nil)

		dir, oerr := os.open(sandbox_path)
		testing.expect_value(t, oerr, nil)
		defer os.close(dir)
		testing.expect_value(t, os.make_directory("sub", vfs = dir), nil)
		testing.expect_value(t, os.write_entire_file("sub/inner.txt", "inner", vfs = dir), nil)

		links := [][2]string{
			{outside_dir,             "abs_link"},
			{"../outside",            "rel_link"},
			{"../outside/secret.txt", "file_link"},
			{"loop",                  "loop"},
			{"sub",                   "in_link"},
			{"sub/inner.txt",         "in_file_link"},
		}
		for l in links {
			link_path := join(t, sandbox_path, l[1])
			testing.expect_value(t, os.symlink(l[0], link_path), nil)
			delete(link_path)
		}

		bad_links := []Confine_Bad_Path{
			{"abs_link/secret.txt", .Permission_Denied},
			{"rel_link/secret.txt", .Permission_Denied},
			{"file_link",           .Permission_Denied},
			{"loop",                .Invalid_Path},
			{"loop/x",              .Invalid_Path},
		}
		for e in bad_links {
			_, open_err := os.open(e.path, vfs = dir)
			testing.expect_value(t, open_err, e.err)
			_, write_err := os.open(e.path, {.Write, .Trunc}, vfs = dir)
			testing.expect_value(t, write_err, e.err)
			_, stat_err := os.stat(e.path, context.allocator, dir)
			testing.expect_value(t, stat_err, e.err)
			_, abs_err := os.get_absolute_path(e.path, context.allocator, dir)
			testing.expect_value(t, abs_err, e.err)
		}
		denied := os.Error(.Permission_Denied)
		testing.expect_value(t, os.make_directory("rel_link/new", vfs = dir), denied)
		testing.expect_value(t, os.rename("sub/inner.txt", "rel_link/stolen.txt", dir, dir), denied)
		testing.expect_value(t, os.rename("rel_link/secret.txt", "stolen.txt", dir, dir), denied)
		testing.expect_value(t, os.remove("rel_link/secret.txt", dir), denied)

		// Removing a link removes the link, never what it points to.
		testing.expect_value(t, os.remove("file_link", dir), nil)
		still, serr := os.read_entire_file(secret_path, context.allocator)
		testing.expect_value(t, serr, nil)
		defer delete(still)
		testing.expect_value(t, string(still), "do not touch")

		// Links that stay inside are followed.
		via_dir, verr := os.read_entire_file("in_link/inner.txt", context.allocator, vfs = dir)
		testing.expect_value(t, verr, nil)
		defer delete(via_dir)
		testing.expect_value(t, string(via_dir), "inner")
		excl, excl_err := os.open("in_file_link", {.Read, .Excl}, vfs = dir)
		testing.expect_value(t, excl_err, nil)
		testing.expect_value(t, os.close(excl), nil)
		_, create_excl_err := os.open("in_file_link", {.Write, .Create, .Excl}, vfs = dir)
		testing.expect_value(t, create_excl_err, os.Error(os.General_Error.Exist))

		// Only search permission is needed on the directories along the way (OpenBSD has no `O_SEARCH`).
		when ODIN_OS != .OpenBSD {
			testing.expect_value(t, os.make_directory("noread", vfs = dir), nil)
			testing.expect_value(t, os.write_entire_file("noread/f.txt", "searchable", vfs = dir), nil)
			noread_path := join(t, sandbox_path, "noread")
			defer delete(noread_path)
			testing.expect_value(t, os.chmod(noread_path, {.Write_User, .Execute_User}), nil)
			defer _ = os.chmod(noread_path, os.Permissions_Default_Directory)
			got, gerr := os.read_entire_file("noread/f.txt", context.allocator, vfs = dir)
			testing.expect_value(t, gerr, nil)
			defer delete(got)
			testing.expect_value(t, string(got), "searchable")
		}
	}
}

@(private="file")
_Confine_Worker :: struct {
	dir:    ^os.File,
	id:     int,
	failed: ^int,
}

@(test)
test_confine_os_dir_concurrent :: proc(t: ^testing.T) {
	when !thread.IS_SUPPORTED {
		return
	}
	tmp_dir, terr := os.make_directory_temp("", "odin-confine-mt-*", context.allocator)
	testing.expect_value(t, terr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	dir, oerr := os.open(tmp_dir)
	testing.expect_value(t, oerr, nil)
	defer os.close(dir)

	testing.expect_value(t, os.write_entire_file("shared.txt", "shared content", vfs = dir), nil)

	failed := 0
	workers: [4]_Confine_Worker
	threads: [4]^thread.Thread

	worker_proc :: proc(th: ^thread.Thread) {
		w := (^_Confine_Worker)(th.data)
		names := [4]string{"w0.txt", "w1.txt", "w2.txt", "w3.txt"}
		my_name := names[w.id]
		for _ in 0 ..< 25 {
			data, rerr := os.read_entire_file("shared.txt", context.allocator, vfs = w.dir)
			if rerr != nil || string(data) != "shared content" {
				sync.atomic_add(w.failed, 1)
			}
			delete(data)

			if werr := os.write_entire_file(my_name, "worker payload", vfs = w.dir); werr != nil {
				sync.atomic_add(w.failed, 1)
			}
			got, gerr := os.read_entire_file(my_name, context.allocator, vfs = w.dir)
			if gerr != nil || string(got) != "worker payload" {
				sync.atomic_add(w.failed, 1)
			}
			delete(got)
			if rerr2 := os.remove(my_name, w.dir); rerr2 != nil {
				sync.atomic_add(w.failed, 1)
			}
		}
	}

	for i in 0 ..< 4 {
		workers[i] = {dir = dir, id = i, failed = &failed}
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
