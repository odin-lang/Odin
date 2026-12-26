// Compare fresh objects against the previous complete build, including the declarations used to form each key.
// Nothing here supplies input to LLVM.
enum lbFingerprintResult {
	lbFingerprint_Empty,
	lbFingerprint_Verified,
	lbFingerprint_Changed,
	lbFingerprint_New,
	lbFingerprint_Unnecessary,
	lbFingerprint_Missed,
	lbFingerprint_Error,
	lbFingerprint_Count,
};

// Only the manifest and verdict survive into object generation.
struct lbModuleFingerprint {
	gbString            manifest;
	lbFingerprintResult result;
};

struct lbFingerprintInputs {
	Fingerprint       ordered;
	Array<String>     declarations;
	Array<DeclInfo *> write_roots;
};

gb_internal u64 lb_fp_settings(Array<String> const &args) {
	Fingerprint settings = fp_init();
	fp_add(&settings, build_context.metrics.target_triplet);
	fp_add(&settings, build_context.optimization_level);
	fp_add(&settings, build_context.ODIN_DEBUG);
	fp_add(&settings, build_context.build_mode);
	fp_add(&settings, LLVM_VERSION_MAJOR);
	for (String arg : args) {
		// Vary these during verification without changing the expected output.
		if (string_starts_with(arg, str_lit("-thread-count:")) ||
		    string_starts_with(arg, str_lit("-internal-shuffle-global-entities:")) ||
		    string_starts_with(arg, str_lit("-internal-verify-fingerprints:")) ||
		    string_starts_with(arg, str_lit("-out:")) || arg == "-keep-temp-files") {
			continue;
		}
		fp_add(&settings, arg);
	}
	return fp_finish(&settings);
}

// lb_drop_copies_for_read_only_calls can inspect a callee's entire call graph.
// Only declarations eligible for that optimization need the extra body edges.
gb_internal bool lb_fp_may_copy(Entity *e) {
	if (e->kind != Entity_Procedure || build_context.internal_by_reference) {
		return false;
	}
	Type *t = base_type(e->type);
	if (t == nullptr              ||
	    t->kind != Type_Proc      ||
	    t->Proc.params == nullptr ||
	    !is_calling_convention_odin(t->Proc.calling_convention)) {
		return false;
	}
	for (Entity *p : t->Proc.params->Tuple.variables) {
		if (p->kind == Entity_Variable && (p->flags & EntityFlag_ByPtr) == 0 && type_size_of(p->type) > 16) {
			return true;
		}
	}
	return false;
}

gb_internal bool lb_fp_needs_write_scan(Entity *e) {
	DeclInfo *d = e->decl_info;
	if (d->fingerprint->has_snapshot_calls || lb_fp_may_copy(e)) {
		return true;
	}
	FOR_PTR_SET(dep, d->deps) {
		if (dep->min_dep_count.load() != 0 && lb_fp_may_copy(dep)) {
			return true;
		}
	}
	return false;
}

gb_internal void lb_fp_write_dependencies(lbFingerprintInputs *inputs, PtrSet<DeclInfo *> *seen) {
	TEMPORARY_ALLOCATOR_GUARD();
	auto work = inputs->write_roots;
	if (work.count != 0) {
		ptr_set_clear(seen);
	}
	auto bodies = array_make<u64>(temporary_allocator(), 0, work.count);
	for_array(i, work) {
		DeclInfo *d = work[i];
		if (ptr_set_update(seen, d)) {
			continue;
		}
		if (d->fingerprint != nullptr) {
			array_add(&bodies, d->fingerprint->hash);
		}
		FOR_PTR_SET(e, d->deps) {
			if (e->kind == Entity_Procedure && e->decl_info != nullptr &&
			    e->min_dep_count.load() != 0 && !e->Procedure.is_foreign) {
				array_add(&work, e->decl_info);
			}
		}
	}
	fp_flush_set(&inputs->ordered, bodies);
}

gb_internal String lb_fp_declaration_line(Entity *e) {
	String source = e->file != nullptr ? e->file->fullpath : String{};
	String checksum = {};
#if LLVM_VERSION_MAJOR >= 22
	if (build_context.ODIN_DEBUG && e->file != nullptr) {
		checksum = lb_debug_file_checksum(e->file);
	}
#endif
	gbString line = gb_string_make_reserve(temporary_allocator(), 20 + e->token.string.len + source.len + checksum.len);
	line = gb_string_append_fmt(line, "%016llx\t%.*s\t%.*s\t%.*s\n", cast(unsigned long long)e->decl_info->fingerprint->hash,
	                            LIT(e->token.string), LIT(source), LIT(checksum));
	return make_string_c(line);
}

