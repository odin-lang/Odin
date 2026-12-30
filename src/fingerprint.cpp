#include "wyhash.cpp"

// Checking records sites next to DeclInfo::deps. Seal them once
// untyped expressions, deferred targets, escape analysis and RTTI indices are final.
// No AST walk, and no dependence on allocation, worker or set iteration order.
struct Fingerprint {
	u64 hash;
};

gb_internal void fp_add(Fingerprint *h, u64 n) {
	h->hash = wyhash(&n, sizeof(n), h->hash);
}

gb_internal void fp_bytes(Fingerprint *h, void const *p, isize n) {
	fp_add(h, n);
	if (n != 0) {
		h->hash = wyhash(p, n, h->hash);
	}
}

gb_internal void fp_add(Fingerprint *h, String s) {
	fp_bytes(h, s.text, s.len);
}

gb_internal void fp_sort_hashes(Array<u64> &items) {
	array_sort(items, [](void const *a, void const *b) -> int {
		return u64_cmp(*cast(u64 const *)a, *cast(u64 const *)b);
	});
}

// Module keys include duplicate entries.
gb_internal void fp_add_sorted_hashes(Fingerprint *h, Array<u64> &items) {
	fp_sort_hashes(items);
	fp_bytes(h, items.data, items.count * gb_size_of(u64));
}

gb_internal void fp_unique_hashes(Array<u64> &items) {
	fp_sort_hashes(items);

	isize count = 0;
	for (u64 item : items) {
		if (count == 0 || item != items[count-1]) {
			items[count++] = item;
		}
	}
	items.count = count;
}

gb_internal isize fp_flush_set(Fingerprint *h, Array<u64> &items) {
	fp_unique_hashes(items);
	for (u64 item : items) {
		fp_add(h, item);
	}

	isize count = items.count;
	fp_add(h, count);
	items.count = 0;
	return count;
}

struct FingerprintContext {
	CheckerInfo *      info;
	PtrMap<Ast *, u64> compounds; // Constant compound literal -> source, type and resolved elements
};

gb_internal void fp_position(Fingerprint *h, TokenPos pos) {
	// The parser has finished. The file tables are immutable during sealing.
	if (0 < pos.file_id && pos.file_id < global_file_path_strings.count) {
		fp_add(h, global_file_path_strings[pos.file_id]);
	}
	fp_add(h, pos.line);
	fp_add(h, pos.column);
}

gb_global std::atomic<bool> fp_incomplete;

gb_internal void fp_fail(char const *reason, String kind, TokenPos pos = {}) {
	if (fp_incomplete.exchange(true)) {
		return;
	}

	char const *location = pos.line != 0 ? gb_bprintf(" at %d:%d", pos.line, pos.column) : "";
	if (build_context.fingerprint_mode != Fingerprint_ReuseObjects) {
		gb_printf_err("Cannot verify fingerprints: %s for %.*s%s\n", reason, LIT(kind), location);
		exit_with_errors();
	}
	debugf("Object cache disabled: %s for %.*s%s\n", reason, LIT(kind), location);
}

struct FingerprintSource {
	i32   file_id;
	i32   begin;
	isize end;
};

gb_internal FingerprintSource fp_source(Fingerprint *h, Ast *node, Fingerprint *locations = nullptr) {
	if (node == nullptr) {
		return {};
	}

	Token first = ast_token(node);
	Token last  = ast_end_token(node);
	if (node->file_id <= 0 || node->file_id != first.pos.file_id || node->file_id != last.pos.file_id) {
		fp_fail("Invalid source file", ast_strings[node->kind], first.pos);
		return {};
	}

	AstFile *file = thread_unsafe_get_ast_file_from_id(node->file_id);
	isize size = file != nullptr ? file->tokenizer.end - file->tokenizer.start : 0;
	if (first.pos.offset < 0 || first.pos.offset > last.pos.offset ||
	    last.string.len < 0 || last.string.len > size-last.pos.offset ||
	    (first.pos.offset == last.pos.offset && last.string.len == 0)) {
		fp_fail("Invalid source range", ast_strings[node->kind], first.pos);
		return {};
	}
	isize end = last.pos.offset + last.string.len;

	if (locations != nullptr) {
		fp_position(locations, first.pos);
	}

	fp_bytes(h, file->tokenizer.start + first.pos.offset, end-first.pos.offset);

	return {first.pos.file_id, first.pos.offset, end};
}

gb_internal void fp_binding_position(Fingerprint *h, FingerprintSource const &source, Ast *node) {
	TokenPos pos = ast_token(node).pos;
	if (pos.file_id == source.file_id && source.begin <= pos.offset && pos.offset < source.end) {
		fp_add(h, pos.offset-source.begin);
	} else {
		fp_add(h, U64_MAX);
		fp_position(h, pos);
	}
}

