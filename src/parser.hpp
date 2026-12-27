struct Ast;
struct Scope;
struct Type;
struct Entity;
struct DeclInfo;
struct AstFile;
struct AstPackage;

enum AddressingMode : u8 {
	Addressing_Invalid   = 0,        // invalid addressing mode
	Addressing_NoValue   = 1,        // no value (void in C)
	Addressing_Value     = 2,        // computed value (rvalue)
	Addressing_Context   = 3,        // context value
	Addressing_Variable  = 4,        // addressable variable (lvalue)
	Addressing_Constant  = 5,        // constant
	Addressing_Type      = 6,        // type
	Addressing_Builtin   = 7,        // built-in procedure
	Addressing_ProcGroup = 8,        // procedure group (overloaded procedure)
	Addressing_MapIndex  = 9,        // map index expression -
	                                 //         lhs: acts like a Variable
	                                 //         rhs: acts like OptionalOk
	Addressing_OptionalOk    = 10,   // rhs: acts like a value with an optional boolean part (for existence check)
	Addressing_OptionalOkPtr = 11,   // rhs: same as OptionalOk but the value is a pointer
	Addressing_SoaVariable   = 12,   // Struct-Of-Arrays indexed variable

	Addressing_SwizzleValue    = 13, // Swizzle indexed value
	Addressing_SwizzleVariable = 14, // Swizzle indexed variable
};

gb_global String const addressing_mode_strings[] = {
	str_lit("Invalid"),
	str_lit("NoValue"),
	str_lit("Value"),
	str_lit("Context"),
	str_lit("Variable"),
	str_lit("Constant"),
	str_lit("Type"),
	str_lit("Builtin"),
	str_lit("ProcGroup"),
	str_lit("MapIndex"),
	str_lit("OptionalOk"),
	str_lit("OptionalOkPtr"),
	str_lit("SoaVariable"),
	str_lit("SwizzleValue"),
	str_lit("SwizzleVariable"),
};

struct TypeAndValue {
	Type *         type;
	AddressingMode mode;
	bool           is_lhs; // Debug info
	ExactValue     value;
};

gb_internal ExactValue const *alloc_tav_value(ExactValue const &value) {
	if (value.kind == ExactValue_Invalid && value.variant_type == nullptr) {
		return nullptr;
	}
	ExactValue *v = permanent_alloc_item<ExactValue>();
	*v = value;
	return v;
}

struct AstTypeAndValue {
	Type *            type;
	AddressingMode    mode;
	bool              is_lhs;    // Debug info
	ExactValue const *value_ptr; // nullptr if there is no value

	ExactValue const &value() const {
		if (value_ptr != nullptr) {
			return *value_ptr;
		}
		return empty_exact_value;
	}

	void set_value(ExactValue const &value) {
		value_ptr = alloc_tav_value(value);
	}
};


enum ParseFileError {
	ParseFile_None,

	ParseFile_WrongExtension,
	ParseFile_InvalidFile,
	ParseFile_EmptyFile,
	ParseFile_Permission,
	ParseFile_NotFound,
	ParseFile_InvalidToken,
	ParseFile_GeneralError,
	ParseFile_FileTooLarge,
	ParseFile_DirectoryAlreadyExists,
	ParseFile_Outside,

	ParseFile_Count,
};

struct CommentGroup {
	Slice<Token> list; // Token_Comment
};


enum PackageKind {
	Package_Normal,
	Package_Runtime,
	Package_Init,
	Package_Builtin,
};

struct ImportedFile {
	AstPackage *pkg;
	FileInfo    fi;
	TokenPos    pos; // import
	isize       index;
};

enum AstFileFlag : u32 {
	AstFile_IsPrivatePkg = 1<<0,
	AstFile_IsPrivateFile = 1<<1,

	AstFile_IsLazy    = 1<<4,

	AstFile_NoInstrumentation = 1<<5,
};

enum AstDelayQueueKind {
	AstDelayQueue_Import,
	AstDelayQueue_Expr,
	AstDelayQueue_COUNT,
};

struct AstFile {
	i32          id;
	i32          index_in_pkg; // once the package's files are sorted by name, see `check_create_file_scopes`
	u32          flags;
	AstPackage * pkg;
	Scope *      scope;

	Ast *        pkg_decl;

	String       fullpath;
	String       filename;
	String       directory;
	std::atomic<String *> debug_checksum; // the backend's MD5 of the source as hex, made when debug info first needs it

