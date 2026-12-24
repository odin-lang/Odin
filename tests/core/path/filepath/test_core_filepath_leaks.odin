package test_core_filepath
import "core:mem"
import "core:path/slashpath"
import "core:testing"

@(test)
test_slashpath_new_clones :: proc(t: ^testing.T) {
	Case :: struct {
		path, base, name: string,
	}
	cases := [?]Case{
		{"",            ".",        ""},
		{"/",           "/",        ""},
		{"///",         "/",        ""},
		{"a/b.txt",     "b.txt",    "b"},
		{"a/b/",        "b",        ""},
		{"/a/b.tar.gz", "b.tar.gz", "b.tar"},
		{"noext",       "noext",    "noext"},
	}

	for c in cases {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
		allocator := mem.tracking_allocator(&track)

		b := slashpath.base(c.path, true, allocator)
		testing.expectf(t, b == c.base, "base(%q) = %q; want %q", c.path, b, c.base)
		delete(b, allocator)

		n := slashpath.name(c.path, true, allocator)
		testing.expectf(t, n == c.name, "name(%q) = %q; want %q", c.path, n, c.name)
		delete(n, allocator)

		testing.expectf(t, len(track.allocation_map) == 0, "%q: %d leaked", c.path, len(track.allocation_map))
		testing.expectf(t, len(track.bad_free_array) == 0, "%q: %d bad frees", c.path, len(track.bad_free_array))
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_slashpath_allocation_failures :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, fail_at: int, got: string, err: mem.Allocator_Error, want: string, allocator: mem.Allocator, loc := #caller_location) {
		if err != nil {
			testing.expectf(t, err == .Out_Of_Memory && got == "", "allocation %d failed: got %q, %v", fail_at, got, err, loc = loc)
		} else {
			testing.expectf(t, got == want, "allocation %d failed: got %q, want %q", fail_at, got, want, loc = loc)
		}
		delete(got, allocator)
	}

	for fail_at := 0; ; fail_at += 1 {
		fa: mem.Failing_Allocator
		mem.failing_allocator_init(&fa, context.allocator, fail_at)
		allocator := mem.failing_allocator(&fa)

		s, err := slashpath.clean("a//b/./c/../d/", allocator) // rewritten in the lazy buffer
		check(t, fail_at, s, err, "a/b/d", allocator)
		s, err = slashpath.clean("/usr/lib", allocator) // already clean, cloned
		check(t, fail_at, s, err, "/usr/lib", allocator)
		s, err = slashpath.clean("", allocator)
		check(t, fail_at, s, err, ".", allocator)
		s, err = slashpath.dir("a/b/c", allocator)
		check(t, fail_at, s, err, "a/b", allocator)
		s, err = slashpath.join({"a", "b/../c"}, allocator)
		check(t, fail_at, s, err, "a/c", allocator)
		s, err = slashpath.base("x/y.txt", true, allocator)
		check(t, fail_at, s, err, "y.txt", allocator)
		s, err = slashpath.ext("x/y.txt", true, allocator)
		check(t, fail_at, s, err, ".txt", allocator)
		s, err = slashpath.name("x/y.txt", true, allocator)
		check(t, fail_at, s, err, "y", allocator)

		elems, elems_err := slashpath.split_elements("a/b/c", allocator)
		if elems_err != nil {
			testing.expectf(t, elems_err == .Out_Of_Memory && elems == nil, "allocation %d failed: got %v, %v", fail_at, elems, elems_err)
		} else {
			testing.expectf(t, len(elems) == 3 && elems[0] == "a" && elems[1] == "b" && elems[2] == "c", "allocation %d failed: got %v", fail_at, elems)
		}
		delete(elems, allocator)

		if fa.count <= fail_at {
			break
		}
	}

	// With allocator == context.temp_allocator, join skips its temp guard, so strings.join allocates on it as well.
	temp := context.temp_allocator
	for fail_at := 0; ; fail_at += 1 {
		fa: mem.Failing_Allocator
		mem.failing_allocator_init(&fa, temp, fail_at)
		context.temp_allocator = mem.failing_allocator(&fa)
		s, err := slashpath.join({"a", "b"}, context.temp_allocator)
		check(t, fail_at, s, err, "a/b", context.temp_allocator)
		if fa.count <= fail_at {
			break
		}
	}
}
