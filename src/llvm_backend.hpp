#if defined(GB_SYSTEM_WINDOWS)
#include <llvm-c/Config/llvm-config.h>
#else
#include <llvm/Config/llvm-config.h>
#endif

#if LLVM_VERSION_MAJOR < 17
#error "LLVM Version 17 is the minimum required"
#endif

#include <llvm-c/Core.h>
#include <llvm-c/ExecutionEngine.h>
#include <llvm-c/Target.h>
#include <llvm-c/Analysis.h>
#include <llvm-c/Object.h>
#include <llvm-c/BitWriter.h>
#include <llvm-c/DebugInfo.h>
#include <llvm-c/IRReader.h>
#include <llvm-c/Transforms/PassBuilder.h>
#include <llvm-c/Comdat.h>



#if LLVM_VERSION_MAJOR >= 19
#define LLVMDIBuilderInsertDeclareAtEnd(...) LLVMDIBuilderInsertDeclareRecordAtEnd(__VA_ARGS__)
#endif

struct lbProcedure;
struct lbGlobalVariable;

struct lbValue {
	LLVMValueRef value;
	Type *type;
};


enum lbAddrKind {
	lbAddr_Default,
	lbAddr_Map,
	lbAddr_Context,
	lbAddr_SoaVariable,


	lbAddr_Swizzle,
	lbAddr_SwizzleLarge,
	lbAddr_SwizzleSoa,

	lbAddr_BitField,
};

struct lbAddr {
	lbAddrKind kind;
	lbValue addr;
	union {
		struct {
			lbValue key;
			Type *type;
			Type *result;
		} map;
		struct {
			Selection sel;
		} ctx;
		struct {
			lbValue index;
			Ast *index_expr;
			i32 column; // the first column of a `#soa_split` field's value, e.g. `s[i].pos`
			Type *elem; // the type of that value, or nullptr for the whole element
		} soa;
		struct {
			lbValue index;
			Ast *node;
		} index_set;
		struct {
			Type *type;
			u8 count;      // 2, 3, or 4 components
			u8 indices[4];
		} swizzle;
		struct {
			Type *type;
			Slice<i32> indices;
		} swizzle_large;
		struct {
			lbValue index;
			Ast *index_expr;
			Type *type;
			Slice<i32> indices; // soa element array is max len 4, but swizzle may repeat components
		} swizzle_soa;
		struct {
			Type *type;
			i64 bit_offset;
			i64 bit_size;
		} bitfield;
	};
};

struct lbIncompleteDebugType {
	Type *type;
	LLVMMetadataRef metadata;
};

typedef Slice<i32> lbStructFieldRemapping;

enum lbFunctionPassManagerKind {
	lbFunctionPassManager_default,
	lbFunctionPassManager_default_without_memcpy,
	lbFunctionPassManager_none,
	lbFunctionPassManager_COUNT
};

struct lbPadType {
	i64 padding;
	i64 padding_align;
	LLVMTypeRef type;
};

struct NamedMetaDataKind {
	String   name;
	unsigned kind;
};

struct lbTypeInfoMembers {
	lbAddr types;
	lbAddr names;
	lbAddr offsets;
	lbAddr field_flags;
	lbAddr tags;

	isize types_index;
	isize names_index;
	isize offsets_index;
	isize field_flags_index;
	isize tags_index;

	isize empty_field_flags_count;
	isize empty_tags_count;

	lbAddr enum_indices;
	isize  enum_indices_count;
};

// A type whose debug info is being lowered, innermost last
struct lbDebugTypeFrame {
	Type *type;
	bool  is_record;  // CodeView can refer back to it with a forward reference
	isize lowest_cut; // the lowest frame cut back to while lowering this type
};

// A by-value copy that a procedure's own escape walk kept
struct lbKeptCopy {
	LLVMValueRef temp;
	LLVMValueRef copy;
	bool         param; // the callee's copy of its own parameter
};

// Whether the procedures the body of a range loop calls write nothing, which only the read-only scan knows,
// see `lb_drop_copies_for_read_only_calls`
struct lbSnapshotCalls {
	LLVMValueRef        placeholder; // an `i1` the loop over the snapshot needs to be true
	Slice<LLVMValueRef> callees;
};

struct lbModule {
	LLVMModuleRef mod;
	LLVMContextRef ctx;

	struct lbGenerator *gen;
	LLVMTargetMachineRef target_machine;

	lbModule *polymorphic_module;
	lbModule *overlay_source; // Full module whose selected procedures we lower separately

	CheckerInfo *info;
	AstPackage * pkg;  // possibly associated
	AstFile *    file; // possibly associated
	char const * module_name;
	String       file_stem;
	String       object_path; // empty for modules with no output

	NamedMetaDataKind metadata_kinds[5];
	isize metadata_kind_count;

	struct lbModuleFingerprint *fingerprint;
	TypeObserver *type_observer; // only for the object cache
	bool cached; // its LLVM context is never created

	LoadFileCache *   load_file;
	gbString          load_symbol;

	i64 estimated_cost;
	i32 split_part;
	bool is_debug_types_module;
	MPSCQueue<Type *> debug_homed_types; // the record types this debug types module defines the debug info of

	// This is Set if this module defines type info entries
	lbTypeInfoMembers *type_info_members;
	isize              type_info_part;

	PtrMap<u64/*type hash*/, LLVMTypeRef>  types;                  // mutex: types_mutex
	PtrMap<void *, lbStructFieldRemapping> struct_field_remapping; // Key: LLVMTypeRef or Type *, mutex: types_mutex
	PtrMap<u64/*type hash*/, LLVMTypeRef>  func_raw_types;         // mutex: func_raw_types_mutex
	RecursiveMutex types_mutex;
	RecursiveMutex func_raw_types_mutex;
	i32 internal_type_level;

	RwMutex values_mutex;

