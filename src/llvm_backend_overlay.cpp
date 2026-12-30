// Compare procedure text including padding, relocation addends and symbolic targets.
// Offsets within the section and symbol table indices are local to a particular build.
#if defined(GB_SYSTEM_WINDOWS)
gb_internal String lb_overlay_symbol(IMAGE_SYMBOL const *sym, String strings) {
	if (sym->N.Name.Short != 0) {
		isize len = 0;
		while (len < 8 && sym->N.ShortName[len] != 0) {
			len++;
		}
		return make_string(sym->N.ShortName, len);
	}
	isize offset = sym->N.Name.Long;
	if (offset < 4 || offset >= strings.len) {
		return {};
	}
	u8 *name = strings.text+offset;
	auto *end = cast(u8 *)gb_memchr(name, 0, strings.len-offset);
	return end != nullptr ? make_string(name, end-name) : String{};
}

gb_internal GB_COMPARE_PROC(lb_overlay_symbol_cmp) {
	auto *x = *cast(IMAGE_SYMBOL **)a;
	auto *y = *cast(IMAGE_SYMBOL **)b;
	if (x->SectionNumber != y->SectionNumber) {
		return x->SectionNumber - y->SectionNumber;
	}
	return u64_cmp(x->Value, y->Value);
}

struct lbOverlayObject {
	String                    data;
	String                    strings;
	IMAGE_FILE_HEADER *       header;
	IMAGE_SECTION_HEADER *    sections;
	IMAGE_SYMBOL *            symbols;
	Array<IMAGE_SYMBOL *>     functions; // Procedure boundaries for machine fingerprints
	Slice<u32>                limits;    // Exclusive upper bound for a packed constant, indexed by symbol
	Slice<bool>               primary;   // Valid relocation targets, excluding auxiliary records
	StringMap<IMAGE_SYMBOL *> shared;    // Public data name -> baseline or full definition
};

// Sorted COFF symbols bound each definition by its next neighbour.
// Aliases have no unambiguous extent, so give every symbol at that address zero bytes.
gb_internal u32 lb_overlay_symbol_end(Array<IMAGE_SYMBOL *> const &symbols, isize i, IMAGE_SECTION_HEADER const *section) {
	auto *sym = symbols[i];
	if (i > 0 && symbols[i-1]->SectionNumber == sym->SectionNumber && symbols[i-1]->Value == sym->Value) {
		return sym->Value;
	}
	if (i+1 < symbols.count && symbols[i+1]->SectionNumber == sym->SectionNumber) {
		return symbols[i+1]->Value;
	}
	return section->SizeOfRawData;
}

gb_internal bool lb_overlay_is_rdata(IMAGE_SECTION_HEADER const *section) {
	return gb_memcompare(section->Name, ".rdata\0", IMAGE_SIZEOF_SHORT_NAME) == 0;
}

struct lbOverlayPair {
	IMAGE_SECTION_HEADER *baseline;
	IMAGE_SECTION_HEADER *full;
	IMAGE_SECTION_HEADER *patch;
	lbOverlaySymbolKind kind;
	bool helper;
};

gb_internal bool lb_overlay_section_valid(lbOverlayObject const &obj, IMAGE_SECTION_HEADER const *s) {
	isize start = IMAGE_SIZEOF_FILE_HEADER + obj.header->NumberOfSections*IMAGE_SIZEOF_SECTION_HEADER;
	isize table = obj.header->PointerToSymbolTable;
	if ((s->Characteristics & IMAGE_SCN_CNT_UNINITIALIZED_DATA) != 0) {
		return s->PointerToRawData == 0 && s->NumberOfRelocations == 0;
	}
	return (s->SizeOfRawData == 0 || s->PointerToRawData >= start) &&
	       (s->NumberOfRelocations == 0 || s->PointerToRelocations >= start) &&
	       (s->Characteristics & IMAGE_SCN_LNK_NRELOC_OVFL) == 0 &&
	       cast(isize)s->PointerToRawData + s->SizeOfRawData <= table &&
	       cast(isize)s->PointerToRelocations + s->NumberOfRelocations*gb_size_of(IMAGE_RELOCATION) <= table;
}

gb_internal IMAGE_SECTION_HEADER *lb_overlay_section(lbOverlayObject const &obj, IMAGE_SYMBOL const *symbol) {
	if (symbol->SectionNumber <= 0) {
		return nullptr;
	}
	auto *s = &obj.sections[symbol->SectionNumber-1];
	return lb_overlay_section_valid(obj, s) ? s : nullptr;
}

enum lbOverlayInput {
	lbOverlay_Observe,
	lbOverlay_Baseline,
	lbOverlay_Full,
	lbOverlay_Patch,
	lbOverlay_Linked,
};

gb_internal bool lb_overlay_shared_symbol(lbOverlayObject const &obj, IMAGE_SYMBOL const *sym) {
	if (sym->StorageClass == IMAGE_SYM_CLASS_WEAK_EXTERNAL) {
		return true;
	}
	if (sym->StorageClass != IMAGE_SYM_CLASS_EXTERNAL || sym->SectionNumber <= 0) {
		return false;
	}

	// The patch emits its own COMDAT constants.
	return (obj.sections[sym->SectionNumber-1].Characteristics & IMAGE_SCN_LNK_COMDAT) == 0;
}

gb_internal bool lb_overlay_open(lbOverlayObject *obj, String data, lbOverlayInput input = lbOverlay_Observe, StringMap<lbOverlayPair> *pairs = nullptr) {
	auto *header = lb_coff_header(data);
	if (header == nullptr) {
		return false;
	}
	isize table = header->PointerToSymbolTable;

	obj->data     = data;
	obj->header   = header;
	obj->sections = cast(IMAGE_SECTION_HEADER *)(header+1);
	obj->symbols  = cast(IMAGE_SYMBOL *)(data.text+table);
	obj->strings  = substring(data, table+header->NumberOfSymbols*IMAGE_SIZEOF_SYMBOL, data.len);
	obj->functions.allocator = temporary_allocator();

	obj->primary = slice_make<bool>(temporary_allocator(), header->NumberOfSymbols);

	Array<IMAGE_SYMBOL *> constants = {};
	constants.allocator = temporary_allocator();

	bool check_shared = input == lbOverlay_Full || input == lbOverlay_Baseline;
	bool check_constants = check_shared || input == lbOverlay_Patch;

	for (isize i = 0; i < header->NumberOfSymbols; /**/) {
		auto *sym = obj->symbols+i;
		obj->primary[i] = true;

		i += 1+sym->NumberOfAuxSymbols;
		if (i > header->NumberOfSymbols || sym->SectionNumber > header->NumberOfSections) {
			return false;
		}

		if (input == lbOverlay_Linked) {
			continue;
		}
		if (sym->SectionNumber <= 0 || !ISFCN(sym->Type)) {
			if (check_constants && sym->SectionNumber > 0 && sym->NumberOfAuxSymbols == 0 &&
			    lb_overlay_is_rdata(&obj->sections[sym->SectionNumber-1])) {
				array_add(&constants, sym);
			}
			if (!check_shared || !lb_overlay_shared_symbol(*obj, sym)) {
				continue;
			}

			String name = lb_overlay_symbol(sym, obj->strings);
			if (name.len == 0 || string_map_get(&obj->shared, name) != nullptr) {
				return false;
			}
			string_map_set(&obj->shared, name, sym);
			continue;
		}

		// The machine fingerprint needs the exact span of each function.
		if (input == lbOverlay_Observe) {
			array_add(&obj->functions, sym);
			continue;
		}

		auto *pair = string_map_get(pairs, lb_overlay_symbol(sym, obj->strings));
		if (pair == nullptr) {
			if ((input == lbOverlay_Baseline || input == lbOverlay_Patch) && sym->StorageClass == IMAGE_SYM_CLASS_EXTERNAL) {
				return false; // Neither input may introduce an unaccounted definition.
			}
			continue;
		}

		auto &section = input == lbOverlay_Baseline ? pair->baseline :
		                input == lbOverlay_Patch    ? pair->patch : pair->full;

		auto *code = lb_overlay_section(*obj, sym);
		u32 const flags = IMAGE_SCN_LNK_COMDAT | IMAGE_SCN_CNT_CODE;
		if (code == nullptr || (code->Characteristics & flags) != flags || section != nullptr || sym->Value != 0) {
			return false;
		}
		section = code;
	}

	if (constants.count != 0) {
		obj->limits = slice_make<u32>(temporary_allocator(), header->NumberOfSymbols);
		array_sort(constants, lb_overlay_symbol_cmp);
		for_array(i, constants) {
			auto *sym = constants[i];
			auto *section = &obj->sections[sym->SectionNumber-1];
			obj->limits[sym-obj->symbols] = gb_min(section->SizeOfRawData, lb_overlay_symbol_end(constants, i, section));
		}
	}
	return true;
}

gb_internal IMAGE_SYMBOL *lb_overlay_target(lbOverlayObject const &obj, DWORD index) {
	if (index >= obj.primary.count || !obj.primary[index]) {
		return nullptr;
	}
	return &obj.symbols[index];
}

