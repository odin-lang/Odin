// Shadow verification only. The caller owns a scratch copy of an immutable cache object.

#if defined(GB_SYSTEM_WINDOWS) && LLVM_VERSION_MAJOR >= 22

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

gb_internal bool lb_cv_patch_checksums(lbModule *m, String strings, String records, Array<u64> *patched) {
	// A C13 MD5 record has a string offset, size, kind, 16-byte digest and two padding bytes.
	if (records.len%24 != 0) {
		return false;
	}

	for (isize i = 0; i < records.len; i += 24) {
		u8 *record = records.text+i;
		u32 offset = lb_cv_u32(record);
		if (offset >= strings.len || record[4] != 16 || record[5] != 1) {
			return false;
		}
		u8 *name = strings.text+offset;
		u8 const *end = cast(u8 const *)gb_memchr(name, 0, strings.len-offset);
		if (end == nullptr || end == name) {
			return false;
		}

		// CodeView uses backslashes even when Odin's path uses forward slashes.
		String path = make_string(name, end-name);
		AstFile **file = string_map_get(&m->info->files, path);
		if (file == nullptr) {
			path = copy_string(temporary_allocator(), path);
			for (isize j = 0; j < path.len; j++) {
				if (path[j] == '\\') {
					path.text[j] = '/';
				}
			}
			file = string_map_get(&m->info->files, path);
		}
		if (file == nullptr) {
			return false;
		}

		u8 *digest = record+6;
		u8 hex[32];
		lb_debug_checksum_hex(hex, digest);
		String old = make_string(hex, 32);
		String now = lb_debug_file_checksum(*file);
		if (old == now) {
			continue;
		}

		array_add(patched, lb_fp_debug_source((*file)->fullpath, old));
		for (isize j = 0; j < 16; j++) {
			digest[j] = cast(u8)((gb_hex_digit_to_int(now[2*j]) << 4) | gb_hex_digit_to_int(now[2*j+1]));
		}
	}
	return true;
}

gb_internal bool lb_cv_patch_section(lbModule *m, String data, Array<u64> *patched) {
	if (data.len < 4 || lb_cv_u32(data.text) != 4) { // CV_SIGNATURE_C13
		return false;
	}

	String strings = {};
	String checksums = {};
	for (isize pos = 4; pos < data.len; ) {
		if (data.len-pos < 8) {
			return false;
		}
		u32 kind = lb_cv_u32(data.text+pos);
		isize size = lb_cv_u32(data.text+pos+4);
		pos += 8;
		if (size > data.len-pos) {
			return false;
		}
		if (kind == 0xf3 || kind == 0xf4) { // DEBUG_S_STRINGTABLE, DEBUG_S_FILECHKSMS
			String *part = kind == 0xf3 ? &strings : &checksums;
			if (part->text != nullptr) {
				return false;
			}
			*part = substring(data, pos, pos+size);
		}
		pos += (size+3) & ~cast(isize)3;
		if (pos > data.len) {
			return false;
		}
	}
	return checksums.len == 0 || lb_cv_patch_checksums(m, strings, checksums, patched);
}

gb_internal bool lb_patch_debug_checksums(lbModule *m, String object) {
	if (object.len < IMAGE_SIZEOF_FILE_HEADER) {
		return false;
	}
	auto *header = cast(IMAGE_FILE_HEADER *)object.text;
	if (header->Machine != IMAGE_FILE_MACHINE_AMD64 || header->SizeOfOptionalHeader != 0) {
		return false;
	}
	isize start = IMAGE_SIZEOF_FILE_HEADER + header->NumberOfSections*IMAGE_SIZEOF_SECTION_HEADER;
	isize table = header->PointerToSymbolTable;
	if (table < start || table > object.len) {
		return false;
	}
	if (header->NumberOfSymbols > (object.len-table)/IMAGE_SIZEOF_SYMBOL) {
		return false;
	}

	auto *sections = cast(IMAGE_SECTION_HEADER *)(header+1);
	auto *symbols  = cast(IMAGE_SYMBOL *)(object.text+table);

	auto patched = array_make<u64>(temporary_allocator());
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
		if (gb_memcompare(section->Name, ".debug$S", 8) != 0 || pos < start || pos > table || section->SizeOfRawData > table-pos) {
			return false;
		}

		String data = substring(object, pos, pos+section->SizeOfRawData);
		auto *aux = cast(IMAGE_AUX_SYMBOL *)(sym+1);
		if (aux->Section.CheckSum != lb_coff_section_checksum(data)) {
			return false;
		}

		isize before = patched.count;
		if (!lb_cv_patch_section(m, data, &patched)) {
			return false;
		}

		if (patched.count != before) {
			aux->Section.CheckSum = lb_coff_section_checksum(data);
		}
	}

	// Every changed input must have been found under its original path and digest.
	fp_unique_hashes(patched);
	return lb_cache_bytes(patched) == lb_cache_bytes(m->fingerprint->changed_checksums);
}

#endif /* defined(GB_SYSTEM_WINDOWS) && LLVM_VERSION_MAJOR >= 22 */
