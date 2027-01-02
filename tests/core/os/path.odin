package tests_core_os

import "core:fmt"
import "core:os"
import "core:log"
import "core:testing"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"

@(test)
test_executable :: proc(t: ^testing.T) {
	path, err := os.get_executable_path(context.allocator)
	defer delete(path)

	log.infof("executable path: %q", path)

	// NOTE: some sanity checks that should always be the case, at least in the CI.

	testing.expect_value(t, err, nil)
	testing.expect(t, len(path) > 0)
	testing.expect(t, os.is_absolute_path(path))
	_, filename := os.split_path(os.args[0])
	testing.expectf(t, strings.contains(path, filename), "expected the executable path to contain the base of os.args[0] which is %q", filename)
}

@(private="file")
posix_to_dos_path :: proc(path: string) -> string {
	if len(path) == 0 {
		return path
	}
	path := path
	path, _ = strings.replace_all(path, `/`, `\`, context.temp_allocator)
	if path[0] == '\\' {
		path = strings.concatenate({"C:", path}, context.temp_allocator)
	}
	return path
}

@(test)
test_clean_path :: proc(t: ^testing.T) {
	Test_Case :: struct{
		path:     string,
		expected: string,
	}

	when ODIN_OS == .Windows {
		unc_cases := [?]Test_Case {
			{`\\server\share\path\file.ext`,       `\\server\share\path\file.ext`},
			{`//server\share/path\file.ext`,       `\\server\share\path\file.ext`},
			{`/\192.168.0.10\share/path\file.ext`, `\\192.168.0.10\share\path\file.ext`},
			{`\\?\C:/Users/Foo/path\file.ext`,     `\\?\C:\Users\Foo\path\file.ext`},
			{`\\?\\localhost\share\file.ext`,      `\\?\\localhost\share\file.ext`},
			{`//?\/192.168.0.10\share\file.ext`,   `\\?\\192.168.0.10\share\file.ext`},
			{`\\.\PhysicalDrive3`,                 `\\.\PhysicalDrive3`},
			{`/\./PhysicalDrive3`,                 `\\.\PhysicalDrive3`},
		}
		for tc in unc_cases {
			joined, err := os.clean_path(tc.path, context.temp_allocator)
			testing.expectf(t, joined == tc.expected && err == nil, "expected clean_path(%q) -> %q; got: %q, %v", tc.path, tc.expected, joined, err)
		}
	}

	when os.Path_Separator == '\\' {
		test_cases := [?]Test_Case {
			{`W:/odin\examples\demo/demo.odin`,    `W:\odin\examples\demo\demo.odin`},
			{`C:\a\..\..`,                         `C:\`},
			{`C:\a\..`,                            `C:\`},
			{`C:\あ/a/..`,                          `C:\あ`},
			{`C:\あ/a/../あ`,                       `C:\あ\あ`},
			{`\a`,                                 `\a`},
			{`/a/../b/`,                           `\b`},
			{`\`,                                  `\`},
			{`\..\..`,                             `\`},
			{`a\..\..`,                            `..`},
		}
	} else {
		test_cases := [?]Test_Case {
			{`../../foo/../../`,      `../../..`},
			{`../../foo/..`,          `../..`},
			{`../../foo`,             `../../foo`},
			{`../..`,                 `../..`},
			{`.././foo`,              `../foo`},
			{`..`,                    `..`},
			{`.`,                     `.`},
			{`.foo`,                  `.foo`},
			{`/../../foo/../../`,     `/`},
			{`/../`,                  `/`},
			{`/..`,                   `/`},
			{`/`,                     `/`},
			{`//home/foo/bar/../../`, `/home`},
			{`/a/../..`,              `/`},
			{`/a/../`,                `/`},
			{`/a/あ`,                 `/a/あ`},
			{`/a/あ/..`,              `/a`},
			{`/あ/a/..`,              `/あ`},
			{`/あ/a/../あ`,           `/あ/あ`},
			{`/home/../`,             `/`},
			{`/home/..`,              `/`},
			{`/home/foo/../../usr`,   `/usr`},
			{`/home/foo/../..`,       `/`},
			{`/home/foo/../`,         `/home`},
			{``,                      `.`},
			{`a/..`,                  `.`},
			{`a`,                     `a`},
			{`abc//.//../foo`,        `foo`},
			{`foo`,                   `foo`},
			{`home/foo/bar/../../`,   `home`},
		}
	}

	for tc in test_cases {
		joined, err := os.clean_path(tc.path, context.temp_allocator)
		testing.expectf(t, joined == tc.expected && err == nil, "expected clean_path(%q) -> %q; got: %q, %v", tc.path, tc.expected, joined, err)
	}
}

@(test)
replace_path_separators :: proc(t: ^testing.T) {
	{
		P :: "W:/Odin/core/os/path.odin"

		p1, _ := os.replace_path_separators(P, '😀', context.temp_allocator)
		testing.expect_value(t, p1, "W:😀Odin😀core😀os😀path.odin")

		p2, _ := os.replace_path_separators(P, '|', context.temp_allocator)
		testing.expect_value(t, p2, "W:|Odin|core|os|path.odin")
	}

	{
		P :: "W:/恥知らずなフクロウ/path.odin"

		p1, _ := os.replace_path_separators(P, '😀', context.temp_allocator)
		testing.expect_value(t, p1, "W:😀恥知らずなフクロウ😀path.odin")
	}
}

