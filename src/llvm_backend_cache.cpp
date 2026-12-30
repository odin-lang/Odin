// ODNC manifest layout, in file order (host byte order).
//
// File header (lbCacheHeader, 16 bytes)
//     u8   magic[4];              "ODNC"
//     u16  kind;                  lbCacheHeader_Manifest
//     u16  version;               Format version
//     u64  checksum;              Hash of all bytes following this header
//
// Manifest header (lbCacheManifestHeader)
//     u64  config;                Build configuration fingerprint
//     u64  dependency_count;      Number of dependency kinds
//     u64  module_count;          Number of modules
//     For each dependency kind
//         u8   length;            Name length in bytes
//         u8   name[length];      No terminator
//     Zero-pad the entire name table to the next 8-byte boundary.
//
// Module directory (one entry per module)
//     u64  id;                    Stable module identity
//     u64  globals_hash;          Fingerprint of the module's globals
//
// Module records (one per directory entry, in directory order)
//     u64  key;                   Module fingerprint
//     u64  object_hash;           Hash of the cached object
//     For each dependency kind, in name table order
//         u64  word_count;        Number of 64-bit words in this list
//         u64  data[word_count];  Dependency data
//
// The name table is shared by all modules. Each record has one list per
// name, even when empty (word_count = 0). Loads and References use indices
// into this file's module directory to identify the owning module.

enum lbCacheHeaderKind : u16 {
	lbCacheHeader_Invalid  = 0,
	lbCacheHeader_Manifest = 1,
};

struct lbCacheHeader {
	char              magic[4];
	lbCacheHeaderKind kind;
	u16               version;
	u64               checksum;
};
GB_STATIC_ASSERT(gb_size_of(lbCacheHeader) == 16);

gb_global lbCacheHeader const lb_manifest_header = {
	{'O', 'D', 'N', 'C'},
	lbCacheHeader_Manifest,
	1, // Format version
	0, // Payload checksum
};

// Names identify list encodings on disk. Give incompatible encodings new names.
#define LB_CACHE_DEPENDENCIES \
	LB_CACHE_DEP(Inputs)           /* Lowering inputs that must still exist                 */ \
	LB_CACHE_DEP(Checksums)        /* Patchable CodeView file checksums                     */ \
	LB_CACHE_DEP(Loads)            /* Directory indices of #load owners                     */ \
	LB_CACHE_DEP(Types)            /* Shared debug type requests                            */ \
	LB_CACHE_DEP(Views)            /* Debug visualisation strings                           */ \
	LB_CACHE_DEP(Calls)            /* Direct writes and callees                             */ \
	LB_CACHE_DEP(Roots)            /* Read-only analysis roots                              */ \
	LB_CACHE_DEP(Queries)          /* Procedure IDs and read-only answers                   */ \
	LB_CACHE_DEP(References)       /* Owner indices and symbol hashes                       */ \
	LB_CACHE_DEP(Linkage)          /* Incoming symbol references                            */ \
	LB_CACHE_DEP(Locations)        /* Procedures that emitted runtime locations             */ \
	LB_CACHE_DEP(Overlay)          /* Baseline object, module context and procedure records */ \
	LB_CACHE_DEP(Patch)            /* Edit key and object hash relative to the baseline     */ \
	LB_CACHE_DEP(ObjC)             /* Class, selector and ivar requests                     */ \
	LB_CACHE_DEP(GlibcDefinitions) /* Indices of glibc names defined after optimization     */

enum lbCacheDependency {
#define LB_CACHE_DEP(k) lbCache_##k,
	LB_CACHE_DEPENDENCIES
#undef LB_CACHE_DEP
	lbCache_COUNT,
};

gb_global String const lb_cache_dependency_names[] = {
#define LB_CACHE_DEP(k) str_lit(#k),
	LB_CACHE_DEPENDENCIES
#undef LB_CACHE_DEP
};

// The length byte takes the place of the string literal's terminator.
#define LB_CACHE_DEP(k) static_assert(sizeof(#k)-1 <= 255, "ODNC name too long");
LB_CACHE_DEPENDENCIES
#undef LB_CACHE_DEP

#define LB_CACHE_DEP(k) + sizeof(#k)
enum {LB_CACHE_NAME_BYTES = 0 LB_CACHE_DEPENDENCIES};
#undef LB_CACHE_DEP
#undef LB_CACHE_DEPENDENCIES

struct lbCacheManifestHeader {
	u64 config;
	u64 dependency_count;
	u64 module_count;
	u8  names[(LB_CACHE_NAME_BYTES+7) & ~7];
};

gb_internal void lb_cache_write_header(Array<u64> *words, u64 config, u64 module_count) {
	lbCacheManifestHeader header = {};
	header.config           = config;
	header.dependency_count = lbCache_COUNT;
	header.module_count     = module_count;

	u8 *p = header.names;
	for (String name : lb_cache_dependency_names) {
		*p++ = cast(u8)name.len;
		gb_memcopy(p, name.text, name.len);
		p += name.len;
	}
	array_resize(words, gb_size_of(header)/gb_size_of(u64));
	gb_memcopy(words->data, &header, gb_size_of(header));
}

gb_internal bool lb_cache_read_header(lbCacheManifestHeader *header, u64 config, lbCacheDependency *order) {
	if (header->config != config || header->dependency_count != lbCache_COUNT) {
		return false;
	}

	bool seen[lbCache_COUNT] = {};

	u8 *p = header->names;
	u8 *end = p + LB_CACHE_NAME_BYTES;
	for (isize i = 0; i < lbCache_COUNT; i++) {
		if (p == end) {
			return false;
		}

		u8 len = *p++;
		if (len == 0 || len > end-p) {
			return false;
		}

		String name = make_string(p, len);
		p += len;

		isize kind = 0;
		while (kind < lbCache_COUNT && lb_cache_dependency_names[kind] != name) {
			kind++;
		}
		if (kind == lbCache_COUNT || seen[kind]) {
			return false;
		}

		seen[kind] = true;
		order[i] = cast(lbCacheDependency)kind;
	}

	for (/**/; p < header->names+gb_size_of(header->names); p++) {
		if (*p != 0) {
			return false;
		}
	}
	return true;
}

// Both diagnostics and object reuse start with the same pre-IR module key.
enum lbFingerprintResult {
	lbFingerprint_Empty,
	lbFingerprint_Verified,
	lbFingerprint_Changed,
	lbFingerprint_New,
	lbFingerprint_Unnecessary,
	lbFingerprint_Missed,
	lbFingerprint_Error,
	lbFingerprint_Reused,
	lbFingerprint_Generated,
	lbFingerprint_IRChanged,
	lbFingerprint_COUNT,
};

struct lbCacheRecord {
	Fingerprint key;
	u64         object;
	Array<u64>  deps[lbCache_COUNT];
};

struct lbProcedureSample {
	lbProcedure *proc;
	lbProcedure *helper; // Split no-alias body, timed with its wrapper
	u64          ticks;
	isize        first_rtti;
	isize        end_rtti;
};

// Each record is followed by copy_count possible inline dependencies.
struct lbOverlayRecord {
	u64 id;
	u64 owner;
	u64 body;
	u64 locations;
	u64 emission;
	u64 machine;
	u64 storage;
	u64 copy_count;
};
gb_global isize const LB_OVERLAY_RECORD_WORDS = gb_size_of(lbOverlayRecord)/gb_size_of(u64);
GB_STATIC_ASSERT(LB_OVERLAY_RECORD_WORDS == 8);

enum lbOverlayDecision : u8 {
	lbOverlay_Module, // Default until the complete module baseline has matched
	lbOverlay_Body,
	lbOverlay_Position,
	lbOverlay_Layout,
	lbOverlay_Inline,
	lbOverlay_Owner,
	lbOverlay_Keep,

	lbOverlay_COUNT
};

gb_global char const *const lb_overlay_decision_names[lbOverlay_COUNT] = {
	"module",
	"body",
	"position",
	"layout",
	"inline",
	"owner",
	"keep"
};

struct lbOverlayProcedure {
	Entity    *entity; // A root can be lowered directly from its checked declaration.
	String     symbol;
	u64        owner; // Concrete enclosing procedure id, zero for a group root
	u64        body;
	u64        locations;
	u64        emission;
	u64        machine;
	u64        storage;
	bool       defined;
	u64        ticks;
	Slice<u64> copies;

	lbOverlayRecord const *previous;
	lbOverlayDecision      decision;
};

struct lbOverlayStats {
	isize selected;
	isize compared;
	isize tables;
	isize dependencies;
	isize bytes;
	isize full_bytes;
	u64   prepare_ticks;
	u64   emit_ticks;
	u64   full_ticks;
};

struct lbOverlaySymbolKind {
	bool retained;
	bool weak;
};

struct lbOverlaySymbol {
	String              name;
	lbOverlaySymbolKind kind;
};

struct lbOverlayLink {
	String                  baseline;
	String                  reference;
	String                  patch;
	Slice<lbOverlaySymbol>  symbols;
};

struct lbOverlayModule {
	lbModule *                      patch;
	String                          candidate; // Independently generated object
	String                          patch_path;
	u64                             patch_key;
	Slice<String>                   statics; // Expected local static debug records
	Array<u64>                      baseline_calls;
	isize                           record_words; // End of the procedure records, before the optional call graph
	lbOverlayLink *                 link;
	lbOverlayStats                  stats;
	Fingerprint                     context;
	PtrMap<u64, lbOverlayProcedure> procedures; // Stable procedure id -> declaration and observations
	bool                            blocked;        // Current declarations or object cannot form a baseline
	bool                            shared_changed; // Previous shared inputs no longer match
	bool                            matched;        // All previous declarations still belong to this module
};

gb_internal lbOverlayProcedure *lb_overlay_lookup(lbOverlayModule *module, u64 id) {
	if (id == 0 || id == U64_MAX) {
		return nullptr;
	}
	return map_get(&module->procedures, id);
}

gb_internal void lb_overlay_object(lbModule *m, String object);
gb_internal bool lb_overlay_save(lbModule *m);

struct lbProcedureProfile {
	lbOverlayModule overlay;
	Array<lbProcedureSample> bodies;
	Array<u64>               rtti;
	gbString                 records;
	u64                      object_ticks;
};

struct lbModuleFingerprint {
	lbProcedureProfile                *profile;
	u64                                id;
	Fingerprint                        globals;
	Fingerprint                        all_locations; // Fallback for code without an independent declaration
	Array<u64>                         location_keys; // Sorted procedure keys plus the fallback
	lbCacheRecord                      previous;
	lbCacheRecord                      current;
	isize                              index;
	u64                                patched_object;
	bool                               candidate;
	String                             path;
	PtrMap<LLVMValueRef, Fingerprint>  read_only_decisions;
	gbString                           declarations;
	lbFingerprintResult                result;
};

struct lbChecksumChange {
	u64 *manifest_key;
	u64  replacement;
};

struct lbCacheLookup {
	lbModule               *module;
	Array<lbChecksumChange> changes;
};

#include "llvm_backend_codeview.cpp"

