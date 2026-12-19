#+build uefi
package sys_uefi

EFI_SERIAL_IO_PROTOCOL_GUID :: EFI_GUID{0xbb25cf6f, 0xf1d4, 0x11d2, {0x9a, 0x0c, 0x00, 0x90, 0x27, 0x3f, 0xc1, 0xfd}}

EFI_SERIAL_IO_PROTOCOL_REVISION    :: UINT32(0x00010000)
EFI_SERIAL_IO_PROTOCOL_REVISION1p1 :: UINT32(0x00010001)

EFI_SERIAL_IO_PROTOCOL :: struct {
	Revision:       UINT32,
	Reset:          EFI_SERIAL_RESET,
	SetAttributes:  EFI_SERIAL_SET_ATTRIBUTES,
	SetControl:     EFI_SERIAL_SET_CONTROL_BITS,
	GetControl:     EFI_SERIAL_GET_CONTROL_BITS,
	Write:          EFI_SERIAL_WRITE,
	Read:           EFI_SERIAL_READ,
	Mode:           ^SERIAL_IO_MODE,
	DeviceTypeGuid: ^EFI_GUID,
}

SERIAL_IO_MODE :: struct {
	ControlMask:      UINT32,
	Timeout:          UINT32,
	BaudRate:         UINT64,
	ReceiveFifoDepth: UINT32,
	DataBits:         UINT32,
	Parity:           UINT32,
	StopBits:         UINT32,
}

EFI_PARITY_TYPE :: enum u32 {
	DefaultParity,
	NoParity,
	EvenParity,
	OddParity,
	MarkParity,
	SpaceParity,
}

EFI_STOP_BITS_TYPE :: enum u32 {
	DefaultStopBits,
	OneStopBit,
	OneFiveStopBits,
	TwoStopBits,
}

EFI_SERIAL_TERMINAL_DEVICE_TYPE_GUID :: EFI_GUID{0x6ad9a60f, 0x5815, 0x4c7c, {0x8a, 0x10, 0x50, 0x53, 0xd2, 0xbf, 0x7a, 0x1b}}

EFI_SERIAL_RESET            :: #type proc "system" (This: ^EFI_SERIAL_IO_PROTOCOL) -> EFI_STATUS
EFI_SERIAL_SET_ATTRIBUTES   :: #type proc "system" (This: ^EFI_SERIAL_IO_PROTOCOL, BaudRate: UINT64, ReceiveFifoDepth: UINT32, Timeout: UINT32, Parity: EFI_PARITY_TYPE, DataBits: UINT8, StopBits: EFI_STOP_BITS_TYPE) -> EFI_STATUS
EFI_SERIAL_SET_CONTROL_BITS :: #type proc "system" (This: ^EFI_SERIAL_IO_PROTOCOL, Control: UINT32) -> EFI_STATUS
EFI_SERIAL_GET_CONTROL_BITS :: #type proc "system" (This: ^EFI_SERIAL_IO_PROTOCOL, Control: ^UINT32) -> EFI_STATUS
EFI_SERIAL_WRITE            :: #type proc "system" (This: ^EFI_SERIAL_IO_PROTOCOL, BufferSize: ^UINTN, Buffer: rawptr) -> EFI_STATUS
EFI_SERIAL_READ             :: #type proc "system" (This: ^EFI_SERIAL_IO_PROTOCOL, BufferSize: ^UINTN, Buffer: rawptr) -> EFI_STATUS

EFI_SERIAL_CLEAR_TO_SEND                :: UINT32(0x0010)
EFI_SERIAL_DATA_SET_READY               :: UINT32(0x0020)
EFI_SERIAL_RING_INDICATE                :: UINT32(0x0040)
EFI_SERIAL_CARRIER_DETECT               :: UINT32(0x0080)
EFI_SERIAL_REQUEST_TO_SEND              :: UINT32(0x0002)
EFI_SERIAL_DATA_TERMINAL_READY          :: UINT32(0x0001)
EFI_SERIAL_INPUT_BUFFER_EMPTY           :: UINT32(0x0100)
EFI_SERIAL_OUTPUT_BUFFER_EMPTY          :: UINT32(0x0200)
EFI_SERIAL_HARDWARE_LOOPBACK_ENABLE     :: UINT32(0x1000)
EFI_SERIAL_SOFTWARE_LOOPBACK_ENABLE     :: UINT32(0x2000)
EFI_SERIAL_HARDWARE_FLOW_CONTROL_ENABLE :: UINT32(0x4000)