gb_internal u64 fp_type_id(Type *t) {
	if (t == nullptr || t->kind == Type_Invalid) {
		return 0;
	}
	return type_hash_canonical_type(t);
}

gb_internal void fp_literal(Fingerprint *h, DeclInfo *decl) {
	TypeWriter w = {};
	type_writer_make_hasher(&w, &w.hash_ctx);
	write_literal_name(&w, decl);
	fp_add(h, typeid_hash_context_fini(&w.hash_ctx));
}

gb_internal void fp_name(Fingerprint *h, Entity *e) {
	if (e == nullptr) {
		return;
	}

	e = entity_alias_target(e);
	fp_add(h, e->kind);

	if (e->kind == Entity_Variable && (e->flags & EntityFlag_Field) != 0 &&
	    e->scope != nullptr && e->scope->node != nullptr) {
		Type *owner = e->scope->node->tav.type;
		if (owner != nullptr && owner->kind == Type_Struct && owner->Struct.scope == e->scope && !is_type_polymorphic(owner)) {
			fp_add(h, fp_type_id(owner));
			fp_add(h, e->token.string);
			return;
		}
	}

	if (e->pkg != nullptr) {
		fp_add(h, e->pkg->fullpath);
		fp_add(h, e->pkg->name);
	}

	fp_add(h, e->token.string);

	// A signature probe and the selected specialization can have different scope nodes.
	// Identify parameters (including inferred dimensions like matrix[$N, N]) by name and the bound type/value in fp_interface.
	Scope *scope = e->scope;
	u32 scope_flags = scope != nullptr ? scope->flags.load() : 0;
	if ((scope_flags & ScopeFlag_Proc) != 0) {
		if ((e->flags & EntityFlag_Param) != 0) {
			fp_add(h, e->flags & (EntityFlag_Param|EntityFlag_Result));
			return;
		}
		if (e->decl_info == nullptr && (e->kind == Entity_Constant || e->kind == Entity_TypeName)) {
			return;
		}
	}

	// check_label rejects duplicate names anywhere in the same procedure.
	if (e->kind == Entity_Label) {
		return;
	}

	Entity *original = e;
	if (e->kind == Entity_Procedure && e->decl_info != nullptr && e->decl_info->proc != nullptr) {
		fp_add(h, fp_type_id(proc_entity_full_type(e)));
		fp_add(h, e->Procedure.link_name);

		if (DeclInfo *parent = enclosing_proc_decl(e->decl_info)) {
			fp_add(h, e->scope->index);
			if (Entity *p = parent->entity.load()) {
				fp_name(h, p);
			} else {
				fp_literal(h, parent);
			}
			return;
		}

		if (e->decl_info->proc->para_poly_original != nullptr) {
			original = e->decl_info->proc->para_poly_original;
		}
	}

	bool file_scope = (scope_flags & (ScopeFlag_File|ScopeFlag_Pkg)) != 0;
	bool local = scope != nullptr && !file_scope;
	if (!local && (e->flags & EntityFlag_NotExported) == 0) {
		return;
	}

	// Only package-private declarations are in the package scope. Look up
	// the original declaration, never an individual specialization.
	bool binding = e->kind == Entity_Variable || e->kind == Entity_Constant || e->kind == Entity_TypeName;
	if (file_scope && e->file != nullptr && e->pkg != nullptr &&
	    (binding || e->kind == Entity_Procedure)) {
		InternedString name = entity_interned_name(original);
		fp_add(h, e->file->fullpath);
		fp_add(h, scope_map_get(&e->pkg->scope->elements, name, name.hash()) == original);
		return;
	}

	// Locals are bound within their owning procedure. Distinguish shadowed
	// names by lexical scope and the binding's position in that scope.
	TokenPos pos = e->token.pos;
	if (local && binding && scope->node != nullptr && (e->flags & (EntityFlag_Static|EntityFlag_Field)) == 0) {
		TokenPos start = ast_token(scope->node).pos;
		if (pos.file_id == start.file_id && start.offset <= pos.offset) {
			fp_add(h, scope->index);
			fp_add(h, pos.offset-start.offset);
			return;
		}
	}

	fp_position(h, pos);
	if (e->kind == Entity_Variable && (e->flags & EntityFlag_Static) != 0) {
		fp_add(h, scope->index);
	}
}

gb_internal void fp_integer(Fingerprint *h, BigInt const &n) {
	fp_add(h, n.sign);
	fp_bytes(h, n.dp, n.used * sizeof(*n.dp));
}

