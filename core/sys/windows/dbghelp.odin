#+build windows
package sys_windows

foreign import "system:Dbghelp.lib"

RVA :: DWORD

MINIDUMP_LOCATION_DESCRIPTOR :: struct {
	DataSize: ULONG32,
	Rva:      RVA,
}

MINIDUMP_DIRECTORY :: struct {
	StreamType: ULONG32,
	Location:   MINIDUMP_LOCATION_DESCRIPTOR,
}

MINIDUMP_EXCEPTION_INFORMATION :: struct #max_field_align(4) {
	ThreadId:          DWORD,
	ExceptionPointers: ^EXCEPTION_POINTERS,
	ClientPointers:    BOOL,
}

MINIDUMP_MEMORY_INFO :: struct {
	BaseAddress:       ULONG64,
	AllocationBase:    ULONG64,
	AllocationProtect: ULONG32,
	__alignment1:      ULONG32,
	RegionSize:        ULONG64,
	State:             ULONG32,
	Protect:           ULONG32,
	Type:              ULONG32,
	__alignment2:      ULONG32,
}

MINIDUMP_USER_STREAM :: struct {
	Type:       ULONG32,
	BufferSize: ULONG,
	Buffer:     PVOID,
}

MINIDUMP_USER_STREAM_INFORMATION :: struct {
	UserStreamCount: ULONG,
	UserStreamArray: ^MINIDUMP_USER_STREAM,
}

MINIDUMP_CALLBACK_ROUTINE :: #type proc "system" (
	CallbackParam: PVOID,
	CallbackInput: ^MINIDUMP_CALLBACK_INPUT,
	CallbackOutpu: ^MINIDUMP_CALLBACK_OUTPUT,
) -> BOOL

MINIDUMP_CALLBACK_INFORMATION :: struct {
	CallbackRoutine: MINIDUMP_CALLBACK_ROUTINE,
	CallbackParam:   PVOID,
}

MINIDUMP_CALLBACK_TYPE :: enum ULONG {
	ModuleCallback,
	ThreadCallback,
	ThreadExCallback,
	IncludeThreadCallback,
	IncludeModuleCallback,
	MemoryCallback,
	CancelCallback,
	WriteKernelMinidumpCallback,
	KernelMinidumpStatusCallback,
	RemoveMemoryCallback,
	IncludeVmRegionCallback,
	IoStartCallback,
	IoWriteAllCallback,
	IoFinishCallback,
	ReadMemoryFailureCallback,
	SecondaryFlagsCallback,
	IsProcessSnapshotCallback,
	VmStartCallback,
	VmQueryCallback,
	VmPreReadCallback,
	VmPostReadCallback,
}

MINIDUMP_SECONDARY_FLAG :: enum ULONG {
	WithoutPowerInfo = 0,
}
MINIDUMP_SECONDARY_FLAGS :: distinct bit_set[MINIDUMP_SECONDARY_FLAG; ULONG]
MiniSecondaryWithoutPowerInfo :: MINIDUMP_SECONDARY_FLAGS{.WithoutPowerInfo}
MiniSecondaryValidFlags       :: MINIDUMP_SECONDARY_FLAGS{.WithoutPowerInfo}

MINIDUMP_CALLBACK_INPUT :: struct {
	ProcessId:     ULONG,
	ProcessHandle: HANDLE,
	CallbackType:  MINIDUMP_CALLBACK_TYPE,
	using _: struct #raw_union {
		Status:            HRESULT                               `raw_union_tag:"KernelMinidumpStatusCallback"`,
		Thread:            MINIDUMP_THREAD_CALLBACK              `raw_union_tag:"ThreadCallback"`,
		ThreadEx:          MINIDUMP_THREAD_EX_CALLBACK           `raw_union_tag:"ThreadExCallback"`,
		Module:            MINIDUMP_MODULE_CALLBACK              `raw_union_tag:"ModuleCallback"`,
		IncludeThread:     MINIDUMP_INCLUDE_THREAD_CALLBACK      `raw_union_tag:"IncludeThreadCallback"`,
		IncludeModule:     MINIDUMP_INCLUDE_MODULE_CALLBACK      `raw_union_tag:"IncludeModuleCallback"`,
		Io:                MINIDUMP_IO_CALLBACK                  `raw_union_tag:"IoStartCallback,IoWriteAllCallback,IoFinishCallback"`,
		ReadMemoryFailure: MINIDUMP_READ_MEMORY_FAILURE_CALLBACK `raw_union_tag:"ReadMemoryFailureCallback"`,
		SecondaryFlags:    MINIDUMP_SECONDARY_FLAGS              `raw_union_tag:"SecondaryFlagsCallback"`,
		VmQuery:           MINIDUMP_VM_QUERY_CALLBACK            `raw_union_tag:"VmQueryCallback"`,
		VmPreRead:         MINIDUMP_VM_PRE_READ_CALLBACK         `raw_union_tag:"VmPreReadCallback"`,
		VmPostRead:        MINIDUMP_VM_POST_READ_CALLBACK        `raw_union_tag:"VmPostReadCallback"`,
	},
}

