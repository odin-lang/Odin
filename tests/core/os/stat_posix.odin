#+build !windows
#+build !wasi
#+build !uefi
#+build !js
package tests_core_os

import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"

// `stat(2)` needs only search permission on the parent directories, so
// `os.stat` must not need read permission on the file itself
// (https://github.com/odin-lang/Odin/issues/8907).
@(test)
test_stat_without_read_permission :: proc(t: ^testing.T) {
	root, root_err := os.make_directory_temp("", "odin_stat_*", context.temp_allocator)
	if !testing.expect_value(t, root_err, nil) {
		return
	}
	defer os.remove_all(root)

	path, _ := os.join_path({root, "locked.txt"}, context.temp_allocator)
	if !testing.expect_value(t, os.write_entire_file(path, "x", os.Permissions{}), nil) {
		return
	}

	fi, err := os.stat(path, context.allocator)
	defer os.file_info_delete(fi, context.allocator)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, fi.type, os.File_Type.Regular)
	testing.expect_value(t, fi.name, "locked.txt")
	testing.expect_value(t, fi.size, 1)

	testing.expect(t, os.is_file(path))
	testing.expect(t, !os.is_dir(path))
	mtime, mtime_err := os.modification_time_by_path(path)
	testing.expect_value(t, mtime_err, nil)
	testing.expect_value(t, mtime, fi.modification_time)
}

// `fullpath` is the absolute path with symbolic links resolved.
@(test)
test_stat_resolves_symlinks :: proc(t: ^testing.T) {
	root, root_err := os.make_directory_temp("", "odin_stat_*", context.temp_allocator)
	if !testing.expect_value(t, root_err, nil) {
		return
	}
	defer os.remove_all(root)

	target, _ := os.join_path({root, "target.txt"}, context.temp_allocator)
	link,   _ := os.join_path({root, "link.txt"},   context.temp_allocator)
	if !testing.expect_value(t, os.write_entire_file(target, "hellope"), nil) {
		return
	}
	if !testing.expect_value(t, os.symlink(target, link), nil) {
		return
	}

	target_fi, target_err := os.stat(target, context.allocator)
	defer os.file_info_delete(target_fi, context.allocator)
	link_fi, link_err := os.stat(link, context.allocator)
	defer os.file_info_delete(link_fi, context.allocator)

	testing.expect_value(t, target_err, nil)
	testing.expect_value(t, link_err, nil)
	testing.expect(t, strings.has_prefix(target_fi.fullpath, "/"), target_fi.fullpath)
	testing.expect(t, strings.has_suffix(target_fi.fullpath, "/target.txt"), target_fi.fullpath)
	testing.expect_value(t, link_fi.fullpath, target_fi.fullpath)
	testing.expect_value(t, link_fi.name, "target.txt")
	testing.expect_value(t, link_fi.type, os.File_Type.Regular)
	testing.expect_value(t, link_fi.size, 7)
	testing.expect(t, os.same_file(target_fi, link_fi))
	testing.expect(t, os.is_file(link))
}

// Opening a FIFO for reading wakes a writer blocked in `open`, so `stat` and
// `is_file` must not open it.
@(test)
test_stat_fifo_does_not_open_it :: proc(t: ^testing.T) {
	root, root_err := os.make_directory_temp("", "odin_stat_*", context.temp_allocator)
	if !testing.expect_value(t, root_err, nil) {
		return
	}
	defer os.remove_all(root)

	fifo, _ := os.join_path({root, "fifo"}, context.temp_allocator)
	cfifo := strings.clone_to_cstring(fifo, context.temp_allocator)
	if !testing.expect_value(t, posix.mkfifo(cfifo, {.IRUSR, .IWUSR}), posix.result.OK) {
		return
	}

	Writer :: struct {
		path:   cstring,
		opened: bool,
		fd:     posix.FD,
	}
	writer := Writer{path = cfifo}
	writer_thread := thread.create_and_start_with_poly_data(&writer, proc(w: ^Writer) {
		// Blocks until a reader opens the FIFO.
		w.fd = posix.open(w.path, {.WRONLY})
		sync.atomic_store(&w.opened, true)
	})

	// Give the writer time to block in `open`. If it has not yet, the test
	// cannot fail, so this does not make it flaky.
	time.sleep(50 * time.Millisecond)

	fi, err := os.stat(fifo, context.allocator)
	defer os.file_info_delete(fi, context.allocator)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, fi.type, os.File_Type.Named_Pipe)
	testing.expect(t, !os.is_file(fifo))
	testing.expect(t, !os.is_dir(fifo))

	time.sleep(50 * time.Millisecond)
	testing.expect(t, !sync.atomic_load(&writer.opened), "stat opened the FIFO and woke the writer")

	// Open it ourselves to let the writer go.
	reader := posix.open(cfifo, {.NONBLOCK})
	thread.join(writer_thread)
	thread.destroy(writer_thread)
	if writer.fd != -1 {
		posix.close(writer.fd)
	}
	if reader != -1 {
		posix.close(reader)
	}
}