@(test)
test_is_absolute_path :: proc(t: ^testing.T) {
	when os.Path_Separator == '\\' {
		testing.expect(t, os.is_absolute_path(`C:\Windows`))
	} else {
		testing.expect(t, os.is_absolute_path("/home"))
	}
	testing.expect(t, !os.is_absolute_path("home"))
}

when ODIN_OS == .WASI {
	@(test)
	test_get_absolute_path_wasi :: proc(t: ^testing.T) {
		Test_Case :: struct {
			path, expected: string,
		}

		test_cases := [?]Test_Case {
			{``,              `/`},
			{`.`,             `/`},
			{`..`,            `/`},
			{`../..`,         `/`},
			{`a`,             `/a`},
			{`a/b/../c`,      `/a/c`},
			{`a//b/./`,       `/a/b`},
			{`/`,             `/`},
			{`//x/./y/`,      `/x/y`},
			{`/../x`,         `/x`},
			{`/no/such/あ/..`, `/no/such`},
		}

		for tc in test_cases {
			abs, err := os.get_absolute_path(tc.path, context.temp_allocator)
			testing.expectf(t, abs == tc.expected && err == nil, "expected get_absolute_path(%q) -> %q; got: %q, %v", tc.path, tc.expected, abs, err)
		}
	}
}

@(test)
test_get_relative_path :: proc(t: ^testing.T) {
	Test_Case :: struct {
		base, target: string,
		expected: string,
	}

	Fail_Case :: struct {
		base, target: string,
	}

	test_cases := [?]Test_Case {
		{"",                   "foo",              "foo"},
		{".",                  "foo",              "foo"},
		{"/",                  "/",                "."},
		{"/",                  "/home/alice/bert", "home/alice/bert"},
		{"/a",                 "/b",               "../b"},
		{"/あ",                "/あ/a",            "a"},
		{"/a",                 "/a/あ",            "あ"},
		{"/あ",                "/い",              "../い"},
		{"/a",                 "/usr",             "../usr"},
		{"/home",              "/",                ".."},
		{"/home",              "/home/alice/bert", "alice/bert"},
		{"/home/foo",          "/",                "../.."},
		{"/home/foo",          "/home",            ".."},
		{"/home/foo",          "/home/alice/bert", "../alice/bert"},
		{"/home/foo",          "/home/foo",        "."},
		{"/home/foo",          "/home/foo/bar",    "bar"},
		{"/home/foo/bar",      "/home",            "../.."},
		{"/home/foo/bar",      "/home/alice/bert", "../../alice/bert"},
		{"/home/foo/bar/bert", "/home/alice/bert", "../../../alice/bert"},
		{"/www",               "/mount",           "../mount"},
		{"foo",                ".",                ".."},
		{"foo",                "bar",              "../bar"},
		{"foo",                "bar",              "../bar"},
		{"foo",                "../bar",           "../../bar"},
		{"foo",                "foo",              "."},
		{"foo",                "foo/bar",          "bar"},
		{"home/foo/bar",       "home/alice/bert",  "../../alice/bert"},
	}

	fail_cases := [?]Fail_Case {
		{"", "/home"},
		{"/home", ""},
		{"..", ""},
	}

	when os.Path_Separator == '\\' {
		for &tc in test_cases {
			tc.base = posix_to_dos_path(tc.base)
			tc.target = posix_to_dos_path(tc.target)
			// Make one part all capitals to test case-insensitivity.
			tc.target = strings.to_upper(tc.target, context.temp_allocator)
			tc.expected = posix_to_dos_path(tc.expected)
		}
		for &tc in fail_cases {
			tc.base = posix_to_dos_path(tc.base)
			tc.target = posix_to_dos_path(tc.target)
		}
	}

	for tc in test_cases {
		result, err := os.get_relative_path(tc.base, tc.target, context.temp_allocator)
		joined, err2 := os.join_path({tc.base, result}, context.temp_allocator)

		when os.Path_Separator == '\\' {
			passed          := strings.equal_fold(result, tc.expected) && err == nil
			join_guaranteed := strings.equal_fold(joined, tc.target) && err2 == nil
		} else {
			passed          := result == tc.expected && err == nil
			join_guaranteed := joined == tc.target && err2 == nil
		}
		testing.expectf(t, passed, "expected get_relative_path(%q, %q) -> %q; got %q, %v", tc.base, tc.target, tc.expected, result, err)
		testing.expectf(t, join_guaranteed, "join_path({{%q, %q}}) guarantee of get_relative_path(%q, %q) failed; got %q, %v instead", tc.base, result, tc.base, tc.target, joined, err2)
	}

	for tc in fail_cases {
		result, err := os.get_relative_path(tc.base, tc.target, context.temp_allocator)
		testing.expectf(t, result == "" && err != nil, "expected get_relative_path(%q, %q) to fail, got %q, %v", tc.base, tc.target, result, err)
	}
}

