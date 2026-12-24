package test_core_text_i18n

import "core:mem"
import "core:slice"
import "core:testing"
import "core:text/i18n"

@(test)
test_parse_mo_file_allocator :: proc(t: ^testing.T) {
	arg_track, ctx_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&arg_track, context.allocator)
	defer mem.tracking_allocator_destroy(&arg_track)
	mem.tracking_allocator_init(&ctx_track, context.allocator)
	defer mem.tracking_allocator_destroy(&ctx_track)
	ctx_track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
	arg := mem.tracking_allocator(&arg_track)

	{
		context.allocator = mem.tracking_allocator(&ctx_track)
		catalog, err := i18n.parse_mo_file(TEST_SUITE_PATH + "contextual_plurals.mo", allocator = arg)
		testing.expect_value(t, err, nil)
		i18n.destroy(catalog, arg)
	}
	testing.expect_value(t, ctx_track.total_allocation_count, 0)
	testing.expect_value(t, len(ctx_track.bad_free_array), 0)
	testing.expect_value(t, len(arg_track.allocation_map), 0)
}

@(test)
test_parse_allocation_failures :: proc(t: ^testing.T) {
	suites := [?]Test_Suite{
		{file = TEST_SUITE_PATH + "contextual_plurals.mo", loader = i18n.parse_mo_file},
		{file = TEST_SUITE_PATH + "nl_NL-qt-ts.ts",       loader = i18n.parse_qt_linguist_file},
	}
	for suite in suites {
		want, want_err := suite.loader(suite.file, suite.options, suite.plural, context.allocator)
		defer i18n.destroy(want)
		testing.expect_value(t, want_err, i18n.Error.None)

		for fail_at := 0; ; fail_at += 1 {
			fa: mem.Failing_Allocator
			mem.failing_allocator_init(&fa, context.allocator, fail_at)
			allocator := mem.failing_allocator(&fa)
			cat, err := suite.loader(suite.file, suite.options, suite.plural, allocator)
			defer i18n.destroy(cat, allocator)
			// Some failures do no harm (one in xml.destroy, or the interner's first map), so success is fine if the catalog is whole.
			if err == .None {
				testing.expectf(t, same_catalog(cat, want), "%v: allocation %d failed, got success with a wrong catalog", suite.file, fail_at)
			} else {
				testing.expectf(t, err == .Allocation_Failed, "%v: allocation %d failed, got %v", suite.file, fail_at, err)
			}
			if fa.count <= fail_at {
				testing.expect_value(t, err, i18n.Error.None)
				break
			}
		}
	}
}

@(private="file")
same_catalog :: proc(a, b: ^i18n.Translation) -> bool {
	if len(a.k_v) != len(b.k_v) {
		return false
	}
	for name, section in a.k_v {
		other, has_section := b.k_v[name]
		if !has_section || len(section) != len(other) {
			return false
		}
		for key, forms in section {
			other_forms, has_key := other[key]
			if !has_key || !slice.equal(forms, other_forms) {
				return false
			}
		}
	}
	return true
}
