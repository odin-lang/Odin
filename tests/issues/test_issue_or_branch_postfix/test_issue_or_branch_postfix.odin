// Tests that a postfix operator applied to an unparenthesized `or_break` or `or_continue` is
// reported, like it is for `or_return`, rather than crashing while printing the error.
// Each error must also carry its "Syntax Error:" label when the output is not a terminal.
package test_issue_or_branch_postfix

f :: proc() -> (int, bool) {
	return 1, true
}

Pair :: struct {
	x: int,
}

g :: proc() -> (Pair, bool) {
	return {}, true
}

h :: proc() -> (proc(int) -> int, bool) {
	return nil, false
}

selector :: proc() {
	for {
		a := g() or_continue .x // Error
		b := g() or_break .x    // Error
		_, _ = a, b
	}
}

or_return_selector :: proc() -> bool {
	a := g() or_return .x // Error
	_ = a
	return true
}

labelled_call :: proc() {
	outer: for {
		x := 1
		x = h() or_continue outer (2) // Error
		x = h() or_break outer (2)    // Error
		_ = x
	}
}

valid :: proc() {
	outer: for {
		x := 1
		x = f() or_continue outer
		x = f() or_break outer
		x = f() or_continue
		x = (g() or_break).x
		_ = x
	}
}
