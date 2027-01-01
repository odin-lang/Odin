// Tests issue #5307 https://github.com/odin-lang/Odin/issues/5307
package test_issue_5307

import "core:testing"

@(test)
test_issue_5307 :: proc(t: ^testing.T) {
	result :: proc(b: bool) -> (x: int) {
		{
			defer if b {
				x = 7
			}
		}
		return
	}

	testing.expect_value(t, result(true), 7)
	testing.expect_value(t, result(false), 0)
}
