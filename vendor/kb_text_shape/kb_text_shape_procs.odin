package vendor_kb_text_shape

when ODIN_OS == .Windows {
	foreign import lib "lib/kb_text_shape.lib"
} else {
	@(private)
	LIB_PATH :: "lib/darwin/kb_text_shape.a" when ODIN_OS == .Darwin else "lib/kb_text_shape.a"

	when !#exists(LIB_PATH) {
		#panic("Could not find the compiled kb_text_shape library at \"" + LIB_PATH + "\", it can be compiled by running `\"" + ODIN_ROOT + "vendor/kb_text_shape/src/build_unix.sh\"`")
	}

	foreign import lib { LIB_PATH }
}

import "base:runtime"
import "core:c"

//
// Context API
// The context can do everything for you. It is pretty convenient!
//
@(default_calling_convention="c", link_prefix="kbts_", require_results)
foreign lib {
	SizeOfShapeContext       :: proc() -> c.int ---
	PlaceShapeContext2       :: proc(Allocator: allocator_function, AllocatorData: rawptr, Memory: rawptr, Flags: shape_context_flags) -> ^shape_context ---
	PlaceShapeContext        :: proc(Allocator: allocator_function, AllocatorData: rawptr, Memory: rawptr) -> ^shape_context ---
	CreateShapeContext2      :: proc(Allocator: allocator_function, AllocatorData: rawptr, Flags: shape_context_flags) -> ^shape_context ---
	CreateShapeContext       :: proc(Allocator: allocator_function, AllocatorData: rawptr) -> ^shape_context ---
	DestroyShapeContext      :: proc(Context: ^shape_context) ---
	ShapePushFont            :: proc(Context: ^shape_context, Font: ^font) -> ^font ---
	ShapePushFont2           :: proc(Context: ^shape_context, Font: ^font, Variations: [^]variation, VariationCount: c.int, ContextFontHandle: ^u32) -> ^font ---
	ShapePopFont             :: proc(Context: ^shape_context) -> ^font ---
	ShapeBegin               :: proc(Context: ^shape_context, ParagraphDirection: direction, Language: language) ---
	ShapeEnd                 :: proc(Context: ^shape_context) ---
	ShapePushFeature         :: proc(Context: ^shape_context, FeatureTag: feature_tag, Value: c.int) ---
	ShapePopFeature          :: proc(Context: ^shape_context, FeatureTag: feature_tag) -> b32 ---
	ShapeCodepoint           :: proc(Context: ^shape_context, Codepoint: rune) ---
	ShapeCodepointWithUserId :: proc(Context: ^shape_context, Codepoint: rune, UserId: c.int) ---
	ShapeError               :: proc(Context: ^shape_context) -> shape_error ---
	ShapeBeginManualRuns     :: proc(Context: ^shape_context) ---
	ShapeNextManualRun       :: proc(Context: ^shape_context, Direction: direction, Script: script) ---
	ShapeEndManualRuns       :: proc(Context: ^shape_context) ---
	ShapeManualBreak         :: proc(Context: ^shape_context) ---
	ShapeSetFontVariationVector :: proc(Context: ^shape_context, ContextFontHandle: u32, VariationVector: [^]f32) -> b32 ---
	ShapeSetFontVariations   :: proc(Context: ^shape_context, ContextFontHandle: u32, Variations: [^]variation, VariationCount: c.int) -> c.int ---
	ShapeSetFontVariation    :: proc(Context: ^shape_context, ContextFontHandle: u32, Tag: u32, Value: f32) -> b32 ---
	ShapePushGlobalVariation :: proc(Context: ^shape_context, Tag: u32, Value: f32) -> b32 ---
	ShapePopGlobalVariation  :: proc(Context: ^shape_context, Tag: u32) -> b32 ---
}

@(require_results)
PlaceShapeContextFixedMemory2 :: proc "c" (Memory: []byte, Flags: shape_context_flags) -> ^shape_context {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_PlaceShapeContextFixedMemory2 :: proc(Memory: rawptr, Size: c.int, Flags: shape_context_flags) -> ^shape_context ---
	}
	return kbts_PlaceShapeContextFixedMemory2(raw_data(Memory), c.int(len(Memory)), Flags)
}
@(require_results)
PlaceShapeContextFixedMemory :: proc "c" (Memory: []byte) -> ^shape_context {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_PlaceShapeContextFixedMemory :: proc(Memory: rawptr, Size: c.int) -> ^shape_context ---
	}
	return kbts_PlaceShapeContextFixedMemory(raw_data(Memory), c.int(len(Memory)))
}