gb_internal u64 lb_fp_settings(lbGenerator *gen, Fingerprint settings) {
	fp_add(&settings, build_context.metrics.target_triplet);
	fp_add(&settings, build_context.optimization_level);
	fp_add(&settings, build_context.ODIN_DEBUG);
	fp_add(&settings, build_context.build_mode);
	fp_add(&settings, LLVM_VERSION_MAJOR);

	// #config sites and constant interfaces already fingerprint their resolved values.
	// Only unowned uses have to invalidate every module.
	auto config = array_make<u64>(temporary_allocator());
	FOR_PTR_SET(name, gen->info->global_config_deps) {
		Fingerprint entry = {};
		fp_add(&entry, make_string_c(name));
		fp_add(&entry, *map_get(&build_context.defined_values, name));
		array_add(&config, entry.hash);
	}
	fp_flush_set(&settings, config);

	if (glibc_version_is_given()) {
		auto bindings = gen->glibc_other_bindings;
		fp_bytes(&settings, bindings.data, bindings.count * gb_size_of(u64));
	}
	return settings.hash;
}

gb_internal void lb_fp_read_only_decision(lbModule *m, LLVMValueRef inst, lbReadOnlyDecision kind, bool result) {
	if (build_context.fingerprint_mode != Fingerprint_Diagnostics && !collect_procedure_profiles()) {
		return;
	}

	LLVMValueRef fn = LLVMGetBasicBlockParent(LLVMGetInstructionParent(inst));
	auto &decisions = m->fingerprint->read_only_decisions;
	Fingerprint *h = map_get(&decisions, fn);
	if (h == nullptr) {
		size_t len = 0;
		char const *name = LLVMGetValueName2(fn, &len);
		map_set(&decisions, fn, Fingerprint{});
		h = map_get(&decisions, fn);
		fp_bytes(h, name, len);
	}

	fp_add(h, kind);
	fp_add(h, result);
}

gb_internal String lb_fp_checksum(AstFile *file) {
#if LLVM_VERSION_MAJOR >= 22
	if (build_context.ODIN_DEBUG && file != nullptr) {
		return lb_debug_file_checksum(file);
	}
#endif
	return {};
}

gb_internal void lb_cache_input(lbModule *m, u64 key, bool checksum) {
	auto kind = checksum && lb_can_patch_codeview() ? lbCache_Checksums : lbCache_Inputs;
	array_add(&m->fingerprint->current.deps[kind], key);
}

// Lowering calls runtime procedures which nothing in the module names.
gb_internal void lb_cache_entity_input(lbModule *m, Entity *e) {
	// The backend makes the RTTI table itself. Each index into it is an input instead.
	if (lb_using_object_cache() && e != lb_global_type_info_data_entity) {
		lb_cache_input(m, e->interface_fingerprint.load(std::memory_order_relaxed));
	}
}

gb_internal u64 lb_rtti_key(u64 id, isize index) {
	Fingerprint h = {};
	fp_add(&h, id);
	fp_add(&h, index);
	return h.hash;
}

gb_internal void lb_cache_rtti_input(lbModule *m, u64 id, isize index) {
	if (lb_using_object_cache()) {
		lb_cache_input(m, lb_rtti_key(id, index));
	}
}

gb_internal void lb_fp_load(lbModule *m, lbModule *owner) {
	array_add(&m->fingerprint->current.deps[lbCache_Loads], cast(u64)owner->fingerprint->index);
}

gb_internal void lb_fp_procedure_locations(lbModuleFingerprint *fp, Array<Entity *> procedures) {
	if (procedures.count == 0) {
		return;
	}

	array_sort(procedures, llvm_global_entity_cmp);

	auto &keys = fp->location_keys;
	keys = array_make<u64>(permanent_allocator(), 0, procedures.count+1);

	for (Entity *e : procedures) {
		DeclFingerprint *decl = e->decl_info->fingerprint;
		fp_add(&fp->current.key, decl->hash);
		fp_add(&fp->all_locations, decl->locations);
		array_add(&keys, decl->locations);
	}

	array_add(&keys, fp->all_locations.hash);
	fp_sort_hashes(keys);
}

gb_internal void lb_fp_runtime_location(lbProcedure *p, TokenPos pos) {
	lbModuleFingerprint *fp = p->module->fingerprint;
	if (fp == nullptr) {
		return;
	}
	if (fp->profile != nullptr) {
		fp_position(&p->runtime_locations, pos);
	}

	if (fp->location_keys.count == 0 || (p->flags & lbProcedureFlag_Imported) != 0) {
		return;
	}

	Entity *e = p->entity;
	u64 key = fp->all_locations.hash;
	if (e != nullptr && e->kind == Entity_Procedure && fp_is_live_declaration(e)) {
		key = e->decl_info->fingerprint->locations;
	}

	auto &used = fp->current.deps[lbCache_Locations];
	if (used.count == 0 || used[used.count-1] != key) {
		array_add(&used, key);
	}
}

gb_internal bool lb_cache_locations_match(lbModuleFingerprint const *fp) {
	auto const &now = fp->location_keys;
	isize i = 0;
	for (u64 key : fp->previous.deps[lbCache_Locations]) {
		while (i < now.count && now[i] < key) {
			i++;
		}
		if (i == now.count || now[i] != key) {
			return false;
		}
	}
	return true;
}

gb_internal u64 lb_fp_module_key(lbModule *m) {
	lbModuleFingerprint *fp = m->fingerprint;
	auto &deps = fp->current.deps;
	auto &inputs    = deps[lbCache_Inputs];
	auto &loads     = deps[lbCache_Loads];
	auto &locations = deps[lbCache_Locations];
	if (inputs.count == 0 && fp->read_only_decisions.count == 0 && loads.count == 0 && locations.count == 0) {
		return fp->current.key.hash;
	}

	TEMPORARY_ALLOCATOR_GUARD();

	Fingerprint h = {};
	fp_add(&h, fp->current.key.hash);

	// Changing the resolved path can change the reference even for identical bytes.
	if (loads.count != 0) {
		auto symbols = array_make<String>(temporary_allocator(), 0, loads.count);
		for (u64 index : loads) {
			lbModule *owner = m->gen->all_modules[cast(isize)index];
			array_add(&symbols, make_string_c(owner->load_symbol));
		}
		array_sort(symbols, string_cmp);
		fp_add(&h, symbols.count);
		for (String name : symbols) {
			fp_add(&h, name);
		}
	}

	auto procedures = array_make<u64>(temporary_allocator(), 0, fp->read_only_decisions.count);
	for (auto const &entry : fp->read_only_decisions) {
		array_add(&procedures, entry.value.hash);
	}
	fp_add_sorted_hashes(&h, procedures);
	fp_add_sorted_hashes(&h, inputs);
	fp_flush_set(&h, locations);
	return h.hash;
}

gb_internal void lb_fp_debug_types(lbDebugTypesPart *part) {
	TEMPORARY_ALLOCATOR_GUARD();

	lbModule *m = part->m;
	Fingerprint h = {};
	fp_add(&h, m->fingerprint->current.key.hash);

	for (lbDebugNamedType const &type : part->homed) {
		fp_add(&h, type.name);
		fp_add(&h, fp_layout(type.type));
		if (type.type == t_typeid) {
			fp_add(&h, lb_debug_typeid_key(m->info));
		}
	}

	m->fingerprint->current.key = h;
}

gb_internal u64 lb_procedure_id(lbModule *m, Entity *e, String symbol) {
	Fingerprint h = {};
	if (e != nullptr && e->kind == Entity_Procedure && e->pkg != nullptr && !e->Procedure.is_foreign &&
	    (e->flags & EntityFlag_CustomLinkage_Internal) == 0) {
		fp_add(&h, e->pkg->fullpath);
	} else {
		fp_add(&h, m->fingerprint->id);
	}
	fp_add(&h, symbol);
	return h.hash;
}

gb_internal void lb_profile_record(lbModule *m, DeclInfo *decl, String symbol, u64 owner = 0, lbProcedureSample const *sample = nullptr);

struct lbFingerprintWork {
	Array<lbModule *>      modules;
	Slice<Array<Entity *>> entities;
	std::atomic<isize>     next;
};

gb_internal WORKER_TASK_PROC(lb_fp_modules_worker) {
	auto *work = cast(lbFingerprintWork *)data;

	for (;;) {
		isize i = work->next.fetch_add(1, std::memory_order_relaxed);
		if (i >= work->modules.count) {
			break;
		}

		TEMPORARY_ALLOCATOR_GUARD();

		lbModule *m = work->modules[i];
		Fingerprint *h = &m->fingerprint->current.key;
		if (m->load_file != nullptr) {
			fp_add(h, m->load_file->data);
			continue;
		}
		if (m->is_debug_types_module) {
			continue;
		}

		if (build_context.ODIN_DEBUG) {
			AstFile *file = lb_debug_compile_unit_file(m);
			if (file != nullptr) {
				fp_add(h, file->fullpath);
				if (!lb_using_object_cache() || build_context.metrics.os != TargetOs_windows) {
					fp_add(h, lb_fp_checksum(file));
				}
			}
		}

		auto &entities = work->entities[i];
		lbOverlayModule *overlay = nullptr;
		Array<u64> shared = {};
		if (build_context.internal_shadow_overlays) {
			overlay = &m->fingerprint->profile->overlay;
			overlay->context = *h;
			shared.allocator = temporary_allocator();
		}
		isize procedure_count = 0;

		auto facts = array_make<u64>   (temporary_allocator(), 0, entities.count);
		auto lines = array_make<String>(temporary_allocator());

		Array<u64> globals = {};
		globals.allocator = temporary_allocator();
		for (Entity *e : entities) {
			bool procedure = e->kind == Entity_Procedure && !e->Procedure.is_foreign;
			String source = e->file != nullptr ? e->file->fullpath : String{};
			Fingerprint decl = {};
			if (e->kind == Entity_Constant) {
				i64 value = 0;
				Type *type = lb_debug_constant(e, &value);
				if (type == nullptr) {
					continue;
				}

				fp_name(&decl, e);
				record_debug_type(type);
				fp_add(&decl, fp_type_id(type));
				fp_add(&decl, value);
			} else {
				DeclFingerprint *fp = e->decl_info->fingerprint;
				fp_add(&decl, fp->hash);
				if (build_context.ODIN_DEBUG || e->kind != Entity_Procedure) {
					fp_add(&decl, fp->locations);
				} else {
					// Compact the worker's scratch list as we consume it.
					entities[procedure_count++] = e;
				}
				if (m->fingerprint->profile != nullptr && procedure) {
					String symbol = lb_get_entity_name(m, e);
					lb_profile_record(m, e->decl_info, symbol);
					if (overlay != nullptr && fp->procedure != nullptr) {
						Fingerprint signature = {fp->procedure->interface_hash};
						fp_add(&signature, fp->procedure->abi);
						fp_add(&signature, symbol);
						fp_add(&signature, source);
						array_add(&shared, signature.hash);
					}
				}
			}

			String checksum = lb_fp_checksum(e->file);
			fp_add(&decl, e->token.string);
			fp_add(&decl, source);
			if (checksum.len != 0 && lb_can_patch_codeview()) {
				array_add(&m->fingerprint->current.deps[lbCache_Checksums], lb_fp_debug_source(source, checksum));
			} else {
				fp_add(&decl, checksum);
			}

			array_add(&facts, decl.hash);
			if (overlay != nullptr && !procedure) {
				array_add(&shared, decl.hash);
			}
			if (e->kind == Entity_Variable) {
				array_add(&globals, e->interface_fingerprint.load(std::memory_order_relaxed));
			}
			if (build_context.fingerprint_mode == Fingerprint_Diagnostics) {
				gbString line = gb_string_make_reserve(temporary_allocator(), 20 + e->token.string.len + source.len + checksum.len);
				line = gb_string_append_fmt(line, "%016llx\t%.*s\t%.*s\t%.*s\n",
				                            cast(unsigned long long)decl.hash, LIT(e->token.string), LIT(source), LIT(checksum));
				array_add(&lines, make_string_c(line));
			}
		}

		if (overlay != nullptr) {
			fp_add_sorted_hashes(&overlay->context, shared);
		}
		lb_fp_procedure_locations(m->fingerprint, array_slice(entities, 0, procedure_count));
		fp_unique_hashes(m->fingerprint->current.deps[lbCache_Checksums]);
		fp_add_sorted_hashes(h, facts);
		if (globals.count != 0) {
			fp_add_sorted_hashes(&m->fingerprint->globals, globals);
		}

		if (lines.count != 0) {
			array_sort(lines, string_cmp);
			gbString s = gb_string_make(heap_allocator(), "");
			for (String line : lines) {
				s = gb_string_append_length(s, line.text, line.len);
			}
			m->fingerprint->declarations = s;
		}
	}
	return 0;
}

