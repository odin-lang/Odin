#+build uefi
package sys_uefi

EFI_BOOT_SERVICES_SIGNATURE :: UINT64(0x56524553544f4f42)
EFI_BOOT_SERVICES_REVISION  :: EFI_SPECIFICATION_VERSION

EFI_BOOT_SERVICES :: struct {
	Hdr:                                 EFI_TABLE_HEADER,
	RaiseTPL:                            EFI_RAISE_TPL,
	RestoreTPL:                          EFI_RESTORE_TPL,
	AllocatePages:                       EFI_ALLOCATE_PAGES,
	FreePages:                           EFI_FREE_PAGES,
	GetMemoryMap:                        EFI_GET_MEMORY_MAP,
	AllocatePool:                        EFI_ALLOCATE_POOL,
	FreePool:                            EFI_FREE_POOL,
	CreateEvent:                         EFI_CREATE_EVENT,
	SetTimer:                            EFI_SET_TIMER,
	WaitForEvent:                        EFI_WAIT_FOR_EVENT,
	SignalEvent:                         EFI_SIGNAL_EVENT,
	CloseEvent:                          EFI_CLOSE_EVENT,
	CheckEvent:                          EFI_CHECK_EVENT,
	InstallProtocolInterface:            EFI_INSTALL_PROTOCOL_INTERFACE,
	ReinstallProtocolInterface:          EFI_REINSTALL_PROTOCOL_INTERFACE,
	UninstallProtocolInterface:          EFI_UNINSTALL_PROTOCOL_INTERFACE,
	HandleProtocol:                      EFI_HANDLE_PROTOCOL,
	Reserved:                            rawptr,
	RegisterProtocolNotify:              EFI_REGISTER_PROTOCOL_NOTIFY,
	LocateHandle:                        EFI_LOCATE_HANDLE,
	LocateDevicePath:                    EFI_LOCATE_DEVICE_PATH,
	InstallConfigurationTable:           EFI_INSTALL_CONFIGURATION_TABLE,
	LoadImage:                           EFI_IMAGE_LOAD,
	StartImage:                          EFI_IMAGE_START,
	Exit:                                EFI_EXIT,
	UnloadImage:                         EFI_IMAGE_UNLOAD,
	ExitBootServices:                    EFI_EXIT_BOOT_SERVICES,
	GetNextMonotonicCount:               EFI_GET_NEXT_MONOTONIC_COUNT,
	Stall:                               EFI_STALL,
	SetWatchdogTimer:                    EFI_SET_WATCHDOG_TIMER,
	ConnectController:                   EFI_CONNECT_CONTROLLER,
	DisconnectController:                EFI_DISCONNECT_CONTROLLER,
	OpenProtocol:                        EFI_OPEN_PROTOCOL,
	CloseProtocol:                       EFI_CLOSE_PROTOCOL,
	OpenProtocolInformation:             EFI_OPEN_PROTOCOL_INFORMATION,
	ProtocolsPerHandle:                  EFI_PROTOCOLS_PER_HANDLE,
	LocateHandleBuffer:                  EFI_LOCATE_HANDLE_BUFFER,
	LocateProtocol:                      EFI_LOCATE_PROTOCOL,
	InstallMultipleProtocolInterfaces:   EFI_INSTALL_MULTIPLE_PROTOCOL_INTERFACES,
	UninstallMultipleProtocolInterfaces: EFI_UNINSTALL_MULTIPLE_PROTOCOL_INTERFACES,
	CalculateCrc32:                      EFI_CALCULATE_CRC32,
	CopyMem:                             EFI_COPY_MEM,
	SetMem:                              EFI_SET_MEM,
	CreateEventEx:                       EFI_CREATE_EVENT_EX,
}

