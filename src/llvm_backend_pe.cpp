// Verify each linked image against its own input objects. Section placement is
// local to one link, so only compare addresses after resolving the COFF target.
struct lbPEAddress {
	String file;
	u32    rva;
	u32    size; // Filled for procedure COMDATs
};

typedef IMAGE_AMD64_RUNTIME_FUNCTION_ENTRY lbPEUnwind;

struct lbPEImage {
	String                      data;
	u64                         base;
	u32                         tls_start;
	u32                         tls_end;
	Slice<IMAGE_SECTION_HEADER> sections;
	Slice<lbPEUnwind>           unwind;
	Slice<bool>                 checked;
	StringMap<lbPEAddress>      publics;
	StringMap<StringMap<u32>>   locals; // Object name -> private symbol -> RVA
	isize                       code;
	isize                       relocations;
	isize                       records;
};

gb_internal void lb_pe_destroy(lbPEImage *image) {
	for (auto &entry : image->locals) {
		string_map_destroy(&entry.value);
	}
	string_map_destroy(&image->locals);
	string_map_destroy(&image->publics);
}

gb_internal IMAGE_SECTION_HEADER *lb_pe_section(lbPEImage *image, u32 rva) {
	for (auto &section : image->sections) {
		if (rva >= section.VirtualAddress && rva-section.VirtualAddress < section.Misc.VirtualSize) {
			return &section;
		}
	}
	return nullptr;
}

// Return only the part of the section backed by bytes in the image.
gb_internal String lb_pe_bytes(lbPEImage *image, u32 rva, IMAGE_SECTION_HEADER *section = nullptr) {
	if (section == nullptr) {
		section = lb_pe_section(image, rva);
		if (section == nullptr) {
			return {};
		}
	}

	u32 offset = rva-section->VirtualAddress;
	u32 end    = gb_min(section->SizeOfRawData, section->Misc.VirtualSize);
	if (offset > end) {
		return {};
	}
	return make_string(image->data.text+section->PointerToRawData+offset, end-offset);
}

// LINK can merge .tls into .rdata. TLS offsets are relative to the template.
gb_internal bool lb_pe_read_tls(lbPEImage *image, IMAGE_OPTIONAL_HEADER64 const &header) {
	if (header.NumberOfRvaAndSizes <= IMAGE_DIRECTORY_ENTRY_TLS) {
		return true;
	}
	auto &dir = header.DataDirectory[IMAGE_DIRECTORY_ENTRY_TLS];
	if (dir.Size == 0) {
		return true;
	}

	String data = lb_pe_bytes(image, dir.VirtualAddress);
	if (dir.Size < gb_size_of(IMAGE_TLS_DIRECTORY64) ||
	    data.len < gb_size_of(IMAGE_TLS_DIRECTORY64)) {
		return false;
	}

	auto *tls = cast(IMAGE_TLS_DIRECTORY64 *)data.text;
	u64 start = tls->StartAddressOfRawData;
	u64 end   = tls->EndAddressOfRawData;
	if (start < image->base || end < start ||
	    end-image->base > header.SizeOfImage) {
		return false;
	}

	image->tls_start = cast(u32)(start-image->base);
	image->tls_end   = cast(u32)(end-image->base);
	return true;
}

gb_internal bool lb_pe_read_unwind_table(lbPEImage *image, IMAGE_DATA_DIRECTORY const &dir) {
	if (dir.Size == 0) {
		return true;
	}
	if ((dir.VirtualAddress & 3) != 0 || dir.Size % gb_size_of(lbPEUnwind) != 0) {
		return false;
	}

	String data = lb_pe_bytes(image, dir.VirtualAddress);
	if (data.len < dir.Size) {
		return false;
	}

	image->unwind  = {cast(lbPEUnwind *)data.text, dir.Size/gb_size_of(lbPEUnwind)};
	image->checked = slice_make<bool>(temporary_allocator(), image->unwind.count);

	u32 end = 0;
	for (auto &entry : image->unwind) {
		if (entry.BeginAddress < end || entry.BeginAddress >= entry.EndAddress) {
			return false;
		}
		end = entry.EndAddress;
	}
	return true;
}

