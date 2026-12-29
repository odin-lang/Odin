gb_internal void check_stmt(CheckerContext *ctx, Ast *node, u32 flags);

// NOTE(bill): 'content_name' is for debugging and error messages
gb_internal Type *check_init_variable(CheckerContext *ctx, Entity *e, Operand *operand, String context_name) {
	if (operand->mode == Addressing_Invalid ||
		operand->type == t_invalid ||
		e->type == t_invalid) {

		if (operand->mode == Addressing_Builtin) {
			ERROR_BLOCK();
			gbString expr_str = expr_to_string(operand->expr);

			error(operand->expr,
			      "Cannot assign built-in procedure '%s' in %.*s",
			      expr_str,
			      LIT(context_name));

			error_line("\tBuilt-in procedures are implemented by the compiler and might not be actually instantiated procedure\n");

			operand->mode = Addressing_Invalid;

			gb_string_free(expr_str);
		}


		if (operand->mode == Addressing_ProcGroup) {
			if (e->type == nullptr) {
				error(operand->expr, "Cannot determine type from overloaded procedure '%.*s'", LIT(operand->proc_group->token.string));
			} else {
				check_assignment(ctx, operand, e->type, str_lit("variable assignment"));
				if (operand->mode != Addressing_Type) {
					return operand->type;
				}
			}
		}

		if (e->type == nullptr) {
			e->type = t_invalid;
		}
		return nullptr;
	}

	if (e->kind == Entity_Variable) {
		e->Variable.init_expr = operand->expr;
	}

	if (operand->mode == Addressing_Type) {
		if (e->type != nullptr && is_type_typeid(e->type) && !is_type_polymorphic(operand->type)) {
			add_type_info_type(ctx, operand->type);
			add_type_and_value(ctx, operand->expr, Addressing_Value, e->type, exact_value_typeid(operand->type));
			return e->type;
		} else {
			ERROR_BLOCK();

			gbString t = type_to_string(operand->type);
			defer (gb_string_free(t));
			if (is_type_polymorphic(operand->type)) {
				error(operand->expr, "Cannot assign a non-specialized polymorphic type '%s' to variable '%.*s'", t, LIT(e->token.string));
			} else {
				error(operand->expr, "Cannot assign a type '%s' to variable '%.*s'", t, LIT(e->token.string));
			}
			if (e->type == nullptr) {
				error_line("\tThe type of the variable '%.*s' cannot be inferred as a type and does not have a default type\n", LIT(e->token.string));
			}
			e->type = operand->type;
			return nullptr;
		}
	}

	if (e->type == nullptr) {

		// NOTE(bill): Use the type of the operand
		Type *t = operand->type;
		if (is_type_untyped(t)) {
			if (is_type_untyped_uninit(t)) {
				error(e->token, "Invalid use of --- in %.*s", LIT(context_name));
				e->type = t_invalid;
				return nullptr;
			} else if (t == t_invalid || is_type_untyped_nil(t)) {
				error(e->token, "Invalid use of untyped nil in %.*s", LIT(context_name));
				e->type = t_invalid;
				return nullptr;
			}
			t = default_type(t);
		}
		if (is_type_polymorphic(t)) {
			Entity *e2 = entity_of_node(operand->expr);
			if (e2 == nullptr) {
				e->type = t_invalid;
				return nullptr;
			}
			if (e2->state.load() != EntityState_Resolved) {
				e->type = t;
				return nullptr;
			}
			gbString str = type_to_string(t);
			defer (gb_string_free(str));
			error(operand->expr, "Invalid use of a non-specialized polymorphic type '%s' in %.*s", str, LIT(context_name));
			e->type = t_invalid;
			return nullptr;
		} else if (is_type_empty_union(t)) {
			gbString str = type_to_string(t);
			defer (gb_string_free(str));
			error(e->token, "An empty union '%s' cannot be instantiated in %.*s", str, LIT(context_name));
			e->type = t_invalid;
			return nullptr;
		}
		GB_ASSERT(is_type_typed(t));
		e->type = t;
	}

	e->parent_proc_decl = ctx->curr_proc_decl;

	check_assignment(ctx, operand, e->type, context_name);
	if (operand->mode == Addressing_Invalid) {
		return nullptr;
	}

	return e->type;
}

gb_internal void check_init_variables(CheckerContext *ctx, Entity **lhs, isize lhs_count, Slice<Ast *> const &inits, String context_name) {
	if ((lhs == nullptr || lhs_count == 0) && inits.count == 0) {
		return;
	}


	// NOTE(bill): If there is a bad syntax error, rhs > lhs which would mean there would need to be
	// an extra allocation
	TEMPORARY_ALLOCATOR_GUARD();
	auto operands = array_make<Operand>(temporary_allocator(), 0, 2*lhs_count);
	check_unpack_arguments(ctx, lhs, lhs_count, &operands, inits, UnpackFlag_AllowOk|UnpackFlag_AllowUndef);

	isize rhs_count = operands.count;
	isize max = gb_min(lhs_count, rhs_count);
	for (isize i = 0; i < max; i++) {
		Entity *e = lhs[i];
		DeclInfo *d = decl_info_of_entity(e);
		Operand *o = &operands[i];
		check_init_variable(ctx, e, o, context_name);
		if (d != nullptr) {
			d->init_expr = o->expr;
		}
	}
	if (rhs_count > 0 && lhs_count != rhs_count) {
		error(lhs[0]->token, "Assignment count mismatch '%td' = '%td'", lhs_count, rhs_count);
	}
}


gb_internal void override_entity_in_scope(Entity *original_entity, Entity *new_entity) {
	// NOTE(bill): The original_entity's scope may not be same scope that it was inserted into
	// e.g. file entity inserted into its package scope
	String original_name = original_entity->token.string;
	auto original_intern = entity_interned_name(original_entity);
	u32 hash = original_entity->interned_name_hash.load();

	Scope *found_scope = nullptr;
	Entity *found_entity = nullptr;
	scope_lookup_parent(original_entity->scope, original_intern, &found_scope, &found_entity, hash);
	if (found_scope == nullptr) {
		return;
	}

	// IMPORTANT NOTE(bill, 2021-04-10): Overriding behaviour was flawed in that the
	// original entity was still used check checked, but the checking was only
	// relying on "constant" data such as the Entity.type and Entity.Constant.value
	//
	// Therefore two things can be done: the type can be assigned to state that it
	// has been "evaluated" and the variant data can be copied across

	rw_mutex_lock(&found_scope->mutex);
	scope_map_replace(&found_scope->elements, original_intern, hash, new_entity);
	rw_mutex_unlock(&found_scope->mutex);

	original_entity->flags |= EntityFlag_Overridden;
	original_entity->type = new_entity->type;
	original_entity->kind = new_entity->kind;
	original_entity->decl_info = new_entity->decl_info;
	original_entity->aliased_of = new_entity;

	original_entity->identifier.store(new_entity->identifier);

	if (original_entity->identifier.load() != nullptr &&
	    original_entity->identifier.load()->kind == Ast_Ident) {
		original_entity->identifier.load()->Ident.entity = new_entity;
	}

	// IMPORTANT NOTE(bill, 2021-04-10): copy only the variants
	// This is most likely NEVER required, but it does not at all hurt to keep
	isize offset = cast(u8 *)&original_entity->Dummy.start - cast(u8 *)original_entity;
	isize size = gb_size_of(*original_entity) - offset;
	gb_memmove(cast(u8 *)original_entity + offset, cast(u8 *)new_entity + offset, size);
}

gb_internal bool entity_declares_polymorphic_record(Entity *e) {
	DeclInfo *d = decl_info_of_entity(e);
	Ast *init = d != nullptr ? unparen_expr(d->init_expr) : nullptr;
	if (init != nullptr && init->kind == Ast_StructType) {
		return init->StructType.polymorphic_params != nullptr;
	}
	if (init != nullptr && init->kind == Ast_UnionType) {
		return init->UnionType.polymorphic_params != nullptr;
	}
	return false;
}

gb_internal bool call_always_yields_type(Entity *callee) {
	if (callee->kind == Entity_TypeName) {
		return entity_declares_polymorphic_record(callee);
	}
	if (callee->kind != Entity_Builtin) {
		return false;
	}
	switch (callee->Builtin.id) {
	case BuiltinProc_type_of:
	case BuiltinProc_soa_struct:
	case BuiltinProc_type_base_type:
	case BuiltinProc_type_core_type:
	case BuiltinProc_type_elem_type:
	case BuiltinProc_type_convert_variants_to_pointers:
	case BuiltinProc_type_integer_to_unsigned:
	case BuiltinProc_type_integer_to_signed:
	case BuiltinProc_type_merge:
	case BuiltinProc_type_field_type:
	case BuiltinProc_type_union_tag_type:
	case BuiltinProc_type_bit_set_elem_type:
	case BuiltinProc_type_bit_set_underlying_type:
	case BuiltinProc_type_bit_set_backing_type:
	case BuiltinProc_type_variant_type_of:
	case BuiltinProc_type_proc_parameter_type:
	case BuiltinProc_type_proc_return_type:
		return true;
	}
	return false;
}

gb_internal void alias_polymorphic_record(Entity *e, Entity *record) {
	DeclInfo *decl = decl_info_of_entity(e);
	if (decl != nullptr && decl->attributes.count > 0) {
		error(decl->attributes[0], "Constant alias declarations cannot have attributes");
	}
	override_entity_in_scope(e, record);
}

gb_internal bool check_override_as_type_due_to_aliasing(CheckerContext *ctx, Entity *e, Entity *entity, Ast *init, Type *named_type) {
	if (entity != nullptr && entity->kind == Entity_TypeName) {
		// @TypeAliasingProblem
		// NOTE(bill, 2022-02-03): This is used to solve the problem caused by type aliases
		// being "confused" as constants
		//
		//         A :: B
		//         C :: proc "c" (^A)
		//         B :: struct {x: C}
		//
		//     A gets evaluated first, and then checks B.
		//     B then checks C.
		//     C then tries to check A which is unresolved but thought to be a constant.
		//     Therefore within C's check, A errs as "not a type".
		//
		// This is because a const declaration may or may not be a type and this cannot
		// be determined from a syntactical standpoint.
		// This check allows the compiler to override the entity to be checked as a type.
		//
		// There is no problem if B is prefixed with the `#type` helper enforcing at
		// both a syntax and semantic level that B must be a type.
		//
		//         A :: #type B
		//
		// This approach is not fool proof and can fail in case such as:
		//
		//         X :: type_of(x)
		//         X :: Foo(int).Type
		//
		// Since even these kind of declarations may cause weird checking cycles.
		// For the time being, these are going to be treated as an unfortunate error
		// until there is a proper delaying system to try declaration again if they
		// have failed.

		if (e->type != nullptr && is_type_typed(e->type)) {
			return false;
		}

		e->kind = Entity_TypeName;
		check_type_decl(ctx, e, init, named_type);
		return true;
	}
	return false;
}

gb_internal void check_proc_decl(CheckerContext *ctx, Entity *e, DeclInfo *d);

gb_internal bool check_try_override_const_decl(CheckerContext *ctx, Entity *e, Entity *entity, Ast *init, Type *named_type) {
	if (entity == nullptr) {
	retry_proc_lit:;
		init = unparen_expr(init);
		if (init == nullptr) {
			return false;
		}
		if (init->kind == Ast_TernaryWhenExpr) {
			ast_node(we, TernaryWhenExpr, init);
			if (we->cond == nullptr) {
				return false;
			}
			if (we->cond->tav.value().kind != ExactValue_Bool) {
				return false;
			}
			init = we->cond->tav.value().value_bool ? we->x : we->y;
			goto retry_proc_lit;
		} if (init->kind == Ast_ProcLit) {
			// NOTE(bill, 2024-07-04): Override as a procedure entity because this could be within a `when` statement
			e->kind = Entity_Procedure;
			e->type = nullptr;
			DeclInfo *d = decl_info_of_entity(e);
			init_decl_info_proc(d, init);
			check_proc_decl(ctx, e, d);
			return true;
		}

		return false;
	}
	switch (entity->kind) {
	case Entity_TypeName:
		if (check_override_as_type_due_to_aliasing(ctx, e, entity, init, named_type)) {
			return true;
		}
		break;
	case Entity_Builtin:
		if (e->type != nullptr) {
			return false;
		}
		e->kind = Entity_Builtin;
		e->Builtin.id = entity->Builtin.id;
		e->type = t_invalid;
		return true;
	}

	if (e->type != nullptr && entity->type != nullptr) {
		Operand x = {};
		x.type = entity->type;
		x.mode = Addressing_Variable;
		if (!check_is_assignable_to(ctx, &x, e->type)) {
			return false;
		}
	}

	// NOTE(bill): Override aliased entity
	switch (entity->kind) {
	case Entity_ProcGroup:
	case Entity_Procedure:
		override_entity_in_scope(e, entity);
		return true;
	}
	return false;
}

