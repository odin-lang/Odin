package test_issue_2595_errors

Pair :: struct($T: typeid = typeid_of(int)) {
	a: [2]T,
}

Either :: union($T: typeid = int) {
	T,
	bool,
}

main :: proc() {
	p: Pair(uint)
	e: Either(f32)
	_, _ = p, e
}
