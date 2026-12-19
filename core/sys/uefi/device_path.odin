#+build uefi
package sys_uefi

EFI_DEVICE_PATH_PROTOCOL_GUID           :: EFI_GUID{0x09576e91, 0x6d3f, 0x11d2, {0x8e, 0x39, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b}}
EFI_DEVICE_PATH_UTILITIES_PROTOCOL_GUID :: EFI_GUID{0x379be4e,0xd706, 0x437d, {0xb0, 0x37, 0xed, 0xb8, 0x2f, 0xb7, 0x72, 0xa4}}
EFI_DEVICE_PATH_TO_TEXT_PROTOCOL_GUID   :: EFI_GUID{0x8b843e20, 0x8132, 0x4852, {0x90, 0xcc, 0x55, 0x1a, 0x4e, 0x4a, 0x7f, 0x1c}}
EFI_DEVICE_PATH_FROM_TEXT_PROTOCOL_GUID :: EFI_GUID{0x5c99a21,0xc70f, 0x4ad2, {0x8a, 0x5f, 0x35, 0xdf, 0x33, 0x43, 0xf5, 0x1e}}

EFI_DEVICE_PATH_PROTOCOL :: struct {
	Type:    UINT8,
	SubType: UINT8,
	Length:  [2]UINT8,
}

HARDWARE_DEVICE_PATH_TYPE                :: UINT8(0x01)
ACPI_DEVICE_PATH_TYPE                    :: UINT8(0x02)
MESSAGING_DEVICE_PATH_TYPE               :: UINT8(0x03)
MEDIA_DEVICE_PATH_TYPE                   :: UINT8(0x04)
BIOS_BOOT_SPECIFICATION_DEVICE_PATH_TYPE :: UINT8(0x05)
END_OF_HARDWARE_DEVICE_PATH_TYPE         :: UINT8(0x7f)

END_THIS_INSTANCE_DEVICE_PATH_SUBTYPE :: UINT8(0x01)
END_ENTIRE_DEVICE_PATH_SUBTYPE        :: UINT8(0xff)

PCI_DEVICE_PATH_SUBTYPE             :: UINT8(0x01)
PCCARD_DEVICE_PATH_SUBTYPE          :: UINT8(0x02)
MEMORY_MAPPED_DEVICE_PATH_SUBTYPE   :: UINT8(0x03)
HARDWARE_VENDOR_DEVICE_PATH_SUBTYPE :: UINT8(0x04)
CONTROLLER_DEVICE_PATH_SUBTYPE      :: UINT8(0x05)
BMC_DEVICE_PATH_SUBTYPE             :: UINT8(0x06)

ACPI_DEVICE_PATH_SUBTYPE          :: UINT8(0x01)
EXPANDED_ACPI_DEVICE_PATH_SUBTYPE :: UINT8(0x02)
ACPI_ADR_DEVICE_PATH_SUBTYPE      :: UINT8(0x03)
NVDIMM_DEVICE_PATH_SUBTYPE        :: UINT8(0x04)