gb_internal u64 lb_cache_module_id(lbModule *m) {
	Fingerprint h = {};
	fp_add(&h, m->file_stem);
	if (m->pkg != nullptr) {
		fp_add(&h, m->pkg->fullpath);
	}
	if (m->file != nullptr) {
		fp_add(&h, m->file->fullpath);
	}
	if (m->load_file != nullptr) {
		fp_add(&h, m->load_file->path);
	}
	return h.hash;
}

gb_internal bool lb_ensure_cache_directory(String dir) {
	if (check_if_exists_directory_otherwise_create(dir) || path_is_directory(dir)) {
		return true;
	}
	gb_printf_err("Cannot create fingerprint or object cache directory '%.*s'\n", LIT(dir));
	return false;
}

gb_internal void lb_init_module_fingerprint(lbModule *m, isize index, u64 id) {
	m->fingerprint = permanent_alloc_item<lbModuleFingerprint>();
	for (auto &list : m->fingerprint->current.deps) {
		list.allocator = permanent_allocator();
	}
	m->fingerprint->index = index;
	m->fingerprint->id = id;
	if (lb_using_object_cache()) {
		m->type_observer = permanent_alloc_item<TypeObserver>();
		m->type_observer->layouts = &m->fingerprint->current.deps[lbCache_Inputs];
	}
	if (collect_procedure_profiles()) {
		auto *profile = permanent_alloc_item<lbProcedureProfile>();
		profile->bodies.allocator = permanent_allocator();
		profile->rtti.allocator   = permanent_allocator();
		m->fingerprint->profile = profile;
	}
}

gb_internal void lb_fp_objc_startup(CheckerInfo *info, Fingerprint *h);

gb_internal bool lb_fingerprint_modules(lbGenerator *gen, Fingerprint args_fingerprint) {
	if (build_context.fingerprint_mode == Fingerprint_Diagnostics && !lb_ensure_cache_directory(build_context.fingerprint_dir)) {
		return false;
	}

	TEMPORARY_ALLOCATOR_GUARD();

	lbFingerprintWork work = {};
	work.modules  = gen->all_modules;
	work.entities = temporary_slice_make<Array<Entity *>>(work.modules.count);

	auto &modules = work.modules;
	u64 config = lb_fp_settings(gen, args_fingerprint);
	for_array(i, modules) {
		lbModule *m = modules[i];
		work.entities[i].allocator = temporary_allocator();
		lb_init_module_fingerprint(m, i, lb_cache_module_id(m));
		if (build_context.internal_profile_procedures) {
			m->fingerprint->profile->records = gb_string_make(heap_allocator(), "");
		}

		Fingerprint *h = &m->fingerprint->current.key;
		fp_add(h, config);
		fp_add(h, m->file_stem);
		if (m->pkg != nullptr) {
			fp_add(h, m->pkg->fullpath);
			DeclInfo *d = m->pkg->decl_info;
			if (d != nullptr && d->fingerprint != nullptr) {
				fp_add(h, d->fingerprint->hash);
				fp_add(h, d->fingerprint->locations);
			}
		}
		if (m->file != nullptr) {
			fp_add(h, m->file->fullpath);
		}
	}

	CheckerInfo *info        = gen->info;
	lbModule    *main_module = &gen->default_module;
	Entity      *table       = scope_lookup_current(info->runtime_package->scope, string_interner_insert(str_lit("type_table")));

	for (Entity *e : info->entities) {
		bool debug_constant = build_context.ODIN_DEBUG &&
		                      e->kind == Entity_Constant &&
		                      (e->scope->flags & ScopeFlag_File) != 0;
		if (!debug_constant && !fp_is_live_declaration(e)) {
			continue;
		}

		lbModule *m = e == table ? main_module : lb_module_of_entity(gen, e);
		record_debug_type(e->type);
		array_add(&work.entities[m->fingerprint->index], e);
	}

	if (build_context.ODIN_DEBUG) {
		for (auto const &entry : builtin_pkg->scope->elements) {
			Entity *e = entry.value;
			if (e != nullptr && e->kind == Entity_Constant && (e->flags & EntityFlag_Used) != 0) {
				lbModule *m = lb_module_of_entity(gen, e);
				array_add(&work.entities[m->fingerprint->index], e);
			}
		}
	}

	// Only startup needs the order of initializer runs across modules.
	Fingerprint *startup  = &main_module->fingerprint->current.key;
	lbModule    *previous = nullptr;

	for (DeclInfo *d : info->variable_init_order) {
		Entity *e = d->entity;
		if ((e->scope->flags & ScopeFlag_File) == 0 || e->min_dep_count.load() == 0) {
			continue;
		}

		lbModule    *m     = e == table ? main_module : lb_module_of_entity(gen, e);
		Fingerprint *owner = &m->fingerprint->current.key;

		fp_name(owner, e);
		if (d->init_expr != nullptr && !lb_global_variable_has_constant_init(e, d)) {
			bool first = previous != m;
			fp_add(owner, first);
			if (first) {
				String name = lb_get_entity_name(m, e);
				fp_add(owner, name);
				fp_add(startup, m->file_stem);
				fp_add(startup, name);
				previous = m;
			}
		}
	}

	if (build_context.ODIN_DEBUG) {
		if (gen->gdb_script.len != 0) {
			fp_add(startup, gen->gdb_script);
		}
		for (RaddbgTypeView const &view : info->raddbg_type_views) {
			fp_add(startup, fp_type_id(view.type));
			fp_add(startup, view.view);
		}
	}
	if (info->objc_class_implementations.count != 0 && build_context.metrics.os == TargetOs_darwin) {
		lb_fp_objc_startup(info, startup);
	}
	fp_name(startup, info->entry_point);

	Array<Entity *> const lists[] = {
		info->init_procedures,
		info->fini_procedures,
		info->testing_procedures
	};
	for (auto const &list : lists) {
		fp_add(startup, list.count);
		for (Entity *e : list) {
			fp_name(startup, e);
		}
	}

	// Include slot order, including holes.
	// The table itself lives in the default module, whereas the records can be spread over several other modules.
	for_array(i, info->type_info_types_hash_map) {
		TypeInfoPair tt = info->type_info_types_hash_map[i];
		fp_add(startup, tt.hash);

		if (tt.type != nullptr && tt.type != t_invalid) {
			lbModule    *m    = gen->type_info_modules[i % gen->type_info_modules.count];
			Fingerprint *part = &m->fingerprint->current.key;

			fp_add(part, i);
			fp_add(part, tt.hash);
			fp_add(part, fp_layout(tt.type));

			// NOTE(bill): The canonical type treats 'using' as a `#subtype`.
			// RTTI records both flags separately.
			if (tt.type->kind == Type_Struct) {
				for (Entity *field : tt.type->Struct.fields) {
					fp_add(part, lb_type_info_field_flags(field));
				}
			}

			if (tt.type->kind == Type_Named && build_context.source_code_location_info != SourceCodeLocationInfo_None) {
				Entity *e = tt.type->Named.type_name;
				fp_position(part, e->token.pos);
			}
		}
	}

	// A record only reached through a pointer can change without changing
	// the layout of the pointer or the canonical name used in a forward declaration.
	if (gen->debug_types_modules.count != 0) {
		auto records = array_make<u64>(temporary_allocator());
		for (Entity *e : info->entities) {
			if (e->kind == Entity_TypeName && fp_is_live_declaration(e)) {
				array_add(&records, fp_layout(e->type));
			}
		}
		Fingerprint types = {};
		fp_flush_set(&types, records);
		for (lbModule *m : gen->debug_types_modules) {
			fp_add(&m->fingerprint->current.key, types.hash);
		}
	}

	TaskGroup group = {};
	for (isize i = 0; i < global_thread_pool.threads.count; i++) {
		thread_pool_add_task(&group, lb_fp_modules_worker, &work);
	}
	thread_pool_wait(&group);

	return true;
}

// Diagnostic baselines keep the manifest, IR and object for inspection.
struct lbFingerprintFiles {
	String manifest;
	String object;
	String ir;
};

gb_internal lbFingerprintFiles lb_fp_files(String base) {
	return {
		concatenate_strings(temporary_allocator(), base, str_lit(".tsv")),
		concatenate_strings(temporary_allocator(), base, str_lit(".obj")),
		concatenate_strings(temporary_allocator(), base, str_lit(".ll")),
	};
}