ShapePushFontFromMemory :: proc "c" (Context: ^shape_context, Memory: []byte, FontIndex: c.int) -> ^font {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapePushFontFromMemory :: proc(Context: ^shape_context, Memory: rawptr, Size: c.int, FontIndex: c.int) -> ^font ---
	}
	return kbts_ShapePushFontFromMemory(Context, raw_data(Memory), c.int(len(Memory)), FontIndex)
}

ShapePushFontFromMemory2 :: proc "c" (Context: ^shape_context, Memory: []byte, FontIndex: c.int, Variations: []variation = nil, ContextFontHandle: ^u32 = nil) -> ^font {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapePushFontFromMemory2 :: proc(Context: ^shape_context, Memory: rawptr, Size: c.int, FontIndex: c.int, Variations: [^]variation, VariationCount: c.int, ContextFontHandle: ^u32) -> ^font ---
	}
	return kbts_ShapePushFontFromMemory2(Context, raw_data(Memory), c.int(len(Memory)), FontIndex, raw_data(Variations), c.int(len(Variations)), ContextFontHandle)
}

@(require_results)
ShapeRun :: proc "contextless" (Context: ^shape_context) -> (Run: run, Ok: b32) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapeRun :: proc(Context: ^shape_context, Run: ^run) -> b32 ---
	}
	Ok = kbts_ShapeRun(Context, &Run)
	return
}

@(require_results)
ShapeRun2 :: proc "contextless" (Context: ^shape_context) -> (Run: run2, Ok: b32) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapeRun2 :: proc(Context: ^shape_context, Run: ^run2) -> b32 ---
	}
	Ok = kbts_ShapeRun2(Context, &Run)
	return
}

ShapeUtf32 :: proc "c" (Context: ^shape_context, Utf32: []rune) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapeUtf32 :: proc(Context: ^shape_context, Utf32: [^]rune, Length: c.int) ---
	}
	kbts_ShapeUtf32(Context, raw_data(Utf32), c.int(len(Utf32)))
}
ShapeUtf32WithUserId :: proc "c" (Context: ^shape_context, Utf32: []rune, UserId: c.int, UserIdIncrement: c.int) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapeUtf32WithUserId :: proc(Context: ^shape_context, Utf32: [^]rune, Length: c.int, UserId: c.int, UserIdIncrement: c.int) ---
	}
	kbts_ShapeUtf32WithUserId(Context, raw_data(Utf32), c.int(len(Utf32)), UserId, UserIdIncrement)
}

ShapeUtf8 :: proc(Context: ^shape_context, Utf8: string, UserIdGenerationMode: user_id_generation_mode) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapeUtf8 :: proc(Context: ^shape_context, Utf8: [^]byte, Length: c.int, UserIdGenerationMode: user_id_generation_mode) ---
	}
	kbts_ShapeUtf8(Context, raw_data(Utf8), c.int(len(Utf8)), UserIdGenerationMode)
}
ShapeUtf8WithUserId :: proc(Context: ^shape_context, Utf8: string, UserId: c.int, UserIdGenerationMode: user_id_generation_mode) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapeUtf8WithUserId :: proc(Context: ^shape_context, Utf8: [^]byte, Length: c.int, UserId: c.int, UserIdGenerationMode: user_id_generation_mode) ---
	}
	kbts_ShapeUtf8WithUserId(Context, raw_data(Utf8), c.int(len(Utf8)), UserId, UserIdGenerationMode)
}


@(default_calling_convention="c", link_prefix="kbts_", require_results)
foreign lib {
	ShapeCurrentCodepointsIterator :: proc(Context: ^shape_context) -> shape_codepoint_iterator ---
	ShapeCodepointIteratorIsValid  :: proc(It: ^shape_codepoint_iterator) -> b32 ---
	ShapeGetShapeCodepoint         :: proc(Context: ^shape_context, CodepointIndex: c.int, Codepoint: ^shape_codepoint) -> b32 ---
	// Codepoint.Size has to be size_of(shape_codepoint2).
	ShapeGetShapeCodepoint2        :: proc(Context: ^shape_context, CodepointIndex: c.int, Codepoint: ^shape_codepoint2) -> b32 ---
}