EFI_CREATE_EVENT    :: #type proc "system" (Type: UINT32, NotifyTpl: EFI_TPL, NotifyFunction: EFI_EVENT_NOTIFY, NotifyContext: rawptr, Event: ^EFI_EVENT) -> EFI_STATUS
EFI_EVENT_NOTIFY    :: #type proc "system" (Event: EFI_EVENT, Context: rawptr)
EFI_CREATE_EVENT_EX :: #type proc "system" (Type: UINT32, NotifyTpl: EFI_TPL, NotifyFunction: EFI_EVENT_NOTIFY, NotifyContext: rawptr, EventGroup: ^EFI_GUID, Event: ^EFI_EVENT) -> EFI_STATUS
EFI_CLOSE_EVENT     :: #type proc "system" (Event: EFI_EVENT) -> EFI_STATUS
EFI_SIGNAL_EVENT    :: #type proc "system" (Event: EFI_EVENT) -> EFI_STATUS
EFI_WAIT_FOR_EVENT  :: #type proc "system" (NumberOfEvents: UINTN, Event: [^]EFI_EVENT, Index: ^UINTN) -> EFI_STATUS
EFI_CHECK_EVENT     :: #type proc "system" (Event: EFI_EVENT) -> EFI_STATUS
EFI_SET_TIMER       :: #type proc "system" (Event: EFI_EVENT, Type: EFI_TIMER_DELAY, TriggerTime: UINT64) -> EFI_STATUS
EFI_RAISE_TPL       :: #type proc "system" (NewTpl: EFI_TPL) -> EFI_TPL
EFI_RESTORE_TPL     :: #type proc "system" (OldTpl: EFI_TPL)

EVT_TIMER                         :: UINT32(0x80000000)
EVT_RUNTIME                       :: UINT32(0x40000000)
EVT_NOTIFY_WAIT                   :: UINT32(0x100)
EVT_NOTIFY_SIGNAL                 :: UINT32(0x200)
EVT_SIGNAL_EXIT_BOOT_SERVICES     :: UINT32(0x201)
EVT_SIGNAL_VIRTUAL_ADDRESS_CHANGE :: UINT32(0x60000202)

EFI_EVENT_GROUP_EXIT_BOOT_SERVICES        :: EFI_GUID{0x27abf055, 0xb1b8, 0x4c26, {0x80, 0x48, 0x74, 0x8f, 0x37, 0xba, 0xa2, 0xdf}}
EFI_EVENT_GROUP_BEFORE_EXIT_BOOT_SERVICES :: EFI_GUID{0x8be0e274, 0x3970, 0x4b44, {0x80, 0xc5, 0x1a, 0xb9, 0x50, 0x2f, 0x3b, 0xfc}}
EFI_EVENT_GROUP_VIRTUAL_ADDRESS_CHANGE    :: EFI_GUID{0x13fa7698, 0xc831, 0x49c7, {0x87, 0xea, 0x8f, 0x43, 0xfc, 0xc2, 0x51, 0x96}}
EFI_EVENT_GROUP_MEMORY_MAP_CHANGE         :: EFI_GUID{0x78bee926, 0x692f, 0x48fd, {0x9e, 0xdb, 0x01, 0x42, 0x2e, 0xf0, 0xd7, 0xab}}
EFI_EVENT_GROUP_READY_TO_BOOT             :: EFI_GUID{0x7ce88fb3, 0x4bd7, 0x4679, {0x87, 0xa8, 0xa8, 0xd8, 0xde, 0xe5, 0x0d, 0x2b}}
EFI_EVENT_GROUP_AFTER_READY_TO_BOOT       :: EFI_GUID{0x3a2a00ad, 0x98b9, 0x4cdf, {0xa4, 0x78, 0x70, 0x27, 0x77, 0xf1, 0xc1, 0x0b}}
EFI_EVENT_GROUP_RESET_SYSTEM              :: EFI_GUID{0x62da6a56, 0x13fb, 0x485a, {0xa8, 0xda, 0xa3, 0xdd, 0x79, 0x12, 0xcb, 0x6b}}

EFI_TIMER_DELAY :: enum u32 {
	Cancel,
	Periodic,
	Relative,
}