gb_internal void check_init_constant(CheckerContext *ctx, Entity *e, Operand *operand) {
	if (operand->mode == Addressing_Invalid ||
		operand->type == t_invalid ||
		e->type == t_invalid) {
		if (e->type == nullptr) {
			e->type = t_invalid;
		}
		return;
	}

	if (operand->mode != Addressing_Constant) {
		Entity *entity = entity_of_node(operand->expr);
		if (check_try_override_const_decl(ctx, e, entity, operand->expr, nullptr)) {
			return;
		}
	}

	if (operand->mode != Addressing_Constant) {
		gbString str = expr_to_string(operand->expr);
		error(operand->expr, "'%s' is not a compile-time known constant", str);
		gb_string_free(str);
		if (e->type == nullptr) {
			e->type = t_invalid;
		}
		return;
	}

	if (e->type == nullptr) { // NOTE(bill): type inference
		e->type = operand->type;
	}

	check_assignment(ctx, operand, e->type, str_lit("constant declaration"));
	if (operand->mode == Addressing_Invalid) {
		return;
	}

	if (is_type_proc(e->type)) {
		error(e->token, "Illegal declaration of a constant procedure value");
	}
	if (is_type_any(e->type)) {
		error(e->token, "Illegal declaration of a constant 'any' value");
	}

	e->parent_proc_decl = ctx->curr_proc_decl;

	e->Constant.value = operand->value;
}


gb_internal bool is_type_distinct(Ast *node) {
	for (;;) {
		if (node == nullptr) {
			return false;
		}
		if (node->kind == Ast_ParenExpr) {
			node = node->ParenExpr.expr;
		} else if (node->kind == Ast_HelperType) {
			node = node->HelperType.type;
		} else {
			break;
		}
	}

	switch (node->kind) {
	case Ast_DistinctType:
		return true;

	case Ast_StructType:
	case Ast_UnionType:
	case Ast_EnumType:
	case Ast_ProcType:
	case Ast_BitFieldType:
		return true;

	case Ast_PointerType:
	case Ast_ArrayType:
	case Ast_DynamicArrayType:
	case Ast_MapType:
		return false;
	}
	return false;
}

gb_internal Ast *remove_type_alias_clutter(Ast *node) {
	for (;;) {
		if (node == nullptr) {
			return nullptr;
		}
		if (node->kind == Ast_ParenExpr) {
			node = node->ParenExpr.expr;
		} else if (node->kind == Ast_DistinctType) {
			node = node->DistinctType.type;
		} else {
			return node;
		}
	}
}

gb_internal Type *clone_enum_type(CheckerContext *ctx, Type *original_enum_type, Type *named_type) {
	// NOTE(bill, 2022-02-05): Stupid edge case for `distinct` declarations
	//
	//         X :: enum {A, B, C}
	//         Y :: distinct X
	//
	// To make Y be just like X, it will need to copy the elements of X and change their type
	// so that they match Y rather than X.
	GB_ASSERT(original_enum_type != nullptr);
	GB_ASSERT(named_type != nullptr);
	GB_ASSERT(original_enum_type->kind == Type_Enum);
	GB_ASSERT(named_type->kind == Type_Named);

	Scope *parent = original_enum_type->Enum.scope->parent;
	Scope *scope = create_scope(nullptr, parent);


	Type *et = alloc_type_enum();
	et->Enum.base_type = original_enum_type->Enum.base_type;
	et->Enum.min_value = original_enum_type->Enum.min_value;
	et->Enum.max_value = original_enum_type->Enum.max_value;
	et->Enum.min_value_index = original_enum_type->Enum.min_value_index;
	et->Enum.max_value_index = original_enum_type->Enum.max_value_index;
	et->Enum.scope = scope;

	auto fields = array_make<Entity *>(permanent_allocator(), original_enum_type->Enum.fields.count);
	for_array(i, fields) {
		Entity *old = original_enum_type->Enum.fields[i];

		Entity *e = alloc_entity_constant(scope, old->token, named_type, old->Constant.value);
		e->file = old->file;
		e->identifier = clone_ast(old->identifier);
		e->flags |= EntityFlag_Visited;
		e->state = EntityState_Resolved;
		e->Constant.flags = old->Constant.flags;
		e->Constant.docs = old->Constant.docs;
		e->Constant.comment = old->Constant.comment;

		fields[i] = e;
		add_entity(ctx, scope, nullptr, e);
		add_entity_use(ctx, e->identifier, e);
	}
	et->Enum.fields = fields;
	return et;
}

gb_internal void check_blank_decl_attributes(Entity *e, DeclInfo *d, AttributeContext *ac) {
	if (d == nullptr || !is_blank_ident(e->token)) {
		return;
	}

	bool is_foreign = false;
	char const *kind = "type";
	if (e->kind == Entity_Procedure) {
		is_foreign = e->Procedure.is_foreign;
		kind = is_foreign ? "foreign procedure" : "procedure";
	} else if (e->kind == Entity_Variable) {
		is_foreign = e->Variable.is_foreign;
		kind = is_foreign ? "foreign variable" : "variable";
	}

	for (Ast *attr : d->attributes) {
		if (attr->kind != Ast_Attribute) continue;
		for (Ast *elem : attr->Attribute.elems) {
			Ast *field = elem->kind == Ast_FieldValue ? elem->FieldValue.field : elem;
			if (field->kind != Ast_Ident) continue;
			String name = field->Ident.token.string;

			bool needs_symbol = false;
			if (name == "export") {
				needs_symbol = ac->is_export;
			} else if (name == "require") {
				needs_symbol = ac->require_declaration;
			} else {
				needs_symbol = name == "test"                  ||
				               name == "init"                  ||
				               name == "fini"                  ||
				               name == "instrumentation_enter" ||
				               name == "instrumentation_exit"  ||
				               name == "link_name"             ||
				               name == "linkage"               ||
				               name == "link_section"          ||
				               name == "raddbg_type_view";
			}
			if (!needs_symbol) continue;

			if (name == "test") {
				error(e->token, "@(test) procedures require a name");
			} else {
				ERROR_BLOCK();
				error(e->token, "An @(%.*s) %s must not use a blank identifier as its name", LIT(name), kind);
				if (name == "require" && is_foreign) {
					error_line("\tSuggestion: Use the foreign symbol's name, or keep any name and set @(link_name=\"...\")\n");
				}
			}

			ac->test                  = false;
			ac->init                  = false;
			ac->fini                  = false;
			ac->is_export             = false;
			ac->require_declaration   = false;
			ac->instrumentation_enter = false;
			ac->instrumentation_exit  = false;
			ac->link_name             = {};
			ac->linkage               = {};
			ac->link_section          = {};
			ac->raddbg_type_view      = false;
			return;
		}
	}
}

gb_internal void check_type_decl(CheckerContext *ctx, Entity *e, Ast *init_expr, Type *def) {
	GB_ASSERT(e->type == nullptr);

	Ast *alias = unparen_expr(init_expr);
	if (alias != nullptr && (alias->kind == Ast_Ident || alias->kind == Ast_SelectorExpr)) {
		Entity *record = check_entity_from_ident_or_selector(ctx, alias, false);
		if (record != nullptr && record != e && record->kind == Entity_TypeName && entity_declares_polymorphic_record(record)) {
			check_entity_decl(ctx, record, nullptr, nullptr);
			alias_polymorphic_record(e, record);
			return;
		}
	}

	DeclInfo *decl = decl_info_of_entity(e);

	bool is_distinct = is_type_distinct(init_expr);
	Ast *te = remove_type_alias_clutter(init_expr);
	e->type = t_invalid;
	String name = e->token.string;
	Type *named = alloc_type_named(name, nullptr, e);
	if (def != nullptr && def->kind == Type_Named) {
		def->Named.base = named;
	}
	e->type = named;

	if (!is_distinct) {
		e->TypeName.is_type_alias = true;
	}

	check_type_path_push(ctx, e);
	Type *bt = check_type_expr(ctx, te, named);
	check_type_path_pop(ctx);

	Type *base = base_type(bt);
	if (base == nullptr) {
		// `bt` is a named type that is still being checked, e.g. a cycle back through a
		// pointer or slice, so chain to it and let it resolve when it does.
		base = bt;
	} else if (is_distinct && bt->kind == Type_Named && base->kind == Type_Enum) {
		base = clone_enum_type(ctx, base, named);
	}
	named->Named.base = base;

	if (is_distinct) {
		if (is_type_typeid(e->type)) {
			error(init_expr, "'distinct' cannot be applied to 'typeid'");
			is_distinct = false;
		} else if (is_type_any(e->type)) {
			error(init_expr, "'distinct' cannot be applied to 'any'");
			is_distinct = false;
		} else if (is_type_simd_vector(e->type) || is_type_soa_pointer(e->type)) {
			gbString str = type_to_string(e->type);
			error(init_expr, "'distinct' cannot be applied to '%s'", str);
			gb_string_free(str);
			is_distinct = false;
		}
	} else {
		if (is_type_typeid(e->type)) {
			error(init_expr, "'typeid' cannot be aliased");
		} else if (is_type_any(e->type)) {
			error(init_expr, "'any' cannot be aliased");
		}
	}

	if (!is_distinct) {
		e->type = bt;
		named->Named.base = bt;
	}

	e->TypeName.is_type_alias = !is_distinct;

	if (decl->type_expr != nullptr) {
		Type *t = check_type(ctx, decl->type_expr);
		if (t != nullptr && !is_type_typeid(t)) {
			Operand operand = {};
			operand.mode = Addressing_Type;
			operand.type = e->type;
			operand.expr = init_expr;
			check_assignment(ctx, &operand, t, str_lit("constant declaration"));
		}
	}

	if (decl != nullptr) {
		AttributeContext ac = {};
		check_decl_attributes(ctx, decl->attributes, type_decl_attribute, &ac);
		check_blank_decl_attributes(e, decl, &ac);

		e->deprecated_message = ac.deprecated_message;

		if (e->kind == Entity_TypeName && ac.objc_class != "") {
			ctx->info->uses_objc.store(true, std::memory_order_relaxed);
			e->TypeName.objc_class_name = ac.objc_class;

			if (ac.objc_is_implementation) {
				e->TypeName.objc_is_implementation = ac.objc_is_implementation;
				e->TypeName.objc_superclass        = ac.objc_superclass;
				e->TypeName.objc_ivar              = ac.objc_ivar;
				e->TypeName.objc_context_provider  = ac.objc_context_provider;

				mutex_lock(&ctx->info->objc_class_name_mutex);
				bool class_exists = string_map_get(&ctx->info->objc_class_by_name, ac.objc_class) != nullptr;
				if (!class_exists) {
					string_map_set(&ctx->info->objc_class_by_name, ac.objc_class, e->type);
					array_add(&ctx->info->objc_class_implementations, e);
				}
				mutex_unlock(&ctx->info->objc_class_name_mutex);
				if (class_exists) {
					error(e->token, "@(objc_class) name '%.*s' has already been used elsewhere", LIT(ac.objc_class));
				}

				GB_ASSERT(e->TypeName.objc_ivar == nullptr || e->TypeName.objc_ivar->kind == Type_Named);

				// Enqueue the contex_provider proc to be checked after it is resolved
				if (e->TypeName.objc_context_provider != nullptr) {
					mpsc_enqueue(&ctx->checker->procs_with_objc_context_provider_to_check, e);
				}

				// TODO(harold): I think there's a Check elsewhere in the checker for checking cycles.
				//					See about moving this to the right location.
				// Ensure superclass hierarchy are all Objective-C classes and does not cycle

				// NOTE(harold): We check for superclass unconditionally (before checking if super is null)
				//				 because this should be the case 99.99% of the time. Not subclassing something that
				//				 is, or is the child of, NSObject means the objc runtime messaging will not properly work on this type.
				TypeSet super_set{};
				type_set_init(&super_set, 8);
				defer (type_set_destroy(&super_set));

				type_set_update(&super_set, e->type);

				Type *super = ac.objc_superclass;
				while (super != nullptr) {
					if (super->kind != Type_Named) {
						error(e->token, "@(objc_superclass) Referenced type must be a named struct");
						break;
					}

					if (type_set_update(&super_set, super)) {
						error(e->token, "@(objc_superclass) Superclass hierarchy cycle encountered");
						break;
					}

					check_single_global_entity(ctx->checker, super->Named.type_name, super->Named.type_name->decl_info);

					Type* named_type = base_named_type(super);
					GB_ASSERT(named_type->kind == Type_Named);

					if (!is_type_objc_object(named_type)) {
						error(e->token, "@(objc_superclass) Superclass '%.*s' must be an Objective-C class", LIT(named_type->Named.name));
						break;
					}

					if (named_type->Named.type_name->TypeName.objc_class_name == "") {
						error(e->token, "@(objc_superclass) Superclass '%.*s' must have a valid @(objc_class) attribute", LIT(named_type->Named.name));
						break;
					}

					super = named_type->Named.type_name->TypeName.objc_superclass;
				}
			} else {
				if (ac.objc_ivar != nullptr) {
					error(e->token, "@(objc_ivar) may only be applied when the @(obj_implement) attribute is also applied");
				} else if (ac.objc_context_provider != nullptr) {
					error(e->token, "@(objc_context_provider) may only be applied when the @(obj_implement) attribute is also applied");
				}
			}

			if (type_size_of(e->type) > 0) {
				error(e->token, "@(objc_class) marked type must be of zero size");
			}
		} else if (ac.objc_is_implementation) {
			error(e->token, "@(objc_implement) may only be applied when the @(objc_class) attribute is also applied");
		}

		if (ac.raddbg_type_view) {
			RaddbgTypeView type_view = {};
			type_view.type = e->type;
			type_view.view = ac.raddbg_type_view_string;
			mpsc_enqueue(&ctx->info->raddbg_type_views_queue, type_view);
		}
	}


	// using decl
	if (decl->is_using) {
		error(init_expr, "'using' an enum declaration is not allowed, prefer using implicit selector expressions e.g. '.A'");
	}
}


