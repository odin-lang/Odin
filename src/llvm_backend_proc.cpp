gb_internal LLVMValueRef lb_coerce_fields_load(lbProcedure *p, lbValue x, lbArgType const *arg);
gb_internal LLVMValueRef lb_coerce_fields_store(lbProcedure *p, LLVMValueRef coerced, Type *original_type, lbArgType const *arg);
gb_internal lbValue      lb_copy_indirect_param(lbProcedure *p, lbValue ptr);
gb_internal LLVMValueRef lb_join_vector(lbProcedure *p, LLVMValueRef value, LLVMTypeRef type);

gb_internal LLVMValueRef lb_call_intrinsic(lbProcedure *p, const char *name, LLVMValueRef* args, unsigned arg_count, LLVMTypeRef* types, unsigned type_count) {
	unsigned id = LLVMLookupIntrinsicID(name, gb_strlen(name));
	GB_ASSERT_MSG(id != 0, "Unable to find %s", name);
	LLVMValueRef ip = LLVMGetIntrinsicDeclaration(p->module->mod, id, types, type_count);
	if (build_context.no_plt) {
		lb_add_attribute_to_proc(p->module, ip, "nonlazybind");
	}
	LLVMTypeRef call_type = LLVMIntrinsicGetType(p->module->ctx, id, types, type_count);
	return LLVMBuildCall2(p->builder, call_type, ip, args, arg_count, "");
}

// llvm.va_start, llvm.va_end and llvm.va_copy are overloaded on the pointer type since LLVM 19
gb_internal void lb_call_va_intrinsic(lbProcedure *p, char const *name, LLVMValueRef *args, unsigned arg_count) {
#if LLVM_VERSION_MAJOR >= 19
	LLVMTypeRef types[] = {LLVMTypeOf(args[0])};
	lb_call_intrinsic(p, name, args, arg_count, types, gb_count_of(types));
#else
	lb_call_intrinsic(p, name, args, arg_count, nullptr, 0);
#endif
}

gb_internal void lb_mem_copy_overlapping(lbProcedure *p, lbValue dst, lbValue src, lbValue len, bool is_volatile) {
	dst = lb_emit_conv(p, dst, t_rawptr);
	src = lb_emit_conv(p, src, t_rawptr);
	len = lb_emit_conv(p, len, t_int);

	if (!is_volatile && lb_uses_fast_isel()) {
		lb_emit_memmove(p, dst.value, 1, src.value, 1, len.value);
		return;
	}

	char const *name = "llvm.memmove";
	if (!p->is_startup && LLVMIsConstant(len.value)) {
		i64 const_len = cast(i64)LLVMConstIntGetSExtValue(len.value);
		if (const_len <= lb_max_zero_init_size()) {
			name = "llvm.memmove.inline";
		}
	}
	LLVMTypeRef types[3] = {
		lb_type(p->module, t_rawptr),
		lb_type(p->module, t_rawptr),
		lb_type(p->module, t_int)
	};
	LLVMValueRef args[4] = {
		dst.value,
		src.value,
		len.value,
		LLVMConstInt(LLVMInt1TypeInContext(p->module->ctx), 0, is_volatile)
	};

	lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
}



gb_internal void lb_mem_copy_non_overlapping(lbProcedure *p, lbValue dst, lbValue src, lbValue len, bool is_volatile) {
	dst = lb_emit_conv(p, dst, t_rawptr);
	src = lb_emit_conv(p, src, t_rawptr);
	len = lb_emit_conv(p, len, t_int);

	char const *name = "llvm.memcpy";
	if (!p->is_startup && !lb_uses_fast_isel() && LLVMIsConstant(len.value)) {
		i64 const_len = cast(i64)LLVMConstIntGetSExtValue(len.value);
		if (const_len <= lb_max_zero_init_size()) {
			name = "llvm.memcpy.inline";
		}
	}

	LLVMTypeRef types[3] = {
		lb_type(p->module, t_rawptr),
		lb_type(p->module, t_rawptr),
		lb_type(p->module, t_int)
	};

	LLVMValueRef args[4] = {
			dst.value,
			src.value,
			len.value,
			LLVMConstInt(LLVMInt1TypeInContext(p->module->ctx), 0, is_volatile) };

	lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
}


gb_internal bool lb_can_inline_small_mem_copy(lbProcedure *p, lbValue len) {
	if (p->is_startup || LLVMIsConstant(len.value)) {
		return false;
	}
	if (build_context.optimization_level < OptimizationLevel_Speed) {
		return false;
	}
	switch (build_context.metrics.arch) {
	case TargetArch_amd64:
	case TargetArch_i386:
	case TargetArch_arm64:
		return true;
	}
	return false;
}

gb_internal void lb_mem_copy_head_and_tail(lbProcedure *p, LLVMValueRef dst, LLVMValueRef src, LLVMValueRef len, unsigned bits) {
	LLVMTypeRef i8_type  = LLVMInt8TypeInContext(p->module->ctx);
	LLVMTypeRef int_type = LLVMIntTypeInContext(p->module->ctx, bits);

	LLVMValueRef tail     = LLVMBuildSub(p->builder, len, LLVMConstInt(LLVMTypeOf(len), bits/8, false), "");
	LLVMValueRef src_tail = LLVMBuildGEP2(p->builder, i8_type, src, &tail, 1, "");
	LLVMValueRef dst_tail = LLVMBuildGEP2(p->builder, i8_type, dst, &tail, 1, "");

	LLVMValueRef head_value = LLVMBuildLoad2(p->builder, int_type, src,      "");
	LLVMValueRef tail_value = LLVMBuildLoad2(p->builder, int_type, src_tail, "");
	LLVMSetAlignment(head_value, 1);
	LLVMSetAlignment(tail_value, 1);
	LLVMSetAlignment(LLVMBuildStore(p->builder, head_value, dst),      1);
	LLVMSetAlignment(LLVMBuildStore(p->builder, tail_value, dst_tail), 1);
}

gb_internal void lb_mem_copy_small_inline(lbProcedure *p, lbValue dst, lbValue src, lbValue len, bool overlapping) {
	lbModule *m = p->module;
	dst = lb_emit_conv(p, dst, t_rawptr);
	src = lb_emit_conv(p, src, t_rawptr);
	len = lb_emit_conv(p, len, t_uintptr);

	lbBlock *up_to_16 = lb_create_block(p, "copy.up_to_16");
	lbBlock *over_16  = lb_create_block(p, "copy.over_16");
	lbBlock *from_8   = lb_create_block(p, "copy.8_16");
	lbBlock *below_8  = lb_create_block(p, "copy.below_8");
	lbBlock *from_4   = lb_create_block(p, "copy.4_7");
	lbBlock *below_4  = lb_create_block(p, "copy.below_4");
	lbBlock *from_1   = lb_create_block(p, "copy.1_3");
	lbBlock *done     = lb_create_block(p, "copy.done");

	lb_emit_if(p, lb_emit_comp(p, Token_LtEq, len, lb_const_int(m, t_uintptr, 16)), up_to_16, over_16);

	lb_start_block(p, over_16);
	if (overlapping) {
		lb_mem_copy_overlapping(p, dst, src, len, false);
	} else {
		lb_mem_copy_non_overlapping(p, dst, src, len, false);
	}
	lb_emit_jump(p, done);

	lb_start_block(p, up_to_16);
	lb_emit_if(p, lb_emit_comp(p, Token_GtEq, len, lb_const_int(m, t_uintptr, 8)), from_8, below_8);

	lb_start_block(p, from_8);
	lb_mem_copy_head_and_tail(p, dst.value, src.value, len.value, 64);
	lb_emit_jump(p, done);

	lb_start_block(p, below_8);
	lb_emit_if(p, lb_emit_comp(p, Token_GtEq, len, lb_const_int(m, t_uintptr, 4)), from_4, below_4);

	lb_start_block(p, from_4);
	lb_mem_copy_head_and_tail(p, dst.value, src.value, len.value, 32);
	lb_emit_jump(p, done);

	lb_start_block(p, below_4);
	lb_emit_if(p, lb_emit_comp(p, Token_NotEq, len, lb_const_int(m, t_uintptr, 0)), from_1, done);

	lb_start_block(p, from_1);
	{
		LLVMTypeRef i8_type = LLVMInt8TypeInContext(m->ctx);
		LLVMValueRef one    = LLVMConstInt(LLVMTypeOf(len.value), 1, false);
		LLVMValueRef offsets[3] = {
			LLVMConstInt(LLVMTypeOf(len.value), 0, false),
			LLVMBuildLShr(p->builder, len.value, one, ""),
			LLVMBuildSub(p->builder, len.value, one, ""),
		};
		LLVMValueRef bytes[3] = {};
		for (isize i = 0; i < 3; i++) {
			LLVMValueRef ptr = LLVMBuildGEP2(p->builder, i8_type, src.value, &offsets[i], 1, "");
			bytes[i] = LLVMBuildLoad2(p->builder, i8_type, ptr, "");
		}
		for (isize i = 0; i < 3; i++) {
			LLVMValueRef ptr = LLVMBuildGEP2(p->builder, i8_type, dst.value, &offsets[i], 1, "");
			LLVMBuildStore(p->builder, bytes[i], ptr);
		}
	}
	lb_emit_jump(p, done);

	lb_start_block(p, done);
}

gb_internal void lb_add_procedure_debug_info(lbModule *m, lbProcedure *p, String link_name) {
	Entity *entity = p->entity;
	Type *bt = base_type(p->type);

	unsigned line = cast(unsigned)entity->token.pos.line;

	LLVMMetadataRef scope = nullptr;
	LLVMMetadataRef file = nullptr;
	LLVMMetadataRef type = nullptr;
	scope = p->module->debug_compile_unit;
	type = lb_debug_type_internal_proc(m, bt);

	Ast *ident = entity->identifier.load();
	if (entity->file != nullptr) {
		file = lb_get_file_metadata(m, entity->file);
		scope = file;
	} else if (ident != nullptr && ident->file_id != 0) {
		file = lb_get_file_metadata(m, ident->file());
		scope = file;
	} else if (entity->scope != nullptr) {
		file = lb_get_file_metadata(m, entity->scope->file);
		scope = file;
	}
	GB_ASSERT_MSG(file != nullptr, "%.*s", LIT(entity->token.string));

	// LLVMBool is_local_to_unit = !entity->Procedure.is_export;
	LLVMBool is_local_to_unit = false;
	LLVMBool is_definition = true;
	unsigned scope_line = line;
	u32 flags = LLVMDIFlagStaticMember;
	LLVMBool is_optimized = build_context.optimization_level > OptimizationLevel_Minimal && entity->Procedure.optimization_mode != ProcedureOptimizationMode_None;
	if (bt->Proc.diverging) {
		flags |= LLVMDIFlagNoReturn;
	}

	// NOTE(bill): exported, foreign and custom link names are what a user knows the procedure by
	String debug_name = link_name;
	gbString name = gb_string_make(heap_allocator(), "");
	defer (gb_string_free(name));
	DeclInfo *decl = entity->decl_info;
	if (!entity->Procedure.is_export && !entity->Procedure.is_foreign && (entity->flags & EntityFlag_CustomLinkName) == 0 &&
	    decl != nullptr && decl->proc_lit != nullptr) {
		name = lb_debug_append_proc_name(name, decl);
		debug_name = make_string(cast(u8 *)name, gb_string_length(name));
	}

	p->debug_info = LLVMDIBuilderCreateFunction(m->debug_builder, scope,
		cast(char const *)debug_name.text, debug_name.len,
		cast(char const *)p->name.text, p->name.len,
		file, line, type,
		is_local_to_unit, is_definition,
		scope_line, cast(LLVMDIFlags)flags, is_optimized
	);
	GB_ASSERT(p->debug_info != nullptr);
	LLVMSetSubprogram(p->value, p->debug_info);
	lb_set_llvm_metadata(m, p, p->debug_info);
}

gb_internal void lb_set_procedure_body_attributes(lbProcedure *p) {
	lbModule *m = p->module;
	Entity *entity = p->entity;
	if (m->debug_builder != nullptr) {
		lb_add_procedure_debug_info(m, p, p->name);
	}

	AstPackage *pkg = entity->pkg;
	if (pkg == nullptr && entity->file != nullptr) {
		// NOTE: procedure literals have no package
		pkg = entity->file->pkg;
	}
	if (pkg && ((pkg->kind == Package_Normal) || (pkg->kind == Package_Init))) {
		if (build_context.sanitizer_flags & SanitizerFlag_Address && !entity->Procedure.no_sanitize_address) {
			p->sanitize_address = true;
			lb_add_attribute_to_proc(m, p->value, "sanitize_address");
		}
		if (build_context.sanitizer_flags & SanitizerFlag_Memory && !entity->Procedure.no_sanitize_memory) {
			lb_add_attribute_to_proc(m, p->value, "sanitize_memory");
		}
		if (build_context.sanitizer_flags & SanitizerFlag_Thread && !entity->Procedure.no_sanitize_thread) {
			lb_add_attribute_to_proc(m, p->value, "sanitize_thread");
		}
	}

	if (entity->Procedure.has_instrumentation) {
		Entity *instrumentation_enter = m->info->instrumentation_enter_entity;
		Entity *instrumentation_exit  = m->info->instrumentation_exit_entity;
		if (instrumentation_enter && instrumentation_exit) {
			String enter = lb_get_entity_name(m, instrumentation_enter);
			String exit  = lb_get_entity_name(m, instrumentation_exit);

			lb_add_attribute_to_proc_with_string(m, p->value, make_string_c("instrument-function-entry"), enter);
			lb_add_attribute_to_proc_with_string(m, p->value, make_string_c("instrument-function-exit"),  exit);
		}
	}
}

gb_internal lbProcedure *lb_create_procedure(lbModule *m, Entity *entity, bool ignore_body) {
	GB_ASSERT(entity != nullptr);
	GB_ASSERT(entity->kind == Entity_Procedure);

	TypeObserver *prev_type_observer = type_observer;
	type_observer = m->type_observer;
	defer (type_observer = prev_type_observer);

	// Skip codegen for unspecialized polymorphic procedures
	if (is_type_polymorphic(entity->type) && !entity->Procedure.is_foreign) {
		Type *bt = base_type(entity->type);
		if (bt->kind == Type_Proc && bt->Proc.is_polymorphic && !bt->Proc.is_poly_specialized) {
			// Do not generate code for unspecialized polymorphic procedures
			return nullptr;
		}
	}
	if (!entity->Procedure.is_foreign) {
		if ((entity->flags & EntityFlag_ProcBodyChecked) == 0) {
			GB_PANIC("%.*s :: %s (was parapoly: %d %d)", LIT(entity->token.string), type_to_string(entity->type), is_type_polymorphic(entity->type, true), is_type_polymorphic(entity->type, false));
		}
	}

	String link_name = {};

	if (ignore_body) {
		lbModule *other_module = lb_module_of_entity(m->gen, entity);
		link_name = lb_get_entity_name(other_module, entity);
	} else {
		link_name = lb_get_entity_name(m, entity);
	}

	{
		StringHashKey key = string_hash_string(link_name);
		lbValue *found = string_map_get(&m->members, key);
		if (found) {
			// NOTE(bill): Two foreign declarations of one name may give it different types, such as an `enum` result
			// and an `int` one. Each keeps its own, so a call through it converts as that declaration says
			lbValue value = *found;
			value.type = entity->type;
			lb_add_entity(m, entity, value);
			return string_map_must_get(&m->procedures, key);
		}
	}

	lbProcedure *p = permanent_alloc_item<lbProcedure>();

	p->module = m;
	p->entity = entity;
	p->name = link_name;

	DeclInfo *decl = entity->decl_info;

	ast_node(pl, ProcLit, decl->proc_lit);
	Type *pt = base_type(entity->type);
	GB_ASSERT(pt->kind == Type_Proc);

	p->type           = entity->type;
	p->type_expr      = decl->type_expr;
	p->body           = pl->body;
	p->inlining       = pl->inlining;
	p->tailing        = pl->tailing;
	p->is_foreign     = entity->Procedure.is_foreign;
	p->is_export      = entity->Procedure.is_export;
	p->is_entry_point = false;

	gbAllocator a = heap_allocator();
	p->children.allocator                = a;
	p->defer_stmts.allocator             = a;
	p->blocks.allocator                  = a;
	p->branch_blocks.allocator           = a;
	p->context_stack.allocator           = a;
	p->scope_stack.allocator             = a;
	p->asan_stack_locals.allocator       = a;
	p->lifetime_locals.allocator         = a;
	p->multi_assign_copy_slots.allocator = a;
	p->lifetime_scopes.allocator         = a;
	p->pending_copies.allocator          = a;
	p->call_temps.allocator              = a;
	p->call_stack.allocator              = a;
	// map_init(&p->selector_values,  0);
	// map_init(&p->selector_addr,    0);
	// map_init(&p->tuple_fix_map,    0);

	if (p->entity != nullptr && p->entity->Procedure.uses_branch_location) {
		p->uses_branch_location = true;
	}

	if (p->is_foreign) {
		lb_add_foreign_library_path(p->module, entity->Procedure.foreign_library);
	}

	LLVMTypeRef func_type = lb_get_procedure_raw_type(m, p->type);

	{
		TEMPORARY_ALLOCATOR_GUARD();
		String symbol = lb_procedure_symbol_name(p->name, p->type);
		char *c_link_name = alloc_cstring(temporary_allocator(), symbol);

		// FastISel can declare memmove first. As with LLVM intrinsics, a
		// second declaration would silently change the symbol name.
		LLVMValueRef existing = nullptr;
		if (symbol == "memmove" || (p->is_foreign && string_starts_with(p->name, str_lit("llvm.")))) {
			existing = LLVMGetNamedFunction(m->mod, c_link_name);
		}
		if (existing != nullptr && LLVMGlobalGetValueType(existing) == func_type) {
			p->value = existing;
		} else {
			p->value = LLVMAddFunction(m->mod, c_link_name, func_type);
		}
	}

	lb_ensure_abi_function_type(m, p);
	lb_add_function_type_attributes(p->value, p->abi_function_type, p->abi_function_type->calling_convention);

	if (build_context.no_plt) {
		lb_add_attribute_to_proc(m, p->value, "nonlazybind");
	}

	switch (build_context.stack_protector) {
		case StackProtector_Ssp:
			lb_add_attribute_to_proc(m, p->value, "ssp");
			break;
		case StackProtector_SspReq:
			lb_add_attribute_to_proc(m, p->value, "sspreq");
			break;
		case StackProtector_SspStrong:
			lb_add_attribute_to_proc(m, p->value, "sspstrong");
			break;
	}

	if (build_context.disable_unwind) {
		lb_add_attribute_to_proc(m, p->value, "nounwind");
	}

	if (pt->Proc.diverging) {
		lb_add_attribute_to_proc(m, p->value, "noreturn");
	}

	if (pt->Proc.calling_convention == ProcCC_Naked) {
		lb_add_attribute_to_proc(m, p->value, "naked");
	}

	if (!entity->Procedure.is_foreign && build_context.disable_red_zone) {
		lb_add_attribute_to_proc(m, p->value, "noredzone");
	}

	switch (p->inlining) {
	case ProcInlining_inline:
		lb_add_attribute_to_proc(m, p->value, "alwaysinline");
		break;
	case ProcInlining_no_inline:
		lb_add_attribute_to_proc(m, p->value, "noinline");
		break;
	default:
		if (build_context.internal_no_inline) {
			lb_add_attribute_to_proc(m, p->value, "noinline");
			break;
		}
	}

	switch (entity->Procedure.optimization_mode) {
	case ProcedureOptimizationMode_None:
		lb_add_attribute_to_proc(m, p->value, "optnone");
		lb_add_attribute_to_proc(m, p->value, "noinline");
		break;
	case ProcedureOptimizationMode_FavorSize:
		lb_add_attribute_to_proc(m, p->value, "optsize");
		break;
	default:
		// need optsize per proc for -o:size;
		// (inliner, unroller, vectorizer, etc check it)
		if (build_context.optimization_level == OptimizationLevel_Size) {
			lb_add_attribute_to_proc(m, p->value, "optsize");
		}
		break;
	}

	lb_add_target_attributes_to_proc(m, p->value);
	if (pt->Proc.enable_target_feature.len != 0) {
		lb_add_target_features_to_proc(m, p->value, pt->Proc.enable_target_feature);
	}

	if (entity->flags & EntityFlag_Cold) {
		lb_add_attribute_to_proc(m, p->value, "cold");
	}

	if (p->is_export) {
		LLVMSetLinkage(p->value, LLVMDLLExportLinkage);
		LLVMSetDLLStorageClass(p->value, LLVMDLLExportStorageClass);
		LLVMSetVisibility(p->value, LLVMDefaultVisibility);

		lb_set_wasm_export_attributes(p->value, p->name);
	} else if (!p->is_foreign) {
		if (USE_SEPARATE_MODULES) {
			// NOTE(bill): Another module's declaration gets the same visibility as the definition
			LLVMSetLinkage(p->value, LLVMExternalLinkage);
			lb_set_separate_modules_visibility(p->value, entity);
		} else {
			LLVMSetLinkage(p->value, LLVMInternalLinkage);

			// NOTE(bill): if a procedure is defined in package runtime and uses a custom link name,
			// then it is very likely it is required by LLVM and thus cannot have internal linkage
			if (entity->pkg != nullptr && entity->pkg->kind == Package_Runtime && p->body != nullptr) {
				GB_ASSERT(entity->kind == Entity_Procedure);
				String link_name = entity->Procedure.link_name;
				if (entity->flags & EntityFlag_CustomLinkName &&
					link_name != "") {
					if (string_starts_with(link_name, str_lit("__"))) {
						LLVMSetLinkage(p->value, LLVMExternalLinkage);
					} else {
						LLVMSetLinkage(p->value, LLVMInternalLinkage);
					}
				}
			}
		}
	}

	if (p->is_foreign) {
		lb_set_wasm_procedure_import_attributes(p->value, entity, p->name);
	}

	if (entity->Procedure.link_section.len > 0) {
		LLVMSetSection(p->value, alloc_cstring(permanent_allocator(), entity->Procedure.link_section));
	}

	lbFunctionType *ft = p->abi_function_type;
	GB_ASSERT(ft != nullptr);

	if (pt->Proc.param_count) {
		TypeTuple *params = &pt->Proc.params->Tuple;
		isize parameter_index = 0;   // 0-based position among the Odin proc params in the LLVM function signature
		isize ft_args_index = 0;     // index into ft->args
		bool  is_odin_cc = is_calling_convention_odin(ft->calling_convention);
		for (isize i = 0; i < pt->Proc.param_count; i++) {
			Entity *e = params->variables[i];
			if (e->kind != Entity_Variable) {
				continue;
			}

			if (i+1 == params->variables.count && pt->Proc.c_vararg) {
				continue;
			}

			GB_ASSERT(ft_args_index < ft->args.count);
			lbArgType *arg = &ft->args[ft_args_index++];
			if (arg->kind == lbArg_Ignore) {
				// these are not present in the LLVM function signature, don't advance parameter_index
				continue;
			}
			if (arg->pad_type != nullptr) {
				parameter_index += 1;
			}

			// NOTE(bill): attribute index 0 is the return value
			isize index = lb_function_type_arg_param_index(ft, cast(unsigned)parameter_index)+1;

			// NOTE(bill): Slice-like ones are handled by `lb_generate_no_alias_split`
			if (e->flags&EntityFlag_NoAlias && is_type_internally_pointer_like(e->type)) {
				lb_add_proc_attribute_at_index(p, index, "noalias");
			} else if (arg->kind == lbArg_Indirect && !arg->is_byval && is_odin_cc &&
			           !build_context.internal_by_reference && type_size_of(e->type) > 16) {
				// NOTE(bill): The caller copies such an argument whenever something could write it during the call.
				// Stores elsewhere then never force a reload through it, e.g. of a by-value `#soa[]`'s column pointers.
				lb_add_proc_attribute_at_index(p, index, "noalias");
			}
			if (e->flags&EntityFlag_NoCapture) {
				if (is_type_internally_pointer_like(e->type)) {
					lb_add_nocapture_proc_attribute_at_index(p, index);
				}
			}
			parameter_index += lb_arg_value_param_count(arg);
		}
	}

	if (ignore_body) {
		p->body = nullptr;
		LLVMSetLinkage(p->value, LLVMExternalLinkage);
	}
	// NOTE(bill): A declaration of a procedure another module defines refers to a definition the program has.
	// It stays external, whatever linkage that definition has.
	if (!ignore_body || p->is_foreign) {
		lb_set_linkage_from_entity_flags(p->module, p->value, entity->flags, p->body != nullptr);
	}

	// With LTO on all platforms, required procedures with external linkage need to be added to
	// llvm.used to survive linker-level dead code elimination. This is necessary because
	// LLVM may generate implicit calls to runtime builtins (e.g., __extendhfsf2 for f16
	// conversions) during instruction lowering, after the IR is finalized.
	if (build_context.lto_kind != LTO_None) {
		if (entity->flags & EntityFlag_Require) {
			LLVMLinkage linkage = LLVMGetLinkage(p->value);
			if (linkage != LLVMInternalLinkage) {
				lb_append_to_used(m, p->value);
			}
		}
	}

	if (p->body != nullptr) {
		lb_set_procedure_body_attributes(p);
	}

	lbValue proc_value = {p->value, p->type};
	lb_add_entity(m, entity,  proc_value);
	lb_add_member(m, p->name, proc_value);
	lb_add_procedure_value(m, p);

	return p;
}

gb_internal lbProcedure *lb_create_dummy_procedure(lbModule *m, String link_name, Type *type) {
	{
		lbValue *found = string_map_get(&m->members, link_name);
		GB_ASSERT_MSG(found == nullptr, "failed to create dummy procedure for: %.*s", LIT(link_name));
	}

	lbProcedure *p = permanent_alloc_item<lbProcedure>();

	p->module = m;
	p->name = link_name;

	p->type           = type;
	p->type_expr      = nullptr;
	p->body           = nullptr;
	p->tags           = 0;
	p->inlining       = ProcInlining_none;
	p->tailing        = ProcTailing_none;
	p->is_foreign     = false;
	p->is_export      = false;
	p->is_entry_point = false;

	gbAllocator a = permanent_allocator();
	p->children.allocator                = a;
	p->defer_stmts.allocator             = a;
	p->blocks.allocator                  = a;
	p->branch_blocks.allocator           = a;
	p->context_stack.allocator           = a;
	p->asan_stack_locals.allocator       = a;
	p->lifetime_locals.allocator         = a;
	p->multi_assign_copy_slots.allocator = a;
	p->lifetime_scopes.allocator         = a;
	p->pending_copies.allocator          = a;
	p->call_temps.allocator              = a;
	p->call_stack.allocator              = a;
	map_init(&p->tuple_fix_map, 0);


	char *c_link_name = alloc_cstring(permanent_allocator(), p->name);
	LLVMTypeRef func_type = lb_get_procedure_raw_type(m, p->type);

	p->value = LLVMAddFunction(m->mod, c_link_name, func_type);
	lb_add_target_attributes_to_proc(m, p->value);

	Type *pt = p->type;
	LLVMSetFunctionCallConv(p->value, lb_calling_convention_kind(pt->Proc.calling_convention));
	lb_add_function_type_attributes(p->value, lb_get_function_type(m, p->type), pt->Proc.calling_convention);
	lbValue proc_value = {p->value, p->type};
	lb_add_member(m, p->name, proc_value);
	lb_add_procedure_value(m, p);


	// return-by-ptr is index 1
	if (pt->Proc.return_by_pointer) {
		lb_add_proc_attribute_at_index(p, 1, "sret");
		lb_add_proc_attribute_at_index(p, 1, "noalias");
	}

	if (pt->Proc.calling_convention == ProcCC_Odin) {
		// context is the last parameter
		isize context_index = cast(isize)LLVMCountParams(p->value);
		lb_add_proc_attribute_at_index(p, context_index, "noalias");
		lb_add_proc_attribute_at_index(p, context_index, "nonnull");
		lb_add_nocapture_proc_attribute_at_index(p, context_index);
	}
	return p;
}


// gb_internal lbValue lb_value_param(lbProcedure *p, Entity *e, Type *abi_type, i32 index, lbParamPasskind *kind_) {
// 	lbParamPasskind kind = lbParamPass_Value;

// 	if (e != nullptr && !are_types_identical(abi_type, e->type)) {
// 		if (is_type_pointer(abi_type)) {
// 			GB_ASSERT(e->kind == Entity_Variable);
// 			Type *av = core_type(type_deref(abi_type));
// 			if (are_types_identical(av, core_type(e->type))) {
// 				kind = lbParamPass_Pointer;
// 				if (e->flags&EntityFlag_Value) {
// 					kind = lbParamPass_ConstRef;
// 				}
// 			} else {
// 				kind = lbParamPass_BitCast;
// 			}
// 		} else if (is_type_integer(abi_type)) {
// 			kind = lbParamPass_Integer;
// 		} else if (abi_type == t_llvm_bool) {
// 			kind = lbParamPass_Value;
// 		} else if (is_type_boolean(abi_type)) {
// 			kind = lbParamPass_Integer;
// 		} else if (is_type_simd_vector(abi_type)) {
// 			kind = lbParamPass_BitCast;
// 		} else if (is_type_float(abi_type)) {
// 			kind = lbParamPass_BitCast;
// 		} else if (is_type_tuple(abi_type)) {
// 			kind = lbParamPass_Tuple;
// 		} else if (is_type_proc(abi_type)) {
// 			kind = lbParamPass_Value;
// 		} else {
// 			GB_PANIC("Invalid abi type pass kind %s", type_to_string(abi_type));
// 		}
// 	}

// 	if (kind_) *kind_ = kind;
// 	lbValue res = {};
// 	res.value = LLVMGetParam(p->value, cast(unsigned)index);
// 	res.type = abi_type;
// 	return res;
// }



gb_internal void lb_start_block(lbProcedure *p, lbBlock *b) {
	GB_ASSERT(b != nullptr);
	if (!b->appended) {
		b->appended = true;
		LLVMAppendExistingBasicBlock(p->value, b->block);
	}
	LLVMPositionBuilderAtEnd(p->builder, b->block);
	p->curr_block = b;
}

gb_internal void lb_set_debug_position_to_procedure_begin(lbProcedure *p) {
	if (p->debug_info == nullptr) {
		return;
	}
	TokenPos pos = {};
	if (p->body != nullptr) {
		pos = ast_token(p->body).pos;
	} else if (p->type_expr != nullptr) {
		pos = ast_token(p->type_expr).pos;
	} else if (p->entity != nullptr) {
		pos = p->entity->token.pos;
	}
	if (pos.file_id != 0) {
		LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_token_pos(p, pos));
	}
}

gb_internal void lb_set_debug_position_to_procedure_end(lbProcedure *p) {
	if (p->debug_info == nullptr) {
		return;
	}
	TokenPos pos = {};
	if (p->body != nullptr) {
		pos = ast_end_token(p->body).pos;
	} else if (p->type_expr != nullptr) {
		pos = ast_end_token(p->type_expr).pos;
	} else if (p->entity != nullptr) {
		pos = p->entity->token.pos;
	}
	if (pos.file_id != 0) {
		LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_token_pos(p, pos));
	}
}

// NOTE(bill): A memcpy of a small parameter becomes one wide load. That load cannot be store-forwarded
// from the caller's narrower field stores and stalls. Copy a few scalar fields one at a time instead.
gb_internal void lb_copy_small_parameter(lbProcedure *p, lbValue dst, lbValue src, Type *type) {
	enum {MAX_FIELDS = 4};

	LLVMTypeRef llvm_type = lb_type(p->module, type);
	i64         size      = type_size_of(type);

	lbAggregateLeaf leaves[LB_SCALARIZE_MAX_LEAVES] = {};
	isize leaf_count = 0;

	unsigned path[LB_SCALARIZE_MAX_DEPTH] = {};

	bool by_fields = lb_aggregate_leaves(llvm_type, path, 0, leaves, &leaf_count) && leaf_count <= MAX_FIELDS;

	i64 field_size = 0;
	for (isize i = 0; by_fields && i < leaf_count; i++) {
		LLVMTypeRef leaf_type = nullptr;
		lb_aggregate_path_offset(llvm_type, leaves[i].path, leaves[i].depth, &leaf_type);
		field_size += lb_sizeof(leaf_type);
	}

	if (!by_fields || field_size != size) {
		lb_mem_copy_non_overlapping(p, dst, src, lb_const_int(p->module, t_uint, size));
		return;
	}

	unsigned alignment = cast(unsigned)type_align_of(type);
	for (isize i = 0; i < leaf_count; i++) {
		LLVMTypeRef leaf_type = nullptr;
		i64 offset = lb_aggregate_path_offset(llvm_type, leaves[i].path, leaves[i].depth, &leaf_type);

		LLVMValueRef src_ptr = lb_aggregate_field_gep(p->module, p->builder, llvm_type, src.value, leaves[i].path, leaves[i].depth);
		LLVMValueRef dst_ptr = lb_aggregate_field_gep(p->module, p->builder, llvm_type, dst.value, leaves[i].path, leaves[i].depth);

		LLVMValueRef value = LLVMBuildLoad2(p->builder, leaf_type, src_ptr, "");
		LLVMSetAlignment(value, 1);
		LLVMValueRef store = LLVMBuildStore(p->builder, value, dst_ptr);
		LLVMSetAlignment(store, lb_aggregate_field_alignment(alignment, offset));
	}
}

gb_internal void lb_begin_procedure_body(lbProcedure *p) {
	DeclInfo *decl = decl_info_of_entity(p->entity);
	if (decl != nullptr) {
		for_array(i, decl->proc->labels) {
			BlockLabel bl = decl->proc->labels[i];
			lbBranchBlocks bb = {bl.label, nullptr, nullptr};
			array_add(&p->branch_blocks, bb);
		}
	}

	p->builder = LLVMCreateBuilderInContext(p->module->ctx);

	// NOTE(bill): The allocas, the argument spills, the parameter stores, and the body all start in one block.
	// At -o:none a separate block of allocas makes the register allocator spill and reload the arguments across it.
	// Some targets (arm64) also keep its branch as a real instruction.
	// DWARF's prologue_end then lands before the parameter stores.
	p->entry_block = lb_create_block(p, "entry", true);
	lb_start_block(p, p->entry_block);
	p->decls_end = LLVMBuildAlloca(p->builder, LLVMInt8TypeInContext(p->module->ctx), "decls.end");

	// NOTE(bill): CodeView gives an instruction without a location the line of the next located instruction.
	// For the parameter stores below that is the first statement of the body.
	// A breakpoint on that statement would then stop before the stores.
	// They take the procedure's opening line instead.
	// DWARF leaves them without a line and keeps its prologue_end after them.
	if (build_context.metrics.os == TargetOs_windows) {
		lb_set_debug_position_to_procedure_begin(p);
	}

	map_init(&p->direct_parameters);
	p->variadic_reuses.allocator = heap_allocator();

	GB_ASSERT(p->type != nullptr);

	lb_ensure_abi_function_type(p->module, p);
	if (p->type->Proc.calling_convention == ProcCC_Odin) {
		lb_push_context_onto_stack_from_implicit_parameter(p);
	}
	{
		lbFunctionType *ft = p->abi_function_type;

		lbValue return_ptr_value = {};
		if (ft->ret.kind == lbArg_Indirect) {
			String name = str_lit("agg.result");
			if (ft->multiple_return_original_type &&
			    p->type->Proc.has_named_results) {
				auto const &variables = p->type->Proc.results->Tuple.variables;
				Entity *e = variables[variables.count-1];
				if (!is_blank_ident(e->token)) {
					name = e->token.string;
				}
			}

			Type *return_ptr_type = reduce_tuple_to_single_type(p->type->Proc.results);
			bool split_returns = ft->multiple_return_original_type != nullptr;
			if (split_returns) {
				GB_ASSERT(is_type_tuple(return_ptr_type));
				auto const &variables = return_ptr_type->Tuple.variables;
				return_ptr_type = variables[variables.count-1]->type;
			}
			Type *ptr_type = alloc_type_pointer(return_ptr_type);
			Entity *e = alloc_entity_param(nullptr, make_token_ident(name), ptr_type, false, false);
			e->flags |= EntityFlag_NoAlias;

			return_ptr_value.value = LLVMGetParam(p->value, lb_function_type_return_ptr_index(ft));
			LLVMSetValueName2(return_ptr_value.value, cast(char const *)name.text, name.len);
			return_ptr_value.type = ptr_type;
			p->return_ptr = lb_addr(return_ptr_value);

			lb_add_entity(p->module, e, return_ptr_value);
		}

		if (p->type->Proc.params != nullptr) {
			TypeTuple *params = &p->type->Proc.params->Tuple;

			unsigned raw_input_parameters_count = LLVMCountParams(p->value);
			p->raw_input_parameters = array_make<LLVMValueRef>(permanent_allocator(), raw_input_parameters_count);
			LLVMGetParams(p->value, p->raw_input_parameters.data);

			bool is_odin_cc = is_calling_convention_odin(ft->calling_convention);

			unsigned param_index = 0;      // index into ft->args and the source param position used for debug info
			unsigned llvm_param_index = 0; // 0-based position among the Odin proc params in the LLVM function signature
			for_array(i, params->variables) {
				Entity *e = params->variables[i];
				if (e->kind != Entity_Variable) {
					continue;
				}

				if (e->flags & EntityFlag_CVarArg) {
					GB_ASSERT(i+1 == params->variables.count);
					continue;
				}

				lbArgType *arg_type = &ft->args[param_index];
				defer (param_index += 1);
				// lbArg_Ignore params are not present in the LLVM function signature,
				// so they don't advance the LLVM signature position
				defer (if (arg_type->kind != lbArg_Ignore) {
					llvm_param_index += lb_arg_value_param_count(arg_type);
				});
				if (arg_type->kind != lbArg_Ignore && arg_type->pad_type != nullptr) {
					llvm_param_index += 1;
				}

				if (arg_type->kind == lbArg_Ignore) {
					// Even though it is an ignored argument, it might still be referenced in the
					// body.
					lbValue dummy = lb_add_local_generated(p, e->type, false).addr;
					lb_add_entity(p->module, e, dummy);
				} else if (arg_type->kind == lbArg_Direct) {
					if (e->token.string.len != 0 && !is_blank_ident(e->token.string)) {
						LLVMTypeRef   param_type     = lb_type(p->module, e->type);
						LLVMValueRef *params         = &p->raw_input_parameters[lb_function_type_arg_param_index(ft, llvm_param_index)];
						LLVMValueRef  original_value = params[0];
						if (arg_type->expand) {
							// the struct put back together from its elements, which are the parameters
							LLVMTypeRef abi_type = arg_type->cast_type != nullptr ? arg_type->cast_type : arg_type->type;
							isize index = 0;
							original_value = lb_build_aggregate_from_leaves(p->builder, abi_type, params, &index);
						}
						LLVMValueRef value = nullptr;
						if (arg_type->coerce_offsets.count > 0) {
							value = lb_coerce_fields_store(p, original_value, e->type, arg_type);
						} else if (arg_type->split_vector) {
							value = lb_join_vector(p, original_value, param_type);
						} else {
							value = OdinLLVMBuildTransmute(p, original_value, param_type);
						}

						lbValue param = {};
						param.value = value;
						param.type = e->type;

						map_set(&p->direct_parameters, e, param);

						lbValue ptr = lb_address_from_load_or_generate_local(p, param);
						GB_ASSERT(LLVMIsAAllocaInst(ptr.value));
						lb_add_entity(p->module, e, ptr);
						ptr_set_add(&p->parameter_storage, ptr.value);
						lb_add_debug_param_variable(p, ptr.value, e->type, e->token, param_index+1, p->curr_block);
					}
				} else if (arg_type->kind == lbArg_Indirect) {
					if (e->token.string.len != 0 && !is_blank_ident(e->token.string)) {
						i64 sz = type_size_of(e->type);
						bool do_callee_copy = false;

						if (is_odin_cc) {
							do_callee_copy = sz <= 16;
						}

						bool realign =arg_type->is_byval && type_align_of(e->type) > arg_type->byval_alignment;
						if (realign) {
							do_callee_copy = true;
						}

						lbValue ptr = {};
						ptr.value = LLVMGetParam(p->value, lb_function_type_arg_param_index(ft, llvm_param_index));
						ptr.type = alloc_type_pointer(e->type);
						LLVMValueRef incoming_ptr = ptr.value;

						if (do_callee_copy) {
							lbValue new_ptr = lb_add_local_generated(p, e->type, false).addr;
							if (sz <= 16 && !realign) {
								lb_copy_small_parameter(p, new_ptr, ptr, e->type);
							} else {
								lb_mem_copy_non_overlapping(p, new_ptr, ptr, lb_const_int(p->module, t_uint, sz));
							}
							ptr = new_ptr;
						} else if (!build_context.internal_by_reference && is_odin_cc) {
							ptr = lb_copy_indirect_param(p, ptr);
						}

						lb_add_entity(p->module, e, ptr);
						// NOTE(bill): A C caller passes a copy for the call alone, but not for a `#by_ptr` parameter.
						// An Odin caller passing by reference passes its original.
						if ((e->flags & EntityFlag_ByPtr) == 0 && (!is_odin_cc || ptr.value != incoming_ptr)) {
							ptr_set_add(&p->parameter_storage, ptr.value);
						}
						lb_add_debug_param_variable(p, incoming_ptr, e->type, e->token, param_index+1, p->curr_block);
					}
				}
			}
		}

		if (p->type->Proc.has_named_results) {
			GB_ASSERT(p->type->Proc.result_count > 0);
			TypeTuple *results = &p->type->Proc.results->Tuple;

			for_array(i, results->variables) {
				Entity *e = results->variables[i];
				GB_ASSERT(e->kind == Entity_Variable);

				if (e->token.string != "") {
					GB_ASSERT(!is_blank_ident(e->token));

					// NOTE(bill): Don't even bother trying to optimize this with the return ptr value
					// This will violate the defer rules if you do:
					//         foo :: proc() -> (x, y: T) {
					//                 defer x = ... // defer is executed after the `defer`
					//                 return // the values returned should be zeroed
					//         }
					// NOTE(bill): REALLY, don't even bother.
					//
					// IMPORTANT NOTE(bill): REALLY, don't even bother!!!!!!
					lbAddr res = lb_add_local(p, e->type, e);

					if (e->Variable.param_value.kind != ParameterValue_Invalid) {
						GB_ASSERT(e->Variable.param_value.kind != ParameterValue_Location);
						GB_ASSERT(e->Variable.param_value.kind != ParameterValue_Expression);
						lbValue c = lb_handle_param_value(p, e->type, e->Variable.param_value, nullptr, nullptr);
						lb_addr_store(p, res, c);
					}

				}
			}

		}
	}

	lb_set_debug_position_to_procedure_begin(p);
	if (p->debug_info != nullptr && p->context_stack.count != 0) {
		lb_add_debug_context_variable(p, lb_find_or_generate_context_ptr(p));
	}
}

