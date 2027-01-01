#+build !windows
#+build !wasi
#+build !uefi
package tests_core_os

import "core:os"
import "core:log"
import "core:sync"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:thread"
import "core:time"

@(test)
test_process_exec :: proc(t: ^testing.T) {
	state, stdout, stderr, err := os.process_exec({
		command = {"echo", "hellope"},
	}, context.allocator)
	defer delete(stdout)
	defer delete(stderr)

	if err == .Unsupported {
		log.warn("process_exec unsupported")
		return
	}

	testing.expect_value(t, state.exited,  true)
	testing.expect_value(t, state.success, true)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, string(stdout), "hellope\n")
	testing.expect_value(t, string(stderr), "")
}

// A read end whose descriptor was closed under it (by a stray close
// elsewhere) is no empty pipe: pipe_has_data reports an error, so
// process_exec's read loop, which polls until an error, EOF or
// Broken_Pipe, ends instead of spinning.
//
// The descriptor is closed in a forked child: the child has one thread and
// its own copy of the descriptor table, so the close cannot free a number
// that a test on another thread holds. The child calls only close, poll
// (inside pipe_has_data) and _exit, which are async-signal-safe.
@(test)
test_pipe_has_data_on_a_closed_descriptor :: proc(t: ^testing.T) {
	r, w, err := os.pipe()
	if !testing.expect_value(t, err, nil) {
		return
	}
	defer os.close(r)
	defer os.close(w)

	pid := posix.fork()
	if !testing.expect(t, pid >= 0, "fork failed") {
		return
	}
	if pid == 0 {
		posix.close(posix.FD(os.fd(r)))
		_, perr := os.pipe_has_data(r)
		posix._exit(0 if perr != nil else 1)
	}

	status: i32
	testing.expect_value(t, posix.waitpid(pid, &status, {}), pid)
	testing.expectf(t, posix.WIFEXITED(status) && posix.WEXITSTATUS(status) == 0,
		"a closed descriptor reads as an empty pipe (child status %x)", status)
}

@(test)
test_process_exit_code :: proc(t: ^testing.T) {
	state, stdout, stderr, err := os.process_exec({
		command = {"sh", "-c", "exit 3"},
	}, context.allocator)
	defer delete(stdout)
	defer delete(stderr)

	if err == .Unsupported {
		log.warn("process_exec unsupported")
		return
	}

	testing.expect_value(t, err, nil)
	testing.expect_value(t, state.exited,    true)
	testing.expect_value(t, state.success,   false)
	testing.expect_value(t, state.exit_code, 3)
	testing.expect_value(t, state.signal,    0)
}

@(test)
test_process_signal :: proc(t: ^testing.T) {
	state, stdout, stderr, err := os.process_exec({
		command = {"sh", "-c", "kill -s KILL $$"},
	}, context.allocator)
	defer delete(stdout)
	defer delete(stderr)

	if err == .Unsupported {
		log.warn("process_exec unsupported")
		return
	}

	testing.expect_value(t, err, nil)
	testing.expect_value(t, state.exited,    true)
	testing.expect_value(t, state.success,   false)
	testing.expect_value(t, state.exit_code, 9)
	testing.expect_value(t, state.signal,    9)
}