@(require_results)
ShapeCodepointIteratorNext :: proc "contextless" (It: ^shape_codepoint_iterator) -> (Codepoint: shape_codepoint, CodepointIndex: c.int, Ok: b32) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapeCodepointIteratorNext :: proc(It: ^shape_codepoint_iterator, Codepoint: ^shape_codepoint, CodepointIndex: ^c.int) -> b32 ---
	}
	Ok = kbts_ShapeCodepointIteratorNext(It, &Codepoint, &CodepointIndex)
	return
}



@(require_results)
ShapeCodepointIteratorNext2 :: proc "contextless" (It: ^shape_codepoint_iterator) -> (Codepoint: shape_codepoint2, CodepointIndex: c.int, Ok: b32) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapeCodepointIteratorNext2 :: proc(It: ^shape_codepoint_iterator, Codepoint: ^shape_codepoint2, CodepointIndex: ^c.int) -> b32 ---
	}
	Codepoint.Size = size_of(shape_codepoint2)
	Ok = kbts_ShapeCodepointIteratorNext2(It, &Codepoint, &CodepointIndex)
	return
}

//
// Direct API
//
@(default_calling_convention="c", link_prefix="kbts_", require_results)
foreign lib {
	FreeFont     :: proc(Font: ^font) ---
	FontIsValid  :: proc(Font: ^font) -> b32 ---
	PlaceBlob    :: proc(Font: ^font, State: ^load_font_state, ScratchMemory: rawptr, OutputMemory: rawptr) -> load_font_error ---
	GetFontInfo  :: proc(Font: ^font, Info: ^font_info) ---
	GetFontInfo2 :: proc(Font: ^font, Info: ^font_info2) ---

	// Variable fonts
	GetVariationInfo          :: proc(Font: ^font, AxisCount: ^c.int, InstanceCount: ^c.int) ---
	NormalizeVariationVector  :: proc(Font: ^font, VariationVector: [^]f32, VariationVectorNormalized: [^]i16) ---
	GetVariationAxisInfo      :: proc(Font: ^font, AxisIndex: c.int, Info: ^variation_axis_info) -> b32 ---
	GetVariationInstance      :: proc(Font: ^font, InstanceIndex: c.int, Info: ^variation_instance_info, VariationVector: [^]f32) -> b32 ---

	// A shape_config is a bag of pre-computed data for a specific shaping setup.
	SizeOfShapeConfig  :: proc(Font: ^font, Script: script, Language: language) -> c.int ---
	SizeOfShapeConfig2 :: proc(Font: ^font, Script: script, Language: language, VariationVector: [^]f32) -> c.int ---
	PlaceShapeConfig2  :: proc(Font: ^font, Script: script, Language: language, VariationVector: [^]f32, Memory: rawptr, Uid: ^uid) -> ^shape_config ---
	CreateShapeConfig2 :: proc(Font: ^font, Script: script, Language: language, VariationVector: [^]f32, Allocator: allocator_function, AllocatorData: rawptr, Uid: ^uid) -> ^shape_config ---
	PlaceShapeConfig   :: proc(Font: ^font, Script: script, Language: language, Memory: rawptr) -> ^shape_config ---
	CreateShapeConfig  :: proc(Font: ^font, Script: script, Language: language, Allocator: allocator_function, AllocatorData: rawptr) -> ^shape_config ---
	DestroyShapeConfig :: proc(Config: ^shape_config) ---

	// A glyph_storage holds and recycles glyph data.
	InitializeGlyphStorage            :: proc(Storage: ^glyph_storage, Allocator: allocator_function, AllocatorData: rawptr) -> b32 ---
	InitializeGlyphStorageFixedMemory :: proc(Storage: ^glyph_storage, Memory: rawptr, MemorySize: c.int) -> b32 ---
	PushGlyph                         :: proc(Storage: ^glyph_storage, Font: ^font, Codepoint: rune, Config: ^glyph_config, UserId: c.int) -> ^glyph ---
	ClearActiveGlyphs                 :: proc(Storage: ^glyph_storage) ---
	FreeAllGlyphs                     :: proc(Storage: ^glyph_storage) ---
	CodepointToGlyph                  :: proc(Font: ^font, Codepoint: rune, Config: ^glyph_config, UserId: c.int) -> glyph ---
	CodepointToGlyphId                :: proc(Font: ^font, Codepoint: rune) -> c.int ---
	ActiveGlyphIterator               :: proc(Storage: ^glyph_storage) -> glyph_iterator ---

	// A glyph_config specifies glyph-specific shaping parameters.
	// A single glyph_config can be shared by multiple glyphs.

	DestroyGlyphConfig :: proc(Config: ^glyph_config) ---

	// A shape_scratchpad holds all transient runtime shaping data.
	// While the shape_config is immutable and can be trivially shared among threads, a shape_scratchpad is mutable and needs to be per-thread.
	SizeOfShapeScratchpad           :: proc(Config: ^shape_config) -> un ---
	PlaceShapeScratchpad            :: proc(Config: ^shape_config, Memory: rawptr, Allocator: allocator_function, AllocatorData: rawptr) -> ^shape_scratchpad ---
	PlaceShapeScratchpadFixedMemory :: proc(Config: ^shape_config, Memory: rawptr, Size: c.int) -> ^shape_scratchpad ---
	CreateShapeScratchpad           :: proc(Config: ^shape_config, Allocator: allocator_function, AllocatorData: rawptr) -> ^shape_scratchpad ---
	DestroyShapeScratchpad          :: proc(Scratchpad: ^shape_scratchpad) ---
}