// NOTE(bill, 2026-11-19): Indirect Odin parameters are values (`-internal-by-reference` goes back to `T const &`):
// The caller copies an indirect Odin argument when something could write it during the call.
// It passes the original address of a constant, a temporary, or a local whose address never escapes.
// The callee keeps each indirect parameter in a local copy, and forwarding that local follows the same rule.
// The callee's parameter is `noalias`: nothing but the callee reaches that memory during the call.
// A copy is made up front and dropped at the end of the procedure if its local's address did not escape.
// A parameter whose address escapes keeps its copy: writes through that address never reach the caller.
// An `any` boxed from a value straight into a call is not an escape: the value is only reachable through it during that call.
// That call still gets copies of its by-value arguments.
// Writing through such an `any` of a parameter reaches the caller's storage: `any` is the escape hatch.
// Once every procedure is built, a copy is also dropped when its call writes nothing outside the callee's own memory.
gb_internal lbPendingCopy lb_copy_to_new_local(lbProcedure *p, LLVMValueRef src, Type *type) {
	unsigned     align = cast(unsigned)type_align_of(type);
	LLVMValueRef size  = lb_const_int(p->module, t_uint, type_size_of(type)).value;

	// NOTE(bill): The copy starts with exactly the alignment the original address has.
	// Loads and stores through it must stay valid when the copy is dropped.
	lbPendingCopy c = {};
	c.temp  = llvm_alloca(p, lb_type(p->module, type), align, "");
	c.copy  = LLVMBuildMemCpy(p->builder, c.temp, align, src, align, size);
	c.align = align;
	return c;
}

gb_internal lbValue lb_copy_indirect_param(lbProcedure *p, lbValue ptr) {
	lbPendingCopy c = lb_copy_to_new_local(p, ptr.value, type_deref(ptr.type));
	c.local = c.temp;
	array_add(&p->pending_copies, c);
	return lbValue{c.temp, ptr.type};
}

// NOTE(bill): `inst` goes right after `after`, and takes its debug location.
gb_internal void lb_move_after(lbProcedure *p, LLVMValueRef inst, LLVMValueRef after) {
	LLVMBasicBlockRef block = LLVMGetInsertBlock(p->builder);
	LLVMMetadataRef   loc   = LLVMGetCurrentDebugLocation2(p->builder);

	LLVMInstructionRemoveFromParent(inst);
	if (LLVMValueRef next = LLVMGetNextInstruction(after)) {
		LLVMPositionBuilderBefore(p->builder, next);
	} else {
		LLVMPositionBuilderAtEnd(p->builder, LLVMGetInstructionParent(after));
	}
	LLVMSetCurrentDebugLocation2(p->builder, LLVMInstructionGetDebugLoc(after));
	LLVMInsertIntoBuilder(p->builder, inst);

	LLVMPositionBuilderAtEnd(p->builder, block);
	LLVMSetCurrentDebugLocation2(p->builder, loc);
}

gb_internal lbValue lb_copy_indirect_arg_if_aliased(lbProcedure *p, lbValue x) {
	if (p->in_multi_assignment || !lb_is_plain_load(p->module, x.value)) {
		return lb_aligned_address_from_load_or_generate_local(p, x);
	}
	lbValue ptr   = {LLVMGetOperand(x.value, 0), alloc_type_pointer(x.type)};
	i64     align = type_align_of(x.type);
	if (lb_known_value_address_alignment(p, x, ptr, align) < align) {
		return lb_aligned_address_from_load_or_generate_local(p, x);
	}

	LLVMValueRef base = lb_pointer_base(ptr.value);
	if (LLVMIsAGlobalVariable(base) && LLVMIsGlobalConstant(base)) {
		return ptr;
	}

	lbPendingCopy c = lb_copy_to_new_local(p, ptr.value, x.type);
	// NOTE(bill): The later arguments may have written the original since it was loaded.
	// The copy is then made where the argument was evaluated.
	// A store into the original itself keeps the copy, even when the original's address does not escape.
	lbWrites writes = lb_writes_since_load(p, x.value);
	if (writes != lbWrites_None) {
		lb_move_after(p, c.copy, x.value);
	}
	if (LLVMIsAAllocaInst(base) && writes != lbWrites_Direct) {
		c.local = base;
	}
	c.call = lb_current_call(p);
	array_add(&p->pending_copies, c);
	return lbValue{c.temp, ptr.type};
}

gb_internal String lb_called_function_name(LLVMValueRef call) {
	LLVMValueRef callee = LLVMGetCalledValue(call);
	if (callee == nullptr) {
		return {};
	}
	if (!LLVMIsAFunction(callee)) {
		return {};
	}

	return lb_value_name(callee);
}

gb_internal bool lb_is_memory_intrinsic_call(LLVMValueRef call) {
	String s = lb_called_function_name(call);
	if (!string_starts_with(s, str_lit("llvm."))) {
		return s == "memmove" || s == "memcpy" || s == "memset";
	}
	return string_starts_with(s, str_lit("llvm.memcpy"))    ||
	       string_starts_with(s, str_lit("llvm.memmove"))   ||
	       string_starts_with(s, str_lit("llvm.memset"))    ||
	       string_starts_with(s, str_lit("llvm.lifetime.")) ||
	       string_starts_with(s, str_lit("llvm.dbg."));
}

gb_internal bool lb_pointer_may_escape(lbProcedure *p, LLVMValueRef ptr) {
	for (LLVMUseRef use = LLVMGetFirstUse(ptr); use != nullptr; use = LLVMGetNextUse(use)) {
		LLVMValueRef user = LLVMGetUser(use);
		if (LLVMIsALoadInst(user)) {
			continue;
		}
		if (LLVMIsAStoreInst(user)) {
			if (LLVMGetOperand(user, 0) == ptr) {
				return true;
			}
			continue;
		}
		if (LLVMIsAGetElementPtrInst(user) || LLVMIsABitCastInst(user) || LLVMIsAAddrSpaceCastInst(user)) {
			if (LLVMGetOperand(user, 0) != ptr) {
				return true;
			}
			if (map_get(&p->any_boxes, user) != nullptr) {
				continue;
			}
			if (lb_pointer_may_escape(p, user)) {
				return true;
			}
			continue;
		}
		if (!LLVMIsACallInst(user)) {
			return true;
		}
		if (lb_is_memory_intrinsic_call(user)) {
			continue;
		}
		if (LLVMGetCalledValue(user) == ptr) {
			return true;
		}

		u64 *mask = map_get(&p->uncaptured_arg_masks, user);
		unsigned n = cast(unsigned)LLVMGetNumArgOperands(user);
		for (unsigned i = 0; i < n; i++) {
			if (LLVMGetOperand(user, i) != ptr) {
				continue;
			}
			if (mask == nullptr || i >= 64 || (*mask & (1ull<<i)) == 0) {
				return true;
			}
		}
	}
	return false;
}

gb_internal bool lb_boxed_for_call(lbProcedure *p, LLVMValueRef local, i32 call) {
	for (auto const &entry : p->any_boxes) {
		if (entry.value == call && lb_pointer_base(entry.key) == local) {
			return true;
		}
	}
	return false;
}

// NOTE(bill): The copy's source is read from the `memcpy`: dropping a parameter's copy replaces the source of the copies made from it.
gb_internal void lb_drop_copy(LLVMValueRef copy, LLVMValueRef temp) {
	LLVMValueRef src = LLVMGetOperand(copy, 1);
	LLVMInstructionEraseFromParent(copy);
	for (LLVMUseRef use = LLVMGetFirstUse(temp); use != nullptr; /**/) {
		LLVMValueRef user = LLVMGetUser(use);
		use = LLVMGetNextUse(use);
		if (LLVMIsACallInst(user) && string_starts_with(lb_called_function_name(user), str_lit("llvm.lifetime."))) {
			LLVMInstructionEraseFromParent(user);
		}
	}
	LLVMReplaceAllUsesWith(temp, src);
	LLVMInstructionEraseFromParent(temp);
}

gb_internal bool lb_copy_escapes(lbProcedure *p, PtrMap<LLVMValueRef, bool> *escapes, lbPendingCopy const &c) {
	if (c.local == nullptr) {
		return true;
	}
	bool *found = map_get(escapes, c.local);
	if (found != nullptr) {
		return *found;
	}
	bool escaped = lb_pointer_may_escape(p, c.local);
	map_set(escapes, c.local, escaped);
	return escaped;
}

// NOTE(bill): The callee's by-value parameters are `noalias`, and two of them must not be one memory.
// A call given one local more than once, whole or in parts, keeps the copies of all but one.
gb_internal bool lb_local_given_again(Array<lbPendingCopy const *> const &dropped, lbPendingCopy const &c) {
	if (c.call == 0) {
		return false;
	}
	for (lbPendingCopy const *d : dropped) {
		if (d->call == c.call && d->local == c.local) {
			return true;
		}
	}
	return false;
}

gb_internal void lb_drop_unneeded_copies(lbProcedure *p) {
	PtrMap<LLVMValueRef, bool> escapes = {};
	lbModule *m = p->module;
	Array<lbPendingCopy const *> dropped = {};
	array_init(&dropped, heap_allocator());

	// NOTE(bill): Backwards: the copies made from a parameter's local are dropped before the parameter's own copy.
	for (isize i = p->pending_copies.count-1; i >= 0; i -= 1) {
		lbPendingCopy const &c = p->pending_copies[i];

		// NOTE(bill): e.g. array arithmetic raised the copy's alignment for its vector loads.
		// The original address need not have that alignment.
		if (LLVMGetAlignment(c.temp) != c.align) {
			continue;
		}
		// NOTE(bill): A copy stays when its local escapes, and for the call an `any` of the local is boxed for.
		// Once every procedure is built, a read-only call may still drop it.
		if (lb_copy_escapes(p, &escapes, c) || lb_boxed_for_call(p, c.local, c.call) || lb_local_given_again(dropped, c)) {
			lbKeptCopy kept = {c.temp, c.copy, c.local == c.temp};
			mutex_lock(&m->kept_copies_mutex);
			array_add(&m->kept_copies, kept);
			mutex_unlock(&m->kept_copies_mutex);
			continue;
		}
		array_add(&dropped, &c);
		lb_drop_copy(c.copy, c.temp);
	}
	array_free(&dropped);
	map_destroy(&escapes);

	array_free(&p->pending_copies);
	map_destroy(&p->uncaptured_arg_masks);
	map_destroy(&p->any_boxes);
	array_free(&p->call_stack);
}

// NOTE(bill): A read-only procedure writes no memory outside its own locals and result slots, and nor does anything it calls.
// A call to it cannot write the original of a by-value argument.
// A call that never comes back is no write: the callee never reads its parameters again.
struct lbWriteScan {
	bool                writes;  // it writes outside its own memory, or calls something unknown
	Array<LLVMValueRef> callees; // it is read-only only if these are
	Array<lbWriteScan *> callers;
};

struct lbReadOnlyCalls {
	bool                                overlay;
	lbModule *                          caller;
	PtrMap<u64, struct lbCachedCall>    calls;
	lbGenerator *                       gen;
	PtrMap<LLVMValueRef, lbProcedure *> definitions; // a called function's definition (null: none)
	PtrMap<LLVMValueRef, lbWriteScan *> scans;       // the procedures scanned so far
};

gb_internal bool lb_is_result_slot_param(lbProcedure *p, LLVMValueRef v) {
	if (!LLVMIsAArgument(v)) {
		return false;
	}
	lbFunctionType *ft = p->abi_function_type;
	if (ft->ret.kind == lbArg_Indirect && v == LLVMGetParam(p->value, lb_function_type_return_ptr_index(ft))) {
		return true;
	}
	if (ft->multiple_return_original_type == nullptr) {
		return false;
	}

	isize split_index = lb_function_type_split_results_index(ft);
	for (isize i = 0; i+1 < p->type->Proc.result_count; i++) {
		if (v == LLVMGetParam(p->value, lb_function_type_arg_param_index(ft, cast(unsigned)(split_index+i)))) {
			return true;
		}
	}
	return false;
}

gb_internal bool lb_is_own_memory(lbProcedure *p, LLVMValueRef ptr) {
	LLVMValueRef base = lb_pointer_base(ptr);
	return LLVMIsAAllocaInst(base) || lb_is_result_slot_param(p, base);
}

// NOTE(bill): The `memory` attribute holds two bits per location, and `Mod` is the higher one.
// Location 1 is memory that Odin code cannot reach.
gb_internal bool lb_intrinsic_may_write(LLVMValueRef fn) {
	static unsigned const kind = LLVMGetEnumAttributeKindForName("memory", 6);
	LLVMAttributeRef attr = LLVMGetEnumAttributeAtIndex(fn, cast(LLVMAttributeIndex)LLVMAttributeFunctionIndex, kind);
	if (attr == nullptr) {
		return true;
	}
	u64 effects = LLVMGetEnumAttributeValue(attr);
	return (effects & (0xAAAAAAAAull & ~0x8ull)) != 0;
}

enum lbCallWrites {
	lbCallWrites_Nothing,
	lbCallWrites_Destination, // `memcpy`, `memmove`, or `memset`: its first argument
	lbCallWrites_Callee,      // whatever the called procedure writes
	lbCallWrites_Anything,
};

gb_internal lbCallWrites lb_call_writes(LLVMValueRef call) {
	LLVMValueRef next = LLVMGetNextInstruction(call);
	if (next != nullptr && LLVMIsAUnreachableInst(next)) {
		return lbCallWrites_Nothing;
	}
	LLVMValueRef callee = LLVMGetCalledValue(call);
	if (!LLVMIsAFunction(callee)) {
		return lbCallWrites_Anything;
	}
	String name = lb_called_function_name(call);
	if (string_starts_with(name, str_lit("llvm.lifetime.")) || string_starts_with(name, str_lit("llvm.dbg."))) {
		return lbCallWrites_Nothing;
	}
	// NOTE(bill): A generated equality procedure only reads, e.g. the case values a `switch` compares its tag with.
	if (string_starts_with(name, str_lit("__$equal"))) {
		return lbCallWrites_Nothing;
	}
	if (lb_is_memory_intrinsic_call(call)) {
		return lbCallWrites_Destination;
	}
	if (string_starts_with(name, str_lit("llvm."))) {
		return lb_intrinsic_may_write(callee) ? lbCallWrites_Anything : lbCallWrites_Nothing;
	}
	return lbCallWrites_Callee;
}

gb_internal void lb_scan_writes(lbProcedure *p, lbWriteScan *scan) {
	scan->writes = false;
	scan->callees.count = 0;
	for (LLVMBasicBlockRef bb = LLVMGetFirstBasicBlock(p->value); bb != nullptr && !scan->writes; bb = LLVMGetNextBasicBlock(bb)) {
		for (LLVMValueRef i = LLVMGetFirstInstruction(bb); i != nullptr && !scan->writes; i = LLVMGetNextInstruction(i)) {
			switch (LLVMGetInstructionOpcode(i)) {
			case LLVMStore:
				scan->writes = !lb_is_own_memory(p, LLVMGetOperand(i, 1));
				break;
			case LLVMAtomicRMW:
			case LLVMAtomicCmpXchg:
				scan->writes = true;
				break;
			case LLVMCall:
				switch (lb_call_writes(i)) {
				case lbCallWrites_Nothing:     break;
				case lbCallWrites_Destination: scan->writes = !lb_is_own_memory(p, LLVMGetOperand(i, 0)); break;
				case lbCallWrites_Callee:      array_add(&scan->callees, LLVMGetCalledValue(i));          break;
				case lbCallWrites_Anything:    scan->writes = true;                                       break;
				}
				break;
			}
		}
	}
}

gb_internal lbProcedure *lb_procedure_with_body(lbModule *m, u32 hash, String const &name) {
	lbProcedure **found = string_map_get(&m->procedures, hash, name);
	if (found == nullptr || *found == nullptr || (*found)->value == nullptr) {
		return nullptr;
	}
	if (LLVMGetFirstBasicBlock((*found)->value) == nullptr) {
		return nullptr;
	}
	return *found;
}

// NOTE(bill): Another body can replace a `weak` or `link_once` procedure at link time.
// What it writes is unknown, the same as for a procedure with no body here.
gb_internal bool lb_may_be_replaced(lbProcedure *p) {
	u64 const replaceable = EntityFlag_CustomLinkage_Weak|EntityFlag_CustomLinkage_LinkOnce;
	return p->entity != nullptr && (p->entity->flags & replaceable) != 0;
}

gb_internal lbProcedure *lb_find_definition(lbGenerator *gen, LLVMValueRef fn) {
	lbModule **m = map_get(&gen->modules_through_ctx, LLVMGetModuleContext(LLVMGetGlobalParent(fn)));
	if (m == nullptr) {
		return nullptr;
	}

	String name = lb_value_name(fn);
	u32    hash = string_hash(name);

	lbProcedure *def = nullptr;
	if (LLVMGetFirstBasicBlock(fn) != nullptr) {
		def = lb_procedure_with_body(*m, hash, name);
		if (def != nullptr && def->value != fn) {
			def = nullptr;
		}
	} else {
		// NOTE(bill): A procedure of another module is declared here under the same name, with its entity.
		lbProcedure **decl = string_map_get(&(*m)->procedures, hash, name);
		if (decl == nullptr || *decl == nullptr || (*decl)->entity == nullptr) {
			return nullptr;
		}
		def = lb_procedure_with_body(lb_module_of_entity(gen, (*decl)->entity), hash, name);
	}
	if (def != nullptr && lb_may_be_replaced(def)) {
		return nullptr;
	}
	return def;
}

gb_internal lbProcedure *lb_definition_of(lbReadOnlyCalls *r, LLVMValueRef fn) {
	if (fn == nullptr || !LLVMIsAFunction(fn)) {
		return nullptr;
	}
	lbProcedure **cached = map_get(&r->definitions, fn);
	if (cached != nullptr) {
		return *cached;
	}
	lbProcedure *def = lb_find_definition(r->gen, fn);
	map_set(&r->definitions, fn, def);
	return def;
}

gb_internal bool lb_cache_query(lbReadOnlyCalls *r, LLVMValueRef fn);

gb_internal bool lb_is_read_only(lbReadOnlyCalls *r, LLVMValueRef fn) {
	if (r->overlay || build_context.fingerprint_mode == Fingerprint_ReuseObjects) {
		return lb_cache_query(r, fn);
	}

	lbProcedure *def = lb_definition_of(r, fn);
	lbWriteScan **scan = def != nullptr ? map_get(&r->scans, def->value) : nullptr;
	bool answer = scan != nullptr && !(*scan)->writes;
	if (build_context.fingerprint_mode == Fingerprint_VerifyObjects && lb_cache_query(r, fn) != answer) {
		gb_printf_err("Read-only call mismatch in '%.*s'\n", LIT(r->caller->file_stem));
		r->gen->retry = true;
	}
	return answer;
}

gb_internal LLVMValueRef lb_call_given(LLVMValueRef temp) {
	for (LLVMUseRef use = LLVMGetFirstUse(temp); use != nullptr; use = LLVMGetNextUse(use)) {
		LLVMValueRef user = LLVMGetUser(use);
		if (LLVMIsACallInst(user) && !lb_is_memory_intrinsic_call(user)) {
			return user;
		}
	}
	return nullptr;
}

// NOTE(bill): What from `first`, up to `last` or the end of its block, may write the memory based at `base`.
// A store into another local cannot, and nor can a copy of memory onto itself, e.g. a bare `return` of named results.
// A call can, unless `r` knows its procedure to be read-only.
gb_internal lbWrites lb_writes_from(lbReadOnlyCalls *r, LLVMValueRef first, LLVMValueRef last, LLVMValueRef base) {
	lbWrites writes = lbWrites_None;
	for (LLVMValueRef i = first; i != last; i = LLVMGetNextInstruction(i)) {
		LLVMValueRef dst = nullptr;
		switch (LLVMGetInstructionOpcode(i)) {
		case LLVMStore:
			dst = LLVMGetOperand(i, 1);
			break;
		case LLVMAtomicRMW:
		case LLVMAtomicCmpXchg:
			writes = lbWrites_Through;
			break;
		case LLVMCall:
			switch (lb_call_writes(i)) {
			case lbCallWrites_Nothing:     break;
			case lbCallWrites_Destination:
				if (LLVMGetOperand(i, 0) != LLVMGetOperand(i, 1)) {
					dst = LLVMGetOperand(i, 0);
				}
				break;
			case lbCallWrites_Callee:
				if (r == nullptr || !lb_is_read_only(r, LLVMGetCalledValue(i))) {
					writes = lbWrites_Through;
				}
				break;
			case lbCallWrites_Anything:
				writes = lbWrites_Through;
				break;
			}
			break;
		}
		if (dst != nullptr) {
			LLVMValueRef dst_base = lb_pointer_base(dst);
			if (dst_base == base) {
				return lbWrites_Direct;
			}
			if (!LLVMIsAAllocaInst(dst_base)) {
				writes = lbWrites_Through;
			}
		}
	}
	return writes;
}

// NOTE(bill): Other arguments are prepared between an argument's copy and its call.
// None of them may write the original.
gb_internal bool lb_nothing_writes_between(lbReadOnlyCalls *r, LLVMValueRef copy, LLVMValueRef call) {
	if (LLVMGetInstructionParent(copy) != LLVMGetInstructionParent(call)) {
		return false;
	}
	return lb_writes_from(r, LLVMGetNextInstruction(copy), call, lb_pointer_base(LLVMGetOperand(copy, 1))) == lbWrites_None;
}

// NOTE(bill): What since `load`, up to where the builder is, may have written the memory it read.
// Expressions write only memory they create themselves: a store into another local cannot write it.
// A copy made for the read goes right after the load, and must come before the read.
// A load in another block is looked at only when every path to the builder's block passes through the load's block.
// Walking back from the builder's block finds the blocks in between, e.g. those of a later operand's `&&`.
// Too many of them, or a path around the load's block, and the address is used as it is.
gb_internal lbWrites lb_writes_since_load(lbProcedure *p, LLVMValueRef load) {
	LLVMValueRef base = lb_pointer_base(LLVMGetOperand(load, 0));
	if ((LLVMIsAGlobalVariable(base) && LLVMIsGlobalConstant(base)) || ptr_set_exists(&p->parameter_storage, base)) {
		return lbWrites_None;
	}

	lbWrites          writes = lb_writes_from(nullptr, LLVMGetNextInstruction(load), nullptr, base);
	LLVMBasicBlockRef from   = LLVMGetInstructionParent(load);
	LLVMBasicBlockRef here   = LLVMGetInsertBlock(p->builder);
	if (from == here) {
		return writes;
	}

	enum {MAX_BLOCKS_BETWEEN = 16};
	LLVMBasicBlockRef between[MAX_BLOCKS_BETWEEN] = {here};
	isize             count = 1;
	for (isize i = 0; i < count; i++) {
		LLVMBasicBlockRef block = between[i];
		writes = gb_max(writes, lb_writes_from(nullptr, LLVMGetFirstInstruction(block), nullptr, base));

		// NOTE(bill): A block's uses are the branches to it.
		// The entry block has none, and so has a block nothing reaches.
		LLVMUseRef use = LLVMGetFirstUse(LLVMBasicBlockAsValue(block));
		if (use == nullptr) {
			return lbWrites_None;
		}
		for (/**/; use != nullptr; use = LLVMGetNextUse(use)) {
			LLVMValueRef branch = LLVMGetUser(use);
			if (!LLVMIsAInstruction(branch)) {
				return lbWrites_None;
			}
			LLVMBasicBlockRef pred = LLVMGetInstructionParent(branch);
			bool seen = pred == from;
			for (isize j = 0; j < count && !seen; j++) {
				seen = between[j] == pred;
			}
			if (seen) {
				continue;
			}
			if (count == MAX_BLOCKS_BETWEEN) {
				return lbWrites_None;
			}
			between[count++] = pred;
		}
	}
	return writes;
}

// NOTE(bill): The address a value was loaded from stands for the value only while nothing has written that memory since.
// A later operand of the same expression may have, e.g. a call among the later arguments.
// The value is then copied right after its load, where it was evaluated.
// Writes through the address do not reach the original, so it is only to be read.
gb_internal lbValue lb_address_of_load_to_read(lbProcedure *p, lbValue value) {
	LLVMValueRef load = value.value;
	lbValue      ptr  = {LLVMGetOperand(load, 0), alloc_type_pointer(value.type)};

	lbWrites writes = lb_writes_since_load(p, load);
	if (writes == lbWrites_None) {
		return ptr;
	}

	LLVMValueRef base  = lb_pointer_base(ptr.value);
	LLVMTypeRef  type  = LLVMTypeOf(load);
	u64          align = gb_max(type_align_of(value.type), lb_alignof(type));
	LLVMValueRef size  = LLVMConstInt(LLVMInt64TypeInContext(p->module->ctx), lb_sizeof(type), false);

	// NOTE(bill): Nothing but a store into a local writes it while its address does not escape.
	// Once the procedure is built, the copy is dropped if so, and what read the copy reads the local.
	// The copy takes the alignment the local is known to have, which those reads may then rely on.
	bool droppable = !build_context.internal_by_reference && writes == lbWrites_Through && LLVMIsAAllocaInst(base);
	if (droppable) {
		u64 known = lb_known_address_alignment(p->module, ptr.value, align);
		droppable = known >= align;
		align     = gb_max(align, known);
	}

	lbPendingCopy c = {};
	c.temp  = llvm_alloca(p, type, align, "");
	c.copy  = LLVMBuildMemCpy(p->builder, c.temp, cast(unsigned)align, ptr.value, lb_try_get_alignment(ptr.value, LLVMGetAlignment(load)), size);
	c.align = cast(unsigned)align;
	lb_move_after(p, c.copy, load);

	if (droppable) {
		c.local = base;
		array_add(&p->pending_copies, c);
	}
	return lbValue{c.temp, ptr.type};
}

enum lbReadOnlyDecision {
	lbReadOnly_RangeSnapshot,
	lbReadOnly_ParameterCopy,
	lbReadOnly_ArgumentCopy,
	lbReadOnly_COUNT,
};

gb_internal void lb_fp_read_only_decision(lbModule *m, LLVMValueRef inst, lbReadOnlyDecision kind, bool result);

gb_internal LLVMValueRef lb_kept_copy_callee(lbKeptCopy const &c) {
	if (c.param) {
		return LLVMGetBasicBlockParent(LLVMGetInstructionParent(c.copy));
	}
	LLVMValueRef call = lb_call_given(c.temp);
	return call != nullptr ? LLVMGetCalledValue(call) : nullptr;
}

gb_internal void lb_cache_analyze_calls(lbReadOnlyCalls *r);

gb_internal void lb_apply_read_only_calls(lbGenerator *gen, lbReadOnlyCalls &r) {
	// NOTE(bill): A range loop may run over its snapshot when every procedure its body calls is read-only.
	for (lbModule *m : gen->active_modules) {
		r.caller = m;
		for (lbSnapshotCalls const &sc : m->snapshot_calls) {
			bool read_only = true;
			for (LLVMValueRef fn : sc.callees) {
				read_only = read_only && lb_is_read_only(&r, fn);
			}
			lb_fp_read_only_decision(m, sc.placeholder, lbReadOnly_RangeSnapshot, read_only);
			LLVMReplaceAllUsesWith(sc.placeholder, LLVMConstInt(LLVMTypeOf(sc.placeholder), read_only, false));
			LLVMInstructionEraseFromParent(sc.placeholder);
		}
		array_free(&m->snapshot_calls);
	}

	// NOTE(bill): The callers' copies left are temporaries for lb_share_copy_slots.
	for (lbModule *m : gen->active_modules) {
		r.caller = m;
		for (lbKeptCopy const &c : m->kept_copies) {
			bool drop = false;
			if (c.param) {
				drop = lb_is_read_only(&r, lb_kept_copy_callee(c));
			} else {
				LLVMValueRef call = lb_call_given(c.temp);
				drop = call != nullptr &&
				       lb_is_read_only(&r, LLVMGetCalledValue(call)) &&
				       lb_nothing_writes_between(&r, c.copy, call);
			}

			lb_fp_read_only_decision(m, c.copy, c.param ? lbReadOnly_ParameterCopy : lbReadOnly_ArgumentCopy, drop);
			if (drop) {
				lb_drop_copy(c.copy, c.temp);
			} else if (!c.param) {
				array_add(&m->call_temps, c.temp);
			}
		}
		array_free(&m->kept_copies);
	}
}

gb_internal void lb_drop_copies_for_read_only_calls(lbGenerator *gen) {
	TEMPORARY_ALLOCATOR_GUARD();
	lbReadOnlyCalls r = {};
	r.gen = gen;
	defer (map_destroy(&r.calls));
	if (build_uses_object_cache()) {
		lb_cache_analyze_calls(&r);
		if (build_context.fingerprint_mode == Fingerprint_ReuseObjects) {
			lb_apply_read_only_calls(gen, r);
			return;
		}
	}

	// NOTE(bill): Only what the kept copies' calls and the range loops' calls reach is scanned.
	// The callees of a procedure that writes need no scan.
	auto work = array_make<lbProcedure *>(temporary_allocator());
	for (lbModule *m : gen->active_modules) {
		for (lbKeptCopy const &c : m->kept_copies) {
			if (lbProcedure *def = lb_definition_of(&r, lb_kept_copy_callee(c))) {
				array_add(&work, def);
			}
		}
		for (lbSnapshotCalls const &sc : m->snapshot_calls) {
			for (LLVMValueRef fn : sc.callees) {
				lbProcedure *def = lb_definition_of(&r, fn);
				if (def != nullptr) {
					array_add(&work, def);
				}
			}
		}
	}

	while (work.count > 0) {
		lbProcedure *p = array_pop(&work);
		if (map_get(&r.scans, p->value) != nullptr) {
			continue;
		}
		lbWriteScan *scan = temporary_alloc_item<lbWriteScan>();
		scan->callees.allocator = temporary_allocator();
		scan->callers.allocator = temporary_allocator();
		lb_scan_writes(p, scan);
		map_set(&r.scans, p->value, scan);
		for (isize i = 0; i < scan->callees.count && !scan->writes; i++) {
			lbProcedure *def = lb_definition_of(&r, scan->callees[i]);
			if (def == nullptr) {
				scan->writes = true;
				break;
			}
			array_add(&work, def);
		}
	}

	// NOTE(bill): A procedure writes when anything it calls writes.
	auto writers = array_make<lbWriteScan *>(temporary_allocator());
	for (auto const &entry : r.scans) {
		lbWriteScan *scan = entry.value;
		if (scan->writes) {
			array_add(&writers, scan);
			continue;
		}
		for (LLVMValueRef callee : scan->callees) {
			lbWriteScan *callee_scan = *map_get(&r.scans, lb_definition_of(&r, callee)->value);
			array_add(&callee_scan->callers, scan);
		}
	}
	while (writers.count != 0) {
		for (lbWriteScan *caller : array_pop(&writers)->callers) {
			if (!caller->writes) {
				caller->writes = true;
				array_add(&writers, caller);
			}
		}
	}

	lb_apply_read_only_calls(gen, r);

	map_destroy(&r.scans);
	map_destroy(&r.definitions);
}

// A by-value argument's temporary, live from its first write to the end of its call
struct lbCopySlotRange {
	LLVMValueRef temp;
	LLVMValueRef call;
	LLVMValueRef fn;
	LLVMTypeRef  type;
	LLVMValueRef first; // its first use
	isize        start; // the position of its first use in the procedure
	isize        end;   // the position of its call
};

gb_internal GB_COMPARE_PROC(lb_copy_slot_range_cmp) {
	lbCopySlotRange const *x = cast(lbCopySlotRange const *)a;
	lbCopySlotRange const *y = cast(lbCopySlotRange const *)b;
	if (x->fn != y->fn) {
		return x->fn < y->fn ? -1 : +1;
	}
	if (x->type != y->type) {
		return x->type < y->type ? -1 : +1;
	}
	return (x->start > y->start) - (x->start < y->start);
}

// NOTE(bill): Whether a use of a temporary only writes into it, e.g. the `memcpy` of a copy.
// A field's address may be taken to write to the field.
gb_internal bool lb_only_writes_into(LLVMValueRef user, LLVMValueRef temp) {
	switch (LLVMGetInstructionOpcode(user)) {
	case LLVMStore:
		return LLVMGetOperand(user, 0) != temp;
	case LLVMCall:
		return lb_call_writes(user) == lbCallWrites_Destination && LLVMGetOperand(user, 0) == temp;
	case LLVMGetElementPtr:
		for (LLVMUseRef use = LLVMGetFirstUse(user); use != nullptr; use = LLVMGetNextUse(use)) {
			if (!lb_only_writes_into(LLVMGetUser(use), user)) {
				return false;
			}
		}
		return true;
	}
	return false;
}

gb_internal bool lb_is_lifetime_marker(LLVMValueRef user) {
	return LLVMIsACallInst(user) && string_starts_with(lb_called_function_name(user), str_lit("llvm.lifetime."));
}

