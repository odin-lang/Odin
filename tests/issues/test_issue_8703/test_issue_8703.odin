package test_issue_8703

@(export, link_name="main")
c_main :: proc "c" (argc: i32, argv: [^]cstring) -> i32 {
	return 0 if argc >= 1 else 1
}