gb_internal void fp_value(FingerprintContext *c, Fingerprint *h, ExactValue const &v) {
	fp_add(h, v.kind);
	fp_add(h, fp_type_id(v.variant_type));

	switch (v.kind) {
	case ExactValue_Invalid:
		break;
	case ExactValue_Bool:
		fp_add(h, v.value_bool);
		break;
	case ExactValue_String:
		fp_add(h, v.value_string);
		break;
	case ExactValue_String16:
		fp_bytes(h, v.value_string16.text, v.value_string16.len * sizeof(u16));
		break;
	case ExactValue_Integer:
		fp_integer(h, v.value_integer);
		break;
	case ExactValue_Float:
		fp_bytes(h, &v.value_float, sizeof(v.value_float));
		break;
	case ExactValue_Pointer:
		fp_add(h, v.value_pointer);
		break;
	case ExactValue_Typeid:
		fp_add(h, fp_type_id(v.value_typeid));
		break;
	case ExactValue_Rational:
		fp_integer(h, v.value_rational->num);
		fp_integer(h, v.value_rational->den);
		break;
	case ExactValue_Complex:
		fp_value(c, h, v.value_complex->real);
		fp_value(c, h, v.value_complex->imag);
		break;
	case ExactValue_Quaternion:
		fp_value(c, h, v.value_quaternion->real);
		fp_value(c, h, v.value_quaternion->imag);
		fp_value(c, h, v.value_quaternion->jmag);
		fp_value(c, h, v.value_quaternion->kmag);
		break;
	case ExactValue_Procedure:
		if (v.value_procedure != nullptr) {
			Entity *e = strip_entity_wrapping(v.value_procedure);
			if (e != nullptr) {
				fp_name(h, e);
			} else {
				Ast *expr = unparen_expr(v.value_procedure);
				if (expr->kind == Ast_ProcLit && expr->ProcLit.decl != nullptr) {
					fp_literal(h, expr->ProcLit.decl);
				}
				fp_source(h, v.value_procedure, h);
			}
		}
		break;
	case ExactValue_AsmTemplate:
		fp_source(h, v.value_asm_template, h);
		break;
	case ExactValue_Compound: {
		// A compound ExactValue stores its resolved elements on the literal.
		// Its source can stay the same while an imported element changes.
		Ast *lit = v.value_compound;
		if (lit == nullptr) {
			break;
		}

		u64 *found = map_get(&c->compounds, lit);
		if (found != nullptr) {
			fp_add(h, *found);
			break;
		}

		Fingerprint value = {};
		fp_source(&value, lit);
		fp_add(&value, fp_type_id(lit->tav.type));

		for (Ast *elem : lit->CompoundLit.elems) {
			if (elem->kind == Ast_FieldValue) {
				Ast *field = elem->FieldValue.field;
				if (is_ast_range(field)) {
					fp_value(c, &value, field->BinaryExpr.left->tav.value());
					fp_value(c, &value, field->BinaryExpr.right->tav.value());
				} else {
					fp_value(c, &value, field->tav.value());
				}
			}
			fp_value(c, &value, compound_lit_elem_value(elem));
		}

		map_set(&c->compounds, lit, value.hash);
		fp_add(h, value.hash);
	} break;

	case ExactValue_Variant: {
		Ast *expr = v.value_variant;
		fp_source(h, expr);
		if (expr != nullptr && expr->tav.mode == Addressing_Constant) {
			ExactValue inner = expr->tav.value();
			if (inner.kind != ExactValue_Variant || inner.value_variant != expr) {
				fp_value(c, h, inner);
			}
		}
	} break;
	}
}

// After checking, workers can compute the same layout or interface independently.
// Only the hash is shared. A zero hash just means we compute it again.