// NOTE(bill): A temporary can share a slot when nothing but its call reads it.
// Everything else must only write into it, in the same block as the call.
// The writes come before the call: the temporary is made for that call.
// Lifetime markers are not uses: the inliner adds them, and placing the temporary erases them.
gb_internal bool lb_copy_slot_range_of(LLVMValueRef temp, lbCopySlotRange *r) {
	LLVMValueRef      call  = nullptr;
	LLVMBasicBlockRef block = nullptr;
	for (LLVMUseRef use = LLVMGetFirstUse(temp); use != nullptr; use = LLVMGetNextUse(use)) {
		LLVMValueRef user = LLVMGetUser(use);
		if (lb_is_lifetime_marker(user)) {
			continue;
		}
		if (block != nullptr && LLVMGetInstructionParent(user) != block) {
			return false;
		}
		block = LLVMGetInstructionParent(user);
		if (lb_only_writes_into(user, temp)) {
			continue;
		}
		if (call != nullptr || !LLVMIsACallInst(user) || lb_is_memory_intrinsic_call(user)) {
			return false;
		}
		call = user;
	}
	if (call == nullptr) {
		return false;
	}
	r->temp = temp;
	r->call = call;
	r->fn   = LLVMGetBasicBlockParent(block);
	r->type = LLVMGetAllocatedType(temp);
	return true;
}

gb_internal void lb_erase_lifetime_markers(LLVMValueRef temp) {
	LLVMUseRef use = LLVMGetFirstUse(temp);
	while (use != nullptr) {
		LLVMValueRef user = LLVMGetUser(use);
		use = LLVMGetNextUse(use);
		if (lb_is_lifetime_marker(user)) {
			LLVMInstructionEraseFromParent(user);
		}
	}
}

// NOTE(bill): A range starts at its temporary's first use, which is a write or its call.
// A field's address comes before the writes through it.
// Only the blocks with calls are walked.
// No range lies in any other block, and skipping them keeps the order.
gb_internal void lb_copy_slot_positions(lbCopySlotRange *ranges, isize count) {
	PtrMap<LLVMValueRef, isize> pos    = {};
	PtrSet<LLVMBasicBlockRef>   blocks = {};
	for (isize i = 0; i < count; i++) {
		ptr_set_add(&blocks, LLVMGetInstructionParent(ranges[i].call));
		for (LLVMUseRef use = LLVMGetFirstUse(ranges[i].temp); use != nullptr; use = LLVMGetNextUse(use)) {
			map_set(&pos, LLVMGetUser(use), cast(isize)0);
		}
	}
	isize n = 0;
	for (LLVMBasicBlockRef b = LLVMGetFirstBasicBlock(ranges[0].fn); b != nullptr; b = LLVMGetNextBasicBlock(b)) {
		if (!ptr_set_exists(&blocks, b)) {
			continue;
		}
		for (LLVMValueRef i = LLVMGetFirstInstruction(b); i != nullptr; i = LLVMGetNextInstruction(i)) {
			n += 1;
			if (isize *found = map_get(&pos, i)) {
				*found = n;
			}
		}
	}
	for (isize i = 0; i < count; i++) {
		lbCopySlotRange &r = ranges[i];
		r.end   = *map_get(&pos, r.call);
		r.start = r.end;
		r.first = r.call;
		for (LLVMUseRef use = LLVMGetFirstUse(r.temp); use != nullptr; use = LLVMGetNextUse(use)) {
			isize at = *map_get(&pos, LLVMGetUser(use));
			if (at < r.start) {
				r.start = at;
				r.first = LLVMGetUser(use);
			}
		}
	}
	ptr_set_destroy(&blocks);
	map_destroy(&pos);
}

// NOTE(bill): A temporary over this size gets a slot only from its first write until its call returns.
// A slot in the frame stays through the procedure's other calls, and recursion stacks one in each frame.
// It is placed after the optimization passes.
// They drop a copy into a slot in the frame once they inline its call, but not one into a call-scoped slot.
enum { LB_FRAME_SLOT_MAX_SIZE = 4096 };

// The large temporaries of one call
struct lbCallScope {
	LLVMValueRef      call;
	LLVMValueRef      first; // the first use of any of them
	isize             start;
	isize             end;
	lbCopySlotRange **ranges;
	isize             count;
};

gb_internal GB_COMPARE_PROC(lb_copy_slot_range_end_cmp) {
	lbCopySlotRange const *x = *cast(lbCopySlotRange *const *)a;
	lbCopySlotRange const *y = *cast(lbCopySlotRange *const *)b;
	if (x->end != y->end) {
		return x->end < y->end ? -1 : +1;
	}
	return (x->start > y->start) - (x->start < y->start);
}

gb_internal GB_COMPARE_PROC(lb_call_scope_cmp) {
	lbCallScope const *x = cast(lbCallScope const *)a;
	lbCallScope const *y = cast(lbCallScope const *)b;
	return (x->start > y->start) - (x->start < y->start);
}

// NOTE(bill): Whether these are overloaded on their pointer type differs between LLVM versions.
gb_internal LLVMValueRef lb_build_stack_intrinsic(LLVMBuilderRef b, LLVMModuleRef mod, char const *name, LLVMValueRef *args, unsigned arg_count) {
	LLVMContextRef ctx   = LLVMGetModuleContext(mod);
	unsigned       id    = LLVMLookupIntrinsicID(name, gb_strlen(name));
	LLVMTypeRef    ptr   = LLVMPointerTypeInContext(ctx, 0);
	unsigned       count = LLVMIntrinsicIsOverloaded(id) ? 1 : 0;
	LLVMValueRef   fn    = LLVMGetIntrinsicDeclaration(mod, id, &ptr, count);
	LLVMTypeRef    type  = LLVMIntrinsicGetType(ctx, id, &ptr, count);
	return LLVMBuildCall2(b, type, fn, args, arg_count, "");
}

gb_internal void lb_scope_call_slots(LLVMBuilderRef b, lbCallScope const &s) {
	LLVMValueRef      fn     = LLVMGetBasicBlockParent(LLVMGetInstructionParent(s.call));
	LLVMModuleRef     mod    = LLVMGetGlobalParent(fn);
	LLVMTargetDataRef layout = LLVMGetModuleDataLayout(mod);
	LLVMContextRef    ctx    = LLVMGetModuleContext(mod);
	LLVMTypeRef       word   = LLVMIntPtrTypeInContext(ctx, layout);

	LLVMSetCurrentDebugLocation2(b, LLVMInstructionGetDebugLoc(s.call));
	LLVMPositionBuilderBefore(b, s.first);
	LLVMValueRef sp = lb_build_stack_intrinsic(b, mod, "llvm.stacksave", nullptr, 0);

	// NOTE(bill): A constant-size `alloca` in the entry block is part of the frame, wherever it is in the block.
	// Code generation may merge a call's block into the entry block.
	// The top bit of the saved stack pointer keeps the size from being a constant, and adds at most one byte.
	LLVMValueRef shift = LLVMConstInt(word, LLVMGetIntTypeWidth(word)-1, false);
	LLVMValueRef top   = LLVMBuildLShr(b, LLVMBuildPtrToInt(b, sp, word, ""), shift, "");
	for (isize i = 0; i < s.count; i++) {
		lbCopySlotRange *r    = s.ranges[i];
		LLVMValueRef     size = LLVMBuildAdd(b, LLVMConstInt(word, LLVMABISizeOfType(layout, r->type), false), top, "");
		LLVMValueRef     slot = LLVMBuildArrayAlloca(b, LLVMInt8TypeInContext(ctx), size, "");

		LLVMSetAlignment(slot, LLVMGetAlignment(r->temp));
		LLVMReplaceAllUsesWith(r->temp, slot);
		LLVMInstructionEraseFromParent(r->temp);
		r->temp = nullptr;
	}
	LLVMPositionBuilderBefore(b, LLVMGetNextInstruction(s.call));
	lb_build_stack_intrinsic(b, mod, "llvm.stackrestore", &sp, 1);
	if (!is_arch_wasm()) {
		return;
	}

	// NOTE(bill): On wasm, a restore sets only the procedure's own copy of the stack pointer.
	// A callee starts from the `__stack_pointer` global, which LLVM writes after a call or a dynamic `alloca`.
	// This `alloca` is empty unless the top bit is set.
	// Restoring to it when it is empty keeps it from being removed.
	LLVMValueRef sync  = LLVMBuildArrayAlloca(b, LLVMInt8TypeInContext(ctx), top, "");
	LLVMValueRef empty = LLVMBuildICmp(b, LLVMIntEQ, top, LLVMConstNull(word), "");
	LLVMValueRef back  = LLVMBuildSelect(b, empty, sync, sp, "");
	lb_build_stack_intrinsic(b, mod, "llvm.stackrestore", &back, 1);
}

// NOTE(bill): The stack pointer is saved before the first write into a call's large temporaries and restored after the call.
// The saved ranges must nest, as calls nested in arguments do.
// A call whose range would cross another's keeps its temporaries in the frame.
// A tail call keeps them too: nothing may come between it and its `ret`.
gb_internal void lb_scope_large_copy_slots(lbCopySlotRange *ranges, isize count) {
	LLVMTargetDataRef        layout = LLVMGetModuleDataLayout(LLVMGetGlobalParent(ranges[0].fn));
	Array<lbCopySlotRange *> large  = {};

	array_init(&large, heap_allocator());
	for (isize i = 0; i < count; i++) {
		if (LLVMABISizeOfType(layout, ranges[i].type) > LB_FRAME_SLOT_MAX_SIZE && !LLVMIsTailCall(ranges[i].call)) {
			array_add(&large, &ranges[i]);
		}
	}
	if (large.count == 0) {
		array_free(&large);
		return;
	}

	// NOTE(bill): A call's temporaries share its end, and the first of them starts first.
	array_sort(large, lb_copy_slot_range_end_cmp);
	Array<lbCallScope> scopes = {};
	array_init(&scopes, heap_allocator());
	for (isize i = 0; i < large.count; /**/) {
		isize j = i+1;
		while (j < large.count && large[j]->call == large[i]->call) {
			j += 1;
		}
		lbCopySlotRange *r = large[i];
		array_add(&scopes, lbCallScope{r->call, r->first, r->start, r->end, large.data+i, j-i});
		i = j;
	}
	array_sort(scopes, lb_call_scope_cmp);

	LLVMBuilderRef b    = LLVMCreateBuilderInContext(LLVMGetTypeContext(LLVMTypeOf(ranges[0].fn)));
	Array<isize>   ends = {}; // of the scopes the next one lies within
	array_init(&ends, heap_allocator());
	for (lbCallScope const &s : scopes) {
		while (ends.count > 0 && ends[ends.count-1] < s.start) {
			array_pop(&ends);
		}
		if (ends.count > 0 && ends[ends.count-1] < s.end) {
			continue;
		}
		array_add(&ends, s.end);
		lb_scope_call_slots(b, s);
	}
	LLVMDisposeBuilder(b);

	array_free(&ends);
	array_free(&scopes);
	array_free(&large);
}

// NOTE(bill): Each by-value argument's temporary is made in a slot of its own.
// Passing a large value at several calls would take a slot for each call and could overflow the stack.
// Temporaries of the same type share a slot when their ranges do not overlap.
// A range lies within one block, and ranges in different blocks never overlap.
gb_internal void lb_place_copy_slots(Array<lbCopySlotRange> ranges) {
	struct lbCopySlot {
		LLVMValueRef temp;
		isize        end; // where its latest range ends
	};

	Array<lbCopySlot> slots = {};
	array_init(&slots, heap_allocator());

	// NOTE(bill): The first sort only groups the ranges by procedure and type.
	// The positions are known once a procedure is walked, and the second sort orders by them.
	array_sort(ranges, lb_copy_slot_range_cmp);
	for (isize i = 0; i < ranges.count; /**/) {
		isize j = i+1;
		while (j < ranges.count && ranges[j].fn == ranges[i].fn) {
			j += 1;
		}
		lb_copy_slot_positions(ranges.data+i, j-i);
		gb_sort_array(ranges.data+i, j-i, lb_copy_slot_range_cmp);
		lb_scope_large_copy_slots(ranges.data+i, j-i);

		for (isize k = i; k < j; k++) {
			lbCopySlotRange const &r = ranges[k];
			if (k == i || r.type != ranges[k-1].type) {
				array_clear(&slots);
			}
			if (r.temp == nullptr) {
				continue;
			}

			lbCopySlot *slot = nullptr;
			for (lbCopySlot &s : slots) {
				if (s.end < r.start) {
					slot = &s;
					break;
				}
			}
			if (slot == nullptr) {
				array_add(&slots, lbCopySlot{r.temp, r.end});
				continue;
			}

			LLVMSetAlignment(slot->temp, gb_max(LLVMGetAlignment(slot->temp), LLVMGetAlignment(r.temp)));
			LLVMReplaceAllUsesWith(r.temp, slot->temp);
			LLVMInstructionEraseFromParent(r.temp);
			slot->end = r.end;
		}
		i = j;
	}

	array_free(&slots);
}

// NOTE(bill): A temporary over LB_FRAME_SLOT_MAX_SIZE is marked and left for lb_place_large_call_temps.
gb_internal void lb_share_copy_slots(lbGenerator *gen) {
	Array<lbCopySlotRange> ranges = {};
	array_init(&ranges, heap_allocator());
	for (lbModule *m : gen->active_modules) {
		LLVMTargetDataRef layout = LLVMGetModuleDataLayout(m->mod);
		LLVMValueRef      mark   = LLVMMetadataAsValue(m->ctx, LLVMMDNodeInContext2(m->ctx, nullptr, 0));
		unsigned          kind   = lb_metadata_kind(m, ODIN_METADATA_CALL_TEMP);

		for (LLVMValueRef temp : m->call_temps) {
			lbCopySlotRange r = {};
			if (!lb_copy_slot_range_of(temp, &r)) {
				continue;
			}
			if (LLVMABISizeOfType(layout, r.type) <= LB_FRAME_SLOT_MAX_SIZE) {
				array_add(&ranges, r);
				continue;
			}
			LLVMSetMetadata(temp, kind, mark);
			m->large_call_temps = true;
		}
		array_free(&m->call_temps);
	}
	lb_place_copy_slots(ranges);
	array_free(&ranges);
}

// NOTE(bill): Runs once the optimization passes are done.
// A temporary is found by its mark.
// Inlining copies the mark with the temporary into the procedure it inlines into.
gb_internal void lb_place_large_call_temps(lbModule *m) {
	if (!m->large_call_temps) {
		return;
	}

	unsigned               kind   = lb_metadata_kind(m, ODIN_METADATA_CALL_TEMP);
	Array<lbCopySlotRange> ranges = {};

	array_init(&ranges, heap_allocator());
	for (LLVMValueRef fn = LLVMGetFirstFunction(m->mod); fn != nullptr; fn = LLVMGetNextFunction(fn)) {
		LLVMBasicBlockRef entry = LLVMGetFirstBasicBlock(fn);
		if (entry == nullptr) {
			continue;
		}
		for (LLVMValueRef i = LLVMGetFirstInstruction(entry); i != nullptr; i = LLVMGetNextInstruction(i)) {
			lbCopySlotRange r = {};
			if (!LLVMIsAAllocaInst(i) || LLVMGetMetadata(i, kind) == nullptr || !lb_copy_slot_range_of(i, &r)) {
				continue;
			}
			lb_erase_lifetime_markers(i);
			array_add(&ranges, r);
		}
	}
	lb_place_copy_slots(ranges);
	array_free(&ranges);
}

gb_internal void lb_end_procedure_body(lbProcedure *p) {
	lb_set_debug_position_to_procedure_begin(p);

	LLVMValueRef instr = nullptr;

	// Make sure there is a "ret void" at the end of a procedure with no return type
	if (p->type->Proc.result_count == 0) {
		instr = LLVMGetLastInstruction(p->curr_block->block);
		if (!lb_is_instr_terminating(instr)) {
			lb_emit_defer_stmts(p, lbDeferExit_Return, nullptr, p->body);
			lb_set_debug_position_to_procedure_end(p);
			LLVMBuildRetVoid(p->builder);
		}
	}

	LLVMBasicBlockRef first_block = LLVMGetFirstBasicBlock(p->value);
	LLVMBasicBlockRef block = nullptr;

	// Make sure every block terminates, and if not, make it unreachable
	for (block = first_block; block != nullptr; block = LLVMGetNextBasicBlock(block)) {
		instr = LLVMGetLastInstruction(block);
		if (instr == nullptr || !lb_is_instr_terminating(instr)) {
			LLVMPositionBuilderAtEnd(p->builder, block);
			LLVMBuildUnreachable(p->builder);
		}
	}

	if (!build_context.internal_by_reference) {
		lb_drop_unneeded_copies(p);
	}
	ptr_set_destroy(&p->parameter_storage);
	if (p->call_temps.count != 0) {
		mutex_lock(&p->module->kept_copies_mutex);
		array_add_elems(&p->module->call_temps, p->call_temps.data, p->call_temps.count);
		mutex_unlock(&p->module->kept_copies_mutex);
		array_free(&p->call_temps);
	}

	LLVMInstructionEraseFromParent(p->decls_end);
	p->decls_end = nullptr;

	p->curr_block = nullptr;
	p->state_flags = 0;

	LLVMDisposeBuilder(p->builder);
}

gb_internal void lb_build_nested_proc(lbProcedure *p, AstProcLit *pd, Entity *e) {
	GB_ASSERT(pd->body != nullptr);
	lbModule *m = p->module;

	if (e->min_dep_count.load(std::memory_order_relaxed) == 0 || map_get(&m->values, e) != nullptr) {
		// Loop unrolling can revisit the same declaration within one module.
		return;
	}

	// A copy of the enclosing literal in another module only needs a declaration.
	if (USE_SEPARATE_MODULES && (e->flags & EntityFlag_PolyConstArg) != 0 && lb_module_of_entity(m->gen, e) != m) {
		return;
	}

	// NOTE(bil): Nested procedures are named by `lb_get_entity_name` from its enclosing declarations
	lbProcedure *nested_proc = lb_create_procedure(p->module, e);
	if (nested_proc == nullptr) {
		// This is an unspecialized polymorphic procedure, skip codegen
		return;
	}

	lbValue value = {};
	value.value = nested_proc->value;
	value.type = nested_proc->type;

	lb_add_entity(m, e, value);
	array_add(&p->children, nested_proc);
	mpsc_enqueue(&m->procedures_to_generate, nested_proc);
}



gb_internal Array<lbValue> lb_value_to_array(lbProcedure *p, gbAllocator const &allocator, lbValue value) {
	Array<lbValue> array = {};
	Type *t = base_type(value.type);
	if (t == nullptr) {
		// Do nothing
	} else if (is_type_tuple(t)) {
		array = array_make<lbValue>(allocator, 0, t->Tuple.variables.count);
		lb_append_tuple_values(p, &array, value);
	} else {
		array = array_make<lbValue>(allocator, 1);
		array[0] = value;
	}
	return array;
}



// A `cast_type` is normally applied by reinterpreting the value's bits from offset zero. When the
// ABI flattened an aggregate and dropped padding, the dense type it produced puts the survivors at
// different offsets than they really have, and these two read and write them where they actually
// live. See `lbArgType::coerce_offsets`.
gb_internal LLVMValueRef lb_coerce_fields_load(lbProcedure *p, lbValue x, lbArgType const *arg) {
	LLVMContextRef ctx = p->module->ctx;
	LLVMTypeRef i8   = LLVMInt8TypeInContext(ctx);
	LLVMTypeRef i64t = LLVMInt64TypeInContext(ctx);

	lbValue base = lb_address_from_load_or_generate_local(p, x);

	if (LLVMGetTypeKind(arg->cast_type) != LLVMStructTypeKind) {
		GB_ASSERT(arg->coerce_offsets.count == 1);
		LLVMValueRef index = LLVMConstInt(i64t, cast(unsigned long long)arg->coerce_offsets[0], false);
		LLVMValueRef ptr   = LLVMBuildInBoundsGEP2(p->builder, i8, base.value, &index, 1, "");
		return LLVMBuildLoad2(p->builder, arg->cast_type, ptr, "");
	}

	unsigned count = LLVMCountStructElementTypes(arg->cast_type);
	GB_ASSERT(cast(isize)count == arg->coerce_offsets.count);
	LLVMValueRef result = LLVMGetUndef(arg->cast_type);
	for (unsigned i = 0; i < count; i += 1) {
		LLVMTypeRef elem_type = LLVMStructGetTypeAtIndex(arg->cast_type, i);
		LLVMValueRef index = LLVMConstInt(i64t, cast(unsigned long long)arg->coerce_offsets[i], false);
		LLVMValueRef ptr   = LLVMBuildInBoundsGEP2(p->builder, i8, base.value, &index, 1, "");
		LLVMValueRef elem  = LLVMBuildLoad2(p->builder, elem_type, ptr, "");
		result = LLVMBuildInsertValue(p->builder, result, elem, i, "");
	}
	return result;
}

// The reverse: scatter a coerced value back into a full-sized object of the original type.
gb_internal LLVMValueRef lb_coerce_fields_store(lbProcedure *p, LLVMValueRef coerced, Type *original_type, lbArgType const *arg) {
	LLVMContextRef ctx = p->module->ctx;
	LLVMTypeRef i8   = LLVMInt8TypeInContext(ctx);
	LLVMTypeRef i64t = LLVMInt64TypeInContext(ctx);

	lbAddr slot = lb_add_local_generated(p, original_type, true);

	unsigned count = 1;
	bool is_struct = LLVMGetTypeKind(arg->cast_type) == LLVMStructTypeKind;
	if (is_struct) {
		count = LLVMCountStructElementTypes(arg->cast_type);
	}
	GB_ASSERT(cast(isize)count == arg->coerce_offsets.count);
	for (unsigned i = 0; i < count; i += 1) {
		LLVMValueRef elem  = is_struct ? LLVMBuildExtractValue(p->builder, coerced, i, "") : coerced;
		LLVMValueRef index = LLVMConstInt(i64t, cast(unsigned long long)arg->coerce_offsets[i], false);
		LLVMValueRef ptr   = LLVMBuildInBoundsGEP2(p->builder, i8, slot.addr.value, &index, 1, "");
		LLVMBuildStore(p->builder, elem, ptr);
	}
	return lb_addr_load(p, slot).value;
}

// `value` as `type`, which has the same scalar leaves in the same order, converted one leaf at a time.
// This converts to and from a `flattened` cast type (see `lbArgType::flattened`).
gb_internal LLVMValueRef lb_rebuild_from_leaves(lbProcedure *p, LLVMValueRef value, LLVMTypeRef type) {
	auto leaves = array_make<LLVMValueRef>(heap_allocator(), 0, 8);
	defer (array_free(&leaves));
	lb_value_leaves(p->builder, value, &leaves);

	isize index = 0;
	LLVMValueRef rebuilt = lb_build_aggregate_from_leaves(p->builder, type, leaves.data, &index);
	GB_ASSERT(index == leaves.count);
	return rebuilt;
}

// `value`, a vector, as the struct `type` of its equal pieces in order (see `lbArgType::split_vector`)
gb_internal LLVMValueRef lb_split_vector(lbProcedure *p, LLVMValueRef value, LLVMTypeRef type) {
	LLVMTypeRef  i32t   = LLVMInt32TypeInContext(p->module->ctx);
	LLVMValueRef poison = LLVMGetPoison(LLVMTypeOf(value));
	unsigned     count  = LLVMCountStructElementTypes(type);
	unsigned     lanes  = LLVMGetVectorSize(LLVMStructGetTypeAtIndex(type, 0));

	LLVMValueRef mask[64] = {};
	GB_ASSERT(lanes <= gb_count_of(mask));

	LLVMValueRef res = LLVMGetUndef(type);
	for (unsigned i = 0; i < count; i++) {
		for (unsigned k = 0; k < lanes; k++) {
			mask[k] = LLVMConstInt(i32t, i*lanes + k, false);
		}
		LLVMValueRef piece = LLVMBuildShuffleVector(p->builder, value, poison, LLVMConstVector(mask, lanes), "");
		res = LLVMBuildInsertValue(p->builder, res, piece, i, "");
	}
	return res;
}

// The reverse: the vector `type` from `value`, the struct of its pieces.
// Each round joins neighbouring pieces into ones twice as wide.
gb_internal LLVMValueRef lb_join_vector(lbProcedure *p, LLVMValueRef value, LLVMTypeRef type) {
	LLVMTypeRef i32t  = LLVMInt32TypeInContext(p->module->ctx);
	unsigned    count = LLVMCountStructElementTypes(LLVMTypeOf(value));

	LLVMValueRef pieces[32] = {};
	GB_ASSERT(count <= gb_count_of(pieces));
	for (unsigned i = 0; i < count; i++) {
		pieces[i] = LLVMBuildExtractValue(p->builder, value, i, "");
	}

	LLVMValueRef mask[64] = {};
	GB_ASSERT(LLVMGetVectorSize(type) <= gb_count_of(mask));
	for (unsigned k = 0; k < LLVMGetVectorSize(type); k++) {
		mask[k] = LLVMConstInt(i32t, k, false);
	}
	for (/**/; count > 1; count /= 2) {
		unsigned lanes = 2*LLVMGetVectorSize(LLVMTypeOf(pieces[0]));
		for (unsigned i = 0; i < count/2; i++) {
			pieces[i] = LLVMBuildShuffleVector(p->builder, pieces[2*i], pieces[2*i + 1], LLVMConstVector(mask, lanes), "");
		}
	}
	return pieces[0];
}

gb_internal bool lb_import_inline_bodies(void) {
	return build_context.optimization_level >= OptimizationLevel_Size &&
	       build_context.fingerprint_mode   != Fingerprint_Disabled   &&
	       build_context.lto_kind           == LTO_None               &&
	       !build_context.internal_no_inline;
}

// Ordered by eligibility. A rejected import depends on this category.
enum lbInlineImport {
	lbInlineImport_None,
	lbInlineImport_Forced,
	lbInlineImport_OneCall,
	lbInlineImport_TwoCalls,
	lbInlineImport_Helper,
};

gb_internal lbInlineImport lb_inline_import_kind(Entity *e) {
	DeclFingerprint *fp = e->decl_info->fingerprint;
	u64 const excluded = EntityFlag_CustomLinkage_Internal |
	                     EntityFlag_CustomLinkage_Strong   |
	                     EntityFlag_CustomLinkage_Weak     |
	                     EntityFlag_CustomLinkage_LinkOnce;

	auto const &proc = e->Procedure;

	if (fp != nullptr                                                                          &&
	    (fp->flags & DeclFingerprint_Sealed) != 0                                              &&
	    (fp->flags & (DeclFingerprint_InternalLinkage | DeclFingerprint_LocalDefinition)) == 0 &&
	    (e->flags & excluded) == 0                                                             &&
	    (e->scope->flags & ScopeFlag_File) != 0                                                &&
	    !proc.is_export                                                                        &&
	    !proc.is_foreign                                                                       &&
	    !proc.is_objc_impl_or_import                                                           &&
	    !proc.is_memcpy_like                                                                   &&
	    proc.optimization_mode != ProcedureOptimizationMode_None                               &&
	    proc.link_section.len == 0) {
		if ((e->flags & EntityFlag_Cold) == 0) {
			if (fp->procedure_weight <= 128) {
				return lbInlineImport_Helper;
			}
			if (!proc.generated_from_polymorphic && fp->procedure_weight <= 768) {
				return fp->procedure_weight <= 320 ? lbInlineImport_TwoCalls : lbInlineImport_OneCall;
			}
		}
		return lbInlineImport_Forced;
	}
	return lbInlineImport_None;
}

gb_internal u64 lb_rejected_import_key(Entity *e, lbInlineImport kind) {
	Fingerprint h = {e->interface_fingerprint.load(std::memory_order_relaxed)};
	fp_add(&h, str_lit("no import"));
	fp_add(&h, kind);
	return h.hash;
}

gb_internal void lb_import_body(lbProcedure *callee) {
	lbModule *m = callee->module;
	Entity *e = callee->entity;
	AstProcLit *lit = &e->decl_info->proc_lit->ProcLit;
	if (m->overlay_source == nullptr) {
		lb_cache_input(m, e->decl_info->fingerprint->locations);
		callee->flags |= lbProcedureFlag_Imported;
		LLVMSetLinkage(callee->value, LLVMAvailableExternallyLinkage);
		if (build_context.optimization_level == OptimizationLevel_Size && lit->inlining == ProcInlining_none) {
			lb_add_attribute_to_proc(m, callee->value, "inlinehint");
		}
	}

	callee->body = lit->body;
	lb_set_procedure_body_attributes(callee);
	mpsc_enqueue(&m->procedures_to_generate, callee);
}

gb_internal void lb_inline_callee(lbProcedure *p, LLVMValueRef fn, ProcInlining inlining) {
	lbModule *m = p->module;
	Entity **found = map_get(&m->procedure_values, fn);
	if (found == nullptr) {
		return;
	}

	Entity *e = *found;
	if (e->Procedure.is_foreign) {
		return;
	}
	AstProcLit *lit = &e->decl_info->proc_lit->ProcLit;
	lbInlineImport required = lbInlineImport_Forced;
	if (inlining != ProcInlining_inline && lit->inlining != ProcInlining_inline) {
		if (m->overlay_source != nullptr) {
			return;
		}
		if ((p->flags & lbProcedureFlag_Imported) != 0) {
			required = lbInlineImport_Helper;
		} else {
			lbTargetList *t = p->target_list;
			while (t != nullptr && t->continue_ == nullptr) {
				t = t->prev;
			}
			if (t == nullptr) {
				return;
			}
			required = lbInlineImport_OneCall;
		}
	}

	lbModule *owner = lb_module_of_entity(m->gen, e);
	if (owner == m || (m->overlay_source != nullptr && owner != m->overlay_source)) {
		return;
	}

	if (m->overlay_source == nullptr) {
		if (inlining == ProcInlining_no_inline || lit->inlining == ProcInlining_no_inline) {
			return;
		}
		// Record rejections even if another call already imported the body.
		lbInlineImport kind = lb_inline_import_kind(e);
		if (kind < required) {
			lb_cache_input(m, lb_rejected_import_key(e, kind));
			return;
		}
	}

	auto *callee = string_map_must_get(&m->procedures, lb_get_entity_name(owner, e));
	if (callee->body != nullptr) {
		return;
	}
	if (required == lbInlineImport_OneCall) {
		if ((callee->flags & lbProcedureFlag_LoopCandidate) == 0) {
			callee->flags |= lbProcedureFlag_LoopCandidate;
			array_add(&m->loop_imports, callee);
		}
		return;
	}
	lb_import_body(callee);
}

// A loop makes a body eligible, but LLVM can inline it at every call in the
// module. Count direct calls before generating any of the optional bodies.
gb_internal void lb_import_loop_bodies(lbModule *m) {
	for (lbProcedure *callee : m->loop_imports) {
		if (callee->body != nullptr) {
			continue; // Already imported by a forced call or as a helper
		}
		Entity *e = callee->entity;
		lbInlineImport kind = lb_inline_import_kind(e);
		if (kind != lbInlineImport_Helper) {
			int limit = kind == lbInlineImport_OneCall ? 1 : 2;
			int calls = 0;
			for (LLVMUseRef use = LLVMGetFirstUse(callee->value); use != nullptr && calls <= limit; use = LLVMGetNextUse(use)) {
				// Only count the callee operand. The function can also be an argument.
				LLVMValueRef user = LLVMGetUser(use);
				if (LLVMIsACallInst(user) && LLVMGetOperandUse(user, cast(unsigned)LLVMGetNumOperands(user)-1) == use) {
					calls++;
				}
			}
			if (calls > limit) {
				lb_cache_input(m, lb_rejected_import_key(e, kind));
				continue;
			}
		}
		lb_import_body(callee);
	}
	array_clear(&m->loop_imports);
}

gb_internal lbValue lb_emit_call_internal(lbProcedure *p, lbValue value, lbValue return_ptr, Array<lbValue> const &processed_args, Type *abi_rt, lbAddr context_ptr, ProcInlining inlining, ProcTailing tailing) {
	GB_ASSERT(p->module->ctx == LLVMGetTypeContext(LLVMTypeOf(value.value)));

	unsigned arg_count = cast(unsigned)processed_args.count;
	if (return_ptr.value != nullptr) {
		arg_count += 1;
	}
	if (context_ptr.addr.value != nullptr) {
		arg_count += 1;
	}

	LLVMValueRef *args = gb_alloc_array(permanent_allocator(), LLVMValueRef, arg_count);
	isize arg_index = 0;
	if (return_ptr.value != nullptr) {
		args[arg_index++] = return_ptr.value;
	}

	for_array(i, processed_args) {
		lbValue arg = processed_args[i];
		if (is_type_proc(arg.type)) {
			arg.value = LLVMBuildPointerCast(p->builder, arg.value, lb_type(p->module, arg.type), "");
		}
		args[arg_index++] = arg.value;
	}

	if (context_ptr.addr.value != nullptr) {
		LLVMValueRef cp = context_ptr.addr.value;
		cp = LLVMBuildPointerCast(p->builder, cp, lb_type(p->module, t_rawptr), "");
		args[arg_index++] = cp;
	}

	GB_ASSERT(arg_index == arg_count);

	{
		Type *proc_type = base_type(value.type);
		GB_ASSERT(proc_type->kind == Type_Proc);

		LLVMTypeRef fnp = lb_type_internal_for_procedures_raw(p->module, proc_type);
		LLVMTypeRef ftp = LLVMPointerType(fnp, 0);
		LLVMValueRef fn = value.value;
		if (!lb_is_type_kind(LLVMTypeOf(value.value), LLVMFunctionTypeKind)) {
			fn = LLVMBuildPointerCast(p->builder, fn, ftp, "");
		}
		GB_ASSERT_MSG(lb_is_type_kind(fnp, LLVMFunctionTypeKind), "%s", LLVMPrintTypeToString(fnp));

		lbFunctionType *ft = map_must_get(&p->module->function_type_map, base_type(value.type));

		unsigned return_ptr_index = 0;
		if (return_ptr.value != nullptr) {
			return_ptr_index = lb_function_type_return_ptr_index(ft);
			if (return_ptr_index != 0) {
				// NOTE(bill): the hidden return pointer comes after the first argument, see `lb_com_method_return`
				GB_ASSERT(return_ptr_index == 1 && processed_args.count > 0);
				gb_swap(LLVMValueRef, args[0], args[1]);
			}
		}

		{
			unsigned param_count = LLVMCountParamTypes(fnp);
			GB_ASSERT(arg_count >= param_count);

			LLVMTypeRef *param_types = gb_alloc_array(temporary_allocator(), LLVMTypeRef, param_count);
			LLVMGetParamTypes(fnp, param_types);


			for (unsigned i = 0; i < param_count; i++) {
				LLVMTypeRef param_type = param_types[i];
				LLVMTypeRef arg_type = LLVMTypeOf(args[i]);
				if (arg_type != param_type) {
					LLVMTypeKind arg_kind = LLVMGetTypeKind(arg_type);
					LLVMTypeKind param_kind = LLVMGetTypeKind(param_type);
					if (arg_kind == param_kind) {
						if (arg_kind == LLVMPointerTypeKind) {
							// NOTE(bill): LLVM's newer `ptr` only type system seems to fail at times
							// I don't know why...
							args[i] = LLVMBuildPointerCast(p->builder, args[i], param_type, "");
							arg_type = param_type;
							continue;
						}
					}
				}

				GB_ASSERT_MSG(
					arg_type == param_type,
					"Parameter types do not match: %s != %s, argument: %s\n\t%s",
					LLVMPrintTypeToString(arg_type),
					LLVMPrintTypeToString(param_type),
					LLVMPrintValueToString(args[i]),
					LLVMPrintTypeToString(fnp)
				);
			}
		}

		if (p->module->overlay_source != nullptr || lb_import_inline_bodies()) {
			lb_inline_callee(p, fn, inlining);
		}
		LLVMValueRef ret = LLVMBuildCall2(p->builder, fnp, fn, args, arg_count, "");

		LLVMSetInstructionCallConv(ret, lb_calling_convention_kind(proc_type->Proc.calling_convention));

		bool is_odin_cc = is_calling_convention_odin(proc_type->Proc.calling_convention);
		u64  uncaptured = 0; // the argument positions the callee never keeps a pointer to

		if (return_ptr.value != nullptr) {
			LLVMAttributeIndex index = LLVMAttributeIndex_FirstArgIndex + return_ptr_index;
			LLVMAddCallSiteAttribute(ret, index, lb_create_enum_attribute_with_type(p->module->ctx, "sret", LLVMTypeOf(args[return_ptr_index])));

			// NOTE(bill): An Odin callee sees its result slot only as its own local.
			// No valid pointer to the slot outlives the call.
			if (is_odin_cc) {
				uncaptured |= 1ull<<return_ptr_index;
			}
		}

		unsigned arg_index = 0; // the arguments' LLVM parameter
		for_array(i, ft->args) {
			// lbArg_Ignore args are not present in the call arguments, so they must not
			// advance arg_index (mirrors lb_add_function_type_attributes)
			if (ft->args[i].kind == lbArg_Ignore) {
				continue;
			}
			if (ft->args[i].pad_type != nullptr) {
				if (ft->args[i].pad_in_reg) {
					LLVMAddCallSiteAttribute(ret, LLVMAttributeIndex_FirstArgIndex + lb_function_type_arg_param_index(ft, arg_index), lb_create_enum_attribute(p->module->ctx, "inreg"));
				}
				arg_index += 1;
			}
			LLVMAttributeIndex param_offset = LLVMAttributeIndex_FirstArgIndex + lb_function_type_arg_param_index(ft, arg_index);
			LLVMAttributeRef attribute = ft->args[i].attribute;
			if (attribute != nullptr) {
				LLVMAddCallSiteAttribute(ret, param_offset, attribute);
			}
			// `byval`'s alignment decides the outgoing stack slot, and LLVM reads it
			// from the CALL, not the declaration
			if (ft->args[i].align_attribute != nullptr) {
				LLVMAddCallSiteAttribute(ret, param_offset, ft->args[i].align_attribute);
			}
			// an indirect call has no declaration, so this is the only `inreg` LLVM sees
			if (ft->args[i].in_reg) {
				LLVMAddCallSiteAttribute(ret, param_offset, lb_create_enum_attribute(p->module->ctx, "inreg"));
			}
			bool by_reference = ft->args[i].kind == lbArg_Indirect &&
			                    (ft->args[i].is_byval || is_odin_cc);
			// NOTE(bill): Like the `sret`, a split result slot is only the callee's own local.
			bool result_slot = is_odin_cc && ft->multiple_return_original_type != nullptr && i >= ft->original_arg_count;
			if ((by_reference || result_slot) && param_offset <= 64) {
				uncaptured |= 1ull<<(param_offset-1);
			}
			arg_index += lb_arg_value_param_count(&ft->args[i]);
		}
		if (!build_context.internal_by_reference && uncaptured != 0) {
			map_set(&p->uncaptured_arg_masks, ret, uncaptured);
		}

		switch (inlining) {
		case ProcInlining_none:
			break;
		case ProcInlining_inline:
			LLVMAddCallSiteAttribute(ret, LLVMAttributeIndex_FunctionIndex, lb_create_enum_attribute(p->module->ctx, "alwaysinline"));
			break;
		case ProcInlining_no_inline:
			LLVMAddCallSiteAttribute(ret, LLVMAttributeIndex_FunctionIndex, lb_create_enum_attribute(p->module->ctx, "noinline"));
			break;
		}

		switch (tailing) {
		case ProcTailing_none:
			break;
		case ProcTailing_must_tail:
			LLVMSetTailCall(ret, true);
		#if LLVM_VERSION_MAJOR > 17
			LLVMSetTailCallKind(ret, LLVMTailCallKindMustTail);
		#endif
			break;
		}

		lbValue res = {};
		res.value = ret;
		res.type = abi_rt;
		return res;
	}
}


