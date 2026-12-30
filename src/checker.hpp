// checker.hpp

struct Type;
struct Entity;
struct Scope;
struct DeclInfo;
struct AstFile;
struct Checker;
struct CheckerInfo;
struct CheckerContext;

enum AddressingMode : u8;
struct TypeAndValue;

// ExprInfo stores information used for "untyped" expressions
struct ExprInfo {
	AddressingMode mode;
	bool is_lhs; // Debug info
	Type *         type;
	ExactValue     value;
};

gb_internal gb_inline ExprInfo *make_expr_info(AddressingMode mode, Type *type, ExactValue const &value, bool is_lhs) {
	ExprInfo *ei = gb_alloc_item(permanent_allocator(), ExprInfo);
	ei->mode   = mode;
	ei->type   = type;
	ei->value  = value;
	ei->is_lhs = is_lhs;
	return ei;
}




enum ExprKind {
	Expr_Expr,
	Expr_Stmt,
};

// Statements and Declarations
enum StmtFlag {
	Stmt_BreakAllowed       = 1<<0,
	Stmt_ContinueAllowed    = 1<<1,
	Stmt_FallthroughAllowed = 1<<2,

	Stmt_TypeSwitch = 1<<4,

	Stmt_CheckScopeDecls = 1<<5,
};

enum BuiltinProcPkg {
	BuiltinProcPkg_builtin,
	BuiltinProcPkg_intrinsics,
	BuiltinProcPkg_COUNT
};

String builtin_proc_pkg_name[BuiltinProcPkg_COUNT] = {
	str_lit("builtin"),
	str_lit("intrinsics"),
};

struct BuiltinProc {
	String   name;
	isize    arg_count;
	bool     variadic;
	ExprKind kind;
	BuiltinProcPkg pkg;
	bool diverging;
	bool ignore_results; // ignores require results handling
};


#include "checker_builtin_procs.hpp"


// Operand is used as an intermediate value whilst checking
// Operands store an addressing mode, the expression being evaluated,
// its type and node, and other specific information for certain
// addressing modes
// Its zero-value is a valid "invalid operand"
struct Operand {
	AddressingMode mode;
	Type *         type;
	ExactValue     value;
	Ast *      expr;
	BuiltinProcId  builtin_id;
	Entity *       proc_group;
	bool           deferred_untyped_arg; // untyped arg (`{...}`, `.Member`) whose type is resolved from a poly param later
};


struct BlockLabel {
	String   name;
	Ast *label; //  Ast_Label;
};

enum DeferredProcedureKind {
	DeferredProcedure_none,
	DeferredProcedure_in,
	DeferredProcedure_out,
	DeferredProcedure_in_out,

	DeferredProcedure_in_by_ptr,
	DeferredProcedure_out_by_ptr,
	DeferredProcedure_in_out_by_ptr,
};
struct DeferredProcedure {
	DeferredProcedureKind kind;
	Entity *entity;
};


enum InstrumentationFlag : i32 {
	Instrumentation_Enabled  = -1,
	Instrumentation_Default  = 0,
	Instrumentation_Disabled = +1,
};

struct AttributeContext {
	String  link_name;
	String  link_prefix;
	String  link_suffix;
	String  link_section;
	String  linkage;
	isize   init_expr_list_count;
	i64     align;
	String  thread_local_model;
	String  deprecated_message;
	String  warning_message;
	DeferredProcedure deferred_procedure;
	bool    is_export             : 1;
	bool    is_static             : 1;
	bool    require_results       : 1;
	bool    require_declaration   : 1;
	bool    has_disabled_proc     : 1;
	bool    disabled_proc         : 1;
	bool    test                  : 1;
	bool    init                  : 1;
	bool    fini                  : 1;
	bool    set_cold              : 1;
	bool    entry_point_only      : 1;
	bool    instrumentation_enter : 1;
	bool    instrumentation_exit  : 1;
	bool    no_sanitize_address   : 1;
	bool    no_sanitize_memory    : 1;
	bool    no_sanitize_thread    : 1;
	bool    rodata                : 1;
	bool    ignore_duplicates     : 1;
	u32 optimization_mode; // ProcedureOptimizationMode
	i64 foreign_import_priority_index;
	String extra_linker_flags;
	InstrumentationFlag no_instrumentation;

	String  objc_class;
	String  objc_name;
	String  objc_selector;
	Type *  objc_type;
	Type *  objc_superclass;
	Type *  objc_ivar;
	Entity *objc_context_provider;
	bool    objc_is_class_method;
	bool    objc_is_implementation;     // This struct or proc provides a class/method implementation, not a binding to an existing type.
	bool    objc_is_disabled_implement; // This means the method explicitly set @objc_implement to false so it won't be inferred from the class' attribute.

