/*
Generates `src/glibc_abi_tables.cpp`, the glibc symbol versions behind `-minimum-glibc-version`,
with the size of each data object and the libraries that export it in each release, from the
`*.abilist` files in glibc's own source.

Every release tag from glibc-2.17 on is read, not only the newest. The 2.34 release moved
the `pthread_*`, `dl*` and other symbols into libc.so.6, and the newer lists no longer say
which library exported them before that.

It is built from the compiler's own `common.cpp`, with no LLVM, so making the table never
needs an Odin compiler. It runs once and frees nothing.

Usage:
	git clone --bare --filter=blob:none https://sourceware.org/git/glibc.git glibc.git

	cl -nologo -O2 -TP -EHsc- -GR- src\gen\glibc_abi.cpp -Fe:glibc_abi.exe /link kernel32.lib Synchronization.lib
	clang++ -std=c++14 -O2 src/gen/glibc_abi.cpp -o glibc_abi -pthread -lm

	glibc_abi <path to glibc.git> [output path, src/glibc_abi_tables.cpp by default]

Run it after each glibc release (February and August).
*/

#include "../common.cpp"
#include "../glibc_version.cpp"

#if defined(GB_SYSTEM_WINDOWS)
	#define popen  _popen
	#define pclose _pclose
#else
	#include <sys/wait.h>
#endif

// common.cpp's assert handler prints the compiler's errors first, and this program has none
gb_internal void print_all_errors(void) {}
gb_internal bool any_errors(void)   { return false; }
gb_internal bool any_warnings(void) { return false; }

gb_global u32 const GLIBC_ABI_OLDEST_TAG = 21700;

struct GlibcAbiArchInfo {
	char const *name;    // Odin's name, as in `TargetArch_<name>`
	char const *dirs[3]; // where the lists live in a tag, the first that has libc.abilist wins
};

// From the oldest glibc to the newest: a row starts from a symbol's version on the oldest, and the others join it
gb_global GlibcAbiArchInfo const glibc_abi_arches[] = {
	{"i386",    {"sysdeps/unix/sysv/linux/i386", "sysdeps/unix/sysv/linux/i386/nptl"}},
	{"amd64",   {"sysdeps/unix/sysv/linux/x86_64/64", "sysdeps/unix/sysv/linux/x86_64/64/nptl"}},
	{"arm32",   {"sysdeps/unix/sysv/linux/arm/le", "sysdeps/unix/sysv/linux/arm", "ports/sysdeps/unix/sysv/linux/arm/nptl"}},
	{"arm64",   {"sysdeps/unix/sysv/linux/aarch64", "ports/sysdeps/unix/sysv/linux/aarch64/nptl"}},
	{"riscv64", {"sysdeps/unix/sysv/linux/riscv/rv64"}},
};
enum {GLIBC_ABI_ARCH_COUNT = gb_count_of(glibc_abi_arches)};

// The libraries that make up glibc for linking purposes, by the names of their lists, in the order of the `GlibcLib_*`
// bits, which drop the "lib": `GlibcLib_pthread`
gb_global char const *const glibc_abi_libs[] = {"libc", "libm", "ld", "libpthread", "libdl", "librt", "libutil", "libanl", "libcrypt"};
GB_STATIC_ASSERT(gb_count_of(glibc_abi_libs) <= 16); // a bit each in a u16

// A version of a symbol on an architecture
struct GlibcAbiEntry {
	isize arch;
	u32   version;
	u16   size;       // a data object's size, 0 for a function
	u16   libs;       // bit per library that exports it in the first tag read with the version
	u32   moved;      // the tag that moved it to other libraries, 0 for none
	u16   moved_libs; // the libraries from `moved` on
	u16   tag_libs;   // those that export it in the tag being read
	bool  dropped;    // a later tag has it in none of the libraries
};

struct GlibcAbiTag {
	String name;
	u32    version;
};

// A symbol in a row of the table, and what the architectures of the row have in common for it
struct GlibcAbiRowSymbol {
	String        name;
	GlibcAbiEntry entry; // `arch` and `version` are the first architecture's
	u32           arches;
	String        facts; // as they are written
};

