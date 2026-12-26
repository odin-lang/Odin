gb_internal void lb_add_debug_local_variable(lbProcedure *p, LLVMValueRef ptr, Type *type, Token const &token);
gb_internal LLVMValueRef llvm_const_string_internal(lbModule *m, Type *t, LLVMValueRef data, LLVMValueRef len);
gb_internal LLVMRelocMode get_reloc_mode();

gb_global Entity *lb_global_type_info_data_entity   = {};

gb_global isize lb_global_type_info_data_index           = 0;

// A backend worker must not end the process: its siblings are still inside LLVM, and tearing the
// process down under them is what turns a reported error into a crash. A failing worker records the
// failure and returns; the driver exits once the pool has drained. Work stealing can run a task on
// the main thread, so this must not depend on which thread is executing
gb_global std::atomic<bool> lb_worker_failure;

gb_internal void lb_record_worker_failure(void) {
	lb_worker_failure.store(true, std::memory_order_release);
}

gb_internal void lb_exit_if_worker_failed(void) {
	if (lb_worker_failure.load(std::memory_order_acquire)) {
		exit_with_errors();
	}
}

// Without a handler installed, LLVM prints an error of its own and calls exit(1) from whichever
// thread it is on.
gb_internal void lb_llvm_diagnostic_handler(LLVMDiagnosticInfoRef di, void *) {
	char *description = LLVMGetDiagInfoDescription(di);
	defer (LLVMDisposeMessage(description));

	switch (LLVMGetDiagInfoSeverity(di)) {
	case LLVMDSError:
		gb_printf_err("LLVM Error: %s\n", description);
		lb_record_worker_failure();
		break;
	case LLVMDSWarning:
		gb_printf_err("LLVM Warning: %s\n", description);
		break;
	default:
		break;
	}
}

gb_internal WORKER_TASK_PROC(lb_init_module_worker_proc) {
	lbModule *m = cast(lbModule *)data;
	Checker *c = m->checker;
	m->info = &c->info;

	String name = build_context.build_paths[BuildPath_Output].name;
	gbString module_name = gb_string_make(heap_allocator(), "");
	module_name = gb_string_append_length(module_name, name.text, name.len);

	if (!USE_SEPARATE_MODULES) {
		// ignore suffixes
	} else if (m->file) {
		if (gb_string_length(module_name)) {
			module_name = gb_string_appendc(module_name, "-");
		}
		if (m->pkg) {
			module_name = gb_string_append_length(module_name, m->pkg->name.text, m->pkg->name.len);
			module_name = gb_string_appendc(module_name, "-");
		}
		String filename = filename_from_path(m->file->filename);
		module_name = gb_string_append_length(module_name, filename.text, filename.len);
	} else if (m->pkg) {
		if (gb_string_length(module_name)) {
			module_name = gb_string_appendc(module_name, "-");
		}
		module_name = gb_string_append_length(module_name, m->pkg->name.text, m->pkg->name.len);
	} else {
		if (gb_string_length(module_name)) {
			module_name = gb_string_appendc(module_name, "-");
		}
		module_name = gb_string_appendc(module_name, "builtin");
	}
	if (m->polymorphic_module == m) {
		if (gb_string_length(module_name)) {
			module_name = gb_string_appendc(module_name, "-");
		}
		module_name = gb_string_appendc(module_name, "$parapoly");
	}
	if (m->load_file != nullptr) {
		String path = m->load_file->path;
		u64 id = fnv64a(path.text, path.len);
		gbString symbol = gb_string_make(permanent_allocator(), "__odin_load$");
		m->load_symbol = gb_string_append_fmt(symbol, "%016llx", cast(unsigned long long)id);
		module_name = gb_string_append_fmt(module_name, "$load$%016llx", cast(unsigned long long)id);
	}
	if (m->is_debug_types_module) {
		module_name = gb_string_appendc(module_name, "$debug_types");
	}
	if (m->split_part > 0) {
		module_name = gb_string_append_fmt(module_name, "$%d", m->split_part);
	}

	m->module_name = module_name;
	return 0;
}

gb_internal WORKER_TASK_PROC(lb_init_module_context) {
	lbModule *m = cast(lbModule *)data;
	Checker  *c = m->checker;
	GB_ASSERT(!m->cached);
	m->ctx = LLVMContextCreate();
	lb_metadata_kind(m, ODIN_METADATA_IS_PACKED);
	lb_metadata_kind(m, ODIN_METADATA_MIN_ALIGN);
	lb_metadata_kind(m, ODIN_METADATA_MAX_ALIGN);
	lb_metadata_kind(m, ODIN_METADATA_CALL_TEMP);
	lb_metadata_kind(m, str_lit("nontemporal"));
	LLVMContextSetDiagnosticHandler(m->ctx, lb_llvm_diagnostic_handler, nullptr);
	m->mod = LLVMModuleCreateWithNameInContext(m->module_name, m->ctx);
	// m->debug_builder = nullptr;
	if (build_context.no_plt) {
		LLVMAddModuleFlag(m->mod,
			LLVMModuleFlagBehaviorWarning,
			"RtLibUseGOT", 11,
			LLVMValueAsMetadata(LLVMConstInt(LLVMInt32TypeInContext(m->ctx), 1, true)));
	}

	LLVMAddModuleFlag(m->mod,
		LLVMModuleFlagBehaviorWarning,
		"PIC Level", 9,
		LLVMValueAsMetadata(LLVMConstInt(LLVMInt32TypeInContext(m->ctx), get_reloc_mode(), true)));

	if (build_context.ODIN_DEBUG && m->load_file == nullptr) {
		enum {DEBUG_METADATA_VERSION = 3};

		LLVMMetadataRef debug_ref = LLVMValueAsMetadata(LLVMConstInt(LLVMInt32TypeInContext(m->ctx), DEBUG_METADATA_VERSION, true));
		LLVMAddModuleFlag(m->mod, LLVMModuleFlagBehaviorWarning, "Debug Info Version", 18, debug_ref);

		switch (build_context.metrics.os) {
		case TargetOs_windows:
			LLVMAddModuleFlag(m->mod,
				LLVMModuleFlagBehaviorWarning,
				"CodeView", 8,
				LLVMValueAsMetadata(LLVMConstInt(LLVMInt32TypeInContext(m->ctx), 1, true)));
			break;

		case TargetOs_uefi:
			LLVMAddModuleFlag(m->mod,
				LLVMModuleFlagBehaviorWarning,
				"CodeView", 8,
				LLVMValueAsMetadata(LLVMConstInt(LLVMInt32TypeInContext(m->ctx), 1, true)));
			LLVMAddModuleFlag(m->mod,
				LLVMModuleFlagBehaviorWarning,
				"Dwarf Version", 13,
				LLVMValueAsMetadata(LLVMConstInt(LLVMInt32TypeInContext(m->ctx), 5, true)));
			break;

		case TargetOs_darwin:
		case TargetOs_linux:
			// NOTE: other targets keep LLVM's default, DWARF 4
			LLVMAddModuleFlag(m->mod,
				LLVMModuleFlagBehaviorWarning,
				"Dwarf Version", 13,
				LLVMValueAsMetadata(LLVMConstInt(LLVMInt32TypeInContext(m->ctx), 5, true)));
			break;
		}
		m->debug_builder = LLVMCreateDIBuilder(m->mod);
	}

	gbAllocator a = heap_allocator();
	map_init(&m->types);
	map_init(&m->func_raw_types);
	map_init(&m->struct_field_remapping);
	map_init(&m->values);
	map_init(&m->soa_values);
	string_map_init(&m->members);
	string_map_init(&m->procedures);
	string_map_init(&m->const_strings);
	string16_map_init(&m->const_string16s);
	map_init(&m->function_type_map);
	string_map_init(&m->gen_procs);
	if (USE_SEPARATE_MODULES) {
		mpsc_init(&m->procedures_to_generate, a);
		map_init(&m->procedure_values,               1<<11);
		array_init(&m->generated_procedures,   a, 0, 1<<10);
	} else {
		mpsc_init(&m->procedures_to_generate, a);
		map_init(&m->procedure_values,               c->info.all_procedures.count*2);
		array_init(&m->generated_procedures,   a, 0, c->info.all_procedures.count*2);
	}


	array_init(&m->global_procedures_to_create, a, 0, 1024);
	array_init(&m->global_types_to_create, a, 0, 1024);
	array_init(&m->global_variables, a);
	map_init(&m->debug_values);
	array_init(&m->debug_type_frames, a);

	string_map_init(&m->objc_classes);
	string_map_init(&m->objc_selectors);
	string_map_init(&m->objc_ivars);

	map_init(&m->map_info_map, 0);
	map_init(&m->map_cell_info_map, 0);
	map_init(&m->soa_field_sizes_map, 0);
	map_init(&m->exact_value_compound_literal_addr_map, 1024);

	array_init(&m->pad_types,   heap_allocator());
	array_init(&m->kept_copies,    heap_allocator());
	array_init(&m->call_temps,     heap_allocator());
	array_init(&m->snapshot_calls, heap_allocator());


	m->const_dummy_builder = LLVMCreateBuilderInContext(m->ctx);

	return 0;
}

gb_internal void lb_init_module(lbModule *m, bool do_threading) {
	if (do_threading) {
		thread_pool_add_task(lb_init_module_worker_proc, m);
	} else {
		lb_init_module_worker_proc(m);
	}
}

gb_internal i64 lb_estimate_file_code_sizes(CheckerInfo *info, PtrMap<AstFile *, i64> *sizes) {
	i64 total = 0;
	for (Entity *e : info->entities) {
		if (e->file == nullptr || e->min_dep_count.load(std::memory_order_relaxed) == 0) {
			continue;
		}
		if (e->scope == nullptr || (e->scope->flags & ScopeFlag_File) == 0) {
			continue;
		}
		DeclInfo *d = e->decl_info;
		Ast *code = nullptr;
		if (e->kind == Entity_Procedure) {
			if (d != nullptr && d->proc_lit != nullptr && d->proc_lit->kind == Ast_ProcLit) {
				code = d->proc_lit->ProcLit.body;
			}
		} else if (e->kind == Entity_Variable) {
			if (d != nullptr) {
				code = d->init_expr;
			}
		}
		if (code == nullptr) {
			continue;
		}
		i64 size = gb_max(cast(i64)(ast_end_token(code).pos.offset - ast_token(code).pos.offset), 1);
		i64 *found = map_get(sizes, e->file);
		if (found) {
			*found += size;
		} else {
			map_set(sizes, e->file, size);
		}
		total += size;
	}
	return total;
}

gb_internal void lb_split_package_into_modules(lbGenerator *gen, Checker *c, AstPackage *pkg, PtrMap<AstFile *, i64> *file_sizes, i64 share, bool do_threading) {
	i64 pkg_size = 0;
	for (AstFile *f : pkg->files) {
		i64 *size = map_get(file_sizes, f);
		pkg_size += size ? *size : 0;
	}
	if (pkg_size <= share + share/2) {
		return;
	}

	auto files = array_make<AstFile *>(heap_allocator(), 0, pkg->files.count);
	defer (array_free(&files));
	for (AstFile *f : pkg->files) {
		array_add(&files, f);
	}
	array_sort(files, [](void const *a, void const *b) -> int {
		return string_compare((*cast(AstFile **)a)->fullpath, (*cast(AstFile **)b)->fullpath);
	});

	i64 group_count = (pkg_size + share - 1) / share;
	i64 group_size_target = pkg_size / group_count;

	lbModule *group = nullptr;
	i64 group_size = 0;
	for (AstFile *f : files) {
		if (group == nullptr || group_size >= group_size_target) {
			group = permanent_alloc_item<lbModule>();
			group->file    = f;
			group->pkg     = pkg;
			group->gen     = gen;
			group->checker = c;
			map_set(&gen->modules, cast(void *)group, group);
			lb_init_module(group, do_threading);

			if (LLVM_WEAK_MONOMORPHIZATION) {
				auto pm = permanent_alloc_item<lbModule>();
				pm->file    = f;
				pm->pkg     = pkg;
				pm->gen     = gen;
				pm->checker = c;
				group->polymorphic_module = pm;
				pm->polymorphic_module    = pm;
				map_set(&gen->modules, cast(void *)pm, pm);
				lb_init_module(pm, do_threading);
			}
			group_size = 0;
		}
		map_set(&gen->file_modules, f, group);
		i64 *size = map_get(file_sizes, f);
		group_size += size ? *size : 0;
	}
}

gb_internal lbModule *lb_module_of_file(lbGenerator *gen, AstFile *file) {
	lbModule **found = map_get(&gen->modules, cast(void *)file);
	if (found == nullptr) {
		found = map_get(&gen->file_modules, file);
	}
	if (found == nullptr && file->pkg != nullptr) {
		found = map_get(&gen->modules, cast(void *)file->pkg);
	}
	return found ? *found : &gen->default_module;
}

gb_internal GB_COMPARE_PROC(llvm_global_entity_cmp);

struct lbInstanceSize {
	Entity *e;
	i64     size;
};

gb_internal void lb_split_instances_into_modules(lbGenerator *gen, Checker *c, PtrMap<AstFile *, i64> *file_sizes, i64 share, bool do_threading) {
	PtrMap<lbModule *, i64> module_sizes = {};
	map_init(&module_sizes);
	defer (map_destroy(&module_sizes));
	for (auto const &entry : gen->info->packages) {
		for (AstFile *f : entry.value->files) {
			i64 *size = map_get(file_sizes, f);
			lbModule *m = lb_module_of_file(gen, f);
			i64 *total = map_get(&module_sizes, m);
			if (total) {
				*total += size ? *size : 0;
			} else {
				map_set(&module_sizes, m, size ? *size : 0);
			}
		}
	}

	PtrMap<lbModule *, isize> module_instances = {};
	map_init(&module_instances);
	defer (map_destroy(&module_instances));
	auto instances = array_make<Array<lbInstanceSize>>(heap_allocator());
	defer ({
		for (auto &list : instances) {
			array_free(&list);
		}
		array_free(&instances);
	});
	auto modules = array_make<lbModule *>(heap_allocator());
	defer (array_free(&modules));

	for (Entity *e : gen->info->entities) {
		if (e->kind != Entity_Procedure || !e->Procedure.generated_from_polymorphic || e->file == nullptr ||
		    e->min_dep_count.load(std::memory_order_relaxed) == 0) {
			continue;
		}
		if (e->scope == nullptr || (e->scope->flags & ScopeFlag_File) == 0) {
			continue;
		}
		DeclInfo *d = e->decl_info;
		if (d == nullptr || d->proc_lit == nullptr || d->proc_lit->kind != Ast_ProcLit || d->proc_lit->ProcLit.body == nullptr) {
			continue;
		}
		lbModule *m = lb_module_of_file(gen, e->file);
		i64 *total = map_get(&module_sizes, m);
		if (total == nullptr || *total <= share + share/2) {
			continue;
		}
		Ast *body = d->proc_lit->ProcLit.body;
		i64 size = gb_max(cast(i64)(ast_end_token(body).pos.offset - ast_token(body).pos.offset), 1);

		isize *index = map_get(&module_instances, m);
		if (index == nullptr) {
			map_set(&module_instances, m, instances.count);
			array_add(&instances, array_make<lbInstanceSize>(heap_allocator()));
			array_add(&modules, m);
			index = map_get(&module_instances, m);
		}
		array_add(&instances[*index], lbInstanceSize{e, size});
	}

	for_array(i, modules) {
		lbModule *m = modules[i];
		auto &list = instances[i];
		i64 total = *map_get(&module_sizes, m);
		i64 instances_size = 0;
		for (auto const &inst : list) {
			instances_size += inst.size;
		}

		isize part_count = cast(isize)((total + share - 1) / share);
		if (part_count < 2) {
			continue;
		}
		array_sort(list, [](void const *a, void const *b) -> int {
			lbInstanceSize const *x = cast(lbInstanceSize const *)a;
			lbInstanceSize const *y = cast(lbInstanceSize const *)b;
			if (x->size != y->size) {
				return x->size > y->size ? -1 : +1;
			}
			return llvm_global_entity_cmp(&x->e, &y->e);
		});

		auto parts = array_make<lbModule *>(heap_allocator(), part_count);
		auto loads = array_make<i64>(heap_allocator(), part_count);
		defer (array_free(&parts));
		defer (array_free(&loads));
		parts[0] = m;
		loads[0] = gb_max(total - instances_size, 0);
		for (isize k = 1; k < part_count; k++) {
			lbModule *pm = permanent_alloc_item<lbModule>();
			pm->file       = m->file;
			pm->pkg        = m->pkg;
			pm->gen        = gen;
			pm->checker    = c;
			pm->split_part = cast(i32)k;
			map_set(&gen->modules, cast(void *)pm, pm);
			lb_init_module(pm, do_threading);
			parts[k] = pm;
		}

		for (auto const &inst : list) {
			isize best = 0;
			for (isize k = 1; k < part_count; k++) {
				if (loads[k] < loads[best]) {
					best = k;
				}
			}
			loads[best] += inst.size;
			if (best != 0) {
				inst.e->decl_info->proc->code_gen_module.store(parts[best], std::memory_order_relaxed);
			}
		}
	}
}

gb_internal void lb_set_module_file_stems(lbGenerator *gen) {
	auto &modules = gen->all_modules;

	StringSet taken = {};
	string_set_init(&taken, modules.count);
	defer (string_set_destroy(&taken));

	for (lbModule *m : modules) {
		String name = make_string_c(m->module_name);
		String stem = name;
		for (isize n = 2; /**/; n++) {
			String key = copy_string(permanent_allocator(), stem);
			string_to_lower(&key);
			if (!string_set_update(&taken, key)) {
				break;
			}
			gbString numbered = gb_string_make_length(heap_allocator(), name.text, name.len);
			numbered = gb_string_append_fmt(numbered, "-%td", n);
			stem = copy_string(permanent_allocator(), make_string(cast(u8 *)numbered, gb_string_length(numbered)));
			gb_string_free(numbered);
		}
		m->file_stem = stem;
		if (m->load_file != nullptr && stem.len > name.len) {
			m->load_symbol = gb_string_append_length(m->load_symbol, stem.text+name.len, stem.len-name.len);
		}
	}
}

#if LLVM_VERSION_MAJOR >= 22
gb_internal WORKER_TASK_PROC(lb_debug_file_checksum_worker_proc);
#endif

gb_global isize const LB_LOAD_MODULE_MIN_SIZE = gb_megabytes(1);

gb_internal bool lb_init_generator(lbGenerator *gen, Checker *c) {
	if (global_error_collector.count != 0) {
		return false;
	}
	global_types_are_complete.store(true);

	isize tc = c->parser->total_token_count;
	if (tc < 2) {
		return false;
	}

	isize thread_count = gb_max(build_context.thread_count, 1);
	isize worker_count = thread_count-1;
	bool do_threading = !!(LLVMIsMultithreaded() && USE_SEPARATE_MODULES && MULTITHREAD_OBJECT_GENERATION && worker_count > 0);

	String init_fullpath = c->parser->init_fullpath;
	linker_data_init(gen, &c->info, init_fullpath);

	gen->info = &c->info;

	map_init(&gen->modules, gen->info->packages.count*2);
	map_init(&gen->modules_through_ctx, gen->info->packages.count*2);
	map_init(&gen->file_modules);
	array_init(&gen->global_init_procedures, heap_allocator());

	if (USE_SEPARATE_MODULES) {
		bool module_per_file = build_context.module_per_file && (build_context.optimization_level <= 0 || build_context.lto_kind != LTO_None);
		PtrMap<AstFile *, i64> file_sizes = {};
		map_init(&file_sizes, 1024);
		i64 share = gb_max(lb_estimate_file_code_sizes(gen->info, &file_sizes) / 32, 1);

		for (auto const &entry : gen->info->packages) {
			AstPackage *pkg = entry.value;
			auto m = permanent_alloc_item<lbModule>();
			m->pkg = pkg;
			m->gen = gen;
			m->checker = c;
			map_set(&gen->modules, cast(void *)pkg, m);
			lb_init_module(m, do_threading);

			if (LLVM_WEAK_MONOMORPHIZATION) {
				auto pm = permanent_alloc_item<lbModule>();
				pm->pkg = pkg;
				pm->gen = gen;
				pm->checker = c;
				m->polymorphic_module  = pm;
				pm->polymorphic_module = pm;

				map_set(&gen->modules, cast(void *)pm, pm); // point to itself just add it to the list

				lb_init_module(pm, do_threading);
			}

			bool allow_for_per_file = pkg->kind == Package_Runtime || module_per_file;
			if (!allow_for_per_file) {
				lb_split_package_into_modules(gen, c, pkg, &file_sizes, share, do_threading);
			}

			#if 0
			if (!allow_for_per_file) {
				if (pkg->files.count >= 20) {
					isize proc_count = 0;
					for (Entity *e : gen->info->entities) {
						if (e->kind != Entity_Procedure) {
							continue;
						}
						if (e->Procedure.is_foreign) {
							continue;
						}
						if (e->pkg == pkg) {
							proc_count += 1;
						}
					}

					if (proc_count >= 300) {
						allow_for_per_file = true;
					}
				}
			}
			#endif

			if (!allow_for_per_file) {
				continue;
			}
			// NOTE(bill): Probably per file is not a good idea, so leave this for later
			for (AstFile *file : pkg->files) {
				auto m  = permanent_alloc_item<lbModule>();
				m->file = file;
				m->pkg  = pkg;
				m->gen  = gen;
				m->checker = c;
				map_set(&gen->modules, cast(void *)file, m);
				lb_init_module(m, do_threading);


				if (LLVM_WEAK_MONOMORPHIZATION) {
					auto pm  = permanent_alloc_item<lbModule>();
					pm->file = file;
					pm->pkg  = pkg;
					pm->gen  = gen;
					pm->checker = c;
					m->polymorphic_module  = pm;
					pm->polymorphic_module = pm;

					map_set(&gen->modules, cast(void *)pm, pm); // point to itself just add it to the list

					lb_init_module(pm, do_threading);
				}
			}
		}

		if (!LLVM_WEAK_MONOMORPHIZATION) {
			lb_split_instances_into_modules(gen, c, &file_sizes, share, do_threading);
		}

		if (LLVM_WEAK_MONOMORPHIZATION) {
			lbModule *m = permanent_alloc_item<lbModule>();
			gen->equal_module = m;
			m->gen            = gen;
			m->checker        = c;
			map_set(&gen->modules, cast(void *)m, m); // point to itself just add it to the list
			lb_init_module(m, do_threading);
		}
	}

	gen->default_module.gen = gen;
	gen->default_module.checker = c;
	map_set(&gen->modules, cast(void *)1, &gen->default_module);
	lb_init_module(&gen->default_module, do_threading);

	// NOTE(bill): with `-use-separate-modules`, the type info is made in modules of its own of about a thousand entries each
	// as it is a lot of data for the default module to make and to emit on its own
	array_init(&gen->type_info_modules, heap_allocator());
	isize type_info_part_count = 1;
	if (USE_SEPARATE_MODULES && !build_context.no_rtti) {
		type_info_part_count = gb_clamp(gen->info->min_dep_type_info_index_map.count / 1024, 1, 8);
	}
	if (type_info_part_count == 1) {
		array_add(&gen->type_info_modules, &gen->default_module);
	} else {
		for (isize i = 0; i < type_info_part_count; i++) {
			lbModule *m = permanent_alloc_item<lbModule>();
			m->gen        = gen;
			m->checker    = c;
			m->split_part = cast(i32)(i+1);
			map_set(&gen->modules, cast(void *)m, m);
			lb_init_module(m, do_threading);
			array_add(&gen->type_info_modules, m);
		}
	}
	for_array(i, gen->type_info_modules) {
		gen->type_info_modules[i]->type_info_part = i;
	}

	// A #load constant retains the file cache's buffer. Register it before workers
	// start, but only define the data if a live reference actually needs it.
	if (build_context.fingerprint_mode != Fingerprint_Disabled) {
		for (auto const &entry : gen->info->load_file_cache) {
			LoadFileCache *file = entry.value;
			if (file->data.len < LB_LOAD_MODULE_MIN_SIZE) {
				continue;
			}

			lbModule *m = permanent_alloc_item<lbModule>();
			m->gen       = gen;
			m->checker   = c;
			m->load_file = file;
			map_set(&gen->modules, cast(void *)file->data.text, m);
			lb_init_module(m, do_threading);
		}
	}

	array_init(&gen->debug_types_modules, heap_allocator());
	if (build_context.ODIN_DEBUG && USE_SEPARATE_MODULES) {
		isize const debug_types_module_count = 8;
		for (isize i = 0; i < debug_types_module_count; i++) {
			lbModule *m = permanent_alloc_item<lbModule>();
			m->gen        = gen;
			m->checker    = c;
			m->split_part = cast(i32)(i+1);
			m->is_debug_types_module = true;
			mpsc_init(&m->debug_homed_types, heap_allocator());
			map_set(&gen->modules, cast(void *)m, m);
			lb_init_module(m, do_threading);
			array_add(&gen->debug_types_modules, m);
		}
	}

	thread_pool_wait();

	gen->module_lookup = gen->modules;
	gen->all_modules = lb_modules_in_order(gen, permanent_allocator());
	lb_set_module_file_stems(gen);

#if LLVM_VERSION_MAJOR >= 22
	if (build_context.ODIN_DEBUG) {
		// NOTE(bill): the files are hashed for their debug info on the thread pool, while the stages below are mostly on one thread.
		// Nothing waits for them and a file not hashed yet when its debug info is made is hashed then.
		for (auto const &entry : gen->info->packages) {
			for (AstFile *f : entry.value->files) {
				thread_pool_add_task(lb_debug_file_checksum_worker_proc, f);
			}
		}
	}
#endif

	mpsc_init(&gen->entities_to_correct_linkage, heap_allocator());
	mpsc_init(&gen->objc_selectors, heap_allocator());
	mpsc_init(&gen->objc_classes, heap_allocator());
	mpsc_init(&gen->objc_ivars, heap_allocator());
	mpsc_init(&gen->raddebug_section_strings, heap_allocator());
	mpsc_init(&gen->raddebug_generated_views, heap_allocator());

	return true;
}



gb_internal lbValue lb_global_type_info_data_ptr(lbModule *m) {
	lbValue v = lb_find_value_from_entity(m, lb_global_type_info_data_entity);
	return v;
}


struct lbLoopData {
	lbAddr idx_addr;
	lbValue idx;
	lbBlock *body;
	lbBlock *done;
	lbBlock *loop;
};

struct lbCompoundLitElemTempData {
	Ast *   expr;
	lbValue value;
	i64     elem_index;
	i64     elem_length;
	lbValue gep;
};


gb_internal lbLoopData lb_loop_start(lbProcedure *p, isize count, Type *index_type=t_i32) {
	lbLoopData data = {};

	lbValue max = lb_const_int(p->module, t_int, count);

	data.idx_addr = lb_add_local_generated(p, index_type, true);

	data.body = lb_create_block(p, "loop.body");
	data.done = lb_create_block(p, "loop.done");
	data.loop = lb_create_block(p, "loop.loop");

	lb_emit_jump(p, data.loop);
	lb_start_block(p, data.loop);

	data.idx = lb_addr_load(p, data.idx_addr);

	lbValue cond = lb_emit_comp(p, Token_Lt, data.idx, max);
	lb_emit_if(p, cond, data.body, data.done);
	lb_start_block(p, data.body);

	return data;
}

