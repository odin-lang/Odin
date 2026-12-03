#+build uefi
package sys_uefi

EFI_GRAPHICS_OUTPUT_PROTOCOL_GUID :: EFI_GUID{0x9042a9de, 0x23dc, 0x4a38, {0x96, 0xfb, 0x7a, 0xde, 0xd0, 0x80, 0x51, 0x6a}}

EFI_GRAPHICS_OUTPUT_PROTOCOL :: struct {
	QueryMode: EFI_GRAPHICS_OUTPUT_PROTOCOL_QUERY_MODE,
	SetMode:   EFI_GRAPHICS_OUTPUT_PROTOCOL_SET_MODE,
	Blt:       EFI_GRAPHICS_OUTPUT_PROTOCOL_BLT,
	Mode:      ^EFI_GRAPHICS_OUTPUT_PROTOCOL_MODE,
}

EFI_PIXEL_BITMASK :: struct {
	RedMask:      UINT32,
	GreenMask:    UINT32,
	BlueMask:     UINT32,
	ReservedMask: UINT32,
}

EFI_GRAPHICS_PIXEL_FORMAT :: enum u32 {
	RedGreenBlueReserved8BitPerColor,
	BlueGreenRedReserved8BitPerColor,
	BitMask,
	BltOnly,
	FormatMax,
}

EFI_GRAPHICS_OUTPUT_MODE_INFORMATION :: struct {
	Version:              UINT32,
	HorizontalResolution: UINT32,
	VerticalResolution:   UINT32,
	PixelFormat:          EFI_GRAPHICS_PIXEL_FORMAT,
	PixelInformation:     EFI_PIXEL_BITMASK,
	PixelsPerScanLine:    UINT32,
}

EFI_GRAPHICS_OUTPUT_PROTOCOL_MODE :: struct {
	MaxMode:         UINT32,
	Mode:            UINT32,
	Info:            ^EFI_GRAPHICS_OUTPUT_MODE_INFORMATION,
	SizeOfInfo:      UINTN,
	FrameBufferBase: EFI_PHYSICAL_ADDRESS,
	FrameBufferSize: UINTN,
}

EFI_GRAPHICS_OUTPUT_PROTOCOL_QUERY_MODE :: #type proc "system" (This: ^EFI_GRAPHICS_OUTPUT_PROTOCOL, ModeNumber: UINT32, SizeOfInfo: ^UINTN, Info: ^^EFI_GRAPHICS_OUTPUT_MODE_INFORMATION) -> EFI_STATUS
EFI_GRAPHICS_OUTPUT_PROTOCOL_SET_MODE   :: #type proc "system" (This: ^EFI_GRAPHICS_OUTPUT_PROTOCOL, ModeNumber: UINT32) -> EFI_STATUS

EFI_GRAPHICS_OUTPUT_BLT_PIXEL :: struct {
	Blue:     UINT8,
	Green:    UINT8,
	Red:      UINT8,
	Reserved: UINT8,
}

EFI_GRAPHICS_OUTPUT_BLT_OPERATION :: enum u32 {
	VideoFill,
	VideoToBltBuffer,
	BufferToVideo,
	VideoToVideo,
	EfiGraphicsOutputBltOperationMax,
}

EFI_GRAPHICS_OUTPUT_PROTOCOL_BLT :: #type proc "system" (This: ^EFI_GRAPHICS_OUTPUT_PROTOCOL, BltBuffer: [^]EFI_GRAPHICS_OUTPUT_BLT_PIXEL, BltOperation: EFI_GRAPHICS_OUTPUT_BLT_OPERATION, SourceX: UINTN, SourceY: UINTN, DestinationX: UINTN, DestinationY: UINTN, Width: UINTN, Height: UINTN, Delta: UINTN) -> EFI_STATUS

EFI_EDID_DISCOVERED_PROTOCOL_GUID :: EFI_GUID{0x1c0c34f6, 0xd380, 0x41fa, {0xa0, 0x49, 0x8a, 0xd0, 0x6c, 0x1a, 0x66, 0xaa}}

EFI_EDID_DISCOVERED_PROTOCOL :: struct {
	SizeOfEdid: UINT32,
	Edid:       [^]UINT8,
}

EFI_EDID_ACTIVE_PROTOCOL_GUID :: EFI_GUID{0xbd8c1056, 0x9f36, 0x44ec, {0x92, 0xa8, 0xa6, 0x33, 0x7f, 0x81, 0x79, 0x86}}

EFI_EDID_ACTIVE_PROTOCOL :: struct {
	SizeOfEdid: UINT32,
	Edid:       [^]UINT8,
}

EFI_EDID_OVERRIDE_PROTOCOL_GUID :: EFI_GUID{0x48ecb431, 0xfb72, 0x45c0, {0xa9, 0x22, 0xf4, 0x58, 0xfe, 0x04, 0x0b, 0xd5}}

EFI_EDID_OVERRIDE_PROTOCOL :: struct {
	GetEdid: EFI_EDID_OVERRIDE_PROTOCOL_GET_EDID,
}

EFI_EDID_OVERRIDE_PROTOCOL_GET_EDID :: #type proc "system" (This: ^EFI_EDID_OVERRIDE_PROTOCOL, ChildHandle: ^EFI_HANDLE, Attributes: ^UINT32, EdidSize: ^UINTN, Edid: ^[^]UINT8) -> EFI_STATUS

EFI_EDID_OVERRIDE_DONT_OVERRIDE   :: UINT32(0x01)
EFI_EDID_OVERRIDE_ENABLE_HOT_PLUG :: UINT32(0x02)
