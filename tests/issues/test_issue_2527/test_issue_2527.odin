package test_issue_2527

Empty :: struct {}

Two :: struct {
	data: int,
}

Pair :: struct($T: typeid) {
	a, b: T,
}

typed :: proc($T: typeid, value: T = T{}) -> T {
	return value
}

untyped :: proc($T: typeid, value: T = {}) -> T {
	return value
}

record :: proc($T: typeid, value: Pair(T) = Pair(T){a = 1, b = 2}) -> Pair(T) {
	return value
}

array :: proc($T: typeid, value: [2]T = [2]T{3, 4}) -> [2]T {
	return value
}

inferred :: proc(x: $T, value: T = T{}) -> T {
	return value
}

conversion :: proc($T: typeid, value: T = T(3)) -> T {
	return value
}

main :: proc() {
	assert(typed(Empty) == Empty{})
	assert(typed(Two) == Two{})
	assert(typed(Empty) == Empty{})
	assert(typed(Two, Two{data = 5}) == Two{data = 5})

	assert(untyped(Two) == Two{})
	assert(untyped(Two, {data = 6}) == Two{data = 6})

	assert(record(int) == Pair(int){a = 1, b = 2})
	assert(record(f32, {a = 7, b = 8}) == Pair(f32){a = 7, b = 8})

	assert(array(int) == [2]int{3, 4})
	assert(array(f64) == [2]f64{3, 4})

	assert(inferred(Two{data = 9}) == Two{})

	assert(conversion(int) == 3)
	assert(conversion(f64) == 3)
}
