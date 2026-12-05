// Decoders for PKZIP's legacy compression methods: Shrink (1), Reduce (2-5) and Implode (6).
package compress_pkzip_legacy

import "base:intrinsics"
import "base:runtime"
import "core:compress"

/*
	Copyright 2026 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	List of contributors:
		Jeroen van Rijn: Initial implementation.

	Format: PKWARE's APPNOTE.TXT, sections 5.1-5.3 (UnShrinking, Expanding, Imploding):
		https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT

	Fuzzed against hwzip, Hans Wennborg's public domain zip implementation:
		https://www.hanshq.net/zip.html
*/

// The `core:compress` error types this package returns
Error              :: compress.Error
General_Error      :: compress.General_Error
PKZIP_Legacy_Error :: compress.PKZIP_Legacy_Error

// An Implode stream's settings, from bits 1 and 2 of its zip entry's general purpose flags
Implode_Option :: enum u8 {
	Large_Window = 1,  // An 8 KiB window instead of 4 KiB
	Literal_Tree = 2,  // Huffman-coded literals, and matches of 3 bytes or more instead of 2
}
// An Implode stream's `Implode_Option`s
Implode_Options :: bit_set[Implode_Option; u8]

// Shrink's code sizes, in bits, and the size of its code table
SHRINK_MIN_CODE_SIZE      :: 9
SHRINK_MAX_CODE_SIZE      :: 13
SHRINK_TABLE_SIZE         :: 1 << SHRINK_MAX_CODE_SIZE
// The code that escapes a command: `SHRINK_INCREASE_CODE_SIZE` or `SHRINK_PARTIAL_CLEAR`
SHRINK_CONTROL_CODE       :: 256
// The first code Shrink assigns to a string
SHRINK_FIRST_FREE_CODE    :: 257
// The command that grows the code size by one bit
SHRINK_INCREASE_CODE_SIZE :: 1
// The command that frees the codes of strings no other string extends
SHRINK_PARTIAL_CLEAR      :: 2
// Ends the decoder's list of leaf codes
SHRINK_LEAF_END           :: 0xffff
#assert(compress.SHRINK_EXPANSION_MAX == SHRINK_TABLE_SIZE)

// The byte that escapes a Reduce match; followed by 0 it stands for itself
REDUCE_DLE                :: 144
// The most followers a Reduce follower set holds
REDUCE_MAX_FOLLOWERS      :: 32
// The shortest Reduce match
REDUCE_MIN_MATCH          :: 3

// The bits Implode's first-level decoding table looks up
IMPLODE_PRIMARY_BITS      :: 9
// The longest Implode Huffman code, in bits
IMPLODE_MAX_CODE_LENGTH   :: 16
// The symbols in Implode's literal, length and distance trees
IMPLODE_LITERAL_SYMBOLS   :: 256
IMPLODE_LENGTH_SYMBOLS    :: 64
IMPLODE_DISTANCE_SYMBOLS  :: 64
// The length symbol followed by an extra length byte
IMPLODE_EXTRA_LENGTH      :: 63

// A `Reader`'s default window: history plus the output of one step
READER_WINDOW_SIZE        :: 64 * 1024
// The output a `Reader` keeps for matches, Implode's largest distance
READER_HISTORY            :: 8192
// The most output one `Reader` step can produce
READER_STEP_MAX           :: SHRINK_TABLE_SIZE + 1
#assert(READER_HISTORY >= (1 << IMPLODE_DISTANCE_BITS_MAX) * IMPLODE_DISTANCE_SYMBOLS)
#assert(READER_WINDOW_SIZE - READER_STEP_MAX >= READER_HISTORY)

// The bits of an Implode distance below its Huffman-coded part, with `.Large_Window`; 6 without
IMPLODE_DISTANCE_BITS_MAX :: 7

// A streaming Shrink, Reduce or Implode decoder; set up by `reader_init_unshrink`,
// `reader_init_expand` or `reader_init_explode`
Reader :: struct {
	z:             ^compress.Context,
	src:           ^compress.Context,
	source:        compress.Context,
	streamed:      bool,
	owns_window:   bool,
	base:          i64,
	pulled:        i64,
	options:       compress.Options,
	allocator:     runtime.Allocator,
	method:        Reader_Method,
	window:        []u8,
	start:         int,
	ready:         int,
	produced:      i64,
	size:          i64,
	total_in:      i64,
	done:          bool,
	started:       bool,
	err:           Error,

	shrink:        ^Unshrink,
	code_size:     uint,
	next_free:     int,
	previous:      int,
	first_byte:    u8,

	expand:        ^Expand,
	state:         Expand_State,
	length_bits:   uint,
	length_max:    int,
	distance_mask: int,
	last:          int,
	v:             int,
	length:        int,

	trees:         ^[3]Implode_Tree,
	literal_tree:  bool,
	distance_bits: uint,
	min_match:     int,
}

@(private)
Reader_Method :: enum u8 {
	Shrink,
	Reduce,
	Implode,
}

@(private)
Unshrink :: struct {
	parent:    [SHRINK_TABLE_SIZE]u16,
	value:     [SHRINK_TABLE_SIZE]u8,
	used:      [SHRINK_TABLE_SIZE]bool,
	children:  [SHRINK_TABLE_SIZE]u16,
	leaf_next: [SHRINK_TABLE_SIZE]u16,
	free:      [SHRINK_TABLE_SIZE / 64]u64,
	leaf_head: u16,
	stack:     [SHRINK_TABLE_SIZE + 1]u8,
}