gb_internal void check_const_decl(CheckerContext *ctx, Entity *e, Ast *type_expr, Ast *init, Type *named_type) {
	GB_ASSERT(e->type == nullptr);
	GB_ASSERT(e->kind == Entity_Constant);
	init = unparen_expr(init);

	if (e->flags & EntityFlag_Visited) {
		e->type = t_invalid;
		return;
	}
	e->flags |= EntityFlag_Visited;

	if (type_expr) {
		e->type = check_type(ctx, type_expr);
		if (are_types_identical(e->type, t_typeid)) {
			e->type = nullptr;
			e->kind = Entity_TypeName;
			check_type_decl(ctx, e, init, named_type);
			return;
		}
	}

	Operand operand = {};

	if (init != nullptr) {
		Entity *entity = check_entity_from_ident_or_selector(ctx, init, false);
		if (check_override_as_type_due_to_aliasing(ctx, e, entity, init, named_type)) {
			return;
		}
		if (init->kind == Ast_CallExpr && e->type == nullptr) {
			Entity *callee = check_entity_from_ident_or_selector(ctx, init->CallExpr.proc, false);
			if (callee != nullptr && callee->kind == Entity_Constant) {
				check_entity_decl(ctx, callee, nullptr, nullptr);
			}
			if (callee != nullptr && call_always_yields_type(callee)) {
				e->kind = Entity_TypeName;
				check_type_decl(ctx, e, init, named_type);
				return;
			}
		}
		entity = nullptr;
		if (init->kind == Ast_Ident) {
			entity = check_ident(ctx, &operand, init, nullptr, e->type, true);
		} else if (init->kind == Ast_SelectorExpr) {
			entity = check_selector(ctx, &operand, init, e->type);
		} else {
			check_expr_or_type(ctx, &operand, init, e->type);
			if (init->kind == Ast_CallExpr) {
				entity = init->CallExpr.entity_procedure_of;
			}
		}

		switch (operand.mode) {
		case Addressing_Type: {
			if (e->type != nullptr && !is_type_typeid(e->type)) {
				check_assignment(ctx, &operand, e->type, str_lit("constant declaration"));
			}

			e->kind = Entity_TypeName;
			e->type = nullptr;

			if (entity != nullptr && entity->type != nullptr &&
			    is_type_polymorphic_record_unspecialized(entity->type)) {
				alias_polymorphic_record(e, entity);
				return;
			}
			check_type_decl(ctx, e, ctx->decl->init_expr, named_type);
			return;
		}

		// NOTE(bill): Check to see if the expression it to be aliases
		case Addressing_Builtin:
			if (e->type != nullptr) {
				error(type_expr, "A constant alias of a built-in procedure may not have a type initializer");
			}
			e->kind = Entity_Builtin;
			e->Builtin.id = operand.builtin_id;
			e->type = t_invalid;
			return;

		case Addressing_ProcGroup:
			GB_ASSERT(operand.proc_group != nullptr);
			GB_ASSERT(operand.proc_group->kind == Entity_ProcGroup);
			// NOTE(bill, 2020-06-10): It is better to just clone the contents than overriding the entity in the scope
			// Thank goodness I made entities a tagged union to allow for this implace patching
			e->kind = Entity_ProcGroup;
			e->ProcGroup.entities = array_clone(heap_allocator(), operand.proc_group->ProcGroup.entities);
			return;
		}


		if (entity != nullptr) {
			if (e->type != nullptr) {
				Operand x = {};
				x.type = entity->type;
				x.mode = Addressing_Variable;
				if (entity->kind == Entity_Constant) {
					x.mode  = Addressing_Constant;
					x.value = entity->Constant.value;
				}
				if (!check_is_assignable_to(ctx, &x, e->type)) {
					gbString expr_str = expr_to_string(init);
					gbString op_type_str = type_to_string(entity->type);
					gbString type_str = type_to_string(e->type);
					error(e->token,
					      "Cannot assign '%s' of type '%s' to '%s'",
					      expr_str,
					      op_type_str,
					      type_str);

					gb_string_free(type_str);
					gb_string_free(op_type_str);
					gb_string_free(expr_str);
				}
			}

			// NOTE(bill): Override aliased entity
			switch (entity->kind) {
			case Entity_ProcGroup:
			case Entity_Procedure:
			case Entity_LibraryName:
			case Entity_ImportName:
				{
					DeclInfo *decl = decl_info_of_entity(e);
					if (decl != nullptr) {
						if (decl->attributes.count > 0) {
							error(decl->attributes[0], "Constant alias declarations cannot have attributes");
						}
					}

					override_entity_in_scope(e, entity);
					return;
				}
			}
		}
	}

	check_init_constant(ctx, e, &operand);

	if (operand.mode == Addressing_Invalid ||
		base_type(operand.type) == t_invalid) {
		gbString str = expr_to_string(init);
		error(init, "Invalid declaration value '%s'", str);
		gb_string_free(str);
	}


	DeclInfo *decl = decl_info_of_entity(e);
	if (decl != nullptr) {
		check_decl_attributes(ctx, decl->attributes, const_decl_attribute, nullptr);
	}
}


typedef bool TypeCheckSig(Type *t);
gb_internal bool sig_compare(TypeCheckSig *a, Type *x, Type *y) {
	x = core_type(x);
	y = core_type(y);
	return (a(x) && a(y));
}
gb_internal bool sig_compare(TypeCheckSig *a, TypeCheckSig *b, Type *x, Type *y) {
	x = core_type(x);
	y = core_type(y);
	if (a == b) {
		return sig_compare(a, x, y);
	}
	return ((a(x) && b(y)) || (b(x) && a(y)));
}

gb_internal bool signature_parameter_similar_enough(Type *x, Type *y) {
	if (is_type_bit_set(x)) {
		x = bit_set_to_int(x);
	}
	if (is_type_bit_set(y)) {
		y = bit_set_to_int(y);
	}

	if (sig_compare(is_type_pointer, x, y)) {
		return true;
	}
	if (sig_compare(is_type_multi_pointer, x, y)) {
		return true;
	}
	if (sig_compare(is_type_proc, x, y)) {
		return true;
	}

	if (sig_compare(is_type_integer, x, y)) {
		GB_ASSERT(core_type(x)->kind == Type_Basic);
		GB_ASSERT(core_type(y)->kind == Type_Basic);
		i64 sx = type_size_of(x);
		i64 sy = type_size_of(y);
		if (sx == sy) return true;
	}

	if (sig_compare(is_type_integer, is_type_boolean, x, y)) {
		GB_ASSERT(core_type(x)->kind == Type_Basic);
		GB_ASSERT(core_type(y)->kind == Type_Basic);
		i64 sx = type_size_of(x);
		i64 sy = type_size_of(y);
		if (sx == sy) return true;
	}
	if (sig_compare(is_type_cstring, is_type_u8_ptr, x, y)) {
		return true;
	}
	if (sig_compare(is_type_cstring, is_type_u8_multi_ptr, x, y)) {
		return true;
	}
	if (sig_compare(is_type_cstring16, is_type_u16_ptr, x, y)) {
		return true;
	}
	if (sig_compare(is_type_cstring16, is_type_u16_multi_ptr, x, y)) {
		return true;
	}

	if (sig_compare(is_type_uintptr, is_type_rawptr, x, y)) {
		return true;
	}

	if (sig_compare(is_type_proc, is_type_pointer, x, y)) {
		return true;
	}
	if (sig_compare(is_type_pointer, is_type_multi_pointer, x, y)) {
		return true;
	}
	if (sig_compare(is_type_proc, is_type_multi_pointer, x, y)) {
		return true;
	}

	if (sig_compare(is_type_slice, x, y)) {
		Type *s1 = core_type(x);
		Type *s2 = core_type(y);
		if (signature_parameter_similar_enough(s1->Slice.elem, s2->Slice.elem)) {
			return true;
		}
	}

	Type *x_base = base_type(x);
	Type *y_base = base_type(y);

	if (x_base == y_base) {
		return true;
	}

	if (x_base->kind == y_base->kind &&
	    x_base->kind == Type_Struct) {
		i64 xs = type_size_of(x_base);
		i64 ys = type_size_of(y_base);

		i64 xa = type_align_of(x_base);
		i64 ya = type_align_of(y_base);


		if (x_base->Struct.is_raw_union == y_base->Struct.is_raw_union &&
		    xs == ys && xa == ya) {
		    	if (xs > 16) {
		    		// @@ABI NOTE(bill): Just allow anything over 16-bytes to be allowed, because on all current ABIs
		    		// it will be passed by point
		    		// NOTE(bill): this must be changed when ABI changes
		    		return true;
		    	}
		    	if (x_base->Struct.is_raw_union) {
		    		return true;
		    	}
		    	if (x_base->Struct.fields.count == y_base->Struct.fields.count) {
		    		for (isize i = 0; i < x_base->Struct.fields.count; i++) {
		    			Entity *a = x_base->Struct.fields[i];
		    			Entity *b = y_base->Struct.fields[i];
		    			bool similar = signature_parameter_similar_enough(a->type, b->type);
		    			if (!similar) {
		    				// NOTE(bill): If the fields are not similar enough, then stop.
		    				goto end;
		    			}
		    		}
		    	}
		    	// HACK NOTE(bill): Allow this for the time begin until it actually becomes a practical problem
			return true;
		}
	}

end:;
	return are_types_identical(x, y);
}


gb_internal bool are_signatures_similar_enough(Type *a_, Type *b_) {
	GB_ASSERT(a_->kind == Type_Proc);
	GB_ASSERT(b_->kind == Type_Proc);
	TypeProc *a = &a_->Proc;
	TypeProc *b = &b_->Proc;

	if (a->param_count != b->param_count) {
		return false;
	}
	if (a->result_count != b->result_count) {
		return false;
	}

	if (a->c_vararg != b->c_vararg) {
		return false;
	}

	if (a->variadic != b->variadic) {
		return false;
	}

	if (a->variadic && a->variadic_index != b->variadic_index) {
		return false;
	}

	for (isize i = 0; i < a->param_count; i++) {
		Type *x = core_type(a->params->Tuple.variables[i]->type);
		Type *y = core_type(b->params->Tuple.variables[i]->type);

		if (x->kind == Type_BitSet && x->BitSet.underlying) {
			x = core_type(x->BitSet.underlying);
		}
		if (y->kind == Type_BitSet && y->BitSet.underlying) {
			y = core_type(y->BitSet.underlying);
		}

		// Allow a `#c_vararg args: ..any` with `#c_vararg args: ..foo`.
		if (a->variadic && i == a->variadic_index) {
			GB_ASSERT(x->kind == Type_Slice);
			GB_ASSERT(y->kind == Type_Slice);
			Type *x_elem = core_type(x->Slice.elem);
			Type *y_elem = core_type(y->Slice.elem);
			if (is_type_any(x_elem) || is_type_any(y_elem)) {
				continue;
			}
		}

		if (!signature_parameter_similar_enough(x, y)) {
			return false;
		}
	}
	for (isize i = 0; i < a->result_count; i++) {
		Type *x = core_type(a->results->Tuple.variables[i]->type);
		Type *y = core_type(b->results->Tuple.variables[i]->type);

		if (x->kind == Type_BitSet && x->BitSet.underlying) {
			x = core_type(x->BitSet.underlying);
		}
		if (y->kind == Type_BitSet && y->BitSet.underlying) {
			y = core_type(y->BitSet.underlying);
		}

		if (!signature_parameter_similar_enough(x, y)) {
			return false;
		}
	}

	return true;
}

