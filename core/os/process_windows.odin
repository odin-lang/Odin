#+private file
package os

import "base:intrinsics"
import "base:runtime"

import "core:strings"
import win32 "core:sys/windows"
import "core:time"

@(private="package")
_get_uid :: proc() -> int {
	return -1
}

@(private="package")
_get_euid :: proc() -> int {
	return -1
}

@(private="package")
_get_gid :: proc() -> int {
	return -1
}

@(private="package")
_get_egid :: proc() -> int {
	return -1
}

@(private="package")
_get_pid :: proc() -> int {
	return int(win32.GetCurrentProcessId())
}

@(private="package")
_get_ppid :: proc() -> int {
	our_pid := win32.GetCurrentProcessId()
	snap := win32.CreateToolhelp32Snapshot(win32.TH32CS_SNAPPROCESS, 0)
	if snap == win32.INVALID_HANDLE_VALUE {
		return -1
	}
	defer win32.CloseHandle(snap)
	entry := win32.PROCESSENTRY32W { dwSize = size_of(win32.PROCESSENTRY32W) }
	for status := win32.Process32FirstW(snap, &entry); status; /**/ {
		if entry.th32ProcessID == our_pid {
			return int(entry.th32ParentProcessID)
		}
		status = win32.Process32NextW(snap, &entry)
	}
	return -1
}

@(private="package")
_get_current_thread_id :: proc "contextless" () -> int {
	return int(win32.GetCurrentThreadId())
}

@(private="package")
_get_processor_core_count :: proc() -> int {
	length : win32.DWORD = 0
	result := win32.GetLogicalProcessorInformation(nil, &length)

	thread_count := 0
	if !result && win32.GetLastError() == 122 && length > 0 {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		processors, processors_err := make([]win32.SYSTEM_LOGICAL_PROCESSOR_INFORMATION, length, context.temp_allocator)
		if processors_err != nil {
			return 0
		}

		result = win32.GetLogicalProcessorInformation(&processors[0], &length)
		if result {
			for processor in processors {
				if processor.Relationship == .RelationProcessorCore {
					thread := intrinsics.count_ones(processor.ProcessorMask)
					thread_count += int(thread)
				}
			}
		}
	}

	return thread_count
}

@(private="package")
_process_list :: proc(allocator: runtime.Allocator) -> (list: []int, err: Error) {
	snap := win32.CreateToolhelp32Snapshot(win32.TH32CS_SNAPPROCESS, 0)
	if snap == win32.INVALID_HANDLE_VALUE {
		err = _get_platform_error()
		return
	}
	defer win32.CloseHandle(snap)

	list_d := make([dynamic]int, allocator) or_return
	defer if err != nil { delete(list_d) }

	entry := win32.PROCESSENTRY32W{dwSize = size_of(win32.PROCESSENTRY32W)}
	status := win32.Process32FirstW(snap, &entry)
	for status {
		append(&list_d, int(entry.th32ProcessID)) or_return
		status = win32.Process32NextW(snap, &entry)
	}
	list = list_d[:]
	return
}

@(require_results)
read_memory_as_struct :: proc(h: win32.HANDLE, addr: rawptr, dest: ^$T) -> (bytes_read: uint, err: Error) {
	if !win32.ReadProcessMemory(h, addr, dest, size_of(T), &bytes_read) {
		err = _get_platform_error()
	}
	return
}
@(require_results)
read_memory_as_slice :: proc(h: win32.HANDLE, addr: rawptr, dest: []$T) -> (bytes_read: uint, err: Error) {
	if !win32.ReadProcessMemory(h, addr, raw_data(dest), len(dest)*size_of(T), &bytes_read) {
		err = _get_platform_error()
	}
	return
}

