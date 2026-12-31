gb_internal bool is_in_doc_writer(void);

gb_internal GB_COMPARE_PROC(type_info_pair_cmp) {
	TypeInfoPair *x = cast(TypeInfoPair *)a;
	TypeInfoPair *y = cast(TypeInfoPair *)b;
	if (x->hash == y->hash) {
		return 0;
	}
	return x->hash < y->hash ? -1 : +1;
}


gb_internal gbAllocator type_set_allocator(void) {
	return heap_allocator();
}

gb_internal TypeSetIterator begin(TypeSet &set) noexcept {
	usize index = 0;
	while (index < set.capacity) {
		TypeInfoPair key = set.keys[index];
		if (key.hash != 0 && key.hash != TYPE_SET_TOMBSTONE) {
			break;
		}
		index++;
	}
	return TypeSetIterator{&set, index};
}
gb_internal TypeSetIterator end(TypeSet &set) noexcept {
	return TypeSetIterator{&set, set.capacity};
}


gb_internal void type_set_init(TypeSet *s, isize capacity) {
	GB_ASSERT(s->keys == nullptr);
	if (capacity != 0) {
		capacity = next_pow2_isize(gb_max(16, capacity));
		s->keys = gb_alloc_array(type_set_allocator(), TypeInfoPair, capacity);
		// This memory will be zeroed, no need to explicitly zero it
	}
	s->count = 0;
	s->capacity = capacity;
}

gb_internal void type_set_destroy(TypeSet *s) {
	gb_free(type_set_allocator(), s->keys);
	s->keys = nullptr;
	s->count = 0;
	s->capacity = 0;
}


gb_internal isize type_set__find(TypeSet *s, TypeInfoPair pair) {
	GB_ASSERT(pair.type != nullptr);
	GB_ASSERT(pair.hash != 0);
	if (s->count != 0) {
		usize hash = pair.hash;
		usize mask = s->capacity-1;
		usize hash_index = cast(usize)hash & mask;
		for (usize i = 0; i < s->capacity; i++) {
			auto *e = &s->keys[hash_index];
			u64 hash  = e->hash;
			Type *key = e->type;
			if (hash == pair.hash &&
			    are_types_identical_unique_tuples(key, pair.type)) {
				return hash_index;
			} else if (key == nullptr) {
				return -1;
			}
			hash_index = (hash_index+1)&mask;
		}
	}
	return -1;
}
gb_internal isize type_set__find(TypeSet *s, Type *ptr) {
	GB_ASSERT(ptr != 0);
	if (s->count != 0) {
		usize hash = cast(usize)type_hash_canonical_type(ptr);
		usize mask = s->capacity-1;
		usize hash_index = cast(usize)hash & mask;
		for (usize i = 0; i < s->capacity; i++) {
			Type *key = s->keys[hash_index].type;
			if (are_types_identical_unique_tuples(key, ptr)) {
				return hash_index;
			} else if (key == 0) {
				return -1;
			}
			hash_index = (hash_index+1)&mask;
		}
	}
	return -1;
}

gb_internal bool type_set__full(TypeSet *s) {
	return 0.75f * s->capacity <= s->count;
}

gb_internal gb_inline void type_set_grow(TypeSet *old_set) {
	if (old_set->capacity == 0) {
		type_set_init(old_set);
		return;
	}

	TypeSet new_set = {};
	type_set_init(&new_set, gb_max(old_set->capacity<<1, 16));

	for (TypeInfoPair const &set : *old_set) {
		bool was_new = type_set_update(&new_set, set);
		GB_ASSERT(!was_new);
	}
	GB_ASSERT(old_set->count == new_set.count);

	type_set_destroy(old_set);

	*old_set = new_set;
}


gb_internal gb_inline bool type_set_exists(TypeSet *s, Type *ptr) {
	return type_set__find(s, ptr) >= 0;
}
gb_internal gb_inline bool type_set_exists(TypeSet *s, TypeInfoPair pair) {
	return type_set__find(s, pair) >= 0;
}
gb_internal gb_inline TypeInfoPair *type_set_retrieve(TypeSet *s, Type *type) {
	isize index = type_set__find(s, type);
	if (index >= 0) {
		return &s->keys[index];
	}
	return nullptr;
}


gb_internal bool type_set_update(TypeSet *s, TypeInfoPair pair) { // returns true if it previously existsed
	if (type_set_exists(s, pair)) {
		return true;
	}

	if (s->keys == nullptr) {
		type_set_init(s);
	} else if (type_set__full(s)) {
		type_set_grow(s);
	}
	GB_ASSERT(s->count < s->capacity);
	GB_ASSERT(s->capacity >= 0);

	usize mask = s->capacity-1;
	usize hash = cast(usize)pair.hash;
	usize hash_index = (cast(usize)hash) & mask;
	GB_ASSERT(hash_index < s->capacity);
	for (usize i = 0; i < s->capacity; i++) {
		TypeInfoPair *key = &s->keys[hash_index];
		GB_ASSERT(!are_types_identical_unique_tuples(key->type, pair.type));
		if (key->hash == TYPE_SET_TOMBSTONE || key->hash == 0) {
			*key = pair;
			s->count++;
			return false;
		}
		hash_index = (hash_index+1)&mask;
	}

	GB_PANIC("ptr set out of memory");
	return false;
}

gb_internal bool type_set_update(TypeSet *s, Type *ptr) { // returns true if it previously existsed
	TypeInfoPair pair = {ptr, type_hash_canonical_type(ptr)};
	return type_set_update(s, pair);
}