@(require_results)
ShapeConfigUid :: proc "contextless" (Config: ^shape_config) -> (Uid: uid) {
	@(default_calling_convention="c")
	foreign lib {
		kbts_ShapeConfigUid :: proc(Config: ^shape_config, Uid: ^uid) ---
	}
	kbts_ShapeConfigUid(Config, &Uid)
	return
}

@(require_results)
CompressShapeConfigBufferSizes :: proc "contextless" (Config: ^shape_config) -> (MaximumOutputSize, ScratchSize: c.int) {
	@(default_calling_convention="c")
	foreign lib {
		kbts_CompressShapeConfigBufferSizes :: proc(Config: ^shape_config, MaximumOutputSize: ^c.int, ScratchSize: ^c.int) ---
	}
	kbts_CompressShapeConfigBufferSizes(Config, &MaximumOutputSize, &ScratchSize)
	return
}

@(require_results)
CompressShapeConfig :: proc "contextless" (Config: ^shape_config, ScratchMemory: rawptr, Output: []byte) -> (Compressed: ^shape_config, OutputSize: c.int) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_CompressShapeConfig :: proc(Config: ^shape_config, ScratchMemory: rawptr, OutputMemory: rawptr, OutputCapacity: c.int, OutputSize: ^c.int) -> ^shape_config ---
	}
	Compressed = kbts_CompressShapeConfig(Config, ScratchMemory, raw_data(Output), c.int(len(Output)), &OutputSize)
	return
}

@(require_results)
LoadFont :: proc "contextless" (Font: ^font, State: ^load_font_state, FontData: []byte, FontIndex: c.int) -> (ScratchSize, OutputSize: c.int, Err: load_font_error) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_LoadFont :: proc(Font: ^font, State: ^load_font_state, FontData: rawptr, FontDataSize: c.int, FontIndex: c.int, ScratchSize_: ^c.int, OutputSize_: ^c.int) -> load_font_error ---
	}
	Err = kbts_LoadFont(Font, State, raw_data(FontData), c.int(len(FontData)), FontIndex, &ScratchSize, &OutputSize)
	return
}

@(require_results)
FontCount :: proc "c" (FileData: []byte) -> c.int {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_FontCount :: proc(FileData: rawptr, FileSize: c.int) -> c.int ---
	}
	return kbts_FontCount(raw_data(FileData), c.int(len(FileData)))
}

@(require_results)
FontFromMemory :: proc "c" (FileData: []byte, FontIndex: c.int, Allocator: allocator_function, AllocatorData: rawptr) -> font {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_FontFromMemory :: proc(FileData: rawptr, FileSize: c.int, FontIndex: c.int, Allocator: allocator_function, AllocatorData: rawptr) -> font ---
	}
	return kbts_FontFromMemory(raw_data(FileData), c.int(len(FileData)), FontIndex, Allocator, AllocatorData)
}