gb_internal void fatal(char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	gb_printf_err_va(fmt, va);
	va_end(va);
	gb_printf_err("\n");
	gb_exit(1);
}

// Runs `git -C <repo> <args...>` and returns what it writes.
// `allow_failure` is for `git grep`, which fails when nothing matches.
// Each argument is double-quoted (path.cpp), so neither shell expands `*` or `[...]` in them.
gb_internal String git(String repo, Slice<String> args, bool allow_failure = false) {
	gbString command = gb_string_make(heap_allocator(), "git -C ");
	command = append_quoted(command, repo);
	for (String const &arg : args) {
		command = gb_string_appendc(command, " ");
		command = append_quoted(command, arg);
	}

#if defined(GB_SYSTEM_WINDOWS)
	FILE *pipe = popen(command, "rb"); // binary, or a 0x1a byte ends the text
#else
	FILE *pipe = popen(command, "r");
#endif
	if (pipe == nullptr) {
		fatal("could not run: %s", command);
	}
	gbString out = gb_string_make_reserve(heap_allocator(), 1<<16);
	u8 buf[1<<16];
	usize n;
	while ((n = fread(buf, 1, gb_size_of(buf), pipe)) > 0) {
		out = gb_string_append_length(out, buf, cast(isize)n);
	}
	int status = pclose(pipe);
#if !defined(GB_SYSTEM_WINDOWS)
	status = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
#endif
	if (status != 0 && !(allow_failure && status == 1)) {
		fatal("%s failed with %d", command, status);
	}
	return make_string(cast(u8 const *)out, gb_string_length(out));
}

// "0x438" -> 1080, the size of a data object; 0 for anything else
gb_internal u16 parse_size(String s) {
	String const prefix = str_lit("0x");
	if (!string_starts_with(s, prefix)) {
		return 0;
	}
	u32 size = 0;
	for (isize i = prefix.len; i < s.len; i++) {
		if (!gb_char_is_hex_digit(s[i]) || size > U16_MAX/16) {
			return 0;
		}
		size = size*16 + gb_hex_digit_to_int(s[i]);
	}
	return cast(u16)size;
}

// The release tags `glibc-2.N` from 2.17 on, oldest first.
// Development tags such as `glibc-2.25.90` and `glibc-2.44.9000` are left out.
gb_internal Array<GlibcAbiTag> release_tags(String repo) {
	auto tags = array_make<GlibcAbiTag>(heap_allocator());
	String args[] = {str_lit("tag"), str_lit("--list"), str_lit("glibc-2.*")};
	String text = git(repo, {args, gb_count_of(args)});

	String const prefix = str_lit("glibc-"); // which every line has
	String_Iterator lines = {text};
	for (String line = {}; string_split_iterator_next(&lines, '\n', &line); /**/) {
		u32 version = glibc_parse_version(substring(line, prefix.len, line.len), 2);
		if (version >= GLIBC_ABI_OLDEST_TAG) {
			array_add(&tags, GlibcAbiTag{line, version});
		}
	}
	natural_merge_sort(tags.data, tags.count, [](GlibcAbiTag const &x, GlibcAbiTag const &y) -> int {
		return u64_cmp(x.version, y.version);
	});
	return tags;
}