gb_internal bool lb_fingerprint_modules(lbGenerator *gen, Array<String> const &args) {
	String dir = build_context.verify_fingerprints_dir;
	if (!path_is_directory(dir) && !check_if_exists_directory_otherwise_create(dir)) {
		gb_printf_err("Cannot create fingerprint directory '%.*s'\n", LIT(dir));
		return false;
	}

	TEMPORARY_ALLOCATOR_GUARD();
	auto modules = lb_modules_in_order(gen, temporary_allocator());
	PtrMap<lbModule *, lbFingerprintInputs> inputs = {};
	map_init(&inputs, modules.count);
	defer (map_destroy(&inputs));

	u64 config = lb_fp_settings(args);
	for (lbModule *m : modules) {
		lbFingerprintInputs input = {};
		input.ordered = fp_init();
		input.declarations.allocator = temporary_allocator();
		input.write_roots.allocator = temporary_allocator();
		fp_add(&input.ordered, config);
		fp_add(&input.ordered, m->file_stem);
		if (m->pkg != nullptr) {
			fp_add(&input.ordered, m->pkg->fullpath);
		}
		if (m->file != nullptr) {
			fp_add(&input.ordered, m->file->fullpath);
		}
		map_set(&inputs, m, input);
	}

	CheckerInfo *info = gen->info;
	lbModule *main_module = &gen->default_module;
	Entity *table = scope_lookup_current(info->runtime_package->scope, string_interner_insert(str_lit("type_table")));
	for (Entity *e : info->entities) {
		if (!fp_is_live_declaration(e)) {
			continue;
		}
		lbModule *m = e == table ? main_module : lb_module_of_entity(gen, e, main_module);
		lbFingerprintInputs *input = map_get(&inputs, m);
		array_add(&input->declarations, lb_fp_declaration_line(e));
		if (lb_fp_needs_write_scan(e)) {
			array_add(&input->write_roots, e->decl_info);
		}
	}

	// The existing backend numbers consecutive runs of dynamic initializers
	// globally. Their order and names matter in both the owner and startup code.
	Fingerprint *startup = &map_get(&inputs, main_module)->ordered;
	lbModule *previous = nullptr;
	isize run = 0;
	for (DeclInfo *d : info->variable_init_order) {
		Entity *e = d->entity;
		if ((e->scope->flags & ScopeFlag_File) == 0 || e->min_dep_count.load() == 0) {
			continue;
		}
		lbModule *m = e == table ? main_module : lb_module_of_entity(gen, e, main_module);
		Fingerprint *owner = &map_get(&inputs, m)->ordered;
		fp_name(owner, e);
		if (d->init_expr != nullptr && !lb_global_variable_has_constant_init(e, d)) {
			if (previous != m) {
				run++;
				previous = m;
			}
			fp_add(owner, run);
			fp_add(startup, m->file_stem);
			fp_name(startup, e);
		}
	}
	fp_name(startup, info->entry_point);
	for (Entity *e : info->init_procedures) {
		fp_name(startup, e);
	}
	for (Entity *e : info->fini_procedures) {
		fp_name(startup, e);
	}
	for (Entity *e : info->testing_procedures) {
		fp_name(startup, e);
	}

	// Include slot order, including holes. The table itself lives in the default
	// module, whereas the records can be spread over several other modules.
	PtrMap<Type *, u64> layouts = {};
	map_init(&layouts);
	for_array(i, info->type_info_types_hash_map) {
		TypeInfoPair tt = info->type_info_types_hash_map[i];
		fp_add(startup, tt.hash);
		if (tt.type != nullptr && tt.type != t_invalid) {
			lbModule *m = gen->type_info_modules[i % gen->type_info_modules.count];
			Fingerprint *part = &map_get(&inputs, m)->ordered;
			fp_add(part, i);
			fp_add(part, tt.hash);
			fp_add(part, fp_layout(&layouts, tt.type));
		}
	}
	map_destroy(&layouts);

	// PtrSet grows in the permanent arena. Reuse its backing store across modules.
	PtrSet<DeclInfo *> seen = {};
	ptr_set_init(&seen);
	defer (ptr_set_destroy(&seen));

	Fingerprint debug = fp_init();
	for (lbModule *m : modules) {
		lbFingerprintInputs *input = map_get(&inputs, m);
		lb_fp_write_dependencies(input, &seen);
		array_sort(input->declarations, string_cmp);
		for (String line : input->declarations) {
			fp_add(&input->ordered, line);
			fp_add(&debug, line);
		}
	}
	// Shared debug definitions can be requested by any live module.
	u64 debug_inputs = fp_finish(&debug);
	for (lbModule *m : modules) {
		lbFingerprintInputs *input = map_get(&inputs, m);
		if (m->is_debug_types_module) {
			fp_add(&input->ordered, debug_inputs);
		}
		u64 key = fp_finish(&input->ordered);
		gbString s = gb_string_make(heap_allocator(), "");
		s = gb_string_append_fmt(s, "%016llx\t%.*s\n", cast(unsigned long long)key, LIT(m->file_stem));
		for (String line : input->declarations) {
			s = gb_string_append_length(s, line.text, line.len);
		}
		m->fingerprint = permanent_alloc_item<lbModuleFingerprint>();
		m->fingerprint->manifest = s;
	}
	return true;
}