@(test)
test_split_path :: proc(t: ^testing.T) {
	Test_Case :: struct {
		path: string,
		dir, filename: string,
	}

	test_cases := [?]Test_Case {
		{ "",                     "",          "" },
		{ "/",                    "/",         "" },
		{ "/a",                   "/",         "a" },
		{ "readme.txt",           "",          "readme.txt" },
		{ "/readme.txt",          "/",         "readme.txt" },
		{ "/var/readme.txt",      "/var",      "readme.txt" },
		{ "/home/foo/bar.tar.gz", "/home/foo", "bar.tar.gz" },
	}

	when os.Path_Separator == '\\' {
		for &tc in test_cases {
			tc.path = posix_to_dos_path(tc.path)
			tc.dir = posix_to_dos_path(tc.dir)
			tc.filename = posix_to_dos_path(tc.filename)
		}
	}

	for tc in test_cases {
		dir, filename := os.split_path(tc.path)
		testing.expectf(t, dir == tc.dir && filename == tc.filename, "expected split_path(%q) -> %q, %q; got: %q, %q", tc.path, tc.dir, tc.filename, dir, filename)
	}
}

@(test)
test_join_path :: proc(t: ^testing.T) {
	Test_Case :: struct {
		elems: []string,
		expected: string,
	}

	test_cases := [?]Test_Case {
		{ {""                            }, ""          },
		{ {"/"                           }, "/"         },
		{ {"home"                        }, "home"      },
		{ {"home", ""                    }, "home"      },
		{ {"/home", ""                   }, "/home"     },
		{ {"", "home"                    }, "home"      },
		{ {"", "/home"                   }, "/home"     },
		{ {"", "/home", "", "foo"        }, "/home/foo" },
		{ {"", "home", "", "", "foo", "" }, "home/foo"  },
	}

	when os.Path_Separator == '\\' {
		for &tc in test_cases {
			for &elem in tc.elems {
				elem = posix_to_dos_path(elem)
			}
			tc.expected = posix_to_dos_path(tc.expected)
		}
	}

	for tc in test_cases {
		result, err := os.join_path(tc.elems, context.temp_allocator)
		testing.expectf(t, result == tc.expected && err == nil, "expected join_path(%v) -> %q; got: %q, %v", tc.elems, tc.expected, result, err)
	}

	when os.Path_Separator == '\\' {
		dos_cases := [?]Test_Case {
			{ {"/", "a"},                 `\a`                },
			{ {"/", "/a"},                `\a`                },
			{ {"//", "b"},                `\b`                },
			{ {`\`, "..", "a"},           `\a`                },
			{ {`C:`, `\a`},               `C:\a`              },
			{ {"a", `\b`},                `a\b`               },
		}
		for tc in dos_cases {
			result, err := os.join_path(tc.elems, context.temp_allocator)
			testing.expectf(t, result == tc.expected && err == nil, "expected join_path(%v) -> %q; got: %q, %v", tc.elems, tc.expected, result, err)
		}
	}
	when ODIN_OS == .Windows {
		result, err := os.join_path({`\\server\share`, "a"}, context.temp_allocator)
		testing.expectf(t, result == `\\server\share\a` && err == nil, "expected join_path(%v) -> %q; got: %q, %v", []string{`\\server\share`, "a"}, `\\server\share\a`, result, err)
	}
}

@(test)
test_split_filename :: proc(t: ^testing.T) {
	Test_Case :: struct {
		filename: string,
		base, ext: string,
	}

	test_cases := [?]Test_Case {
		{"",             "",         ""},
		{"a",            "a",        ""},
		{".",            ".",        ""},
		{".a",           ".a",       ""},
		{".foo",         ".foo",     ""},
		{".foo.txt",     ".foo",     "txt"},
		{"a.b",          "a",        "b"},
		{"foo",          "foo",      ""},
		{"readme.txt",   "readme",   "txt"},
		{"pkg.tar.gz",   "pkg.tar",  "gz"},
		// Assert API ignores directory hierarchies:
		{"dir/FILE.TXT", "dir/FILE", "TXT"},
	}

	for tc in test_cases {
		base, ext := os.split_filename(tc.filename)
		testing.expectf(t, base == tc.base && ext == tc.ext, "expected split_filename(%q) -> %q, %q; got: %q, %q", tc.filename, tc.base, tc.ext, base, ext)
	}
}

@(test)
test_split_filename_all :: proc(t: ^testing.T) {
	Test_Case :: struct {
		filename: string,
		base, ext: string,
	}

	test_cases := [?]Test_Case {
		{"",             "",         ""},
		{"a",            "a",        ""},
		{".",            ".",        ""},
		{".a",           ".a",       ""},
		{".foo",         ".foo",     ""},
		{".foo.txt",     ".foo",     "txt"},
		{"a.b",          "a",        "b"},
		{"foo",          "foo",      ""},
		{"readme.txt",   "readme",   "txt"},
		{"pkg.tar.gz",   "pkg",      "tar.gz"},
		// Assert API ignores directory hierarchies:
		{"dir/FILE.TXT", "dir/FILE", "TXT"},
	}

	for tc in test_cases {
		base, ext := os.split_filename_all(tc.filename)
		testing.expectf(t, base == tc.base && ext == tc.ext, "expected split_filename_all(%q) -> %q, %q; got: %q, %q", tc.filename, tc.base, tc.ext, base, ext)
	}
}

@(test)
test_join_filename :: proc(t: ^testing.T) {
	Test_Case :: struct {
		base, ext: string,
		expected: string,
	}

	test_cases := [?]Test_Case {
		{"",        "",       ""},
		{"",        "foo",    "foo"},
		{"foo",     "",       "foo"},
		{"readme",  "txt",    "readme.txt"},
		{"pkg.tar", "gz",     "pkg.tar.gz"},
		{"pkg",     "tar.gz", "pkg.tar.gz"},
		// Assert API ignores directory hierarchies:
		{"dir/FILE", "TXT", "dir/FILE.TXT"},
	}

	for tc in test_cases {
		result, err := os.join_filename(tc.base, tc.ext, context.temp_allocator)
		testing.expectf(t, result == tc.expected && err == nil, "expected join_filename(%q, %q) -> %q; got: %q, %v", tc.base, tc.ext, tc.expected, result, err)
	}
}

@(private="file")
Glob_Test :: struct {
	pattern: string,
	matches: []string,
	err:     os.Error,
}

glob_tests := []Glob_Test{
	{
		pattern = ODIN_ROOT + "tests/core/os/*/*.txt",
		matches = {
			ODIN_ROOT + "tests/core/os/dir/b.txt",
		},
		err     = {},
	},
	{
		pattern = ODIN_ROOT + "tests/core/os/*.odin",
		matches = {
			ODIN_ROOT + "tests/core/os/confine.odin",
			ODIN_ROOT + "tests/core/os/dir.odin",
			ODIN_ROOT + "tests/core/os/file.odin",
			ODIN_ROOT + "tests/core/os/long_path_windows.odin",
			ODIN_ROOT + "tests/core/os/path.odin",
			ODIN_ROOT + "tests/core/os/process.odin",
			ODIN_ROOT + "tests/core/os/process_windows.odin",
			ODIN_ROOT + "tests/core/os/stat_windows.odin",
			ODIN_ROOT + "tests/core/os/test_core_os_leaks.odin",
			ODIN_ROOT + "tests/core/os/utf16_windows.odin",
			ODIN_ROOT + "tests/core/os/vfs.odin",
		},
		err     = {},
	},
	{
		pattern = ODIN_ROOT + "tests/core/os/path.odin",
		matches = {
			ODIN_ROOT + "tests/core/os/path.odin",
		},
		err     = {},
	},
}

@(test)
test_glob :: proc(t: ^testing.T) {
	compare_matches :: proc(t: ^testing.T, pattern: string, globbed, expected: []string) {
		glob_fold   := make([]string, len(globbed), context.temp_allocator)
		expect_fold := make([]string, len(expected), context.temp_allocator)

		for glob, i in globbed {
			// If `glob` returned a path in response to a pattern,
			// then `match` should consider that path a match, too,
			// irrespective of `/` versus `\` presence.
			no_match_msg := fmt.tprintf("Expected os.match(%q, %q) to be `true`, got `false`", pattern, glob)
			match, _ := os.match(pattern, glob)

			f, _ := strings.replace_all(glob, `\`, `/`, context.temp_allocator)
			glob_fold[i] = f
			testing.expect(t, match, no_match_msg)
		}

		for exp, i in expected {
			f, _ := strings.replace_all(exp, `\`, `/`, context.temp_allocator)
			expect_fold[i] = f
		}

		slice.sort(glob_fold)
		slice.sort(expect_fold)

		not_equal_msg := fmt.tprintf("Expected os.glob(%q) to return %v, got %v", pattern, expect_fold, glob_fold)
		testing.expect(t, slice.equal(glob_fold, expect_fold), not_equal_msg)
	}

	for glob in glob_tests {
		globbed, err := os.glob(glob.pattern, context.allocator)
		defer {
			for file in globbed {
				delete(file)
			}
			delete(globbed)
		}
		testing.expect_value(t, err, glob.err)
		compare_matches(t, glob.pattern, globbed, glob.matches)
	}
}


// TODO: merge this and `test_split_list`
@(test)
test_split_path_list :: proc(t: ^testing.T) {
	Test_Case :: struct {
		path_list: string,
		expected: []string,
	}

	when os.Path_List_Separator == ':' {
		test_cases := [?]Test_Case {
			{``, {}},
			{`/bin:`, {`/bin`, ``}},
			{`/usr/local/bin`, {`/usr/local/bin`}},
			{`/usr/local/bin:/usr/bin`, {`/usr/local/bin`, `/usr/bin`}},
			{`"/extra bin":/bin`, {`/extra bin`, `/bin`}},
			{`"/extra:bin":/bin`, {`/extra:bin`, `/bin`}},
		}
	} else {
		test_cases := [?]Test_Case {
			{``, {}},
			{`C:\bin;`, {`C:\bin`, ``}},
			{`C:\usr\local\bin`, {`C:\usr\local\bin`}},
			{`C:\usr\local\bin;C:\usr\bin`, {`C:\usr\local\bin`, `C:\usr\bin`}},
			{`"C:\extra bin";C:\bin`, {`C:\extra bin`, `C:\bin`}},
			{`"C:\extra;bin";C:\bin`, {`C:\extra;bin`, `C:\bin`}},
		}
	}

	for tc in test_cases {
		result, err := os.split_path_list(tc.path_list, context.temp_allocator)
		if testing.expectf(t, len(result) == len(tc.expected), "expected split_path_list(%q) -> %v; got %v, %v", tc.path_list, tc.expected, result, err) {
			ok := true
			for entry, i in result {
				if entry != tc.expected[i] {
					ok = false
					break
				}
			}
			testing.expectf(t, ok, "expected split_path_list(%q) -> %v; got %v, %v", tc.path_list, tc.expected, result, err)
		}
	}
}

@(test)
test_split_list :: proc(t: ^testing.T) {
	when os.Path_List_Separator == ';' {
		test_split_list_windows(t)
	} else {
		test_split_list_unix(t)
	}
}

@(private="file")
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
		r, err := os.split_path_list(d.v, context.allocator)
		testing.expectf(t, err == nil, "Expected err to be nil, got %v", err)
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
		r, err := os.split_path_list(v, context.allocator)
		testing.expectf(t, err == nil, "Expected err to be nil, got %v", err)
		defer delete_split(r)
		testing.expect(t, r == nil, fmt.tprintf("%s(%s) -> %v != nil", #procedure, v, r))
	}
	{
		v := "a"
		r, err := os.split_path_list(v, context.allocator)
		testing.expectf(t, err == nil, "Expected err to be nil, got %v", err)
		defer delete_split(r)
		testing.expect(t, len(r) == 1, fmt.tprintf("%s(%s) len(r) %d != 1", #procedure, v, len(r)))
		if len(r) == 1 {
			testing.expect(t, r[0] == "a", fmt.tprintf("%s(%v) -> %v[0] != a", #procedure, v, r[0]))
		}
	}
}

@(private="file")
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
		r, err := os.split_path_list(d.v, context.allocator)
		testing.expectf(t, err == nil, "Expected err to be nil, got %v", err)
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
		r, err := os.split_path_list(v, context.allocator)
		testing.expectf(t, err == nil, "Expected err to be nil, got %v", err)
		testing.expectf(t, r == nil, "'%s' -> '%v' != nil", v, r)
	}
	{
		v := "a"
		r, err := os.split_path_list(v, context.allocator)
		testing.expectf(t, err == nil, "Expected err to be nil, got %v", err)
		defer delete_split(r)
		testing.expectf(t, len(r) == 1, "'%s' len(r) %d != 1", v, len(r))
		if len(r) == 1 {
			testing.expectf(t, r[0] == "a", "'%v' -> %v[0] != a", v, r[0])
		}
	}
}

@(private="file")
delete_split :: proc(s: []string) {
	for part in s {
		delete(part)
	}
	delete(s)
}

@(private="file")
remove_all_temp_root :: proc(t: ^testing.T, loc := #caller_location) -> string {
	root, root_err := os.make_directory_temp("", "odin-remove-all-*", context.temp_allocator)
	if root_err != nil {
		testing.fail_now(t, "could not create temporary directory", loc)
	}
	return root
}

@(private="file")
remove_all_join :: proc(elems: ..string) -> string {
	path, _ := os.join_path(elems, context.temp_allocator)
	return path
}

@(test)
test_remove_all_tree :: proc(t: ^testing.T) {
	root := remove_all_temp_root(t)
	defer os.remove_all(root)
	tree := remove_all_join(root, "tree")

	for dir in ([]string{"", "a", "a/b", "a/b/c", "a/empty", "d"}) {
		testing.expect_value(t, os.make_directory(remove_all_join(tree, dir)), nil)
	}
	for file in ([]string{"top.txt", "a/a.txt", "a/b/b.txt", "a/b/c/c.txt", "d/d.txt"}) {
		testing.expect_value(t, os.write_entire_file(remove_all_join(tree, file), file), nil)
	}

	testing.expect_value(t, os.remove_all(tree), nil)
	testing.expect(t, !os.exists(tree))
	testing.expect(t, os.exists(root))
}

@(test)
test_remove_all_missing :: proc(t: ^testing.T) {
	root := remove_all_temp_root(t)
	defer os.remove_all(root)

	testing.expect_value(t, os.remove_all(""), nil)
	testing.expect_value(t, os.remove_all(remove_all_join(root, "missing")), nil)
	testing.expect_value(t, os.remove_all(remove_all_join(root, "missing", "deeper")), nil)
	testing.expect(t, os.exists(root))
}

@(test)
test_remove_all_file :: proc(t: ^testing.T) {
	root := remove_all_temp_root(t)
	defer os.remove_all(root)
	file := remove_all_join(root, "file.txt")
	testing.expect_value(t, os.write_entire_file(file, "remove_all"), nil)

	testing.expect_value(t, os.remove_all(file), nil)
	testing.expect(t, !os.exists(file))
	testing.expect(t, os.exists(root))
}

@(test)
test_remove_all_trailing_separator :: proc(t: ^testing.T) {
	root := remove_all_temp_root(t)
	defer os.remove_all(root)
	tree := remove_all_join(root, "tree")
	testing.expect_value(t, os.make_directory(tree), nil)
	testing.expect_value(t, os.write_entire_file(remove_all_join(tree, "file.txt"), "remove_all"), nil)

	testing.expect_value(t, os.remove_all(fmt.tprintf("%s/", tree)), nil)
	testing.expect(t, !os.exists(tree))
	testing.expect(t, os.exists(root))
}

@(test)
test_remove_all_many :: proc(t: ^testing.T) {
	root := remove_all_temp_root(t)
	defer os.remove_all(root)
	tree := remove_all_join(root, "tree")
	testing.expect_value(t, os.make_directory(tree), nil)

	for i in 0..<1000 {
		name := fmt.tprintf("file-with-a-longer-name-to-fill-directory-buffers-%04d.txt", i)
		if err := os.write_entire_file(remove_all_join(tree, name), name); err != nil {
			testing.fail_now(t, fmt.tprintf("could not create %s: %v", name, err))
		}
	}
	for i in 0..<20 {
		dir := remove_all_join(tree, fmt.tprintf("dir-%02d", i))
		testing.expect_value(t, os.make_directory(dir), nil)
		for j in 0..<20 {
			testing.expect_value(t, os.write_entire_file(remove_all_join(dir, fmt.tprintf("%02d.txt", j)), "remove_all"), nil)
		}
	}

	testing.expect_value(t, os.remove_all(tree), nil)
	testing.expect(t, !os.exists(tree))
}

@(test)
test_remove_all_deep :: proc(t: ^testing.T) {
	root := remove_all_temp_root(t)
	defer os.remove_all(root)
	tree := remove_all_join(root, "tree")

	deepest := tree
	for _ in 0..<64 {
		deepest = remove_all_join(deepest, "d")
	}
	if err := os.make_directory_all(deepest); err != nil {
		testing.fail_now(t, fmt.tprintf("could not create a deep tree: %v", err))
	}
	testing.expect_value(t, os.write_entire_file(remove_all_join(deepest, "file.txt"), "remove_all"), nil)

	testing.expect_value(t, os.remove_all(tree), nil)
	testing.expect(t, !os.exists(tree))
}

@(test)
test_remove_all_symlink_root :: proc(t: ^testing.T) {
	root := remove_all_temp_root(t)
	defer os.remove_all(root)
	target := remove_all_join(root, "target")
	testing.expect_value(t, os.make_directory(target), nil)
	kept := remove_all_join(target, "kept.txt")
	testing.expect_value(t, os.write_entire_file(kept, "remove_all"), nil)
	link := remove_all_join(root, "link")

	if err := os.symlink(target, link); err != nil {
		log.infof("skipping, os.symlink failed: %v", err)
		return
	}
	testing.expect_value(t, os.remove_all(link), nil)
	_, link_err := os.lstat(link, context.temp_allocator)
	testing.expect(t, link_err == .Not_Exist)
	testing.expect(t, os.exists(kept))

	testing.expect_value(t, os.symlink(target, link), nil)
	testing.expect_value(t, os.remove_all(fmt.tprintf("%s/", link)), nil)
	_, link_err = os.lstat(link, context.temp_allocator)
	testing.expect(t, link_err == .Not_Exist)
	testing.expect(t, os.exists(kept))
}

@(test)
test_remove_all_symlink_inside :: proc(t: ^testing.T) {
	root := remove_all_temp_root(t)
	defer os.remove_all(root)
	outside := remove_all_join(root, "outside")
	testing.expect_value(t, os.make_directory(outside), nil)
	kept := remove_all_join(outside, "kept.txt")
	testing.expect_value(t, os.write_entire_file(kept, "remove_all"), nil)
	tree := remove_all_join(root, "tree")
	testing.expect_value(t, os.make_directory(tree), nil)
	testing.expect_value(t, os.write_entire_file(remove_all_join(tree, "file.txt"), "remove_all"), nil)

	if err := os.symlink(outside, remove_all_join(tree, "link")); err != nil {
		log.infof("skipping, os.symlink failed: %v", err)
		return
	}
	testing.expect_value(t, os.symlink(remove_all_join(root, "missing"), remove_all_join(tree, "dangling")), nil)

	testing.expect_value(t, os.remove_all(tree), nil)
	testing.expect(t, !os.exists(tree))
	testing.expect(t, os.exists(kept))
}

@(test)
test_read_link :: proc(t: ^testing.T) {
	root := remove_all_temp_root(t)
	defer os.remove_all(root)
	target := remove_all_join(root, "target")
	testing.expect_value(t, os.make_directory(target), nil)

	check :: proc(t: ^testing.T, link, expected: string, loc := #caller_location) {
		got, err := os.read_link(link, context.allocator)
		testing.expect_value(t, err, nil, loc)
		testing.expect_value(t, got, expected, loc)
		delete(got)
	}

	link := remove_all_join(root, "link")
	if err := os.symlink(target, link); err != nil {
		log.infof("skipping symlinks, os.symlink failed: %v", err)
	} else {
		check(t, link, "target" when ODIN_OS == .WASI else target)
		relative := remove_all_join(root, "relative")
		testing.expect_value(t, os.symlink("target", relative), nil)
		check(t, relative, "target")
	}

	when ODIN_OS == .Windows {
		junction :: proc(t: ^testing.T, root, name, target: string, loc := #caller_location) -> string {
			link := remove_all_join(root, name)
			testing.expect_value(t, os.make_directory(link), nil, loc)
			testing.expect(t, make_junction(link, target), "could not create a directory junction", loc = loc)
			return link
		}

		check(t, junction(t, root, "junction", target), target)

		long_target := target
		for _ in 0..<40 {
			long_target = remove_all_join(long_target, "dir-with-a-long-name")
		}
		testing.expect_value(t, os.make_directory_all(long_target), nil)
		check(t, junction(t, root, "long-junction", long_target), long_target)

		empty, empty_err := os.read_link(junction(t, root, "empty-junction", ""), context.allocator)
		testing.expect_value(t, empty, "")
		testing.expect_value(t, empty_err, os.Error(.Invalid_File))
	}
}

when ODIN_OS != .Windows && ODIN_OS != .WASI {
	@(test)
	test_remove_all_permission_denied :: proc(t: ^testing.T) {
		root := remove_all_temp_root(t)
		defer os.remove_all(root)
		tree := remove_all_join(root, "tree")
		locked := remove_all_join(tree, "locked")
		testing.expect_value(t, os.make_directory_all(locked), nil)
		kept := remove_all_join(locked, "kept.txt")
		testing.expect_value(t, os.write_entire_file(kept, "remove_all"), nil)
		sibling := remove_all_join(tree, "sibling")
		testing.expect_value(t, os.make_directory(sibling), nil)
		testing.expect_value(t, os.write_entire_file(remove_all_join(sibling, "file.txt"), "remove_all"), nil)
		testing.expect_value(t, os.write_entire_file(remove_all_join(tree, "file.txt"), "remove_all"), nil)

		testing.expect_value(t, os.chmod(locked, {.Read_User, .Execute_User}), nil)
		defer os.chmod(locked, os.Permissions_Default_Directory)
		if os.write_entire_file(remove_all_join(locked, "probe.txt"), "remove_all") == nil {
			log.info("skipping, directory permissions are not enforced for this user")
			return
		}

		testing.expect(t, os.remove_all(tree) == .Permission_Denied)
		testing.expect(t, os.exists(kept))
		testing.expect(t, !os.exists(sibling))
		testing.expect(t, !os.exists(remove_all_join(tree, "file.txt")))

		testing.expect_value(t, os.chmod(locked, os.Permissions_Default_Directory), nil)
		testing.expect_value(t, os.remove_all(tree), nil)
		testing.expect(t, !os.exists(tree))
	}
}

@(test)
test_make_directory :: proc(t: ^testing.T) {
	testing.expect_value(t, os.make_directory(""), os.General_Error.Invalid_Path)

	root, err_temp := os.make_directory_temp("", "mkdir_*", context.allocator)
	testing.expect_value(t, err_temp, nil)
	defer delete(root)
	defer os.remove_all(root)

	nested, _ := os.join_path({root, "a", "b"}, context.allocator)
	defer delete(nested)
	testing.expect_value(t, os.make_directory(nested), os.General_Error.Not_Exist)

	file, _ := os.join_path({root, "file"}, context.allocator)
	defer delete(file)
	testing.expect_value(t, os.write_entire_file(file, "x"), nil)
	testing.expect_value(t, os.make_directory(file), os.General_Error.Exist)
}

@(test)
test_make_directory_concurrently :: proc(t: ^testing.T) {
	when !thread.IS_SUPPORTED {
		return
	}
	root, err_temp := os.make_directory_temp("", "mkdir_*", context.allocator)
	testing.expect_value(t, err_temp, nil)
	defer delete(root)
	defer os.remove_all(root)

	file_or_dir, _ := os.join_path({root, "file_or_dir"}, context.allocator)
	defer delete(file_or_dir)

	Job :: struct {
		barrier: ^sync.Barrier,
		err:     os.Error,
	}

	THREADS :: 8
	ROUNDS :: 50

	jobs: [THREADS]Job
	threads: [THREADS]^thread.Thread
	for _ in 0..<ROUNDS {
		barrier: sync.Barrier

		sync.barrier_init(&barrier, THREADS)
		for &job, i in jobs {
			job.barrier = &barrier
			threads[i] = thread.create_and_start_with_poly_data3(file_or_dir, i, &job,
				proc(file_or_dir: string, i: int, job: ^Job) {
					sync.barrier_wait(job.barrier)
					if i % 2 == 0 {
						file, err := os.create(file_or_dir)
						defer os.close(file)
						job.err = err
					} else {
						job.err = os.make_directory(file_or_dir)
					}
				})
		}
		for th in threads {
			thread.join(th)
			thread.destroy(th)
		}
		is_dir := os.is_dir(file_or_dir)
		for job, i in jobs {
			if i % 2 == 0 {
				if is_dir {
					testing.expect_value(t, job.err, os.General_Error.Is_Dir)
				} else {
					testing.expect(t, job.err == nil || job.err == os.General_Error.Exist)
				}
			} else {
				if is_dir {
					testing.expect_value(t, job.err, nil)
				} else {
					testing.expect_value(t, job.err, os.General_Error.Exist)
				}
			}
		}
	}
}

@(test)
test_make_directory_all :: proc(t: ^testing.T) {
	testing.expect_value(t, os.make_directory_all(""), os.General_Error.Invalid_Path)

	root, err_temp := os.make_directory_temp("", "mkdir_all_*", context.allocator)
	testing.expect_value(t, err_temp, nil)
	defer delete(root)
	defer os.remove_all(root)

	nested, _ := os.join_path({root, "a", "b", "c"}, context.allocator)
	defer delete(nested)
	testing.expect_value(t, os.make_directory_all(nested), nil)
	testing.expect(t, os.is_dir(nested))
	testing.expect_value(t, os.make_directory_all(nested), nil)

	file, _ := os.join_path({root, "file"}, context.allocator)
	defer delete(file)
	testing.expect_value(t, os.write_entire_file(file, "x"), nil)

	under_file, _ := os.join_path({file, "sub"}, context.allocator)
	defer delete(under_file)
	testing.expect_value(t, os.make_directory_all(under_file), os.General_Error.Exist)
	testing.expect(t, !os.is_dir(under_file))
}

// Several threads make directories that share their missing parents, so they
// race to create each parent. Losing that race must not fail the call.
@(test)
test_make_directory_all_concurrently :: proc(t: ^testing.T) {
	when !thread.IS_SUPPORTED {
		return
	}
	THREADS :: 8
	ROUNDS  :: 50

	Job :: struct {
		path:    string,
		barrier: ^sync.Barrier,
		err:     os.Error,
	}

	root, err_temp := os.make_directory_temp("", "mkdir_all_*", context.allocator)
	testing.expect_value(t, err_temp, nil)
	defer delete(root)
	defer os.remove_all(root)

	for round in 0..<ROUNDS {
		barrier: sync.Barrier
		sync.barrier_init(&barrier, THREADS)

		jobs:    [THREADS]Job
		threads: [THREADS]^thread.Thread
		for &job, i in jobs {
			job.path, _ = os.join_path({root, fmt.tprintf("r%d", round), "shared", "a", "b", fmt.tprintf("t%d", i)}, context.allocator)
			job.barrier = &barrier
		}
		for &job, i in jobs {
			threads[i] = thread.create_and_start_with_poly_data(&job, proc(job: ^Job) {
				sync.barrier_wait(job.barrier)
				job.err = os.make_directory_all(job.path)
			})
		}
		for th in threads {
			thread.join(th)
			thread.destroy(th)
		}
		for job in jobs {
			testing.expectf(t, job.err == nil, "make_directory_all(%q) = %v", job.path, job.err)
			testing.expectf(t, os.is_dir(job.path), "%q was not created", job.path)
			delete(job.path)
		}
	}
}

when ODIN_OS == .Linux {
	// A parent only needs search permission, not read permission.
	@(test)
	test_make_directory_all_below_unreadable_directory :: proc(t: ^testing.T) {
		root, err_temp := os.make_directory_temp("", "mkdir_all_*", context.allocator)
		testing.expect_value(t, err_temp, nil)
		defer delete(root)
		defer os.remove_all(root)

		unreadable, _ := os.join_path({root, "unreadable"}, context.allocator)
		defer delete(unreadable)
		existing, _ := os.join_path({unreadable, "existing"}, context.allocator)
		defer delete(existing)
		testing.expect_value(t, os.make_directory_all(existing), nil)

		testing.expect_value(t, os.chmod(unreadable, {.Write_User, .Execute_User}), nil)
		defer os.chmod(unreadable, os.Permissions_Default_Directory)
		if f, err := os.open(unreadable); err == nil {
			os.close(f)
			log.info("skipping, directory permissions are not enforced for this user")
			return
		}

		testing.expect_value(t, os.make_directory_all(existing), nil)

		nested, _ := os.join_path({existing, "a", "b"}, context.allocator)
		defer delete(nested)
		testing.expect_value(t, os.make_directory_all(nested), nil)
		testing.expect(t, os.is_dir(nested))
	}
}
