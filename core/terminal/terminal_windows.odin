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
_termination_handler: Termination_Handler
@(private="file")
_termination_handler_user_data: rawptr

_set_termination_handler :: proc(handler: Termination_Handler, user_data: rawptr) -> bool {
	if handler == nil {
		if _termination_handler != nil {
			_ = windows.SetConsoleCtrlHandler(_handler, windows.FALSE)
		}

		_termination_handler = nil
		_termination_handler_user_data = nil
		return true
	}

	if _termination_handler != nil {
		return false
	}

	ok := bool(windows.SetConsoleCtrlHandler(_handler, windows.TRUE))
	if ok {
		_termination_handler = handler
		_termination_handler_user_data = user_data
	}

	return ok

	_handler :: proc "system" (_: windows.DWORD) -> windows.BOOL {
		assert_contextless(_termination_handler != nil)
		return windows.BOOL(_termination_handler(_termination_handler_user_data))
	}
}