_MINIDUMP_ARM64_PAD :: ULONG when ODIN_ARCH == .arm64 else struct {}

MINIDUMP_THREAD_CALLBACK :: struct {
	ThreadId:      ULONG,
	ThreadHandle:  HANDLE,
	Pad:           _MINIDUMP_ARM64_PAD,
	Context:       CONTEXT,
	SizeOfContext: ULONG,
	StackBase:     ULONG64,
	StackEnd:      ULONG64,
}

MINIDUMP_THREAD_EX_CALLBACK :: struct {
	ThreadId:         ULONG,
	ThreadHandle:     HANDLE,
	Pad:              _MINIDUMP_ARM64_PAD,
	Context:          CONTEXT,
	SizeOfContext:    ULONG,
	StackBase:        ULONG64,
	StackEnd:         ULONG64,
	BackingStoreBase: ULONG64,
	BackingStoreEnd:  ULONG64,
}

MINIDUMP_INCLUDE_THREAD_CALLBACK :: struct {
	ThreadId: ULONG,
}

// NOTE(jakubtomsu): From verrsrc.h
VS_FIXEDFILEINFO :: struct {
	dwSignature:        DWORD, /* e.g. 0xfeef04bd */
	dwStrucVersion:     DWORD, /* e.g. 0x00000042 = "0.42" */
	dwFileVersionMS:    DWORD, /* e.g. 0x00030075 = "3.75" */
	dwFileVersionLS:    DWORD, /* e.g. 0x00000031 = "0.31" */
	dwProductVersionMS: DWORD, /* e.g. 0x00030010 = "3.10" */
	dwProductVersionLS: DWORD, /* e.g. 0x00000031 = "0.31" */
	dwFileFlagsMask:    DWORD, /* = 0x3F for version "0.42" */
	dwFileFlags:        DWORD, /* e.g. VFF_DEBUG | VFF_PRERELEASE */
	dwFileOS:           DWORD, /* e.g. VOS_DOS_WINDOWS16 */
	dwFileType:         DWORD, /* e.g. VFT_DRIVER */
	dwFileSubtype:      DWORD, /* e.g. VFT2_DRV_KEYBOARD */
	dwFileDateMS:       DWORD, /* e.g. 0 */
	dwFileDateLS:       DWORD, /* e.g. 0 */
}

MINIDUMP_MODULE_CALLBACK :: struct {
	FullPath:         ^WCHAR,
	BaseOfImage:      ULONG64,
	SizeOfImage:      ULONG,
	CheckSum:         ULONG,
	TimeDateStamp:    ULONG,
	VersionInfo:      VS_FIXEDFILEINFO,
	CvRecord:         PVOID,
	SizeOfCvRecord:   ULONG,
	MiscRecord:       PVOID,
	SizeOfMiscRecord: ULONG,
}

MINIDUMP_INCLUDE_MODULE_CALLBACK :: struct {
	BaseOfImage: u64,
}

MINIDUMP_IO_CALLBACK :: struct {
	Handle:      HANDLE,
	Offset:      ULONG64,
	Buffer:      PVOID,
	BufferBytes: ULONG,
}

MINIDUMP_READ_MEMORY_FAILURE_CALLBACK :: struct {
	Offset:        ULONG64,
	Bytes:         ULONG,
	FailureStatus: HRESULT,
}

MINIDUMP_VM_QUERY_CALLBACK :: struct {
	Offset: ULONG64,
}

MINIDUMP_VM_PRE_READ_CALLBACK :: struct {
	Offset: ULONG64,
	Buffer: PVOID,
	Size:   ULONG,
}

MINIDUMP_VM_POST_READ_CALLBACK :: struct {
	Offset:    ULONG64,
	Buffer:    PVOID,
	Size:      ULONG,
	Completed: ULONG,
	Status:    HRESULT,
}

