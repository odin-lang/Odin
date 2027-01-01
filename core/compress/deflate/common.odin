/*
Deflate compression and decompression, following RFC 1950 (zlib), RFC 1951 (DEFLATE) and
RFC 1952 (gzip), plus raw Deflate64.

- `compress_raw`, `compress_zlib`, `compress_gzip` and `compress_raw64` compress a byte slice into
  a slice or a dynamic array; `Deflate_Level` trades speed for size
- `writer_init` sets up a `Writer` that compresses to an `io.Writer` as data is written
- `decompress_raw`, `decompress_zlib`, `decompress_gzip` and `decompress_raw64` decompress into
  memory; the `_to_writer` procs stream the output to an `io.Writer` instead
- `reader_init` sets up a `Reader` that decompresses as it is read
- A gzip file's members are decompressed one after another
- `compress.Options` caps the output size and working memory, and reports progress

This is a hardened, extended, and optimized port of Micha Mettke's `sinfl.h` + `sdefl.h`,
which we based this work on, with thanks.

We also incorporate some additional speedups from [zlib-ng](https://github.com/zlib-ng/zlib-ng).
Its license is the same as Odin's: ZLib, and can be found in this package as `LICENSE-zlib-ng.md`.
*/
package compress_deflate

/*
	Copyright 2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation, optimization.

		Thanks to Micha Mettke (vurtun), and the zlib-ng contributors.
*/

import "base:intrinsics"
import "base:runtime"
import "core:compress"
import "core:io"

// `SMALL_INPUT_OPTIMIZATION` improves compression on inputs smaller than about 1kiB,
// at the cost of compression speed, especially on Apple silicon, so it's not enabled by default.
SMALL_INPUT_OPTIMIZATION :: #config(SMALL_INPUT_OPTIMIZATION, false)

// The `core:compress` error types, under the names this package uses
Error         :: compress.Error
General_Error :: compress.General_Error
Deflate_Error :: compress.Deflate_Error
ZLIB_Error    :: compress.ZLIB_Error
GZIP_Error    :: compress.GZIP_Error

// The largest stored block's payload
DEFLATE_RAW_BLOCK_SIZE :: 65535
// The most input bytes one compressed block covers
DEFLATE_BLOCK_MAX      :: DEFLATE_RAW_BLOCK_SIZE
// The largest input size `compress_raw_bound` accepts
DEFLATE_INPUT_MAX      :: max(int) - (max(int) >> 8)
// The in-memory compressors move their window forward once their position reaches this
DEFLATE_SLIDE_SIZE     :: 1 << 30
// The input past a block's end a `Writer` waits for before compressing the block, unless flushed
DEFLATE_LOOKAHEAD      :: DEFLATE_MATCH_MIN + 1
// The input a `Writer` buffers on top of its history when `Options.chunk_size` is zero
DEFLATE_CHUNK_SIZE     :: 256 * 1024

// Deflate's farthest match distance, and the history window it implies
DEFLATE_DISTANCE_MAX     :: 1 << 15
DEFLATE_WINDOW_SIZE      :: DEFLATE_DISTANCE_MAX
DEFLATE_WINDOW_MASK      :: DEFLATE_WINDOW_SIZE - 1

// The match finder's hash table, and how far its 16-bit positions shift back once they
// reach `DEFLATE_HASH_SLIDE_AT` past the hash base
DEFLATE_HASH_BITS        :: 15
DEFLATE_HASH_SIZE        :: 1 << DEFLATE_HASH_BITS
DEFLATE_HASH_MASK        :: DEFLATE_HASH_SIZE - 1
DEFLATE_HASH_SLIDE       :: 32000
DEFLATE_HASH_SLIDE_AT    :: DEFLATE_WINDOW_SIZE - 1 + DEFLATE_HASH_SLIDE

// The shortest match the hash match finder takes, and the shortest `.Level_10` takes
DEFLATE_MATCH_MIN          :: 4
DEFLATE_MATCH3_MIN         :: 3
DEFLATE_FILTERED_MATCH_MIN :: 6
// The most literal runs and matches one block can hold
DEFLATE_SEQUENCE_SIZE    :: 2 * DEFLATE_BLOCK_MAX / (DEFLATE_MATCH3_MIN + 1) + 3

// `.Level_10`'s 3-byte match finder: its hash table, the farthest match it takes, and the
// bits a 3-byte match must save over its literals
DEFLATE_HASH3_BITS       :: 12
DEFLATE_HASH3_SIZE       :: 1 << DEFLATE_HASH3_BITS
DEFLATE_MATCH3_DISTANCE  :: 4096
DEFLATE_MATCH3_MARGIN    :: 2

// The most pieces `.Level_10` considers splitting a block into
DEFLATE_SPLIT_SEGMENTS   :: 16

// Deflate64's distances, window, match lengths and match finder; lengths above
// `DEFLATE64_LONG_MATCH` take the 16-extra-bit length code
DEFLATE64_DISTANCE_MAX   :: 1 << 16
DEFLATE64_WINDOW_SIZE    :: DEFLATE64_DISTANCE_MAX
DEFLATE64_WINDOW_MASK    :: DEFLATE64_WINDOW_SIZE - 1
DEFLATE64_MATCH_MAX      :: 65538
DEFLATE64_LONG_MATCH     :: 258
DEFLATE64_DISTANCE_LIMIT :: DEFLATE64_DISTANCE_MAX + 1
DEFLATE64_HASH_BITS      :: 16
DEFLATE64_HASH_SIZE      :: 1 << DEFLATE64_HASH_BITS
DEFLATE64_HASH_SLIDE     :: 1 << 30
DEFLATE64_HASH_SLIDE_AT  :: DEFLATE64_WINDOW_SIZE - 1 + DEFLATE64_HASH_SLIDE

// The sizes of the literal/length, distance and code length alphabets
DEFLATE_LITERAL_SYMBOLS  :: 288
DEFLATE_DISTANCE_SYMBOLS :: 32
DEFLATE_PRECODE_SYMBOLS  :: 19

// A compression level; out of range values are clamped
Deflate_Level :: enum i32 {
	Stored  = 0,   // Stored blocks only
	Level_1 = 1,   // Greedy, one hash candidate per position
	Level_2 = 2,
	Level_3 = 3,
	Level_4 = 4,
	Level_5 = 5,
	Level_6 = 6,   // The first lazy matching level
	Level_7 = 7,
	Level_8 = 8,
	Level_9  = 9,
	Level_10 = 10, // Adds 3-byte matches and splits blocks
	Fastest  = Level_1,
	Default  = Level_6,
	Best     = Level_10,
}

// The lowest level that tries a match at the next position before taking one
DEFLATE_LEVEL_LAZY :: Deflate_Level.Level_6

// Tunes LZ77 matching and Huffman coding for specific data shapes; ignored when `level` is `.Stored`
Strategy :: enum u8 {
	Default,      // General-purpose data
	Filtered,     // Predicted/filtered data (e.g. PNG scanlines): only matches of length 6 or more
	Huffman_Only, // Entropy coding only, no string matching; fast for skewed or already-filtered data
	RLE,          // Distance-1 runs only (length 3+); fast for flat runs, sprites, and UI images
	Fixed,        // Fixed Huffman codes only, no dynamic trees; skips tree headers on small blocks
}

OPTIMAL_DEFAULT_ITERATIONS :: 15
OPTIMAL_DEFAULT_MAX_SPLITS :: 31

Optimal_Options :: struct {
	iterations:       int,
	max_block_splits: int,
}

// How often each symbol occurs in a block
Deflate_Frequency :: struct {
	literal:  [DEFLATE_LITERAL_SYMBOLS]u32,
	distance: [DEFLATE_DISTANCE_SYMBOLS]u32,
}
// Each symbol's Huffman code, bit-reversed for output
Deflate_Code_Words :: struct {
	literal:  [DEFLATE_LITERAL_SYMBOLS]u32,
	distance: [DEFLATE_DISTANCE_SYMBOLS]u32,
}
// Each symbol's Huffman code length, 0 if unused
Deflate_Lengths :: struct {
	literal:  [DEFLATE_LITERAL_SYMBOLS]u8,
	distance: [DEFLATE_DISTANCE_SYMBOLS]u8,
}
// A block's Huffman codes
Deflate_Codes :: struct {
	words:   Deflate_Code_Words,
	lengths: Deflate_Lengths,
}
// A literal run, with its start position in `distance`, or a match, with its distance negated
Deflate_Sequence :: struct {
	distance, length: i32,
}

// The Deflate slice compressors' state; it's ~400kiB: allocate it with `new` rather than on the stack.
Deflate :: struct {
	bit_buffer:    u64,
	bit_count:     i32,
	position:      i32,
	hash_base:     i32,
	last_distance: i32,
	hash_head:     [DEFLATE_HASH_SIZE]u16,
	hash_chain:    [DEFLATE_WINDOW_SIZE]u16,

	sequence_count: i32,
	sequences:      [DEFLATE_SEQUENCE_SIZE]Deflate_Sequence,
	frequencies:    Deflate_Frequency,
	codes:          Deflate_Codes,
	hash3_head:     [DEFLATE_HASH3_SIZE]u16,
}

// The Deflate64 slice compressor's state; it's ~800kiB: allocate it with `new` rather than on the stack.
Deflate64 :: struct {
	bit_buffer:    u64,
	bit_count:     i32,
	position:      i32,
	hash_base:     i32,
	last_distance: i32,
	hash_head:     [DEFLATE64_HASH_SIZE]u32,
	hash_chain:    [DEFLATE64_WINDOW_SIZE]u32,

	sequence_count: i32,
	sequences:      [DEFLATE_SEQUENCE_SIZE]Deflate_Sequence,
	frequencies:    Deflate_Frequency,
	codes:          Deflate_Codes,
	hash3_head:     [DEFLATE_HASH3_SIZE]u32,
}