@(private)
Bits :: struct {
	buffer: u64,
	count:  u64,
}

@(private)
Out :: struct {
	data:     [^]u8,
	at:       int,
	capacity: int,
}

@(private)
Unshrink_Cache :: struct {
	position: [SHRINK_TABLE_SIZE]int,
	length:   [SHRINK_TABLE_SIZE]u16,
}

@(private)
Expand :: struct {
	followers:  [256][REDUCE_MAX_FOLLOWERS]u8,
	counts:     [256]u8,
	index_bits: [256]u8,
}

@(private)
Expand_State :: enum {
	Literal,
	DLE,
	Length,
	Distance,
}

@(private)
Implode_Tree :: struct {
	table:   [1 << IMPLODE_PRIMARY_BITS]u16,
	first:   [IMPLODE_MAX_CODE_LENGTH + 1]int,
	count:   [IMPLODE_MAX_CODE_LENGTH + 1]int,
	offset:  [IMPLODE_MAX_CODE_LENGTH + 1]int,
	symbols: [IMPLODE_LITERAL_SYMBOLS]u8,
}

@(private)
Output_Progress :: struct {
	options:   compress.Options,
	base:      i64,
	pulled:    i64,
	total_in:  i64,
	total_out: i64,
	interval:  int,
	mark:      int,
}

@(private)
check_options :: proc "contextless" (options: compress.Options) -> (err: Error) {
	if options.max_output_size < 0 || options.max_memory < 0 || options.chunk_size < 0 || options.progress_interval < 0 {
		return General_Error.Incompatible_Options
	}
	return nil
}

@(private)
progress_begin :: proc(p: ^Output_Progress, z: ^compress.Context, expected: int, options: compress.Options) {
	p^ = {options = options, total_in = -1, total_out = i64(expected), mark = max(int)}
	if options.progress == nil {
		return
	}
	p.total_in = i64(compress.input_size(z))
	p.interval = compress.progress_interval(options)
	p.mark     = p.interval
	p.base     = i64(len(z.window)) + i64(z.num_bits / 8)
}

@(private)
progress_report :: proc(p: ^Output_Progress, z: ^compress.Context, written: int, bits: u64) -> (err: Error) {
	p.mark = written + p.interval if p.interval < max(int) - written else max(int)
	consumed := p.base + p.pulled - i64(len(z.window)) - i64(bits / 8)
	return compress.report_progress(p.options, consumed, i64(written), p.total_in, p.total_out)
}

@(private)
refill_bits :: proc(z: ^compress.Context, pulled: ^i64) -> (err: Error) #no_bounds_check {
	for z.num_bits <= 56 {
		if len(z.window) == 0 {
			refill_err := compress.refill_window(z, 1)
			pulled^ += i64(len(z.window))
			if refill_err == .EOF {
				return nil
			}
			if refill_err != nil {
				return refill_err
			}
		}
		z.code_buffer |= u64(z.window[0]) << z.num_bits
		z.window       = z.window[1:]
		z.num_bits    += 8
	}
	return nil
}

@(private)
read_bits :: #force_inline proc(z: ^compress.Context, pulled: ^i64, count: uint) -> (value: int, available: bool, err: Error) #no_bounds_check {
	if z.num_bits < u64(count) {
		refill_bits(z, pulled) or_return
		if z.num_bits < u64(count) {
			return 0, false, nil
		}
	}
	value = int(z.code_buffer & (u64(1) << count - 1))
	z.code_buffer >>= count
	z.num_bits     -= u64(count)
	return value, true, nil
}

@(private)
read_bits_required :: #force_inline proc(z: ^compress.Context, pulled: ^i64, count: uint) -> (value: int, err: Error) {
	available: bool
	value, available = read_bits(z, pulled, count) or_return
	if !available {
		return 0, General_Error.Stream_Too_Short
	}
	return
}

@(private)
bits_refill :: #force_inline proc(z: ^compress.Context, pulled: ^i64, b: ^Bits) -> (err: Error) #no_bounds_check {
	if len(z.window) >= 8 && b.count <= 56 {
		bytes := (64 - b.count) >> 3
		total := b.count + bytes << 3
		value := u64(intrinsics.unaligned_load((^u64le)(raw_data(z.window)))) << b.count
		if total < 64 {
			value &= u64(1) << total - 1
		}
		b.buffer |= value
		b.count   = total
		z.window  = z.window[bytes:]
		return nil
	}
	z.code_buffer = b.buffer
	z.num_bits    = b.count
	err = refill_bits(z, pulled)
	b.buffer = z.code_buffer
	b.count  = z.num_bits
	return
}

@(private)
bits_hand_back :: proc(z: ^compress.Context, b: ^Bits) {
	compress.rewind(z, int(b.count / 8))
	z.code_buffer = 0
	z.num_bits    = 0
}

@(private)
bits_read :: #force_inline proc(z: ^compress.Context, pulled: ^i64, b: ^Bits, count: uint) -> (value: int, available: bool, err: Error) #no_bounds_check {
	if b.count < u64(count) {
		bits_refill(z, pulled, b) or_return
		if b.count < u64(count) {
			return 0, false, nil
		}
	}
	value = int(b.buffer & (u64(1) << count - 1))
	b.buffer >>= count
	b.count   -= u64(count)
	return value, true, nil
}
