#define LB_ENABLE_BASIC_RVO       true                     // `return call()`
#define LB_ENABLE_DECLARATION_RVO true                     // `x := call()`
#define LB_ENABLE_ADVANCED_RVO    build_context.enable_rvo // `x = call()`

// NOTE(bill): Orders entities by their canonical type
gb_internal i32 lb_entity_type_cmp(Entity *x, Entity *y) {
	Type *xt = proc_entity_full_type(x);
	Type *yt = proc_entity_full_type(y);
	if (xt == yt || xt == nullptr || yt == nullptr) {
		return 0;
	}
	u64 hx = type_hash_canonical_type(xt);
	u64 hy = type_hash_canonical_type(yt);
	if (hx != hy) {
		return hx < hy ? -1 : +1;
	}
	// NOTE(bill): Polymorphic instances share their declaration's token, so this is what tells them apart deterministically
	TEMPORARY_ALLOCATOR_GUARD();
	return string_compare(type_to_canonical_string(temporary_allocator(), xt),
	                      type_to_canonical_string(temporary_allocator(), yt));
}

gb_internal GB_COMPARE_PROC(lb_polymorphic_instance_cmp) {
	return lb_entity_type_cmp(*cast(Entity **)a, *cast(Entity **)b);
}

gb_internal LLVMValueRef lb_coerce_fields_load(lbProcedure *p, lbValue x, lbArgType const *arg);
gb_internal LLVMValueRef lb_rebuild_from_leaves(lbProcedure *p, LLVMValueRef value, LLVMTypeRef type);
gb_internal LLVMValueRef lb_split_vector(lbProcedure *p, LLVMValueRef value, LLVMTypeRef type);
gb_internal isize        lb_append_tuple_values(lbProcedure *p, Array<lbValue> *dst_values, lbValue src_value);

// NOTE(bill): @RVO The callee's function type when the call returns any result through memory the caller passes, nullptr otherwise.
gb_internal lbFunctionType *lb_call_result_slots(lbProcedure *p, Ast *call_expr, Type **proc_type_) {
	GB_ASSERT(call_expr->kind == Ast_CallExpr);
	Ast *proc_expr = unparen_expr(call_expr->CallExpr.proc);
	TypeAndValue proc_tv = type_and_value_of_expr(proc_expr);
	if (proc_tv.mode == Addressing_Type || proc_tv.mode == Addressing_Builtin) {
		return nullptr;
	}
	Entity *proc_entity = entity_of_node(proc_expr);
	if (proc_entity != nullptr) {
		// NOTE(bill): Objective-C sends and asm templates return their value and ignore the sret destination
		if (proc_entity->kind == Entity_AsmTemplate) {
			return nullptr;
		}
		if (proc_entity->kind == Entity_Procedure && proc_entity->Procedure.is_objc_impl_or_import) {
			return nullptr;
		}
		// NOTE(bill): A deferred procedure takes the result as it was when the call returned.
		// It must not see later changes to `x`, and `return call()` would skip running it.
		if (entity_has_deferred_procedure(proc_entity)) {
			return nullptr;
		}
	}
	Type *pt = base_type(proc_tv.type);
	if (pt == nullptr || pt->kind != Type_Proc || pt->Proc.results == nullptr) {
		return nullptr;
	}
	lbFunctionType *callee_ft = lb_get_function_type(p->module, pt);
	if (callee_ft->ret.kind != lbArg_Indirect && callee_ft->multiple_return_original_type == nullptr) {
		return nullptr;
	}
	*proc_type_ = pt;
	return callee_ft;
}

// NOTE(bill): @RVO Check if a call expression returns by sret with a return type matching dst_type.
// Returns the callee's function type if eligible for copy elision, nullptr otherwise.
gb_internal lbFunctionType *lb_call_sret_eligible(lbProcedure *p, Ast *call_expr, Type *dst_type) {
	Type *pt = nullptr;
	lbFunctionType *callee_ft = lb_call_result_slots(p, call_expr, &pt);
	if (callee_ft == nullptr || callee_ft->ret.kind != lbArg_Indirect) {
		return nullptr;
	}
	Type *callee_ret = reduce_tuple_to_single_type(pt->Proc.results);
	if (callee_ret == nullptr || !are_types_identical(dst_type, callee_ret)) {
		return nullptr;
	}
	return callee_ft;
}

// NOTE(bill): Whether result `index` of `result_count` comes back through memory the caller passes.
// Split results go through pointers, and the last result through the `sret`.
// Without split results, a tuple comes back whole, in registers or in one `sret`.
gb_internal bool lb_result_in_memory(lbFunctionType *ft, isize index, isize result_count) {
	if (result_count > 1 && ft->multiple_return_original_type == nullptr) {
		return false;
	}
	if (index+1 < result_count) {
		return true;
	}
	return ft->ret.kind == lbArg_Indirect;
}

// NOTE(bill): @RVO for `x := call()`, `a, b := call()`, and `x := call() or_return`.
// A result the callee returns through memory goes straight into its variable.
// Nothing else can see the variable yet.
// Returns false, building nothing, when no result does.
gb_internal bool lb_build_declaration_rvo(lbProcedure *p, AstValueDecl *vd) {
	Ast *value = unparen_expr(vd->values[0]);
	bool or_return = value->kind == Ast_OrReturnExpr;
	Ast *call = or_return ? unparen_expr(value->OrReturnExpr.expr) : value;
	if (call->kind != Ast_CallExpr) {
		return false;
	}

	Type *pt = nullptr;
	lbFunctionType *ft = lb_call_result_slots(p, call, &pt);
	if (ft == nullptr) {
		return false;
	}
	TypeTuple *results = &pt->Proc.results->Tuple;
	isize result_count = results->variables.count;

	// NOTE(bill): The names take the results in order.
	// `or_return` takes the last result, and an `#optional_ok` call with one name takes only the first.
	// With three or more results `or_return` copies the others into a tuple first.
	// That form is left as it is.
	isize name_count = vd->names.count;
	if (or_return) {
		if (result_count != 2 || name_count != 1) {
			return false;
		}
	} else if (call->CallExpr.optional_ok_one) {
		if (name_count != 1) {
			return false;
		}
	} else if (name_count != result_count) {
		return false;
	}

	// NOTE(bill): An Odin callee writes all of a result before it returns, padding included.
	// A C one need not write the padding.
	bool odin_callee = is_calling_convention_odin(ft->calling_convention);

	auto dsts = slice_make<lbValue>(temporary_allocator(), result_count);
	bool any_dst = false;
	for_array(i, vd->names) {
		Ast *name = vd->names[i];
		if (is_blank_ident(name) || !lb_result_in_memory(ft, i, result_count)) {
			continue;
		}
		Entity *e = entity_of_node(name);
		if (e == nullptr || !are_types_identical(e->type, results->variables[i]->type)) {
			continue;
		}
		if (e == p->sret_rvo_entity) {
			dsts[i] = p->return_ptr.addr;
			lb_add_entity(p->module, e, dsts[i]);
			lb_add_debug_local_variable(p, dsts[i].value, e->type, e->token);
		} else {
			dsts[i] = lb_add_local(p, e->type, e, !odin_callee, odin_callee).addr;
		}
		any_dst = true;
	}
	if (!any_dst) {
		return false;
	}

	lbValue res = {};
	if (or_return) {
		res = lb_emit_or_return(p, call, type_and_value_of_expr(value), dsts.data);
	} else {
		res = lb_build_call_expr(p, call, dsts.data);
	}

	auto inits = array_make<lbValue>(temporary_allocator(), 0, name_count);
	lb_append_tuple_values(p, &inits, res);
	GB_ASSERT(inits.count == name_count);
	for_array(i, vd->names) {
		Ast *name = vd->names[i];
		if (is_blank_ident(name) || dsts[i].value != nullptr) {
			continue;
		}
		Entity *e = entity_of_node(name);
		bool force_no_init = lb_emit_store_writes_every_byte(p, e->type, inits[i]);
		lbAddr lval = lb_add_local(p, e->type, e, false, force_no_init);
		lb_addr_store(p, lval, inits[i]);
	}
	return true;
}

// NOTE(bill): @RVO `sret` scan for `x := call(); ...; return x` pattern.
// When matched, `x` alloca will be the sret pointer itself, eliminating
// the copy from `x` to the sret buffer on return.
gb_internal void lb_scan_for_sret_rvo(lbProcedure *p) {
	if (p->body == nullptr || p->body->kind != Ast_BlockStmt) {
		return;
	}
	Type *proc_type = p->type;
	if (proc_type->Proc.result_count != 1 || proc_type->Proc.results == nullptr) {
		return;
	}
	lbFunctionType *ft = lb_get_function_type(p->module, proc_type);
	if (ft->ret.kind != lbArg_Indirect) {
		return;
	}

	Slice<Ast *> stmts = p->body->BlockStmt.stmts;
	if (stmts.count < 2) {
		return;
	}

	// Last stmt must be `return x` where x is an identifier
	Ast *last = stmts[stmts.count - 1];
	if (last->kind != Ast_ReturnStmt) {
		return;
	}
	Slice<Ast *> results = last->ReturnStmt.results;
	if (results.count != 1) {
		return;
	}
	Ast *ret_expr = unparen_expr(results[0]);
	if (ret_expr->kind != Ast_Ident) {
		return;
	}
	Entity *ret_entity = entity_of_node(ret_expr);
	if (ret_entity == nullptr || ret_entity->kind != Entity_Variable) {
		return;
	}

	Type *ret_type = reduce_tuple_to_single_type(proc_type->Proc.results);
	if (ret_type == nullptr || !are_types_identical(ret_entity->type, ret_type)) {
		return;
	}

	// Walk backwards from the second-to-last stmt to find `x := call()`
	// Everything between must be safe (no reassignment of x, no control flow)
	i64 decl_index = -1;
	for (i64 i = stmts.count - 2; i >= 0; i--) {
		Ast *stmt = stmts[i];
		switch (stmt->kind) {
		case Ast_ValueDecl: {
			AstValueDecl *vd = &stmt->ValueDecl;
			if (!vd->is_mutable) {
				// constant decl — safe, keep scanning
				continue;
			}
			if (vd->names.count == 1 && vd->values.count == 1) {
				Entity *e = entity_of_node(vd->names[0]);
				if (e == ret_entity) {
					Ast *rhs = unparen_expr(vd->values[0]);
					// NOTE(bill): the caller's return slot only has the type's alignment and not @(align=N)'s
					if (rhs->kind == Ast_CallExpr &&
					    e->Variable.custom_align == 0 &&
					    lb_call_sret_eligible(p, rhs, e->type)) {
						decl_index = i;
					}
					goto done_scanning;
				}
			}
			// Some other mutable ValueDecl — safe as long as it doesn't involve ret_entity
			for (Ast *name : vd->names) {
				if (entity_of_node(name) == ret_entity) {
					goto done_scanning;
				}
			}
			continue;
		}
		case Ast_ExprStmt:
			// Expression statements (reads, function calls) are safe
			continue;
		case Ast_AssignStmt: {
			// Check if any lhs is our entity
			for (Ast *lhs : stmt->AssignStmt.lhs) {
				Ast *l = unparen_expr(lhs);
				if (l->kind == Ast_Ident && entity_of_node(l) == ret_entity) {
					goto done_scanning;
				}
			}
			continue;
		}
		default:
			// Control flow or anything else — bail
			goto done_scanning;
		}
	}
done_scanning:
	if (decl_index >= 0) {
		p->sret_rvo_entity = ret_entity;
	}
}

gb_internal void lb_build_constant_value_decl(lbProcedure *p, AstValueDecl *vd) {
	if (vd == nullptr || vd->is_mutable) {
		return;
	}

	for (Ast *ident : vd->names) {
		GB_ASSERT(ident->kind == Ast_Ident);
		Entity *e = entity_of_node(ident);
		GB_ASSERT(e != nullptr);
		if (e->kind != Entity_TypeName) {
			continue;
		}

		bool polymorphic_struct = false;
		if (e->type != nullptr && e->kind == Entity_TypeName) {
			Type *bt = base_type(e->type);
			if (bt->kind == Type_Struct) {
				polymorphic_struct = bt->Struct.is_polymorphic;
			}
		}

		if (!polymorphic_struct && e->min_dep_count.load(std::memory_order_relaxed) == 0) {
			continue;
		}

		if (e->ir_mangled_name.load() != nullptr) {
			// NOTE(bill): Already set
			continue;
		}

		String name = lb_get_entity_name(p->module, e);
		gb_unused(name);
	}

	for_array(i, vd->names) {
		Ast *ident = vd->names[i];
		GB_ASSERT(ident->kind == Ast_Ident);
		Entity *e = entity_of_node(ident);
		GB_ASSERT(e != nullptr);
		if (e->kind != Entity_Procedure) {
			continue;
		}
		GB_ASSERT (vd->values[i] != nullptr);

		Ast *value = unparen_expr(vd->values[i]);
		if (value->kind != Ast_ProcLit) {
			continue; // It's an alias
		}

		DeclInfo *decl = decl_info_of_entity(e);
		ast_node(pl, ProcLit, decl->proc_lit);
		if (pl->body != nullptr) {
			GenProcsData *gpd = e->Procedure.gen_procs;
			if (gpd) {
				rw_mutex_shared_lock(&gpd->mutex);
				// NOTE)bill):: build the instances by type, not in the order they were instantiated, which varies
				TEMPORARY_ALLOCATOR_GUARD();
				auto procs = array_clone(temporary_allocator(), gpd->procs);
				rw_mutex_shared_unlock(&gpd->mutex);
				array_sort(procs, lb_polymorphic_instance_cmp);
				for (Entity *e : procs) {
					if (e->min_dep_count.load(std::memory_order_relaxed) == 0) {
						continue;
					}
					DeclInfo *d = decl_info_of_entity(e);
					lb_build_nested_proc(p, &d->proc_lit->ProcLit, e);
				}
			} else {
				lb_build_nested_proc(p, pl, e);
			}
		} else {

			// FFI - Foreign function interace
			String original_name = e->token.string;
			String name = original_name;

			if (e->Procedure.is_foreign) {
				lb_add_foreign_library_path(p->module, e->Procedure.foreign_library);
			}

			if (e->Procedure.link_name.len > 0) {
				name = e->Procedure.link_name;
			}

			lbValue *prev_value = string_map_get(&p->module->members, name);
			if (prev_value != nullptr) {
				// NOTE(bill): Don't do mutliple declarations in the IR
				lb_add_entity(p->module, e, *prev_value);
				continue;
			}

			e->Procedure.link_name = name;

			lbProcedure *nested_proc = lb_create_procedure(p->module, e);

			lbValue value = {};
			value.value = nested_proc->value;
			value.type = nested_proc->type;

			mpsc_enqueue(&p->module->procedures_to_generate, nested_proc);
			array_add(&p->children, nested_proc);
			string_map_set(&p->module->members, name, value);
		}
	}
}


gb_internal void lb_build_stmt_list(lbProcedure *p, Slice<Ast *> const &stmts) {
	for (Ast *stmt : stmts) {
		switch (stmt->kind) {
		case_ast_node(vd, ValueDecl, stmt);
			lb_build_constant_value_decl(p, vd);
		case_end;
		case_ast_node(fb, ForeignBlockDecl, stmt);
			ast_node(block, BlockStmt, fb->body);
			lb_build_stmt_list(p, block->stmts);
		case_end;
		}
	}
	for (Ast *stmt : stmts) {
		lb_build_stmt(p, stmt);
	}
}



gb_internal lbBranchBlocks lb_lookup_branch_blocks(lbProcedure *p, Ast *ident) {
	GB_ASSERT(ident->kind == Ast_Ident);
	Entity *e = entity_of_node(ident);
	GB_ASSERT(e->kind == Entity_Label);
	for (lbBranchBlocks const &b : p->branch_blocks) {
		if (b.label == e->Label.node) {
			return b;
		}
	}

	GB_PANIC("Unreachable");
	lbBranchBlocks empty = {};
	return empty;
}

gb_internal lbTargetList *lb_push_target_list(lbProcedure *p, Ast *label, lbBlock *break_, lbBlock *continue_, lbBlock *fallthrough_) {
	lbTargetList *tl = permanent_alloc_item<lbTargetList>();
	tl->prev = p->target_list;
	tl->break_ = break_;
	tl->continue_ = continue_;
	tl->fallthrough_ = fallthrough_;
	p->target_list = tl;

	if (label != nullptr) { // Set label blocks
		GB_ASSERT(label->kind == Ast_Label);

		for (lbBranchBlocks &b : p->branch_blocks) {
			GB_ASSERT(b.label != nullptr && label != nullptr);
			GB_ASSERT(b.label->kind == Ast_Label);
			if (b.label == label) {
				b.break_    = break_;
				b.continue_ = continue_;
				return tl;
			}
		}

		GB_PANIC("Unreachable");
	}

	return tl;
}

gb_internal void lb_pop_target_list(lbProcedure *p) {
	p->target_list = p->target_list->prev;
}

// NOTE: lifetime_scope=true means that this scope ends exactly where
// lb_close_scope is called for it, which is what makes it safe to mark
// named locals with llvm.lifetime.start/llvm.lifetime.end;
// (it is NOT true for the scope a loop statement opens for its own variables)
gb_internal void lb_open_scope(lbProcedure *p, Scope *s, bool lifetime_scope=false) {
	lbModule *m = p->module;
	if (m->debug_builder) {
		LLVMMetadataRef curr_metadata = lb_get_llvm_metadata(m, s);
		if (s != nullptr && s->node != nullptr && curr_metadata == nullptr) {
			Token token = ast_token(s->node);
			unsigned line = cast(unsigned)token.pos.line;
			unsigned column = cast(unsigned)token.pos.column;

			LLVMMetadataRef file = nullptr;
			AstFile *ast_file = s->node->file();
			if (ast_file != nullptr) {
				file = lb_get_file_metadata(m, ast_file);
			}
			LLVMMetadataRef scope = nullptr;
			if (p->scope_stack.count > 0) {
				scope = lb_get_llvm_metadata(m, p->scope_stack[p->scope_stack.count-1]);
			}
			if (scope == nullptr) {
				scope = lb_get_llvm_metadata(m, p);
			}
			GB_ASSERT_MSG(scope != nullptr, "%.*s", LIT(p->name));

			if (m->debug_builder) {
				LLVMMetadataRef res = LLVMDIBuilderCreateLexicalBlock(m->debug_builder, scope,
					file, line, column
				);
				lb_set_llvm_metadata(m, s, res);
			}
		}
	}

	GB_ASSERT(s != nullptr);
	p->curr_scope = s;
	p->scope_index += 1;
	array_add(&p->scope_stack, s);
	array_add(&p->lifetime_scopes, lifetime_scope);
}

gb_internal void lb_close_scope(lbProcedure *p, lbDeferExitKind kind, lbBlock *block, Ast *node, bool pop_stack=true) {
	GB_ASSERT(p->scope_stack.count == p->lifetime_scopes.count);
	lb_emit_defer_stmts(p, kind, block, node);
	GB_ASSERT(p->scope_index > 0);

	// NOTE(bill): Remove `context`s made in that scope
	while (p->context_stack.count > 0) {
		lbContextData *ctx = &p->context_stack[p->context_stack.count-1];
		if (ctx->scope_index >= p->scope_index) {
			array_pop(&p->context_stack);
		} else {
			break;
		}

	}

	if (p->curr_scope) {
		p->curr_scope = p->curr_scope->parent;
	}

	p->scope_index -= 1;
	array_pop(&p->scope_stack);
	array_pop(&p->lifetime_scopes);
}

gb_internal void lb_build_when_stmt(lbProcedure *p, AstWhenStmt *ws) {
	TypeAndValue tv = type_and_value_of_expr(ws->cond);
	GB_ASSERT(is_type_boolean(tv.type));
	GB_ASSERT(tv.value.kind == ExactValue_Bool);
	if (tv.value.value_bool) {
		lb_build_stmt_list(p, ws->body->BlockStmt.stmts);
	} else if (ws->else_stmt) {
		switch (ws->else_stmt->kind) {
		case Ast_BlockStmt:
			lb_build_stmt_list(p, ws->else_stmt->BlockStmt.stmts);
			break;
		case Ast_WhenStmt:
			lb_build_when_stmt(p, &ws->else_stmt->WhenStmt);
			break;
		default:
			GB_PANIC("Invalid 'else' statement in 'when' statement");
			break;
		}
	}
}



gb_internal void lb_build_range_indexed(lbProcedure *p, lbValue expr, Type *val_type, lbValue count_ptr,
                                        lbValue *val_, lbValue *idx_, lbBlock **loop_, lbBlock **done_,
                                        bool is_reverse, i64 unroll_count=0, lbAddr const *soa_elem=nullptr) {
	lbModule *m = p->module;

	// when ranging over an #soa element rather than an array, expr is unused, there being no array
	// to point at, so expr_type (the [N]T being ranged over) comes from the container's soa_elem
	bool const is_soa_elem = soa_elem != nullptr && soa_elem->kind == lbAddr_SoaVariable;

	lbValue count = {};
	Type *expr_type = nullptr;
	if (is_soa_elem) {
		expr_type = base_type(lb_soa_variable_elem_type(*soa_elem));
	} else {
		expr_type = base_type(type_deref(expr.type));
	}
	switch (expr_type->kind) {
	case Type_Array:
		count = lb_const_int(m, t_int, expr_type->Array.count);
		break;
	}

	lbValue val = {};
	lbValue idx = {};
	lbBlock *loop = nullptr;
	lbBlock *done = nullptr;
	lbBlock *body = nullptr;

	loop = lb_create_block(p, "for.index.loop");
	body = lb_create_block(p, "for.index.body");
	done = lb_create_block(p, "for.index.done");

	lbAddr index = lb_add_local_generated(p, t_int, false);

	if (!is_reverse) {
		/*
			for x, i in array {
				...
			}

			i := -1
			for {
				i += 1
				if !(i < len(array)) {
					break
				}
				#no_bounds_check x := array[i]
				...
			}
		*/

		lb_addr_store(p, index, lb_const_int(m, t_int, cast(u64)-1));

		lb_emit_jump(p, loop);
		lb_start_block(p, loop);

		lbValue incr = lb_emit_arith(p, Token_Add, lb_addr_load(p, index), lb_const_int(m, t_int, 1), t_int);
		lb_addr_store(p, index, incr);

		if (count.value == nullptr) {
			GB_ASSERT(count_ptr.value != nullptr);
			count = lb_emit_load(p, count_ptr);
		}
		lbValue cond = lb_emit_comp(p, Token_Lt, incr, count);
		lb_emit_if(p, cond, body, done);
	} else {
		// NOTE(bill): REVERSED LOGIC
		/*
			#reverse for x, i in array {
				...
			}

			i := len(array)
			for {
				i -= 1
				if i < 0 {
					break
				}
				#no_bounds_check x := array[i]
				...
			}
		*/

		if (count.value == nullptr) {
			GB_ASSERT(count_ptr.value != nullptr);
			count = lb_emit_load(p, count_ptr);
		}
		count = lb_emit_conv(p, count, t_int);
		lb_addr_store(p, index, count);

		lb_emit_jump(p, loop);
		lb_start_block(p, loop);

		lbValue incr = lb_emit_arith(p, Token_Sub, lb_addr_load(p, index), lb_const_int(m, t_int, 1), t_int);
		lb_addr_store(p, index, incr);

		lbValue anti_cond = lb_emit_comp(p, Token_Lt, incr, lb_const_int(m, t_int, 0));
		lb_emit_if(p, anti_cond, done, body);
	}

	lb_start_block(p, body);

	idx = lb_addr_load(p, index);
	switch (expr_type->kind) {
	case Type_Array: {
		if (val_type != nullptr) {
			if (is_soa_elem) {
				lbValue ptr = lb_soa_array_component_elem_ptr(p, *soa_elem, idx, expr_type->Array.count);
				lbAddr component = lb_addr_soa_field_elem(ptr);
				val = lb_emit_load(p, component.addr);
			} else {
				val = lb_emit_load(p, lb_emit_array_ep(p, expr, idx));
			}
		}
		break;
	}
	case Type_EnumeratedArray: {
		if (val_type != nullptr) {
			val = lb_emit_load(p, lb_emit_array_ep(p, expr, idx));
		}
		// NOTE(bill): Override the idx value for the enumeration
		// this does not depend on the value operand, which may be blank
		Type *index_type = expr_type->EnumeratedArray.index;
		if (compare_exact_values(Token_NotEq, *expr_type->EnumeratedArray.min_value, exact_value_u64(0))) {
			idx = lb_emit_arith(p, Token_Add, idx, lb_const_value(m, index_type, *expr_type->EnumeratedArray.min_value), index_type);
		}
		break;
	}
	case Type_FixedCapacityDynamicArray: {
		if (val_type != nullptr) {
			lbValue data = lb_emit_struct_ep(p, expr, 0);
			val = lb_emit_load(p, lb_emit_array_ep(p, data, idx));
		}
		break;
	}

	case Type_Slice: {
		if (val_type != nullptr) {
			lbValue elem = lb_slice_elem(p, expr);
			val = lb_emit_load(p, lb_emit_ptr_offset(p, elem, idx));
		}
		break;
	}
	case Type_DynamicArray: {
		if (val_type != nullptr) {
			lbValue elem = lb_emit_struct_ep(p, expr, 0);
			elem = lb_emit_load(p, elem);
			val = lb_emit_load(p, lb_emit_ptr_offset(p, elem, idx));
		}
		break;
	}
	case Type_Struct: {
		GB_ASSERT(is_type_soa_struct(expr_type));
		break;
	}

	default:
		GB_PANIC("Cannot do range_indexed of %s", type_to_string(expr_type));
		break;
	}

	if (val_)  *val_  = val;
	if (idx_)  *idx_  = idx;
	if (loop_) *loop_ = loop;
	if (done_) *done_ = done;
}

