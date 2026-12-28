// The tokenizer (lexer) for `Odin` files, used to create tooling.
package odin_tokenizer

import "base:intrinsics"
import "core:fmt"
import "core:unicode"
import "core:unicode/utf8"

Error_Handler :: #type proc(pos: Pos, fmt: string, args: ..any)

Flag :: enum {
	Insert_Semicolon,
}
Flags :: distinct bit_set[Flag; u32]

Tokenizer :: struct {
	// Immutable data
	path: string,
	src:  string,
	err:  Error_Handler,

	flags: Flags,

	// Tokenizing state
	ch:          rune,
	offset:      int,
	read_offset: int,
	line_offset: int,
	line_count:  int,
	insert_semicolon: bool,
	line_continuation: enum {No_Continuation, Can_Continue, Continued},

	// Mutable data
	error_count: int,
}


Keyword_Hash_Entry :: struct {
	hash: u32,
	kind: Token_Kind,
	name: string,
}

KEYWORD_LUT_LEN  :: 1<<9
KEYWORD_LUT_MASK :: KEYWORD_LUT_LEN-1
Keyword_LUT      :: [KEYWORD_LUT_LEN]Keyword_Hash_Entry

global_keyword_lut: Keyword_LUT // protected by `_global_keyword_lut_spinlock`
_global_keyword_lut_initialized: bool // atomic
_global_keyword_lut_spinlock:    bool // atomic

@(synchronizes=.Acquire)
_global_keyword_spin_lock :: proc() {
	for intrinsics.atomic_exchange_explicit(&_global_keyword_lut_spinlock, true, .Acquire) {
		intrinsics.cpu_relax()
	}
}

@(synchronizes=.Release)
_global_keyword_spin_unlock :: proc() {
	intrinsics.atomic_store_explicit(&_global_keyword_lut_spinlock, false, .Release)
}

@(require_results)
keyword_hash :: proc(text: string) -> u32 #no_bounds_check {
	h := u32(0x811c9dc5)
	for i in 0..<len(text) {
		h = (h ~ u32(text[i])) * 0x01000193
	}
	return h
}

keyword_lut_init :: proc(lut: ^Keyword_LUT) -> bool {
	if lut == nil {
		return false
	}

	max_keyword_size := 0

	for kind in (Token_Kind.B_Keyword_Begin+Token_Kind(1))..<Token_Kind.B_Keyword_End {
		name := tokens[kind]

		max_keyword_size = max(max_keyword_size, len(name))

		hash := keyword_hash(name)

		entry := &lut[hash & KEYWORD_LUT_MASK]
		assert(entry.kind == .Invalid, name)
		entry.hash = hash
		entry.kind = kind
		entry.name = name
	}

	assert(max_keyword_size >  1)
	assert(max_keyword_size < 16)

	return true
}


init :: proc(t: ^Tokenizer, src: string, path: string, err: Error_Handler = default_error_handler) {
	t.src = src
	t.err = err
	t.ch = ' '
	t.offset = 0
	t.read_offset = 0
	t.line_offset = 0
	t.line_count = len(src) > 0 ? 1 : 0
	t.insert_semicolon = false
	t.error_count = 0
	t.path = path

	if !intrinsics.atomic_load(&_global_keyword_lut_initialized) {
		_global_keyword_spin_lock()
		if !intrinsics.atomic_load(&_global_keyword_lut_initialized) {
			ok := keyword_lut_init(&global_keyword_lut)
			intrinsics.atomic_store(&_global_keyword_lut_initialized, ok)
		}
		_global_keyword_spin_unlock()
	}

	advance_rune(t)
	if t.ch == utf8.RUNE_BOM {
		advance_rune(t)
	}
}

@(private)
offset_to_pos :: proc(t: ^Tokenizer, offset: int) -> Pos {
	line := t.line_count
	column := offset - t.line_offset + 1

	return Pos {
		file = t.path,
		offset = offset,
		line = line,
		column = column,
	}
}

default_error_handler :: proc(pos: Pos, msg: string, args: ..any) {
	fmt.eprintf("%s(%d:%d) ", pos.file, pos.line, pos.column)
	fmt.eprintf(msg, ..args)
	fmt.eprintf("\n")
}

