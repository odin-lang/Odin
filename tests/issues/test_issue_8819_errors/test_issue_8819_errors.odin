// The defer really never runs: only straight-line statements sit before the
// diverging call. These must keep failing after the fix for #8819.
package test_issue_8819_errors

@(deferred_out = finish)
start :: proc(x: int) -> int { return x }
finish :: proc(_: int) {}

dummy :: proc() {}

main :: proc() {
	still_unreachable()
	plain_statements_between()
	deferred_call_unreachable()
}

still_unreachable :: proc() {
	defer dummy()
	unreachable()
}

plain_statements_between :: proc() {
	defer dummy()
	x := 1
	dummy()
	_ = x
	unreachable()
}

deferred_call_unreachable :: proc() {
	_ = start(1)
	unreachable()
}
