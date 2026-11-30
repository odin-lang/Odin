// An implementation of the .xz file format
//
// Reads and writes `.xz` files, also stored in zip as method 95: LZMA2 behind up to three filters
// (Delta and the branch converters from `core:compress/filters`), with an optional CRC32, CRC64 or
// SHA-256 check. Concatenated streams and stream padding decode as one, and checks of other types
// are skipped unverified. `read_index`, `find_block` and `decompress_block` seek through a file's
// index and decode single blocks.
package compress_xz

import "base:runtime"
import "core:compress"
import "core:compress/filters"
import "core:compress/lzma"
import "core:crypto/sha2"
import "core:io"

/*
	Copyright 2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation.

	Format: The .xz File Format 1.2.1 (2024-04-08), by Lasse Collin and Igor Pavlov,
	        placed in the public domain: https://tukaani.org/xz/xz-file-format.txt

	The LZMA SDK's C/XzDec.c and C/XzEnc.c, by Igor Pavlov, served as references:
		https://www.7-zip.org/sdk.html

	Many thanks to Lasse Collin and Igor Pavlov for the .xz format.
*/

// The errors xz returns, from `core:compress`
Error         :: compress.Error
General_Error :: compress.General_Error
XZ_Error      :: compress.XZ_Error

// Sizes and limits of the .xz format
HEADER_SIZE           :: 12                   // Stream header
FOOTER_SIZE           :: 12                   // Stream footer
BLOCK_HEADER_SIZE_MAX :: 1024
FILTERS_MAX           :: 4                    // Per block, LZMA2 included
VLI_BYTES_MAX         :: 9                    // The longest variable-length integer
VLI_MAX               :: u64(max(i64))        // The largest variable-length integer
INDEX_SIZE_MAX        :: u64(1) << 34         // The largest index a footer can point back over
UNPADDED_SIZE_MIN     :: 5                    // A block's header, data and check, without padding
UNPADDED_SIZE_MAX     :: VLI_MAX &~ 3
BLOCK_SIZE_MIN        :: 1 << 20              // The least default block size of the encoders
INDEX_RECORD_MAX      :: 2 * VLI_BYTES_MAX    // The longest index record

// The magic bytes that start a stream
@(rodata)
HEADER_MAGIC := [6]u8{0xFD, '7', 'z', 'X', 'Z', 0x00}

// The magic bytes that end a stream
@(rodata)
FOOTER_MAGIC := [2]u8{'Y', 'Z'}

// The size in bytes of each check type, by its ID
@(rodata)
CHECK_SIZES := [16]int{0, 4, 4, 4, 8, 8, 8, 16, 16, 16, 32, 32, 32, 64, 64, 64}

// The integrity check stored after each block's data; the decoders skip other check IDs unverified
Check :: enum u8 {
	None   = 0x00,
	CRC32  = 0x01,
	CRC64  = 0x04,
	SHA256 = 0x0A,
}

// A filter's ID in a block header
Filter_ID :: enum u64 {
	Delta     = 0x03,
	X86       = 0x04,
	PowerPC   = 0x05,
	IA64      = 0x06,
	ARM       = 0x07,
	ARM_Thumb = 0x08,
	SPARC     = 0x09,
	ARM64     = 0x0A,
	RISCV     = 0x0B,
	LZMA2     = 0x21,
}

// A filter the encoders run before LZMA2: Delta or a branch converter
Filter :: struct {
	id:             Filter_ID, // Not `.LZMA2`, which always comes last
	start_offset:   u32,       // A branch converter's start offset, see `filters.BRANCH_ALIGNMENT`
	delta_distance: int,       // The Delta filter's distance, 1 to 256
}

// A compression level, from `core:compress/lzma`
Level :: lzma.Level

// Encoder settings; a zero field means the default
Options :: struct {
	lzma2:        lzma.Options,            // A zero `dict_size` means the level's settings
	check:        Maybe(Check),            // nil means `.CRC64`
	block_size:   int,                     // 0: 3 times the dictionary, at least 1 MiB; < 0: one block
	filters:      [FILTERS_MAX - 1]Filter, // Run in order before LZMA2
	filter_count: int,                     // How many of `filters` are used
}

// A decoder option
Decode_Flag :: enum u8 {
	Ignore_Check, // Don't verify the blocks' checks; headers and index are still verified
}