gb_internal lbValue lb_map_cell_index_static(lbProcedure *p, Type *type, lbValue cells_ptr, lbValue index) {
	i64 size, len;
	i64 elem_sz = type_size_of(type);
	map_cell_size_and_len(type, &size, &len);

	index = lb_emit_conv(p, index, t_uintptr);

	if (size == len*elem_sz) {
		lbValue elems_ptr = lb_emit_conv(p, cells_ptr, alloc_type_pointer(type));
		return lb_emit_ptr_offset(p, elems_ptr, index);
	}

	lbValue cell_index = {};
	lbValue data_index = {};

	lbValue size_const = lb_const_int(p->module, t_uintptr, size);
	lbValue len_const = lb_const_int(p->module, t_uintptr, len);

	if (is_power_of_two(len)) {
		u64 log2_len = floor_log2(cast(u64)len);
		cell_index = log2_len == 0 ? index : lb_emit_arith(p, Token_Shr, index, lb_const_int(p->module, t_uintptr, log2_len), t_uintptr);
		data_index = lb_emit_arith(p, Token_And, index, lb_const_int(p->module, t_uintptr, len-1), t_uintptr);
	} else {
		cell_index = lb_emit_arith(p, Token_Quo, index, len_const, t_uintptr);
		data_index = lb_emit_arith(p, Token_Mod, index, len_const, t_uintptr);
	}

	lbValue elems_ptr = lb_emit_conv(p, cells_ptr, t_uintptr);
	lbValue cell_offset = lb_emit_arith(p, Token_Mul, size_const, cell_index, t_uintptr);
	elems_ptr = lb_emit_arith(p, Token_Add, elems_ptr, cell_offset, t_uintptr);

	elems_ptr = lb_emit_conv(p, elems_ptr, alloc_type_pointer(type));

	return lb_emit_ptr_offset(p, elems_ptr, data_index);
}

gb_internal lbValue lb_map_hash_is_valid(lbProcedure *p, lbValue hash) {
	// N :: size_of(uintptr)*8 - 1
	// (hash != 0) & (hash>>N == 0)

	u64 top_bit_index = cast(u64)(type_size_of(t_uintptr)*8 - 1);
	lbValue shift_amount = lb_const_int(p->module, t_uintptr, top_bit_index);
	lbValue zero = lb_const_int(p->module, t_uintptr, 0);

	lbValue not_empty = lb_emit_comp(p, Token_NotEq, hash, zero);

	lbValue not_deleted = lb_emit_arith(p, Token_Shr, hash, shift_amount, t_uintptr);
	not_deleted = lb_emit_comp(p, Token_CmpEq, not_deleted, zero);

	return lb_emit_arith(p, Token_And, not_deleted, not_empty, t_uintptr);
}

// The address of the value a range statement iterates over.
// For a map index (`for x in m[key]`) the map lookup gives nil when the key is missing;
// iterate over a zeroed local instead, as reading `m[key]` would give the zero value.
// A found value is iterated in place, without a copy.
gb_internal lbValue lb_range_addr_get_ptr(lbProcedure *p, lbAddr const &addr) {
	lbValue ptr = lb_addr_get_ptr(p, addr);
	if (addr.kind == lbAddr_Map) {
		lbValue zero  = lb_add_local_generated(p, type_deref(ptr.type), true).addr;
		lbValue found = lb_emit_comp_against_nil(p, Token_NotEq, ptr);
		ptr = lb_emit_select(p, found, ptr, zero);
	}
	return ptr;
}

gb_internal void lb_build_range_map(lbProcedure *p, lbValue expr, Type *val_type,
                                    lbValue *val_, lbValue *key_, lbBlock **loop_, lbBlock **done_) {
	lbModule *m = p->module;

	Type *type = base_type(type_deref(expr.type));
	GB_ASSERT(type->kind == Type_Map);

	lbValue idx = {};
	lbBlock *loop = nullptr;
	lbBlock *done = nullptr;
	lbBlock *body = nullptr;
	lbBlock *hash_check = nullptr;


	lbAddr index = lb_add_local_generated(p, t_int, false);
	lb_addr_store(p, index, lb_const_int(m, t_int, cast(u64)-1));

	loop = lb_create_block(p, "for.index.loop");
	lb_emit_jump(p, loop);
	lb_start_block(p, loop);

	lbValue incr = lb_emit_arith(p, Token_Add, lb_addr_load(p, index), lb_const_int(m, t_int, 1), t_int);
	lb_addr_store(p, index, incr);

	hash_check = lb_create_block(p, "for.index.hash_check");
	body = lb_create_block(p, "for.index.body");
	done = lb_create_block(p, "for.index.done");

	lbValue map_value = lb_emit_load(p, expr);
	lbValue capacity = lb_map_cap(p, map_value);
	lbValue cond = lb_emit_comp(p, Token_Lt, incr, capacity);
	lb_emit_if(p, cond, hash_check, done);
	lb_start_block(p, hash_check);

	idx = lb_addr_load(p, index);

	lbValue ks = lb_map_data_uintptr(p, map_value);
	lbValue vs = lb_emit_conv(p, lb_map_cell_index_static(p, type->Map.key, ks, capacity), alloc_type_pointer(type->Map.value));
	lbValue hs = lb_emit_conv(p, lb_map_cell_index_static(p, type->Map.value, vs, capacity), alloc_type_pointer(t_uintptr));

	// NOTE(bill): no need to use lb_map_cell_index_static for that hashes
	// since it will always be packed without padding into the cells
	lbValue hash = lb_emit_load(p, lb_emit_ptr_offset(p, hs, idx));

	lbValue hash_cond = lb_map_hash_is_valid(p, hash);
	lb_emit_if(p, hash_cond, body, loop);
	lb_start_block(p, body);


	lbValue key_ptr = lb_map_cell_index_static(p, type->Map.key, ks, idx);
	lbValue val_ptr = lb_map_cell_index_static(p, type->Map.value, vs, idx);
	lbValue key = lb_emit_load(p, key_ptr);
	lbValue val = lb_emit_load(p, val_ptr);

	if (val_)  *val_  = val;
	if (key_)  *key_  = key;
	if (loop_) *loop_ = loop;
	if (done_) *done_ = done;
}



gb_internal void lb_build_range_string(lbProcedure *p, lbValue expr, Type *val_type,
                                       lbValue *val_, lbValue *idx_, lbBlock **loop_, lbBlock **done_,
                                       bool is_reverse) {
	lbModule *m = p->module;
	lbValue count = lb_const_int(m, t_int, 0);
	Type *expr_type = base_type(expr.type);
	switch (expr_type->kind) {
	case Type_Basic:
		count = lb_string_len(p, expr);
		break;
	default:
		GB_PANIC("Cannot do range_string of %s", type_to_string(expr_type));
		break;
	}

	lbValue val = {};
	lbValue idx = {};
	lbBlock *loop = nullptr;
	lbBlock *done = nullptr;
	lbBlock *body = nullptr;

	loop = lb_create_block(p, "for.string.loop");
	body = lb_create_block(p, "for.string.body");
	done = lb_create_block(p, "for.string.done");

	lbAddr offset_ = lb_add_local_generated(p, t_int, false);
	lbValue offset = {};
	lbValue cond = {};

	if (!is_reverse) {
		/*
			for c, offset in str {
				...
			}

			offset := 0
			for offset < len(str) {
				c, _w := string_decode_rune(str[offset:])
				...
				offset += _w
			}
		*/
		lb_addr_store(p, offset_, lb_const_int(m, t_int, 0));

		lb_emit_jump(p, loop);
		lb_start_block(p, loop);


		offset = lb_addr_load(p, offset_);
		cond = lb_emit_comp(p, Token_Lt, offset, count);
	} else {
		// NOTE(bill): REVERSED LOGIC
		/*
			#reverse for c, offset in str {
				...
			}

			offset := len(str)
			for offset > 0 {
				c, _w := string_decode_last_rune(str[:offset])
				offset -= _w
				...
			}
		*/
		lb_addr_store(p, offset_, count);

		lb_emit_jump(p, loop);
		lb_start_block(p, loop);

		offset = lb_addr_load(p, offset_);
		cond = lb_emit_comp(p, Token_Gt, offset, lb_const_int(m, t_int, 0));
	}
	lb_emit_if(p, cond, body, done);
	lb_start_block(p, body);


	lbAddr rune_ = lb_add_local_generated(p, t_rune, false);
	lbAddr width_ = lb_add_local_generated(p, t_int, false);
	lbBlock *ascii_block   = lb_create_block(p, "for.string.ascii");
	lbBlock *decode_block  = lb_create_block(p, "for.string.decode");
	lbBlock *decoded_block = lb_create_block(p, "for.string.decoded");

	lbValue str_elem = lb_string_elem(p, expr);
	lbValue byte_ptr = {};
	if (!is_reverse) {
		byte_ptr = lb_emit_ptr_offset(p, str_elem, offset);
	} else {
		byte_ptr = lb_emit_ptr_offset(p, str_elem, lb_emit_arith(p, Token_Sub, offset, lb_const_int(m, t_int, 1), t_int));
	}
	lbValue first_byte = lb_emit_load(p, byte_ptr);
	lbValue is_ascii = lb_emit_comp(p, Token_Lt, first_byte, lb_const_int(m, t_u8, 0x80));
	// Only decode a byte that is not ASCII
	lb_emit_if(p, is_ascii, ascii_block, decode_block);

	lb_start_block(p, ascii_block);
	lb_addr_store(p, rune_, lb_emit_conv(p, first_byte, t_rune));
	lb_addr_store(p, width_, lb_const_int(m, t_int, 1));
	lb_emit_jump(p, decoded_block);

	lb_start_block(p, decode_block);
	{
		auto args = array_make<lbValue>(permanent_allocator(), 1);
		if (!is_reverse) {
			args[0] = lb_emit_string(p, byte_ptr, lb_emit_arith(p, Token_Sub, count, offset, t_int));
		} else {
			// NOTE(bill): REVERSED LOGIC
			args[0] = lb_emit_string(p, str_elem, offset);
		}
		// At -o:speed and above, inline the forward decoder here so that multi-byte runes also do not pay for a call.
		// LLVM already inlines string_decode_last_rune where it helps. Forcing it inline makes #reverse slower.
		ProcInlining inlining = (!is_reverse && build_context.optimization_level >= OptimizationLevel_Speed) ? ProcInlining_inline : ProcInlining_none;
		lbValue decode_proc = lb_lookup_runtime_procedure(m, make_string_c(is_reverse ? "string_decode_last_rune" : "string_decode_rune"));
		lbValue rune_and_len = lb_emit_call(p, decode_proc, args, inlining);
		lb_addr_store(p, rune_,  lb_emit_struct_ev(p, rune_and_len, 0));
		lb_addr_store(p, width_, lb_emit_struct_ev(p, rune_and_len, 1));
	}
	lb_emit_jump(p, decoded_block);

	lb_start_block(p, decoded_block);
	lbValue decoded_rune = lb_addr_load(p, rune_);
	lbValue len          = lb_addr_load(p, width_);
	if (!is_reverse) {
		lb_addr_store(p, offset_, lb_emit_arith(p, Token_Add, offset, len, t_int));
		idx = offset;
	} else {
		lb_addr_store(p, offset_, lb_emit_arith(p, Token_Sub, offset, len, t_int));
		idx = lb_addr_load(p, offset_);
	}


	if (val_type != nullptr) {
		val = decoded_rune;
	}

	if (val_)  *val_  = val;
	if (idx_)  *idx_  = idx;
	if (loop_) *loop_ = loop;
	if (done_) *done_ = done;
}

gb_internal void lb_build_range_string16(lbProcedure *p, lbValue expr, Type *val_type,
                                       lbValue *val_, lbValue *idx_, lbBlock **loop_, lbBlock **done_,
                                       bool is_reverse) {

	lbModule *m = p->module;
	lbValue count = lb_const_int(m, t_int, 0);
	Type *expr_type = base_type(expr.type);
	switch (expr_type->kind) {
	case Type_Basic:
		count = lb_string_len(p, expr);
		break;
	default:
		GB_PANIC("Cannot do range_string of %s", type_to_string(expr_type));
		break;
	}

	lbValue val = {};
	lbValue idx = {};
	lbBlock *loop = nullptr;
	lbBlock *done = nullptr;
	lbBlock *body = nullptr;

	loop = lb_create_block(p, "for.string16.loop");
	body = lb_create_block(p, "for.string16.body");
	done = lb_create_block(p, "for.string16.done");

	lbAddr offset_ = lb_add_local_generated(p, t_int, false);
	lbValue offset = {};
	lbValue cond = {};

	if (!is_reverse) {
		/*
			for c, offset in str {
				...
			}

			offset := 0
			for offset < len(str) {
				c, _w := string16_decode_rune(str[offset:])
				...
				offset += _w
			}
		*/
		lb_addr_store(p, offset_, lb_const_int(m, t_int, 0));

		lb_emit_jump(p, loop);
		lb_start_block(p, loop);


		offset = lb_addr_load(p, offset_);
		cond = lb_emit_comp(p, Token_Lt, offset, count);
	} else {
		// NOTE(bill): REVERSED LOGIC
		/*
			#reverse for c, offset in str {
				...
			}

			offset := len(str)
			for offset > 0 {
				c, _w := string16_decode_last_rune(str[:offset])
				offset -= _w
				...
			}
		*/
		lb_addr_store(p, offset_, count);

		lb_emit_jump(p, loop);
		lb_start_block(p, loop);

		offset = lb_addr_load(p, offset_);
		cond = lb_emit_comp(p, Token_Gt, offset, lb_const_int(m, t_int, 0));
	}
	lb_emit_if(p, cond, body, done);
	lb_start_block(p, body);


	lbAddr rune_ = lb_add_local_generated(p, t_rune, false);
	lbAddr width_ = lb_add_local_generated(p, t_int, false);
	lbBlock *single_block  = lb_create_block(p, "for.string16.single");
	lbBlock *decode_block  = lb_create_block(p, "for.string16.decode");
	lbBlock *decoded_block = lb_create_block(p, "for.string16.decoded");

	lbValue str_elem = lb_string_elem(p, expr);
	lbValue unit_ptr = {};
	if (!is_reverse) {
		unit_ptr = lb_emit_ptr_offset(p, str_elem, offset);
	} else {
		unit_ptr = lb_emit_ptr_offset(p, str_elem, lb_emit_arith(p, Token_Sub, offset, lb_const_int(m, t_int, 1), t_int));
	}
	lbValue unit = lb_emit_load(p, unit_ptr);
	lbValue surrogate_offset = lb_emit_arith(p, Token_Sub, unit, lb_const_int(m, t_u16, 0xD800), t_u16);
	lbValue is_single = lb_emit_comp(p, Token_GtEq, surrogate_offset, lb_const_int(m, t_u16, 0x800));
	// Only decode a surrogate
	lb_emit_if(p, is_single, single_block, decode_block);

	lb_start_block(p, single_block);
	lb_addr_store(p, rune_, lb_emit_conv(p, unit, t_rune));
	lb_addr_store(p, width_, lb_const_int(m, t_int, 1));
	lb_emit_jump(p, decoded_block);

	lb_start_block(p, decode_block);
	{
		auto args = array_make<lbValue>(permanent_allocator(), 1);
		if (!is_reverse) {
			args[0] = lb_emit_string16(p, unit_ptr, lb_emit_arith(p, Token_Sub, count, offset, t_int));
		} else {
			// NOTE(bill): REVERSED LOGIC
			args[0] = lb_emit_string16(p, str_elem, offset);
		}
		lbValue rune_and_len = lb_emit_runtime_call(p, is_reverse ? "string16_decode_last_rune" : "string16_decode_rune", args);
		lb_addr_store(p, rune_,  lb_emit_struct_ev(p, rune_and_len, 0));
		lb_addr_store(p, width_, lb_emit_struct_ev(p, rune_and_len, 1));
	}
	lb_emit_jump(p, decoded_block);

	lb_start_block(p, decoded_block);
	lbValue decoded_rune = lb_addr_load(p, rune_);
	lbValue len          = lb_addr_load(p, width_);
	if (!is_reverse) {
		lb_addr_store(p, offset_, lb_emit_arith(p, Token_Add, offset, len, t_int));
		idx = offset;
	} else {
		lb_addr_store(p, offset_, lb_emit_arith(p, Token_Sub, offset, len, t_int));
		idx = lb_addr_load(p, offset_);
	}


	if (val_type != nullptr) {
		val = decoded_rune;
	}

	if (val_)  *val_  = val;
	if (idx_)  *idx_  = idx;
	if (loop_) *loop_ = loop;
	if (done_) *done_ = done;
}



gb_internal Ast *lb_strip_and_prefix(Ast *ident) {
	if (ident != nullptr) {
		if (ident->kind == Ast_UnaryExpr && ident->UnaryExpr.op.kind == Token_And) {
			ident = ident->UnaryExpr.expr;
		}
		GB_ASSERT(ident->kind == Ast_Ident);
	}
	return ident;
}



gb_internal void lb_build_range_interval(lbProcedure *p, AstBinaryExpr *node,
                                         AstRangeStmt *rs, Scope *scope) {
	bool ADD_EXTRA_WRAPPING_CHECK = true;

	lbModule *m = p->module;

	lb_open_scope(p, scope);

	if (rs->init != nullptr) {
		lb_build_stmt(p, rs->init);
	}

	Ast *val0 = rs->vals.count > 0 ? lb_strip_and_prefix(rs->vals[0]) : nullptr;
	Ast *val1 = rs->vals.count > 1 ? lb_strip_and_prefix(rs->vals[1]) : nullptr;
	Type *val0_type = nullptr;
	Type *val1_type = nullptr;
	if (val0 != nullptr && !is_blank_ident(val0)) {
		val0_type = type_of_expr(val0);
	}
	if (val1 != nullptr && !is_blank_ident(val1)) {
		val1_type = type_of_expr(val1);
	}

	TokenKind op = Token_Lt;
	switch (node->op.kind) {
	case Token_Ellipsis:  op = Token_LtEq; break;
	case Token_RangeFull: op = Token_LtEq; break;
	case Token_RangeHalf: op = Token_Lt;  break;
	default: GB_PANIC("Invalid interval operator"); break;
	}

	lbValue lower = lb_build_expr(p, node->left);
	lbValue upper = {}; // initialized each time in the loop

	// NOTE: the counters are unnamed, as `lb_store_range_stmt_val` declares the loop's variables each iteration
	Type *value_type = lower.type;
	if (val0_type != nullptr) {
		value_type = val0_type;
	}
	lbAddr value = lb_add_local_generated(p, value_type, false);
	lb_addr_store(p, value, lower);

	Type *index_type = t_int;
	if (val1_type != nullptr) {
		index_type = val1_type;
	}
	lbAddr index = lb_add_local_generated(p, index_type, false);
	lb_addr_store(p, index, lb_const_int(m, t_int, 0));

	lbBlock *loop = lb_create_block(p, "for.interval.loop");
	lbBlock *body = lb_create_block(p, "for.interval.body");
	lbBlock *done = lb_create_block(p, "for.interval.done");

	// TODO(tf2spi): This is inlined in more than several places.
	//               Putting this in a function might be preferred.
	//               LLVMSetCurrentDebugLocation2 has side effects,
	//               so I didn't want to hide that before it got reviewed.
	if (rs->label != nullptr && p->debug_info != nullptr) {
		lbBlock *label = lb_create_block(p, "for.interval.label");
		lb_emit_jump(p, label);
		lb_start_block(p, label);

		LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_ast(p, rs->label));
		lb_add_debug_label(p, rs->label, label);
	}
	lb_emit_jump(p, loop);
	lb_start_block(p, loop);

	upper = lb_build_expr(p, node->right);
	lbValue curr_value = lb_addr_load(p, value);
	lbValue cond = lb_emit_comp(p, op, curr_value, upper);
	lb_emit_if(p, cond, body, done);
	lb_start_block(p, body);

	lbValue val = lb_addr_load(p, value);
	lbValue idx = lb_addr_load(p, index);
	if (val0_type) lb_store_range_stmt_val(p, val0, val);
	if (val1_type) lb_store_range_stmt_val(p, val1, idx);

	{
		// NOTE: this check block will most likely be optimized out, and is here
		// to make this code easier to read
		lbBlock *check = nullptr;
		lbBlock *post = lb_create_block(p, "for.interval.post");

		lbBlock *continue_block = post;

		if (ADD_EXTRA_WRAPPING_CHECK &&
		    op == Token_LtEq) {
			check = lb_create_block(p, "for.interval.check");
			continue_block = check;
		}

		lb_push_target_list(p, rs->label, done, continue_block, nullptr);

		lb_build_stmt(p, rs->body);

		lb_close_scope(p, lbDeferExit_Default, nullptr, node->left);
		lb_pop_target_list(p);

		if (p->debug_info != nullptr) {
			LLVMSetCurrentDebugLocation2(p->builder, lb_debug_end_location_from_ast(p, rs->body));
		}

		if (check != nullptr) {
			lb_emit_jump(p, check);
			lb_start_block(p, check);

			lbValue check_cond = lb_emit_comp(p, Token_NotEq, curr_value, upper);
			lb_emit_if(p, check_cond, post, done);
		} else {
			lb_emit_jump(p, post);
		}

		lb_start_block(p, post);
		lb_emit_increment(p, value.addr);
		lb_emit_increment(p, index.addr);
		lb_emit_jump(p, loop);
	}

	lb_start_block(p, done);
}

