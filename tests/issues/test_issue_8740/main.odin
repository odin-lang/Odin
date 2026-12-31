// A procedure literal passed to a `$` parameter is generated in the module of the procedure it is passed to, which may come
// before its own. With a module per file, `a.odin` and `b.odin` pass literals to each other, so one of them always does.
package test_issue_8740

main :: proc() {
	assert(declared_outside_a(3) == -6)
	assert(declared_outside_b(3) == -6)
	assert(declared_inside_a(3) == -6)
	assert(declared_inside_b(3) == -6)
	assert(polymorphic_a(3) == -6)
	assert(polymorphic_b(3) == -6)
}