// The canonical base includes field order, tags, packing, union variants etc.
// Follow embedded types since their canonical names alone do not describe layout.
// A pointer breaks recursion. Selecting/dereferencing it records the actual use.
gb_internal u64 fp_layout(Type *t) {
	if (t == nullptr) {
		fp_fail("Missing layout", str_lit("concrete type"));
		return 0;
	}

	// The first look inside a type also records the named types stored in it.
	// An unnamed type caches its size and hash, which would otherwise hide them.
	bool observe = type_observer != nullptr && !ptr_set_update(&type_observer->types, t);

	u64 cached = t->layout_fingerprint.load(std::memory_order_relaxed);
	if (cached != 0 && !observe) {
		return cached;
	}

	Type *b = base_type(t);
	if (b == nullptr || b == t_invalid || b->kind == Type_Invalid) {
		fp_fail("Invalid layout", t == t_invalid ? str_lit("t_invalid") : type_strings[t->kind]);
		return 0;
	}
	if (is_type_polymorphic(t)) {
		return 0;
	}

	Fingerprint h = {};
	fp_add(&h, fp_type_id(t));
	fp_add(&h, fp_type_id(b));

	switch (b->kind) {
	case Type_Struct:
		for (Entity *field : b->Struct.fields) {
			if (b->Struct.soa_kind != StructSoa_None) {
				fp_add(&h, field->token.string); // The canonical name only has the element type
			}
			fp_add(&h, fp_layout(field->type));
		}
		break;
	case Type_Union:
		for (Type *variant : b->Union.variants) {
			fp_add(&h, fp_layout(variant));
		}
		break;
	case Type_Tuple:
		for (Entity *v : b->Tuple.variables) {
			fp_add(&h, fp_layout(v->type));
		}
		break;
	case Type_Enum:
		fp_add(&h, fp_layout(b->Enum.base_type));
		break;
	case Type_Array:
		fp_add(&h, fp_layout(b->Array.elem));
		break;
	case Type_EnumeratedArray:
		fp_add(&h, fp_layout(b->EnumeratedArray.index));
		fp_add(&h, fp_layout(b->EnumeratedArray.elem));
		break;
	case Type_FixedCapacityDynamicArray:
		fp_add(&h, fp_layout(b->FixedCapacityDynamicArray.elem));
		break;
	case Type_BitField:
		fp_add(&h, fp_layout(b->BitField.backing_type));
		for (Entity *field : b->BitField.fields) {
			fp_add(&h, fp_layout(field->type));
		}
		break;
	case Type_BitSet:
		fp_add(&h, fp_layout(b->BitSet.elem));
		fp_add(&h, b->BitSet.underlying != nullptr ? fp_layout(b->BitSet.underlying) : 0);
		break;
	case Type_SimdVector:
		fp_add(&h, fp_layout(b->SimdVector.elem));
		break;
	case Type_Matrix:
		fp_add(&h, fp_layout(b->Matrix.elem));
		break;
	}

	record_debug_type(t);
	t->layout_fingerprint.store(h.hash, std::memory_order_relaxed);
	if (observe && t->kind == Type_Named && t->Named.type_name != nullptr && t->Named.type_name->file != nullptr) {
		array_add(type_observer->layouts, h.hash);
	}
	return h.hash;
}

// Builtins, imports and labels can have bindings without a runtime type.
gb_internal u64 fp_optional_layout(Type *t) {
	return t == nullptr || t == t_invalid ? 0 : fp_layout(t);
}

// Defaults and specialization constants affect the interface, but only runtime
// parameters and results cross the ABI. The profiler also records LLVM's lowering.
gb_global u64 const fp_abi_flags = EntityFlag_ByPtr|EntityFlag_NoAlias|EntityFlag_NoCapture|EntityFlag_CVarArg;

gb_internal u64 fp_procedure_abi(Type *type) {
	auto &p = base_type(type)->Proc;

	Fingerprint h = {};
	fp_add(&h, p.calling_convention);
	fp_add(&h, p.c_vararg);
	fp_add(&h, p.return_by_pointer);
	fp_add(&h, p.diverging);
	fp_add(&h, p.enable_target_feature);

	Type *tuples[] = {p.params, p.results};
	for (Type *tuple : tuples) {
		isize count = 0;
		if (tuple != nullptr) {
			for (Entity *v : tuple->Tuple.variables) {
				if (v->kind != Entity_Variable) {
					continue;
				}
				fp_add(&h, fp_layout(v->type));
				fp_add(&h, v->flags & fp_abi_flags);
				count++;
			}
		}
		fp_add(&h, count);
	}
	return h.hash;
}

gb_internal void fp_signature(FingerprintContext *c, Fingerprint *h, Type *t) {
	Type *b = base_type(t);
	if (b == nullptr || b->kind != Type_Proc) {
		return;
	}

	auto &p = b->Proc;
	fp_add(h, p.calling_convention);
	fp_add(h, p.enable_target_feature);
	fp_add(h, p.return_by_pointer);
	fp_add(h, p.optional_ok);
	fp_add(h, p.diverging);

	Type *tuples[] = {p.params, p.results};
	for (Type *tuple : tuples) {
		if (tuple == nullptr) {
			continue;
		}

		for (Entity *v : tuple->Tuple.variables) {
			fp_add(h, v->kind);
			fp_add(h, fp_layout(v->type));
			fp_add(h, v->flags & (fp_abi_flags|EntityFlag_Ellipsis));

			if (v->kind == Entity_Constant) {
				fp_value(c, h, v->Constant.value);
			} else if (v->kind == Entity_Variable) {
				auto &pv = v->Variable.param_value;
				fp_add(h, pv.kind);
				switch (pv.kind) {
				case ParameterValue_Invalid:
				case ParameterValue_Nil:
				case ParameterValue_Location:
					// #caller_location uses the call site's position.
					break;
				case ParameterValue_Constant:
					fp_value(c, h, pv.value);
					fp_name(h, pv.proc_entity);

					// lb_handle_param_value can convert from the expression's original type.
					if (!is_type_constant_type(v->type) && pv.original_ast_expr != nullptr) {
						fp_add(h, fp_layout(type_of_expr(pv.original_ast_expr)));
					}
					break;
				case ParameterValue_Expression:
					// Keep the #caller_expression selector. fp_site records the selected text.
					fp_source(h, pv.original_ast_expr);
					break;
				default:
					// An expression lowered in the caller can carry its own source location.
					fp_source(h, pv.original_ast_expr, h);
					break;
				}
			}
		}
	}
}

