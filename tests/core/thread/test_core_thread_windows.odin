#+build windows
package test_core_thread

import win32 "core:sys/windows"
import "core:testing"
import "core:thread"

@(test)
join_multiple_already_joined_last_error_test :: proc(_t: ^testing.T) {
	t := thread.create(proc(_: ^thread.Thread) {})
	if !testing.expect(_t, t != nil, "thread creation failed") {
		return
	}
	defer thread.destroy(t)

	thread.join(t)

	win32.SetLastError(0)
	thread.join_multiple(t)
	thread.join_multiple(t, t)
	thread.join_multiple()
	testing.expect_value(_t, win32.GetLastError(), win32.DWORD(0))
}