gb_internal bool type_set_update_with_mutex(TypeSet *s, TypeInfoPair pair, RWSpinLock *m) { // returns true if it previously existsed
	rwlock_acquire_upgrade(m);
	if (type_set_exists(s, pair)) {
		rwlock_release_upgrade(m);
		return true;
	}

	rwlock_release_upgrade_and_acquire_write(m);
	defer (rwlock_release_write(m));

	if (s->keys == nullptr) {
		type_set_init(s);
	} else if (type_set__full(s)) {
		type_set_grow(s);
	}
	GB_ASSERT(s->count < s->capacity);
	GB_ASSERT(s->capacity >= 0);

	usize mask = s->capacity-1;
	usize hash = cast(usize)pair.hash;
	usize hash_index = (cast(usize)hash) & mask;
	GB_ASSERT(hash_index < s->capacity);
	for (usize i = 0; i < s->capacity; i++) {
		TypeInfoPair *key = &s->keys[hash_index];
		GB_ASSERT(!are_types_identical_unique_tuples(key->type, pair.type));
		if (key->hash == TYPE_SET_TOMBSTONE || key->hash == 0) {
			*key = pair;
			s->count++;
			return false;
		}
		hash_index = (hash_index+1)&mask;
	}

	GB_PANIC("ptr set out of memory");
	return false;
}

gb_internal bool type_set_update_with_mutex(TypeSet *s, Type *ptr, RWSpinLock *m) { // returns true if it previously existsed
	TypeInfoPair pair = {ptr, type_hash_canonical_type(ptr)};
	return type_set_update_with_mutex(s, pair, m);
}


gb_internal Type *type_set_add(TypeSet *s, Type *ptr) {
	type_set_update(s, ptr);
	return ptr;
}

gb_internal Type *type_set_add(TypeSet *s, TypeInfoPair pair) {
	type_set_update(s, pair);
	return pair.type;
}



gb_internal void type_set_remove(TypeSet *s, Type *ptr) {
	isize index = type_set__find(s, ptr);
	if (index >= 0) {
		GB_ASSERT(s->count > 0);
		s->keys[index].type = nullptr;
		s->keys[index].hash = TYPE_SET_TOMBSTONE;
		s->count--;
	}
}

gb_internal gb_inline void type_set_clear(TypeSet *s) {
	s->count = 0;
	gb_zero_size(s->keys, s->capacity*gb_size_of(*s->keys));
}


#define TYPE_WRITER_PROC(name) bool name(TypeWriter *w, void const *ptr, isize len)
typedef TYPE_WRITER_PROC(TypeWriterProc);


enum { SIP_BLOCK_SIZE = 8 };

struct SipHashContext {
	u64   v0, v1, v2, v3;      // State values
	u64   k0, k1;              // Split key
	isize c_rounds;            // Number of message rounds
	isize d_rounds;            // Number of finalization rounds
	u8    buf[SIP_BLOCK_SIZE]; // Provided data
	isize last_block;          // offset from last block
	isize total_length;
	bool  is_initialized;
};

gb_internal void sip_hash_init(SipHashContext *sip) {
	sip->c_rounds = 2;
	sip->d_rounds = 4;

	// some random numbers to act as the seed
	sip->k0 = 0xa6592ea25e04ac3cull;
	sip->k1 = 0xba3cba04ed28a9aeull;

	//
	sip->v0 = 0x736f6d6570736575 ^ sip->k0;
	sip->v1 = 0x646f72616e646f6d ^ sip->k1;
	sip->v2 = 0x6c7967656e657261 ^ sip->k0;
	sip->v3 = 0x7465646279746573 ^ sip->k1;

	sip->last_block = 0;
	sip->total_length = 0;

	sip->is_initialized = true;
}

u64 rotate_left64(u64 x, u64 k) {
	static u64 const n = 64;
	u64 s = k & (n-1);
	return (x<<s) | (x>>(n-s));
}

void sip_compress(SipHashContext *sip) {
	sip->v0 += sip->v1;
	sip->v1 =  rotate_left64(sip->v1, 13);
	sip->v1 ^= sip->v0;
	sip->v0 =  rotate_left64(sip->v0, 32);
	sip->v2 += sip->v3;
	sip->v3 =  rotate_left64(sip->v3, 16);
	sip->v3 ^= sip->v2;
	sip->v0 += sip->v3;
	sip->v3 =  rotate_left64(sip->v3, 21);
	sip->v3 ^= sip->v0;
	sip->v2 += sip->v1;
	sip->v1 =  rotate_left64(sip->v1, 17);
	sip->v1 ^= sip->v2;
	sip->v2 =  rotate_left64(sip->v2, 32);
}

void sip_block(SipHashContext *sip, void const *ptr, isize len) {
	u8 const *data = cast(u8 const *)ptr;
	while (len >= SIP_BLOCK_SIZE) {
		u64 m = 0;
		gb_memcopy(&m, data, 8);

		sip->v3 ^= m;

		for (isize i = 0; i < sip->c_rounds; i++) {
			sip_compress(sip);
		}

		sip->v0 ^= m;

		data += SIP_BLOCK_SIZE;
		len -= SIP_BLOCK_SIZE;
	}
}

gb_internal void sip_hash_update(SipHashContext *sip, void const *ptr, isize len) {
	GB_ASSERT(sip->is_initialized);
	if (len == 0) {
		return;
	}

	u8 const *data = cast(u8 const *)ptr;
	sip->total_length += len;
	if (sip->last_block > 0) {
		isize n = gb_min(SIP_BLOCK_SIZE - sip->last_block, len);
		gb_memcopy(sip->buf + sip->last_block, data, n);
		sip->last_block += n;
		if (sip->last_block == SIP_BLOCK_SIZE) {
			sip_block(sip, sip->buf, SIP_BLOCK_SIZE);
			sip->last_block = 0;
		}
		data += n;
		len -= n;
	}

	if (len >= SIP_BLOCK_SIZE) {
		isize n = len & ~(SIP_BLOCK_SIZE-1);
		sip_block(sip, data, n);
		data += n;
		len -= n;
	}
	if (len > 0) {
		isize n = gb_min(SIP_BLOCK_SIZE, len);
		gb_memcopy(sip->buf, data, n);
		sip->last_block = n;
	}
}

