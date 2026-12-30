// Tests issue #8808 https://github.com/odin-lang/Odin/issues/8808
// The library below does not exist, so this only links if foreign entities referenced solely from unreachable code
// do not cause their foreign import to be passed to the linker.
package test_issue_8808

foreign import missing "system:odin_test_issue_8808_missing"

foreign missing {
	issue_8808_missing_proc :: proc "c" () -> i32 ---
	issue_8808_missing_var: i32
}

main :: proc() {
	if true {
		return
	}
	x := issue_8808_missing_proc()
	p := issue_8808_missing_proc
	x += p()
	x += issue_8808_missing_var
	assert(x == 0)
}
