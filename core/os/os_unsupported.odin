#+build js, freestanding, orca
#+private
package os

import "base:runtime"
import "core:io"
import "core:time"

_Path_Separator        :: '/'
_Path_Separator_String :: "/"
_Path_List_Separator   :: ':'

_Platform_Error :: enum i32 {}

File_Impl :: struct {
	file: File,
}

Read_Directory_Iterator_Impl :: struct {
	fullpath: [dynamic]byte,
	buf:      []byte,
	off:      int,
}

when ODIN_OS == .Orca {
	_heap_allocator_proc :: runtime.heap_allocator_proc
} else when ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32 {
	_heap_allocator_proc :: runtime.wasm_allocator_proc
} else {
	_heap_allocator_proc :: runtime.nil_allocator_proc
}

_error_string :: proc(errno: i32) -> string {
	return "<unknown platform error>"
}

_get_platform_error :: proc(errno: _Platform_Error) -> Error {
	return Platform_Error(errno)
}

_is_path_separator :: proc(c: byte) -> (ok: bool) {
	return c == _Path_Separator
}

_open :: proc(name: string, flags: File_Flags, perm: Permissions) -> (f: ^File, err: Error) {
	return nil, .Unsupported
}

_new_file :: proc(handle: uintptr, name: string, allocator: runtime.Allocator) -> (f: ^File, err: Error) {
	return nil, .Unsupported
}

_clone :: proc(f: ^File) -> (clone: ^File, err: Error) {
	return nil, .Unsupported
}

_close :: proc(f: ^File_Impl) -> (err: Error) {
	return .Unsupported
}

_fd :: proc(f: ^File) -> uintptr {
	return 0
}

_is_tty :: proc "contextless" (f: ^File) -> bool {
	return false
}

_name :: proc(f: ^File) -> string {
	return ""
}

_sync :: proc(f: ^File) -> Error {
	return .Unsupported
}

_truncate :: proc(f: ^File, size: i64) -> Error {
	return .Unsupported
}

_remove :: proc(name: string) -> Error {
	return .Unsupported
}

_rename :: proc(old_path, new_path: string) -> Error {
	return .Unsupported
}

_link :: proc(old_name, new_name: string) -> Error {
	return .Unsupported
}

_symlink :: proc(old_name, new_name: string) -> Error {
	return .Unsupported
}

_read_link :: proc(name: string, allocator: runtime.Allocator) -> (s: string, err: Error) {
	return "", .Unsupported
}

_chdir :: proc(name: string) -> Error {
	return .Unsupported
}

_fchdir :: proc(f: ^File) -> Error {
	return .Unsupported
}

_fchmod :: proc(f: ^File, mode: Permissions) -> Error {
	return .Unsupported
}

_chmod :: proc(name: string, mode: Permissions) -> Error {
	return .Unsupported
}

_fchown :: proc(f: ^File, uid, gid: int) -> Error {
	return .Unsupported
}

_chown :: proc(name: string, uid, gid: int) -> Error {
	return .Unsupported
}

_lchown :: proc(name: string, uid, gid: int) -> Error {
	return .Unsupported
}

_chtimes :: proc(name: string, atime, mtime: time.Time) -> Error {
	return .Unsupported
}

_fchtimes :: proc(f: ^File, atime, mtime: time.Time) -> Error {
	return .Unsupported
}

_exists :: proc(path: string) -> bool {
	return false
}

_file_stream_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	return 0, .Unsupported
}

_fstat :: proc(f: ^File, allocator: runtime.Allocator) -> (fi: File_Info, err: Error) {
	return {}, .Unsupported
}

_stat :: proc(name: string, allocator: runtime.Allocator) -> (fi: File_Info, err: Error) {
	return {}, .Unsupported
}

_lstat :: proc(name: string, allocator: runtime.Allocator) -> (fi: File_Info, err: Error) {
	return {}, .Unsupported
}

_same_file :: proc(fi1, fi2: File_Info) -> bool {
	return fi1.fullpath == fi2.fullpath
}

_is_reserved_name :: proc(path: string) -> bool {
	return false
}

@(require_results)
_read_directory_iterator :: proc(it: ^Read_Directory_Iterator) -> (fi: File_Info, index: int, ok: bool) {
	return {}, -1, false
}

_read_directory_iterator_init :: proc(it: ^Read_Directory_Iterator, f: ^File) {
}

_read_directory_iterator_destroy :: proc(it: ^Read_Directory_Iterator) {
}

_mkdir :: proc(name: string, perm: Permissions) -> (err: Error) {
	return .Unsupported
}

_mkdir_all :: proc(path: string, perm: Permissions) -> (err: Error) {
	return .Unsupported
}

_remove_all :: proc(path: string) -> (err: Error) {
	return .Unsupported
}

