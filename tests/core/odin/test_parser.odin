package test_core_odin_parser

import "base:runtime"

import "core:fmt"
import "core:log"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:strings"
import "core:testing"

SLIM_TESTS :: #config(ODIN_TEST_SLIM, false)

@test
test_parse_demo :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	pkg, ok := parser.parse_package_from_path(ODIN_ROOT + "examples/demo")

	testing.expect(t, ok, "parser.parse_package_from_path failed")

	for key, value in pkg.files {
		testing.expectf(t, value.syntax_error_count == 0, "%v should contain zero errors", key)
	}
}

@test
test_parse_bitfield :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	file := ast.File{
		fullpath = "test.odin",
		src = `
package main

Foo :: bit_field uint {}

Foo :: bit_field uint {hello: bool | 1}

Foo :: bit_field uint {
	hello: bool | 1 ` + "`fmt:\"-\"`" + `,
	hello: bool | 5,
}

// Hellope 1.
Foo :: bit_field uint {
	// Hellope 2.
	hello: bool | 1,
	hello: bool | 5, // Hellope 3.
}
		`,
	}

	p := parser.default_parser()

	p.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.errorf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	p.warn = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.warnf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	ok := parser.parse_file(&p, &file)
	testing.expect(t, ok, "bad parse")
	testing.expect(t, file.syntax_error_count == 0, "should contain zero errors")
}

@test
test_parse_struct_field_comments :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	expect_comments :: proc (t: ^testing.T, docs: ^ast.Comment_Group, expected: []string, loc := #caller_location) {
		if expected == nil {
			testing.expect_value(t, docs, nil, loc)
		} else {
			testing.expect(t, docs != nil, "comment should not be nil", loc=loc)
			testing.expect_value(t, len(docs.list), len(expected), loc)
			for tok, i in docs.list {
				testing.expect_value(t, tok.text, expected[i], loc)
			}
		}
	}

	file := ast.File{
		fullpath = "test.odin",
		src = `
package main

// foo doc
Foo :: struct {
	// doc1
	a: int, // c1
	b: int, // c2
	// not included

	// doc2
	// doc3
	c, d: int,  /* c3
c4 */

	e: struct {
	} // c5
	// not included
}

// not included

Bar :: struct {x, y: int /* c4 */} // after`,
	}

	p := parser.default_parser()

	p.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.errorf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	p.warn = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.warnf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	ok := parser.parse_file(&p, &file)

	testing.expect(t, ok, "bad parse")
	testing.expect(t, file.syntax_error_count == 0, "should contain zero errors")

	testing.expect_value(t, len(file.decls), 2)

	foo_decl := file.decls[0].derived.(^ast.Value_Decl)
	expect_comments(t, foo_decl.docs,    {"// foo doc"})
	expect_comments(t, foo_decl.comment, nil)

	foo := foo_decl.values[0].derived.(^ast.Struct_Type)
	testing.expect_value(t, len(foo.fields.list), 4)
	expect_comments(t, foo.fields.list[0].docs,    {"// doc1"})
	expect_comments(t, foo.fields.list[0].comment, {"// c1"})
	expect_comments(t, foo.fields.list[1].docs,    nil)
	expect_comments(t, foo.fields.list[1].comment, {"// c2"})
	expect_comments(t, foo.fields.list[2].docs,    {"// doc2", "// doc3"})
	expect_comments(t, foo.fields.list[2].comment, {"/* c3\nc4 */"})
	expect_comments(t, foo.fields.list[3].docs,    nil)
	expect_comments(t, foo.fields.list[3].comment, {"// c5"})

	bar_decl := file.decls[1].derived.(^ast.Value_Decl)
	expect_comments(t, bar_decl.docs,    nil)
	expect_comments(t, bar_decl.comment, {"// after"})

	bar := bar_decl.values[0].derived.(^ast.Struct_Type)
	testing.expect_value(t, len(bar.fields.list), 1)
	expect_comments(t, bar.fields.list[0].docs,    nil)
	expect_comments(t, bar.fields.list[0].comment, {"/* c4 */"})
}

