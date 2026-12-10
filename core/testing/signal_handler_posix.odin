#+build linux, darwin, netbsd, openbsd, freebsd
#+private
package testing

import "core:c/libc"
import "core:sys/posix"

__setup_signal_handler :: proc() {
	libc.signal(posix.SIGTRAP, stop_test_callback)
}

_test_thread_ignore_cancel :: proc "contextless" () {
	posix.pthread_setcancelstate(.DISABLE, nil)
}

_test_thread_park :: proc "contextless" () -> ! {
	for {
		posix.pause()
	}
}
