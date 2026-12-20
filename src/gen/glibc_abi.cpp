/*
Generates `src/glibc_abi_tables.cpp`, the per-architecture glibc symbol version table
behind `-minimum-glibc-version`, with the size of each data object and the libraries that
export it in each release, from the `*.abilist` files in glibc's own source.

Every release tag from glibc-2.17 on is read, not only the newest. The 2.34 release moved
the `pthread_*`, `dl*` and other symbols into libc.so.6, and the newer lists no longer say
which library exported them before that.

It is built from the compiler's own `common.cpp`, with no LLVM, so making the table never
needs an Odin compiler.

Usage:
	git clone --bare --filter=blob:none https://sourceware.org/git/glibc.git glibc.git

	cl -nologo -O2 -TP -EHsc- -GR- src\gen\glibc_abi.cpp -Fe:glibc_abi.exe /link kernel32.lib Synchronization.lib
	clang++ -std=c++14 -O2 src/gen/glibc_abi.cpp -o glibc_abi -pthread -lm

	glibc_abi <path to glibc.git> [output path, src/glibc_abi_tables.cpp by default]

Run it after each glibc release (February and August).
*/

#include "../common.cpp"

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

gb_global GlibcAbiArchInfo const glibc_abi_arches[] = {
	{"amd64",   {"sysdeps/unix/sysv/linux/x86_64/64", "sysdeps/unix/sysv/linux/x86_64/64/nptl"}},
	{"i386",    {"sysdeps/unix/sysv/linux/i386", "sysdeps/unix/sysv/linux/i386/nptl"}},
	{"arm32",   {"sysdeps/unix/sysv/linux/arm/le", "sysdeps/unix/sysv/linux/arm", "ports/sysdeps/unix/sysv/linux/arm/nptl"}},
	{"arm64",   {"sysdeps/unix/sysv/linux/aarch64", "ports/sysdeps/unix/sysv/linux/aarch64/nptl"}},
	{"riscv64", {"sysdeps/unix/sysv/linux/riscv/rv64"}},
};
enum {GLIBC_ABI_ARCH_COUNT = gb_count_of(glibc_abi_arches)};

// The libraries that make up glibc for linking purposes, in the order of the `GlibcLib_*` bits.
// libcrypt left glibc in 2.39, and libxcrypt's `libcrypt.so.1` keeps its versions.
gb_global char const *const glibc_abi_libs[]      = {"libc", "libm", "ld", "libpthread", "libdl", "librt", "libutil", "libanl", "libcrypt"};
gb_global char const *const glibc_abi_lib_enums[] = {"c",    "m",    "ld", "pthread",    "dl",    "rt",    "util",    "anl",    "crypt"};
GB_STATIC_ASSERT(gb_count_of(glibc_abi_libs) <= 16); // a bit each in a u16

// A tag that changed the libraries that export a symbol version
struct GlibcAbiChange {
	u32 since;
	u16 libs;
};

struct GlibcAbiSymbolVersion {
	u32 version;
	u16 size;     // a data object's size, 0 for a function
	u16 libs;     // bit per library that exports it in the first tag read with the version
	u16 tag_libs; // those that export it in the tag being read
	Array<GlibcAbiChange> changes; // oldest first
};

struct GlibcAbiArchTable {
	StringMap<Array<GlibcAbiSymbolVersion>> symbols;
	u32 base;
	u32 last_tag; // the last tag read with lists for the architecture
};

struct GlibcAbiTag {
	String name;
	u32    version;
};

struct GlibcAbiEntry {
	isize name; // where its name starts in the names string
	GlibcAbiSymbolVersion const *v;
};

gb_internal void fatal(char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	gb_printf_err_va(fmt, va);
	va_end(va);
	gb_printf_err("\n");
	gb_exit(1);
}

// Runs `git -C <repo> <args...>` and returns what it writes, to be freed with `gb_string_free`.
// `allow_failure` is for `git grep`, which fails when nothing matches.
// Each argument is double-quoted (path.cpp), so neither shell expands `*` or `[...]` in them.
gb_internal gbString git(String repo, Slice<String> args, bool allow_failure = false) {
	gbString command = gb_string_make(heap_allocator(), "git -C ");
	defer (gb_string_free(command));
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
	return out;
}