// Objective-C dispatch uses the runtime name even when the Odin type and layout are unchanged.
gb_internal void fp_objc_class(Fingerprint *h, Type *t) {
	t = type_deref(t);
	if (t == nullptr || t->kind != Type_Named || t->Named.type_name == nullptr) {
		return;
	}
	auto &tn = t->Named.type_name->TypeName;
	if (tn.objc_class_name != "") {
		fp_add(h, tn.objc_class_name);
		fp_add(h, tn.objc_is_implementation);
		if (tn.objc_superclass != nullptr) {
			fp_add(h, tn.objc_superclass->Named.type_name->TypeName.objc_class_name);
		}
		if (tn.objc_ivar != nullptr) {
			fp_add(h, fp_layout(tn.objc_ivar));
		}
	}
}

gb_internal u64 fp_interface(FingerprintContext *c, Entity *e) {
	if (e == nullptr) {
		return 0;
	}

	u64 cached = e->interface_fingerprint.load(std::memory_order_relaxed);
	if (cached != 0) {
		return cached;
	}

	Fingerprint h = {};
	fp_name(&h, e);
	fp_add(&h, e->flags & (EntityFlag_Disabled|EntityFlag_Cold|EntityFlag_Require|EntityFlag_ByPtr|
	                       EntityFlag_CustomLinkage_Internal|EntityFlag_CustomLinkage_Strong|
	                       EntityFlag_CustomLinkage_Weak|EntityFlag_CustomLinkage_LinkOnce));
	fp_add(&h, fp_optional_layout(e->type));

	switch (e->kind) {
	case Entity_Procedure: {
		auto &p = e->Procedure;
		if (p.is_objc_impl_or_import) {
			fp_add(&h, p.objc_selector_name);
			fp_add(&h, p.is_objc_class_method);
			fp_objc_class(&h, p.objc_class->type);
		}
		fp_add(&h, p.is_foreign);
		fp_add(&h, p.is_export);
		fp_add(&h, p.tags);
		fp_add(&h, p.link_section);
		fp_add(&h, p.fast_math_flags);
		fp_add(&h, p.optimization_mode);
		if (build_context.sanitizer_flags != 0) {
			// A specialization inherits these attributes from outside its source range.
			fp_add(&h, p.no_sanitize_address);
			fp_add(&h, p.no_sanitize_memory);
			fp_add(&h, p.no_sanitize_thread);
		}
		fp_add(&h, p.deferred_procedure.kind);
		fp_name(&h, p.deferred_procedure.entity);
		if (build_context.ODIN_DEBUG && entity_has_deferred_procedure(e)) {
			// The implicit defer takes its debug location from the called procedure.
			fp_position(&h, e->token.pos);
		}

		if (e->decl_info != nullptr && e->decl_info->proc != nullptr) {
			// Callers inherit this directive, which precedes a specialization's source range.
			fp_add(&h, e->decl_info->proc_lit->ProcLit.inlining);
			fp_signature(c, &h, proc_entity_full_type(e));
		}
	} break;

	case Entity_TypeName:
		if (build_context.metrics.os == TargetOs_darwin) {
			fp_objc_class(&h, e->type);
		}
		break;

	case Entity_Variable:
		fp_add(&h, e->Variable.link_name);
		fp_add(&h, e->Variable.thread_local_model);
		fp_add(&h, e->Variable.link_section);
		fp_add(&h, e->Variable.custom_align);
		fp_add(&h, e->Variable.is_foreign);
		fp_add(&h, e->Variable.is_export);
		fp_add(&h, e->Variable.is_rodata);

		if ((e->flags & EntityFlag_Field) != 0) {
			fp_add(&h, e->Variable.field_index);
		}
		break;
	case Entity_Constant:
		fp_value(c, &h, e->Constant.value);
		break;
	case Entity_AsmTemplate:
		if (e->decl_info != nullptr) {
			fp_source(&h, e->decl_info->init_expr, &h);
		}
		break;
	}

	e->interface_fingerprint.store(h.hash, std::memory_order_relaxed);
	return h.hash;
}

gb_internal void fp_site_type(Fingerprint *h, Type *type) {
	fp_add(h, fp_optional_layout(type));

	Type *b = base_type(type);
	if (b == nullptr) {
		return;
	}

	switch (b->kind) {
	case Type_Map:
		fp_add(h, fp_layout(b->Map.key));
		fp_add(h, fp_layout(b->Map.value));
		break;
	case Type_Slice:
		fp_add(h, fp_layout(b->Slice.elem));
		break;
	case Type_DynamicArray:
		fp_add(h, fp_layout(b->DynamicArray.elem));
		break;
	}
}