// `#soa_split` is a struct field prefix, and not one for parameters
@test
test_parse_soa_split_field :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	file := ast.File{
		fullpath = "test.odin",
		src = `
package main

Foo :: struct {
	#soa_split pos: V,
	#subtype base:  B,
	plain:          int,
}`,
	}
	p := parser.default_parser()
	testing.expect(t, parser.parse_file(&p, &file), "bad parse")
	testing.expect_value(t, file.syntax_error_count, 0)

	foo := file.decls[0].derived.(^ast.Value_Decl).values[0].derived.(^ast.Struct_Type)
	testing.expect_value(t, foo.fields.list[0].flags, ast.Field_Flags{.Soa_Split})
	testing.expect_value(t, foo.fields.list[1].flags, ast.Field_Flags{.Subtype})
	testing.expect_value(t, foo.fields.list[2].flags, ast.Field_Flags{})

	param := ast.File{
		fullpath = "param.odin",
		src = `
package main

f :: proc(#soa_split v: V) {}`,
	}
	q := parser.default_parser()
	q.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {}
	parser.parse_file(&q, &param)
	testing.expect_value(t, param.syntax_error_count, 1)
}

@test
test_parse_matrix_major_order :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	file := ast.File{
		fullpath = "test.odin",
		src = `
package main

Row :: #row_major matrix[2, 3]f32
Col :: #column_major matrix[4, 5]f64
Plain :: matrix[6, 7]i32
`,
	}
	p := parser.default_parser()
	testing.expect(t, parser.parse_file(&p, &file), "bad parse")
	testing.expect_value(t, file.syntax_error_count, 0)

	row := file.decls[0].derived.(^ast.Value_Decl).values[0].derived.(^ast.Matrix_Type)
	col := file.decls[1].derived.(^ast.Value_Decl).values[0].derived.(^ast.Matrix_Type)
	plain := file.decls[2].derived.(^ast.Value_Decl).values[0].derived.(^ast.Matrix_Type)
	testing.expect_value(t, row.is_row_major, true)
	testing.expect_value(t, col.is_row_major, false)
	testing.expect_value(t, plain.is_row_major, false)
}

@test
test_parse_base_core_vendor :: proc(t: ^testing.T) {
	// Slim skips the whole tree: `test_parse_tree_constructs` reaches every parser and tokenizer line it does.
	if SLIM_TESTS {
		return
	}
	for root in ([]string{ODIN_ROOT + "base", ODIN_ROOT + "core", ODIN_ROOT + "vendor"}) {
		w := os.walker_create(root)
		defer os.walker_destroy(&w)

		for info in os.walker_walk(&w) {
			if info.type != .Directory {
				continue
			}
			if root == ODIN_ROOT + "base" && (info.name == "builtin" || info.name == "intrinsics") {
				// documentation in pseudo-syntax, e.g. `proc(values: ...)`
				continue
			}

			context.allocator = context.temp_allocator
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

			pkg, ok := parser.collect_package(info.fullpath)
			if !testing.expectf(t, ok, "%v could not be read", info.fullpath) {
				continue
			}

			// one file at a time, as a directory can hold other packages in `#+build ignore` files
			p := parser.default_parser()
			for path, file in pkg.files {
				parser.parse_file(&p, file)
				testing.expectf(t, file.syntax_error_count == 0, "%v should contain zero errors", path)
			}
		}

		path, err := os.walker_error(&w)
		testing.expectf(t, err == nil, "failed walking %v: %v", path, err)
	}
}