// Decoder options
Decode_Flags :: bit_set[Decode_Flag; u8]

// A block's place in a file, as `read_index` finds it
Block_Info :: struct {
	stream:              int, // Its stream's position in `Index.streams`
	compressed_offset:   i64, // Where its block header starts in the file
	uncompressed_offset: i64,
	unpadded_size:       i64, // Block header, compressed data and check, without padding
	uncompressed_size:   i64,
}

// A stream's place in a file, as `read_index` finds it
Stream_Info :: struct {
	check_id:            u8,  // Its `Check` type, which may be one this package doesn't know
	compressed_offset:   i64, // Where its stream header starts in the file
	compressed_size:     i64, // Header to footer, without the stream padding after it
	uncompressed_offset: i64,
	uncompressed_size:   i64,
	padding:             i64, // The stream padding after it
	first_block:         int, // Its first block's position in `Index.blocks`
	block_count:         int,
}

// A file's streams and blocks, from `read_index`; free it with `index_destroy`
Index :: struct {
	streams:           [dynamic]Stream_Info,
	blocks:            [dynamic]Block_Info,
	compressed_size:   i64,                  // The file's size
	uncompressed_size: i64,
}

// Decodes a .xz file as it is read; set it up with `reader_init`
Reader :: struct {
	z:                ^compress.Context,
	flags:            Decode_Flags,
	options:          compress.Options,
	allocator:        runtime.Allocator,
	size:             int,
	total_in:         i64,
	consumed:         i64,
	produced:         i64,
	done:             bool,
	err:              Error,

	check_id:         u8,
	stream_flags:     [2]u8,
	records:          u64,
	unpadded_sum:     u64,
	uncompressed_sum: u64,
	index_hash:       sha2.Context_256,

	in_block:         bool,
	lzma:             lzma.Reader,
	chain:            [FILTERS_MAX - 1]filters.Reader,
	chain_count:      int,
	header_size:      int,
	compressed:       u64,
	uncompressed:     u64,
	has_compressed:   bool,
	has_uncompressed: bool,
	block_out:        u64,
	crc32:            u32,
	crc64:            u64,
	sha256:           sha2.Context_256,

	bounded:          bool,
	block_view:       bool,
	block_z:          compress.Context,
	block_data:       []u8,
	block_left:       u64,
	block_eof:        bool,
	block_backing:    []u8,
}

// Encodes what is written to it as a .xz file; set it up with `writer_init`
Writer :: struct {
	w:           io.Writer,
	opts:        Options,
	options:     compress.Options,
	allocator:   runtime.Allocator,
	check:       Check,
	props:       lzma.Properties,
	lzma:        lzma.Writer,
	chain:       [FILTERS_MAX - 1]filters.Writer,
	chain_count: int,
	open:        bool,
	in_block:    bool,
	block_in:    u64,
	block_start: i64,
	header_size: int,
	records:     [dynamic][2]u64,
	total_in:    i64,
	total_out:   i64,
	next_report: i64,
	crc32:       u32,
	crc64:       u64,
	sha256:      sha2.Context_256,
	err:         Error,
	finished:    bool,
}

@(private)
INDEX_SCAN_CHUNK :: 4096

@(private)
Index_Source :: struct {
	bytes:     []u8,
	stream:    io.Stream,
	is_stream: bool,
	size:      i64,
	buffer:    [dynamic]u8,
}

@(private)
Index_Location :: struct {
	offset: i64,
	size:   i64,
	padded: i64,
}

@(private)
Index_Summary :: struct {
	count:        u64,
	padded:       i64,
	uncompressed: i64,
}

@(private)
Block_Filter :: struct {
	id:     Filter_ID,
	branch: filters.Branch_State,
	delta:  filters.Delta_State,
}

@(private)
Encode_Progress :: struct {
	options:  compress.Options,
	base_in:  i64,
	base_out: i64,
	total_in: i64,
	mark:     i64,
}

@(private)
_check_options :: proc "contextless" (options: compress.Options) -> (err: Error) {
	if options.max_output_size < 0 || options.max_memory < 0 || options.chunk_size < 0 || options.progress_interval < 0 {
		return General_Error.Incompatible_Options
	}
	return nil
}
