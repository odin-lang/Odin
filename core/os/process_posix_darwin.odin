#+private
package os

import "base:runtime"

import "core:bytes"
import "core:sys/darwin"
import "core:sys/posix"
import "core:sys/unix"
import "core:time"

foreign import libsystem "system:System"

foreign libsystem {
	sysctl :: proc "c" (
		name: [^]i32, namelen: u32,
		oldp: rawptr, oldlenp: ^uint,
		newp: rawptr, newlen: uint,
	) -> posix.result ---

	@(link_name="sysctlbyname")
	_sysctlbyname :: proc(path: cstring, oldp: rawptr, oldlenp: rawptr, newp: rawptr, newlen: int) -> posix.result ---

	// NOTE(Oskar): available from OSX 10.6 and iOS 3.2.
	// For older versions there is `syscall(SYS_thread_selfid)`, but not really
	// the same thing apparently.
	pthread_threadid_np :: proc "c" (rawptr, ^u64) -> i32 ---

	posix_spawn_file_actions_init        :: proc "c" (actions: ^posix_spawn_file_actions_t) -> posix.Errno ---
	posix_spawn_file_actions_destroy     :: proc "c" (actions: ^posix_spawn_file_actions_t) -> posix.Errno ---
	posix_spawn_file_actions_adddup2     :: proc "c" (actions: ^posix_spawn_file_actions_t, fd, new_fd: posix.FD) -> posix.Errno ---
	posix_spawn_file_actions_addopen     :: proc "c" (actions: ^posix_spawn_file_actions_t, fd: posix.FD, path: cstring, flags: posix.O_Flags, mode: posix.mode_t) -> posix.Errno ---
	// NOTE: available from macOS 10.15.
	posix_spawn_file_actions_addchdir_np :: proc "c" (actions: ^posix_spawn_file_actions_t, path: cstring) -> posix.Errno ---
}

// Opaque on Darwin: a pointer the `posix_spawn_file_actions_*` procedures allocate and free.
posix_spawn_file_actions_t :: distinct rawptr

/*
	Starts the process with `posix_spawn`, not `fork`. In a multithreaded process, a forked child
	can't safely run anything but async-signal-safe code, and Darwin's own at-fork handlers in
	libSystem break that: if another thread was inside a once-initializer (such as libnotify's) when
	the process forked, the child aborts before it reaches `execve`, and the caller sees it killed
	by SIGKILL. `posix_spawn` creates the child in the kernel, without those handlers, and reports
	a failure to exec as its result.
*/
_process_spawn :: proc(desc: Process_Desc, exe: cstring, cmd: [^]cstring, env: [^]cstring, cwd: cstring) -> (process: Process, err: Error) {
	actions: posix_spawn_file_actions_t
	if errno := posix_spawn_file_actions_init(&actions); errno != nil {
		return {}, errno
	}
	defer posix_spawn_file_actions_destroy(&actions)

	// As `_process_fork`: a stream that isn't redirected reads or writes `/dev/null`.
	redirect :: proc(actions: ^posix_spawn_file_actions_t, f: ^File, std_fd: posix.FD) -> posix.Errno {
		if f == nil {
			return posix_spawn_file_actions_addopen(actions, std_fd, "/dev/null", {.RDWR}, {})
		}
		return posix_spawn_file_actions_adddup2(actions, (^File_Impl)(f.impl).fd, std_fd)
	}
	if errno := redirect(&actions, desc.stderr, posix.STDERR_FILENO); errno != nil {
		return {}, errno
	}
	if errno := redirect(&actions, desc.stdout, posix.STDOUT_FILENO); errno != nil {
		return {}, errno
	}
	if errno := redirect(&actions, desc.stdin, posix.STDIN_FILENO); errno != nil {
		return {}, errno
	}
	if cwd != nil {
		if errno := posix_spawn_file_actions_addchdir_np(&actions, cwd); errno != nil {
			return {}, errno
		}
	}

	pid: posix.pid_t
	if errno := posix.posix_spawn(&pid, exe, &actions, nil, cmd, env); errno != nil {
		return {}, errno
	}
	process, _ = _process_open(int(pid), {})
	return
}

_get_current_thread_id :: proc "contextless" () -> int {
	tid: u64
	pthread_threadid_np(nil, &tid)
	return int(tid)
}