gb_internal lbLoopData lb_loop_start_runtime(lbProcedure *p, lbValue count) {
	lbLoopData data = {};

	lbValue max = count;

	data.idx_addr = lb_add_local_generated(p, count.type, true);

	data.body = lb_create_block(p, "loop.body");
	data.done = lb_create_block(p, "loop.done");
	data.loop = lb_create_block(p, "loop.loop");

	lb_emit_jump(p, data.loop);
	lb_start_block(p, data.loop);

	data.idx = lb_addr_load(p, data.idx_addr);

	lbValue cond = lb_emit_comp(p, Token_Lt, data.idx, max);
	lb_emit_if(p, cond, data.body, data.done);
	lb_start_block(p, data.body);

	return data;
}

gb_internal void lb_loop_end(lbProcedure *p, lbLoopData const &data) {
	if (data.idx_addr.addr.value != nullptr) {
		lb_emit_increment(p, data.idx_addr.addr);
		lb_emit_jump(p, data.loop);
		lb_start_block(p, data.done);
	}
}


gb_internal void lb_make_global_private_const(LLVMValueRef global_data) {
	LLVMSetLinkage(global_data, LLVMLinkerPrivateLinkage);
	LLVMSetUnnamedAddress(global_data, LLVMGlobalUnnamedAddr);
	LLVMSetGlobalConstant(global_data, true);
}
gb_internal void lb_make_global_private_const(lbAddr const &addr) {
	lb_make_global_private_const(addr.addr.value);
}

// NOTE(bill): A private constant for a store to copy from. It needs a name of its own:
// ThinLTO tells globals apart by name, and every unnamed one in a module would share a single identity.
gb_internal LLVMValueRef lb_add_private_constant(lbModule *m, LLVMValueRef value, unsigned alignment) {
	u32 id = m->global_array_index.fetch_add(1);
	gbString name = gb_string_make(temporary_allocator(), "ccpy$");
	name = gb_string_appendc(name, m->module_name);
	name = gb_string_append_fmt(name, "$%x", id);

	LLVMValueRef global = LLVMAddGlobal(m->mod, LLVMTypeOf(value), name);
	LLVMSetInitializer(global, value);
	LLVMSetGlobalConstant(global, true);
	LLVMSetLinkage(global, LLVMPrivateLinkage);
	LLVMSetUnnamedAddress(global, LLVMGlobalUnnamedAddr);
	LLVMSetAlignment(global, alignment);
	return global;
}



// This emits a GEP at 0, index
gb_internal lbValue lb_emit_epi(lbProcedure *p, lbValue const &value, isize index) {
	GB_ASSERT(is_type_pointer(value.type));
	Type *type = type_deref(value.type);

	LLVMValueRef indices[2] = {
		LLVMConstInt(lb_type(p->module, t_int), 0, false),
		LLVMConstInt(lb_type(p->module, t_int), cast(unsigned long long)index, false),
	};
	LLVMTypeRef llvm_type = lb_type(p->module, type);
	lbValue res = {};
	Type *ptr = base_array_type(type);
	res.type = alloc_type_pointer(ptr);
	if (LLVMIsConstant(value.value)) {
		res.value = LLVMConstGEP2(llvm_type, value.value, indices, gb_count_of(indices));
	} else {
		res.value = LLVMBuildGEP2(p->builder, llvm_type, value.value, indices, gb_count_of(indices), "");
	}
	return res;
}
// This emits a GEP at 0, index
gb_internal lbValue lb_emit_epi(lbModule *m, lbValue const &value, isize index) {
	GB_ASSERT(is_type_pointer(value.type));
	GB_ASSERT(LLVMIsConstant(value.value));
	Type *type = type_deref(value.type);

	LLVMValueRef indices[2] = {
		LLVMConstInt(lb_type(m, t_int), 0, false),
		LLVMConstInt(lb_type(m, t_int), cast(unsigned long long)index, false),
	};
	lbValue res = {};
	Type *ptr = base_array_type(type);
	res.type = alloc_type_pointer(ptr);
	res.value = LLVMConstGEP2(lb_type(m, type), value.value, indices, gb_count_of(indices));
	return res;
}



gb_internal LLVMValueRef llvm_zero(lbModule *m) {
	return LLVMConstInt(lb_type(m, t_int), 0, false);
}

gb_internal void lb_position_before_decls_end(lbProcedure *p) {
	// NOTE(bill): LLVMPositionBuilderBefore also takes the debug location of the instruction it positions before.
	// The instructions built here keep the current one instead.
	LLVMMetadataRef loc = LLVMGetCurrentDebugLocation2(p->builder);
	LLVMPositionBuilderBefore(p->builder, p->decls_end);
	LLVMSetCurrentDebugLocation2(p->builder, loc);
}

gb_internal LLVMValueRef llvm_alloca(lbProcedure *p, LLVMTypeRef llvm_type, isize alignment, char const *name) {
	lb_position_before_decls_end(p);

	LLVMValueRef val = LLVMBuildAlloca(p->builder, llvm_type, name);
	LLVMSetAlignment(val, cast(unsigned int)alignment);

	LLVMPositionBuilderAtEnd(p->builder, p->curr_block->block);

	return val;
}

gb_internal lbValue lb_zero(lbModule *m, Type *t) {
	lbValue v = {};
	v.value = LLVMConstInt(lb_type(m, t), 0, false);
	v.type = t;
	return v;
}
gb_internal LLVMValueRef llvm_const_extract_value(lbModule *m, LLVMValueRef agg, unsigned index) {
	GB_ASSERT(LLVMIsConstant(agg));
	LLVMValueRef res = LLVMGetAggregateElement(agg, index);
	GB_ASSERT(res != nullptr);
	return res;
}

gb_internal LLVMValueRef llvm_const_extract_value(lbModule *m, LLVMValueRef agg, unsigned *indices, isize count) {
	LLVMValueRef res = agg;
	for (isize i = 0; i < count; i++) {
		res = llvm_const_extract_value(m, res, indices[i]);
	}
	return res;
}

gb_internal LLVMValueRef llvm_const_insert_value(lbModule *m, LLVMValueRef agg, LLVMValueRef val, unsigned index) {
	GB_ASSERT(LLVMIsConstant(agg));
	GB_ASSERT(LLVMIsConstant(val));

	LLVMValueRef extracted_value = val;
	LLVMValueRef nested = llvm_const_extract_value(m, agg, index);
	GB_ASSERT(LLVMIsConstant(nested));
	extracted_value = LLVMBuildInsertValue(m->const_dummy_builder, nested, extracted_value, index, "");
	GB_ASSERT(LLVMIsConstant(extracted_value));
	return extracted_value;
}


gb_internal LLVMValueRef llvm_const_insert_value(lbModule *m, LLVMValueRef agg, LLVMValueRef val, unsigned *indices, isize count) {
	GB_ASSERT(LLVMIsConstant(agg));
	GB_ASSERT(LLVMIsConstant(val));
	GB_ASSERT(count > 0);

	LLVMValueRef extracted_value = val;
	for (isize i = count-1; i >= 0; i--) {
		LLVMValueRef nested = llvm_const_extract_value(m, agg, indices, i);
		GB_ASSERT(LLVMIsConstant(nested));
		extracted_value = LLVMBuildInsertValue(m->const_dummy_builder, nested, extracted_value, indices[i], "");
	}
	GB_ASSERT(LLVMIsConstant(extracted_value));
	return extracted_value;
}




gb_internal LLVMValueRef llvm_cstring(lbModule *m, String const &str) {
	lbValue v = lb_find_or_add_entity_string(m, str, false);
	unsigned indices[1] = {0};
	return llvm_const_extract_value(m, v.value, indices, gb_count_of(indices));
}

gb_internal bool lb_is_instr_terminating(LLVMValueRef instr) {
	if (instr != nullptr) {
		LLVMOpcode op = LLVMGetInstructionOpcode(instr);
		switch (op) {
		case LLVMRet:
#if LLVM_VERSION_MAJOR >= 23
		case LLVMCondBr:
		case LLVMUncondBr:
#else
		case LLVMBr:
#endif
		case LLVMSwitch:
		case LLVMIndirectBr:
		case LLVMInvoke:
		case LLVMUnreachable:
		case LLVMCallBr:
			return true;
		}
	}
	return false;
}

gb_internal lbModule *lb_module_of_expr(lbGenerator *gen, Ast *expr) {
	GB_ASSERT(expr != nullptr);
	lbModule **found = nullptr;
	AstFile *file = expr->file();
	if (file) {
		found = map_get(&gen->module_lookup, cast(void *)file);
		if (found) {
			return *found;
		}
		found = map_get(&gen->file_modules, file);
		if (found) {
			return *found;
		}

		if (file->pkg) {
			found = map_get(&gen->module_lookup, cast(void *)file->pkg);
			if (found) {
				return *found;
			}
		}
	}

	return &gen->default_module;
}

gb_internal lbModule *lb_module_of_entity_internal(lbGenerator *gen, Entity *e, lbModule *curr_module) {
	lbModule **found = nullptr;

	if (e->kind == Entity_Procedure && e->decl_info) {
	    	lbModule *mod = e->decl_info->proc->code_gen_module.load(std::memory_order_relaxed);
		if (mod != nullptr && mod->gen == gen) {
			return mod;
		}
	}
	if (e->file) {
		found = map_get(&gen->module_lookup, cast(void *)e->file);
		if (found) {
			GB_ASSERT(*found != nullptr);
			return *found;
		}
		found = map_get(&gen->file_modules, e->file);
		if (found) {
			GB_ASSERT(*found != nullptr);
			return *found;
		}
	}
	if (e->pkg) {
		found = map_get(&gen->module_lookup, cast(void *)e->pkg);
		if (found) {
			GB_ASSERT(*found != nullptr);
			return *found;
		}
	}
	return &gen->default_module;
}


gb_internal lbModule *lb_module_of_entity(lbGenerator *gen, Entity *e, lbModule *curr_module) {
	GB_ASSERT(e != nullptr);
	GB_ASSERT(curr_module != nullptr);
	lbModule *m = lb_module_of_entity_internal(gen, e, curr_module);

	if (USE_SEPARATE_MODULES) {
		if (e->kind == Entity_Procedure && e->Procedure.generated_from_polymorphic) {
			if (m->polymorphic_module) {
				return m->polymorphic_module;
			}
		}
	}
	return m;
}

gb_internal lbAddr lb_addr(lbValue addr) {
	lbAddr v = {lbAddr_Default, addr};
	return v;
}


gb_internal lbAddr lb_addr_map(lbValue addr, lbValue map_key, Type *map_type, Type *map_result) {
	GB_ASSERT(is_type_pointer(addr.type));
	Type *mt = type_deref(addr.type);
	GB_ASSERT(is_type_map(mt));

	lbAddr v = {lbAddr_Map, addr};
	v.map.key    = map_key;
	v.map.type   = map_type;
	v.map.result = map_result;
	return v;
}


gb_internal lbAddr lb_addr_soa_variable(lbValue addr, lbValue index, Ast *index_expr) {
	lbAddr v = {lbAddr_SoaVariable, addr};
	v.soa.index = index;
	v.soa.index_expr = index_expr;
	v.soa.column = 0;
	v.soa.elem = nullptr;
	return v;
}

// lbAddr_SoaVariable for the element pointed by an #soa pointer,
// unpacked from the ptr's {^container, index} pair
//
// the nullptr index_expr is deliberate, there is no source index expression,
// the index was already bounds checked when the pointer was formed (e.g. p := &soa[i])
gb_internal lbAddr lb_addr_soa_variable_from_soa_ptr(lbProcedure *p, lbValue soa_ptr) {
	GB_ASSERT_MSG(is_type_soa_pointer(soa_ptr.type), "%s", type_to_string(soa_ptr.type));
	return lb_addr_soa_variable(lb_emit_struct_ev(p, soa_ptr, 0), lb_emit_struct_ev(p, soa_ptr, 1), nullptr);
}

// The type of the value an lbAddr_SoaVariable denotes
gb_internal Type *lb_soa_variable_elem_type(lbAddr const &addr) {
	GB_ASSERT(addr.kind == lbAddr_SoaVariable);
	if (addr.soa.elem != nullptr) {
		return addr.soa.elem;
	}
	return base_type(type_deref(addr.addr.type))->Struct.soa_elem;
}

// pointer to the index element of the field_index component
//
// the returned pointer type depends on the soa kind (because the field types do):
// ^T for the kinds with inline fields (field is [N]T array), but [^]T for the slice and dynamic
// kinds (field is the [^]T this offsets);
// loads and stores work with either, but an lbAddr must not hold the multipointer,
// so use lb_addr_soa_field_elem to build an lbAddr from this
gb_internal lbValue lb_soa_field_elem_ptr(lbProcedure *p, lbValue soa_ptr, i32 field_index, lbValue index) {
	Type *t = base_type(type_deref(soa_ptr.type));
	GB_ASSERT_MSG(t->kind == Type_Struct && t->Struct.soa_kind != StructSoa_None, "%s", type_to_string(t));

	lbValue field = lb_emit_struct_ep(p, soa_ptr, field_index);
	if (soa_has_inline_fields(t)) {
		return lb_emit_array_ep(p, field, index);
	}
	return lb_emit_ptr_offset(p, lb_emit_load(p, field), index);
}

// the same address as lb_soa_field_elem_ptr, for a component index only known at runtime,
// this is array-element #soa only, unlike lb_soa_field_elem_ptr which serves any soa kind
//
// Note: the caller bounds checks component_index if needed
gb_internal lbValue lb_soa_array_component_elem_ptr(lbProcedure *p, lbAddr const &soa_addr, lbValue component_index, i64 component_count) {
	Type *elem = base_type(lb_soa_variable_elem_type(soa_addr));
	GB_ASSERT_MSG(elem->kind == Type_Array,
	              "indexing a component at runtime needs uniformly typed fields, got element %s",
	              type_to_string(elem));
	if (component_count == 0) {
		// a [0]T element has no components, nor does its soa struct have a field to get a ptr to;
		// emit a typed nil so that code is well formed;
		// callers either check bounds (driect indexing) or skip the code (e.g. range loop over array element),
		// so this is never dereferenced when bounds checks are on;
		// with bounds checks off the access is out of bounds by definition
		return lb_const_nil(p->module, alloc_type_pointer(elem->Array.elem));
	}
	// do chain select between the component pointers;
	// an element array holds at most 4 components, so this is at most 3 compares and 3 selects (branchless),
	// and it is folded if j is resolved to constant after inlining/unrolling;
	// TODO: more efficient codegen can be done, most definitely for fixed kind, possibly for slice/dynamic,
	// (but this works for both kinds)
	//
	// lb_emit_select evaluates both arms, so every candidate address is
	// formed; only the selected one is dereferenced
	lbValue ptr = lb_soa_field_elem_ptr(p, soa_addr.addr, soa_addr.soa.column, soa_addr.soa.index);
	for (i64 component = 1; component < component_count; component++) {
		lbValue candidate = lb_soa_field_elem_ptr(p, soa_addr.addr, soa_addr.soa.column + cast(i32)component, soa_addr.soa.index);
		lbValue is_component = lb_emit_comp(p, Token_CmpEq, component_index, lb_const_int(p->module, t_int, component));
		ptr = lb_emit_select(p, is_component, candidate, ptr);
	}
	return ptr;
}

// Pointer to the field (or lane) of the element at `elem_ptr` that #soa column `column` stores
gb_internal lbValue lb_emit_soa_column_elem_ep(lbProcedure *p, lbValue elem_ptr, i32 column) {
	for (;;) {
		Type *t = base_type(type_deref(elem_ptr.type));
		if (t->kind == Type_Array) {
			return lb_emit_array_epi(p, elem_ptr, column);
		}
		i32 i = soa_split_column_field(t, &column);
		elem_ptr = lb_emit_struct_ep(p, elem_ptr, i);
		if (!is_soa_split_field(t->Struct.fields[i])) {
			return elem_ptr;
		}
	}
}

// Loads element `index` of the columns from `column` on into `dst`, a pointer to their split value
gb_internal void lb_soa_load_columns(lbProcedure *p, lbValue dst, lbValue soa_ptr, i32 column, lbValue index) {
	Type *t = base_type(type_deref(dst.type));
	isize count = t->kind == Type_Array ? cast(isize)t->Array.count : t->Struct.fields.count;
	for (isize i = 0; i < count; i++) {
		lbValue dst_field = lb_emit_struct_ep(p, dst, cast(i32)i);
		if (t->kind == Type_Struct && is_soa_split_field(t->Struct.fields[i])) {
			lb_soa_load_columns(p, dst_field, soa_ptr, column, index);
			column += soa_split_column_count(t->Struct.fields[i]->type);
			continue;
		}
		lbValue src = lb_emit_load(p, lb_soa_field_elem_ptr(p, soa_ptr, column, index));
		lb_emit_store(p, dst_field, src);
		column += 1;
	}
}

// Stores the split `value` into element `index` of the columns from `column` on
gb_internal void lb_soa_store_columns(lbProcedure *p, lbValue soa_ptr, i32 column, lbValue index, lbValue value) {
	Type *soa = base_type(type_deref(soa_ptr.type));
	Type *t = base_type(value.type);
	isize count = t->kind == Type_Array ? cast(isize)t->Array.count : t->Struct.fields.count;
	for (isize i = 0; i < count; i++) {
		if (t->kind == Type_Struct && is_soa_split_field(t->Struct.fields[i])) {
			lb_soa_store_columns(p, soa_ptr, column, index, lb_emit_struct_ev(p, value, cast(i32)i));
			column += soa_split_column_count(t->Struct.fields[i]->type);
			continue;
		}
		lbValue dst = lb_emit_struct_ep(p, soa_ptr, column);
		lbValue src = lb_emit_struct_ev(p, value, cast(i32)i);
		if (soa_has_inline_fields(soa)) {
			dst = lb_emit_array_ep(p, dst, index);
		} else {
			dst = lb_emit_ptr_offset(p, lb_emit_load(p, dst), index);
		}
		lb_emit_store(p, dst, src);
		column += 1;
	}
}

// lbAddr over an lb_soa_field_elem_ptr pointer, retyped ^T when it came as [^]T
gb_internal lbAddr lb_addr_soa_field_elem(lbValue ptr) {
	if (is_type_multi_pointer(ptr.type)) {
		ptr.type = alloc_type_multi_pointer_to_pointer(ptr.type);
	}
	return lb_addr(ptr);
}

// bounds check for an #soa element index
gb_internal void lb_emit_soa_index_bounds_check(lbProcedure *p, lbValue soa_ptr, lbValue index, Ast *index_expr) {
	if (index_expr == nullptr) {
		return;
	}
	Type *t = base_type(type_deref(soa_ptr.type));
	GB_ASSERT(t->kind == Type_Struct && t->Struct.soa_kind != StructSoa_None);
	if (lb_is_const(index) && t->Struct.soa_kind == StructSoa_Fixed) {
		return;
	}

	lbValue len = {};
	if (t->Struct.soa_kind == StructSoa_Fixed) {
		len = lb_const_int(p->module, t_int, t->Struct.soa_count);
	} else {
		len = lb_soa_struct_len(p, soa_ptr);
	}
	lb_emit_bounds_check(p, ast_token(index_expr), index, len);
}

gb_internal lbAddr lb_addr_swizzle(lbValue addr, Type *array_type, u8 swizzle_count, u8 swizzle_indices[4]) {
	GB_ASSERT(is_type_array(array_type) || is_type_simd_vector(array_type));
	GB_ASSERT(1 < swizzle_count && swizzle_count <= 4);
	lbAddr v = {lbAddr_Swizzle, addr};
	v.swizzle.type = array_type;
	v.swizzle.count = swizzle_count;
	gb_memmove(v.swizzle.indices, swizzle_indices, swizzle_count);
	return v;
}

gb_internal lbAddr lb_addr_swizzle_large(lbValue addr, Type *array_type, Slice<i32> const &swizzle_indices) {
	GB_ASSERT_MSG(is_type_array(array_type), "%s", type_to_string(array_type));
	lbAddr v = {lbAddr_SwizzleLarge, addr};
	v.swizzle_large.type = array_type;
	v.swizzle_large.indices = swizzle_indices;
	return v;
}

gb_internal lbAddr lb_addr_swizzle_soa(lbValue addr, lbValue index, Ast *index_expr, Type *type, Slice<i32> const &swizzle_indices) {
	GB_ASSERT(swizzle_indices.count > 0);
	lbAddr v = {lbAddr_SwizzleSoa, addr};
	v.swizzle_soa.index = index;
	v.swizzle_soa.index_expr = index_expr;
	v.swizzle_soa.type = type;
	v.swizzle_soa.indices = swizzle_indices;
	return v;
}

gb_internal lbAddr lb_addr_bit_field(lbValue addr, Type *type, i64 bit_offset, i64 bit_size) {
	GB_ASSERT(is_type_pointer(addr.type));
	Type *mt = type_deref(addr.type);
	GB_ASSERT_MSG(is_type_bit_field(mt), "%s", type_to_string(mt));

	lbAddr v = {lbAddr_BitField, addr};
	v.bitfield.type       = type;
	v.bitfield.bit_offset = bit_offset;
	v.bitfield.bit_size   = bit_size;
	return v;
}


gb_internal Type *lb_addr_type(lbAddr const &addr) {
	if (addr.addr.value == nullptr) {
		return nullptr;
	}
	switch (addr.kind) {
	case lbAddr_Map:
		{
			Type *t = base_type(addr.map.type);
			GB_ASSERT(is_type_map(t));
			return t->Map.value;
		}
	case lbAddr_Swizzle:
		return addr.swizzle.type;
	case lbAddr_SwizzleLarge:
		return addr.swizzle_large.type;
	case lbAddr_SwizzleSoa:
		return addr.swizzle_soa.type;
	case lbAddr_SoaVariable:
		// deliberately the container type (#soa[N]T), not the element type the addr denotes;
		// lb_soa_variable_make_pointer and lb_build_assign_stmt depend on this,
		// if this gets changed to Struct.soa_elem, these must be fixed with it.
		return type_deref(addr.addr.type);
	case lbAddr_Context:
		if (addr.ctx.sel.index.count > 0) {
			Type *t = t_context;
			for_array(i, addr.ctx.sel.index) {
				GB_ASSERT(is_type_struct(t));
				t = base_type(t)->Struct.fields[addr.ctx.sel.index[i]]->type;
			}
			return t;
		}
		break;
	}
	return type_deref(addr.addr.type);
}

gb_internal lbValue lb_make_soa_pointer(lbProcedure *p, Type *type, lbValue const &addr, lbValue const &index) {
	lbAddr v = lb_add_local_generated(p, type, false);
	lbValue ptr = lb_emit_struct_ep(p, v.addr, 0);
	lbValue idx = lb_emit_struct_ep(p, v.addr, 1);
	lb_emit_store(p, ptr, addr);
	lb_emit_store(p, idx, lb_emit_conv(p, index, t_int));

	return lb_addr_load(p, v);
}

// the soa pointer denoting an lbAddr_SoaVariable element is the only pointer the
// soa element can have; the generic lb_addr_get_ptr deliberately panics for this kind
gb_internal lbValue lb_soa_variable_make_pointer(lbProcedure *p, lbAddr const &addr) {
	GB_ASSERT(addr.kind == lbAddr_SoaVariable);
	// lb_addr_type on an SoaVariable returns the container type
	// (see the SoaVariable case in lb_addr_type),
	// which is what the soa pointer is parameterized by
	Type *soa_ptr_type = alloc_type_soa_pointer(lb_addr_type(addr));
	return lb_make_soa_pointer(p, soa_ptr_type, addr.addr, addr.soa.index);
}

gb_internal lbValue lb_addr_get_ptr(lbProcedure *p, lbAddr const &addr) {
	if (addr.addr.value == nullptr) {
		GB_PANIC("Illegal addr -> nullptr");
		return {};
	}

	switch (addr.kind) {
	case lbAddr_Map:
		return lb_internal_dynamic_map_get_ptr(p, addr.addr, addr.map.key);

	case lbAddr_SoaVariable:
		// use lb_addr_load/lb_addr_store or lb_soa_field_elem_ptr for a single component;
		// callers that need the soa pointer get it via lb_soa_variable_make_pointer
		GB_PANIC("lbAddr_SoaVariable should be handled elsewhere");
		break;

	case lbAddr_Context:
		GB_PANIC("lbAddr_Context should be handled elsewhere");
		break;

	case lbAddr_Swizzle:
		GB_PANIC("lbAddr_Swizzle should be handled elsewhere");
		break;

	case lbAddr_SwizzleLarge:
		GB_PANIC("lbAddr_SwizzleLarge should be handled elsewhere");
		break;

	case lbAddr_SwizzleSoa:
		GB_PANIC("lbAddr_SwizzleSoa should be handled elsewhere");
		break;
	}

	return addr.addr;
}


gb_internal lbValue lb_build_addr_ptr(lbProcedure *p, Ast *expr) {
	lbAddr addr = lb_build_addr(p, expr);
	return lb_addr_get_ptr(p, addr);
}

gb_internal void lb_set_file_line_col(lbProcedure *p, Array<lbValue> arr, TokenPos pos) {
	String file = get_file_path_string(pos.file_id);
	i32 line    = pos.line;
	i32 col     = pos.column;

	switch (build_context.source_code_location_info) {
	case SourceCodeLocationInfo_Normal:
		file = path_prefix_map_apply(file);
		break;
	case SourceCodeLocationInfo_Obfuscated:
		file = obfuscate_string(file, "F");
		line = obfuscate_i32(line);
		col  = obfuscate_i32(col);
		break;
	case SourceCodeLocationInfo_Filename:
		file = last_path_element(file);
		break;
	case SourceCodeLocationInfo_None:
		file = str_lit("");
		line = 0;
		col  = 0;
		break;
	}

	arr[0] = lb_find_or_add_entity_string(p->module, file, false);
	arr[1] = lb_const_int(p->module, t_i32, line);
	arr[2] = lb_const_int(p->module, t_i32, col);
}

gb_internal bool lb_bounds_check_disabled(lbProcedure *p) {
	if (build_context.no_bounds_check) {
		return true;
	}
	if ((p->state_flags & StateFlag_no_bounds_check) != 0) {
		return true;
	}
	return false;
}

gb_internal bool lb_bounds_check_short_circuit(lbProcedure *p, lbValue index, lbValue len) {
	if (lb_bounds_check_disabled(p)) {
		return true;
	}

	if (LLVMIsConstant(index.value) && LLVMIsConstant(len.value)) {
		i64 i = LLVMConstIntGetSExtValue(index.value);
		i64 n = LLVMConstIntGetSExtValue(len.value);
		if (0 <= i && i < n) {
			return true;
		}
	}

	if (LLVMIsAInstruction(index.value)) {
		LLVMOpcode op = LLVMGetInstructionOpcode(index.value);
		if (op == LLVMURem) {
			LLVMValueRef divisor = LLVMGetOperand(index.value, 1);
			if (divisor == len.value) {
				return true;
			}
		} else if (op == LLVMAnd) {
			LLVMValueRef mask = LLVMGetOperand(index.value, 1);
			if (LLVMIsConstant(mask) && LLVMIsConstant(len.value)) {
				i64 m = LLVMConstIntGetSExtValue(mask);
				i64 l = LLVMConstIntGetSExtValue(len.value);
				if (l > 0 && (l & (l-1)) == 0 && m == l-1) {
					return true;
				}
			}
		}
	}
	return false;
}

gb_internal void lb_emit_bounds_check_handler_call(lbProcedure *p, char const *handler, char const *old_handler, Array<lbValue> const &args) {
	Scope *scope = p->module->info->runtime_package->scope;
	Entity *e = scope_lookup_current(scope, string_interner_insert(make_string_c(handler)));
	if (e == nullptr) {
		e = scope_lookup_current(scope, string_interner_insert(make_string_c(old_handler)));
	}
	GB_ASSERT_MSG(e != nullptr, "Runtime procedure not found: %s", handler);
	lb_emit_call(p, lb_find_procedure_value_from_entity(p->module, e), args);
}