	PtrMap<Entity *, lbValue> values;
	PtrMap<Entity *, lbAddr>  soa_values;
	StringMap<lbValue>  members;
	StringMap<lbProcedure *> procedures;
	PtrMap<LLVMValueRef, Entity *> procedure_values;

	StringMap<LLVMValueRef>   const_strings;
	String16Map<LLVMValueRef> const_string16s;
	bool exact_location_names;

	PtrMap<u64/*type hash*/, struct lbFunctionType *> function_type_map;

	StringMap<lbProcedure *> gen_procs;   // key is the canonicalized name

	MPSCQueue<lbProcedure *>  procedures_to_generate;
	Array<lbProcedure *>      loop_imports;
	Array<Entity *>           global_procedures_to_create;
	Array<Entity *>           global_types_to_create;
	Array<lbGlobalVariable *> global_variables;

	BlockingMutex generated_procedures_mutex;
	Array<lbProcedure *> generated_procedures;

	lbProcedure *     curr_procedure;
	lbGlobalVariable *curr_global;

	LLVMBuilderRef const_dummy_builder;

	LLVMDIBuilderRef debug_builder;
	LLVMMetadataRef  debug_compile_unit;

	RecursiveMutex                  debug_values_mutex;
	PtrMap<void *, LLVMMetadataRef> debug_values;
	Array<lbDebugTypeFrame>         debug_type_frames;


	StringMap<lbAddr> objc_classes;
	StringMap<lbAddr> objc_selectors;
	StringMap<lbAddr> objc_ivars;

	PtrMap<u64/*type hash*/, lbAddr> map_cell_info_map; // address of runtime.Map_Info
	PtrMap<u64/*type hash*/, lbAddr> soa_field_sizes_map; // address of the table from intrinsics.type_soa_field_sizes
	PtrMap<u64/*type hash*/, lbAddr> map_info_map;      // address of runtime.Map_Cell_Info

	PtrMap<Ast *, lbAddr> exact_value_compound_literal_addr_map; // Key: Ast_CompoundLit

	LLVMPassManagerRef function_pass_managers[lbFunctionPassManager_COUNT];

	BlockingMutex pad_types_mutex;
	Array<lbPadType> pad_types;

	BlockingMutex          kept_copies_mutex; // also guards call_temps and snapshot_calls
	Array<lbKeptCopy>      kept_copies;
	Array<LLVMValueRef>    call_temps;        // by-value arguments' temporaries, each only live until its call returns
	Array<lbSnapshotCalls> snapshot_calls;
	bool                   large_call_temps;  // some are marked for lb_place_large_call_temps
};

struct lbEntityCorrection {
	lbModule *  other_module;
	Entity *    e;
	char const *cname;
};

enum lbObjCRequestKind : u64 {
	lbObjCRequest_Invalid,
	lbObjCRequest_Class,
	lbObjCRequest_Selector,
	lbObjCRequest_Ivar,
	lbObjCRequest_COUNT,
};

struct lbObjCGlobal {
	lbModule *module;
	gbString  global_name;
	String    name;
	Type *    type;
	Type *    class_impl_type;  // This is set when the class has the objc_implement attribute set to true.
};

struct lbGenerator : LinkerData {
	CheckerInfo *info;

	// Ownership and linker order survive filtering. LLVM only visits active_modules.
	PtrMap<AstPackage *, lbModule *>   package_modules;
	PtrMap<AstFile *, lbModule *>      file_modules;
	PtrMap<u8 *, lbModule *>           load_modules;
	Array<lbModule *>                  all_modules;
	Array<lbModule *>                  active_modules;
	lbGenerator *                      previous;
	struct lbProjectCache *            cache;
	Array<u64>                         removed_debug_types;
	Array<u64>                         removed_objc_requests;
	bool                               removed_modules;
	bool                               retry;
	PtrMap<LLVMContextRef, lbModule *> modules_through_ctx;
	lbModule                           default_module;
	Array<lbModule *>                  type_info_modules; // the will be the default module or several as the type info is a lot of data

	lbModule *equal_module;
	lbModule *volatile_module;

	// NOTE: with separate modules, each record type's debug info is defined once in one of these, picked by its canonical name,
	// and every other module only forward declares it
	Array<lbModule *> debug_types_modules;
	lbModule *debug_typeid_module; // Defined from the RTTI table independently of the shared type requests

	bool modules_in_parallel;

	String     target_cpu;
	String     target_features;
	String     tune_cpu;             // empty: tune for the target CPU
	String     gdb_script;
	Slice<u64> glibc_other_bindings; // glibc_symbols indices bound to other libraries

	lbProcedure *startup_runtime;
	lbProcedure *cleanup_runtime;
	lbProcedure *objc_names;

	Array<lbProcedure *> global_init_procedures;

	MPSCQueue<lbEntityCorrection> entities_to_correct_linkage;
	MPSCQueue<lbObjCGlobal>       objc_selectors;
	MPSCQueue<lbObjCGlobal>       objc_classes;
	MPSCQueue<lbObjCGlobal>       objc_ivars;
	MPSCQueue<String>             raddebug_section_strings;
	MPSCQueue<String>             raddebug_generated_views;
};


struct lbBlock {
	LLVMBasicBlockRef block;
	Scope *scope;
	isize scope_index;
	bool appended;

	Array<lbBlock *> preds;
	Array<lbBlock *> succs;
};

struct lbBranchBlocks {
	Ast *label;
	lbBlock *break_;
	lbBlock *continue_;
};


struct lbContextData {
	lbAddr ctx;
	isize scope_index;
	isize uses;
};

enum lbParamPasskind {
	lbParamPass_Value,    // Pass by value
	lbParamPass_Pointer,  // Pass as a pointer rather than by value
	lbParamPass_Integer,  // Pass as an integer of the same size
	lbParamPass_ConstRef, // Pass as a pointer but the value is immutable
	lbParamPass_BitCast,  // Pass by value and bit cast to the correct type
	lbParamPass_Tuple,    // Pass across multiple parameters (System V AMD64, up to 2)
};

