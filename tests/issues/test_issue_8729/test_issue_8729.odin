package test_issue_8729

mat2 :: distinct matrix[2, 2]u8
mat3 :: distinct matrix[3, 3]u8

count_keys :: proc(input: []$IM/matrix[$N, N]u8, $OM: typeid/matrix[$ON, ON]u8, rules: map[IM]OM) -> (found, missing: int) where ON == N + 1 {
	for k in input {
		if k in rules {
			found += 1
		}
		if k not_in rules {
			missing += 1
		}
	}
	return
}

main :: proc() {
	rules: map[mat2]mat3
	defer delete(rules)

	a := mat2{1, 2, 3, 4}
	rules[a] = {}

	found, missing := count_keys([]mat2{a, {}}, mat3, rules)
	assert(found == 1 && missing == 1)
	assert(a in rules)
	assert(mat2{} not_in rules)
}
