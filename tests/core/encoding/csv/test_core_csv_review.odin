package test_core_csv

import "core:encoding/csv"
import "core:io"
import "core:math/rand"
import "core:strings"
import "core:testing"

@(test)
test_review_rfc4180 :: proc(t: ^testing.T) {
	cases := []struct {
		input: string,
		want:  [][]string,
	}{
		{"a,b,c\n",                 {{"a", "b", "c"}}},
		{"a,b,c",                   {{"a", "b", "c"}}},
		{"a,b,c\r\nd,e,f\r\n",      {{"a", "b", "c"}, {"d", "e", "f"}}},
		{"\"a\",\"b\"\n",           {{"a", "b"}}},
		{"\"a,b\",c\n",             {{"a,b", "c"}}},
		{"\"a\"\"b\"\n",            {{"a\"b"}}},
		{"\"\"\n",                  {{""}}},
		{",\n",                     {{"", ""}}},
		{"a,\"\"\n",                {{"a", ""}}},
		{",,\n",                    {{"", "", ""}}},
		{"a\n\nb\n",                {{"a"}, {"b"}}},
		{"\n\n",                    {}},
		{"\r\n\r\n",                {}},
		{"",                        {}},
		{" a , b \n",               {{" a ", " b "}}},
		{"\"a\nb\"\n",              {{"a\nb"}}},
		{"\"a\r\nb\"",              {{"a\nb"}}},
		{"a\rb\n",                  {{"a\rb"}}},
		{"a,b\r",                   {{"a", "b"}}},
		{"\xc3\xa9,\xc3\xbc\n",     {{"\xc3\xa9", "\xc3\xbc"}}},
		{"\xff\xfe,x\n",            {{"\xff\xfe", "x"}}},
		{"\"a\n\nb\"\n",            {{"a\n\nb"}}},
	}
	for c in cases {
		got, err := read_records(c.input)
		testing.expectf(t, err == nil, "input %q: %v", c.input, err)
		expect_records(t, got, c.want, c.input)
	}
}

@(test)
test_review_errors :: proc(t: ^testing.T) {
	cases := []struct {
		input:    string,
		reader:   csv.Reader,
		before:   [][]string,
		want:     csv.Reader_Error,
	}{
		{"a\"b\n",          {fields_per_record = -1}, {},                {kind = .Bare_Quote, start_line = 1, line = 1, column = 1}},
		{"x,a\"b\n",        {fields_per_record = -1}, {{"x"}},           {kind = .Bare_Quote, start_line = 1, line = 1, column = 3}},
		{"\"a\"b\n",        {fields_per_record = -1}, {},                {kind = .Quote,      start_line = 1, line = 1, column = 2}},
		{"\"abc\n",         {fields_per_record = -1}, {},                {kind = .Quote,      start_line = 1, line = 2, column = 0}},
		{"a,b\n\"c",        {fields_per_record = -1}, {{"a", "b"}},      {kind = .Quote,      start_line = 2, line = 3, column = 0}},
		{"a\n\"b\nc\"d\n",  {fields_per_record = -1}, {{"a"}},           {kind = .Quote,      start_line = 2, line = 3, column = 1}},
		{"a,b\nc\nd,e\n",   {fields_per_record = 2},  {{"a", "b"}, {"c"}}, {kind = .Field_Count, start_line = 2, line = 2, expected = 2, got = 1}},
		{"a,b\nc\n",        {},                       {{"a", "b"}, {"c"}}, {kind = .Field_Count, start_line = 2, line = 2, expected = 2, got = 1}},
		{"a\n",             {comma = '"'},            {},                {kind = .Invalid_Delim}},
		{"a\n",             {comma = ';', comment = ';'}, {},            {kind = .Invalid_Delim}},
		{"a\n",             {comment = '\r'},         {},                {kind = .Invalid_Delim}},
		{"a\n",             {comma = 0x110000},       {},                {kind = .Invalid_Delim}},
		{"a\n",             {comma = 0xd800},         {},                {kind = .Invalid_Delim}},
	}
	for c in cases {
		got, err := read_records(c.input, c.reader)
		e, ok := err.(csv.Reader_Error)
		testing.expectf(t, ok && e == c.want, "input %q: got %v, want %v", c.input, err, c.want)
		expect_records(t, got, c.before, c.input)
	}
}

