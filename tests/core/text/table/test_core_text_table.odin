package test_core_text_table

import "core:io"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:text/table"

PLAIN :: `+--------------+
|    Fruit     |
+--------+-----+
| Name   | Qty |
+--------+-----+
| apples | 3   |
+--------+-----+
`

MARKDOWN :: `|  Name  | Qty |
|:-------|:----|
| apples | 3   |
`

HTML :: "<table>\n" +
	"\t<caption>Fruit</caption>\n" +
	"\t<thead>\n\t\t<tr>\n" +
	"\t\t\t<th align=\"left\">Name</th>\n" +
	"\t\t\t<th align=\"left\">Qty</th>\n" +
	"\t\t</tr>\n\t</thead>\n" +
	"\t<tbody>\n\t\t<tr>\n" +
	"\t\t\t<td align=\"left\">apples</td>\n" +
	"\t\t\t<td align=\"left\">3</td>\n" +
	"\t\t</tr>\n\t</tbody>\n" +
	"</table>\n"

@(test)
test_allocation_failures :: proc(t: ^testing.T) {
	// Same characters as the plain table, so the decorated one renders as PLAIN.
	decorations := table.Decorations{"+", "+", "+", "+", "+", "+", "+", "+", "+", "|", "-"}
	render :: proc(tbl: ^table.Table, out: []strings.Builder, decorations: table.Decorations) -> table.Error {
		table.caption(tbl, "Fruit")
		table.padding(tbl, 1, 1)
		table.header(tbl, "Name", "Qty") or_return
		table.row(tbl, "apples", 3) or_return
		table.write_plain_table(strings.to_writer(&out[0]), tbl) or_return
		table.write_markdown_table(strings.to_writer(&out[1]), tbl) or_return
		table.write_html_table(strings.to_writer(&out[2]), tbl) or_return
		return table.write_decorated_table(strings.to_writer(&out[3]), tbl, decorations)
	}

	for fail_at := 0; ; fail_at += 1 {
		fa: mem.Failing_Allocator
		mem.failing_allocator_init(&fa, context.allocator, fail_at)
		allocator := mem.failing_allocator(&fa)

		// The cells and the builders use `allocator`; formatted text goes to the arena.
		arena_buf: [256]byte
		arena: mem.Arena
		mem.arena_init(&arena, arena_buf[:])
		tbl: table.Table
		table.init(&tbl, &arena, allocator)
		// One builder per writer, so that the builder growths fall into each writer.
		out: [4]strings.Builder
		for &b in out {
			strings.builder_init(&b, allocator)
		}
		err := render(&tbl, out[:], decorations)

		done := fa.count <= fail_at
		if done {
			testing.expect_value(t, err, nil)
			testing.expect_value(t, strings.to_string(out[0]), PLAIN)
			testing.expect_value(t, strings.to_string(out[1]), MARKDOWN)
			testing.expect_value(t, strings.to_string(out[2]), HTML)
			testing.expect_value(t, strings.to_string(out[3]), PLAIN)
		} else {
			testing.expectf(t, err == mem.Allocator_Error.Out_Of_Memory || err == io.Error.Short_Write, "allocation %d failed, got %v", fail_at, err)
		}
		table.destroy(&tbl)
		for &b in out {
			strings.builder_destroy(&b)
		}
		if done {
			break
		}
	}
}

// A value formatted on the format allocator reports a failed allocation instead of a cut cell.
@(test)
test_format_allocation_failures :: proc(t: ^testing.T) {
	for fail_at := 0; ; fail_at += 1 {
		// An arena behind the failing allocator, as `destroy` frees all of the format allocator.
		arena_buf: [256]byte
		arena: mem.Arena
		mem.arena_init(&arena, arena_buf[:])
		fa: mem.Failing_Allocator
		mem.failing_allocator_init(&fa, mem.arena_allocator(&arena), fail_at)
		tbl: table.Table
		table.init(&tbl, mem.failing_allocator(&fa), context.allocator)
		testing.expect_value(t, table.header(&tbl, "Name", "Qty", "Sizes"), nil)
		err := table.row(&tbl, "apples", 3, []int{1, 22, 333})

		done := fa.count <= fail_at
		if done {
			testing.expect_value(t, err, nil)
			testing.expect_value(t, table.get_cell(&tbl, 1, 2).text, "[1, 22, 333]")
		} else {
			testing.expectf(t, err == .Out_Of_Memory, "allocation %d failed, got %v", fail_at, err)
		}
		table.destroy(&tbl)
		if done {
			break
		}
	}
}