	Tokenizer    tokenizer;
	Array<Token> lookahead; // read by peeking, before the parser reaches them
	isize        lookahead_index;
	isize        token_count;
	isize        curr_token_index;
	Token        first_token;
	Token        curr_token;
	Token        prev_token; // previous non-comment
	TokenPos     invalid_token_pos;
	Array<Token> token_edits; // for `-strip-semicolon`
	Token        package_token;
	String       package_name;

	u64          vet_flags;
	u64          feature_flags;
	u64          analysis_flags;
	bool         vet_flags_set;
	bool         feature_flags_set;
	bool         analysis_flags_set;

	// >= 0: In Expression
	// <  0: In Control Clause
	// NOTE(bill): Used to prevent type literals in control clauses
	isize        expr_level;
	bool         allow_newline; // Only valid for expr_level == 0
	bool         allow_range;   // NOTE(bill): Ranges are only allowed in certain cases
	bool         allow_in_expr; // NOTE(bill): in expression are only allowed in certain cases
	bool         in_foreign_block;
	bool         allow_type;
	bool         in_when_statement;

	i32          nesting_depth; // the AST level of the node being parsed
	i32          nesting_peak;  // the deepest AST level reached so far

	isize total_file_decl_count;
	isize delayed_decl_count;

	Slice<Ast *> decls;
	Array<Ast *> imports; // 'import'
	isize        directive_count;

	Ast *          curr_proc;
	Ast *          literal_owner;
	i32            literal_count;
	isize          error_count;

	CommentGroup *lead_comment;     // Comment (block) before the decl
	CommentGroup *line_comment;     // Comment after the semicolon
	CommentGroup *docs;             // current docs
	Array<CommentGroup *> comments; // All the comments!

	// This is effectively a queue but does not require any multi-threading capabilities
	Array<Ast *> delayed_decls_queues[AstDelayQueue_COUNT];

	std::atomic<isize> seen_load_directive_count;

#define PARSER_MAX_FIX_COUNT 6
	isize    fix_count;
	TokenPos fix_prev_pos;

	struct LLVMOpaqueMetadata *llvm_metadata;
	struct LLVMOpaqueMetadata *llvm_metadata_scope;

	//// Profiling /////

	f64            time_to_load;        // seconds
	f64            time_to_parse;       // seconds, tokenizing included, setting up the decls excluded
	f64            time_to_setup_decls; // seconds, mostly finding and adding the imported packages
	u64            cpu_time_to_load;
	u64            cpu_time_to_parse;
	u64            cpu_time_to_setup_decls;

	//// Semantic Checking /////

	Array<struct Entity *> collected_entities;
	bool                   collected_entities_out_of_order;

	Array<struct Entity *> type_alias_candidates; // see `correct_type_aliases_in_package`
};

enum AstForeignFileKind {
	AstForeignFile_Invalid,

	AstForeignFile_S, // Source,

	AstForeignFile_COUNT
};

struct AstForeignFile {
	AstForeignFileKind kind;
	String source;
};


struct AstPackageExportedEntity {
	Ast *identifier;
	Entity *entity;
};

struct AstPackage {
	PackageKind           kind;
	isize                 id;
	String                name;
	String                fullpath;
	Array<AstFile *>      files;
	Array<AstForeignFile> foreign_files;
	bool                  is_single_file;
	isize                 order;

	std::atomic<isize>    files_to_parse; // and one more until they are all added, see `parser_package_file_done`

	BlockingMutex         files_mutex;
	BlockingMutex         foreign_files_mutex;
	BlockingMutex         name_mutex;

	// NOTE(bill): This must be a MPMCQueue
	MPMCQueue<AstPackageExportedEntity> exported_entity_queue;

	// NOTE(bill): Created/set in checker
	Scope *   scope;
	DeclInfo *decl_info;
	bool      is_extra;
};


struct Parser {
	String                 init_fullpath;

	StringMap<AstPackage *> imported_files;
	BlockingMutex          imported_files_mutex;

	Array<AstPackage *>    packages;
	BlockingMutex          packages_mutex;

	std::atomic<isize>     file_to_process_count;
	std::atomic<isize>     total_token_count;
	std::atomic<isize>     total_line_count;

	std::atomic<isize>     total_seen_load_directive_count;

	WorkerTaskProc *       package_parsed_proc; // if set, a task for each package once its files are parsed
};

struct ParserWorkerData {
	Parser *parser;
	ImportedFile imported_file;
};

struct ForeignFileWorkerData {
	Parser *parser;
	ImportedFile imported_file;
	AstForeignFileKind foreign_kind;
};






enum ProcInlining : u8 {
	ProcInlining_none      = 0,
	ProcInlining_inline    = 1,
	ProcInlining_no_inline = 2,
};

