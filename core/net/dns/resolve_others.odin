#+vet explicit-allocators
#+build !js
#+build !windows
#+build !darwin
#+build !linux
#+build !freebsd
#+build !openbsd
#+build !netbsd
package dns

import "base:runtime"

_OS_Config :: struct {}

_os_config_destroy :: proc(_: ^_OS_Config, _: runtime.Allocator) {}

_Resolve_State :: _Wire_Resolve

_resolve_cancel :: proc(inf: ^_In_Flight) {
	if inf.pending > 0 {
		_wire_resolve_cancel(inf)
	}
}

_resolve_start :: proc(inf: ^_In_Flight) {
	c := inf.client
	timeout := _effective_timeout(c)
	if len(c.opts.nameservers) > 0 {
		_wire_resolve_start(inf, c.opts.nameservers, timeout)
		return
	}
	// Synchronous completion: `_in_start` in `start()` defers `q.cb` to next_tick if non-nil.
	_on_resolve_done(inf, {}, Lookup_Error.Invalid_Config)
}