gb_internal lbFingerprintResult lb_verify_object(lbModule *m, char const *module_ir) {
	String path = m->object_path;
	TEMPORARY_ALLOCATOR_GUARD();

	lbModuleFingerprint *fp = m->fingerprint;
	gbString manifest = gb_string_make(temporary_allocator(), "");
	manifest = gb_string_append_fmt(manifest, "%016llx\t%.*s\t%016llx\n",
	                                cast(unsigned long long)lb_fp_module_key(m), LIT(m->file_stem),
	                                cast(unsigned long long)fp->current.key.hash);
	if (fp->declarations != nullptr) {
		manifest = gb_string_append_length(manifest, fp->declarations, gb_string_length(fp->declarations));
	}

	String   base     = concatenate3_strings(temporary_allocator(), build_context.fingerprint_dir,
	                                         str_lit("/fp-"), m->file_stem);
	lbFingerprintFiles files = lb_fp_files(base);

	String current = cache_read_file(path);
	if (current.len == 0) {
		gb_printf_err("Cannot verify object '%.*s'\n", LIT(path));
		return lbFingerprint_Error;
	}

	lbFingerprintResult result = lbFingerprint_New;
	if (gb_file_exists(alloc_cstring(temporary_allocator(), files.manifest))) {
		String old       = cache_read_file(files.manifest);
		String reference = cache_read_file(files.object);
		if (old.len < 16 || reference.len == 0) {
			gb_printf_err("Incomplete fingerprint baseline '%.*s'\n", LIT(files.manifest));
			return lbFingerprint_Error;
		}

		bool same_key    = gb_memcompare(old.text, manifest, 16) == 0;
		bool same_object = current == reference;
		if (same_key && same_object) {
			return lbFingerprint_Verified;
		}

		if (same_key) {
			result = lbFingerprint_Missed;
			gb_printf_err("Fingerprint missed a change in '%.*s' (%.16s). Compare '%.*s' with its .actual files\n",
			              LIT(m->file_stem), manifest, LIT(base));
			files = lb_fp_files(concatenate_strings(temporary_allocator(), base, str_lit(".actual")));
		} else {
			result = same_object ? lbFingerprint_Unnecessary : lbFingerprint_Changed;
		}
	}

	if (!cache_write_file(files.ir, module_ir, gb_strlen(module_ir)) ||
	    !cache_write_file(files.object, current.text, current.len) ||
	    !cache_write_file(files.manifest, manifest, gb_string_length(manifest))) {
		gb_printf_err("Cannot write verification files for '%.*s'\n", LIT(base));
		return lbFingerprint_Error;
	}

	return result;
}

gb_internal bool lb_emit_diagnostic_object(lbModule *m) {
	// Emission can mutate the module. Capture the IR first.
	char *ir = LLVMPrintModuleToString(m->mod);
	defer (LLVMDisposeMessage(ir));

	if (!lb_emit_llvm_file(m)) {
		return false;
	}

	if (ir == nullptr) {
		gb_printf_err("Cannot capture LLVM IR for '%.*s'\n", LIT(m->file_stem));
		m->fingerprint->result = lbFingerprint_Error;
	} else {
		m->fingerprint->result = lb_verify_object(m, ir);
	}

	return true;
}

// A snapshot describes one complete build. Objects are immutable and may be
// shared between snapshots. Publish the manifest last, after all workers finish.
gb_internal bool lb_using_object_cache(void) {
	return build_context.fingerprint_mode == Fingerprint_ReuseObjects ||
	       build_context.fingerprint_mode == Fingerprint_VerifyObjects;
}

gb_internal bool lb_show_object_cache_stats(void) {
	return build_context.fingerprint_mode == Fingerprint_VerifyObjects ||
	       (build_context.fingerprint_mode == Fingerprint_ReuseObjects &&
	        (build_context.show_timings || build_context.show_debug_messages));
}

struct lbProjectCache {
	String dir;
	String manifest;
	gbFile lock;
	u64    compiler; // Rebuilding it can change any object without changing its version
	bool   patches_changed;
	bool   rebuild;  // A late change requires a new snapshot with no cache hits
	bool   sweep;    // Recover objects no longer accounted for by the previous manifest
};

gb_internal String lb_cache_project_directory(Checker *checker, String root) {
	// Flags which affect code generation replace this project's snapshot.
	// Keep independent targets, commands and output kinds side by side.
	String input = checker->parser->init_fullpath;
	Fingerprint id = {};
	fp_add(&id, input);
	fp_add(&id, checker->info.init_package->is_single_file);
	fp_add(&id, build_context.command_kind);
	fp_add(&id, build_context.metrics.os);
	fp_add(&id, build_context.metrics.arch);
	fp_add(&id, build_context.build_mode);

	String name = path_last_element_spelled(input);
	gbString path = gb_string_make(permanent_allocator(), "");
	path = gb_string_append_fmt(path, "%.*s/%.*s-%016llx", LIT(root), LIT(name), cast(unsigned long long)id.hash);
	return make_string_c(path);
}

gb_internal bool lb_cache_open(lbProjectCache *cache, Checker *checker) {
	TEMPORARY_ALLOCATOR_GUARD();
	String root = build_context.fingerprint_dir;
	if (root.len == 0) {
		root = cache_base_directory();
	}

	cache->dir = lb_cache_project_directory(checker, root);
	if (!lb_ensure_cache_directory(root) || !lb_ensure_cache_directory(cache->dir)) {
		return false;
	}
	String compiler = cache_read_file(odin_executable_path());
	if (compiler.len == 0) {
		gb_printf_err("Cannot read the compiler to identify its cached objects\n");
		return false;
	}
	Fingerprint h = {};
	fp_add(&h, compiler);
	cache->compiler = h.hash;

	cache->manifest = concatenate_strings(permanent_allocator(), cache->dir, str_lit("/manifest.odinc"));
	String lock = concatenate_strings(temporary_allocator(), cache->dir, str_lit("/cache.lock"));
	if (!file_open_locked(&cache->lock, lock)) {
		gb_printf_err("Cannot lock object cache '%.*s'\n", LIT(cache->dir));
		return false;
	}

	// A nonzero byte means a previous writer stopped before cleanup finished.
	u8 dirty = 0;
	cache->sweep = !gb_file_read_at(&cache->lock, &dirty, 1, 0) || dirty != 0;
	dirty = 1;
	if (!gb_file_write_at(&cache->lock, &dirty, 1, 0)) {
		gb_printf_err("Cannot mark object cache '%.*s' in use\n", LIT(cache->dir));
		gb_file_close(&cache->lock);
		return false;
	}
	return true;
}

gb_internal String lb_cache_path(lbModule *m, u64 hash, gbAllocator a = permanent_allocator()) {
	gbString path = gb_string_make(a, "");
	path = gb_string_append_fmt(path, "%.*s/object-%.*s-%016llx.%s", LIT(m->gen->cache->dir),
	                            LIT(m->file_stem), cast(unsigned long long)hash,
	                            build_context.metrics.os == TargetOs_windows ? "obj" : "o");
	return make_string_c(path);
}

gb_internal u64 lb_cache_hash(String data) {
	Fingerprint h = {};
	fp_add(&h, data);
	return h.hash;
}

gb_internal u64 lb_cache_config(lbGenerator *gen) {
	Fingerprint h = {};
	fp_add(&h, gen->cache->compiler);
	if (build_context.metrics.os == TargetOs_darwin) {
		fp_add(&h, gen->info->uses_objc.load(std::memory_order_relaxed));
	}
	fp_add(&h, build_context.minimum_glibc_version);
	fp_add(&h, build_context.internal_reuse_overlays);
	if (build_context.internal_reuse_overlays || build_context.internal_verify_overlay_links) {
		fp_add(&h, str_lit("packed-rdata"));
	}
	unsigned major, minor, patch;
	LLVMGetVersion(&major, &minor, &patch);
	fp_add(&h, major);
	fp_add(&h, minor);
	fp_add(&h, patch);
	fp_add(&h, gen->target_cpu);
	fp_add(&h, gen->tune_cpu);
	fp_add(&h, gen->target_features);
	fp_add(&h, get_reloc_mode());
	return h.hash;
}

gb_internal String lb_cache_bytes(Array<u64> const &words) {
	return make_string(cast(u8 *)words.data, words.count * gb_size_of(u64));
}

gb_internal void lb_cache_invalidate_shared(lbModuleFingerprint *fp) {
	fp->candidate = false;
	if (build_context.internal_shadow_overlays) {
		fp->profile->overlay.shared_changed = true;
	}
}

struct lbCacheOwner {
	lbModule *module; // nullptr if the old module disappeared
	bool      same_globals;
};

gb_internal bool lb_cache_valid_calls(Array<u64> const &calls) {
	for (isize i = 0; i < calls.count; /**/) {
		if (calls.count-i < 2) {
			return false;
		}
		u64 callees = calls[i+1];
		i += 2;
		if (callees != U64_MAX) {
			if (callees > cast(u64)(calls.count-i)) {
				return false;
			}
			i += cast(isize)callees;
		}
	}
	return true;
}

gb_internal bool lb_cache_objc_requests(Array<u64> const &words, StringSet *requests = nullptr, lbModule *replay = nullptr) {
	for (isize i = 0; i < words.count; /**/) {
		if (words.count-i < 2 || words[i] == lbObjCRequest_Invalid || words[i] >= lbObjCRequest_COUNT) {
			return false;
		}
		u64 len = words[i+1];
		if (len > cast(u64)(words.count-i-2)*8) {
			return false;
		}
		if (replay != nullptr) {
			auto kind = cast(lbObjCRequestKind)words[i];
			String name = make_string(cast(u8 *)(words.data+i+2), cast(isize)len);
			Type *impl = nullptr;
			if (kind != lbObjCRequest_Selector) {
				if (Type **found = string_map_get(&replay->info->objc_class_by_name, name)) {
					impl = *found;
				}
				if (kind == lbObjCRequest_Ivar && (impl == nullptr || impl->Named.type_name->TypeName.objc_ivar == nullptr)) {
					return false;
				}
			}
			lb_enqueue_objc_global(replay, kind, name, impl);
		}
		if (requests != nullptr) {
			string_set_add(requests, make_string(cast(u8 *)(words.data+i), 2*gb_size_of(u64)+cast(isize)len));
		}
		i += 2 + (cast(isize)len+7)/8;
	}
	return true;
}

gb_internal bool lb_cache_write(lbGenerator *gen) {
	TEMPORARY_ALLOCATOR_GUARD();
	auto words = array_make<u64>(temporary_allocator());
	lb_cache_write_header(&words, lb_cache_config(gen), gen->all_modules.count);

	for (lbModule *m : gen->all_modules) {
		array_add(&words, m->fingerprint->id);
		array_add(&words, m->fingerprint->globals.hash);
	}

	for (lbModule *m : gen->all_modules) {
		lbModuleFingerprint *fp = m->fingerprint;
		lbCacheRecord *r = &fp->current;
		if (!m->cached) {
			if (build_context.internal_shadow_overlays) {
				if (!lb_overlay_save(m)) {
					return false;
				}
			} else if (fp->result == lbFingerprint_Verified && r->object == fp->previous.object) {
				// Ordinary verification leaves an unchanged baseline intact.
				r->deps[lbCache_Overlay] = fp->previous.deps[lbCache_Overlay];
			}
			fp_unique_hashes(r->deps[lbCache_Inputs]);
			fp_unique_hashes(r->deps[lbCache_Checksums]);
			fp_unique_hashes(r->deps[lbCache_Locations]);
			if (glibc_version_is_given()) {
				fp_unique_hashes(r->deps[lbCache_GlibcDefinitions]);
			}
		}
		array_add(&words, r->key.hash);
		array_add(&words, r->object);
		for (auto &list : r->deps) {
			array_add(&words, cast(u64)list.count);
			if (list.count != 0) {
				array_add_elems(&words, list.data, list.count);
			}
		}
	}
	String data = lb_cache_bytes(words);
	lbCacheHeader header = lb_manifest_header;
	header.checksum = lb_cache_hash(data);
	String parts[] = {make_string(cast(u8 *)&header, gb_size_of(header)), data};
	if (!file_write_atomic(gen->cache->manifest, parts, gb_count_of(parts))) {
		gb_printf_err("Cannot publish object cache manifest\n");
		return false;
	}
	return true;
}

