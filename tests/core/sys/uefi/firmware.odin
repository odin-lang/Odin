#+build uefi
package test_core_sys_uefi

import uefi "core:sys/uefi"
import "core:log"
import "core:strings"
import "core:testing"

locate :: proc(guid: uefi.EFI_GUID, $T: typeid) -> ^T {
	guid := guid
	interface: rawptr
	if uefi.boot_services.LocateProtocol(&guid, nil, &interface) != uefi.EFI_SUCCESS {
		return nil
	}
	return (^T)(interface)
}

handle_protocol :: proc(handle: uefi.EFI_HANDLE, guid: uefi.EFI_GUID, $T: typeid) -> ^T {
	guid := guid
	interface: rawptr
	if uefi.boot_services.HandleProtocol(handle, &guid, &interface) != uefi.EFI_SUCCESS {
		return nil
	}
	return (^T)(interface)
}

expect_success :: proc(t: ^testing.T, status: uefi.EFI_STATUS, what: string, loc := #caller_location) -> bool {
	return testing.expectf(t, status == uefi.EFI_SUCCESS, "%s: %s", what, uefi.status_string(status), loc = loc)
}

ucs2 :: proc(s: cstring16) -> string {
	buf := make([]u8, 3*len(s) + 1, context.temp_allocator)
	str, _ := uefi.ucs2_to_utf8(buf, transmute([]u16)string16(s))
	return str
}

@(test)
table_headers :: proc(t: ^testing.T) {
	st := uefi.system_table
	testing.expect_value(t, st.Hdr.Signature, uefi.EFI_SYSTEM_TABLE_SIGNATURE)
	testing.expect_value(t, int(st.Hdr.HeaderSize), size_of(uefi.EFI_SYSTEM_TABLE))
	testing.expect_value(t, st.BootServices.Hdr.Signature, uefi.EFI_BOOT_SERVICES_SIGNATURE)
	testing.expect_value(t, int(st.BootServices.Hdr.HeaderSize), size_of(uefi.EFI_BOOT_SERVICES))
	testing.expect_value(t, st.RuntimeServices.Hdr.Signature, uefi.EFI_RUNTIME_SERVICES_SIGNATURE)
	testing.expect_value(t, int(st.RuntimeServices.Hdr.HeaderSize), size_of(uefi.EFI_RUNTIME_SERVICES))
	testing.expect(t, st.Hdr.Revision >= uefi.EFI_2_00_SYSTEM_TABLE_REVISION)

	header := make([]u8, st.Hdr.HeaderSize, context.temp_allocator)
	copy(header, ([^]u8)(st)[:st.Hdr.HeaderSize])
	(^uefi.EFI_TABLE_HEADER)(raw_data(header)).CRC32 = 0
	crc: u32
	if expect_success(t, uefi.boot_services.CalculateCrc32(raw_data(header), uefi.UINTN(len(header)), &crc), "CalculateCrc32") {
		testing.expect_value(t, crc, st.Hdr.CRC32)
	}

	log.info("firmware:", ucs2(st.FirmwareVendor), st.FirmwareRevision)
}

@(test)
configuration_tables :: proc(t: ^testing.T) {
	st := uefi.system_table
	found_acpi20, found_smbios := false, false
	for entry in st.ConfigurationTable[:st.NumberOfTableEntries] {
		found_acpi20 ||= entry.VendorGuid == uefi.EFI_ACPI_20_TABLE_GUID
		found_smbios ||= entry.VendorGuid == uefi.SMBIOS_TABLE_GUID || entry.VendorGuid == uefi.SMBIOS3_TABLE_GUID
	}
	testing.expect(t, found_acpi20, "no ACPI 2.0 table")
	testing.expect(t, found_smbios, "no SMBIOS table")
}

@(test)
loaded_image :: proc(t: ^testing.T) {
	image := handle_protocol(uefi.image_handle, uefi.EFI_LOADED_IMAGE_PROTOCOL_GUID, uefi.EFI_LOADED_IMAGE_PROTOCOL)
	if !testing.expect(t, image != nil, "no EFI_LOADED_IMAGE_PROTOCOL") {
		return
	}
	testing.expect_value(t, image.Revision, uefi.EFI_LOADED_IMAGE_PROTOCOL_REVISION)
	testing.expect_value(t, image.SystemTable, uefi.system_table)
	testing.expect_value(t, image.ImageCodeType, uefi.EFI_MEMORY_TYPE.LoaderCode)
	testing.expect_value(t, image.ImageDataType, uefi.EFI_MEMORY_TYPE.LoaderData)
	testing.expect(t, image.ImageBase != nil && image.ImageSize > 0)

	node := image.FilePath
	if !testing.expect(t, node != nil) {
		return
	}
	testing.expect_value(t, node.Type, uefi.MEDIA_DEVICE_PATH_TYPE)
	testing.expect_value(t, node.SubType, uefi.FILE_PATH_DEVICE_PATH_SUBTYPE)

	to_text := locate(uefi.EFI_DEVICE_PATH_TO_TEXT_PROTOCOL_GUID, uefi.EFI_DEVICE_PATH_TO_TEXT_PROTOCOL)
	if testing.expect(t, to_text != nil, "no EFI_DEVICE_PATH_TO_TEXT_PROTOCOL") {
		text := to_text.ConvertDevicePathToText(node, false, false)
		path := ucs2(text)
		testing.expectf(t, strings.has_suffix(strings.to_lower(path, context.temp_allocator), ".efi"), "file path %q", path)
		uefi.boot_services.FreePool(rawptr(text))
	}
}

