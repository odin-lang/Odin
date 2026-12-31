package tests_nbio

import "core:nbio"
import "core:testing"
import "core:time"
import "core:os"

@(test)
close_invalid_handle :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		nbio.close(max(nbio.Handle))

		ev(t, nbio.run(), nil)
	}
}

@(test)
write_read_close :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		@static content := [20]byte{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20}
		@static result: [20]byte

		FILENAME :: "test_write_read_close"

		nbio.open_poly(FILENAME, t, on_open, mode={.Read, .Write, .Create, .Trunc})

		on_open :: proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.open.err, nil)

			nbio.write_poly(op.open.handle, 0, content[:], t, on_write)
		}

		on_write :: proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.write.err, nil)
			ev(t, op.write.written, len(content))

			nbio.read_poly(op.write.handle, 0, result[:], t, on_read, all=true)
		}

		on_read :: proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.read.err, nil)
			ev(t, op.read.read, len(result))
			ev(t, result, content)

			nbio.close_poly(op.read.handle, t, on_close)
		}

		on_close :: proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.close.err, nil)
			os.remove(FILENAME)
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
read_empty_file :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		FILENAME :: "test_read_empty_file"

		handle, err := nbio.open_sync(FILENAME, mode={.Read, .Write, .Create, .Trunc})
		ev(t, err, nil)

		buf: [128]byte
		nbio.read_poly(handle, 0, buf[:], t, proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.read.err, nbio.FS_Error.EOF)
			ev(t, op.read.read, 0)

			nbio.close_poly(op.read.handle, t, proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.close.err, nil)
				os.remove(FILENAME)
			})
		})

		ev(t, nbio.run(), nil)
	}
}

@(test)
read_entire_file :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		nbio.read_entire_file(#file, t, on_read)

		on_read :: proc(t: rawptr, data: []byte, err: nbio.Read_Entire_File_Error) {
			t := (^testing.T)(t)
			ev(t, err.value, nil)
			ev(t, string(data), #load(#file, string))
			delete(data)
		}
	}
}