// The constructs only `test_parse_base_core_vendor` reached, each as the tree writes it.
@test
test_parse_tree_constructs :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	src := strings.concatenate({`
package main

@require foreign import "system:int64.lib"
@(require, private) import fmt_alias "core:fmt"
@(extra_linker_flags="-lfoo") foreign import libs { "system:a.lib", "system:b.lib" }
foreign import more {
	"system:c.lib",
	"system:d.lib",
}

foreign { f0 :: proc() --- }
foreign libs { f1 :: proc "c" (rawptr, ^u64) -> i32 --- }
foreign more {
	f2 :: proc(int, ..int) ---;
	when CONFIG == 1 {
		f3 :: proc() -> typeid ---
	}
}

#assert(size_of(int) >= 4)
CONFIG :: #config(CONFIG, 1)
FILE :: #file
π :: 3.14159

Matrix     :: #row_major matrix[4, 4]f32
Equal_Proc :: distinct proc "contextless" (rawptr, rawptr) -> bool
Callback   :: #type proc "c" () -> !
when size_of(rawptr) == 8 {
	when CONFIG == 1 { Bits :: u64 } else { Bits :: u32 }
}

S     :: struct #all_or_none #min_field_align(4) #max_field_align(8) { a: int }
U     :: union #no_nil {
	int,
	f32,
}
V     :: union #shared_nil { ^int, ^f32 }
Soa   :: #soa[dynamic; 4]S
Fixed :: [dynamic; 4]int
Vec   :: #simd[4]f32
group :: proc{f0, f1 where CONFIG == 1}
lines :: proc{
	f0,
	f1,
}

generic :: proc(a: proc(), b: [^]int, c: [dynamic]int, d: bit_set[0..<8], e: map[int]int, f: matrix[2, 2]f32, T: typeid, args: ..int) {}

lookup :: proc(m: map[int]int, k: int) -> (int, bool) #optional_ok #no_bounds_check {
	return m[k]
}

alloc :: proc() -> (int, Allocator_Error) #optional_allocator_error {
	return 0, nil
}

udiv :: asm(u1, u0, v: u64) -> (q, r: u64) [
	u0 -> q = %rax,
	u1 -> r = %rdx,
] {
	div v
}

body :: proc(arr: []int, m: map[string]int, o: ^Obj) -> (int, bool) {
	x: int = ---
	x %= 3; x %%= 3; x *= 2; x ~= 1; x /= 2; x <<= 1; x >>= 1; x &~= 1; x &= 1; x |= 1
	x = x %% 3 << 1 >> 1
	n := size_of(proc())
	r := '\u00e9'
	ok := true
	ok &&= x > 0
	ok ||= x < 0
	ok = ok || x == 0
	y := 0b1010 + 0o17 + 0xAB + 1.5e+3 + 0h3f80_0000
	s := "\101\x41\u0041\U0001F600"
	q := """a \"quoted\" line"""
	w := x \
		+ 1
	#no_bounds_check { x = arr[0] }
	#no_type_assert { }
	#force_inline helper()
	#force_no_inline helper()
	v1 := #force_inline helper() or_return
	v2 := #force_inline (helper())
	fp := #force_inline proc() {}
	pa := #partial [E]int{.A = 1}
	ac: f32 = auto_cast x
	o->method()
	ce := #caller_expression
	for first := true; key, val in m {}
	for i := 0; i < 4; i += 1 {}
	for i := 0; ; i += 1 { break }
	for i := 0; !ok; i += 1 {}
	#reverse for e in arr {}
	#unroll for i in 0..<4 {}
	blk: {}
	cond: if ok {}
	sw: switch x {}
	outer: for e in arr {}
	rev: #reverse for e in arr {}
	switch z := x; z {}
	switch z := x; {}
	return x, ok
}
`, "// a line comment ending in CRLF\r\n"})

	file := ast.File{src = src, fullpath = "constructs.odin"}
	p := parser.default_parser()
	testing.expect(t, parser.parse_file(&p, &file), "bad parse")
	testing.expect_value(t, file.syntax_error_count, 0)
}