@(private="package")
_process_info_by_pid :: proc(pid: int, selection: Process_Info_Fields, allocator: runtime.Allocator) -> (info: Process_Info, err: Error) {
	info.pid = pid
	// Note(flysand): Open the process handle right away to prevent some race
	// conditions. Once the handle is open, the process will be kept alive by
	// the OS.
	// `OpenProcess` returns NULL on failure, not `INVALID_HANDLE_VALUE`.
	ph: win32.HANDLE
	if selection & {.Command_Line, .Command_Args, .Environment, .Working_Dir, .Username} != {} {
		ph = win32.OpenProcess(
			win32.PROCESS_QUERY_LIMITED_INFORMATION | win32.PROCESS_VM_READ,
			false,
			u32(pid),
		)
		if ph == nil {
			err = _get_platform_error()
			return
		}
	}
	defer if ph != nil {
		win32.CloseHandle(ph)
	}
	snapshot_process: if selection & {.PPid, .Priority} != {} {
		entry, entry_err := _process_entry_by_pid(info.pid)
		if entry_err != nil {
			err = entry_err
			if entry_err == General_Error.Not_Exist {
				return
			} else {
				break snapshot_process
			}
		}
		if .PPid in selection {
			info.fields += {.PPid}
			info.ppid = int(entry.th32ParentProcessID)
		}
		if .Priority in selection {
			info.fields += {.Priority}
			info.priority = int(entry.pcPriClassBase)
		}
	}
	snapshot_modules: if .Executable_Path in selection {
		exe_path: string
		exe_path, err = _process_exe_by_pid(pid, allocator)
		if _, ok := err.(runtime.Allocator_Error); ok {
			return
		} else if err != nil {
			break snapshot_modules
		}
		info.executable_path = exe_path
		info.fields += {.Executable_Path}
	}
	read_peb: if selection & {.Command_Line, .Command_Args, .Environment, .Working_Dir} != {} {
		process_info_size: u32
		process_info: win32.PROCESS_BASIC_INFORMATION
		status := win32.NtQueryInformationProcess(ph, .ProcessBasicInformation, &process_info, size_of(process_info), &process_info_size)
		if status != 0 {
			// TODO(flysand): There's probably a mismatch between NTSTATUS and
			// windows userland error codes, I haven't checked.
			err = Platform_Error(status)
			break read_peb
		}
		assert(process_info.PebBaseAddress != nil)
		process_peb: win32.PEB
		_, err = read_memory_as_struct(ph, process_info.PebBaseAddress, &process_peb)
		if err != nil {
			break read_peb
		}
		process_params: win32.RTL_USER_PROCESS_PARAMETERS
		_, err = read_memory_as_struct(ph, process_peb.ProcessParameters, &process_params)
		if err != nil {
			break read_peb
		}
		temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
		if selection & {.Command_Line, .Command_Args} != {} {
			temp_allocator_scope(temp_allocator)
			cmdline_w := make([]u16, process_params.CommandLine.Length, temp_allocator) or_return
			_, err = read_memory_as_slice(ph, process_params.CommandLine.Buffer, cmdline_w)
			if err != nil {
				break read_peb
			}
			if .Command_Line in selection {
				info.command_line = win32_utf16_to_utf8(cmdline_w, allocator) or_return
				info.fields += {.Command_Line}
			}
			if .Command_Args in selection {
				info.command_args = _parse_command_line(cstring16(raw_data(cmdline_w)), allocator) or_return
				info.fields += {.Command_Args}
			}
		}
		if .Environment in selection {
			temp_allocator_scope(temp_allocator)
			env_len := process_params.EnvironmentSize / 2
			envs_w := make([]u16, env_len, temp_allocator) or_return
			_, err = read_memory_as_slice(ph, process_params.Environment, envs_w)
			if err != nil {
				break read_peb
			}
			info.environment = _parse_environment_block(raw_data(envs_w), allocator) or_return
			info.fields += {.Environment}
		}
		if .Working_Dir in selection {
			temp_allocator_scope(temp_allocator)
			cwd_w := make([]u16, process_params.CurrentDirectoryPath.Length, temp_allocator) or_return
			_, err = read_memory_as_slice(ph, process_params.CurrentDirectoryPath.Buffer, cwd_w)
			if err != nil {
				break read_peb
			}
			info.working_dir = win32_utf16_to_utf8(cwd_w, allocator) or_return
			info.fields += {.Working_Dir}
		}
	}
	read_username: if .Username in selection {
		username: string
		username, err = _get_process_user(ph, allocator)
		if _, ok := err.(runtime.Allocator_Error); ok {
			return
		} else if err != nil {
			break read_username
		}
		info.username = username
		info.fields += {.Username}
	}
	err = nil
	return
}