ATAPI_DEVICE_PATH_SUBTYPE                 :: UINT8(0x01)
SCSI_DEVICE_PATH_SUBTYPE                  :: UINT8(0x02)
FIBRE_CHANNEL_DEVICE_PATH_SUBTYPE         :: UINT8(0x03)
IEEE1394_DEVICE_PATH_SUBTYPE              :: UINT8(0x04)
USB_DEVICE_PATH_SUBTYPE                   :: UINT8(0x05)
I2O_DEVICE_PATH_SUBTYPE                   :: UINT8(0x06)
INFINIBAND_DEVICE_PATH_SUBTYPE            :: UINT8(0x09)
MESSAGING_VENDOR_DEVICE_PATH_SUBTYPE      :: UINT8(0x0a)
MAC_ADDRESS_DEVICE_PATH_SUBTYPE           :: UINT8(0x0b)
IPv4_DEVICE_PATH_SUBTYPE                  :: UINT8(0x0c)
IPv6_DEVICE_PATH_SUBTYPE                  :: UINT8(0x0d)
UART_DEVICE_PATH_SUBTYPE                  :: UINT8(0x0e)
USB_CLASS_DEVICE_PATH_SUBTYPE             :: UINT8(0x0f)
USB_WWID_DEVICE_PATH_SUBTYPE              :: UINT8(0x10)
DEVICE_LOGICAL_UNIT_DEVICE_PATH_SUBTYPE   :: UINT8(0x11)
SATA_DEVICE_PATH_SUBTYPE                  :: UINT8(0x12)
ISCSI_DEVICE_PATH_SUBTYPE                 :: UINT8(0x13)
VLAN_DEVICE_PATH_SUBTYPE                  :: UINT8(0x14)
FIBRE_CHANNEL_EX_DEVICE_PATH_SUBTYPE      :: UINT8(0x15)
SAS_EX_DEVICE_PATH_SUBTYPE                :: UINT8(0x16)
NVM_EXPRESS_NAMESPACE_DEVICE_PATH_SUBTYPE :: UINT8(0x17)
URI_DEVICE_PATH_SUBTYPE                   :: UINT8(0x18)
UFS_DEVICE_PATH_SUBTYPE                   :: UINT8(0x19)
SD_DEVICE_PATH_SUBTYPE                    :: UINT8(0x1a)
BLUETOOTH_DEVICE_PATH_SUBTYPE             :: UINT8(0x1b)
WIFI_DEVICE_PATH_SUBTYPE                  :: UINT8(0x1c)
EMMC_DEVICE_PATH_SUBTYPE                  :: UINT8(0x1d)
BLUETOOTH_LE_DEVICE_PATH_SUBTYPE          :: UINT8(0x1e)
DNS_DEVICE_PATH_SUBTYPE                   :: UINT8(0x1f)
NVDIMM_NAMESPACE_DEVICE_PATH_SUBTYPE      :: UINT8(0x20)
REST_SERVICE_DEVICE_PATH_SUBTYPE          :: UINT8(0x21)
NVME_OF_NAMESPACE_DEVICE_PATH_SUBTYPE     :: UINT8(0x22)

HARD_DRIVE_DEVICE_PATH_SUBTYPE            :: UINT8(0x01)
CDROM_DEVICE_PATH_SUBTYPE                 :: UINT8(0x02)
MEDIA_VENDOR_DEVICE_PATH_SUBTYPE          :: UINT8(0x03)
FILE_PATH_DEVICE_PATH_SUBTYPE             :: UINT8(0x04)
MEDIA_PROTOCOL_DEVICE_PATH_SUBTYPE        :: UINT8(0x05)
PIWG_FIRMWARE_FILE_DEVICE_PATH_SUBTYPE    :: UINT8(0x06)
PIWG_FIRMWARE_VOLUME_DEVICE_PATH_SUBTYPE  :: UINT8(0x07)
RELATIVE_OFFSET_RANGE_DEVICE_PATH_SUBTYPE :: UINT8(0x08)
RAM_DISK_DEVICE_PATH_SUBTYPE              :: UINT8(0x09)

BIOS_BOOT_SPECIFICATION_DEVICE_PATH_SUBTYPE :: UINT8(0x01)

EFI_PC_ANSI_GUID                        :: EFI_GUID{0xe0c14753, 0xf9be, 0x11d2, {0x9a, 0x0c, 0x00, 0x90, 0x27, 0x3f, 0xc1, 0x4d}}
EFI_VT_100_GUID                         :: EFI_GUID{0xdfa66065, 0xb419, 0x11d3, {0x9a, 0x2d, 0x00, 0x90, 0x27, 0x3f, 0xc1, 0x4d}}
EFI_VT_100_PLUS_GUID                    :: EFI_GUID{0x7baec70b, 0x57e0, 0x4c76, {0x8e, 0x87, 0x2f, 0x9e, 0x28, 0x08, 0x83, 0x43}}
EFI_VT_UTF8_GUID                        :: EFI_GUID{0xad15a0d6, 0x8bec, 0x4acf, {0xa0, 0x73, 0xd0, 0x1d, 0xe7, 0x7e, 0x2d, 0x88}}
DEVICE_PATH_MESSAGING_UART_FLOW_CONTROL :: EFI_GUID{0x37499a9d, 0x542f, 0x4c89, {0xa0, 0x26, 0x35, 0xda, 0x14, 0x20, 0x94, 0xe4}}

EFI_VIRTUAL_DISK_GUID            :: EFI_GUID{0x77ab535a, 0x45fc, 0x624b, {0x55, 0x60, 0xf7, 0xb2, 0x81, 0xd1, 0xf9, 0x6e}}
EFI_VIRTUAL_CD_GUID              :: EFI_GUID{0x3d5abd30, 0x4175, 0x87ce, {0x6d, 0x64, 0xd2, 0xad, 0xe5, 0x23, 0xc4, 0xbb}}
EFI_PERSISTENT_VIRTUAL_DISK_GUID :: EFI_GUID{0x5cea02c9, 0x4d07, 0x69d3, {0x26, 0x9f, 0x44, 0x96, 0xfb, 0xe0, 0x96, 0xf9}}
EFI_PERSISTENT_VIRTUAL_CD_GUID   :: EFI_GUID{0x08018188, 0x42cd, 0xbb48, {0x10, 0x0f, 0x53, 0x87, 0xd5, 0x3d, 0xed, 0x3d}}