// `working_dir` and a redirected stdin reach the child.
@(test)
test_process_exec_working_dir_and_stdin :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "odin-process-*", context.allocator)
	testing.expect_value(t, derr, nil)
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	marker, jerr := os.join_path({dir, "marker.txt"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(marker)
	testing.expect_value(t, os.write_entire_file(marker, "in the working directory\n"), nil)

	r, w, perr := os.pipe()
	testing.expect_value(t, perr, nil)
	defer os.close(r)
	_, werr := os.write_string(w, "from stdin\n")
	testing.expect_value(t, werr, nil)
	testing.expect_value(t, os.close(w), nil)

	state, stdout, stderr, err := os.process_exec({
		command     = {"sh", "-c", "cat marker.txt; cat"},
		working_dir = dir,
		stdin       = r,
	}, context.allocator)
	defer delete(stdout)
	defer delete(stderr)

	if err == .Unsupported {
		log.warn("process_exec unsupported")
		return
	}

	testing.expect_value(t, err, nil)
	testing.expect_value(t, state.success, true)
	testing.expect_value(t, string(stdout), "in the working directory\nfrom stdin\n")
	testing.expect_value(t, string(stderr), "")
}

// A file the kernel can't execute is an error from `process_start`, not a child that exits.
@(test)
test_process_start_exec_failure :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "odin-process-*", context.allocator)
	testing.expect_value(t, derr, nil)
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	bogus, jerr := os.join_path({dir, "not-a-program"}, context.allocator)
	testing.expect_value(t, jerr, nil)
	defer delete(bogus)
	testing.expect_value(t, os.write_entire_file(bogus, []byte{0, 1, 2, 3}), nil)
	testing.expect_value(t, os.chmod(bogus, {.Read_User, .Write_User, .Execute_User}), nil)

	process, err := os.process_start({command = {bogus}})
	if err == .Unsupported {
		log.warn("process_start unsupported")
		return
	}
	testing.expectf(t, err != nil, "started %v", process)
	if err == nil {
		_, _ = os.process_wait(process)
	}
}

// `process_exec` waits without a timeout. Waiting with one takes a different path on Linux.
@(test)
test_process_wait_timeout_exit_code_and_signal :: proc(t: ^testing.T) {
	Case :: struct {
		script:    string,
		exit_code: int,
		signal:    int,
		success:   bool,
	}
	cases := []Case{
		{"exit 0",          0, 0, true},
		{"exit 4",          4, 0, false},
		{"kill -s KILL $$", 9, 9, false},
	}

	for c in cases {
		p, err := os.process_start({command = {"sh", "-c", c.script}})
		if err == .Unsupported {
			log.warn("process_start unsupported")
			return
		}
		if !testing.expect_value(t, err, nil) {
			continue
		}

		state, wait_err := os.process_wait(p, 10 * time.Second)
		testing.expect_value(t, wait_err, nil)
		testing.expectf(t, state.exited, "%q: expected the process to have exited", c.script)
		testing.expectf(t, state.exit_code == c.exit_code, "%q: expected exit_code %d, got %d", c.script, c.exit_code, state.exit_code)
		testing.expectf(t, state.signal == c.signal, "%q: expected signal %d, got %d", c.script, c.signal, state.signal)
		testing.expectf(t, state.success == c.success, "%q: expected success %v, got %v", c.script, c.success, state.success)
	}
}

@(private="file")
ignore_signal :: proc "c" (_: posix.Signal) {}

// A program with a signal handler, such as one that handles SIGCHLD, has its
// `poll` calls interrupted with EINTR. `process_exec` must read the child's
// output to the end anyway.
@(test)
test_process_exec_interrupted_by_signals :: proc(t: ^testing.T) {
	action := posix.sigaction_t{sa_handler = ignore_signal}
	previous: posix.sigaction_t
	testing.expect_value(t, posix.sigaction(.SIGUSR2, &action, &previous), posix.result.OK)
	defer posix.sigaction(.SIGUSR2, &previous, nil)

	done: bool
	interrupter := thread.create_and_start_with_poly_data2(&done, posix.pthread_self(), proc(done: ^bool, target: posix.pthread_t) {
		for !sync.atomic_load(done) {
			posix.pthread_kill(target, .SIGUSR2)
			time.sleep(100 * time.Microsecond)
		}
	})

	state, stdout, stderr, err := os.process_exec({
		command = {"sh", "-c", "sleep 0.2; echo hellope"},
	}, context.allocator)
	defer delete(stdout)
	defer delete(stderr)

	sync.atomic_store(&done, true)
	thread.join(interrupter)
	thread.destroy(interrupter)

	if err == .Unsupported {
		log.warn("process_exec unsupported")
		return
	}

	testing.expect_value(t, err, nil)
	testing.expect_value(t, state.exited,  true)
	testing.expect_value(t, state.success, true)
	testing.expect_value(t, string(stdout), "hellope\n")
	testing.expect_value(t, string(stderr), "")
}