enum lbDeferExitKind {
	lbDeferExit_Default,
	lbDeferExit_Return,
	lbDeferExit_Branch,
};

enum lbDeferKind {
	lbDefer_Node,
	lbDefer_Proc,
};

struct lbDefer {
	lbDeferKind kind;
	isize       scope_index;
	isize       context_stack_count;
	lbBlock *   block;
	TokenPos    pos;
	union {
		Ast *stmt;
		struct {
			lbValue deferred;
			Array<lbValue> result_as_args;
		} proc;
	};
};

struct lbLifetimeLocal {
	LLVMValueRef ptr;
	i64          size;
	isize        scope_index;
};

struct lbMultiAssignCopySlot {
	Type *       type;
	LLVMValueRef ptr;
	bool         in_use;
};

struct lbTargetList {
	lbTargetList *prev;
	bool          is_block;
	lbBlock *     break_;
	lbBlock *     continue_;
	lbBlock *     fallthrough_;
};


struct lbTupleFix {
	Slice<lbValue> values;
};

enum lbProcedureFlag : u32 {
	lbProcedureFlag_WithoutMemcpyPass = 1<<0,
	lbProcedureFlag_DebugAllocaCopy   = 1<<1,
	lbProcedureFlag_Imported          = 1<<2,
	lbProcedureFlag_LoopCandidate     = 1<<3,
};

struct lbVariadicReuseSlices {
	Type *slice_type;
	lbAddr slice_addr;
};

struct lbGlobalVariable {
	lbValue  var;
	lbValue  init;
	DeclInfo *decl;
	u32      generated_symbol_count;
	bool     is_initialized;
};


struct lbPendingCopy {
	LLVMValueRef temp;
	LLVMValueRef copy;
	LLVMValueRef local; // the copy is kept if this local's address escapes or if there is no such local
	unsigned     align;
	i32          call;  // the call an argument copy is for
};

// NOTE(bill): What may write some memory between two points of a block.
// A call, or a store through a pointer, reaches a local only once its address escapes.
enum lbWrites {
	lbWrites_None,
	lbWrites_Through, // a call, or a store through a pointer
	lbWrites_Direct,  // a store into the memory itself
};

struct lbProcedure {
	u32 flags;
	u16 state_flags;

	lbProcedure *parent;
	Array<lbProcedure *> children;

	Entity *     entity;
	lbModule *   module;
	String       name;
	Type *       type;
	Ast *        type_expr;
	Ast *        body;
	u64          tags;
	ProcInlining inlining;
	ProcTailing  tailing;
	bool         is_foreign;
	bool         is_export;
	bool         is_entry_point;
	bool         is_startup;
	bool         sanitize_address;

	lbFunctionType *abi_function_type;

	LLVMValueRef      value;
	LLVMBuilderRef    builder;
	std::atomic<bool> is_done;

	lbAddr           return_ptr;
	Entity *         sret_rvo_entity; // Local aliases of `return_ptr`
	Array<lbDefer>   defer_stmts;
	Array<lbBlock *> blocks;
	Array<lbBranchBlocks> branch_blocks;
	Scope *          curr_scope;
	i32              scope_index;
	LLVMValueRef     decls_end; // placeholder in entry_block: allocas and argument spills go before it
	lbBlock *        entry_block;
	lbBlock *        curr_block;
	lbTargetList *   target_list;
	PtrMap<Entity *, lbValue> direct_parameters;
	PtrSet<LLVMValueRef>      parameter_storage; // nothing writes it once the procedure is entered
	bool             in_multi_assignment;
	Array<lbMultiAssignCopySlot> multi_assign_copy_slots;
	Array<LLVMValueRef> raw_input_parameters;

	u32 generated_symbol_count;

	Fingerprint      runtime_locations; // Emitted positions for procedure profiling
	bool             uses_branch_location;
	TokenPos         branch_location_pos;
	TokenPos         curr_token_pos;

	Array<lbVariadicReuseSlices> variadic_reuses;
	lbAddr variadic_reuse_base_array_ptr;

	LLVMValueRef temp_callee_return_struct_memory;
	Ast *curr_stmt;

	Array<Scope *>       scope_stack;
	Array<lbContextData> context_stack;

	LLVMMetadataRef debug_info;

	PtrMap<Ast *, lbValue> selector_values;
	PtrMap<Ast *, lbAddr>  selector_addr;
	PtrMap<LLVMValueRef, lbTupleFix> tuple_fix_map;
	PtrMap<Ast *, lbAddr>  range_snapshot_bases; // the copies of bases the body of a loop over a snapshot writes through

	Array<lbValue> asan_stack_locals;

	Array<lbLifetimeLocal> lifetime_locals;
	// matches scope_stack (count == scope_index);
	// whether that scope's named locals may be lifetime marked
	Array<bool>            lifetime_scopes;

	void (*generate_body)(lbModule *m, lbProcedure *p);
	Array<lbGlobalVariable *> global_variables;
	lbProcedure *objc_names;

	Type *internal_gen_type; // map_set, map_get, etc.

	// by-value parameters
	PtrMap<LLVMValueRef, u64> uncaptured_arg_masks;
	Array<lbPendingCopy>      pending_copies;
	Array<LLVMValueRef>       call_temps; // e.g. a `byval` argument's temporary
	PtrMap<LLVMValueRef, i32> any_boxes;  // a boxed pointer -> the call it is an argument of
	Array<i32>                call_stack; // the calls whose arguments are being built
	i32                       call_count;
	bool                      boxing_variadic_args; // converting a call's variadic `..any` arguments, which the callee does not keep
};


