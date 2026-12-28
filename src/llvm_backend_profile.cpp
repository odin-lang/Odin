// The TSV report is optional. D = declaration, S = shadow decision,
// P = generated body, M = module. Times are in timer ticks.
gb_internal void lb_profile_rtti(lbModule *m, u64 id, isize index) {
	Fingerprint h = {};
	fp_add(&h, id);
	fp_add(&h, index);
	array_add(&m->fingerprint->profile->rtti, h.hash);
}

gb_internal void lb_profile_type(Fingerprint *h, LLVMTypeRef type) {
	char *text = LLVMPrintTypeToString(type);
	fp_add(h, make_string_c(text));
	LLVMDisposeMessage(text);
}

// Check the lowered signature independently of the checker's ABI prediction.
// Include hidden parameters, return attributes, coercions, sret and byval.
gb_internal u64 lb_profile_lowering(LLVMValueRef fn) {
	Fingerprint h = {};
	fp_add(&h, LLVMGetFunctionCallConv(fn));
	lb_profile_type(&h, LLVMGlobalGetValueType(fn));

	unsigned count = LLVMCountParams(fn);
	for (unsigned i = 0; i <= count; i++) {
		unsigned n = LLVMGetAttributeCountAtIndex(fn, i);
		if (n == 0) {
			continue;
		}

		auto attrs = temporary_alloc_array<LLVMAttributeRef>(n);
		LLVMGetAttributesAtIndex(fn, i, attrs);
		fp_add(&h, i);

		for (unsigned j = 0; j < n; j++) {
			LLVMAttributeRef attr = attrs[j];
			if (LLVMIsTypeAttribute(attr)) {
				fp_add(&h, LLVMGetEnumAttributeKind(attr));
				lb_profile_type(&h, LLVMGetTypeAttributeValue(attr));
			} else if (LLVMIsEnumAttribute(attr)) {
				fp_add(&h, LLVMGetEnumAttributeKind(attr));
				fp_add(&h, LLVMGetEnumAttributeValue(attr));
			}
		}
	}
	return h.hash;
}

// Visit references in the IR before optimizations erase or copy them. Follow
// constant expressions, but stop at each named definition. In particular,
// don't walk the RTTI table or hash an entire #load for every consumer.
struct lbProfileEdges {
	Array<u64> functions; // Procedure identities, including address-taken references
	Array<u64> bodies;    // Definitions the optimizer can copy into this procedure
	Array<u64> globals;   // Referenced data, constants and aliases
	Array<u64> inputs;    // Lowering decisions and other emission inputs
};

gb_internal void lb_profile_operand(lbModule *m, LLVMValueRef v, lbProfileEdges *edges) {
	LLVMValueKind kind = LLVMGetValueKind(v);
	switch (kind) {
	case LLVMConstantExprValueKind:
	case LLVMConstantArrayValueKind:
	case LLVMConstantStructValueKind:
	case LLVMConstantVectorValueKind:
	case LLVMBlockAddressValueKind:
		for (int i = 0, n = LLVMGetNumOperands(v); i < n; i++) {
			lb_profile_operand(m, LLVMGetOperand(v, i), edges);
		}
		return;
	case LLVMFunctionValueKind:
	case LLVMGlobalVariableValueKind:
	case LLVMGlobalAliasValueKind:
	case LLVMGlobalIFuncValueKind:
		break;
	default:
		return;
	}

	size_t len = 0;
	char const *text = LLVMGetValueName2(v, &len);

	String name = make_string(cast(u8 const *)text, cast(isize)len);

	auto linkage = LLVMGetLinkage(v);
	Fingerprint h = {};

	fp_add(&h, kind);
	fp_add(&h, name);
	fp_add(&h, linkage);

	if (kind == LLVMFunctionValueKind) {
		u64 id = lb_cache_call_id(m, v);
		array_add(&edges->functions, id != 0 ? id : h.hash);

		// Record a possible copy rather than assuming inlining occurred.
		if (LLVMGetFirstBasicBlock(v) != nullptr &&
		    (build_context.optimization_level > 0 || lb_proc_has_attribute(m, v, "alwaysinline"))) {
			array_add(&edges->bodies, id);
		}
		array_add(&edges->inputs, h.hash);
		return;
	}

	if (kind == LLVMGlobalVariableValueKind && LLVMIsGlobalConstant(v)) {
		LLVMValueRef init = LLVMGetInitializer(v);
		if (init != nullptr && LLVMIsAConstantDataArray(init) != nullptr && LLVMIsConstantString(init)) {
			size_t size = 0;
			char const *bytes = LLVMGetAsString(init, &size);
			fp_bytes(&h, bytes, size);
		}
	}
	array_add(&edges->globals, h.hash);
}