_get_processor_core_count :: proc() -> int {
	count: int = 0
	count_size := size_of(count)
	if _sysctlbyname("hw.logicalcpu", &count, &count_size, nil, 0) == .OK {
		if count > 0 {
			return count
		}
	}

	return 1
}

_process_info_by_pid :: proc(pid: int, selection: Process_Info_Fields, allocator: runtime.Allocator) -> (info: Process_Info, err: Error) {
	get_pidinfo :: proc(pid: int, selection: Process_Info_Fields) -> (ppid: u32, prio: Maybe(i32), uid: posix.uid_t, ok: bool) {
		// Short info is enough and requires less permissions if the priority isn't requested.
		if .Priority in selection {
			info: darwin.proc_taskallinfo
			ret := darwin.proc_pidinfo(posix.pid_t(pid), .TASKALLINFO, 0, &info, size_of(info))
			if ret > 0 {
				assert(ret == size_of(info))
				ppid = info.pbsd.pbi_ppid
				prio = info.ptinfo.pti_priority
				uid  = info.pbsd.pbi_uid
				ok   = true
				return
			}
		}

		// Try short info, requires less permissions, but doesn't give a `nice`.
		psinfo: darwin.proc_bsdshortinfo
		ret := darwin.proc_pidinfo(posix.pid_t(pid), .SHORTBSDINFO, 0, &psinfo, size_of(psinfo))
		if ret > 0 {
			assert(ret == size_of(psinfo))
			ppid = psinfo.pbsi_ppid
			uid  = psinfo.pbsi_uid
			ok   = true
		}

		return
	}


	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	info.pid = pid

	// Thought on errors is: allocation failures return immediately (also why the non-allocation stuff is done first),
	// other errors usually mean other parts of the info could be retrieved though, so in those cases we keep trying to get the other information.

	pidinfo: {
		if selection & {.PPid, .Priority, .Username } != {} {
			ppid, mprio, uid, ok := get_pidinfo(pid, selection)
			if !ok {
				if err == nil {
					err = _get_platform_error()
				}
				break pidinfo
			}

			if .PPid in selection {
				info.ppid = int(ppid)
				info.fields += {.PPid}
			}

			if prio, has_prio := mprio.?; has_prio && .Priority in selection {
				info.priority = int(prio)
				info.fields += {.Priority}
			}

			if .Username in selection {
				pw := posix.getpwuid(uid)
				if pw == nil {
					if err == nil {
						err = _get_platform_error()
					}
					break pidinfo
				}

				info.username = clone_string(string(pw.pw_name), allocator) or_return
				info.fields += {.Username}
			}
		}
	}

	if .Working_Dir in selection {
		pinfo: darwin.proc_vnodepathinfo
		ret := darwin.proc_pidinfo(posix.pid_t(pid), .VNODEPATHINFO, 0, &pinfo, size_of(pinfo))
		if ret > 0 {
			assert(ret == size_of(pinfo))
			info.working_dir = clone_string(string(cstring(raw_data(pinfo.pvi_cdir.vip_path[:]))), allocator) or_return
			info.fields += {.Working_Dir}
		} else if err == nil {
			err = _get_platform_error()
		}
	}

	if .Executable_Path in selection {
		buffer: [darwin.PIDPATHINFO_MAXSIZE]byte = ---
		ret := darwin.proc_pidpath(posix.pid_t(pid), raw_data(buffer[:]), len(buffer))
		if ret > 0 {
			info.executable_path = clone_string(string(buffer[:ret]), allocator) or_return
			info.fields += {.Executable_Path}
		} else if err == nil {
			err = _get_platform_error()
		}
	}

	args: if selection & { .Command_Line, .Command_Args, .Environment } != {} {
		mib := []i32{
			unix.CTL_KERN,
			unix.KERN_PROCARGS2,
			i32(pid),
		}
		length: uint
		if sysctl(raw_data(mib), 3, nil, &length, nil, 0) != .OK {
			if err == nil {
				err = _get_platform_error()
			}
			break args
		}

		buf := runtime.make_aligned([]byte, length, 4, temp_allocator) or_return
		if sysctl(raw_data(mib), 3, raw_data(buf), &length, nil, 0) != .OK {
			if err == nil {
				err = _get_platform_error()

				// Looks like EINVAL is returned here if you don't have permission.
				if err == Platform_Error(posix.Errno.EINVAL) {
					err = .Permission_Denied
				}
			}
			break args
		}

		buf = buf[:length]

		if len(buf) < 4 {
			break args
		}

		// Layout isn't really documented anywhere, I deduced it to be:
		// i32        - argc
		// cstring    - command name (skipped)
		// [^]byte    - couple of 0 bytes (skipped)
		// [^]cstring - argv (up to argc entries)
		// [^]cstring - key=value env entries until the end (many intermittent 0 bytes and entries without `=` we skip here too)

		argc := (^i32)(raw_data(buf))^
		buf = buf[size_of(i32):]

		{
			command_line := make([dynamic]byte, temp_allocator) or_return
			argv := make([dynamic]string, temp_allocator) or_return

			_, _ = bytes.split_iterator(&buf, {0})
			buf = bytes.trim_left(buf, {0})

			first_arg := true
			for arg in bytes.split_iterator(&buf, {0}) {
				if !first_arg {
					append(&command_line, ' ') or_return
				}
				append(&command_line, ..arg) or_return
				append(&argv, string(arg)) or_return

				first_arg = false
				argc -= 1
				if argc == 0 {
					break
				}
			}

			if .Command_Line in selection {
				info.command_line = clone_string(string(command_line[:]), allocator) or_return
				info.fields += {.Command_Line}
			}
			if .Command_Args in selection {
				info.command_args = make([]string, len(argv), allocator) or_return
				for arg, k in argv {
					info.command_args[k] = clone_string(arg, allocator) or_return
				}
				info.fields += {.Command_Args}
			}
		}

		if .Environment in selection {
			environment := make([dynamic]string, temp_allocator) or_return

			for entry in bytes.split_iterator(&buf, {0}) {
				if bytes.index_byte(entry, '=') > -1 {
					append(&environment, string(entry)) or_return
				}
			}

			info.environment = make([]string, len(environment), allocator) or_return
			for entry, k in environment {
				info.environment[k] = clone_string(entry, allocator) or_return
			}
			info.fields += {.Environment}
		}
	}

	// Fields were requested that we didn't add.
	if err == nil && selection - info.fields != {} {
		err = .Unsupported
	}

	return
}

