#+build uefi
package sys_uefi

EFI_SIMPLE_FILE_SYSTEM_PROTOCOL_GUID :: EFI_GUID{0x964e5b22, 0x6459, 0x11d2, {0x8e, 0x39, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b}}
EFI_FILE_INFO_ID                     :: EFI_GUID{0x09576e92, 0x6d3f, 0x11d2, {0x8e, 0x39, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b}}
EFI_FILE_SYSTEM_INFO_ID              :: EFI_GUID{0x09576e93, 0x6d3f, 0x11d2, {0x8e, 0x39, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b}}
EFI_FILE_SYSTEM_VOLUME_LABEL_ID      :: EFI_GUID{0xdb47d7d3, 0xfe81, 0x11d3, {0x9a, 0x35, 0x00, 0x90, 0x27, 0x3f, 0xc1, 0x4d}}

EFI_SIMPLE_FILE_SYSTEM_PROTOCOL_REVISION :: UINT64(0x00010000)
EFI_FILE_PROTOCOL_REVISION               :: UINT64(0x00010000)
EFI_FILE_PROTOCOL_REVISION2              :: UINT64(0x00020000)
EFI_FILE_PROTOCOL_LATEST_REVISION        :: EFI_FILE_PROTOCOL_REVISION2

EFI_FILE_MODE_READ   :: UINT64(0x0000000000000001)
EFI_FILE_MODE_WRITE  :: UINT64(0x0000000000000002)
EFI_FILE_MODE_CREATE :: UINT64(0x8000000000000000)

EFI_FILE_READ_ONLY  :: UINT64(0x0000000000000001)
EFI_FILE_HIDDEN     :: UINT64(0x0000000000000002)
EFI_FILE_SYSTEM     :: UINT64(0x0000000000000004)
EFI_FILE_RESERVED   :: UINT64(0x0000000000000008)
EFI_FILE_DIRECTORY  :: UINT64(0x0000000000000010)
EFI_FILE_ARCHIVE    :: UINT64(0x0000000000000020)
EFI_FILE_VALID_ATTR :: UINT64(0x0000000000000037)

EFI_SIMPLE_FILE_SYSTEM_PROTOCOL_OPEN_VOLUME :: #type proc "system" (This: ^EFI_SIMPLE_FILE_SYSTEM_PROTOCOL, Root: ^^EFI_FILE_PROTOCOL) -> EFI_STATUS

EFI_SIMPLE_FILE_SYSTEM_PROTOCOL :: struct {
	Revision:   UINT64,
	OpenVolume: EFI_SIMPLE_FILE_SYSTEM_PROTOCOL_OPEN_VOLUME,
}

EFI_FILE_IO_TOKEN :: struct {
	Event:      EFI_EVENT,
	Status:     EFI_STATUS,
	BufferSize: UINTN,
	Buffer:     rawptr,
}

EFI_FILE_OPEN         :: #type proc "system" (This: ^EFI_FILE_PROTOCOL, NewHandle: ^^EFI_FILE_PROTOCOL, FileName: cstring16, OpenMode: UINT64, Attributes: UINT64) -> EFI_STATUS
EFI_FILE_CLOSE        :: #type proc "system" (This: ^EFI_FILE_PROTOCOL) -> EFI_STATUS
EFI_FILE_DELETE       :: #type proc "system" (This: ^EFI_FILE_PROTOCOL) -> EFI_STATUS
EFI_FILE_READ         :: #type proc "system" (This: ^EFI_FILE_PROTOCOL, BufferSize: ^UINTN, Buffer: rawptr) -> EFI_STATUS
EFI_FILE_WRITE        :: #type proc "system" (This: ^EFI_FILE_PROTOCOL, BufferSize: ^UINTN, Buffer: rawptr) -> EFI_STATUS
EFI_FILE_GET_POSITION :: #type proc "system" (This: ^EFI_FILE_PROTOCOL, Position: ^UINT64) -> EFI_STATUS
EFI_FILE_SET_POSITION :: #type proc "system" (This: ^EFI_FILE_PROTOCOL, Position: UINT64) -> EFI_STATUS
EFI_FILE_GET_INFO     :: #type proc "system" (This: ^EFI_FILE_PROTOCOL, InformationType: ^EFI_GUID, BufferSize: ^UINTN, Buffer: rawptr) -> EFI_STATUS
EFI_FILE_SET_INFO     :: #type proc "system" (This: ^EFI_FILE_PROTOCOL, InformationType: ^EFI_GUID, BufferSize: UINTN, Buffer: rawptr) -> EFI_STATUS
EFI_FILE_FLUSH        :: #type proc "system" (This: ^EFI_FILE_PROTOCOL) -> EFI_STATUS
EFI_FILE_OPEN_EX      :: #type proc "system" (This: ^EFI_FILE_PROTOCOL, NewHandle: ^^EFI_FILE_PROTOCOL, FileName: cstring16, OpenMode: UINT64, Attributes: UINT64, Token: ^EFI_FILE_IO_TOKEN) -> EFI_STATUS
EFI_FILE_READ_EX      :: #type proc "system" (This: ^EFI_FILE_PROTOCOL, Token: ^EFI_FILE_IO_TOKEN) -> EFI_STATUS
EFI_FILE_WRITE_EX     :: #type proc "system" (This: ^EFI_FILE_PROTOCOL, Token: ^EFI_FILE_IO_TOKEN) -> EFI_STATUS
EFI_FILE_FLUSH_EX     :: #type proc "system" (This: ^EFI_FILE_PROTOCOL, Token: ^EFI_FILE_IO_TOKEN) -> EFI_STATUS

EFI_FILE_PROTOCOL :: struct {
	Revision:    UINT64,
	Open:        EFI_FILE_OPEN,
	Close:       EFI_FILE_CLOSE,
	Delete:      EFI_FILE_DELETE,
	Read:        EFI_FILE_READ,
	Write:       EFI_FILE_WRITE,
	GetPosition: EFI_FILE_GET_POSITION,
	SetPosition: EFI_FILE_SET_POSITION,
	GetInfo:     EFI_FILE_GET_INFO,
	SetInfo:     EFI_FILE_SET_INFO,
	Flush:       EFI_FILE_FLUSH,
	OpenEx:      EFI_FILE_OPEN_EX,
	ReadEx:      EFI_FILE_READ_EX,
	WriteEx:     EFI_FILE_WRITE_EX,
	FlushEx:     EFI_FILE_FLUSH_EX,
}

EFI_FILE_INFO :: struct {
	Size:             UINT64,
	FileSize:         UINT64,
	PhysicalSize:     UINT64,
	CreateTime:       EFI_TIME,
	LastAccessTime:   EFI_TIME,
	ModificationTime: EFI_TIME,
	Attribute:        UINT64,
	FileName:         [0]CHAR16,
}

EFI_FILE_SYSTEM_INFO :: struct {
	Size:        UINT64,
	ReadOnly:    BOOLEAN,
	VolumeSize:  UINT64,
	FreeSpace:   UINT64,
	BlockSize:   UINT32,
	VolumeLabel: [0]CHAR16,
}

EFI_FILE_SYSTEM_VOLUME_LABEL :: struct {
	VolumeLabel: [0]CHAR16,
}