gb_internal Entity *init_entity_foreign_library(CheckerContext *ctx, Entity *e) {
	Ast *ident = nullptr;
	Entity **foreign_library = nullptr;

	switch (e->kind) {
	case Entity_Procedure:
		ident = e->Procedure.foreign_library_ident;
		foreign_library = &e->Procedure.foreign_library;
		break;
	case Entity_Variable:
		ident = e->Variable.foreign_library_ident;
		foreign_library = &e->Variable.foreign_library;
		break;
	default:
		return nullptr;
	}

	if (ident == nullptr) {
		error(e->token, "foreign entities must declare which library they are from");
	} else if (ident->kind != Ast_Ident) {
		error(ident, "foreign library names must be an identifier");
	} else {
		String name = ident->Ident.token.string;
		Entity *found = scope_lookup(ctx->scope, ident->Ident.interned, ident->Ident.hash);
		if (found != nullptr) {
			found = resolve_alias_entity(ctx, found, nullptr);
		}

		if (found == nullptr) {
			if (is_blank_ident(name)) {
				// NOTE(bill): link against nothing
			} else {
				error(ident, "Undeclared name: %.*s", LIT(name));
			}
		} else if (found->kind != Entity_LibraryName) {
			error(ident, "'%.*s' cannot be used as a library name", LIT(name));
		} else {
			// TODO(bill): Extra stuff to do with library names?
			*foreign_library = found;
			found->flags |= EntityFlag_Used;
			add_entity_use(ctx, ident, found);
			return found;
		}
	}
	return nullptr;
}

gb_internal String handle_link_name(CheckerContext *ctx, Token token, String link_name, String link_prefix, String link_suffix) {
	String original_link_name = link_name;
	if (link_prefix.len > 0) {
		if (original_link_name.len > 0) {
			error(token, "'link_name' and 'link_prefix' cannot be used together");
		} else {
			isize len = link_prefix.len + token.string.len;
			u8 *name = gb_alloc_array(permanent_allocator(), u8, len+1);
			gb_memmove(name, &link_prefix[0], link_prefix.len);
			gb_memmove(name+link_prefix.len, &token.string[0], token.string.len);
			name[len] = 0;

			link_name = make_string(name, len);
		}
	}

	if (link_suffix.len > 0) {
		if (original_link_name.len > 0) {
			error(token, "'link_name' and 'link_suffix' cannot be used together");
		} else {
			String new_name = token.string;
			if (link_name != original_link_name) {
				new_name = link_name;
			}

			isize len = new_name.len + link_suffix.len;
			u8 *name = gb_alloc_array(permanent_allocator(), u8, len+1);
			gb_memmove(name, &new_name[0], new_name.len);
			gb_memmove(name+new_name.len, &link_suffix[0], link_suffix.len);
			name[len] = 0;
			link_name = make_string(name, len);
		}
	}
	return link_name;
}


gb_internal void check_objc_methods(CheckerContext *ctx, Entity *e, AttributeContext &ac) {
	if (!ac.objc_type) {
		return;
	}

	Type *t = ac.objc_type;
	GB_ASSERT(t->kind == Type_Named);	// NOTE(harold): This is already checked for at the attribute resolution stage.

	// Attempt to infer th objc_name automatically if the proc name contains
	// the type name objc_type's name, followed by an underscore, as a prefix.
	if (ac.objc_name.len == 0) {
		String proc_name = e->token.string;
		String type_name = t->Named.name;

		if (proc_name.len > type_name.len + 1 &&
			proc_name[type_name.len] == '_' &&
			str_eq(type_name, substring(proc_name, 0, type_name.len))
		) {
			ac.objc_name = substring(proc_name, type_name.len+1, proc_name.len);
		} else {
			error(e->token, "@(objc_name) requires that @(objc_type) be set or inferred "
							"by prefixing the proc name with the type and underscore: MyObjcType_myProcName :: proc().");
		}
	}

	Entity *tn = t->Named.type_name;
	GB_ASSERT(tn->kind == Entity_TypeName);

	// NOTE: Any file of the type's package may add methods to it, but only at file scope.
	if (tn->pkg != e->pkg || e->scope == nullptr || (e->scope->flags & (ScopeFlag_File|ScopeFlag_Pkg)) == 0) {
		error(e->token, "@(objc_name) attribute may only be applied to procedures at file scope within the same package as the type");
	} else {
		// Enable implementation by default if the class is an implementer too and
		// @objc_implement was not set to false explicitly in this proc.
		bool implement = tn->TypeName.objc_is_implementation;
		if( ac.objc_is_implementation && !tn->TypeName.objc_is_implementation ) {
			error(e->token, "Cannot apply @(objc_is_implement) to a procedure whose type does not also have @(objc_is_implement) set");
		}

		if (ac.objc_is_disabled_implement) {
			implement = false;
		}

		String objc_selector = ac.objc_selector != "" ? ac.objc_selector : ac.objc_name;

		if (e->kind == Entity_Procedure) {
			bool has_body = e->decl_info->proc_lit->ProcLit.body != nullptr;
			e->Procedure.is_objc_impl_or_import = implement || !has_body;
			e->Procedure.is_objc_class_method   = ac.objc_is_class_method;
			e->Procedure.objc_selector_name     = objc_selector;
			e->Procedure.objc_class             = tn;

			auto &proc = e->type->Proc;
			Type *first_param = proc.param_count > 0 ? proc.params->Tuple.variables[0]->type : t_untyped_nil;

			if (implement) {
				if( !has_body ) {
					error(e->token, "Procedures with @(objc_is_implement) must have a body");
				} else if (!tn->TypeName.objc_is_implementation) {
					error(e->token, "@(objc_is_implement) attribute may only be applied to procedures whose class also have @(objc_is_implement) applied");
				} else if (!ac.objc_is_class_method && !(first_param->kind == Type_Pointer && internal_check_is_assignable_to(t, first_param->Pointer.elem))) {
					error(e->token, "Objective-C instance methods implementations require the first parameter to be a pointer to the class type set by @(objc_type)");
				} else if (proc.calling_convention == ProcCC_Odin && !tn->TypeName.objc_context_provider) {
					error(e->token, "Objective-C methods with Odin calling convention can only be used with classes that have @(objc_context_provider) set");
				} else if (ac.objc_is_class_method && proc.calling_convention != ProcCC_CDecl) {
					error(e->token, "Objective-C class methods (objc_is_class_method=true) that have @objc_is_implementation can only use \"c\" calling convention");
				} else if (proc.result_count > 1) {
					error(e->token, "Objective-C method implementations may return at most 1 value");
				} else {
					// Always export unconditionally
					// NOTE(harold): This means check_objc_methods() MUST be called before
					//               e->Procedure.is_export is set in check_proc_decl()!
					if (ac.is_export) {
						error(e->token, "Explicit export not allowed when @(objc_implement) is set. It set exported implicitly");
					}
					if (ac.link_name != "") {
						error(e->token, "Explicit linkage not allowed when @(objc_implement) is set. It set to \"strong\" implicitly");
					}

					ac.is_export = true;
					ac.linkage   = STR_LIT("strong");

					auto method = ObjcMethodData{ ac, e };
					method.ac.objc_selector = objc_selector;

					CheckerInfo *info = ctx->info;
					mutex_lock(&info->objc_method_mutex);
					defer (mutex_unlock(&info->objc_method_mutex));

					Array<ObjcMethodData>* method_list = map_get(&info->objc_method_implementations, t);
					if (method_list) {
						array_add(method_list, method);
					} else {
						auto list = array_make<ObjcMethodData>(permanent_allocator(), 1, 8);
						list[0] = method;

						map_set(&info->objc_method_implementations, t, list);
					}
				}
			} else if (!has_body) {
				if (ac.objc_selector == "") {
					error(e->token, "The @(objc_selector) attribute is required for imported Objective-C methods");
					return;
				} else if (proc.calling_convention != ProcCC_CDecl) {
					error(e->token, "Imported Objective-C methods must use the \"c\" calling convention");
					return;
				} else if (tn->TypeName.objc_context_provider) {
					error(e->token, "Imported Objective-C class '%.*s' must not declare context providers.", LIT(tn->type->Named.name));
					return;
				} else if (tn->TypeName.objc_is_implementation) {
					error(e->token, "Imported Objective-C methods used in a class with @(objc_implement) is not allowed.");
					return;
				} else if (!ac.objc_is_class_method && !(first_param->kind == Type_Pointer && internal_check_is_assignable_to(t, first_param->Pointer.elem))) {
					error(e->token, "Objective-C instance methods require the first parameter to be a pointer to the class type set by @(objc_type)");
					return;
				}
			}
			else if(ac.objc_selector != "") {
				error(e->token, "@(objc_selector) may only be applied to procedures that are Objective-C method implementations or are imported.");
				return;
			}
		} else {
			GB_ASSERT(e->kind == Entity_ProcGroup);
			if (tn->TypeName.objc_is_implementation) {
				error(e->token, "Objective-C procedure groups cannot use the @(objc_implement) attribute.");
				return;
			}
		}


		mutex_lock(&global_type_name_objc_metadata_mutex);
		defer (mutex_unlock(&global_type_name_objc_metadata_mutex));

		if (!tn->TypeName.objc_metadata) {
			tn->TypeName.objc_metadata = create_type_name_obj_c_metadata();
		}
		auto *md = tn->TypeName.objc_metadata;
		mutex_lock(md->mutex);
		defer (mutex_unlock(md->mutex));

		if (!ac.objc_is_class_method) {
			bool ok = true;
			for (TypeNameObjCMetadataEntry const &entry : md->value_entries) {
				if (entry.interned.string() == ac.objc_name) {
					error(e->token, "Previous declaration of @(objc_name=\"%.*s\")", LIT(ac.objc_name));
					ok = false;
					break;
				}
			}
			if (ok) {
				array_add(&md->value_entries, TypeNameObjCMetadataEntry{string_interner_insert(ac.objc_name), e});
			}
		} else {
			bool ok = true;
			for (TypeNameObjCMetadataEntry const &entry : md->type_entries) {
				if (entry.interned.string() == ac.objc_name) {
					error(e->token, "Previous declaration of @(objc_name=\"%.*s\")", LIT(ac.objc_name));
					ok = false;
					break;
				}
			}
			if (ok) {
				array_add(&md->type_entries, TypeNameObjCMetadataEntry{string_interner_insert(ac.objc_name), e});
			}
		}
	}
}

gb_internal void check_target_feature_attributes(AttributeContext &ac, Entity *entity, Type *type) {
	GB_ASSERT(type->kind == Type_Proc);
	TypeProc *pt = &type->Proc;
	if (ac.require_target_feature.len != 0 && ac.enable_target_feature.len != 0) {
		error(entity->token, "A procedure cannot have both @(require_target_feature=\"...\") and @(enable_target_feature=\"...\")");
	}

	if (build_context.strict_target_features && ac.enable_target_feature.len != 0) {
		ac.require_target_feature = ac.enable_target_feature;
		ac.enable_target_feature.len = 0;
	}

	if (ac.require_target_feature.len != 0) {
		pt->require_target_feature = ac.require_target_feature;
		String invalid;
		if (!check_target_feature_is_valid_globally(ac.require_target_feature, &invalid)) {
			error(entity->token, "Required target feature '%.*s' is not a valid target feature", LIT(invalid));
		} else if (!check_target_feature_is_enabled(ac.require_target_feature, nullptr)) {
			entity->flags |= EntityFlag_Disabled;
		}
	} else if (ac.enable_target_feature.len != 0) {

		// NOTE: disallow wasm, features on that arch are always global to the module.
		if (is_arch_wasm()) {
			error(entity->token, "@(enable_target_feature=\"...\") is not allowed on wasm, features for wasm must be declared globally");
		}

		pt->enable_target_feature = ac.enable_target_feature;
		String invalid;
		if (!check_target_feature_is_valid_globally(ac.enable_target_feature, &invalid)) {
			error(entity->token, "Procedure enabled target feature '%.*s' is not a valid target feature", LIT(invalid));
		}
	}
}

gb_internal void add_link_name_use(CheckerInfo *info, String name, Entity *e, DeclInfo *d, LinkNameUseKind kind) {
	mutex_lock(&info->foreign_mutex);
	array_add(&info->link_names, LinkNameUse{name, e, d, kind});
	mutex_unlock(&info->foreign_mutex);
}