@test
test_parse_error_recovery :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	decl_name :: proc(stmt: ^ast.Stmt) -> string {
		if vd, ok := stmt.derived.(^ast.Value_Decl); ok && len(vd.names) > 0 {
			if id, id_ok := vd.names[0].derived.(^ast.Ident); id_ok {
				return id.name
			}
		}
		return ""
	}

	// each is left unfinished above a declaration, which must survive along with everything after it
	Case :: struct {
		name, src: string,
		errors:    int,
	}
	cases := []Case{
		{"if, no condition",                   "\tif",                                      2},
		{"if, no body",                        "\tif pokemon.x > 0",                        1},
		{"if, `{` deleted",                    "\tif pokemon.x > 0\n\t\tfoo()\n\t}",        1},
		{"if, condition and `{` deleted",      "\tif\n\t\tfoo()\n\t}",                     1},
		{"when, no condition",                 "\twhen",                                    2},
		{"for, no condition",                  "\tfor",                                     1},
		{"for in, no expression",              "\tfor x in",                                2},
		{"for, no body",                       "\tfor i := 0; i < 10; i += 1",              1},
		{"for, `{` deleted",                   "\tfor i in 0..<3\n\t\tfoo()\n\t}",          1},
		{"switch, no tag",                     "\tswitch",                                  1},
		{"switch, no body",                    "\tswitch pokemon",                          1},
		{"switch, `{` deleted",                "\tswitch e\n\tcase .A:\n\t\tfoo()\n\t}",    1},
		{"switch, tag and `{` deleted",        "\tswitch\n\tcase .A:\n\t\tfoo()\n\t}",      1},
		{"selector, no field",                 "\tpokemon.",                                1},
		{"selector chain, no field",           "\tpokemon.a.",                              1},
		{"arrow, no field",                    "\tpokemon->",                               1},
		{"selector in call, no field",         "\tfoo(pokemon.)",                           1},
		{"return, selector no field",          "\treturn pokemon.",                         1},
		{"call, unclosed",                     "\tfoo(",                                    1},
		{"call, unclosed after an argument",   "\tfoo(pokemon, ",                           1},
		{"call, unclosed before `}`",          "\tif true {\n\t\tfoo(pokemon,\n\t}",        1},
		{"assign, no value",                   "\tx := ",                                   1},
		{"assign, no value before `}`",        "\tif true {\n\t\tx := \n\t}",               1},
		{"binary, no right-hand side",         "\ty := pokemon +",                          1},
		{"compound literal, unclosed",         "\tz := Snorlax{",                           1},
		{"compound literal, `{` deleted",      "\tz := []Snorlax\n\t\tSnorlax{},\n\t\tSnorlax{},\n\t}", 1},
		{"compound literal, `{` deleted, one", "\tz := Snorlax\n\t\ta = 1\n\t}",           1},
		{"return, literal `{` deleted",        "\treturn Snorlax\n\t\ta = 1,\n\t}",        1},
		{"index, unclosed",                    "\tw := arr[",                               2},
	}

	for c in cases {
		src := strings.concatenate({
			"package p\n\ntest :: proc() {\n\tpokemon: Snorlax\n",
			c.src,
			"\n\tSnorlax :: struct {}\n\tafter_local := 1\n}\n\nafter :: proc() {}\n",
		})
		file := ast.File{src = src, fullpath = c.name}
		p := parser.default_parser()
		p.err = nil
		parser.parse_file(&p, &file)

		testing.expectf(t, file.syntax_error_count == c.errors, "%s: expected %d errors, got %d", c.name, c.errors, file.syntax_error_count)
		if !testing.expectf(t, len(file.decls) == 2 && decl_name(file.decls[1]) == "after", "%s: the procedure after it did not survive", c.name) {
			continue
		}
		test := file.decls[0].derived.(^ast.Value_Decl).values[0].derived.(^ast.Proc_Lit).body.derived.(^ast.Block_Stmt)
		n := len(test.stmts)
		testing.expectf(t, n >= 2 && decl_name(test.stmts[n-2]) == "Snorlax" && decl_name(test.stmts[n-1]) == "after_local", "%s: the declarations after it did not survive", c.name)
	}
}

