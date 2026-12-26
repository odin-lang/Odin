package test_field_prefixes

p_ok_1 :: proc(#any_int a, b, c : int) {}

p_bad_1 :: proc(#any_int a, #const b : int) {}
p_bad_2 :: proc(#any_int a, b, #const c : int) {}
p_bad_3 :: proc(#any_int a, b, #any_int c : int) {}
p_bad_4 :: proc(#any_int a, #any_int b, c : int) {}
p_bad_5 :: proc(a, #any_int b : int) {}
// This gives two errors.
p_bad_6 :: proc(#any_int a, #any_int b, #any_int c : int) {}
