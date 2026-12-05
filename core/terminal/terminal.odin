// Interaction with the command line interface (`CLI`) of the system.
package terminal

/*
This describes the range of colors that a terminal is capable of supporting.
*/
Color_Depth :: enum {
	None,       // No color support
	Three_Bit,  // 8 colors
	Four_Bit,   // 16 colors
	Eight_Bit,  // 256 colors
	True_Color, // 24-bit true color
}

/*
Returns true if the `File` is attached to a terminal.

This is normally true for `os.stdout` and `os.stderr` unless they are
redirected to a file.
*/
@(require_results)
is_terminal :: proc(f: $T) -> bool {
	return _is_terminal(f)
}

/*
Returns the width(columns) and height(rows) of the current terminal window.

`ok` will be `false` in case of an error.
*/
@(require_results)
get_terminal_size :: proc() -> (width, height: int, ok: bool) {
	return _get_terminal_size()
}

/*
This is true if the terminal is dumb, i.e. cannot process ANSI control sequences.
*/
is_dumb: bool

/*
This is true if the terminal is accepting any form of colored text output.
*/
color_enabled: bool

/*
This value reports the color depth support as reported by the terminal at the
start of the program.
*/
color_depth: Color_Depth

/*
Signal/Ctrl handler callback registered with `set_termination_handler`.

Return `true` if the signal was handled (suppressing default termination), or `false` to fall
through to the OS's default termination behavior.
*/
Termination_Handler :: #type proc "contextless" (user_data: rawptr) -> bool

/*
Sets a termination handler to handle CTRL+C like signals.

Set handler to `nil` to remove the custom handler.

The given handler must be signal-safe and must not call `set_termination_handler`.

Returns `false` on error or when a handler has already been set.
*/
set_termination_handler :: proc(handler: Termination_Handler, user_data: rawptr) -> bool {
	return _set_termination_handler(handler, user_data)
}