gb_internal void lb_emit_bounds_check(lbProcedure *p, Token token, lbValue index, lbValue len) {
	if (lb_bounds_check_short_circuit(p, index, len)) {
		return;
	}

	TEMPORARY_ALLOCATOR_GUARD();

	index = lb_emit_conv(p, index, t_int);
	len = lb_emit_conv(p, len, t_int);

	auto args = array_make<lbValue>(temporary_allocator(), 5);
	lb_set_file_line_col(p, args, token.pos);
	args[3] = index;
	args[4] = len;

	char const *handler = "bounds_check_error_contextless";
	if (p->context_stack.count > 0) {
		handler = "bounds_check_error_with_context";
	}
	lb_emit_bounds_check_handler_call(p, handler, "bounds_check_error", args);
}

gb_internal void lb_emit_matrix_bounds_check(lbProcedure *p, Token token, lbValue row_index, lbValue column_index, lbValue row_count, lbValue column_count) {
	if (lb_bounds_check_disabled(p)) {
		return;
	}

	TEMPORARY_ALLOCATOR_GUARD();

	row_index = lb_emit_conv(p, row_index, t_int);
	column_index = lb_emit_conv(p, column_index, t_int);
	row_count = lb_emit_conv(p, row_count, t_int);
	column_count = lb_emit_conv(p, column_count, t_int);

	auto args = array_make<lbValue>(temporary_allocator(), 7);
	lb_set_file_line_col(p, args, token.pos);
	args[3] = row_index;
	args[4] = column_index;
	args[5] = row_count;
	args[6] = column_count;

	char const *handler = "matrix_bounds_check_error_contextless";
	if (p->context_stack.count > 0) {
		handler = "matrix_bounds_check_error_with_context";
	}
	lb_emit_bounds_check_handler_call(p, handler, "matrix_bounds_check_error", args);
}


gb_internal void lb_emit_multi_pointer_slice_bounds_check(lbProcedure *p, Token token, lbValue low, lbValue high) {
	if (lb_bounds_check_disabled(p)) {
		return;
	}

	if (LLVMIsConstant(low.value) && LLVMIsConstant(high.value)) {
		i64 i = LLVMConstIntGetSExtValue(low.value);
		i64 n = LLVMConstIntGetSExtValue(high.value);
		if (i < n) {
			return;
		}
	}


	low = lb_emit_conv(p, low, t_int);
	high = lb_emit_conv(p, high, t_int);

	auto args = array_make<lbValue>(permanent_allocator(), 5);
	lb_set_file_line_col(p, args, token.pos);
	args[3] = low;
	args[4] = high;

	char const *handler = "multi_pointer_slice_expr_error_contextless";
	if (p->context_stack.count > 0) {
		handler = "multi_pointer_slice_expr_error_with_context";
	}
	lb_emit_bounds_check_handler_call(p, handler, "multi_pointer_slice_expr_error", args);
}

gb_internal void lb_emit_slice_bounds_check(lbProcedure *p, Token token, lbValue low, lbValue high, lbValue len, bool lower_value_used) {
	if (lb_bounds_check_disabled(p)) {
		return;
	}
	if (!lower_value_used && lb_bounds_check_short_circuit(p, high, len)) {
		return;
	}
	// if (lower_value_used &&
	//     lb_bounds_check_short_circuit(p, low,  high) &&
	//     lb_bounds_check_short_circuit(p, low,  len) &&
	//     lb_bounds_check_short_circuit(p, high, len)) {
	// 	return;
	// }

	high = lb_emit_conv(p, high, t_int);

	if (!lower_value_used) {
		auto args = array_make<lbValue>(permanent_allocator(), 5);
		lb_set_file_line_col(p, args, token.pos);
		args[3] = high;
		args[4] = len;

		char const *handler = "slice_expr_error_hi_contextless";
		if (p->context_stack.count > 0) {
			handler = "slice_expr_error_hi_with_context";
		}
		lb_emit_bounds_check_handler_call(p, handler, "slice_expr_error_hi", args);
	} else {
		// No need to convert unless used
		low  = lb_emit_conv(p, low, t_int);

		auto args = array_make<lbValue>(permanent_allocator(), 6);
		lb_set_file_line_col(p, args, token.pos);
		args[3] = low;
		args[4] = high;
		args[5] = len;

		char const *handler = "slice_expr_error_lo_hi_contextless";
		if (p->context_stack.count > 0) {
			handler = "slice_expr_error_lo_hi_with_context";
		}
		lb_emit_bounds_check_handler_call(p, handler, "slice_expr_error_lo_hi", args);
	}
}

gb_internal unsigned lb_try_get_alignment(LLVMValueRef addr_ptr, unsigned default_alignment) {
	if (LLVMIsAGlobalValue(addr_ptr) || LLVMIsAAllocaInst(addr_ptr)) {
		return LLVMGetAlignment(addr_ptr);
	}
	return default_alignment;
}

gb_internal bool lb_try_update_alignment(LLVMValueRef addr_ptr, unsigned alignment) {
	if (LLVMIsAGlobalValue(addr_ptr) || LLVMIsAAllocaInst(addr_ptr)) {
		if (LLVMGetAlignment(addr_ptr) < alignment) {
			if (LLVMIsAAllocaInst(addr_ptr)) {
				LLVMSetAlignment(addr_ptr, alignment);
			} else if (LLVMIsAGlobalValue(addr_ptr) && LLVMGetLinkage(addr_ptr) != LLVMExternalLinkage) {
				// NOTE(laytan): setting alignment of an external global just changes the alignment we expect it to be.
				LLVMSetAlignment(addr_ptr, alignment);
			}
		}
		return LLVMGetAlignment(addr_ptr) >= alignment;
	}
	return false;
}

gb_internal bool lb_try_update_alignment(lbValue ptr, unsigned alignment) {
	return lb_try_update_alignment(ptr.value, alignment);
}

gb_internal bool lb_can_try_to_inline_array_arith(Type *t) {
	return type_size_of(t) <= build_context.max_simd_align;
}

gb_internal bool lb_try_vector_cast(lbModule *m, lbValue ptr, LLVMTypeRef *vector_type_, i64 *alignment_) {
	Type *array_type = base_type(type_deref(ptr.type));
	GB_ASSERT(is_type_array_like(array_type));
	i64 count = get_array_type_count(array_type);
	Type *elem_type = base_array_type(array_type);

	// TODO(bill): Determine what is the correct limit for doing vector arithmetic
	if (lb_can_try_to_inline_array_arith(array_type) &&
	    is_type_valid_vector_elem(elem_type)) {
		LLVMTypeRef vector_type = LLVMVectorType(lb_type(m, elem_type), cast(unsigned)count);
		unsigned vector_alignment = cast(unsigned)lb_alignof(vector_type);
		GB_ASSERT(type_align_of(array_type) <= vector_alignment);
		i64 alignment = type_align_of(array_type);

		// allocas and globals get the vector natural alignment;
		// anything else only gets the alignment of the pointed type
		LLVMValueRef addr_ptr = ptr.value;
		if (lb_try_update_alignment(addr_ptr, vector_alignment)) {
			alignment = vector_alignment;
		}

		if (vector_type_) *vector_type_ = vector_type;
		if (alignment_)   *alignment_   = alignment;
		return true;
	}
	return false;
}

gb_internal u64 lb_gcd_u64(u64 a, u64 b) {
	while (b != 0) {
		u64 t = a % b;
		a = b;
		b = t;
	}
	return a;
}

gb_internal u64 lb_known_address_alignment(lbModule *m, LLVMValueRef ptr, u64 assumed) {
	LLVMTargetDataRef td = LLVMGetModuleDataLayout(m->mod);
	u64 offsets = 0;
	for (isize depth = 0; ptr != nullptr && depth < 64; depth++) {
		if (LLVMIsAAllocaInst(ptr) || LLVMIsAGlobalVariable(ptr)) {
			u64 base = LLVMGetAlignment(ptr);
			if (base == 0) {
				base = LLVMABIAlignmentOfType(td, LLVMIsAAllocaInst(ptr) ? LLVMGetAllocatedType(ptr) : LLVMGlobalGetValueType(ptr));
			}
			return offsets ? lb_gcd_u64(base, offsets) : base;
		}

		bool is_instruction = LLVMIsAGetElementPtrInst(ptr) != nullptr;
		if (!is_instruction && !(LLVMIsAConstantExpr(ptr) && LLVMGetConstOpcode(ptr) == LLVMGetElementPtr)) {
			break;
		}
		if (is_instruction) {
			if (lb_get_metadata_custom_u64(m, ptr, ODIN_METADATA_IS_PACKED)) {
				return 1;
			}
			u64 max_align = lb_get_metadata_custom_u64(m, ptr, ODIN_METADATA_MAX_ALIGN);
			if (max_align != 0) {
				assumed = gb_min(assumed, max_align);
			}
		}

		LLVMTypeRef t = LLVMGetGEPSourceElementType(ptr);
		unsigned index_count = LLVMGetNumIndices(ptr);
		for (unsigned i = 0; i < index_count; i++) {
			LLVMValueRef index = LLVMGetOperand(ptr, i+1);
			u64 stride = 0;
			if (i == 0) {
				stride = LLVMABISizeOfType(td, t);
			} else if (LLVMGetTypeKind(t) == LLVMStructTypeKind) {
				if (!LLVMIsAConstantInt(index)) {
					return 1;
				}
				unsigned field = cast(unsigned)LLVMConstIntGetZExtValue(index);
				offsets = lb_gcd_u64(offsets, LLVMOffsetOfElement(td, t, field));
				t = LLVMStructGetTypeAtIndex(t, field);
				continue;
			} else if (LLVMGetTypeKind(t) == LLVMArrayTypeKind || LLVMGetTypeKind(t) == LLVMVectorTypeKind) {
				t = LLVMGetElementType(t);
				stride = LLVMABISizeOfType(td, t);
			} else {
				return 1;
			}
			if (LLVMIsAConstantInt(index)) {
				i64 k = LLVMConstIntGetSExtValue(index);
				offsets = lb_gcd_u64(offsets, cast(u64)(k < 0 ? -k : k) * stride);
			} else {
				offsets = lb_gcd_u64(offsets, stride);
			}
		}
		ptr = LLVMGetOperand(ptr, 0);
	}
	return offsets ? lb_gcd_u64(assumed, offsets) : assumed;
}

gb_internal void lb_lower_store_alignment_to_known(lbProcedure *p, LLVMValueRef store, LLVMValueRef ptr) {
	u64 align = LLVMGetAlignment(store);
	u64 known = lb_known_address_alignment(p->module, ptr, align);
	if (known < align) {
		LLVMSetAlignment(store, cast(unsigned)known);
	}
}

gb_internal LLVMValueRef OdinLLVMBuildLoad(lbProcedure *p, LLVMTypeRef type, LLVMValueRef value) {
	LLVMValueRef result = LLVMBuildLoad2(p->builder, type, value, "");

	// If it is not an instruction it isn't a GEP, so we don't need to track alignment in the metadata,
	// which is not possible anyway (only LLVM instructions can have metadata).
	if (LLVMIsAInstruction(value)) {
		u64 is_packed = lb_get_metadata_custom_u64(p->module, value, ODIN_METADATA_IS_PACKED);
		if (is_packed != 0) {
			LLVMSetAlignment(result, 1);
		}
		u64 align = LLVMGetAlignment(result);
		u64 align_min = lb_get_metadata_custom_u64(p->module, value, ODIN_METADATA_MIN_ALIGN);
		u64 align_max = lb_get_metadata_custom_u64(p->module, value, ODIN_METADATA_MAX_ALIGN);
		if (align_min != 0 && align < align_min) {
			align = align_min;
		}
		if (align_max != 0 && align > align_max) {
			align = align_max;
		}
		GB_ASSERT(align <= UINT_MAX);
		LLVMSetAlignment(result, (unsigned int)align);
	}

	u64 align = LLVMGetAlignment(result);
	u64 known = lb_known_address_alignment(p->module, value, align);
	if (known < align) {
		LLVMSetAlignment(result, cast(unsigned)known);
	}

	return result;
}

// caps an OdinLLVMBuildLoad to the specified alignment
gb_internal LLVMValueRef OdinLLVMBuildLoadAligned(lbProcedure *p, LLVMTypeRef type, LLVMValueRef value, i64 alignment) {
	LLVMValueRef result = OdinLLVMBuildLoad(p, type, value);
	if (cast(i64)LLVMGetAlignment(result) > alignment) {
		LLVMSetAlignment(result, cast(unsigned)alignment);
	}
	return result;
}

// gb_internal void OdinLLVMBuildUnalignedStore(lbProcedure *p, LLVMValueRef dst, LLVMValueRef src, Type *ptr_type) {
// 	Type *t = type_deref(ptr_type);

// 	if (is_type_simd_vector(t)) {
// 		LLVMValueRef store = LLVMBuildStore(p->builder, src, dst);
// 		LLVMSetAlignment(store, 1);
// 	} else {
// 		lb_mem_copy_non_overlapping(p, {dst, ptr_type}, {src, ptr_type}, lb_const_int(p->module, t_int, type_size_of(t)), false);
// 	}

// }
gb_internal LLVMValueRef OdinLLVMBuildUnalignedLoad(lbProcedure *p, LLVMValueRef src, Type *ptr_type) {
	LLVMTypeRef type = lb_type(p->module, type_deref(ptr_type));

	src = LLVMBuildPointerCast(p->builder, src, lb_type(p->module, ptr_type), "");
	LLVMValueRef load = LLVMBuildLoad2(p->builder, type, src, "");
	LLVMSetAlignment(load, 1);
	return load;
}

gb_internal void lb_copy_bits(lbProcedure *p,
	LLVMValueRef dst,
	LLVMValueRef src,
	u64 buf_bytes,
	u64 dst_bit,
	u64 src_bit,
	u64 size_bits
) {
	if (size_bits == 0) {
		return;
	}
	GB_ASSERT(size_bits <= 64); // this routine assembles the field in a single u64

	auto ptr_offset = [](lbProcedure *p, LLVMValueRef ptr, u64 offset) -> LLVMValueRef {
		LLVMValueRef indices[1] = {LLVMConstInt(lb_type(p->module, t_u64), offset, false)};
		ptr = LLVMBuildPointerCast(p->builder, ptr, lb_type(p->module, t_u8_ptr), "");
		return LLVMBuildGEP2(p->builder, lb_type(p->module, t_u8), ptr, indices, 1, "");
	};

	LLVMTypeRef llvm_u8  = lb_type(p->module, t_u8);
	LLVMTypeRef llvm_u64 = lb_type(p->module, t_u64);

	dst = LLVMBuildPointerCast(p->builder, dst, lb_type(p->module, t_u8_ptr), "");
	src = LLVMBuildPointerCast(p->builder, src, lb_type(p->module, t_u8_ptr), "");

	u64 src_byte  = src_bit >> 3;
	u64 dst_byte  = dst_bit >> 3;
	u64 src_shift = src_bit & 7;
	u64 dst_shift = dst_bit & 7;

	u64 src_need_bytes = (src_shift + size_bits + 7) >> 3; // 1..9, exact span of the field
	u64 dst_need_bytes = (dst_shift + size_bits + 7) >> 3; // 1..9, exact span of the field

	// These spans are exactly the bytes the field occupies, so they are in bounds
	// whenever the field is. (buf_bytes must bound the buffer each pointer refers to.)
	GB_ASSERT(src_byte + src_need_bytes <= buf_bytes);
	GB_ASSERT(dst_byte + dst_need_bytes <= buf_bytes);

	u64 mask = ~cast(u64)0;
	if (size_bits < 64) {
		mask = ((cast(u64)1) << size_bits) - 1;
	}

	// Gather: read exactly src_need_bytes bytes, pack the field into the low size_bits of `bits` ---
	LLVMValueRef bits = LLVMConstInt(llvm_u64, 0, false);
	for (u64 i = 0; i < src_need_bytes; i++) {
		LLVMValueRef byte = OdinLLVMBuildUnalignedLoad(p, ptr_offset(p, src, src_byte + i), t_u8_ptr);
		byte = LLVMBuildZExt(p->builder, byte, llvm_u64, "");

		// byte i sits at frame bit i*8; the field starts at frame bit src_shift
		if (i*8 >= src_shift) {
			u64 sh = i*8 - src_shift; // 0..63 (sh==64 only needs i==8, which requires src_shift>=1)
			byte = LLVMBuildShl (p->builder, byte, LLVMConstInt(llvm_u64, sh, false), "");
		} else {
			u64 sh = src_shift - i*8; // 1..7
			byte = LLVMBuildLShr(p->builder, byte, LLVMConstInt(llvm_u64, sh, false), "");
		}
		bits = LLVMBuildOr(p->builder, bits, byte, "");
	}
	bits = LLVMBuildAnd(p->builder, bits, LLVMConstInt(llvm_u64, mask, false), "");

	// Scatter: write exactly dst_need_bytes bytes, each a masked read-modify-write ---
	for (u64 i = 0; i < dst_need_bytes; i++) {
		LLVMValueRef contrib = nullptr;
		u64 byte_mask = 0; // which bits (0..7) of this byte belong to the field

		if (i*8 >= dst_shift) {
			u64 sh = i*8 - dst_shift;
			contrib   = LLVMBuildLShr(p->builder, bits, LLVMConstInt(llvm_u64, sh, false), "");
			byte_mask = (mask >> sh) & 0xff;
		} else {
			u64 sh = dst_shift - i*8; // 1..7
			contrib   = LLVMBuildShl(p->builder, bits, LLVMConstInt(llvm_u64, sh, false), "");
			byte_mask = (mask << sh) & 0xff;
		}
		contrib = LLVMBuildTrunc(p->builder, contrib, llvm_u8, "");
		contrib = LLVMBuildAnd(p->builder, contrib, LLVMConstInt(llvm_u8, byte_mask, false), "");

		LLVMValueRef old = OdinLLVMBuildUnalignedLoad(p, ptr_offset(p, dst, dst_byte + i), t_u8_ptr);
		old = LLVMBuildAnd(p->builder, old, LLVMConstInt(llvm_u8, (~byte_mask) & 0xff, false), "");

		LLVMValueRef merged = LLVMBuildOr(p->builder, old, contrib, "");
		LLVMValueRef store = LLVMBuildStore(p->builder, merged, ptr_offset(p, dst, dst_byte + i));
		LLVMSetAlignment(store, 1);
	}
}

gb_internal void lb_addr_store(lbProcedure *p, lbAddr addr, lbValue value) {
	if (addr.addr.value == nullptr) {
		return;
	}
	GB_ASSERT(value.type != nullptr);
	if (is_type_untyped_uninit(value.type)) {
		Type *t = lb_addr_type(addr);
		value.type = t;
		value.value = LLVMGetUndef(lb_type(p->module, t));
	} else if (is_type_untyped_nil(value.type)) {
		Type *t = lb_addr_type(addr);
		value.type = t;
		value.value = LLVMConstNull(lb_type(p->module, t));
	}

	if (addr.kind == lbAddr_BitField) {
		lbValue dst = addr.addr;
		lbValue src = {};
		if (is_type_endian_big(addr.bitfield.type)) {
			i64 shift_amount = 8*type_size_of(value.type) - addr.bitfield.bit_size;
			lbValue shifted_value = value;
			shifted_value.value = LLVMBuildLShr(p->builder,
				shifted_value.value,
				LLVMConstInt(LLVMTypeOf(shifted_value.value), shift_amount, false), "");

			src = lb_address_from_load_or_generate_local(p, shifted_value);
		} else {
			src = lb_address_from_load_or_generate_local(p, value);
		}

		u64 buf_bytes = cast(u64)type_size_of(type_deref(dst.type));
		u64 dst_bit   = cast(u64)addr.bitfield.bit_offset;
		u64 src_bit   = cast(u64)0;
		u64 size_bits = cast(u64)addr.bitfield.bit_size;

		lb_copy_bits(p, dst.value, src.value, buf_bytes, dst_bit, src_bit, size_bits);
		return;
	} else if (addr.kind == lbAddr_Map) {
		lb_internal_dynamic_map_set(p, addr.addr, addr.map.type, addr.map.key, value, p->curr_stmt);
		return;
	} else if (addr.kind == lbAddr_Context) {
		lbAddr old_addr = lb_find_or_generate_context_ptr(p);


		// IMPORTANT NOTE(bill, 2021-04-22): reuse unused 'context' variables to minimize stack usage
		// This has to be done manually since the optimizer cannot determine when this is possible
		bool create_new = true;
		for_array(i, p->context_stack) {
			lbContextData *ctx_data = &p->context_stack[i];
			if (ctx_data->ctx.addr.value == old_addr.addr.value) {
				if (ctx_data->uses > 0) {
					create_new = true;
				} else if (p->scope_index > ctx_data->scope_index) {
					create_new = true;
				} else {
					// gb_printf_err("%.*s (curr:%td) (ctx:%td) (uses:%td)\n", LIT(p->name), p->scope_index, ctx_data->scope_index, ctx_data->uses);
					create_new = false;
				}
				break;
			}
		}

		lbValue next = {};
		if (create_new) {
			lbValue old = lb_addr_load(p, old_addr);
			lbAddr next_addr = lb_add_local_generated(p, t_context, true);
			lb_addr_store(p, next_addr, old);
			lb_push_context_onto_stack(p, next_addr);
			next = next_addr.addr;
		} else {
			next = old_addr.addr;
		}

		if (addr.ctx.sel.index.count > 0) {
			lbValue lhs = lb_emit_deep_field_gep(p, next, addr.ctx.sel);
			lbValue rhs = lb_emit_conv(p, value, type_deref(lhs.type));
			lb_emit_store(p, lhs, rhs);
		} else {
			lbValue lhs = next;
			lbValue rhs = lb_emit_conv(p, value, lb_addr_type(addr));
			lb_emit_store(p, lhs, rhs);
		}

		return;
	} else if (addr.kind == lbAddr_SoaVariable) {
		Type *t = type_deref(addr.addr.type);
		t = base_type(t);
		GB_ASSERT(t->kind == Type_Struct && t->Struct.soa_kind != StructSoa_None);
		value = lb_emit_conv(p, value, lb_soa_variable_elem_type(addr));

		lbValue index = addr.soa.index;
		if (!lb_is_const(index) || t->Struct.soa_kind != StructSoa_Fixed) {
			Type *t = base_type(type_deref(addr.addr.type));
			GB_ASSERT(t->kind == Type_Struct && t->Struct.soa_kind != StructSoa_None);
			lbValue len = lb_soa_struct_len(p, addr.addr);
			if (addr.soa.index_expr != nullptr && (!lb_is_const(addr.soa.index) || t->Struct.soa_kind != StructSoa_Fixed)) {
				lb_emit_bounds_check(p, ast_token(addr.soa.index_expr), addr.soa.index, len);
			}
		}

		lb_soa_store_columns(p, addr.addr, addr.soa.column, index, value);
		return;
	} else if (addr.kind == lbAddr_Swizzle) {
		GB_ASSERT(addr.swizzle.count <= 4);

		GB_ASSERT(value.value != nullptr);
		value = lb_emit_conv(p, value, lb_addr_type(addr));

		lbValue dst = addr.addr;
		lbValue src = lb_address_from_load_or_generate_local(p, value);
		{
			lbValue src_ptrs[4] = {};
			lbValue src_loads[4] = {};
			lbValue dst_ptrs[4] = {};

			for (u8 i = 0; i < addr.swizzle.count; i++) {
				src_ptrs[i] = lb_emit_array_epi(p, src, i);
			}
			for (u8 i = 0; i < addr.swizzle.count; i++) {
				dst_ptrs[i] = lb_emit_array_epi(p, dst, addr.swizzle.indices[i]);
			}
			for (u8 i = 0; i < addr.swizzle.count; i++) {
				src_loads[i] = lb_emit_load(p, src_ptrs[i]);
			}

			for (u8 i = 0; i < addr.swizzle.count; i++) {
				lb_emit_store(p, dst_ptrs[i], src_loads[i]);
			}
		}
		return;
	} else if (addr.kind == lbAddr_SwizzleSoa) {
		GB_ASSERT(value.value != nullptr);
		value = lb_emit_conv(p, value, lb_addr_type(addr));

		lb_emit_soa_index_bounds_check(p, addr.addr, addr.swizzle_soa.index, addr.swizzle_soa.index_expr);

		TEMPORARY_ALLOCATOR_GUARD();

		isize n = addr.swizzle_soa.indices.count;
		lbValue src = lb_address_from_load_or_generate_local(p, value);
		auto src_loads = slice_make<lbValue>(temporary_allocator(), n);
		auto dst_ptrs  = slice_make<lbValue>(temporary_allocator(), n);
		for (isize i = 0; i < n; i++) {
			src_loads[i] = lb_emit_load(p, lb_emit_array_epi(p, src, i));
		}
		for (isize i = 0; i < n; i++) {
			dst_ptrs[i] = lb_soa_field_elem_ptr(p, addr.addr, addr.swizzle_soa.indices[i], addr.swizzle_soa.index);
		}
		for (isize i = 0; i < n; i++) {
			lb_emit_store(p, dst_ptrs[i], src_loads[i]);
		}
		return;
	} else if (addr.kind == lbAddr_SwizzleLarge) {
		GB_ASSERT(value.value != nullptr);
		value = lb_emit_conv(p, value, lb_addr_type(addr));

		TEMPORARY_ALLOCATOR_GUARD();

		// NOTE(bill): `src` may be the destination itself, e.g. `swizzle(a, 7, 6, 5, 4, 3, 2, 1, 0) = a`.
		// Load every element before any store.
		isize n = addr.swizzle_large.indices.count;
		lbValue dst = addr.addr;
		lbValue src = lb_address_from_load_or_generate_local(p, value);
		auto src_loads = slice_make<lbValue>(temporary_allocator(), n);
		for (isize i = 0; i < n; i++) {
			src_loads[i] = lb_emit_load(p, lb_emit_array_epi(p, src, i));
		}
		for (isize i = 0; i < n; i++) {
			lbValue dst_ptr = lb_emit_array_epi(p, dst, addr.swizzle_large.indices[i]);
			lb_emit_store(p, dst_ptr, src_loads[i]);
		}
		return;
	}

	GB_ASSERT(value.value != nullptr);
	value = lb_emit_conv(p, value, lb_addr_type(addr));

	lb_emit_store(p, addr.addr, value);
}

gb_internal bool lb_is_type_proc_recursive(Type *t) {
	for (;;) {
		if (t == nullptr) {
			return false;
		}
		switch (t->kind) {
		case Type_Named:
			t = t->Named.base;
			break;
		case Type_Pointer:
			t = t->Pointer.elem;
			break;
		case Type_Proc:
			return true;
		default:
			return false;
		}
	}
}

// LLVM's fast instruction selector, used for unoptimized code, hands anything it cannot select
// (such as `llvm.memmove` or the `*.inline` intrinsics) to SelectionDAG, which is far slower
gb_internal bool lb_uses_fast_isel(void) {
	return (build_context.optimization_level <= 0 || build_context.fast_isel) && is_arch_x86();
}