TPL_APPLICATION :: EFI_TPL(4)
TPL_CALLBACK    :: EFI_TPL(8)
TPL_NOTIFY      :: EFI_TPL(16)
TPL_HIGH_LEVEL  :: EFI_TPL(31)

EFI_ALLOCATE_PAGES :: #type proc "system" (Type: EFI_ALLOCATE_TYPE, MemoryType: EFI_MEMORY_TYPE, Pages: UINTN, Memory: ^EFI_PHYSICAL_ADDRESS) -> EFI_STATUS
EFI_FREE_PAGES     :: #type proc "system" (Memory: EFI_PHYSICAL_ADDRESS, Pages: UINTN) -> EFI_STATUS
EFI_GET_MEMORY_MAP :: #type proc "system" (MemoryMapSize: ^UINTN, MemoryMap: [^]EFI_MEMORY_DESCRIPTOR, MapKey: ^UINTN, DescriptorSize: ^UINTN, DescriptorVersion: ^UINT32) -> EFI_STATUS
EFI_ALLOCATE_POOL  :: #type proc "system" (PoolType: EFI_MEMORY_TYPE, Size: UINTN, Buffer: ^rawptr) -> EFI_STATUS
EFI_FREE_POOL      :: #type proc "system" (Buffer: rawptr) -> EFI_STATUS

EFI_ALLOCATE_TYPE :: enum u32 {
	AnyPages,
	MaxAddress,
	Address,
	MaxAllocateType,
}

EFI_MEMORY_TYPE :: enum u32 {
	ReservedMemoryType,
	LoaderCode,
	LoaderData,
	BootServicesCode,
	BootServicesData,
	RuntimeServicesCode,
	RuntimeServicesData,
	ConventionalMemory,
	UnusableMemory,
	ACPIReclaimMemory,
	ACPIMemoryNVS,
	MemoryMappedIO,
	MemoryMappedIOPortSpace,
	PalCode,
	PersistentMemory,
	UnacceptedMemoryType,
	MaxMemoryType,
}

EFI_PHYSICAL_ADDRESS :: UINT64
EFI_VIRTUAL_ADDRESS  :: UINT64

EFI_MEMORY_DESCRIPTOR :: struct {
	Type:          UINT32,
	PhysicalStart: EFI_PHYSICAL_ADDRESS,
	VirtualStart:  EFI_VIRTUAL_ADDRESS,
	NumberOfPages: UINT64,
	Attribute:     UINT64,
}

EFI_MEMORY_UC            :: UINT64(0x1)
EFI_MEMORY_WC            :: UINT64(0x2)
EFI_MEMORY_WT            :: UINT64(0x4)
EFI_MEMORY_WB            :: UINT64(0x8)
EFI_MEMORY_UCE           :: UINT64(0x10)
EFI_MEMORY_WP            :: UINT64(0x1000)
EFI_MEMORY_RP            :: UINT64(0x2000)
EFI_MEMORY_XP            :: UINT64(0x4000)
EFI_MEMORY_NV            :: UINT64(0x8000)
EFI_MEMORY_MORE_RELIABLE :: UINT64(0x10000)
EFI_MEMORY_RO            :: UINT64(0x20000)
EFI_MEMORY_SP            :: UINT64(0x40000)
EFI_MEMORY_CPU_CRYPTO    :: UINT64(0x80000)
EFI_MEMORY_HOT_PLUGGABLE :: UINT64(0x100000)
EFI_MEMORY_RUNTIME       :: UINT64(0x8000000000000000)
EFI_MEMORY_ISA_VALID     :: UINT64(0x4000000000000000)
EFI_MEMORY_ISA_MASK      :: UINT64(0x0ffff00000000000)

EFI_MEMORY_DESCRIPTOR_VERSION :: UINT32(1)

