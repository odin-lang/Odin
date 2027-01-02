#+private
#+build linux, darwin, netbsd, openbsd, freebsd
package terminal

import "base:runtime"
import "core:os"
import "core:sync"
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
	@(private="file", rodata)
	_TERMINATION_SIGNALS := [?]posix.Signal{.SIGINT, .SIGTERM, .SIGHUP}
	@(private="file")
	_termination_mutex: sync.Mutex
	@(private="file")
	_termination_in_flight: i32
	@(private="file")
	_old_actions: [len(_TERMINATION_SIGNALS)]posix.sigaction_t
	@(private="file")
	_installed: [len(_TERMINATION_SIGNALS)]bool
}

_set_termination_handler :: proc(handler: Termination_Handler, user_data: rawptr) -> bool {
	when ODIN_NO_CRT {
		_ :: posix
		_ :: sync

		return false
	} else {
		_default_sigaction :: proc "contextless" () -> (dfl: posix.sigaction_t) {
			dfl.sa_handler = auto_cast posix.SIG_DFL
			posix.sigemptyset(&dfl.sa_mask)
			return
		}

		_restore_and_wait :: proc "contextless" (count: int) {
			// Restore saved actions first so no new invocations of `_handler` can start,
			// then clear `_termination_handler` and wait for any in-flight callback to finish.
			for i in 0 ..< count {
				if _installed[i] {
					posix.sigaction(_TERMINATION_SIGNALS[i], &_old_actions[i], nil)
					_old_actions[i] = {}
					_installed[i]   = false
				}
			}
			sync.atomic_store_explicit(&_termination_handler, nil, .Seq_Cst)
			for sync.atomic_load_explicit(&_termination_in_flight, .Seq_Cst) > 0 {
				sync.cpu_relax()
			}
		}

		sync.mutex_lock(&_termination_mutex)
		defer sync.mutex_unlock(&_termination_mutex)

		if handler == nil {
			if sync.atomic_load_explicit(&_termination_handler, .Relaxed) != nil {
				// Clear the handler pointer (leaving user_data intact until overwritten on the next
				// registration), restore saved actions, and wait for any in-flight signal callback.
				_restore_and_wait(len(_TERMINATION_SIGNALS))
			}

			return true
		}

		if sync.atomic_load_explicit(&_termination_handler, .Relaxed) != nil {
			return false
		}

		sync.atomic_store_explicit(&_termination_handler_user_data, user_data, .Relaxed)
		sync.atomic_store_explicit(&_termination_handler, handler, .Seq_Cst)

		sa: posix.sigaction_t
		sa.sa_handler = _handler
		sa.sa_flags   = {.RESTART}
		posix.sigemptyset(&sa.sa_mask)
		for sig in _TERMINATION_SIGNALS {
			posix.sigaddset(&sa.sa_mask, sig)
		}

		for sig, i in _TERMINATION_SIGNALS {
			old: posix.sigaction_t
			if posix.sigaction(sig, nil, &old) != .OK {
				_restore_and_wait(i)
				return false
			}
			// Preserve inherited SIG_IGN (e.g. backgrounded jobs / nohup).
			if old.sa_handler == auto_cast posix.SIG_IGN {
				continue
			}
			if posix.sigaction(sig, &sa, &old) != .OK {
				_restore_and_wait(i)
				return false
			}
			_old_actions[i] = old
			_installed[i]   = true
		}

		return true

		_handler :: proc "c" (sig: posix.Signal) {
			sync.atomic_add_explicit(&_termination_in_flight, 1, .Seq_Cst)
			h := sync.atomic_load_explicit(&_termination_handler, .Seq_Cst)
			if h != nil {
				if h(sync.atomic_load_explicit(&_termination_handler_user_data, .Relaxed)) {
					sync.atomic_sub_explicit(&_termination_in_flight, 1, .Release)
					return
				}
				dfl := _default_sigaction()
				posix.sigaction(sig, &dfl, nil)
			}
			sync.atomic_sub_explicit(&_termination_in_flight, 1, .Release)
			posix.raise(sig)
		}
	}
}

_get_terminal_size :: proc "contextless" () -> (width, height: int, ok: bool) {
	ws: posix.winsize

	if posix.ioctl(posix.STDOUT_FILENO, posix.TIOCGWINSZ, &ws) == 0 {
		width = int(ws.col)
		height = int(ws.row)
		ok = width > 0 && height > 0
	}

	return width, height, ok
}
