#+build uefi
package sys_uefi

EFI_RUNTIME_SERVICES_SIGNATURE :: UINT64(0x56524553544e5552)
EFI_RUNTIME_SERVICES_REVISION  :: EFI_SPECIFICATION_VERSION

EFI_RUNTIME_SERVICES :: struct {
	Hdr:                       EFI_TABLE_HEADER,
	GetTime:                   EFI_GET_TIME,
	SetTime:                   EFI_SET_TIME,
	GetWakeupTime:             EFI_GET_WAKEUP_TIME,
	SetWakeupTime:             EFI_SET_WAKEUP_TIME,
	SetVirtualAddressMap:      EFI_SET_VIRTUAL_ADDRESS_MAP,
	ConvertPointer:            EFI_CONVERT_POINTER,
	GetVariable:               EFI_GET_VARIABLE,
	GetNextVariableName:       EFI_GET_NEXT_VARIABLE_NAME,
	SetVariable:               EFI_SET_VARIABLE,
	GetNextHighMonotonicCount: EFI_GET_NEXT_HIGH_MONO_COUNT,
	ResetSystem:               EFI_RESET_SYSTEM,
	UpdateCapsule:             EFI_UPDATE_CAPSULE,
	QueryCapsuleCapabilities:  EFI_QUERY_CAPSULE_CAPABILITIES,
	QueryVariableInfo:         EFI_QUERY_VARIABLE_INFO,
}

EFI_GLOBAL_VARIABLE           :: EFI_GUID{0x8be4df61, 0x93ca, 0x11d2, {0xaa, 0x0d, 0x00, 0xe0, 0x98, 0x03, 0x2b, 0x8c}}
EFI_HARDWARE_ERROR_VARIABLE   :: EFI_GUID{0x414e6bdd, 0xe47b, 0x47cc, {0xb2, 0x44, 0xbb, 0x61, 0x02, 0x0c, 0xf5, 0x16}}
EFI_MEMORY_RANGE_CAPSULE_GUID :: EFI_GUID{0xde9f0ec, 0x88b6, 0x428f, {0x97, 0x7a, 0x25, 0x8f, 0x1d, 0xe, 0x5e, 0x72}}
EFI_CAPSULE_REPORT_GUID       :: EFI_GUID{0x39b68c46, 0xf7fb, 0x441b, {0xb6, 0xec, 0x16, 0xb0, 0xf6, 0x98, 0x21, 0xf3}}

EFI_VARIABLE_NON_VOLATILE                          :: UINT32(0x00000001)
EFI_VARIABLE_BOOTSERVICE_ACCESS                    :: UINT32(0x00000002)
EFI_VARIABLE_RUNTIME_ACCESS                        :: UINT32(0x00000004)
EFI_VARIABLE_HARDWARE_ERROR_RECORD                 :: UINT32(0x00000008)
EFI_VARIABLE_TIME_BASED_AUTHENTICATED_WRITE_ACCESS :: UINT32(0x00000020)
EFI_VARIABLE_APPEND_WRITE                          :: UINT32(0x00000040)
EFI_VARIABLE_ENHANCED_AUTHENTICATED_ACCESS         :: UINT32(0x00000080)

EFI_VARIABLE_AUTHENTICATION_3_CERT_ID_SHA256 :: UINT8(1)
EFI_VARIABLE_AUTHENTICATION_3_TIMESTAMP_TYPE :: UINT8(1)
EFI_VARIABLE_AUTHENTICATION_3_NONCE_TYPE     :: UINT8(2)
EFI_VARIABLE_ENHANCED_AUTH_FLAG_UPDATE_CERT  :: UINT32(0x00000001)

EFI_VARIABLE_AUTHENTICATION_3_CERT_ID :: struct {
	Type:   UINT8,
	IdSize: UINT32,
}