error :: proc(t: ^Tokenizer, offset: int, msg: string, args: ..any) {
	pos := offset_to_pos(t, offset)
	if t.err != nil {
		t.err(pos, msg, ..args)
	}
	t.error_count += 1
}

read_rune :: proc (t: ^Tokenizer, offset := 0) -> (rune, int) {
	byte_offset := 0
	for i := 0 ; i <= offset; i += 1 {
		if t.read_offset + byte_offset >= len(t.src) {
			return 0, 0
		}
		r, w := rune(t.src[t.read_offset + byte_offset]), 1
		switch {
		case r == 0:
			error(t, t.offset, "illegal character NUL")
		case r >= utf8.RUNE_SELF:
			r, w = utf8.decode_rune_in_string(t.src[t.read_offset+byte_offset:])
			if r == utf8.RUNE_ERROR && w == 1 {
				error(t, t.offset, "illegal UTF-8 encoding")
			} else if r == utf8.RUNE_BOM && t.offset > 0 {
				error(t, t.offset, "illegal byte order mark")
			}
		}
		if i == offset {
			return r,w
		}
		byte_offset += w
	}
	
	return 0, 0
}

advance_rune :: proc(t: ^Tokenizer) {
	if t.read_offset < len(t.src) {
		t.offset = t.read_offset
		if t.ch == '\n' {
			t.line_offset = t.offset
			t.line_count += 1
		}
		r, w := read_rune(t)
		t.read_offset += w
		t.ch = r
	} else {
		t.offset = len(t.src)
		if t.ch == '\n' {
			t.line_offset = t.offset
			t.line_count += 1
		}
		t.ch = -1
	}
}

peek_rune :: proc(t: ^Tokenizer, offset := 0) -> rune {
	r, _ := read_rune(t, offset)
	return r
}

peek_byte :: proc(t: ^Tokenizer, offset := 0) -> byte {
	if t.read_offset+offset < len(t.src) {
		return t.src[t.read_offset+offset]
	}
	return 0
}

skip_whitespace :: proc(t: ^Tokenizer) {
	if t.insert_semicolon {
		for {
			switch t.ch {
			case ' ', '\t', '\r':
				advance_rune(t)
			case:
				return
			}
		}
	} else {
		for {
			switch t.ch {
			case ' ', '\t', '\r', '\n':
				advance_rune(t)
			case:
				return
			}
		}
	}
}

is_letter :: proc(r: rune) -> bool {
	if r < utf8.RUNE_SELF {
		switch r {
		case '_':
			return true
		case 'A'..='Z', 'a'..='z':
			return true
		}
	}
	return unicode.is_letter(r)
}
is_digit :: proc(r: rune) -> bool {
	if '0' <= r && r <= '9' {
		return true
	}
	return unicode.is_digit(r)
}


scan_comment :: proc(t: ^Tokenizer) -> string {
	offset := t.offset-1
	next := -1
	general: {
		if t.ch == '/' || t.ch == '!' { // // #! comments
			advance_rune(t)
			for t.ch != '\n' && t.ch >= 0 {
				advance_rune(t)
			}

			next = t.offset
			if t.ch == '\n' {
				next += 1
			}
			break general
		}

		/* style comment */
		advance_rune(t)
		nest := 1
		for t.ch >= 0 && nest > 0 {
			ch := t.ch
			advance_rune(t)
			if ch == '/' && t.ch == '*' {
				nest += 1
			}

			if ch == '*' && t.ch == '/' {
				nest -= 1
				advance_rune(t)
				next = t.offset
				if nest == 0 {
					break general
				}
			}
		}

		error(t, offset, "comment not terminated")
	}

	lit := t.src[offset : t.offset]

	// NOTE(bill): Strip CR for line comments
	for len(lit) > 2 && lit[1] == '/' && lit[len(lit)-1] == '\r' {
		lit = lit[:len(lit)-1]
	}


	return string(lit)
}

scan_file_tag :: proc(t: ^Tokenizer) -> string {
	offset := t.offset - 1

	for t.ch != '\n' && t.ch != utf8.RUNE_EOF {
		if t.ch == '/' {
			next := peek_byte(t, 0)

			if next == '/' || next == '*' {
				break
			}
		}
		advance_rune(t)
	}

	return string(t.src[offset : t.offset])
}

