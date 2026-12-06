package test_core_runtime

import "core:testing"

@(test)
test_fix_soa_fieldless_element :: proc(t: ^testing.T) {
	E :: struct {}
	soa_bookkeeping(t, E)
}

@(test)
test_fix_soa_zero_sized_field :: proc(t: ^testing.T) {
	E :: struct { a: [0]int }
	soa_bookkeeping(t, E)
}

@(test)
test_fix_clear_soa_nil :: proc(t: ^testing.T) {
	clear_soa((^#soa[dynamic]struct { a: int })(nil))
	clear_soa((^#soa[dynamic]struct { a: [0]int })(nil))
	clear_soa((^#soa[dynamic]struct {})(nil))
}

@(private="file")
soa_bookkeeping :: proc(t: ^testing.T, $E: typeid) {
	a: #soa[dynamic]E
	defer delete_soa(a)

	n, err := append_soa(&a, E{})
	testing.expect_value(t, n, 1)
	testing.expect_value(t, err, nil)
	append_soa(&a, E{}, E{})
	testing.expect_value(t, len(a), 3)
	reserve_soa(&a, 64)
	testing.expect(t, cap(a) >= 64)
	resize_soa(&a, 9)
	testing.expect_value(t, len(a), 9)
	shrink_soa(&a)
	testing.expect_value(t, len(a), 9)
	clear_soa(&a)
	testing.expect_value(t, len(a), 0)
	append_soa(&a, E{})
	testing.expect_value(t, len(a), 1)
}
