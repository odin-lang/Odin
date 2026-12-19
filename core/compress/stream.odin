package compress

/*
	Copyright 2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation, optimization.
*/

import "base:intrinsics"
import "base:runtime"
import "core:io"

// The size of the read buffer `init_context_from_stream` allocates
CONTEXT_WINDOW_SIZE :: 64 * 1024
// How many bytes already read a stream's `Context` keeps for `rewind`
CONTEXT_HISTORY     :: 16

/*
A codec's input, read from a byte slice or an `io.Stream`, and its in-memory output

A slice is read in place. A stream is read in blocks into `backing`, so `window` always holds the
bytes not yet read; set one up with `init_context` and free it with `destroy_context`.
*/
Context :: struct #align(64) {
	input:             io.Stream,     // 32-bit: 8, 64-bit: 16
	output:            ^[dynamic]byte, // 32-bit: 4, 64-bit: 8
	code_buffer:       u64,           // 32-bit: 8, 64-bit: 8
	bytes_written:     i64,           // 32-bit: 8, 64-bit: 8
	num_bits:          u64,           // 32-bit: 8, 64-bit: 8

	buffer:            []byte,
	window:            []byte,
	backing:           []byte,
	backing_allocator: runtime.Allocator,
	owns_backing:      b8,
	_reserved:         [15]u8,
}

when size_of(rawptr) == 8 {
	#assert(size_of(Context) == 16 + 8 + 8 + 8 + 8 + 3 * 16 + 16 + 16)
	// 128 bytes
} else {
	#assert(size_of(Context) == (8 + 4 + 8 + 8 + 8 + 3 * 8 + 8 + 16 + 63) &~ 63)
	// 84 bytes, padded to 128 by `#align(64)`
}


// A fake `io.Stream` for when the full input is in memory as a ^[]byte` in its `data` pointer.
Memory_Reader :: io.Stream

// A fake `io.Stream` implementation.
// When `s.procedure` equals this procedure, it means that `s.data` is a `^[]byte` containing the whole input.
// Not meant to be used as a real `io.Stream` and always returns `.Unsupported`.
_memory_reader_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	return 0, .Unsupported
}

/*
Sets up a `Context` that reads a byte slice in place

Inputs:
- data: The input; it must stay valid while the context is used
- output: The array an in-memory decoder appends to (default: nil)

Returns:
- ctx: The context; `destroy_context` is optional for it
*/
init_context_from_slice :: proc(data: ^[]byte, output: ^[dynamic]byte = nil) -> (ctx: Context) {
	ctx.input = Memory_Reader{
		procedure = _memory_reader_proc,
		data      = data,
	}
	ctx.buffer = data^
	ctx.window = data^
	ctx.output = output
	return
}

/*
Sets up a `Context` that reads an `io.Stream` in blocks

*Allocates Using Provided Allocator*

Inputs:
- stream: The input; it must stay open while the context is used
- output: The array an in-memory decoder appends to (default: nil)
- buffer: The caller's read buffer, used instead of allocating `CONTEXT_WINDOW_SIZE` bytes
  (default: nil)
- allocator: (default: context.allocator)

Returns:
- ctx: The context; `destroy_context` it when done
- err: An allocation error, or `nil`
*/
init_context_from_stream :: proc(stream: io.Stream, output: ^[dynamic]byte = nil, buffer: []byte = nil, allocator := context.allocator) -> (ctx: Context, err: runtime.Allocator_Error) #optional_allocator_error {
	ctx.input         = stream
	ctx.output        = output
	ctx.backing_allocator = allocator
	if buffer != nil {
		ctx.backing = buffer
	} else {
		ctx.backing       = make([]byte, CONTEXT_WINDOW_SIZE, allocator) or_return
		ctx.owns_backing  = true
	}
	ctx.buffer = ctx.backing[:0]
	ctx.window = ctx.buffer
	return
}

// Sets up a `Context` that reads a byte slice or an `io.Stream`
init_context :: proc{init_context_from_slice, init_context_from_stream}

/*
Frees a `Context`'s read buffer, unless the caller supplied it

Inputs:
- z: The context; its input stream is left open
*/
destroy_context :: proc(z: ^Context) {
	if z.owns_backing {
		delete(z.backing, z.backing_allocator)
	}
	z.backing      = nil
	z.buffer       = nil
	z.window       = nil
	z.owns_backing = false
}

// Tests whether the `Context` was initialized with the full input in memory
is_memory_context :: #force_inline proc(z: ^Context) -> (memory_context: bool) {
	return z.input.procedure == _memory_reader_proc
}

