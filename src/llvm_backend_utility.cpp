gb_internal lbValue lb_lookup_runtime_procedure(lbModule *m, String const &name);

gb_internal bool lb_is_type_aggregate(Type *t) {
	t = base_type(t);
	switch (t->kind) {
	case Type_Basic:
		switch (t->Basic.kind) {
		case Basic_string:
		case Basic_string16:
		case Basic_any:
			return true;

		case Basic_complex32:
		case Basic_complex64:
		case Basic_complex128:
		case Basic_quaternion64:
		case Basic_quaternion128:
		case Basic_quaternion256:
			return true;
		}
		break;

	case Type_Pointer:
		return false;

	case Type_Array:
	case Type_Slice:
	case Type_Struct:
	case Type_Union:
	case Type_Tuple:
	case Type_DynamicArray:
	case Type_Map:
	case Type_SimdVector:
		return true;

	case Type_Named:
		return lb_is_type_aggregate(t->Named.base);
	}

	return false;
}

gb_internal void lb_emit_unreachable(lbProcedure *p) {
	LLVMValueRef instr = LLVMGetLastInstruction(p->curr_block->block);
	if (instr == nullptr || !lb_is_instr_terminating(instr)) {
		lb_call_intrinsic(p, "llvm.trap", nullptr, 0, nullptr, 0);
		LLVMBuildUnreachable(p->builder);
	}
}

gb_internal lbValue lb_correct_endianness(lbProcedure *p, lbValue value) {
	Type *src = core_type(value.type);
	GB_ASSERT(is_type_integer(src) || is_type_float(src));
	if (is_type_different_to_arch_endianness(src)) {
		Type *platform_src_type = integer_endian_type_to_platform_type(src);
		value = lb_emit_byte_swap(p, value, platform_src_type);
	}
	return value;
}


gb_internal unsigned lb_metadata_kind(lbModule *m, String const &name) {
	for (isize i = 0; i < m->metadata_kind_count; i++) {
		if (m->metadata_kinds[i].name == name) {
			return m->metadata_kinds[i].kind;
		}
	}
	unsigned kind = LLVMGetMDKindIDInContext(m->ctx, cast(char const *)name.text, cast(unsigned)name.len);
	if (m->metadata_kind_count < gb_count_of(m->metadata_kinds)) {
		m->metadata_kinds[m->metadata_kind_count].name = name;
		m->metadata_kinds[m->metadata_kind_count].kind = kind;
		m->metadata_kind_count += 1;
	}
	return kind;
}

gb_internal void lb_set_metadata_custom_u64(lbModule *m, LLVMValueRef v_ref, String name, u64 value) {
	unsigned md_id = lb_metadata_kind(m, name);
	LLVMMetadataRef md = LLVMValueAsMetadata(LLVMConstInt(lb_type(m, t_u64), value, false));
	LLVMValueRef node = LLVMMetadataAsValue(m->ctx, LLVMMDNodeInContext2(m->ctx, &md, 1));
	LLVMSetMetadata(v_ref, md_id, node);
}
gb_internal u64 lb_get_metadata_custom_u64(lbModule *m, LLVMValueRef v_ref, String name) {
	unsigned md_id = lb_metadata_kind(m, name);
	LLVMValueRef v_md = LLVMGetMetadata(v_ref, md_id);
	if (v_md == nullptr) {
		return 0;
	}
	unsigned node_count = LLVMGetMDNodeNumOperands(v_md);
	if (node_count == 0) {
		return 0;
	}
	GB_ASSERT(node_count == 1);
	LLVMValueRef value = nullptr;
	LLVMGetMDNodeOperands(v_md, &value);
	return LLVMConstIntGetZExtValue(value);
}

enum lbLoopHint {
	lbLoopHint_NoUnroll,            // no unrolling or interleaving
	lbLoopHint_NoUnrollOrVectorize,
};

gb_internal LLVMMetadataRef lb_loop_property(LLVMContextRef ctx, String name, LLVMValueRef value) {
	LLVMMetadataRef ops[2] = {LLVMMDStringInContext2(ctx, cast(char const *)name.text, cast(size_t)name.len)};
	if (value == nullptr) {
		return LLVMMDNodeInContext2(ctx, ops, 1);
	}
	ops[1] = LLVMValueAsMetadata(value);
	return LLVMMDNodeInContext2(ctx, ops, 2);
}

// With `cond`, the latch branches back to `header` while it holds, and to `exit` once it doesn't
gb_internal void lb_emit_loop_back_edge(lbProcedure *p, lbBlock *header, lbLoopHint hint, lbValue cond={}, lbBlock *exit=nullptr) {
	if (!lb_can_emit_at_curr_block(p)) {
		return;
	}
	lbBlock *latch = p->curr_block;
	if (cond.value != nullptr) {
		lb_emit_if(p, cond, header, exit);
	} else {
		lb_emit_jump(p, header);
	}

	LLVMContextRef ctx = p->module->ctx;
	LLVMMetadataRef self = LLVMTemporaryMDNode(ctx, nullptr, 0);
	LLVMMetadataRef ops[4] = {self};
	isize n = 1;
	ops[n++] = lb_loop_property(ctx, str_lit("llvm.loop.unroll.disable"), nullptr);
	ops[n++] = lb_loop_property(ctx, str_lit("llvm.loop.interleave.count"), LLVMConstInt(LLVMInt32TypeInContext(ctx), 1, false));
	if (hint == lbLoopHint_NoUnrollOrVectorize) {
		ops[n++] = lb_loop_property(ctx, str_lit("llvm.loop.vectorize.enable"), LLVMConstInt(LLVMInt1TypeInContext(ctx), 0, false));
	}
	// Referring to itself makes the loop ID distinct making no two loops share one
	LLVMMetadataRef id = LLVMMDNodeInContext2(ctx, ops, n);
	LLVMMetadataReplaceAllUsesWith(self, id);

	LLVMValueRef br = LLVMGetBasicBlockTerminator(latch->block);
	LLVMSetMetadata(br, lb_metadata_kind(p->module, str_lit("llvm.loop")), LLVMMetadataAsValue(ctx, id));
}

gb_internal LLVMValueRef lb_mem_zero_ptr_internal(lbProcedure *p, LLVMValueRef ptr, usize len, unsigned alignment, bool is_volatile) {
	return lb_mem_zero_ptr_internal(p, ptr, LLVMConstInt(lb_type(p->module, t_uint), len, false), alignment, is_volatile);
}

gb_internal LLVMValueRef lb_mem_zero_ptr_internal(lbProcedure *p, LLVMValueRef ptr, LLVMValueRef len, unsigned alignment, bool is_volatile) {
	bool is_inlinable = false;

	i64 const_len = 0;
	if (!p->is_startup && LLVMIsConstant(len)) {
		const_len = cast(i64)LLVMConstIntGetSExtValue(len);
		// TODO(bill): Determine when it is better to do the `*.inline` versions
		if (const_len <= lb_max_zero_init_size()) {
			is_inlinable = true;
		}
	}


	if (is_inlinable && !is_volatile && lb_uses_fast_isel()) {
		LLVMValueRef dst = LLVMBuildPointerCast(p->builder, ptr, lb_type(p->module, t_rawptr), "");
		LLVMValueRef last = nullptr;
		for (i64 offset = 0; offset < const_len; /**/) {
			i64 chunk = 8;
			while (chunk > const_len - offset) {
				chunk >>= 1;
			}
			LLVMTypeRef chunk_type = LLVMIntTypeInContext(p->module->ctx, cast(unsigned)(8*chunk));
			LLVMValueRef chunk_ptr = dst;
			if (offset != 0) {
				LLVMValueRef index = LLVMConstInt(lb_type(p->module, t_int), offset, false);
				chunk_ptr = LLVMBuildGEP2(p->builder, LLVMInt8TypeInContext(p->module->ctx), dst, &index, 1, "");
			}
			last = LLVMBuildStore(p->builder, LLVMConstNull(chunk_type), chunk_ptr);
			LLVMSetAlignment(last, 1);
			offset += chunk;
		}
		return last;
	}

	char const *name = "llvm.memset";
	if (is_inlinable) {
		name = "llvm.memset.inline";
	}

	LLVMTypeRef types[2] = {
		lb_type(p->module, t_rawptr),
		lb_type(p->module, t_int)
	};
	LLVMValueRef args[4] = {};
	args[0] = LLVMBuildPointerCast(p->builder, ptr, types[0], "");
	args[1] = LLVMConstInt(LLVMInt8TypeInContext(p->module->ctx), 0, false);
	args[2] = LLVMBuildIntCast2(p->builder, len, types[1], /*signed*/false, "");
	args[3] = LLVMConstInt(LLVMInt1TypeInContext(p->module->ctx), is_volatile, false);

	return lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));

}

gb_internal void lb_mem_zero_ptr(lbProcedure *p, LLVMValueRef ptr, Type *type, unsigned alignment) {
	LLVMTypeRef llvm_type = lb_type(p->module, type);

	LLVMTypeKind kind = LLVMGetTypeKind(llvm_type);
	i64 sz = type_size_of(type);
	switch (kind) {
	case LLVMStructTypeKind:
	case LLVMArrayTypeKind:
		if (is_type_tuple(type)) {
			// NOTE(bill): even though this should be safe, to keep ASAN happy, do not zero the implicit padding at the end
			GB_ASSERT(type->kind == Type_Tuple);
			i64 n = type->Tuple.variables.count-1;
			i64 end_offset = type->Tuple.offsets[n] + type_size_of(type->Tuple.variables[n]->type);
			lb_mem_zero_ptr_internal(p, ptr, lb_const_int(p->module, t_int, end_offset).value, alignment, false);
		} else {
			// NOTE(bill): Enforce zeroing through memset to make sure padding is zeroed too
			lb_mem_zero_ptr_internal(p, ptr, lb_const_int(p->module, t_int, sz).value, alignment, false);
		}
		break;
	default:
		{
			LLVMValueRef store = LLVMBuildStore(p->builder, LLVMConstNull(lb_type(p->module, type)), ptr);
			lb_lower_store_alignment_to_known(p, store, ptr);
		}
		break;
	}
}

gb_internal lbValue lb_emit_select(lbProcedure *p, lbValue cond, lbValue x, lbValue y) {
	cond = lb_emit_conv(p, cond, t_llvm_bool);
	lbValue res = {};
	res.value = LLVMBuildSelect(p->builder, cond.value, x.value, y.value, "");
	res.type = x.type;
	return res;
}

gb_internal lbValue lb_emit_min(lbProcedure *p, Type *t, lbValue x, lbValue y) {
	x = lb_emit_conv(p, x, t);
	y = lb_emit_conv(p, y, t);
	bool use_llvm_intrinsic = !is_arch_wasm() && is_type_float(t);
	if (use_llvm_intrinsic) {
		LLVMValueRef args[2] = {x.value, y.value};
		LLVMTypeRef types[1] = {lb_type(p->module, t)};

		// NOTE(bill): f either operand is a NaN, returns NaN. Otherwise returns the lesser of the two arguments.
		// -0.0 is considered to be less than +0.0 for this intrinsic.
		// These semantics are specified by IEEE 754-2008.
		LLVMValueRef v = lb_call_intrinsic(p, "llvm.minnum", args, gb_count_of(args), types, gb_count_of(types));
		return {v, t};
	}
	return lb_emit_select(p, lb_emit_comp(p, Token_Lt, x, y), x, y);
}
gb_internal lbValue lb_emit_max(lbProcedure *p, Type *t, lbValue x, lbValue y) {
	x = lb_emit_conv(p, x, t);
	y = lb_emit_conv(p, y, t);
	bool use_llvm_intrinsic = !is_arch_wasm() && is_type_float(t);
	if (use_llvm_intrinsic) {
		LLVMValueRef args[2] = {x.value, y.value};
		LLVMTypeRef types[1] = {lb_type(p->module, t)};

		// NOTE(bill): If either operand is a NaN, returns NaN. Otherwise returns the greater of the two arguments.
		// -0.0 is considered to be less than +0.0 for this intrinsic.
		// These semantics are specified by IEEE 754-2008.
		LLVMValueRef v = lb_call_intrinsic(p, "llvm.maxnum", args, gb_count_of(args), types, gb_count_of(types));
		return {v, t};
	}
	return lb_emit_select(p, lb_emit_comp(p, Token_Gt, x, y), x, y);
}


gb_internal lbValue lb_emit_clamp(lbProcedure *p, Type *t, lbValue x, lbValue min, lbValue max) {
	lbValue z = {};
	z = lb_emit_max(p, t, x, min);
	z = lb_emit_min(p, t, z, max);
	return z;
}

gb_internal lbValue lb_emit_string16(lbProcedure *p, lbValue str_elem, lbValue str_len) {
	if (false && lb_is_const(str_elem) && lb_is_const(str_len)) {
		LLVMValueRef values[2] = {
			str_elem.value,
			str_len.value,
		};
		lbValue res = {};
		res.type = t_string16;
		res.value = llvm_const_named_struct(p->module, t_string16, values, gb_count_of(values));
		return res;
	} else {
		lbAddr res = lb_add_local_generated(p, t_string16, false);
		lb_emit_store(p, lb_emit_struct_ep(p, res.addr, 0), str_elem);
		lb_emit_store(p, lb_emit_struct_ep(p, res.addr, 1), str_len);
		return lb_addr_load(p, res);
	}
}


gb_internal lbValue lb_emit_string(lbProcedure *p, lbValue str_elem, lbValue str_len) {
	if (false && lb_is_const(str_elem) && lb_is_const(str_len)) {
		LLVMValueRef values[2] = {
			str_elem.value,
			str_len.value,
		};
		lbValue res = {};
		res.type = t_string;
		res.value = llvm_const_named_struct(p->module, t_string, values, gb_count_of(values));
		return res;
	} else {
		lbAddr res = lb_add_local_generated(p, t_string, false);
		lb_emit_store(p, lb_emit_struct_ep(p, res.addr, 0), str_elem);
		lb_emit_store(p, lb_emit_struct_ep(p, res.addr, 1), str_len);
		return lb_addr_load(p, res);
	}
}


gb_internal lbValue lb_emit_transmute(lbProcedure *p, lbValue value, Type *t) {
	Type *src_type = value.type;
	if (are_types_identical(t, src_type)) {
		return value;
	}

	lbValue res = {};
	res.type = t;


	Type *src = base_type(src_type);
	Type *dst = base_type(t);

	lbModule *m = p->module;

	i64 sz = type_size_of(src);
	i64 dz = type_size_of(dst);

	if (sz != dz) {
		LLVMTypeRef s = lb_type(m, src);
		LLVMTypeRef d = lb_type(m, dst);
		i64 llvm_sz = lb_sizeof(s);
		i64 llvm_dz = lb_sizeof(d);
		GB_ASSERT_MSG(llvm_sz == llvm_dz, "%s %s", LLVMPrintTypeToString(s), LLVMPrintTypeToString(d));
	}

	GB_ASSERT_MSG(sz == dz, "Invalid transmute conversion: '%s' to '%s'", type_to_string(src_type), type_to_string(t));

	// NOTE(bill): Casting between an integer and a pointer cannot be done through a bitcast
	if (is_type_internally_pointer_like(src)) {
		if (is_type_integer(dst)) {
			res.value = LLVMBuildPtrToInt(p->builder, value.value, lb_type(m, t), "");
			return res;
		} else if (is_type_internally_pointer_like(dst)) {
			res.value = LLVMBuildPointerCast(p->builder, value.value, lb_type(p->module, t), "");
			return res;
		} else if (is_type_float(dst)) {
			LLVMValueRef the_int = LLVMBuildPtrToInt(p->builder, value.value, lb_type(m, t_uintptr), "");
			res.value = LLVMBuildBitCast(p->builder, the_int, lb_type(m, t), "");
			return res;
		}
	}

	if (is_type_internally_pointer_like(dst)) {
		if (is_type_uintptr(src) && is_type_internally_pointer_like(dst)) {
			res.value = LLVMBuildIntToPtr(p->builder, value.value, lb_type(m, t), "");
			return res;
		} else if (is_type_integer(src) && is_type_internally_pointer_like(dst)) {
			res.value = LLVMBuildIntToPtr(p->builder, value.value, lb_type(m, t), "");
			return res;
		} else if (is_type_float(src)) {
			LLVMValueRef the_int = LLVMBuildBitCast(p->builder, value.value, lb_type(m, t_uintptr), "");
			res.value = LLVMBuildIntToPtr(p->builder, the_int, lb_type(m, t), "");
			return res;
		}
	}

	bool is_simd_vector_bitcastable = false;
	if (is_type_simd_vector(src)) {
		if (is_type_simd_vector(dst)) {
			if (!is_type_internally_pointer_like(src->SimdVector.elem) && !is_type_internally_pointer_like(dst->SimdVector.elem)) {
				is_simd_vector_bitcastable = true;
			}
		} else if (is_type_integer(dst) && is_type_endian_platform(dst)) {
			is_simd_vector_bitcastable = true;
		}
	}

	if (is_simd_vector_bitcastable) {
		res.value = LLVMBuildBitCast(p->builder, value.value, lb_type(p->module, t), "");
		return res;
	} else if (is_type_array_like(src) && (is_type_simd_vector(dst) || is_type_integer_128bit(dst))) {
		unsigned align = cast(unsigned)gb_max(type_align_of(src), type_align_of(dst));
		lbValue ptr = lb_address_from_load_or_generate_local(p, value);
		if (lb_try_update_alignment(ptr, align)) {
			LLVMTypeRef result_type = lb_type(p->module, t);
			res.value = LLVMBuildPointerCast(p->builder, ptr.value, LLVMPointerType(result_type, 0), "");
			res.value = OdinLLVMBuildLoad(p, result_type, res.value);
			return res;
		}
		lbAddr addr = lb_add_local_generated(p, t, false);
		lbValue ap = lb_addr_get_ptr(p, addr);
		ap = lb_emit_conv(p, ap, alloc_type_pointer(value.type));
		lb_emit_store(p, ap, value);
		return lb_addr_load(p, addr);
	} else if (is_type_map(src) && are_types_identical(t_raw_map, t)) {
		res.value = value.value;
		res.type = t;
		return res;
	} else if (lb_is_type_aggregate(src) || lb_is_type_aggregate(dst)) {
		i64 src_align = type_align_of(src);
		i64 dst_align = type_align_of(dst);

		lbValue s = lb_address_from_load_or_generate_local(p, value);
		i64 s_align = lb_known_value_address_alignment(p, value, s, src_align);

		// NOTE(bill): The address of the result can be taken again (e.g. passed by pointer or put in an `any`) and is then assumed to be aligned for `t`.
		// Copy it when the source might be less aligned.
		if (dst_align > src_align &&
		    s_align < dst_align &&
		    !lb_try_update_alignment(s, cast(unsigned)dst_align)) {
			lbAddr addr = lb_add_local_generated(p, t, false);
			lbValue ap = lb_addr_get_ptr(p, addr);
			ap = lb_emit_conv(p, ap, alloc_type_pointer(value.type));
			lb_emit_store(p, ap, value);
			return lb_addr_load(p, addr);
		}

		lbValue d = lb_emit_transmute(p, s, alloc_type_pointer(t));

		// NOTE(bill): `s` is only guaranteed `type_align_of(src)` alignment, or less (e.g. `intrinsics.unaligned_load`)
		res.value = OdinLLVMBuildLoadAligned(p, lb_type(m, t), d.value, gb_min(src_align, s_align));
		return res;
	}

	res.value = OdinLLVMBuildTransmute(p, value.value, lb_type(m, res.type));
	return res;
}

gb_internal lbValue lb_copy_value_to_ptr(lbProcedure *p, lbValue val, Type *new_type, i64 alignment) {
	i64 type_alignment = type_align_of(new_type);
	if (alignment < type_alignment) {
		alignment = type_alignment;
	}
	GB_ASSERT_MSG(are_types_identical(new_type, val.type), "%s %s", type_to_string(new_type), type_to_string(val.type));

	lbAddr ptr = lb_add_local_generated(p, new_type, false);
	LLVMSetAlignment(ptr.addr.value, cast(unsigned)alignment);
	lb_addr_store(p, ptr, val);
	// ptr.kind = lbAddr_Context;
	return ptr.addr;
}


gb_internal lbValue lb_soa_zip(lbProcedure *p, AstCallExpr *ce, TypeAndValue const &tv) {
	GB_ASSERT(ce->args.count > 0);

	auto slices = slice_make<lbValue>(temporary_allocator(), ce->args.count);
	for_array(i, slices) {
		Ast *arg = ce->args[i];
		if (arg->kind == Ast_FieldValue) {
			arg = arg->FieldValue.value;
		}
		slices[i] = lb_build_expr(p, arg);
	}

	lbValue len = lb_slice_len(p, slices[0]);
	for (isize i = 1; i < slices.count; i++) {
		lbValue other_len = lb_slice_len(p, slices[i]);
		len = lb_emit_min(p, t_int, len, other_len);
	}

	GB_ASSERT(is_type_soa_struct(tv.type));
	lbAddr res = lb_add_local_generated(p, tv.type, true);
	for_array(i, slices) {
		lbValue src = lb_slice_elem(p, slices[i]);
		src = lb_emit_conv(p, src, alloc_type_pointer_to_multi_pointer(src.type));
		lbValue dst = lb_emit_struct_ep(p, res.addr, cast(i32)i);
		lb_emit_store(p, dst, src);
	}
	lbValue len_dst = lb_emit_struct_ep(p, res.addr, cast(i32)slices.count);
	lb_emit_store(p, len_dst, len);

	return lb_addr_load(p, res);
}

// The `#soa[]` view of type `view_type` of the columns of the #soa array `soa` points to, from `column` on
gb_internal lbValue lb_soa_split_view(lbProcedure *p, lbValue soa, i32 column, Type *view_type) {
	Type *t = base_type(type_deref(soa.type));
	i32 count = cast(i32)soa_field_count(view_type);
	lbAddr view = lb_add_local_generated(p, view_type, false);
	for (i32 i = 0; i < count; i++) {
		lbValue data = lb_emit_struct_ep(p, soa, column+i);
		data = soa_has_inline_fields(t) ? lb_emit_array_epi(p, data, 0) : lb_emit_load(p, data);
		lbValue dst = lb_emit_struct_ep(p, view.addr, i);
		lb_emit_store(p, dst, lb_emit_conv(p, data, type_deref(dst.type)));
	}
	lb_emit_store(p, lb_emit_struct_ep(p, view.addr, count), lb_soa_struct_len(p, soa));
	return lb_addr_load(p, view);
}

