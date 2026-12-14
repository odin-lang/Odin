// Tests that a missing operand of `or_else`, a ternary, or `#force_inline` in a type position is
// rejected rather than left as a null expression for the checker to walk off of.
package test_issue_missing_operand_type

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
