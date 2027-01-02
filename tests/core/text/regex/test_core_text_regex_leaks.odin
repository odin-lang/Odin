package test_core_text_regex

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:text/regex"
import "core:text/regex/optimizer"
import "core:text/regex/parser"
import "core:time"

@(private="file")
Failing_Allocator :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int,
}

@(private="file")
failing_allocator_proc :: proc(
	data: rawptr, mode: runtime.Allocator_Mode,
	size, alignment: int, old_memory: rawptr, old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	fa := (^Failing_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if fa.count == fa.fail_at {
			fa.count += 1
			return nil, .Out_Of_Memory
		}
		fa.count += 1
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private="file")
failing_allocator :: proc(fa: ^Failing_Allocator) -> runtime.Allocator {
	return {procedure = failing_allocator_proc, data = fa}
}

@test
test_tokenizer_error_inside_scan_terminates :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, time.Minute)

	patterns := [?]string{
		"#\x00",
		"#\xff",
		"a#\x00b",
		"a{\x00",
		"a{1\x00}",
		"a{1,\x00}",
		"a{1\xff}",
		"a{\xef\xbb\xbf}",
		"\\p{\x00\x00\x00",
	}
	flag_sets := [?]regex.Flags{{}, {.Ignore_Whitespace}, {.Unicode}, {.Ignore_Whitespace, .Unicode, .No_Optimization}}

	for pattern in patterns {
		for flags in flag_sets {
			rex, err := regex.create(pattern, flags)
			testing.expectf(t, err != nil, "%q %v: expected an error", pattern, flags)
			regex.destroy(rex)
		}
	}
}

@test
test_write_node_frees_its_alternation_list :: proc(t: ^testing.T) {
	node: parser.Node
	err: parser.Error
	{
		context.allocator = context.temp_allocator
		node, err = parser.parse("a|b|c", {})
	}
	testing.expect_value(t, err, nil)

	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	parser.write_node(strings.to_writer(&sb), node)
	testing.expect_value(t, strings.to_string(sb), "《《a|b》|c》")
}

@test
test_repetition_at_the_limit_still_compiles :: proc(t: ^testing.T) {
	check_expression(t, "^a{3}$",   "aaa",   "aaa")
	check_expression(t, "^a{,3}$",  "aa",    "aa")
	check_expression(t, "^a{2,}$",  "aaaa",  "aaaa")
	check_expression(t, "^a{1,3}$", "aaa",   "aaa")

	rex, err := regex.create("a{1000}")
	defer regex.destroy(rex)
	testing.expect_value(t, err, nil)
}

@test
test_preallocate_capture_oom :: proc(t: ^testing.T) {
	for k in 0 ..< 2 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		fa := Failing_Allocator{backing = mem.tracking_allocator(&track), fail_at = k}
		capture := regex.preallocate_capture(failing_allocator(&fa))
		testing.expectf(t, len(capture.groups) == 0 && len(capture.pos) == 0, "k=%d: partial capture", k)
		regex.destroy(capture, mem.tracking_allocator(&track))
		testing.expectf(t, len(track.allocation_map) == 0, "k=%d: %d leaked", k, len(track.allocation_map))
	}
}