gb_internal bool lb_pe_open(lbPEImage *image, String path) {
	String data = cache_read_file(path);
	if (data.len < gb_size_of(IMAGE_DOS_HEADER)) {
		return false;
	}

	auto *dos = cast(IMAGE_DOS_HEADER *)data.text;
	isize offset = dos->e_lfanew;
	if (dos->e_magic != IMAGE_DOS_SIGNATURE) {
		return false;
	}
	if (offset < 0) {
		return false;
	}
	if (offset+gb_size_of(IMAGE_NT_HEADERS64) > data.len) {
		return false;
	}

	auto *nt   = cast(IMAGE_NT_HEADERS64 *)(data.text+offset);
	auto &file = nt->FileHeader;
	auto &opt  = nt->OptionalHeader;
	if (nt->Signature != IMAGE_NT_SIGNATURE || file.Machine != IMAGE_FILE_MACHINE_AMD64) {
		return false;
	}
	if (file.SizeOfOptionalHeader != gb_size_of(opt) || opt.Magic != IMAGE_NT_OPTIONAL_HDR64_MAGIC) {
		return false;
	}
	if (opt.NumberOfRvaAndSizes <= IMAGE_DIRECTORY_ENTRY_EXCEPTION) {
		return false;
	}

	offset += gb_size_of(*nt);
	if (offset + file.NumberOfSections*IMAGE_SIZEOF_SECTION_HEADER > data.len) {
		return false;
	}

	image->data     = data;
	image->base     = opt.ImageBase;
	image->sections = {cast(IMAGE_SECTION_HEADER *)(data.text+offset), file.NumberOfSections};

	u64 end = opt.SizeOfHeaders;
	for (auto &section : image->sections) {
		if (cast(isize)section.PointerToRawData + section.SizeOfRawData > data.len) {
			return false;
		}
		if (section.VirtualAddress < end) {
			return false;
		}
		end = cast(u64)section.VirtualAddress + section.Misc.VirtualSize;
		if (end > opt.SizeOfImage) {
			return false;
		}
	}

	if (!lb_pe_read_tls(image, opt)) {
		return false;
	}
	return lb_pe_read_unwind_table(image, opt.DataDirectory[IMAGE_DIRECTORY_ENTRY_EXCEPTION]);
}

gb_internal String lb_pe_pop_field(String *line) {
	isize end = line->len;
	while (line->len > 0 && line->text[line->len-1] != ' ') {
		line->len--;
	}

	String field = make_string(line->text+line->len, end-line->len);
	*line = string_trim_trailing_whitespace(*line);
	return field;
}

// MAP rows end with a 64-bit address, optional flags and the owning object.
// Parse from the right because the symbol itself can contain spaces.
gb_internal bool lb_pe_map_row(String line, String *symbol, String *file, u64 *address) {
	if (line.len < 32) {
		return false;
	}

	line = substring(line, 13, line.len); // Skip ssss:oooooooo
	*file = lb_pe_pop_field(&line);
	while (line.len != 0) {
		String field = lb_pe_pop_field(&line);
		if (field.len != 16) {
			continue;
		}

		u64 value = 0;
		for (isize i = 0; i < field.len; i++) {
			i32 digit = gb_hex_digit_to_int(field[i]);
			if (digit < 0) {
				return false;
			}
			value = (value << 4) | digit;
		}
		*address = value;
		*symbol  = string_trim_whitespace(line);
		return symbol->len != 0;
	}
	return false;
}

