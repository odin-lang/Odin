// Tests issue #5571 https://github.com/odin-lang/Odin/issues/5571
package test_issues

import "core:testing"
import "lib"

only_here :: proc() {}

@(test)
test_defined_in_imported_package :: proc(t: ^testing.T) {
	lib.public()
	only_here()

	testing.expect(t,  #defined(lib.public))
	testing.expect(t, !#defined(lib.missing))
	testing.expect(t, !#defined(lib.hidden))
	testing.expect(t, !#defined(lib.only_here))
}

@(test)
test_defined_in_nested_selector :: proc(t: ^testing.T) {
	S :: struct {
		q: int,
	}
	x: S
	q: int
	_, _ = x, q

	testing.expect(t,  #defined(lib.Foo))
	testing.expect(t, !#defined(lib.Foo.a))
	testing.expect(t, !#defined(lib.missing.a))
	testing.expect(t, !#defined(x.q.z))
}
