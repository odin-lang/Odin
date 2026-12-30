// AMD64 COFF objects. All views borrow the input bytes.
gb_internal String lb_coff_string(String table, u32 offset) {
	if (offset >= table.len) {
		return {};
	}
	auto *name = table.text+offset;
	auto *end = cast(u8 *)gb_memchr(name, 0, table.len-offset);
	return end != nullptr ? make_string(name, end-name) : String{};
}

gb_internal String lb_coff_symbol(IMAGE_SYMBOL const *sym, String strings) {
	if (sym->N.Name.Short != 0) {
		auto *name = sym->N.ShortName;
		return make_string(name, gb_strnlen(cast(char const *)name, IMAGE_SIZEOF_SHORT_NAME));
	}
	u32 offset = sym->N.Name.Long;
	return offset >= 4 ? lb_coff_string(strings, offset) : String{};
}

struct lbCOFFObject {
	String                    data;
	String                    strings;
	isize                     data_start;
	IMAGE_FILE_HEADER *       header;
	IMAGE_SECTION_HEADER *    sections;
	IMAGE_SYMBOL *            symbols;
	Slice<bool>               primary; // Valid relocation targets, excluding auxiliary records

	// Only needed when comparing definitions from two objects.
	Slice<u32>                limits; // Symbol index -> exclusive bound of a packed constant
	StringMap<IMAGE_SYMBOL *> shared; // Public data name -> definition
};

// CodeView and export lookup only walk the symbols.
// Relocations also need an index that distinguishes primary symbols from auxiliary records.
gb_internal bool lb_coff_open(lbCOFFObject *obj, String data, bool index_symbols = true) {
	if (data.len < IMAGE_SIZEOF_FILE_HEADER) {
		return false;
	}

	auto *header = cast(IMAGE_FILE_HEADER *)data.text;
	if (header->Machine != IMAGE_FILE_MACHINE_AMD64 || header->SizeOfOptionalHeader != 0) {
		return false;
	}

	isize start = IMAGE_SIZEOF_FILE_HEADER + header->NumberOfSections*IMAGE_SIZEOF_SECTION_HEADER;
	isize table = header->PointerToSymbolTable;
	if (table < start || table > data.len) {
		return false;
	}

	if (header->NumberOfSymbols > (data.len-table)/IMAGE_SIZEOF_SYMBOL) {
		return false;
	}

	obj->data_start = start;
	obj->data       = data;
	obj->header     = header;
	obj->sections   = cast(IMAGE_SECTION_HEADER *)(header+1);
	obj->symbols    = cast(IMAGE_SYMBOL *)(data.text+table);
	obj->strings    = substring(data, table+cast(isize)header->NumberOfSymbols*IMAGE_SIZEOF_SYMBOL, data.len);
	if (index_symbols) {
		obj->primary = slice_make<bool>(temporary_allocator(), header->NumberOfSymbols);
	}
	return true;
}

gb_internal IMAGE_SYMBOL *lb_coff_next_symbol(lbCOFFObject *obj, isize *index) {
	auto *sym = obj->symbols+*index;
	isize next = *index+1+sym->NumberOfAuxSymbols;
	if (next > obj->header->NumberOfSymbols || sym->SectionNumber > obj->header->NumberOfSections) {
		return nullptr;
	}

	if (obj->primary.count != 0) {
		obj->primary[*index] = true;
	}

	*index = next;
	return sym;
}

gb_internal IMAGE_SYMBOL *lb_coff_target(lbCOFFObject const &obj, DWORD index) {
	if (index >= cast(u32)obj.primary.count || !obj.primary[index]) {
		return nullptr;
	}
	return &obj.symbols[index];
}

gb_internal bool lb_coff_range_valid(lbCOFFObject const &obj, u32 offset, u32 size) {
	if (size != 0 && offset < cast(u32)obj.data_start) {
		return false;
	}
	return cast(u64)offset + size <= obj.header->PointerToSymbolTable;
}

gb_internal bool lb_coff_section_valid(lbCOFFObject const &obj, IMAGE_SECTION_HEADER const *s) {
	if ((s->Characteristics & IMAGE_SCN_CNT_UNINITIALIZED_DATA) != 0) {
		return s->PointerToRawData == 0 && s->NumberOfRelocations == 0;
	}
	if ((s->Characteristics & IMAGE_SCN_LNK_NRELOC_OVFL) != 0) {
		return false;
	}
	return lb_coff_range_valid(obj, s->PointerToRawData, s->SizeOfRawData) &&
	       lb_coff_range_valid(obj, s->PointerToRelocations, s->NumberOfRelocations*gb_size_of(IMAGE_RELOCATION));
}

