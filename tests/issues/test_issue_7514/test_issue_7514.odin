package test_issue_7514

// https://github.com/odin-lang/Odin/issues/7514
//
// With -vet-cast, transmuting a `distinct` type to its base type used to be
// reported as "Unneeded transmute of 'transmute(u64)a' to identical type
// 'u64'". The two types are not identical: dropping the transmute is a type
// error. transmute *is* redundant there in the sense that `cast` would do,
// which -vet-cast is documented to report, so the expected diagnostic is the
// "cast would be preferred" one, never the "identical type" one.

Id :: distinct u64

to_base :: proc(a: Id) -> u64 {
	return transmute(u64)a
}

to_distinct :: proc(b: u64) -> Id {
	return transmute(Id)b
}

main :: proc() {
	a: Id = 4
	b: u64 = to_base(a)
	c: Id = to_distinct(b)
	_ = c
}