// The match finder's empty hash entry
DEFLATE_NO_POSITION              :: -1
// Deflate's longest match
DEFLATE_MATCH_MAX                :: 258
// From `.Level_9`, a match this long cuts the lazy search's chain to a quarter
DEFLATE_GOOD_MATCH               :: 32
// The longest code length Deflate allows
DEFLATE_CODE_LENGTH_MAX          :: 15
// The Huffman builder packs a symbol in the low `DEFLATE_SYMBOL_BITS` bits, a count above them
DEFLATE_SYMBOL_BITS              :: u32(10)
DEFLATE_SYMBOL_MASK              :: (u32(1) << DEFLATE_SYMBOL_BITS) - u32(1)
// The longest code lengths the compressor gives each alphabet
DEFLATE_LITERAL_MAX_CODE_LENGTH  :: 14
DEFLATE_DISTANCE_MAX_CODE_LENGTH :: 15
DEFLATE_PRECODE_MAX_CODE_LENGTH  :: 7
// The end-of-block symbol
DEFLATE_END_OF_BLOCK             :: 256

// The buckets the Huffman builder's counting sort uses for the largest alphabet
DEFLATE_COUNT_MAX :: ((DEFLATE_LITERAL_SYMBOLS + 3) / 4 + 3) &~ 3

// What a dynamic block's header sends
Deflate_Symbol_Count :: struct {
	items:     i32, // Entries in the run-length coded code lengths
	literals:  i32, // Literal/length code lengths, HLIT + 257
	distances: i32, // Distance code lengths, HDIST + 1
}

// A match's length and distance symbols
Deflate_Match_Codes :: struct {
	length_slot, length_code:      i32, // Length symbol minus 257, and the symbol
	distance_code, distance_extra: i32, // Distance symbol, and its extra bits
}

// A compressed block's type
Deflate_Block_Type :: enum {
	Stored,
	Dynamic,
	Fixed,
}

// A match the match finder found
Deflate_Match :: struct {
	distance: i32,
	length:   i32,
}

// The stream a `Writer` writes or a `Reader` reads: raw Deflate, zlib, gzip or raw Deflate64
Format :: enum u8 {Raw, Zlib, Gzip, Raw64}

// Compresses to an `io.Writer` as data comes in; set one up with `writer_init`
Writer :: struct {
	w:           io.Writer,
	state:       ^Deflate,
	state64:     ^Deflate64,
	window:      []u8,              // Input, with the history before it
	out:         []u8,              // Compressed output not yet written
	filled:      int,               // Bytes used in `window`
	out_len:     int,               // Bytes used in `out`
	total:       i64,               // Input bytes taken
	flushed:     i64,               // Output bytes written
	digest:      u32,               // The zlib or gzip checksum so far
	err:         Error,             // The first error, returned by every later call
	allocator:   runtime.Allocator,
	options:     compress.Options,
	level:       Deflate_Level,
	format:      Format,
	strategy:    Strategy,
	finished:    bool,
	owns_window: bool,
}

// The signature of `compress_raw_to_slice`, `compress_zlib_to_slice` and `compress_gzip_to_slice`
Deflate_To_Slice   :: #type proc(s: ^Deflate,   output, input: []u8, level: Deflate_Level, options: compress.Options, strategy: Strategy) -> (written: int, err: Error)
// The signature of `compress_raw64_to_slice`
Deflate64_To_Slice :: #type proc(s: ^Deflate64, output, input: []u8, level: Deflate_Level, options: compress.Options, strategy: Strategy) -> (written: int, err: Error)

// Decode table sizes: a 7-bit precode table, and 10-bit literal/length and 8-bit distance tables
// with their sub-tables; a code of one symbol or none fills its other entries with the `BAD` ones
INFLATE_PRECODE_TABLE_SIZE  :: 128
INFLATE_LITERAL_TABLE_SIZE :: 1334
INFLATE_DISTANCE_TABLE_SIZE  :: 402
INFLATE_BAD_LITERAL        :: 286
INFLATE_BAD_DISTANCE       :: 31
INFLATE64_BAD_DISTANCE     :: 32

// Flags in a decode table entry
INFLATE_ENTRY_LITERAL     :: u32(1) << 31
INFLATE_ENTRY_END         :: u32(1) << 15
INFLATE_ENTRY_LONG        :: u32(1) << 14 // A Deflate64 length with 16 extra bits
INFLATE_ENTRY_EXCEPTIONAL :: u32(1) << 7  // End of block, sub-table, long length or invalid symbol
INFLATE_ENTRY_SUBTABLE    :: u32(1) << 6

// The alphabet a decode table is built for
Inflate_Table_Kind :: enum u8 {Precode, Literal, Literal64, Distance, Distance64}

// The smallest output reserved up front, and the cap on a gzip trailer's size taken as a hint
INFLATE_INITIAL_SIZE_MIN    :: 256
INFLATE_INITIAL_SIZE_MAX    :: 16 * 1024 * 1024
// For match distances 2 to 7, how far each 8-byte store of the repeated pattern advances
INFLATE_PATTERN_STRIDE      := [8]u8{0, 8, 8, 6, 8, 5, 6, 7}
// The output room the fast decoding loop needs, and a wide match copy needs past its end
INFLATE_FAST_MARGIN         :: 2 + DEFLATE_MATCH_MAX + 16 * 3
INFLATE_COPY_MARGIN         :: 16 * 3
// The output a streaming decoder produces per step when `Options.chunk_size` is zero
INFLATE_CHUNK_SIZE          :: 256 * 1024

// The size of a zlib header, CMF and FLG
ZLIB_HEADER_SIZE :: 2

// The checksum a decoder keeps over its output
Inflate_Checksum :: enum u8 {None, Adler32, CRC32}

// A decoder's bit reader
Inflate :: struct {
	input:      []u8,
	position:   int,
	checkpoint: int,              // The output position at the last refill that didn't run past the input
	base:       i64,              // The stream offset of `input[0]`
	bit_buffer: u64,
	bit_count:  i32,
	input_err:  io.Error,         // The input stream's error, reported if the data runs short
	eof:        bool,
	ctx:        ^compress.Context,
}

// Where a decoder stopped
Inflate_State :: enum u8 {Header, Stored, Copy, Fixed, Dynamic, Block, Done}

// A decoder's progress reporting
Inflate_Progress :: struct {
	options:   compress.Options,
	bytes_in:  i64, // Input consumed before the current decoder
	start:     i64, // The current member's output offset
	total_in:  i64,
	total_out: i64,
	next:      i64, // The output position of the next progress call
}

// A decoder's tables and state, kept between steps when streaming
Inflate_Decoder :: struct {
	literals:     [INFLATE_LITERAL_TABLE_SIZE]u32,
	distances:    [INFLATE_DISTANCE_TABLE_SIZE]u32,
	s:            Inflate,
	stored:       int,                // Bytes left in a stored block
	mark:         int,                // The output position of the next progress call
	progress:     ^Inflate_Progress,
	last:         i32,                // The current block is the last
	state:        Inflate_State,
	fixed_loaded: bool,               // The fixed code's tables are loaded
	pause:        bool,               // Stop at a block boundary when the input runs out (`reader_continue`)
	paused:       bool,               // Stopped there; waiting for more input
}

// Decompresses as it is read; set one up with `reader_init`
Reader :: struct {
	decoder:     Inflate_Decoder,
	z:           ^compress.Context,
	window:      []u8,              // Output, with the history before it
	written:     int,               // Bytes decoded into `window`
	flushed:     int,               // Bytes of `window` already read
	high_water:  int,               // `window` slides once `written` reaches this
	history:     int,
	limit:       i64,               // The most output allowed, or -1
	declared:    i64,               // The expected output size, or -1
	total:       i64,               // Bytes decoded
	member:      i64,               // Bytes decoded in the current gzip member
	progress:    Inflate_Progress,
	err:         Error,             // The first error, returned by every later read
	allocator:   runtime.Allocator,
	digest:      u32,               // The zlib or gzip checksum so far
	format:      Format,
	done:        bool,
	owns_window: bool,
}

// The state of a decode table being built
Inflate_Table_Builder :: struct {
	length: i32,   // The code length being placed
	count:  i32,   // Codes left of that length
	word:   i32,   // The next code, bit-reversed, as a table index
	code:   u32,   // The next code, left-aligned; arm64 only
	sorted: []i16, // Symbols left to place, by code length
}

@(rodata, private)
INFLATE_ONE_HOT := [32]u8{16 = 1}

// A gzip member's ID1 and ID2 bytes, read as a `u16le`
Gzip_Magic :: enum u16le {
	GZIP = 0x8b << 8 | 0x1f,
}

// A gzip member's fixed 10-byte header
Gzip_Header :: struct #packed {
	magic:              Gzip_Magic,
	compression_method: Gzip_Compression,
	flags:              Gzip_Header_Flags,
	modification_time:  u32le,                  // Unix time, 0 if unknown
	xfl:                Gzip_Compression_Flags,
	os:                 Gzip_OS,
}
#assert(size_of(Gzip_Header) == 10)

// A gzip member's trailer
Gzip_Trailer :: struct #packed {
	crc32: u32le, // The uncompressed data's CRC-32
	size:  u32le, // The uncompressed size modulo 2^32
}
#assert(size_of(Gzip_Trailer) == 8)

// A gzip header's FLG bits
Gzip_Header_Flag :: enum u8 {
	// Order is important
	text       = 0, // The data is probably text
	header_crc = 1, // The header ends with its CRC-32's low 16 bits
	extra      = 2, // An extra field follows the fixed header
	name       = 3, // A zero-terminated file name follows
	comment    = 4, // A zero-terminated comment follows
	reserved_1 = 5,
	reserved_2 = 6,
	reserved_3 = 7,
}
// A gzip header's FLG byte
Gzip_Header_Flags :: distinct bit_set[Gzip_Header_Flag; u8]

