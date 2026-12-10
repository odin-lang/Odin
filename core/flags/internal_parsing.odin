#+private
package flags

import "core:container/bit_array"
@require import "core:fmt"
@require import "core:reflect"
import "core:strconv"
import "core:strings"
@require import "core:unicode/utf8"

// Used to group state together.
Parser :: struct {
	// `fields_set` tracks which arguments have been set.
	// It uses their struct field index.
	fields_set: bit_array.Bit_Array,

	// `filled_pos` tracks which arguments have been filled into positional
	// spots, much like how `fmt` treats them.
	filled_pos: bit_array.Bit_Array,

	owned_values: [dynamic]rawptr,
}

parse_one_odin_arg :: proc(model: ^$T, parser: ^Parser, arg: string) -> (error: Error) {
	arg := arg

	if strings.has_prefix(arg, "-") {
		arg = arg[1:]

		flag: string
		assignment_rune: rune
		find_assignment: for r, i in arg {
			switch r {
			case ':', '=':
				assignment_rune = r
				flag = arg[:i]
				arg = arg[1 + i:]
				break find_assignment
			case:
				continue find_assignment
			}
		}

		if assignment_rune == 0 {
			if len(arg) == 0 {
				return Parse_Error {
					.No_Flag,
					"No flag was given.",
				}
			}

			// -flag
			set_odin_flag(model, parser, arg) or_return

		} else if assignment_rune == ':' {
			// -flag:option <OR> -map:key=value
			error = set_option(model, parser, flag, arg)

			if error != nil {
				// -flag:option did not work, so this may be a -map:key=value set.
				find_equals: for r, i in arg {
					if r == '=' {
						key := arg[:i]
						arg = arg[1 + i:]
						error = set_key_value(model, parser, flag, key, arg)
						break find_equals
					}
				}
			}

		} else {
			// -flag=option, alternative syntax
			set_option(model, parser, flag, arg) or_return
		}

	} else {
		// positional
		error = push_positional(model, parser, arg)
	}

	return
}

parse_one_unix_arg :: proc(model: ^$T, parser: ^Parser, arg: string) -> (
	future_args: int,
	current_flag: string,
	error: Error,
) {
	arg := arg

	if len(arg) > 1 && strings.has_prefix(arg, "-") {
		// -short or --flag
		arg = arg[1:]
		is_short := true

		if strings.has_prefix(arg, "-") {
			// --flag
			arg = arg[1:]
			is_short = false

			if len(arg) == 0 {
				// `--`, and only `--`.
				// Everything from now on will be treated as an argument.
				future_args = max(int)
				current_flag = INTERNAL_OVERFLOW_FLAG
				return
			}
		}

		if is_short {
			return parse_unix_short_arg(model, parser, arg)
		}

		flag: string
		find_assignment: for r, i in arg {
			if r == '=' {
				// --flag=option
				flag = arg[:i]
				arg = arg[1 + i:]
				error = set_option(model, parser, flag, arg)
				return
			}
		}

		// --flag option, potentially
		current_flag = arg
		future_args = set_unix_flag(model, parser, current_flag) or_return

	} else {
		// positional
		error = push_positional(model, parser, arg)
	}

	return
}

// Parse one or more declared single-dash short options. Every option before
// the last must be boolean; the final option may consume a value.
parse_unix_short_arg :: proc(model: ^$T, parser: ^Parser, arg: string) -> (
	future_args: int,
	current_flag: string,
	error: Error,
) {
	for remaining := arg; len(remaining) > 0; {
		_, width := utf8.decode_rune_in_string(remaining)
		short := remaining[:width]
		remaining = remaining[width:]

		if short == RESERVED_HELP_FLAG_SHORT {
			return 0, short, Help_Request{}
		}

		field, _, ok := get_field_by_short(T, short)
		if !ok {
			return 0, "", Parse_Error {
				.Missing_Flag,
				fmt.tprintf("Unable to find any short flag named `%s`.", short),
			}
		}

		current_flag = get_field_name(field)
		if len(remaining) > 0 && !reflect.is_boolean(field.type) {
			error = set_option(model, parser, current_flag, remaining)
			return
		}

		future_args = set_unix_flag(model, parser, current_flag) or_return
		if len(remaining) == 0 {
			return
		}
	}
	return 0, "", Parse_Error{.Missing_Flag, "No short flag was given."}
}

// Parse a number of requirements specifier.
//
// Examples:
//
//    `min`
//    `<max`
//    `min<max`
parse_requirements :: proc(str: string) -> (minimum, maximum: int, ok: bool) {
	if len(str) == 0 {
		return 1, max(int), true
	}

	if less_than := strings.index_byte(str, '<'); less_than != -1 {
		if len(str) == 1 {
			return 0, 0, false
		}

		#no_bounds_check left  := str[:less_than]
		#no_bounds_check right := str[1 + less_than:]

		if left_value, parse_ok := strconv.parse_u64_of_base(left, 10); parse_ok {
			minimum = cast(int)left_value
		} else if len(left) > 0 {
			return 0, 0, false
		}

		if right_value, parse_ok := strconv.parse_u64_of_base(right, 10); parse_ok {
			maximum = cast(int)right_value
		} else if len(right) > 0 {
			return 0, 0, false
		} else {
			maximum = max(int)
		}
	} else {
		if value, parse_ok := strconv.parse_u64_of_base(str, 10); parse_ok {
			minimum = cast(int)value
			maximum = max(int)
		} else {
			return 0, 0, false
		}
	}

	ok = true
	return
}
