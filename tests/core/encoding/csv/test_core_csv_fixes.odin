package test_core_csv

import "core:bytes"
import "core:encoding/csv"
import "core:io"
import "core:mem"
import "core:strings"
import "core:testing"

read_records :: proc(input: string, reader: csv.Reader = {fields_per_record = -1}) -> ([][]string, csv.Error) {
	r := reader
	csv.reader_init_with_string(&r, input, context.temp_allocator)
	defer csv.reader_destroy(&r)
	return csv.read_all(&r, context.temp_allocator)
}

clip :: proc(s: string) -> string {
	return s[:min(len(s), 40)]
}

expect_records :: proc(t: ^testing.T, got, want: [][]string, input: string, loc := #caller_location) {
	if !testing.expectf(t, len(got) == len(want), "input %q: %v records, want %v", clip(input), len(got), len(want), loc = loc) {
		return
	}
	for rec, i in want {
		if !testing.expectf(t, len(got[i]) == len(rec), "input %q, record %v: %v fields, want %v", clip(input), i, len(got[i]), len(rec), loc = loc) {
			continue
		}
		for f, j in rec {
			testing.expectf(t, got[i][j] == f, "input %q, record %v, field %v: got %q, want %q", clip(input), i, j, clip(got[i][j]), clip(f), loc = loc)
		}
	}
}

write_records :: proc(records: [][]string, writer: csv.Writer = {}) -> (string, io.Error) {
	b: bytes.Buffer
	bytes.buffer_init_allocator(&b, 0, 0, context.temp_allocator)
	w := writer
	csv.writer_init(&w, bytes.buffer_to_stream(&b))
	err := csv.write_all(&w, records)
	return bytes.buffer_to_string(&b), err
}

// The inputs `multiline_fields` misread, and CRLF-separated records with line breaks in fields.
@(test)
test_fix_multi_line_fields :: proc(t: ^testing.T) {
	cases := []struct {
		input: string,
		want:  [][]string,
	}{
		{"\"a\"\"\nb\"\n",                      {{"a\"\nb"}}},
		{"\"a\"\",\nb\"\n",                     {{"a\",\nb"}}},
		{"\"a,\",b\nc,d\n",                     {{"a,", "b"}, {"c", "d"}}},
		{"\xff,b\n",                            {{"\xff", "b"}}},
		{"\"a\r\nb\"\r\n",                      {{"a\nb"}}},
		{"\"a\nb\",c\r\nd,\"e\r\nf\"\r\n",      {{"a\nb", "c"}, {"d", "e\nf"}}},
		{"\"a\nb\",c",                          {{"a\nb", "c"}}},
	}
	for c in cases {
		got, err := read_records(c.input)
		testing.expectf(t, err == nil, "input %q: %v", c.input, err)
		expect_records(t, got, c.want, c.input)
	}

	_, err := read_records("a\n\"b\n")
	e, ok := err.(csv.Reader_Error)
	testing.expectf(t, ok && e.kind == .Quote && e.start_line == 2 && e.line == 3, "unterminated quote: %v", err)
}

// The buffers live on `buffer_allocator`, so a record allocator reset between reads leaves them alone.
@(test)
test_fix_buffer_allocator :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	arena_data := make([]byte, 64 * mem.Kilobyte)
	defer delete(arena_data)
	arena: mem.Arena
	mem.arena_init(&arena, arena_data)
	record_allocator := mem.arena_allocator(&arena)

	long := strings.repeat("x", 5000)
	defer delete(long)
	input := strings.concatenate({"first,second,third\n", long, "\nAAAAAAAAAAAAAAAAAAAAAAAA,BBBBBBBBBBBBBBBBBBBBBBBB,CCCCCCCCCCCCCCCCCCCCCCCC\n"})
	defer delete(input)
	want := [][]string{
		{"first", "second", "third"},
		{long},
		{"AAAAAAAAAAAAAAAAAAAAAAAA", "BBBBBBBBBBBBBBBBBBBBBBBB", "CCCCCCCCCCCCCCCCCCCCCCCC"},
	}

	r := csv.Reader{reuse_record = true, fields_per_record = -1}
	csv.reader_init_with_string(&r, input, mem.tracking_allocator(&track))
	for rec in want {
		free_all(record_allocator)
		got, err := csv.read(&r, record_allocator)
		testing.expect_value(t, err, nil)
		expect_records(t, {got}, {rec}, input)
	}

	testing.expect(t, r.raw_buffer.allocator.data    == &track)
	testing.expect(t, r.record_buffer.allocator.data == &track)
	testing.expect(t, r.field_indices.allocator.data == &track)
	testing.expect(t, r.last_record.allocator.data   == &track)
	testing.expect(t, r.r.buf_allocator.data         == &track)
	csv.reader_destroy(&r)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// `n` is the number of bytes the record took, so `input[n:]` is the rest.