// The file system a gzip member was made on; the decoder reads values from `_Unknown` up as `.Unknown`
Gzip_OS :: enum u8 {
	FAT          = 0,
	Amiga        = 1,
	VMS          = 2,
	Unix         = 3,
	VM_CMS       = 4,
	Atari_TOS    = 5,
	HPFS         = 6,
	Macintosh    = 7,
	Z_System     = 8,
	CP_M         = 9,
	TOPS_20      = 10,
	NTFS         = 11,
	QDOS         = 12,
	Acorn_RISCOS = 13,
	_Unknown     = 14,
	Unknown      = 255,
}
// A readable name for each `Gzip_OS`
GZIP_OS_NAME :: #sparse[Gzip_OS]string{
	._Unknown     = "",
	.FAT          = "FAT",
	.Amiga        = "Amiga",
	.VMS          = "VMS/OpenVMS",
	.Unix         = "Unix",
	.VM_CMS       = "VM/CMS",
	.Atari_TOS    = "Atari TOS",
	.HPFS         = "HPFS",
	.Macintosh    = "Macintosh",
	.Z_System     = "Z-System",
	.CP_M         = "CP/M",
	.TOPS_20      = "TOPS-20",
	.NTFS         = "NTFS",
	.QDOS         = "QDOS",
	.Acorn_RISCOS = "Acorn RISCOS",
	.Unknown      = "Unknown",
}

// A gzip header's compression method, CM
Gzip_Compression :: enum u8 {
	DEFLATE = 8,
}

// A gzip header's XFL byte, which the compressor sets from its level
Gzip_Compression_Flags :: enum u8 {
	Maximum_Compression = 2,
	Fastest_Compression = 4,
}

// The largest size a gzip trailer can record
GZIP_MAX_PAYLOAD_SIZE :: i64(max(u32le))
// The longest gzip file name or comment the decoder reads, its terminating zero included
GZIP_STRING_MAX       :: 1024

// The order a dynamic block's header sends the code length code lengths in
@(rodata)
DEFLATE_PRECODE_ORDER := [19]u8{16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15}

// The extra bits after each code length symbol
@(rodata)
DEFLATE_PRECODE_EXTRA_BITS := [19]u8{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 7}

// Each length symbol's base length, from symbol 257
@(rodata)
DEFLATE_LENGTH_BASE := [29]i16{3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43,
	51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258}

// Each length symbol's extra bits, from symbol 257
@(rodata)
DEFLATE_LENGTH_EXTRA_BITS := [29]u8{0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
	3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0}

// Each Deflate64 length symbol's base length, from symbol 257
@(rodata)
DEFLATE64_LENGTH_BASE := [29]i16{3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43,
	51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 3}

// Each Deflate64 length symbol's extra bits, from symbol 257
@(rodata)
DEFLATE64_LENGTH_EXTRA_BITS := [29]u8{0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
	3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 16}

// Each distance symbol's base distance; the last two are Deflate64's
@(rodata)
DEFLATE_DISTANCE_BASE := [32]u16{1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257,
	385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577, 32769, 49153}

// Each distance symbol's extra bits; the last two are Deflate64's
@(rodata)
DEFLATE_DISTANCE_EXTRA_BITS := [32]u8{0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
	7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14}

// For each extra bit count, the largest distance its even distance symbol covers
@(rodata)
DEFLATE_DISTANCE_EXTRA_MAX := [15]u16{0, 6, 12, 24, 48, 96, 192, 384, 768, 1536, 3072, 6144, 12288, 24576, 49152}

// Each match length's length symbol minus 257
@(rodata)
DEFLATE_LENGTH_SLOT := [258 + 1]u8{
	0, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 12,
	12, 13, 13, 13, 13, 14, 14, 14, 14, 15, 15, 15, 15, 16, 16, 16, 16, 16,
	16, 16, 16, 17, 17, 17, 17, 17, 17, 17, 17, 18, 18, 18, 18, 18, 18, 18,
	18, 19, 19, 19, 19, 19, 19, 19, 19, 20, 20, 20, 20, 20, 20, 20, 20, 20,
	20, 20, 20, 20, 20, 20, 20, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21,
	21, 21, 21, 21, 21, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22,
	22, 22, 22, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23,
	23, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24,
	24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 25, 25, 25,
	25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25,
	25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 26, 26, 26, 26, 26, 26, 26,
	26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26,
	26, 26, 26, 26, 26, 26, 26, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27,
	27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27,
	27, 27, 28,
}

// For each level, the match length that ends the search for a longer one
@(rodata)
DEFLATE_LEVEL_NICE := [11]u16{0, 8, 10, 14, 24, 30, 48, 65, 96, 130, 258}

// The fixed literal/length code, bit-reversed for output
@(rodata)
DEFLATE_FIXED_LITERAL_CODE := [288]u16{
	0x00c, 0x08c, 0x04c, 0x0cc, 0x02c, 0x0ac, 0x06c, 0x0ec, 0x01c, 0x09c, 0x05c, 0x0dc,
	0x03c, 0x0bc, 0x07c, 0x0fc, 0x002, 0x082, 0x042, 0x0c2, 0x022, 0x0a2, 0x062, 0x0e2,
	0x012, 0x092, 0x052, 0x0d2, 0x032, 0x0b2, 0x072, 0x0f2, 0x00a, 0x08a, 0x04a, 0x0ca,
	0x02a, 0x0aa, 0x06a, 0x0ea, 0x01a, 0x09a, 0x05a, 0x0da, 0x03a, 0x0ba, 0x07a, 0x0fa,
	0x006, 0x086, 0x046, 0x0c6, 0x026, 0x0a6, 0x066, 0x0e6, 0x016, 0x096, 0x056, 0x0d6,
	0x036, 0x0b6, 0x076, 0x0f6, 0x00e, 0x08e, 0x04e, 0x0ce, 0x02e, 0x0ae, 0x06e, 0x0ee,
	0x01e, 0x09e, 0x05e, 0x0de, 0x03e, 0x0be, 0x07e, 0x0fe, 0x001, 0x081, 0x041, 0x0c1,
	0x021, 0x0a1, 0x061, 0x0e1, 0x011, 0x091, 0x051, 0x0d1, 0x031, 0x0b1, 0x071, 0x0f1,
	0x009, 0x089, 0x049, 0x0c9, 0x029, 0x0a9, 0x069, 0x0e9, 0x019, 0x099, 0x059, 0x0d9,
	0x039, 0x0b9, 0x079, 0x0f9, 0x005, 0x085, 0x045, 0x0c5, 0x025, 0x0a5, 0x065, 0x0e5,
	0x015, 0x095, 0x055, 0x0d5, 0x035, 0x0b5, 0x075, 0x0f5, 0x00d, 0x08d, 0x04d, 0x0cd,
	0x02d, 0x0ad, 0x06d, 0x0ed, 0x01d, 0x09d, 0x05d, 0x0dd, 0x03d, 0x0bd, 0x07d, 0x0fd,
	0x013, 0x113, 0x093, 0x193, 0x053, 0x153, 0x0d3, 0x1d3, 0x033, 0x133, 0x0b3, 0x1b3,
	0x073, 0x173, 0x0f3, 0x1f3, 0x00b, 0x10b, 0x08b, 0x18b, 0x04b, 0x14b, 0x0cb, 0x1cb,
	0x02b, 0x12b, 0x0ab, 0x1ab, 0x06b, 0x16b, 0x0eb, 0x1eb, 0x01b, 0x11b, 0x09b, 0x19b,
	0x05b, 0x15b, 0x0db, 0x1db, 0x03b, 0x13b, 0x0bb, 0x1bb, 0x07b, 0x17b, 0x0fb, 0x1fb,
	0x007, 0x107, 0x087, 0x187, 0x047, 0x147, 0x0c7, 0x1c7, 0x027, 0x127, 0x0a7, 0x1a7,
	0x067, 0x167, 0x0e7, 0x1e7, 0x017, 0x117, 0x097, 0x197, 0x057, 0x157, 0x0d7, 0x1d7,
	0x037, 0x137, 0x0b7, 0x1b7, 0x077, 0x177, 0x0f7, 0x1f7, 0x00f, 0x10f, 0x08f, 0x18f,
	0x04f, 0x14f, 0x0cf, 0x1cf, 0x02f, 0x12f, 0x0af, 0x1af, 0x06f, 0x16f, 0x0ef, 0x1ef,
	0x01f, 0x11f, 0x09f, 0x19f, 0x05f, 0x15f, 0x0df, 0x1df, 0x03f, 0x13f, 0x0bf, 0x1bf,
	0x07f, 0x17f, 0x0ff, 0x1ff, 0x000, 0x040, 0x020, 0x060, 0x010, 0x050, 0x030, 0x070,
	0x008, 0x048, 0x028, 0x068, 0x018, 0x058, 0x038, 0x078, 0x004, 0x044, 0x024, 0x064,
	0x014, 0x054, 0x034, 0x074, 0x003, 0x083, 0x043, 0x0c3, 0x023, 0x0a3, 0x063, 0x0e3,
}

// The fixed literal/length code's lengths
@(rodata)
DEFLATE_FIXED_LITERAL_LENGTH := [288]u8{
	8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,
	8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,
	8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,
	8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,
	8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,
	8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,
	9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9,
	9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9,
	9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9,
	9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9,
	9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 7, 7, 7, 7, 7, 7, 7, 7,
	7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 8, 8, 8, 8, 8, 8, 8, 8,
}

// The fixed distance code, bit-reversed for output; every code is 5 bits
@(rodata)
DEFLATE_FIXED_DISTANCE_CODE := [32]u16{
	0x00, 0x10, 0x08, 0x18, 0x04, 0x14, 0x0c, 0x1c, 0x02, 0x12, 0x0a, 0x1a, 0x06, 0x16, 0x0e, 0x1e,
	0x01, 0x11, 0x09, 0x19, 0x05, 0x15, 0x0d, 0x1d, 0x03, 0x13, 0x0b, 0x1b, 0x07, 0x17, 0x0f, 0x1f,
}

