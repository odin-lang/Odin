package test_core_odin_parser

import "base:runtime"

import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:strings"
import "core:testing"

@test
test_tokenize_like_compiler :: proc(t: ^testing.T) {
	Token :: struct {
		kind: tokenizer.Token_Kind,
		text: string,
	}
	Case :: struct {
		src:    string,
		tokens: []Token,
		errors: int,
	}
	cases := []Case{
		// a prefixed integer takes every hexadecimal digit, then checks them against its base
		{"0b102",        {{.Integer, "0b102"}},                                                1},
		{"0b1e5",        {{.Integer, "0b1e5"}},                                                1},
		{"0o9",          {{.Integer, "0o9"}},                                                  1},
		{"0x_",          {{.Integer, "0x_"}},                                                  1},
		{"0z1b",         {{.Integer, "0z1b"}},                                                 0},
		{"0d1e5",        {{.Integer, "0d1e5"}},                                                0},
		{"0d1e",         {{.Integer, "0d1e"}},                                                 1},

		// and ends there: no fraction, exponent, or imaginary suffix
		{"0b1i",         {{.Integer, "0b1"}, {.Ident, "i"}},                                   0},
		{"0x1i",         {{.Integer, "0x1"}, {.Ident, "i"}},                                   0},
		{"0h3c00i",      {{.Float, "0h3c00"}, {.Ident, "i"}},                                  0},
		{"0x1.5",        {{.Integer, "0x1"}, {.Float, ".5"}},                                  0},
		{"0b1.e5",       {{.Integer, "0b1"}, {.Period, "."}, {.Ident, "e5"}},                  0},
		{"0x10..<0x20",  {{.Integer, "0x10"}, {.Range_Half, "..<"}, {.Integer, "0x20"}},       0},
		{".5i5",         {{.Imag, ".5i"}, {.Integer, "5"}},                                    0},
		{"1.5e+3i",      {{.Imag, "1.5e+3i"}},                                                 0},

		// an exponent takes underscores and needs a decimal digit
		{"1e+_5",        {{.Float, "1e+_5"}},                                                  0},
		{"1.0e_5",       {{.Float, "1.0e_5"}},                                                 0},
		{"1e_",          {{.Float, "1e_"}},                                                    1},
		{"1e5f",         {{.Float, "1e5f"}},                                                   1},

		// escapes allow surrogate halves but not code points past U+10FFFF
		{`"\uD800"`,     {{.String, `"\uD800"`}},                                              0},
		{`'\uDFFF'`,     {{.Rune, `'\uDFFF'`}},                                                0},
		{`"\U00110000"`, {{.String, `"\U00110000"`}},                                          1},
	}

	for c in cases {
		tok: tokenizer.Tokenizer
		tokenizer.init(&tok, c.src, "test", nil)

		got: [dynamic]Token
		defer delete(got)
		for {
			token := tokenizer.scan(&tok)
			if token.kind == .EOF {
				break
			}
			append(&got, Token{token.kind, token.text})
		}

		same := len(got) == len(c.tokens)
		for token, i in got {
			same &&= token == c.tokens[i]
		}
		testing.expectf(t, same, "%s: expected tokens %v, got %v", c.src, c.tokens, got[:])
		testing.expectf(t, tok.error_count == c.errors, "%s: expected %d errors, got %d", c.src, c.errors, tok.error_count)
	}
}

