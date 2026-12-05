package test_issue_1202

Empty :: struct {}

Foo :: struct {
	x: int,
}

empty :: proc(f := &Empty{}) -> ^Empty {
	return f
}

bump :: proc(f := &Foo{x = 7}) -> int {
	f.x += 1
	return f.x
}

array :: proc(a := &[3]int{1, 2, 3}) -> int {
	return a[0] + a[1] + a[2]
}

value :: proc(f := Foo{x = 7}) -> int {
	return f.x
}

named :: proc(n: int, f := &Foo{x = 7}) -> int {
	return n + f.x
}

poly :: proc(n: $T, f := &Foo{x = 7}) -> T {
	return n + T(f.x)
}

main :: proc() {
	assert(empty() != nil)

	assert(bump() == 8)
	assert(bump() == 8)
	other := Foo{x = 1}
	assert(bump(&other) == 2)

	assert(array() == 6)
	assert(value() == 7)
	assert(named(n = 1) == 8)
	assert(named(2) == 9)
	assert(poly(i64(3)) == 10)
}