@(private="package")
_process_info_by_handle :: proc(process: Process, selection: Process_Info_Fields, allocator: runtime.Allocator) -> (info: Process_Info, err: Error) {
	pid := process.pid
	info.pid = pid
	// Data obtained from process snapshots
	snapshot_process: if selection & {.PPid, .Priority} != {} {
		entry, entry_err := _process_entry_by_pid(info.pid)
		if entry_err != nil {
			err = entry_err
			if entry_err == General_Error.Not_Exist {
				return
			} else {
				break snapshot_process
			}
		}
		if .PPid in selection {
			info.fields += {.PPid}
			info.ppid = int(entry.th32ParentProcessID)
		}
		if .Priority in selection {
			info.fields += {.Priority}
			info.priority = int(entry.pcPriClassBase)
		}
	}
	snapshot_module: if .Executable_Path in selection {
		exe_path: string
		exe_path, err = _process_exe_by_pid(pid, allocator)
		if _, ok := err.(runtime.Allocator_Error); ok {
			return
		} else if err != nil {
			break snapshot_module
		}
		info.executable_path = exe_path
		info.fields += {.Executable_Path}
	}
	ph := win32.HANDLE(process.handle)
	read_peb: if selection & {.Command_Line, .Command_Args, .Environment, .Working_Dir} != {} {
		process_info_size: u32
		process_info: win32.PROCESS_BASIC_INFORMATION
		status := win32.NtQueryInformationProcess(ph, .ProcessBasicInformation, &process_info, size_of(process_info), &process_info_size)
		if status != 0 {
			// TODO(flysand): There's probably a mismatch between NTSTATUS and
			// windows userland error codes, I haven't checked.
			err = Platform_Error(status)
			return
		}
		assert(process_info.PebBaseAddress != nil)
		process_peb: win32.PEB
		_, err = read_memory_as_struct(ph, process_info.PebBaseAddress, &process_peb)
		if err != nil {
			break read_peb
		}
		process_params: win32.RTL_USER_PROCESS_PARAMETERS
		_, err = read_memory_as_struct(ph, process_peb.ProcessParameters, &process_params)
		if err != nil {
			break read_peb
		}
		temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
		if selection & {.Command_Line, .Command_Args} != {} {
			temp_allocator_scope(temp_allocator)
			cmdline_w := make([]u16, process_params.CommandLine.Length, temp_allocator) or_return
			_, err = read_memory_as_slice(ph, process_params.CommandLine.Buffer, cmdline_w)
			if err != nil {
				break read_peb
			}
			if .Command_Line in selection {
				info.command_line = win32_utf16_to_utf8(cmdline_w, allocator) or_return
				info.fields += {.Command_Line}
			}
			if .Command_Args in selection {
				info.command_args = _parse_command_line(cstring16(raw_data(cmdline_w)), allocator) or_return
				info.fields += {.Command_Args}
			}
		}
		if .Environment in selection {
			temp_allocator_scope(temp_allocator)
			env_len := process_params.EnvironmentSize / 2
			envs_w := make([]u16, env_len, temp_allocator) or_return
			_, err = read_memory_as_slice(ph, process_params.Environment, envs_w)
			if err != nil {
				break read_peb
			}
			info.environment =  _parse_environment_block(raw_data(envs_w), allocator) or_return
			info.fields += {.Environment}
		}
		if .Working_Dir in selection {
			temp_allocator_scope(temp_allocator)
			cwd_w := make([]u16, process_params.CurrentDirectoryPath.Length, temp_allocator) or_return
			_, err = read_memory_as_slice(ph, process_params.CurrentDirectoryPath.Buffer, cwd_w)
			if err != nil {
				break read_peb
			}
			info.working_dir = win32_utf16_to_utf8(cwd_w, allocator) or_return
			info.fields += {.Working_Dir}
		}
	}
	read_username: if .Username in selection {
		username: string
		username, err = _get_process_user(ph, allocator)
		if _, ok := err.(runtime.Allocator_Error); ok {
			return
		} else if err != nil {
			break read_username
		}
		info.username = username
		info.fields += {.Username}
	}
	err = nil
	return
}