// `working_dir` only sets where the child starts. A relative executable is
// resolved against the current directory of this process, as on Windows
// (https://github.com/odin-lang/Odin/issues/8553).
@(test)
test_process_exec_relative_to_current_dir :: proc(t: ^testing.T) {
	// Made in the current directory so `relative_root` below is a short
	// relative path, not one that climbs to `/` and so resolves the same from
	// anywhere.
	root, root_err := os.make_directory_temp(".", "odin_process_working_dir_*", context.temp_allocator)
	if root_err == .Unsupported {
		log.warn("core:os directory functionality is unsupported, skipping test")
		return
	}
	if !testing.expect_value(t, root_err, nil) {
		return
	}
	defer os.remove_all(root)

	absolute_root, abs_err := os.get_absolute_path(root, context.temp_allocator)
	if !testing.expect_value(t, abs_err, nil) {
		return
	}
	cwd, cwd_err := os.get_working_directory(context.temp_allocator)
	if !testing.expect_value(t, cwd_err, nil) {
		return
	}
	relative_root, rel_err := os.get_relative_path(cwd, absolute_root, context.temp_allocator)
	if !testing.expect_value(t, rel_err, nil) {
		return
	}

	sub, _ := os.join_path({absolute_root, "sub"}, context.temp_allocator)
	if !testing.expect_value(t, os.make_directory(sub), nil) {
		return
	}

	// A copy in `sub` too, so running it by mistake shows up in the output.
	// Each prints which copy ran and the name of the directory it runs in.
	PROGRAM :: "odin_test_working_dir_program"
	scripts := [][2]string{
		{absolute_root, "#!/bin/sh\necho root\nbasename \"$(pwd)\"\n"},
		{sub,           "#!/bin/sh\necho sub\nbasename \"$(pwd)\"\n"},
	}
	for script in scripts {
		path, _ := os.join_path({script[0], PROGRAM}, context.temp_allocator)
		if !testing.expect_value(t, os.write_entire_file(path, script[1], os.Permissions_Read_All + os.Permissions_Execute_All + {.Write_User}), nil) {
			return
		}
	}

	relative_sub, _ := os.join_path({relative_root, "sub"}, context.temp_allocator)

	Case :: struct {
		executable: string,
		found:      bool,
	}
	cases := []Case{
		{concat(relative_root, "/", PROGRAM),        true},
		{concat("./", relative_root, "/", PROGRAM), true},
		{concat(absolute_root, "/", PROGRAM),        true},
		// Only in `working_dir`, which is not searched.
		{"./" + PROGRAM,                             false},
		{PROGRAM,                                    false},
	}

	for working_dir in ([]string{sub, relative_sub}) {
		for c in cases {
			state, stdout, stderr, err := os.process_exec({
				working_dir = working_dir,
				command     = {c.executable},
			}, context.allocator)
			defer delete(stdout)
			defer delete(stderr)

			if err == .Unsupported {
				log.warn("process_exec unsupported")
				return
			}

			if c.found {
				testing.expectf(t, err == nil, "%q in %q: error %v", c.executable, working_dir, err)
				testing.expectf(t, state.success, "%q in %q: %v", c.executable, working_dir, state)
				testing.expectf(t, string(stdout) == "root\nsub\n", "%q in %q: stdout %q", c.executable, working_dir, string(stdout))
			} else {
				testing.expectf(t, err == .Not_Exist, "%q in %q: error %v, want Not_Exist (stdout %q)", c.executable, working_dir, err, string(stdout))
			}
		}
	}
}

@(private="file")
concat :: proc(parts: ..string) -> string {
	s, _ := strings.concatenate(parts, context.temp_allocator)
	return s
}