@(test)
test_review_options :: proc(t: ^testing.T) {
	cases := []struct {
		input:  string,
		reader: csv.Reader,
		want:   [][]string,
	}{
		{"a\"b,\"c\"d\",e\n",           {lazy_quotes = true},            {{"a\"b", "c\"d", "e"}}},
		{"\"abc",                       {lazy_quotes = true},            {{"abc"}}},
		{"\"abc\n",                     {lazy_quotes = true},            {{"abc\n"}}},
		{"#x,\"y\na,b\n# c\n",          {comment = '#'},                 {{"a", "b"}}},
		{" #x\n",                       {comment = '#'},                 {{" #x"}}},
		{"\"a\n#b\"\n",                 {comment = '#'},                 {{"a\n#b"}}},
		{"  a,\t\"b\", c\n",            {trim_leading_space = true},     {{"a", "b", "c"}}},
		{"a\t\tb\n",                    {comma = '\t', trim_leading_space = true}, {{"a", "b"}}},
		{"a\t\tb\n",                    {comma = '\t'},                  {{"a", "", "b"}}},
		{"a;b,c\n",                     {comma = ';'},                   {{"a", "b,c"}}},
		{"a\xc2\xa6\"b\xc2\xa6c\"\xc2\xa6d\n", {comma = 0xa6},           {{"a", "b\xc2\xa6c", "d"}}},
		{"a\xf0\x9f\x98\x80b\n",        {comma = 0x1f600},               {{"a", "b"}}},
		{"a,b\nc\n",                    {fields_per_record = -1},        {{"a", "b"}, {"c"}}},
		{"a\nb\n",                      {fields_per_record = 1},         {{"a"}, {"b"}}},
		{"a\n",                         {comma = 0},                     {{"a"}}},
	}
	for c in cases {
		got, err := read_records(c.input, c.reader)
		testing.expectf(t, err == nil, "input %q: %v", c.input, err)
		expect_records(t, got, c.want, c.input)
	}
}

// Lines longer than bufio's buffer go through `raw_buffer`.
@(test)
test_review_long_lines :: proc(t: ^testing.T) {
	long := strings.repeat("x", 10000, context.temp_allocator)
	spread := strings.repeat("ab\n", 3000, context.temp_allocator)
	cases := []struct {
		input: string,
		want:  [][]string,
	}{
		{strings.concatenate({long, "\nb\n"}, context.temp_allocator),                {{long}, {"b"}}},
		{strings.concatenate({long, ",", long, "\r\nb\r\n"}, context.temp_allocator), {{long, long}, {"b"}}},
		{strings.concatenate({"\"", spread, "\",z\n"}, context.temp_allocator),       {{spread, "z"}}},
		{strings.concatenate({"\"", long, "\r\n", long, "\"\r\n"}, context.temp_allocator), {{strings.concatenate({long, "\n", long}, context.temp_allocator)}}},
		{strings.concatenate({long, "\r"}, context.temp_allocator),                   {{long}}},
	}
	for c in cases {
		got, err := read_records(c.input)
		testing.expectf(t, err == nil, "input %q: %v", clip(c.input), err)
		expect_records(t, got, c.want, c.input)
	}
}

// The iterator's index is the line the record ends on, counting from 0.
@(test)
test_review_iterator_lines :: proc(t: ^testing.T) {
	r := csv.Reader{reuse_record = true, reuse_record_buffer = true, fields_per_record = -1}
	csv.reader_init_with_string(&r, "a\n\nb\n\"c\nd\"\ne\n\"f")
	defer csv.reader_destroy(&r)

	lines:  [dynamic]int
	fields: [dynamic]string
	defer delete(lines)
	defer delete(fields)
	for record, line in csv.iterator_next(&r) {
		append(&lines, line)
		append(&fields, strings.clone(record[0], context.temp_allocator))
	}
	want_lines  := []int{0, 2, 4, 5}
	want_fields := []string{"a", "b", "c\nd", "e"}
	if testing.expect_value(t, len(lines), 4) {
		for line, i in want_lines {
			testing.expect_value(t, lines[i], line)
			testing.expect_value(t, fields[i], want_fields[i])
		}
	}
	e, ok := csv.iterator_last_error(r).(csv.Reader_Error)
	testing.expectf(t, ok && e.kind == .Quote && e.start_line == 7, "last error: %v", csv.iterator_last_error(r))

	r2: csv.Reader
	csv.reader_init_with_string(&r2, "a\n")
	defer csv.reader_destroy(&r2)
	for record in csv.iterator_next(&r2) {
		for f in record {
			delete(f)
		}
		delete(record)
	}
	testing.expect(t, csv.is_io_error(csv.iterator_last_error(r2), .EOF))
}

// `reuse_record` hands back the same backing array each time; without it every record is the caller's.
@(test)
test_review_reuse :: proc(t: ^testing.T) {
	r := csv.Reader{reuse_record = true, reuse_record_buffer = true}
	csv.reader_init_with_string(&r, "a,b\nc,d\n")
	defer csv.reader_destroy(&r)
	first, err := csv.read(&r)
	testing.expect_value(t, err, nil)
	expect_records(t, {first}, {{"a", "b"}}, "a,b")
	second: []string
	second, err = csv.read(&r)
	testing.expect_value(t, err, nil)
	expect_records(t, {second}, {{"c", "d"}}, "c,d")
	testing.expect(t, raw_data(first) == raw_data(second))

	r2: csv.Reader
	csv.reader_init_with_string(&r2, "a,b\nc,d\n")
	defer csv.reader_destroy(&r2)
	one, _ := csv.read(&r2)
	two, _ := csv.read(&r2)
	expect_records(t, {one, two}, {{"a", "b"}, {"c", "d"}}, "a,b")
	for f in one {
		delete(f)
	}
	for f in two {
		delete(f)
	}
	delete(one)
	delete(two)
}