gb_internal void lb_emit_memmove(lbProcedure *p, LLVMValueRef dst, unsigned dst_align, LLVMValueRef src, unsigned src_align, LLVMValueRef len) {
	if (!lb_uses_fast_isel()) {
		LLVMBuildMemMove(p->builder, dst, dst_align, src, src_align, len);
		return;
	}
	lbModule *m = p->module;
	LLVMTypeRef ptr_type = lb_type(m, t_rawptr);
	LLVMTypeRef int_type = lb_type(m, t_int);

	if (LLVMIsConstant(len)) {
		i64 size = cast(i64)LLVMConstIntGetZExtValue(len);
		if (size == 1 || size == 2 || size == 4 || size == 8) {
			LLVMTypeRef chunk_type = LLVMIntTypeInContext(m->ctx, cast(unsigned)(8*size));
			LLVMValueRef value = LLVMBuildLoad2(p->builder, chunk_type, src, "");
			LLVMSetAlignment(value, gb_max(src_align, 1u));
			LLVMValueRef store = LLVMBuildStore(p->builder, value, dst);
			LLVMSetAlignment(store, gb_max(dst_align, 1u));
			return;
		}
	}

	LLVMTypeRef params[3] = {ptr_type, ptr_type, int_type};
	LLVMTypeRef proc_type = LLVMFunctionType(ptr_type, params, gb_count_of(params), false);
	LLVMValueRef proc = LLVMGetNamedFunction(m->mod, "memmove");
	if (proc == nullptr) {
		proc = LLVMAddFunction(m->mod, "memmove", proc_type);
	}
	LLVMValueRef args[3] = {dst, src, LLVMBuildIntCast2(p->builder, len, int_type, false, "")};
	LLVMBuildCall2(p->builder, proc_type, proc, args, gb_count_of(args), "");
}

// LLVM's fast instruction selector cannot select an aggregate load or store
// Oh, how do I love LLVM /s
gb_internal bool lb_copies_aggregates_as_scalars(lbProcedure *p) {
	return p->is_startup || build_context.optimization_level < 0;
}

gb_internal unsigned lb_alignment_at_offset(unsigned alignment, i64 offset, i64 size) {
	unsigned a = gb_max(alignment, 1u);
	while (a > 1 && (offset % a) != 0) {
		a >>= 1;
	}
	return cast(unsigned)gb_min(cast(i64)a, size);
}

gb_internal bool lb_try_copy_loaded_aggregate(lbProcedure *p, LLVMValueRef dst, LLVMValueRef load) {
	enum {MAX_SCALAR_COPY_SIZE = 64};

	if (!lb_is_plain_load(p->module, load)) {
		return false;
	}
	LLVMTypeRef type = LLVMTypeOf(load);
	LLVMTypeKind kind = LLVMGetTypeKind(type);
	if (kind != LLVMStructTypeKind && kind != LLVMArrayTypeKind) {
		return false;
	}
	i64 size = lb_sizeof(type);
	if (size <= 0) {
		return false;
	}

	LLVMBasicBlockRef block = LLVMGetInsertBlock(p->builder);
	if (block == nullptr || LLVMGetInstructionParent(load) != block) {
		return false;
	}
	isize steps = 0;
	for (LLVMValueRef i = LLVMGetLastInstruction(block); i != load; i = LLVMGetPreviousInstruction(i)) {
		if (i == nullptr || ++steps > 16 ||
		    LLVMIsAStoreInst(i) || LLVMIsACallInst(i) || LLVMIsAInvokeInst(i) ||
		    LLVMIsAAtomicRMWInst(i) || LLVMIsAAtomicCmpXchgInst(i)) {
			return false;
		}
	}

	LLVMContextRef ctx = p->module->ctx;
	LLVMValueRef src = LLVMGetOperand(load, 0);
	LLVMTypeRef i8  = LLVMInt8TypeInContext(ctx);
	LLVMTypeRef i64_type = LLVMInt64TypeInContext(ctx);

	if (size > MAX_SCALAR_COPY_SIZE) {
		lb_emit_memmove(p, dst, lb_try_get_alignment(dst, 1), src, LLVMGetAlignment(load), LLVMConstInt(i64_type, size, false));
		return true;
	}

	unsigned src_alignment = LLVMGetAlignment(load);
	unsigned dst_alignment = lb_try_get_alignment(dst, 1);

	LLVMValueRef values [MAX_SCALAR_COPY_SIZE/8 + 3] = {};
	i64          offsets[MAX_SCALAR_COPY_SIZE/8 + 3] = {};
	i64          sizes  [MAX_SCALAR_COPY_SIZE/8 + 3] = {};
	isize count = 0;
	for (i64 offset = 0; offset < size; /**/) {
		i64 n = 8;
		while (offset + n > size) {
			n >>= 1;
		}
		LLVMValueRef index = LLVMConstInt(i64_type, offset, false);
		LLVMValueRef ptr = offset ? LLVMBuildInBoundsGEP2(p->builder, i8, src, &index, 1, "") : src;
		LLVMValueRef v = LLVMBuildLoad2(p->builder, LLVMIntTypeInContext(ctx, cast(unsigned)(8*n)), ptr, "");
		LLVMSetAlignment(v, lb_alignment_at_offset(src_alignment, offset, n));
		values [count] = v;
		offsets[count] = offset;
		sizes  [count] = n;
		count += 1;
		offset += n;
	}
	for (isize i = 0; i < count; i++) {
		LLVMValueRef index = LLVMConstInt(i64_type, offsets[i], false);
		LLVMValueRef ptr = offsets[i] ? LLVMBuildInBoundsGEP2(p->builder, i8, dst, &index, 1, "") : dst;
		LLVMValueRef s = LLVMBuildStore(p->builder, values[i], ptr);
		LLVMSetAlignment(s, lb_alignment_at_offset(dst_alignment, offsets[i], sizes[i]));
	}
	return true;
}

// Apple's linker rejects the address of a symbol stored in data at an address not aligned to a pointer,
// as a constant of a packed struct may hold
gb_internal bool lb_const_has_misaligned_pointer(LLVMTargetDataRef td, LLVMValueRef c, u64 offset, u64 base_align) {
	if (LLVMIsAGlobalValue(c) || LLVMIsAConstantExpr(c) || LLVMIsABlockAddress(c)) {
		u64 ptr_size = cast(u64)build_context.ptr_size;
		return base_align < ptr_size || offset % ptr_size != 0;
	}
	LLVMTypeRef t = LLVMTypeOf(c);
	if (LLVMIsAConstantStruct(c)) {
		unsigned n = LLVMCountStructElementTypes(t);
		for (unsigned i = 0; i < n; i++) {
			if (lb_const_has_misaligned_pointer(td, LLVMGetOperand(c, i), offset + LLVMOffsetOfElement(td, t, i), base_align)) {
				return true;
			}
		}
	} else if (LLVMIsAConstantArray(c)) {
		u64 stride = LLVMABISizeOfType(td, LLVMGetElementType(t));
		unsigned n = cast(unsigned)LLVMGetNumOperands(c);
		for (unsigned i = 0; i < n; i++) {
			if (lb_const_has_misaligned_pointer(td, LLVMGetOperand(c, i), offset + i*stride, base_align)) {
				return true;
			}
		}
	}
	return false;
}

enum {LB_MAX_STORE_SIZE = 64};

// A constant aggregate > LB_MAX_STORE_SIZE is considered "sparse" when less than
// LB_WHOLE_CONST_MIN_DENSITY_PERCENT of its bytes are non-zero and it has at most
// LB_SPARSE_CONST_MAX_LEAVES non-zero leaves. A sparse value is stored by zeroing it and then storing its non-zero leaves.
// A non-sparse value is copied wholesale from a private global (in rodata),
// which is right for a densely filled struct (or a table), but wasteful for a sparse one.
// The leaf cap keeps a big table with few non-zero bytes but many leaves (a constant slice of structs)
// as one copy instead of many stores.
enum {LB_WHOLE_CONST_MIN_DENSITY_PERCENT = 33};
enum {LB_SPARSE_CONST_MAX_LEAVES = 16};

// Counts the non-zero leaves of a constant aggregate and their bytes. It traverses the value the same
// way lb_store_const_leaves below does, so leaves match the number of stores the sparse path would emit and
// bytes match what the stores write.
// (A constant data array/vector is one leaf written whole, so its bytes count in full:
// stored as a value when size <= LB_MAX_STORE_SIZE, otherwise copied out of a private global of its own.)
// Early exit once the leaves exceed max_leaves.
gb_internal void lb_const_nonzero_leaves(LLVMValueRef c, i64 max_leaves, i64 *leaves, i64 *bytes) {
	if (LLVMIsNull(c) || LLVMIsUndef(c)) {
		return;
	}
	if (LLVMIsAConstantStruct(c) || LLVMIsAConstantArray(c)) {
		unsigned n = cast(unsigned)LLVMGetNumOperands(c);
		for (unsigned i = 0; i < n && *leaves <= max_leaves; i++) {
			lb_const_nonzero_leaves(LLVMGetOperand(c, i), max_leaves, leaves, bytes);
		}
		return;
	}
	*leaves += 1;
	*bytes += lb_sizeof(LLVMTypeOf(c));
}

gb_internal bool lb_const_is_sparse(LLVMValueRef c) {
	i64 size = lb_sizeof(LLVMTypeOf(c));
	if (size <= 0) {
		return false;
	}
	i64 leaves = 0;
	i64 bytes = 0;
	lb_const_nonzero_leaves(c, LB_SPARSE_CONST_MAX_LEAVES, &leaves, &bytes);
	return leaves <= LB_SPARSE_CONST_MAX_LEAVES && bytes*100 < size*LB_WHOLE_CONST_MIN_DENSITY_PERCENT;
}

gb_internal void lb_store_const_leaves(lbProcedure *p, LLVMTargetDataRef td, LLVMValueRef dst, unsigned dst_alignment, LLVMValueRef c, i64 offset) {
	if (LLVMIsNull(c) || LLVMIsUndef(c)) {
		return;
	}
	LLVMTypeRef t = LLVMTypeOf(c);
	if (LLVMIsAConstantStruct(c)) {
		unsigned n = cast(unsigned)LLVMGetNumOperands(c);
		for (unsigned i = 0; i < n; i++) {
			lb_store_const_leaves(p, td, dst, dst_alignment, LLVMGetOperand(c, i), offset + cast(i64)LLVMOffsetOfElement(td, t, i));
		}
		return;
	}
	if (LLVMIsAConstantArray(c)) {
		i64 stride = cast(i64)LLVMABISizeOfType(td, LLVMGetElementType(t));
		unsigned n = cast(unsigned)LLVMGetNumOperands(c);
		for (unsigned i = 0; i < n; i++) {
			lb_store_const_leaves(p, td, dst, dst_alignment, LLVMGetOperand(c, i), offset + cast(i64)i*stride);
		}
		return;
	}
	LLVMTypeRef i8 = LLVMInt8TypeInContext(p->module->ctx);
	LLVMTypeRef i64_type = LLVMInt64TypeInContext(p->module->ctx);
	LLVMValueRef index = LLVMConstInt(i64_type, cast(u64)offset, false);
	LLVMValueRef ptr = offset ? LLVMBuildInBoundsGEP2(p->builder, i8, dst, &index, 1, "") : dst;
	unsigned alignment = lb_aggregate_field_alignment(dst_alignment, offset);

	i64 size = lb_sizeof(t);
	if (size > LB_MAX_STORE_SIZE) {
		// A big leaf (a constant data array) is copied out of a private global of its own, like lb_emit_store
		// does for big constants. This prevents LLVM from splitting a single store of the whole array
		// into per-element stores (which slows down compilation a lot).
		unsigned global_alignment = cast(unsigned)LLVMABIAlignmentOfType(td, t);
		LLVMValueRef global = lb_add_private_constant(p->module, c, global_alignment);
		LLVMBuildMemCpy(p->builder, ptr, alignment, global, global_alignment, LLVMConstInt(i64_type, cast(u64)size, false));
		return;
	}
	LLVMValueRef s = LLVMBuildStore(p->builder, c, ptr);
	LLVMSetAlignment(s, alignment);
}

// Store a large constant aggregate by zeroing the destination (lb_mem_zero_ptr) and storing its
// non-zero leaves, if it qualifies as "sparse". Returns false if it does not (or is not an aggregate
// the check understands, or the destination is not exactly the constant's size: the zeroing covers
// the destination while the leaves follow the constant's layout).
// The zeroing covers every byte, which lb_emit_store_writes_every_byte relies on.
gb_internal bool lb_try_store_sparse_constant(lbProcedure *p, LLVMValueRef dst, Type *type, LLVMValueRef c) {
	if (!(LLVMIsAConstantStruct(c) || LLVMIsAConstantArray(c))) {
		return false;
	}
	if (type_size_of(type) != lb_sizeof(LLVMTypeOf(c))) {
		return false;
	}
	if (!lb_const_is_sparse(c)) {
		return false;
	}
	// Only the alignment the address is known to have (a local or a global, and offsets into one), otherwise 1,
	// as the copy out of a private global this replaces claims: the destination may be less aligned than
	// its type, e.g. a pointer to a field of a #packed struct
	unsigned dst_alignment = cast(unsigned)lb_known_address_alignment(p->module, dst, 1);
	lb_mem_zero_ptr(p, dst, type, dst_alignment);
	lb_store_const_leaves(p, LLVMGetModuleDataLayout(p->module->mod), dst, dst_alignment, c, 0);
	return true;
}

// Whether lb_emit_store(ptr, ...) writes every byte of ptr, so ptr needs no zero-init first.
// (For a large constant this is true for both paths lb_emit_store can take: the copy out of a private
// global, and the zeroing plus non-zero leaves of lb_try_store_sparse_constant.)
gb_internal bool lb_emit_store_writes_every_byte(lbProcedure *p, Type *type, lbValue value) {
	if (!are_types_identical(type, value.type) || LLVMIsUndef(value.value)) {
		return false;
	}
	i64 size = lb_sizeof(lb_type(p->module, type));
	if (size != type_size_of(type)) {
		return false;
	}
	if (LLVMIsNull(value.value)) {
		return !is_type_proc(type) && size > lb_max_zero_init_size();
	}
	if (size <= LB_MAX_STORE_SIZE) {
		return false;
	}
	if (lb_sizeof(LLVMTypeOf(value.value)) != size) {
		return false;
	}
	if (!p->in_multi_assignment && lb_is_plain_load(p->module, value.value)) {
		return true;
	}
	if (!LLVMIsConstant(value.value)) {
		return false;
	}

	return !lb_const_has_misaligned_pointer(
		LLVMGetModuleDataLayout(p->module->mod),
		value.value,
		/*offset*/0,
		/*base_align*/cast(u64)type_align_of(value.type)
	);
}

gb_internal void lb_emit_store(lbProcedure *p, lbValue ptr, lbValue value) {
	GB_ASSERT(value.value != nullptr);

	if (LLVMIsUndef(value.value)) {
		return;
	}

	Type *a = type_deref(ptr.type, true);
	if (LLVMIsNull(value.value)) {
		// used to be llvm_addr_type: for a multi-pointer typed ptr the latter is `ptr`,
		// and ConstNull of it would store 8 bytes over an element of any size
		LLVMTypeRef src_t = lb_type(p->module, a);
		if (is_type_proc(a)) {
			LLVMTypeRef rawptr_type = lb_type(p->module, t_rawptr);
			LLVMTypeRef rawptr_ptr_type = LLVMPointerType(rawptr_type, 0);
			LLVMBuildStore(p->builder, LLVMConstNull(rawptr_type), LLVMBuildBitCast(p->builder, ptr.value, rawptr_ptr_type, ""));
		} else if (is_type_bit_set(a)) {
			lb_mem_zero_ptr(p, ptr.value, a, 1);
		} else if (lb_sizeof(src_t) <= lb_max_zero_init_size()) {
			LLVMValueRef store = LLVMBuildStore(p->builder, LLVMConstNull(src_t), ptr.value);
			lb_lower_store_alignment_to_known(p, store, ptr.value);
		} else {
			lb_mem_zero_ptr(p, ptr.value, a, 1);
		}
		return;
	}
	if (is_type_boolean(a)) {
		// NOTE(bill): There are multiple sized booleans, thus force a conversion (if necessarily)
		value = lb_emit_conv(p, value, a);
	}
	Type *ca = core_type(a);
	if (ca->kind == Type_Basic) {
		GB_ASSERT_MSG(are_types_identical(ca, core_type(value.type)), "%s != %s", type_to_string(a), type_to_string(value.type));
	}

	if (lb_sizeof(LLVMTypeOf(value.value)) > LB_MAX_STORE_SIZE) {
		if (!p->in_multi_assignment && lb_is_plain_load(p->module, value.value)) {
			LLVMValueRef dst_ptr = ptr.value;
			LLVMValueRef src_ptr_original = lb_address_of_load_to_read(p, value).value;
			LLVMValueRef src_ptr = LLVMBuildPointerCast(p->builder, src_ptr_original, LLVMTypeOf(dst_ptr), "");

			lb_emit_memmove(p,
			                dst_ptr, lb_try_get_alignment(dst_ptr, 1),
			                src_ptr, lb_try_get_alignment(src_ptr_original, LLVMGetAlignment(value.value)),
			                LLVMConstInt(LLVMInt64TypeInContext(p->module->ctx), lb_sizeof(LLVMTypeOf(value.value)), false));
			return;
		} else if (LLVMIsConstant(value.value) &&
		           !lb_const_has_misaligned_pointer(LLVMGetModuleDataLayout(p->module->mod), value.value, 0, cast(u64)type_align_of(value.type))) {
			if (lb_try_store_sparse_constant(p, ptr.value, a, value.value)) {
				return;
			}
			lbAddr addr = lb_add_global_generated_from_procedure(p, value.type, value);
			lb_make_global_private_const(addr);

			LLVMValueRef dst_ptr = ptr.value;
			LLVMValueRef src_ptr = addr.addr.value;
			src_ptr = LLVMBuildPointerCast(p->builder, src_ptr, LLVMTypeOf(dst_ptr), "");

			LLVMBuildMemCpy(p->builder,
			                dst_ptr, lb_try_get_alignment(dst_ptr, 1),
			                src_ptr, lb_try_get_alignment(src_ptr, 1),
			                LLVMConstInt(LLVMInt64TypeInContext(p->module->ctx), lb_sizeof(LLVMTypeOf(value.value)), false));
			return;
		}
	}

	LLVMValueRef instr = nullptr;
	if (lb_is_type_proc_recursive(a)) {
		// NOTE(bill, 2020-11-11): Because of certain LLVM rules, a procedure value may be
		// stored as regular pointer with no procedure information

 		LLVMTypeRef rawptr_type = lb_type(p->module, t_rawptr);
 		LLVMTypeRef rawptr_ptr_type = LLVMPointerType(rawptr_type, 0);
		instr = LLVMBuildStore(p->builder,
		                       LLVMBuildPointerCast(p->builder, value.value, rawptr_type, ""),
		                       LLVMBuildPointerCast(p->builder, ptr.value, rawptr_ptr_type, ""));
	} else {
		Type *ca = core_type(a);
		if (ca->kind == Type_Basic || ca->kind == Type_Proc) {
			GB_ASSERT_MSG(are_types_identical(ca, core_type(value.type)), "%s != %s", type_to_string(a), type_to_string(value.type));
		} else {
			GB_ASSERT_MSG(are_types_identical(a, value.type), "%s != %s", type_to_string(a), type_to_string(value.type));
		}

		if (lb_copies_aggregates_as_scalars(p) && lb_try_copy_loaded_aggregate(p, ptr.value, value.value)) {
			return;
		}
		instr = LLVMBuildStore(p->builder, value.value, ptr.value);
	}
	if (instr != nullptr) {
		lb_lower_store_alignment_to_known(p, instr, ptr.value);
	}
	// LLVMSetVolatile(instr, p->in_multi_assignment);
}

gb_internal LLVMTypeRef llvm_addr_type(lbModule *module, lbValue addr_val) {
	return lb_type(module, type_deref(addr_val.type));
}

gb_internal lbValue lb_emit_load(lbProcedure *p, lbValue value) {
	GB_ASSERT(value.value != nullptr);
	if (is_type_multi_pointer(value.type)) {
		Type *vt = base_type(value.type);
		GB_ASSERT(vt->kind == Type_MultiPointer);
		Type *t = vt->MultiPointer.elem;
		LLVMValueRef v = OdinLLVMBuildLoad(p, lb_type(p->module, t), value.value);
		return lbValue{v, t};
	} else if (is_type_soa_pointer(value.type)) {
		return lb_addr_load(p, lb_addr_soa_variable_from_soa_ptr(p, value));
	}

	GB_ASSERT_MSG(is_type_pointer(value.type), "%s", type_to_string(value.type));
	Type *t = type_deref(value.type);
	LLVMValueRef v = OdinLLVMBuildLoad(p, lb_type(p->module, t), value.value);

	return lbValue{v, t};
}

gb_internal lbValue lb_addr_load(lbProcedure *p, lbAddr const &addr) {
	GB_ASSERT(addr.addr.value != nullptr);

	if (addr.kind == lbAddr_BitField) {
		Type *ct = core_type(addr.bitfield.type);
		bool do_mask = false;
		if (is_type_unsigned(ct) || is_type_boolean(ct)) {
			// Mask
			if (addr.bitfield.bit_size != 8*type_size_of(ct)) {
				do_mask = true;
			}
		}

		i64 dst_byte_size = type_size_of(addr.bitfield.type);
		lbAddr dst = lb_add_local_generated(p, addr.bitfield.type, true);
		lbValue src = addr.addr;

		GB_ASSERT(type_size_of(addr.bitfield.type) >= ((addr.bitfield.bit_size+7)/8));

		lbValue r = {};

		u64 buf_bytes = cast(u64)type_size_of(type_deref(src.type));
		u64 dst_bit   = cast(u64)0;
		u64 src_bit   = cast(u64)addr.bitfield.bit_offset;
		u64 size_bits = cast(u64)addr.bitfield.bit_size;

		lb_copy_bits(p, dst.addr.value, src.value, buf_bytes, dst_bit, src_bit, size_bits);
		r = lb_addr_load(p, dst);
		if (is_type_endian_big(addr.bitfield.type)) {
			LLVMValueRef shift_amount = LLVMConstInt(
				lb_type(p->module, lb_addr_type(dst)),
				8*dst_byte_size - addr.bitfield.bit_size,
				false
			);
			r.value = LLVMBuildShl(p->builder, r.value, shift_amount, "");
		}

		Type *t = addr.bitfield.type;

		if (do_mask) {
			GB_ASSERT(addr.bitfield.bit_size <= 8*type_size_of(ct));

			lbValue mask = lb_const_int(p->module, t, (1ull<<cast(u64)addr.bitfield.bit_size)-1);
			r = lb_emit_arith(p, Token_And, r, mask, t);
		}

		if (!is_type_unsigned(ct) && !is_type_boolean(ct)) {
			// Sign extension
			// m := 1<<(bit_size-1)
			// r = (r XOR m) - m
			lbValue m = lb_const_int(p->module, t, 1ull<<(addr.bitfield.bit_size-1));
			r = lb_emit_arith(p, Token_Xor, r, m, t);
			r = lb_emit_arith(p, Token_Sub, r, m, t);
		}

		return r;
	} else if (addr.kind == lbAddr_Map) {
		Type *map_type = base_type(type_deref(addr.addr.type));
		GB_ASSERT(map_type->kind == Type_Map);
		lbAddr v = lb_add_local_generated(p, map_type->Map.lookup_result_type, true);

		lbValue ptr = lb_internal_dynamic_map_get_ptr(p, addr.addr, addr.map.key);
		lbValue ok = lb_emit_conv(p, lb_emit_comp_against_nil(p, Token_NotEq, ptr), t_bool);
		lb_emit_store(p, lb_emit_struct_ep(p, v.addr, 1), ok);

		lbBlock *then = lb_create_block(p, "map.get.then");
		lbBlock *done = lb_create_block(p, "map.get.done");
		lb_emit_if(p, ok, then, done);
		lb_start_block(p, then);
		{
			// TODO(bill): mem copy it instead?
			lbValue gep0 = lb_emit_struct_ep(p, v.addr, 0);
			lbValue value = lb_emit_conv(p, ptr, gep0.type);
			lb_emit_store(p, gep0, lb_emit_load(p, value));
		}
		lb_emit_jump(p, done);
		lb_start_block(p, done);


		if (is_type_tuple(addr.map.result)) {
			return lb_addr_load(p, v);
		} else {
			lbValue single = lb_emit_struct_ep(p, v.addr, 0);
			return lb_emit_load(p, single);
		}
	} else if (addr.kind == lbAddr_Context) {
		lbValue a = addr.addr;
		for_array(i, p->context_stack) {
			lbContextData *ctx_data = &p->context_stack[i];
			if (ctx_data->ctx.addr.value == a.value) {
				ctx_data->uses += 1;
				break;
			}
		}
		a.value = LLVMBuildPointerCast(p->builder, a.value, lb_type(p->module, t_context_ptr), "");

		if (addr.ctx.sel.index.count > 0) {
			lbValue b = lb_emit_deep_field_gep(p, a, addr.ctx.sel);
			return lb_emit_load(p, b);
		} else {
			return lb_emit_load(p, a);
		}
	} else if (addr.kind == lbAddr_SoaVariable) {
		Type *t = type_deref(addr.addr.type);
		t = base_type(t);
		GB_ASSERT(t->kind == Type_Struct && t->Struct.soa_kind != StructSoa_None);
		Type *elem = lb_soa_variable_elem_type(addr);

		lbValue len = {};
		if (t->Struct.soa_kind == StructSoa_Fixed) {
			len = lb_const_int(p->module, t_int, t->Struct.soa_count);
		} else {
			len = lb_soa_struct_len(p, addr.addr);
		}

		bool bounds_check = addr.soa.index_expr != nullptr && (!lb_is_const(addr.soa.index) || t->Struct.soa_kind != StructSoa_Fixed);

		if (is_type_array(elem) && is_type_numeric(base_type(elem)->Array.elem)) {
			// NOTE(bill): each lane of an array of numbers is a column, and the value is built from them directly: arithmetic
			// on a load of a local holding it would be done as a vector, which a loop over the elements cannot vectorize.
			// Numbers have no padding the local would have zeroed.
			if (bounds_check) {
				lb_emit_bounds_check(p, ast_token(addr.soa.index_expr), addr.soa.index, len);
			}
			lbValue res = {};
			res.type  = elem;
			res.value = LLVMConstNull(lb_type(p->module, elem));
			for (i64 i = 0; i < base_type(elem)->Array.count; i++) {
				lbValue lane = lb_emit_load(p, lb_soa_field_elem_ptr(p, addr.addr, addr.soa.column + cast(i32)i, addr.soa.index));
				res.value = LLVMBuildInsertValue(p->builder, res.value, lane.value, cast(unsigned)i, "");
			}
			return res;
		}

		lbAddr res = lb_add_local_generated(p, elem, true);

		if (bounds_check) {
			lb_emit_bounds_check(p, ast_token(addr.soa.index_expr), addr.soa.index, len);
		}

		lb_soa_load_columns(p, res.addr, addr.addr, addr.soa.column, addr.soa.index);
		return lb_addr_load(p, res);
	} else if (addr.kind == lbAddr_Swizzle) {
		Type *array_type = base_type(addr.swizzle.type);
		if (array_type->kind == Type_SimdVector) {
			lbValue vec = lb_emit_load(p, addr.addr);
			u8 index_count = addr.swizzle.count;
			if (index_count == 0) {
				return vec;
			}

			unsigned mask_len = cast(unsigned)index_count;
			LLVMValueRef *mask_elems = gb_alloc_array(permanent_allocator(), LLVMValueRef, index_count);
			for (isize i = 0; i < index_count; i++) {
				mask_elems[i] = LLVMConstInt(lb_type(p->module, t_u32), addr.swizzle.indices[i], false);
			}

			LLVMValueRef mask = LLVMConstVector(mask_elems, mask_len);

			LLVMValueRef v1 = vec.value;
			LLVMValueRef v2 = vec.value;

			lbValue res = {};
			res.type = addr.swizzle.type;
			res.value = LLVMBuildShuffleVector(p->builder, v1, v2, mask, "");
			return res;
		}

		GB_ASSERT(array_type->kind == Type_Array);

		unsigned res_align = cast(unsigned)type_align_of(addr.swizzle.type);

		static u8 const ordered_indices[4] = {0, 1, 2, 3};
		if (gb_memcompare(ordered_indices, addr.swizzle.indices, addr.swizzle.count) == 0) {
			if (lb_try_update_alignment(addr.addr, res_align)) {
				Type *pt = alloc_type_pointer(addr.swizzle.type);
				lbValue res = {};
				res.value = LLVMBuildPointerCast(p->builder, addr.addr.value, lb_type(p->module, pt), "");
				res.type = pt;
				return lb_emit_load(p, res);
			}
		}

		lbAddr res = lb_add_local_generated(p, addr.swizzle.type, false);
		lbValue ptr = lb_addr_get_ptr(p, res);
		GB_ASSERT(is_type_pointer(ptr.type));

		LLVMTypeRef vector_type = nullptr;
		i64 vector_load_alignment = 0;
		if (lb_try_vector_cast(p->module, addr.addr, &vector_type, &vector_load_alignment)) {
			LLVMValueRef vp = LLVMBuildPointerCast(p->builder, addr.addr.value, LLVMPointerType(vector_type, 0), "");
			LLVMValueRef v = OdinLLVMBuildLoadAligned(p, vector_type, vp, vector_load_alignment);
			LLVMValueRef scalars[4] = {};
			for (u8 i = 0; i < addr.swizzle.count; i++) {
				scalars[i] = LLVMConstInt(lb_type(p->module, t_u32), addr.swizzle.indices[i], false);
			}
			LLVMValueRef mask = LLVMConstVector(scalars, addr.swizzle.count);
			LLVMValueRef sv = llvm_basic_shuffle(p, v, mask);

			LLVMSetAlignment(res.addr.value, cast(unsigned)lb_alignof(LLVMTypeOf(sv)));

			LLVMValueRef dst = LLVMBuildPointerCast(p->builder, ptr.value, LLVMPointerType(LLVMTypeOf(sv), 0), "");
			LLVMBuildStore(p->builder, sv, dst);
		} else {
			for (u8 i = 0; i < addr.swizzle.count; i++) {
				u8 index = addr.swizzle.indices[i];
				lbValue dst = lb_emit_array_epi(p, ptr, i);
				lbValue src = lb_emit_array_epi(p, addr.addr, index);
				lb_emit_store(p, dst, lb_emit_load(p, src));
			}
		}
		return lb_addr_load(p, res);
	} else if (addr.kind == lbAddr_SwizzleSoa) {
		lb_emit_soa_index_bounds_check(p, addr.addr, addr.swizzle_soa.index, addr.swizzle_soa.index_expr);

		// gather one component per field, no vector path like for lbAddr_Swizzle;
		lbAddr res = lb_add_local_generated(p, addr.swizzle_soa.type, false);
		for (isize i = 0; i < addr.swizzle_soa.indices.count; i++) {
			lbValue src = lb_soa_field_elem_ptr(p, addr.addr, addr.swizzle_soa.indices[i], addr.swizzle_soa.index);
			lbValue dst = lb_emit_array_epi(p, res.addr, i);
			lb_emit_store(p, dst, lb_emit_load(p, src));
		}
		return lb_addr_load(p, res);
	}  else if (addr.kind == lbAddr_SwizzleLarge) {
		Type *array_type = base_type(addr.swizzle_large.type);
		GB_ASSERT(array_type->kind == Type_Array);

		unsigned res_align = cast(unsigned)type_align_of(addr.swizzle_large.type);
		gb_unused(res_align);

		lbAddr res = lb_add_local_generated(p, addr.swizzle_large.type, false);
		lbValue ptr = lb_addr_get_ptr(p, res);
		GB_ASSERT(is_type_pointer(ptr.type));

		for_array(i, addr.swizzle_large.indices) {
			i32 index = addr.swizzle_large.indices[i];
			lbValue dst = lb_emit_array_epi(p, ptr, i);
			lbValue src = lb_emit_array_epi(p, addr.addr, index);
			lb_emit_store(p, dst, lb_emit_load(p, src));
		}

		return lb_addr_load(p, res);
	}

	if (is_type_proc(addr.addr.type)) {
		return addr.addr;
	}
	return lb_emit_load(p, addr.addr);
}