EFI_INSTALL_PROTOCOL_INTERFACE             :: #type proc "system" (Handle: ^EFI_HANDLE, Protocol: ^EFI_GUID, InterfaceType: EFI_INTERFACE_TYPE, Interface: rawptr) -> EFI_STATUS
EFI_UNINSTALL_PROTOCOL_INTERFACE           :: #type proc "system" (Handle: EFI_HANDLE, Protocol: ^EFI_GUID, Interface: rawptr) -> EFI_STATUS
EFI_REINSTALL_PROTOCOL_INTERFACE           :: #type proc "system" (Handle: EFI_HANDLE, Protocol: ^EFI_GUID, OldInterface: rawptr, NewInterface: rawptr) -> EFI_STATUS
EFI_REGISTER_PROTOCOL_NOTIFY               :: #type proc "system" (Protocol: ^EFI_GUID, Event: EFI_EVENT, Registration: ^rawptr) -> EFI_STATUS
EFI_LOCATE_HANDLE                          :: #type proc "system" (SearchType: EFI_LOCATE_SEARCH_TYPE, Protocol: ^EFI_GUID, SearchKey: rawptr, BufferSize: ^UINTN, Buffer: [^]EFI_HANDLE) -> EFI_STATUS
EFI_HANDLE_PROTOCOL                        :: #type proc "system" (Handle: EFI_HANDLE, Protocol: ^EFI_GUID, Interface: ^rawptr) -> EFI_STATUS
EFI_LOCATE_DEVICE_PATH                     :: #type proc "system" (Protocol: ^EFI_GUID, DevicePath: ^^EFI_DEVICE_PATH_PROTOCOL, Device: ^EFI_HANDLE) -> EFI_STATUS
EFI_OPEN_PROTOCOL                          :: #type proc "system" (Handle: EFI_HANDLE, Protocol: ^EFI_GUID, Interface: ^rawptr, AgentHandle: EFI_HANDLE, ControllerHandle: EFI_HANDLE, Attributes: UINT32) -> EFI_STATUS
EFI_CLOSE_PROTOCOL                         :: #type proc "system" (Handle: EFI_HANDLE, Protocol: ^EFI_GUID, AgentHandle: EFI_HANDLE, ControllerHandle: EFI_HANDLE) -> EFI_STATUS
EFI_OPEN_PROTOCOL_INFORMATION              :: #type proc "system" (Handle: EFI_HANDLE, Protocol: ^EFI_GUID, EntryBuffer: ^[^]EFI_OPEN_PROTOCOL_INFORMATION_ENTRY, EntryCount: ^UINTN) -> EFI_STATUS
EFI_CONNECT_CONTROLLER                     :: #type proc "system" (ControllerHandle: EFI_HANDLE, DriverImageHandle: [^]EFI_HANDLE, RemainingDevicePath: ^EFI_DEVICE_PATH_PROTOCOL, Recursive: BOOLEAN) -> EFI_STATUS
EFI_DISCONNECT_CONTROLLER                  :: #type proc "system" (ControllerHandle: EFI_HANDLE, DriverImageHandle: EFI_HANDLE, ChildHandle: EFI_HANDLE) -> EFI_STATUS
EFI_PROTOCOLS_PER_HANDLE                   :: #type proc "system" (Handle: EFI_HANDLE, ProtocolBuffer: ^[^]^EFI_GUID, ProtocolBufferCount: ^UINTN) -> EFI_STATUS
EFI_LOCATE_HANDLE_BUFFER                   :: #type proc "system" (SearchType: EFI_LOCATE_SEARCH_TYPE, Protocol: ^EFI_GUID, SearchKey: rawptr, NoHandles: ^UINTN, Buffer: ^[^]EFI_HANDLE) -> EFI_STATUS
EFI_LOCATE_PROTOCOL                        :: #type proc "system" (Protocol: ^EFI_GUID, Registration: rawptr, Interface: ^rawptr) -> EFI_STATUS
EFI_INSTALL_MULTIPLE_PROTOCOL_INTERFACES   :: #type proc "c" (Handle: ^EFI_HANDLE, #c_vararg args: ..rawptr) -> EFI_STATUS
EFI_UNINSTALL_MULTIPLE_PROTOCOL_INTERFACES :: #type proc "c" (Handle: EFI_HANDLE, #c_vararg args: ..rawptr) -> EFI_STATUS