#ifndef ABI_PKG_NAME_SEPARATOR
#define ABI_PKG_NAME_SEPARATOR "."
#endif

gb_internal bool lb_init_generator(lbGenerator *gen, Checker *c);

gb_internal String lb_mangle_name(Entity *e);
gb_internal String lb_get_entity_name(lbModule *m, Entity *e);

gb_internal LLVMAttributeRef lb_create_string_attribute(LLVMContextRef ctx, String const &key, String const &value);
gb_internal LLVMAttributeRef lb_create_enum_attribute(LLVMContextRef ctx, char const *name, u64 value=0);
gb_internal LLVMAttributeRef lb_create_enum_attribute_with_type(LLVMContextRef ctx, char const *name, LLVMTypeRef type);
gb_internal void lb_add_proc_attribute_at_index(lbProcedure *p, isize index, char const *name, u64 value);
gb_internal void lb_add_proc_attribute_at_index(lbProcedure *p, isize index, char const *name);
gb_internal void lb_add_nocapture_proc_attribute_at_index(lbProcedure *p, isize index);
gb_internal lbProcedure *lb_create_procedure(lbModule *module, Entity *entity, bool ignore_body=false);


gb_internal LLVMTypeRef lb_type(lbModule *m, Type *type);
gb_internal LLVMTypeRef llvm_get_element_type(LLVMTypeRef type);

gb_internal lbBlock *lb_create_block(lbProcedure *p, char const *name, bool append=false);

struct lbConstContext {
	bool   allow_local;
	bool   is_rodata;
	String link_section;
};

static lbConstContext const LB_CONST_CONTEXT_DEFAULT = {true, false, {}};
static lbConstContext const LB_CONST_CONTEXT_DEFAULT_ALLOW_LOCAL = {true, false, {}};
static lbConstContext const LB_CONST_CONTEXT_DEFAULT_NO_LOCAL = {false, false, {}};

gb_internal lbValue lb_const_nil(lbModule *m, Type *type);
gb_internal lbValue lb_const_undef(lbModule *m, Type *type);
gb_internal lbValue lb_const_value(lbModule *m, Type *type, ExactValue value, lbConstContext cc = LB_CONST_CONTEXT_DEFAULT);
gb_internal lbValue lb_const_bool(lbModule *m, Type *type, bool value);
gb_internal lbValue lb_const_int(lbModule *m, Type *type, u64 value);


gb_internal lbAddr lb_addr(lbValue addr);
gb_internal Type *lb_addr_type(lbAddr const &addr);
gb_internal LLVMTypeRef llvm_addr_type(lbModule *module, lbValue addr_val);
gb_internal void lb_addr_store(lbProcedure *p, lbAddr addr, lbValue value);
gb_internal lbValue lb_addr_load(lbProcedure *p, lbAddr const &addr);
gb_internal lbValue lb_emit_load(lbProcedure *p, lbValue v);
gb_internal void lb_emit_store(lbProcedure *p, lbValue ptr, lbValue value);


gb_internal void    lb_build_stmt(lbProcedure *p, Ast *stmt);
gb_internal lbValue lb_build_expr(lbProcedure *p, Ast *expr);
gb_internal lbAddr  lb_build_addr(lbProcedure *p, Ast *expr);
gb_internal void lb_build_stmt_list(lbProcedure *p, Array<Ast *> const &stmts);

gb_internal lbValue lb_emit_epi(lbProcedure *p, lbValue const &value, isize index);
gb_internal lbValue lb_emit_epi(lbModule *m, lbValue const &value, isize index);
gb_internal lbValue lb_emit_array_epi(lbModule *m, lbValue s, isize index);
gb_internal lbValue lb_emit_struct_ep(lbProcedure *p, lbValue s, i32 index);
gb_internal lbValue lb_emit_struct_ev(lbProcedure *p, lbValue s, i32 index);
gb_internal lbValue lb_emit_tuple_ev(lbProcedure *p, lbValue value, i32 index);
gb_internal lbValue lb_emit_array_epi(lbProcedure *p, lbValue value, isize index);
gb_internal lbValue lb_emit_array_ep(lbProcedure *p, lbValue s, lbValue index);
gb_internal lbValue lb_emit_deep_field_gep(lbProcedure *p, lbValue e, Selection sel);
gb_internal lbValue lb_emit_deep_field_ev(lbProcedure *p, lbValue e, Selection sel);
gb_internal void    lb_emit_bounds_check(lbProcedure *p, Token token, lbValue index, lbValue len);

gb_internal lbValue lb_emit_matrix_ep(lbProcedure *p, lbValue s, lbValue row, lbValue column);
gb_internal lbValue lb_emit_matrix_epi(lbProcedure *p, lbValue s, isize row, isize column);
gb_internal lbValue lb_emit_matrix_ev(lbProcedure *p, lbValue s, isize row, isize column);

gb_internal lbAddr  lb_get_soa_variable_addr(lbProcedure *p, Entity *e);
gb_internal lbValue lb_soa_variable_make_pointer(lbProcedure *p, lbAddr const &addr);


gb_internal lbValue lb_emit_arith(lbProcedure *p, TokenKind op, lbValue lhs, lbValue rhs, Type *type);
gb_internal lbValue lb_emit_byte_swap(lbProcedure *p, lbValue value, Type *end_type);
gb_internal void lb_emit_defer_stmts(lbProcedure *p, lbDeferExitKind kind, lbBlock *block, TokenPos pos);
gb_internal void lb_emit_defer_stmts(lbProcedure *p, lbDeferExitKind kind, lbBlock *block, Ast *node);
gb_internal lbValue lb_emit_transmute(lbProcedure *p, lbValue value, Type *t);
gb_internal lbValue lb_emit_comp(lbProcedure *p, TokenKind op_kind, lbValue left, lbValue right);
// `result_dsts` has one entry per result: where the callee writes that result if it returns it through memory, or no value for a temporary
gb_internal lbValue lb_emit_call(lbProcedure *p, lbValue value, Array<lbValue> const &args, ProcInlining inlining = ProcInlining_none, ProcTailing tailing = ProcTailing_none, lbValue *result_dsts = nullptr);
gb_internal lbValue lb_emit_conv(lbProcedure *p, lbValue value, Type *t);
gb_internal lbValue lb_emit_comp_against_nil(lbProcedure *p, TokenKind op_kind, lbValue x);

