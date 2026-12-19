// Imports neither core:fmt nor core:crypto/hash: its type table has none of the library's types
package issue_4273_app

foreign import lib "../lib/libissue4273.so"

foreign lib {
	issue_4273_check :: proc "c" () -> bool ---
}

main :: proc() {
	assert(issue_4273_check())
}