gb_internal bool lb_cache_read(lbGenerator *gen) {
	String data = cache_read_file(gen->cache->manifest);
	isize size = gb_size_of(u64);
	if (data.len < gb_size_of(lbCacheHeader) + gb_size_of(lbCacheManifestHeader) || data.len%size != 0) {
		return false;
	}

	auto *header = cast(lbCacheHeader const *)data.text;
	data = substring(data, gb_size_of(lbCacheHeader), data.len);
	if (gb_memcompare(header->magic, lb_manifest_header.magic, gb_size_of(header->magic)) != 0 ||
	    header->kind != lb_manifest_header.kind || header->version != lb_manifest_header.version ||
	    header->checksum != lb_cache_hash(data)) {
		return false;
	}

	auto *manifest = cast(lbCacheManifestHeader *)data.text;
	lbCacheDependency order[lbCache_COUNT];
	if (!lb_cache_read_header(manifest, lb_cache_config(gen), order)) {
		return false;
	}

	u64 *words = cast(u64 *)(manifest+1);
	u64 *end   = cast(u64 *)(data.text+data.len);
	u64 count = manifest->module_count;
	if (count > cast(u64)(end-words)/(4+lbCache_COUNT)) {
		return false;
	}

	TEMPORARY_ALLOCATOR_GUARD();
	PtrMap<u64, lbModule *> modules = {};
	defer (map_destroy(&modules));
	for (lbModule *m : gen->all_modules) {
		u64 id = m->fingerprint->id;
		if (id == 0 || id == U64_MAX || map_set_if_not_previously_exists(&modules, id, m)) {
			return false;
		}
	}

	auto owners = slice_make<lbCacheOwner>(temporary_allocator(), cast(isize)count);
	for (lbCacheOwner &owner : owners) {
		u64 id      = *words++;
		u64 globals = *words++;
		if (id == 0 || id == U64_MAX) {
			return false;
		}
		lbModule **found = map_get(&modules, id);
		// Consume each identity once, including removed modules.
		if (found == nullptr) {
			map_set(&modules, id, cast(lbModule *)nullptr);
		} else {
			if (*found == nullptr) {
				return false;
			}
			owner.module = *found;
			owner.same_globals = owner.module->fingerprint->globals.hash == globals;
			*found = nullptr;
		}
	}

	// Lists borrow the manifest. Remap its owner indices in place before
	// replaying or publishing a hit in the new module order.
	gen->removed_debug_types.allocator = permanent_allocator();
	gen->removed_objc_requests.allocator = permanent_allocator();
	bool removed_views = false;
	for (lbCacheOwner const &entry : owners) {
		lbModule *m = entry.module;
		lbCacheRecord removed = {};
		lbCacheRecord *r = m != nullptr ? &m->fingerprint->previous : &removed;
		if (end-words < 2) {
			return false;
		}

		r->key.hash = *words++;
		r->object   = *words++;

		for (lbCacheDependency kind : order) {
			auto &list = r->deps[kind];
			if (words == end || *words >= cast(u64)(end-words)) {
				return false;
			}
			list.count = cast(isize)*words++;
			list.data = words;
			words += list.count;
		}

		auto &refs = r->deps[lbCache_References];
		auto const &patch = r->deps[lbCache_Patch];
		if (patch.count != 0 && (patch.count != 2 || patch[1] == 0 || !build_context.internal_reuse_overlays)) {
			return false;
		}
		if (refs.count%2 != 0 || r->deps[lbCache_Queries].count%2 != 0) {
			return false;
		}

		auto &objc = r->deps[lbCache_ObjC];
		if (!lb_cache_valid_calls(r->deps[lbCache_Calls]) || !lb_cache_objc_requests(objc)) {
			return false;
		}

		auto &views = r->deps[lbCache_Views];
		for (isize i = 0; i < views.count; /**/) {
			u64 len = views[i++];
			if (len > cast(u64)(views.count-i)*8) {
				return false;
			}
			i += (cast(isize)len+7)/8;
		}

		for (u64 index : r->deps[lbCache_GlibcDefinitions]) {
			if (m == nullptr || index >= cast(u64)glibc_symbols.count) {
				// A removed definition may change the pins in any surviving module.
				return false;
			}
		}

		if (m == nullptr) {
			// Removed modules no longer have a file stem in this build.
			gen->cache->sweep = true;
			auto &types = r->deps[lbCache_Types];
			if (types.count != 0) {
				array_add_elems(&gen->removed_debug_types, types.data, types.count);
			}
			if (objc.count != 0) {
				array_add_elems(&gen->removed_objc_requests, objc.data, objc.count);
			}
			removed_views |= r->deps[lbCache_Views].count != 0;
			continue;
		}

		lbModuleFingerprint *fp = m->fingerprint;
		fp->candidate = fp->current.key.hash == r->key.hash && lb_cache_locations_match(fp);
		for (isize i = 0; i < refs.count; i += 2) {
			u64 index = refs[i];
			if (index >= count) {
				return false;
			}

			// A surviving owner may have lost the referenced global to another partition.
			lbCacheOwner const &owner = owners[cast(isize)index];
			if (!owner.same_globals) {
				lb_cache_invalidate_shared(fp);
			} else {
				refs[i] = cast(u64)owner.module->fingerprint->index;
			}
		}

		for (u64 &index : r->deps[lbCache_Loads]) {
			if (index >= count) {
				return false;
			}
			lbModule *owner = owners[cast(isize)index].module;
			if (owner == nullptr || owner->load_file == nullptr) {
				lb_cache_invalidate_shared(fp);
			} else {
				index = cast(u64)owner->fingerprint->index;
			}
		}
	}
	if (removed_views) {
		gen->default_module.fingerprint->candidate = false;
	}
	if (words != end) {
		return false;
	}
	return true;
}

// Verification stores a separate COMDAT baseline. Reuse gives the
// ordinary object that layout and stores only the current delta beside it.
gb_internal u64 lb_cache_extra_object(lbCacheRecord const &record) {
	auto const &patch = record.deps[lbCache_Patch];
	if (patch.count != 0) {
		return patch[1];
	}
	auto const &overlay = record.deps[lbCache_Overlay];
	return overlay.count != 0 ? overlay[0] : 0;
}

gb_internal bool lb_cache_owned_file(String name) {
	if (string_starts_with(name, str_lit("object-"))) {
		return string_ends_with(name, str_lit(".obj")) ||
		       string_ends_with(name, str_lit(".o")) ||
		       string_ends_with(name, str_lit(".tmp"));
	}
	return string_ends_with(name, str_lit(".tmp")) &&
	       (string_starts_with(name, str_lit("manifest.odinc.")) ||
	        string_starts_with(name, str_lit("procedures.tsv.")));
}

gb_internal bool lb_cache_sweep(lbGenerator *gen) {
	TEMPORARY_ALLOCATOR_GUARD();
	StringSet live = {};
	string_set_init(&live, gen->all_modules.count);
	defer (string_set_destroy(&live));
	for (lbModule *m : gen->all_modules) {
		auto const &record = m->fingerprint->current;
		u64 objects[] = {record.object, lb_cache_extra_object(record)};
		for (u64 object : objects) {
			if (object != 0) {
				string_set_add(&live, remove_directory_from_path(lb_cache_path(m, object, temporary_allocator())));
			}
		}
	}

	Array<FileInfo> files = {};
	defer (array_free(&files));
	if (read_directory(gen->cache->dir, &files) != ReadDirectory_None) {
		return false;
	}
	bool ok = true;
	for (FileInfo const &file : files) {
		if (!file.is_dir && lb_cache_owned_file(file.name) && !string_set_exists(&live, file.name)) {
			ok &= gb_file_remove(cast(char const *)file.fullpath.text) != 0;
		}
		gb_free(heap_allocator(), file.name.text);
		gb_free(heap_allocator(), file.fullpath.text);
	}
	return ok;
}

gb_internal bool lb_cache_cleanup(lbGenerator *gen) {
	// A retried generator can leave behind patches from its first attempt.
	if (gen->cache->sweep || gen->previous != nullptr) {
		return lb_cache_sweep(gen);
	}

	TEMPORARY_ALLOCATOR_GUARD();
	bool ok = true;
	for (lbModule *m : gen->all_modules) {
		lbModuleFingerprint *fp = m->fingerprint;
		// Regeneration can supersede a patch as well as the original object.
		u64 extra = lb_cache_extra_object(fp->current);
		u64 objects[] = {fp->previous.object, fp->patched_object, lb_cache_extra_object(fp->previous)};
		for (u64 object : objects) {
			if (object != 0 && object != fp->current.object && object != extra) {
				String path = lb_cache_path(m, object, temporary_allocator());
				ok &= gb_file_remove(cast(char const *)path.text) != 0;
			}
		}
	}
	return ok;
}

gb_internal bool lb_cache_finish(lbGenerator *gen, isize patched) {
	if (gen->active_modules.count != 0 || patched != 0 || gen->cache->patches_changed || gen->cache->sweep) {
		if (!lb_cache_write(gen)) {
			return false;
		}
		if (!lb_cache_cleanup(gen)) {
			debugf("Object cache cleanup incomplete, will retry on the next build\n");
			return true;
		}
	}
	u8 clean = 0;
	if (!gb_file_write_at(&gen->cache->lock, &clean, 1, 0)) {
		debugf("Cannot mark object cache clean, will retry on the next build\n");
	}
	return true;
}

gb_internal u64 lb_cache_debug_type_key(String name, Type *type) {
	Fingerprint h = {};
	fp_add(&h, name);
	fp_add(&h, fp_type_id(base_type(type)));

	// A forward declaration names its file, but only the definition names its line.
	if (type->kind == Type_Named && type->Named.type_name != nullptr) {
		if (AstFile *file = type->Named.type_name->file) {
			fp_add(&h, file->fullpath);
		}
	}
	return h.hash;
}

gb_internal void lb_cache_debug_type(lbModule *m, String name, Type *type) {
	if (lb_using_object_cache() && !m->is_debug_types_module) {
		array_add(&m->fingerprint->current.deps[lbCache_Types], lb_cache_debug_type_key(name, type));
	}
}

struct lbDebugTypeRequest {
	Type *    type; // null if missing, t_invalid if ambiguous
	String    name;
	lbModule *owner;
};

