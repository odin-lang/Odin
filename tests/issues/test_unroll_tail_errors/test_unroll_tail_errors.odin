package test_unroll_tail_errors

import "base:intrinsics"

Letter :: enum {A, B, C, D, E}

main :: proc() {
	arr: [10]int
	s := arr[:]
	tail := intrinsics.Unroll_Tail.Loop
	letters: [Letter]int

	#unroll(tail=.Loop) for x in arr { _ = x }               // no unroll count
	#unroll(4, tail=.Loop, tail=.None) for x in s { _ = x }  // twice
	#unroll(4, mode=.Loop) for x in s { _ = x }              // not an argument
	#unroll(4, 2) for x in s { _ = x }                       // a second count
	#unroll(4, tail=1) for x in s { _ = x }                  // not an Unroll_Tail
	#unroll(4, tail=tail) for x in s { _ = x }               // not a constant
	#unroll(4, tail=.Bogus) for x in s { _ = x }             // not a value of Unroll_Tail
	#unroll(4, tail=.None) for x in arr { _ = x }            // 10 isn't a multiple of 4
	#unroll(4, tail=.None) for i in 0..<10 { _ = i }         // nor is this range's count
	#unroll(4, tail=.None) for i in 3..=9 { _ = i }          // nor 7
	#unroll(2, tail=.None) for v in Letter { _ = v }         // nor an enum's 5 values
	#unroll(3, tail=.None) for x in letters { _ = x }        // nor 5 elements
	#unroll(5, tail=.None) for v in Letter { _ = v }         // fine
	#unroll(1, tail=.None) for x in arr { _ = x }            // fine: no tail with N = 1
	#unroll(5, tail=.None) for x in arr { _ = x }            // fine
}
