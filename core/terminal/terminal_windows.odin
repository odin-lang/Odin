#+private
package terminal

import "base:runtime"
import "core:os"
import "core:sys/windows"

_is_terminal :: proc "contextless" (f: ^os.File) -> bool {
	return os.is_tty(f)
}

old_modes: [2]struct{
	handle: windows.DWORD,
	mode: windows.DWORD,
} = {
	{windows.STD_OUTPUT_HANDLE, 0},
	{windows.STD_ERROR_HANDLE, 0},
}

_get_terminal_size :: proc "contextless" () -> (width, height: int, ok: bool) {
	stdout := windows.GetStdHandle(windows.STD_OUTPUT_HANDLE)
	if stdout == windows.INVALID_HANDLE_VALUE {
		return 0, 0, false
	}

	csbi: windows.CONSOLE_SCREEN_BUFFER_INFO
	if windows.GetConsoleScreenBufferInfo(stdout, &csbi) {
		width = int(csbi.srWindow.Right - csbi.srWindow.Left + 1)
		height = int(csbi.srWindow.Bottom - csbi.srWindow.Top + 1)
		ok = width > 0 && height > 0
	}

	return width, height, ok
}

_init_terminal :: proc "contextless" () {
	context = runtime.default_context()

	vtp_enabled: bool

	for &v in old_modes {
		handle := windows.GetStdHandle(v.handle)
		if handle == windows.INVALID_HANDLE || handle == nil {
			return
		}
		if windows.GetConsoleMode(handle, &v.mode) {
			windows.SetConsoleMode(handle, v.mode | windows.ENABLE_PROCESSED_OUTPUT | windows.ENABLE_VIRTUAL_TERMINAL_PROCESSING)

			new_mode: windows.DWORD
			windows.GetConsoleMode(handle, &new_mode)

			if new_mode & (windows.ENABLE_PROCESSED_OUTPUT | windows.ENABLE_VIRTUAL_TERMINAL_PROCESSING) != 0 {
				vtp_enabled = true
			}
		}
	}

	if vtp_enabled {
		// This color depth is available on Windows 10 since build 10586.
		color_depth = .Four_Bit
	} else {
		// The user may be on a non-default terminal emulator.
		color_depth = get_environment_color()
	}

	is_dumb = get_is_dumb()
}

_fini_terminal :: proc "contextless" () {
	for v in old_modes {
		handle := windows.GetStdHandle(v.handle)
		if handle == windows.INVALID_HANDLE || handle == nil {
			return
		}
		
		windows.SetConsoleMode(handle, v.mode)
	}
}

@(private="file")
_termination_reg_lock: windows.SRWLOCK
@(private="file")
_termination_lock: windows.SRWLOCK
@(private="file")
_termination_registered: bool
@(private="file")
_termination_handler: Termination_Handler
@(private="file")
_termination_handler_user_data: rawptr

_set_termination_handler :: proc(handler: Termination_Handler, user_data: rawptr) -> bool {
	if handler == nil {
		// Only clear the callback under _termination_lock without calling
		// SetConsoleCtrlHandler(..., FALSE): Windows' CtrlRoutine holds the internal console lock
		// across _handler (including while sleeping on CTRL_CLOSE/LOGOFF/SHUTDOWN), so calling
		// SetConsoleCtrlHandler during teardown would deadlock.
		windows.AcquireSRWLockExclusive(&_termination_lock)
		_termination_handler = nil
		_termination_handler_user_data = nil
		windows.ReleaseSRWLockExclusive(&_termination_lock)
		return true
	}

	windows.AcquireSRWLockExclusive(&_termination_reg_lock)
	defer windows.ReleaseSRWLockExclusive(&_termination_reg_lock)

	windows.AcquireSRWLockExclusive(&_termination_lock)
	already_set := _termination_handler != nil
	windows.ReleaseSRWLockExclusive(&_termination_lock)
	if already_set {
		return false
	}

	if !_termination_registered {
		if !bool(windows.SetConsoleCtrlHandler(_handler, windows.TRUE)) {
			return false
		}
		_termination_registered = true
	}

	windows.AcquireSRWLockExclusive(&_termination_lock)
	_termination_handler = handler
	_termination_handler_user_data = user_data
	windows.ReleaseSRWLockExclusive(&_termination_lock)
	return true

	_handler :: proc "system" (ctrl_type: windows.DWORD) -> windows.BOOL {
		windows.AcquireSRWLockExclusive(&_termination_lock)
		handled := _termination_handler != nil && _termination_handler(_termination_handler_user_data)
		windows.ReleaseSRWLockExclusive(&_termination_lock)

		if handled {
			switch ctrl_type {
			case windows.CTRL_CLOSE_EVENT, windows.CTRL_LOGOFF_EVENT, windows.CTRL_SHUTDOWN_EVENT:
				// Windows terminates the process as soon as this handler returns; sleep so the
				// main thread gets Windows' grace period to exit cleanly.
				windows.Sleep(windows.INFINITE)
			}
		}

		return windows.BOOL(handled)
	}
}
