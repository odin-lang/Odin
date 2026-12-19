package test_issue_8719

import "base:runtime"
import "core:testing"

foreign import libc "system:c"

@(test)
_ :: proc(t: ^testing.T) {}

@(init)
_ :: proc "contextless" () {}

@(fini)
_ :: proc "contextless" () {}

@(export)
_ :: proc "c" () {}

@(export)
_: i32

@(export, link_name="blank_fn")
_ :: proc "c" () {}

@(export, link_name="blank_var")
_: i32

@(require)
_ :: proc() {}

@(require)
_: i32

@(instrumentation_enter)
_ :: proc "contextless" (proc_address: rawptr, call_site_return_address: rawptr, loc: runtime.Source_Code_Location) {}

@(instrumentation_exit)
_ :: proc "contextless" (proc_address: rawptr, call_site_return_address: rawptr, loc: runtime.Source_Code_Location) {}

@(link_name="blank_fn_2")
_ :: proc "c" () {}

@(link_name="blank_var_2")
_: i32

@(linkage="strong")
_ :: proc() {}

@(linkage="strong")
_: i32

@(link_section=".blank")
_ :: proc() {}

@(link_section=".blank")
_: i32

@(raddbg_type_view="x")
_ :: struct { x: int }

foreign libc {
	@(require)
	_ :: proc() ---
}

@(export, linkage="strong", link_section=".blank")
_ :: proc "c" () {}

_ :: testing

_ :: proc() {}

@(entry_point_only)
_ :: proc() {}

@(thread_local)
_: i32

@(rodata)
_ := 1

@(export=false)
_ :: proc "c" () {}

@(require=false)
_ :: proc() {}

main :: proc() {}
