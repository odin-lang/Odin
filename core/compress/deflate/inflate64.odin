package compress_deflate

import "core:compress"
import "core:io"

// Decompresses raw Deflate64 from a `compress.Context` or a byte slice into memory
decompress_raw64 :: proc{decompress_raw64_from_context, decompress_raw64_from_bytes}

/*
Decompresses raw Deflate64 from a `compress.Context` into its `output` array

*Allocates Using Provided Allocator*

Inputs:
- z: The context; its `output` is replaced by the decompressed data, and its input is left just
  past the stream
- expected_output_size: The exact output size, or -1 if unknown (default: -1)
- options: Caps the output size, and reports progress (default: {})
- allocator: For `z.output` if it has no allocator yet (default: context.allocator)

Returns:
- err: As `decompress_raw_from_context`
*/
decompress_raw64_from_context :: proc(z: ^compress.Context, expected_output_size := -1, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator
	p: Inflate_Progress
	inflate_progress_init(&p, z, expected_output_size, options) or_return
	output := inflate_to_buffer(z, expected_output_size, &p, D64 = true) or_return
	if expected := compress.declared_size(expected_output_size); expected >= 0 && len(output) != expected {
		return General_Error.Size_Mismatch
	}
	return inflate_progress_step(&p, p.bytes_in, i64(len(output)))
}

/*
Decompresses raw Deflate64 from a byte slice into a dynamic array

*Allocates Using Provided Allocator*

Inputs:
- output: Replaced by the decompressed data
- input: The compressed data
- expected_output_size: The exact output size, or -1 if unknown (default: -1)
- options: Caps the output size, and reports progress (default: {})
- allocator: For `output` if it has no allocator yet (default: context.allocator)

Returns:
- err: As `decompress_raw_from_context`
*/
decompress_raw64_from_bytes :: proc(output: ^[dynamic]u8, input: []u8, expected_output_size := -1, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	input := input
	ctx   := compress.init_context_from_slice(&input, output=output)
	return decompress_raw64_from_context(&ctx, expected_output_size, options, allocator)
}

/*
Decompresses raw Deflate64 from a `compress.Context` to an `io.Writer`

*Allocates Using Provided Allocator*

Inputs:
- w: Where the output goes
- z: The context; its input is left just past the stream
- expected_output_size: The exact output size, or -1 if unknown (default: -1)
- options: Caps the output size and working memory, and reports progress (default: {})
- allocator: For the window, sized as for `decompress_raw_to_writer` with a 64 KiB history
  (default: context.allocator)

Returns:
- err: As `decompress_raw_to_writer`
*/
decompress_raw64_to_writer :: proc(w: io.Writer, z: ^compress.Context, expected_output_size := -1, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	return inflate_stream_to_writer(w, z, .Raw64, expected_output_size, options, allocator)
}
