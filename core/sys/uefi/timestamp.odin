#+build uefi
package sys_uefi

EFI_TIMESTAMP_PROTOCOL_GUID :: EFI_GUID{0xafbfde41, 0x2e6e, 0x4262, {0xba, 0x65, 0x62, 0xb9, 0x23, 0x6e, 0x54, 0x95}}

EFI_TIMESTAMP_PROPERTIES :: struct {
	Frequency: UINT64,
	EndValue:  UINT64,
}

TIMESTAMP_GET            :: #type proc "system" () -> UINT64
TIMESTAMP_GET_PROPERTIES :: #type proc "system" (Properties: ^EFI_TIMESTAMP_PROPERTIES) -> EFI_STATUS

EFI_TIMESTAMP_PROTOCOL :: struct {
	GetTimestamp:  TIMESTAMP_GET,
	GetProperties: TIMESTAMP_GET_PROPERTIES,
}