/*
Makes at least `need` bytes available in `z.window`, reading more from a stream

Inputs:
- z: The context
- need: The bytes wanted; a stream gives at most `len(z.backing) - CONTEXT_HISTORY` at once

Returns:
- err: `.EOF` if no input is left, `.Short_Buffer` if less than `need` is, `.Buffer_Full` if a
  stream's context has no read buffer, `.No_Progress` if the stream keeps returning nothing, the
  stream's error, or `nil`
*/
@(optimization_mode="favor_size")
refill_window :: proc(z: ^Context, need: int) -> (err: io.Error) #no_bounds_check {
	if len(z.window) >= need {
		return nil
	}
	if is_memory_context(z) || need > len(z.backing) - CONTEXT_HISTORY {
		if !is_memory_context(z) && z.backing == nil {
			return .Buffer_Full
		}
		return .EOF if len(z.window) == 0 else .Short_Buffer
	}

	offset := len(z.buffer) - len(z.window)
	keep   := min(offset, CONTEXT_HISTORY)
	filled := copy(z.backing, z.buffer[offset - keep:])

	stalled := 0
	for filled - keep < need {
		n, read_err := io.read(z.input, z.backing[filled:])
		filled += n
		if read_err != nil && read_err != .EOF {
			err = read_err
			break
		}
		if n == 0 {
			if read_err == .EOF {
				err = .EOF if filled == keep else .Short_Buffer
				break
			}
			stalled += 1
			if stalled > 100 {
				err = .No_Progress
				break
			}
		} else {
			stalled = 0
		}
	}

	z.buffer = z.backing[:filled]
	z.window = z.buffer[keep:]
	return
}

/*
Steps back over bytes already read

Inputs:
- z: The context
- n: The bytes to step back; a stream's context keeps at most `CONTEXT_HISTORY`

Returns:
- ok: `false`, leaving the context as it was, if fewer than `n` bytes are kept
*/
rewind :: proc(z: ^Context, n: int) -> (ok: bool) {
	offset := len(z.buffer) - len(z.window)
	if n < 0 || n > offset {
		return false
	}
	z.window = z.buffer[offset - n:]
	return true
}

/*
Returns how much input is left to read

Inputs:
- z: The context

Returns:
- res: The bytes left, buffered ones included
- err: `.Unsupported` if the stream can't tell its size, the stream's error, or `nil`
*/
@(optimization_mode="favor_size")
size :: proc(z: ^Context) -> (res: i64, err: io.Error) {
	if is_memory_context(z) {
		return i64(len(z.window)), nil
	}
	total    := io.size(z.input)                   or_return
	position := io.seek(z.input, 0, .Current)     or_return
	if total <= 0 {
		return 0, .Unsupported
	}
	if position > total {
		return 0, .Invalid_Offset
	}
	return total - position + i64(len(z.window)), nil
}

// Returns `size`, or -1 if it is unknown or doesn't fit in an `int`
input_size :: #force_inline proc(z: ^Context) -> (res: int) {
	n, err := size(z)
	if err != nil || n > i64(max(int)) {
		return -1
	}
	return int(n)
}

/*
Returns the output size to expect

Inputs:
- expected_output_size: The caller's size, or a negative value if unknown
- format_size: The size the format's header declares, or -1 (default: -1)

Returns:
- size: The caller's size if known, else the format's if it fits in an `int`, else -1
*/
declared_size :: #force_inline proc "contextless" (expected_output_size: int, format_size := i64(-1)) -> (size: int) {
	if expected_output_size >= 0 {
		return expected_output_size
	}
	if format_size >= 0 && format_size <= i64(max(int)) {
		return int(format_size)
	}
	return -1
}

/*
Returns how much output to reserve up front

Inputs:
- declared: The output size from `declared_size`, or -1
- bound: The most output the input can produce, or -1
- input_size: The input's size, or -1

Returns:
- size: `declared` if known, else `COMPRESS_INITIAL_RESERVATION_RATIO` times `input_size`, else
  `COMPRESS_RESERVE_DEFAULT`; at most `COMPRESS_INITIAL_RESERVATION` and `bound`
*/
output_reservation :: #force_inline proc "contextless" (declared, bound, input_size: int) -> (size: int) {
	size = declared
	if declared < 0 {
		size = COMPRESS_RESERVE_DEFAULT
		if input_size >= 0 {
			size = COMPRESS_INITIAL_RESERVATION
			if input_size <= COMPRESS_INITIAL_RESERVATION / COMPRESS_INITIAL_RESERVATION_RATIO {
				size = input_size * COMPRESS_INITIAL_RESERVATION_RATIO
			}
		}
	}
	size = min(size, COMPRESS_INITIAL_RESERVATION)
	if bound >= 0 {
		size = min(size, bound)
	}
	return
}