MINIDUMP_CALLBACK_OUTPUT :: struct {
	using _: struct #raw_union {
		ModuleWriteFlags: ULONG,
		ThreadWriteFlags: ULONG,
		SecondaryFlags:   ULONG,
		using _: struct {
			MemoryBase: ULONG64,
			MemorySize: ULONG,
		},
		using _: struct {
			CheckCancel: BOOL,
			Cancel:      BOOL,
		},
		Handle: HANDLE,
		using _: struct {
			VmRegion: MINIDUMP_MEMORY_INFO,
			Continue: BOOL,
		},
		using _: struct {
			VmQueryStatus: HRESULT,
			VmQueryResult: MINIDUMP_MEMORY_INFO,
		},
		using _: struct {
			VmReadStatus:         HRESULT,
			VmReadBytesCompleted: ULONG,
		},
		Status: HRESULT,
	},
}

MINIDUMP_TYPE :: enum u32 {
	Normal                         = 0x00000000,
	WithDataSegs                   = 0x00000001,
	WithFullMemory                 = 0x00000002,
	WithHandleData                 = 0x00000004,
	FilterMemory                   = 0x00000008,
	ScanMemory                     = 0x00000010,
	WithUnloadedModules            = 0x00000020,
	WithIndirectlyReferencedMemory = 0x00000040,
	FilterModulePaths              = 0x00000080,
	WithProcessThreadData          = 0x00000100,
	WithPrivateReadWriteMemory     = 0x00000200,
	WithoutOptionalData            = 0x00000400,
	WithFullMemoryInfo             = 0x00000800,
	WithThreadInfo                 = 0x00001000,
	WithCodeSegs                   = 0x00002000,
	WithoutAuxiliaryState          = 0x00004000,
	WithFullAuxiliaryState         = 0x00008000,
	WithPrivateWriteCopyMemory     = 0x00010000,
	IgnoreInaccessibleMemory       = 0x00020000,
	WithTokenInformation           = 0x00040000,
	WithModuleHeaders              = 0x00080000,
	FilterTriage                   = 0x00100000,
	WithAvxXStateContext           = 0x00200000,
	WithIptTrace                   = 0x00400000,
	ScanInaccessiblePartialPages   = 0x00800000,
	FilterWriteCombinedMemory      = 0x01000000,
	ValidTypeFlags                 = 0x01ffffff,
}

SYMBOL_INFO :: struct {
	SizeOfStruct: ULONG,
	TypeIndex:    ULONG,
	Reserved:     [2]ULONG64,
	Index:        ULONG,
	Size:         ULONG,
	ModBase:      ULONG64,
	Flags:        ULONG,
	Value:        ULONG64,
	Address:      ULONG64,
	Register:     ULONG,
	Scope:        ULONG,
	Tag:          ULONG,
	NameLen:      ULONG,
	MaxNameLen:   ULONG,
	Name:         [1]CHAR,
}

SYMBOL_INFOW :: struct {
	SizeOfStruct: ULONG,
	TypeIndex:    ULONG,
	Reserved:     [2]ULONG64,
	Index:        ULONG,
	Size:         ULONG,
	ModBase:      ULONG64,
	Flags:        ULONG,
	Value:        ULONG64,
	Address:      ULONG64,
	Register:     ULONG,
	Scope:        ULONG,
	Tag:          ULONG,
	NameLen:      ULONG,
	MaxNameLen:   ULONG,
	Name:         [1]WCHAR,
}

IMAGEHLP_LINE64 :: struct {
	SizeOfStruct: DWORD,
	Key:          PVOID,
	LineNumber:   DWORD,
	FileName:     PCHAR,
	Address:      DWORD64,
}

IMAGEHLP_LINEW64 :: struct {
	SizeOfStruct: DWORD,
	Key:          PVOID,
	LineNumber:   DWORD,
	FileName:     PWSTR,
	Address:      DWORD64,
}

PSYMBOL_INFO      :: ^SYMBOL_INFO
PSYMBOL_INFOW     :: ^SYMBOL_INFOW
PIMAGEHLP_LINE64  :: ^IMAGEHLP_LINE64
PIMAGEHLP_LINEW64 :: ^IMAGEHLP_LINEW64