	String require_target_feature; // required by the target micro-architecture
	String enable_target_feature;  // will be enabled for the procedure only

	u64 fast_math_flags;

	u8     futex; // ProcedureFutex
	String futex_parameter;
	u8     synchronizes;        // OdinAtomicMemoryOrder, .Relaxed when it synchronizes nothing
	bool   synchronizes_shared; // only reads, as a shared lock does

	bool   raddbg_type_view;
	String raddbg_type_view_string;
};

gb_internal gb_inline AttributeContext make_attribute_context(String link_prefix, String link_suffix) {
	AttributeContext ac = {};
	ac.link_prefix = link_prefix;
	ac.link_suffix = link_suffix;
	return ac;
}

#define DECL_ATTRIBUTE_PROC(_name) bool _name(CheckerContext *c, Ast *elem, String name, Ast *value, AttributeContext *ac)
typedef DECL_ATTRIBUTE_PROC(DeclAttributeProc);

gb_internal void check_decl_attributes(CheckerContext *c, Array<Ast *> const &attributes, DeclAttributeProc *proc, AttributeContext *ac);

#include "name_canonicalization.hpp"

enum ProcCheckedState : u8 {
	ProcCheckedState_Unchecked,
	ProcCheckedState_InProgress,
	ProcCheckedState_Checked,

	ProcCheckedState_COUNT
};

char const *ProcCheckedState_strings[ProcCheckedState_COUNT] {
	"Unchecked",
	"In Progress",
	"Checked",
};

struct VariadicReuseData {
	Type *slice_type; // ..elem_type
	i64 max_count;
};

struct ProcDeclInfo {
	BlockingMutex next_mutex; // for `nested_to_check`

	Array<struct ProcInfo *> nested_to_check; // nested procedures to check once this body is checked
	Array<Entity *> asm_templates_to_check;   // the asm templates whose bodies are checked once this body is checked, see `check_asm_template_body_later`

	Type *  gen_proc_type; // Precalculated
	Entity *para_poly_original;
	Type *  enclosing_signature;
	std::atomic<struct ProcInfo *> gen_proc_info; // a specialization's body, queued for checking when it is first used
	struct ProcInfo *proc_info; // its body, once checked

	BlockingMutex                 proc_checked_mutex;
	std::atomic<ProcCheckedState> proc_checked_state;
	std::atomic<bool>             defer_use_checked;
	isize                         defer_used;

	i32               escape_index; // of its body, see `EscapeGraph`
	std::atomic<bool> escapes_analysed;
	Slice<struct EscapeFlow> escape_flows; // see `escape_call`

	Array<BlockLabel> labels;

	Array<VariadicReuseData> variadic_reuses;
	i64 variadic_reuse_max_bytes;
	i64 variadic_reuse_max_align;

	// NOTE(bill): this is to prevent a race condition since these procedure literals can be created anywhere at any time
	std::atomic<struct lbModule *> code_gen_module;
	std::atomic<String *>          local_proc_name; // the backend's name for a procedure declared in a procedure body
};

// DeclInfo is used to store information of certain declarations to allow for "any order" usage
struct DeclInfo {
	DeclInfo *    parent; // NOTE(bill): only used for procedure literals at the moment

	Scope *       scope;

	std::atomic<Entity *> entity;

	Ast *         decl_node;
	Ast *         type_expr;
	Ast *         init_expr;
	Array<Ast *>  attributes;
	Ast *         proc_lit; // Ast_ProcLit
	ProcDeclInfo *proc;     // set with `proc_lit`, see `init_decl_info_proc`

	bool              is_using;
	bool              foreign_require_results;
	std::atomic<bool> where_clauses_evaluated;

	i32 scope_index;

	CommentGroup *comment;
	CommentGroup *docs;

	RwMutex                 deps_mutex;
	PtrSet<Entity *>        deps;
	struct DeclFingerprint *fingerprint; // optional, protected by deps_mutex while checking

	RwMutex type_info_deps_mutex;
	TypeSet type_info_deps;
};

// ProcInfo stores the information needed for checking a procedure
struct ProcInfo {
	AstFile * file;
	Token     token;
	DeclInfo *decl;
	Type *    type; // Type_Procedure
	Ast *     body; // Ast_BlockStmt
	u64       tags;
	bool      generated_from_polymorphic;
	Ast *     poly_def_node;
	ProcInfo *poly_parent; // the instantiation whose body this was instantiated or declared in, see `error_out_instantiations`
};

