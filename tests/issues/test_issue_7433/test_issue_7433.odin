// Also covers #7436.
package test_issue_7433

import "base:intrinsics"
import "core:testing"

IUnknown :: struct { using vtable: ^IUnknown_VTable }
IUnknown_VTable :: struct { tag: int }

IObject1 :: struct #raw_union { #subtype iunknown: IUnknown, using v1: ^IObject1_VTable }
IObject1_VTable :: struct { using base1: IUnknown_VTable }
IObject2 :: struct #raw_union { #subtype iobject1: IObject1, using v2: ^IObject2_VTable }
IObject2_VTable :: struct { using base2: IObject1_VTable }
IObject3 :: struct #raw_union { #subtype iobject2: IObject2, using v3: ^IObject3_VTable }
IObject3_VTable :: struct { using base3: IObject2_VTable }

A :: struct { a: int }
B :: struct { pad_b: int, #subtype a: A }
C :: struct { pad_c: [2]int, using b: B }
D :: struct { pad_d: [3]int, #subtype c: C }

D_CONST :: D{c = {b = {a = {a = 42}}}}
A_CONST : A : D_CONST

#assert(intrinsics.type_is_subtype_of(IObject3, IUnknown))
#assert(intrinsics.type_is_subtype_of(D, A))

unknown_tag :: proc(u: IUnknown) -> int { return u.tag }
unknown_tag_ptr :: proc(u: ^IUnknown) -> int { return u.tag }
a_value :: proc(a: A) -> int { return a.a }
a_value_ptr :: proc(a: ^A) -> int { return a.a }

@(test)
test_deep_subtype_conversion :: proc(t: ^testing.T) {
	vt := IObject3_VTable{}
	vt.tag = 7
	i3 := IObject3{v3 = &vt}
	p3 := &i3
	testing.expect_value(t, unknown_tag(i3), 7)
	testing.expect_value(t, unknown_tag(p3), 7)
	testing.expect_value(t, unknown_tag_ptr(p3), 7)

	d := D{c = {b = {a = {a = 9}}}}
	pd := &d
	testing.expect_value(t, a_value(d), 9)
	testing.expect_value(t, a_value(pd), 9)
	pa: ^A = pd
	pa.a = 11
	testing.expect_value(t, d.c.b.a.a, 11)
	testing.expect_value(t, a_value_ptr(pd), 11)

	testing.expect_value(t, A_CONST.a, 42)
	testing.expect_value(t, a_value(D_CONST), 42)
}