gb_internal lbValue lb_const_union_tag(lbModule *m, Type *u, Type *v) {
	return lb_const_value(m, union_tag_type(u), exact_value_i64(union_variant_index_checked(u, v)));
}

gb_internal lbValue lb_emit_union_tag_ptr(lbProcedure *p, lbValue u) {
	Type *t = u.type;
	GB_ASSERT_MSG(is_type_pointer(t) &&
	              is_type_union(type_deref(t)), "%s", type_to_string(t));
	Type *ut = type_deref(t);

	GB_ASSERT(!is_type_union_maybe_pointer_original_alignment(ut));
	GB_ASSERT(!is_type_union_maybe_pointer(ut));
	GB_ASSERT(type_size_of(ut) > 0);

	Type *tag_type = union_tag_type(ut);

	LLVMTypeRef uvt = llvm_addr_type(p->module, u);
	unsigned element_count = LLVMCountStructElementTypes(uvt);
	GB_ASSERT_MSG(element_count >= 2, "element_count=%u (%s) != (%s)", element_count, type_to_string(ut), LLVMPrintTypeToString(uvt));


	LLVMValueRef ptr = u.value;
	ptr = LLVMBuildPointerCast(p->builder, ptr, LLVMPointerType(uvt, 0), "");

	lbValue tag_ptr = {};
	tag_ptr.value = LLVMBuildStructGEP2(p->builder, uvt, ptr, 1, "");
	tag_ptr.type = alloc_type_pointer(tag_type);
	tag_ptr.value = LLVMBuildPointerCast(p->builder, tag_ptr.value, lb_type(p->module, tag_ptr.type), "");
	return tag_ptr;
}

gb_internal lbValue lb_emit_union_tag_value(lbProcedure *p, lbValue u) {
	lbValue ptr = lb_address_from_load_or_generate_local(p, u);
	lbValue tag_ptr = lb_emit_union_tag_ptr(p, ptr);
	return lb_emit_load(p, tag_ptr);
}

// pointer to the variant data at the start of the union
gb_internal lbValue lb_emit_union_variant_ptr(lbProcedure *p, lbValue u, Type *variant_type) {
	Type *ut = base_type(type_deref(u.type));
	GB_ASSERT(ut->kind == Type_Union);
	Type *ptr_type = alloc_type_pointer(variant_type);

	// constant GEPs can't have metadata,
	// lb_known_address_alignment resolves it from the global's alignment and the GEP offsets
	if (ut->Union.custom_align == 0 || lb_is_const(u)) {
		return lb_emit_conv(p, u, ptr_type);
	}

	// a union #align(N) can be below the variant's alignment,
	// so the ptr is a zero-offset GEP with N as its max align metadata
	// (a ptr cast wouldn't work, no instruction to put the metadata on)
	lbModule *m = p->module;
	LLVMValueRef indices[1] = {llvm_zero(m)};
	lbValue res = {};
	res.type = ptr_type;
	res.value = LLVMBuildGEP2(p->builder, lb_type(m, t_u8), u.value, indices, 1, "");
	lb_set_metadata_custom_u64(m, res.value, ODIN_METADATA_MAX_ALIGN, cast(u64)ut->Union.custom_align);
	return res;
}


gb_internal void lb_emit_store_union_variant_tag(lbProcedure *p, lbValue parent, Type *variant_type) {
	Type *t = type_deref(parent.type);
	GB_ASSERT(is_type_union(t));

	if (is_type_union_maybe_pointer(t) || type_size_of(t) == 0) {
		// No tag needed!
	} else {
		lbValue tag_ptr = lb_emit_union_tag_ptr(p, parent);
		lbValue tag = lb_const_union_tag(p->module, t, variant_type);
		lb_emit_store(p, tag_ptr, tag);
	}
}

gb_internal void lb_emit_store_union_variant(lbProcedure *p, lbValue parent, lbValue variant, Type *variant_type) {
	Type *pt = base_type(type_deref(parent.type));
	GB_ASSERT(pt->kind == Type_Union);

	GB_ASSERT_MSG(union_is_variant_of(pt, variant_type), "%s %s", type_to_string(pt), type_to_string(variant_type));

	if (pt->Union.kind == UnionType_shared_nil) {
		GB_ASSERT(type_size_of(variant_type));

		lbBlock *if_nil     = lb_create_block(p, "shared_nil.if_nil");
		lbBlock *if_not_nil = lb_create_block(p, "shared_nil.if_not_nil");
		lbBlock *done       = lb_create_block(p, "shared_nil.done");

		lbValue cond_is_nil = lb_emit_comp_against_nil(p, Token_CmpEq, variant);
		lb_emit_if(p, cond_is_nil, if_nil, if_not_nil);

		lb_start_block(p, if_nil);
		lb_emit_store(p, parent, lb_const_nil(p->module, type_deref(parent.type)));
		lb_emit_jump(p, done);

		lb_start_block(p, if_not_nil);
		lbValue underlying = lb_emit_conv(p, parent, alloc_type_pointer(variant_type));
		lb_emit_store(p, underlying, variant);
		lb_emit_store_union_variant_tag(p, parent, variant_type);
		lb_emit_jump(p, done);

		lb_start_block(p, done);


	} else {
		if (type_size_of(variant_type) == 0) {
			unsigned alignment = 1;
			lb_mem_zero_ptr_internal(p, parent.value, pt->Union.variant_block_size, alignment, false);
		} else {
			lbValue underlying = lb_emit_conv(p, parent, alloc_type_pointer(variant_type));
			lb_emit_store(p, underlying, variant);
		}
		lb_emit_store_union_variant_tag(p, parent, variant_type);
	}
}


gb_internal void lb_clone_struct_type(LLVMTypeRef dst, LLVMTypeRef src) {
	TEMPORARY_ALLOCATOR_GUARD();
	unsigned field_count = LLVMCountStructElementTypes(src);
	LLVMTypeRef *fields = gb_alloc_array(temporary_allocator(), LLVMTypeRef, field_count);
	LLVMGetStructElementTypes(src, fields);
	LLVMStructSetBody(dst, fields, field_count, LLVMIsPackedStruct(src));
}

gb_internal DeclInfo *lb_enclosing_proc_decl(DeclInfo *decl) {
	for (DeclInfo *d = decl->parent; d != nullptr; d = d->parent) {
		if (d->proc_lit != nullptr) {
			return d;
		}
	}
	return nullptr;
}

gb_internal String lb_local_proc_name(lbModule *m, DeclInfo *decl) {
	String *cached = decl->proc->local_proc_name.load();
	if (cached != nullptr) {
		return *cached;
	}

	String prefix = str_lit("_proclit");
	if (DeclInfo *enclosing = lb_enclosing_proc_decl(decl)) {
		Entity *pe = enclosing->entity.load();
		if (pe != nullptr && !pe->Procedure.is_anonymous && lb_enclosing_proc_decl(enclosing) == nullptr) {
			prefix = lb_get_entity_name(m, pe);
		} else {
			prefix = lb_local_proc_name(m, enclosing);
		}
	}

	String name = {};
	Entity *e = decl->entity.load();
	if (e != nullptr && !e->Procedure.is_anonymous) {
		// NOTE(bill): parent.name-guid, named by declaration position (and type, for polymorphic instances, which share it)
		String pd_name = (e->flags & EntityFlag_CustomLinkName) ? e->Procedure.link_name : e->token.string;
		isize name_len = prefix.len + 1 + pd_name.len + 1 + 10 + 1 + 16 + 1;
		char *name_text = gb_alloc_array(permanent_allocator(), char, name_len);
		i32 guid = e->token.pos.offset;
		if (decl->proc->para_poly_original != nullptr) {
			name_len = gb_snprintf(name_text, name_len, "%.*s" ABI_PKG_NAME_SEPARATOR "%.*s-%d-%llx", LIT(prefix), LIT(pd_name), guid,
			                       cast(unsigned long long)type_hash_canonical_type(proc_entity_full_type(e)));
		} else {
			name_len = gb_snprintf(name_text, name_len, "%.*s" ABI_PKG_NAME_SEPARATOR "%.*s-%d", LIT(prefix), LIT(pd_name), guid);
		}
		name = make_string(cast(u8 *)name_text, name_len-1);
	} else {
		// NOTE(bill): parent$anon-pkg:file:offset, named by position rather than a counter, as the order these are generated in varies
		// A literal in a specialized polymorphic signature (e.g. a parameter's default) also gets that signature's type hash,
		// as every specialization checks its own copy of it at the same position
		TokenPos pos = ast_token(decl->proc_lit).pos;
		AstFile *lit_file = decl->proc_lit->file();
		String lit_pkg  = (lit_file && lit_file->pkg) ? lit_file->pkg->name : str_lit("");
		String lit_name = lit_file ? filename_without_directory(lit_file->fullpath) : str_lit("");
		isize name_len = prefix.len + lit_pkg.len + lit_name.len + 6 + 2 + 11 + 1 + 16 + 1;
		char *name_text = gb_alloc_array(permanent_allocator(), char, name_len);
		Type *signature = decl->proc->enclosing_signature;
		if (signature != nullptr && signature->kind == Type_Proc && signature->Proc.is_poly_specialized) {
			name_len = gb_snprintf(name_text, name_len, "%.*s$anon-%.*s:%.*s:%d-%llx", LIT(prefix), LIT(lit_pkg), LIT(lit_name), pos.offset,
			                       cast(unsigned long long)type_hash_canonical_type(signature));
		} else {
			name_len = gb_snprintf(name_text, name_len, "%.*s$anon-%.*s:%.*s:%d", LIT(prefix), LIT(lit_pkg), LIT(lit_name), pos.offset);
		}
		name = make_string(cast(u8 *)name_text, name_len-1);
	}

	String *s = permanent_alloc_item<String>();
	*s = name;
	if (!decl->proc->local_proc_name.compare_exchange_strong(cached, s)) {
		return *cached;
	}
	return name;
}

gb_internal String lb_get_entity_name(lbModule *m, Entity *e) {
	GB_ASSERT(m != nullptr);
	GB_ASSERT(e != nullptr);
	if (e->kind == Entity_Procedure && !e->Procedure.is_foreign && e->decl_info != nullptr && e->decl_info->proc_lit != nullptr &&
	    lb_enclosing_proc_decl(e->decl_info) != nullptr) {
		return lb_local_proc_name(m, e->decl_info);
	}
	if (e->kind == Entity_Procedure && e->Procedure.link_name.len != 0) {
		// NOTE: a name given by the checker (e.g. `@(link_name)` or `foreign`), so it is set before code generation
		return e->Procedure.link_name;
	}

	String *cached = e->ir_mangled_name.load();
	if (cached != nullptr) {
		return *cached;
	}

	if (e->pkg == nullptr) {
		return e->token.string;
	}

	gbString w = string_canonical_entity_name(heap_allocator(), e);
	defer (gb_string_free(w));

	// NOTE: with `-use-separate-modules`, modules are generated in parallel and may name the same entity at the same time,
	// so publish the whole name at once, and leave `link_name` alone as other threads read it whilst canonicalizing names
	String *s = permanent_alloc_item<String>();
	*s = copy_string(permanent_allocator(), make_string(cast(u8 const *)w, gb_string_length(w)));
	if (!e->ir_mangled_name.compare_exchange_strong(cached, s)) {
		return *cached;
	}
	return *s;
}


gb_internal LLVMTypeRef lb_type_internal_for_procedures_raw(lbModule *m, Type *type) {
	Type *original_type = type;
	type = base_type(original_type);
	GB_ASSERT(type->kind == Type_Proc);

	mutex_lock(&m->func_raw_types_mutex);

	// NOTE: `map_get` returns an interior pointer into the map's storage, which another codegen thread's
	// `map_set` (below) can free by growing/rehashing the map. Read the value out *while still holding the
	// lock*; dereferencing `found` after unlocking is a data race that can return a freed/garbage type.
	LLVMTypeRef *found = map_get(&m->func_raw_types, type);
	LLVMTypeRef found_type = found ? *found : nullptr;

	mutex_unlock(&m->func_raw_types_mutex);

	if (found_type != nullptr) {
		return found_type;
	}

	unsigned param_count = 0;

	if (type->Proc.param_count != 0) {
		GB_ASSERT(type->Proc.params->kind == Type_Tuple);
		for_array(i, type->Proc.params->Tuple.variables) {
			Entity *e = type->Proc.params->Tuple.variables[i];
			if (e->kind != Entity_Variable) {
				continue;
			}
			if (e->flags & EntityFlag_CVarArg) {
				continue;
			}
			param_count += 1;
		}
	}
	m->internal_type_level += 1;
	defer (m->internal_type_level -= 1);

	bool return_is_tuple = false;
	LLVMTypeRef ret = nullptr;
	LLVMTypeRef *params = gb_alloc_array(permanent_allocator(), LLVMTypeRef, param_count);
	bool *params_by_ptr = gb_alloc_array(permanent_allocator(), bool, param_count);
	if (type->Proc.result_count != 0) {
		Type *single_ret = reduce_tuple_to_single_type(type->Proc.results);
		if (is_type_proc(single_ret)) {
			single_ret = t_rawptr;
		}
		ret = lb_type(m, single_ret);
		if (is_type_tuple(single_ret)) {
			return_is_tuple = true;
		}
		if (is_type_boolean(single_ret) &&
		    is_calling_convention_none(type->Proc.calling_convention) &&
		    type_size_of(single_ret) <= 1) {
			ret = LLVMInt1TypeInContext(m->ctx);
		}
	}

	unsigned param_index = 0;
	if (type->Proc.param_count != 0) {
		GB_ASSERT(type->Proc.params->kind == Type_Tuple);
		for_array(i, type->Proc.params->Tuple.variables) {
			Entity *e = type->Proc.params->Tuple.variables[i];
			if (e->kind != Entity_Variable) {
				continue;
			}
			if (e->flags & EntityFlag_CVarArg) {
				continue;
			}
			Type *e_type = reduce_tuple_to_single_type(e->type);

			bool param_is_by_ptr = false;
			LLVMTypeRef param_type = nullptr;
			if (e->flags & EntityFlag_ByPtr) {
				// it will become a pointer afterwards by making it indirect
				param_type = lb_type(m, e_type);
				param_is_by_ptr = true;
			} else if (is_type_boolean(e_type) &&
			    type_size_of(e_type) <= 1) {
				param_type = LLVMInt1TypeInContext(m->ctx);
			} else {
				if (is_type_proc(e_type)) {
					param_type = lb_type(m, t_rawptr);
				} else {
					param_type = lb_type(m, e_type);
				}
			}

			params_by_ptr[param_index] = param_is_by_ptr;
			params[param_index++] = param_type;
		}
	}
	GB_ASSERT(param_index == param_count);
	lbFunctionType *ft = lb_get_abi_info(m, params, param_count, ret, ret != nullptr, return_is_tuple, type->Proc.calling_convention, type);
	{
		for_array(j, ft->args) {
			auto arg = ft->args[j];
			GB_ASSERT_MSG(LLVMGetTypeContext(arg.type) == ft->ctx,
			              "\n\t%s %td/%td"
			              "\n\tArgTypeCtx: %p\n\tCurrentCtx: %p\n\tGlobalCtx:  %p",
			              LLVMPrintTypeToString(arg.type),
			              j, ft->args.count,
			              LLVMGetTypeContext(arg.type), ft->ctx);
		}
		GB_ASSERT_MSG(LLVMGetTypeContext(ft->ret.type) == ft->ctx,
		              "\n\t%s"
		              "\n\tRetTypeCtx: %p\n\tCurrentCtx: %p\n\tGlobalCtx:  %p",
		              LLVMPrintTypeToString(ft->ret.type),
		              LLVMGetTypeContext(ft->ret.type), ft->ctx);
	}
	for (unsigned i = 0; i < param_count; i++) {
		if (params_by_ptr[i]) {
			// NOTE(bill): The parameter needs to be passed "indirectly", override it
			ft->args[i].kind = lbArg_Indirect;
			ft->args[i].attribute = nullptr;
			ft->args[i].align_attribute = nullptr;
			ft->args[i].byval_alignment = 0;
			ft->args[i].is_byval = false;
			ft->args[i].expand = false;
		}
	}

	map_set(&m->function_type_map, type, ft);
	LLVMTypeRef new_abi_fn_type = lb_function_type_to_llvm_raw(ft, type->Proc.c_vararg);

	GB_ASSERT_MSG(LLVMGetTypeContext(new_abi_fn_type) == m->ctx,
	              "\n\tFuncTypeCtx: %p\n\tCurrentCtx:  %p\n\tGlobalCtx:   %p",
	              LLVMGetTypeContext(new_abi_fn_type), m->ctx);

	mutex_lock(&m->func_raw_types_mutex);
	map_set(&m->func_raw_types, type, new_abi_fn_type);
	mutex_unlock(&m->func_raw_types_mutex);

	return new_abi_fn_type;
}


gb_internal LLVMTypeRef lb_type_internal_union_block_type(lbModule *m, Type *type) {
	GB_ASSERT(type->kind == Type_Union);

	if (type->Union.variants.count <= 0) {
		return nullptr;
	}
	if (type->Union.variants.count == 1) {
		return lb_type(m, type->Union.variants[0]);
	}

	i64 align = type_align_of(type);

	unsigned block_size = cast(unsigned)type->Union.variant_block_size;
	if (block_size == 0) {
		return lb_type_padding_filler(m, block_size, align);
	}

	bool all_pointers = align == build_context.ptr_size;
	for (isize i = 0; all_pointers && i < type->Union.variants.count; i++) {
		Type *t = type->Union.variants[i];
		if (!is_type_internally_pointer_like(t)) {
			all_pointers = false;
		}
	}
	if (all_pointers) {
		return lb_type(m, t_rawptr);
	}

	{
		Type *pt = type->Union.variants[0];
		for (isize i = 1; i < type->Union.variants.count; i++) {
			Type *t = type->Union.variants[i];
			if (!are_types_identical(pt, t)) {
				goto end_check_for_all_the_same;
			}
		}
		return lb_type(m, pt);
	} end_check_for_all_the_same:;

	{
		Type *first_different = nullptr;
		for (isize i = 0; i < type->Union.variants.count; i++) {
			Type *t = type->Union.variants[i];
			if (type_size_of(t) == 0) {
				continue;
			}
			if (first_different == nullptr) {
				first_different = t;
			} else if (!are_types_identical(first_different, t)) {
				goto end_rest_zero_except_one;
			}
		}
		if (first_different != nullptr) {
			return lb_type(m, first_different);
		}
	} end_rest_zero_except_one:;

	// {
	// 	LLVMTypeRef first_different = nullptr;
	// 	for (isize i = 0; i < type->Union.variants.count; i++) {
	// 		Type *t = type->Union.variants[i];
	// 		if (type_size_of(t) == 0) {
	// 			continue;
	// 		}
	// 		if (first_different == nullptr) {
	// 			first_different = lb_type(m, base_type(t));
	// 		} else {
	// 			LLVMTypeRef llvm_t = lb_type(m, base_type(t));
	// 			if (llvm_t != first_different) {
	// 				goto end_rest_zero_except_one_llvm_like;
	// 			}
	// 		}
	// 	}
	// 	if (first_different != nullptr) {
	// 		return first_different;
	// 	}
	// } end_rest_zero_except_one_llvm_like:;


	return lb_type_padding_filler(m, block_size, align);
}