gb_internal lbValue lb_lookup_runtime_procedure(lbModule *m, String const &name) {
	AstPackage *pkg = m->info->runtime_package;
	Entity *e = scope_lookup_current(pkg->scope, string_interner_insert(name));
	GB_ASSERT_MSG(e != nullptr, "Runtime procedure not found: %.*s", LIT(name));
	return lb_find_procedure_value_from_entity(m, e);
}


gb_internal lbValue lb_emit_runtime_call(lbProcedure *p, char const *c_name, Array<lbValue> const &args) {
	String name = make_string_c(c_name);
	lbValue proc = lb_lookup_runtime_procedure(p->module, name);
	return lb_emit_call(p, proc, args);
}

gb_internal lbValue lb_emit_conjugate(lbProcedure *p, lbValue val, Type *type) {
	lbValue res = {};
	Type *t = val.type;
	if (is_type_complex(t)) {
		lbValue real = lb_emit_struct_ev(p, val, 0);
		lbValue imag = lb_emit_struct_ev(p, val, 1);
		imag = lb_emit_unary_arith(p, Token_Sub, imag, imag.type);

		lbValue fields[2] = {real, imag};
		return lb_build_struct_value(p, type, fields, gb_count_of(fields));
	} else if (is_type_quaternion(t)) {
		// @QuaternionLayout
		lbValue real = lb_emit_struct_ev(p, val, 3);
		lbValue imag = lb_emit_struct_ev(p, val, 0);
		lbValue jmag = lb_emit_struct_ev(p, val, 1);
		lbValue kmag = lb_emit_struct_ev(p, val, 2);
		imag = lb_emit_unary_arith(p, Token_Sub, imag, imag.type);
		jmag = lb_emit_unary_arith(p, Token_Sub, jmag, jmag.type);
		kmag = lb_emit_unary_arith(p, Token_Sub, kmag, kmag.type);

		lbValue fields[4] = {imag, jmag, kmag, real};
		return lb_build_struct_value(p, type, fields, gb_count_of(fields));
	} else if (is_type_array_like(t)) {
		res = lb_addr_get_ptr(p, lb_add_local_generated(p, type, true));
		Type *elem_type = base_array_type(t);
		i64 count = get_array_type_count(t);
		for (i64 i = 0; i < count; i++) {
			lbValue dst = lb_emit_array_epi(p, res, i);
			lbValue elem = lb_emit_struct_ev(p, val, cast(i32)i);
			elem = lb_emit_conjugate(p, elem, elem_type);
			lb_emit_store(p, dst, elem);
		}
	} else if (is_type_matrix(t)) {
		Type *mt = base_type(t);
		GB_ASSERT(mt->kind == Type_Matrix);
		Type *elem_type = mt->Matrix.elem;
		res = lb_addr_get_ptr(p, lb_add_local_generated(p, type, true));
		for (i64 j = 0; j < mt->Matrix.column_count; j++) {
			for (i64 i = 0; i < mt->Matrix.row_count; i++) {
				lbValue dst = lb_emit_matrix_epi(p, res, i, j);
				lbValue elem = lb_emit_matrix_ev(p, val, i, j);
				elem = lb_emit_conjugate(p, elem, elem_type);
				lb_emit_store(p, dst, elem);
			}
		}
	}
	return lb_emit_load(p, res);
}

gb_internal lbValue lb_emit_call(lbProcedure *p, lbValue value, Array<lbValue> const &args, ProcInlining inlining, ProcTailing tailing, lbValue *result_dsts) {
	lbModule *m = p->module;

	Type *pt = base_type(value.type);
	GB_ASSERT(pt->kind == Type_Proc);
	Type *results = pt->Proc.results;

	lbAddr context_ptr = {};
	if (pt->Proc.calling_convention == ProcCC_Odin) {
		context_ptr = lb_find_or_generate_context_ptr(p);
	}

	defer (if (pt->Proc.diverging) {
		LLVMBuildUnreachable(p->builder);
	});

	bool is_c_vararg = pt->Proc.c_vararg;
	isize param_count = pt->Proc.param_count;
	if (is_c_vararg) {
		GB_ASSERT(param_count-1 <= args.count);
		param_count -= 1;
	} else {
		GB_ASSERT_MSG(param_count == args.count, "%td == %td (%s)", param_count, args.count, LLVMPrintValueToString(value.value));
	}

	lbValue result = {};

	auto processed_args = array_make<lbValue>(permanent_allocator(), 0, args.count);

	{

		bool is_odin_cc = is_calling_convention_odin(pt->Proc.calling_convention);

		lbFunctionType *ft = lb_get_function_type(m, pt);
		bool return_by_pointer = ft->ret.kind == lbArg_Indirect;
		bool split_returns = ft->multiple_return_original_type != nullptr;

		unsigned param_index = 0;
		for (isize i = 0; i < param_count; i++) {
			Entity *e = pt->Proc.params->Tuple.variables[i];
			if (e->kind != Entity_Variable) {
				continue;
			}
			GB_ASSERT(e->flags & EntityFlag_Param);

			Type *original_type = e->type;
			lbArgType *arg = &ft->args[param_index];
			if (arg->kind == lbArg_Ignore) {
				param_index += 1;
				continue;
			}

			lbValue x = lb_emit_conv(p, args[i], original_type);
			LLVMTypeRef xt = LLVMTypeOf(x.value);

			if (arg->pad_type != nullptr) {
				array_add(&processed_args, lbValue{LLVMGetUndef(arg->pad_type), t_i64});
			}

			if (arg->kind == lbArg_Direct) {
				LLVMTypeRef abi_type = arg->cast_type;
				if (!abi_type) {
					abi_type = arg->type;
				}
				if (arg->expand) {
					if (xt != abi_type) {
						x.value = OdinLLVMBuildTransmute(p, x.value, abi_type);
					}
					unsigned n = lb_arg_value_param_count(arg);
					for (unsigned k = 0; k < n; k++) {
						LLVMValueRef elem = LLVMBuildExtractValue(p->builder, x.value, k, "");
						array_add(&processed_args, lbValue{elem, t_uintptr});
					}
				} else if (arg->coerce_offsets.count > 0) {
					x.value = lb_coerce_fields_load(p, x, arg);
					array_add(&processed_args, x);
				} else if (arg->split_vector) {
					x.value = lb_split_vector(p, x.value, abi_type);
					array_add(&processed_args, x);
				} else if (xt == abi_type) {
					array_add(&processed_args, x);
				} else {
					x.value = OdinLLVMBuildTransmute(p, x.value, abi_type);
					array_add(&processed_args, x);
				}

			} else if (arg->kind == lbArg_Indirect) {
				lbValue ptr = {};
				if (arg->is_byval) {
					if (is_odin_cc) {
						if (are_types_identical(original_type, t_source_code_location)) {
							ptr = lb_address_from_load_or_generate_local(p, x);
						// } else {
						// 	ptr = lb_address_from_load_if_readonly_parameter(p, x);
						}
					}
				} else if (is_odin_cc) {
					// NOTE(bill): Odin parameters are immutable so the original value can be passed if possible
					// i.e. `T const &` in C++
					if (LLVMIsConstant(x.value)) {
						// NOTE(bill): if the value is already constant, then just it as a global variable
						// and pass it by pointer
						lbAddr addr = lb_add_global_generated_from_procedure(p, original_type, x);
						lb_make_global_private_const(addr);
						ptr = addr.addr;
					} else if (!build_context.internal_by_reference && type_size_of(original_type) > 16) {
						ptr = lb_copy_indirect_arg_if_aliased(p, x);
					} else {
						// the callee assumes ptr is aligned to type_align_of(T)
						ptr = lb_aligned_address_from_load_or_generate_local(p, x);
						if (lb_is_load_from(x.value, ptr.value)) {
							ptr = lb_address_of_load_to_read(p, x);
						}
					}
				}
				// NOTE(bill): A `byval` argument, or one passed as a pointer to a copy as C does
				if (ptr.value == nullptr) {
					ptr = lb_copy_value_to_ptr(p, x, original_type, arg->is_byval ? arg->byval_alignment : 16);
					array_add(&p->call_temps, ptr.value);
				}
				array_add(&processed_args, ptr);
			}

			param_index += 1;
		}

		if (is_c_vararg) {
			for (isize i = processed_args.count; i < args.count; i++) {
				array_add(&processed_args, args[i]);
			}
		}

		Type *rt = reduce_tuple_to_single_type(results);
		Type *original_rt = rt;
		isize split_returns_index = processed_args.count;
		isize last_result = results != nullptr ? results->Tuple.variables.count-1 : 0;
		if (split_returns) {
			GB_ASSERT(rt->kind == Type_Tuple);
			for (isize j = 0; j < rt->Tuple.variables.count-1; j++) {
				Type *  partial_return_type = rt->Tuple.variables[j]->type;
				lbValue partial_return_ptr  = {};
				if (result_dsts != nullptr && result_dsts[j].value != nullptr) {
					partial_return_ptr = result_dsts[j];
				} else {
					partial_return_ptr = lb_add_local(p, partial_return_type, nullptr, false, true).addr;
				}
				array_add(&processed_args, partial_return_ptr);
			}
			rt = reduce_tuple_to_single_type(rt->Tuple.variables[rt->Tuple.variables.count-1]->type);
		}

		if (return_by_pointer) {
			// NOTE(bill): Without split results, a tuple comes back whole through the `sret`.
			// The destination of its last result is not the whole tuple's.
			lbValue *sret_dst = nullptr;
			if (result_dsts != nullptr && (split_returns || last_result == 0) && result_dsts[last_result].value != nullptr) {
				sret_dst = &result_dsts[last_result];
			}
			lbValue return_ptr = {};
			if (sret_dst != nullptr) {
				return_ptr = *sret_dst;
			} else {
				// An Odin callee writes all of it before it returns, padding included.
				// A C one need not write the padding.
				return_ptr = lb_add_local_generated(p, rt, !is_odin_cc).addr;
			}
			lb_emit_call_internal(p, value, return_ptr, processed_args, nullptr, context_ptr, inlining, tailing);
			result = lb_emit_load(p, return_ptr);
		} else if (rt != nullptr) {
			result = lb_emit_call_internal(p, value, {}, processed_args, rt, context_ptr, inlining, tailing);
			if (ft->ret.coerce_offsets.count > 0) {
				result.value = lb_coerce_fields_store(p, result.value, rt, &ft->ret);
			} else if (ft->ret.flattened) {
				result.value = lb_rebuild_from_leaves(p, result.value, ft->ret.type);
			} else if (ft->ret.split_vector) {
				result.value = lb_join_vector(p, result.value, ft->ret.type);
			} else {
				if (ft->ret.cast_type) {
					result.value = OdinLLVMBuildTransmute(p, result.value, ft->ret.cast_type);
				}
				result.value = OdinLLVMBuildTransmute(p, result.value, ft->ret.type);
			}
			result.type = rt;
			if (LLVMTypeOf(result.value) == LLVMInt1TypeInContext(p->module->ctx)) {
				result.type = t_llvm_bool;
			}
			if (!is_type_tuple(rt)) {
				result = lb_emit_conv(p, result, rt);
			}
		} else {
			lb_emit_call_internal(p, value, {}, processed_args, nullptr, context_ptr, inlining, tailing);
		}

		if (original_rt != rt) {
			GB_ASSERT(split_returns);
			GB_ASSERT(is_type_tuple(original_rt));

			// IMPORTANT NOTE(bill, 2022-11-24)
			// result_ptr is a dummy value which is only used to reference a tuple
			// value for the "tuple-fix"
			//
			// The reason for the fake stack allocation is to have a unique pointer
			// for the value to be used as a key within the procedure itself

			lbValue result_ptr = lb_add_local_generated(p, original_rt, false).addr;
			isize ret_count = original_rt->Tuple.variables.count;

			auto tuple_fix_values = slice_make<lbValue>(permanent_allocator(), ret_count);
			auto tuple_geps = slice_make<lbValue>(permanent_allocator(), ret_count);

			for (isize j = 0; j < ret_count-1; j++) {
				lbValue ret_arg_ptr = processed_args[split_returns_index + j];
				lbValue ret_arg = lb_emit_load(p, ret_arg_ptr);
				tuple_fix_values[j] = ret_arg;
			}
			tuple_fix_values[ret_count-1] = result;

			result = lb_emit_load(p, result_ptr);

			lbTupleFix tf = {tuple_fix_values};
			map_set(&p->tuple_fix_map, result_ptr.value, tf);
			map_set(&p->tuple_fix_map, result.value, tf);
		}

	}

	LLVMValueRef the_proc_value = value.value;

	if (LLVMIsAConstantExpr(the_proc_value)) {
		// NOTE(bill): it's a bit cast
		the_proc_value = LLVMGetOperand(the_proc_value, 0);
	}
	Entity **found = map_get(&p->module->procedure_values, the_proc_value);
	if (found != nullptr) {
		Entity *e = *found;
		if (e != nullptr && entity_has_deferred_procedure(e)) {
			DeferredProcedureKind kind = e->Procedure.deferred_procedure.kind;
			Entity *deferred_entity = e->Procedure.deferred_procedure.entity;
			lbValue deferred = lb_find_procedure_value_from_entity(p->module, deferred_entity);


			bool by_ptr = false;
			auto in_args = array_make<lbValue>(permanent_allocator(), 0, args.count);
			for_array(i, args) {
				if (i >= pt->Proc.param_count || pt->Proc.params->Tuple.variables[i]->kind == Entity_Variable) {
					array_add(&in_args, args[i]);
				}
			}
			if (kind == DeferredProcedure_in || kind == DeferredProcedure_in_out) {
				// NOTE(bill): A deferred procedure takes the arguments as they were at the call, like its results.
				// An argument passed by address would otherwise be read at the end of the scope.
				for (lbValue &arg : in_args) {
					if (lb_is_plain_load(p->module, arg.value)) {
						lb_copy_loaded_value_to_local(p, &arg, false);
					}
				}
			}
			Array<lbValue> result_as_args = {};
			switch (kind) {
			case DeferredProcedure_none:
				break;
			case DeferredProcedure_in_by_ptr:
				by_ptr = true;
				/*fallthrough*/
			case DeferredProcedure_in:
				result_as_args = array_clone(heap_allocator(), in_args);
				break;
			case DeferredProcedure_out_by_ptr:
				by_ptr = true;
				/*fallthrough*/
			case DeferredProcedure_out:
				result_as_args = lb_value_to_array(p, heap_allocator(), result);
				break;
			case DeferredProcedure_in_out_by_ptr:
				by_ptr = true;
				/*fallthrough*/
			case DeferredProcedure_in_out:
				{
					auto out_args = lb_value_to_array(p, heap_allocator(), result);
					array_init(&result_as_args, heap_allocator(), in_args.count + out_args.count);
					array_copy(&result_as_args, in_args, 0);
					array_copy(&result_as_args, out_args, in_args.count);
				}
				break;
			}
			if (by_ptr) {
				for_array(i, result_as_args) {
					lbValue arg_ptr = lb_address_from_load_or_generate_local(p, result_as_args[i]);
					result_as_args[i] = arg_ptr;
				}
			}

			lb_add_defer_proc(p, p->scope_index, deferred, result_as_args, e->token.pos);
		}
	}

	return result;
}

gb_internal lbValue lb_expand_values(lbProcedure *p, lbValue val, Type *type) {
	Type *t = base_type(val.type);

	if (!is_type_tuple(type)) {
		if (t->kind == Type_Struct) {
			GB_ASSERT(t->Struct.fields.count == 1);
			return lb_emit_struct_ev(p, val, 0);
		} else if (t->kind == Type_Array) {
			GB_ASSERT(t->Array.count == 1);
			return lb_emit_struct_ev(p, val, 0);
		} else {
			GB_PANIC("Unknown type of expand_values");
		}

	}

	GB_ASSERT(is_type_tuple(type));
	// NOTE(bill): Doesn't need to be zero because it will be initialized in the loops
	lbValue tuple = lb_addr_get_ptr(p, lb_add_local_generated(p, type, false));
	if (t->kind == Type_Struct) {
		for_array(src_index, t->Struct.fields) {
			Entity *field = t->Struct.fields[src_index];
			i32 field_index = field->Variable.field_index;
			lbValue f = lb_emit_struct_ev(p, val, field_index);
			lbValue ep = lb_emit_struct_ep(p, tuple, cast(i32)src_index);
			lb_emit_store(p, ep, f);
		}
	} else if (is_type_array_like(t)) {
		// TODO(bill): Clean-up this code
		lbValue ap = lb_address_from_load_or_generate_local(p, val);
		i32 n = cast(i32)get_array_type_count(t);
		for (i32 i = 0; i < n; i++) {
			lbValue f = lb_emit_load(p, lb_emit_array_epi(p, ap, i));
			lbValue ep = lb_emit_struct_ep(p, tuple, i);
			lb_emit_store(p, ep, f);
		}
	} else {
		GB_PANIC("Unknown type of expand_values");
	}
	return lb_emit_load(p, tuple);
}

gb_internal LLVMValueRef llvm_splat_int(i64 count, LLVMTypeRef type, i64 value, bool is_signed=false) {
	LLVMValueRef v = LLVMConstInt(type, value, is_signed);
	LLVMValueRef *values = gb_alloc_array(temporary_allocator(), LLVMValueRef, count);
	for (i64 i = 0; i < count; i++) {
		values[i] = v;
	}
	return LLVMConstVector(values, cast(unsigned)count);
}

gb_internal bool lb_llvm_simd_bulk_op_unary(lbProcedure *p, lbValue arg, LLVMValueRef *result_, char const *intrinsic_name, unsigned default_width, LLVMValueRef *extra_args=nullptr, unsigned extra_args_count=0) {
	if (intrinsic_name == nullptr || default_width == 0) {
		return false;
	}

	auto do_call_intrinsic = [](lbProcedure *p, char const *intrinsic_name, LLVMValueRef val, LLVMValueRef *extra_args, unsigned extra_args_count) -> LLVMValueRef {
		if (extra_args && extra_args_count > 0) {
			LLVMValueRef *args = gb_alloc_array(temporary_allocator(), LLVMValueRef, extra_args_count+1);
			args[0] = val;
			gb_memcopy(args+1, extra_args, gb_size_of(extra_args[0]) * extra_args_count);

			return lb_call_intrinsic(p, intrinsic_name, args, extra_args_count+1, nullptr, 0);
		} else {
			LLVMValueRef args[1] = {val};
			return lb_call_intrinsic(p, intrinsic_name, args, gb_count_of(args), nullptr, 0);
		}
	};

	TEMPORARY_ALLOCATOR_GUARD();

	Type *vt = base_type(arg.type);
	GB_ASSERT(is_type_simd_vector(vt));

	LLVMValueRef val = arg.value;
	unsigned count = cast(unsigned)vt->SimdVector.count;

	if (count < default_width) {
		LLVMValueRef *grow_indices   = gb_alloc_array(temporary_allocator(), LLVMValueRef, default_width);
		LLVMValueRef *shrink_indices = gb_alloc_array(temporary_allocator(), LLVMValueRef, count);

		for (unsigned i = 0; i < count; i++) {
			shrink_indices[i] = lb_const_value(p->module, t_u32, exact_value_u64(i)).value;
			grow_indices[i]   = shrink_indices[i];
		}
		for (unsigned i = count; i < default_width; i++) {
			grow_indices[i] = shrink_indices[0];
		}

		LLVMValueRef grow_mask   = LLVMConstVector(grow_indices, default_width);
		LLVMValueRef shrink_mask = LLVMConstVector(shrink_indices, count);

		val = LLVMBuildShuffleVector(p->builder, val, val, grow_mask, "");

		val = do_call_intrinsic(p, intrinsic_name, val, extra_args, extra_args_count);
		val = LLVMBuildShuffleVector(p->builder, val, val, shrink_mask, "");
		*result_ = val;
		return true;
	} else if (count == default_width) {
		val = do_call_intrinsic(p, intrinsic_name, val, extra_args, extra_args_count);
		*result_ = val;
		return true;
	} else {
		GB_ASSERT(count > default_width);
		unsigned parts_count = count/default_width;
		LLVMValueRef *parts = gb_alloc_array(temporary_allocator(), LLVMValueRef, parts_count);
		for (unsigned i = 0; i < parts_count; i++) {
			LLVMValueRef *indices = gb_alloc_array(temporary_allocator(), LLVMValueRef, default_width);
			for (unsigned j = 0; j < default_width; j++) {
				indices[j] = lb_const_value(p->module, t_u32, exact_value_u64(i*default_width + j)).value;
			}

			parts[i] = LLVMBuildShuffleVector(p->builder, val, val, LLVMConstVector(indices, default_width), "");
		}

		for (unsigned i = 0; i < parts_count; i++) {
			parts[i] = do_call_intrinsic(p, intrinsic_name, parts[i], extra_args, extra_args_count);
		}

		LLVMValueRef *indices = gb_alloc_array(temporary_allocator(), LLVMValueRef, count);
		for (unsigned j = 0; j < count; j++) {
			indices[j] = lb_const_value(p->module, t_u32, exact_value_i64(j)).value;
		}

		u64 sub_parts_remaining = parts_count;

		while (sub_parts_remaining > 1) {
			for (unsigned i = 0; i < sub_parts_remaining; i += 2) {
				unsigned indices_count = 2*cast(unsigned)(cast(u64)count/sub_parts_remaining);

				parts[i] = LLVMBuildShuffleVector(p->builder, parts[i], parts[i+1], LLVMConstVector(indices, indices_count), "");
			}

			for (u64 i = 2; i < sub_parts_remaining; i += 2) {
				parts[i/2] = parts[i];
			}


			sub_parts_remaining >>= 1;
		}

		*result_ = parts[0];
		return true;
	}
}


