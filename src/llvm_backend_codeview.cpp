#if defined(GB_SYSTEM_WINDOWS)
gb_internal IMAGE_FILE_HEADER *lb_coff_header(String object) {
	if (object.len < IMAGE_SIZEOF_FILE_HEADER) {
		return nullptr;
	}
	auto *header = cast(IMAGE_FILE_HEADER *)object.text;
	if (header->Machine != IMAGE_FILE_MACHINE_AMD64 || header->SizeOfOptionalHeader != 0) {
		return nullptr;
	}
	isize start = IMAGE_SIZEOF_FILE_HEADER + header->NumberOfSections*IMAGE_SIZEOF_SECTION_HEADER;
	isize table = header->PointerToSymbolTable;
	if (table < start || table > object.len) {
		return nullptr;
	}
	if (header->NumberOfSymbols > (object.len-table)/IMAGE_SIZEOF_SYMBOL) {
		return nullptr;
	}

	return header;
}
#endif

#if defined(GB_SYSTEM_WINDOWS) && LLVM_VERSION_MAJOR >= 22

gb_internal bool lb_can_patch_codeview() {
	return build_context.ODIN_DEBUG && build_uses_object_cache() &&
	       build_context.metrics.os == TargetOs_windows && build_context.metrics.arch == TargetArch_amd64 &&
	       build_context.path_prefix_maps.count == 0;
}

gb_internal u32 lb_coff_section_checksum(String data) {
	// LLVM uses the reflected CRC32 polynomial with zero initial and final XORs.
	u32 crc = 0;
	for (isize i = 0; i < data.len; i++) {
		crc = (crc >> 8) ^ GB__CRC32_TABLE[(crc ^ data[i]) & 0xff];
	}
	return crc;
}

gb_internal u32 lb_cv_u32(u8 const *p) {
	u32 value;
	gb_memcopy(&value, p, gb_size_of(value));
	return value;
}

gb_internal AstFile *lb_cv_source_file(CheckerInfo *info, String strings, u32 offset) {
	if (offset >= strings.len) {
		return nullptr;
	}
	u8 *name = strings.text+offset;
	u8 const *end = cast(u8 const *)gb_memchr(name, 0, strings.len-offset);
	if (end == nullptr || end == name) {
		return nullptr;
	}

	String path = make_string(name, end-name);
	if (AstFile **file = string_map_get(&info->files, path)) {
		return *file;
	}

	// CodeView uses backslashes even when Odin's path uses forward slashes.
	path = copy_string(temporary_allocator(), path);
	for (isize i = 0; i < path.len; i++) {
		if (path[i] == '\\') {
			path.text[i] = '/';
		}
	}
	AstFile **file = string_map_get(&info->files, path);
	return file != nullptr ? *file : nullptr;
}

// C13 DEBUG_S_FILECHKSMS entries are variable length. We only accept MD5.
struct lbCodeViewMD5 {
	u8 name_offset[4];
	u8 size;
	u8 kind;
	u8 digest[16];
	u8 padding[2];
};

struct lbCodeViewPatch {
	CheckerInfo *            info;
	Array<lbChecksumChange> *changes; // nullptr for an overlay with no manifest to update
	bool                     has_checksums;
};

gb_internal bool lb_cv_record_change(Array<lbChecksumChange> &changes, String path, String old, String now) {
	u64 key = lb_fp_debug_source(path, old);
	for (lbChecksumChange &change : changes) {
		if (*change.manifest_key == key) {
			change.replacement = lb_fp_debug_source(path, now);
			return true;
		}
	}
	return false;
}

gb_internal bool lb_cv_patch_checksums(lbCodeViewPatch *patch, String strings, String records, bool *changed) {
	if (records.len%gb_size_of(lbCodeViewMD5) != 0) {
		return false;
	}

	for (isize i = 0; i < records.len; i += gb_size_of(lbCodeViewMD5)) {
		auto *record = cast(lbCodeViewMD5 *)(records.text+i);
		if (record->kind != 1 || record->size != gb_size_of(record->digest)) {
			return false;
		}
		AstFile *file = lb_cv_source_file(patch->info, strings, lb_cv_u32(record->name_offset));
		if (file == nullptr) {
			return false;
		}

		u8 hex[32];
		lb_debug_checksum_hex(hex, record->digest);
		String old = make_string(hex, 32);
		String now = lb_debug_file_checksum(file);
		if (old == now) {
			continue;
		}

		if (patch->changes != nullptr && !lb_cv_record_change(*patch->changes, file->fullpath, old, now)) {
			return false;
		}

		for (isize j = 0; j < record->size; j++) {
			record->digest[j] = cast(u8)((gb_hex_digit_to_int(now[2*j]) << 4) | gb_hex_digit_to_int(now[2*j+1]));
		}
		*changed = true;
	}
	return true;
}

