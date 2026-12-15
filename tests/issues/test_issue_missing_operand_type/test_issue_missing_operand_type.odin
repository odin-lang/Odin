// Tests that a missing operand of `or_else`, a ternary, `#force_inline`, a unary operator, a cast,
// a call argument, or a compound literal element in a type position, and an empty `()`, are
// rejected rather than left as a null expression for the checker to walk off of.
package test_issue_missing_operand_type

f :: proc(x: int) -> int { return x }
g :: proc(x: ..int) -> int { return 0 }
xs: []int

or_else_length:      [or_else 8]int        // Error
if_length:           [if true else 8]int   // Error
when_length:         [when true else 8]int // Error
question_length:     [(? true : 8)]int     // Error
if_condition:        [8 if else 2]int      // Error
if_else_value:       [8 if true else]int   // Error
when_condition:      [8 when else 2]int    // Error
question_true_value: [(true ? : 8)]int     // Error

Field_Or_Else :: struct {
	v: [or_else 8]u64, // Error
}
field_or_else: Field_Or_Else

Field_Force_Inline :: struct {
	v: [#force_inline]u64, // Error
}

Field_Force_No_Inline :: struct {
	v: [#force_no_inline]u64, // Error
}

Field_Must_Tail :: struct {
	v: [#must_tail]u64, // Error
}

param_or_else :: proc(x: [or_else 8]int) {} // Error

type_of_mul:        type_of(*)           // Error
type_of_add:        type_of(+)           // Error
type_of_not:        type_of(!)           // Error
call_mul:           f(*)                 // Error
call_second_mul:    f(1, *)              // Error
call_length:        [f(*)]int            // Error
type_of_length:     [type_of(*)]int      // Error
cast_length:        [cast(int)]int       // Error
transmute_length:   [transmute(int)]int  // Error
auto_cast_length:   [auto_cast]int       // Error
named_arg_length:   [f(x=)]int           // Error
second_ellipsis:    [g(..{}, ..)]int     // Error
trailing_ellipsis:  type_of(g(xs, ..))   // Error
named_ellipsis:     type_of(g(x=xs, ..)) // Error
leading_ellipsis:   type_of(g(.., x=xs)) // Error
compound_value:     [len([2]int{0=})]int // Error
compound_element:   [len([2]int{,})]int  // Error
empty_paren:        type_of(())          // Error
empty_paren_length: [()]int              // Error

Field_Next :: struct {
	next: ^type_of(*), // Error
}

local_type_of_mul :: proc() {
	x: type_of(*) // Error
	_ = x
}
