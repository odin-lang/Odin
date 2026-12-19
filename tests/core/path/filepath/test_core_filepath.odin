// Tests "path.odin" in "core:path/filepath".
package test_core_filepath

import "core:fmt"
import "core:path/filepath"
import "core:testing"

@(test)
test_split_list :: proc(t: ^testing.T) {
	when filepath.LIST_SEPARATOR == ';' {
		test_split_list_windows(t)
	} else {
		test_split_list_unix(t)
	}
}

test_split_list_windows :: proc(t: ^testing.T) {
	Datum :: struct {
		i: int,
		v: string,
		e: [3]string,
	}
	@static data := []Datum{
		{ 0, "C:\\Odin;C:\\Visual Studio;\"C:\\Some Other\"",
			[3]string{"C:\\Odin", "C:\\Visual Studio", "C:\\Some Other"} }, // Issue #1537
		{ 1, "a;;b", [3]string{"a", "", "b"} },
		{ 2, "a;b;", [3]string{"a", "b", ""} },
		{ 3, ";a;b", [3]string{"", "a", "b"} },
		{ 4, ";;", [3]string{"", "", ""} },
		{ 5, "\"a;b\"c;d;\"f\"", [3]string{"a;bc", "d", "f"} },
		{ 6, "\"a;b;c\";d\";e\";f", [3]string{"a;b;c", "d;e", "f"} },
	}

	for d, i in data {
		assert(i == d.i, fmt.tprintf("wrong data index: i %d != d.i %d\n", i, d.i))
		r, _ := filepath.split_list(d.v, context.allocator)
		defer delete_split(r)
		testing.expect(t, len(r) == len(d.e), fmt.tprintf("i:%d %s(%s) len(r) %d != len(d.e) %d", i, #procedure, d.v, len(r), len(d.e)))
		if len(r) == len(d.e) {
			for _, j in r {
				testing.expect(t, r[j] == d.e[j], fmt.tprintf("i:%d %s(%v) -> %v[%d] != %v", i, #procedure, d.v, r[j], j, d.e[j]))
			}
		}
	}

	{
		v := ""
		r, _ := filepath.split_list(v, context.allocator)
		defer delete_split(r)
		testing.expect(t, r == nil, fmt.tprintf("%s(%s) -> %v != nil", #procedure, v, r))
	}
	{
		v := "a"
		r, _ := filepath.split_list(v, context.allocator)
		defer delete_split(r)
		testing.expect(t, len(r) == 1, fmt.tprintf("%s(%s) len(r) %d != 1", #procedure, v, len(r)))
		if len(r) == 1 {
			testing.expect(t, r[0] == "a", fmt.tprintf("%s(%v) -> %v[0] != a", #procedure, v, r[0]))
		}
	}
}

test_split_list_unix :: proc(t: ^testing.T) {
	Datum :: struct {
		v: string,
		e: [3]string,
	}
	@static data := []Datum{
		{ "/opt/butler:/home/fancykillerpanda/Projects/Odin/Odin:/usr/local/sbin",
			[3]string{"/opt/butler", "/home/fancykillerpanda/Projects/Odin/Odin", "/usr/local/sbin"} }, // Issue #1537
		{ "a::b", [3]string{"a", "", "b"} },
		{ "a:b:", [3]string{"a", "b", ""} },
		{ ":a:b", [3]string{"", "a", "b"} },
		{ "::", [3]string{"", "", ""} },
		{ "\"a:b\"c:d:\"f\"", [3]string{"a:bc", "d", "f"} },
		{ "\"a:b:c\":d\":e\":f", [3]string{"a:b:c", "d:e", "f"} },
	}

	for d in data {
		r, _ := filepath.split_list(d.v, context.allocator)
		defer delete_split(r)
		testing.expectf(t, len(r) == len(d.e), "%s len(r) %d != len(d.e) %d", d.v, len(r), len(d.e))
		if len(r) == len(d.e) {
			for _, j in r {
				testing.expectf(t, r[j] == d.e[j], "%v -> %v[%d] != %v", d.v, r[j], j, d.e[j])
			}
		}
	}

	{
		v := ""
		r, _ := filepath.split_list(v, context.allocator)
		testing.expectf(t, r == nil, "'%s' -> '%v' != nil", v, r)
	}
	{
		v := "a"
		r, _ := filepath.split_list(v, context.allocator)
		defer delete_split(r)
		testing.expectf(t, len(r) == 1, "'%s' len(r) %d != 1", v, len(r))
		if len(r) == 1 {
			testing.expectf(t, r[0] == "a", "'%v' -> %v[0] != a", v, r[0])
		}
	}
}

@(private)
delete_split :: proc(s: []string) {
	for part in s {
		delete(part)
	}
	delete(s)
}

@(test)
test_stem :: proc(t: ^testing.T) {
	@static stem := [][2]string{
		{"builder.tar.gz",   "builder.tar"},
		{"./builder.tar.gz", "builder.tar"},
		{"./builder/",       ""},
	}

	@static short_stem := [][2]string{
		{"builder.tar",   "builder"},
		{"./builder.tar", "builder"},
		{"./builder/",    ""},
	}

	for d in stem {
		testing.expect_value(t, filepath.stem(d[0]), d[1])
	}

	for d in short_stem {
		testing.expect_value(t, filepath.short_stem(d[0]), d[1])
	}
}

@(test)
test_dir :: proc(t: ^testing.T) {
	@static dirs := [][2]string{
		{"../bin/css",   "../bin"},
		{"/bin/usr/",    "/bin/usr"},
		{"W:/Odin/odin", "W:/Odin"},
		{"",             "."},
	}
	when ODIN_OS == .Windows {
		@static os_dirs := [][2]string{
			{"W:\\Odin\\odin", "W:\\Odin"},
			{"W:/odin",        "W:/"},
		}
	} else {
		@static os_dirs := [][2]string{
			{"/bin", "/"},
		}
	}

	for d in dirs {
		testing.expect_value(t, filepath.dir(d[0]), d[1])
	}
	for d in os_dirs {
		testing.expect_value(t, filepath.dir(d[0]), d[1])
	}
}