gb_internal lbValue lb_soa_unzip(lbProcedure *p, AstCallExpr *ce, TypeAndValue const &tv) {
	GB_ASSERT(ce->args.count == 1);

	lbValue arg = lb_build_expr(p, ce->args[0]);
	Type *t = base_type(arg.type);
	GB_ASSERT(is_type_soa_struct(t) && t->Struct.soa_kind == StructSoa_Slice);

	lbValue len = lb_soa_struct_len(p, arg);

	lbAddr res = lb_add_local_generated(p, tv.type, true);
	lbValue rp = lb_addr_get_ptr(p, res);
	lbValue soa = {};
	bool is_tuple = is_type_tuple(tv.type);
	i32 result_count = is_tuple ? cast(i32)tv.type->Tuple.variables.count : 1;
	i32 column = 0;
	for (i32 i = 0; i < result_count; i++) {
		Type *result = is_tuple ? tv.type->Tuple.variables[i]->type : tv.type;
		if (is_type_slice(result)) {
			lbValue ptr = lb_emit_struct_ev(p, arg, column++);
			lb_fill_slice(p, lb_addr(is_tuple ? lb_emit_struct_ep(p, rp, i) : rp), ptr, len);
			continue;
		}
		// NOTE(bill): the `#soa[]` view of a `#soa_split` field's columns
		if (soa.value == nullptr) {
			soa = lb_address_from_load_or_generate_local(p, arg);
		}
		lb_emit_store(p, is_tuple ? lb_emit_struct_ep(p, rp, i) : rp, lb_soa_split_view(p, soa, column, result));
		column += cast(i32)soa_field_count(result);
	}

	return lb_addr_load(p, res);
}

// `result_dsts` is for a call `arg` (see `lb_emit_call`)
gb_internal void lb_emit_try_lhs_rhs(lbProcedure *p, Ast *arg, TypeAndValue const &tv, lbValue *lhs_, lbValue *rhs_, lbValue *result_dsts = nullptr) {
	lbValue lhs = {};
	lbValue rhs = {};

	lbValue value = {};
	if (result_dsts != nullptr) {
		value = lb_build_call_expr(p, arg, result_dsts);
	} else {
		value = lb_build_expr(p, arg);
	}
	if (is_type_tuple(value.type)) {
		i32 n = cast(i32)(value.type->Tuple.variables.count-1);
		if (value.type->Tuple.variables.count == 1) {
			// No lhs
		} else if (value.type->Tuple.variables.count == 2) {
			lhs = lb_emit_tuple_ev(p, value, 0);
		} else {
			lbAddr lhs_addr = lb_add_local_generated(p, tv.type, false);
			lbValue lhs_ptr = lb_addr_get_ptr(p, lhs_addr);
			for (i32 i = 0; i < n; i++) {
				lb_emit_store(p, lb_emit_struct_ep(p, lhs_ptr, i), lb_emit_tuple_ev(p, value, i));
			}
			lhs = lb_addr_load(p, lhs_addr);
		}
		rhs = lb_emit_tuple_ev(p, value, n);
	} else {
		rhs = value;
	}

	GB_ASSERT(rhs.value != nullptr);

	if (lhs_) *lhs_ = lhs;
	if (rhs_) *rhs_ = rhs;
}


gb_internal lbValue lb_emit_try_has_value(lbProcedure *p, lbValue rhs) {
	lbValue has_value = {};
	if (is_type_boolean(rhs.type)) {
		has_value = rhs;
	} else {
		GB_ASSERT_MSG(type_has_nil(rhs.type), "%s", type_to_string(rhs.type));
		has_value = lb_emit_comp_against_nil(p, Token_CmpEq, rhs);
	}
	GB_ASSERT(has_value.value != nullptr);
	return has_value;
}

gb_internal bool lb_is_type_trivial(Type *type) {
	Type *bt = base_type(type);
	if (is_type_integer(bt) || is_type_float(bt) || is_type_boolean(bt) ||
	    is_type_pointer(bt) || is_type_enum(bt)  || is_type_rune(bt) || is_type_typeid((bt))) {
	    	return true;
	}
	return false;
}

gb_internal bool lb_is_type_large_aggregate(lbModule *m, Type *type) {
	LLVMTypeKind kind = LLVMGetTypeKind(lb_type(m, type));
	return (kind == LLVMStructTypeKind || kind == LLVMArrayTypeKind) && type_size_of(type) > 64;
}

gb_internal bool lb_is_expr_trivial(Ast *e) {
	Type *type = default_type(type_of_expr(e));
	if (lb_is_type_trivial(type)) {
		e = unparen_expr(e);
		TypeAndValue tav = type_and_value_of_expr(e);
		if (tav.mode == Addressing_Constant) {
			return true;
		}
		if (e->kind == Ast_Ident) {
			return true;
		}
		if (e->kind == Ast_SelectorExpr) {
			Ast *operand = unparen_expr(e->SelectorExpr.expr);
			if (operand && operand->kind == Ast_Ident) {
				// If the operand is a pointer, thus deferences it, disallow it
				Type *ot = type_of_expr(operand);
				if (ot == nullptr || is_type_pointer(ot)) {
					return false;
				}
				return true;
			}
		}
		if (e->kind == Ast_UnaryExpr && e->UnaryExpr.op.kind != Token_And) {
			Ast *operand = unparen_expr(e->UnaryExpr.expr);
			TypeAndValue otav = type_and_value_of_expr(operand);
			if (otav.mode == Addressing_Constant) {
				return true;
			}
			if (operand->kind == Ast_Ident) {
				return true;
			}
		}
	}
	return false;
}

gb_internal lbValue lb_emit_or_else(lbProcedure *p, Ast *arg, Ast *else_expr, TypeAndValue const &tv) {
	if (arg->state_flags & StateFlag_DirectiveWasFalse) {
		return lb_build_expr(p, else_expr);
	}

	lbValue lhs = {};
	lbValue rhs = {};
	lb_emit_try_lhs_rhs(p, arg, tv, &lhs, &rhs);

	GB_ASSERT(else_expr != nullptr);

	Type *type = default_type(tv.type);

	if (is_diverging_expr(else_expr)) {
		lbBlock *then  = lb_create_block(p, "or_else.then");
		lbBlock *else_ = lb_create_block(p, "or_else.else");

		lb_emit_if(p, lb_emit_try_has_value(p, rhs), then, else_);
		// NOTE(bill): else block needs to be straight afterwards to make sure that the actual value is used
		// from the then block
		lb_start_block(p, else_);

		lb_build_expr(p, else_expr);
		lb_emit_unreachable(p); // add just in case

		lb_start_block(p, then);
		if (lhs.value != nullptr && type != nullptr) {
			return lb_emit_conv(p, lhs, type);
		}
		return {};
	} else {
		if (lb_is_type_large_aggregate(p->module, type)) {
			lbAddr res = lb_add_local_generated(p, type, false);

			lbBlock *then  = lb_create_block(p, "or_else.then");
			lbBlock *done  = lb_create_block(p, "or_else.done");
			lbBlock *else_ = lb_create_block(p, "or_else.else");

			lb_emit_if(p, lb_emit_try_has_value(p, rhs), then, else_);
			lb_start_block(p, then);
			lb_addr_store(p, res, lb_emit_conv(p, lhs, type));
			lb_emit_jump(p, done);

			lb_start_block(p, else_);
			lb_addr_store(p, res, lb_emit_conv(p, lb_build_expr(p, else_expr), type));
			lb_emit_jump(p, done);

			lb_start_block(p, done);
			return lb_addr_load(p, res);
		}
		if (lb_is_type_trivial(type) && lb_is_expr_trivial(else_expr)) {
			lbValue has_value = lb_emit_try_has_value(p, rhs);
			lbValue then_val = lb_emit_conv(p, lhs, type);
			lbValue else_val = lb_emit_conv(p, lb_build_expr(p, else_expr), type);
			return lb_emit_select(p, has_value, then_val, else_val);
		}

		LLVMValueRef incoming_values[2] = {};
		LLVMBasicBlockRef incoming_blocks[2] = {};

		lbBlock *then  = lb_create_block(p, "or_else.then");
		lbBlock *done  = lb_create_block(p, "or_else.done"); // NOTE(bill): Append later
		lbBlock *else_ = lb_create_block(p, "or_else.else");

		lb_emit_if(p, lb_emit_try_has_value(p, rhs), then, else_);
		lb_start_block(p, then);

		LLVMTypeRef llvm_type = lb_type(p->module, type);

		// A union constant is built as an anonymous packed struct, which a phi cannot accept
		// alongside the named type it results in, even though the two are laid out identically
		incoming_values[0] = OdinLLVMBuildTransmute(p, lb_emit_conv(p, lhs, type).value, llvm_type);

		lb_emit_jump(p, done);
		lb_start_block(p, else_);

		incoming_values[1] = OdinLLVMBuildTransmute(p, lb_emit_conv(p, lb_build_expr(p, else_expr), type).value, llvm_type);

		lb_emit_jump(p, done);
		lb_start_block(p, done);

		lbValue res = {};
		res.value = LLVMBuildPhi(p->builder, llvm_type, "");
		res.type = type;

		GB_ASSERT(p->curr_block->preds.count >= 2);
		incoming_blocks[0] = p->curr_block->preds[0]->block;
		incoming_blocks[1] = p->curr_block->preds[1]->block;

		LLVMAddIncoming(res.value, incoming_values, incoming_blocks, 2);

		return res;
	}
}

gb_internal void lb_build_return_stmt(lbProcedure *p, Slice<Ast *> const &return_results, TokenPos pos);
gb_internal void lb_build_return_stmt_internal(lbProcedure *p, lbValue res, TokenPos pos);

gb_internal lbValue lb_emit_or_return(lbProcedure *p, Ast *arg, TypeAndValue const &tv, lbValue *result_dsts = nullptr) {
	lbValue lhs = {};
	lbValue rhs = {};
	lb_emit_try_lhs_rhs(p, arg, tv, &lhs, &rhs, result_dsts);

	// NOTE(bplu4t2f):
	//     We must store the debug location before the or_return machinery, so that we can
	//     restore it for the "continue_block". Otherwise the source location of the assignment
	//     that is happening in the "continue" case is still stuck at the end of the "return_block".
	//     That means the cursor would jump to the closing brace of a `defer` statement,
	//     if the current scope has one, since that's running at the end of the "return" case.
	LLVMMetadataRef debug_loc = LLVMGetCurrentDebugLocation2(p->builder);

	lbBlock *return_block  = lb_create_block(p, "or_return.return");
	lbBlock *continue_block  = lb_create_block(p, "or_return.continue");

	lb_emit_if(p, lb_emit_try_has_value(p, rhs), continue_block, return_block);
	lb_start_block(p, return_block);
	{
		Type *proc_type = base_type(p->type);
		Type *results = proc_type->Proc.results;
		GB_ASSERT(results != nullptr && results->kind == Type_Tuple);
		TypeTuple *tuple = &results->Tuple;

		GB_ASSERT(tuple->variables.count != 0);

		Entity *end_entity = tuple->variables[tuple->variables.count-1];
		rhs = lb_emit_conv(p, rhs, end_entity->type);
		if (p->type->Proc.has_named_results) {
			GB_ASSERT(end_entity->token.string.len != 0);

			// NOTE(bill): store the named values before returning
			lbValue found = map_must_get(&p->module->values, end_entity);
			lb_emit_store(p, found, rhs);

			lb_build_return_stmt(p, {}, ast_token(arg).pos);
		} else {
			GB_ASSERT(tuple->variables.count == 1);
			lb_build_return_stmt_internal(p, rhs, ast_token(arg).pos);
		}
	}

	// NOTE: The debug source location is still at the end of whatever the return case was doing.
	lb_start_block(p, continue_block);
	LLVMSetCurrentDebugLocation2(p->builder, debug_loc);
	if (tv.type != nullptr) {
		return lb_emit_conv(p, lhs, tv.type);
	}
	return {};
}


gb_internal void lb_emit_increment(lbProcedure *p, lbValue addr) {
	GB_ASSERT(is_type_pointer(addr.type));
	Type *type = type_deref(addr.type);
	lbValue v_one = lb_const_value(p->module, type, exact_value_i64(1));
	lb_emit_store(p, addr, lb_emit_arith(p, Token_Add, lb_emit_load(p, addr), v_one, type));

}

gb_internal lbValue lb_emit_byte_swap(lbProcedure *p, lbValue value, Type *end_type) {
	GB_ASSERT(type_size_of(value.type) == type_size_of(end_type));

	if (type_size_of(value.type) < 2) {
		return value;
	}

	Type *original_type = value.type;
	if (is_type_float(original_type)) {
		i64 sz = type_size_of(original_type);
		Type *integer_type = nullptr;
		switch (sz) {
		case 2: integer_type = t_u16; break;
		case 4: integer_type = t_u32; break;
		case 8: integer_type = t_u64; break;
		}
		GB_ASSERT(integer_type != nullptr);
		value = lb_emit_transmute(p, value, integer_type);
	}

	char const *name = "llvm.bswap";
	LLVMTypeRef types[1] = {lb_type(p->module, value.type)};

	LLVMValueRef args[1] = { value.value };

	lbValue res = {};
	res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
	res.type = value.type;

	if (is_type_float(original_type)) {
		res = lb_emit_transmute(p, res, original_type);
	}
	res.type = end_type;
	return res;
}




gb_internal lbValue lb_emit_count_ones(lbProcedure *p, lbValue x, Type *type) {
	x = lb_emit_conv(p, x, type);

	char const *name = "llvm.ctpop";
	LLVMTypeRef types[1] = {lb_type(p->module, type)};
	LLVMValueRef args[1] = { x.value };

	lbValue res = {};
	res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
	res.type = type;
	return res;
}

gb_internal lbValue lb_emit_count_zeros(lbProcedure *p, lbValue x, Type *type) {
	Type *elem = base_array_type(type);
	i64 sz = 8*type_size_of(elem);
	lbValue size = lb_const_int(p->module, elem, cast(u64)sz);
	size = lb_emit_conv(p, size, type);
	lbValue count = lb_emit_count_ones(p, x, type);
	return lb_emit_arith(p, Token_Sub, size, count, type);
}



gb_internal lbValue lb_emit_count_trailing_zeros(lbProcedure *p, lbValue x, Type *type) {
	x = lb_emit_conv(p, x, type);

	char const *name = "llvm.cttz";
	LLVMTypeRef types[1] = {lb_type(p->module, type)};

	LLVMValueRef args[2] = {
			x.value,
			LLVMConstNull(LLVMInt1TypeInContext(p->module->ctx)) };

	lbValue res = {};
	res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
	res.type = type;
	return res;
}

gb_internal lbValue lb_emit_count_leading_zeros(lbProcedure *p, lbValue x, Type *type) {
	x = lb_emit_conv(p, x, type);

	char const *name = "llvm.ctlz";
	LLVMTypeRef types[1] = {lb_type(p->module, type)};

	LLVMValueRef args[2] = {
			x.value,
			LLVMConstNull(LLVMInt1TypeInContext(p->module->ctx)) };

	lbValue res = {};
	res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
	res.type = type;
	return res;
}

gb_internal lbValue lb_emit_unary_arith(lbProcedure *p, TokenKind op, lbValue x, Type *type);

gb_internal lbValue lb_emit_count_trailing_ones(lbProcedure *p, lbValue x, Type *type) {
	lbValue z = lb_emit_unary_arith(p, Token_Xor, x, type);
	return lb_emit_count_trailing_zeros(p, z, type);
}

gb_internal lbValue lb_emit_count_leading_ones(lbProcedure *p, lbValue x, Type *type) {
	lbValue z = lb_emit_unary_arith(p, Token_Xor, x, type);
	return lb_emit_count_leading_zeros(p, z, type);
}



gb_internal lbValue lb_emit_reverse_bits(lbProcedure *p, lbValue x, Type *type) {
	x = lb_emit_conv(p, x, type);

	char const *name = "llvm.bitreverse";
	LLVMTypeRef types[1] = {lb_type(p->module, type)};

	LLVMValueRef args[1] = { x.value };

	lbValue res = {};
	res.value = lb_call_intrinsic(p, name, args, gb_count_of(args), types, gb_count_of(types));
	res.type = type;
	return res;
}


gb_internal lbValue lb_emit_union_cast_only_ok_check(lbProcedure *p, lbValue value, Type *type, TokenPos pos) {
	GB_ASSERT(is_type_tuple(type));
	lbModule *m = p->module;

	Type *src_type = value.type;
	bool is_ptr = is_type_pointer(src_type);


	// IMPORTANT NOTE(bill): This assumes that the value is completely ignored
	// so when it does an assignment, it complete ignores the value.
	// Just make it two booleans and ignore the first one
	//
	// _, ok := x.(T);
	//
	Type *ok_type = type->Tuple.variables[1]->type;
	Type *gen_tuple_types[2] = {};
	gen_tuple_types[0] = ok_type;
	gen_tuple_types[1] = ok_type;

	Type *gen_tuple = alloc_type_tuple_from_field_types(gen_tuple_types, gb_count_of(gen_tuple_types), false, true);

	lbAddr v = lb_add_local_generated(p, gen_tuple, false);

	if (is_ptr) {
		value = lb_emit_load(p, value);
	}
	Type *src = base_type(type_deref(src_type));
	GB_ASSERT_MSG(is_type_union(src), "%s", type_to_string(src_type));
	Type *dst = type->Tuple.variables[0]->type;

	lbValue cond = {};

	if (is_type_union_maybe_pointer(src)) {
		lbValue data = lb_emit_transmute(p, value, dst);
		cond = lb_emit_comp_against_nil(p, Token_NotEq, data);
	} else {
		Type *vt = type_info_variant_shim_type(src, dst);
		lbValue tag = lb_emit_union_tag_value(p, value);
		lbValue dst_tag = lb_const_union_tag(m, src, vt ? vt : dst);
		cond = lb_emit_comp(p, Token_CmpEq, tag, dst_tag);
	}

	lbValue gep1 = lb_emit_struct_ep(p, v.addr, 1);
	lb_emit_store(p, gep1, cond);

	return lb_addr_load(p, v);
}

gb_internal lbValue lb_emit_union_cast(lbProcedure *p, lbValue value, Type *type, TokenPos pos) {
	lbModule *m = p->module;

	Type *src_type = value.type;
	bool is_ptr = is_type_pointer(src_type);

	bool is_tuple = true;
	Type *tuple = type;
	if (type->kind != Type_Tuple) {
		is_tuple = false;
		tuple = make_optional_ok_type(type);
	}

	lbAddr v = lb_add_local_generated(p, tuple, true);

	if (is_ptr) {
		value = lb_emit_load(p, value);
	}
	Type *src = base_type(type_deref(src_type));
	GB_ASSERT_MSG(is_type_union(src), "%s", type_to_string(src_type));
	Type *dst = tuple->Tuple.variables[0]->type;

	lbValue value_  = lb_address_from_load_or_generate_local(p, value);

	Type *vt = type_info_variant_shim_type(src, dst);

	if ((p->state_flags & StateFlag_no_type_assert) != 0 && !is_tuple) {
		// no tag check, just load the variant data at the front
		if (vt != nullptr) {
			lbValue stored = lb_emit_load(p, lb_emit_union_variant_ptr(p, value_, vt));
			return lb_emit_load(p, stored);
		}
		lbValue ptr = lb_emit_union_variant_ptr(p, value_, dst);
		return lb_emit_load(p, ptr);
	}

	lbValue tag = {};
	lbValue dst_tag = {};
	lbValue cond = {};
	lbValue data = {};

	lbValue gep0 = lb_emit_struct_ep(p, v.addr, 0);
	lbValue gep1 = lb_emit_struct_ep(p, v.addr, 1);

	if (is_type_union_maybe_pointer(src)) {
		data = lb_emit_load(p, lb_emit_union_variant_ptr(p, value_, dst));
	} else {
		tag     = lb_emit_load(p, lb_emit_union_tag_ptr(p, value_));
		dst_tag = lb_const_union_tag(m, src, vt ? vt : dst);
	}

	lbBlock *ok_block = lb_create_block(p, "union_cast.ok");
	lbBlock *end_block = lb_create_block(p, "union_cast.end");

	if (data.value != nullptr) {
		GB_ASSERT(is_type_union_maybe_pointer(src));
		cond = lb_emit_comp_against_nil(p, Token_NotEq, data);
	} else {
		cond = lb_emit_comp(p, Token_CmpEq, tag, dst_tag);
	}

	lb_emit_if(p, cond, ok_block, end_block);
	lb_start_block(p, ok_block);



	if (data.value == nullptr) {
		if (vt != nullptr) {
			lbValue stored = lb_emit_load(p, lb_emit_union_variant_ptr(p, value_, vt));
			data = lb_emit_load(p, stored);
		} else {
			data = lb_emit_load(p, lb_emit_union_variant_ptr(p, value_, dst));
		}
	}
	lb_emit_store(p, gep0, data);
	lb_emit_store(p, gep1, lb_const_bool(m, t_bool, true));

	lb_emit_jump(p, end_block);
	lb_start_block(p, end_block);

	if (!is_tuple) {
		if (!build_context.no_type_assert) {
			GB_ASSERT((p->state_flags & StateFlag_no_type_assert) == 0);
			// NOTE(bill): Panic on invalid conversion
			Type *dst_type = tuple->Tuple.variables[0]->type;

			isize arg_count = 7;
			if (build_context.no_rtti) {
				arg_count = 4;
			}

			lbValue ok = lb_emit_load(p, lb_emit_struct_ep(p, v.addr, 1));
			auto args = array_make<lbValue>(permanent_allocator(), arg_count);
			args[0] = ok;

			lb_set_file_line_col(p, array_slice(args, 1, args.count), pos);

			if (!build_context.no_rtti) {
				args[4] = lb_typeid(m, src_type);
				args[5] = lb_typeid(m, vt ? vt : dst_type);
				args[6] = lb_emit_conv(p, value_, t_rawptr);
			}

			char const *name = "type_assertion_check2_contextless";
			if (p->context_stack.count > 0) {
				name = "type_assertion_check2_with_context";
			}
			lb_emit_runtime_call(p, name, args);
		}

		return lb_emit_load(p, lb_emit_struct_ep(p, v.addr, 0));
	}
	return lb_addr_load(p, v);
}

