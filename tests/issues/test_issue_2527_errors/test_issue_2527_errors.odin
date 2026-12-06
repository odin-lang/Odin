package test_issue_2527_errors

Two :: struct {
	data: int,
}

misfit :: proc($T: typeid, value: T = T{data = 1}) -> T {
	return value
}

main :: proc() {
	_ = misfit(Two)
	_ = misfit(int)
}
