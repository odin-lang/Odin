package test_issue_extra_tags

E :: enum { a, b, c }
S :: struct { a, b : u64 }

foo1 :: #simd #sparse[4]int
foo2 :: #sparse #simd[E]int
foo3a :: #soa #soa[4]S
foo3b :: #soa #soa[dynamic]S
foo3c :: #soa #soa^#soa[4]S
foo3d :: #soa #soa[dynamic; 4]S
bar :: #row_major #column_major matrix[3, 3]f32
baz : [E]S = #partial #partial {
    .a = {a = 1, b = 2},
}