gb_internal lbAddr lb_emit_any_cast_addr(lbProcedure *p, lbValue value, Type *type, TokenPos pos) {
	lbModule *m = p->module;

	Type *src_type = value.type;

	if (is_type_pointer(src_type)) {
		value = lb_emit_load(p, value);
	}

	bool is_tuple = true;
	Type *tuple = type;
	if (type->kind != Type_Tuple) {
		is_tuple = false;
		tuple = make_optional_ok_type(type);
	}
	Type *dst_type = tuple->Tuple.variables[0]->type;

	if ((p->state_flags & StateFlag_no_type_assert) != 0 && !is_tuple) {
		// just do a bit cast of the data at the front
		lbValue ptr = lb_emit_struct_ev(p, value, 0);
		ptr = lb_emit_conv(p, ptr, alloc_type_pointer(type));
		return lb_addr(ptr);
	}

	lbAddr v = lb_add_local_generated(p, tuple, true);

	lbValue dst_typeid = lb_typeid(m, dst_type);
	lbValue any_typeid = lb_emit_struct_ev(p, value, 1);


	lbBlock *ok_block = lb_create_block(p, "any_cast.ok");
	lbBlock *end_block = lb_create_block(p, "any_cast.end");
	lbValue cond = lb_emit_comp(p, Token_CmpEq, any_typeid, dst_typeid);
	lb_emit_if(p, cond, ok_block, end_block);
	lb_start_block(p, ok_block);

	lbValue gep0 = lb_emit_struct_ep(p, v.addr, 0);
	lbValue gep1 = lb_emit_struct_ep(p, v.addr, 1);

	lbValue any_data = lb_emit_struct_ev(p, value, 0);
	lbValue ptr = lb_emit_conv(p, any_data, alloc_type_pointer(dst_type));
	lb_emit_store(p, gep0, lb_emit_load(p, ptr));
	lb_emit_store(p, gep1, lb_const_bool(m, t_bool, true));

	lb_emit_jump(p, end_block);
	lb_start_block(p, end_block);

	if (!is_tuple) {
		// NOTE(bill): Panic on invalid conversion
		if (!build_context.no_type_assert) {
			lbValue ok = lb_emit_load(p, lb_emit_struct_ep(p, v.addr, 1));

			isize arg_count = 7;
			if (build_context.no_rtti) {
				arg_count = 4;
			}
			auto args = array_make<lbValue>(permanent_allocator(), arg_count);
			args[0] = ok;

			lb_set_file_line_col(p, array_slice(args, 1, args.count), pos);

			if (!build_context.no_rtti) {
				args[4] = any_typeid;
				args[5] = dst_typeid;
				args[6] = lb_emit_struct_ev(p, value, 0);
			}
			char const *name = "type_assertion_check2_contextless";
			if (p->context_stack.count > 0) {
				name = "type_assertion_check2_with_context";
			}
			lb_emit_runtime_call(p, name, args);
		}

		return lb_addr(lb_emit_struct_ep(p, v.addr, 0));
	}
	return v;
}
gb_internal lbValue lb_emit_any_cast(lbProcedure *p, lbValue value, Type *type, TokenPos pos) {
	return lb_addr_load(p, lb_emit_any_cast_addr(p, value, type, pos));
}



gb_internal lbAddr lb_find_or_generate_context_ptr(lbProcedure *p) {
	if (p->context_stack.count > 0) {
		return p->context_stack[p->context_stack.count-1].ctx;
	}

	Type *pt = base_type(p->type);
	GB_ASSERT(pt->kind == Type_Proc);
	GB_ASSERT(pt->Proc.calling_convention != ProcCC_Odin);

	lbAddr c = lb_add_local_generated(p, t_context, true);
	c.kind = lbAddr_Context;
	lb_emit_init_context(p, c);
	lb_push_context_onto_stack(p, c);
	lb_add_debug_context_variable(p, c);

	return c;
}

gb_internal LLVMValueRef lb_pointer_base(LLVMValueRef ptr) {
	for (;;) {
		if (LLVMIsAGetElementPtrInst(ptr) || LLVMIsABitCastInst(ptr) || LLVMIsAAddrSpaceCastInst(ptr)) {
			ptr = LLVMGetOperand(ptr, 0);
			continue;
		}
		if (LLVMIsAConstantExpr(ptr)) {
			LLVMOpcode op = LLVMGetConstOpcode(ptr);
			if (op == LLVMGetElementPtr || op == LLVMBitCast || op == LLVMAddrSpaceCast) {
				ptr = LLVMGetOperand(ptr, 0);
				continue;
			}
		}
		return ptr;
	}
}

gb_internal bool lb_is_load_from(LLVMValueRef value, LLVMValueRef ptr) {
	return LLVMIsALoadInst(value) && LLVMGetOperand(value, 0) == ptr;
}

gb_internal bool lb_is_plain_load(lbModule *m, LLVMValueRef value) {
	return LLVMIsALoadInst(value) && lb_is_plain_access(m, value);
}

gb_internal i32 lb_current_call(lbProcedure *p) {
	if (p->call_stack.count == 0) {
		return 0;
	}
	return p->call_stack[p->call_stack.count-1];
}

// NOTE(bill): An `any` boxed from a value straight into a variadic `..any` argument gets its own pointer to the value.
// Through it, lb_drop_unneeded_copies sees which call the value is reachable from.
// A variadic argument is `#no_capture`: it and the values it refers to are not kept once the call returns.
// A polymorphic procedure's variadic argument may be kept, e.g. by `append`, and is not boxed here.
// Any other `any` of the value may be kept, and lets the value escape.
gb_internal LLVMValueRef lb_any_data_for_call(lbProcedure *p, lbValue value, LLVMValueRef data) {
	i32 call = lb_current_call(p);
	if (call == 0 || !p->boxing_variadic_args) {
		return data;
	}
	if (!lb_is_load_from(value.value, data)) {
		return data;
	}

	LLVMValueRef zero = LLVMConstInt(LLVMInt64TypeInContext(p->module->ctx), 0, false);
	LLVMValueRef box  = LLVMBuildGEP2(p->builder, LLVMInt8TypeInContext(p->module->ctx), data, &zero, 1, "");
	if (!LLVMIsAGetElementPtrInst(box)) {
		return data;
	}
	map_set(&p->any_boxes, box, call);
	return box;
}

gb_internal lbValue lb_address_from_load_or_generate_local(lbProcedure *p, lbValue value) {
	if (!p->in_multi_assignment && lb_is_plain_load(p->module, value.value)) {
		lbValue res = {};
		res.value = LLVMGetOperand(value.value, 0);
		res.type = alloc_type_pointer(value.type);
		return res;
	}

	GB_ASSERT(is_type_typed(value.type));

	lbAddr res = lb_add_local_generated(p, value.type, false);
	lb_addr_store(p, res, value);
	return res.addr;
}
gb_internal i64 lb_known_value_address_alignment(lbProcedure *p, lbValue value, lbValue ptr, i64 assumed) {
	i64 known = cast(i64)lb_known_address_alignment(p->module, ptr.value, cast(u64)assumed);
	if (lb_is_load_from(value.value, ptr.value)) {
		i64 load_align = LLVMGetAlignment(value.value);
		if (load_align < gb_min(type_align_of(value.type), lb_alignof(LLVMTypeOf(value.value)))) {
			known = gb_min(known, load_align);
		}
	}
	return known;
}

gb_internal lbValue lb_aligned_address_from_load_or_generate_local(lbProcedure *p, lbValue value) {
	lbValue ptr = lb_address_from_load_or_generate_local(p, value);
	i64 align = type_align_of(value.type);
	if (lb_known_value_address_alignment(p, value, ptr, align) < align) {
		ptr = lb_copy_value_to_ptr(p, value, value.type, align);
	}
	return ptr;
}

// NOTE(bill): An address holding `value` that is only to be read, as lb_address_of_load_to_read gives.
gb_internal lbValue lb_address_to_read(lbProcedure *p, lbValue value) {
	if (!p->in_multi_assignment && lb_is_plain_load(p->module, value.value)) {
		return lb_address_of_load_to_read(p, value);
	}
	return lb_address_from_load_or_generate_local(p, value);
}

gb_internal lbValue lb_address_from_load(lbProcedure *p, lbValue value) {
	if (LLVMIsALoadInst(value.value)) {
		lbValue res = {};
		res.value = LLVMGetOperand(value.value, 0);
		res.type = alloc_type_pointer(value.type);
		return res;
	}

	GB_PANIC("lb_address_from_load");
	return {};
}

gb_internal lbValue lb_address_from_load_if_readonly_parameter(lbProcedure *p, lbValue x) {
	if (!LLVMIsALoadInst(x.value)) {
		return {};
	}

	LLVMValueRef optr = LLVMGetOperand(x.value, 0);
	while (optr && LLVMIsABitCastInst(optr)) {
		optr = LLVMGetOperand(optr, 0);
	}
	LLVMAttributeIndex param_index = 1;
	if (p->return_ptr.addr.value) {
		param_index++;
	}

	bool is_parameter = false;
	for (LLVMValueRef param : p->raw_input_parameters) {
		if (param == optr) {
			is_parameter = true;
			break;
		}
		param_index++;
	}
	if (is_parameter) {
		unsigned readonly_attr_kind = LLVMGetEnumAttributeKindForName("readonly", 8);
		unsigned n = LLVMGetAttributeCountAtIndex(p->value, param_index);
		if (n) {
			TEMPORARY_ALLOCATOR_GUARD();
			LLVMAttributeRef *attrs = gb_alloc_array(temporary_allocator(), LLVMAttributeRef, n);
			LLVMGetAttributesAtIndex(p->value, param_index, attrs);
			for (unsigned i = 0; i < n; i++) {
				if (LLVMGetEnumAttributeKind(attrs[i]) == readonly_attr_kind) {
					return lb_address_from_load_or_generate_local(p, x);
				}
			}
		}
	}
	return {};
}


gb_internal lbStructFieldRemapping lb_get_struct_remapping(lbModule *m, Type *t) {
	t = base_type(t);

	LLVMTypeRef struct_type = lb_type(m, t);

	mutex_lock(&m->types_mutex);

	// NOTE(jakub): It's very important to check the type pointer first,
	// because two disctinct but similar structs can end up with the same LLVMTypeRef after interning.
	// (For example struct{u16,u8} looks identical to LLVM as struct{u16,u8,u8} once padding fields are inserted.)
	auto *field_remapping = map_get(&m->struct_field_remapping, cast(void *)t);
	if (field_remapping == nullptr) {
		field_remapping = map_get(&m->struct_field_remapping, cast(void *)struct_type);
	}

	mutex_unlock(&m->types_mutex);

	GB_ASSERT_MSG(field_remapping != nullptr, "%s", type_to_string(t));
	return *field_remapping;
}

gb_internal i32 lb_convert_struct_index(lbModule *m, Type *t, i32 index) {
	if (t->kind == Type_Struct) {
		if (t->Struct.is_raw_union) {
			return 0;
		}
		auto field_remapping = lb_get_struct_remapping(m, t);
		return field_remapping[index];
	} else if (is_type_any(t) && build_context.ptr_size == 4) {
		GB_ASSERT(t->kind == Type_Basic);
		GB_ASSERT(t->Basic.kind == Basic_any);
		switch (index) {
		case 0: return 0; // data
		case 1: return 2; // id
		default: GB_PANIC("index > 1");
		}
	} else if (build_context.ptr_size != build_context.int_size) {
		switch (t->kind) {
		case Type_Basic:
			if (t->Basic.kind != Basic_string &&
			    t->Basic.kind != Basic_string16) {
				break;
			}
			/*fallthrough*/
		case Type_Slice:
			GB_ASSERT(build_context.ptr_size*2 == build_context.int_size);
			switch (index) {
			case 0: return 0; // data
			case 1: return 2; // len
			}
			break;
		case Type_DynamicArray:
			GB_ASSERT(build_context.ptr_size*2 == build_context.int_size);
			switch (index) {
			case 0: return 0; // data
			case 1: return 2; // len
			case 2: return 3; // cap
			case 3: return 4; // allocator
			}
			break;
		case Type_SoaPointer:
			GB_ASSERT(build_context.ptr_size*2 == build_context.int_size);
			switch (index) {
			case 0: return 0; // data
			case 1: return 2; // offset
			}
			break;
		}
	}
	if (t->kind == Type_FixedCapacityDynamicArray) {
		switch (index) {
		case 0: return 0; // data
		case 1:
			if (t->FixedCapacityDynamicArray.padding_needed > 0)  {
				return 2;
			}
			return 1;
		}
	}

	return index;
}

gb_internal LLVMTypeRef lb_type_padding_filler(lbModule *m, i64 padding, i64 padding_align) {
	MUTEX_GUARD(&m->pad_types_mutex);
	if (padding % padding_align == 0) {
		for (auto pd : m->pad_types) {
			if (pd.padding == padding && pd.padding_align == padding_align) {
				return pd.type;
			}
		}
	} else {
		for (auto pd : m->pad_types) {
			if (pd.padding == padding && pd.padding_align == 1) {
				return pd.type;
			}
		}
	}

	// NOTE(bill): limit to `[N x u64]` to prevent ABI issues
	padding_align = gb_clamp(padding_align, 1, 8);
	if (padding % padding_align == 0) {
		LLVMTypeRef elem = nullptr;
		isize len = padding/padding_align;
		switch (padding_align) {
		case 1: elem = lb_type(m, t_u8);  break;
		case 2: elem = lb_type(m, t_u16); break;
		case 4: elem = lb_type(m, t_u32); break;
		case 8: elem = lb_type(m, t_u64); break;
		}

		GB_ASSERT_MSG(elem != nullptr, "Invalid lb_type_padding_filler padding and padding_align: %lld", padding_align);

		LLVMTypeRef type = nullptr;
		if (len != 1) {
			type = llvm_array_type(elem, len);
		} else {
			type = elem;
		}
		array_add(&m->pad_types, lbPadType{padding, padding_align, type});
		return type;
	} else {
		LLVMTypeRef type = llvm_array_type(lb_type(m, t_u8), padding);
		array_add(&m->pad_types, lbPadType{padding, 1, type});
		return type;
	}
}


gb_global char const *llvm_type_kinds[] = {
	"LLVMVoidTypeKind",
	"LLVMHalfTypeKind",
	"LLVMFloatTypeKind",
	"LLVMDoubleTypeKind",
	"LLVMX86_FP80TypeKind",
	"LLVMFP128TypeKind",
	"LLVMPPC_FP128TypeKind",
	"LLVMLabelTypeKind",
	"LLVMIntegerTypeKind",
	"LLVMFunctionTypeKind",
	"LLVMStructTypeKind",
	"LLVMArrayTypeKind",
	"LLVMPointerTypeKind",
	"LLVMVectorTypeKind",
	"LLVMMetadataTypeKind",
	"LLVMX86_MMXTypeKind",
	"LLVMTokenTypeKind",
	"LLVMScalableVectorTypeKind",
	"LLVMBFloatTypeKind",
};

gb_internal lbValue lb_emit_struct_ep_internal(lbProcedure *p, lbValue s, i32 index, Type *result_type) {
	Type *t = base_type(type_deref(s.type));

	i32 original_index = index;
	index = lb_convert_struct_index(p->module, t, index);
	lbModule *m = p->module;

	if (lb_is_const(s)) {
		// NOTE(bill): this cannot be replaced with lb_emit_epi
		lbValue res = {};
		LLVMValueRef indices[2] = {llvm_zero(m), LLVMConstInt(lb_type(m, t_i32), index, false)};
		res.type = alloc_type_pointer(result_type);
		res.value = LLVMConstGEP2(lb_type(m, type_deref(s.type)), s.value, indices, gb_count_of(indices));
		res.value = LLVMConstPointerCast(res.value, lb_type(m, res.type));
		return res;
	} else {
		lbValue res = {};
		LLVMTypeRef st = lb_type(m, type_deref(s.type));
		// gb_printf_err("%s\n", type_to_string(s.type));
		// gb_printf_err("%s\n", LLVMPrintTypeToString(LLVMTypeOf(s.value)));
		// gb_printf_err("%d\n", index);
		GB_ASSERT_MSG(LLVMGetTypeKind(st) == LLVMStructTypeKind, "%s", llvm_type_kinds[LLVMGetTypeKind(st)]);
		unsigned count = LLVMCountStructElementTypes(st);
		GB_ASSERT_MSG(count >= cast(unsigned)index, "%u %d %d", count, index, original_index);

		res.type = alloc_type_pointer(result_type);
		res.value = LLVMBuildStructGEP2(p->builder, st, s.value, cast(unsigned)index, "");
		res.value = LLVMBuildPointerCast(p->builder, res.value, lb_type(m, res.type), "");
		return res;
	}
}

gb_internal lbValue lb_emit_tuple_ep(lbProcedure *p, lbValue ptr, i32 index) {
	Type *t = type_deref(ptr.type);
	GB_ASSERT(is_type_tuple(t));
	Type *result_type = t->Tuple.variables[index]->type;

	lbValue res = {};
	lbTupleFix *tf = map_get(&p->tuple_fix_map, ptr.value);
	if (tf) {
		res = tf->values[index];
		GB_ASSERT(are_types_identical(res.type, result_type));
		res = lb_address_from_load_or_generate_local(p, res);
	} else {
		res = lb_emit_struct_ep_internal(p, ptr, index, result_type);
	}
	return res;
}


gb_internal lbValue lb_emit_struct_ep(lbProcedure *p, lbValue s, i32 index) {
	GB_ASSERT(is_type_pointer(s.type));
	Type *t = base_type(type_deref(s.type));
	Type *result_type = nullptr;

	if (is_type_struct(t)) {
		result_type = get_struct_field_type(t, index);
	} else if (is_type_union(t)) {
		GB_ASSERT(index == -1);
		return lb_emit_union_tag_ptr(p, s);
	} else if (is_type_tuple(t)) {
		return lb_emit_tuple_ep(p, s, index);
	} else if (is_type_complex(t)) {
		Type *ft = base_complex_elem_type(t);
		switch (index) {
		case 0: result_type = ft; break;
		case 1: result_type = ft; break;
		}
	} else if (is_type_quaternion(t)) {
		Type *ft = base_complex_elem_type(t);
		switch (index) {
		case 0: result_type = ft; break;
		case 1: result_type = ft; break;
		case 2: result_type = ft; break;
		case 3: result_type = ft; break;
		case -1:
			{
				lbValue res = {};
				res.type = alloc_type_pointer(alloc_type_array(ft, 3));
				if (lb_is_const(s)) {
					res.value = LLVMConstPointerCast(s.value, lb_type(p->module, res.type));
				} else {
					res.value = LLVMBuildPointerCast(p->builder, s.value, lb_type(p->module, res.type), "");
				}
				return res;
			}
		}
	} else if (is_type_slice(t)) {
		switch (index) {
		case 0: result_type = alloc_type_pointer(t->Slice.elem); break;
		case 1: result_type = t_int; break;
		}
	} else if (is_type_string16(t)) {
		switch (index) {
		case 0: result_type = t_u16_ptr; break;
		case 1: result_type = t_int;    break;
		}
	} else if (is_type_string(t)) {
		switch (index) {
		case 0: result_type = t_u8_ptr; break;
		case 1: result_type = t_int;    break;
		}
	} else if (is_type_any(t)) {
		switch (index) {
		case 0: result_type = t_rawptr; break;
		case 1: result_type = t_typeid; break;
		default: GB_PANIC("index > 1");
		}
	} else if (is_type_dynamic_array(t)) {
		switch (index) {
		case 0: result_type = alloc_type_pointer(t->DynamicArray.elem); break;
		case 1: result_type = t_int;       break;
		case 2: result_type = t_int;       break;
		case 3: result_type = t_allocator; break;
		}
	} else if (is_type_fixed_capacity_dynamic_array(t)) {
		switch (index) {
		case 0: result_type = alloc_type_array(t->FixedCapacityDynamicArray.elem, t->FixedCapacityDynamicArray.capacity); break;
		case 1: result_type = t_int; break;
		}
	} else if (is_type_map(t)) {
		init_map_internal_debug_types(t);
		Type *itp = alloc_type_pointer(t_raw_map);
		s = lb_emit_transmute(p, s, itp);

		switch (index) {
		case 0: result_type = get_struct_field_type(t_raw_map, 0); break;
		case 1: result_type = get_struct_field_type(t_raw_map, 1); break;
		case 2: result_type = get_struct_field_type(t_raw_map, 2); break;
		}
	} else if (is_type_array(t)) {
		return lb_emit_array_epi(p, s, index);
	} else if (is_type_soa_pointer(t)) {
		switch (index) {
		case 0: result_type = alloc_type_pointer(t->SoaPointer.elem); break;
		case 1: result_type = t_int; break;
		}
	} else {
		GB_PANIC("TODO(bill): struct_gep type: %s, %d", type_to_string(s.type), index);
	}

	GB_ASSERT_MSG(result_type != nullptr, "%s %d", type_to_string(t), index);

	lbValue gep = lb_emit_struct_ep_internal(p, s, index, result_type);

	Type *bt = base_type(t);
	if (bt->kind == Type_Struct) {
		if (bt->Struct.is_packed) {
			lb_set_metadata_custom_u64(p->module, gep.value, ODIN_METADATA_IS_PACKED, 1);
			GB_ASSERT(lb_get_metadata_custom_u64(p->module, gep.value, ODIN_METADATA_IS_PACKED) == 1);
		}
		u64 align_max = bt->Struct.custom_max_field_align;
		u64 align_min = bt->Struct.custom_min_field_align;
		u64 align_custom = cast(u64)bt->Struct.custom_align;
		if (align_custom != 0) {
			align_max = align_max ? gb_min(align_max, align_custom) : align_custom;
		}
		GB_ASSERT(align_min == 0 || align_max == 0 || align_min <= align_max);
		if (align_max) {
			lb_set_metadata_custom_u64(p->module, gep.value, ODIN_METADATA_MAX_ALIGN, align_max);
			GB_ASSERT(lb_get_metadata_custom_u64(p->module, gep.value, ODIN_METADATA_MAX_ALIGN) == align_max);
		}
		if (align_min) {
			lb_set_metadata_custom_u64(p->module, gep.value, ODIN_METADATA_MIN_ALIGN, align_min);
			GB_ASSERT(lb_get_metadata_custom_u64(p->module, gep.value, ODIN_METADATA_MIN_ALIGN) == align_min);
		}
	}

	return gep;
}