@(require_results)
ShapeDirect :: proc "contextless" (Scratchpad: ^shape_scratchpad, Storage: ^glyph_storage, RunDirection: direction) -> (Output: glyph_iterator, Err: shape_error) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapeDirect :: proc(Scratchpad: ^shape_scratchpad, Storage: ^glyph_storage, RunDirection: direction, Output: ^glyph_iterator) -> shape_error ---
	}
	Err = kbts_ShapeDirect(Scratchpad, Storage, RunDirection, &Output)
	return
}

// VariationVectorNormalized is nil, or as big as the number of variation axes in the font (see NormalizeVariationVector).
@(require_results)
ShapeDirect2 :: proc "contextless" (Scratchpad: ^shape_scratchpad, Storage: ^glyph_storage, RunDirection: direction, VariationVectorNormalized: []i16 = nil) -> (Output: glyph_iterator, Err: shape_error) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_ShapeDirect2 :: proc(Scratchpad: ^shape_scratchpad, Storage: ^glyph_storage, RunDirection: direction, VariationVectorNormalized: [^]i16, Output: ^glyph_iterator) -> shape_error ---
	}
	Err = kbts_ShapeDirect2(Scratchpad, Storage, RunDirection, raw_data(VariationVectorNormalized), &Output)
	return
}


// Fills String with up to len(String) bytes of UTF-8 and returns the byte length of the whole string.
@(require_results)
LookupFontString :: proc "c" (Font: ^font, StringId: font_info_string_id, LanguageId: windows_language_id, String: []byte) -> c.int {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_LookupFontString :: proc(Font: ^font, StringId: font_info_string_id, LanguageId: windows_language_id, String: [^]byte, StringCapacity: c.int) -> c.int ---
	}
	return kbts_LookupFontString(Font, StringId, LanguageId, raw_data(String), c.int(len(String)))
}

// Writes the Windows language ids that match Language into Ids if they all fit, and returns how many there are.
@(require_results)
WindowsIdsForLanguage :: proc "c" (Language: language, Ids: []windows_language_id) -> c.int {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_WindowsIdsForLanguage :: proc(Language: language, Ids: [^]windows_language_id, IdCapacity: c.int) -> c.int ---
	}
	return kbts_WindowsIdsForLanguage(Language, raw_data(Ids), c.int(len(Ids)))
}

@(require_results)
SizeOfGlyphConfig :: proc "c" (ShapeConfig: ^shape_config, Overrides: []feature_override) -> c.int {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_SizeOfGlyphConfig :: proc(ShapeConfig: ^shape_config, Overrides: [^]feature_override, OverrideCount: c.int) -> c.int ---
	}
	return kbts_SizeOfGlyphConfig(ShapeConfig, raw_data(Overrides), c.int(len(Overrides)))
}

@(require_results)
PlaceGlyphConfig :: proc "c" (ShapeConfig: ^shape_config, Overrides: []feature_override, Memory: rawptr) -> ^glyph_config {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_PlaceGlyphConfig :: proc(ShapeConfig: ^shape_config, Overrides: [^]feature_override, OverrideCount: c.int, Memory: rawptr) -> ^glyph_config ---
	}
	return kbts_PlaceGlyphConfig(ShapeConfig, raw_data(Overrides), c.int(len(Overrides)), Memory)
}

@(require_results)
CreateGlyphConfig :: proc(ShapeConfig: ^shape_config, Overrides: []feature_override, Allocator: allocator_function, AllocatorData: rawptr) -> ^glyph_config {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_CreateGlyphConfig :: proc(ShapeConfig: ^shape_config, Overrides: [^]feature_override, OverrideCount: c.int, Allocator: allocator_function, AllocatorData: rawptr) -> ^glyph_config ---
	}
	return kbts_CreateGlyphConfig(ShapeConfig, raw_data(Overrides), c.int(len(Overrides)), Allocator, AllocatorData)
}

@(default_calling_convention="c", link_prefix="kbts_", require_results)
foreign lib {
	GlyphIteratorIsValid :: proc(It: ^glyph_iterator) -> b32 ---
}

@(require_results)
GlyphIteratorNext :: proc "contextless" (It: ^glyph_iterator) -> (Glyph: ^glyph, Ok: b32) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_GlyphIteratorNext :: proc(It: ^glyph_iterator, Glyph: ^^glyph) -> b32 ---
	}
	Ok = kbts_GlyphIteratorNext(It, &Glyph)
	return
}


