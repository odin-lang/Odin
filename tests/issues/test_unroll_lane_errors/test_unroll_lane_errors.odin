package test_unroll_lane_errors

// A third value, the lane, needs an unroll count and is a read-only `int`

main :: proc() {
	s := []int{1, 2, 3, 4, 5}
	arr := [3]int{1, 2, 3}

	#unroll for _, _, lane in arr { _ = lane }          // a full unroll
	for _, _, lane in s {}                              // a plain loop
	#unroll(2) for _, _, lane, _ in s { _ = lane }      // a fourth value
	#unroll(2) for _, _, &lane in s { _ = lane }        // addressed
	#unroll(2) for _, _, lane in s { lane = 1 }         // assigned
}