gb_internal LLVMTypeRef lb_type_internal(lbModule *m, Type *type) {
	LLVMContextRef ctx = m->ctx;
	i64 size = type_size_of(type); // Check size
	gb_unused(size);

	GB_ASSERT(type != t_invalid);

	bool bigger_int = build_context.ptr_size != build_context.int_size;

	switch (type->kind) {
	case Type_Basic:
		switch (type->Basic.kind) {
		case Basic_llvm_bool: return LLVMInt1TypeInContext(ctx);
		case Basic_bool:      return LLVMInt8TypeInContext(ctx);
		case Basic_b8:        return LLVMInt8TypeInContext(ctx);
		case Basic_b16:       return LLVMInt16TypeInContext(ctx);
		case Basic_b32:       return LLVMInt32TypeInContext(ctx);
		case Basic_b64:       return LLVMInt64TypeInContext(ctx);

		case Basic_i8:   return LLVMInt8TypeInContext(ctx);
		case Basic_u8:   return LLVMInt8TypeInContext(ctx);
		case Basic_i16:  return LLVMInt16TypeInContext(ctx);
		case Basic_u16:  return LLVMInt16TypeInContext(ctx);
		case Basic_i32:  return LLVMInt32TypeInContext(ctx);
		case Basic_u32:  return LLVMInt32TypeInContext(ctx);
		case Basic_i64:  return LLVMInt64TypeInContext(ctx);
		case Basic_u64:  return LLVMInt64TypeInContext(ctx);
		case Basic_i128: return LLVMInt128TypeInContext(ctx);
		case Basic_u128: return LLVMInt128TypeInContext(ctx);

		case Basic_rune: return LLVMInt32TypeInContext(ctx);


		case Basic_f16: return LLVMHalfTypeInContext(ctx);
		case Basic_f32: return LLVMFloatTypeInContext(ctx);
		case Basic_f64: return LLVMDoubleTypeInContext(ctx);

		case Basic_f16le: return LLVMHalfTypeInContext(ctx);
		case Basic_f32le: return LLVMFloatTypeInContext(ctx);
		case Basic_f64le: return LLVMDoubleTypeInContext(ctx);

		case Basic_f16be: return LLVMHalfTypeInContext(ctx);
		case Basic_f32be: return LLVMFloatTypeInContext(ctx);
		case Basic_f64be: return LLVMDoubleTypeInContext(ctx);

		case Basic_complex32:
			{
				char const *name = "..complex32";
				LLVMTypeRef type = LLVMGetTypeByName(m->mod, name);
				if (type != nullptr) {
					return type;
				}
				type = LLVMStructCreateNamed(ctx, name);
				LLVMTypeRef fields[2] = {
					lb_type(m, t_f16),
					lb_type(m, t_f16),
				};
				LLVMStructSetBody(type, fields, 2, false);
				return type;
			}
		case Basic_complex64:
			{
				char const *name = "..complex64";
				LLVMTypeRef type = LLVMGetTypeByName(m->mod, name);
				if (type != nullptr) {
					return type;
				}
				type = LLVMStructCreateNamed(ctx, name);
				LLVMTypeRef fields[2] = {
					lb_type(m, t_f32),
					lb_type(m, t_f32),
				};
				LLVMStructSetBody(type, fields, 2, false);
				return type;
			}
		case Basic_complex128:
			{
				char const *name = "..complex128";
				LLVMTypeRef type = LLVMGetTypeByName(m->mod, name);
				if (type != nullptr) {
					return type;
				}
				type = LLVMStructCreateNamed(ctx, name);
				LLVMTypeRef fields[2] = {
					lb_type(m, t_f64),
					lb_type(m, t_f64),
				};
				LLVMStructSetBody(type, fields, 2, false);
				return type;
			}

		case Basic_quaternion64:
			{
				char const *name = "..quaternion64";
				LLVMTypeRef type = LLVMGetTypeByName(m->mod, name);
				if (type != nullptr) {
					return type;
				}
				type = LLVMStructCreateNamed(ctx, name);
				LLVMTypeRef fields[4] = {
					lb_type(m, t_f16),
					lb_type(m, t_f16),
					lb_type(m, t_f16),
					lb_type(m, t_f16),
				};
				LLVMStructSetBody(type, fields, 4, false);
				return type;
			}
		case Basic_quaternion128:
			{
				char const *name = "..quaternion128";
				LLVMTypeRef type = LLVMGetTypeByName(m->mod, name);
				if (type != nullptr) {
					return type;
				}
				type = LLVMStructCreateNamed(ctx, name);
				LLVMTypeRef fields[4] = {
					lb_type(m, t_f32),
					lb_type(m, t_f32),
					lb_type(m, t_f32),
					lb_type(m, t_f32),
				};
				LLVMStructSetBody(type, fields, 4, false);
				return type;
			}
		case Basic_quaternion256:
			{
				char const *name = "..quaternion256";
				LLVMTypeRef type = LLVMGetTypeByName(m->mod, name);
				if (type != nullptr) {
					return type;
				}
				type = LLVMStructCreateNamed(ctx, name);
				LLVMTypeRef fields[4] = {
					lb_type(m, t_f64),
					lb_type(m, t_f64),
					lb_type(m, t_f64),
					lb_type(m, t_f64),
				};
				LLVMStructSetBody(type, fields, 4, false);
				return type;
			}

		case Basic_int:  return LLVMIntTypeInContext(ctx, 8*cast(unsigned)build_context.int_size);
		case Basic_uint: return LLVMIntTypeInContext(ctx, 8*cast(unsigned)build_context.int_size);

		case Basic_uintptr: return LLVMIntTypeInContext(ctx, 8*cast(unsigned)build_context.ptr_size);

		case Basic_rawptr: return LLVMPointerType(LLVMInt8TypeInContext(ctx), 0);
		case Basic_string:
			{
				char const *name = "..string";
				LLVMTypeRef type = LLVMGetTypeByName(m->mod, name);
				if (type != nullptr) {
					return type;
				}
				type = LLVMStructCreateNamed(ctx, name);

				if (build_context.metrics.ptr_size < build_context.metrics.int_size) {
					GB_ASSERT(build_context.metrics.ptr_size == 4);
					GB_ASSERT(build_context.metrics.int_size == 8);
					LLVMTypeRef fields[3] = {
						LLVMPointerType(lb_type(m, t_u8), 0),
						lb_type(m, t_i32),
						lb_type(m, t_int),
					};
					LLVMStructSetBody(type, fields, 3, false);
				} else {
					LLVMTypeRef fields[2] = {
						LLVMPointerType(lb_type(m, t_u8), 0),
						lb_type(m, t_int),
					};
					LLVMStructSetBody(type, fields, 2, false);
				}
				return type;
			}
		case Basic_cstring: return LLVMPointerType(LLVMInt8TypeInContext(ctx), 0);


		case Basic_string16:
			{
				char const *name = "..string16";
				LLVMTypeRef type = LLVMGetTypeByName(m->mod, name);
				if (type != nullptr) {
					return type;
				}
				type = LLVMStructCreateNamed(ctx, name);

				if (build_context.metrics.ptr_size < build_context.metrics.int_size) {
					GB_ASSERT(build_context.metrics.ptr_size == 4);
					GB_ASSERT(build_context.metrics.int_size == 8);
					LLVMTypeRef fields[3] = {
						LLVMPointerType(lb_type(m, t_u16), 0),
						lb_type(m, t_i32),
						lb_type(m, t_int),
					};
					LLVMStructSetBody(type, fields, 3, false);
				} else {
					LLVMTypeRef fields[2] = {
						LLVMPointerType(lb_type(m, t_u16), 0),
						lb_type(m, t_int),
					};
					LLVMStructSetBody(type, fields, 2, false);
				}
				return type;
			}
		case Basic_cstring16: return LLVMPointerType(LLVMInt16TypeInContext(ctx), 0);

		case Basic_any:
			{
				char const *name = "..any";
				LLVMTypeRef type = LLVMGetTypeByName(m->mod, name);
				if (type != nullptr) {
					return type;
				}
				type = LLVMStructCreateNamed(ctx, name);
				if (build_context.ptr_size == 4) {
					LLVMTypeRef fields[3] = {
						lb_type(m, t_rawptr),
						lb_type_padding_filler(m, build_context.ptr_size, build_context.ptr_size), // padding
						lb_type(m, t_typeid),
					};
					LLVMStructSetBody(type, fields, 3, false);
				} else {
					LLVMTypeRef fields[2] = {
						lb_type(m, t_rawptr),
						lb_type(m, t_typeid),
					};
					LLVMStructSetBody(type, fields, 2, false);
				}
				return type;
			}

		case Basic_typeid: return LLVMIntTypeInContext(m->ctx, 64);

		// Endian Specific Types
		case Basic_i16le:  return LLVMInt16TypeInContext(ctx);
		case Basic_u16le:  return LLVMInt16TypeInContext(ctx);
		case Basic_i32le:  return LLVMInt32TypeInContext(ctx);
		case Basic_u32le:  return LLVMInt32TypeInContext(ctx);
		case Basic_i64le:  return LLVMInt64TypeInContext(ctx);
		case Basic_u64le:  return LLVMInt64TypeInContext(ctx);
		case Basic_i128le: return LLVMInt128TypeInContext(ctx);
		case Basic_u128le: return LLVMInt128TypeInContext(ctx);

		case Basic_i16be:  return LLVMInt16TypeInContext(ctx);
		case Basic_u16be:  return LLVMInt16TypeInContext(ctx);
		case Basic_i32be:  return LLVMInt32TypeInContext(ctx);
		case Basic_u32be:  return LLVMInt32TypeInContext(ctx);
		case Basic_i64be:  return LLVMInt64TypeInContext(ctx);
		case Basic_u64be:  return LLVMInt64TypeInContext(ctx);
		case Basic_i128be: return LLVMInt128TypeInContext(ctx);
		case Basic_u128be: return LLVMInt128TypeInContext(ctx);

		// Untyped types
		case Basic_UntypedBool:       GB_PANIC("Basic_UntypedBool"); break;
		case Basic_UntypedInteger:    GB_PANIC("Basic_UntypedInteger"); break;
		case Basic_UntypedFloat:      GB_PANIC("Basic_UntypedFloat"); break;
		case Basic_UntypedComplex:    GB_PANIC("Basic_UntypedComplex"); break;
		case Basic_UntypedQuaternion: GB_PANIC("Basic_UntypedQuaternion"); break;
		case Basic_UntypedString:     GB_PANIC("Basic_UntypedString"); break;
		case Basic_UntypedRune:       GB_PANIC("Basic_UntypedRune"); break;
		case Basic_UntypedNil:        GB_PANIC("Basic_UntypedNil"); break;
		case Basic_UntypedUninit:     GB_PANIC("Basic_UntypedUninit"); break;
		}
		break;
	case Type_Named:
		{
			Type *base = base_type(type->Named.base);

			switch (base->kind) {
			case Type_Basic:
				return lb_type_internal(m, base);

			case Type_Named:
			case Type_Generic:
				GB_PANIC("INVALID TYPE");
				break;

			case Type_Pointer:
			case Type_Array:
			case Type_EnumeratedArray:
			case Type_Slice:
			case Type_DynamicArray:
			case Type_Map:
			case Type_Enum:
			case Type_BitSet:
			case Type_SimdVector:
				return lb_type_internal(m, base);

			case Type_Proc:
				// TODO(bill): Deal with this correctly. Can this be named?
				return lb_type_internal(m, base);

			case Type_Tuple:
				return lb_type_internal(m, base);
			}

			LLVMTypeRef *found = map_get(&m->types, base);
			if (found) {
				LLVMTypeKind kind = LLVMGetTypeKind(*found);
				if (kind == LLVMStructTypeKind) {
					char const *name = alloc_cstring(permanent_allocator(), lb_get_entity_name(m, type->Named.type_name));
					LLVMTypeRef llvm_type = LLVMGetTypeByName(m->mod, name);
					if (llvm_type != nullptr) {
						return llvm_type;
					}
					llvm_type = LLVMStructCreateNamed(ctx, name);
					LLVMTypeRef found_val = *found;
					map_set(&m->types, type, llvm_type);
					lb_clone_struct_type(llvm_type, found_val);
					return llvm_type;
				}
			}

			switch (base->kind) {
			case Type_Struct:
			case Type_Union:
				{
					char const *name = alloc_cstring(permanent_allocator(), lb_get_entity_name(m, type->Named.type_name));
					LLVMTypeRef llvm_type = LLVMGetTypeByName(m->mod, name);
					if (llvm_type != nullptr) {
						return llvm_type;
					}
					llvm_type = LLVMStructCreateNamed(ctx, name);
					map_set(&m->types, type, llvm_type);
					lb_clone_struct_type(llvm_type, lb_type(m, base));

					if (base->kind == Type_Struct) {
						map_set(&m->struct_field_remapping, cast(void *)llvm_type, lb_get_struct_remapping(m, base));
						map_set(&m->struct_field_remapping, cast(void *)type, lb_get_struct_remapping(m, base));
					}

					return llvm_type;
				}
			}


			return lb_type_internal(m, base);
		}

	case Type_Pointer:
		return LLVMPointerType(lb_type(m, type->Pointer.elem), 0);

	case Type_MultiPointer:
		return LLVMPointerType(lb_type(m, type->Pointer.elem), 0);

	case Type_Array: {
		m->internal_type_level += 1;
		LLVMTypeRef t = llvm_array_type(lb_type(m, type->Array.elem), type->Array.count);
		m->internal_type_level -= 1;
		return t;
	}

	case Type_EnumeratedArray: {
		m->internal_type_level += 1;
		LLVMTypeRef t = llvm_array_type(lb_type(m, type->EnumeratedArray.elem), type->EnumeratedArray.count);
		m->internal_type_level -= 1;
		return t;
	}

	case Type_Slice:
		{
			if (bigger_int) {
				LLVMTypeRef fields[3] = {
					LLVMPointerType(lb_type(m, type->Slice.elem), 0), // data
					lb_type_padding_filler(m, build_context.ptr_size, build_context.ptr_size), // padding
					lb_type(m, t_int), // len
				};
				return LLVMStructTypeInContext(ctx, fields, gb_count_of(fields), false);
			} else {
				LLVMTypeRef fields[2] = {
					LLVMPointerType(lb_type(m, type->Slice.elem), 0), // data
					lb_type(m, t_int), // len
				};
				return LLVMStructTypeInContext(ctx, fields, gb_count_of(fields), false);
			}
		}
		break;

	case Type_DynamicArray:
		{
			if (bigger_int) {
				LLVMTypeRef fields[5] = {
					LLVMPointerType(lb_type(m, type->DynamicArray.elem), 0), // data
					lb_type_padding_filler(m, build_context.ptr_size, build_context.ptr_size), // padding
					lb_type(m, t_int), // len
					lb_type(m, t_int), // cap
					lb_type(m, t_allocator), // allocator
				};
				return LLVMStructTypeInContext(ctx, fields, gb_count_of(fields), false);
			} else {
				LLVMTypeRef fields[4] = {
					LLVMPointerType(lb_type(m, type->DynamicArray.elem), 0), // data
					lb_type(m, t_int), // len
					lb_type(m, t_int), // cap
					lb_type(m, t_allocator), // allocator
				};
				return LLVMStructTypeInContext(ctx, fields, gb_count_of(fields), false);
			}
		}
		break;

	case Type_FixedCapacityDynamicArray:
		{
			unsigned field_count = 0;

			LLVMTypeRef fields[4] = {};
			m->internal_type_level += 1;
			fields[field_count++] = llvm_array_type(lb_type(m, type->FixedCapacityDynamicArray.elem), type->FixedCapacityDynamicArray.capacity);
			m->internal_type_level -= 1;

			i64 size = type_size_of(type);
			i64 padding = type->FixedCapacityDynamicArray.padding_needed;
			if (padding > 0) {
				fields[field_count++] = lb_type_padding_filler(m, padding, 1); // padding
			}

			fields[field_count++] = lb_type(m, t_int); // len

			// an over-aligned elem (e.g. a matrix) needs more tail padding than LLVM's own alignment gives
			i64 tail = size - type_size_of(type->FixedCapacityDynamicArray.elem)*type->FixedCapacityDynamicArray.capacity - padding - build_context.int_size;
			if (tail > 0) {
				fields[field_count++] = lb_type_padding_filler(m, tail, 1);
			}

			return LLVMStructTypeInContext(ctx, fields, field_count, false);
		}
		break;

	case Type_Map:
		init_map_internal_debug_types(type);
		GB_ASSERT(t_raw_map != nullptr);
		return lb_type_internal(m, t_raw_map);

	case Type_Struct:
		{
			type_set_offsets(type);

			i64 full_type_size = type_size_of(type);
			i64 full_type_align = type_align_of(type);
			GB_ASSERT(full_type_size % full_type_align == 0);

			bool requires_packing = type->Struct.is_packed;

			if (type->Struct.is_raw_union) {
				lbStructFieldRemapping field_remapping = {};
				slice_init(&field_remapping, permanent_allocator(), 1);

				LLVMTypeRef fields[1] = {};
				fields[0] = lb_type_padding_filler(m, full_type_size, full_type_align);
				field_remapping[0] = 0;

				LLVMTypeRef struct_type = LLVMStructTypeInContext(ctx, fields, gb_count_of(fields), requires_packing);
				map_set(&m->struct_field_remapping, cast(void *)struct_type, field_remapping);
				map_set(&m->struct_field_remapping, cast(void *)type, field_remapping);
				return struct_type;
			}

			bool is_soa_struct = type->Struct.soa_kind != StructSoa_None;
			LLVMTypeRef named_struct_type = nullptr;
			if (is_soa_struct) {
				// NOTE(bill): SOA structs are anonymous and may be recursive
				// (e.g. `#soa[]T` where `T` itself contains a field of type
				// `#soa[]T`). Register an opaque named struct up front so that any
				// recursive field references resolve to it instead of recursing
				// infinitely.
				gbString soa_name = temp_canonical_string(type);
				named_struct_type = LLVMGetTypeByName(m->mod, soa_name);
				if (named_struct_type == nullptr) {
					named_struct_type = LLVMStructCreateNamed(ctx, soa_name);
				}
				map_set(&m->types, type, named_struct_type);
			}

			lbStructFieldRemapping field_remapping = {};
			slice_init(&field_remapping, permanent_allocator(), type->Struct.fields.count);

			m->internal_type_level += 1;
			defer (m->internal_type_level -= 1);

			auto fields = array_make<LLVMTypeRef>(temporary_allocator(), 0, type->Struct.fields.count*2 + 2);
			if (are_struct_fields_reordered(type)) {
				// NOTE(bill, 2021-10-02): Minor hack to enforce `llvm_const_named_struct` usage correctly
				LLVMTypeRef padding_type = lb_type_padding_filler(m, 0, type_align_of(type));
				array_add(&fields, padding_type);
			}

			i64 prev_offset = 0;
			for (i32 field_index : struct_fields_index_by_increasing_offset(temporary_allocator(), type)) {
				Entity *field = type->Struct.fields[field_index];
				i64 offset = type->Struct.offsets[field_index];
				GB_ASSERT(offset >= prev_offset);

				i64 padding = offset - prev_offset;
				if (padding != 0) {
					LLVMTypeRef padding_type = lb_type_padding_filler(m, padding, type_align_of(field->type));
					array_add(&fields, padding_type);
				}

				field_remapping[field_index] = cast(i32)fields.count;

				Type *field_type = field->type;
				if (is_type_proc(field_type)) {
					// NOTE(bill, 2022-11-23): Prevent type cycle declaration (e.g. vtable) of procedures
					// because LLVM is dumb with procedure types
					field_type = t_rawptr;
				}

				// max_field_align might misalign items in a way that requires packing
				// so check the alignment of all fields to see if packing is required.
				requires_packing = requires_packing || ((offset % type_align_of(field_type)) != 0);

				LLVMTypeRef field_llvm_type = lb_type(m, field_type);

				// `max_simd_align` can cap a member below what LLVM gives the lowered
				// type. Unpacked, LLVM lays the struct out by its own alignment and the
				// member moves: `struct{i8, #simd[8]f32}` is 48 bytes here and 64 to
				// LLVM on every target that caps the vector at 16.
				i64 natural_align = lb_llvm_natural_alignof(field_llvm_type);
				requires_packing = requires_packing || ((offset % natural_align) != 0) ||
				                   natural_align > full_type_align;

				array_add(&fields, field_llvm_type);

				prev_offset = offset + type_size_of(field->type);
			}

			i64 end_padding = full_type_size-prev_offset;
			if (end_padding > 0) {
				array_add(&fields, lb_type_padding_filler(m, end_padding, 1));
			}

			for_array(i, fields) {
				GB_ASSERT(fields[i] != nullptr);
			}

			LLVMTypeRef struct_type = nullptr;
			if (is_soa_struct) {
				struct_type = named_struct_type;
				LLVMStructSetBody(struct_type, fields.data, cast(unsigned)fields.count, requires_packing);
			} else {
				struct_type = LLVMStructTypeInContext(ctx, fields.data, cast(unsigned)fields.count, requires_packing);
			}
			map_set(&m->struct_field_remapping, cast(void *)struct_type, field_remapping);
			map_set(&m->struct_field_remapping, cast(void *)type, field_remapping);
			#if 0
			GB_ASSERT_MSG(lb_sizeof(struct_type) == full_type_size,
			              "(%lld) %s vs (%lld) %s",
			              cast(long long)lb_sizeof(struct_type), LLVMPrintTypeToString(struct_type),
			              cast(long long)full_type_size, type_to_string(type));
			#endif
			return struct_type;
		}
		break;

	case Type_Union:
		if (type->Union.variants.count == 0) {
			return LLVMStructTypeInContext(ctx, nullptr, 0, false);
		} else {
			// NOTE(bill): The zero size array is used to fix the alignment used in a structure as
			// LLVM takes the first element's alignment as the entire alignment (like C)
			i64 align = type_align_of(type);
			i64 size = type_size_of(type);
			gb_unused(size);

			if (is_type_union_maybe_pointer_original_alignment(type)) {
				LLVMTypeRef fields[] = {lb_type(m, type->Union.variants[0])};
				return LLVMStructTypeInContext(ctx, fields, gb_count_of(fields), false);
			}
			bool is_packed = false;

			auto fields = array_make<LLVMTypeRef>(temporary_allocator(), 0, 4);
			if (is_type_union_maybe_pointer(type)) {
				LLVMTypeRef variant = lb_type(m, type->Union.variants[0]);
				array_add(&fields, variant);
			} else {
				LLVMTypeRef block_type = lb_type_internal_union_block_type(m, type);

				LLVMTypeRef tag_type = lb_type(m, union_tag_type(type));
				array_add(&fields, block_type);
				array_add(&fields, tag_type);
				i64 block_size = lb_sizeof(block_type);
				if (block_size == 0) {
					block_size = type_size_of(type->Union.variants[0]);
				}
				i64 used_size = block_size + lb_sizeof(tag_type);
				i64 padding = size - used_size;
				if (padding > 0) {
					LLVMTypeRef padding_type = lb_type_padding_filler(m, padding, align);
					array_add(&fields, padding_type);
				}
				is_packed = true;
			}

			return LLVMStructTypeInContext(ctx, fields.data, cast(unsigned)fields.count, is_packed);
		}
		break;

	case Type_Enum:
		return lb_type(m, base_enum_type(type));

	case Type_Tuple:
		if (type->Tuple.variables.count == 1) {
			return lb_type(m, type->Tuple.variables[0]->type);
		} else {
			m->internal_type_level += 1;
			defer (m->internal_type_level -= 1);

			unsigned field_count = cast(unsigned)(type->Tuple.variables.count);
			LLVMTypeRef *fields = gb_alloc_array(temporary_allocator(), LLVMTypeRef, field_count);

			for_array(i, type->Tuple.variables) {
				Entity *field = type->Tuple.variables[i];

				LLVMTypeRef param_type = nullptr;
				param_type = lb_type(m, field->type);

				fields[i] = param_type;
			}

			return LLVMStructTypeInContext(ctx, fields, field_count, type->Tuple.is_packed);
		}

	case Type_Proc:
		// NOTE: the signature is not lowered here, as a parameter like `[]S` in `S :: proc(s: []S)` would recurse forever
		return LLVMPointerType(LLVMIntTypeInContext(m->ctx, 8), 0);
	case Type_BitSet:
		{
			Type *ut = bit_set_to_int(type);
			return lb_type(m, ut);
		}

	case Type_SimdVector:
		return LLVMVectorType(lb_type(m, type->SimdVector.elem), cast(unsigned)type->SimdVector.count);

	case Type_Matrix:
		{
			i64 size = type_size_of(type);
			i64 elem_size = type_size_of(type->Matrix.elem);
			GB_ASSERT(elem_size > 0);
			i64 elem_count = size/elem_size;
			GB_ASSERT_MSG(elem_count > 0, "%s", type_to_string(type));

			m->internal_type_level -= 1;

			LLVMTypeRef elem = lb_type(m, type->Matrix.elem);
			LLVMTypeRef t = llvm_array_type(elem, elem_count);

			m->internal_type_level += 1;
			return t;
		}

	case Type_SoaPointer:
		{
			unsigned field_count = 2;
			if (bigger_int) {
				field_count = 3;
			}
			LLVMTypeRef *fields = gb_alloc_array(permanent_allocator(), LLVMTypeRef, field_count);
			fields[0] = LLVMPointerType(lb_type(m, type->SoaPointer.elem), 0);
			if (bigger_int) {
				fields[1] = lb_type_padding_filler(m, build_context.ptr_size, build_context.ptr_size);
				fields[2] = LLVMIntTypeInContext(ctx, 8*cast(unsigned)build_context.int_size);
			} else {
				fields[1] = LLVMIntTypeInContext(ctx, 8*cast(unsigned)build_context.int_size);
			}
			return LLVMStructTypeInContext(ctx, fields, field_count, false);
		}

	case Type_BitField:
		return lb_type_internal(m, type->BitField.backing_type);

	case Type_Generic:
		if (type->Generic.specialized) {
			return lb_type_internal(m, type->Generic.specialized);
		} else {
			// For unspecialized generics, use a pointer type as a placeholder
			return LLVMPointerType(LLVMInt8TypeInContext(m->ctx), 0);
		}
	}

	GB_PANIC("Invalid type %s", type_to_string(type));
	return LLVMInt32TypeInContext(ctx);
}

gb_internal LLVMTypeRef lb_type(lbModule *m, Type *type) {
	type = default_type(type);

	mutex_lock(&m->types_mutex);
	defer (mutex_unlock(&m->types_mutex));

	LLVMTypeRef *found = map_get(&m->types, type);
	if (found) {
		return *found;
	}

	LLVMTypeRef llvm_type = nullptr;

	m->internal_type_level += 1;
	llvm_type = lb_type_internal(m, type);
	m->internal_type_level -= 1;

	// {
	// 	i64 tsz = type_size_of(type);
	// 	i64 lsz = lb_sizeof(llvm_type);
	// 	GB_ASSERT_MSG(tsz == lsz, "%s %lld vs %lld %s", type_to_string(type), cast(long long)tsz, cast(long long)lsz, LLVMPrintTypeToString(llvm_type));
	// }

	if (m->internal_type_level == 0) {
		map_set(&m->types, type, llvm_type);
	}
	return llvm_type;
}

gb_internal lbFunctionType *lb_get_function_type(lbModule *m, Type *pt) {
	lbFunctionType **ft_found = nullptr;
	ft_found = map_get(&m->function_type_map, pt);
	if (!ft_found) {
		lb_type_internal_for_procedures_raw(m, pt);
		ft_found = map_get(&m->function_type_map, pt);
	}
	GB_ASSERT(ft_found != nullptr);

	return *ft_found;
}

gb_internal void lb_ensure_abi_function_type(lbModule *m, lbProcedure *p) {
	if (p->abi_function_type != nullptr) {
		return;
	}
	lbFunctionType **ft_found = map_get(&m->function_type_map, p->type);
	if (ft_found == nullptr) {
		lb_type_internal_for_procedures_raw(p->module, p->type);
		ft_found = map_get(&m->function_type_map, p->type);
	}
	GB_ASSERT(ft_found != nullptr);
	p->abi_function_type = *ft_found;
	GB_ASSERT(p->abi_function_type != nullptr);
}

gb_internal void lb_add_entity(lbModule *m, Entity *e, lbValue val) {
	if (e != nullptr) {
		rw_mutex_lock(&m->values_mutex);
		map_set(&m->values, e, val);
		rw_mutex_unlock(&m->values_mutex);
	}
}
gb_internal void lb_add_member(lbModule *m, String const &name, lbValue val) {
	if (name.len > 0) {
		rw_mutex_lock(&m->values_mutex);
		string_map_set(&m->members, name, val);
		rw_mutex_unlock(&m->values_mutex);
	}
}
gb_internal void lb_add_procedure_value(lbModule *m, lbProcedure *p) {
	rw_mutex_lock(&m->values_mutex);
	if (p->entity != nullptr) {
		map_set(&m->procedure_values, p->value, p->entity);
	}
	string_map_set(&m->procedures, p->name, p);
	rw_mutex_unlock(&m->values_mutex);
}



gb_internal LLVMAttributeRef lb_create_enum_attribute_with_type(LLVMContextRef ctx, char const *name, LLVMTypeRef type) {
	unsigned kind = 0;
	String s = make_string_c(name);

	kind = LLVMGetEnumAttributeKindForName(name, s.len);
	GB_ASSERT_MSG(kind != 0, "unknown attribute: %s", name);
	return LLVMCreateTypeAttribute(ctx, kind, type);
}

gb_internal LLVMAttributeRef lb_create_enum_attribute(LLVMContextRef ctx, char const *name, u64 value) {
	String s = make_string_c(name);

	// NOTE(2021-02-25, bill); All this attributes require a type associated with them
	// and the current LLVM C API does not expose this functionality yet.
	// It is better to ignore the attributes for the time being
	if (s == "byval") {
		GB_PANIC("lb_create_enum_attribute_with_type should be used for %s", name);
	} else if (s == "byref") {
		GB_PANIC("lb_create_enum_attribute_with_type should be used for %s", name);
	} else if (s == "preallocated") {
		GB_PANIC("lb_create_enum_attribute_with_type should be used for %s", name);
	} else if (s == "sret") {
		GB_PANIC("lb_create_enum_attribute_with_type should be used for %s", name);
	}

	unsigned kind = LLVMGetEnumAttributeKindForName(name, s.len);
	GB_ASSERT_MSG(kind != 0, "unknown attribute: %s", name);
	return LLVMCreateEnumAttribute(ctx, kind, value);
}

gb_internal LLVMAttributeRef lb_create_string_attribute(LLVMContextRef ctx, String const &key, String const &value) {
	LLVMAttributeRef attr = LLVMCreateStringAttribute(
		ctx,
		cast(char const *)key.text,   cast(unsigned)key.len,
		cast(char const *)value.text, cast(unsigned)value.len);
	return attr;
}


gb_internal void lb_add_proc_attribute_at_index(lbProcedure *p, isize index, char const *name, u64 value) {
	LLVMAttributeRef attr = lb_create_enum_attribute(p->module->ctx, name, value);
	GB_ASSERT(attr != nullptr);
	LLVMAddAttributeAtIndex(p->value, cast(unsigned)index, attr);
}

gb_internal void lb_add_proc_attribute_at_index(lbProcedure *p, isize index, char const *name) {
	lb_add_proc_attribute_at_index(p, index, name, 0);
}

gb_internal void lb_add_proc_attribute_at_index_with_string(lbProcedure *p, isize index, String const &name, String const &value) {
	LLVMAttributeRef attr = lb_create_string_attribute(p->module->ctx, name, value);
	GB_ASSERT(attr != nullptr);
	LLVMAddAttributeAtIndex(p->value, cast(unsigned)index, attr);
}

gb_internal void lb_add_nocapture_proc_attribute_at_index(lbProcedure *p, isize index) {
	LLVMAddAttributeAtIndex(p->value, cast(unsigned)index, lb_create_nocapture_attribute(p->module->ctx));
}

