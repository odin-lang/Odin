#+build linux, darwin, netbsd, openbsd, freebsd
#+private
package testing

import "core:c/libc"
import "core:sys/posix"

__setup_signal_handler :: proc() {
	libc.signal(posix.SIGTRAP, stop_test_callback)
}

_test_thread_ignore_cancel :: proc "contextless" () {
	// Weakly linked so it is nil when not linked in (Termux).
	if posix.pthread_setcancelstate != nil {
		posix.pthread_setcancelstate(.DISABLE, nil)
	}
}

_test_thread_park :: proc "contextless" () -> ! {
	for {
		posix.pause()
	}
}