gb_internal GB_COMPARE_PROC(link_name_use_cmp) {
	LinkNameUse const *x = cast(LinkNameUse const *)a;
	LinkNameUse const *y = cast(LinkNameUse const *)b;
	i32 cmp = string_compare(x->name, y->name);
	if (cmp != 0) {
		return cmp;
	}
	if (x->kind != y->kind) {
		// NOTE(sobex): sort Procedure before ForeignProcedure
		return i32_cmp(y->kind, x->kind);
	}
	if (x->entity != y->entity) {
		return entity_source_order_cmp(x->entity, y->entity);
	}
	return 0;
}
gb_internal void check_link_name_uses(Checker *c) {
	auto &uses = c->info.link_names;
	array_sort(uses, link_name_use_cmp);

	LinkNameUse *first = nullptr;
	for (isize i = 0; i < uses.count; i++) {
		LinkNameUse *u = &uses[i];
		if (i > 0 && uses[i-1].name != u->name) {
			first = nullptr;
		} else if (i > 0 && uses[i-1].entity == u->entity) {
			continue;
		}
		String name = u->name;
		bool is_entry_name = name == "main" || (name == "wmain" && build_context.metrics.os == TargetOs_windows);
		bool runtime_defines_entry = !build_context.no_entry_point || build_context.build_mode == BuildMode_DynamicLibrary;
		if (is_entry_name && runtime_defines_entry && u->kind != LinkNameUse_Variable) {
			if (u->kind == LinkNameUse_ForeignProcedure || u->entity->pkg->kind != Package_Runtime) {
				error(u->decl->proc_lit, "The link name '%.*s' is reserved for internal use", LIT(name));
			}
			continue;
		}
		if (first == nullptr) {
			first = u;
			continue;
		}
		if (build_context.workspace) {
			// packages checked together may be of different programs, so a link name may be used by each
			continue;
		}

		Entity *e = u->entity;
		Entity *f = first->entity;

		TokenPos pos = f->token.pos;

		Type *this_type = base_type(e->type);
		Type *other_type = base_type(f->type);

		switch (u->kind) {
		case LinkNameUse_ForeignProcedure:
			if (is_type_proc(this_type) && is_type_proc(other_type)) {
				if (!are_signatures_similar_enough(this_type, other_type)) {
					error(u->decl->proc_lit,
					      "Redeclaration of foreign procedure '%.*s' with different type signatures\n"
					      "\tat %s",
					      LIT(name), token_pos_to_string(pos));
				}
			} else if (!signature_parameter_similar_enough(this_type, other_type)) {
				error(u->decl->proc_lit,
				      "Foreign entity '%.*s' declared elsewhere with a different type\n"
				      "\tat %s",
				      LIT(name), token_pos_to_string(pos));
			}
			break;
		case LinkNameUse_Procedure:
			// TODO(bill): Better error message?
			error(u->decl->proc_lit,
			      "Non-unique linking name for procedure '%.*s'\n"
			      "\tother at %s",
			      LIT(name), token_pos_to_string(pos));
			break;
		case LinkNameUse_Variable:
			if (e->type == nullptr || f->type == nullptr || !signature_parameter_similar_enough(this_type, other_type)) {
				error(e->token,
				      "Foreign entity '%.*s' previously declared elsewhere with a different type\n"
				      "\tat %s",
				      LIT(name), token_pos_to_string(pos));
			}
			break;
		}
	}
}

gb_internal void check_foreign_procedure(CheckerContext *ctx, Entity *e, DeclInfo *d) {
	GB_ASSERT(e != nullptr);
	GB_ASSERT(e->kind == Entity_Procedure);
	add_link_name_use(ctx->info, e->Procedure.link_name, e, d, LinkNameUse_ForeignProcedure);
}

gb_internal void check_proc_decl(CheckerContext *ctx, Entity *e, DeclInfo *d) {
	GB_ASSERT(e->type == nullptr);
	if (d->proc_lit->kind != Ast_ProcLit) {
		// TOOD(bill): Better error message
		error(d->proc_lit, "Expected a procedure to check");
		return;
	}

	Type *proc_type = e->type;
	if (d->proc->gen_proc_type != nullptr) {
		proc_type = d->proc->gen_proc_type;
	} else {
		proc_type = alloc_type_proc(e->scope, nullptr, 0, nullptr, 0, false, default_calling_convention());
	}
	e->type = proc_type;
	ast_node(pl, ProcLit, d->proc_lit);

	check_open_scope(ctx, pl->type);
	defer (check_close_scope(ctx));
	ctx->scope->procedure_entity = e;

	Type *decl_type = nullptr;

	if (d->type_expr != nullptr) {
		decl_type = check_type(ctx, d->type_expr);
		if (!is_type_proc(decl_type)) {
			gbString str = type_to_string(decl_type);
			error(d->type_expr, "Expected a procedure type, got '%s'", str);
			gb_string_free(str);
		}
	}


	auto tmp_ctx = *ctx;
	tmp_ctx.allow_polymorphic_types = true;
	if (decl_type != nullptr) {
		tmp_ctx.type_hint = decl_type;
	}
	check_procedure_type(&tmp_ctx, proc_type, pl->type);

	if (decl_type != nullptr) {
		Operand x = {};
		x.type = e->type;
		x.mode = Addressing_Variable;
		if (!check_is_assignable_to(ctx, &x, decl_type)) {
			gbString expr_str = expr_to_string(d->proc_lit);
			gbString op_type_str = type_to_string(e->type);
			gbString type_str = type_to_string(decl_type);
			error(e->token,
			      "Cannot assign '%s' of type '%s' to '%s'",
			      expr_str,
			      op_type_str,
			      type_str);

			gb_string_free(type_str);
			gb_string_free(op_type_str);
			gb_string_free(expr_str);
		}
	}

	TypeProc *pt = &proc_type->Proc;
	AttributeContext ac = make_attribute_context(e->Procedure.link_prefix, e->Procedure.link_suffix);

	if (d != nullptr) {
		check_decl_attributes(ctx, d->attributes, proc_decl_attribute, &ac);
	}
	check_blank_decl_attributes(e, d, &ac);

	if (ac.test) {
		e->flags |= EntityFlag_Test;
	}
	if (ac.init && ac.fini) {
		error(e->token, "A procedure cannot be both declared as @(init) and @(fini)");
	} else if (ac.init) {
		e->flags |= EntityFlag_Init;
	} else if (ac.fini) {
		e->flags |= EntityFlag_Fini;
	}

	if (build_context.disable_init_fini && (e->flags & (EntityFlag_Init|EntityFlag_Fini))) {
		error(e->token, "@(init) and @(fini) have been disabled with '-disable-init-fini'");
	}

	if (ac.set_cold) {
		e->flags |= EntityFlag_Cold;
	}
	e->Procedure.optimization_mode = cast(ProcedureOptimizationMode)ac.optimization_mode;

	check_objc_methods(ctx, e, ac);

	check_target_feature_attributes(ac, e, proc_type);

	switch (e->Procedure.optimization_mode) {
	case ProcedureOptimizationMode_None:
		if (pl->inlining == ProcInlining_inline) {
			error(e->token, "#force_inline cannot be used in conjunction with the attribute 'optimization_mode' with neither \"none\" nor \"minimal\"");
		}
		break;
	}

	// NOTE(harold): For Objective-C method implementations, this must happen after
	//				 check_objc_methods() is called as it re-sets ac.is_export to true unconditionally.
	//				 The same is true for the linkage, set below.
	e->Procedure.entry_point_only = ac.entry_point_only;
	e->Procedure.is_export = ac.is_export;

	bool has_instrumentation = false;
	if (pl->body == nullptr) {
		has_instrumentation = false;
		if (ac.no_instrumentation != Instrumentation_Default) {
			error(e->token, "@(no_instrumentation) is not allowed on foreign procedures");
		}
	} else {
		AstFile *file = e->token.pos.file_id ? global_files[e->token.pos.file_id] : nullptr;
		if (file) {
			has_instrumentation = (file->flags & AstFile_NoInstrumentation) == 0;
		}

		switch (ac.no_instrumentation) {
		case Instrumentation_Enabled:  has_instrumentation = true; break;
		case Instrumentation_Default:  break;
		case Instrumentation_Disabled: has_instrumentation = false;  break;
		}
	}

	auto const is_valid_instrumentation_call = [](Type *type) -> bool {
		if (type == nullptr || type->kind != Type_Proc) {
			return false;
		}
		if (type->Proc.calling_convention != ProcCC_Contextless) {
			return false;
		}
		if (type->Proc.result_count != 0) {
			return false;
		}
		if (type->Proc.param_count != 3) {
			return false;
		}
		Type *p0 = type->Proc.params->Tuple.variables[0]->type;
		Type *p1 = type->Proc.params->Tuple.variables[1]->type;
		Type *p3 = type->Proc.params->Tuple.variables[2]->type;
		return is_type_rawptr(p0) && is_type_rawptr(p1) && are_types_identical(p3, t_source_code_location);
	};

	static char const *instrumentation_proc_type_str = "proc \"contextless\" (proc_address: rawptr, call_site_return_address: rawptr, loc: runtime.Source_Code_Location)";

	if (ac.instrumentation_enter && ac.instrumentation_exit) {
		error(e->token, "A procedure cannot be marked with both @(instrumentation_enter) and @(instrumentation_exit)");

		has_instrumentation = false;
		e->flags |= EntityFlag_Require;
	} else if (ac.instrumentation_enter) {
		init_core_source_code_location(ctx->checker);
		if (!is_valid_instrumentation_call(e->type)) {
			init_core_source_code_location(ctx->checker);
			gbString s = type_to_string(e->type);
			error(e->token, "@(instrumentation_enter) procedures must have the type '%s', got %s", instrumentation_proc_type_str, s);
			gb_string_free(s);
		}
		if ((e->scope->flags & (ScopeFlag_File|ScopeFlag_Pkg)) == 0) {
			error(e->token, "@(instrumentation_enter) procedures must be declared at the file scope");
		}
		MUTEX_GUARD(&ctx->info->instrumentation_mutex);
		if (ctx->info->instrumentation_enter_entity != nullptr) {
			error(e->token, "@(instrumentation_enter) has already been set");
		} else {
			ctx->info->instrumentation_enter_entity = e;
		}

		has_instrumentation = false;
		e->flags |= EntityFlag_Require;
	} else if (ac.instrumentation_exit) {
		init_core_source_code_location(ctx->checker);
		if (!is_valid_instrumentation_call(e->type)) {
			gbString s = type_to_string(e->type);
			error(e->token, "@(instrumentation_exit) procedures must have the type '%s', got %s", instrumentation_proc_type_str, s);
			gb_string_free(s);
		}
		if ((e->scope->flags & (ScopeFlag_File|ScopeFlag_Pkg)) == 0) {
			error(e->token, "@(instrumentation_exit) procedures must be declared at the file scope");
		}
		MUTEX_GUARD(&ctx->info->instrumentation_mutex);
		if (ctx->info->instrumentation_exit_entity != nullptr) {
			error(e->token, "@(instrumentation_exit) has already been set");
		} else {
			ctx->info->instrumentation_exit_entity = e;
		}

		has_instrumentation = false;
		e->flags |= EntityFlag_Require;
	}

	e->Procedure.has_instrumentation = has_instrumentation;

	e->Procedure.no_sanitize_address = ac.no_sanitize_address;
	e->Procedure.no_sanitize_memory  = ac.no_sanitize_memory;
	e->Procedure.no_sanitize_thread  = ac.no_sanitize_thread;

	e->Procedure.fast_math_flags = ac.fast_math_flags;

	e->Procedure.futex = cast(ProcedureFutex)ac.futex;
	e->Procedure.synchronizes        = ac.synchronizes;
	e->Procedure.synchronizes_shared = ac.synchronizes_shared;
	if (ac.futex == ProcedureFutex_None && ac.futex_parameter.len != 0) {
		error(e->token, "@(futex_parameter) can only be used with @(futex)");
	}
	if (ac.futex != ProcedureFutex_None) {
		Entity *param = nullptr;
		if (pt->param_count > 0) {
			for_array(i, pt->params->Tuple.variables) {
				Entity *v = pt->params->Tuple.variables[i];
				if (ac.futex_parameter.len == 0 || v->token.string == ac.futex_parameter) {
					param = v;
					e->Procedure.futex_parameter = cast(i32)i;
					break;
				}
			}
		}
		if (param == nullptr && ac.futex_parameter.len != 0) {
			error(e->token, "@(futex_parameter) names '%.*s', which is not a parameter of '%.*s'", LIT(ac.futex_parameter), LIT(e->token.string));
		} else if (param == nullptr || !is_type_pointer(param->type) || !(is_type_integer(type_deref(param->type)) || is_type_polymorphic(type_deref(param->type)))) {
			error(e->token, "A procedure with @(futex) must take a pointer to an integer as its first parameter, or the one @(futex_parameter) names, which is what it waits on or wakes");
		}
	}

	e->deprecated_message = ac.deprecated_message;
	e->warning_message = ac.warning_message;
	ac.link_name = handle_link_name(ctx, e->token, ac.link_name, ac.link_prefix, ac.link_suffix);

	if (ac.link_section.len > 0) {
		e->Procedure.link_section = ac.link_section;
	}

	if (ac.has_disabled_proc) {
		if (ac.disabled_proc) {
			e->flags |= EntityFlag_Disabled;
		}
		Type *t = base_type(e->type);
		GB_ASSERT(t->kind == Type_Proc);
		if (t->Proc.result_count != 0) {
			error(e->token, "Procedure with the 'disabled' attribute may not have any return values");
		}
	}

	// NOTE(harold): See export/linkage note above(where is_export is assigned) regarding Objective-C method implementations
	bool is_foreign = e->Procedure.is_foreign;
	bool is_export  = e->Procedure.is_export;

	if (ac.linkage.len != 0) {
		     if (ac.linkage == "internal")  { e->flags |= EntityFlag_CustomLinkage_Internal; }
		else if (ac.linkage == "strong")    { e->flags |= EntityFlag_CustomLinkage_Strong;   }
		else if (ac.linkage == "weak")      { e->flags |= EntityFlag_CustomLinkage_Weak;     }
		else if (ac.linkage == "link_once") { e->flags |= EntityFlag_CustomLinkage_LinkOnce; }

		if (is_foreign && (e->flags & EntityFlag_CustomLinkage_Internal)) {
			error(e->token, "A foreign procedure may not have an \"internal\" linkage");
		}
	}

	if (ac.require_declaration) {
		e->flags |= EntityFlag_Require;
		pl->inlining = ProcInlining_no_inline;
	}


	if (e->pkg != nullptr && e->token.string == "main" && !build_context.no_entry_point) {
		if (e->pkg->kind != Package_Runtime) {
			if (pt->param_count != 0 ||
			    pt->result_count != 0) {
				gbString str = type_to_string(proc_type);
				error(e->token, "Procedure type of 'main' was expected to be 'proc()', got %s", str);
				gb_string_free(str);
			}
			if (build_context.bedrock) {
				switch (pt->calling_convention) {
				case ProcCC_Odin:
				case ProcCC_Contextless:
					// Okay
					break;
				default:
					error(e->token, "Procedure 'main' cannot have a custom calling convention beyond \"odin\" and \"contextless\" with '-bedrock'");
					pt->calling_convention = ProcCC_Odin;
					break;
				}

			} else {
				if (pt->calling_convention != default_calling_convention()) {
					error(e->token, "Procedure 'main' cannot have a custom calling convention");
				}
				pt->calling_convention = default_calling_convention();

			}

			if (e->pkg->kind == Package_Init) {
				mutex_lock(&ctx->info->entry_point_mutex);
				Entity *prev_entry_point = ctx->info->entry_point;
				if (prev_entry_point == nullptr) {
					ctx->info->entry_point = e;
				}
				mutex_unlock(&ctx->info->entry_point_mutex);
				if (prev_entry_point != nullptr) {
					begin_error_block();
					error(e->token, "Redeclaration of the entry point procedure 'main'");
					error_line("\tSuggestion: Is this a single-file package? If so, try compiling using the `-file` flag.\n");
					end_error_block();
				}
			}
		}
	}

	if (is_foreign && is_export) {
		error(pl->type, "A foreign procedure cannot have an 'export' tag");
	}

	if (pt->is_polymorphic) {
		if (pl->body == nullptr) {
			error(e->token, "Polymorphic procedures must have a body");
		}

		if (is_foreign) {
			error(e->token, "A foreign procedure cannot be a polymorphic");
			return;
		}
	}

	if (pl->body != nullptr) {
		if (is_foreign) {
			error(pl->body, "A foreign procedure cannot have a body");
		}
		// if (proc_type->Proc.c_vararg) {
		// 	error(pl->body, "A procedure with a '#c_vararg' field cannot have a body and must be foreign");
		// }

		d->scope = ctx->scope;

		GB_ASSERT(pl->body->kind == Ast_BlockStmt);
		if (!pt->is_polymorphic) {
			check_procedure_later(ctx->checker, ctx->file, e->token, d, proc_type, pl->body, pl->tags);
		}
	} else if (!is_foreign && !e->Procedure.is_objc_impl_or_import) {
		if (e->Procedure.is_export) {
			error(e->token, "Foreign export procedures must have a body");
		} else {
			error(e->token, "Only a foreign procedure cannot have a body");
		}
	}

	if (ac.require_results) {
		if (pt->result_count == 0) {
			error(pl->type, "'require_results' is not needed on a procedure with no results");
		} else {
			pt->require_results = true;
		}
	} else if (d->foreign_require_results && pt->result_count != 0) {
		pt->require_results = true;
	}

	if (ac.link_name.len > 0) {
		String ln = ac.link_name;
		e->Procedure.link_name = ln;
		if (ln == "memcpy" ||
		    ln == "memmove" ||
		    ln == "mem_copy" ||
		    ln == "mem_copy_non_overlapping") {
			e->Procedure.is_memcpy_like = true;
		}
	}

	if (ac.deferred_procedure.entity != nullptr) {
		e->Procedure.deferred_procedure = ac.deferred_procedure;
		mpsc_enqueue(&ctx->checker->procs_with_deferred_to_check, e);
	}

	if (is_foreign) {
		String name = e->token.string;
		if (e->Procedure.link_name.len > 0) {
			name = e->Procedure.link_name;
		}
		Entity *foreign_library = init_entity_foreign_library(ctx, e);
		e->Procedure.is_foreign = true;
		e->Procedure.link_name = name;
		e->Procedure.foreign_library = foreign_library;

		if (is_arch_wasm() && foreign_library != nullptr) {
			// NOTE(bill): this must be delayed because the foreign import paths might not be evaluated yet until much later
			mpsc_enqueue(&ctx->info->foreign_decls_to_check, e);
		} else if (!e->Procedure.is_objc_impl_or_import) {
			check_foreign_procedure(ctx, e, d);
		}
	} else {
		String name = e->token.string;
		if (e->Procedure.link_name.len > 0) {
			name = e->Procedure.link_name;
		}
		if (e->Procedure.link_name.len > 0 || is_export) {
			add_link_name_use(ctx->info, name, e, d, LinkNameUse_Procedure);
		}
	}

	if (e->Procedure.link_name.len > 0 ) {
		e->flags |= EntityFlag_CustomLinkName;
	}
}