EFI_PNP_ID :: #force_inline proc "contextless" (ID: UINT32) -> UINT32 {
	return ID << 16 | 0x41d0
}
EISA_PNP_ID :: EFI_PNP_ID

PCI_DEVICE_PATH :: struct #packed {
	Header:   EFI_DEVICE_PATH_PROTOCOL,
	Function: UINT8,
	Device:   UINT8,
}

PCCARD_DEVICE_PATH :: struct #packed {
	Header:         EFI_DEVICE_PATH_PROTOCOL,
	FunctionNumber: UINT8,
}

MEMORY_MAPPED_DEVICE_PATH :: struct #packed {
	Header:       EFI_DEVICE_PATH_PROTOCOL,
	MemoryType:   EFI_MEMORY_TYPE,
	StartAddress: UINT64,
	EndAddress:   UINT64,
}

VENDOR_DEVICE_PATH :: struct #packed {
	Header:            EFI_DEVICE_PATH_PROTOCOL,
	VendorGUID:        EFI_GUID,
	VendorDefinedData: [0]UINT8,
}

CONTROLLER_DEVICE_PATH :: struct #packed {
	Header:           EFI_DEVICE_PATH_PROTOCOL,
	ControllerNumber: UINT32,
}

BMC_DEVICE_PATH :: struct #packed {
	Header:        EFI_DEVICE_PATH_PROTOCOL,
	InterfaceType: UINT8,
	BaseAddress:   UINT64,
}

ACPI_DEVICE_PATH :: struct #packed {
	Header: EFI_DEVICE_PATH_PROTOCOL,
	_HID:   UINT32,
	_UID:   UINT32,
}

EXPANDED_ACPI_DEVICE_PATH :: struct #packed {
	Header:  EFI_DEVICE_PATH_PROTOCOL,
	_HID:    UINT32,
	_UID:    UINT32,
	_CID:    UINT32,
	_HIDSTR: [0]CHAR8,
}

ACPI_ADR_DEVICE_PATH :: struct #packed {
	Header:         EFI_DEVICE_PATH_PROTOCOL,
	_ADR:           UINT32,
	Additional_ADR: [0]UINT32,
}

NVDIMM_DEVICE_PATH :: struct #packed {
	Header:           EFI_DEVICE_PATH_PROTOCOL,
	NFITDeviceHandle: UINT32,
}

ATAPI_DEVICE_PATH :: struct #packed {
	Header:            EFI_DEVICE_PATH_PROTOCOL,
	PrimarySecondary:  UINT8,
	SlaveMaster:       UINT8,
	LogicalUnitNumber: UINT16,
}

SCSI_DEVICE_PATH :: struct #packed {
	Header:            EFI_DEVICE_PATH_PROTOCOL,
	TargetID:          UINT16,
	LogicalUnitNumber: UINT16,
}

FIBRE_CHANNEL_DEVICE_PATH :: struct #packed {
	Header:            EFI_DEVICE_PATH_PROTOCOL,
	Reserved:          UINT32,
	WorldWideName:     UINT64,
	LogicalUnitNumber: UINT64,
}

FIBRE_CHANNEL_EX_DEVICE_PATH :: struct #packed {
	Header:            EFI_DEVICE_PATH_PROTOCOL,
	Reserved:          UINT32,
	WorldWideName:     [8]UINT8,
	LogicalUnitNumber: [8]UINT8,
}

IEEE1394_DEVICE_PATH :: struct #packed {
	Header:   EFI_DEVICE_PATH_PROTOCOL,
	Reserved: UINT32,
	GUID:     UINT64,
}

USB_DEVICE_PATH :: struct #packed {
	Header:              EFI_DEVICE_PATH_PROTOCOL,
	USBParentPortNumber: UINT8,
	Interface:           UINT8,
}

SATA_DEVICE_PATH :: struct #packed {
	Header:                   EFI_DEVICE_PATH_PROTOCOL,
	HBAPortNumber:            UINT16,
	PortMultiplierPortNumber: UINT16,
	LogicalUnitNumber:        UINT16,
}