gb_internal bool lb_overlay_coff(lbOverlayModule *module, String object) {
	lbOverlayObject obj = {};
	if (!lb_overlay_open(&obj, object)) {
		return false;
	}

	auto &functions = obj.functions;
	array_sort(functions, lb_overlay_symbol_cmp);

	StringMap<lbOverlayProcedure *> names = {};
	string_map_init(&names, module->procedures.count);
	defer (string_map_destroy(&names));
	for (auto &entry : module->procedures) {
		string_map_set(&names, entry.value.symbol, &entry.value);
	}

	isize r = 0;
	for_array(i, functions) {
		IMAGE_SYMBOL *sym = functions[i];
		IMAGE_SECTION_HEADER *s = &obj.sections[sym->SectionNumber-1];
		if (i == 0 || functions[i-1]->SectionNumber != sym->SectionNumber) {
			r = 0;
		}
		if ((s->Characteristics & IMAGE_SCN_CNT_CODE) == 0 || (s->Characteristics & IMAGE_SCN_LNK_NRELOC_OVFL) != 0) {
			continue;
		}
		if ((s->Characteristics & IMAGE_SCN_LNK_COMDAT) == 0) {
			// An external initializer thunk cannot be selected or checked
			// independently. Keep this module on whole-object reuse.
			if (build_context.procedure_overlays && sym->StorageClass == IMAGE_SYM_CLASS_EXTERNAL) {
				return false;
			}
			if (module->link != nullptr || build_context.procedure_overlays) {
				continue;
			}
		}

		isize begin = sym->Value;
		isize end = lb_overlay_symbol_end(functions, i, s);
		if (begin == end) {
			continue;
		}

		auto **found = string_map_get(&names, lb_overlay_symbol(sym, obj.strings));
		if (found == nullptr) {
			continue;
		}
		lbOverlayProcedure *p = *found;
		if (build_context.procedure_overlays) {
			if (p->defined || sym->Value != 0 || sym->StorageClass != IMAGE_SYM_CLASS_EXTERNAL) {
				return false;
			}
			p->defined = true;
		}
		if (p->machine != 0) {
			p->machine = U64_MAX;
			continue;
		}
		if (begin > end || end > s->SizeOfRawData || s->PointerToRawData == 0 || !lb_overlay_section_valid(obj, s)) {
			return false;
		}

		Fingerprint h = {};
		fp_add(&h, sym->StorageClass);
		fp_bytes(&h, object.text+s->PointerToRawData+begin, end-begin);
		auto *relocs = cast(IMAGE_RELOCATION *)(object.text+s->PointerToRelocations);
		for (; r < s->NumberOfRelocations && relocs[r].VirtualAddress < end; r++) {
			IMAGE_RELOCATION const &rel = relocs[r];
			if (rel.VirtualAddress < begin) {
				continue;
			}
			auto *target = lb_overlay_target(obj, rel.SymbolTableIndex);
			if (target == nullptr) {
				return false;
			}

			// Section-relative references, e.g. jump tables, depend on sibling layout.
			String name = lb_overlay_symbol(target, obj.strings);
			if (name.len == 0 || name[0] == '.') {
				h.hash = 0;
				break;
			}
			fp_add(&h, rel.VirtualAddress-begin);
			fp_add(&h, rel.Type);
			fp_add(&h, target->StorageClass);
			fp_add(&h, name);
		}
		p->machine = h.hash;
	}

	if (build_context.procedure_overlays) {
		for (auto const &entry : module->procedures) {
			if (entry.value.emission != 0 && !entry.value.defined) {
				return false;
			}
		}
	}
	return true;
}

struct lbOverlayMatch {
	IMAGE_SECTION_HEADER *left;
	IMAGE_SECTION_HEADER *right;
	u32                   size;
	u32                   left_offset;
	u32                   right_offset;
};

struct lbOverlayComparison {
	lbOverlayObject const *    left;
	lbOverlayObject const *    right;
	LLVMModuleRef              full;
	Slice<isize>               forward;
	Slice<isize>               reverse;
	Array<lbOverlayMatch>      pending;
	lbOverlayStats *           stats;
	StringMap<IMAGE_SYMBOL *> *patch_statics; // nullptr when comparing the baseline with the full object
};

gb_internal lbOverlayComparison lb_overlay_comparison(lbOverlayObject const &left, lbOverlayObject const &right, LLVMModuleRef full, lbOverlayStats *stats, StringMap<IMAGE_SYMBOL *> *patch_statics = nullptr) {
	lbOverlayComparison c = {};
	auto allocator = temporary_allocator();
	c.left          = &left;
	c.right         = &right;
	c.full          = full;
	c.stats         = stats;
	c.patch_statics = patch_statics;
	c.forward       = slice_make<isize>(allocator, left.header->NumberOfSections + left.header->NumberOfSymbols);
	c.reverse       = slice_make<isize>(allocator, right.header->NumberOfSections + right.header->NumberOfSymbols);
	c.pending.allocator = allocator;
	return c;
}

// Whole sections and individual constants share a worklist. Record both
// directions before following relocations, which can lead back to this pair.
gb_internal bool lb_overlay_enqueue(lbOverlayComparison *c, isize i, isize j, lbOverlayMatch match, bool dependency) {
	auto &forward = c->forward[i];
	auto &reverse = c->reverse[j];
	if (forward != 0 || reverse != 0) {
		return forward == j+1 && reverse == i+1;
	}
	forward = j+1;
	reverse = i+1;
	if (dependency) {
		c->stats->dependencies++;
	}
	array_add(&c->pending, match);
	return true;
}

gb_internal bool lb_overlay_enqueue_section(lbOverlayComparison *c, IMAGE_SECTION_HEADER *a, IMAGE_SECTION_HEADER *b, bool dependency) {
	if (a->SizeOfRawData != b->SizeOfRawData || a->Characteristics != b->Characteristics) {
		return false;
	}
	return lb_overlay_enqueue(c, a-c->left->sections, b-c->right->sections, {a, b, a->SizeOfRawData}, dependency);
}

gb_internal IMAGE_SYMBOL *lb_overlay_alias(lbOverlayObject const &obj, IMAGE_SYMBOL *sym) {
	if (sym->NumberOfAuxSymbols != 1 || sym->SectionNumber != 0) {
		return nullptr;
	}
	auto *aux = cast(IMAGE_AUX_SYMBOL *)(sym+1);
	if (aux->Sym.Misc.TotalSize != IMAGE_WEAK_EXTERN_SEARCH_ALIAS) {
		return nullptr;
	}
	auto *target = lb_overlay_target(obj, aux->Sym.TagIndex);
	return target != nullptr && target->StorageClass == IMAGE_SYM_CLASS_EXTERNAL ? target : nullptr;
}

gb_internal bool lb_overlay_constant_fits(lbOverlayObject const &obj, IMAGE_SYMBOL *sym, u64 size, u32 alignment) {
	// Only primary .rdata definitions have a nonzero limit.
	if (obj.limits.count == 0) {
		return false;
	}
	u32 flags = obj.sections[sym->SectionNumber-1].Characteristics;
	u32 exponent = (flags & IMAGE_SCN_ALIGN_MASK) >> 20;
	if ((flags & ~IMAGE_SCN_ALIGN_MASK) != (IMAGE_SCN_CNT_INITIALIZED_DATA | IMAGE_SCN_MEM_READ) ||
	    exponent == 0 || (1u << (exponent-1)) < alignment || sym->Value%alignment != 0) {
		return false;
	}
	u32 end = obj.limits[sym-obj.symbols];
	return sym->Value < end && size <= end-sym->Value;
}

// Private constants can move within .rdata when the patch omits siblings.
// COFF has no symbol sizes. Use the full definition, excluding any padding.
gb_internal bool lb_overlay_enqueue_constant(lbOverlayComparison *c, LLVMValueRef g, IMAGE_SYMBOL *u, IMAGE_SYMBOL *v) {
	auto layout = LLVMGetModuleDataLayout(c->full);
	auto type = LLVMGlobalGetValueType(g);
	u64 size = LLVMABISizeOfType(layout, type);
	u32 alignment = LLVMGetAlignment(g);
	if (alignment == 0) {
		alignment = LLVMABIAlignmentOfType(layout, type);
	}
	if (size == 0 || !lb_overlay_constant_fits(*c->left, u, size, alignment) || !lb_overlay_constant_fits(*c->right, v, size, alignment)) {
		return false;
	}

	isize i = c->left->header->NumberOfSections + (u-c->left->symbols);
	isize j = c->right->header->NumberOfSections + (v-c->right->symbols);
	auto *a = &c->left->sections[u->SectionNumber-1];
	auto *b = &c->right->sections[v->SectionNumber-1];
	return lb_overlay_enqueue(c, i, j, {a, b, cast(u32)size, u->Value, v->Value}, true);
}

gb_internal bool lb_overlay_dependency(lbOverlayComparison *c, IMAGE_SYMBOL *u, IMAGE_SYMBOL *v) {
	if (u == nullptr || v == nullptr) {
		return false;
	}

	bool patch = c->patch_statics != nullptr;
	String name = lb_overlay_symbol(u, c->left->strings);
	if (name.len == 0 || name != lb_overlay_symbol(v, c->right->strings)) {
		return false;
	}

	// A weak definition in the full module becomes an external declaration
	// in the patch. Check the alias against its baseline definition separately.
	if (u->StorageClass == IMAGE_SYM_CLASS_WEAK_EXTERNAL && patch) {
		return v->StorageClass == IMAGE_SYM_CLASS_EXTERNAL && v->SectionNumber == 0 && v->Value == 0;
	}

	if (u->StorageClass != v->StorageClass) {
		return false;
	}

	if (u->StorageClass == IMAGE_SYM_CLASS_WEAK_EXTERNAL) {
		u = lb_overlay_alias(*c->left, u);
		v = lb_overlay_alias(*c->right, v);
		if (u == nullptr || v == nullptr || lb_overlay_symbol(u, c->left->strings) != lb_overlay_symbol(v, c->right->strings)) {
			return false;
		}
	}

	if (u->StorageClass == IMAGE_SYM_CLASS_EXTERNAL) {
		// Calls and procedure values bind to the independently selected definition.
		// Shared data declared by the patch is supplied by the baseline.
		if (v->SectionNumber == 0) {
			if (patch && u->SectionNumber > 0) {
				return v->Value == 0;
			}
			return u->SectionNumber == 0 && u->Value == 0 && v->Value == 0;
		}
		if (ISFCN(u->Type)) {
			return ISFCN(v->Type) && u->SectionNumber > 0 && v->SectionNumber > 0 && u->Value == v->Value;
		}
	} else if (u->StorageClass != IMAGE_SYM_CLASS_STATIC) {
		return false;
	}

	auto *a = lb_overlay_section(*c->left, u);
	auto *b = lb_overlay_section(*c->right, v);
	if (a == nullptr || b == nullptr || u->Type != v->Type) {
		return false;
	}

	if (u->StorageClass == IMAGE_SYM_CLASS_STATIC && name[0] != '.' && lb_overlay_is_rdata(a) && lb_overlay_is_rdata(b)) {
		LLVMValueRef g = LLVMGetNamedGlobalWithLength(c->full, cast(char const *)name.text, name.len);
		if (g != nullptr && LLVMIsGlobalConstant(g) && LLVMGetLinkage(g) == LLVMInternalLinkage) {
			return lb_overlay_enqueue_constant(c, g, u, v);
		}
	}
	if (u->Value != v->Value || u->Value > a->SizeOfRawData) {
		return false;
	}

	if (patch && (a->Characteristics & IMAGE_SCN_MEM_WRITE) != 0) {
		// Only the exact COMDAT identified by the debug record may share storage.
		auto **symbol = string_map_get(c->patch_statics, name);
		if (symbol == nullptr || *symbol != v) {
			return false;
		}
	}

	if (name == ".rdata" && patch) {
		c->stats->tables++;
	}

	return lb_overlay_enqueue_section(c, a, b, true);
}

