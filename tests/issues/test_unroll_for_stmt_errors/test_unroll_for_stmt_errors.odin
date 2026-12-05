package test_unroll_for_stmt_errors

unroll_n :: proc($N: int) {
	#unroll(N) for i := 0; i < 4; i += 1 { _ = i }
}

main :: proc() {
	n := 4
	#unroll(2) for i := 0; i < 4; i += 1 { _ = i }   // only #unroll(1) applies
	#unroll(0) for n > 0 { n -= 1 }                   // not >= 1
	#unroll(1, lane=0) for { break }                  // not an argument
	unroll_n(4)                                       // N = 4
	unroll_n(1)                                       // fine
	#unroll(1) for i := 0; i < n; i += 1 { _ = i }    // fine
	#unroll(1, tail=.None) for n > 0 { n -= 1 }       // fine: no tail with N = 1
	outer: #unroll(1) for { break outer }             // fine
}