struct CheckedCall {
	DeclInfo *caller;
	Entity *  callee;
};

struct CheckedAtomic {
	Ast *          call;
	DeclInfo *     decl;
	i32            id;    // BuiltinProcId, of an atomic or volatile intrinsic
	u8             futex; // ProcedureFutex, or of a call to a procedure with `@(futex=...)`
};

struct CheckedAddress {
	Ast *   node;     // `&x`, or what is sliced or iterated by reference
	Entity *location; // see `check_atomic_location`
};


enum LinkNameUseKind : u8 {
	LinkNameUse_ForeignProcedure,
	LinkNameUse_Procedure, // exported or with a link name
	LinkNameUse_Variable,  // foreign or exported
};

struct LinkNameUse {
	String          name;
	Entity *        entity;
	DeclInfo *      decl;
	LinkNameUseKind kind;
};


enum { DEFAULT_SCOPE_CAPACITY = 32 };


struct ScopeMapSlot {
	u32     hash;
	u32     _pad;
	Entity *value;
};

enum { SCOPE_MAP_MIN_CAP = 4 };

// NOTE(bill): Most scopes declare nothing; the table is only allocated on the first insert
struct ScopeMap {
	InternedString *keys;
	ScopeMapSlot *  slots;
	u32             count;
	u32             cap;
};

gb_internal gb_inline u32 scope_map_max_load(u32 cap) {
	return cap - (cap>>2); // 75%
}


gb_internal Entity *scope_map_insert_for_rehash(
	InternedString *keys, ScopeMapSlot *slots, u32 mask,
	InternedString key, u32 hash, Entity *value) {
	u32 pos = hash & mask;
	u32 dist = 0;

	for (;;) {
		ScopeMapSlot *s = &slots[pos];

		if (s->hash == 0) {
			keys[pos] = key;
			s->hash   = hash;
			s->value  = value;
			return nullptr;
		}

		u32 existing_dist = (pos - s->hash) & mask;

		if (dist > existing_dist) {
			auto    tmp_key   = keys[pos];
			u32     tmp_hash  = s->hash;
			Entity *tmp_value = s->value;

			keys[pos] = key;
			s->hash   = hash;
			s->value  = value;

			hash  = tmp_hash;
			value = tmp_value;
			key   = tmp_key;
			dist  = existing_dist;
		}

		dist += 1;
		pos = (pos+1) & mask;
	}
}

gb_internal gb_inline void scope_map_allocate_entries(u32 cap, InternedString **keys, ScopeMapSlot **slots) {
	Arena *arena = get_arena(ThreadArena_Permanent);
	isize size = (gb_size_of(InternedString) + gb_size_of(ScopeMapSlot)) * cap;
	u8 *data = cast(u8 *)arena_alloc(arena, size, 8);

	*keys  = cast(InternedString *)data;
	*slots = cast(ScopeMapSlot *)(*keys + cap);

	// *keys  = permanent_alloc_array<String>(cap);
	// *slots = permanent_alloc_array<ScopeMapSlot>(cap);
}


gb_internal void scope_map_grow(ScopeMap *m) {
	u32 new_cap = gb_max(m->cap << 1, cast(u32)SCOPE_MAP_MIN_CAP);
	u32 new_mask = new_cap - 1;

	InternedString *new_keys;
	ScopeMapSlot *  new_slots;
	scope_map_allocate_entries(new_cap, &new_keys, &new_slots);

	if (m->count > 0) {
		for (u32 i = 0; i < m->cap; i++) {
			if (m->slots[i].hash) {
				scope_map_insert_for_rehash(new_keys, new_slots, new_mask,
				                            m->keys[i], m->slots[i].hash, m->slots[i].value);
			}
		}
	}

	m->slots = new_slots;
	m->keys  = new_keys;
	m->cap   = new_cap;
}

gb_internal void scope_map_reserve(ScopeMap *m, isize capacity) {
	if (capacity <= 0) {
		return;
	}
	u32 new_cap = gb_max(next_pow2_u32(cast(u32)capacity), cast(u32)SCOPE_MAP_MIN_CAP);
	if (m->cap < new_cap) {
		scope_map_allocate_entries(new_cap, &m->keys, &m->slots);
		m->cap   = new_cap;
	}
}



