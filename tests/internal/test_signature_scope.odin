package test_internal

import "core:slice"
import "core:testing"

// A procedure's signature is a type and is checked in the enclosing scope: it can name the local
// variables of the enclosing procedure, which the body cannot

@(test)
signature_scope_procedure_literal :: proc(t: ^testing.T) {
	m: map[string]int
	defer delete(m)
	m["a"] = 3
	m["b"] = 1
	m["c"] = 2

	kvs, _ := slice.map_entries(m)
	defer delete(kvs)

	slice.sort_by_key(kvs, proc(x: type_of(kvs[0])) -> int { return x.value })
	testing.expect_value(t, kvs[0].key, "b")
	testing.expect_value(t, kvs[1].key, "c")
	testing.expect_value(t, kvs[2].key, "a")
}

@(test)
signature_scope_procedure_type :: proc(t: ^testing.T) {
	n:   i16
	arr: [4]u8

	p: proc(x: type_of(n)) -> type_of(arr)
	q: proc(x: [len(arr)]int, y: [size_of(n)]type_of(n))

	testing.expect(t, type_of(p) == proc(x: i16) -> [4]u8)
	testing.expect(t, type_of(q) == proc(x: [4]int, y: [2]i16))
}

@(test)
signature_scope_results_and_nesting :: proc(t: ^testing.T) {
	n := 1

	next := proc(x: type_of(n)) -> (y: type_of(n)) {
		// NOTE: the parameter of the enclosing procedure is visible too
		inner := proc(z: type_of(x)) -> type_of(x) { return z + 1 }
		return inner(x)
	}
	testing.expect_value(t, next(n), 2)
}

@(test)
signature_scope_polymorphic :: proc(t: ^testing.T) {
	n: i32
	{
		make_array :: proc(x: $T, y: type_of(n)) -> (res: [size_of(n)]T) {
			for &r in res {
				r = x
			}
			_ = y
			return
		}
		a := make_array(f64(1.5), 2)
		b := make_array(u8(7), 2)
		testing.expect_value(t, size_of(a), 32)
		testing.expect_value(t, size_of(b), 4)
		testing.expect_value(t, a[3], 1.5)
		testing.expect_value(t, b[3], 7)
	}
}