@(rodata, private)
INFLATE_FIXED_LITERAL_ENTRIES := [1024]u32{
	0x00008787, 0x80500808, 0x80100808, 0x0073080c, 0x001f0709, 0x80700808, 0x80300808, 0x80c00909,
	0x000a0707, 0x80600808, 0x80200808, 0x80a00909, 0x80000808, 0x80800808, 0x80400808, 0x80e00909,
	0x00060707, 0x80580808, 0x80180808, 0x80900909, 0x003b070a, 0x80780808, 0x80380808, 0x80d00909,
	0x00110708, 0x80680808, 0x80280808, 0x80b00909, 0x80080808, 0x80880808, 0x80480808, 0x80f00909,
	0x00040707, 0x80540808, 0x80140808, 0x00e3080d, 0x002b070a, 0x80740808, 0x80340808, 0x80c80909,
	0x000d0708, 0x80640808, 0x80240808, 0x80a80909, 0x80040808, 0x80840808, 0x80440808, 0x80e80909,
	0x00080707, 0x805c0808, 0x801c0808, 0x80980909, 0x0053070b, 0x807c0808, 0x803c0808, 0x80d80909,
	0x00170709, 0x806c0808, 0x802c0808, 0x80b80909, 0x800c0808, 0x808c0808, 0x804c0808, 0x80f80909,
	0x00030707, 0x80520808, 0x80120808, 0x00a3080d, 0x0023070a, 0x80720808, 0x80320808, 0x80c40909,
	0x000b0708, 0x80620808, 0x80220808, 0x80a40909, 0x80020808, 0x80820808, 0x80420808, 0x80e40909,
	0x00070707, 0x805a0808, 0x801a0808, 0x80940909, 0x0043070b, 0x807a0808, 0x803a0808, 0x80d40909,
	0x00130709, 0x806a0808, 0x802a0808, 0x80b40909, 0x800a0808, 0x808a0808, 0x804a0808, 0x80f40909,
	0x00050707, 0x80560808, 0x80160808, 0x00000888, 0x0033070a, 0x80760808, 0x80360808, 0x80cc0909,
	0x000f0708, 0x80660808, 0x80260808, 0x80ac0909, 0x80060808, 0x80860808, 0x80460808, 0x80ec0909,
	0x00090707, 0x805e0808, 0x801e0808, 0x809c0909, 0x0063070b, 0x807e0808, 0x803e0808, 0x80dc0909,
	0x001b0709, 0x806e0808, 0x802e0808, 0x80bc0909, 0x800e0808, 0x808e0808, 0x804e0808, 0x80fc0909,
	0x00008787, 0x80510808, 0x80110808, 0x0083080d, 0x001f0709, 0x80710808, 0x80310808, 0x80c20909,
	0x000a0707, 0x80610808, 0x80210808, 0x80a20909, 0x80010808, 0x80810808, 0x80410808, 0x80e20909,
	0x00060707, 0x80590808, 0x80190808, 0x80920909, 0x003b070a, 0x80790808, 0x80390808, 0x80d20909,
	0x00110708, 0x80690808, 0x80290808, 0x80b20909, 0x80090808, 0x80890808, 0x80490808, 0x80f20909,
	0x00040707, 0x80550808, 0x80150808, 0x01020808, 0x002b070a, 0x80750808, 0x80350808, 0x80ca0909,
	0x000d0708, 0x80650808, 0x80250808, 0x80aa0909, 0x80050808, 0x80850808, 0x80450808, 0x80ea0909,
	0x00080707, 0x805d0808, 0x801d0808, 0x809a0909, 0x0053070b, 0x807d0808, 0x803d0808, 0x80da0909,
	0x00170709, 0x806d0808, 0x802d0808, 0x80ba0909, 0x800d0808, 0x808d0808, 0x804d0808, 0x80fa0909,
	0x00030707, 0x80530808, 0x80130808, 0x00c3080d, 0x0023070a, 0x80730808, 0x80330808, 0x80c60909,
	0x000b0708, 0x80630808, 0x80230808, 0x80a60909, 0x80030808, 0x80830808, 0x80430808, 0x80e60909,
	0x00070707, 0x805b0808, 0x801b0808, 0x80960909, 0x0043070b, 0x807b0808, 0x803b0808, 0x80d60909,
	0x00130709, 0x806b0808, 0x802b0808, 0x80b60909, 0x800b0808, 0x808b0808, 0x804b0808, 0x80f60909,
	0x00050707, 0x80570808, 0x80170808, 0x00000888, 0x0033070a, 0x80770808, 0x80370808, 0x80ce0909,
	0x000f0708, 0x80670808, 0x80270808, 0x80ae0909, 0x80070808, 0x80870808, 0x80470808, 0x80ee0909,
	0x00090707, 0x805f0808, 0x801f0808, 0x809e0909, 0x0063070b, 0x807f0808, 0x803f0808, 0x80de0909,
	0x001b0709, 0x806f0808, 0x802f0808, 0x80be0909, 0x800f0808, 0x808f0808, 0x804f0808, 0x80fe0909,
	0x00008787, 0x80500808, 0x80100808, 0x0073080c, 0x001f0709, 0x80700808, 0x80300808, 0x80c10909,
	0x000a0707, 0x80600808, 0x80200808, 0x80a10909, 0x80000808, 0x80800808, 0x80400808, 0x80e10909,
	0x00060707, 0x80580808, 0x80180808, 0x80910909, 0x003b070a, 0x80780808, 0x80380808, 0x80d10909,
	0x00110708, 0x80680808, 0x80280808, 0x80b10909, 0x80080808, 0x80880808, 0x80480808, 0x80f10909,
	0x00040707, 0x80540808, 0x80140808, 0x00e3080d, 0x002b070a, 0x80740808, 0x80340808, 0x80c90909,
	0x000d0708, 0x80640808, 0x80240808, 0x80a90909, 0x80040808, 0x80840808, 0x80440808, 0x80e90909,
	0x00080707, 0x805c0808, 0x801c0808, 0x80990909, 0x0053070b, 0x807c0808, 0x803c0808, 0x80d90909,
	0x00170709, 0x806c0808, 0x802c0808, 0x80b90909, 0x800c0808, 0x808c0808, 0x804c0808, 0x80f90909,
	0x00030707, 0x80520808, 0x80120808, 0x00a3080d, 0x0023070a, 0x80720808, 0x80320808, 0x80c50909,
	0x000b0708, 0x80620808, 0x80220808, 0x80a50909, 0x80020808, 0x80820808, 0x80420808, 0x80e50909,
	0x00070707, 0x805a0808, 0x801a0808, 0x80950909, 0x0043070b, 0x807a0808, 0x803a0808, 0x80d50909,
	0x00130709, 0x806a0808, 0x802a0808, 0x80b50909, 0x800a0808, 0x808a0808, 0x804a0808, 0x80f50909,
	0x00050707, 0x80560808, 0x80160808, 0x00000888, 0x0033070a, 0x80760808, 0x80360808, 0x80cd0909,
	0x000f0708, 0x80660808, 0x80260808, 0x80ad0909, 0x80060808, 0x80860808, 0x80460808, 0x80ed0909,
	0x00090707, 0x805e0808, 0x801e0808, 0x809d0909, 0x0063070b, 0x807e0808, 0x803e0808, 0x80dd0909,
	0x001b0709, 0x806e0808, 0x802e0808, 0x80bd0909, 0x800e0808, 0x808e0808, 0x804e0808, 0x80fd0909,
	0x00008787, 0x80510808, 0x80110808, 0x0083080d, 0x001f0709, 0x80710808, 0x80310808, 0x80c30909,
	0x000a0707, 0x80610808, 0x80210808, 0x80a30909, 0x80010808, 0x80810808, 0x80410808, 0x80e30909,
	0x00060707, 0x80590808, 0x80190808, 0x80930909, 0x003b070a, 0x80790808, 0x80390808, 0x80d30909,
	0x00110708, 0x80690808, 0x80290808, 0x80b30909, 0x80090808, 0x80890808, 0x80490808, 0x80f30909,
	0x00040707, 0x80550808, 0x80150808, 0x01020808, 0x002b070a, 0x80750808, 0x80350808, 0x80cb0909,
	0x000d0708, 0x80650808, 0x80250808, 0x80ab0909, 0x80050808, 0x80850808, 0x80450808, 0x80eb0909,
	0x00080707, 0x805d0808, 0x801d0808, 0x809b0909, 0x0053070b, 0x807d0808, 0x803d0808, 0x80db0909,
	0x00170709, 0x806d0808, 0x802d0808, 0x80bb0909, 0x800d0808, 0x808d0808, 0x804d0808, 0x80fb0909,
	0x00030707, 0x80530808, 0x80130808, 0x00c3080d, 0x0023070a, 0x80730808, 0x80330808, 0x80c70909,
	0x000b0708, 0x80630808, 0x80230808, 0x80a70909, 0x80030808, 0x80830808, 0x80430808, 0x80e70909,
	0x00070707, 0x805b0808, 0x801b0808, 0x80970909, 0x0043070b, 0x807b0808, 0x803b0808, 0x80d70909,
	0x00130709, 0x806b0808, 0x802b0808, 0x80b70909, 0x800b0808, 0x808b0808, 0x804b0808, 0x80f70909,
	0x00050707, 0x80570808, 0x80170808, 0x00000888, 0x0033070a, 0x80770808, 0x80370808, 0x80cf0909,
	0x000f0708, 0x80670808, 0x80270808, 0x80af0909, 0x80070808, 0x80870808, 0x80470808, 0x80ef0909,
	0x00090707, 0x805f0808, 0x801f0808, 0x809f0909, 0x0063070b, 0x807f0808, 0x803f0808, 0x80df0909,
	0x001b0709, 0x806f0808, 0x802f0808, 0x80bf0909, 0x800f0808, 0x808f0808, 0x804f0808, 0x80ff0909,
	0x00008787, 0x80500808, 0x80100808, 0x0073080c, 0x001f0709, 0x80700808, 0x80300808, 0x80c00909,
	0x000a0707, 0x80600808, 0x80200808, 0x80a00909, 0x80000808, 0x80800808, 0x80400808, 0x80e00909,
	0x00060707, 0x80580808, 0x80180808, 0x80900909, 0x003b070a, 0x80780808, 0x80380808, 0x80d00909,
	0x00110708, 0x80680808, 0x80280808, 0x80b00909, 0x80080808, 0x80880808, 0x80480808, 0x80f00909,
	0x00040707, 0x80540808, 0x80140808, 0x00e3080d, 0x002b070a, 0x80740808, 0x80340808, 0x80c80909,
	0x000d0708, 0x80640808, 0x80240808, 0x80a80909, 0x80040808, 0x80840808, 0x80440808, 0x80e80909,
	0x00080707, 0x805c0808, 0x801c0808, 0x80980909, 0x0053070b, 0x807c0808, 0x803c0808, 0x80d80909,
	0x00170709, 0x806c0808, 0x802c0808, 0x80b80909, 0x800c0808, 0x808c0808, 0x804c0808, 0x80f80909,
	0x00030707, 0x80520808, 0x80120808, 0x00a3080d, 0x0023070a, 0x80720808, 0x80320808, 0x80c40909,
	0x000b0708, 0x80620808, 0x80220808, 0x80a40909, 0x80020808, 0x80820808, 0x80420808, 0x80e40909,
	0x00070707, 0x805a0808, 0x801a0808, 0x80940909, 0x0043070b, 0x807a0808, 0x803a0808, 0x80d40909,
	0x00130709, 0x806a0808, 0x802a0808, 0x80b40909, 0x800a0808, 0x808a0808, 0x804a0808, 0x80f40909,
	0x00050707, 0x80560808, 0x80160808, 0x00000888, 0x0033070a, 0x80760808, 0x80360808, 0x80cc0909,
	0x000f0708, 0x80660808, 0x80260808, 0x80ac0909, 0x80060808, 0x80860808, 0x80460808, 0x80ec0909,
	0x00090707, 0x805e0808, 0x801e0808, 0x809c0909, 0x0063070b, 0x807e0808, 0x803e0808, 0x80dc0909,
	0x001b0709, 0x806e0808, 0x802e0808, 0x80bc0909, 0x800e0808, 0x808e0808, 0x804e0808, 0x80fc0909,
	0x00008787, 0x80510808, 0x80110808, 0x0083080d, 0x001f0709, 0x80710808, 0x80310808, 0x80c20909,
	0x000a0707, 0x80610808, 0x80210808, 0x80a20909, 0x80010808, 0x80810808, 0x80410808, 0x80e20909,
	0x00060707, 0x80590808, 0x80190808, 0x80920909, 0x003b070a, 0x80790808, 0x80390808, 0x80d20909,
	0x00110708, 0x80690808, 0x80290808, 0x80b20909, 0x80090808, 0x80890808, 0x80490808, 0x80f20909,
	0x00040707, 0x80550808, 0x80150808, 0x01020808, 0x002b070a, 0x80750808, 0x80350808, 0x80ca0909,
	0x000d0708, 0x80650808, 0x80250808, 0x80aa0909, 0x80050808, 0x80850808, 0x80450808, 0x80ea0909,
	0x00080707, 0x805d0808, 0x801d0808, 0x809a0909, 0x0053070b, 0x807d0808, 0x803d0808, 0x80da0909,
	0x00170709, 0x806d0808, 0x802d0808, 0x80ba0909, 0x800d0808, 0x808d0808, 0x804d0808, 0x80fa0909,
	0x00030707, 0x80530808, 0x80130808, 0x00c3080d, 0x0023070a, 0x80730808, 0x80330808, 0x80c60909,
	0x000b0708, 0x80630808, 0x80230808, 0x80a60909, 0x80030808, 0x80830808, 0x80430808, 0x80e60909,
	0x00070707, 0x805b0808, 0x801b0808, 0x80960909, 0x0043070b, 0x807b0808, 0x803b0808, 0x80d60909,
	0x00130709, 0x806b0808, 0x802b0808, 0x80b60909, 0x800b0808, 0x808b0808, 0x804b0808, 0x80f60909,
	0x00050707, 0x80570808, 0x80170808, 0x00000888, 0x0033070a, 0x80770808, 0x80370808, 0x80ce0909,
	0x000f0708, 0x80670808, 0x80270808, 0x80ae0909, 0x80070808, 0x80870808, 0x80470808, 0x80ee0909,
	0x00090707, 0x805f0808, 0x801f0808, 0x809e0909, 0x0063070b, 0x807f0808, 0x803f0808, 0x80de0909,
	0x001b0709, 0x806f0808, 0x802f0808, 0x80be0909, 0x800f0808, 0x808f0808, 0x804f0808, 0x80fe0909,
	0x00008787, 0x80500808, 0x80100808, 0x0073080c, 0x001f0709, 0x80700808, 0x80300808, 0x80c10909,
	0x000a0707, 0x80600808, 0x80200808, 0x80a10909, 0x80000808, 0x80800808, 0x80400808, 0x80e10909,
	0x00060707, 0x80580808, 0x80180808, 0x80910909, 0x003b070a, 0x80780808, 0x80380808, 0x80d10909,
	0x00110708, 0x80680808, 0x80280808, 0x80b10909, 0x80080808, 0x80880808, 0x80480808, 0x80f10909,
	0x00040707, 0x80540808, 0x80140808, 0x00e3080d, 0x002b070a, 0x80740808, 0x80340808, 0x80c90909,
	0x000d0708, 0x80640808, 0x80240808, 0x80a90909, 0x80040808, 0x80840808, 0x80440808, 0x80e90909,
	0x00080707, 0x805c0808, 0x801c0808, 0x80990909, 0x0053070b, 0x807c0808, 0x803c0808, 0x80d90909,
	0x00170709, 0x806c0808, 0x802c0808, 0x80b90909, 0x800c0808, 0x808c0808, 0x804c0808, 0x80f90909,
	0x00030707, 0x80520808, 0x80120808, 0x00a3080d, 0x0023070a, 0x80720808, 0x80320808, 0x80c50909,
	0x000b0708, 0x80620808, 0x80220808, 0x80a50909, 0x80020808, 0x80820808, 0x80420808, 0x80e50909,
	0x00070707, 0x805a0808, 0x801a0808, 0x80950909, 0x0043070b, 0x807a0808, 0x803a0808, 0x80d50909,
	0x00130709, 0x806a0808, 0x802a0808, 0x80b50909, 0x800a0808, 0x808a0808, 0x804a0808, 0x80f50909,
	0x00050707, 0x80560808, 0x80160808, 0x00000888, 0x0033070a, 0x80760808, 0x80360808, 0x80cd0909,
	0x000f0708, 0x80660808, 0x80260808, 0x80ad0909, 0x80060808, 0x80860808, 0x80460808, 0x80ed0909,
	0x00090707, 0x805e0808, 0x801e0808, 0x809d0909, 0x0063070b, 0x807e0808, 0x803e0808, 0x80dd0909,
	0x001b0709, 0x806e0808, 0x802e0808, 0x80bd0909, 0x800e0808, 0x808e0808, 0x804e0808, 0x80fd0909,
	0x00008787, 0x80510808, 0x80110808, 0x0083080d, 0x001f0709, 0x80710808, 0x80310808, 0x80c30909,
	0x000a0707, 0x80610808, 0x80210808, 0x80a30909, 0x80010808, 0x80810808, 0x80410808, 0x80e30909,
	0x00060707, 0x80590808, 0x80190808, 0x80930909, 0x003b070a, 0x80790808, 0x80390808, 0x80d30909,
	0x00110708, 0x80690808, 0x80290808, 0x80b30909, 0x80090808, 0x80890808, 0x80490808, 0x80f30909,
	0x00040707, 0x80550808, 0x80150808, 0x01020808, 0x002b070a, 0x80750808, 0x80350808, 0x80cb0909,
	0x000d0708, 0x80650808, 0x80250808, 0x80ab0909, 0x80050808, 0x80850808, 0x80450808, 0x80eb0909,
	0x00080707, 0x805d0808, 0x801d0808, 0x809b0909, 0x0053070b, 0x807d0808, 0x803d0808, 0x80db0909,
	0x00170709, 0x806d0808, 0x802d0808, 0x80bb0909, 0x800d0808, 0x808d0808, 0x804d0808, 0x80fb0909,
	0x00030707, 0x80530808, 0x80130808, 0x00c3080d, 0x0023070a, 0x80730808, 0x80330808, 0x80c70909,
	0x000b0708, 0x80630808, 0x80230808, 0x80a70909, 0x80030808, 0x80830808, 0x80430808, 0x80e70909,
	0x00070707, 0x805b0808, 0x801b0808, 0x80970909, 0x0043070b, 0x807b0808, 0x803b0808, 0x80d70909,
	0x00130709, 0x806b0808, 0x802b0808, 0x80b70909, 0x800b0808, 0x808b0808, 0x804b0808, 0x80f70909,
	0x00050707, 0x80570808, 0x80170808, 0x00000888, 0x0033070a, 0x80770808, 0x80370808, 0x80cf0909,
	0x000f0708, 0x80670808, 0x80270808, 0x80af0909, 0x80070808, 0x80870808, 0x80470808, 0x80ef0909,
	0x00090707, 0x805f0808, 0x801f0808, 0x809f0909, 0x0063070b, 0x807f0808, 0x803f0808, 0x80df0909,
	0x001b0709, 0x806f0808, 0x802f0808, 0x80bf0909, 0x800f0808, 0x808f0808, 0x804f0808, 0x80ff0909,
}