gb_internal lbValue lb_enum_values_slice(lbProcedure *p, Type *enum_type, i64 *enum_count_) {
	Type *t = enum_type;
	GB_ASSERT(is_type_enum(t));
	t = base_type(t);
	GB_ASSERT(t->kind == Type_Enum);
	i64 enum_count = t->Enum.fields.count;

	if (enum_count_) *enum_count_ = enum_count;

	Selection sel = lookup_field(t_type_info_enum, string_interner_insert(str_lit("values")), false);
	GB_ASSERT(sel.entity != nullptr);

	lbValue ti      = lb_type_info(p, t);
	lbValue eti_ptr = lb_emit_conv(p, ti, t_type_info_enum_ptr);
	lbValue values  = lb_emit_load(p, lb_emit_deep_field_gep(p, eti_ptr, sel));
	return values;
}

gb_internal void lb_build_range_enum(lbProcedure *p, Type *enum_type, Type *val_type, lbValue *val_, lbValue *idx_, lbBlock **loop_, lbBlock **done_) {
	lbModule *m = p->module;

	Type *t = enum_type;
	GB_ASSERT(is_type_enum(t));
	t = base_type(t);
	Type *core_elem = core_type(t);
	i64 enum_count = 0;

	lbValue values      = lb_enum_values_slice(p, enum_type, &enum_count);
	lbValue values_data = lb_slice_elem(p, values);
	lbValue max_count   = lb_const_int(m, t_int, enum_count);

	lbAddr offset_ = lb_add_local_generated(p, t_int, false);
	lb_addr_store(p, offset_, lb_const_int(m, t_int, 0));

	lbBlock *loop = lb_create_block(p, "for.enum.loop");
	lb_emit_jump(p, loop);
	lb_start_block(p, loop);

	lbBlock *body = lb_create_block(p, "for.enum.body");
	lbBlock *done = lb_create_block(p, "for.enum.done");

	lbValue offset = lb_addr_load(p, offset_);
	lbValue cond = lb_emit_comp(p, Token_Lt, offset, max_count);
	lb_emit_if(p, cond, body, done);
	lb_start_block(p, body);

	lbValue val_ptr = lb_emit_ptr_offset(p, values_data, offset);
	lb_emit_increment(p, offset_.addr);

	lbValue val = {};
	if (val_type != nullptr) {
		GB_ASSERT(are_types_identical(enum_type, val_type));

		if (is_type_integer(core_elem)) {
			lbValue i = lb_emit_load(p, lb_emit_conv(p, val_ptr, t_i64_ptr));
			val = lb_emit_conv(p, i, t);
		} else {
			GB_PANIC("TODO(bill): enum core type %s", type_to_string(core_elem));
		}
	}

	if (val_)  *val_  = val;
	if (idx_)  *idx_  = offset;
	if (loop_) *loop_ = loop;
	if (done_) *done_ = done;
}

// The body of a range statement whose values are stored, and its jump back to `loop`, ending in its `done` block
gb_internal void lb_build_range_stmt_body(lbProcedure *p, AstRangeStmt *rs, lbBlock *loop, lbBlock *done) {
	lb_push_target_list(p, rs->label, done, loop, nullptr);

	lb_build_stmt(p, rs->body);

	lb_close_scope(p, lbDeferExit_Default, nullptr, rs->body);
	lb_pop_target_list(p);
	if (p->debug_info != nullptr) {
		LLVMSetCurrentDebugLocation2(p->builder, lb_debug_end_location_from_ast(p, rs->body));
	}
	lb_emit_jump(p, loop);
	lb_start_block(p, done);
}

gb_internal void lb_build_range_tuple(lbProcedure *p, AstRangeStmt *rs, Scope *scope) {
	Ast *expr = unparen_expr(rs->expr);

	Type *expr_type = type_of_expr(expr);
	Type *et = base_type(type_deref(expr_type));
	GB_ASSERT(et->kind == Type_Tuple);

	i32 value_count = cast(i32)et->Tuple.variables.count;

	lbValue *values = gb_alloc_array(permanent_allocator(), lbValue, value_count);

	lb_open_scope(p, scope);

	if (rs->init != nullptr) {
		lb_build_stmt(p, rs->init);
	}

	lbBlock *loop = lb_create_block(p, "for.tuple.loop");
	lb_emit_jump(p, loop);
	lb_start_block(p, loop);

	lbBlock *body = lb_create_block(p, "for.tuple.body");
	lbBlock *done = lb_create_block(p, "for.tuple.done");

	lbValue tuple_value = lb_build_expr(p, expr);
	Type *tuple = tuple_value.type;
	GB_ASSERT(tuple->kind == Type_Tuple);
	i32 tuple_count = cast(i32)tuple->Tuple.variables.count;
	i32 cond_index = tuple_count-1;

	lbValue cond = lb_emit_tuple_ev(p, tuple_value, cond_index);
	lb_emit_if(p, cond, body, done);
	lb_start_block(p, body);

	for (i32 i = 0; i < value_count; i++) {
		values[i] = lb_emit_tuple_ev(p, tuple_value, i);
	}

	GB_ASSERT(rs->vals.count <= value_count);
	for (isize i = 0; i < rs->vals.count; i++) {
		Ast *val = rs->vals[i];
		if (val != nullptr) {
			lb_store_range_stmt_val(p, val, values[i]);
		}
	}

	lb_build_range_stmt_body(p, rs, loop, done);
}

struct lbRangeBytes {
	lbValue lo;
	lbValue hi;
};

struct lbRangeBase {
	Ast *  use;
	lbAddr copy;
	bool   mapped; // false when an enclosing loop's snapshot already has a copy, which holds here too
};

struct lbRangeSnapshot {
	Array<lbRangeBytes> reads;
	Array<lbRangeBytes> writes;
	LLVMValueRef        wrapped;
	Array<lbRangeBase>  bases;
	lbBlock *           reload;
	lbBlock *           after;
};

gb_internal lbRangeSnapshot lb_range_snapshot_make(void) {
	lbRangeSnapshot s = {};
	s.reads  = array_make<lbRangeBytes>(temporary_allocator());
	s.writes = array_make<lbRangeBytes>(temporary_allocator());
	s.bases  = array_make<lbRangeBase>(temporary_allocator());
	return s;
}

gb_internal bool lb_range_over_no_alias_param(AstRangeStmt *rs) {
	Entity *e = entity_of_node(unparen_expr(rs->expr));
	if (e == nullptr) {
		return false;
	}
	return lb_no_alias_data_pointers(e) != 0;
}

gb_internal void lb_range_snapshot_read(lbProcedure *p, lbRangeSnapshot *s, lbValue ptr, i64 size) {
	lbValue lo = lb_emit_conv(p, ptr, t_uintptr);
	lbValue hi = lb_emit_arith(p, Token_Add, lo, lb_const_int(p->module, t_uintptr, size), t_uintptr);
	array_add(&s->reads, lbRangeBytes{lo, hi});
}

gb_internal void lb_range_snapshot_write(lbProcedure *p, lbRangeSnapshot *s, lbValue ptr, lbValue count, i64 elem_size) {
	LLVMTypeRef  type   = lb_type(p->module, t_uintptr);
	LLVMValueRef lo     = lb_emit_conv(p, ptr, t_uintptr).value;
	LLVMValueRef mul[2] = {lb_emit_conv(p, count, t_uintptr).value, LLVMConstInt(type, cast(unsigned long long)elem_size, false)};
	LLVMValueRef size   = lb_call_intrinsic(p, "llvm.umul.with.overflow", mul, 2, &type, 1);
	LLVMValueRef add[2] = {lo, LLVMBuildExtractValue(p->builder, size, 0, "")};
	LLVMValueRef hi     = lb_call_intrinsic(p, "llvm.uadd.with.overflow", add, 2, &type, 1);

	LLVMValueRef wrapped = LLVMBuildOr(p->builder, LLVMBuildExtractValue(p->builder, size, 1, ""), LLVMBuildExtractValue(p->builder, hi, 1, ""), "");
	if (s->wrapped != nullptr) {
		wrapped = LLVMBuildOr(p->builder, s->wrapped, wrapped, "");
	}
	s->wrapped = wrapped;
	array_add(&s->writes, lbRangeBytes{{lo, t_uintptr}, {LLVMBuildExtractValue(p->builder, hi, 0, ""), t_uintptr}});
}

gb_internal void lb_range_snapshot_read_base(lbProcedure *p, lbRangeSnapshot *s, Ast *x) {
	x = unparen_expr(x);
	i64 size = type_size_of(type_of_expr(x));
	Ast *from = nullptr;
	switch (x->kind) {
	case Ast_SelectorExpr: {
		Entity *pkg = entity_of_node(x->SelectorExpr.expr);
		if (pkg == nullptr || pkg->kind != Entity_ImportName) {
			from = x->SelectorExpr.expr;
		}
		break;
	}
	case Ast_DerefExpr:
		from = x->DerefExpr.expr;
		break;
	}
	if (from != nullptr) {
		lb_range_snapshot_read_base(p, s, from);
		if (!is_type_pointer(type_of_expr(from))) {
			return; // within the bytes of `from`
		}
	}
	lb_range_snapshot_read(p, s, lb_addr_get_ptr(p, lb_build_addr(p, x)), size);
}

gb_internal void lb_range_snapshot_target(lbProcedure *p, lbRangeSnapshot *s, AstRangeSnapshotTarget const &target) {
	lb_range_snapshot_read_base(p, s, target.base);

	Type * type = type_of_expr(target.base);
	Type * bt   = base_type(type);
	lbAddr copy = lb_add_local_generated(p, type, false);
	lb_addr_store(p, copy, lb_build_expr(p, target.base));
	lbValue value = lb_addr_load(p, copy);

	lbValue one = lb_const_int(p->module, t_uintptr, 1);
	if (bt->kind == Type_Pointer) {
		lb_range_snapshot_write(p, s, value, one, type_size_of(bt->Pointer.elem));
	} else if (is_type_soa_struct(bt)) {
		lbValue len = lb_soa_struct_len(p, copy.addr);
		for (isize i = 0; i < soa_field_count(bt); i++) {
			lbValue column = lb_emit_struct_ev(p, value, cast(i32)i);
			lb_range_snapshot_write(p, s, column, len, type_size_of(type_deref(column.type, true)));
		}
	} else {
		Type *elem = bt->kind == Type_Slice ? bt->Slice.elem : bt->DynamicArray.elem;
		lb_range_snapshot_write(p, s, lb_emit_struct_ev(p, value, 0), lb_emit_struct_ev(p, value, 1), type_size_of(elem));
	}

	for (Ast *use : target.uses) {
		array_add(&s->bases, lbRangeBase{use, copy});
	}
}

gb_internal LLVMValueRef lb_range_snapshot_calls(lbProcedure *p, Slice<Entity *> const &calls) {
	LLVMTypeRef type = LLVMInt1TypeInContext(p->module->ctx);
	if (calls.count == 0) {
		return LLVMConstInt(type, 1, false);
	}
	lbSnapshotCalls sc = {};
	sc.placeholder = LLVMBuildFreeze(p->builder, LLVMGetPoison(type), "");
	sc.callees     = slice_make<LLVMValueRef>(permanent_allocator(), calls.count);
	for_array(i, calls) {
		sc.callees[i] = lb_find_procedure_value_from_entity(p->module, calls[i]).value;
	}
	mutex_lock(&p->module->kept_copies_mutex);
	array_add(&p->module->snapshot_calls, sc);
	mutex_unlock(&p->module->kept_copies_mutex);
	return sc.placeholder;
}

gb_internal void lb_range_snapshot_begin(lbProcedure *p, lbRangeSnapshot *s, AstRangeSnapshot *snapshot) {
	for (Ast *read : snapshot->bound_reads) {
		lb_range_snapshot_read_base(p, s, read);
	}
	lbValue one = lb_const_int(p->module, t_uintptr, 1);
	for (Entity *e : snapshot->outer) {
		lb_range_snapshot_write(p, s, lb_addr_get_ptr(p, lb_build_addr_from_entity(p, e, nullptr)), one, type_size_of(e->type));
	}
	for (AstRangeSnapshotTarget const &target : snapshot->targets) {
		lb_range_snapshot_target(p, s, target);
	}
	if (s->writes.count == 0 && snapshot->calls.count == 0) {
		return;
	}

	LLVMValueRef apart = lb_range_snapshot_calls(p, snapshot->calls);
	if (s->wrapped != nullptr) {
		apart = LLVMBuildAnd(p->builder, apart, LLVMBuildNot(p->builder, s->wrapped, ""), "");
	}
	for (lbRangeBytes const &w : s->writes) {
		for (lbRangeBytes const &r : s->reads) {
			LLVMValueRef before = lb_emit_comp(p, Token_LtEq, w.hi, r.lo).value;
			LLVMValueRef after  = lb_emit_comp(p, Token_LtEq, r.hi, w.lo).value;
			apart = LLVMBuildAnd(p->builder, apart, LLVMBuildOr(p->builder, before, after, ""), "");
		}
	}

	lbBlock *fast = lb_create_block(p, "for.snapshot");
	s->reload = lb_create_block(p, "for.reload");
	lb_emit_if(p, {apart, t_llvm_bool}, fast, s->reload);
	lb_start_block(p, fast);

	for (lbRangeBase &b : s->bases) {
		b.mapped = map_get(&p->range_snapshot_bases, b.use) == nullptr;
		if (b.mapped) {
			map_set(&p->range_snapshot_bases, b.use, b.copy);
		}
	}
}

gb_internal bool lb_range_snapshot_end(lbProcedure *p, lbRangeSnapshot *s) {
	if (s->reload == nullptr) {
		return false;
	}
	for (lbRangeBase const &b : s->bases) {
		if (b.mapped) {
			map_remove(&p->range_snapshot_bases, b.use);
		}
	}
	return true;
}

gb_internal bool lb_range_snapshot_reload(lbProcedure *p, lbRangeSnapshot *s, Scope *scope) {
	if (!lb_range_snapshot_end(p, s)) {
		return false;
	}
	s->after = lb_create_block(p, "for.after");
	lb_emit_jump(p, s->after);
	lb_open_scope(p, scope);
	lb_start_block(p, s->reload);
	return true;
}

gb_internal lbAddr lb_range_snapshot_begin_dynamic_array(lbProcedure *p, lbRangeSnapshot *s, AstRangeStmt *rs, lbValue array) {
	Type *et = base_type(type_deref(array.type));
	bool inline_elems = et->kind == Type_FixedCapacityDynamicArray;
	Type *elem_type   = inline_elems ? et->FixedCapacityDynamicArray.elem : et->DynamicArray.elem;

	lbValue len_ptr = lb_emit_struct_ep(p, array, 1);
	lbValue data    = lb_emit_struct_ep(p, array, 0);
	data = inline_elems ? lb_emit_array_epi(p, data, 0) : lb_emit_load(p, data);
	lbValue len = lb_emit_load(p, len_ptr);
	lbAddr slice = lb_add_local_generated(p, alloc_type_slice(elem_type), false);
	lb_fill_slice(p, slice, data, len);

	// NOTE(bill): the loop reads the data and the length, or only the length of inline elements, which they never hold
	if (inline_elems) {
		lb_range_snapshot_read(p, s, len_ptr, type_size_of(t_int));
	} else {
		lb_range_snapshot_read(p, s, array, type_offset_of(et, 1) + type_size_of(t_int));
	}
	if (rs->snapshot->writes_elems && !inline_elems && !lb_range_over_no_alias_param(rs)) {
		lb_range_snapshot_write(p, s, data, len, type_size_of(elem_type));
	}
	lb_range_snapshot_begin(p, s, rs->snapshot);
	return slice;
}

gb_internal lbAddr lb_range_snapshot_begin_soa(lbProcedure *p, lbRangeSnapshot *s, AstRangeStmt *rs, lbValue array, lbValue count) {
	Type *t = type_deref(array.type);
	i32 columns = cast(i32)soa_field_count(t);
	lbAddr copy = lb_add_local_generated(p, t, false);
	lb_addr_store(p, copy, lb_emit_load(p, array));

	lb_range_snapshot_read(p, s, array, type_offset_of(t, columns));
	if (!lb_range_over_no_alias_param(rs)) {
		for (i32 i : rs->snapshot->columns) {
			lbValue column = lb_emit_load(p, lb_emit_struct_ep(p, copy.addr, i));
			lb_range_snapshot_write(p, s, column, count, type_size_of(type_deref(column.type, true)));
		}
	}
	lb_range_snapshot_begin(p, s, rs->snapshot);
	return copy;
}

gb_internal void lb_build_range_stmt_snapshot(lbProcedure *p, AstRangeStmt *rs, Scope *scope, lbValue array,
                                              Ast *val0, Ast *val1, Type *val0_type, Type *val1_type) {
	lbRangeSnapshot s = lb_range_snapshot_make();
	lbAddr slice = lb_range_snapshot_begin_dynamic_array(p, &s, rs, array);

	lbValue val = {};
	lbValue key = {};
	lbBlock *loop = nullptr;
	lbBlock *done = nullptr;
	lb_build_range_indexed(p, lb_addr_load(p, slice), val0_type, lb_emit_struct_ep(p, slice.addr, 1), &val, &key, &loop, &done, rs->reverse);
	if (val0_type) lb_store_range_stmt_val(p, val0, val);
	if (val1_type) lb_store_range_stmt_val(p, val1, key);
	lb_build_range_stmt_body(p, rs, loop, done);
	if (lb_range_snapshot_reload(p, &s, scope)) {
		lb_build_range_indexed(p, array, val0_type, lb_emit_struct_ep(p, array, 1), &val, &key, &loop, &done, rs->reverse);
		if (val0_type) lb_store_range_stmt_val(p, val0, val);
		if (val1_type) lb_store_range_stmt_val(p, val1, key);
		lb_build_range_stmt_body(p, rs, loop, done);
		lb_emit_jump(p, s.after);
		lb_start_block(p, s.after);
	}
}

// The loop of a range statement over the `count` elements of an #soa array, reached through the columns of the header at `container`
gb_internal void lb_build_range_soa_loop(lbProcedure *p, AstRangeStmt *rs, lbValue container, lbValue count,
                                         Ast *val0, Ast *val1, Type *val0_type, Type *val1_type) {
	lbBlock *loop = nullptr;
	lbBlock *body = nullptr;
	lbBlock *done = nullptr;

	lbAddr index = lb_add_local_generated(p, t_int, false);

	if (!rs->reverse) {
		/*
			for x, i in array {
				...
			}

			i := -1
			for {
				i += 1
				if !(i < len(array)) {
					break
				}
				x := array[i] // but #soa-ified
				...
			}
		*/

		lb_addr_store(p, index, lb_const_int(p->module, t_int, cast(u64)-1));

		loop = lb_create_block(p, "for.soa.loop");
		lb_emit_jump(p, loop);
		lb_start_block(p, loop);

		lbValue incr = lb_emit_arith(p, Token_Add, lb_addr_load(p, index), lb_const_int(p->module, t_int, 1), t_int);
		lb_addr_store(p, index, incr);

		body = lb_create_block(p, "for.soa.body");
		done = lb_create_block(p, "for.soa.done");

		lbValue cond = lb_emit_comp(p, Token_Lt, incr, count);
		lb_emit_if(p, cond, body, done);
	} else {
		// NOTE(bill): REVERSED LOGIC
		/*
			#reverse for x, i in array {
				...
			}

			i := len(array)
			for {
				i -= 1
				if i < 0 {
					break
				}
				#no_bounds_check x := array[i] // but #soa-ified
				...
			}
		*/
		lb_addr_store(p, index, count);

		loop = lb_create_block(p, "for.soa.loop");
		lb_emit_jump(p, loop);
		lb_start_block(p, loop);

		lbValue incr = lb_emit_arith(p, Token_Sub, lb_addr_load(p, index), lb_const_int(p->module, t_int, 1), t_int);
		lb_addr_store(p, index, incr);

		body = lb_create_block(p, "for.soa.body");
		done = lb_create_block(p, "for.soa.done");

		lbValue cond = lb_emit_comp(p, Token_Lt, incr, lb_const_int(p->module, t_int, 0));
		lb_emit_if(p, cond, done, body);
	}
	lb_start_block(p, body);


	if (val0_type) {
		Entity *e = entity_of_node(val0);
		if (e != nullptr) {
			lbAddr soa_val = lb_addr_soa_variable(container, lb_addr_load(p, index), nullptr);
			map_set(&p->module->soa_values, e, soa_val);
			if (p->debug_info != nullptr && rs->vals[0]->kind == Ast_Ident) {
				// NOTE(bill): the element has no memory of its own meaning a debugger is given a copy made each iteration
				lbAddr copy = lb_add_local_generated(p, val0_type, false);
				lb_addr_store(p, copy, lb_addr_load(p, soa_val));
				lb_add_debug_local_variable(p, copy.addr.value, val0_type, e->token);
			}
		}
	}
	if (val1_type) {
		lb_store_range_stmt_val(p, val1, lb_addr_load(p, index));
	}

	lb_build_range_stmt_body(p, rs, loop, done);
}

gb_internal void lb_build_range_stmt_struct_soa(lbProcedure *p, AstRangeStmt *rs, Scope *scope) {
	Ast *expr = unparen_expr(rs->expr);

	lb_open_scope(p, scope);

	if (rs->init != nullptr) {
		lb_build_stmt(p, rs->init);
	}

	Ast *val0 = rs->vals.count > 0 ? lb_strip_and_prefix(rs->vals[0]) : nullptr;
	Ast *val1 = rs->vals.count > 1 ? lb_strip_and_prefix(rs->vals[1]) : nullptr;
	Type *val0_type = nullptr;
	Type *val1_type = nullptr;
	if (val0 != nullptr && !is_blank_ident(val0)) {
		val0_type = type_of_expr(val0);
	}
	if (val1 != nullptr && !is_blank_ident(val1)) {
		val1_type = type_of_expr(val1);
	}

	lbAddr array = lb_build_addr(p, expr);
	if (is_type_pointer(lb_addr_type(array))) {
		array = lb_addr(lb_addr_load(p, array));
	}
	lbValue count = lb_soa_struct_len(p, lb_addr_get_ptr(p, array));

	if (rs->label != nullptr && p->debug_info != nullptr) {
		lbBlock *label = lb_create_block(p, "for.soa.label");
		lb_emit_jump(p, label);
		lb_start_block(p, label);

		LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_ast(p, rs->label));
		lb_add_debug_label(p, rs->label, label);
	}
	if (rs->snapshot == nullptr) {
		lb_build_range_soa_loop(p, rs, array.addr, count, val0, val1, val0_type, val1_type);
		return;
	}

	lbRangeSnapshot s = lb_range_snapshot_make();
	lbAddr copy = lb_range_snapshot_begin_soa(p, &s, rs, array.addr, count);
	lb_build_range_soa_loop(p, rs, copy.addr, count, val0, val1, val0_type, val1_type);
	if (lb_range_snapshot_reload(p, &s, scope)) {
		lb_build_range_soa_loop(p, rs, array.addr, count, val0, val1, val0_type, val1_type);
		lb_emit_jump(p, s.after);
		lb_start_block(p, s.after);
	}
}

