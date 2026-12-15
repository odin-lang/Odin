#+private
#+build uefi, freestanding
#+build !wasm32
#+build !wasm64p32
package sync

_current_thread_id :: proc "contextless" () -> int {
	return 0
}