@(rodata, private)
INFLATE_FIXED_DISTANCE_ENTRIES := [256]u32{
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x00000585,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0x00000585,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x00000585,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0x00000585,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x00000585,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0x00000585,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x00000585,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0x00000585,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x00000585,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0x00000585,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x00000585,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0x00000585,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x00000585,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0x00000585,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x00000585,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0x00000585,
}

@(rodata, private)
INFLATE64_FIXED_LITERAL_ENTRIES := [1024]u32{
	0x00008787, 0x80500808, 0x80100808, 0x0073080c, 0x001f0709, 0x80700808, 0x80300808, 0x80c00909,
	0x000a0707, 0x80600808, 0x80200808, 0x80a00909, 0x80000808, 0x80800808, 0x80400808, 0x80e00909,
	0x00060707, 0x80580808, 0x80180808, 0x80900909, 0x003b070a, 0x80780808, 0x80380808, 0x80d00909,
	0x00110708, 0x80680808, 0x80280808, 0x80b00909, 0x80080808, 0x80880808, 0x80480808, 0x80f00909,
	0x00040707, 0x80540808, 0x80140808, 0x00e3080d, 0x002b070a, 0x80740808, 0x80340808, 0x80c80909,
	0x000d0708, 0x80640808, 0x80240808, 0x80a80909, 0x80040808, 0x80840808, 0x80440808, 0x80e80909,
	0x00080707, 0x805c0808, 0x801c0808, 0x80980909, 0x0053070b, 0x807c0808, 0x803c0808, 0x80d80909,
	0x00170709, 0x806c0808, 0x802c0808, 0x80b80909, 0x800c0808, 0x808c0808, 0x804c0808, 0x80f80909,
	0x00030707, 0x80520808, 0x80120808, 0x00a3080d, 0x0023070a, 0x80720808, 0x80320808, 0x80c40909,
	0x000b0708, 0x80620808, 0x80220808, 0x80a40909, 0x80020808, 0x80820808, 0x80420808, 0x80e40909,
	0x00070707, 0x805a0808, 0x801a0808, 0x80940909, 0x0043070b, 0x807a0808, 0x803a0808, 0x80d40909,
	0x00130709, 0x806a0808, 0x802a0808, 0x80b40909, 0x800a0808, 0x808a0808, 0x804a0808, 0x80f40909,
	0x00050707, 0x80560808, 0x80160808, 0x00000888, 0x0033070a, 0x80760808, 0x80360808, 0x80cc0909,
	0x000f0708, 0x80660808, 0x80260808, 0x80ac0909, 0x80060808, 0x80860808, 0x80460808, 0x80ec0909,
	0x00090707, 0x805e0808, 0x801e0808, 0x809c0909, 0x0063070b, 0x807e0808, 0x803e0808, 0x80dc0909,
	0x001b0709, 0x806e0808, 0x802e0808, 0x80bc0909, 0x800e0808, 0x808e0808, 0x804e0808, 0x80fc0909,
	0x00008787, 0x80510808, 0x80110808, 0x0083080d, 0x001f0709, 0x80710808, 0x80310808, 0x80c20909,
	0x000a0707, 0x80610808, 0x80210808, 0x80a20909, 0x80010808, 0x80810808, 0x80410808, 0x80e20909,
	0x00060707, 0x80590808, 0x80190808, 0x80920909, 0x003b070a, 0x80790808, 0x80390808, 0x80d20909,
	0x00110708, 0x80690808, 0x80290808, 0x80b20909, 0x80090808, 0x80890808, 0x80490808, 0x80f20909,
	0x00040707, 0x80550808, 0x80150808, 0x00034888, 0x002b070a, 0x80750808, 0x80350808, 0x80ca0909,
	0x000d0708, 0x80650808, 0x80250808, 0x80aa0909, 0x80050808, 0x80850808, 0x80450808, 0x80ea0909,
	0x00080707, 0x805d0808, 0x801d0808, 0x809a0909, 0x0053070b, 0x807d0808, 0x803d0808, 0x80da0909,
	0x00170709, 0x806d0808, 0x802d0808, 0x80ba0909, 0x800d0808, 0x808d0808, 0x804d0808, 0x80fa0909,
	0x00030707, 0x80530808, 0x80130808, 0x00c3080d, 0x0023070a, 0x80730808, 0x80330808, 0x80c60909,
	0x000b0708, 0x80630808, 0x80230808, 0x80a60909, 0x80030808, 0x80830808, 0x80430808, 0x80e60909,
	0x00070707, 0x805b0808, 0x801b0808, 0x80960909, 0x0043070b, 0x807b0808, 0x803b0808, 0x80d60909,
	0x00130709, 0x806b0808, 0x802b0808, 0x80b60909, 0x800b0808, 0x808b0808, 0x804b0808, 0x80f60909,
	0x00050707, 0x80570808, 0x80170808, 0x00000888, 0x0033070a, 0x80770808, 0x80370808, 0x80ce0909,
	0x000f0708, 0x80670808, 0x80270808, 0x80ae0909, 0x80070808, 0x80870808, 0x80470808, 0x80ee0909,
	0x00090707, 0x805f0808, 0x801f0808, 0x809e0909, 0x0063070b, 0x807f0808, 0x803f0808, 0x80de0909,
	0x001b0709, 0x806f0808, 0x802f0808, 0x80be0909, 0x800f0808, 0x808f0808, 0x804f0808, 0x80fe0909,
	0x00008787, 0x80500808, 0x80100808, 0x0073080c, 0x001f0709, 0x80700808, 0x80300808, 0x80c10909,
	0x000a0707, 0x80600808, 0x80200808, 0x80a10909, 0x80000808, 0x80800808, 0x80400808, 0x80e10909,
	0x00060707, 0x80580808, 0x80180808, 0x80910909, 0x003b070a, 0x80780808, 0x80380808, 0x80d10909,
	0x00110708, 0x80680808, 0x80280808, 0x80b10909, 0x80080808, 0x80880808, 0x80480808, 0x80f10909,
	0x00040707, 0x80540808, 0x80140808, 0x00e3080d, 0x002b070a, 0x80740808, 0x80340808, 0x80c90909,
	0x000d0708, 0x80640808, 0x80240808, 0x80a90909, 0x80040808, 0x80840808, 0x80440808, 0x80e90909,
	0x00080707, 0x805c0808, 0x801c0808, 0x80990909, 0x0053070b, 0x807c0808, 0x803c0808, 0x80d90909,
	0x00170709, 0x806c0808, 0x802c0808, 0x80b90909, 0x800c0808, 0x808c0808, 0x804c0808, 0x80f90909,
	0x00030707, 0x80520808, 0x80120808, 0x00a3080d, 0x0023070a, 0x80720808, 0x80320808, 0x80c50909,
	0x000b0708, 0x80620808, 0x80220808, 0x80a50909, 0x80020808, 0x80820808, 0x80420808, 0x80e50909,
	0x00070707, 0x805a0808, 0x801a0808, 0x80950909, 0x0043070b, 0x807a0808, 0x803a0808, 0x80d50909,
	0x00130709, 0x806a0808, 0x802a0808, 0x80b50909, 0x800a0808, 0x808a0808, 0x804a0808, 0x80f50909,
	0x00050707, 0x80560808, 0x80160808, 0x00000888, 0x0033070a, 0x80760808, 0x80360808, 0x80cd0909,
	0x000f0708, 0x80660808, 0x80260808, 0x80ad0909, 0x80060808, 0x80860808, 0x80460808, 0x80ed0909,
	0x00090707, 0x805e0808, 0x801e0808, 0x809d0909, 0x0063070b, 0x807e0808, 0x803e0808, 0x80dd0909,
	0x001b0709, 0x806e0808, 0x802e0808, 0x80bd0909, 0x800e0808, 0x808e0808, 0x804e0808, 0x80fd0909,
	0x00008787, 0x80510808, 0x80110808, 0x0083080d, 0x001f0709, 0x80710808, 0x80310808, 0x80c30909,
	0x000a0707, 0x80610808, 0x80210808, 0x80a30909, 0x80010808, 0x80810808, 0x80410808, 0x80e30909,
	0x00060707, 0x80590808, 0x80190808, 0x80930909, 0x003b070a, 0x80790808, 0x80390808, 0x80d30909,
	0x00110708, 0x80690808, 0x80290808, 0x80b30909, 0x80090808, 0x80890808, 0x80490808, 0x80f30909,
	0x00040707, 0x80550808, 0x80150808, 0x00034888, 0x002b070a, 0x80750808, 0x80350808, 0x80cb0909,
	0x000d0708, 0x80650808, 0x80250808, 0x80ab0909, 0x80050808, 0x80850808, 0x80450808, 0x80eb0909,
	0x00080707, 0x805d0808, 0x801d0808, 0x809b0909, 0x0053070b, 0x807d0808, 0x803d0808, 0x80db0909,
	0x00170709, 0x806d0808, 0x802d0808, 0x80bb0909, 0x800d0808, 0x808d0808, 0x804d0808, 0x80fb0909,
	0x00030707, 0x80530808, 0x80130808, 0x00c3080d, 0x0023070a, 0x80730808, 0x80330808, 0x80c70909,
	0x000b0708, 0x80630808, 0x80230808, 0x80a70909, 0x80030808, 0x80830808, 0x80430808, 0x80e70909,
	0x00070707, 0x805b0808, 0x801b0808, 0x80970909, 0x0043070b, 0x807b0808, 0x803b0808, 0x80d70909,
	0x00130709, 0x806b0808, 0x802b0808, 0x80b70909, 0x800b0808, 0x808b0808, 0x804b0808, 0x80f70909,
	0x00050707, 0x80570808, 0x80170808, 0x00000888, 0x0033070a, 0x80770808, 0x80370808, 0x80cf0909,
	0x000f0708, 0x80670808, 0x80270808, 0x80af0909, 0x80070808, 0x80870808, 0x80470808, 0x80ef0909,
	0x00090707, 0x805f0808, 0x801f0808, 0x809f0909, 0x0063070b, 0x807f0808, 0x803f0808, 0x80df0909,
	0x001b0709, 0x806f0808, 0x802f0808, 0x80bf0909, 0x800f0808, 0x808f0808, 0x804f0808, 0x80ff0909,
	0x00008787, 0x80500808, 0x80100808, 0x0073080c, 0x001f0709, 0x80700808, 0x80300808, 0x80c00909,
	0x000a0707, 0x80600808, 0x80200808, 0x80a00909, 0x80000808, 0x80800808, 0x80400808, 0x80e00909,
	0x00060707, 0x80580808, 0x80180808, 0x80900909, 0x003b070a, 0x80780808, 0x80380808, 0x80d00909,
	0x00110708, 0x80680808, 0x80280808, 0x80b00909, 0x80080808, 0x80880808, 0x80480808, 0x80f00909,
	0x00040707, 0x80540808, 0x80140808, 0x00e3080d, 0x002b070a, 0x80740808, 0x80340808, 0x80c80909,
	0x000d0708, 0x80640808, 0x80240808, 0x80a80909, 0x80040808, 0x80840808, 0x80440808, 0x80e80909,
	0x00080707, 0x805c0808, 0x801c0808, 0x80980909, 0x0053070b, 0x807c0808, 0x803c0808, 0x80d80909,
	0x00170709, 0x806c0808, 0x802c0808, 0x80b80909, 0x800c0808, 0x808c0808, 0x804c0808, 0x80f80909,
	0x00030707, 0x80520808, 0x80120808, 0x00a3080d, 0x0023070a, 0x80720808, 0x80320808, 0x80c40909,
	0x000b0708, 0x80620808, 0x80220808, 0x80a40909, 0x80020808, 0x80820808, 0x80420808, 0x80e40909,
	0x00070707, 0x805a0808, 0x801a0808, 0x80940909, 0x0043070b, 0x807a0808, 0x803a0808, 0x80d40909,
	0x00130709, 0x806a0808, 0x802a0808, 0x80b40909, 0x800a0808, 0x808a0808, 0x804a0808, 0x80f40909,
	0x00050707, 0x80560808, 0x80160808, 0x00000888, 0x0033070a, 0x80760808, 0x80360808, 0x80cc0909,
	0x000f0708, 0x80660808, 0x80260808, 0x80ac0909, 0x80060808, 0x80860808, 0x80460808, 0x80ec0909,
	0x00090707, 0x805e0808, 0x801e0808, 0x809c0909, 0x0063070b, 0x807e0808, 0x803e0808, 0x80dc0909,
	0x001b0709, 0x806e0808, 0x802e0808, 0x80bc0909, 0x800e0808, 0x808e0808, 0x804e0808, 0x80fc0909,
	0x00008787, 0x80510808, 0x80110808, 0x0083080d, 0x001f0709, 0x80710808, 0x80310808, 0x80c20909,
	0x000a0707, 0x80610808, 0x80210808, 0x80a20909, 0x80010808, 0x80810808, 0x80410808, 0x80e20909,
	0x00060707, 0x80590808, 0x80190808, 0x80920909, 0x003b070a, 0x80790808, 0x80390808, 0x80d20909,
	0x00110708, 0x80690808, 0x80290808, 0x80b20909, 0x80090808, 0x80890808, 0x80490808, 0x80f20909,
	0x00040707, 0x80550808, 0x80150808, 0x00034888, 0x002b070a, 0x80750808, 0x80350808, 0x80ca0909,
	0x000d0708, 0x80650808, 0x80250808, 0x80aa0909, 0x80050808, 0x80850808, 0x80450808, 0x80ea0909,
	0x00080707, 0x805d0808, 0x801d0808, 0x809a0909, 0x0053070b, 0x807d0808, 0x803d0808, 0x80da0909,
	0x00170709, 0x806d0808, 0x802d0808, 0x80ba0909, 0x800d0808, 0x808d0808, 0x804d0808, 0x80fa0909,
	0x00030707, 0x80530808, 0x80130808, 0x00c3080d, 0x0023070a, 0x80730808, 0x80330808, 0x80c60909,
	0x000b0708, 0x80630808, 0x80230808, 0x80a60909, 0x80030808, 0x80830808, 0x80430808, 0x80e60909,
	0x00070707, 0x805b0808, 0x801b0808, 0x80960909, 0x0043070b, 0x807b0808, 0x803b0808, 0x80d60909,
	0x00130709, 0x806b0808, 0x802b0808, 0x80b60909, 0x800b0808, 0x808b0808, 0x804b0808, 0x80f60909,
	0x00050707, 0x80570808, 0x80170808, 0x00000888, 0x0033070a, 0x80770808, 0x80370808, 0x80ce0909,
	0x000f0708, 0x80670808, 0x80270808, 0x80ae0909, 0x80070808, 0x80870808, 0x80470808, 0x80ee0909,
	0x00090707, 0x805f0808, 0x801f0808, 0x809e0909, 0x0063070b, 0x807f0808, 0x803f0808, 0x80de0909,
	0x001b0709, 0x806f0808, 0x802f0808, 0x80be0909, 0x800f0808, 0x808f0808, 0x804f0808, 0x80fe0909,
	0x00008787, 0x80500808, 0x80100808, 0x0073080c, 0x001f0709, 0x80700808, 0x80300808, 0x80c10909,
	0x000a0707, 0x80600808, 0x80200808, 0x80a10909, 0x80000808, 0x80800808, 0x80400808, 0x80e10909,
	0x00060707, 0x80580808, 0x80180808, 0x80910909, 0x003b070a, 0x80780808, 0x80380808, 0x80d10909,
	0x00110708, 0x80680808, 0x80280808, 0x80b10909, 0x80080808, 0x80880808, 0x80480808, 0x80f10909,
	0x00040707, 0x80540808, 0x80140808, 0x00e3080d, 0x002b070a, 0x80740808, 0x80340808, 0x80c90909,
	0x000d0708, 0x80640808, 0x80240808, 0x80a90909, 0x80040808, 0x80840808, 0x80440808, 0x80e90909,
	0x00080707, 0x805c0808, 0x801c0808, 0x80990909, 0x0053070b, 0x807c0808, 0x803c0808, 0x80d90909,
	0x00170709, 0x806c0808, 0x802c0808, 0x80b90909, 0x800c0808, 0x808c0808, 0x804c0808, 0x80f90909,
	0x00030707, 0x80520808, 0x80120808, 0x00a3080d, 0x0023070a, 0x80720808, 0x80320808, 0x80c50909,
	0x000b0708, 0x80620808, 0x80220808, 0x80a50909, 0x80020808, 0x80820808, 0x80420808, 0x80e50909,
	0x00070707, 0x805a0808, 0x801a0808, 0x80950909, 0x0043070b, 0x807a0808, 0x803a0808, 0x80d50909,
	0x00130709, 0x806a0808, 0x802a0808, 0x80b50909, 0x800a0808, 0x808a0808, 0x804a0808, 0x80f50909,
	0x00050707, 0x80560808, 0x80160808, 0x00000888, 0x0033070a, 0x80760808, 0x80360808, 0x80cd0909,
	0x000f0708, 0x80660808, 0x80260808, 0x80ad0909, 0x80060808, 0x80860808, 0x80460808, 0x80ed0909,
	0x00090707, 0x805e0808, 0x801e0808, 0x809d0909, 0x0063070b, 0x807e0808, 0x803e0808, 0x80dd0909,
	0x001b0709, 0x806e0808, 0x802e0808, 0x80bd0909, 0x800e0808, 0x808e0808, 0x804e0808, 0x80fd0909,
	0x00008787, 0x80510808, 0x80110808, 0x0083080d, 0x001f0709, 0x80710808, 0x80310808, 0x80c30909,
	0x000a0707, 0x80610808, 0x80210808, 0x80a30909, 0x80010808, 0x80810808, 0x80410808, 0x80e30909,
	0x00060707, 0x80590808, 0x80190808, 0x80930909, 0x003b070a, 0x80790808, 0x80390808, 0x80d30909,
	0x00110708, 0x80690808, 0x80290808, 0x80b30909, 0x80090808, 0x80890808, 0x80490808, 0x80f30909,
	0x00040707, 0x80550808, 0x80150808, 0x00034888, 0x002b070a, 0x80750808, 0x80350808, 0x80cb0909,
	0x000d0708, 0x80650808, 0x80250808, 0x80ab0909, 0x80050808, 0x80850808, 0x80450808, 0x80eb0909,
	0x00080707, 0x805d0808, 0x801d0808, 0x809b0909, 0x0053070b, 0x807d0808, 0x803d0808, 0x80db0909,
	0x00170709, 0x806d0808, 0x802d0808, 0x80bb0909, 0x800d0808, 0x808d0808, 0x804d0808, 0x80fb0909,
	0x00030707, 0x80530808, 0x80130808, 0x00c3080d, 0x0023070a, 0x80730808, 0x80330808, 0x80c70909,
	0x000b0708, 0x80630808, 0x80230808, 0x80a70909, 0x80030808, 0x80830808, 0x80430808, 0x80e70909,
	0x00070707, 0x805b0808, 0x801b0808, 0x80970909, 0x0043070b, 0x807b0808, 0x803b0808, 0x80d70909,
	0x00130709, 0x806b0808, 0x802b0808, 0x80b70909, 0x800b0808, 0x808b0808, 0x804b0808, 0x80f70909,
	0x00050707, 0x80570808, 0x80170808, 0x00000888, 0x0033070a, 0x80770808, 0x80370808, 0x80cf0909,
	0x000f0708, 0x80670808, 0x80270808, 0x80af0909, 0x80070808, 0x80870808, 0x80470808, 0x80ef0909,
	0x00090707, 0x805f0808, 0x801f0808, 0x809f0909, 0x0063070b, 0x807f0808, 0x803f0808, 0x80df0909,
	0x001b0709, 0x806f0808, 0x802f0808, 0x80bf0909, 0x800f0808, 0x808f0808, 0x804f0808, 0x80ff0909,
}