gb_internal void lb_build_range_stmt(lbProcedure *p, AstRangeStmt *rs, Scope *scope) {
	Ast *expr = unparen_expr(rs->expr);

	if (is_ast_range(expr)) {
		lb_build_range_interval(p, &expr->BinaryExpr, rs, scope);
		return;
	}

	Type *expr_type = type_of_expr(expr);
	if (expr_type != nullptr) {
		Type *et = base_type(type_deref(expr_type));
	 	if (is_type_soa_struct(et)) {
			lb_build_range_stmt_struct_soa(p, rs, scope);
			return;
		}
	}

	TypeAndValue tav = type_and_value_of_expr(expr);
	if (tav.mode != Addressing_Type) {
		Type *expr_type = type_of_expr(expr);
		Type *et = base_type(type_deref(expr_type));
		if (et->kind == Type_Tuple) {
			lb_build_range_tuple(p, rs, scope);
			return;
		}
	}


	lb_open_scope(p, scope);

	if (rs->init != nullptr) {
		lb_build_stmt(p, rs->init);
	}

	Ast *val0 = rs->vals.count > 0 ? lb_strip_and_prefix(rs->vals[0]) : nullptr;
	Ast *val1 = rs->vals.count > 1 ? lb_strip_and_prefix(rs->vals[1]) : nullptr;
	Type *val0_type = nullptr;
	Type *val1_type = nullptr;
	if (val0 != nullptr && !is_blank_ident(val0)) {
		val0_type = type_of_expr(val0);
	}
	if (val1 != nullptr && !is_blank_ident(val1)) {
		val1_type = type_of_expr(val1);
	}

	lbValue val = {};
	lbValue key = {};
	lbBlock *loop = nullptr;
	lbBlock *done = nullptr;
	bool is_map = false;

	if (rs->label != nullptr && p->debug_info != nullptr) {
		lbBlock *label = lb_create_block(p, "for.range.label");
		lb_emit_jump(p, label);
		lb_start_block(p, label);

		LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_ast(p, rs->label));
		lb_add_debug_label(p, rs->label, label);
	}

	if (tav.mode == Addressing_Type) {
		lb_build_range_enum(p, type_deref(tav.type), val0_type, &val, &key, &loop, &done);
	} else {
		Type *expr_type = type_of_expr(expr);
		Type *et = base_type(type_deref(expr_type));
		switch (et->kind) {
		case Type_Map: {
			is_map = true;
			lbValue map = lb_range_addr_get_ptr(p, lb_build_addr(p, expr));
			if (is_type_pointer(type_deref(map.type))) {
				map = lb_emit_load(p, map);
			}
			lb_build_range_map(p, map, val1_type, &val, &key, &loop, &done);
			break;
		}
		case Type_Array: {
			lbValue array = {};
			lbAddr const *soa_elem = nullptr;
			lbAddr addr = lb_build_addr(p, expr);
			switch (addr.kind) {
			case lbAddr_Swizzle:
			case lbAddr_SwizzleLarge:
			case lbAddr_SwizzleSoa:
				// NOTE(laytan): apply the swizzle.
				array = lb_address_from_load(p, lb_addr_load(p, addr));
				break;
			case lbAddr_SoaVariable:
				// for v in soa[i] (and other direct forms);
				// there is no array here to range over, the element is scattered across the field
				// arrays and has no address of its own, only a container pointer and the element
				// index, which is what this lbAddr carries. lb_build_range_indexed uses those
				// with the loop counter as the component index to address each component directly
				//
				// the element index bounds check is hoisted here,
				// the component index is in range by construction and needs none
				lb_emit_soa_index_bounds_check(p, addr.addr, addr.soa.index, addr.soa.index_expr);
				soa_elem = &addr;
				break;
			default:
				array = lb_range_addr_get_ptr(p, addr);
				if (is_type_soa_pointer(type_deref(array.type))) {
					// for v in p, where p is an #soa element ptr (e.g. p := &soa[i]);
					// we need to build the soa variable from the soa ptr
					// and then produce the soa_elem as in the lbAddr_SoaVariable case above;
					lbValue soa_ptr = lb_emit_load(p, array);
					addr = lb_addr_soa_variable_from_soa_ptr(p, soa_ptr);
					soa_elem = &addr;
				} else if (is_type_pointer(type_deref(array.type))) {
					array = lb_emit_load(p, array);
				}
				break;
			}

			lbAddr count_ptr = lb_add_local_generated(p, t_int, false);
			lb_addr_store(p, count_ptr, lb_const_int(p->module, t_int, et->Array.count));
			lb_build_range_indexed(p, array, val0_type, count_ptr.addr, &val, &key, &loop, &done, rs->reverse, 0, soa_elem);
			break;
		}
		case Type_EnumeratedArray: {
			lbValue array = lb_range_addr_get_ptr(p, lb_build_addr(p, expr));
			if (is_type_pointer(type_deref(array.type))) {
				array = lb_emit_load(p, array);
			}
			lbAddr count_ptr = lb_add_local_generated(p, t_int, false);
			lb_addr_store(p, count_ptr, lb_const_int(p->module, t_int, et->EnumeratedArray.count));
			lb_build_range_indexed(p, array, val0_type, count_ptr.addr, &val, &key, &loop, &done, rs->reverse);
			break;
		}
		case Type_FixedCapacityDynamicArray:
		case Type_DynamicArray: {
			lbValue array = lb_range_addr_get_ptr(p, lb_build_addr(p, expr));
			if (is_type_pointer(type_deref(array.type))) {
				array = lb_emit_load(p, array);
			}
			if (rs->snapshot != nullptr) {
				lb_build_range_stmt_snapshot(p, rs, scope, array, val0, val1, val0_type, val1_type);
				return;
			}
			lb_build_range_indexed(p, array, val0_type, lb_emit_struct_ep(p, array, 1), &val, &key, &loop, &done, rs->reverse);
			break;
		}
		case Type_Slice: {
			lbValue count_ptr = {};
			lbValue slice = lb_build_expr(p, expr);
			if (is_type_pointer(slice.type)) {
				count_ptr = lb_emit_struct_ep(p, slice, 1);
				slice = lb_emit_load(p, slice);
			} else {
				count_ptr = lb_add_local_generated(p, t_int, false).addr;
				lb_emit_store(p, count_ptr, lb_slice_len(p, slice));
			}
			lb_build_range_indexed(p, slice, val0_type, count_ptr, &val, &key, &loop, &done, rs->reverse);
			break;
		}
		case Type_Basic: {
			lbValue string = lb_build_expr(p, expr);
			if (is_type_pointer(string.type)) {
				string = lb_emit_load(p, string);
			}
			if (is_type_untyped(expr_type)) {
				lbAddr s = lb_add_local_generated(p, default_type(string.type), false);
				lb_addr_store(p, s, string);
				string = lb_addr_load(p, s);
			}
			Type *t = base_type(string.type);
			GB_ASSERT(!is_type_cstring(t));
			if (is_type_string16(t)) {
				lb_build_range_string16(p, string, val0_type, &val, &key, &loop, &done, rs->reverse);
			} else {
				lb_build_range_string(p, string, val0_type, &val, &key, &loop, &done, rs->reverse);
			}
			break;
		}
		case Type_Tuple:
			GB_PANIC("Should be handled already");

		case Type_BitSet: {
			lbModule *m = p->module;

			lbValue the_set = lb_build_expr(p, expr);
			if (is_type_pointer(the_set.type)) {
				the_set = lb_emit_load(p, the_set);
			}

			Type *elem = et->BitSet.elem;
			Type *mask = bit_set_to_int(et);

			if (is_type_array(mask)) {
				// Array backed: walk the words in turn, consuming the set bits of one word at a time
				Type *word = mask->Array.elem;
				i64 word_count = mask->Array.count;
				i64 word_bits  = 8*type_size_of(word);

				lbValue all_mask = lb_const_value(m, et, exact_bit_set_all_set_mask(et));
				lbAddr words = lb_add_local_generated(p, mask, false);
				lb_addr_store(p, words, lb_emit_transmute(p, the_set, mask));
				lbAddr all_words = lb_add_local_generated(p, mask, false);
				lb_addr_store(p, all_words, lb_emit_transmute(p, all_mask, mask));

				lbAddr next_word = lb_add_local_generated(p, t_int, false);
				lb_addr_store(p, next_word, lb_const_int(m, t_int, 0));
				lbAddr remaining = lb_add_local_generated(p, word, false);
				lb_addr_store(p, remaining, lb_zero(m, word));

				loop = lb_create_block(p, "for.bit_set.loop");
				lbBlock *next = lb_create_block(p, "for.bit_set.next");
				lbBlock *load = lb_create_block(p, "for.bit_set.load");
				lbBlock *body = lb_create_block(p, "for.bit_set.body");
				done = lb_create_block(p, "for.bit_set.done");

				lb_emit_jump(p, loop);
				lb_start_block(p, loop);
				lb_emit_if(p, lb_emit_comp(p, Token_NotEq, lb_addr_load(p, remaining), lb_zero(m, word)), body, next);

				lb_start_block(p, next);
				lb_emit_if(p, lb_emit_comp(p, Token_Lt, lb_addr_load(p, next_word), lb_const_int(m, t_int, word_count)), load, done);

				lb_start_block(p, load);
				{
					lbValue index = lb_addr_load(p, next_word);
					lb_addr_store(p, next_word, lb_emit_arith(p, Token_Add, index, lb_const_int(m, t_int, 1), t_int));
					if (rs->reverse) {
						index = lb_emit_arith(p, Token_Sub, lb_const_int(m, t_int, word_count-1), index, t_int);
					}
					lbValue bits = lb_emit_load(p, lb_emit_array_ep(p, words.addr, index));
					lbValue all_bits = lb_emit_load(p, lb_emit_array_ep(p, all_words.addr, index));
					bits = lb_emit_arith(p, Token_And, bits, all_bits, word);
					if (rs->reverse) {
						bits = lb_emit_reverse_bits(p, bits, word);
					}
					lb_addr_store(p, remaining, bits);
				}
				lb_emit_jump(p, loop);

				lb_start_block(p, body);
				lbValue remaining_val = lb_addr_load(p, remaining);
				lbValue bit = lb_emit_conv(p, lb_emit_count_trailing_zeros(p, remaining_val, word), t_int);
				// index of the word which `remaining` was loaded from
				lbValue index = lb_emit_arith(p, Token_Sub, lb_addr_load(p, next_word), lb_const_int(m, t_int, 1), t_int);
				if (rs->reverse) {
					index = lb_emit_arith(p, Token_Sub, lb_const_int(m, t_int, word_count-1), index, t_int);
					bit = lb_emit_arith(p, Token_Sub, lb_const_int(m, t_int, word_bits-1), bit, t_int);
				}
				lbValue offset = lb_emit_arith(p, Token_Mul, index, lb_const_int(m, t_int, word_bits), t_int);
				offset = lb_emit_arith(p, Token_Add, offset, bit, t_int);
				offset = lb_emit_arith(p, Token_Add, offset, lb_const_int(m, t_int, et->BitSet.lower), t_int);
				val = lb_emit_conv(p, offset, elem);

				lbValue reduce_val = lb_emit_arith(p, Token_Sub, remaining_val, lb_const_int(m, word, 1), word);
				lb_addr_store(p, remaining, lb_emit_arith(p, Token_And, remaining_val, reduce_val, word));
				break;
			}

			lbValue all_mask = lb_const_value(p->module, mask, exact_bit_set_all_set_mask(et));
			lbValue initial_mask = lb_emit_arith(p, Token_And, the_set, all_mask, mask);

			if (rs->reverse) {
				initial_mask = lb_emit_reverse_bits(p, initial_mask, mask);
			}

			lbAddr remaining = lb_add_local_generated(p, mask, false);
			lb_addr_store(p, remaining, initial_mask);

			loop = lb_create_block(p, "for.bit_set.loop");
			lbBlock *body = lb_create_block(p, "for.bit_set.body");
			done = lb_create_block(p, "for.bit_set.done");

			lb_emit_jump(p, loop);
			lb_start_block(p, loop);

			lbValue remaining_val = lb_addr_load(p, remaining);
			lbValue cond = lb_emit_comp(p, Token_NotEq, remaining_val, lb_zero(m, mask));
			lb_emit_if(p, cond, body, done);

			lb_start_block(p, body);
			val = lb_emit_count_trailing_zeros(p, remaining_val, mask);
			val = lb_emit_conv(p, val, elem);

			if (rs->reverse) {
				val = lb_emit_arith(p, Token_Sub, lb_const_int(m, elem, et->BitSet.lower + 8*type_size_of(mask) - 1), val, elem);
			} else {
				val = lb_emit_arith(p, Token_Add, val, lb_const_int(m, elem, et->BitSet.lower), elem);
			}

			lbValue reduce_val = lb_emit_arith(p, Token_Sub, remaining_val, lb_const_int(m, mask, 1), mask);
			remaining_val = lb_emit_arith(p, Token_And, remaining_val, reduce_val, mask);
			lb_addr_store(p, remaining, remaining_val);

			break;
		}
		default:
			GB_PANIC("Cannot range over %s", type_to_string(expr_type));
			break;
		}
	}


	if (val0_type) lb_store_range_stmt_val(p, val0, is_map ? key : val);
	if (val1_type) lb_store_range_stmt_val(p, val1, is_map ? val : key);
	lb_build_range_stmt_body(p, rs, loop, done);
}

struct lbUnrollLoop {
	AstRangeStmt *      rs;
	lbAddr              val0;
	lbAddr              val1;
	lbAddr              lane;
	Entity *            val0_ref;
	Entity *            val0_soa;

	lbBlock *           done; // where `break` goes

	i64                 N;
	OdinUnrollTail      tail;
	TokenKind           op;
	lbValue             bound;
	ExactValue          constant_count;

	// an array
	Type *              type;
	lbValue             array;
	lbAddr              soa_elem;

	// a range, whose value at index i is `lower+i`
	Ast *               upper_expr;
	Type *              counter; // the integer type its values are counted in
	lbValue             lower;
};

gb_internal void lb_build_unroll_copy(lbProcedure *p, lbUnrollLoop const &u, lbValue val, lbValue idx, lbValue lane={}) {
	if (u.val0_ref != nullptr) {
		lb_add_entity(p->module, u.val0_ref, val);
		lb_add_debug_local_variable(p, val.value, u.val0_ref->type, u.val0_ref->token);
	} else {
		lb_addr_store(p, u.val0, val);
	}
	lb_addr_store(p, u.val1, idx);
	lb_addr_store(p, u.lane, lane);

	lbBlock *next = lb_create_block(p, "for.unroll.continue");
	lb_push_target_list(p, u.rs->label, u.done, next, nullptr);
	lb_build_stmt(p, u.rs->body);
	lb_pop_target_list(p);

	if (next->preds.count != 0) {
		lb_emit_jump(p, next);
		lb_start_block(p, next);
	} else if (!lb_can_emit_at_curr_block(p)) {
		// a body which always returns leaves the rest of the loop unreachable, which still needs a block
		lb_start_block(p, lb_create_block(p, "for.unroll.unreachable"));
	}
}

gb_internal lbValue lb_unroll_add(lbProcedure *p, lbValue x, i64 k) {
	if (k == 0) {
		return x;
	}
	return lb_emit_arith(p, Token_Add, x, lb_const_int(p->module, x.type, k), x.type);
}

// What a copy at `idx` compares with the bound: the index into an array, or the range's value
gb_internal lbValue lb_unroll_key(lbProcedure *p, lbUnrollLoop const &u, lbValue idx) {
	if (u.counter == nullptr) {
		return idx;
	}
	return lb_emit_arith(p, Token_Add, u.lower, lb_emit_conv(p, idx, u.counter), u.counter);
}

// The bound, read as the plain 'for' loop reads it for each element: the length in an array's header, or a range's upper bound
gb_internal lbValue lb_unroll_read_bound(lbProcedure *p, lbUnrollLoop const &u) {
	if (u.counter != nullptr) {
		return lb_emit_conv(p, lb_build_expr(p, u.upper_expr), u.counter);
	}
	return lb_emit_load(p, lb_emit_struct_ep(p, u.array, 1));
}

gb_internal void lb_unroll_array_source(lbProcedure *p, lbUnrollLoop *u, Ast *expr) {
	u->type = base_type(type_of_expr(expr));
	switch (u->type->kind) {
	case Type_EnumeratedArray:
		u->array = lb_range_addr_get_ptr(p, lb_build_addr(p, expr));
		u->constant_count = exact_value_i64(u->type->EnumeratedArray.count);
		u->bound = lb_const_int(p->module, t_int, u->type->EnumeratedArray.count);
		break;
	case Type_Array: {
		lbAddr addr = lb_build_addr(p, expr);
		switch (addr.kind) {
		case lbAddr_Swizzle:
		case lbAddr_SwizzleLarge:
		case lbAddr_SwizzleSoa:
			u->array = lb_address_from_load(p, lb_addr_load(p, addr));
			break;
		case lbAddr_SoaVariable:
			lb_emit_soa_index_bounds_check(p, addr.addr, addr.soa.index, addr.soa.index_expr);
			u->soa_elem = addr;
			break;
		default:
			u->array = lb_range_addr_get_ptr(p, addr);
			break;
		}
		u->constant_count = exact_value_i64(u->type->Array.count);
		u->bound = lb_const_int(p->module, t_int, u->type->Array.count);
		break;
	}
	case Type_Slice:
		u->array = lb_build_expr(p, expr);
		u->bound = lb_slice_len(p, u->array);
		break;
	case Type_DynamicArray:
	case Type_FixedCapacityDynamicArray:
		u->array = lb_range_addr_get_ptr(p, lb_build_addr(p, expr));
		break;
	case Type_Struct:
		u->array = lb_range_addr_get_ptr(p, lb_build_addr(p, expr));
		u->bound = lb_soa_struct_len(p, u->array);
		if (u->type->Struct.soa_kind == StructSoa_Fixed) {
			u->constant_count = exact_value_i64(u->type->Struct.soa_count);
		}
		break;
	default:
		GB_PANIC("Invalid '#unroll for' type");
		break;
	}
}

gb_internal void lb_unroll_enum_source(lbProcedure *p, lbUnrollLoop *u, Type *enum_type) {
	i64 count = 0;
	u->array          = lb_enum_values_slice(p, enum_type, &count);
	u->type           = base_type(u->array.type);
	u->constant_count = exact_value_i64(count);
	u->bound          = lb_const_int(p->module, t_int, count);
}

gb_internal lbValue lb_unroll_array_elem_ptr(lbProcedure *p, lbUnrollLoop const &u, lbValue idx) {
	switch (u.type->kind) {
	case Type_Array:
		if (u.soa_elem.kind == lbAddr_SoaVariable) {
			lbValue ptr = lb_soa_array_component_elem_ptr(p, u.soa_elem, idx, u.type->Array.count);
			return lb_addr_soa_field_elem(ptr).addr;
		}
		return lb_emit_array_ep(p, u.array, idx);
	case Type_EnumeratedArray:
		return lb_emit_array_ep(p, u.array, idx);
	case Type_Slice:
		return lb_emit_ptr_offset(p, lb_slice_elem(p, u.array), idx);
	case Type_DynamicArray:
		return lb_emit_ptr_offset(p, lb_emit_load(p, lb_emit_struct_ep(p, u.array, 0)), idx);
	case Type_FixedCapacityDynamicArray:
		return lb_emit_array_ep(p, lb_emit_struct_ep(p, u.array, 0), idx);
	}
	GB_PANIC("Invalid '#unroll for' type");
	return {};
}

gb_internal void lb_unroll_range_source(lbProcedure *p, lbUnrollLoop *u, AstBinaryExpr *ie) {
	// an enum's values are counted in its backing type
	Type *t = core_type(type_of_expr(ie->left));
	if (t->kind == Type_Enum) {
		t = core_type(t->Enum.base_type);
	}
	u->op         = ie->op.kind == Token_RangeHalf ? Token_Lt : Token_LtEq;
	u->counter    = integer_endian_type_to_platform_type(t);
	u->upper_expr = ie->right;
	u->lower      = lb_emit_conv(p, lb_build_expr(p, ie->left), u->counter);
	if (unroll_bound_is_invariant(ie->right)) {
		u->bound = lb_unroll_read_bound(p, *u);
	}
	if (ie->left->tav.mode == Addressing_Constant && ie->right->tav.mode == Addressing_Constant) {
		u->constant_count = exact_value_interval_count(ie->op.kind, ie->left->tav.value(), ie->right->tav.value());
	}
}

// A copy of the body at `idx` of what the loop iterates over. With `check`, it first leaves the loop unless the key is
// within the bound. With `check_last`, a copy of a ..= range leaves the loop after the upper bound, so the value never wraps.
// `bound` is one already read for this copy.
gb_internal void lb_build_unroll_copy_at(lbProcedure *p, lbUnrollLoop const &u, lbValue idx, lbValue lane, bool check, bool check_last, lbValue bound={}) {
	lbValue key = lb_unroll_key(p, u, idx);
	if (bound.value == nullptr) {
		bound = u.bound;
	}
	if (check) {
		if (bound.value == nullptr) {
			bound = lb_unroll_read_bound(p, u);
		}
		lbBlock *body = lb_create_block(p, "for.unroll.body");
		lb_emit_if(p, lb_emit_comp(p, u.op, key, bound), body, u.done);
		lb_start_block(p, body);
	}

	lbValue val   = key; // a range's value
	lbValue index = idx;
	if (u.counter == nullptr) {
		if (u.val0_soa != nullptr) {
			lbAddr elem = lb_addr_soa_variable(u.array, idx, nullptr);
			map_set(&p->module->soa_values, u.val0_soa, elem);
			if (u.val0.addr.value != nullptr) {
				val = lb_addr_load(p, elem);
			}
		} else if (u.val0_ref != nullptr) {
			val = lb_unroll_array_elem_ptr(p, u, idx);
		} else if (u.val0.addr.value != nullptr) {
			val = lb_emit_load(p, lb_unroll_array_elem_ptr(p, u, idx));
		}
		if (u.type->kind == Type_EnumeratedArray) {
			// an enumerated array's index starts from its lowest value
			Type *it = u.type->EnumeratedArray.index;
			index = lb_emit_arith(p, Token_Add, idx, lb_const_value(p->module, it, *u.type->EnumeratedArray.min_value), it);
		}
	}
	lb_build_unroll_copy(p, u, val, index, lane);

	if (check_last && u.op == Token_LtEq) {
		lbBlock *next = lb_create_block(p, "for.unroll.next");
		lb_emit_if(p, lb_emit_comp(p, Token_CmpEq, key, bound), u.done, next);
		lb_start_block(p, next);
	}
}