gb_internal lbValue lb_build_builtin_simd_proc(lbProcedure *p, Ast *expr, TypeAndValue const &tv, BuiltinProcId builtin_id) {
	ast_node(ce, CallExpr, expr);

	lbModule *m = p->module;

	lbValue res = {};
	res.type = tv.type;

	switch (builtin_id) {
	case BuiltinProc_simd_indices: {
		Type *type = base_type(res.type);
		GB_ASSERT(type->kind == Type_SimdVector);
		Type *elem = type->SimdVector.elem;

		i64 count = type->SimdVector.count;
		LLVMValueRef *scalars = temporary_alloc_array<LLVMValueRef>(count);
		for (i64 i = 0; i < count; i++) {
			scalars[i] = lb_const_value(m, elem, exact_value_i64(i)).value;
		}

		res.value = LLVMConstVector(scalars, cast(unsigned)count);
		return res;
	}

	case BuiltinProc_simd_interleave:
		{
			int n = cast(int)ce->args.count;

			if (n == 1) {
				lbValue arg = lb_build_expr(p, ce->args[0]);
				res.value = arg.value;
				return res;
			}

			Type *vector_type = type_of_expr(ce->args[0]);

			LLVMValueRef *args = temporary_alloc_array<LLVMValueRef>(n);
			for (int i = 0; i < n; i++) {
				lbValue arg = lb_build_expr(p, ce->args[i]);
				arg = lb_emit_conv(p, arg, vector_type);
				args[i] = arg.value;
			}

			// `llvm.vector.interleave<N>` is not usable across the supported targets: N > 2 does
			// not exist before LLVM 22. Riscv & Darwin AMD64 has no `interleave2` either.
			// A shuffle is the one primitive every target has, and it expresses a two-way
			// interleave directly.
			//
			// The operand count is a power of two. The result is a riffle: pairing each operand
			// with the one a half-step away is what makes the order come out right, as
			// interleave4(a,b,c,d) == interleave2(interleave2(a,c), interleave2(b,d)).
			LLVMTypeRef llvm_u32 = lb_type(m, t_u32);

			LLVMValueRef *cur = args;
			for (int count = n; count > 1; /**/) {
				int half = count/2;
				unsigned width = LLVMGetVectorSize(LLVMTypeOf(cur[0]));

				LLVMValueRef *mask = temporary_alloc_array<LLVMValueRef>(2*width);
				for (unsigned i = 0; i < width; i++) {
					mask[2*i + 0] = LLVMConstInt(llvm_u32, i,       false);
					mask[2*i + 1] = LLVMConstInt(llvm_u32, width+i, false);
				}
				LLVMValueRef mask_value = LLVMConstVector(mask, 2*width);

				LLVMValueRef *next = temporary_alloc_array<LLVMValueRef>(half);
				for (int i = 0; i < half; i++) {
					next[i] = LLVMBuildShuffleVector(p->builder, cur[i], cur[i+half], mask_value, "");
				}

				cur = next;
				count = half;
			}

			res.value = cur[0];
			return res;
		}

	case BuiltinProc_simd_deinterleave:
		{
			lbValue arg0 = lb_build_expr(p, ce->args[0]);

			GB_ASSERT(ce->args[1]->tav.value().kind == ExactValue_Integer);
			int n = cast(int)exact_value_to_i64(ce->args[1]->tav.value());

			if (n == 1) {
				res.value = arg0.value;
				return res;
			}

			// `llvm.vector.deinterleave<N>` for N > 2 cannot be selected or legalized on most
			// targets, only arm64 takes it. The split is done with shuffles, same as
			// `simd_interleave`. Output `j` is the input strided by N starting at lane `j`.
			LLVMTypeRef llvm_u32 = lb_type(m, t_u32);
			LLVMTypeRef vector_type = LLVMTypeOf(arg0.value);
			LLVMValueRef undef = LLVMGetUndef(vector_type);

			unsigned width = LLVMGetVectorSize(vector_type);
			unsigned part  = width/cast(unsigned)n;

			LLVMValueRef agg = LLVMGetUndef(lb_type(m, tv.type));
			LLVMValueRef *mask = temporary_alloc_array<LLVMValueRef>(part);
			for (int j = 0; j < n; j++) {
				for (unsigned i = 0; i < part; i++) {
					mask[i] = LLVMConstInt(llvm_u32, i*cast(unsigned)n + cast(unsigned)j, false);
				}
				LLVMValueRef lanes = LLVMBuildShuffleVector(p->builder, arg0.value, undef, LLVMConstVector(mask, part), "");
				agg = LLVMBuildInsertValue(p->builder, agg, lanes, cast(unsigned)j, "");
			}

			res.value = agg;
			return res;
		}
	}

	// NOTE: runtime operands must be built exactly once,
	// a rebuilt operand is emitted again and calls will reevaluate (side effects included);
	// consts (e.g. simd_shuffle's indices) may be rebuilt
	lbValue arg0 = {}; if (ce->args.count > 0) arg0 = lb_build_expr(p, ce->args[0]);
	lbValue arg1 = {}; if (ce->args.count > 1) arg1 = lb_build_expr(p, ce->args[1]);
	lbValue arg2 = {}; if (ce->args.count > 2) arg2 = lb_build_expr(p, ce->args[2]);

	Type *elem = base_array_type(arg0.type);

	bool is_float = is_type_float(elem);
	bool is_signed = !is_type_unsigned(elem);

	LLVMOpcode op_code = cast(LLVMOpcode)0;

	switch (builtin_id) {
	case BuiltinProc_simd_add:
	case BuiltinProc_simd_sub:
	case BuiltinProc_simd_mul:
	case BuiltinProc_simd_div:
		if (is_float) {
			switch (builtin_id) {
			case BuiltinProc_simd_add: op_code = LLVMFAdd; break;
			case BuiltinProc_simd_sub: op_code = LLVMFSub; break;
			case BuiltinProc_simd_mul: op_code = LLVMFMul; break;
			case BuiltinProc_simd_div: op_code = LLVMFDiv; break;
			}
		} else {
			switch (builtin_id) {
			case BuiltinProc_simd_add: op_code = LLVMAdd; break;
			case BuiltinProc_simd_sub: op_code = LLVMSub; break;
			case BuiltinProc_simd_mul: op_code = LLVMMul; break;
			case BuiltinProc_simd_div:
				if (is_signed) {
					op_code = LLVMSDiv;
				} else {
					op_code = LLVMUDiv;
				}
				break;
			}
		}
		if (op_code) {
			res.value = LLVMBuildBinOp(p->builder, op_code, arg0.value, arg1.value, "");
			return res;
		}
		break;
	case BuiltinProc_simd_shl: // Odin logic
	case BuiltinProc_simd_shr: // Odin logic
	case BuiltinProc_simd_shl_masked: // C logic
	case BuiltinProc_simd_shr_masked: // C logic
		{
			i64 sz = type_size_of(elem);
			GB_ASSERT(arg0.type->kind == Type_SimdVector);

			i64 count = arg0.type->SimdVector.count;
			Type *elem1 = base_array_type(arg1.type);

			bool is_masked = false;
			switch (builtin_id) {
			case BuiltinProc_simd_shl:        op_code = LLVMShl;                         is_masked = false; break;
			case BuiltinProc_simd_shr:        op_code = is_signed ? LLVMAShr : LLVMLShr; is_masked = false; break;
			case BuiltinProc_simd_shl_masked: op_code = LLVMShl;                         is_masked = true;  break;
			case BuiltinProc_simd_shr_masked: op_code = is_signed ? LLVMAShr : LLVMLShr; is_masked = true;  break;
			}
			if (op_code) {
				LLVMValueRef bits = llvm_splat_int(count, lb_type(m, elem1), sz*8 - 1);
				if (is_masked) {
					// C logic
					LLVMValueRef shift = LLVMBuildAnd(p->builder, arg1.value, bits, "");
					shift = LLVMBuildIntCast2(p->builder, shift, lb_type(m, arg0.type), false, "");
					res.value = LLVMBuildBinOp(p->builder, op_code, arg0.value, shift, "");
				} else {
					// Odin logic
					LLVMValueRef overflow;
					if (op_code == LLVMAShr) {
						LLVMValueRef max_shift = llvm_splat_int(count, lb_type(m, elem), sz*8 - 1);
						overflow = LLVMBuildBinOp(p->builder, LLVMAShr, arg0.value, max_shift, "");
					} else {
						overflow = lb_const_nil(m, arg0.type).value;
					}
					LLVMValueRef mask = LLVMBuildICmp(p->builder, LLVMIntULE, arg1.value, bits, "");
					LLVMValueRef rhs = LLVMBuildIntCast2(p->builder, arg1.value, lb_type(m, arg0.type), false, "");
					LLVMValueRef shift = LLVMBuildBinOp(p->builder, op_code, arg0.value, rhs, "");
					res.value = LLVMBuildSelect(p->builder, mask, shift, overflow, "");
				}
				return res;
			}
		}
		break;
	case BuiltinProc_simd_bit_and:
	case BuiltinProc_simd_bit_or:
	case BuiltinProc_simd_bit_xor:
	case BuiltinProc_simd_bit_and_not:
		switch (builtin_id) {
		case BuiltinProc_simd_bit_and: op_code = LLVMAnd; break;
		case BuiltinProc_simd_bit_or:  op_code = LLVMOr;  break;
		case BuiltinProc_simd_bit_xor: op_code = LLVMXor; break;
		case BuiltinProc_simd_bit_and_not:
			op_code = LLVMAnd;
			arg1.value = LLVMBuildNot(p->builder, arg1.value, "");
			break;
		}
		if (op_code) {
			res.value = LLVMBuildBinOp(p->builder, op_code, arg0.value, arg1.value, "");
			return res;
		}
		break;
	case BuiltinProc_simd_neg:
		if (is_float) {
			res.value = LLVMBuildFNeg(p->builder, arg0.value, "");
		} else {
			res.value = LLVMBuildNeg(p->builder, arg0.value, "");
		}
		return res;
	case BuiltinProc_simd_abs:
		if (is_float) {
			LLVMTypeRef types[1] = {LLVMTypeOf(arg0.value)};
			LLVMValueRef args[1] = {arg0.value};
			res.value = lb_call_intrinsic(p, "llvm.fabs", args, gb_count_of(args), types, gb_count_of(types));
		} else if (is_signed) {
			LLVMTypeRef types[1] = {LLVMTypeOf(arg0.value)};
			// is_int_min_poison=false, so abs(min(T)) = min(T) and not poison
			LLVMValueRef is_int_min_poison = lb_const_bool(p->module, t_llvm_bool, false).value;
			LLVMValueRef args[2] = {arg0.value, is_int_min_poison};
			res.value = lb_call_intrinsic(p, "llvm.abs", args, gb_count_of(args), types, gb_count_of(types));
		} else {
			// unsigned integers -> |x| = x
			res.value = arg0.value;
		}
		return res;
	case BuiltinProc_simd_min:
		if (is_float) {
			LLVMValueRef cond = LLVMBuildFCmp(p->builder, LLVMRealOLT, arg0.value, arg1.value, "");
			res.value = LLVMBuildSelect(p->builder, cond, arg0.value, arg1.value, "");
		} else {
			LLVMValueRef cond = LLVMBuildICmp(p->builder, is_signed ? LLVMIntSLT : LLVMIntULT, arg0.value, arg1.value, "");
			res.value = LLVMBuildSelect(p->builder, cond, arg0.value, arg1.value, "");
		}
		return res;
	case BuiltinProc_simd_max:
		if (is_float) {
			LLVMValueRef cond = LLVMBuildFCmp(p->builder, LLVMRealOGT, arg0.value, arg1.value, "");
			res.value = LLVMBuildSelect(p->builder, cond, arg0.value, arg1.value, "");
		} else {
			LLVMValueRef cond = LLVMBuildICmp(p->builder, is_signed ? LLVMIntSGT : LLVMIntUGT, arg0.value, arg1.value, "");
			res.value = LLVMBuildSelect(p->builder, cond, arg0.value, arg1.value, "");
		}
		return res;
	case BuiltinProc_simd_lanes_eq:
	case BuiltinProc_simd_lanes_ne:
	case BuiltinProc_simd_lanes_lt:
	case BuiltinProc_simd_lanes_le:
	case BuiltinProc_simd_lanes_gt:
	case BuiltinProc_simd_lanes_ge:
		if (is_float) {
			LLVMRealPredicate pred = cast(LLVMRealPredicate)0;
			switch (builtin_id) {
			case BuiltinProc_simd_lanes_eq: pred = LLVMRealOEQ; break;
			case BuiltinProc_simd_lanes_ne: pred = LLVMRealUNE; break;
			case BuiltinProc_simd_lanes_lt: pred = LLVMRealOLT; break;
			case BuiltinProc_simd_lanes_le: pred = LLVMRealOLE; break;
			case BuiltinProc_simd_lanes_gt: pred = LLVMRealOGT; break;
			case BuiltinProc_simd_lanes_ge: pred = LLVMRealOGE; break;
			}
			if (pred) {
				res.value = LLVMBuildFCmp(p->builder, pred, arg0.value, arg1.value, "");
				res.value = LLVMBuildSExtOrBitCast(p->builder, res.value, lb_type(m, tv.type), "");
				return res;
			}
		} else {
			LLVMIntPredicate pred = cast(LLVMIntPredicate)0;
			switch (builtin_id) {
			case BuiltinProc_simd_lanes_eq: pred = LLVMIntEQ; break;
			case BuiltinProc_simd_lanes_ne: pred = LLVMIntNE; break;
			case BuiltinProc_simd_lanes_lt: pred = is_signed ? LLVMIntSLT :LLVMIntULT; break;
			case BuiltinProc_simd_lanes_le: pred = is_signed ? LLVMIntSLE :LLVMIntULE; break;
			case BuiltinProc_simd_lanes_gt: pred = is_signed ? LLVMIntSGT :LLVMIntUGT; break;
			case BuiltinProc_simd_lanes_ge: pred = is_signed ? LLVMIntSGE :LLVMIntUGE; break;
			}
			if (pred) {
				res.value = LLVMBuildICmp(p->builder, pred, arg0.value, arg1.value, "");
				res.value = LLVMBuildSExtOrBitCast(p->builder, res.value, lb_type(m, tv.type), "");
				return res;
			}
		}
		break;

	case BuiltinProc_simd_extract:
		res.value = LLVMBuildExtractElement(p->builder, arg0.value, arg1.value, "");
		return res;
	case BuiltinProc_simd_replace:
		res.value = LLVMBuildInsertElement(p->builder, arg0.value, arg2.value, arg1.value, "");
		return res;

	case BuiltinProc_simd_reduce_add_bisect:
	case BuiltinProc_simd_reduce_mul_bisect:
		{
			GB_ASSERT(arg0.type->kind == Type_SimdVector);
			i64 num_elems = arg0.type->SimdVector.count;

			LLVMValueRef *indices = gb_alloc_array(temporary_allocator(), LLVMValueRef, num_elems);
			for (i64 i = 0; i < num_elems; i++) {
				indices[i] = lb_const_int(m, t_uint, cast(u64)i).value;
			}

			switch (builtin_id) {
			case BuiltinProc_simd_reduce_add_bisect: op_code = is_float ? LLVMFAdd : LLVMAdd; break;
			case BuiltinProc_simd_reduce_mul_bisect: op_code = is_float ? LLVMFMul : LLVMMul; break;
			}

			LLVMValueRef remaining = arg0.value;
			i64 num_remaining = num_elems;

			while (num_remaining > 1) {
				num_remaining /= 2;
				LLVMValueRef left_indices = LLVMConstVector(&indices[0], cast(unsigned)num_remaining);
				LLVMValueRef left_value = LLVMBuildShuffleVector(p->builder, remaining, remaining, left_indices, "");
				LLVMValueRef right_indices = LLVMConstVector(&indices[num_remaining], cast(unsigned)num_remaining);
				LLVMValueRef right_value = LLVMBuildShuffleVector(p->builder, remaining, remaining, right_indices, "");
				remaining = LLVMBuildBinOp(p->builder, op_code, left_value, right_value, "");
			}

			res.value = LLVMBuildExtractElement(p->builder, remaining, indices[0], "");
			return res;
		}

	case BuiltinProc_simd_reduce_add_ordered:
	case BuiltinProc_simd_reduce_mul_ordered:
		{
			LLVMTypeRef llvm_elem = lb_type(m, elem);
			LLVMValueRef args[2] = {};
			isize args_count = 0;

			char const *name = nullptr;
			switch (builtin_id) {
			case BuiltinProc_simd_reduce_add_ordered:
				if (is_float) {
					name = "llvm.vector.reduce.fadd";
					args[args_count++] = LLVMConstReal(llvm_elem, 0.0);
				} else {
					name = "llvm.vector.reduce.add";
				}
				break;
			case BuiltinProc_simd_reduce_mul_ordered:
				if (is_float) {
					name = "llvm.vector.reduce.fmul";
					args[args_count++] = LLVMConstReal(llvm_elem, 1.0);
				} else {
					name = "llvm.vector.reduce.mul";
				}
				break;
			}
			args[args_count++] = arg0.value;

			LLVMTypeRef types[1] = {lb_type(p->module, arg0.type)};
			res.value = lb_call_intrinsic(p, name, args, cast(unsigned)args_count, types, gb_count_of(types));
			return res;
		}

	case BuiltinProc_simd_reduce_add_pairs:
	case BuiltinProc_simd_reduce_mul_pairs:
		{
			GB_ASSERT(arg0.type->kind == Type_SimdVector);
			i64 num_elems = arg0.type->SimdVector.count;

			LLVMValueRef *indices = gb_alloc_array(temporary_allocator(), LLVMValueRef, num_elems);
			for (i64 i = 0; i < num_elems/2; i++) {
				indices[i] = lb_const_int(m, t_uint, cast(u64)(2*i)).value;
				indices[i+num_elems/2] = lb_const_int(m, t_uint, cast(u64)(2*i+1)).value;
			}

			switch (builtin_id) {
			case BuiltinProc_simd_reduce_add_pairs: op_code = is_float ? LLVMFAdd : LLVMAdd; break;
			case BuiltinProc_simd_reduce_mul_pairs: op_code = is_float ? LLVMFMul : LLVMMul; break;
			}

			LLVMValueRef remaining = arg0.value;
			i64 num_remaining = num_elems;

			while (num_remaining > 1) {
				num_remaining /= 2;
				LLVMValueRef left_indices = LLVMConstVector(&indices[0], cast(unsigned)num_remaining);
				LLVMValueRef left_value = LLVMBuildShuffleVector(p->builder, remaining, remaining, left_indices, "");
				LLVMValueRef right_indices = LLVMConstVector(&indices[num_elems/2], cast(unsigned)num_remaining);
				LLVMValueRef right_value = LLVMBuildShuffleVector(p->builder, remaining, remaining, right_indices, "");
				remaining = LLVMBuildBinOp(p->builder, op_code, left_value, right_value, "");
			}

			res.value = LLVMBuildExtractElement(p->builder, remaining, indices[0], "");
			return res;
		}

	case BuiltinProc_simd_reduce_min:
	case BuiltinProc_simd_reduce_max:
	case BuiltinProc_simd_reduce_and:
	case BuiltinProc_simd_reduce_or:
	case BuiltinProc_simd_reduce_xor:
		{
			char const *name = nullptr;
			switch (builtin_id) {
			case BuiltinProc_simd_reduce_min:
				if (is_float) {
					name = "llvm.vector.reduce.fmin";
				} else if (is_signed) {
					name = "llvm.vector.reduce.smin";
				} else {
					name = "llvm.vector.reduce.umin";
				}
				break;
			case BuiltinProc_simd_reduce_max:
				if (is_float) {
					name = "llvm.vector.reduce.fmax";
				} else if (is_signed) {
					name = "llvm.vector.reduce.smax";
				} else {
					name = "llvm.vector.reduce.umax";
				}
				break;
			case BuiltinProc_simd_reduce_and: name = "llvm.vector.reduce.and"; break;
			case BuiltinProc_simd_reduce_or:  name = "llvm.vector.reduce.or";  break;
			case BuiltinProc_simd_reduce_xor: name = "llvm.vector.reduce.xor"; break;
			}

			LLVMTypeRef types[1] = { lb_type(p->module, arg0.type) };
			LLVMValueRef args[1] = { arg0.value };

			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			return res;
		}

	case BuiltinProc_simd_reduce_any:
	case BuiltinProc_simd_reduce_all:
		{
			char const *name = nullptr;
			switch (builtin_id) {
			case BuiltinProc_simd_reduce_any: name = "llvm.vector.reduce.or";  break;
			case BuiltinProc_simd_reduce_all: name = "llvm.vector.reduce.and"; break;
			}

			LLVMTypeRef types[1] = { lb_type(p->module, arg0.type) };
			LLVMValueRef args[1] = { arg0.value };

			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			res.type  = base_array_type(arg0.type);

			if (!is_type_boolean(res.type)) {
				res = lb_emit_conv(p, res, tv.type);
			}

			return res;
		}

	case BuiltinProc_simd_extract_lsbs:
	case BuiltinProc_simd_extract_msbs:
		{
			Type *vt = base_type(arg0.type);
			GB_ASSERT(vt->kind == Type_SimdVector);

			i64 elem_size = type_size_of(elem);
			i64 elem_bits = 8*elem_size;
			i64 num_elems = get_array_type_count(vt);
			LLVMTypeRef result_type = lb_type(m, res.type);

			// LLVM's WebAssembly SIMD128 backend miscompiles or fails to select `bitcast <N x i1> to iN` across multiple v128 registers.
			i64 chunk_elems = (elem_size > 0 && elem_size <= 8) ? (16 / elem_size) : 0;
			if (is_arch_wasm() && chunk_elems > 0 && num_elems > chunk_elems && (num_elems % chunk_elems) == 0) {
				LLVMTypeRef i32_type = lb_type(m, t_u32);
				LLVMTypeRef word_type = lb_type(m, elem);
				LLVMTypeRef bitvec_chunk_type = LLVMVectorType(LLVMInt1TypeInContext(m->ctx), cast(unsigned)chunk_elems);
				LLVMTypeRef mask_chunk_type = LLVMIntTypeInContext(m->ctx, cast(unsigned)chunk_elems);
				LLVMValueRef shift_chunk_value = builtin_id == BuiltinProc_simd_extract_msbs
					? llvm_splat_int(chunk_elems, word_type, elem_bits - 1)
					: nullptr;
				LLVMValueRef undef_src = LLVMGetUndef(LLVMTypeOf(arg0.value));
				LLVMValueRef acc = nullptr;
				i64 chunks = num_elems / chunk_elems;
				for (i64 c = 0; c < chunks; c++) {
					LLVMValueRef indices[16];
					GB_ASSERT(chunk_elems <= gb_count_of(indices));
					for (i64 k = 0; k < chunk_elems; k++) {
						indices[k] = LLVMConstInt(i32_type, cast(unsigned)(c * chunk_elems + k), false);
					}
					LLVMValueRef part = LLVMBuildShuffleVector(p->builder, arg0.value, undef_src, LLVMConstVector(indices, cast(unsigned)chunk_elems), "");
					if (shift_chunk_value != nullptr) {
						part = LLVMBuildAShr(p->builder, part, shift_chunk_value, "");
					}
					LLVMValueRef bits = LLVMBuildTrunc(p->builder, part, bitvec_chunk_type, "");
					LLVMValueRef mask = LLVMBuildBitCast(p->builder, bits, mask_chunk_type, "");
					LLVMValueRef wide = LLVMBuildZExtOrBitCast(p->builder, mask, result_type, "");
					if (c > 0) {
						wide = LLVMBuildShl(p->builder, wide, LLVMConstInt(result_type, cast(unsigned)(c * chunk_elems), false), "");
					}
					acc = (c == 0) ? wide : LLVMBuildOr(p->builder, acc, wide, "");
				}
				res.value = acc;
				return res;
			}

			LLVMValueRef broadcast_value = arg0.value;
			if (builtin_id == BuiltinProc_simd_extract_msbs) {
				LLVMTypeRef word_type = lb_type(m, elem);
				LLVMValueRef shift_value = llvm_splat_int(num_elems, word_type, elem_bits - 1);
				broadcast_value = LLVMBuildAShr(p->builder, broadcast_value, shift_value, "");
			}

			LLVMTypeRef bitvec_type = LLVMVectorType(LLVMInt1TypeInContext(m->ctx), (unsigned)num_elems);
			LLVMValueRef bitvec_value = LLVMBuildTrunc(p->builder, broadcast_value, bitvec_type, "");

			LLVMTypeRef mask_type = LLVMIntTypeInContext(m->ctx, (unsigned)num_elems);
			LLVMValueRef mask_value = LLVMBuildBitCast(p->builder, bitvec_value, mask_type, "");

			res.value = LLVMBuildZExtOrBitCast(p->builder, mask_value, result_type, "");

			return res;
		}


	case BuiltinProc_simd_shuffle:
		{
			Type *vt = base_type(arg0.type);
			GB_ASSERT(vt->kind == Type_SimdVector);

			i64 indices_count = ce->args.count-2;

			LLVMValueRef *values = gb_alloc_array(temporary_allocator(), LLVMValueRef, indices_count);
			for (isize i = 0; i < indices_count; i++) {
				lbValue idx = lb_build_expr(p, ce->args[i+2]);
				GB_ASSERT(LLVMIsConstant(idx.value));
				values[i] = idx.value;
			}
			LLVMValueRef indices = LLVMConstVector(values, cast(unsigned)indices_count);

			res.value = LLVMBuildShuffleVector(p->builder, arg0.value, arg1.value, indices, "");
			return res;
		}

	case BuiltinProc_simd_odd_even:
		{
			Type *vt = base_type(arg0.type);
			GB_ASSERT(vt->kind == Type_SimdVector);

			u64 indices_count = cast(u64)vt->SimdVector.count;

			LLVMValueRef *vals = gb_alloc_array(temporary_allocator(), LLVMValueRef, indices_count);

			for (u64 i = 0; i < indices_count; i++) {
				u64 val = (i & 1) ? i : indices_count + i;
				vals[i] = LLVMConstInt(lb_type(p->module, t_u32), val, false);
			}

			LLVMValueRef indices = LLVMConstVector(vals, cast(unsigned)indices_count);

			res.value = LLVMBuildShuffleVector(p->builder, arg0.value, arg1.value, indices, "");
			return res;
		}

	case BuiltinProc_simd_select:
		{
			LLVMValueRef cond = arg0.value;
			LLVMValueRef x = arg1.value;
			LLVMValueRef y = arg2.value;

			cond = LLVMBuildICmp(p->builder, LLVMIntNE, cond, LLVMConstNull(LLVMTypeOf(cond)), "");
			res.value = LLVMBuildSelect(p->builder, cond, x, y, "");
			return res;
		}

	case BuiltinProc_simd_runtime_swizzle:
		{
			LLVMValueRef src = arg0.value;
			LLVMValueRef indices = arg1.value;

			Type *vt = base_type(arg0.type);
			GB_ASSERT(vt->kind == Type_SimdVector);
			i64 count = vt->SimdVector.count;
			Type *elem_type = vt->SimdVector.elem;
			i64 elem_size = type_size_of(elem_type);

			// Determine strategy based on element size and target architecture
			char const *intrinsic_name = nullptr;
			bool use_hardware_runtime_swizzle = false;

			// 8-bit elements: Use dedicated table lookup instructions
			if (elem_size == 1) {
				use_hardware_runtime_swizzle = true;

				if (build_context.metrics.arch == TargetArch_amd64 || build_context.metrics.arch == TargetArch_i386) {
					// x86/x86-64: Use pshufb intrinsics
					switch (count) {
					case 16:
						intrinsic_name = "llvm.x86.ssse3.pshuf.b.128";
						break;
					case 32:
						intrinsic_name = "llvm.x86.avx2.pshuf.b";
						break;
					case 64:
						intrinsic_name = "llvm.x86.avx512.pshuf.b.512";
						break;
					default:
						use_hardware_runtime_swizzle = false;
						break;
					}
				} else if (build_context.metrics.arch == TargetArch_arm64) {
					// ARM64: Use NEON tbl intrinsics with automatic table splitting
					switch (count) {
					case 16:
						intrinsic_name = "llvm.aarch64.neon.tbl1";
						break;
					case 32:
						intrinsic_name = "llvm.aarch64.neon.tbl2";
						break;
					case 48:
						intrinsic_name = "llvm.aarch64.neon.tbl3";
						break;
					case 64:
						intrinsic_name = "llvm.aarch64.neon.tbl4";
						break;
					default:
						use_hardware_runtime_swizzle = false;
						break;
					}
				} else if (build_context.metrics.arch == TargetArch_arm32) {
					// ARM32: Use NEON vtbl intrinsics with automatic table splitting
					switch (count) {
					case 8:
						intrinsic_name = "llvm.arm.neon.vtbl1";
						break;
					case 16:
						intrinsic_name = "llvm.arm.neon.vtbl2";
						break;
					case 24:
						intrinsic_name = "llvm.arm.neon.vtbl3";
						break;
					case 32:
						intrinsic_name = "llvm.arm.neon.vtbl4";
						break;
					default:
						use_hardware_runtime_swizzle = false;
						break;
					}
				} else if (build_context.metrics.arch == TargetArch_wasm32 || build_context.metrics.arch == TargetArch_wasm64p32) {
					// WebAssembly: Use swizzle (only supports 16-byte vectors)
					if (count == 16) {
						intrinsic_name = "llvm.wasm.swizzle";
					} else {
						use_hardware_runtime_swizzle = false;
					}
				} else {
					use_hardware_runtime_swizzle = false;
				}
			}

			if (use_hardware_runtime_swizzle && intrinsic_name != nullptr) {
				// Use dedicated hardware swizzle instruction

				// Check if required target features are enabled
				bool features_enabled = true;
				if (build_context.metrics.arch == TargetArch_amd64 || build_context.metrics.arch == TargetArch_i386) {
					// x86/x86-64 feature checking
					if (count == 16) {
						// SSE/SSSE3 for 128-bit vectors
						if (!check_target_feature_is_enabled(str_lit("ssse3"), nullptr)) {
							features_enabled = false;
						}
					} else if (count == 32) {
						// AVX2 requires ssse3 + avx2 features
						if (!check_target_feature_is_enabled(str_lit("ssse3"), nullptr) ||
							!check_target_feature_is_enabled(str_lit("avx2"), nullptr)) {
							features_enabled = false;
						}
					} else if (count == 64) {
						// AVX512 requires ssse3 + avx2 + avx512f + avx512bw features
						if (!check_target_feature_is_enabled(str_lit("ssse3"), nullptr) ||
							!check_target_feature_is_enabled(str_lit("avx2"), nullptr) ||
							!check_target_feature_is_enabled(str_lit("avx512f"), nullptr) ||
							!check_target_feature_is_enabled(str_lit("avx512bw"), nullptr)) {
							features_enabled = false;
						}
					}
				} else if (build_context.metrics.arch == TargetArch_arm64 || build_context.metrics.arch == TargetArch_arm32) {
					// ARM/ARM64 feature checking - NEON is required for all table/swizzle ops
					if (!check_target_feature_is_enabled(str_lit("neon"), nullptr)) {
						features_enabled = false;
					}
				}

				if (features_enabled) {
					// Add target features to function attributes for LLVM instruction selection
					if (build_context.metrics.arch == TargetArch_amd64 || build_context.metrics.arch == TargetArch_i386) {
						// x86/x86-64 function attributes
						if (count == 16) {
							// SSE/SSSE3 for 128-bit vectors
							lb_add_target_features_to_proc(p->module, p->value, str_lit("+ssse3"));
							lb_add_attribute_to_proc_with_string(p->module, p->value, str_lit("min-legal-vector-width"), str_lit("128"));
						} else if (count == 32) {
							lb_add_target_features_to_proc(p->module, p->value, str_lit("+avx,+avx2,+ssse3"));
							lb_add_attribute_to_proc_with_string(p->module, p->value, str_lit("min-legal-vector-width"), str_lit("256"));
						} else if (count == 64) {
							lb_add_target_features_to_proc(p->module, p->value, str_lit("+avx,+avx2,+avx512f,+avx512bw,+ssse3"));
							lb_add_attribute_to_proc_with_string(p->module, p->value, str_lit("min-legal-vector-width"), str_lit("512"));
						}
					} else if (build_context.metrics.arch == TargetArch_arm64) {
						// ARM64 function attributes - enable NEON for swizzle instructions
						lb_add_target_features_to_proc(p->module, p->value, str_lit("+neon"));
						// Set appropriate vector width for multi-swizzle operations
						if (count >= 32) {
							lb_add_attribute_to_proc_with_string(p->module, p->value, str_lit("min-legal-vector-width"), str_lit("256"));
						}
					} else if (build_context.metrics.arch == TargetArch_arm32) {
						// ARM32 function attributes - enable NEON for swizzle instructions
						lb_add_target_features_to_proc(p->module, p->value, str_lit("+neon"));
					}

					// Handle ARM's multi-swizzle intrinsics by splitting the src vector.
					// tbl[N]/vtbl[N] only produce <16 x i8>/<8 x i8>, so we issue one call
					// per output chunk and concat the results.
					if ((build_context.metrics.arch == TargetArch_arm64 && count > 16) ||
					    (build_context.metrics.arch == TargetArch_arm32 && count > 8)) {
						bool is_arm64 = build_context.metrics.arch == TargetArch_arm64;
						i64 lane = is_arm64 ? 16 : 8;
						int num_tables = cast(int)(count / lane);
						GB_ASSERT_MSG(count % lane == 0, "ARM src size must be multiple of %lld bytes, got %lld bytes", lane, count);
						GB_ASSERT_MSG(num_tables <= 4, "ARM NEON supports maximum 4 tables, got %d tables for %lld-byte vector", num_tables, count);

						LLVMTypeRef i32_type = LLVMInt32TypeInContext(p->module->ctx);
						LLVMTypeRef i8_type  = LLVMInt8TypeInContext(p->module->ctx);
						LLVMTypeRef vN_type  = LLVMVectorType(i8_type, cast(unsigned)lane);

						// Split src/indices into N lane-sized chunks
						LLVMValueRef src_parts[4];
						LLVMValueRef idx_parts[4];
						for (int i = 0; i < num_tables; i++) {
							LLVMValueRef mask[16];
							for (int j = 0; j < lane; j++) {
								mask[j] = LLVMConstInt(i32_type, cast(unsigned)(i * lane + j), false);
							}
							LLVMValueRef shuffle_mask = LLVMConstVector(mask, cast(unsigned)lane);
							src_parts[i] = LLVMBuildShuffleVector(p->builder, src,     LLVMGetUndef(LLVMTypeOf(src)),     shuffle_mask, "");
							idx_parts[i] = LLVMBuildShuffleVector(p->builder, indices, LLVMGetUndef(LLVMTypeOf(indices)), shuffle_mask, "");
						}

						// One tbl/vtbl call per output chunk; same N tables, different indices.
						// ARM64 tbl[N] is overloaded on result type; ARM32 vtbl[N] has fixed <8 x i8>.
						LLVMTypeRef overload_types[1] = { vN_type };
						LLVMTypeRef *overloads_arg = is_arm64 ? overload_types : nullptr;
						unsigned overloads_count   = is_arm64 ? 1 : 0;
						LLVMValueRef out_parts[4];
						for (int c = 0; c < num_tables; c++) {
							LLVMValueRef args[5];
							for (int i = 0; i < num_tables; i++) args[i] = src_parts[i];
							args[num_tables] = idx_parts[c];
							out_parts[c] = lb_call_intrinsic(p, intrinsic_name, args, num_tables + 1, overloads_arg, overloads_count);
						}

						// Concat out_parts[0..num_tables) into <count x i8> by pair-wise
						// shufflevector. shufflevector requires equal-sized operands, so we
						// pad the right-hand chunk to acc_size with undef on each step.
						LLVMValueRef acc = out_parts[0];
						i64 acc_size = lane;
						for (int c = 1; c < num_tables; c++) {
							LLVMValueRef rhs = out_parts[c];
							if (acc_size > lane) {
								LLVMValueRef pad[64];
								for (i64 k = 0; k < acc_size; k++) {
									pad[k] = (k < lane) ? LLVMConstInt(i32_type, cast(unsigned)k, false) : LLVMGetUndef(i32_type);
								}
								rhs = LLVMBuildShuffleVector(p->builder, rhs, LLVMGetUndef(LLVMTypeOf(rhs)), LLVMConstVector(pad, cast(unsigned)acc_size), "");
							}
							i64 new_size = acc_size + lane;
							LLVMValueRef concat[64];
							for (i64 k = 0; k < acc_size; k++) concat[k]            = LLVMConstInt(i32_type, cast(unsigned)k,            false);
							for (i64 k = 0; k < lane;     k++) concat[acc_size + k] = LLVMConstInt(i32_type, cast(unsigned)(acc_size+k), false);
							acc = LLVMBuildShuffleVector(p->builder, acc, rhs, LLVMConstVector(concat, cast(unsigned)new_size), "");
							acc_size = new_size;
						}
						res.value = acc;
					} else {
						// Single runtime swizzle case (x86, WebAssembly, ARM single-table)
						LLVMValueRef args[2] = { src, indices };
						if (build_context.metrics.arch == TargetArch_arm64) {
							// ARM64 tbl1 is overloaded on result type; others are fixed
							LLVMTypeRef overload_types[1] = { LLVMTypeOf(indices) };
							res.value = lb_call_intrinsic(p, intrinsic_name, args, gb_count_of(args), overload_types, 1);
						} else {
							res.value = lb_call_intrinsic(p, intrinsic_name, args, gb_count_of(args), nullptr, 0);
						}
					}
					return res;
				} else {
					// Features not enabled, fall back to emulation
					use_hardware_runtime_swizzle = false;
				}
			}

			// Fallback: Emulate with extracts and inserts for all element sizes
			GB_ASSERT(count > 0 && count <= 64); // Sanity check

			LLVMValueRef *values = gb_alloc_array(temporary_allocator(), LLVMValueRef, count);
			LLVMTypeRef i32_type = LLVMInt32TypeInContext(p->module->ctx);
			LLVMTypeRef elem_llvm_type = lb_type(p->module, elem_type);

			// Calculate mask based on element size and vector count
			i64 max_index = count - 1;
			LLVMValueRef index_mask;

			if (elem_size == 1) {
				// 8-bit: mask to src size (like pshufb behavior)
				index_mask = LLVMConstInt(elem_llvm_type, max_index, false);
			} else if (elem_size == 2) {
				// 16-bit: mask to src size
				index_mask = LLVMConstInt(elem_llvm_type, max_index, false);
			} else if (elem_size == 4) {
				// 32-bit: mask to src size
				index_mask = LLVMConstInt(elem_llvm_type, max_index, false);
			} else {
				// 64-bit: mask to src size
				index_mask = LLVMConstInt(elem_llvm_type, max_index, false);
			}

			for (i64 i = 0; i < count; i++) {
				LLVMValueRef idx_i = LLVMConstInt(i32_type, cast(unsigned)i, false);
				LLVMValueRef index_elem = LLVMBuildExtractElement(p->builder, indices, idx_i, "");

				// Mask index to valid range
				LLVMValueRef masked_index = LLVMBuildAnd(p->builder, index_elem, index_mask, "");

				// Convert to i32 for extractelement
				LLVMValueRef index_i32;
				if (LLVMGetIntTypeWidth(LLVMTypeOf(masked_index)) < 32) {
					index_i32 = LLVMBuildZExt(p->builder, masked_index, i32_type, "");
				} else if (LLVMGetIntTypeWidth(LLVMTypeOf(masked_index)) > 32) {
					index_i32 = LLVMBuildTrunc(p->builder, masked_index, i32_type, "");
				} else {
					index_i32 = masked_index;
				}

				values[i] = LLVMBuildExtractElement(p->builder, src, index_i32, "");
			}

			// Build result vector
			res.value = LLVMGetUndef(LLVMTypeOf(src));
			for (i64 i = 0; i < count; i++) {
				LLVMValueRef idx_i = LLVMConstInt(i32_type, cast(unsigned)i, false);
				res.value = LLVMBuildInsertElement(p->builder, res.value, values[i], idx_i, "");
			}
			return res;
		}


	case BuiltinProc_simd_sums_of_n:
		{
			TEMPORARY_ALLOCATOR_GUARD();

			Type *vt = base_type(arg0.type);
			GB_ASSERT(vt->kind == Type_SimdVector);
			bool is_float = is_type_float(vt->SimdVector.elem);
			LLVMTypeRef llvm_elem = lb_type(m, elem);

			LLVMValueRef val = arg0.value;
			LLVMTypeRef llvm_u32 = lb_type(m, t_u32);

			u64 max_count = cast(u64)vt->SimdVector.count;

			GB_ASSERT(ce->args[1]->tav.mode == Addressing_Constant);
			u64 n = exact_value_to_u64(ce->args[1]->tav.value());
			GB_ASSERT(max_count >= n);
			GB_ASSERT(max_count % n == 0);

			u64 new_size = max_count / n;

			if (max_count == n) {
				LLVMValueRef args[2] = {};
				isize args_count = 0;

				char const *name = nullptr;
				if (is_float) {
					name = "llvm.vector.reduce.fadd";
					args[args_count++] = LLVMConstReal(llvm_elem, 0.0);
				} else {
					name = "llvm.vector.reduce.add";
				}

				args[args_count++] = arg0.value;

				LLVMTypeRef types[1] = {lb_type(p->module, arg0.type)};
				res.value = lb_call_intrinsic(p, name, args, cast(unsigned)args_count, types, gb_count_of(types));
				return res;
			} else if (n == 2) {
				LLVMValueRef *left_vals  = gb_alloc_array(temporary_allocator(), LLVMValueRef, new_size);
				LLVMValueRef *right_vals = gb_alloc_array(temporary_allocator(), LLVMValueRef, new_size);
				for (u64 i = 0; i < new_size; i++) {
					left_vals[i]  = LLVMConstInt(llvm_u32, 2*i,   false);
					right_vals[i] = LLVMConstInt(llvm_u32, 2*i+1, false);
				}
				LLVMValueRef left_indices  = LLVMConstVector(left_vals,  cast(unsigned)new_size);
				LLVMValueRef right_indices = LLVMConstVector(right_vals, cast(unsigned)new_size);

				LLVMValueRef left  = LLVMBuildShuffleVector(p->builder, val, val, left_indices, "");
				LLVMValueRef right = LLVMBuildShuffleVector(p->builder, val, val, right_indices, "");

				if (is_float) {
					res.value = LLVMBuildFAdd(p->builder, left, right, "");
				} else {
					res.value = LLVMBuildAdd(p->builder, left, right, "");
				}
			} else {
				LLVMValueRef *shuffled   = gb_alloc_array(temporary_allocator(), LLVMValueRef, new_size);
				LLVMValueRef *reductions = gb_alloc_array(temporary_allocator(), LLVMValueRef, new_size);

				for (u64 i = 0; i < new_size; i++) {
					u64 offset = i*n;
					LLVMValueRef *index_vals = gb_alloc_array(temporary_allocator(), LLVMValueRef, n);
					for (u64 j = 0; j < n; j++) {
						index_vals[j] = LLVMConstInt(llvm_u32, offset+j, false);
					}

					LLVMValueRef indices  = LLVMConstVector(index_vals, cast(unsigned)n);
					shuffled[i] = LLVMBuildShuffleVector(p->builder, val, val, indices, "");
				}
				for (u64 i = 0; i < new_size; i++) {
					LLVMValueRef args[2] = {};
					isize args_count = 0;

					char const *name = nullptr;
					if (is_float) {
						name = "llvm.vector.reduce.fadd";
						args[args_count++] = LLVMConstReal(llvm_elem, 0.0);
					} else {
						name = "llvm.vector.reduce.add";
					}

					args[args_count++] = shuffled[i];

					LLVMTypeRef this_simd_type = LLVMVectorType(llvm_elem, cast(unsigned)n);
					LLVMTypeRef types[1] = {this_simd_type};
					reductions[i] = lb_call_intrinsic(p, name, args, cast(unsigned)args_count, types, gb_count_of(types));
				}

				res.value = LLVMConstNull(LLVMVectorType(llvm_elem, cast(unsigned)new_size));
				for (u64 i = 0; i < new_size; i++) {
					LLVMValueRef idx = LLVMConstInt(llvm_u32, i, false);
					res.value = LLVMBuildInsertElement(p->builder, res.value, reductions[i], idx, "");
				}
			}

			return res;

		} break;

	case BuiltinProc_simd_pairwise_add:
	case BuiltinProc_simd_pairwise_sub:
		if (is_float) {
			switch (builtin_id) {
			case BuiltinProc_simd_pairwise_add: op_code = LLVMFAdd; break;
			case BuiltinProc_simd_pairwise_sub: op_code = LLVMFSub; break;
			}
		} else {
			switch (builtin_id) {
			case BuiltinProc_simd_pairwise_add: op_code = LLVMAdd; break;
			case BuiltinProc_simd_pairwise_sub: op_code = LLVMSub; break;
			}
		}
		if (op_code) {
			LLVMValueRef a = arg0.value;
			LLVMValueRef b = arg1.value;

			unsigned count = LLVMGetVectorSize(LLVMTypeOf(a));

			LLVMValueRef *evens = gb_alloc_array(temporary_allocator(), LLVMValueRef, count);
			LLVMValueRef *odds = gb_alloc_array(temporary_allocator(), LLVMValueRef, count);
			LLVMTypeRef llvm_u32 = lb_type(m, t_u32);
			for (unsigned i = 0; i < count; i++) {
				evens[i] = LLVMConstInt(llvm_u32, 2*i, false);
				odds[i]  = LLVMConstInt(llvm_u32, 2*i + 1, false);
			}

			LLVMValueRef x = LLVMBuildShuffleVector(p->builder, a, b, LLVMConstVector(evens, count), "");
			LLVMValueRef y = LLVMBuildShuffleVector(p->builder, a, b, LLVMConstVector(odds,  count), "");

			res.value = LLVMBuildBinOp(p->builder, op_code, x, y, "");
			return res;
		}
		break;

	case BuiltinProc_simd_ceil:
	case BuiltinProc_simd_floor:
	case BuiltinProc_simd_trunc:
	case BuiltinProc_simd_nearest:
		{
			char const *name = nullptr;
			switch (builtin_id) {
			case BuiltinProc_simd_ceil:    name = "llvm.ceil"; break;
			case BuiltinProc_simd_floor:   name = "llvm.floor"; break;
			case BuiltinProc_simd_trunc:   name = "llvm.trunc"; break;
			case BuiltinProc_simd_nearest: name = "llvm.nearbyint"; break;
			}

			LLVMTypeRef types[1] = { lb_type(p->module, arg0.type) };
			LLVMValueRef args[1] = { arg0.value };

			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			return res;
		}


	case BuiltinProc_simd_approx_recip:
		{
			Type *vt = base_type(arg0.type);
			GB_ASSERT(is_type_simd_vector(vt));

			LLVMValueRef val = arg0.value;
			i64 count = vt->SimdVector.count;
			Type *elem = base_type(vt->SimdVector.elem);

			char const *intrinsic_name = nullptr;
			unsigned default_width = 0;
			LLVMValueRef *extra_args = nullptr;
			unsigned extra_args_count = 0;

			String features_to_enable = {};
			String min_legal_vector_width = {};

			// TODO(bill): Good optimizations for more than SSE
			// e.g. AVX, ARM64, etc
			if ((build_context.metrics.arch == TargetArch_i386 || build_context.metrics.arch == TargetArch_amd64)) {
				if (are_types_identical(elem, t_f32)) {
					intrinsic_name = "llvm.x86.sse.rcp.ps";
					default_width = 4;

					if (count >= 8) {
						if (check_target_feature_is_enabled(str_lit("avx"), nullptr)) {
							intrinsic_name = "llvm.x86.avx.rcp.ps.256";
							default_width = 8;
						}
					}

					if (count >= 16) {
						if (check_target_feature_is_enabled(str_lit("avx512vl"), nullptr)) {
							features_to_enable = str_lit("+avx512f,+evex512");
							min_legal_vector_width = str_lit("512");

							intrinsic_name = "llvm.x86.avx512.rcp14.ps.512";
							default_width = 16;

							extra_args_count = 2;
							extra_args = gb_alloc_array(temporary_allocator(), LLVMValueRef, extra_args_count);

							extra_args[0] = LLVMGetUndef(LLVMVectorType(lb_type(p->module, t_f32), 16));
							extra_args[1] = LLVMConstInt(lb_type(p->module, t_i16), (1u<<16) - 1, true);
						}
					}
				}
			}


			if (lb_llvm_simd_bulk_op_unary(p, arg0, &res.value, intrinsic_name, default_width, extra_args, extra_args_count)) {
				if (features_to_enable.len > 0)     lb_add_target_features_to_proc(p->module, p->value, features_to_enable);
				if (min_legal_vector_width.len > 0) lb_add_attribute_to_proc_with_string(p->module, p->value, str_lit("min-legal-vector-width"), min_legal_vector_width);

				return res;
			}

			LLVMValueRef one = lb_const_value(p->module, vt->SimdVector.elem, exact_value_float(1)).value;
			LLVMValueRef *ones = gb_alloc_array(temporary_allocator(), LLVMValueRef, count);
			for (i64 i = 0; i < count; i++) {
				ones[i] = one;
			}
			LLVMValueRef one_vector = LLVMConstVector(ones, cast(unsigned)count);
			res.value = LLVMBuildFDiv(p->builder, one_vector, val, "");
			return res;
		}

	case BuiltinProc_simd_approx_recip_sqrt:
		{
			auto const_broadcast_vector_float = [](lbProcedure *p, Type *elem_type, i64 count, f64 elem) -> LLVMValueRef {
				LLVMValueRef val = lb_const_value(p->module, elem_type, exact_value_float(elem)).value;
				return llvm_vector_broadcast(p, val, cast(unsigned)count);
			};
			auto const_broadcast_vector_unsigned = [](lbProcedure *p, Type *elem_type, i64 count, u64 elem) -> LLVMValueRef {
				LLVMValueRef val = lb_const_value(p->module, elem_type, exact_value_u64(elem)).value;
				return llvm_vector_broadcast(p, val, cast(unsigned)count);
			};


			Type *vt = base_type(arg0.type);
			GB_ASSERT(is_type_simd_vector(vt));
			Type *elem = base_type(vt->SimdVector.elem);
			LLVMValueRef val = arg0.value;
			i64 count = vt->SimdVector.count;

			char const *intrinsic_name = nullptr;
			unsigned default_width = 0;
			LLVMValueRef *extra_args = nullptr;
			unsigned extra_args_count = 0;

			String features_to_enable = {};
			String min_legal_vector_width = {};

			// TODO(bill): Good optimizations for more than SSE
			// e.g. AVX, ARM64, etc
			if ((build_context.metrics.arch == TargetArch_i386 || build_context.metrics.arch == TargetArch_amd64)) {
				if (are_types_identical(elem, t_f32)) {
					intrinsic_name = "llvm.x86.sse.rsqrt.ps";
					default_width = 4;

					if (count >= 8) {
						if (check_target_feature_is_enabled(str_lit("avx"), nullptr)) {
							intrinsic_name = "llvm.x86.avx.rsqrt.ps.256";
							default_width = 8;
						}
					}
					if (count >= 16) {
						if (check_target_feature_is_enabled(str_lit("avx512vl"), nullptr)) {
							features_to_enable = str_lit("+avx512f,+evex512");
							min_legal_vector_width = str_lit("512");

							intrinsic_name = "llvm.x86.avx512.rsqrt14.ps.512";
							default_width = 16;

							extra_args_count = 2;
							extra_args = gb_alloc_array(temporary_allocator(), LLVMValueRef, extra_args_count);

							extra_args[0] = LLVMGetUndef(LLVMVectorType(lb_type(p->module, t_f32), 16));
							extra_args[1] = LLVMConstInt(lb_type(p->module, t_i16), (1u<<16) - 1, true);
						}
					}
				}
			}

			if (lb_llvm_simd_bulk_op_unary(p, arg0, &res.value, intrinsic_name, default_width, extra_args, extra_args_count)) {
				if (features_to_enable.len > 0)     lb_add_target_features_to_proc(p->module, p->value, features_to_enable);
				if (min_legal_vector_width.len > 0) lb_add_attribute_to_proc_with_string(p->module, p->value, str_lit("min-legal-vector-width"), min_legal_vector_width);

				return res;
			}

			if (are_types_identical(elem, t_f64)) {
				LLVMValueRef half = const_broadcast_vector_float(p, elem, count, 0.5);
				LLVMValueRef three_halfs = const_broadcast_vector_float(p, elem, count, 1.5);
				LLVMValueRef unsigned_one_vector = const_broadcast_vector_unsigned(p, t_u64, count, 1);

				LLVMValueRef half_val = LLVMBuildFMul(p->builder, val, half, "");

				// Initial Guess based on log2(f)
				LLVMValueRef magic = const_broadcast_vector_unsigned(p, t_u64, count, 0x5FE6EB50C7B537A9ull);

				// i = (transmute(u64)val >> 1)
				LLVMValueRef i = LLVMBuildBitCast(p->builder, val, LLVMTypeOf(magic), "");
				i = LLVMBuildLShr(p->builder, i, unsigned_one_vector, "");

				// magic - (transmute(u64)val - i)
				// what the fuck?
				LLVMValueRef guess = LLVMBuildSub(p->builder, magic, i, "");

				guess = LLVMBuildBitCast(p->builder, guess, LLVMTypeOf(val), "");


				// Newton-Raphson Iteration
				// guess = guess * (-(half_val * guess) * guess + 1.5)
				for (isize i = 0; i < 1; i++) {
					LLVMValueRef half_guess = LLVMBuildFMul(p->builder, half_val, guess, "");
					half_guess = LLVMBuildFNeg(p->builder, half_guess, "");

					LLVMValueRef nma = nullptr; // -(half_val * guess) * guess + 1.5
					{
						char const *name = "llvm.fma";
						LLVMTypeRef types[1] = {lb_type(p->module, vt)};
						LLVMValueRef args[3] = { half_guess, guess, three_halfs };
						nma = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
					}

					// guess = guess * nma
					guess = LLVMBuildFMul(p->builder, guess, nma, "");
				}

				res.value = guess;
				return res;
			} else {

				char const *name = "llvm.sqrt";
				LLVMTypeRef types[1] = {lb_type(p->module, vt)};
				LLVMValueRef args[1] = { val };
				res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));

				LLVMValueRef one_vector = const_broadcast_vector_float(p, elem, count, 1.0);
				res.value = LLVMBuildFDiv(p->builder, one_vector, res.value, "");
				return res;
			}
		}


	case BuiltinProc_simd_lanes_reverse:
		{
			i64 count = get_array_type_count(arg0.type);
			LLVMValueRef *values = gb_alloc_array(temporary_allocator(), LLVMValueRef, count);
			LLVMTypeRef llvm_u32 = lb_type(m, t_u32);
			for (i64 i = 0; i < count; i++) {
				values[i] = LLVMConstInt(llvm_u32, count-1-i, false);
			}
			LLVMValueRef mask = LLVMConstVector(values, cast(unsigned)count);

			LLVMValueRef v = arg0.value;
			res.value = LLVMBuildShuffleVector(p->builder, v, v, mask, "");
			return res;
		}

	case BuiltinProc_simd_lanes_rotate_left:
	case BuiltinProc_simd_lanes_rotate_right:
		{

			i64 count = get_array_type_count(arg0.type);
			GB_ASSERT(is_power_of_two(count));
			BigInt bi_count = {};
			big_int_from_i64(&bi_count, count);

			ExactValue val = exact_value_to_integer(ce->args[1]->tav.value());
			GB_ASSERT(val.kind == ExactValue_Integer);
			BigInt *bi = &val.value_integer;
			if (builtin_id == BuiltinProc_simd_lanes_rotate_right) {
				big_int_neg(bi, bi);
			}
			big_int_rem(bi, bi, &bi_count);
			big_int_dealloc(&bi_count);

			i64 left = big_int_to_i64(bi);

			LLVMValueRef *values = gb_alloc_array(temporary_allocator(), LLVMValueRef, count);
			LLVMTypeRef llvm_u32 = lb_type(m, t_u32);
			for (i64 i = 0; i < count; i++) {
				u64 idx = cast(u64)(i+left) & cast(u64)(count-1);
				values[i] = LLVMConstInt(llvm_u32, idx, false);
			}
			LLVMValueRef mask = LLVMConstVector(values, cast(unsigned)count);

			LLVMValueRef v = arg0.value;
			res.value = LLVMBuildShuffleVector(p->builder, v, v, mask, "");
			return res;
		}

	case BuiltinProc_simd_lanes_shift_left:
	case BuiltinProc_simd_lanes_shift_right:
		{
			i64 count = get_array_type_count(arg0.type);

			ExactValue val = exact_value_to_integer(ce->args[1]->tav.value());
			GB_ASSERT(val.kind == ExactValue_Integer);
			GB_ASSERT(!big_int_is_neg(&val.value_integer));
			BigInt bi_count = {};
			big_int_from_i64(&bi_count, count);
			bool all_out = big_int_cmp(&val.value_integer, &bi_count) >= 0;
			big_int_dealloc(&bi_count);

			LLVMValueRef zero = lb_const_nil(m, arg0.type).value;
			if (all_out) {
				res.value = zero;
				return res;
			}
			i64 offset = big_int_to_i64(&val.value_integer);
			if (offset == 0) {
				res.value = arg0.value;
				return res;
			}
			if (builtin_id == BuiltinProc_simd_lanes_shift_right) {
				offset = -offset;
			}

			LLVMValueRef *values = gb_alloc_array(temporary_allocator(), LLVMValueRef, count);
			LLVMTypeRef llvm_u32 = lb_type(m, t_u32);
			for (i64 i = 0; i < count; i++) {
				i64 idx = i+offset;
				if (idx < 0 || idx >= count) {
					idx = count;
				}
				values[i] = LLVMConstInt(llvm_u32, cast(u64)idx, false);
			}
			LLVMValueRef mask = LLVMConstVector(values, cast(unsigned)count);

			res.value = LLVMBuildShuffleVector(p->builder, arg0.value, zero, mask, "");
			return res;
		}


	case BuiltinProc_simd_saturating_add:
	case BuiltinProc_simd_saturating_sub:
		{
			char const *name = nullptr;
			switch (builtin_id) {
			case BuiltinProc_simd_saturating_add: name = is_signed ? "llvm.sadd.sat" : "llvm.uadd.sat"; break;
			case BuiltinProc_simd_saturating_sub: name = is_signed ? "llvm.ssub.sat" : "llvm.usub.sat"; break;
			}

			LLVMTypeRef types[1] = {lb_type(p->module, arg0.type)};

			LLVMValueRef args[2] = { arg0.value, arg1.value };

			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			return res;
		}

	case BuiltinProc_simd_clamp:
		{
			LLVMValueRef v = arg0.value;
			LLVMValueRef min = arg1.value;
			LLVMValueRef max = arg2.value;

			if (is_float) {
				v = LLVMBuildSelect(p->builder, LLVMBuildFCmp(p->builder, LLVMRealOLT, v, min, ""), min, v, "");
				res.value = LLVMBuildSelect(p->builder, LLVMBuildFCmp(p->builder, LLVMRealOGT, v, max, ""), max, v, "");
			} else if (is_signed) {
				v = LLVMBuildSelect(p->builder, LLVMBuildICmp(p->builder, LLVMIntSLT, v, min, ""), min, v, "");
				res.value = LLVMBuildSelect(p->builder, LLVMBuildICmp(p->builder, LLVMIntSGT, v, max, ""), max, v, "");
			} else {
				v = LLVMBuildSelect(p->builder, LLVMBuildICmp(p->builder, LLVMIntULT, v, min, ""), min, v, "");
				res.value = LLVMBuildSelect(p->builder, LLVMBuildICmp(p->builder, LLVMIntUGT, v, max, ""), max, v, "");
			}
			return res;
		}

	case BuiltinProc_simd_to_bits:
	case BuiltinProc_simd_to_bits_signed:
		{
			res.value = LLVMBuildBitCast(p->builder, arg0.value, lb_type(m, tv.type), "");
			return res;
		}


	case BuiltinProc_simd_gather:
	case BuiltinProc_simd_scatter:
	case BuiltinProc_simd_masked_load:
	case BuiltinProc_simd_masked_store:
	case BuiltinProc_simd_masked_expand_load:
	case BuiltinProc_simd_masked_compress_store:
		{
			LLVMValueRef ptr = arg0.value;
			LLVMValueRef val = arg1.value;
			LLVMValueRef mask = arg2.value;

			unsigned count = cast(unsigned)get_array_type_count(arg1.type);

			LLVMTypeRef mask_type = LLVMVectorType(LLVMInt1TypeInContext(p->module->ctx), count);
			mask = LLVMBuildTrunc(p->builder, mask, mask_type, "");

			char const *name = nullptr;
			switch (builtin_id) {
			case BuiltinProc_simd_gather:                name = "llvm.masked.gather";        break;
			case BuiltinProc_simd_scatter:               name = "llvm.masked.scatter";       break;
			case BuiltinProc_simd_masked_load:           name = "llvm.masked.load";          break;
			case BuiltinProc_simd_masked_store:          name = "llvm.masked.store";         break;
			case BuiltinProc_simd_masked_expand_load:    name = "llvm.masked.expandload";    break;
			case BuiltinProc_simd_masked_compress_store: name = "llvm.masked.compressstore"; break;
			}
			unsigned type_count = 2;
			LLVMTypeRef types[2] = {
				lb_type(p->module, arg1.type),
				lb_type(p->module, arg0.type)
			};

			auto alignment = cast(unsigned long long)type_align_of(base_array_type(arg1.type));
			LLVMValueRef align = LLVMConstInt(LLVMInt32TypeInContext(p->module->ctx), alignment, false);

			i32 align_idx = -1;

			unsigned arg_count = 4;
			LLVMValueRef args[4] = {};
			switch (builtin_id) {
			case BuiltinProc_simd_masked_load:
				types[1] = lb_type(p->module, t_rawptr);
				/*fallthrough*/
			case BuiltinProc_simd_gather:
				if (LLVM_VERSION_MAJOR >= 22) {
					arg_count = 3;
					args[0] = ptr; align_idx = 1;
					args[1] = mask;
					args[2] = val;
				} else {
					args[0] = ptr;
					args[1] = align;
					args[2] = mask;
					args[3] = val;
				}
				break;

			case BuiltinProc_simd_masked_store:
				types[1] = lb_type(p->module, t_rawptr);
				/*fallthrough*/
			case BuiltinProc_simd_scatter:
				if (LLVM_VERSION_MAJOR >= 22) {
					arg_count = 3;
					args[0] = val;
					args[1] = ptr; align_idx = 2;
					args[2] = mask;
				} else {
					args[0] = val;
					args[1] = ptr;
					args[2] = align;
					args[3] = mask;
				}
				break;

			case BuiltinProc_simd_masked_expand_load:
				arg_count = 3;
				type_count = 1;
				args[0] = ptr;
				args[1] = mask;
				args[2] = val;
				break;

			case BuiltinProc_simd_masked_compress_store:
				arg_count = 3;
				type_count = 1;
				args[0] = val;
				args[1] = ptr;
				args[2] = mask;
				break;
			}

			res.value = lb_call_intrinsic(p, name, args, arg_count, types, type_count);
			if (align_idx >= 0) {
				LLVMAttributeRef align_attr = lb_create_enum_attribute(p->module->ctx, "align", alignment);
				LLVMAddCallSiteAttribute(res.value, align_idx, align_attr);
			}
			return res;

		}
	}
	GB_PANIC("Unhandled simd intrinsic: '%.*s'", LIT(builtin_procs[builtin_id].name));

	return {};
}