scan_identifier :: proc(t: ^Tokenizer) -> string {
	offset := t.offset

	for is_letter(t.ch) || is_digit(t.ch) {
		advance_rune(t)
	}

	return string(t.src[offset : t.offset])
}

scan_string :: proc(t: ^Tokenizer, quote: rune) -> string {
	offset := t.offset-1

	exit : {
	if quote == '"' {
		// Python-style triple-quoted string literal `"""..."""`.
		if t.ch == '"' && peek_rune(t, 0) == '"' {
			advance_rune(t) // consume the second opening `"`
			advance_rune(t) // consume the third opening `"`
			for ;; {
				r : rune = t.ch
				if r < 0 {
					error(t, offset, "Triple-quote multi-line string literal not terminated")
					break
				}
				advance_rune(t)
				// A closing `"""` is three consecutive quotes: `r` plus the
				// next two runes. `t->curr_rune` is now the second quote and
				// `peek_byte(t, 0)` is the third.
				if r == quote && t.ch == '"' && peek_rune(t, 0) == '"' {
					advance_rune(t) // consume the second closing `"`
					advance_rune(t) // consume the third closing `"`
					break
				}
				if r == '\\' {
					scan_escape(t)
				}
			}
			break exit
		}
		for ;; {
			r : rune = t.ch
			if (r == '\n' || r < 0) {
				error(t, offset, "String literal not terminated")
				break
			}
			advance_rune(t)
			if (r == quote) {
				break
			}
			if (r == '\\') {
				scan_escape(t)
			}
		}
	} else {
		if (t.ch == '`' && peek_rune(t, 0) == '`') {
			advance_rune(t) // consume the second opening ```
			advance_rune(t) // consume the third opening ```
			for ;; {
				r : rune = t.ch
				if r < 0 {
					error(t, offset, "Triple-quote multi-line string literal not terminated")
					break
				}
				advance_rune(t)
				if r == quote && t.ch == '`' && peek_rune(t, 0) == '`' {
					advance_rune(t) // consume the second closing ```
					advance_rune(t) // consume the third closing ```
					break
				}
			}
			break exit
		}
		for ;; {
			r : rune = t.ch
			if (r < 0) {
				error(t, offset, "String literal not terminated")
				break
			}
			advance_rune(t)
			if (r == quote) {
				break
			}
		}
	}
	}

	return string(t.src[offset : t.offset])
}

scan_raw_string :: proc(t: ^Tokenizer) -> string {
	offset := t.offset-1

	triple_quoted := t.ch == rune('`') && peek_rune(t, 0) == rune('`')

	if triple_quoted {
		advance_rune(t)
		advance_rune(t)
	}

	for {
		ch := t.ch
		if ch == utf8.RUNE_EOF {
			error(t, offset, "raw string literal was not terminated")
			break
		}
		advance_rune(t)
		if ch == '`' {
			if !triple_quoted {
				break
			} else if (t.ch == '`' && peek_rune(t, 0) == '`') {
				advance_rune(t)
				advance_rune(t)
				break
			}
		}
	}

	return string(t.src[offset : t.offset])
}

digit_val :: proc(r: rune) -> int {
	switch r {
	case '0'..='9':
		return int(r-'0')
	case 'A'..='F':
		return int(r-'A' + 10)
	case 'a'..='f':
		return int(r-'a' + 10)
	}
	return 16
}

scan_escape :: proc(t: ^Tokenizer) -> bool {
	offset := t.offset

	n: int
	base, max: u32
	switch t.ch {
	case 'a', 'b', 'e', 'f', 'n', 't', 'v', 'r', '\\', '\'', '\"':
		advance_rune(t)
		return true

	case '0'..='7':
		n, base, max = 3, 8, 255
	case 'x':
		advance_rune(t)
		n, base, max = 2, 16, 255
	case 'u':
		advance_rune(t)
		n, base, max = 4, 16, utf8.MAX_RUNE
	case 'U':
		advance_rune(t)
		n, base, max = 8, 16, utf8.MAX_RUNE
	case:
		if t.ch < 0 {
			error(t, offset, "escape sequence was not terminated")
		} else {
			error(t, offset, "unknown escape sequence")
		}
		return false
	}

	x: u32
	for n > 0 {
		d := u32(digit_val(t.ch))
		for d >= base {
			if t.ch < 0 {
				error(t, t.offset, "escape sequence was not terminated")
			} else {
				error(t, t.offset, "illegal character %d in escape sequence", t.ch)
			}
			return false
		}

		x = x*base + d
		advance_rune(t)
		n -= 1
	}

	// NOTE(bill): The compiler allows surrogate halves (U+D800..=U+DFFF)
	if x > max {
		error(t, offset, "escape sequence is an invalid Unicode code point")
		return false
	}
	return true
}