SYM_TYPE :: enum c_int {
	None = 0,
	Coff,
	Cv,
	Pdb,
	Export,
	Deferred,
	Sym,
	Dia,
	Virtual,
	NumSymTypes,
}

MODLOAD_DATA :: struct {
	ssize: DWORD,
	ssig:  DWORD,
	data:  PVOID,
	size:  DWORD,
	flags: DWORD,
}
PMODLOAD_DATA :: ^MODLOAD_DATA

IMAGEHLP_MODULE64 :: struct {
	SizeOfStruct:    DWORD,
	BaseOfImage:     DWORD64,
	ImageSize:       DWORD,
	TimeDateStamp:   DWORD,
	CheckSum:        DWORD,
	NumSyms:         DWORD,
	SymType:         SYM_TYPE,
	ModuleName:      [32]CHAR,
	ImageName:       [256]CHAR,
	LoadedImageName: [256]CHAR,
	LoadedPdbName:   [256]CHAR,
	CVSig:           DWORD,
	CVData:          [MAX_PATH * 3]CHAR,
	PdbSig:          DWORD,
	PdbSig70:        GUID,
	PdbAge:          DWORD,
	PdbUnmatched:    BOOL,
	DbgUnmatched:    BOOL,
	LineNumbers:     BOOL,
	GlobalSymbols:   BOOL,
	TypeInfo:        BOOL,
	SourceIndexed:   BOOL,
	Publics:         BOOL,
	MachineType:     DWORD,
	Reserved:        DWORD,
}
PIMAGEHLP_MODULE64 :: ^IMAGEHLP_MODULE64

IMAGEHLP_MODULEW64 :: struct {
	SizeOfStruct:    DWORD,
	BaseOfImage:     DWORD64,
	ImageSize:       DWORD,
	TimeDateStamp:   DWORD,
	CheckSum:        DWORD,
	NumSyms:         DWORD,
	SymType:         SYM_TYPE,
	ModuleName:      [32]WCHAR,
	ImageName:       [256]WCHAR,
	LoadedImageName: [256]WCHAR,
	LoadedPdbName:   [256]WCHAR,
	CVSig:           DWORD,
	CVData:          [MAX_PATH * 3]WCHAR,
	PdbSig:          DWORD,
	PdbSig70:        GUID,
	PdbAge:          DWORD,
	PdbUnmatched:    BOOL,
	DbgUnmatched:    BOOL,
	LineNumbers:     BOOL,
	GlobalSymbols:   BOOL,
	TypeInfo:        BOOL,
	SourceIndexed:   BOOL,
	Publics:         BOOL,
	MachineType:     DWORD,
	Reserved:        DWORD,
}
PIMAGEHLP_MODULEW64 :: ^IMAGEHLP_MODULEW64

IMAGEHLP_STACK_FRAME :: struct {
	InstructionOffset:  ULONG64,
	ReturnOffset:       ULONG64,
	FrameOffset:        ULONG64,
	StackOffset:        ULONG64,
	BackingStoreOffset: ULONG64,
	FuncTableEntry:     ULONG64,
	Params:             [4]ULONG64,
	Reserved:           [5]ULONG64,
	Virtual:            BOOL,
	Reserved2:          ULONG,
}
PIMAGEHLP_STACK_FRAME :: ^IMAGEHLP_STACK_FRAME
PIMAGEHLP_CONTEXT     :: PVOID

IMAGEHLP_SYMBOL_TYPE_INFO :: enum c_int {
	GET_SYMTAG,
	GET_SYMNAME,
	GET_LENGTH,
	GET_TYPE,
	GET_TYPEID,
	GET_BASETYPE,
	GET_ARRAYINDEXTYPEID,
	FINDCHILDREN,
	GET_DATAKIND,
	GET_ADDRESSOFFSET,
	GET_OFFSET,
	GET_VALUE,
	GET_COUNT,
	GET_CHILDRENCOUNT,
	GET_BITPOSITION,
	GET_VIRTUALBASECLASS,
	GET_VIRTUALTABLESHAPEID,
	GET_VIRTUALBASEPOINTEROFFSET,
	GET_CLASSPARENTID,
	GET_NESTED,
	GET_SYMINDEX,
	GET_LEXICALPARENT,
	GET_ADDRESS,
	GET_THISADJUST,
	GET_UDTKIND,
	IS_EQUIV_TO,
	GET_CALLING_CONVENTION,
	IS_CLOSE_EQUIV_TO,
	GTIEX_REQS_VALID,
	GET_VIRTUALBASEOFFSET,
	GET_VIRTUALBASEDISPINDEX,
	GET_IS_REFERENCE,
	GET_INDIRECTVIRTUALBASECLASS,
	GET_VIRTUALBASETABLETYPE,
	GET_OBJECTPOINTERTYPE,
	GET_DISCRIMINATEDUNION_TAG_TYPEID,
	GET_DISCRIMINATEDUNION_TAG_OFFSET,
	GET_DISCRIMINATEDUNION_TAG_RANGESCOUNT,
	GET_DISCRIMINATEDUNION_TAG_RANGES,
	MAX,
}

