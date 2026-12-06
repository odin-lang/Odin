package test_issue_1202_errors

Foo :: struct {
	x: int,
}

result :: proc() -> (f := &Foo{}) {
	return
}

result_typed :: proc() -> (f: ^Foo = &Foo{x = 1}) {
	return
}

main :: proc() {
	_ = result()
	_ = result_typed()
}