gb_internal isize lb_profile_body(lbProcedure *p, lbProfileEdges *edges) {
	// First use of a shared debug type or global is order dependent.
	// Observe emitted locations and references instead. Keep shared type
	// definitions, initializers, file checksums and views at module scope.
	Fingerprint locations = {};
	unsigned always_inline = LLVMGetEnumAttributeKindForName("alwaysinline", 12);
	isize count = 0;
	for (auto bb = LLVMGetFirstBasicBlock(p->value); bb != nullptr; bb = LLVMGetNextBasicBlock(bb)) {
		for (auto inst = LLVMGetFirstInstruction(bb); inst != nullptr; inst = LLVMGetNextInstruction(inst)) {
			count++;
			if (build_context.ODIN_DEBUG) {
				fp_add(&locations, LLVMGetDebugLocLine(inst));
				fp_add(&locations, LLVMGetDebugLocColumn(inst));
			}

			// #force_inline can also be attached to the call alone.
			if (LLVMIsACallInst(inst) != nullptr) {
				LLVMValueRef fn = LLVMGetCalledValue(inst);
				if (LLVMGetCallSiteEnumAttribute(inst, LLVMAttributeIndex_FunctionIndex, always_inline) != nullptr &&
				    LLVMIsAFunction(fn) != nullptr && LLVMGetFirstBasicBlock(fn) != nullptr) {
					array_add(&edges->bodies, lb_cache_call_id(p->module, fn));
				}
			}
			for (int i = 0, n = LLVMGetNumOperands(inst); i < n; i++) {
				lb_profile_operand(p->module, LLVMGetOperand(inst, i), edges);
			}
		}
	}

	if (p->runtime_locations.hash != 0) {
		array_add(&edges->inputs, p->runtime_locations.hash);
	}
	if (build_context.ODIN_DEBUG) {
		array_add(&edges->inputs, locations.hash);
	}

	if (auto *answer = map_get(&p->module->fingerprint->read_only_decisions, p->value)) {
		array_add(&edges->inputs, answer->hash);
	}

	return count;
}

gb_internal gbString lb_profile_text(gbString records, String text) {
	isize start = 0;
	for (isize i = 0; i < text.len; i++) {
		char const *escape = nullptr;
		switch (text[i]) {
		case '\\': escape = "\\\\"; break;
		case '\t': escape = "\\t";  break;
		case '\r': escape = "\\r";  break;
		case '\n': escape = "\\n";  break;
		default: continue;
		}
		records = gb_string_append_length(records, text.text+start, i-start);
		records = gb_string_appendc(records, escape);
		start = i+1;
	}
	if (start < text.len) {
		records = gb_string_append_length(records, text.text+start, text.len-start);
	}
	return records;
}

gb_internal gbString lb_profile_edges(gbString records, char kind, Array<u64> const &edges) {
	for (u64 edge : edges) {
		records = gb_string_append_fmt(records, "\t%c%016llx", kind, cast(unsigned long long)edge);
	}
	return records;
}