gb_internal Entity *scope_map_insert(ScopeMap *m, InternedString key, u32 hash, Entity *value) {
	if (m->count >= scope_map_max_load(m->cap)) {
		scope_map_grow(m);
	}

	u32 mask = m->cap-1;
	u32 pos = hash & mask;
	u32 dist = 0;

	for (;;) {
		ScopeMapSlot *s = &m->slots[pos];

		if (s->hash == 0) {
			m->keys[pos] = key;
			s->hash  = hash;
			s->value = value;
			m->count += 1;
			return nullptr;
		}

		if (s->hash == hash && m->keys[pos] == key) {
			Entity *old = s->value;
			s->value = value;
			return old;
		}

		u32 existing_dist = (pos - s->hash) & mask;

		if (dist > existing_dist) {
			auto    tmp_key   = m->keys[pos];
			u32     tmp_hash  = s->hash;
			Entity *tmp_value = s->value;

			m->keys[pos] = key;
			s->hash      = hash;
			s->value     = value;

			key   = tmp_key;
			hash  = tmp_hash;
			value = tmp_value;
			dist  = existing_dist;
		}

		dist += 1;
		pos = (pos+1) & mask;
	}
}

gb_internal Entity *scope_map_get(ScopeMap *m, InternedString key, u32 hash) {
	if (m->count == 0) {
		return nullptr;
	}
	u32 mask = m->cap-1;
	u32 pos = hash & mask;
	u32 dist = 0;
	for (;;) {
		ScopeMapSlot *s = &m->slots[pos];
		u32 curr_hash = s->hash;
		if (curr_hash == 0) {
			return nullptr;
		}

		u32 existing_dist = (pos - curr_hash) & mask;
		if (dist > existing_dist) {
			return nullptr;
		}
		if (curr_hash == hash && m->keys[pos] == key) {
			return s->value;
		}

		dist += 1;
		pos = (pos + 1) & mask;
	}
}

// NOTE: the key must be present; never grows, so lookups that do not lock see either value
gb_internal void scope_map_replace(ScopeMap *m, InternedString key, u32 hash, Entity *value) {
	u32 mask = m->cap-1;
	for (u32 pos = hash & mask;; pos = (pos + 1) & mask) {
		ScopeMapSlot *s = &m->slots[pos];
		GB_ASSERT(s->hash != 0);
		if (s->hash == hash && m->keys[pos] == key) {
			s->value = value;
			return;
		}
	}
}

gb_internal void scope_map_clear(ScopeMap *m) {
	gb_memset(m->slots, 0, gb_size_of(*m->slots) * m->cap);
	m->count = 0;
}

// IMPORTANT NOTE: an iteration snapshots the table pointer and capacity when it is constructed,
// so that inserting into the map while iterating it cannot invalidate the iteration.
// `scope_map_insert` may grow the map - rehashing into a newly allocated table - at any time, and
// `begin`/`end` are both created before the loop body runs: without the snapshot, `end` would
// keep the capacity that `begin` saw while `operator++`/`operator*` read the reallocated table,
// walking past the end of it. An iteration therefore walks the table it began on: a slot written
// in place (an insert that does not rehash) is seen when the walk reaches it, while the entries
// written into a table that a rehash replaced are not.
struct ScopeMapIterator {
	ScopeMap const *map;
	ScopeMapSlot *  slots;
	u32             cap;
	u32             index;

	ScopeMapIterator &operator++() noexcept {
		for (;;) {
			++index;
			if (cap == index) {
				return *this;
			}
			ScopeMapSlot *s = slots+index;
			if (s->hash) {
				return *this;
			}
		}
	}

	bool operator==(ScopeMapIterator const &other) const noexcept {
		return this->map == other.map && this->slots == other.slots && this->index == other.index;
	}

	operator ScopeMapSlot *() const {
		return slots+index;
	}
};


gb_internal ScopeMapIterator end(ScopeMap &m) noexcept {
	return ScopeMapIterator{&m, m.slots, m.cap, m.cap};
}
gb_internal ScopeMapIterator const end(ScopeMap const &m) noexcept {
	return ScopeMapIterator{&m, m.slots, m.cap, m.cap};
}
gb_internal ScopeMapIterator begin(ScopeMap &m) noexcept {
	if (m.count == 0) {
		return end(m);
	}

	u32 index = 0;
	while (index < m.cap) {
		if (m.slots[index].hash) {
			break;
		}
		index++;
	}
	return ScopeMapIterator{&m, m.slots, m.cap, index};
}
gb_internal ScopeMapIterator const begin(ScopeMap const &m) noexcept {
	if (m.count == 0) {
		return end(m);
	}

	u32 index = 0;
	while (index < m.cap) {
		if (m.slots[index].hash) {
			break;
		}
		index++;
	}
	return ScopeMapIterator{&m, m.slots, m.cap, index};
}