@(test)
stat_file :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		expected, os_err := os.stat(#file, context.temp_allocator)
		ev(t, os_err, nil)

		State :: struct {
			t:        ^testing.T,
			expected: os.File_Info,
		}
		state := State{t = t, expected = expected}

		nbio.open_poly(#file, &state, on_open)

		on_open :: proc(op: ^nbio.Operation, state: ^State) {
			if !ev(state.t, op.open.err, nil) { return }
			nbio.stat_poly(op.open.handle, state, on_stat)
		}

		on_stat :: proc(op: ^nbio.Operation, state: ^State) {
			ev(state.t, op.stat.err, nil)
			ev(state.t, op.stat.type, nbio.File_Type.Regular)
			ev(state.t, op.stat.size, state.expected.size)
			ev(state.t, op.stat.last_modified, state.expected.modification_time)
			nbio.close_poly(op.stat.handle, state.t, on_close)
		}

		on_close :: proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.close.err, nil)
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
read_write_nonzero_offset_and_errors :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		FILENAME :: "test_nbio_offset_errors"
		payload := [10]byte{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9'}
		got: [10]byte

		fh, oerr := nbio.open_sync(FILENAME, mode = {.Read, .Write, .Create, .Trunc})
		if !ev(t, oerr, nil) { return }
		defer os.remove(FILENAME)

		// Write at offset 16, read back at offset 16.
		nbio.write_poly2(fh, 16, payload[:], t, &got, proc(op: ^nbio.Operation, t: ^testing.T, got: ^[10]byte) {
			ev(t, op.write.err, nil)
			ev(t, op.write.written, 10)
			nbio.read_poly2(op.write.handle, 16, got[:], t, got, proc(op: ^nbio.Operation, t: ^testing.T, got: ^[10]byte) {
				ev(t, op.read.err, nil)
				ev(t, op.read.read, 10)
				ev(t, string(got[:]), "0123456789")
				nbio.close_poly(op.read.handle, t, proc(op: ^nbio.Operation, t: ^testing.T) {
					ev(t, op.close.err, nil)
				})
			}, all = true)
		}, all = true)

		// Open errors: Not_Found (direct and nested missing parent), Not_A_Directory, and Exists.
		not_found_ok := false
		nbio.open_poly2("definitely_does_not_exist_nbio_test_12345", t, &not_found_ok, proc(op: ^nbio.Operation, t: ^testing.T, ok: ^bool) {
			ev(t, op.open.err, nbio.FS_Error.Not_Found)
			ok^ = true
		})

		nested_not_found_ok := false
		nbio.open_poly2("definitely_does_not_exist_nbio_dir_12345/missing.txt", t, &nested_not_found_ok, proc(op: ^nbio.Operation, t: ^testing.T, ok: ^bool) {
			ev(t, op.open.err, nbio.FS_Error.Not_Found)
			ok^ = true
		})

		not_dir_ok := false
		nbio.open_poly2(FILENAME + "/child", t, &not_dir_ok, proc(op: ^nbio.Operation, t: ^testing.T, ok: ^bool) {
			when ODIN_OS == .Windows {
				e(t, op.open.err == .Not_Found || op.open.err == .Not_A_Directory)
			} else {
				ev(t, op.open.err, nbio.FS_Error.Not_A_Directory)
			}
			ok^ = true
		})

		exists_ok := false
		nbio.open_poly2(FILENAME, t, &exists_ok, proc(op: ^nbio.Operation, t: ^testing.T, ok: ^bool) {
			ev(t, op.open.err, nbio.FS_Error.Exists)
			ok^ = true
		}, mode = {.Write, .Create, .Excl})

		// Opening "." opens the current directory on all platforms.
		dot_dir_ok := false
		nbio.open_poly2(".", t, &dot_dir_ok, proc(op: ^nbio.Operation, t: ^testing.T, ok: ^bool) {
			ev(t, op.open.err, nil)
			if op.open.err != nil { return }
			nbio.stat_poly2(op.open.handle, t, ok, proc(op: ^nbio.Operation, t: ^testing.T, ok: ^bool) {
				ev(t, op.stat.err, nil)
				ev(t, op.stat.type, nbio.File_Type.Directory)
				ok^ = true
				nbio.close(op.stat.handle)
			})
		})

		// Permission_Denied (POSIX EACCES normalization; skipped if running as root).
		perm_ok := true
		when ODIN_OS != .Windows {
			NO_PERM_FILE :: "test_nbio_no_perm"
			if np_f, np_err := os.create(NO_PERM_FILE); np_err == nil {
				os.close(np_f)
				if os.chmod(NO_PERM_FILE, {}) == nil {
					if f, oerr := os.open(NO_PERM_FILE); oerr == .Permission_Denied {
						perm_ok = false
						nbio.open_poly2(NO_PERM_FILE, t, &perm_ok, proc(op: ^nbio.Operation, t: ^testing.T, ok: ^bool) {
							ev(t, op.open.err, nbio.FS_Error.Permission_Denied)
							ok^ = true
						})
					} else if oerr == nil {
						os.close(f)
					}
				}
			}
			defer {
				_ = os.chmod(NO_PERM_FILE, {.Read_User, .Write_User})
				_ = os.remove(NO_PERM_FILE)
			}
		}

		// Stat invalid handle -> error.
		stat_err_ok := false
		nbio.stat_poly2(max(nbio.Handle), t, &stat_err_ok, proc(op: ^nbio.Operation, t: ^testing.T, ok: ^bool) {
			e(t, op.stat.err != nil)
			ok^ = true
		})

		ev(t, nbio.run(), nil)
		e(t, not_found_ok)
		e(t, nested_not_found_ok)
		e(t, not_dir_ok)
		e(t, exists_ok)
		e(t, dot_dir_ok)
		e(t, perm_ok)
		e(t, stat_err_ok)
	}
}

@(test)
open_with_ephemeral_path :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		path_buf: [512]byte
		src := #file
		e(t, len(src) <= len(path_buf))
		copy(path_buf[:], src)

		opened := false
		nbio.open_poly2(string(path_buf[:len(src)]), t, &opened, proc(op: ^nbio.Operation, t: ^testing.T, opened: ^bool) {
			ev(t, op.open.err, nil)
			opened^ = true
			nbio.close(op.open.handle)
		})

		// Overwrite the caller-owned path buffer before the loop ticks.
		for i in 0 ..< len(src) {
			path_buf[i] = 'X'
		}

		ev(t, nbio.run(), nil)
		e(t, opened)
	}
}