gb_internal void sip_hash_last_block(SipHashContext *sip) {
	GB_ASSERT(sip->is_initialized);

	u8 tmp[SIP_BLOCK_SIZE] = {};
	gb_memcopy(tmp, sip->buf, gb_min(sip->last_block, SIP_BLOCK_SIZE));
	tmp[7] = u8(sip->total_length & 0xff);
	sip_block(sip, tmp, SIP_BLOCK_SIZE);
}

gb_internal u64 sip_hash_output(SipHashContext *sip) {
	for (isize i = 0; i < sip->d_rounds; i++) {
		sip_compress(sip);
	}
	return sip->v0 ^ sip->v1 ^ sip->v2 ^ sip->v3;
}

gb_internal u64 typeid_hash_context_fini(SipHashContext *sip) {
	sip_hash_last_block(sip);
	sip->v2 ^= 0xff;
	u64 res = sip_hash_output(sip);
	*sip = {};
	return res != 0 ? res : 1;
}

gb_internal void sip_hash128_init(SipHashContext *sip) {
	sip_hash_init(sip);
	sip->v1 ^= 0xee;
}

gb_internal void sip_hash128_fini(SipHashContext *sip, u64 out[2]) {
	sip_hash_last_block(sip);
	sip->v2 ^= 0xee;
	out[0] = sip_hash_output(sip);
	sip->v1 ^= 0xdd;
	out[1] = sip_hash_output(sip);
	*sip = {};
}



struct TypeWriter {
	TypeWriterProc *  proc;
	void *            user_data;
	SipHashContext    hash_ctx;
	bool              has_local_type;
};

bool type_writer_append(TypeWriter *w, void const *ptr, isize len) {
	return w->proc(w, ptr, len);
}

bool type_writer_appendb(TypeWriter *w, char b) {
	return w->proc(w, &b, 1);
}

bool type_writer_appendc(TypeWriter *w, char const *str) {
	isize len = gb_strlen(str);
	return w->proc(w, str, len);
}

bool type_writer_append_fmt(TypeWriter *w, char const *fmt, ...) {
	va_list va;
	char *str;
	va_start(va, fmt);
	str = gb_bprintf_va(fmt, va);
	va_end(va);

	return type_writer_appendc(w, str);
}



TYPE_WRITER_PROC(type_writer_string_writer_proc) {
	gbString *s = cast(gbString *)&w->user_data;
	if (gb_string_available_space(*s) < len) {
		*s = gb_string_make_space_for(*s, gb_max(len, gb_string_length(*s)));
	}
	*s = gb_string_append_length(*s, ptr, len);
	return true;
}

void type_writer_make_string(TypeWriter *w, gbAllocator allocator) {
	w->user_data = gb_string_make(allocator, "");
	w->proc = type_writer_string_writer_proc;
}

void type_writer_destroy_string(TypeWriter *w) {
	gb_string_free(cast(gbString)w->user_data);
}


TYPE_WRITER_PROC(type_writer_hasher_writer_proc) {
	sip_hash_update(cast(SipHashContext *)w->user_data, ptr, len);
	return true;
}

void type_writer_make_hasher(TypeWriter *w, SipHashContext *ctx) {
	sip_hash_init(ctx);
	w->user_data = ctx;
	w->proc = type_writer_hasher_writer_proc;
}




gb_internal void write_literal_name(TypeWriter *w, DeclInfo *decl);

gb_internal void write_canonical_params(TypeWriter *w, Type *params) {
	type_writer_appendc(w, "(");
	defer (type_writer_appendc(w, ")"));

	if (params == nullptr) {
		return;
	}
	GB_ASSERT(params->kind == Type_Tuple);
	for_array(i, params->Tuple.variables) {
		Entity *v = params->Tuple.variables[i];
		if (i > 0) {
			type_writer_appendc(w, CANONICAL_PARAM_SEPARATOR);
		}
		type_writer_append(w, v->token.string.text, v->token.string.len);
		type_writer_appendc(w, CANONICAL_TYPE_SEPARATOR);

		switch (v->kind) {
		case Entity_Variable:
			if (v->flags&EntityFlag_CVarArg) {
				type_writer_appendc(w, CANONICAL_PARAM_C_VARARG);
			}
			if (v->flags&EntityFlag_Ellipsis) {
				Type *slice = base_type(v->type);
				type_writer_appendc(w, CANONICAL_PARAM_VARARG);
				GB_ASSERT(v->type->kind == Type_Slice);
				write_type_to_canonical_string(w, slice->Slice.elem);
			} else {
				write_type_to_canonical_string(w, v->type);
			}
			if (is_in_doc_writer()) {
				// NOTE(bill): This just exists to make sure the entities default values exist when
				// writing to the odin doc format
				Ast *expr = v->Variable.init_expr;
				if (expr == nullptr) {
					expr = v->Variable.param_value.original_ast_expr;
				}
				if (expr != nullptr) {
					type_writer_appendc(w, "=");
					gbString s = write_expr_to_string( // Minor leak
						gb_string_make(temporary_allocator(), ""),
						expr,
						build_context.cmd_doc_flags & CmdDocFlag_Short
					);
					type_writer_append(w, s, gb_string_length(s));
				}
			}
			break;
		case Entity_TypeName:
			type_writer_appendc(w, CANONICAL_PARAM_TYPEID);
			write_type_to_canonical_string(w, v->type);
			break;
		case Entity_Constant:
			type_writer_appendc(w, CANONICAL_PARAM_CONST);
			write_canonical_exact_value(w, v->Constant.value);
			break;
		default:
			GB_PANIC("TODO(bill): handle non type/const parapoly parameter values");
			break;
		}
	}
	return;
}