enum ScopeFlag : u32 {
	ScopeFlag_Pkg     = 1<<1,
	ScopeFlag_Builtin = 1<<2,
	ScopeFlag_Global  = 1<<3,
	ScopeFlag_File    = 1<<4,
	ScopeFlag_Init    = 1<<5,
	ScopeFlag_Proc    = 1<<6,
	ScopeFlag_Type    = 1<<7,
	ScopeFlag_ProcSignature = 1<<8, // set on a procedure's scope whilst its signature is checked

	ScopeFlag_HasBeenImported = 1<<10, // This is only applicable to file scopes
	ScopeFlag_ReadOnly        = 1<<11, // file, package and universe scopes once every global is declared: read without locking

	ScopeFlag_ContextDefined = 1<<16,
};


struct Scope {
	Ast *         node;
	Scope *       parent;
	std::atomic<Scope *> next;
	std::atomic<Scope *> head_child;

	i32 index; // within a procedure

	RwMutex mutex;
	ScopeMap elements;
	PtrMap<u64, struct GlobalDeclSource *> *placeholders; // multi-map; names a global 'when' or 'foreign' block may declare, until all are resolved

	DeclInfo *decl_info;

	Futex            pending_using;
	std::atomic<i32> pending_using_owner;

	std::atomic<u32> flags;
	union {
		AstPackage *pkg;
		AstFile *   file;
		Entity *    procedure_entity;
	};
};




struct EntityGraphNode;
typedef PtrSet<EntityGraphNode *> EntityGraphNodeSet;

struct EntityGraphNode {
	Entity *entity; // Procedure, Variable, Constant

	Slice<EntityGraphNode *> pred;
	EntityGraphNodeSet       succ;
	isize index; // Index in array/queue
	isize dep_count;
};



struct ImportGraphNode;
typedef PtrSet<ImportGraphNode *> ImportGraphNodeSet;


struct ImportGraphNode {
	AstPackage *       pkg;
	Scope *            scope;
	ImportGraphNodeSet pred;
	ImportGraphNodeSet succ;
	isize              index; // Index in array/queue
	isize              dep_count;
};

enum EntityVisiblityKind {
	EntityVisiblity_Public,
	EntityVisiblity_PrivateToPackage,
	EntityVisiblity_PrivateToFile,
};


struct ForeignContext {
	Ast *                 curr_library;
	ProcCallingConvention default_cc;
	String                link_prefix;
	String                link_suffix;
	EntityVisiblityKind   visibility_kind;
	bool                  require_results;
};

typedef Array<Entity *> CheckerTypePath;
typedef Array<Type *>   CheckerPolyPath;

struct AtomOpMapEntry {
	u32  kind;
	Ast *node;
};


struct CheckerContext;

struct UntypedExprInfo {
	Ast *expr;
	ExprInfo *info;
};

typedef PtrMap<Ast *, ExprInfo *> UntypedExprInfoMap;

enum ObjcMsgKind : u32 {
	ObjcMsg_normal,
	ObjcMsg_fpret,
	ObjcMsg_fp2ret,
	ObjcMsg_stret,
};
struct ObjcMsgData {
	ObjcMsgKind kind;
	Type *proc_type;
};

struct ObjcMethodData {
	AttributeContext ac;
	Entity *proc_entity;
};

enum LoadFileTier {
	LoadFileTier_Invalid,
	LoadFileTier_Exists,
	LoadFileTier_Contents,
};

struct LoadFileCache {
	LoadFileTier   tier;
	bool           exists;

	BlockingMutex  mutex; // for everything below
	String         path;
	gbFileError    file_error;
	bool           is_dir;
	bool           outside;
	String         data;
	StringMap<u64> hashes;
};


struct LoadDirectoryFile {
	String file_name;
	String data;
};

struct LoadDirectoryCache {
	bool                   loaded;

	BlockingMutex          mutex; // for everything below
	String                 path;
	gbFileError            file_error;
	Array<LoadFileCache *> files;
};


struct PolyProcLookupOperand {
	Type *         type;
	ExactValue     value; // only for a `$` parameter
	Entity *       proc_group;
	BuiltinProcId  builtin_id;
	AddressingMode mode;
	bool           has_expr;
};

struct PolyProcLookup {
	u64                          hash;
	Type *                       dst;
	Slice<PolyProcLookupOperand> operands;
	Entity *                     result; // nullptr if it failed as a procedure group candidate
	Slice<Entity *>              deps;
	Slice<Type *>                type_info_deps;
};

struct GenProcsData {
	Array<Entity *>        procs;
	Array<u64>             hashes; // `proc_type_identity_hash` of each of `procs`
	Array<PolyProcLookup>  lookups;
	RwMutex                mutex;
};