enum ProcTailing : u8 {
	ProcTailing_none      = 0,
	ProcTailing_must_tail = 1,
};

enum ProcTag {
	ProcTag_bounds_check    = 1<<0,
	ProcTag_no_bounds_check = 1<<1,
	ProcTag_type_assert     = 1<<2,
	ProcTag_no_type_assert  = 1<<3,

	ProcTag_require_results = 1<<4,
	ProcTag_optional_ok     = 1<<5,
	ProcTag_optional_allocator_error = 1<<6,
};

enum ProcCallingConvention : i32 {
	ProcCC_Invalid     = 0,
	ProcCC_Odin        = 1,
	ProcCC_Contextless = 2,
	ProcCC_CDecl       = 3,
	ProcCC_StdCall     = 4,
	ProcCC_FastCall    = 5,

	ProcCC_None        = 6,
	ProcCC_Naked       = 7,

	ProcCC_InlineAsm   = 8,

	ProcCC_Win64       = 9,
	ProcCC_SysV        = 10,

	ProcCC_PreserveNone = 11,
	ProcCC_PreserveMost = 12,
	ProcCC_PreserveAll  = 13,

	ProcCC_VectorCall   = 14,

	ProcCC_COM          = 15,

	ProcCC_MAX,


	ProcCC_ForeignBlockDefault = -1,
};

gb_global char const *proc_calling_convention_strings[ProcCC_MAX] = {
	"",
	"odin",
	"contextless",
	"cdecl",
	"stdcall",
	"fastcall",
	"none",
	"naked",
	"inlineasm",
	"win64",
	"sysv",
	"preserve/none",
	"preserve/most",
	"preserve/all",
	"vectorcall",
	"com",
};

gb_internal ProcCallingConvention default_calling_convention(void) {
	if (build_context.bedrock) {
		// return ProcCC_Contextless;
	}
	return ProcCC_Odin;
}

enum StateFlag : u8 {
	StateFlag_bounds_check    = 1<<0,
	StateFlag_no_bounds_check = 1<<1,
	StateFlag_type_assert     = 1<<2,
	StateFlag_no_type_assert  = 1<<3,

	StateFlag_bounds_check_proven = 1<<4, // the bounds check of this index or slice expression itself passes, see check_escape.cpp

	StateFlag_SelectorCallExpr = 1<<5,
	StateFlag_DirectiveWasFalse = 1<<6,

	StateFlag_BeenHandled = 1<<7,
};

enum ViralStateFlag : u8 {
	ViralStateFlag_ContainsDeferredProcedure = 1<<0,
	ViralStateFlag_ContainsOrBreak           = 1<<1,
	ViralStateFlag_ContainsOrReturn          = 1<<2,
};


enum FieldFlag : u32 {
	FieldFlag_NONE      = 0,
	FieldFlag_ellipsis  = 1<<0,
	FieldFlag_using     = 1<<1,
	FieldFlag_no_alias  = 1<<2,
	FieldFlag_c_vararg  = 1<<3,

	FieldFlag_const     = 1<<5,
	FieldFlag_any_int   = 1<<6,
	FieldFlag_subtype   = 1<<7,
	FieldFlag_by_ptr    = 1<<8,
	FieldFlag_no_broadcast = 1<<9, // disallow array programming

	FieldFlag_no_capture  = 1<<11,
	FieldFlag_soa_split   = 1<<12,

	// Internal use by the parser only
	FieldFlag_Tags      = 1<<15,
	FieldFlag_Results   = 1<<16,


	FieldFlag_Unknown   = 1u<<30,
	FieldFlag_Invalid   = 1u<<31,

	// Parameter List Restrictions
	FieldFlag_Signature = FieldFlag_ellipsis|FieldFlag_using|FieldFlag_no_alias|FieldFlag_c_vararg|
	                      FieldFlag_const|FieldFlag_any_int|FieldFlag_by_ptr|FieldFlag_no_broadcast|
	                      FieldFlag_no_capture,

	FieldFlag_Struct    = FieldFlag_using|FieldFlag_subtype|FieldFlag_soa_split|FieldFlag_Tags,
};

enum StmtAllowFlag {
	StmtAllowFlag_None    = 0,
	StmtAllowFlag_In      = 1<<0,
	StmtAllowFlag_Label   = 1<<1,
};

enum UnionTypeKind : u8 {
	UnionType_Normal     = 0,
	UnionType_no_nil     = 2,
	UnionType_shared_nil = 3,

	UnionType_COUNT
};

gb_global char const *union_type_kind_strings[UnionType_COUNT] = {
	"(normal)",
	"#maybe",
	"#no_nil",
	"#shared_nil",
};