EFI_INTERFACE_TYPE :: enum u32 {
	NATIVE_INTERFACE,
}

EFI_LOCATE_SEARCH_TYPE :: enum u32 {
	AllHandles,
	ByRegisterNotify,
	ByProtocol,
}

EFI_OPEN_PROTOCOL_BY_HANDLE_PROTOCOL  :: UINT32(0x1)
EFI_OPEN_PROTOCOL_GET_PROTOCOL        :: UINT32(0x2)
EFI_OPEN_PROTOCOL_TEST_PROTOCOL       :: UINT32(0x4)
EFI_OPEN_PROTOCOL_BY_CHILD_CONTROLLER :: UINT32(0x8)
EFI_OPEN_PROTOCOL_BY_DRIVER           :: UINT32(0x10)
EFI_OPEN_PROTOCOL_EXCLUSIVE           :: UINT32(0x20)

EFI_OPEN_PROTOCOL_INFORMATION_ENTRY :: struct {
	AgentHandle:      EFI_HANDLE,
	ControllerHandle: EFI_HANDLE,
	Attributes:       UINT32,
	OpenCount:        UINT32,
}

EFI_IMAGE_LOAD         :: #type proc "system" (BootPolicy: BOOLEAN, ParentImageHandle: EFI_HANDLE, DevicePath: ^EFI_DEVICE_PATH_PROTOCOL, SourceBuffer: rawptr, SourceSize: UINTN, ImageHandle: ^EFI_HANDLE) -> EFI_STATUS
EFI_IMAGE_START        :: #type proc "system" (ImageHandle: EFI_HANDLE, ExitDataSize: ^UINTN, ExitData: ^[^]CHAR16) -> EFI_STATUS
EFI_IMAGE_UNLOAD       :: #type proc "system" (ImageHandle: EFI_HANDLE) -> EFI_STATUS
EFI_IMAGE_ENTRY_POINT  :: #type proc "system" (ImageHandle: EFI_HANDLE, SystemTable: ^EFI_SYSTEM_TABLE) -> EFI_STATUS
EFI_EXIT               :: #type proc "system" (ImageHandle: EFI_HANDLE, ExitStatus: EFI_STATUS, ExitDataSize: UINTN, ExitData: [^]CHAR16) -> EFI_STATUS
EFI_EXIT_BOOT_SERVICES :: #type proc "system" (ImageHandle: EFI_HANDLE, MapKey: UINTN) -> EFI_STATUS

EFI_HII_PACKAGE_LIST_PROTOCOL_GUID :: EFI_GUID{0x6a1ee763, 0xd47a, 0x43b4, {0xaa, 0xbe, 0xef, 0x1d, 0xe2, 0xab, 0x56, 0xfc}}

EFI_SET_WATCHDOG_TIMER          :: #type proc "system" (Timeout: UINTN, WatchdogCode: UINT64, DataSize: UINTN, WatchdogData: [^]CHAR16) -> EFI_STATUS
EFI_STALL                       :: #type proc "system" (Microseconds: UINTN) -> EFI_STATUS
EFI_COPY_MEM                    :: #type proc "system" (Destination: rawptr, Source: rawptr, Length: UINTN)
EFI_SET_MEM                     :: #type proc "system" (Buffer: rawptr, Size: UINTN, Value: UINT8)
EFI_GET_NEXT_MONOTONIC_COUNT    :: #type proc "system" (Count: ^UINT64) -> EFI_STATUS
EFI_INSTALL_CONFIGURATION_TABLE :: #type proc "system" (Guid: ^EFI_GUID, Table: rawptr) -> EFI_STATUS
EFI_CALCULATE_CRC32             :: #type proc "system" (Data: rawptr, DataSize: UINTN, Crc32: ^UINT32) -> EFI_STATUS