gb_internal void fp_objc_call(CheckerInfo *info, Fingerprint *h, Ast *node, Entity *callee) {
	auto &call = node->CallExpr;
	if (ObjcMsgData *msg = map_get(&info->objc_msgSend_types, node)) {
		fp_add(h, msg->kind);
		fp_add(h, fp_procedure_abi(msg->proc_type));

		// An inherited class method dispatches to the receiver named at the call site.
		Ast *proc = unparen_expr(call.proc);
		if (proc->kind == Ast_SelectorExpr && proc->SelectorExpr.expr->tav.mode == Addressing_Type) {
			fp_objc_class(h, proc->SelectorExpr.expr->tav.type);
		}
	}
	if (call.objc_super_target != nullptr) {
		fp_objc_class(h, call.objc_super_target);
	}
	if (callee == nullptr || callee->kind != Entity_Builtin) {
		return;
	}
	switch (callee->Builtin.id) {
	case BuiltinProc_objc_send:
		fp_objc_class(h, call.args[1]->tav.type);
		fp_add(h, call.args[2]->tav.value().value_string);
		break;
	case BuiltinProc_objc_find_class:
	case BuiltinProc_objc_register_class:
	case BuiltinProc_objc_find_selector:
	case BuiltinProc_objc_register_selector:
		fp_add(h, call.args[0]->tav.value().value_string);
		break;
	case BuiltinProc_objc_ivar_get:
		fp_objc_class(h, call.args[0]->tav.type);
		break;
	}
}

gb_internal u64 fp_site(FingerprintContext *c, FingerprintSource const &source, Ast *node) {
	Fingerprint h = {};
	fp_add(&h, node->kind);
	fp_binding_position(&h, source, node);

	fp_add(&h, node->state_flags);
	fp_add(&h, node->viral_state_flags.load());
	fp_add(&h, node->tav.mode);

	fp_site_type(&h, node->tav.type);
	fp_value(c, &h, node->tav.value());

	switch (node->kind) {
	case Ast_Ident:
		fp_add(&h, fp_interface(c, node->Ident.entity));
		break;
	case Ast_SelectorExpr: {
		auto &s = node->SelectorExpr;
		fp_add(&h, s.swizzle_count);
		fp_add(&h, s.swizzle_indices);
		fp_add(&h, s.is_bit_field);
		fp_add(&h, s.is_soa_column);
		fp_add(&h, s.is_soa_split_view);

		if (s.expr != nullptr && s.expr->tav.type != nullptr) {
			fp_add(&h, fp_layout(type_deref(s.expr->tav.type)));
			if (build_context.metrics.os == TargetOs_darwin) {
				fp_objc_class(&h, s.expr->tav.type);
			}
		}
	} break;

	case Ast_CallExpr: {
		auto   &call   = node->CallExpr;
		Entity *callee = entity_of_node(call.proc);

		fp_add(&h, fp_interface(c, callee));
		fp_add(&h, fp_interface(c, call.entity_procedure_of));
		fp_add(&h, call.optional_ok_one);
		fp_add(&h, call.inlining);
		fp_add(&h, call.tailing);
		if (build_context.metrics.os == TargetOs_darwin && c->info->uses_objc.load(std::memory_order_relaxed)) {
			fp_objc_call(c->info, &h, node, callee);
		}

		Type *t = call.proc->tav.type;
		fp_add(&h, fp_optional_layout(t));

		if (callee == nullptr || callee->kind != Entity_Procedure) {
			fp_signature(c, &h, t);
		}

		if (call.proc->kind == Ast_BasicDirective && call.proc->BasicDirective.name.string == "location" &&
		    call.args.count == 1) {
			Entity *target = entity_of_node(call.args[0]);
			fp_position(&h, target->token.pos);
			if (DeclInfo *parent = target->parent_proc_decl.load(std::memory_order_relaxed)) {
				if (Entity *proc = parent->entity.load()) {
					fp_add(&h, proc->token.string);
				}
			}
		}

		// #caller_expression can include a procedure literal's byte offset.
		if (call.split_args != nullptr && t != nullptr && is_type_proc(t)) {
			TypeProc *pt = &base_type(t)->Proc;
			for (isize i = call.split_args->positional.count; i < pt->param_count; i++) {
				Entity *param = pt->params->Tuple.variables[i];
				if (param->kind == Entity_Variable && param->Variable.param_value.kind == ParameterValue_Expression) {
					Ast *expr = caller_expression(node, pt, param->Variable.param_value);
					fp_add(&h, make_string_c(expr_to_string_exact(expr, temporary_allocator())));
				}
			}
		}

		if (callee != nullptr && callee->kind == Entity_Builtin &&
		    callee->Builtin.id == BuiltinProc_type_info_of &&
		    call.args.count > 0 && call.args[0]->tav.mode == Addressing_Type) {
			fp_add(&h, type_info_index(c->info, default_type(call.args[0]->tav.type), false));
		}

		LoadDirectoryCache **dir = map_get(&c->info->load_directory_map, node);
		if (dir != nullptr) {
			for (LoadFileCache *file : (*dir)->files) {
				fp_add(&h, file->path);
				fp_add(&h, file->data);
			}
		}
	} break;

	case Ast_RangeStmt: {
		auto &rs = node->RangeStmt;
		Type *t  = base_type(rs.expr->tav.type);
		if (t != nullptr && t->kind == Type_Enum) {
			fp_add(&h, type_info_index(c->info, t, false));
		}

		AstRangeSnapshot *s = rs.snapshot;
		if (s != nullptr) {
			fp_add(&h, s->writes_elems);
			for (i32 column : s->columns) {
				fp_add(&h, column);
			}

			for (Entity *e : s->calls) {
				fp_add(&h, fp_interface(c, e));
			}

			for (Entity *e : s->outer) {
				fp_add(&h, fp_interface(c, e));
			}

			for (Ast *read : s->bound_reads) {
				fp_binding_position(&h, source, read);
			}

			for (auto const &target : s->targets) {
				fp_binding_position(&h, source, target.base);
				for (Ast *use : target.uses) {
					fp_binding_position(&h, source, use);
				}
			}
		}
	} break;
	}

	return h.hash;
}