USB_WWID_DEVICE_PATH :: struct #packed {
	Header:          EFI_DEVICE_PATH_PROTOCOL,
	InterfaceNumber: UINT16,
	DeviceVendorId:  UINT16,
	DeviceProductId: UINT16,
	SerialNumber:    [0]CHAR16,
}

DEVICE_LOGICAL_UNIT_DEVICE_PATH :: struct #packed {
	Header: EFI_DEVICE_PATH_PROTOCOL,
	LUN:    UINT8,
}

USB_CLASS_DEVICE_PATH :: struct #packed {
	Header:         EFI_DEVICE_PATH_PROTOCOL,
	VendorID:       UINT16,
	ProductID:      UINT16,
	DeviceClass:    UINT8,
	DeviceSubclass: UINT8,
	DeviceProtocol: UINT8,
}

I2O_DEVICE_PATH :: struct #packed {
	Header: EFI_DEVICE_PATH_PROTOCOL,
	TID:    UINT32,
}

MAC_ADDRESS_DEVICE_PATH :: struct #packed {
	Header:     EFI_DEVICE_PATH_PROTOCOL,
	MACAddress: EFI_MAC_ADDRESS,
	IfType:     UINT8,
}

IPv4_DEVICE_PATH :: struct #packed {
	Header:           EFI_DEVICE_PATH_PROTOCOL,
	LocalIPAddress:   EFI_IPv4_ADDRESS,
	RemoteIPAddress:  EFI_IPv4_ADDRESS,
	LocalPort:        UINT16,
	RemotePort:       UINT16,
	Protocol:         UINT16,
	StaticIPAddress:  UINT8,
	GatewayIPAddress: EFI_IPv4_ADDRESS,
	SubnetMask:       EFI_IPv4_ADDRESS,
}

IPv6_DEVICE_PATH :: struct #packed {
	Header:           EFI_DEVICE_PATH_PROTOCOL,
	LocalIPAddress:   EFI_IPv6_ADDRESS,
	RemoteIPAddress:  EFI_IPv6_ADDRESS,
	LocalPort:        UINT16,
	RemotePort:       UINT16,
	Protocol:         UINT16,
	IPAddressOrigin:  UINT8,
	PrefixLength:     UINT8,
	GatewayIPAddress: EFI_IPv6_ADDRESS,
}

VLAN_DEVICE_PATH :: struct #packed {
	Header: EFI_DEVICE_PATH_PROTOCOL,
	Vlanid: UINT16,
}

INFINIBAND_DEVICE_PATH :: struct #packed {
	Header:           EFI_DEVICE_PATH_PROTOCOL,
	ResourceFlags:    UINT32,
	PORTGID:          [16]UINT8,
	IOCGUIDServiceID: UINT64,
	TargetPortID:     UINT64,
	DeviceID:         UINT64,
}

UART_DEVICE_PATH :: struct #packed {
	Header:   EFI_DEVICE_PATH_PROTOCOL,
	Reserved: UINT32,
	BaudRate: UINT64,
	DataBits: UINT8,
	Parity:   UINT8,
	StopBits: UINT8,
}

UART_FLOW_CONTROL_DEVICE_PATH :: struct #packed {
	Header:           EFI_DEVICE_PATH_PROTOCOL,
	VendorGUID:       EFI_GUID,
	Flow_Control_Map: UINT32,
}

ISCSI_DEVICE_PATH :: struct #packed {
	Header:               EFI_DEVICE_PATH_PROTOCOL,
	Protocol:             UINT16,
	Options:              UINT16,
	LogicalUnitNumber:    [8]UINT8,
	TargetPortalGroupTag: UINT16,
	iSCSITargetName:      [0]CHAR8,
}

NVM_EXPRESS_NAMESPACE_DEVICE_PATH :: struct #packed {
	Header:                       EFI_DEVICE_PATH_PROTOCOL,
	NamespaceIdentifier:          UINT32,
	IEEEExtendedUniqueIdentifier: UINT64,
}

URI_DEVICE_PATH :: struct #packed {
	Header: EFI_DEVICE_PATH_PROTOCOL,
	URI:    [0]CHAR8,
}

UFS_DEVICE_PATH :: struct #packed {
	Header:   EFI_DEVICE_PATH_PROTOCOL,
	TargetID: UINT8,
	LUN:      UINT8,
}

SD_DEVICE_PATH :: struct #packed {
	Header:     EFI_DEVICE_PATH_PROTOCOL,
	SlotNumber: UINT8,
}

