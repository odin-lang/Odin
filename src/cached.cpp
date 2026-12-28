gb_internal GB_COMPARE_PROC(string_cmp) {
	String const &x = *(String *)a;
	String const &y = *(String *)b;
	return string_compare(x, y);
}

gb_internal bool recursively_delete_directory(String const &path) {
	gbAllocator ha = heap_allocator();
#if defined(GB_SYSTEM_WINDOWS)
	String pattern = concatenate_strings(ha, path, str_lit("\\*"));
	String16 wpattern = string_to_win32_path(ha, pattern);
	gb_free(ha, pattern.text);

	WIN32_FIND_DATAW data = {};
	HANDLE hfind = FindFirstFileW(cast(wchar_t *)wpattern.text, &data);
	gb_free(ha, wpattern.text);
	if (hfind == INVALID_HANDLE_VALUE) {
		return false;
	}

	bool ok = true;
	do {
		String name = string16_to_string(ha, make_string16_c(cast(u16 *)data.cFileName));
		if (name != "." && name != "..") {
			String child = concatenate3_strings(ha, path, str_lit("\\"), name);
			String16 wchild = string_to_win32_path(ha, child);
			wchar_t *wc = cast(wchar_t *)wchild.text;
			DWORD attributes = data.dwFileAttributes;
			if ((attributes & FILE_ATTRIBUTE_DIRECTORY) && !(attributes & FILE_ATTRIBUTE_REPARSE_POINT)) {
				ok = recursively_delete_directory(child);
			} else if (attributes & FILE_ATTRIBUTE_DIRECTORY) {
				ok = RemoveDirectoryW(wc) != 0;
			} else {
				if (attributes & FILE_ATTRIBUTE_READONLY) {
					SetFileAttributesW(wc, attributes & ~FILE_ATTRIBUTE_READONLY);
				}
				ok = DeleteFileW(wc) != 0;
			}
			gb_free(ha, wchild.text);
			gb_free(ha, child.text);
		}
		gb_free(ha, name.text);
	} while (ok && FindNextFileW(hfind, &data));
	if (ok && GetLastError() != ERROR_NO_MORE_FILES) {
		ok = false;
	}
	FindClose(hfind);
	if (!ok) {
		return false;
	}

	String16 wpath = string_to_win32_path(ha, path);
	bool removed = RemoveDirectoryW(cast(wchar_t *)wpath.text) != 0;
	gb_free(ha, wpath.text);
	return removed;
#else
	char *cpath = alloc_cstring(ha, path);
	DIR *dir = opendir(cpath);
	if (dir == nullptr) {
		gb_free(ha, cpath);
		return false;
	}

	bool ok = true;
	while (ok) {
		struct dirent *entry = readdir(dir);
		if (entry == nullptr) {
			break;
		}
		String name = make_string_c(entry->d_name);
		if (name == "." || name == "..") {
			continue;
		}
		String child = concatenate3_strings(ha, path, str_lit("/"), name);
		struct stat s;
		if (lstat(cast(char const *)child.text, &s) != 0) {
			ok = false;
		} else if (S_ISDIR(s.st_mode)) {
			ok = recursively_delete_directory(child);
		} else {
			ok = unlink(cast(char const *)child.text) == 0;
		}
		gb_free(ha, child.text);
	}
	closedir(dir);

	if (ok) {
		ok = rmdir(cpath) == 0;
	}
	gb_free(ha, cpath);
	return ok;
#endif
}

gb_internal bool try_clear_cache(Array<String> const &args) {
	String dir = str_lit(".");
	for (isize i = 2; i < args.count; i++) {
		String arg = args[i];
		String out = {};
		if (string_starts_with(arg, str_lit("-out:")) || string_starts_with(arg, str_lit("-out="))) {
			out = substring(arg, 5, arg.len);
		} else if (string_starts_with(arg, str_lit("--out:")) || string_starts_with(arg, str_lit("--out="))) {
			out = substring(arg, 6, arg.len);
		} else {
			gb_printf_err("Unknown argument for clear-cache: %.*s\n", LIT(arg));
			return false;
		}
		String spelled = path_spelled(permanent_allocator(), out);
		if (spelled.len == 0) {
			gb_printf_err("Invalid -out path %.*s\n", LIT(out));
			return false;
		}

		if (path_is_directory(spelled)) {
			dir = spelled;
			continue;
		}

		isize slash = spelled.len;
		while (slash > 0 && spelled[slash-1] != '/') {
			slash--;
		}
		dir = substring(spelled, 0, gb_max(slash-1, 0));
		if (dir.len == 0 || (dir.len == 2 && dir[1] == ':')) {
			dir = substring(spelled, 0, slash);
		}
	}
	String cache_dir = concatenate_strings(permanent_allocator(), dir, str_lit("/.odin-cache"));
	if (!path_is_directory(cache_dir)) {
		return true;
	}
	return recursively_delete_directory(cache_dir);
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
	String dir    = concatenate_strings(permanent_allocator(), output, str_lit("/.odin-cache"));
	(void)check_if_exists_directory_otherwise_create(dir);
	return dir;
}
