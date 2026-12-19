package uuid

import "base:runtime"
import "core:io"

/*
Write a UUID in the 8-4-4-4-12 format.

This procedure keeps writing until all 36 bytes are written, and returns `.Short_Write` if
the stream stops taking bytes without an error.

Inputs:
- w: A writable stream.
- id: The identifier to convert.

Returns:
- error: An `io` error, if one occurred, otherwise `nil`.
*/
write :: proc(w: io.Writer, id: Identifier) -> (error: io.Error) {
	text := format(id)
	_, error = io.write_full(w, text[:])
	return
}

/*
Write a UUID in the 8-4-4-4-12 format.

This procedure performs no error checking on the underlying stream.

Inputs:
- w: A writable stream.
- id: The identifier to convert.
*/
unsafe_write :: proc(w: io.Writer, id: Identifier) {
	text := format(id)
	io.write(w, text[:])
}

/*
Convert a UUID to a string in the 8-4-4-4-12 format.

*Allocates Using Provided Allocator*

Inputs:
- id: The identifier to convert.
- allocator: (default: context.allocator)
- loc: The caller location for debugging purposes (default: #caller_location)

Returns:
- str: The allocated and converted string.
- error: An optional allocator error if one occurred, `nil` otherwise.
*/
to_string_allocated :: proc(
	id: Identifier,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	str: string,
	error: runtime.Allocator_Error,
) #optional_allocator_error {
	buf := make([]byte, EXPECTED_LENGTH, allocator, loc) or_return
	text := format(id)
	copy(buf, text[:])
	return string(buf), nil
}

/*
Convert a UUID to a string in the 8-4-4-4-12 format.

Inputs:
- id: The identifier to convert.
- buffer: A byte buffer to store the result. Must be at least 36 bytes large.
- loc: The caller location for debugging purposes (default: #caller_location)

Returns:
- str: The converted string which will be stored in `buffer`.
*/
to_string_buffer :: proc(
	id: Identifier,
	buffer: []byte,
	loc := #caller_location,
) -> (
	str: string,
) {
	assert(
		len(buffer) >= EXPECTED_LENGTH,
		"The buffer provided is not at least 36 bytes large.",
		loc,
	)
	text := format(id)
	copy(buffer, text[:])
	return string(buffer[:EXPECTED_LENGTH])
}

to_string :: proc {
	to_string_allocated,
	to_string_buffer,
}

@(private)
format :: proc "contextless" (id: Identifier) -> (text: [EXPECTED_LENGTH]u8) {
	digits := "0123456789abcdef"
	i := 0
	for octet, index in id {
		if index == 4 || index == 6 || index == 8 || index == 10 {
			text[i] = '-'
			i += 1
		}
		text[i], text[i + 1] = digits[octet >> 4], digits[octet & 0xF]
		i += 2
	}
	return
}