gb_internal void lb_cache_replay_debug_types(lbGenerator *gen) {
	TEMPORARY_ALLOCATOR_GUARD();
	PtrMap<u64, lbDebugTypeRequest> requests = {};
	defer (map_destroy(&requests));

	for (lbModule *m : gen->all_modules) {
		auto *fp = m->fingerprint;
		auto &types = fp->previous.deps[lbCache_Types];
		if (!fp->candidate) {
			// An overlay could restore the baseline after we have replayed the requests.
			if (types.count != 0 && build_context.internal_reuse_overlays) {
				lb_cache_invalidate_shared(fp);
			}
			continue;
		}
		for (u64 key : types) {
			if (key == 0 || key == U64_MAX) {
				lb_cache_invalidate_shared(fp);
				break;
			}
			map_set_if_not_previously_exists(&requests, key, lbDebugTypeRequest{});
		}
	}
	if (requests.count == 0) {
		return;
	}

	PtrSet<Type *> seen = {};
	defer (ptr_set_destroy(&seen));
	auto const resolve = [&](Type *t) {
		if (t == nullptr || t == t_invalid || t->failure || ptr_set_update(&seen, t)) {
			return;
		}
		Type *bt = base_type(t);
		if (bt == nullptr || !lb_debug_type_is_record(t, bt) || is_type_polymorphic(t)) {
			return;
		}
		String name = {};
		lbModule *owner = lb_debug_type_owner(gen, t, bt, &name);
		if (owner == nullptr || owner == gen->debug_typeid_module) {
			return;
		}
		u64 key = lb_cache_debug_type_key(name, t);
		if (key == 0 || key == U64_MAX) {
			return;
		}
		if (lbDebugTypeRequest *r = map_get(&requests, key)) {
			if (r->type == nullptr) {
				*r = {t, name, owner};
			} else if (r->type != t_invalid && (r->name != name || !are_types_identical_unique_tuples(r->type, t))) {
				r->type = t_invalid;
			}
		}
	};

	resolve(t_any);
	for (TypeInfoPair const &tt : gen->info->type_info_types_hash_map) {
		resolve(tt.type);
	}
	for (auto const &slot : gen->info->debug_type_queue.slots) {
		for (Type *t : slot.array) {
			resolve(t);
		}
	}

	// Validate the whole consumer first. Regenerated consumers queue their own
	// requests, which may no longer include some of the old definitions.
	for (lbModule *m : gen->all_modules) {
		auto *fp = m->fingerprint;
		if (!fp->candidate) {
			continue;
		}
		auto &types = fp->previous.deps[lbCache_Types];
		for (u64 key : types) {
			Type *t = map_get(&requests, key)->type;
			if (t == nullptr || t == t_invalid) {
				debugf("Rebuilding '%.*s' for %s debug type %016llx\n", LIT(m->file_stem),
				       t == nullptr ? "missing" : "ambiguous", cast(unsigned long long)key);
				lb_cache_invalidate_shared(fp);
				break;
			}
		}
		if (fp->candidate) {
			for (u64 key : types) {
				lbDebugTypeRequest *r = map_get(&requests, key);
				if (r->owner != nullptr) {
					mpsc_enqueue(&r->owner->debug_homed_types, r->type);
					r->owner = nullptr;
				}
			}
		}
	}
}

gb_internal void lb_cache_invalidate(lbModule *m) {
	if (m->cached) {
		m->gen->retry = true;
	}
	m->fingerprint->candidate = false;
}

gb_internal bool lb_cache_has_reference(Array<u64> const &names, String name) {
	u64 hash = lb_cache_hash(name);
	isize lo = 0;
	isize hi = names.count;
	while (lo < hi) {
		isize i = lo + (hi-lo)/2;
		if (names[i] == hash) {
			return true;
		}
		if (names[i] < hash) {
			lo = i+1;
		} else {
			hi = i;
		}
	}
	return false;
}

gb_internal void lb_reference_global(lbModule *m, lbModule *owner, Entity *e, String const &name) {
	if (lb_using_object_cache() && (m->overlay_source == nullptr || build_context.internal_reuse_overlays)) {
		auto &refs = m->fingerprint->current.deps[lbCache_References];
		array_add(&refs, cast(u64)owner->fingerprint->index);
		array_add(&refs, lb_cache_hash(name));
	}
	lb_cache_entity_input(m, e);
	if (m->overlay_source == nullptr) {
		lb_set_entity_from_other_modules_linkage_correctly(owner, e, name);
	}
}

// Corrections are applied after the passes. An unchanged caller still affects the linkage of a freshly emitted global and vice versa.
gb_internal void lb_cache_linkage(lbGenerator *gen) {
	TEMPORARY_ALLOCATOR_GUARD();
	auto incoming = array_make<Array<u64>>(temporary_allocator(), gen->all_modules.count);
	for (auto &names : incoming) {
		names.allocator = temporary_allocator();
	}
	for (lbModule *m : gen->all_modules) {
		auto &refs = m->fingerprint->current.deps[lbCache_References];
		for (isize i = 0; i < refs.count; i += 2) {
			array_add(&incoming[cast(isize)refs[i]], refs[i+1]);
		}
	}
	for (lbModule *m : gen->all_modules) {
		lbModuleFingerprint *fp = m->fingerprint;

		auto &names = incoming[fp->index];
		auto &old = fp->previous.deps[lbCache_Linkage];
		fp_unique_hashes(names);

		if (lb_cache_bytes(names) != lb_cache_bytes(old)) {
			lb_cache_invalidate(m);
		}
		if (m->cached) {
			continue;
		}

		if (names.count == 0) {
			continue;
		}

		fp->current.deps[lbCache_Linkage] = array_clone(permanent_allocator(), names);

		for (lbGlobalVariable *var : m->global_variables) {
			Entity *e = var->decl->entity;
			String name = lb_get_entity_name(m, e);
			if (lb_cache_has_reference(names, name)) {
				lb_set_entity_from_other_modules_linkage_correctly(m, e, name);
			}
		}

		if (m == &gen->default_module && !build_context.no_rtti) {
			String name = str_lit(LB_TYPE_INFO_DATA_NAME);
			if (lb_cache_has_reference(names, name)) {
				lb_set_entity_from_other_modules_linkage_correctly(m, lb_global_type_info_data_entity, name);
			}
		}
	}
}

gb_internal void lb_cache_append_bytes(Array<u64> *words, String data) {
	array_add(words, cast(u64)data.len);
	if (data.len == 0) {
		return;
	}

	isize start = words->count;
	array_resize(words, start + (data.len+7)/8);
	(*words)[words->count-1] = 0;
	gb_memcopy(words->data+start, data.text, data.len);
}

gb_internal void lb_cache_objc_names(Array<u64> *words, lbObjCRequestKind kind, StringMap<lbAddr> &map) {
	if (map.count == 0) {
		return;
	}
	auto names = array_make<String>(temporary_allocator(), 0, map.count);
	for (auto const &entry : map) {
		array_add(&names, entry.key);
	}
	array_sort(names, string_cmp);
	for (String name : names) {
		array_add(words, cast(u64)kind);
		lb_cache_append_bytes(words, name);
	}
}

// Only requests originating in the module belong in its record. Implementations,
// superclasses and wrapper requests are derived from the current checker below.
gb_internal bool lb_cache_objc_startup(lbGenerator *gen) {
	TEMPORARY_ALLOCATOR_GUARD();

	StringSet before = {};
	StringSet after  = {};
	string_set_init(&before);
	string_set_init(&after);
	defer (string_set_destroy(&before));
	defer (string_set_destroy(&after));

	lb_cache_objc_requests(gen->removed_objc_requests, &before);

	for (lbModule *m : gen->all_modules) {
		auto *fp = m->fingerprint;
		auto &old = fp->previous.deps[lbCache_ObjC];
		auto &now = fp->current.deps[lbCache_ObjC];

		lb_cache_objc_requests(old, &before);
		if (m->cached) {
			lbModule *replay = gen->default_module.cached ? nullptr : m;
			if (!lb_cache_objc_requests(old, &after, replay)) {
				gen->cache->rebuild = true;
				gen->retry = true;
				return false;
			}
			continue;
		}

		lb_cache_objc_names(&now, lbObjCRequest_Class,    m->objc_classes);
		lb_cache_objc_names(&now, lbObjCRequest_Selector, m->objc_selectors);
		lb_cache_objc_names(&now, lbObjCRequest_Ivar,     m->objc_ivars);

		if (fp->candidate && lb_cache_bytes(old) != lb_cache_bytes(now)) {
			gb_printf_err("Objective-C request mismatch in '%.*s'\n", LIT(m->file_stem));
			return false;
		}

		lb_cache_objc_requests(now, &after);
	}

	auto *startup = &gen->default_module;
	if (build_context.fingerprint_mode == Fingerprint_Diagnostics) {
		for (auto const &entry : after.entries) {
			lb_cache_input(startup, lb_cache_hash(entry.value), false);
		}
		return true;
	}

	if (before.entries.count != after.entries.count) {
		lb_cache_invalidate(startup);
	} else {
		for (auto const &entry : after.entries) {
			if (!string_set_exists(&before, entry.value)) {
				lb_cache_invalidate(startup);
				break;
			}
		}
	}
	return true;
}

gb_internal void lb_cache_view(lbModule *m, String view) {
	if (lb_using_object_cache()) {
		lb_cache_append_bytes(&m->fingerprint->current.deps[lbCache_Views], view);
	}
}

gb_internal bool lb_cache_store(String path, String object) {
	return file_write_atomic(path, &object, 1) || cache_read_file(path) == object;
}

gb_internal bool lb_cache_patch_object(lbCacheLookup *lookup, String object) {
	lbModule *m = lookup->module;
	if (!lb_cv_patch_object(m->info, object, &lookup->changes)) {
		return false;
	}

	lbModuleFingerprint *fp = m->fingerprint;
	u64 hash = lb_cache_hash(object);
	if (hash == 0 || hash == fp->previous.object) {
		return false;
	}

	// Publish the immutable object before changing any keys in the in-memory manifest.
	String path = lb_cache_path(m, hash);
	if (!lb_cache_store(path, object)) {
		return false;
	}
	for (lbChecksumChange const &change : lookup->changes) {
		*change.manifest_key = change.replacement;
	}
	fp_sort_hashes(fp->previous.deps[lbCache_Checksums]);
	fp->patched_object = hash;
	fp->path = path;
	return true;
}

gb_internal WORKER_TASK_PROC(lb_cache_check_object) {
	TEMPORARY_ALLOCATOR_GUARD();
	auto *lookup = cast(lbCacheLookup *)data;
	lbModule *m = lookup->module;
	lbModuleFingerprint *fp = m->fingerprint;
	String path = lb_cache_path(m, fp->previous.object);
	String object = cache_read_file(path);
	if (object.len == 0 || lb_cache_hash(object) != fp->previous.object) {
		fp->candidate = false;
		if (build_context.fingerprint_mode == Fingerprint_VerifyObjects) {
			gb_printf_err("Corrupt object cache entry '%.*s'\n", LIT(path));
			fp->result = lbFingerprint_Error;
		}
	} else if (lookup->changes.count != 0) {
		// Refreshing baseline checksums cannot turn a body edit into a whole-object hit.
		if (!lb_cache_patch_object(lookup, object)) {
			fp->candidate = false;
		}
	} else {
		fp->path = path;
	}
	return 0;
}