gb_internal void write_canonical_exact_value(TypeWriter *w, ExactValue const &v);

gb_internal void write_canonical_constant_expr(TypeWriter *w, Ast *expr) {
	if (expr->tav.mode == Addressing_Constant) {
		write_canonical_exact_value(w, expr->tav.value());
		return;
	}
	gbString s = write_expr_to_string(gb_string_make(heap_allocator(), ""), expr, false);
	type_writer_append(w, s, gb_string_length(s));
	gb_string_free(s);
}

gb_internal void write_canonical_exact_value(TypeWriter *w, ExactValue const &v) {
	if (v.kind == ExactValue_Procedure) {
		Ast *expr = unparen_expr(v.value_procedure);
		if (Entity *proc = strip_entity_wrapping(expr)) {
			write_canonical_entity_name(w, proc);
			return;
		}
		if (expr->kind == Ast_ProcLit) {
			write_literal_name(w, expr->ProcLit.decl);
			return;
		}
	}
	if (v.kind == ExactValue_Compound && v.value_compound != nullptr && v.value_compound->kind == Ast_CompoundLit) {
		ast_node(cl, CompoundLit, v.value_compound);
		type_writer_appendb(w, '{');
		for_array(i, cl->elems) {
			if (i > 0) {
				type_writer_appendc(w, CANONICAL_FIELD_SEPARATOR);
			}
			Ast *elem = cl->elems[i];
			if (elem->kind == Ast_FieldValue) {
				Ast *field = elem->FieldValue.field;
				if (field->kind == Ast_Ident) {
					type_writer_append(w, field->Ident.token.string.text, field->Ident.token.string.len);
				} else if (is_ast_range(field)) {
					write_canonical_constant_expr(w, field->BinaryExpr.left);
					type_writer_append(w, field->BinaryExpr.op.string.text, field->BinaryExpr.op.string.len);
					write_canonical_constant_expr(w, field->BinaryExpr.right);
				} else {
					write_canonical_constant_expr(w, field);
				}
				type_writer_appendc(w, "=");
				elem = elem->FieldValue.value;
			}
			write_canonical_constant_expr(w, elem);
		}
		type_writer_appendb(w, '}');
		return;
	}
	if (v.kind == ExactValue_Variant && v.value_variant != nullptr) {
		Ast *expr = v.value_variant;
		bool is_self = expr->tav.value().kind == ExactValue_Variant && expr->tav.value().value_variant == expr;
		if (expr->tav.mode == Addressing_Constant && !is_self) {
			write_type_to_canonical_string(w, expr->tav.type);
			type_writer_appendc(w, "=");
			write_canonical_exact_value(w, expr->tav.value());
			return;
		}
	}
	if (v.kind == ExactValue_Typeid) {
		write_type_to_canonical_string(w, v.value_typeid);
		return;
	}
	gbString s = exact_value_to_string(v, 1<<16);
	isize len = gb_string_length(s);
	isize start = 0;
	for (isize i = 0; i < len; i++) {
		if (s[i] == '@') {
			type_writer_append(w, s+start, i-start);
			type_writer_appendc(w, "\\x40");
			start = i+1;
		}
	}
	type_writer_append(w, s+start, len-start);
	gb_string_free(s);
}

gb_internal u64 type_hash_canonical_type(Type *type) {
	if (type == nullptr) {
		return 0;
	}
	u64 prev_hash = type->canonical_hash.load(std::memory_order_relaxed);
	if (prev_hash != 0) {
		return prev_hash;
	}

	TypeObserver *prev_type_observer = type_observer;
	type_observer = nullptr;
	defer (type_observer = prev_type_observer);

	// NOTE(tf2spi): Unwrap type aliases similar to are_types_identical*
	Type *type_unaliased = type;
	if (type->kind == Type_Named) {
		Entity *e = type->Named.type_name;
		if (e->TypeName.is_type_alias) {
			type_unaliased = type->Named.base;
		}
	}
	TypeWriter w = {};
	type_writer_make_hasher(&w, &w.hash_ctx);
	write_type_to_canonical_string(&w, type_unaliased);
	u64 hash = typeid_hash_context_fini(&w.hash_ctx);
	if (build_context.webkit_switch_workaround) {
		// Clear the top bit so every `typeid` is in [1, 2^63). A `switch` over a
		// typeid (e.g. a type switch over `any` in core:fmt) then has a case-value
		// span < 2^63. WebKit's B3/OMG wasm JIT computes a switch's value range as
		// a signed i64 (max - min); a span >= 2^63 overflows and makes it build a
		// pathologically-sized jump table, OOM-crashing the tab.
		// WebKit bug: https://bugs.webkit.org/show_bug.cgi?id=317022
		// Odin issue/PR: https://github.com/odin-lang/Odin/issues/6810
		hash &= 0x7fffffffffffffffull;
		hash = hash ? hash : 1;
	}

	type->canonical_hash.store(hash, std::memory_order_relaxed);

	return hash;
}