gb_internal lbValue lb_emit_asm_template_call(lbProcedure *p, Entity *entity, Array<lbValue> const &args);

gb_internal void lb_emit_jump(lbProcedure *p, lbBlock *target_block);
gb_internal void lb_emit_if(lbProcedure *p, lbValue cond, lbBlock *true_block, lbBlock *false_block);
gb_internal void lb_start_block(lbProcedure *p, lbBlock *b);

gb_internal lbValue lb_build_call_expr(lbProcedure *p, Ast *expr, lbValue *result_dsts = nullptr);
gb_internal lbProcedure *lb_create_dummy_procedure(lbModule *m, String link_name, Type *type);
gb_internal void lb_begin_procedure_body(lbProcedure *p);
gb_internal void lb_end_procedure_body(lbProcedure *p);
gb_internal unsigned lb_no_alias_data_pointers(Entity *e);

gb_internal lbAddr lb_find_or_generate_context_ptr(lbProcedure *p);
gb_internal lbContextData *lb_push_context_onto_stack(lbProcedure *p, lbAddr ctx);
gb_internal lbContextData *lb_push_context_onto_stack_from_implicit_parameter(lbProcedure *p);


gb_internal lbAddr lb_add_global_generated_from_procedure(lbProcedure *p, Type *type, lbValue value={});
gb_internal lbAddr lb_add_global_generated_with_name(lbModule *m, Type *type, lbValue value, String name, Entity **entity_=nullptr);
gb_internal String   lb_value_name(LLVMValueRef value);
gb_internal gbString lb_global_name(lbModule *m, char const *prefix, String owner, u32 index);
gb_internal LLVMValueRef lb_add_private_constant(lbModule *m, char const *name, LLVMValueRef value, unsigned alignment);
gb_internal lbAddr lb_add_local(lbProcedure *p, Type *type, Entity *e=nullptr, bool zero_init=true, bool force_no_init=false);

gb_internal bool lb_lifetime_markers_enabled(void);
gb_internal void lb_add_lifetime_local(lbProcedure *p, LLVMValueRef ptr, Type *type);
gb_internal void lb_emit_lifetime_ends(lbProcedure *p, lbDeferExitKind kind, lbBlock *block);

gb_internal void lb_add_foreign_library_path(lbModule *m, Entity *e);

gb_internal lbValue lb_typeid(lbModule *m, Type *type);

gb_internal bool    lb_is_plain_load(lbModule *m, LLVMValueRef value);
gb_internal lbValue lb_address_from_load_or_generate_local(lbProcedure *p, lbValue value);
gb_internal i64     lb_known_value_address_alignment(lbProcedure *p, lbValue value, lbValue ptr, i64 assumed);
gb_internal lbValue lb_aligned_address_from_load_or_generate_local(lbProcedure *p, lbValue value);
gb_internal lbValue lb_address_from_load(lbProcedure *p, lbValue value);
gb_internal void    lb_add_defer_node(lbProcedure *p, isize scope_index, Ast *stmt);
gb_internal lbAddr lb_add_local_generated(lbProcedure *p, Type *type, bool zero_init);

gb_internal lbWrites lb_writes_since_load(lbProcedure *p, LLVMValueRef load);
gb_internal lbValue  lb_address_of_load_to_read(lbProcedure *p, lbValue value);

gb_internal lbValue lb_emit_runtime_call(lbProcedure *p, char const *c_name, Array<lbValue> const &args);


gb_internal lbValue lb_emit_ptr_offset(lbProcedure *p, lbValue ptr, lbValue index);
gb_internal lbValue lb_const_ptr_offset(lbModule *m, lbValue ptr, lbValue index);
gb_internal lbValue lb_string_elem(lbProcedure *p, lbValue string);
gb_internal lbValue lb_string_len(lbProcedure *p, lbValue string);
gb_internal lbValue lb_cstring_len(lbProcedure *p, lbValue value);
gb_internal lbValue lb_array_elem(lbProcedure *p, lbValue array_ptr);
gb_internal lbValue lb_slice_elem(lbProcedure *p, lbValue slice);
gb_internal lbValue lb_slice_len(lbProcedure *p, lbValue slice);
gb_internal lbValue lb_dynamic_array_elem(lbProcedure *p, lbValue da);
gb_internal lbValue lb_dynamic_array_len(lbProcedure *p, lbValue da);
gb_internal lbValue lb_dynamic_array_cap(lbProcedure *p, lbValue da);
gb_internal lbValue lb_dynamic_array_allocator(lbProcedure *p, lbValue da);
gb_internal lbValue lb_fixed_capacity_dynamic_array_len(lbProcedure *p, lbValue da);
gb_internal lbValue lb_map_len(lbProcedure *p, lbValue value);
gb_internal lbValue lb_map_cap(lbProcedure *p, lbValue value);
gb_internal lbValue lb_soa_struct_len(lbProcedure *p, lbValue value);
gb_internal void lb_emit_increment(lbProcedure *p, lbValue addr);
gb_internal lbValue lb_emit_select(lbProcedure *p, lbValue cond, lbValue x, lbValue y);

gb_internal lbValue lb_emit_mul_add(lbProcedure *p, lbValue a, lbValue b, lbValue c, Type *t);

gb_internal void lb_fill_slice(lbProcedure *p, lbAddr const &slice, lbValue base_elem, lbValue len);