@test
test_parse_error_recovery_unclosed_block :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	// a declaration starting a line ends the blocks left unclosed in the procedure above it
	sources := []string{
		"package p\n\ntest :: proc() {\n\tif x {\n\t\tfoo()\n}\n\nafter :: proc() {}\n",
		"package p\n\ntest :: proc() -> Foo {\n\treturn Foo{a = 1, b =\n}\n\n@(require_results)\nafter :: proc() -> int { return 0 }\n",
	}
	for src, i in sources {
		file := ast.File{src = src, fullpath = "test"}
		p := parser.default_parser()
		p.err = nil
		parser.parse_file(&p, &file)

		if !testing.expectf(t, len(file.decls) == 2, "source %d: expected 2 declarations, got %d", i, len(file.decls)) {
			continue
		}
		vd, ok := file.decls[1].derived.(^ast.Value_Decl)
		testing.expectf(t, ok && vd.names[0].derived.(^ast.Ident).name == "after", "source %d: the procedure after it did not survive", i)
	}

	// the blocks left unclosed all end at the same declaration, which is reported once
	src := "package p\n\ntest :: proc() {\n\tif x {\n\t\tif y {\n\t\t\tfoo()\n}\n\nafter :: proc() {}\n"
	file := ast.File{src = src, fullpath = "test"}
	p := parser.default_parser()
	p.err = nil
	parser.parse_file(&p, &file)

	testing.expect_value(t, file.syntax_error_count, 1)
	testing.expect_value(t, len(file.decls), 2)
}

@test
test_parse_unindented_decls :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	// a declaration starting a line in a block that is closed later is only unindented
	src := "package p\n\ntest :: proc() {\n\t{\nHellope :: \"Hellope\"\nx := 1\n@(static) y := 2\n\t}\n}\n"
	file := ast.File{src = src, fullpath = "test"}
	p := parser.default_parser()
	p.err = nil
	parser.parse_file(&p, &file)

	testing.expect_value(t, file.syntax_error_count, 0)
	testing.expect_value(t, len(file.decls), 1)
}

@test
test_parse_error_recovery_case_clause :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	// an unfinished `case .` must not take the next clause
	src := `package p

test :: proc() {
	switch e {
	case .
	case .A, .B:
	}
}
`
	file := ast.File{src = src, fullpath = "test"}
	p := parser.default_parser()
	p.err = nil
	parser.parse_file(&p, &file)

	testing.expect_value(t, file.syntax_error_count, 2)
	test := file.decls[0].derived.(^ast.Value_Decl).values[0].derived.(^ast.Proc_Lit).body.derived.(^ast.Block_Stmt)
	sw := test.stmts[0].derived.(^ast.Switch_Stmt)
	clauses := sw.body.derived.(^ast.Block_Stmt).stmts
	if !testing.expect_value(t, len(clauses), 2) {
		return
	}
	first  := clauses[0].derived.(^ast.Case_Clause)
	second := clauses[1].derived.(^ast.Case_Clause)
	testing.expect_value(t, len(first.list), 1)
	testing.expect_value(t, first.list[0].derived.(^ast.Implicit_Selector_Expr).field.name, "_")
	testing.expect_value(t, len(second.list), 2)
}

@test
test_parse_multiline_ternary :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	file := ast.File{
		fullpath = "test.odin",
		src = `
package main

my_func :: proc (cond: bool, a: string, b: string) -> string {
    out := (
        cond
        ? a
        : b
    )
    return out
}
		`,
	}

	p := parser.default_parser()

	p.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.errorf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	p.warn = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.warnf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	ok := parser.parse_file(&p, &file)
	testing.expect(t, ok, "bad parse")
	testing.expect(t, file.syntax_error_count == 0, "should contain zero errors")
}


