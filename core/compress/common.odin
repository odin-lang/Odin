/*
Types and input handling shared by the compression packages below `core:compress`.

- `Options` caps a call's output size and working memory, and carries a progress callback
- `Error` unites every codec's errors; `General_Error` holds the ones they share
- `Context` reads a codec's input from a byte slice or an `io.Stream`
- `which` detects a stream's format from its first bytes

The codecs are their own packages: `deflate` (with gzip and zlib), `bzip2`, `lz4`, `lzma` (with
lzip), `xz`, `ppmd`, `pkzip-legacy`, `shoco` and `filters`.
*/
package compress

import "base:runtime"
import "core:io"

/*
	Copyright 2021-2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation, optimization.

	These settings bound how much compression algorithms will allocate for their output buffer.

	`COMPRESS_OUTPUT_ALLOCATE_MAX` bounds the maximum a buffer will grow to as needed.

	`COMPRESS_INITIAL_RESERVATION` bounds what we'll pre-allocate up front. If you pass the payload size,
	we reserve up to that size. If you don't, but the input size is known, we reserve up to
	`COMPRESS_INITIAL_RESERVATION_RATIO` times the input size, otherwise 64 KiB. The reservation never
	exceeds what the input could decompress to.

	When streaming the output to an `io.Writer` or through a reader, no output buffer is allocated,
	so these don't apply. Instead, `COMPRESS_MEMORY_MAX` bounds the working memory a decoder may
	allocate, such as its history window.

	These defaults are deliberately conservative: a hostile payload can't make us allocate far
	ahead of the data it actually produces. All of them can be tuned at compile time with `-define`.

	`Options` overrides them at runtime, per call. A zero field means the default:
	- `max_output_size` caps the output size. In memory, zero means `COMPRESS_OUTPUT_ALLOCATE_MAX`.
	  When streaming, zero means no limit.
	- `max_memory` caps the working memory: a streaming decoder's history window, and a model such as
	  PPMd's in memory mode too. Zero means `COMPRESS_MEMORY_MAX`.
	- `chunk_size` is how much a streaming decoder produces per step, on top of its history window,
	  or how much a stream writer buffers.
	- `buffer` lets a streaming decoder or writer use the caller's memory instead of allocating it.
	- `progress` is called with `progress_data` as the work goes on: once per chunk when streaming,
	  and about every `progress_interval` bytes in memory, where zero means `PROGRESS_INTERVAL_DEFAULT`.
	  Returning `true` cancels the call, which then returns `.Canceled`.

	The caller still has the final say. Pass in a dynamic array that's already reserved, and if
	its capacity exceeds what we'd reserve, we use it as is and only grow it once the output
	outgrows it. Reserve the full expected size up front and the buffer never needs to regrow
	or be copied, which wins back the throughput the conservative defaults give up, at whatever
	memory cost you're willing to bear.

	For reference, the largest payload size of a GZIP file is 4 GiB.

*/
when size_of(uintptr) == 8 {

	// For 64-bit platforms, we set the default max buffer size to 4 GiB,
	// which is GZIP and PKZIP's max payload size.
	COMPRESS_OUTPUT_ALLOCATE_MAX :: int(#config(COMPRESS_OUTPUT_ALLOCATE_MAX, 1 << 32))
} else {

	// For 32-bit platforms, we set the default max buffer size to 512 MiB.
	COMPRESS_OUTPUT_ALLOCATE_MAX :: int(#config(COMPRESS_OUTPUT_ALLOCATE_MAX, 1 << 29))
}

// The output reserved up front when neither the output nor the input size is known
COMPRESS_RESERVE_DEFAULT           :: 64 * 1024
// The most output reserved up front; `-define` to change it
COMPRESS_INITIAL_RESERVATION       :: int(#config(COMPRESS_INITIAL_RESERVATION, 16 * 1024 * 1024))
// With only the input size known, the output reserved up front is this many times that size, 1 to 4
COMPRESS_INITIAL_RESERVATION_RATIO :: int(#config(COMPRESS_INITIAL_RESERVATION_RATIO, 4))
// The least an output buffer grows by
COMPRESS_GROWTH_MIN                :: 4 * 1024
// An output buffer doubles until this size, then grows by a quarter, but at least this much
COMPRESS_GROWTH_STEP               :: 16 * 1024 * 1024
#assert(COMPRESS_INITIAL_RESERVATION_RATIO >= 1 && COMPRESS_INITIAL_RESERVATION_RATIO <= 4)

// The default cap on a decoder's working memory; `-define` to change it
COMPRESS_MEMORY_MAX :: int(#config(COMPRESS_MEMORY_MAX, COMPRESS_OUTPUT_ALLOCATE_MAX))

// Per-call limits and progress reporting; a zero field means the default
Options :: struct {
	max_output_size:   int,            // In memory 0 means `COMPRESS_OUTPUT_ALLOCATE_MAX`; a reader's 0 means no limit; writers ignore it
	max_memory:        int,            // Working memory: history window, PPMd model; 0 means `COMPRESS_MEMORY_MAX`
	chunk_size:        int,            // Output a streaming decoder produces per step, or a writer buffers
	buffer:            []u8,           // Caller's memory for a streaming decoder or writer to use instead
	progress:          Progress_Proc,  // Called as the work goes on; returning `true` cancels
	progress_data:     rawptr,         // Passed to `progress`
	progress_interval: int,            // Bytes between in-memory progress calls; 0 means `PROGRESS_INTERVAL_DEFAULT`
}

// A compressed stream's format, as `which` detects it
Stream_Format :: enum u8 {
	Unknown,
	Gzip,
	Zlib,
	BZip2,
	LZ4_Frame,
	XZ,
	LZMA_Alone,  // A `.lzma` file
	Lzip,
}

// A `.lzma` header's size: properties byte, dictionary size and uncompressed size
LZMA_ALONE_HEADER_SIZE    :: 13
// The largest valid `.lzma` properties byte, `(pb * 5 + lp) * 9 + lc`
LZMA_ALONE_PROPERTIES_MAX :: (4 * 5 + 4) * 9 + 8
// `which` takes a known `.lzma` uncompressed size from 256 GiB up as not `.lzma`, as xz does
LZMA_ALONE_UNPACKED_MAX   :: u64(1) << 38
// The smallest `.lzma` dictionary size `which` accepts
LZMA_ALONE_DICTIONARY_MIN :: u32(1) << 12

// What a `Progress_Proc` is told; -1 means unknown, and outside an archive `member_index`,
// `member_count` and `archive_total_in` are -1
Progress :: struct {
	bytes_in, bytes_out:          i64,     // Read and written so far
	total_in, total_out:          i64,     // The totals expected
	member:                       string,  // The member's path
	member_index:                 int,
	member_count:                 int,
	archive_in, archive_total_in: i64,     // The archive read so far, and its size
}

// Called with progress and `Options.progress_data`; returning `true` cancels with `.Canceled`
Progress_Proc :: #type proc(progress: Progress, user_data: rawptr) -> (cancel: bool)

// The default bytes between in-memory progress calls
PROGRESS_INTERVAL_DEFAULT :: 1 << 20

// The most output each method can produce per input byte, bounding output reservations
DEFLATE_EXPANSION_MAX   :: 1032
DEFLATE64_EXPANSION_MAX :: 29128
LZ4_EXPANSION_MAX       :: 255
BZIP2_EXPANSION_MAX     :: 2_331_000
SHRINK_EXPANSION_MAX    :: 8192
REDUCE_EXPANSION_MAX    :: 512
IMPLODE_EXPANSION_MAX   :: 256
LZMA_EXPANSION_MAX      :: 7168

// Any error a compression package returns
Error :: union #shared_nil {
	General_Error,
	Deflate_Error,
	ZLIB_Error,
	GZIP_Error,
	LZ4_Error,
	BZip2_Error,
	PKZIP_Legacy_Error,
	LZMA_Error,
	PPMd_Error,
	BCJ2_Error,
	XZ_Error,
	LZIP_Error,
	io.Error,
	runtime.Allocator_Error,
}

// Errors any codec can return
General_Error :: enum {
	None = 0,
	File_Not_Found,
	Cannot_Open_File,
	File_Too_Short,
	Stream_Too_Short,            // The input ended early
	Output_Too_Short,            // The output would exceed `max_output_size` or the caller's slice
	Size_Mismatch,               // The output's size differs from the one expected or declared
	Unknown_Compression_Method,  // An unknown method in a header, or an invalid shoco model
	Checksum_Failed,
	Incompatible_Options,        // An argument or `Options` field is out of range, or they conflict
	Unimplemented,
	Canceled,                    // The progress callback returned `true`

	// Memory errors

	Allocation_Failed,
	Memory_Limit_Exceeded,       // The working memory would exceed `max_memory`, or `buffer` is too small
}

// gzip's errors
GZIP_Error :: enum {
	None = 0,
	Invalid_GZIP_Signature,
	Reserved_Flag_Set,
	Invalid_Extra_Data,
	Original_Name_Too_Long,
	Comment_Too_Long,
	Header_CRC_Invalid,
	Payload_Length_Invalid,
	Payload_CRC_Invalid,
}

// LZ4's errors
LZ4_Error :: enum {
	None = 0,
	Invalid_Magic,
	Unsupported_Version,
	Reserved_Bit_Set,
	Invalid_Block_Max_Size,
	Header_Checksum_Failed,
	Block_Checksum_Failed,
	Content_Checksum_Failed,
	Block_Too_Large,
	Dictionary_Required,      // The frame names a dictionary and none was given
	Invalid_Offset,
	Offset_Out_Of_Range,
	Literal_Overrun,
	Input_Too_Large,          // The input is too large to compress
}

// bzip2's errors
BZip2_Error :: enum {
	None = 0,
	Invalid_Magic,
	Invalid_Block_Magic,
	Invalid_Original_Pointer,
	No_Symbols_In_Use,
	Invalid_Group_Count,
	Invalid_Selector_Count,
	Invalid_Selector,
	Invalid_Code_Length,
	Invalid_Huffman_Code,
	Selectors_Exhausted,
	Run_Too_Long,
	Block_Too_Large,
	Block_Checksum_Failed,
	Stream_Checksum_Failed,
	Input_Too_Large,           // The input is too large to compress
}

// LZMA's and LZMA2's errors
LZMA_Error :: enum {
	None = 0,
	Invalid_Properties,
	Invalid_Header,
	Corrupt_Range_Coder,
	Invalid_Distance,
	Invalid_Chunk,
	Input_Too_Large,      // The input is too large to compress
}

// The errors of PKZIP's Shrink, Reduce and Implode
PKZIP_Legacy_Error :: enum {
	None = 0,
	Invalid_First_Code,
	Invalid_Control_Code,
	Code_Size_Too_Large,
	Invalid_Code,
	Invalid_Follower_Set,
	Invalid_Follower_Index,
	Invalid_Tree,
}

// PPMd's errors
PPMd_Error :: enum {
	None = 0,
	Invalid_Properties,
	Corrupt_Data,
	Unsupported_Restore_Method,
}

// The BCJ2 filter's errors
BCJ2_Error :: enum {
	None = 0,
	Corrupt_Data,
}

// xz's errors
XZ_Error :: enum {
	None = 0,
	Invalid_Magic,
	Header_Checksum_Failed,
	Reserved_Bit_Set,
	Unsupported_Filter,
	Invalid_Filter_Chain,
	Invalid_Block_Header,
	Invalid_Padding,
	Block_Checksum_Failed,
	Invalid_Index,
	Index_Mismatch,
	Footer_Mismatch,
	Data_After_End,          // Neither padding nor another stream follows a stream
	Input_Too_Large,         // The input or its index is too large for xz's sizes
}

// lzip's errors
LZIP_Error :: enum {
	None = 0,
	Invalid_Magic,
	Unsupported_Version,
	Invalid_Dictionary_Size,
	Invalid_Marker,           // A flush marker where lzip allows only the end-of-stream one
	Empty_Member,             // An empty member in a file with more than one
	Data_CRC_Invalid,
	Data_Size_Invalid,
	Member_Size_Invalid,
}

// zlib's errors
ZLIB_Error :: enum {
	None = 0,
	Unsupported_Window_Size,
	FDICT_Unsupported,
	Code_Buffer_Malformed,
}

// Deflate's errors
Deflate_Error :: enum {
	None = 0,
	Huffman_Bad_Sizes,
	Huffman_Bad_Code_Lengths,
	Bad_Distance,
	Bad_Huffman_Code,
	Len_Nlen_Mismatch,
	BType_3,
}