EFI_VARIABLE_AUTHENTICATION_3 :: struct {
	Version:      UINT8,
	Type:         UINT8,
	MetadataSize: UINT32,
	Flags:        UINT32,
}

EFI_VARIABLE_AUTHENTICATION_3_NONCE :: struct {
	NonceSize: UINT32,
}

EFI_TIME :: struct {
	Year:       UINT16,
	Month:      UINT8,
	Day:        UINT8,
	Hour:       UINT8,
	Minute:     UINT8,
	Second:     UINT8,
	Pad1:       UINT8,
	Nanosecond: UINT32,
	TimeZone:   INT16,
	Daylight:   UINT8,
	Pad2:       UINT8,
}

EFI_TIME_ADJUST_DAYLIGHT :: UINT8(0x01)
EFI_TIME_IN_DAYLIGHT     :: UINT8(0x02)
EFI_UNSPECIFIED_TIMEZONE :: INT16(0x07ff)

EFI_TIME_CAPABILITIES :: struct {
	Resolution: UINT32,
	Accuracy:   UINT32,
	SetsToZero: BOOLEAN,
}

EFI_OPTIONAL_PTR :: UINTN(0x00000001)

EFI_RESET_TYPE :: enum u32 {
	Cold,
	Warm,
	Shutdown,
	PlatformSpecific,
}

EFI_CAPSULE_BLOCK_DESCRIPTOR :: struct {
	Length: UINT64,
	Union:  struct #raw_union {
		DataBlock:           EFI_PHYSICAL_ADDRESS,
		ContinuationPointer: EFI_PHYSICAL_ADDRESS,
	},
}

EFI_CAPSULE_HEADER :: struct {
	CapsuleGuid:      EFI_GUID,
	HeaderSize:       UINT32,
	Flags:            UINT32,
	CapsuleImageSize: UINT32,
}

CAPSULE_FLAGS_PERSIST_ACROSS_RESET  :: UINT32(0x00010000)
CAPSULE_FLAGS_POPULATE_SYSTEM_TABLE :: UINT32(0x00020000)
CAPSULE_FLAGS_INITIATE_RESET        :: UINT32(0x00040000)

EFI_CAPSULE_TABLE :: struct {
	CapsuleArrayNumber: UINT32,
	CapsulePtr:         [1]rawptr,
}

EFI_MEMORY_RANGE :: struct {
	Address: EFI_PHYSICAL_ADDRESS,
	Length:  UINT64,
}

EFI_MEMORY_RANGE_CAPSULE :: struct {
	Header:                EFI_CAPSULE_HEADER,
	OsRequestedMemoryType: UINT32,
	NumberOfMemoryRanges:  UINT64,
	MemoryRanges:          [0]EFI_MEMORY_RANGE,
}

EFI_MEMORY_RANGE_CAPSULE_RESULT :: struct {
	FirmwareMemoryRequirement: UINT64,
	NumberOfMemoryRanges:      UINT64,
}

EFI_OS_INDICATIONS_BOOT_TO_FW_UI                   :: UINT64(0x0000000000000001)
EFI_OS_INDICATIONS_TIMESTAMP_REVOCATION            :: UINT64(0x0000000000000002)
EFI_OS_INDICATIONS_FILE_CAPSULE_DELIVERY_SUPPORTED :: UINT64(0x0000000000000004)
EFI_OS_INDICATIONS_FMP_CAPSULE_SUPPORTED           :: UINT64(0x0000000000000008)
EFI_OS_INDICATIONS_CAPSULE_RESULT_VAR_SUPPORTED    :: UINT64(0x0000000000000010)
EFI_OS_INDICATIONS_START_OS_RECOVERY               :: UINT64(0x0000000000000020)
EFI_OS_INDICATIONS_START_PLATFORM_RECOVERY         :: UINT64(0x0000000000000040)
EFI_OS_INDICATIONS_JSON_CONFIG_DATA_REFRESH        :: UINT64(0x0000000000000080)