struct AstSplitArgs {
	Slice<Ast *> positional;
	Slice<Ast *> named;
};

// A base the body writes through (e.g. `out` of `out[i] = x`, or `p` of `p.x = y`), which the loop over the snapshot reads once
struct AstRangeSnapshotTarget {
	Ast *        base;
	Slice<Ast *> uses; // the occurrences of it the body writes through
};

// What the body of a range loop over an array with a header writes, when nothing else in it could change the header,
// see `escape_range_snapshots`
struct AstRangeSnapshot {
	bool                          writes_elems; // through the loop's value
	Slice<i32>                    columns;      // of an #soa array, those the body writes
	Slice<Entity *>               outer;        // the outer locals and globals
	Slice<AstRangeSnapshotTarget> targets;
	Slice<Entity *>               calls;        // the procedures the body calls, which must write nothing outside their own memory
	Slice<Ast *>                  bound_reads;  // of an #unroll(N) range, what its upper bound reads
};

enum AsmMemoryOperandKind : u8 {
	AsmMemoryOperand_Default,
	AsmMemoryOperand_Pre,
	AsmMemoryOperand_Post,
	AsmMemoryOperand_COUNT
};

struct AsmMemClassify {
	Ast * base;
	Ast * index;
	Ast * scale;
	Token scale_op;
	Ast * label; // IP-relative disp, if any
	i64   disp_total;
	bool  has_disp_const;
	bool  ok;
};

#define AST_KINDS \
	AST_KIND(Ident,          "identifier",      struct { \
		Token                 token;    \
		std::atomic<Entity *> entity;   \
		u32                   hash;     \
		InternedString        interned; \
	}) \
	AST_KIND(Implicit,       "implicit",        Token) \
	AST_KIND(Uninit,         "uninitialized value", Token) \
	AST_KIND(BasicLit,       "basic literal",   struct { \
		Token token; \
	}) \
	AST_KIND(BasicDirective, "basic directive", struct { \
		Token token; \
		Token name; \
	}) \
	AST_KIND(Ellipsis,       "ellipsis", struct { \
		Token    token; \
		Ast *expr; \
	}) \
	AST_KIND(ProcGroup, "procedure group", struct { \
		Token        token; \
		Token        open;  \
		Token        close; \
		Slice<Ast *> args;  \
	}) \
	AST_KIND(AsmGroup, "asm group", struct { \
		Token        token; \
		Token        open;  \
		Token        close; \
		Slice<Ast *> args;  \
	}) \
	AST_KIND(ProcLit, "procedure literal", struct { \
		Ast *literal_owner; \
		i32 literal_index; \
		Ast *type; \
		Ast *body; \
		u64  tags; \
		ProcInlining inlining; \
		ProcTailing  tailing; \
		Token where_token; \
		Slice<Ast *> where_clauses; \
		DeclInfo *decl; \
	}) \
	AST_KIND(CompoundLit, "compound literal", struct { \
		Ast *type; \
		Slice<Ast *> elems; \
		Token open, close; \
		i64 max_count; \
		Ast *tag; \
		Type *soa_backing; /*the #soa[N]T an #soa[]T literal is a slice of*/ \
	}) \
	AST_KIND(AsmTemplate, "asm template", struct { \
		Token        token;            \
		Ast *        signature;        \
		Slice<Ast *> specs;            \
		Slice<Ast *> clobbers;         \
		Slice<Ast *> instructions;     \
		Token        end;              \
		Entity *     anonymous_entity; \
	}) \
	AST_KIND(AsmRegister, "asm register", struct { \
		Token token; \
		Token name;  \
		Token flag;  \
	}) \
	AST_KIND(AsmSpec, "asm specification", struct { \
		Ast *        name;       \
		Ast *        tied_name;  \
		Ast *        type;       \
		Ast *        value;      \
		Array<Ast *> directives; \
	}) \
	AST_KIND(AsmClobber, "asm clobber", struct { \
		Token token; \
		Token name;  \
		Ast * value; \
	}) \
	AST_KIND(AsmLabelDecl, "asm label declaration", struct { \
		Token token; \
		Ast * name;  \
	}) \
	AST_KIND(AsmInstruction, "asm instruction", struct { \
		Ast *        name;     \
		Slice<Ast *> operands; \
		u16 mnemonic;          \
		u8  suffix_flags;      \
		i32 valid_form_index;  \
		struct AsmInstructionFacts *facts; \
	}) \
	AST_KIND(AsmMemoryTerm, "asm memory term", struct { \
		Token op;       \
		Ast * operand;  \
		Token scale_op; \
		Ast * scale;    \
	}) \
	AST_KIND(AsmMemoryOperand, "asm memory operand", struct { \
		AsmMemoryOperandKind kind;       \
		Token          open;             \
		Ast *          segment_override; \
		Slice<Ast *>   terms;            \
		AsmMemClassify classify;         \
		Ast *          type;             \
		Token          close;            \
	}) \
	AST_KIND(AsmRegisterGroup, "asm register group", struct { \
		Token        open;        \
		Array<Ast *> registers;   \
		Token        range_token; \
		Token        close;       \
		Ast *        type;        \
	}) \
	AST_KIND(AsmDirective, "asm directive", struct { \
		Token        token;    \
		Token        name;     \
		Slice<Ast *> operands; \
	}) \