gb_internal String gbstring_to_string(gbString s) {
	return make_string(cast(u8 const *)s, gb_string_length(s));
}

// The next line of `text` from `*offset`, without its line ending; false at the end
gb_internal bool next_line(String text, isize *offset, String *line) {
	if (*offset >= text.len) {
		return false;
	}
	isize start = *offset;
	isize end   = start;
	while (end < text.len && text[end] != '\n') {
		end += 1;
	}
	*offset = end + 1;
	*line = substring(text, start, end);
	if (string_ends_with(*line, cast(u8)'\r')) {
		line->len -= 1;
	}
	return true;
}

// The fields of a line split by spaces and tabs; returns how many there are, keeping at most `cap`
gb_internal isize line_fields(String line, String *fields, isize cap) {
	isize count = 0;
	isize i = 0;
	while (i < line.len) {
		while (i < line.len && (line[i] == ' ' || line[i] == '\t')) {
			i += 1;
		}
		isize start = i;
		while (i < line.len && line[i] != ' ' && line[i] != '\t') {
			i += 1;
		}
		if (i > start) {
			if (count < cap) {
				fields[count] = substring(line, start, i);
			}
			count += 1;
		}
	}
	return count;
}

// "2.2.5" -> 20205: from two to `max_parts` numbers, each below 100, as glibc.cpp reads them
gb_internal bool parse_version(String s, isize max_parts, u32 *version_) {
	u32 parts[3] = {};
	isize count = 1;
	isize digits = 0;
	for (isize i = 0; i < s.len; i++) {
		if (s[i] == '.' && digits != 0 && count < max_parts) {
			count += 1;
			digits = 0;
		} else if (gb_char_is_digit(s[i]) && parts[count-1] < 10) {
			parts[count-1] = parts[count-1]*10 + (s[i] - '0');
			digits += 1;
		} else {
			return false;
		}
	}
	if (count < 2 || digits == 0) {
		return false;
	}
	*version_ = parts[0]*10000 + parts[1]*100 + parts[2];
	return true;
}

// "0x438" -> 1080, the size of a data object
gb_internal bool parse_size(String s, u16 *size_) {
	String const prefix = str_lit("0x");
	if (!string_starts_with(s, prefix) || s.len == prefix.len) {
		return false;
	}
	u32 size = 0;
	for (isize i = prefix.len; i < s.len; i++) {
		if (!gb_char_is_hex_digit(s[i]) || size > U16_MAX/16) {
			return false;
		}
		size = size*16 + gb_hex_digit_to_int(s[i]);
	}
	*size_ = cast(u16)size;
	return size != 0;
}

// `GLIBC_2.2.5` -> 20205; anything else, such as `GLIBC_PRIVATE`, -> false
gb_internal bool parse_node_version(String node, u32 *version) {
	String const prefix = str_lit("GLIBC_");
	return string_starts_with(node, prefix) && parse_version(substring(node, prefix.len, node.len), 3, version);
}

