package test_core_terminal_ansi

import "core:mem"
import "core:terminal/ansi"
import "core:testing"

@(test)
test_sgr_and_color_buffer_overloads :: proc(t: ^testing.T) {
	sgr_buf: [ansi.CURSOR_SEQUENCE_BUF_MAX]byte
	testing.expect_value(t, ansi.sgr(ansi.FG_RED), "\x1b[31m")
	testing.expect_value(t, ansi.sgr(sgr_buf[:], ansi.FG_RED), "\x1b[31m")

	color_buf: [32]byte
	testing.expect_value(t, ansi.color("warning", ansi.FG_YELLOW), "\x1b[33mwarning\x1b[0m")
	testing.expect_value(
		t,
		ansi.color(color_buf[:], "warning", ansi.FG_YELLOW),
		"\x1b[33mwarning\x1b[0m",
	)
	testing.expect_value(t, ansi.color(42, ansi.FG_GREEN), "\x1b[32m42\x1b[0m")
	testing.expect_value(t, ansi.color(color_buf[:], 42, ansi.FG_GREEN), "\x1b[32m42\x1b[0m")
}

@(test)
test_cursor_movement_buffer_overloads :: proc(t: ^testing.T) {
	buf: [ansi.CURSOR_SEQUENCE_BUF_MAX]byte
	testing.expect_value(t, ansi.move_cursor(12, 4), "\x1b[12;4H")
	testing.expect_value(t, ansi.move_cursor(buf[:], 12, 4), "\x1b[12;4H")
	testing.expect_value(t, ansi.move_cursor_up(3), "\x1b[3A")
	testing.expect_value(t, ansi.move_cursor_up(buf[:], 3), "\x1b[3A")
	testing.expect_value(t, ansi.move_cursor_down(buf[:]), "\x1b[1B")
	testing.expect_value(t, ansi.move_cursor_forward(buf[:], 5), "\x1b[5C")
	testing.expect_value(t, ansi.move_cursor_backward(buf[:], 2), "\x1b[2D")
	testing.expect_value(t, ansi.move_cursor_previous_line(buf[:], 4), "\x1b[4F")
}

// A failed allocation is reported, instead of an escape sequence with pieces missing.
@(test)
test_alloc_allocation_failures :: proc(t: ^testing.T) {
	for fail_at := 0; ; fail_at += 1 {
		fa: mem.Failing_Allocator
		mem.failing_allocator_init(&fa, context.allocator, fail_at)
		s, err := ansi.color_alloc("hello, coloured world", "1;31", mem.failing_allocator(&fa))
		defer delete(s)
		if fa.count <= fail_at {
			testing.expect_value(t, err, nil)
			testing.expect_value(t, s, "\x1b[1;31mhello, coloured world\x1b[0m")
			break
		}
		testing.expectf(t, err == .Out_Of_Memory && s == "", "allocation %d failed, got %q, %v", fail_at, s, err)
	}
}
