#+feature dynamic-literals
package test_core_fmt

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"

// Each element of an #soa array is formatted as it is on its own
@(test)
test_fmt_soa :: proc(t: ^testing.T) {
	P      :: struct {x: f32, s: string}
	Tagged :: struct {name: [4]u8 `fmt:"s,len"`, len: int}
	Empty  :: struct {}

	fixed := #soa[2]P{{1, "a"}, {2, "b"}}
	check(t, `[P{x = 1, s = "a"}, P{x = 2, s = "b"}]`, "%v", fixed)
	check(t, `{P{x = 1, s = "a"}, P{x = 2, s = "b"}}`, "%w", fixed)
	check(t, "[\n\tP{\n\t\tx = 1,\n\t\ts = \"a\",\n\t},\n\tP{\n\t\tx = 2,\n\t\ts = \"b\",\n\t},\n]", "%#v", fixed)
	check(t, `[P{x = 2, s = "b"}]`, "%v", fixed[1:])

	dynamic_array := make(#soa[dynamic]P, 0, 4)
	defer delete(dynamic_array)
	append(&dynamic_array, P{3, "c"})
	check(t, `[P{x = 3, s = "c"}]`, "%v", dynamic_array)

	fixed_capacity := #soa[dynamic; 4]P{{4, "d"}}
	check(t, `[P{x = 4, s = "d"}]`, "%v", fixed_capacity)

	lanes := #soa[2][3]f32{{1, 2, 3}, {4, 5, 6}}
	check(t, "[[1, 2, 3], [4, 5, 6]]", "%v", lanes)

	tagged := #soa[1]Tagged{{name = {'a', 'b', 0, 0}, len = 2}}
	check(t, "[Tagged{name = ab, len = 2}]", "%v", tagged)

	empty: #soa[2]Empty
	check(t, "[Empty{}, Empty{}]", "%v", empty)

	nothing: #soa[]P
	check(t, "[]", "%v", nothing)
	check(t, "#soa[dynamic; 4]P", "%T", fixed_capacity)
	check(t, "%!x(#soa[]P=[])", "%x", nothing)
}

@(test)
test_fmt_memory :: proc(t: ^testing.T) {
	check(t, "5b",        "%m",    5)
	check(t, "5B",        "%M",    5)
	check(t, "-5B",       "%M",    -5)
	check(t, "3.00kib",   "%m",    mem.Kilobyte * 3)
	check(t, "3kib",      "%.0m",  mem.Kilobyte * 3)
	check(t, "3KiB",      "%.0M",  mem.Kilobyte * 3)
	check(t, "3.000 mib", "%#.3m", mem.Megabyte * 3)
	check(t, "3.50 gib",  "%#m",   u32(mem.Gigabyte * 3.5))
	when size_of(int) == 8 {
		check(t, " 1tib",     "%5.0m", mem.Terabyte)
		check(t, "-1tib",     "%5.0m", -mem.Terabyte)
		check(t, "2 pib",     "%#5.m", uint(mem.Petabyte * 2.5))
		check(t, "1.00 EiB",  "%#M",   mem.Exabyte)
	}
	check(t, "255 B",     "%#M",   u8(255))
	check(t, "0b",        "%m",    u8(0))
}

@(test)
test_fmt_complex_quaternion :: proc(t: ^testing.T) {
	neg_inf  := math.inf_f64(-1)
	pos_inf  := math.inf_f64(+1)
	neg_zero := f64(0h80000000_00000000)
	nan      := math.nan_f64()

	// NOTE(Feoramund): Doing it this way, because complex construction is broken.
	// Reported in issue #3665.
	c: complex128
	cptr := cast(^runtime.Raw_Complex128)&c

	cptr^ = {0, 0}
	check(t, "0+0i",      "%v", c)
	cptr^ = {1, 1}
	check(t, "1+1i",      "%v", c)
	cptr^ = {1, 0}
	check(t, "1+0i",      "%v", c)
	cptr^ = {-1, -1}
	check(t, "-1-1i",     "%v", c)
	cptr^ = {0, neg_zero}
	check(t, "0-0i",      "%v", c)
	cptr^ = {nan, nan}
	check(t, "NaN+NaNi",   "%v", c)
	cptr^ = {pos_inf, pos_inf}
	check(t, "+Inf+Infi", "%v", c)
	cptr^ = {neg_inf, neg_inf}
	check(t, "-Inf-Infi", "%v", c)

	// Check forced plus signs.
	cptr^ = {0, neg_zero}
	check(t, "+0-0i",     "%+v", c)
	cptr^ = {1, 1}
	check(t, "+1+1i",     "%+v", c)
	cptr^ = {nan, nan}
	check(t, "NaN+NaNi",   "%+v", c)
	cptr^ = {pos_inf, pos_inf}
	check(t, "+Inf+Infi", "%+v", c)
	cptr^ = {neg_inf, neg_inf}
	check(t, "-Inf-Infi", "%+v", c)

	// Remember that the real number is the last in a quaternion's data layout,
	// opposed to a complex, where it is the first.
	q: quaternion256
	qptr := cast(^runtime.Raw_Quaternion256)&q

	qptr^ = {0, 0, 0, 0}
	check(t, "0+0i+0j+0k",        "%v", q)
	qptr^ = {1, 1, 1, 1}
	check(t, "1+1i+1j+1k",        "%v", q)
	qptr^ = {2, 3, 4, 1}
	check(t, "1+2i+3j+4k",        "%v", q)
	qptr^ = {-1, -1, -1, -1}
	check(t, "-1-1i-1j-1k",       "%v", q)
	qptr^ = {2, neg_zero, neg_zero, 1}
	check(t, "1+2i-0j-0k",        "%v", q)
	qptr^ = {neg_inf, neg_inf, neg_inf, -1}
	check(t, "-1-Infi-Infj-Infk", "%v", q)
	qptr^ = {pos_inf, pos_inf, pos_inf, -1}
	check(t, "-1+Infi+Infj+Infk", "%v", q)
	qptr^ = {nan, nan, nan, -1}
	check(t, "-1+NaNi+NaNj+NaNk",    "%v", q)
}

@(test)
test_fmt_doc_examples :: proc(t: ^testing.T) {
	// C-like syntax
	check(t, "37 13",  "%[1]d %[0]d",    13,   37)
	check(t, " 17.00", "%*[2].*[1][0]f", 17.0, 2, 6)
	check(t, " 17.00", "%6.2f",          17.0)

	 // Python-like syntax
	check(t, "37 13",  "{1:d} {0:d}",    13,   37)
	check(t, " 17.00", "{0:*[2].*[1]f}", 17.0, 2, 6)
	check(t, " 17.00", "{:6.2f}",        17.0)
}

@(test)
test_fmt_escaping_prefixes :: proc(t: ^testing.T) {
	// Escaping
	check(t, "% { } 0 { } } {", "%% {{ }} {} {{ }} }} {{", 0 )

	// Prefixes
	check(t, "+3.000", "%+f",   3.0 )
	check(t, "0003",   "%04i",  3 )
	check(t, "3   ",   "% -4i", 3 )
	check(t, "+3",     "%+i",   3 )
	check(t, "0b11",   "%#b",   3 )
	check(t, "0xA",    "%#X",   10 )
}

@(test)
test_fmt_indexing :: proc(t: ^testing.T) {
	// Specific index formatting
	check(t, "1 2 3", "%i %i %i",          1, 2, 3)
	check(t, "1 2 3", "%[0]i %[1]i %[2]i", 1, 2, 3)
	check(t, "3 2 1", "%[2]i %[1]i %[0]i", 1, 2, 3)
	check(t, "3 1 2", "%[2]i %i %i",       1, 2, 3)
	check(t, "1 2 3", "%i %[1]i %i",       1, 2, 3)
	check(t, "1 3 2", "%i %[2]i %i",       1, 2, 3)
	check(t, "1 1 1", "%[0]i %[0]i %[0]i", 1)
}

@(test)
test_fmt_width_precision :: proc(t: ^testing.T) {
	// Width
	check(t, "3.140",  "%f",  3.14)
	check(t, "3.140",  "%4f", 3.14)
	check(t, "3.140",  "%5f", 3.14)
	check(t, " 3.140", "%6f", 3.14)

	// Precision
	check(t, "3",       "%.f",  3.14)
	check(t, "3",       "%.0f", 3.14)
	check(t, "3.1",     "%.1f", 3.14)
	check(t, "3.140",   "%.3f", 3.14)
	check(t, "3.14000", "%.5f", 3.14)

	check(t, "3.1415",  "%g",   3.1415)

	// Scientific notation
	check(t, "3.000000e+00", "%e",   3.0)

	check(t, "3e+02",        "%.e",  300.0)
	check(t, "3e+02",        "%.0e", 300.0)
	check(t, "3.0e+02",      "%.1e", 300.0)
	check(t, "3.00e+02",     "%.2e", 300.0)
	check(t, "3.000e+02",    "%.3e", 300.0)

	check(t, "3e+01",        "%.e",  30.56)
	check(t, "3e+01",        "%.0e", 30.56)
	check(t, "3.1e+01",      "%.1e", 30.56)
	check(t, "3.06e+01",     "%.2e", 30.56)
	check(t, "3.056e+01",    "%.3e", 30.56)

	// Width and precision
	check(t, "3.140", "%5.3f",          3.14)
	check(t, "3.140", "%*[1].3f",       3.14, 5)
	check(t, "3.140", "%*[1].*[2]f",    3.14, 5, 3)
	check(t, "3.140", "%*[1].*[2][0]f", 3.14, 5, 3)
	check(t, "3.140", "%*[2].*[1]f",    3.14, 3, 5)
	check(t, "3.140", "%5.*[1]f",       3.14, 3)

	// Width in runes, not bytes
	check(t, "|     naive|", "|%10s|", "naive")
	check(t, "|     naïve|", "|%10s|", "naïve")
	check(t, "|naive     |", "|%-10s|", "naive")
	check(t, "|naïve     |", "|%-10s|", "naïve")
}

@(test)
test_fmt_arg_errors :: proc(t: ^testing.T) {
	// Error checking
	check(t, "%!(MISSING ARGUMENT)%!(NO VERB)", "%" )

	check(t, "1%!(EXTRA 2, 3)", "%i",    1, 2, 3)
	check(t, "2%!(EXTRA 1, 3)", "%[1]i", 1, 2, 3)

	check(t, "%!(BAD ARGUMENT NUMBER)%!(EXTRA 0)", "%[1]i", 0)

	check(t, "%!(MISSING ARGUMENT)",               "%f")
	check(t, "%!(BAD ARGUMENT NUMBER)%!(NO VERB)", "%[0]")
	check(t, "%!(BAD ARGUMENT NUMBER)",            "%[0]f")

	check(t, "%!(BAD ARGUMENT NUMBER)%!(NO VERB) %!(MISSING ARGUMENT)", "%[0] %i")

	check(t, "%!(NO VERB) 1%!(EXTRA 2)", "%[0] %i", 1, 2)

	check(t, "1 2 %!(MISSING ARGUMENT)",    "%i %i %i",    1, 2)
	check(t, "1 2 %!(BAD ARGUMENT NUMBER)", "%i %i %[2]i", 1, 2)

	check(t, "%!(BAD ARGUMENT NUMBER)%!(NO VERB)%!(EXTRA 0)", "%[1]", 0)

	check(t, "3.1%!(EXTRA 3.14)", "%.1f", 3.14, 3.14)

	// An empty format still reports its arguments
	check(t, "%!(EXTRA 1, 2)", "", 1, 2)
	check(t, "%!(EXTRA <nil>)", "", nil)
	testing.expect_value(t, fmt.tprintfln("", 1), "%!(EXTRA 1)\n")
}

@(test)
test_fmt_python_syntax :: proc(t: ^testing.T) {
	// Python-like syntax
	check(t, "1 2 3", "{} {} {}",          1, 2, 3)
	check(t, "3 2 1", "{2} {1} {0}",       1, 2, 3)
	check(t, "1 2 3", "{:i} {:i} {:i}",    1, 2, 3)
	check(t, "1 2 3", "{0:i} {1:i} {2:i}", 1, 2, 3)
	check(t, "3 2 1", "{2:i} {1:i} {0:i}", 1, 2, 3)
	check(t, "3 1 2", "{2:i} {0:i} {1:i}", 1, 2, 3)
	check(t, "1 2 3", "{:i} {1:i} {:i}",   1, 2, 3)
	check(t, "1 3 2", "{:i} {2:i} {:i}",   1, 2, 3)
	check(t, "1 1 1", "{0:i} {0:i} {0:i}", 1)

	check(t, "1 1%!(EXTRA 2)", "{} {0}", 1, 2)
	check(t, "2 1", "{1} {}", 1, 2)
	check(t, "%!(BAD ARGUMENT NUMBER) 1%!(EXTRA 2)", "{2} {}", 1, 2)

	check(t, "%!(BAD ARGUMENT NUMBER)",                       "{1}")
	check(t, "%!(BAD ARGUMENT NUMBER)%!(NO VERB)",            "{1:}")
	check(t, "%!(BAD ARGUMENT NUMBER)%!(NO VERB)%!(EXTRA 0)", "{1:}", 0)

	check(t, "%!(MISSING ARGUMENT)",                        "{}" )
	check(t, "%!(MISSING ARGUMENT)%!(MISSING CLOSE BRACE)", "{" )
	check(t, "%!(MISSING CLOSE BRACE)%!(EXTRA 1)",          "{",  1)
	check(t, "%!(MISSING CLOSE BRACE)%!(EXTRA 1)",          "{0", 1 )
}

@(test)
test_pointers :: proc(t: ^testing.T) {
	S :: struct { i: int }
	a: rawptr
	b: ^int
	c: ^S
	d: ^S = cast(^S)cast(uintptr)0xFFFF

	check(t, "0x0", "%p", a)
	check(t, "0x0", "%p", b)
	check(t, "0x0", "%p", c)
	check(t, "0xFFFF", "%p", d)

	check(t, "0x0", "%#p", a)
	check(t, "0x0", "%#p", b)
	check(t, "0x0", "%#p", c)
	check(t, "0xFFFF", "%#p", d)

	check(t, "0x0",   "%v", a)
	check(t, "0x0",   "%v", b)
	check(t, "<nil>", "%v", c)

	check(t, "0x0",   "%#v", a)
	check(t, "0x0",   "%#v", b)
	check(t, "<nil>", "%#v", c)

	check(t, "0x0000", "%4p", a)
	check(t, "0x0000", "%4p", b)
	check(t, "0x0000", "%4p", c)
	check(t, "0xFFFF", "%4p", d)

	check(t, "0x0000", "%#4p", a)
	check(t, "0x0000", "%#4p", b)
	check(t, "0x0000", "%#4p", c)
	check(t, "0xFFFF", "%#4p", d)
}

@(test)
test_odin_value_export :: proc(t: ^testing.T) {
	E :: enum u32 {
		A, B, C,
	}

	F :: enum i16 {
		A, B, F,
	}

	S :: struct {
		j, k: int,
	}

	ST :: struct {
		x: int    `fmt:"-"`,
		y: u8     `fmt:"r,0"`,
		z: string `fmt:"s,0"`,
	}

	U :: union {
		i8,
		i16,
	}

	UEF :: union { E, F }

	A :: [2]int

	BSE :: distinct bit_set[E]

	i    : int                          = 64
	f    : f64                          = 3.14
	c    : complex128                   = 7+3i
	q    : quaternion256                = 1+2i+3j+4k
	mat  :               matrix[2,3]f32 = {1.5, 2, 1, 0.777, 0.333, 0.8}
	matc : #column_major matrix[2,3]f32 = {1.5, 2, 1, 0.777, 0.333, 0.8}
	e    : enum {A, B, C}               = .B
	en   : E                            = E.C
	ena  : [2]E                         = {E.A, E.C}
	s    : struct { j: int, k: int }    = { j = 16, k = 8 }
	sn   : S                            = S{ j = 24, k = 12 }
	st   : ST                           = { 32768, 57, "Hellope" }
	str  : string                       = "Hellope"
	strc : cstring                      = "Hellope"
	bsu  : bit_set[0..<32; u32]         = {0, 1}
	bs   : bit_set[4..<16]              = {5, 7}
	bse  : bit_set[E]                   = { .B, .A }
	bsE  : BSE                          = { .A, .C }
	arr  : [3]int                       = {1, 2, 3}
	ars  : [3]S                         = {S{j = 3, k = 2}, S{j = 2, k = 1}, S{j = 1, k = 0}}
	darr : [dynamic]u8                  = { 128, 64, 32 }
	dars : [dynamic]S                   = {S{j = 1, k = 2}, S{j = 3, k = 4}}
	na   : A                            = {7, 5}
	may0 : Maybe(int)
	may1 : Maybe(int)                   = 1
	uz   : union {i8, i16}              = i8(-33)
	u0   : U                            = U(nil)
	u1   : U                            = i16(42)
	uef0 : UEF                          = E.A
	uefa : [3]UEF                       = { E.A, F.A, F.F }
	map_ : map[string]u8                = {"foo" = 8, "bar" = 4}

	bf   : bit_field int {
		a: int | 4,
		b: int | 4,
		e: E   | 4,
	} = {a = 1, b = 2, e = .A}

	defer {
		delete(darr)
		delete(dars)
		delete(map_)
	}

	check(t, "64",                                                  "%w", i)
	check(t, "3.14",                                                "%w", f)
	check(t, "7+3i",                                                "%w", c)
	check(t, "1+2i+3j+4k",                                          "%w", q)
	check(t, "{1.5, 2, 1, 0.777, 0.333, 0.8}",                      "%w", mat)
	check(t, "{1.5, 2, 1, 0.777, 0.333, 0.8}",                      "%w", matc)
	check(t, ".B",                                                  "%w", e)
	check(t, "E.C",                                                 "%w", en)
	check(t, "{E.A, E.C}",                                          "%w", ena)
	check(t, "{j = 16, k = 8}",                                     "%w", s)
	check(t, "S{j = 24, k = 12}",                                   "%w", sn)
	check(t, `ST{y = 57, z = "Hellope"}`,                           "%w", st)
	check(t, `"Hellope"`,                                           "%w", str)
	check(t, `"Hellope"`,                                           "%w", strc)
	check(t, "{0, 1}",                                              "%w", bsu)
	check(t, "{5, 7}",                                              "%w", bs)
	check(t, "{E.A, E.B}",                                          "%w", bse)
	check(t, "{E.A, E.C}",                                          "%w", bsE)
	check(t, "{1, 2, 3}",                                           "%w", arr)
	check(t, "{S{j = 3, k = 2}, S{j = 2, k = 1}, S{j = 1, k = 0}}", "%w", ars)
	check(t, "{128, 64, 32}",                                       "%w", darr)
	check(t, "{S{j = 1, k = 2}, S{j = 3, k = 4}}",                  "%w", dars)
	check(t, "{7, 5}",                                              "%w", na)
	check(t, "nil",                                                 "%w", may0)
	check(t, "1",                                                   "%w", may1)
	check(t, "-33",                                                 "%w", uz)
	check(t, "nil",                                                 "%w", u0)
	check(t, "42",                                                  "%w", u1)
	check(t, "E.A",                                                 "%w", uef0)
	check(t, "{E.A, F.A, F.F}",                                     "%w", uefa)
	check(t, "{a = 1, b = 2, e = E.A}",                             "%w", bf)
	// Check this manually due to the non-deterministic ordering of map keys.
	switch fmt.tprintf("%w", map_) {
	case `{"foo"=8, "bar"=4}`: break
	case `{"bar"=4, "foo"=8}`: break
	case: testing.fail(t)
	}
}

@(test)
leaking_struct_tag :: proc(t: ^testing.T) {
	My_Struct :: struct {
		names:      [^]string `fmt:"v,name_count"`,
		name_count: int,
	}

	name := "hello?"
	foo := My_Struct {
		names = &name,
		name_count = 1,
	}

	check(t, "My_Struct{names = [\"hello?\"], name_count = 1}", "%v", foo)
}

@(test)
test_fmt_left_justified_padding :: proc(t: ^testing.T) {
	// a left-justified field pads to the right of the digits, so the fill has to be a space;
	// a '0' there is read back as part of the number
	check(t, "42   ",          "%-5d",    42)
	check(t, "42   ",          "%-5v",    42)
	check(t, "-42   ",         "%-6d",    -42)
	check(t, "ff      ",       "%-8x",    255)
	check(t, "101       ",     "%-10b",   5)
	check(t, "3.140   ",       "%-8f",    3.14)
	check(t, "3.0e+02   ",     "%-10.1e", 300.0)
	check(t, "3.000000e+00  ", "%-14e",   3.0)
	when size_of(int) == 8 {
		check(t, "1tib    ",       "%-8.0m",  mem.Terabyte)
	}
	check(t, "0    ",          "%-5.0d",  0)
	check(t, "0    ",          "%-5d",    0)
	check(t, "ab   ",          "%-5s",    "ab")
	check(t, "true ",          "%-5t",    true)
	check(t, "42   ",          "%- 5d",   42)
	check(t, "42   ",          "{:-5d}",  42)
	check(t, "42   ",          "%-05d",   42)

	// right-justified fields fill with spaces unless given the '0' flag
	check(t, "   42",  "%5d",   42)
	check(t, "00042",  "%05d",  42)
	check(t, " 3.140", "%6f",   3.14)
	check(t, "   -42", "%6d",   -42)
	when size_of(int) == 8 {
		check(t, " 1tib",  "%5.0m", mem.Terabyte)
	}
	check(t, "   ab",  "%5s",   "ab")
	check(t, "    0",  "% 5.0d", 0)
	check(t, "    0",  "% 5d",   0)
	check(t, "    0",  "%5.0d",  0)
	check(t, "    0",  "%5d",    0)
	check(t, "   42",  "% 5.0d", 42)
	check(t, "   42",  "{: 5d}", 42)
}

@(test)
test_fmt_zero_flag :: proc(t: ^testing.T) {
	check(t, "[   8] [  1.50] [8   ] [0008]", "[%4d] [%6.2f] [%-4d] [%04d]", 8, 1.5, 8, 8)

	check(t, "   8",    "%4d",     8)
	check(t, "8   ",    "%-4d",    8)
	check(t, "0008",    "%04d",    8)
	check(t, "  -8",    "%4d",     -8)
	check(t, "-008",    "%04d",    -8)
	check(t, "   8",    "{:4d}",   8)
	check(t, "0008",    "{:04d}",  8)
	check(t, "   8",    "%*d",     4, 8)
	check(t, "0008",    "%0*d",    4, 8)
	check(t, "  1.50",  "%6.2f",   1.5)
	check(t, "001.50",  "%06.2f",  1.5)
	check(t, "1.50  ",  "%-6.2f",  1.5)
	check(t, " -1.50",  "%6.2f",   -1.5)
	check(t, "-01.50",  "%06.2f",  -1.5)
	check(t, "  +1.50", "%+7.2f",  1.5)
	check(t, "+001.50", "%+07.2f", 1.5)
	check(t, "  1.50",  "{:6.2f}", 1.5)
	check(t, "001.50",  "{:06.2f}", 1.5)
	check(t, "   +Inf", "%07.2f",  math.inf_f64(1))
	check(t, "   -Inf", "%+07.2f", math.inf_f64(-1))
	check(t, "    NaN", "%07.2f",  math.nan_f64())
	check(t, "    +Inf", "%08e",   math.inf_f32(1))
	check(t, "NaN    ", "%-07.2f", math.nan_f64())

	// a '#' prefix stays next to the digits
	check(t, "    0xff",   "%#8x",  255)
	check(t, "    0xff",   "%#8x",  u64(255))
	check(t, "    0xff",   "%#8x",  u128(255))
	check(t, "0x000000ff", "%#08x", u64(255))
	check(t, "0x000000ff", "%#08x", u128(255))

	// an implied width always zero fills
	check(t, "0h3c00",   "%h", f16(1))
	check(t, "00000101", "%b", bit_set[0..<8; u8]{0, 2})
}

@(test)
test_fmt_integer_precision_and_prefix_padding :: proc(t: ^testing.T) {
	// TODO(bplu4t2f): I am not sure what the intended output here is;
	//                 bill's whitespace padding rework has changed
	//                 what is happening in `_fmt_int` and it is not
	//                 clear to me what the intent is.
	// check(t, "  042", "%5.3d",  42)
	// check(t, "  042", "%05.3d", 42)
	// check(t, " -042", "%5.3d",  -42)
	// check(t, " -042", "%05.3d", -42)

	// check(t, "0x0000ff", "%#08x", u64(255))
}

// The byte count `wprint*` returns covers every byte written
@(test)
test_fmt_bytes_written :: proc(t: ^testing.T) {
	Point :: struct {
		x, y: int,
	}
	Flags :: bit_field u8 {
		a: u8 | 4,
		b: u8 | 4,
	}

	p := Point{3, 4}
	m := map[string]int{"a" = 1, "b" = 2}
	defer delete(m)
	nil_data := transmute([]int)runtime.Raw_Slice{nil, 2}

	check_count(t, "%v",  Point{1, 2})
	check_count(t, "%v",  Flags{a = 1, b = 2})
	check_count(t, "%v",  &p)
	check_count(t, "%v",  m)
	check_count(t, "%#v", m)
	check_count(t, "%v",  nil_data)
	check_count(t, "%v",  []any{nil, 1})
	check_count(t, "%v",  typeid_of(#soa[2]Point))
}

@(private)
check_count :: proc(t: ^testing.T, format: string, args: ..any, loc := #caller_location) {
	sb := strings.builder_make(context.temp_allocator)
	n := fmt.wprintf(strings.to_writer(&sb), format, ..args)
	testing.expectf(t, n == strings.builder_len(sb), "(%q, %v): counted %v bytes of %q", format, args, n, strings.to_string(sb), loc = loc)
}

@(private)
check :: proc(t: ^testing.T, exp: string, format: string, args: ..any, loc := #caller_location) {
	got := fmt.tprintf(format, ..args)
	testing.expectf(t, got == exp, "(%q, %v): %q != %q", format, args, got, exp, loc = loc)
}

@(private="file")
Test_Tuple :: struct {
	q: quaternion256,
	expected_normal: string,
	expected_with_plus: string,
}

@(test)
test_quaternion_with_padding :: proc(t: ^testing.T) {
	quaternions := []Test_Tuple {
		{ +1+1i+1j+1k, "  1.000+  1.000i+  1.000j+  1.000k", " +1.000  +1.000i  +1.000j  +1.000k" },
		{ +1+1i+1j-1k, "  1.000+  1.000i+  1.000j  -1.000k", " +1.000  +1.000i  +1.000j  -1.000k" },
		{ +1+1i-1j+1k, "  1.000+  1.000i  -1.000j+  1.000k", " +1.000  +1.000i  -1.000j  +1.000k" },
		{ +1+1i-1j-1k, "  1.000+  1.000i  -1.000j  -1.000k", " +1.000  +1.000i  -1.000j  -1.000k" },
		{ +1-1i+1j+1k, "  1.000  -1.000i+  1.000j+  1.000k", " +1.000  -1.000i  +1.000j  +1.000k" },
		{ +1-1i+1j-1k, "  1.000  -1.000i+  1.000j  -1.000k", " +1.000  -1.000i  +1.000j  -1.000k" },
		{ +1-1i-1j+1k, "  1.000  -1.000i  -1.000j+  1.000k", " +1.000  -1.000i  -1.000j  +1.000k" },
		{ +1-1i-1j-1k, "  1.000  -1.000i  -1.000j  -1.000k", " +1.000  -1.000i  -1.000j  -1.000k" },
		{ -1+1i+1j+1k, " -1.000+  1.000i+  1.000j+  1.000k", " -1.000  +1.000i  +1.000j  +1.000k" },
		{ -1+1i+1j-1k, " -1.000+  1.000i+  1.000j  -1.000k", " -1.000  +1.000i  +1.000j  -1.000k" },
		{ -1+1i-1j+1k, " -1.000+  1.000i  -1.000j+  1.000k", " -1.000  +1.000i  -1.000j  +1.000k" },
		{ -1+1i-1j-1k, " -1.000+  1.000i  -1.000j  -1.000k", " -1.000  +1.000i  -1.000j  -1.000k" },
		{ -1-1i+1j+1k, " -1.000  -1.000i+  1.000j+  1.000k", " -1.000  -1.000i  +1.000j  +1.000k" },
		{ -1-1i+1j-1k, " -1.000  -1.000i+  1.000j  -1.000k", " -1.000  -1.000i  +1.000j  -1.000k" },
		{ -1-1i-1j+1k, " -1.000  -1.000i  -1.000j+  1.000k", " -1.000  -1.000i  -1.000j  +1.000k" },
		{ -1-1i-1j-1k, " -1.000  -1.000i  -1.000j  -1.000k", " -1.000  -1.000i  -1.000j  -1.000k" },
		{ quaternion(real = math.INF_F64,    imag =  math.INF_F64,   jmag =  math.INF_F64,   kmag =  math.INF_F64),   "   +Inf    +Infi    +Infj    +Infk",                         "   +Inf    +Infi    +Infj    +Infk" },
		{ quaternion(real = -math.INF_F64,   imag = -math.INF_F64,   jmag = -math.INF_F64,   kmag = -math.INF_F64),   "   -Inf    -Infi    -Infj    -Infk",                         "   -Inf    -Infi    -Infj    -Infk" },
		{ quaternion(real = math.nan_f64(),  imag =  math.nan_f64(), jmag =  math.nan_f64(), kmag =  math.nan_f64()), "    NaN+    NaNi+    NaNj+    NaNk",                         "    NaN+    NaNi+    NaNj+    NaNk" },
		{ quaternion(real = 0,               imag =  0,              jmag =  0,              kmag =  0),              "  0.000+  0.000i+  0.000j+  0.000k",                         " +0.000  +0.000i  +0.000j  +0.000k" },
		{ quaternion(real = -0.0,            imag = -0.0,            jmag = -0.0,            kmag = -0.0),            " -0.000  -0.000i  -0.000j  -0.000k",                         " -0.000  -0.000i  -0.000j  -0.000k" },
		{ quaternion(real = 99999999.9,      imag =  99999999.9,     jmag =  99999999.9,     kmag =  99999999.9),     "99999999.900+99999999.900i+99999999.900j+99999999.900k",     "+99999999.900 +99999999.900i +99999999.900j +99999999.900k" },
		{ quaternion(real = -99999999.9,     imag = -99999999.9,     jmag = -99999999.9,     kmag = -99999999.9),     "-99999999.900 -99999999.900i -99999999.900j -99999999.900k", "-99999999.900 -99999999.900i -99999999.900j -99999999.900k" },
	}
	for tuple in quaternions {
		{
			candidate := fmt.tprintf("% 7f", tuple.q)
			testing.expect_value(t, candidate, tuple.expected_normal)
		}
		{
			candidate := fmt.tprintf("% +7f", tuple.q)
			testing.expect_value(t, candidate, tuple.expected_with_plus)
		}
		log.debugf("% 7f", tuple.q)
	}
}

@(test)
test_complex_quaternion_padding_flags :: proc(t: ^testing.T) {
	q := quaternion256(1+1i-1j+1k)
	check(t, "   1.000+   1.000i   -1.000j+   1.000k", "% 8f", q)
	check(t, "1.000  +1.000  i -1.000 j+1.000  k",     "%-7f", q)
	check(t, "001.000+001.000i -01.000j+001.000k",     "%07f", q)
	check(t, "  1.000  -1.000i",                       "%7f",  complex128(1-1i))
	inf, nan := math.inf_f64(1), math.nan_f64()
	check(t, "   +Inf+    NaNi    -Infj+001.000k",     "%07f", quaternion(real = inf, imag = nan, jmag = -inf, kmag = 1))
}

@(test)
test_complex128_hex :: proc(t: ^testing.T) {
	// This is an edge case because normally, fmt_float would disable the `+` sign.
	testing.expect_value(t, fmt.tprintf("%+h", complex128(+1+1i)), "0h3ff0000000000000+0h3ff0000000000000i")
}

@(test)
test_quaternion256_hex :: proc(t: ^testing.T) {
	// This is an edge case because normally, fmt_float would disable the `+` sign.
	testing.expect_value(t, fmt.tprintf("%+h", quaternion256(+1+1i-1j+1k)), "0h3ff0000000000000+0h3ff0000000000000i+0hbff0000000000000j+0h3ff0000000000000k")
}

@(test)
test_complex_quaternion_hex_lower_precision_hex :: proc(t: ^testing.T) {
	testing.expect_value(t, fmt.tprintf("%h", complex32(1+1i)), "0h3c00+0h3c00i")
	testing.expect_value(t, fmt.tprintf("%h", complex64(1+1i)), "0h3f800000+0h3f800000i")
	testing.expect_value(t, fmt.tprintf("%h", quaternion64(1+1i-1j+1k)), "0h3c00+0h3c00i+0hbc00j+0h3c00k")
	testing.expect_value(t, fmt.tprintf("%h", quaternion128(1+1i-1j+1k)), "0h3f800000+0h3f800000i+0hbf800000j+0h3f800000k")
}

@(test)
test_complex_quaternion_hex_nan :: proc(t: ^testing.T) {
	nan: f64 = 0h7ff8000000000001
	testing.expect_value(t, fmt.tprintf("%h", complex(1, nan)), "0h3ff0000000000000+0h7ff8000000000001i")
	testing.expect_value(t, fmt.tprintf("%H", complex(1, nan)), "0h3FF0000000000000+0h7FF8000000000001i")
	testing.expect_value(t, fmt.tprintf("%h", quaternion(real = 1, imag = 0, jmag = nan, kmag = -1)), "0h3ff0000000000000+0h0000000000000000i+0h7ff8000000000001j+0hbff0000000000000k")
}

// A failed allocation is reported, instead of a string with pieces missing.
@(test)
test_aprintf_allocation_failures :: proc(t: ^testing.T) {
	values := []int{1, 22, 333, 4444, 55555}
	want := "values: [1, 22, 333, 4444, 55555], text: a longer piece of text"
	for fail_at := 0; ; fail_at += 1 {
		fa: mem.Failing_Allocator
		mem.failing_allocator_init(&fa, context.allocator, fail_at)
		s, err := fmt.aprintf("values: %v, text: %s", values, "a longer piece of text", allocator = mem.failing_allocator(&fa))
		defer delete(s)
		if fa.count <= fail_at {
			testing.expect_value(t, err, nil)
			testing.expect_value(t, s, want)
			break
		}
		testing.expectf(t, err == .Out_Of_Memory && s == "", "allocation %d failed, got %q, %v", fail_at, s, err)
	}
	for fail_at := 0; ; fail_at += 1 {
		fa: mem.Failing_Allocator
		mem.failing_allocator_init(&fa, context.allocator, fail_at)
		cs, err := fmt.caprintf("values: %v, text: %s", values, "a longer piece of text", allocator = mem.failing_allocator(&fa))
		defer delete(cs)
		if fa.count <= fail_at {
			testing.expect_value(t, err, nil)
			testing.expect_value(t, string(cs), want)
			break
		}
		testing.expectf(t, err == .Out_Of_Memory && cs == nil, "allocation %d failed, got %q, %v", fail_at, cs, err)
	}
}