// The release tags `glibc-2.N` from 2.17 on, oldest first.
// Development tags such as `glibc-2.25.90` and `glibc-2.44.9000` are left out.
gb_internal Array<GlibcAbiTag> release_tags(String repo) {
	auto tags = array_make<GlibcAbiTag>(heap_allocator());
	String args[] = {str_lit("tag"), str_lit("--list"), str_lit("glibc-2.*")};
	gbString out = git(repo, {args, gb_count_of(args)});
	defer (gb_string_free(out));

	String const prefix = str_lit("glibc-");
	String text = gbstring_to_string(out);
	String line = {};
	for (isize offset = 0; next_line(text, &offset, &line); /**/) {
		u32 version = 0;
		if (string_starts_with(line, prefix) &&
		    parse_version(substring(line, prefix.len, line.len), 2, &version) &&
		    version >= GLIBC_ABI_OLDEST_TAG) {
			array_add(&tags, GlibcAbiTag{copy_string(heap_allocator(), line), version});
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
gb_internal void read_abilist(GlibcAbiArchTable *t, String text, u16 lib_bit) {
	bool has_current = false;
	u32  current     = 0;
	String line = {};
	for (isize offset = 0; next_line(text, &offset, &line); /**/) {
		String f[4] = {};
		isize count = line_fields(line, f, gb_count_of(f));
		if (count == 0) {
			continue;
		}
		bool indented = line[0] == ' ' || line[0] == '\t';

		String name = {}, kind = {}, size_field = {};
		if (!indented && count == 1) {
			has_current = parse_node_version(f[0], &current);
			continue;
		} else if (indented && count >= 2) {
			name       = f[0];
			kind       = f[1];
			size_field = f[2];
		} else if (!indented && count >= 3) {
			has_current = parse_node_version(f[0], &current);
			name       = f[1];
			kind       = f[2];
			size_field = f[3];
		} else {
			fatal("unexpected abilist line: \"%.*s\"", LIT(line));
		}
		if (kind == "A" || !has_current) {
			continue;
		}
		u16 size = 0;
		bool known = kind == "D" ? parse_size(size_field, &size) : kind == "F";
		if (!known) {
			fatal("unexpected abilist line: \"%.*s\"", LIT(line));
		}

		if (t->base == 0 || current < t->base) {
			t->base = current;
		}
		Array<GlibcAbiSymbolVersion> *versions = string_map_get(&t->symbols, name);
		if (versions == nullptr) {
			string_map_set(&t->symbols, copy_string(heap_allocator(), name), array_make<GlibcAbiSymbolVersion>(heap_allocator()));
			versions = string_map_get(&t->symbols, name);
		}
		GlibcAbiSymbolVersion *v = nullptr;
		for (GlibcAbiSymbolVersion &it : *versions) {
			if (it.version == current) {
				v = &it;
				break;
			}
		}
		if (v == nullptr) {
			array_add(versions, GlibcAbiSymbolVersion{current, size, 0, 0, array_make<GlibcAbiChange>(heap_allocator())});
			v = &(*versions)[versions->count-1];
		} else if (v->size != size) {
			fatal("%.*s has sizes %u and %u in one version", LIT(name), v->size, size);
		}
		v->tag_libs |= lib_bit;
	}
}

// Ends a tag's lists for an architecture. A version new in the tag that an earlier tag could have had, such as one
// 2.34 moved into libc from libresolv, was in none of the libraries then. A library with no list in the tag keeps
// its versions: libcrypt left glibc in 2.39, and libxcrypt's `libcrypt.so.1` keeps them
gb_internal void end_tag(GlibcAbiArchTable *t, u32 tag, u16 lists) {
	for (auto &entry : t->symbols) {
		for (GlibcAbiSymbolVersion &v : entry.value) {
			u16 last = v.changes.count != 0 ? v.changes[v.changes.count-1].libs : v.libs;
			u16 libs = v.tag_libs | (last & ~lists);
			v.tag_libs = 0;
			bool is_new = v.libs == 0 && v.changes.count == 0; // a version has libraries from its first tag on
			if (is_new && (t->last_tag == 0 || v.version > t->last_tag)) {
				v.libs = libs;
			} else if (libs != last) {
				array_add(&v.changes, GlibcAbiChange{tag, libs});
			}
		}
	}
	t->last_tag = tag;
}

int main(int argc, char **argv) {
	if (argc < 2) {
		fatal("usage: glibc_abi <path to a glibc git clone> [output path]");
	}
	virtual_memory_init();

	String repo     = make_string_c(argv[1]);
	char const *out_path = argc >= 3 ? argv[2] : "src/glibc_abi_tables.cpp";

	Array<GlibcAbiTag> tags = release_tags(repo);
	if (tags.count == 0) {
		fatal("no release tags from glibc-2.17 on in %.*s", LIT(repo));
	}
	GlibcAbiTag const &oldest = tags[0];
	GlibcAbiTag const &newest = tags[tags.count-1];

	GlibcAbiArchTable tables[GLIBC_ABI_ARCH_COUNT] = {};
	for (GlibcAbiArchTable &t : tables) {
		string_map_init(&t.symbols, 1<<13);
	}
	// Version nodes with no symbols, such as `GLIBC_ABI_DT_RELR`, which a link can still need
	StringMap<u32> markers = {};
	string_map_init(&markers);

	for (GlibcAbiTag const &tag : tags) {
		{
			String args[] = {str_lit("grep"), str_lit("--no-color"), str_lit("-h"), str_lit("-o"), str_lit("-I"),
			                 str_lit("GLIBC_ABI_[A-Z0-9_]*"), tag.name, str_lit("--"), str_lit("*Versions")};
			gbString found = git(repo, {args, gb_count_of(args)}, true);
			defer (gb_string_free(found));
			String text = gbstring_to_string(found);
			String name = {};
			for (isize offset = 0; next_line(text, &offset, &name); /**/) {
				if (name.len != 0 && string_map_get(&markers, name) == nullptr) {
					string_map_set(&markers, copy_string(heap_allocator(), name), tag.version); // the oldest tag wins
				}
			}
		}

		String ls_args[] = {str_lit("ls-tree"), str_lit("-r"), str_lit("--name-only"), tag.name};
		gbString listing = git(repo, {ls_args, gb_count_of(ls_args)});
		defer (gb_string_free(listing));
		StringSet files = {};
		string_set_init(&files, 1<<15);
		defer (string_set_destroy(&files));
		{
			String text = gbstring_to_string(listing);
			String line = {};
			for (isize offset = 0; next_line(text, &offset, &line); /**/) {
				string_set_add(&files, line);
			}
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
				gbString list = git(repo, {show_args, gb_count_of(show_args)});
				read_abilist(&tables[ai], gbstring_to_string(list), cast(u16)(1u << li));
				gb_string_free(list);
				lists |= cast(u16)(1u << li);
			}
			end_tag(&tables[ai], tag.version, lists);
		}
	}

	// Byte-wise order, which is how `glibc_symbol_versions` searches it
	auto names = array_make<String>(heap_allocator());
	{
		StringSet seen = {};
		string_set_init(&seen, 1<<13);
		defer (string_set_destroy(&seen));
		for (GlibcAbiArchTable &t : tables) {
			for (auto const &entry : t.symbols) {
				if (!string_set_update(&seen, entry.key)) {
					array_add(&names, entry.key);
				}
			}
		}
	}
	natural_merge_sort(names.data, names.count, string_compare);
	// One string for all of them, as MSVC gives every string literal a section of its own
	StringMap<isize> name_offsets = {};
	string_map_init(&name_offsets, names.count);
	isize names_size = 0;
	for (String const &name : names) {
		if (names_size > U16_MAX) {
			fatal("the names do not fit a u16 offset");
		}
		string_map_set(&name_offsets, name, names_size);
		names_size += name.len + 1;
	}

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
	for (isize i = 0; i < gb_count_of(glibc_abi_lib_enums); i++) {
		b = gb_string_append_fmt(b, "\tGlibcLib_%-8s = 1<<%td, // %s\n", glibc_abi_lib_enums[i], i, glibc_abi_libs[i]);
	}
	b = gb_string_appendc(b, "};\n\n");

	b = gb_string_append_fmt(b, "// %td names, each ending in a NUL\n", names.count);
	b = gb_string_appendc(b, "gb_global char const glibc_abi_names[] =\n");
	for (String const &name : names) {
		b = gb_string_append_fmt(b, "\t\"%.*s\\0\"\n", LIT(name));
	}
	b = gb_string_appendc(b, "\t;\n\n");

	{
		auto marker_names = array_make<String>(heap_allocator());
		defer (array_free(&marker_names));
		for (auto const &entry : markers) {
			array_add(&marker_names, entry.key);
		}
		natural_merge_sort(marker_names.data, marker_names.count, string_compare);

		b = gb_string_append_fmt(b, "gb_global GlibcAbiMarker const glibc_abi_markers[%td] = {\n", marker_names.count);
		for (String const &name : marker_names) {
			b = gb_string_append_fmt(b, "\t{\"%.*s\", %u},\n", LIT(name), string_map_must_get(&markers, name));
		}
		b = gb_string_appendc(b, "};\n\n");
	}

	for (isize ai = 0; ai < GLIBC_ABI_ARCH_COUNT; ai++) {
		auto entries = array_make<GlibcAbiEntry>(heap_allocator());
		defer (array_free(&entries));
		for (auto const &entry : tables[ai].symbols) {
			isize name = string_map_must_get(&name_offsets, entry.key);
			for (GlibcAbiSymbolVersion const &v : entry.value) {
				array_add(&entries, GlibcAbiEntry{name, &v});
			}
		}
		natural_merge_sort(entries.data, entries.count, [](GlibcAbiEntry const &x, GlibcAbiEntry const &y) -> int {
			if (x.name != y.name) {
				return isize_cmp(x.name, y.name);
			}
			return u64_cmp(x.v->version, y.v->version);
		});

		char const *arch = glibc_abi_arches[ai].name;
		b = gb_string_append_fmt(b, "gb_global GlibcAbiVersion const glibc_abi_%s[%td] = {\n", arch, entries.count);
		isize data_count   = 0;
		isize change_count = 0;
		for (GlibcAbiEntry const &e : entries) {
			b = gb_string_append_fmt(b, "\t{%u, %td, 0x%02x},\n", e.v->version, e.name, cast(u32)e.v->libs);
			data_count   += e.v->size != 0;
			change_count += e.v->changes.count;
		}
		b = gb_string_appendc(b, "};\n\n");

		b = gb_string_append_fmt(b, "gb_global GlibcAbiData const glibc_abi_%s_data[%td] = {\n", arch, data_count);
		for (GlibcAbiEntry const &e : entries) {
			if (e.v->size != 0) {
				b = gb_string_append_fmt(b, "\t{%u, %td, %u},\n", e.v->version, e.name, cast(u32)e.v->size);
			}
		}
		b = gb_string_appendc(b, "};\n\n");

		b = gb_string_append_fmt(b, "gb_global GlibcAbiChange const glibc_abi_%s_changes[%td] = {\n", arch, change_count);
		for (GlibcAbiEntry const &e : entries) {
			for (GlibcAbiChange const &c : e.v->changes) {
				b = gb_string_append_fmt(b, "\t{%u, %td, 0x%02x, %u},\n", e.v->version, e.name, cast(u32)c.libs, c.since);
			}
		}
		b = gb_string_appendc(b, "};\n\n");
	}

	b = gb_string_appendc(b, "gb_internal GlibcAbiArch glibc_abi_arch(TargetArchKind arch) {\n");
	b = gb_string_appendc(b, "\tswitch (arch) {\n");
	for (isize ai = 0; ai < GLIBC_ABI_ARCH_COUNT; ai++) {
		char const *name = glibc_abi_arches[ai].name;
		b = gb_string_append_fmt(b, "\tcase TargetArch_%s: return {%u, {glibc_abi_%s, gb_count_of(glibc_abi_%s)}, {glibc_abi_%s_data, gb_count_of(glibc_abi_%s_data)}, {glibc_abi_%s_changes, gb_count_of(glibc_abi_%s_changes)}};\n",
		                         name, tables[ai].base, name, name, name, name, name, name);
	}
	b = gb_string_appendc(b, "\t}\n");
	b = gb_string_appendc(b, "\treturn {};\n");
	b = gb_string_appendc(b, "}\n");

	gbFile out = {};
	if (gb_file_create(&out, out_path) != gbFileError_None ||
	    !gb_file_write(&out, b, gb_string_length(b)) ||
	    gb_file_close(&out) != gbFileError_None) {
		fatal("could not write %s", out_path);
	}

	gb_printf("%s: %td names, from %.*s to %.*s\n", out_path, names.count, LIT(oldest.name), LIT(newest.name));
	for (isize ai = 0; ai < GLIBC_ABI_ARCH_COUNT; ai++) {
		gb_printf("  %-8s base %u, %u symbols\n", glibc_abi_arches[ai].name, tables[ai].base, tables[ai].symbols.count);
	}
	return 0;
}