// Each source is accepted or rejected as `odin check` does.
@test
test_parse_like_compiler :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	Case :: struct {
		name: string,
		src:  string,
		ok:   bool,
	}
	cases := []Case{
		// field lists
		{"default value before a field",     "f :: proc(a = 1, x: int) {}",                        false},
		{"`!` in a parameter list",          "f :: proc(a! b: int) {}",                            false},
		{"unknown parameter directive",      "f :: proc(x: #align int) {}",                        false},
		{"two parameter types",              "f :: proc(i: int int) {}",                           false},
		{"comma before a colon",             "f :: proc(a, : int) {}",                             false},
		{"newline between fields",           "S :: struct { a: int\n\tb: int }",                   false},
		{"newline between parameters",       "S :: struct($T: typeid\n\t$N: int) {}",              false},
		{"newline before `}`",               "S :: struct {\n\ta: int,\n\tb: int\n}",              true},
		{"newline before `)`",               "f :: proc(\n\ta: int,\n\tb: int\n) {}",              true},

		// directives
		{"unknown directive",                "x := #foo",                                          false},
		{"unknown directive and an operand", "x := #foo 1",                                        false},
		{"#branch_location",                 "f :: proc() { defer { x := #branch_location; _ = x } }", true},
		{"#no_bounds_check on an operand",   "f :: proc() { y := 1; x := #no_bounds_check y; _ = x }", false},
		{"#no_bounds_check on a call",       "g :: proc() {}\nf :: proc() { #no_bounds_check g() }", false},
		{"#no_bounds_check on a constant",   "f :: proc() { #no_bounds_check X :: 1 }",            false},
		{"#no_bounds_check twice",           "f :: proc() { #no_bounds_check #no_bounds_check x := 1; _ = x }", false},
		{"#bounds_check and #no_bounds_check", "f :: proc() { #bounds_check #no_bounds_check {} }", false},
		{"unknown statement directive",      "f :: proc() { #foo x := 1; _ = x }",                 false},
		{"#define",                          "#define X 1",                                        false},
		{"#relative",                        "T :: #relative(i32) ^int",                           false},
		{"#row_major on a value",            "x :: 1\ny :: #row_major x",                          false},
		{"#must_tail",                       "g :: proc \"c\" () -> int { return 1 }\nf :: proc \"c\" () -> int { return #must_tail g() }", true},
		{"state directives on statements", `f :: proc(a: []int) -> int {
	x: int
	#no_bounds_check { x = a[0] }
	#no_bounds_check x = a[0]
	#no_bounds_check y := a[0]
	#no_bounds_check if true {}
	#no_bounds_check when true {}
	#no_bounds_check for {}
	#no_bounds_check for e in a {}
	#no_bounds_check loop: for {}
	#no_bounds_check switch x {}
	#no_bounds_check defer {}
	#no_type_assert z := x
	_ = y; _ = z
	#no_bounds_check return a[0]
}`, true},
		{"#row_major and #column_major", `M :: #row_major matrix[2, 2]f32
f :: proc() {
	m: map[#row_major matrix[2, 2]f32]int
	m[#row_major matrix[2, 2]f32{1, 2, 3, 4}] = 1
	n := #row_major matrix[2, 2]f32{1, 2, 3, 4} + #row_major matrix[2, 2]f32{}
	c := #column_major matrix[2, 2]f32{}
	_, _ = n, c
}`, true},

		// procedure tags
		{"unknown procedure tag",            "f :: proc() #foo {}",                                false},
		{"procedure tag twice",              "f :: proc() -> (int, bool) #optional_ok #optional_ok { return 1, true }", false},
		{"#require_results tag",             "f :: proc() -> int #require_results { return 1 }",   false},
		{"tag on a procedure type",          "T :: proc() -> (int, bool) #optional_ok",            false},
		{"where on a procedure type",        "T :: proc($N: int) where N > 0",                     false},
		{"do body",                          "f :: proc() do return",                              false},
		{"#type_assert and #no_type_assert", "f :: proc() #type_assert {}\ng :: proc() #no_type_assert {}", true},

		// file scope
		{"directive before import",          "#row_major import \"core:fmt\"",                     false},
		{"using import",                     "using import \"core:fmt\"",                          false},
		{"import in a when",                 "when true { import \"core:fmt\" }",                  false},
		{"expression",                       "x := 1\nx",                                          false},
		{"call",                             "g :: proc() {}\ng()",                                false},
		{"block",                            "{}",                                                 false},
		{"using",                            "S :: struct { a: int }\ns: S\nusing s",              false},
		{"call in a when",                   "g :: proc() {}\nwhen true { g() }",                  false},
		{"declarations", `import "core:fmt"
#assert(true)
when true {
	foreign import lib "system:c"
	X :: 1
} else when false {
	Y :: 2
} else {
	Z :: 3
}`, true},

		// expressions
		{"newline after `!`",                "f :: proc() { x := !\n\ttrue; _ = x }",              true},

		// literals, as the parser sees them
		{"binary digit",                     "x :: 0b102",                                         false},
		{"binary exponent",                  "x :: 0b1e5",                                         false},
		{"octal digit",                      "x :: 0o9",                                           false},
		{"hexadecimal without digits",       "x :: 0x_",                                           false},
		{"imaginary binary",                 "x :: 0b1i",                                          false},
		{"imaginary hexadecimal float",      "x :: 0h3c00i",                                       false},
		{"hexadecimal fraction",             "x :: 0x1.5",                                         false},
		{"digit after an imaginary",         "f :: proc() { x := .5i5 }",                          false},
		{"hexadecimal digit in an exponent", "x :: 1e5f",                                          false},
		{"exponent without digits",          "x :: 1e_",                                           false},
		{"escape past U+10FFFF",             `x :: "\U00110000"`,                                  false},
		{"underscore in an exponent",        "x :: 1e+_5\ny :: 1.0e_5",                            true},
		{"0d exponent",                      "x :: 0d1e5",                                         true},
		{"surrogate escape",                 `x :: "\uD800"` + "\n" + `y :: '\uDFFF'`,             true},
	}

	for c in cases {
		file := ast.File{src = strings.concatenate({"package p\n\n", c.src, "\n"}), fullpath = c.name}
		p := parser.default_parser()
		p.err  = nil
		p.warn = nil
		parser.parse_file(&p, &file)

		errors := file.syntax_error_count + p.tok.error_count
		if c.ok {
			testing.expectf(t, errors == 0, "%s: expected no errors, got %d", c.name, errors)
		} else {
			testing.expectf(t, errors > 0, "%s: expected an error", c.name)
		}
	}
}
