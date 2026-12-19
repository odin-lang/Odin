// A full `#unroll` over a constant string or string16 makes a copy per rune; it cannot iterate cstrings, a variable, or take a count
package test_unroll_string_errors

main :: proc() {
	s := "abc"
	#unroll for c in cstring("ab") { _ = c }             // a cstring
	#unroll for c in cstring16("ab") { _ = c }           // a cstring16
	#unroll for c in s { _ = c }                         // not a constant
	#unroll(2) for c in "ab" { _ = c }                   // no count for strings
	#unroll for c, i in string16("a😀b") { _, _ = c, i } // fine
	#unroll for c in string16("") { _ = c }              // fine
}