@test
test_optimizer_compaction_and_no_map_leak :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 10 * time.Second)

	// 1. Direct Node_Rune_Class optimization under Tracking_Allocator must allocate 0 leaked maps
	//    and canonicalize duplicates, contiguous runs, overlapping/adjacent ranges, and covered runes.
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)

		{
			context.allocator = mem.tracking_allocator(&track)

			cls: parser.Node_Rune_Class
			cls.negating = true
			// Duplicates ('x', 'm'), contiguous run ('m','n','o'), isolated runes ('0', 'f', 'z'),
			// and runes at exact range boundaries ('b', 'c', 'd', 'h', 'j').
			append(&cls.runes, 'z', 'x', 'o', 'm', 'n', 'x', 'm', '0', 'b', 'c', 'd', 'f', 'h', 'j')
			// Unsorted overlapping, nested, touching, strictly adjacent ([b-c] + [d-e]), and separated ranges:
			// [h-i] + [i-j] -> [h-j] (1 merge); [b-c] + [d-e] -> [b-e] (1 merge); [b-e] + [b-d] -> [b-e] (1 merge).
			append(&cls.ranges,
				parser.Rune_Class_Range{'h', 'i'},
				parser.Rune_Class_Range{'d', 'e'},
				parser.Rune_Class_Range{'i', 'j'},
				parser.Rune_Class_Range{'b', 'c'},
				parser.Rune_Class_Range{'b', 'd'},
			)

			opt_node, changes := optimizer.optimize(&cls, {})
			// Exact change count: 1 (dedup) + 2 (ranges b-d, m-o) + 4 (range merges) + 2 (runes h,j absorbed) = 9
			testing.expect_value(t, changes, 9)
			opt_cls, is_cls := opt_node.(^parser.Node_Rune_Class)
			testing.expect(t, is_cls, "expected ^Node_Rune_Class")
			if is_cls {
				expected_runes := [?]rune{'0', 'f', 'x', 'z'}
				expected_ranges := [?]parser.Rune_Class_Range{{'b', 'e'}, {'h', 'j'}, {'m', 'o'}}
				testing.expect_value(t, len(opt_cls.runes), len(expected_runes))
				for r, idx in expected_runes {
					if idx < len(opt_cls.runes) {
						testing.expect_value(t, opt_cls.runes[idx], r)
					}
				}
				testing.expect_value(t, len(opt_cls.ranges), len(expected_ranges))
				for rg, idx in expected_ranges {
					if idx < len(opt_cls.ranges) {
						testing.expect_value(t, opt_cls.ranges[idx], rg)
					}
				}

				// Second fixpoint pass on canonical class must report 0 changes.
				_, second_changes := optimizer.optimize_subtree(opt_node, {})
				testing.expect_value(t, second_changes, 0)
			}

			delete(cls.runes)
			delete(cls.ranges)
		}

		testing.expect_value(t, len(track.bad_free_array), 0)
		testing.expect_value(t, len(track.allocation_map), 0)
	}

	// 2. When all runes collapse into ranges (e.g. [cba]), backing dynamic rune slice is freed cleanly.
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)

		{
			context.allocator = mem.tracking_allocator(&track)
			cls: parser.Node_Rune_Class
			append(&cls.runes, 'c', 'a', 'b')
			_, changes_cba := optimizer.optimize(&cls, {})
			testing.expect_value(t, changes_cba, 1)
			testing.expect_value(t, len(cls.runes), 0)
			testing.expect_value(t, len(cls.ranges), 1)
			if len(cls.ranges) == 1 {
				testing.expect_value(t, cls.ranges[0], parser.Rune_Class_Range{'a', 'c'})
			}
			delete(cls.ranges)
		}

		testing.expect_value(t, len(track.bad_free_array), 0)
		testing.expect_value(t, len(track.allocation_map), 0)
	}

	// 2b. Exact change counts on single-rune class reduction (`[a]` -> `a`) and concatenation nil compaction.
	{
		context.allocator = context.temp_allocator
		ast_single, err_s := parser.parse("[a]", {})
		testing.expect_value(t, err_s, nil)
		opt_single, ch_s := optimizer.optimize_subtree(ast_single, {})
		_, is_rune := opt_single.(^parser.Node_Rune)
		testing.expect(t, is_rune, "expected [a] to reduce to ^Node_Rune")
		testing.expect_value(t, ch_s, 1)

		ast_cat, err_c := parser.parse("a[]b[]c", {})
		testing.expect_value(t, err_c, nil)
		opt_cat, ch_c := optimizer.optimize_subtree(ast_cat, {})
		cat_node, is_cat := opt_cat.(^parser.Node_Concatenation)
		testing.expect(t, is_cat, "expected ^Node_Concatenation")
		if is_cat {
			testing.expect_value(t, len(cat_node.nodes), 3)
		}
		// 2 nil children compacted out of concatenation = 2
		testing.expect_value(t, ch_c, 2)
	}

	// 3. End-to-end parity across concatenation nil-compaction, class union, and common prefix elimination.
	check_expression(t, `^a[]b[][]c$`, "abc", "abc")
	check_expression(t, `^a[]b[][]c$`, "ab")
	check_expression(t, `^(?:[a-c0]|[d-f2])+$`, "0abcdef2", "0abcdef2")
	check_expression(t, `^(?:[a-c0]|[d-f2])+$`, "1")
	check_expression(t, `^(?:prefix_alpha|prefix_bravo)$`, "prefix_alpha", "prefix_alpha")
	check_expression(t, `^(?:prefix_alpha|prefix_bravo)$`, "prefix_bravo", "prefix_bravo")
	check_expression(t, `^(?:prefix_alpha|prefix_bravo)$`, "prefix_charlie")
}
