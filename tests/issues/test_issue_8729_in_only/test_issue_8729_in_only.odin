package test_issue_8729_in_only

main :: proc() {
	m: map[int]int
	k := 3
	assert(k not_in m)
	assert(!(k in m))
}
