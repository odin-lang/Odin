gb_internal GB_COMPARE_PROC(string_cmp) {
	String const &x = *(String *)a;
	String const &y = *(String *)b;
	return string_compare(x, y);
}

enum CachePathKind {
	CachePath_Invalid,
	CachePath_Missing,
	CachePath_File,
	CachePath_Directory,
};

// A cache root can be a shared directory. Never descend into links or junctions.
gb_internal CachePathKind cache_path_kind(String path) {
	TEMPORARY_ALLOCATOR_GUARD();
#if defined(GB_SYSTEM_WINDOWS)
	String16 name = string_to_win32_path(temporary_allocator(), path);
	DWORD attrs = GetFileAttributesW(cast(wchar_t *)name.text);
	if (attrs == INVALID_FILE_ATTRIBUTES) {
		DWORD err = GetLastError();
		if (err == ERROR_FILE_NOT_FOUND || err == ERROR_PATH_NOT_FOUND) {
			return CachePath_Missing;
		}
		return CachePath_Invalid;
	}
	if ((attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
		return CachePath_Invalid;
	}
	return (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0 ? CachePath_Directory : CachePath_File;
#else
	struct stat s = {};
	if (lstat(alloc_cstring(temporary_allocator(), path), &s) != 0) {
		return errno == ENOENT ? CachePath_Missing : CachePath_Invalid;
	}
	if (S_ISDIR(s.st_mode)) {
		return CachePath_Directory;
	}
	return S_ISREG(s.st_mode) ? CachePath_File : CachePath_Invalid;
#endif
}

gb_internal bool cache_remove_empty_directory(String path) {
#if defined(GB_SYSTEM_WINDOWS)
	String16 name = string_to_win32_path(temporary_allocator(), path);
	return RemoveDirectoryW(cast(wchar_t *)name.text) != 0 || GetLastError() == ERROR_DIR_NOT_EMPTY;
#else
	if (rmdir(alloc_cstring(temporary_allocator(), path)) == 0) {
		return true;
	}
	return errno == ENOTEMPTY || errno == EEXIST;
#endif
}

gb_internal bool cache_file_starts_with(String path, String prefix) {
	if (cache_path_kind(path) != CachePath_File) {
		return false;
	}
	gbFile file = {};
	if (gb_file_open(&file, alloc_cstring(temporary_allocator(), path)) != gbFileError_None) {
		return false;
	}
	defer (gb_file_close(&file));

	u8 *data = temporary_alloc_array<u8>(prefix.len);
	isize n = 0;
	if (!gb_file_read_at_check(&file, data, prefix.len, 0, &n)) {
		return false;
	}
	return make_string(data, n) == prefix;
}

enum {CACHE_HASH_LENGTH = 16};

// Legacy projects used a bare hash. New projects and objects end in -<hash>.
gb_internal bool cache_has_hash(String name) {
	isize start = name.len - CACHE_HASH_LENGTH;
	if (start < 0) {
		return false;
	}
	if (start > 0 && name[start-1] != '-') {
		return false;
	}
	for (isize i = start; i < name.len; i++) {
		if (!gb_char_is_hex_digit(name[i])) {
			return false;
		}
	}
	return true;
}

gb_internal bool cache_owned_file(String name) {
	if (string_ends_with(name, str_lit(".tmp"))) {
		// file_write_atomic appends .<pid>.<thread>.tmp
		name.len -= 4;
		for (int i = 0; i < 2; i++) {
			isize end = name.len;
			while (name.len > 0 && gb_char_is_digit(name[name.len-1])) {
				name.len--;
			}
			if (name.len == end || !string_ends_with(name, '.')) {
				return false;
			}
			name.len--;
		}
		if (name == "manifest.odinc" ||
		    name == "procedures.tsv") {
			return true;
		}
	}

	if (!string_starts_with(name, str_lit("object-"))) {
		return false;
	}
	String ext = path_extension(name);
	if (ext != ".obj" && ext != ".o") {
		return false;
	}
	name.len -= ext.len;
	return cache_has_hash(name);
}

gb_internal void cache_free_directory(Array<FileInfo> *files) {
	for (FileInfo const &file : *files) {
		gb_free(heap_allocator(), file.name.text);
		gb_free(heap_allocator(), file.fullpath.text);
	}
	array_free(files);
}

gb_internal bool cache_remove_file(String path) {
	if (cache_path_kind(path) != CachePath_File) {
		return true;
	}
	return gb_file_remove(cast(char const *)path.text) != 0;
}

// A build keeps its live objects and profile. clear-cache removes both.
gb_internal bool cache_remove_objects(String dir, StringSet *live) {
	Array<FileInfo> files = {};
	defer (cache_free_directory(&files));
	if (read_directory(dir, &files) != ReadDirectory_None) {
		return false;
	}

	bool ok = true;
	for (FileInfo const &file : files) {
		if (file.is_dir) {
			continue;
		}

		if (live != nullptr && string_set_exists(live, file.name)) {
			continue;
		}

		if (file.name == "procedures.tsv") {
			if (live != nullptr || !cache_file_starts_with(file.fullpath, str_lit("ticks\t"))) {
				continue;
			}
		} else if (!cache_owned_file(file.name)) {
			continue;
		}

		ok &= cache_remove_file(file.fullpath);
	}
	return ok;
}

enum CacheClearResult {
	CacheClear_Skipped,
	CacheClear_Cleared,
	CacheClear_Failed,
};

gb_internal CacheClearResult cache_clear_legacy_project(String dir) {
	TEMPORARY_ALLOCATOR_GUARD();
	String outputs = concatenate_strings(temporary_allocator(), dir, str_lit("/outputs.manifest"));
	String args    = concatenate_strings(temporary_allocator(), dir, str_lit("/args.manifest"));
	if (cache_path_kind(args) != CachePath_File) {
		return CacheClear_Skipped;
	}
	if (!cache_file_starts_with(outputs, str_lit("6 output\n"))) {
		return CacheClear_Skipped;
	}

	// Whole-build caches used a fixed set of output names.
	String names[] = {
		str_lit("/output"), str_lit("/symbols"), str_lit("/import_lib"),
		str_lit("/files.manifest"), str_lit("/env.manifest"),
		str_lit("/args.manifest"), str_lit("/outputs.manifest"),
	};
	for (String name : names) {
		String path = concatenate_strings(temporary_allocator(), dir, name);
		if (!cache_remove_file(path)) {
			return CacheClear_Failed;
		}
	}
	return CacheClear_Cleared;
}

gb_internal CacheClearResult cache_clear_project(String dir) {
	TEMPORARY_ALLOCATOR_GUARD();
	String manifest = concatenate_strings(temporary_allocator(), dir, str_lit("/manifest.odinc"));
	String lock     = concatenate_strings(temporary_allocator(), dir, str_lit("/cache.lock"));
	if (cache_path_kind(lock) != CachePath_File || cache_path_kind(manifest) != CachePath_File) {
		return CacheClear_Skipped;
	}

	gbFile file = {};
	if (!file_open_locked(&file, lock, false)) {
		return CacheClear_Failed;
	}
	if (gb_file_size(&file) != 1 || !cache_file_starts_with(manifest, str_lit("ODNC"))) {
		gb_file_close(&file);
		return CacheClear_Skipped;
	}

	// Keep the manifest until the objects are gone so a failed clear can be retried.
	if (!cache_remove_objects(dir, nullptr) ||
	    !gb_file_remove(cast(char const *)manifest.text)) {
		gb_file_close(&file);
		return CacheClear_Failed;
	}
	return file_close_and_remove_locked(&file, lock) ? CacheClear_Cleared : CacheClear_Failed;
}

gb_internal bool try_clear_cache(Array<String> const &args, int arg_count) {
	bool has_path = args.count == 3;
	if (args.count != arg_count ||
	    args.count > 3 ||
	    (has_path && args[2][0] == '-')) {
		gb_printf_err("Usage: odin clear-cache [directory]\n");
		return false;
	}
	String path = has_path ? args[2] : str_lit(".odin-cache");

	TEMPORARY_ALLOCATOR_GUARD();
	String root = path_spelled(temporary_allocator(), path);
	if (root.len == 0 || path_is_root(root)) {
		gb_printf_err("Invalid cache directory '%.*s'\n", LIT(path));
		return false;
	}

	CachePathKind kind = cache_path_kind(root);
	if (kind == CachePath_Missing) {
		return true;
	}

	Array<FileInfo> projects = {};
	defer (cache_free_directory(&projects));
	ReadDirectoryError err = ReadDirectory_NotDir;
	if (kind == CachePath_Directory) {
		err = read_directory(root, &projects);
	}
	if (err == ReadDirectory_Empty) {
		return true;
	}
	if (err != ReadDirectory_None) {
		gb_printf_err("Cannot read cache directory '%.*s'\n", LIT(root));
		return false;
	}

	bool cleared = false;
	for (FileInfo const &project : projects) {
		if (!project.is_dir || !cache_has_hash(project.name)) {
			continue;
		}
		if (cache_path_kind(project.fullpath) != CachePath_Directory) {
			continue;
		}

		bool legacy = project.name.len == CACHE_HASH_LENGTH;
		CacheClearResult result = legacy ? cache_clear_legacy_project(project.fullpath) : cache_clear_project(project.fullpath);
		if (result == CacheClear_Skipped) {
			continue;
		}
		if (result == CacheClear_Failed || !cache_remove_empty_directory(project.fullpath)) {
			gb_printf_err("Cannot clear cache project '%.*s'\n", LIT(project.fullpath));
			return false;
		}
		cleared = true;
	}
	if (cleared && !cache_remove_empty_directory(root)) {
		gb_printf_err("Cannot remove cache directory '%.*s'\n", LIT(root));
		return false;
	}
	return true;
}

gb_internal bool check_if_exists_directory_otherwise_create(String const &str) {
#if defined(GB_SYSTEM_WINDOWS)
	String16 wstr = string_to_win32_path(permanent_allocator(), str);
	wchar_t *wstr_c = alloc_wstring(permanent_allocator(), wstr);
	return CreateDirectoryW(wstr_c, nullptr);
#else
	char const *str_c = alloc_cstring(permanent_allocator(), str);
	if (!gb_file_exists(str_c)) {
		int status = mkdir(str_c, S_IRWXU | S_IRWXG | S_IROTH | S_IXOTH);
		return status == 0;
	}
	return false;
#endif
}

gb_internal String cache_read_file(String path) {
	gbFile f = {};
	if (gb_file_open(&f, alloc_cstring(temporary_allocator(), path)) != gbFileError_None) {
		return {};
	}
	defer (gb_file_close(&f));

	i64 size = gb_file_size(&f);
	if (size <= 0 || size > I32_MAX) {
		return {};
	}

	u8   *data = temporary_alloc_array<u8>(cast(isize)size);
	isize n    = 0;
	if (!gb_file_read_at_check(&f, data, cast(isize)size, 0, &n) || n != size) {
		return {};
	}

	return make_string(data, n);
}

gb_internal bool cache_write_file(String path, void const *data, isize size) {
	char const *cpath = alloc_cstring(temporary_allocator(), path);
	gb_file_remove(cpath);

	String part = make_string(cast(u8 const *)data, size);
	return file_write_parts(cpath, &part, 1);
}

gb_internal String cache_base_directory() {
	String output = build_context.build_paths[BuildPath_Output].basename;
	return concatenate_strings(permanent_allocator(), output, str_lit("/.odin-cache"));
}