gb_internal lbValue lb_emit_tuple_ev(lbProcedure *p, lbValue value, i32 index) {
	Type *t = value.type;
	GB_ASSERT(is_type_tuple(t));
	Type *result_type = t->Tuple.variables[index]->type;

	lbValue res = {};
	lbTupleFix *tf = map_get(&p->tuple_fix_map, value.value);
	if (tf) {
		res = tf->values[index];
		GB_ASSERT(are_types_identical(res.type, result_type));
	} else {
		if (t->Tuple.variables.count == 1) {
			GB_ASSERT(index == 0);
			// value.type = result_type;
			return value;
		}
		if (LLVMIsALoadInst(value.value)) {
			lbValue res = {};
			res.value = LLVMGetOperand(value.value, 0);
			res.type = alloc_type_pointer(value.type);
			lbValue ptr = lb_emit_struct_ep(p, res, index);
			return lb_emit_load(p, ptr);
		}

		res.value = LLVMBuildExtractValue(p->builder, value.value, cast(unsigned)index, "");
		res.type = result_type;
	}
	return res;
}

gb_internal lbValue lb_emit_struct_ev(lbProcedure *p, lbValue s, i32 index) {
	Type *t = base_type(s.type);
	if (is_type_tuple(t)) {
		return lb_emit_tuple_ev(p, s, index);
	}

	if (lb_is_plain_load(p->module, s.value)) {
		lbValue res = {};
		res.value = LLVMGetOperand(s.value, 0);
		res.type = alloc_type_pointer(s.type);
		lbValue ptr = lb_emit_struct_ep(p, res, index);
		return lb_emit_load(p, ptr);
	}

	Type *result_type = nullptr;

	switch (t->kind) {
	case Type_Basic:
		switch (t->Basic.kind) {
		case Basic_string16:
			switch (index) {
			case 0: result_type = t_u16_ptr; break;
			case 1: result_type = t_int;    break;
			}
			break;
		case Basic_string:
			switch (index) {
			case 0: result_type = t_u8_ptr; break;
			case 1: result_type = t_int;    break;
			}
			break;
		case Basic_any:
			switch (index) {
			case 0: result_type = t_rawptr; break;
			case 1: result_type = t_typeid; break;
			}
			break;
		case Basic_complex32:
		case Basic_complex64:
		case Basic_complex128:
		{
			Type *ft = base_complex_elem_type(t);
			switch (index) {
			case 0: result_type = ft; break;
			case 1: result_type = ft; break;
			}
			break;
		}
		case Basic_quaternion64:
		case Basic_quaternion128:
		case Basic_quaternion256:
		{
			Type *ft = base_complex_elem_type(t);
			switch (index) {
			case 0: result_type = ft; break;
			case 1: result_type = ft; break;
			case 2: result_type = ft; break;
			case 3: result_type = ft; break;
			case -1: {
				lbValue ptr_q = lb_address_from_load_or_generate_local(p, s);
				lbValue ptr_xyz = lb_emit_struct_ep(p, ptr_q, -1);
				return lb_emit_load(p, ptr_xyz);
			}
			}
			break;
		}
		}
		break;
	case Type_Struct:
		result_type = get_struct_field_type(t, index);
		break;
	case Type_Union:
		GB_ASSERT(index == -1);
		// return lb_emit_union_tag_value(p, s);
		GB_PANIC("lb_emit_union_tag_value");

	case Type_Tuple:
		return lb_emit_tuple_ev(p, s, index);
	case Type_Slice:
		switch (index) {
		case 0: result_type = alloc_type_pointer(t->Slice.elem); break;
		case 1: result_type = t_int; break;
		}
		break;
	case Type_DynamicArray:
		switch (index) {
		case 0: result_type = alloc_type_pointer(t->DynamicArray.elem); break;
		case 1: result_type = t_int;                                    break;
		case 2: result_type = t_int;                                    break;
		case 3: result_type = t_allocator;                              break;
		}
		break;

	case Type_FixedCapacityDynamicArray:
		switch (index) {
		case 0: result_type = alloc_type_array(t->FixedCapacityDynamicArray.elem, t->FixedCapacityDynamicArray.capacity); break;
		case 1: result_type = t_int; break;
		}
		break;

	case Type_Map:
		{
			init_map_internal_debug_types(t);
			switch (index) {
			case 0: result_type = get_struct_field_type(t_raw_map, 0); break;
			case 1: result_type = get_struct_field_type(t_raw_map, 1); break;
			case 2: result_type = get_struct_field_type(t_raw_map, 2); break;
			}
		}
		break;

	case Type_Array:
		result_type = t->Array.elem;
		break;

	case Type_SoaPointer:
		switch (index) {
		case 0: result_type = alloc_type_pointer(t->SoaPointer.elem); break;
		case 1: result_type = t_int; break;
		}
		break;

	default:
		GB_PANIC("TODO(bill): struct_ev type: %s, %d", type_to_string(s.type), index);
		break;
	}

	GB_ASSERT_MSG(result_type != nullptr, "%s, %d", type_to_string(s.type), index);

	index = lb_convert_struct_index(p->module, t, index);

	lbValue res = {};
	res.value = LLVMBuildExtractValue(p->builder, s.value, cast(unsigned)index, "");
	res.type = result_type;
	return res;
}

gb_internal lbValue lb_emit_deep_field_gep(lbProcedure *p, lbValue e, Selection sel) {
	GB_ASSERT(sel.index.count > 0);
	Type *type = type_deref(e.type);

	for_array(i, sel.index) {
		i32 index = cast(i32)sel.index[i];
		if (is_type_pointer(type)) {
			type = type_deref(type);
			e = lb_emit_load(p, e);
		}
		type = core_type(type);

		if (type->kind == Type_SoaPointer) {
			// #soa pointer is {^container, index}; index into the selected
			// column, then keep walking remaining selection indices (e.g. `using`)
			lbValue addr = lb_emit_struct_ep(p, e, 0);
			lbValue soa_index = lb_emit_struct_ep(p, e, 1);
			addr = lb_emit_load(p, addr);
			soa_index = lb_emit_load(p, soa_index);

			Type *t = base_type(type_deref(addr.type));
			GB_ASSERT(is_type_soa_struct(t));

			i32 column = 0;
			isize next = i;
			Type *split = soa_split_select(t->Struct.soa_elem, sel, &next, &column);
			GB_ASSERT_MSG(split == nullptr, "a '#soa_split' field has no address");
			i = next-1;

			lbValue arr = lb_emit_struct_ep(p, addr, column);

			if (soa_has_inline_fields(t)) {
				e = lb_emit_array_ep(p, arr, soa_index);
			} else {
				e = lb_emit_ptr_offset(p, lb_emit_load(p, arr), soa_index);
			}
			e.type = alloc_type_multi_pointer_to_pointer(e.type);
			type = type_deref(e.type);

		} else if (is_type_quaternion(type)) {
			e = lb_emit_struct_ep(p, e, index);
		} else if (is_type_raw_union(type)) {
			type = get_struct_field_type(type, index);
			e = lb_emit_struct_ep(p, e, index);
		} else if (is_type_struct(type)) {
			type = get_struct_field_type(type, index);
			e = lb_emit_struct_ep(p, e, index);
		} else if (type->kind == Type_Union) {
			GB_ASSERT(index == -1);
			type = t_type_info_ptr;
			e = lb_emit_struct_ep(p, e, index);
		} else if (type->kind == Type_Tuple) {
			type = type->Tuple.variables[index]->type;
			e = lb_emit_struct_ep(p, e, index);
		} else if (type->kind == Type_Basic) {
			switch (type->Basic.kind) {
			case Basic_any: {
				if (index == 0) {
					type = t_rawptr;
				} else if (index == 1) {
					type = t_typeid;
				}
				e = lb_emit_struct_ep(p, e, index);
				break;
			}

			case Basic_string:
				e = lb_emit_struct_ep(p, e, index);
				break;

			case Basic_string16:
				e = lb_emit_struct_ep(p, e, index);
				break;

			default:
				GB_PANIC("un-gep-able type %s", type_to_string(type));
				break;
			}
		} else if (type->kind == Type_Slice) {
			e = lb_emit_struct_ep(p, e, index);
		} else if (type->kind == Type_DynamicArray) {
			e = lb_emit_struct_ep(p, e, index);
		} else if (type->kind == Type_Array) {
			e = lb_emit_array_epi(p, e, index);
		} else if (type->kind == Type_Map) {
			e = lb_emit_struct_ep(p, e, index);
		} else {
			GB_PANIC("un-gep-able type %s", type_to_string(type));
		}
	}

	return e;
}


gb_internal lbValue lb_emit_deep_field_ev(lbProcedure *p, lbValue e, Selection sel) {
	lbValue ptr = lb_address_from_load_or_generate_local(p, e);
	lbValue res = lb_emit_deep_field_gep(p, ptr, sel);
	return lb_emit_load(p, res);
}


gb_internal lbValue lb_emit_array_ep(lbProcedure *p, lbValue s, lbValue index) {
	Type *t = s.type;
	GB_ASSERT_MSG(is_type_pointer(t), "%s", type_to_string(t));
	Type *st = base_type(type_deref(t));
	GB_ASSERT_MSG(is_type_array(st) || is_type_enumerated_array(st) || is_type_matrix(st), "%s", type_to_string(st));
	GB_ASSERT_MSG(is_type_integer(core_type(index.type)), "%s", type_to_string(index.type));

	LLVMValueRef indices[2] = {};
	indices[0] = llvm_zero(p->module);
	indices[1] = lb_emit_conv(p, index, t_int).value;

	Type *ptr = base_array_type(st);
	lbValue res = {};

	if (LLVMIsConstant(s.value) && LLVMIsConstant(index.value)) {
		res.value = LLVMConstGEP2(lb_type(p->module, st), s.value, indices, gb_count_of(indices));
	} else {
		res.value = LLVMBuildGEP2(p->builder, lb_type(p->module, st), s.value, indices, gb_count_of(indices), "");
	}
	res.type = alloc_type_pointer(ptr);
	return res;
}

gb_internal lbValue lb_emit_array_epi(lbProcedure *p, lbValue s, isize index) {
	Type *t = s.type;
	GB_ASSERT(is_type_pointer(t));
	Type *st = base_type(type_deref(t));

	GB_ASSERT(0 <= index);
	if (is_type_fixed_capacity_dynamic_array(st)) {
		lbValue data = lb_emit_struct_ep(p, s, 0);
		return lb_emit_epi(p, data, index);
	}

	GB_ASSERT_MSG(is_type_array(st) || is_type_enumerated_array(st) || is_type_matrix(st), "%s", type_to_string(st));
	return lb_emit_epi(p, s, index);
}
gb_internal lbValue lb_emit_array_epi(lbModule *m, lbValue s, isize index) {
	Type *t = s.type;
	GB_ASSERT(is_type_pointer(t));
	Type *st = base_type(type_deref(t));
	GB_ASSERT(0 <= index);
	if (is_type_fixed_capacity_dynamic_array(st)) {
		lbValue data = lb_emit_epi(m, s, 0);
		return lb_emit_epi(m, data, index);
	}

	GB_ASSERT_MSG(is_type_array(st) || is_type_enumerated_array(st) || is_type_matrix(st), "%s", type_to_string(st));
	return lb_emit_epi(m, s, index);
}

gb_internal lbValue lb_emit_ptr_offset(lbProcedure *p, lbValue ptr, lbValue index) {
	index = lb_emit_conv(p, index, t_int);
	LLVMValueRef indices[1] = {index.value};
	lbValue res = {};
	res.type = ptr.type;
	LLVMTypeRef type = lb_type(p->module, type_deref(res.type, true));

	if (lb_is_const(ptr) && lb_is_const(index)) {
		res.value = LLVMConstGEP2(type, ptr.value, indices, 1);
	} else {
		res.value = LLVMBuildGEP2(p->builder, type, ptr.value, indices, 1, "");
	}
	return res;
}

gb_internal lbValue lb_const_ptr_offset(lbModule *m, lbValue ptr, lbValue index) {
	LLVMValueRef indices[1] = {index.value};
	lbValue res = {};
	res.type = ptr.type;
	LLVMTypeRef type = lb_type(m, type_deref(res.type, true));

	GB_ASSERT(lb_is_const(ptr) && lb_is_const(index));
	res.value = LLVMConstGEP2(type, ptr.value, indices, 1);
	return res;
}

gb_internal lbValue lb_emit_matrix_epi(lbProcedure *p, lbValue s, isize row, isize column) {
	Type *t = s.type;
	GB_ASSERT(is_type_pointer(t));
	Type *mt = base_type(type_deref(t));

	if (!is_type_matrix(mt) || !mt->Matrix.is_row_major) {
		if (column == 0) {
			GB_ASSERT_MSG(is_type_matrix(mt) || is_type_array_like(mt), "%s", type_to_string(mt));
			return lb_emit_epi(p, s, row);
		} else if (row == 0 && is_type_array_like(mt)) {
			return lb_emit_epi(p, s, column);
		}
	}

	GB_ASSERT_MSG(is_type_matrix(mt), "%s", type_to_string(mt));

	isize offset = matrix_indices_to_offset(mt, row, column);
	return lb_emit_epi(p, s, offset);
}

gb_internal lbValue lb_emit_matrix_ep(lbProcedure *p, lbValue s, lbValue row, lbValue column) {
	Type *t = s.type;
	GB_ASSERT(is_type_pointer(t));
	Type *mt = base_type(type_deref(t));
	GB_ASSERT_MSG(is_type_matrix(mt), "%s", type_to_string(mt));

	Type *ptr = base_array_type(mt);

	LLVMValueRef stride_elems = lb_const_int(p->module, t_int, matrix_type_stride_in_elems(mt)).value;

	row = lb_emit_conv(p, row, t_int);
	column = lb_emit_conv(p, column, t_int);

	LLVMValueRef index = nullptr;

	if (mt->Matrix.is_row_major) {
		index = LLVMBuildAdd(p->builder, column.value, LLVMBuildMul(p->builder, row.value, stride_elems, ""), "");
	} else {
		index = LLVMBuildAdd(p->builder, row.value, LLVMBuildMul(p->builder, column.value, stride_elems, ""), "");
	}

	LLVMValueRef indices[2] = {
		LLVMConstInt(lb_type(p->module, t_int), 0, false),
		index,
	};

	LLVMTypeRef type = lb_type(p->module, mt);
	lbValue res = {};
	if (lb_is_const(s) && LLVMIsConstant(index)) {
		res.value = LLVMConstGEP2(type, s.value, indices, gb_count_of(indices));
	} else {
		res.value = LLVMBuildGEP2(p->builder, type, s.value, indices, gb_count_of(indices), "");
	}
	res.type = alloc_type_pointer(ptr);
	return res;
}

gb_internal lbValue lb_emit_matrix_ev(lbProcedure *p, lbValue s, isize row, isize column) {
	Type *t = s.type;
	Type *mt = base_type(t);
	GB_ASSERT_MSG(is_type_matrix(mt), "%s", type_to_string(mt));

	isize stride_elems = matrix_type_stride_in_elems(mt);

	isize index = -1;

	if (mt->Matrix.is_row_major) {
		index = column + (row * stride_elems);
	} else {
		index = row + (column * stride_elems);
	}

	lbValue res = {};
	res.value = LLVMBuildExtractValue(p->builder, s.value, cast(unsigned)index, "");
	res.type = base_array_type(mt);
	return res;
}

gb_internal void lb_fill_slice(lbProcedure *p, lbAddr const &slice, lbValue base_elem, lbValue len) {
	Type *t = lb_addr_type(slice);
	GB_ASSERT(is_type_slice(t));
	lbValue ptr = lb_addr_get_ptr(p, slice);
	lbValue data = lb_emit_struct_ep(p, ptr, 0);
	if (are_types_identical(type_deref(base_elem.type, true), type_deref(type_deref(data.type), true))) {
		base_elem = lb_emit_conv(p, base_elem, type_deref(data.type));
	}
	lb_emit_store(p, data, base_elem);
	lb_emit_store(p, lb_emit_struct_ep(p, ptr, 1), len);
}
gb_internal void lb_fill_string(lbProcedure *p, lbAddr const &string, lbValue base_elem, lbValue len) {
	Type *t = lb_addr_type(string);
	GB_ASSERT(is_type_string(t));
	lbValue ptr = lb_addr_get_ptr(p, string);
	lbValue data = lb_emit_struct_ep(p, ptr, 0);
	if (are_types_identical(type_deref(base_elem.type, true), type_deref(type_deref(data.type), true))) {
		base_elem = lb_emit_conv(p, base_elem, type_deref(data.type));
	}
	lb_emit_store(p, data, base_elem);
	lb_emit_store(p, lb_emit_struct_ep(p, ptr, 1), len);
}

gb_internal lbValue lb_emit_struct_iv(lbProcedure *p, lbValue agg, lbValue field, i32 index) {
	Type *t = base_type(agg.type);
	i32 mapped_index = lb_convert_struct_index(p->module, t, index);
	lbValue res = {};
	res.value = LLVMBuildInsertValue(p->builder, agg.value, field.value, cast(unsigned)mapped_index, "");
	res.type = agg.type;
	return res;
}

gb_internal lbValue lb_build_struct_value(lbProcedure *p, Type *type, lbValue *fields, isize count) {
	LLVMTypeRef llvm_type = lb_type(p->module, type);
	lbValue agg = {};
	// agg.value = LLVMGetPoison(llvm_type);
	agg.value = LLVMConstNull(llvm_type);
	agg.type = type;
	for (isize i = 0; i < count; i++) {
		agg = lb_emit_struct_iv(p, agg, fields[i], cast(i32)i);
	}
	return agg;
}

gb_internal lbValue lb_make_slice_value(lbProcedure *p, Type *slice_type, lbValue elem, lbValue len) {
	GB_ASSERT(is_type_slice(slice_type));
	lbValue fields[2] = {elem, len};
	return lb_build_struct_value(p, slice_type, fields, 2);
}

gb_internal lbValue lb_make_string_value(lbProcedure *p, Type *string_type, lbValue elem, lbValue len) {
	GB_ASSERT(is_type_string(string_type));
	lbValue fields[2] = {elem, len};
	return lb_build_struct_value(p, string_type, fields, 2);
}


gb_internal lbValue lb_string_elem(lbProcedure *p, lbValue string) {
	Type *t = base_type(string.type);
	if (t->kind == Type_Basic && t->Basic.kind == Basic_string16) {
		return lb_emit_struct_ev(p, string, 0);
	}
	GB_ASSERT(t->kind == Type_Basic && t->Basic.kind == Basic_string);
	return lb_emit_struct_ev(p, string, 0);
}
gb_internal lbValue lb_string_len(lbProcedure *p, lbValue string) {
	Type *t = base_type(string.type);
	if (t->kind == Type_Basic && t->Basic.kind == Basic_string16) {
		return lb_emit_struct_ev(p, string, 1);
	}
	GB_ASSERT_MSG(t->kind == Type_Basic && t->Basic.kind == Basic_string, "%s", type_to_string(t));
	return lb_emit_struct_ev(p, string, 1);
}

gb_internal lbValue lb_cstring_len(lbProcedure *p, lbValue value) {
	GB_ASSERT(is_type_cstring(value.type));
	auto args = array_make<lbValue>(permanent_allocator(), 1);
	args[0] = lb_emit_conv(p, value, t_cstring);
	return lb_emit_runtime_call(p, "cstring_len", args);
}
gb_internal lbValue lb_cstring16_len(lbProcedure *p, lbValue value) {
	GB_ASSERT(is_type_cstring16(value.type));
	auto args = array_make<lbValue>(permanent_allocator(), 1);
	args[0] = lb_emit_conv(p, value, t_cstring16);
	return lb_emit_runtime_call(p, "cstring16_len", args);
}


gb_internal lbValue lb_array_elem(lbProcedure *p, lbValue array_ptr) {
	Type *t = type_deref(array_ptr.type);
	GB_ASSERT(is_type_array(t));
	return lb_emit_struct_ep(p, array_ptr, 0);
}

gb_internal lbValue lb_slice_elem(lbProcedure *p, lbValue slice) {
	GB_ASSERT(is_type_slice(slice.type));
	return lb_emit_struct_ev(p, slice, 0);
}
gb_internal lbValue lb_slice_len(lbProcedure *p, lbValue slice) {
	GB_ASSERT(is_type_slice(slice.type));
	return lb_emit_struct_ev(p, slice, 1);
}
gb_internal lbValue lb_dynamic_array_elem(lbProcedure *p, lbValue da) {
	GB_ASSERT(is_type_dynamic_array(da.type));
	return lb_emit_struct_ev(p, da, 0);
}
gb_internal lbValue lb_dynamic_array_len(lbProcedure *p, lbValue da) {
	GB_ASSERT(is_type_dynamic_array(da.type));
	return lb_emit_struct_ev(p, da, 1);
}
gb_internal lbValue lb_dynamic_array_cap(lbProcedure *p, lbValue da) {
	GB_ASSERT(is_type_dynamic_array(da.type));
	return lb_emit_struct_ev(p, da, 2);
}

gb_internal lbValue lb_fixed_capacity_dynamic_array_len(lbProcedure *p, lbValue da) {
	GB_ASSERT(is_type_fixed_capacity_dynamic_array(da.type));
	return lb_emit_struct_ev(p, da, 1);
}

gb_internal lbValue lb_map_len(lbProcedure *p, lbValue value) {
	GB_ASSERT_MSG(is_type_map(value.type) || are_types_identical(value.type, t_raw_map), "%s", type_to_string(value.type));
	lbValue len = lb_emit_struct_ev(p, value, 1);
	return lb_emit_conv(p, len, t_int);
}
gb_internal lbValue lb_map_len_ptr(lbProcedure *p, lbValue map_ptr) {
	Type *type = map_ptr.type;
	GB_ASSERT(is_type_pointer(type));
	type = type_deref(type);
	GB_ASSERT_MSG(is_type_map(type) || are_types_identical(type, t_raw_map), "%s", type_to_string(type));
	return lb_emit_struct_ep(p, map_ptr, 1);
}