scan_rune :: proc(t: ^Tokenizer) -> string {
	offset := t.offset-1
	valid := true
	n := 0
	for {
		ch := t.ch
		if ch == '\n' || ch < 0 {
			if valid {
				error(t, offset, "rune literal not terminated")
				valid = false
			}
			break
		}
		advance_rune(t)
		if ch == '\'' {
			break
		}
		n += 1
		if ch == '\\' {
			if !scan_escape(t)  {
				valid = false
			}
		}
	}

	if valid && n != 1 {
		error(t, offset, "illegal rune literal")
	}

	return string(t.src[offset : t.offset])
}

scan_number :: proc(t: ^Tokenizer, seen_decimal_point: bool) -> (Token_Kind, string) {
	scan_mantissa :: proc(t: ^Tokenizer, base: int) {
		for digit_val(t.ch) < base || t.ch == '_' {
			advance_rune(t)
		}
	}
	@(require_results)
	is_valid_digits :: proc(s: string, base: int) -> bool {
		digit_count := 0
		for c in s {
			if c == '_' {
				continue
			}
			if digit_val(c) >= base {
				return false
			}
			digit_count += 1
		}
		return digit_count > 0
	}
	scan_exponent :: proc(t: ^Tokenizer, kind: ^Token_Kind) {
		if t.ch == 'e' || t.ch == 'E' {
			kind^ = .Float
			advance_rune(t)
			if t.ch == '-' || t.ch == '+' {
				advance_rune(t)
			}
			start := t.offset
			scan_mantissa(t, 16)
			if !is_valid_digits(t.src[start:t.offset], 10) {
				error(t, start, "illegal floating-point exponent")
			}
		}

		// NOTE(bill): This needs to be here for sanity's sake
		switch t.ch {
		case 'i', 'j', 'k':
			kind^ = .Imag
			advance_rune(t)
		}
	}
	scan_fraction :: proc(t: ^Tokenizer, kind: ^Token_Kind) -> (early_exit: bool) {
		if t.ch == '.' && peek_byte(t) == '.' {
			return true
		}
		if t.ch == '.' {
			kind^ = .Float
			advance_rune(t)
			scan_mantissa(t, 10)
		}
		return false
	}


	offset := t.offset
	kind := Token_Kind.Integer

	if seen_decimal_point {
		offset -= 1
		kind = .Float
		scan_mantissa(t, 10)
		scan_exponent(t, &kind)
		return kind, string(t.src[offset : t.offset])
	}

	prefixed: if t.ch == '0' {
		int_base :: proc(t: ^Tokenizer, kind: ^Token_Kind, base: int, msg: string) {
			advance_rune(t)
			start := t.offset
			scan_mantissa(t, 16)
			if start == t.offset {
				kind^ = .Invalid
				error(t, t.offset, msg)
				return
			}

			digits := t.src[start:t.offset]
			ok := is_valid_digits(digits, base)
			if base == 10 {
				for c, i in digits {
					if c == 'e' || c == 'E' {
						ok = is_valid_digits(digits[:i], 10) && is_valid_digits(digits[i+1:], 10)
						break
					}
				}
			}
			if !ok {
				error(t, t.offset, msg)
			}
		}

		advance_rune(t)
		switch t.ch {
		case 'b': int_base(t, &kind,  2, "illegal binary integer")
		case 'o': int_base(t, &kind,  8, "illegal octal integer")
		case 'd': int_base(t, &kind, 10, "illegal decimal integer")
		case 'z': int_base(t, &kind, 12, "illegal dozenal integer")
		case 'x': int_base(t, &kind, 16, "illegal hexadecimal integer")
		case 'h':
			kind = .Float
			prev := t.offset
			advance_rune(t)
			scan_mantissa(t, 16)
			if t.offset - prev <= 1 {
				kind = .Invalid
				error(t, t.offset, "illegal hexadecimal floating-point number")
			} else {
				sub := t.src[prev+1 : t.offset]
				digit_count := 0
				for d in sub {
					if d != '_' {
						digit_count += 1
					}
				}

				switch digit_count {
				case 4, 8, 16: break
				case:
					error(t, t.offset, "invalid hexadecimal floating-point number, expected 4, 8, or 16 digits, got %d", digit_count)
				}
			}
		case:
			break prefixed // a decimal literal starting with `0`
		}
		return kind, string(t.src[offset : t.offset])
	}

	scan_mantissa(t, 10)

	if scan_fraction(t, &kind) {
		return kind, string(t.src[offset : t.offset])
	}

	scan_exponent(t, &kind)

	return kind, string(t.src[offset : t.offset])
}