gb_internal void check_global_variable_decl(CheckerContext *ctx, Entity *e, Ast *type_expr, Ast *init_expr) {
	GB_ASSERT(e->type == nullptr);
	GB_ASSERT(e->kind == Entity_Variable);

	if (e->flags & EntityFlag_Visited) {
		e->type = t_invalid;
		return;
	}
	e->flags |= EntityFlag_Visited;

	AttributeContext ac = make_attribute_context(e->Variable.link_prefix, e->Variable.link_suffix);
	ac.init_expr_list_count = init_expr != nullptr ? 1 : 0;

	DeclInfo *decl = decl_info_of_entity(e);
	GB_ASSERT(decl == ctx->decl);
	if (decl != nullptr) {
		check_decl_attributes(ctx, decl->attributes, var_decl_attribute, &ac);
	}
	check_blank_decl_attributes(e, decl, &ac);

	if (ac.require_declaration) {
		e->flags |= EntityFlag_Require;
		mpsc_enqueue(&ctx->info->required_global_variable_queue, e);
	}


	e->Variable.thread_local_model = ac.thread_local_model;
	e->Variable.is_export = ac.is_export;
	e->Variable.custom_align = ac.align;
	e->flags &= ~EntityFlag_Static;
	if (ac.is_static) {
		error(e->token, "@(static) is not supported for global variables, nor required");
	}
	if (ac.rodata) {
		e->Variable.is_rodata = true;
	}
	ac.link_name = handle_link_name(ctx, e->token, ac.link_name, ac.link_prefix, ac.link_suffix);

	if (is_arch_wasm() && e->Variable.thread_local_model.len != 0) {
		e->Variable.thread_local_model.len = 0;
		// NOTE(bill): ignore this message for the time being
		// error(e->token, "@(thread_local) is not supported for this target platform");
	}
	if(build_context.no_thread_local) {
		e->Variable.thread_local_model.len = 0;
	}

	String context_name = str_lit("variable declaration");

	if (type_expr != nullptr) {
		e->type = check_type(ctx, type_expr);
	}
	if (e->type != nullptr) {
		if (is_type_polymorphic(base_type(e->type))) {
			gbString str = type_to_string(e->type);
			defer (gb_string_free(str));
			error(e->token, "Invalid use of a polymorphic type '%s' in %.*s", str, LIT(context_name));
			e->type = t_invalid;
		} else if (is_type_empty_union(e->type)) {
			gbString str = type_to_string(e->type);
			defer (gb_string_free(str));
			error(e->token, "An empty union '%s' cannot be instantiated in %.*s", str, LIT(context_name));
			e->type = t_invalid;
		}
	}


	if (e->Variable.is_foreign) {
		if (init_expr != nullptr) {
			error(e->token, "A foreign variable declaration cannot have a default value");
		}
		init_entity_foreign_library(ctx, e);
		if (is_arch_wasm() && e->Variable.foreign_library != nullptr) {
			error(e->token, "A foreign variable declaration can not be scoped to a module and must be declared in a 'foreign {' (without a library) block");
		}
	}
	if (ac.link_name.len > 0) {
		e->Variable.link_name = ac.link_name;
	}
	if (ac.link_section.len > 0) {
		e->Variable.link_section = ac.link_section;
	}

	if (e->Variable.is_foreign || e->Variable.is_export) {
		String name = e->token.string;
		if (e->Variable.link_name.len > 0) {
			name = e->Variable.link_name;
		}

		add_link_name_use(ctx->info, name, e, decl, LinkNameUse_Variable);
	}

	if (e->Variable.link_name.len > 0) {
		e->flags |= EntityFlag_CustomLinkName;
	}

	if (init_expr == nullptr) {
		if (type_expr == nullptr) {
			e->type = t_invalid;
		}
		return;
	}

	Operand o = {};
	check_expr_with_type_hint(ctx, &o, init_expr, e->type);
	if (check_vet_shadowing_assignment(ctx->checker, e, init_expr)) {
		error(e->token, "Illegal declaration cycle of `%.*s`", LIT(e->token.string));
		o.mode = Addressing_Invalid;
		o.type = t_invalid;
		e->type = t_invalid;
	}
	check_init_variable(ctx, e, &o, str_lit("variable declaration"));
	if (e->Variable.is_rodata && o.mode != Addressing_Constant) {
		ERROR_BLOCK();
		error(o.expr, "Variables declared with @(rodata) must have constant initialization");
		Ast *expr = unparen_expr(o.expr);
		if (is_type_struct(e->type) && expr && expr->kind == Ast_CompoundLit) {
			ast_node(cl, CompoundLit, expr);
			for (Ast *elem_ : cl->elems) {
				Ast *elem = elem_;
				if (elem->kind == Ast_FieldValue) {
					elem = elem->FieldValue.value;
				}
				elem = unparen_expr(elem);

				Entity *e = entity_of_node(elem);
				if (elem->tav.mode != Addressing_Constant && e == nullptr && elem->kind != Ast_ProcLit) {
					Token tok = ast_token(elem);
					TokenPos pos = tok.pos;
					gbString s = type_to_string(type_of_expr(elem));
					error_line("%s Element is not constant, which is required for @(rodata), of type %s\n", token_pos_to_string(pos), s);
					gb_string_free(s);
				}
			}
		}
	}

	check_rtti_type_disallowed(e->token, e->type, "A variable declaration is using a type, %s, which has been disallowed");
}