gb_internal lbValue lb_map_cap(lbProcedure *p, lbValue value) {
	GB_ASSERT_MSG(is_type_map(value.type) || are_types_identical(value.type, t_raw_map), "%s", type_to_string(value.type));
	lbValue zero = lb_const_int(p->module, t_uintptr, 0);
	lbValue one = lb_const_int(p->module, t_uintptr, 1);

	lbValue mask = lb_const_int(p->module, t_uintptr, MAP_CACHE_LINE_SIZE-1);

	lbValue data = lb_emit_struct_ev(p, value, 0);
	lbValue log2_cap = lb_emit_arith(p, Token_And, data, mask, t_uintptr);
	lbValue cap = lb_emit_arith(p, Token_Shl, one, log2_cap, t_uintptr);
	lbValue cmp = lb_emit_comp(p, Token_CmpEq, data, zero);
	return lb_emit_conv(p, lb_emit_select(p, cmp, zero, cap), t_int);
}

gb_internal lbValue lb_map_data_uintptr(lbProcedure *p, lbValue value) {
	GB_ASSERT(is_type_map(value.type) || are_types_identical(value.type, t_raw_map));
	lbValue data = lb_emit_struct_ev(p, value, 0);
	u64 mask_value = 0;
	if (build_context.ptr_size == 4) {
		mask_value = 0xfffffffful & ~(MAP_CACHE_LINE_SIZE-1);
	} else {
		mask_value = 0xffffffffffffffffull & ~(MAP_CACHE_LINE_SIZE-1);
	}
	lbValue mask = lb_const_int(p->module, t_uintptr, mask_value);
	return lb_emit_arith(p, Token_And, data, mask, t_uintptr);
}


gb_internal lbValue lb_soa_struct_len(lbProcedure *p, lbValue value) {
	Type *t = base_type(value.type);
	bool is_ptr = false;
	if (is_type_pointer(t)) {
		is_ptr = true;
		t = base_type(type_deref(t));
	}


	if (t->Struct.soa_kind == StructSoa_Fixed) {
		return lb_const_int(p->module, t_int, t->Struct.soa_count);
	}

	GB_ASSERT(t->Struct.soa_kind == StructSoa_Slice ||
	          t->Struct.soa_kind == StructSoa_Dynamic ||
	          t->Struct.soa_kind == StructSoa_FixedCapacityDynamic);

	isize n = soa_field_count(t);

	if (is_ptr) {
		lbValue v = lb_emit_struct_ep(p, value, cast(i32)n);
		return lb_emit_load(p, v);
	}
	return lb_emit_struct_ev(p, value, cast(i32)n);
}

gb_internal lbValue lb_soa_struct_cap(lbProcedure *p, lbValue value) {
	Type *t = base_type(value.type);

	bool is_ptr = false;
	if (is_type_pointer(t)) {
		is_ptr = true;
		t = base_type(type_deref(t));
	}

	if (soa_has_inline_fields(t)) {
		return lb_const_int(p->module, t_int, t->Struct.soa_count);
	}

	GB_ASSERT(t->Struct.soa_kind == StructSoa_Dynamic);

	isize n = soa_field_count(t)+1;

	if (is_ptr) {
		lbValue v = lb_emit_struct_ep(p, value, cast(i32)n);
		return lb_emit_load(p, v);
	}
	return lb_emit_struct_ev(p, value, cast(i32)n);
}

gb_internal lbValue lb_emit_mul_add(lbProcedure *p, lbValue a, lbValue b, lbValue c, Type *t) {
	lbModule *m = p->module;

	a = lb_emit_conv(p, a, t);
	b = lb_emit_conv(p, b, t);
	c = lb_emit_conv(p, c, t);

	bool is_possible = !is_type_different_to_arch_endianness(t) && is_type_float(t);

	if (is_possible) {
		switch (build_context.metrics.arch) {
		case TargetArch_amd64:
			// NOTE: using the intrinsic when not supported causes slow codegen (See #2928).
			if (type_size_of(t) == 2 || !check_target_feature_is_enabled(str_lit("fma"), nullptr)) {
				is_possible = false;
			}
			break;
		case TargetArch_arm64:
			// possible
			break;
		case TargetArch_i386:
		case TargetArch_wasm32:
		case TargetArch_wasm64p32:
			is_possible = false;
			break;
		}
	}

	if (is_possible) {
		char const *name = "llvm.fma";
		LLVMTypeRef types[1] = { lb_type(m, t) };
		LLVMValueRef values[3] = {
				a.value,
				b.value,
				c.value };
		LLVMValueRef call = lb_call_intrinsic(p, name, values, gb_count_of(values), types, gb_count_of(types));
		return {call, t};
	} else {
		lbValue x = lb_emit_arith(p, Token_Mul, a, b, t);
		lbValue y = lb_emit_arith(p, Token_Add, x, c, t);
		return y;
	}
}

gb_internal LLVMValueRef llvm_mask_iota(lbModule *m, unsigned start, unsigned count) {
	auto iota = slice_make<LLVMValueRef>(temporary_allocator(), count);
	for (unsigned i = 0; i < count; i++) {
		iota[i] = lb_const_int(m, t_u32, start+i).value;
	}
	return LLVMConstVector(iota.data, count);
}

gb_internal LLVMValueRef llvm_mask_zero(lbModule *m, unsigned count) {
	return LLVMConstNull(LLVMVectorType(lb_type(m, t_u32), count));
}

gb_internal LLVMValueRef llvm_mask_same(lbModule *m, unsigned value, unsigned count) {
	auto iota = slice_make<LLVMValueRef>(temporary_allocator(), count);
	for (unsigned i = 0; i < count; i++) {
		iota[i] = lb_const_int(m, t_u32, value).value;
	}
	return LLVMConstVector(iota.data, count);
}


#define LLVM_VECTOR_DUMMY_VALUE(type) LLVMGetUndef((type))
// #define LLVM_VECTOR_DUMMY_VALUE(type) LLVMConstNull((type))


gb_internal LLVMValueRef llvm_basic_shuffle(lbProcedure *p, LLVMValueRef vector, LLVMValueRef mask) {
	return LLVMBuildShuffleVector(p->builder, vector, LLVM_VECTOR_DUMMY_VALUE(LLVMTypeOf(vector)), mask, "");
}
gb_internal LLVMValueRef llvm_basic_const_shuffle(LLVMValueRef vector, LLVMValueRef mask) {
	return LLVMConstShuffleVector(vector, LLVM_VECTOR_DUMMY_VALUE(LLVMTypeOf(vector)), mask);
}



gb_internal LLVMValueRef llvm_vector_broadcast(lbProcedure *p, LLVMValueRef value, unsigned count) {
	GB_ASSERT(count > 0);
	if (LLVMIsConstant(value)) {
		LLVMValueRef single = LLVMConstVector(&value, 1);
		if (count == 1) {
			return single;
		}
		LLVMValueRef mask = llvm_mask_zero(p->module, count);
		return llvm_basic_const_shuffle(single, mask);
	}

	LLVMTypeRef single_type = LLVMVectorType(LLVMTypeOf(value), 1);
	LLVMValueRef single = LLVMBuildBitCast(p->builder, value, single_type, "");
	if (count == 1) {
		return single;
	}
	LLVMValueRef mask = llvm_mask_zero(p->module, count);
	return llvm_basic_shuffle(p, single, mask);
}

gb_internal LLVMValueRef llvm_vector_shuffle_reduction(lbProcedure *p, LLVMValueRef value, LLVMOpcode op_code) {
	LLVMTypeRef original_vector_type = LLVMTypeOf(value);

	GB_ASSERT(LLVMGetTypeKind(original_vector_type) == LLVMVectorTypeKind);
	unsigned len = LLVMGetVectorSize(original_vector_type);

	LLVMValueRef v_zero32 = lb_const_int(p->module, t_u32, 0).value;
	if (len == 1) {
		return LLVMBuildExtractElement(p->builder, value, v_zero32, "");
	}
	GB_ASSERT((len & (len-1)) == 0);

	for (unsigned i = len; i != 1; i >>= 1) {
		unsigned mask_len = i/2;
		LLVMValueRef lhs_mask = llvm_mask_iota(p->module, 0, mask_len);
		LLVMValueRef rhs_mask = llvm_mask_iota(p->module, mask_len, mask_len);
		GB_ASSERT(LLVMTypeOf(lhs_mask) == LLVMTypeOf(rhs_mask));

		LLVMValueRef lhs = llvm_basic_shuffle(p, value, lhs_mask);
		LLVMValueRef rhs = llvm_basic_shuffle(p, value, rhs_mask);
		GB_ASSERT(LLVMTypeOf(lhs) == LLVMTypeOf(rhs));

		value = LLVMBuildBinOp(p->builder, op_code, lhs, rhs, "");
	}
	return LLVMBuildExtractElement(p->builder, value, v_zero32, "");
}

gb_internal LLVMValueRef llvm_vector_expand_to_power_of_two(lbProcedure *p, LLVMValueRef value) {
	LLVMTypeRef vector_type = LLVMTypeOf(value);
	unsigned len = LLVMGetVectorSize(vector_type);
	if (len == 1) {
		return value;
	}
	if ((len & (len-1)) == 0) {
		return value;
	}

	unsigned expanded_len = cast(unsigned)next_pow2(cast(i64)len);
	LLVMValueRef mask = llvm_mask_iota(p->module, 0, expanded_len);
	return LLVMBuildShuffleVector(p->builder, value, LLVMConstNull(vector_type), mask, "");
}

gb_internal LLVMValueRef llvm_vector_reduce_add(lbProcedure *p, LLVMValueRef value) {
	LLVMTypeRef type = LLVMTypeOf(value);
	GB_ASSERT(LLVMGetTypeKind(type) == LLVMVectorTypeKind);
	LLVMTypeRef elem = OdinLLVMGetVectorElementType(type);
	unsigned len = LLVMGetVectorSize(type);
	if (len == 0) {
		return LLVMConstNull(type);
	}

	char const *name = nullptr;
	i32 value_offset = 0;
	i32 value_count  = 0;

	switch (LLVMGetTypeKind(elem)) {
	case LLVMHalfTypeKind:
	case LLVMFloatTypeKind:
	case LLVMDoubleTypeKind:
		name = "llvm.vector.reduce.fadd";
		value_offset = 0;
		value_count = 2;
		break;
	case LLVMIntegerTypeKind:
		name = "llvm.vector.reduce.add";
		value_offset = 1;
		value_count = 1;
		break;
	default:
		GB_PANIC("invalid vector type %s", LLVMPrintTypeToString(type));
		break;
	}

	unsigned id = LLVMLookupIntrinsicID(name, gb_strlen(name));
	if (id != 0 && false) {
		LLVMTypeRef types[1] = { type };
		LLVMValueRef values[2] = { LLVMConstNull(elem), value };
		return lb_call_intrinsic(p, name, values + value_offset, value_count, types, gb_count_of(types));
	}

	// Manual reduce
#if 0
	LLVMValueRef sum = LLVMBuildExtractElement(p->builder, value, lb_const_int(p->module, t_u32, 0).value, "");
	for (unsigned i = 0; i < len; i++) {
		LLVMValueRef val = LLVMBuildExtractElement(p->builder, value, lb_const_int(p->module, t_u32, i).value, "");
		if (LLVMGetTypeKind(elem) == LLVMIntegerTypeKind) {
			sum = LLVMBuildAdd(p->builder, sum, val, "");
		} else {
			sum = LLVMBuildFAdd(p->builder, sum, val, "");
		}
	}
	return sum;
#else
	LLVMOpcode op_code = LLVMFAdd;
	if (LLVMGetTypeKind(elem) == LLVMIntegerTypeKind) {
		op_code = LLVMAdd;
	}

	unsigned len_pow_2 = prev_pow2(len);
	if (len_pow_2 == len) {
		return llvm_vector_shuffle_reduction(p, value, op_code);
	} else {
		GB_ASSERT(len_pow_2 < len);
		LLVMValueRef lower_mask = llvm_mask_iota(p->module, 0, len_pow_2);
		LLVMValueRef upper_mask = llvm_mask_iota(p->module, len_pow_2, len-len_pow_2);
		LLVMValueRef lower = llvm_basic_shuffle(p, value, lower_mask);
		LLVMValueRef upper = llvm_basic_shuffle(p, value, upper_mask);
		upper = llvm_vector_expand_to_power_of_two(p, upper);

		LLVMValueRef lower_reduced = llvm_vector_shuffle_reduction(p, lower, op_code);
		LLVMValueRef upper_reduced = llvm_vector_shuffle_reduction(p, upper, op_code);
		GB_ASSERT(LLVMTypeOf(lower_reduced) == LLVMTypeOf(upper_reduced));

		return LLVMBuildBinOp(p->builder, op_code, lower_reduced, upper_reduced, "");
	}
#endif
}

gb_internal LLVMValueRef llvm_vector_add(lbProcedure *p, LLVMValueRef a, LLVMValueRef b) {
	GB_ASSERT(LLVMTypeOf(a) == LLVMTypeOf(b));

	LLVMTypeRef elem = OdinLLVMGetVectorElementType(LLVMTypeOf(a));

	if (LLVMGetTypeKind(elem) == LLVMIntegerTypeKind) {
		return LLVMBuildAdd(p->builder, a, b, "");
	}
	return LLVMBuildFAdd(p->builder, a, b, "");
}

gb_internal LLVMValueRef llvm_vector_mul(lbProcedure *p, LLVMValueRef a, LLVMValueRef b) {
	GB_ASSERT(LLVMTypeOf(a) == LLVMTypeOf(b));

	LLVMTypeRef elem = OdinLLVMGetVectorElementType(LLVMTypeOf(a));

	if (LLVMGetTypeKind(elem) == LLVMIntegerTypeKind) {
		return LLVMBuildMul(p->builder, a, b, "");
	}
	return LLVMBuildFMul(p->builder, a, b, "");
}

gb_internal LLVMValueRef llvm_vector_mul_pairwise_reduce_add(lbProcedure *p, Slice<LLVMValueRef> const &a, Slice<LLVMValueRef> const &b) {
	GB_ASSERT(a.count == b.count);

	auto temps = slice_make<LLVMValueRef>(temporary_allocator(), a.count);
	for (unsigned i = 0; i < a.count; i++) {
		temps[i] = llvm_vector_mul(p, a[i], b[i]);
	}

	unsigned k = cast(unsigned)a.count;
	while (k > 1) {
		unsigned half = k/2;
		for (unsigned j = 0; j < half; j++) {
			temps[j] = llvm_vector_add(p, temps[2*j + 0], temps[2*j + 1]);
		}

		if ((k&1) != 0) {
			temps[half] = temps[k-1];
		}
		k = (k+1)/2;
	}

	return temps[0];
}


gb_internal LLVMValueRef llvm_vector_dot(lbProcedure *p, LLVMValueRef a, LLVMValueRef b) {
	return llvm_vector_reduce_add(p, llvm_vector_mul(p, a, b));
}

gb_internal LLVMValueRef llvm_vector_mul_add(lbProcedure *p, LLVMValueRef a, LLVMValueRef b, LLVMValueRef c) {

	LLVMTypeRef t = LLVMTypeOf(a);
	GB_ASSERT(t == LLVMTypeOf(b));
	GB_ASSERT(t == LLVMTypeOf(c));
	GB_ASSERT(LLVMGetTypeKind(t) == LLVMVectorTypeKind);

	LLVMTypeRef elem = OdinLLVMGetVectorElementType(t);

	bool is_possible = false;

	switch (LLVMGetTypeKind(elem)) {
	case LLVMHalfTypeKind:
		is_possible = true;
		break;
	case LLVMFloatTypeKind:
	case LLVMDoubleTypeKind:
		is_possible = true;
		break;
	}

	if (is_possible) {
		char const *name = "llvm.fmuladd";
		LLVMTypeRef types[1] = { t };
		LLVMValueRef values[3] = { a, b, c};
		LLVMValueRef call = lb_call_intrinsic(p, name, values, gb_count_of(values), types, gb_count_of(types));
		return call;
	} else {
		LLVMValueRef x = llvm_vector_mul(p, a, b);
		LLVMValueRef y = llvm_vector_add(p, x, c);
		return y;
	}
}


gb_internal LLVMValueRef llvm_get_inline_asm(LLVMTypeRef func_type, String const &str, String const &clobbers, bool has_side_effects=true, bool is_align_stack=false, LLVMInlineAsmDialect dialect=LLVMInlineAsmDialectATT) {
	return LLVMGetInlineAsm(func_type,
		cast(char *)str.text, cast(size_t)str.len,
		cast(char *)clobbers.text, cast(size_t)clobbers.len,
		has_side_effects, is_align_stack,
		dialect,
		/*CanThrow*/false
	);
}


gb_internal void lb_set_wasm_procedure_import_attributes(LLVMValueRef value, Entity *entity, String import_name) {
	if (!is_arch_wasm()) {
		return;
	}
	String module_name = str_lit("env");
	if (entity->Procedure.foreign_library != nullptr) {
		Entity *foreign_library = entity->Procedure.foreign_library;
		GB_ASSERT(foreign_library->kind == Entity_LibraryName);
		GB_ASSERT(foreign_library->LibraryName.paths.count == 1);

		module_name = foreign_library->LibraryName.paths[0];

		if (string_ends_with(module_name, str_lit(".o"))) {
			return;
		}

		if (string_starts_with(import_name, module_name)) {
			import_name = substring(import_name, module_name.len+WASM_MODULE_NAME_SEPARATOR.len, import_name.len);
		}

	}
	LLVMAddTargetDependentFunctionAttr(value, "wasm-import-module", alloc_cstring(permanent_allocator(), module_name));
	LLVMAddTargetDependentFunctionAttr(value, "wasm-import-name",   alloc_cstring(permanent_allocator(), import_name));
}


gb_internal void lb_set_wasm_export_attributes(LLVMValueRef value, String export_name) {
	if (!is_arch_wasm()) {
		return;
	}
	LLVMSetLinkage(value, LLVMDLLExportLinkage);
	LLVMSetDLLStorageClass(value, LLVMDLLExportStorageClass);
	LLVMSetVisibility(value, LLVMDefaultVisibility);
	LLVMAddTargetDependentFunctionAttr(value, "wasm-export-name",   alloc_cstring(permanent_allocator(), export_name));
}


gb_internal lbAddr lb_handle_objc_find_or_register_selector(lbProcedure *p, String const &name) {
	lbModule *m = p->module;
	lbAddr *found = string_map_get(&m->objc_selectors, name);
	if (found) {
		return *found;
	}

	lbModule *default_module = &p->module->gen->default_module;

	gbString global_name = gb_string_make(permanent_allocator(), "__$objc_SEL::");
	global_name = gb_string_append_length(global_name, name.text, name.len);

	LLVMTypeRef t = lb_type(m, t_objc_SEL);
	lbValue g = {};
	g.value = LLVMAddGlobal(m->mod, t, global_name);
	g.type = alloc_type_pointer(t_objc_SEL);

	if (default_module == m) {
		LLVMSetInitializer(g.value, LLVMConstNull(t));
		lb_add_member(m, make_string_c(global_name), g);
	} else {
		LLVMSetLinkage(g.value, LLVMExternalLinkage);
	}

	mpsc_enqueue(&m->gen->objc_selectors, lbObjCGlobal{m, global_name, name, t_objc_SEL});

	lbAddr addr = lb_addr(g);
	string_map_set(&m->objc_selectors, name, addr);
	return addr;
}

gb_internal lbAddr lb_handle_objc_find_or_register_class(lbProcedure *p, String const &name, Type *class_impl_type) {
	lbModule *m = p->module;
	lbAddr *found = string_map_get(&m->objc_classes, name);
	if (found) {
		return *found;
	}

	lbModule *default_module = &p->module->gen->default_module;

	gbString global_name = gb_string_make(permanent_allocator(), "__$objc_Class::");
	global_name = gb_string_append_length(global_name, name.text, name.len);

	LLVMTypeRef t = lb_type(m, t_objc_Class);
	lbValue g = {};
	g.value = LLVMAddGlobal(m->mod, t, global_name);
	g.type = alloc_type_pointer(t_objc_Class);

	if (default_module == m) {
		LLVMSetInitializer(g.value, LLVMConstNull(t));
		lb_add_member(m, make_string_c(global_name), g);
	} else {
		LLVMSetLinkage(g.value, LLVMExternalLinkage);
	}
	mpsc_enqueue(&m->gen->objc_classes, lbObjCGlobal{m, global_name, name, t_objc_Class, class_impl_type});

	lbAddr addr = lb_addr(g);
	string_map_set(&m->objc_classes, name, addr);
	return addr;
}

gb_internal lbAddr lb_handle_objc_find_or_register_ivar(lbModule *m, Type *self_type) {

	String name = self_type->Named.type_name->TypeName.objc_class_name;
	GB_ASSERT(name != "");

	lbAddr *found = string_map_get(&m->objc_ivars, name);
	if (found) {
		return *found;
	}

	lbModule *default_module = &m->gen->default_module;

	gbString global_name = gb_string_make(permanent_allocator(), "__$objc_ivar::");
	global_name = gb_string_append_length(global_name, name.text, name.len);

	// Create a global variable to store offset of the ivar in an instance of an object
	LLVMTypeRef t = lb_type(m, t_int);

	lbValue g = {};
	g.value = LLVMAddGlobal(m->mod, t, global_name);
	g.type  = t_int_ptr;

	if (default_module == m) {
		LLVMSetInitializer(g.value, LLVMConstInt(t, 0, true));
		lb_add_member(m, make_string_c(global_name), g);
	} else {
		LLVMSetLinkage(g.value, LLVMExternalLinkage);
	}

	mpsc_enqueue(&m->gen->objc_ivars, lbObjCGlobal{m, global_name, name, t_int, self_type});

	lbAddr addr = lb_addr(g);
	string_map_set(&m->objc_ivars, name, addr);
	return addr;
}

gb_internal lbValue lb_handle_objc_ivar_for_objc_object_pointer(lbProcedure *p, lbValue self) {
	GB_ASSERT(self.type->kind == Type_Pointer && self.type->Pointer.elem->kind == Type_Named);

	Type *self_type = self.type->Pointer.elem;

	lbValue self_uptr = lb_emit_conv(p, self, t_uintptr);

	lbValue ivar_offset      = lb_addr_load(p, lb_handle_objc_find_or_register_ivar(p->module, self_type));
	lbValue ivar_offset_uptr = lb_emit_conv(p, ivar_offset, t_uintptr);


	lbValue ivar_uptr = lb_emit_arith(p, Token_Add, self_uptr, ivar_offset_uptr, t_uintptr);

	Type *ivar_type = self_type->Named.type_name->TypeName.objc_ivar;
	return lb_emit_conv(p, ivar_uptr, alloc_type_pointer(ivar_type));
}

