#+build uefi
package sys_uefi

EFI_LOADED_IMAGE_PROTOCOL_GUID             :: EFI_GUID{0x5b1b31a1, 0x9562, 0x11d2, {0x8e, 0x3f, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b}}
EFI_LOADED_IMAGE_DEVICE_PATH_PROTOCOL_GUID :: EFI_GUID{0xbc62157e, 0x3e33, 0x4fec, {0x99, 0x20, 0x2d, 0x3b, 0x36, 0xd7, 0x50, 0xdf}}

EFI_LOADED_IMAGE_PROTOCOL_REVISION :: UINT32(0x1000)

EFI_LOADED_IMAGE_PROTOCOL :: struct {
	Revision:        UINT32,
	ParentHandle:    EFI_HANDLE,
	SystemTable:     ^EFI_SYSTEM_TABLE,
	DeviceHandle:    EFI_HANDLE,
	FilePath:        ^EFI_DEVICE_PATH_PROTOCOL,
	Reserved:        rawptr,
	LoadOptionsSize: UINT32,
	LoadOptions:     rawptr,
	ImageBase:       rawptr,
	ImageSize:       UINT64,
	ImageCodeType:   EFI_MEMORY_TYPE,
	ImageDataType:   EFI_MEMORY_TYPE,
	Unload:          EFI_IMAGE_UNLOAD,
}