//
// Segmentation
//
@(default_calling_convention="c", link_prefix="kbts_", require_results)
foreign lib {
	BreakBegin        :: proc(State: ^break_state, ParagraphDirection: direction, JapaneseLineBreakStyle: japanese_line_break_style, ConfigFlags: break_config_flags) ---
	BreakAddCodepoint :: proc(State: ^break_state, Codepoint: rune, PositionIncrement: c.int, EndOfText: b32) ---
	BreakEnd          :: proc(State: ^break_state) ---
}

@(require_results)
Break :: proc "contextless" (State: ^break_state) -> (Break: break_type, Ok: b32) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_Break :: proc(State: ^break_state, Break: ^break_type) -> b32 ---
	}
	Ok = kbts_Break(State, &Break)
	return
}


BreakEntireString :: proc "c" (Direction: direction, JapaneseLineBreakStyle: japanese_line_break_style, ConfigFlags: break_config_flags,
                               Input: []byte, InputFormat: text_format,
                               Breaks: []break_type, BreakCount: ^c.int,
                               BreakFlags: []break_flags, BreakFlagCount: ^c.int) {

	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_BreakEntireString :: proc(Direction: direction, JapaneseLineBreakStyle: japanese_line_break_style, ConfigFlags: break_config_flags,
			Input: rawptr, InputSizeInBytes: c.int, InputFormat: text_format,
			Breaks: [^]break_type, BreakCapacity: c.int, BreakCount: ^c.int,
			BreakFlags: [^]break_flags, BreakFlagCapacity: c.int, BreakFlagCount: ^c.int) ---
	}
	kbts_BreakEntireString(Direction, JapaneseLineBreakStyle, ConfigFlags, raw_data(Input), c.int(len(Input)), InputFormat, raw_data(Breaks), c.int(len(Breaks)), BreakCount, raw_data(BreakFlags), c.int(len(BreakFlags)), BreakFlagCount)
}

BreakEntireStringUtf32 :: proc "c" (Direction: direction, JapaneseLineBreakStyle: japanese_line_break_style, ConfigFlags: break_config_flags,
                                    Utf32: []rune,
                                    Breaks: []break_type, BreakCount: ^c.int,
                                    BreakFlags: []break_flags, BreakFlagCount: ^c.int) {

	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_BreakEntireStringUtf32 :: proc(Direction: direction, JapaneseLineBreakStyle: japanese_line_break_style, ConfigFlags: break_config_flags,
			Utf32: [^]rune, Utf32Count: c.int,
			Breaks: [^]break_type, BreakCapacity: c.int, BreakCount: ^c.int,
			BreakFlags: [^]break_flags, BreakFlagCapacity: c.int, BreakFlagCount: ^c.int) ---
	}
	kbts_BreakEntireStringUtf32(Direction, JapaneseLineBreakStyle, ConfigFlags, raw_data(Utf32), c.int(len(Utf32)), raw_data(Breaks), c.int(len(Breaks)), BreakCount, raw_data(BreakFlags), c.int(len(BreakFlags)), BreakFlagCount)
}

BreakEntireStringUtf8 :: proc "c" (Direction: direction, JapaneseLineBreakStyle: japanese_line_break_style, ConfigFlags: break_config_flags,
                                   Utf8: string,
                                   Breaks: []break_type, BreakCount: ^c.int,
                                   BreakFlags: []break_flags, BreakFlagCount: ^c.int) {

	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_BreakEntireStringUtf8 :: proc(Direction: direction, JapaneseLineBreakStyle: japanese_line_break_style, ConfigFlags: break_config_flags,
			Utf8: [^]byte, Utf8Length: c.int,
			Breaks: [^]break_type, BreakCapacity: c.int, BreakCount: ^c.int,
			BreakFlags: [^]break_flags, BreakFlagCapacity: c.int, BreakFlagCount: ^c.int) ---
	}
	kbts_BreakEntireStringUtf8(Direction, JapaneseLineBreakStyle, ConfigFlags, raw_data(Utf8), c.int(len(Utf8)), raw_data(Breaks), c.int(len(Breaks)), BreakCount, raw_data(BreakFlags), c.int(len(BreakFlags)), BreakFlagCount)
}