gb_internal String type_to_canonical_string(gbAllocator allocator, Type *type, bool *has_local_type) {
	TypeWriter w = {};
	type_writer_make_string(&w, allocator);
	write_type_to_canonical_string(&w, type);
	if (has_local_type != nullptr) {
		*has_local_type = w.has_local_type;
	}

	gbString s = cast(gbString)w.user_data;
	return make_string(cast(u8 const *)s, gb_string_length(s));
}

gb_internal gbString temp_canonical_string(Type *type) {
	TypeWriter w = {};
	type_writer_make_string(&w, temporary_allocator());
	write_type_to_canonical_string(&w, type);

	return cast(gbString)w.user_data;
}

gb_internal gbString string_canonical_entity_name(gbAllocator allocator, Entity *e) {
	TypeWriter w = {};
	type_writer_make_string(&w, allocator);
	write_canonical_entity_name(&w, e);
	return cast(gbString)w.user_data;
}



gb_internal DeclInfo *enclosing_proc_decl(DeclInfo *decl) {
	// A default argument is checked in the caller's context.
	// Its owner is the signature.
	Type *sig = decl->proc->enclosing_signature;
	if (sig != nullptr && sig->Proc.scope != nullptr && sig->Proc.scope->procedure_entity != nullptr) {
		return sig->Proc.scope->procedure_entity->decl_info;
	}

	for (DeclInfo *d = decl->parent; d != nullptr; d = d->parent) {
		if (d->proc_lit != nullptr) {
			return d;
		}
	}
	return nullptr;
}

gb_internal void write_canonical_parent_prefix(TypeWriter *w, Entity *e);

gb_internal void write_canonical_proc_prefix(TypeWriter *w, DeclInfo *decl) {
	Entity *e = decl->entity.load();
	if (e == nullptr || e->Procedure.is_anonymous) {
		write_literal_name(w, decl);
		type_writer_appendc(w, CANONICAL_NAME_SEPARATOR);
	} else {
		write_canonical_parent_prefix(w, e);
	}
}

gb_internal void write_literal_name(TypeWriter *w, DeclInfo *decl) {
	Ast *lit = decl->proc_lit;

	AstFile *file = lit->file();

	Ast *owner = lit->ProcLit.literal_owner;
	if (owner != nullptr) {
		String name = owner->Ident.token.string;
		type_writer_append(w, name.text, name.len);
		type_writer_appendc(w, CANONICAL_NAME_SEPARATOR);
	} else if (DeclInfo *parent = enclosing_proc_decl(decl)) {
		write_canonical_proc_prefix(w, parent);
	}

	String name = filename_without_directory(file->fullpath);
	type_writer_append_fmt(w, CANONICAL_ANON_PREFIX "-%.*s:%.*s:%d", LIT(file->pkg->name), LIT(name), lit->ProcLit.literal_index);

	Type *sig = decl->proc->enclosing_signature;
	if (sig != nullptr) {
		type_writer_appendc(w, "$default");
		if (sig->Proc.is_poly_specialized) {
			type_writer_append_fmt(w, "-%llx", cast(unsigned long long)type_hash_canonical_type(sig));
		}
	}
}

gb_internal void write_canonical_parent_prefix(TypeWriter *w, Entity *e) {
	GB_ASSERT(e != nullptr);
	if (e->kind == Entity_Procedure || e->kind == Entity_AsmTemplate ||
	    e->kind == Entity_TypeName  || e->kind == Entity_Variable) {
		InternedString interned = entity_interned_name(e);
		if (DeclInfo *parent = e->parent_proc_decl.load(std::memory_order_relaxed)) {
			write_canonical_proc_prefix(w, parent);
		} else if (e->pkg && (scope_lookup_current(e->pkg->scope, interned) == e)) {
			type_writer_append(w, e->pkg->name.text, e->pkg->name.len);
			if (e->pkg->name == "llvm") {
				type_writer_appendc(w, "$");
			}
			type_writer_appendc(w, CANONICAL_NAME_SEPARATOR);
		} else {
			String file_name = filename_without_directory(e->file->fullpath);
			type_writer_append(w, e->pkg->name.text, e->pkg->name.len);
			if (e->pkg->name == "llvm") {
				type_writer_appendc(w, "$");
			}
			type_writer_append_fmt(w, CANONICAL_NAME_SEPARATOR "%.*s" CANONICAL_NAME_SEPARATOR, LIT(file_name));
		}
	} else {
		GB_PANIC("TODO(bill): handle entity kind: %d", e->kind);
	}

	type_writer_append(w, e->token.string.text, e->token.string.len);

	if (is_type_polymorphic_or_specialized_proc(proc_entity_full_type(e))) {
		type_writer_appendc(w, CANONICAL_TYPE_SEPARATOR);
		write_type_to_canonical_string(w, proc_entity_full_type(e));
	}

	// Same-named nested procedures in sibling scopes each start numbering at 1.
	if (e->scope->index > 0) {
		type_writer_append_fmt(w, CANONICAL_NAME_SEPARATOR "$%d", e->scope->index);
	}
	type_writer_appendc(w, CANONICAL_NAME_SEPARATOR);

	return;
}

