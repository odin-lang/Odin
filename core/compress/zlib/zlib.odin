package compress_zlib

/*
	Copyright 2021-2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation, optimization.
		Ginger Bill:     Cosmetic changes.
*/

import "core:compress"
import "core:compress/deflate"

import "core:bytes"

// The `core:compress` error types, under the names this package uses
Error         :: compress.Error
General_Error :: compress.General_Error
ZLIB_Error    :: compress.ZLIB_Error
Deflate_Error :: compress.Deflate_Error

/*
Decompresses a zlib stream or raw Deflate from a `compress.Context` into its `output` array

*Allocates Using Provided Allocator*

Inputs:
- ctx: The context; its `output` is replaced by the decompressed data
- raw: Raw Deflate instead of zlib (default: false)
- expected_output_size: The exact output size, or -1 if unknown (default: -1)
- allocator: For `ctx.output` if it has no allocator yet (default: context.allocator)

Returns:
- err: As `deflate.decompress_zlib_from_context` or `deflate.decompress_raw_from_context`
*/
@(deprecated="Use `deflate.decompress_zlib` or `deflate.decompress_raw` from `core:compress/deflate`")
inflate_from_context :: proc(ctx: ^compress.Context, raw := false, expected_output_size := -1, allocator := context.allocator) -> (err: Error) {
	if raw {
		return deflate.decompress_raw_from_context(ctx, expected_output_size, allocator=allocator)
	}
	return deflate.decompress_zlib_from_context(ctx, expected_output_size, allocator=allocator)
}

/*
Decompresses raw Deflate from a `compress.Context` into its `output` array

*Allocates Using Provided Allocator*

Inputs:
- z: The context; its `output` is replaced by the decompressed data
- expected_output_size: The exact output size, or -1 if unknown (default: -1)
- allocator: For `z.output` if it has no allocator yet (default: context.allocator)

Returns:
- err: As `deflate.decompress_raw_from_context`
*/
@(deprecated="Use `deflate.decompress_raw` from `core:compress/deflate`")
inflate_raw :: proc(z: ^compress.Context, expected_output_size := -1, allocator := context.allocator) -> (err: Error) {
	return deflate.decompress_raw_from_context(z, expected_output_size, allocator=allocator)
}

/*
Decompresses a zlib stream or raw Deflate from a byte slice into a `bytes.Buffer`

*Allocates Using Context's Allocator*

Inputs:
- data: The compressed data
- output: Its buffer is replaced by the decompressed data
- raw: Raw Deflate instead of zlib (default: false)
- expected_output_size: The exact output size, or -1 if unknown (default: -1)

Returns:
- err: As `deflate.decompress_zlib_from_context` or `deflate.decompress_raw_from_context`
*/
@(deprecated="Use `deflate.decompress_zlib` or `deflate.decompress_raw` from `core:compress/deflate`")
inflate_from_byte_array :: proc(data: []u8, output: ^bytes.Buffer, raw := false, expected_output_size := -1) -> (err: Error) {
	data := data
	ctx  := compress.init_context_from_slice(&data, output=&output.buf)
	if raw {
		return deflate.decompress_raw_from_context(&ctx, expected_output_size)
	}
	return deflate.decompress_zlib_from_context(&ctx, expected_output_size)
}

/*
Decompresses raw Deflate from a byte slice into a `bytes.Buffer`

*Allocates Using Context's Allocator*

Inputs:
- data: The compressed data
- output: Its buffer is replaced by the decompressed data
- expected_output_size: The exact output size, or -1 if unknown (default: -1)

Returns:
- err: As `deflate.decompress_raw_from_context`
*/
@(deprecated="Use `deflate.decompress_raw` from `core:compress/deflate`")
inflate_from_byte_array_raw :: proc(data: []u8, output: ^bytes.Buffer, expected_output_size := -1) -> (err: Error) {
	data := data
	ctx  := compress.init_context_from_slice(&data, output=&output.buf)
	return deflate.decompress_raw_from_context(&ctx, expected_output_size)
}

// Decompresses a zlib stream or raw Deflate from a `compress.Context` or a byte slice; deprecated
inflate :: proc{inflate_from_context, inflate_from_byte_array}
