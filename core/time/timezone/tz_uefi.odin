#+build uefi
#+private
package timezone

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/uefi"
import "core:time/datetime"

@(private="file")
local_offset_minutes :: proc() -> (minutes: i64, ok: bool) {
	t: uefi.EFI_TIME
	if uefi.is_error(uefi.runtime_services.GetTime(&t, nil)) || t.TimeZone == uefi.EFI_UNSPECIFIED_TIMEZONE {
		return
	}
	return -i64(t.TimeZone), true
}

local_tz_name :: proc(allocator := context.allocator) -> (name: string, success: bool) {
	minutes, _ := local_offset_minutes()
	str, err := strings.clone("local" if minutes != 0 else "UTC", allocator)
	return str, err == nil
}

_region_load :: proc(reg_str: string, allocator := context.allocator) -> (out_reg: ^datetime.TZ_Region, success: bool) {
	switch reg_str {
	case "UTC":
		return nil, true
	case "local":
		minutes, ok := local_offset_minutes()
		if !ok || minutes == 0 {
			return nil, true
		}
		name, name_err := strings.clone("local", allocator)
		if name_err != nil {
			return
		}
		region, region_err := new_clone(datetime.TZ_Region{
			name  = name,
			rrule = {std_offset = minutes * 60},
		}, allocator)
		if region_err != nil {
			delete(name, allocator)
			return
		}
		return region, true
	}

	tzdir, tzdir_ok := os.lookup_env("TZDIR", allocator)
	if !tzdir_ok {
		return
	}
	defer delete(tzdir, allocator)
	region_path, err := filepath.join({tzdir, reg_str}, allocator)
	if err != nil {
		return
	}
	defer delete(region_path, allocator)
	return load_tzif_file(region_path, reg_str, allocator)
}