// What remains from `key`, less one for ..=
gb_internal lbValue lb_unroll_remaining(lbProcedure *p, Type *rem_type, lbValue key, lbValue bound) {
	lbValue b = lb_emit_conv(p, bound, rem_type);
	lbValue k = lb_emit_conv(p, key, rem_type);
	return lb_emit_arith(p, Token_Sub, b, k, rem_type);
}

// Whether a whole group remains from `idx`
gb_internal lbValue lb_unroll_group_fits(lbProcedure *p, lbUnrollLoop const &u, Type *rem_type, i64 need, lbValue idx) {
	lbValue rem = lb_unroll_remaining(p, rem_type, lb_unroll_key(p, u, idx), u.bound);
	return lb_emit_comp(p, Token_LtEq, lb_const_int(p->module, rem_type, need), rem);
}

gb_internal void lb_emit_unroll_tail_check(lbProcedure *p, lbUnrollLoop const &u, lbValue rem) {
	if (lb_bounds_check_disabled(p)) {
		return;
	}
	TEMPORARY_ALLOCATOR_GUARD();

	lbValue left = lb_emit_conv(p, rem, t_int);
	if (u.op == Token_LtEq) {
		left = lb_unroll_add(p, left, 1);
	}
	auto args = array_make<lbValue>(temporary_allocator(), 5);
	lb_set_file_line_col(p, args, u.rs->unroll_token.pos);
	args[3] = left;
	args[4] = lb_const_int(p->module, t_int, u.N);
	lb_emit_runtime_call(p, p->context_stack.count > 0 ? "unroll_tail_error_with_context" : "unroll_tail_error_contextless", args);
}

gb_internal void lb_build_unroll_form(lbProcedure *p, lbUnrollLoop const &u) {
	lbModule *m = p->module;
	i64 N = u.N;

	lbAddr base = lb_add_local_generated(p, t_int, false);
	lb_addr_store(p, base, lb_const_int(m, t_int, 0));

	Type *rem_type = u.counter != nullptr ? type_unsigned_equivalent(u.counter) : t_int;
	i64 rem_bits = 8*type_size_of(rem_type);
	u64 rem_max  = rem_bits >= 64 ? U64_MAX : (1ull << rem_bits) - 1;
	i64 need = u.op == Token_LtEq ? N-1 : N; // what remains after a group's first copy
	bool has_groups = cast(u64)need <= rem_max;

	if (u.bound.value == nullptr) {
		/*
			base := 0
			for {
				// for each copy k
				if !(base+k < len(array)) { break }  // !(lower+base+k < upper), or <= for ..=
				body
				if lower+base+k == upper { break }   // for ..=
				...
				base += N
			}
		*/
		lbBlock *loop = lb_create_block(p, "for.unroll.loop");
		lb_emit_jump(p, loop);
		lb_start_block(p, loop);
		lbValue b = lb_addr_load(p, base);
		i64 k = 0;
		if (u.tail == OdinUnrollTail_None && N > 1) {
			// the first copy's check also checks that the group is whole
			lbValue key   = lb_unroll_key(p, u, b);
			lbValue bound = lb_unroll_read_bound(p, u);
			lbBlock *some = lb_create_block(p, "for.unroll.some");
			lb_emit_if(p, lb_emit_comp(p, u.op, key, bound), some, u.done);
			lb_start_block(p, some);

			lbValue rem = lb_unroll_remaining(p, rem_type, key, bound);
			lbBlock *group     = lb_create_block(p, "for.unroll.group");
			lbBlock *left_over = lb_create_block(p, "for.unroll.left_over");
			if (has_groups) {
				lb_emit_if(p, lb_emit_comp(p, Token_LtEq, lb_const_int(m, rem_type, need), rem), group, left_over);
			} else {
				lb_emit_jump(p, left_over);
			}
			lb_start_block(p, left_over);
			lb_emit_unroll_tail_check(p, u, rem);
			lb_emit_jump(p, u.done);

			lb_start_block(p, group);
			lb_build_unroll_copy_at(p, u, b, lb_const_int(m, t_int, 0), false, true, bound);
			k = 1;
		}
		for (; k < N; k++) {
			lb_build_unroll_copy_at(p, u, lb_unroll_add(p, b, k), lb_const_int(m, t_int, k), true, true);
		}
		lb_addr_store(p, base, lb_unroll_add(p, b, N));
		lb_emit_loop_back_edge(p, loop, lbLoopHint_NoUnroll);
		return;
	}

	/*
		base := 0
		if N <= len(array)-base {           // lower <= upper first, then N <= upper-(lower+base), or N-1 for ..=
			for {
				body // for each copy k, at base+k
				...
				base += N           // for ..=, break first when the last copy is at upper
				if !(N <= len(array)-base) { break }
			}
		}
		// tail=.Loop
		for base < len(array) {             // lower+base < upper, or <= for ..=
			body
			base += 1                   // for ..=, break first when at upper
		}
		// tail=.Unrolled, for each k < N-1
		if !(k < len(array)-base) { break } // or <= for ..=
		body
		// tail=.None
		unroll_tail_error(len(array)-base)
	*/
	bool has_tail = N > 1;
	ExactValue left = {}; // what the groups leave, when the count is known
	if (u.constant_count.kind == ExactValue_Integer) {
		ExactValue n = u.constant_count;
		left = exact_binary_operator_value(Token_Mod, n, exact_value_i64(N));
		has_groups = has_groups && compare_exact_values(Token_GtEq, n, exact_value_i64(N));
		has_tail   = has_tail && compare_exact_values(Token_NotEq, left, exact_value_i64(0));
	}

	lbBlock *tail  = has_tail ? lb_create_block(p, "for.unroll.tail") : u.done;
	lbBlock *start = has_groups ? lb_create_block(p, "for.unroll.start") : tail;
	if (u.counter != nullptr && (has_groups || (has_tail && u.tail != OdinUnrollTail_Loop))) {
		// what remains is the bound less the key, meaningful from a key at most the bound; after a group it still is
		lb_emit_if(p, lb_emit_comp(p, Token_LtEq, u.lower, u.bound), start, u.done);
	} else {
		lb_emit_jump(p, start);
	}

	if (has_groups) {
		// The test also ends each group. Tested only at the top, the copies look conditional to LLVM's first loop passes,
		// and an accumulator array's lanes come out in split vectors.
		lbBlock *group = lb_create_block(p, "for.unroll.group");
		lb_start_block(p, start);
		lb_emit_if(p, lb_unroll_group_fits(p, u, rem_type, need, lb_const_int(m, t_int, 0)), group, tail);

		lb_start_block(p, group);
		lbValue b = lb_addr_load(p, base);
		for (i64 k = 0; k < N; k++) {
			lb_build_unroll_copy_at(p, u, lb_unroll_add(p, b, k), lb_const_int(m, t_int, k), false, k == N-1);
		}
		lbValue next = lb_unroll_add(p, b, N);
		lb_addr_store(p, base, next);
		lb_emit_loop_back_edge(p, group, lbLoopHint_NoUnroll, lb_unroll_group_fits(p, u, rem_type, need, next), tail);
	}

	if (!has_tail) {
		return;
	}
	lb_start_block(p, tail);
	lbValue t = lb_addr_load(p, base);
	switch (u.tail) {
	case OdinUnrollTail_Loop: {
		lbValue lane = {};
		if (u.lane.addr.value != nullptr) {
			// The tail starts at a multiple of N
			lane = lb_emit_arith(p, Token_Mod, lb_emit_conv(p, t, t_uint), lb_const_int(m, t_uint, N), t_uint);
			lane = lb_emit_conv(p, lane, t_int);
		}
		// When it runs fewer than N times
		lb_build_unroll_copy_at(p, u, t, lane, true, true);
		lb_addr_store(p, base, lb_unroll_add(p, t, 1));
		lb_emit_loop_back_edge(p, tail, lbLoopHint_NoUnrollOrVectorize);
		break;
	}
	case OdinUnrollTail_Unrolled:
		if (left.kind == ExactValue_Integer) {
			for (i64 k = 0; k < exact_value_to_i64(left); k++) {
				lb_build_unroll_copy_at(p, u, lb_unroll_add(p, t, k), lb_const_int(m, t_int, k), false, false);
			}
		} else {
			lbValue rem = lb_unroll_remaining(p, rem_type, lb_unroll_key(p, u, t), u.bound);
			// past what the remaining count's type holds, no copy can run
			for (i64 k = 0; k < N-1 && cast(u64)k <= rem_max; k++) {
				lbBlock *copy = lb_create_block(p, "for.unroll.tail");
				lb_emit_if(p, lb_emit_comp(p, u.op, lb_const_int(m, rem_type, k), rem), copy, u.done);
				lb_start_block(p, copy);
				lb_build_unroll_copy_at(p, u, lb_unroll_add(p, t, k), lb_const_int(m, t_int, k), false, false);
			}
		}
		lb_emit_jump(p, u.done);
		break;
	case OdinUnrollTail_None:
		lb_emit_unroll_tail_check(p, u, lb_unroll_remaining(p, rem_type, lb_unroll_key(p, u, t), u.bound));
		lb_emit_jump(p, u.done);
		break;
	}
}

gb_internal void lb_build_unroll_loop(lbProcedure *p, lbUnrollLoop &u) {
	Ast *expr = unparen_expr(u.rs->expr);
	if (is_ast_range(expr)) {
		lb_unroll_range_source(p, &u, &expr->BinaryExpr);
	} else if (expr->tav.mode == Addressing_Type) {
		lb_unroll_enum_source(p, &u, type_deref(expr->tav.type));
	} else {
		lb_unroll_array_source(p, &u, expr);
	}
	AstRangeSnapshot *snapshot = u.rs->snapshot;
	if (snapshot == nullptr) {
		lb_build_unroll_form(p, u);
		return;
	}

	lbRangeSnapshot s = lb_range_snapshot_make();
	lbUnrollLoop fast = u;
	if (u.counter != nullptr) {
		lb_range_snapshot_begin(p, &s, snapshot);
		fast.bound = lb_unroll_read_bound(p, u);
	} else if (is_type_soa_struct(u.type)) {
		fast.array = lb_range_snapshot_begin_soa(p, &s, u.rs, u.array, u.bound).addr;
	} else {
		lbAddr slice = lb_range_snapshot_begin_dynamic_array(p, &s, u.rs, u.array);
		fast.type  = base_type(lb_addr_type(slice));
		fast.array = lb_addr_load(p, slice);
		fast.bound = lb_slice_len(p, fast.array);
	}
	lb_build_unroll_form(p, fast);
	if (lb_range_snapshot_end(p, &s)) {
		lb_start_block(p, s.reload);
		lb_build_unroll_form(p, u);
	}
}

gb_internal void lb_build_unroll_range_stmt(lbProcedure *p, AstRangeStmt *rs, Scope *scope) {
	lbModule *m = p->module;

	lb_open_scope(p, scope); // Open scope here

	if (rs->init != nullptr) {
		lb_build_stmt(p, rs->init);
	}

	lbUnrollLoop u = {};
	u.rs   = rs;
	u.done = lb_create_block(p, "for.unroll.done");
	u.op   = Token_Lt;

	Ast *val0 = rs->vals.count > 0 ? lb_strip_and_prefix(rs->vals[0]) : nullptr;
	Ast *val1 = rs->vals.count > 1 ? lb_strip_and_prefix(rs->vals[1]) : nullptr;
	if (val0 != nullptr && !is_blank_ident(val0)) {
		Entity *e = entity_of_node(val0);
		if ((e->flags & EntityFlag_SoaPtrField) != 0) {
			u.val0_soa = e;
			if (p->debug_info != nullptr && rs->vals[0]->kind == Ast_Ident) {
				u.val0 = lb_add_local_generated(p, e->type, false);
				lb_add_debug_local_variable(p, u.val0.addr.value, e->type, e->token);
			}
		} else if ((e->flags & EntityFlag_Value) != 0) {
			u.val0 = lb_add_local(p, e->type, e, true);
		} else {
			u.val0_ref = e;
		}
	}
	if (val1 != nullptr && !is_blank_ident(val1)) {
		Entity *e = entity_of_node(val1);
		u.val1 = lb_add_local(p, e->type, e, true);
	}
	if (rs->vals.count > 2 && !is_blank_ident(rs->vals[2])) {
		Entity *e = entity_of_node(rs->vals[2]);
		u.lane = lb_add_local(p, e->type, e, true);
	}

	Ast *expr = unparen_expr(rs->expr);
	if (rs->unroll_args.count != 0) {
		u.N = exact_value_to_i64(rs->unroll_args[0]->tav.value());
		if (rs->unroll_args.count > 1) {
			u.tail = cast(OdinUnrollTail)exact_value_to_i64(rs->unroll_args[1]->FieldValue.value->tav.value());
		}
		lb_build_unroll_loop(p, u);
	} else if (is_ast_range(expr)) {
		ast_node(ie, BinaryExpr, expr);
		GB_ASSERT(ie->left->tav.mode == Addressing_Constant);
		GB_ASSERT(ie->right->tav.mode == Addressing_Constant);

		Type *t = type_of_expr(ie->left);
		TokenKind op = ie->op.kind == Token_RangeHalf ? Token_Lt : Token_LtEq;
		ExactValue end = ie->right->tav.value();
		i64 index = 0;
		for (ExactValue val = ie->left->tav.value(); compare_exact_values(op, val, end); val = exact_value_increment_one(val)) {
			lb_build_unroll_copy(p, u, lb_const_value(m, t, val), lb_const_int(m, t_int, index++));
		}
	} else if (expr->tav.mode == Addressing_Type) {
		Type *et = type_deref(expr->tav.type);
		GB_ASSERT(is_type_enum(et));
		Type *bet = base_type(et);

		for_array(i, bet->Enum.fields) {
			Entity *field = bet->Enum.fields[i];
			GB_ASSERT(field->kind == Entity_Constant);
			lb_build_unroll_copy(p, u, lb_const_value(m, et, field->Constant.value), lb_const_int(m, t_int, i));
		}
	} else {
		Type *t = base_type(expr->tav.type);

		switch (t->kind) {
		case Type_Basic: {
			GB_ASSERT(expr->tav.mode == Addressing_Constant);
			GB_ASSERT(is_type_string(t));

			ExactValue value = expr->tav.value();
			GB_ASSERT(value.kind == ExactValue_String || value.kind == ExactValue_String16);
			bool  is_utf16 = value.kind == ExactValue_String16;
			isize len      = is_utf16 ? value.value_string16.len : value.value_string.len;

			isize offset = 0;
			while (offset < len) {
				Rune  codepoint = 0;
				isize width     = 0;
				if (is_utf16) {
					width = utf16_decode(value.value_string16.text+offset, len-offset, &codepoint);
				} else {
					width = utf8_decode(value.value_string.text+offset, len-offset, &codepoint);
				}
				lb_build_unroll_copy(p, u, lb_const_value(m, t_rune, exact_value_i64(codepoint)), lb_const_int(m, t_int, offset));
				offset += width;
			}
			break;
		}
		case Type_Array:
		case Type_EnumeratedArray:
		case Type_Struct: {
			i64 count = t->kind == Type_Array           ? t->Array.count           :
			            t->kind == Type_EnumeratedArray ? t->EnumeratedArray.count :
			                                              t->Struct.soa_count;
			if (count > 0) {
				lb_unroll_array_source(p, &u, expr);
				for (i64 i = 0; i < count; i++) {
					lb_build_unroll_copy_at(p, u, lb_const_int(m, t_int, i), {}, false, false);
				}
			}
			break;
		}
		default:
			GB_PANIC("Invalid '#unroll for' type");
			break;
		}
	}

	if (u.done->preds.count != 0) {
		lb_emit_jump(p, u.done);
		lb_start_block(p, u.done);
	}
	lb_close_scope(p, lbDeferExit_Default, nullptr, rs->body);
}

gb_internal bool lb_switch_stmt_can_be_trivial_jump_table(AstSwitchStmt *ss, bool *default_found_) {
	if (ss->tag == nullptr) {
		return false;
	}
	bool is_typeid = false;
	TypeAndValue tv = type_and_value_of_expr(ss->tag);
	if (is_type_integer(core_type(tv.type))) {
		// okay
	} else if (is_type_typeid(tv.type)) {
		// okay
		is_typeid = true;
	} else {
		return false;
	}

	ast_node(body, BlockStmt, ss->body);
	for (Ast *clause : body->stmts) {
		ast_node(cc, CaseClause, clause);

		if (cc->list.count == 0) {
			if (default_found_) *default_found_ = true;
			continue;
		}

		for (Ast *expr : cc->list) {
			expr = unparen_expr(expr);
			if (is_ast_range(expr)) {
				return false;
			}
			if (expr->tav.mode == Addressing_Type) {
				GB_ASSERT(is_typeid);
				continue;
			}
			tv = type_and_value_of_expr(expr);
			if (tv.mode != Addressing_Constant) {
				return false;
			}
			if (!is_type_integer(core_type(tv.type))) {
				return false;
			}
		}

	}

	if (is_typeid) {
		return false;
	}

	return true;
}


gb_internal void lb_build_switch_stmt(lbProcedure *p, AstSwitchStmt *ss, Scope *scope) {
	lb_open_scope(p, scope);

	if (ss->label != nullptr && p->debug_info != nullptr) {
		lbBlock *label = lb_create_block(p, "switch.label");
		lb_emit_jump(p, label);
		lb_start_block(p, label);

		LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_ast(p, ss->label));
		lb_add_debug_label(p, ss->label, label);
	}
	if (ss->init != nullptr) {
		lb_build_stmt(p, ss->init);
	}
	lbValue tag = lb_const_bool(p->module, t_llvm_bool, true);
	if (ss->tag != nullptr) {
		tag = lb_build_expr(p, ss->tag);
	}
	lbBlock *done = lb_create_block(p, "switch.done"); // NOTE(bill): Append later

	ast_node(body, BlockStmt, ss->body);

	isize case_count = body->stmts.count;
	Ast *default_clause = nullptr;
	Slice<Ast *> default_stmts = {};
	lbBlock *default_fall = nullptr;
	lbBlock *default_block = nullptr;
	lbBlock *fall = nullptr;

	bool default_found = false;
	bool is_trivial = lb_switch_stmt_can_be_trivial_jump_table(ss, &default_found);

	auto body_blocks = slice_make<lbBlock *>(permanent_allocator(), body->stmts.count);
	for_array(i, body->stmts) {
		Ast *clause = body->stmts[i];
		ast_node(cc, CaseClause, clause);

		char const *block_name = cc->list.count == 0 ? "switch.default.body" : "switch.case.body";

		if (is_trivial && cc->list.count >= 1) {
			gbString bn = gb_string_make(heap_allocator(), "switch.case.");

			Ast *first = cc->list[0];
			if (first->tav.mode == Addressing_Type) {
				bn = gb_string_appendc(bn, "type.");
			} else if (is_type_rune(first->tav.type)) {
				bn = gb_string_appendc(bn, "rune.");
			} else {
				bn = gb_string_appendc(bn, "value.");
			}

			for_array(i, cc->list) {
				if (i > 0) {
					bn = gb_string_appendc(bn, "..");
				}

				Ast *expr = cc->list[i];
				if (expr->tav.mode == Addressing_Type) {
					bn = write_type_to_string(bn, expr->tav.type, false);
				} else {
					ExactValue value = expr->tav.value();
					if (is_type_rune(expr->tav.type) && value.kind == ExactValue_Integer) {
						Rune r = cast(Rune)exact_value_to_i64(value);
						u8 rune_temp[6] = {};
						isize size = gb_utf8_encode_rune(rune_temp, r);
						bn = gb_string_append_length(bn, rune_temp, size);
					} else {
						bn = write_exact_value_to_string(bn, value, 1024);
					}
				}
			}

			block_name = cast(char const *)bn;
		}

		body_blocks[i] = lb_create_block(p, block_name);
		if (cc->list.count == 0) {
			default_block = body_blocks[i];
		}
	}


	LLVMValueRef switch_instr = nullptr;
	if (is_trivial) {
		isize num_cases = 0;
		for (Ast *clause : body->stmts) {
			ast_node(cc, CaseClause, clause);
			num_cases += cc->list.count;
		}

		LLVMBasicBlockRef end_block = done->block;
		if (default_block) {
			end_block = default_block->block;
		}

		switch_instr = LLVMBuildSwitch(p->builder, tag.value, end_block, cast(unsigned)num_cases);
	}


	for_array(i, body->stmts) {
		Ast *clause = body->stmts[i];
		ast_node(cc, CaseClause, clause);

		lbBlock *body = body_blocks[i];
		fall = done;
		if (i+1 < case_count) {
			fall = body_blocks[i+1];
		}

		if (cc->list.count == 0) {
			// default case
			default_clause = clause;
			default_stmts = cc->stmts;
			default_fall  = fall;
			if (switch_instr == nullptr) {
				default_block = body;
			} else {
				GB_ASSERT(default_block != nullptr);
			}
			continue;
		}

		lbBlock *next_cond = nullptr;
		if (p->debug_info != nullptr) {
			LLVMSetCurrentDebugLocation2(p->builder, lb_debug_end_location_from_ast(p, clause));
		}

		for (Ast *expr : cc->list) {
			expr = unparen_expr(expr);

			if (switch_instr != nullptr) {
				lbValue on_val = {};
				if (expr->tav.mode == Addressing_Type) {
					GB_ASSERT(is_type_typeid(tag.type));
					lbValue e = lb_typeid(p->module, expr->tav.type);
					on_val = lb_emit_conv(p, e, tag.type);
				} else {
					GB_ASSERT(expr->tav.mode == Addressing_Constant);
					GB_ASSERT(!is_ast_range(expr));

					on_val = lb_build_expr(p, expr);
					on_val = lb_emit_conv(p, on_val, tag.type);
				}

				GB_ASSERT(LLVMIsConstant(on_val.value));
				LLVMAddCase(switch_instr, on_val.value, body->block);
				continue;
			}

			next_cond = lb_create_block(p, "switch.case.next");

			lbValue cond = {};
			if (is_ast_range(expr)) {
				ast_node(ie, BinaryExpr, expr);
				TokenKind op = Token_Invalid;
				switch (ie->op.kind) {
				case Token_Ellipsis:  op = Token_LtEq; break;
				case Token_RangeFull: op = Token_LtEq; break;
				case Token_RangeHalf: op = Token_Lt;   break;
				default: GB_PANIC("Invalid interval operator"); break;
				}
				lbValue lhs = lb_build_expr(p, ie->left);
				lbValue rhs = lb_build_expr(p, ie->right);

				lbValue cond_lhs = lb_emit_comp(p, Token_LtEq, lhs, tag);
				lbValue cond_rhs = lb_emit_comp(p, op, tag, rhs);
				cond = lb_emit_arith(p, Token_And, cond_lhs, cond_rhs, t_bool);
			} else {
				if (expr->tav.mode == Addressing_Type) {
					GB_ASSERT(is_type_typeid(tag.type));
					lbValue e = lb_typeid(p->module, expr->tav.type);
					e = lb_emit_conv(p, e, tag.type);
					cond = lb_emit_comp(p, Token_CmpEq, tag, e);
				} else {
					cond = lb_emit_comp(p, Token_CmpEq, tag, lb_build_expr(p, expr));
				}
			}

			lb_emit_if(p, cond, body, next_cond);
			lb_start_block(p, next_cond);
		}
		lb_start_block(p, body);

		lb_push_target_list(p, ss->label, done, nullptr, fall);
		lb_open_scope(p, body->scope, true);
		lb_build_stmt_list(p, cc->stmts);
		lb_close_scope(p, lbDeferExit_Default, body, clause);
		lb_pop_target_list(p);

		lb_emit_jump(p, done);
		if (switch_instr == nullptr) {
			lb_start_block(p, next_cond);
		}
	}

	if (default_block != nullptr) {
		if (switch_instr == nullptr) {
			lb_emit_jump(p, default_block);
		}
		lb_start_block(p, default_block);

		lb_push_target_list(p, ss->label, done, nullptr, default_fall);
		lb_open_scope(p, default_block->scope, true);
		lb_build_stmt_list(p, default_stmts);
		lb_close_scope(p, lbDeferExit_Default, default_block, default_clause);
		lb_pop_target_list(p);
	}

	lb_emit_jump(p, done);
	lb_start_block(p, done);
	lb_close_scope(p, lbDeferExit_Default, done, ss->body);
}

