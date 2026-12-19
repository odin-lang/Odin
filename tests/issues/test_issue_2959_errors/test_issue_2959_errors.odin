package test_issue_2959_errors

sample_proc :: proc(x: bool, y: string, items: ..string) {}

main :: proc() {
	va := []string{"a"}
	sample_proc(false, ..va)
}