TI_FINDCHILDREN_PARAMS :: struct {
	Count:   ULONG,
	Start:   ULONG,
	ChildId: [1]ULONG,
}

// DIA SDK cvconst.h enums used with SymGetTypeInfo and SYMBOL_INFO.Tag.
SymTagEnum :: enum ULONG {
	Null,
	Exe,
	Compiland,
	CompilandDetails,
	CompilandEnv,
	Function,
	Block,
	Data,
	Annotation,
	Label,
	PublicSymbol,
	UDT,
	Enum,
	FunctionType,
	PointerType,
	ArrayType,
	BaseType,
	Typedef,
	BaseClass,
	Friend,
	FunctionArgType,
	FuncDebugStart,
	FuncDebugEnd,
	UsingNamespace,
	VTableShape,
	VTable,
	Custom,
	Thunk,
	CustomType,
	ManagedType,
	Dimension,
	CallSite,
	InlineSite,
	BaseInterface,
	VectorType,
	MatrixType,
	HLSLType,
	Caller,
	Callee,
	Export,
	HeapAllocationSite,
	CoffGroup,
	Inlinee,
	TaggedUnionCase,
	Max,
}

UdtKind :: enum ULONG {
	Struct,
	Class,
	Union,
	Interface,
	TaggedUnion,
}

BasicType :: enum ULONG {
	NoType   = 0,
	Void     = 1,
	Char     = 2,
	WChar    = 3,
	Int      = 6,
	UInt     = 7,
	Float    = 8,
	BCD      = 9,
	Bool     = 10,
	Long     = 13,
	ULong    = 14,
	Currency = 25,
	Date     = 26,
	Variant  = 27,
	Complex  = 28,
	Bit      = 29,
	BSTR     = 30,
	Hresult  = 31,
	Char16   = 32,
	Char32   = 33,
	Char8    = 34,
	Vector   = 35,
}

CV_AMD64_RAX :: 328
CV_AMD64_RBX :: 329
CV_AMD64_RCX :: 330
CV_AMD64_RDX :: 331
CV_AMD64_RSI :: 332
CV_AMD64_RDI :: 333
CV_AMD64_RBP :: 334
CV_AMD64_RSP :: 335
CV_AMD64_R8  :: 336
CV_AMD64_R9  :: 337
CV_AMD64_R10 :: 338
CV_AMD64_R11 :: 339
CV_AMD64_R12 :: 340
CV_AMD64_R13 :: 341
CV_AMD64_R14 :: 342
CV_AMD64_R15 :: 343

PSYM_ENUMERATESYMBOLS_CALLBACK  :: #type proc "system" (pSymInfo: PSYMBOL_INFO, SymbolSize: ULONG, UserContext: PVOID) -> BOOL
PSYM_ENUMERATESYMBOLS_CALLBACKW :: #type proc "system" (pSymInfo: PSYMBOL_INFOW, SymbolSize: ULONG, UserContext: PVOID) -> BOOL

SYMFLAG_VALUEPRESENT       :: 0x00000001
SYMFLAG_REGISTER           :: 0x00000008
SYMFLAG_REGREL             :: 0x00000010
SYMFLAG_FRAMEREL           :: 0x00000020
SYMFLAG_PARAMETER          :: 0x00000040
SYMFLAG_LOCAL              :: 0x00000080
SYMFLAG_CONSTANT           :: 0x00000100
SYMFLAG_EXPORT             :: 0x00000200
SYMFLAG_FORWARDER          :: 0x00000400
SYMFLAG_FUNCTION           :: 0x00000800
SYMFLAG_VIRTUAL            :: 0x00001000
SYMFLAG_THUNK              :: 0x00002000
SYMFLAG_TLSREL             :: 0x00004000
SYMFLAG_SLOT               :: 0x00008000
SYMFLAG_ILREL              :: 0x00010000
SYMFLAG_METADATA           :: 0x00020000
SYMFLAG_CLR_TOKEN          :: 0x00040000
SYMFLAG_NULL               :: 0x00080000
SYMFLAG_FUNC_NO_RETURN     :: 0x00100000
SYMFLAG_SYNTHETIC_ZEROBASE :: 0x00200000
SYMFLAG_PUBLIC_CODE        :: 0x00400000
SYMFLAG_REGREL_ALIASINDIR  :: 0x00800000
SYMFLAG_FIXUP_ARM64X       :: 0x01000000
SYMFLAG_GLOBAL             :: 0x02000000
SYMFLAG_COMPLEX            :: 0x04000000
SYMFLAG_RESET              :: 0x80000000