// Return exactly the relocations contained in the range. A fixup crossing
// either boundary, or a non-contiguous run, cannot be compared independently.
gb_internal bool lb_overlay_relocations(lbOverlayObject const &obj, IMAGE_SECTION_HEADER *section, isize begin, isize size, Slice<IMAGE_RELOCATION> *out) {
	auto *relocs = cast(IMAGE_RELOCATION *)(obj.data.text+section->PointerToRelocations);
	for (isize i = 0; i < section->NumberOfRelocations; i++) {
		auto &r = relocs[i];
		if (r.Type < IMAGE_REL_AMD64_ADDR64 || r.Type > IMAGE_REL_AMD64_SECREL) {
			return false;
		}
		isize width = r.Type == IMAGE_REL_AMD64_ADDR64 ? 8 : r.Type == IMAGE_REL_AMD64_SECTION ? 2 : 4;
		isize end = r.VirtualAddress + width;
		if (end > section->SizeOfRawData) {
			return false;
		}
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

gb_internal bool lb_overlay_verify_pending(lbOverlayComparison *c) {
	while (c->pending.count != 0) {
		auto match = array_pop(&c->pending);
		if ((match.left->Characteristics & IMAGE_SCN_CNT_UNINITIALIZED_DATA) != 0) {
			continue;
		}

		auto *left  = c->left->data.text+match.left->PointerToRawData+match.left_offset;
		auto *right = c->right->data.text+match.right->PointerToRawData+match.right_offset;
		if (gb_memcompare(left, right, match.size) != 0) {
			return false;
		}

		Slice<IMAGE_RELOCATION> x = {}, y = {};
		if (!lb_overlay_relocations(*c->left,  match.left,  match.left_offset,  match.size, &x) ||
		    !lb_overlay_relocations(*c->right, match.right, match.right_offset, match.size, &y) ||
		    x.count != y.count) {
			return false;
		}
		for_array(i, x) {
			if (x[i].VirtualAddress-match.left_offset != y[i].VirtualAddress-match.right_offset || x[i].Type != y[i].Type) {
				return false;
			}
			auto *u = lb_overlay_target(*c->left, x[i].SymbolTableIndex);
			auto *v = lb_overlay_target(*c->right, y[i].SymbolTableIndex);
			if (!lb_overlay_dependency(c, u, v)) {
				return false;
			}
		}
	}
	return true;
}

gb_internal bool lb_overlay_same_section(lbOverlayComparison *c, IMAGE_SECTION_HEADER *left, IMAGE_SECTION_HEADER *right) {
	return lb_overlay_enqueue_section(c, left, right, false) && lb_overlay_verify_pending(c);
}

gb_internal bool lb_overlay_matches(lbOverlayComparison *c, lbOverlayPair const &pair) {
	if (pair.full == nullptr) {
		return false;
	}
	if (pair.kind.retained) {
		return pair.patch == nullptr;
	}
	if (pair.patch == nullptr || !lb_overlay_same_section(c, pair.full, pair.patch)) {
		return false;
	}
	c->stats->compared++;
	return true;
}

gb_internal String lb_overlay_bytes(LLVMMemoryBufferRef buffer) {
	return make_string(cast(u8 const *)LLVMGetBufferStart(buffer), LLVMGetBufferSize(buffer));
}

gb_internal LLVMMemoryBufferRef lb_overlay_emit(LLVMModuleRef mod, LLVMTargetMachineRef target, u64 *ticks) {
	char *error = nullptr;
	if (LLVMVerifyModule(mod, LLVMReturnStatusAction, &error)) {
		gb_printf_err("Invalid overlay IR: %s\n", error);
		LLVMDisposeMessage(error);
		return nullptr;
	}
	LLVMDisposeMessage(error);
	LLVMMemoryBufferRef buffer = nullptr;
	u64 start = time_stamp_time_now();
	if (LLVMTargetMachineEmitToMemoryBuffer(target, mod, LLVMObjectFile, &error, &buffer)) {
		gb_printf_err("Cannot emit overlay: %s\n", error);
		LLVMDisposeMessage(error);
		return nullptr;
	}
	*ticks = time_stamp_time_now()-start;
	return buffer;
}

gb_internal bool lb_overlay_has_custom_section(LLVMValueRef fn) {
	char const *section = LLVMGetSection(fn);
	return section != nullptr && section[0] != 0;
}

gb_internal isize lb_overlay_select(lbModule *m, StringMap<lbOverlayPair> *pairs) {
	isize selected = 0;
	for (auto const &entry : m->fingerprint->profile->overlay.procedures) {
		auto const &p = entry.value;
		if (p.emission == 0) {
			if (p.decision == lbOverlay_Keep) {
				return -1;
			}
			continue;
		}

		// Keep the map keys null-terminated for LLVM lookups in both clones.
		String name = copy_string(temporary_allocator(), p.symbol);
		LLVMValueRef fn = LLVMGetNamedFunction(m->mod, cast(char const *)name.text);
		if (fn == nullptr || LLVMIsDeclaration(fn) || lb_overlay_has_custom_section(fn)) {
			return -1;
		}

		LLVMLinkage linkage = LLVMGetLinkage(fn);
		bool weak = p.owner != 0 && linkage == LLVMWeakODRLinkage && LLVMGetComdat(fn) != nullptr;
		if (!weak && (linkage != LLVMExternalLinkage || LLVMGetComdat(fn) != nullptr)) {
			return -1;
		}

		lbOverlayPair pair = {};
		pair.kind = {p.decision == lbOverlay_Keep, weak};
		if (!pair.kind.retained) {
			selected++;
		}
		string_map_set(pairs, name, pair);
	}
	return selected;
}

gb_internal String lb_overlay_value_name(LLVMValueRef value) {
	size_t len = 0;
	char const *text = LLVMGetValueName2(value, &len);
	return make_string(cast(u8 const *)text, cast(isize)len);
}

gb_internal bool lb_overlay_initializer_inputs(Fingerprint *h, LLVMValueRef value, PtrSet<LLVMValueRef> *visited) {
	if (LLVMIsAGlobalVariable(value) != nullptr) {
		if (ptr_set_exists(visited, value)) {
			return true;
		}
		ptr_set_add(visited, value);
		LLVMValueRef init = LLVMGetInitializer(value);
		if (init == nullptr || LLVMIsThreadLocal(value) || lb_overlay_has_custom_section(value)) {
			return false;
		}
		fp_add(h, lb_overlay_value_name(value));
		fp_add(h, LLVMGetLinkage(value));
		fp_add(h, LLVMGetAlignment(value));
		fp_add(h, LLVMIsGlobalConstant(value));
		char *text = LLVMPrintValueToString(init);
		fp_add(h, make_string_c(text));
		LLVMDisposeMessage(text);
		return lb_overlay_initializer_inputs(h, init, visited);
	}

	if (LLVMIsNull(value) || LLVMIsAConstantInt(value) != nullptr ||
	    LLVMIsAConstantFP(value) != nullptr || LLVMIsAConstantDataArray(value) != nullptr) {
		return true;
	}
	if (LLVMIsAConstantStruct(value) == nullptr && LLVMIsAConstantArray(value) == nullptr && LLVMIsAConstantExpr(value) == nullptr) {
		return false;
	}
	for (int i = 0; i < LLVMGetNumOperands(value); i++) {
		if (!lb_overlay_initializer_inputs(h, LLVMGetOperand(value, i), visited)) {
			return false;
		}
	}
	return true;
}

// Only the baseline supplies shared data. Compare the storage introduced by
// each body, including removals and the contents of referenced constants.
gb_internal u64 lb_overlay_storage(lbModule *m, LLVMValueRef last) {
	Fingerprint h = {};
	PtrSet<LLVMValueRef> visited = {};
	defer (ptr_set_destroy(&visited));
	LLVMValueRef first = last != nullptr ? LLVMGetNextGlobal(last) : LLVMGetFirstGlobal(m->mod);
	for (LLVMValueRef g = first; g != nullptr; g = LLVMGetNextGlobal(g)) {
		if (LLVMIsDeclaration(g)) {
			continue;
		}
		LLVMLinkage linkage = LLVMGetLinkage(g);
		if (LLVMIsGlobalConstant(g) && (linkage == LLVMPrivateLinkage || linkage == LLVMInternalLinkage)) {
			continue;
		}
		if (!lb_overlay_initializer_inputs(&h, g, &visited)) {
			return U64_MAX;
		}
		fp_add(&h, LLVMABISizeOfType(LLVMGetModuleDataLayout(m->mod), LLVMGlobalGetValueType(g)));
	}
	return h.hash;
}

gb_internal void lb_overlay_record_storage(lbModule *m, lbProcedure *p, LLVMValueRef last) {
	auto *owner = m->overlay_source != nullptr ? m->overlay_source : m;
	auto &plan = owner->fingerprint->profile->overlay;
	u64 storage = lb_overlay_storage(m, last);
	if (auto *record = lb_overlay_lookup(&plan, lb_procedure_id(m, p->entity, p->name))) {
		record->storage = storage;
	} else if (storage != 0) {
		plan.blocked = true;
	}
}

// An unplanned helper absent from the patch must match the baseline
// recursively before the verification link can retain it.
gb_internal bool lb_overlay_collect_definitions(lbModule *m, StringMap<lbOverlayPair> *pairs) {
	for (LLVMValueRef fn = LLVMGetFirstFunction(m->mod); fn != nullptr; fn = LLVMGetNextFunction(fn)) {
		LLVMLinkage linkage = LLVMGetLinkage(fn);
		bool weak = linkage == LLVMWeakODRLinkage && LLVMGetComdat(fn) != nullptr;
		if (LLVMIsDeclaration(fn) || (linkage != LLVMExternalLinkage && !weak)) {
			continue;
		}

		String name = lb_overlay_value_name(fn);
		if (string_map_get(pairs, name) != nullptr) {
			continue;
		}

		if ((!weak && LLVMGetComdat(fn) != nullptr) || lb_overlay_has_custom_section(fn)) {
			return false;
		}

		lbOverlayPair pair = {};
		pair.kind.weak = weak;
		pair.helper = true;
		string_map_set(pairs, copy_string(temporary_allocator(), name), pair);
	}
	return true;
}

gb_internal void lb_overlay_declare(LLVMValueRef value) {
	LLVMSetComdat(value, nullptr);
	LLVMSetLinkage(value, LLVMAvailableExternallyLinkage);
}

// LLVM emits a procedure's local static debug record only with its definition.
gb_internal bool lb_overlay_debug_static(LLVMValueRef g, PtrSet<LLVMMetadataRef> *scopes) {
	LLVMComdatRef comdat = LLVMGetComdat(g);
	if (comdat == nullptr || LLVMGetComdatSelectionKind(comdat) != LLVMAnyComdatSelectionKind) {
		return false;
	}

	size_t count = 0;
	auto *metadata = LLVMGlobalCopyAllMetadata(g, &count);
	defer (LLVMDisposeValueMetadataEntries(metadata));

	for (unsigned i = 0; i < count; i++) {
		auto expr = LLVMValueMetadataEntriesGetMetadata(metadata, i);
		if (LLVMGetMetadataKind(expr) == LLVMDIGlobalVariableExpressionMetadataKind) {
			auto variable = LLVMDIGlobalVariableExpressionGetVariable(expr);
			return ptr_set_exists(scopes, LLVMDIVariableGetScope(variable));
		}
	}
	return false;
}

// S_LDATA32 has a SECREL relocation on its offset, following the record
// header and type index. Match by storage symbol, since local names repeat.
gb_internal bool lb_overlay_check_statics(lbOverlayObject const &obj, StringMap<IMAGE_SYMBOL *> *statics) {
	if (statics->count == 0) {
		return true;
	}

	isize found = 0;
	for (isize i = 0; i < obj.header->NumberOfSections; i++) {
		auto *s = obj.sections+i;
		if (gb_memcompare(s->Name, ".debug$S", 8) != 0 || s->NumberOfRelocations == 0) {
			continue;
		}
		if (!lb_overlay_section_valid(obj, s)) {
			return false;
		}

		auto *data = obj.data.text+s->PointerToRawData;
		auto *relocs = cast(IMAGE_RELOCATION *)(obj.data.text+s->PointerToRelocations);
		for (isize j = 0; j < s->NumberOfRelocations; j++) {
			auto &r = relocs[j];
			if (r.Type != IMAGE_REL_AMD64_SECREL) {
				continue;
			}

			isize start = cast(isize)r.VirtualAddress - 8; // length, kind, type index
			if (start < 0 || start+14 > s->SizeOfRawData) {
				return false;
			}

			u16 kind = 0;
			gb_memcopy(&kind, data+start+2, gb_size_of(kind));
			if (kind != 0x110c) { // S_LDATA32
				continue;
			}

			auto *sym = lb_overlay_target(obj, r.SymbolTableIndex);
			if (sym == nullptr || sym->StorageClass != IMAGE_SYM_CLASS_EXTERNAL) {
				return false;
			}
			auto *section = lb_overlay_section(obj, sym);
			if (section == nullptr || (section->Characteristics & IMAGE_SCN_LNK_COMDAT) == 0) {
				return false;
			}

			auto **expected = string_map_get(statics, lb_overlay_symbol(sym, obj.strings));
			if (expected == nullptr || *expected != nullptr) {
				return false;
			}
			*expected = sym;
			found++;
		}
	}
	return found == statics->count;
}

gb_internal bool lb_overlay_prepare(LLVMModuleRef overlay, LLVMTargetMachineRef target, StringMap<lbOverlayPair> const &pairs, StringMap<IMAGE_SYMBOL *> *statics) {
	PtrSet<LLVMMetadataRef> scopes = {};
	defer (ptr_set_destroy(&scopes));

	for (auto const &entry : pairs) {
		LLVMValueRef fn = LLVMGetNamedFunction(overlay, cast(char const *)entry.key.text);
		if (entry.value.kind.retained) {
			if (fn != nullptr && !LLVMIsDeclaration(fn)) {
				lb_overlay_declare(fn);
			}
		} else if (fn == nullptr || LLVMIsDeclaration(fn)) {
			gb_printf_err("Missing overlay definition '%.*s'\n", LIT(entry.key));
			return false;
		} else if (build_context.ODIN_DEBUG) {
			if (LLVMMetadataRef scope = LLVMGetSubprogram(fn)) {
				ptr_set_add(&scopes, scope);
			}
		}
	}

	// The baseline owns all other shared storage.
	for (LLVMValueRef g = LLVMGetFirstGlobal(overlay); g != nullptr; g = LLVMGetNextGlobal(g)) {
		LLVMLinkage linkage = LLVMGetLinkage(g);
		if (LLVMIsDeclaration(g) || (linkage != LLVMExternalLinkage && linkage != LLVMWeakAnyLinkage)) {
			continue;
		}
		if (scopes.count != 0 && linkage == LLVMWeakAnyLinkage && lb_overlay_debug_static(g, &scopes)) {
			String name = copy_string(temporary_allocator(), lb_overlay_value_name(g));
			string_map_set(statics, name, cast(IMAGE_SYMBOL *)nullptr);
			continue;
		}
		lb_overlay_declare(g);
	}

	auto options = LLVMCreatePassBuilderOptions();
	defer (LLVMDisposePassBuilderOptions(options));
	LLVMErrorRef error = LLVMRunPasses(overlay, "elim-avail-extern,globaldce", target, options);
	if (error != nullptr) {
		char *message = LLVMGetErrorMessage(error);
		gb_printf_err("Cannot prepare overlay: %s\n", message);
		LLVMDisposeErrorMessage(message);
		return false;
	}
	return true;
}

gb_internal IMAGE_SECTION_HEADER *lb_overlay_next_writable(lbOverlayObject const &obj, isize *index) {
	while (*index < obj.header->NumberOfSections) {
		auto *section = &obj.sections[(*index)++];
		if ((section->Characteristics & IMAGE_SCN_MEM_WRITE) != 0) {
			return section;
		}
	}
	return nullptr;
}

gb_internal bool lb_overlay_can_link(lbModule *m, LLVMModuleRef reference, lbOverlayObject const &full, StringMap<lbOverlayPair> *pairs) {
	auto &module = m->fingerprint->profile->overlay;

	String baseline = module.link->baseline;

	// Public verification must link the exact object that passed cache lookup.
	// Only the separate diagnostic baseline needs its checksums refreshed here.
	if (build_context.ODIN_DEBUG && !build_context.procedure_overlays) {
		if (!lb_can_patch_codeview() || !lb_cv_patch_object(m->info, baseline)) {
			return false;
		}
	}

	lbOverlayObject old = {};
	defer (string_map_destroy(&old.shared));

	if (!lb_overlay_open(&old, baseline, lbOverlay_Baseline, pairs)) {
		return false;
	}

	// The baseline supplies public data even if only the patch references it.
	if (old.shared.count != full.shared.count) {
		return false;
	}

	auto comparison = lb_overlay_comparison(old, full, reference, &module.stats);
	for (auto const &entry : full.shared) {
		auto **previous = string_map_get(&old.shared, entry.key);
		if (previous == nullptr || !lb_overlay_dependency(&comparison, *previous, entry.value)) {
			return false;
		}
	}
	if (!lb_overlay_verify_pending(&comparison)) {
		return false;
	}

	// Also compare writable storage without a public name.
	isize i = 0;
	isize j = 0;
	for (;;) {
		auto *a = lb_overlay_next_writable(old, &i);
		auto *b = lb_overlay_next_writable(full, &j);
		if (a == nullptr && b == nullptr) {
			break;
		}

		if (a == nullptr || b == nullptr || gb_memcompare(a->Name, b->Name, IMAGE_SIZEOF_SHORT_NAME) != 0) {
			return false;
		}

		if (!lb_overlay_section_valid(old, a) || !lb_overlay_section_valid(full, b) ||
		    !lb_overlay_same_section(&comparison, a, b)) {
			return false;
		}
	}

	for (auto const &entry : *pairs) {
		auto const &pair = entry.value;
		if (pair.baseline == nullptr) {
			return false;
		}

		if (pair.kind.retained && !lb_overlay_same_section(&comparison, pair.baseline, pair.full)) {
			return false;
		}
	}
	return true;
}

gb_internal void lb_overlay_sections(LLVMModuleRef mod, StringMap<lbOverlayPair> const &pairs) {
	for (LLVMValueRef g = LLVMGetFirstGlobal(mod); g != nullptr; g = LLVMGetNextGlobal(g)) {
		// A patched procedure must use the baseline's writable UTF-16 buffer.
		LLVMLinkage linkage = LLVMGetLinkage(g);
		if (linkage == LLVMInternalLinkage && string_starts_with(lb_overlay_value_name(g), str_lit("csbw$"))) {
			LLVMSetLinkage(g, LLVMExternalLinkage);
		} else if (linkage == LLVMPrivateLinkage) {
			LLVMSetLinkage(g, LLVMInternalLinkage);
		} else if (linkage != LLVMInternalLinkage && LLVMIsGlobalConstant(g) && !LLVMIsDeclaration(g) &&
		           !LLVMIsThreadLocal(g) && LLVMGetComdat(g) == nullptr && !lb_overlay_has_custom_section(g)) {
			// The baseline supplies shared constants. Verify them together, independently
			// of the private constants omitted or replaced by the patch.
			LLVMSetSection(g, ".rdata$shared");
		}
	}

	u32 index = 0;
	for (LLVMValueRef fn = LLVMGetFirstFunction(mod); fn != nullptr; fn = LLVMGetNextFunction(fn)) {
		if (LLVMGetLinkage(fn) == LLVMInternalLinkage && LLVMGetComdat(fn) == nullptr && !lb_overlay_has_custom_section(fn)) {
			char section[32];
			gb_snprintf(section, gb_size_of(section), ".text$odin%08x", index++);
			LLVMSetSection(fn, section);
		}
	}

	for (auto const &entry : pairs) {
		char const *name = cast(char const *)entry.key.text;
		LLVMValueRef fn = LLVMGetNamedFunction(mod, name);
		if (fn != nullptr && !LLVMIsDeclaration(fn)) {
			LLVMSetComdat(fn, LLVMGetOrInsertComdat(mod, name));
		}
	}
}

// A global local to the original module is external to its patch.
gb_internal bool lb_overlay_exports(String path, PtrMap<u64, bool> *exports) {
	lbOverlayObject obj = {};
	if (!lb_overlay_open(&obj, cache_read_file(path), lbOverlay_Linked)) {
		return false;
	}
	for (isize j = 0; j < obj.header->NumberOfSymbols; /**/) {
		auto *sym = obj.symbols+j;
		if (lb_overlay_shared_symbol(obj, sym)) {
			map_set(exports, lb_cache_hash(lb_overlay_symbol(sym, obj.strings)), true);
		}
		j += 1+sym->NumberOfAuxSymbols;
	}
	return true;
}

gb_internal bool lb_overlay_inputs_match(lbModuleFingerprint *fp, lbCacheRecord const &patch) {
	PtrMap<u64, bool> exports = {};
	defer (map_destroy(&exports));

	lbCacheDependency const kinds[] = {
		lbCache_Checksums, lbCache_Types, lbCache_Loads,
		lbCache_References, lbCache_Queries,
	};

	for (lbCacheDependency kind : kinds) {
		auto const &old = fp->previous.deps[kind];
		auto const &now = patch.deps[kind];
		if (now.count == 0) {
			continue;
		}

		// References and queries must match as pairs, never as two independent words.
		isize width = kind == lbCache_References || kind == lbCache_Queries ? 2 : 1;
		isize size = width * gb_size_of(u64);
		StringSet known = {};
		string_set_init(&known, old.count/width+1);
		defer (string_set_destroy(&known));
		for (isize i = 0; i < old.count; i += width) {
			string_set_add(&known, make_string(cast(u8 *)(&old[i]), size));
		}
		for (isize i = 0; i < now.count; i += width) {
			if (kind == lbCache_References && now[i] == cast(u64)fp->index) {
				if (exports.count == 0 && !lb_overlay_exports(fp->path, &exports)) {
					return false;
				}
				if (map_get(&exports, now[i+1]) == nullptr) {
					return false;
				}
				continue;
			}

			if (!string_set_exists(&known, make_string(cast(u8 *)(&now[i]), size))) {
				return false;
			}
		}
	}
	return true;
}

// Replaying the baseline's graph must answer every question asked by
// the replacement and preserve the effects seen by its callers.
gb_internal bool lb_overlay_dependencies_match(lbModule *patch) {
	auto *fp = patch->overlay_source->fingerprint;
	for (auto const &entry : fp->profile->overlay.procedures) {
		auto const &p = entry.value;
		if (p.decision == lbOverlay_Keep) {
			continue;
		}
		if (p.previous->emission == 0 && p.previous->body != p.body) {
			return false;
		}
		if (p.previous->machine == U64_MAX || p.storage == U64_MAX || p.storage != p.previous->storage) {
			return false;
		}
	}

	auto const &old = fp->previous.deps;
	auto const &now = patch->fingerprint->current.deps;
	if (now[lbCache_Views].count != 0 || old[lbCache_Views].count != 0 ||
	    !lb_overlay_inputs_match(fp, patch->fingerprint->current)) {
		return false;
	}

	lbReadOnlyCalls before = {}, after = {};
	defer (map_destroy(&before.calls));
	defer (map_destroy(&after.calls));
	lb_cache_add_calls(&before, old[lbCache_Calls]);
	lb_cache_add_calls(&after, now[lbCache_Calls]);
	for (auto const &entry : after.calls) {
		auto *a = lb_cache_find_call(&before, entry.key);
		auto const &b = entry.value;
		if (a == nullptr || a->writes != b.writes || a->count != b.count) {
			return false;
		}
		for (isize i = 0; i < b.count; i++) {
			if (a->callees[i] != b.callees[i]) {
				return false;
			}
		}
	}
	return true;
}

// Decide what to emit using only the patch's definitions and the semantic
// plan. A retained inline body is available to the optimizer, but its
// externally visible definition remains in the baseline.
gb_internal WORKER_TASK_PROC(lb_overlay_emit_patch) {
	TEMPORARY_ALLOCATOR_GUARD();
	lbModule *patch = cast(lbModule *)data;
	auto &plan = patch->overlay_source->fingerprint->profile->overlay;
	auto &stats = plan.stats;
	u64 start = time_stamp_time_now();

	StringMap<lbOverlayPair> definitions = {};
	string_map_init(&definitions, plan.procedures.count);
	defer (string_map_destroy(&definitions));

	if (build_context.procedure_overlays && (plan.blocked || !lb_overlay_dependencies_match(patch))) {
		return 0;
	}

	if (!lb_overlay_collect_definitions(patch, &definitions)) {
		return 0;
	}

	for (auto const &entry : plan.procedures) {
		auto const &p = entry.value;
		auto *pair = string_map_get(&definitions, p.symbol);
		if (pair != nullptr) {
			if (build_context.procedure_overlays && p.previous->emission == 0) {
				return 0;
			}
			pair->helper = false;
			pair->kind.retained = p.decision == lbOverlay_Keep;
		} else if (p.decision != lbOverlay_Keep && p.previous->emission != 0) {
			return 0;
		}
	}

	StringMap<IMAGE_SYMBOL *> statics = {};
	defer (string_map_destroy(&statics));
	lb_overlay_sections(patch->mod, definitions);
	if (!lb_overlay_prepare(patch->mod, patch->target_machine, definitions, &statics)) {
		lb_record_worker_failure();
		return 1;
	}
	stats.prepare_ticks = time_stamp_time_now()-start;
	LLVMMemoryBufferRef buffer = lb_overlay_emit(patch->mod, patch->target_machine, &stats.emit_ticks);
	if (buffer == nullptr) {
		lb_record_worker_failure();
		return 1;
	}
	defer (LLVMDisposeMemoryBuffer(buffer));

	if (build_context.procedure_overlays) {
		lbOverlayObject obj = {};
		if (!lb_overlay_open(&obj, lb_overlay_bytes(buffer), lbOverlay_Patch, &definitions) ||
		    !lb_overlay_check_statics(obj, &statics)) {
			return 0;
		}

		// A default argument can emit the same anonymous procedure in several
		// modules. Only accept its weak definition if either copy can win.
		lbOverlayObject baseline = {};
		defer (string_map_destroy(&baseline.shared));

		lbOverlayComparison comparison = {};
		for (auto const &entry : definitions) {
			auto const &pair = entry.value;
			if (pair.helper && pair.kind.weak && pair.patch != nullptr) {
				if (baseline.header == nullptr) {
					String object = cache_read_file(patch->overlay_source->fingerprint->path);
					if (!lb_overlay_open(&baseline, object, lbOverlay_Full, &definitions)) {
						return 0;
					}
					comparison = lb_overlay_comparison(baseline, obj, patch->mod, &stats, &statics);
				}

				if (pair.full == nullptr || !lb_overlay_same_section(&comparison, pair.full, pair.patch)) {
					return 0;
				}
			} else {
				bool expected = !pair.helper && !pair.kind.retained;
				if (expected != (pair.patch != nullptr)) {
					return 0;
				}
			}
		}
	}

	if (!reuse_procedure_overlays()) {
		plan.statics = slice_make<String>(permanent_allocator(), statics.count);
		isize i = 0;
		for (auto const &entry : statics) {
			plan.statics[i++] = copy_string(permanent_allocator(), entry.key);
		}
	}
	plan.candidate = copy_string(permanent_allocator(), lb_overlay_bytes(buffer));
	return 0;
}

// Verification emits an independent reference. Reuse gives the ordinary
// object the same COMDAT layout so there is just one baseline to cache.
gb_internal bool lb_overlay_verify_module(lbModule *m) {
	TEMPORARY_ALLOCATOR_GUARD();

	auto &module = m->fingerprint->profile->overlay;
	auto &stats = module.stats;

	StringMap<lbOverlayPair> pairs = {};
	string_map_init(&pairs, module.procedures.count);
	defer (string_map_destroy(&pairs));

	isize selected = lb_overlay_select(m, &pairs);
	if (selected < 0) {
		module.blocked = true;
		return true;
	}
	isize retained = pairs.count - selected;
	bool partial = selected != 0 && retained != 0;
	if (!build_context.procedure_overlays && module.link == nullptr && !partial) {
		return true;
	}

	if (!lb_overlay_collect_definitions(m, &pairs) || pairs.count < 2) {
		module.blocked = true;
		return true;
	}

	if (build_context.procedure_overlays) {
		lb_overlay_sections(m->mod, pairs);
		if (reuse_procedure_overlays() || !partial) {
			return true;
		}
	}

	LLVMModuleRef full = LLVMCloneModule(m->mod);
	defer (LLVMDisposeModule(full));

	if (!build_context.procedure_overlays) {
		lb_overlay_sections(full, pairs);
	}

	LLVMMemoryBufferRef reference = lb_overlay_emit(full, m->target_machine, &stats.full_ticks);
	if (reference == nullptr) {
		return false;
	}
	defer (LLVMDisposeMemoryBuffer(reference));

	if (module.link != nullptr) {
		module.link->reference = copy_string(permanent_allocator(), lb_overlay_bytes(reference));
	}

	if (!partial) {
		return true;
	}

	for (auto const &entry : pairs) {
		if (!entry.value.kind.retained) {
			stats.selected++;
		}
	}

	if (module.candidate.len == 0 || module.patch->exact_location_names != m->exact_location_names) {
		return true;
	}
	StringMap<IMAGE_SYMBOL *> statics = {};
	defer (string_map_destroy(&statics));
	for (String name : module.statics) {
		string_map_set(&statics, name, cast(IMAGE_SYMBOL *)nullptr);
	}

	lbOverlayObject full_obj  = {};
	lbOverlayObject patch_obj = {};
	defer (string_map_destroy(&full_obj.shared));

	if (!lb_overlay_open(&full_obj, lb_overlay_bytes(reference), lbOverlay_Full, &pairs) ||
	    !lb_overlay_open(&patch_obj, module.candidate, lbOverlay_Patch, &pairs)) {
		gb_printf_err("Invalid overlay object for '%.*s'\n", LIT(m->file_stem));
		return false;
	}

	stats.bytes      = patch_obj.data.len;
	stats.full_bytes = full_obj.data.len;

	if (!lb_overlay_check_statics(patch_obj, &statics)) {
		return true;
	}

	auto comparison = lb_overlay_comparison(full_obj, patch_obj, full, &stats, &statics);
	for (auto &entry : pairs) {
		if (entry.value.helper && entry.value.patch == nullptr) {
			// The baseline must supply and recursively verify this helper.
			entry.value.kind.retained = true;
			stats.selected--;
		}
		if (!lb_overlay_matches(&comparison, entry.value)) {
			gb_printf_err("Overlay object mismatch in '%.*s' (%.*s)\n", LIT(entry.key), LIT(m->file_stem));
			return false;
		}
	}

	auto *link = module.link;
	if (link != nullptr && lb_overlay_can_link(m, full, full_obj, &pairs)) {
		link->patch = module.candidate;
		link->symbols = slice_make<lbOverlaySymbol>(permanent_allocator(), pairs.count);

		isize i = 0;
		for (auto const &entry : pairs) {
			link->symbols[i++] = {copy_string(permanent_allocator(), entry.key), entry.value.kind};
		}
	}
	return true;
}

gb_internal WORKER_TASK_PROC(lb_overlay_worker) {
	if (!lb_overlay_verify_module(cast(lbModule *)data)) {
		lb_record_worker_failure();
		return 1;
	}
	return 0;
}

#include "llvm_backend_pe.cpp"

struct lbOverlayOwner {
	String              reference;
	String              expected;
	lbOverlaySymbolKind kind;
};

gb_internal bool lb_overlay_check_link(LinkerData *inputs, String stem, lbPEImage *pe) {
	String image = build_temp_file(concatenate_strings(temporary_allocator(), stem, str_lit(".exe")));
	String map   = build_temp_file(concatenate_strings(temporary_allocator(), stem, str_lit(".map")));

	String extensions[] = {str_lit(".pdb"), str_lit(".lib"), str_lit(".exp")};
	for (String ext : extensions) {
		build_temp_file(concatenate_strings(temporary_allocator(), stem, ext));
	}

	if (linker_stage(inputs, image, map) != 0) {
		return false;
	}

	if (!lb_pe_open(pe, image)) {
		gb_printf_err("Invalid overlay image '%.*s'\n", LIT(image));
		return false;
	}

	if (!lb_pe_read_map(pe, map)) {
		return false;
	}

	for (String path : inputs->output_object_paths) {
		if (!lb_pe_verify_object(pe, path)) {
			gb_printf_err("Cannot verify '%.*s' in '%.*s'\n", LIT(path), LIT(image));
			return false;
		}
	}
	gb_printf_err("Linked image %.*s: %td code sections, %td relocations, %td unwind records\n",
	              LIT(stem), pe->code, pe->relocations, pe->records);
	return true;
}

gb_internal String lb_overlay_write_object(lbModule *m, char const *kind, String data) {
	char name[64];
	gb_snprintf(name, gb_size_of(name), "odin-%s-%016llx.obj", kind, cast(unsigned long long)m->fingerprint->id);

	String path = build_temp_file(make_string_c(name));
	if (!file_write_parts(cast(char const *)path.text, &data, 1)) {
		gb_printf_err("Cannot write overlay input '%.*s'\n", LIT(path));
		return {};
	}
	return path;
}

gb_internal bool lb_overlay_link(lbGenerator *gen) {
	TEMPORARY_ALLOCATOR_GUARD();

	LinkerData full    = {};
	LinkerData overlay = {};

	full.foreign_libraries    = gen->foreign_libraries;
	overlay.foreign_libraries = gen->foreign_libraries;

	full.output_object_paths.allocator    = temporary_allocator();
	overlay.output_object_paths.allocator = temporary_allocator();

	StringMap<lbOverlayOwner> owners = {};
	string_map_init(&owners);
	defer (string_map_destroy(&owners));

	StringSet unchanged = {};
	string_set_init(&unchanged, gen->all_modules.count);
	defer (string_set_destroy(&unchanged));

	isize modules  = 0;
	isize fallback = 0;
	for (lbModule *m : gen->all_modules) {
		if (m->object_path.len == 0) {
			continue;
		}

		auto &module = m->fingerprint->profile->overlay;
		auto *link = module.link;

		if (module.patch_path.len != 0) {
			// Compare the exact delta used by the warm link with a newly
			// lowered patch that also passed the full-module comparison.
			String cached = cache_read_file(module.patch_path);
			if (link->patch.len == 0 || cached != link->patch) {
				gb_printf_err("Cached overlay mismatch in '%.*s'\n", LIT(m->file_stem));
				return false;
			}
			link->patch = cached;
		}
		if (link->patch.len == 0) {
			if (module.stats.selected != 0) {
				fallback++;
			}

			string_set_add(&unchanged, remove_directory_from_path(m->object_path));
			array_add(&full.output_object_paths, m->object_path);
			array_add(&overlay.output_object_paths, m->object_path);
			continue;
		}

		debugf("Verified overlay %016llx %016llx %016llx\n", cast(unsigned long long)m->fingerprint->id,
		       cast(unsigned long long)lb_cache_hash(link->baseline), cast(unsigned long long)lb_cache_hash(link->patch));
		String reference = lb_overlay_write_object(m, "full", link->reference);
		String baseline  = lb_overlay_write_object(m, "base", link->baseline);
		String patch     = lb_overlay_write_object(m, "patch", link->patch);
		if (reference.len == 0 || baseline.len == 0 || patch.len == 0) {
			return false;
		}

		array_add(&full.output_object_paths, reference);
		array_add(&overlay.output_object_paths, patch);
		array_add(&overlay.output_object_paths, baseline);
		modules++;

		reference = remove_directory_from_path(reference);
		baseline  = remove_directory_from_path(baseline);
		patch     = remove_directory_from_path(patch);

		for (auto const &symbol : link->symbols) {
			if (auto *first = string_map_get(&owners, symbol.name)) {
				// Both links must still select the first weak ODR definition.
				if (first->kind.weak && symbol.kind.weak) {
					continue;
				}
				gb_printf_err("Ambiguous overlay symbol '%.*s'\n", LIT(symbol.name));
				return false;
			}

			lbOverlayOwner owner = {};
			owner.kind      = symbol.kind;
			owner.reference = reference;
			owner.expected  = symbol.kind.retained ? baseline : patch;
			string_map_set(&owners, symbol.name, owner);
		}
	}

	isize live      = 0;
	isize replaced  = 0;
	isize coalesced = 0;
	if (modules != 0) {
		lbPEImage reference = {};
		lbPEImage patched   = {};
		defer (lb_pe_destroy(&reference));
		defer (lb_pe_destroy(&patched));

		if (!lb_overlay_check_link(&full, str_lit("reference"), &reference)) {
			return false;
		}
		if (!lb_overlay_check_link(&overlay, str_lit("overlay"), &patched)) {
			return false;
		}

		for (auto const &entry : owners) {
			String name = entry.key;
			auto *before = string_map_get(&reference.publics, name);
			auto *after  = string_map_get(&patched.publics, name);
			if (before == nullptr && after == nullptr) {
				continue;
			}
			if (before == nullptr || after == nullptr) {
				gb_printf_err("Overlay link changed liveness of '%.*s'\n", LIT(name));
				return false;
			}
			live++;

			// Both links may select the same unchanged weak ODR definition.
			auto const &owner = entry.value;
			bool shared = owner.kind.weak && string_set_exists(&unchanged, before->file);
			String expected = shared ? before->file : owner.expected;
			if (!shared && before->file != owner.reference) {
				gb_printf_err("Reference link mismatch for '%.*s': expected '%.*s', found '%.*s'\n",
				              LIT(name), LIT(owner.reference), LIT(before->file));
				return false;
			}
			if (after->file != expected) {
				gb_printf_err("Overlay link mismatch for '%.*s': expected '%.*s', found '%.*s'\n",
				              LIT(name), LIT(expected), LIT(after->file));
				return false;
			}
			if (shared) {
				coalesced++;
				continue;
			}

			if (!lb_pe_same_unwind(&reference, before, &patched, after)) {
				gb_printf_err("Overlay unwind mismatch for '%.*s'\n", LIT(name));
				return false;
			}
			if (!owner.kind.retained) {
				replaced++;
			}
		}

		if (live == coalesced) {
			gb_printf_err("No overlay symbols recognized in the linker maps\n");
			return false;
		}
	}
	gb_printf_err("Overlay links: %td modules, %td fallback, %td patched, %td retained, %td discarded, %td coalesced\n",
	              modules, fallback, replaced, live-replaced-coalesced, cast(isize)owners.count-live, coalesced);
	return true;
}
#endif

gb_internal bool lb_verify_overlays(lbGenerator *gen, bool do_threading) {
#if defined(GB_SYSTEM_WINDOWS)
	for (lbModule *m : gen->active_modules) {
		auto &module = m->fingerprint->profile->overlay;
		if (module.blocked || (!build_context.procedure_overlays && !module.matched && module.link == nullptr)) {
			continue;
		}

		if (!build_context.procedure_overlays && module.matched && m->fingerprint->candidate) {
			continue; // Carry the immutable baseline across whole-object hits.
		}

		if (do_threading) {
			thread_pool_add_task(lb_overlay_worker, m);
		} else if (!lb_overlay_verify_module(m)) {
			return false;
		}
	}
	if (do_threading) {
		thread_pool_wait();
		lb_exit_if_worker_failed();
	}
	if (reuse_procedure_overlays()) {
		return true;
	}

	isize modules = 0;
	isize selective = 0;
	isize lowered = 0;
	isize original = 0;
	lbOverlayStats total = {};
	for (lbModule *m : gen->active_modules) {
		auto &s = m->fingerprint->profile->overlay.stats;
		if (s.selected == 0) {
			continue;
		}

		modules++;
		auto *profile = m->fingerprint->profile;
		if (lbModule *patch = profile->overlay.patch) {
			selective++;
			lowered += patch->fingerprint->profile->bodies.count;
			original += profile->bodies.count;
		}
		total.selected      += s.selected;
		total.compared      += s.compared;
		total.tables        += s.tables;
		total.dependencies  += s.dependencies;
		total.bytes         += s.bytes;
		total.full_bytes    += s.full_bytes;
		total.prepare_ticks += s.prepare_ticks;
		total.emit_ticks    += s.emit_ticks;
		total.full_ticks    += s.full_ticks;
	}
	f64 ms = 1000.0 / time_stamp__freq();
	gb_printf_err("Selective IR: %td modules, %td lowered, %td full bodies\n", selective, lowered, original);
	gb_printf_err("Overlay objects: %td modules, %td selected, %td verified, %td table references, %td bytes of %td, %.3f ms prepare, %.3f ms emit, %.3f ms full\n",
	              modules, total.selected, total.compared, total.tables, total.bytes, total.full_bytes,
	              total.prepare_ticks*ms, total.emit_ticks*ms, total.full_ticks*ms);
	gb_printf_err("Overlay dependencies: %td sections\n", total.dependencies);
#endif
	return true;
}

gb_internal void lb_overlay_object(lbModule *m, String object) {
#if defined(GB_SYSTEM_WINDOWS)
	auto &module = m->fingerprint->profile->overlay;

	// Only the standalone link diagnostic uses a separate COMDAT baseline.
	if (!build_context.procedure_overlays && module.link != nullptr) {
		if (module.link->reference.len == 0) {
			return; // No new baseline on whole-object hits or unsupported modules.
		}
		object = module.link->reference;
	}
	if (module.procedures.count != 0 && !lb_overlay_coff(&module, object)) {
		module.blocked = true;
	}
#endif
}

// The COMDAT object and its observations always advance together. A patch
// is relative to the original baseline, even after several successful edits.
gb_internal bool lb_overlay_save(lbModule *m) {
	auto *fp = m->fingerprint;
	auto &module = fp->profile->overlay;
	if (module.blocked || module.procedures.count == 0 || fp->current.object == 0) {
		return true;
	}

	auto &words = fp->current.deps[lbCache_Overlay];
	auto *link = build_context.procedure_overlays ? nullptr : module.link;
	u64 baseline = 0;
	if (link != nullptr) {
		if (module.matched && (fp->candidate || link->patch.len != 0)) {
			auto const &old   = fp->previous.deps[lbCache_Overlay];
			auto const &calls = module.baseline_calls;

			// Share the ordinary call graph until an edit changes it.
			// Carry at most one baseline graph even across a sequence of edits.
			if (lb_cache_bytes(calls) == lb_cache_bytes(fp->current.deps[lbCache_Calls])) {
				words = old;
				words.count = module.record_words;
			} else if (old.count > module.record_words) {
				words = old;
			} else {
				array_add_elems(&words, old.data, old.count);
				array_add(&words, cast(u64)calls.count);
				if (calls.count != 0) {
					array_add_elems(&words, calls.data, calls.count);
				}
			}
			return true;
		}
		if (link->reference.len == 0) {
			return true;
		}

		baseline = lb_cache_hash(link->reference);
		if (baseline == 0 || !lb_cache_store(lb_cache_path(m, baseline, temporary_allocator()), link->reference)) {
			gb_printf_err("Cannot publish overlay baseline for '%.*s'\n", LIT(m->file_stem));
			return false;
		}
	}

	TEMPORARY_ALLOCATOR_GUARD();
	auto ids = array_make<u64>(temporary_allocator(), 0, module.procedures.count);
	for (auto &entry : module.procedures) {
		array_add(&ids, entry.key);
	}
	fp_sort_hashes(ids);

	array_add(&words, baseline);
	array_add(&words, module.context.hash);
	array_add(&words, cast(u64)ids.count);
	for (u64 id : ids) {
		auto &p = map_must_get(&module.procedures, id);
		lbOverlayRecord record = {id, p.owner, p.body, p.locations, p.emission, p.machine, p.storage, cast(u64)p.copies.count};
		array_add_elems(&words, cast(u64 const *)&record, LB_OVERLAY_RECORD_WORDS);
		if (p.copies.count != 0) {
			array_add_elems(&words, p.copies.data, p.copies.count);
		}
	}
	return true;
}

gb_internal lbOverlayDecision lb_overlay_decide(lbOverlayProcedure const &p) {
	auto const &old = *p.previous;
	if (old.body != p.body) {
		return lbOverlay_Body;
	}
	if (old.locations != 0 && old.locations != p.locations) {
		return lbOverlay_Position;
	}
	if (old.emission == 0 || old.machine == 0 || old.machine == U64_MAX) {
		return lbOverlay_Layout;
	}
	return lbOverlay_Keep;
}

// A local procedure passed as a polymorphic constant can have its own
// module. Stop at the first independently emitted concrete declaration.
// Default arguments may be emitted in callers, so leave them as helpers.
gb_internal Entity *lb_overlay_owner(DeclInfo *decl) {
	while (decl->proc->enclosing_signature == nullptr) {
		decl = enclosing_proc_decl(decl);
		if (decl == nullptr) {
			break;
		}

		Entity *e = decl->entity.load();
		if (e != nullptr && fp_is_live_declaration(e)) {
			return e;
		}
	}
	return nullptr;
}

gb_internal WORKER_TASK_PROC(lb_overlay_declarations) {
	TEMPORARY_ALLOCATOR_GUARD();
	lbModule *m = cast(lbModule *)data;
	auto &module = m->fingerprint->profile->overlay;
	auto signatures = array_make<u64>(temporary_allocator(), 0, module.declarations.count);

	for (Entity *e : module.declarations) {
		if (e->Procedure.is_foreign) {
			continue;
		}
		String symbol = lb_get_entity_name(m, e);
		lb_profile_record(m, e->decl_info, symbol);
		auto *proc = e->decl_info->fingerprint->procedure;
		if (proc != nullptr) {
			Fingerprint signature = {proc->interface_hash};
			fp_add(&signature, proc->abi);
			fp_add(&signature, symbol);
			fp_add(&signature, e->file != nullptr ? e->file->fullpath : String{});
			array_add(&signatures, signature.hash);
		}
	}
	fp_add_sorted_hashes(&module.context, signatures);
	return 0;
}

gb_internal void lb_overlay_collect_nested(lbGenerator *gen) {
	for (ProcInfo *pi : gen->info->all_procedures) {
		DeclInfo *d = pi->decl;
		if (d->proc_lit == nullptr || d->proc->proc_info != pi) {
			continue;
		}
		if (d->fingerprint == nullptr || (d->fingerprint->flags & DeclFingerprint_Sealed) == 0) {
			continue;
		}

		// Anonymous procedures may only get an entity during lowering.
		Entity *e = d->entity.load();
		if (e != nullptr && fp_is_live_declaration(e)) {
			continue;
		}

		Entity *owner = lb_overlay_owner(d);
		if (owner == nullptr) {
			continue;
		}

		lbModule *m = lb_module_of_entity(gen, owner);
		if (m->cached && !build_context.internal_profile_procedures) {
			continue;
		}
		u64 id = lb_procedure_id(m, owner, lb_get_entity_name(m, owner));
		if (lb_overlay_lookup(&m->fingerprint->profile->overlay, id) != nullptr) {
			lb_profile_record(m, d, lb_local_proc_name(m, d), id);
		}
	}
}

gb_internal lbOverlayProcedure *lb_overlay_root(lbOverlayModule *module, lbOverlayProcedure *p) {
	if (p->owner != 0) {
		return &map_must_get(&module->procedures, p->owner);
	}
	return p;
}

gb_internal void lb_overlay_plan_module(lbOverlayModule *module) {
	for (auto &entry : module->procedures) {
		entry.value.decision = lb_overlay_decide(entry.value);
	}

	// Invalidate a group if any member changed or lacks a usable baseline.
	for (auto &entry : module->procedures) {
		auto &p = entry.value;
		if (p.owner != 0 && p.decision != lbOverlay_Keep) {
			auto *root = lb_overlay_root(module, &p);
			if (root->decision == lbOverlay_Keep) {
				root->decision = lbOverlay_Owner;
			}
		}
	}

	// Propagate possible inlining between groups, including cycles.
	bool changed;
	do {
		changed = false;
		for (auto &entry : module->procedures) {
			auto &p = entry.value;
			auto *root = lb_overlay_root(module, &p);
			if (root->decision != lbOverlay_Keep) {
				continue;
			}

			auto *copies = cast(u64 const *)(p.previous+1);
			for (u64 i = 0; i < p.previous->copy_count; i++) {
				auto *callee = lb_overlay_lookup(module, copies[i]);
				if (callee == nullptr || lb_overlay_root(module, callee)->decision != lbOverlay_Keep) {
					root->decision = lbOverlay_Inline;
					changed = true;
					break;
				}
			}
		}
	} while (changed);

	for (auto &entry : module->procedures) {
		auto &p = entry.value;
		if (p.owner != 0 && p.decision == lbOverlay_Keep && lb_overlay_root(module, &p)->decision != lbOverlay_Keep) {
			p.decision = lbOverlay_Owner;
		}
	}
}

gb_internal bool lb_overlay_read(lbModule *m) {
	auto *fp = m->fingerprint;
	auto &module = fp->profile->overlay;
	auto const &data = fp->previous.deps[lbCache_Overlay];
	if (data.count < 3 || fp->previous.object == 0 || module.blocked || module.shared_changed) {
		return false;
	}

	u64 const *words = data.data;
	u64 const *end = words + data.count;
	u64 baseline = *words++;
	u64 context  = *words++;
	u64 count    = *words++;
	bool separate_baseline = !build_context.procedure_overlays && module.link != nullptr;
	if ((baseline != 0) != separate_baseline || module.context.hash != context ||
	    count == 0 || count != cast(u64)module.procedures.count) {
		return false;
	}

	for (u64 i = 0; i < count; i++) {
		if (end-words < LB_OVERLAY_RECORD_WORDS) {
			return false;
		}
		auto *record = cast(lbOverlayRecord const *)words;
		words += LB_OVERLAY_RECORD_WORDS;
		if (record->copy_count > cast(u64)(end-words)) {
			return false;
		}
		words += record->copy_count;

		// Equal counts do not guarantee equal membership or ownership.
		auto *p = lb_overlay_lookup(&module, record->id);
		if (p == nullptr || p->owner != record->owner || p->previous != nullptr) {
			return false;
		}
		p->previous = record;
	}

	module.record_words   = words-data.data;
	module.baseline_calls = fp->previous.deps[lbCache_Calls];

	if (words != end) {
		if (module.link == nullptr || *words != cast(u64)(end-words-1)) {
			return false;
		}

		module.baseline_calls = array_slice(fp->previous.deps[lbCache_Overlay], module.record_words+1, data.count);

		if (!lb_cache_valid_calls(module.baseline_calls)) {
			return false;
		}
	}

	if (module.link != nullptr) {
		if (build_context.procedure_overlays) {
			baseline = fp->patched_object != 0 ? fp->patched_object : fp->previous.object;
		}
		String object = cache_read_file(lb_cache_path(m, baseline, temporary_allocator()));
		if (object.len == 0 || lb_cache_hash(object) != baseline) {
			return false;
		}
		module.link->baseline = object;
	}
	return true;
}

gb_internal void lb_overlay_find_patch(lbModule *m) {
	auto *fp = m->fingerprint;
	auto &module = fp->profile->overlay;
	Fingerprint key = fp->current.key;
	fp_add(&key, fp->all_locations.hash);
	fp_add(&key, fp->patched_object != 0 ? fp->patched_object : fp->previous.object);
	module.patch_key = key.hash;

	auto const &patch = fp->previous.deps[lbCache_Patch];
	if (patch.count == 0 || patch[0] != key.hash) {
		return;
	}

	TEMPORARY_ALLOCATOR_GUARD();

	String path = lb_cache_path(m, patch[1]);
	String data = cache_read_file(path);
	if (data.len != 0 && lb_cache_hash(data) == patch[1]) {
		module.patch_path = path;
	} else if (module.link != nullptr) {
		gb_printf_err("Corrupt overlay cache entry '%.*s'\n", LIT(path));
		fp->result = lbFingerprint_Error;
	}
}

gb_internal bool lb_overlay_plan(lbGenerator *gen) {
#if defined(GB_SYSTEM_WINDOWS)
	if (build_context.metrics.os != TargetOs_windows || build_context.metrics.arch != TargetArch_amd64) {
		gb_printf_err("Procedure overlays require Windows amd64 COFF objects\n");
		return false;
	}
#else
	gb_printf_err("Procedure overlays require a Windows host\n");
	return false;
#endif

	// Whole-object hits already have complete procedure records in the manifest.
	auto &modules = build_context.internal_profile_procedures ? gen->all_modules : gen->active_modules;
	if (modules.count == 0) {
		return true;
	}
	for (lbModule *m : modules) {
		if (m->fingerprint->profile->overlay.declarations.count != 0) {
			thread_pool_add_task(lb_overlay_declarations, m);
		}
	}
	thread_pool_wait();
	lb_overlay_collect_nested(gen);
	for (lbModule *m : modules) {
		auto *fp = m->fingerprint;
		auto &module = fp->profile->overlay;
		if (build_context.internal_verify_overlay_links) {
			module.link = permanent_alloc_item<lbOverlayLink>();
		}
		if (build_context.procedure_overlays && (gen->previous != nullptr || fp->path.len == 0)) {
			continue;
		}
		if (fp->candidate && (module.link == nullptr || fp->patched_object != 0)) {
			continue;
		}
		module.matched = lb_overlay_read(m);
		if (module.matched && !fp->candidate) {
			lb_overlay_plan_module(&module);
			if (build_context.procedure_overlays) {
				lb_overlay_find_patch(m);
			}
		}
	}
	return true;
}

gb_internal Array<lbModule *> lb_overlay_ir_modules(lbGenerator *gen) {
	if (build_context.optimization_level > OptimizationLevel_Minimal) {
		return {};
	}

	auto modules = array_make<lbModule *>(permanent_allocator());
	for (lbModule *m : gen->active_modules) {
		auto *fp = m->fingerprint;
		auto &plan = fp->profile->overlay;
		if (!plan.matched || fp->candidate || (reuse_procedure_overlays() && plan.patch_path.len != 0)) {
			continue;
		}

		isize keep = 0;
		for (auto const &entry : plan.procedures) {
			if (entry.value.decision == lbOverlay_Keep) {
				keep++;
			}
		}
		if (keep == 0 || keep == plan.procedures.count) {
			continue;
		}

		lbModule *patch = permanent_alloc_item<lbModule>();
		patch->overlay_source = m;
		patch->gen            = gen;
		patch->info           = gen->info;
		patch->pkg            = m->pkg;
		patch->file           = m->file;
		patch->file_stem      = m->file_stem;
		patch->module_name    = m->module_name;
		lb_init_module_fingerprint(patch, fp->index, fp->id);
		plan.patch = patch;
		array_add(&modules, patch);
	}
	return modules;
}

gb_internal void lb_overlay_reuse(lbGenerator *gen) {
	isize generated = 0;
	isize cached = 0;
	isize fallback = 0;
	isize active = 0;
	for (lbModule *m : gen->active_modules) {
		auto *fp = m->fingerprint;
		auto &plan = fp->profile->overlay;
		u64 hash = 0;
		if (plan.patch_path.len != 0) {
			cached++;
		} else if (plan.candidate.len != 0) {
			hash = lb_cache_hash(plan.candidate);
			String path = lb_cache_path(m, hash);
			if (hash != 0 && lb_cache_store(path, plan.candidate)) {
				plan.patch_path = path;
				generated++;
				gen->cache->patches_changed = true;
			}
		}
		if (plan.patch_path.len == 0) {
			if (plan.patch != nullptr) {
				fallback++;
			}
			gen->active_modules[active++] = m;
			continue;
		}

		// Pin all future edits to the complete object. The patch always
		// replaces the entire delta, never a previous patch.
		fp->candidate = true;
		lb_cache_restore(m);
		if (hash != 0) {
			auto &patch = fp->current.deps[lbCache_Patch];
			auto &inputs = plan.patch->fingerprint->current.deps[lbCache_Inputs];
			fp_unique_hashes(inputs);
			patch = array_make<u64>(permanent_allocator(), 0, inputs.count+2);
			array_add(&patch, plan.patch_key);
			array_add(&patch, hash);
			if (inputs.count != 0) {
				array_add_elems(&patch, inputs.data, inputs.count);
			}
		}
	}
	gen->active_modules.count = active;
	if (lb_show_object_cache_stats()) {
		gb_printf_err("Overlay reuse: %td generated, %td cached, %td fallback\n", generated, cached, fallback);
	}
}

gb_internal bool lb_overlay_verify(lbGenerator *gen) {
	isize bodies   = 0;
	isize keep     = 0;
	isize misses   = 0;
	isize eligible = 0;

	u64 ticks = 0;

	for (lbModule *m : gen->all_modules) {
		auto *fp = m->fingerprint;
		if (fp->candidate) {
			continue; // Already checked as one complete object.
		}
		auto *profile = fp->profile;
		auto &module = profile->overlay;
		bodies += profile->bodies.count;

		// Only count retained code after its baseline and dependencies have matched the fresh COMDAT object.
		bool fallback = module.link != nullptr ? module.link->patch.len == 0 :
		                build_context.internal_verify_overlays && module.candidate.len == 0;
		isize previous = keep;
		for (auto &entry : module.procedures) {
			auto &p = entry.value;
			if (fallback && p.decision == lbOverlay_Keep) {
				p.decision = lbOverlay_Module;
			}
			if (profile->records != nullptr) {
				profile->records = gb_string_append_fmt(profile->records, "S\t%016llx\t%s\n",
				                                        cast(unsigned long long)entry.key, lb_overlay_decision_names[p.decision]);
			}
			if (p.decision != lbOverlay_Keep) {
				continue;
			}

			keep++;
			ticks += p.ticks;

			bool inputs_changed = p.emission != p.previous->emission;

			if (module.blocked || inputs_changed || p.machine != p.previous->machine) {
				gb_printf_err("Shadow overlay mismatch in '%.*s' (%s)\n", LIT(p.symbol),
				              inputs_changed ? "emission inputs" : "machine code or relocations");
				misses++;
			}
		}
		if (previous != keep) {
			eligible++;
		}
	}
	gb_printf_err("Shadow overlays: %td modules, %td bodies, %td keep, %td regenerate, %td missed, %llu ticks\n",
	              eligible, bodies, keep, bodies-keep, misses, cast(unsigned long long)ticks);
	return misses == 0;
}