@(rodata, private)
INFLATE64_FIXED_DISTANCE_ENTRIES := [256]u32{
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x80010513,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0xc0010513,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x80010513,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0xc0010513,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x80010513,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0xc0010513,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x80010513,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0xc0010513,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x80010513,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0xc0010513,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x80010513,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0xc0010513,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x80010513,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0xc0010513,
	0x00010505, 0x0101050c, 0x00110508, 0x10010510, 0x00050506, 0x0401050e, 0x0041050a, 0x40010512,
	0x00030505, 0x0201050d, 0x00210509, 0x20010511, 0x00090507, 0x0801050f, 0x0081050b, 0x80010513,
	0x00020505, 0x0181050c, 0x00190508, 0x18010510, 0x00070506, 0x0601050e, 0x0061050a, 0x60010512,
	0x00040505, 0x0301050d, 0x00310509, 0x30010511, 0x000d0507, 0x0c01050f, 0x00c1050b, 0xc0010513,
}

@(private)
log2 :: proc(n: u32) -> u32 #no_bounds_check {
	if n == 0 { return 0 }
	return 31 - intrinsics.count_leading_zeros(n)
}

@(private)
deflate_round_up_divide :: proc(n, d: i32) -> i32 #no_bounds_check {
	return (n + (d - 1)) / d
}