@(test)
test_fix_read_from_string_n :: proc(t: ^testing.T) {
	long_field := strings.repeat("x", 5000, context.temp_allocator)
	long_quoted := strings.repeat("ab\n", 3000, context.temp_allocator)
	cases := []struct {
		input: string,
		n:     int,
		want:  []string,
	}{
		{"a,b\nc\n",                                        4,    {"a", "b"}},
		{"a,b",                                             3,    {"a", "b"}},
		{"a,b\r\nc\r\n",                                    5,    {"a", "b"}},
		{"\n\na,b\nc\n",                                    6,    {"a", "b"}},
		{"\"x\ny\",z\nnext\n",                              8,    {"x\ny", "z"}},
		{strings.concatenate({long_field, ",b\nc\n"}, context.temp_allocator),           5003, {long_field, "b"}},
		{strings.concatenate({"\"", long_quoted, "\",z\nrest\n"}, context.temp_allocator), 9005, {long_quoted, "z"}},
	}
	for c in cases {
		got, n, err := csv.read_from_string(c.input, context.temp_allocator, context.temp_allocator)
		testing.expectf(t, err == nil, "input %q: %v", clip(c.input), err)
		testing.expectf(t, n == c.n, "input %q: n = %v, want %v", clip(c.input), n, c.n)
		expect_records(t, {got}, {c.want}, clip(c.input))
	}

	_, n, err := csv.read_from_string("a\"b,c\nd\n", context.temp_allocator, context.temp_allocator)
	e, ok := err.(csv.Reader_Error)
	testing.expectf(t, ok && e.kind == .Bare_Quote, "bare quote: %v", err)
	testing.expect_value(t, n, 6)
}

// `write_all` and `writer_flush` succeed on streams that have nothing to flush.
@(test)
test_fix_writer_flush :: proc(t: ^testing.T) {
	out, err := write_records({{"a", "b"}})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, out, "a,b\n")

	sb := strings.builder_make(context.temp_allocator)
	w: csv.Writer
	csv.writer_init(&w, strings.to_stream(&sb))
	testing.expect_value(t, csv.write_all(&w, {{"c"}}), nil)
	testing.expect_value(t, csv.writer_flush(&w), nil)
	testing.expect_value(t, strings.to_string(sb), "c\n")
}

// With `use_crlf`, only a `\r` before `\n` is dropped (the `\n` becomes `\r\n`).
@(test)
test_fix_writer_lone_cr :: proc(t: ^testing.T) {
	cases := []struct {
		field:     string,
		crlf, lf:  string,
	}{
		{"a\rb",     "\"a\rb\"\r\n",       "\"a\rb\"\n"},
		{"\r",       "\"\r\"\r\n",         "\"\r\"\n"},
		{"a\r\nb",   "\"a\r\nb\"\r\n",     "\"a\r\nb\"\n"},
		{"a\r\r\nb", "\"a\r\r\nb\"\r\n",   "\"a\r\r\nb\"\n"},
		{"a\n",      "\"a\r\n\"\r\n",      "\"a\n\"\n"},
		{"a\r",      "\"a\r\"\r\n",        "\"a\r\"\n"},
	}
	for c in cases {
		out, err := write_records({{c.field}}, {use_crlf = true})
		testing.expect_value(t, err, nil)
		testing.expectf(t, out == c.crlf, "%q with use_crlf: got %q, want %q", c.field, out, c.crlf)
		out, err = write_records({{c.field}})
		testing.expect_value(t, err, nil)
		testing.expectf(t, out == c.lf, "%q: got %q, want %q", c.field, out, c.lf)
	}
}

// A record of one empty field is written as `""`, so it reads back.
@(test)
test_fix_writer_lone_empty_field :: proc(t: ^testing.T) {
	records := [][]string{{"x"}, {""}, {"", ""}, {"y"}}
	out, err := write_records(records)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, out, "x\n\"\"\n,\ny\n")
	back, rerr := read_records(out)
	testing.expect_value(t, rerr, nil)
	expect_records(t, back, records, out)

	out, err = write_records({{""}}, {use_crlf = true})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, out, "\"\"\r\n")
}

// Each failed allocation is reported, instead of a hang, a crash or a damaged record.
@(test)
test_fix_allocation_failures :: proc(t: ^testing.T) {
	input := "a,b,c\n\"quoted, field\",x,\"y\"\"z\"\n1,2,3\n"
	for fail_at := 0; ; fail_at += 1 {
		fa: mem.Failing_Allocator
		mem.failing_allocator_init(&fa, context.allocator, fail_at)
		allocator := mem.failing_allocator(&fa)

		r: csv.Reader
		init_err := csv.reader_init_with_string(&r, input, allocator)
		// Reading on after a failed init has to end in an error as well, not loop.
		records, err := csv.read_all(&r, allocator)
		csv.reader_destroy(&r)

		done := fa.count <= fail_at
		switch {
		case done:
			testing.expect_value(t, init_err, nil)
			testing.expect_value(t, err, nil)
			expect_records(t, records, {{"a", "b", "c"}, {"quoted, field", "x", "y\"z"}, {"1", "2", "3"}}, input)
		case init_err != nil:
			testing.expect_value(t, init_err, mem.Allocator_Error.Out_Of_Memory)
			testing.expectf(t, err != nil, "allocation %d failed in reader_init, read_all got no error", fail_at)
		case:
			testing.expectf(t, err == mem.Allocator_Error.Out_Of_Memory, "allocation %d failed, got %v", fail_at, err)
		}
		for record in records {
			for field in record {
				delete(field, allocator)
			}
			delete(record, allocator)
		}
		delete(records, allocator)
		if done {
			break
		}
	}
}