AST_KIND(_ExprBegin,  "",  bool) \
	AST_KIND(BadExpr,      "bad expression",         struct { Token begin, end; }) \
	AST_KIND(TagExpr,      "tag expression",         struct { Token token, name; Ast *expr; }) \
	AST_KIND(UnaryExpr,    "unary expression",       struct { Token op; Ast *expr; }) \
	AST_KIND(BinaryExpr,   "binary expression",      struct { Token op; Ast *left, *right; } ) \
	AST_KIND(ParenExpr,    "parentheses expression", struct { Ast *expr; Token open, close; }) \
	AST_KIND(SelectorExpr, "selector expression",    struct { \
		Token token; \
		Ast *expr, *selector; \
		u8 swizzle_count; /*maximum of 4 components, if set, count >= 2*/ \
		u8 swizzle_indices; /*2 bits per component*/ \
		bool is_bit_field; \
		bool is_soa_column; \
		bool is_soa_split_view; \
	}) \
	AST_KIND(ImplicitSelectorExpr, "implicit selector expression",    struct { Token token; Ast *selector; }) \
	AST_KIND(SelectorCallExpr, "selector call expression", struct { \
		Token token; \
		Ast *expr, *call;  \
		bool modified_call; \
	}) \
	AST_KIND(IndexExpr,    "index expression",       struct { Ast *expr, *index; Token open, close; }) \
	AST_KIND(DerefExpr,    "dereference expression", struct { Ast *expr; Token op; }) \
	AST_KIND(SliceExpr,    "slice expression", struct { \
		Ast *expr; \
		Token open, close; \
		Token interval; \
		Ast *low, *high; \
	}) \
	AST_KIND(CallExpr,     "call expression", struct { \
		Ast *        proc; \
		Slice<Ast *> args; \
		Token        open; \
		Token        close; \
		Token        ellipsis; \
		ProcInlining inlining; \
		ProcTailing  tailing; \
		bool         optional_ok_one; \
		bool         was_selector; \
		AstSplitArgs *split_args; \
		Entity *entity_procedure_of; \
		Type *objc_super_target; /* objc_super(): the object's type before it was converted to the superclass */ \
	}) \
	AST_KIND(FieldValue,      "field value",              struct { Token eq; Ast *field, *value; }) \
	AST_KIND(EnumFieldValue,  "enum field value",         struct { \
		Ast *name;          \
		Ast *value;         \
		CommentGroup *docs; \
		CommentGroup *comment; \
	}) \
	AST_KIND(TernaryIfExpr,   "ternary if expression",    struct { Ast *x, *cond, *y; }) \
	AST_KIND(TernaryWhenExpr, "ternary when expression",  struct { Ast *x, *cond, *y; }) \
	AST_KIND(OrElseExpr,      "or_else expression",       struct { Ast *x; Token token; Ast *y; }) \
	AST_KIND(OrReturnExpr,    "or_return expression",     struct { Ast *expr; Token token; }) \
	AST_KIND(OrBranchExpr,    "or branch expression",     struct { Ast *expr; Token token; Ast *label; }) \
	AST_KIND(TypeAssertion, "type assertion", struct { \
		Ast *expr; \
		Token dot; \
		Ast *type; \
		Type *type_hint; \
		bool ignores[2]; \
		bool optional_ok; \
	}) \
	AST_KIND(TypeCast,      "type cast",           struct { Token token; Ast *type, *expr; }) \
	AST_KIND(AutoCast,      "auto_cast",           struct { Token token; Ast *expr; }) \
	AST_KIND(MatrixIndexExpr, "matrix index expression",       struct { Ast *expr, *row_index, *column_index; Token open, close; }) \