gb_internal void lb_store_type_case_implicit(lbProcedure *p, Ast *clause, lbValue value, bool is_default_case) {
	Entity *e = implicit_entity_of_node(clause);
	GB_ASSERT(e != nullptr);
	if (e->flags & EntityFlag_Value) {
		// by value
		if (are_types_identical(e->type, value.type)) {
			lbAddr x = lb_add_local(p, e->type, e, false);
			lb_addr_store(p, x, value);
		} else {
			GB_ASSERT_MSG(are_types_identical(e->type, type_deref(value.type)), "%s", type_to_string(value.type));
			lbAddr x = lb_add_local(p, e->type, e, false);
			lb_addr_store(p, x, lb_emit_load(p, value));
		}
	} else {
		if (!is_default_case) {
			Type *clause_type = e->type;
			GB_ASSERT_MSG(are_types_identical(type_deref(clause_type), type_deref(value.type)), "%s %s", type_to_string(clause_type), type_to_string(value.type));
		}
		lb_add_entity(p->module, e, value);
	}
}

gb_internal lbAddr lb_store_range_stmt_val(lbProcedure *p, Ast *stmt_val, lbValue value) {
	Entity *e = entity_of_node(stmt_val);
	if (e == nullptr) {
		return {};
	}

	if ((e->flags & EntityFlag_Value) == 0) {
		if (LLVMIsALoadInst(value.value)) {
			lbValue ptr = lb_address_from_load_or_generate_local(p, value);
			lb_add_entity(p->module, e, ptr);
			lb_add_debug_local_variable(p, ptr.value, e->type, e->token);
			return lb_addr(ptr);
		}
	}

	// by value
	lbAddr addr = lb_add_local(p, e->type, e, false);
	lb_addr_store(p, addr, value);
	return addr;
}

gb_internal void lb_type_case_body(lbProcedure *p, Ast *label, Ast *clause, lbBlock *body, lbBlock *done) {
	ast_node(cc, CaseClause, clause);

	// NOTE(tf2spi): Debug info for label not generated here on purpose
	lb_push_target_list(p, label, done, nullptr, nullptr);
	lb_build_stmt_list(p, cc->stmts);
	lb_close_scope(p, lbDeferExit_Default, body, clause);
	lb_pop_target_list(p);

	lb_emit_jump(p, done);
}

gb_internal void lb_build_type_switch_stmt(lbProcedure *p, AstTypeSwitchStmt *ss) {
	lbModule *m = p->module;
	lb_open_scope(p, ss->scope);

	ast_node(as, AssignStmt, ss->tag);
	GB_ASSERT(as->lhs.count == 1);
	GB_ASSERT(as->rhs.count == 1);

	lbValue parent = lb_build_expr(p, as->rhs[0]);
	bool is_parent_ptr = is_type_pointer(parent.type);
	Type *parent_base_type = type_deref(parent.type);

	TypeSwitchKind switch_kind = check_valid_type_switch_type(parent.type);
	GB_ASSERT(switch_kind != TypeSwitch_Invalid);

	lbValue parent_value = parent;

	lbValue parent_ptr = parent;
	if (!is_parent_ptr) {
		parent_ptr = lb_address_from_load_or_generate_local(p, parent);
	}

	lbValue tag = {};
	lbValue union_data = {};
	if (switch_kind == TypeSwitch_Union) {
		union_data = lb_emit_conv(p, parent_ptr, t_rawptr);
		Type *union_type = type_deref(parent_ptr.type);
		if (is_type_union_maybe_pointer(union_type)) {
			tag = lb_emit_conv(p, lb_emit_comp_against_nil(p, Token_NotEq, parent_value), t_int);
		} else if (union_tag_size(union_type) == 0) {
			tag = {}; // there is no tag for a zero sized union
		} else {
			lbValue tag_ptr = lb_emit_union_tag_ptr(p, parent_ptr);
			tag = lb_emit_load(p, tag_ptr);
		}
	} else if (switch_kind == TypeSwitch_Any) {
		tag = lb_emit_load(p, lb_emit_struct_ep(p, parent_ptr, 1));
	} else {
		GB_PANIC("Unknown switch kind");
	}

	ast_node(body, BlockStmt, ss->body);

	lbBlock *done = lb_create_block(p, "typeswitch.done");
	lbBlock *else_block = done;
	lbBlock *default_block = nullptr;
	isize num_cases = 0;

	for (Ast *clause : body->stmts) {
		ast_node(cc, CaseClause, clause);
		num_cases += cc->list.count;
		if (cc->list.count == 0) {
			GB_ASSERT(default_block == nullptr);
			default_block = lb_create_block(p, "typeswitch.case.default");
			else_block = default_block;
		}
	}


	LLVMValueRef switch_instr = nullptr;
	if (type_size_of(parent_base_type) == 0) {
		GB_ASSERT(tag.value == nullptr);
		GB_ASSERT(switch_kind == TypeSwitch_Union); // zero size only possible for union{}
		Type *ut = type_deref(parent.type);
		switch_instr = LLVMBuildSwitch(p->builder, lb_const_int(m, union_tag_type(ut), 0).value, else_block->block, cast(unsigned)num_cases);
	} else {
		GB_ASSERT(tag.value != nullptr);
		switch_instr = LLVMBuildSwitch(p->builder, tag.value, else_block->block, cast(unsigned)num_cases);
	}

	bool all_by_reference = false;
	for (Ast *clause : body->stmts) {
		ast_node(cc, CaseClause, clause);
		if (cc->list.count != 1) {
			continue;
		}
		Entity *case_entity = implicit_entity_of_node(clause);
		all_by_reference |= (case_entity->flags & EntityFlag_Value) == 0;
		break;
	}

	// NOTE(bill, 2023-02-17): In the case of a pass by value, the value does need to be copied
	// to prevent errors such as these:
	//
	//	switch v in some_union {
	//	case i32:
	//		fmt.println(v) // 'i32'
	//		some_union = f32(123)
	//		fmt.println(v) // if `v` is an implicit reference, then the data is now completely corrupted
	//	case f32:
	//		fmt.println(v)
	//	}
	//
	lbAddr backing_data = {};
	if (!all_by_reference) {
		bool variants_found = false;
		i64 max_size = 0;
		i64 max_align = 1;
		for (Ast *clause : body->stmts) {
			ast_node(cc, CaseClause, clause);
			if (cc->list.count != 1) {
				continue;
			}
			Entity *case_entity = implicit_entity_of_node(clause);
			if (!is_type_untyped_nil(case_entity->type)) {
				max_size = gb_max(max_size, type_size_of(case_entity->type));
				max_align = gb_max(max_align, type_align_of(case_entity->type));
				variants_found = true;
			}
		}
		if (variants_found) {
			Type *t = alloc_type_array(t_u8, max_size);
			backing_data = lb_add_local(p, t, nullptr, false, true);
			GB_ASSERT(lb_try_update_alignment(backing_data.addr, cast(unsigned)max_align));
		}
	}
	lbValue backing_ptr = backing_data.addr;

	for (Ast *clause : body->stmts) {
		ast_node(cc, CaseClause, clause);

		Entity *case_entity = implicit_entity_of_node(clause);
		lb_open_scope(p, cc->scope, true);

		if (cc->list.count == 0) {
			lb_start_block(p, default_block);
			if (case_entity->flags & EntityFlag_Value) {
				lb_store_type_case_implicit(p, clause, parent_value, true);
			} else {
				lb_store_type_case_implicit(p, clause, parent_ptr, true);
			}
			lb_type_case_body(p, ss->label, clause, p->curr_block, done);
			continue;
		}

		char const *body_name = "typeswitch.case";

		if (!are_types_identical(case_entity->type, parent_base_type)) {
			gbString canonical_name = temp_canonical_string(case_entity->type);
			gbString bn = gb_string_make(heap_allocator(), "typeswitch.case.");
			bn = gb_string_append_length(bn, canonical_name, gb_string_length(canonical_name));
			body_name = cast(char const *)bn;
		}

		lbBlock *body = lb_create_block(p, body_name);
		if (p->debug_info != nullptr) {
			LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_ast(p, clause));
		}

		bool saw_nil = false;
		for (Ast *type_expr : cc->list) {
			Type *case_type = type_of_expr(type_expr);
			lbValue on_val = {};
			if (switch_kind == TypeSwitch_Union) {
				Type *ut = base_type(type_deref(parent.type));
				if (is_type_untyped_nil(case_type)) {
					GB_ASSERT(type_has_nil(ut));
					saw_nil = true;
					on_val = lb_const_int(m, union_tag_type(ut), 0);
				} else {
					Type *vt = type_info_variant_shim_type(ut, case_type);
					on_val = lb_const_union_tag(m, ut, vt ? vt : case_type);
				}

			} else if (switch_kind == TypeSwitch_Any) {
				if (is_type_untyped_nil(case_type)) {
					saw_nil = true;
					on_val = lb_const_nil(m, t_typeid);
				} else {
					on_val = lb_typeid(m, case_type);
				}
			}
			GB_ASSERT(on_val.value != nullptr);
			LLVMAddCase(switch_instr, on_val.value, body->block);
		}


		lb_start_block(p, body);

		bool by_reference = (case_entity->flags & EntityFlag_Value) == 0;

		if (cc->list.count == 1 && !saw_nil) {
			lbValue data = {};
			if (switch_kind == TypeSwitch_Union) {
				data = union_data;
			} else if (switch_kind == TypeSwitch_Any) {
				data = lb_emit_load(p, lb_emit_struct_ep(p, parent_ptr, 0));
			}
			GB_ASSERT(is_type_pointer(data.type));

			Type *ct = case_entity->type;
			Type *ct_ptr = alloc_type_pointer(ct);

			lbValue stored = {};
			if (switch_kind == TypeSwitch_Union) {
				Type *vt = type_info_variant_shim_type(base_type(parent_base_type), ct);
				if (vt != nullptr) {
					stored = lb_emit_load(p, lb_emit_union_variant_ptr(p, parent_ptr, vt));
					data = stored;
				}
			}

			lbValue ptr = {};

			if (backing_data.addr.value) { // by value
				GB_ASSERT(!by_reference);
				// make a copy of the case value
				lb_mem_copy_non_overlapping(p,
				                            backing_ptr, // dst
				                            data,        // src
				                            lb_const_int(p->module, t_int, type_size_of(case_entity->type)));
				ptr = lb_emit_conv(p, backing_ptr, ct_ptr);

			} else { // by reference
				GB_ASSERT(by_reference);
				if (stored.value != nullptr) {
					ptr = stored;
				} else if (switch_kind == TypeSwitch_Union) {
					ptr = lb_emit_union_variant_ptr(p, parent_ptr, ct);
				} else {
					ptr = lb_emit_conv(p, data, ct_ptr);
				}
			}
			GB_ASSERT(are_types_identical(case_entity->type, type_deref(ptr.type)));
			lb_add_entity(p->module, case_entity, ptr);
			lb_add_debug_local_variable(p, ptr.value, case_entity->type, case_entity->token);
		} else {
			if (by_reference) {
				lb_store_type_case_implicit(p, clause, parent_ptr, false);
			} else {
				lb_store_type_case_implicit(p, clause, parent_value, false);
			}
		}

		lb_type_case_body(p, ss->label, clause, body, done);
	}

	lb_emit_jump(p, done);
	lb_start_block(p, done);
	lb_close_scope(p, lbDeferExit_Default, done, ss->body);
}

gb_internal void lb_set_static_variable_linkage(lbModule *m, LLVMValueRef global, char const *name) {
	LLVM_SET_INTERNAL_WEAK_LINKAGE(global);
	if (!USE_SEPARATE_MODULES) {
		return;
	}
	// A procedure literal can be emitted in several modules, and each copy defines its statics
	LLVMSetVisibility(global, LLVMHiddenVisibility);
	if (build_context.metrics.os != TargetOs_darwin) {
		// Mach-O has no COMDATs, but merges weak definitions itself
		LLVMSetComdat(global, LLVMGetOrInsertComdat(m->mod, name));
	}
}

gb_internal void lb_build_static_variables(lbProcedure *p, AstValueDecl *vd) {
	for_array(i, vd->names) {
		lbValue value = {};


		Ast *ident = vd->names[i];
		GB_ASSERT(!is_blank_ident(ident));
		Entity *e = entity_of_node(ident);
		GB_ASSERT(e->flags & EntityFlag_Static);
		String name = e->token.string;

		if (vd->values.count > 0) {
			GB_ASSERT(vd->names.count == vd->values.count);
			Ast *ast_value = vd->values[i];
			GB_ASSERT(ast_value->tav.mode == Addressing_Constant ||
			          ast_value->tav.mode == Addressing_Invalid);

			auto cc = LB_CONST_CONTEXT_DEFAULT_NO_LOCAL;
			if (e->Variable.is_rodata) {
				cc.is_rodata = true;
			}
			value = lb_const_value(p->module, is_type_any(e->type) ? ast_value->tav.type : e->type, ast_value->tav.value(), cc);
		}

		String mangled_name = {};
		{
			gbString str = gb_string_make_length(permanent_allocator(), p->name.text, p->name.len);
			// Copies of a literal in different modules must agree on the same static.
			str = gb_string_append_fmt(str, "-.%.*s-%d", LIT(name), e->scope->index);
			mangled_name.text = cast(u8 *)str;
			mangled_name.len = gb_string_length(str);
		}

		char *c_name = alloc_cstring(permanent_allocator(), mangled_name);

		LLVMValueRef global = LLVMAddGlobal(p->module->mod, lb_type(p->module, e->type), c_name);
		LLVMSetAlignment(global, cast(u32)gb_max(type_align_of(e->type), e->Variable.custom_align));
		LLVMSetInitializer(global, LLVMConstNull(lb_type(p->module, e->type)));

		if (e->Variable.is_rodata) {
			LLVMSetGlobalConstant(global, true);
		}

		lb_apply_thread_local_model(global, e->Variable.thread_local_model);
		lb_set_static_variable_linkage(p->module, global, c_name);

		if (value.value != nullptr) {
			if (is_type_any(e->type)) {
				Type *var_type = default_type(value.type);

				gbString var_name = gb_string_make(temporary_allocator(), "__$static_any::");
				var_name = gb_string_append_length(var_name, mangled_name.text, mangled_name.len);

				lbAddr var_global = lb_add_global_generated_with_name(p->module, var_type, value, make_string_c(var_name), nullptr);
				LLVMValueRef var_global_ref = var_global.addr.value;

				if (e->Variable.is_rodata) {
					LLVMSetGlobalConstant(var_global_ref, true);
				}

				lb_apply_thread_local_model(var_global_ref, e->Variable.thread_local_model);
				lb_set_static_variable_linkage(p->module, var_global_ref, var_name);

				auto vals = array_make<LLVMValueRef>(temporary_allocator(), 0, 3);
				array_add(&vals, lb_emit_conv(p, var_global.addr, t_rawptr).value);
				if (build_context.metrics.ptr_size == 4) {
					array_add(&vals, LLVMConstNull(lb_type_padding_filler(p->module, 4, 4)));
				}
				array_add(&vals, lb_typeid(p->module, var_type).value);

				LLVMValueRef init = llvm_const_named_struct(p->module, e->type, vals.data, vals.count);
				LLVMSetInitializer(global, init);
			} else {
				LLVMTypeRef expected_type = lb_type(p->module, e->type);
				LLVMTypeRef actual_type = LLVMTypeOf(value.value);
				GB_ASSERT_MSG(lb_sizeof(actual_type) == lb_sizeof(expected_type),
					"size mismatch for @(static) initializer of %.*s",
					LIT(name));
				if (actual_type != expected_type) {
					LLVMDeleteGlobal(global);
					global = LLVMAddGlobal(p->module->mod, actual_type, c_name);
					LLVMSetAlignment(global, cast(u32)gb_max(type_align_of(e->type), e->Variable.custom_align));
					if (e->Variable.is_rodata) {
						LLVMSetGlobalConstant(global, true);
					}
					lb_apply_thread_local_model(global, e->Variable.thread_local_model);
					lb_set_static_variable_linkage(p->module, global, c_name);
				}
				LLVMSetInitializer(global, value.value);
			}
		}

		lb_add_debug_info_static_variable(p, e, global);
		lbValue global_val = {global, alloc_type_pointer(e->type)};
		lb_add_entity(p->module, e, global_val);
		lb_add_member(p->module, mangled_name, global_val);
	}
}

gb_internal isize lb_append_tuple_values(lbProcedure *p, Array<lbValue> *dst_values, lbValue src_value) {
	isize init_count = dst_values->count;
	Type *t = src_value.type;
	if (t->kind == Type_Tuple) {
		lbTupleFix *tf = map_get(&p->tuple_fix_map, src_value.value);
		if (tf) {
			for (lbValue const &value : tf->values) {
				array_add(dst_values, value);
			}
		} else {
			for_array(i, t->Tuple.variables) {
				lbValue v = lb_emit_tuple_ev(p, src_value, cast(i32)i);
				array_add(dst_values, v);
			}
		}
	} else {
		array_add(dst_values, src_value);
	}
	return dst_values->count - init_count;
}


gb_internal bool lb_is_large_plain_load(lbModule *m, LLVMValueRef value) {
	if (!lb_is_plain_load(m, value)) {
		return false;
	}
	return lb_sizeof(LLVMTypeOf(value)) > LB_MAX_STORE_SIZE;
}

gb_internal bool lb_load_reads_alloca_after(lbProcedure *p, LLVMValueRef load, LLVMValueRef decl_marker) {
	LLVMValueRef base = lb_pointer_base(LLVMGetOperand(load, 0));
	if (!LLVMIsAAllocaInst(base)) {
		return false;
	}
	LLVMValueRef it = decl_marker != nullptr ? LLVMGetNextInstruction(decl_marker) : LLVMGetFirstInstruction(p->entry_block->block);
	for (; it != p->decls_end; it = LLVMGetNextInstruction(it)) {
		if (it == base) {
			return true;
		}
	}
	return false;
}

gb_internal bool lb_is_instr_memory_preserving(LLVMValueRef instr) {
	return LLVMIsALoadInst(instr)            ||
	       LLVMIsAGetElementPtrInst(instr)   ||
	       LLVMIsACastInst(instr)            ||
	       LLVMIsABinaryOperator(instr)      ||
	       LLVMIsAUnaryOperator(instr)       ||
	       LLVMIsACmpInst(instr)             ||
	       LLVMIsASelectInst(instr)          ||
	       LLVMIsAExtractValueInst(instr)    ||
	       LLVMIsAInsertValueInst(instr)     ||
	       LLVMIsAExtractElementInst(instr)  ||
	       LLVMIsAInsertElementInst(instr)   ||
	       LLVMIsAShuffleVectorInst(instr)   ||
	       LLVMIsAFreezeInst(instr)          ||
	       LLVMIsADbgInfoIntrinsic(instr);
}

gb_internal bool lb_load_is_last_memory_access(lbProcedure *p, LLVMValueRef load) {
	if (LLVMGetInstructionParent(load) != p->curr_block->block) {
		return false;
	}
	for (LLVMValueRef it = LLVMGetNextInstruction(load); it != nullptr; it = LLVMGetNextInstruction(it)) {
		if (!lb_is_instr_memory_preserving(it)) {
			return false;
		}
	}
	return true;
}

gb_internal isize lb_acquire_multi_assign_copy_slot(lbProcedure *p, Type *type) {
	for_array(i, p->multi_assign_copy_slots) {
		lbMultiAssignCopySlot &slot = p->multi_assign_copy_slots[i];
		if (!slot.in_use && are_types_identical(slot.type, type)) {
			slot.in_use = true;
			return i;
		}
	}
	lbAddr addr = lb_add_local_generated(p, type, false);
	lbMultiAssignCopySlot slot = {};
	slot.type   = type;
	slot.ptr    = addr.addr.value;
	slot.in_use = true;
	array_add(&p->multi_assign_copy_slots, slot);
	return p->multi_assign_copy_slots.count-1;
}

// NOTE: Copies a large loaded value into a local right after its load, so it is stored by copying memory and
// not as a first-class aggregate, which LLVM splits per element and can take minutes to optimize
gb_internal isize lb_copy_loaded_value_to_local(lbProcedure *p, lbValue *value, bool reuse_slot) {
	LLVMValueRef load = value->value;
	i64 size = lb_sizeof(LLVMTypeOf(load));

	isize slot_index = -1;
	lbValue copy = {};
	if (reuse_slot) {
		slot_index = lb_acquire_multi_assign_copy_slot(p, value->type);
		copy.value = p->multi_assign_copy_slots[slot_index].ptr;
		copy.type  = alloc_type_pointer(value->type);
	} else {
		copy = lb_add_local_generated(p, value->type, false).addr;
	}

	LLVMMetadataRef prev_loc = LLVMGetCurrentDebugLocation2(p->builder);
	LLVMValueRef next = LLVMGetNextInstruction(load);
	if (next != nullptr) {
		LLVMPositionBuilderBefore(p->builder, next);
	} else {
		LLVMPositionBuilderAtEnd(p->builder, LLVMGetInstructionParent(load));
	}
	LLVMSetCurrentDebugLocation2(p->builder, LLVMInstructionGetDebugLoc(load));
	LLVMBuildMemCpy(p->builder,
	                copy.value, lb_try_get_alignment(copy.value, 1),
	                LLVMGetOperand(load, 0), LLVMGetAlignment(load),
	                LLVMConstInt(LLVMInt64TypeInContext(p->module->ctx), size, false));
	LLVMPositionBuilderAtEnd(p->builder, p->curr_block->block);
	LLVMSetCurrentDebugLocation2(p->builder, prev_loc);

	*value = lb_addr_load(p, lb_addr(copy));
	return slot_index;
}