gb_internal u64 fp_declaration(FingerprintContext *c, DeclInfo *d) {
	// A nested declaration can also be live in its own right.
	// Only recurse from parents to children, and never along potentially cyclic use edges.
	rw_mutex_lock(&d->deps_mutex);
	defer (rw_mutex_unlock(&d->deps_mutex));

	DeclFingerprint *fp = decl_fingerprint(d);
	if ((fp->flags & DeclFingerprint_Sealed) != 0) {
		return fp->hash;
	}

	Fingerprint h = {};
	Entity *e = d->entity;
	u64 interface_hash = fp_interface(c, e);
	fp_add(&h, interface_hash);

	if (collect_procedure_profiles() && d->proc_lit != nullptr) {
		Type *t = e != nullptr && e->kind == Entity_Procedure ? e->type : d->proc_lit->tav.type;
		if (t != nullptr && is_type_proc(t)) {
			Fingerprint signature = {interface_hash};
			if (e == nullptr) {
				fp_signature(c, &signature, t);
			}
			fp->procedure = permanent_alloc_item<ProcedureFingerprint>();
			fp->procedure->interface_hash = signature.hash;
			fp->procedure->abi = fp_procedure_abi(t);
		}
	}

	Fingerprint locations = {};
	if (e != nullptr && e->kind == Entity_Procedure && e->Procedure.generated_from_polymorphic) {
		// A specialization's source starts at "proc", after its identifier.
		fp_position(&locations, e->token.pos);
	}

	// A discarded specialization can also check a default literal. Only the
	// selected signature owns its symbol, and fp_signature records it there.
	if (e == nullptr && d->proc_lit != nullptr && d->proc->enclosing_signature == nullptr) {
		fp_literal(&h, d);
	}

	Ast *node = d->decl_node;
	if (node == nullptr) {
		node = d->proc_lit != nullptr ? d->proc_lit : d->init_expr;
	}

	// Neither a file's tags nor the instrumentation hooks are named by the procedures they affect.
	if (node != nullptr && node->file_id > 0) {
		if (AstFile *file = thread_unsafe_get_ast_file_from_id(node->file_id)) {
			fp_add(&h, file->feature_flags);
		}
	}
	if (e != nullptr && e->kind == Entity_Procedure && e->Procedure.has_instrumentation) {
		fp_add(&h, fp_interface(c, c->info->instrumentation_enter_entity));
		fp_add(&h, fp_interface(c, c->info->instrumentation_exit_entity));
	}

	FingerprintSource source = fp_source(&h, node, &locations);
	for (Ast *attr : d->attributes) {
		fp_source(&h, attr, &locations);
	}

	TEMPORARY_ALLOCATOR_GUARD();

	isize capacity = gb_max(fp->sites.count, fp->children.count);
	capacity = gb_max(capacity, cast(isize)d->deps.count);
	capacity = gb_max(capacity, cast(isize)d->type_info_deps.count);

	auto facts = array_make<u64>(temporary_allocator(), 0, capacity);
	for (Ast *site : fp->sites) {
		array_add(&facts, fp_site(c, source, site));
	}
	i64 sites = fp_flush_set(&h, facts);
	array_free(&fp->sites);

	// Follow ordinary dependencies only as far as their interfaces. The existing
	// polymorphic lookup hit path replays these two sets, including runtime helpers.
	FOR_PTR_SET(dep, d->deps) {
		array_add(&facts, fp_interface(c, dep));
		// Follow folded values, never the bodies of procedures called here.
		if (is_volatile_constant(dep)) {
			fp->flags |= DeclFingerprint_VolatileConstant;
		}
		if ((dep->flags & EntityFlag_CustomLinkage_Internal) != 0) {
			fp->flags |= DeclFingerprint_InternalLinkage;
		}
	}
	i64 deps = fp_flush_set(&h, facts);

	// Estimate LLVM body generation work from unique sites and dependency interfaces.
	// Replayed checks can change the raw counts. Partitioning and inline imports use the unique counts.
	if (e != nullptr && e->kind == Entity_Procedure) {
		// NOTE(bill): The coefficients were determined empirically from many large code bases
		if (e->Procedure.generated_from_polymorphic) {
			fp->procedure_weight = 4*sites + 8*deps;
		} else {
			fp->procedure_weight = 3*sites + 18*deps;
		}
	}

	for (TypeInfoPair const &tt : d->type_info_deps) {
		array_add(&facts, fp_layout(tt.type));
	}
	fp_flush_set(&h, facts);

	for (DeclInfo *child : fp->children) {
		array_add(&facts, fp_declaration(c, child));
		fp->flags |= child->fingerprint->flags & DeclFingerprint_Inherited;
		if (child->proc_lit != nullptr || (child->fingerprint->flags & DeclFingerprint_LocalDefinition) != 0) {
			fp->flags |= DeclFingerprint_LocalDefinition;
		}
	}
	fp_flush_set(&h, facts);

	// Keep each position bound to its declaration, even when children move
	// independently or several specializations share the same source.
	for (DeclInfo *child : fp->children) {
		array_add(&facts, child->fingerprint->locations);
	}
	fp_add_sorted_hashes(&locations, facts);
	fp_add(&locations, h.hash);
	fp->locations = locations.hash;
	array_free(&fp->children);

	fp->hash = h.hash;
	fp->flags |= DeclFingerprint_Sealed;

	return fp->hash;
}