struct lbFingerprintFiles {
	String manifest;
	String object;
	String ir;
};

gb_internal lbFingerprintFiles lb_fp_files(String base) {
	return {
		concatenate_strings(temporary_allocator(), base, str_lit(".tsv")),
		concatenate_strings(temporary_allocator(), base, str_lit(".obj")),
		concatenate_strings(temporary_allocator(), base, str_lit(".ll")),
	};
}

gb_internal gbFileContents lb_fp_read(String path) {
	return gb_file_read_contents(temporary_allocator(), false, alloc_cstring(temporary_allocator(), path));
}

gb_internal lbFingerprintResult lb_verify_object(lbModule *m, String path, char const *module_ir) {
	TEMPORARY_ALLOCATOR_GUARD();
	gbString manifest = m->fingerprint->manifest;
	String base = concatenate3_strings(temporary_allocator(), build_context.verify_fingerprints_dir, str_lit("/fp-"), m->file_stem);
	lbFingerprintFiles files = lb_fp_files(base);
	auto current = lb_fp_read(path);
	if (current.data == nullptr || current.size == 0) {
		gb_printf_err("Cannot verify object '%.*s'\n", LIT(path));
		return lbFingerprint_Error;
	}

	lbFingerprintResult result = lbFingerprint_New;
	if (gb_file_exists(alloc_cstring(temporary_allocator(), files.manifest))) {
		auto old = lb_fp_read(files.manifest);
		auto reference = lb_fp_read(files.object);
		if (old.data == nullptr || old.size < 16 || reference.data == nullptr || reference.size == 0) {
			gb_printf_err("Incomplete fingerprint baseline '%.*s'\n", LIT(files.manifest));
			return lbFingerprint_Error;
		}
		bool same_key = gb_memcompare(old.data, manifest, 16) == 0;
		bool same_object = current.size == reference.size && gb_memcompare(current.data, reference.data, current.size) == 0;
		if (same_key && same_object) {
			return lbFingerprint_Verified;
		}
		if (same_key) {
			result = lbFingerprint_Missed;
			gb_printf_err("Fingerprint missed a change in '%.*s' (%.16s). Compare '%.*s' with its .actual files\n",
			              LIT(m->file_stem), manifest, LIT(base));
			files = lb_fp_files(concatenate_strings(temporary_allocator(), base, str_lit(".actual")));
		} else {
			result = same_object ? lbFingerprint_Unnecessary : lbFingerprint_Changed;
		}
	}
	if (!cache_write_file(files.ir, module_ir, gb_strlen(module_ir)) ||
	    !cache_write_file(files.object, current.data, current.size) ||
	    !cache_write_file(files.manifest, manifest, gb_string_length(manifest))) {
		gb_printf_err("Cannot write verification files for '%.*s'\n", LIT(base));
		return lbFingerprint_Error;
	}
	return result;
}

gb_internal bool lb_report_fingerprints(lbGenerator *gen) {
	isize counts[lbFingerprint_Count] = {};
	for (auto const &entry : gen->modules) {
		lbModuleFingerprint *fp = entry.value->fingerprint;
		counts[fp->result]++;
		gb_string_free(fp->manifest);
	}
	gb_printf_err("Fingerprints: %td verified, %td changed, %td new, %td unnecessary, %td missed\n",
	              counts[lbFingerprint_Verified], counts[lbFingerprint_Changed], counts[lbFingerprint_New],
	              counts[lbFingerprint_Unnecessary], counts[lbFingerprint_Missed]);
	return counts[lbFingerprint_Error] == 0 && counts[lbFingerprint_Missed] == 0;
}
