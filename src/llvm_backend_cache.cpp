// Both diagnostics and object reuse start with the same pre-IR module key.
enum lbFingerprintResult {
	lbFingerprint_Empty,
	lbFingerprint_Verified,
	lbFingerprint_Changed,
	lbFingerprint_New,
	lbFingerprint_Unnecessary,
	lbFingerprint_Missed,
	lbFingerprint_Error,
	lbFingerprint_Reused,
	lbFingerprint_Generated,
	lbFingerprint_IRChanged,
	lbFingerprint_COUNT,
};

struct lbModuleFingerprint {
	u64                 key;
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
		String name = cache_flag_name(arg);
		if (name == "thread-count" ||
		    name == "internal-shuffle-global-entities" ||
		    name == "internal-verify-fingerprints" ||
		    name == "internal-object-cache" ||
		    name == "internal-verify-object-cache" ||
		    name == "out" ||
		    name == "keep-temp-files") {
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
		if (p->kind == Entity_Variable &&
		    (p->flags & EntityFlag_ByPtr) == 0 &&
		    type_size_of(p->type) > 16) {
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
			if (e->kind == Entity_Procedure &&
			    e->decl_info != nullptr &&
			    e->min_dep_count.load() != 0 &&
			    !e->Procedure.is_foreign) {
				array_add(&work, e->decl_info);
			}
		}
	}

	fp_flush_set(&inputs->ordered, bodies);
}

gb_internal String lb_fp_declaration_line(Entity *e) {
	String source   = e->file != nullptr ? e->file->fullpath : String{};
	String checksum = {};
#if LLVM_VERSION_MAJOR >= 22
	if (build_context.ODIN_DEBUG && e->file != nullptr) {
		checksum = lb_debug_file_checksum(e->file);
	}
#endif

	gbString line = gb_string_make_reserve(temporary_allocator(), 20 + e->token.string.len + source.len + checksum.len);
	line = gb_string_append_fmt(line, "%016llx\t%.*s\t%.*s\t%.*s\n",
	                            cast(unsigned long long)e->decl_info->fingerprint->hash,
	                            LIT(e->token.string), LIT(source), LIT(checksum));
	return make_string_c(line);
}