gb_internal void check_proc_group_decl(CheckerContext *ctx, Entity *pg_entity, DeclInfo *d) {
	GB_ASSERT(pg_entity->kind == Entity_ProcGroup);
	auto *pge = &pg_entity->ProcGroup;
	String proc_group_name = pg_entity->token.string;

	ast_node(pg, ProcGroup, d->init_expr);

	pge->entities = array_make<Entity*>(permanent_allocator(), 0, pg->args.count);

	// NOTE(bill): This must be set here to prevent cycles in checking if someone
	// places the entity within itself
	pg_entity->type = t_invalid;

	PtrSet<Entity *> entity_set = {};
	ptr_set_init(&entity_set, 2*pg->args.count);

	for (Ast *arg_ : pg->args) {
		Ast *arg = arg_;
		Entity *e = nullptr;
		Operand o = {};
		if (arg->kind == Ast_BinaryExpr && arg->BinaryExpr.op.kind == Token_where) {
			Ast *cond_expr = arg->BinaryExpr.right;
			Operand cond = {};
			check_expr(ctx, &cond, cond_expr);
			if (cond.mode != Addressing_Invalid) {
				if (cond.mode != Addressing_Constant || !is_type_boolean(cond.type) || cond.value.kind != ExactValue_Bool) {
					error(arg, "Expected a constant binary expression for the 'where' clause");
				} else if (!cond.value.value_bool) {
					continue;
				}
			}

			arg = arg->BinaryExpr.left;
		}

		bool prev_in_proc_group_decl = ctx->in_proc_group_decl;
		ctx->in_proc_group_decl = true;
		if (arg->kind == Ast_Ident) {
			e = check_ident(ctx, &o, arg, nullptr, nullptr, true);
		} else if (arg->kind == Ast_SelectorExpr) {
			e = check_selector(ctx, &o, arg, nullptr);
		}
		ctx->in_proc_group_decl = prev_in_proc_group_decl;
		if (e == nullptr) {
			error(arg, "Expected a valid entity name in procedure group, got %.*s", LIT(ast_strings[arg->kind]));
			continue;
		}
		if (e->kind == Entity_Variable) {
			if (!is_type_proc(e->type)) {
				gbString s = type_to_string(e->type);
				defer (gb_string_free(s));
				error(arg, "Expected a procedure, got %s", s);
				continue;
			}
		} else if (e->kind == Entity_Builtin) {
			error(arg, "Built-in procedures cannot be used in procedure groups");
			continue;
		} else if (e->kind != Entity_Procedure) {
			error(arg, "Expected a procedure entity");
			continue;
		}

		if (ptr_set_update(&entity_set, e)) {
			error(arg, "Previous use of `%.*s` in procedure group", LIT(e->token.string));
			continue;
		}
		array_add(&pge->entities, e);
	}

	ptr_set_destroy(&entity_set);

	// NOTE(bill, 2026-10-01): an invalid overload is dropped from this group only, as others may be using that procedure
	auto invalid = array_make<bool>(temporary_allocator(), pge->entities.count);
	for (isize j = 0; j < pge->entities.count; j++) {
		invalid[j] = false;
	}

	for (isize j = 0; j < pge->entities.count; j++) {
		Entity *p = pge->entities[j];
		if (p->type == t_invalid || invalid[j]) {
			// NOTE(bill): This invalid overload has already been handled
			continue;
		}

		if (p->flags & EntityFlag_Disabled) {
			continue;
		}

		String name = p->token.string;

		for (isize k = j+1; k < pge->entities.count; k++) {
			Entity *q = pge->entities[k];
			GB_ASSERT(p != q);

			bool is_invalid = false;
			bool different_results = false;

			TokenPos pos = q->token.pos;

			if (q->type == nullptr || q->type == t_invalid || invalid[k]) {
				continue;
			}

			if (q->flags & EntityFlag_Disabled) {
				continue;
			}

			ProcTypeOverloadKind kind = are_proc_types_overload_safe(p->type, q->type);
			bool both_have_where_clauses = false;
			if (p->decl_info != nullptr && q->decl_info != nullptr &&
			    p->decl_info->proc_lit != nullptr && q->decl_info->proc_lit != nullptr) {
				GB_ASSERT(p->decl_info->proc_lit->kind == Ast_ProcLit);
				GB_ASSERT(q->decl_info->proc_lit->kind == Ast_ProcLit);
				auto pl = &p->decl_info->proc_lit->ProcLit;
				auto ql = &q->decl_info->proc_lit->ProcLit;

				// Allow collisions if the procedures both have 'where' clauses and are both polymorphic
				bool pw = pl->where_token.kind != Token_Invalid && is_type_polymorphic(p->type, true);
				bool qw = ql->where_token.kind != Token_Invalid && is_type_polymorphic(q->type, true);
				both_have_where_clauses = pw && qw;
			}

			if (!both_have_where_clauses) switch (kind) {
			case ProcOverload_Identical:
				is_invalid = true;
				break;
			// case ProcOverload_CallingConvention:
				// is_invalid = true;
				// break;
			case ProcOverload_ParamVariadic:
				is_invalid = true;
				break;
			case ProcOverload_ResultCount:
			case ProcOverload_ResultTypes:
				is_invalid = true;
				different_results = true;
				break;
			case ProcOverload_Polymorphic:
				break;
			case ProcOverload_ParamCount:
			case ProcOverload_ParamTypes:
			case ProcOverload_ParamConstant:
			case ProcOverload_TargetFeatures:
				// This is okay :)
				break;

			}

			if (is_invalid) {
				// NOTE(bill): only now, as the error block is shared by every thread
				ERROR_BLOCK();
				if (different_results) {
					error(p->token, "Overloaded procedure '%.*s' has the same parameters but different results in the procedure group '%.*s'", LIT(name), LIT(proc_group_name));
				} else {
					error(p->token, "Overloaded procedure '%.*s' has the same type as another procedure in the procedure group '%.*s'", LIT(name), LIT(proc_group_name));
				}
				error_line("\tprevious procedure at %s\n", token_pos_to_string(pos));
				invalid[k] = true;
			}
		}
	}
	isize valid_count = 0;
	for (isize j = 0; j < pge->entities.count; j++) {
		if (!invalid[j]) {
			pge->entities[valid_count++] = pge->entities[j];
		}
	}
	pge->entities.count = valid_count;

	AttributeContext ac = {};
	check_decl_attributes(ctx, d->attributes, proc_group_attribute, &ac);
	check_objc_methods(ctx, pg_entity, ac);
}

gb_internal void check_asm_group_decl(CheckerContext *ctx, Entity *asm_entity, DeclInfo *d) {
	GB_ASSERT(asm_entity->kind == Entity_ProcGroup);
	auto *pge = &asm_entity->ProcGroup;
	String proc_group_name = asm_entity->token.string;

	ast_node(pg, AsmGroup, d->init_expr);

	pge->entities = array_make<Entity*>(permanent_allocator(), 0, pg->args.count);

	// NOTE(bill): This must be set here to prevent cycles in checking if someone
	// places the entity within itself
	asm_entity->type = t_invalid;

	PtrSet<Entity *> entity_set = {};
	ptr_set_init(&entity_set, 2*pg->args.count);

	for (Ast *arg_ : pg->args) {
		Ast *arg = arg_;
		Entity *e = nullptr;
		Operand o = {};
		if (arg->kind == Ast_BinaryExpr && arg->BinaryExpr.op.kind == Token_where) {
			Ast *cond_expr = arg->BinaryExpr.right;
			Operand cond = {};
			check_expr(ctx, &cond, cond_expr);
			if (cond.mode != Addressing_Invalid) {
				if (cond.mode != Addressing_Constant || !is_type_boolean(cond.type) || cond.value.kind != ExactValue_Bool) {
					error(arg, "Expected a constant binary expression for the 'where' clause");
				} else if (!cond.value.value_bool) {
					continue;
				}
			}

			arg = arg->BinaryExpr.left;
		}

		Ast *prev_hint = ctx->asm_template_hint;
		ctx->asm_template_hint = arg;
		if (arg->kind == Ast_Ident) {
			e = check_ident(ctx, &o, arg, nullptr, nullptr, true);
		} else if (arg->kind == Ast_SelectorExpr) {
			e = check_selector(ctx, &o, arg, nullptr);
		}
		ctx->asm_template_hint = prev_hint;
		if (e == nullptr) {
			error(arg, "Expected a valid entity name in asm template group, got %.*s", LIT(ast_strings[arg->kind]));
			continue;
		}
		if (e->kind != Entity_AsmTemplate) {
			error(arg, "Expected an asm template");
			continue;
		}

		if (ptr_set_update(&entity_set, e)) {
			error(arg, "Previous use of `%.*s` in asm template group", LIT(e->token.string));
			continue;
		}
		array_add(&pge->entities, e);
	}

	ptr_set_destroy(&entity_set);

	for (isize j = 0; j < pge->entities.count; j++) {
		Entity *p = pge->entities[j];
		if (p->type == t_invalid) {
			// NOTE(bill): This invalid overload has already been handled
			continue;
		}

		if (p->flags & EntityFlag_Disabled) {
			continue;
		}

		String name = p->token.string;

		for (isize k = j+1; k < pge->entities.count; k++) {
			Entity *q = pge->entities[k];
			GB_ASSERT(p != q);

			bool is_invalid = false;

			TokenPos pos = q->token.pos;

			if (q->type == nullptr || q->type == t_invalid) {
				continue;
			}

			ERROR_BLOCK();

			if (q->flags & EntityFlag_Disabled) {
				continue;
			}

			ProcTypeOverloadKind kind = are_proc_types_overload_safe(p->type, q->type);
			bool both_have_where_clauses = false;
			// NOTE(bill): asm template do not have `where` clauses

			if (!both_have_where_clauses) switch (kind) {
			case ProcOverload_Identical:
				error(p->token, "Overloaded asm template '%.*s' has the same type as another asm template in the asm template group '%.*s'", LIT(name), LIT(proc_group_name));
				is_invalid = true;
				break;
			// case ProcOverload_CallingConvention:
				// error(p->token, "Overloaded asm template '%.*s' has the same type as another asm template in the asm template group '%.*s'", LIT(name), LIT(proc_group_name));
				// is_invalid = true;
				// break;
			case ProcOverload_ParamVariadic:
				error(p->token, "Overloaded asm template '%.*s' has the same type as another asm template in the asm template group '%.*s'", LIT(name), LIT(proc_group_name));
				is_invalid = true;
				break;
			case ProcOverload_ResultCount:
			case ProcOverload_ResultTypes:
				error(p->token, "Overloaded asm template '%.*s' has the same parameters but different results in the asm template group '%.*s'", LIT(name), LIT(proc_group_name));
				is_invalid = true;
				break;
			case ProcOverload_Polymorphic:
				break;
			case ProcOverload_ParamCount:
			case ProcOverload_ParamTypes:
			case ProcOverload_ParamConstant:
			case ProcOverload_TargetFeatures:
				// This is okay :)
				break;

			}

			if (is_invalid) {
				error_line("\tprevious asm template at %s\n", token_pos_to_string(pos));
				q->type = t_invalid;
			}
		}
	}

	AttributeContext ac = {};
	check_decl_attributes(ctx, d->attributes, proc_group_attribute, &ac);
	check_objc_methods(ctx, asm_entity, ac);
}

gb_internal void add_deps_from_child_to_parent(DeclInfo *decl);

#include "check_asm.cpp"

