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

gb_internal bool lb_overlay_coff(lbOverlayModule *module, String object) {
	auto *header = lb_coff_header(object);
	if (header == nullptr) {
		return false;
	}
	isize start = IMAGE_SIZEOF_FILE_HEADER + header->NumberOfSections*IMAGE_SIZEOF_SECTION_HEADER;
	isize table = header->PointerToSymbolTable;
	auto *sections = cast(IMAGE_SECTION_HEADER *)(header+1);
	auto *symbols = cast(IMAGE_SYMBOL *)(object.text+table);
	String strings = substring(object, table+header->NumberOfSymbols*IMAGE_SIZEOF_SYMBOL, object.len);
	auto functions = array_make<IMAGE_SYMBOL *>(temporary_allocator());
	for (isize i = 0; i < header->NumberOfSymbols; /**/) {
		IMAGE_SYMBOL *sym = symbols+i;
		i += 1+sym->NumberOfAuxSymbols;
		if (i > header->NumberOfSymbols || sym->SectionNumber > header->NumberOfSections) {
			return false;
		}
		if (ISFCN(sym->Type) && sym->SectionNumber > 0) {
			array_add(&functions, sym);
		}
	}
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
		IMAGE_SECTION_HEADER *s = &sections[sym->SectionNumber-1];
		if (i == 0 || functions[i-1]->SectionNumber != sym->SectionNumber) {
			r = 0;
		}
		if ((s->Characteristics & IMAGE_SCN_CNT_CODE) == 0 || (s->Characteristics & IMAGE_SCN_LNK_NRELOC_OVFL) != 0) {
			continue;
		}
		isize begin = sym->Value;
		isize end = s->SizeOfRawData;
		if (i+1 < functions.count && functions[i+1]->SectionNumber == sym->SectionNumber) {
			end = functions[i+1]->Value;
		}
		if (begin == end || (i > 0 && functions[i-1]->SectionNumber == sym->SectionNumber && functions[i-1]->Value == begin)) {
			continue;
		}

		auto **found = string_map_get(&names, lb_overlay_symbol(sym, strings));
		if (found == nullptr) {
			continue;
		}
		lbOverlayProcedure *p = *found;
		if (p->machine != 0) {
			p->machine = U64_MAX;
			continue;
		}
		if (end > s->SizeOfRawData || s->PointerToRawData < start || s->PointerToRawData+end > table ||
		    cast(isize)s->PointerToRelocations + s->NumberOfRelocations*gb_size_of(IMAGE_RELOCATION) > table) {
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
			if (rel.SymbolTableIndex >= header->NumberOfSymbols) {
				return false;
			}
			auto *target = &symbols[rel.SymbolTableIndex];
			String name = lb_overlay_symbol(target, strings);
			// Section-relative references (particularly .rdata) depend on sibling layout.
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
	return true;
}
#endif

gb_internal void lb_overlay_object(lbModule *m, String object) {
#if defined(GB_SYSTEM_WINDOWS)
	auto &module = m->fingerprint->profile->overlay;
	if (module.procedures.count != 0 && !lb_overlay_coff(&module, object)) {
		module.blocked = true;
	}
#endif
}

// This sidecar belongs to exactly one published manifest. A missing or stale
// observation means a full baseline, including after a non-shadow build.
gb_internal String lb_overlay_path(lbGenerator *gen) {
	return concatenate_strings(temporary_allocator(), gen->cache->dir, str_lit("/overlays.odinc"));
}

gb_internal bool lb_overlay_save(lbGenerator *gen, u64 manifest) {
	TEMPORARY_ALLOCATOR_GUARD();
	auto words = array_make<u64>(temporary_allocator());
	array_add(&words, manifest);
	for (lbModule *m : gen->all_modules) {
		auto *fp = m->fingerprint;
		auto &module = fp->profile->overlay;
		if (module.blocked || module.procedures.count == 0 || fp->current.object == 0) {
			continue;
		}
		array_add(&words, fp->id);
		array_add(&words, module.context.hash);
		array_add(&words, cast(u64)module.procedures.count);
		auto ids = array_make<u64>(temporary_allocator(), 0, module.procedures.count);
		for (auto &entry : module.procedures) {
			array_add(&ids, entry.key);
		}
		fp_sort_hashes(ids);
		for (u64 id : ids) {
			auto &p = map_must_get(&module.procedures, id);
			lbOverlayRecord record = {id, p.body, p.locations, p.emission, p.machine, cast(u64)p.copies.count};
			array_add_elems(&words, cast(u64 const *)&record, LB_OVERLAY_RECORD_WORDS);
			if (p.copies.count != 0) {
				array_add_elems(&words, p.copies.data, p.copies.count);
			}
		}
	}
	String data = lb_cache_bytes(words);
	u64 header[] = {1, lb_cache_hash(data)};
	String parts[] = {make_string(cast(u8 *)header, gb_size_of(header)), data};
	if (!file_write_atomic(lb_overlay_path(gen), parts, gb_count_of(parts))) {
		gb_printf_err("Cannot publish shadow overlay observations\n");
		return false;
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

gb_internal void lb_overlay_plan_module(lbOverlayModule *module) {
	for (auto &entry : module->procedures) {
		entry.value.decision = lb_overlay_decide(entry.value);
	}

	// Propagate through possible inlining, including cycles. Ordinary calls
	// already depend on the checked interface in the caller's fingerprint.
	bool changed;
	do {
		changed = false;
		for (auto &entry : module->procedures) {
			auto &p = entry.value;
			if (p.decision != lbOverlay_Keep) {
				continue;
			}
			auto *copies = cast(u64 const *)(p.previous+1);
			for (u64 i = 0; i < p.previous->copy_count; i++) {
				auto *callee = lb_overlay_lookup(module, copies[i]);
				if (callee == nullptr || callee->decision != lbOverlay_Keep) {
					p.decision = lbOverlay_Inline;
					changed = true;
					break;
				}
			}
		}
	} while (changed);
}

gb_internal bool lb_overlay_read(lbGenerator *gen, String data) {
	isize size = gb_size_of(u64);
	if (data.len < 3*size || data.len%size != 0) {
		return false;
	}
	u64 *words = cast(u64 *)data.text;
	u64 *end = words + data.len/size;
	if (words[0] != 1 || words[2] != gen->cache->previous_hash ||
	    words[1] != lb_cache_hash(substring(data, 2*size, data.len))) {
		return false;
	}
	words += 3;
	PtrMap<u64, lbOverlayModule *> modules = {}; // Module id -> eligible module
	defer (map_destroy(&modules));
	for (lbModule *m : gen->all_modules) {
		auto *fp = m->fingerprint;
		auto &module = fp->profile->overlay;
		if (!fp->candidate && !module.blocked && !module.shared_changed && fp->previous.object != 0) {
			map_set(&modules, fp->id, &module);
		}
	}

	while (words < end) {
		if (end-words < 3) {
			return false;
		}
		u64 mid     = *words++;
		u64 context = *words++;
		u64 count   = *words++;
		if (mid == 0 || mid == U64_MAX || count == 0) {
			return false;
		}

		auto **found = map_get(&modules, mid);
		lbOverlayModule *module = found != nullptr ? *found : nullptr;
		if (module != nullptr && module->matched) {
			return false;
		}
		if (module != nullptr && (module->context.hash != context || module->procedures.count != count)) {
			module = nullptr;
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

			if (module != nullptr) {
				auto *p = lb_overlay_lookup(module, record->id);
				if (p == nullptr) {
					// Equal counts do not guarantee equal partition membership.
					module = nullptr;
				} else if (p->previous != nullptr) {
					return false;
				} else {
					p->previous = record;
				}
			}
		}
		if (module != nullptr) {
			module->matched = true;
		}
	}
	return true;
}

gb_internal bool lb_overlay_plan(lbGenerator *gen) {
#if defined(GB_SYSTEM_WINDOWS)
	if (build_context.metrics.os != TargetOs_windows || build_context.metrics.arch != TargetArch_amd64) {
		gb_printf_err("Shadow overlays require Windows amd64 COFF objects\n");
		return false;
	}
#else
	gb_printf_err("Shadow overlays require a Windows host\n");
	return false;
#endif

	// Keep the snapshot alive through verification, just like the object manifest.
	bool valid = gen->cache->previous_hash != 0 && lb_overlay_read(gen, cache_read_file(lb_overlay_path(gen)));
	for (lbModule *m : gen->all_modules) {
		auto *fp = m->fingerprint;
		if (fp->candidate) {
			continue;
		}
		auto &module = fp->profile->overlay;
		if (valid && module.matched) {
			lb_overlay_plan_module(&module);
		}
		auto &records = fp->profile->records;
		for (auto &entry : module.procedures) {
			records = gb_string_append_fmt(records, "S\t%016llx\t%s\n",
			                               cast(unsigned long long)entry.key, lb_overlay_decision_names[entry.value.decision]);
		}
	}
	return true;
}

gb_internal bool lb_overlay_verify(lbGenerator *gen) {
	isize bodies = 0;
	isize keep = 0;
	isize misses = 0;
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

		isize previous = keep;
		for (auto &entry : module.procedures) {
			auto &p = entry.value;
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