// Call only after validating the section's file ranges.
gb_internal Slice<IMAGE_RELOCATION> lb_coff_relocations(lbCOFFObject const &obj, IMAGE_SECTION_HEADER const *section) {
	auto *data = obj.data.text+section->PointerToRelocations;
	return {
		cast(IMAGE_RELOCATION *)data,
		section->NumberOfRelocations
	};
}

gb_internal IMAGE_SECTION_HEADER *lb_coff_section(lbCOFFObject const &obj, IMAGE_SYMBOL const *symbol) {
	if (symbol->SectionNumber <= 0) {
		return nullptr;
	}

	auto *s = &obj.sections[symbol->SectionNumber-1];
	return lb_coff_section_valid(obj, s) ? s : nullptr;
}

gb_internal IMAGE_SYMBOL *lb_coff_alias(lbCOFFObject const &obj, IMAGE_SYMBOL *sym) {
	if (sym->NumberOfAuxSymbols != 1 || sym->SectionNumber != 0) {
		return nullptr;
	}

	auto *aux = cast(IMAGE_AUX_SYMBOL *)(sym+1);
	if (aux->Sym.Misc.TotalSize != IMAGE_WEAK_EXTERN_SEARCH_ALIAS) {
		return nullptr;
	}

	auto *target = lb_coff_target(obj, aux->Sym.TagIndex);
	return target != nullptr && target->StorageClass == IMAGE_SYM_CLASS_EXTERNAL ? target : nullptr;
}

gb_internal bool lb_coff_shared_symbol(lbCOFFObject const &obj, IMAGE_SYMBOL const *sym) {
	if (sym->StorageClass == IMAGE_SYM_CLASS_WEAK_EXTERNAL) {
		return true;
	}

	if (sym->StorageClass != IMAGE_SYM_CLASS_EXTERNAL || sym->SectionNumber <= 0) {
		return false;
	}

	// COMDAT definitions are selected independently by the linker.
	return (obj.sections[sym->SectionNumber-1].Characteristics & IMAGE_SCN_LNK_COMDAT) == 0;
}

gb_internal isize lb_coff_relocation_width(IMAGE_RELOCATION const &rel, isize size) {
	u16 type = rel.Type;
	if (type < IMAGE_REL_AMD64_ADDR64 || type > IMAGE_REL_AMD64_SECREL) {
		return 0;
	}

	isize width = 4;
	if (type == IMAGE_REL_AMD64_ADDR64) {
		width = 8;
	} else if (type == IMAGE_REL_AMD64_SECTION) {
		width = 2;
	}
	return cast(u64)rel.VirtualAddress + width <= cast(u64)size ? width : 0;
}

struct lbCOFFFixup {
	IMAGE_SYMBOL *symbol;
	isize         width;
	u64           addend;
};

gb_internal bool lb_coff_fixup(lbCOFFObject const &obj, IMAGE_SECTION_HEADER const *section, IMAGE_RELOCATION const &rel, lbCOFFFixup *fixup) {
	fixup->symbol = lb_coff_target(obj, rel.SymbolTableIndex);
	fixup->width = lb_coff_relocation_width(rel, section->SizeOfRawData);
	if (fixup->symbol == nullptr || fixup->width == 0) {
		return false;
	}
	fixup->addend = 0;
	gb_memcopy(&fixup->addend, obj.data.text+section->PointerToRawData+rel.VirtualAddress, fixup->width);
	return true;
}

// Return exactly the relocations contained in the range. A fixup crossing
// either boundary, or a non-contiguous run, cannot be compared independently.
gb_internal bool lb_coff_relocations_in_range(lbCOFFObject const &obj, IMAGE_SECTION_HEADER *section, isize begin, isize size, Slice<IMAGE_RELOCATION> *out) {
	for (auto &r : lb_coff_relocations(obj, section)) {
		isize width = lb_coff_relocation_width(r, section->SizeOfRawData);
		if (width == 0) {
			return false;
		}

		isize end = r.VirtualAddress + width;
		if (end <= begin || r.VirtualAddress >= begin+size) {
			continue;
		}

		if (r.VirtualAddress < begin || end > begin+size) {
			return false;
		}

		if (out->count == 0) {
			out->data = &r;
		} else if (out->data+out->count != &r) {
			return false;
		}
		out->count++;
	}
	return true;
}