@(private="package")
_current_process_info :: proc(selection: Process_Info_Fields, allocator: runtime.Allocator) -> (info: Process_Info, err: Error) {
	info.pid = get_pid()
	snapshot_process: if selection & {.PPid, .Priority} != {} {
		entry, entry_err := _process_entry_by_pid(info.pid)
		if entry_err != nil {
			err = entry_err
			if entry_err == General_Error.Not_Exist {
				return
			} else {
				break snapshot_process
			}
		}
		if .PPid in selection {
			info.fields += {.PPid}
			info.ppid = int(entry.th32ProcessID)
		}
		if .Priority in selection {
			info.fields += {.Priority}
			info.priority = int(entry.pcPriClassBase)
		}
	}
	module_filename: if .Executable_Path in selection {
		exe_filename_w: [256]u16
		path_len := win32.GetModuleFileNameW(nil, raw_data(exe_filename_w[:]), len(exe_filename_w))
		assert(path_len > 0)
		info.executable_path = win32_utf16_to_utf8(exe_filename_w[:path_len], allocator) or_return
		info.fields += {.Executable_Path}
	}
	command_line: if selection & {.Command_Line, .Command_Args} != {} {
		command_line_w := win32.GetCommandLineW()
		assert(command_line_w != nil)
		if .Command_Line in selection {
			info.command_line = win32_wstring_to_utf8(command_line_w, allocator) or_return
			info.fields += {.Command_Line}
		}
		if .Command_Args in selection {
			info.command_args = _parse_command_line(command_line_w, allocator) or_return
			info.fields += {.Command_Args}
		}
	}
	read_environment: if .Environment in selection {
		env_block := win32.GetEnvironmentStringsW()
		assert(env_block != nil)
		defer win32.FreeEnvironmentStringsW(env_block)
		info.environment = _parse_environment_block(env_block, allocator) or_return
		info.fields += {.Environment}
	}
	read_username: if .Username in selection {
		process_handle := win32.GetCurrentProcess()
		username: string
		username, err = _get_process_user(process_handle, allocator)
		if _, ok := err.(runtime.Allocator_Error); ok {
			return
		} else if err != nil {
			break read_username
		}
		info.username = username
		info.fields += {.Username}
	}
	if .Working_Dir in selection {
		// TODO(flysand): Implement this by reading PEB
		err = .Mode_Not_Implemented
		return
	}
	err = nil
	return
}

@(private="package")
_process_open :: proc(pid: int, flags: Process_Open_Flags) -> (process: Process, err: Error) {
	// Note(flysand): The handle will be used for querying information so we
	// take the necessary permissions right away.
	dwDesiredAccess := win32.PROCESS_QUERY_LIMITED_INFORMATION | win32.SYNCHRONIZE
	if .Mem_Read in flags {
		dwDesiredAccess |= win32.PROCESS_VM_READ
	}
	if .Mem_Write in flags {
		dwDesiredAccess |= win32.PROCESS_VM_WRITE
	}
	// `process_kill` and `process_terminate` need `PROCESS_TERMINATE`. A
	// process the caller may query but not terminate, such as an elevated one,
	// is still opened without it, and killing it then fails with
	// `Permission_Denied`, as it does on the other platforms.
	handle := win32.OpenProcess(dwDesiredAccess | win32.PROCESS_TERMINATE, false, u32(pid))
	if handle == nil && win32.GetLastError() == win32.ERROR_ACCESS_DENIED {
		handle = win32.OpenProcess(dwDesiredAccess, false, u32(pid))
	}
	// `OpenProcess` returns NULL on failure, not `INVALID_HANDLE_VALUE`.
	if handle == nil {
		err = _get_platform_error()
	} else {
		process = {pid = pid, handle = uintptr(handle)}
	}
	return
}