gb_internal void check_entity_decl(CheckerContext *ctx, Entity *e, DeclInfo *d, Type *named_type) {
	if (e->state == EntityState_Resolved)  {
		return;
	}
	GlobalWhenTrialEntityScope trial_scope = {};
	if (global_when_trial != nullptr && !global_when_trial_begin_entity(e, &trial_scope)) {
		return;
	}
	defer (global_when_trial_end_entity(&trial_scope));

	// NOTE(bill): checked by whichever thread claims it first; any other that needs it meanwhile waits for it
	i32 owner = 0;
	if (!e->checking_thread.compare_exchange_strong(owner, cast(i32)current_thread_index() + 1)) {
		if (thread_wait_for_owner(&e->checking_thread, owner, owner)) {
			return;
		}
		// NOTE: this thread is checking it already, or the thread checking it waits for this one
		error(e->token, "Illegal declaration cycle of `%.*s`", LIT(e->token.string));
		return;
	}
	if (e->state == EntityState_Resolved) {
		// NOTE: another thread finished it before this one claimed it
		e->checking_thread.store(0);
		futex_broadcast(&e->checking_thread);
		return;
	}

	bool is_lazy = (e->flags & EntityFlag_Lazy) != 0;
	GlobalEntityTimingFrame timing_frame = global_entity_timing_begin(e);

	String name = e->token.string;

	if (e->type != nullptr || e->state != EntityState_Unresolved) {
		error(e->token, "Illegal declaration cycle of `%.*s`", LIT(name));
	} else {
		GB_ASSERT(e->state == EntityState_Unresolved);
		if (d == nullptr) {
			d = decl_info_of_entity(e);
			if (d == nullptr) {
				// TODO(bill): Err here?
				e->type = t_invalid;
				e->state = EntityState_Resolved;
				set_base_type(named_type, t_invalid);
				goto end;
			}
		}

		CheckerContext c = *ctx;
		ErrorInstantiations prev_instantiations = global_error_context.instantiations;
		defer (global_error_context.instantiations = prev_instantiations);
		if (d->scope->flags & ScopeFlag_File) {
			// NOTE(bill): a global is checked in a context of its own file, never in that of whatever needed it first,
			// which may be in another file or package, or a procedure body (nor is it part of its instantiation).
			// Only the cycle detection carries over.
			global_error_context.instantiations = {};
			CheckerTypePath *type_path = c.type_path;
			UntypedExprInfoMap *untyped = c.untyped;
			gb_zero_size(&c.pkg, gb_size_of(CheckerContext) - gb_offset_of(CheckerContext, pkg));
			add_curr_ast_file(&c, d->scope->file);
			c.type_path = type_path;
			c.untyped = untyped;
		}
		c.scope = d->scope;
		c.decl  = d;
		c.type_level = 0;
		c.curr_proc_calling_convention = ProcCC_Contextless;

		// NOTE: a file scope's is set from its own file and shared by every thread, see `create_scope_from_file`
		bool set_context = (c.scope->flags & ScopeFlag_File) == 0;
		u32 prev_flags = c.scope->flags;
		defer (if (set_context) {
			c.scope->flags = prev_flags;
		});
		if (set_context) {
			if (check_feature_flags(ctx, d->decl_node) & OptInFeatureFlag_GlobalContext) {
				c.scope->flags |= ScopeFlag_ContextDefined;
			} else {
				c.scope->flags &= ~cast(u32)ScopeFlag_ContextDefined;
			}
		}

		global_group_check_edge(ctx, e);

		e->parent_proc_decl = c.curr_proc_decl;
		e->state = EntityState_InProgress;
		bool track_cycle_path = false;
		switch (e->kind) {
		case Entity_Variable:
		case Entity_Constant:
		case Entity_TypeName:
			track_cycle_path = true;
			break;
		}
		if (track_cycle_path) {
			check_type_path_push(&c, e);
		}
		defer (if (track_cycle_path) {
			check_type_path_pop(&c);
		});

		switch (e->kind) {
		case Entity_Variable:
			check_global_variable_decl(&c, e, d->type_expr, d->init_expr);
			break;
		case Entity_Constant:
			check_const_decl(&c, e, d->type_expr, d->init_expr, named_type);

			if (build_context.fingerprint_mode != Fingerprint_Disabled && e->kind == Entity_Constant) {
				rw_mutex_shared_lock(&d->deps_mutex);
				defer (rw_mutex_shared_unlock(&d->deps_mutex));
				FOR_PTR_SET(dep, d->deps) {
					if (is_volatile_constant(dep)) {
						e->Constant.flags |= EntityConstantFlag_Volatile;
						break;
					}
				}
			}
			break;
		case Entity_TypeName: {
			check_type_decl(&c, e, d->init_expr, named_type);
			break;
		}
		case Entity_Procedure:
			check_proc_decl(&c, e, d);
			break;
		case Entity_ProcGroup:
			if (e->ProcGroup.is_asm_group) {
				check_asm_group_decl(&c, e, d);
			} else {
				check_proc_group_decl(&c, e, d);
			}
			break;

		case Entity_AsmTemplate:
			check_asm_template_from_entity(&c, e, d);
			break;
		}

		e->state = EntityState_Resolved;

		add_deps_from_child_to_parent(d);
	}
end:;
	global_entity_timing_end(timing_frame, e);
	// NOTE(bill): Add it to the list of checked entities
	if (is_lazy) {
		mutex_lock(&ctx->info->lazy_mutex);
		array_add(&ctx->info->entities, e);
		mutex_unlock(&ctx->info->lazy_mutex);
	}
	e->checking_thread.store(0);
	futex_broadcast(&e->checking_thread);
}

// An entity in progress on another thread is waited for, unless that thread waits for this one
gb_internal void wait_for_entity(Entity *e) {
	i32 owner = e->checking_thread.load();
	if (owner != 0) {
		thread_wait_for_owner(&e->checking_thread, owner, owner);
	}
}


gb_internal void add_deps_from_child_to_parent(DeclInfo *decl) {
	if (decl == nullptr) {
		return;
	}
	for (DeclInfo *p = decl->parent; p != nullptr && (p->scope->flags & (ScopeFlag_Pkg | ScopeFlag_Global)) == 0; p = p->parent) {
		rw_mutex_shared_lock(&decl->deps_mutex);
		rw_mutex_lock(&p->deps_mutex);

		if (build_context.fingerprint_mode != Fingerprint_Disabled && p == decl->parent) {
			array_add(&decl_fingerprint(p)->children, decl);
		}

		FOR_PTR_SET(e, decl->deps) {
			ptr_set_add(&p->deps, e);
		}

		rw_mutex_unlock(&p->deps_mutex);
		rw_mutex_shared_unlock(&decl->deps_mutex);

		rw_mutex_shared_lock(&decl->type_info_deps_mutex);
		rw_mutex_lock(&p->type_info_deps_mutex);

		for (auto const &tt : decl->type_info_deps) {
			type_set_add(&p->type_info_deps, tt);
		}

		rw_mutex_unlock(&p->type_info_deps_mutex);
		rw_mutex_shared_unlock(&decl->type_info_deps_mutex);
	}
}

struct ProcUsingVar {
	Entity *e;
	Entity *uvar;
};


gb_internal bool check_proc_body(CheckerContext *ctx_, Token token, DeclInfo *decl, Type *type, Ast *body) {
	if (body == nullptr) {
		return false;
	}
	GB_ASSERT(body->kind == Ast_BlockStmt);

	String proc_name = {};
	if (token.kind == Token_Ident) {
		proc_name = token.string;
	} else {
		// TODO(bill): Better name
		proc_name = str_lit("(anonymous-procedure)");
	}

	CheckerContext new_ctx = *ctx_;
	CheckerContext *ctx = &new_ctx;

	GB_ASSERT(type->kind == Type_Proc);

	ctx->scope = decl->scope;
	ctx->decl = decl;
	ctx->proc_name = proc_name;
	ctx->curr_proc_decl = decl;
	ctx->curr_proc_sig  = type;
	ctx->curr_proc_calling_convention = type->Proc.calling_convention;

	if (decl->parent && decl->entity.load() && decl->parent->entity) {
		decl->entity.load()->parent_proc_decl = decl->parent;
	}

	if (ctx->pkg->name != "runtime") {
		switch (type->Proc.calling_convention) {
		case ProcCC_None:
			error(body, "Procedures with the calling convention \"none\" are not allowed a body");
			break;
		}
	}

	ast_node(bs, BlockStmt, body);

	TEMPORARY_ALLOCATOR_GUARD();
	Array<ProcUsingVar> using_entities = {};
	using_entities.allocator = temporary_allocator();

	{
		if (type->Proc.param_count > 0) {
			TypeTuple *params = &type->Proc.params->Tuple;
			for (Entity *e : params->variables) {
				if (e->kind != Entity_Variable) {
					continue;
				}
				if (is_type_polymorphic(e->type) && is_type_polymorphic_record_unspecialized(e->type)) {
					gbString s = type_to_string(e->type);
					char const *msg = "Unspecialized polymorphic types are not allowed in procedure parameters, got %s";
					if (e->Variable.type_expr) {
						error(e->Variable.type_expr, msg, s);
					} else {
						error(e->token, msg, s);
					}
					gb_string_free(s);
				}

				if (!(e->flags & EntityFlag_Using)) {
					continue;
				}
				if (is_blank_ident(e->token)) {
					error(e->token, "'using' a procedure parameter requires a non blank identifier");
					break;
				}

				bool is_value = (e->flags & EntityFlag_Value) != 0 && !is_type_pointer(e->type) && !is_type_soa_pointer(e->type);
				String name = e->token.string;
				Type *t = base_type(type_deref(e->type));
				if (t->kind == Type_Struct) {
					Scope *scope = t->Struct.scope;
					GB_ASSERT(scope != nullptr);
					wait_for_pending_usings(scope);
					rw_mutex_lock(&scope->mutex);
					for (auto const &entry : scope->elements) {
						Entity *f = entry.value;
						if (f->kind == Entity_Variable) {
							Entity *uvar = alloc_entity_using_variable(e, f->token, f->type, nullptr);
							if (is_value && !is_field_behind_pointer(t, f)) uvar->flags |= EntityFlag_Value;

							ProcUsingVar puv = {e, uvar};
							array_add(&using_entities, puv);
						}
					}
					rw_mutex_unlock(&scope->mutex);
				} else {
					error(e->token, "'using' can only be applied to variables of type struct");
					break;
				}
			}
		}
	}

	rw_mutex_lock(&ctx->scope->mutex);
	for (auto const &entry : using_entities) {
		Entity *e = entry.e;
		Entity *uvar = entry.uvar;
		Entity *prev = scope_insert_no_mutex(ctx->scope, uvar);
		if (prev != nullptr) {
			ERROR_BLOCK();
			error(e->token, "Namespace collision while 'using' procedure argument '%.*s' of: %.*s", LIT(e->token.string), LIT(prev->token.string));
			error_line("%.*s != %.*s\n", LIT(uvar->token.string), LIT(prev->token.string));
			break;
		}
	}
	rw_mutex_unlock(&ctx->scope->mutex);


	bool where_clause_ok = evaluate_where_clauses(ctx, nullptr, decl->scope, &decl->proc_lit->ProcLit.where_clauses, !decl->where_clauses_evaluated.load(std::memory_order_relaxed));
	if (!where_clause_ok) {
		// NOTE(bill, 2019-08-31): Don't check the body as the where clauses failed
		return false;
	}

	ctx->asm_templates_to_check = &decl->proc->asm_templates_to_check;

	check_open_scope(ctx, body);
	{
		ctx->scope->decl_info = decl;

		for (auto const &entry : using_entities) {
			Entity *uvar = entry.uvar;
			Entity *prev = scope_insert(ctx->scope, uvar);
			gb_unused(prev);
			// NOTE(bill): Don't err here
		}

		GB_ASSERT(decl->proc->proc_checked_state != ProcCheckedState_Checked);
		if (decl->proc->defer_use_checked.load(std::memory_order_relaxed)) {
			GB_ASSERT(is_type_polymorphic(type, true));
			error(token, "Defer Use Checked: %.*s", LIT(decl->entity.load()->token.string));
			GB_ASSERT(decl->proc->defer_use_checked.load(std::memory_order_relaxed) == false);
		}

		check_stmt_list(ctx, bs->stmts, Stmt_CheckScopeDecls);

		decl->proc->defer_use_checked.store(true, std::memory_order_relaxed);

		for (Ast *stmt : bs->stmts) {
			if (stmt->kind == Ast_ValueDecl) {
				ast_node(vd, ValueDecl, stmt);
				for (Ast *name : vd->names) {
					if (!is_blank_ident(name)) {
						if (name->kind == Ast_Ident) {
							GB_ASSERT(name->Ident.entity != nullptr);
						}
					}
				}
			}
		}

		if (type->Proc.result_count > 0) {
			if (!check_is_terminating(body, str_lit(""))) {
				if (token.kind == Token_Ident) {
					error(bs->close, "Missing return statement at the end of the procedure '%.*s'", LIT(token.string));
				} else {
					// NOTE(bill): Anonymous procedure (lambda)
					error(bs->close, "Missing return statement at the end of the procedure");
				}
			}
		} else if (type->Proc.diverging) {
			if (!check_is_terminating(body, str_lit(""))) {
				if (token.kind == Token_Ident) {
					error(bs->close, "Missing diverging call at the end of the procedure '%.*s'", LIT(token.string));
				} else {
					// NOTE(bill): Anonymous procedure (lambda)
					error(bs->close, "Missing diverging call at the end of the procedure");
				}
			}
		}

	}
	check_close_scope(ctx);

	// NOTE(bill): with every name in the body now known, see `check_asm_template_body_later`
	ctx->asm_templates_to_check = nullptr;
	for (Entity *e : decl->proc->asm_templates_to_check) {
		check_asm_template_body_from_entity(ctx, e);
	}
	array_clear(&decl->proc->asm_templates_to_check);

	check_scope_usage(ctx->checker, ctx->scope, check_vet_flags(body));

	add_deps_from_child_to_parent(decl);

	for (VariadicReuseData const &vr : decl->proc->variadic_reuses) {
		GB_ASSERT(vr.slice_type->kind == Type_Slice);
		Type *elem = vr.slice_type->Slice.elem;
		i64 size = type_size_of(elem);
		i64 align = type_align_of(elem);
		decl->proc->variadic_reuse_max_bytes = gb_max(decl->proc->variadic_reuse_max_bytes, size*vr.max_count);
		decl->proc->variadic_reuse_max_align = gb_max(decl->proc->variadic_reuse_max_align, align);
	}

	return true;
}