struct PolyProcDepCapture {
	PolyProcDepCapture *parent;
	DeclInfo *          decl;
	Array<Entity *>     deps;
	Array<Type *>       type_info_deps;
	bool                unreplayable; // the check did more to `decl` than add dependencies
};

struct GenTypesData {
	Array<Entity *> types;
	RecursiveMutex  mutex;
};

struct Defineable {
	String        name;
	ExactValue    default_value;
	TokenPos      pos;
	CommentGroup *docs;

	// These strings are only computed from previous fields when defineables are being shown or exported.
	String default_value_str;
	String pos_str;
};

struct RaddbgTypeView {
	Type * type;
	String view;
};

struct SemanticIdent {
	Entity *entity;
	i32     file_id;
	i32     offset;
	bool    definition;
};

struct SemanticWhen {
	AstWhenStmt *ws;
	bool         taken;
};

struct SemanticAttributes {
	Entity *             entity;
	Array<Ast *> const * attributes;
};

// CheckerInfo stores all the symbol information for a type-checked program
struct CheckerInfo {
	Checker *checker;

	StringMap<AstFile *>    files;    // Key (full path)
	StringMap<AstPackage *> packages; // Key (full path)
	Array<DeclInfo *>       variable_init_order;

	AstPackage *          builtin_package;
	AstPackage *          runtime_package;
	AstPackage *          init_package;
	Scope *               init_scope;
	Entity *              entry_point;

	RwMutex minimum_dependency_type_info_mutex;
	PtrMap</*type info hash*/u64, /*min dep index*/isize> min_dep_type_info_index_map;

	PerThreadArray<Type *>       debug_type_queue;         // Candidates for replaying cached debug type requests
	PerThreadArray<TypeInfoPair> min_dep_type_info_queue;  // hashed and deduplicated after the minimum dependency set
	Array<TypeInfoPair>          type_info_types_hash_map; // 2 * type_info_types.count


	Array<Entity *> testing_procedures;
	Array<Entity *> init_procedures;
	Array<Entity *> fini_procedures;

	Array<Entity *> definitions;
	Array<Entity *> entities;
	Array<Entity *> required_foreign_imports_through_force;

	BlockingMutex        defineables_mutex;
	Array<Defineable>    defineables;
	PtrSet<char const *> global_config_deps; // #config uses without a recorded fingerprint site


	// Below are accessed within procedures
	RwMutex            global_untyped_mutex;
	UntypedExprInfoMap global_untyped; // NOTE(bill): This needs to be a map and not on the Ast
	                                   // as it needs to be iterated across afterwards
	BlockingMutex builtin_mutex;

	RecursiveMutex lazy_mutex; // for adding checked lazy entities to `entities`


	// BlockingMutex type_info_mutex; // NOT recursive
	// Array<TypeInfoPair> type_info_types;
	// PtrMap<Type *, isize> type_info_map;
	// TypeSet type_info_set;

	BlockingMutex foreign_mutex; // NOT recursive
	Array<struct LinkNameUse> link_names; // checked for clashes once everything is checked, see `check_link_name_uses`

	BlockingMutex entry_point_mutex;

	PerThreadArray<Entity *> definition_queue;
	PerThreadArray<Entity *> entity_queue;

	// `-export-semantics` related stuff
	PerThreadArray<SemanticIdent>      semantic_ident_queue;
	PerThreadArray<SemanticWhen>       semantic_when_queue;
	PerThreadArray<SemanticAttributes> semantic_attributes_queue;

	bool                     entities_by_file; // until gathered, see `check_add_entities_from_files`
	std::atomic<u64>         entities_without_file; // for their `order_in_src`
	MPSCQueue<Entity *> required_global_variable_queue;
	MPSCQueue<Entity *> required_foreign_imports_through_force_queue;
	MPSCQueue<Entity *> foreign_imports_to_check_fullpaths;
	MPSCQueue<Entity *> foreign_decls_to_check;

	MPSCQueue<RaddbgTypeView> raddbg_type_views_queue;
	Array<RaddbgTypeView> raddbg_type_views;

	MPSCQueue<Ast *> intrinsics_entry_point_usage;

	std::atomic<bool> uses_objc;
	BlockingMutex objc_objc_msgSend_mutex;
	PtrMap<Ast *, ObjcMsgData> objc_msgSend_types;

	BlockingMutex objc_class_name_mutex;
	StringMap<Type *> objc_class_by_name;
	Array<Entity *> objc_class_implementations;

	BlockingMutex objc_method_mutex;
	PtrMap<Type *, Array<ObjcMethodData>> objc_method_implementations;