AST_KIND(_ExprEnd,       "", bool) \
AST_KIND(_StmtBegin,     "", bool) \
	AST_KIND(BadStmt,    "bad statement",                 struct { Token begin, end; }) \
	AST_KIND(EmptyStmt,  "empty statement",               struct { Token token; }) \
	AST_KIND(ExprStmt,   "expression statement",          struct { Ast *expr; } ) \
	AST_KIND(AssignStmt, "assign statement", struct { \
		Token op; \
		Slice<Ast *> lhs, rhs; \
	}) \
AST_KIND(_ComplexStmtBegin, "", bool) \
	AST_KIND(BlockStmt, "block statement", struct { \
		Scope *scope; \
		i32 scope_index; \
		Slice<Ast *> stmts; \
		Ast *label;         \
		Token open, close; \
	}) \
	AST_KIND(IfStmt, "if statement", struct { \
		Scope *scope; \
		i32 scope_index; \
		Token token;     \
		Ast *label;      \
		Ast * init;      \
		Ast * cond;      \
		Ast * body;      \
		Ast * else_stmt; \
	}) \
	AST_KIND(WhenStmt, "when statement", struct { \
		Token token; \
		Ast *cond; \
		Ast *body; \
		Ast *else_stmt; \
		bool is_cond_determined; \
		bool determined_cond; \
	}) \
	AST_KIND(ReturnStmt, "return statement", struct { \
		Token token; \
		Slice<Ast *> results; \
	}) \
	AST_KIND(ForStmt, "for statement", struct { \
		Scope *scope; \
		i32 scope_index; \
		Token token; \
		Ast *label; \
		Ast *init; \
		Ast *cond; \
		Ast *post; \
		Ast *body; \
		Slice<Ast *> unroll_args; \
	}) \
	AST_KIND(RangeStmt, "range statement", struct { \
		Scope *scope; \
		i32 scope_index; \
		Token token; \
		Ast *label; \
		Ast *init; \
		Slice<Ast *> vals; \
		Token in_token; \
		Ast *expr; \
		Ast *body; \
		bool reverse; \
		Token unroll_token; \
		Slice<Ast *> unroll_args; \
		AstRangeSnapshot *snapshot; \
	}) \
	AST_KIND(CaseClause, "case clause", struct { \
		Scope *scope; \
		i32 scope_index; \
		Token token;             \
		Slice<Ast *> list;   \
		Slice<Ast *> stmts;  \
		Entity *implicit_entity; \
	}) \
	AST_KIND(SwitchStmt, "switch statement", struct { \
		Scope *scope; \
		i32 scope_index; \
		Token token;  \
		Ast *label;   \
		Ast *init;    \
		Ast *tag;     \
		Ast *body;    \
		bool partial; \
	}) \
	AST_KIND(TypeSwitchStmt, "type switch statement", struct { \
		Scope *scope; \
		i32 scope_index; \
		Token token; \
		Ast *label;  \
		Ast *tag;    \
		Ast *body;   \
		bool partial; \
	}) \
	AST_KIND(DeferStmt,  "defer statement",  struct { Token token; Ast *stmt; }) \
	AST_KIND(BranchStmt, "branch statement", struct { Token token; Ast *label; }) \
	AST_KIND(UsingStmt,  "using statement",  struct { \
		Token token; \
		Slice<Ast *> list; \
	}) \
AST_KIND(_ComplexStmtEnd, "", bool) \
AST_KIND(_StmtEnd,        "", bool) \
AST_KIND(_DeclBegin,      "", bool) \
	AST_KIND(BadDecl,     "bad declaration",     struct { Token begin, end; }) \
	AST_KIND(ForeignBlockDecl, "foreign block declaration", struct { \
		Token token;             \
		Ast *foreign_library;    \
		Ast *body;               \
		Array<Ast *> attributes; \
		CommentGroup *docs;      \
	}) \
	AST_KIND(Label, "label", struct { 	\
		Token token; \
		Ast *name; \
	}) \
	AST_KIND(ValueDecl, "value declaration", struct { \
		Slice<Ast *> names;       \
		Ast *        type;        \
		Slice<Ast *> values;      \
		Array<Ast *> attributes;  \
		CommentGroup *docs;       \
		CommentGroup *comment;    \
		bool          is_using;   \
		bool          is_mutable; \
	}) \
	AST_KIND(PackageDecl, "package declaration", struct { \
		Token token;           \
		Token name;            \
		CommentGroup *docs;    \
		CommentGroup *comment; \
	}) \
	AST_KIND(ImportDecl, "import declaration", struct { \
		AstPackage *package;    \
		Token    token;         \
		Token    relpath;       \
		String   fullpath;      \
		String   spelled_path;  \
		Token    import_name;   \
		Array<Ast *> attributes;  \
		CommentGroup *docs;     \
		CommentGroup *comment;  \
	}) \
	AST_KIND(ForeignImportDecl, "foreign import declaration", struct { \
		Token    token;           \
		Slice<Ast *> filepaths;   \
		bool multiple_filepaths;  \
		Token    library_name;    \
		String   collection_name; \
		Slice<String> fullpaths;  \
		Array<Ast *> attributes;  \
		CommentGroup *docs;       \
		CommentGroup *comment;    \
	}) \
