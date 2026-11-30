#+private
package os

_Platform_Error :: enum i32 {}

_error_string :: proc(errno: i32) -> string {
	return "<unknown platform error>"
}
