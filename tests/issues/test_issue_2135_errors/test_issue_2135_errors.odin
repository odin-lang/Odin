package test_issue_2135_errors

import "base:intrinsics"

main :: proc() {
	n: int
	p: rawptr
	intrinsics.objc_send(nil, n, "description")
	intrinsics.objc_send(nil, p, "description")
	intrinsics.objc_send(nil, nil, "description")
}