gb_internal void lb_add_attribute_to_proc(lbModule *m, LLVMValueRef proc_value, char const *name, u64 value) {
	LLVMAddAttributeAtIndex(proc_value, LLVMAttributeIndex_FunctionIndex, lb_create_enum_attribute(m->ctx, name, value));
}

gb_internal void lb_remove_attribute_from_proc(lbModule *m, LLVMValueRef proc_value, char const *name) {
	LLVMRemoveEnumAttributeAtIndex(proc_value, LLVMAttributeIndex_FunctionIndex, LLVMGetEnumAttributeKindForName(name, gb_strlen(name)));
}

gb_internal bool lb_proc_has_attribute(lbModule *m, LLVMValueRef proc_value, char const *name) {
	LLVMAttributeRef ref = LLVMGetEnumAttributeAtIndex(proc_value, LLVMAttributeIndex_FunctionIndex, LLVMGetEnumAttributeKindForName(name, gb_strlen(name)));
	return ref != nullptr;
}

gb_internal void lb_add_attribute_to_proc_with_string(lbModule *m, LLVMValueRef proc_value, String const &name, String const &value) {
	LLVMAttributeRef attr = lb_create_string_attribute(m->ctx, name, value);
	LLVMAddAttributeAtIndex(proc_value, LLVMAttributeIndex_FunctionIndex, attr);
}

gb_internal void lb_add_target_attributes_to_proc(lbModule *m, LLVMValueRef proc_value) {
	if (m->gen->tune_cpu.len != 0) {
		lb_add_attribute_to_proc_with_string(m, proc_value, str_lit("tune-cpu"), m->gen->tune_cpu);
	}
	if (build_context.metrics.os == TargetOs_uefi) {
		lb_add_attribute_to_proc_with_string(m, proc_value, str_lit("no-stack-arg-probe"), {});
	}
}


gb_internal bool lb_apply_thread_local_model(LLVMValueRef value, String model) {
	if (model != "") {
		LLVMSetThreadLocal(value, true);

		LLVMThreadLocalMode mode = LLVMGeneralDynamicTLSModel;
		if (model == "default") {
			mode = LLVMGeneralDynamicTLSModel;
		} else if (model == "globaldynamic") {
			mode = LLVMGeneralDynamicTLSModel;
		} else if (model == "localdynamic") {
			mode = LLVMLocalDynamicTLSModel;
		} else if (model == "initialexec") {
			mode = LLVMInitialExecTLSModel;
		} else if (model == "localexec") {
			mode = LLVMLocalExecTLSModel;
		} else {
			GB_PANIC("Unhandled thread local mode %.*s", LIT(model));
		}
		LLVMSetThreadLocalMode(value, mode);
		return true;
	}

	return false;
}


gb_internal void lb_add_edge(lbBlock *from, lbBlock *to) {
	LLVMValueRef instr = LLVMGetLastInstruction(from->block);
	if (instr == nullptr || !LLVMIsATerminatorInst(instr)) {
		array_add(&from->succs, to);
		array_add(&to->preds, from);
	}
}


gb_internal lbBlock *lb_create_block(lbProcedure *p, char const *name, bool append) {
	lbBlock *b = permanent_alloc_item<lbBlock>();
	b->block = LLVMCreateBasicBlockInContext(p->module->ctx, name);
	b->appended = false;
	if (append) {
		b->appended = true;
		LLVMAppendExistingBasicBlock(p->value, b->block);
	}

	b->scope = p->curr_scope;
	b->scope_index = p->scope_index;

	b->preds.allocator = heap_allocator();
	b->succs.allocator = heap_allocator();

	array_add(&p->blocks, b);

	return b;
}

gb_internal void lb_emit_jump(lbProcedure *p, lbBlock *target_block) {
	if (p->curr_block == nullptr) {
		return;
	}
	LLVMValueRef last_instr = LLVMGetLastInstruction(p->curr_block->block);
	if (last_instr != nullptr && LLVMIsATerminatorInst(last_instr)) {
		return;
	}

	lb_add_edge(p->curr_block, target_block);
	LLVMBuildBr(p->builder, target_block->block);
	p->curr_block = nullptr;
}

gb_internal void lb_emit_if(lbProcedure *p, lbValue cond, lbBlock *true_block, lbBlock *false_block) {
	lbBlock *b = p->curr_block;
	if (b == nullptr) {
		return;
	}
	LLVMValueRef last_instr = LLVMGetLastInstruction(p->curr_block->block);
	if (last_instr != nullptr && LLVMIsATerminatorInst(last_instr)) {
		return;
	}

	lb_add_edge(b, true_block);
	lb_add_edge(b, false_block);

	LLVMValueRef cv = cond.value;
	cv = LLVMBuildTruncOrBitCast(p->builder, cv, lb_type(p->module, t_llvm_bool), "");
	LLVMBuildCondBr(p->builder, cv, true_block->block, false_block->block);
}


gb_internal gb_inline LLVMTypeRef OdinLLVMGetInternalElementType(LLVMTypeRef type) {
	return LLVMGetElementType(type);
}
gb_internal LLVMTypeRef OdinLLVMGetArrayElementType(LLVMTypeRef type) {
	GB_ASSERT(lb_is_type_kind(type, LLVMArrayTypeKind));
	return OdinLLVMGetInternalElementType(type);
}
gb_internal LLVMTypeRef OdinLLVMGetVectorElementType(LLVMTypeRef type) {
	GB_ASSERT(lb_is_type_kind(type, LLVMVectorTypeKind));
	return OdinLLVMGetInternalElementType(type);
}

// NOTE(bill): The datalayout caps a vector's alignment at `max_simd_align`, but LLVM's code generator lays out an
// unpacked struct by each vector's own alignment and moves the fields after it (a tuple of results, for one).
// Such a value is stored and loaded a field at a time, at the datalayout's offsets.
gb_internal bool lb_layout_moves_with_vectors(LLVMTypeRef type) {
	switch (LLVMGetTypeKind(type)) {
	case LLVMStructTypeKind:
		if (LLVMIsPackedStruct(type) || LLVMIsOpaqueStruct(type)) {
			return false;
		}
		for (unsigned i = 0, n = LLVMCountStructElementTypes(type); i < n; i++) {
			LLVMTypeRef field = LLVMStructGetTypeAtIndex(type, i);
			if (lb_llvm_natural_alignof(field) > lb_alignof(field) || lb_layout_moves_with_vectors(field)) {
				return true;
			}
		}
		return false;
	case LLVMArrayTypeKind:
		return lb_layout_moves_with_vectors(OdinLLVMGetArrayElementType(type));
	}
	return false;
}

// The field's address at the datalayout's offset, which keeps its alignment in memory aligned for `type`
gb_internal LLVMValueRef lb_field_address(lbProcedure *p, LLVMTypeRef type, LLVMValueRef ptr, unsigned index) {
	LLVMTargetDataRef td = LLVMGetModuleDataLayout(p->module->mod);
	u64 offset = 0;
	if (lb_is_type_kind(type, LLVMStructTypeKind)) {
		offset = LLVMOffsetOfElement(td, type, index);
	} else {
		offset = index*LLVMABISizeOfType(td, OdinLLVMGetArrayElementType(type));
	}
	LLVMValueRef offset_value = LLVMConstInt(LLVMInt64TypeInContext(p->module->ctx), offset, false);
	return LLVMBuildInBoundsGEP2(p->builder, LLVMInt8TypeInContext(p->module->ctx), ptr, &offset_value, 1, "");
}

gb_internal LLVMTypeRef lb_field_type(LLVMTypeRef type, unsigned index) {
	return lb_is_type_kind(type, LLVMStructTypeKind) ? LLVMStructGetTypeAtIndex(type, index) : OdinLLVMGetArrayElementType(type);
}

gb_internal unsigned lb_field_count(LLVMTypeRef type) {
	return lb_is_type_kind(type, LLVMStructTypeKind) ? LLVMCountStructElementTypes(type) : LLVMGetArrayLength(type);
}

gb_internal void lb_store_by_fields(lbProcedure *p, LLVMValueRef value, LLVMValueRef ptr) {
	LLVMTypeRef type = LLVMTypeOf(value);
	if (!lb_layout_moves_with_vectors(type)) {
		LLVMBuildStore(p->builder, value, ptr);
		return;
	}
	for (unsigned i = 0, n = lb_field_count(type); i < n; i++) {
		lb_store_by_fields(p, LLVMBuildExtractValue(p->builder, value, i, ""), lb_field_address(p, type, ptr, i));
	}
}

gb_internal LLVMValueRef lb_load_by_fields(lbProcedure *p, LLVMTypeRef type, LLVMValueRef ptr) {
	if (!lb_layout_moves_with_vectors(type)) {
		return OdinLLVMBuildLoad(p, type, ptr);
	}
	LLVMValueRef res = LLVMGetUndef(type);
	for (unsigned i = 0, n = lb_field_count(type); i < n; i++) {
		LLVMValueRef field = lb_load_by_fields(p, lb_field_type(type, i), lb_field_address(p, type, ptr, i));
		res = LLVMBuildInsertValue(p->builder, res, field, i, "");
	}
	return res;
}


gb_internal LLVMValueRef OdinLLVMBuildTransmute(lbProcedure *p, LLVMValueRef val, LLVMTypeRef dst_type) {
	LLVMContextRef ctx = p->module->ctx;
	LLVMTypeRef src_type = LLVMTypeOf(val);

	if (src_type == dst_type) {
		return val;
	}

	i64 src_size = lb_sizeof(src_type);
	i64 dst_size = lb_sizeof(dst_type);
	i64 src_align = lb_alignof(src_type);
	i64 dst_align = lb_alignof(dst_type);
	if (LLVMIsALoadInst(val)) {
		src_align = gb_min(src_align, LLVMGetAlignment(val));
	}

	LLVMTypeKind src_kind = LLVMGetTypeKind(src_type);
	LLVMTypeKind dst_kind = LLVMGetTypeKind(dst_type);

	if (dst_type == LLVMInt1TypeInContext(ctx)) {
		GB_ASSERT(lb_is_type_kind(src_type, LLVMIntegerTypeKind));
		return LLVMBuildICmp(p->builder, LLVMIntNE, val, LLVMConstNull(src_type), "");
	} else if (src_type == LLVMInt1TypeInContext(ctx)) {
		GB_ASSERT(lb_is_type_kind(src_type, LLVMIntegerTypeKind));
		return LLVMBuildZExtOrBitCast(p->builder, val, dst_type, "");
	}

	if (src_kind == LLVMVectorTypeKind && lb_is_type_kind(OdinLLVMGetVectorElementType(src_type), LLVMPointerTypeKind)) {
		unsigned bits = cast(unsigned)(8*lb_sizeof(OdinLLVMGetVectorElementType(src_type)));
		LLVMTypeRef int_vec = LLVMVectorType(LLVMIntTypeInContext(ctx, bits), LLVMGetVectorSize(src_type));
		LLVMValueRef ints = LLVMBuildPtrToInt(p->builder, val, int_vec, "");
		return OdinLLVMBuildTransmute(p, ints, dst_type);
	}
	if (dst_kind == LLVMVectorTypeKind && lb_is_type_kind(OdinLLVMGetVectorElementType(dst_type), LLVMPointerTypeKind)) {
		unsigned bits = cast(unsigned)(8*lb_sizeof(OdinLLVMGetVectorElementType(dst_type)));
		LLVMTypeRef int_vec = LLVMVectorType(LLVMIntTypeInContext(ctx, bits), LLVMGetVectorSize(dst_type));
		LLVMValueRef ints = OdinLLVMBuildTransmute(p, val, int_vec);
		return LLVMBuildIntToPtr(p->builder, ints, dst_type, "");
	}

	if (src_size != dst_size) {
		if ((lb_is_type_kind(src_type, LLVMVectorTypeKind) ^ lb_is_type_kind(dst_type, LLVMVectorTypeKind))) {
			// Okay
		} else {
			goto general_end;
		}
	}


	if (src_kind == dst_kind) {
		if (src_kind == LLVMPointerTypeKind) {
			return LLVMBuildPointerCast(p->builder, val, dst_type, "");
		} else if (src_kind == LLVMArrayTypeKind) {
			// ignore
		} else if (src_kind != LLVMStructTypeKind) {
			return LLVMBuildBitCast(p->builder, val, dst_type, "");
		}
	} else {
		if (src_kind == LLVMPointerTypeKind && dst_kind == LLVMIntegerTypeKind) {
			return LLVMBuildPtrToInt(p->builder, val, dst_type, "");
		} else if (src_kind == LLVMIntegerTypeKind && dst_kind == LLVMPointerTypeKind) {
			return LLVMBuildIntToPtr(p->builder, val, dst_type, "");
		}
	}

general_end:;
	// make the alignment big if necessary
	if (LLVMIsALoadInst(val) && src_align < dst_align) {
		LLVMValueRef val_ptr = LLVMGetOperand(val, 0);
		if (LLVMGetInstructionOpcode(val_ptr) == LLVMAlloca) {
			src_align = gb_max(LLVMGetAlignment(val_ptr), dst_align);
			LLVMSetAlignment(val_ptr, cast(unsigned)src_align);
		}
	}

	// NOTE(laytan): even though this logic seems sound, the Address Sanitizer does not
	// want you to load/store the space of a value that is there for alignment.
#if 0
	i64 aligned_src_size = align_formula(src_size, src_align);
	i64 aligned_dst_size = align_formula(dst_size, dst_align);

	if (LLVMIsALoadInst(val) && (aligned_src_size >= aligned_dst_size && src_align >= dst_align)) {
		LLVMValueRef val_ptr = LLVMGetOperand(val, 0);
		val_ptr = LLVMBuildPointerCast(p->builder, val_ptr, LLVMPointerType(dst_type, 0), "");
		LLVMValueRef loaded_val = OdinLLVMBuildLoad(p, dst_type, val_ptr);

		// LLVMSetAlignment(loaded_val, gb_min(src_align, dst_align));

		return loaded_val;
	}
#endif

	if (src_size > dst_size) {
		// NOTE(laytan): src is bigger than dst, need to memcpy the part of src we want.

		LLVMTypeRef llvm_src_type = LLVMPointerType(src_type, 0);
		LLVMTypeRef llvm_dst_type = LLVMPointerType(dst_type, 0);

		LLVMValueRef val_ptr;
		if (lb_is_plain_load(p->module, val)) {
			val_ptr = LLVMGetOperand(val, 0);
		} else if (LLVMIsAAllocaInst(val)) {
			val_ptr = LLVMBuildPointerCast(p->builder, val, llvm_src_type, "");
		} else {
			// NOTE(laytan): we need a pointer to memcpy from.
			LLVMValueRef val_copy = llvm_alloca(p, src_type, src_align);
			val_ptr = LLVMBuildPointerCast(p->builder, val_copy, llvm_src_type, "");
			lb_store_by_fields(p, val, val_ptr);
		}

		i64 max_align = gb_max(lb_alignof(src_type), lb_alignof(dst_type));
		max_align = gb_max(max_align, 16);

		LLVMValueRef ptr = llvm_alloca(p, dst_type, max_align);
		LLVMValueRef nptr = LLVMBuildPointerCast(p->builder, ptr, llvm_dst_type, "");

		LLVMTypeRef types[3] = {
			llvm_dst_type,
			llvm_src_type,
			lb_type(p->module, t_int)
		};

		LLVMValueRef args[4] = {
			nptr,
			val_ptr,
			LLVMConstInt(LLVMIntTypeInContext(p->module->ctx, 8*cast(unsigned)build_context.int_size), dst_size, 0),
			LLVMConstInt(LLVMInt1TypeInContext(p->module->ctx), 0, 0),
		};

		lb_call_intrinsic(
			p,
			"llvm.memcpy.inline",
			args,
			gb_count_of(args),
			types,
			gb_count_of(types)
		);

		return lb_load_by_fields(p, dst_type, ptr);
	} else {
		GB_ASSERT(dst_size >= src_size);

		i64 max_align = gb_max(lb_alignof(src_type), lb_alignof(dst_type));
		max_align = gb_max(max_align, 16);

		LLVMValueRef ptr = llvm_alloca(p, dst_type, max_align);
		LLVMValueRef nptr = LLVMBuildPointerCast(p->builder, ptr, LLVMPointerType(src_type, 0), "");
		lb_store_by_fields(p, val, nptr);

		// NOTE(bill): the bytes past `src` are padding and must read as zero.
		// They are zeroed after `val` is stored, and the two stores do not overlap:
		// AddressSanitizer moves a store of an argument above the other stores of the first block.
		// The sizes are the datalayout's: `lb_sizeof` gives e.g. `{i64, i56}` 24 bytes, and LLVM 16.
		LLVMTargetDataRef td      = LLVMGetModuleDataLayout(p->module->mod);
		u64               written = LLVMStoreSizeOfType(td, src_type);
		u64               total   = LLVMABISizeOfType(td, dst_type);
		if (total > written) {
			LLVMTypeRef  tail_type = LLVMArrayType(LLVMInt8TypeInContext(ctx), cast(unsigned)(total - written));
			LLVMValueRef offset    = LLVMConstInt(LLVMInt64TypeInContext(ctx), written, false);
			LLVMValueRef tail      = LLVMBuildGEP2(p->builder, LLVMInt8TypeInContext(ctx), ptr, &offset, 1, "");
			LLVMValueRef store     = LLVMBuildStore(p->builder, LLVMConstNull(tail_type), tail);
			LLVMSetAlignment(store, 1);
		}

		return lb_load_by_fields(p, dst_type, ptr);
	}
}



gb_internal LLVMValueRef lb_add_load_global(lbModule *m, lbModule *owner) {
	// Keep the trailing zero for cstring conversions and the alignment for typed slices.
	LLVMTypeRef type = llvm_array_type(LLVMInt8TypeInContext(m->ctx), owner->load_file->data.len+1);
	LLVMValueRef global = LLVMAddGlobal(m->mod, type, owner->load_symbol);
	LLVMSetVisibility(global, LLVMHiddenVisibility);
	LLVMSetGlobalConstant(global, true);
	LLVMSetUnnamedAddress(global, LLVMGlobalUnnamedAddr);
	LLVMSetAlignment(global, MINIMUM_SLICE_ALIGNMENT);
	return global;
}

gb_internal LLVMValueRef lb_load_data_ptr(lbModule *m, String str) {
	if (str.len < LB_LOAD_MODULE_MIN_SIZE || m->fingerprint == nullptr) {
		return nullptr;
	}

	lbModule **found = map_get(&m->gen->module_lookup, cast(void *)str.text);
	if (found == nullptr || (*found)->load_file == nullptr || (*found)->load_file->data.len != str.len) {
		return nullptr;
	}

	lbModule *owner = *found;
	LLVMValueRef global = LLVMGetNamedGlobal(m->mod, owner->load_symbol);
	if (global == nullptr) {
		global = lb_add_load_global(m, owner);
		array_add(&m->load_dependencies, owner);
	}
	return global;
}

// All consumers have finished. Only now is it safe to write into the owning LLVM context.
gb_internal void lb_define_loads(lbGenerator *gen) {
	for (lbModule *m : gen->all_modules) {
		for (lbModule *owner : m->load_dependencies) {
			if (owner->cached || LLVMGetNamedGlobal(owner->mod, owner->load_symbol) != nullptr) {
				continue;
			}

			String bytes = owner->load_file->data;
			LLVMValueRef data = LLVMConstStringInContext(owner->ctx, cast(char const *)bytes.text, cast(unsigned)bytes.len, false);
			LLVMSetInitializer(lb_add_load_global(owner, owner), data);
		}
	}
}

gb_internal LLVMValueRef lb_find_or_add_entity_string_ptr(lbModule *m, String const &str, bool custom_link_section) {
	StringHashKey key = {};
	LLVMValueRef *found = nullptr;

	if (!custom_link_section) {
		LLVMValueRef ptr = lb_load_data_ptr(m, str);
		if (ptr != nullptr) {
			return ptr;
		}
		key = string_hash_string(str);
		found = string_map_get(&m->const_strings, key);
	}
	if (found != nullptr) {
		return *found;
	} else {
		LLVMValueRef indices[2] = {llvm_zero(m), llvm_zero(m)};
		LLVMValueRef data = LLVMConstStringInContext(m->ctx,
			cast(char const *)str.text,
			cast(unsigned)str.len,
			false);


		u32 id = m->global_array_index.fetch_add(1);
		gbString name = gb_string_make(temporary_allocator(), "csbs$");
		name = gb_string_appendc(name, m->module_name);
		name = gb_string_append_fmt(name, "$%x", id);

		LLVMTypeRef type = LLVMTypeOf(data);
		LLVMValueRef global_data = LLVMAddGlobal(m->mod, type, name);
		LLVMSetInitializer(global_data, data);
		lb_make_global_private_const(global_data);
		LLVMSetAlignment(global_data, 1);

		LLVMValueRef ptr = LLVMConstInBoundsGEP2(type, global_data, indices, 2);
		if (!custom_link_section) {
			string_map_set(&m->const_strings, key, ptr);
		}
		return ptr;
	}
}

gb_internal LLVMValueRef lb_find_or_add_entity_string16_ptr(lbModule *m, String16 const &str, bool custom_link_section) {
	String16HashKey key = {};
	LLVMValueRef *found = nullptr;

	if (!custom_link_section) {
		key = string_hash_string(str);
		found = string16_map_get(&m->const_string16s, key);
	}
	if (found != nullptr) {
		return *found;
	}



	LLVMValueRef indices[2] = {llvm_zero(m), llvm_zero(m)};

	LLVMValueRef data = nullptr;
	{
		LLVMTypeRef llvm_u16 = LLVMInt16TypeInContext(m->ctx);

		TEMPORARY_ALLOCATOR_GUARD();

		LLVMValueRef *values = gb_alloc_array(temporary_allocator(), LLVMValueRef, str.len+1);

		for (isize i = 0; i < str.len; i++) {
			values[i] = LLVMConstInt(llvm_u16, str.text[i], false);
		}
		values[str.len] = LLVMConstInt(llvm_u16, 0, false);

		data = LLVMConstArray(llvm_u16, values, cast(unsigned)(str.len+1));
	}


	u32 id = m->global_array_index.fetch_add(1);
	gbString name = gb_string_make(temporary_allocator(), "csbs$");
	name = gb_string_appendc(name, m->module_name);
	name = gb_string_append_fmt(name, "$%x", id);

	LLVMTypeRef type = LLVMTypeOf(data);
	LLVMValueRef global_data = LLVMAddGlobal(m->mod, type, name);
	LLVMSetInitializer(global_data, data);
	lb_make_global_private_const(global_data);
	LLVMSetAlignment(global_data, 2);

	LLVMValueRef ptr = LLVMConstInBoundsGEP2(type, global_data, indices, 2);
	if (!custom_link_section) {
		string16_map_set(&m->const_string16s, key, ptr);
	}
	return ptr;
}

gb_internal lbValue lb_find_or_add_entity_string(lbModule *m, String const &str, bool custom_link_section) {
	LLVMValueRef ptr = nullptr;
	if (str.len != 0) {
		ptr = lb_find_or_add_entity_string_ptr(m, str, custom_link_section);
	} else {
		ptr = LLVMConstNull(lb_type(m, t_u8_ptr));
	}
	LLVMValueRef str_len = LLVMConstInt(lb_type(m, t_int), str.len, true);

	lbValue res = {};
	res.value = llvm_const_string_internal(m, t_string, ptr, str_len);
	res.type = t_string;
	return res;
}

gb_internal lbValue lb_find_or_add_entity_string_byte_slice_with_type(lbModule *m, String const &str, Type *slice_type, bool custom_link_section) {
	GB_ASSERT(is_type_slice(slice_type));
	Type *elem = base_type(slice_type)->Slice.elem;
	i64 size   = type_size_of(elem);
	i64 align  = is_type_u8_slice(slice_type) ? 1 : gb_max(type_align_of(elem), MINIMUM_SLICE_ALIGNMENT);
	GB_ASSERT(size > 0);

	LLVMValueRef ptr = nullptr;
	if (!custom_link_section && align <= MINIMUM_SLICE_ALIGNMENT) {
		ptr = lb_load_data_ptr(m, str);
	}
	if (ptr == nullptr) {
		LLVMValueRef data = LLVMConstStringInContext(m->ctx, cast(char const *)str.text, cast(unsigned)str.len, false);
		u32 id = m->global_array_index.fetch_add(1);
		gbString name = gb_string_make(temporary_allocator(), "csba$");
		name = gb_string_appendc(name, m->module_name);
		name = gb_string_append_fmt(name, "$%x", id);

		LLVMValueRef global = LLVMAddGlobal(m->mod, LLVMTypeOf(data), name);
		LLVMSetInitializer(global, data);
		lb_make_global_private_const(global);
		LLVMSetAlignment(global, cast(unsigned)align);

		LLVMValueRef indices[2] = {llvm_zero(m), llvm_zero(m)};
		ptr = str.len == 0 ? LLVMConstNull(lb_type(m, t_u8_ptr)) : LLVMConstInBoundsGEP2(LLVMTypeOf(data), global, indices, 2);
	}
	if (!is_type_u8_slice(slice_type)) {
		ptr = LLVMConstPointerCast(ptr, lb_type(m, alloc_type_pointer(elem)));
	}

	LLVMValueRef len = LLVMConstInt(lb_type(m, t_int), str.len/size, true);
	return lbValue{llvm_const_slice_with_type(m, slice_type, ptr, len), slice_type};
}

gb_internal lbValue lb_find_or_add_entity_string16_slice_with_type(lbModule *m, String16 const &str, Type *slice_type) {
	GB_ASSERT(is_type_slice(slice_type));
	LLVMValueRef indices[2] = {llvm_zero(m), llvm_zero(m)};
	LLVMValueRef data = nullptr;
	{
		LLVMTypeRef llvm_u16 = LLVMInt16TypeInContext(m->ctx);

		TEMPORARY_ALLOCATOR_GUARD();

		LLVMValueRef *values = gb_alloc_array(temporary_allocator(), LLVMValueRef, str.len+1);

		for (isize i = 0; i < str.len; i++) {
			values[i] = LLVMConstInt(llvm_u16, str.text[i], false);
		}
		values[str.len] = LLVMConstInt(llvm_u16, 0, false);

		data = LLVMConstArray(llvm_u16, values, cast(unsigned)(str.len+1));
	}

	u32 id = m->global_array_index.fetch_add(1);
	gbString name = gb_string_make(temporary_allocator(), "csba$");
	name = gb_string_appendc(name, m->module_name);
	name = gb_string_append_fmt(name, "$%x", id);

	LLVMTypeRef type = LLVMTypeOf(data);
	LLVMValueRef global_data = LLVMAddGlobal(m->mod, type, name);
	LLVMSetInitializer(global_data, data);
	lb_make_global_private_const(global_data);
	LLVMSetAlignment(global_data, 2);

	i64 data_len = str.len;
	LLVMValueRef ptr = nullptr;
	if (data_len != 0) {
		ptr = LLVMConstInBoundsGEP2(type, global_data, indices, 2);
	} else {
		ptr = LLVMConstNull(lb_type(m, t_u8_ptr));
	}
	i64 align = MINIMUM_SLICE_ALIGNMENT;
	if (!is_type_u16_slice(slice_type)) {
		Type *bt = base_type(slice_type);
		Type *elem = bt->Slice.elem;
		i64 sz = type_size_of(elem);
		align = gb_max(type_align_of(elem), align);
		GB_ASSERT(sz > 0);
		GB_ASSERT(align > 0);

		LLVMSetAlignment(global_data, (u32)align);
		ptr = LLVMConstPointerCast(ptr, lb_type(m, alloc_type_pointer(elem)));
		data_len /= sz;
	}

	LLVMValueRef len = LLVMConstInt(lb_type(m, t_int), data_len, true);

	lbValue res = {};
	res.value = llvm_const_slice_with_type(m, slice_type, ptr, len);
	res.type = slice_type;
	return res;
}