gb_internal void write_canonical_entity_name(TypeWriter *w, Entity *e) {
	GB_ASSERT(e != nullptr);

	if (e->kind == Entity_Procedure && e->Procedure.is_anonymous) {
		write_literal_name(w, e->decl_info);
		return;
	}

	if (e->token.string == "_") {
		GB_PANIC("_ string");
	}
	if (e->token.string.len == 0) {
		GB_PANIC("empty string");
	}

	if (e->kind == Entity_Variable) {
		bool is_foreign = e->Variable.is_foreign;
		bool is_export  = e->Variable.is_export;
		if (e->Variable.link_name.len > 0) {
			type_writer_append(w, e->Variable.link_name.text, e->Variable.link_name.len);
			return;
		} else if (is_foreign || is_export) {
			type_writer_append(w, e->token.string.text, e->token.string.len);
			return;
		}
	} else if (e->kind == Entity_Procedure && e->Procedure.link_name.len > 0) {
		type_writer_append(w, e->Procedure.link_name.text, e->Procedure.link_name.len);
		return;
	} else if (e->kind == Entity_Procedure && e->Procedure.is_export) {
		type_writer_append(w, e->token.string.text, e->token.string.len);
		return;
	}

	bool write_scope_index_suffix = false;

	if (e->scope->flags & (ScopeFlag_Builtin)) {
		goto write_base_name;
	} else if ((e->scope->flags & (ScopeFlag_File | ScopeFlag_Pkg)) == 0 ||
	           e->flags & EntityFlag_NotExported) {
		Scope *s = e->scope;

		while ((s->flags & (ScopeFlag_Proc|ScopeFlag_File)) == 0 && s->decl_info == nullptr) {
			if (s->parent == nullptr) {
				break;
			}
			s = s->parent;
		}

		if (s->decl_info != nullptr && s->decl_info->proc_lit != nullptr) {
			write_canonical_proc_prefix(w, s->decl_info);

			if (e->scope->index > 0) {
				write_scope_index_suffix = true;
			}

			goto write_base_name;
		} else if ((s->flags & ScopeFlag_File) && s->file != nullptr) {
			String file_name = filename_without_directory(s->file->fullpath);
			type_writer_append(w, e->pkg->name.text, e->pkg->name.len);
			if (e->pkg->name == "llvm") {
				type_writer_appendc(w, "$");
			}
			type_writer_appendc(w, gb_bprintf(CANONICAL_NAME_SEPARATOR "[%.*s]" CANONICAL_NAME_SEPARATOR, LIT(file_name)));
			goto write_base_name;
		} else if (s->flags & (ScopeFlag_Builtin)) {
			goto write_base_name;
		}

		if (e->kind == Entity_TypeName) {
			goto write_base_name;
		}

		gb_printf_err("%s WEIRD ENTITY TYPE %s %u %p\n", token_pos_to_string(e->token.pos), type_to_string(e->type), s->flags.load(), s->decl_info);

		auto const print_scope_flags = [](Scope *s) {
			if (s->flags & ScopeFlag_Pkg)             gb_printf_err("Pkg ");
			if (s->flags & ScopeFlag_Builtin)         gb_printf_err("Builtin ");
			if (s->flags & ScopeFlag_Global)          gb_printf_err("Global ");
			if (s->flags & ScopeFlag_File)            gb_printf_err("File ");
			if (s->flags & ScopeFlag_Init)            gb_printf_err("Init ");
			if (s->flags & ScopeFlag_Proc)            gb_printf_err("Proc ");
			if (s->flags & ScopeFlag_Type)            gb_printf_err("Type ");
			if (s->flags & ScopeFlag_HasBeenImported) gb_printf_err("HasBeenImported ");
			if (s->flags & ScopeFlag_ContextDefined)  gb_printf_err("ContextDefined ");
			gb_printf_err("\n");
		};

		print_scope_flags(s);
		GB_PANIC("weird entity %.*s (%.*s)", LIT(e->token.string), LIT(entity_strings[e->kind]));
	}
	if (e->pkg != nullptr) {
		type_writer_append(w, e->pkg->name.text, e->pkg->name.len);
		type_writer_appendc(w, CANONICAL_NAME_SEPARATOR);
	}

write_base_name:

	switch (e->kind) {
	case Entity_TypeName:
		{

			Type *params = nullptr;
			Entity *parent = type_get_polymorphic_parent(e->type, &params);
			if (parent && (e->token.string == parent->token.string)) {
				// Check for `distinct` forms
				type_writer_append(w, parent->token.string.text, parent->token.string.len);
				write_canonical_params(w, params);
			} else if (parent && string_starts_with(e->token.string, parent->token.string) &&
			                     string_contains_char(e->token.string, '(')) {
				// Check for named specialization forms
				type_writer_append(w, parent->token.string.text, parent->token.string.len);
				write_canonical_params(w, params);
			} else {
				type_writer_append(w, e->token.string.text, e->token.string.len);
			}
		}
		break;

	case Entity_Constant:
		// For debug symbols only
		/*fallthrough*/
	case Entity_Procedure:
	case Entity_AsmTemplate:
	case Entity_Variable:
		type_writer_append(w, e->token.string.text, e->token.string.len);
		if (is_type_polymorphic_or_specialized_proc(proc_entity_full_type(e))) {
			type_writer_appendc(w, CANONICAL_TYPE_SEPARATOR);
			write_type_to_canonical_string(w, proc_entity_full_type(e));
		}
		break;

	default:
		GB_PANIC("TODO(bill): entity kind %d", e->kind);
		break;
	}

	if (write_scope_index_suffix) {
		GB_ASSERT(e != nullptr && e->scope != nullptr);
		type_writer_append_fmt(w, CANONICAL_NAME_SEPARATOR "$%d", e->scope->index);
	}

	return;
}