gb_internal bool lb_pe_read_map(lbPEImage *image, String map) {
	String_Iterator it = {cache_read_file(map)};
	String line = {};
	bool publics = false;
	bool local   = false;
	while (string_split_iterator_next(&it, '\n', &line)) {
		line = string_trim_whitespace(line);
		if (!publics) {
			publics = string_index(line, str_lit("Publics by Value")) >= 0;
			continue;
		}

		if (line == "Static symbols") {
			local = true;
			continue;
		}

		if (line.len < 5 || line[4] != ':' || string_starts_with(line, str_lit("0000:"))) {
			continue;
		}

		String symbol = {};
		String file   = {};
		u64 address = 0;
		if (!lb_pe_map_row(line, &symbol, &file, &address)) {
			gb_printf_err("Invalid symbol row in '%.*s': %.*s\n", LIT(map), LIT(line));
			return false;
		}
		if (address < image->base || address-image->base > U32_MAX) {
			gb_printf_err("Invalid map address for '%.*s' in '%.*s'\n", LIT(symbol), LIT(map));
			return false;
		}

		u32 rva = cast(u32)(address-image->base);
		if (!local) {
			if (string_map_get(&image->publics, symbol) != nullptr) {
				gb_printf_err("Duplicate map symbol '%.*s' in '%.*s'\n", LIT(symbol), LIT(map));
				return false;
			}
			string_map_set(&image->publics, symbol, lbPEAddress{file, rva});
			continue;
		}

		auto *names = string_map_get(&image->locals, file);
		if (names == nullptr) {
			string_map_set(&image->locals, file, StringMap<u32>{});
			names = string_map_get(&image->locals, file);
		}

		// The linker can repeat static names. An ambiguous name cannot locate a section.
		if (string_map_get(names, symbol) != nullptr) {
			rva = 0;
		}
		string_map_set(names, symbol, rva);
	}

	if (!publics) {
		gb_printf_err("Missing public symbols in linker map '%.*s'\n", LIT(map));
		return false;
	}
	return true;
}

struct lbPEObject {
	lbOverlayObject obj;
	lbPEImage *     image;
	Slice<u32>      rvas;    // COFF section index -> start in this image
	Array<isize>    pending;
};

// The first reference locates the section. All subsequent references, including
// back edges through constants and jump tables, must agree with that placement.
gb_internal bool lb_pe_bind(lbPEObject *input, IMAGE_SYMBOL *symbol, u32 address) {
	if (symbol->SectionNumber <= 0 || address <= symbol->Value) {
		return false;
	}

	isize index = symbol->SectionNumber-1;
	u32 rva = address-symbol->Value;
	if (input->rvas[index] != 0) {
		return input->rvas[index] == rva;
	}

	input->rvas[index] = rva;
	array_add(&input->pending, index);
	return true;
}

gb_internal bool lb_pe_section_offset(lbPEImage *image, u32 rva, u32 offset) {
	if (rva >= image->tls_start && rva < image->tls_end) {
		return offset == rva-image->tls_start;
	}

	auto *section = lb_pe_section(image, rva);
	return section != nullptr && offset == rva-section->VirtualAddress;
}

// Undo the linker's fixup, then check the result against the target symbol.
gb_internal bool lb_pe_relocation(lbPEObject *input, IMAGE_SYMBOL *symbol, u16 type, u32 site, u64 value) {
	auto *image = input->image;
	u32 target = cast(u32)value;
	if (type == IMAGE_REL_AMD64_ADDR64) {
		u64 rva = value-image->base;
		if (rva > U32_MAX) {
			return false;
		}
		target = cast(u32)rva;
	} else if (type >= IMAGE_REL_AMD64_REL32 && type <= IMAGE_REL_AMD64_REL32_5) {
		// REL32_n counts n more bytes after the displacement.
		u32 bias = type-IMAGE_REL_AMD64_REL32;
		target += site + 4 + bias;
	} else if (type != IMAGE_REL_AMD64_ADDR32NB && type != IMAGE_REL_AMD64_SECREL) {
		return false;
	}

	if (symbol->StorageClass == IMAGE_SYM_CLASS_STATIC) {
		return type != IMAGE_REL_AMD64_SECREL && lb_pe_bind(input, symbol, target);
	}
	if (symbol->StorageClass != IMAGE_SYM_CLASS_EXTERNAL && symbol->StorageClass != IMAGE_SYM_CLASS_WEAK_EXTERNAL) {
		return false;
	}

	String name = lb_overlay_symbol(symbol, input->obj.strings);
	auto *dest = string_map_get(&image->publics, name);
	if (dest == nullptr) {
		return false;
	}
	if (type == IMAGE_REL_AMD64_SECREL) {
		return lb_pe_section_offset(image, dest->rva, target);
	}
	return target == dest->rva;
}