@test
test_parse_multiline_ternary_infix_with_comment :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	file := ast.File{
		fullpath = "test.odin",
		src = `
			package main

			my_func :: proc (cond: bool, a: string, b: string) -> string {
					out := (
							cond
							? a // This is a comment!
							: b
					)
					return out
			}
		`,
	}

	p := parser.default_parser()

	p.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.errorf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	p.warn = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.warnf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	ok := parser.parse_file(&p, &file)
	testing.expect(t, ok, "bad parse")
	testing.expect(t, file.syntax_error_count == 0, "should contain zero errors")
}

@test
test_parse_ternary_if_statements_with_comment :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	file := ast.File{
		fullpath = "test.odin",
		src = `
			package main

			my_func :: proc (cond: bool, a: string, b: string) -> string {
					out := (
							cond
							if a // This is a comment!
							else b
					)
					return out
			}
		`,
	}

	p := parser.default_parser()

	p.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.errorf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	p.warn = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.warnf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	ok := parser.parse_file(&p, &file)
	testing.expect(t, ok, "bad parse")
	testing.expect(t, file.syntax_error_count == 0, "should contain zero errors")
}

@test
test_parse_ternary_after_line_continuation :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	file := ast.File{
		fullpath = "test.odin",
		src = `
package main

my_func :: proc(cond: bool) -> int {
	a := 1 \
		if cond else 2
	b := 3 \
		when ODIN_DEBUG else 4
	c := a
	if c > 0 {
		c = b
	}
	return c
}
		`,
	}

	p := parser.default_parser()

	p.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.errorf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	p.warn = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.warnf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	ok := parser.parse_file(&p, &file)
	testing.expect(t, ok, "bad parse")
	testing.expect_value(t, file.syntax_error_count, 0)

	proc_lit := file.decls[0].derived.(^ast.Value_Decl).values[0].derived.(^ast.Proc_Lit)
	body := proc_lit.body.derived.(^ast.Block_Stmt)
	testing.expect_value(t, len(body.stmts), 5)
	_, a_ternary := body.stmts[0].derived.(^ast.Value_Decl).values[0].derived.(^ast.Ternary_If_Expr)
	_, b_ternary := body.stmts[1].derived.(^ast.Value_Decl).values[0].derived.(^ast.Ternary_When_Expr)
	_, if_stmt   := body.stmts[3].derived.(^ast.If_Stmt)
	testing.expect(t, a_ternary, "`if` after a line continuation should continue the ternary")
	testing.expect(t, b_ternary, "`when` after a line continuation should continue the ternary")
	testing.expect(t, if_stmt, "`if` on the line after an expression should start an if statement")
}

@test
test_parse_multiline_triple_quoted_string :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	file := ast.File{
		fullpath = "test.odin",
		src = `
			package main

			my_func :: proc (cond: bool, a: string, b: string) -> string {
					_ := "Usual string"
					out := """
						This is a
						multiline string
					"""
					return out
			}
		`,
	}

	p := parser.default_parser()

	p.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.errorf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	p.warn = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.warnf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	ok := parser.parse_file(&p, &file)
	testing.expect(t, ok, "bad parse")
	testing.expect(t, file.syntax_error_count == 0, "should contain zero errors")
}

@test
test_parse_multiline_triple_ticked_string :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	file := ast.File{
		fullpath = "test.odin",
		src = """
			package main

			my_func :: proc (cond: bool, a: string, b: string) -> string {
					_ := `Usual raw string`
					out := ```
						This is a
						multiline raw string
					```
					return out
			}
		""",
	}

	p := parser.default_parser()

	p.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.errorf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	p.warn = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		message := fmt.tprintf(format, ..args)
		log.warnf("%s(%d:%d): %s", pos.file, pos.line, pos.column, message)
	}

	ok := parser.parse_file(&p, &file)
	testing.expect(t, ok, "bad parse")
	testing.expect(t, file.syntax_error_count == 0, "should contain zero errors")
}

