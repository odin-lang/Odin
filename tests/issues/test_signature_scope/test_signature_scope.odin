// Tests that a procedure signature can only name the enclosing procedure's local variables where
// nothing is evaluated, and that a body still cannot name them at all
package test_signature_scope

S :: struct {a, b: int}

main :: proc() {
	n := 1
	s: S
	sl: []int

	// A default value is evaluated at each call
	r1: proc(x := n)         // Default parameter cannot be a local variable
	r2: proc(x := s.a)       // Default parameter cannot be a local variable
	r3: proc() -> (y := n)   // Default parameter cannot be a local variable
	r4: proc(x := n + 1)     // Default parameter must be a constant
	r5: proc(x := &n)        // Default parameter must be a constant

	// A type still needs constants
	r6: proc(x: [n]int)       // Array count must be a constant integer
	r7: proc(x: [len(sl)]int) // Array count must be a constant integer

	// The body is the boundary
	b1 := proc(x: int) -> int { return n }      // Undeclared name: n
	b2 := proc() -> int { return size_of(n) }   // Undeclared name: n
	b3 := proc() {
		inner := proc(x: type_of(n)) {}     // Undeclared name: n
		_ = inner
	}
	b4 := proc(f := proc() -> int { return n }) {} // Undeclared name: n

	_, _, _, _, _, _, _ = r1, r2, r3, r4, r5, r6, r7
	_, _, _, _ = b1, b2, b3, b4
}

// A local variable shadows an outer declaration in a signature as it does anywhere else
shadowing :: proc(S: int) {
	r: proc(x: S) // 'S' used as a type when not a type, with a note naming the parameter and the type
	_ = r
}

// The same goes for a nested procedure with a parameter named after its type
Code :: enum {Ok, Fail}

nested_shadowing :: proc(Code: Code) {
	log_error :: proc(Code: Code) {} // 'Code' used as a type when not a type, with a note
}