// Reads one list. Newer lists have a line per symbol, `GLIBC_2.2.5 malloc F`. Lists before
// glibc 2.24 have a version line, `GLIBC_2.2.5`, then its symbols indented, ` malloc F`.
// A data object has its size after its type, `GLIBC_2.2.5 stdin D 0x8`.
// Symbols of type `A` only name a version, and `GLIBC_PRIVATE` is no interface.
gb_internal void read_abilist(StringMap<Array<GlibcAbiEntry>> *symbols, isize arch, String text, u16 lib_bit) {
	u32 current = 0; // the version node of the lines that follow, 0 when it is no glibc version
	String_Iterator lines = {text};
	for (String line = {}; string_split_iterator_next(&lines, '\n', &line); /**/) {
		String f[4] = {};
		String_Iterator fields = {line};
		isize count = line[0] == ' ' ? 1 : 0; // an indented line has no version of its own
		while (count < gb_count_of(f) && string_split_iterator_next(&fields, ' ', &f[count])) {
			count += 1;
		}
		if (f[0].len != 0) {
			current = glibc_parse_node(f[0]);
		}
		if (count == 1) {
			continue;
		}
		String name = f[1], kind = f[2];
		if (kind == "A" || current == 0) {
			continue;
		}
		u16 size = kind == "D" ? parse_size(f[3]) : 0;
		if (size == 0 && kind != "F") {
			fatal("unexpected abilist line: \"%.*s\"", LIT(line));
		}

		Array<GlibcAbiEntry> *entries = string_map_get(symbols, name);
		if (entries == nullptr) {
			string_map_set(symbols, name, array_make<GlibcAbiEntry>(heap_allocator()));
			entries = string_map_get(symbols, name);
		}
		GlibcAbiEntry *entry = nullptr;
		for (GlibcAbiEntry &e : *entries) {
			if (e.arch == arch && e.version == current) {
				entry = &e;
			}
		}
		if (entry == nullptr) {
			array_add(entries, GlibcAbiEntry{arch, current, size});
			entry = &(*entries)[entries->count-1];
		} else if (entry->size != size) {
			fatal("%.*s has sizes %u and %u in one version", LIT(name), entry->size, size);
		}
		entry->tag_libs |= lib_bit;
	}
}

// Ends a tag's lists for an architecture. A version new in the tag that an earlier tag could have had, such as one
// 2.34 moved into libc from libresolv, was in none of the libraries then. A library with no list in the tag keeps
// its versions: libcrypt left glibc in 2.39, and libxcrypt's `libcrypt.so.1` keeps them
//
// A version that a later release has in none of the libraries is dropped. No floor can bind to it: the executable
// would not load on that release. The linker finds such a name elsewhere, if at all, as it finds arm64's
// `pthread_atfork` in `libc_nonshared.a` from 2.18 on
gb_internal void end_tag(StringMap<Array<GlibcAbiEntry>> *symbols, isize arch, u32 last_tag, u32 tag, u16 lists) {
	for (auto &symbol : *symbols) {
		for (GlibcAbiEntry &e : symbol.value) {
			if (e.arch != arch) {
				continue;
			}
			u16 last = e.moved != 0 ? e.moved_libs : e.libs;
			u16 libs = e.tag_libs | (last & ~lists);
			e.tag_libs = 0;
			if (last == 0 && (last_tag == 0 || e.version > last_tag)) {
				e.libs = libs;
			} else if (libs == 0) {
				e.dropped = true;
			} else if (libs != last) {
				if (e.moved != 0) {
					fatal("%.*s moved in %u and in %u, and a row has room for one", LIT(symbol.key), e.moved, tag);
				}
				e.moved      = tag;
				e.moved_libs = libs;
			}
		}
	}
}