BLUETOOTH_DEVICE_PATH :: struct #packed {
	Header:                 EFI_DEVICE_PATH_PROTOCOL,
	BluetoothDeviceAddress: [6]UINT8,
}

WIFI_DEVICE_PATH :: struct #packed {
	Header: EFI_DEVICE_PATH_PROTOCOL,
	SSID:   [32]UINT8,
}

EMMC_DEVICE_PATH :: struct #packed {
	Header:     EFI_DEVICE_PATH_PROTOCOL,
	SlotNumber: UINT8,
}

BLUETOOTH_LE_DEVICE_PATH :: struct #packed {
	Header:                 EFI_DEVICE_PATH_PROTOCOL,
	BluetoothDeviceAddress: [6]UINT8,
	AddressType:            UINT8,
}

DNS_DEVICE_PATH :: struct #packed {
	Header:           EFI_DEVICE_PATH_PROTOCOL,
	IsIPv6:           UINT8,
	DNSServerAddress: [0]EFI_IP_ADDRESS,
}

NVDIMM_NAMESPACE_DEVICE_PATH :: struct #packed {
	Header: EFI_DEVICE_PATH_PROTOCOL,
	Uuid:   EFI_GUID,
}

REST_SERVICE_DEVICE_PATH :: struct #packed {
	Header:      EFI_DEVICE_PATH_PROTOCOL,
	RESTService: UINT8,
	AccessMode:  UINT8,
}

VENDOR_SPECIFIC_REST_SERVICE_DEVICE_PATH :: struct #packed {
	Header:                         EFI_DEVICE_PATH_PROTOCOL,
	RESTService:                    UINT8,
	AccessMode:                     UINT8,
	VendorSpecificRESTServiceGUID:  EFI_GUID,
	VendorDefinedData:              [0]UINT8,
}

NVME_OF_NAMESPACE_DEVICE_PATH :: struct #packed {
	Header:       EFI_DEVICE_PATH_PROTOCOL,
	NIDT:         UINT8,
	NID:          [16]UINT8,
	SubsystemNQN: [0]CHAR8,
}

HARD_DRIVE_DEVICE_PATH :: struct #packed {
	Header:             EFI_DEVICE_PATH_PROTOCOL,
	PartitionNumber:    UINT32,
	PartitionStart:     UINT64,
	PartitionSize:      UINT64,
	PartitionSignature: [16]UINT8,
	PartitionFormat:    UINT8,
	SignatureType:      UINT8,
}

CDROM_DEVICE_PATH :: struct #packed {
	Header:         EFI_DEVICE_PATH_PROTOCOL,
	BootEntry:      UINT32,
	PartitionStart: UINT64,
	PartitionSize:  UINT64,
}

FILE_PATH_DEVICE_PATH :: struct #packed {
	Header:   EFI_DEVICE_PATH_PROTOCOL,
	PathName: [0]CHAR16,
}

MEDIA_PROTOCOL_DEVICE_PATH :: struct #packed {
	Header:       EFI_DEVICE_PATH_PROTOCOL,
	ProtocolGUID: EFI_GUID,
}

PIWG_FIRMWARE_FILE_DEVICE_PATH :: struct #packed {
	Header:   EFI_DEVICE_PATH_PROTOCOL,
	Contents: [0]UINT8,
}

PIWG_FIRMWARE_VOLUME_DEVICE_PATH :: struct #packed {
	Header:   EFI_DEVICE_PATH_PROTOCOL,
	Contents: [0]UINT8,
}

RELATIVE_OFFSET_RANGE_DEVICE_PATH :: struct #packed {
	Header:         EFI_DEVICE_PATH_PROTOCOL,
	Reserved:       UINT32,
	StartingOffset: UINT64,
	EndingOffset:   UINT64,
}

RAM_DISK_DEVICE_PATH :: struct #packed {
	Header:          EFI_DEVICE_PATH_PROTOCOL,
	StartingAddress: UINT64,
	EndingAddress:   UINT64,
	DiskTypeGUID:    EFI_GUID,
	DiskInstance:    UINT16,
}

BIOS_BOOT_SPECIFICATION_DEVICE_PATH :: struct #packed {
	Header:            EFI_DEVICE_PATH_PROTOCOL,
	DeviceType:        UINT16,
	StatusFlag:        UINT16,
	DescriptionString: [0]CHAR8,
}

