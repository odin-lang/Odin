package test_issue_8873

main :: proc() {
	x := 1\
	y := 2
	_, _ = x, y
}
