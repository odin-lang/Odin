package test_issue_2221_errors

main :: proc() {
	a := transmute([]u32)#load("eight.txt")
	b := cast([]u32)#load("eight.txt")
	c := transmute(string)(#load("eight.txt"))
	_, _, _ = a, b, c
}