// Both records start with the same pre-IR facts. A generated body adds the
// lowered signature, measured cost and references observed in the emitted IR.
gb_internal void lb_profile_record(lbModule *m, DeclInfo *decl, String symbol, u64 owner, lbProcedureSample const *sample) {
	lbProcedureProfile *profile = m->fingerprint->profile;
	Entity *e = decl != nullptr ? decl->entity.load() : nullptr;
	DeclFingerprint *fp = decl != nullptr ? decl->fingerprint : nullptr;
	ProcedureFingerprint proc = {};
	u64 body = 0;
	if (fp != nullptr && fp->sealed) {
		body = fp->hash;
		if (fp->procedure != nullptr) {
			proc = *fp->procedure;
			if (build_context.internal_shadow_overlays) {
				// A nested signature can change independently of its owner's.
				Fingerprint h = {body};
				fp_add(&h, proc.interface_hash);
				fp_add(&h, proc.abi);
				body = h.hash;
			}
		} else if (sample == nullptr && e != nullptr) {
			proc.interface_hash = e->interface_fingerprint.load(std::memory_order_relaxed);
		}
	}

	auto &records = profile->records;
	u64 id = lb_procedure_id(m, e, symbol);
	if (records != nullptr) {
		records = gb_string_append_fmt(records, "%c\t%016llx\t%016llx\t%016llx\t%016llx\t",
		                               sample == nullptr ? 'D' : 'P', cast(unsigned long long)id,
		                               cast(unsigned long long)proc.interface_hash, cast(unsigned long long)proc.abi,
		                               cast(unsigned long long)body);
	}
	if (sample == nullptr) {
		if (build_context.internal_shadow_overlays) {
			auto &module = profile->overlay;
			lbOverlayProcedure p = {};
			p.entity    = e;
			p.symbol    = symbol;
			p.owner     = owner;
			p.body      = body;
			p.locations = fp != nullptr ? fp->locations : 0;
			if (id == 0 || id == U64_MAX || body == 0 || proc.interface_hash == 0 || proc.abi == 0 ||
			    map_set_if_not_previously_exists(&module.procedures, id, p)) {
				module.blocked = true;
			}
		}
		if (records != nullptr) {
			records = gb_string_appendc(lb_profile_text(records, symbol), "\n");
		}
		return;
	}

	TEMPORARY_ALLOCATOR_GUARD();
	lbProfileEdges edges = {};
	edges.functions.allocator = temporary_allocator();
	edges.bodies.allocator    = temporary_allocator();
	edges.globals.allocator   = temporary_allocator();
	edges.inputs.allocator    = temporary_allocator();

	isize instructions = lb_profile_body(sample->proc, &edges);
	if (sample->helper != nullptr) {
		instructions += lb_profile_body(sample->helper, &edges);
	}
	u64 lowering = lb_profile_lowering(sample->proc->value);
	// Hash each set in a fixed order, including its length even when empty.
	Fingerprint inputs = {lowering};
	fp_add(&inputs, instructions);
	auto rtti = array_slice(profile->rtti, sample->first_rtti, sample->end_rtti);
	Array<u64> *sets[] = {&edges.functions, &edges.bodies, &edges.globals, &edges.inputs, &rtti};
	for (auto *set : sets) {
		fp_unique_hashes(*set);
		fp_bytes(&inputs, set->data, set->count * gb_size_of(u64));
	}

	if (records != nullptr) {
		records = gb_string_append_fmt(records, "%016llx\t%llu\t%td\t",
		                               cast(unsigned long long)lowering,
		                               cast(unsigned long long)sample->ticks, instructions);
		records = lb_profile_text(records, symbol);
		records = lb_profile_edges(records, 'F', edges.functions);
		records = lb_profile_edges(records, 'I', edges.bodies);
		records = lb_profile_edges(records, 'G', edges.globals);
		records = lb_profile_edges(records, 'E', edges.inputs);
		records = lb_profile_edges(records, 'T', rtti);
		records = gb_string_appendc(records, "\n");
	}

	if (build_context.internal_shadow_overlays) {
		auto &module = profile->overlay;
		lbOverlayProcedure *p = lb_overlay_lookup(&module, id);
		if (p != nullptr) {
			if (p->emission != 0 || p->symbol != symbol || p->body != body) {
				module.blocked = true;
			}
			p->emission = inputs.hash;
			p->ticks = sample->ticks;
			if (edges.bodies.count != 0) {
				p->copies = slice_clone_from_array(permanent_allocator(), edges.bodies);
			}
			if (!build_context.ODIN_DEBUG && sample->proc->runtime_locations.hash == 0) {
				p->locations = 0;
			}
			if (sample->helper != nullptr) {
				p->machine = U64_MAX; // The wrapper alone cannot certify its helper.
			}
		}
	}
}

gb_internal WORKER_TASK_PROC(lb_profile_module) {
	lbModule *m = cast(lbModule *)data;
	for (lbProcedureSample const &sample : m->fingerprint->profile->bodies) {
		lbProcedure *p = sample.proc;
		DeclInfo *decl = p->entity != nullptr ? p->entity->decl_info : nullptr;
		lb_profile_record(m, decl, p->name, 0, &sample);
	}
	return 0;
}

gb_internal void lb_write_procedure_profile(lbGenerator *gen) {
	TEMPORARY_ALLOCATOR_GUARD();
	auto parts = array_make<String>(temporary_allocator(), 0, 1 + 2*gen->all_modules.count);

	gbString ticks = gb_string_make(temporary_allocator(), "");
	ticks = gb_string_append_fmt(ticks, "ticks\t%llu\n", cast(unsigned long long)time_stamp__freq());

	array_add(&parts, make_string_c(ticks));
	for (lbModule *m : gen->all_modules) {
		auto *fp = m->fingerprint;
		auto *profile = fp->profile;
		gbString header = gb_string_make(temporary_allocator(), "");
		header = gb_string_append_fmt(header, "M\t%016llx\t%d\t%llu\t", cast(unsigned long long)fp->id, m->cached,
		                              cast(unsigned long long)profile->object_ticks);
		header = gb_string_appendc(lb_profile_text(header, m->file_stem), "\n");
		array_add(&parts, make_string_c(header));
		array_add(&parts, make_string(cast(u8 *)profile->records, gb_string_length(profile->records)));
	}

	String path = concatenate_strings(temporary_allocator(), gen->cache->dir, str_lit("/procedures.tsv"));
	if (!file_write_atomic(path, parts.data, parts.count)) {
		gb_printf_err("Warning: Cannot write procedure profile '%.*s'\n", LIT(path));
	}
}
