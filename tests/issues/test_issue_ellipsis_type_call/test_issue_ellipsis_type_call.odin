// Tests that a bare `..` alone in a type position call is rejected rather than left as a
// null argument for the checker to walk off of. A bare `..` next to other arguments is a
// syntax error, tested in test_issue_missing_operand_type.
package test_issue_ellipsis_type_call

Foo :: struct($T: typeid) {
	x: T,
}

S :: struct {
	a: int,
}

bare :: proc() {
	v: Foo(..)
	_ = v
}

conversion_to_struct :: proc() {
	v: S(..)
	_ = v
}

conversion_to_builtin :: proc() {
	v: int(..)
	_ = v
}

result_type :: proc() -> Foo(..) {
	return {}
}