AST_KIND(_DeclEnd,   "", bool) \
	AST_KIND(Attribute, "attribute", struct { \
		Token token;        \
		Slice<Ast *> elems; \
		Token open, close;  \
	}) \
	AST_KIND(Field, "field", struct { \
		Slice<Ast *> names;         \
		Ast *        type;          \
		Ast *        default_value; \
		Token        tag;           \
		u32              flags;     \
		CommentGroup *   docs;      \
		CommentGroup *   comment;   \
	}) \
	AST_KIND(BitFieldField, "bit field field", struct { \
		Ast *         name;     \
		Ast *         type;     \
		Ast *         bit_size; \
		Token         tag;      \
		CommentGroup *docs;     \
		CommentGroup *comment;  \
	}) \
	AST_KIND(FieldList, "field list", struct { \
		Token token;       \
		Slice<Ast *> list; \
	}) \
AST_KIND(_TypeBegin, "", bool) \
	AST_KIND(TypeidType, "typeid", struct { \
		Token token; \
		Ast *specialization; \
	}) \
	AST_KIND(HelperType, "helper type", struct { \
		Token token; \
		Ast *type; \
	}) \
	AST_KIND(DistinctType, "distinct type", struct { \
		Token token; \
		Ast *type; \
	}) \
	AST_KIND(PolyType, "polymorphic type", struct { \
		Token token; \
		Ast * type;  \
		Ast * specialization;  \
	}) \
	AST_KIND(ProcType, "procedure type", struct { \
		Scope *scope; \
		i32 scope_count; \
		i32 literal_count; \
		Token token;   \
		Ast *params;  \
		Ast *results; \
		u64 tags;    \
		ProcCallingConvention calling_convention; \
		bool generic; \
		bool diverging; \
	}) \
	AST_KIND(PointerType, "pointer type", struct { \
		Token token; \
		Ast *type;   \
		Ast *tag;    \
	}) \
	AST_KIND(RelativeType, "relative type", struct { \
		Ast *tag; \
		Ast *type; \
	}) \
	AST_KIND(MultiPointerType, "multi pointer type", struct { \
		Token token; \
		Ast *type; \
	}) \
	AST_KIND(ArrayType, "array type", struct { \
		Token token; \
		Ast *count; \
		Ast *elem; \
		Ast *tag;  \
	}) \
	AST_KIND(DynamicArrayType, "dynamic array type", struct { \
		Token token; \
		Ast *elem;   \
		Ast *tag;    \
	}) \
	AST_KIND(FixedCapacityDynamicArrayType, "fixed capacity dynamic array type", struct { \
		Token token;   \
		Ast *capacity; \
		Ast *elem;     \
		Ast *tag;      \
	}) \
	AST_KIND(StructType, "struct type", struct { \
		Scope *scope; \
		i32 scope_index; \
		Token token;                \
		Slice<Ast *> fields;        \
		isize field_count;          \
		Ast *polymorphic_params;    \
		Ast *align;                 \
		Ast *min_field_align;       \
		Ast *max_field_align;       \
		Token where_token;          \
		Slice<Ast *> where_clauses; \
		bool is_packed;             \
		bool is_raw_union;          \
		bool is_no_copy;            \
		bool is_all_or_none;        \
		bool is_simple;             \
	}) \
	AST_KIND(UnionType, "union type", struct { \
		Scope *scope; \
		i32 scope_index; \
		Token        token;         \
		Slice<Ast *> variants;      \
		Ast *polymorphic_params;    \
		Ast *        align;         \
		UnionTypeKind kind;       \
		Token where_token;          \
		Slice<Ast *> where_clauses; \
	}) \
	AST_KIND(EnumType, "enum type", struct { \
		Scope *scope; \
		i32 scope_index; \
		Token        token; \
		Ast *        base_type; \
		Slice<Ast *> fields; /* FieldValue */ \
		bool         is_using; \
	}) \
	AST_KIND(BitSetType, "bit set type", struct { \
		Token token; \
		Ast * elem;  \
		Ast * underlying; \
	}) \
	AST_KIND(BitFieldType, "bit field type", struct { \
		Scope *scope; \
		i32 scope_index; \
		Token token; \
		Ast * backing_type;  \
		Token open; \
		Slice<Ast *> fields; /* BitFieldField */ \
		Token close; \
	}) \
	AST_KIND(MapType, "map type", struct { \
		Token token; \
		Ast *count; \
		Ast *key; \
		Ast *value; \
	}) \
	AST_KIND(MatrixType, "matrix type", struct { \
		Token token;       \
		Ast *row_count;    \
		Ast *column_count; \
		Ast *elem;         \
		bool is_row_major; \
	}) \