gb_internal lbValue lb_handle_objc_ivar_get(lbProcedure *p, Ast *expr) {
	ast_node(ce, CallExpr, expr);

	GB_ASSERT(ce->args[0]->tav.type->kind == Type_Pointer);
	lbValue self = lb_build_expr(p, ce->args[0]);

	return lb_handle_objc_ivar_for_objc_object_pointer(p, self);
}

// NOTE(bill): This is to allow parameters of a C procedure generated to pass its arguments on to an Odin one.
// Their LLVM parameters cannot be passed on as they are since the two conventions can lower the same value differently.
// Named (they get a value each from lb_begin_procedure_body) which lb_forwarded_param_value reads back for an ordinary call.
gb_internal Type *lb_alloc_forwarded_params(Type **types, isize count) {
	Type *params = alloc_type_tuple_from_field_types(types, count, false, true);
	for (Entity *e : params->Tuple.variables) {
		e->token = make_token_ident(str_lit("arg"));
	}
	return params;
}

gb_internal lbValue lb_forwarded_param_value(lbProcedure *p, isize index) {
	Entity *e = p->type->Proc.params->Tuple.variables[index];
	return lb_emit_load(p, lb_find_value_from_entity(p->module, e));
}

// Calls `callee` and returns its result, if any, from `p`, each through its own convention
gb_internal void lb_emit_forwarding_call(lbProcedure *p, lbValue callee, Array<lbValue> const &args) {
	lbValue result = lb_emit_call(p, callee, args);
	if (base_type(callee.type)->Proc.result_count > 0) {
		lb_build_return_stmt_internal(p, result, {});
	} else {
		LLVMBuildRetVoid(p->builder);
	}
}

gb_internal void lb_create_objc_block_helper_procs(
	lbModule *m, LLVMTypeRef block_lit_type, isize capture_field_offset, isize block_id,
	Slice<lbValue> capture_values, Slice<isize> objc_object_indices,
	lbProcedure *&out_copy_helper, lbProcedure *&out_dispose_helper
) {
	gbString copy_helper_name    = gb_string_append_fmt(gb_string_make(temporary_allocator(), ""), "__$%s::objc_block_copy_helper_%lld", m->module_name, block_id);
	gbString dispose_helper_name = gb_string_append_fmt(gb_string_make(temporary_allocator(), ""), "__$%s::objc_block_dispose_helper_%lld", m->module_name, block_id);

	// copy:    Block_Literal *dst, Block_Literal *src, i32 field_apropos
	// dispose: Block_Literal *src, i32 field_apropos
	Type *types[3] = { t_rawptr, t_rawptr, t_i32 };

	Type *copy_tuple    = alloc_type_tuple_from_field_types(types,     3, false, true);
	Type *dispose_tuple = alloc_type_tuple_from_field_types(&types[1], 2, false, true);

	Type *copy_proc_type    = alloc_type_proc(nullptr, copy_tuple,    3, nullptr, 0, false, ProcCC_CDecl);
	Type *dispose_proc_type = alloc_type_proc(nullptr, dispose_tuple, 2, nullptr, 0, false, ProcCC_CDecl);

	lbProcedure *copy_proc    = lb_create_dummy_procedure(m, make_string((u8*)copy_helper_name, gb_string_length(copy_helper_name)), copy_proc_type);
	lbProcedure *dispose_proc = lb_create_dummy_procedure(m, make_string((u8*)dispose_helper_name, gb_string_length(dispose_helper_name)), dispose_proc_type);
	LLVMSetLinkage(copy_proc->value, LLVMPrivateLinkage);
	LLVMSetLinkage(dispose_proc->value, LLVMPrivateLinkage);


	const int BLOCK_FIELD_IS_OBJECT = 3;  // id, NSObject, __attribute__((NSObject)), block, ...
	const int BLOCK_FIELD_IS_BLOCK  = 7;  // a block variable

	Type *block_base_type = find_core_type(m->info->checker, str_lit("Objc_Block"));

	auto is_object_objc_block = [](Type *type, Type *block_base_type) -> bool {

		Type *base = base_type(type_deref(type));
		GB_ASSERT(base->kind == Type_Struct);

		while (is_type_polymorphic_record_specialized(base)) {
			if (base->Struct.polymorphic_parent) {
				base = base->Struct.polymorphic_parent;

				if (base == block_base_type) {
					return true;
				}
				base = base_type(base);
				GB_ASSERT(base->kind == Type_Struct);
			}
		}

		return false;
	};

	lb_begin_procedure_body(copy_proc);
	lb_begin_procedure_body(dispose_proc);
	{
		for (isize object_index : objc_object_indices) {
			const auto field_offset = unsigned(capture_field_offset+object_index);

			Type		*field_type    = capture_values[object_index].type;
			LLVMTypeRef field_raw_type = lb_type(m, field_type);

			GB_ASSERT(is_type_objc_object(field_type));
			bool is_block_obj = is_object_objc_block(field_type, block_base_type);

			auto copy_args    = array_make<lbValue>(temporary_allocator(), 3, 3);
			auto dispose_args = array_make<lbValue>(temporary_allocator(), 2, 2);

			// Copy helper
			{
				LLVMValueRef dst_field = LLVMBuildStructGEP2(copy_proc->builder, block_lit_type, copy_proc->raw_input_parameters[0], field_offset, "");
				LLVMValueRef src_field = LLVMBuildStructGEP2(copy_proc->builder, block_lit_type, copy_proc->raw_input_parameters[1], field_offset, "");

				lbValue dst_value = {}, src_value = {};
				dst_value.type  = alloc_type_pointer(field_type);
				dst_value.value = dst_field;

				src_value.type  = field_type;
				src_value.value = LLVMBuildLoad2(copy_proc->builder, field_raw_type, src_field, "");

				copy_args[0] = dst_value;
				copy_args[1] = src_value;
				copy_args[2] = lb_const_int(m, t_i32, u64(is_block_obj ? BLOCK_FIELD_IS_BLOCK : BLOCK_FIELD_IS_OBJECT));

				lb_emit_runtime_call(copy_proc, "_Block_object_assign", copy_args);
			}

			// Dispose helper
			{
				LLVMValueRef src_field = LLVMBuildStructGEP2(dispose_proc->builder, block_lit_type, dispose_proc->raw_input_parameters[0], field_offset, "");
				lbValue src_value = {};
				src_value.type  = field_type;
				src_value.value = LLVMBuildLoad2(dispose_proc->builder, field_raw_type, src_field, "");

				dispose_args[0] = src_value;
				dispose_args[1] = lb_const_int(m, t_i32, u64(is_block_obj ? BLOCK_FIELD_IS_BLOCK : BLOCK_FIELD_IS_OBJECT));

				lb_emit_runtime_call(dispose_proc, "_Block_object_dispose", dispose_args);
			}
		}
	}
	lb_end_procedure_body(copy_proc);
	lb_end_procedure_body(dispose_proc);


	out_copy_helper    = copy_proc;
	out_dispose_helper = dispose_proc;
}

gb_internal lbValue lb_handle_objc_block(lbProcedure *p, Ast *expr) {
	/// #See: https://clang.llvm.org/docs/Block-ABI-Apple.html
	///       https://www.newosxbook.com/src.php?tree=xnu&file=/libkern/libkern/Block_private.h
	///       https://github.com/llvm/llvm-project/blob/21f1f9558df3830ffa637def364e3c0cb0dbb3c0/compiler-rt/lib/BlocksRuntime/Block_private.h
	///       https://github.com/apple-oss-distributions/libclosure/blob/3668b0837f47be3cc1c404fb5e360f4ff178ca13/runtime.cpp
	ast_node(ce, CallExpr, expr);
	GB_ASSERT(ce->args.count > 0);

	lbModule *m = p->module;

	const isize block_id = m->objc_next_block_id++;
	const isize capture_arg_count = ce->args.count - 1;

	Type *block_result_type = type_of_expr(expr);
	GB_ASSERT(block_result_type != nullptr && block_result_type->kind == Type_Pointer);

	LLVMTypeRef lb_type_rawptr = lb_type(m, t_rawptr);
	LLVMTypeRef lb_type_i32    = lb_type(m, t_i32);
	LLVMTypeRef lb_type_int    = lb_type(m, t_int);

	// Build user proc
	// Type *   user_proc_type    = type_of_expr(ce->args[capture_arg_count]);
	lbValue  user_proc_value   = lb_build_expr(p, ce->args[capture_arg_count]);
	auto&    user_proc         = user_proc_value.type->Proc;
	GB_ASSERT(user_proc_value.type->kind == Type_Proc);

	const bool  is_global             = capture_arg_count == 0 && user_proc.calling_convention != ProcCC_Odin;
	const isize block_forward_args    = user_proc.param_count - capture_arg_count;
	const isize capture_fields_offset = user_proc.calling_convention != ProcCC_Odin ? 5 : 6;

	Ast *proc_lit = unparen_expr(ce->args[capture_arg_count]);
	if (proc_lit->kind == Ast_Ident) {
		proc_lit = proc_lit->Ident.entity.load()->decl_info->proc_lit;
	}
	GB_ASSERT(proc_lit->kind == Ast_ProcLit);

	lbProcedure *copy_helper = {}, *dispose_helper = {};

	// Build captured arguments & collect the ones that are Objective-C objects
	auto captured_values = array_make<lbValue>(temporary_allocator(), capture_arg_count, capture_arg_count);
	auto objc_captures   = array_make<isize>(temporary_allocator());

	for (isize i = 0; i < capture_arg_count; i++) {
		captured_values[i] = lb_build_expr(p, ce->args[i]);

		if (is_type_pointer(captured_values[i].type) && is_type_objc_object(captured_values[i].type)) {
			array_add(&objc_captures, i);
		}
	}

	const bool has_objc_fields = objc_captures.count > 0;


	// Create proc with the block signature
	// (takes a block literal pointer as the first parameter, followed by any expected ones from the user's proc)
	gbString block_invoker_name = gb_string_append_fmt(gb_string_make(permanent_allocator(), ""), "__$%s::objc_block_invoker_%lld", m->module_name, block_id);

	// Add + 1 because the first parameter received is the block literal pointer itself
	auto invoker_args = array_make<Type *>(temporary_allocator(), block_forward_args + 1, block_forward_args + 1);
	invoker_args[0] = t_rawptr;

	GB_ASSERT(block_forward_args <= user_proc.param_count);
	if (user_proc.param_count > 0) {
		Slice<Entity *> user_proc_param_types = user_proc.params->Tuple.variables;
		for (isize i = 0; i < block_forward_args; i++) {
			invoker_args[i+1] = user_proc_param_types[i]->type;
		}
	}

	GB_ASSERT(user_proc.result_count <= 1);

	Type *invoker_args_tuple    = lb_alloc_forwarded_params(invoker_args.data, invoker_args.count);
	Type *invoker_results_tuple = nullptr;
	if (user_proc.result_count > 0) {
		invoker_results_tuple = alloc_type_tuple_from_field_types(&user_proc.results->Tuple.variables[0]->type, 1, false, true);
	}

	Type *invoker_proc_type = alloc_type_proc(nullptr, invoker_args_tuple, invoker_args_tuple->Tuple.variables.count,
												invoker_results_tuple, user_proc.result_count, false, ProcCC_CDecl);

	lbProcedure *invoker_proc = lb_create_dummy_procedure(m, make_string((u8*)block_invoker_name,
									gb_string_length(block_invoker_name)), invoker_proc_type);

	LLVMSetLinkage(invoker_proc->value, LLVMPrivateLinkage);
	lb_add_function_type_attributes(invoker_proc->value, lb_get_function_type(m, invoker_proc_type), ProcCC_CDecl);

	// Create the block descriptor and block literal
	gbString block_lit_type_name = gb_string_make(temporary_allocator(), "");
	block_lit_type_name = gb_string_append_fmt(block_lit_type_name, "__$%s::ObjC_Block_Literal_%lld", m->module_name, block_id);

	gbString block_desc_type_name = gb_string_make(temporary_allocator(), "");
	block_desc_type_name = gb_string_append_fmt(block_desc_type_name, "__$%s::ObjC_Block_Descriptor_%lld", m->module_name,block_id);

	LLVMTypeRef  block_lit_type = {};
	LLVMTypeRef  block_desc_type = {};
	LLVMValueRef block_desc_initializer = {};

	{
		block_desc_type = LLVMStructCreateNamed(m->ctx, block_desc_type_name);

		LLVMTypeRef fields_types[4] = {
			lb_type_int,    // Reserved
			lb_type_int,    // Block size
			lb_type_rawptr, // Copy helper func pointer
			lb_type_rawptr, // Dispose helper func pointer
		};

		LLVMStructSetBody(block_desc_type, fields_types, has_objc_fields ? 4 : 2, false);
	}

	{
		block_lit_type = LLVMStructCreateNamed(m->ctx, block_lit_type_name);

		auto fields = array_make<LLVMTypeRef>(temporary_allocator());

		array_add(&fields, lb_type_rawptr);  // isa
		array_add(&fields, lb_type_i32);     // flags
		array_add(&fields, lb_type_i32);     // reserved
		array_add(&fields, lb_type_rawptr);  // invoke
		array_add(&fields, block_desc_type); // descriptor

		if (user_proc.calling_convention == ProcCC_Odin) {
			array_add(&fields, lb_type(m, t_context)); // context
		}

		// From here on, fields for the captured vars are added
		for (lbValue cap_arg : captured_values) {
			array_add(&fields, lb_type(m, cap_arg.type));
		}

		LLVMStructSetBody(block_lit_type, fields.data, (unsigned)fields.count, false);
	}

	// Generate copy and dispose helper functions for captured params that are Objective-C objects (or a Block)
	if (has_objc_fields) {
		lb_create_objc_block_helper_procs(m, block_lit_type, capture_fields_offset, block_id,
			slice(captured_values, 0, captured_values.count),
			slice(objc_captures, 0, objc_captures.count),
			copy_helper, dispose_helper);
	}

	{
		LLVMValueRef fields_values[4] = {
			lb_const_int(m, t_int, 0).value,                               // Reserved
			lb_const_int(m, t_int, u64(lb_sizeof(block_lit_type))).value,  // Block size
			has_objc_fields ? copy_helper->value : nullptr,                // Copy helper
			has_objc_fields ? dispose_helper->value : nullptr,             // Dispose helper
		};

		block_desc_initializer = LLVMConstNamedStruct(block_desc_type, fields_values, has_objc_fields ? 4 : 2);
	}

	// Create global block descriptor
	gbString desc_global_name = gb_string_make(temporary_allocator(), "");
	desc_global_name = gb_string_append_fmt(desc_global_name, "__$%s::objc_block_desc_%lld", m->module_name, block_id);

	LLVMValueRef p_descriptor = LLVMAddGlobal(m->mod, block_desc_type, desc_global_name);
	LLVMSetInitializer(p_descriptor, block_desc_initializer);


	/// Invoker body
	lb_begin_procedure_body(invoker_proc);
	{
		GB_ASSERT(user_proc.result_count <= 1);

		LLVMValueRef block_literal = lb_forwarded_param_value(invoker_proc, 0).value;

		auto call_args = array_make<lbValue>(temporary_allocator(), 0, user_proc.param_count);

		// Forward the block's arguments
		for (isize i = 0; i < block_forward_args; i++) {
			array_add(&call_args, lb_forwarded_param_value(invoker_proc, i+1));
		}

		// Copy capture parameters from the block literal
		for (isize i = 0; i < capture_arg_count; i++) {
			lbValue cap_ptr = {};
			cap_ptr.value = LLVMBuildStructGEP2(invoker_proc->builder, block_lit_type, block_literal, unsigned(capture_fields_offset + i), "");
			cap_ptr.type  = alloc_type_pointer(captured_values[i].type);
			array_add(&call_args, lb_emit_load(invoker_proc, cap_ptr));
		}

		if (user_proc.calling_convention == ProcCC_Odin) {
			lbValue p_context = {};
			p_context.value = LLVMBuildStructGEP2(invoker_proc->builder, block_lit_type, block_literal, 5, "context");
			p_context.type  = t_context_ptr;
			lb_push_context_onto_stack(invoker_proc, lb_addr(p_context));
		}

		lb_emit_forwarding_call(invoker_proc, user_proc_value, call_args);
	}
	lb_end_procedure_body(invoker_proc);


	/// Create local block literal
	const int BLOCK_HAS_COPY_DISPOSE = (1 << 25);
	const int BLOCK_IS_GLOBAL        = (1 << 28);

	int  raw_flags = is_global ? BLOCK_IS_GLOBAL : 0;
	if (has_objc_fields) {
		raw_flags |= BLOCK_HAS_COPY_DISPOSE;
	}

	gbString block_var_name = gb_string_make(temporary_allocator(), "__$objc_block_literal_");
	block_var_name = gb_string_append_fmt(block_var_name, "%lld", block_id);

	lbValue block_result = {};
	block_result.type = block_result_type;

	lbValue isa_val      = lb_find_runtime_value(m, is_global ? str_lit("_NSConcreteGlobalBlock") : str_lit("_NSConcreteStackBlock"));
	lbValue flags_val    = lb_const_int(m, t_i32, (u64)raw_flags);
	lbValue reserved_val = lb_const_int(m, t_i32, 0);

	if (is_global) {
		LLVMValueRef p_block_lit = LLVMAddGlobal(m->mod, block_lit_type, block_var_name);
		block_result.value = p_block_lit;

		LLVMValueRef fields_values[5] = {
			isa_val.value,       // isa
			flags_val.value,     // flags
			reserved_val.value,  // reserved
			invoker_proc->value, // invoke
			p_descriptor         // descriptor
		};

		LLVMValueRef g_block_lit_initializer = LLVMConstNamedStruct(block_lit_type, fields_values, gb_count_of(fields_values));
		LLVMSetInitializer(p_block_lit, g_block_lit_initializer);

	} else {
		LLVMValueRef p_block_lit = llvm_alloca(p, block_lit_type, lb_alignof(block_lit_type), block_var_name);
		block_result.value = p_block_lit;

		// Initialize it
		LLVMValueRef f_isa        = LLVMBuildStructGEP2(p->builder, block_lit_type, p_block_lit, 0, "isa");
		LLVMValueRef f_flags      = LLVMBuildStructGEP2(p->builder, block_lit_type, p_block_lit, 1, "flags");
		LLVMValueRef f_reserved   = LLVMBuildStructGEP2(p->builder, block_lit_type, p_block_lit, 2, "reserved");
		LLVMValueRef f_invoke     = LLVMBuildStructGEP2(p->builder, block_lit_type, p_block_lit, 3, "invoke");
		LLVMValueRef f_descriptor = LLVMBuildStructGEP2(p->builder, block_lit_type, p_block_lit, 4, "descriptor");

		LLVMBuildStore(p->builder, isa_val.value,       f_isa);
		LLVMBuildStore(p->builder, flags_val.value,     f_flags);
		LLVMBuildStore(p->builder, reserved_val.value,  f_reserved);
		LLVMBuildStore(p->builder, invoker_proc->value, f_invoke);
		LLVMBuildStore(p->builder, p_descriptor,        f_descriptor);

		// Store current context, if there is one
		if (user_proc.calling_convention == ProcCC_Odin) {
			LLVMValueRef f_context = LLVMBuildStructGEP2(p->builder, block_lit_type, p_block_lit, 5, "context");
			lbAddr p_current_context = lb_find_or_generate_context_ptr(p);

			LLVMValueRef context_size = LLVMConstInt(LLVMInt64TypeInContext(m->ctx), (u64)lb_sizeof(lb_type(m, t_context)), false);
			LLVMBuildMemCpy(p->builder, f_context, lb_try_get_alignment(f_context, 1),
							p_current_context.addr.value, lb_try_get_alignment(p_current_context.addr.value, 1), context_size);
		}

		// Store captured args into the block
		for (isize i = 0; i < captured_values.count; i++) {
			lbValue capture_arg = captured_values[i];

			unsigned field_index = unsigned(capture_fields_offset + i);
			LLVMValueRef f_capture = LLVMBuildStructGEP2(p->builder, block_lit_type, p_block_lit, field_index, "capture_arg");

			lbValue f_capture_val = {};
			f_capture_val.type  = alloc_type_pointer(capture_arg.type);
			f_capture_val.value = f_capture;

			lb_emit_store(p, f_capture_val, capture_arg);
		}
	}

	return block_result;
}

gb_internal lbValue lb_handle_objc_block_invoke(lbProcedure *p, Ast *expr) {
	return {};
}

gb_internal lbValue lb_handle_objc_super(lbProcedure *p, Ast *expr) {
	ast_node(ce, CallExpr, expr);
	GB_ASSERT(ce->args.count == 1);

	// NOTE(harold): This doesn't actually do anything by itself,
	// it has an effect when used on the left side of a selector call expression.
	return lb_build_expr(p, ce->args[0]);
}

gb_internal lbValue lb_handle_objc_find_selector(lbProcedure *p, Ast *expr) {
	ast_node(ce, CallExpr, expr);

	TypeAndValue tav = type_and_value_of_expr(ce->args[0]);
	GB_ASSERT(tav.value.kind == ExactValue_String);
	String name = tav.value.value_string;
	return lb_addr_load(p, lb_handle_objc_find_or_register_selector(p, name));
}

gb_internal lbValue lb_handle_objc_register_selector(lbProcedure *p, Ast *expr) {
	ast_node(ce, CallExpr, expr);
	lbModule *m = p->module;

	TypeAndValue tav = type_and_value_of_expr(ce->args[0]);
	GB_ASSERT(tav.value.kind == ExactValue_String);
	String name = tav.value.value_string;
	lbAddr dst = lb_handle_objc_find_or_register_selector(p, name);

	auto args = array_make<lbValue>(permanent_allocator(), 1);
	args[0] = lb_const_value(m, t_cstring, exact_value_string(name));
	lbValue ptr = lb_emit_runtime_call(p, "sel_registerName", args);
	lb_addr_store(p, dst, ptr);

	return lb_addr_load(p, dst);
}


gb_internal lbValue lb_handle_objc_find_class(lbProcedure *p, Ast *expr) {
	ast_node(ce, CallExpr, expr);

	TypeAndValue tav = type_and_value_of_expr(ce->args[0]);
	GB_ASSERT(tav.value.kind == ExactValue_String);
	String name = tav.value.value_string;
	return lb_addr_load(p, lb_handle_objc_find_or_register_class(p, name, nullptr));
}

