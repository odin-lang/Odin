package test_unroll_enum_no_rtti

Letter :: enum {A, B, C, D, E}

@(export)
sum_letters :: proc "contextless" () -> (r: int) {
	#unroll for v in Letter { r += int(v) }     // fine: no type info needed
	#unroll(2) for v in Letter { r += int(v) }  // reads the type info's values, as a plain loop does
	return
}