gb_internal lbValue lb_type_info(lbProcedure *p, Type *type);

gb_internal lbValue lb_find_or_add_entity_string(lbModule *m, String const &str, bool custom_link_section);
gb_internal lbValue lb_generate_anonymous_proc_lit(lbModule *m, Ast *expr, lbProcedure *parent = nullptr);

gb_internal bool lb_is_const(lbValue value);
gb_internal bool lb_is_const_or_global(lbValue value);
gb_internal bool lb_is_const_nil(lbValue value);
gb_internal String lb_get_const_string(lbModule *m, lbValue value);

gb_internal lbValue lb_generate_local_array(lbProcedure *p, Type *elem_type, i64 count, bool zero_init=true);
gb_internal lbValue lb_generate_global_array(lbModule *m, Type *elem_type, i64 count, String prefix, i64 id);
gb_internal lbValue lb_gen_map_key_hash(lbProcedure *p, lbValue const &map_ptr, lbValue key, lbValue *key_ptr_);
gb_internal lbValue lb_gen_map_cell_info_ptr(lbModule *m, Type *type);
gb_internal lbValue lb_gen_soa_field_sizes_ptr(lbModule *m, Type *type);
gb_internal lbValue lb_gen_map_info_ptr(lbModule *m, Type *map_type);

gb_internal lbValue lb_internal_dynamic_map_get_ptr(lbProcedure *p, lbValue const &map_ptr, lbValue const &key);
gb_internal void    lb_internal_dynamic_map_set(lbProcedure *p, lbValue const &map_ptr, Type *map_type, lbValue const &map_key, lbValue const &map_value, Ast *node);
gb_internal lbValue lb_dynamic_map_reserve(lbProcedure *p, lbValue const &map_ptr, isize const capacity, TokenPos const &pos);

gb_internal lbValue lb_find_procedure_value_from_entity(lbModule *m, Entity *e);
gb_internal lbValue lb_find_value_from_entity(lbModule *m, Entity *e);

gb_internal void lb_store_type_case_implicit(lbProcedure *p, Ast *clause, lbValue value, bool is_default_case);
gb_internal lbAddr lb_store_range_stmt_val(lbProcedure *p, Ast *stmt_val, lbValue value);

gb_internal lbValue lb_handle_param_value(lbProcedure *p, Type *parameter_type, ParameterValue const &param_value, TypeProc *procedure_type, Ast *call_expression);

gb_internal lbValue lb_equal_proc_for_type(lbModule *m, Type *type);
gb_internal lbValue lb_hasher_proc_for_type(lbModule *m, Type *type);
gb_internal lbValue lb_emit_conv(lbProcedure *p, lbValue value, Type *t);

gb_internal LLVMMetadataRef lb_debug_type(lbModule *m, Type *type);

gb_internal lbValue lb_emit_count_ones(lbProcedure *p, lbValue x, Type *type);
gb_internal lbValue lb_emit_count_zeros(lbProcedure *p, lbValue x, Type *type);
gb_internal lbValue lb_emit_count_trailing_zeros(lbProcedure *p, lbValue x, Type *type);
gb_internal lbValue lb_emit_count_leading_zeros(lbProcedure *p, lbValue x, Type *type);
gb_internal lbValue lb_emit_reverse_bits(lbProcedure *p, lbValue x, Type *type);

gb_internal lbValue lb_emit_bit_set_card(lbProcedure *p, lbValue x);

gb_internal void lb_mem_zero_addr(lbProcedure *p, LLVMValueRef ptr, Type *type);

gb_internal void lb_build_nested_proc(lbProcedure *p, AstProcLit *pd, Entity *e);
gb_internal lbValue lb_emit_logical_binary_expr(lbProcedure *p, TokenKind op, Ast *left, Ast *right, Type *type);
gb_internal lbValue lb_build_cond(lbProcedure *p, Ast *cond, lbBlock *true_block, lbBlock *false_block);

gb_internal LLVMValueRef llvm_const_named_struct(lbModule *m, Type *t, LLVMValueRef *values, isize value_count_);
gb_internal LLVMValueRef llvm_const_slice_with_type(lbModule *m, Type *t, LLVMValueRef data, LLVMValueRef len);
gb_internal LLVMValueRef llvm_const_named_struct_internal(lbModule *m, LLVMTypeRef t, LLVMValueRef *values, isize value_count_);
gb_internal void lb_cache_entity_input(lbModule *m, Entity *e);
gb_internal void lb_cache_rtti_input(lbModule *m, u64 id, isize index);
gb_internal void lb_fp_load(lbModule *m, lbModule *owner);
gb_internal void lb_fp_runtime_location(lbProcedure *p, TokenPos pos);
gb_internal void lb_reference_global(lbModule *m, lbModule *owner, Entity *e, String const &name);
gb_internal void lb_set_entity_from_other_modules_linkage_correctly(lbModule *other_module, Entity *e, String const &name);
gb_internal void lb_set_separate_modules_visibility(LLVMValueRef value, Entity *e);

gb_internal lbValue lb_expr_untyped_const_to_typed(lbModule *m, Ast *expr, Type *t);
gb_internal bool lb_is_expr_untyped_const(Ast *expr);

gb_internal LLVMValueRef llvm_alloca(lbProcedure *p, LLVMTypeRef llvm_type, isize alignment, char const *name = "");
gb_internal void lb_position_before_decls_end(lbProcedure *p);

gb_internal void lb_mem_zero_ptr(lbProcedure *p, LLVMValueRef ptr, Type *type, unsigned alignment);

gb_internal void lb_emit_init_context(lbProcedure *p, lbAddr addr);

gb_internal lbBranchBlocks lb_lookup_branch_blocks(lbProcedure *p, Ast *ident);

