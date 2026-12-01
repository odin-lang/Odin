package sysinfo

import "base:runtime"
import "core:strings"
import "core:sys/uefi"

@(private)
_os_version :: proc(allocator: runtime.Allocator, loc := #caller_location) -> (res: OS_Version, ok: bool) {
	st := uefi.system_table
	if st == nil {
		return
	}
	res.platform = .UEFI
	minor := int(st.Hdr.Revision & 0xffff)
	res.os     = {int(st.Hdr.Revision >> 16), minor / 10, minor % 10}
	res.kernel = {int(st.FirmwareRevision >> 16), int(st.FirmwareRevision & 0xffff), 0}

	b := strings.builder_make_none(allocator = allocator, loc = loc)
	strings.write_string(&b, "UEFI ")
	release_start := strings.builder_len(b)
	strings.write_int(&b, res.os.major)
	strings.write_byte(&b, '.')
	strings.write_int(&b, res.os.minor)
	if res.os.patch != 0 {
		strings.write_byte(&b, '.')
		strings.write_int(&b, res.os.patch)
	}
	release_end := strings.builder_len(b)

	strings.write_string(&b, " (")
	if vendor := ([^]u16)(rawptr(st.FirmwareVendor)); vendor != nil {
		for i := 0; vendor[i] != 0; i += 1 {
			c := vendor[i]
			strings.write_rune(&b, rune(c) if c < 0xd800 || c > 0xdfff else 0xfffd)
		}
		strings.write_string(&b, " ")
	}
	strings.write_string(&b, "firmware ")
	strings.write_int(&b, res.kernel.major)
	strings.write_byte(&b, '.')
	strings.write_int(&b, res.kernel.minor)
	strings.write_byte(&b, ')')

	res.full    = strings.to_string(b)
	res.release = res.full[release_start:release_end]
	return res, true
}

@(private)
_ram_stats :: proc "contextless" () -> (total_ram, free_ram, total_swap, free_swap: i64, ok: bool) {
	bs := uefi.boot_services
	if bs == nil {
		return
	}
	map_size, map_key, descriptor_size: uint
	version: u32
	status := bs.GetMemoryMap(&map_size, nil, &map_key, &descriptor_size, &version)
	if status != uefi.EFI_BUFFER_TOO_SMALL {
		return
	}
	buffer: rawptr
	for {
		map_size += 4 * descriptor_size
		if uefi.is_error(bs.AllocatePool(.LoaderData, map_size, &buffer)) {
			return
		}
		status = bs.GetMemoryMap(&map_size, ([^]uefi.EFI_MEMORY_DESCRIPTOR)(buffer), &map_key, &descriptor_size, &version)
		if status != uefi.EFI_BUFFER_TOO_SMALL {
			break
		}
		bs.FreePool(buffer)
	}
	defer bs.FreePool(buffer)
	if uefi.is_error(status) || descriptor_size == 0 {
		return
	}

	for offset := uint(0); offset + descriptor_size <= map_size; offset += descriptor_size {
		d := (^uefi.EFI_MEMORY_DESCRIPTOR)(uintptr(buffer) + uintptr(offset))
		bytes := i64(d.NumberOfPages) * 4096
		#partial switch uefi.EFI_MEMORY_TYPE(d.Type) {
		case .ConventionalMemory:
			total_ram += bytes
			free_ram  += bytes
		case .LoaderCode, .LoaderData, .BootServicesCode, .BootServicesData, .RuntimeServicesCode, .RuntimeServicesData, .ACPIReclaimMemory, .UnacceptedMemoryType:
			total_ram += bytes
		}
	}
	return total_ram, free_ram, 0, 0, true
}