EFI_CAPSULE_RESULT_VARIABLE_HEADER :: struct {
	VariableTotalSize: UINT32,
	Reserved:          UINT32,
	CapsuleGuid:       EFI_GUID,
	CapsuleProcessed:  EFI_TIME,
	CapsuleStatus:     EFI_STATUS,
}

EFI_CAPSULE_RESULT_VARIABLE_FMP :: struct {
	Version:           UINT16,
	PayloadIndex:      UINT8,
	UpdateImageIndex:  UINT8,
	UpdateImageTypeId: EFI_GUID,
}

EFI_CAPSULE_RESULT_VARIABLE_JSON :: struct {
	Version:    UINT32,
	CapsuleId:  UINT32,
	RespLength: UINT32,
	Resp:       [0]UINT8,
}

REDFISH_DEFINED_JSON_SCHEMA :: UINT32(0xf000000)

EFI_GET_TIME                   :: #type proc "system" (Time: ^EFI_TIME, Capabilities: ^EFI_TIME_CAPABILITIES) -> EFI_STATUS
EFI_SET_TIME                   :: #type proc "system" (Time: ^EFI_TIME) -> EFI_STATUS
EFI_GET_WAKEUP_TIME            :: #type proc "system" (Enabled: ^BOOLEAN, Pending: ^BOOLEAN, Time: ^EFI_TIME) -> EFI_STATUS
EFI_SET_WAKEUP_TIME            :: #type proc "system" (Enable: BOOLEAN, Time: ^EFI_TIME) -> EFI_STATUS
EFI_SET_VIRTUAL_ADDRESS_MAP    :: #type proc "system" (MemoryMapSize: UINTN, DescriptorSize: UINTN, DescriptorVersion: UINT32, VirtualMap: [^]EFI_MEMORY_DESCRIPTOR) -> EFI_STATUS
EFI_CONVERT_POINTER            :: #type proc "system" (DebugDisposition: UINTN, Address: ^rawptr) -> EFI_STATUS
EFI_GET_VARIABLE               :: #type proc "system" (VariableName: cstring16, VendorGuid: ^EFI_GUID, Attributes: ^UINT32, DataSize: ^UINTN, Data: rawptr) -> EFI_STATUS
EFI_GET_NEXT_VARIABLE_NAME     :: #type proc "system" (VariableNameSize: ^UINTN, VariableName: [^]CHAR16, VendorGuid: ^EFI_GUID) -> EFI_STATUS
EFI_SET_VARIABLE               :: #type proc "system" (VariableName: cstring16, VendorGuid: ^EFI_GUID, Attributes: UINT32, DataSize: UINTN, Data: rawptr) -> EFI_STATUS
EFI_GET_NEXT_HIGH_MONO_COUNT   :: #type proc "system" (HighCount: ^UINT32) -> EFI_STATUS
EFI_RESET_SYSTEM               :: #type proc "system" (ResetType: EFI_RESET_TYPE, ResetStatus: EFI_STATUS, DataSize: UINTN, ResetData: rawptr) -> !
EFI_UPDATE_CAPSULE             :: #type proc "system" (CapsuleHeaderArray: [^]^EFI_CAPSULE_HEADER, CapsuleCount: UINTN, ScatterGatherList: EFI_PHYSICAL_ADDRESS) -> EFI_STATUS
EFI_QUERY_CAPSULE_CAPABILITIES :: #type proc "system" (CapsuleHeaderArray: [^]^EFI_CAPSULE_HEADER, CapsuleCount: UINTN, MaximumCapsuleSize: ^UINT64, ResetType: ^EFI_RESET_TYPE) -> EFI_STATUS
EFI_QUERY_VARIABLE_INFO        :: #type proc "system" (Attributes: UINT32, MaximumVariableStorageSize: ^UINT64, RemainingVariableStorageSize: ^UINT64, MaximumVariableSize: ^UINT64) -> EFI_STATUS