gb_internal bool lb_pe_verify_section(lbPEObject *input, isize index) {
	auto &obj = input->obj;
	auto *image = input->image;
	auto *section = obj.sections+index;
	if (!lb_overlay_section_valid(obj, section)) {
		return false;
	}

	u32 rva = input->rvas[index];
	auto *output = lb_pe_section(image, rva);
	if (output == nullptr) {
		return false;
	}

	isize size = section->SizeOfRawData;
	if (size > output->Misc.VirtualSize - (rva-output->VirtualAddress)) {
		return false;
	}
	if ((section->Characteristics & IMAGE_SCN_CNT_CODE) != 0) {
		if ((output->Characteristics & IMAGE_SCN_MEM_EXECUTE) == 0) {
			return false;
		}
		image->code++;
	}

	String data = lb_pe_bytes(image, rva, output);
	if ((section->Characteristics & IMAGE_SCN_CNT_UNINITIALIZED_DATA) != 0) {
		// Only the part backed by file bytes needs an explicit zero check.
		isize count = gb_min(size, data.len);
		for (isize i = 0; i < count; i++) {
			if (data[i] != 0) {
				return false;
			}
		}
		return true;
	}
	if (data.text == nullptr || size > data.len) {
		return false;
	}

	// Compare the unchanged spans literally and resolve each fixup in between.
	auto *raw    = obj.data.text + section->PointerToRawData;
	auto *relocs = cast(IMAGE_RELOCATION *)(obj.data.text + section->PointerToRelocations);
	isize offset = 0;
	for (isize i = 0; i < section->NumberOfRelocations; i++) {
		auto &rel = relocs[i];
		isize pos   = rel.VirtualAddress;
		isize width = rel.Type == IMAGE_REL_AMD64_ADDR64 ? 8 : 4;
		if (pos < offset || pos+width > size) {
			return false;
		}
		if (gb_memcompare(raw+offset, data.text+offset, pos-offset) != 0) {
			return false;
		}

		auto *symbol = lb_overlay_target(obj, rel.SymbolTableIndex);
		if (symbol == nullptr) {
			return false;
		}

		u64 addend = 0;
		u64 linked = 0;
		gb_memcopy(&addend, raw+pos, width);
		gb_memcopy(&linked, data.text+pos, width);

		u32 site = rva+rel.VirtualAddress;
		if (!lb_pe_relocation(input, symbol, rel.Type, site, linked-addend)) {
			String name = lb_overlay_symbol(symbol, obj.strings);
			gb_printf_err("Linked relocation mismatch at RVA %08x (type %u, '%.*s')\n", site, rel.Type, LIT(name));
			return false;
		}
		offset = pos+width;
	}

	image->relocations += section->NumberOfRelocations;
	return gb_memcompare(raw+offset, data.text+offset, size-offset) == 0;
}

// Exception records are sorted by RVA. Include an entry which starts before
// the section but overlaps it, so a missing boundary cannot look like a leaf.
gb_internal isize lb_pe_first_unwind(lbPEImage *image, u32 rva) {
	isize lo = 0;
	isize hi = image->unwind.count;
	while (lo < hi) {
		isize mid = lo + (hi-lo)/2;
		if (image->unwind[mid].EndAddress <= rva) {
			lo = mid+1;
		} else {
			hi = mid;
		}
	}
	return lo;
}

struct lbPEUnwindRange {
	isize first;
	isize count;
};

gb_internal lbPEUnwindRange lb_pe_unwind_range(lbPEImage *image, u32 rva, u32 size) {
	isize first = lb_pe_first_unwind(image, rva);
	isize end = first;
	while (end < image->unwind.count && image->unwind[end].BeginAddress < rva+size) {
		end++;
	}
	return {first, end-first};
}

gb_internal String lb_pe_unwind_info(lbPEImage *image, u32 rva) {
	// Only plain AMD64 version 1 records have a known extent here.
	// Reject handlers and chained unwind data until we can verify them.
	String info = lb_pe_bytes(image, rva);
	if ((rva & 3) != 0 || info.len < 4 || info[0] != 1) {
		return {};
	}

	isize code_count = info[2];
	isize size = 4 + 2*code_count;
	if (size > info.len) {
		return {};
	}
	return make_string(info.text, size);
}

struct lbPELocation {
	isize section;
	u32   offset;
};