// The arm64 targets with the AAPCS64 struct va_list, see t_c_va_list in checker.cpp
gb_internal bool lb_is_aapcs64_va_list(void) {
	if (build_context.metrics.arch != TargetArch_arm64) {
		return false;
	}
	switch (build_context.metrics.os) {
	case TargetOs_freestanding:
	case TargetOs_linux:
	case TargetOs_freebsd:
	case TargetOs_netbsd:
	case TargetOs_openbsd:
		return true;
	}
	return false;
}

// LLVM's va_arg instruction only knows the Darwin char* va_list, so the AAPCS64 struct
// form is walked by hand here, the same way clang does it (AAPCS64 section B.4).
gb_internal lbValue lb_emit_aapcs64_va_arg(lbProcedure *p, lbValue list, Type *type) {
	lbModule *m = p->module;
	i64 size  = type_size_of(type);
	i64 align = type_align_of(type);
	bool is_fp = is_type_float(type);
	// composites over 16 bytes are passed as a pointer to a copy
	bool is_indirect = !is_fp && size > 16;
	if (is_indirect) {
		size  = 8;
		align = 8;
	}
	i64 reg_size   = is_fp ? 16 : align_formula(size, 8);
	i64 stack_size = align_formula(size, 8);

	lbValue zero         = lb_const_int(m, t_i32, 0);
	lbValue stack_ptr    = lb_emit_struct_ep(p, list, 0);
	lbValue reg_top_ptr  = lb_emit_struct_ep(p, list, is_fp ? 2 : 1);
	lbValue reg_offs_ptr = lb_emit_struct_ep(p, list, is_fp ? 4 : 3);

	lbBlock *maybe_reg = lb_create_block(p, "va_arg.maybe_reg");
	lbBlock *in_reg    = lb_create_block(p, "va_arg.in_reg");
	lbBlock *on_stack  = lb_create_block(p, "va_arg.on_stack");
	lbBlock *done      = lb_create_block(p, "va_arg.done");

	// a non-negative offset means the registers of this class are used up
	lbValue reg_offs = lb_emit_load(p, reg_offs_ptr);
	lb_emit_if(p, lb_emit_comp(p, Token_GtEq, reg_offs, zero), on_stack, maybe_reg);

	lb_start_block(p, maybe_reg);
	if (!is_fp && align > 8) {
		// a 16-byte aligned value starts in an even-numbered register
		reg_offs = lb_emit_arith(p, Token_Add, reg_offs, lb_const_int(m, t_i32, align-1), t_i32);
		reg_offs = lb_emit_arith(p, Token_And, reg_offs, lb_const_int(m, t_i32, cast(u64)-align), t_i32);
	}
	lbValue next_offs = lb_emit_arith(p, Token_Add, reg_offs, lb_const_int(m, t_i32, reg_size), t_i32);
	lb_emit_store(p, reg_offs_ptr, next_offs);
	lb_emit_if(p, lb_emit_comp(p, Token_LtEq, next_offs, zero), in_reg, on_stack);

	lb_start_block(p, in_reg);
	lbValue reg_top  = lb_emit_conv(p, lb_emit_load(p, reg_top_ptr), t_u8_ptr);
	lbValue reg_addr = lb_emit_ptr_offset(p, reg_top, reg_offs);
	lb_emit_jump(p, done);

	lb_start_block(p, on_stack);
	lbValue stack = lb_emit_conv(p, lb_emit_load(p, stack_ptr), t_uintptr);
	if (align > 8) {
		stack = lb_emit_arith(p, Token_Add, stack, lb_const_int(m, t_uintptr, align-1), t_uintptr);
		stack = lb_emit_arith(p, Token_And, stack, lb_const_int(m, t_uintptr, cast(u64)-align), t_uintptr);
	}
	lbValue stack_addr = lb_emit_conv(p, stack, t_u8_ptr);
	lbValue next_stack = lb_emit_arith(p, Token_Add, stack, lb_const_int(m, t_uintptr, stack_size), t_uintptr);
	lb_emit_store(p, stack_ptr, lb_emit_conv(p, next_stack, t_rawptr));
	lb_emit_jump(p, done);

	lb_start_block(p, done);
	LLVMValueRef addr = LLVMBuildPhi(p->builder, lb_type(m, t_u8_ptr), "");
	LLVMValueRef      incoming_values[2] = {reg_addr.value, stack_addr.value};
	LLVMBasicBlockRef incoming_blocks[2] = {in_reg->block, on_stack->block};
	LLVMAddIncoming(addr, incoming_values, incoming_blocks, 2);

	lbValue arg_ptr = {};
	arg_ptr.value = addr;
	arg_ptr.type  = alloc_type_pointer(type);
	if (is_indirect) {
		lbValue indirect_ptr = {};
		indirect_ptr.value = addr;
		indirect_ptr.type  = alloc_type_pointer(t_rawptr);
		arg_ptr = lb_emit_conv(p, lb_emit_load(p, indirect_ptr), arg_ptr.type);
	}
	return lb_emit_load(p, arg_ptr);
}

gb_internal lbValue lb_emit_i386_va_arg(lbProcedure *p, lbValue list, Type *type) {
	lbModule *m = p->module;
	i64 slot_size = align_formula(type_size_of(type), 4);

	lbValue ap_ptr = lb_emit_conv(p, list, alloc_type_pointer(t_uintptr));
	lbValue ap = lb_emit_load(p, ap_ptr);
	lbValue next_ap = lb_emit_arith(p, Token_Add, ap, lb_const_int(m, t_uintptr, slot_size), t_uintptr);
	lb_emit_store(p, ap_ptr, next_ap);

	lbValue arg_ptr = lb_emit_conv(p, ap, alloc_type_pointer(type));
	lbValue value = {};
	value.type  = type;
	value.value = LLVMBuildLoad2(p->builder, lb_type(m, type), arg_ptr.value, "");
	LLVMSetAlignment(value.value, 4);
	return value;
}

