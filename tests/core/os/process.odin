#+build !windows
#+build !wasi
package tests_core_os

import "core:os"
import "core:log"
import "core:sync"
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

@(private="file")
ignore_signal :: proc "c" (_: posix.Signal) {}

// A program with a signal handler, such as one that handles SIGCHLD, has its
// `poll` calls interrupted with EINTR. `process_exec` must read the child's
// output to the end anyway.
@(test)
test_process_exec_interrupted_by_signals :: proc(t: ^testing.T) {
	action := posix.sigaction_t{sa_handler = ignore_signal}
	previous: posix.sigaction_t
	testing.expect_value(t, posix.sigaction(.SIGUSR1, &action, &previous), posix.result.OK)
	defer posix.sigaction(.SIGUSR1, &previous, nil)

	done: bool
	interrupter := thread.create_and_start_with_poly_data2(&done, posix.pthread_self(), proc(done: ^bool, target: posix.pthread_t) {
		for !sync.atomic_load(done) {
			posix.pthread_kill(target, .SIGUSR1)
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

// A relative executable is resolved against `working_dir`, whether
// `working_dir` itself is absolute or relative to the current directory
// (https://github.com/odin-lang/Odin/issues/8553).
@(test)
test_process_exec_relative_to_working_dir :: proc(t: ^testing.T) {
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

	sub, _ := os.join_path({root, "sub"}, context.temp_allocator)
	if !testing.expect_value(t, os.make_directory(sub), nil) {
		return
	}

	PROGRAM :: "odin_test_working_dir_program"
	scripts := [][2]string{{root, "#!/bin/sh\necho root\n"}, {sub, "#!/bin/sh\necho sub\n"}}
	for script in scripts {
		path, _ := os.join_path({script[0], PROGRAM}, context.temp_allocator)
		if !testing.expect_value(t, os.write_entire_file(path, script[1], os.Permissions_Read_All + os.Permissions_Execute_All + {.Write_User}), nil) {
			return
		}
	}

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

	Case :: struct {
		executable: string,
		stdout:     string,
	}
	cases := []Case{
		{PROGRAM,          "root\n"},
		{"./" + PROGRAM,   "root\n"},
		{"sub/" + PROGRAM, "sub\n"},
	}

	for working_dir in ([]string{absolute_root, relative_root}) {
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

			testing.expectf(t, err == nil, "%q in %q: error %v", c.executable, working_dir, err)
			testing.expectf(t, state.success, "%q in %q: %v", c.executable, working_dir, state)
			testing.expectf(t, string(stdout) == c.stdout, "%q in %q: stdout %q, want %q", c.executable, working_dir, string(stdout), c.stdout)
		}
	}
}