gb_internal bool lb_pe_pdata_location(lbOverlayObject const &obj, IMAGE_SECTION_HEADER *pdata, isize index, lbPELocation *loc) {
	auto *relocs = cast(IMAGE_RELOCATION *)(obj.data.text + pdata->PointerToRelocations);
	auto &rel = relocs[index];
	if (rel.Type != IMAGE_REL_AMD64_ADDR32NB) {
		return false;
	}
	if (rel.VirtualAddress != index*gb_size_of(u32)) {
		return false;
	}


	auto *symbol = lb_overlay_target(obj, rel.SymbolTableIndex);
	if (symbol == nullptr || symbol->SectionNumber <= 0) {
		return false;
	}

	u32 addend;
	gb_memcopy(&addend, obj.data.text + pdata->PointerToRawData + rel.VirtualAddress, gb_size_of(addend));
	if (symbol->Value > U32_MAX-addend) {
		return false;
	}

	loc->section = symbol->SectionNumber-1;
	loc->offset  = symbol->Value+addend;
	return true;
}

gb_internal bool lb_pe_verify_xdata(lbOverlayObject const &obj, lbPELocation loc, String info) {
	auto *section = obj.sections+loc.section;
	if (!lb_overlay_section_valid(obj, section) || section->NumberOfRelocations != 0) {
		return false;
	}
	if ((section->Characteristics & IMAGE_SCN_CNT_INITIALIZED_DATA) == 0) {
		return false;
	}
	if (info.len == 0 || loc.offset+info.len > section->SizeOfRawData) {
		return false;
	}

	auto *raw = obj.data.text + section->PointerToRawData;
	return gb_memcompare(raw+loc.offset, info.text, info.len) == 0;
}

gb_internal bool lb_pe_verify_pdata(lbPEObject *input, IMAGE_SECTION_HEADER *pdata) {
	auto &obj = input->obj;
	auto *image = input->image;
	if (!lb_overlay_section_valid(obj, pdata)) {
		return false;
	}

	// LLVM emits one image-relative fixup for each field of RUNTIME_FUNCTION.
	if (pdata->SizeOfRawData % gb_size_of(lbPEUnwind) != 0) {
		return false;
	}
	if (pdata->NumberOfRelocations*gb_size_of(u32) != pdata->SizeOfRawData) {
		return false;
	}

	for (isize i = 0; i < pdata->NumberOfRelocations; i += 3) {
		lbPELocation begin, end, xdata;
		if (!lb_pe_pdata_location(obj, pdata, i+0, &begin) ||
		    !lb_pe_pdata_location(obj, pdata, i+1, &end) ||
		    !lb_pe_pdata_location(obj, pdata, i+2, &xdata)) {
			return false;
		}

		u32 rva = input->rvas[begin.section];
		if (rva == 0) {
			continue; // Discarded COMDAT
		}
		if (begin.section != end.section || begin.offset >= end.offset) {
			return false;
		}
		if (end.offset > obj.sections[begin.section].SizeOfRawData) {
			return false;
		}

		isize index = lb_pe_first_unwind(image, rva+begin.offset);
		if (index == image->unwind.count || image->checked[index]) {
			return false;
		}

		auto &entry = image->unwind[index];
		if (entry.BeginAddress != rva+begin.offset || entry.EndAddress != rva+end.offset) {
			return false;
		}
		String info = lb_pe_unwind_info(image, entry.UnwindData);
		if (!lb_pe_verify_xdata(obj, xdata, info)) {
			return false;
		}

		image->checked[index] = true;
		image->records++;
	}
	return true;
}

gb_internal bool lb_pe_locate_sections(lbPEObject *input, String file) {
	auto &obj    = input->obj;
	auto *image  = input->image;
	auto *locals = string_map_get(&image->locals, file);

	for (isize i = 0; i < obj.header->NumberOfSymbols; /**/) {
		auto *sym = obj.symbols+i;
		i += 1+sym->NumberOfAuxSymbols;
		if (sym->SectionNumber <= 0 || sym->NumberOfAuxSymbols != 0) {
			continue;
		}

		String name = lb_overlay_symbol(sym, obj.strings);
		u32 rva = 0;
		if (sym->StorageClass == IMAGE_SYM_CLASS_EXTERNAL) {
			auto *addr = string_map_get(&image->publics, name);
			if (addr == nullptr || addr->file != file) {
				continue;
			}
			rva = addr->rva;
			if (ISFCN(sym->Type) && sym->Value == 0) {
				addr->size = obj.sections[sym->SectionNumber-1].SizeOfRawData;
			}
		} else if (sym->StorageClass == IMAGE_SYM_CLASS_STATIC && locals != nullptr) {
			auto *addr = string_map_get(locals, name);
			if (addr == nullptr) {
				continue;
			}
			rva = *addr;
		} else {
			continue;
		}

		if (!lb_pe_bind(input, sym, rva)) {
			return false;
		}
	}
	return true;
}

