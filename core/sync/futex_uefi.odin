#+private
package sync

import "core:time"

_futex_wait :: proc "contextless" (f: ^Futex, expected: u32) -> bool {
	if atomic_load_explicit((^u32)(f), .Acquire) != expected {
		return true
	}
	panic_contextless("core:sync: a blocking wait on UEFI has no other thread to wake it")
}

_futex_wait_with_timeout :: proc "contextless" (f: ^Futex, expected: u32, duration: time.Duration) -> bool {
	if atomic_load_explicit((^u32)(f), .Acquire) != expected {
		return true
	}
	time.sleep(duration)
	return atomic_load_explicit((^u32)(f), .Acquire) != expected
}

_futex_signal :: proc "contextless" (f: ^Futex) {
}

_futex_broadcast :: proc "contextless" (f: ^Futex) {
}