	BlockingMutex load_file_mutex;
	StringMap<LoadFileCache *> load_file_cache;

	MPSCQueue<ProcInfo *> all_procedures_queue;
	Array<ProcInfo *> all_procedures;
	Array<DeclInfo *> constant_proc_literals; // Live procedure literals passed to $ parameters

	PerThreadArray<ProcInfo *>   checked_bodies_queue; // for `check_escapes`
	PerThreadArray<CheckedCall>  checked_calls_queue;  // for `check_escapes`

	PerThreadArray<CheckedAtomic>  checked_atomics_queue;   // for `check_atomics`
	PerThreadArray<CheckedAddress> checked_addresses_queue; // for `check_atomics`, what has its address taken, by `&` or otherwise

	BlockingMutex instrumentation_mutex;
	Entity *instrumentation_enter_entity;
	Entity *instrumentation_exit_entity;


	BlockingMutex                       load_directory_mutex;
	StringMap<LoadDirectoryCache *>     load_directory_cache;
	PtrMap<Ast *, LoadDirectoryCache *> load_directory_map; // Key: Ast_CallExpr *


};

struct CheckerContext {
	// Order matters here
	BlockingMutex  mutex;
	Checker *      checker;
	CheckerInfo *  info;

	AstPackage *   pkg;
	AstFile *      file;
	Scope *        scope;
	DeclInfo *     decl;

	// Order doesn't matter after this
	u32            state_flags;
	bool           in_defer;
	Type *         type_hint;
	Ast *          type_hint_expr;

	String         proc_name;
	DeclInfo *     curr_proc_decl;
	Type *         curr_proc_sig;
	ProcCallingConvention curr_proc_calling_convention;
	bool           in_proc_sig;
	ForeignContext foreign_context;

	Array<Entity *> *asm_templates_to_check; // of the procedure body being checked, see `check_asm_template_body_later`

	CheckerTypePath *type_path;
	isize            type_level;

	UntypedExprInfoMap *untyped;

#define MAX_INLINE_FOR_DEPTH 1024ll
	i64 inline_for_depth;

	u32        stmt_flags;
	bool       in_enum_type;
	bool       in_proc_group;
	bool       in_proc_group_decl;
	bool       in_procedure_of;
	bool       in_type_only_operand;
	bool       allow_polymorphic_types;
	bool       disallow_polymorphic_return_types; // NOTE(zen3ger): no poly type decl in return types
	bool       no_polymorphic_errors;
	bool       hide_polymorphic_errors;
	bool       in_polymorphic_specialization;
	bool       allow_arrow_right_selector_expr;
	bool       allow_c_vararg_param;
	bool       allow_in_progress_type_operand; // a bare type name may still be being checked (polymorphic record arguments)
	u8         bit_field_bit_size;
	Scope *    polymorphic_scope;

	Array<Entity *> *trial_entities; // global declarations are collected here only, for a global 'when' trial

	Ast *assignment_lhs_hint;
	Ast *asm_template_hint;
	Ast *call_proc_hint; // the callee of the call being checked

	PolyProcDepCapture *poly_dep_capture;
	Array<Ast *> *      default_sites;
};

gb_internal u64 check_vet_flags(CheckerContext *c);
gb_internal u64 check_vet_flags(Ast *node);


struct Checker {
	Parser *    parser;
	CheckerInfo info;

	CheckerContext builtin_ctx;

	MPSCQueue<Entity *> procs_with_deferred_to_check;
	MPSCQueue<Entity *> procs_with_objc_context_provider_to_check;
	BlockingMutex     procs_to_check_mutex;
	Array<ProcInfo *> procs_to_check;

	BlockingMutex     asm_templates_to_check_mutex;
	Array<Entity *>   asm_templates_to_check; // those not within a procedure body, see `check_asm_template_body_later`


	PerThreadArray<UntypedExprInfo> global_untyped_queue;
	MPSCQueue<Type *> soa_types_to_complete;
};



gb_global AstPackage *builtin_pkg    = nullptr;
gb_global AstPackage *intrinsics_pkg = nullptr;


// CheckerInfo API
gb_internal TypeAndValue type_and_value_of_expr (Ast *expr);
gb_internal Type *       type_of_expr           (Ast *expr);
gb_internal Entity *     implicit_entity_of_node(Ast *clause);
gb_internal DeclInfo *   decl_info_of_ident     (Ast *ident);
gb_internal DeclInfo *   decl_info_of_entity    (Entity * e);
gb_internal AstFile *    ast_file_of_filename   (CheckerInfo *i, String   filename);
// IMPORTANT: Only to use once checking is done
gb_internal isize        type_info_index        (CheckerInfo *i, Type *type, bool error_on_failure);
gb_internal isize        type_info_index        (CheckerInfo *info, TypeInfoPair pair, bool error_on_failure);