@(private)
inflate_input_ended :: proc "contextless" (err: io.Error) -> bool {
	return err == .EOF || err == .Unexpected_EOF || err == .Short_Buffer
}

@(private)
inflate_input_error :: proc "contextless" (err: io.Error) -> Error {
	if inflate_input_ended(err) {
		return General_Error.Stream_Too_Short
	}
	return err
}

@(private)
inflate_zlib_header :: proc(z: ^compress.Context) -> (err: Error) {
	header, header_err := compress.read_data(z, [ZLIB_HEADER_SIZE]u8)
	if header_err != nil {
		return inflate_input_error(header_err)
	}
	cmf, flg := u32(header[0]), u32(header[1])
	if cmf & 0x0f != 8 {
		return General_Error.Unknown_Compression_Method
	}
	if cmf >> 4 > 7 {
		return ZLIB_Error.Unsupported_Window_Size
	}
	if flg & 0x20 != 0 {
		return ZLIB_Error.FDICT_Unsupported
	}
	if (cmf << 8 | flg) % 31 != 0 {
		return ZLIB_Error.Code_Buffer_Malformed
	}
	return nil
}

@(private)
inflate_stream_init :: proc(r: ^Reader, z: ^compress.Context, format: Format, expected_output_size: int, options: compress.Options, allocator: runtime.Allocator) -> (err: Error) {
	r^ = {}
	r.z         = z
	r.format    = format
	r.allocator = allocator
	r.limit     = -1

	if options.max_output_size < 0 {
		return General_Error.Output_Too_Short
	}
	if options.max_memory < 0 || options.chunk_size < 0 || options.progress_interval < 0 {
		return General_Error.Incompatible_Options
	}
	expected := i64(compress.declared_size(expected_output_size))
	if options.max_output_size > 0 {
		r.limit = i64(options.max_output_size)
	}
	r.declared = expected
	if expected >= 0 {
		if r.limit >= 0 && expected > r.limit {
			return General_Error.Output_Too_Short
		}
		r.limit = expected
	}
	inflate_progress_init(&r.progress, z, expected_output_size, options) or_return

	switch format {
	case .Raw, .Raw64:
	case .Zlib:
		inflate_zlib_header(z) or_return
		r.digest            = 1
		r.progress.bytes_in = ZLIB_HEADER_SIZE
	case .Gzip:
		_, header_size := inflate_gzip_header(z) or_return
		r.progress.bytes_in = i64(header_size)
	}
	inflate_decoder_init(&r.decoder, z)

	history := i64(DEFLATE64_WINDOW_SIZE if format == .Raw64 else DEFLATE_WINDOW_SIZE)
	slack   := i64((DEFLATE64_MATCH_MAX if format == .Raw64 else DEFLATE_MATCH_MAX) + INFLATE_COPY_MARGIN)
	size    := history + i64(options.chunk_size if options.chunk_size > 0 else INFLATE_CHUNK_SIZE) + slack
	sliding := true
	if r.limit >= 0 && r.limit <= size {
		size    = r.limit
		sliding = false
	}
	if options.buffer != nil {
		if sliding || i64(len(options.buffer)) < size {
			size    = i64(len(options.buffer))
			sliding = true
		}
	} else if size > i64(compress.memory_limit(options)) {
		size    = i64(compress.memory_limit(options))
		sliding = true
	}

	r.history    = int(history)
	r.high_water = max(int)
	if sliding {
		if size - slack <= history {
			return General_Error.Incompatible_Options if options.buffer != nil else General_Error.Memory_Limit_Exceeded
		}
		r.high_water = int(size - slack)
	}
	if options.buffer != nil {
		r.window = options.buffer[:size]
	} else {
		r.window      = non_zero_make([]u8, int(size), allocator) or_return
		r.owns_window = true
	}
	return nil
}

