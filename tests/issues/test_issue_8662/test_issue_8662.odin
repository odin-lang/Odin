// Tests issue #8662 https://github.com/odin-lang/Odin/issues/8662
#+build amd64, arm64
package test_issue

// A "naked" procedure has no prologue or epilogue, so its `ret` must stay in its
// own body. If it is inlined, the `ret` returns from the caller instead.

stub :: proc "naked" () {
	when ODIN_ARCH == .arm64 {
		asm() -> ! [#preserve %x30] { ret }()
	} else {
		asm() -> ! { ret }()
	}
}

forced_stub :: #force_inline proc "naked" () {
	when ODIN_ARCH == .arm64 {
		asm() -> ! [#preserve %x30] { ret }()
	} else {
		asm() -> ! { ret }()
	}
}

calls: int

call_stub :: #force_no_inline proc() {
	stub()
	calls += 1
}

call_forced_stub :: #force_no_inline proc() {
	forced_stub()
	calls += 1
}

call_stub_value :: #force_no_inline proc() {
	p := stub
	p()
	calls += 1
}

main :: proc() {
	call_stub()
	call_forced_stub()
	call_stub_value()
	assert(calls == 3)
}