gb_internal bool lb_fingerprint_modules(lbGenerator *gen, Array<String> const &args) {
	String &dir = build_context.fingerprint_dir;
	if (dir.len == 0 && build_context.fingerprint_mode != Fingerprint_Diagnostics) {
		dir = concatenate_strings(permanent_allocator(), cache_base_directory(), str_lit("/objects"));
	}

	if (!check_if_exists_directory_otherwise_create(dir) && !path_is_directory(dir)) {
		gb_printf_err("Cannot create fingerprint or object cache directory '%.*s'\n", LIT(dir));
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
		input.ordered                = fp_init();
		input.declarations.allocator = temporary_allocator();
		input.write_roots.allocator  = temporary_allocator();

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

	CheckerInfo *info        = gen->info;
	lbModule    *main_module = &gen->default_module;
	Entity      *table       = scope_lookup_current(info->runtime_package->scope, string_interner_insert(str_lit("type_table")));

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
	Fingerprint *startup  = &map_get(&inputs, main_module)->ordered;
	lbModule    *previous = nullptr;
	isize        run      = 0;

	for (DeclInfo *d : info->variable_init_order) {
		Entity *e = d->entity;
		if ((e->scope->flags & ScopeFlag_File) == 0 || e->min_dep_count.load() == 0) {
			continue;
		}

		lbModule    *m     = e == table ? main_module : lb_module_of_entity(gen, e, main_module);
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
			lbModule    *m    = gen->type_info_modules[i % gen->type_info_modules.count];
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

		m->fingerprint      = permanent_alloc_item<lbModuleFingerprint>();
		m->fingerprint->key = fp_finish(&input->ordered);

		if (build_context.fingerprint_mode != Fingerprint_Diagnostics) {
			continue;
		}

		gbString s = gb_string_make(heap_allocator(), "");
		s = gb_string_append_fmt(s, "%016llx\t%.*s\n", cast(unsigned long long)m->fingerprint->key, LIT(m->file_stem));
		for (String line : input->declarations) {
			s = gb_string_append_length(s, line.text, line.len);
		}

		m->fingerprint->manifest = s;
	}

	return true;
}

// Diagnostic baselines keep the manifest, IR and object for inspection.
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

gb_internal lbFingerprintResult lb_verify_object(lbModule *m, char const *module_ir) {
	String path = m->object_path;
	TEMPORARY_ALLOCATOR_GUARD();

	gbString manifest = m->fingerprint->manifest;
	String   base     = concatenate3_strings(temporary_allocator(), build_context.fingerprint_dir,
	                                         str_lit("/fp-"), m->file_stem);
	lbFingerprintFiles files = lb_fp_files(base);

	String current = cache_read_file(path);
	if (current.len == 0) {
		gb_printf_err("Cannot verify object '%.*s'\n", LIT(path));
		return lbFingerprint_Error;
	}

	lbFingerprintResult result = lbFingerprint_New;
	if (gb_file_exists(alloc_cstring(temporary_allocator(), files.manifest))) {
		String old       = cache_read_file(files.manifest);
		String reference = cache_read_file(files.object);
		if (old.len < 16 || reference.len == 0) {
			gb_printf_err("Incomplete fingerprint baseline '%.*s'\n", LIT(files.manifest));
			return lbFingerprint_Error;
		}

		bool same_key    = gb_memcompare(old.text, manifest, 16) == 0;
		bool same_object = current == reference;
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
	    !cache_write_file(files.object, current.text, current.len) ||
	    !cache_write_file(files.manifest, manifest, gb_string_length(manifest))) {
		gb_printf_err("Cannot write verification files for '%.*s'\n", LIT(base));
		return lbFingerprint_Error;
	}

	return result;
}

gb_internal bool lb_emit_diagnostic_object(lbModule *m) {
	// Emission can mutate the module. Capture the IR first.
	char *ir = LLVMPrintModuleToString(m->mod);
	defer (LLVMDisposeMessage(ir));

	if (!lb_emit_llvm_file(m)) {
		return false;
	}

	if (ir == nullptr) {
		gb_printf_err("Cannot capture LLVM IR for '%.*s'\n", LIT(m->file_stem));
		m->fingerprint->result = lbFingerprint_Error;
	} else {
		m->fingerprint->result = lb_verify_object(m, ir);
	}

	return true;
}

// One entry per module. The payload is the exact pre-emission bitcode followed
// by the native object. Both are local to this toolchain and target.
struct lbObjectHeader {
	u64 key;
	u64 bitcode_size;
	u64 checksum;
};

gb_internal u64 lb_object_key(lbModule *m) {
	Fingerprint h = fp_init();
	fp_add(&h, str_lit("odin-object-v1"));
	fp_add(&h, ODIN_VERSION);
#ifdef GIT_SHA
	fp_add(&h, str_lit(GIT_SHA));
#endif

	unsigned major, minor, patch;
	LLVMGetVersion(&major, &minor, &patch);
	fp_add(&h, major);
	fp_add(&h, minor);
	fp_add(&h, patch);

	fp_add(&h, m->gen->target_cpu);
	fp_add(&h, m->gen->tune_cpu);
	fp_add(&h, m->gen->target_features);
	fp_add(&h, get_reloc_mode());

	fp_add(&h, m->fingerprint->key);

	return fp_finish(&h);
}

gb_internal u64 lb_object_checksum(u64 key, String bitcode, String object) {
	Fingerprint h = fp_init();
	fp_add(&h, key);
	fp_add(&h, bitcode);
	fp_add(&h, object);
	return fp_finish(&h);
}

gb_internal bool lb_object_store(String path, u64 key, String bitcode, String object) {
	lbObjectHeader header  = {key, cast(u64)bitcode.len, lb_object_checksum(key, bitcode, object)};
	String         parts[] = {make_string(cast(u8 *)&header, gb_size_of(header)), bitcode, object};

	return file_write_atomic(path, parts, gb_count_of(parts));
}

gb_internal String lb_object_lookup(String path, u64 key, String bitcode, lbFingerprintResult *result) {
	String         entry  = cache_read_file(path);
	lbObjectHeader header = {};
	isize          offset = gb_size_of(header);
	if (entry.len <= offset) {
		return {};
	}

	gb_memcopy(&header, entry.text, offset);
	if (header.key != key || header.bitcode_size >= cast(u64)(entry.len-offset)) {
		return {};
	}

	String old_ir = make_string(entry.text + offset, cast(isize)header.bitcode_size);
	String object = substring(entry, offset + old_ir.len, entry.len);
	if (header.checksum != lb_object_checksum(key, old_ir, object)) {
		if (build_context.fingerprint_mode == Fingerprint_VerifyObjects) {
			gb_printf_err("Corrupt object cache entry '%.*s'\n", LIT(path));
			*result = lbFingerprint_Error;
		}
		return {};
	}

	// A semantic dependency may still be missing. Stage 3 has the final LLVM
	// module available, so require an exact match before trusting a prediction.
	if (old_ir != bitcode) {
		*result = lbFingerprint_IRChanged;
		return {};
	}

	return object;
}

// Report verification failures across all workers before linking.
gb_internal bool lb_emit_cached_object(lbModule *m) {
	TEMPORARY_ALLOCATOR_GUARD();

	lbModuleFingerprint *fp = m->fingerprint;
	fp->result = lbFingerprint_Generated;

	LLVMMemoryBufferRef buffer = LLVMWriteBitcodeToMemoryBuffer(m->mod);
	defer (LLVMDisposeMemoryBuffer(buffer));

	String bitcode = make_string(cast(u8 const *)LLVMGetBufferStart(buffer), cast(isize)LLVMGetBufferSize(buffer));

	u64 key = lb_object_key(m);

	String cache  = concatenate4_strings(temporary_allocator(), build_context.fingerprint_dir,
	                                     str_lit("/object-"), m->file_stem, str_lit(".odinc"));
	String cached = lb_object_lookup(cache, key, bitcode, &fp->result);

	if (cached.len > 0 && build_context.fingerprint_mode == Fingerprint_ReuseObjects) {
		if (file_write_parts(cast(char const *)m->object_path.text, &cached, 1)) {
			fp->result = lbFingerprint_Reused;
			return true;
		}

		// Let LLVM report output errors on the normal emission path.
		cached = {};
	}

	if (!lb_emit_llvm_file(m)) {
		return false;
	}

	if (fp->result == lbFingerprint_Error) {
		return true;
	}

	String fresh = cache_read_file(m->object_path);
	if (fresh.len == 0) {
		gb_printf_err("Cannot read generated object '%.*s'\n", LIT(m->object_path));
		fp->result = lbFingerprint_Error;
	} else if (cached.len > 0) {
		if (cached == fresh) {
			fp->result = lbFingerprint_Verified;
		} else {
			gb_printf_err("Object cache mismatch in '%.*s' for '%.*s'\n", LIT(m->file_stem), LIT(cache));
			fp->result = lbFingerprint_Missed;
		}
	} else if (!lb_object_store(cache, key, bitcode, fresh)) {
		// Another compiler may already have published the same entry.
		lbFingerprintResult other = {};
		if (lb_object_lookup(cache, key, bitcode, &other) != fresh) {
			gb_printf_err("Cannot write object cache entry '%.*s'\n", LIT(cache));
			fp->result = lbFingerprint_Error;
		}
	}

	return true;
}

gb_internal bool lb_report_fingerprints(lbGenerator *gen) {
	isize counts[lbFingerprint_COUNT] = {};
	for (auto const &entry : gen->modules) {
		lbModuleFingerprint *fp = entry.value->fingerprint;
		counts[fp->result]++;
		if (fp->manifest != nullptr) {
			gb_string_free(fp->manifest);
		}
	}

	if (build_context.fingerprint_mode != Fingerprint_Diagnostics) {
		gb_printf_err("Object cache: %td reused, %td generated, %td verified, %td IR changes, %td missed, %td errors\n",
		              counts[lbFingerprint_Reused], gen->output_object_paths.count - counts[lbFingerprint_Reused],
		              counts[lbFingerprint_Verified], counts[lbFingerprint_IRChanged],
		              counts[lbFingerprint_Missed], counts[lbFingerprint_Error]);
	} else {
		gb_printf_err("Fingerprints: %td verified, %td changed, %td new, %td unnecessary, %td missed\n",
		              counts[lbFingerprint_Verified], counts[lbFingerprint_Changed], counts[lbFingerprint_New],
		              counts[lbFingerprint_Unnecessary], counts[lbFingerprint_Missed]);
	}

	return counts[lbFingerprint_Error] == 0 && counts[lbFingerprint_Missed] == 0;
}