gb_internal bool fp_is_live_declaration(Entity *e) {
	if (e->decl_info == nullptr      ||
	    e->min_dep_count.load() == 0 ||
	    e->scope == nullptr) {
		return false;
	}

	if (e->kind != Entity_Procedure &&
	    e->kind != Entity_Variable  &&
	    e->kind != Entity_TypeName) {
		return false;
	}

	if ((e->scope->flags & ScopeFlag_File) != 0) {
		return true;
	}

	return e->kind == Entity_Procedure && (e->flags & EntityFlag_PolyConstArg) != 0;
}

struct FingerprintWork {
	CheckerInfo *      info;
	std::atomic<isize> next;
};

gb_internal WORKER_TASK_PROC(fp_declarations_worker) {
	auto *work = cast(FingerprintWork *)data;

	FingerprintContext c = {};
	c.info = work->info;
	map_init(&c.compounds);

	auto const &entities = c.info->entities;
	isize const batch    = 32;
	for (;;) {
		isize start = work->next.fetch_add(batch, std::memory_order_relaxed);
		// File-scope when conditions are checked on the package declaration.
		// It has no entity in the ordinary declaration queue.
		if (start == 0) {
			for (auto const &entry : c.info->packages) {
				DeclInfo *d = entry.value->decl_info;
				if (d != nullptr && d->fingerprint != nullptr) {
					fp_declaration(&c, d);
				}
			}

			for (DeclInfo *d : c.info->constant_proc_literals) {
				fp_declaration(&c, d);
			}

			// Global initializers can contain anonymous procedures with no live
			// declaration parent. fp_declaration locks and seals each body once.
			if (collect_procedure_profiles()) {
				for (ProcInfo *pi : c.info->all_procedures) {
					DeclInfo *d = pi->decl;
					if (d->entity.load() == nullptr && d->proc_lit != nullptr &&
					    d->proc->proc_checked_state.load() == ProcCheckedState_Checked) {
						fp_declaration(&c, d);
					}
				}
			}
		}
		if (start >= entities.count) {
			break;
		}

		isize end = gb_min(start + batch, entities.count);
		for (isize i = start; i < end; i++) {
			Entity *e = entities[i];
			if (fp_is_live_declaration(e)) {
				fp_declaration(&c, e->decl_info);
			}
		}
	}

	map_destroy(&c.compounds);

	return 0;
}

gb_internal void fingerprint_declarations(CheckerInfo *info) {
	FingerprintWork work = {};
	work.info = info;

	TaskGroup group = {};
	for (isize i = 0; i < global_thread_pool.threads.count; i++) {
		thread_pool_add_task(&group, fp_declarations_worker, &work);
	}
	thread_pool_wait(&group);
}