// Returns an output buffer's next capacity, at least `need` and at most `limit`; see `COMPRESS_GROWTH_STEP`
output_grow_capacity :: #force_inline proc "contextless" (capacity, need, limit: int) -> (new_capacity: int) {
	step := max(capacity, COMPRESS_GROWTH_MIN) if capacity < COMPRESS_GROWTH_STEP else max(COMPRESS_GROWTH_STEP, capacity / 4)
	return min(max(capacity + step, need), limit)
}

// Returns `options.max_output_size`, or `COMPRESS_OUTPUT_ALLOCATE_MAX` if it is zero
output_limit :: #force_inline proc "contextless" (options: Options) -> (limit: int) {
	return COMPRESS_OUTPUT_ALLOCATE_MAX if options.max_output_size == 0 else options.max_output_size
}

// Returns `options.max_memory`, or `COMPRESS_MEMORY_MAX` if it is zero
memory_limit :: #force_inline proc "contextless" (options: Options) -> (limit: int) {
	return COMPRESS_MEMORY_MAX if options.max_memory == 0 else options.max_memory
}

// Returns `options.progress_interval`, or `PROGRESS_INTERVAL_DEFAULT` if it is zero
progress_interval :: #force_inline proc "contextless" (options: Options) -> (interval: int) {
	return PROGRESS_INTERVAL_DEFAULT if options.progress_interval == 0 else options.progress_interval
}

/*
Calls `options.progress`, if set, for work outside an archive

Inputs:
- options: The call's options
- bytes_in, bytes_out: Read and written so far
- total_in, total_out: The totals expected, or -1

Returns:
- err: `General_Error.Canceled` if the callback returned `true`, else `nil`
*/
report_progress :: proc(options: Options, bytes_in, bytes_out, total_in, total_out: i64) -> (err: Error) {
	if options.progress == nil {
		return nil
	}
	progress := Progress{
		bytes_in         = bytes_in,
		bytes_out        = bytes_out,
		total_in         = total_in,
		total_out        = total_out,
		member_index     = -1,
		member_count     = -1,
		archive_total_in = -1,
	}
	if options.progress(progress, options.progress_data) {
		return General_Error.Canceled
	}
	return nil
}

// Reads `size_of(T)` bytes into `ptr^`, like `read_slice`
@(optimization_mode="favor_size")
read_ptr :: proc(z: ^Context, ptr: ^$T) -> (err: io.Error) #no_bounds_check {
	return read_slice(z, ([^]byte)(ptr)[:size_of(T)])
}

// Reads a `T`, unaligned and in native byte order; errors as `refill_window`
@(optimization_mode="favor_size")
read_data :: proc(z: ^Context, $T: typeid) -> (res: T, err: io.Error) #no_bounds_check {
	if len(z.window) < size_of(T) {
		refill_window(z, size_of(T)) or_return
	}
	res = intrinsics.unaligned_load(cast(^T)raw_data(z.window))
	z.window = z.window[size_of(T):]
	return res, nil
}

/*
Fills a slice from the input

Inputs:
- z: The context
- buf: The bytes to fill; any length, reading past the read buffer if need be

Returns:
- err: `.Short_Buffer` if the input ends first, the stream's error, or `nil`
*/
@(optimization_mode="favor_size")
read_slice :: proc(z: ^Context, buf: []byte) -> (err: io.Error) #no_bounds_check {
	if len(z.window) >= len(buf) {
		copy(buf, z.window)
		z.window = z.window[len(buf):]
		return nil
	}
	if is_memory_context(z) {
		return .Short_Buffer
	}

	n    := copy(buf, z.window)
	z.window = z.window[n:]
	rest := buf[n:]

	if len(rest) <= len(z.backing) - CONTEXT_HISTORY {
		if err = refill_window(z, len(rest)); err != nil {
			return .Short_Buffer if err == .EOF else err
		}
		copy(rest, z.window)
		z.window = z.window[len(rest):]
		return nil
	}

	if _, err = io.read_full(z.input, rest); err != nil {
		return .Short_Buffer if err == .EOF || err == .Unexpected_EOF else err
	}
	kept    := copy(z.backing, rest[max(len(rest) - CONTEXT_HISTORY, 0):])
	z.buffer = z.backing[:kept]
	z.window = z.buffer[kept:]
	return nil
}

// Reads one byte; errors as `refill_window`
@(optimization_mode="favor_size")
read_u8 :: proc(z: ^Context) -> (res: byte, err: io.Error) #no_bounds_check {
	if len(z.window) < 1 {
		refill_window(z, 1) or_return
	}
	res      = z.window[0]
	z.window = z.window[1:]
	return
}