SYMSEARCH_MASKOBJS    :: 0x01
SYMSEARCH_RECURSE     :: 0x02
SYMSEARCH_GLOBALSONLY :: 0x04
SYMSEARCH_ALLITEMS    :: 0x08

SLMFLAG_VIRTUAL    :: 0x1
SLMFLAG_ALT_INDEX  :: 0x2
SLMFLAG_NO_SYMBOLS :: 0x4

SYMOPT_CASE_INSENSITIVE          :: 0x00000001
SYMOPT_UNDNAME                   :: 0x00000002
SYMOPT_DEFERRED_LOADS            :: 0x00000004
SYMOPT_NO_CPP                    :: 0x00000008
SYMOPT_LOAD_LINES                :: 0x00000010
SYMOPT_OMAP_FIND_NEAREST         :: 0x00000020
SYMOPT_LOAD_ANYTHING             :: 0x00000040
SYMOPT_IGNORE_CVREC              :: 0x00000080
SYMOPT_NO_UNQUALIFIED_LOADS      :: 0x00000100
SYMOPT_FAIL_CRITICAL_ERRORS      :: 0x00000200
SYMOPT_EXACT_SYMBOLS             :: 0x00000400
SYMOPT_ALLOW_ABSOLUTE_SYMBOLS    :: 0x00000800
SYMOPT_IGNORE_NT_SYMPATH         :: 0x00001000
SYMOPT_INCLUDE_32BIT_MODULES     :: 0x00002000
SYMOPT_PUBLICS_ONLY              :: 0x00004000
SYMOPT_NO_PUBLICS                :: 0x00008000
SYMOPT_AUTO_PUBLICS              :: 0x00010000
SYMOPT_NO_IMAGE_SEARCH           :: 0x00020000
SYMOPT_SECURE                    :: 0x00040000
SYMOPT_NO_PROMPTS                :: 0x00080000
SYMOPT_OVERWRITE                 :: 0x00100000
SYMOPT_IGNORE_IMAGEDIR           :: 0x00200000
SYMOPT_FLAT_DIRECTORY            :: 0x00400000
SYMOPT_FAVOR_COMPRESSED          :: 0x00800000
SYMOPT_ALLOW_ZERO_ADDRESS        :: 0x01000000
SYMOPT_DISABLE_SYMSRV_AUTODETECT :: 0x02000000
SYMOPT_READONLY_CACHE            :: 0x04000000
SYMOPT_SYMPATH_LAST              :: 0x08000000
SYMOPT_DISABLE_FAST_SYMBOLS      :: 0x10000000
SYMOPT_DISABLE_SYMSRV_TIMEOUT    :: 0x20000000
SYMOPT_DISABLE_SRVSTAR_ON_STARTUP :: 0x40000000
SYMOPT_DEBUG                     :: 0x80000000

