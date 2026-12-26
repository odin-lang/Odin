package test_issue_7867

// A polymorphic record's `#align` that took the `offset_of` the record itself instantiated it again each
// time it was checked, until the instantiation limit. Each of these must be one error about the
// unspecialized record, not about its nesting.

Self_Offset :: struct($T: typeid) #align(offset_of(Self_Offset(T), b)) {
	a: T,
	b: int,
}

Self_Offset_By_String :: struct($T: typeid) #align(offset_of_by_string(Self_Offset_By_String(T), "b")) {
	a: T,
	b: int,
}

Self_Offset_Literal :: struct($T: typeid) #align(offset_of(Self_Offset_Literal(T){}.b)) {
	a: T,
	b: int,
}

Self_Offset_Union :: union($T: typeid) #align(offset_of(Self_Offset_Union(T), b)) {
	T,
	int,
}

// a procedure taking it specializes it with its own parameter again
take_self_offset :: proc(x: Self_Offset($T)) {}