/*
Skips over input, seeking the stream when it can

Inputs:
- z: The context
- offset: The bytes to skip

Returns:
- err: `.Short_Buffer` if `offset` is negative or past the input's end, the stream's error, or
  `nil`
*/
@(optimization_mode="favor_size")
skip :: proc(z: ^Context, offset: i64) -> (err: io.Error) #no_bounds_check {
	if offset < 0 {
		return .Short_Buffer
	}
	if i64(len(z.window)) >= offset {
		z.window = z.window[offset:]
		return
	}
	if is_memory_context(z) {
		return .Short_Buffer
	}

	remaining := offset - i64(len(z.window))
	z.window   = z.window[len(z.window):]

	if position, seek_err := io.seek(z.input, remaining, .Current); seek_err == nil {
		z.buffer = z.backing[:0]
		z.window = z.buffer
		if size, size_err := io.size(z.input); size_err == nil && position > size {
			return .Short_Buffer
		}
		return nil
	}

	for remaining > 0 {
		refill_window(z, max(int(min(remaining, i64(len(z.backing) - CONTEXT_HISTORY))), 1)) or_return
		n := min(i64(len(z.window)), remaining)
		z.window   = z.window[n:]
		remaining -= n
	}
	return nil
}

// Reads a `T` like `read_data`, without consuming it
@(optimization_mode="favor_size")
peek_data_at_cursor :: proc(z: ^Context, $T: typeid) -> (res: T, err: io.Error) #no_bounds_check {
	if len(z.window) < size_of(T) {
		refill_window(z, size_of(T)) or_return
	}
	res = intrinsics.unaligned_load(cast(^T)raw_data(z.window))
	return res, nil
}

/*
Reads a `T` `offset` bytes ahead, without consuming anything

Data beyond a stream's read buffer is read with `peek_input_at`, so the stream must seek.

Returns:
- res: The value, unaligned and in native byte order
- err: `.Short_Buffer` for a negative `offset`, the errors of `refill_window`, or `nil`
*/
@(optimization_mode="favor_size")
peek_data_at_offset :: proc(z: ^Context, $T: typeid, #any_int offset: i64) -> (res: T, err: io.Error) #no_bounds_check {
	if offset < 0 {
		return {}, .Short_Buffer
	}
	if i64(len(z.window)) < size_of(T) + offset {
		if !is_memory_context(z) && size_of(T) + offset > i64(len(z.backing) - CONTEXT_HISTORY) {
			peek_input_at(z, ([^]byte)(&res)[:size_of(T)], offset) or_return
			return res, nil
		}
		refill_window(z, int(offset) + size_of(T)) or_return
	}
	res = intrinsics.unaligned_load(cast(^T)raw_data(z.window[offset:]))
	return res, nil
}

/*
Reads a stream's bytes at an offset from the cursor, then seeks back

Inputs:
- z: A stream's context; the stream must seek
- buf: The bytes to fill
- offset: Where to read, counted from the next unread byte

Returns:
- err: `.EOF` or `.Unexpected_EOF` if the stream ends first, the stream's error, or `nil`
*/
@(optimization_mode="favor_size")
peek_input_at :: proc(z: ^Context, buf: []byte, offset: i64) -> (err: io.Error) {
	position := io.seek(z.input, 0, .Current) or_return
	io.seek(z.input, position - i64(len(z.window)) + offset, .Start) or_return
	_, err = io.read_full(z.input, buf)
	_, seek_err := io.seek(z.input, position, .Start)
	return err if err != nil else seek_err
}

/*
Reads the rest of the input into a new array

*Allocates Using Provided Allocator*

Inputs:
- z: The context
- allocator: (default: context.allocator)

Returns:
- data: The bytes read, also on error; the caller deletes it
- err: `.Buffer_Full` past `COMPRESS_OUTPUT_ALLOCATE_MAX` or when allocation fails, `.No_Progress`
  if the stream keeps returning nothing, the stream's error, or `nil`
*/
@(optimization_mode="favor_size")
read_remaining :: proc(z: ^Context, allocator := context.allocator) -> (data: [dynamic]byte, err: io.Error) {
	data.allocator = allocator
	if _, append_err := append(&data, ..z.window); append_err != nil {
		return data, .Buffer_Full
	}
	z.window = z.window[len(z.window):]
	if is_memory_context(z) {
		return data, nil
	}

	stalled := 0
	for {
		start := len(data)
		if start + CONTEXT_WINDOW_SIZE > COMPRESS_OUTPUT_ALLOCATE_MAX || non_zero_resize(&data, start + CONTEXT_WINDOW_SIZE) != nil {
			return data, .Buffer_Full
		}
		n, read_err := io.read(z.input, data[start:])
		non_zero_resize(&data, start + n)
		if read_err == .EOF {
			return data, nil
		}
		if read_err != nil {
			return data, read_err
		}
		if n == 0 {
			stalled += 1
			if stalled > 100 {
				return data, .No_Progress
			}
		} else {
			stalled = 0
		}
	}
}

// Reads a `T` at the cursor or at an offset, without consuming anything
peek_data :: proc{peek_data_at_cursor, peek_data_at_offset}