@(test)
memory_map :: proc(t: ^testing.T) {
	size, key, descriptor_size: uefi.UINTN
	version: u32
	status := uefi.boot_services.GetMemoryMap(&size, nil, &key, &descriptor_size, &version)
	testing.expect_value(t, status, uefi.EFI_BUFFER_TOO_SMALL)
	testing.expect_value(t, version, uefi.EFI_MEMORY_DESCRIPTOR_VERSION)
	testing.expect(t, int(descriptor_size) >= size_of(uefi.EFI_MEMORY_DESCRIPTOR))

	size += 8*descriptor_size
	buf := make([]u8, size, context.temp_allocator)
	if !expect_success(t, uefi.boot_services.GetMemoryMap(&size, ([^]uefi.EFI_MEMORY_DESCRIPTOR)(raw_data(buf)), &key, &descriptor_size, &version), "GetMemoryMap") {
		return
	}
	conventional: u64
	for offset := uefi.UINTN(0); offset < size; offset += descriptor_size {
		d := (^uefi.EFI_MEMORY_DESCRIPTOR)(&buf[offset])
		testing.expect(t, d.PhysicalStart & 0xfff == 0, "descriptor not page aligned")
		if uefi.EFI_MEMORY_TYPE(d.Type) == .ConventionalMemory {
			conventional += d.NumberOfPages
		}
	}
	testing.expectf(t, conventional > 1024, "only %d free pages", conventional)
}

@(test)
pages :: proc(t: ^testing.T) {
	address: uefi.EFI_PHYSICAL_ADDRESS
	if !expect_success(t, uefi.boot_services.AllocatePages(.AnyPages, .LoaderData, 4, &address), "AllocatePages") {
		return
	}
	testing.expect(t, address & 0xfff == 0)
	p := ([^]u8)(uintptr(address))
	uefi.boot_services.SetMem(p, 4096*4, 0xa5)
	testing.expect_value(t, p[4096*4 - 1], 0xa5)
	expect_success(t, uefi.boot_services.FreePages(address, 4), "FreePages")
}

@(test)
get_time :: proc(t: ^testing.T) {
	now: uefi.EFI_TIME
	capabilities: uefi.EFI_TIME_CAPABILITIES
	if expect_success(t, uefi.runtime_services.GetTime(&now, &capabilities), "GetTime") {
		testing.expectf(t, now.Year >= 2024 && 1 <= now.Month && now.Month <= 12 && 1 <= now.Day && now.Day <= 31, "%v", now)
		testing.expect(t, now.TimeZone == uefi.EFI_UNSPECIFIED_TIMEZONE || abs(now.TimeZone) <= 1440)
		testing.expect(t, capabilities.Resolution > 0)
	}
}

@(test)
timer_event :: proc(t: ^testing.T) {
	event: uefi.EFI_EVENT
	if !expect_success(t, uefi.boot_services.CreateEvent(uefi.EVT_TIMER, uefi.TPL_APPLICATION, nil, nil, &event), "CreateEvent") {
		return
	}
	defer uefi.boot_services.CloseEvent(event)
	expect_success(t, uefi.boot_services.SetTimer(event, .Relative, 100_000), "SetTimer")
	events := [1]uefi.EFI_EVENT{event}
	index := uefi.UINTN(99)
	expect_success(t, uefi.boot_services.WaitForEvent(1, &events[0], &index), "WaitForEvent")
	testing.expect_value(t, index, 0)
	expect_success(t, uefi.boot_services.Stall(1000), "Stall")
}