gb_internal bool lb_cv_patch_section(lbCodeViewPatch *patch, String data, IMAGE_AUX_SYMBOL *aux) {
	if (data.len < 4 || lb_cv_u32(data.text) != 4) { // CV_SIGNATURE_C13
		return false;
	}
	if (aux->Section.CheckSum != lb_coff_section_checksum(data)) {
		return false;
	}

	String strings = {};
	String checksums = {};
	for (isize pos = 4; pos < data.len; ) {
		if (data.len-pos < 8) {
			return false;
		}
		u32 kind = lb_cv_u32(data.text+pos);
		u32 size = lb_cv_u32(data.text+pos+4);
		pos += 8;
		i64 padded_size = align_formula(size, 4);
		if (padded_size > data.len-pos) {
			return false;
		}
		if (kind == 0xf3 || kind == 0xf4) { // DEBUG_S_STRINGTABLE, DEBUG_S_FILECHKSMS
			String *part = kind == 0xf3 ? &strings : &checksums;
			if (part->text != nullptr) {
				return false;
			}
			*part = substring(data, pos, pos+cast(isize)size);
		}
		pos += cast(isize)padded_size;
	}

	patch->has_checksums |= checksums.len != 0;

	bool changed = false;
	if (!lb_cv_patch_checksums(patch, strings, checksums, &changed)) {
		return false;
	}

	if (changed) {
		aux->Section.CheckSum = lb_coff_section_checksum(data);
	}
	return true;
}

// Mutate only the worker's scratch copy. Discard it if any input cannot be accounted for.
gb_internal bool lb_cv_patch_object(CheckerInfo *info, String object, Array<lbChecksumChange> *changes = nullptr) {
	auto *header = lb_coff_header(object);
	if (header == nullptr) {
		return false;
	}
	isize start = IMAGE_SIZEOF_FILE_HEADER + header->NumberOfSections*IMAGE_SIZEOF_SECTION_HEADER;
	isize table = header->PointerToSymbolTable;
	auto *sections = cast(IMAGE_SECTION_HEADER *)(header+1);
	auto *symbols  = cast(IMAGE_SYMBOL *)(object.text+table);

	lbCodeViewPatch patch = {info, changes};
	for (isize i = 0; i < header->NumberOfSymbols; /**/) {
		IMAGE_SYMBOL *sym = symbols+i;
		i += 1+sym->NumberOfAuxSymbols;
		if (i > header->NumberOfSymbols) {
			return false;
		}

		if (sym->StorageClass != IMAGE_SYM_CLASS_STATIC || gb_memcompare(sym->N.ShortName, ".debug$S", 8) != 0) {
			continue;
		}

		if (sym->NumberOfAuxSymbols != 1 || sym->SectionNumber <= 0 || sym->SectionNumber > header->NumberOfSections) {
			return false;
		}

		IMAGE_SECTION_HEADER *section = sections+sym->SectionNumber-1;
		isize pos = section->PointerToRawData;
		if (gb_memcompare(section->Name, ".debug$S", 8) != 0) {
			return false;
		}
		if (pos < start || pos > table || section->SizeOfRawData > table-pos) {
			return false;
		}

		String data = substring(object, pos, pos+section->SizeOfRawData);
		auto *aux = cast(IMAGE_AUX_SYMBOL *)(sym+1);
		if (!lb_cv_patch_section(&patch, data, aux)) {
			return false;
		}
	}

	if (changes != nullptr) {
		// Every changed input must match its original path and digest.
		for (lbChecksumChange const &change : *changes) {
			if (change.replacement == 0) {
				return false;
			}
		}
	}
	return patch.has_checksums;
}

#else

gb_internal bool lb_can_patch_codeview() {
	return false;
}

gb_internal bool lb_cv_patch_object(CheckerInfo *info, String object, Array<lbChecksumChange> *changes = nullptr) {
	return false;
}

#endif /* defined(GB_SYSTEM_WINDOWS) && LLVM_VERSION_MAJOR >= 22 */
