#+private
#+build linux, darwin, netbsd, openbsd, freebsd
package terminal

import "base:runtime"
import "core:os"
import "core:sys/posix"

_is_terminal :: proc "contextless" (f: ^os.File) -> bool {
	return os.is_tty(f)
}

_init_terminal :: proc "contextless" () {
	context = runtime.default_context()
	color_depth = get_environment_color()
	is_dumb     = get_is_dumb()
}

_fini_terminal :: proc "contextless" () { }

@(private="file")
_termination_handler: Termination_Handler
@(private="file")
_termination_handler_user_data: rawptr
when !ODIN_NO_CRT {
	@(private="file")
	_old_sigint: posix.sigaction_t
	@(private="file")
	_old_sigterm: posix.sigaction_t
}

_set_termination_handler :: proc(handler: Termination_Handler, user_data: rawptr) -> bool {
	when ODIN_NO_CRT {
		_ :: posix

		return false
	} else {
		_default_sigaction :: proc "contextless" () -> (dfl: posix.sigaction_t) {
			dfl.sa_handler = auto_cast posix.SIG_DFL
			posix.sigemptyset(&dfl.sa_mask)
			return
		}

		if handler == nil {
			if _termination_handler != nil {
				posix.sigaction(.SIGINT,  &_old_sigint,  nil)
				posix.sigaction(.SIGTERM, &_old_sigterm, nil)
				_old_sigint  = {}
				_old_sigterm = {}
			}

			_termination_handler = nil
			_termination_handler_user_data = nil
			return true
		}

		if _termination_handler != nil {
			return false
		}

		_termination_handler_user_data = user_data
		_termination_handler           = handler

		sa: posix.sigaction_t
		sa.sa_handler = _handler
		sa.sa_flags   = {.RESTART}
		posix.sigemptyset(&sa.sa_mask)

		old_int: posix.sigaction_t
		if posix.sigaction(.SIGINT, &sa, &old_int) != .OK {
			_termination_handler = nil
			_termination_handler_user_data = nil
			return false
		}

		old_term: posix.sigaction_t
		if posix.sigaction(.SIGTERM, &sa, &old_term) != .OK {
			posix.sigaction(.SIGINT, &old_int, nil)
			_termination_handler = nil
			_termination_handler_user_data = nil
			return false
		}

		_old_sigint  = old_int
		_old_sigterm = old_term

		return true

		_handler :: proc "c" (sig: posix.Signal) {
			h := _termination_handler
			if h == nil || !h(_termination_handler_user_data) {
				dfl := _default_sigaction()
				posix.sigaction(sig, &dfl, nil)
				posix.raise(sig)
			}
		}
	}
}