gb_internal lbStructFieldRemapping lb_get_struct_remapping(lbModule *m, Type *t);
gb_internal i32 lb_convert_struct_index(lbModule *m, Type *t, i32 index);
gb_internal LLVMTypeRef lb_type_padding_filler(lbModule *m, i64 padding, i64 padding_align);

gb_internal LLVMValueRef llvm_basic_shuffle(lbProcedure *p, LLVMValueRef vector, LLVMValueRef mask);

gb_internal LLVMValueRef lb_call_intrinsic(lbProcedure *p, const char *name, LLVMValueRef* args, unsigned arg_count, LLVMTypeRef* types, unsigned type_count);
gb_internal void lb_mem_copy_overlapping(lbProcedure *p, lbValue dst, lbValue src, lbValue len, bool is_volatile=false);
gb_internal void lb_mem_copy_non_overlapping(lbProcedure *p, lbValue dst, lbValue src, lbValue len, bool is_volatile=false);
gb_internal LLVMValueRef lb_mem_zero_ptr_internal(lbProcedure *p, LLVMValueRef ptr, LLVMValueRef len, unsigned alignment, bool is_volatile);
gb_internal LLVMValueRef lb_mem_zero_ptr_internal(lbProcedure *p, LLVMValueRef ptr, usize len, unsigned alignment, bool is_volatile);

gb_internal bool lb_const_has_misaligned_pointer(LLVMTargetDataRef td, LLVMValueRef c, u64 offset, u64 base_align);
gb_internal void lb_add_attribute_to_proc(lbModule *m, LLVMValueRef proc_value, char const *name, u64 value=0);
gb_internal void lb_add_target_attributes_to_proc(lbModule *m, LLVMValueRef proc_value);

gb_internal gb_inline i64 lb_max_zero_init_size(void) {
	if (build_context.metrics.os == TargetOs_darwin && build_context.metrics.arch == TargetArch_arm64) {
		// https://github.com/odin-lang/Odin/issues/6347
		return cast(i64)(4*build_context.int_size);
	} else {
		return cast(i64)(8);
	}
}

gb_internal LLVMTypeRef OdinLLVMGetArrayElementType(LLVMTypeRef type);
gb_internal LLVMTypeRef OdinLLVMGetVectorElementType(LLVMTypeRef type);

gb_internal bool lb_global_variable_has_constant_init(Entity *e, DeclInfo *decl);
gb_internal String lb_filepath_ll_for_module(lbModule *m);
gb_internal bool lb_emit_llvm_file(lbModule *m);
gb_internal int lb_module_cmp(lbModule *x, lbModule *y);

gb_internal LLVMTypeRef lb_type_internal_for_procedures_raw(lbModule *m, Type *type);

gb_internal lbValue lb_emit_source_code_location_as_global_ptr(lbProcedure *p, String const &procedure, TokenPos const &pos);

gb_internal LLVMMetadataRef lb_debug_location_from_token_pos(lbProcedure *p, TokenPos pos);

gb_internal LLVMTypeRef llvm_array_type(LLVMTypeRef ElementType, uint64_t ElementCount) {
	return LLVMArrayType2(ElementType, ElementCount);
}

gb_internal lbValue lb_emit_struct_iv(lbProcedure *p, lbValue agg, lbValue field, i32 index);
gb_internal lbValue lb_build_struct_value(lbProcedure *p, Type *type, lbValue *fields, isize count);
gb_internal lbValue lb_make_slice_value(lbProcedure *p, Type *slice_type, lbValue elem, lbValue len);
gb_internal lbValue lb_make_string_value(lbProcedure *p, Type *string_type, lbValue elem, lbValue len);


gb_internal String lb_internal_gen_name_from_type(char const *prefix, Type *type);


gb_internal unsigned lb_metadata_kind(lbModule *m, String const &name);
gb_internal void lb_set_metadata_custom_u64(lbModule *m, LLVMValueRef v_ref, String name, u64 value);
gb_internal u64 lb_get_metadata_custom_u64(lbModule *m, LLVMValueRef v_ref, String name);

#define LB_STARTUP_RUNTIME_PROC_NAME   "__$startup_runtime"
#define LB_CLEANUP_RUNTIME_PROC_NAME   "__$cleanup_runtime"
#define LB_TYPE_INFO_DATA_NAME         "__$type_info_data"
#define LB_TYPE_INFO_TYPES_NAME        "__$type_info_types_data"
#define LB_TYPE_INFO_NAMES_NAME        "__$type_info_names_data"
#define LB_TYPE_INFO_OFFSETS_NAME      "__$type_info_offsets_data"
#define LB_TYPE_INFO_FIELD_FLAGS_NAME  "__$type_info_field_flags_data"
#define LB_TYPE_INFO_TAGS_NAME         "__$type_info_tags_data"
#define LB_TYPE_INFO_ENUM_INDICES_NAME "__$type_info_enum_indices"



