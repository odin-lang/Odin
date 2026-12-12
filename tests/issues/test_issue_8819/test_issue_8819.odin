// Tests issue #8819 https://github.com/odin-lang/Odin/issues/8819
// A defer that runs on a path out of the scope is reachable, even when the
// scope also ends in a diverging call.
package test_issue_8819

import "core:fmt"

maybe :: proc() -> (int, bool) { return 1, true }
next_i :: proc(i: int) -> (int, bool) { return i + 1, i < 2 }
take :: proc(x: int) {}
dummy :: proc() {}

Pair :: struct {
	x: int,
}

main :: proc() {
	_, _ = or_return_runs_defer()
	_, _ = or_return_in_literal()
	or_continue_nested()
	defer fmt.println("hellope")
	if true do return
	unreachable()
}

or_return_runs_defer :: proc() -> (n: int, ok: bool) {
	defer dummy()
	n = maybe() or_return
	unreachable()
}

or_return_in_literal :: proc() -> (p: Pair, ok: bool) {
	defer dummy()
	p = Pair{maybe() or_return}
	unreachable()
}

or_continue_nested :: proc() {
	for _ in 0..<2 {
		defer dummy()
		i := 0
		take(next_i(i) or_continue)
		unreachable()
	}
}
