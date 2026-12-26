// Tests issue #7901 https://github.com/odin-lang/Odin/issues/7901
// A `where` clause that instantiates its own record with a new type each time must report an error instead of crashing
package test_issue_7901

Offset_Check :: struct($T: typeid) where offset_of(Offset_Check([2]T), val) == 0 {
	val: T,
}

main :: proc() {
	_ = Offset_Check(int){val = 5}
}