enum lbCallingConventionKind : unsigned {
	lbCallingConvention_C = 0,
	lbCallingConvention_Fast = 8,
	lbCallingConvention_Cold = 9,
	lbCallingConvention_GHC = 10,
	lbCallingConvention_HiPE = 11,
	lbCallingConvention_WebKit_JS = 12,
	lbCallingConvention_AnyReg = 13,
	lbCallingConvention_PreserveMost = 14,
	lbCallingConvention_PreserveAll = 15,
	lbCallingConvention_Swift = 16,
	lbCallingConvention_CXX_FAST_TLS = 17,
	lbCallingConvention_PreserveNone = 21,
	lbCallingConvention_FirstTargetCC = 64,
	lbCallingConvention_X86_StdCall = 64,
	lbCallingConvention_X86_FastCall = 65,
	lbCallingConvention_ARM_APCS = 66,
	lbCallingConvention_ARM_AAPCS = 67,
	lbCallingConvention_ARM_AAPCS_VFP = 68,
	lbCallingConvention_MSP430_INTR = 69,
	lbCallingConvention_X86_ThisCall = 70,
	lbCallingConvention_PTX_Kernel = 71,
	lbCallingConvention_PTX_Device = 72,
	lbCallingConvention_SPIR_FUNC = 75,
	lbCallingConvention_SPIR_KERNEL = 76,
	lbCallingConvention_Intel_OCL_BI = 77,
	lbCallingConvention_X86_64_SysV = 78,
	lbCallingConvention_Win64 = 79,
	lbCallingConvention_X86_VectorCall = 80,
	lbCallingConvention_HHVM = 81,
	lbCallingConvention_HHVM_C = 82,
	lbCallingConvention_X86_INTR = 83,
	lbCallingConvention_AVR_INTR = 84,
	lbCallingConvention_AVR_SIGNAL = 85,
	lbCallingConvention_AVR_BUILTIN = 86,
	lbCallingConvention_AMDGPU_VS = 87,
	lbCallingConvention_AMDGPU_GS = 88,
	lbCallingConvention_AMDGPU_PS = 89,
	lbCallingConvention_AMDGPU_CS = 90,
	lbCallingConvention_AMDGPU_KERNEL = 91,
	lbCallingConvention_X86_RegCall = 92,
	lbCallingConvention_AMDGPU_HS = 93,
	lbCallingConvention_MSP430_BUILTIN = 94,
	lbCallingConvention_AMDGPU_LS = 95,
	lbCallingConvention_AMDGPU_ES = 96,
	lbCallingConvention_AArch64_VectorCall = 97,
	lbCallingConvention_AArch64_SVE_VectorCall = 98,
	lbCallingConvention_WASM_EmscriptenInvoke = 99,
	lbCallingConvention_MaxID = 1023,
};

lbCallingConventionKind const lb_calling_convention_map[ProcCC_MAX] = {
	lbCallingConvention_C,            // ProcCC_Invalid,
	lbCallingConvention_C,            // ProcCC_Odin,
	lbCallingConvention_C,            // ProcCC_Contextless,
	lbCallingConvention_C,            // ProcCC_CDecl,
	lbCallingConvention_X86_StdCall,  // ProcCC_StdCall,
	lbCallingConvention_X86_FastCall, // ProcCC_FastCall,

	lbCallingConvention_C,            // ProcCC_None,
	lbCallingConvention_C,            // ProcCC_Naked,
	lbCallingConvention_C,            // ProcCC_InlineAsm,

	lbCallingConvention_Win64,        // ProcCC_Win64,
	lbCallingConvention_X86_64_SysV,  // ProcCC_SysV,

	lbCallingConvention_PreserveNone,  // ProcCC_PreserveNone,
	lbCallingConvention_PreserveMost,  // ProcCC_PreserveMost,
	lbCallingConvention_PreserveAll,   // ProcCC_PreserveAll,

	lbCallingConvention_X86_VectorCall, // ProcCC_VectorCall,

	lbCallingConvention_C,             // ProcCC_COM, see lb_com_base_calling_convention
};

gb_internal lbCallingConventionKind lb_calling_convention_kind(ProcCallingConvention cc);

enum : LLVMDWARFTypeEncoding {
	LLVMDWARFTypeEncoding_Address = 1,
	LLVMDWARFTypeEncoding_Boolean = 2,
	LLVMDWARFTypeEncoding_ComplexFloat = 3,
	LLVMDWARFTypeEncoding_Float = 4,
	LLVMDWARFTypeEncoding_Signed = 5,
	LLVMDWARFTypeEncoding_SignedChar = 6,
	LLVMDWARFTypeEncoding_Unsigned = 7,
	LLVMDWARFTypeEncoding_UnsignedChar = 8,
	LLVMDWARFTypeEncoding_ImaginaryFloat = 9,
	LLVMDWARFTypeEncoding_PackedDecimal = 10,
	LLVMDWARFTypeEncoding_NumericString = 11,
	LLVMDWARFTypeEncoding_Edited = 12,
	LLVMDWARFTypeEncoding_SignedFixed = 13,
	LLVMDWARFTypeEncoding_UnsignedFixed = 14,
	LLVMDWARFTypeEncoding_DecimalFloat = 15,
	LLVMDWARFTypeEncoding_Utf = 16,
	LLVMDWARFTypeEncoding_LoUser = 128,
	LLVMDWARFTypeEncoding_HiUser = 255
};


enum {
	DW_TAG_array_type       = 1,
	DW_TAG_enumeration_type = 4,
	DW_TAG_structure_type   = 19,
	DW_TAG_typedef          = 22,
	DW_TAG_union_type       = 23,
	DW_TAG_vector_type      = 259,
	DW_TAG_subroutine_type  = 21,
	DW_TAG_inheritance      = 28,
};


enum : LLVMAttributeIndex {
	LLVMAttributeIndex_ReturnIndex = 0u,
	LLVMAttributeIndex_FunctionIndex = ~0u,
	LLVMAttributeIndex_FirstArgIndex = 1,
};


gb_global char const *llvm_linkage_strings[] = {
	"external linkage",
	"available externally linkage",
	"link once any linkage",
	"link once odr linkage",
	"link once odr auto hide linkage",
	"weak any linkage",
	"weak odr linkage",
	"appending linkage",
	"internal linkage",
	"private linkage",
	"dllimport linkage",
	"dllexport linkage",
	"external weak linkage",
	"ghost linkage",
	"common linkage",
	"linker private linkage",
	"linker private weak linkage"
};

#define ODIN_METADATA_IS_PACKED str_lit("odin-is-packed")
#define ODIN_METADATA_MIN_ALIGN str_lit("odin-min-align")
#define ODIN_METADATA_MAX_ALIGN str_lit("odin-max-align")
#define ODIN_METADATA_CALL_TEMP str_lit("odin-call-temp")
