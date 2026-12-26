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
	u64                                key;
	Array<u64>                         debug_files;
	PtrMap<LLVMValueRef, Fingerprint>  read_only_decisions;
	gbString                           declarations;
	lbFingerprintResult                result;
};

struct lbFingerprintInputs {
	Fingerprint     ordered;
	Array<Entity *> entities;
};

gb_internal u64 lb_fp_settings(CheckerInfo *info, Array<String> const &args) {
	Fingerprint settings = fp_init();
	fp_add(&settings, build_context.metrics.target_triplet);
	fp_add(&settings, build_context.optimization_level);
	fp_add(&settings, build_context.ODIN_DEBUG);
	fp_add(&settings, build_context.build_mode);
	fp_add(&settings, LLVM_VERSION_MAJOR);

	// #config sites and constant interfaces already fingerprint their resolved values.
	// Only unowned uses have to invalidate every module.
	auto config = array_make<u64>(temporary_allocator());
	FOR_PTR_SET(name, info->global_config_deps) {
		Fingerprint entry = fp_init();
		fp_add(&entry, make_string_c(name));
		fp_add(&entry, *map_get(&build_context.defined_values, name));
		array_add(&config, fp_finish(&entry));
	}
	fp_flush_set(&settings, config);

	for (String arg : args) {
		// Ignore diagnostic and scheduling flags as well as the defines handled above.
		String name = cache_flag_name(arg);
		if (name == "define" ||
		    name == "thread-count" ||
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

gb_internal void lb_fp_read_only_decision(lbModule *m, LLVMValueRef inst, lbReadOnlyDecision kind, bool result) {
	if (m->fingerprint == nullptr) {
		return;
	}

	LLVMValueRef fn = LLVMGetBasicBlockParent(LLVMGetInstructionParent(inst));
	auto &decisions = m->fingerprint->read_only_decisions;
	Fingerprint *h = map_get(&decisions, fn);
	if (h == nullptr) {
		size_t len = 0;
		char const *name = LLVMGetValueName2(fn, &len);
		map_set(&decisions, fn, fp_init());
		h = map_get(&decisions, fn);
		fp_bytes(h, name, len);
	}

	fp_add(h, kind);
	fp_add(h, result);
}

gb_internal String lb_fp_checksum(AstFile *file) {
#if LLVM_VERSION_MAJOR >= 22
	if (build_context.ODIN_DEBUG && file != nullptr) {
		return lb_debug_file_checksum(file);
	}
#endif
	return {};
}

gb_internal void lb_fp_debug_file(lbModule *m, String path, String checksum) {
	Fingerprint source = fp_init();
	fp_add(&source, path);
	fp_add(&source, checksum);
	array_add(&m->fingerprint->debug_files, fp_finish(&source));
}

gb_internal u64 lb_fp_module_key(lbModule *m) {
	lbModuleFingerprint *fp = m->fingerprint;
	if (fp->debug_files.count == 0 && fp->read_only_decisions.count == 0 && m->load_dependencies.count == 0) {
		return fp->key;
	}

	TEMPORARY_ALLOCATOR_GUARD();

	Fingerprint h = fp_init();
	fp_add(&h, fp->key);

	// Changing the resolved path can change the reference even for identical bytes.
	if (m->load_dependencies.count != 0) {
		auto symbols = array_make<String>(temporary_allocator(), 0, m->load_dependencies.count);
		for (lbModule *owner : m->load_dependencies) {
			array_add(&symbols, make_string_c(owner->load_symbol));
		}
		array_sort(symbols, string_cmp);
		fp_add(&h, symbols.count);
		for (String name : symbols) {
			fp_add(&h, name);
		}
	}

	auto procedures = array_make<u64>(temporary_allocator(), 0, fp->read_only_decisions.count);
	for (auto const &entry : fp->read_only_decisions) {
		Fingerprint proc = entry.value;
		array_add(&procedures, fp_finish(&proc));
	}
	fp_sort_hashes(procedures);
	fp_bytes(&h, procedures.data, procedures.count * gb_size_of(u64));

	fp_sort_hashes(fp->debug_files);
	fp_bytes(&h, fp->debug_files.data, fp->debug_files.count * gb_size_of(u64));
	return fp_finish(&h);
}

gb_internal void lb_fp_debug_types(lbDebugTypesPart *part) {
	TEMPORARY_ALLOCATOR_GUARD();

	lbModule *m = part->m;
	Fingerprint h = fp_init();
	fp_add(&h, m->fingerprint->key);

	PtrMap<Type *, u64> layouts = {};
	map_init(&layouts);
	defer (map_destroy(&layouts));

	for (lbDebugNamedType const &type : part->homed) {
		fp_add(&h, type.name);
		fp_add(&h, fp_layout(&layouts, type.type));
		if (type.type == t_typeid) {
			for (TypeInfoPair const &tt : m->info->type_info_types_hash_map) {
				fp_add(&h, tt.hash);
			}
		}
	}

	m->fingerprint->key = fp_finish(&h);
}

struct lbFingerprintWork {
	Array<lbModule *>                       modules;
	PtrMap<lbModule *, lbFingerprintInputs> inputs;
	std::atomic<isize>                      next;
};

gb_internal WORKER_TASK_PROC(lb_fp_modules_worker) {
	auto *work = cast(lbFingerprintWork *)data;

	for (;;) {
		isize i = work->next.fetch_add(1, std::memory_order_relaxed);
		if (i >= work->modules.count) {
			break;
		}

		TEMPORARY_ALLOCATOR_GUARD();

		lbModule *m = work->modules[i];
		lbFingerprintInputs *input = map_get(&work->inputs, m);
		Fingerprint *h = &input->ordered;
		if (m->load_file != nullptr) {
			fp_add(h, m->load_file->data);
			m->fingerprint->key = fp_finish(h);
			continue;
		}
		if (m->is_debug_types_module) {
			m->fingerprint->key = fp_finish(h);
			continue;
		}

		if (build_context.ODIN_DEBUG) {
			AstFile *file = lb_debug_compile_unit_file(m);
			if (file != nullptr) {
				fp_add(h, file->fullpath);
				fp_add(h, lb_fp_checksum(file));
			}
		}

		auto facts = array_make<u64>(temporary_allocator(), 0, input->entities.count);
		auto lines = array_make<String>(temporary_allocator());
		for (Entity *e : input->entities) {
			Fingerprint decl = fp_init();
			if (e->kind == Entity_Constant) {
				i64 value = 0;
				Type *type = lb_debug_constant(e, &value);
				if (type == nullptr) {
					continue;
				}

				fp_name(&decl, e);
				fp_add(&decl, fp_type_id(type));
				fp_add(&decl, value);
			} else {
				fp_add(&decl, e->decl_info->fingerprint->hash);
			}

			String source   = e->file != nullptr ? e->file->fullpath : String{};
			String checksum = lb_fp_checksum(e->file);
			fp_add(&decl, e->token.string);
			fp_add(&decl, source);
			fp_add(&decl, checksum);

			u64 hash = fp_finish(&decl);
			array_add(&facts, hash);
			if (build_context.fingerprint_mode == Fingerprint_Diagnostics) {
				gbString line = gb_string_make_reserve(temporary_allocator(), 20 + e->token.string.len + source.len + checksum.len);
				line = gb_string_append_fmt(line, "%016llx\t%.*s\t%.*s\t%.*s\n",
				                            cast(unsigned long long)hash, LIT(e->token.string), LIT(source), LIT(checksum));
				array_add(&lines, make_string_c(line));
			}
		}

		fp_sort_hashes(facts);
		fp_bytes(h, facts.data, facts.count * gb_size_of(u64));
		m->fingerprint->key = fp_finish(h);

		if (lines.count != 0) {
			array_sort(lines, string_cmp);
			gbString s = gb_string_make(heap_allocator(), "");
			for (String line : lines) {
				s = gb_string_append_length(s, line.text, line.len);
			}
			m->fingerprint->declarations = s;
		}
	}
	return 0;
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

	lbFingerprintWork work = {};
	work.modules = lb_modules_in_order(gen, temporary_allocator());

	auto &modules = work.modules;
	auto &inputs  = work.inputs;
	map_init(&inputs, modules.count);
	defer (map_destroy(&inputs));

	u64 config = lb_fp_settings(gen->info, args);
	for (lbModule *m : modules) {
		lbFingerprintInputs input = {};
		input.ordered            = fp_init();
		input.entities.allocator = temporary_allocator();
		m->fingerprint = permanent_alloc_item<lbModuleFingerprint>();
		m->fingerprint->debug_files.allocator = heap_allocator();
		m->load_dependencies.allocator = heap_allocator();

		fp_add(&input.ordered, config);
		fp_add(&input.ordered, m->file_stem);
		if (m->pkg != nullptr) {
			fp_add(&input.ordered, m->pkg->fullpath);
			DeclInfo *d = m->pkg->decl_info;
			if (d != nullptr && d->fingerprint != nullptr) {
				fp_add(&input.ordered, d->fingerprint->hash);
			}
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
		bool debug_constant = build_context.ODIN_DEBUG &&
		                      e->kind == Entity_Constant &&
		                      (e->scope->flags & ScopeFlag_File) != 0;
		if (!debug_constant && !fp_is_live_declaration(e)) {
			continue;
		}

		lbModule *m = e == table ? main_module : lb_module_of_entity(gen, e, main_module);
		array_add(&map_get(&inputs, m)->entities, e);
	}

	if (build_context.ODIN_DEBUG) {
		for (auto const &entry : builtin_pkg->scope->elements) {
			Entity *e = entry.value;
			if (e != nullptr && e->kind == Entity_Constant && (e->flags & EntityFlag_Used) != 0) {
				lbModule *m = lb_module_of_entity(gen, e, main_module);
				array_add(&map_get(&inputs, m)->entities, e);
			}
		}
	}

	// The existing backend numbers consecutive runs of dynamic initializers globally.
	// Their order and names matter in both the owner and startup code.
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

	// Include slot order, including holes.
	// The table itself lives in the default module, whereas the records can be spread over several other modules.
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

	TaskGroup group = {};
	for (isize i = 0; i < global_thread_pool.threads.count; i++) {
		thread_pool_add_task(&group, lb_fp_modules_worker, &work);
	}
	thread_pool_wait(&group);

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

	lbModuleFingerprint *fp = m->fingerprint;
	gbString manifest = gb_string_make(temporary_allocator(), "");
	manifest = gb_string_append_fmt(manifest, "%016llx\t%.*s\t%016llx\n",
	                                cast(unsigned long long)lb_fp_module_key(m), LIT(m->file_stem),
	                                cast(unsigned long long)fp->key);
	if (fp->declarations != nullptr) {
		manifest = gb_string_append_length(manifest, fp->declarations, gb_string_length(fp->declarations));
	}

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

// One entry per module. The payload is the exact pre-emission bitcode followed by the native object.
// Both are local to this toolchain and target.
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

	fp_add(&h, lb_fp_module_key(m));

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
		array_free(&fp->debug_files);
		array_free(&entry.value->load_dependencies);
		map_destroy(&fp->read_only_decisions);
		if (fp->declarations != nullptr) {
			gb_string_free(fp->declarations);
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
