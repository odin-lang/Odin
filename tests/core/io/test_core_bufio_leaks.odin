package test_core_io
import "core:bufio"
import "core:io"
import "core:mem"
import "core:strings"
import "core:testing"

@(test)
test_leak_bufio_reader_empty_buffer :: proc(t: ^testing.T) {
	sr: strings.Reader
	r: bufio.Reader
	bufio.reader_init_with_buf(&r, strings.to_reader(&sr, "abc"), nil)

	p: [4]byte
	n, err := bufio.reader_read(&r, p[:2])
	testing.expect_value(t, err, nil)
	testing.expect_value(t, n, 2)
	testing.expect_value(t, string(p[:n]), "ab")
	testing.expect_value(t, bufio.reader_unread_byte(&r), io.Error.Invalid_Unread)

	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	written, write_err := bufio.reader_write_to(&r, strings.to_writer(&sb))
	testing.expect_value(t, write_err, io.Error.Buffer_Full)
	testing.expect_value(t, written, 0)
	testing.expect_value(t, strings.to_string(sb), "")

	n, err = bufio.reader_read(&r, p[:])
	testing.expect_value(t, err, nil)
	testing.expect_value(t, string(p[:n]), "c")
}

// A failed allocation is reported, not dropped from the line.
@(test)
test_bufio_allocation_failures :: proc(t: ^testing.T) {
	// Longer than the 16-byte buffer: one append in the loop, one after it.
	input := "longer than sixteen\n"
	for fail_at := 0; ; fail_at += 1 {
		fa: mem.Failing_Allocator
		mem.failing_allocator_init(&fa, context.allocator, fail_at)
		sr: strings.Reader
		r: bufio.Reader
		buf: [16]byte
		bufio.reader_init_with_buf(&r, strings.to_reader(&sr, input), buf[:])
		line, err := bufio.reader_read_string(&r, '\n', mem.failing_allocator(&fa))
		defer delete(line)
		if fa.count <= fail_at {
			testing.expect_value(t, err, nil)
			testing.expect_value(t, line, input)
			break
		}
		testing.expectf(t, err == .Short_Buffer, "allocation %d failed, got %v", fail_at, err)
	}

	fa: mem.Failing_Allocator
	mem.failing_allocator_init(&fa, context.allocator, 0)
	sr: strings.Reader
	r: bufio.Reader
	testing.expect_value(t, bufio.reader_init(&r, strings.to_reader(&sr, input), allocator = mem.failing_allocator(&fa)), mem.Allocator_Error.Out_Of_Memory)
	bufio.reader_destroy(&r)
}