gb_internal lbValue lb_find_ident(lbProcedure *p, lbModule *m, Entity *e, Ast *expr) {
	if (e->flags & EntityFlag_Param) {
		// NOTE(bill): Bypass the stack copied variable for
		// direct parameters as there is no need for the direct load
		auto *found = map_get(&p->direct_parameters, e);
		if (found) {
			return *found;
		}
	}

	lbValue *found = nullptr;
	rw_mutex_shared_lock(&m->values_mutex);
	found = map_get(&m->values, e);
	rw_mutex_shared_unlock(&m->values_mutex);

	if (found) {

		auto v = *found;
		// NOTE(bill): This is because pointers are already pointers in LLVM
		if (is_type_proc(v.type)) {
			return v;
		}
		return lb_emit_load(p, v);
	} else if (e != nullptr && e->kind == Entity_Variable) {
		return lb_addr_load(p, lb_build_addr(p, expr));
	}

	if (e->kind == Entity_Procedure) {
		return lb_find_procedure_value_from_entity(m, e);
	}
	if (USE_SEPARATE_MODULES) {
		lbModule *other_module = lb_module_of_entity(m->gen, e, m);
		if (other_module != m) {
			String name = lb_get_entity_name(other_module, e);

			if (lb_using_object_cache()) {
				lb_cache_reference(m, other_module, name);
			}
			lb_set_entity_from_other_modules_linkage_correctly(other_module, e, name);

			lbValue g = {};
			g.value = LLVMAddGlobal(m->mod, lb_type(m, e->type), alloc_cstring(permanent_allocator(), name));
			g.type = alloc_type_pointer(e->type);
			LLVMSetLinkage(g.value, LLVMExternalLinkage);
			lb_set_separate_modules_visibility(g.value, e);

			lb_add_entity(m, e, g);
			lb_add_member(m, name, g);
			return lb_emit_load(p, g);
		}
	}

	String pkg = {};
	if (e->pkg) {
		pkg = e->pkg->name;
	}
	gb_printf_err("Error in: %s\n", token_pos_to_string(ast_token(expr).pos));
	GB_PANIC("nullptr value for expression from identifier: %.*s.%.*s (%p) : %s @ %p", LIT(pkg), LIT(e->token.string), e, type_to_string(e->type), expr);
	return {};
}


gb_internal lbValue lb_find_procedure_value_from_entity(lbModule *m, Entity *e) {
	lbGenerator *gen = m->gen;

	GB_ASSERT(e != nullptr);
	GB_ASSERT(is_type_proc(e->type));
	e = strip_entity_wrapping(e);
	GB_ASSERT(e != nullptr);
	GB_ASSERT(e->kind == Entity_Procedure);

	lbValue *found = nullptr;
	rw_mutex_shared_lock(&m->values_mutex);
	found = map_get(&m->values, e);
	rw_mutex_shared_unlock(&m->values_mutex);
	if (found) {
		return *found;
	}

	lbModule *other_module = m;
	if (USE_SEPARATE_MODULES) {
		other_module = lb_module_of_entity(gen, e, m);
	}
	bool ignore_body = other_module != m;

	lbProcedure *proc = lb_create_procedure(m, e, ignore_body);
	if (proc == nullptr) {
		// This is an unspecialized polymorphic procedure, which should not be codegen'd
		lbValue dummy = {};
		dummy.value = nullptr;
		dummy.type = nullptr;
		return dummy;
	}

	// NOTE(bill): Until the modules are generated in parallel, a procedure may be referenced before it is created
	// (e.g. an @(init) procedure by the startup procedure), but after that it was missed by the frontend
	if (!ignore_body) {
		GB_ASSERT_MSG(!gen->modules_in_parallel, "missing procedure '%.*s' (%s)", LIT(e->token.string), token_pos_to_string(e->token.pos));
		mpsc_enqueue(&m->procedures_to_generate, proc);
	} else if (!other_module->cached) {
		rw_mutex_shared_lock(&other_module->values_mutex);
		auto *found = map_get(&other_module->values, e);
		rw_mutex_shared_unlock(&other_module->values_mutex);
		if (found == nullptr) {
			GB_ASSERT_MSG(!gen->modules_in_parallel, "missing procedure '%.*s' (%s)", LIT(e->token.string), token_pos_to_string(e->token.pos));
			mpsc_enqueue(&other_module->procedures_to_generate, lb_create_procedure(other_module, e, false));
		}
	}

	rw_mutex_shared_lock(&m->values_mutex);
	found = map_get(&m->values, e);
	rw_mutex_shared_unlock(&m->values_mutex);
	if (found) {
		return *found;
	}

	GB_PANIC("Error in: %s, missing procedure %.*s\n", token_pos_to_string(e->token.pos), LIT(e->token.string));
	return {};
}



gb_internal void lb_set_anonymous_proc_linkage(lbModule *m, lbProcedure *p) {
	if (!USE_SEPARATE_MODULES) {
		return;
	}
	LLVMSetLinkage(p->value, LLVMWeakODRLinkage);
	LLVMSetVisibility(p->value, LLVMHiddenVisibility);
	if (build_context.metrics.os != TargetOs_darwin) {
		// Mach-O has no COMDATs, but merges weak definitions itself
		// COFF needs the COMDAT named after its symbol, which can be decorated (e.g. `stdcall`)
		TEMPORARY_ALLOCATOR_GUARD();
		size_t      name_len  = 0;
		char const *name_text = LLVMGetValueName2(p->value, &name_len);
		String      name      = make_string(cast(u8 const *)name_text, name_len);
		LLVMSetComdat(p->value, LLVMGetOrInsertComdat(m->mod, alloc_cstring(temporary_allocator(), name)));
	}
}

gb_internal lbValue lb_generate_anonymous_proc_lit(lbModule *m, Ast *expr, lbProcedure *parent) {
	lbGenerator *gen = m->gen;
	lbModule *target_module = m;

	ast_node(pl, ProcLit, expr);


	// NOTE(bill): another module may only be added to before the modules are generated in parallel
	if (m == &gen->default_module && parent == nullptr && !gen->modules_in_parallel) {
		target_module = lb_module_of_expr(gen, expr);
	}
	GB_ASSERT(target_module != nullptr);

	Entity *e = pl->decl->entity.load();
	if (e == nullptr) {
		Token token = {};
		token.pos = ast_token(expr).pos;
		token.kind = Token_Ident;
		token.string = lb_local_proc_name(m, pl->decl);
		Entity *new_e = alloc_entity_procedure(nullptr, token, type_of_expr(expr), pl->tags);
		new_e->file = expr->file();
		new_e->scope = new_e->file->scope;
		new_e->decl_info = pl->decl;
		new_e->parent_proc_decl = pl->decl->parent;
		new_e->Procedure.is_anonymous = true;
		new_e->flags |= EntityFlag_ProcBodyChecked;

		// NOTE: another module may be making one for the same literal at the same time
		if (pl->decl->entity.compare_exchange_strong(e, new_e)) {
			e = new_e;
			pl->decl->proc->code_gen_module = target_module;
		}
	}

	{
		lbValue value = {};
		rw_mutex_shared_lock(&m->values_mutex);
		lbValue *found = map_get(&m->values, e);
		if (found != nullptr) {
			value = *found;
		}
		rw_mutex_shared_unlock(&m->values_mutex);
		if (value.value != nullptr) {
			return value;
		}
	}

	if (target_module != m) {
		rw_mutex_shared_lock(&target_module->values_mutex);
		lbValue *found = map_get(&target_module->values, e);
		rw_mutex_shared_unlock(&target_module->values_mutex);
		if (found == nullptr && !target_module->cached) {
			lbProcedure *tp = lb_create_procedure(target_module, e, false);
			lb_set_anonymous_proc_linkage(target_module, tp);
			mpsc_enqueue(&target_module->procedures_to_generate, tp);
		}

		lbProcedure *p = lb_create_procedure(m, e, true);

		lbValue value = {};
		value.value = p->value;
		value.type = p->type;
		return value;
	} else {
		lbProcedure *p = lb_create_procedure(m, e);
		lb_set_anonymous_proc_linkage(m, p);

		lbValue value = {};
		value.value = p->value;
		value.type = p->type;

		mpsc_enqueue(&m->procedures_to_generate, p);
		if (parent != nullptr) {
			array_add(&parent->children, p);
		} else {
			string_map_set(&m->members, p->name, value);
		}
		return value;
	}
}


gb_internal lbAddr lb_add_global_generated_with_name(lbModule *m, Type *type, lbValue value, String name, Entity **entity_) {
	GB_ASSERT(name.len != 0);
	GB_ASSERT(type != nullptr);
	type = default_type(type);

	LLVMTypeRef actual_type = lb_type(m, type);
	if (value.value != nullptr) {
		LLVMTypeRef value_type = LLVMTypeOf(value.value);
		GB_ASSERT_MSG(lb_sizeof(actual_type) == lb_sizeof(value_type), "%s vs %s", LLVMPrintTypeToString(actual_type), LLVMPrintTypeToString(value_type));
		actual_type = value_type;
	}

	Scope *scope = nullptr;
	Entity *e = alloc_entity_variable(scope, make_token_ident(name), type);
	lbValue g = {};
	g.type = alloc_type_pointer(type);
	g.value = LLVMAddGlobal(m->mod, actual_type, alloc_cstring(temporary_allocator(), name));
	if (value.value != nullptr) {
		GB_ASSERT_MSG(LLVMIsConstant(value.value), LLVMPrintValueToString(value.value));
		LLVMSetInitializer(g.value, value.value);
	} else {
		LLVMSetInitializer(g.value, LLVMConstNull(lb_type(m, type)));
	}

	g.value = LLVMConstPointerCast(g.value, lb_type(m, g.type));

	lb_add_entity(m, e, g);
	lb_add_member(m, name, g);

	if (entity_) *entity_ = e;

	return lb_addr(g);
}


gb_internal lbAddr lb_add_global_generated_from_procedure(lbProcedure *p, Type *type, lbValue value) {
	GB_ASSERT(type != nullptr);
	type = default_type(type);

	u32 index = ++p->global_generated_index;

	gbString s = gb_string_make(temporary_allocator(), "ggv$");
	// s = gb_string_appendc(s, p->module->module_name);
	// s = gb_string_appendc(s, "$");
	s = gb_string_append_length(s, p->name.text, p->name.len);
	s = gb_string_append_fmt(s, "$%u", index);

	String name = make_string(cast(u8 const *)s, gb_string_length(s));
	return lb_add_global_generated_with_name(p->module, type, value, name);
}



gb_internal lbValue lb_find_runtime_value(lbModule *m, String const &name) {
	AstPackage *p = m->info->runtime_package;
	Entity *e = scope_lookup_current(p->scope, string_interner_insert(name));
	return lb_find_value_from_entity(m, e);
}
gb_internal lbValue lb_find_package_value(lbModule *m, String const &pkg, String const &name) {
	Entity *e = find_entity_in_pkg(m->info, pkg, name);
	return lb_find_value_from_entity(m, e);
}

gb_internal lbValue lb_generate_local_array(lbProcedure *p, Type *elem_type, i64 count, bool zero_init) {
	lbAddr addr = lb_add_local_generated(p, alloc_type_array(elem_type, count), zero_init);
	return lb_addr_get_ptr(p, addr);
}


gb_internal lbValue lb_find_value_from_entity(lbModule *m, Entity *e) {
	e = strip_entity_wrapping(e);
	GB_ASSERT(e != nullptr);

	GB_ASSERT(e->token.string != "_");

	if (e->kind == Entity_Procedure) {
		return lb_find_procedure_value_from_entity(m, e);
	}

	lbValue *found = nullptr;
	rw_mutex_shared_lock(&m->values_mutex);
	found = map_get(&m->values, e);
	rw_mutex_shared_unlock(&m->values_mutex);
	if (found) {
		return *found;
	}

	if (USE_SEPARATE_MODULES) {
		lbModule *other_module = lb_module_of_entity(m->gen, e, m);

		bool is_external = other_module != m;
		if (!is_external) {
			if (e->code_gen_module != nullptr) {
				other_module = e->code_gen_module;
			} else {
				other_module = &m->gen->default_module;
			}
			is_external = other_module != m;
		}

		if (is_external) {
			String name = lb_get_entity_name(other_module, e);

			lbValue g = {};
			g.value = LLVMAddGlobal(m->mod, lb_type(m, e->type), alloc_cstring(permanent_allocator(), name));
			g.type = alloc_type_pointer(e->type);
			lb_add_entity(m, e, g);
			lb_add_member(m, name, g);

			LLVMSetLinkage(g.value, LLVMExternalLinkage);
			lb_set_separate_modules_visibility(g.value, e);

			if (lb_using_object_cache()) {
				lb_cache_reference(m, other_module, name);
			}
			lb_set_entity_from_other_modules_linkage_correctly(other_module, e, name);

			lb_apply_thread_local_model(g.value, e->Variable.thread_local_model);

			return g;
		}
	}

	GB_PANIC("\n\tError in: %s, missing value '%.*s' in module %s\n",
	         token_pos_to_string(e->token.pos), LIT(e->token.string), m->module_name);
	return {};
}

gb_internal lbValue lb_generate_global_array(lbModule *m, Type *elem_type, i64 count, String prefix, i64 id) {
	Token token = {Token_Ident};
	isize name_len = prefix.len + 1 + 20;

	auto suffix_id = cast(unsigned long long)id;
	char *text = gb_alloc_array(permanent_allocator(), char, name_len+1);
	gb_snprintf(text, name_len,
	            "%.*s-%llu", LIT(prefix), suffix_id);
	text[name_len] = 0;

	String s = make_string_c(text);

	Type *t = alloc_type_array(elem_type, count);
	lbValue g = {};
	g.value = LLVMAddGlobal(m->mod, lb_type(m, t), text);
	g.type = alloc_type_pointer(t);
	LLVMSetInitializer(g.value, LLVMConstNull(lb_type(m, t)));
	LLVMSetLinkage(g.value, LLVMPrivateLinkage);
	LLVMSetUnnamedAddress(g.value, LLVMGlobalUnnamedAddr);
	string_map_set(&m->members, s, g);
	return g;
}



gb_internal lbValue lb_build_cond(lbProcedure *p, Ast *cond, lbBlock *true_block, lbBlock *false_block) {
	GB_ASSERT(cond != nullptr);
	GB_ASSERT(true_block  != nullptr);
	GB_ASSERT(false_block != nullptr);

	// Use to signal not to do compile time short circuit for consts
	lbValue no_comptime_short_circuit = {};

	switch (cond->kind) {
	case_ast_node(pe, ParenExpr, cond);
		return lb_build_cond(p, pe->expr, true_block, false_block);
	case_end;

	case_ast_node(ue, UnaryExpr, cond);
		if (ue->op.kind == Token_Not) {
			lbValue cond_val = lb_build_cond(p, ue->expr, false_block, true_block);
			if (cond_val.value && LLVMIsConstant(cond_val.value)) {
				return lb_const_bool(p->module, cond_val.type, LLVMConstIntGetZExtValue(cond_val.value) == 0);
			}
			return no_comptime_short_circuit;
		}
	case_end;

	case_ast_node(be, BinaryExpr, cond);
		if (be->op.kind == Token_CmpAnd) {
			lbBlock *block = lb_create_block(p, "cmp.and");
			lb_build_cond(p, be->left, block, false_block);
			lb_start_block(p, block);
			lb_build_cond(p, be->right, true_block, false_block);
			return no_comptime_short_circuit;
		} else if (be->op.kind == Token_CmpOr) {
			lbBlock *block = lb_create_block(p, "cmp.or");
			lb_build_cond(p, be->left, true_block, block);
			lb_start_block(p, block);
			lb_build_cond(p, be->right, true_block, false_block);
			return no_comptime_short_circuit;
		}
	case_end;
	}

	lbValue v = {};
	if (lb_is_expr_untyped_const(cond)) {
		v = lb_expr_untyped_const_to_typed(p->module, cond, t_llvm_bool);
	} else {
		v = lb_build_expr(p, cond);
	}

	v = lb_emit_conv(p, v, t_llvm_bool);

	lb_emit_if(p, v, true_block, false_block);

	return v;
}



// only named user locals are marked, and only where the innermost open
// scope opted in with lb_open_scope(..., lifetime_scope=true);
// these include blocks (proc body, loop/if/else bodies, do, {}) and switch cases
//
// notably excluded:
// 1) params and named results;
// 2) locals declared by a statement outside its body (e.g. for i:=0; ..., or if x := f()),
//    see comment on lb_open_scope;
// 3) temps made by lb_add_local_generated (these have no syntactic scope);
// 4) a constant literal that needs backing storage (slice, or a struct containing a slice)
//    gets it from lb_const_value, not lb_add_local, so v := []i8{...} gets no markers
//    (TODO: this can be handled in lb_const_value)
//
// opt in with the -lifetime-markers compiler flag;
// code that uses an address of a local past the local's scope should NOT use the flag
gb_internal bool lb_lifetime_markers_enabled(void) {
	if (!build_context.lifetime_markers) {
		return false;
	}
	if (build_context.optimization_level < OptimizationLevel_Size) {
		// the StackColoring pass only runs at opt levels >= Size
		return false;
	}
#if LLVM_VERSION_MAJOR < 21
	if (build_context.sanitizer_flags & SanitizerFlag_Address) {
		// this is conservative, so that markers don't interfere with
		// the manual unpoisoning currently done in lb_emit_defer_stmts
		return false;
	}
#endif
	return true;
}

gb_internal bool lb_can_emit_at_curr_block(lbProcedure *p) {
	if (p->curr_block == nullptr) {
		return false;
	}
	return !lb_is_instr_terminating(LLVMGetLastInstruction(p->curr_block->block));
}

// ptr must be an alloca
gb_internal void lb_emit_lifetime_marker(lbProcedure *p, char const *name, LLVMValueRef ptr, i64 size) {
	LLVMTypeRef types[1] = { LLVMTypeOf(ptr) };
#if LLVM_VERSION_MAJOR >= 22
	// the size operand was removed in LLVM 22
	gb_unused(size);
	LLVMValueRef args[1] = {
		ptr,
	};
#else
	LLVMValueRef args[2] = {
		LLVMConstInt(LLVMInt64TypeInContext(p->module->ctx), cast(u64)size, false),
		ptr,
	};
#endif
	lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
}

gb_internal bool lb_lifetime_scope_is_markable(lbProcedure *p) {
	GB_ASSERT(p->lifetime_scopes.count == p->scope_index);
	if (p->scope_index < 1) {
		// scope 0 is lb_begin_procedure_body (params, named results);
		// proc body block is scope 1
		return false;
	}
	return p->lifetime_scopes[p->lifetime_scopes.count-1];
}

gb_internal void lb_add_lifetime_local(lbProcedure *p, LLVMValueRef ptr, Type *type) {
	if (!lb_lifetime_markers_enabled()) {
		return;
	}
	if (!lb_lifetime_scope_is_markable(p)) {
		return;
	}
	i64 size = type_size_of(type);
	if (size <= 0) {
		return;
	}
	GB_ASSERT(lb_can_emit_at_curr_block(p));

	lb_emit_lifetime_marker(p, "llvm.lifetime.start", ptr, size);

	lbLifetimeLocal l = {};
	l.ptr         = ptr;
	l.size        = size;
	l.scope_index = p->scope_index;
	array_add(&p->lifetime_locals, l);
}

// this mirrors what lb_emit_defer_stmts does over p->defer_stmts;
// must run after the defer bodies, because a defer may reference the locals
gb_internal void lb_emit_lifetime_ends(lbProcedure *p, lbDeferExitKind kind, lbBlock *block) {
	if (p->lifetime_locals.count == 0) {
		return;
	}
	bool can_emit = lb_can_emit_at_curr_block(p);
	if (kind == lbDeferExit_Branch) {
		GB_ASSERT(block != nullptr);
	}
	if (!can_emit && kind != lbDeferExit_Default) {
		// only a default close has stuff to do when no end can be emitted
		return;
	}

	isize i = p->lifetime_locals.count;
	while (i --> 0) {
		lbLifetimeLocal const &l = p->lifetime_locals[i];

		if (kind == lbDeferExit_Default) {
			// p->scope_index is the scope ending and only its own locals are done;
			// everything with a smaller index belongs to scopes that are still open,
			// so stop on the first non-matching one
			if (l.scope_index != p->scope_index) {
				GB_ASSERT(l.scope_index < p->scope_index);
				return;
			}
			if (can_emit) {
				lb_emit_lifetime_marker(p, "llvm.lifetime.end", l.ptr, l.size);
			}
			// always pop no matter whether lifetime.end was emitted above
			array_pop(&p->lifetime_locals);
		} else if (kind == lbDeferExit_Return) {
			lb_emit_lifetime_marker(p, "llvm.lifetime.end", l.ptr, l.size);
			// don't pop here,
			// ended lifetimes will be popped in their owning scope default close
		} else if (kind == lbDeferExit_Branch) {
			// block->scope_index is the depth we land back at
			// and everything deeper is being unwound;
			// end all lifetimes (innermost first) up to this level
			if (l.scope_index <= block->scope_index) {
				return;
			}
			lb_emit_lifetime_marker(p, "llvm.lifetime.end", l.ptr, l.size);
			// don't pop here,
			// ended lifetimes will be popped in their owning scope default close
		}
	}
}


gb_internal lbAddr lb_add_local(lbProcedure *p, Type *type, Entity *e, bool zero_init, bool force_no_init) {
	char const *name = "";
	if (e != nullptr && e->token.string.len > 0 && e->token.string != "_") {
		// NOTE(bill): for debugging purposes only
		name = alloc_cstring(permanent_allocator(), e->token.string);
	}

	LLVMTypeRef llvm_type = lb_type(p->module, type);

	unsigned alignment = cast(unsigned)gb_max(type_align_of(type), lb_alignof(llvm_type));
	if (is_type_matrix(type)) {
		alignment *= 2; // NOTE(bill): Just in case
	}
	if (e != nullptr && e->kind == Entity_Variable) {
		alignment = gb_max(alignment, cast(unsigned)e->Variable.custom_align);
	}

	LLVMValueRef ptr = llvm_alloca(p, llvm_type, alignment, name);

	if (e != nullptr) {
		// only named user locals get lifetime markers;
		//
		// `alloca` itself sits before p->decls_end, but llvm_alloca moves the builder back
		// to p->curr_block, which is where the declaration actually runs and the slot becomes live;
		// emitting lifetime.start here keeps it before any stores to the local (zero init included)
		lb_add_lifetime_local(p, ptr, type);
	}

	if (!zero_init && !force_no_init) {
		// If there is any padding of any kind, just zero init regardless of zero_init parameter
		LLVMTypeKind kind = LLVMGetTypeKind(llvm_type);
		if (kind == LLVMArrayTypeKind) {
			kind = LLVMGetTypeKind(lb_type(p->module, core_array_type(type)));
		}

		if (kind == LLVMStructTypeKind) {
			i64 sz = type_size_of(type);
			if (type_size_of_struct_pretend_is_packed(type) != sz) {
				zero_init = true;
			}
		}
	}

	lbValue val = {};
	val.value = ptr;
	val.type = alloc_type_pointer(type);

	if (e != nullptr) {
		lb_add_entity(p->module, e, val);
		lb_add_debug_local_variable(p, ptr, type, e->token);

#if LLVM_VERSION_MAJOR < 21
		// NOTE(lucas): In LLVM 20 and below we do not have the option to have asan cleanup poisoned stack
		// locals ourselves. So we need to manually track and unpoison these locals on proc return.
		// LLVM 21 adds the 'use-after-scope' asan option which does this for us.
		if (p->sanitize_address) {
			array_add(&p->asan_stack_locals, val);
		}
#endif
	}

	if (zero_init) {
		lb_mem_zero_ptr(p, ptr, type, alignment);
	}

	return lb_addr(val);
}

gb_internal lbAddr lb_add_local_generated(lbProcedure *p, Type *type, bool zero_init) {
#if 0
	return lb_add_local(p, type, nullptr, zero_init);
#else
	LLVMTypeRef llvm_type = lb_type(p->module, type);

	unsigned alignment = cast(unsigned)gb_max(type_align_of(type), lb_alignof(llvm_type));
	if (is_type_matrix(type)) {
		alignment *= 2; // NOTE(bill): Just in case
	}

	// This positions in the entry block, emits alloca, then restores position.
	LLVMValueRef ptr = llvm_alloca(p, llvm_type, alignment, "");

	if (zero_init) {
		// Emit the zero-init store at the current position (not entry block)
		// so it respects control flow. But the alloca itself is in entry.
		lb_mem_zero_ptr(p, ptr, type, alignment);
	}

	lbValue val = {};
	val.value = ptr;
	val.type  = alloc_type_pointer(type);
	return lb_addr(val);
#endif
}

gb_internal lbAddr lb_add_local_generated_temp(lbProcedure *p, Type *type, i64 min_alignment) {
	lbAddr res = lb_add_local(p, type, nullptr, false, true);
	lb_try_update_alignment(res.addr, cast(unsigned)min_alignment);
	return res;
}


gb_internal void lb_set_linkage_from_entity_flags(lbModule *m, LLVMValueRef value, u64 flags, bool is_definition) {
	if (flags & EntityFlag_CustomLinkage_Internal) {
		LLVMSetLinkage(value, LLVMInternalLinkage);
	} else if (flags & EntityFlag_CustomLinkage_Strong) {
		LLVMSetLinkage(value, LLVMExternalLinkage);
	} else if (flags & EntityFlag_CustomLinkage_Weak) {
		// NOTE(bill): `extern_weak` is for a declaration only, a symbol that may be missing.
		// LLVM has no way to emit a definition with it: some builds made it strong on Mach-O.
		LLVMSetLinkage(value, is_definition ? LLVMWeakAnyLinkage : LLVMExternalWeakLinkage);
	} else if (flags & EntityFlag_CustomLinkage_LinkOnce) {
		LLVMSetLinkage(value, LLVMLinkOnceAnyLinkage);
	}
}

gb_internal void lb_set_separate_modules_visibility(LLVMValueRef value, Entity *e) {
	if (!USE_SEPARATE_MODULES) {
		return;
	}
	u64 const custom_linkage = EntityFlag_CustomLinkage_Internal |
	                           EntityFlag_CustomLinkage_Strong   |
	                           EntityFlag_CustomLinkage_Weak     |
	                           EntityFlag_CustomLinkage_LinkOnce;
	if (e->flags & custom_linkage) {
		return;
	}
	switch (e->kind) {
	case Entity_Procedure:
		if (e->Procedure.is_export || e->Procedure.is_foreign) {
			return;
		}
		break;
	case Entity_Variable:
		if (e->Variable.is_export || e->Variable.is_foreign) {
			return;
		}
		break;
	}
	LLVMSetVisibility(value, LLVMHiddenVisibility);
}

LLVMRelocMode get_reloc_mode() {
	// NOTE(dweiler): Dynamic libraries require position-independent code.
	LLVMRelocMode reloc_mode = LLVMRelocDefault;
	if (build_context.build_mode == BuildMode_DynamicLibrary) {
		reloc_mode = LLVMRelocPIC;
	}
	switch (build_context.reloc_mode) {
	case RelocMode_Default:
		break;
	case RelocMode_Static:
		reloc_mode = LLVMRelocStatic;
		break;
	case RelocMode_PIC:
		reloc_mode = LLVMRelocPIC;
		break;
	case RelocMode_DynamicNoPIC:
		reloc_mode = LLVMRelocDynamicNoPic;
		break;
	}
	return reloc_mode;
}