gb_internal bool lb_pe_needs_address(IMAGE_SECTION_HEADER const *section) {
	u32 flags = section->Characteristics;
	if ((flags & (IMAGE_SCN_LNK_COMDAT | IMAGE_SCN_MEM_DISCARDABLE | IMAGE_SCN_LNK_REMOVE)) != 0) {
		return false;
	}
	if ((flags & IMAGE_SCN_MEM_READ) == 0) {
		return false;
	}
	return section->NumberOfRelocations != 0 || ((flags & IMAGE_SCN_CNT_CODE) != 0 && section->SizeOfRawData != 0);
}

gb_internal bool lb_pe_verify_object(lbPEImage *image, String path) {
	TEMPORARY_ALLOCATOR_GUARD();
	lbPEObject input = {};
	auto &obj = input.obj;
	if (!lb_overlay_open(&obj, cache_read_file(path), lbOverlay_Linked)) {
		return false;
	}

	input.image = image;
	input.rvas  = slice_make<u32>(temporary_allocator(), obj.header->NumberOfSections);
	input.pending.allocator = temporary_allocator();

	// Start with the map, then follow relocations to unnamed sections.
	if (!lb_pe_locate_sections(&input, remove_directory_from_path(path))) {
		return false;
	}
	while (input.pending.count != 0) {
		isize index = array_pop(&input.pending);
		if (!lb_pe_verify_section(&input, index)) {
			gb_printf_err("Linked section mismatch in %.8s (%td, RVA %08x)\n",
			              obj.sections[index].Name, index+1, input.rvas[index]);
			return false;
		}
	}

	for_array(i, input.rvas) {
		auto *section = obj.sections+i;
		if (gb_memcompare(section->Name, ".pdata\0", 8) == 0) {
			if (!lb_pe_verify_pdata(&input, section)) {
				gb_printf_err("Linked unwind mismatch in section %td\n", i+1);
				return false;
			}
		} else if (input.rvas[i] == 0 && lb_pe_needs_address(section)) {
			gb_printf_err("Unresolved input section %.8s (%td)\n", section->Name, i+1);
			return false;
		}
	}

	// After all .pdata sections, every linked entry covering code in this
	// object must have matched an input record and fit inside that section.
	for_array(i, input.rvas) {
		auto &section = obj.sections[i];
		u32 rva  = input.rvas[i];
		u32 size = section.SizeOfRawData;
		if (rva == 0 || size == 0 || (section.Characteristics & IMAGE_SCN_CNT_CODE) == 0) {
			continue;
		}

		auto range = lb_pe_unwind_range(image, rva, size);
		for (isize j = range.first; j < range.first+range.count; j++) {
			auto &entry = image->unwind[j];
			if (!image->checked[j] || entry.BeginAddress < rva || entry.EndAddress > rva+size) {
				return false;
			}
		}
	}
	return true;
}

// A stale baseline and its linked image could agree on the wrong unwind
// program. Compare coverage and unwind codes against the fresh link as well.
gb_internal bool lb_pe_same_unwind(lbPEImage *reference, lbPEAddress *before, lbPEImage *patched, lbPEAddress *after) {
	if (before->size == 0 || before->size != after->size) {
		return false;
	}

	auto original = lb_pe_unwind_range(reference, before->rva, before->size);
	auto overlay  = lb_pe_unwind_range(patched,   after->rva,  after->size);
	if (original.count != overlay.count) {
		return false;
	}

	for (isize i = 0; i < original.count; i++) {
		auto &a = reference->unwind[original.first+i];
		auto &b = patched->unwind[overlay.first+i];
		if (a.BeginAddress-before->rva != b.BeginAddress-after->rva) {
			return false;
		}
		if (a.EndAddress-before->rva != b.EndAddress-after->rva) {
			return false;
		}
		if (lb_pe_unwind_info(reference, a.UnwindData) != lb_pe_unwind_info(patched, b.UnwindData)) {
			return false;
		}
	}
	return true;
}