// Every input this program can offer. A changed one has a different hash, and its old hash is missing.
gb_internal void lb_cache_collect_inputs(CheckerInfo *info, PtrMap<u64, bool> *inputs) {
	TEMPORARY_ALLOCATOR_GUARD();
	for (DeclInfo *d : info->constant_proc_literals) {
		map_set(inputs, d->fingerprint->locations, true);
	}
	if (build_context.ODIN_DEBUG) {
		map_set(inputs, lb_debug_typeid_key(info), true);
		for (auto const &entry : info->packages) {
			for (AstFile *f : entry.value->files) {
				String path = path_prefix_map_apply(f->fullpath);
				map_set(inputs, lb_fp_debug_source(path, lb_fp_checksum(f)), true);
				map_set(inputs, lb_fp_debug_source(path, {}), true);
			}
		}
	}

	for_array(i, info->type_info_types_hash_map) {
		map_set(inputs, lb_rtti_key(info->type_info_types_hash_map[i].hash, i), true);
	}

	bool codeview = build_context.ODIN_DEBUG && build_context.metrics.os == TargetOs_windows;
	auto const add_type = [&](Entity *e) {
		u64 layout = fp_layout(e->type);
		if (layout != 0) {
			map_set(inputs, layout, true);
		}
		if (codeview) {
			map_set(inputs, lb_debug_type_key(e), true);
		}
	};

	FingerprintContext c = {};
	c.info = info;
	map_init(&c.compounds);
	defer (map_destroy(&c.compounds));

	for (Entity *e : info->entities) {
		if ((e->kind == Entity_Procedure || e->kind == Entity_Variable) && e->min_dep_count.load(std::memory_order_relaxed) != 0) {
			map_set(inputs, fp_interface(&c, e), true);
			if (lb_import_inline_bodies() && e->kind == Entity_Procedure && e->decl_info != nullptr) {
				lbInlineImport kind = lb_inline_import_kind(e);
				if (kind != lbInlineImport_None) {
					map_set(inputs, e->decl_info->fingerprint->locations, true);
				}
				if (kind != lbInlineImport_Helper) {
					map_set(inputs, lb_rejected_import_key(e, kind), true);
				}
			}
			continue;
		}
		if (e->kind != Entity_TypeName || e->state != EntityState_Resolved || e->file == nullptr) {
			continue;
		}

		Type *t = e->type;
		if (t == nullptr || t->kind != Type_Named || t->Named.type_name != e) {
			continue;
		}

		if (!is_type_polymorphic(t)) {
			add_type(e);
		}

		if (GenTypesData *instances = t->Named.gen_types_data) {
			for (Entity *instance : instances->types) {
				add_type(instance);
			}
		}
	}
}

// A changed input requires LLVM. Only file checksums can be repaired.
gb_internal bool lb_cache_check_inputs(lbCacheLookup *lookup, PtrMap<u64, bool> *inputs) {
	lbCacheRecord &record = lookup->module->fingerprint->previous;
	for (u64 key : record.deps[lbCache_Inputs]) {
		if (map_get(inputs, key) == nullptr) {
			return false;
		}
	}

	lookup->changes.allocator = temporary_allocator();
	for (u64 &key : record.deps[lbCache_Checksums]) {
		if (map_get(inputs, key) != nullptr) {
			continue;
		}
		if (record.object == 0 || !lb_can_patch_codeview()) {
			return false;
		}
		array_add(&lookup->changes, lbChecksumChange{&key, 0});
	}
	return true;
}

gb_internal void lb_cache_restore(lbModule *m) {
	auto *gen = m->gen;
	auto *fp = m->fingerprint;
	m->cached = true;
	fp->current = fp->previous;
	if (fp->patched_object != 0) {
		fp->current.object = fp->patched_object;
	}
	m->object_path = fp->path;
	if (m->object_path.len != 0) {
		fp->result = lbFingerprint_Reused;
	}
	auto &views = fp->current.deps[lbCache_Views];
	for (isize i = 0; i < views.count; /**/) {
		isize len = cast(isize)views[i++];
		mpsc_enqueue(&gen->raddebug_generated_views, make_string(cast(u8 *)(views.data+i), len));
		i += (len+7)/8;
	}
}

// A cache hit contributes its dependencies even when no IR is built for it.
gb_internal void lb_cache_plan(lbGenerator *gen) {
	// Lowering marks parameters, so hash every interface before it starts, even without a manifest.
	PtrMap<u64, bool> inputs = {};
	defer (map_destroy(&inputs));

	lb_cache_collect_inputs(gen->info, &inputs);

	active_debug_type_queue = nullptr;
	if (gen->cache == nullptr || fp_incomplete.load()) {
		gen->cache = nullptr;
		return;
	}

	if (gen->cache->rebuild || !lb_cache_read(gen)) {
		gen->cache->sweep = true;
		for (lbModule *m : gen->all_modules) {
			m->fingerprint->candidate = false;
			m->fingerprint->previous = {};
		}
		return;
	}
	TEMPORARY_ALLOCATOR_GUARD();

	for (lbModule *m : gen->all_modules) {
		lbModuleFingerprint *fp = m->fingerprint;

		// A retry is part of this same build and uses the same partition.
		if (gen->previous != nullptr) {
			lbModuleFingerprint *prior = gen->previous->all_modules[fp->index]->fingerprint;
			fp->candidate &= prior->candidate && prior->id == fp->id;
		}

		if (!fp->candidate && !build_context.internal_shadow_overlays) {
			continue;
		}

		auto *lookup = temporary_alloc_item<lbCacheLookup>();
		lookup->module = m;
		if (!lb_cache_check_inputs(lookup, &inputs)) {
			lb_cache_invalidate_shared(fp);
		}
		bool baseline = build_context.internal_reuse_overlays && fp->previous.deps[lbCache_Overlay].count != 0 &&
		                !fp->profile->overlay.shared_changed;
		if ((fp->candidate || baseline) && fp->previous.object != 0) {
			thread_pool_add_task(lb_cache_check_object, lookup);
		}
	}
	thread_pool_wait();

	if (build_context.build_diagnostics) {
		for (lbModule *m : gen->all_modules) {
			lb_cache_invalidate_shared(m->fingerprint);
		}
		return;
	}

	// Definitions can request definitions in other parts. Rebuild the set together.
	bool rebuild_types = false;
	for (lbModule *m : gen->debug_types_modules) {
		rebuild_types |= !m->fingerprint->candidate;
	}

	if (rebuild_types) {
		for (lbModule *m : gen->debug_types_modules) {
			lb_cache_invalidate_shared(m->fingerprint);
		}
	}

	if (build_context.keep_temp_files || build_context.fingerprint_mode == Fingerprint_VerifyObjects) {
		return;
	}

	if (rebuild_types) {
		TIME_SECTION("Replay shared debug types");
		lb_cache_replay_debug_types(gen);
	}

	gen->active_modules = array_make<lbModule *>(permanent_allocator(), 0, gen->all_modules.count);
	for (lbModule *m : gen->all_modules) {
		lbModuleFingerprint *fp = m->fingerprint;
		if (!fp->candidate) {
			array_add(&gen->active_modules, m);
			continue;
		}

		lb_cache_restore(m);
		// A whole-object hit means the edit was reverted. Unpublish
		// the delta even when the entire build skipped LLVM.
		if (fp->current.deps[lbCache_Patch].count != 0) {
			fp->current.deps[lbCache_Patch] = {};
			gen->cache->patches_changed = true;
		}
	}
}

// A declaration and its definition need the same identity across LLVM contexts.
gb_internal u64 lb_cache_call_id(lbModule *m, LLVMValueRef fn) {
	if (fn == nullptr || LLVMIsAFunction(fn) == nullptr) {
		return 0;
	}

	size_t len = 0;
	char const *name = LLVMGetValueName2(fn, &len);
	String symbol = make_string(cast(u8 const *)name, cast(isize)len);

	lbProcedure **found = string_map_get(&m->procedures, symbol);
	if (found == nullptr || *found == nullptr) {
		return 0;
	}

	lbProcedure *p = *found;
	Entity *e = p->entity;
	if (LLVMGetFirstBasicBlock(fn) == nullptr) {
		if (e == nullptr) {
			return 0;
		}
		m = lb_module_of_entity(m->gen, e);
	} else if (p->value != fn) {
		return 0;
	}

	// The IR analysis visits each imported body independently. Reaching
	// the owner's definition does not reach the copy in this module.
	if ((p->flags & lbProcedureFlag_Imported) != 0) {
		return lb_procedure_id(m, nullptr, symbol);
	}
	return lb_procedure_id(m, e, symbol);
}

// Save direct effects, not the transitive answer. An edit can change
// whether an unchanged intermediate function writes through another call.
gb_internal WORKER_TASK_PROC(lb_cache_scan_calls) {
	TEMPORARY_ALLOCATOR_GUARD();
	lbWriteScan scan = {};
	scan.callees.allocator = temporary_allocator();
	lbModule *m = cast(lbModule *)data;
	auto &deps = m->fingerprint->current.deps;
	auto &calls = deps[lbCache_Calls];
	for (auto const &entry : m->procedures) {
		lbProcedure *p = entry.value;
		if (p == nullptr || p->value == nullptr || LLVMGetFirstBasicBlock(p->value) == nullptr || lb_may_be_replaced(p)) {
			continue;
		}

		u64 id = lb_cache_call_id(m, p->value);
		if (id == 0) {
			continue;
		}

		lb_scan_writes(p, &scan);

		array_add(&calls, id);
		array_add(&calls, scan.writes ? U64_MAX : cast(u64)scan.callees.count);

		if (!scan.writes) {
			for (LLVMValueRef fn : scan.callees) {
				array_add(&calls, lb_cache_call_id(m, fn));
			}
		}
	}
	for (lbKeptCopy const &c : m->kept_copies) {
		array_add(&deps[lbCache_Roots], lb_cache_call_id(m, lb_kept_copy_callee(c)));
	}
	for (lbSnapshotCalls const &sc : m->snapshot_calls) {
		for (LLVMValueRef fn : sc.callees) {
			array_add(&deps[lbCache_Roots], lb_cache_call_id(m, fn));
		}
	}
	return 0;
}

struct lbCachedCall {
	u64                   *callees;
	isize                  count;
	Array<lbCachedCall *>  callers;
	bool                   reached;
	bool                   writes;
};

gb_internal lbCachedCall *lb_cache_find_call(lbReadOnlyCalls *r, u64 id) {
	// Zero represents an unknown callee and is not a valid map key.
	return id != 0 ? map_get(&r->calls, id) : nullptr;
}

gb_internal bool lb_cache_read_only(lbReadOnlyCalls *r, u64 id) {
	lbCachedCall *node = lb_cache_find_call(r, id);
	return node != nullptr && node->reached && !node->writes;
}

gb_internal bool lb_cache_query(lbReadOnlyCalls *r, LLVMValueRef fn) {
	u64 id = lb_cache_call_id(r->caller, fn);
	bool answer = lb_cache_read_only(r, id);
	auto &queries = r->caller->fingerprint->current.deps[lbCache_Queries];
	array_add(&queries, id);
	array_add(&queries, cast(u64)answer);
	return answer;
}

gb_internal bool lb_cache_queries_match(lbReadOnlyCalls *r, lbCacheRecord const &record) {
	auto const &queries = record.deps[lbCache_Queries];
	for (isize i = 0; i < queries.count; i += 2) {
		if (lb_cache_read_only(r, queries[i]) != (queries[i+1] != 0)) {
			return false;
		}
	}
	return true;
}

