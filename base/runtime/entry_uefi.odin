#+private
#+build uefi
#+no-instrumentation
package runtime

import "base:intrinsics"

when !ODIN_TEST && !ODIN_NO_ENTRY_POINT {
	@(link_name="efi_main", linkage="strong", require)
	efi_main :: proc "system" (image, system_table: rawptr) -> UEFI_Status {
		_uefi_setup(image, system_table)
		context = default_context()
		when !ODIN_BEDROCK { #force_no_inline _startup_runtime() }
		intrinsics.__entry_point()
		when !ODIN_BEDROCK { #force_no_inline _cleanup_runtime() }
		return 0
	}
}
