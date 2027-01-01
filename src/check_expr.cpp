enum CallArgumentError {
	CallArgumentError_None,
	CallArgumentError_NoneProcedureType,
	CallArgumentError_WrongTypes,
	CallArgumentError_NonVariadicExpand,
	CallArgumentError_VariadicTuple,
	CallArgumentError_MultipleVariadicExpand,
	CallArgumentError_AmbiguousPolymorphicVariadic,
	CallArgumentError_ArgumentCount,
	CallArgumentError_TooFewArguments,
	CallArgumentError_TooManyArguments,
	CallArgumentError_InvalidFieldValue,
	CallArgumentError_ParameterNotFound,
	CallArgumentError_ParameterMissing,
	CallArgumentError_DuplicateParameter,
	CallArgumentError_NoneConstantParameter,
	CallArgumentError_OutOfOrderParameters,

	CallArgumentError_MAX,
};
gb_global char const *CallArgumentError_strings[CallArgumentError_MAX] = {
	"None",
	"NoneProcedureType",
	"WrongTypes",
	"NonVariadicExpand",
	"VariadicTuple",
	"MultipleVariadicExpand",
	"AmbiguousPolymorphicVariadic",
	"ArgumentCount",
	"TooFewArguments",
	"TooManyArguments",
	"InvalidFieldValue",
	"ParameterNotFound",
	"ParameterMissing",
	"DuplicateParameter",
	"NoneConstantParameter",
	"OutOfOrderParameters",
};


enum struct CallArgumentErrorMode {
	NoErrors,
	ShowErrors,
};

struct CallArgumentData {
	Entity *gen_entity;
	i64     score;
	Type *  result_type;
	bool    bound_by_later_arg;
};

struct PolyProcData {
	Entity *  gen_entity;
	ProcInfo *proc_info;
	bool      bound_by_later_arg;
};

struct ValidIndexAndScore {
	isize index;
	i64   score;
	bool  bound_by_later_arg;
};

gb_internal int valid_index_and_score_cmp(void const *a, void const *b) {
	i64 si = (cast(ValidIndexAndScore const *)a)->score;
	i64 sj = (cast(ValidIndexAndScore const *)b)->score;
	return sj < si ? -1 : sj > si;
}



gb_internal void     check_expr                     (CheckerContext *c, Operand *operand, Ast *expression);
gb_internal void     check_multi_expr               (CheckerContext *c, Operand *operand, Ast *expression);
gb_internal void     check_multi_expr_or_type       (CheckerContext *c, Operand *operand, Ast *expression);
gb_internal void     check_multi_expr_with_type_hint(CheckerContext *c, Operand *o, Ast *e, Type *type_hint);
gb_internal void     check_expr_or_type             (CheckerContext *c, Operand *operand, Ast *expression, Type *type_hint);
gb_internal ExprKind check_expr_base                (CheckerContext *c, Operand *operand, Ast *expression, Type *type_hint);
gb_internal void     check_expr_with_type_hint      (CheckerContext *c, Operand *o, Ast *e, Type *t);
gb_internal Type *   check_type                     (CheckerContext *c, Ast *expression);
gb_internal Type *   check_type_expr                (CheckerContext *c, Ast *expression, Type *named_type);
gb_internal Type *   make_optional_ok_type          (Type *value, bool typed=true);
gb_internal Entity * check_selector                 (CheckerContext *c, Operand *operand, Ast *node, Type *type_hint);
gb_internal Entity * check_ident                    (CheckerContext *c, Operand *o, Ast *n, Type *named_type, Type *type_hint, bool allow_import_name);
gb_internal void     check_not_tuple                (CheckerContext *c, Operand *operand);
gb_internal void     convert_to_typed               (CheckerContext *c, Operand *operand, Type *target_type, bool no_final_update=false);
gb_internal gbString expr_to_string                 (Ast *expression);
gb_internal gbString expr_to_string                 (Ast *expression, gbAllocator allocator);
gb_internal gbString expr_to_string_exact           (Ast *expression);
gb_internal gbString expr_to_string_exact           (Ast *expression, gbAllocator allocator);
gb_internal void     update_untyped_expr_type       (CheckerContext *c, Ast *e, Type *type, bool final);
gb_internal bool     check_is_terminating           (Ast *node, String const &label);
gb_internal bool     check_has_break                (Ast *stmt, String const &label, bool implicit);
gb_internal void     check_stmt                     (CheckerContext *c, Ast *node, u32 flags);
gb_internal void     check_stmt_list                (CheckerContext *c, Slice<Ast *> const &stmts, u32 flags);
gb_internal void     check_init_constant            (CheckerContext *c, Entity *e, Operand *operand);
gb_internal bool     check_representable_as_constant(CheckerContext *c, ExactValue in_value, Type *type, ExactValue *out_value);
gb_internal bool     check_procedure_type           (CheckerContext *c, Type *type, Ast *proc_type_node, Array<Operand> const *operands = nullptr);
gb_internal void     check_struct_type              (CheckerContext *c, Type *struct_type, Ast *node, Array<Operand> *poly_operands,
                                                     Type *named_type = nullptr, Type *original_type_for_poly = nullptr,
                                                     GenTypesData *poly_gen_types_to_unlock = nullptr);
gb_internal void     check_union_type               (CheckerContext *c, Type *union_type, Ast *node, Array<Operand> *poly_operands,
                                                     Type *named_type = nullptr, Type *original_type_for_poly = nullptr,
                                                     GenTypesData *poly_gen_types_to_unlock = nullptr);

gb_internal Type *   check_init_variable            (CheckerContext *c, Entity *e, Operand *operand, String context_name);


gb_internal void check_assignment_error_suggestion(CheckerContext *c, Operand *o, Type *type, i64 max_bit_size=0);
gb_internal char const *zero_value_suggestion(Operand *o, Type *type);
gb_internal bool check_is_expressible(CheckerContext *ctx, Operand *o, Type *type);
gb_internal void add_map_key_type_dependencies(CheckerContext *ctx, Type *key);

gb_internal Type *make_soa_struct_fixed(CheckerContext *ctx, Ast *array_typ_expr, Ast *elem_expr, Type *elem, i64 count, Type *generic_type);
gb_internal Type *make_soa_struct_slice(CheckerContext *ctx, Ast *array_typ_expr, Ast *elem_expr, Type *elem);
gb_internal Type *make_soa_struct_dynamic_array(CheckerContext *ctx, Ast *array_typ_expr, Ast *elem_expr, Type *elem);
gb_internal Type *make_soa_struct_fixed_capacity_dynamic_array(CheckerContext *ctx, Ast *array_typ_expr, Ast *elem_expr, Type *elem, i64 capacity, Type *generic_type);
gb_internal isize add_soa_columns(CheckerContext *ctx, Type *soa, Scope *scope, isize extra_field_count);

gb_internal bool check_builtin_procedure(CheckerContext *c, Operand *operand, Ast *call, i32 id, Type *type_hint);

gb_internal void check_promote_optional_ok(CheckerContext *c, Operand *x, Type **val_type_, Type **ok_type_, bool change_operand=true);

gb_internal void check_or_else_right_type(CheckerContext *c, Ast *expr, String const &name, Type *right_type);
gb_internal void check_or_else_split_types(CheckerContext *c, Operand *x, String const &name, Type **left_type_, Type **right_type_);
gb_internal void check_or_else_expr_no_value_error(CheckerContext *c, String const &name, Operand const &x, Type *type_hint);
gb_internal void check_or_return_split_types(CheckerContext *c, Operand *x, String const &name, Type **left_type_, Type **right_type_);

gb_internal bool is_diverging_expr(Ast *expr);

gb_internal isize get_procedure_param_count_excluding_defaults(Type *pt, isize *param_count_);

gb_internal bool is_expr_inferred_fixed_array(Ast *type_expr);

gb_internal Entity *find_polymorphic_record_entity(GenTypesData *found_gen_types, isize param_count, Array<Operand> const &ordered_operands);
gb_internal Array<Operand> poly_operands_with_definite_types(CheckerContext *c, TypeProc *pt, Array<Operand> const &operands);

gb_internal bool complete_soa_type(Checker *checker, Type *t, bool wait_to_finish);

gb_internal bool check_is_castable_to(CheckerContext *c, Operand *operand, Type *y);

gb_internal bool is_exact_value_zero(ExactValue const &v);

gb_internal Type *constant_aggregate_elem_type(Type *type, i64 *count, i64 *index_offset);
gb_internal bool are_constant_values_equal(ExactValue x, ExactValue y, Type *type);

gb_internal IntegerDivisionByZeroKind check_for_integer_division_by_zero(CheckerContext *c, Ast *node);

enum LoadDirectiveResult {
	LoadDirective_Success  = 0,
	LoadDirective_Error    = 1,
	LoadDirective_NotFound = 2,
};

gb_internal bool is_load_directive_call(Ast *call) {
	call = unparen_expr(call);
	if (call->kind != Ast_CallExpr) {
		return false;
	}
	ast_node(ce, CallExpr, call);
	if (ce->proc->kind != Ast_BasicDirective) {
		return false;
	}
	ast_node(bd, BasicDirective, ce->proc);
	String name = bd->name.string;
	return name == "load";
}
gb_internal LoadDirectiveResult check_load_directive(CheckerContext *c, Operand *operand, Ast *call, Type *type_hint, bool err_on_not_found);
gb_internal bool is_valid_type_for_load(Type *type);

gb_internal void check_did_you_mean_print(DidYouMeanAnswers *d, char const *prefix = "") {
	int limit = build_context.did_you_mean_limit;
	auto results = did_you_mean_results(d);
	int count = 0;
	if (results.count != 0) {
		error_line("\tSuggestion: Did you mean?\n");
		for (auto const &result : results) {
			String const &target = result.target;
			error_line("\t\t%s%.*s\n", prefix, LIT(target));
			// error_line("\t\t%.*s %td\n", LIT(target), results[i].distance);
			if (limit > 0 && ++count == limit) {
				error_line("\t\t... and %td more ...", results.count - limit);
				break;
			}
		}
	}
}

gb_internal void populate_check_did_you_mean_objc_entity(StringSet *set, Entity *e, bool is_type) {
	if (e->kind != Entity_TypeName) {
		return;
	}
	TypeNameObjCMetadata *objc_metadata = entity_objc_metadata(e);
	if (objc_metadata == nullptr) {
		return;
	}
	Type *t = base_type(e->type);
	GB_ASSERT(t->kind == Type_Struct);

	if (is_type) {
		for (auto const &entry : objc_metadata->type_entries) {
			string_set_add(set, entry.interned.string());
		}
	} else {
		for (auto const &entry : objc_metadata->value_entries) {
			string_set_add(set, entry.interned.string());
		}
	}

	for (Entity *f : t->Struct.fields) {
		if (f->flags & EntityFlag_Using && f->type != nullptr) {
			if (f->type->kind == Type_Named && f->type->Named.type_name) {
				populate_check_did_you_mean_objc_entity(set, f->type->Named.type_name, is_type);
			}
		}
	}
}


gb_internal void check_did_you_mean_objc_entity(String const &name, Entity *e, bool is_type, char const *prefix = "") {
	if (build_context.terse_errors) { return; }

	ERROR_BLOCK();
	GB_ASSERT(e->kind == Entity_TypeName);
	auto *objc_metadata = entity_objc_metadata(e);
	GB_ASSERT(objc_metadata != nullptr);
	MUTEX_GUARD(objc_metadata->mutex);

	StringSet set = {};
	defer (string_set_destroy(&set));
	populate_check_did_you_mean_objc_entity(&set, e, is_type);


	DidYouMeanAnswers d = did_you_mean_make(heap_allocator(), set.entries.count, name);
	defer (did_you_mean_destroy(&d));
	for (String const &target : set) {
		did_you_mean_append(&d, target);
	}
	check_did_you_mean_print(&d, prefix);
}

gb_internal void check_did_you_mean_type(String const &name, Array<Entity *> const &fields, char const *prefix = "") {
	if (build_context.terse_errors) { return; }

	ERROR_BLOCK();

	DidYouMeanAnswers d = did_you_mean_make(heap_allocator(), fields.count, name);
	defer (did_you_mean_destroy(&d));

	for (Entity *e : fields) {
		did_you_mean_append(&d, e->token.string);
	}
	check_did_you_mean_print(&d, prefix);
}


gb_internal void check_did_you_mean_type(String const &name, Slice<Entity *> const &fields, char const *prefix = "") {
	if (build_context.terse_errors) { return; }

	ERROR_BLOCK();

	DidYouMeanAnswers d = did_you_mean_make(heap_allocator(), fields.count, name);
	defer (did_you_mean_destroy(&d));

	for (Entity *e : fields) {
		did_you_mean_append(&d, e->token.string);
	}
	check_did_you_mean_print(&d, prefix);
}

gb_internal void check_did_you_mean_scope(String const &name, Scope *scope, char const *prefix = "") {
	if (build_context.terse_errors) { return; }

	ERROR_BLOCK();

	DidYouMeanAnswers d = did_you_mean_make(heap_allocator(), scope->elements.count, name);
	defer (did_you_mean_destroy(&d));

	rw_mutex_shared_lock(&scope->mutex);
	for (auto const &entry : scope->elements) {
		Entity *e = entry.value;
		did_you_mean_append(&d, e->token.string);
	}
	rw_mutex_shared_unlock(&scope->mutex);
	check_did_you_mean_print(&d, prefix);
}

gb_internal Entity *entity_from_expr(Ast *expr) {
	expr = unparen_expr(expr);
	if (expr == nullptr) {
		return nullptr;
	}
	switch (expr->kind) {
	case Ast_Ident:
		return expr->Ident.entity;
	case Ast_SelectorExpr:
		return entity_from_expr(expr->SelectorExpr.selector);
	}
	return nullptr;
}

gb_internal void error_operand_not_expression(Operand *o) {
	if (o->mode == Addressing_Type) {
		gbString err = expr_to_string(o->expr);
		error(o->expr, "'%s' is not an expression but a type", err);
		gb_string_free(err);
		o->mode = Addressing_Invalid;
	}
}

gb_internal void error_operand_no_value(Operand *o) {
	if (o->mode == Addressing_NoValue) {
		Ast *x = unparen_expr(o->expr);

		if (x != nullptr && x->kind == Ast_CallExpr) {
			Ast *p = unparen_expr(x->CallExpr.proc);
			if (p->kind == Ast_BasicDirective) {
				String tag = p->BasicDirective.name.string;
				if (tag == "panic" ||
				    tag == "assert") {
					return;
				}
			}
		}

		gbString err = expr_to_string(o->expr);
		if (x != nullptr && x->kind == Ast_CallExpr) {
			error(o->expr, "'%s' call does not return a value and cannot be used as a value", err);
		} else {
			error(o->expr, "'%s' used as a value", err);
		}
		gb_string_free(err);
		o->mode = Addressing_Invalid;
	}
}

gb_internal void add_map_get_dependencies(CheckerContext *c) {
	if (build_context.bedrock) {
		return;
	}
	add_package_dependency(c, "runtime", "map_seed_from_map_data");
	if (build_context.dynamic_map_calls) {
		add_package_dependency(c, "runtime", "__dynamic_map_get");
	} else {
		add_package_dependency(c, "runtime", "map_desired_position");
		add_package_dependency(c, "runtime", "map_probe_distance");
	}
}

gb_internal void add_map_set_dependencies(CheckerContext *c) {
	if (build_context.bedrock) {
		return;
	}
	init_core_source_code_location(c->checker);

	if (t_map_set_proc == nullptr) {
		Type *map_set_args[5] = {/*map*/t_rawptr, /*hash*/t_uintptr, /*key*/t_rawptr, /*value*/t_rawptr, /*#caller_location*/t_source_code_location};
		t_map_set_proc = alloc_type_proc_from_types(map_set_args, gb_count_of(map_set_args), t_rawptr, false, ProcCC_Odin);
	}

	add_package_dependency(c, "runtime", "map_seed_from_map_data");
	if (build_context.dynamic_map_calls) {
		add_package_dependency(c, "runtime", "__dynamic_map_set");
	} else {
		add_package_dependency(c, "runtime", "__dynamic_map_check_grow");
		add_package_dependency(c, "runtime", "map_insert_hash_dynamic");
	}
}

gb_internal void add_map_reserve_dependencies(CheckerContext *c) {
	if (build_context.bedrock) {
		return;
	}
	init_core_source_code_location(c->checker);
	add_package_dependency(c, "runtime", "__dynamic_map_reserve");
}



gb_internal void check_scope_decls(CheckerContext *c, Slice<Ast *> const &nodes, isize reserve_size) {
	Scope *s = c->scope;

	check_collect_entities(c, nodes);

	auto entities = array_make<Entity *>(heap_allocator(), 0, s->elements.count);
	defer (array_free(&entities));

	// NOTE: the declarations are copied out of `s->elements` and sorted by source position before any is checked,
	// so they are checked in the order they were written, and checking one cannot invalidate the iteration when it
	// inserts into this very scope (a procedure alias goes through `override_entity_in_scope`).
	for (auto const &entry : s->elements) {
		Entity *e = entry.value;
		switch (e->kind) {
		case Entity_Constant:
		case Entity_TypeName:
		case Entity_Procedure:
		case Entity_AsmTemplate:
			array_add(&entities, e);
			break;
		}
	}
	array_sort(entities, entity_variable_pos_cmp);

	for (Entity *e : entities) {
		DeclInfo *d = decl_info_of_entity(e);
		if (d != nullptr) {
			check_entity_decl(c, e, d, nullptr);
		}
	}
}

gb_internal bool poly_specialization_shape_mismatch(Type *s, Type *o, isize depth) {
	if (s == nullptr || o == nullptr || depth > 8) {
		return false;
	}
	if (s->kind == Type_Generic) {
		if (s->Generic.specialized == nullptr) {
			return false;
		}
		s = s->Generic.specialized;
	}
	Type *bs = base_type(s);
	Type *bo = base_type(o);
	if (bs == nullptr || bo == nullptr || bs->kind == Type_Generic || bo->kind == Type_Generic) {
		return false;
	}
	if (bs->kind == Type_Array && bo->kind == Type_EnumeratedArray) {
		// `[$N]$E` can bind to an enumerated array; leave it to subst_unify
		return false;
	}
	if (bs->kind != bo->kind) {
		return true;
	}
	switch (bs->kind) {
	case Type_Pointer:                    return poly_specialization_shape_mismatch(bs->Pointer.elem,                   bo->Pointer.elem,                   depth+1);
	case Type_MultiPointer:               return poly_specialization_shape_mismatch(bs->MultiPointer.elem,              bo->MultiPointer.elem,              depth+1);
	case Type_Slice:                      return poly_specialization_shape_mismatch(bs->Slice.elem,                     bo->Slice.elem,                     depth+1);
	case Type_DynamicArray:               return poly_specialization_shape_mismatch(bs->DynamicArray.elem,              bo->DynamicArray.elem,              depth+1);
	case Type_Array:                      return poly_specialization_shape_mismatch(bs->Array.elem,                     bo->Array.elem,                     depth+1);
	case Type_FixedCapacityDynamicArray:  return poly_specialization_shape_mismatch(bs->FixedCapacityDynamicArray.elem, bo->FixedCapacityDynamicArray.elem, depth+1);
	case Type_Map:
		return poly_specialization_shape_mismatch(bs->Map.key,   bo->Map.key,   depth+1) ||
		       poly_specialization_shape_mismatch(bs->Map.value, bo->Map.value, depth+1);
	case Type_Struct:
		return bs->Struct.soa_kind != bo->Struct.soa_kind;
	}
	return false;
}

gb_internal bool poly_candidate_cannot_match(TypeProc *pt, Array<Operand> const &operands) {
	if (pt->params == nullptr) {
		return false;
	}
	auto const &params = pt->params->Tuple.variables;
	for (isize i = 0; i < params.count && i < operands.count; i++) {
		if (pt->variadic && i == pt->variadic_index) {
			continue;
		}
		Entity *param = params[i];
		Operand const &o = operands[i];
		if (param == nullptr || o.type == nullptr || o.deferred_untyped_arg || is_type_untyped(o.type)) {
			continue;
		}

		Type *t = param->type;
		Type *ot = o.type;
		if (param->kind == Entity_TypeName) {
			if (o.mode != Addressing_Type) {
				continue;
			}
		} else if (param->kind == Entity_Variable) {
			if (o.mode != Addressing_Value && o.mode != Addressing_Variable && o.mode != Addressing_Constant) {
				continue;
			}
			if (t != nullptr && t->kind == Type_Pointer) {
				Type *bot = base_type(ot);
				if (bot == nullptr || bot->kind != Type_Pointer) {
					continue;
				}
				t  = t->Pointer.elem;
				ot = bot->Pointer.elem;
			}
		} else {
			continue;
		}
		if (t != nullptr && t->kind == Type_Generic && t->Generic.specialized != nullptr &&
		    poly_specialization_shape_mismatch(t, ot, 0)) {
			return true;
		}
	}
	return false;
}

gb_internal u64 type_identity_hash(Type *t, isize depth) {
	if (t == nullptr) {
		return 0;
	}
	if (t->kind == Type_Named && t->Named.type_name != nullptr && t->Named.type_name->TypeName.is_type_alias) {
		return type_identity_hash(t->Named.base, depth);
	}
	u64 h = (cast(u64)t->kind + 1) * 0x9e3779b97f4a7c15ull;
	auto mix = [&](u64 x) {
		h ^= x + 0x9e3779b97f4a7c15ull + (h << 6) + (h >> 2);
	};
	if (depth > 8) {
		return h;
	}
	switch (t->kind) {
	case Type_Named: mix(cast(u64)cast(uintptr)t->Named.type_name); break;
	case Type_Basic: mix(cast(u64)t->Basic.kind);                   break;

	case Type_Pointer:                   mix(type_identity_hash(t->Pointer.elem,                   depth+1)); break;
	case Type_MultiPointer:              mix(type_identity_hash(t->MultiPointer.elem,              depth+1)); break;
	case Type_SoaPointer:                mix(type_identity_hash(t->SoaPointer.elem,                depth+1)); break;
	case Type_Slice:                     mix(type_identity_hash(t->Slice.elem,                     depth+1)); break;
	case Type_DynamicArray:              mix(type_identity_hash(t->DynamicArray.elem,              depth+1)); break;
	case Type_FixedCapacityDynamicArray: mix(type_identity_hash(t->FixedCapacityDynamicArray.elem, depth+1)); break;
	case Type_EnumeratedArray:           mix(type_identity_hash(t->EnumeratedArray.elem,           depth+1)); break;
	case Type_Matrix:                    mix(type_identity_hash(t->Matrix.elem,                    depth+1)); break;

	case Type_Array:
		mix(cast(u64)t->Array.count);
		mix(type_identity_hash(t->Array.elem, depth+1));
		break;

	case Type_Map:
		mix(type_identity_hash(t->Map.key,   depth+1));
		mix(type_identity_hash(t->Map.value, depth+1));
		break;
	}
	return h;
}

gb_internal u64 tuple_identity_hash(Type *t) {
	u64 h = 0x84222325cbf29ce4ull;
	if (t != nullptr && t->kind == Type_Tuple) {
		h ^= cast(u64)t->Tuple.variables.count * 31 + cast(u64)t->Tuple.is_packed;
		for (Entity *e : t->Tuple.variables) {
			h = (h ^ (cast(u64)e->kind * 0x100000001b3ull)) * 0x100000001b3ull;
			h ^= type_identity_hash(e->type, 0) + 0x9e3779b97f4a7c15ull + (h << 6) + (h >> 2);
		}
	}
	return h;
}

gb_internal u64 proc_type_identity_hash(Type *t) {
	t = base_type(t);
	GB_ASSERT(t->kind == Type_Proc);
	u64 h = cast(u64)t->Proc.calling_convention;
	h = h*31 + cast(u64)t->Proc.c_vararg;
	h = h*31 + cast(u64)t->Proc.variadic;
	h = h*31 + cast(u64)t->Proc.diverging;
	h = h*31 + cast(u64)t->Proc.optional_ok;
	h ^= tuple_identity_hash(t->Proc.params)  + 0x9e3779b97f4a7c15ull + (h << 6) + (h >> 2);
	h ^= tuple_identity_hash(t->Proc.results) + 0x9e3779b97f4a7c15ull + (h << 6) + (h >> 2);
	return h;
}

gb_internal Type *strip_poly_specialized_proc_type(Type *full) {
	TypeProc *fp = &full->Proc;
	auto vars = array_make<Entity *>(permanent_allocator(), 0, fp->param_count);
	i32 variadic_index = -1;
	if (fp->params != nullptr) {
		for_array(i, fp->params->Tuple.variables) {
			Entity *e = fp->params->Tuple.variables[i];
			if (e->kind != Entity_Variable) {
				continue;
			}
			if (fp->variadic && i == fp->variadic_index) {
				variadic_index = cast(i32)vars.count;
			}
			array_add(&vars, e);
		}
	}
	Type *params = nullptr;
	if (vars.count > 0) {
		params = alloc_type_tuple();
		params->Tuple.variables = slice_from_array(vars);
	}

	Type *t = alloc_type_proc(fp->scope, params, vars.count, fp->results, fp->result_count, false, fp->calling_convention);
	t->Proc.variadic               = fp->variadic;
	t->Proc.variadic_index         = variadic_index;
	t->Proc.require_results        = fp->require_results;
	t->Proc.c_vararg               = fp->c_vararg;
	t->Proc.has_named_results      = fp->has_named_results;
	t->Proc.diverging              = fp->diverging;
	t->Proc.return_by_pointer      = fp->return_by_pointer;
	t->Proc.optional_ok            = fp->optional_ok;
	t->Proc.enable_target_feature  = fp->enable_target_feature;
	t->Proc.require_target_feature = fp->require_target_feature;
	return t;
}

// Reuse an existing generated specialization `other`, whose body is checked once it is used
gb_internal bool reuse_gen_polymorphic_procedure(Entity *other, PolyProcData *poly_proc_data) {
	if (poly_proc_data) {
		poly_proc_data->gen_entity = other;
	}
	return true;
}

gb_internal bool poly_proc_lookup_operands(Type *src, Type *dst, Array<Operand> const &operands, Array<PolyProcLookupOperand> *out, u64 *hash_) {
	Slice<Entity *> params = {};
	if (src->Proc.params != nullptr) {
		params = src->Proc.params->Tuple.variables;
	}

	u64 h = 0xcbf29ce484222325ull;
	auto mix = [&](u64 x) {
		h = (h ^ x) * 0x100000001b3ull;
	};
	mix(cast(u64)cast(uintptr)dst);
	mix(cast(u64)operands.count);

	for_array(i, operands) {
		Operand const &o = operands[i];
		if (o.deferred_untyped_arg) {
			return false;
		}

		bool is_constant_param = true;
		if (params.count > 0) {
			is_constant_param = params[gb_min(i, params.count-1)]->kind == Entity_Constant;
		}

		PolyProcLookupOperand lo = {};
		lo.type       = o.type;
		lo.proc_group = o.proc_group;
		lo.builtin_id = o.builtin_id;
		lo.mode       = o.mode;
		lo.has_expr   = o.expr != nullptr;

		switch (o.mode) {
		case Addressing_Constant:
			if (is_constant_param) {
				lo.value = o.value;
			} else {
				lo.mode = Addressing_Value;
			}
			break;
		case Addressing_Value:
			if (is_constant_param && o.value.kind == ExactValue_Procedure) {
				// NOTE: keyed by the procedure's declaration: the expression naming it differs at every call
				Entity *proc = strip_entity_wrapping(o.value.value_procedure);
				Ast *ident = proc != nullptr ? proc->identifier.load() : nullptr;
				lo.value = exact_value_procedure(ident != nullptr ? ident : o.value.value_procedure);
			}
			break;
		case Addressing_Context:
		case Addressing_Variable:
		case Addressing_MapIndex:
		case Addressing_OptionalOk:
		case Addressing_OptionalOkPtr:
		case Addressing_SoaVariable:
		case Addressing_SwizzleValue:
		case Addressing_SwizzleVariable:
			lo.mode = Addressing_Value;
			break;
		}

		mix(cast(u64)lo.mode);
		mix(cast(u64)cast(uintptr)lo.type);
		mix(cast(u64)cast(uintptr)lo.proc_group);
		mix(cast(u64)lo.builtin_id);
		mix(cast(u64)lo.has_expr);

		ExactValue const &v = lo.value;
		mix(cast(u64)v.kind);
		switch (v.kind) {
		case ExactValue_Invalid:
			break;
		case ExactValue_Bool:
			mix(cast(u64)v.value_bool);
			break;
		case ExactValue_String:
			mix(fnv64a(v.value_string.text, v.value_string.len));
			break;
		case ExactValue_Integer:
			mix(cast(u64)big_int_to_i64(&v.value_integer));
			break;
		case ExactValue_Float: {
			u64 bits = 0;
			gb_memmove(&bits, &v.value_float, gb_size_of(bits));
			mix(bits);
			break;
		}
		case ExactValue_Pointer:
			mix(cast(u64)v.value_pointer);
			break;
		case ExactValue_Typeid:
			mix(cast(u64)cast(uintptr)v.value_typeid);
			break;
		case ExactValue_Procedure:
			mix(cast(u64)cast(uintptr)v.value_procedure);
			break;
		case ExactValue_Compound:
			mix(cast(u64)cast(uintptr)v.value_compound);
			break;
		default:
			return false;
		}

		array_add(out, lo);
	}

	*hash_ = h;
	return true;
}

gb_internal bool poly_proc_lookup_operands_equal(Slice<PolyProcLookupOperand> const &a, Array<PolyProcLookupOperand> const &b) {
	if (a.count != b.count) {
		return false;
	}
	for_array(i, a) {
		PolyProcLookupOperand const &x = a[i];
		PolyProcLookupOperand const &y = b[i];
		if (x.type       != y.type       ||
		    x.proc_group != y.proc_group ||
		    x.builtin_id != y.builtin_id ||
		    x.mode       != y.mode       ||
		    x.has_expr   != y.has_expr   ||
		    x.value.kind != y.value.kind) {
			return false;
		}
		ExactValue const &vx = x.value;
		ExactValue const &vy = y.value;
		switch (vx.kind) {
		case ExactValue_Bool:      if (vx.value_bool      != vy.value_bool)      return false; break;
		case ExactValue_String:    if (vx.value_string    != vy.value_string)    return false; break;
		case ExactValue_Integer:   if (big_int_cmp(&vx.value_integer, &vy.value_integer) != 0) return false; break;
		case ExactValue_Float:     if (gb_memcompare(&vx.value_float, &vy.value_float, gb_size_of(f64)) != 0) return false; break;
		case ExactValue_Pointer:   if (vx.value_pointer   != vy.value_pointer)   return false; break;
		case ExactValue_Typeid:    if (vx.value_typeid    != vy.value_typeid)    return false; break;
		case ExactValue_Procedure: if (vx.value_procedure != vy.value_procedure) return false; break;
		case ExactValue_Compound:  if (vx.value_compound  != vy.value_compound)  return false; break;
		}
	}
	return true;
}

gb_internal bool check_proc_params_assignable(CheckerContext *c, Type *x, Type *y);

// NOTE(bill): A polymorphic procedure or record that instantiates itself with a new type each time never finishes
// 	`f :: proc(x: $T) { f([1]T{x}) }`.
// Instantiations within core, vendor, examples, and tests nest at most 9 deep.
enum { MAX_POLYMORPHIC_INSTANTIATION_DEPTH = 100 };

gb_internal void check_polymorphic_instantiation_depth(isize depth, Token const &token, String const &name) {
	if (depth <= MAX_POLYMORPHIC_INSTANTIATION_DEPTH) {
		return;
	}

	// NOTE(bill): This stops the compiler and is reported even whilst errors are muted.
	global_error_context.mute_depth = 0;
	error(token, "Polymorphic instantiations are nested too deeply: the limit is %d levels. '%.*s' probably instantiates itself with a new type each time", MAX_POLYMORPHIC_INSTANTIATION_DEPTH, LIT(name));
	exit_with_errors();
}

gb_internal bool find_or_generate_polymorphic_procedure(CheckerContext *old_c, Entity *base_entity, Type *type,
                                                        Array<Operand> const *param_operands, Ast *poly_def_node, PolyProcData *poly_proc_data) {
	///////////////////////////////////////////////////////////////////////////////
	//                                                                           //
	// TODO CLEANUP(bill): This procedure is very messy and hacky. Clean this!!! //
	//                                                                           //
	///////////////////////////////////////////////////////////////////////////////

	CheckerInfo *info = old_c->info;

	if (base_entity == nullptr) {
		return false;
	}

	if (!is_type_proc(base_entity->type)) {
		return false;
	}

	if (base_entity->flags & EntityFlag_Disabled) {
		return false;
	}

	String name = base_entity->token.string;

	Type *src = base_type(proc_entity_full_type(base_entity));
	Type *dst = nullptr;
	if (type != nullptr) {
		dst = base_type(type);
	}

	if (param_operands == nullptr) {
		GB_ASSERT(dst != nullptr);
	}
	if (param_operands != nullptr) {
		GB_ASSERT(dst == nullptr);
	}

	if (!src->Proc.is_polymorphic || src->Proc.is_poly_specialized) {
		// NOTE: polymorphic procedure check not idempotent without this
		if (src->Proc.is_poly_specialized && base_entity->Procedure.generated_from_polymorphic) {
			if (dst != nullptr) {
				Type *bt = base_type(base_entity->type);
				if (are_types_identical(src, dst) || are_types_identical(bt, dst) ||
				    (are_proc_properties_identical(dst, bt) && check_proc_params_assignable(old_c, dst, bt))) {
					if (poly_proc_data) {
						poly_proc_data->gen_entity = base_entity;
					}
					return true;
				}
			}
		}
		return false;
	}

	if (dst != nullptr) {
		if (dst->Proc.is_polymorphic) {
			return false;
		}

		if (dst->Proc.param_count  != src->Proc.param_count  ||
		    dst->Proc.result_count != src->Proc.result_count ||
		    !are_proc_properties_identical(src, dst)) {
		    return false;
		}
	}


	// NOTE(bill): only whilst trying a procedure group's candidates as their errors are not reported
	if (param_operands != nullptr && old_c->no_polymorphic_errors && poly_candidate_cannot_match(&src->Proc, *param_operands)) {
		return false;
	}

	DeclInfo *old_decl = decl_info_of_entity(base_entity);
	if (old_decl == nullptr) {
		return false;
	}


	gbAllocator a = heap_allocator();

	Array<Operand> operands = {};
	if (param_operands) {
		operands = *param_operands;
		Array<Operand> bound = poly_operands_with_definite_types(old_c, &src->Proc, operands);
		if (bound.data != nullptr) {
			operands = bound;
			if (poly_proc_data) {
				poly_proc_data->bound_by_later_arg = true;
			}
		}
	} else {
		operands = array_make<Operand>(a, 0, dst->Proc.param_count);
		for (isize i = 0; i < dst->Proc.param_count; i++) {
			Entity *param = dst->Proc.params->Tuple.variables[i];
			Operand o = {Addressing_Value};
			o.type = param->type;
			array_add(&operands, o);
		}
	}

	defer (if (param_operands == nullptr) {
		array_free(&operands);
	});


	GB_ASSERT(base_entity->identifier.load()->kind == Ast_Ident);
	GB_ASSERT(base_entity->kind == Entity_Procedure);

	GenProcsData *gen_procs = nullptr;

	mutex_lock(&base_entity->Procedure.gen_procs_mutex);
	gen_procs = base_entity->Procedure.gen_procs;
	if (gen_procs == nullptr) {
		gen_procs = permanent_alloc_item<GenProcsData>();
		gen_procs->procs.allocator   = heap_allocator();
		gen_procs->hashes.allocator  = heap_allocator();
		gen_procs->lookups.allocator = heap_allocator();
		base_entity->Procedure.gen_procs = gen_procs;
	}
	mutex_unlock(&base_entity->Procedure.gen_procs_mutex);

	bool is_probe = old_c->no_polymorphic_errors;

	auto lookup_operands = array_make<PolyProcLookupOperand>(heap_allocator(), 0, operands.count);
	defer (array_free(&lookup_operands));
	u64 lookup_hash = 0;
	bool use_lookup = old_c->decl != nullptr && poly_proc_lookup_operands(src, dst, operands, &lookup_operands, &lookup_hash);
	if (use_lookup) {
		PolyProcLookup found = {};
		bool is_found = false;
		rw_mutex_shared_lock(&gen_procs->mutex);
		for (PolyProcLookup const &l : gen_procs->lookups) {
			if (l.hash == lookup_hash && l.dst == dst && poly_proc_lookup_operands_equal(l.operands, lookup_operands)) {
				found = l;
				is_found = true;
				break;
			}
		}
		rw_mutex_shared_unlock(&gen_procs->mutex);

		// NOTE(bill): A failed candidate is checked again when called directly to get its errors reported
		if (is_found && (found.result != nullptr || is_probe)) {
			for (Entity *e : found.deps) {
				add_dependency(info, old_c->decl, e);
				poly_dep_capture_entity(old_c, e);
			}
			for (Type *t : found.type_info_deps) {
				add_type_info_dependency(info, old_c->decl, t);
				poly_dep_capture_type_info(old_c, t);
			}
			if (found.result == nullptr) {
				return false;
			}
			return reuse_gen_polymorphic_procedure(found.result, poly_proc_data);
		}
	}

	PolyProcDepCapture capture = {};
	capture.parent = old_c->poly_dep_capture;
	capture.decl   = old_c->decl;
	capture.deps.allocator           = heap_allocator();
	capture.type_info_deps.allocator = heap_allocator();
	defer (array_free(&capture.deps));
	defer (array_free(&capture.type_info_deps));

	i64 errors_before = global_error_collector.count.load() + global_error_collector.held_count.load();

	auto const record_lookup = [&](Entity *result) {
		if (!use_lookup || capture.unreplayable) {
			return;
		}
		if (!is_probe) {
			// NOTE(bill): a check which reported errors is not recorded meaning that every later call reports them too
			i64 errors_now = global_error_collector.count.load() + global_error_collector.held_count.load();
			if (result == nullptr || errors_now != errors_before) {
				return;
			}
		}
		PolyProcLookup l = {};
		l.hash           = lookup_hash;
		l.dst            = dst;
		l.operands       = slice_clone_from_array(permanent_allocator(), lookup_operands);
		l.result         = result;
		l.deps           = slice_clone_from_array(permanent_allocator(), capture.deps);
		l.type_info_deps = slice_clone_from_array(permanent_allocator(), capture.type_info_deps);

		rw_mutex_lock(&gen_procs->mutex);
		array_add(&gen_procs->lookups, l);
		rw_mutex_unlock(&gen_procs->mutex);
	};

	CheckerContext nctx = *old_c;

	Scope *scope = create_scope(info, nullptr);
	scope->parent = base_entity->scope;
	scope->flags |= ScopeFlag_Proc | (base_entity->scope->flags & ScopeFlag_ContextDefined);

	nctx.scope = scope;
	nctx.allow_polymorphic_types = true;
	nctx.polymorphic_scope = scope;

	if (use_lookup || build_context.fingerprint_mode != Fingerprint_Disabled) {
		capture.unreplayable = !use_lookup;
		nctx.poly_dep_capture = &capture;
	}


	auto *pt = &src->Proc;

	// NOTE(bill): This is slightly memory leaking if the type already exists
	// Maybe it's better to check with the previous types first?
	Type *final_proc_type = alloc_type_proc(scope, nullptr, 0, nullptr, 0, false, pt->calling_convention);
	// NOTE: a clone, as other threads may be instantiating the same procedure, from the same AST
	bool success = false;
	if (is_probe) {
		// A procedure group candidate is checked with its polymorphic parameters bound but quietly
		nctx.no_polymorphic_errors = false;
		i64 muted_before = error_mute_count();
		begin_error_mute();
		success = check_procedure_type(&nctx, final_proc_type, clone_ast(pt->node), &operands);
		end_error_mute();
		nctx.no_polymorphic_errors = true;
		if (error_mute_count() != muted_before) {
			success = false;
		}
	} else {
		success = check_procedure_type(&nctx, final_proc_type, clone_ast(pt->node), &operands);
	}

	if (!success) {
		record_lookup(nullptr);
		return false;
	}

	if (dst != nullptr) {
		// NOTE: only the parameters are inferred from `dst`, so the specialization must still be
		// assignable to it (e.g. `proc(^$T) -> T` must not become `proc(^i32) -> f32`)
		if (!are_types_identical(final_proc_type, dst) &&
		    !(are_proc_properties_identical(dst, final_proc_type) && check_proc_params_assignable(old_c, dst, final_proc_type))) {
			record_lookup(nullptr);
			return false;
		}
	}

	Ast *ident = nullptr;
	DeferredProcedure dp = base_entity->Procedure.deferred_procedure;
	if (Entity *dst = dp.entity) {
		if (dst == base_entity || entity_has_deferred_procedure(dst)) {
			dp = {};
		} else if (is_type_polymorphic(dst->type)) {
			bool by_ptr  = dp.kind == DeferredProcedure_in_by_ptr  || dp.kind == DeferredProcedure_out_by_ptr || dp.kind == DeferredProcedure_in_out_by_ptr;
			bool use_in  = dp.kind == DeferredProcedure_in         || dp.kind == DeferredProcedure_in_by_ptr  || dp.kind == DeferredProcedure_in_out || dp.kind == DeferredProcedure_in_out_by_ptr;
			bool use_out = dp.kind == DeferredProcedure_out        || dp.kind == DeferredProcedure_out_by_ptr || dp.kind == DeferredProcedure_in_out || dp.kind == DeferredProcedure_in_out_by_ptr;

			auto dst_ops = array_make<Operand>(heap_allocator(), 0, operands.count + 4);
			defer (array_free(&dst_ops));

			if (use_in) {
				for (Operand const &o : operands) {
					Operand po = o;
					if (by_ptr && po.type != nullptr) {
						po.type = alloc_type_pointer(po.type);
					}
					array_add(&dst_ops, po);
				}
			}
			if (use_out) {
				ident = clone_ast(base_entity->identifier);
				Type *res = base_type(final_proc_type)->Proc.results;
				if (res != nullptr && res->kind == Type_Tuple) {
					for (Entity *rv : res->Tuple.variables) {
						Operand po = {Addressing_Value};
						po.type = by_ptr ? alloc_type_pointer(rv->type) : rv->type;
						po.expr = ident;
						array_add(&dst_ops, po);
					}
				}
			}
			PolyProcData dpd = {};
			if (find_or_generate_polymorphic_procedure(&nctx, dst, nullptr, &dst_ops, poly_def_node, &dpd)) {
				dp.entity = dpd.gen_entity;
			} else {
				dp = {};
			}
		}
	}

	nctx.poly_dep_capture = old_c->poly_dep_capture;

	u64 final_hash = proc_type_identity_hash(final_proc_type);
	rw_mutex_shared_lock(&gen_procs->mutex); // @local-mutex
	for_array(i, gen_procs->procs) {
		if (gen_procs->hashes[i] != final_hash) {
			continue;
		}
		Entity *other = gen_procs->procs[i];
		Type *pt = base_type(proc_entity_full_type(other));
		// NOTE(bill): parameter names need to be included too as `typeid`s and link names include them
		if (are_types_identical_unique_tuples(pt, final_proc_type)) {
			rw_mutex_shared_unlock(&gen_procs->mutex); // @local-mutex
			record_lookup(other);
			return reuse_gen_polymorphic_procedure(other, poly_proc_data);
		}
	}
	rw_mutex_shared_unlock(&gen_procs->mutex); // @local-mutex

	isize instantiation_depth = 1;
	for (ProcInfo *pi = global_error_context.instantiations.proc; pi != nullptr; pi = pi->poly_parent) {
		if (pi->generated_from_polymorphic) {
			instantiation_depth += 1;
		}
	}
	Token instantiation_token = poly_def_node != nullptr ? ast_token(poly_def_node) : base_entity->token;
	check_polymorphic_instantiation_depth(instantiation_depth, instantiation_token, name);

	// NOTE(bill): Clone a polymorphic procedure's body before taking `gen_procs`' exclusive lock so lookups of it don't wait on the clone
	Ast *proc_lit = clone_ast(old_decl->proc_lit);
	if (ident == nullptr) {
		ident = clone_ast(base_entity->identifier);
	}

	// Re-check under the exclusive lock (the lookups above ran under a released shared lock) and
	// hold it across construction + array_add so find-then-publish is atomic. (@local-mutex)
	rw_mutex_lock(&gen_procs->mutex); // @local-mutex
	for_array(i, gen_procs->procs) {
		Entity *other = gen_procs->procs[i];
		if (gen_procs->hashes[i] == final_hash && are_types_identical_unique_tuples(base_type(proc_entity_full_type(other)), final_proc_type)) {
			rw_mutex_unlock(&gen_procs->mutex); // @local-mutex
			record_lookup(other);
			return reuse_gen_polymorphic_procedure(other, poly_proc_data);
		}
	}

	ast_node(pl, ProcLit, proc_lit);
	// NOTE(bill): Associate the scope declared above withinth this procedure declaration's type
	add_scope(&nctx, pl->type, final_proc_type->Proc.scope);
	final_proc_type->Proc.is_poly_specialized = true;
	final_proc_type->Proc.is_polymorphic = true;

	final_proc_type->Proc.variadic               = src->Proc.variadic;
	final_proc_type->Proc.require_results        = src->Proc.require_results;
	final_proc_type->Proc.c_vararg               = src->Proc.c_vararg;
	final_proc_type->Proc.has_named_results      = src->Proc.has_named_results;
	final_proc_type->Proc.diverging              = src->Proc.diverging;
	final_proc_type->Proc.return_by_pointer      = src->Proc.return_by_pointer;
	final_proc_type->Proc.optional_ok            = src->Proc.optional_ok;
	final_proc_type->Proc.enable_target_feature  = src->Proc.enable_target_feature;
	final_proc_type->Proc.require_target_feature = src->Proc.require_target_feature;


	for (isize i = 0; i < operands.count; i++) {
		Operand o = operands[i];
		if (final_proc_type == o.type ||
		    base_entity->type == o.type) {
			// NOTE(bill): Cycle
			final_proc_type->Proc.is_poly_specialized = false;
			break;
		}
	}

	u64 tags = base_entity->Procedure.tags;
	Token token = ident->Ident.token;
	DeclInfo *d = make_decl_info(scope, old_decl->parent);
	init_decl_info_proc(d, proc_lit);
	d->proc->gen_proc_type = final_proc_type;
	d->type_expr = pl->type;
	d->proc->proc_checked_state = ProcCheckedState_Unchecked;
	d->proc->defer_use_checked = false;
	d->proc->para_poly_original = old_decl->entity;

	Type *entity_type = final_proc_type;
	if (final_proc_type->Proc.is_poly_specialized) {
		entity_type = strip_poly_specialized_proc_type(final_proc_type);
	}
	Entity *entity = alloc_entity_procedure(nullptr, token, entity_type, tags);
	entity->Procedure.deferred_procedure = dp;
	entity->state.store(EntityState_Resolved);
	entity->identifier = ident;

	add_entity_and_decl_info(&nctx, ident, entity, d);
	// NOTE(bill): Set the scope afterwards as this is not real overloading
	entity->scope = scope->parent;
	entity->file = base_entity->file;
	entity->pkg = base_entity->pkg;
	entity->flags = 0;

	entity->Procedure.optimization_mode = base_entity->Procedure.optimization_mode;
	entity->Procedure.has_instrumentation = base_entity->Procedure.has_instrumentation;
	entity->Procedure.no_sanitize_address = base_entity->Procedure.no_sanitize_address;
	entity->Procedure.no_sanitize_memory  = base_entity->Procedure.no_sanitize_memory;
	entity->Procedure.no_sanitize_thread  = base_entity->Procedure.no_sanitize_thread;
	entity->Procedure.futex = base_entity->Procedure.futex;
	entity->Procedure.futex_parameter = base_entity->Procedure.futex_parameter;
	entity->Procedure.synchronizes        = base_entity->Procedure.synchronizes;
	entity->Procedure.synchronizes_shared = base_entity->Procedure.synchronizes_shared;
	entity->Procedure.fast_math_flags     = base_entity->Procedure.fast_math_flags;
	entity->Procedure.generated_from_polymorphic = true;

	if (base_entity->flags & EntityFlag_Cold) {
		entity->flags |= EntityFlag_Cold;
	}
	if (base_entity->flags & EntityFlag_Disabled) {
		entity->flags |= EntityFlag_Disabled;
	}
	if (base_entity->flags & EntityFlag_NotExported) {
		entity->flags |= EntityFlag_NotExported;
	}

	d->entity.store(entity);
	scope->procedure_entity = entity;

	AstFile *file = base_entity->file;

	ProcInfo *proc_info = permanent_alloc_item<ProcInfo>();
	proc_info->file  = file;
	proc_info->token = token;
	proc_info->decl  = d;
	proc_info->type  = final_proc_type;
	proc_info->body  = pl->body;
	proc_info->tags  = tags;
	proc_info->generated_from_polymorphic = true;
	proc_info->poly_def_node = poly_def_node;
	proc_info->poly_parent   = global_error_context.instantiations.proc;

	// Before it can be found by another thread which could use it first
	d->proc->gen_proc_info.store(proc_info);

	array_add(&gen_procs->procs, entity);
	array_add(&gen_procs->hashes, proc_type_identity_hash(final_proc_type));
	rw_mutex_unlock(&gen_procs->mutex); // @local-mutex

	record_lookup(entity);

	if (poly_proc_data) {
		poly_proc_data->gen_entity = entity;
		poly_proc_data->proc_info  = proc_info;
	}

	return true;
}

gb_internal bool check_polymorphic_procedure_assignment(CheckerContext *c, Operand *operand, Type *type, Ast *poly_def_node, PolyProcData *poly_proc_data) {
	if (operand->expr == nullptr) return false;
	Entity *base_entity = entity_from_expr(operand->expr);
	if (base_entity == nullptr) return false;
	return find_or_generate_polymorphic_procedure(c, base_entity, type, nullptr, poly_def_node, poly_proc_data);
}

gb_internal bool find_or_generate_polymorphic_procedure_from_parameters(CheckerContext *c, Entity *base_entity, Array<Operand> const *operands, Ast *poly_def_node, PolyProcData *poly_proc_data) {
	return find_or_generate_polymorphic_procedure(c, base_entity, nullptr, operands, poly_def_node, poly_proc_data);
}

gb_internal bool subst_poly_assignable(CheckerContext *c, Type *pattern, Type *source, bool modify_type);
gb_internal bool subst_check_specialization(CheckerContext *ctx, Type *specialization, Type *type, bool modify_type);
gb_internal bool check_cast_internal(CheckerContext *c, Operand *x, Type *type);
gb_internal bool check_proc_params_assignable(CheckerContext *c, Type *x, Type *y);

#define MAXIMUM_TYPE_DISTANCE 10

gb_internal i64 check_distance_between_types(CheckerContext *c, Operand *operand, Type *type, bool allow_array_programming, bool allow_unions=true) {
	if (c == nullptr) {
		GB_ASSERT(operand->mode == Addressing_Value);
		GB_ASSERT(is_type_typed(operand->type));
	}
	if (operand->mode == Addressing_Invalid ||
	    type == t_invalid) {
		return -1;
	}

	if (operand->mode == Addressing_Builtin) {
		return -1;
	}

	if (operand->mode == Addressing_Type) {
		if (is_type_typeid(type)) {
			if (is_type_polymorphic(operand->type)) {
				return -1;
			}
			add_type_info_type(c, operand->type);
			return 4;
		}
		return -1;
	}
	if (operand->mode == Addressing_ProcGroup && !is_type_proc(type)) {
		return -1;
	}

	Type *s = operand->type;

	if (are_types_identical(s, type)) {
		return 0;
	}

	Type *src = base_type(s);
	Type *dst = base_type(type);

	if (is_type_untyped_uninit(src)) {
		return 1;
	}

	if (is_type_untyped_nil(src)) {
		if (type_has_nil(dst)) {
			return 1;
		}
		return -1;
	}
	if (is_type_untyped(src)) {
		if (is_type_any(dst)) {
			// NOTE(bill): Anything can cast to 'Any'
			add_type_info_type(c, s);
			return MAXIMUM_TYPE_DISTANCE;
		}
		if (dst->kind == Type_Basic) {
			if (operand->mode == Addressing_Constant) {
				if (check_representable_as_constant(c, operand->value, dst, nullptr)) {
					if (is_type_typed(dst) && src->kind == Type_Basic) {
						// NOTE: prefer the untyped constant's default type (int, f64, string, bool,
						// rune) over other members of the same family, so a call like g(1) picks
						// `int` over `i64` instead of scoring them identically and going ambiguous.
						switch (src->Basic.kind) {
						case Basic_UntypedBool:
							if (is_type_boolean(dst)) {
								return are_types_identical(dst, default_type(src)) ? 1 : 2;
							}
							break;
						case Basic_UntypedRune:
							if (is_type_integer(dst) || is_type_rune(dst)) {
								return are_types_identical(dst, default_type(src)) ? 1 : 2;
							}
							break;
						case Basic_UntypedInteger:
							if (is_type_integer(dst) || is_type_rune(dst)) {
								return are_types_identical(dst, default_type(src)) ? 1 : 2;
							}
							break;
						case Basic_UntypedString:
							if (is_type_string(dst)) {
								return are_types_identical(dst, default_type(src)) ? 1 : 2;
							}
							break;
						case Basic_UntypedFloat:
							if (is_type_float(dst)) {
								return are_types_identical(dst, default_type(src)) ? 1 : 2;
							}
							break;
						case Basic_UntypedComplex:
							if (is_type_complex(dst)) {
								return are_types_identical(dst, default_type(src)) ? 1 : 2;
							}
							if (is_type_quaternion(dst)) {
								return 2;
							}
							break;
						case Basic_UntypedQuaternion:
							if (is_type_quaternion(dst)) {
								return are_types_identical(dst, default_type(src)) ? 1 : 2;
							}
							break;
						}
					}
					// A cross-family constant conversion ranks below a same-family one.
					return 3;
				}
				return -1;
			}
			if (src->kind == Type_Basic) {
				Type *d = base_array_type(dst);
				i64 score = -1;
				switch (src->Basic.kind) {
				case Basic_UntypedBool:
					if (is_type_boolean(d)) {
						score = 1;
					}
					break;
				case Basic_UntypedRune:
					if (is_type_integer(d) || is_type_rune(d)) {
						score = 1;
					}
					break;
				case Basic_UntypedInteger:
					if (is_type_integer(d) || is_type_rune(d)) {
						score = 1;
					}
					break;
				case Basic_UntypedString:
					if (is_type_string(d)) {
						score = 1;
					}
					break;
				case Basic_UntypedFloat:
					if (is_type_float(d)) {
						score = 1;
					}
					break;
				case Basic_UntypedComplex:
					if (is_type_complex(d)) {
						score = 1;
					}
					if (is_type_quaternion(d)) {
						score = 2;
					}
					break;
				case Basic_UntypedQuaternion:
					if (is_type_quaternion(d)) {
						score = 1;
					}
					break;
				}
				if (score > 0) {
					if (is_type_typed(d)) {
						score += 1;
					}
					if (d != dst) {
						score += 6;
					}
				}
				return score;
			}
		}
	}

	if (c != nullptr) {
		if (is_type_enum(dst) && are_types_identical(dst->Enum.base_type, operand->type)) {
			if (c->in_enum_type) {
				return 3;
			}
		}
	}


	{
		isize subtype_level = check_is_assignable_to_using_subtype(operand->type, type);
		if (subtype_level > 0) {
			return 4 + subtype_level;
		}
	}

	// rawptr <- ^T
	if (are_types_identical(type, t_rawptr) && is_type_pointer(src)) {
		return 5;
	}
	// rawptr <- [^]T
	if (are_types_identical(type, t_rawptr) && is_type_multi_pointer(src)) {
		return 5;
	}
	// ^T <- [^]T
	if (dst->kind == Type_Pointer && src->kind == Type_MultiPointer) {
		if (are_types_identical(dst->Pointer.elem, src->MultiPointer.elem)) {
			return 4;
		}
	}
	// [^]T <- ^T
	if (dst->kind == Type_MultiPointer && src->kind == Type_Pointer) {
		if (are_types_identical(dst->MultiPointer.elem, src->Pointer.elem)) {
			return 4;
		}
	}

	if (is_type_polymorphic(dst) && !is_type_polymorphic(src)) {
		bool modify_type = !c->no_polymorphic_errors;
		if (subst_poly_assignable(c, type, s, modify_type)) {
			return 2;
		}
	}

	if (is_type_union(dst) && allow_unions) {
		wait_for_record_signal(&dst->Union.variants_wait_signal, &dst->Union.checking_thread);
		for (Type *vt : dst->Union.variants) {
			if (are_types_identical(vt, s)) {
				return 1;
			}
			if (is_type_proc(vt)) {
				if (are_types_identical(base_type(vt), src)) {
					return 1;
				}
			}
		}

		if (dst->Union.variants.count == 1) {
			Type *vt = dst->Union.variants[0];
			i64 score = check_distance_between_types(c, operand, vt, allow_array_programming);
			if (score >= 0) {
				return score+2;
			}
		} else if (is_type_untyped(src) || is_type_struct(type_deref(src))) { // allow for subtyping of structs
			i64 prev_lowest_score = -1;
			i64 lowest_score = -1;
			for (Type *vt : dst->Union.variants) {
				i64 score = check_distance_between_types(c, operand, vt, allow_array_programming, /*allow_unions*/false);
				if (score >= 0) {
					if (lowest_score < 0) {
						lowest_score = score;
					} else {
						if (prev_lowest_score < 0) {
							prev_lowest_score = lowest_score;
						} else {
							prev_lowest_score = gb_min(prev_lowest_score, lowest_score);
						}
						lowest_score = gb_min(lowest_score, score);
					}
				}
			}
			if (lowest_score >= 0) {
				if (prev_lowest_score != lowest_score) { // remove possible ambiguities
					return lowest_score+2;
				}
			}
		}
	}

	if (is_type_proc(dst)) {
		if (are_types_identical(src, dst)) {
			return 3;
		}
		PolyProcData poly_proc_data = {};
		if (check_polymorphic_procedure_assignment(c, operand, type, operand->expr, &poly_proc_data)) {
			Entity *e = poly_proc_data.gen_entity;
			if (!c->in_proc_group && !c->no_polymorphic_errors) {
				add_type_and_value(c, operand->expr, Addressing_Value, e->type, exact_value_procedure(operand->expr));
				Ast *expr = unparen_expr(operand->expr);
				if (expr->kind == Ast_SelectorExpr) {
					add_entity_use(c, expr->SelectorExpr.selector, e);
				} else {
					add_entity_use(c, expr, e);
				}
			}
			return 4;
		}

		if (is_type_proc(src) && are_proc_properties_identical(dst,src) && check_proc_params_assignable(c, dst, src)) {
			return 4;
		}
	}

	if (is_type_complex_or_quaternion(dst)) {
		Type *elem = base_complex_elem_type(dst);
		if (are_types_identical(elem, base_type(src))) {
			return 5;
		}
	}

	if (allow_array_programming) {
		if (is_type_array(dst)) {
			Type *elem = base_array_type(dst);
			i64 distance = check_distance_between_types(c, operand, elem, allow_array_programming);
			if (distance >= 0) {
				return distance + 6;
			}
		}

		if (is_type_simd_vector(dst)) {
			Type *dst_elem = base_array_type(dst);
			i64 distance = check_distance_between_types(c, operand, dst_elem, allow_array_programming);
			if (distance >= 0) {
				return distance + 6;
			}
		}
	}

	if (is_type_matrix(dst)) {
		if (are_types_identical(src, dst)) {
			return 5;
		}
		if (dst->Matrix.row_count == dst->Matrix.column_count) {
			Type *dst_elem = base_array_type(dst);
			i64 distance = check_distance_between_types(c, operand, dst_elem, allow_array_programming);
			if (distance >= 0) {
				return distance + 7;
			}
		}
	}


	if (is_type_any(dst)) {
		if (!is_type_polymorphic(src)) {
			if (operand->mode == Addressing_Context && operand->type == t_context) {
				return -1;
			} else {
				// NOTE(bill): Anything can cast to 'Any'
				add_type_info_type(c, s);
				return MAXIMUM_TYPE_DISTANCE;
			}
		}
	}

	Ast *expr = unparen_expr(operand->expr);
	if (expr != nullptr) {
		if (expr->kind == Ast_AutoCast) {
			Operand x = *operand;
			x.expr = expr->AutoCast.expr;
			if (check_cast_internal(c, &x, type)) {
				return MAXIMUM_TYPE_DISTANCE;
			}
		}
	}

	return -1;
}


gb_internal i64 assign_score_function(i64 distance, bool is_variadic=false) {
	// 3*x^2 + 1 > x^2 + x + 1 (for positive x)
	i64 const c = 3*MAXIMUM_TYPE_DISTANCE*MAXIMUM_TYPE_DISTANCE + 1;

	// TODO(bill): A decent score function
	i64 d = distance*distance; // x^2
	if (is_variadic && d >= 0) {
		d += distance + 1; // x^2 + x + 1
	}
	return gb_max(c - d, 0);
}


gb_internal bool check_is_assignable_to_with_score(CheckerContext *c, Operand *operand, Type *type, i64 *score_, bool is_variadic=false, bool allow_array_programming=true, bool allow_unions=true) {
	if (c == nullptr) {
		GB_ASSERT(operand->mode == Addressing_Value);
		GB_ASSERT(is_type_typed(operand->type));
	}
	if (operand->mode == Addressing_Invalid || type == t_invalid) {
		if (score_) *score_ = 0;
		return false;
	}

	i64 score = check_distance_between_types(c, operand, type, allow_array_programming, allow_unions);
	if (score >= 0) {
		if (score_) *score_ = assign_score_function(score, is_variadic);
		return true;
	}

	if (score_) *score_ = 0;
	return false;
}


gb_internal bool check_is_assignable_to(CheckerContext *c, Operand *operand, Type *type, bool allow_array_programming=true) {
	i64 score = 0;
	return check_is_assignable_to_with_score(c, operand, type, &score, /*is_variadic*/false, allow_array_programming);
}

gb_internal bool internal_check_is_assignable_to(Type *src, Type *dst) {
	Operand x = {};
	x.type = src;
	x.mode = Addressing_Value;
	return check_is_assignable_to(nullptr, &x, dst);
}

gb_internal bool check_proc_params_assignable(CheckerContext *c, Type *dst, Type *src) {
	GB_ASSERT(dst->kind == Type_Proc);
	GB_ASSERT(src->kind == Type_Proc);

	if (!dst->Proc.params || !src->Proc.params) {
		return false;
	}

	if (!are_types_identical(src->Proc.results, dst->Proc.results)) {
		return false;
	}

	auto& dst_tuple = dst->Proc.params->Tuple;
	auto& src_tuple = src->Proc.params->Tuple;

	if (dst_tuple.variables.count == src_tuple.variables.count && dst_tuple.is_packed == src_tuple.is_packed) {
		for_array(i, dst_tuple.variables) {
			Entity *edst = dst_tuple.variables[i];
			Entity *esrc = src_tuple.variables[i];

			if (edst->kind != esrc->kind || !are_types_identical(edst->type, esrc->type)) {

				// Pointers to subtype fields that are at byte offset 0 are OK
				if (edst->type->kind == Type_Pointer && esrc->type->kind == Type_Pointer &&
					is_type_struct(esrc->type->Pointer.elem) &&
					check_is_assignable_to_using_offset_zero_subtype(esrc->type->Pointer.elem, edst->type->Pointer.elem)) {
						continue;
				}

				return false;
			}

			if (edst->kind == Entity_Constant && !compare_exact_values(Token_CmpEq, edst->Constant.value, esrc->Constant.value)) {
				// NOTE(bill): This is needed for polymorphic procedures
				return false;
			}
		}

		return true;
	}

	return false;
}


gb_internal AstPackage *get_package_of_type(Type *type) {
	for (;;) {
		if (type == nullptr) {
			return nullptr;
		}
		switch (type->kind) {
		case Type_Basic:
			return builtin_pkg;
		case Type_Named:
			if (type->Named.type_name != nullptr) {
				return type->Named.type_name->pkg;
			}
			return nullptr;
		case Type_Pointer:
			type = type->Pointer.elem;
			continue;
		case Type_Array:
			type = type->Array.elem;
			continue;
		case Type_Slice:
			type = type->Slice.elem;
			continue;
		case Type_DynamicArray:
			type = type->DynamicArray.elem;
			continue;
		}
		return nullptr;
	}
}

gb_internal Type *check_using_subtype_value_cut(Type *src, Type *dst) {
	if (src == nullptr || dst == nullptr || is_type_untyped(src) || is_type_pointer(src) || are_types_identical(src, dst)) {
		return nullptr;
	}

	Type *embedded = nullptr;
	if (check_is_assignable_to_using_subtype(src, dst) > 0) {
		embedded = dst;
	} else {
		Type *bdst = base_type(dst);
		if (bdst == nullptr || bdst->kind != Type_Union) {
			return nullptr;
		}
		wait_for_record_signal(&bdst->Union.variants_wait_signal, &bdst->Union.checking_thread);
		for (Type *vt : bdst->Union.variants) {
			if (are_types_identical(vt, src)) {
				return nullptr;
			}
		}
		for (Type *vt : bdst->Union.variants) {
			if (check_is_assignable_to_using_subtype(src, vt) > 0) {
				embedded = vt;
				break;
			}
		}
	}
	if (embedded == nullptr || is_type_pointer(embedded)) {
		return nullptr;
	}
	return embedded;
}

gb_internal void error_using_subtype_value_cut(Ast *expr, Type *src, Type *expected, Type *embedded, char const *role, String where, char const *where_type) {
	gbString src_str      = type_to_string(src);
	gbString expected_str = type_to_string(expected);
	gbString embedded_str = type_to_string(embedded);

	ERROR_BLOCK();
	error(expr, "Wrong %s type '%s' in %.*s of type '%s', expected '%s'", role, src_str, LIT(where), where_type, expected_str);
	error_line("\t'%s' embeds '%s' through 'using', but is a different type and does not fit in it\n", src_str, embedded_str);

	gb_string_free(embedded_str);
	gb_string_free(expected_str);
	gb_string_free(src_str);
}

gb_internal bool check_compound_literal_elem_fits(CheckerContext *c, Operand *o, Type *elem_type, Type *literal_type, char const *role, String context_name) {
	if (o->mode == Addressing_Invalid || o->mode == Addressing_Type) {
		return true;
	}
	Type *embedded = check_using_subtype_value_cut(o->type, elem_type);
	if (embedded == nullptr) {
		return true;
	}

	gbString literal_str = nullptr;
	Type *blt = base_type(literal_type);
	if (blt->kind == Type_Array && blt->Array.count < 0) {
		gbString elem_str = type_to_string(blt->Array.elem);
		literal_str = gb_string_make(heap_allocator(), "[?]");
		literal_str = gb_string_append_length(literal_str, elem_str, gb_string_length(elem_str));
		gb_string_free(elem_str);
	} else {
		literal_str = type_to_string(literal_type);
	}

	error_using_subtype_value_cut(o->expr, o->type, elem_type, embedded, role, context_name, literal_str);
	gb_string_free(literal_str);

	o->mode = Addressing_Invalid;
	return false;
}


// NOTE(bill): 'context_name' is for debugging and error messages
gb_internal void check_assignment(CheckerContext *c, Operand *operand, Type *type, String context_name) {
	check_not_tuple(c, operand);
	if (operand->mode == Addressing_Invalid) {
		return;
	}

	if (operand->mode == Addressing_Type && is_type_typeid(type)) {
		add_type_info_type(c, operand->type);
		add_type_and_value(c, operand->expr, Addressing_Constant, type, exact_value_typeid(operand->type));
		return;
	}

	if (is_type_untyped(operand->type)) {
		Type *target_type = type;
		Type *elem_type = core_broadcastable_elem_type(type);
		if (is_type_union(elem_type) && !is_type_untyped_nil(operand->type)) {
			target_type = elem_type;
		}
		if (type == nullptr || is_type_any(type) ||
		    (is_type_any(elem_type) && !is_type_untyped_nil(operand->type) && !is_type_untyped_uninit(operand->type))) {
			if (type == nullptr && is_type_untyped_uninit(operand->type)) {
				String article = error_article(context_name); // Grab definite or indefinite article matching `context_name`, or "" if not found.

				error(operand->expr, "Use of --- in %.*s%.*s", LIT(article), LIT(context_name));
				operand->mode = Addressing_Invalid;
				return;
			}
			if (type == nullptr && is_type_untyped_nil(operand->type)) {
				String article = error_article(context_name); // Grab definite or indefinite article matching `context_name`, or "" if not found.

				error(operand->expr, "Use of untyped nil in %.*s%.*s", LIT(article), LIT(context_name));
				operand->mode = Addressing_Invalid;
				return;
			}
			target_type = default_type(operand->type);
			if (type != nullptr && !is_type_any(type)) {
				GB_ASSERT_MSG(is_type_typed(target_type), "%s", type_to_string(type));
			}
			add_type_info_type(c, type);
			add_type_info_type(c, target_type);
		}

		convert_to_typed(c, operand, target_type);
		if (operand->mode == Addressing_Invalid) {
			return;
		}
	}


	if (type == nullptr) {
		return;
	}
	if (type == t_invalid) {
		// NOTE(bill): the declaration of the destination has already been reported
		return;
	}

	// a bit_field field's width is on its entity, not its type
	if (c->bit_field_bit_size != 0 && operand->mode == Addressing_Constant && is_type_typed(operand->type)) {
		check_is_expressible(c, operand, type);
		if (operand->mode == Addressing_Invalid) {
			return;
		}
	}

	if (operand->mode == Addressing_ProcGroup) {
		bool good = false;
		if (type != nullptr && is_type_proc(type)) {
			Array<Entity *> procs = proc_group_entities(c, *operand);
			// NOTE(bill): These should be done
			for (Entity *e : procs) {
				Type *t = base_type(e->type);
				if (t == t_invalid) {
					continue;
				}
				Operand x = {};
				x.mode = Addressing_Value;
				x.type = t;
				if (check_is_assignable_to(c, &x, type)) {
					if (operand->expr->kind == Ast_SelectorExpr) {
						add_entity_use(c, operand->expr->SelectorExpr.selector, e);
					} else {
						add_entity_use(c, operand->expr, e);
					}
					good = true;
					break;
				}
			}
		}

		if (!good) {
			gbString expr_str    = expr_to_string(operand->expr);
			gbString op_type_str = type_to_string(operand->type);
			gbString type_str    = type_to_string(type);

			defer (gb_string_free(type_str));
			defer (gb_string_free(op_type_str));
			defer (gb_string_free(expr_str));

			String article = error_article(context_name); // Grab definite or indefinite article matching `context_name`, or "" if not found.

			// TODO(bill): is this a good enough error message?
			error(operand->expr,
			      "Cannot assign overloaded procedure group '%s' to '%s' in %.*s%.*s",
			      expr_str,
			      op_type_str,
			      LIT(article),
			      LIT(context_name));
			operand->mode = Addressing_Invalid;
		}

		convert_to_typed(c, operand, type);
		return;
	}

	if (check_is_assignable_to(c, operand, type)) {
		if (operand->mode == Addressing_Constant && type_conversion_is_variant(type, operand->type)) {
			// NOTE(bill): : never re-check the expression because a procedure literal within it would have its body checked twice
			operand->value.variant_type = operand->type;
			add_type_and_value(c, operand->expr, operand->mode, operand->type, operand->value);
			operand->value = exact_value_variant(operand->expr);
		}
		if (operand->mode == Addressing_Type && is_type_typeid(type)) {
		 	add_type_info_type(c, operand->type);
			add_type_and_value(c, operand->expr, Addressing_Value, type, exact_value_typeid(operand->type));
		}
	} else {
		gbString expr_str    = expr_to_string(operand->expr);
		gbString op_type_str = type_to_string(operand->type);
		gbString type_str    = type_to_string(type);

		defer (gb_string_free(type_str));
		defer (gb_string_free(op_type_str));
		defer (gb_string_free(expr_str));

		String article = error_article(context_name); // Grab definite or indefinite article matching `context_name`, or "" if not found.

		switch (operand->mode) {
		case Addressing_Builtin:
			error(operand->expr,
			      "Cannot assign built-in procedure '%s' to %.*s%.*s",
			      expr_str,
			      LIT(article),
			      LIT(context_name));
			break;
		case Addressing_Type:
			if (is_type_polymorphic(operand->type)) {
				error(operand->expr,
				      "Cannot assign '%s', a polymorphic type, to %.*s%.*s",
				      op_type_str,
				      LIT(article),
				      LIT(context_name));
			} else {
				ERROR_BLOCK();
				error(operand->expr,
				      "Cannot assign '%s', a type, to %.*s%.*s",
				      op_type_str,
				      LIT(article),
				      LIT(context_name));
				if (type && are_types_identical(type, t_any)) {
					error_line("\tSuggestion: 'typeid_of(%s)'", expr_str);
				}
			}
			break;
		default:
			// TODO(bill): is this a good enough error message?
			{
				gbString op_type_extra = gb_string_make(heap_allocator(), "");
				gbString type_extra = gb_string_make(heap_allocator(), "");
				defer (gb_string_free(op_type_extra));
				defer (gb_string_free(type_extra));

				isize on = gb_string_length(op_type_str);
				isize tn = gb_string_length(type_str);
				if (on == tn && gb_strncmp(op_type_str, type_str, on) == 0) {
					AstPackage *op_pkg = get_package_of_type(operand->type);
					AstPackage *type_pkg = get_package_of_type(type);
					if (op_pkg != nullptr) {
						op_type_extra = gb_string_append_fmt(op_type_extra, " (package %.*s)", LIT(op_pkg->name));
					}
					if (type_pkg != nullptr) {
						type_extra = gb_string_append_fmt(type_extra, " (package %.*s)", LIT(type_pkg->name));
					}
				}

				ERROR_BLOCK();
				error(operand->expr,
				      "Cannot assign value '%s' of type '%s%s' to '%s%s' in %.*s%.*s",
				      expr_str,
				      op_type_str, op_type_extra,
				      type_str, type_extra,
				      LIT(article),
				      LIT(context_name));
				check_assignment_error_suggestion(c, operand, type);

				Type *src = base_type(operand->type);
				Type *dst = base_type(type);
				if (context_name == "procedure argument") {
					if (is_type_slice(src) && are_types_identical(src->Slice.elem, dst)) {
						gbString a = expr_to_string(operand->expr);
						error_line("\tSuggestion: Did you mean to pass the slice into the variadic parameter with ..%s?\n", a);
						gb_string_free(a);
					}
				} else if (context_name == "bit_set 'in'") {
					if (is_type_bit_set(operand->type)) {
						error_line("\tSuggestion: Prefer <= if you want a superset\n");
					}
				}
				if (src->kind == dst->kind && src->kind == Type_Proc) {
					Type *x = src;
					Type *y = dst;
					bool same_inputs  = are_types_identical_internal(x->Proc.params,  y->Proc.params,  false);
					bool same_outputs = are_types_identical_internal(x->Proc.results, y->Proc.results, false);
					if (same_inputs && same_outputs &&
					    x->Proc.calling_convention != y->Proc.calling_convention) {
				    		gbString s_expected = type_to_string(y);
				    		gbString s_got = type_to_string(x);

						error_line("\tNote: The calling conventions differ between the procedure signature types\n");
						error_line("\t      Expected \"%s\", got \"%s\"\n",
						           proc_calling_convention_strings[y->Proc.calling_convention],
						           proc_calling_convention_strings[x->Proc.calling_convention]);
						error_line("\t      Expected: %s\n", s_expected);
						error_line("\t      Got:      %s\n", s_got);
						gb_string_free(s_got);
						gb_string_free(s_expected);
					} else if (same_inputs && same_outputs &&
						x->Proc.diverging != y->Proc.diverging) {

						gbString s_expected = type_to_string(y);
						if (y->Proc.diverging) {
							s_expected = gb_string_appendc(s_expected, " -> !");
						}

						gbString s_got = type_to_string(x);
						if (x->Proc.diverging) {
							s_got = gb_string_appendc(s_got, " -> !");
						}

						error_line("\tNote: One of the procedures is diverging while the other isn't\n");
						error_line("\t      Expected: %s\n", s_expected);
						error_line("\t      Got:      %s\n", s_got);
						gb_string_free(s_got);
						gb_string_free(s_expected);
					} else if (same_inputs && !same_outputs) {
						gbString s_expected = type_to_string(y->Proc.results);
						gbString s_got = type_to_string(x->Proc.results);
						error_line("\tNote: The return types differ between the procedure signature types\n");
						error_line("\t      Expected: %s\n", s_expected);
						error_line("\t      Got:      %s\n", s_got);
						gb_string_free(s_got);
						gb_string_free(s_expected);
					} else if (!same_inputs && same_outputs) {
						gbString s_expected = type_to_string(y->Proc.params);
						gbString s_got = type_to_string(x->Proc.params);
						error_line("\tNote: The input parameter types differ between the procedure signature types\n");
						error_line("\t      Expected: %s\n", s_expected);
						error_line("\t      Got:      %s\n", s_got);
						gb_string_free(s_got);
						gb_string_free(s_expected);
					} else {
						gbString s_expected = type_to_string(y);
						gbString s_got = type_to_string(x);
						error_line("\tNote: The signature type do not match whatsoever\n");
						error_line("\t      Expected: %s\n", s_expected);
						error_line("\t      Got:      %s\n", s_got);
						gb_string_free(s_got);
						gb_string_free(s_expected);
					}
				}
			}
			break;
		}
		operand->mode = Addressing_Invalid;

		return;
	}
}

gb_internal bool polymorphic_assign_index(Type **gt_, i64 *dst_count, i64 source_count, bool modify_type) {
	Type *gt = *gt_;
	GB_ASSERT(gt->kind == Type_Generic);
	Entity *e = scope_lookup(gt->Generic.scope, gt->Generic.interned_name, 0);
	GB_ASSERT(e != nullptr);
	if (e->kind == Entity_TypeName) {
		*dst_count = source_count;

		if (modify_type) {
			*gt_ = nullptr;
			e->kind = Entity_Constant;
			e->Constant.value = exact_value_i64(source_count);
			e->type = t_untyped_integer;
		}
		return true;
	} else if (e->kind == Entity_Constant) {
		if (e->Constant.value.kind != ExactValue_Integer) {
			return false;
		}
		i64 count = big_int_to_i64(&e->Constant.value.value_integer);
		if (count != source_count) {
			return false;
		}
		*dst_count = source_count;
		if (modify_type) {
			*gt_ = nullptr;
		}
		return true;
	}
	return false;
}

gb_internal bool check_cycle(CheckerContext *c, Entity *curr, bool report) {
	if (curr->state != EntityState_InProgress) {
		return false;
	}
	for_array(i, *c->type_path) {
		Entity *prev = c->type_path->data[i];
		if (prev == curr) {
			if (report) {
				error(curr->token, "Illegal declaration cycle of `%.*s`", LIT(curr->token.string));
				for (isize j = i; j < c->type_path->count; j++) {
					Entity *curr = (*c->type_path)[j];
					error(curr->token, "\t%.*s refers to", LIT(curr->token.string));
				}
				error(curr->token, "\t%.*s", LIT(curr->token.string));
				curr->type = t_invalid;
			}
			return true;
		}
	}
	return false;
}

struct CIdentSuggestion {
	String name;
	String msg;
};

// NOTE(bill): this linear look-up table might be slow but because it's an error case, it should be fine
gb_internal CIdentSuggestion const c_ident_suggestions[] = {
	{str_lit("while"),     str_lit("'for'? Odin only has one loop construct: 'for'")},

	{str_lit("sizeof"),    str_lit("'size_of'?")},
	{str_lit("alignof"),   str_lit("'align_of'?")},
	{str_lit("offsetof"),  str_lit("'offset_of'?")},

	{str_lit("_Bool"),     str_lit("'bool'?")},

	{str_lit("char"),      str_lit("'u8', 'i8', or 'c.char' (which is part of 'core:c')?")},
	{str_lit("short"),     str_lit("'i16' or 'c.short' (which is part of 'core:c')?")},
	{str_lit("long"),      str_lit("'c.long' (which is part of 'core:c')?")},
	{str_lit("float"),     str_lit("'f32'?")},
	{str_lit("double"),    str_lit("'f64'?")},
	{str_lit("unsigned"),  str_lit("'c.uint' (which is part of 'core:c')?")},
	{str_lit("signed"),    str_lit("'c.int' (which is part of 'core:c')?")},

	{str_lit("size_t"),    str_lit("'uint', or 'c.size_t' (which is part of 'core:c')?")},
	{str_lit("ssize_t"),   str_lit("'int', or 'c.ssize_t' (which is part of 'core:c')?")},

	{str_lit("uintptr_t"), str_lit("'uintptr'?")},
	{str_lit("intptr_t"),  str_lit("'uintptr' or `int` or something else?")},
	{str_lit("ptrdiff_t"), str_lit("'int' or 'c.ptrdiff_t' (which is part of 'core:c')?")},
	{str_lit("intmax_t"),  str_lit("'c.intmax_t' (which is part of 'core:c')?")},
	{str_lit("uintmax_t"), str_lit("'c.uintmax_t' (which is part of 'core:c')?")},

	{str_lit("uint8_t"),   str_lit("'u8'?")},
	{str_lit("int8_t"),    str_lit("'i8'?")},
	{str_lit("uint16_t"),  str_lit("'u16'?")},
	{str_lit("int16_t"),   str_lit("'i16'?")},
	{str_lit("uint32_t"),  str_lit("'u32'?")},
	{str_lit("int32_t"),   str_lit("'i32'?")},
	{str_lit("uint64_t"),  str_lit("'u64'?")},
	{str_lit("int64_t"),   str_lit("'i64'?")},
	{str_lit("uint128_t"), str_lit("'u128'?")},
	{str_lit("int128_t"),  str_lit("'i128'?")},

	{str_lit("float32"),   str_lit("'f32'?")},
	{str_lit("float64"),   str_lit("'f64'?")},
	{str_lit("float32_t"), str_lit("'f32'?")},
	{str_lit("float64_t"), str_lit("'f64'?")},
};

gb_internal Entity *resolve_alias_entity(CheckerContext *c, Entity *e, Type *named_type) {
	if (e->kind == Entity_Constant && e->state == EntityState_Unresolved) {
		check_entity_decl(c, e, nullptr, named_type);
	}
	return entity_alias_target(e);
}

gb_thread_local Array<Entity *> in_progress_alias_expansions;

gb_internal Type *check_in_progress_type_alias(CheckerContext *c, Entity *e) {
	for (Entity *other : in_progress_alias_expansions) {
		if (other == e) {
			// NOTE(bill): an alias-only cycle, which it is to be left to the usual error
			return nullptr;
		}
	}
	DeclInfo *d = decl_info_of_entity(e);
	if (d == nullptr || d->init_expr == nullptr) {
		return nullptr;
	}

	CheckerContext nc = *c;
	nc.scope = d->scope;
	nc.decl  = d;
	nc.type_level = 0;
	nc.curr_proc_calling_convention = ProcCC_Contextless;

	if (in_progress_alias_expansions.allocator.proc == nullptr) {
		in_progress_alias_expansions = array_make<Entity *>(heap_allocator());
	}
	array_add(&in_progress_alias_expansions, e);
	Type *t = check_type(&nc, remove_type_alias_clutter(d->init_expr));
	array_pop(&in_progress_alias_expansions);
	return t;
}

// Whether `e` is a column of `#soa[dynamic; N]T` reached through `using` on a value, which is not addressable
gb_internal bool is_soa_inline_column_of_value(Entity *e) {
	if ((e->flags & EntityFlag_Using) == 0 || e->using_parent == nullptr) {
		return false;
	}
	if (!is_type_slice(e->type)) {
		return false;
	}
	Entity *parent = e->using_parent;
	if ((parent->flags & EntityFlag_Value) == 0 || is_type_pointer(parent->type)) {
		return false;
	}
	Type *soa = base_type(parent->type);
	return is_type_soa_struct(soa) && soa->Struct.soa_kind == StructSoa_FixedCapacityDynamic;
}

// Whether the variable `e` is an #soa element: the value of a for-in loop over an #soa array, or an #soa pointer
gb_internal bool is_soa_element_variable(Entity *e) {
	if (e == nullptr || e->kind != Entity_Variable) {
		return false;
	}
	if (is_type_soa_pointer(e->type)) {
		return true;
	}
	return (e->flags & EntityFlag_SoaPtrField) != 0 &&
	       e->Variable.for_loop_parent_type != nullptr &&
	       is_type_soa_struct(type_deref(e->Variable.for_loop_parent_type));
}

// Whether the operand `o` of `expr` is an #soa element, or a `#soa_split` field's value in one, spread over columns
gb_internal bool is_soa_element_operand(Operand const *o, Ast *expr) {
	expr = unparen_expr(expr);
	if (o->mode == Addressing_SoaVariable) {
		// NOTE(bill): a lane, `soa[i][j]`, is in a single column
		return !(expr->kind == Ast_IndexExpr && is_type_array(type_of_expr(expr->IndexExpr.expr)));
	}
	return is_type_soa_pointer(o->type) || is_soa_element_variable(entity_of_node(expr));
}

// Whether `e`, reached through `using` on an #soa element, is a `#soa_split` field's value
gb_internal bool is_soa_split_using_variable(Entity *e) {
	Entity *parent = e->using_parent;
	return (e->flags & EntityFlag_Using) != 0 &&
	       is_soa_element_variable(parent) &&
	       is_soa_split_selection(type_deref(parent->type), lookup_field(parent->type, entity_interned_name(e), false));
}

gb_internal void error_soa_column_not_addressable(Operand *o, Ast *node) {
	gbString str = expr_to_string(node);
	error(node, "Cannot take the column '%s' of an #soa array, value is not addressable", str);
	gb_string_free(str);
	o->mode = Addressing_Invalid;
	o->type = t_invalid;
}

gb_internal Entity *check_ident(CheckerContext *c, Operand *o, Ast *n, Type *named_type, Type *type_hint, bool allow_import_name) {
	GB_ASSERT(n->kind == Ast_Ident);
	o->mode = Addressing_Invalid;
	o->expr = n;
	auto name = n->Ident.token.string;

	Entity *e = scope_lookup(c->scope, n->Ident.interned, n->Ident.hash);
	if (e == nullptr) {
		if (is_blank_ident(name)) {
			error(n, "'_' cannot be used as a value");
		} else {
			ERROR_BLOCK();
			error(n, "Undeclared name: %.*s", LIT(name));

			// NOTE(bill): Loads of checks for C programmers

			for (CIdentSuggestion const &suggestion : c_ident_suggestions) {
				if (name == suggestion.name) {
					error_line("\tSuggestion: Did you mean %.*s\n", LIT(suggestion.msg));
				}
			}
		}
		o->type = t_invalid;
		o->mode = Addressing_Invalid;
		if (named_type != nullptr) {
			set_base_type(named_type, t_invalid);
		}
		return nullptr;
	}

	GB_ASSERT((e->flags & EntityFlag_Overridden) == 0);

	if (e->parent_proc_decl != nullptr &&
	    e->parent_proc_decl != c->curr_proc_decl) {
		if (e->kind == Entity_Variable) {
			Entity *root = e;
			while (root->using_parent != nullptr && root->using_parent->kind == Entity_Variable) {
				root = root->using_parent;
			}
			if ((root->flags & EntityFlag_Static) == 0) {
				error(n, "Nested procedures do not capture its parent's variables: %.*s", LIT(name));
				return nullptr;
			}
		} else if (e->kind == Entity_Label) {
			error(n, "Nested procedures do not capture its parent's labels: %.*s", LIT(name));
			return nullptr;
		}
	}

	e = resolve_alias_entity(c, e, named_type);

	if (e->kind == Entity_ProcGroup) {
		auto *pge = &e->ProcGroup;

		DeclInfo *d = decl_info_of_entity(e);
		check_entity_decl(c, e, d, nullptr);


		Array<Entity *> procs = pge->entities;
		bool skip = false;

		if (type_hint != nullptr && is_type_proc(type_hint)) {
			// NOTE(bill): These should be done
			for (Entity *proc : procs) {
				Type *t = base_type(proc->type);
				if (t == t_invalid) {
					continue;
				}
				Operand x = {};
				x.mode = Addressing_Value;
				x.type = t;
				if (check_is_assignable_to(c, &x, type_hint)) {
					e = proc;
					add_entity_use(c, n, e);
					skip = true;
					break;
				}
			}
		}

		if (!skip) {
			o->mode       = Addressing_ProcGroup;
			o->type       = t_invalid;
			o->proc_group = e;
			return nullptr;
		}
	}

	add_entity_use(c, n, e);
	if (e->state == EntityState_Unresolved) {
		check_entity_decl(c, e, nullptr, named_type);
	} else {
		wait_for_entity(e);
	}
	switch (e->kind) {
	case Entity_Constant:
	case Entity_Variable:
	case Entity_TypeName:
		if (check_cycle(c, e, true)) {
			o->type = t_invalid;
			return e;
		}
		break;
	}
	if (e->type == nullptr) {
		// TODO(bill): Which is correct? return or compiler_error?
		// compiler_error("How did this happen? type: %s; identifier: %.*s\n", type_to_string(e->type), LIT(name));
		return nullptr;
	}

	e->flags |= EntityFlag_Used;

	Type *type = e->type;

	o->type = type;

	switch (e->kind) {
	case Entity_Constant:
		if (type == t_invalid) {
			o->type = t_invalid;
			return e;
		}
		o->value = e->Constant.value;
		if (o->value.kind == ExactValue_Invalid) {
			return e;
		}
		if (o->value.kind == ExactValue_Procedure) {
			Entity *proc = strip_entity_wrapping(o->value.value_procedure);
			if (proc != nullptr) {
				o->mode = Addressing_Value;
				o->type = proc->type;
				return proc;
			}
		}
		o->mode = Addressing_Constant;
		break;

	case Entity_Variable:
		if ((e->flags & EntityFlag_CVarArg) && !c->allow_c_vararg_param) {
			ERROR_BLOCK();
			error(o->expr, "'#c_vararg' parameter '%.*s' cannot be used directly", LIT(name));
			error_line("\tSuggestion: use c_va_start to convert C varargs to c_va_list\n");
			o->mode = Addressing_Invalid;
			o->type = t_invalid;
			return e;
		}
		e->flags |= EntityFlag_Used;
		if (type == t_invalid) {
			o->type = t_invalid;
			return e;
		}
		o->mode = Addressing_Variable;
		if (e->flags & EntityFlag_Value) {
			o->mode = Addressing_Value;
		}
		if (is_soa_inline_column_of_value(e)) {
			error_soa_column_not_addressable(o, n);
		} else if (o->mode == Addressing_Variable && is_soa_split_using_variable(e)) {
			o->mode = Addressing_SoaVariable;
		}
		break;

	case Entity_Procedure:
		o->mode = Addressing_Value;
		o->value = exact_value_procedure(n);
		break;

	case Entity_Builtin:
		o->builtin_id = cast(BuiltinProcId)e->Builtin.id;
		o->mode = Addressing_Builtin;
		break;

	case Entity_TypeName:
		o->mode = Addressing_Type;
		if (check_cycle(c, e, true)) {
			o->type = t_invalid;
		}
		if (o->type != nullptr && o->type->kind == Type_Named && o->type->Named.type_name->TypeName.is_type_alias) {
			Type *bt = base_type(o->type);
			if (bt == nullptr && e->state == EntityState_InProgress) {
				bt = check_in_progress_type_alias(c, e);
			}
			if (bt != nullptr && bt->kind != Type_Struct) {
				if (bt->kind == Type_Union) {
					o->type = base_named_type(o->type);
				} else {
					o->type = bt;
				}
			}
		}
		break;

	case Entity_ImportName:
		if (!allow_import_name) {
			error(n, "Use of import name '%.*s' not in the form of 'x.y'", LIT(name));
		}
		return e;
	case Entity_LibraryName:
		if (!allow_import_name) {
			error(n, "Use of library '%.*s' not in foreign block", LIT(name));
		}
		return e;

	case Entity_Label:
		o->mode = Addressing_NoValue;
		break;

	case Entity_Nil:
		o->mode = Addressing_Value;
		break;

	case Entity_AsmTemplate:
		if (c->asm_template_hint != n) {
			error(n, "'asm' templates must either be defined as a declaration or within a procedure call directly");
			o->mode = Addressing_Invalid;
			o->type = t_invalid;
			return e;
		}
		o->mode = Addressing_Value;
		break;

	default:
		compiler_error("Unknown EntityKind %.*s", LIT(entity_strings[e->kind]));
		break;
	}

	return e;
}


gb_internal bool check_unary_op(CheckerContext *c, Operand *o, Token op) {
	if (o->type == nullptr) {
		gbString str = expr_to_string(o->expr);
		error(o->expr, "Expression has no value '%s'", str);
		gb_string_free(str);
		return false;
	}
	if (o->mode == Addressing_Type) {
		gbString str = type_to_string(o->type);
		error(o->expr, "Expected an expression for operator '%.*s', got type '%s'", LIT(op.string), str);
		gb_string_free(str);
		return false;
	}

	Type *type = base_type(core_array_type(o->type));
	gbString str = nullptr;
	switch (op.kind) {
	case Token_Add:
	case Token_Sub:
		if (!is_type_numeric(type)) {
			str = expr_to_string(o->expr);
			error(op, "Operator '%.*s' is not allowed with '%s'", LIT(op.string), str);
			gb_string_free(str);
		}
		break;

	case Token_Xor:
		if (!is_type_integer(type) && !is_type_boolean(type) && !is_type_bit_set(type)) {
			error(op, "Operator '%.*s' is only allowed with integers, booleans, or bit sets", LIT(op.string));
		}
		break;

	case Token_Not:
		if (!is_type_boolean(type) || is_type_array_like(o->type)) {
			ERROR_BLOCK();
			error(op, "Operator '%.*s' is only allowed on boolean expressions", LIT(op.string));
			if (is_type_integer(type)) {
				str = expr_to_string(o->expr);
				error_line("\tSuggestion: Did you mean to do one of the following?\n");
				error_line("\t\t'%s == 0'?\n", str);
				error_line("\t\tUse of the bitwise not operator '~'?\n");
				gb_string_free(str);
			}
		} else {
			o->type = t_untyped_bool;
		}
		break;

	case Token_Mul:
		{
			ERROR_BLOCK();
			error(op, "Operator '%.*s' is not a valid unary operator in Odin", LIT(op.string));
			if (is_type_pointer(o->type)) {
				str = expr_to_string(o->expr);
				error_line("\tSuggestion: Did you mean '%s^'?\n", str);
				o->type = type_deref(o->type);
			} else if (is_type_multi_pointer(o->type)) {
				str = expr_to_string(o->expr);
				error_line("\tSuggestion: The value is a multi-pointer, did you mean '%s[0]'?\n", str);
				o->type = type_deref(o->type, true);
			}
		}
		break;
	default:
		error(op, "Unknown operator '%.*s'", LIT(op.string));
		return false;
	}

	return true;
}

gb_internal bool check_binary_op(CheckerContext *c, Operand *o, Token op) {
	Type *main_type = o->type;

	Type *type = base_type(core_array_type(main_type));
	Type *ct = core_type(type);

	switch (op.kind) {
	case Token_Sub:
	case Token_SubEq:
		if (is_type_bit_set(type)) {
			return true;
		} else if (!is_type_numeric(type)) {
			error(op, "Operator '%.*s' is only allowed with numeric expressions", LIT(op.string));
			return false;
		}
		break;

	case Token_Quo:
	case Token_QuoEq:
		if (is_type_matrix(main_type)) {
			error(op, "Operator '%.*s' is not allowed with matrix types", LIT(op.string));
			return false;
		} else if (is_type_simd_vector(main_type) && is_type_integer(type)) {
			error(op, "Operator '%.*s' is not allowed with #simd types with integer elements", LIT(op.string));
			return false;
		}
		/*fallthrough*/
	case Token_Mul:
	case Token_MulEq:
		if (is_type_bit_set(type)) {
			error(op, "Operator '%.*s' is not allowed with bit sets", LIT(op.string));
			return false;
		}
	case Token_AddEq:
		if (is_type_bit_set(type)) {
			return true;
		} else if (!is_type_numeric(type)) {
			error(op, "Operator '%.*s' is only allowed with numeric expressions", LIT(op.string));
			return false;
		}
		break;

	case Token_Add:
		if (is_type_string(type)) {
			if (o->mode == Addressing_Constant) {
				return true;
			}
			error(op, "String concatenation is only allowed with constant strings");
			return false;
		} else if (is_type_bit_set(type)) {
			return true;
		} else if (!is_type_numeric(type)) {
			error(op, "Operator '%.*s' is only allowed with numeric expressions", LIT(op.string));
			return false;
		}
		break;

	case Token_And:
	case Token_Or:
	case Token_AndEq:
	case Token_OrEq:
	case Token_Xor:
	case Token_XorEq:
		if (!is_type_integer(ct) && !is_type_boolean(ct) && !is_type_bit_set(ct)) {
			error(op, "Operator '%.*s' is only allowed with integers, booleans, or bit sets", LIT(op.string));
			return false;
		}
		break;

	case Token_Mod:
	case Token_ModMod:
	case Token_ModEq:
	case Token_ModModEq:
		if (is_type_matrix(main_type)) {
			error(op, "Operator '%.*s' is not allowed with matrix types", LIT(op.string));
			return false;
		}
		if (!is_type_integer(type)) {
			error(op, "Operator '%.*s' is only allowed with integers", LIT(op.string));
			return false;
		} else if (is_type_simd_vector(main_type)) {
			error(op, "Operator '%.*s' is not allowed with #simd types with integer elements", LIT(op.string));
			return false;
		}
		break;

	case Token_AndNot:
	case Token_AndNotEq:
		if (!is_type_integer(ct) && !is_type_bit_set(ct)) {
			error(op, "Operator '%.*s' is only allowed with integers and bit sets", LIT(op.string));
			return false;
		}
		break;

	case Token_CmpAnd:
	case Token_CmpOr:
	case Token_CmpAndEq:
	case Token_CmpOrEq:
		if (!is_type_boolean(type)) {
			error(op, "Operator '%.*s' is only allowed with boolean expressions", LIT(op.string));
			return false;
		}
		break;

	default:
		error(op, "Unknown operator '%.*s'", LIT(op.string));
		return false;
	}

	return true;

}

gb_internal bool check_update_float_precision(ExactValue *value, Type *type) {
	type = core_type(type);
	if (type->kind != Type_Basic) {
		return false;
	}

	switch (type->Basic.kind) {
	case Basic_f16:
	case Basic_f16le:
	case Basic_f16be:
		// TODO(bill): This is not technically correct for 16-bit floats, but it will be better than before
		/*fallthrough*/
	case Basic_f32:
	case Basic_f32le:
	case Basic_f32be:
		{
			f64 x_64 = exact_value_to_f64(*value);
			f32 x_32 = f64_to_f32(x_64);
			if (f32_to_f64(x_32) != x_64) {
				// make sure there IS precision loss
				*value = exact_value_float(f32_to_f64(x_32));
				return true;
			}
		}
		break;
	}

	return false;
}


gb_internal ExactValue exact_value_round_component_to_float(ExactValue comp, int mantissa_bits, int ebias) {
	switch (comp.kind) {
	case ExactValue_Rational:
		return exact_value_float(big_rat_to_float(&comp.value_rational->num, &comp.value_rational->den, mantissa_bits, ebias));
	case ExactValue_Integer: {
		ExactValue r = exact_value_rational_from_integer(&comp.value_integer);
		return exact_value_float(big_rat_to_float(&r.value_rational->num, &r.value_rational->den, mantissa_bits, ebias));
	}
	}
	return exact_value_to_float(comp);
}

gb_internal void complex_quaternion_element_float_format(Type *type, int *mantissa_bits, int *ebias) {
	*mantissa_bits = 52;
	*ebias         = 1023;
	switch (type->Basic.kind) {
	case Basic_complex32:
	case Basic_quaternion64:
		*mantissa_bits = 10;
		*ebias         = 15;
		break;
	case Basic_complex64:
	case Basic_quaternion128:
		*mantissa_bits = 23;
		*ebias         = 127;
		break;
	}
}

gb_internal bool exact_value_component_overflows_float(ExactValue comp, int mantissa_bits, int ebias) {
	if (comp.kind != ExactValue_Integer && comp.kind != ExactValue_Rational) {
		return false;
	}
	ExactValue r = exact_value_round_component_to_float(comp, mantissa_bits, ebias);
	return isinf(r.value_float) || isnan(r.value_float);
}

gb_internal bool check_representable_as_constant(CheckerContext *c, ExactValue in_value, Type *type, ExactValue *out_value) {
	if (in_value.kind == ExactValue_Invalid) {
		// NOTE(bill): There's already been an error
		return true;
	}

	type = core_type(type);
	i64 count = 0;
	i64 index_offset = 0;
	Type *elem_type = nullptr;
	if (in_value.kind != ExactValue_Compound) {
		elem_type = constant_aggregate_elem_type(type, &count, &index_offset);
	}
	if (type == t_invalid) {
		return false;
	} else if (elem_type != nullptr) {
		return check_representable_as_constant(c, in_value, elem_type, out_value);
	} else if (is_type_boolean(type)) {
		return in_value.kind == ExactValue_Bool;
	} else if (is_type_string(type)) {
		if (in_value.kind == ExactValue_String16) {
			return is_type_string16(type) || is_type_cstring16(type);
		}
		if (in_value.kind != ExactValue_String) {
			return false;
		}
		// NOTE: a UTF-8 constant has to be re-expressed in UTF-16, otherwise its length and
		// indices stay those of the UTF-8 encoding
		if (is_type_string16(type) || is_type_cstring16(type)) {
			if (out_value) *out_value = exact_value_string16(string_to_string16(permanent_allocator(), in_value.value_string));
		}
		return true;
	} else if (is_type_integer(type) || is_type_rune(type)) {
		ExactValue v = exact_value_to_integer(in_value);
		if (v.kind != ExactValue_Integer) {
			return false;
		}
		if (out_value) *out_value = v;


		if (is_type_untyped(type)) {
			return true;
		}

		BigInt i = v.value_integer;

		i64 byte_size = type_size_of(type);
		BigInt umax;
		BigInt imin;
		BigInt imax;

		u64 umax_64 = 0;
		i64 imin_64 = 0;
		i64 imax_64 = 0;

		if (c->bit_field_bit_size > 0) {
			i64 bit_size = gb_min(cast(i64)(8*byte_size), cast(i64)c->bit_field_bit_size);

			big_int_from_u64(&umax, 1);
			big_int_from_i64(&imin, 1);
			big_int_from_i64(&imax, 1);

			BigInt bu = {};
			BigInt bi = {};
			big_int_from_i64(&bu, bit_size);
			big_int_from_i64(&bi, bit_size-1);

			big_int_shl_eq(&umax, &bu);
			mp_decr(&umax);

			big_int_shl_eq(&imin, &bi);
			big_int_neg(&imin, &imin);

			big_int_shl_eq(&imax, &bi);
			mp_decr(&imax);
		} else {
			if (byte_size <= 8) {
				umax_64 = unsigned_integer_maxs[byte_size];
				imin_64 = signed_integer_mins[byte_size];
				imax_64 = signed_integer_maxs[byte_size];
			} else {
				big_int_from_u64(&umax, 1);
				big_int_from_i64(&imin, 1);
				big_int_from_i64(&imax, 1);

				BigInt bi128 = {};
				BigInt bi127 = {};
				big_int_from_i64(&bi128, 128);
				big_int_from_i64(&bi127, 127);

				big_int_shl_eq(&umax, &bi128);
				mp_decr(&umax);

				big_int_shl_eq(&imin, &bi127);
				big_int_neg(&imin, &imin);

				big_int_shl_eq(&imax, &bi127);
				mp_decr(&imax);
			}
		}

		switch (type->Basic.kind) {
		case Basic_rune:
		case Basic_i8:
		case Basic_i16:
		case Basic_i32:
		case Basic_i64:
		case Basic_int:

		case Basic_i16le:
		case Basic_i32le:
		case Basic_i64le:
		case Basic_i16be:
		case Basic_i32be:
		case Basic_i64be:
			if (c->bit_field_bit_size == 0) {
				// NOTE: the check below is a magnitude test (mp_count_bits() <= 64),
				// big_int_to_i64 would wrap u64 max to -1 and pass for any signed type.
				// Compare magnitudes instead
				if (!big_int_can_be_represented_in_64_bits(&i)) {
					return false;
				}

				u64 mag = mp_get_mag_u64(&i);
				if (big_int_is_neg(&i)) {
					return mag <= cast(u64)-(imin_64+1) + 1; // |imin_64|, without overflowing i64
				}
				return mag <= cast(u64)imax_64;
			}
			/*fallthrough*/
		case Basic_i128le:
		case Basic_i128:
		case Basic_i128be:
			{
				// return imin <= i && i <= imax;
				int a = big_int_cmp(&imin, &i);
				int b = big_int_cmp(&i, &imax);
				return (a <= 0) && (b <= 0);
			}

		case Basic_u8:
		case Basic_u16:
		case Basic_u32:
		case Basic_u64:
		case Basic_uint:
		case Basic_uintptr:

		case Basic_u16le:
		case Basic_u32le:
		case Basic_u64le:
		case Basic_u16be:
		case Basic_u32be:
		case Basic_u64be:
			if (c->bit_field_bit_size == 0) {
				if (big_int_is_neg(&i)) {
					return false;
				}
				if (!big_int_can_be_represented_in_64_bits(&i)) {
					return false;
				}
				u64 val64 = big_int_to_u64(&i);

				return val64 <= umax_64;

			}
			/*fallthrough*/
		case Basic_u128:
		case Basic_u128le:
		case Basic_u128be:
			{
				// return 0ull <= i && i <= umax;
				int b = big_int_cmp(&i, &umax);
				return !i.sign && (b <= 0);
			}

		case Basic_UntypedInteger:
			return true;

		default: GB_PANIC("Compiler error: Unknown integer type!"); break;
		}
	} else if (is_type_float(type)) {
		ExactValue v;
		if (in_value.kind == ExactValue_Rational) {
			// Round the exact rational directly to the target format (single rounding, ties-to-even),
			// rather than rational -> f64 -> f16/f32 which would round twice.


			int mantissa_bits = 52;
			int ebias         = 1023;
			switch (type->Basic.kind) {
			case Basic_f16: case Basic_f16le: case Basic_f16be:
				mantissa_bits = 10;
				ebias         = 15;
				break;
			case Basic_f32: case Basic_f32le: case Basic_f32be:
				mantissa_bits = 23;
				ebias         = 127;
				break;
			}
			v = exact_value_float(big_rat_to_float(&in_value.value_rational->num, &in_value.value_rational->den, mantissa_bits, ebias));
		} else {
			v = exact_value_to_float(in_value);
			if (v.kind != ExactValue_Float) {
				return false;
			}
			check_update_float_precision(&v, type);
		}

		// An exact finite constant (integer or rational) that overflows the target float's range is not
		// representable by it; without this it would silently become +/-Inf (e.g. `x: f64 = 1.0e400`).
		if (in_value.kind == ExactValue_Integer || in_value.kind == ExactValue_Rational) {
			bool overflowed = isinf(v.value_float) || isnan(v.value_float);
			if (!overflowed) {
				switch (type->Basic.kind) {
				case Basic_f16:
				case Basic_f16le:
				case Basic_f16be:
					// `check_update_float_precision` only rounds `f16` to `f32` precision, so a value
					// that is finite as `f32` but out of range for `f16` must be caught explicitly.
					if (isinf(cast(f64)f16_to_f32(f32_to_f16(cast(f32)v.value_float)))) {
						overflowed = true;
					}
					break;
				}
			}
			if (overflowed) {
				// Leave `out_value` unset so the diagnostic reports the exact (finite) source value.
				return false;
			}
		}

		if (out_value) *out_value = v;

		switch (type->Basic.kind) {
		case Basic_f16:
		case Basic_f16le:
		case Basic_f16be:
			/*fallthrough*/
		case Basic_f32:
		case Basic_f32le:
		case Basic_f32be:
			return true;

		case Basic_f64:
		case Basic_f64le:
		case Basic_f64be:
			return true;

		case Basic_UntypedFloat:
			return true;

		default: GB_PANIC("Compiler error: Unknown float type!"); break;
		}
	} else if (is_type_complex(type)) {
		ExactValue v = exact_value_to_complex(in_value);
		if (v.kind != ExactValue_Complex) {
			return false;
		}

		switch (type->Basic.kind) {
		case Basic_complex32:
		case Basic_complex64:
		case Basic_complex128: {
			ExactValue real = exact_value_real(v);
			ExactValue imag = exact_value_imag(v);
			if (real.kind != ExactValue_Invalid &&
			    imag.kind != ExactValue_Invalid) {
				int mantissa_bits, ebias;
				complex_quaternion_element_float_format(type, &mantissa_bits, &ebias);
				// A finite component that overflows the element float is not representable (parity with
				// scalar floats). Leave out_value unset so the diagnostic reports the source value.
				if (exact_value_component_overflows_float(real, mantissa_bits, ebias) ||
				    exact_value_component_overflows_float(imag, mantissa_bits, ebias)) {
					return false;
				}
				if (out_value) *out_value = exact_value_complex_ev(
					exact_value_round_component_to_float(real, mantissa_bits, ebias),
					exact_value_round_component_to_float(imag, mantissa_bits, ebias));
				return true;
			}
			break;
		}
		case Basic_UntypedComplex:
			return true;

		default: GB_PANIC("Compiler error: Unknown complex type!"); break;
		}

		return false;
	} else if (is_type_quaternion(type)) {
		ExactValue v = exact_value_to_quaternion(in_value);
		if (v.kind != ExactValue_Quaternion) {
			return false;
		}

		switch (type->Basic.kind) {
		case Basic_quaternion64:
		case Basic_quaternion128:
		case Basic_quaternion256: {
			ExactValue real = exact_value_real(v);
			ExactValue imag = exact_value_imag(v);
			ExactValue jmag = exact_value_jmag(v);
			ExactValue kmag = exact_value_kmag(v);
			if (real.kind != ExactValue_Invalid &&
			    imag.kind != ExactValue_Invalid) {
				int mantissa_bits, ebias;
				complex_quaternion_element_float_format(type, &mantissa_bits, &ebias);
				// A finite component that overflows the element float is not representable (parity with
				// scalar floats). Leave out_value unset so the diagnostic reports the source value.
				if (exact_value_component_overflows_float(real, mantissa_bits, ebias) ||
				    exact_value_component_overflows_float(imag, mantissa_bits, ebias) ||
				    exact_value_component_overflows_float(jmag, mantissa_bits, ebias) ||
				    exact_value_component_overflows_float(kmag, mantissa_bits, ebias)) {
					return false;
				}
				if (out_value) *out_value = exact_value_quaternion_ev(
					exact_value_round_component_to_float(real, mantissa_bits, ebias),
					exact_value_round_component_to_float(imag, mantissa_bits, ebias),
					exact_value_round_component_to_float(jmag, mantissa_bits, ebias),
					exact_value_round_component_to_float(kmag, mantissa_bits, ebias));
				return true;
			}
			break;
		}
		case Basic_UntypedComplex:
			if (out_value) *out_value = exact_value_to_quaternion(*out_value);
			return true;
		case Basic_UntypedQuaternion:
			return true;

		default: GB_PANIC("Compiler error: Unknown complex type!"); break;
		}

		return false;
	} else if (is_type_pointer(type)) {
		if (in_value.kind == ExactValue_Pointer) {
			return true;
		}
		if (in_value.kind == ExactValue_Integer) {
			return false;
			// return true;
		}
		if (in_value.kind == ExactValue_String) {
			return false;
		}
		if (in_value.kind == ExactValue_String16) {
			return false;
		}
		if (out_value) *out_value = in_value;
	} else if (is_type_bit_set(type)) {
		if (in_value.kind == ExactValue_Integer) {
			return true;
		}
	} else if (is_type_typeid(type)) {

		if (in_value.kind == ExactValue_Compound) {
			ast_node(cl, CompoundLit, in_value.value_compound);
			if (cl->elems.count == 0) {
				in_value = exact_value_typeid(nullptr);
			} else {
				return false;
			}
		}
		if (in_value.kind == ExactValue_Typeid) {
			if (out_value) *out_value = in_value;
			return true;
		}
	}

	return false;
}


gb_internal bool check_integer_exceed_suggestion(CheckerContext *c, Operand *o, Type *type, i64 max_bit_size=0) {
	if (is_type_integer(type) && o->value.kind == ExactValue_Integer) {
		gbString b = type_to_string(type);
		defer (gb_string_free(b));

		if (is_type_enum(o->type)) {
			if (check_is_castable_to(c, o, type)) {
				gbString ot = type_to_string(o->type);
				error_line("\tSuggestion: Try casting the '%s' expression to '%s'", ot, b);
				gb_string_free(ot);
			}
			return true;
		}


		i64 sz = type_size_of(type);
		i64 bit_size = 8*sz;
		bool size_changed = false;
		if (max_bit_size > 0) {
			size_changed = (bit_size != max_bit_size);
			bit_size = gb_min(bit_size, max_bit_size);
		}
		BigInt *bi = &o->value.value_integer;
		if (is_type_unsigned(type)) {
			BigInt one = big_int_make_u64(1);
			BigInt max_size = big_int_make_u64(1);
			BigInt bits = big_int_make_i64(bit_size);
			big_int_shl_eq(&max_size, &bits);
			big_int_sub_eq(&max_size, &one);

			if (big_int_is_neg(bi)) {
				error_line("\tA negative value cannot be represented by the unsigned integer type '%s'\n", b);
				BigInt dst = {};
				big_int_neg(&dst, bi);
				if (big_int_cmp(&dst, &max_size) < 0) {
					big_int_sub_eq(&dst, &one);
					String dst_str = big_int_to_string(temporary_allocator(), &dst);
					gbString t = type_to_string(type);
					error_line("\tSuggestion: ~%s(%.*s)\n", t, LIT(dst_str));
					gb_string_free(t);
				}
			} else {
				String max_size_str = big_int_to_string(temporary_allocator(), &max_size);

				if (size_changed) {
					error_line("\tThe maximum value that can be represented with that bit_field's field of '%s | %lld' is '%.*s'\n", b, cast(long long)bit_size, LIT(max_size_str));
				} else {
					error_line("\tThe maximum value that can be represented by '%s' is '%.*s'\n", b, LIT(max_size_str));
				}
			}
		} else {
			BigInt zero = big_int_make_u64(0);
			BigInt one = big_int_make_u64(1);
			BigInt max_size = big_int_make_u64(1);
			BigInt bits = big_int_make_i64(bit_size - 1);
			big_int_shl_eq(&max_size, &bits);

			String max_size_str = {};
			if (big_int_is_neg(bi)) {
				big_int_neg(&max_size, &max_size);
				max_size_str = big_int_to_string(temporary_allocator(), &max_size);
			} else {
				big_int_sub_eq(&max_size, &one);
				max_size_str = big_int_to_string(temporary_allocator(), &max_size);
			}

			if (size_changed) {
				error_line("\tThe maximum value that can be represented with that bit_field's field of '%s | %lld' is '%.*s'\n", b, cast(long long)bit_size, LIT(max_size_str));
			} else {
				error_line("\tThe maximum value that can be represented by '%s' is '%.*s'\n", b, LIT(max_size_str));
			}
		}


		return true;
	}
	return false;
}

// Returns how the empty value of `type` should be spelled when a numeric zero was written,
// or nullptr if there is nothing worth suggesting.
gb_internal char const *zero_value_suggestion(Operand *o, Type *type) {
	if (o->value.kind != ExactValue_Integer && o->value.kind != ExactValue_Float && o->value.kind != ExactValue_Rational) {
		return nullptr;
	}
	if (!is_exact_value_zero(o->value)) {
		return nullptr;
	}
	return type_zero_value_string(type);
}

gb_internal void check_assignment_error_suggestion(CheckerContext *c, Operand *o, Type *type, i64 max_bit_size) {
	gbString a = expr_to_string(o->expr);
	gbString b = type_to_string(type);
	defer(
		gb_string_free(b);
		gb_string_free(a);
	);

	Type *src = base_type(o->type);
	Type *dst = base_type(type);

	if (is_type_array(src) && is_type_slice(dst)) {
		Type *s = src->Array.elem;
		Type *d = dst->Slice.elem;
		if (are_types_identical(s, d)) {
			error_line("\tSuggestion: The array expression may be sliced with %s[:]\n", a);
		}
	} else if (is_type_dynamic_array(src) && is_type_slice(dst)) {
		Type *s = src->DynamicArray.elem;
		Type *d = dst->Slice.elem;
		if (are_types_identical(s, d)) {
			error_line("\tSuggestion: The dynamic array expression may be sliced with %s[:]\n", a);
		}
	}else if (are_types_identical(src, dst) && !are_types_identical(o->type, type)) {
		error_line("\tSuggestion: The expression may be directly casted to type %s\n", b);
	} else if (are_types_identical(src, t_string) && is_type_u8_slice(dst)) {
		error_line("\tSuggestion: A string may be transmuted to %s\n", b);
		error_line("\t            This is an UNSAFE operation as string data is assumed to be immutable,\n");
		error_line("\t            whereas slices in general are assumed to be mutable.\n");
	} else if (is_type_u8_slice(src) && are_types_identical(dst, t_string) && o->mode != Addressing_Constant) {
		error_line("\tSuggestion: The expression may be casted to %s\n", b);
	} else if (check_integer_exceed_suggestion(c, o, type, max_bit_size)) {
		return;
	} else if (is_expr_inferred_fixed_array(c->type_hint_expr) && is_type_array_like(type) && is_type_array_like(o->type)) {
		gbString s = expr_to_string(c->type_hint_expr);
		error_line("\tSuggestion: Make sure that `%s` is attached to the compound literal directly\n", s);
		gb_string_free(s);
	} else if (is_type_pointer(type) &&
	           o->mode == Addressing_Variable &&
	           are_types_identical(type_deref(type), o->type)) {
		gbString s = expr_to_string(o->expr);
		error_line("\tSuggestion: Did you mean `&%s`\n", s);
		gb_string_free(s);
	} else if (is_type_pointer(o->type) &&
	           are_types_identical(type_deref(o->type), type)) {
		gbString s = expr_to_string(o->expr);
		if (s[0] == '&') error_line("\tSuggestion: Did you mean `%s`\n", &s[1]);
		else error_line("\tSuggestion: Did you mean `%s^`\n", s);
		gb_string_free(s);
	}
}

gb_internal void check_cast_error_suggestion(CheckerContext *c, Operand *o, Type *type) {
	gbString a = expr_to_string(o->expr);
	gbString b = type_to_string(type);
	defer(
		gb_string_free(b);
		gb_string_free(a);
	);

	Type *src = base_type(o->type);
	Type *dst = base_type(type);

	if (is_type_proc(src) && is_type_polymorphic(src)) {
		if (is_type_proc(dst)) {
			error_line("\tNote: the polymorphic procedure cannot be specialized to this procedure type\n");
		} else {
			error_line("\tNote: a polymorphic procedure has no value until it is specialized, e.g. by assigning it to a concrete procedure type\n");
		}
	} else if (is_type_array(src) && is_type_slice(dst)) {
		Type *s = src->Array.elem;
		Type *d = dst->Slice.elem;
		if (are_types_identical(s, d)) {
			error_line("\tSuggestion: the array expression may be sliced with %s[:]\n", a);
		}
	} else if (is_type_pointer(o->type) && is_type_integer(type)) {
		if (is_type_uintptr(type)) {
			error_line("\tSuggestion: a pointer may be directly casted to %s\n", b);
		} else {
			error_line("\tSuggestion: for a pointer to be casted to an integer, it must be converted to 'uintptr' first\n");
			i64 x = type_size_of(o->type);
			i64 y = type_size_of(type);
			if (x != y) {
				error_line("\tNote: the type of expression and the type of the cast have a different size in bytes, %lld vs %lld\n", cast(long long)x, cast(long long)y);
			}
		}
	} else if (is_type_integer(o->type) && is_type_pointer(type)) {
		if (is_type_uintptr(o->type)) {
			error_line("\tSuggestion: %s may be directly casted to %s\n", a, b);
		} else {
			error_line("\tSuggestion: for an integer to be casted to a pointer, it must be converted to 'uintptr' first\n");
		}
	} else if (are_types_identical(src, t_string) && is_type_u8_slice(dst)) {
		error_line("\tSuggestion: a string may be transmuted to %s\n", b);
	} else if (is_type_bit_set(src) != is_type_bit_set(dst) && (is_type_integer(src) || is_type_integer(dst))) {
		Type *set = is_type_bit_set(src) ? o->type : type;
		gbString backing = type_to_string(bit_set_to_int(set));
		defer (gb_string_free(backing));
		error_line("\tSuggestion: a bit_set and its backing integer type '%s' convert with 'transmute'\n", backing);
	} else if ((is_type_soa_struct(src) && src->Struct.soa_kind == StructSoa_Fixed && dst->kind == Type_Array) ||
	           (is_type_soa_struct(dst) && dst->Struct.soa_kind == StructSoa_Fixed && src->kind == Type_Array)) {
		i64   src_count = src->kind == Type_Array ? src->Array.count : src->Struct.soa_count;
		i64   dst_count = dst->kind == Type_Array ? dst->Array.count : dst->Struct.soa_count;
		Type *src_elem  = src->kind == Type_Array ? src->Array.elem  : src->Struct.soa_elem;
		Type *dst_elem  = dst->kind == Type_Array ? dst->Array.elem  : dst->Struct.soa_elem;
		if (src_count != dst_count) {
			error_line("\tNote: an #soa array and an array convert only at the same length, %lld vs %lld\n", cast(long long)src_count, cast(long long)dst_count);
		} else {
			gbString se = type_to_string(src_elem);
			gbString de = type_to_string(dst_elem);
			error_line("\tNote: an #soa array and an array convert only with the same element type, '%s' vs '%s'\n", se, de);
			gb_string_free(de);
			gb_string_free(se);
		}
	} else if ((is_type_soa_slice(src) && is_type_slice(dst)) || (is_type_slice(src) && is_type_soa_slice(dst))) {
		error_line("\tSuggestion: 'copy' copies the elements between a slice and an #soa slice\n");
	} else if (check_integer_exceed_suggestion(c, o, type)) {
		return;
	}
}


gb_internal bool check_is_expressible(CheckerContext *ctx, Operand *o, Type *type) {
	GB_ASSERT(o->mode == Addressing_Constant);
	ExactValue out_value = o->value;
	if (is_type_constant_type(type) && check_representable_as_constant(ctx, o->value, type, &out_value)) {
		o->value = out_value;
		return true;
	} else {
		o->value = out_value;

		gbString a = expr_to_string(o->expr);
		gbString b = type_to_string(type);
		gbString c = type_to_string(o->type);
		gbString s = exact_value_to_string(o->value);
		defer(
			gb_string_free(s);
			gb_string_free(c);
			gb_string_free(b);
			gb_string_free(a);
			o->mode = Addressing_Invalid;
		);

		ERROR_BLOCK();

		if (is_type_numeric(o->type) && is_type_numeric(type)) {
			if (!is_type_integer(o->type) && is_type_integer(type)) {
				error(o->expr, "'%s' truncated to '%s', got %s", a, b, s);
			} else {
				i64 max_bit_size = 0;
				if (ctx->bit_field_bit_size) {
					max_bit_size = ctx->bit_field_bit_size;
				}

				if (are_types_identical(o->type, type)) {
					error(o->expr, "Numeric value '%s' from '%s' cannot be represented by '%s'", s, a, b);
				} else {
					error(o->expr, "Cannot convert numeric value '%s' from '%s' to '%s' from '%s'", s, a, b, c);
				}

				check_assignment_error_suggestion(ctx, o, type, max_bit_size);
			}
		} else {
			char suggestion_buf[64] = {};
			char const *extra_text = "";
			if (char const *suggestion = zero_value_suggestion(o, type)) {
				gb_snprintf(suggestion_buf, gb_size_of(suggestion_buf), " - Did you want '%s'?", suggestion);
				extra_text = suggestion_buf;
			}

			error(o->expr, "Cannot convert '%s' to '%s' from '%s', got %s%s", a, b, c, s, extra_text);
			check_assignment_error_suggestion(ctx, o, type);
		}
		return false;
	}
}

gb_internal bool check_is_not_addressable(CheckerContext *c, Operand *o) {
	if (o->expr && o->expr->kind == Ast_SelectorExpr) {
		if (o->expr->SelectorExpr.is_bit_field) {
			return true;
		}
	}
	if (o->mode == Addressing_OptionalOk) {
		Ast *expr = unselector_expr(o->expr);
		if (expr->kind != Ast_TypeAssertion) {
			return true;
		}
		ast_node(ta, TypeAssertion, expr);
		TypeAndValue tv = type_and_value_of_expr(ta->expr);
		if (is_type_pointer(tv.type)) {
			return false;
		}
		if (is_type_union(tv.type) && tv.mode == Addressing_Variable) {
			return false;
		}
		if (is_type_any(tv.type)) {
			return false;
		}
		return true;
	}
	if (o->mode == Addressing_MapIndex) {
		return false;
	}

	Ast *expr = unparen_expr(o->expr);
	if (expr->kind == Ast_CompoundLit) {
		return false;
	}

	return o->mode != Addressing_Variable && o->mode != Addressing_SoaVariable;
}

gb_internal ExactValue exact_bit_set_all_set_mask(Type *type) {
	type = base_type(type);
	GB_ASSERT(type->kind == Type_BitSet);

	i64 lower = type->BitSet.lower;
	i64 upper = type->BitSet.upper;
	Type *elem = type->BitSet.elem;
	Type *underlying = type->BitSet.underlying;
	bool is_backed = underlying != nullptr;
	gb_unused(is_backed);

	BigInt b_lower = {};
	BigInt b_upper = {};
	big_int_from_i64(&b_lower, lower);
	big_int_from_i64(&b_upper, upper);


	BigInt one = {};
	big_int_from_u64(&one, 1);

	BigInt mask = {};

	if (elem == nullptr) {
		big_int_from_i64(&mask, -1);
	} else if (is_type_enum(elem)) {
		Type *e = base_type(elem);
		GB_ASSERT(e->kind == Type_Enum);
		gb_unused(e);

		if ((big_int_cmp(&e->Enum.min_value->value_integer, &b_lower) == 0 || is_backed) &&
		    big_int_cmp(&e->Enum.max_value->value_integer, &b_upper) == 0) {

			i64 lower_base = is_backed ? gb_min(0, lower) : lower;
			BigInt b_lower_base = {};
			big_int_from_i64(&b_lower_base, lower_base);

			for (Entity *f : e->Enum.fields) {
				if (f->kind != Entity_Constant) {
					continue;
				}
				if (f->Constant.value.kind != ExactValue_Integer) {
					continue;
				}

				BigInt shift_amount = {};
				big_int_sub(&shift_amount, &f->Constant.value.value_integer, &b_lower_base);

				BigInt value = {};
				big_int_shl(&value, &one, &shift_amount);

				big_int_or(&mask, &mask, &value);
			}

		} else {
			// TODO(bill): enum range based");
			big_int_from_i64(&mask, -1);
		}
	} else {
		i64 lower_base = lower;
		for (i64 x = lower; x <= upper; x++) {
			BigInt shift_amount = {};
			big_int_from_i64(&shift_amount, x - lower_base);

			BigInt value = {};
			big_int_shl(&value, &one, &shift_amount);

			big_int_or(&mask, &mask, &value);
		}
	}


	ExactValue res = {};
	res.kind = ExactValue_Integer;
	res.value_integer = mask;
	return res;
}

gb_internal void check_unary_expr(CheckerContext *c, Operand *o, Token op, Ast *node) {
	switch (op.kind) {
	case Token_And: { // Pointer address
		if (check_is_not_addressable(c, o)) {
			if (ast_node_expect(node, Ast_UnaryExpr)) {
				ast_node(ue, UnaryExpr, node);
				gbString str = expr_to_string(ue->expr);
				defer (gb_string_free(str));

				Entity *e = entity_of_node(ue->expr);
				if (e != nullptr && (e->flags & EntityFlag_Param) != 0) {
					error(op, "Cannot take the pointer address of '%s' which is a procedure parameter", str);
				} else if (e != nullptr && (e->flags & EntityFlag_BitFieldField) != 0) {
					error(op, "Cannot take the pointer address of '%s' which is a bit_field's field", str);
				} else {
					switch (o->mode) {
					case Addressing_Constant:
						error(op, "Cannot take the pointer address of '%s' which is a constant", str);
						break;
					case Addressing_SwizzleValue:
					case Addressing_SwizzleVariable:
						error(op, "Cannot take the pointer address of '%s' which is a swizzle intermediate array value", str);
						break;
					default:
						{
							ERROR_BLOCK();
							error(op, "Cannot take the pointer address of '%s'", str);
							if (e == nullptr) {
								break;
							}
							if ((e->flags & EntityFlag_ForValue) != 0) {
								Type *parent_type = type_deref(e->Variable.for_loop_parent_type);

								if (parent_type != nullptr && is_type_string(parent_type)) {
									error_line("\tSuggestion: Iterating over a string produces an intermediate 'rune' value which cannot be addressed.\n");
								} else if (parent_type != nullptr && is_type_tuple(parent_type)) {
									error_line("\tSuggestion: Iterating over a procedure does not produce values which are addressable.\n");
								} else {
									error_line("\tSuggestion: Did you want to pass the iterable value to the for statement by pointer to get addressable semantics?\n");
								}

								if (parent_type != nullptr && is_type_map(parent_type)) {
									error_line("\t            Prefer doing 'for key, &%.*s in ...'\n", LIT(e->token.string));
								} else {
									error_line("\t            Prefer doing 'for &%.*s in ...'\n", LIT(e->token.string));
								}
							}
							if ((e->flags & EntityFlag_SwitchValue) != 0) {
								error_line("\tSuggestion: Did you want to pass the value to the switch statement by pointer to get addressable semantics?\n");

								error_line("\t            Prefer doing 'switch &%.*s in ...'\n", LIT(e->token.string));
							}
						}
						break;
					}
				}
			}
			o->mode = Addressing_Invalid;
			return;
		}
		if (o->mode == Addressing_SoaVariable && node->kind == Ast_UnaryExpr) {
			// NOTE(bill): `soa[i]`, `p^` and `soa[i][j]` have pointers of their own
			Ast *expr = unparen_expr(node->UnaryExpr.expr);
			if (expr->kind == Ast_SelectorExpr || expr->kind == Ast_Ident) {
				ERROR_BLOCK();
				gbString str = expr_to_string(expr);
				error(op, "Cannot take the pointer address of '%s' which is a '#soa_split' field of an #soa element", str);
				error_line("\tEach of its fields is stored in an #soa column of its own. Take the address of one of its fields instead.\n");
				gb_string_free(str);
				o->mode = Addressing_Invalid;
				return;
			}
		}
		if (analysis_in_use(AnalysisFlag_Atomic)) {
			if (Entity *e = check_atomic_location(o->expr)) {
				per_thread_array_add(&c->info->checked_addresses_queue, CheckedAddress{node, e});
			}
		}

		Type *soa_for_in_type = nullptr;
		if (node->kind == Ast_UnaryExpr) {
			ast_node(ue, UnaryExpr, node);
			Entity *e = entity_of_node(ue->expr);
			if (e != nullptr && e->kind == Entity_Variable &&
			    (e->flags & EntityFlag_SoaPtrField) != 0 &&
			    e->Variable.for_loop_parent_type != nullptr) {
				Type *soa_type = type_deref(e->Variable.for_loop_parent_type);
				if (is_type_soa_struct(soa_type)) {
					soa_for_in_type = soa_type;
				}
			}
		}

		if (soa_for_in_type != nullptr) {
			// &v in for-in loop over #soa container
			o->type = alloc_type_soa_pointer(soa_for_in_type);
		} else if (o->mode == Addressing_SoaVariable) {
			ast_node(ue, UnaryExpr, node);
			Ast *index_expr = unparen_expr(ue->expr);
			if (ast_node_expect(index_expr, Ast_IndexExpr)) {
				ast_node(ie, IndexExpr, index_expr);
				Type *soa_type = type_deref(type_of_expr(ie->expr));
				if (is_type_soa_struct(soa_type)) {
					o->type = alloc_type_soa_pointer(soa_type);
				} else {
					// &soa[i][j]
					GB_ASSERT_MSG(is_type_array(soa_type), "%s", type_to_string(soa_type));
					o->type = alloc_type_pointer(o->type);
				}
			} else {
				o->type = alloc_type_pointer(o->type);
			}
		} else {
			o->type = alloc_type_pointer(o->type);
		}

		switch (o->mode) {
		case Addressing_OptionalOk:
		case Addressing_MapIndex:
			o->mode = Addressing_OptionalOkPtr;
			break;
		default:
			o->mode = Addressing_Value;
			break;
		}

		return;
	}

	case Token_MulMul: { // 'expand_values' operator
		if (!o->type) {
			return;
		}
		if (o->mode == Addressing_Type) {
			gbString type_str = type_to_string(o->type);
			error(node, "Cannot apply '**' to a type '%s', the operand must be a value of struct or array type", type_str);
			gb_string_free(type_str);
		}

		Type *type = base_type(o->type);
		if (!is_type_struct(type) && !is_type_array(type)) {
			gbString type_str = type_to_string(o->type);
			error(node, "Expected a struct or array type to 'expand_values', got '%s'", type_str);
			gb_string_free(type_str);
			return;
		}

		Type *tuple = alloc_type_tuple();

		if (is_type_struct(type)) {
			isize variable_count = type->Struct.fields.count;
			tuple->Tuple.variables = permanent_slice_make<Entity *>(variable_count);
			// NOTE(bill): don't copy the entities, this should be good enough
			gb_memmove_array(tuple->Tuple.variables.data, type->Struct.fields.data, variable_count);
		} else if (is_type_array(type)) {
			isize variable_count = cast(isize)type->Array.count;
			tuple->Tuple.variables = permanent_slice_make<Entity *>(variable_count);
			for (isize i = 0; i < variable_count; i++) {
				tuple->Tuple.variables[i] = alloc_entity_array_elem(nullptr, blank_token, type->Array.elem, cast(i32)i);
			}
		}
		o->type = tuple;
		o->mode = Addressing_Value;

		if (tuple->Tuple.variables.count == 1) {
			o->type = tuple->Tuple.variables[0]->type;
		}

		return;
	}
	}

	if (!check_unary_op(c, o, op)) {
		o->mode = Addressing_Invalid;
		return;
	}

	if (o->mode == Addressing_Constant) {
		Type *type = base_type(o->type);
		if (!is_type_constant_type(o->type)) {
			if (is_type_array_like(o->type)) {
				o->mode = Addressing_Value;
				return;
			}

			gbString xt = type_to_string(o->type);
			gbString err_str = expr_to_string(node);
			error(op, "Invalid type, '%s', for constant unary expression '%s'", xt, err_str);
			gb_string_free(err_str);
			gb_string_free(xt);
			o->mode = Addressing_Invalid;
			return;
		}



		if (op.kind == Token_Xor && is_type_untyped(type)) {
			gbString err_str = expr_to_string(node);
			error(op, "Bitwise not cannot be applied to untyped constants '%s'", err_str);
			gb_string_free(err_str);
			o->mode = Addressing_Invalid;
			return;
		}
		if (op.kind == Token_Sub && is_type_unsigned(type)) {
			gbString err_str = expr_to_string(node);
			error(op, "A unsigned constant cannot be negated '%s'", err_str);
			gb_string_free(err_str);
			o->mode = Addressing_Invalid;
			return;
		}

		i32 precision = 0;
		if (is_type_typed(type)) {
			precision = cast(i32)(8 * type_size_of(type));
		}

		bool is_unsigned = is_type_unsigned(type);
		if (is_type_rune(type)) {
			GB_ASSERT(!is_unsigned);
		}

		o->value = exact_unary_operator_value(op.kind, o->value, precision, is_unsigned);
		if (op.kind == Token_Xor && is_type_bit_set(type)) {
			ExactValue mask = exact_bit_set_all_set_mask(type);
			o->value = exact_binary_operator_value(Token_And, o->value, mask);
		}

		if (is_type_typed(type)) {
			if (node != nullptr) {
				o->expr = node;
			}
			check_is_expressible(c, o, type);
		}
		return;
	}

	o->mode = Addressing_Value;
}

gb_internal void add_comparison_procedures_for_fields(CheckerContext *c, Type *t) {
	if (t == nullptr) {
		return;
	}
	t = base_type(t);
	if (!is_type_comparable(t)) {
		return;
	}
	switch (t->kind) {
	case Type_Basic:
		switch (t->Basic.kind) {
		case Basic_complex32:
			add_package_dependency(c, "runtime", "complex32_eq");
			add_package_dependency(c, "runtime", "complex32_ne");
			break;
		case Basic_complex64:
			add_package_dependency(c, "runtime", "complex64_eq");
			add_package_dependency(c, "runtime", "complex64_ne");
			break;
		case Basic_complex128:
			add_package_dependency(c, "runtime", "complex128_eq");
			add_package_dependency(c, "runtime", "complex128_ne");
			break;
		case Basic_quaternion64:
			add_package_dependency(c, "runtime", "quaternion64_eq");
			add_package_dependency(c, "runtime", "quaternion64_ne");
			break;
		case Basic_quaternion128:
			add_package_dependency(c, "runtime", "quaternion128_eq");
			add_package_dependency(c, "runtime", "quaternion128_ne");
			break;
		case Basic_quaternion256:
			add_package_dependency(c, "runtime", "quaternion256_eq");
			add_package_dependency(c, "runtime", "quaternion256_ne");
			break;
		case Basic_cstring:
			add_package_dependency(c, "runtime", "cstring_eq");
			add_package_dependency(c, "runtime", "cstring_ne");
			break;
		case Basic_string:
			add_package_dependency(c, "runtime", "string_eq");
			add_package_dependency(c, "runtime", "string_ne");
			break;
		case Basic_cstring16:
			add_package_dependency(c, "runtime", "cstring16_eq");
			add_package_dependency(c, "runtime", "cstring16_ne");
			break;
		case Basic_string16:
			add_package_dependency(c, "runtime", "string16_eq");
			add_package_dependency(c, "runtime", "string16_ne");
			break;
		}
		break;
	case Type_Struct:
		for (Entity *field : t->Struct.fields) {
			add_comparison_procedures_for_fields(c, field->type);
		}
		break;
	case Type_Union:
		for (Type *variant : t->Union.variants) {
			add_comparison_procedures_for_fields(c, variant);
		}
		break;
	case Type_Array:
		add_comparison_procedures_for_fields(c, t->Array.elem);
		break;
	case Type_EnumeratedArray:
		add_comparison_procedures_for_fields(c, t->EnumeratedArray.elem);
		break;
	}
}

gb_internal void add_comparison_procedure_dependency(CheckerContext *c, TokenKind op, Type *x, Type *y) {
	i64 size = 0;
	if (!is_type_untyped(x)) size = gb_max(size, type_size_of(x));
	if (!is_type_untyped(y)) size = gb_max(size, type_size_of(y));

	if (is_type_cstring(x) && is_type_cstring(y)) {
		switch (op) {
		case Token_CmpEq: add_package_dependency(c, "runtime", "cstring_eq"); break;
		case Token_NotEq: add_package_dependency(c, "runtime", "cstring_ne"); break;
		case Token_Lt:    add_package_dependency(c, "runtime", "cstring_lt"); break;
		case Token_Gt:    add_package_dependency(c, "runtime", "cstring_gt"); break;
		case Token_LtEq:  add_package_dependency(c, "runtime", "cstring_le"); break;
		case Token_GtEq:  add_package_dependency(c, "runtime", "cstring_ge"); break;
		}
	} else if (is_type_cstring16(x) && is_type_cstring16(y)) {
		switch (op) {
		case Token_CmpEq: add_package_dependency(c, "runtime", "cstring16_eq"); break;
		case Token_NotEq: add_package_dependency(c, "runtime", "cstring16_ne"); break;
		case Token_Lt:    add_package_dependency(c, "runtime", "cstring16_lt"); break;
		case Token_Gt:    add_package_dependency(c, "runtime", "cstring16_gt"); break;
		case Token_LtEq:  add_package_dependency(c, "runtime", "cstring16_le"); break;
		case Token_GtEq:  add_package_dependency(c, "runtime", "cstring16_ge"); break;
		}
	} else if (is_type_string16(x) || is_type_string16(y)) {
		switch (op) {
		case Token_CmpEq: add_package_dependency(c, "runtime", "string16_eq"); break;
		case Token_NotEq: add_package_dependency(c, "runtime", "string16_ne"); break;
		case Token_Lt:    add_package_dependency(c, "runtime", "string16_lt"); break;
		case Token_Gt:    add_package_dependency(c, "runtime", "string16_gt"); break;
		case Token_LtEq:  add_package_dependency(c, "runtime", "string16_le"); break;
		case Token_GtEq:  add_package_dependency(c, "runtime", "string16_ge"); break;
		}
	} else if (is_type_string(x) || is_type_string(y)) {
		switch (op) {
		case Token_CmpEq: add_package_dependency(c, "runtime", "string_eq"); break;
		case Token_NotEq: add_package_dependency(c, "runtime", "string_ne"); break;
		case Token_Lt:    add_package_dependency(c, "runtime", "string_lt"); break;
		case Token_Gt:    add_package_dependency(c, "runtime", "string_gt"); break;
		case Token_LtEq:  add_package_dependency(c, "runtime", "string_le"); break;
		case Token_GtEq:  add_package_dependency(c, "runtime", "string_ge"); break;
		}
	} else if (is_type_complex(x) || is_type_complex(y)) {
		switch (op) {
		case Token_CmpEq:
			switch (8*size) {
			case 64:  add_package_dependency(c, "runtime", "complex64_eq");  break;
			case 128: add_package_dependency(c, "runtime", "complex128_eq"); break;
			}
			break;
		case Token_NotEq:
			switch (8*size) {
			case 64:  add_package_dependency(c, "runtime", "complex64_ne");  break;
			case 128: add_package_dependency(c, "runtime", "complex128_ne"); break;
			}
			break;
		}
	} else if (is_type_quaternion(x) || is_type_quaternion(y)) {
		switch (op) {
		case Token_CmpEq:
			switch (8*size) {
			case 128: add_package_dependency(c, "runtime", "quaternion128_eq");  break;
			case 256: add_package_dependency(c, "runtime", "quaternion256_eq"); break;
			}
			break;
		case Token_NotEq:
			switch (8*size) {
			case 128: add_package_dependency(c, "runtime", "quaternion128_ne");  break;
			case 256: add_package_dependency(c, "runtime", "quaternion256_ne"); break;
			}
			break;
		}
	}
}

gb_internal void check_comparison(CheckerContext *c, Ast *node, Operand *x, Operand *y, TokenKind op) {
	if (x->mode == Addressing_Type && y->mode == Addressing_Type) {
		bool comp = are_types_identical(x->type, y->type);
		switch (op) {
		case Token_CmpEq: /* comp = comp; */ break;
		case Token_NotEq: comp = !comp; break;
		}
		x->mode  = Addressing_Constant;
		x->type  = t_untyped_bool;
		x->value = exact_value_bool(comp);
		return;
	}

	if (x->mode == Addressing_Type && is_type_typeid(y->type)) {
		add_type_info_type(c, x->type);
		add_type_info_type(c, y->type);
		add_type_and_value(c, x->expr, Addressing_Value, y->type, exact_value_typeid(x->type));

		if (y->mode == Addressing_Constant) {
			bool comp = are_types_identical(x->type, y->value.value_typeid);
			if (op == Token_NotEq) {
				comp = !comp;
			}
			x->mode = Addressing_Constant;
			x->type = t_untyped_bool;
			x->value = exact_value_bool(comp);
		} else {
			x->mode = Addressing_Value;
			x->type = t_untyped_bool;
		}
		return;
	} else if (is_type_typeid(x->type) && y->mode == Addressing_Type) {
		add_type_info_type(c, x->type);
		add_type_info_type(c, y->type);
		add_type_and_value(c, y->expr, Addressing_Value, x->type, exact_value_typeid(y->type));

		if (x->mode == Addressing_Constant) {
			bool comp = are_types_identical(y->type, x->value.value_typeid);
			if (op == Token_NotEq) {
				comp = !comp;
			}
			x->mode = Addressing_Constant;
			x->type = t_untyped_bool;
			x->value = exact_value_bool(comp);
		} else {
			x->mode = Addressing_Value;
			x->type = t_untyped_bool;
		}
		return;
	}

	TEMPORARY_ALLOCATOR_GUARD();
	gbString err_str = nullptr;

	if (check_is_assignable_to(c, x, y->type) ||
	    check_is_assignable_to(c, y, x->type)) {
		if (x->type->failure || y->type->failure) {
			// // skip any failures
			x->mode = Addressing_Value;
			x->type = t_untyped_bool;
			return;
		}

		Type *err_type = x->type;
		bool defined = false;
		switch (op) {
		case Token_CmpEq:
		case Token_NotEq:
			defined = ((is_operand_nil(*x) && type_has_nil(y->type)) ||
			           (is_operand_nil(*y) && type_has_nil(x->type)) ||
			           is_type_comparable(x->type) && is_type_comparable(y->type));
			break;
		case Token_Lt:
		case Token_Gt:
		case Token_LtEq:
		case Token_GtEq:
			if (are_types_identical(x->type, y->type) && is_type_bit_set(x->type)) {
				defined = true;
			} else {
				defined = is_type_ordered(x->type) && is_type_ordered(y->type);
			}
			break;
		}

		if (!defined) {
			gbString xs = type_to_string(x->type, temporary_allocator());
			gbString ys = type_to_string(y->type, temporary_allocator());

			if (!is_type_comparable(x->type)) {
				err_str = gb_string_make(temporary_allocator(),
					gb_bprintf("Type '%s' is not simply comparable, so operator '%.*s' is not defined for it", xs, LIT(token_strings[op]))
				);
			} else if (!is_type_comparable(y->type)) {
				err_str = gb_string_make(temporary_allocator(),
					gb_bprintf("Type '%s' is not simply comparable, so operator '%.*s' is not defined for it", ys, LIT(token_strings[op]))
				);
			} else {
				err_str = gb_string_make(temporary_allocator(),
					gb_bprintf("Operator '%.*s' not defined between the types '%s' and '%s'", LIT(token_strings[op]), xs, ys)
				);
			}
		} else {
			Type *comparison_type = x->type;
			if (x->type == err_type && is_operand_nil(*x)) {
				comparison_type = y->type;
			}

			add_comparison_procedures_for_fields(c, comparison_type);
		}
	} else {
		gbString xt, yt;
		if (x->mode == Addressing_ProcGroup) {
			xt = gb_string_make(temporary_allocator(), "procedure group");
		} else {
			xt = type_to_string(x->type);
		}
		if (y->mode == Addressing_ProcGroup) {
			yt = gb_string_make(temporary_allocator(), "procedure group");
		} else {
			yt = type_to_string(y->type);
		}
		err_str = gb_string_make(temporary_allocator(), gb_bprintf("Mismatched types '%s' and '%s'", xt, yt));
	}

	if (err_str != nullptr) {
		error(node, "Cannot compare expression. %s.", err_str);
		x->type = t_untyped_bool;
	} else {
		if (x->mode == Addressing_Constant &&
		    y->mode == Addressing_Constant) {
			if (is_type_constant_type(x->type)) {
				if (is_type_bit_set(x->type)) {
					switch (op) {
					case Token_CmpEq:
					case Token_NotEq:
						x->value = exact_value_bool(compare_exact_values(op, x->value, y->value));
						break;
					case Token_Lt:
					case Token_LtEq:
						{
							// subset: (lhs & rhs) == lhs. a proper subset also requires lhs != rhs
							ExactValue lhs = x->value;
							ExactValue rhs = y->value;
							ExactValue both = exact_binary_operator_value(Token_And, lhs, rhs);
							bool res = compare_exact_values(Token_CmpEq, both, lhs);
							if (op == Token_Lt) {
								res = res && compare_exact_values(Token_NotEq, lhs, rhs);
							}
							x->value = exact_value_bool(res);
							break;
						}
					case Token_Gt:
					case Token_GtEq:
						{
							// superset: (lhs & rhs) == rhs
							ExactValue lhs = x->value;
							ExactValue rhs = y->value;
							ExactValue both = exact_binary_operator_value(Token_And, lhs, rhs);
							bool res = compare_exact_values(Token_CmpEq, both, rhs);
							if (op == Token_Gt) {
								res = res && compare_exact_values(Token_NotEq, lhs, rhs);
							}
							x->value = exact_value_bool(res);
							break;
						}
					}
				} else {
					i64 count = 0;
					i64 index_offset = 0;
					if (constant_aggregate_elem_type(x->type, &count, &index_offset) != nullptr) {
						x->value = exact_value_bool(are_constant_values_equal(x->value, y->value, x->type) == (op == Token_CmpEq));
					} else {
						x->value = exact_value_bool(compare_exact_values(op, x->value, y->value));
					}
				}
			} else {
				x->mode = Addressing_Value;
			}
		} else {
			x->mode = Addressing_Value;

			update_untyped_expr_type(c, x->expr, default_type(x->type), true);
			update_untyped_expr_type(c, y->expr, default_type(y->type), true);

			add_comparison_procedure_dependency(c, op, x->type, y->type);
		}

		x->type = t_untyped_bool;
	}

}

gb_internal void check_shift(CheckerContext *c, Operand *x, Operand *y, Ast *node, Type *type_hint) {
	GB_ASSERT(node->kind == Ast_BinaryExpr);
	ast_node(be, BinaryExpr, node);

	bool y_is_untyped = is_type_untyped(y->type);
	if (y_is_untyped) {
		convert_to_typed(c, y, t_untyped_integer);
		if (y->mode == Addressing_Invalid) {
			if (is_type_simd_vector(x->type)) {
				char const *s = be->op.kind == Token_Shl ? "shl" : "shr";
				error_line("\tSuggestion: Use 'simd.%s' or 'simd.%s_masked'\n", s, s);
			}
			x->mode = Addressing_Invalid;
			return;
		}
	} else if (!is_type_unsigned(y->type)) {
		ERROR_BLOCK();

		gbString y_str = expr_to_string(y->expr);
		error(y->expr, "Shift amount '%s' must be an unsigned integer", y_str);
		gb_string_free(y_str);
		if (is_type_simd_vector(x->type)) {
			char const *s = be->op.kind == Token_Shl ? "shl" : "shr";
			error_line("\tSuggestion: Use 'simd.%s' or 'simd.%s_masked'\n", s, s);
		}

		x->mode = Addressing_Invalid;
		return;
	}

	bool x_is_untyped = is_type_untyped(x->type);
	if (!(x_is_untyped || is_type_integer(x->type))) {
		gbString x_str = expr_to_string(x->expr);
		error(x->expr, "Shifted operand '%s' must be an integer", x_str);
		gb_string_free(x_str);
		x->mode = Addressing_Invalid;
		return;
	}

	if (y->mode == Addressing_Constant) {
		if (big_int_is_neg(&y->value.value_integer)) {
			gbString y_str = expr_to_string(y->expr);
			error(y->expr, "Shift amount '%s' cannot be negative", y_str);
			gb_string_free(y_str);
			x->mode = Addressing_Invalid;
			return;
		}

		BigInt max_shift = {};
		big_int_from_u64(&max_shift, MAX_BIG_INT_SHIFT);

		if (big_int_cmp(&y->value.value_integer, &max_shift) > 0) {
			gbString y_str = expr_to_string(y->expr);
			error(y->expr, "Shift amount '%s' must be <= %u", y_str, MAX_BIG_INT_SHIFT);
			gb_string_free(y_str);
			x->mode = Addressing_Invalid;
			return;
		}

		if (x->mode == Addressing_Constant) {
			if (x_is_untyped) {
				convert_to_typed(c, x, t_untyped_integer);
				if (x->mode == Addressing_Invalid) {
					return;
				}

				x->expr = node;
				x->value = exact_value_shift(be->op.kind, exact_value_to_integer(x->value), exact_value_to_integer(y->value));

				check_is_expressible(c, x, x->type);

				return;
			}

			x->expr = node;
			x->value = exact_value_shift(be->op.kind, x->value, y->value);

			check_is_expressible(c, x, x->type);

			return;
		}

		if (y_is_untyped) {
			convert_to_typed(c, y, t_uint);
		}

		return;
	}

	if (x->mode == Addressing_Constant) {
		if (x_is_untyped) {
			if (type_hint) {
				if (is_type_integer(type_hint)) {
					convert_to_typed(c, x, type_hint);
				} else if (is_type_any(type_hint)) {
					convert_to_typed(c, x, default_type(t_untyped_integer));
				} else {
					gbString x_str = expr_to_string(x->expr);
					gbString type_str = type_to_string(type_hint);
					error(x->expr, "Shifted operand '%s' cannot convert to non-integer type '%s'", x_str, type_str);
					gb_string_free(x_str);
					gb_string_free(type_str);
					x->mode = Addressing_Invalid;
					return;
				}
			} else {
				check_is_expressible(c, x, default_type(t_untyped_integer));
			}
			if (x->mode == Addressing_Invalid) {
				return;
			}
		}

		x->mode = Addressing_Value;
	}
}

gb_internal bool check_is_castable_to(CheckerContext *c, Operand *operand, Type *y) {
	if (are_types_identical(operand->type, y)) {
		return true;
	}
	if (check_is_assignable_to(c, operand, y)) {
		return true;
	}

	bool is_constant = operand->mode == Addressing_Constant;

	Type *x = operand->type;
	Type *src = core_type(x);
	Type *dst = core_type(y);
	if (are_types_identical(src, dst)) {
		return true;
	}

	// if (is_type_tuple(src)) {
	// 	Ast *expr = unparen_expr(operand->expr);
	// 	if (expr && expr->kind == Ast_CallExpr) {
	// 		// NOTE(bill, 2021-04-19): Allow casting procedure calls with #optional_ok
	// 		ast_node(ce, CallExpr, expr);
	// 		Type *pt = base_type(type_of_expr(ce->proc));
	// 		if (pt->kind == Type_Proc && pt->Proc.optional_ok) {
	// 			if (pt->Proc.result_count > 0) {
	// 				Operand op = *operand;
	// 				op.type = pt->Proc.results->Tuple.variables[0]->type;
	// 				bool ok = check_is_castable_to(c, &op, y);
	// 				if (ok) {
	// 					ce->optional_ok_one = true;
	// 				}
	// 				return ok;
	// 			}
	// 		}
	// 	}
	// }

	if (is_constant && is_type_untyped(src) && is_type_string(src)) {
		if (is_type_u8_array(dst)) {
			GB_ASSERT(operand->value.kind == ExactValue_String);
			String s = operand->value.value_string;
			return s.len == dst->Array.count;
		}
		if (is_type_u16_array(dst)) {
			if (operand->value.kind == ExactValue_String16) {
				String16 s = operand->value.value_string16;
				return s.len == dst->Array.count;
			}
			GB_ASSERT(operand->value.kind == ExactValue_String);
			String16 s = string_to_string16(heap_allocator(), operand->value.value_string);
			defer (gb_free(heap_allocator(), s.text));

			return s.len == dst->Array.count;
		}
		if (is_type_rune_array(dst)) {
			GB_ASSERT(operand->value.kind == ExactValue_String);
			String s = operand->value.value_string;
			return gb_utf8_strnlen(s.text, s.len) == dst->Array.count;
		}
	}


	if (dst->kind == Type_Array && src->kind == Type_Array) {
		// NOTE: matches lb_emit_conv, a shallower array is broadcast below rather than converted element by element
		if (dst->Array.count == src->Array.count &&
		    type_array_depth(dst) == type_array_depth(src)) {
			if (are_types_identical(dst->Array.elem, src->Array.elem)) {
				return true;
			}
			Operand op = *operand;
			op.type = src->Array.elem;
			return check_is_castable_to(c, &op, dst->Array.elem);
		}
	}

	if (dst->kind == Type_Slice && src->kind == Type_Slice) {
		return are_types_identical(dst->Slice.elem, src->Slice.elem);
	}

	// NOTE(bill): `(#soa[N]T)(a)` and `([N]T)(s)` copy the elements into the other layout.
	if (is_type_soa_of_array(dst, src) || is_type_soa_of_array(src, dst)) {
		return true;
	}

	// Cast between booleans and integers
	if (is_type_boolean(src) || is_type_integer(src)) {
		if (is_type_boolean(dst) || is_type_integer(dst)) {
			return true;
		}
	}

	// Cast between numbers
	if (is_type_integer(src) || is_type_float(src)) {
		if (is_type_integer(dst) || is_type_float(dst)) {
			return true;
		}
	}

	if (is_type_bit_field(src)) {
		return are_types_identical(core_type(src->BitField.backing_type), dst);
	}
	if (is_type_bit_field(dst)) {
		return are_types_identical(src, core_type(dst->BitField.backing_type));
	}

	if (is_type_integer(src) && is_type_rune(dst)) {
		return true;
	}
	if (is_type_rune(src) && is_type_integer(dst)) {
		return true;
	}

	if (is_type_complex(src) && is_type_complex(dst)) {
		return true;
	}

	if (is_type_float(src) && is_type_complex(dst)) {
		return true;
	}
	if (is_type_float(src) && is_type_quaternion(dst)) {
		return true;
	}
	if (is_type_complex(src) && is_type_quaternion(dst)) {
		return true;
	}

	if (is_type_quaternion(src) && is_type_quaternion(dst)) {
		return true;
	}

	if (is_type_matrix(src) && is_type_matrix(dst)) {
		GB_ASSERT(src->kind == Type_Matrix);
		GB_ASSERT(dst->kind == Type_Matrix);
		Operand op = *operand;
		op.type = src->Matrix.elem;
		if (!check_is_castable_to(c, &op, dst->Matrix.elem)) {
			return false;
		}

		if (src->Matrix.row_count != src->Matrix.column_count) {
			i64 src_count = src->Matrix.row_count*src->Matrix.column_count;
			i64 dst_count = dst->Matrix.row_count*dst->Matrix.column_count;
			return src_count == dst_count;
		}

		return is_matrix_square(dst) && is_matrix_square(src);
	}


	// Cast between pointers
	if (is_type_pointer(src) && is_type_pointer(dst)) {
		return true;
	}
	if (is_type_multi_pointer(src) && is_type_multi_pointer(dst)) {
		return true;
	}
	if (is_type_multi_pointer(src) && is_type_pointer(dst)) {
		return true;
	}
	if (is_type_pointer(src) && is_type_multi_pointer(dst)) {
		return true;
	}

	// uintptr <-> pointer
	if (is_type_uintptr(src) && is_type_pointer(dst)) {
		return true;
	}
	if (is_type_pointer(src) && is_type_uintptr(dst)) {
		return true;
	}
	if (is_type_uintptr(src) && is_type_multi_pointer(dst)) {
		return true;
	}
	if (is_type_multi_pointer(src) && is_type_uintptr(dst)) {
		return true;
	}

	// []byte/[]u8 <-> string (not cstring)
	if (is_type_u8_slice(src) && are_types_identical(dst, t_string)) {
		return true;
	}

	// []u16 <-> string16 (not cstring16)
	if (is_type_u16_slice(src) && (is_type_string16(dst) && !is_type_cstring16(dst))) {
		return true;
	}

	// cstring -> string
	if (are_types_identical(src, t_cstring) && are_types_identical(dst, t_string)) {
		if (operand->mode != Addressing_Constant) {
			add_package_dependency(c, "runtime", "cstring_to_string");
		}
		return true;
	}
	// cstring16 -> string16
	if (are_types_identical(src, t_cstring16) && are_types_identical(dst, t_string16)) {
		if (operand->mode != Addressing_Constant) {
			add_package_dependency(c, "runtime", "cstring16_to_string16");
		}
		return true;
	}

	// cstring -> ^u8
	if (are_types_identical(src, t_cstring) && is_type_u8_ptr(dst)) {
		return !is_constant;
	}
	// cstring -> [^]u8
	if (are_types_identical(src, t_cstring) && is_type_u8_multi_ptr(dst)) {
		return !is_constant;
	}
	// cstring -> rawptr
	if (are_types_identical(src, t_cstring) && is_type_rawptr(dst)) {
		return !is_constant;
	}

	// ^u8 -> cstring
	if (is_type_u8_ptr(src) && are_types_identical(dst, t_cstring)) {
		return !is_constant;
	}
	// [^]u8 -> cstring
	if (is_type_u8_multi_ptr(src) && are_types_identical(dst, t_cstring)) {
		return !is_constant;
	}
	// rawptr -> cstring
	if (is_type_rawptr(src) && are_types_identical(dst, t_cstring)) {
		return !is_constant;
	}

	// cstring -> ^u16
	if (are_types_identical(src, t_cstring16) && is_type_u16_ptr(dst)) {
		return !is_constant;
	}
	// cstring -> [^]u16
	if (are_types_identical(src, t_cstring16) && is_type_u16_multi_ptr(dst)) {
		return !is_constant;
	}
	// cstring16 -> rawptr
	if (are_types_identical(src, t_cstring16) && is_type_rawptr(dst)) {
		return !is_constant;
	}


	// ^u16 -> cstring16
	if (is_type_u16_ptr(src) && are_types_identical(dst, t_cstring16)) {
		return !is_constant;
	}
	// [^]u16 -> cstring
	if (is_type_u16_multi_ptr(src) && are_types_identical(dst, t_cstring16)) {
		return !is_constant;
	}
	// rawptr -> cstring16
	if (is_type_rawptr(src) && are_types_identical(dst, t_cstring16)) {
		return !is_constant;
	}

	// proc <-> proc
	if (is_type_proc(src) && is_type_proc(dst)) {
		if (is_type_polymorphic(dst)) {
			if (is_type_polymorphic(src) &&
			    operand->mode == Addressing_Variable) {
				return true;
			}
			return false;
		}
		// a polymorphic procedure has no value until it is specialized, which only assignment does
		return !is_type_polymorphic(src);
	}

	// proc -> rawptr
	if (is_type_proc(src) && is_type_rawptr(dst)) {
		return !is_type_polymorphic(src);
	}
	// rawptr -> proc
	if (is_type_rawptr(src) && is_type_proc(dst)) {
		return true;
	}


	if (is_type_array(dst)) {
		Type *elem = base_array_type(dst);
		if (check_is_castable_to(c, operand, elem)) {
			return true;
		}
	}

	if (is_type_simd_vector(src) && is_type_simd_vector(dst)) {
		if (src->SimdVector.count != dst->SimdVector.count) {
			return false;
		}
		Type *elem_src = base_array_type(src);
		Type *elem_dst = base_array_type(dst);
		Operand x = {};
		x.type = elem_src;
		x.mode = Addressing_Value;
		return check_is_castable_to(c, &x, elem_dst);
	}

	if (is_type_simd_vector(dst)) {
		Type *elem = base_array_type(dst);
		if (check_is_castable_to(c, operand, elem)) {
			return true;
		}
	}


	return false;
}

gb_internal bool check_cast_internal(CheckerContext *c, Operand *x, Type *type) {
	bool is_const_expr = x->mode == Addressing_Constant;


	Type *bt = base_type(type);
	if (is_const_expr && is_type_constant_type(bt)) {
		Type *elem = core_array_type(bt);

		if (core_type(bt)->kind == Type_Basic) {
			if (is_type_bit_set(x->type)) {
				return false;
			}
			return check_representable_as_constant(c, x->value, type, &x->value) ||
			       (is_type_pointer(type) && check_is_castable_to(c, x, type));
		} else if (!are_types_identical(elem, bt) && elem->kind == Type_Basic && x->type->kind == Type_Basic) {
			return check_representable_as_constant(c, x->value, elem, &x->value) ||
			       (is_type_pointer(elem) && check_is_castable_to(c, x, elem));
		} else if (check_is_castable_to(c, x, type)) {
			x->value = {};
			x->mode = Addressing_Value;
			return true;
		}
	} else if (check_is_castable_to(c, x, type)) {
		if (x->mode != Addressing_Constant) {
			x->mode = Addressing_Value;
		} else if (is_type_slice(type) && is_type_string(x->type)) {
			x->mode = Addressing_Value;
		} else if (is_type_any(type)) {
			x->mode = Addressing_Value;
		} else if (is_type_union(type)) {
			if (is_type_union_constantable(type)) {
				x->value = exact_value_variant(x->expr);
				return true;
			}
			x->mode = Addressing_Value;
		}
		if (x->mode == Addressing_Value) {
			x->value = {};
		}
		return true;
	}
	return false;

}

gb_internal void check_cast(CheckerContext *c, Operand *x, Type *type, bool forbid_identical = false) {
	if (!is_operand_value(*x)) {
		ERROR_BLOCK();
		error(x->expr, "Only values can be casted");
		if (is_type_typeid(type)) {
			gbString expr_str = expr_to_string(x->expr);
			defer (gb_string_free(expr_str));

			error_line("\tSuggestion: 'typeid_of(%s)'", expr_str);
		}
		x->mode = Addressing_Invalid;
		return;
	}

	bool is_const_expr = x->mode == Addressing_Constant;
	bool can_convert = check_cast_internal(c, x, type);
	if (!can_convert) {
		TEMPORARY_ALLOCATOR_GUARD();
		gbString expr_str  = expr_to_string(x->expr, temporary_allocator());
		gbString to_type   = type_to_string(type,    temporary_allocator());
		gbString from_type = type_to_string(x->type, temporary_allocator());

		x->mode = Addressing_Invalid;

		ERROR_BLOCK();
		error(x->expr, "Cannot cast '%s' as '%s' from '%s'", expr_str, to_type, from_type);
		if (is_const_expr && !is_type_bit_set(x->type)) {
			gbString val_str = exact_value_to_string(x->value);
			if (is_type_float(x->type) && is_type_integer(type)) {
				error_line("\t%s cannot be represented without truncation/rounding as the type '%s'\n", val_str, to_type);

				// NOTE(bill): keep the mode and modify the type to minimize errors further on
				x->mode = Addressing_Constant;
				x->type = type;
			} else {
				error_line("\t'%s' cannot be represented as the type '%s'\n", val_str, to_type);
				if (is_type_numeric(type)) {
					// NOTE(bill): keep the mode and modify the type to minimize errors further on
					x->mode = Addressing_Constant;
					x->type = type;
				}
			}
			gb_string_free(val_str);

		}
		check_cast_error_suggestion(c, x, type);

		return;
	}

	if (is_type_untyped(x->type)) {
		Type *final_type = type;
		if (is_const_expr && !is_type_constant_type(type)) {
			Type *elem_type = core_broadcastable_elem_type(type);
			if (is_type_union(elem_type)) {
				convert_to_typed(c, x, elem_type);
			}
			final_type = default_type(x->type);
		}
		update_untyped_expr_type(c, x->expr, final_type, true);
	} else {
		Type *src = core_type(x->type);
		Type *dst = core_type(type);
		if (src != dst) {
			bool const REQUIRE = true;
			if (is_type_integer_128bit(src) && is_type_float(dst)) {
				add_package_dependency(c, "runtime", "floattidf_unsigned", REQUIRE);
				add_package_dependency(c, "runtime", "floattidf",          REQUIRE);
			} else if (is_type_integer_128bit(dst) && is_type_float(src)) {
				add_package_dependency(c, "runtime", "fixunsdfti",         REQUIRE);
				add_package_dependency(c, "runtime", "fixdfti",            REQUIRE);
			} else if (src == t_f16 && is_type_float(dst)) {
				add_package_dependency(c, "runtime", "gnu_h2f_ieee",       REQUIRE);
				add_package_dependency(c, "runtime", "extendhfsf2",        REQUIRE);
			} else if (is_type_float(dst) && dst == t_f16) {
				add_package_dependency(c, "runtime", "truncsfhf2",         REQUIRE);
				add_package_dependency(c, "runtime", "truncdfhf2",         REQUIRE);
				add_package_dependency(c, "runtime", "gnu_f2h_ieee",       REQUIRE);
			}
		}
		// If we check polymorphic procedures, we risk erring on
		// identical casts that cannot be foreseen or otherwise
		// forbidden, so just skip them.
		if (forbid_identical && check_vet_flags(c) & VetFlag_Cast &&
		    (c->curr_proc_sig == nullptr || !is_type_polymorphic_or_specialized_proc(c->curr_proc_sig))) {
			Type *src_exact = x->type;
			Type *dst_exact = type;

			if (src_exact != nullptr &&
			    dst_exact != nullptr &&
			    are_types_identical(src_exact, dst_exact)
			) {
				gbString oper_str = expr_to_string(x->expr);
				gbString to_type  = type_to_string(dst_exact);
				error(x->expr, "Unneeded cast of '%s' to identical type '%s'", oper_str, to_type);
				gb_string_free(oper_str);
				gb_string_free(to_type);
			}
		}
	}

	if (is_const_expr) {
		Type *src = core_type(x->type);
		Type *dst = core_type(type);

		if (is_type_string(src) && is_type_string(dst)) {
			bool dst_utf16 = is_type_string16(dst) || is_type_cstring16(dst);

			// NOTE: keyed off the value's encoding rather than the source type; it may have been re-expressed
			// when it was checked against the target type
			if (dst_utf16 && x->value.kind == ExactValue_String) {
				x->value = exact_value_string16(string_to_string16(permanent_allocator(), x->value.value_string));
			}

			if (!dst_utf16 && x->value.kind == ExactValue_String16) {
				x->value = exact_value_string(string16_to_string(permanent_allocator(), x->value.value_string16));
			}
		}
	}

	// In this case, the cast involves array programming, so the operand needs to be a computed
	// value, unless it is a constant broadcast to an array of a constant type, which stays constant
	if (!is_type_array_like(x->type) && is_type_array_like(type) && !is_type_soa_of_array(x->type, type) &&
	    !(x->mode == Addressing_Constant && is_type_constant_type(type))) {
		x->mode = Addressing_Value;
	}
	x->type = type;
}

gb_internal bool is_type_distinct_named(Type *t) {
	if (t == nullptr || t->kind != Type_Named || t->Named.type_name == nullptr) {
		return false;
	}
	return !t->Named.type_name->TypeName.is_type_alias;
}

gb_internal bool check_transmute(CheckerContext *c, Ast *node, Operand *o, Type *t, bool forbid_identical = false) {
	if (!is_operand_value(*o)) {
		error(o->expr, "'transmute' can only be applied to values");
		o->mode = Addressing_Invalid;
		return false;
	}

	Operand src = *o;

	Type *src_t = o->type;
	Type *dst_t = t;
	Type *src_bt = base_type(src_t);
	Type *dst_bt = base_type(dst_t);

	if (is_type_untyped(src_t)) {
		gbString expr_str = expr_to_string(o->expr);
		error(o->expr, "Cannot transmute untyped expression: '%s'", expr_str);
		gb_string_free(expr_str);
		o->mode = Addressing_Invalid;
		o->expr = node;
		return false;
	}

	if (dst_bt == nullptr || dst_bt == t_invalid) {
		GB_ASSERT(global_error_collector.count != 0);

		o->mode = Addressing_Invalid;
		o->expr = node;
		return false;
	}

	if (src_bt == nullptr || src_bt == t_invalid) {
		// NOTE(bill): this should be an error
		GB_ASSERT(global_error_collector.count != 0);
		o->mode = Addressing_Value;
		o->expr = node;
		o->type = dst_t;
		return true;
	}

	if (is_type_proc(src_bt) && is_type_polymorphic(src_bt)) {
		gbString expr_str = expr_to_string(o->expr);
		gbString type_str = type_to_string(src_t);
		error(o->expr, "Cannot transmute the non-specialized polymorphic procedure '%s' of type '%s'", expr_str, type_str);
		gb_string_free(type_str);
		gb_string_free(expr_str);
		o->mode = Addressing_Invalid;
		o->expr = node;
		return false;
	}


	i64 srcz = type_size_of(src_t);
	i64 dstz = type_size_of(dst_t);
	if (srcz != dstz) {
		gbString expr_str = expr_to_string(o->expr);
		gbString type_str = type_to_string(dst_t);
		error(o->expr, "Cannot transmute '%s' to '%s', %lld vs %lld bytes", expr_str, type_str, cast(long long)srcz, cast(long long)dstz);
		gb_string_free(type_str);
		gb_string_free(expr_str);
		o->mode = Addressing_Invalid;
		o->expr = node;
		return false;
	}

	o->expr = node;
	o->type = dst_t;
	if (o->mode == Addressing_Constant) {
		if (are_types_identical(src_bt, dst_bt)) {
			return true;
		}
		if ((is_type_integer(src_t) || is_type_bit_set(src_t)) &&
		    (is_type_integer(dst_t) || is_type_bit_set(dst_t))) {
			bool src_unsigned = is_type_unsigned(src_t) || is_type_bit_set(src_t);
			bool dst_unsigned = is_type_unsigned(dst_t) || is_type_bit_set(dst_t);
			if (types_have_same_internal_endian(src_t, dst_t)) {
				ExactValue src_v = exact_value_to_integer(o->value);
				GB_ASSERT(src_v.kind == ExactValue_Integer || src_v.kind == ExactValue_Invalid);
				BigInt v = big_int_make(&src_v.value_integer);

				BigInt smax = {};
				BigInt umax = {};

				big_int_from_u64(&smax, 0);
				big_int_not(&smax, &smax, cast(i32)(srcz*8 - 1), false);

				big_int_from_u64(&umax, 1);
				BigInt sz_in_bits = big_int_make_i64(srcz*8);
				big_int_shl_eq(&umax, &sz_in_bits);

				if (src_unsigned && !dst_unsigned) {
					if (big_int_cmp(&v, &smax) > 0) {
						big_int_sub_eq(&v, &umax);
					}
				} else if (!src_unsigned && dst_unsigned) {
					if (big_int_is_neg(&v)) {
						big_int_add_eq(&v, &umax);
					}
				}

				o->value.kind = ExactValue_Integer;
				o->value.value_integer = v;
				return true;
			}
		}
	} else {
		// If we check polymorphic procedures, we risk erring on
		// identical casts that cannot be foreseen or otherwise
		// forbidden, so just skip them.
		if (forbid_identical && check_vet_flags(c) & VetFlag_Cast &&
		    (c->curr_proc_sig == nullptr || !is_type_polymorphic_or_specialized_proc(c->curr_proc_sig)) &&
		    check_is_castable_to(c, &src, dst_t)) {
			if (are_types_identical(src_t, dst_t)) {
				gbString oper_str = expr_to_string(o->expr);
				gbString to_type  = type_to_string(dst_t);
				error(o->expr, "Unneeded transmute of '%s' to identical type '%s'", oper_str, to_type);
				gb_string_free(oper_str);
				gb_string_free(to_type);
			} else if (is_type_internally_pointer_like(src_t) &&
			           is_type_internally_pointer_like(dst_t)) {
				error(o->expr, "Use of 'transmute' where 'cast' would be preferred since the types are pointer-like");
			} else if (!is_type_distinct_named(src_t) && !is_type_distinct_named(dst_t) &&
			           are_types_identical(src_bt, dst_bt)) {
				gbString oper_str = expr_to_string(o->expr);
				gbString to_type  = type_to_string(dst_t);
				error(o->expr, "Unneeded transmute of '%s' to identical type '%s'", oper_str, to_type);
				gb_string_free(oper_str);
				gb_string_free(to_type);
			} else if (is_type_integer(src_t) && is_type_integer(dst_t) &&
			           types_have_same_internal_endian(src_t, dst_t) &&
			           type_endian_kind_of(src_t) == type_endian_kind_of(dst_t)) {
				gbString oper_type = type_to_string(src_t);
				gbString to_type   = type_to_string(dst_t);
				error(o->expr, "Use of 'transmute' where 'cast' would be preferred since both are integers of the same endianness, from '%s' to '%s'", oper_type, to_type);
				gb_string_free(to_type);
				gb_string_free(oper_type);
			}
		}
	}

	o->mode = Addressing_Value;
	o->value = {};
	return true;
}

gb_internal bool check_binary_array_expr(CheckerContext *c, Token op, Operand *x, Operand *y) {
	if (is_type_array_like(x->type) || is_type_array_like(y->type)) {
		if (op.kind == Token_CmpAnd || op.kind == Token_CmpOr) {
			error(op, "Array programming is not allowed with the operator '%.*s'", LIT(op.string));
		}
	}
	if (is_type_array(x->type) && !is_type_array(y->type)) {
		if (check_is_assignable_to(c, y, x->type)) {
			if (check_binary_op(c, x, op)) {
				return true;
			}
		}
	}
	if (is_type_simd_vector(x->type) && !is_type_simd_vector(y->type)) {
		if (check_is_assignable_to(c, y, x->type)) {
			if (check_binary_op(c, x, op)) {
				return true;
			}
		}
	}
	return false;
}

gb_internal bool is_ise_expr(Ast *node) {
	node = unparen_expr(node);
	return node->kind == Ast_ImplicitSelectorExpr;
}

gb_internal bool arg_is_deferrable_untyped_expr(Ast *node) {
	if (node == nullptr) {
		return false;
	}
	node = unparen_expr(node);
	if (node == nullptr) {
		return false;
	}
	switch (node->kind) {
	case Ast_CompoundLit:
		return node->CompoundLit.type == nullptr;
	case Ast_ImplicitSelectorExpr:
		return true;
	case Ast_UnaryExpr: {
		Ast *expr = unparen_expr(node->UnaryExpr.expr);
		return node->UnaryExpr.op.kind == Token_And &&
		       expr != nullptr &&
		       expr->kind == Ast_CompoundLit &&
		       expr->CompoundLit.type == nullptr;
	}
	case Ast_TernaryIfExpr:
		return arg_is_deferrable_untyped_expr(node->TernaryIfExpr.x) &&
		       arg_is_deferrable_untyped_expr(node->TernaryIfExpr.y);
	case Ast_TernaryWhenExpr:
		return arg_is_deferrable_untyped_expr(node->TernaryWhenExpr.x) &&
		       arg_is_deferrable_untyped_expr(node->TernaryWhenExpr.y);
	}
	return false;
}

gb_internal isize first_non_deferrable_arg(Slice<Ast *> const &args) {
	for_array(i, args) {
		if (!arg_is_deferrable_untyped_expr(args[i])) {
			return i;
		}
	}
	return 0;
}

gb_internal bool can_use_other_type_as_type_hint(bool use_lhs_as_type_hint, Type *other_type) {
	if (use_lhs_as_type_hint) { // RHS in this case
		return other_type != nullptr && other_type != t_invalid && is_type_typed(other_type);
	}
	return false;
}

gb_internal Type *check_matrix_type_hint(Type *matrix, Type *type_hint) {
	Type *xt = base_type(matrix);
	if (type_hint != nullptr) {
		Type *th = base_type(type_hint);
		if (are_types_identical(th, xt)) {
			return type_hint;
		} else if (xt->kind == Type_Matrix && th->kind == Type_Matrix) {
			if (!are_types_identical(xt->Matrix.elem, th->Matrix.elem)) {
				// ignore
			} else if (xt->Matrix.row_count == th->Matrix.row_count &&
			           xt->Matrix.column_count == th->Matrix.column_count &&
			           xt->Matrix.is_row_major == th->Matrix.is_row_major) {
				return type_hint;
			}
		} else if (xt->kind == Type_Matrix && th->kind == Type_Array) {
			if (!are_types_identical(xt->Matrix.elem, th->Array.elem)) {
				// ignore
			} else if (xt->Matrix.row_count == 1 && xt->Matrix.column_count == th->Array.count) {
				return type_hint;
			} else if (xt->Matrix.column_count == 1 && xt->Matrix.row_count == th->Array.count) {
				return type_hint;
			}
		}
	}
	return matrix;
}


gb_internal void check_binary_matrix(CheckerContext *c, Token const &op, Operand *x, Operand *y, Type *type_hint, bool use_lhs_as_type_hint) {
	if (!check_binary_op(c, x, op)) {
		x->mode = Addressing_Invalid;
		return;
	}

	Type *xt = base_type(x->type);
	Type *yt = base_type(y->type);

	if (is_type_matrix(x->type)) {
		GB_ASSERT(xt->kind == Type_Matrix);
		if (op.kind == Token_Mul) {
			if (yt->kind == Type_Matrix) {
				if (!are_types_identical(xt->Matrix.elem, yt->Matrix.elem)) {
					goto matrix_error;
				}

				if (xt->Matrix.column_count != yt->Matrix.row_count) {
					goto matrix_error;
				}

				if (xt->Matrix.is_row_major != yt->Matrix.is_row_major) {
					goto matrix_error;
				}

				x->mode = Addressing_Value;
				if (are_types_identical(xt, yt)) {
					if (are_types_identical(x->type, y->type)) {
						return;
					}
					if (!is_type_named(x->type) && is_type_named(y->type)) {
						// prefer the named type
						x->type = y->type;
					}
				} else {
					// the result takes its rows from one operand and its columns from the other,
					// so it can be larger than either. Each dimension is at least
					// MATRIX_ELEMENT_COUNT_MIN, so testing them first keeps the product in range.
					i64 row_count    = xt->Matrix.row_count;
					i64 column_count = yt->Matrix.column_count;
					if (row_count    > MATRIX_ELEMENT_COUNT_MAX ||
					    column_count > MATRIX_ELEMENT_COUNT_MAX ||
					    row_count*column_count > MATRIX_ELEMENT_COUNT_MAX) {
						error(x->expr, "Matrix multiplication result exceeds the maximum matrix element count, got %lld, expected a maximum of %d", cast(long long)(row_count*column_count), MATRIX_ELEMENT_COUNT_MAX);
						x->mode = Addressing_Invalid;
						x->type = t_invalid;
						return;
					}

					bool is_row_major = xt->Matrix.is_row_major && yt->Matrix.is_row_major;
					x->type = alloc_type_matrix(xt->Matrix.elem, row_count, column_count, nullptr, nullptr, is_row_major);
				}
				goto matrix_success;
			} else if (yt->kind == Type_Array) {
				if (!are_types_identical(xt->Matrix.elem, yt->Array.elem)) {
					goto matrix_error;
				}

				if (xt->Matrix.column_count != yt->Array.count) {
					goto matrix_error;
				}

				// Treat arrays as column vectors
				x->mode = Addressing_Value;
				if (xt->Matrix.row_count == yt->Array.count) {
					x->type = y->type;
				} else {
					x->type = alloc_type_matrix(xt->Matrix.elem, xt->Matrix.row_count, 1, nullptr, nullptr, xt->Matrix.is_row_major);
				}
				goto matrix_success;
			}
		}
		if (!are_types_identical(xt, yt)) {
			goto matrix_error;
		}
		x->mode = Addressing_Value;
		x->type = xt;
		goto matrix_success;
	} else {
		GB_ASSERT(!is_type_matrix(xt));
		GB_ASSERT(is_type_matrix(yt));

		if (op.kind == Token_Mul) {
			// NOTE(bill): no need to handle the matrix case here since it should be handled above
			if (xt->kind == Type_Array) {
				if (!are_types_identical(yt->Matrix.elem, xt->Array.elem)) {
					goto matrix_error;
				}

				if (xt->Array.count != yt->Matrix.row_count) {
					goto matrix_error;
				}

				// Treat arrays as row vectors
				x->mode = Addressing_Value;
				if (yt->Matrix.column_count == xt->Array.count) {
					x->type = x->type;
				} else {
					x->type = alloc_type_matrix(yt->Matrix.elem, 1, yt->Matrix.column_count, nullptr, nullptr, yt->Matrix.is_row_major);
				}
				goto matrix_success;
			} else if (are_types_identical(yt->Matrix.elem, xt)) {
				x->type = check_matrix_type_hint(y->type, type_hint);
				return;
			}
		}
		if (!are_types_identical(xt, yt)) {
			goto matrix_error;
		}
		x->mode = Addressing_Value;
		x->type = xt;
		goto matrix_success;
	}

matrix_success:
	x->type = check_matrix_type_hint(x->type, type_hint);
	return;


matrix_error:
	gbString xts = type_to_string(x->type);
	gbString yts = type_to_string(y->type);
	gbString expr_str = expr_to_string(x->expr);
	error(op, "Mismatched types in binary matrix expression '%s' for operator '%.*s' : '%s' vs '%s'", expr_str, LIT(op.string), xts, yts);
	gb_string_free(expr_str);
	gb_string_free(yts);
	gb_string_free(xts);
	x->type = t_invalid;
	x->mode = Addressing_Invalid;
	return;

}

gb_internal void check_binary_expr_dependency(CheckerContext *c, Token op, Type *bt, bool REQUIRE) {
	if (op.kind == Token_Mod    || op.kind == Token_ModEq ||
	    op.kind == Token_ModMod || op.kind == Token_ModModEq) {
		if (bt->kind == Type_Basic) switch (bt->Basic.kind) {
		case Basic_u128: add_package_dependency(c, "runtime", "umodti3", REQUIRE); break;
		case Basic_i128: add_package_dependency(c, "runtime", "modti3",  REQUIRE); break;
		}
	} else if (op.kind == Token_Quo || op.kind == Token_QuoEq) {
		if (bt->kind == Type_Basic) switch (bt->Basic.kind) {
		case Basic_complex32:     add_package_dependency(c, "runtime", "quo_complex32");     break;
		case Basic_complex64:     add_package_dependency(c, "runtime", "quo_complex64");     break;
		case Basic_complex128:    add_package_dependency(c, "runtime", "quo_complex128");    break;
		case Basic_quaternion64:  add_package_dependency(c, "runtime", "quo_quaternion64");  break;
		case Basic_quaternion128: add_package_dependency(c, "runtime", "quo_quaternion128"); break;
		case Basic_quaternion256: add_package_dependency(c, "runtime", "quo_quaternion256"); break;

		case Basic_u128: add_package_dependency(c, "runtime", "udivti3", REQUIRE); break;
		case Basic_i128: add_package_dependency(c, "runtime", "divti3",  REQUIRE); break;
		}
	} else if (op.kind == Token_Mul || op.kind == Token_MulEq) {
		if (bt->kind == Type_Basic) switch (bt->Basic.kind) {
		case Basic_quaternion64:  add_package_dependency(c, "runtime", "mul_quaternion64");  break;
		case Basic_quaternion128: add_package_dependency(c, "runtime", "mul_quaternion128"); break;
		case Basic_quaternion256: add_package_dependency(c, "runtime", "mul_quaternion256"); break;


		case Basic_u128:
		case Basic_i128:
			if (is_arch_wasm()) {
				add_package_dependency(c, "runtime", "__multi3", REQUIRE);
			}
			break;
		}
	} else if (op.kind == Token_Shl || op.kind == Token_ShlEq) {
		if (bt->kind == Type_Basic) switch (bt->Basic.kind) {
		case Basic_u128:
		case Basic_i128:
			if (is_arch_wasm()) {
				add_package_dependency(c, "runtime", "__ashlti3", REQUIRE);
			}
			break;
		}
	} else if (op.kind == Token_Shr || op.kind == Token_ShrEq) {
		if (bt->kind == Type_Basic && is_arch_wasm()) switch (bt->Basic.kind) {
		case Basic_u128: add_package_dependency(c, "runtime", "__lshrti3", REQUIRE); break;
		case Basic_i128: add_package_dependency(c, "runtime", "__ashrti3", REQUIRE); break;
		}
	}
}

gb_internal void check_binary_expr(CheckerContext *c, Operand *x, Ast *node, Type *type_hint, bool use_lhs_as_type_hint=false) {
	GB_ASSERT(node->kind == Ast_BinaryExpr);
	Operand y_ = {}, *y = &y_;

	ast_node(be, BinaryExpr, node);

	defer({
		node->viral_state_flags |= be->left->viral_state_flags;
		node->viral_state_flags |= be->right->viral_state_flags;
	});

	Token op = be->op;
	switch (op.kind) {
	case Token_CmpEq:
	case Token_NotEq: {
		// NOTE(bill): Allow comparisons between types
		if (arg_is_deferrable_untyped_expr(be->left) &&
		    !arg_is_deferrable_untyped_expr(be->right)) {
			check_expr_or_type(c, y, be->right, nullptr /* ignore type hint */);
			check_expr_or_type(c, x, be->left, y->type);
		} else {
			check_expr_or_type(c, x, be->left, nullptr /* ignore type hint */);
			check_expr_or_type(c, y, be->right, x->type);
		}
		bool xt = x->mode == Addressing_Type;
		bool yt = y->mode == Addressing_Type;
		// If only one is a type, this is an error
		if (xt ^ yt) {
			GB_ASSERT(xt != yt);
			if (xt) {
				if (!is_type_typeid(y->type)) {
					error_operand_not_expression(x);
				}
			}
			if (yt) {
				if (!is_type_typeid(x->type)) {
					error_operand_not_expression(y);
				}
			}
		}

		break;
	}

	case Token_in:
	case Token_not_in:
	{
		// IMPORTANT NOTE(bill): This uses right-left evaluation in type checking only no in
		check_expr(c, y, be->right);
		Type *rhs_type = type_deref(y->type);
		if (rhs_type == nullptr) {
			error(y->expr, "Cannot use '%.*s' on an expression with no value", LIT(op.string));
			x->mode = Addressing_Invalid;
			x->expr = node;
			return;
		}

		if (is_type_bit_set(rhs_type)) {
			Type *elem = base_type(rhs_type)->BitSet.elem;
			Type *type_hint = elem;
			Ast *left = unparen_expr(be->left);
			if (left != nullptr && left->kind == Ast_CompoundLit) {
				type_hint = rhs_type;
			}
			check_expr_with_type_hint(c, x, left, type_hint);
		} else if (is_type_map(rhs_type)) {
			Type *key = base_type(rhs_type)->Map.key;
			check_expr_with_type_hint(c, x, be->left, key);
		} else {
			check_expr(c, x, be->left);
		}

		if (x->mode == Addressing_Invalid) {
			return;
		}
		if (y->mode == Addressing_Invalid) {
			x->mode = Addressing_Invalid;
			x->expr = y->expr;
			return;
		}

		if (is_type_map(rhs_type)) {
			Type *yt = base_type(rhs_type);
			if (op.kind == Token_in) {
				check_assignment(c, x, yt->Map.key, str_lit("map 'in'"));
			} else {
				check_assignment(c, x, yt->Map.key, str_lit("map 'not_in'"));
			}

			add_map_get_dependencies(c);
		} else if (is_type_bit_set(rhs_type)) {
			Type *yt = base_type(rhs_type);

			if (op.kind == Token_in) {
				check_assignment(c, x, yt->BitSet.elem, str_lit("bit_set 'in'"));
			} else {
				check_assignment(c, x, yt->BitSet.elem, str_lit("bit_set 'not_in'"));
			}
			if (x->mode == Addressing_Constant && y->mode == Addressing_Constant) {
				ExactValue k = exact_value_to_integer(x->value);
				ExactValue v = exact_value_to_integer(y->value);
				GB_ASSERT(k.kind == ExactValue_Integer);
				GB_ASSERT(v.kind == ExactValue_Integer);
				i64 key = big_int_to_i64(&k.value_integer);
				i64 lower = yt->BitSet.lower;
				i64 upper = yt->BitSet.upper;

				if (lower <= key && key <= upper) {
					BigInt idx = big_int_make_i64(key - lower);
					BigInt bit = big_int_make_i64(1);
					big_int_shl_eq(&bit, &idx);

					BigInt mask = {};
					big_int_and(&mask, &bit, &v.value_integer);

					x->mode = Addressing_Constant;
					x->type = t_untyped_bool;
					if (op.kind == Token_in) {
						x->value = exact_value_bool(!big_int_is_zero(&mask));
					} else {
						x->value = exact_value_bool(big_int_is_zero(&mask));
					}
					x->expr = node;
					return;
				} else {
					error(x->expr, "key '%lld' out of range of bit set, %lld..%lld", cast(long long)key, cast(long long)lower, cast(long long)upper);
					x->mode = Addressing_Invalid;
				}
			}
		} else {
			gbString t = type_to_string(y->type);
			error(x->expr, "expected either a map or bitset for 'in', got %s", t);
			gb_string_free(t);
			x->expr = node;
			x->mode = Addressing_Invalid;
			return;
		}
		if (x->mode != Addressing_Invalid) {
			x->mode = Addressing_Value;
			x->type = t_untyped_bool;
		}
		x->expr = node;

		return;
	}

	default: {
		bool right_first = is_ise_expr(be->left);
		if (type_hint == nullptr || token_is_comparison(op.kind)) {
			// NOTE(bill): '{...}' keeps an outer type hint, e.g. `v: [2]f32 = {1, 2} * scalar`
			right_first = arg_is_deferrable_untyped_expr(be->left) &&
			              !arg_is_deferrable_untyped_expr(be->right);
		}
		if (right_first) {
			check_expr_or_type(c, y, be->right, token_is_comparison(op.kind) ? nullptr : type_hint);

			if (can_use_other_type_as_type_hint(use_lhs_as_type_hint, y->type)) { // RHS in this case
				check_expr_or_type(c, x, be->left, y->type);
			} else {
				check_expr_with_type_hint(c, x, be->left, type_hint);
			}
		} else {
			check_expr_with_type_hint(c, x, be->left, type_hint);
			if (can_use_other_type_as_type_hint(use_lhs_as_type_hint, x->type)) {
				check_expr_with_type_hint(c, y, be->right, x->type);
			} else {
				check_expr_with_type_hint(c, y, be->right, token_is_comparison(op.kind) ? nullptr : type_hint);
			}
		}
		break;
	}
	}
	if (x->mode == Addressing_Invalid) {
		return;
	}
	if (y->mode == Addressing_Invalid) {
		x->mode = Addressing_Invalid;
		x->expr = y->expr;
		return;
	}

	if (x->mode == Addressing_Builtin) {
		x->mode = Addressing_Invalid;
		error(x->expr, "built-in expression in binary expression");
		return;
	}
	if (y->mode == Addressing_Builtin) {
		x->mode = Addressing_Invalid;
		error(y->expr, "built-in expression in binary expression");
		return;
	}
	if (x->mode == Addressing_ProcGroup) {
		x->mode = Addressing_Invalid;
		if (x->proc_group != nullptr) {
			error(x->expr, "procedure group '%.*s' used in binary expression", LIT(x->proc_group->token.string));
		} else {
			error(x->expr, "procedure group used in binary expression");
		}
		return;
	}
	if (y->mode == Addressing_ProcGroup) {
		x->mode = Addressing_Invalid;
		if (x->proc_group != nullptr) {
			error(y->expr, "procedure group '%.*s' used in binary expression", LIT(y->proc_group->token.string));
		} else {
			error(y->expr, "procedure group used in binary expression");
		}
		return;
	}

	bool REQUIRE = true;
	Type *btx = base_type(x->type);
	Type *bty = base_type(y->type);
	check_binary_expr_dependency(c, op, btx, REQUIRE);
	check_binary_expr_dependency(c, op, bty, REQUIRE);

	if (token_is_shift(op.kind)) {
		check_shift(c, x, y, node, type_hint);
		return;
	}

	switch (op.kind) {
	case Token_Quo:
	case Token_Mod:
	case Token_ModMod:
	case Token_QuoEq:
	case Token_ModEq:
	case Token_ModModEq:
		if (is_type_integer(y->type) && !is_type_untyped(y->type) &&
		    is_type_float(x->type)   &&  is_type_untyped(x->type)) {
		    	char const *suggestion = "\tSuggestion: Try explicitly casting the constant value for clarity";

		    	gbString t = type_to_string(y->type);
			if (x->value.kind != ExactValue_Invalid) {
				gbString s = exact_value_to_string(x->value);
				warning(node, "Dividing an untyped float '%s' by '%s' will perform integer division\n%s", s, t, suggestion);
				gb_string_free(s);
			} else {
				warning(node, "Dividing an untyped float by '%s' will perform integer division\n%s", t, suggestion);
			}
			gb_string_free(t);
		}
		break;
	}

	convert_to_typed(c, x, y->type);
	if (x->mode == Addressing_Invalid) {
		return;
	}
	convert_to_typed(c, y, x->type);
	if (y->mode == Addressing_Invalid) {
		x->mode = Addressing_Invalid;
		return;
	}



	if (token_is_comparison(op.kind)) {
		check_comparison(c, node, x, y, op.kind);
		return;
	}

	if (check_binary_array_expr(c, op, x, y)) {
		x->mode = Addressing_Value;
		x->type = x->type;
		return;
	}
	if (check_binary_array_expr(c, op, y, x)) {
		x->mode = Addressing_Value;
		x->type = y->type;
		return;
	}
	if (is_type_matrix(x->type) || is_type_matrix(y->type)) {
		check_binary_matrix(c, op, x, y, type_hint, use_lhs_as_type_hint);
		x->expr = node;
		return;
	}

	if ((op.kind == Token_CmpAnd || op.kind == Token_CmpOr) &&
	    is_type_boolean(x->type) && is_type_boolean(y->type)) {
	    	// NOTE(bill, 2022-06-26)
	    	// Allow any boolean types within `&&` and `||`
	    	// This is an exception to all other binary expressions since the result
	    	// of a comparison will always be an untyped boolean, and allowing
	    	// any boolean between these two simplifies a lot of expressions
	} else if (!are_types_identical(x->type, y->type)) {
		if (x->type != t_invalid &&
		    y->type != t_invalid) {
			gbString xt = type_to_string(x->type);
			gbString yt = type_to_string(y->type);
			gbString expr_str = expr_to_string(node);
			error(op, "Mismatched types in binary expression '%s' : '%s' vs '%s'", expr_str, xt, yt);
			gb_string_free(expr_str);
			gb_string_free(yt);
			gb_string_free(xt);
		}
		x->mode = Addressing_Invalid;
		return;
	}

	if (!check_binary_op(c, x, op)) {
		x->mode = Addressing_Invalid;
		return;
	}

	switch (op.kind) {
	case Token_Quo:
	case Token_Mod:
	case Token_ModMod:
	case Token_QuoEq:
	case Token_ModEq:
	case Token_ModModEq:
		if ((x->mode == Addressing_Constant || is_type_integer(x->type)) &&
		    y->mode == Addressing_Constant) {
			bool fail = false;
			switch (y->value.kind) {
			case ExactValue_Integer:
				if (big_int_is_zero(&y->value.value_integer)) {
					fail = true;
				}
				break;
			case ExactValue_Float:
				if (y->value.value_float == 0.0) {
					fail = true;
				}
				break;
			case ExactValue_Rational:
				if (big_int_is_zero(&y->value.value_rational->num)) {
					fail = true;
				}
				break;
			}

			if (fail) {
				if (is_type_integer(x->type) || (x->mode == Addressing_Constant && x->value.kind == ExactValue_Integer)) {
					if (check_for_integer_division_by_zero(c, node) != IntegerDivisionByZero_Trap) {
						// Okay
						break;
					}
				}

				switch (op.kind) {
				case Token_Mod:
				case Token_ModMod:
				case Token_ModEq:
				case Token_ModModEq:
					error(y->expr, "Division by zero through '%.*s' not allowed", LIT(token_strings[op.kind]));
					break;
				case Token_Quo:
				case Token_QuoEq:
					error(y->expr, "Division by zero not allowed");
					break;
				}
				x->mode = Addressing_Invalid;
				return;
			}
		}
		break;

	case Token_CmpAnd:
	case Token_CmpOr:
		if (be->left->viral_state_flags & ViralStateFlag_ContainsDeferredProcedure) {
			error(be->left, "Procedure calls that have an associated deferred procedure are not allowed within logical binary expressions");
		}
		if (be->right->viral_state_flags & ViralStateFlag_ContainsDeferredProcedure) {
			error(be->right, "Procedure calls that have an associated deferred procedure are not allowed within logical binary expressions");
		}
		break;

	}

	if (x->mode == Addressing_Constant &&
	    y->mode == Addressing_Constant) {
		ExactValue a = x->value;
		ExactValue b = y->value;

		if (!is_type_constant_type(x->type)) {
			x->mode = Addressing_Value;
			return;
		}

		if (op.kind == Token_Quo && is_type_integer(x->type)) {
			op.kind = Token_QuoEq; // NOTE(bill): Hack to get division of integers
		}

		if (is_type_bit_set(x->type)) {
			switch (op.kind) {
			case Token_Add: op.kind = Token_Or;     break;
			case Token_Sub: op.kind = Token_AndNot; break;
			}
		}

		match_exact_values(&a, &b);


		IntegerDivisionByZeroKind zero_behaviour = check_for_integer_division_by_zero(c, node);
		if (zero_behaviour != IntegerDivisionByZero_Trap &&
		    b.kind == ExactValue_Integer && big_int_is_zero(&b.value_integer) &&
		    (op.kind == Token_QuoEq || op.kind == Token_Mod || op.kind == Token_ModMod)) {
		    	if (op.kind == Token_QuoEq) {
		    		switch (zero_behaviour) {
		    		case IntegerDivisionByZero_Zero:
			    		// x/0 == 0
					x->value = b;
					break;
				case IntegerDivisionByZero_Self:
			    		// x/0 == x
					x->value = a;
					break;
				case IntegerDivisionByZero_AllBits:
			    		// x/0 == 0b111...111
			    		if (is_type_untyped(x->type)) {
			    			x->value = exact_value_i64(-1);
			    		} else {
						x->value = exact_unary_operator_value(Token_Xor, b, cast(i32)(8*type_size_of(x->type)), is_type_unsigned(x->type));
					}
					break;
				}
			} else {
		    		/*
					NOTE(bill): @integer division by zero rules

		    			truncated: r = a - b*trunc(a/b)
		    			floored:   r = a - b*floor(a/b)

		    			If and only if (⟺) a/0 == 0,        then (a%0 == a) or (a%%0 == a)
		    			If and only if (⟺) a/0 == a,        then (a%0 == 0) or (a%%0 == 0)
		    			If and only if (⟺) a/0 == 0b111..., then (a%0 == a) or (a%%0 == a)
		    		*/

				switch (zero_behaviour) {
				case IntegerDivisionByZero_Zero:
				case IntegerDivisionByZero_AllBits:
			    		// x%0 == x
					x->value = a;
					break;
				case IntegerDivisionByZero_Self:
			    		// x%0 == 0
					x->value = b;
					break;
				}
			}
		} else if (is_type_array_like(x->type)) {
			x->mode = Addressing_Value;
			return;
		} else {
			x->value = exact_binary_operator_value(op.kind, a, b);
		}

		if (is_type_typed(x->type)) {
			if (node != nullptr) {
				x->expr = node;
			}
			check_is_expressible(c, x, x->type);
		}
		return;
	} else if (is_type_string(x->type)) {
		error(node, "String concatenation is only allowed with constant strings");
		x->mode = Addressing_Invalid;
		return;
	}

	x->mode = Addressing_Value;
}

gb_internal Operand make_operand_from_node(Ast *node) {
	GB_ASSERT(node != nullptr);
	Operand x = {};
	x.expr  = node;
	x.mode  = node->tav.mode;
	x.type  = node->tav.type;
	x.value = node->tav.value();
	return x;
}


gb_internal void update_untyped_expr_type(CheckerContext *c, Ast *e, Type *type, bool final) {
	GB_ASSERT(e != nullptr);
	ExprInfo *old = check_get_expr_info(c, e);
	if (old == nullptr) {
		if (type != nullptr && type != t_invalid) {
			if (e->tav.type == nullptr || e->tav.type == t_invalid) {
				add_type_and_value(c, e, e->tav.mode, type ? type : e->tav.type, e->tav.value());
				if (e->kind == Ast_TernaryIfExpr) {
					update_untyped_expr_type(c, e->TernaryIfExpr.x, type, final);
					update_untyped_expr_type(c, e->TernaryIfExpr.y, type, final);
				}
			}
		}
		return;
	}

	switch (e->kind) {
	case_ast_node(ue, UnaryExpr, e);
		if (old->value.kind != ExactValue_Invalid) {
			// NOTE(bill): if 'e' is constant, the operands will be constant too.
			// They don't need to be updated as they will be updated later and
			// checked at the end of general checking stage.
			break;
		}
		update_untyped_expr_type(c, ue->expr, type, final);
	case_end;

	case_ast_node(be, BinaryExpr, e);
		if (old->value.kind != ExactValue_Invalid) {
			// See above note in UnaryExpr case
			break;
		}
		if (token_is_comparison(be->op.kind)) {
			// NOTE(bill): Do nothing as the types are fine
		} else if (token_is_shift(be->op.kind)) {
			update_untyped_expr_type(c, be->left, type, final);
		} else {
			update_untyped_expr_type(c, be->left,  type, final);
			update_untyped_expr_type(c, be->right, type, final);
		}
	case_end;

	case_ast_node(te, TernaryIfExpr, e);
		if (old->value.kind != ExactValue_Invalid) {
			// See above note in UnaryExpr case
			break;
		}

		// NOTE(bill): This is a bit of a hack to get around the edge cases of ternary if expressions
		// having an untyped value
		Operand x = make_operand_from_node(te->x);
		Operand y = make_operand_from_node(te->y);
		if (x.mode != Addressing_Constant || check_is_expressible(c, &x, type)) {
			update_untyped_expr_type(c, te->x, type, final);
		}
		if (y.mode != Addressing_Constant || check_is_expressible(c, &y, type)) {
			update_untyped_expr_type(c, te->y, type, final);
		}

	case_end;

	case_ast_node(te, TernaryWhenExpr, e);
		if (old->value.kind != ExactValue_Invalid) {
			// See above note in UnaryExpr case
			break;
		}

		update_untyped_expr_type(c, te->x, type, final);
		update_untyped_expr_type(c, te->y, type, final);
	case_end;

	case_ast_node(ore, OrReturnExpr, e);
		if (old->value.kind != ExactValue_Invalid) {
			// See above note in UnaryExpr case
			break;
		}

		update_untyped_expr_type(c, ore->expr, type, final);
	case_end;

	case_ast_node(obe, OrBranchExpr, e);
		if (old->value.kind != ExactValue_Invalid) {
			// See above note in UnaryExpr case
			break;
		}

		update_untyped_expr_type(c, obe->expr, type, final);
	case_end;

	case_ast_node(oee, OrElseExpr, e);
		if (old->value.kind != ExactValue_Invalid) {
			// See above note in UnaryExpr case
			break;
		}

		update_untyped_expr_type(c, oee->x, type, final);
		update_untyped_expr_type(c, oee->y, type, final);
	case_end;

	case_ast_node(pe, ParenExpr, e);
		update_untyped_expr_type(c, pe->expr, type, final);
	case_end;
	}

	if (!final && is_type_untyped(type)) {
		old->type = base_type(type);
		return;
	}

	// We need to remove it and then give it a new one
	check_remove_expr_info(c, e);

	if (old->is_lhs && !is_type_integer(type)) {
		gbString expr_str = expr_to_string(e);
		gbString type_str = type_to_string(type);
		error(e, "Shifted operand %s must be an integer, got %s", expr_str, type_str);
		gb_string_free(type_str);
		gb_string_free(expr_str);
		return;
	}

	add_type_and_value(c, e, old->mode, type, old->value);
}

gb_internal void update_untyped_expr_value(CheckerContext *c, Ast *e, ExactValue value) {
	GB_ASSERT(e != nullptr);
	ExprInfo *found = check_get_expr_info(c, e);
	if (found) {
		found->value = value;
	}
}

gb_internal void convert_untyped_error(CheckerContext *c, Operand *operand, Type *target_type, bool ignore_error_block=false) {
	gbString expr_str = expr_to_string(operand->expr);
	gbString type_str = type_to_string(target_type);
	gbString from_type_str = type_to_string(operand->type);

	char suggestion_buf[64] = {};
	char const *extra_text = "";
	if (char const *suggestion = zero_value_suggestion(operand, target_type)) {
		gb_snprintf(suggestion_buf, gb_size_of(suggestion_buf), " - Did you want '%s'?", suggestion);
		extra_text = suggestion_buf;
	}

	if (!ignore_error_block) {
		begin_error_block();
	}

	error(operand->expr, "Cannot convert untyped value '%s' to '%s' from '%s'%s", expr_str, type_str, from_type_str, extra_text);
	if (operand->value.kind == ExactValue_String) {
		String key = operand->value.value_string;
		if (is_type_string(operand->type) && is_type_enum(target_type)) {
			Type *et = base_type(target_type);
			check_did_you_mean_type(key, et->Enum.fields, ".");
		}
	}

	gb_string_free(from_type_str);
	gb_string_free(type_str);
	gb_string_free(expr_str);
	operand->mode = Addressing_Invalid;

	if (!ignore_error_block) {
		end_error_block();
	}

}

gb_internal ExactValue convert_exact_value_for_type(ExactValue v, Type *type) {
	Type *t = core_type(type);
	if (is_type_boolean(t)) {
		// v = exact_value_to_boolean(v);
	} else if (is_type_float(t)) {
		v = exact_value_to_float(v);
	} else if (is_type_integer(t)) {
		v = exact_value_to_integer(v);
	} else if (is_type_pointer(t)) {
		v = exact_value_to_integer(v);
	} else if (is_type_complex(t)) {
		v = exact_value_to_complex(v);
	} else if (is_type_quaternion(t)) {
		v = exact_value_to_quaternion(v);
	}
	return v;
}

gb_internal void convert_to_typed(CheckerContext *c, Operand *operand, Type *target_type, bool no_final_update) {
	if (target_type == nullptr || operand->mode == Addressing_Invalid ||
	    operand->mode == Addressing_Type ||
	    is_type_typed(operand->type) ||
	    target_type == t_invalid) {
		return;
	}

	if (is_type_untyped(target_type)) {
		GB_ASSERT(operand->type->kind == Type_Basic);
		GB_ASSERT(target_type->kind == Type_Basic);
		BasicKind x_kind = operand->type->Basic.kind;
		BasicKind y_kind = target_type->Basic.kind;
		if (is_type_numeric(operand->type) && is_type_numeric(target_type)) {
			if (x_kind < y_kind) {
				operand->type = target_type;
				update_untyped_expr_type(c, operand->expr, target_type, false);
			}
		} else if (x_kind != y_kind) {
			convert_untyped_error(c, operand, target_type);
			return;
		}
		return;
	}

	Type *t = base_type(target_type);
	if (c->in_enum_type) {
		t = core_type(target_type);
	}

	switch (t->kind) {
	case Type_Basic:
		if (operand->mode == Addressing_Constant) {
			check_is_expressible(c, operand, target_type);
			if (operand->mode == Addressing_Invalid) {
				return;
			}
			update_untyped_expr_value(c, operand->expr, operand->value);
		}

		switch (operand->type->Basic.kind) {
		case Basic_UntypedBool:
			if (!is_type_boolean(target_type)) {
				convert_untyped_error(c, operand, target_type);
				return;
			}
			break;
		case Basic_UntypedInteger:
		case Basic_UntypedFloat:
		case Basic_UntypedComplex:
		case Basic_UntypedQuaternion:
		case Basic_UntypedRune:
			if (!is_type_numeric(target_type)) {
				convert_untyped_error(c, operand, target_type);
				return;
			}
			break;

		case Basic_UntypedNil:
			if (is_type_any(target_type)) {
				// target_type = t_untyped_nil;
			} else if (is_type_cstring(target_type)) {
				// target_type = t_untyped_nil;
			} else if (is_type_cstring16(target_type)) {
				// target_type = t_untyped_nil;
			} else if (!type_has_nil(target_type)) {
				convert_untyped_error(c, operand, target_type);
				return;
			}
			break;
		}

		switch (operand->type->Basic.kind) {
		case Basic_UntypedFloat:
			check_update_float_precision(&operand->value, t);
			break;
		}
		break;

	case Type_Array: {
		Type *elem = base_array_type(t);
		if (check_is_assignable_to(c, operand, elem)) {
			elem = core_broadcastable_elem_type(elem);
			operand->mode = Addressing_Value;
			convert_to_typed(c, operand, elem, /*no_final_update*/true);
			if (is_type_union(elem) && !is_type_untyped_nil(operand->type)) {
				target_type = operand->type;
			}
		} else {
			if (operand->value.kind == ExactValue_String) {
				String s = operand->value.value_string;
				if (is_type_u8_array(t)) {
					if (s.len == t->Array.count) {
						break;
					}
				} else if (is_type_rune_array(t)) {
					isize rune_count = gb_utf8_strnlen(s.text, s.len);
					if (rune_count == t->Array.count) {
						break;
					}
				} else if (is_type_u16_array(t)) {
					String16 s = string_to_string16(heap_allocator(), operand->value.value_string);
					defer (gb_free(heap_allocator(), s.text));
					if (s.len == t->Array.count) {
						break;
					}
				}
			} else if (operand->value.kind == ExactValue_String16) {
				String16 s = operand->value.value_string16;
				if (is_type_u16_array(t)) {
					if (s.len == t->Array.count) {
						break;
					}
				}
			}
			convert_untyped_error(c, operand, target_type);
			return;
		}

		break;
	}

	case Type_SimdVector: {
		Type *elem = base_array_type(t);
		if (check_is_assignable_to(c, operand, elem)) {
			operand->mode = Addressing_Value;
			convert_to_typed(c, operand, elem, /*no_final_update*/true);
		} else {
			convert_untyped_error(c, operand, target_type);
			return;
		}

		break;
	}

	case Type_Matrix: {
		Type *elem = base_array_type(t);
		if (check_is_assignable_to(c, operand, elem)) {
			if (t->Matrix.row_count != t->Matrix.column_count) {
				ERROR_BLOCK();

				convert_untyped_error(c, operand, target_type, true);
				error_line("\tNote: Only a square matrix types can be initialized with a scalar value\n");
				return;
			} else {
				operand->mode = Addressing_Value;
				convert_to_typed(c, operand, elem, /*no_final_update*/true);
			}
		} else {
			convert_untyped_error(c, operand, target_type);
			return;
		}
		break;
	}


	case Type_Union:
		if (!is_operand_nil(*operand) && !is_operand_uninit(*operand)) {
			TEMPORARY_ALLOCATOR_GUARD();
			wait_for_record_signal(&t->Union.variants_wait_signal, &t->Union.checking_thread);

			isize count = t->Union.variants.count;
			ValidIndexAndScore *valids = temporary_alloc_array<ValidIndexAndScore>(count);
			isize valid_count = 0;
			isize first_success_index = -1;
			for_array(i, t->Union.variants) {
				Type *vt = t->Union.variants[i];
				i64 score = 0;
				if (check_is_assignable_to_with_score(c, operand, vt, &score, /*is_variadic*/false, /*allow_array_programming*/true, /*allow_unions*/t->Union.variants.count == 1)) {
					valids[valid_count].index = i;
					valids[valid_count].score = score;
					valid_count += 1;
					if (first_success_index < 0) {
						first_success_index = i;
					}
				}
			}

			if (valid_count > 1) {
				gb_sort_array(valids, valid_count, valid_index_and_score_cmp);
				i64 best_score = valids[0].score;
				for (isize i = 1; i < valid_count; i++) {
					auto v = valids[i];
					if (best_score > v.score) {
						valid_count = i;
						break;
					}
					best_score = v.score;
				}
				first_success_index = valids[0].index;
			}

			if (valid_count == 1) {
				Type *new_type = t->Union.variants[first_success_index];
				if (operand->mode != Addressing_Constant ||
				    !elem_type_can_be_constant(new_type)) {
					operand->mode = Addressing_Value;
				}
				convert_to_typed(c, operand, new_type, /*no_final_update*/true);
				target_type = operand->type;
				break;
			} else if (valid_count > 1) {
				ERROR_BLOCK();
				gbString type_str = type_to_string(target_type);
				defer (gb_string_free(type_str));

				GB_ASSERT(first_success_index >= 0);
				convert_untyped_error(c, operand, target_type, true);

				error_line("Ambiguous type conversion to '%s', which variant did you mean:\n\t", type_str);
				i32 j = 0;
				for (i32 i = 0; i < valid_count; i++) {
					ValidIndexAndScore valid = valids[i];
					if (j > 0 && valid_count > 2) error_line(", ");
					if (j == valid_count-1) {
						if (valid_count == 2) error_line(" ");
						error_line("or ");
					}
					gbString str = type_to_string(t->Union.variants[valid.index]);
					error_line("'%s'", str);
					gb_string_free(str);
					j++;
				}
				error_line("\n\n");

				return;
			} else if (is_type_untyped_uninit(operand->type)) {
				target_type = t_untyped_uninit;
			} else if (!is_type_untyped_nil(operand->type) || !type_has_nil(target_type)) {
				ERROR_BLOCK();
				gbString type_str = type_to_string(target_type);
				defer (gb_string_free(type_str));

				convert_untyped_error(c, operand, target_type, true);
				if (count > 0) {
					error_line("'%s' is a union which only accepts the following types:\n", type_str);

					error_line("\t");
					for (i32 i = 0; i < count; i++) {
						Type *v = t->Union.variants[i];
						if (i > 0 && count > 2) error_line(", ");
						if (i == count-1) {
							if (count == 2) error_line(" ");
							if (count > 1) {
								error_line("or ");
							}
						}
						gbString str = type_to_string(v);
						error_line("'%s'", str);
						gb_string_free(str);
					}
					error_line("\n\n");

				}
				return;
			}
		}
		/* fallthrough */


	default:
		if (is_type_untyped_uninit(operand->type)) {
			target_type = t_untyped_uninit;
		} else if (is_type_untyped_nil(operand->type) && type_has_nil(target_type)) {
			target_type = t_untyped_nil;
		} else {
			convert_untyped_error(c, operand, target_type);
			return;
		}
		break;
	}

	if (is_type_any(target_type) && is_type_untyped(operand->type)) {
		if (is_type_untyped_nil(operand->type) && is_type_untyped_uninit(operand->type)) {

		} else {
			target_type = default_type(operand->type);
		}
	}

	if (!no_final_update) {
		update_untyped_expr_type(c, operand->expr, target_type, true);
	}
	operand->type = target_type;
}

gb_internal bool check_index_value(CheckerContext *c, Operand *indexable_operand, Type *main_type, bool open_range, Ast *index_value, i64 max_count, i64 *value, Type *type_hint=nullptr) {
	Operand operand = {Addressing_Invalid};
	check_expr_with_type_hint(c, &operand, index_value, type_hint);
	if (operand.mode == Addressing_Invalid) {
		if (value) *value = 0;
		// NOTE(bill): return true here to propagate the errors better
		return true;
	}

	Type *index_type = t_int;
	if (type_hint != nullptr) {
		index_type = type_hint;
	}
	convert_to_typed(c, &operand, index_type);
	if (operand.mode == Addressing_Invalid) {
		if (value) *value = 0;
		return false;
	}

	if (type_hint != nullptr) {
		if (!check_is_assignable_to(c, &operand, type_hint)) {
			gbString expr_str = expr_to_string(operand.expr);
			gbString index_type_str = type_to_string(type_hint);
			error(operand.expr, "Index '%s' must be an enum of type '%s'", expr_str, index_type_str);
			gb_string_free(index_type_str);
			gb_string_free(expr_str);
			if (value) *value = 0;
			return false;
		}
	} else if (!is_type_integer(operand.type) && !is_type_enum(operand.type)) {
		gbString expr_str = expr_to_string(operand.expr);
		gbString type_str = type_to_string(operand.type);
		error(operand.expr, "Index '%s' must be an integer, got %s", expr_str, type_str);
		gb_string_free(type_str);
		gb_string_free(expr_str);
		if (value) *value = 0;
		return false;
	}

	if (operand.mode == Addressing_Constant &&
	    ((c->state_flags & StateFlag_no_bounds_check) == 0 ||
	     indexable_operand->mode == Addressing_Constant)
	    ) {
		BigInt i = exact_value_to_integer(operand.value).value_integer;
		if (i.sign && !is_type_enum(index_type) && !is_type_multi_pointer(main_type)) {
			TEMPORARY_ALLOCATOR_GUARD();
			String idx_str = big_int_to_string(temporary_allocator(), &i);
			gbString expr_str = expr_to_string(operand.expr, temporary_allocator());
			error(operand.expr, "Index '%s' cannot be a negative value, got %.*s", expr_str, LIT(idx_str));
			if (value) *value = 0;
			return false;
		}

		if (max_count >= 0) {
			if (is_type_enum(index_type)) {
				Type *bt = base_type(index_type);
				GB_ASSERT(bt->kind == Type_Enum);
				ExactValue const &lo = *bt->Enum.min_value;
				ExactValue const &hi = *bt->Enum.max_value;
				String lo_str = {};
				String hi_str = {};
				if (bt->Enum.fields.count > 0) {
					isize lo_idx = gb_clamp(bt->Enum.min_value_index, 0, bt->Enum.fields.count - 1);
					isize hi_idx = gb_clamp(bt->Enum.max_value_index, 0, bt->Enum.fields.count - 1);

					lo_str = bt->Enum.fields[lo_idx]->token.string;
					hi_str = bt->Enum.fields[hi_idx]->token.string;
				}

				bool out_of_bounds = false;

				if (compare_exact_values(Token_Lt, operand.value, lo) || compare_exact_values(Token_Gt, operand.value, hi)) {
					out_of_bounds = true;
				}

				if (out_of_bounds) {
					gbString expr_str = expr_to_string(operand.expr);
					if (lo_str.len > 0) {
						error(operand.expr, "Index '%s' is out of bounds range %.*s ..= %.*s", expr_str, LIT(lo_str), LIT(hi_str));
					} else {
						gbString index_type_str = type_to_string(index_type);
						error(operand.expr, "Index '%s' is out of bounds range of enum type %s", expr_str, index_type_str);
						gb_string_free(index_type_str);
					}
					gb_string_free(expr_str);
					return false;
				}

				if (value) *value = exact_value_to_i64(exact_value_sub(operand.value, lo));

				return true;

			} else { // NOTE(bill): Do array bound checking
				i64 v = -1;
				if (i.used <= 1) {
					v = big_int_to_i64(&i);
				}
				if (value) *value = v;
				bool out_of_bounds = false;
				if (v < 0) {
					out_of_bounds = true;
				} else if (open_range) {
					out_of_bounds = v > max_count;
				} else {
					out_of_bounds = v >= max_count;
				}

				if (out_of_bounds) {
					TEMPORARY_ALLOCATOR_GUARD();
					String idx_str = big_int_to_string(temporary_allocator(), &i);
					gbString expr_str = expr_to_string(operand.expr, temporary_allocator());
					char range_type = open_range ? '=' : '<';
					error(operand.expr, "Index '%s' is out of bounds range 0..%c%lld, got %.*s", expr_str, range_type, cast(long long)max_count, LIT(idx_str));
					return false;
				}


				return true;
			}
		} else {
			if (value) *value = exact_value_to_i64(operand.value);
			return true;
		}
	}

	// NOTE(bill): It's alright :D
	if (value) *value = -1;
	return true;
}

gb_internal ExactValue get_constant_field_single(CheckerContext *c, ExactValue value, i32 index, bool *success_, bool *finish_) {
	if (value.kind == ExactValue_String) {
		GB_ASSERT(0 <= index && index < value.value_string.len);
		u8 val = value.value_string[index];
		if (success_) *success_ = true;
		if (finish_) *finish_ = true;
		return exact_value_u64(val);
	} else if (value.kind == ExactValue_String16) {
		GB_ASSERT(0 <= index && index < value.value_string.len);
		u16 val = value.value_string16[index];
		if (success_) *success_ = true;
		if (finish_) *finish_ = true;
		return exact_value_u64(val);
	}
	if (value.kind != ExactValue_Compound) {
		if (success_) *success_ = true;
		if (finish_) *finish_ = true;
		return value;
	}


	Ast *node = value.value_compound;
	switch (node->kind) {
	case_ast_node(cl, CompoundLit, node);
		if (cl->elems.count == 0) {
			if (success_) *success_ = true;
			if (finish_) *finish_ = true;
			return empty_exact_value;
		}

		if (cl->elems[0]->kind == Ast_FieldValue) {
			if (is_type_raw_union(node->tav.type)) {
				if (success_) *success_ = false;
				if (finish_) *finish_ = true;
				return empty_exact_value;
			} else if ((is_type_struct(node->tav.type) && !is_type_soa_struct(node->tav.type)) || is_type_bit_field(node->tav.type)) {
				bool found = false;
				for (Ast *elem : cl->elems) {
					if (elem->kind != Ast_FieldValue) {
						continue;
					}
					ast_node(fv, FieldValue, elem);
					Selection sub_sel = lookup_field_value(node->tav.type, fv->field, false);
					if (sub_sel.index.count > 0 &&
					    sub_sel.index[0] == index) {
						value = fv->value->tav.value();
						found = true;
						break;
					}
				}
				if (!found) {
					// Use the zero value if it is not found
					value = {};
				}
			} else if (is_type_array(node->tav.type) || is_type_enumerated_array(node->tav.type) || is_type_soa_struct(node->tav.type)) {
				for (Ast *elem : cl->elems) {
					if (elem->kind != Ast_FieldValue) {
						continue;
					}
					ast_node(fv, FieldValue, elem);
					if (is_ast_range(fv->field)) {
						ast_node(ie, BinaryExpr, fv->field);
						TypeAndValue lo_tav = type_and_value_of_expr(ie->left);
						TypeAndValue hi_tav = type_and_value_of_expr(ie->right);
						GB_ASSERT(lo_tav.mode == Addressing_Constant);
						GB_ASSERT(hi_tav.mode == Addressing_Constant);

						TokenKind op = ie->op.kind;
						i64 lo = exact_value_to_i64(lo_tav.value);
						i64 hi = exact_value_to_i64(hi_tav.value);

						i64 corrected_index = index;

						if (is_type_enumerated_array(node->tav.type)) {
							Type *bt = base_type(node->tav.type);
							GB_ASSERT(bt->kind == Type_EnumeratedArray);
							corrected_index = index + exact_value_to_i64(*bt->EnumeratedArray.min_value);
						}
						if (op != Token_RangeHalf) {
							if (lo <= corrected_index && corrected_index <= hi) {
								TypeAndValue tav = type_and_value_of_expr(fv->value);
								if (success_) *success_ = true;
								if (finish_) *finish_ = false;
								return tav.value;
							}
						} else {
							if (lo <= corrected_index && corrected_index < hi) {
								TypeAndValue tav = type_and_value_of_expr(fv->value);
								if (success_) *success_ = true;
								if (finish_) *finish_ = false;
								return tav.value;
							}
						}
					} else {
						TypeAndValue index_tav = type_and_value_of_expr(fv->field);
						if (index_tav.mode != Addressing_Constant) {
							if (success_) *success_ = false;
							if (finish_) *finish_ = true;
							return empty_exact_value;
						}
						GB_ASSERT(index_tav.mode == Addressing_Constant);
						ExactValue index_value = index_tav.value;
						if (is_type_enumerated_array(node->tav.type)) {
							Type *bt = base_type(node->tav.type);
							GB_ASSERT(bt->kind == Type_EnumeratedArray);
							index_value = exact_value_sub(index_value, *bt->EnumeratedArray.min_value);
						}

						i64 field_index = exact_value_to_i64(index_value);
						if (index == field_index) {
							TypeAndValue tav = type_and_value_of_expr(fv->value);
							if (success_) *success_ = true;
							if (finish_) *finish_ = false;
							return tav.value;
						}
					}

				}

				// Use the zero value if it is not found
				if (success_) *success_ = true;
				if (finish_) *finish_ = true;
				return empty_exact_value;
			}
		} else {
			i32 count = (i32)cl->elems.count;
			if (count < index) {
				if (success_) *success_ = false;
				if (finish_) *finish_ = true;
				return empty_exact_value;
			}
			if (cl->elems.count <= index) {
				if (success_) *success_ = false;
				if (finish_) *finish_ = false;
				return value;
			}
			if (cl->elems[index]->kind == Ast_FieldValue) {
				if (success_) *success_ = false;
				if (finish_) *finish_ = true;
				return empty_exact_value;
			}

			TypeAndValue tav = type_and_value_of_expr(cl->elems[index]);
			if (tav.mode == Addressing_Constant) {
				if (success_) *success_ = true;
				if (finish_) *finish_ = false;
				return tav.value;
			} else if (tav.mode == Addressing_Type) {
				if (success_) *success_ = true;
				if (finish_) *finish_ = false;
				return exact_value_typeid(tav.type);
			} else if (is_type_proc(tav.type) || is_type_typeid(tav.type)) {
				if (success_) *success_ = true;
				if (finish_) *finish_ = false;
				return tav.value;
			} else {
				GB_ASSERT_MSG(is_type_untyped_nil(tav.type), "%s", type_to_string(tav.type));
				if (success_) *success_ = true;
				if (finish_) *finish_ = false;
				return tav.value;
			}
		}

	case_end;

	default:
		if (success_) *success_ = true;
		if (finish_) *finish_ = true;
		return empty_exact_value;
	}

	if (finish_) *finish_ = false;
	return value;
}



gb_internal Ast *constant_compound_elem_node(AstCompoundLit *cl, i64 index) {
	if (cl->elems.count == 0) {
		return nullptr;
	}
	if (cl->elems[0]->kind != Ast_FieldValue) {
		return index < cl->elems.count ? cl->elems[index] : nullptr;
	}
	for (Ast *elem : cl->elems) {
		ast_node(fv, FieldValue, elem);
		if (is_ast_range(fv->field)) {
			ast_node(ie, BinaryExpr, fv->field);
			i64 lo = exact_value_to_i64(ie->left->tav.value());
			i64 hi = exact_value_to_i64(ie->right->tav.value());
			if (ie->op.kind != Token_RangeHalf) {
				hi += 1;
			}
			if (lo <= index && index < hi) {
				return fv->value;
			}
		} else if (fv->field->tav.mode == Addressing_Constant && exact_value_to_i64(fv->field->tav.value()) == index) {
			return fv->value;
		}
	}
	return nullptr;
}

gb_internal ExactValue get_constant_soa_field(Type *soa, ExactValue value, Selection sel, bool *success_) {
	if (success_) *success_ = false;

	Type *elem = base_type(soa->Struct.soa_elem);
	if (sel.index.count != 1 || soa->Struct.soa_kind != StructSoa_Fixed ||
	    value.value_compound->kind != Ast_CompoundLit ||
	    !(elem->kind == Type_Array || (elem->kind == Type_Struct && !elem->Struct.is_raw_union))) {
		return empty_exact_value;
	}

	i32 field_index = sel.index[0];
	Entity *field   = soa->Struct.fields[field_index];

	// NOTE(bill): the element's field for the column, after the columns of any `#soa_split` fields before it
	if (elem->kind == Type_Struct) {
		i32 column = field_index;
		field_index = soa_split_column_field(elem, &column);
		if (is_soa_split_field(elem->Struct.fields[field_index])) {
			return empty_exact_value;
		}
	}

	Type *field_elem_type = base_type(field->type)->Array.elem;

	isize count   = soa->Struct.soa_count;
	Ast *soa_node = value.value_compound;

	AstFile *f = soa_node->file();
	ast_node(cl, CompoundLit, soa_node);

	auto  nodes = permanent_slice_make<Ast *>(count);

	isize last     = -1;
	bool  has_gaps = false;

	for (isize i = 0; i < count; i++) {
		Ast *en = constant_compound_elem_node(cl, i);
		if (en == nullptr || en->tav.value().kind == ExactValue_Invalid) {
			continue;
		}
		ExactValue ev = en->tav.value();
		if (ev.kind != ExactValue_Compound || ev.value_compound->kind != Ast_CompoundLit) {
			return empty_exact_value;
		}
		ast_node(ecl, CompoundLit, ev.value_compound);

		Ast *fn = nullptr;
		if (elem->kind == Type_Struct && ecl->elems.count > 0 && ecl->elems[0]->kind == Ast_FieldValue) {
			for (Ast *e : ecl->elems) {
				ast_node(fv, FieldValue, e);
				if (fv->field->kind == Ast_Ident && lookup_field_value(elem, fv->field, false).entity == elem->Struct.fields[field_index]) {
					fn = fv->value;
					break;
				}
			}
		} else {
			fn = constant_compound_elem_node(ecl, field_index);
		}
		if (fn == nullptr) {
			continue;
		}

		ExactValue fvalue = fn->tav.value();
		if (fn->tav.mode == Addressing_Type) {
			fvalue = exact_value_typeid(fn->tav.type);
		}
		if (fvalue.kind == ExactValue_Invalid) {
			continue;
		}

		Ast *node = alloc_ast_node(nullptr, fn->kind);
		gb_memmove(node, fn, ast_node_size(fn->kind));
		node->tav.mode  = Addressing_Constant;
		node->tav.type  = field_elem_type;
		node->tav.set_value(fvalue);

		nodes[i] = node;
		has_gaps |= last+1 != i;
		last = i;
	}

	auto elems = array_make<Ast *>(permanent_allocator(), 0, last+1);
	for (isize i = 0; i <= last; i++) {
		if (!has_gaps) {
			array_add(&elems, nodes[i]);
		} else if (nodes[i] != nullptr) {
			Token token = {Token_Integer};
			token.string = copy_string(permanent_allocator(), make_string_c(gb_bprintf("%td", i)));
			token.pos    = ast_token(nodes[i]).pos;
			token.flags  = TokenFlag_Synthesized;

			Ast *index = alloc_ast_node(f, Ast_BasicLit);
			index->BasicLit.token = token;
			index->tav.mode  = Addressing_Constant;
			index->tav.type  = t_untyped_integer;
			index->tav.set_value(exact_value_i64(i));

			Token eq = {Token_Eq};
			eq.string = str_lit("=");
			array_add(&elems, ast_field_value(f, index, nodes[i], eq));
		}
	}

	Ast *result = ast_compound_lit(f, nullptr, elems, cl->open, cl->close);
	result->tav.mode  = Addressing_Constant;
	result->tav.type  = field->type;
	result->tav.set_value(exact_value_compound(result));

	if (success_) *success_ = true;
	return result->tav.value();
}

gb_internal Type *constant_aggregate_elem_type(Type *type, i64 *count, i64 *index_offset) {
	Type *bt = core_type(type);
	if (bt == nullptr || !is_type_constant_type(bt)) {
		return nullptr;
	}
	*index_offset = 0;
	switch (bt->kind) {
	case Type_Array:
		*count = bt->Array.count;
		return bt->Array.elem;
	case Type_EnumeratedArray:
		*count = bt->EnumeratedArray.count;
		*index_offset = exact_value_to_i64(*bt->EnumeratedArray.min_value);
		return bt->EnumeratedArray.elem;
	case Type_Matrix:
		*count = bt->Matrix.row_count * bt->Matrix.column_count;
		return bt->Matrix.elem;
	case Type_SimdVector:
		*count = bt->SimdVector.count;
		return bt->SimdVector.elem;
	}
	return nullptr;
}

// NOTE: elements omitted from a constant compound literal are reported as an invalid value;
// for simple types and bit_sets, use the zero value of the type, and for arrays, enumerated
// arrays, matrices and simd vectors an empty compound literal, so that it can be used in
// further constant evaluation
gb_internal ExactValue constant_zero_value_if_omitted(ExactValue value, Type *type, Ast *node) {
	if (value.kind != ExactValue_Invalid || type == nullptr) {
		return value;
	}
	i64 count = 0;
	i64 index_offset = 0;
	if (node != nullptr && constant_aggregate_elem_type(type, &count, &index_offset) != nullptr) {
		Ast *zero = ast_compound_lit(node->file(), nullptr, {}, ast_token(node), ast_end_token(node));
		zero->tav.mode = Addressing_Constant;
		zero->tav.type = type;
		zero->tav.set_value(exact_value_compound(zero));
		return zero->tav.value();
	}
	if (is_type_bit_set(type)) {
		return exact_value_i64(0);
	} else if (is_type_boolean(type)) {
		return exact_value_bool(false);
	} else if (is_type_integer(type) || is_type_rune(type) || is_type_enum(type)) {
		return exact_value_i64(0);
	} else if (is_type_float(type)) {
		return exact_value_float(0);
	} else if (is_type_complex(type)) {
		return exact_value_complex(0, 0);
	} else if (is_type_quaternion(type)) {
		return exact_value_quaternion(0, 0, 0, 0);
	} else if (is_type_string16(type)) {
		return exact_value_string16({});
	} else if (is_type_string(type) && !is_type_cstring(type) && !is_type_cstring16(type)) {
		return exact_value_string({});
	}
	return value;
}

gb_internal ExactValue get_constant_field(CheckerContext *c, Operand const *operand, Selection sel, bool *success_) {
	if (operand->mode != Addressing_Constant) {
		if (success_) *success_ = false;
		return empty_exact_value;
	}

	if (sel.indirect) {
		if (success_) *success_ = false;
		return empty_exact_value;
	}

	if (sel.index.count == 0) {
		if (success_) *success_ = false;
		return empty_exact_value;
	}


	ExactValue value = operand->value;
	if (value.kind == ExactValue_Compound && is_type_soa_struct(operand->type)) {
		return get_constant_soa_field(base_type(operand->type), value, sel, success_);
	}
	if (value.kind == ExactValue_Compound) {
		Type *src = value.value_compound->tav.type;
		if (src != nullptr && is_type_struct(src) && is_type_struct(operand->type) && !are_types_identical(src, operand->type)) {
			Selection path = {};
			path.index.allocator = permanent_allocator();
			if (lookup_subtype_polymorphic_selection(operand->type, src, &path) && !path.indirect) {
				array_add_elems(&path.index, sel.index.data, sel.index.count);
				sel.index = path.index;
			}
		}
		while (sel.index.count > 0) {
			i32 index = sel.index[0];
			sel = sub_selection(sel, 1);

			bool finish = false;
			value = get_constant_field_single(c, value, index, success_, &finish);
			if (finish) {
				return value;
			}
		}
		if (success_) *success_ = true;
		return value;
	} else if (value.kind == ExactValue_Quaternion) {
		// @QuaternionLayout
		ExactQuaternion q = *value.value_quaternion;
		GB_ASSERT(sel.index.count == 1);

		switch (sel.index[0]) {
		case 3: // w
			if (success_) *success_ = true;
			return q.real;

		case 0: // x
			if (success_) *success_ = true;
			return q.imag;

		case 1: // y
			if (success_) *success_ = true;
			return q.jmag;

		case 2: // z
			if (success_) *success_ = true;
			return q.kmag;
		}

		if (success_) *success_ = false;
		return empty_exact_value;
	} else if (value.kind == ExactValue_Complex) {
		// @QuaternionLayout
		ExactComplex c = *value.value_complex;
		GB_ASSERT(sel.index.count == 1);

		switch (sel.index[0]) {
		case 0: // real
			if (success_) *success_ = true;
			return c.real;

		case 1: // imag
			if (success_) *success_ = true;
			return c.imag;
		}

		if (success_) *success_ = false;
		return empty_exact_value;
	}

	i64 count = 0;
	i64 index_offset = 0;
	if (value.kind != ExactValue_Invalid && !is_type_matrix(operand->type) &&
	    constant_aggregate_elem_type(operand->type, &count, &index_offset) != nullptr) {
		if (success_) *success_ = true;
		return value;
	}

	if (success_) *success_ = true;
	return empty_exact_value;
}

gb_internal Type *determine_swizzle_array_type(Type *original_type, Type *type_hint, isize new_count) {
	Type *array_type = base_type(type_deref(original_type));
	GB_ASSERT(array_type->kind == Type_Array || array_type->kind == Type_SimdVector);
	if (array_type->kind == Type_SimdVector) {
		Type *elem_type = array_type->SimdVector.elem;
		return alloc_type_simd_vector(new_count, elem_type);
	}
	Type *elem_type = array_type->Array.elem;

	Type *swizzle_array_type = nullptr;
	Type *bth = base_type(type_hint);
	if (bth != nullptr && bth->kind == Type_Array &&
	    bth->Array.count == new_count &&
	    are_types_identical(bth->Array.elem, elem_type)) {
		swizzle_array_type = type_hint;
	} else {
		i64 max_count = array_type->Array.count;
		if (new_count == max_count) {
			swizzle_array_type = type_deref(original_type);
		} else {
			swizzle_array_type = alloc_type_array(elem_type, new_count);
		}
	}
	return swizzle_array_type;
}


gb_internal bool is_entity_declared_for_selector(Entity *entity, Scope *import_scope, bool *allow_builtin) {
	bool is_declared = entity != nullptr;
	if (is_declared) {
		if (entity->kind == Entity_Builtin) {
			// NOTE(bill): Builtin's are in the universal scope which is part of every scopes hierarchy
			// This means that we should just ignore the found result through it
			*allow_builtin = entity->scope == import_scope ||
			                 (entity->scope != builtin_pkg->scope && entity->scope != intrinsics_pkg->scope);
		} else if ((entity->scope->flags&ScopeFlag_Global) == ScopeFlag_Global && (import_scope->flags&ScopeFlag_Global) == 0) {
			is_declared = false;
		}
	}
	return is_declared;
}

// NOTE(bill, 2022-02-03): see `check_const_decl` for why it exists reasoning
gb_internal Entity *check_entity_from_ident_or_selector(CheckerContext *c, Ast *node, bool ident_only) {
	if (node == nullptr) {
		return nullptr;
	}
	/*if (node->kind == Ast_TernaryWhenExpr) {
		ast_node(we, TernaryWhenExpr, node);
		if (we->cond == nullptr) {
			return nullptr;
		}
		if (we->cond->tav.mode != Addressing_Constant) {
			return nullptr;
		}
		if (we->cond->tav.value().kind != ExactValue_Bool) {
			return nullptr;
		}
		if (we->cond->tav.value().value_bool) {
			return check_entity_from_ident_or_selector(c, we->x, ident_only);
		} else {
			Entity *e = check_entity_from_ident_or_selector(c, we->y, ident_only);
			return e;
		}
	} else */if (node->kind == Ast_Ident) {
		Entity *e = node->Ident.entity.load();
		if (e == nullptr) {
			e = scope_lookup(c->scope, node->Ident.interned, node->Ident.hash);
		}
		if (e != nullptr) {
			// its kind and type are read by the caller
			wait_for_entity(e);
		}
		return e;
	} else if (!ident_only) if (node->kind == Ast_SelectorExpr) {
		ast_node(se, SelectorExpr, node);
		if (se->token.kind == Token_ArrowRight) {
			return nullptr;
		}

		Ast *op_expr  = se->expr;
		Ast *selector = unparen_expr(se->selector);
		if (selector == nullptr) {
			return nullptr;
		}
		if (selector->kind != Ast_Ident) {
			return nullptr;
		}

		Entity *entity = nullptr;
		Entity *expr_entity = nullptr;
		bool check_op_expr = true;

		if (op_expr->kind == Ast_Ident) {
			String op_name = op_expr->Ident.token.string;
			Entity *e = scope_lookup(c->scope, op_expr->Ident.interned, op_expr->Ident.hash);
			if (e == nullptr) {
				return nullptr;
			}
			add_entity_use(c, op_expr, e);
			expr_entity = e;

			if (e != nullptr && e->kind == Entity_ImportName && selector->kind == Ast_Ident) {
				// IMPORTANT NOTE(bill): This is very sloppy code but it's also very fragile
				// It pretty much needs to be in this order and this way
				// If you can clean this up, please do but be really careful
				String import_name = op_name;
				Scope *import_scope = e->ImportName.scope;
				auto entity_name = selector->Ident.interned;

				check_op_expr = false;
				entity = scope_lookup_current(import_scope, entity_name);
				bool allow_builtin = false;
				if (!is_entity_declared_for_selector(entity, import_scope, &allow_builtin)) {
					return nullptr;
				}

				entity = resolve_alias_entity(c, entity, nullptr);
				check_entity_decl(c, entity, nullptr, nullptr);
				if (entity->kind == Entity_ProcGroup) {
					return entity;
				}
				// GB_ASSERT_MSG(entity->type != nullptr, "%.*s (%.*s)", LIT(entity->token.string), LIT(entity_strings[entity->kind]));
				if (entity->type == nullptr) {
					return nullptr;
				}
			}
		}

		Operand operand = {};
		if (check_op_expr) {
			check_expr_base(c, &operand, op_expr, nullptr);
			if (operand.mode == Addressing_Invalid) {
				return nullptr;
			}
		}

		if (entity == nullptr && selector->kind == Ast_Ident) {
			auto field_name = selector->Ident.interned;
			if (is_type_dynamic_array(type_deref(operand.type))) {
				init_mem_allocator(c->checker);
			}
			auto sel = lookup_field(operand.type, field_name, operand.mode == Addressing_Type);
			entity = sel.entity;
		}

		if (entity != nullptr) {
			return entity;
		}
	}
	return nullptr;
}

// `s.f` for a `#soa_split` field `f` of the elements of the #soa array `s`: an `#soa[]` view of the field's columns
gb_internal Entity *check_soa_split_view(CheckerContext *c, Operand *operand, Ast *node) {
	ast_node(se, SelectorExpr, node);
	Type *soa = base_type(type_deref(operand->type));
	if (operand->mode == Addressing_Type || !is_type_soa_struct(soa) || !is_type_struct(soa->Struct.soa_elem)) {
		return nullptr;
	}
	Selection sel = lookup_field(soa->Struct.soa_elem, se->selector->Ident.interned, false);
	if (sel.entity == nullptr || sel.index.count != 1 || !is_soa_split_field(sel.entity)) {
		return nullptr;
	}

	operand->expr = node;
	add_entity_use(c, se->selector, sel.entity);
	if (soa_has_inline_fields(soa) && !is_type_pointer(operand->type) && operand->mode != Addressing_Variable) {
		error_soa_column_not_addressable(operand, node);
		return sel.entity;
	}
	se->is_soa_split_view = true;
	operand->type = make_soa_struct_slice(c, nullptr, nullptr, sel.entity->type);
	operand->mode = Addressing_Value;
	add_type_and_value(c, node, operand->mode, operand->type, operand->value);
	return sel.entity;
}

gb_internal Entity *check_selector(CheckerContext *c, Operand *operand, Ast *node, Type *type_hint) {
	ast_node(se, SelectorExpr, node);

	bool check_op_expr = true;
	Entity *expr_entity = nullptr;
	Entity *entity = nullptr;
	Selection sel = {}; // NOTE(bill): Not used if it's an import name

	if (!c->allow_arrow_right_selector_expr && se->token.kind == Token_ArrowRight) {
		ERROR_BLOCK();
		error(node, "Illegal use of -> selector shorthand outside of a call");
		gbString x = expr_to_string(se->expr);
		gbString y = expr_to_string(se->selector);
		error_line("\tSuggestion: Did you mean '%s.%s'?\n", x, y);
		gb_string_free(y);
		gb_string_free(x);

		// TODO(bill): Should this terminate here or propagate onwards?
		// operand->mode = Addressing_Invalid;
		// operand->expr = node;
		// return nullptr;
	}

	operand->expr = node;

	Ast *op_expr  = se->expr;
	Ast *selector = unparen_expr(se->selector);
	if (selector == nullptr) {
		operand->mode = Addressing_Invalid;
		operand->expr = node;
		return nullptr;
	}

	if (selector->kind != Ast_Ident) {
		error(selector, "Illegal selector kind: '%.*s'", LIT(ast_strings[selector->kind]));
		operand->mode = Addressing_Invalid;
		operand->expr = node;
		return nullptr;
	}

	if (op_expr->kind == Ast_Ident) {
		String op_name = op_expr->Ident.token.string;
		Entity *e = scope_lookup(c->scope, op_expr->Ident.interned, op_expr->Ident.hash);
		add_entity_use(c, op_expr, e);
		expr_entity = e;

		if (e != nullptr && (e->kind == Entity_Procedure || e->kind == Entity_ProcGroup || e->kind == Entity_AsmTemplate) &&
		    selector->kind == Ast_Ident) {
			gbString sel_str = expr_to_string(selector);
			error(node, "'%s' is not declared by '%.*s'", sel_str, LIT(e->token.string));
			gb_string_free(sel_str);
			operand->mode = Addressing_Invalid;
			operand->expr = node;
			return nullptr;
		} else if (e != nullptr && e->kind == Entity_ImportName && selector->kind == Ast_Ident) {
			// IMPORTANT NOTE(bill): This is very sloppy code but it's also very fragile
			// It pretty much needs to be in this order and this way
			// If you can clean this up, please do but be really careful
			String import_name = op_name;
			Scope *import_scope = e->ImportName.scope;
			String entity_name = selector->Ident.token.string;
			InternedString entity_name_interned = selector->Ident.interned;

			if (import_scope == nullptr) {
				ERROR_BLOCK();
				error(node, "'%.*s' is not imported in this file, '%.*s' is unavailable", LIT(import_name), LIT(entity_name));
				operand->mode = Addressing_Invalid;
				operand->expr = node;
				return nullptr;
			}

			check_op_expr = false;
			entity = scope_lookup_current(import_scope, entity_name_interned);
			bool allow_builtin = false;
			if (!is_entity_declared_for_selector(entity, import_scope, &allow_builtin)) {
				ERROR_BLOCK();
				error(node, "'%.*s' is not declared by '%.*s'", LIT(entity_name), LIT(import_name));
				operand->mode = Addressing_Invalid;
				operand->expr = node;

				check_did_you_mean_scope(entity_name, import_scope);
				return nullptr;
			}

			if (!is_entity_exported(entity, allow_builtin)) {
				gbString sel_str = expr_to_string(selector);
				error(node, "'%s' is not exported by '%.*s'", sel_str, LIT(import_name));
				gb_string_free(sel_str);
				// NOTE(bill): make the state valid still, even if it's "invalid"
				// operand->mode = Addressing_Invalid;
				// operand->expr = node;
				// return nullptr;
			}

			entity = resolve_alias_entity(c, entity, nullptr);
			check_entity_decl(c, entity, nullptr, nullptr);
			if (entity->kind == Entity_ProcGroup) {
				operand->mode = Addressing_ProcGroup;
				operand->proc_group = entity;

				add_type_and_value(c, operand->expr, operand->mode, operand->type, operand->value);
				return entity;
			}
			// GB_ASSERT_MSG(entity->type != nullptr, "%.*s (%.*s)", LIT(entity->token.string), LIT(entity_strings[entity->kind]));
			if (entity->type == nullptr) {
				return nullptr;
			}
		}
	}

	if (check_op_expr) {
		check_expr_base(c, operand, op_expr, nullptr);
		if (operand->mode == Addressing_Invalid) {
			operand->mode = Addressing_Invalid;
			operand->expr = node;
			return nullptr;
		}
	}

	if (operand->type && is_type_soa_struct(type_deref(operand->type))) {
		complete_soa_type(c->checker, type_deref(operand->type), false);
	}

	if (entity == nullptr && selector->kind == Ast_Ident) {
		auto field_name = selector->Ident.interned;
		Type *t = type_deref(operand->type);
		if (t == nullptr) {
			error(operand->expr, "Cannot use a selector expression on 0-value expression");
		} else {
			if (is_type_dynamic_array(t)) {
				init_mem_allocator(c->checker);
			}
			sel = lookup_field(operand->type, field_name, operand->mode == Addressing_Type);
			entity = sel.entity;

			// NOTE(bill): Add type info needed for fields like 'names'
			if (entity != nullptr && (entity->flags&EntityFlag_TypeField)) {
				add_type_info_type(c, operand->type);
			}
			if (is_type_enum(operand->type)) {
				add_type_info_type(c, operand->type);
			}
		}
	}

	if (operand->type && is_type_simd_vector(type_deref(operand->type))) {
		String field_name = selector->Ident.token.string;
		if (field_name.len == 1) {
			error(op_expr, "Extracting an element from a #simd array using .%.*s syntax is disallowed, prefer `simd.extract`", LIT(field_name));
		} else {
			error(op_expr, "Extracting elements from a #simd array using .%.*s syntax is disallowed, prefer `swizzle`", LIT(field_name));
		}
		return nullptr;
	}

	if (entity == nullptr && selector->kind == Ast_Ident && operand->type != nullptr &&
	    (is_type_array(type_deref(operand->type)))) {
		String field_name = selector->Ident.token.string;
		if (1 < field_name.len && field_name.len <= 4) {
			u8 swizzles_xyzw[4] = {'x', 'y', 'z', 'w'};
			u8 swizzles_rgba[4] = {'r', 'g', 'b', 'a'};
			bool found_xyzw = false;
			bool found_rgba = false;
			for (isize i = 0; i < field_name.len; i++) {
				bool valid = false;
				for (isize j = 0; j < 4; j++) {
					if (field_name.text[i] == swizzles_xyzw[j]) {
						found_xyzw = true;
						valid = true;
						break;
					}
					if (field_name.text[i] == swizzles_rgba[j]) {
						found_rgba = true;
						valid = true;
						break;
					}
				}
				if (!valid) {
					goto end_of_array_selector_swizzle;
				}
			}

			u8 *swizzles = nullptr;

			u8 index_count = cast(u8)field_name.len;
			if (found_xyzw && found_rgba) {
				gbString op_str = expr_to_string(op_expr);
				error(op_expr, "Mixture of swizzle kinds for field index, got %s", op_str);
				gb_string_free(op_str);
				operand->mode = Addressing_Invalid;
				operand->expr = node;
				return nullptr;
			}
			u8 indices = 0;

			if (found_xyzw) {
				swizzles = swizzles_xyzw;
			} else if (found_rgba) {
				swizzles = swizzles_rgba;
			}
			for (isize i = 0; i < field_name.len; i++) {
				for (isize j = 0; j < 4; j++) {
					if (field_name.text[i] == swizzles[j]) {
						indices |= cast(u8)(j)<<(i*2);
						break;
					}
				}
			}

			Type *original_type = operand->type;
			Type *array_type = base_type(type_deref(original_type));
			GB_ASSERT(array_type->kind == Type_Array);

			i64 array_count = get_array_type_count(array_type);

			for (u8 i = 0; i < index_count; i++) {
				u8 idx = indices>>(i*2) & 3;
				if (idx >= array_count) {
					char c = 0;
					if (found_xyzw) {
						c = swizzles_xyzw[idx];
					} else if (found_rgba) {
						c = swizzles_rgba[idx];
					} else {
						GB_PANIC("unknown swizzle kind");
					}
					error(selector->Ident.token, "Swizzle value is out of bounds, got %c, max count %lld", c, cast(long long)array_count);
					break;
				}
			}

			se->swizzle_count = index_count;
			se->swizzle_indices = indices;

			AddressingMode prev_mode = operand->mode;
			operand->mode = Addressing_SwizzleValue;
			operand->type = determine_swizzle_array_type(original_type, type_hint, index_count);
			operand->expr = node;

			switch (prev_mode) {
			case Addressing_Variable:
			case Addressing_SoaVariable:
			case Addressing_SwizzleVariable:
				operand->mode = Addressing_SwizzleVariable;
				break;
			case Addressing_Value:
				if (is_type_pointer(original_type)) {
					operand->mode = Addressing_SwizzleVariable;
				}
				break;
			}

			Entity *swizzle_entity = alloc_entity_variable(nullptr, make_token_ident(field_name), operand->type, EntityState_Resolved);
			add_type_and_value(c, operand->expr, operand->mode, operand->type, operand->value);
			return swizzle_entity;
		}
	end_of_array_selector_swizzle:;
	}

	if (entity == nullptr && selector->kind == Ast_Ident && operand->type != nullptr) {
		if (Entity *field = check_soa_split_view(c, operand, node)) {
			return field;
		}
	}

	if (entity == nullptr) {
		gbString op_str   = expr_to_string(op_expr);
		gbString type_str = type_to_string_shorthand(operand->type);
		gbString sel_str  = expr_to_string(selector);

		if (operand->mode == Addressing_Type) {
			if (is_type_polymorphic(operand->type, true)) {
				error(op_expr, "Type '%s' has no field nor polymorphic parameter '%s'", op_str, sel_str);
			} else {
				error(op_expr, "Type '%s' has no field '%s'", op_str, sel_str);
			}
		} else {
			ERROR_BLOCK();

			error(op_expr, "'%s' of type '%s' has no field '%s'", op_str, type_str, sel_str);

			if (operand->type != nullptr && selector->kind == Ast_Ident) {
				String const &name = selector->Ident.token.string;
				Type *bt = base_type(operand->type);
				if (operand->type->kind == Type_Named &&
				    operand->type->Named.type_name &&
				    operand->type->Named.type_name->kind == Entity_TypeName &&
				    entity_objc_metadata(operand->type->Named.type_name)) {
					check_did_you_mean_objc_entity(name, operand->type->Named.type_name, operand->mode == Addressing_Type);
				} else if (bt->kind == Type_Struct) {
					check_did_you_mean_type(name, bt->Struct.fields);
				} else if (bt->kind == Type_Enum) {
					check_did_you_mean_type(name, bt->Enum.fields);
				}
			}
		}

		gb_string_free(sel_str);
		gb_string_free(type_str);
		gb_string_free(op_str);
		operand->mode = Addressing_Invalid;
		operand->expr = node;
		return nullptr;
	}

	if (expr_entity != nullptr && expr_entity->kind == Entity_Constant && entity->kind != Entity_Constant) {
		bool success = false;
		ExactValue field_value = get_constant_field(c, operand, sel, &success);
		if (success) {
			field_value = constant_zero_value_if_omitted(field_value, entity->type, node);
			operand->mode = Addressing_Constant;
			operand->expr = node;
			operand->value = field_value;
			operand->type = entity->type;
			add_entity_use(c, selector, entity);
			add_type_and_value(c, operand->expr, operand->mode, operand->type, operand->value);
			return entity;
		}

		gbString op_str   = expr_to_string(op_expr);
		gbString type_str = type_to_string_shorthand(operand->type);
		gbString sel_str  = expr_to_string(selector);
		error(op_expr, "Cannot access non-constant field '%s' from '%s'", sel_str, op_str);
		gb_string_free(sel_str);
		gb_string_free(type_str);
		gb_string_free(op_str);
		operand->mode = Addressing_Invalid;
		operand->expr = node;
		return nullptr;
	}

	if (operand->mode == Addressing_Constant && entity->kind != Entity_Constant) {
		bool success = false;
		ExactValue field_value = get_constant_field(c, operand, sel, &success);
		if (success) {
			field_value = constant_zero_value_if_omitted(field_value, entity->type, node);
			operand->mode = Addressing_Constant;
			operand->expr = node;
			operand->value = field_value;
			operand->type = entity->type;
			add_entity_use(c, selector, entity);
			add_type_and_value(c, operand->expr, operand->mode, operand->type, operand->value);
			return entity;
		}

		gbString op_str   = expr_to_string(op_expr);
		gbString type_str = type_to_string_shorthand(operand->type);
		gbString sel_str  = expr_to_string(selector);
		error(op_expr, "Cannot access non-constant field '%s' from '%s'", sel_str, op_str);
		gb_string_free(sel_str);
		gb_string_free(type_str);
		gb_string_free(op_str);
		operand->mode = Addressing_Invalid;
		operand->expr = node;
		return nullptr;
	}

	if (expr_entity != nullptr && is_type_polymorphic(expr_entity->type)) {
		gbString op_str   = expr_to_string(op_expr);
		gbString type_str = type_to_string_shorthand(operand->type);
		gbString sel_str  = expr_to_string(selector);
		error(op_expr, "Cannot access field '%s' from non-specialized polymorphic type '%s'", sel_str, op_str);
		gb_string_free(sel_str);
		gb_string_free(type_str);
		gb_string_free(op_str);
		operand->mode = Addressing_Invalid;
		operand->expr = node;
		return nullptr;
	}

	add_entity_use(c, selector, entity);

	// NOTE(bill): an #soa element, whose `#soa_split` fields have no address
	Type *soa_elem = nullptr;
	if (is_soa_element_operand(operand, op_expr)) {
		soa_elem = type_deref(operand->type);
	}

	operand->type = entity->type;
	operand->expr = node;

	switch (entity->kind) {
	case Entity_Constant:
		operand->value = entity->Constant.value;
		operand->mode = Addressing_Constant;
		if (operand->value.kind == ExactValue_Procedure) {
			Entity *proc = strip_entity_wrapping(operand->value.value_procedure);
			if (proc != nullptr) {
				operand->mode = Addressing_Value;
				operand->type = proc->type;
			}
		}
		break;
	case Entity_Variable:
		if (sel.is_bit_field) {
			se->is_bit_field = true;
		}
		if (entity->flags & EntityFlag_SoaPtrField) {
			// NOTE(bill): A column of an #soa array other than `#soa[N]T` is a slice of its `len` elements.
			// The columns of `#soa[dynamic; N]T` are stored inline, so it must be addressable, as when it is sliced.
			Type *column = base_type(entity->type);
			if (column->kind == Type_Array && !sel.indirect && operand->mode != Addressing_Variable) {
				error_soa_column_not_addressable(operand, node);
				break;
			}
			se->is_soa_column = true;
			operand->type = soa_column_slice_type(entity->type);
			operand->mode = Addressing_Value;
			break;
		}
		if (sel.indirect) {
			operand->mode = Addressing_Variable;
		} else if (operand->mode == Addressing_Context) {
			// Do nothing
		} else if (operand->mode == Addressing_MapIndex) {
			operand->mode = Addressing_Value;
		} else if (operand->mode == Addressing_OptionalOk || operand->mode == Addressing_OptionalOkPtr) {
			operand->mode = Addressing_Value;
		} else if (operand->mode == Addressing_SoaVariable) {
			operand->mode = Addressing_Variable;
		} else if (operand->mode != Addressing_Value) {
			operand->mode = Addressing_Variable;
		} else {
			operand->mode = Addressing_Value;
		}
		if (operand->mode == Addressing_Variable && soa_elem != nullptr && is_soa_split_selection(soa_elem, sel)) {
			operand->mode = Addressing_SoaVariable;
		}
		break;
	case Entity_TypeName:
		operand->mode = Addressing_Type;
		break;
	case Entity_Procedure:
		operand->mode = Addressing_Value;
		operand->value = exact_value_procedure(node);
		break;
	case Entity_Builtin:
		operand->mode = Addressing_Builtin;
		operand->builtin_id = cast(BuiltinProcId)entity->Builtin.id;
		break;

	case Entity_ProcGroup:
		operand->mode = Addressing_ProcGroup;
		operand->proc_group = entity;
		break;

	// NOTE(bill): These cases should never be hit but are here for sanity reasons
	case Entity_Nil:
		operand->mode = Addressing_Value;
		break;

	case Entity_AsmTemplate:
		if (c->asm_template_hint != node) {
			error(node, "'asm' templates must either be defined as a declaration or within a procedure call directly");
			operand->mode = Addressing_Invalid;
			operand->type = t_invalid;
			return entity;
		}
		operand->mode = Addressing_Value;
		break;
	}

	add_type_and_value(c, operand->expr, operand->mode, operand->type, operand->value);

	return entity;
}

gb_internal bool is_type_normal_pointer(Type *ptr, Type **elem) {
	ptr = base_type(ptr);
	if (is_type_pointer(ptr)) {
		if (is_type_rawptr(ptr)) {
			return false;
		}
		if (elem) *elem = ptr->Pointer.elem;
		return true;
	}
	return false;
}

gb_internal bool check_identifier_exists(Scope *s, Ast *node, bool nested = false, Scope **out_scope = nullptr) {
	switch (node->kind) {
	case_ast_node(i, Ident, node);
		if (nested) {
			Entity *e = scope_lookup_current(s, i->interned, i->hash);
			if (e != nullptr) {
				if (out_scope) *out_scope = e->scope;
				return true;
			}
		} else {
			Entity *e = scope_lookup(s, i->interned, i->hash);
			if (e != nullptr) {
				if (out_scope) *out_scope = e->scope;
				return true;
			}
		}
	case_end;
	case_ast_node(se, SelectorExpr, node);
		Ast *lhs = se->expr;
		Ast *rhs = se->selector;

		if (lhs->kind == Ast_Ident && rhs->kind == Ast_Ident) {
			Entity *e = scope_lookup(s, lhs->Ident.interned, lhs->Ident.hash);
			if (e != nullptr && e->kind == Entity_ImportName && e->ImportName.scope != nullptr) {
				Entity *found = scope_lookup_current(e->ImportName.scope, rhs->Ident.interned, rhs->Ident.hash);
				return found != nullptr && is_entity_exported(found, true);
			}
		}

		Scope *lhs_scope = nullptr;
		if (check_identifier_exists(s, lhs, nested, &lhs_scope)) {
			return check_identifier_exists(lhs_scope, rhs, true);
		}
	case_end;
	}
	return false;
}

// a union type assertion x.(T) uses type info for the msg if it panics,
// but when used as "v, ok" it can't panic and needs no TI added;
// check_promote_optional_ok only converts it into v, ok after the expression check
// (via check_type_assertion) has already decided whether to add that type info;
// the following forms use this function to mark the expr before the expression check (and skip adding TI):
// v, ok := x.(T); v, ok = x.(T); a two-value return x.(T);
// and x.(T) or_else / or_return / or_break / or_continue
gb_internal void mark_optional_ok_if_type_assertion(Ast *expr) {
	expr = unparen_expr(expr);
	if (expr != nullptr && expr->kind == Ast_TypeAssertion) {
		expr->TypeAssertion.optional_ok = true;
	}
}

gb_internal bool check_assignment_arguments(CheckerContext *ctx, Array<Operand> const &lhs, Array<Operand> *operands, Slice<Ast *> const &rhs) {
	bool optional_ok = false;
	isize tuple_index = 0;
	for (Ast *rhs_expr : rhs) {
		CheckerContext c_ = *ctx;
		CheckerContext *c = &c_;

		Operand o = {};

		Type *type_hint = nullptr;

		if (tuple_index < lhs.count) {
			type_hint = lhs[tuple_index].type;
		}

		if (lhs.count == 2 && rhs.count == 1) {
			mark_optional_ok_if_type_assertion(rhs_expr);
		}
		check_expr_base(c, &o, rhs_expr, type_hint);
		if (o.mode == Addressing_NoValue) {
			error_operand_no_value(&o);
			o.mode = Addressing_Invalid;
		}

		if (o.type == nullptr || o.type->kind != Type_Tuple) {
			if (lhs.count == 2 && rhs.count == 1 &&
			    (o.mode == Addressing_MapIndex || o.mode == Addressing_OptionalOk || o.mode == Addressing_OptionalOkPtr)) {
				Ast *expr = unparen_expr(o.expr);

				Operand val0 = o;
				Operand val1 = o;
				val0.mode = Addressing_Value;
				val1.mode = Addressing_Value;
				val1.type = t_untyped_bool;

				check_promote_optional_ok(c, &o, nullptr, &val1.type);

				if (expr->kind == Ast_TypeAssertion &&
				    (o.mode == Addressing_OptionalOk || o.mode == Addressing_OptionalOkPtr)) {
					// NOTE(bill): Used only for optimizations in the backend
					if (is_blank_ident(lhs[0].expr)) {
						expr->TypeAssertion.ignores[0] = true;
					}
					if (is_blank_ident(lhs[1].expr)) {
						expr->TypeAssertion.ignores[1] = true;
					}
				}

				array_add(operands, val0);
				array_add(operands, val1);
				optional_ok = true;
				tuple_index += 2;
			} else if (o.mode == Addressing_OptionalOk && is_type_tuple(o.type)) {
				Type *tuple = o.type;
				GB_ASSERT(tuple->Tuple.variables.count == 2);
				Ast *expr = unparen_expr(o.expr);
				if (expr->kind == Ast_CallExpr) {
					expr->CallExpr.optional_ok_one = true;
				}
				Operand val = o;
				val.type = tuple->Tuple.variables[0]->type;
				val.mode = Addressing_Value;
				array_add(operands, val);
				tuple_index += tuple->Tuple.variables.count;
			} else {
				array_add(operands, o);
				tuple_index += 1;
			}
		} else {
			TypeTuple *tuple = &o.type->Tuple;
			for (Entity *e : tuple->variables) {
				o.type = e->type;
				array_add(operands, o);
			}

			tuple_index += tuple->variables.count;
		}
	}

	return optional_ok;
}


typedef u32 UnpackFlags;
enum UnpackFlag : u32 {
	UnpackFlag_None       = 0,
	UnpackFlag_AllowOk    = 1<<0,
	UnpackFlag_AllowUndef = 1<<1,
	// For calls to polymorphic procedures: an argument that needs a target type (`{...}`, `.Member`)
	// with no concrete type hint is left unchecked as a deferred operand instead of erroring, to be
	// resolved once the poly parameter's type is known (see materialize_deferred_untyped_arg).
	UnpackFlag_DeferUntypedArg = 1<<2,
};


gb_internal bool check_unpack_arguments(CheckerContext *ctx, Entity **lhs, isize lhs_count, Array<Operand> *operands, Slice<Ast *> const &rhs_arguments, UnpackFlags flags,
	isize variadic_index = -1) {
	auto const &add_dependencies_from_unpacking = [](CheckerContext *c, Entity **lhs, isize lhs_count, isize tuple_index, isize tuple_count) -> isize {
		if (lhs == nullptr || c->decl == nullptr) {
			return tuple_count;
		}
		for (isize j = 0; (tuple_index + j) < lhs_count && j < tuple_count; j++) {
			Entity *e = lhs[tuple_index + j];
			if (e == nullptr) {
				continue;
			}
			DeclInfo *decl = decl_info_of_entity(e);
			if (decl == nullptr) {
				continue;
			}
			rw_mutex_shared_lock(&decl->deps_mutex);
			rw_mutex_lock(&c->decl->deps_mutex);
			FOR_PTR_SET(dep, decl->deps) {
				ptr_set_add(&c->decl->deps, dep);
			}
			rw_mutex_unlock(&c->decl->deps_mutex);
			rw_mutex_shared_unlock(&decl->deps_mutex);
		}
		return tuple_count;
	};

	bool allow_ok    = (flags & UnpackFlag_AllowOk) != 0;
	bool allow_undef = (flags & UnpackFlag_AllowUndef) != 0;

	bool is_variadic = variadic_index > -1;
	if (!is_variadic) {
		variadic_index = lhs_count;
	}

	bool optional_ok = false;
	isize tuple_index = 0;
	for (Ast *rhs : rhs_arguments) {
		if (rhs->kind == Ast_FieldValue) {
			error(rhs, "Invalid use of 'field = value'");
			rhs = rhs->FieldValue.value;
		}

		CheckerContext c_ = *ctx;
		CheckerContext *c = &c_;

		Operand o = {};

		Type *type_hint = nullptr;

		if (lhs != nullptr) {
			if (tuple_index < variadic_index) {
				// NOTE(bill): override DeclInfo for dependency
				Entity *e = lhs[tuple_index];
				if (e != nullptr) {
					type_hint = e->type;
				}
			} else if (is_variadic) {
				Entity *e = lhs[variadic_index];
				if (e != nullptr) {
					GB_ASSERT(e->flags & EntityFlag_Ellipsis);
					GB_ASSERT(is_type_slice(e->type));
					type_hint = e->type->Slice.elem;
				}
			}
		}

		Ast *rhs_expr = unparen_expr(rhs);
		bool defer_untyped_arg =
			(flags & UnpackFlag_DeferUntypedArg) != 0 &&
			arg_is_deferrable_untyped_expr(rhs) &&
			(type_hint == nullptr || is_type_polymorphic(type_hint));
		if (defer_untyped_arg) {
			// NOTE(bill): Leave the argument unchecked; its type comes from the resolved poly parameter later.
			// Kept as an "invalid" operand so polymorphic determination treats it as carrying no info.
			o.mode = Addressing_Invalid;
			o.type = t_invalid;
			o.expr = rhs;
			o.deferred_untyped_arg = true;
		} else if (allow_undef && rhs_expr != nullptr && rhs_expr->kind == Ast_Uninit) {
			// NOTE(bill): Just handle this very specific logic here
			o.type = t_untyped_uninit;
			o.mode = Addressing_Value;
			o.expr = rhs;
			add_type_and_value(c, rhs, o.mode, o.type, o.value);
		} else {
			if (allow_ok && lhs_count == 2 && rhs_arguments.count == 1) {
				mark_optional_ok_if_type_assertion(rhs);
			}
			check_expr_base(c, &o, rhs, type_hint);
		}
		if (o.mode == Addressing_NoValue) {
			error_operand_no_value(&o);
			o.mode = Addressing_Invalid;
		}

		if (o.type == nullptr || o.type->kind != Type_Tuple) {
			if (allow_ok && lhs_count == 2 && rhs_arguments.count == 1 &&
			    (o.mode == Addressing_MapIndex || o.mode == Addressing_OptionalOk || o.mode == Addressing_OptionalOkPtr)) {
				Ast *expr = unparen_expr(o.expr);

				Operand val0 = o;
				Operand val1 = o;
				val0.mode = Addressing_Value;
				val1.mode = Addressing_Value;
				val1.type = t_untyped_bool;

				check_promote_optional_ok(c, &o, nullptr, &val1.type);

				if (expr->kind == Ast_TypeAssertion &&
				    (o.mode == Addressing_OptionalOk || o.mode == Addressing_OptionalOkPtr)) {
					// NOTE(bill): Used only for optimizations in the backend
					if (is_blank_ident(lhs[0]->token)) {
						expr->TypeAssertion.ignores[0] = true;
					}
					if (is_blank_ident(lhs[1]->token)) {
						expr->TypeAssertion.ignores[1] = true;
					}
				}

				array_add(operands, val0);
				array_add(operands, val1);
				optional_ok = true;
				tuple_index += add_dependencies_from_unpacking(c, lhs, lhs_count, tuple_index, 2);
			} else {
				array_add(operands, o);
				tuple_index += 1;
			}
		} else {
			TypeTuple *tuple = &o.type->Tuple;
			for (Entity *e : tuple->variables) {
				o.type = e->type;
				array_add(operands, o);
			}

			isize count = tuple->variables.count;
			tuple_index += add_dependencies_from_unpacking(c, lhs, lhs_count, tuple_index, count);
		}
	}

	return optional_ok;
}

gb_internal isize get_procedure_param_count_excluding_defaults(Type *pt, isize *param_count_) {
	GB_ASSERT(pt != nullptr);
	GB_ASSERT(pt->kind == Type_Proc);
	isize param_count = 0;
	isize param_count_excluding_defaults = 0;
	bool variadic = pt->Proc.variadic;
	TypeTuple *param_tuple = nullptr;

	if (pt->Proc.params != nullptr) {
		param_tuple = &pt->Proc.params->Tuple;

		param_count = param_tuple->variables.count;
		if (variadic) {
			for (isize i = param_count-1; i >= 0; i--) {
				Entity *e = param_tuple->variables[i];
				if (e->kind == Entity_TypeName) {
					break;
				}

				if (e->kind == Entity_Variable) {
					if (e->Variable.param_value.kind != ParameterValue_Invalid) {
						param_count--;
						continue;
					}
				}
				break;
			}
			param_count--;
		}
	}

	param_count_excluding_defaults = param_count;
	if (param_tuple != nullptr) {
		for (isize i = param_count-1; i >= 0; i--) {
			Entity *e = param_tuple->variables[i];
			if (e->kind == Entity_TypeName) {
				break;
			}

			if (e->kind == Entity_Variable) {
				if (e->Variable.param_value.kind != ParameterValue_Invalid) {
					param_count_excluding_defaults--;
					continue;
				}
			}
		}
	}

	if (param_count_) *param_count_ = param_count;
	return param_count_excluding_defaults;
}


gb_internal isize lookup_procedure_parameter(TypeProc *pt, String const &parameter_name) {
	isize param_count = pt->param_count;
	for (isize i = 0; i < param_count; i++) {
		Entity *e = pt->params->Tuple.variables[i];
		String name = e->token.string;
		if (is_blank_ident(name)) {
			continue;
		}
		if (name == parameter_name) {
			return i;
		}
	}
	return -1;
}

gb_internal isize lookup_procedure_parameter(Type *type, String const &parameter_name) {
	type = base_type(type);
	GB_ASSERT(type->kind == Type_Proc);
	return lookup_procedure_parameter(&type->Proc, parameter_name);
}

gb_internal Ast *caller_expression(Ast *call, TypeProc *pt, ParameterValue const &value) {
	Ast *orig = unparen_expr(value.original_ast_expr);
	if (orig->kind == Ast_BasicDirective) {
		return call;
	}

	String name = orig->CallExpr.args[0]->Ident.token.string;
	isize index = lookup_procedure_parameter(pt, name);
	GB_ASSERT(index >= 0);

	AstSplitArgs *args = call->CallExpr.split_args;
	for (Ast *arg : args->named) {
		ast_node(fv, FieldValue, arg);
		if (fv->field->Ident.token.string == name) {
			return fv->value;
		}
	}
	return index < args->positional.count ? args->positional[index] : nullptr;
}

// Resolve a deferred untyped argument (`{...}`, `.Member`) now that its parameter type is known.
// `param_type` is the concrete (post-substitution) parameter/element type for the slot. On success the
// operand is checked against it as if it had been written with that type; on failure it is marked
// invalid. When !show_error the check is muted (trial scoring of a procedure-group candidate) but its
// failure is still recorded, so the candidate can be rejected without printing anything.
gb_internal void materialize_deferred_untyped_arg(CheckerContext *c, Operand *o, Type *param_type, bool show_error) {
	GB_ASSERT(o->deferred_untyped_arg);
	o->deferred_untyped_arg = false;
	Ast *expr = o->expr;

	if (param_type == nullptr || param_type == t_invalid || is_type_polymorphic(param_type)) {
		// The slot's type could not be determined from the other arguments, so the argument is genuinely
		// untypable here (e.g. `proc(e: $E)` called with a bare `{...}`). Leave it invalid; polymorphic
		// determination has already reported why the type could not be resolved.
		o->mode = Addressing_Invalid;
		o->type = t_invalid;
		return;
	}

	if (show_error) {
		// Commit (the chosen overload): check the real node so its type is recorded exactly once.
		check_expr_base(c, o, expr, param_type);
	} else {
		// Trial (procedure-group scoring): check a *clone* so the real node's cached type is never
		// polluted across candidates that may resolve the slot to different types. Errors are muted but
		// still counted, so a candidate that the argument does not fit is rejected without printing.
		Ast *trial = clone_ast(expr);
		i64 muted_before = error_mute_count();
		begin_error_mute();
		check_expr_base(c, o, trial, param_type);
		end_error_mute();
		if (error_mute_count() != muted_before) {
			o->mode = Addressing_Invalid;
			o->type = t_invalid;
		}
	}
}

// NOTE(bill): The element type that the arguments of a polymorphic variadic parameter determine.
// The first typed argument decides it.
// With only untyped arguments, the default type of the first one does.
// An untyped `nil`, or an argument whose type comes from the parameter, cannot decide it.
gb_internal Type *polymorphic_variadic_element_hint(Slice<Operand> const &operands) {
	Type *untyped_default = nullptr;
	for (Operand const &o : operands) {
		if (o.deferred_untyped_arg || o.type == nullptr || !is_operand_value(o)) {
			continue;
		}
		if (is_type_typed(o.type)) {
			return o.type;
		}
		if (untyped_default == nullptr) {
			Type *t = default_type(o.type);
			if (is_type_typed(t)) {
				untyped_default = t;
			}
		}
	}
	return untyped_default;
}

gb_internal CallArgumentError check_call_arguments_internal(CheckerContext *c, Ast *call,
	Entity *entity, Type *proc_type,
	Array<Operand> positional_operands, Array<Operand> const &named_operands,
	CallArgumentErrorMode show_error_mode,
	CallArgumentData *data,
	bool checking_proc_group) {
	TEMPORARY_ALLOCATOR_GUARD();

	CallArgumentError err = CallArgumentError_None;

	ast_node(ce, CallExpr, call);
	GB_ASSERT(is_type_proc(proc_type));
	proc_type = base_type(proc_type);
	TypeProc *pt = &proc_type->Proc;

	isize param_count = 0;
	isize param_count_excluding_defaults = get_procedure_param_count_excluding_defaults(proc_type, &param_count);
	bool variadic = pt->variadic;
	bool vari_expand = (ce->ellipsis.pos.line != 0);
	i64 score = 0;
	bool show_error = show_error_mode == CallArgumentErrorMode::ShowErrors;

	Type *final_proc_type = proc_type;
	Entity *gen_entity = nullptr;
	bool bound_by_later_arg = false;

	if (vari_expand && !variadic) {
		if (show_error) {
			error(ce->ellipsis,
			      "Cannot use '..' in call to a non-variadic procedure: '%.*s'",
			      LIT(ce->proc->Ident.token.string));
		}
		err = CallArgumentError_NonVariadicExpand;
	} else if (vari_expand && pt->c_vararg) {
		if (show_error) {
			error(ce->ellipsis,
			      "Cannot use '..' in call to a '#c_vararg' variadic procedure: '%.*s'",
			      LIT(ce->proc->Ident.token.string));
		}
		err = CallArgumentError_NonVariadicExpand;
	}

	GB_ASSERT(ce->split_args);
	auto visited = temporary_slice_make<bool>(pt->param_count);
	auto ordered_operands = array_make<Operand>(temporary_allocator(), pt->param_count);
	defer ({
		for (Operand const &o : ordered_operands) {
			if (o.expr != nullptr) {
				call->viral_state_flags |= o.expr->viral_state_flags;
			}
		}
	});

	isize positional_operand_count = positional_operands.count;
	if (variadic) {
		positional_operand_count = gb_min(positional_operands.count, pt->variadic_index);
	} else if (positional_operand_count > pt->param_count) {
		err = CallArgumentError_TooManyArguments;
		if (show_error) {
			gbString proc_str = expr_to_string(ce->proc);
			defer (gb_string_free(proc_str));
			if (param_count_excluding_defaults != pt->param_count) {
				char const *err_fmt = "Too many arguments for '%s', expected %td..=%td arguments, got %td";
				error(call, err_fmt, proc_str, param_count_excluding_defaults, cast(isize)pt->param_count, positional_operands.count);
			} else {
				char const *err_fmt = "Too many arguments for '%s', expected %td arguments, got %td";
				error(call, err_fmt, proc_str, cast(isize)pt->param_count, positional_operands.count);
			}
		}
		return err;
	}
	positional_operand_count = gb_min(positional_operand_count, pt->param_count);

	for (isize i = 0; i < positional_operand_count; i++) {
		ordered_operands[i] = positional_operands[i];
		visited[i] = true;
	}

	auto variadic_operands = slice(slice_from_array(positional_operands), positional_operand_count, positional_operands.count);

	bool named_variadic_param = false;

	if (named_operands.count != 0) {
		GB_ASSERT(ce->split_args->named.count == named_operands.count);
		for_array(i, ce->split_args->named) {
			Ast *arg = ce->split_args->named[i];
			Operand operand = named_operands[i];

			ast_node(fv, FieldValue, arg);
			if (fv->field->kind != Ast_Ident) {
				if (show_error) {
					gbString expr_str = expr_to_string(fv->field);
					error(arg, "Invalid parameter name '%s' in procedure call", expr_str);
					gb_string_free(expr_str);
				}
				err = CallArgumentError_InvalidFieldValue;
				continue;
			}
			String name = fv->field->Ident.token.string;
			isize param_index = lookup_procedure_parameter(pt, name);
			if (param_index < 0) {
				if (show_error) {
					error(arg, "No parameter named '%.*s' for this procedure type", LIT(name));
				}
				err = CallArgumentError_ParameterNotFound;
				continue;
			}
			if (pt->variadic && param_index == pt->variadic_index) {
				named_variadic_param = true;
			}
			if (visited[param_index]) {
				if (show_error) {
					error(arg, "Duplicate parameter '%.*s' in procedure call", LIT(name));
				}
				err = CallArgumentError_DuplicateParameter;
				continue;
			}

			visited[param_index] = true;
			ordered_operands[param_index] = operand;
			if (show_error) {
				add_semantic_ident(c->info, fv->field, pt->params->Tuple.variables[param_index], false);
			}
		}
	}

	isize dummy_argument_count = 0;
	bool actually_variadic = false;

	if (variadic) {
		if (visited[pt->variadic_index]) {
			if (positional_operand_count < positional_operands.count) {
				if (show_error) {
					String name = pt->params->Tuple.variables[pt->variadic_index]->token.string;
					error(call, "Variadic parameters already handled with a named argument '%.*s' in procedure call", LIT(name));
				}
				err = CallArgumentError_DuplicateParameter;
			}
		} else {
			visited[pt->variadic_index] = true;

			Operand *variadic_operand = &ordered_operands[pt->variadic_index];

			if (vari_expand) {
				if (variadic_operands.count == 0) {
					if (show_error) {
						String variadic_name = pt->params->Tuple.variables[pt->variadic_index]->token.string;
						if (positional_operands.count == 0) {
							error(ce->ellipsis, "'..' must expand into the variadic parameter '%.*s'", LIT(variadic_name));
						} else {
							isize index = positional_operands.count-1;
							Ast *expanded = positional_operands[index].expr;
							String param_name = pt->params->Tuple.variables[index]->token.string;
							gbString expr_str = expr_to_string(expanded);
							error(expanded, "'..%s' is in the position of parameter '%.*s', but '..' must expand into the variadic parameter '%.*s'", expr_str, LIT(param_name), LIT(variadic_name));
							gb_string_free(expr_str);
						}
					}
					return CallArgumentError_NonVariadicExpand;
				} else {
					GB_ASSERT(variadic_operands.count != 0);
					*variadic_operand = variadic_operands[0];
					variadic_operand->type = default_type(variadic_operand->type);
					actually_variadic = true;
				}
			} else {
				AstFile *f = call->file();

				// HACK(bill): this is an awful hack
				Operand o = {};
				o.mode = Addressing_Value;
				o.expr = ast_ident(f, make_token_ident("nil"));
				o.expr->Ident.token.pos = ast_token(call).pos;
				if (variadic_operands.count != 0) {
					actually_variadic = true;
					o.expr->Ident.token.pos = ast_token(variadic_operands[0].expr).pos;

					Entity *vt = pt->params->Tuple.variables[pt->variadic_index];
					o.type = vt->type;
					if (is_type_polymorphic(vt->type)) {
						// NOTE(bill): The arguments determine a polymorphic element type, e.g. the `E` of `proc(args: ..$E)`.
						if (Type *elem = polymorphic_variadic_element_hint(variadic_operands)) {
							o.type = alloc_type_slice(elem);
						}
					}
				} else {
					dummy_argument_count += 1;
					o.type = t_untyped_nil;
				}
				*variadic_operand = o;
			}
		}
	}

	for (isize i = 0; i < pt->param_count; i++) {
		if (visited[i]) {
			continue;
		}
		Entity *e = pt->params->Tuple.variables[i];
		bool context_allocator_error = false;
		if (e->kind == Entity_Variable) {
			if (e->Variable.param_value.kind != ParameterValue_Invalid) {
				if (ast_file_vet_explicit_allocators(c->file) && !checking_proc_group) {
					// NOTE(lucas): check if we are trying to default to context.allocator or context.temp_allocator
					if (e->Variable.param_value.original_ast_expr->kind == Ast_SelectorExpr) {
						auto& expr = e->Variable.param_value.original_ast_expr->SelectorExpr.expr;
						auto& selector = e->Variable.param_value.original_ast_expr->SelectorExpr.selector;
						if (expr->kind == Ast_Implicit &&
							expr->Implicit.string == STR_LIT("context") &&
							selector->kind == Ast_Ident &&
							(selector->Ident.token.string == STR_LIT("allocator") ||
								selector->Ident.token.string == STR_LIT("temp_allocator"))) {
							context_allocator_error = true;
						}
					}
				}

				if (!context_allocator_error) {
					if (is_type_polymorphic(e->type) && (e->Variable.param_value.kind == ParameterValue_Constant || e->Variable.param_value.kind == ParameterValue_Deferred)) {
						// NOTE(Jeroen): The parameter type is still polymorphic, so a constant default
						// (e.g. `y: T = 0`) or a deferred one (e.g. `y: T = T{}`)
						// cannot be typed as '$T' here.
						// Defer it like an untyped argument: determination resolves the parameter
						// from the other arguments, then the default is taken from the instantiated
						// procedure's parameter, which was checked in the callee's scope
						// against the concrete type.
						ordered_operands[i].mode = Addressing_Invalid;
						ordered_operands[i].type = t_invalid;
						ordered_operands[i].expr = e->Variable.param_value.original_ast_expr;
						ordered_operands[i].deferred_untyped_arg = true;
					} else {
						ordered_operands[i].mode = Addressing_Value;
						ordered_operands[i].type = e->type;
						if (e->Variable.param_value.kind == ParameterValue_Nil)
							ordered_operands[i].type = t_untyped_nil;
						if (e->Variable.param_value.kind == ParameterValue_Constant) {
							// so a `#const` parameter accepts its own default
							ordered_operands[i].mode  = Addressing_Constant;
							ordered_operands[i].value = e->Variable.param_value.value;
						}
						ordered_operands[i].expr = e->Variable.param_value.original_ast_expr;
					}

					dummy_argument_count += 1;
					score += assign_score_function(1);
					continue;
				}
			}
		}

		if (show_error) {
			if (context_allocator_error) {
				gbString str = type_to_string(e->type);
				error(call, "Parameter '%.*s' of type '%s' must be explicitly provided in procedure call",
				      LIT(e->token.string), str);
				gb_string_free(str);
			} else if (e->kind == Entity_TypeName) {
				error(call, "Type parameter '%.*s' is missing in procedure call",
				      LIT(e->token.string));
			} else if (e->kind == Entity_Constant && e->Constant.value.kind != ExactValue_Invalid) {
				// Ignore
			} else {
				gbString str = type_to_string(e->type);
				error(call, "Parameter '%.*s' of type '%s' is missing in procedure call",
				      LIT(e->token.string), str);
				gb_string_free(str);
			}
		}
		err = CallArgumentError_ParameterMissing;
	}

	auto eval_param_and_score = [](CheckerContext *c, Operand *o, Type *param_type, CallArgumentError &err, bool param_is_variadic, Entity *e, bool show_error) -> i64 {
		bool allow_array_programming = !(e && (e->flags & EntityFlag_NoBroadcast));
		// NOTE(bill): If the parameter type is still polymorphic here, the callee was not instantiated for this call (e.g. a disabled polymorphic proc, whose body is elided).
		// A polymorphic '$T' gives an untyped argument nothing concrete to convert to, so default it to its own type rather than reporting a nonsense "cannot convert untyped value to '$T'".
		if (show_error && is_type_polymorphic(param_type) && o->mode != Addressing_Invalid && is_type_untyped(o->type)) {
			Type *dt = default_type(o->type);
			if (dt != nullptr && is_type_typed(dt)) {
				update_untyped_expr_type(c, o->expr, dt, true);
				o->type = dt;
			}
		}
		i64 s = 0;
		if (!check_is_assignable_to_with_score(c, o, param_type, &s, param_is_variadic, allow_array_programming)) {
			bool ok = false;
			if (e && (e->flags & EntityFlag_AnyInt)) {
				if (o->mode != Addressing_Type && is_type_integer(param_type) && (is_type_integer(o->type) || is_type_enum(o->type))) {
					if (o->mode == Addressing_Constant) {
						// constants have to fit the parameter
						ok = check_representable_as_constant(c, o->value, param_type, &o->value);
					} else {
						ok = check_is_castable_to(c, o, param_type);
					}
				}
			}
			if (!allow_array_programming && check_is_assignable_to_with_score(c, o, param_type, nullptr, param_is_variadic, !allow_array_programming)) {
				if (show_error) {
					error(o->expr, "'#no_broadcast' disallows automatic broadcasting a value across all elements of an array-like type in a procedure argument");
				}
			}
			if (ok) {
				s = assign_score_function(MAXIMUM_TYPE_DISTANCE);
			} else {
				if (show_error) {
					check_assignment(c, o, param_type, str_lit("procedure argument"));
				}
				err = CallArgumentError_WrongTypes;
			}
		} else if (show_error) {
			check_assignment(c, o, param_type, str_lit("procedure argument"));
		}

		if (e && e->flags & EntityFlag_ConstInput) {
			if (o->mode != Addressing_Constant) {
				if (show_error) {
					error(o->expr, "Expected a constant value for the argument '%.*s'", LIT(e->token.string));
				}
				err = CallArgumentError_NoneConstantParameter;
			}
		}

		// an `asm` template's `$` parameter is encoded as an immediate, so only a constant can reach it
		if (e && e->kind == Entity_Variable && (e->flags & EntityFlag_PolyConst)) {
			if (o->mode != Addressing_Constant) {
				if (show_error) {
					gbString str = expr_to_string(o->expr);
					error(o->expr, "Expected a constant value for the '$' immediate '%.*s', got %s", LIT(e->token.string), str);
					gb_string_free(str);
				}
				err = CallArgumentError_NoneConstantParameter;
			}
		}

		if (e && e->kind == Entity_Constant && is_type_proc(e->type)) {
			bool ok = false;
			if (o->mode == Addressing_Constant) {
				ok = true;
			} else if (o->value.kind == ExactValue_Procedure) {
				ok = true;
			}

			if (!ok) {
				if (show_error) {
					error(o->expr, "Expected a constant procedure value for the argument '%.*s'", LIT(e->token.string));
				}
				err = CallArgumentError_NoneConstantParameter;
			}
		}

		if (!err && is_type_any(param_type)) {
			add_type_info_type(c, o->type);
		}
		if (o->mode == Addressing_Type && is_type_typeid(param_type)) {
			add_type_info_type(c, o->type);
			add_type_and_value(c, o->expr, Addressing_Value, param_type, exact_value_typeid(o->type));
		} else if (show_error && is_type_untyped(o->type)) {
			update_untyped_expr_type(c, o->expr, param_type, true);
		}

		return s;
	};


	if (ordered_operands.count == 0 && param_count_excluding_defaults == 0) {
		err = CallArgumentError_None;

		if (variadic) {
			GB_ASSERT(pt->params != nullptr && pt->params->Tuple.variables.count > 0);
			Type *t = pt->params->Tuple.variables[0]->type;
			if (is_type_polymorphic(t)) {
				if (show_error) {
					error(call, "Ambiguous call to a polymorphic variadic procedure with no variadic input");
				}
				err = CallArgumentError_AmbiguousPolymorphicVariadic;
			}
		}
	} else {
		if (pt->is_polymorphic && !pt->is_poly_specialized && err == CallArgumentError_None) {
			PolyProcData poly_proc_data = {};
			if (find_or_generate_polymorphic_procedure_from_parameters(c, entity, &ordered_operands, call, &poly_proc_data)) {
				gen_entity = poly_proc_data.gen_entity;
				bound_by_later_arg = poly_proc_data.bound_by_later_arg;
				Type *gept = base_type(proc_entity_full_type(gen_entity));
				GB_ASSERT(is_type_proc(gept));
				final_proc_type = proc_entity_full_type(gen_entity);
				pt = &gept->Proc;

			} else {
				err = CallArgumentError_WrongTypes;
			}
		}

		for (isize i = 0; i < pt->param_count; i++) {
			Operand *o = &ordered_operands[i];
			Entity *param = pt->params->Tuple.variables[i];

			// LLVM evaluates these defaults in the caller.
			// Replay the selected expression's bindings there including on a specialization lookup hit.
			if (build_context.fingerprint_mode != Fingerprint_Disabled && !visited[i] &&
			    param->kind == Entity_Variable && param->Variable.param_value.kind == ParameterValue_Value) {
				for (Ast *site : param->Variable.param_value.runtime.sites) {
					record_fingerprint_site(c, site);
				}
			}
			if (o->deferred_untyped_arg && !visited[i] && param->kind == Entity_Variable && !is_type_polymorphic(param->type)) {
				o->deferred_untyped_arg = false;
				o->mode = Addressing_Value;
				o->type = param->type;
				o->expr = param->Variable.param_value.original_ast_expr;
				switch (param->Variable.param_value.kind) {
				case ParameterValue_Nil:
					o->type = t_untyped_nil;
					break;
				case ParameterValue_Constant:
					o->mode  = Addressing_Constant;
					o->value = param->Variable.param_value.value;
					break;
				case ParameterValue_Invalid:
					o->mode = Addressing_Invalid;
					err = CallArgumentError_WrongTypes;
					break;
				}
			}
			if (o->deferred_untyped_arg) {
				materialize_deferred_untyped_arg(c, o, param->type, show_error);
				if (o->mode == Addressing_Invalid) {
					err = CallArgumentError_WrongTypes;
				}
			}
			if (o->mode == Addressing_Invalid) {
				continue;
			}

			Entity *e = pt->params->Tuple.variables[i];
			bool param_is_variadic = pt->variadic && pt->variadic_index == i;

			if (e->kind == Entity_TypeName) {
				GB_ASSERT(pt->is_polymorphic);
				if (o->mode != Addressing_Type) {
					if (show_error) {
						error(o->expr, "Expected a type for the argument '%.*s'", LIT(e->token.string));
					}
					err = CallArgumentError_WrongTypes;
				}
				if (are_types_identical(e->type, o->type)) {
					score += assign_score_function(1);
				} else {
					score += assign_score_function(MAXIMUM_TYPE_DISTANCE);
				}
				continue;
			}

			if (param_is_variadic) {
				if (!named_variadic_param) {
					continue;
				}
			}
			score += eval_param_and_score(c, o, e->type, err, false, e, show_error);
		}
	}

	if (variadic) {
		Entity *var_entity = pt->params->Tuple.variables[pt->variadic_index];
		Type *slice = var_entity->type;
		GB_ASSERT(is_type_slice(slice));
		Type *elem = base_type(slice)->Slice.elem;
		Type *t = elem;

		// NOTE(bill): The arguments are not checked against an element type that is still polymorphic.
		bool element_determined = !is_type_polymorphic(t);
		if (!element_determined) {
			if (show_error) {
				ERROR_BLOCK();
				gbString elem_str = type_to_string(elem);
				String name = var_entity->token.string;
				if (variadic_operands.count == 0) {
					error(call, "Cannot infer the polymorphic type '%s' of the variadic parameter '%.*s' without an argument for it", elem_str, LIT(name));
					error_line("\tSuggestion: Pass a typed argument, or a typed slice with '..', e.g. '..[]T{}'\n");
				} else {
					Operand const &first = variadic_operands[0];
					bool passed_a_type = first.mode == Addressing_Type;
					set_caret_label(passed_a_type ? "a type, not a value" : "untyped; its type cannot be determined here");
					error(first.expr, "Cannot infer the polymorphic type '%s' of the variadic parameter '%.*s' from its arguments", elem_str, LIT(name));
					if (passed_a_type) {
						gbString type_str = expr_to_string(first.expr);
						error_line("\tSuggestion: Pass a value of the type, e.g. '%s{}'\n", type_str);
						gb_string_free(type_str);
					} else {
						error_line("\tSuggestion: Give one of the arguments a type, e.g. 'T(x)' or 'T{...}'\n");
					}
				}
				gb_string_free(elem_str);
			}
			err = CallArgumentError_AmbiguousPolymorphicVariadic;
		}

		for (isize operand_index = 0; element_determined && operand_index < variadic_operands.count; operand_index++) {
			Operand *o = &variadic_operands[operand_index];
			Operand deferred_local;
			if (o->deferred_untyped_arg) {
				// `variadic_operands` aliases the shared operand buffer reused across candidates, so
				// resolve into a local copy rather than mutating it in place.
				deferred_local = *o;
				materialize_deferred_untyped_arg(c, &deferred_local, vari_expand ? slice : elem, show_error);
				o = &deferred_local;
				if (o->mode == Addressing_Invalid) {
					err = CallArgumentError_WrongTypes;
				}
			}
			if (vari_expand) {
				t = slice;
				if (operand_index > 0) {
					if (show_error) {
						error(o->expr, "'..' in a variadic procedure can only have one variadic argument at the end");
					}
					if (data) {
						// A synthesised default argument is not evidence of a better match: it
						// contributes assign_score_function(1) as a dummy bonus and is then scored
						// again as a perfect-match argument. Discount both, plus 1 to break the
						// resulting tie, so an exact-arity overload wins.
						score -= dummy_argument_count * (assign_score_function(0) + assign_score_function(1) + 1);
						data->score = score;
						data->result_type = final_proc_type->Proc.results;
						data->gen_entity = gen_entity;
					}
					return CallArgumentError_MultipleVariadicExpand;
				}
			} else if (o->mode != Addressing_Invalid && o->mode != Addressing_Type) {
				Type *embedded = check_using_subtype_value_cut(o->type, t);
				if (embedded != nullptr) {
					if (show_error) {
						gbString elem_str = type_to_string(t);
						gbString param_str = gb_string_make(heap_allocator(), "..");
						param_str = gb_string_append_length(param_str, elem_str, gb_string_length(elem_str));
						gbString where_str = gb_string_make(heap_allocator(), "variadic parameter '");
						where_str = gb_string_append_length(where_str, var_entity->token.string.text, var_entity->token.string.len);
						where_str = gb_string_appendc(where_str, "'");
						String where = make_string(cast(u8 *)where_str, gb_string_length(where_str));
						error_using_subtype_value_cut(o->expr, o->type, t, embedded, "argument", where, param_str);
						gb_string_free(where_str);
						gb_string_free(param_str);
						gb_string_free(elem_str);
					}
					err = CallArgumentError_WrongTypes;
					continue;
				}
			}
			score += eval_param_and_score(c, o, t, err, true, var_entity, show_error);
		}

		if (element_determined && !vari_expand && variadic_operands.count != 0) {
			// NOTE(bill, 2024-07-14): minimize the stack usage for variadic parameters with the backing array
			if (c->decl && c->decl->proc) {
				poly_dep_capture_unreplayable(c);
				bool found = false;
				for (auto &vr : c->decl->proc->variadic_reuses) {
					if (are_types_identical(slice, vr.slice_type)) {
						vr.max_count = gb_max(vr.max_count, variadic_operands.count);
						found = true;
						break;
					}
				}
				if (!found) {
					array_add(&c->decl->proc->variadic_reuses, VariadicReuseData{slice, variadic_operands.count});
				}
			}
		}
	}

	if (data) {
		// A synthesised default argument is not evidence of a better match: it
		// contributes assign_score_function(1) as a dummy bonus and is then scored
		// again as a perfect-match argument. Discount both, plus 1 to break the
		// resulting tie, so an exact-arity overload wins.
		score -= dummy_argument_count * (assign_score_function(0) + assign_score_function(1) + 1);
		data->score = score;
		data->result_type = final_proc_type->Proc.results;
		data->gen_entity = gen_entity;
		data->bound_by_later_arg = bound_by_later_arg;


		Ast *proc_lit = nullptr;
		if (ce->proc->tav.value().kind == ExactValue_Procedure) {
			Ast *vp = unparen_expr(ce->proc->tav.value().value_procedure);
			if (vp && vp->kind == Ast_ProcLit) {
				proc_lit = vp;
			}
		}
		if (proc_lit == nullptr) {
			add_type_and_value(c, ce->proc, Addressing_Value, final_proc_type, {});
		}
	}

	return err;
}

gb_internal bool is_call_expr_field_value(AstCallExpr *ce) {
	GB_ASSERT(ce != nullptr);

	if (ce->args.count == 0) {
		return false;
	}
	return ce->args[0]->kind == Ast_FieldValue;
}

gb_internal Entity **populate_proc_parameter_list(CheckerContext *c, Type *proc_type, isize *lhs_count_) {
	Entity **lhs = nullptr;
	isize lhs_count = -1;

	if (proc_type == nullptr || proc_type == t_invalid) {
		return nullptr;
	}

	GB_ASSERT(is_type_proc(proc_type));
	TypeProc *pt = &base_type(proc_type)->Proc;

	if (!pt->is_polymorphic || pt->is_poly_specialized) {
		if (pt->params != nullptr) {
			lhs = pt->params->Tuple.variables.data;
			lhs_count = pt->params->Tuple.variables.count;
		}
	} else {
		// NOTE(bill): Create 'lhs' list in order to ignore parameters which are polymorphic
		if (pt->params == nullptr)  {
			lhs_count = 0;
		} else {
			lhs_count = pt->params->Tuple.variables.count;
		}
		lhs = gb_alloc_array(permanent_allocator(), Entity *, lhs_count);
		for (isize i = 0; i < lhs_count; i++) {
			Entity *e = pt->params->Tuple.variables[i];
			if (!is_type_polymorphic(e->type)) {
				lhs[i] = e;
			}
		}
	}

	if (lhs_count_) *lhs_count_ = lhs_count;

	return lhs;
}


gb_internal bool evaluate_where_clauses(CheckerContext *ctx, Ast *call_expr, Scope *scope, Slice<Ast *> *clauses, bool print_err) {
	if (clauses != nullptr) {
		for (Ast *clause : *clauses) {
			Operand o = {};
			check_expr(ctx, &o, clause);
			if (o.mode != Addressing_Constant) {
				if (print_err) error(clause, "'where' clauses expect a constant boolean evaluation");
				if (print_err && call_expr) error(call_expr, "at caller location");
				return false;
			} else if (o.value.kind != ExactValue_Bool) {
				if (print_err) error(clause, "'where' clauses expect a constant boolean evaluation");
				if (print_err && call_expr) error(call_expr, "at caller location");
				return false;
			} else if (!o.value.value_bool) {
				if (print_err) {
					ERROR_BLOCK();

					gbString str = expr_to_string(clause);
					error(clause, "'where' clause evaluated to false:\n\t%s", str);
					gb_string_free(str);

					if (scope != nullptr) {
						isize print_count = 0;
						for (auto const &entry : scope->elements) {
							Entity *e = entry.value;
							switch (e->kind) {
							case Entity_TypeName: {
								// NOTE: the leading "  " is required; a genuinely empty line
								// terminates the error message when it is printed.
								if (print_count == 0) error_line("  \n\tWith the following definitions:\n");

								gbString str = type_to_string(e->type);
								error_line("\t\t%.*s :: %s;\n", LIT(e->token.string), str);
								gb_string_free(str);
								print_count += 1;
								break;
							}
							case Entity_Constant: {
								if (print_count == 0) error_line("  \n\tWith the following definitions:\n");

								gbString str = exact_value_to_string(e->Constant.value);
								if (is_type_untyped(e->type)) {
									error_line("\t\t%.*s :: %s;\n", LIT(e->token.string), str);
								} else {
									gbString t = type_to_string(e->type);
									error_line("\t\t%.*s : %s : %s;\n", LIT(e->token.string), t, str);
									gb_string_free(t);
								}
								gb_string_free(str);

								print_count += 1;
								break;
							}
							}
						}
					}

					if (call_expr) {
						TokenPos pos = ast_token(call_expr).pos;
						error_line("%s at caller location\n", token_pos_to_string(pos));
					}
				}
				return false;
			}

			if (ast_file_vet_style(ctx->file)) {
				Ast *c = unparen_expr(clause);
				if (c->kind == Ast_BinaryExpr && c->BinaryExpr.op.kind == Token_CmpAnd) {
					ERROR_BLOCK();
					error(c, "Prefer to separate 'where' clauses with a comma rather than '&&'");
					gbString x = expr_to_string(c->BinaryExpr.left);
					gbString y = expr_to_string(c->BinaryExpr.right);
					error_line("\tSuggestion: '%s, %s'\n", x, y);
					gb_string_free(y);
					gb_string_free(x);
				}
			}

		}
	}

	return true;
}

gb_internal bool check_named_arguments(CheckerContext *c, Type *type, Slice<Ast *> const &named_args, Array<Operand> *named_operands, bool show_error) {
	bool success = true;

	type = base_type(type);
	if (named_args.count > 0) {
		TypeProc *pt = nullptr;
		if (is_type_proc(type)) {
			pt = &type->Proc;
		}

		for_array(i, named_args) {
			Ast *arg = named_args[i];
			if (arg->kind != Ast_FieldValue) {
				if (show_error) {
					error(arg, "Expected a 'field = value'");
				}
				return false;
			}
			ast_node(fv, FieldValue, arg);
			if (fv->field->kind != Ast_Ident) {
				if (show_error) {
					gbString expr_str = expr_to_string(fv->field);
					error(arg, "Invalid parameter name '%s' in procedure call", expr_str);
					gb_string_free(expr_str);
				}
				success = false;
				continue;
			}
			String key = fv->field->Ident.token.string;
			Ast *value = fv->value;

			Type *type_hint = nullptr;
			if (pt) {
				isize param_index = lookup_procedure_parameter(pt, key);
				if (param_index < 0) {
					if (show_error) {
						error(value, "No parameter named '%.*s' for this procedure type", LIT(key));
					}
					success = false;
					continue;
				}

				Entity *e = pt->params->Tuple.variables[param_index];
				if (!is_type_polymorphic(e->type)) {
					type_hint = e->type;
				}

			}
			Operand o = {};
			if (pt != nullptr && pt->is_polymorphic && type_hint == nullptr && arg_is_deferrable_untyped_expr(value)) {
				// Defer: resolved from the poly parameter's type later (see the positional path).
				o.mode = Addressing_Invalid;
				o.type = t_invalid;
				o.expr = value;
				o.deferred_untyped_arg = true;
				array_add(named_operands, o);
				continue;
			}
			check_expr_with_type_hint(c, &o, value, type_hint);
			if (o.mode == Addressing_Invalid) {
				success = false;
			}
			array_add(named_operands, o);
		}

	}
	return success;
}

gb_internal bool check_call_arguments_single(CheckerContext *c, Ast *call, Operand *operand,
	Entity *e, Type *proc_type,
	Array<Operand> const &positional_operands, Array<Operand> const &named_operands,
	CallArgumentErrorMode show_error_mode,
	CallArgumentData *data,
	bool checking_proc_group) {

	bool return_on_failure = show_error_mode == CallArgumentErrorMode::NoErrors;

	Ast *callee = unparen_expr(operand->expr);
	Ast *ident = callee;
	while (ident->kind == Ast_SelectorExpr) {
		Ast *s = ident->SelectorExpr.selector;
		ident = s;
	}

	if (e == nullptr) {
		e = entity_of_node(ident);
		if (e != nullptr) {
			proc_type = e->type;
		}
	}

	GB_ASSERT(proc_type != nullptr);
	Type *checked_type = proc_type;
	proc_type = base_type(proc_type);
	if (proc_type == t_invalid) {
		return false;
	}
	GB_ASSERT(proc_type->kind == Type_Proc);

	CallArgumentError err = check_call_arguments_internal(c, call, e, proc_type, positional_operands, named_operands, show_error_mode, data, checking_proc_group);
	if (return_on_failure && err != CallArgumentError_None) {
		return false;
	}

	Entity *entity_to_use = data->gen_entity != nullptr ? data->gen_entity : e;
	if (!return_on_failure && entity_to_use != nullptr) {
		// a specializing call's arguments include its constant parameters
		Type *callee_type = entity_to_use->type;
		if (data->gen_entity != nullptr) {
			callee_type = proc_entity_full_type(data->gen_entity);
		} else if (proc_type->Proc.is_poly_specialized) {
			callee_type = checked_type;
		}
		add_entity_use(c, ident, entity_to_use);
		update_untyped_expr_type(c, operand->expr, callee_type, true);
		add_type_and_value(c, operand->expr, operand->mode, callee_type, operand->value);
		if (callee != operand->expr) {
			// e.g. `(foo)(x)`, as the backend calls through the unparenthesized callee
			add_type_and_value(c, callee, operand->mode, callee_type, operand->value);
		}
	}

	if (data->gen_entity != nullptr) {
		Entity *e = data->gen_entity;
		DeclInfo *decl = data->gen_entity->decl_info;
		CheckerContext ctx = *c;
		ctx.scope = decl->scope;
		ctx.decl = decl;
		ctx.proc_name = e->token.string;
		ctx.curr_proc_decl = decl;
		ctx.curr_proc_sig  = e->type;

		GB_ASSERT(decl->proc_lit->kind == Ast_ProcLit);
		bool ok = evaluate_where_clauses(&ctx, call, decl->scope, &decl->proc_lit->ProcLit.where_clauses, !return_on_failure);
		if (return_on_failure) {
			if (!ok) {
				return false;
			}

		} else {
			decl->where_clauses_evaluated = true;
			if (is_type_proc(data->gen_entity->type)) {
				Type *t = base_type(entity_to_use->type);
				data->result_type = t->Proc.results;
			}
		}
	}

	return true;
}


gb_internal CallArgumentData check_call_arguments_proc_group(CheckerContext *c, Operand *operand, Ast *call) {
	ast_node(ce, CallExpr, call);
	GB_ASSERT(ce->split_args != nullptr);

	Slice<Ast *> const &positional_args = ce->split_args->positional;
	Slice<Ast *> const &named_args      = ce->split_args->named;

	CallArgumentData data = {};
	data.result_type = t_invalid;

	GB_ASSERT(operand->mode == Addressing_ProcGroup);
	auto procs = proc_group_entities_cloned(c, *operand);

	if (procs.count > 1) {
		isize max_arg_count = positional_args.count + named_args.count;
		for (Ast *arg : positional_args) {
			// NOTE(bill): The only thing that may have multiple values
			// will be a call expression (assuming `or_return` and `()` will be stripped)
			arg = strip_or_return_expr(arg);
			if (arg && arg->kind == Ast_CallExpr) {
				max_arg_count = ISIZE_MAX;
				break;
			}
		}
		if (max_arg_count != ISIZE_MAX) for (Ast *arg : named_args) {
			// NOTE(bill): The only thing that may have multiple values
			// will be a call expression (assuming `or_return` and `()` will be stripped)
			if (arg->kind == Ast_FieldValue) {
				arg = strip_or_return_expr(arg->FieldValue.value);
				if (arg && arg->kind == Ast_CallExpr) {
					max_arg_count = ISIZE_MAX;
					break;
				}
			}
		}

		// ignore named arguments first
		for (Ast *arg : named_args) {
			if (arg->kind != Ast_FieldValue) {
				continue;
			}
			ast_node(fv, FieldValue, arg);
			if (fv->field->kind != Ast_Ident) {
				continue;
			}
			String key = fv->field->Ident.token.string;
			for (isize proc_index = procs.count-1; proc_index >= 0; proc_index--) {
				Type *t = procs[proc_index]->type;
				if (is_type_proc(t)) {
					isize param_index = lookup_procedure_parameter(t, key);
					if (param_index < 0) {
						array_unordered_remove(&procs, proc_index);
					}
				}
			}
		}

		if (procs.count == 0) {
			// if any of the named arguments are wrong, the `procs` will be empty
			// just start from scratch
			array_free(&procs);
			procs = proc_group_entities_cloned(c, *operand);
		}

		// filter by positional argument length
		for (isize proc_index = 0; proc_index < procs.count; /**/) {
			Entity *proc = procs[proc_index];
			Type *pt = base_type(proc->type);
			if (!(pt != nullptr && is_type_proc(pt))) {
				proc_index++;
				continue;
			}

			isize param_count = 0;
			isize param_count_excluding_defaults = get_procedure_param_count_excluding_defaults(pt, &param_count);

			if (param_count_excluding_defaults > max_arg_count) {
				array_unordered_remove(&procs, proc_index);
				continue;
			}
			if (!pt->Proc.variadic && max_arg_count != ISIZE_MAX && param_count < max_arg_count) {
				array_unordered_remove(&procs, proc_index);
				continue;
			}
			proc_index++;
		}
	}

	Entity **lhs = nullptr;
	isize lhs_count = -1;
	i32 variadic_index = -1;

	TEMPORARY_ALLOCATOR_GUARD();

	auto positional_operands = array_make<Operand>(temporary_allocator(), 0, 0);
	auto named_operands = array_make<Operand>(temporary_allocator(), 0, 0);

	if (procs.count == 1) {
		Entity *e = procs[0];
		Type *pt = base_type(e->type);
		if (pt != nullptr && is_type_proc(pt)) {
			lhs = populate_proc_parameter_list(c, pt, &lhs_count);
			if (pt->Proc.variadic) {
				variadic_index = pt->Proc.variadic_index;
			}
		}
		check_unpack_arguments(c, lhs, lhs_count, &positional_operands, positional_args, UnpackFlag_DeferUntypedArg, variadic_index);

		if (check_named_arguments(c, e->type, named_args, &named_operands, true)) {
			check_call_arguments_single(c, call, operand,
				e, e->type,
				positional_operands, named_operands,
				CallArgumentErrorMode::ShowErrors,
				&data, false);
		}
		return data;
	}

	{
		// NOTE(bill, 2019-07-13): This code is used to improve the type inference for procedure groups
		// where the same positional parameter has the same type value (and ellipsis)
		isize proc_arg_count = -1;
		for (Entity *p : procs) {
			Type *pt = base_type(p->type);
			if (pt != nullptr && is_type_proc(pt)) {
				if (proc_arg_count < 0) {
					proc_arg_count = pt->Proc.param_count;
				} else {
					proc_arg_count = gb_min(proc_arg_count, pt->Proc.param_count);
				}
			}
		}

		if (proc_arg_count >= 0) {
			lhs_count = proc_arg_count;
			if (lhs_count > 0)  {
				lhs = gb_alloc_array(temporary_allocator(), Entity *, lhs_count);
				for (isize param_index = 0; param_index < lhs_count; param_index++) {
					Entity *e = nullptr;
					for (Entity *p : procs) {
						Type *pt = base_type(p->type);
						if (!(pt != nullptr && is_type_proc(pt))) {
							continue;
						}

						if (e == nullptr) {
							e = pt->Proc.params->Tuple.variables[param_index];
						} else {
							Entity *f = pt->Proc.params->Tuple.variables[param_index];
							if (e == f) {
								continue;
							}
							if (are_types_identical(e->type, f->type)) {
								bool ee = (e->flags & EntityFlag_Ellipsis) != 0;
								bool fe = (f->flags & EntityFlag_Ellipsis) != 0;
								if (ee == fe) {
									continue;
								}
							}
							// NOTE(bill): Entities are not close enough to be used
							e = nullptr;
							break;
						}
					}
					lhs[param_index] = e;
				}

				for (Entity *p : procs) {
					Type *pt = base_type(p->type);
					if (!(pt != nullptr && is_type_proc(pt))) {
						continue;
					}

					if (pt->Proc.is_polymorphic) {
						if (variadic_index == -1) {
							variadic_index = pt->Proc.variadic_index;
						} else if (variadic_index != pt->Proc.variadic_index) {
							variadic_index = -1;
							break;
						}
					} else {
						variadic_index = -1;
						break;
					}
				}
			}
		}
	}

	check_unpack_arguments(c, lhs, lhs_count, &positional_operands, positional_args, UnpackFlag_DeferUntypedArg, variadic_index);

	for_array(i, named_args) {
		Ast *arg = named_args[i];
		if (arg->kind != Ast_FieldValue) {
			error(arg, "Expected a 'field = value'");
			return data;
		}
		ast_node(fv, FieldValue, arg);
		if (fv->field->kind != Ast_Ident) {
			gbString expr_str = expr_to_string(fv->field);
			error(arg, "Invalid parameter name '%s' in procedure call", expr_str);
			gb_string_free(expr_str);
			return data;
		}
		String key = fv->field->Ident.token.string;
		Ast *value = fv->value;

		Type *type_hint = nullptr;

		for (isize lhs_idx = 0; lhs_idx < lhs_count; lhs_idx++) {
			Entity *e = lhs[lhs_idx];
			if (e != nullptr && e->token.string == key &&
			    !is_type_polymorphic(e->type)) {
				type_hint = e->type;
				break;
			}
		}
		Operand o = {};
		if (arg_is_deferrable_untyped_expr(value) && (type_hint == nullptr || is_type_polymorphic(type_hint))) {
			// Defer: resolved per candidate from each overload's parameter type (see the positional path).
			o.mode = Addressing_Invalid;
			o.type = t_invalid;
			o.expr = value;
			o.deferred_untyped_arg = true;
			array_add(&named_operands, o);
			continue;
		}
		check_expr_with_type_hint(c, &o, value, type_hint);
		array_add(&named_operands, o);
	}

	auto valids = array_make<ValidIndexAndScore>(temporary_allocator(), 0, procs.count);

	auto proc_entities = array_make<Entity *>(temporary_allocator(), 0, procs.count*2 + 1);
	for (Entity *proc : procs) {
		array_add(&proc_entities, proc);
	}

	int max_matched_features = 0;

	gbString expr_name = expr_to_string(operand->expr);
	defer (gb_string_free(expr_name));

	c->in_proc_group = true;
	for_array(i, procs) {
		Entity *p = procs[i];
		if (p->flags & EntityFlag_Disabled) {
			continue;
		}

		Type *pt = base_type(p->type);
		if (pt != nullptr && is_type_proc(pt)) {
			CallArgumentData data = {};
			CheckerContext ctx = *c;

			ctx.no_polymorphic_errors = true;
			ctx.allow_polymorphic_types = is_type_polymorphic_or_specialized_proc(pt);
			ctx.hide_polymorphic_errors = true;

			bool is_a_candidate = check_call_arguments_single(&ctx, call, operand,
				p, pt,
				positional_operands, named_operands,
				CallArgumentErrorMode::NoErrors,
				&data, true);
			if (!is_a_candidate) {
				continue;
			}
			isize index = i;

			ValidIndexAndScore item = {};
			item.score = data.score;
			item.bound_by_later_arg = data.bound_by_later_arg;

			if (data.gen_entity != nullptr) {
				array_add(&proc_entities, data.gen_entity);
				index = proc_entities.count-1;

				// Order candidates:
				//   value-polymorphic > concrete > specialized generic > unconstrained generic
				//
				// `proc($S: string)` specialises on a compile-time *value*
				// `proc(x: $T)` specialises on a *type* and is a fallback, so it should lose
				//  to an exact concrete overload
				// `proc(x: $T/[]$E)` constrains that type, so it is the closer of the two
				//
				// These are small tie-breaks on purpose: assign_score_function(1) is
				// ~a full perfect-match unit and would swamp argument match quality.
				bool has_polymorphic_constant = false;
				bool has_specialized_generic = false;
				if (pt->Proc.params != nullptr) {
					for (Entity *param : pt->Proc.params->Tuple.variables) {
						if (param == nullptr) {
							continue;
						}
						if (param->kind == Entity_Constant) {
							has_polymorphic_constant = true;
						}
						Type *bt = base_type(param->type);
						if (bt != nullptr && bt->kind == Type_Generic && bt->Generic.specialized != nullptr) {
							has_specialized_generic = true;
						}
					}
				}
				if (has_polymorphic_constant) {
					item.score += 2;
				} else {
					item.score += has_specialized_generic ? -1 : -2;
				}
			}

			max_matched_features = gb_max(max_matched_features, matched_target_features(&pt->Proc));

			item.index = index;
			array_add(&valids, item);
		}
	}
	c->in_proc_group = false;

	isize direct_count = 0;
	for (ValidIndexAndScore const &v : valids) {
		if (!v.bound_by_later_arg) {
			valids[direct_count++] = v;
		}
	}
	if (direct_count > 0) {
		valids.count = direct_count;
	}

	if (max_matched_features > 0) {
		for_array(i, valids) {
			// NOTE: A polymorphic candidate appends its instantiated entity to proc_entities above,
			// so valids[i].index can be >= procs.count.
			Entity *p = proc_entities[valids[i].index];
			Type *t = base_type(p->type);
			GB_ASSERT(t->kind == Type_Proc);

			int matched = matched_target_features(&t->Proc);
			valids[i].score += assign_score_function(max_matched_features-matched);
		}
	}

	if (valids.count > 1) {
		array_sort(valids, valid_index_and_score_cmp);
		i64 best_score = valids[0].score;
		Entity *best_entity = proc_entities[valids[0].index];
		GB_ASSERT(best_entity != nullptr);
		for (isize i = 1; i < valids.count; i++) {
			if (best_score > valids[i].score) {
				valids.count = i;
				break;
			}
			if (best_entity == proc_entities[valids[i].index]) {
				valids.count = i;
				break;
			}
		}
	}

	// auto print_argument_types = [&]() {
	// 	error_line("\tGiven argument types: (");
	// 	isize i = 0;
	// 	for (Operand const &o : positional_operands) {
	// 		if (i++ > 0) error_line(", ");
	// 		gbString type = type_to_string(o.type);
	// 		defer (gb_string_free(type));
	// 		error_line("%s", type);
	// 	}
	// 	for (Operand const &o : named_operands) {
	// 		if (i++ > 0) error_line(", ");

	// 		gbString type = type_to_string(o.type);
	// 		defer (gb_string_free(type));

	// 		if (i < ce->split_args->named.count) {
	// 			Ast *named_field = ce->split_args->named[i];
	// 			ast_node(fv, FieldValue, named_field);

	// 			gbString field = expr_to_string(fv->field);
	// 			defer (gb_string_free(field));

	// 			error_line("%s = %s", field, type);
	// 		} else {
	// 			error_line("%s", type);
	// 		}
	// 	}
	// 	error_line(")\n");
	// };

	// A deferred untyped argument has no type of its own yet; show the expression instead of 'invalid type'.
	auto operand_type_string = [](Operand const &o) -> gbString {
		if (o.deferred_untyped_arg) {
			gbString e = expr_to_string(o.expr);
			gbString s = gb_string_append_fmt(gb_string_make(heap_allocator(), ""), "%s (untyped)", e);
			gb_string_free(e);
			return s;
		}
		return type_to_string(o.type);
	};
	auto print_argument_types = [&]() {
		error_line("\tGiven argument types:\n");
		for (Operand const &o : positional_operands) {
			gbString type = operand_type_string(o);
			defer (gb_string_free(type));
			error_line("\t • %s\n", type);
		}
		for_array(i, named_operands) {
			Operand const &o = named_operands[i];
			gbString type = operand_type_string(o);
			defer (gb_string_free(type));

			if (i < ce->split_args->named.count) {
				Ast *named_field = ce->split_args->named[i];
				ast_node(fv, FieldValue, named_field);

				gbString field = expr_to_string(fv->field);
				defer (gb_string_free(field));

				error_line("\t • %s = %s\n", field, type);
			} else {
				error_line("\t • %s\n", type);
			}
		}
	};

	if (valids.count == 0) {
		ERROR_BLOCK();

		// element type of a container type, if any (dynamic array / slice / fixed(-capacity) array)
		auto container_elem = [](Type *t) -> Type * {
			if (t == nullptr) {
				return nullptr;
			}
			switch (t->kind) {
			case Type_DynamicArray:              return t->DynamicArray.elem;
			case Type_FixedCapacityDynamicArray: return t->FixedCapacityDynamicArray.elem;
			case Type_Slice:                     return t->Slice.elem;
			case Type_Array:                     return t->Array.elem;
			}
			return nullptr;
		};
		// NOTE)(bill): resolved container base of a candidate's first parameter, through a pointer and a `$T/...`
		// constraint, e.g. `^$T/[dynamic]$E` -> the `[dynamic]$E` base type
		auto first_param_container_base = [](Entity *proc) -> Type * {
			if (proc == nullptr) {
				return nullptr;
			}
			Type *t = base_type(proc->type);
			if (t == nullptr || t->kind != Type_Proc || t->Proc.param_count == 0) {
				return nullptr;
			}
			Type *p0 = base_type(t->Proc.params->Tuple.variables[0]->type);
			if (p0->kind == Type_Pointer) {
				p0 = base_type(p0->Pointer.elem);
			} else if (p0->kind == Type_MultiPointer) {
				p0 = base_type(p0->MultiPointer.elem);
			}
			while (p0->kind == Type_Generic && p0->Generic.specialized != nullptr) {
				p0 = base_type(p0->Generic.specialized);
			}
			return p0;
		};

		if (procs.count == 0) {
			procs = proc_group_entities_cloned(c, *operand);
		}

		// NOTE(bill): Confident diagnosis:
		// A container-first call (e.g. `append`) where the container matches some overload but a later argument does not match the container's element type.
		// Only fire when an overload actually accepts this container kind, so an unrelated group (nothing close) still gets the generic message.
		// The relevant overloads are still listed below.
		Ast *diag_expr = nullptr;
		isize diag_index = -1;
		Type *diag_elem = nullptr;
		Type *diag_cont = nullptr;
		gbString diag_arg_type = nullptr;
		if (positional_operands.count >= 2 && positional_operands[0].type != nullptr) {
			Type *cont = base_type(type_deref(positional_operands[0].type));
			Type *elem = container_elem(cont);
			bool container_matched = false;
			if (elem != nullptr && !is_type_polymorphic(elem)) {
				for (Entity *proc : procs) {
					Type *p0 = first_param_container_base(proc);
					if (p0 != nullptr && p0->kind == cont->kind) {
						container_matched = true;
						break;
					}
				}
			}
			if (container_matched) {
				for (isize i = 1; i < positional_operands.count; i++) {
					Operand src = positional_operands[i];
					if (src.deferred_untyped_arg || src.mode == Addressing_Invalid || src.type == nullptr) {
						continue;
					}
					// strict: no scalar broadcast, matching the `#no_broadcast` element parameter
					if (check_is_assignable_to(c, &src, elem, false)) {
						continue;
					}
					diag_expr     = src.expr;
					diag_index    = i;
					diag_elem     = elem;
					diag_cont     = cont;
					diag_arg_type = type_to_string(src.type);
					break;
				}
			}
		}

		// NOTE(bill): Missing `&`: a container argument passed by value where an overload wants a pointer
		// to it. Detected only when the element-mismatch diagnosis did not fire. The `&x` suggestion is
		// still printed below by the existing try-address block.
		Ast *addr_expr = nullptr;
		isize addr_index = -1;
		if (diag_expr == nullptr) {
			for (Entity *proc : procs) {
				Type *t = base_type(proc->type);
				if (t == nullptr || t->kind != Type_Proc || t->Proc.params == nullptr) {
					continue;
				}
				isize n = gb_min(cast(isize)t->Proc.param_count, positional_operands.count);
				for (isize i = 0; i < n; i++) {
					Operand src = positional_operands[i];
					if (src.deferred_untyped_arg || src.mode == Addressing_Invalid || src.type == nullptr) {
						continue;
					}
					Type *dst = t->Proc.params->Tuple.variables[i]->type;
					if (check_is_assignable_to(c, &src, dst)) {
						continue;
					}
					if (check_is_assignable_to(c, &src, type_deref(dst))) {
						addr_expr  = src.expr;
						addr_index = i;
						break;
					}
				}
				if (addr_expr != nullptr) {
					break;
				}
			}
		}

		if (diag_expr != nullptr) {
			gbString es = type_to_string(diag_elem);
			gbString cs = type_to_string(diag_cont);
			gbString label = gb_string_make(heap_allocator(), "");
			label = gb_string_append_fmt(label, "expected '%s', found '%s'", es, diag_arg_type);
			set_caret_label(label);
			// secondary span under the container argument, explaining where the element type comes from
			Ast *cont_expr = positional_operands[0].expr;
			gbString sec = gb_string_make(heap_allocator(), "");
			sec = gb_string_append_fmt(sec, "'%s', elements are '%s'", cs, es);
			if (cont_expr != nullptr) {
				set_caret_secondary(ast_token(cont_expr).pos, ast_end_pos(cont_expr), sec);
			}
			error(diag_expr, "mismatched argument #%td in call to '%s'", diag_index+1, expr_name);
			gb_string_free(sec);
			gb_string_free(label);
			gb_string_free(cs);
			gb_string_free(es);
			gb_string_free(diag_arg_type);
		} else if (addr_expr != nullptr) {
			Operand src = positional_operands[addr_index];
			gbString ft = type_to_string(src.type);
			gbString ex = expr_to_string(src.expr);
			gbString label = gb_string_make(heap_allocator(), "");
			label = gb_string_append_fmt(label, "expected '^%s', found '%s', pass '&%s'", ft, ft, ex);
			set_caret_label_vertical(label);
			error(src.expr, "mismatched argument #%td in call to '%s'", addr_index+1, expr_name);
			gb_string_free(label);
			gb_string_free(ex);
			gb_string_free(ft);
		} else {
			error(operand->expr, "No procedures or ambiguous call for procedure group '%s' that match with the given arguments", expr_name);
			if (positional_operands.count == 0 && named_operands.count == 0) {
				error_line("\tNo given arguments\n");
			} else {
				print_argument_types();
			}
		}

		// Try to reduce the list further for `$T: typeid` like parameters
		bool *possibly_ignore = temporary_alloc_array<bool>(procs.count);
		isize possibly_ignore_set = 0;

		if (true) {
			// NOTE(bill): This currently only checks for #soa types
			for_array(i, procs) {
				Entity *proc = procs[i];
				Type *t = base_type(proc->type);
				if (t == nullptr || t->kind != Type_Proc) {
					continue;
				}

				TypeProc *pt = &t->Proc;
				if (pt->param_count == 0) {
					continue;
				}

				for_array(j, pt->params->Tuple.variables) {
					Entity *v = pt->params->Tuple.variables[j];
					if (v->kind != Entity_TypeName) {
						continue;
					}

					Type *dst_t = base_type(v->type);
					while (dst_t->kind == Type_Generic && dst_t->Generic.specialized) {
						dst_t = dst_t->Generic.specialized;
					}

					if (j >= positional_operands.count) {
						continue;
					}
					Operand const &o = positional_operands[j];
					if (o.mode != Addressing_Type) {
						continue;
					}
					Type *t = base_type(o.type);
					if (t->kind == dst_t->kind) {
						continue;
					}
					Type *st = base_type(type_deref(o.type));
					Type *dt = base_type(type_deref(dst_t));
					if (st->kind == dt->kind) {
						continue;
					}
					if (is_type_soa_struct(st)) {
						possibly_ignore[i] = true;
						possibly_ignore_set += 1;
						continue;
					}
				}
			}
		}

		// NOTE(bill): De-emphasise overloads whose first parameter cannot accept the first argument's container, so
		// the "Did you mean" list stays focused. E.g. appending a value to a plain `[dynamic]T` hides the
		// `#soa`, fixed-capacity, and `[]u8`-element `append` overloads. Only affects what is displayed.
		if (positional_operands.count >= 1 && positional_operands[0].type != nullptr) {
			Type *arg0 = base_type(type_deref(positional_operands[0].type));
			if (arg0 != nullptr && arg0->kind != Type_Generic && !is_type_polymorphic(arg0)) {
				Type *arg0_elem = container_elem(arg0);
				for_array(i, procs) {
					if (possibly_ignore[i]) {
						continue;
					}
					Type *p0 = first_param_container_base(procs[i]);
					if (p0 == nullptr || p0->kind == Type_Generic) {
						continue; // unconstrained `$T` or no first parameter: cannot tell, keep it
					}
					bool incompatible = false;
					if (p0->kind != arg0->kind) {
						incompatible = true;
					} else if (arg0_elem != nullptr) {
						// container kinds match; reject an overload that constrains the element type to
						// something the argument's element cannot satisfy (e.g. `$E/u8`)
						Type *p0_elem = container_elem(p0);
						if (p0_elem != nullptr) {
							Type *pe = base_type(p0_elem);
							if (pe->kind == Type_Generic && pe->Generic.specialized != nullptr) {
								Operand src = {Addressing_Value};
								src.type = arg0_elem;
								if (!check_is_assignable_to(c, &src, base_type(pe->Generic.specialized), false)) {
									incompatible = true;
								}
							}
						}
					}
					if (incompatible) {
						possibly_ignore[i] = true;
						possibly_ignore_set += 1;
					}
				}
			}
		}

		if (possibly_ignore_set == procs.count) {
			possibly_ignore_set = 0;
		}


		isize max_name_length = 0;
		isize max_type_length = 0;
		for_array(i, procs) {
			if (possibly_ignore_set != 0 && possibly_ignore[i]) {
				continue;
			}
			Entity *proc = procs[i];
			Type *t = base_type(proc->type);
			if (t == t_invalid) continue;
			String prefix = {};
			String prefix_sep = {};
			if (proc->pkg) {
				prefix = proc->pkg->name;
				prefix_sep = str_lit(".");
			}
			String name = proc->token.string;
			max_name_length = gb_max(max_name_length, prefix.len + prefix_sep.len + name.len);

			gbString pt;
			if (t->Proc.node != nullptr) {
				pt = expr_to_string(t->Proc.node);
			} else {
				pt = type_to_string(t);
			}

			max_type_length = gb_max(max_type_length, gb_string_length(pt));
			gb_string_free(pt);
		}

		isize max_spaces = gb_max(max_name_length, max_type_length);
		char *spaces = temporary_alloc_array<char>(max_spaces+1);
		for (isize i = 0; i < max_spaces; i++) {
			spaces[i] = ' ';
		}
		spaces[max_spaces] = 0;

		{
			// TODO(bill): This is absolutely awful code, that needs improving a lot

			bool try_addr = false;
			isize try_addr_idx = -1;

			for_array(i, procs) {
				if (possibly_ignore_set != 0 && possibly_ignore[i]) {
					continue;
				}
				Entity *proc = procs[i];
				TokenPos pos = proc->token.pos;
				Type *t = base_type(proc->type);
				if (t == t_invalid) continue;
				GB_ASSERT(t->kind == Type_Proc);
				if (t->Proc.params && t->Proc.params->Tuple.variables.count > 0) {
					isize n = gb_min(t->Proc.params->Tuple.variables.count, positional_operands.count);
					for (isize i = 0; i < n; i++) {
						Type *dst = t->Proc.params->Tuple.variables[i]->type;
						Operand src = positional_operands[i];
						if (check_is_assignable_to(c, &src, dst)) {
							// okay
						} else if (check_is_assignable_to(c, &src, type_deref(dst))) {
							try_addr = true;
							if (try_addr_idx < 0) {
								try_addr_idx = i;
							}
						}
					}
				}
			}

			if (try_addr) {
				error_line("  \n");
				error_line("\tSuggestion:\n");
				error_line("\t\t%s(", expr_name);
				isize i = 0;
				for (Operand const &o : positional_operands) {
					if (i++ > 0) error_line(", ");
					gbString expr = expr_to_string(o.expr);
					defer (gb_string_free(expr));

					if (i-1 == try_addr_idx) {
						error_line("&");
					}
					error_line("%s", expr);
				}
				for_array(named_idx, named_operands) {
					Operand const &o = named_operands[named_idx];
					if (i++ > 0) error_line(", ");

					gbString expr = expr_to_string(o.expr);
					defer (gb_string_free(expr));

					if (named_idx < ce->split_args->named.count) {
						Ast *named_field = ce->split_args->named[named_idx];
						ast_node(fv, FieldValue, named_field);

						gbString field = expr_to_string(fv->field);
						defer (gb_string_free(field));

						error_line("%s = %s", field, expr);
					} else {
						error_line("%s", expr);
					}
				}
				error_line(")\n");

				error_line("  \n"); // extra spaces to prevent newlines being consumed by the error handling syste,
			}
		}


		if (procs.count > 0) {
			error_line("Did you mean one of the following overloads?\n");
		}

		for_array(i, procs) {
			if (possibly_ignore_set != 0 && possibly_ignore[i]) {
				continue;
			}
			Entity *proc = procs[i];
			TokenPos pos = proc->token.pos;
			Type *t = base_type(proc->type);
			if (t == t_invalid) continue;
			GB_ASSERT(t->kind == Type_Proc);
			gbString pt;
			defer (gb_string_free(pt));
			if (t->Proc.node != nullptr) {
				pt = expr_to_string(t->Proc.node);
			} else {
				pt = type_to_string(t);
			}
			String prefix = {};
			String prefix_sep = {};
			if (proc->pkg) {
				prefix = proc->pkg->name;
				prefix_sep = str_lit(".");
			}
			String name = proc->token.string;
			isize len = prefix.len + prefix_sep.len + name.len;

			int name_padding = cast(int)gb_max(max_name_length - len, 0);
			int type_padding = cast(int)gb_max(max_type_length - gb_string_length(pt), 0);

			char const *sep = "::";
			if (proc->kind == Entity_Variable) {
				sep = ":=";
			}
			error_line("\t%.*s%.*s%.*s %.*s%s %s %.*sat %s\n",
			           LIT(prefix), LIT(prefix_sep), LIT(name),
			           name_padding, spaces,
			           sep,
			           pt,
			           type_padding, spaces,
			           token_pos_to_string(pos)
			);
		}
		if (procs.count > 0) {
			error_line("\n");
		}

		data.result_type = t_invalid;
		if (procs.count > 0) {
			Type *first_type = base_type(procs[0]->type);
			GB_ASSERT(first_type->kind == Type_Proc);
			Type *first_results = first_type->Proc.results;
			bool all_the_same = true;
			for (isize i = 1; i < procs.count; i++) {
				Type *type = base_type(procs[i]->type);
				if (type->kind != Type_Proc) {
					all_the_same = false;
					break;
				}
				Type *results = type->Proc.results;
				if (!are_types_identical(first_results, results)) {
					all_the_same = false;
					break;
				}
			}
			if (all_the_same && first_results != nullptr) {
				GB_ASSERT_MSG(is_type_tuple(first_results), "%s", type_to_string(first_results));
				data.result_type = first_results;
			}
		}


	} else if (valids.count > 1) {
		ERROR_BLOCK();

		error(operand->expr, "Ambiguous procedure group call '%s' that match with the given arguments", expr_name);
		if (positional_operands.count == 0 && named_operands.count == 0) {
			error_line("\tNo given arguments\n");
		} else {
			print_argument_types();
		}

		for (auto const &valid : valids) {
			Entity *proc = proc_entities[valid.index];
			GB_ASSERT(proc != nullptr);
			TokenPos pos = proc->token.pos;
			Type *t = base_type(proc->type); GB_ASSERT(t->kind == Type_Proc);
			gbString pt = nullptr;
			defer (gb_string_free(pt));
			if (t->Proc.node != nullptr) {
				pt = expr_to_string(t->Proc.node);
			} else {
				pt = type_to_string(t);
			}
			String name = proc->token.string;
			char const *sep = "::";
			if (proc->kind == Entity_Variable) {
				sep = ":=";
			}
			error_line("\t%.*s %s %s ", LIT(name), sep, pt);
			if (proc->decl_info->proc_lit != nullptr) {
				GB_ASSERT(proc->decl_info->proc_lit->kind == Ast_ProcLit);
				auto *pl = &proc->decl_info->proc_lit->ProcLit;
				if (pl->where_token.kind != Token_Invalid) {
					error_line("\n\t\twhere ");
					for_array(j, pl->where_clauses) {
						Ast *clause = pl->where_clauses[j];
						if (j != 0) {
							error_line("\t\t      ");
						}
						gbString str = expr_to_string(clause);
						error_line("%s", str);
						gb_string_free(str);

						if (j != pl->where_clauses.count-1) {
							error_line(",");
						}
					}
					error_line("\n\t");
				}
			}
			error_line("at %s\n", token_pos_to_string(pos));
		}
		data.result_type = t_invalid;
	} else {
		GB_ASSERT(valids.count == 1);
		Ast *ident = operand->expr;
		while (ident->kind == Ast_SelectorExpr) {
			Ast *s = ident->SelectorExpr.selector;
			ident = s;
		}

		Entity *e = proc_entities[valids[0].index];
		GB_ASSERT(e != nullptr);
		// an entity generated by this call takes the arguments of its full signature
		Type *e_type = valids[0].index >= procs.count ? proc_entity_full_type(e) : e->type;

		check_call_arguments_single(c, call, operand,
			e, e_type,
			positional_operands, named_operands,
			CallArgumentErrorMode::ShowErrors,
			&data, false);
		return data;
	}

	return data;
}


gb_internal CallArgumentData check_call_arguments(CheckerContext *c, Operand *operand, Ast *call) {
	Type *proc_type = nullptr;

	CallArgumentData data = {};
	data.result_type = t_invalid;

	proc_type = base_type(operand->type);

	TypeProc *pt = nullptr;
	if (proc_type) {
		pt = &proc_type->Proc;
	}

	TEMPORARY_ALLOCATOR_GUARD();
	ast_node(ce, CallExpr, call);

	bool any_failure = false;

	// Split positional and named args into separate arrays/slices
	Slice<Ast *> positional_args = {};
	Slice<Ast *> named_args = {};

	if (ce->split_args == nullptr) {
		positional_args = ce->args;
		for (isize i = 0; i < ce->args.count; i++) {
			Ast *arg = ce->args.data[i];
			if (arg->kind == Ast_FieldValue) {
				positional_args.count = i;
				break;
			}
		}
		named_args = slice(ce->args, positional_args.count, ce->args.count);

		auto split_args = permanent_alloc_item<AstSplitArgs>();
		split_args->positional = positional_args;
		split_args->named = named_args;
		ce->split_args = split_args;
	} else {
		positional_args = ce->split_args->positional;
		named_args      = ce->split_args->named;
	}

	if (operand->mode == Addressing_ProcGroup) {
		return check_call_arguments_proc_group(c, operand, call);
	}

	TEMPORARY_ALLOCATOR_GUARD();

	auto positional_operands = array_make<Operand>(temporary_allocator(), 0, positional_args.count);
	auto named_operands      = array_make<Operand>(temporary_allocator(), 0, 0);

	if (positional_args.count > 0) {
		Entity **lhs =  nullptr;
		isize lhs_count = -1;
		i32 variadic_index = -1;
		UnpackFlags unpack_flags = UnpackFlag_None;
		if (pt != nullptr)  {
			lhs = populate_proc_parameter_list(c, proc_type, &lhs_count);
			if (pt->variadic) {
				variadic_index = pt->variadic_index;
			}
			if (pt->is_polymorphic) {
				unpack_flags |= UnpackFlag_DeferUntypedArg;
			}
		}
		check_unpack_arguments(c, lhs, lhs_count, &positional_operands, positional_args, unpack_flags, variadic_index);
	}

	if (named_args.count > 0) {
		for_array(i, named_args) {
			Ast *arg = named_args[i];
			if (arg->kind != Ast_FieldValue) {
				error(arg, "Expected a 'field = value'");
				return data;
			}
			ast_node(fv, FieldValue, arg);
			if (fv->field->kind != Ast_Ident) {
				gbString expr_str = expr_to_string(fv->field);
				error(arg, "Invalid parameter name '%s' in procedure call", expr_str);
				any_failure = true;
				gb_string_free(expr_str);
				continue;
			}
			String key = fv->field->Ident.token.string;
			Ast *value = fv->value;

			isize param_index = lookup_procedure_parameter(pt, key);
			Type *type_hint = nullptr;
			if (param_index >= 0) {
				Entity *e = pt->params->Tuple.variables[param_index];
				type_hint = e->type;
			}

			Operand o = {};
			bool defer_untyped_arg =
				pt != nullptr && pt->is_polymorphic &&
				arg_is_deferrable_untyped_expr(value) &&
				(type_hint == nullptr || is_type_polymorphic(type_hint));
			if (defer_untyped_arg) {
				// Mirror the positional path: resolve the argument from the poly parameter's type later.
				o.mode = Addressing_Invalid;
				o.type = t_invalid;
				o.expr = value;
				o.deferred_untyped_arg = true;
			} else {
				check_expr_with_type_hint(c, &o, value, type_hint);
				if (o.mode == Addressing_Invalid) {
					any_failure = true;
				}
			}
			array_add(&named_operands, o);
		}

	}

	if (!any_failure) {
		check_call_arguments_single(c, call, operand,
			nullptr, proc_type,
			positional_operands, named_operands,
			CallArgumentErrorMode::ShowErrors,
			&data, false);
	} else if (pt) {
		data.result_type = pt->results;
	}

	return data;
}

gb_internal isize lookup_polymorphic_record_parameter(Type *t, String parameter_name) {
	if (!is_type_polymorphic_record(t)) {
		return -1;
	}

	TypeTuple *params = get_record_polymorphic_params(t);
	if (params == nullptr) {
		return -1;
	}
	for_array(i, params->variables) {
		Entity *e = params->variables[i];
		String name = e->token.string;
		if (is_blank_ident(name)) {
			continue;
		}
		if (name == parameter_name) {
			return i;
		}
	}
	return -1;
}

gb_internal bool polymorphic_record_has_errors(Type *named_type) {
	// NOTE(bill): whilst this thread is still checking it, its errors so far count for the check referring to it
	for (ErrorRecordInstantiation *r = global_error_context.instantiations.records; r != nullptr; r = r->prev) {
		if (r->named_type == named_type) {
			if (error_thread_count() != r->errors_before) {
				error_count_again();
			}
			return false;
		}
	}

	Type *bt = base_type(named_type);
	switch (bt->kind) {
	case Type_Struct:
		wait_for_struct_fields(bt);
		return bt->Struct.has_errors.load();
	case Type_Union:
		wait_for_union_variants(bt);
		return bt->Union.has_errors.load();
	}
	return false;
}

gb_internal Type *instantiate_polymorphic_record(CheckerContext *c, Type *original_type, Array<Operand> ordered_operands, Ast *call) {
	isize param_count = get_record_polymorphic_params(original_type)->variables.count;

	GenTypesData *found_gen_types = ensure_polymorphic_record_entity_has_gen_types(c, original_type);
	mutex_lock(&found_gen_types->mutex);

	// NOTE(bill, 2026-10-10):
	// check_struct_type/check_union_type release this mutex early (after publishing, before checking members)
	// to avoid a cross-record ABBA, clearing gen_types_locked. The cache-hit path releases it before waiting
	// for the instantiation to be checked.
	bool gen_types_locked = true;
	defer (if (gen_types_locked) mutex_unlock(&found_gen_types->mutex));

	Type *failed_type = nullptr;

	Entity *found_entity = find_polymorphic_record_entity(found_gen_types, param_count, ordered_operands);
	if (found_entity) {
		add_declaration_dependency(c, found_entity);

		mutex_unlock(&found_gen_types->mutex);
		gen_types_locked = false;
		if (!polymorphic_record_has_errors(found_entity->type)) {
			return found_entity->type;
		}

		// NOTE: an instantiation with errors is checked again (unpublished) at every use, so that each use
		// reports or mutes them just as the first use did
		failed_type = found_entity->type;
	}

	isize instantiation_depth = 1;
	for (ErrorRecordInstantiation *r = global_error_context.instantiations.records; r != nullptr; r = r->prev) {
		instantiation_depth += 1;
	}
	Token instantiation_token = call != nullptr ? ast_token(call) : original_type->Named.type_name->token;
	check_polymorphic_instantiation_depth(instantiation_depth, instantiation_token, original_type->Named.name);

	CheckerContext ctx = *c;

	// NOTE(bill): We need to make sure the lookup scope for the record is the same as where it was created
	ctx.scope = polymorphic_record_parent_scope(original_type);

	// NOTE(bill): the instance's members are only checked by its first use because their dependencies are the instance's own and each use depends on the instance instead
	ctx.decl = make_decl_info(ctx.scope, nullptr);

	if (original_type->Named.type_name && original_type->Named.type_name->file) {
		ctx.file = original_type->Named.type_name->file;
		ctx.pkg = ctx.file->pkg;
	}
	GB_ASSERT(ctx.scope != nullptr);

	Type *bt = base_type(original_type);
	String generated_name = failed_type ? failed_type->Named.name : make_string_c(expr_to_string_exact(call));

	Type *named_type = alloc_type_named(generated_name, nullptr, nullptr);
	ErrorRecordInstantiation instantiation = {global_error_context.instantiations.records, call, failed_type ? failed_type : named_type, error_thread_count()};
	global_error_context.instantiations.records = &instantiation;

	Type *        original_type_for_poly = failed_type == nullptr ? original_type   : nullptr;
	GenTypesData *gen_types_to_unlock    = failed_type == nullptr ? found_gen_types : nullptr;

	if (bt->kind == Type_Struct) {
		Ast *node = clone_ast(bt->Struct.node);

		Type *struct_type = alloc_type_struct();
		struct_type->Struct.node = node;
		struct_type->Struct.polymorphic_parent = original_type;
		set_base_type(named_type, struct_type);

		check_open_scope(&ctx, node);
		check_struct_type(&ctx, struct_type, node, &ordered_operands, named_type, original_type_for_poly, gen_types_to_unlock);

		// check_struct_type released found_gen_types->mutex after publishing the instantiation.
		gen_types_locked = false;
		check_close_scope(&ctx);
	} else if (bt->kind == Type_Union) {
		Ast *node = clone_ast(bt->Union.node);

		Type *union_type = alloc_type_union();
		union_type->Union.node = node;
		union_type->Union.polymorphic_parent = original_type;
		set_base_type(named_type, union_type);

		check_open_scope(&ctx, node);
		check_union_type(&ctx, union_type, node, &ordered_operands, named_type, original_type_for_poly, gen_types_to_unlock);

		// check_union_type released found_gen_types->mutex after publishing the instantiation.
		gen_types_locked = false;
		check_close_scope(&ctx);
	} else {
		GB_PANIC("Unsupported parametric polymorphic record type");
	}
	global_error_context.instantiations.records = instantiation.prev;

	if (failed_type != nullptr) {
		return failed_type;
	}
	add_declaration_dependency(c, named_type->Named.type_name);
	return named_type;
}

gb_internal CallArgumentError check_polymorphic_record_type(CheckerContext *c, Operand *operand, Ast *call) {
	TEMPORARY_ALLOCATOR_GUARD();

	ast_node(ce, CallExpr, call);

	Type *original_type = operand->type;
	GB_ASSERT(is_type_polymorphic_record(original_type));

	bool show_error = true;

	Array<Operand> operands = {};

	CallArgumentError err = CallArgumentError_None;

	bool named_fields = false;
	{
		if (ce->ellipsis.pos.line != 0) {
			error(ce->ellipsis, "Invalid use of '..' in a polymorphic type call");
		}

		// NOTE(bill, 2019-10-26): Allow a cycle in the parameters but not in the fields themselves
		auto prev_type_path = c->type_path;
		bool prev_allow_in_progress = c->allow_in_progress_type_operand;

		c->type_path = new_checker_type_path();
		c->allow_in_progress_type_operand = true;
		defer ({
			destroy_checker_type_path(c->type_path);
			c->type_path = prev_type_path;
			c->allow_in_progress_type_operand = prev_allow_in_progress;
		});

		if (is_call_expr_field_value(ce)) {
			named_fields = true;
			operands = array_make<Operand>(temporary_allocator(), ce->args.count);
			for_array(i, ce->args) {
				Ast *arg = ce->args[i];
				ast_node(fv, FieldValue, arg);

				if (fv->value == nullptr) {
					error(fv->eq, "Expected a value");
					err = CallArgumentError_InvalidFieldValue;
					continue;
				}
				if (fv->field->kind == Ast_Ident) {
					String name = fv->field->Ident.token.string;
					isize index = lookup_polymorphic_record_parameter(original_type, name);
					if (index >= 0) {
						TypeTuple *params = get_record_polymorphic_params(original_type);
						Entity *e = params->variables[index];
						if (e->kind == Entity_Constant) {
							check_expr_with_type_hint(c, &operands[i], fv->value, e->type);
							continue;
						}
					}

				}
				check_expr_or_type(c, &operands[i], fv->value);
			}

		} else {
			operands = array_make<Operand>(temporary_allocator(), 0, 2*ce->args.count);

			Entity **lhs = nullptr;
			isize lhs_count = -1;

			TypeTuple *params = get_record_polymorphic_params(original_type);
			if (params != nullptr) {
				lhs = params->variables.data;
				lhs_count = params->variables.count;
			}

			check_unpack_arguments(c, lhs, lhs_count, &operands, ce->args, UnpackFlag_None);
		}

	}

	if (err != 0) {
		operand->mode = Addressing_Invalid;
		return err;
	}

	TypeTuple *tuple = get_record_polymorphic_params(original_type);
	isize param_count = tuple->variables.count;
	isize minimum_param_count = param_count;
	for (; minimum_param_count > 0; minimum_param_count--) {
		Entity *e = tuple->variables[minimum_param_count-1];
		if (e->kind != Entity_Constant) {
			break;
		}
		if (e->Constant.param_value.kind == ParameterValue_Invalid) {
			break;
		}
	}


	Array<Operand> ordered_operands = operands;
	if (!named_fields) {
		ordered_operands = array_make<Operand>(permanent_allocator(), operands.count);
		array_copy(&ordered_operands, operands, 0);
	} else {
		TEMPORARY_ALLOCATOR_GUARD();

		bool *visited = temporary_alloc_array<bool>(param_count);

		// LEAK(bill)
		ordered_operands = array_make<Operand>(permanent_allocator(), param_count);

		for_array(i, ce->args) {
			Ast *arg = ce->args[i];
			ast_node(fv, FieldValue, arg);
			if (fv->field->kind != Ast_Ident) {
				if (show_error) {
					gbString expr_str = expr_to_string(fv->field);
					error(arg, "Invalid parameter name '%s' in polymorphic type call", expr_str);
					gb_string_free(expr_str);
				}
				err = CallArgumentError_InvalidFieldValue;
				continue;
			}
			String name = fv->field->Ident.token.string;
			isize index = lookup_polymorphic_record_parameter(original_type, name);
			if (index < 0) {
				if (show_error) {
					error(arg, "No parameter named '%.*s' for this polymorphic type", LIT(name));
				}
				err = CallArgumentError_ParameterNotFound;
				continue;
			}
			if (visited[index]) {
				if (show_error) {
					error(arg, "Duplicate parameter '%.*s' in polymorphic type", LIT(name));
				}
				err = CallArgumentError_DuplicateParameter;
				continue;
			}

			visited[index] = true;
			ordered_operands[index] = operands[i];
		}

		for (isize i = 0; i < param_count; i++) {
			if (visited[i]) {
				continue;
			}
			Entity *e = tuple->variables[i];
			if (is_blank_ident(e->token)) {
				continue;
			}

			if (show_error) {
				if (e->kind == Entity_TypeName) {
					error(call, "Type parameter '%.*s' is missing in polymorphic type call",
					      LIT(e->token.string));
				} else {
					gbString str = type_to_string(e->type);
					error(call, "Parameter '%.*s' of type '%s' is missing in polymorphic type call",
					      LIT(e->token.string), str);
					gb_string_free(str);
				}
			}
			err = CallArgumentError_ParameterMissing;
		}
	}

	if (err != 0) {
		operand->mode = Addressing_Invalid;
		return err;
	}

	while (ordered_operands.count > 0) {
		if (ordered_operands[ordered_operands.count-1].expr != nullptr) {
			break;
		}
		array_pop(&ordered_operands);
	}

	if (minimum_param_count != param_count) {
		if (param_count < ordered_operands.count) {
			error(call, "Too many polymorphic type arguments, expected a maximum of %td, got %td", param_count, ordered_operands.count);
			err = CallArgumentError_TooManyArguments;
		} else if (minimum_param_count > ordered_operands.count) {
			error(call, "Too few polymorphic type arguments, expected a minimum of %td, got %td", minimum_param_count, ordered_operands.count);
			err = CallArgumentError_TooFewArguments;
		}
	} else {
		if (param_count < ordered_operands.count) {
			error(call, "Too many polymorphic type arguments, expected %td, got %td", param_count, ordered_operands.count);
			err = CallArgumentError_TooManyArguments;
		} else if (param_count > ordered_operands.count) {
			error(call, "Too few polymorphic type arguments, expected %td, got %td", param_count, ordered_operands.count);
			err = CallArgumentError_TooFewArguments;
		}
	}

	if (err != 0) {
		return err;
	}

	if (minimum_param_count != param_count) {
		array_resize(&ordered_operands, param_count);

		isize missing_count = 0;
		// NOTE(bill): Replace missing operands with the default values (if possible)
		for_array(i, ordered_operands) {
			Operand *o = &ordered_operands[i];
			if (o->expr == nullptr) {
				Entity *e = tuple->variables[i];
				if (e->kind == Entity_Constant) {
					missing_count += 1;
					o->mode = Addressing_Constant;
					o->type = default_type(e->type);
					o->expr = unparen_expr(e->Constant.param_value.original_ast_expr);
					if (e->Constant.param_value.kind == ParameterValue_Constant) {
						o->value = e->Constant.param_value.value;
					}
				} else if (e->kind == Entity_TypeName) {
					missing_count += 1;
					o->mode = Addressing_Type;
					o->type = e->type;
					o->expr = e->identifier;
				}
			}
		}
	}

	isize oo_count = gb_min(param_count, ordered_operands.count);
	i64 score = 0;
	for (isize i = 0; i < oo_count; i++) {
		Entity *e = tuple->variables[i];
		Operand *o = &ordered_operands[i];
		if (o->mode == Addressing_Invalid) {
			continue;
		}
		if (e->kind == Entity_TypeName) {
			if (o->mode != Addressing_Type) {
				if (show_error) {
					gbString expr = expr_to_string(o->expr);
					error(o->expr, "Expected a type for the argument '%.*s', got %s", LIT(e->token.string), expr);
					gb_string_free(expr);
				}
				err = CallArgumentError_WrongTypes;
			}
			if (are_types_identical(e->type, o->type)) {
				score += assign_score_function(1);
			} else {
				score += assign_score_function(MAXIMUM_TYPE_DISTANCE);
			}
		} else {
			i64 s = 0;
			if (o->type->kind == Type_Generic) {
				// Polymorphic name!
				score += assign_score_function(1);
				continue;
			} else if (!check_is_assignable_to_with_score(c, o, e->type, &s)) {
				if (show_error) {
					check_assignment(c, o, e->type, str_lit("polymorphic type argument"));
				}
				err = CallArgumentError_WrongTypes;
			}
			o->type = e->type;
			if (o->mode != Addressing_Constant) {
				bool valid = false;
				if (is_type_proc(o->type)) {
					Entity *proc_entity = entity_from_expr(o->expr);
					valid = proc_entity != nullptr;
				}
				if (!valid) {
					if (show_error) {
						error(o->expr, "Expected a constant value for this polymorphic type argument");
					}
					err = CallArgumentError_NoneConstantParameter;
				}
			}
			score += s;
		}

		// NOTE(bill): Add type info the parameters
		// TODO(bill, 2022-01-23): why was this line added in the first place? I'm commenting it out for the time being
		// add_type_info_type(c, o->type);
	}

	if (show_error && err) {
		return err;
	}

	operand->mode = Addressing_Type;
	operand->type = instantiate_polymorphic_record(c, original_type, ordered_operands, call);
	return err;
}



// returns true on success
gb_internal bool check_call_parameter_mixture(Slice<Ast *> const &args, char const *context, bool allow_mixed=false) {
	bool success = true;
	if (args.count > 0) {
		if (allow_mixed) {
			bool was_named = false;
			for (Ast *arg : args) {
				if (was_named && arg->kind != Ast_FieldValue) {
					error(arg, "Non-named parameter is not allowed to follow named parameter i.e. 'field = value' in a %s", context);
					success = false;
					break;
				}
				was_named = was_named || arg->kind == Ast_FieldValue;
			}
		} else {
			bool first_is_field_value = (args[0]->kind == Ast_FieldValue);
			for (Ast *arg : args) {
				bool mix = false;
				if (first_is_field_value) {
					mix = arg->kind != Ast_FieldValue;
				} else {
					mix = arg->kind == Ast_FieldValue;
				}
				if (mix) {
					error(arg, "Mixture of 'field = value' and value elements in a %s is not allowed", context);
					success = false;
				}
			}
		}

	}
	return success;
}

#define CHECK_CALL_PARAMETER_MIXTURE_OR_RETURN(context_, ...) if (!check_call_parameter_mixture(args, context_, ##__VA_ARGS__)) { \
	operand->mode = Addressing_Invalid; \
	operand->expr = call; \
	return Expr_Stmt; \
}

gb_internal ExprKind check_call_expr_as_type_cast(CheckerContext *c, Operand *operand, Ast *call, Slice<Ast *> const &args, Type *type_hint) {
	GB_ASSERT(operand->mode == Addressing_Type);
	Type *t = operand->type;
	if (is_type_polymorphic_record(t)) {
		CHECK_CALL_PARAMETER_MIXTURE_OR_RETURN("polymorphic type construction");

		if (!is_type_named(t)) {
			gbString s = expr_to_string(operand->expr);
			error(call, "Illegal use of an unnamed polymorphic record, %s", s);
			gb_string_free(s);
			operand->mode = Addressing_Invalid;
			operand->type = t_invalid;;
			return Expr_Expr;
		}
		auto err = check_polymorphic_record_type(c, operand, call);
		if (err == 0) {
			Ast *ident = operand->expr;
			while (ident->kind == Ast_SelectorExpr) {
				Ast *s = ident->SelectorExpr.selector;
				ident = s;
			}
			Type *ot = operand->type;
			GB_ASSERT(ot->kind == Type_Named);
			Entity *e = ot->Named.type_name;
			add_entity_use(c, ident, e);
			add_type_and_value(c, call, Addressing_Type, ot, empty_exact_value);
			operand->expr = call;
		} else {
			operand->mode = Addressing_Invalid;
			operand->type = t_invalid;
		}
	} else {
		CHECK_CALL_PARAMETER_MIXTURE_OR_RETURN("type conversion");

		operand->mode = Addressing_Invalid;
		isize arg_count = args.count;
		switch (arg_count) {
		case 0:
			{
				gbString str = type_to_string(t);
				error(call, "Missing argument in conversion to '%s'", str);
				gb_string_free(str);
			} break;
		default:
			{
				gbString str = type_to_string(t);
				if (t->kind == Type_Basic) {
					ERROR_BLOCK();
					switch (t->Basic.kind) {
					case Basic_complex32:
					case Basic_complex64:
					case Basic_complex128:
						error(call, "Too many arguments in conversion to '%s'", str);
						error_line("\tSuggestion: %s(1+2i) or construct with 'complex'\n", str);
						break;
					case Basic_quaternion64:
					case Basic_quaternion128:
					case Basic_quaternion256:
						error(call, "Too many arguments in conversion to '%s'", str);
						error_line("\tSuggestion: %s(1+2i+3j+4k) or construct with 'quaternion'\n", str);
						break;
					default:
						error(call, "Too many arguments in conversion to '%s'", str);
					}
				} else {
					error(call, "Too many arguments in conversion to '%s'", str);
				}
				gb_string_free(str);
			} break;
		case 1: {
			Ast *arg = args[0];
			if (arg->kind == Ast_FieldValue) {
				error(call, "'field = value' cannot be used in a type conversion");
				arg = arg->FieldValue.value;
				// NOTE(bill): Carry on the cast regardless
			}
			check_expr_with_type_hint(c, operand, arg, t);
			if (operand->mode != Addressing_Invalid) {
				// NOTE: with a polymorphic type, `no_polymorphic_errors` stops the cast from
				// determining that type from the value being converted, see #713
				bool prev_no_polymorphic_errors = c->no_polymorphic_errors;
				c->no_polymorphic_errors = prev_no_polymorphic_errors || is_type_polymorphic(t);
				check_cast(c, operand, t);
				c->no_polymorphic_errors = prev_no_polymorphic_errors;
			}
			operand->type = t;
			operand->expr = call;


			if (operand->mode != Addressing_Invalid) {
				update_untyped_expr_type(c, arg, t, false);
				check_representable_as_constant(c, operand->value, t, &operand->value);
			}
			break;
		}
		}
	}
	return Expr_Expr;
}


void add_objc_proc_type(CheckerContext *c, Ast *call, Type *return_type, Slice<Type *> param_types);

gb_internal void check_objc_call_expr(CheckerContext *c, Operand *operand, Ast *call, Entity *proc_entity, Type *proc_type) {
	auto &proc = proc_type->Proc;
	Slice<Entity *> params = proc.params ? proc.params->Tuple.variables : Slice<Entity *>{};

	Type *self_type = nullptr;
	isize params_start = 1;

	ast_node(ce, CallExpr, call);

	Type *return_type = proc.result_count == 0 ? nullptr : proc.results->Tuple.variables[0]->type;
	bool is_return_instancetype = return_type != nullptr && return_type == t_objc_instancetype;

	if (proc_entity->Procedure.is_objc_class_method) {
		if (is_return_instancetype) {
			Ast *proc_expr = unparen_expr(ce->proc);
			if (proc_expr->kind == Ast_SelectorExpr && proc_expr->SelectorExpr.expr->tav.mode == Addressing_Type) {
				// NOTE(bill): `Type.method()`
				Type *type = proc_expr->SelectorExpr.expr->tav.type;
				GB_ASSERT(type->kind == Type_Named);
				return_type = alloc_type_pointer(type);
			} else {
				// `Type_method()` or `pkg.Type_method()`
				return_type = alloc_type_pointer(proc_entity->Procedure.objc_class->type);
			}
		}

		self_type    = t_objc_Class;
		params_start = 0;
	} else {
		if (ce->args.count == 0) {
			// Argument checking already reports the missing receiver.
			return;
		}
		GB_ASSERT(is_type_objc_ptr_to_object(params[0]->type));

		if (ce->args[0]->kind == Ast_CallExpr && ce->args[0]->CallExpr.objc_super_target) {
			self_type = t_objc_super_ptr;
		} else {
			self_type = ce->args[0]->tav.type;
		}

		if (is_return_instancetype) {
			// NOTE(harold): These should have already been checked, right?
			GB_ASSERT(ce->args[0]->tav.type && ce->args[0]->tav.type->kind == Type_Pointer && ce->args[0]->tav.type->Pointer.elem->kind == Type_Named);

			return_type = ce->args[0]->tav.type;
		}
	}

	auto param_types = slice_make<Type *>(permanent_allocator(), proc.param_count + 2 - params_start);
	param_types[0] = self_type;
	param_types[1] = t_objc_SEL;

	for (isize i = params_start; i < params.count; i++) {
		param_types[i+2-params_start] = params[i]->type;
	}

	if (is_return_instancetype) {
		operand->type = return_type;
	}

	add_objc_proc_type(c, call, return_type, param_types);
}

gb_internal ExprKind check_call_expr(CheckerContext *c, Operand *operand, Ast *call, Ast *proc, Slice<Ast *> const &args, ProcInlining inlining, ProcTailing tailing, Type *type_hint) {
	// NOTE(bill): only the direct arguments of a polymorphic record call may name a type still being checked
	bool prev_allow_in_progress = c->allow_in_progress_type_operand;
	c->allow_in_progress_type_operand = false;
	defer (c->allow_in_progress_type_operand = prev_allow_in_progress);

	Ast *prev_call_proc_hint = c->call_proc_hint;
	c->call_proc_hint = unparen_expr(proc != nullptr ? proc : operand->expr);
	defer (c->call_proc_hint = prev_call_proc_hint);

	if (proc != nullptr &&
	    proc->kind == Ast_BasicDirective) {
		ast_node(bd, BasicDirective, proc);
		String name = bd->name.string;
		if (
		    name == "location" ||
		    name == "exists" ||
		    name == "assert" ||
		    name == "panic" ||
		    name == "defined" ||
		    name == "config" ||
		    name == "load" ||
		    name == "load_directory" ||
		    name == "load_hash" ||
		    name == "hash" ||
		    name == "caller_expression"
		) {
			operand->mode = Addressing_Builtin;
			operand->builtin_id = BuiltinProc_DIRECTIVE;
			operand->expr = proc;
			operand->type = t_invalid;
			add_type_and_value(c, proc, operand->mode, operand->type, operand->value);
		} else {
			error(proc, "Unknown directive: #%.*s", LIT(name));
			operand->expr = proc;
			operand->type = t_invalid;
			operand->mode = Addressing_Invalid;
			return Expr_Expr;
		}
		if (inlining != ProcInlining_none) {
			error(call, "Inlining directives are not allowed on built-in procedures");
		}
		if (tailing != ProcTailing_none) {
			error(call, "Tailing directives are not allowed on built-in procedures");
		}
	} else {
		if (proc != nullptr) {
			Ast *unnested_proc = unparen_expr(proc);
			if (unnested_proc->kind == Ast_AsmTemplate) {
				// NOTE(bill): asm templates can only be used within as a declaration OR within a procedure call directly
				ast_node(at, AsmTemplate, unnested_proc);
				Token token = at->token;
				poly_dep_capture_unreplayable(c);
				DeclInfo *d = make_decl_info(c->scope, c->decl);
				Entity *e = alloc_entity_asm_template(d->scope, token, nullptr, unnested_proc);
				d->init_expr = unnested_proc;
				e->decl_info = d;
				e->file = c->file;
				at->anonymous_entity = e;

				check_asm_template_from_entity(c, e, d);

				operand->mode  = Addressing_Value;
				operand->type  = e->type;
				operand->value = {};
				operand->expr  = proc;
				add_type_and_value(c, proc, operand->mode, operand->type, operand->value);
			} else {
				// the callee is the one position where an asm template is allowed to produce a value
				Ast *prev_hint = c->asm_template_hint;
				c->asm_template_hint = unnested_proc;
				check_expr_or_type(c, operand, proc);
				c->asm_template_hint = prev_hint;
			}
		} else {
			GB_ASSERT(operand->expr != nullptr);
		}
	}

	if (operand->mode == Addressing_Invalid) {
		CHECK_CALL_PARAMETER_MIXTURE_OR_RETURN("procedure call");
		for (Ast *arg : args) {
			if (arg->kind == Ast_FieldValue) {
				arg = arg->FieldValue.value;
			}
			check_expr_base(c, operand, arg, nullptr);
		}
		operand->mode = Addressing_Invalid;
		operand->expr = call;
		return Expr_Stmt;
	}

	if (operand->mode == Addressing_Type) {
		return check_call_expr_as_type_cast(c, operand, call, args, type_hint);
	}

	if (operand->mode == Addressing_Builtin) {
		CHECK_CALL_PARAMETER_MIXTURE_OR_RETURN("builtin call");

		i32 id = operand->builtin_id;
		Entity *e = entity_of_node(operand->expr);
		if (e != nullptr && e->token.string == "expand_to_tuple") {
			error(operand->expr, "'expand_to_tuple' has been replaced with 'expand_values'");
		}
		if (!check_builtin_procedure(c, operand, call, id, type_hint)) {
			operand->mode = Addressing_Invalid;
			operand->type = t_invalid;
		} else if (analysis_in_use(AnalysisFlag_Atomic)) {
			bool is_atomic   = BuiltinProc_atomic_thread_fence <= id && id <= BuiltinProc_atomic_compare_exchange_weak_explicit;
			bool is_volatile = id == BuiltinProc_volatile_store || id == BuiltinProc_volatile_load;
			if (is_atomic || is_volatile) {
				per_thread_array_add(&c->info->checked_atomics_queue, CheckedAtomic{call, c->curr_proc_decl, id});
			}
		}
		operand->expr = call;
		return builtin_procs[id].kind;
	}

	CHECK_CALL_PARAMETER_MIXTURE_OR_RETURN(operand->mode == Addressing_ProcGroup ? "procedure group call": "procedure call", true);

	Entity *initial_entity = entity_of_node(operand->expr);

	if (initial_entity != nullptr && initial_entity->kind == Entity_Procedure) {
		if (initial_entity->Procedure.deferred_procedure.entity != nullptr) {
			call->viral_state_flags |= ViralStateFlag_ContainsDeferredProcedure;
			if (c->decl && c->decl->proc) {
				poly_dep_capture_unreplayable(c);
				c->decl->proc->defer_used += 1;
			}
		}
		add_entity_use(c, operand->expr, initial_entity);

		if (initial_entity->Procedure.entry_point_only) {
			if (c->curr_proc_decl && c->curr_proc_decl->entity == c->info->entry_point) {
				// Okay
			} else {
				error(operand->expr, "Procedures with the attribute '@(entry_point_only)' can only be called directly from the user-level entry point procedure");
			}
		}
	}

	if (operand->mode != Addressing_ProcGroup) {
		Type *proc_type = base_type(operand->type);
		bool valid_type = (proc_type != nullptr) && is_type_proc(proc_type);
		bool valid_mode = is_operand_value(*operand);
		if (!valid_type || !valid_mode) {
			Ast *e = operand->expr;
			gbString str = expr_to_string(e);
			gbString type_str = type_to_string(operand->type);
			error(e, "Cannot call a non-procedure: '%s' of type '%s'", str, type_str);
			gb_string_free(type_str);
			gb_string_free(str);

			operand->mode = Addressing_Invalid;
			operand->expr = call;

			return Expr_Stmt;
		}
	}

	CallArgumentData data = check_call_arguments(c, operand, call);
	Type *result_type = data.result_type;
	gb_zero_item(operand);
	operand->expr = call;

	// NOTE: which procedure of a group is called is only known once its arguments are checked
	Entity *callee = entity_of_node(call->CallExpr.proc);
	if (callee != nullptr && callee->kind == Entity_Procedure) {
		if ((call->viral_state_flags & ViralStateFlag_ContainsDeferredProcedure) == 0 &&
		    callee->Procedure.deferred_procedure.entity != nullptr) {
			call->viral_state_flags |= ViralStateFlag_ContainsDeferredProcedure;
			if (c->decl && c->decl->proc) {
				poly_dep_capture_unreplayable(c);
				c->decl->proc->defer_used += 1;
			}
		}
		if (c->curr_proc_decl != nullptr && analysis_in_use(AnalysisFlag_Escape)) {
			per_thread_array_add(&c->info->checked_calls_queue, CheckedCall{c->curr_proc_decl, callee});

			// NOTE(bill): The deferred procedure is called at the end of the scope, see `escape_defer_call`.
			Entity *deferred = callee->Procedure.deferred_procedure.entity;
			if (deferred != nullptr) {
				per_thread_array_add(&c->info->checked_calls_queue, CheckedCall{c->curr_proc_decl, deferred});
			}
		}
		if (callee->Procedure.futex != ProcedureFutex_None && call->CallExpr.args.count > 0 && analysis_in_use(AnalysisFlag_Atomic)) {
			per_thread_array_add(&c->info->checked_atomics_queue, CheckedAtomic{call, c->curr_proc_decl, BuiltinProc_Invalid, callee->Procedure.futex});
		}
	}

	if (result_type == t_invalid) {
		operand->mode = Addressing_Invalid;
		operand->type = t_invalid;
		return Expr_Stmt;
	}

	Type *pt = base_type(operand->type);
	if (pt == nullptr) {
		pt = t_invalid;
	}
	if (pt == t_invalid) {
		if (operand->expr != nullptr && operand->expr->kind == Ast_CallExpr) {
			pt = type_of_expr(operand->expr->CallExpr.proc);
		}
		if (pt == t_invalid && data.gen_entity) {
			pt = data.gen_entity->type;
		}
	}
	pt = base_type(pt);

	if (pt->kind == Type_Proc && pt->Proc.calling_convention == ProcCC_Odin && !c->in_procedure_of) {
		if ((c->scope->flags & ScopeFlag_ContextDefined) == 0) {
			ERROR_BLOCK();
			if (c->scope->flags & ScopeFlag_File) {
				error(call, "Procedures requiring a 'context' cannot be called at the global scope");
			} else {
				error(call, "'context' has not been defined within this scope, but is required for this procedure call");
				error_line("\tSuggestion: 'context = runtime.default_context()'");
			}
		}
	}

	if (result_type == nullptr) {
		operand->mode = Addressing_NoValue;
	} else {
		GB_ASSERT(is_type_tuple(result_type));
		isize count = result_type->Tuple.variables.count;
		switch (count) {
		case 0:
			operand->mode = Addressing_NoValue;
			break;
		case 1:
			operand->mode = Addressing_Value;
			operand->type = result_type->Tuple.variables[0]->type;
			break;
		default:
			operand->mode = Addressing_Value;
			operand->type = result_type;
			break;
		}
	}

	bool is_call_inlined = false;
	bool is_call_tailed = true;

	switch (inlining) {
	case ProcInlining_inline:
		is_call_inlined = true;
		if (proc != nullptr) {
			Entity *e = entity_from_expr(proc);
			if (e != nullptr && e->kind == Entity_Procedure) {
				DeclInfo *decl = e->decl_info;
				if (decl->proc_lit) {
					ast_node(pl, ProcLit, decl->proc_lit);
					if (pl->inlining == ProcInlining_no_inline) {
						error(call, "'#force_inline' cannot be applied to a procedure that has been marked as '#force_no_inline'");
					}
				}
			}
		}
		break;
	case ProcInlining_no_inline:
		break;
	case ProcInlining_none:
		if (proc != nullptr) {
			Entity *e = entity_from_expr(proc);
			if (e != nullptr && e->kind == Entity_Procedure) {
				DeclInfo *decl = e->decl_info;
				if (decl->proc_lit) {
					ast_node(pl, ProcLit, decl->proc_lit);
					if (pl->inlining == ProcInlining_inline) {
						is_call_inlined = true;
					}
				}
			}
		}
	}

	switch (tailing) {
	case ProcTailing_none:
		break;
	case ProcTailing_must_tail:
		is_call_tailed = true;
		if (pt->kind == Type_Proc && !is_calling_convention_must_tail_allowed(pt->Proc.calling_convention)) {
			ERROR_BLOCK();
			error(call, "'#must_tail' cannot be applied to a call of a procedure with the \"%s\" calling convention",
			      proc_calling_convention_strings[pt->Proc.calling_convention]);
			error_line("\tSuggestion: Use the \"preserve/none\" calling convention\n");
		} else if (c->curr_proc_sig == nullptr || !are_types_identical(c->curr_proc_sig, pt)) {
			ERROR_BLOCK();
			gbString a = type_to_string(pt);
			gbString b = type_to_string(c->curr_proc_sig);
			error(call, "Use of '#must_tail' of a procedure must have the same type as the procedure it was called within");
			error_line("\tCall type: %s, parent type: %s", a, b);
			gb_string_free(b);
			gb_string_free(a);
		}
		if (is_arch_wasm() && !check_target_feature_is_enabled(str_lit("tail-call"), nullptr)) {
			error(call, "'#must_tail' on a WebAssembly target requires the 'tail-call' target feature, e.g. '-target-features:tail-call'");
		}
		break;
	}

	if (pt->kind == Type_Proc) {
		char const *kind = "procedure";
		if (pt->Proc.calling_convention == ProcCC_InlineAsm) {
			kind = "inline 'asm' template";
		}
		String invalid;
		if (pt->Proc.require_target_feature.len != 0) {
			if (!check_target_feature_is_valid_for_target_arch(pt->Proc.require_target_feature, &invalid)) {
				error(call, "Called %s requires target feature '%.*s' which is invalid for the build target", kind, LIT(invalid));
			} else if (!check_target_feature_is_enabled(pt->Proc.require_target_feature, &invalid)) {
				error(call, "Calling this %s requires target feature '%.*s' to be enabled", kind, LIT(invalid));
			}
		}

		if (pt->Proc.enable_target_feature.len != 0) {
			if (!check_target_feature_is_valid_for_target_arch(pt->Proc.enable_target_feature, &invalid)) {
				error(call, "Called %s enables target feature '%.*s' which is invalid for the build target", kind, LIT(invalid));
			}

			if (pt->Proc.calling_convention == ProcCC_InlineAsm) {
				// NOTE(bill): an asm template is always inlined, so its instructions are assembled with the features
				// of the procedure calling it, which must then have every feature the template enables
				String scope_enable  = {};
				String scope_require = {};
				if (c->curr_proc_sig != nullptr && c->curr_proc_sig->kind == Type_Proc) {
					scope_enable  = c->curr_proc_sig->Proc.enable_target_feature;
					scope_require = c->curr_proc_sig->Proc.require_target_feature;
				}
				String_Iterator it = {pt->Proc.enable_target_feature, 0};
				String feature = {};
				while (string_split_iterator_next(&it, ',', &feature)) {
					if (check_target_feature_is_enabled(feature, nullptr) ||
					    check_target_feature_is_superset_of(scope_enable,  feature, nullptr) ||
					    check_target_feature_is_superset_of(scope_require, feature, nullptr)) {
						continue;
					}
					ERROR_BLOCK();
					if (c->curr_proc_sig == nullptr) {
						error(call, "Called %s enables target feature '%.*s', which must be enabled globally to call it at file scope", kind, LIT(feature));
						error_line("\tSuggested Example: -target-features:\"%.*s\"\n", LIT(feature));
					} else {
						error(call, "Called %s enables target feature '%.*s', this requires the calling procedure to at least enable the same feature, as the template is inlined into it", kind, LIT(feature));
						error_line("\tSuggested Example: @(enable_target_feature=\"%.*s\")\n", LIT(feature));
					}
					break;
				}
			} else if (is_call_inlined) {
				// NOTE: Due to restrictions in LLVM you can not inline calls with a superset of features.
				if (c->curr_proc_decl == nullptr) {
					error(call, "Calling a '#force_inline' %s that enables target features is not allowed at file scope", kind);
				} else {
					Entity *e = c->curr_proc_decl->entity.load();
					GB_ASSERT(e);
					GB_ASSERT(e->type->kind == Type_Proc);
					String scope_features = e->type->Proc.enable_target_feature;
					if (!check_target_feature_is_superset_of(scope_features, pt->Proc.enable_target_feature, &invalid)) {
						ERROR_BLOCK();
						error(call, "Inlined %s enables target feature '%.*s', this requires the calling %s to at least enable the same feature", kind, LIT(invalid), kind);

						error_line("\tSuggested Example: @(enable_target_feature=\"%.*s\")\n", LIT(invalid));
					}
				}
			}
		}
	}

	operand->expr = call;

	{
		Type *type = nullptr;
		if (operand->expr != nullptr && operand->expr->kind == Ast_CallExpr) {
			type = type_of_expr(operand->expr->CallExpr.proc);
		}
		if (type == nullptr) {
			type = pt;
		}
		type = base_type(type);
		if (type->kind == Type_Proc && type->Proc.optional_ok && type->Proc.result_count > 0) {
			operand->mode = Addressing_OptionalOk;
			operand->type = type->Proc.results->Tuple.variables[0]->type;
			if (operand->expr != nullptr && operand->expr->kind == Ast_CallExpr) {
				operand->expr->CallExpr.optional_ok_one = true;
			}
		}
	}

	Entity *proc_entity = entity_from_expr(call->CallExpr.proc);
	bool is_objc_call = proc_entity && proc_entity->kind == Entity_Procedure && proc_entity->Procedure.is_objc_impl_or_import;
	if (is_objc_call) {
		check_objc_call_expr(c, operand, call, proc_entity, pt);
	}

	return Expr_Expr;
}


gb_internal void check_expr_with_type_hint(CheckerContext *c, Operand *o, Ast *e, Type *t) {
	check_expr_base(c, o, e, t);
	check_not_tuple(c, o);
	char const *err_str = nullptr;
	switch (o->mode) {
	case Addressing_NoValue:
		err_str = "used as a value";
		break;
	case Addressing_Type:
		if (t == nullptr || !is_type_typeid(t)) {
			err_str = "is not an expression but a type, in this context it is ambiguous";
		}
		break;
	case Addressing_Builtin:
		err_str = "must be called";
		break;
	}
	if (err_str != nullptr) {
		gbString str = expr_to_string(e);
		error(e, "'%s' %s", str, err_str);
		gb_string_free(str);
		o->mode = Addressing_Invalid;
	}
}

gb_internal bool check_set_index_data(Operand *o, Type *t, bool indirection, i64 *max_count) {
	switch (t->kind) {
	case Type_Basic:
		if (t->Basic.kind == Basic_string) {
			if (o->mode == Addressing_Constant) {
				GB_ASSERT(o->value.kind == ExactValue_String);
				*max_count = o->value.value_string.len;
			}
			if (o->mode != Addressing_Constant) {
				o->mode = Addressing_Value;
			}
			o->type = t_u8;
			return true;
		} else if (t->Basic.kind == Basic_string16) {
			if (o->mode == Addressing_Constant) {
				GB_ASSERT(o->value.kind == ExactValue_String16);
				*max_count = o->value.value_string16.len;
			}
			if (o->mode != Addressing_Constant) {
				o->mode = Addressing_Value;
			}
			o->type = t_u16;
			return true;
		} else if (t->Basic.kind == Basic_UntypedString) {
			if (o->mode == Addressing_Constant) {
				*max_count = o->value.value_string.len;
				o->type = t_u8;
				return true;
			}
			return false;
		}
		break;

	case Type_MultiPointer:
		o->type = t->MultiPointer.elem;
		if (o->mode != Addressing_Constant) {
			o->mode = Addressing_Variable;
		}
		return true;

	case Type_Array:
		*max_count = t->Array.count;
		if (indirection) {
			o->mode = Addressing_Variable;
		} else if (o->mode != Addressing_Variable &&
		           o->mode != Addressing_SoaVariable &&
		           o->mode != Addressing_Constant) {
			// NOTE: an #soa element of array type keeps SoaVariable, so soa[i][j] stays an
			// lvalue. Its components are one per lane rather than contiguous, but a single
			// component still has a real address, the same one soa[i].y denotes.
			o->mode = Addressing_Value;
		}
		o->type = t->Array.elem;
		return true;

	case Type_EnumeratedArray:
		*max_count = t->EnumeratedArray.count;
		if (indirection) {
			o->mode = Addressing_Variable;
		} else if (o->mode != Addressing_Variable &&
		           o->mode != Addressing_Constant) {
			o->mode = Addressing_Value;
		}
		o->type = t->EnumeratedArray.elem;
		return true;

	case Type_Matrix:
		if (indirection) {
			o->mode = Addressing_Variable;
		} else if (o->mode != Addressing_Variable) {
			o->mode = Addressing_Value;
		}
		if (t->Matrix.is_row_major) {
			*max_count = t->Matrix.row_count;
			o->type = alloc_type_array(t->Matrix.elem, t->Matrix.column_count);
		} else {
			*max_count = t->Matrix.column_count;
			o->type = alloc_type_array(t->Matrix.elem, t->Matrix.row_count);
		}
		return true;

	case Type_Slice:
		o->type = t->Slice.elem;
		if (o->mode == Addressing_Constant) {
			if (o->value.kind == ExactValue_String) {
				// NOTE: a slice from '#load' holds its bytes as a string
				i64 elem_size = type_size_of(t->Slice.elem);
				if (elem_size > 0) {
					*max_count = o->value.value_string.len / elem_size;
				}
			}
		} else {
			o->mode = Addressing_Variable;
		}
		return true;

	case Type_DynamicArray:
		o->type = t->DynamicArray.elem;
		if (o->mode != Addressing_Constant) {
			o->mode = Addressing_Variable;
		}
		return true;

	case Type_FixedCapacityDynamicArray:
		o->type = t->FixedCapacityDynamicArray.elem;
		if (indirection) {
			o->mode = Addressing_Variable;
		} else if (o->mode != Addressing_Variable &&
		           o->mode != Addressing_Constant) {
			o->mode = Addressing_Value;
		}
		return true;

	case Type_Struct:
		if (t->Struct.soa_kind != StructSoa_None) {
			switch (t->Struct.soa_kind) {
			case StructSoa_Fixed:
				*max_count = t->Struct.soa_count;
				break;
			case StructSoa_Slice:
			case StructSoa_Dynamic:
				indirection = o->mode != Addressing_Constant;
				break;
			case StructSoa_FixedCapacityDynamic:
				break;
			}
			o->type = t->Struct.soa_elem;
			if (o->mode == Addressing_SoaVariable || o->mode == Addressing_Variable || indirection) {
				o->mode = Addressing_SoaVariable;
			} else {
				o->mode = Addressing_Value;
			}
			return true;
		}
		return false;
	}

	return false;
}

gb_internal bool ternary_compare_types(Type *x, Type *y) {
	if (is_type_untyped_uninit(x)) {
		return true;
	} else if (is_type_untyped_nil(x) && type_has_nil(y)) {
		return true;
	} else if (is_type_untyped_uninit(y)) {
		return true;
	} else if (is_type_untyped_nil(y) && type_has_nil(x)) {
		return true;
	}
	return are_types_identical(x, y);
}


gb_internal bool check_range(CheckerContext *c, Ast *node, bool is_for_loop, Operand *x, Operand *y, ExactValue *inline_for_depth_, Type *type_hint=nullptr) {
	if (!is_ast_range(node)) {
		return false;
	}

	ast_node(ie, BinaryExpr, node);

	Operand *a = x;
	Operand *b = y;
	Ast *a_expr = ie->left;
	Ast *b_expr = ie->right;
	if (type_hint == nullptr &&
	    arg_is_deferrable_untyped_expr(ie->left) &&
	    !arg_is_deferrable_untyped_expr(ie->right)) {
		a = y;
		b = x;
		a_expr = ie->right;
		b_expr = ie->left;
	}

	check_expr_with_type_hint(c, a, a_expr, type_hint);
	if (a->mode == Addressing_Invalid) {
		return false;
	}

	Type *b_hint = type_hint;
	if (b_hint == nullptr && arg_is_deferrable_untyped_expr(b_expr)) {
		b_hint = a->type;
	}

	check_expr_with_type_hint(c, b, b_expr, b_hint);
	if (b->mode == Addressing_Invalid) {
		return false;
	}

	convert_to_typed(c, x, y->type);
	if (x->mode == Addressing_Invalid) {
		return false;
	}
	convert_to_typed(c, y, x->type);
	if (y->mode == Addressing_Invalid) {
		return false;
	}

	convert_to_typed(c, x, default_type(y->type));
	if (x->mode == Addressing_Invalid) {
		return false;
	}
	convert_to_typed(c, y, default_type(x->type));
	if (y->mode == Addressing_Invalid) {
		return false;
	}

	if (!are_types_identical(x->type, y->type)) {
		if (x->type != t_invalid &&
		    y->type != t_invalid) {
			gbString xt = type_to_string(x->type);
			gbString yt = type_to_string(y->type);
			gbString expr_str = expr_to_string(x->expr);
			error(ie->op, "Mismatched types in interval expression '%s' : '%s' vs '%s'", expr_str, xt, yt);
			gb_string_free(expr_str);
			gb_string_free(yt);
			gb_string_free(xt);
		}
		return false;
	}

	Type *type = x->type;

	if (is_for_loop) {
		if (!is_type_integer(type) && !is_type_float(type) && !is_type_enum(type)) {
			error(ie->op, "Only numerical types are allowed within interval expressions");
			return false;
		}
	} else {
		if (!is_type_integer(type) && !is_type_float(type) && !is_type_pointer(type) && !is_type_enum(type)) {
			error(ie->op, "Only numerical and pointer types are allowed within interval expressions");
			return false;
		}
	}

	if (x->mode == Addressing_Constant &&
	    y->mode == Addressing_Constant) {
		ExactValue a = x->value;
		ExactValue b = y->value;

		GB_ASSERT(are_types_identical(x->type, y->type));

		TokenKind op = Token_Lt;
		switch (ie->op.kind) {
		case Token_Ellipsis:  op = Token_LtEq; break; // ..
		case Token_RangeFull: op = Token_LtEq; break; // ..=
		case Token_RangeHalf: op = Token_Lt;   break; // ..<
		default: error(ie->op, "Invalid range operator"); break;
		}
		bool ok = compare_exact_values(op, a, b);
		if (!ok) {
			// TODO(bill): Better error message
			error(ie->op, "Invalid interval range");
			return false;
		}

		if (inline_for_depth_) *inline_for_depth_ = exact_value_interval_count(ie->op.kind, a, b);
	} else if (inline_for_depth_ != nullptr) {
		error(ie->op, "Interval expressions must be constant");
		return false;
	}

	add_type_and_value(c, ie->left,  x->mode, x->type, x->value);
	add_type_and_value(c, ie->right, y->mode, y->type, y->value);

	return true;
}

gb_internal bool check_is_operand_compound_lit_constant(CheckerContext *c, Operand *o, Type *field_type) {
	if (is_operand_nil(*o)) {
		return true;
	}
	if (is_type_any(field_type)) {
		return false;
	}
	if (field_type != nullptr && is_type_typeid(field_type)) {
		if (o->mode == Addressing_Type) {
			add_type_info_type(c, o->type);
			return true;
		}
	}
	if (field_type != nullptr && o->type != nullptr && !are_types_identical(o->type, field_type) &&
	    check_is_assignable_to_using_subtype(o->type, field_type) > 0) {
		return false;
	}

	Ast *expr = unparen_expr(o->expr);
	if (expr != nullptr) {
		Entity *e = strip_entity_wrapping(entity_from_expr(expr));
		if (e != nullptr && e->kind == Entity_Procedure) {
			return true;
		}
		if (expr->kind == Ast_ProcLit) {
			ExactValue value = exact_value_procedure(expr);
			value.variant_type = o->value.variant_type;
			add_type_and_value(c, expr, Addressing_Constant, type_of_expr(expr), value);
			return true;
		}

		if (e != nullptr && e->kind == Entity_Variable && e->Variable.is_rodata) {
			// DeclInfo *d = e->decl_info;
			// TODO(bill): rodata inlining for non-indirect values
			// e.g. **NOT** []T{...}
		}
	}
	return o->mode == Addressing_Constant;
}


gb_internal bool attempt_implicit_selector_expr(CheckerContext *c, Operand *o, AstImplicitSelectorExpr *ise, Type *th) {
	if (is_type_enum(th)) {
		Type *enum_type = base_type(th);
		GB_ASSERT(enum_type->kind == Type_Enum);

		auto name = ise->selector->Ident.interned;

		Entity *e = scope_lookup_current(enum_type->Enum.scope, name);
		if (e == nullptr) {
			return false;
		}
		GB_ASSERT(are_types_identical(base_type(e->type), enum_type));
		GB_ASSERT(e->kind == Entity_Constant);
		o->value = e->Constant.value;
		o->mode = Addressing_Constant;
		o->type = e->type;
		return true;
	}
	if (is_type_union(th)) {
		TEMPORARY_ALLOCATOR_GUARD();

		Type *union_type = base_type(th);
		wait_for_record_signal(&union_type->Union.variants_wait_signal, &union_type->Union.checking_thread);
		auto operands = array_make<Operand>(temporary_allocator(), 0, union_type->Union.variants.count);

		for (Type *vt : union_type->Union.variants) {
			Operand x = {};
			if (attempt_implicit_selector_expr(c, &x, ise, vt)) {
				array_add(&operands, x);
			}
		}

		if (operands.count == 1) {
			*o = operands[0];
			return true;
		}
	}
	return false;
}

gb_internal ExprKind check_implicit_selector_expr(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ast_node(ise, ImplicitSelectorExpr, node);

	o->type = t_invalid;
	o->expr = node;
	o->mode = Addressing_Invalid;

	if (type_hint == nullptr) {
		gbString str = expr_to_string(node);
		error(node, "Cannot determine type for implicit selector expression '%s'", str);
		gb_string_free(str);
		return Expr_Expr;
	}
	Type *th = core_broadcastable_elem_type(type_hint);
	o->type = th;

	bool ok = attempt_implicit_selector_expr(c, o, ise, th);
	if (ok) {
		Type *bt = base_type(o->type);
		if (bt->kind == Type_Enum) {
			add_entity_use(c, ise->selector, scope_lookup_current(bt->Enum.scope, ise->selector->Ident.interned));
		}
	} else {
		String name = ise->selector->Ident.token.string;

		if (is_type_enum(th)) {
			ERROR_BLOCK();

			Type *bt = base_type(th);
			GB_ASSERT(bt->kind == Type_Enum);

			gbString typ = type_to_string(th);
			defer (gb_string_free(typ));
			error(node, "Undeclared name '%.*s' for type '%s'", LIT(name), typ);

			check_did_you_mean_type(name, bt->Enum.fields);
		} else if (is_type_bit_set(type_hint) && is_type_enum(type_hint->BitSet.elem)) {
			ERROR_BLOCK();

			gbString typ = type_to_string(type_hint);
			gbString str = expr_to_string(node);
			error(node, "Cannot convert enum value to '%s'", typ);
			error_line("\tSuggestion: Did you mean '{ %s }'?\n", str);
			gb_string_free(typ);
			gb_string_free(str);
		} else {
			gbString typ = type_to_string(type_hint);
			gbString str = expr_to_string(node);
			error(node, "Invalid type '%s' for implicit selector expression '%s'", typ, str);
			gb_string_free(str);
			gb_string_free(typ);
		}
	}

	o->expr = node;
	return Expr_Expr;
}


gb_internal void check_promote_optional_ok(CheckerContext *c, Operand *x, Type **val_type_, Type **ok_type_, bool change_operand) {
	switch (x->mode) {
	case Addressing_MapIndex:
	case Addressing_OptionalOk:
	case Addressing_OptionalOkPtr:
		if (val_type_) *val_type_ = x->type;
		break;
	default:
		if (ok_type_) *ok_type_ = x->type;
		return;
	}

	Ast *expr = unparen_expr(x->expr);

	if (expr->kind == Ast_CallExpr) {
		Type *pt = base_type(type_of_expr(expr->CallExpr.proc));
		if (is_type_proc(pt)) {
			Type *tuple = pt->Proc.results;

			if (pt->Proc.result_count >= 2) {
				if (ok_type_) *ok_type_ = tuple->Tuple.variables[1]->type;
			}
			if (change_operand) {
				expr->CallExpr.optional_ok_one = false;
				x->type = tuple;
				add_type_and_value(c, x->expr, x->mode, tuple, x->value);
			}
			return;
		}
	}

	Type *tuple = make_optional_ok_type(x->type);

	if (ok_type_) *ok_type_ = tuple->Tuple.variables[1]->type;

	if (change_operand) {
		add_type_and_value(c, x->expr, x->mode, tuple, x->value);
		x->type = tuple;
		GB_ASSERT(is_type_tuple(type_of_expr(x->expr)));
	}
}


gb_internal void check_matrix_index_expr(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ast_node(ie, MatrixIndexExpr, node);

	check_expr(c, o, ie->expr);
	node->viral_state_flags |= ie->expr->viral_state_flags;
	if (o->mode == Addressing_Invalid) {
		o->expr = node;
		return;
	}

	Type *t = base_type(type_deref(o->type));
	bool is_ptr = is_type_pointer(o->type);
	bool is_const = o->mode == Addressing_Constant;

	if (t->kind != Type_Matrix) {
		gbString str = expr_to_string(o->expr);
		gbString type_str = type_to_string(o->type);
		defer (gb_string_free(str));
		defer (gb_string_free(type_str));
		if (is_const) {
			error(o->expr, "Cannot use matrix indexing on constant '%s' of type '%s'", str, type_str);
		} else {
			error(o->expr, "Cannot use matrix indexing on '%s' of type '%s'", str, type_str);
		}
		o->mode = Addressing_Invalid;
		o->expr = node;
		return;
	}
	o->type = t->Matrix.elem;
	if (is_ptr) {
		o->mode = Addressing_Variable;
	} else if (o->mode != Addressing_Variable) {
		o->mode = Addressing_Value;
	}

	if (ie->row_index == nullptr) {
		gbString str = expr_to_string(o->expr);
		error(o->expr, "Missing row index for '%s'", str);
		gb_string_free(str);
		o->mode = Addressing_Invalid;
		o->expr = node;
		return;
	}
	if (ie->column_index == nullptr) {
		gbString str = expr_to_string(o->expr);
		error(o->expr, "Missing column index for '%s'", str);
		gb_string_free(str);
		o->mode = Addressing_Invalid;
		o->expr = node;
		return;
	}

	i64 row_count = t->Matrix.row_count;
	i64 column_count = t->Matrix.column_count;

	i64 row_index = 0;
	i64 column_index = 0;
	bool row_ok    = check_index_value(c, o, t, false, ie->row_index, row_count, &row_index, nullptr);
	bool column_ok = check_index_value(c, o, t, false, ie->column_index, column_count, &column_index, nullptr);
	if (is_const && (ie->row_index->tav.mode != Addressing_Constant || ie->column_index->tav.mode != Addressing_Constant)) {
		error(o->expr, "Cannot index constant matrix with non-constant indices '%s'", expr_to_string(node));
	}

	gb_unused(row_ok);
	gb_unused(column_ok);
}


struct TypeAndToken {
	Type *type;
	Token token;
};

typedef PtrMap<uintptr, TypeAndToken> SeenMap;

gb_internal void add_constant_switch_case(CheckerContext *ctx, SeenMap *seen, Operand operand, bool use_expr = true) {
	if (operand.mode != Addressing_Constant) {
		return;
	}
	if (operand.value.kind == ExactValue_Invalid) {
		return;
	}

	uintptr key = hash_exact_value(operand.value);
	GB_ASSERT(key != 0);
	isize count = multi_map_count(seen, key);
	if (count) {
		TEMPORARY_ALLOCATOR_GUARD();
		TypeAndToken *taps = temporary_alloc_array<TypeAndToken>(count);

		multi_map_get_all(seen, key, taps);
		for (isize i = 0; i < count; i++) {
			TypeAndToken tap = taps[i];
			Operand to = {};
			to.mode = Addressing_Value;
			to.type = tap.type;
			if (!check_is_assignable_to_with_score(ctx, &to, operand.type, nullptr)) {
				continue;
			}

			TokenPos pos = tap.token.pos;
			if (use_expr) {
				gbString expr_str = expr_to_string(operand.expr);
				error(operand.expr,
				      "Duplicate case '%s'\n"
				      "\tprevious case at %s",
				      expr_str,
				      token_pos_to_string(pos));
				gb_string_free(expr_str);
			} else {
				error(operand.expr, "Duplicate case found with previous case at %s", token_pos_to_string(pos));
			}
			return;
		}
	}

	TypeAndToken tap = {operand.type, ast_token(operand.expr)};
	multi_map_insert(seen, key, tap);
}

gb_internal void add_to_seen_map(CheckerContext *ctx, SeenMap *seen, TokenKind upper_op, Operand const &x, Operand const &lhs, Operand const &rhs) {
	if (is_type_enum(x.type)) {
		// TODO(bill): Fix this logic so it's fast!!!

		i64 v0 = exact_value_to_i64(lhs.value);
		i64 v1 = exact_value_to_i64(rhs.value);
		Operand v = {};
		v.mode = Addressing_Constant;
		v.type = x.type;
		v.expr = x.expr;

		Type *bt = base_type(x.type);
		GB_ASSERT(bt->kind == Type_Enum);
		for (i64 vi = v0; vi <= v1; vi++) {
			if (upper_op != Token_LtEq && vi == v1) {
				break;
			}

			v.value = exact_value_i64(vi);
			add_constant_switch_case(ctx, seen, v);
		}
	} else {
		add_constant_switch_case(ctx, seen, lhs);
		if (upper_op == Token_LtEq) {
			add_constant_switch_case(ctx, seen, rhs);
		}
	}
}

gb_internal void add_to_seen_map(CheckerContext *ctx, SeenMap *seen, Operand const &x) {
	add_constant_switch_case(ctx, seen, x);
}

gb_internal void add_type_switch_case(CheckerContext *ctx, SeenMap *seen, Operand operand) {
	if (operand.mode != Addressing_Type) {
		return ;
	}

	uintptr key = type_hash_canonical_type(operand.type);
	GB_ASSERT(key != 0);

	isize count = multi_map_count(seen, key);
	if (count) {
		TEMPORARY_ALLOCATOR_GUARD();
		TypeAndToken *taps = temporary_alloc_array<TypeAndToken>(count);

		multi_map_get_all(seen, key, taps);
		for (isize i = 0; i < count; i++) {
			TypeAndToken tap = taps[i];
			if (!are_types_identical(tap.type, operand.type)) {
				continue;
			}

			TokenPos pos = tap.token.pos;
			gbString expr_str = expr_to_string(operand.expr);
			error(operand.expr,
				  "Duplicate case '%s'\n"
				  "\tprevious case at %s",
				  expr_str,
				  token_pos_to_string(pos));
			gb_string_free(expr_str);
		}
	}

	TypeAndToken tap = { operand.type, ast_token(operand.expr) };
	multi_map_insert(seen, key, tap);
}

gb_internal void add_type_to_seen_map(CheckerContext *ctx, SeenMap *seen, Operand const &x) {
	add_type_switch_case(ctx, seen, x);
}

gb_internal ExprKind check_basic_directive_expr(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ast_node(bd, BasicDirective, node);

	ExprKind kind = Expr_Expr;

	o->mode = Addressing_Constant;
	String name = bd->name.string;
	if (name == "file") {
		String file = get_file_path_string(bd->token.pos.file_id);
		switch (build_context.source_code_location_info) {
		case SourceCodeLocationInfo_Normal:
			file = path_prefix_map_apply(file);
			break;
		case SourceCodeLocationInfo_Obfuscated:
			file = obfuscate_string(file, "F");
			break;
		case SourceCodeLocationInfo_Filename:
			file = last_path_element(file);
			break;
		case SourceCodeLocationInfo_None:
			file = str_lit("");
			break;
		}
		o->type = t_untyped_string;
		o->value = exact_value_string(file);
	} else if (name == "directory") {
		String file = get_file_path_string(bd->token.pos.file_id);
		String path = dir_from_path(file);
		switch (build_context.source_code_location_info) {
		case SourceCodeLocationInfo_Normal:
			path = path_prefix_map_apply(path);
			break;
		case SourceCodeLocationInfo_Obfuscated:
			path = obfuscate_string(path, "D");
			break;
		case SourceCodeLocationInfo_Filename:
			path = last_path_element(path);
			break;
		case SourceCodeLocationInfo_None:
			path = str_lit("");
			break;
		}
		o->type = t_untyped_string;
		o->value = exact_value_string(path);
	} else if (name == "line") {
		i32 line = bd->token.pos.line;
		switch (build_context.source_code_location_info) {
		case SourceCodeLocationInfo_Normal:
			break;
		case SourceCodeLocationInfo_Obfuscated:
			line = obfuscate_i32(line);
			break;
		case SourceCodeLocationInfo_Filename:
			break;
		case SourceCodeLocationInfo_None:
			line = 0;
			break;
		}
		o->type = t_untyped_integer;
		o->value = exact_value_i64(line);
	} else if (name == "procedure") {
		if (c->curr_proc_decl == nullptr) {
			error(node, "#procedure may only be used within procedures");
			o->type = t_untyped_string;
			o->value = exact_value_string(str_lit(""));
		} else {
			String p = c->proc_name;
			switch (build_context.source_code_location_info) {
			case SourceCodeLocationInfo_Normal:
				break;
			case SourceCodeLocationInfo_Obfuscated:
				p = obfuscate_string(p, "P");
				break;
			case SourceCodeLocationInfo_Filename:
				break;
			case SourceCodeLocationInfo_None:
				p = str_lit("");
				break;
			}
			o->type = t_untyped_string;
			o->value = exact_value_string(p);
		}
	} else if (name == "caller_location") {
		init_core_source_code_location(c->checker);
		error(node, "#caller_location may only be used as a default argument parameter");
		o->type = t_source_code_location;
		o->mode = Addressing_Value;
	} else if (name == "caller_expression") {
		error(node, "#caller_expression may only be used as a default argument parameter");
		o->type = t_string;
		o->mode = Addressing_Value;
	} else if (name == "branch_location") {
		if (!c->in_defer) {
			error(node, "#branch_location may only be used within a 'defer' statement");
		} else if (c->curr_proc_decl) {
			Entity *e = c->curr_proc_decl->entity;
			if (e != nullptr) {
				GB_ASSERT(e->kind == Entity_Procedure);
				e->Procedure.uses_branch_location = true;
			}
		}
		o->type = t_source_code_location;
		o->mode = Addressing_Value;
	} else {
		if (name == "location") {
			init_core_source_code_location(c->checker);
			error(node, "'#location' must be used as a call, i.e. #location(proc), where #location() defaults to the procedure in which it was used.");
			o->type = t_source_code_location;
			o->mode = Addressing_Value;
		} else if (
		    name == "assert" ||
		    name == "defined" ||
		    name == "config" ||
		    name == "exists" ||
		    name == "load" ||
		    name == "load_hash" ||
		    name == "load_directory" ||
		    name == "load_or"
		) {
			error(node, "'#%.*s' must be used as a call", LIT(name));
			o->type = t_invalid;
			o->mode = Addressing_Invalid;
		} else {
			error(node, "Unknown directive: #%.*s", LIT(name));
			o->type = t_invalid;
			o->mode = Addressing_Invalid;
		}

	}
	return kind;
}


gb_internal void check_expr_as_value_for_ternary(CheckerContext *c, Operand *o, Ast *e, Type *type_hint) {
	check_expr_base(c, o, e, type_hint);
	check_not_tuple(c, o);
	error_operand_no_value(o);

	switch (o->mode) {
	case Addressing_Type: {
		ERROR_BLOCK();
		gbString expr_str = expr_to_string(o->expr);
		defer (gb_string_free(expr_str));

		error(o->expr, "A type '%s' cannot be used as a runtime value", expr_str);

		error_line("\tSuggestion: If a runtime 'typeid' is wanted, use 'typeid_of' to convert a type\n");

		o->mode = Addressing_Invalid;

	} break;

	case Addressing_Builtin: {
		ERROR_BLOCK();
		gbString expr_str = expr_to_string(o->expr);
		defer (gb_string_free(expr_str));

		error(o->expr, "A built-in procedure '%s' cannot be used as a runtime value", expr_str);

		error_line("\tNote: Built-in procedures are implemented by the compiler and might not be actually instantiated procedures\n");

		o->mode = Addressing_Invalid;
	} break;

	case Addressing_ProcGroup: {
		ERROR_BLOCK();
		gbString expr_str = expr_to_string(o->expr);
		defer (gb_string_free(expr_str));

		error(o->expr, "Cannot use overloaded procedure '%s' as a runtime value", expr_str);

		error_line("\tNote: Please specify which procedure in the procedure group to use, via cast or type inference\n");

		o->mode = Addressing_Invalid;
	} break;
	}
}

gb_internal ExprKind check_ternary_if_expr(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ExprKind kind = Expr_Expr;
	Operand cond = {Addressing_Invalid};
	ast_node(te, TernaryIfExpr, node);
	check_expr(c, &cond, te->cond);
	node->viral_state_flags |= te->cond->viral_state_flags;

	if (cond.mode != Addressing_Invalid && !is_type_boolean(cond.type)) {
		ERROR_BLOCK();
		error(te->cond, "Non-boolean condition in ternary if expression");
		if (is_type_simd_vector(cond.type)) {
			error_line("\tSuggestion: Use 'simd.select' a ternary-like operation is required\n");
		}
	}

	Operand x = {Addressing_Invalid};
	Operand y = {Addressing_Invalid};

	if (te->y == nullptr) {
		check_expr_as_value_for_ternary(c, &x, te->x, type_hint);
		node->viral_state_flags |= te->x->viral_state_flags;
		error(node, "A ternary expression must have an else clause");
		return kind;
	}

	if (type_hint == nullptr && arg_is_deferrable_untyped_expr(te->x)) {
		check_expr_as_value_for_ternary(c, &y, te->y, nullptr);
		node->viral_state_flags |= te->y->viral_state_flags;
		Type *th = is_type_typed(y.type) ? y.type : nullptr;
		check_expr_as_value_for_ternary(c, &x, te->x, th);
		node->viral_state_flags |= te->x->viral_state_flags;
	} else {
		check_expr_as_value_for_ternary(c, &x, te->x, type_hint);
		node->viral_state_flags |= te->x->viral_state_flags;

		Type *th = type_hint;
		if (type_hint == nullptr && is_type_typed(x.type)) {
			th = x.type;
		}
		check_expr_as_value_for_ternary(c, &y, te->y, th);
		node->viral_state_flags |= te->y->viral_state_flags;
	}

	if (te->x->viral_state_flags & ViralStateFlag_ContainsDeferredProcedure) {
		error(te->x, "Procedure calls that have an associated deferred procedure are not allowed within ternary expressions");
	}
	if (te->y->viral_state_flags & ViralStateFlag_ContainsDeferredProcedure) {
		error(te->y, "Procedure calls that have an associated deferred procedure are not allowed within ternary expressions");
	}

	if (x.mode == Addressing_Type || y.mode == Addressing_Type) {
		Ast *type_expr = (x.mode == Addressing_Type) ? x.expr : y.expr;
		gbString type_string = expr_to_string(type_expr);
		error(node, "Type %s is invalid operand for ternary if expression", type_string);
		gb_string_free(type_string);
		return kind;
	}

	bool use_type_hint = type_hint != nullptr && (is_operand_nil(x) || is_operand_nil(y));

	convert_to_typed(c, &x, use_type_hint ? type_hint : y.type);
	if (x.mode == Addressing_Invalid) {
		return kind;
	}
	convert_to_typed(c, &y, use_type_hint ? type_hint : x.type);
	if (y.mode == Addressing_Invalid) {
		x.mode = Addressing_Invalid;
		return kind;
	}

	if (x.mode == Addressing_Builtin && y.mode == Addressing_Builtin) {
		if (type_hint == nullptr) {
			error(node, "Built-in procedures cannot be used within a ternary expression since they have no well-defined signature");
			return kind;
		}
	}

	if (x.mode == Addressing_ProcGroup && y.mode == Addressing_ProcGroup) {
		if (type_hint == nullptr) {
			error(node, "Procedure groups cannot be used within a ternary expression since they have no well-defined signature that can be inferred without a context");
			return kind;
		}
	}

	// NOTE(bill, 2023-01-30): Allow for expression like this:
	//     x: union{f32} = f32(123) if cond else nil
	if (type_hint && !is_type_any(type_hint)) {
		if (check_is_assignable_to(c, &x, type_hint) && check_is_assignable_to(c, &y, type_hint)) {
			check_cast(c, &x, type_hint);
			check_cast(c, &y, type_hint);
		}
	}

	if (!ternary_compare_types(x.type, y.type)) {
		gbString its = type_to_string(x.type);
		gbString ets = type_to_string(y.type);
		error(node, "Mismatched types in ternary if expression, %s vs %s", its, ets);
		gb_string_free(ets);
		gb_string_free(its);
		return kind;
	}

	o->type = x.type;
	if (is_type_untyped_nil(o->type) || is_type_untyped_uninit(o->type)) {
		o->type = y.type;
	}

	o->mode = Addressing_Value;
	o->expr = node;
	if (type_hint != nullptr && is_type_untyped(o->type) && !is_type_any(type_hint)) {
		if (check_cast_internal(c, &x, type_hint) &&
		    check_cast_internal(c, &y, type_hint)) {
			convert_to_typed(c, o, type_hint);
			update_untyped_expr_type(c, node, type_hint, !is_type_untyped(type_hint));
			o->type = type_hint;
		}
	}
	return kind;
}

gb_internal ExprKind check_ternary_when_expr(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ExprKind kind = Expr_Expr;
	Operand cond = {};
	ast_node(te, TernaryWhenExpr, node);
	check_expr(c, &cond, te->cond);
	node->viral_state_flags |= te->cond->viral_state_flags;

	if (cond.mode != Addressing_Constant || !is_type_boolean(cond.type)) {
		error(te->cond, "Expected a constant boolean condition in ternary when expression");
		return kind;
	}

	if (cond.value.value_bool) {
		check_expr_or_type(c, o, te->x, type_hint);
		node->viral_state_flags |= te->x->viral_state_flags;
	} else {
		if (te->y != nullptr) {
			check_expr_or_type(c, o, te->y, type_hint);
			node->viral_state_flags |= te->y->viral_state_flags;
		} else {
			error(node, "A ternary when expression must have an else clause");
			return kind;
		}
	}
	return kind;
}

gb_internal ExprKind check_or_else_expr(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ast_node(oe, OrElseExpr, node);

	String name = oe->token.string;
	Ast *arg = oe->x;
	Ast *default_value = oe->y;
	Operand x = {};
	Operand y = {};
	mark_optional_ok_if_type_assertion(arg);

	// NOTE(bill, 2022-08-11): edge case to handle #load(path) or_else default
	if (is_load_directive_call(arg)) {
		LoadDirectiveResult res = check_load_directive(c, &x, arg, type_hint, false);

		// Allow for chaining of '#load(path) or_else #load(path)'
		if (!(is_load_directive_call(default_value) && res == LoadDirective_Success)) {
			bool y_is_diverging = false;
			check_expr_base(c, &y, default_value, x.type);
			switch (y.mode) {
			case Addressing_NoValue:
				if (is_diverging_expr(y.expr)) {
					// Allow
					y.mode = Addressing_Value;
					y.type = x.type;
					y_is_diverging = true;
				} else {
					error_operand_no_value(&y);
					y.mode = Addressing_Invalid;
				}
				break;
			case Addressing_Type:
				error_operand_not_expression(&y);
				y.mode = Addressing_Invalid;
				break;
			}

			if (y.mode == Addressing_Invalid) {
				o->mode = Addressing_Value;
				o->type = t_invalid;
				o->expr = node;
				return Expr_Expr;
			}

			if (!y_is_diverging) {
				check_assignment(c, &y, x.type, name);
				if (y.mode != Addressing_Constant) {
					error(y.expr, "expected a constant expression on the right-hand side of 'or_else' in conjuction with '#load'");
				}
			}
		}

		if (res == LoadDirective_Success) {
			*o = x;
		} else {
			*o = y;
		}
		o->expr = node;

		return Expr_Expr;
	}

	check_multi_expr_with_type_hint(c, &x, arg, type_hint);
	if (x.mode == Addressing_Invalid) {
		o->mode = Addressing_Value;
		o->type = t_invalid;
		o->expr = node;
		return Expr_Expr;
	}

	Type *left_type = nullptr;
	Type *right_type = nullptr;
	check_or_else_split_types(c, &x, name, &left_type, &right_type);
	add_type_and_value(c, arg, x.mode, x.type, x.value);

	bool y_is_diverging = false;
	check_expr_base(c, &y, default_value, left_type);
	if (default_value->viral_state_flags & ViralStateFlag_ContainsDeferredProcedure) {
		error(default_value, "Procedure calls that have an associated deferred procedure are not allowed on the right-hand side of 'or_else'");
	}
	switch (y.mode) {
	case Addressing_NoValue:
		if (is_diverging_expr(y.expr)) {
			// Allow
			y.mode = Addressing_Value;
			y_is_diverging = true;
		} else {
			error_operand_no_value(&y);
			y.mode = Addressing_Invalid;
		}
		break;
	case Addressing_Type:
		error_operand_not_expression(&y);
		y.mode = Addressing_Invalid;
		break;
	}

	if (y.mode == Addressing_Invalid) {
		o->mode = Addressing_Value;
		o->type = t_invalid;
		o->expr = node;
		return Expr_Expr;
	}

	if (left_type != nullptr) {
		if (!y_is_diverging) {
			if (is_type_tuple(left_type)) {
				if (!is_type_tuple(y.type)) {
					error(y.expr, "Found a single value where a %td-valued expression was expected", left_type->Tuple.variables.count);
				} else if (!are_types_identical(left_type, y.type)) {
					gbString xt = type_to_string(left_type);
					gbString yt = type_to_string(y.type);
					error(y.expr, "Mismatched types, expected (%s), got (%s)", xt, yt);
					gb_string_free(yt);
					gb_string_free(xt);
				}
			} else {
				check_assignment(c, &y, left_type, name);
			}
		}
	} else {
		if (right_type == nullptr || !y_is_diverging) {
			check_or_else_expr_no_value_error(c, name, x, type_hint);
		}
	}

	o->expr = node;
	o->type = left_type;
	if (left_type != nullptr) {
		o->mode = Addressing_Value;
	} else if (y_is_diverging) {
		o->mode = Addressing_NoValue;
	} else {
		o->mode = Addressing_Value;
		o->type = t_invalid;
	}
	return Expr_Expr;
}

gb_internal ExprKind check_or_return_expr(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ast_node(re, OrReturnExpr, node);

	String name = re->token.string;
	Operand x = {};
	mark_optional_ok_if_type_assertion(re->expr);
	check_multi_expr_with_type_hint(c, &x, re->expr, type_hint);
	if (x.mode == Addressing_Invalid) {
		o->mode = Addressing_Value;
		o->type = t_invalid;
		o->expr = node;
		return Expr_Expr;
	}

	Type *left_type = nullptr;
	Type *right_type = nullptr;
	check_or_return_split_types(c, &x, name, &left_type, &right_type);
	add_type_and_value(c, re->expr, x.mode, x.type, x.value);

	if (right_type == nullptr) {
		check_or_else_expr_no_value_error(c, name, x, type_hint);
	} else {
		Type *proc_type = base_type(c->curr_proc_sig);
		GB_ASSERT(proc_type->kind == Type_Proc);
		Type *result_type = proc_type->Proc.results;
		if (result_type == nullptr) {
			error(node, "'%.*s' requires the current procedure to have at least one return value", LIT(name));
		} else {
			GB_ASSERT(result_type->kind == Type_Tuple);

			auto const &vars = result_type->Tuple.variables;
			Type *end_type = vars[vars.count-1]->type;

			if (vars.count > 1) {
				if (!proc_type->Proc.has_named_results) {
					error(node, "'%.*s' within a procedure with more than 1 return value requires that the return values are named, allowing for early return", LIT(name));
				}
			}

			Operand rhs = {};
			rhs.type = right_type;
			rhs.mode = Addressing_Value;

			if (is_type_boolean(right_type) && is_type_boolean(end_type)) {
				// NOTE(bill): allow implicit conversion between boolean types
				// within 'or_return' to improve the experience using third-party code
			} else if (!check_is_assignable_to(c, &rhs, end_type)) {
				ERROR_BLOCK();
				// TODO(bill): better error message
				gbString a = type_to_string(right_type);
				gbString b = type_to_string(end_type);
				gbString ret_type = type_to_string(result_type);
				error(node, "Cannot assign end value of type '%s' to '%s' in '%.*s'", a, b, LIT(name));
				if (vars.count == 1) {
					error_line("\tProcedure return value type: %s\n", ret_type);
				} else {
					error_line("\tProcedure return value types: (%s)\n", ret_type);
				}
				gb_string_free(ret_type);
				gb_string_free(b);
				gb_string_free(a);
			}
		}
	}

	o->expr = node;
	o->type = left_type;
	if (left_type != nullptr) {
		o->mode = Addressing_Value;
	} else {
		o->mode = Addressing_NoValue;
	}

	if (c->curr_proc_sig == nullptr) {
		error(node, "'%.*s' can only be used within a procedure", LIT(name));
	}

	if (c->in_defer) {
		error(node, "'or_return' cannot be used within a defer statement");
	}

	return Expr_Expr;
}

gb_internal ExprKind check_or_branch_expr(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ast_node(be, OrBranchExpr, node);

	String name = be->token.string;
	Operand x = {};
	mark_optional_ok_if_type_assertion(be->expr);
	check_multi_expr_with_type_hint(c, &x, be->expr, type_hint);
	if (x.mode == Addressing_Invalid) {
		o->mode = Addressing_Value;
		o->type = t_invalid;
		o->expr = node;
		return Expr_Expr;
	}

	Type *left_type = nullptr;
	Type *right_type = nullptr;
	check_or_return_split_types(c, &x, name, &left_type, &right_type);
	add_type_and_value(c, be->expr, x.mode, x.type, x.value);

	if (right_type == nullptr) {
		check_or_else_expr_no_value_error(c, name, x, type_hint);
	} else {
		if (is_type_boolean(right_type) || type_has_nil(right_type)) {
			// okay
		} else {
			gbString s = type_to_string(right_type);
			error(node, "'%.*s' requires a boolean or nil-able type, got %s", LIT(name), s);
			gb_string_free(s);
		}
	}

	o->expr = node;
	o->type = left_type;
	if (left_type != nullptr) {
		o->mode = Addressing_Value;
	} else {
		o->mode = Addressing_NoValue;
	}

	if (c->curr_proc_sig == nullptr) {
		error(node, "'%.*s' can only be used within a procedure", LIT(name));
	}

	Ast *label = be->label;

	switch (be->token.kind) {
	case Token_or_break:
		node->viral_state_flags |= ViralStateFlag_ContainsOrBreak;
		if ((c->stmt_flags & Stmt_BreakAllowed) == 0 && label == nullptr) {
			error(be->token, "'%.*s' only allowed in loops or 'switch' statements", LIT(name));
		}
		break;
	case Token_or_continue:
		if ((c->stmt_flags & Stmt_ContinueAllowed) == 0 && label == nullptr) {
			error(be->token, "'%.*s' only allowed in loops", LIT(name));
		}
		break;
	}

	if (label != nullptr) {
		if (c->in_defer) {
			error(label, "A labelled '%.*s' cannot be used within a 'defer'", LIT(name));
			return Expr_Expr;
		}
		if (label->kind != Ast_Ident) {
			error(label, "A branch statement's label name must be an identifier");
			return Expr_Expr;
		}
		Ast *ident = label;
		String name = ident->Ident.token.string;
		Operand o = {};
		Entity *e = check_ident(c, &o, ident, nullptr, nullptr, false);
		if (e == nullptr) {
			error(ident, "Undeclared label name: %.*s", LIT(name));
			return Expr_Expr;
		}
		add_entity_use(c, ident, e);
		if (e->kind != Entity_Label) {
			error(ident, "'%.*s' is not a label", LIT(name));
			return Expr_Expr;
		}
		Ast *parent = e->Label.parent;
		GB_ASSERT(parent != nullptr);
		switch (parent->kind) {
		case Ast_BlockStmt:
		case Ast_IfStmt:
		case Ast_SwitchStmt:
			if (be->token.kind != Token_or_break) {
				error(label, "Label '%.*s' can only be used with 'or_break'", LIT(e->token.string));
			}
			break;
		case Ast_RangeStmt:
		case Ast_ForStmt:
			if ((be->token.kind != Token_or_break) && (be->token.kind != Token_or_continue)) {
				error(label, "Label '%.*s' can only be used with 'or_break' and 'or_continue'", LIT(e->token.string));
			}
			break;

		}
	}

	if (c->in_defer) {
		error(node, "'%.*s' cannot be used within a 'defer'", LIT(name));
	}

	return Expr_Expr;
}


gb_internal void group_promoted_field_values(Ast *node, Type *type) {
	ast_node(cl, CompoundLit, node);
	Type *bt = base_type(type);
	isize elem_count = cl->elems.count;
	isize field_count = bt->Struct.fields.count;

	auto sels = slice_make<Selection>(temporary_allocator(), elem_count);
	auto direct = slice_make<bool>(temporary_allocator(), field_count);
	auto groups = slice_make<Ast *>(temporary_allocator(), field_count);
	auto group_elems = slice_make<Array<Ast *>>(temporary_allocator(), field_count);
	gb_zero_size(sels.data, gb_size_of(Selection)*elem_count);
	gb_zero_size(direct.data, gb_size_of(bool)*field_count);
	gb_zero_size(groups.data, gb_size_of(Ast *)*field_count);
	gb_zero_size(group_elems.data, gb_size_of(Array<Ast *>)*field_count);

	bool any_promoted = false;
	for_array(i, cl->elems) {
		Ast *elem = cl->elems[i];
		if (elem->kind != Ast_FieldValue || elem->FieldValue.field->kind != Ast_Ident) {
			continue;
		}
		Ast *ident = elem->FieldValue.field;
		Selection sel = lookup_field_value(type, ident, false);
		if (sel.entity == nullptr || sel.indirect || sel.index.count == 0) {
			continue;
		}
		sels[i] = sel;
		if (sel.index.count == 1) {
			direct[sel.index[0]] = true;
		} else {
			any_promoted = true;
		}
	}
	if (!any_promoted) {
		return;
	}

	AstFile *f = node->file();
	auto elems = array_make<Ast *>(permanent_allocator(), 0, elem_count);
	for_array(i, cl->elems) {
		Ast *elem = cl->elems[i];
		Selection const &sel = sels[i];
		if (sel.index.count < 2) {
			array_add(&elems, elem);
			continue;
		}

		Ast *ident = elem->FieldValue.field;
		i32 index = sel.index[0];
		Entity *field = bt->Struct.fields[index];
		if (direct[index]) {
			error(ident, "'%.*s' is part of '%.*s', which this literal already sets", LIT(ident->Ident.token.string), LIT(field->token.string));
			continue;
		}

		Type *ft = base_type(field->type);
		if (ft->kind == Type_Array) {
			gb_local_persist String const digits[4] = {str_lit("0"), str_lit("1"), str_lit("2"), str_lit("3")};
			GB_ASSERT(sel.index.count == 2 && 0 <= sel.index[1] && sel.index[1] < 4);
			Token key = ident->Ident.token;
			key.kind = Token_Integer;
			key.string = digits[sel.index[1]];
			key.flags |= TokenFlag_Synthesized;
			elem = ast_field_value(f, ast_basic_lit(f, key), elem->FieldValue.value, elem->FieldValue.eq);
		}

		if (groups[index] == nullptr) {
			Token token = ident->Ident.token;
			token.string = field->token.string;
			token.flags |= TokenFlag_Synthesized;
			Ast *group_ident = ast_ident(f, token);
			group_ident->Ident.entity = field;

			Token open = cl->open;
			open.pos = token.pos;
			open.flags |= TokenFlag_Synthesized;
			group_elems[index] = array_make<Ast *>(permanent_allocator(), 0, elem_count);
			groups[index] = ast_compound_lit(f, nullptr, group_elems[index], open, cl->close);
			array_add(&elems, ast_field_value(f, group_ident, groups[index], elem->FieldValue.eq));
		}
		array_add(&group_elems[index], elem);
	}
	for_array(index, groups) {
		if (groups[index] != nullptr) {
			groups[index]->CompoundLit.elems = slice_from_array(group_elems[index]);
		}
	}
	cl->elems = slice_from_array(elems);
}

gb_internal void check_compound_literal_field_values(CheckerContext *c, Slice<Ast *> const &elems, Operand *o, Type *type, bool &is_constant) {
	Type *bt = base_type(type);

	PtrSet<Entity *> fields_visited = {};
	defer (ptr_set_destroy(&fields_visited));

	String assignment_str = str_lit("structure literal");
	if (bt->kind == Type_BitField) {
		assignment_str = str_lit("'bit_field' literal");
	}

	for (Ast *elem : elems) {
		if (elem->kind != Ast_FieldValue) {
			error(elem, "Mixture of 'field = value' and value elements in a literal is not allowed");
			continue;
		}
		ast_node(fv, FieldValue, elem);
		Ast *ident = fv->field;
		if (ident->kind == Ast_ImplicitSelectorExpr) {
			gbString expr_str = expr_to_string(ident);
			error(ident, "Field names do not start with a '.', remove the '.' from '%s' in %.*s", expr_str, LIT(assignment_str));
			gb_string_free(expr_str);

			ident = ident->ImplicitSelectorExpr.selector;
		}
		if (ident->kind != Ast_Ident) {
			gbString expr_str = expr_to_string(ident);
			error(elem, "Invalid field name '%s' in %.*s", expr_str, LIT(assignment_str));
			gb_string_free(expr_str);
			continue;
		}
		String name = ident->Ident.token.string;

		Selection sel = lookup_field_value(type, ident, o->mode == Addressing_Type);
		if (sel.entity != nullptr && sel.indirect) {
			error(ident, "Cannot assign to the %d-nested anonymous indirect field '%.*s' in a %.*s", cast(int)sel.index.count-1, LIT(name), LIT(assignment_str));
			continue;
		}
		if (sel.entity == nullptr || sel.index.count == 0) {
			error(ident, "Unknown field '%.*s' in %.*s", LIT(name), LIT(assignment_str));
			continue;
		}
		if (sel.index.count > 1) {
			continue;
		}

		Entity *field = sel.entity;
		add_entity_use(c, ident, field);
		if (ptr_set_update(&fields_visited, field)) {
			error(ident, "Duplicate field '%.*s' in %.*s", LIT(name), LIT(assignment_str));
			continue;
		}

		Operand o = {};
		check_expr_or_type(c, &o, fv->value, field->type);

		if (elem_cannot_be_constant(field->type)) {
			is_constant = false;
		}
		if (is_constant) {
			is_constant = check_is_operand_compound_lit_constant(c, &o, field->type);
		}
		if (bt->kind == Type_BitField) {
			if (is_type_different_to_arch_endianness(field->type)) {
				is_constant = false;
			}
		}


		u8 prev_bit_field_bit_size = c->bit_field_bit_size;
		if (field->kind == Entity_Variable && field->Variable.bit_field_bit_size) {
			// HACK NOTE(bill): This is a bit of a hack, but it will work fine for this use case
			c->bit_field_bit_size = field->Variable.bit_field_bit_size;
		}

		check_compound_literal_elem_fits(c, &o, field->type, type, "field", assignment_str);
		check_assignment(c, &o, field->type, assignment_str);

		c->bit_field_bit_size = prev_bit_field_bit_size;
	}

	if (bt->kind == Type_Struct && bt->Struct.is_all_or_none && elems.count > 0 && bt->Struct.fields.count > 0) {
		PtrSet<Entity *> missing_fields = {};
		defer (ptr_set_destroy(&missing_fields));

		for_array(i, bt->Struct.fields) {
			Entity *field = bt->Struct.fields[i];
			String name = field->token.string;
			if (is_blank_ident(name) || name == "") {
				continue;
			}
			if (!ptr_set_exists(&fields_visited, field)) {
				ptr_set_add(&missing_fields, field);
			}
		}

		if (missing_fields.count > 0) {
			Ast *expr = o->expr;
			if (expr == nullptr) {
				GB_ASSERT(elems.count > 0);
				expr = elems[elems.count-1];
			}

			ERROR_BLOCK();

			if (build_context.terse_errors) {
				gbString fields_string = gb_string_make(heap_allocator(), "");
				defer (gb_string_free(fields_string));
				isize i = 0;
				FOR_PTR_SET(field, missing_fields) {
					if (i > 0) {
						fields_string = gb_string_appendc(fields_string, ", ");
					}
					String name = field->token.string;
					fields_string = gb_string_append_length(fields_string, name.text, name.len);
					i += 1;
				}

				error(expr, "All or none of the fields must be assigned to a struct with '#all_or_none' applied, missing fields: %s", fields_string);
			} else {
				error(expr, "All or none of the fields must be assigned to a struct with '#all_or_none' applied, missing fields:");
				FOR_PTR_SET(field, missing_fields) {
					gbString s = type_to_string(field->type);
					error_line("\t%.*s: %s\n", LIT(field->token.string), s);
					gb_string_free(s);
				}
			}
		}
	}
}

gb_internal bool is_expr_inferred_fixed_array(Ast *type_expr) {
	type_expr = unparen_expr(type_expr);
	if (type_expr == nullptr) {
		return false;
	}

	// [?]Type
	if (type_expr->kind == Ast_ArrayType && type_expr->ArrayType.count != nullptr) {
		Ast *count = type_expr->ArrayType.count;
		if (count->kind == Ast_UnaryExpr &&
		    count->UnaryExpr.op.kind == Token_Question) {
		    	return true;
		}
	}
	return false;
}

gb_internal bool check_for_dynamic_literals(CheckerContext *c, Ast *node, AstCompoundLit *cl) {
	if (cl->elems.count == 0) {
		return false;
	}
	if ((check_feature_flags(c, node) & OptInFeatureFlag_DynamicLiterals) == 0 && !build_context.dynamic_literals) {
		ERROR_BLOCK();
		error(node, "Compound literals of dynamic types are disabled by default");
		error_line("\tSuggestion: If you want to enable them for this specific file, add '#+feature dynamic-literals' at the top of the file\n");
		error_line("\tWarning: Please understand that dynamic literals will implicitly allocate using the current 'context.allocator' in that scope\n");
		if (build_context.ODIN_DEFAULT_TO_NIL_ALLOCATOR) {
			error_line("\tWarning: As '-default-to-panic-allocator' has been set, the dynamic compound literal may not be initialized as expected\n");
		} else if (build_context.ODIN_DEFAULT_TO_PANIC_ALLOCATOR) {
			error_line("\tWarning: As '-default-to-panic-allocator' has been set, the dynamic compound literal may not be initialized as expected\n");
		}
		return false;
	} else if (c->curr_proc_decl != nullptr && c->curr_proc_calling_convention != ProcCC_Odin) {
		if (c->scope != nullptr && (c->scope->flags & ScopeFlag_ContextDefined) == 0) {
			error(node, "Compound literals of dynamic types require a 'context' to defined");
		}
	}

	return true;
}

gb_internal IntegerDivisionByZeroKind check_for_integer_division_by_zero(CheckerContext *c, Ast *node) {
	// TODO(bill): per file `#+feature` flags
	u64 flags = check_feature_flags(c, node);
	if ((flags & OptInFeatureFlag_IntegerDivisionByZero_Trap) != 0) {
		return IntegerDivisionByZero_Trap;
	}
	if ((flags & OptInFeatureFlag_IntegerDivisionByZero_Zero) != 0) {
		return IntegerDivisionByZero_Zero;
	}
	if ((flags & OptInFeatureFlag_IntegerDivisionByZero_Self) != 0) {
		return IntegerDivisionByZero_Self;
	}
	if ((flags & OptInFeatureFlag_IntegerDivisionByZero_AllBits) != 0) {
		return IntegerDivisionByZero_AllBits;
	}
	return build_context.integer_division_by_zero_behaviour;
}

gb_internal ExprKind check_compound_literal(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ExprKind kind = Expr_Expr;
	ast_node(cl, CompoundLit, node);

	Type *type = type_hint;
	if (type != nullptr && is_type_untyped(type)) {
		type = nullptr;
	}
	bool is_to_be_determined_array_count = false;
	bool is_constant = true;
	bool is_soa = false;

	Ast *type_expr = cl->type;

	bool used_type_hint_expr = false;
	if (type_expr == nullptr && c->type_hint_expr != nullptr) {
		if (is_expr_inferred_fixed_array(c->type_hint_expr)) {
			type_expr = clone_ast(c->type_hint_expr);
			used_type_hint_expr = true;
		}
	}

	if (type_expr != nullptr) {
		type = nullptr;

		// [?]Type
		if (type_expr->kind == Ast_ArrayType) {
			Ast *count = type_expr->ArrayType.count;
			if (count != nullptr) {
				if (count->kind == Ast_UnaryExpr &&
				    count->UnaryExpr.op.kind == Token_Question) {
					Type *elem = check_type(c, type_expr->ArrayType.elem);

					bool is_simd_tag = false;
					if (type_expr->ArrayType.tag != nullptr) {
						GB_ASSERT(type_expr->ArrayType.tag->kind == Ast_BasicDirective);
						is_simd_tag = type_expr->ArrayType.tag->BasicDirective.name.string == "simd";
					}
					if (is_simd_tag) {
						if (!is_type_valid_vector_elem(elem) && !is_type_polymorphic(elem)) {
							gbString str = type_to_string(elem);
							error(type_expr->ArrayType.elem, "Invalid element type for #simd, expected an integer, float, boolean, or 'rawptr' with no specific endianness, got '%s'", str);
							gb_string_free(str);
							type = alloc_type_array(elem, -1);
						} else {
							type = alloc_type_simd_vector(-1, elem);
						}
					} else {
						type = alloc_type_array(elem, -1);
					}
					is_to_be_determined_array_count = true;
				}
			} else if (type_expr->ArrayType.tag == nullptr) {
				type = alloc_type_slice(check_type(c, type_expr->ArrayType.elem));
			}
			if (cl->elems.count > 0) {
				if (type_expr->ArrayType.tag != nullptr) {
					Ast *tag = type_expr->ArrayType.tag;
					GB_ASSERT(tag->kind == Ast_BasicDirective);
					String name = tag->BasicDirective.name.string;
					if (name == "soa") {
						is_soa = true;
						if (count != nullptr &&
						    count->kind == Ast_UnaryExpr &&
						    count->UnaryExpr.op.kind == Token_Question) {
							error(node, "#soa fixed length arrays must specify their length and cannot use ?");
						}
					}
				}
			}
		}

		if (type == nullptr) {
			type = check_type(c, type_expr);
		}
	}

	if (type == nullptr) {
		error(node, "Missing type in compound literal");
		return kind;
	}


	Type *t = base_type(type);
	if (is_type_polymorphic(t)) {
		gbString str = type_to_string(type);
		error(node, "Cannot use a polymorphic type for a compound literal, got '%s'", str);
		o->expr = node;
		o->type = type;
		gb_string_free(str);
		return kind;
	}

	// An untyped `{...}` against a union: infer which variant it is by trial-checking the literal against each variant (muted, on a clone).
	// If exactly one matches, retarget to that variant and let the normal path build it (the surrounding assignment then wraps it into the union).
	// Otherwise report a clear error.
	if (t->kind == Type_Union && cl->type == nullptr && cl->elems.count > 0) {
		wait_for_record_signal(&t->Union.variants_wait_signal, &t->Union.checking_thread);
		auto matches = array_make<Type *>(temporary_allocator(), 0, t->Union.variants.count);
		for (Type *variant : t->Union.variants) {
			Operand trial = {};
			i64 muted_before = error_mute_count();
			begin_error_mute();
			check_expr_base(c, &trial, clone_ast(node), variant);
			end_error_mute();
			if (trial.mode != Addressing_Invalid && error_mute_count() == muted_before) {
				array_add(&matches, variant);
			}
		}
		if (matches.count == 1) {
			type = matches[0];
			t = base_type(type);
		} else {
			gbString us = type_to_string(type);
			if (matches.count == 0) {
				error(node, "No variant of the union '%s' matches this compound literal", us);
			} else {
				ERROR_BLOCK();
				error(node, "Ambiguous compound literal for the union '%s'; it matches %td variants:", us, matches.count);
				for (Type *m : matches) {
					gbString ms = type_to_string(m);
					error_line("\t%s\n", ms);
					gb_string_free(ms);
				}
				gbString first = type_to_string(matches[0]);
				error_line("\tSuggestion: name the intended variant, e.g. '%s{...}'\n", first);
				gb_string_free(first);
			}
			gb_string_free(us);
			o->expr = node;
			o->type = type;
			return kind;
		}
	}


	switch (t->kind) {
	case Type_Struct:
		if (cl->elems.count == 0) {
			break; // NOTE(bill): No need to init
		}

		if (t->Struct.soa_kind == StructSoa_None) {
			wait_for_record_signal(&t->Struct.fields_wait_signal, &t->Struct.checking_thread);
			group_promoted_field_values(node, type);

			if (t->Struct.is_raw_union) {
				if (cl->elems.count > 0) {
					// NOTE: unions cannot be constant
					is_constant = elem_type_can_be_constant(t);

					if (cl->elems[0]->kind != Ast_FieldValue) {
						gbString type_str = type_to_string(type);
						error(node, "%s ('struct #raw_union') compound literals are only allowed to contain 'field = value' elements", type_str);
						gb_string_free(type_str);
					} else {
						if (cl->elems.count != 1 && (cl->open.flags & TokenFlag_Synthesized) != 0) {
							Ast *first = cl->elems[0]->FieldValue.field;
							Ast *second = cl->elems[1]->FieldValue.field;
							error(second, "Field '%.*s' is already initialized due to a previously assigned struct #raw_union field '%.*s'", LIT(ast_token(second).string), LIT(ast_token(first).string));
						} else if (cl->elems.count != 1) {
							gbString type_str = type_to_string(type);
							error(node, "%s ('struct #raw_union') compound literals are only allowed to contain up to 1 'field = value' element, got %td", type_str, cl->elems.count);
							gb_string_free(type_str);
						} else {
							check_compound_literal_field_values(c, cl->elems, o, type, is_constant);
						}
					}
				}
				break;
			}

			isize field_count = t->Struct.fields.count;
			isize min_field_count = t->Struct.fields.count;
			for (isize i = min_field_count-1; i >= 0; i--) {
				Entity *e = t->Struct.fields[i];
				GB_ASSERT(e->kind == Entity_Variable);
				if (e->Variable.param_value.kind != ParameterValue_Invalid) {
					min_field_count--;
				} else {
					break;
				}
			}

			if (cl->elems[0]->kind == Ast_FieldValue) {
				check_compound_literal_field_values(c, cl->elems, o, type, is_constant);
			} else {
				bool seen_field_value = false;

				isize handled_elem_count = 0;
				isize index = 0;
				for (Ast *elem : cl->elems) {
					defer (index += 1);

					Entity *field = nullptr;
					if (elem->kind == Ast_FieldValue) {
						seen_field_value = true;
						error(elem, "Mixture of 'field = value' and value elements in a literal is not allowed");
						continue;
					} else if (seen_field_value) {
						error(elem, "Value elements cannot be used after a 'field = value'");
						continue;
					}
					if (index >= field_count) {
						error(elem, "Too many values in structure literal, expected %td, got %td", field_count, index + 1);
						break;
					}

					if (field == nullptr) {
						field = t->Struct.fields[index];
					}

					Operand o = {};
					check_multi_expr_with_type_hint(c, &o, elem, field->type);
					if (is_type_tuple(o.type)) {
						is_constant = false;

						TypeTuple *tt = &o.type->Tuple;
						bool tuple_fits = true;
						isize jj = 0;
						for (Entity *src_field : tt->variables) {
							Operand src_o = o;
							src_o.type = src_field->type;

							if (index + jj >= field_count)
								continue ;
							field = t->Struct.fields[index + (jj++)];

							if (tuple_fits) {
								tuple_fits = check_compound_literal_elem_fits(c, &src_o, field->type, type, "field", str_lit("structure literal"));
							}
							check_assignment(c, &src_o, field->type, str_lit("structure literal"));
						}

						index += tt->variables.count-1;

						handled_elem_count += tt->variables.count;
					} else {
						check_not_tuple(c, &o);

						if (elem_cannot_be_constant(field->type)) {
							is_constant = false;
						}
						if (is_constant) {
							is_constant = check_is_operand_compound_lit_constant(c, &o, field->type);
						}

						check_compound_literal_elem_fits(c, &o, field->type, type, "field", str_lit("structure literal"));
						check_assignment(c, &o, field->type, str_lit("structure literal"));

						handled_elem_count += 1;
					}
					if (handled_elem_count > field_count) {
						error(o.expr, "Expansion overflows structure literal, expected %td, got %td", field_count, handled_elem_count);
						break ;
					}
				}
				if (handled_elem_count < field_count) {
					if (min_field_count < field_count) {
						if (handled_elem_count < min_field_count) {
							error(cl->close, "Too few values in structure literal, expected at least %td, got %td", min_field_count, handled_elem_count);
						}
					} else if (handled_elem_count != field_count) {
						error(cl->close, "Too few values in structure literal, expected %td, got %td", field_count, handled_elem_count);
					}
				}
			}

			break;
		} else if (t->Struct.soa_kind == StructSoa_Dynamic) {
			// NOTE(bill): An #soa dynamic array is built up at run time, and a literal is a fixed set of elements.
			// A fixed set is an #soa slice or #soa array, and `append` adds one to a dynamic array.
			ERROR_BLOCK();
			gbString type_str = type_to_string(type);
			gbString elem_str = type_to_string(t->Struct.soa_elem);
			error(node, "'%s' cannot be a compound literal: an #soa dynamic array is built up at run time", type_str);
			error_line("\tSuggestion: Write a fixed set of elements as '#soa[]%s{...}' or '#soa[N]%s{...}', and 'append' it, e.g. 'append(&d, #soa[]%s{...})'\n", elem_str, elem_str, elem_str);
			gb_string_free(elem_str);
			gb_string_free(type_str);
			break;
		}
		/*fallthrough*/

	case Type_Slice:
	case Type_Array:
	case Type_DynamicArray:
	case Type_SimdVector:
	case Type_Matrix:
	case Type_FixedCapacityDynamicArray:
	{
		Type *elem_type = nullptr;
		String context_name = {};
		i64 max_type_count = -1;
		if (t->kind == Type_Struct) {
			elem_type = t->Struct.soa_elem;
			context_name = str_lit("#soa array literal");
			if (t->Struct.soa_kind == StructSoa_Slice) {
				context_name = str_lit("#soa slice literal");
			} else if (!is_to_be_determined_array_count) {
				max_type_count = t->Struct.soa_count;
			}
			if (t->Struct.soa_kind == StructSoa_FixedCapacityDynamic) {
				context_name = str_lit("#soa fixed capacity dynamic array literal");
				is_constant = false;
			}
		} else if (t->kind == Type_Slice) {
			elem_type = t->Slice.elem;
			context_name = str_lit("slice literal");
		} else if (t->kind == Type_Array) {
			elem_type = t->Array.elem;
			context_name = str_lit("array literal");
			if (!is_to_be_determined_array_count) {
				max_type_count = t->Array.count;
			}
		} else if (t->kind == Type_Array) {
			elem_type = t->Array.elem;
			context_name = str_lit("array literal");
			if (!is_to_be_determined_array_count) {
				max_type_count = t->Array.count;
			}
		} else if (t->kind == Type_DynamicArray) {
			elem_type = t->DynamicArray.elem;
			context_name = str_lit("dynamic array literal");
			is_constant = false;
		} else if (t->kind == Type_FixedCapacityDynamicArray) {
			elem_type = t->FixedCapacityDynamicArray.elem;
			context_name = str_lit("fixed capacity dynamic array literal");
			max_type_count = t->FixedCapacityDynamicArray.capacity;
		} else if (t->kind == Type_SimdVector) {
			elem_type = t->SimdVector.elem;
			context_name = str_lit("simd vector literal");
			if (!is_to_be_determined_array_count) {
				max_type_count = t->SimdVector.count;
			}
		} else if (t->kind == Type_Matrix) {
			elem_type = t->Matrix.elem;
			context_name = str_lit("matrix literal");
			max_type_count = t->Matrix.row_count*t->Matrix.column_count;
		} else {
			GB_PANIC("unreachable");
		}



		i64 max = 0;

		Type *bet = base_type(elem_type);
		if (!elem_type_can_be_constant(bet)) {
			is_constant = false;
		}

		if (bet == t_invalid) {
			break;
		}

		if (cl->elems.count > 0 && cl->elems[0]->kind == Ast_FieldValue) {
			RangeCache rc = range_cache_make(heap_allocator());
			defer (range_cache_destroy(&rc));

			for (Ast *elem : cl->elems) {
				if (elem->kind != Ast_FieldValue) {
					error(elem, "Mixture of 'field = value' and value elements in a literal is not allowed");
					continue;
				}
				ast_node(fv, FieldValue, elem);

				if (is_ast_range(fv->field)) {
					Token op = fv->field->BinaryExpr.op;

					Operand x = {};
					Operand y = {};
					bool ok = check_range(c, fv->field, false, &x, &y, nullptr);
					if (!ok) {
						continue;
					}
					if (x.mode != Addressing_Constant || !is_type_integer(core_type(x.type))) {
						error(x.expr, "Expected a constant integer as an array field");
						continue;
					}

					if (y.mode != Addressing_Constant || !is_type_integer(core_type(y.type))) {
						error(y.expr, "Expected a constant integer as an array field");
						continue;
					}

					i64 lo = exact_value_to_i64(x.value);
					i64 hi = exact_value_to_i64(y.value);
					i64 max_index = hi;
					if (op.kind == Token_RangeHalf) { // ..< (exclusive)
						hi -= 1;
					} else { // .. (inclusive)
						max_index += 1;
					}

					bool new_range = range_cache_add_range(&rc, lo, hi);
					if (!new_range) {
						error(elem, "Overlapping field range index %lld %.*s %lld for %.*s", cast(long long)lo, LIT(op.string), cast(long long)hi, LIT(context_name));
						continue;
					}


					if (max_type_count >= 0 && (lo < 0 || lo >= max_type_count)) {
						error(elem, "Index %lld is out of bounds (0..<%lld) for %.*s", cast(long long)lo, cast(long long)max_type_count, LIT(context_name));
						continue;
					}
					if (max_type_count >= 0 && (hi < 0 || hi >= max_type_count)) {
						error(elem, "Index %lld is out of bounds (0..<%lld) for %.*s", cast(long long)hi, cast(long long)max_type_count, LIT(context_name));
						continue;
					}

					if (max < hi) {
						max = max_index;
					}

					Operand operand = {};
					check_expr_with_type_hint(c, &operand, fv->value, elem_type);
					check_compound_literal_elem_fits(c, &operand, elem_type, type, "element", context_name);
					check_assignment(c, &operand, elem_type, context_name);

					if (is_constant) {
						is_constant = check_is_operand_compound_lit_constant(c, &operand, elem_type);
					}
				} else {
					Operand op_index = {};
					check_expr(c, &op_index, fv->field);

					if (op_index.mode != Addressing_Constant || !is_type_integer(core_type(op_index.type))) {
						error(elem, "Expected a constant integer as an array field");
						continue;
					}
					// add_type_and_value(c, op_index.expr, op_index.mode, op_index.type, op_index.value);

					i64 index = exact_value_to_i64(op_index.value);

					if (max_type_count >= 0 && (index < 0 || index >= max_type_count)) {
						error(elem, "Index %lld is out of bounds (0..<%lld) for %.*s", cast(long long)index, cast(long long)max_type_count, LIT(context_name));
						continue;
					}

					bool new_index = range_cache_add_index(&rc, index);
					if (!new_index) {
						error(elem, "Duplicate field index %lld for %.*s", cast(long long)index, LIT(context_name));
						continue;
					}

					if (max < index+1) {
						max = index+1;
					}

					Operand operand = {};
					check_expr_with_type_hint(c, &operand, fv->value, elem_type);
					check_compound_literal_elem_fits(c, &operand, elem_type, type, "element", context_name);
					check_assignment(c, &operand, elem_type, context_name);

					if (is_constant) {
						is_constant = check_is_operand_compound_lit_constant(c, &operand, elem_type);
					}
				}
			}

			cl->max_count = max;
		} else {
			for (isize index = 0; index < cl->elems.count; index++) {
				defer (max += 1);

				Ast *e = cl->elems[index];
				if (e == nullptr) {
					error(node, "Invalid literal element");
					continue;
				}

				if (e->kind == Ast_FieldValue) {
					error(e, "Mixture of 'field = value' and value elements in a literal is not allowed");
					continue;
				}

				if (0 <= max_type_count && max_type_count <= index) {
					error(e, "Index %lld is out of bounds (>= %lld) for %.*s", cast(long long)index, cast(long long)max_type_count, LIT(context_name));
				}

				Operand operand = {};
				check_multi_expr_with_type_hint(c, &operand, e, elem_type);
				if (is_type_tuple(operand.type)) {
					is_constant = false;
					TypeTuple *tt = &operand.type->Tuple;
					bool tuple_fits = true;
					for_array(jj, tt->variables) {
						Operand oo = operand;
						oo.type = tt->variables[jj]->type;
						if (tuple_fits) {
							tuple_fits = check_compound_literal_elem_fits(c, &oo, elem_type, type, "element", context_name);
						}
						check_assignment(c, &oo, elem_type, context_name);
					}

					max += tt->variables.count-1;
					if (0 <= max_type_count && max_type_count <= max) {
						error(e, "Expansion reaches index %lld which goes out of bounds (>= %lld) for %.*s", cast(long long)max, cast(long long)max_type_count, LIT(context_name));
					}
				} else {
					check_compound_literal_elem_fits(c, &operand, elem_type, type, "element", context_name);
					check_assignment(c, &operand, elem_type, context_name);

					if (is_constant) {
						is_constant = check_is_operand_compound_lit_constant(c, &operand, elem_type);
					}
				}
			}
		}


		if (t->kind == Type_Array) {
			if (is_to_be_determined_array_count) {
				t->Array.count = max;
			} else if (cl->elems.count > 0 && cl->elems[0]->kind != Ast_FieldValue) {
				if (0 < max && max < t->Array.count) {
					error(node, "Expected %lld values for this array literal, got %lld", cast(long long)t->Array.count, cast(long long)max);
				}
			}
		} else if (t->kind == Type_SimdVector) {
			// the length laws cannot be applied until the literal has supplied the count
			if (is_to_be_determined_array_count) {
				t->SimdVector.count = max;
				if (max < 1 || !is_power_of_two(max)) {
					error(node, "Invalid length for #simd, expected a power of two length, got '%lld'", cast(long long)max);
				} else if (max > SIMD_ELEMENT_COUNT_MAX) {
					error(node, "#simd support a maximum element count of %d, got %lld", SIMD_ELEMENT_COUNT_MAX, cast(long long)max);
				}
			}
		} else if (t->kind == Type_Struct && t->Struct.soa_kind == StructSoa_FixedCapacityDynamic) {
			if (max > t->Struct.soa_count) {
				error(node, "Expected a maximum of %lld values for this #soa fixed capacity dynamic array, got %lld",
				      cast(long long)t->Struct.soa_count,
				      cast(long long)max);
			}
		} else if (t->kind == Type_Struct && t->Struct.soa_kind == StructSoa_Slice) {
			// NOTE(bill): An #soa slice literal is a slice of an #soa array of its elements, as a slice literal is of an array.
			if (max > 0) {
				cl->soa_backing = make_soa_struct_fixed(c, nullptr, nullptr, elem_type, max, nullptr);
			}
		} else if (t->kind == Type_Struct) {
			GB_ASSERT(t->Struct.soa_kind == StructSoa_Fixed);
			if (is_to_be_determined_array_count) {
				t->Struct.soa_count = cast(i32)max;
			} else if (cl->elems.count > 0 && cl->elems[0]->kind != Ast_FieldValue) {
				if (0 < max && max < t->Struct.soa_count) {
					error(node, "Expected %lld values for this #soa array literal, got %lld", cast(long long)t->Struct.soa_count, cast(long long)max);
				}
			}
		} else if (t->kind == Type_FixedCapacityDynamicArray) {
			if (max > t->FixedCapacityDynamicArray.capacity) {
				error(node, "Expected a maximum of %lld values for this fixed capacity dynamic array, got %lld",
				      cast(long long)t->FixedCapacityDynamicArray.capacity,
				      cast(long long)max);
			}
		}


		if (t->kind == Type_SimdVector) {
			if (!is_constant) {
				// error(node, "Expected all constant elements for a simd vector");
			}
		}


		if (t->kind == Type_DynamicArray) {
			if (check_for_dynamic_literals(c, node, cl)) {
				add_package_dependency(c, "runtime", "__dynamic_array_reserve");
				add_package_dependency(c, "runtime", "__dynamic_array_append");
			}
		}

		if (t->kind == Type_Matrix) {
			if (cl->elems.count > 0 && cl->elems[0]->kind != Ast_FieldValue) {
				if (0 < max && max < max_type_count) {
					error(node, "Expected %lld values for this matrix literal, got %lld", cast(long long)max_type_count, cast(long long)max);
				}
			}
		}

		cl->max_count = max;

		break;
	}

	case Type_EnumeratedArray:
	{
		Type *elem_type = t->EnumeratedArray.elem;
		Type *index_type = t->EnumeratedArray.index;
		String context_name = str_lit("enumerated array literal");
		i64 max_type_count = t->EnumeratedArray.count;

		gbString index_type_str = type_to_string(index_type);
		defer (gb_string_free(index_type_str));

		i64 total_lo = exact_value_to_i64(*t->EnumeratedArray.min_value);
		i64 total_hi = exact_value_to_i64(*t->EnumeratedArray.max_value);

		String total_lo_string = {};
		String total_hi_string = {};
		GB_ASSERT(is_type_enum(index_type));
		{
			Type *bt = base_type(index_type);
			GB_ASSERT(bt->kind == Type_Enum);
			for (Entity *f : bt->Enum.fields) {
				if (f->kind != Entity_Constant) {
					continue;
				}
				if (total_lo_string.len == 0 && compare_exact_values(Token_CmpEq, f->Constant.value, *t->EnumeratedArray.min_value)) {
					total_lo_string = f->token.string;
				}
				if (total_hi_string.len == 0 && compare_exact_values(Token_CmpEq, f->Constant.value, *t->EnumeratedArray.max_value)) {
					total_hi_string = f->token.string;
				}
				if (total_lo_string.len != 0 && total_hi_string.len != 0) {
					break;
				}
			}
		}

		i64 max = 0;

		Type *bet = base_type(elem_type);
		if (!elem_type_can_be_constant(bet)) {
			is_constant = false;
		}

		if (bet == t_invalid) {
			break;
		}
		bool is_partial = cl->tag && (cl->tag->BasicDirective.name.string == "partial");

		SeenMap seen = {}; // NOTE(bill): Multimap, Key: ExactValue
		defer (map_destroy(&seen));

		if (cl->elems.count > 0 && cl->elems[0]->kind == Ast_FieldValue) {
			RangeCache rc = range_cache_make(heap_allocator());
			defer (range_cache_destroy(&rc));

			for (Ast *elem : cl->elems) {
				if (elem->kind != Ast_FieldValue) {
					error(elem, "Mixture of 'field = value' and value elements in a literal is not allowed");
					continue;
				}
				ast_node(fv, FieldValue, elem);

				if (is_ast_range(fv->field)) {
					Token op = fv->field->BinaryExpr.op;

					Operand x = {};
					Operand y = {};
					bool ok = check_range(c, fv->field, false, &x, &y, nullptr, index_type);
					if (!ok) {
						continue;
					}
					if (x.mode != Addressing_Constant || !are_types_identical(x.type, index_type)) {
						error(x.expr, "Expected a constant enum of type '%s' as an array field", index_type_str);
						continue;
					}

					if (y.mode != Addressing_Constant || !are_types_identical(x.type, index_type)) {
						error(y.expr, "Expected a constant enum of type '%s' as an array field", index_type_str);
						continue;
					}

					i64 lo = exact_value_to_i64(x.value);
					i64 hi = exact_value_to_i64(y.value);
					i64 max_index = hi;
					if (op.kind == Token_RangeHalf) {
						hi -= 1;
					}

					bool new_range = range_cache_add_range(&rc, lo, hi);
					if (!new_range) {
						gbString lo_str = expr_to_string(x.expr);
						gbString hi_str = expr_to_string(y.expr);
						error(elem, "Overlapping field range index %s %.*s %s for %.*s", lo_str, LIT(op.string), hi_str, LIT(context_name));
						gb_string_free(hi_str);
						gb_string_free(lo_str);
						continue;
					}


					// NOTE(bill): These are sanity checks for invalid enum values
					if (max_type_count >= 0 && (lo < total_lo || lo > total_hi)) {
						gbString lo_str = expr_to_string(x.expr);
						error(elem, "Index %s is out of bounds (%.*s .. %.*s) for %.*s", lo_str, LIT(total_lo_string), LIT(total_hi_string), LIT(context_name));
						gb_string_free(lo_str);
						continue;
					}
					if (max_type_count >= 0 && (hi < 0 || hi > total_hi)) {
						gbString hi_str = expr_to_string(y.expr);
						error(elem, "Index %s is out of bounds (%.*s .. %.*s) for %.*s", hi_str, LIT(total_lo_string), LIT(total_hi_string), LIT(context_name));
						gb_string_free(hi_str);
						continue;
					}

					if (max < hi) {
						max = max_index;
					}

					Operand operand = {};
					check_expr_with_type_hint(c, &operand, fv->value, elem_type);
					check_compound_literal_elem_fits(c, &operand, elem_type, type, "element", context_name);
					check_assignment(c, &operand, elem_type, context_name);

					if (is_constant) {
						is_constant = check_is_operand_compound_lit_constant(c, &operand, elem_type);
					}

					TokenKind upper_op = Token_LtEq;
					if (op.kind == Token_RangeHalf) {
						upper_op = Token_Lt;
					}
					add_to_seen_map(c, &seen, upper_op, x, x, y);
				} else {
					Operand op_index = {};
					check_expr_with_type_hint(c, &op_index, fv->field, index_type);

					if (op_index.mode != Addressing_Constant || !are_types_identical(op_index.type, index_type)) {
						error(op_index.expr, "Expected a constant enum of type '%s' as an array field", index_type_str);
						continue;
					}

					i64 index = exact_value_to_i64(op_index.value);

					if (max_type_count >= 0 && (index < total_lo || index > total_hi)) {
						gbString idx_str = expr_to_string(op_index.expr);
						error(elem, "Index %s is out of bounds (%.*s .. %.*s) for %.*s", idx_str, LIT(total_lo_string), LIT(total_hi_string), LIT(context_name));
						gb_string_free(idx_str);
						continue;
					}

					bool new_index = range_cache_add_index(&rc, index);
					if (!new_index) {
						gbString idx_str = expr_to_string(op_index.expr);
						error(elem, "Duplicate field index %s for %.*s", idx_str, LIT(context_name));
						gb_string_free(idx_str);
						continue;
					}

					if (max < index+1) {
						max = index+1;
					}

					Operand operand = {};
					check_expr_with_type_hint(c, &operand, fv->value, elem_type);
					check_compound_literal_elem_fits(c, &operand, elem_type, type, "element", context_name);
					check_assignment(c, &operand, elem_type, context_name);

					if (is_constant) {
						is_constant = check_is_operand_compound_lit_constant(c, &operand, elem_type);
					}

					add_to_seen_map(c, &seen, op_index);
				}
			}

			cl->max_count = max;

		} else {
			isize index = 0;
			for (; index < cl->elems.count; index++) {
				Ast *e = cl->elems[index];
				if (e == nullptr) {
					error(node, "Invalid literal element");
					continue;
				}

				if (e->kind == Ast_FieldValue) {
					error(e, "Mixture of 'field = value' and value elements in a literal is not allowed");
					continue;
				}

				if (0 <= max_type_count && max_type_count <= index) {
					error(e, "Index %lld is out of bounds (>= %lld) for %.*s", cast(long long)index, cast(long long)max_type_count, LIT(context_name));
				}

				Operand operand = {};
				check_expr_with_type_hint(c, &operand, e, elem_type);
				check_compound_literal_elem_fits(c, &operand, elem_type, type, "element", context_name);
				check_assignment(c, &operand, elem_type, context_name);

				if (is_constant) {
					is_constant = check_is_operand_compound_lit_constant(c, &operand, elem_type);
				}
			}

			if (max < index) {
				max = index;
			}
		}

		bool was_error = false;
		if (cl->elems.count > 0 && cl->elems[0]->kind != Ast_FieldValue) {
			if (0 < max && max < t->EnumeratedArray.count) {
				error(node, "Expected %lld values for this enumerated array literal, got %lld", cast(long long)t->EnumeratedArray.count, cast(long long)max);
				was_error = true;
			} else {
				error(node, "Enumerated array literals must only have 'field = value' elements, bare elements are not allowed");
				was_error = true;
			}
		}

		// NOTE(bill): Check for missing cases when `#partial literal` is not present
		if (cl->elems.count > 0 && !was_error && !is_partial) {
			TEMPORARY_ALLOCATOR_GUARD();

			Type *et = base_type(index_type);
			GB_ASSERT(et->kind == Type_Enum);
			auto fields = et->Enum.fields;

			auto unhandled = array_make<Entity *>(temporary_allocator(), 0, fields.count);

			for (Entity *f : fields) {
				if (f->kind != Entity_Constant) {
					continue;
				}
				ExactValue v = f->Constant.value;
				uintptr hash = hash_exact_value(v);
				auto found = map_get(&seen, hash);
				if (!found) {
					array_add(&unhandled, f);
				}
			}

			if (unhandled.count > 0) {
				ERROR_BLOCK();

				if (unhandled.count == 1) {
					error_no_newline(node, "Unhandled enumerated array case: %.*s", LIT(unhandled[0]->token.string));
				} else {
					error(node, "Unhandled enumerated array cases:");
					for_array(i, unhandled) {
						Entity *f = unhandled[i];
						error_line("\t%.*s\n", LIT(f->token.string));
					}
				}

				if (!build_context.terse_errors) {
					error_line("\n");
					error_line("\tSuggestion: Was '#partial %s{...}' wanted?\n", type_to_string(type));
				}
			}
		}

		break;
	}

	case Type_Basic: {
		if (!is_type_any(t)) {
			if (cl->elems.count != 0) {
				gbString s = type_to_string(t);
				error(node, "Illegal compound literal, %s cannot be used as a compound literal with fields", s);
				gb_string_free(s);
				is_constant = false;
			}
			break;
		}
		if (cl->elems.count == 0) {
			break; // NOTE(bill): No need to init
		}
		{ // Checker values
			Type *field_types[2] = {t_rawptr, t_typeid};
			isize field_count = 2;
			if (cl->elems[0]->kind == Ast_FieldValue) {
				bool fields_visited[2] = {};

				for_array(i, cl->elems) {
					Ast *elem = cl->elems[i];
					if (elem->kind != Ast_FieldValue) {
						error(elem, "Mixture of 'field = value' and value elements in a 'any' literal is not allowed");
						continue;
					}
					ast_node(fv, FieldValue, elem);
					if (fv->field->kind != Ast_Ident) {
						gbString expr_str = expr_to_string(fv->field);
						error(elem, "Invalid field name '%s' in 'any' literal", expr_str);
						gb_string_free(expr_str);
						continue;
					}
					String name = fv->field->Ident.token.string;
					auto interned = fv->field->Ident.interned;

					Selection sel = lookup_field(type, interned, o->mode == Addressing_Type);
					if (sel.entity == nullptr) {
						error(elem, "Unknown field '%.*s' in 'any' literal", LIT(name));
						continue;
					}

					isize index = sel.index[0];

					if (fields_visited[index]) {
						error(elem, "Duplicate field '%.*s' in 'any' literal", LIT(name));
						continue;
					}

					fields_visited[index] = true;
					check_expr(c, o, fv->value);

					// NOTE(bill): 'any' literals can never be constant
					is_constant = false;

					check_assignment(c, o, field_types[index], str_lit("'any' literal"));
				}
			} else {
				for_array(index, cl->elems) {
					Ast *elem = cl->elems[index];
					if (elem->kind == Ast_FieldValue) {
						error(elem, "Mixture of 'field = value' and value elements in a 'any' literal is not allowed");
						continue;
					}


					check_expr(c, o, elem);
					if (index >= field_count) {
						error(o->expr, "Too many values in 'any' literal, expected %td", field_count);
						break;
					}

					// NOTE(bill): 'any' literals can never be constant
					is_constant = false;

					check_assignment(c, o, field_types[index], str_lit("'any' literal"));
				}
				if (cl->elems.count < field_count) {
					error(cl->close, "Too few values in 'any' literal, expected %td, got %td", field_count, cl->elems.count);
				}
			}
		}

		break;
	}

	case Type_Map: {
		if (cl->elems.count == 0) {
			break;
		}
		is_constant = false;
		{ // Checker values
			bool key_is_typeid = is_type_typeid(t->Map.key);
			bool value_is_typeid = is_type_typeid(t->Map.value);

			for (Ast *elem : cl->elems) {
				if (elem->kind != Ast_FieldValue) {
					error(elem, "Only 'field = value' elements are allowed in a map literal");
					continue;
				}
				ast_node(fv, FieldValue, elem);

				if (key_is_typeid) {
					check_expr_or_type(c, o, fv->field, t->Map.key);
				} else {
					check_expr_with_type_hint(c, o, fv->field, t->Map.key);
				}
				check_compound_literal_elem_fits(c, o, t->Map.key, type, "key", str_lit("map literal"));
				check_assignment(c, o, t->Map.key, str_lit("map literal"));
				if (o->mode == Addressing_Invalid) {
					continue;
				}

				if (value_is_typeid) {
					check_expr_or_type(c, o, fv->value, t->Map.value);
				} else {
					check_expr_with_type_hint(c, o, fv->value, t->Map.value);
				}
				check_compound_literal_elem_fits(c, o, t->Map.value, type, "value", str_lit("map literal"));
				check_assignment(c, o, t->Map.value, str_lit("map literal"));
			}
		}

		if (check_for_dynamic_literals(c, node, cl)) {
			add_map_reserve_dependencies(c);
			add_map_set_dependencies(c);
		}
		break;
	}

	case Type_BitSet: {
		if (cl->elems.count == 0) {
			break; // NOTE(bill): No need to init
		}
		Type *et = base_type(t->BitSet.elem);
		isize field_count = 0;
		if (et != nullptr && et->kind == Type_Enum) {
			field_count = et->Enum.fields.count;
		}

		for (Ast *elem : cl->elems) {
			if (elem->kind == Ast_FieldValue) {
				error(elem, "'field = value' in a bit_set literal is not allowed");
				is_constant = false;
				continue;
			}

			check_expr_with_type_hint(c, o, elem, et);

			if (is_constant) {
				is_constant = o->mode == Addressing_Constant;
			}

			if (elem->kind == Ast_BinaryExpr) {
				switch (elem->BinaryExpr.op.kind) {
				case Token_Or:
					{
						gbString x = expr_to_string(elem->BinaryExpr.left);
						gbString y = expr_to_string(elem->BinaryExpr.right);
						gbString e = expr_to_string(elem);
						error(elem, "Was the following intended? '%s, %s'; if not, surround the expression with parentheses '(%s)'", x, y, e);
						gb_string_free(e);
						gb_string_free(y);
						gb_string_free(x);
					}
					break;
				}
			}

			check_assignment(c, o, t->BitSet.elem, str_lit("bit_set literal"));
			if (o->mode == Addressing_Constant) {
				i64 lower = t->BitSet.lower;
				i64 upper = t->BitSet.upper;
				i64 v = exact_value_to_i64(o->value);
				if (lower <= v && v <= upper) {
					// okay
				} else {
					gbString s = expr_to_string(o->expr);
					error(elem, "Bit field value out of bounds, %s (%lld) not in the range %lld .. %lld", s, cast(long long)v, cast(long long)lower, cast(long long)upper);
					gb_string_free(s);
					continue;
				}
			}
		}
		break;
	}
	case Type_BitField: {
		if (cl->elems.count == 0) {
			break; // NOTE(bill): No need to init
		}
		// is_constant = false;
		if (cl->elems[0]->kind != Ast_FieldValue) {
			gbString type_str = type_to_string(type);
			error(node, "%s ('bit_field') compound literals are only allowed to contain 'field = value' elements", type_str);
			gb_string_free(type_str);
		} else {
			check_compound_literal_field_values(c, cl->elems, o, type, is_constant);
		}
		break;
	}


	default: {
		if (cl->elems.count == 0) {
			break; // NOTE(bill): No need to init
		}

		gbString str = type_to_string(type);
		error(node, "Invalid compound literal type '%s'", str);
		gb_string_free(str);
		return kind;
	}
	}

	if (is_constant) {
		o->mode = Addressing_Constant;

		if (is_type_bit_set(type)) {
			// NOTE(bill): Encode as an integer

			Type *bt = base_type(type);
			BigInt bits = {};
			BigInt one = {};
			big_int_from_u64(&one, 1);

			for (Ast *e : cl->elems) {
				GB_ASSERT(e->kind != Ast_FieldValue);

				TypeAndValue tav = type_and_value_of_expr(e);
				if (tav.mode != Addressing_Constant) {
					continue;
				}
				if (tav.value.kind != ExactValue_Integer) {
					continue;
				}
				i64 v = big_int_to_i64(&tav.value.value_integer);
				i64 lower = bt->BitSet.lower;
				u64 index = cast(u64)(v-lower);
				BigInt bit = {};
				big_int_from_u64(&bit, index);
				big_int_shl(&bit, &one, &bit);
				big_int_or(&bits, &bits, &bit);
			}
			o->value.kind = ExactValue_Integer;
			o->value.value_integer = bits;
		} else if (is_type_constant_type(type) && cl->elems.count == 0) {
			ExactValue value = exact_value_compound(node);
			Type *bt = core_type(type);
			if (bt->kind == Type_Basic) {
				if (bt->Basic.flags & BasicFlag_Boolean) {
					value = exact_value_bool(false);
				} else if (bt->Basic.flags & BasicFlag_Integer) {
					value = exact_value_i64(0);
				} else if (bt->Basic.flags & BasicFlag_Unsigned) {
					value = exact_value_i64(0);
				} else if (bt->Basic.flags & BasicFlag_Float) {
					value = exact_value_float(0);
				} else if (bt->Basic.flags & BasicFlag_Complex) {
					value = exact_value_complex(0, 0);
				} else if (bt->Basic.flags & BasicFlag_Quaternion) {
					value = exact_value_quaternion(0, 0, 0, 0);
				} else if (bt->Basic.flags & BasicFlag_Pointer) {
					value = exact_value_pointer(0);
				} else if (bt->Basic.flags & BasicFlag_String) {
					String empty_string = {};
					value = exact_value_string(empty_string);
				} else if (bt->Basic.flags & BasicFlag_Rune) {
					value = exact_value_i64(0);
				}
			}

			o->value = value;
		} else {
			o->value = exact_value_compound(node);
		}
	} else {
		o->mode = Addressing_Value;
	}
	o->type = type;
	return kind;
}

// type info for a union type assertion is read only by the panic of the single-value form
gb_internal void add_type_info_for_union_type_assertion(CheckerContext *c, Ast *node, Type *union_type, Type *variant) {
	if (node->TypeAssertion.optional_ok || (c->state_flags & StateFlag_no_type_assert) != 0) {
		return;
	}
	if (build_context.no_type_assert) {
		AstFile *f = node->file();
		if (f == nullptr || (f->feature_flags & OptInFeatureFlag_ForceTypeAssert) == 0) {
			return;
		}
	}
	add_type_info_type(c, union_type);
	add_type_info_type(c, variant);
}

gb_internal ExprKind check_type_assertion(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ExprKind kind = Expr_Expr;
	ast_node(ta, TypeAssertion, node);
	check_expr(c, o, ta->expr);
	node->viral_state_flags |= ta->expr->viral_state_flags;

	if (o->mode == Addressing_Invalid) {
		o->expr = node;
		return kind;
	}
	if (o->mode == Addressing_Constant) {
		gbString expr_str = expr_to_string(o->expr);
		error(o->expr, "A type assertion cannot be applied to a constant expression: '%s'", expr_str);
		gb_string_free(expr_str);
		o->mode = Addressing_Invalid;
		o->expr = node;
		return kind;
	}

	if (is_type_untyped(o->type)) {
		gbString expr_str = expr_to_string(o->expr);
		error(o->expr, "A type assertion cannot be applied to an untyped expression: '%s'", expr_str);
		gb_string_free(expr_str);
		o->mode = Addressing_Invalid;
		o->expr = node;
		return kind;
	}

	Type *src = type_deref(o->type);
	Type *bsrc = base_type(src);
	if (bsrc->kind == Type_Union) {
		wait_for_record_signal(&bsrc->Union.variants_wait_signal, &bsrc->Union.checking_thread);
	}


	if (ta->type != nullptr && ta->type->kind == Ast_UnaryExpr && ta->type->UnaryExpr.op.kind == Token_Question) {
		if (!is_type_union(src)) {
			gbString str = type_to_string(o->type);
			error(o->expr, "Type assertions with .? can only operate on unions, got %s", str);
			gb_string_free(str);
			o->mode = Addressing_Invalid;
			o->expr = node;
			return kind;
		}

		if (bsrc->Union.variants.count != 1 && type_hint != nullptr) {
			bool allowed = false;
			for (Type *vt : bsrc->Union.variants) {
				if (are_types_identical(vt, type_hint)) {
					allowed = true;
					add_type_info_for_union_type_assertion(c, node, o->type, vt);
					break;
				}
			}
			if (allowed) {
				o->type = type_hint;
				o->mode = Addressing_OptionalOk;
				goto end;
			}
		}

		if (bsrc->Union.variants.count != 1) {
			error(o->expr, "Type assertions with .? can only operate on unions with 1 variant, got %lld", cast(long long)bsrc->Union.variants.count);
			o->mode = Addressing_Invalid;
			o->expr = node;
			return kind;
		}

		add_type_info_for_union_type_assertion(c, node, o->type, bsrc->Union.variants[0]);

		o->type = bsrc->Union.variants[0];
		o->mode = Addressing_OptionalOk;
	} else {
		Type *t = check_type(c, ta->type);
		Type *dst = t;

		if (is_type_union(src)) {
			bool ok = false;
			for (Type *vt : bsrc->Union.variants) {
				if (are_types_identical(vt, dst)) {
					ok = true;
					break;
				}
			}

			if (!ok) {
				Type *vt = type_info_variant_shim_type(bsrc, dst);
				if (vt != nullptr) {
					gbString type_str = expr_to_string(ta->type);
					warning(ta->type, "'.(%s)' on 'runtime.Type_Info.variant' is deprecated as it now holds pointers; use '.(^%s)'", type_str, type_str);
					gb_string_free(type_str);

					add_type_info_for_union_type_assertion(c, node, o->type, vt);

					o->type = t;
					o->mode = Addressing_OptionalOk;
					goto end;
				}

				gbString expr_str = expr_to_string(o->expr);
				gbString dst_type_str = type_to_string(t);
				defer (gb_string_free(expr_str));
				defer (gb_string_free(dst_type_str));
				if (bsrc->Union.variants.count == 0) {
					error(o->expr, "Cannot type assert '%s' to '%s' as this is an empty union", expr_str, dst_type_str);
				} else {
					error(o->expr, "Cannot type assert '%s' to '%s' as it is not a variant of that union", expr_str, dst_type_str);
				}
				o->mode = Addressing_Invalid;
				o->expr = node;
				return kind;
			}

			add_type_info_for_union_type_assertion(c, node, o->type, t);

			o->type = t;
			o->mode = Addressing_OptionalOk;
		} else if (is_type_any(src)) {
			o->type = t;
			o->mode = Addressing_OptionalOk;

			add_type_info_type(c, o->type);
			add_type_info_type(c, t);
		} else {
			gbString str = type_to_string(o->type);
			error(o->expr, "Type assertions can only operate on unions and 'any', got %s", str);
			gb_string_free(str);
			o->mode = Addressing_Invalid;
			o->expr = node;
			return kind;
		}
	}

end:;

	if ((c->state_flags & StateFlag_no_type_assert) == 0) {
		bool has_context = true;
		if (c->proc_name.len == 0 && c->curr_proc_sig == nullptr) {
			has_context = false;
		} else if ((c->scope->flags & ScopeFlag_ContextDefined) == 0) {
			has_context = false;
		}

		if (has_context) {
			add_package_dependency(c, "runtime", "type_assertion_check_with_context");
			add_package_dependency(c, "runtime", "type_assertion_check2_with_context");
		} else {
			add_package_dependency(c, "runtime", "type_assertion_check_contextless");
			add_package_dependency(c, "runtime", "type_assertion_check2_contextless");
		}
	}
	return kind;
}

gb_internal ExprKind check_selector_call_expr(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ast_node(se, SelectorCallExpr, node);
	// IMPORTANT NOTE(bill, 2020-05-22): This is a complete hack to get a shorthand which is extremely useful for vtables
	// COM APIs is a great example of where this kind of thing is extremely useful
	// General idea:
	//
	//     x->y(123)  ==  x.y(x, 123)
	//
	// How this has been implemented at the moment is quite hacky but it's done so to reduce need for huge backend changes
	// Just regenerating a new AST aids things
	//
	// TODO(bill): Is this a good hack or not?
	//
	// NOTE(bill, 2020-05-22): I'm going to regret this decision, ain't I?


	if (se->modified_call) {
		// Prevent double evaluation
		o->expr  = node;
		o->type  = node->tav.type;
		o->value = node->tav.value();
		o->mode  = node->tav.mode;
		return Expr_Expr;
	}

	bool allow_arrow_right_selector_expr;
	allow_arrow_right_selector_expr = c->allow_arrow_right_selector_expr;
	c->allow_arrow_right_selector_expr = true;
	Operand x = {};
	ExprKind kind = check_expr_base(c, &x, se->expr, nullptr);
	c->allow_arrow_right_selector_expr = allow_arrow_right_selector_expr;

	if (x.mode == Addressing_Invalid || (x.type == t_invalid && x.mode != Addressing_ProcGroup)) {
		o->mode = Addressing_Invalid;
		o->type = t_invalid;
		o->expr = node;
		return kind;
	}
	if (!is_type_proc(x.type) && x.mode != Addressing_ProcGroup) {
		gbString type_str = type_to_string(x.type);
		error(se->call, "Selector call expressions expect a procedure type for the call, got '%s'", type_str);
		gb_string_free(type_str);

		o->mode = Addressing_Invalid;
		o->type = t_invalid;
		o->expr = node;
		return Expr_Stmt;
	}

	ast_node(ce, CallExpr, se->call);

	GB_ASSERT(x.expr->kind == Ast_SelectorExpr);

	Ast *first_arg = x.expr->SelectorExpr.expr;
	GB_ASSERT(first_arg != nullptr);

	Entity *e = entity_of_node(se->expr);
	if (!(e != nullptr && (e->kind == Entity_Procedure || e->kind == Entity_ProcGroup))) {
		first_arg->state_flags |= StateFlag_SelectorCallExpr;
	}

	if (e->kind != Entity_ProcGroup) {
		Type *pt = base_type(x.type);
		GB_ASSERT_MSG(pt->kind == Type_Proc, "%.*s %.*s %s", LIT(e->token.string), LIT(entity_strings[e->kind]), type_to_string(x.type));
		Type *first_type = nullptr;
		String first_arg_name = {};
		if (pt->Proc.param_count > 0) {
			Entity *f = pt->Proc.params->Tuple.variables[0];
			first_type = f->type;
			first_arg_name = f->token.string;
		}
		if (first_arg_name.len == 0) {
			first_arg_name = str_lit("_");
		}

		if (first_type == nullptr) {
			error(se->call, "Selector call expressions expect a procedure type for the call with at least 1 parameter");
			o->mode = Addressing_Invalid;
			o->type = t_invalid;
			o->expr = node;
			return Expr_Stmt;
		}

		Operand y = {};
		y.mode = first_arg->tav.mode;
		y.type = first_arg->tav.type;
		y.value = first_arg->tav.value();

		if (check_is_assignable_to(c, &y, first_type)) {
			// Do nothing, it's valid
		} else {
			Operand z = y;
			z.type = type_deref(y.type);
			if (check_is_assignable_to(c, &z, first_type)) {
				// NOTE(bill): AST GENERATION HACK!
				Token op = {Token_Pointer};
				first_arg = ast_deref_expr(first_arg->file(), first_arg, op);
			} else if (y.mode == Addressing_Variable) {
				Operand w = y;
				w.type = alloc_type_pointer(y.type);
				if (check_is_assignable_to(c, &w, first_type)) {
					// NOTE(bill): AST GENERATION HACK!
					Token op = {Token_And};
					first_arg = ast_unary_expr(first_arg->file(), op, first_arg);
				}
			}
		}

		if (ce->args.count > 0) {
			bool fail = false;
			bool first_is_field_value = (ce->args[0]->kind == Ast_FieldValue);
			for (Ast *arg : ce->args) {
				bool mix = false;
				if (first_is_field_value) {
					mix = arg->kind != Ast_FieldValue;
				} else {
					mix = arg->kind == Ast_FieldValue;
				}
				if (mix) {
					fail = true;
					break;
				}
			}
		}
	}

	auto modified_args = permanent_slice_make<Ast *>(ce->args.count+1);
	modified_args[0] = first_arg;
	slice_copy(&modified_args, ce->args, 1);
	ce->args = modified_args;
	se->modified_call = true;

	allow_arrow_right_selector_expr = c->allow_arrow_right_selector_expr;
	c->allow_arrow_right_selector_expr = true;
	check_expr_base(c, o, se->call, type_hint);
	c->allow_arrow_right_selector_expr = allow_arrow_right_selector_expr;

	o->expr = node;
	return Expr_Expr;
}


gb_internal ExprKind check_index_expr(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ExprKind kind = Expr_Expr;
	ast_node(ie, IndexExpr, node);
	check_expr(c, o, ie->expr);
	node->viral_state_flags |= ie->expr->viral_state_flags;
	if (o->mode == Addressing_Invalid) {
		o->expr = node;
		return kind;
	}

	Type *t = base_type(type_deref(o->type));
	bool is_ptr = is_type_pointer(o->type);
	bool is_const = o->mode == Addressing_Constant;

	if (is_type_map(t)) {
		Operand key = {};
		if (is_type_typeid(t->Map.key)) {
			check_expr_or_type(c, &key, ie->index, t->Map.key);
		} else {
			check_expr_with_type_hint(c, &key, ie->index, t->Map.key);
		}
		check_assignment(c, &key, t->Map.key, str_lit("map index"));
		// if (key.mode == Addressing_Invalid) {
		// 	o->mode = Addressing_Invalid;
		// 	o->expr = node;
		// 	return kind;
		// }
		o->mode = Addressing_MapIndex;
		o->type = t->Map.value;
		o->expr = node;

		add_map_get_dependencies(c);
		add_map_set_dependencies(c);
		return Expr_Expr;
	}

	i64 max_count = -1;
	bool valid = check_set_index_data(o, t, is_ptr, &max_count);

	if (is_const) {
		if (is_type_array(t)) {
			// Okay
		} else if (is_type_slice(t)) {
			// Okay
		} else if (is_type_enumerated_array(t)) {
			// Okay
		} else if (is_type_fixed_capacity_dynamic_array(t)) {
			// Okay
		} else if (is_type_string(t)) {
			// Okay
		} else if (is_type_matrix(t)) {
			// Okay
		} else if (is_type_soa_struct(t) && t->Struct.soa_kind != StructSoa_Dynamic) {
			// Okay
		} else {
			valid = false;
		}
	}

	if (!valid) {
		ERROR_BLOCK();

		gbString str = expr_to_string(o->expr);
		gbString type_str = type_to_string(o->type);
		defer (gb_string_free(str));
		defer (gb_string_free(type_str));
		if (is_const) {
			error(o->expr, "Cannot index constant '%s' of type '%s'", str, type_str);
		} else {
			error(o->expr, "Cannot index '%s' of type '%s'", str, type_str);
		}
		if (is_type_simd_vector(o->type)) {
			error_line("\tSuggestion: Use 'simd.extract' or 'simd.replace' instead depending on the situation\n");
		}

		o->mode = Addressing_Invalid;
		o->expr = node;
		return kind;
	}

	if (ie->index == nullptr) {
		gbString str = expr_to_string(o->expr);
		error(o->expr, "Missing index for '%s'", str);
		gb_string_free(str);
		o->mode = Addressing_Invalid;
		o->expr = node;
		return kind;
	}

	Type *index_type_hint = nullptr;
	if (is_type_enumerated_array(t)) {
		Type *bt = base_type(t);
		GB_ASSERT(bt->kind == Type_EnumeratedArray);
		index_type_hint = bt->EnumeratedArray.index;
	}

	i64 index = 0;
	bool ok = check_index_value(c, o, t, false, ie->index, max_count, &index, index_type_hint);
	if (is_const) {
		if (index < 0) {
			ERROR_BLOCK();
			gbString str = expr_to_string(o->expr);
			error(o->expr, "Cannot index a constant '%s' with a variable index", str);
			if (!build_context.terse_errors) {
				error_line("\tSuggestion: store the constant into a variable or index it with a constant index\n");
			}
			gb_string_free(str);
			o->mode = Addressing_Invalid;
			o->expr = node;
			return kind;
		} else if (ok && is_type_slice(t) && o->value.kind == ExactValue_String && type_size_of(o->type) != 1) {
			// NOTE: an element of a '#load'ed slice wider than a byte is not folded into a
			// constant, it is read from the loaded data instead
			o->mode = Addressing_Value;
		} else if (ok && !is_type_matrix(t)) {
			TypeAndValue tav = type_and_value_of_expr(ie->expr);
			ExactValue value = tav.value;
			o->mode = Addressing_Constant;
			bool success = false;
			bool finish = false;
			o->value = get_constant_field_single(c, value, cast(i32)index, &success, &finish);
			if (!success) {
				ERROR_BLOCK();
				gbString str = expr_to_string(o->expr);
				error(o->expr, "Cannot index a constant '%s' with index %lld", str, cast(long long)index);
				if (!build_context.terse_errors) {
					error_line("\tSuggestion: store the constant into a variable in order to index it with a variable index\n");
				}
				gb_string_free(str);
				o->mode = Addressing_Invalid;
				o->expr = node;
				return kind;
			}
			o->value = constant_zero_value_if_omitted(o->value, o->type, node);
		}
	}

	if (type_hint != nullptr && is_type_matrix(t)) {
		// TODO(bill): allow matrix columns to be assignable to other types which are the same internally
		// if a type hint exists
	}
	return kind;
}

gb_internal ExprKind check_slice_expr(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ExprKind kind = Expr_Stmt;
	ast_node(se, SliceExpr, node);
	check_expr(c, o, se->expr);
	node->viral_state_flags |= se->expr->viral_state_flags;

	if (o->mode == Addressing_Invalid) {
		o->mode = Addressing_Invalid;
		o->expr = node;
		return kind;
	}

	bool valid = false;
	i64 max_count = -1;
	Type *t = base_type(type_deref(o->type));
	switch (t->kind) {
	case Type_Basic:
		if (t->Basic.kind == Basic_string || t->Basic.kind == Basic_UntypedString) {
			valid = true;
			if (o->mode == Addressing_Constant) {
				GB_ASSERT(o->value.kind == ExactValue_String);
				max_count = o->value.value_string.len;
			}
			o->type = type_deref(o->type);
		} else if (t->Basic.kind == Basic_string16) {
			valid = true;
			if (o->mode == Addressing_Constant) {
				GB_ASSERT(o->value.kind == ExactValue_String16);
				max_count = o->value.value_string16.len;
			}
			o->type = type_deref(o->type);
		}
		break;

	case Type_Array:
		valid = true;
		max_count = t->Array.count;
		if (is_type_soa_pointer(o->type)) {
			// #soa element pointer; the pointed element is scattered like soa[i] itself,
			// so it can't be sliced through the ptr (nor directly -> soa[i][:] is also rejected below)
			gbString str = expr_to_string(node);
			error(node, "Cannot slice '%s' through an #soa pointer, element is not contiguous in memory", str);
			gb_string_free(str);
			o->mode = Addressing_Invalid;
			o->expr = node;
			return kind;
		}
		if (o->mode != Addressing_Variable && !is_type_pointer(o->type)) {
			gbString str = expr_to_string(node);
			error(node, "Cannot slice array '%s', value is not addressable", str);
			gb_string_free(str);
			o->mode = Addressing_Invalid;
			o->expr = node;
			return kind;
		}
		if (analysis_in_use(AnalysisFlag_Atomic) && !is_type_pointer(o->type)) {
			if (Entity *e = check_atomic_location(node->SliceExpr.expr)) {
				per_thread_array_add(&c->info->checked_addresses_queue, CheckedAddress{node, e});
			}
		}
		o->type = alloc_type_slice(t->Array.elem);
		break;

	case Type_MultiPointer:
		valid = true;
		o->type = type_deref(o->type);
		break;

	case Type_Slice:
		valid = true;
		o->type = type_deref(o->type);
		break;

	case Type_DynamicArray:
		valid = true;
		o->type = alloc_type_slice(t->DynamicArray.elem);
		break;

	case Type_FixedCapacityDynamicArray:
		valid = true;
		if (o->mode != Addressing_Variable && !is_type_pointer(o->type)) {
			gbString str = expr_to_string(node);
			error(node, "Cannot slice a fixed capacity dynamic array '%s', value is not addressable", str);
			gb_string_free(str);
			o->mode = Addressing_Invalid;
			o->expr = node;
			return kind;
		}
		o->type = alloc_type_slice(t->FixedCapacityDynamicArray.elem);
		break;

	case Type_Struct:
		if (is_type_soa_struct(t)) {
			valid = true;
			if (t->Struct.soa_kind == StructSoa_Fixed) {
				max_count = t->Struct.soa_count;
			}
			if (soa_has_inline_fields(t)) {
				if (o->mode != Addressing_Variable && !is_type_pointer(o->type)) {
					gbString str = expr_to_string(node);
					error(node, "Cannot slice #soa array '%s', value is not addressable", str);
					gb_string_free(str);
					o->mode = Addressing_Invalid;
					o->expr = node;
					return kind;
				}
			}
			o->type = make_soa_struct_slice(c, nullptr, nullptr, t->Struct.soa_elem);
		}
		break;

	case Type_EnumeratedArray:
		{
			ERROR_BLOCK();

			gbString str = expr_to_string(o->expr);
			gbString type_str = type_to_string(o->type);
			error(o->expr, "Cannot slice '%s' of type '%s', as enumerated arrays cannot be sliced", str, type_str);

			error_line("\tSuggestion: Slicing an enumerated array does not make much sense, but if you need such a construct, use 'slice.enumerated_array'\n");

			gb_string_free(type_str);
			gb_string_free(str);
			o->mode = Addressing_Invalid;
			o->expr = node;
			return kind;
		}
		break;
	}

	if (!valid) {
		gbString str = expr_to_string(o->expr);
		gbString type_str = type_to_string(o->type);
		error(o->expr, "Cannot slice '%s' of type '%s'", str, type_str);
		gb_string_free(type_str);
		gb_string_free(str);
		o->mode = Addressing_Invalid;
		o->expr = node;
		return kind;
	}

	if (se->low == nullptr && se->high != nullptr) {
		// It is okay to continue as it will assume the 1st index is zero
	}

	i64 indices[2] = {};
	Ast *nodes[2] = {se->low, se->high};
	for (isize i = 0; i < gb_count_of(nodes); i++) {
		i64 index = max_count;
		if (nodes[i] != nullptr) {
			i64 capacity = -1;
			if (max_count >= 0) {
				capacity = max_count;
			}
			i64 j = 0;
			if (check_index_value(c, o, t, true, nodes[i], capacity, &j)) {
				index = j;
			}

			node->viral_state_flags |= nodes[i]->viral_state_flags;
		} else if (i == 0) {
			index = 0;
		}
		indices[i] = index;
	}

	bool invalid_indices = false;
	for (isize i = 0; i < gb_count_of(indices); i++) {
		i64 a = indices[i];
		for (isize j = i+1; j < gb_count_of(indices); j++) {
			i64 b = indices[j];
			if (a > b && b >= 0) {
				error(se->close, "Invalid slice indices: [%lld > %lld]", cast(long long)a, cast(long long)b);
				invalid_indices = true;
			}
		}
	}

	if (max_count < 0)  {
		if (o->mode == Addressing_Constant) {
			gbString s = expr_to_string(se->expr);
			error(se->expr, "Cannot slice constant value '%s'", s);
			gb_string_free(s);
		}
	}

	if (t->kind == Type_MultiPointer && se->high != nullptr) {
		/*
			x[:]   -> [^]T
			x[i:]  -> [^]T
			x[:n]  -> []T
			x[i:n] -> []T
		*/
		o->type = alloc_type_slice(t->MultiPointer.elem);
	}


	o->mode = Addressing_Value;

	if (is_type_string(t) && max_count >= 0 && !invalid_indices) {
		bool all_constant = true;
		for (isize i = 0; i < gb_count_of(nodes); i++) {
			if (nodes[i] != nullptr) {
				TypeAndValue tav = type_and_value_of_expr(nodes[i]);
				if (tav.mode != Addressing_Constant) {
					all_constant = false;
					break;
				}
			}
		}
		if (!all_constant) {
			ERROR_BLOCK();
			gbString str = expr_to_string(o->expr);
			error(o->expr, "Cannot slice '%s' with non-constant indices", str);
			if (!build_context.terse_errors) {
				error_line("\tSuggestion: store the constant into a variable in order to index it with a variable index\n");
			}
			gb_string_free(str);
			o->mode = Addressing_Value; // NOTE(bill): Keep subsequent values going without erring
			o->expr = node;
			return kind;
		}
		o->mode = Addressing_Constant;
		o->type = t;

		if (o->value.kind == ExactValue_String16) {
			String16 s = o->value.value_string16;

			o->value = exact_value_string16(substring(s, cast(isize)indices[0], cast(isize)indices[1]));
		} else {
			String s = {};
			if (o->value.kind == ExactValue_String) {
				s = o->value.value_string;
			}

			o->value = exact_value_string(substring(s, cast(isize)indices[0], cast(isize)indices[1]));
		}
	}
	return kind;
}

gb_internal ExprKind check_expr_base_internal(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	u32 prev_state_flags = c->state_flags;
	defer (c->state_flags = prev_state_flags);
	if (node->state_flags != 0) {
		u32 in = node->state_flags;
		u32 out = c->state_flags;

		if (in & StateFlag_no_bounds_check) {
			out |= StateFlag_no_bounds_check;
			out &= ~StateFlag_bounds_check;
		} else if (in & StateFlag_bounds_check) {
			out |= StateFlag_bounds_check;
			out &= ~StateFlag_no_bounds_check;
		}

		if (in & StateFlag_no_type_assert) {
			out |= StateFlag_no_type_assert;
			out &= ~StateFlag_type_assert;
		} else if (in & StateFlag_type_assert) {
			out |= StateFlag_type_assert;
			out &= ~StateFlag_no_type_assert;
		}

		c->state_flags = out;
	}

	ExprKind kind = Expr_Stmt;

	o->mode = Addressing_Invalid;
	o->type = t_invalid;
	o->value = {ExactValue_Invalid};

	switch (node->kind) {
	default:
		return kind;

	case_ast_node(be, BadExpr, node)
		return kind;
	case_end;

	case_ast_node(ht, HelperType, node);
		Type *type = check_type(c, ht->type);
		if (type != nullptr && type != t_invalid) {
			o->mode = Addressing_Type;
			o->type = type;
		}
		o->expr = node;
		return kind;
	case_end;

	case_ast_node(at, AsmTemplate, node);
		error(node, "'asm' templates must either be defined as a declaration or within a procedure call directly");
		o->mode = Addressing_NoValue;
		o->type = nullptr;
		o->expr = node;
		return kind;
	case_end;

	case_ast_node(i, Implicit, node);
		switch (i->kind) {
		case Token_context:
			{
				if (c->proc_name.len == 0 && c->curr_proc_sig == nullptr) {
					error(node, "'context' is only allowed within procedures");
					return kind;
				}
				if (unparen_expr(c->assignment_lhs_hint) == node) {
					c->scope->flags |= ScopeFlag_ContextDefined;
				}

				if ((c->scope->flags & ScopeFlag_ContextDefined) == 0) {
					error(node, "'context' has not been defined within this scope");
					// Continue with value
				}

				init_core_context(c->checker);
				o->mode = Addressing_Context;
				o->type = t_context;
			}
			break;

		default:
			error(node, "Illegal implicit name '%.*s'", LIT(i->string));
			return kind;
		}
	case_end;

	case_ast_node(i, Ident, node);
		check_ident(c, o, node, nullptr, type_hint, false);
		{
			Entity *entity = node->Ident.entity;
			if (entity != nullptr && entity->kind == Entity_Label) {
				String name = entity->token.string;
				error(node, "'%.*s' is a label and cannot be used as an expression", LIT(name));
				o->mode = Addressing_Invalid;
			}
		}
	case_end;

	case_ast_node(u, Uninit, node);
		o->mode = Addressing_Value;
		o->type = t_untyped_uninit;
		error(node, "Global variables will always be zeroed if left unassigned, --- is disallowed");
	case_end;


	case_ast_node(bl, BasicLit, node);
		Type *t = t_invalid;
		switch (node->tav.value().kind) {
		case ExactValue_String:     t = t_untyped_string;     break;
		case ExactValue_String16:   t = t_string16;           break; // TODO(bill): determine this correctly
		case ExactValue_Float:      t = t_untyped_float;      break;
		case ExactValue_Rational:   t = t_untyped_float;      break; // exact decimal float literal
		case ExactValue_Complex:    t = t_untyped_complex;    break;
		case ExactValue_Quaternion: t = t_untyped_quaternion; break;
		case ExactValue_Integer:
			t = t_untyped_integer;
			if (bl->token.kind == Token_Rune) {
				t = t_untyped_rune;
			} else if (string_contains_char(bl->token.string, '.')) {
				// NOTE(bill): A floating-point literal whose value happens to be an integer (e.g. `98765.0e309`) keeps
				// its exact value as an integer, but still defaults to untyped float because it was written in floating-point form.
				t = t_untyped_float;
			}
			break;
		default:
			GB_PANIC("Unhandled value type for basic literal");
			break;
		}

		o->mode  = Addressing_Constant;
		o->type  = t;
		o->value = node->tav.value();
	case_end;

	case_ast_node(bd, BasicDirective, node);
		kind = check_basic_directive_expr(c, o, node, type_hint);
	case_end;

	case_ast_node(pg, ProcGroup, node);
		error(node, "Illegal use of a procedure group");
		o->mode = Addressing_Invalid;
	case_end;

	case_ast_node(ag, AsmGroup, node);
		error(node, "Illegal use of a asm group");
		o->mode = Addressing_Invalid;
	case_end;


	case_ast_node(pl, ProcLit, node);
		CheckerContext ctx = *c;

		DeclInfo *decl = nullptr;
		Type *type = alloc_type(Type_Proc);
		check_open_scope(&ctx, pl->type);
		{
			poly_dep_capture_unreplayable(c);
			decl = make_decl_info(ctx.scope, ctx.decl);
			init_decl_info_proc(decl, node);
			if (c->in_proc_sig) {
				decl->proc->enclosing_signature = c->curr_proc_sig;
			}
			ctx.decl = decl;
			defer (ctx.decl = ctx.decl->parent);

			if (pl->tags != 0) {
				error(node, "A procedure literal cannot have tags");
				pl->tags = 0; // TODO(bill): Should I zero this?!
			}

			check_procedure_type(&ctx, type, pl->type);
			if (!is_type_proc(type)) {
				gbString str = expr_to_string(node);
				error(node, "Invalid procedure literal '%s'", str);
				gb_string_free(str);
				check_close_scope(&ctx);
				return kind;
			}

			if (pl->body == nullptr) {
				error(node, "A procedure literal must have a body");
				return kind;
			}

			pl->decl = decl;
			bool declares_polymorphic_params = pl->type->kind == Ast_ProcType && pl->type->ProcType.generic;
			if (!type->Proc.is_polymorphic || (declares_polymorphic_params && !c->in_proc_sig)) {
				check_procedure_later(ctx.checker, ctx.file, empty_token, decl, type, pl->body, pl->tags);
			}
		}
		check_close_scope(&ctx);

		o->mode = Addressing_Value;
		o->type = type;
		o->value = exact_value_procedure(node);
	case_end;

	case_ast_node(te, TernaryIfExpr, node);
		kind = check_ternary_if_expr(c, o, node, type_hint);
	case_end;

	case_ast_node(te, TernaryWhenExpr, node);
		kind = check_ternary_when_expr(c, o, node, type_hint);
	case_end;

	case_ast_node(oe, OrElseExpr, node);
		kind = check_or_else_expr(c, o, node, type_hint);
		node->viral_state_flags |= oe->x->viral_state_flags;
		node->viral_state_flags |= oe->y->viral_state_flags;
		return kind;
	case_end;

	case_ast_node(re, OrReturnExpr, node);
		node->viral_state_flags |= ViralStateFlag_ContainsOrReturn;
		kind = check_or_return_expr(c, o, node, type_hint);
		node->viral_state_flags |= re->expr->viral_state_flags;
		return kind;
	case_end;

	case_ast_node(be, OrBranchExpr, node);
		kind = check_or_branch_expr(c, o, node, type_hint);
		node->viral_state_flags |= be->expr->viral_state_flags;
		return kind;
	case_end;

	case_ast_node(cl, CompoundLit, node);
		kind = check_compound_literal(c, o, node, type_hint);
	case_end;

	case_ast_node(pe, ParenExpr, node);
		kind = check_expr_base(c, o, pe->expr, type_hint);
		node->viral_state_flags |= pe->expr->viral_state_flags;
		o->expr = node;
	case_end;

	case_ast_node(te, TagExpr, node);
		String name = te->name.string;
		error(node, "Unknown tag expression, #%.*s", LIT(name));
		if (te->expr) {
			kind = check_expr_base(c, o, te->expr, type_hint);
			node->viral_state_flags |= te->expr->viral_state_flags;
		}
		o->expr = node;
	case_end;

	case_ast_node(ta, TypeAssertion, node);
		kind = check_type_assertion(c, o, node, type_hint);
	case_end;

	case_ast_node(tc, TypeCast, node);
		check_expr_or_type(c, o, tc->type);
		if (o->mode != Addressing_Type) {
			gbString str = expr_to_string(tc->type);
			error(tc->type, "Expected a type, got %s", str);
			gb_string_free(str);
			o->mode = Addressing_Invalid;
		}
		if (o->mode == Addressing_Invalid) {
			o->expr = node;
			return kind;
		}
		Type *type = o->type;
		Ast *load = unparen_expr(tc->expr);
		if (is_load_directive_call(load) && load->CallExpr.args.count == 1 && is_valid_type_for_load(type)) {
			gbString path     = expr_to_string(load->CallExpr.args[0]);
			gbString type_str = type_to_string(type);
			ERROR_BLOCK();
			error(node, "'%.*s' cannot be applied to a '#load' without an explicit type, as the '#load' would load the file as the target type", LIT(tc->token.string));
			error_line("\tSuggestion: '#load(%s, %s)' loads the file as '%s'\n", path, type_str, type_str);
			gb_string_free(type_str);
			gb_string_free(path);
			o->mode = Addressing_Invalid;
			o->expr = node;
			return kind;
		}
		check_expr_base(c, o, tc->expr, type);
		node->viral_state_flags |= tc->expr->viral_state_flags;

		if (o->mode != Addressing_Invalid) {
			switch (tc->token.kind) {
			case Token_transmute:
				check_transmute(c, node, o, type, true);
				break;
			case Token_cast:
				check_cast(c, o, type, true);
				break;
			default:
				error(node, "Invalid AST: Invalid casting expression");
				o->mode = Addressing_Invalid;
				break;
			}
		}
		o->expr = node;
		return Expr_Expr;
	case_end;

	case_ast_node(ac, AutoCast, node);
		check_expr_base(c, o, ac->expr, type_hint);
		node->viral_state_flags |= ac->expr->viral_state_flags;

		if (o->mode == Addressing_Invalid) {
			o->expr = node;
			return kind;
		}
		if (type_hint) {
			check_cast(c, o, type_hint);
		}
		o->expr = node;
		return Expr_Expr;
	case_end;

	case_ast_node(ue, UnaryExpr, node);
		Type *th = type_hint;
		if (ue->op.kind == Token_And) {
			th = type_deref(th);
		}
		check_expr_base(c, o, ue->expr, th);
		node->viral_state_flags |= ue->expr->viral_state_flags;

		if (o->mode != Addressing_Invalid) {
			check_unary_expr(c, o, ue->op, node);
		} else {
			ERROR_BLOCK();
			gbString s = expr_to_string(ue->expr);
			defer (gb_string_free(s));

			error(node, "Cannot address value '%s' as it has not got a determined type yet", s);

			Entity *e = entity_of_node(ue->expr);
			if (e != nullptr && e->kind == Entity_Variable) {
				error_line("\tSuggestion: Add an explicit type to the declaration of '%.*s' rather than relying on type inference", LIT(e->token.string));
			}
		}
		o->expr = node;
		return Expr_Expr;
	case_end;


	case_ast_node(be, BinaryExpr, node);
		check_binary_expr(c, o, node, type_hint, true);
		if (o->mode == Addressing_Invalid) {
			o->expr = node;
			return kind;
		}
	case_end;

	case_ast_node(se, SelectorExpr, node);
		check_selector(c, o, node, type_hint);
		node->viral_state_flags |= se->expr->viral_state_flags;
	case_end;

	case_ast_node(se, SelectorCallExpr, node);
		return check_selector_call_expr(c, o, node, type_hint);
	case_end;

	case_ast_node(ise, ImplicitSelectorExpr, node);
		return check_implicit_selector_expr(c, o, node, type_hint);
	case_end;

	case_ast_node(ie, IndexExpr, node);
		kind = check_index_expr(c, o, node, type_hint);
	case_end;

	case_ast_node(se, SliceExpr, node);
		kind = check_slice_expr(c, o, node, type_hint);
	case_end;

	case_ast_node(mie, MatrixIndexExpr, node);
		check_matrix_index_expr(c, o, node, type_hint);
		o->expr = node;
		return Expr_Expr;
	case_end;

	case_ast_node(ce, CallExpr, node);
		return check_call_expr(c, o, node, ce->proc, ce->args, ce->inlining, ce->tailing, type_hint);
	case_end;

	case_ast_node(de, DerefExpr, node);
		check_expr_or_type(c, o, de->expr);
		node->viral_state_flags |= de->expr->viral_state_flags;

		if (o->mode == Addressing_Invalid) {
			o->mode = Addressing_Invalid;
			o->expr = node;
			return kind;
		} else if (o->mode == Addressing_Type) {
 			gbString str = expr_to_string(o->expr);
			error(o->expr, "Cannot dereference '%s' because it is a type", str);

			o->mode = Addressing_Invalid;
			o->expr = node;
			return kind;
		} else {
			Type *t = base_type(o->type);
			if (t->kind == Type_Pointer && !is_type_empty_union(t->Pointer.elem)) {
				o->mode = Addressing_Variable;
				o->type = t->Pointer.elem;
 			} else if (t->kind == Type_SoaPointer) {
				o->mode = Addressing_SoaVariable;
				o->type = type_deref(t);
 			} else {
 				gbString str = expr_to_string(o->expr);
 				gbString typ = type_to_string(o->type);
				ERROR_BLOCK();

 				error(o->expr, "Cannot dereference '%s' of type '%s'", str, typ);
 				if (o->type && is_type_multi_pointer(o->type)) {
					if (!build_context.terse_errors) {
	 					error_line("\tDid you mean '%s[0]'?\n", str);
	 				}
 				}

 				gb_string_free(typ);
 				gb_string_free(str);
 				o->mode = Addressing_Invalid;
 				o->expr = node;
 				return kind;
 			}
		}
	case_end;

	case Ast_DistinctType:
	case Ast_TypeidType:
	case Ast_PolyType:
	case Ast_ProcType:
	case Ast_PointerType:
	case Ast_MultiPointerType:
	case Ast_ArrayType:
	case Ast_DynamicArrayType:
	case Ast_FixedCapacityDynamicArrayType:
	case Ast_StructType:
	case Ast_UnionType:
	case Ast_EnumType:
	case Ast_MapType:
	case Ast_BitSetType:
	case Ast_BitFieldType:
	case Ast_MatrixType:
	case Ast_RelativeType:
		o->mode = Addressing_Type;
		o->type = check_type(c, node);
		if (o->type == t_invalid) {
			o->mode = Addressing_Invalid;
		}
		break;
	}

	kind = Expr_Expr;
	o->expr = node;
	return kind;
}



gb_internal bool is_in_progress_type_operand(CheckerContext *c, Operand *o, Ast *node) {
	if (!c->allow_in_progress_type_operand || o->mode != Addressing_Type || o->type->kind != Type_Named) {
		return false;
	}
	node = unparen_expr(node);
	if (node == nullptr || (node->kind != Ast_Ident && node->kind != Ast_SelectorExpr)) {
		return false;
	}
	Entity *e = o->type->Named.type_name;
	return e != nullptr && e->state == EntityState_InProgress;
}

gb_internal ExprKind check_expr_base(CheckerContext *c, Operand *o, Ast *node, Type *type_hint) {
	ExprKind kind = check_expr_base_internal(c, o, node, type_hint);
	if (o->type != nullptr && core_type(o->type) == nullptr && !is_in_progress_type_operand(c, o, node)) {
		o->type = t_invalid;
		gbString xs = expr_to_string(o->expr);
		if (o->mode == Addressing_Type) {
			error(o->expr, "Invalid type usage '%s'", xs);
		} else {
			error(o->expr, "Invalid expression '%s'", xs);
		}
		gb_string_free(xs);
	}
	if (o->type != nullptr) {
		if (type_hint != nullptr) {
			Type *elem_type = core_broadcastable_elem_type(type_hint);
			bool constant_became_value = false;
			if (is_type_untyped(o->type)) {
				if (is_type_union(elem_type)) {
					// NOTE: record it first so convert_to_typed's final update keeps a constant that becomes a value (e.g. broadcast to an array variant)
					bool was_constant = o->mode == Addressing_Constant;
					add_untyped(c, node, o->mode, o->type, o->value);
					convert_to_typed(c, o, elem_type);
					constant_became_value = was_constant && o->mode == Addressing_Value;
				}
			}
			if (type_conversion_is_variant(elem_type, o->type)) {
				o->value.variant_type = o->type;
				if (constant_became_value) {
					add_type_and_value(c, node, Addressing_Constant, o->type, o->value);
				}
			}
		}
		if (is_type_untyped(o->type)) {
			add_untyped(c, node, o->mode, o->type, o->value);
		}
	}
	check_rtti_type_disallowed(node, o->type, "An expression is using a type, %s, which has been disallowed");

	add_type_and_value(c, node, o->mode, o->type, o->value);
	record_fingerprint_site(c, node);
	return kind;
}


gb_internal void check_multi_expr_or_type(CheckerContext *c, Operand *o, Ast *e) {
	check_expr_base(c, o, e, nullptr);
	switch (o->mode) {
	default:
		return; // NOTE(bill): Valid
	case Addressing_NoValue:
		error_operand_no_value(o);
		break;
	}
	o->mode = Addressing_Invalid;
}

gb_internal void check_multi_expr(CheckerContext *c, Operand *o, Ast *e) {
	check_expr_base(c, o, e, nullptr);
	switch (o->mode) {
	default:
		return; // NOTE(bill): Valid
	case Addressing_NoValue:
		error_operand_no_value(o);
		break;
	case Addressing_Type:
		error_operand_not_expression(o);
		break;
	}
	o->mode = Addressing_Invalid;
}

gb_internal void check_multi_expr_with_type_hint(CheckerContext *c, Operand *o, Ast *e, Type *type_hint) {
	check_expr_base(c, o, e, type_hint);
	switch (o->mode) {
	default:
		return; // NOTE(bill): Valid
	case Addressing_NoValue:
		error_operand_no_value(o);
		break;
	case Addressing_Type:
		if (type_hint != nullptr && is_type_typeid(type_hint)) {
			add_type_info_type(c, o->type);
			return;
		}
		error_operand_not_expression(o);
		break;
	}
	o->mode = Addressing_Invalid;
}

gb_internal void check_not_tuple(CheckerContext *c, Operand *o) {
	if (o->mode == Addressing_Value) {
		// NOTE(bill): Tuples are not first class thus never named
		if (o->type->kind == Type_Tuple) {
			isize count = o->type->Tuple.variables.count;
			error(o->expr,
			      "%td-valued expression found where single value expected", count);
			o->mode = Addressing_Invalid;
			GB_ASSERT(count != 1);
		}
	}
}

gb_internal void check_expr(CheckerContext *c, Operand *o, Ast *e) {
	check_multi_expr(c, o, e);
	check_not_tuple(c, o);
}


gb_internal void check_expr_or_type(CheckerContext *c, Operand *o, Ast *e, Type *type_hint) {
	check_expr_base(c, o, e, type_hint);
	check_not_tuple(c, o);
	error_operand_no_value(o);
}



gb_internal bool is_exact_value_zero(ExactValue const &v) {
	switch (v.kind) {
	case ExactValue_Invalid:
		return true;
	case ExactValue_Bool:
		return !v.value_bool;
	case ExactValue_String:
		return v.value_string.len == 0;
	case ExactValue_String16:
		return v.value_string16.len == 0;
	case ExactValue_Integer:
		return big_int_is_zero(&v.value_integer);
	case ExactValue_Float:
		return v.value_float == 0.0;
	case ExactValue_Rational:
		return big_int_is_zero(&v.value_rational->num);
	case ExactValue_Complex:
		if (v.value_complex) {
			return is_exact_value_zero(v.value_complex->real) && is_exact_value_zero(v.value_complex->imag);
		}
		return true;
	case ExactValue_Quaternion:
		if (v.value_quaternion) {
			return is_exact_value_zero(v.value_quaternion->real) &&
			       is_exact_value_zero(v.value_quaternion->imag) &&
			       is_exact_value_zero(v.value_quaternion->jmag) &&
			       is_exact_value_zero(v.value_quaternion->kmag);
		}
		return true;
	case ExactValue_Pointer:
		return v.value_pointer == 0;
	case ExactValue_Compound:
		if (v.value_compound == nullptr) {
			return true;
		} else {
			ast_node(cl, CompoundLit, v.value_compound);
			if (cl->elems.count == 0) {
				return true;
			} else {
				for (Ast *elem : cl->elems) {
					if (elem->tav.mode != Addressing_Constant) {
						return false;
					}
					if (!is_exact_value_zero(elem->tav.value())) {
						return false;
					}
				}
				return true;
			}
		}
	case ExactValue_Procedure:
		return v.value_procedure == nullptr;
	case ExactValue_Typeid:
		return v.value_typeid == nullptr;
	case ExactValue_Variant:
		if (v.value_variant == nullptr) {
			return true;
		}
		if (v.value_variant->tav.mode != Addressing_Constant) {
			return false;
		}
		return is_exact_value_zero(v.value_variant->tav.value());
	}
	return true;

}



struct IndexedCompoundLitElem {
	i64  index;
	Ast *elem;
};

gb_internal bool compound_lit_elem_index(Type *type, Ast *elem, isize positional_index, i64 *index) {
	if (elem->kind != Ast_FieldValue) {
		*index = cast(i64)positional_index;
		return true;
	}

	ast_node(fv, FieldValue, elem);
	if (is_ast_range(fv->field)) {
		return false;
	}

	if (is_type_struct(type)) {
		if (fv->field->kind != Ast_Ident) {
			return false;
		}
		Selection sel = lookup_field_value(type, fv->field, false);
		if (sel.index.count != 1) {
			return false;
		}
		*index = sel.index[0];
		return true;
	}

	if (fv->field->tav.mode != Addressing_Constant) {
		return false;
	}
	*index = exact_value_to_i64(fv->field->tav.value());
	return true;
}

gb_internal ExactValue compound_lit_elem_value(Ast *elem) {
	if (elem->kind == Ast_FieldValue) {
		return elem->FieldValue.value->tav.value();
	}
	return elem->tav.value();
}

struct ConstantAggregateRun {
	i64        lo;
	i64        hi;
	ExactValue value;
};

gb_internal bool constant_aggregate_runs(ExactValue value, Type *type, i64 index_offset, i64 count, Array<ConstantAggregateRun> *runs) {
	if (value.kind == ExactValue_Invalid) {
		return true;
	}
	if (value.kind != ExactValue_Compound) {
		Type *bt = core_type(type);
		if (bt->kind != Type_Matrix) {
			array_add(runs, ConstantAggregateRun{0, count-1, value});
			return true;
		}
		i64 columns = bt->Matrix.column_count;
		i64 diagonal = gb_min(bt->Matrix.row_count, columns);
		for (i64 i = 0; i < diagonal; i++) {
			array_add(runs, ConstantAggregateRun{i*columns + i, i*columns + i, value});
		}
		return true;
	}
	ast_node(cl, CompoundLit, value.value_compound);
	for_array(i, cl->elems) {
		Ast *elem = cl->elems[i];
		if (elem->kind != Ast_FieldValue) {
			array_add(runs, ConstantAggregateRun{i, i, elem->tav.value()});
			continue;
		}
		ast_node(fv, FieldValue, elem);
		ExactValue elem_value = fv->value->tav.value();
		if (is_ast_range(fv->field)) {
			ast_node(ie, BinaryExpr, fv->field);
			TypeAndValue lo = type_and_value_of_expr(ie->left);
			TypeAndValue hi = type_and_value_of_expr(ie->right);
			if (lo.mode != Addressing_Constant || hi.mode != Addressing_Constant) {
				return false;
			}
			i64 last = exact_value_to_i64(hi.value) - index_offset;
			if (ie->op.kind == Token_RangeHalf) {
				last -= 1;
			}
			array_add(runs, ConstantAggregateRun{exact_value_to_i64(lo.value) - index_offset, last, elem_value});
		} else {
			if (fv->field->tav.mode != Addressing_Constant) {
				return false;
			}
			i64 index = exact_value_to_i64(fv->field->tav.value()) - index_offset;
			array_add(runs, ConstantAggregateRun{index, index, elem_value});
		}
	}
	return true;
}

gb_internal bool are_constant_values_equal(ExactValue x, ExactValue y, Type *type) {
	i64 count = 0;
	i64 index_offset = 0;
	Type *elem_type = constant_aggregate_elem_type(type, &count, &index_offset);
	if (elem_type == nullptr) {
		x = constant_zero_value_if_omitted(x, type, nullptr);
		y = constant_zero_value_if_omitted(y, type, nullptr);
		if (x.kind == ExactValue_Invalid || y.kind == ExactValue_Invalid) {
			return x.kind == y.kind;
		}
		return compare_exact_values(Token_CmpEq, x, y);
	}

	TEMPORARY_ALLOCATOR_GUARD();
	auto x_runs = array_make<ConstantAggregateRun>(temporary_allocator(), 0, 16);
	auto y_runs = array_make<ConstantAggregateRun>(temporary_allocator(), 0, 16);
	if (!constant_aggregate_runs(x, type, index_offset, count, &x_runs) || !constant_aggregate_runs(y, type, index_offset, count, &y_runs)) {
		return false;
	}

	auto by_lo = [](void const *a, void const *b) -> int {
		i64 a_lo = (cast(ConstantAggregateRun const *)a)->lo;
		i64 b_lo = (cast(ConstantAggregateRun const *)b)->lo;
		return (a_lo > b_lo) - (a_lo < b_lo);
	};
	array_sort(x_runs, by_lo);
	array_sort(y_runs, by_lo);

	auto starts = array_make<i64>(temporary_allocator(), 0, 2*(x_runs.count + y_runs.count) + 1);
	array_add(&starts, i64(0));
	for (auto const &r : x_runs) { array_add(&starts, r.lo); array_add(&starts, r.hi+1); }
	for (auto const &r : y_runs) { array_add(&starts, r.lo); array_add(&starts, r.hi+1); }
	auto ascending = [](void const *a, void const *b) -> int {
		i64 a_at = *cast(i64 const *)a;
		i64 b_at = *cast(i64 const *)b;
		return (a_at > b_at) - (a_at < b_at);
	};
	array_sort(starts, ascending);

	isize xi = 0;
	isize yi = 0;
	for_array(i, starts) {
		i64 at = starts[i];
		if (at >= count || (i > 0 && at == starts[i-1])) {
			continue;
		}
		while (xi < x_runs.count && x_runs[xi].hi < at) { xi += 1; }
		while (yi < y_runs.count && y_runs[yi].hi < at) { yi += 1; }
		ExactValue xv = (xi < x_runs.count && x_runs[xi].lo <= at) ? x_runs[xi].value : ExactValue{};
		ExactValue yv = (yi < y_runs.count && y_runs[yi].lo <= at) ? y_runs[yi].value : ExactValue{};
		if (!are_constant_values_equal(xv, yv, elem_type)) {
			return false;
		}
	}
	return true;
}

gb_internal bool compare_exact_values_compound_lit(TokenKind op, ExactValue x, ExactValue y) {
	i64 count = 0;
	i64 index_offset = 0;
	Type *type = x.value_compound->tav.type;
	if (constant_aggregate_elem_type(type, &count, &index_offset) != nullptr) {
		return are_constant_values_equal(x, y, type) == (op == Token_CmpEq);
	}

	ast_node(x_cl, CompoundLit, x.value_compound);
	ast_node(y_cl, CompoundLit, y.value_compound);

	if (x_cl->elems.count != y_cl->elems.count) {
		return false;
	}

	bool test = op == Token_CmpEq;
	bool has_field_values =
		x_cl->elems.count > 0 && x_cl->elems[0]->kind == Ast_FieldValue ||
		y_cl->elems.count > 0 && y_cl->elems[0]->kind == Ast_FieldValue;

	if (has_field_values) {
		auto lhs_elems = array_make<IndexedCompoundLitElem>(temporary_allocator(), x_cl->elems.count);
		auto rhs_elems = array_make<IndexedCompoundLitElem>(temporary_allocator(), y_cl->elems.count);
		bool indices_ok = true;

		for (isize i = 0; i < x_cl->elems.count; i++) {
			if (!compound_lit_elem_index(x.value_compound->tav.type, x_cl->elems[i], i, &lhs_elems[i].index) ||
			    !compound_lit_elem_index(y.value_compound->tav.type, y_cl->elems[i], i, &rhs_elems[i].index)) {
				indices_ok = false;
				break;
			}
			lhs_elems[i].elem = x_cl->elems[i];
			rhs_elems[i].elem = y_cl->elems[i];
		}

		if (indices_ok) {
			auto compare_indices = [](void const *x, void const *y) -> int {
				auto x_elem = cast(IndexedCompoundLitElem const *)x;
				auto y_elem = cast(IndexedCompoundLitElem const *)y;
				i64 x_index = x_elem->index;
				i64 y_index = y_elem->index;
				return (x_index > y_index) - (x_index < y_index);
			};
			array_sort(lhs_elems, compare_indices);
			array_sort(rhs_elems, compare_indices);

			for (isize i = 0; i < lhs_elems.count; i++) {
				if (lhs_elems[i].index != rhs_elems[i].index ||
				    compare_exact_values(op, compound_lit_elem_value(lhs_elems[i].elem), compound_lit_elem_value(rhs_elems[i].elem)) != test) {
					return !test;
				}
			}
			return test;
		}
	}

	for (isize i = 0; i < x_cl->elems.count; i++) {
		Ast *lhs = x_cl->elems[i];
		Ast *rhs = y_cl->elems[i];
		if (compare_exact_values(op, lhs->tav.value(), rhs->tav.value()) != test) {
			return !test;
		}
	}
	return test;
}

gb_internal bool compare_exact_values_variant(TokenKind op, ExactValue x, ExactValue y) {
	Ast *lhs = x.value_variant;
	Ast *rhs = y.value_variant;

	return compare_exact_values(op, lhs->tav.value(), rhs->tav.value());
}

gb_internal void match_exact_values_variant(ExactValue *x, ExactValue *y) {
	GB_ASSERT(x->kind == ExactValue_Variant);
	while (x->value_variant != nullptr &&
	    x->value_variant->tav.mode == Addressing_Constant) {
		*x = x->value_variant->tav.value();
	}
	while (y->kind == ExactValue_Variant &&
	    y->value_variant != nullptr &&
	    y->value_variant->tav.mode == Addressing_Constant) {
		*y = y->value_variant->tav.value();
	}
	match_exact_values(x, y);
}

enum ExprStringFlag : u32 {
	ExprString_Shorthand     = 1u<<0,
	ExprString_ShortLiterals = 1u<<1,
};

gb_internal gbString write_expr_to_string(gbString str, Ast *node, u32 flags);

gb_internal gbString write_struct_fields_to_string(gbString str, Slice<Ast *> const &params, u32 flags) {
	for_array(i, params) {
		if (i > 0) {
			str = gb_string_appendc(str, ", ");
		}
		str = write_expr_to_string(str, params[i], flags & ExprString_ShortLiterals);
	}
	return str;
}

gb_internal gbString string_append_string(gbString str, String string) {
	if (string.len > 0) {
		return gb_string_append_length(str, &string[0], string.len);
	}
	return str;
}


gb_internal gbString string_append_token(gbString str, Token token) {
	str = string_append_string(str, token.string);
	return str;
}

gb_internal gbString string_append_short_literal(gbString str, String s) {
	isize const limit = 36;
	if (s.len <= limit) {
		return string_append_string(str, s);
	}
	isize head = limit/5;
	isize tail = s.len - limit/5;
	while (head > 0 && (s[head] & 0xC0) == 0x80) {
		head -= 1;
	}
	while (tail < s.len && (s[tail] & 0xC0) == 0x80) {
		tail += 1;
	}
	isize omitted = 0;
	for (isize i = head; i < tail; i += 1) {
		if ((s[i] & 0xC0) != 0x80) {
			omitted += 1;
		}
	}
	char quote = cast(char)s[0];
	str = gb_string_append_length(str, s.text, head);
	str = gb_string_append_fmt(str, "%c..%td chars..%c", quote, omitted, quote);
	str = gb_string_append_length(str, s.text+tail, s.len-tail);
	return str;
}


gb_internal gbString write_expr_to_string(gbString str, Ast *node, u32 flags) {
	if (node == nullptr)
		return str;

	if (is_ast_stmt(node)) {
		GB_ASSERT("stmt passed to write_expr_to_string");
	}

	switch (node->kind) {
	default:
		str = gb_string_appendc(str, "(BadExpr)");
		break;

	case_ast_node(i, Ident, node);
		str = string_append_token(str, i->token);
	case_end;

	case_ast_node(i, Implicit, node);
		str = string_append_token(str, *i);
	case_end;

	case_ast_node(bl, BasicLit, node);
		if ((flags & ExprString_ShortLiterals) && bl->token.kind == Token_String) {
			str = string_append_short_literal(str, bl->token.string);
		} else {
			str = string_append_token(str, bl->token);
		}
	case_end;

	case_ast_node(bd, BasicDirective, node);
		str = gb_string_append_rune(str, '#');
		str = string_append_string(str, bd->name.string);
	case_end;

	case_ast_node(ud, Uninit, node);
		str = gb_string_appendc(str, "---");
	case_end;

	case_ast_node(pg, ProcGroup, node);
		str = gb_string_appendc(str, "proc{");
		for_array(i, pg->args) {
			if (i > 0) str = gb_string_appendc(str, ", ");
			str = write_expr_to_string(str, pg->args[i], flags);
		}
		str = gb_string_append_rune(str, '}');
	case_end;

	case_ast_node(pg, AsmGroup, node);
		str = gb_string_appendc(str, "asm{");
		for_array(i, pg->args) {
			if (i > 0) str = gb_string_appendc(str, ", ");
			str = write_expr_to_string(str, pg->args[i], flags);
		}
		str = gb_string_append_rune(str, '}');
	case_end;


	case_ast_node(pl, ProcLit, node);
		str = write_expr_to_string(str, pl->type, flags);
		if (pl->body) {
			str = gb_string_appendc(str, " {...}");
		} else {
			str = gb_string_appendc(str, " ---");
		}
		// NOTE(tf2spi):
		// Two proc literals with the same signature output the same expr above
		// which poses challenges for name canonicalization. Include the below
		// discriminator with the file and offset to help with this.
		// NOTE: the file by package and name, not its ID, as IDs follow the order files were parsed in
		TokenPos pos = ast_token(node).pos;
		AstFile *pl_file = node->file();
		String pl_pkg  = (pl_file && pl_file->pkg) ? pl_file->pkg->name : String{};
		String pl_name = pl_file ? filename_without_directory(pl_file->fullpath) : String{};
		str = gb_string_append_fmt(str, " /* %.*s:%.*s!%d */", LIT(pl_pkg), LIT(pl_name), pos.offset);
	case_end;

	case_ast_node(cl, CompoundLit, node);
		str = write_expr_to_string(str, cl->type, flags);
		str = gb_string_append_rune(str, '{');
		if (flags & ExprString_Shorthand) {
			str = gb_string_appendc(str, "...");
		} else {
			for_array(i, cl->elems) {
				if (i > 0) str = gb_string_appendc(str, ", ");
				str = write_expr_to_string(str, cl->elems[i], flags);
			}
		}
		str = gb_string_append_rune(str, '}');
	case_end;


	case_ast_node(te, TagExpr, node);
		str = gb_string_append_rune(str, '#');
		str = string_append_token(str, te->name);
		str = write_expr_to_string(str, te->expr, flags);
	case_end;

	case_ast_node(ue, UnaryExpr, node);
		str = string_append_token(str, ue->op);
		str = write_expr_to_string(str, ue->expr, flags);
	case_end;

	case_ast_node(de, DerefExpr, node);
		str = write_expr_to_string(str, de->expr, flags);
		str = gb_string_append_rune(str, '^');
	case_end;

	case_ast_node(be, BinaryExpr, node);
		str = write_expr_to_string(str, be->left, flags);
		str = gb_string_append_rune(str, ' ');
		str = string_append_token(str, be->op);
		str = gb_string_append_rune(str, ' ');
		str = write_expr_to_string(str, be->right, flags);
	case_end;

	case_ast_node(te, TernaryIfExpr, node);
		TokenPos x = ast_token(te->x).pos;
		TokenPos cond = ast_token(te->cond).pos;
		if (x < cond) {
			str = write_expr_to_string(str, te->x, flags);
			str = gb_string_appendc(str, " if ");
			str = write_expr_to_string(str, te->cond, flags);
			str = gb_string_appendc(str, " else ");
			str = write_expr_to_string(str, te->y, flags);
		} else {
			str = write_expr_to_string(str, te->cond, flags);
			str = gb_string_appendc(str, " ? ");
			str = write_expr_to_string(str, te->x, flags);
			str = gb_string_appendc(str, " : ");
			str = write_expr_to_string(str, te->y, flags);
		}
	case_end;

	case_ast_node(te, TernaryWhenExpr, node);
		str = write_expr_to_string(str, te->x, flags);
		str = gb_string_appendc(str, " when ");
		str = write_expr_to_string(str, te->cond, flags);
		str = gb_string_appendc(str, " else ");
		str = write_expr_to_string(str, te->y, flags);
	case_end;

	case_ast_node(oe, OrElseExpr, node);
		str = write_expr_to_string(str, oe->x, flags);
		str = gb_string_appendc(str, " or_else ");
		str = write_expr_to_string(str, oe->y, flags);
	case_end;

	case_ast_node(oe, OrReturnExpr, node);
		str = write_expr_to_string(str, oe->expr, flags);
		str = gb_string_appendc(str, " or_return");
	case_end;

	case_ast_node(oe, OrBranchExpr, node);
		str = write_expr_to_string(str, oe->expr, flags);
		str = gb_string_append_rune(str, ' ');
		str = string_append_token(str, oe->token);
		if (oe->label) {
			str = gb_string_append_rune(str, ' ');
			str = write_expr_to_string(str, oe->label, flags);
		}
	case_end;

	case_ast_node(pe, ParenExpr, node);
		str = gb_string_append_rune(str, '(');
		str = write_expr_to_string(str, pe->expr, flags);
		str = gb_string_append_rune(str, ')');
	case_end;

	case_ast_node(se, SelectorExpr, node);
		str = write_expr_to_string(str, se->expr, flags);
		str = string_append_token(str, se->token);
		str = write_expr_to_string(str, se->selector, flags);
	case_end;

	case_ast_node(se, ImplicitSelectorExpr, node);
		str = gb_string_append_rune(str, '.');
		str = write_expr_to_string(str, se->selector, flags);
	case_end;

	case_ast_node(se, SelectorCallExpr, node);
		str = write_expr_to_string(str, se->expr, flags);
		str = gb_string_appendc(str, "(");
		ast_node(ce, CallExpr, se->call);
		isize start = se->modified_call ? 1 : 0;
		for (isize i = start; i < ce->args.count; i++) {
			Ast *arg = ce->args[i];
			if (i > start) {
				str = gb_string_appendc(str, ", ");
			}
			str = write_expr_to_string(str, arg, flags);
		}
		str = gb_string_appendc(str, ")");
	case_end;

	case_ast_node(ta, TypeAssertion, node);
		str = write_expr_to_string(str, ta->expr, flags);
		if (ta->type != nullptr &&
		    ta->type->kind == Ast_UnaryExpr &&
		    ta->type->UnaryExpr.op.kind == Token_Question) {
			str = gb_string_appendc(str, ".?");
		} else {
			str = gb_string_appendc(str, ".(");
			str = write_expr_to_string(str, ta->type, flags);
			str = gb_string_append_rune(str, ')');
		}
	case_end;

	case_ast_node(tc, TypeCast, node);
		str = string_append_token(str, tc->token);
		str = gb_string_append_rune(str, '(');
		str = write_expr_to_string(str, tc->type, flags);
		str = gb_string_append_rune(str, ')');
		str = write_expr_to_string(str, tc->expr, flags);
	case_end;

	case_ast_node(ac, AutoCast, node);
		str = string_append_token(str, ac->token);
		str = gb_string_append_rune(str, ' ');
		str = write_expr_to_string(str, ac->expr, flags);
	case_end;

	case_ast_node(ie, IndexExpr, node);
		str = write_expr_to_string(str, ie->expr, flags);
		str = gb_string_append_rune(str, '[');
		str = write_expr_to_string(str, ie->index, flags);
		str = gb_string_append_rune(str, ']');
	case_end;

	case_ast_node(se, SliceExpr, node);
		str = write_expr_to_string(str, se->expr, flags);
		str = gb_string_append_rune(str, '[');
		str = write_expr_to_string(str, se->low, flags);
		str = string_append_token(str, se->interval);
		str = write_expr_to_string(str, se->high, flags);
		str = gb_string_append_rune(str, ']');
	case_end;

	case_ast_node(mie, MatrixIndexExpr, node);
		str = write_expr_to_string(str, mie->expr, flags);
		str = gb_string_append_rune(str, '[');
		str = write_expr_to_string(str, mie->row_index, flags);
		str = gb_string_appendc(str, ", ");
		str = write_expr_to_string(str, mie->column_index, flags);
		str = gb_string_append_rune(str, ']');
	case_end;

	case_ast_node(e, Ellipsis, node);
		str = gb_string_appendc(str, "..");
		str = write_expr_to_string(str, e->expr, flags);
	case_end;

	case_ast_node(fv, FieldValue, node);
		str = write_expr_to_string(str, fv->field, flags);
		str = gb_string_appendc(str, " = ");
		str = write_expr_to_string(str, fv->value, flags);
	case_end;
	case_ast_node(fv, EnumFieldValue, node);
		str = write_expr_to_string(str, fv->name, flags);
		if (fv->value) {
			str = gb_string_appendc(str, " = ");
			str = write_expr_to_string(str, fv->value, flags);
		}
	case_end;

	case_ast_node(ht, HelperType, node);
		str = gb_string_appendc(str, "#type ");
		str = write_expr_to_string(str, ht->type, flags);
	case_end;

	case_ast_node(ht, DistinctType, node);
		str = gb_string_appendc(str, "distinct ");
		str = write_expr_to_string(str, ht->type, flags);
	case_end;

	case_ast_node(pt, PolyType, node);
		str = gb_string_append_rune(str, '$');
		str = write_expr_to_string(str, pt->type, flags);
		if (pt->specialization != nullptr) {
			str = gb_string_append_rune(str, '/');
			str = write_expr_to_string(str, pt->specialization, flags);
		}
	case_end;

	case_ast_node(pt, PointerType, node);
		if (pt->tag) {
			str = write_expr_to_string(str, pt->tag, false);
		}
		str = gb_string_append_rune(str, '^');
		str = write_expr_to_string(str, pt->type, flags);
	case_end;

	case_ast_node(pt, MultiPointerType, node);
		str = gb_string_appendc(str, "[^]");
		str = write_expr_to_string(str, pt->type, flags);
	case_end;

	case_ast_node(at, ArrayType, node);
		if (at->tag) {
			str = write_expr_to_string(str, at->tag, false);
		}
		str = gb_string_append_rune(str, '[');
		if (at->count != nullptr &&
		    at->count->kind == Ast_UnaryExpr &&
		    at->count->UnaryExpr.op.kind == Token_Question) {
			str = gb_string_appendc(str, "?");
		} else {
			str = write_expr_to_string(str, at->count, flags);
		}
		str = gb_string_append_rune(str, ']');
		str = write_expr_to_string(str, at->elem, flags);
	case_end;

	case_ast_node(at, FixedCapacityDynamicArrayType, node);
		if (at->tag) {
			str = write_expr_to_string(str, at->tag, false);
		}
		str = gb_string_appendc(str, "[dynamic; ");
		str = write_expr_to_string(str, at->capacity, false);
		str = gb_string_append_rune(str, ']');
		str = write_expr_to_string(str, at->elem, flags);
	case_end;
	case_ast_node(at, DynamicArrayType, node);
		if (at->tag) {
			str = write_expr_to_string(str, at->tag, false);
		}
		str = gb_string_appendc(str, "[dynamic]");
		str = write_expr_to_string(str, at->elem, flags);
	case_end;

	case_ast_node(bs, BitSetType, node);
		str = gb_string_appendc(str, "bit_set[");
		str = write_expr_to_string(str, bs->elem, flags);
		if (bs->underlying) {
			str = gb_string_appendc(str, "; ");
			str = write_expr_to_string(str, bs->underlying, flags);
		}
		str = gb_string_appendc(str, "]");
	case_end;


	case_ast_node(mt, MapType, node);
		str = gb_string_appendc(str, "map[");
		str = write_expr_to_string(str, mt->key, flags);
		str = gb_string_append_rune(str, ']');
		str = write_expr_to_string(str, mt->value, flags);
	case_end;

	case_ast_node(mt, MatrixType, node);
		str = gb_string_appendc(str, "matrix[");
		str = write_expr_to_string(str, mt->row_count, flags);
		str = gb_string_appendc(str, ", ");
		str = write_expr_to_string(str, mt->column_count, flags);
		str = gb_string_append_rune(str, ']');
		str = write_expr_to_string(str, mt->elem, flags);
	case_end;


	case_ast_node(f, Field, node);
		if (f->flags&FieldFlag_using) {
			str = gb_string_appendc(str, "using ");
		}
		if (f->flags&FieldFlag_no_alias) {
			str = gb_string_appendc(str, "#no_alias ");
		}
		if (f->flags&FieldFlag_c_vararg) {
			str = gb_string_appendc(str, "#c_vararg ");
		}
		if (f->flags&FieldFlag_any_int) {
			str = gb_string_appendc(str, "#any_int ");
		}
		if (f->flags&FieldFlag_no_broadcast) {
			str = gb_string_appendc(str, "#no_broadcast ");
		}
		if (f->flags&FieldFlag_const) {
			str = gb_string_appendc(str, "#const ");
		}
		if (f->flags&FieldFlag_subtype) {
			str = gb_string_appendc(str, "#subtype ");
		}
		if (f->flags&FieldFlag_soa_split) {
			str = gb_string_appendc(str, "#soa_split ");
		}

		for_array(i, f->names) {
			Ast *name = f->names[i];
			if (i > 0) str = gb_string_appendc(str, ", ");
			str = write_expr_to_string(str, name, flags);
		}
		if (f->names.count > 0) {
			if (f->type == nullptr && f->default_value != nullptr) {
				str = gb_string_append_rune(str, ' ');
			}
			str = gb_string_appendc(str, ":");
		}
		if (f->type != nullptr) {
			str = gb_string_append_rune(str, ' ');
			str = write_expr_to_string(str, f->type, flags);
		}
		if (f->default_value != nullptr) {
			if (f->type != nullptr) {
				str = gb_string_append_rune(str, ' ');
			}
			str = gb_string_appendc(str, "= ");
			str = write_expr_to_string(str, f->default_value, flags);
		}

	case_end;

	case_ast_node(f, FieldList, node);
		bool has_name = false;
		for_array(i, f->list) {
			ast_node(field, Field, f->list[i]);
			if (field->names.count > 1) {
				has_name = true;
				break;
			}

			if (field->names.count == 0) {
				continue;
			}
			if (!is_blank_ident(field->names[0])) {
				has_name = true;
				break;
			}
		}

		for_array(i, f->list) {
			if (i > 0) str = gb_string_appendc(str, ", ");
			if (has_name) {
				str = write_expr_to_string(str, f->list[i], flags);
			} else {
				ast_node(field, Field, f->list[i]);

				if (field->flags&FieldFlag_using) {
					str = gb_string_appendc(str, "using ");
				}
				if (field->flags&FieldFlag_no_alias) {
					str = gb_string_appendc(str, "#no_alias ");
				}
				if (field->flags&FieldFlag_c_vararg) {
					str = gb_string_appendc(str, "#c_vararg ");
				}
				if (field->flags&FieldFlag_any_int) {
					str = gb_string_appendc(str, "#any_int ");
				}
				if (field->flags&FieldFlag_no_broadcast) {
					str = gb_string_appendc(str, "#no_broadcast ");
				}
				if (field->flags&FieldFlag_const) {
					str = gb_string_appendc(str, "#const ");
				}
				if (field->flags&FieldFlag_subtype) {
					str = gb_string_appendc(str, "#subtype ");
				}
				if (field->flags&FieldFlag_soa_split) {
					str = gb_string_appendc(str, "#soa_split ");
				}

				str = write_expr_to_string(str, field->type, flags);
			}
		}
	case_end;

	case_ast_node(ce, CallExpr, node);
		switch (ce->tailing) {
		case ProcTailing_must_tail:
			str = gb_string_appendc(str, "#must_tail ");
			break;
		}

		switch (ce->inlining) {
		case ProcInlining_inline:
			str = gb_string_appendc(str, "#force_inline ");
			break;
		case ProcInlining_no_inline:
			str = gb_string_appendc(str, "#force_no_inline ");
			break;
		}

		str = write_expr_to_string(str, ce->proc, flags);
		str = gb_string_appendc(str, "(");

		isize idx0 = cast(isize)ce->was_selector;
		for (isize i = idx0; i < ce->args.count; i++) {
			Ast *arg = ce->args[i];
			if (i > idx0) {
				str = gb_string_appendc(str, ", ");
			}
			str = write_expr_to_string(str, arg, flags);
		}
		str = gb_string_appendc(str, ")");
	case_end;

	case_ast_node(tt, TypeidType, node);
		str = gb_string_appendc(str, "typeid");
		if (tt->specialization) {
			str = gb_string_appendc(str, "/");
			str = write_expr_to_string(str, tt->specialization, flags);
		}
	case_end;

	case_ast_node(pt, ProcType, node);
		str = gb_string_appendc(str, "proc(");
		str = write_expr_to_string(str, pt->params, flags);
		str = gb_string_appendc(str, ")");
		if (pt->results != nullptr) {
			str = gb_string_appendc(str, " -> ");

			bool parens_needed = false;
			if (pt->results && pt->results->kind == Ast_FieldList) {
				for (Ast *field : pt->results->FieldList.list) {
					ast_node(f, Field, field);
					if (f->names.count != 0) {
						parens_needed = true;
						break;
					}
				}
			}

			if (parens_needed) {
				str = gb_string_append_rune(str, '(');
			}
			str = write_expr_to_string(str, pt->results, flags);
			if (parens_needed) {
				str = gb_string_append_rune(str, ')');
			}
		}

	case_end;

	case_ast_node(st, StructType, node);
		str = gb_string_appendc(str, "struct ");
		if (st->polymorphic_params) {
			str = gb_string_append_rune(str, '(');
			str = write_expr_to_string(str, st->polymorphic_params, flags);
			str = gb_string_appendc(str, ") ");
		}
		if (st->is_packed)      str = gb_string_appendc(str, "#packed ");
		if (st->is_raw_union)   str = gb_string_appendc(str, "#raw_union ");
		if (st->is_all_or_none) str = gb_string_appendc(str, "#all_or_none ");
		if (st->is_simple)      str = gb_string_appendc(str, "#simple ");
		if (st->align) {
			str = gb_string_appendc(str, "#align ");
			str = write_expr_to_string(str, st->align, flags);
			str = gb_string_append_rune(str, ' ');
		}
		str = gb_string_append_rune(str, '{');
		if (flags & ExprString_Shorthand) {
			str = gb_string_appendc(str, "...");
		} else {
			str = write_struct_fields_to_string(str, st->fields, flags);
		}
		str = gb_string_append_rune(str, '}');
	case_end;


	case_ast_node(st, UnionType, node);
		str = gb_string_appendc(str, "union ");
		if (st->polymorphic_params) {
			str = gb_string_append_rune(str, '(');
			str = write_expr_to_string(str, st->polymorphic_params, flags);
			str = gb_string_appendc(str, ") ");
		}
		switch (st->kind) {
		case UnionType_no_nil:     str = gb_string_appendc(str, "#no_nil ");     break;
		case UnionType_shared_nil: str = gb_string_appendc(str, "#shared_nil "); break;
		}
		if (st->align) {
			str = gb_string_appendc(str, "#align ");
			str = write_expr_to_string(str, st->align, flags);
			str = gb_string_append_rune(str, ' ');
		}
		str = gb_string_append_rune(str, '{');
		if (flags & ExprString_Shorthand) {
			str = gb_string_appendc(str, "...");
		} else {
			str = write_struct_fields_to_string(str, st->variants, flags);
		}
		str = gb_string_append_rune(str, '}');
	case_end;

	case_ast_node(et, EnumType, node);
		str = gb_string_appendc(str, "enum ");
		if (et->base_type != nullptr) {
			str = write_expr_to_string(str, et->base_type, flags);
			str = gb_string_append_rune(str, ' ');
		}
		str = gb_string_append_rune(str, '{');
		if (flags & ExprString_Shorthand) {
			str = gb_string_appendc(str, "...");
		} else {
			for_array(i, et->fields) {
				if (i > 0) {
					str = gb_string_appendc(str, ", ");
				}
				str = write_expr_to_string(str, et->fields[i], flags);
			}
		}
		str = gb_string_append_rune(str, '}');
	case_end;

	case_ast_node(rt, RelativeType, node);
		str = write_expr_to_string(str, rt->tag, flags);
		str = gb_string_appendc(str, "" );
		str = write_expr_to_string(str, rt->type, flags);
	case_end;


	case_ast_node(f, BitFieldField, node);
		str = write_expr_to_string(str, f->name, flags);
		str = gb_string_appendc(str, ": ");
		str = write_expr_to_string(str, f->type, flags);
		str = gb_string_appendc(str, " | ");
		str = write_expr_to_string(str, f->bit_size, flags);
	case_end;
	case_ast_node(bf, BitFieldType, node);
		str = gb_string_appendc(str, "bit_field ");
		if (!(flags & ExprString_Shorthand)) {
			str = write_expr_to_string(str, bf->backing_type, flags);
		}
		str = gb_string_appendc(str, " {");
		if (flags & ExprString_Shorthand) {
			str = gb_string_appendc(str, "...");
		} else {
			for_array(i, bf->fields) {
				if (i > 0) {
					str = gb_string_appendc(str, ", ");
				}
				str = write_expr_to_string(str, bf->fields[i], false);
			}
		}
		str = gb_string_appendc(str, "}");
	case_end;

	case_ast_node(at, AsmTemplate, node);
		str = gb_string_appendc(str, "asm");
		{
			ast_node(pt, ProcType, at->signature);

			str = gb_string_appendc(str, "(");
			str = write_expr_to_string(str, pt->params, flags);
			str = gb_string_appendc(str, ")");
			if (pt->results != nullptr) {
				str = gb_string_appendc(str, " -> ");

				bool parens_needed = false;
				if (pt->results && pt->results->kind == Ast_FieldList) {
					for (Ast *field : pt->results->FieldList.list) {
						ast_node(f, Field, field);
						if (f->names.count != 0) {
							parens_needed = true;
							break;
						}
					}
				}

				if (parens_needed) {
					str = gb_string_append_rune(str, '(');
				}
				str = write_expr_to_string(str, pt->results, flags);
				if (parens_needed) {
					str = gb_string_append_rune(str, ')');
				}
			}
		}

		if (at->specs.count) {
			str = gb_string_append_rune(str, '[');
			for_array(j, at->specs) {
				if (j > 0) {
					str = gb_string_appendc(str, ", ");
				}
				Ast *spec = at->specs[j];
				str = write_expr_to_string(str, spec, flags);
			}
			str = gb_string_append_rune(str, ']');
		}
		str = gb_string_append_rune(str, '{');
		for_array(j, at->instructions) {
			if (j > 0) {
				str = gb_string_appendc(str, "; ");
			}
			Ast *instr = at->instructions[j];
			str = write_expr_to_string(str, instr, flags);
			if (instr->kind == Ast_AsmLabelDecl) {
				str = gb_string_appendc(str, ":");
			}
		}
		str = gb_string_append_rune(str, '}');
	case_end;

	case_ast_node(ar, AsmRegister, node);
		str = gb_string_appendc(str, "%");
		str = gb_string_append_length(str, ar->name.string.text, ar->name.string.len);
	case_end;

	case_ast_node(spec, AsmSpec, node);
		if (spec->name) {
			str = write_expr_to_string(str, spec->name, flags);
			if (spec->tied_name) {
				str = gb_string_appendc(str, " -> ");
				str = write_expr_to_string(str, spec->tied_name, flags);
			}
		}
		if (spec->type) {
			str = gb_string_appendc(str, ": ");
			str = write_expr_to_string(str, spec->type, flags);
		}
		if (spec->value) {
			str = gb_string_appendc(str, " = ");
			str = write_expr_to_string(str, spec->value, flags);
		}
		for (Ast *dir : spec->directives) {
			str = gb_string_appendc(str, " ");
			str = write_expr_to_string(str, dir, flags);
		}
	case_end;

	case_ast_node(clobber, AsmClobber, node);
		str = gb_string_appendc(str, "#");
		str = gb_string_append_length(str, clobber->name.string.text, clobber->name.string.len);
		if (clobber->value) {
			str = gb_string_appendc(str, " ");
			str = write_expr_to_string(str, clobber->value, flags);
		}
	case_end;

	case_ast_node(label, AsmLabelDecl, node);
		str = gb_string_appendc(str, ".");
		str = write_expr_to_string(str, label->name, flags);
	case_end;

	case_ast_node(instr, AsmInstruction, node);
		str = write_expr_to_string(str, instr->name, flags);
		for_array(j, instr->operands) {
			if (j == 0) {
				str = gb_string_appendc(str, " ");
			} else {
				str = gb_string_appendc(str, ", ");
			}
			Ast *operand = instr->operands[j];
			str = write_expr_to_string(str, operand, flags);
		}
	case_end;

	case_ast_node(term, AsmMemoryTerm, node);
		GB_ASSERT(term->operand != nullptr);
		str = write_expr_to_string(str, term->operand, flags);
		if (term->scale != nullptr) {
			str = gb_string_append_length(str, term->scale_op.string.text, term->scale_op.string.len);
			str = write_expr_to_string(str, term->scale, flags);
		}
	case_end;
	case_ast_node(op, AsmMemoryOperand, node);
		str = gb_string_appendc(str, "[");
		if (op->segment_override != nullptr) {
			str = write_expr_to_string(str, op->segment_override, flags);
			str = gb_string_appendc(str, ":");
		}
		for_array(i, op->terms) {
			Ast *term = op->terms[i];
			GB_ASSERT(term->kind == Ast_AsmMemoryTerm);
			Token tok = term->AsmMemoryTerm.op;
			if (i > 0 || tok.kind != Token_Add) {
				str = gb_string_appendc(str, " ");
				str = gb_string_append_length(str, tok.string.text, tok.string.len);
				str = gb_string_appendc(str, " ");
			}
			str = write_expr_to_string(str, term, flags);
		}
		str = gb_string_appendc(str, "]");
		if (op->type != nullptr) {
			str = gb_string_appendc(str, ":");
			str = write_expr_to_string(str, op->type, flags);
		}
	case_end;
	}

	return str;
}

gb_internal gbString expr_to_string(Ast *expression) {
	return write_expr_to_string(gb_string_make(heap_allocator(), ""), expression, ExprString_ShortLiterals);
}
gb_internal gbString expr_to_string(Ast *expression, gbAllocator allocator) {
	return write_expr_to_string(gb_string_make(allocator, ""), expression, ExprString_ShortLiterals);
}
gb_internal gbString expr_to_string_exact(Ast *expression) {
	return write_expr_to_string(gb_string_make(heap_allocator(), ""), expression, 0);
}
gb_internal gbString expr_to_string_exact(Ast *expression, gbAllocator allocator) {
	return write_expr_to_string(gb_string_make(allocator, ""), expression, 0);
}
gb_internal gbString expr_to_string_shorthand(Ast *expression) {
	return write_expr_to_string(gb_string_make(heap_allocator(), ""), expression, true);
}