@(test)
boot_volume :: proc(t: ^testing.T) {
	image := handle_protocol(uefi.image_handle, uefi.EFI_LOADED_IMAGE_PROTOCOL_GUID, uefi.EFI_LOADED_IMAGE_PROTOCOL)
	if image == nil {
		return
	}
	fs := handle_protocol(image.DeviceHandle, uefi.EFI_SIMPLE_FILE_SYSTEM_PROTOCOL_GUID, uefi.EFI_SIMPLE_FILE_SYSTEM_PROTOCOL)
	if !testing.expect(t, fs != nil, "no EFI_SIMPLE_FILE_SYSTEM_PROTOCOL on the boot device") {
		return
	}
	root: ^uefi.EFI_FILE_PROTOCOL
	if !expect_success(t, fs->OpenVolume(&root), "OpenVolume") {
		return
	}
	defer root->Close()

	info_words: [64]u64
	info_buf := ([^]u8)(&info_words)[:size_of(info_words)]
	info_size := uefi.UINTN(len(info_buf))
	guid := uefi.EFI_FILE_SYSTEM_INFO_ID
	if expect_success(t, root->GetInfo(&guid, &info_size, &info_buf[0]), "GetInfo(EFI_FILE_SYSTEM_INFO)") {
		info := (^uefi.EFI_FILE_SYSTEM_INFO)(&info_buf[0])
		testing.expect(t, info.VolumeSize > 0 && info.BlockSize > 0)
		log.info("volume:", info.VolumeSize, "bytes,", info.FreeSpace, "free, block", info.BlockSize)
	}

	names: [dynamic]string
	defer delete(names)
	for {
		size := uefi.UINTN(len(info_buf))
		if !expect_success(t, root->Read(&size, &info_buf[0]), "Read(directory)") || size == 0 {
			break
		}
		info := (^uefi.EFI_FILE_INFO)(&info_buf[0])
		name := ucs2(cstring16(([^]u16)(&info_buf[offset_of(uefi.EFI_FILE_INFO, FileName)])))
		append(&names, name)
		log.info("  ", name, info.FileSize, "dir" if info.Attribute & uefi.EFI_FILE_DIRECTORY != 0 else "")
	}
	has_startup := false
	for name in names {
		has_startup ||= strings.equal_fold(name, "startup.nsh")
	}
	testing.expect(t, has_startup, "startup.nsh not listed")

	file: ^uefi.EFI_FILE_PROTOCOL
	if expect_success(t, root->Open(&file, "startup.nsh", uefi.EFI_FILE_MODE_READ, 0), "Open(startup.nsh)") {
		defer file->Close()
		text: [64]u8
		size := uefi.UINTN(len(text))
		if expect_success(t, file->Read(&size, &text[0]), "Read(startup.nsh)") {
			testing.expect(t, strings.has_prefix(string(text[:size]), "fs0:"))
		}
	}
}

@(test)
rng :: proc(t: ^testing.T) {
	protocol := locate(uefi.EFI_RNG_PROTOCOL_GUID, uefi.EFI_RNG_PROTOCOL)
	if !testing.expect(t, protocol != nil, "no EFI_RNG_PROTOCOL") {
		return
	}
	algorithms: [16]uefi.EFI_RNG_ALGORITHM
	size := uefi.UINTN(size_of(algorithms))
	if expect_success(t, protocol->GetInfo(&size, &algorithms[0]), "GetInfo") {
		testing.expect(t, size > 0 && size % size_of(uefi.EFI_RNG_ALGORITHM) == 0)
	}
	value: [32]u8
	if expect_success(t, protocol->GetRNG(nil, len(value), &value[0]), "GetRNG") {
		testing.expect(t, value != {}, "all zero")
	}
}

@(test)
shell :: proc(t: ^testing.T) {
	params := handle_protocol(uefi.image_handle, uefi.EFI_SHELL_PARAMETERS_PROTOCOL_GUID, uefi.EFI_SHELL_PARAMETERS_PROTOCOL)
	if !testing.expect(t, params != nil, "not started from the Shell") {
		return
	}
	testing.expect(t, params.Argc >= 1)
	testing.expect(t, strings.has_suffix(strings.to_lower(ucs2(params.Argv[0]), context.temp_allocator), ".efi"))

	protocol := locate(uefi.EFI_SHELL_PROTOCOL_GUID, uefi.EFI_SHELL_PROTOCOL)
	if testing.expect(t, protocol != nil, "no EFI_SHELL_PROTOCOL") {
		testing.expect_value(t, protocol.MajorVersion, uefi.EFI_SHELL_MAJOR_VERSION)
		path := protocol.GetEnv("path")
		testing.expect(t, path != nil, "no path variable")
	}
}

@(test)
text_output :: proc(t: ^testing.T) {
	out := uefi.system_table.ConOut
	testing.expect(t, out.Mode.MaxMode > 0)
	columns, rows: uefi.UINTN
	if expect_success(t, out->QueryMode(uefi.UINTN(out.Mode.Mode), &columns, &rows), "QueryMode") {
		testing.expectf(t, columns >= 80 && rows >= 25, "%dx%d", columns, rows)
	}
	expect_success(t, out->TestString("Hellope"), "TestString")
}

@(test)
graphics_output :: proc(t: ^testing.T) {
	gop := locate(uefi.EFI_GRAPHICS_OUTPUT_PROTOCOL_GUID, uefi.EFI_GRAPHICS_OUTPUT_PROTOCOL)
	if gop == nil {
		log.info("no EFI_GRAPHICS_OUTPUT_PROTOCOL")
		return
	}
	mode := gop.Mode
	testing.expect(t, int(mode.SizeOfInfo) >= size_of(uefi.EFI_GRAPHICS_OUTPUT_MODE_INFORMATION))
	testing.expect(t, mode.Info.HorizontalResolution > 0 && mode.Info.PixelsPerScanLine >= mode.Info.HorizontalResolution)
	log.info("gop:", mode.Info.HorizontalResolution, "x", mode.Info.VerticalResolution, mode.Info.PixelFormat)
}
