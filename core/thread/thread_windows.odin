#+build windows
#+private
package thread

import "base:runtime"
import "core:sync"
import win32 "core:sys/windows"
import "core:unicode/utf16"

_IS_SUPPORTED :: true

//NOTE(peperronii): this is the system limit for windows api call, not specific to thread description
_THREAD_DESCRIPTION_LENGTH :: 32_767

Thread_Os_Specific :: struct {
	win32_thread:    win32.HANDLE,
	win32_thread_id: win32.DWORD,
	mutex:           sync.Mutex,
}

_thread_priority_map := [Thread_Priority]i32{
	.Normal = 0,
	.Low = -2,
	.High = +2,
}

_create :: proc(procedure: Thread_Proc, priority: Thread_Priority, name: Maybe(string)) -> ^Thread {
	win32_thread_id: win32.DWORD

	__windows_thread_entry_proc :: proc "system" (t_: rawptr) -> win32.DWORD {
		t := (^Thread)(t_)

		{
			init_context := t.init_context

			// NOTE(tetra, 2023-05-31): Must do this AFTER thread.start() is called, so that the user can set the init_context, etc!
			// Here on Windows, the thread is created in a suspended state, and so we can select the context anywhere before the call
			// to t.procedure().
			context = _select_context_for_thread(init_context)
			defer {
				_maybe_destroy_default_temp_allocator(init_context)
				runtime.run_thread_local_cleaners()
			}

			_set_name(t)

			t.procedure(t)
		}

		sync.atomic_or(&t.flags, {.Done})

		if .Self_Cleanup in sync.atomic_load(&t.flags) {
			win32.CloseHandle(t.win32_thread)
			t.win32_thread = win32.INVALID_HANDLE
			// NOTE(ftphikari): It doesn't matter which context 'free' received, right?
			context = {}
			free(t, t.creation_allocator)
		}

		return 0
	}


	thread := new(Thread)
	if thread == nil {
		return nil
	}
	thread.creation_allocator = context.allocator

	win32_thread := win32.CreateThread(nil, 0, __windows_thread_entry_proc, thread, win32.CREATE_SUSPENDED, &win32_thread_id)
	if win32_thread == nil {
		free(thread, thread.creation_allocator)
		return nil
	}
	thread.procedure       = procedure
	thread.win32_thread    = win32_thread
	thread.win32_thread_id = win32_thread_id
	thread.id              = int(win32_thread_id)
	thread.name            = name

	ok := win32.SetThreadPriority(win32_thread, _thread_priority_map[priority])
	assert(ok == true)

	return thread
}

_prepare_start_unlocked :: proc(t: ^Thread) -> win32.HANDLE {
	if .Joined in sync.atomic_load(&t.flags) || t.win32_thread == win32.INVALID_HANDLE {
		return win32.INVALID_HANDLE
	}
	if .Started not_in sync.atomic_or(&t.flags, {.Started}) {
		return t.win32_thread
	}
	return win32.INVALID_HANDLE
}

_start :: proc(t: ^Thread) {
	if .Started in sync.atomic_load(&t.flags) {
		return
	}
	sync.mutex_lock(&t.mutex)
	handle := _prepare_start_unlocked(t)
	sync.mutex_unlock(&t.mutex)
	if handle != win32.INVALID_HANDLE {
		win32.ResumeThread(handle)
	}
}

_is_done :: proc(t: ^Thread) -> bool {
	// NOTE(tetra, 2019-10-31): Apparently using wait_for_single_object and
	// checking if it didn't time out immediately, is not good enough,
	// so we do it this way instead.
	return .Done in sync.atomic_load(&t.flags)
}

_join :: proc(t: ^Thread) {
	if t.win32_thread_id == win32.GetCurrentThreadId() {
		return
	}

	sync.guard(&t.mutex)

	if .Joined in sync.atomic_load(&t.flags) || t.win32_thread == win32.INVALID_HANDLE {
		return
	}

	if handle := _prepare_start_unlocked(t); handle != win32.INVALID_HANDLE {
		win32.ResumeThread(handle)
	}

	win32.WaitForSingleObject(t.win32_thread, win32.INFINITE)
	win32.CloseHandle(t.win32_thread)
	t.win32_thread = win32.INVALID_HANDLE

	sync.atomic_or(&t.flags, {.Joined})
}

_join_multiple :: proc(threads: ..^Thread) {
	self_id := win32.GetCurrentThreadId()
	for t in threads {
		if t.win32_thread_id != self_id && .Joined not_in sync.atomic_load(&t.flags) {
			_start(t)
		}
	}
	for t in threads {
		_join(t)
	}
}

_destroy :: proc(thread: ^Thread) {
	if thread == nil {
		return
	}
	_join(thread)
	free(thread, thread.creation_allocator)
}

_terminate :: proc(thread: ^Thread, exit_code: int) {
	win32.TerminateThread(thread.win32_thread, u32(exit_code))
}

_yield :: proc() {
	win32.SwitchToThread()
}

_get_name :: proc(thread: ^Thread, allocator: runtime.Allocator, loc: runtime.Source_Code_Location) -> (name: string, err: runtime.Allocator_Error) {
	t_handle: win32.HANDLE
	if thread == nil {
		t_handle = win32.GetCurrentThread()
	} else {
		t_handle = thread.win32_thread
	}
	
	buf: win32.PWSTR

	hr := win32.GetThreadDescription(t_handle, &buf)

	if win32.SUCCEEDED(hr) {
		defer win32.LocalFree(rawptr(buf))
		name, err = win32.wstring_to_utf8(buf, -1, allocator)
	}
	return
}

_set_name :: proc(thread: ^Thread) {
	name, ok := thread.name.?
	if !ok {
		return
	}

	t_handle := thread.win32_thread

	// _THREAD_DESCRIPTION_LENGTH includes terminating null
	buflen := min(len(name) + 1, _THREAD_DESCRIPTION_LENGTH)
	stack_buf: [256]u16
	buf: []u16
	if buflen <= len(stack_buf) {
		buf = stack_buf[:buflen]
	} else {
		alloc_err: runtime.Allocator_Error
		buf, alloc_err = make([]u16, buflen)
		if alloc_err != nil {
			return
		}
	}
	defer if buflen > len(stack_buf) {
		delete(buf)
	}
	utf16.encode_string(buf[:len(buf) - 1], name)
	win32.SetThreadDescription(t_handle, cstring16(raw_data(buf[:])))
}