gb_internal lbValue lb_build_builtin_proc(lbProcedure *p, Ast *expr, TypeAndValue const &tv, BuiltinProcId id) {
	ast_node(ce, CallExpr, expr);

	if (BuiltinProc__simd_begin < id && id < BuiltinProc__simd_end) {
		return lb_build_builtin_simd_proc(p, expr, tv, id);
	}

	switch (id) {
	case BuiltinProc_DIRECTIVE: {
		ast_node(bd, BasicDirective, ce->proc);
		String name = bd->name.string;
		if (name == "location") {
			String procedure = {};
			if (p->entity != nullptr) {
				procedure = p->entity->token.string;
			}
			TokenPos pos = ast_token(ce->proc).pos;
			if (ce->args.count > 0) {
				Ast *ident = unselector_expr(ce->args[0]);
				GB_ASSERT(ident->kind == Ast_Ident);
				Entity *e = entity_of_node(ident);
				GB_ASSERT(e != nullptr);

				DeclInfo *parent_proc_decl = e->parent_proc_decl.load(std::memory_order_relaxed);
				if (parent_proc_decl != nullptr &&
				    parent_proc_decl->entity != nullptr) {
					procedure = parent_proc_decl->entity.load()->token.string;
				} else {
					procedure = str_lit("");
				}
				pos = e->token.pos;

			}
			return lb_emit_source_code_location_as_global(p, procedure, pos);
		} else if (name == "load_directory") {
			lbModule *m = p->module;
			TEMPORARY_ALLOCATOR_GUARD();
			LoadDirectoryCache *cache = map_must_get(&m->info->load_directory_map, expr);
			isize count = cache->files.count;

			LLVMValueRef *elements = gb_alloc_array(temporary_allocator(), LLVMValueRef, count);
			for_array(i, cache->files) {
				LoadFileCache *file = cache->files[i];

				String file_name = filename_without_directory(file->path);

				LLVMValueRef values[2] = {};
				values[0] = lb_const_string(m, file_name).value;
				values[1] = lb_const_value(m, t_u8_slice, exact_value_string(file->data)).value;
				LLVMValueRef element = llvm_const_named_struct(m, t_load_directory_file, values, gb_count_of(values));
				elements[i] = element;
			}

			LLVMValueRef backing_array = llvm_const_array(m, lb_type(m, t_load_directory_file), elements, count);

			Type *array_type = alloc_type_array(t_load_directory_file, count);
			lbAddr backing_array_addr = lb_add_global_generated_from_procedure(p, array_type, {backing_array, array_type});
			lb_make_global_private_const(backing_array_addr);

			LLVMValueRef backing_array_ptr = backing_array_addr.addr.value;
			backing_array_ptr = LLVMConstPointerCast(backing_array_ptr, lb_type(m, t_load_directory_file_ptr));

			LLVMValueRef const_slice = llvm_const_slice_internal(m, backing_array_ptr, LLVMConstInt(lb_type(m, t_int), count, false));

			lbAddr addr = lb_add_global_generated_from_procedure(p, tv.type, {const_slice, t_load_directory_file_slice});
			lb_make_global_private_const(addr);

			return lb_addr_load(p, addr);
		} else {
			GB_PANIC("UNKNOWN DIRECTIVE: %.*s", LIT(name));
		}
	}

	case BuiltinProc_type_info_of: {
		Ast *arg = ce->args[0];
		TypeAndValue tav = type_and_value_of_expr(arg);
		if (tav.mode == Addressing_Type) {
			Type *t = default_type(type_of_expr(arg));
			return lb_type_info(p, t);
		}
		GB_ASSERT(is_type_typeid(tav.type));

		auto args = array_make<lbValue>(permanent_allocator(), 1);
		args[0] = lb_build_expr(p, arg);
		return lb_emit_runtime_call(p, "__type_info_of", args);
	}

	case BuiltinProc_typeid_of: {
		Ast *arg = ce->args[0];
		TypeAndValue tav = type_and_value_of_expr(arg);
		GB_ASSERT(tav.mode == Addressing_Type);
		Type *t = default_type(type_of_expr(arg));
		return lb_typeid(p->module, t);
	}

	case BuiltinProc_len: {
		lbValue v = lb_build_expr(p, ce->args[0]);
		Type *t = base_type(v.type);
		if (is_type_pointer(t)) {
			v = lb_emit_load(p, v);
			t = type_deref(t);
		}
		if (is_type_cstring(t)) {
			return lb_cstring_len(p, v);
		} else if (is_type_cstring16(t)) {
			return lb_cstring16_len(p, v);
		} else if (is_type_string16(t)) {
			return lb_string_len(p, v);
		} else if (is_type_string(t)) {
			return lb_string_len(p, v);
		} else if (is_type_array(t)) {
			GB_PANIC("Array lengths are constant");
		} else if (is_type_slice(t)) {
			return lb_slice_len(p, v);
		} else if (is_type_dynamic_array(t)) {
			return lb_dynamic_array_len(p, v);
		} else if (is_type_fixed_capacity_dynamic_array(t)) {
			return lb_fixed_capacity_dynamic_array_len(p, v);
		} else if (is_type_map(t)) {
			return lb_map_len(p, v);
		} else if (is_type_soa_struct(t)) {
			return lb_soa_struct_len(p, v);
		}

		GB_PANIC("Unreachable");
		break;
	}

	case BuiltinProc_cap: {
		lbValue v = lb_build_expr(p, ce->args[0]);
		Type *t = base_type(v.type);
		if (is_type_pointer(t)) {
			v = lb_emit_load(p, v);
			t = type_deref(t);
		}
		if (is_type_string(t)) {
			GB_PANIC("Unreachable");
		} else if (is_type_array(t)) {
			GB_PANIC("Array lengths are constant");
		} else if (is_type_fixed_capacity_dynamic_array(t)) {
			GB_PANIC("Fixed capacity dynamic array capacities are constant");
		} else if (is_type_slice(t)) {
			return lb_slice_len(p, v);
		} else if (is_type_dynamic_array(t)) {
			return lb_dynamic_array_cap(p, v);
		} else if (is_type_map(t)) {
			return lb_map_cap(p, v);
		} else if (is_type_soa_struct(t)) {
			return lb_soa_struct_cap(p, v);
		}

		GB_PANIC("Unreachable");

		break;
	}

	case BuiltinProc_swizzle: {
		isize index_count = ce->args.count-1;
		if (is_type_simd_vector(tv.type)) {
			lbValue vec = lb_build_expr(p, ce->args[0]);
			if (index_count == 0) {
				return vec;
			}

			unsigned mask_len = cast(unsigned)index_count;
			LLVMValueRef *mask_elems = gb_alloc_array(permanent_allocator(), LLVMValueRef, index_count);
			for (isize i = 1; i < ce->args.count; i++) {
				TypeAndValue tv = type_and_value_of_expr(ce->args[i]);
				GB_ASSERT(is_type_integer(tv.type));
				GB_ASSERT(tv.value.kind == ExactValue_Integer);

				u32 index = cast(u32)big_int_to_i64(&tv.value.value_integer);
				mask_elems[i-1] = LLVMConstInt(lb_type(p->module, t_u32), index, false);
			}

			LLVMValueRef mask = LLVMConstVector(mask_elems, mask_len);

			LLVMValueRef v1 = vec.value;
			LLVMValueRef v2 = vec.value;

			lbValue res = {};
			res.type = tv.type;
			res.value = LLVMBuildShuffleVector(p->builder, v1, v2, mask, "");
			return res;
		}

		lbAddr addr = lb_build_array_swizzle_addr(p, ce, tv);
		return lb_addr_load(p, addr);
	}

	case BuiltinProc_complex: {
		lbValue real = lb_build_expr(p, ce->args[0]);
		lbValue imag = lb_build_expr(p, ce->args[1]);
		lbAddr dst_addr = lb_add_local_generated(p, tv.type, false);
		lbValue dst = lb_addr_get_ptr(p, dst_addr);

		Type *ft = base_complex_elem_type(tv.type);
		real = lb_emit_conv(p, real, ft);
		imag = lb_emit_conv(p, imag, ft);
		lb_emit_store(p, lb_emit_struct_ep(p, dst, 0), real);
		lb_emit_store(p, lb_emit_struct_ep(p, dst, 1), imag);

		return lb_emit_load(p, dst);
	}

	case BuiltinProc_quaternion: {
		lbValue xyzw[4] = {};
		for (i32 i = 0; i < 4; i++) {
			ast_node(f, FieldValue, ce->args[i]);
			GB_ASSERT(f->field->kind == Ast_Ident);
			String name = f->field->Ident.token.string;
			i32 index = -1;

			// @QuaternionLayout
			if (name == "x" || name == "imag") {
				index = 0;
			} else if (name == "y" || name == "jmag") {
				index = 1;
			} else if (name == "z" || name == "kmag") {
				index = 2;
			} else if (name == "w" || name == "real") {
				index = 3;
			}
			GB_ASSERT(index >= 0);

			xyzw[index] = lb_build_expr(p, f->value);
		}


		lbAddr dst_addr = lb_add_local_generated(p, tv.type, false);
		lbValue dst = lb_addr_get_ptr(p, dst_addr);

		Type *ft = base_complex_elem_type(tv.type);
		xyzw[0] = lb_emit_conv(p, xyzw[0], ft);
		xyzw[1] = lb_emit_conv(p, xyzw[1], ft);
		xyzw[2] = lb_emit_conv(p, xyzw[2], ft);
		xyzw[3] = lb_emit_conv(p, xyzw[3], ft);
		lb_emit_store(p, lb_emit_struct_ep(p, dst, 0), xyzw[0]);
		lb_emit_store(p, lb_emit_struct_ep(p, dst, 1), xyzw[1]);
		lb_emit_store(p, lb_emit_struct_ep(p, dst, 2), xyzw[2]);
		lb_emit_store(p, lb_emit_struct_ep(p, dst, 3), xyzw[3]);

		return lb_emit_load(p, dst);
	}

	case BuiltinProc_real: {
		lbValue val = lb_build_expr(p, ce->args[0]);
		if (is_type_complex(val.type)) {
			lbValue real = lb_emit_struct_ev(p, val, 0);
			return lb_emit_conv(p, real, tv.type);
		} else if (is_type_quaternion(val.type)) {
			// @QuaternionLayout
			lbValue real = lb_emit_struct_ev(p, val, 3);
			return lb_emit_conv(p, real, tv.type);
		}
		GB_PANIC("invalid type for real");
		return {};
	}
	case BuiltinProc_imag: {
		lbValue val = lb_build_expr(p, ce->args[0]);
		if (is_type_complex(val.type)) {
			lbValue imag = lb_emit_struct_ev(p, val, 1);
			return lb_emit_conv(p, imag, tv.type);
		} else if (is_type_quaternion(val.type)) {
			// @QuaternionLayout
			lbValue imag = lb_emit_struct_ev(p, val, 0);
			return lb_emit_conv(p, imag, tv.type);
		}
		GB_PANIC("invalid type for imag");
		return {};
	}
	case BuiltinProc_jmag: {
		lbValue val = lb_build_expr(p, ce->args[0]);
		if (is_type_quaternion(val.type)) {
			// @QuaternionLayout
			lbValue imag = lb_emit_struct_ev(p, val, 1);
			return lb_emit_conv(p, imag, tv.type);
		}
		GB_PANIC("invalid type for jmag");
		return {};
	}
	case BuiltinProc_kmag: {
		lbValue val = lb_build_expr(p, ce->args[0]);
		if (is_type_quaternion(val.type)) {
			// @QuaternionLayout
			lbValue imag = lb_emit_struct_ev(p, val, 2);
			return lb_emit_conv(p, imag, tv.type);
		}
		GB_PANIC("invalid type for kmag");
		return {};
	}

	case BuiltinProc_conj: {
		lbValue val = lb_build_expr(p, ce->args[0]);
		return lb_emit_conjugate(p, val, tv.type);
	}

	case BuiltinProc_expand_values: {
		lbValue val = lb_build_expr(p, ce->args[0]);
		return lb_expand_values(p, val, tv.type);
	}

	case BuiltinProc_compress_values: {
		isize value_count = 0;
		for (Ast *arg : ce->args) {
			Type *t = arg->tav.type;
			if (is_type_tuple(t)) {
				value_count += t->Tuple.variables.count;
			} else {
				value_count += 1;
			}
		}

		if (value_count == 1) {
			lbValue x = lb_build_expr(p, ce->args[0]);
			x = lb_emit_conv(p, x, tv.type);
			return x;
		}

		Type *dt = base_type(tv.type);
		lbAddr addr = lb_add_local_generated(p, tv.type, true);
		if (is_type_struct(dt) || is_type_tuple(dt)) {
			i32 index = 0;
			for (Ast *arg : ce->args) {
				lbValue x = lb_build_expr(p, arg);
				if (is_type_tuple(x.type)) {
					for (isize i = 0; i < x.type->Tuple.variables.count; i++) {
						lbValue y = lb_emit_tuple_ev(p, x, cast(i32)i);
						lbValue ptr = lb_emit_struct_ep(p, addr.addr, index++);
						y = lb_emit_conv(p, y, type_deref(ptr.type));
						lb_emit_store(p, ptr, y);
					}
				} else {
					lbValue ptr = lb_emit_struct_ep(p, addr.addr, index++);
					x = lb_emit_conv(p, x, type_deref(ptr.type));
					lb_emit_store(p, ptr, x);
				}
			}
			GB_ASSERT(index == value_count);
		} else if (is_type_array_like(dt)) {
			i32 index = 0;
			for (Ast *arg : ce->args) {
				lbValue x = lb_build_expr(p, arg);
				if (is_type_tuple(x.type)) {
					for (isize i = 0; i < x.type->Tuple.variables.count; i++) {
						lbValue y = lb_emit_tuple_ev(p, x, cast(i32)i);
						lbValue ptr = lb_emit_array_epi(p, addr.addr, index++);
						y = lb_emit_conv(p, y, type_deref(ptr.type));
						lb_emit_store(p, ptr, y);
					}
				} else {
					lbValue ptr = lb_emit_array_epi(p, addr.addr, index++);
					x = lb_emit_conv(p, x, type_deref(ptr.type));
					lb_emit_store(p, ptr, x);
				}
			}
			GB_ASSERT(index == value_count);
		} else {
			GB_PANIC("TODO(bill): compress_values -> %s", type_to_string(tv.type));
		}

		return lb_addr_load(p, addr);
	}

	case BuiltinProc_min: {
		Type *t = type_of_expr(expr);
		if (ce->args.count == 2) {
			lbValue x = lb_build_expr(p, ce->args[0]);
			lbValue y = lb_build_expr(p, ce->args[1]);
			return lb_emit_min(p, t, x, y);
		} else {
			lbValue x = lb_build_expr(p, ce->args[0]);
			for (isize i = 1; i < ce->args.count; i++) {
				x = lb_emit_min(p, t, x, lb_build_expr(p, ce->args[i]));
			}
			return x;
		}
	}

	case BuiltinProc_max: {
		Type *t = type_of_expr(expr);
		if (ce->args.count == 2) {
			lbValue x = lb_build_expr(p, ce->args[0]);
			lbValue y = lb_build_expr(p, ce->args[1]);
			return lb_emit_max(p, t, x, y);
		} else {
			lbValue x = lb_build_expr(p, ce->args[0]);
			for (isize i = 1; i < ce->args.count; i++) {
				x = lb_emit_max(p, t, x, lb_build_expr(p, ce->args[i]));
			}
			return x;
		}
	}

	case BuiltinProc_abs: {
		lbValue x = lb_build_expr(p, ce->args[0]);
		Type *t = x.type;
		if (is_type_unsigned(t)) {
			return x;
		}
		if (is_type_quaternion(t)) {
			i64 sz = 8*type_size_of(t);
			auto args = array_make<lbValue>(permanent_allocator(), 1);
			args[0] = x;
			switch (sz) {
			case 64:  return lb_emit_runtime_call(p, "abs_quaternion64", args);
			case 128: return lb_emit_runtime_call(p, "abs_quaternion128", args);
			case 256: return lb_emit_runtime_call(p, "abs_quaternion256", args);
			}
			GB_PANIC("Unknown complex type");
		} else if (is_type_complex(t)) {
			i64 sz = 8*type_size_of(t);
			auto args = array_make<lbValue>(permanent_allocator(), 1);
			args[0] = x;
			switch (sz) {
			case 32:  return lb_emit_runtime_call(p, "abs_complex32",  args);
			case 64:  return lb_emit_runtime_call(p, "abs_complex64",  args);
			case 128: return lb_emit_runtime_call(p, "abs_complex128", args);
			}
			GB_PANIC("Unknown complex type");
		} else if (is_type_float(t)) {
			bool little = is_type_endian_little(t) || (is_type_endian_platform(t) && build_context.endian_kind == TargetEndian_Little);
			Type *t_unsigned = nullptr;
			lbValue mask = {0};
			switch (type_size_of(t)) {
			case 2:
				t_unsigned = t_u16;
				mask = lb_const_int(p->module, t_unsigned, little ? 0x7FFF : 0xFF7F);
				break;
			case 4:
				t_unsigned = t_u32;
				mask = lb_const_int(p->module, t_unsigned, little ? 0x7FFFFFFF : 0xFFFFFF7F);
				break;
			case 8:
				t_unsigned = t_u64;
				mask = lb_const_int(p->module, t_unsigned, little ? 0x7FFFFFFFFFFFFFFF : 0xFFFFFFFFFFFFFF7F);
				break;
			default:
				GB_PANIC("abs: unhandled float size");
			}

			lbValue as_unsigned = lb_emit_transmute(p, x, t_unsigned);
			lbValue abs = lb_emit_arith(p, Token_And, as_unsigned, mask, t_unsigned);
			return lb_emit_transmute(p, abs, t);
		}

		lbValue zero = lb_const_nil(p->module, t);
		lbValue cond = lb_emit_comp(p, Token_Lt, x, zero);
		lbValue neg = lb_emit_unary_arith(p, Token_Sub, x, t);
		return lb_emit_select(p, cond, neg, x);
	}

	case BuiltinProc_clamp:
		{
			lbValue x = lb_build_expr(p, ce->args[0]);
			lbValue min = lb_build_expr(p, ce->args[1]);
			lbValue max = lb_build_expr(p, ce->args[2]);
			return lb_emit_clamp(p, type_of_expr(expr), x, min, max);
		}

	case BuiltinProc_soa_zip:
		return lb_soa_zip(p, ce, tv);
	case BuiltinProc_soa_unzip:
		return lb_soa_unzip(p, ce, tv);

	case BuiltinProc_transpose:
		{
			lbValue m = lb_build_expr(p, ce->args[0]);
			return lb_emit_matrix_transpose(p, m, tv.type);
		}

	case BuiltinProc_outer_product:
		{
			lbValue a = lb_build_expr(p, ce->args[0]);
			lbValue b = lb_build_expr(p, ce->args[1]);
			return lb_emit_outer_product(p, a, b, tv.type);
		}
	case BuiltinProc_hadamard_product:
		{
			lbValue a = lb_build_expr(p, ce->args[0]);
			lbValue b = lb_build_expr(p, ce->args[1]);
			if (is_type_array(tv.type)) {
				return lb_emit_arith(p, Token_Mul, a, b, tv.type);
			}
			GB_ASSERT(is_type_matrix(tv.type));
			return lb_emit_arith_matrix(p, Token_Mul, a, b, tv.type, true);
		}

	case BuiltinProc_matrix_flatten:
		{
			lbValue m = lb_build_expr(p, ce->args[0]);
			return lb_emit_matrix_flatten(p, m, tv.type);
		}

	case BuiltinProc_unreachable:
		lb_emit_unreachable(p);
		return {};

	case BuiltinProc_raw_data:
		{
			lbValue x = lb_build_expr(p, ce->args[0]);
			Type *t = base_type(x.type);
			lbValue res = {};
			switch (t->kind) {
			case Type_Slice:
				res = lb_slice_elem(p, x);
				res = lb_emit_conv(p, res, tv.type);
				break;
			case Type_DynamicArray:
				res = lb_dynamic_array_elem(p, x);
				res = lb_emit_conv(p, res, tv.type);
				break;
			case Type_Basic:
				if (t->Basic.kind == Basic_string) {
					res = lb_string_elem(p, x);
					res = lb_emit_conv(p, res, tv.type);
				} else if (t->Basic.kind == Basic_cstring) {
					res = lb_emit_conv(p, x, tv.type);
				} else if (t->Basic.kind == Basic_string16) {
					res = lb_string_elem(p, x);
					res = lb_emit_conv(p, res, tv.type);
				} else if (t->Basic.kind == Basic_cstring16) {
					res = lb_emit_conv(p, x, tv.type);
				}
				break;
			case Type_Pointer:
			case Type_MultiPointer:
				res = lb_emit_conv(p, x, tv.type);
				break;
			}
			GB_ASSERT(res.value != nullptr);
			return res;
		}


	// "Intrinsics"

	case BuiltinProc_type_soa_field_sizes: {
		lbValue table = lb_gen_soa_field_sizes_ptr(p->module, type_of_expr(ce->args[0]));
		table.type = tv.type;
		return table;
	}

	case BuiltinProc_soa_copy_from_slice:
		{
			lbValue ptr    = lb_build_expr(p, ce->args[0]);
			lbValue offset = lb_build_expr(p, ce->args[1]);
			lbValue args   = lb_build_expr(p, ce->args[2]);

			Type *ptr_type = base_type(ptr.type);
			Type *array_type = base_type(type_deref(ptr_type));
			GB_ASSERT(is_type_soa_dynamic_array(array_type));

			Type *elem = array_type->Struct.soa_elem;

			i32 field_count = cast(i32)soa_field_count(array_type);
			if (field_count == 0) {
				return {};
			}
			GB_ASSERT(field_count >= 1);

			Type *slice_type = base_type(args.type);
			GB_ASSERT(slice_type->kind == Type_Slice);
			GB_ASSERT(are_types_identical(slice_type->Slice.elem, elem));

			lbValue arg_ptr = lb_slice_elem(p, args);
			lbValue arg_len = lb_slice_len(p, args);

			lbValue soa_array_len = lb_soa_struct_len(p, ptr);

			offset = lb_emit_conv(p, offset, t_int);
			lbValue max_soa_len = lb_emit_arith(p, Token_Sub, soa_array_len, offset, t_int);
			lbValue max_len = lb_emit_min(p, t_int, arg_len, max_soa_len);

			if (field_count <= 16) {
				lbValue *ps = gb_alloc_array(temporary_allocator(), lbValue, field_count);
				for (i32 field_index = 0; field_index < field_count; field_index++) {
					ps[field_index] = lb_emit_load(p, lb_emit_struct_ep(p, ptr, field_index));
				}

				for (i32 field_index = 0; field_index < field_count; field_index++) {
					auto loop_data = lb_loop_start_runtime(p, max_len);

					lbValue j = loop_data.idx;
					lbValue index = lb_emit_arith(p, Token_Add, j, offset, t_int);

					lbValue dst = lb_emit_ptr_offset(p, ps[field_index], index);
					// make sure it's ^T and not [^]T
					dst.type = alloc_type_multi_pointer_to_pointer(dst.type);

					lbValue src_ptr = lb_emit_ptr_offset(p, arg_ptr, j);
					src_ptr = lb_emit_soa_column_elem_ep(p, src_ptr, field_index);

					lbValue src = lb_emit_load(p, src_ptr);
					lb_emit_store(p, dst, src);

					lb_loop_end(p, loop_data);
				}
			} else {
				for (i32 field_index = 0; field_index < field_count; field_index++) {
					Type *type = array_type->Struct.fields[field_index]->type;
					GB_ASSERT(type->kind == Type_MultiPointer);
					type = type->MultiPointer.elem;

					lbValue dst = lb_emit_load(p, lb_emit_struct_ep(p, ptr, field_index));
					dst = lb_emit_ptr_offset(p, dst, offset);
					dst.type = alloc_type_multi_pointer_to_pointer(dst.type);

					auto loop_data = lb_loop_start_runtime(p, max_len);

					lbValue src = lb_emit_ptr_offset(p, arg_ptr, loop_data.idx);

					lbValue d = lb_emit_ptr_offset(p, dst, loop_data.idx);
					lbValue s = lb_emit_soa_column_elem_ep(p, src, field_index);

					GB_ASSERT(are_types_identical(d.type, s.type));

					lb_mem_copy_non_overlapping(p, d, s, lb_const_int(p->module, t_int, type_size_of(type)), false);

					lb_loop_end(p, loop_data);
				}
			}
			return {};
		}

	case BuiltinProc_alloca:
		{
			lbValue sz = lb_build_expr(p, ce->args[0]);
			i64 al = exact_value_to_i64(type_and_value_of_expr(ce->args[1]).value);

			lbValue res = {};
			res.type = alloc_type_multi_pointer(t_u8);
			res.value = LLVMBuildArrayAlloca(p->builder, lb_type(p->module, t_u8), sz.value, "");
			LLVMSetAlignment(res.value, cast(unsigned)al);
			return res;
		}

	case BuiltinProc_cpu_relax:
		if (build_context.metrics.arch == TargetArch_i386 ||
			build_context.metrics.arch == TargetArch_amd64) {
			LLVMTypeRef func_type = LLVMFunctionType(LLVMVoidTypeInContext(p->module->ctx), nullptr, 0, false);
			LLVMValueRef the_asm = llvm_get_inline_asm(func_type, str_lit("pause"), {}, true);
			GB_ASSERT(the_asm != nullptr);
			LLVMBuildCall2(p->builder, func_type, the_asm, nullptr, 0, "");
		} else if (build_context.metrics.arch == TargetArch_arm64) {
			LLVMTypeRef func_type = LLVMFunctionType(LLVMVoidTypeInContext(p->module->ctx), nullptr, 0, false);
			// NOTE(bill, 2022-03-30): `isb` appears to a better option that `yield`
			// See: https://bugs.java.com/bugdatabase/view_bug.do?bug_id=8258604
			LLVMValueRef the_asm = llvm_get_inline_asm(func_type, str_lit("isb"), {}, true);
			GB_ASSERT(the_asm != nullptr);
			LLVMBuildCall2(p->builder, func_type, the_asm, nullptr, 0, "");
		} else {
			// NOTE: default to something to prevent optimization
			LLVMTypeRef func_type = LLVMFunctionType(LLVMVoidTypeInContext(p->module->ctx), nullptr, 0, false);
			LLVMValueRef the_asm = llvm_get_inline_asm(func_type, str_lit(""), {}, true);
			GB_ASSERT(the_asm != nullptr);
			LLVMBuildCall2(p->builder, func_type, the_asm, nullptr, 0, "");
		}
		return {};


	case BuiltinProc_debug_trap:
	case BuiltinProc_trap:
		{
			char const *name = nullptr;
			switch (id) {
			case BuiltinProc_debug_trap: name = "llvm.debugtrap"; break;
			case BuiltinProc_trap:       name = "llvm.trap";      break;
			}

			lb_call_intrinsic(p, name, nullptr, 0, nullptr, 0);
			if (id == BuiltinProc_trap) {
				LLVMBuildUnreachable(p->builder);
			}
			return {};
		}

	case BuiltinProc_read_cycle_counter:
		{
			lbValue res = {};
			res.type = tv.type;

			if (build_context.metrics.arch == TargetArch_arm64) {
				LLVMTypeRef func_type = LLVMFunctionType(LLVMInt64TypeInContext(p->module->ctx), nullptr, 0, false);
				bool has_side_effects = false;
				LLVMValueRef the_asm = llvm_get_inline_asm(func_type, str_lit("mrs $0, cntvct_el0"), str_lit("=r"), has_side_effects);
				GB_ASSERT(the_asm != nullptr);
				res.value = LLVMBuildCall2(p->builder, func_type, the_asm, nullptr, 0, "");
			} else if (build_context.metrics.os == TargetOs_wasi || build_context.metrics.os == TargetOs_js || build_context.metrics.os == TargetOs_orca) {
				res.value = lb_emit_runtime_call(p, "_read_cycle_counter", {}).value;
			#if LLVM_VERSION_MAJOR > 19 || (LLVM_VERSION_MAJOR == 19 && LLVM_VERSION_MINOR >= 1)
			} else if (build_context.metrics.arch == TargetArch_riscv64 && build_context.metrics.os == TargetOs_linux) {
				// Linux in it's infinite wisdom decided that `rdcycle` should not be
				// available to userland past Linux 6.6.  Some inline assembly with
				// `rdtime` would also work, but LLVM issue #117701 suggests just
				// using this intrinsic.
				//
				// Support for this was introduced in commit `b8ed69e`, and is present
				// in LLVM tags 19.1.0-rc1.
				char const *name = "llvm.readsteadycounter";
				res.value = lb_call_intrinsic(p, name, nullptr, 0, nullptr, 0);
			#endif
			} else {
				char const *name = "llvm.readcyclecounter";
				res.value = lb_call_intrinsic(p, name, nullptr, 0, nullptr, 0);
			}
			return res;
		}
	case BuiltinProc_read_cycle_counter_frequency:
		{
			lbValue res = {};
			res.type = tv.type;

			if (build_context.metrics.arch == TargetArch_arm64) {
				LLVMTypeRef func_type = LLVMFunctionType(LLVMInt64TypeInContext(p->module->ctx), nullptr, 0, false);
				bool has_side_effects = false;
				LLVMValueRef the_asm = llvm_get_inline_asm(func_type, str_lit("mrs $0, cntfrq_el0"), str_lit("=r"), has_side_effects);
				GB_ASSERT(the_asm != nullptr);
				res.value = LLVMBuildCall2(p->builder, func_type, the_asm, nullptr, 0, "");
			}

			return res;
		}

	case BuiltinProc_return_address:
	case BuiltinProc_frame_address:
	case BuiltinProc_stack_pointer:
	case BuiltinProc_address_of_return_address:
		{
			char const *name = nullptr;
			switch (id) {
			case BuiltinProc_return_address:            name = "llvm.returnaddress";          break;
			case BuiltinProc_frame_address:             name = "llvm.frameaddress";           break;
			case BuiltinProc_stack_pointer:             name = "llvm.stacksave";              break;
			case BuiltinProc_address_of_return_address: name = "llvm.addressofreturnaddress"; break;
			}

			LLVMValueRef args[1] = {};
			unsigned arg_count = 0;
			if (id == BuiltinProc_return_address || id == BuiltinProc_frame_address) {
				u64 level = 0;
				if (ce->args.count > 0) {
					level = cast(u64)exact_value_to_i64(ce->args[0]->tav.value());
				}
				args[arg_count++] = LLVMConstInt(lb_type(p->module, t_u32), level, false);
			}

			// whether these are overloaded on their pointer type differs between LLVM versions
			LLVMTypeRef types[1] = {lb_type(p->module, t_rawptr)};
			unsigned type_count = 0;
			if (LLVMIntrinsicIsOverloaded(LLVMLookupIntrinsicID(name, gb_strlen(name)))) {
				type_count = 1;
			}

			lbValue res = {};
			res.value = lb_call_intrinsic(p, name, args, arg_count, types, type_count);
			res.type = tv.type;
			return res;
		}

	case BuiltinProc_count_trailing_zeros:
		return lb_emit_count_trailing_zeros(p, lb_build_expr(p, ce->args[0]), tv.type);
	case BuiltinProc_count_leading_zeros:
		return lb_emit_count_leading_zeros(p, lb_build_expr(p, ce->args[0]), tv.type);

	case BuiltinProc_count_trailing_ones:
		return lb_emit_count_trailing_ones(p, lb_build_expr(p, ce->args[0]), tv.type);
	case BuiltinProc_count_leading_ones:
		return lb_emit_count_leading_ones(p, lb_build_expr(p, ce->args[0]), tv.type);


	case BuiltinProc_count_ones:
		return lb_emit_count_ones(p, lb_build_expr(p, ce->args[0]), tv.type);
	case BuiltinProc_count_zeros:
		return lb_emit_count_zeros(p, lb_build_expr(p, ce->args[0]), tv.type);

	case BuiltinProc_reverse_bits:
		return lb_emit_reverse_bits(p, lb_build_expr(p, ce->args[0]), tv.type);

	case BuiltinProc_byte_swap:
		{
			lbValue x = lb_build_expr(p, ce->args[0]);
			x = lb_emit_conv(p, x, tv.type);
			return lb_emit_byte_swap(p, x, tv.type);
		}

	case BuiltinProc_overflow_add:
	case BuiltinProc_overflow_sub:
	case BuiltinProc_overflow_mul:
		{
			Type *main_type = tv.type;
			Type *type = main_type;
			if (is_type_tuple(main_type)) {
				type = main_type->Tuple.variables[0]->type;
			}

			lbValue x = lb_build_expr(p, ce->args[0]);
			lbValue y = lb_build_expr(p, ce->args[1]);
			x = lb_emit_conv(p, x, type);
			y = lb_emit_conv(p, y, type);

			char const *name = nullptr;
			if (is_type_unsigned(type)) {
				switch (id) {
				case BuiltinProc_overflow_add: name = "llvm.uadd.with.overflow"; break;
				case BuiltinProc_overflow_sub: name = "llvm.usub.with.overflow"; break;
				case BuiltinProc_overflow_mul: name = "llvm.umul.with.overflow"; break;
				}
			} else {
				switch (id) {
				case BuiltinProc_overflow_add: name = "llvm.sadd.with.overflow"; break;
				case BuiltinProc_overflow_sub: name = "llvm.ssub.with.overflow"; break;
				case BuiltinProc_overflow_mul: name = "llvm.smul.with.overflow"; break;
				}
			}
			LLVMTypeRef types[1] = {lb_type(p->module, type)};

			LLVMValueRef args[2] = { x.value, y.value };

			lbValue res = {};
			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));

			if (is_type_tuple(main_type)) {
				Type *res_type = nullptr;
				gbAllocator a = permanent_allocator();
				res_type = alloc_type_tuple();
				slice_init(&res_type->Tuple.variables, a, 2);
				res_type->Tuple.variables[0] = alloc_entity_field(nullptr, blank_token, type,        false, 0);
				res_type->Tuple.variables[1] = alloc_entity_field(nullptr, blank_token, t_llvm_bool, false, 1);

				res.type = res_type;
			} else {
				res.value = LLVMBuildExtractValue(p->builder, res.value, 0, "");
				res.type = type;
			}
			return res;
		}

	case BuiltinProc_saturating_add:
	case BuiltinProc_saturating_sub:
		{
			Type *main_type = tv.type;
			Type *type = main_type;

			lbValue x = lb_build_expr(p, ce->args[0]);
			lbValue y = lb_build_expr(p, ce->args[1]);
			x = lb_emit_conv(p, x, type);
			y = lb_emit_conv(p, y, type);

			char const *name = nullptr;
			if (is_type_unsigned(type)) {
				switch (id) {
				case BuiltinProc_saturating_add: name = "llvm.uadd.sat"; break;
				case BuiltinProc_saturating_sub: name = "llvm.usub.sat"; break;
				}
			} else {
				switch (id) {
				case BuiltinProc_saturating_add: name = "llvm.sadd.sat"; break;
				case BuiltinProc_saturating_sub: name = "llvm.ssub.sat"; break;
				}
			}
			LLVMTypeRef types[1] = {lb_type(p->module, type)};

			LLVMValueRef args[2] = { x.value, y.value };

			lbValue res = {};
			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			res.type = type;
			return res;
		}

	case BuiltinProc_sqrt:
		{
			Type *type = tv.type;

			lbValue x = lb_build_expr(p, ce->args[0]);
			x = lb_emit_conv(p, x, type);

			char const *name = "llvm.sqrt";
			LLVMTypeRef types[1] = {lb_type(p->module, type)};

			LLVMValueRef args[1] = { x.value };

			lbValue res = {};
			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			res.type = type;
			return res;
		}

	case BuiltinProc_fused_mul_add:
		{
			Type *type = tv.type;
			lbValue x = lb_emit_conv(p, lb_build_expr(p, ce->args[0]), type);
			lbValue y = lb_emit_conv(p, lb_build_expr(p, ce->args[1]), type);
			lbValue z = lb_emit_conv(p, lb_build_expr(p, ce->args[2]), type);


			char const *name = "llvm.fma";
			LLVMTypeRef types[1] = {lb_type(p->module, type)};

			LLVMValueRef args[3] = { x.value, y.value, z.value };

			lbValue res = {};
			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			res.type = type;
			return res;
		}

	case BuiltinProc_mem_copy:
		{
			lbValue dst = lb_build_expr(p, ce->args[0]);
			lbValue src = lb_build_expr(p, ce->args[1]);
			lbValue len = lb_build_expr(p, ce->args[2]);

			if (lb_can_inline_small_mem_copy(p, len)) {
				lb_mem_copy_small_inline(p, dst, src, len, true);
			} else {
				lb_mem_copy_overlapping(p, dst, src, len, false);
			}
			return {};
		}
	case BuiltinProc_mem_copy_non_overlapping:
		{
			lbValue dst = lb_build_expr(p, ce->args[0]);
			lbValue src = lb_build_expr(p, ce->args[1]);
			lbValue len = lb_build_expr(p, ce->args[2]);

			if (lb_can_inline_small_mem_copy(p, len)) {
				lb_mem_copy_small_inline(p, dst, src, len, false);
			} else {
				lb_mem_copy_non_overlapping(p, dst, src, len, false);
			}
			return {};
		}

	case BuiltinProc_mem_zero:
		{
			lbValue ptr = lb_build_expr(p, ce->args[0]);
			lbValue len = lb_build_expr(p, ce->args[1]);
			ptr = lb_emit_conv(p, ptr, t_rawptr);
			len = lb_emit_conv(p, len, t_int);

			unsigned alignment = 1;
			lb_mem_zero_ptr_internal(p, ptr.value, len.value, alignment, false);
			return {};
		}
	case BuiltinProc_mem_zero_volatile:
		{
			lbValue ptr = lb_build_expr(p, ce->args[0]);
			lbValue len = lb_build_expr(p, ce->args[1]);
			ptr = lb_emit_conv(p, ptr, t_rawptr);
			len = lb_emit_conv(p, len, t_int);

			unsigned alignment = 1;
			lb_mem_zero_ptr_internal(p, ptr.value, len.value, alignment, true);
			return {};
		}

	case BuiltinProc_ptr_offset:
		{
			lbValue ptr = lb_build_expr(p, ce->args[0]);
			lbValue len = lb_build_expr(p, ce->args[1]);
			len = lb_emit_conv(p, len, t_int);
			return lb_emit_ptr_offset(p, ptr, len);
		}
	case BuiltinProc_ptr_sub:
		{
			Type *elem0 = type_deref(type_of_expr(ce->args[0]), true);
			Type *elem1 = type_deref(type_of_expr(ce->args[1]), true);
			GB_ASSERT(are_types_identical(elem0, elem1));
			Type *elem = elem0;

			lbValue ptr0 = lb_emit_conv(p, lb_build_expr(p, ce->args[0]), t_uintptr);
			lbValue ptr1 = lb_emit_conv(p, lb_build_expr(p, ce->args[1]), t_uintptr);
			ptr0 = lb_emit_conv(p, ptr0, t_int);
			ptr1 = lb_emit_conv(p, ptr1, t_int);

			lbValue diff = lb_emit_arith(p, Token_Sub, ptr0, ptr1, t_int);
			return lb_emit_arith(p, Token_Quo, diff, lb_const_int(p->module, t_int, type_size_of(elem)), t_int);
		}


	// TODO(bill): Which is correct?
	case BuiltinProc_atomic_thread_fence:
		LLVMBuildFence(p->builder, llvm_atomic_ordering_from_odin(ce->args[0]), false, "");
		return {};
	case BuiltinProc_atomic_signal_fence:
		LLVMBuildFence(p->builder, llvm_atomic_ordering_from_odin(ce->args[0]), true, "");
		return {};

	case BuiltinProc_volatile_store:
	case BuiltinProc_non_temporal_store:
	case BuiltinProc_atomic_store:
	case BuiltinProc_atomic_store_explicit: {
		lbValue dst = lb_build_expr(p, ce->args[0]);
		lbValue val = lb_build_expr(p, ce->args[1]);
		val = lb_emit_conv(p, val, type_deref(dst.type));

		LLVMValueRef instr = LLVMBuildStore(p->builder, val.value, dst.value);
		switch (id) {
		case BuiltinProc_non_temporal_store:
			{
				unsigned kind_id = LLVMGetMDKindIDInContext(p->module->ctx, "nontemporal", 11);
				LLVMMetadataRef node = LLVMValueAsMetadata(LLVMConstInt(lb_type(p->module, t_u32), 1, false));
				LLVMSetMetadata(instr, kind_id, LLVMMetadataAsValue(p->module->ctx, node));
			}
			break;
		case BuiltinProc_volatile_store:
			LLVMSetVolatile(instr, true);
			break;
		case BuiltinProc_atomic_store:
			LLVMSetOrdering(instr, LLVMAtomicOrderingSequentiallyConsistent);
			LLVMSetVolatile(instr, true);
			break;
		case BuiltinProc_atomic_store_explicit:
			{
				auto ordering = llvm_atomic_ordering_from_odin(ce->args[2]);
				LLVMSetOrdering(instr, ordering);
				LLVMSetVolatile(instr, true);
			}
			break;
		}

		LLVMSetAlignment(instr, cast(unsigned)type_align_of(type_deref(dst.type)));

		return {};
	}

	case BuiltinProc_volatile_load:
	case BuiltinProc_non_temporal_load:
	case BuiltinProc_atomic_load:
	case BuiltinProc_atomic_load_explicit: {
		lbValue dst = lb_build_expr(p, ce->args[0]);

		LLVMValueRef instr = OdinLLVMBuildLoad(p, lb_type(p->module, type_deref(dst.type)), dst.value);
		switch (id) {
		case BuiltinProc_non_temporal_load:
			{
				unsigned kind_id = LLVMGetMDKindIDInContext(p->module->ctx, "nontemporal", 11);
				LLVMMetadataRef node = LLVMValueAsMetadata(LLVMConstInt(lb_type(p->module, t_u32), 1, false));
				LLVMSetMetadata(instr, kind_id, LLVMMetadataAsValue(p->module->ctx, node));
			}
			break;
			break;
		case BuiltinProc_volatile_load:
			LLVMSetVolatile(instr, true);
			break;
		case BuiltinProc_atomic_load:
			LLVMSetOrdering(instr, LLVMAtomicOrderingSequentiallyConsistent);
			LLVMSetVolatile(instr, true);
			break;
		case BuiltinProc_atomic_load_explicit:
			{
				auto ordering = llvm_atomic_ordering_from_odin(ce->args[1]);
				LLVMSetOrdering(instr, ordering);
				LLVMSetVolatile(instr, true);
			}
			break;
		}
		LLVMSetAlignment(instr, cast(unsigned)type_align_of(type_deref(dst.type)));

		lbValue res = {};
		res.value = instr;
		res.type = type_deref(dst.type);
		return res;
	}

	case BuiltinProc_unaligned_store:
		{
			lbValue dst = lb_build_expr(p, ce->args[0]);
			lbValue src = lb_build_expr(p, ce->args[1]);
			Type *t = type_deref(dst.type);

			if (is_type_simd_vector(t)) {
				LLVMValueRef store = LLVMBuildStore(p->builder, src.value, dst.value);
				LLVMSetAlignment(store, 1);
			} else {
				src = lb_address_from_load_or_generate_local(p, src);
				lb_mem_copy_non_overlapping(p, dst, src, lb_const_int(p->module, t_int, type_size_of(t)), false);
			}
			return {};
		}

	case BuiltinProc_unaligned_load:
		{
			lbValue src = lb_build_expr(p, ce->args[0]);
			Type *t = type_deref(src.type);
			if (is_type_simd_vector(t)) {
				lbValue res = {};
				res.type = t;
				res.value = OdinLLVMBuildLoadAligned(p, lb_type(p->module, t), src.value, 1);
				return res;
			} else {
				lbAddr dst = lb_add_local_generated(p, t, false);
				lb_mem_copy_non_overlapping(p, dst.addr, src, lb_const_int(p->module, t_int, type_size_of(t)), false);
				return lb_addr_load(p, dst);
			}
		}

	case BuiltinProc_atomic_add:
	case BuiltinProc_atomic_sub:
	case BuiltinProc_atomic_and:
	case BuiltinProc_atomic_nand:
	case BuiltinProc_atomic_or:
	case BuiltinProc_atomic_xor:
	case BuiltinProc_atomic_exchange:
	case BuiltinProc_atomic_add_explicit:
	case BuiltinProc_atomic_sub_explicit:
	case BuiltinProc_atomic_and_explicit:
	case BuiltinProc_atomic_nand_explicit:
	case BuiltinProc_atomic_or_explicit:
	case BuiltinProc_atomic_xor_explicit:
	case BuiltinProc_atomic_exchange_explicit: {
		lbValue dst = lb_build_expr(p, ce->args[0]);
		lbValue val = lb_build_expr(p, ce->args[1]);
		val = lb_emit_conv(p, val, type_deref(dst.type));

		LLVMAtomicRMWBinOp op = {};
		LLVMAtomicOrdering ordering = {};

		switch (id) {
		case BuiltinProc_atomic_add:               op = LLVMAtomicRMWBinOpAdd;  ordering = LLVMAtomicOrderingSequentiallyConsistent;    break;
		case BuiltinProc_atomic_sub:               op = LLVMAtomicRMWBinOpSub;  ordering = LLVMAtomicOrderingSequentiallyConsistent;    break;
		case BuiltinProc_atomic_and:               op = LLVMAtomicRMWBinOpAnd;  ordering = LLVMAtomicOrderingSequentiallyConsistent;    break;
		case BuiltinProc_atomic_nand:              op = LLVMAtomicRMWBinOpNand; ordering = LLVMAtomicOrderingSequentiallyConsistent;    break;
		case BuiltinProc_atomic_or:                op = LLVMAtomicRMWBinOpOr;   ordering = LLVMAtomicOrderingSequentiallyConsistent;    break;
		case BuiltinProc_atomic_xor:               op = LLVMAtomicRMWBinOpXor;  ordering = LLVMAtomicOrderingSequentiallyConsistent;    break;
		case BuiltinProc_atomic_exchange:          op = LLVMAtomicRMWBinOpXchg; ordering = LLVMAtomicOrderingSequentiallyConsistent;    break;
		case BuiltinProc_atomic_add_explicit:      op = LLVMAtomicRMWBinOpAdd;  ordering = llvm_atomic_ordering_from_odin(ce->args[2]); break;
		case BuiltinProc_atomic_sub_explicit:      op = LLVMAtomicRMWBinOpSub;  ordering = llvm_atomic_ordering_from_odin(ce->args[2]); break;
		case BuiltinProc_atomic_and_explicit:      op = LLVMAtomicRMWBinOpAnd;  ordering = llvm_atomic_ordering_from_odin(ce->args[2]); break;
		case BuiltinProc_atomic_nand_explicit:     op = LLVMAtomicRMWBinOpNand; ordering = llvm_atomic_ordering_from_odin(ce->args[2]); break;
		case BuiltinProc_atomic_or_explicit:       op = LLVMAtomicRMWBinOpOr;   ordering = llvm_atomic_ordering_from_odin(ce->args[2]); break;
		case BuiltinProc_atomic_xor_explicit:      op = LLVMAtomicRMWBinOpXor;  ordering = llvm_atomic_ordering_from_odin(ce->args[2]); break;
		case BuiltinProc_atomic_exchange_explicit: op = LLVMAtomicRMWBinOpXchg; ordering = llvm_atomic_ordering_from_odin(ce->args[2]); break;
		}

		lbValue res = {};
		res.value = LLVMBuildAtomicRMW(p->builder, op, dst.value, val.value, ordering, false);
		res.type = tv.type;
		LLVMSetVolatile(res.value, true);
		return res;
	}

	case BuiltinProc_atomic_compare_exchange_strong:
	case BuiltinProc_atomic_compare_exchange_weak:
	case BuiltinProc_atomic_compare_exchange_strong_explicit:
	case BuiltinProc_atomic_compare_exchange_weak_explicit: {
		lbValue address = lb_build_expr(p, ce->args[0]);
		Type *elem = type_deref(address.type);
		lbValue old_value = lb_build_expr(p, ce->args[1]);
		lbValue new_value = lb_build_expr(p, ce->args[2]);
		old_value = lb_emit_conv(p, old_value, elem);
		new_value = lb_emit_conv(p, new_value, elem);

		LLVMAtomicOrdering success_ordering = {};
		LLVMAtomicOrdering failure_ordering = {};
		LLVMBool weak = false;

		switch (id) {
		case BuiltinProc_atomic_compare_exchange_strong:          success_ordering = LLVMAtomicOrderingSequentiallyConsistent;    failure_ordering = LLVMAtomicOrderingSequentiallyConsistent;    weak = false; break;
		case BuiltinProc_atomic_compare_exchange_weak:            success_ordering = LLVMAtomicOrderingSequentiallyConsistent;    failure_ordering = LLVMAtomicOrderingSequentiallyConsistent;    weak = true;  break;
		case BuiltinProc_atomic_compare_exchange_strong_explicit: success_ordering = llvm_atomic_ordering_from_odin(ce->args[3]); failure_ordering = llvm_atomic_ordering_from_odin(ce->args[4]); weak = false; break;
		case BuiltinProc_atomic_compare_exchange_weak_explicit:   success_ordering = llvm_atomic_ordering_from_odin(ce->args[3]); failure_ordering = llvm_atomic_ordering_from_odin(ce->args[4]); weak = true;  break;
		}

		LLVMBool single_threaded = false;

		// LLVM only compares integers and pointers, so a float is compared by its bits, as C does
		LLVMTypeRef bits_type = nullptr;
		if (is_type_float(elem)) {
			bits_type = LLVMIntTypeInContext(p->module->ctx, cast(unsigned)(8*type_size_of(elem)));
			old_value.value = LLVMBuildBitCast(p->builder, old_value.value, bits_type, "");
			new_value.value = LLVMBuildBitCast(p->builder, new_value.value, bits_type, "");
		}

		LLVMValueRef value = LLVMBuildAtomicCmpXchg(
			p->builder, address.value,
			old_value.value, new_value.value,
			success_ordering,
			failure_ordering,
			single_threaded
		);
		LLVMSetWeak(value, weak);
		LLVMSetVolatile(value, true);

		if (bits_type != nullptr) {
			LLVMTypeRef fields[2] = {lb_type(p->module, elem), LLVMInt1TypeInContext(p->module->ctx)};
			LLVMValueRef loaded = LLVMBuildBitCast(p->builder, LLVMBuildExtractValue(p->builder, value, 0, ""), fields[0], "");
			LLVMValueRef ok     = LLVMBuildExtractValue(p->builder, value, 1, "");
			value = LLVMGetUndef(LLVMStructTypeInContext(p->module->ctx, fields, 2, false));
			value = LLVMBuildInsertValue(p->builder, value, loaded, 0, "");
			value = LLVMBuildInsertValue(p->builder, value, ok, 1, "");
		}

		if (is_type_tuple(tv.type)) {
			Type *fix_typed = alloc_type_tuple();
			slice_init(&fix_typed->Tuple.variables, permanent_allocator(), 2);
			fix_typed->Tuple.variables[0] = tv.type->Tuple.variables[0];
			fix_typed->Tuple.variables[1] = alloc_entity_field(nullptr, blank_token, t_llvm_bool, false, 1);

			lbValue res = {};
			res.value = value;
			res.type = fix_typed;
			return res;
		} else {
			lbValue res = {};
			res.value = LLVMBuildExtractValue(p->builder, value, 0, "");
			res.type = tv.type;
			return res;
		}
	}


	case BuiltinProc_type_equal_proc:
		return lb_equal_proc_for_type(p->module, ce->args[0]->tav.type);

	case BuiltinProc_type_hasher_proc:
		return lb_hasher_proc_for_type(p->module, ce->args[0]->tav.type);

	case BuiltinProc_type_map_info:
		return lb_gen_map_info_ptr(p->module, ce->args[0]->tav.type);

	case BuiltinProc_type_map_cell_info:
		return lb_gen_map_cell_info_ptr(p->module, ce->args[0]->tav.type);


	case BuiltinProc_fixed_point_mul:
	case BuiltinProc_fixed_point_div:
	case BuiltinProc_fixed_point_mul_sat:
	case BuiltinProc_fixed_point_div_sat:
		{
			Type *platform_type = integer_endian_type_to_platform_type(tv.type);

			lbValue x     = lb_emit_conv(p, lb_build_expr(p, ce->args[0]), platform_type);
			lbValue y     = lb_emit_conv(p, lb_build_expr(p, ce->args[1]), platform_type);
			lbValue scale = lb_emit_conv(p, lb_build_expr(p, ce->args[2]), t_i32);

			bool is_sat = id == BuiltinProc_fixed_point_mul_sat || id == BuiltinProc_fixed_point_div_sat;

			lbValue res = {};
			res.type = platform_type;

			if (id == BuiltinProc_fixed_point_div ||
			    id == BuiltinProc_fixed_point_div_sat) {
				res.value = lb_integer_division_fixed_point_intrinsics(p, x.value, y.value, scale.value, platform_type, is_sat);
			} else {
				res.value = lb_fixed_point_wide(p, x.value, y.value, scale.value, !is_type_unsigned(platform_type), is_sat, false);
			}
			return lb_emit_conv(p, res, tv.type);
		}

	case BuiltinProc_expect:
		{
			Type *t = default_type(tv.type);
			lbValue x = lb_emit_conv(p, lb_build_expr(p, ce->args[0]), t);
			lbValue y = lb_emit_conv(p, lb_build_expr(p, ce->args[1]), t);

			char const *name = "llvm.expect";

			LLVMTypeRef types[1] = {lb_type(p->module, t)};
			lbValue res = {};
			LLVMValueRef args[2] = { x.value, y.value };

			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			res.type = t;
			return lb_emit_conv(p, res, t);
		}

	case BuiltinProc_likely:
	case BuiltinProc_unlikely:
		{
			Type *t = default_type(tv.type);
			lbValue x = lb_emit_conv(p, lb_build_expr(p, ce->args[0]), t);
			lbValue y = lb_const_bool(p->module, t, id == BuiltinProc_likely);

			char const *name = "llvm.expect";

			LLVMTypeRef types[1] = {lb_type(p->module, t)};
			lbValue res = {};
			LLVMValueRef args[2] = { x.value, y.value };

			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			res.type = t;
			return lb_emit_conv(p, res, t);
		}

	case BuiltinProc_prefetch_read_instruction:
	case BuiltinProc_prefetch_read_data:
	case BuiltinProc_prefetch_write_instruction:
	case BuiltinProc_prefetch_write_data:
		{
			lbValue ptr = lb_emit_conv(p, lb_build_expr(p, ce->args[0]), t_rawptr);
			unsigned long long locality = cast(unsigned long long)exact_value_to_i64(ce->args[1]->tav.value());
			unsigned long long rw = 0;
			unsigned long long cache = 0;
			switch (id) {
			case BuiltinProc_prefetch_read_instruction:
				rw = 0;
				cache = 0;
				break;
			case BuiltinProc_prefetch_read_data:
				rw = 0;
				cache = 1;
				break;
			case BuiltinProc_prefetch_write_instruction:
				rw = 1;
				cache = 0;
				break;
			case BuiltinProc_prefetch_write_data:
				rw = 1;
				cache = 1;
				break;
			}

			char const *name = "llvm.prefetch";

			LLVMTypeRef types[1] = {lb_type(p->module, t_rawptr)};

			LLVMTypeRef llvm_i32 = lb_type(p->module, t_i32);
			LLVMValueRef args[4] = {};
			args[0] = ptr.value;
			args[1] = LLVMConstInt(llvm_i32, rw, false);
			args[2] = LLVMConstInt(llvm_i32, locality, false);
			args[3] = LLVMConstInt(llvm_i32, cache, false);

			lbValue res = {};
			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			res.type = nullptr;
			return res;
		}

	case BuiltinProc___entry_point:
		if (p->module->info->entry_point) {
			lbValue entry_point = lb_find_procedure_value_from_entity(p->module, p->module->info->entry_point);
			GB_ASSERT(entry_point.value != nullptr);
			lb_emit_call(p, entry_point, {});
		}
		return {};

	case BuiltinProc_syscall:
		{
			unsigned arg_count = cast(unsigned)ce->args.count;
			LLVMValueRef *args = gb_alloc_array(permanent_allocator(), LLVMValueRef, arg_count);
			for_array(i, ce->args) {
				lbValue arg = lb_build_expr(p, ce->args[i]);
				arg = lb_emit_conv(p, arg, t_uintptr);
				args[i] = arg.value;
			}

			LLVMTypeRef llvm_uintptr = lb_type(p->module, t_uintptr);
			LLVMTypeRef *llvm_arg_types = gb_alloc_array(permanent_allocator(), LLVMTypeRef, arg_count);
			for (unsigned i = 0; i < arg_count; i++) {
				llvm_arg_types[i] = llvm_uintptr;
			}

			LLVMTypeRef func_type = LLVMFunctionType(llvm_uintptr, llvm_arg_types, arg_count, false);

			LLVMValueRef inline_asm = nullptr;

			switch (build_context.metrics.arch) {
			case TargetArch_riscv64:
				{
					GB_ASSERT(arg_count <= 7);

					char asm_string[] = "ecall";
					gbString constraints = gb_string_make(heap_allocator(), "={a0}");
					for (unsigned i = 0; i < arg_count; i++) {
						constraints = gb_string_appendc(constraints, ",{");
						static char const *regs[] = {
							"a7",
							"a0",
							"a1",
							"a2",
							"a3",
							"a4",
							"a5",
							"a6"
						};
						constraints = gb_string_appendc(constraints, regs[i]);
						constraints = gb_string_appendc(constraints, "}");
					}

					constraints = gb_string_appendc(constraints, ",~{memory}");

					inline_asm = llvm_get_inline_asm(func_type, make_string_c(asm_string), make_string_c(constraints));
				}
				break;
			case TargetArch_amd64:
				{
					GB_ASSERT(arg_count <= 7);

					char asm_string[] = "syscall";
					gbString constraints = gb_string_make(heap_allocator(), "={rax}");
					for (unsigned i = 0; i < arg_count; i++) {
						constraints = gb_string_appendc(constraints, ",{");
						static char const *regs[] = {
							"rax",
							"rdi",
							"rsi",
							"rdx",
							"r10",
							"r8",
							"r9"
						};
						constraints = gb_string_appendc(constraints, regs[i]);
						constraints = gb_string_appendc(constraints, "}");
					}

					// The SYSCALL instruction stores the address of the
					// following instruction into RCX, and RFLAGS in R11.
					//
					// RSP is not saved, but at least on Linux it appears
					// that the kernel system-call handler does the right
					// thing.
					//
					// Some but not all system calls will additionally
					// clobber memory.
					//
					// TODO:
					//  * Figure out what Darwin does.
					constraints = gb_string_appendc(constraints, ",~{rcx},~{r11},~{memory}");
					inline_asm = llvm_get_inline_asm(func_type, make_string_c(asm_string), make_string_c(constraints));
				}
				break;
			case TargetArch_i386:
				{
					GB_ASSERT(arg_count <= 7);

					char asm_string[] = "int $$0x80";
					gbString constraints = gb_string_make(heap_allocator(), "={eax}");

					for (unsigned i = 0; i < gb_min(arg_count, 6); i++) {
						constraints = gb_string_appendc(constraints, ",{");
						static char const *regs[] = {
							"eax",
							"ebx",
							"ecx",
							"edx",
							"esi",
							"edi",
							"ebp",
						};
						constraints = gb_string_appendc(constraints, regs[i]);
						constraints = gb_string_appendc(constraints, "}");
					}

					constraints = gb_string_appendc(constraints, ",~{memory}");

					inline_asm = llvm_get_inline_asm(func_type, make_string_c(asm_string), make_string_c(constraints));
				}
				break;
			case TargetArch_arm64:
				{
					GB_ASSERT(arg_count <= 7);

					if(build_context.metrics.os == TargetOs_darwin) {
						char asm_string[] = "svc #0x80";
						gbString constraints = gb_string_make(heap_allocator(), "={x0}");
						for (unsigned i = 0; i < arg_count; i++) {
							constraints = gb_string_appendc(constraints, ",{");
							static char const *regs[] = {
								"x16",
								"x0",
								"x1",
								"x2",
								"x3",
								"x4",
								"x5",
							};
							constraints = gb_string_appendc(constraints, regs[i]);
							constraints = gb_string_appendc(constraints, "}");
						}

						constraints = gb_string_appendc(constraints, ",~{memory}");

						inline_asm = llvm_get_inline_asm(func_type, make_string_c(asm_string), make_string_c(constraints));
					} else {
						char asm_string[] = "svc #0";
						gbString constraints = gb_string_make(heap_allocator(), "={x0}");
						for (unsigned i = 0; i < arg_count; i++) {
							constraints = gb_string_appendc(constraints, ",{");
							static char const *regs[] = {
								"x8",
								"x0",
								"x1",
								"x2",
								"x3",
								"x4",
								"x5",
							};
							constraints = gb_string_appendc(constraints, regs[i]);
							constraints = gb_string_appendc(constraints, "}");
						}

						constraints = gb_string_appendc(constraints, ",~{memory}");

						inline_asm = llvm_get_inline_asm(func_type, make_string_c(asm_string), make_string_c(constraints));
					}
				}
				break;
			case TargetArch_arm32:
				{
					GB_ASSERT(arg_count <= 7);

					char asm_string[] = "svc #0";
					gbString constraints = gb_string_make(heap_allocator(), "={r0}");
					for (unsigned i = 0; i < arg_count; i++) {
						constraints = gb_string_appendc(constraints, ",{");
						static char const *regs[] = {
							"r7",
							"r0",
							"r1",
							"r2",
							"r3",
							"r4",
							"r5",
							"r6",
						};
						constraints = gb_string_appendc(constraints, regs[i]);
						constraints = gb_string_appendc(constraints, "}");
					}

					constraints = gb_string_appendc(constraints, ",~{memory}");

					inline_asm = llvm_get_inline_asm(func_type, make_string_c(asm_string), make_string_c(constraints));
				}
				break;
			default:
				GB_PANIC("Unsupported platform");
			}

			lbValue res = {};
			res.value = LLVMBuildCall2(p->builder, func_type, inline_asm, args, arg_count, "");
			res.type = t_uintptr;
			return res;
		}
	case BuiltinProc_syscall_bsd:
		{
			// This is a BSD-style syscall where errors are indicated by a high
			// Carry Flag and a positive return value, allowing the kernel to
			// return any value that fits into a machine word.
			//
			// This is unlike Linux, where errors are indicated by a negative
			// return value, limiting what can be expressed in one result.
			unsigned arg_count = cast(unsigned)ce->args.count;
			LLVMValueRef *args = gb_alloc_array(permanent_allocator(), LLVMValueRef, arg_count);
			for_array(i, ce->args) {
				lbValue arg = lb_build_expr(p, ce->args[i]);
				arg = lb_emit_conv(p, arg, t_uintptr);
				args[i] = arg.value;
			}

			LLVMTypeRef llvm_uintptr = lb_type(p->module, t_uintptr);
			LLVMTypeRef *llvm_arg_types = gb_alloc_array(permanent_allocator(), LLVMTypeRef, arg_count);
			for (unsigned i = 0; i < arg_count; i++) {
				llvm_arg_types[i] = llvm_uintptr;
			}

			LLVMTypeRef *results = gb_alloc_array(permanent_allocator(), LLVMTypeRef, 2);
			results[0] = lb_type(p->module, t_uintptr);
			results[1] = lb_type(p->module, t_bool);
			LLVMTypeRef llvm_results = LLVMStructTypeInContext(p->module->ctx, results, 2, false);

			LLVMTypeRef func_type = LLVMFunctionType(llvm_results, llvm_arg_types, arg_count, false);

			LLVMValueRef inline_asm = nullptr;

			switch (build_context.metrics.arch) {
			case TargetArch_amd64:
				{
					GB_ASSERT(arg_count <= 7);

					char asm_string[] = "syscall; setnb %cl";

					// Using CL as an output; RCX doesn't need to get clobbered later.
					gbString constraints = gb_string_make(heap_allocator(), "={rax},={cl}");
					for (unsigned i = 0; i < arg_count; i++) {
						constraints = gb_string_appendc(constraints, ",{");
						static char const *regs[] = {
							"rax",
							"rdi",
							"rsi",
							"rdx",
							"r10",
							"r8",
							"r9",
						};
						constraints = gb_string_appendc(constraints, regs[i]);
						constraints = gb_string_appendc(constraints, "}");
					}

					// NOTE(Feoramund): If you're experiencing instability
					// regarding syscalls during optimized builds, it is
					// possible that the ABI has changed for your platform,
					// or I've missed a register clobber.
					//
					// Documentation on this topic is sparse, but I was able to
					// determine what registers were being clobbered by adding
					// dummy values to them, setting a breakpoint after the
					// syscall, and checking the state of the registers afterwards.
					//
					// Be advised that manually stepping through a debugger may
					// cause the kernel to not return via sysret, which will
					// preserve register state that normally would've been
					// otherwise clobbered.
					//
					// It is also possible that some syscalls clobber different registers.

					if (build_context.metrics.os == TargetOs_freebsd) {
						// As a fix for CVE-2019-5595, FreeBSD started
						// clobbering R8, R9, and R10, instead of restoring
						// them.
						//
						// More info here:
						//
						// https://www.freebsd.org/security/advisories/FreeBSD-SA-19:01.syscall.asc
						// https://github.com/freebsd/freebsd-src/blob/098dbd7ff7f3da9dda03802cdb2d8755f816eada/sys/amd64/amd64/exception.S#L605
						// https://stackoverflow.com/q/66878250
						constraints = gb_string_appendc(constraints, ",~{r8},~{r9},~{r10}");
					}

					// Both FreeBSD and NetBSD might clobber RDX.
					//
					// For NetBSD, it was clobbered during a call to sysctl.
					//
					// For FreeBSD, it's listed as "return value 2" in their
					// AMD64 assembly, so there's no guarantee that it will persist.
					constraints = gb_string_appendc(constraints, ",~{rdx},~{r11},~{cc},~{memory}");

					inline_asm = llvm_get_inline_asm(func_type, make_string_c(asm_string), make_string_c(constraints));
				}
				break;
			case TargetArch_arm64:
				{
					GB_ASSERT(arg_count <= 7);

					char const *asm_string;
					char const **regs;
					gbString constraints;

					if (build_context.metrics.os == TargetOs_netbsd) {
						asm_string = "svc #0; cset x17, cc";
						constraints = gb_string_make(heap_allocator(), "={x0},={x17}");
						static char const *_regs[] = {
							"x17",
							"x0",
							"x1",
							"x2",
							"x3",
							"x4",
							"x5",
						};
						regs = _regs;
					} else {
						// FreeBSD (tested), OpenBSD (untested).
						asm_string = "svc #0; cset x8, cc";
						constraints = gb_string_make(heap_allocator(), "={x0},={x8}");
						static char const *_regs[] = {
							"x8",
							"x0",
							"x1",
							"x2",
							"x3",
							"x4",
							"x5",
						};
						regs = _regs;

						// FreeBSD clobbered x1 on a call to sysctl.
						constraints = gb_string_appendc(constraints, ",~{x1}");
					}

					for (unsigned i = 0; i < arg_count; i++) {
						constraints = gb_string_appendc(constraints, ",{");
						constraints = gb_string_appendc(constraints, regs[i]);
						constraints = gb_string_appendc(constraints, "}");
					}

					constraints = gb_string_appendc(constraints, ",~{cc},~{memory}");
					inline_asm = llvm_get_inline_asm(func_type, make_string_c(asm_string), make_string_c(constraints));
				}
				break;
			default:
				GB_PANIC("Unsupported platform");
			}

 			lbValue res = {};
 			res.value = LLVMBuildCall2(p->builder, func_type, inline_asm, args, arg_count, "");
			res.type = make_optional_ok_type(t_uintptr, true);

			return res;
		}

	case BuiltinProc_objc_send:
		return lb_handle_objc_send(p, expr);

	case BuiltinProc_objc_find_selector:     return lb_handle_objc_find_selector(p, expr);
	case BuiltinProc_objc_find_class:        return lb_handle_objc_find_class(p, expr);
	case BuiltinProc_objc_register_selector: return lb_handle_objc_register_selector(p, expr);
	case BuiltinProc_objc_register_class:    return lb_handle_objc_register_class(p, expr);
	case BuiltinProc_objc_ivar_get:          return lb_handle_objc_ivar_get(p, expr);
	case BuiltinProc_objc_block:             return lb_handle_objc_block(p, expr);
	case BuiltinProc_objc_super:             return lb_handle_objc_super(p, expr);


	case BuiltinProc_c_va_start:
		{
			lbValue ptr  = lb_build_expr(p, ce->args[0]);

			LLVMValueRef va_start_args[] = {ptr.value};
			lb_call_va_intrinsic(p, "llvm.va_start", va_start_args, gb_count_of(va_start_args));

			return {};
		} break;
	case BuiltinProc_c_va_end:
		{
			lbValue ptr = lb_build_expr(p, ce->args[0]);

			LLVMValueRef va_end_args[] = {ptr.value};
			lb_call_va_intrinsic(p, "llvm.va_end", va_end_args, gb_count_of(va_end_args));

			return {};
		} break;
	case BuiltinProc_c_va_copy:
		{
			lbValue dst = lb_build_expr(p, ce->args[0]);
			lbValue src = lb_build_expr(p, ce->args[1]);

			LLVMValueRef va_copy_args[] = {dst.value, src.value};
			lb_call_va_intrinsic(p, "llvm.va_copy", va_copy_args, gb_count_of(va_copy_args));

			return {};
		} break;
	case BuiltinProc_c_va_arg:
		{
			lbValue ptr = lb_build_expr(p, ce->args[0]);
			Type *type = type_of_expr(ce->args[1]);

			// the caller applied the C default argument promotions, see lb_emit_c_vararg
			Type *arg_type = type;
			if (core_type(type)->kind == Type_BitSet) {
				arg_type = bit_set_to_int(core_type(type));
			}
			Type *promoted = c_vararg_promote_type(arg_type);
			LLVMTypeRef llvm_type = lb_type(p->module, promoted);

			lbValue value = {};
			value.type = promoted;
			bool is_win64 = (build_context.metrics.os == TargetOs_windows || build_context.metrics.os == TargetOs_uefi) && build_context.metrics.arch == TargetArch_amd64;
			if (lb_is_aapcs64_va_list()) {
				value = lb_emit_aapcs64_va_arg(p, ptr, promoted);
			} else if (build_context.metrics.arch == TargetArch_i386) {
				value = lb_emit_i386_va_arg(p, ptr, promoted);
			} else if (is_win64 && LLVMGetTypeKind(llvm_type) == LLVMIntegerTypeKind && LLVMGetIntTypeWidth(llvm_type) < 64) {
				LLVMValueRef slot = LLVMBuildVAArg(p->builder, ptr.value, lb_type(p->module, t_u64), "");
				value.value = LLVMBuildTrunc(p->builder, slot, llvm_type, "");
			} else {
				value.value = LLVMBuildVAArg(p->builder, ptr.value, llvm_type, "");
			}
			value = lb_emit_conv(p, value, arg_type);
			return lb_emit_transmute(p, value, type);
		} break;


	case BuiltinProc_constant_utf16_cstring:
		{
			auto const encode_surrogate_pair = [](Rune r, u16 *r1, u16 *r2) {
				if (r < 0x10000 || r > 0x10ffff) {
					*r1 = 0xfffd;
					*r2 = 0xfffd;
				} else {
					r -= 0x10000;
					*r1 = 0xd800 + ((r>>10)&0x3ff);
					*r2 = 0xdc00 + (r&0x3ff);
				}
			};

			lbModule *m = p->module;

			auto tav = type_and_value_of_expr(ce->args[0]);
			GB_ASSERT(tav.value.kind == ExactValue_String);
			String value = tav.value.value_string;

			LLVMTypeRef llvm_u16 = lb_type(m, t_u16);

			isize max_len = value.len*2 + 1;
			LLVMValueRef *buffer = gb_alloc_array(temporary_allocator(), LLVMValueRef, max_len);
			isize n = 0;
			while (value.len > 0) {
				Rune r = 0;
				isize w = gb_utf8_decode(value.text, value.len, &r);
				value.text += w;
				value.len  -= w;
				if ((0 <= r && r < 0xd800) || (0xe000 <= r && r < 0x10000)) {
					buffer[n++] = LLVMConstInt(llvm_u16, cast(u16)r, false);
				} else if (0x10000 <= r && r <= 0x10ffff) {
					u16 r1, r2;
					encode_surrogate_pair(r, &r1, &r2);
					buffer[n++] = LLVMConstInt(llvm_u16, r1, false);
					buffer[n++] = LLVMConstInt(llvm_u16, r2, false);
				} else {
					buffer[n++] = LLVMConstInt(llvm_u16, 0xfffd, false);
				}
			}

			buffer[n++] = LLVMConstInt(llvm_u16, 0, false);

			LLVMValueRef array = LLVMConstArray(llvm_u16, buffer, cast(unsigned int)n);

			// The intrinsic returns writable storage, even for identical literals.
			gbString name = lb_global_name(m, "csbw$", p);
			LLVMTypeRef type = LLVMTypeOf(array);
			LLVMValueRef global_data = LLVMAddGlobal(m->mod, type, name);
			LLVMSetInitializer(global_data, array);
			LLVMSetLinkage(global_data, LLVMInternalLinkage);

			LLVMValueRef indices[] = {
				LLVMConstInt(lb_type(m, t_u32), 0, false),
				LLVMConstInt(lb_type(m, t_u32), 0, false),
			};
			lbValue res = {};
			res.type = tv.type;
			res.value = LLVMBuildInBoundsGEP2(p->builder, type, global_data, indices, gb_count_of(indices), "");
			return res;

		}

	case BuiltinProc_wasm_memory_grow:
		{
			char const *name = "llvm.wasm.memory.grow";
			LLVMTypeRef types[1] = {
				lb_type(p->module, t_i32),
			};

			LLVMValueRef args[2] = {};
			args[0] = lb_emit_conv(p, lb_build_expr(p, ce->args[0]), t_uintptr).value;
			args[1] = lb_emit_conv(p, lb_build_expr(p, ce->args[1]), t_uintptr).value;

			lbValue res = {};
			res.type = t_i32;
			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			return lb_emit_conv(p, res, tv.type);
		}
	case BuiltinProc_wasm_memory_size:
		{
			char const *name = "llvm.wasm.memory.size";
			LLVMTypeRef types[1] = {
				lb_type(p->module, t_i32),
			};

			LLVMValueRef args[1] = {};
			args[0] = lb_emit_conv(p, lb_build_expr(p, ce->args[0]), t_uintptr).value;

			lbValue res = {};
			res.type = t_i32;
			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
			return lb_emit_conv(p, res, tv.type);
		}

	case BuiltinProc_wasm_memory_atomic_wait32:
		{
			char const *name = "llvm.wasm.memory.atomic.wait32";

			Type *t_u32_ptr = alloc_type_pointer(t_u32);

			LLVMValueRef args[3] = {};
			args[0] = lb_emit_conv(p, lb_build_expr(p, ce->args[0]), t_u32_ptr).value;
			args[1] = lb_emit_conv(p, lb_build_expr(p, ce->args[1]), t_u32).value;
			args[2] = lb_emit_conv(p, lb_build_expr(p, ce->args[2]), t_i64).value;

			lbValue res = {};
			res.type = tv.type;
			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), nullptr, 0);
			return res;
		}

	case BuiltinProc_wasm_memory_atomic_notify32:
		{
			char const *name = "llvm.wasm.memory.atomic.notify";

			Type *t_u32_ptr = alloc_type_pointer(t_u32);

			LLVMValueRef args[2] = {
				lb_emit_conv(p, lb_build_expr(p, ce->args[0]), t_u32_ptr).value,
				lb_emit_conv(p, lb_build_expr(p, ce->args[1]), t_u32).value
			};

			lbValue res = {};
			res.type = tv.type;
			res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), nullptr, 0);
			return res;
		}


	case BuiltinProc_x86_cpuid:
		{
			Type *param_types[2] = {t_u32, t_u32};
			Type *type = alloc_type_proc_from_types(param_types, gb_count_of(param_types), tv.type, false, ProcCC_None);
			LLVMTypeRef func_type = lb_get_procedure_raw_type(p->module, type);
			LLVMValueRef the_asm = llvm_get_inline_asm(
				func_type,
				str_lit("cpuid"),
				str_lit("={ax},={bx},={cx},={dx},{ax},{cx}"),
				true
			);
			GB_ASSERT(the_asm != nullptr);

			LLVMValueRef args[2] = {};
			args[0] = lb_emit_conv(p, lb_build_expr(p, ce->args[0]), t_u32).value;
			args[1] = lb_emit_conv(p, lb_build_expr(p, ce->args[1]), t_u32).value;
			lbValue res = {};
			res.type = tv.type;
			res.value = LLVMBuildCall2(p->builder, func_type, the_asm, args, gb_count_of(args), "");
			return res;
		}
	case BuiltinProc_x86_xgetbv:
		{
			Type *type = alloc_type_proc_from_types(&t_u32, 1, tv.type, false, ProcCC_None);
			LLVMTypeRef func_type = lb_get_procedure_raw_type(p->module, type);
			LLVMValueRef the_asm = llvm_get_inline_asm(
				func_type,
				str_lit("xgetbv"),
				str_lit("={ax},={dx},{cx}"),
				true
			);
			GB_ASSERT(the_asm != nullptr);

			LLVMValueRef args[1] = {};
			args[0] = lb_emit_conv(p, lb_build_expr(p, ce->args[0]), t_u32).value;
			lbValue res = {};
			res.type = tv.type;
			res.value = LLVMBuildCall2(p->builder, func_type, the_asm, args, gb_count_of(args), "");
			return res;
		}

	case BuiltinProc_valgrind_client_request:
		{
			lbValue args[7] = {};
			for (isize i = 0; i < 7; i++) {
				args[i] = lb_emit_conv(p, lb_build_expr(p, ce->args[i]), t_uintptr);
			}
			if (!build_context.ODIN_VALGRIND_SUPPORT) {
				return args[0];
			}
			lbValue array = lb_generate_local_array(p, t_uintptr, 6, false);
			for (isize i = 0; i < 6; i++) {
				lbValue gep = lb_emit_array_epi(p, array, i);
				lb_emit_store(p, gep, args[i+1]);
			}

			switch (build_context.metrics.arch) {
			case TargetArch_amd64:
				{
					Type *param_types[2] = {};
					param_types[0] = t_uintptr;
					param_types[1] = array.type;

					Type *type = alloc_type_proc_from_types(param_types, gb_count_of(param_types), t_uintptr, false, ProcCC_None);
					LLVMTypeRef func_type = lb_get_procedure_raw_type(p->module, type);
					LLVMValueRef the_asm = llvm_get_inline_asm(
						func_type,
						str_lit("rolq $$3, %rdi; rolq $$13, %rdi\n rolq $$61, %rdi; rolq $$51, %rdi\n xchgq %rbx, %rbx"),
						str_lit("={rdx},{rdx},{rax},~{cc},~{memory}"),
						true
					);

					LLVMValueRef asm_args[2] = {};
					asm_args[0] = args[0].value;
					asm_args[1] = array.value;

					lbValue res = {};
					res.type = t_uintptr;
					res.value = LLVMBuildCall2(p->builder, func_type, the_asm, asm_args, gb_count_of(asm_args), "");
					return res;
				}
				break;
			default:
				GB_PANIC("Unsupported architecture: %.*s", LIT(target_arch_names[build_context.metrics.arch]));
				break;
			}

		}

	}

	GB_PANIC("Unhandled built-in procedure %.*s", LIT(builtin_procs[id].name));
	return {};
}


