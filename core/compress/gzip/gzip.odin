// Forwards gzip decompression to `core:compress/deflate`.
// Deprecated, folded into `core:compress/deflate`.
package compress_gzip

/*
	Copyright 2021-2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation.

	This package implements support for the GZIP file format v4.3,
	as specified in RFC 1952.

	It is implemented in such a way that it lends itself naturally
	to be the input to a complementary TAR implementation.
*/

import "core:compress"
import "core:compress/deflate"
import "core:os"
import "core:bytes"

// The gzip types of `core:compress/deflate`, under their old names
Magic             :: deflate.Gzip_Magic
Header            :: deflate.Gzip_Header
Header_Flag       :: deflate.Gzip_Header_Flag
Header_Flags      :: deflate.Gzip_Header_Flags
OS                :: deflate.Gzip_OS
OS_Name           :: deflate.GZIP_OS_NAME
Compression       :: deflate.Gzip_Compression
Compression_Flags :: deflate.Gzip_Compression_Flags

// The `core:compress` error types, under their old names
Error     :: compress.Error
E_General :: compress.General_Error
E_GZIP    :: compress.GZIP_Error
E_ZLIB    :: compress.ZLIB_Error
E_Deflate :: compress.Deflate_Error

// The largest size a gzip trailer can record
GZIP_MAX_PAYLOAD_SIZE :: deflate.GZIP_MAX_PAYLOAD_SIZE

// Decompresses a gzip file from a byte slice, a file or a `compress.Context`; deprecated
load :: proc{load_from_bytes, load_from_file, load_from_context}

/*
Decompresses a gzip file read from disk into a `bytes.Buffer`

*Allocates Using Provided Allocator*

Inputs:
- filename: The file's path
- output: Its buffer is replaced by the decompressed data
- expected_output_size: The exact output size, or -1 if unknown (default: -1)
- allocator: For the file's data, and for `output` if it has no allocator yet
  (default: context.allocator)

Returns:
- err: `.File_Not_Found` if the file can't be read, or as `deflate.decompress_gzip_from_bytes`
*/
@(deprecated="Use `os.read_entire_file` and `deflate.decompress_gzip` from `core:compress/deflate`")
load_from_file :: proc(filename: string, output: ^bytes.Buffer, expected_output_size := -1, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator

	file_data, file_err := os.read_entire_file(filename, allocator)
	defer delete(file_data)

	if file_err != nil {
		return E_General.File_Not_Found
	}
	return deflate.decompress_gzip_from_bytes(&output.buf, file_data, expected_output_size, allocator=allocator)
}

/*
Decompresses a gzip file from a byte slice into a `bytes.Buffer`

*Allocates Using Provided Allocator*

Inputs:
- data: The compressed data
- output: Its buffer is replaced by the decompressed data
- known_gzip_size: Ignored (default: -1)
- expected_output_size: The exact output size, or -1 if unknown (default: -1)
- allocator: For `output` if it has no allocator yet (default: context.allocator)

Returns:
- err: As `deflate.decompress_gzip_from_bytes`
*/
@(deprecated="Use `deflate.decompress_gzip` from `core:compress/deflate`")
load_from_bytes :: proc(data: []byte, output: ^bytes.Buffer, known_gzip_size := -1, expected_output_size := -1, allocator := context.allocator) -> (err: Error) {
	return deflate.decompress_gzip_from_bytes(&output.buf, data, expected_output_size, allocator=allocator)
}

/*
Decompresses a gzip file from a `compress.Context` into its `output` array

*Allocates Using Provided Allocator*

Inputs:
- z: The context; its `output` is replaced by the decompressed data
- known_gzip_size: Ignored (default: -1)
- allocator: For `z.output` if it has no allocator yet (default: context.allocator)

Returns:
- err: As `deflate.decompress_gzip_from_context`
*/
@(deprecated="Use `deflate.decompress_gzip` from `core:compress/deflate`")
load_from_context :: proc(z: ^compress.Context, known_gzip_size := -1, allocator := context.allocator) -> (err: Error) {
	return deflate.decompress_gzip_from_context(z, allocator=allocator)
}
