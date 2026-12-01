#+build uefi
#+private
package timezone

import "core:strings"
import "core:time/datetime"

local_tz_name :: proc(allocator := context.allocator) -> (name: string, success: bool) {
	str, err := strings.clone("UTC", allocator)
	return str, err == nil
}

_region_load :: proc(reg_str: string, allocator := context.allocator) -> (out_reg: ^datetime.TZ_Region, success: bool) {
	return nil, reg_str == "UTC" || reg_str == "local"
}
