// Tests issue #5307 https://github.com/odin-lang/Odin/issues/5307
package test_issue_5307_errors

result :: proc(n: int) -> (x: int) {
	defer if n < 0 {
		x = -1
	} else if n > 0 {
		x = 1
	} else {
		x = 0
	}
	return
}

main :: proc() {
	_ = result(1)
}
