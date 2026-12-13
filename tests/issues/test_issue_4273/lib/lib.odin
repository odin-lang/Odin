// A shared library must use its own runtime: its type table, procedures, and globals.
// With separate modules, an executable linking it on ELF used to replace them all with its own (#4273).
package issue_4273_lib

import "base:runtime"
import "core:crypto/hash"
import "core:fmt"

// Only the library uses this type: only its own type table has it
Only_In_Lib :: struct {
	name:  string,
	value: f32,
}

@(export)
issue_4273_check :: proc "c" () -> bool {
	context = runtime.default_context()

	buf: [64]u8
	if fmt.bprint(buf[:], Only_In_Lib{"x", 1.5}) != `Only_In_Lib{name = "x", value = 1.5}` {
		return false
	}

	// `hash.init` sets the union variant from type info
	digest: [32]u8
	hash.hash_string_to_buffer(.SHA256, "hello, world", digest[:])
	return digest[0] == 0x09 && digest[31] == 0x5b
}