// `CreateProcessW` resolves a relative executable against the directory of the
// current process, never against `lpCurrentDirectory`. The other platforms
// resolve it against the working directory, so do the same here and pass the
// result as `lpApplicationName`, which `CreateProcessW` does not search for.
//
// A relative path with a directory in it is always taken from the working
// directory. A plain name is taken from it when it is there; otherwise it is
// left to the usual search, which also covers `PATH`. Like `CreateProcessW`,
// `.exe` is added to a name without an extension.
//
// Returns `nil` when `CreateProcessW` should find the executable itself.
_executable_in_working_dir :: proc(name, working_dir: string, allocator: runtime.Allocator) -> (application_name: cstring16, err: Error) {
	if working_dir == "" || name == "" {
		return
	}
	// Leave absolute (`C:\x`, `\\server\x`), drive-relative (`C:x`) and
	// root-relative (`\x`) paths alone: they do not name a file in the
	// working directory.
	if _volume_name_len(name) > 0 || _is_path_separator(name[0]) {
		return
	}

	has_dir := strings.index_any(name, `\/`) >= 0

	base := name[strings.last_index_any(name, `\/`)+1:]
	extension := "" if strings.index_byte(base, '.') >= 0 else ".exe"

	separator := "" if _is_path_separator(working_dir[len(working_dir)-1]) else `\`
	path := concatenate({working_dir, separator, name, extension}, allocator) or_return
	path_w := win32_utf8_to_wstring(path, allocator) or_return

	if !has_dir {
		attributes := win32.GetFileAttributesW(path_w)
		if attributes == win32.INVALID_FILE_ATTRIBUTES || attributes & win32.FILE_ATTRIBUTE_DIRECTORY != 0 {
			return
		}
	}
	return path_w, nil
}

@(private="package")
_process_start :: proc(desc: Process_Desc) -> (process: Process, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	command_line   := _build_command_line(desc.command, temp_allocator) or_return
	command_line_w := win32_utf8_to_wstring(command_line, temp_allocator) or_return
	environment_block_w: []u16
	if desc.env != nil {
		environment_block  := _build_environment_block(desc.env, temp_allocator) or_return
		environment_block_w = win32_utf8_to_utf16(environment_block, temp_allocator) or_return
	}

	stderr_handle: win32.HANDLE	
	stdout_handle: win32.HANDLE	
	stdin_handle:  win32.HANDLE	

	null_handle: win32.HANDLE
	if desc.stdout == nil || desc.stderr == nil || desc.stdin == nil {
		null_handle = win32.CreateFileW(
			win32.L("NUL"),
			win32.GENERIC_READ|win32.GENERIC_WRITE,
			win32.FILE_SHARE_READ|win32.FILE_SHARE_WRITE,
			&win32.SECURITY_ATTRIBUTES{
				nLength        = size_of(win32.SECURITY_ATTRIBUTES),
				bInheritHandle = true,
			},
			win32.OPEN_EXISTING,
			win32.FILE_ATTRIBUTE_NORMAL,
			nil,
		)
		// Opening NUL should always succeed.
		assert(null_handle != nil)
	}
	// NOTE(laytan): I believe it is fine to close this handle right after CreateProcess,
	// and we don't have to hold onto this until the process exits.
	defer if null_handle != nil {
		win32.CloseHandle(null_handle)
	}

	if desc.stdout == nil {
		stdout_handle = null_handle
	} else {
		stdout_handle = win32.HANDLE((^File_Impl)(desc.stdout.impl).fd)
	}

	if desc.stderr == nil {
		stderr_handle = null_handle
	} else {
		stderr_handle = win32.HANDLE((^File_Impl)(desc.stderr.impl).fd)
	}

	if desc.stdin == nil {
		stdin_handle = null_handle
	} else {
		stdin_handle = win32.HANDLE((^File_Impl)(desc.stdin.impl).fd)
	}

	working_dir_w: cstring16
	if len(desc.working_dir) > 0 {
		working_dir_w = win32_utf8_to_wstring(desc.working_dir, temp_allocator) or_return
	}
	application_name_w: cstring16
	if len(desc.command) > 0 {
		application_name_w = _executable_in_working_dir(desc.command[0], desc.working_dir, temp_allocator) or_return
	}
	process_info: win32.PROCESS_INFORMATION
	ok := win32.CreateProcessW(
		application_name_w,
		command_line_w,
		nil,
		nil,
		true,
		win32.CREATE_UNICODE_ENVIRONMENT|win32.NORMAL_PRIORITY_CLASS,
		raw_data(environment_block_w),
		working_dir_w,
		&win32.STARTUPINFOW{
			cb = size_of(win32.STARTUPINFOW),
			hStdError  = stderr_handle,
			hStdOutput = stdout_handle,
			hStdInput  = stdin_handle,
			dwFlags = win32.STARTF_USESTDHANDLES,
		},
		&process_info,
	)
	if !ok {
		err = _get_platform_error()
		return
	}
	win32.CloseHandle(process_info.hThread)
	process = {pid = int(process_info.dwProcessId), handle = uintptr(process_info.hProcess)}
	return
}

@(private="package")
_process_wait :: proc(process: Process, timeout: time.Duration) -> (process_state: Process_State, err: Error) {
	handle := win32.HANDLE(process.handle)
	timeout_ms := u32(timeout / time.Millisecond) if timeout >= 0 else win32.INFINITE

	switch win32.WaitForSingleObject(handle, timeout_ms) {
	case win32.WAIT_OBJECT_0:
		exit_code: u32
		if !win32.GetExitCodeProcess(handle, &exit_code) {
			err =_get_platform_error()
			_process_close(process)
			return
		}
		time_created: win32.FILETIME
		time_exited: win32.FILETIME
		time_kernel: win32.FILETIME
		time_user: win32.FILETIME
		if !win32.GetProcessTimes(handle, &time_created, &time_exited, &time_kernel, &time_user) {
			err = _get_platform_error()
			_process_close(process)
			return
		}
		process_state = {
			exit_code   = int(exit_code),
			exited      = true,
			pid         = process.pid,
			success     = true,
			system_time = _filetime_to_duration(time_kernel),
			user_time   = _filetime_to_duration(time_user),
		}
		_process_close(process)
		return
	case win32.WAIT_TIMEOUT:
		err = General_Error.Timeout
		return
	case:
		err = _get_platform_error()
		_process_close(process)
		return
	}
}

_process_close :: proc(process: Process) -> Error {
	if !win32.CloseHandle(win32.HANDLE(process.handle)) {
		return _get_platform_error()
	}
	return nil
}

@(private="package")
_process_kill :: proc(process: Process) -> Error {
	// Note(flysand): This is different than what the task manager's "kill process"
	// functionality does, as we don't try to send WM_CLOSE message first. This
	// is quite a rough way to kill the process, which should be consistent with
	// linux. The error code 9 is to mimic SIGKILL event.
	if !win32.TerminateProcess(win32.HANDLE(process.handle), 9) {
		return _get_platform_error()
	}
	return nil
}

@(private="package")
_process_terminate :: proc(process: Process) -> Error {
	Enum_Windows_State :: struct {
		has_windows: bool,
		pid:         int,
	}
	state: Enum_Windows_State
	state.pid = process.pid
	ok := win32.EnumWindows(
		proc "system" (hwnd: win32.HWND, lParam: win32.LPARAM) -> win32.BOOL {
			#assert(size_of(win32.LPARAM) == size_of(^Enum_Windows_State))
			state := (^Enum_Windows_State)(rawptr(uintptr(lParam)))

			dwPid: win32.DWORD
			win32.GetWindowThreadProcessId(hwnd, &dwPid)
			if (dwPid == win32.DWORD(state.pid)) {
				state.has_windows = true
				win32.PostMessageW(hwnd, win32.WM_CLOSE, 0, 0)
			}

			return true
		},
		win32.LPARAM(uintptr(&state)),
	)
	if state.has_windows {
		if ok {
			return nil
		}

		err      := _get_platform_error()
		kill_err := _process_kill(process)
		return kill_err == nil ? nil : err
	}

	if !win32.GenerateConsoleCtrlEvent(win32.CTRL_C_EVENT, win32.DWORD(process.pid)) {
		err      := _get_platform_error()
		kill_err := _process_kill(process)
		return kill_err == nil ? nil : err
	}

	return nil
}

_filetime_to_duration :: proc(filetime: win32.FILETIME) -> time.Duration {
	ticks := u64(filetime.dwHighDateTime)<<32 | u64(filetime.dwLowDateTime)
	return time.Duration(ticks * 100)
}

_process_entry_by_pid :: proc(pid: int) -> (entry: win32.PROCESSENTRY32W, err: Error) {
	snap := win32.CreateToolhelp32Snapshot(win32.TH32CS_SNAPPROCESS, 0)
	if snap == win32.INVALID_HANDLE_VALUE {
		err = _get_platform_error()
		return
	}
	defer win32.CloseHandle(snap)

	entry = win32.PROCESSENTRY32W{dwSize = size_of(win32.PROCESSENTRY32W)}
	status := win32.Process32FirstW(snap, &entry)
	for status {
		if u32(pid) == entry.th32ProcessID {
			return
		}
		status = win32.Process32NextW(snap, &entry)
	}
	err = General_Error.Not_Exist
	return
}

// Note(flysand): Not sure which way it's better to get the executable path:
// via toolhelp snapshots or by reading other process' PEB memory. I have
// a slight suspicion that if both exe path and command line are desired,
// it's faster to just read both from PEB, but maybe the toolhelp snapshots
// are just better...?
@(private="package")
_process_exe_by_pid :: proc(pid: int, allocator: runtime.Allocator) -> (exe_path: string, err: Error) {
	snap := win32.CreateToolhelp32Snapshot(
		win32.TH32CS_SNAPMODULE|win32.TH32CS_SNAPMODULE32,
		u32(pid),
	)
	if snap == win32.INVALID_HANDLE_VALUE {
		err =_get_platform_error()
		return
	}
	defer win32.CloseHandle(snap)

	entry := win32.MODULEENTRY32W { dwSize = size_of(win32.MODULEENTRY32W) }
	status := win32.Module32FirstW(snap, &entry)
	if !status {
		err =_get_platform_error()
		return
	}
	return win32_wstring_to_utf8(cstring16(raw_data(entry.szExePath[:])), allocator)
}

_get_process_user :: proc(process_handle: win32.HANDLE, allocator: runtime.Allocator) -> (full_username: string, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	token_handle: win32.HANDLE
	if !win32.OpenProcessToken(process_handle, win32.TOKEN_QUERY, &token_handle) {
		err = _get_platform_error()
		return
	}
	defer win32.CloseHandle(token_handle)
	token_user_size: u32
	if !win32.GetTokenInformation(token_handle, .TokenUser, nil, 0, &token_user_size) {
		// Note(flysand): Make sure the buffer too small error comes out, and not any other error
		err = _get_platform_error()
		if v, ok := is_platform_error(err); !ok || v != i32(win32.ERROR_INSUFFICIENT_BUFFER) {
			return
		}
		err = nil
	}
	token_user := (^win32.TOKEN_USER)(raw_data(make([]u8, token_user_size, temp_allocator) or_return))
	if !win32.GetTokenInformation(token_handle, .TokenUser, token_user, token_user_size, &token_user_size) {
		err = _get_platform_error()
		return
	}

	sid_type: win32.SID_NAME_USE
	username_w: [256]u16
	domain_w:   [256]u16
	username_chrs := u32(256)
	domain_chrs   := u32(256)

	if !win32.LookupAccountSidW(nil, token_user.User.Sid, &username_w[0], &username_chrs, &domain_w[0], &domain_chrs, &sid_type) {
		err = _get_platform_error()
		return
	}
	username := win32_utf16_to_utf8(username_w[:username_chrs], temp_allocator) or_return
	domain   := win32_utf16_to_utf8(domain_w[:domain_chrs], temp_allocator) or_return
	return strings.concatenate({domain, "\\", username}, allocator)
}

_parse_command_line :: proc(cmd_line_w: cstring16, allocator: runtime.Allocator) -> (argv: []string, err: Error) {
	cmd_line := ([^]u16)(cmd_line_w)
	argc, text_len := runtime._windows_split_command_line(cmd_line, nil, nil)

	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	argv_w := make([]cstring16, argc,     temp_allocator) or_return
	text_w := make([]u16,       text_len, temp_allocator) or_return
	runtime._windows_split_command_line(cmd_line, raw_data(argv_w), raw_data(text_w))

	args := make([]string, argc, allocator) or_return
	defer if err != nil {
		for arg in args {
			delete(arg, allocator)
		}
		delete(args, allocator)
	}
	for arg_w, i in argv_w {
		// NOTE(bill): Without `WC_ERR_INVALID_CHARS`, a lone surrogate becomes U+FFFD. `os.args` does the same.
		arg_len := i32(len(arg_w))
		n       := win32.WideCharToMultiByte(win32.CP_UTF8, 0, arg_w, arg_len, nil, 0, nil, nil)
		buf     := make([]byte, n, allocator) or_return
		win32.WideCharToMultiByte(win32.CP_UTF8, 0, arg_w, arg_len, raw_data(buf), n, nil, nil)
		args[i] = string(buf)
	}
	return args, nil
}

_build_command_line :: proc(command: []string, allocator: runtime.Allocator) -> (command_line: string, err: runtime.Allocator_Error) {
	_write_byte_n_times :: #force_inline proc(builder: ^strings.Builder, b: byte, n: int) -> runtime.Allocator_Error {
		for _ in 0 ..< n {
			strings.write_byte(builder, b) or_return
		}
		return nil
	}
	builder := strings.builder_make(allocator) or_return
	defer if err != nil { strings.builder_destroy(&builder) }
	for arg, i in command {
		if i != 0 {
			strings.write_byte(&builder, ' ') or_return
		}
		j := 0
		if arg == "" || strings.contains_any(arg, "()[]{}^=;!'+,`~\" \t") {
			strings.write_byte(&builder, '"') or_return
			for j < len(arg) {
				backslashes := 0
				for j < len(arg) && arg[j] == '\\' {
					backslashes += 1
					j += 1
				}
				if j == len(arg) {
					_write_byte_n_times(&builder, '\\', 2*backslashes) or_return
					break
				} else if arg[j] == '"' {
					_write_byte_n_times(&builder, '\\', 2*backslashes+1) or_return
					strings.write_byte(&builder, arg[j]) or_return
				} else {
					_write_byte_n_times(&builder, '\\', backslashes) or_return
					strings.write_byte(&builder, arg[j]) or_return
				}
				j += 1
			}
			strings.write_byte(&builder, '"') or_return
		} else {
			strings.write_string(&builder, arg) or_return
		}
	}
	return strings.to_string(builder), nil
}