gb_internal void lb_build_assignment(lbProcedure *p, Array<lbAddr> &lvals, Slice<Ast *> const &values) {
	if (values.count == 0) {
		return;
	}

	LLVMValueRef decl_marker = LLVMGetPreviousInstruction(p->decls_end);

	auto inits = array_make<lbValue>(permanent_allocator(), 0, lvals.count);

	for (Ast *rhs : values) {
		lbValue init = lb_build_expr(p, rhs);
		lb_append_tuple_values(p, &inits, init);
	}

	bool prev_in_assignment = p->in_multi_assignment;

	isize first_lval = -1;
	for_array(i, lvals) {
		if (lvals[i].addr.value != nullptr) {
			// check if it is not a blank identifier
			first_lval = i;
			break;
		}
	}

	GB_ASSERT(lvals.count == inits.count);
	bool multi = inits.count > 1;
	auto store_from_memory = slice_make<bool>(temporary_allocator(), inits.count);
	auto copy_slots = slice_make<isize>(temporary_allocator(), inits.count);
	for_array(i, copy_slots) {
		copy_slots[i] = -1;
	}
	if (multi) {
		auto large = slice_make<bool>(temporary_allocator(), inits.count);
		auto plain = slice_make<bool>(temporary_allocator(), inits.count);
		for_array(i, inits) {
			if (lvals[i].addr.value == nullptr || !lb_is_large_plain_load(p->module, inits[i].value)) {
				continue;
			}
			large[i] = true;
			plain[i] = lvals[i].kind == lbAddr_Default && are_types_identical(lb_addr_type(lvals[i]), inits[i].type);
			if (lb_load_reads_alloca_after(p, inits[i].value, decl_marker)) {
				store_from_memory[i] = true;
			} else if (i == first_lval && plain[i] && lb_load_is_last_memory_access(p, inits[i].value)) {
				store_from_memory[i] = true;
			}
		}
		for_array(i, inits) {
			if (large[i] && !store_from_memory[i]) {
				copy_slots[i] = lb_copy_loaded_value_to_local(p, &inits[i], plain[i]);
				store_from_memory[i] = true;
			}
		}
	}

	for_array(i, inits) {
		lbAddr lval = lvals[i];
		lbValue init = inits[i];
		// NOTE: these values are read from memory when they are stored, as no earlier store of this assignment writes them:
		// copies, temporaries created after the targets were built, and the first value when its target is a plain
		// variable and nothing after its load writes memory
		p->in_multi_assignment = multi && !store_from_memory[i];
		lb_addr_store(p, lval, init);
	}

	for_array(i, copy_slots) {
		if (copy_slots[i] >= 0) {
			p->multi_assign_copy_slots[copy_slots[i]].in_use = false;
		}
	}

	p->in_multi_assignment = prev_in_assignment;
}

gb_internal bool lb_has_wide_vector_field(LLVMTypeRef type) {
	unsigned n = LLVMCountStructElementTypes(type);
	for (unsigned i = 0; i < n; i++) {
		LLVMTypeRef field = LLVMStructGetTypeAtIndex(type, i);
		if (lb_is_type_kind(field, LLVMVectorTypeKind) && lb_sizeof(field) > 8) {
			return true;
		}
	}
	return false;
}

gb_internal LLVMValueRef lb_load_at(lbProcedure *p, LLVMTypeRef type, LLVMValueRef ptr, u64 offset, unsigned align) {
	LLVMValueRef index = LLVMConstInt(LLVMInt64TypeInContext(p->module->ctx), offset, false);
	LLVMValueRef addr  = LLVMBuildInBoundsGEP2(p->builder, LLVMInt8TypeInContext(p->module->ctx), ptr, &index, 1, "");
	LLVMValueRef value = LLVMBuildLoad2(p->builder, type, addr, "");
	LLVMSetAlignment(value, gb_min(align, cast(unsigned)lb_sizeof(type)));
	// NOTE(bill): SelectionDAG joins loads next to each other into one wider load.
	// That load would stall again.
	LLVMSetVolatile(value, true);
	return value;
}

// Loads the struct `type` from `ptr` with a vector field loaded one element at a time, for `-o:none` only.
// Each load is no wider than the stores that wrote the elements.
gb_internal LLVMValueRef lb_load_by_elements(lbProcedure *p, LLVMTypeRef type, LLVMValueRef ptr, unsigned align) {
	LLVMTargetDataRef td        = LLVMGetModuleDataLayout(p->module->mod);
	LLVMTypeRef       lane_type = LLVMInt32TypeInContext(p->module->ctx);

	LLVMValueRef res = LLVMGetUndef(type);
	unsigned n = LLVMCountStructElementTypes(type);
	for (unsigned i = 0; i < n; i++) {
		LLVMTypeRef  field  = LLVMStructGetTypeAtIndex(type, i);
		u64          offset = LLVMOffsetOfElement(td, type, i);
		LLVMValueRef value  = nullptr;
		if (lb_is_type_kind(field, LLVMVectorTypeKind)) {
			LLVMTypeRef elem      = OdinLLVMGetVectorElementType(field);
			u64         elem_size = cast(u64)lb_sizeof(elem);
			value = LLVMGetUndef(field);
			for (unsigned k = 0; k < LLVMGetVectorSize(field); k++) {
				LLVMValueRef lane = lb_load_at(p, elem, ptr, offset + k*elem_size, align);
				value = LLVMBuildInsertElement(p->builder, value, lane, LLVMConstInt(lane_type, k, false), "");
			}
		} else {
			value = lb_load_at(p, field, ptr, offset, align);
		}
		res = LLVMBuildInsertValue(p->builder, res, value, i, "");
	}
	return res;
}

gb_internal void lb_build_return_stmt_internal(lbProcedure *p, lbValue res, TokenPos pos) {
	lbFunctionType *ft = lb_get_function_type(p->module, p->type);
	bool return_by_pointer = ft->ret.kind == lbArg_Indirect;
	bool split_returns = ft->multiple_return_original_type != nullptr;

	if (split_returns) {
		GB_ASSERT(res.value == nullptr || !is_type_tuple(res.type));
	}

	if (return_by_pointer) {
		if (res.value != nullptr) {
			LLVMValueRef res_val = res.value;
			i64 sz = type_size_of(res.type);
			if (lb_is_plain_load(p->module, res_val) && sz > build_context.int_size) {
				lbValue ptr = lb_address_from_load_or_generate_local(p, res);
				lb_mem_copy_non_overlapping(p, p->return_ptr.addr, ptr, lb_const_int(p->module, t_int, sz));
			} else {
				LLVMBuildStore(p->builder, res_val, p->return_ptr.addr.value);
			}
		} else {
			LLVMBuildStore(p->builder, LLVMConstNull(p->abi_function_type->ret.type), p->return_ptr.addr.value);
		}

		lb_emit_defer_stmts(p, lbDeferExit_Return, nullptr, pos);

		// Check for terminator in the defer stmts
		LLVMValueRef instr = LLVMGetLastInstruction(p->curr_block->block);
		if (!lb_is_instr_terminating(instr)) {
			LLVMBuildRetVoid(p->builder);
		}
	} else {
		LLVMValueRef ret_val = res.value;
		LLVMTypeRef ret_type = p->abi_function_type->ret.type;
		if (LLVMTypeRef cast_type = p->abi_function_type->ret.cast_type) {
			ret_type = cast_type;
		}

		if (ft->ret.coerce_offsets.count > 0) {
			ret_val = lb_coerce_fields_load(p, res, &ft->ret);
		} else if (ft->ret.flattened) {
			ret_val = OdinLLVMBuildTransmute(p, ret_val, ft->ret.type);
			ret_val = lb_rebuild_from_leaves(p, ret_val, ret_type);
		} else if (ft->ret.split_vector) {
			ret_val = OdinLLVMBuildTransmute(p, ret_val, ft->ret.type);
			ret_val = lb_split_vector(p, ret_val, ret_type);
		} else if (LLVMGetTypeKind(ret_type) == LLVMStructTypeKind) {
			LLVMTypeRef src_type = LLVMTypeOf(ret_val);

			if (p->temp_callee_return_struct_memory == nullptr) {
				i64 max_align = gb_max(lb_alignof(ret_type), lb_alignof(src_type));
				p->temp_callee_return_struct_memory = llvm_alloca(p, ret_type, max_align);
			}
			// NOTE(bill): Unoptimized code keeps the result in memory, written an element at a time.
			// A vector loaded straight over smaller stores cannot be forwarded from them, and the processor stalls.
			// At `-o:none` a vector is loaded an element at a time too.
			bool by_elements = build_context.optimization_level < 0 && lb_has_wide_vector_field(ret_type);
			if (by_elements && lb_is_plain_load(p->module, ret_val) && lb_sizeof(ret_type) <= lb_sizeof(src_type)) {
				ret_val = lb_load_by_elements(p, ret_type, LLVMGetOperand(ret_val, 0), LLVMGetAlignment(ret_val));
			} else {
				// reuse the temp return value memory where possible
				LLVMValueRef ptr = p->temp_callee_return_struct_memory;
				LLVMValueRef nptr = LLVMBuildPointerCast(p->builder, ptr, LLVMPointerType(src_type, 0), "");
				LLVMBuildStore(p->builder, ret_val, nptr);
				if (by_elements) {
					ret_val = lb_load_by_elements(p, ret_type, ptr, LLVMGetAlignment(ptr));
				} else {
					ret_val = OdinLLVMBuildLoad(p, ret_type, ptr);
				}
			}
		} else {
			ret_val = OdinLLVMBuildTransmute(p, ret_val, ret_type);
		}

		lb_emit_defer_stmts(p, lbDeferExit_Return, nullptr, pos);

		// Check for terminator in the defer stmts
		LLVMValueRef instr = LLVMGetLastInstruction(p->curr_block->block);
		if (!lb_is_instr_terminating(instr)) {
			LLVMBuildRet(p->builder, ret_val);
		}
	}
}
gb_internal void lb_build_return_stmt(lbProcedure *p, Slice<Ast *> const &return_results, TokenPos pos) {
	lb_ensure_abi_function_type(p->module, p);

	isize return_count = p->type->Proc.result_count;

	if (return_count == 0) {
		// No return values

		lb_emit_defer_stmts(p, lbDeferExit_Return, nullptr, pos);

		// Check for terminator in the defer stmts
		LLVMValueRef instr = LLVMGetLastInstruction(p->curr_block->block);
		if (!lb_is_instr_terminating(instr)) {
			LLVMBuildRetVoid(p->builder);
		}
		return;
	}

	lbValue res = {};

	TypeTuple *tuple = &p->type->Proc.results->Tuple;
	isize res_count = return_results.count;

	lbFunctionType *ft = lb_get_function_type(p->module, p->type);
	bool return_by_pointer = ft->ret.kind == lbArg_Indirect;

	if (return_count == 1) {
		Entity *e = tuple->variables[0];

		if (LB_ENABLE_BASIC_RVO && res_count == 1 && return_by_pointer) {
			Ast *ret_expr = unparen_expr(return_results[0]);

			// NOTE(bill): @RVO for `return call()` in a procedure which uses `sret` and has no defers
			// This forwards the sret pointer directly to the callee
			if (p->defer_stmts.count == 0) {
				if (ret_expr->kind == Ast_CallExpr && lb_call_sret_eligible(p, ret_expr, e->type)) {
					lbValue sret_ptr = p->return_ptr.addr;
					lb_build_call_expr(p, ret_expr, &sret_ptr);
					if (p->type->Proc.has_named_results && e->token.string != "") {
						res = lb_emit_load(p, p->return_ptr.addr);
						rw_mutex_shared_lock(&p->module->values_mutex);
						lbValue found = map_must_get(&p->module->values, e);
						rw_mutex_shared_unlock(&p->module->values_mutex);
						lb_emit_store(p, found, lb_emit_conv(p, res, e->type));
					}
					// lifetime ends are emitted in lb_emit_defer_stmts,
					// but no defers run on this path, so call it explicitly
					lb_emit_lifetime_ends(p, lbDeferExit_Return, nullptr);
					LLVMBuildRetVoid(p->builder);
					return;
				}
			}

			// NOTE(bill): @RVO for `x := call(); ...; return x`
			if (p->sret_rvo_entity != nullptr) {
				if (ret_expr->kind == Ast_Ident) {
					Entity *ret_e = entity_of_node(ret_expr);
					if (ret_e == p->sret_rvo_entity) {
						lb_emit_defer_stmts(p, lbDeferExit_Return, nullptr, pos);
						LLVMValueRef instr = LLVMGetLastInstruction(p->curr_block->block);
						if (!lb_is_instr_terminating(instr)) {
							LLVMBuildRetVoid(p->builder);
						}
						return;
					}
				}
			}
		}


		if (res_count == 0) {
			rw_mutex_shared_lock(&p->module->values_mutex);
			lbValue found = map_must_get(&p->module->values, e);
			rw_mutex_shared_unlock(&p->module->values_mutex);
			res = lb_emit_load(p, found);
		} else {
			res = lb_build_expr(p, return_results[0]);
			res = lb_emit_conv(p, res, e->type);
		}
		if (p->type->Proc.has_named_results) {
			// NOTE(bill): store the named values before returning
			if (e->token.string != "") {
				rw_mutex_shared_lock(&p->module->values_mutex);
				lbValue found = map_must_get(&p->module->values, e);
				rw_mutex_shared_unlock(&p->module->values_mutex);
				lb_emit_store(p, found, lb_emit_conv(p, res, e->type));
			}
		}

	} else {
		auto results = array_make<lbValue>(permanent_allocator(), 0, return_count);

		if (res_count != 0) {
			for (isize res_index = 0; res_index < res_count; res_index++) {
				lbValue res = lb_build_expr(p, return_results[res_index]);
				lb_append_tuple_values(p, &results, res);
			}
		} else {
			for (isize res_index = 0; res_index < return_count; res_index++) {
				Entity *e = tuple->variables[res_index];
				rw_mutex_shared_lock(&p->module->values_mutex);
				lbValue found = map_must_get(&p->module->values, e);
				rw_mutex_shared_unlock(&p->module->values_mutex);
				lbValue res = lb_emit_load(p, found);
				array_add(&results, res);
			}
		}

		GB_ASSERT(results.count == return_count);

		if (p->type->Proc.has_named_results) {
			auto named_results = slice_make<lbValue>(temporary_allocator(), results.count);
			auto values = slice_make<lbValue>(temporary_allocator(), results.count);

			// NOTE(bill): store the named values before returning
			for_array(i, p->type->Proc.results->Tuple.variables) {
				Entity *e = p->type->Proc.results->Tuple.variables[i];
				if (e->kind != Entity_Variable) {
					continue;
				}

				if (e->token.string == "") {
					continue;
				}
				rw_mutex_shared_lock(&p->module->values_mutex);
				named_results[i] = map_must_get(&p->module->values, e);
				rw_mutex_shared_unlock(&p->module->values_mutex);
				values[i] = lb_emit_conv(p, results[i], e->type);
			}

			for_array(i, named_results) {
				lb_emit_store(p, named_results[i], values[i]);
			}
		}

		bool split_returns = ft->multiple_return_original_type != nullptr;
		if (split_returns) {
			auto result_values = slice_make<lbValue>(temporary_allocator(), results.count);
			auto result_eps = slice_make<lbValue>(temporary_allocator(), results.count-1);

			for_array(i, results) {
				result_values[i] = lb_emit_conv(p, results[i], tuple->variables[i]->type);
			}

			isize split_index = lb_function_type_split_results_index(ft);
			for_array(i, result_eps) {
				lbValue result_ep = {};
				result_ep.value = LLVMGetParam(p->value, lb_function_type_arg_param_index(ft, cast(unsigned)(split_index+i)));
				result_ep.type = alloc_type_pointer(tuple->variables[i]->type);
				result_eps[i] = result_ep;
			}
			for_array(i, result_eps) {
				lb_emit_store(p, result_eps[i], result_values[i]);
			}
			if (return_by_pointer) {
				GB_ASSERT(result_values.count-1 == result_eps.count);
				lb_addr_store(p, p->return_ptr, result_values[result_values.count-1]);

				lb_emit_defer_stmts(p, lbDeferExit_Return, nullptr, pos);
				LLVMBuildRetVoid(p->builder);
				return;
			} else {
				return lb_build_return_stmt_internal(p, result_values[result_values.count-1], pos);
			}

		} else {
			Type *ret_type = p->type->Proc.results;

			auto result_values = slice_make<lbValue>(temporary_allocator(), results.count);
			for_array(i, results) {
				result_values[i] = lb_emit_conv(p, results[i], tuple->variables[i]->type);
			}

			if (return_by_pointer) {
				res = p->return_ptr.addr;
				auto result_eps = slice_make<lbValue>(temporary_allocator(), results.count);
				for_array(i, results) {
					result_eps[i] = lb_emit_struct_ep(p, res, cast(i32)i);
				}
				for_array(i, result_eps) {
					lb_emit_store(p, result_eps[i], result_values[i]);
				}
				lb_emit_defer_stmts(p, lbDeferExit_Return, nullptr, pos);
				LLVMBuildRetVoid(p->builder);
				return;
			}

			res = lb_build_struct_value(p, ret_type, result_values.data, result_values.count);
		}
	}
	lb_build_return_stmt_internal(p, res, pos);
}

gb_internal void lb_build_if_stmt(lbProcedure *p, Ast *node) {
	ast_node(is, IfStmt, node);
	lb_open_scope(p, is->scope); // Scope #1
	defer (lb_close_scope(p, lbDeferExit_Default, nullptr, node));

	lbBlock *then = lb_create_block(p, "if.then");
	lbBlock *done = lb_create_block(p, "if.done");
	lbBlock *else_ = done;
	if (is->else_stmt != nullptr) {
		else_ = lb_create_block(p, "if.else");
	}
	if (is->label != nullptr) {
		if (p->debug_info != nullptr) {
			lbBlock *label = lb_create_block(p, "if.label");
			lb_emit_jump(p, label);
			lb_start_block(p, label);

			LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_ast(p, is->label));
			lb_add_debug_label(p, is->label, label);
		}
		lbTargetList *tl = lb_push_target_list(p, is->label, done, nullptr, nullptr);
		tl->is_block = true;
	}
	if (is->init != nullptr) {
		lbBlock *init = lb_create_block(p, "if.init");
		lb_emit_jump(p, init);
		lb_start_block(p, init);

		lb_build_stmt(p, is->init);
	}

	lbValue cond = lb_build_cond(p, is->cond, then, else_);
	// Note `cond.value` only set for non-and/or conditions and const negs so that the `LLVMIsConstant()`
	// and `LLVMConstIntGetZExtValue()` calls below will be valid and `LLVMInstructionEraseFromParent()`
	// will target the correct (& only) branch statement

	if (cond.value && LLVMIsAConstantInt(cond.value)) {
		// NOTE(bill): Do a compile time short circuit for when the condition is constantly known.
		// This done manually rather than relying on the SSA passes because sometimes the SSA passes
		// miss some even if they are constantly known, especially with few optimization passes.

		bool const_cond = LLVMConstIntGetZExtValue(cond.value) != 0;

		LLVMValueRef if_instr = LLVMGetLastInstruction(p->curr_block->block);
#if LLVM_VERSION_MAJOR >= 23
		GB_ASSERT((LLVMGetInstructionOpcode(if_instr) == LLVMUncondBr) ||
                  (LLVMGetInstructionOpcode(if_instr) == LLVMCondBr));
#else
		GB_ASSERT(LLVMGetInstructionOpcode(if_instr) == LLVMBr);
#endif
		GB_ASSERT(LLVMIsConditional(if_instr));
		LLVMInstructionEraseFromParent(if_instr);


		if (const_cond) {
			lb_emit_jump(p, then);
			lb_start_block(p, then);

			lb_build_stmt(p, is->body);
			if (p->debug_info != nullptr) {
				LLVMSetCurrentDebugLocation2(p->builder, lb_debug_end_location_from_ast(p, is->body));
			}
			lb_emit_jump(p, done);
		} else {
			if (is->else_stmt != nullptr) {
				lb_emit_jump(p, else_);
				lb_start_block(p, else_);

				lb_open_scope(p, scope_of_node(is->else_stmt));
				lb_build_stmt(p, is->else_stmt);
				lb_close_scope(p, lbDeferExit_Default, nullptr, is->else_stmt);
				if (p->debug_info != nullptr) {
					LLVMSetCurrentDebugLocation2(p->builder, lb_debug_end_location_from_ast(p, is->else_stmt));
				}
			}
			lb_emit_jump(p, done);

		}
	} else {
		lb_start_block(p, then);

		lb_build_stmt(p, is->body);
		if (p->debug_info != nullptr) {
			LLVMSetCurrentDebugLocation2(p->builder, lb_debug_end_location_from_ast(p, is->body));
		}

		lb_emit_jump(p, done);

		if (is->else_stmt != nullptr) {
			lb_start_block(p, else_);

			lb_open_scope(p, scope_of_node(is->else_stmt));
			lb_build_stmt(p, is->else_stmt);
			lb_close_scope(p, lbDeferExit_Default, nullptr, is->else_stmt);
			if (p->debug_info != nullptr) {
				LLVMSetCurrentDebugLocation2(p->builder, lb_debug_end_location_from_ast(p, is->else_stmt));
			}

			lb_emit_jump(p, done);
		}
	}

	if (is->label != nullptr) {
		lb_pop_target_list(p);
	}

	lb_start_block(p, done);
}

gb_internal void lb_build_for_stmt(lbProcedure *p, Ast *node) {
	ast_node(fs, ForStmt, node);

	lb_open_scope(p, fs->scope); // Open Scope here
	if (p->debug_info != nullptr) {
		LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_ast(p, node));
	}
	lbBlock *body = lb_create_block(p, "for.body");
	lbBlock *done = lb_create_block(p, "for.done"); // NOTE(bill): Append later
	lbBlock *loop = body;
	if (fs->cond != nullptr) {
		loop = lb_create_block(p, "for.loop");
	}
	bool no_unroll = fs->unroll_args.count != 0; // #unroll(1)
	lbBlock *post = loop;
	if (fs->post != nullptr || no_unroll) {
		// With #unroll(1), the body's end and each `continue` share one jump back, which carries the loop's metadata
		post = lb_create_block(p, "for.post");
	}

	lb_push_target_list(p, fs->label, done, post, nullptr);

	if (fs->label != nullptr && p->debug_info != nullptr) {
		lbBlock *label = lb_create_block(p, "for.label");
		lb_emit_jump(p, label);
		lb_start_block(p, label);

		LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_ast(p, fs->label));
		lb_add_debug_label(p, fs->label, label);
	}
	if (fs->init != nullptr) {
		lbBlock *init = lb_create_block(p, "for.init");
		lb_emit_jump(p, init);
		lb_start_block(p, init);

		lb_build_stmt(p, fs->init);
	}

	lb_emit_jump(p, loop);
	lb_start_block(p, loop);

	if (loop != body) {
		// Right now the condition (all expressions) will not set it's debug location, so we will do it here
		if (p->debug_info != nullptr) {
			LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_ast(p, fs->cond));
		}
		lb_build_cond(p, fs->cond, body, done);
		lb_start_block(p, body);
	}

	lb_build_stmt(p, fs->body);

	lb_pop_target_list(p);

	if (p->debug_info != nullptr) {
		LLVMSetCurrentDebugLocation2(p->builder, lb_debug_end_location_from_ast(p, fs->body));
	}
	lb_emit_jump(p, post);

	if (post != loop) {
		lb_start_block(p, post);
		if (fs->post != nullptr) {
			lb_build_stmt(p, fs->post);
		}
		if (no_unroll) {
			lb_emit_loop_back_edge(p, loop, lbLoopHint_NoUnroll);
		} else {
			lb_emit_jump(p, loop);
		}
	}

	lb_start_block(p, done);
	lb_close_scope(p, lbDeferExit_Default, nullptr, node);
}