int main(int argc, char **argv) {
	if (argc < 2) {
		fatal("usage: glibc_abi <path to a glibc git clone> [output path]");
	}
	virtual_memory_init();

	String      repo     = make_string_c(argv[1]);
	char const *out_path = argc >= 3 ? argv[2] : "src/glibc_abi_tables.cpp";

	Array<GlibcAbiTag> tags = release_tags(repo);
	if (tags.count == 0) {
		fatal("no release tags from glibc-2.17 on in %.*s", LIT(repo));
	}
	GlibcAbiTag const &oldest = tags[0];
	GlibcAbiTag const &newest = tags[tags.count-1];

	StringMap<Array<GlibcAbiEntry>> symbols = {};
	string_map_init(&symbols, 1<<13);
	u32 last_tags[GLIBC_ABI_ARCH_COUNT] = {}; // the last tag read with lists for the architecture
	// Version nodes with no symbols, such as `GLIBC_ABI_DT_RELR`, which a link can still need
	StringMap<u32> markers = {};
	string_map_init(&markers);

	for (GlibcAbiTag const &tag : tags) {
		{
			String args[] = {str_lit("grep"), str_lit("--no-color"), str_lit("-h"), str_lit("-o"), str_lit("-I"),
			                 str_lit("GLIBC_ABI_[A-Z0-9_]*"), tag.name, str_lit("--"), str_lit("*Versions")};
			String found = git(repo, {args, gb_count_of(args)}, true);
			String_Iterator lines = {found};
			for (String name = {}; string_split_iterator_next(&lines, '\n', &name); /**/) {
				if (string_map_get(&markers, name) == nullptr) {
					string_map_set(&markers, name, tag.version); // the oldest tag wins
				}
			}
		}

		String ls_args[] = {str_lit("ls-tree"), str_lit("-r"), str_lit("--name-only"), tag.name};
		String listing = git(repo, {ls_args, gb_count_of(ls_args)});
		StringSet files = {};
		string_set_init(&files, 1<<15);
		String_Iterator lines = {listing};
		for (String file = {}; string_split_iterator_next(&lines, '\n', &file); /**/) {
			string_set_add(&files, file);
		}

		for (isize ai = 0; ai < GLIBC_ABI_ARCH_COUNT; ai++) {
			char const *dir = nullptr;
			for (char const *d : glibc_abi_arches[ai].dirs) {
				if (d != nullptr && string_set_exists(&files, make_string_c(gb_bprintf("%s/libc.abilist", d)))) {
					dir = d;
					break;
				}
			}
			if (dir == nullptr) {
				continue; // the port is newer than this tag
			}
			u16 lists = 0;
			for (isize li = 0; li < gb_count_of(glibc_abi_libs); li++) {
				char path[256] = {};
				gb_snprintf(path, gb_size_of(path), "%s/%s.abilist", dir, glibc_abi_libs[li]);
				if (!string_set_exists(&files, make_string_c(path))) {
					continue;
				}
				char object[320] = {};
				gb_snprintf(object, gb_size_of(object), "%.*s:%s", LIT(tag.name), path);
				String show_args[] = {str_lit("show"), make_string_c(object)};
				u16 bit = cast(u16)(1u << li);
				read_abilist(&symbols, ai, git(repo, {show_args, gb_count_of(show_args)}), bit);
				lists |= bit;
			}
			end_tag(&symbols, ai, last_tags[ai], tag.version, lists);
			last_tags[ai] = tag.version;
		}
	}

	u32 bases[GLIBC_ABI_ARCH_COUNT] = {}; // the oldest version of each architecture
	for (auto const &symbol : symbols) {
		for (GlibcAbiEntry const &e : symbol.value) {
			bases[e.arch] = bases[e.arch] != 0 ? gb_min(bases[e.arch], e.version) : e.version;
		}
	}

	// An architecture joins a row when it has the same facts, and the row's version or, when its glibc is newer than
	// that, its own first one
	auto rows = array_make<GlibcAbiRowSymbol>(heap_allocator());
	for (auto const &symbol : symbols) {
		isize first = rows.count;
		for (GlibcAbiEntry const &e : symbol.value) {
			if (e.dropped) {
				continue;
			}
			isize i = first;
			for (/**/; i < rows.count; i++) {
				GlibcAbiEntry const &r = rows[i].entry;
				if (gb_max(r.version, bases[e.arch]) == e.version && r.size == e.size &&
				    r.libs == e.libs && r.moved == e.moved && r.moved_libs == e.moved_libs) {
					break;
				}
			}
			if (i == rows.count) {
				array_add(&rows, GlibcAbiRowSymbol{symbol.key, e});
			}
			rows[i].arches |= 1u << e.arch;
		}
	}
	for (GlibcAbiRowSymbol &row : rows) {
		GlibcAbiEntry const &e = row.entry;
		gbString facts = gb_string_append_fmt(gb_string_make(heap_allocator(), ""), "0x%02x, %u, %u, 0x%03x, %u, 0x%03x",
		                                      row.arches, e.version, cast(u32)e.size, cast(u32)e.libs, e.moved, cast(u32)e.moved_libs);
		row.facts = make_string(cast(u8 const *)facts, gb_string_length(facts));
	}
	natural_merge_sort(rows.data, rows.count, [](GlibcAbiRowSymbol const &x, GlibcAbiRowSymbol const &y) -> int {
		int cmp = string_compare(x.facts, y.facts);
		return cmp != 0 ? cmp : string_compare(x.name, y.name);
	});

	gbString b = gb_string_make_reserve(heap_allocator(), 1<<20);
	b = gb_string_appendc(b, "// =============================================================================\n");
	b = gb_string_appendc(b, "// GENERATED FILE - DO NOT EDIT\n");
	b = gb_string_appendc(b, "// =============================================================================\n");
	b = gb_string_appendc(b, "//\n");
	b = gb_string_appendc(b, "// glibc symbol versions for -minimum-glibc-version, read from the *.abilist files\n");
	b = gb_string_append_fmt(b, "// of glibc's release tags %.*s to %.*s, by src/gen/glibc_abi.cpp:\n", LIT(oldest.name), LIT(newest.name));
	b = gb_string_appendc(b, "//   glibc_abi <path to a glibc git clone>\n");
	b = gb_string_appendc(b, "//\n\n");

	b = gb_string_append_fmt(b, "#define GLIBC_ABI_NEWEST_VERSION %u // %.*s\n\n", newest.version, LIT(newest.name));

	b = gb_string_appendc(b, "enum GlibcLib : u16 {\n");
	for (isize i = 0; i < gb_count_of(glibc_abi_libs); i++) {
		String bit = string_trim_starts_with(make_string_c(glibc_abi_libs[i]), str_lit("lib"));
		b = gb_string_append_fmt(b, "\tGlibcLib_%-8.*s = 1<<%td, // %s\n", LIT(bit), i, glibc_abi_libs[i]);
	}
	b = gb_string_appendc(b, "};\n\n");

	auto marker_names = array_make<String>(heap_allocator());
	for (auto const &entry : markers) {
		array_add(&marker_names, entry.key);
	}
	natural_merge_sort(marker_names.data, marker_names.count, string_compare);
	b = gb_string_append_fmt(b, "gb_global GlibcAbiMarker const glibc_abi_markers[%td] = {\n", marker_names.count);
	for (String const &name : marker_names) {
		b = gb_string_append_fmt(b, "\t{\"%.*s\", %u},\n", LIT(name), string_map_must_get(&markers, name));
	}
	b = gb_string_appendc(b, "};\n\n");

	b = gb_string_append_fmt(b, "// In the order of the bits in `GlibcAbiRow.arches`\ngb_global GlibcAbiArch const glibc_abi_arches[%d] = {\n", GLIBC_ABI_ARCH_COUNT);
	for (isize ai = 0; ai < GLIBC_ABI_ARCH_COUNT; ai++) {
		b = gb_string_append_fmt(b, "\t{TargetArch_%s, %u},\n", glibc_abi_arches[ai].name, bases[ai]);
	}
	b = gb_string_appendc(b, "};\n\n");

	b = gb_string_appendc(b, "// arches, version, size, libs, moved, moved_libs, names\ngb_global GlibcAbiRow const glibc_abi_rows[] = {");
	isize line = 0; // where the line starts
	for (isize i = 0; i < rows.count; i++) {
		GlibcAbiRowSymbol const &row = rows[i];
		if (i == 0 || rows[i-1].facts != row.facts) {
			b = gb_string_appendc(b, i == 0 ? "\n" : "\"},\n");
			line = gb_string_length(b);
			b = gb_string_append_fmt(b, "\t{%.*s, \"", LIT(row.facts));
		} else if (gb_string_length(b) - line + row.name.len > 118) {
			b = gb_string_appendc(b, " \"\n");
			line = gb_string_length(b);
			b = gb_string_appendc(b, "\t\t\"");
		} else {
			b = gb_string_appendc(b, " ");
		}
		b = gb_string_append_length(b, row.name.text, row.name.len);
	}
	b = gb_string_appendc(b, "\"},\n};\n");

	gbFile out = {};
	if (gb_file_create(&out, out_path) != gbFileError_None ||
	    !gb_file_write(&out, b, gb_string_length(b)) ||
	    gb_file_close(&out) != gbFileError_None) {
		fatal("could not write %s", out_path);
	}

	gb_printf("%s: %td symbols in the rows, from %.*s to %.*s\n", out_path, rows.count, LIT(oldest.name), LIT(newest.name));
	return 0;
}
