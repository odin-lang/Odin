package test_issue_2602

A :: struct { type: union { B } }
B :: struct { type: int, using a: ^A }

D :: struct { using c: ^C, type: int }
C :: struct { type: union { D } }

main :: proc() {
	a: A
	c: C
	_, _ = a, c
}