_parse_environment_block :: proc(block: [^]u16, allocator: runtime.Allocator) -> (envs: []string, err: Error) {
	zt_count := 0
	for idx := 0; true; {
		if block[idx] == 0x0000 {
			zt_count += 1
			if block[idx+1] == 0x0000 {
				zt_count += 1
				break
			}
		}
		idx += 1
	}

	// Note(flysand): Each string in the environment block is terminated
	// by a NUL character. In addition, the environment block itself is
	// terminated by a NUL character. So the number of strings in the
	// environment block is the number of NUL character minus the
	// block terminator.
	env_count := zt_count - 1
	list := make([]string, env_count, allocator) or_return
	defer if err != nil {
		for env in list {
			delete(env, allocator)
		}
		delete(list, allocator)
	}

	env_idx := 0
	last_idx := 0
	idx := 0
	for block[idx] != 0x0000 {
		for block[idx] != 0x0000 {
			idx += 1
		}
		env_w := block[last_idx:idx]
		list[env_idx] = win32_utf16_to_utf8(env_w, allocator) or_return
		env_idx += 1
		idx += 1
		last_idx = idx
	}
	return list, nil
}

_build_environment_block :: proc(environment: []string, allocator: runtime.Allocator) -> (block: string, err: runtime.Allocator_Error) {
	builder := strings.builder_make(allocator) or_return
	defer if err != nil { strings.builder_destroy(&builder) }
	loop: #reverse for kv, cur_idx in environment {
		eq_idx := strings.index_byte(kv, '=')
		assert(eq_idx >= 0, "Malformed environment string. Expected '=' to separate keys and values")
		key := kv[:eq_idx]
		for old_kv in environment[cur_idx+1:] {
			old_key := old_kv[:strings.index_byte(old_kv, '=')]
			if key == old_key {
				continue loop
			}
		}
		strings.write_string(&builder, kv) or_return
		strings.write_byte(&builder, 0) or_return
	}
	// Note(flysand): In addition to the NUL-terminator for each string, the
	// environment block itself is NUL-terminated.
	strings.write_byte(&builder, 0) or_return
	return strings.to_string(builder), nil
}