// Will return nullptr if not found
gb_internal Entity *entity_of_node(Ast *expr);
gb_internal Entity *check_atomic_location(Ast *expr);


// gb_internal Entity *scope_lookup_current(Scope *s, String const &name, u32 hash=0);
gb_internal Entity *scope_lookup (Scope *s, InternedString interned, u32 hash);
gb_internal void    scope_lookup_parent (Scope *s, InternedString name, Scope **scope_, Entity **entity_, u32 hash);
gb_internal Entity *scope_insert (Scope *s, Entity *entity);


gb_internal void      add_type_and_value      (CheckerContext *c, Ast *expression, AddressingMode mode, Type *type, ExactValue const &value);
gb_internal ExprInfo *check_get_expr_info     (CheckerContext *c, Ast *expr);
gb_internal void      add_untyped             (CheckerContext *c, Ast *expression, AddressingMode mode, Type *basic_type, ExactValue const &value);
gb_internal void      add_entity_use          (CheckerContext *c, Ast *identifier, Entity *entity);
gb_internal void      add_implicit_entity     (CheckerContext *c, Ast *node, Entity *e);
gb_internal void      add_entity_and_decl_info(CheckerContext *c, Ast *identifier, Entity *e, DeclInfo *d, bool is_exported=true);
gb_internal void      add_type_info_type      (CheckerContext *c, Type *t);

gb_internal void check_add_import_decl(CheckerContext *c, Ast *decl);
gb_internal void check_add_foreign_import_decl(CheckerContext *c, Ast *decl);


gb_internal void check_entity_decl(CheckerContext *c, Entity *e, DeclInfo *d, Type *named_type);
gb_internal void global_group_check_edge(CheckerContext *ctx, Entity *e);

// Per-thread state of checking the global entities, see `check_global_group`
struct GlobalGroupContext {
	struct GlobalGroup *group;
	Entity *            entity;
	Array<Type *> *     soa_types;
	u64                 child_ticks; // see `global_entity_timing_begin`
};

gb_global gb_thread_local GlobalGroupContext global_group_context;

struct GlobalWhenTrialEntityScope {
	struct GlobalWhenTrial *trial;
	i32 mute_depth;
};
gb_internal bool global_when_trial_begin_entity(Entity *e, GlobalWhenTrialEntityScope *scope);
gb_internal void global_when_trial_end_entity(GlobalWhenTrialEntityScope *scope);

// -internal-global-entity-graph
struct GlobalEntityTimingFrame {
	u64  start;
	u64  saved_child_ticks;
	bool active;
};
gb_internal GlobalEntityTimingFrame global_entity_timing_begin(Entity *e);
gb_internal void global_entity_timing_end(GlobalEntityTimingFrame const &f, Entity *e);
gb_internal void wait_for_entity(Entity *e);
gb_internal Ast *remove_type_alias_clutter(Ast *node);
gb_internal void check_const_decl(CheckerContext *c, Entity *e, Ast *type_expr, Ast *init_expr, Type *named_type);
gb_internal void check_type_decl(CheckerContext *c, Entity *e, Ast *type_expr, Type *def);

gb_internal bool check_arity_match(CheckerContext *c, AstValueDecl *vd, bool is_global = false);
gb_internal void check_collect_entities(CheckerContext *c, Slice<Ast *> const &nodes);
gb_internal void check_collect_entities_from_when_stmt(CheckerContext *c, AstWhenStmt *ws);
gb_internal void check_delayed_file_import_entity(CheckerContext *c, Ast *decl);

gb_internal CheckerTypePath *new_checker_type_path();
gb_internal void destroy_checker_type_path(CheckerTypePath *tp);

gb_internal void    check_type_path_push(CheckerContext *c, Entity *e);
gb_internal Entity *check_type_path_pop (CheckerContext *c);

gb_internal void init_core_context(Checker *c);
gb_internal void init_mem_allocator(Checker *c);

gb_internal void add_untyped_expressions(CheckerInfo *cinfo, UntypedExprInfoMap *untyped);


gb_internal GenTypesData *ensure_polymorphic_record_entity_has_gen_types(CheckerContext *ctx, Type *original_type);


gb_internal void init_map_internal_types(Type *type);

gb_internal void check_asm_template_from_entity(CheckerContext *c, Entity *e, DeclInfo *d);
gb_internal void check_asm_template_body_from_entity(CheckerContext *c, Entity *e);
