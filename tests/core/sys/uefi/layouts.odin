#+build uefi
package test_core_sys_uefi

import uefi "core:sys/uefi"
import "core:testing"

Layout :: struct {
	name:      string,
	got, want: uintptr,
}

@(test)
struct_layouts :: proc(t: ^testing.T) {
	layouts := [?]Layout{
		{"EFI_GUID",                                    size_of(uefi.EFI_GUID), 16},
		{"EFI_TABLE_HEADER",                            size_of(uefi.EFI_TABLE_HEADER), 24},
		{"EFI_SYSTEM_TABLE",                            size_of(uefi.EFI_SYSTEM_TABLE), 120},
		{"EFI_SYSTEM_TABLE.ConsoleInHandle",            offset_of(uefi.EFI_SYSTEM_TABLE, ConsoleInHandle), 40},
		{"EFI_SYSTEM_TABLE.ConOut",                     offset_of(uefi.EFI_SYSTEM_TABLE, ConOut), 64},
		{"EFI_SYSTEM_TABLE.RuntimeServices",            offset_of(uefi.EFI_SYSTEM_TABLE, RuntimeServices), 88},
		{"EFI_SYSTEM_TABLE.BootServices",               offset_of(uefi.EFI_SYSTEM_TABLE, BootServices), 96},
		{"EFI_SYSTEM_TABLE.ConfigurationTable",         offset_of(uefi.EFI_SYSTEM_TABLE, ConfigurationTable), 112},
		{"EFI_CONFIGURATION_TABLE",                     size_of(uefi.EFI_CONFIGURATION_TABLE), 24},
		{"EFI_BOOT_SERVICES",                           size_of(uefi.EFI_BOOT_SERVICES), 376},
		{"EFI_BOOT_SERVICES.AllocatePool",              offset_of(uefi.EFI_BOOT_SERVICES, AllocatePool), 64},
		{"EFI_BOOT_SERVICES.HandleProtocol",            offset_of(uefi.EFI_BOOT_SERVICES, HandleProtocol), 152},
		{"EFI_BOOT_SERVICES.Exit",                      offset_of(uefi.EFI_BOOT_SERVICES, Exit), 216},
		{"EFI_BOOT_SERVICES.SetWatchdogTimer",          offset_of(uefi.EFI_BOOT_SERVICES, SetWatchdogTimer), 256},
		{"EFI_BOOT_SERVICES.LocateProtocol",            offset_of(uefi.EFI_BOOT_SERVICES, LocateProtocol), 320},
		{"EFI_BOOT_SERVICES.CreateEventEx",             offset_of(uefi.EFI_BOOT_SERVICES, CreateEventEx), 368},
		{"EFI_MEMORY_DESCRIPTOR",                       size_of(uefi.EFI_MEMORY_DESCRIPTOR), 40},
		{"EFI_MEMORY_DESCRIPTOR.PhysicalStart",         offset_of(uefi.EFI_MEMORY_DESCRIPTOR, PhysicalStart), 8},
		{"EFI_OPEN_PROTOCOL_INFORMATION_ENTRY",         size_of(uefi.EFI_OPEN_PROTOCOL_INFORMATION_ENTRY), 24},
		{"EFI_RUNTIME_SERVICES",                        size_of(uefi.EFI_RUNTIME_SERVICES), 136},
		{"EFI_RUNTIME_SERVICES.ResetSystem",            offset_of(uefi.EFI_RUNTIME_SERVICES, ResetSystem), 104},
		{"EFI_RUNTIME_SERVICES.QueryVariableInfo",      offset_of(uefi.EFI_RUNTIME_SERVICES, QueryVariableInfo), 128},
		{"EFI_TIME",                                    size_of(uefi.EFI_TIME), 16},
		{"EFI_TIME.Nanosecond",                         offset_of(uefi.EFI_TIME, Nanosecond), 8},
		{"EFI_TIME.TimeZone",                           offset_of(uefi.EFI_TIME, TimeZone), 12},
		{"EFI_TIME_CAPABILITIES",                       size_of(uefi.EFI_TIME_CAPABILITIES), 12},
		{"EFI_CAPSULE_HEADER",                          size_of(uefi.EFI_CAPSULE_HEADER), 28},
		{"EFI_INPUT_KEY",                               size_of(uefi.EFI_INPUT_KEY), 4},
		{"EFI_INPUT_KEY.UnicodeChar",                   offset_of(uefi.EFI_INPUT_KEY, UnicodeChar), 2},
		{"EFI_SCAN_CODE",                               size_of(uefi.EFI_SCAN_CODE), 2},
		{"EFI_KEY_DATA",                                size_of(uefi.EFI_KEY_DATA), 12},
		{"EFI_SIMPLE_TEXT_INPUT_EX_PROTOCOL",           size_of(uefi.EFI_SIMPLE_TEXT_INPUT_EX_PROTOCOL), 48},
		{"EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL",             size_of(uefi.EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL), 80},
		{"SIMPLE_TEXT_OUTPUT_MODE",                     size_of(uefi.SIMPLE_TEXT_OUTPUT_MODE), 24},
		{"SERIAL_IO_MODE",                              size_of(uefi.SERIAL_IO_MODE), 32},
		{"EFI_SERIAL_IO_PROTOCOL",                      size_of(uefi.EFI_SERIAL_IO_PROTOCOL), 72},
		{"EFI_GRAPHICS_OUTPUT_MODE_INFORMATION",        size_of(uefi.EFI_GRAPHICS_OUTPUT_MODE_INFORMATION), 36},
		{"EFI_GRAPHICS_OUTPUT_PROTOCOL_MODE",           size_of(uefi.EFI_GRAPHICS_OUTPUT_PROTOCOL_MODE), 40},
		{"EFI_GRAPHICS_OUTPUT_PROTOCOL_MODE.FrameBufferBase", offset_of(uefi.EFI_GRAPHICS_OUTPUT_PROTOCOL_MODE, FrameBufferBase), 24},
		{"EFI_GRAPHICS_OUTPUT_BLT_PIXEL",               size_of(uefi.EFI_GRAPHICS_OUTPUT_BLT_PIXEL), 4},
		{"EFI_LOADED_IMAGE_PROTOCOL",                   size_of(uefi.EFI_LOADED_IMAGE_PROTOCOL), 96},
		{"EFI_LOADED_IMAGE_PROTOCOL.LoadOptions",       offset_of(uefi.EFI_LOADED_IMAGE_PROTOCOL, LoadOptions), 56},
		{"EFI_LOADED_IMAGE_PROTOCOL.ImageCodeType",     offset_of(uefi.EFI_LOADED_IMAGE_PROTOCOL, ImageCodeType), 80},
		{"EFI_DEVICE_PATH_PROTOCOL",                    size_of(uefi.EFI_DEVICE_PATH_PROTOCOL), 4},
		{"PCI_DEVICE_PATH",                             size_of(uefi.PCI_DEVICE_PATH), 6},
		{"ACPI_DEVICE_PATH",                            size_of(uefi.ACPI_DEVICE_PATH), 12},
		{"SATA_DEVICE_PATH",                            size_of(uefi.SATA_DEVICE_PATH), 10},
		{"MAC_ADDRESS_DEVICE_PATH",                     size_of(uefi.MAC_ADDRESS_DEVICE_PATH), 37},
		{"IPv4_DEVICE_PATH",                            size_of(uefi.IPv4_DEVICE_PATH), 27},
		{"IPv6_DEVICE_PATH",                            size_of(uefi.IPv6_DEVICE_PATH), 60},
		{"HARD_DRIVE_DEVICE_PATH",                      size_of(uefi.HARD_DRIVE_DEVICE_PATH), 42},
		{"HARD_DRIVE_DEVICE_PATH.PartitionSignature",   offset_of(uefi.HARD_DRIVE_DEVICE_PATH, PartitionSignature), 24},
		{"CDROM_DEVICE_PATH",                           size_of(uefi.CDROM_DEVICE_PATH), 24},
		{"FILE_PATH_DEVICE_PATH",                       size_of(uefi.FILE_PATH_DEVICE_PATH), 4},
		{"RAM_DISK_DEVICE_PATH",                        size_of(uefi.RAM_DISK_DEVICE_PATH), 38},
		{"EFI_SIMPLE_FILE_SYSTEM_PROTOCOL",             size_of(uefi.EFI_SIMPLE_FILE_SYSTEM_PROTOCOL), 16},
		{"EFI_FILE_PROTOCOL",                           size_of(uefi.EFI_FILE_PROTOCOL), 120},
		{"EFI_FILE_PROTOCOL.FlushEx",                   offset_of(uefi.EFI_FILE_PROTOCOL, FlushEx), 112},
		{"EFI_FILE_IO_TOKEN",                           size_of(uefi.EFI_FILE_IO_TOKEN), 32},
		{"EFI_FILE_INFO",                               size_of(uefi.EFI_FILE_INFO), 80},
		{"EFI_FILE_INFO.Attribute",                     offset_of(uefi.EFI_FILE_INFO, Attribute), 72},
		{"EFI_FILE_INFO.FileName",                      offset_of(uefi.EFI_FILE_INFO, FileName), 80},
		{"EFI_FILE_SYSTEM_INFO.VolumeLabel",            offset_of(uefi.EFI_FILE_SYSTEM_INFO, VolumeLabel), 36},
		{"EFI_RNG_PROTOCOL",                            size_of(uefi.EFI_RNG_PROTOCOL), 16},
		{"EFI_TIMESTAMP_PROPERTIES",                    size_of(uefi.EFI_TIMESTAMP_PROPERTIES), 16},
		{"EFI_SHELL_FILE_INFO",                         size_of(uefi.EFI_SHELL_FILE_INFO), 56},
		{"EFI_SHELL_PROTOCOL",                          size_of(uefi.EFI_SHELL_PROTOCOL), 360},
		{"EFI_SHELL_PROTOCOL.MajorVersion",             offset_of(uefi.EFI_SHELL_PROTOCOL, MajorVersion), 320},
		{"EFI_SHELL_PROTOCOL.GetEnvEx",                 offset_of(uefi.EFI_SHELL_PROTOCOL, GetEnvEx), 352},
		{"EFI_SHELL_PARAMETERS_PROTOCOL",               size_of(uefi.EFI_SHELL_PARAMETERS_PROTOCOL), 40},
	}
	for l in layouts {
		testing.expectf(t, l.got == l.want, "%s: %d, want %d", l.name, l.got, l.want)
	}
}