scan :: proc(t: ^Tokenizer) -> Token {
	line_before_whitespace := t.line_count
	skip_whitespace(t)
	if line_before_whitespace != t.line_count && t.line_continuation != .Continued {
		t.line_continuation = .No_Continuation
	}
	flags: Token_Flags
	if t.line_continuation == .Continued && t.ch != '\n' {
		flags += {.Line_Continuation}
	}

	offset := t.offset

	kind: Token_Kind
	lit: string
	pos := offset_to_pos(t, offset)

	switch ch := t.ch; true {
	case is_letter(ch):
		lit = scan_identifier(t)
		kind = .Ident
		check_keyword: if 1 < len(lit) && len(lit) < 16 {
			if intrinsics.atomic_load(&_global_keyword_lut_initialized) {
				entry := &global_keyword_lut[keyword_hash(lit) & KEYWORD_LUT_MASK]
				if entry.kind != .Invalid && entry.name == lit {
					kind = entry.kind
					break check_keyword
				}
			} else {
				for i in Token_Kind.B_Keyword_Begin ..= Token_Kind.B_Keyword_End {
					if lit == tokens[i] {
						kind = Token_Kind(i)
						break check_keyword
					}
				}
			}
			for keyword, i in custom_keyword_tokens {
				if lit == keyword {
					kind = Token_Kind(i+1) + .B_Custom_Keyword_Begin
					break check_keyword
				}
			}
		}
	case '0' <= ch && ch <= '9':
		kind, lit = scan_number(t, false)
	case:
		advance_rune(t)
		switch ch {
		case -1:
			kind = .EOF
			if t.insert_semicolon {
				t.insert_semicolon = false
				kind = .Semicolon
				lit = "\n"
				return Token{kind, lit, pos, flags}
			}
		case '\n':
			t.insert_semicolon = false
			t.line_continuation = .No_Continuation
			kind = .Semicolon
			lit = "\n"
		case '\\':
			if .Insert_Semicolon in t.flags {
				t.insert_semicolon = false
			}
			if t.line_continuation == .Can_Continue {
				t.line_continuation = .Continued
			}
			token := scan(t)
			if token.pos.line == pos.line {
				error(t, token.pos.offset, "expected a newline after \\")
			}
			return token

		case '\'':
			kind = .Rune
			lit = scan_rune(t)
		case '`':
			fallthrough
		case '"':
			kind = .String
			lit = scan_string(t, ch)

		case '.':
			kind = .Period
			switch t.ch {
			case '0'..='9':
				kind, lit = scan_number(t, true)
			case '.':
				advance_rune(t)
				kind = .Ellipsis
				switch t.ch {
				case '<':
					advance_rune(t)
					kind = .Range_Half
				case '=':
					advance_rune(t)
					kind = .Range_Full
				}
			}
		case '@': kind = .At
		case '$': kind = .Dollar
		case '?': kind = .Question
		case '^': kind = .Pointer
		case ';': kind = .Semicolon
		case ',': kind = .Comma
		case ':': kind = .Colon
		case '(': kind = .Open_Paren
		case ')': kind = .Close_Paren
		case '[': kind = .Open_Bracket
		case ']': kind = .Close_Bracket
		case '{': kind = .Open_Brace
		case '}': kind = .Close_Brace
		case '%':
			kind = .Mod
			switch t.ch {
			case '=':
				advance_rune(t)
				kind = .Mod_Eq
			case '%':
				advance_rune(t)
				kind = .Mod_Mod
				if t.ch == '=' {
					advance_rune(t)
					kind = .Mod_Mod_Eq
				}
			}
		case '*':
			kind = .Mul
			if t.ch == '=' {
				advance_rune(t)
				kind = .Mul_Eq
			} else if t.ch == '*' {
				advance_rune(t)
				kind = .Mul_Mul
			}
		case '=':
			kind = .Eq
			if t.ch == '=' {
				advance_rune(t)
				kind = .Cmp_Eq
			}
		case '~':
			kind = .Xor
			if t.ch == '=' {
				advance_rune(t)
				kind = .Xor_Eq
			}
		case '!':
			kind = .Not
			if t.ch == '=' {
				advance_rune(t)
				kind = .Not_Eq
			}
		case '+':
			kind = .Add
			switch t.ch {
			case '=':
				advance_rune(t)
				kind = .Add_Eq
			case '+':
				advance_rune(t)
				kind = .Increment
			}
		case '-':
			kind = .Sub
			switch t.ch {
			case '-':
				advance_rune(t)
				kind = .Decrement
				if t.ch == '-' {
					advance_rune(t)
					kind = .Undef
				}
			case '>':
				advance_rune(t)
				kind = .Arrow_Right
			case '=':
				advance_rune(t)
				kind = .Sub_Eq
			}
		case '#':
			kind = .Hash
			if t.ch == '!' {
				kind = .Comment
				lit = scan_comment(t)
			} else if t.ch == '+' {
				kind = .File_Tag
				lit = scan_file_tag(t)
			}
		case '/':
			kind = .Quo
			switch t.ch {
			case '/', '*':
				kind = .Comment
				lit = scan_comment(t)
			case '=':
				advance_rune(t)
				kind = .Quo_Eq
			}
		case '<':
			kind = .Lt
			switch t.ch {
			case '=':
				advance_rune(t)
				kind = .Lt_Eq
			case '<':
				advance_rune(t)
				kind = .Shl
				if t.ch == '=' {
					advance_rune(t)
					kind = .Shl_Eq
				}
			}
		case '>':
			kind = .Gt
			switch t.ch {
			case '=':
				advance_rune(t)
				kind = .Gt_Eq
			case '>':
				advance_rune(t)
				kind = .Shr
				if t.ch == '=' {
					advance_rune(t)
					kind = .Shr_Eq
				}
			}
		case '&':
			kind = .And
			switch t.ch {
			case '~':
				advance_rune(t)
				kind = .And_Not
				if t.ch == '=' {
					advance_rune(t)
					kind = .And_Not_Eq
				}
			case '=':
				advance_rune(t)
				kind = .And_Eq
			case '&':
				advance_rune(t)
				kind = .Cmp_And
				if t.ch == '=' {
					advance_rune(t)
					kind = .Cmp_And_Eq
				}
			}
		case '|':
			kind = .Or
			switch t.ch {
			case '=':
				advance_rune(t)
				kind = .Or_Eq
			case '|':
				advance_rune(t)
				kind = .Cmp_Or
				if t.ch == '=' {
					advance_rune(t)
					kind = .Cmp_Or_Eq
				}
			}
		case:
			if ch != utf8.RUNE_BOM {
				error(t, t.offset, "illegal character '%r': %d", ch, ch)
			}
			kind = .Invalid
		}
	}

	if .Insert_Semicolon in t.flags {
		#partial switch kind {
		case .Invalid, .Comment:
			// Preserve insert_semicolon info
		case .Ident, .Context, .Typeid, .Break, .Continue, .Fallthrough, .Return,
		     .Integer, .Float, .Imag, .Rune, .String, .Undef,
		     .Question, .Pointer, .Close_Paren, .Close_Bracket, .Close_Brace,
		     .Increment, .Decrement, .Not, .Or_Return, .Or_Break, .Or_Continue:
			/*fallthrough*/
			t.insert_semicolon = true
		case:
			t.insert_semicolon = false
			break
		}
	}

	if kind != .Comment {
		t.line_continuation = .Can_Continue
	}
	if lit == "" {
		lit = string(t.src[offset : t.offset])
	}
	return Token{kind, lit, pos, flags}
}