@(private)
inflate_stream_fill :: proc(r: ^Reader) -> (err: Error) {
	if r.decoder.state == .Done {
		_, header_size := inflate_gzip_header(r.z) or_return
		r.progress.bytes_in += i64(header_size)
		inflate_decoder_init(&r.decoder, r.z)
		r.written = 0
		r.flushed = 0
		r.member  = 0
		r.digest  = 0
	} else if r.written >= r.high_water {
		keep := min(r.written, r.history)
		copy(r.window, r.window[r.written - keep:r.written])
		r.written = keep
		r.flushed = keep
	}

	from     := r.written
	capacity := len(r.window)
	if r.limit >= 0 && r.limit - r.total < i64(capacity - from) {
		capacity = from + int(r.limit - r.total)
	}
	checksum := Inflate_Checksum.None
	switch r.format {
	case .Raw, .Raw64:
	case .Zlib: checksum = .Adler32
	case .Gzip: checksum = .CRC32
	}

	written: int
	output := r.window[:capacity]
	if compress.is_memory_context(r.z) {
		if r.format == .Raw64 {
			written, err = inflate_decompress(&r.decoder, output, nil, 0, 0, from, r.high_water, checksum, &r.digest, false, true, true)
		} else {
			written, err = inflate_decompress(&r.decoder, output, nil, 0, 0, from, r.high_water, checksum, &r.digest, false, false, true)
		}
	} else {
		if r.format == .Raw64 {
			written, err = inflate_decompress(&r.decoder, output, nil, 0, 0, from, r.high_water, checksum, &r.digest, true, true, true)
		} else {
			written, err = inflate_decompress(&r.decoder, output, nil, 0, 0, from, r.high_water, checksum, &r.digest, true, false, true)
		}
	}
	if inflate_overrun(&r.decoder.s) {
		err     = General_Error.Stream_Too_Short
		written = min(written, r.decoder.s.checkpoint)
	}
	if err == General_Error.Stream_Too_Short && r.decoder.s.input_err != nil {
		err = r.decoder.s.input_err
	}
	if err == General_Error.Output_Too_Short && r.declared >= 0 {
		err = General_Error.Size_Mismatch
	}
	r.written          = written
	r.total           += i64(written - from)
	r.member          += i64(written - from)
	r.z.bytes_written  = r.total
	if err != nil || r.decoder.state != .Done {
		return
	}
	r.progress.bytes_in += inflate_consumed(&r.decoder.s)

	switch r.format {
	case .Raw, .Raw64:
		if !r.decoder.pause {
			r.done = true
			break
		}
		// More blocks may follow a final one in the same part, from the next byte on. A bare sync
		// marker lacks its block header, so it can't be one: the receiver added it, drop it
		if rest := r.z.window; len(rest) == 4 && rest[0] == 0x00 && rest[1] == 0x00 && rest[2] == 0xff && rest[3] == 0xff {
			r.z.window = rest[4:]
		}
		inflate_decoder_init(&r.decoder, r.z)
	case .Zlib:
		adler, adler_err := compress.read_data(r.z, u32be)
		if adler_err != nil {
			return inflate_input_error(adler_err)
		}
		r.progress.bytes_in += size_of(u32be)
		if r.digest != u32(adler) {
			return General_Error.Checksum_Failed
		}
		r.done = true
	case .Gzip:
		trailer, trailer_err := compress.read_data(r.z, Gzip_Trailer)
		if trailer_err != nil {
			return inflate_input_error(trailer_err)
		}
		r.progress.bytes_in += size_of(Gzip_Trailer)
		if u32le(r.digest) != trailer.crc32 {
			return GZIP_Error.Payload_CRC_Invalid
		}
		if u32le(u32(r.member)) != trailer.size {
			return GZIP_Error.Payload_Length_Invalid
		}
		magic, magic_err := compress.peek_data(r.z, Gzip_Magic)
		if magic_err != nil && !inflate_input_ended(magic_err) {
			return magic_err
		}
		r.done = magic_err != nil || magic != .GZIP
	}
	if r.done && r.declared >= 0 && r.total != r.declared {
		return General_Error.Size_Mismatch
	}
	return
}

@(private)
inflate_stream_to_writer :: proc(w: io.Writer, z: ^compress.Context, format: Format, expected_output_size: int, options: compress.Options, allocator: runtime.Allocator) -> (err: Error) {
	r: Reader
	defer reader_destroy(&r)
	inflate_stream_init(&r, z, format, expected_output_size, options, allocator) or_return
	for !r.done {
		fill_err := inflate_stream_fill(&r)
		produced := r.written > r.flushed
		if produced {
			_, write_err := io.write_full(w, r.window[r.flushed:r.written])
			if write_err != nil {
				return write_err
			}
			r.flushed = r.written
		}
		if fill_err != nil {
			return fill_err
		}
		if produced || r.done {
			inflate_reader_progress(&r) or_return
		}
	}
	return nil
}

@(private)
inflate_consumed :: #force_inline proc "contextless" (s: ^Inflate) -> (consumed: i64) {
	return s.base + i64(min(s.position - int(s.bit_count >> 3), len(s.input)))
}

@(private)
inflate_progress_init :: proc(p: ^Inflate_Progress, z: ^compress.Context, expected_output_size: int, options: compress.Options) -> (err: Error) {
	p^ = {options = options, total_in = -1, total_out = -1, next = max(i64)}
	if options.progress_interval < 0 {
		return General_Error.Incompatible_Options
	}
	if options.progress == nil {
		return nil
	}
	p.total_in  = i64(compress.input_size(z))
	p.total_out = i64(compress.declared_size(expected_output_size))
	p.next = i64(compress.progress_interval(options))
	return nil
}

@(private)
inflate_progress_step :: proc(p: ^Inflate_Progress, bytes_in, bytes_out: i64) -> (err: Error) {
	if bytes_out < p.next {
		return nil
	}
	compress.report_progress(p.options, bytes_in, bytes_out, p.total_in, p.total_out) or_return
	interval := i64(compress.progress_interval(p.options))
	p.next = bytes_out + interval if interval < max(i64) - bytes_out else max(i64)
	return nil
}

@(private)
inflate_progress_mark :: proc "contextless" (p: ^Inflate_Progress) -> (mark: int) {
	return int(clamp(p.next - p.start, 0, i64(max(int))))
}

@(private, cold)
inflate_progress_block :: #force_no_inline proc(d: ^Inflate_Decoder, consumed: i64, written: int) -> (err: Error) {
	p := d.progress
	inflate_progress_step(p, p.bytes_in + consumed, p.start + i64(written)) or_return
	d.mark = inflate_progress_mark(p)
	return nil
}

@(private)
inflate_reader_progress :: proc(r: ^Reader) -> (err: Error) {
	bytes_in := r.progress.bytes_in
	if r.decoder.state != .Done {
		bytes_in += inflate_consumed(&r.decoder.s)
	}
	return compress.report_progress(r.progress.options, bytes_in, r.total - i64(r.written - r.flushed), r.progress.total_in, r.progress.total_out)
}
