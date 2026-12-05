package compress_deflate

import "core:compress"

// Compresses a byte slice to raw Deflate64, into a slice or a dynamic array
compress_raw64 :: proc{compress_raw64_to_slice, compress_raw64_to_dynamic}

// Returns the most bytes raw Deflate64 output can take for an input size, as `compress_raw_bound`
compress_raw64_bound :: proc(len: int) -> int {
	return compress_raw_bound(len)
}

/*
Compresses a byte slice to raw Deflate64 into a dynamic array

*Allocates Using Provided Allocator*

Inputs:
- output: Replaced by the compressed data; emptied on error
- input: The data to compress
- level: (default: .Default)
- options: Caps the output size and working memory, and reports progress (default: {})
- allocator: For the compressor's state, and for `output` if it has no allocator yet
  (default: context.allocator)

Returns:
- err: As `compress_raw_to_dynamic`
*/
compress_raw64_to_dynamic :: proc(output: ^[dynamic]u8, input: []u8, level := Deflate_Level.Default, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator
	return deflate_to_dynamic(output, input, level, options, compress_raw64_bound(len(input)), compress_raw64_to_slice)
}

/*
Compresses a byte slice to raw Deflate64 into a slice

An `output` of at least `compress_raw64_bound(len(input))` bytes always fits. A shorter one is
filled through a scratch block allocated with `context.allocator`.

Inputs:
- s: The compressor's state; see `Deflate64`
- output: The buffer to compress into; `options.max_output_size` can shorten it
- input: The data to compress
- level: (default: .Default)
- options: Caps the output size and working memory, and reports progress (default: {})

Returns:
- written: The compressed size
- err: As `compress_raw_to_slice`
*/
compress_raw64_to_slice :: proc(s: ^Deflate64, output, input: []u8, level := Deflate_Level.Default, options: compress.Options = {}) -> (written: int, err: Error) {
	output := output
	output  = deflate_check_arguments(s, output, compress_raw64_bound(len(input)), options) or_return
	q := output

	s.bit_buffer = 0
	s.bit_count  = 0
	deflate_compress(s, output, &q, input, level, options) or_return
	return deflate_finish_slice(output, q, input, options)
}