gb_internal void lb_cache_add_calls(lbReadOnlyCalls *r, Array<u64> const &calls) {
	for (isize i = 0; i < calls.count; /**/) {
		u64 id = calls[i++];
		u64 count = calls[i++];
		lbCachedCall node = {};
		node.writes = count == U64_MAX;
		node.callers.allocator = temporary_allocator();
		if (!node.writes) {
			node.callees = calls.data+i;
			node.count = cast(isize)count;
			i += node.count;
		}
		map_set(&r->calls, id, node);
	}
}

gb_internal void lb_cache_analyze_calls(lbReadOnlyCalls *r) {
	lbGenerator *gen = r->gen;
	for (lbModule *m : gen->active_modules) {
		thread_pool_add_task(lb_cache_scan_calls, m);
	}
	thread_pool_wait();

	auto work    = array_make<u64>           (temporary_allocator());
	auto writers = array_make<lbCachedCall *>(temporary_allocator());

	for (lbModule *m : gen->all_modules) {
		auto *fp = m->fingerprint;
		if (r->overlay && !fp->candidate) {
			auto &plan = fp->profile->overlay;
			if (plan.patch != nullptr) {
				lb_cache_add_calls(r, plan.baseline_calls);
			}
			continue;
		}

		auto const &record = r->overlay ? fp->previous : fp->current;
		lb_cache_add_calls(r, record.deps[lbCache_Calls]);

		auto const &roots = record.deps[lbCache_Roots];
		if (roots.count != 0) {
			array_add_elems(&work, roots.data, roots.count);
		}
	}
	if (r->overlay) {
		// Replace changed nodes before computing the transitive answers.
		for (lbModule *patch : gen->active_modules) {
			auto const &deps = patch->fingerprint->current.deps;
			lb_cache_add_calls(r, deps[lbCache_Calls]);
			auto const &roots = deps[lbCache_Roots];
			if (roots.count != 0) {
				array_add_elems(&work, roots.data, roots.count);
			}
		}
	}

	// Match the reachability cut at unknown calls in the full LLVM analysis.
	while (work.count != 0) {
		lbCachedCall *node = lb_cache_find_call(r, array_pop(&work));
		if (node == nullptr || node->reached) {
			continue;
		}
		node->reached = true;
		for (isize i = 0; i < node->count; i++) {
			u64 id = node->callees[i];
			lbCachedCall *callee = lb_cache_find_call(r, id);
			if (callee == nullptr) {
				node->writes = true;
				break;
			}
			array_add(&callee->callers, node);
			array_add(&work, id);
		}
		if (node->writes) {
			array_add(&writers, node);
		}
	}
	while (writers.count != 0) {
		for (lbCachedCall *caller : array_pop(&writers)->callers) {
			if (!caller->writes) {
				caller->writes = true;
				array_add(&writers, caller);
			}
		}
	}

	if (r->overlay) {
		return;
	}

	for (lbModule *m : gen->all_modules) {
		auto *fp = m->fingerprint;
		if (fp->candidate && !lb_cache_queries_match(r, fp->previous)) {
			lb_cache_invalidate(m);
		}
		if (build_context.internal_verify_overlays) {
			auto &plan = fp->profile->overlay;
			if (plan.patch != nullptr && !lb_cache_queries_match(r, plan.patch->fingerprint->current)) {
				plan.candidate = {};
			}
		}
	}
}

gb_internal bool lb_cache_union_changed(lbGenerator *gen, lbCacheDependency kind, Array<u64> removed = {}) {
	TEMPORARY_ALLOCATOR_GUARD();

	auto before = array_clone(temporary_allocator(), removed);
	auto after  = array_make<u64>(temporary_allocator());

	for (lbModule *m : gen->all_modules) {
		auto &old = m->fingerprint->previous.deps[kind];
		auto &now = m->fingerprint->current.deps[kind];
		if (old.count != 0) {
			array_add_elems(&before, old.data, old.count);
		}
		if (now.count != 0) {
			array_add_elems(&after, now.data, now.count);
		}
	}

	fp_unique_hashes(before);
	fp_unique_hashes(after);

	return lb_cache_bytes(before) != lb_cache_bytes(after);
}

// A change in a consumer can change a shared output after the initial lookup.
gb_internal void lb_cache_check_shared(lbGenerator *gen) {
	lb_cache_linkage(gen);

	bool types_changed = gen->removed_debug_types.count != 0;
	for (lbModule *m : gen->active_modules) {
		lbModuleFingerprint *fp = m->fingerprint;
		auto &types = fp->current.deps[lbCache_Types];
		fp_unique_hashes(types);
		if (lb_cache_bytes(types) != lb_cache_bytes(fp->previous.deps[lbCache_Types])) {
			types_changed = true;
		}
		if (lb_cache_bytes(fp->current.deps[lbCache_Views]) != lb_cache_bytes(fp->previous.deps[lbCache_Views])) {
			lb_cache_invalidate(&gen->default_module);
		}
	}

	auto &debug = gen->debug_types_modules;
	if (!types_changed || debug.count == 0 || !debug[0]->fingerprint->candidate) {
		return;
	}

	if (lb_cache_union_changed(gen, lbCache_Types, gen->removed_debug_types)) {
		for (lbModule *part : debug) {
			lb_cache_invalidate(part);
		}
	}
}

// Both cached and fresh consumers record the same owner index. Wait until
// all requests are known before defining each live payload exactly once.
gb_internal void lb_define_loads(lbGenerator *gen) {
	if (gen->load_modules.count == 0) {
		return;
	}
	TEMPORARY_ALLOCATOR_GUARD();
	auto used = array_make<bool>(temporary_allocator(), gen->all_modules.count);
	for (lbModule *m : gen->all_modules) {
		for (u64 index : m->fingerprint->current.deps[lbCache_Loads]) {
			used[cast(isize)index] = true;
		}
	}
	for (auto const &entry : gen->load_modules) {
		lbModule *m = entry.value;
		lbModuleFingerprint *fp = m->fingerprint;
		bool live = used[fp->index];
		if (fp->candidate && live != (fp->previous.object != 0)) {
			lb_cache_invalidate(m);
		}
		if (live && !m->cached) {
			String bytes = m->load_file->data;
			LLVMValueRef data = LLVMConstStringInContext(m->ctx, cast(char const *)bytes.text, cast(unsigned)bytes.len, false);
			LLVMSetInitializer(lb_add_load_global(m, m), data);
		}
	}
}

gb_internal bool lb_emit_cached_object(lbModule *m) {
	TEMPORARY_ALLOCATOR_GUARD();
	lbModuleFingerprint *fp = m->fingerprint;
	u64 start = fp->profile != nullptr ? time_stamp_time_now() : 0;
	if (!lb_emit_llvm_file(m)) {
		return false;
	}
	if (fp->profile != nullptr) {
		fp->profile->object_ticks = time_stamp_time_now()-start;
	}
	if (fp->result == lbFingerprint_Error) {
		return true;
	}
	String fresh = cache_read_file(m->object_path);
	fp->current.object = lb_cache_hash(fresh);
	if (fresh.len == 0) {
		gb_printf_err("Cannot read generated object '%.*s'\n", LIT(m->object_path));
		fp->result = lbFingerprint_Error;
		return true;
	}

	if (build_context.internal_shadow_overlays) {
		lb_overlay_object(m, fresh);
	}
	if (fp->candidate) {
		if (cache_read_file(fp->path) == fresh) {
			fp->result = lbFingerprint_Verified;
		} else {
			gb_printf_err("Object cache mismatch in '%.*s'\n", LIT(m->file_stem));
			fp->result = lbFingerprint_Missed;
		}
		return true;
	}

	String path = lb_cache_path(m, fp->current.object);
	fp->result = lbFingerprint_Generated;
	if (!lb_cache_store(path, fresh)) {
		gb_printf_err("Cannot write object cache entry '%.*s'\n", LIT(path));
		fp->result = lbFingerprint_Error;
	}
	return true;
}

gb_internal bool lb_verify_local_proc_names(lbGenerator *gen) {
	StringMap<DeclInfo *> names = {};
	string_map_init(&names, 256);
	defer (string_map_destroy(&names));
	for (lbModule *m : gen->all_modules) {
		for (auto const &entry : m->values) {
			Entity *e = entry.key;
			DeclInfo *d = e->decl_info;
			if (e->kind != Entity_Procedure || d == nullptr || d->proc == nullptr) {
				continue;
			}
			String *name = d->proc->local_proc_name.load();
			if (name == nullptr) {
				continue;
			}
			DeclInfo **other = string_map_get(&names, *name);
			if (other == nullptr) {
				string_map_set(&names, *name, d);
			} else if (*other != d) {
				gb_printf_err("Conflicting local procedure symbol '%.*s'\n", LIT(*name));
				return false;
			}
		}
	}
	return true;
}

gb_internal bool lb_report_fingerprints(lbGenerator *gen) {
	if (build_context.fingerprint_mode == Fingerprint_VerifyObjects && !lb_verify_local_proc_names(gen)) {
		return false;
	}

	isize patched = 0;
	isize counts[lbFingerprint_COUNT] = {};
	isize overlays = 0;
	for (lbModule *m : gen->all_modules) {
		lbModuleFingerprint *fp = m->fingerprint;
		if (fp->candidate && fp->previous.object != fp->current.object && fp->result == lbFingerprint_Empty) {
			gb_printf_err("Cached object became empty in '%.*s'\n", LIT(m->file_stem));
			fp->result = lbFingerprint_Missed;
		}
		if (fp->patched_object != 0 && (fp->result == lbFingerprint_Reused || fp->result == lbFingerprint_Verified)) {
			patched++;
		}
		if (build_context.internal_reuse_overlays && fp->profile->overlay.patch_path.len != 0) {
			overlays++;
		}
		counts[fp->result]++;
		map_destroy(&fp->read_only_decisions);
		if (fp->declarations != nullptr) {
			gb_string_free(fp->declarations);
		}
	}

	if (lb_show_object_cache_stats()) {
		if (patched != 0) {
			gb_printf_err("CodeView checksums: %td patched\n", patched);
		}
		gb_printf_err("Object cache: %td reused, %td generated, %td verified, %td IR changes, %td missed, %td errors\n",
		              counts[lbFingerprint_Reused], gen->output_object_paths.count - overlays - counts[lbFingerprint_Reused],
		              counts[lbFingerprint_Verified], counts[lbFingerprint_IRChanged],
		              counts[lbFingerprint_Missed], counts[lbFingerprint_Error]);
	} else if (build_context.fingerprint_mode == Fingerprint_Diagnostics) {
		gb_printf_err("Fingerprints: %td verified, %td changed, %td new, %td unnecessary, %td missed\n",
		              counts[lbFingerprint_Verified], counts[lbFingerprint_Changed], counts[lbFingerprint_New],
		              counts[lbFingerprint_Unnecessary], counts[lbFingerprint_Missed]);
	}

	if (counts[lbFingerprint_Error] != 0 || counts[lbFingerprint_Missed] != 0) {
		return false;
	}
	if (gen->cache != nullptr && !build_context.internal_verify_overlay_links) {
		return lb_cache_finish(gen, patched);
	}
	return true;
}