AST_KIND(_TypeEnd,  "", bool)

enum AstKind : u16 {
	Ast_Invalid,
#define AST_KIND(_kind_name_, ...) GB_JOIN2(Ast_, _kind_name_),
	AST_KINDS
#undef AST_KIND
	Ast_COUNT,
};

gb_global String const ast_strings[] = {
	{cast(u8 *)"invalid node", gb_size_of("invalid node")},
#define AST_KIND(_kind_name_, name, ...) {cast(u8 *)name, gb_size_of(name)-1},
	AST_KINDS
#undef AST_KIND
};


#define AST_KIND(_kind_name_, name, ...) typedef __VA_ARGS__ GB_JOIN2(Ast, _kind_name_);
	AST_KINDS
#undef AST_KIND


gb_global isize const ast_variant_sizes[] = {
	0,
#define AST_KIND(_kind_name_, name, ...) gb_size_of(GB_JOIN2(Ast, _kind_name_)),
	AST_KINDS
#undef AST_KIND
};

struct AstCommonStuff {
	AstKind         kind; // u16
	u8              state_flags;
	std::atomic<u8> viral_state_flags;
	i32             file_id;
	AstTypeAndValue tav;
};

struct Ast {
	AstKind         kind; // u16
	u8              state_flags;
	std::atomic<u8> viral_state_flags;
	i32             file_id;
	AstTypeAndValue tav;

	// IMPORTANT NOTE(bill): This must be at the end since the AST is allocated to be size of the variant
	union {
#define AST_KIND(_kind_name_, name, ...) GB_JOIN2(Ast, _kind_name_) _kind_name_;
	AST_KINDS
#undef AST_KIND
	};


	// NOTE(bill): I know I dislike methods but this is hopefully a temporary thing
	// for refactoring purposes
	gb_inline AstFile *file() const {
		// NOTE(bill): This doesn't need to call get_ast_file_from_id which
		return global_files[this->file_id];
	}
	gb_inline AstFile *thread_safe_file() const {
		return thread_safe_get_ast_file_from_id(this->file_id);
	}
};


#define ast_node(n_, Kind_, node_) GB_JOIN2(Ast, Kind_) *n_ = &(node_)->Kind_; gb_unused(n_); GB_ASSERT_MSG((node_)->kind == GB_JOIN2(Ast_, Kind_), \
	"expected '%.*s' got '%.*s'", \
	LIT(ast_strings[GB_JOIN2(Ast_, Kind_)]), LIT(ast_strings[(node_)->kind]))
#define case_ast_node(n_, Kind_, node_) case GB_JOIN2(Ast_, Kind_): { ast_node(n_, Kind_, node_);
#ifndef case_end
#define case_end } break;
#endif


gb_internal gb_inline bool is_ast_expr(Ast *node) {
	return gb_is_between(node->kind, Ast__ExprBegin+1, Ast__ExprEnd-1);
}
gb_internal gb_inline bool is_ast_stmt(Ast *node) {
	return gb_is_between(node->kind, Ast__StmtBegin+1, Ast__StmtEnd-1);
}
gb_internal gb_inline bool is_ast_complex_stmt(Ast *node) {
	return gb_is_between(node->kind, Ast__ComplexStmtBegin+1, Ast__ComplexStmtEnd-1);
}
gb_internal gb_inline bool is_ast_decl(Ast *node) {
	return gb_is_between(node->kind, Ast__DeclBegin+1, Ast__DeclEnd-1);
}
gb_internal gb_inline bool is_ast_type(Ast *node) {
	return gb_is_between(node->kind, Ast__TypeBegin+1, Ast__TypeEnd-1);
}
gb_internal gb_inline bool is_ast_when_stmt(Ast *node) {
	return node->kind == Ast_WhenStmt;
}

gb_internal gb_inline gbAllocator ast_allocator(AstFile *f) {
	return permanent_allocator();
}

gb_internal Ast *alloc_ast_node(AstFile *f, AstKind kind);

gb_internal gbString expr_to_string(Ast *expression);
gb_internal bool allow_field_separator(AstFile *f);


gb_internal void parse_enforce_tabs(AstFile *f);