gb_internal lbValue lb_handle_objc_register_class(lbProcedure *p, Ast *expr) {
	ast_node(ce, CallExpr, expr);
	lbModule *m = p->module;

	TypeAndValue tav = type_and_value_of_expr(ce->args[0]);
	GB_ASSERT(tav.value.kind == ExactValue_String);
	String name = tav.value.value_string;
	lbAddr dst = lb_handle_objc_find_or_register_class(p, name, nullptr);

	auto args = array_make<lbValue>(permanent_allocator(), 3);
	args[0] = lb_const_nil(m, t_objc_Class);
	args[1] = lb_const_value(m, t_cstring, exact_value_string(name));
	args[2] = lb_const_int(m, t_uint, 0);
	lbValue ptr = lb_emit_runtime_call(p, "objc_allocateClassPair", args);
	lb_addr_store(p, dst, ptr);

	return lb_addr_load(p, dst);
}


gb_internal lbValue lb_handle_objc_id(lbProcedure *p, Ast *expr) {
	TypeAndValue const &tav = type_and_value_of_expr(expr);
	if (tav.mode == Addressing_Type) {
		Type *type = tav.type;
		GB_ASSERT_MSG(type->kind == Type_Named, "%s", type_to_string(type));
		Entity *e = type->Named.type_name;
		GB_ASSERT(e->kind == Entity_TypeName);
		String name = e->TypeName.objc_class_name;

		Type *class_impl_type = e->TypeName.objc_is_implementation ? type : nullptr;

		return lb_addr_load(p, lb_handle_objc_find_or_register_class(p, name, class_impl_type));
	}

	return lb_build_expr(p, expr);
}

gb_internal lbValue lb_handle_objc_send(lbProcedure *p, Ast *expr) {
	ast_node(ce, CallExpr, expr);

	lbModule *m = p->module;
	CheckerInfo *info = m->info;
	ObjcMsgData data = map_must_get(&info->objc_msgSend_types, expr);
	GB_ASSERT(data.proc_type != nullptr);

	GB_ASSERT(ce->args.count >= 3);
	auto args = array_make<lbValue>(permanent_allocator(), 0, ce->args.count-1);

	lbValue id = lb_handle_objc_id(p, ce->args[1]);
	Ast *sel_expr = ce->args[2];
	GB_ASSERT(sel_expr->tav.value().kind == ExactValue_String);
	lbValue sel = lb_addr_load(p, lb_handle_objc_find_or_register_selector(p, sel_expr->tav.value().value_string));

	array_add(&args, id);
	array_add(&args, sel);
	for (isize i = 3; i < ce->args.count; i++) {
		lbValue arg = lb_build_expr(p, ce->args[i]);
		array_add(&args, arg);
	}


	lbValue the_proc = {};
	switch (data.kind) {
	default:
		GB_PANIC("unhandled ObjcMsgKind %u", data.kind);
		break;
	case ObjcMsg_normal: the_proc = lb_lookup_runtime_procedure(m, str_lit("objc_msgSend"));        break;
	case ObjcMsg_fpret:  the_proc = lb_lookup_runtime_procedure(m, str_lit("objc_msgSend_fpret"));  break;
	case ObjcMsg_fp2ret: the_proc = lb_lookup_runtime_procedure(m, str_lit("objc_msgSend_fp2ret")); break;
	case ObjcMsg_stret:  the_proc = lb_lookup_runtime_procedure(m, str_lit("objc_msgSend_stret"));  break;
	}

	the_proc = lb_emit_conv(p, the_proc, data.proc_type);

	return lb_emit_call(p, the_proc, args);
}

gb_internal lbValue lb_handle_objc_auto_send(lbProcedure *p, Ast *expr, Slice<lbValue> const arg_values) {
	ast_node(ce, CallExpr, expr);

	lbModule *m = p->module;
	CheckerInfo *info = m->info;
	ObjcMsgData data = map_must_get(&info->objc_msgSend_types, expr);

	Type *proc_type = data.proc_type;
	GB_ASSERT(proc_type != nullptr);

	Entity *objc_method_ent = entity_of_node(ce->proc);
	GB_ASSERT(objc_method_ent != nullptr);
	GB_ASSERT(objc_method_ent->kind == Entity_Procedure);
	GB_ASSERT(objc_method_ent->Procedure.objc_selector_name.len > 0);

	auto &proc = proc_type->Proc;
	GB_ASSERT(proc.param_count >= 2);

	Type *objc_super_orig_type = nullptr;
	if (ce->args.count > 0) {
		Ast *arg = unparen_expr(ce->args[0]);
		if (arg->kind == Ast_CallExpr) {
			objc_super_orig_type = arg->CallExpr.objc_super_target;
		}
	}

	isize arg_offset = 1;
	lbValue id = {};
	if (!objc_method_ent->Procedure.is_objc_class_method) {
		GB_ASSERT(ce->args.count > 0);
		id = arg_values[0];

		if (objc_super_orig_type) {
			GB_ASSERT(objc_super_orig_type->kind == Type_Named);

			auto& tn = objc_super_orig_type->Named.type_name->TypeName;
			lbAddr p_supercls = lb_handle_objc_find_or_register_class(p, tn.objc_class_name, tn.objc_is_implementation ? objc_super_orig_type : nullptr);

			lbValue supercls     = lb_addr_load(p, p_supercls);
			lbAddr  p_objc_super = lb_add_local_generated(p, t_objc_super, false);

			lbValue f_id         = lb_emit_struct_ep(p, p_objc_super.addr, 0);
			lbValue f_superclass = lb_emit_struct_ep(p, p_objc_super.addr, 1);

			id = lb_emit_conv(p, id, t_objc_id);
			lb_emit_store(p, f_id, id);
			lb_emit_store(p, f_superclass, supercls);

			id = p_objc_super.addr;
		}
	} else {
		Entity *objc_class = objc_method_ent->Procedure.objc_class;
		Ast *proc_expr = unparen_expr(ce->proc);
		// NOTE(bill): `pkg.Foo_alloc()` is also a selector expression, but its lhs is a package rather than a type
		if (proc_expr->kind == Ast_SelectorExpr && proc_expr->SelectorExpr.expr->tav.mode == Addressing_Type) {
			// NOTE (harold): If called via a selector expression (ex: Foo.alloc()), then we should use
			//                the lhs-side to determine the class. This allows for class methods to be called
			//                with the correct class as the target, even when the method is defined in a superclass.
			ast_node(se, SelectorExpr, proc_expr);
			GB_ASSERT(se->expr->tav.type->kind == Type_Named);

			objc_class = entity_from_expr(se->expr);
			GB_ASSERT(objc_class);
			GB_ASSERT(objc_class->kind == Entity_TypeName);

			if (objc_class->TypeName.is_type_alias) {
				objc_class = objc_class->type->Named.type_name;
			}

			GB_ASSERT(objc_class->TypeName.objc_class_name != "");
		}

		Type *class_impl_type = objc_class->TypeName.objc_is_implementation ? objc_class->type : nullptr;

		id = lb_addr_load(p, lb_handle_objc_find_or_register_class(p, objc_class->TypeName.objc_class_name, class_impl_type));
		arg_offset = 0;
	}

	lbValue sel = lb_addr_load(p, lb_handle_objc_find_or_register_selector(p, objc_method_ent->Procedure.objc_selector_name));

	auto args = array_make<lbValue>(permanent_allocator(), 0, arg_values.count + 2 - arg_offset);

	array_add(&args, id);
	array_add(&args, sel);

	for (isize i = arg_offset; i < ce->args.count; i++) {
		array_add(&args, arg_values[i]);
	}

	lbValue the_proc = {};

	if (!objc_super_orig_type) {
		switch (data.kind) {
			default:
				GB_PANIC("unhandled ObjcMsgKind %u", data.kind);
				break;
			case ObjcMsg_normal: the_proc = lb_lookup_runtime_procedure(m, str_lit("objc_msgSend"));        break;
			case ObjcMsg_fpret:  the_proc = lb_lookup_runtime_procedure(m, str_lit("objc_msgSend_fpret"));  break;
			case ObjcMsg_fp2ret: the_proc = lb_lookup_runtime_procedure(m, str_lit("objc_msgSend_fp2ret")); break;
			case ObjcMsg_stret:  the_proc = lb_lookup_runtime_procedure(m, str_lit("objc_msgSend_stret"));  break;
		}
	} else {
		switch (data.kind) {
			default:
				GB_PANIC("unhandled ObjcMsgKind %u", data.kind);
				break;
			case ObjcMsg_normal:
			case ObjcMsg_fpret:
			case ObjcMsg_fp2ret:
				the_proc = lb_lookup_runtime_procedure(m, str_lit("objc_msgSendSuper2"));
				break;
			case ObjcMsg_stret:
				the_proc = lb_lookup_runtime_procedure(m, str_lit("objc_msgSendSuper2_stret"));
				break;
		}
	}

	the_proc = lb_emit_conv(p, the_proc, data.proc_type);

	return lb_emit_call(p, the_proc, args);
}


gb_internal LLVMAtomicOrdering llvm_atomic_ordering_from_odin(ExactValue const &value) {
	GB_ASSERT(value.kind == ExactValue_Integer);
	i64 v = exact_value_to_i64(value);
	switch (v) {
	case OdinAtomicMemoryOrder_relaxed: return LLVMAtomicOrderingMonotonic;
	case OdinAtomicMemoryOrder_consume: return LLVMAtomicOrderingAcquire;
	case OdinAtomicMemoryOrder_acquire: return LLVMAtomicOrderingAcquire;
	case OdinAtomicMemoryOrder_release: return LLVMAtomicOrderingRelease;
	case OdinAtomicMemoryOrder_acq_rel: return LLVMAtomicOrderingAcquireRelease;
	case OdinAtomicMemoryOrder_seq_cst: return LLVMAtomicOrderingSequentiallyConsistent;
	}
	GB_PANIC("Unknown atomic ordering");
	return LLVMAtomicOrderingSequentiallyConsistent;
}


gb_internal LLVMAtomicOrdering llvm_atomic_ordering_from_odin(Ast *expr) {
	ExactValue value = type_and_value_of_expr(expr).value;
	return llvm_atomic_ordering_from_odin(value);
}



struct lbDiagParaPolyEntry {
	Entity *entity;
	String  canonical_name;
	isize   count;
	isize   total_code_size;
};

gb_internal isize lb_total_code_size(lbProcedure *p) {
	isize instruction_count = 0;

	LLVMBasicBlockRef first = LLVMGetFirstBasicBlock(p->value);

	for (LLVMBasicBlockRef block = first; block != nullptr; block = LLVMGetNextBasicBlock(block)) {
		for (LLVMValueRef instr = LLVMGetFirstInstruction(block); instr != nullptr; instr = LLVMGetNextInstruction(instr)) {
			instruction_count += 1;
		}
	}
	return instruction_count;

}

gb_internal void lb_do_para_poly_diagnostics(lbGenerator *gen) {
	PtrMap<Entity * /* Parent */, lbDiagParaPolyEntry> procs = {};
	map_init(&procs);
	defer (map_destroy(&procs));

	for (auto &entry : gen->modules) {
		lbModule *m = entry.value;
		for (lbProcedure *p : m->generated_procedures) {
			Entity *e = p->entity;
			if (e == nullptr) {
				continue;
			}
			if (p->builder == nullptr) {
				continue;
			}

			DeclInfo *d = e->decl_info;
			Entity *para_poly_parent = d->proc->para_poly_original;
			if (para_poly_parent == nullptr) {
				continue;
			}

			lbDiagParaPolyEntry *entry = map_get(&procs, para_poly_parent);
			if (entry == nullptr) {
				lbDiagParaPolyEntry entry = {};
				entry.entity = para_poly_parent;
				entry.count = 0;


				gbString w = string_canonical_entity_name(permanent_allocator(), entry.entity);
				String name = make_string_c(w);

				for (isize i = 0; i < name.len; i++) {
					String s = substring(name, i, name.len);
					if (string_starts_with(s, str_lit(":proc"))) {
						name = substring(name, 0, i);
						break;
					}
				}

				entry.canonical_name = name;

				map_set(&procs, para_poly_parent, entry);
			}
			entry = map_get(&procs, para_poly_parent);
			GB_ASSERT(entry != nullptr);
			entry->count += 1;
			entry->total_code_size += lb_total_code_size(p);
		}
	}


	auto entries = array_make<lbDiagParaPolyEntry>(heap_allocator(), 0, procs.count);
	defer (array_free(&entries));

	for (auto &entry : procs) {
		array_add(&entries, entry.value);
	}

	array_sort(entries, [](void const *a, void const *b) -> int {
		lbDiagParaPolyEntry *x = cast(lbDiagParaPolyEntry *)a;
		lbDiagParaPolyEntry *y = cast(lbDiagParaPolyEntry *)b;
		if (x->total_code_size > y->total_code_size) {
			return -1;
		}
		if (x->total_code_size < y->total_code_size) {
			return +1;
		}
		return string_compare(x->canonical_name, y->canonical_name);
	});


	gb_printf("Parametric Polymorphic Procedure Diagnostics\n");
	gb_printf("------------------------------------------------------------------------------------------\n");

	gb_printf("Sorted by Total Instruction Count Descending (Top 100)\n\n");
	gb_printf("Total Instruction Count | Instantiation Count | Average Instruction Count | Procedure Name\n");

	isize max_count = 100;
	for (auto &entry : entries) {
		isize   code_size = entry.total_code_size;
		isize   count     = entry.count;
		String  name      = entry.canonical_name;

		f64 average = cast(f64)code_size / cast(f64)gb_max(count, 1);

		gb_printf("%23td | %19td | %25.2f | %.*s\n", code_size, count, average, LIT(name));
		if (max_count-- <= 0) {
			break;
		}
	}

	gb_printf("------------------------------------------------------------------------------------------\n");

	array_sort(entries, [](void const *a, void const *b) -> int {
		lbDiagParaPolyEntry *x = cast(lbDiagParaPolyEntry *)a;
		lbDiagParaPolyEntry *y = cast(lbDiagParaPolyEntry *)b;
		if (x->count > y->count) {
			return -1;
		}
		if (x->count < y->count) {
			return +1;
		}

		return string_compare(x->canonical_name, y->canonical_name);
	});

	gb_printf("Sorted by Total Instantiation Count Descending (Top 100)\n\n");
	gb_printf("Instantiation Count | Total Instruction Count | Average Instruction Count | Procedure Name\n");

	max_count = 100;
	for (auto &entry : entries) {
		isize   code_size = entry.total_code_size;
		isize   count     = entry.count;
		String  name      = entry.canonical_name;


		f64 average = cast(f64)code_size / cast(f64)gb_max(count, 1);

		gb_printf("%19td | %23td | %25.2f | %.*s\n", count, code_size, average, LIT(name));
		if (max_count-- <= 0) {
			break;
		}
	}

	gb_printf("------------------------------------------------------------------------------------------\n");


	array_sort(entries, [](void const *a, void const *b) -> int {
		lbDiagParaPolyEntry *x = cast(lbDiagParaPolyEntry *)a;
		lbDiagParaPolyEntry *y = cast(lbDiagParaPolyEntry *)b;
		if (x->count < y->count) {
			return -1;
		}
		if (x->count > y->count) {
			return +1;
		}

		if (x->total_code_size > y->total_code_size) {
			return -1;
		}
		if (x->total_code_size < y->total_code_size) {
			return +1;
		}

		return string_compare(x->canonical_name, y->canonical_name);
	});

	gb_printf("Single Instanced Parametric Polymorphic Procedures\n\n");
	gb_printf("Instruction Count | Procedure Name\n");
	for (auto &entry : entries) {
		isize   code_size = entry.total_code_size;
		isize   count     = entry.count;
		String  name      = entry.canonical_name;
		if (count != 1) {
			break;
		}

		gb_printf("%17td | %.*s\n", code_size, LIT(name));
	}

}

struct lbDiagModuleEntry {
	lbModule *m;
	String name;
	isize global_internal_count;
	isize global_external_count;
	isize proc_internal_count;
	isize proc_external_count;
	isize total_instruction_count;
};

gb_internal void lb_do_module_diagnostics(lbGenerator *gen) {
	Array<lbDiagModuleEntry> modules = {};
	array_init(&modules, heap_allocator());
	defer (array_free(&modules));

	for (auto &em : gen->modules) {
		lbModule *m = em.value;

		{
			lbDiagModuleEntry entry = {};
			entry.m = m;
			entry.name = make_string_c(m->module_name);
			array_add(&modules, entry);
		}
		lbDiagModuleEntry &entry = modules[modules.count-1];

		for (LLVMValueRef p = LLVMGetFirstFunction(m->mod); p != nullptr; p = LLVMGetNextFunction(p)) {
			LLVMBasicBlockRef block = LLVMGetFirstBasicBlock(p);
			if (block == nullptr) {
				entry.proc_external_count += 1;
			} else {
				entry.proc_internal_count += 1;

				for (; block != nullptr; block = LLVMGetNextBasicBlock(block)) {
					for (LLVMValueRef i = LLVMGetFirstInstruction(block); i != nullptr; i = LLVMGetNextInstruction(i)) {
						entry.total_instruction_count += 1;
					}
				}
			}
		}

		for (LLVMValueRef g = LLVMGetFirstGlobal(m->mod); g != nullptr; g = LLVMGetNextGlobal(g)) {
			LLVMLinkage linkage = LLVMGetLinkage(g);
			if (linkage == LLVMExternalLinkage) {
				entry.global_external_count += 1;
			} else {
				entry.global_internal_count += 1;
			}
		}
	}

	array_sort(modules, [](void const *a, void const *b) -> int {
		lbDiagModuleEntry *x = cast(lbDiagModuleEntry *)a;
		lbDiagModuleEntry *y = cast(lbDiagModuleEntry *)b;

		if (x->total_instruction_count > y->total_instruction_count) {
			return -1;
		}
		if (x->total_instruction_count < y->total_instruction_count) {
			return +1;
		}

		return string_compare(x->name, y->name);
	});

	gb_printf("Module Diagnostics\n\n");
	gb_printf("Total Instructions | Global Internals | Global Externals | Proc Internals | Proc Externals | Files | Instructions/File | Instructions/Proc | Module Name\n");
	gb_printf("-------------------+------------------+------------------+----------------+----------------+-------+-------------------+-------------------+------------\n");
	for (auto &entry : modules) {
		isize file_count = 1;
		if (entry.m->file != nullptr) {
			file_count = 1;
		} else if (entry.m->pkg) {
			file_count = entry.m->pkg->files.count;
		}

		f64 instructions_per_file = cast(f64)entry.total_instruction_count / gb_max(1.0, cast(f64)file_count);
		f64 instructions_per_proc = cast(f64)entry.total_instruction_count / gb_max(1.0, cast(f64)entry.proc_internal_count);

		gb_printf("%18td | %16td | %16td | %14td | %14td | %5td | %17.1f | %17.1f | %s \n",
		          entry.total_instruction_count,
		          entry.global_internal_count,
		          entry.global_external_count,
		          entry.proc_internal_count,
		          entry.proc_external_count,
		          file_count,
		          instructions_per_file,
		          instructions_per_proc,
		          entry.m->module_name);
	}


}

gb_internal void lb_do_build_diagnostics(lbGenerator *gen) {
	lb_do_para_poly_diagnostics(gen);
	gb_printf("------------------------------------------------------------------------------------------\n");
	gb_printf("------------------------------------------------------------------------------------------\n\n");
	lb_do_module_diagnostics(gen);
	gb_printf("------------------------------------------------------------------------------------------\n");
	gb_printf("------------------------------------------------------------------------------------------\n\n");
}


struct lbBoundsCheckSite {
	String file;
	i32    line;
	i32    column;
	String kind;
	String procedure;
	isize  count;
};

gb_internal void json_escape_string(gbString *s, String str);

gb_internal String lb_bounds_check_kind(String const &name) {
	struct Handler {
		String prefix;
		String kind;
	};
	gb_local_persist Handler const handlers[] = {
		{str_lit("runtime::bounds_check_error"),               str_lit("index")},
		{str_lit("runtime::matrix_bounds_check_error"),        str_lit("matrix")},
		{str_lit("runtime::slice_expr_error"),                 str_lit("slice")},
		{str_lit("runtime::slice_handle_error"),               str_lit("slice")},
		{str_lit("runtime::multi_pointer_slice_expr_error"),   str_lit("slice")},
		{str_lit("runtime::multi_pointer_slice_handle_error"), str_lit("slice")},
		{str_lit("runtime::make_slice_error"),                 str_lit("make")},
		{str_lit("runtime::make_dynamic_array_error"),         str_lit("make")},
		{str_lit("runtime::make_map_expr_error"),              str_lit("make")},
	};
	for (Handler const &h : handlers) {
		if (string_starts_with(name, h.prefix)) {
			return h.kind;
		}
	}
	return {};
}

gb_internal String lb_value_name(LLVMValueRef value) {
	size_t len = 0;
	char const *name = LLVMGetValueName2(value, &len);
	return make_string(cast(u8 const *)name, cast(isize)len);
}

// NOTE(bill): The location of a bounds check is found by evaluating the constants it is made of, through the memory they are stored in.
// The parameters of the procedure a call goes to stand for the call's arguments.
#define LB_CONST_EVAL_MAX_DEPTH 16

struct lbConstEval {
	LLVMTargetDataRef td;
	LLVMValueRef      call;
};

struct lbConstLeaf {
	i64          offset;
	LLVMValueRef value;
};

gb_internal LLVMValueRef lb_const_eval_argument(lbConstEval const &ev, LLVMValueRef param) {
	if (ev.call == nullptr) {
		return nullptr;
	}
	LLVMValueRef proc = LLVMGetParamParent(param);
	if (proc != LLVMGetCalledValue(ev.call)) {
		return nullptr;
	}

	unsigned param_count = LLVMCountParams(proc);
	unsigned arg_count   = LLVMGetNumArgOperands(ev.call);
	for (unsigned i = 0; i < param_count && i < arg_count; i++) {
		if (LLVMGetParam(proc, i) == param) {
			return LLVMGetOperand(ev.call, i);
		}
	}
	return nullptr;
}