@test
test_parse_asm_keyword_mnemonic :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	file := ast.File{
		fullpath = "test.odin",
		src = `
package main

read :: asm(port: u16) -> (r: u8, s: u8) [port = %dx, r = %al, #volatile] {
	in
	mov s, %al
	in // with a comment
	mov s, %al
	in %al, %dx
}
		`,
	}

	p := parser.default_parser()
	p.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		log.errorf("%s(%d:%d): %s", pos.file, pos.line, pos.column, fmt.tprintf(format, ..args))
	}

	ok := parser.parse_file(&p, &file)
	testing.expect(t, ok, "bad parse")
	testing.expect_value(t, file.syntax_error_count, 0)
	if !ok || file.syntax_error_count != 0 {
		return
	}

	decl := file.decls[0].derived_stmt.(^ast.Value_Decl)
	tmpl := decl.values[0].derived_expr.(^ast.Asm_Template)
	operand_counts: [dynamic]int
	for stmt in tmpl.instructions {
		append(&operand_counts, len(stmt.derived_stmt.(^ast.Asm_Instruction).operands))
	}
	testing.expect_value(t, fmt.tprint(operand_counts[:]), "[0, 2, 0, 2, 2]")
}

@test
test_parse_unroll :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	file := ast.File{
		fullpath = "test.odin",
		src = `
package main

main :: proc() {
	for x in arr {}
	#unroll for x, i in arr {}
	outer: #unroll(4, tail=.Unrolled) for &x, i, lane in s {
		break outer
	}
	#unroll(1) for i := 0; i < n; i += 1 {}
	inner: #unroll(N) for {}
}`,
	}
	p := parser.default_parser()
	p.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {
		log.errorf("%s(%d:%d): %s", pos.file, pos.line, pos.column, fmt.tprintf(format, ..args))
	}
	testing.expect(t, parser.parse_file(&p, &file), "bad parse")
	testing.expect_value(t, file.syntax_error_count, 0)
	if file.syntax_error_count != 0 {
		return
	}

	stmts := file.decls[0].derived_stmt.(^ast.Value_Decl).values[0].derived_expr.(^ast.Proc_Lit).body.derived_stmt.(^ast.Block_Stmt).stmts

	plain := stmts[0].derived_stmt.(^ast.Range_Stmt)
	testing.expect(t, !plain.unroll && plain.pos.column == plain.for_pos.column)

	full := stmts[1].derived_stmt.(^ast.Range_Stmt)
	testing.expect(t, full.unroll && full.pos.column < full.for_pos.column)
	testing.expect_value(t, len(full.unroll_args), 0)
	testing.expect_value(t, len(full.vals), 2)

	n := stmts[2].derived_stmt.(^ast.Range_Stmt)
	testing.expect(t, n.unroll)
	testing.expect_value(t, n.label.derived_expr.(^ast.Ident).name, "outer")
	testing.expect_value(t, len(n.unroll_args), 2)
	testing.expect_value(t, n.unroll_args[1].derived_expr.(^ast.Field_Value).field.derived_expr.(^ast.Ident).name, "tail")
	testing.expect_value(t, len(n.vals), 3)
	testing.expect_value(t, n.vals[0].derived_expr.(^ast.Unary_Expr).op.kind, tokenizer.Token_Kind.And)

	c := stmts[3].derived_stmt.(^ast.For_Stmt)
	testing.expect_value(t, len(c.unroll_args), 1)
	testing.expect(t, c.init != nil && c.pos.column < c.for_pos.column)

	inner := stmts[4].derived_stmt.(^ast.For_Stmt)
	testing.expect_value(t, inner.label.derived_expr.(^ast.Ident).name, "inner")
	testing.expect_value(t, len(inner.unroll_args), 1)

	bad := ast.File{
		fullpath = "bad.odin",
		src = `
package main

main :: proc() {
	#unroll for i := 0; i < 3; i += 1 {}
	#reverse #unroll for x in s {}
}`,
	}
	q := parser.default_parser()
	q.err = proc(pos: tokenizer.Pos, format: string, args: ..any) {}
	parser.parse_file(&q, &bad)
	testing.expect_value(t, bad.syntax_error_count, 2)
}