@(default_calling_convention = "system")
foreign Dbghelp {
	MiniDumpWriteDump :: proc(
		hProcess:        HANDLE,
		ProcessId:       DWORD,
		hFile:           HANDLE,
		DumpType:        MINIDUMP_TYPE,
		ExceptionParam:  ^MINIDUMP_EXCEPTION_INFORMATION,
		UserStreamParam: ^MINIDUMP_USER_STREAM_INFORMATION,
		CallbackPara:    ^MINIDUMP_CALLBACK_INFORMATION,
	) -> BOOL ---
	
	MiniDumpReadDumpStream :: proc(
		BaseOfDump:    PVOID,
		StreamNumber:  ULONG,
		Dir:           ^^MINIDUMP_DIRECTORY,
		StreamPointer: ^PVOID,
		StreamSize:    ^ULONG,
	) -> BOOL ---

	SymInitialize         :: proc(hProcess: HANDLE, UserSearchPath: PCSTR, fInvadeProcess: BOOL) -> BOOL ---
	SymCleanup            :: proc(hProcess: HANDLE) -> BOOL ---
	SymSetOptions         :: proc(SymOptions: DWORD) -> DWORD ---
	SymLoadModuleEx       :: proc(hProcess: HANDLE, hFile: HANDLE, ImageName: PCSTR, ModuleName: PCSTR, BaseOfDll: DWORD64, DllSize: DWORD, Data: PMODLOAD_DATA, Flags: DWORD) -> DWORD64 ---
	SymLoadModuleExW      :: proc(hProcess: HANDLE, hFile: HANDLE, ImageName: PCWSTR, ModuleName: PCWSTR, BaseOfDll: DWORD64, DllSize: DWORD, Data: PMODLOAD_DATA, Flags: DWORD) -> DWORD64 ---
	SymUnloadModule64     :: proc(hProcess: HANDLE, BaseOfDll: DWORD64) -> BOOL ---
	SymGetModuleInfo64    :: proc(hProcess: HANDLE, qwAddr: DWORD64, ModuleInfo: PIMAGEHLP_MODULE64) -> BOOL ---
	SymGetModuleInfoW64   :: proc(hProcess: HANDLE, qwAddr: DWORD64, ModuleInfo: PIMAGEHLP_MODULEW64) -> BOOL ---
	SymGetTypeInfo        :: proc(hProcess: HANDLE, ModBase: DWORD64, TypeId: ULONG, GetType: IMAGEHLP_SYMBOL_TYPE_INFO, pInfo: PVOID) -> BOOL ---
	SymSetContext         :: proc(hProcess: HANDLE, StackFrame: PIMAGEHLP_STACK_FRAME, Context: PIMAGEHLP_CONTEXT) -> BOOL ---
	SymEnumSymbols        :: proc(hProcess: HANDLE, BaseOfDll: ULONG64, Mask: PCSTR, EnumSymbolsCallback: PSYM_ENUMERATESYMBOLS_CALLBACK, UserContext: PVOID) -> BOOL ---
	SymEnumSymbolsW       :: proc(hProcess: HANDLE, BaseOfDll: ULONG64, Mask: PCWSTR, EnumSymbolsCallback: PSYM_ENUMERATESYMBOLS_CALLBACKW, UserContext: PVOID) -> BOOL ---
	SymSearch             :: proc(hProcess: HANDLE, BaseOfDll: ULONG64, Index: DWORD, SymTag: DWORD, Mask: PCSTR, Address: DWORD64, EnumSymbolsCallback: PSYM_ENUMERATESYMBOLS_CALLBACK, UserContext: PVOID, Options: DWORD) -> BOOL ---
	SymSearchW            :: proc(hProcess: HANDLE, BaseOfDll: ULONG64, Index: DWORD, SymTag: DWORD, Mask: PCWSTR, Address: DWORD64, EnumSymbolsCallback: PSYM_ENUMERATESYMBOLS_CALLBACKW, UserContext: PVOID, Options: DWORD) -> BOOL ---
	SymEnumTypes          :: proc(hProcess: HANDLE, BaseOfDll: ULONG64, EnumSymbolsCallback: PSYM_ENUMERATESYMBOLS_CALLBACK, UserContext: PVOID) -> BOOL ---
	SymEnumTypesW         :: proc(hProcess: HANDLE, BaseOfDll: ULONG64, EnumSymbolsCallback: PSYM_ENUMERATESYMBOLS_CALLBACKW, UserContext: PVOID) -> BOOL ---
	SymFromAddr           :: proc(hProcess: HANDLE, Address: DWORD64, Displacement: PDWORD64, Symbol: PSYMBOL_INFO) -> BOOL ---
	SymFromAddrW          :: proc(hProcess: HANDLE, Address: DWORD64, Displacement: PDWORD64, Symbol: PSYMBOL_INFOW) -> BOOL ---
	SymGetLineFromAddr64  :: proc(hProcess: HANDLE, Address: DWORD64, Displacement: PDWORD, Line: PIMAGEHLP_LINE64) -> BOOL ---
	SymGetLineFromAddrW64 :: proc(hProcess: HANDLE, Address: DWORD64, Displacement: PDWORD, Line: PIMAGEHLP_LINEW64) -> BOOL ---
}