gb_internal lbValue lb_handle_param_value(lbProcedure *p, Type *parameter_type, ParameterValue const &param_value, TypeProc *procedure_type, Ast* call_expression) {
	switch (param_value.kind) {
	case ParameterValue_Constant:
		if (param_value.proc_entity != nullptr && is_type_proc(parameter_type)) {
			lbValue v = lb_find_procedure_value_from_entity(p->module, param_value.proc_entity);
			if (v.value != nullptr) {
				return lb_emit_conv(p, v, parameter_type);
			}
		}
		if (is_type_constant_type(parameter_type)) {
			auto res = lb_const_value(p->module, parameter_type, param_value.value);
			return res;
		} else {
			ExactValue ev = param_value.value;
			lbValue arg = {};
			Type *type = type_of_expr(param_value.original_ast_expr);
			if (type != nullptr) {
				arg = lb_const_value(p->module, type, ev);
			} else {
				arg = lb_const_value(p->module, parameter_type, param_value.value);
			}
			return lb_emit_conv(p, arg, parameter_type);
		}

	case ParameterValue_Nil:
		return lb_const_nil(p->module, parameter_type);
	case ParameterValue_Location:
		{
			String proc_name = {};
			if (p->entity != nullptr) {
				proc_name = p->entity->token.string;
			}

			ast_node(ce, CallExpr, call_expression);
			TokenPos pos = ast_token(ce->proc).pos;

			return lb_emit_source_code_location_as_global(p, proc_name, pos);
		}
	case ParameterValue_Expression:
		{
			Ast *target_expr = caller_expression(call_expression, procedure_type, param_value);
			gbString expr = expr_to_string_exact(target_expr, permanent_allocator());
			return lb_const_string(p->module, make_string_c(expr));
		}

	case ParameterValue_Value:
		return lb_build_expr(p, param_value.runtime.expr);
	}
	return lb_const_nil(p->module, parameter_type);
}


gb_internal lbValue lb_build_call_expr_internal(lbProcedure *p, Ast *expr, lbValue *result_dsts = nullptr);

gb_internal lbValue lb_build_call_expr(lbProcedure *p, Ast *expr, lbValue *result_dsts) {
	expr = unparen_expr(expr);
	ast_node(ce, CallExpr, expr);

	lbValue res = lb_build_call_expr_internal(p, expr, result_dsts);

	if (ce->optional_ok_one) {
		GB_ASSERT(is_type_tuple(res.type));
		GB_ASSERT(res.type->Tuple.variables.count == 2);
		return lb_emit_struct_ev(p, res, 0);
	}
	return res;
}

gb_internal void lb_add_values_to_array(lbProcedure *p, Array<lbValue> *args, lbValue value, Type *c_vararg_type = nullptr) {
	if (is_type_tuple(value.type)) {
		for_array(i, value.type->Tuple.variables) {
			lbValue sub_value = lb_emit_struct_ev(p, value, cast(i32)i);
			if (c_vararg_type) {
				array_add(args, lb_emit_c_vararg(p, sub_value, c_vararg_type));
			} else {
				array_add(args, sub_value);
			}
		}
	} else {
		if (c_vararg_type) {
			array_add(args, lb_emit_c_vararg(p, value, c_vararg_type));
		} else {
			array_add(args, value);
		}
	}
}

gb_internal lbValue lb_build_variadic_slice(lbProcedure *p, TypeProc *pt, Slice<lbValue> var_args) {
	Type *slice_type = pt->params->Tuple.variables[pt->variadic_index]->type;
	GB_ASSERT(is_type_slice(slice_type));
	if (var_args.count == 0) {
		return lb_const_nil(p->module, slice_type);
	}

	Type *elem_type = slice_type->Slice.elem;
	lbAddr slice = {};

	for (auto const &vr : p->variadic_reuses) {
		if (are_types_identical(vr.slice_type, slice_type)) {
			slice = vr.slice_addr;
			break;
		}
	}

	DeclInfo *d = decl_info_of_entity(p->entity);
	if (d != nullptr && slice.addr.value == nullptr) {
		for (auto const &vr : d->proc->variadic_reuses) {
			if (are_types_identical(vr.slice_type, slice_type)) {
				#if LLVM_VERSION_MAJOR >= 13
					// NOTE(bill): No point wasting even more memory, just reuse this stack variable too
					if (p->variadic_reuses.count > 0) {
						slice = p->variadic_reuses[0].slice_addr;
					} else {
						slice = lb_add_local_generated(p, slice_type, true);
					}
					// NOTE(bill): Change the underlying type to match the specific type
					slice.addr.type = alloc_type_pointer(slice_type);
				#else
					slice = lb_add_local_generated(p, slice_type, true);
				#endif
				array_add(&p->variadic_reuses, lbVariadicReuseSlices{slice_type, slice});
				break;
			}
		}
	}

	lbValue base_array_ptr = p->variadic_reuse_base_array_ptr.addr;
	if (base_array_ptr.value == nullptr) {
		if (d != nullptr) {
			i64 max_bytes = d->proc->variadic_reuse_max_bytes;
			i64 max_align = gb_max(d->proc->variadic_reuse_max_align, 16);
			p->variadic_reuse_base_array_ptr = lb_add_local_generated(p, alloc_type_array(t_u8, max_bytes), true);
			lb_try_update_alignment(p->variadic_reuse_base_array_ptr.addr, cast(unsigned)max_align);
			base_array_ptr = p->variadic_reuse_base_array_ptr.addr;
		} else {
			base_array_ptr = lb_add_local_generated(p, alloc_type_array(elem_type, var_args.count), true).addr;
		}
	}

	if (slice.addr.value == nullptr) {
		slice = lb_add_local_generated(p, slice_type, true);
	}

	GB_ASSERT(base_array_ptr.value != nullptr);
	GB_ASSERT(slice.addr.value != nullptr);

	base_array_ptr = lb_emit_conv(p, base_array_ptr, alloc_type_pointer(alloc_type_array(elem_type, var_args.count)));

	// NOTE(bill): The arguments are already built and only their own conversions box here (not a call within them)
	bool prev_boxing_variadic_args = p->boxing_variadic_args;
	p->boxing_variadic_args = is_proc_variadic_any_call_only(pt);
	for_array(i, var_args) {
		lbValue addr = lb_emit_array_epi(p, base_array_ptr, cast(i32)i);
		lbValue var_arg = lb_emit_conv(p, var_args[i], elem_type);
		lb_emit_store(p, addr, var_arg);
	}
	p->boxing_variadic_args = prev_boxing_variadic_args;

	lbValue base_elem = lb_emit_array_epi(p, base_array_ptr, 0);
	lbValue len = lb_const_int(p->module, t_int, var_args.count);
	lb_fill_slice(p, slice, base_elem, len);

	return lb_addr_load(p, slice);
}

gb_internal lbValue lb_build_call_expr_internal(lbProcedure *p, Ast *expr, lbValue *result_dsts) {
	lbModule *m = p->module;

	TypeAndValue tv = type_and_value_of_expr(expr);

	ast_node(ce, CallExpr, expr);

	TypeAndValue proc_tv = type_and_value_of_expr(ce->proc);
	AddressingMode proc_mode = proc_tv.mode;
	if (proc_mode == Addressing_Type) {
		GB_ASSERT(ce->args.count == 1);
		lbValue x = lb_build_expr(p, ce->args[0]);
		lbValue y = lb_emit_conv(p, x, tv.type);
		y.type = tv.type;
		return y;
	}

	Ast *proc_expr = unparen_expr(ce->proc);
	Entity *proc_entity = entity_of_node(proc_expr);

	// NOTE(bill): An `any` boxed while building a call's arguments is tied to that call.
	// A builtin such as `append` may keep an `any` it is given: what it boxes is tied to no call.
	if (!build_context.internal_by_reference) {
		i32 call = 0;
		if (proc_mode != Addressing_Builtin) {
			p->call_count += 1;
			call = p->call_count;
		}
		array_add(&p->call_stack, call);
	}
	defer (if (!build_context.internal_by_reference) { array_pop(&p->call_stack); });

	if (proc_mode == Addressing_Builtin) {
		BuiltinProcId id = BuiltinProc_Invalid;
		if (proc_entity != nullptr) {
			id = cast(BuiltinProcId)proc_entity->Builtin.id;
		} else {
			id = BuiltinProc_DIRECTIVE;
		}
		return lb_build_builtin_proc(p, expr, tv, id);
	}

	bool is_objc_call = proc_entity && proc_entity->kind == Entity_Procedure && proc_entity->Procedure.is_objc_impl_or_import;

	// NOTE(bill): Regular call
	lbValue value = {};
	Entity *asm_template = nullptr;

	if (proc_entity != nullptr) {
		if (proc_entity->flags & EntityFlag_Disabled) {
			GB_ASSERT(tv.type == nullptr);
			return {};
		}
	}

	if (proc_expr->tav.mode == Addressing_Constant) {
		ExactValue v = proc_expr->tav.value();
		switch (v.kind) {
		case ExactValue_Integer:
			{
				u64 u = big_int_to_u64(&v.value_integer);
				lbValue x = {};
				x.value = LLVMConstInt(lb_type(m, t_uintptr), u, false);
				x.type = t_uintptr;
				x = lb_emit_conv(p, x, t_rawptr);
				value = lb_emit_conv(p, x, proc_expr->tav.type);
				break;
			}
		case ExactValue_Pointer:
			{
				u64 u = cast(u64)v.value_pointer;
				lbValue x = {};
				x.value = LLVMConstInt(lb_type(m, t_uintptr), u, false);
				x.type = t_uintptr;
				x = lb_emit_conv(p, x, t_rawptr);
				value = lb_emit_conv(p, x, proc_expr->tav.type);
				break;
			}
		}
	}
	Type *proc_value_type = nullptr;

	if (is_objc_call) {
		value.type = proc_tv.type;
		proc_value_type = value.type;
	} else if (value.value == nullptr) {
		Entity *found = entity_of_node(proc_expr);
		if (found && found->kind == Entity_AsmTemplate) {
			asm_template = found;
			proc_value_type = asm_template->type;
		} else {
			value = lb_build_expr(p, proc_expr);
			proc_value_type = value.type;
		}
	}

	Type *callee_type = proc_expr->tav.type;
	if (value.value != nullptr && callee_type != nullptr && callee_type != value.type &&
	    is_type_proc(callee_type) &&
	    (base_type(callee_type)->Proc.is_poly_specialized || are_types_identical(callee_type, value.type))) {
		// NOTE(bill): identical proc types may differ in parameter names which named arguments use
		value.type = callee_type;
		proc_value_type = callee_type;
	}

	GB_ASSERT(value.value != nullptr || is_objc_call || asm_template != nullptr);
	Type *proc_type_ = base_type(proc_value_type);
	GB_ASSERT(proc_type_->kind == Type_Proc);
	TypeProc *pt = &proc_type_->Proc;

	GB_ASSERT(ce->split_args != nullptr);

	auto args = array_make<lbValue>(permanent_allocator(), 0, pt->param_count);

	bool vari_expand = (ce->ellipsis.pos.line != 0);
	bool is_c_vararg = pt->c_vararg;
	bool has_tuple_positional_arg = false;
	if (pt->variadic && !is_c_vararg && !vari_expand) {
		for (Ast *arg : ce->split_args->positional) {
			TypeAndValue tav = type_and_value_of_expr(arg);
			if (is_type_tuple(tav.type)) {
				has_tuple_positional_arg = true;
				break;
			}
		}
	}

	if (has_tuple_positional_arg) {
		auto flat_args = array_make<lbValue>(heap_allocator());
		defer (array_free(&flat_args));

		for_array(i, ce->split_args->positional) {
			Entity *e = pt->params->Tuple.variables[gb_min(i, cast(isize)pt->variadic_index)];
			if (e->kind == Entity_TypeName) {
				array_add(&flat_args, lb_const_nil(p->module, e->type));
			} else if (e->kind == Entity_Constant) {
				array_add(&flat_args, lb_const_value(p->module, e->type, e->Constant.value));
			} else {
				GB_ASSERT(e->kind == Entity_Variable);
				lbValue arg = lb_build_expr(p, ce->split_args->positional[i]);
				lb_add_values_to_array(p, &flat_args, arg);
			}
		}

		isize fixed_count = pt->variadic_index;
		isize supplied_fixed_count = gb_min(fixed_count, flat_args.count);
		for (isize i = 0; i < supplied_fixed_count; i++) {
			array_add(&args, flat_args[i]);
		}
		array_resize(&args, fixed_count);

		auto var_args = slice(slice_from_array(flat_args), supplied_fixed_count, flat_args.count);
		array_add(&args, lb_build_variadic_slice(p, pt, var_args));
	} else for_array(i, ce->split_args->positional) {
		Entity *e = pt->params->Tuple.variables[i];
		if (e->kind == Entity_TypeName) {
			array_add(&args, lb_const_nil(p->module, e->type));
			continue;
		} else if (e->kind == Entity_Constant) {
			array_add(&args, lb_const_value(p->module, e->type, e->Constant.value));
			continue;
		}

		GB_ASSERT(e->kind == Entity_Variable);

		if (pt->variadic && pt->variadic_index == i) {
			lbValue variadic_args = lb_const_nil(p->module, e->type);
			auto variadic = slice(ce->split_args->positional, pt->variadic_index, ce->split_args->positional.count);
			if (variadic.count != 0) {
				// variadic call argument generation
				Type *slice_type = e->type;
				GB_ASSERT(slice_type->kind == Type_Slice);

				if (is_c_vararg) {
					GB_ASSERT(!vari_expand);

					Type *elem_type = slice_type->Slice.elem;

					for (Ast *var_arg : variadic) {
						lbValue arg = lb_build_expr(p, var_arg);
						if (is_type_any(elem_type)) {
							if (is_type_untyped_nil(arg.type)) {
								arg = lb_const_nil(p->module, t_rawptr);
							}
							lb_add_values_to_array(p, &args, arg, arg.type);
						} else {
							lb_add_values_to_array(p, &args, arg, elem_type);
						}
					}
					break;
				} else if (vari_expand) {
					GB_ASSERT(variadic.count == 1);
					variadic_args = lb_build_expr(p, variadic[0]);
					variadic_args = lb_emit_conv(p, variadic_args, slice_type);
				} else {
					auto var_args = array_make<lbValue>(heap_allocator(), 0, variadic.count);
					defer (array_free(&var_args));
					for (Ast *var_arg : variadic) {
						lbValue v = lb_build_expr(p, var_arg);
						lb_add_values_to_array(p, &var_args, v);
					}
					variadic_args = lb_build_variadic_slice(p, pt, slice_from_array(var_args));
				}
			}
			array_add(&args, variadic_args);

			break;
		} else {
			lbValue value = lb_build_expr(p, ce->split_args->positional[i]);
			lb_add_values_to_array(p, &args, value);
		}
	}

	if (!is_c_vararg) {
		array_resize(&args, pt->param_count);
	}

	for (Ast *arg : ce->split_args->named) {
		ast_node(fv, FieldValue, arg);
		GB_ASSERT(fv->field->kind == Ast_Ident);
		String name = fv->field->Ident.token.string;
		gb_unused(name);
		isize param_index = lookup_procedure_parameter(pt, name);
		GB_ASSERT(param_index >= 0);

		Entity *e = pt->params->Tuple.variables[param_index];
		if (e->kind == Entity_TypeName) {
			lbValue value = lb_const_nil(p->module, e->type);
			args[param_index] = value;
		} else if (is_c_vararg && pt->variadic && pt->variadic_index == param_index) {
			GB_ASSERT(param_index == pt->param_count-1);
			Type *slice_type = e->type;
			GB_ASSERT(slice_type->kind == Type_Slice);
			Type *elem_type = slice_type->Slice.elem;

			if (fv->value->kind == Ast_CompoundLit) {
				ast_node(literal, CompoundLit, fv->value);
				for (Ast *var_arg : literal->elems) {
					lbValue arg = lb_build_expr(p, var_arg);
					if (is_type_any(elem_type)) {
						if (is_type_untyped_nil(arg.type)) {
							arg = lb_const_nil(p->module, t_rawptr);
						}
						lb_add_values_to_array(p, &args, arg, arg.type);
					} else {
						lb_add_values_to_array(p, &args, arg, elem_type);
					}
				}
			} else {
				lbValue value = lb_build_expr(p, fv->value);
				GB_ASSERT(!is_type_tuple(value.type));
				lb_add_values_to_array(p, &args, value, value.type);
			}
		} else {
			lbValue value = lb_build_expr(p, fv->value);
			GB_ASSERT(!is_type_tuple(value.type));
			args[param_index] = value;
		}
	}


	if (pt->params != nullptr)  {
		isize min_count = pt->params->Tuple.variables.count;
		if (is_c_vararg) {
			min_count -= 1;
		}
		GB_ASSERT(args.count >= min_count);
		for_array(arg_index, pt->params->Tuple.variables) {
			Entity *e = pt->params->Tuple.variables[arg_index];
			if (pt->variadic && arg_index == pt->variadic_index) {
				if (!is_c_vararg && args[arg_index].value == 0) {
					args[arg_index] = lb_const_nil(p->module, e->type);
				}
				continue;
			}

			lbValue arg = args[arg_index];
			if (arg.value == nullptr && arg.type == nullptr) {
				switch (e->kind) {
				case Entity_TypeName:
					args[arg_index] = lb_const_nil(p->module, e->type);
					break;
				case Entity_Variable:
					args[arg_index] = lb_handle_param_value(p, e->type, e->Variable.param_value, pt, expr);
					break;

				case Entity_Constant:
					args[arg_index] = lb_const_value(p->module, e->type, e->Constant.value);
					break;
				default:
					GB_PANIC("Unknown entity kind %.*s\n", LIT(entity_strings[e->kind]));
				}
			} else {
				args[arg_index] = lb_emit_conv(p, arg, e->type);
			}
		}
	}

	isize final_count = is_c_vararg ? args.count : pt->param_count;
	auto call_args = array_slice(args, 0, final_count);

	if (is_objc_call) {
		return lb_handle_objc_auto_send(p, expr, slice(call_args, 0, call_args.count));
	}


	ProcInlining inlining = ce->inlining;
	ProcTailing tailing = ce->tailing;

	if (tailing == ProcTailing_none &&
	    proc_entity && proc_entity->kind == Entity_Procedure &&
	    proc_entity->decl_info &&
	    proc_entity->decl_info->proc_lit) {
		ast_node(pl, ProcLit, proc_entity->decl_info->proc_lit);

		if (pl->inlining != ProcInlining_none) {
			inlining = pl->inlining;
		}

		if (pl->tailing != ProcTailing_none) {
			tailing = pl->tailing;
		}
	}

	if (asm_template != nullptr) {
		GB_ASSERT(value.value == nullptr);
		return lb_emit_asm_template_call(p, asm_template, call_args);
	} else {
		return lb_emit_call(p, value, call_args, inlining, tailing, result_dsts);
	}
}