@(default_calling_convention="c", link_prefix="kbts_", require_results)
foreign lib {
	// Quick test for font support of a sequence of codepoints.
	FontCoverageTestBegin     :: proc(Test: ^font_coverage_test, Font: ^font) ---
	FontCoverageTestCodepoint :: proc(Test: ^font_coverage_test, Codepoint: rune) ---
	FontCoverageTestEnd       :: proc(Test: ^font_coverage_test) -> b32  ---

	ScriptDirection   :: proc(Script: script) -> direction ---
	ScriptIsComplex   :: proc(Script: script) -> b32 ---
	ScriptTagToScript :: proc(Tag: script_tag) -> script ---
}

@(require_results)
EncodeUtf8 :: proc "c" (Codepoint: rune) -> (Encoded: [4]u8, EncodedLength: c.int, Valid: b32) {
	return expand_values(kbts_EncodeUtf8(Codepoint))
}

@(default_calling_convention="c", require_results)
foreign lib {
	kbts_EncodeUtf8 :: proc(Codepoint: rune) -> encode_utf8 ---
}

@(require_results)
DecodeUtf8 :: proc "c" (Utf8: string) -> decode {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_DecodeUtf8 :: proc(Utf8: [^]byte, Length: un) -> decode ---
	}
	return kbts_DecodeUtf8(raw_data(Utf8), un(len(Utf8)))
}

@(require_results)
DecodeUtf16 :: proc "c" (Utf16: []u16, Flags: decode_utf16_flags = {}) -> decode {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_DecodeUtf16 :: proc(Utf16: [^]u16, Length: un, Flags: decode_utf16_flags) -> decode ---
	}
	return kbts_DecodeUtf16(raw_data(Utf16), un(len(Utf16)), Flags)
}

// This is a quick guess that stops at the first glyph that has a strong script/direction associated to it.
// It is convenient, but only works if you are sure your input text is mono-script and mono-direction.
@(require_results)
GuessTextProperties :: proc "contextless" (Text: []byte, Format: text_format) -> (Direction: direction, Script: script) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_GuessTextProperties :: proc(Text: rawptr, TextSizeInBytes: c.int, Format: text_format, Direction: ^direction, Script: ^script) ---
	}
	kbts_GuessTextProperties(raw_data(Text), c.int(len(Text)), Format, &Direction, &Script)
	return
}

// This is a quick guess that stops at the first glyph that has a strong script/direction associated to it.
// It is convenient, but only works if you are sure your input text is mono-script and mono-direction.
@(require_results)
GuessTextPropertiesUtf32 :: proc "contextless" (Utf32: []rune) -> (Direction: direction, Script: script) {
	@(default_calling_convention="c", require_results)
	foreign lib {
		kbts_GuessTextPropertiesUtf32 :: proc(Utf32: [^]rune, Utf32Count: c.int, Direction: ^direction, Script: ^script) ---
	}
	kbts_GuessTextPropertiesUtf32(raw_data(Utf32), c.int(len(Utf32)), &Direction, &Script)
	return
}

// This is a quick guess that stops at the first glyph that has a strong script/direction associated to it.
// It is convenient, but only works if you are sure your input text is mono-script and mono-direction._results)
@(require_results)
GuessTextPropertiesUtf8 :: proc "contextless" (Utf8: string) -> (Direction: direction, Script: script) {
	@(default_calling_convention="c",  require_results)
	foreign lib {
		kbts_GuessTextPropertiesUtf8 :: proc(Utf8: cstring, Utf8Length: c.int, Direction: ^direction, Script: ^script) ---
	}
	kbts_GuessTextPropertiesUtf8(cstring(raw_data(Utf8)), c.int(len(Utf8)), &Direction, &Script)
	return
}




@(require_results)
AllocatorFromOdinAllocator :: proc "contextless" (allocator: ^runtime.Allocator) -> (Allocator: allocator_function, AllocatorData: rawptr) {
	allocator_function :: proc "c" (Data: rawptr, Op: ^allocator_op) {
		if Data == nil {
			return
		}
		context = runtime.default_context()
		context.allocator = (^runtime.Allocator)(Data)^

		switch Op.Kind {
		case .NONE:
			return
		case .ALLOCATE:
			res, _ := runtime.mem_alloc(int(Op.Allocate.Size), runtime.DEFAULT_ALIGNMENT)
			Op.Allocate.Pointer = raw_data(res)
			Op.Allocate.Size	= u32(len(res))
		case .FREE:
			_ = runtime.mem_free(Op.Free.Pointer)
		}
	}

	return allocator_function, rawptr(allocator)
}
