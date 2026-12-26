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
};

struct lbModuleFingerprint {
	Array<String>       declarations;
	Array<DeclInfo *>   write_roots;
	Fingerprint         ordered;
	String              path;
	gbString            manifest;
	lbFingerprintResult result;
};

gb_internal String lb_fp_file(lbModuleFingerprint *fp, String extension) {
	return concatenate_strings(temporary_allocator(), fp->path, extension);
}

// lb_drop_copies_for_read_only_calls can inspect a callee's entire call graph.
// Only declarations eligible for that optimization need the extra body edges.
// Traverse the checker's dependencies once per affected module, including cycles.
gb_internal bool lb_fp_may_copy(Entity *e) {
	if (e == nullptr || e->kind != Entity_Procedure || build_context.internal_by_reference) {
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

gb_internal void lb_fp_write_dependencies(lbModuleFingerprint *fp, PtrSet<DeclInfo *> *seen) {
	TEMPORARY_ALLOCATOR_GUARD();
	auto work = fp->write_roots;
	fp->write_roots = {};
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
	fp_unordered(&fp->ordered, bodies);
}

gb_internal bool lb_fingerprint_modules(lbGenerator *gen, Array<String> const &args) {
	String dir = build_context.verify_fingerprints_dir;
	if (!path_is_directory(dir) && !check_if_exists_directory_otherwise_create(dir)) {
		gb_printf_err("Cannot create fingerprint directory '%.*s'\n", LIT(dir));
		return false;
	}

	TEMPORARY_ALLOCATOR_GUARD();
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

	u64 config = fp_finish(&settings);
	for (auto const &entry : gen->modules) {
		lbModule *m = entry.value;
		auto *fp = permanent_alloc_item<lbModuleFingerprint>();
		m->fingerprint = fp;
		fp->ordered = fp_init();
		fp->declarations.allocator = temporary_allocator();
		fp->write_roots.allocator = temporary_allocator();
		fp_add(&fp->ordered, config);
		fp_add(&fp->ordered, m->file_stem);
		if (m->pkg != nullptr) {
			fp_add(&fp->ordered, m->pkg->fullpath);
		}
		if (m->file != nullptr) {
			fp_add(&fp->ordered, m->file->fullpath);
		}
		fp->path = concatenate3_strings(permanent_allocator(), dir, str_lit("/fp-"), m->file_stem);
	}

	CheckerInfo *info = gen->info;
	lbModule *main_module = &gen->default_module;
	Entity *table = scope_lookup_current(info->runtime_package->scope, string_interner_insert(str_lit("type_table")));
	for (Entity *e : info->entities) {
		if (!fp_is_live_declaration(e)) {
			continue;
		}
		lbModule *m = e == table ? main_module : lb_module_of_entity(gen, e, main_module);
		DeclInfo *d = e->decl_info;
		bool may_copy = d->fingerprint->has_snapshot_calls || lb_fp_may_copy(e);
		if (!may_copy) {
			FOR_PTR_SET(dep, d->deps) {
				if (dep->min_dep_count.load() != 0 && lb_fp_may_copy(dep)) {
					may_copy = true;
					break;
				}
			}
		}
		if (may_copy) {
			array_add(&m->fingerprint->write_roots, d);
		}
		String source = e->file != nullptr ? e->file->fullpath : String{};
		String checksum = {};
#if LLVM_VERSION_MAJOR >= 22
		if (build_context.ODIN_DEBUG && e->file != nullptr) {
			checksum = lb_debug_file_checksum(e->file);
		}
#endif
		gbString line = gb_string_make_reserve(temporary_allocator(), 20 + e->token.string.len + source.len + checksum.len);
		line = gb_string_append_fmt(line, "%016llx\t%.*s\t%.*s\t%.*s\n", cast(unsigned long long)d->fingerprint->hash,
		                            LIT(e->token.string), LIT(source), LIT(checksum));
		array_add(&m->fingerprint->declarations, make_string_c(line));
	}

	// The existing backend numbers consecutive runs of dynamic initializers
	// globally. Their order and names matter in both the owner and startup code.
	Fingerprint *startup = &main_module->fingerprint->ordered;
	lbModule *previous = nullptr;
	isize run = 0;
	for (DeclInfo *d : info->variable_init_order) {
		Entity *e = d->entity;
		if ((e->scope->flags & ScopeFlag_File) == 0 || e->min_dep_count.load() == 0) {
			continue;
		}
		lbModule *m = e == table ? main_module : lb_module_of_entity(gen, e, main_module);
		fp_name(&m->fingerprint->ordered, e);
		if (d->init_expr != nullptr && !lb_global_variable_has_constant_init(e, d)) {
			if (previous != m) {
				run++;
				previous = m;
			}
			fp_add(&m->fingerprint->ordered, run);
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
	FingerprintContext types = {};
	map_init(&types.layouts);
	for_array(i, info->type_info_types_hash_map) {
		TypeInfoPair tt = info->type_info_types_hash_map[i];
		fp_add(startup, tt.hash);
		if (tt.type != nullptr && tt.type != t_invalid) {
			lbModule *m = gen->type_info_modules[i % gen->type_info_modules.count];
			fp_add(&m->fingerprint->ordered, i);
			fp_add(&m->fingerprint->ordered, tt.hash);
			fp_add(&m->fingerprint->ordered, fp_layout(&types, tt.type));
		}
	}

	map_destroy(&types.layouts);

	// PtrSet grows in the permanent arena. Reuse its backing store across modules.
	PtrSet<DeclInfo *> seen = {};
	ptr_set_init(&seen);
	defer (ptr_set_destroy(&seen));

	auto modules = lb_modules_in_order(gen, temporary_allocator());
	Fingerprint debug = fp_init();
	for (lbModule *m : modules) {
		auto *fp = m->fingerprint;
		lb_fp_write_dependencies(fp, &seen);
		array_sort(fp->declarations, string_cmp);
		for (String line : fp->declarations) {
			fp_add(&fp->ordered, line);
			fp_add(&debug, line);
		}
	}
	// Shared debug definitions can be requested by any live module.
	u64 debug_inputs = fp_finish(&debug);
	for (lbModule *m : modules) {
		auto *fp = m->fingerprint;
		if (m->is_debug_types_module) {
			fp_add(&fp->ordered, debug_inputs);
		}
		u64 key = fp_finish(&fp->ordered);
		gbString s = gb_string_make(heap_allocator(), "");
		s = gb_string_append_fmt(s, "%016llx\t%.*s\n", cast(unsigned long long)key, LIT(m->file_stem));
		for (String line : fp->declarations) {
			s = gb_string_append_length(s, line.text, line.len);
		}
		fp->declarations = {};
		fp->manifest = s;
	}
	return true;
}

gb_internal lbFingerprintResult lb_verify_object(lbModule *m, String path, char const *module_ir) {
	TEMPORARY_ALLOCATOR_GUARD();
	lbModuleFingerprint *fp = m->fingerprint;
	lbFingerprintResult result = lbFingerprint_New;
	String meta = lb_fp_file(fp, str_lit(".tsv"));
	String obj = lb_fp_file(fp, str_lit(".obj"));
	String ir = lb_fp_file(fp, str_lit(".ll"));
	auto read = [](String p) -> gbFileContents {
		return gb_file_read_contents(heap_allocator(), false, alloc_cstring(temporary_allocator(), p));
	};
	auto current = read(path);
	if (current.data == nullptr || current.size == 0) {
		gb_printf_err("Cannot verify object '%.*s'\n", LIT(path));
		return lbFingerprint_Error;
	}
	defer (gb_file_free_contents(&current));
	if (gb_file_exists(alloc_cstring(temporary_allocator(), meta))) {
		auto old = read(meta);
		auto reference = read(obj);
		defer (gb_file_free_contents(&old));
		defer (gb_file_free_contents(&reference));
		if (old.data == nullptr || old.size < 16 || reference.data == nullptr || reference.size == 0) {
			gb_printf_err("Incomplete fingerprint baseline '%.*s'\n", LIT(meta));
			return lbFingerprint_Error;
		}
		bool same_key = gb_memcompare(old.data, fp->manifest, 16) == 0;
		bool same_object = current.size == reference.size && gb_memcompare(current.data, reference.data, current.size) == 0;
		if (same_key && same_object) {
			return lbFingerprint_Verified;
		}
		if (same_key) {
			result = lbFingerprint_Missed;
			gb_printf_err("Fingerprint missed a change in '%.*s' (%.16s). Compare '%.*s' with its .actual files\n",
			              LIT(m->file_stem), fp->manifest, LIT(fp->path));
			meta = lb_fp_file(fp, str_lit(".actual.tsv"));
			obj = lb_fp_file(fp, str_lit(".actual.obj"));
			ir = lb_fp_file(fp, str_lit(".actual.ll"));
		} else if (same_object) {
			result = lbFingerprint_Unnecessary;
		} else {
			result = lbFingerprint_Changed;
		}
	}
	if (!cache_write_file(ir, module_ir, gb_strlen(module_ir)) ||
	    !cache_write_file(obj, current.data, current.size) ||
	    !cache_write_file(meta, fp->manifest, gb_string_length(fp->manifest))) {
		gb_printf_err("Cannot write verification files for '%.*s'\n", LIT(fp->path));
		return lbFingerprint_Error;
	}
	return result;
}

gb_internal bool lb_report_fingerprints(lbGenerator *gen) {
	isize verified = 0, changed = 0, fresh = 0, unnecessary = 0, missed = 0;
	bool ok = true;
	for (auto const &entry : gen->modules) {
		lbModuleFingerprint *fp = entry.value->fingerprint;
		gb_string_free(fp->manifest);
		switch (fp->result) {
		case lbFingerprint_Empty:       break;
		case lbFingerprint_Verified:    verified++; break;
		case lbFingerprint_Changed:     changed++; break;
		case lbFingerprint_New:         fresh++; break;
		case lbFingerprint_Unnecessary: unnecessary++; break;
		case lbFingerprint_Missed:      missed++; break;
		case lbFingerprint_Error:       ok = false; break;
		}
	}
	gb_printf_err("Fingerprints: %td verified, %td changed, %td new, %td unnecessary, %td missed\n",
	              verified, changed, fresh, unnecessary, missed);
	return ok && missed == 0;
}