// NOTE(bill): This exists so that we deterministically hash a type by serializing it to a canonical string
gb_internal void write_type_to_canonical_string(TypeWriter *w, Type *type) {
	if (type == nullptr) {
		type_writer_appendc(w, CANONICAL_NONE_TYPE); // none/void type
		return;
	}

	// type = default_type(type);
	// GB_ASSERT(!is_type_untyped(type));

	switch (type->kind) {
	case Type_Basic:
		type_writer_append(w, type->Basic.name.text, type->Basic.name.len);
		return;
	case Type_Pointer:
		type_writer_appendb(w, '^');
		write_type_to_canonical_string(w, type->Pointer.elem);
		return;
	case Type_MultiPointer:
		type_writer_appendc(w, "[^]");
		write_type_to_canonical_string(w, type->Pointer.elem);
		return;
	case Type_SoaPointer:
		type_writer_appendc(w, "#soa^");
		write_type_to_canonical_string(w, type->Pointer.elem);
		return;
	case Type_EnumeratedArray:
		if (type->EnumeratedArray.is_sparse) {
			type_writer_appendc(w, "#sparse");
		}
		type_writer_appendb(w, '[');
		write_type_to_canonical_string(w, type->EnumeratedArray.index);
		type_writer_appendb(w, ']');
		write_type_to_canonical_string(w, type->EnumeratedArray.elem);
		return;
	case Type_Array:
		type_writer_append_fmt(w, "[%lld]", cast(long long)type->Array.count);
		write_type_to_canonical_string(w, type->Array.elem);
		return;
	case Type_Slice:
		type_writer_appendc(w, "[]");
		write_type_to_canonical_string(w, type->Array.elem);
		return;
	case Type_DynamicArray:
		type_writer_appendc(w, "[dynamic]");
		write_type_to_canonical_string(w, type->DynamicArray.elem);
		return;
	case Type_FixedCapacityDynamicArray:
		type_writer_append_fmt(w, "[dynamic;%lld]", cast(long long)type->FixedCapacityDynamicArray.capacity);
		write_type_to_canonical_string(w, type->FixedCapacityDynamicArray.elem);
		return;
	case Type_SimdVector:
		type_writer_append_fmt(w, "#simd[%lld]", cast(long long)type->SimdVector.count);
		write_type_to_canonical_string(w, type->SimdVector.elem);
		return;
	case Type_Matrix:
		if (type->Matrix.is_row_major) {
			type_writer_appendc(w, "#row_major ");
		}
		type_writer_append_fmt(w, "matrix[%lld, %lld]", cast(long long)type->Matrix.row_count, cast(long long)type->Matrix.column_count);
		write_type_to_canonical_string(w, type->Matrix.elem);
		return;
	case Type_Map:
		type_writer_appendc(w, "map[");
		write_type_to_canonical_string(w, type->Map.key);
		type_writer_appendc(w, "]");
		write_type_to_canonical_string(w, type->Map.value);
		return;

	case Type_Enum:
		type_writer_appendc(w, "enum");
		if (type->Enum.base_type != nullptr) {
			type_writer_appendb(w, ' ');
			write_type_to_canonical_string(w, type->Enum.base_type);
			type_writer_appendb(w, ' ');
		}
		type_writer_appendb(w, '{');
		for_array(i, type->Enum.fields) {
			Entity *f = type->Enum.fields[i];
			GB_ASSERT(f->kind == Entity_Constant);
			if (i > 0) {
				type_writer_appendc(w, CANONICAL_FIELD_SEPARATOR);
			}
			type_writer_append(w, f->token.string.text, f->token.string.len);
			type_writer_appendc(w, "=");

			gbString s = exact_value_to_string(f->Constant.value, 1<<16);
			type_writer_append(w, s, gb_string_length(s));
			gb_string_free(s);
		}
		type_writer_appendb(w, '}');
		return;
	case Type_BitSet:
		type_writer_appendc(w, "bit_set[");
		if (type->BitSet.elem == nullptr) {
			type_writer_appendc(w, CANONICAL_NONE_TYPE);
		} else if (is_type_enum(type->BitSet.elem)) {
			write_type_to_canonical_string(w, type->BitSet.elem);
		} else {
			type_writer_append_fmt(w, "%lld", type->BitSet.lower);
			type_writer_append_fmt(w, CANONICAL_RANGE_OPERATOR);
			write_type_to_canonical_string(w, type->BitSet.elem);
			type_writer_append_fmt(w, "(%lld)", type->BitSet.upper);
		}
		if (type->BitSet.underlying != nullptr) {
			type_writer_appendc(w, ";");
			write_type_to_canonical_string(w, type->BitSet.underlying);
		}
		type_writer_appendc(w, "]");
		return;

	case Type_Union:
		type_writer_appendc(w, "union");

		if (is_in_doc_writer() && type->Union.polymorphic_params) {
			write_canonical_params(w, type->Union.polymorphic_params);
		}

		switch (type->Union.kind) {
		case UnionType_no_nil:     type_writer_appendc(w, "#no_nil");     break;
		case UnionType_shared_nil: type_writer_appendc(w, "#shared_nil"); break;
		}
		if (type->Union.custom_align != 0) {
			type_writer_append_fmt(w, "#align(%lld)", cast(long long)type->Union.custom_align);
		}
		type_writer_appendc(w, "{");
		for_array(i, type->Union.variants) {
			Type *t = type->Union.variants[i];
			if (i > 0) type_writer_appendc(w, CANONICAL_FIELD_SEPARATOR);
			write_type_to_canonical_string(w, t);
		}
		type_writer_appendc(w, "}");
		return;
	case Type_Struct:
		if (type->Struct.soa_kind != StructSoa_None) {
			switch (type->Struct.soa_kind) {
			case StructSoa_Fixed:   type_writer_append_fmt(w, "#soa[%lld]", cast(long long)type->Struct.soa_count); break;
			case StructSoa_Slice:   type_writer_appendc(w,    "#soa[]");                                    break;
			case StructSoa_Dynamic: type_writer_appendc(w,    "#soa[dynamic]");                             break;
			case StructSoa_FixedCapacityDynamic: type_writer_append_fmt(w, "#soa[dynamic; %lld]", cast(long long)type->Struct.soa_count); break;
			default: GB_PANIC("Unknown StructSoaKind"); break;
			}
			return write_type_to_canonical_string(w, type->Struct.soa_elem);
		}

		type_writer_appendc(w, "struct");

		if (is_in_doc_writer() && type->Struct.polymorphic_params) {
			write_canonical_params(w, type->Struct.polymorphic_params);
		}

		if (type->Struct.is_packed)      type_writer_appendc(w, "#packed");
		if (type->Struct.is_raw_union)   type_writer_appendc(w, "#raw_union");
		if (type->Struct.is_all_or_none) type_writer_appendc(w, "#all_or_none");
		if (type->Struct.custom_min_field_align != 0) type_writer_append_fmt(w, "#min_field_align(%lld)", cast(long long)type->Struct.custom_min_field_align);
		if (type->Struct.custom_max_field_align != 0) type_writer_append_fmt(w, "#max_field_align(%lld)", cast(long long)type->Struct.custom_max_field_align);
		if (type->Struct.custom_align != 0)           type_writer_append_fmt(w, "#align(%lld)",           cast(long long)type->Struct.custom_align);
		type_writer_appendb(w, '{');
		for_array(i, type->Struct.fields) {
			Entity *f = type->Struct.fields[i];
			GB_ASSERT(f->kind == Entity_Variable);
			if (i > 0) {
				type_writer_appendc(w, CANONICAL_FIELD_SEPARATOR);
			}

			if (f->flags & EntityFlags_IsSubtype) {
				type_writer_appendc(w, "#subtype ");
			}

			if (f->flags & EntityFlag_Using) {
				type_writer_appendc(w, "using ");
			}
			if (f->flags & EntityFlag_SoaSplit) {
				type_writer_appendc(w, "#soa_split ");
			}
			type_writer_append(w, f->token.string.text, f->token.string.len);
			type_writer_appendc(w, CANONICAL_TYPE_SEPARATOR);
			write_type_to_canonical_string(w, f->type);
			String tag = {};
			if (type->Struct.tags != nullptr) {
				tag = type->Struct.tags[i];
			}
			if (tag.len != 0) {
				String s = quote_to_ascii(heap_allocator(), tag);
				type_writer_append(w, s.text, s.len);
				gb_free(heap_allocator(), s.text);
			}
		}
		type_writer_appendb(w, '}');
		return;

	case Type_BitField:
		type_writer_appendc(w, "bit_field");
		write_type_to_canonical_string(w, type->BitField.backing_type);
		type_writer_appendc(w, " {");
		for (isize i = 0; i < type->BitField.fields.count; i++) {
			Entity *f = type->BitField.fields[i];
			if (i > 0) {
				type_writer_appendc(w, CANONICAL_FIELD_SEPARATOR);
			}
			type_writer_append(w, f->token.string.text, f->token.string.len);
			type_writer_appendc(w, CANONICAL_TYPE_SEPARATOR);
			write_type_to_canonical_string(w, f->type);
			type_writer_appendc(w, CANONICAL_BIT_FIELD_SEPARATOR);
			type_writer_append_fmt(w, "%u", type->BitField.bit_sizes[i]);
			String tag = {};
			if (type->BitField.tags != nullptr) {
				tag = type->BitField.tags[i];
			}
			if (tag.len != 0) {
				String s = quote_to_ascii(heap_allocator(), tag);
				type_writer_append(w, s.text, s.len);
				gb_free(heap_allocator(), s.text);
			}
		}
		type_writer_appendc(w, " }");
		return;

	case Type_Proc:
		type_writer_appendc(w, "proc");
		if (default_calling_convention() != type->Proc.calling_convention) {
			type_writer_appendc(w, "\"");
			type_writer_appendc(w, proc_calling_convention_strings[type->Proc.calling_convention]);
			type_writer_appendc(w, "\"");
		}

		write_canonical_params(w, type->Proc.params);
		if (type->Proc.result_count > 0) {
			type_writer_appendc(w, "->");
			write_canonical_params(w, type->Proc.results);
		}
		if (type->Proc.diverging) {
			type_writer_appendc(w, "!");
		}
		if (type->Proc.optional_ok) {
			type_writer_appendc(w, "#optional_ok");
		}
		return;

	case Type_Generic:
		if (is_in_doc_writer()) {
			type_writer_appendc(w, "$");
			type_writer_append(w, type->Generic.name.text, type->Generic.name.len);
			type_writer_append_fmt(w, "-%lld", cast(long long)type->Generic.id);
			if (type->Generic.specialized) {
				type_writer_appendc(w, "/");
				write_type_to_canonical_string(w, type->Generic.specialized);
			}
		} else if (type->Generic.specialized) {
			// If we have a specialized type, use that instead of panicking
			write_type_to_canonical_string(w, type->Generic.specialized);
		} else {
			// For unspecialized generics, use a generic placeholder string
			type_writer_appendc(w, "rawptr");
		}
		return;

	case Type_Named:
		if (type->Named.type_name != nullptr) {
			Entity *e = type->Named.type_name;
			if (e->parent_proc_decl.load(std::memory_order_relaxed) != nullptr) {
				w->has_local_type = true;
			}
			write_canonical_entity_name(w, e);
		} else {
			type_writer_append(w, type->Named.name.text, type->Named.name.len);
		}
		return;

	case Type_Tuple:
		type_writer_appendc(w, "params");
		write_canonical_params(w, type);
		return;
	default:
		GB_PANIC("unknown type kind %d %.*s", type->kind, LIT(type_strings[type->kind]));
		break;
	}

	return;
}