gb_internal void lb_build_assign_stmt_array(lbProcedure *p, TokenKind op, lbAddr const &lhs, lbValue const &value) {
	GB_ASSERT(op != Token_Eq);

	Type *lhs_type = lb_addr_type(lhs);
	Type *array_type = base_type(lhs_type);
	GB_ASSERT(is_type_array_like(array_type));
	i64 count = get_array_type_count(array_type);
	Type *elem_type = base_array_type(array_type);

	lbValue rhs = lb_emit_conv(p, value, lhs_type);

	bool inline_array_arith = lb_can_try_to_inline_array_arith(array_type);


	if (lhs.kind == lbAddr_Swizzle || lhs.kind == lbAddr_SwizzleLarge || lhs.kind == lbAddr_SwizzleSoa) {
		// NOTE(bill): `x.s op= y` behaves like `x.s = x.s op y`. Every element is loaded before
		// any store, and a component repeated in the swizzle keeps its last occurrence.
		GB_ASSERT(is_type_array(lhs_type));

		TEMPORARY_ALLOCATOR_GUARD();

		isize n = cast(isize)count;
		auto lhs_ptrs = slice_make<lbValue>(temporary_allocator(), n);
		auto x_loads  = slice_make<lbValue>(temporary_allocator(), n);
		auto y_loads  = slice_make<lbValue>(temporary_allocator(), n);
		auto ops      = slice_make<lbValue>(temporary_allocator(), n);

		switch (lhs.kind) {
		case lbAddr_Swizzle:
			GB_ASSERT(lhs.swizzle.count == n);
			for (isize i = 0; i < n; i++) {
				lhs_ptrs[i] = lb_emit_array_epi(p, lhs.addr, lhs.swizzle.indices[i]);
			}
			break;
		case lbAddr_SwizzleLarge:
			GB_ASSERT(lhs.swizzle_large.indices.count == n);
			for (isize i = 0; i < n; i++) {
				lhs_ptrs[i] = lb_emit_array_epi(p, lhs.addr, lhs.swizzle_large.indices[i]);
			}
			break;
		case lbAddr_SwizzleSoa:
			GB_ASSERT(lhs.swizzle_soa.indices.count == n);
			lb_emit_soa_index_bounds_check(p, lhs.addr, lhs.swizzle_soa.index, lhs.swizzle_soa.index_expr);
			for (isize i = 0; i < n; i++) {
				lhs_ptrs[i] = lb_soa_field_elem_ptr(p, lhs.addr, lhs.swizzle_soa.indices[i], lhs.swizzle_soa.index);
			}
			break;
		}

		for (isize i = 0; i < n; i++) {
			x_loads[i] = lb_emit_load(p, lhs_ptrs[i]);
		}
		for (isize i = 0; i < n; i++) {
			y_loads[i].value = LLVMBuildExtractValue(p->builder, rhs.value, cast(unsigned)i, "");
			y_loads[i].type = elem_type;
		}
		for (isize i = 0; i < n; i++) {
			ops[i] = lb_emit_arith(p, op, x_loads[i], y_loads[i], elem_type);
		}
		for (isize i = 0; i < n; i++) {
			lb_emit_store(p, lhs_ptrs[i], ops[i]);
		}
		return;
	}


	lbValue x = lb_addr_get_ptr(p, lhs);
	if (inline_array_arith) {
		unsigned n = cast(unsigned)count;

		auto lhs_ptrs = slice_make<lbValue>(temporary_allocator(), n);
		auto x_loads  = slice_make<lbValue>(temporary_allocator(), n);
		auto y_loads  = slice_make<lbValue>(temporary_allocator(), n);
		auto ops      = slice_make<lbValue>(temporary_allocator(), n);

		for (unsigned i = 0; i < n; i++) {
			lhs_ptrs[i] = lb_emit_array_epi(p, x, i);
		}
		for (unsigned i = 0; i < n; i++) {
			x_loads[i] = lb_emit_load(p, lhs_ptrs[i]);
		}
		for (unsigned i = 0; i < n; i++) {
			y_loads[i].value = LLVMBuildExtractValue(p->builder, rhs.value, i, "");
			y_loads[i].type = elem_type;
		}
		for (unsigned i = 0; i < n; i++) {
			ops[i] = lb_emit_arith(p, op, x_loads[i], y_loads[i], elem_type);
		}
		for (unsigned i = 0; i < n; i++) {
			lb_emit_store(p, lhs_ptrs[i], ops[i]);
		}
	} else {
		lbValue y = lb_address_from_load_or_generate_local(p, rhs);

		auto loop_data = lb_loop_start(p, cast(isize)count, t_i32);

		lbValue a_ptr = lb_emit_array_ep(p, x, loop_data.idx);
		lbValue b_ptr = lb_emit_array_ep(p, y, loop_data.idx);

		lbValue a = lb_emit_load(p, a_ptr);
		lbValue b = lb_emit_load(p, b_ptr);
		lbValue c = lb_emit_arith(p, op, a, b, elem_type);
		lb_emit_store(p, a_ptr, c);

		lb_loop_end(p, loop_data);
	}
}
gb_internal void lb_build_assign_stmt(lbProcedure *p, AstAssignStmt *as) {
	if (as->op.kind == Token_Eq) {
		if (LB_ENABLE_ADVANCED_RVO) {
			// @RVO for single assignments `x = call()`
			if (as->lhs.count == 1 && as->rhs.count == 1 && !is_blank_ident(as->lhs[0])) {
				Ast *rhs_expr = unparen_expr(as->rhs[0]);
				if (rhs_expr->kind == Ast_CallExpr) {
					lbAddr lval = lb_build_addr(p, as->lhs[0]);
					if (LLVMIsAAllocaInst(lval.addr.value) && lval.kind == lbAddr_Default) {
						if (lb_call_sret_eligible(p, rhs_expr, lb_addr_type(lval))) {
							lbValue dst = lval.addr;
							lb_build_call_expr(p, rhs_expr, &dst);
							return;
						}
					}
				}
			}
		}

		auto lvals = array_make<lbAddr>(permanent_allocator(), 0, as->lhs.count);

		for (Ast *lhs : as->lhs) {
			lbAddr lval = {};
			if (!is_blank_ident(lhs)) {
				lval = lb_build_addr(p, lhs);
			}
			array_add(&lvals, lval);
		}
		lb_build_assignment(p, lvals, as->rhs);
		return;
	}

	GB_ASSERT(as->lhs.count == 1);
	GB_ASSERT(as->rhs.count == 1);
	// NOTE(bill): Only 1 += 1 is allowed, no tuples
	// +=, -=, etc
	i32 op_ = cast(i32)as->op.kind;
	op_ += Token_Add - Token_AddEq; // Convert += to +
	TokenKind op = cast(TokenKind)op_;
	if (op == Token_CmpAnd || op == Token_CmpOr) {
		Type *type = as->lhs[0]->tav.type;
		lbValue new_value = lb_emit_logical_binary_expr(p, op, as->lhs[0], as->rhs[0], type);

		lbAddr lhs = lb_build_addr(p, as->lhs[0]);
		lb_addr_store(p, lhs, new_value);
	} else {
		lbAddr lhs = lb_build_addr(p, as->lhs[0]);
		lbValue value = lb_build_expr(p, as->rhs[0]);
		Type *lhs_type = lb_addr_type(lhs);

		// NOTE(bill): Allow for the weird edge case of:
		// array *= matrix
		if (op == Token_Mul && is_type_matrix(value.type) && is_type_array(lhs_type)) {
			lbValue old_value = lb_addr_load(p, lhs);
			Type *type = old_value.type;
			lbValue new_value = lb_emit_arith_matrix(p, op, old_value, value, type, false);
			lb_addr_store(p, lhs, new_value);
			return;
		}

		if (is_type_array(lhs_type)) {
			lb_build_assign_stmt_array(p, op, lhs, value);
			return;
		} else {
			lbValue old_value = lb_addr_load(p, lhs);
			Type *type = old_value.type;

			// NOTE: A typed shift amount is converted by `lb_emit_arith`, as it may be wider than `type`
			lbValue change = value;
			if (!(op == Token_Shl || op == Token_Shr) || lb_is_expr_untyped_const(as->rhs[0])) {
				change = lb_emit_conv(p, value, type);
			}
			lbValue new_value = lb_emit_arith(p, op, old_value, change, type);
			lb_addr_store(p, lhs, new_value);
		}
	}
}


gb_internal void lb_build_stmt(lbProcedure *p, Ast *node) {
	Ast *prev_stmt = p->curr_stmt;
	defer (p->curr_stmt = prev_stmt);
	p->curr_stmt = node;

	if (p->curr_block != nullptr) {
		LLVMValueRef last_instr = LLVMGetLastInstruction(p->curr_block->block);
		if (lb_is_instr_terminating(last_instr)) {
			return;
		}
	}

	if (p->debug_info != nullptr) {
		LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_ast(p, node));
	}

	u16 prev_state_flags = p->state_flags;
	defer (p->state_flags = prev_state_flags);

	if (node->state_flags != 0) {
		u16 in = node->state_flags;
		u16 out = p->state_flags;

		if (in & StateFlag_bounds_check) {
			out |= StateFlag_bounds_check;
			out &= ~StateFlag_no_bounds_check;
		} else if (in & StateFlag_no_bounds_check) {
			out |= StateFlag_no_bounds_check;
			out &= ~StateFlag_bounds_check;
		}
		if (in & StateFlag_no_type_assert) {
			out |= StateFlag_no_type_assert;
			out &= ~StateFlag_type_assert;
		} else if (in & StateFlag_type_assert) {
			out |= StateFlag_type_assert;
			out &= ~StateFlag_no_type_assert;
		}

		p->state_flags = out;
	}

	switch (node->kind) {
	case_ast_node(bs, EmptyStmt, node);
	case_end;

	case_ast_node(us, UsingStmt, node);
	case_end;

	case_ast_node(ws, WhenStmt, node);
		lb_build_when_stmt(p, ws);
	case_end;


	case_ast_node(bs, BlockStmt, node);
		lbBlock *body = nullptr;
		lbBlock *done = nullptr;
		if (bs->label != nullptr) {
			if (p->debug_info != nullptr) {
				lbBlock *label = lb_create_block(p, "block.label");
				lb_emit_jump(p, label);
				lb_start_block(p, label);

				LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_ast(p, bs->label));
				lb_add_debug_label(p, bs->label, label);
			}
			body = lb_create_block(p, "block.body");
			done = lb_create_block(p, "block.done");
			lb_emit_jump(p, body);
			lb_start_block(p, body);
			lbTargetList *tl = lb_push_target_list(p, bs->label, done, nullptr, nullptr);
			tl->is_block = true;
		}

		lb_open_scope(p, bs->scope, true);
		lb_build_stmt_list(p, bs->stmts);
		lb_close_scope(p, lbDeferExit_Default, nullptr, node);

		if (done != nullptr) {
			lb_emit_jump(p, done);
			lb_start_block(p, done);
		}

		if (bs->label != nullptr) {
			lb_pop_target_list(p);
		}
	case_end;

	case_ast_node(vd, ValueDecl, node);
		if (!vd->is_mutable) {
			return;
		}

		bool is_static = false;
		if (vd->names.count > 0) {
			for (Ast *name : vd->names) {
				if (!is_blank_ident(name)) {
					GB_ASSERT(name->kind == Ast_Ident);
					Entity *e = entity_of_node(name);
					TokenPos pos = ast_token(name).pos;
					GB_ASSERT_MSG(e != nullptr, "\n%s missing entity for %.*s", token_pos_to_string(pos), LIT(name->Ident.token.string));
					if (e->flags & EntityFlag_Static) {
						// NOTE(bill): If one of the entities is static, they all are
						is_static = true;
						break;
					}
				}
			}
		}

		if (is_static) {
			lb_build_static_variables(p, vd);
			return;
		}

		TEMPORARY_ALLOCATOR_GUARD();

		auto const &values = vd->values;
		if (values.count == 0) {
			auto lvals = slice_make<lbAddr>(temporary_allocator(), vd->names.count);
			for_array(i, vd->names) {
				Ast *name = vd->names[i];
				if (!is_blank_ident(name)) {
					Entity *e = entity_of_node(name);
					// bool zero_init = true; // Always do it
					bool zero_init = values.count == 0;
					lvals[i] = lb_add_local(p, e->type, e, zero_init);
				}
			}
		} else {
			if (LB_ENABLE_DECLARATION_RVO && values.count == 1 && lb_build_declaration_rvo(p, vd)) {
				break;
			}

			auto lvals_preused = slice_make<bool>(temporary_allocator(), vd->names.count);
			auto lvals = slice_make<lbAddr>(temporary_allocator(), vd->names.count);
			auto inits = array_make<lbValue>(temporary_allocator(), 0, lvals.count);

			isize lval_index = 0;
			for (Ast *rhs : values) {
				rhs = unparen_expr(rhs);
				lbValue init = lb_build_expr(p, rhs);

				if (rhs->kind == Ast_CompoundLit) {
					// NOTE(bill, 2023-02-17): lb_const_value might produce a stack local variable for the
					// compound literal, so reusing that variable should minimize the stack wastage
					lbAddr *comp_lit_addr = map_get(&p->module->exact_value_compound_literal_addr_map, rhs);
					// Only when the variable IS the literal. `x: U = []int{0}` declares a union and
					// the literal is one of its variants, so reusing that storage would bind the
					// variable to a bare `[]int` and never build the union at all
					if (comp_lit_addr && are_types_identical(lb_addr_type(*comp_lit_addr), type_of_expr(vd->names[lval_index]))) {
						Entity *e = entity_of_node(vd->names[lval_index]);
						// NOTE(bill): the literal's storage only has the type's alignment and not @(align=N)'s
						if (e != nullptr && e->Variable.custom_align == 0) {
							lbValue val = comp_lit_addr->addr;
							lb_add_entity(p->module, e, val);
							lb_add_debug_local_variable(p, val.value, e->type, e->token);
							lvals_preused[lval_index] = true;
							lvals[lval_index] = *comp_lit_addr;
						}
					}
				}

				lval_index += lb_append_tuple_values(p, &inits, init);
			}
			GB_ASSERT(lval_index == lvals.count);


			for_array(i, vd->names) {
				Ast *name = vd->names[i];
				if (!is_blank_ident(name) && !lvals_preused[i]) {
					Entity *e = entity_of_node(name);
					bool zero_init = values.count == 0;
					bool force_no_init = lb_emit_store_writes_every_byte(p, e->type, inits[i]);
					lvals[i] = lb_add_local(p, e->type, e, zero_init, force_no_init);
				}
			}

			GB_ASSERT(lvals.count == inits.count);
			for_array(i, inits) {
				lbAddr lval = lvals[i];
				lbValue init = inits[i];
				lb_addr_store(p, lval, init);
			}
		}
	case_end;

	case_ast_node(as, AssignStmt, node);
		lb_build_assign_stmt(p, as);
	case_end;

	case_ast_node(es, ExprStmt, node);
		lb_build_expr(p, es->expr);
	case_end;

	case_ast_node(ds, DeferStmt, node);
		lb_add_defer_node(p, p->scope_index, ds->stmt);
	case_end;

	case_ast_node(rs, ReturnStmt, node);
		lb_build_return_stmt(p, rs->results, ast_token(node).pos);
	case_end;

	case_ast_node(is, IfStmt, node);
		lb_build_if_stmt(p, node);
	case_end;

	case_ast_node(fs, ForStmt, node);
		lb_build_for_stmt(p, node);
	case_end;

	case_ast_node(rs, RangeStmt, node);
		if (rs->unroll_token.kind != Token_Invalid) {
			lb_build_unroll_range_stmt(p, rs, rs->scope);
		} else {
			lb_build_range_stmt(p, rs, rs->scope);
		}
	case_end;

	case_ast_node(ss, SwitchStmt, node);
		lb_build_switch_stmt(p, ss, ss->scope);
	case_end;

	case_ast_node(ss, TypeSwitchStmt, node);
		lb_build_type_switch_stmt(p, ss);
	case_end;

	case_ast_node(bs, BranchStmt, node);
		lbBlock *block = nullptr;

		if (bs->label != nullptr) {
			lbBranchBlocks bb = lb_lookup_branch_blocks(p, bs->label);
			switch (bs->token.kind) {
			case Token_break:    block = bb.break_;    break;
			case Token_continue: block = bb.continue_; break;
			case Token_fallthrough:
				GB_PANIC("fallthrough cannot have a label");
				break;
			}
		} else {
			for (lbTargetList *t = p->target_list; t != nullptr && block == nullptr; t = t->prev) {
				if (t->is_block) {
					continue;
				}

				switch (bs->token.kind) {
				case Token_break:       block = t->break_;       break;
				case Token_continue:    block = t->continue_;    break;
				case Token_fallthrough: block = t->fallthrough_; break;
				}
			}
		}
		if (block != nullptr) {
			lb_emit_defer_stmts(p, lbDeferExit_Branch, block, node);
		}
		lb_emit_jump(p, block);
		lb_start_block(p, lb_create_block(p, "unreachable"));
	case_end;
	}
}




gb_internal void lb_build_defer_stmt(lbProcedure *p, lbDefer const &d) {
	if (p->curr_block == nullptr) {
		return;
	}
	// NOTE(bill): The prev block may defer injection before it's terminator
	LLVMValueRef last_instr = LLVMGetLastInstruction(p->curr_block->block);
	if (last_instr != nullptr && LLVMIsAReturnInst(last_instr)) {
		// NOTE(bill): ReturnStmt defer stuff will be handled previously
		return;
	}

	isize prev_context_stack_count = p->context_stack.count;
	GB_ASSERT(prev_context_stack_count <= p->context_stack.capacity);
	defer (p->context_stack.count = prev_context_stack_count);
	p->context_stack.count = d.context_stack_count;

	lbBlock *b = lb_create_block(p, "defer");
	if (last_instr == nullptr || !LLVMIsATerminatorInst(last_instr)) {
		lb_emit_jump(p, b);
	}

	lb_start_block(p, b);
	if (d.kind == lbDefer_Node) {
		lb_build_stmt(p, d.stmt);
	} else if (d.kind == lbDefer_Proc) {
		if (p->debug_info != nullptr && d.pos.line > 0) {
			LLVMSetCurrentDebugLocation2(p->builder, lb_debug_location_from_token_pos(p, d.pos));
		}
		lb_emit_call(p, d.proc.deferred, d.proc.result_as_args);
	}
}

gb_internal void lb_emit_defer_stmts(lbProcedure *p, lbDeferExitKind kind, lbBlock *block, TokenPos pos) {
	TokenPos prev_token_pos = p->branch_location_pos;
	if (p->uses_branch_location) {
		p->branch_location_pos = pos;
	}
	defer (p->branch_location_pos = prev_token_pos);

	// NOTE: a `musttail` call must be directly followed by the `ret`, so with no deferred
	// statements to run after it, the asan unpoisoning and lifetime ends go before the call
	LLVMValueRef must_tail_call = nullptr;
#if LLVM_VERSION_MAJOR > 17
	if (p->defer_stmts.count == 0 && p->curr_block != nullptr) {
		LLVMValueRef last = LLVMGetLastInstruction(p->curr_block->block);
		if (last != nullptr && LLVMIsACallInst(last) && LLVMGetTailCallKind(last) == LLVMTailCallKindMustTail) {
			must_tail_call = last;
			LLVMPositionBuilderBefore(p->builder, must_tail_call);
		}
	}
#endif

#if LLVM_VERSION_MAJOR < 21
	// TODO(lucas): In LLVM 21 use the 'use-after-scope' asan option which does this for us.
	if (kind == lbDeferExit_Return) {
		for_array(i, p->asan_stack_locals) {
			lbValue local = p->asan_stack_locals[i];

			auto args = array_make<lbValue>(temporary_allocator(), 2);
			args[0] = lb_emit_conv(p, local, t_rawptr);
			args[1] = lb_const_int(p->module, t_int, type_size_of(local.type->Pointer.elem));
			lb_emit_runtime_call(p, "__asan_unpoison_memory_region", args);
		}
	}
#endif

	isize count = p->defer_stmts.count;
	isize i = count;
	while (i --> 0) {
		lbDefer const &d = p->defer_stmts[i];

		if (kind == lbDeferExit_Default) {
			if (p->scope_index == d.scope_index &&
			    d.scope_index > 0) {
				lb_build_defer_stmt(p, d);
				array_pop(&p->defer_stmts);
				continue;
			} else {
				break;
			}
		} else if (kind == lbDeferExit_Return) {
			lb_build_defer_stmt(p, d);
		} else if (kind == lbDeferExit_Branch) {
			GB_ASSERT(block != nullptr);
			isize lower_limit = block->scope_index;
			if (lower_limit < d.scope_index) {
				lb_build_defer_stmt(p, d);
			}
		}
	}

	// end lifetimes after the defer bodies, a defer may reference the locals
	lb_emit_lifetime_ends(p, kind, block);

	if (must_tail_call != nullptr) {
		LLVMPositionBuilderAtEnd(p->builder, p->curr_block->block);
	}
}

gb_internal void lb_emit_defer_stmts(lbProcedure *p, lbDeferExitKind kind, lbBlock *block, Ast *node) {
	TokenPos pos = {};
	if (node) {
		if (node->kind == Ast_BlockStmt) {
			pos = ast_end_token(node).pos;
		} else if (node->kind == Ast_CaseClause) {
			pos = ast_end_token(node).pos;
		} else {
			pos = ast_token(node).pos;
		}
	}
	return lb_emit_defer_stmts(p, kind, block, pos);
}


gb_internal void lb_add_defer_node(lbProcedure *p, isize scope_index, Ast *stmt) {
	Type *pt = base_type(p->type);
	GB_ASSERT(pt->kind == Type_Proc);
	if (pt->Proc.calling_convention == ProcCC_Odin) {
		GB_ASSERT(p->context_stack.count != 0);
	}

	lbDefer *d = array_add_and_get(&p->defer_stmts);
	d->kind = lbDefer_Node;
	d->scope_index = scope_index;
	d->context_stack_count = p->context_stack.count;
	d->block = p->curr_block;
	d->pos   = ast_token(stmt).pos;
	d->stmt  = stmt;
}

gb_internal void lb_add_defer_proc(lbProcedure *p, isize scope_index, lbValue deferred, Array<lbValue> const &result_as_args, TokenPos pos) {
	Type *pt = base_type(p->type);
	GB_ASSERT(pt->kind == Type_Proc);
	if (pt->Proc.calling_convention == ProcCC_Odin) {
		GB_ASSERT(p->context_stack.count != 0);
	}

	lbDefer *d = array_add_and_get(&p->defer_stmts);
	d->kind = lbDefer_Proc;
	d->scope_index = p->scope_index;
	d->block = p->curr_block;
	d->pos   = pos;
	d->context_stack_count = p->context_stack.count;
	d->proc.deferred = deferred;
	d->proc.result_as_args = result_as_args;
}