// A stream that fails after its data: the reader returns the fields so far with the stream's error.
@(test)
test_review_stream_error :: proc(t: ^testing.T) {
	Failing :: struct {
		data: string,
		pos:  int,
	}
	failing_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
		f := (^Failing)(stream_data)
		#partial switch mode {
		case .Read:
			if f.pos >= len(f.data) {
				return 0, .Unknown
			}
			c := copy(p, f.data[f.pos:])
			f.pos += c
			return i64(c), nil
		case .Query:
			return io.query_utility({.Read, .Query})
		}
		return 0, .Unsupported
	}

	cases := []struct {
		data: string,
		want: []string,
	}{
		{"a,b",       {"a", "b"}},
		{"\"ab\"\"",  {"ab\""}},
	}
	for c in cases {
		f := Failing{data = c.data}
		r: csv.Reader
		csv.reader_init(&r, io.Stream{procedure = failing_proc, data = &f})
		defer csv.reader_destroy(&r)
		got, err := csv.read(&r, context.temp_allocator)
		testing.expectf(t, csv.is_io_error(err, .Unknown), "input %q: %v", c.data, err)
		expect_records(t, {got}, {c.want}, c.data)
	}
}

@(test)
test_review_writer_quoting :: proc(t: ^testing.T) {
	cases := []struct {
		record: []string,
		writer: csv.Writer,
		want:   string,
	}{
		{{"a", "b"},           {},                    "a,b\n"},
		{{"a,b"},              {},                    "\"a,b\"\n"},
		{{"a\"b"},             {},                    "\"a\"\"b\"\n"},
		{{"a\nb"},             {},                    "\"a\nb\"\n"},
		{{"a\rb"},             {},                    "\"a\rb\"\n"},
		{{" a"},               {},                    "\" a\"\n"},
		{{"\ta"},              {},                    "\"\ta\"\n"},
		{{"a "},               {},                    "a \n"},
		{{`\.`},               {},                    "\"\\.\"\n"},
		{{"", "x"},            {},                    ",x\n"},
		{{"x", ""},            {},                    "x,\n"},
		{{"\xc3\xa9", "\xc3\xbc"}, {},                "\xc3\xa9,\xc3\xbc\n"},
		{{},                   {},                    "\n"},
		{{"a,b", "c\td"},      {comma = '\t'},        "a,b\t\"c\td\"\n"},
		{{"a\xc2\xa6b", "c\"d"}, {comma = 0xa6},      "\"a\xc2\xa6b\"\xc2\xa6\"c\"\"d\"\n"},
		{{"a\nb", " c"},       {comma = 0xa6},        "\"a\nb\"\xc2\xa6\" c\"\n"},
		{{"a", "b\nc"},        {use_crlf = true},     "a,\"b\r\nc\"\r\n"},
	}
	for c in cases {
		got, err := write_records({c.record}, c.writer)
		testing.expect_value(t, err, nil)
		testing.expectf(t, got == c.want, "%q: got %q, want %q", c.record, got, c.want)
	}

	for comma in ([]rune{'"', 0xd800, 0x110000}) {
		_, err := write_records({{"a"}}, {comma = comma})
		testing.expect_value(t, err, io.Error.No_Progress)
	}
}

// Random records survive the writer and the reader, and `read_from_string` walks the output record by record.
@(test)
test_review_round_trip :: proc(t: ^testing.T) {
	tokens := []string{"a", "b", " ", ",", ";", "\t", "\"", "\n", "\r", "\xc3\xa9", "\xc2\xa6", `\.`}
	commas := []rune{',', ';', '\t', 0xa6}
	for _ in 0 ..< 2000 {
		records := make([][]string, 1 + rand.int_max(6), context.temp_allocator)
		for &record in records {
			record = make([]string, 1 + rand.int_max(5), context.temp_allocator)
			for &field in record {
				sb := strings.builder_make(context.temp_allocator)
				for _ in 0 ..< rand.int_max(8) {
					tok := rand.choice(tokens)
					if tok == "\n" && strings.has_suffix(strings.to_string(sb), "\r") {
						continue
					}
					strings.write_string(&sb, tok)
				}
				field = strings.to_string(sb)
			}
		}
		comma := rand.choice(commas)
		out, err := write_records(records, {comma = comma, use_crlf = rand.int_max(2) == 0})
		testing.expect_value(t, err, nil)
		back, rerr := read_records(out, {comma = comma, fields_per_record = -1})
		testing.expectf(t, rerr == nil, "output %q: %v", out, rerr)
		expect_records(t, back, records, out)

		if comma != ',' {
			continue
		}
		rest := out
		for want in records {
			got, n, serr := csv.read_from_string(rest, context.temp_allocator, context.temp_allocator)
			testing.expectf(t, serr == nil, "output %q: %v", rest, serr)
			expect_records(t, {got}, {want}, rest)
			rest = rest[n:]
		}
		testing.expectf(t, rest == "", "left after the last record: %q", rest)
	}
}