gb_internal bool lb_member_offset(LLVMTargetDataRef td, LLVMTypeRef *type, i64 index, i64 *offset) {
	switch (LLVMGetTypeKind(*type)) {
	case LLVMStructTypeKind:
		*offset += cast(i64)LLVMOffsetOfElement(td, *type, cast(unsigned)index);
		*type    = LLVMStructGetTypeAtIndex(*type, cast(unsigned)index);
		return true;
	case LLVMArrayTypeKind:
	case LLVMVectorTypeKind:
		*type    = LLVMGetElementType(*type);
		*offset += index * cast(i64)LLVMABISizeOfType(td, *type);
		return true;
	}
	return false;
}

gb_internal bool lb_gep_constant_offset(LLVMTargetDataRef td, LLVMValueRef value, i64 *offset) {
	bool is_gep_inst = LLVMIsAGetElementPtrInst(value) != nullptr;
	bool is_gep_expr = LLVMIsAConstantExpr(value) && LLVMGetConstOpcode(value) == LLVMGetElementPtr;
	if (!is_gep_inst && !is_gep_expr) {
		return false;
	}

	LLVMTypeRef type = LLVMGetGEPSourceElementType(value);
	unsigned count = LLVMGetNumOperands(value);

	i64 total = 0;
	for (unsigned i = 1; i < count; i++) {
		LLVMValueRef index = LLVMGetOperand(value, i);
		if (!LLVMIsAConstantInt(index)) {
			return false;
		}
		i64 k = LLVMConstIntGetSExtValue(index);
		if (i == 1) {
			total += k * cast(i64)LLVMABISizeOfType(td, type);
		} else if (!lb_member_offset(td, &type, k, &total)) {
			return false;
		}
	}
	*offset = total;
	return true;
}

gb_internal void lb_const_leaves_of_value (lbConstEval const &ev, LLVMValueRef value, i64 offset, Array<lbConstLeaf> *leaves, isize depth);
gb_internal void lb_const_leaves_of_memory(lbConstEval const &ev, LLVMValueRef ptr,   i64 offset, Array<lbConstLeaf> *leaves, isize depth);

gb_internal void lb_const_leaves_of_member(lbConstEval const &ev, LLVMValueRef inst, i64 offset, Array<lbConstLeaf> *leaves, isize depth) {
	LLVMValueRef aggregate     = LLVMGetOperand(inst, 0);
	LLVMTypeRef  member_type   = LLVMTypeOf(aggregate);
	i64          member_offset = 0;

	unsigned index_count = LLVMGetNumIndices(inst);
	unsigned const *indices = LLVMGetIndices(inst);
	for (unsigned i = 0; i < index_count; i++) {
		if (!lb_member_offset(ev.td, &member_type, indices[i], &member_offset)) {
			return;
		}
	}
	i64 member_end = member_offset + cast(i64)LLVMABISizeOfType(ev.td, member_type);

	auto aggregate_leaves = array_make<lbConstLeaf>(temporary_allocator(), 0, 8);
	lb_const_leaves_of_value(ev, aggregate, 0, &aggregate_leaves, depth+1);

	if (LLVMIsAExtractValueInst(inst)) {
		for (lbConstLeaf const &leaf : aggregate_leaves) {
			if (member_offset <= leaf.offset && leaf.offset < member_end) {
				array_add(leaves, lbConstLeaf{offset + leaf.offset - member_offset, leaf.value});
			}
		}
		return;
	}

	for (lbConstLeaf const &leaf : aggregate_leaves) {
		if (leaf.offset < member_offset || member_end <= leaf.offset) {
			array_add(leaves, lbConstLeaf{offset + leaf.offset, leaf.value});
		}
	}
	lb_const_leaves_of_value(ev, LLVMGetOperand(inst, 1), offset + member_offset, leaves, depth+1);
}

gb_internal void lb_const_leaves_of_value(lbConstEval const &ev, LLVMValueRef value, i64 offset, Array<lbConstLeaf> *leaves, isize depth) {
	if (value == nullptr) {
		return;
	}
	if (depth > LB_CONST_EVAL_MAX_DEPTH) {
		return;
	}

	if (LLVMIsAConstantInt(value) || LLVMIsAGlobalValue(value)) {
		array_add(leaves, lbConstLeaf{offset, value});
		return;
	}

	if (LLVMIsAArgument(value)) {
		lbConstEval caller = {ev.td, nullptr};
		lb_const_leaves_of_value(caller, lb_const_eval_argument(ev, value), offset, leaves, depth+1);
		return;
	}

	LLVMOpcode cast_op = {};
	if (LLVMIsAConstantExpr(value)) {
		cast_op = LLVMGetConstOpcode(value);
	} else if (LLVMIsACastInst(value)) {
		cast_op = LLVMGetInstructionOpcode(value);
	}
	switch (cast_op) {
	case LLVMPtrToInt:
	case LLVMIntToPtr:
	case LLVMBitCast:
		lb_const_leaves_of_value(ev, LLVMGetOperand(value, 0), offset, leaves, depth+1);
		return;
	}

	if (LLVMIsAConstantStruct(value) || LLVMIsAConstantArray(value) || LLVMIsAConstantVector(value)) {
		unsigned count = LLVMGetNumOperands(value);
		for (unsigned i = 0; i < count; i++) {
			LLVMTypeRef type = LLVMTypeOf(value);
			i64 member_offset = offset;
			lb_member_offset(ev.td, &type, i, &member_offset);
			lb_const_leaves_of_value(ev, LLVMGetOperand(value, i), member_offset, leaves, depth+1);
		}
		return;
	}

	if (LLVMIsALoadInst(value)) {
		lb_const_leaves_of_memory(ev, LLVMGetOperand(value, 0), offset, leaves, depth+1);
		return;
	}

	if (LLVMIsAExtractValueInst(value) || LLVMIsAInsertValueInst(value)) {
		lb_const_leaves_of_member(ev, value, offset, leaves, depth);
	}
}

gb_internal void lb_const_leaves_of_slot(lbConstEval const &ev, LLVMValueRef addr, i64 offset, Array<lbConstLeaf> *leaves, isize depth) {
	if (depth > LB_CONST_EVAL_MAX_DEPTH) {
		return;
	}
	for (LLVMUseRef use = LLVMGetFirstUse(addr); use != nullptr; use = LLVMGetNextUse(use)) {
		LLVMValueRef user = LLVMGetUser(use);

		if (LLVMIsAStoreInst(user) && LLVMGetOperand(user, 1) == addr) {
			lb_const_leaves_of_value(ev, LLVMGetOperand(user, 0), offset, leaves, depth+1);
			continue;
		}

		i64 gep_offset = 0;
		if (LLVMGetOperand(user, 0) == addr && lb_gep_constant_offset(ev.td, user, &gep_offset)) {
			lb_const_leaves_of_slot(ev, user, offset + gep_offset, leaves, depth+1);
			continue;
		}

		if (LLVMIsACallInst(user) && LLVMGetOperand(user, 0) == addr) {
			String callee = lb_value_name(LLVMGetCalledValue(user));
			if (string_starts_with(callee, str_lit("llvm.memcpy"))) {
				lb_const_leaves_of_memory(ev, LLVMGetOperand(user, 1), offset, leaves, depth+1);
			}
		}
	}
}

gb_internal void lb_const_leaves_of_memory(lbConstEval const &ev, LLVMValueRef ptr, i64 offset, Array<lbConstLeaf> *leaves, isize depth) {
	if (ptr == nullptr) {
		return;
	}
	if (depth > LB_CONST_EVAL_MAX_DEPTH) {
		return;
	}

	if (LLVMIsAGlobalVariable(ptr)) {
		lb_const_leaves_of_value(ev, LLVMGetInitializer(ptr), offset, leaves, depth+1);
		return;
	}

	if (LLVMIsAAllocaInst(ptr)) {
		lb_const_leaves_of_slot(ev, ptr, offset, leaves, depth+1);
		return;
	}

	if (LLVMIsAArgument(ptr)) {
		lbConstEval caller = {ev.td, nullptr};
		lb_const_leaves_of_memory(caller, lb_const_eval_argument(ev, ptr), offset, leaves, depth+1);
		return;
	}

	i64 gep_offset = 0;
	if (lb_gep_constant_offset(ev.td, ptr, &gep_offset)) {
		lb_const_leaves_of_memory(ev, LLVMGetOperand(ptr, 0), offset - gep_offset, leaves, depth+1);
	}
}

// Only when every store at the offset agrees
gb_internal LLVMValueRef lb_const_leaf_at(Array<lbConstLeaf> const &leaves, i64 offset) {
	LLVMValueRef found = nullptr;
	for (lbConstLeaf const &leaf : leaves) {
		if (leaf.offset != offset) {
			continue;
		}
		if (found != nullptr && found != leaf.value) {
			return nullptr;
		}
		found = leaf.value;
	}
	return found;
}

gb_internal String lb_const_string_at(Array<lbConstLeaf> const &leaves, i64 offset) {
	LLVMValueRef data = lb_const_leaf_at(leaves, offset);
	if (data == nullptr) {
		return {};
	}
	if (!LLVMIsAGlobalVariable(data)) {
		return {};
	}
	LLVMValueRef init = LLVMGetInitializer(data);
	if (init == nullptr) {
		return {};
	}
	if (!LLVMIsAConstantDataSequential(init)) {
		return {};
	}

	size_t size = 0;
	char const *text = LLVMGetAsString(init, &size);
	isize count = cast(isize)size;

	i64 len_offset = gb_max(build_context.ptr_size, build_context.int_size);
	LLVMValueRef len = lb_const_leaf_at(leaves, offset + len_offset);
	if (len != nullptr && LLVMIsAConstantInt(len)) {
		isize len_value = cast(isize)LLVMConstIntGetZExtValue(len);
		count = gb_min(count, len_value);
	}
	return copy_string(heap_allocator(), make_string(cast(u8 const *)text, count));
}

gb_internal i32 lb_const_i32_at(Array<lbConstLeaf> const &leaves, i64 offset) {
	LLVMValueRef value = lb_const_leaf_at(leaves, offset);
	if (value == nullptr) {
		return 0;
	}
	if (!LLVMIsAConstantInt(value)) {
		return 0;
	}
	return cast(i32)LLVMConstIntGetSExtValue(value);
}

// An argument passed by pointer, or as a value
gb_internal void lb_const_leaves_of_argument(lbConstEval const &ev, LLVMValueRef arg, Array<lbConstLeaf> *leaves) {
	if (LLVMGetTypeKind(LLVMTypeOf(arg)) == LLVMPointerTypeKind) {
		lb_const_leaves_of_memory(ev, arg, 0, leaves, 0);
	} else {
		lb_const_leaves_of_value(ev, arg, 0, leaves, 0);
	}
}

gb_internal bool lb_location_from_leaves(Array<lbConstLeaf> const &leaves, lbBoundsCheckSite *site) {
	i32 line = lb_const_i32_at(leaves, type_offset_of(t_source_code_location, 1));
	if (line == 0) {
		return false;
	}
	site->file   = lb_const_string_at(leaves, 0);
	site->line   = line;
	site->column = lb_const_i32_at(leaves, type_offset_of(t_source_code_location, 2));
	return true;
}

// NOTE(bill): An error handler reports the location from a `Source_Code_Location` it makes on the stack, or passes on to `print_caller_location`.
// Its parameters stand for the call's arguments.
// That still works once LLVM has moved constants into the handler and dropped those parameters.
gb_internal bool lb_bounds_check_location_from_handler(LLVMTargetDataRef td, LLVMValueRef call, LLVMValueRef handler, lbBoundsCheckSite *site) {
	LLVMBasicBlockRef entry = LLVMGetFirstBasicBlock(handler);
	if (entry == nullptr) {
		return false;
	}

	lbConstEval ev = {td, call};
	for (LLVMValueRef inst = LLVMGetFirstInstruction(entry); inst != nullptr; inst = LLVMGetNextInstruction(inst)) {
		if (!LLVMIsAAllocaInst(inst)) {
			continue;
		}
		LLVMTypeRef type = LLVMGetAllocatedType(inst);
		if (LLVMGetTypeKind(type) != LLVMStructTypeKind) {
			continue;
		}
		char const *type_name = LLVMGetStructName(type);
		if (type_name == nullptr) {
			continue;
		}
		if (make_string_c(type_name) != "runtime::Source_Code_Location") {
			continue;
		}

		auto leaves = array_make<lbConstLeaf>(temporary_allocator(), 0, 8);
		lb_const_leaves_of_slot(ev, inst, 0, &leaves, 0);
		if (lb_location_from_leaves(leaves, site)) {
			return true;
		}
	}

	for (LLVMBasicBlockRef block = entry; block != nullptr; block = LLVMGetNextBasicBlock(block)) {
		for (LLVMValueRef inst = LLVMGetFirstInstruction(block); inst != nullptr; inst = LLVMGetNextInstruction(inst)) {
			if (!LLVMIsACallInst(inst)) {
				continue;
			}
			if (lb_value_name(LLVMGetCalledValue(inst)) != "runtime::print_caller_location") {
				continue;
			}

			auto leaves = array_make<lbConstLeaf>(temporary_allocator(), 0, 8);
			lb_const_leaves_of_argument(ev, LLVMGetOperand(inst, 0), &leaves);
			if (lb_location_from_leaves(leaves, site)) {
				return true;
			}
		}
	}
	return false;
}

// NOTE(bill): Every target passes the file as one argument, by pointer or as a value, followed by the line and column.
// They are read as the fields of a `Source_Code_Location`, which the `_loc` procedures take instead.
gb_internal void lb_bounds_check_location_from_call(LLVMTargetDataRef td, LLVMValueRef call, bool takes_location, lbBoundsCheckSite *site) {
	unsigned arg_count = LLVMGetNumArgOperands(call);
	if (arg_count == 0) {
		return;
	}
	if (!takes_location && arg_count < 3) {
		return;
	}

	lbConstEval ev = {td, nullptr};
	auto leaves = array_make<lbConstLeaf>(temporary_allocator(), 0, 8);
	lb_const_leaves_of_argument(ev, LLVMGetOperand(call, 0), &leaves);

	if (!takes_location) {
		lb_const_leaves_of_value(ev, LLVMGetOperand(call, 1), type_offset_of(t_source_code_location, 1), &leaves, 0);
		lb_const_leaves_of_value(ev, LLVMGetOperand(call, 2), type_offset_of(t_source_code_location, 2), &leaves, 0);
	}
	lb_location_from_leaves(leaves, site);
}

gb_internal void lb_collect_bounds_checks(lbModule *m, Array<lbBoundsCheckSite> *sites) {
	LLVMTargetDataRef td = LLVMGetModuleDataLayout(m->mod);

	for (LLVMValueRef proc = LLVMGetFirstFunction(m->mod); proc != nullptr; proc = LLVMGetNextFunction(proc)) {
		if (LLVMIsDeclaration(proc)) {
			continue;
		}
		String procedure = lb_value_name(proc);
		bool in_check_procedure = lb_bounds_check_kind(procedure).len > 0;

		for (LLVMBasicBlockRef block = LLVMGetFirstBasicBlock(proc); block != nullptr; block = LLVMGetNextBasicBlock(block)) {
			for (LLVMValueRef inst = LLVMGetFirstInstruction(block); inst != nullptr; inst = LLVMGetNextInstruction(inst)) {
				if (!LLVMIsACallInst(inst)) {
					continue;
				}
				LLVMValueRef callee = LLVMGetCalledValue(inst);
				if (!LLVMIsAFunction(callee)) {
					continue;
				}
				String callee_name = lb_value_name(callee);
				String kind = lb_bounds_check_kind(callee_name);
				if (kind.len == 0) {
					continue;
				}

				lbBoundsCheckSite site = {};
				site.kind      = kind;
				site.procedure = copy_string(heap_allocator(), procedure);
				site.count     = 1;

				TEMPORARY_ALLOCATOR_GUARD();
				bool found = lb_bounds_check_location_from_handler(td, inst, callee, &site);
				if (!found) {
					// NOTE(bill): The `_loc` check procedures, and the error handlers within them, take a `Source_Code_Location`.
					String check_procedure = callee_name;
					isize nested = string_index_byte(callee_name, '.');
					if (nested >= 0) {
						check_procedure = substring(callee_name, 0, nested);
					}
					bool takes_location = string_ends_with(check_procedure, str_lit("_loc"));
					lb_bounds_check_location_from_call(td, inst, takes_location, &site);
				}

				// NOTE(bill): A check procedure passes its own location on to its error handler, which is the same check.
				// Only the checks of its own, with locations of their own, count.
				if (in_check_procedure && site.line == 0) {
					continue;
				}
				array_add(sites, site);
			}
		}
	}
}

gb_internal int lb_bounds_check_site_cmp(void const *a, void const *b) {
	lbBoundsCheckSite const *x = cast(lbBoundsCheckSite const *)a;
	lbBoundsCheckSite const *y = cast(lbBoundsCheckSite const *)b;

	int file_cmp = string_compare(x->file, y->file);
	if (file_cmp != 0) {
		return file_cmp;
	}
	if (x->line != y->line) {
		return x->line < y->line ? -1 : +1;
	}
	if (x->column != y->column) {
		return x->column < y->column ? -1 : +1;
	}
	int kind_cmp = string_compare(x->kind, y->kind);
	if (kind_cmp != 0) {
		return kind_cmp;
	}
	return string_compare(x->procedure, y->procedure);
}

// The sites in order, each counted once with how many calls it has
gb_internal void lb_merge_bounds_check_sites(Array<lbBoundsCheckSite> *sites) {
	gb_sort_array(sites->data, sites->count, lb_bounds_check_site_cmp);

	isize unique = 0;
	for (lbBoundsCheckSite const &site : *sites) {
		if (unique > 0 && lb_bounds_check_site_cmp(&(*sites)[unique-1], &site) == 0) {
			(*sites)[unique-1].count += 1;
			continue;
		}
		(*sites)[unique] = site;
		unique += 1;
	}
	sites->count = unique;
}

gb_internal void lb_export_bounds_checks(lbGenerator *gen) {
	auto sites = array_make<lbBoundsCheckSite>(heap_allocator());
	defer (array_free(&sites));

	for (auto const &entry : gen->modules) {
		lb_collect_bounds_checks(entry.value, &sites);
	}
	lb_merge_bounds_check_sites(&sites);

	gbString out = gb_string_make(heap_allocator(), "{\n\t\"bounds_checks\": [\n");
	defer (gb_string_free(out));

	// NOTE(bill): A location passed in at run time, e.g. through `#caller_location`, is not known and is written as null.
	for (isize i = 0; i < sites.count; i++) {
		lbBoundsCheckSite const &site = sites[i];

		out = gb_string_appendc(out, "\t\t{\"file\": ");
		if (site.file.len > 0) {
			json_escape_string(&out, site.file);
		} else {
			out = gb_string_appendc(out, "null");
		}

		if (site.line > 0) {
			out = gb_string_append_fmt(out, ", \"line\": %d, \"column\": %d", site.line, site.column);
		} else {
			out = gb_string_appendc(out, ", \"line\": null, \"column\": null");
		}

		out = gb_string_append_fmt(out, ", \"kind\": \"%.*s\", \"procedure\": ", LIT(site.kind));
		json_escape_string(&out, site.procedure);
		out = gb_string_append_fmt(out, ", \"count\": %td}", site.count);

		if (i+1 < sites.count) {
			out = gb_string_appendc(out, ",");
		}
		out = gb_string_appendc(out, "\n");
	}
	out = gb_string_appendc(out, "\t]\n}\n");

	char const *path = cast(char const *)build_context.export_bounds_checks_file.text;
	gbFile f = {};
	if (gb_file_open_mode(&f, gbFileMode_Write, path) != gbFileError_None) {
		gb_printf_err("Failed to export bounds checks to: %s\n", path);
		exit_with_errors();
		return;
	}
	gb_file_write(&f, out, gb_string_length(out));
	gb_file_close(&f);
}

// LLVM only adds `evex512` by itself for the generic x86 CPUs, so with e.g. the default `x86-64-v2`
// an explicit `+avx512f` gives no zmm registers and 512-bit vectors are returned as ymm pairs, unlike C.
// Like clang, ask for it whenever an AVX-512 feature is enabled and `evex512` isn't named explicitly.
gb_internal bool lb_x86_features_need_evex512(String features) {
#if LLVM_VERSION_MAJOR >= 18
	if (!is_arch_x86()) {
		return false;
	}
	bool has_avx512 = false;
	String_Iterator it = {features, 0};
	String str = {};
	while (string_split_iterator_next(&it, ',', &str)) {
		bool disabled = string_starts_with(str, '-');
		if (string_starts_with(str, '+') || disabled) {
			str = substring(str, 1, str.len);
		}
		if (str == "evex512") {
			return false;
		}
		if (!disabled && string_starts_with(str, str_lit("avx512"))) {
			has_avx512 = true;
		}
	}
	return has_avx512;
#else
	return false;
#endif
}

gb_internal void lb_add_target_features_to_proc(lbModule *m, LLVMValueRef proc_value, String const &features) {
	gbString feature_str = gb_string_make(temporary_allocator(), "");

	char const *attr_name = "target-features";
	LLVMAttributeRef existing = LLVMGetStringAttributeAtIndex(proc_value, LLVMAttributeIndex_FunctionIndex, attr_name, cast(unsigned)gb_strlen(attr_name));
	if (existing != nullptr) {
		unsigned existing_len = 0;
		char const *existing_str = LLVMGetStringAttributeValue(existing, &existing_len);
		feature_str = gb_string_append_length(feature_str, existing_str, existing_len);
	} else {
		feature_str = gb_string_append_length(feature_str, m->gen->target_features.text, m->gen->target_features.len);
	}

	String_Iterator it = {features, 0};
	String str = {};
	while (string_split_iterator_next(&it, ',', &str)) {
		if (str.len == 0) {
			continue;
		}
		if (gb_string_length(feature_str) > 0) {
			feature_str = gb_string_appendc(feature_str, ",");
		}
		if (!(string_starts_with(str, '+') || string_starts_with(str, '-'))) {
			feature_str = gb_string_appendc(feature_str, "+");
		}
		feature_str = gb_string_append_length(feature_str, str.text, str.len);
	}
	if (lb_x86_features_need_evex512(features)) {
		feature_str = gb_string_appendc(feature_str, gb_string_length(feature_str) > 0 ? ",+evex512" : "+evex512");
	}

	lb_add_attribute_to_proc_with_string(m, proc_value, str_lit("target-features"), make_string(cast(u8 const *)feature_str, gb_string_length(feature_str)));
}