_get_working_directory :: proc(allocator: runtime.Allocator) -> (dir: string, err: Error) {
	return "", .Unsupported
}

_set_working_directory :: proc(dir: string) -> (err: Error) {
	return .Unsupported
}

_get_executable_path :: proc(allocator: runtime.Allocator) -> (path: string, err: Error) {
	return "", .Unsupported
}

_get_absolute_path :: proc(path: string, allocator: runtime.Allocator) -> (absolute_path: string, err: Error) {
	return "", .Unsupported
}

_temp_dir :: proc(allocator: runtime.Allocator) -> (string, runtime.Allocator_Error) {
	return "", .Mode_Not_Implemented
}

_pipe :: proc() -> (r, w: ^File, err: Error) {
	err = .Unsupported
	return
}

@(require_results)
_pipe_has_data :: proc(r: ^File) -> (ok: bool, err: Error) {
	err = .Unsupported
	return
}

build_env :: proc() -> (err: Error) {
	return
}

@(require_results)
_lookup_env_alloc :: proc(key: string, allocator: runtime.Allocator) -> (value: string, found: bool) {
	return
}

_lookup_env_buf :: proc(buf: []u8, key: string) -> (value: string, error: Error) {
	return "", .Unsupported
}

_lookup_env :: proc{_lookup_env_alloc, _lookup_env_buf}

@(require_results)
_set_env :: proc(key, value: string) -> (err: Error) {
	return .Unsupported
}

@(require_results)
_unset_env :: proc(key: string) -> bool {
	return false
}

_clear_env :: proc() {
}

@(require_results)
_environ :: proc(allocator: runtime.Allocator) -> (environ: []string, err: Error) {
	return {}, .Unsupported
}

_exit :: proc "contextless" (code: int) -> ! {
	runtime.panic_contextless("exit")
}

_get_uid :: proc() -> int {
	return 0
}

_get_euid :: proc() -> int {
	return 0
}

_get_gid :: proc() -> int {
	return 0
}

_get_egid :: proc() -> int {
	return 0
}

_get_pid :: proc() -> int {
	return 0
}

_get_ppid :: proc() -> int {
	return 0
}

_get_current_thread_id :: proc "contextless" () -> int {
	return 0
}

_get_processor_core_count :: proc() -> int {
	return 1
}

_process_info_by_handle :: proc(process: Process, selection: Process_Info_Fields, allocator: runtime.Allocator) -> (info: Process_Info, err: Error) {
	err = .Unsupported
	return
}

_current_process_info :: proc(selection: Process_Info_Fields, allocator: runtime.Allocator) -> (info: Process_Info, err: Error) {
	err = .Unsupported
	return
}

_process_start :: proc(desc: Process_Desc) -> (process: Process, err: Error) {
	err = .Unsupported
	return
}

_process_wait :: proc(process: Process, timeout: time.Duration) -> (process_state: Process_State, err: Error) {
	err = .Unsupported
	return
}

_process_kill :: proc(process: Process) -> (err: Error) {
	return .Unsupported
}

_process_terminate :: proc(process: Process) -> (err: Error) {
	return .Unsupported
}

_process_info_by_pid :: proc(pid: int, selection: Process_Info_Fields, allocator: runtime.Allocator) -> (info: Process_Info, err: Error) {
	err = .Unsupported
	return
}

_process_list :: proc(allocator: runtime.Allocator) -> (list: []int, err: Error) {
	err = .Unsupported
	return
}

_process_open :: proc(pid: int, flags: Process_Open_Flags) -> (process: Process, err: Error) {
	process.pid = pid
	err = .Unsupported
	return
}

_process_handle_still_valid :: proc(p: Process) -> Error {
	return .Unsupported
}

_process_state_update_times :: proc(p: Process, state: ^Process_State) {
}

@(private="package")
_process_pipes_wait_data :: proc(stdout, stderr: ^^File) -> (bool, bool, Error) {
	return false, false, .Unsupported
}

_open_at :: proc(dir: ^File, path: string, flags: File_Flags, perm: Permissions) -> (^File, Error) {
	return nil, .Unsupported
}

_stat_at :: proc(dir: ^File, path: string, follow: bool, allocator: runtime.Allocator) -> (File_Info, Error) {
	return {}, .Unsupported
}

_mkdir_at :: proc(dir: ^File, path: string, perm: Permissions) -> Error {
	return .Unsupported
}

_remove_at :: proc(dir: ^File, path: string) -> Error {
	return .Unsupported
}

_rename_at :: proc(old_dir: ^File, old_path: string, new_dir: ^File, new_path: string) -> Error {
	return .Unsupported
}

_get_absolute_path_at :: proc(dir: ^File, path: string, allocator: runtime.Allocator) -> (string, Error) {
	return "", .Unsupported
}