EFI_DEVICE_PATH_UTILS_GET_DEVICE_PATH_SIZE :: #type proc "system" (DevicePath: ^EFI_DEVICE_PATH_PROTOCOL) -> UINTN
EFI_DEVICE_PATH_UTILS_DUP_DEVICE_PATH      :: #type proc "system" (DevicePath: ^EFI_DEVICE_PATH_PROTOCOL) -> ^EFI_DEVICE_PATH_PROTOCOL
EFI_DEVICE_PATH_UTILS_APPEND_PATH          :: #type proc "system" (Src1: ^EFI_DEVICE_PATH_PROTOCOL, Src2: ^EFI_DEVICE_PATH_PROTOCOL) -> ^EFI_DEVICE_PATH_PROTOCOL
EFI_DEVICE_PATH_UTILS_APPEND_NODE          :: #type proc "system" (DevicePath: ^EFI_DEVICE_PATH_PROTOCOL, DeviceNode: ^EFI_DEVICE_PATH_PROTOCOL) -> ^EFI_DEVICE_PATH_PROTOCOL
EFI_DEVICE_PATH_UTILS_APPEND_INSTANCE      :: #type proc "system" (DevicePath: ^EFI_DEVICE_PATH_PROTOCOL, DevicePathInstance: ^EFI_DEVICE_PATH_PROTOCOL) -> ^EFI_DEVICE_PATH_PROTOCOL
EFI_DEVICE_PATH_UTILS_GET_NEXT_INSTANCE    :: #type proc "system" (DevicePathInstance: ^^EFI_DEVICE_PATH_PROTOCOL, DevicePathInstanceSize: ^UINTN) -> ^EFI_DEVICE_PATH_PROTOCOL
EFI_DEVICE_PATH_UTILS_IS_MULTI_INSTANCE    :: #type proc "system" (DevicePath: ^EFI_DEVICE_PATH_PROTOCOL) -> BOOLEAN
EFI_DEVICE_PATH_UTILS_CREATE_NODE          :: #type proc "system" (NodeType: UINT8, NodeSubType: UINT8, NodeLength: UINT16) -> ^EFI_DEVICE_PATH_PROTOCOL

EFI_DEVICE_PATH_UTILITIES_PROTOCOL :: struct {
	GetDevicePathSize:         EFI_DEVICE_PATH_UTILS_GET_DEVICE_PATH_SIZE,
	DuplicateDevicePath:       EFI_DEVICE_PATH_UTILS_DUP_DEVICE_PATH,
	AppendDevicePath:          EFI_DEVICE_PATH_UTILS_APPEND_PATH,
	AppendDeviceNode:          EFI_DEVICE_PATH_UTILS_APPEND_NODE,
	AppendDevicePathInstance:  EFI_DEVICE_PATH_UTILS_APPEND_INSTANCE,
	GetNextDevicePathInstance: EFI_DEVICE_PATH_UTILS_GET_NEXT_INSTANCE,
	IsDevicePathMultiInstance: EFI_DEVICE_PATH_UTILS_IS_MULTI_INSTANCE,
	CreateDeviceNode:          EFI_DEVICE_PATH_UTILS_CREATE_NODE,
}

EFI_DEVICE_PATH_TO_TEXT_NODE :: #type proc "system" (DeviceNode: ^EFI_DEVICE_PATH_PROTOCOL, DisplayOnly: BOOLEAN, AllowShortcuts: BOOLEAN) -> cstring16
EFI_DEVICE_PATH_TO_TEXT_PATH :: #type proc "system" (DevicePath: ^EFI_DEVICE_PATH_PROTOCOL, DisplayOnly: BOOLEAN, AllowShortcuts: BOOLEAN) -> cstring16

EFI_DEVICE_PATH_TO_TEXT_PROTOCOL :: struct {
	ConvertDeviceNodeToText: EFI_DEVICE_PATH_TO_TEXT_NODE,
	ConvertDevicePathToText: EFI_DEVICE_PATH_TO_TEXT_PATH,
}

EFI_DEVICE_PATH_FROM_TEXT_NODE :: #type proc "system" (TextDeviceNode: cstring16) -> ^EFI_DEVICE_PATH_PROTOCOL
EFI_DEVICE_PATH_FROM_TEXT_PATH :: #type proc "system" (TextDevicePath: cstring16) -> ^EFI_DEVICE_PATH_PROTOCOL

EFI_DEVICE_PATH_FROM_TEXT_PROTOCOL :: struct {
	ConvertTextToDeviceNode: EFI_DEVICE_PATH_FROM_TEXT_NODE,
	ConvertTextToDevicePath: EFI_DEVICE_PATH_FROM_TEXT_PATH,
}