_process_list :: proc(allocator: runtime.Allocator) -> (list: []int, err: Error) {
	ret := darwin.proc_listallpids(nil, 0)
	if ret < 0 {
		err = _get_platform_error()
		return
	}

	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })

	buffer := make([]i32, ret, temp_allocator) or_return
	ret = darwin.proc_listallpids(raw_data(buffer), ret*size_of(i32))
	if ret < 0 {
		err = _get_platform_error()
		return
	}

	list = make([]int, ret, allocator) or_return
	#no_bounds_check for &entry, i in list {
		entry = int(buffer[i])
	}

	return
}

_process_open :: proc(pid: int, flags: Process_Open_Flags) -> (process: Process, err: Error) {
	rusage: darwin.rusage_info_v0
	if ret := darwin.proc_pid_rusage(posix.pid_t(pid), .V0, &rusage); ret != 0 {
		err = _get_platform_error()
		return
	}

	// Using the start time as the handle, there is no pidfd or anything on Darwin.
	// There is a uuid, but once a process becomes a zombie it changes...
	process.handle = uintptr(rusage.ri_proc_start_abstime)
	process.pid    = int(pid)
	return
}

_process_handle_still_valid :: proc(p: Process) -> Error {
	rusage: darwin.rusage_info_v0
	if ret := darwin.proc_pid_rusage(posix.pid_t(p.pid), .V0, &rusage); ret != 0 {
		return _get_platform_error()
	}

	handle := uintptr(rusage.ri_proc_start_abstime)
	if p.handle != handle {
		return posix.Errno.ESRCH
	}

	return nil
}

_process_state_update_times :: proc(p: Process, state: ^Process_State) {
	rusage: darwin.rusage_info_v0
	if ret := darwin.proc_pid_rusage(posix.pid_t(p.pid), .V0, &rusage); ret != 0 {
		return
	}

	// NOTE(laytan): I have no clue if this is correct, the output seems correct comparing it with `time`'s output.
	HZ :: 20000000

	state.user_time   = (
		(time.Duration(rusage.ri_user_time) / HZ * time.Second) +
		 time.Duration(rusage.ri_user_time  % HZ))
	state.system_time = (
		(time.Duration(rusage.ri_system_time) / HZ * time.Second) +
		 time.Duration(rusage.ri_system_time % HZ))

	return
}
