package test_issue_8798

@(disabled=true)
log_text :: proc(text: string) {
	panic("a disabled procedure was called")
}

text_of :: proc() -> string {
	panic("the argument of a disabled call was evaluated")
}

main :: proc() {
	items: [dynamic]int
	defer delete(items)
	append(&items, 1, 2, 3)

	sum := 0
	for x in items {
		log_text("a")
		sum += x
	}
	assert(sum == 6)

	for x in items {
		log_text(text_of())
		sum += x
	}
	assert(sum == 12)
}
