package compress_deflate

import "base:intrinsics"
import "core:compress"
import "core:hash"
import "core:io"

// Compresses a byte slice to raw Deflate, into a slice or a dynamic array
compress_raw  :: proc{compress_raw_to_slice,  compress_raw_to_dynamic}
// Compresses a byte slice to a zlib stream, into a slice or a dynamic array
compress_zlib :: proc{compress_zlib_to_slice, compress_zlib_to_dynamic}
// Compresses a byte slice to a single-member gzip file, into a slice or a dynamic array
compress_gzip :: proc{compress_gzip_to_slice, compress_gzip_to_dynamic}

// Returns the most bytes raw Deflate output can take for an input size, at any level, or -1 if
// the size is negative or above `DEFLATE_INPUT_MAX`
compress_raw_bound :: proc(len: int) -> int {
	if len < 0 || len > DEFLATE_INPUT_MAX {
		return -1
	}
	raw_per_block := int(deflate_round_up_divide(DEFLATE_BLOCK_MAX, DEFLATE_RAW_BLOCK_SIZE))
	blocks        := max((len + DEFLATE_BLOCK_MAX - 1) / DEFLATE_BLOCK_MAX, 1)
	return len + blocks * (5 * raw_per_block + 8) + 2 + 4 + 16
}

// Returns the most bytes a zlib stream can take for an input size, as `compress_raw_bound`
compress_zlib_bound :: proc(len: int) -> int {
	return compress_raw_bound(len)
}

// Returns the most bytes a gzip file can take for an input size, or -1 if it's out of range
compress_gzip_bound :: proc(len: int) -> int {
	bound := compress_raw_bound(len)
	if bound < 0 {
		return -1
	}
	return bound + size_of(Gzip_Header) + size_of(Gzip_Trailer)
}

/*
Compresses a byte slice to raw Deflate into a dynamic array

*Allocates Using Provided Allocator*

Inputs:
- output: Replaced by the compressed data; emptied on error
- input: The data to compress
- level: (default: .Default)
- options: Caps the output size and working memory, and reports progress (default: {})
- strategy: Tunes matching and Huffman coding; see `Strategy` (default: .Default)
- allocator: For the compressor's state, and for `output` if it has no allocator yet
  (default: context.allocator)

Returns:
- err: `.Output_Too_Short` if the output limit is too small, `.Memory_Limit_Exceeded`,
  `.Incompatible_Options` if `output` is nil, the input too large, `strategy` unknown or an option
  negative, `.Canceled`, an allocation error, or `nil`
*/
compress_raw_to_dynamic :: proc(output: ^[dynamic]u8, input: []u8, level := Deflate_Level.Default, options: compress.Options = {}, strategy := Strategy.Default, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator
	return deflate_to_dynamic(output, input, level, options, strategy, compress_raw_bound(len(input)), compress_raw_to_slice)
}

/*
Compresses a byte slice to a zlib stream into a dynamic array

*Allocates Using Provided Allocator*

Inputs:
- output: Replaced by the compressed data; emptied on error
- input: The data to compress
- level: (default: .Default)
- options: Caps the output size and working memory, and reports progress (default: {})
- strategy: Tunes matching and Huffman coding; see `Strategy` (default: .Default)
- allocator: For the compressor's state, and for `output` if it has no allocator yet
  (default: context.allocator)

Returns:
- err: As `compress_raw_to_dynamic`
*/
compress_zlib_to_dynamic :: proc(output: ^[dynamic]u8, input: []u8, level := Deflate_Level.Default, options: compress.Options = {}, strategy := Strategy.Default, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator
	return deflate_to_dynamic(output, input, level, options, strategy, compress_zlib_bound(len(input)), compress_zlib_to_slice)
}

/*
Compresses a byte slice to a single-member gzip file into a dynamic array

The header records no file name or time, and `.Unknown` as the OS.

*Allocates Using Provided Allocator*

Inputs:
- output: Replaced by the compressed data; emptied on error
- input: The data to compress
- level: (default: .Default)
- options: Caps the output size and working memory, and reports progress (default: {})
- strategy: Tunes matching and Huffman coding; see `Strategy` (default: .Default)
- allocator: For the compressor's state, and for `output` if it has no allocator yet
  (default: context.allocator)

Returns:
- err: As `compress_raw_to_dynamic`
*/
compress_gzip_to_dynamic :: proc(output: ^[dynamic]u8, input: []u8, level := Deflate_Level.Default, options: compress.Options = {}, strategy := Strategy.Default, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator
	return deflate_to_dynamic(output, input, level, options, strategy, compress_gzip_bound(len(input)), compress_gzip_to_slice)
}

/*
Compresses a byte slice to raw Deflate into a slice

An `output` of at least `compress_raw_bound(len(input))` bytes always fits. A shorter one is
filled through a scratch block allocated with `context.allocator`.

Inputs:
- s: The compressor's state; see `Deflate`
- output: The buffer to compress into; `options.max_output_size` can shorten it
- input: The data to compress
- level: (default: .Default)
- options: Caps the output size and working memory, and reports progress (default: {})
- strategy: Tunes matching and Huffman coding; see `Strategy` (default: .Default)

Returns:
- written: The compressed size
- err: `.Output_Too_Short`, `.Memory_Limit_Exceeded` if the scratch block is over the memory
  limit, `.Incompatible_Options` if `s` is nil, the input too large, `strategy` unknown or an
  option negative, `.Canceled`, an allocation error, or `nil`
*/
compress_raw_to_slice :: proc(s: ^Deflate, output, input: []u8, level := Deflate_Level.Default, options: compress.Options = {}, strategy := Strategy.Default) -> (written: int, err: Error) {
	output := output
	output  = deflate_check_arguments(s, output, compress_raw_bound(len(input)), options, strategy) or_return
	q := output

	s.bit_buffer = 0
	s.bit_count  = 0
	deflate_compress(s, output, &q, input, level, options, strategy) or_return
	return deflate_finish_slice(output, q, input, options)
}

/*
Compresses a byte slice to a zlib stream into a slice

An `output` of at least `compress_zlib_bound(len(input))` bytes always fits. A shorter one is
filled through a scratch block allocated with `context.allocator`.

Inputs:
- s: The compressor's state; see `Deflate`
- output: The buffer to compress into; `options.max_output_size` can shorten it
- input: The data to compress
- level: (default: .Default)
- options: Caps the output size and working memory, and reports progress (default: {})
- strategy: Tunes matching and Huffman coding; see `Strategy` (default: .Default)

Returns:
- written: The compressed size
- err: As `compress_raw_to_slice`
*/
compress_zlib_to_slice :: proc(s: ^Deflate, output, input: []u8, level := Deflate_Level.Default, options: compress.Options = {}, strategy := Strategy.Default) -> (written: int, err: Error) {
	output := output
	output  = deflate_check_arguments(s, output, compress_zlib_bound(len(input)), options, strategy) or_return
	if len(output) < ZLIB_HEADER_SIZE {
		return 0, General_Error.Output_Too_Short
	}
	p: i32 = 0
	a: u32 = 0
	q := output

	s.bit_buffer = 0
	s.bit_count = 0
	header := deflate_zlib_header(level)
	deflate_put_bits(&q, s, i32(header[0]), 8)
	deflate_put_bits(&q, s, i32(header[1]), 8)
	deflate_compress(s, output, &q, input, level, options, strategy) or_return
	if len(q) < size_of(u32be) {
		return 0, General_Error.Output_Too_Short
	}

	// append adler checksum
	a = hash.adler32(input)
	for p = 0; p < 4; p += 1 {
		deflate_put_bits(&q, s, i32((a >> 24) & 0xFF), 8)
		a <<= 8
	}
	return deflate_finish_slice(output, q, input, options)
}

/*
Compresses a byte slice to a single-member gzip file into a slice

The header records no file name or time, and `.Unknown` as the OS. An `output` of at least
`compress_gzip_bound(len(input))` bytes always fits. A shorter one is filled through a scratch
block allocated with `context.allocator`.

Inputs:
- s: The compressor's state; see `Deflate`
- output: The buffer to compress into; `options.max_output_size` can shorten it
- input: The data to compress
- level: (default: .Default)
- options: Caps the output size and working memory, and reports progress (default: {})
- strategy: Tunes matching and Huffman coding; see `Strategy` (default: .Default)

Returns:
- written: The compressed size
- err: As `compress_raw_to_slice`
*/
compress_gzip_to_slice :: proc(s: ^Deflate, output, input: []u8, level := Deflate_Level.Default, options: compress.Options = {}, strategy := Strategy.Default) -> (written: int, err: Error) {
	output := output
	output  = deflate_check_arguments(s, output, compress_gzip_bound(len(input)), options, strategy) or_return
	if len(output) < size_of(Gzip_Header) {
		return 0, General_Error.Output_Too_Short
	}

	intrinsics.unaligned_store((^Gzip_Header)(raw_data(output)), deflate_gzip_header(level))
	q := output[size_of(Gzip_Header):]

	s.bit_buffer = 0
	s.bit_count  = 0
	deflate_compress(s, output, &q, input, level, options, strategy) or_return
	if len(q) < size_of(Gzip_Trailer) {
		return 0, General_Error.Output_Too_Short
	}

	trailer := Gzip_Trailer{
		crc32 = u32le(hash.crc32(input)),
		size  = u32le(u32(len(input))),
	}
	intrinsics.unaligned_store((^Gzip_Trailer)(raw_data(q)), trailer)
	q = q[size_of(Gzip_Trailer):]
	return deflate_finish_slice(output, q, input, options)
}

/*
Sets up a `Writer` that compresses to an `io.Writer`

The window holds twice the history plus a block and its lookahead, and `options.chunk_size`
(default `DEFLATE_CHUNK_SIZE`) more, within `options.max_memory`; `options.buffer` replaces it.

*Allocates Using Provided Allocator*

Inputs:
- dw: The writer; it's cleared first
- w: Where the compressed stream goes; it's never closed
- format: `.Raw`, `.Zlib`, `.Gzip` or `.Raw64`
- level: Clamped to `.Stored` through `.Best` (default: .Default)
- options: Caps the working memory, sets the buffer size, and reports progress (default: {})
- strategy: Tunes matching and Huffman coding; see `Strategy` (default: .Default)
- allocator: (default: context.allocator)

Returns:
- err: `.Incompatible_Options` if `format` or `strategy` is unknown, an option negative or
  `options.buffer` too small, `.Memory_Limit_Exceeded`, an allocation error, or `nil`; on error `dw`
  is destroyed
*/
writer_init :: proc(dw: ^Writer, w: io.Writer, format: Format, level := Deflate_Level.Default, options: compress.Options = {}, strategy := Strategy.Default, allocator := context.allocator) -> (err: Error) {
	dw^ = {}
	dw.format    = format
	dw.strategy  = strategy
	dw.level     = clamp(level, Deflate_Level.Stored, Deflate_Level.Best)
	dw.allocator = allocator
	dw.options   = options
	defer dw.err = err
	defer if err != nil {
		writer_destroy(dw)
	}

	if format > .Raw64 || strategy > .Fixed || options.max_output_size < 0 || options.max_memory < 0 || options.chunk_size < 0 || options.progress_interval < 0 {
		return General_Error.Incompatible_Options
	}
	history   := DEFLATE64_WINDOW_SIZE if format == .Raw64 else DEFLATE_WINDOW_SIZE
	state     := size_of(Deflate64) if format == .Raw64 else size_of(Deflate)
	minimum   := 2 * history + DEFLATE_BLOCK_MAX + DEFLATE_LOOKAHEAD
	out_size  := compress_gzip_bound(DEFLATE_BLOCK_MAX)
	available := compress.memory_limit(options) - state - out_size
	if options.buffer != nil {
		if len(options.buffer) < minimum {
			return General_Error.Incompatible_Options
		}
		dw.window = options.buffer
	} else if available < minimum {
		return General_Error.Memory_Limit_Exceeded
	}

	if format == .Raw64 {
		dw.state64 = new(Deflate64, allocator) or_return
	} else {
		dw.state = new(Deflate, allocator) or_return
	}
	dw.out = non_zero_make([]u8, out_size, allocator) or_return
	if dw.window == nil {
		size := min(minimum + (options.chunk_size if options.chunk_size > 0 else DEFLATE_CHUNK_SIZE), available)
		dw.window      = non_zero_make([]u8, size, allocator) or_return
		dw.owns_window = true
	}
	deflate_writer_start(dw, w)
	return nil
}

/*
Compresses data into a `Writer`, writing whole blocks out as they fill

Inputs:
- dw: The writer
- data: The data to compress

Returns:
- n: The bytes taken
- err: `.Closed` after `writer_finish`, the `io.Writer`'s error, `.Canceled`, an earlier error,
  or `nil`
*/
writer_write :: proc(dw: ^Writer, data: []u8) -> (n: int, err: Error) {
	if dw.err != nil {
		return 0, dw.err
	}
	if dw.finished {
		return 0, io.Error.Closed
	}
	defer dw.err = err
	for n < len(data) {
		if dw.filled == len(dw.window) {
			if dw.format == .Raw64 {
				deflate_writer_slide(dw, dw.state64)
			} else {
				deflate_writer_slide(dw, dw.state)
			}
		}
		k := copy(dw.window[dw.filled:], data[n:])
		deflate_writer_digest(dw, data[n:][:k])
		dw.filled += k
		dw.total  += i64(k)
		n         += k
		if dw.format == .Raw64 {
			deflate_writer_blocks(dw, dw.state64) or_return
		} else {
			deflate_writer_blocks(dw, dw.state) or_return
		}
	}
	return
}

/*
Compresses everything a `Writer` holds and ends it with an empty stored block, so a decoder can
produce all of it; flushing often costs compression

Inputs:
- dw: The writer

Returns:
- err: `.Closed` after `writer_finish`, the `io.Writer`'s error, `.Canceled`, an earlier error,
  or `nil`
*/
writer_flush :: proc(dw: ^Writer) -> (err: Error) {
	if dw.err != nil {
		return dw.err
	}
	if dw.finished {
		return io.Error.Closed
	}
	defer dw.err = err
	if dw.format == .Raw64 {
		return deflate_writer_sync(dw, dw.state64)
	}
	return deflate_writer_sync(dw, dw.state)
}

/*
Compresses the rest of a `Writer`'s data and writes the final block and the zlib or gzip trailer

It doesn't close the `io.Writer` or free the writer; `writer_destroy` does the latter.

Inputs:
- dw: The writer

Returns:
- err: The `io.Writer`'s error, `.Canceled`, an earlier error, or `nil`; `nil` once finished
*/
writer_finish :: proc(dw: ^Writer) -> (err: Error) {
	if dw.err != nil {
		return dw.err
	}
	if dw.finished {
		return nil
	}
	defer dw.err = err
	if dw.format == .Raw64 {
		deflate_writer_end(dw, dw.state64) or_return
	} else {
		deflate_writer_end(dw, dw.state) or_return
	}
	dw.finished = true
	return nil
}

// Returns an `io.Stream` over a `Writer`: write, flush, close finishes and destroy frees it
writer_to_stream :: proc(dw: ^Writer) -> (s: io.Stream) {
	s.data      = dw
	s.procedure = deflate_writer_stream_proc
	return
}

// Frees a `Writer`'s state and buffers, but not a buffer from `options.buffer`; it doesn't finish it
writer_destroy :: proc(dw: ^Writer) {
	if dw.owns_window {
		delete(dw.window, dw.allocator)
	}
	delete(dw.out, dw.allocator)
	free(dw.state, dw.allocator)
	free(dw.state64, dw.allocator)
	dw.state       = nil
	dw.state64     = nil
	dw.window      = nil
	dw.out         = nil
	dw.owns_window = false
}

@(private)
deflate_count_max :: proc(n: u32) -> u32 #no_bounds_check {
	return ((n + 3) / 4 + 3) &~ 3
}

@(private)
deflate_next_power_of_two :: proc(n: i32) -> i32 #no_bounds_check {
	return i32(1) << (log2(u32(n - 1)) + 1)
}

@(private)
deflate_load_u32 :: proc(b: []u8) -> u32 #no_bounds_check {
	return intrinsics.unaligned_load((^u32)(raw_data(b)))
}

@(private)
deflate_load_u64 :: proc(b: []u8) -> u64 #no_bounds_check {
	return intrinsics.unaligned_load((^u64)(raw_data(b)))
}

@(private)
deflate_first_difference :: proc(x: u64) -> i32 #no_bounds_check {
	when ODIN_ENDIAN == .Little {
		return i32(intrinsics.count_trailing_zeros(x) >> 3)
	} else {
		return i32(intrinsics.count_leading_zeros(x) >> 3)
	}
}

@(private)
deflate_hash32 :: proc(b: []u8, $BITS: u32) -> u32 #no_bounds_check {
	n := deflate_load_u32(b)
	return (n * 0x9E377989) >> (32 - BITS)
}

@(private)
deflate_hash24 :: proc(b: []u8) -> u32 #no_bounds_check {
	n := u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16
	return (n * 0x9E377989) >> (32 - DEFLATE_HASH3_BITS)
}

@(private)
deflate_put_bits :: proc(destination: ^[]u8, s: ^$S, code: i32, bit_count: i32) #no_bounds_check {
	deflate_put_bits_u64(destination, &s.bit_buffer, &s.bit_count, u64(u32(code)), bit_count)
}

@(private)
deflate_put_bits_u64 :: #force_inline proc(destination: ^[]u8, bit_buffer: ^u64, bit_count: ^i32, code: u64, count: i32) #no_bounds_check {
	assert(bit_count^ + count <= 64)
	bit_buffer^ |= code << u64(bit_count^)
	bit_count^ += count
	if len(destination) >= 8 {
		intrinsics.unaligned_store((^u64le)(raw_data(destination^)), u64le(bit_buffer^))
		bytes := bit_count^ >> 3
		destination^ = destination[bytes:]
		bit_buffer^ >>= u64(bytes << 3)
		bit_count^ &= 7
		return
	}
	for bit_count^ >= 8 {
		destination[0] = u8(bit_buffer^)
		bit_buffer^ >>= 8
		bit_count^ -= 8
		destination^ = destination[1:]
	}
}

@(private)
deflate_heap_sift_down :: proc(heap: []u32, len: u32, node: u32) #no_bounds_check {
	c: u32
	p := node
	v := heap[node]
	for {
		c = (p << 1) + 1
		if !(c < len) { break }
		if c + 1 < len && heap[c + 1] > heap[c] { c += 1 }
		if v >= heap[c] { break }
		heap[p] = heap[c]
		p = c
	}
	heap[p] = v
}

@(private)
deflate_heap_array :: proc(heap: []u32, len: u32) #no_bounds_check {
	for node := len >> 1; node >= 1; node -= 1 {
		deflate_heap_sift_down(heap, len, node - 1)
	}
}

@(private)
deflate_heap_sort :: proc(heap: []u32) #no_bounds_check {
	n := u32(len(heap))
	deflate_heap_array(heap, n) // the heap is 0-based (the C original does `A--`)
	for n >= 2 {
		n -= 1
		swap := heap[n]
		heap[n] = heap[0]
		heap[0] = swap
		deflate_heap_sift_down(heap, n, 0)
	}
}

@(private)
deflate_sort_symbols :: proc(frequencies: []u32, lengths: []u8, sorted_symbols: []u32) -> u32 #no_bounds_check {
	symbol_count := u32(len(frequencies))
	counts: [DEFLATE_COUNT_MAX]u32
	count_max := deflate_count_max(symbol_count)
	used_symbols: u32 = 0
	symbol, i: u32
	for symbol = 0; symbol < symbol_count; symbol += 1 {
		counts[frequencies[symbol] if frequencies[symbol] < count_max - 1 else count_max - 1] += 1
	}
	for i = 1; i < count_max; i += 1 {
		count := counts[i]
		counts[i] = used_symbols
		used_symbols += count
	}
	for symbol = 0; symbol < symbol_count; symbol += 1 {
		frequency := frequencies[symbol]
		if frequency != 0 {
			index := frequency if frequency < count_max - 1 else count_max - 1
			sorted_symbols[counts[index]] = symbol | (frequency << DEFLATE_SYMBOL_BITS)
			counts[index] += 1
		} else {
			lengths[symbol] = 0
		}
	}
	deflate_heap_sort(sorted_symbols[counts[count_max - 2]:counts[count_max - 1]])
	return used_symbols
}

@(private)
deflate_build_tree :: proc(items: []u32) #no_bounds_check {
	symbol_count := u32(len(items))
	i, b, e: u32
	for {
		m, n, frequency_sum: u32
		if i != symbol_count && (b == e || (items[i] >> DEFLATE_SYMBOL_BITS) <= (items[b] >> DEFLATE_SYMBOL_BITS)) {
			m = i
			i += 1
		} else {
			m = b
			b += 1
		}
		if i != symbol_count && (b == e || (items[i] >> DEFLATE_SYMBOL_BITS) <= (items[b] >> DEFLATE_SYMBOL_BITS)) {
			n = i
			i += 1
		} else {
			n = b
			b += 1
		}

		frequency_sum = (items[m] &~ DEFLATE_SYMBOL_MASK) + (items[n] &~ DEFLATE_SYMBOL_MASK)
		items[m] = (items[m] & DEFLATE_SYMBOL_MASK) | (e << DEFLATE_SYMBOL_BITS)
		items[n] = (items[n] & DEFLATE_SYMBOL_MASK) | (e << DEFLATE_SYMBOL_BITS)
		items[e] = (items[e] & DEFLATE_SYMBOL_MASK) | frequency_sum
		e += 1
		if !(symbol_count - e > 1) { break }
	}
}

@(private)
deflate_generate_length_counts :: proc(items: []u32, root: u32, length_counts: []u32, max_code_length: u32) #no_bounds_check {
	n: i32
	i: u32
	for i = 0; i <= max_code_length; i += 1 {
		length_counts[i] = 0
	}
	length_counts[1] = 2

	items[root] &= DEFLATE_SYMBOL_MASK
	for n = i32(root) - 1; n >= 0; n -= 1 {
		p := items[n] >> DEFLATE_SYMBOL_BITS
		pdepth := items[p] >> DEFLATE_SYMBOL_BITS
		depth := pdepth + 1
		len := depth

		items[n] = (items[n] & DEFLATE_SYMBOL_MASK) | (depth << DEFLATE_SYMBOL_BITS)
		if len >= max_code_length {
			len = max_code_length
			for { // do len--; while (!len_cnt[len]);
				len -= 1
				if length_counts[len] != 0 { break }
			}
		}
		length_counts[len] -= 1
		length_counts[len + 1] += 2
	}
}

@(private)
deflate_generate_codes :: proc(items: []u32, lengths: []u8, length_counts: []u32, max_code_word_length: u32) #no_bounds_check {
	symbol_count := u32(len(lengths))
	i, symbol, len: u32
	next_code: [DEFLATE_CODE_LENGTH_MAX + 1]u32
	for i, len = 0, max_code_word_length; len >= 1; len -= 1 {
		count := length_counts[len]
		for count != 0 { // while (cnt--)
			count -= 1
			lengths[items[i] & DEFLATE_SYMBOL_MASK] = u8(len)
			i += 1
		}
	}
	next_code[0] = 0
	next_code[1] = 0
	for len = 2; len <= max_code_word_length; len += 1 {
		next_code[len] = (next_code[len - 1] + length_counts[len - 1]) << 1
	}
	for symbol = 0; symbol < symbol_count; symbol += 1 {
		items[symbol] = next_code[lengths[symbol]]
		next_code[lengths[symbol]] += 1
	}
}

@(private)
deflate_reverse_bits :: proc(c: u32, n: u8) -> u32 #no_bounds_check {
	c := c
	c = ((c & 0x5555) << 1) | ((c & 0xAAAA) >> 1)
	c = ((c & 0x3333) << 2) | ((c & 0xCCCC) >> 2)
	c = ((c & 0x0F0F) << 4) | ((c & 0xF0F0) >> 4)
	c = ((c & 0x00FF) << 8) | ((c & 0xFF00) >> 8)
	return c >> (16 - u32(n))
}

@(private)
deflate_huffman :: proc(lengths: []u8, codes: []u32, frequencies: []u32, max_code_length: u32) #no_bounds_check {
	c: u32
	symbol_count := u32(len(frequencies))
	items := codes
	length_counts: [DEFLATE_CODE_LENGTH_MAX + 1]u32
	used_symbols := deflate_sort_symbols(frequencies, lengths, items)
	if used_symbols == 0 {
		codes[0]   = 0
		lengths[0] = 1
		codes[1]   = 1
		lengths[1] = 1
		return
	}
	if used_symbols == 1 {
		s := items[0] & DEFLATE_SYMBOL_MASK
		i := s if s != 0 else 1
		codes[0] = 0
		lengths[0] = 1
		codes[i] = 1
		lengths[i] = 1
		return
	}
	deflate_build_tree(items[:used_symbols])
	deflate_generate_length_counts(items, used_symbols - 2, length_counts[:], max_code_length)
	deflate_generate_codes(items, lengths[:symbol_count], length_counts[:], max_code_length)
	for c = 0; c < symbol_count; c += 1 {
		codes[c] = deflate_reverse_bits(codes[c], lengths[c])
	}
}

@(private)
deflate_precode :: proc(count: ^Deflate_Symbol_Count, frequencies: []u32, items: []u32, literal_lengths, distance_lengths: []u8) #no_bounds_check {
	at := items
	run_start: u32 = 0

	total: u32 = 0
	lengths: [DEFLATE_LITERAL_SYMBOLS + DEFLATE_DISTANCE_SYMBOLS]u8
	for count.literals = DEFLATE_LITERAL_SYMBOLS; count.literals > 257; count.literals -= 1 {
		if literal_lengths[count.literals - 1] != 0 { break }
	}
	for count.distances = DEFLATE_DISTANCE_SYMBOLS; count.distances > 1; count.distances -= 1 {
		if distance_lengths[count.distances - 1] != 0 { break }
	}

	total = u32(count.literals + count.distances)
	copy(lengths[:], literal_lengths[:count.literals])
	copy(lengths[count.literals:], distance_lengths[:count.distances])
	for {
		len := u32(lengths[run_start])
		run_end := run_start
		for {
			run_end += 1
			if !(run_end != total && len == u32(lengths[run_end])) { break }
		}
		if len == 0 {
			for (run_end - run_start) >= 11 {
				n := (run_end - run_start) - 11
				extra_bits := n if n < 0x7f else 0x7f
				frequencies[18] += 1
				at[0] = 18 | (extra_bits << 5)
				at = at[1:]
				run_start += 11 + extra_bits
			}
			if (run_end - run_start) >= 3 {
				n := (run_end - run_start) - 3
				extra_bits := n if n < 0x7 else 0x7
				frequencies[17] += 1
				at[0] = 17 | (extra_bits << 5)
				at = at[1:]
				run_start += 3 + extra_bits
			}
		} else if (run_end - run_start) >= 4 {
			frequencies[len] += 1
			at[0] = len
			at = at[1:]
			run_start += 1
			for {
				extra_bits := (run_end - run_start) - 3
				extra_bits = extra_bits if extra_bits < 0x03 else 0x03
				at[0] = 16 | (extra_bits << 5)
				at = at[1:]
				run_start += 3 + extra_bits
				frequencies[16] += 1
				if !((run_end - run_start) >= 3) { break }
			}
		}
		for run_start != run_end {
			frequencies[len] += 1
			at[0] = len
			at = at[1:]
			run_start += 1
		}
		if run_start == total { break }
	}
	count.items = i32(len(items) - len(at))
}

@(private)
deflate_match_codes :: proc(match_codes: ^Deflate_Match_Codes, distance: i32, len: i32, $D64: bool) #no_bounds_check {
	when D64 {
		assert(len <= DEFLATE64_MATCH_MAX)
		assert(distance <= DEFLATE64_DISTANCE_MAX)
		if len > DEFLATE64_LONG_MATCH {
			match_codes.length_slot = 28
		} else if len == DEFLATE64_LONG_MATCH {
			match_codes.length_slot = 27
		} else {
			match_codes.length_slot = i32(DEFLATE_LENGTH_SLOT[len])
		}
	} else {
		assert(len <= 258)
		assert(distance <= 32768)
		match_codes.length_slot = i32(DEFLATE_LENGTH_SLOT[len])
	}
	match_codes.length_code = 257 + match_codes.length_slot
	assert(match_codes.length_code <= 285)

	match_codes.distance_extra = i32(log2(u32(deflate_next_power_of_two(distance) >> 2)))
	match_codes.distance_code = (((match_codes.distance_extra + 1) << 1) + (1 if distance > i32(DEFLATE_DISTANCE_EXTRA_MAX[match_codes.distance_extra]) else 0)) if match_codes.distance_extra != 0 else distance - 1
}

@(private)
deflate_block_type :: proc(frequencies: ^Deflate_Frequency, lengths: ^Deflate_Lengths, block_length: i32, precode_count: i32, precode_frequencies: []u32, precode_lengths: []u8, $D64: bool) -> Deflate_Block_Type #no_bounds_check {
	dynamic_cost, stored_cost, fixed_cost := deflate_block_costs(frequencies, lengths, block_length, precode_count, precode_frequencies, precode_lengths, D64)
	when !SMALL_INPUT_OPTIMIZATION {
		_ = fixed_cost
	} else {
		if fixed_cost < dynamic_cost {
			return .Fixed if fixed_cost < stored_cost else .Stored
		}
	}
	return .Dynamic if dynamic_cost < stored_cost else .Stored
}

@(private)
deflate_stored_cost :: #force_inline proc(block_length: i32) -> i32 {
	return 8 * (5 * deflate_round_up_divide(block_length, DEFLATE_RAW_BLOCK_SIZE) + block_length + 1 + 2)
}

@(private)
deflate_fixed_cost :: proc(frequencies: ^Deflate_Frequency, $D64: bool) -> (fixed_cost: i32) #no_bounds_check {
	DISTANCE_SYMBOLS :: 32 when D64 else 30
	when D64 {
		length_extra_bits := &DEFLATE64_LENGTH_EXTRA_BITS
	} else {
		length_extra_bits := &DEFLATE_LENGTH_EXTRA_BITS
	}
	fixed_cost = i32(DEFLATE_FIXED_LITERAL_LENGTH[DEFLATE_END_OF_BLOCK])
	for symbol in 0..<256 {
		fixed_cost += i32(frequencies.literal[symbol] * u32(DEFLATE_FIXED_LITERAL_LENGTH[symbol]))
	}
	for symbol in 257..<286 {
		fixed_cost += i32(frequencies.literal[symbol] * u32(i32(length_extra_bits[symbol - 257]) + i32(DEFLATE_FIXED_LITERAL_LENGTH[symbol])))
	}
	for symbol in 0..<DISTANCE_SYMBOLS {
		fixed_cost += i32(frequencies.distance[symbol] * u32(i32(DEFLATE_DISTANCE_EXTRA_BITS[symbol]) + 5))
	}
	return
}

@(private)
deflate_block_costs :: proc(frequencies: ^Deflate_Frequency, lengths: ^Deflate_Lengths, block_length: i32, precode_count: i32, precode_frequencies: []u32, precode_lengths: []u8, $D64: bool) -> (dynamic_cost, stored_cost, fixed_cost: i32) #no_bounds_check {
	DISTANCE_SYMBOLS :: 32 when D64 else 30
	when D64 {
		length_extra_bits := &DEFLATE64_LENGTH_EXTRA_BITS
	} else {
		length_extra_bits := &DEFLATE_LENGTH_EXTRA_BITS
	}
	symbol: i32 = 0

	dynamic_cost += 5 + 5 + 4 + (3 * precode_count)
	for symbol = 0; symbol < DEFLATE_PRECODE_SYMBOLS; symbol += 1 {
		dynamic_cost += i32(precode_frequencies[symbol] * u32(i32(DEFLATE_PRECODE_EXTRA_BITS[symbol]) + i32(precode_lengths[symbol])))
	}
	for symbol = 0; symbol < 256; symbol += 1 {
		dynamic_cost += i32(frequencies.literal[symbol] * u32(lengths.literal[symbol]))
	}
	dynamic_cost += i32(lengths.literal[DEFLATE_END_OF_BLOCK])
	for symbol = 257; symbol < 286; symbol += 1 {
		dynamic_cost += i32(frequencies.literal[symbol] * u32(i32(length_extra_bits[symbol - 257]) + i32(lengths.literal[symbol])))
	}
	for symbol = 0; symbol < DISTANCE_SYMBOLS; symbol += 1 {
		dynamic_cost += i32(frequencies.distance[symbol] * u32(i32(DEFLATE_DISTANCE_EXTRA_BITS[symbol]) + i32(lengths.distance[symbol])))
	}

	stored_cost = deflate_stored_cost(block_length)

	when SMALL_INPUT_OPTIMIZATION {
		fixed_cost = deflate_fixed_cost(frequencies, D64)
	} else {
		fixed_cost = max(i32)
	}
	return
}

@(private)
deflate_put_u16 :: proc(destination: ^[]u8, x: u16) #no_bounds_check {
	destination[0] = u8(x & 0xff)
	destination[1] = u8(x >> 8)
	destination^ = destination[2:]
}

@(private)
deflate_match :: #force_inline proc(s: ^$S, distance: i32, len: i32) -> (bits: u64, count: i32) #no_bounds_check {
	D64 :: S == Deflate64
	when D64 {
		length_base       := &DEFLATE64_LENGTH_BASE
		length_extra_bits := &DEFLATE64_LENGTH_EXTRA_BITS
	} else {
		length_base       := &DEFLATE_LENGTH_BASE
		length_extra_bits := &DEFLATE_LENGTH_EXTRA_BITS
	}
	match_codes: Deflate_Match_Codes
	deflate_match_codes(&match_codes, distance, len, D64)
	bits   = u64(s.codes.words.literal[match_codes.length_code])
	count  = i32(s.codes.lengths.literal[match_codes.length_code])
	bits  |= u64(u32(len - i32(length_base[match_codes.length_slot]))) << u64(count)
	count += i32(length_extra_bits[match_codes.length_slot])
	bits  |= u64(s.codes.words.distance[match_codes.distance_code]) << u64(count)
	count += i32(s.codes.lengths.distance[match_codes.distance_code])
	bits  |= u64(u32(distance - i32(DEFLATE_DISTANCE_BASE[match_codes.distance_code]))) << u64(count)
	count += match_codes.distance_extra
	return
}

@(private)
deflate_store :: proc(destination: ^[]u8, s: ^$S, is_last: bool, input: []u8, block_begin: i32, block_end: i32) #no_bounds_check {
	block_length := block_end - block_begin
	n := max(deflate_round_up_divide(block_length, DEFLATE_RAW_BLOCK_SIZE), 1)
	for i: i32 = 0; i < n; i += 1 {
		is_final := is_last && (i + 1 == n)
		amount := block_length if block_length < DEFLATE_RAW_BLOCK_SIZE else DEFLATE_RAW_BLOCK_SIZE
		deflate_put_bits(destination, s, 1 if is_final else 0, 1) // block
		deflate_put_bits(destination, s, 0x00, 2) // stored block
		if s.bit_count != 0 {
			deflate_put_bits(destination, s, 0x00, 8 - s.bit_count)
		}
		assert(s.bit_count == 0)
		deflate_put_u16(destination, u16(amount))
		deflate_put_u16(destination, ~u16(amount))
		copy(destination^, input[block_begin + i * DEFLATE_RAW_BLOCK_SIZE:][:amount])
		destination^ = destination[amount:]
		block_length -= amount
	}
}

@(private)
deflate_put_sequences :: proc(destination: ^[]u8, s: ^$S, input: []u8, sequences: []Deflate_Sequence) #no_bounds_check {
	// block sequences
	q := destination^
	bit_buffer := s.bit_buffer
	bit_count  := s.bit_count
	for sequence in sequences {
		if sequence.distance >= 0 {
			for j: i32 = 0; j < sequence.length; j += 1 {
				c := input[sequence.distance + j]
				deflate_put_bits_u64(&q, &bit_buffer, &bit_count, u64(s.codes.words.literal[c]), i32(s.codes.lengths.literal[c]))
			}
		} else {
			when S == Deflate64 {
				if intrinsics.expect(sequence.length > DEFLATE64_LONG_MATCH, false) {
					deflate64_put_long_match(&q, &bit_buffer, &bit_count, s, -sequence.distance, sequence.length)
					continue
				}
			}
			bits, count := deflate_match(s, -sequence.distance, sequence.length)
			deflate_put_bits_u64(&q, &bit_buffer, &bit_count, bits, count)
		}
	}
	deflate_put_bits_u64(&q, &bit_buffer, &bit_count, u64(s.codes.words.literal[DEFLATE_END_OF_BLOCK]), i32(s.codes.lengths.literal[DEFLATE_END_OF_BLOCK]))
	s.bit_buffer = bit_buffer
	s.bit_count  = bit_count
	destination^ = q
}

@(private)
deflate64_put_long_match :: proc(destination: ^[]u8, bit_buffer: ^u64, bit_count: ^i32, s: ^Deflate64, distance: i32, len: i32) #no_bounds_check {
	match_codes: Deflate_Match_Codes
	deflate_match_codes(&match_codes, distance, len, true)
	bits  := u64(s.codes.words.literal[match_codes.length_code])
	count := i32(s.codes.lengths.literal[match_codes.length_code])
	bits  |= u64(u32(len - i32(DEFLATE64_LENGTH_BASE[match_codes.length_slot]))) << u64(count)
	count += i32(DEFLATE64_LENGTH_EXTRA_BITS[match_codes.length_slot])
	deflate_put_bits_u64(destination, bit_buffer, bit_count, bits, count)
	bits   = u64(s.codes.words.distance[match_codes.distance_code])
	count  = i32(s.codes.lengths.distance[match_codes.distance_code])
	bits  |= u64(u32(distance - i32(DEFLATE_DISTANCE_BASE[match_codes.distance_code]))) << u64(count)
	count += match_codes.distance_extra
	deflate_put_bits_u64(destination, bit_buffer, bit_count, bits, count)
}

@(private)
deflate_precode_count :: proc(lengths: []u8) -> (precode_count: i32) #no_bounds_check {
	for precode_count = DEFLATE_PRECODE_SYMBOLS; precode_count > 4; precode_count -= 1 {
		if lengths[DEFLATE_PRECODE_ORDER[precode_count - 1]] != 0 {
			break
		}
	}
	return
}

@(private)
deflate_emit_fixed :: proc(destination: ^[]u8, s: ^$S, is_last: bool, input: []u8, sequences: []Deflate_Sequence) #no_bounds_check {
	for symbol in 0..<DEFLATE_LITERAL_SYMBOLS {
		s.codes.words.literal[symbol]   = u32(DEFLATE_FIXED_LITERAL_CODE[symbol])
		s.codes.lengths.literal[symbol] = DEFLATE_FIXED_LITERAL_LENGTH[symbol]
	}
	for symbol in 0..<DEFLATE_DISTANCE_SYMBOLS {
		s.codes.words.distance[symbol]   = u32(DEFLATE_FIXED_DISTANCE_CODE[symbol])
		s.codes.lengths.distance[symbol] = 5
	}
	deflate_put_bits(destination, s, 1 if is_last else 0, 1)
	deflate_put_bits(destination, s, 0x01, 2)
	deflate_put_sequences(destination, s, input, sequences)
}

@(private)
deflate_flush :: proc(destination: ^[]u8, s: ^$S, is_last: bool, input: []u8, block_begin: i32, block_end: i32, sequences: []Deflate_Sequence, strategy := Strategy.Default) #no_bounds_check {
	block_length := block_end - block_begin
	if strategy == .Fixed {
		fixed_cost  := deflate_fixed_cost(&s.frequencies, S == Deflate64)
		stored_cost := deflate_stored_cost(block_length)
		if fixed_cost < stored_cost {
			deflate_emit_fixed(destination, s, is_last, input, sequences)
		} else {
			deflate_store(destination, s, is_last, input, block_begin, block_end)
		}
		s.frequencies    = {}
		s.sequence_count = 0
		return
	}

	i, precode_count: i32
	symbol_count: Deflate_Symbol_Count
	codes:       [DEFLATE_PRECODE_SYMBOLS]u32
	lengths:     [DEFLATE_PRECODE_SYMBOLS]u8
	frequencies: [DEFLATE_PRECODE_SYMBOLS]u32
	items:       [DEFLATE_LITERAL_SYMBOLS + DEFLATE_DISTANCE_SYMBOLS]u32

	// calculate huffman codes
	s.frequencies.literal[DEFLATE_END_OF_BLOCK] += 1
	when S == Deflate64 {
		if s.frequencies.distance == {} {
			s.frequencies.distance[0] = 1
		}
	}
	deflate_huffman(s.codes.lengths.literal[:], s.codes.words.literal[:], s.frequencies.literal[:], DEFLATE_LITERAL_MAX_CODE_LENGTH)
	deflate_huffman(s.codes.lengths.distance[:], s.codes.words.distance[:], s.frequencies.distance[:], DEFLATE_DISTANCE_MAX_CODE_LENGTH)
	deflate_precode(&symbol_count, frequencies[:], items[:], s.codes.lengths.literal[:], s.codes.lengths.distance[:])
	deflate_huffman(lengths[:], codes[:], frequencies[:], DEFLATE_PRECODE_MAX_CODE_LENGTH)
	precode_count = deflate_precode_count(lengths[:])
	// write block
	switch deflate_block_type(&s.frequencies, &s.codes.lengths, block_length, precode_count, frequencies[:], lengths[:], S == Deflate64) {
	case .Stored:
		deflate_store(destination, s, is_last, input, block_begin, block_end)
	case .Dynamic:
		// dynamic huffman block
		deflate_put_bits(destination, s, 1 if is_last else 0, 1) // block
		deflate_put_bits(destination, s, 0x02, 2) // dynamic huffman
		deflate_put_bits(destination, s, symbol_count.literals - 257, 5)
		deflate_put_bits(destination, s, symbol_count.distances - 1, 5)
		deflate_put_bits(destination, s, precode_count - 4, 4)
		for i = 0; i < precode_count; i += 1 {
			deflate_put_bits(destination, s, i32(lengths[DEFLATE_PRECODE_ORDER[i]]), 3)
		}
		for i = 0; i < symbol_count.items; i += 1 {
			symbol := items[i] & 0x1F
			deflate_put_bits(destination, s, i32(codes[symbol]), i32(lengths[symbol]))
			if symbol < 16 { continue }
			if symbol == 16 {
				deflate_put_bits(destination, s, i32(items[i] >> 5), 2)
			} else if symbol == 17 {
				deflate_put_bits(destination, s, i32(items[i] >> 5), 3)
			} else {
				deflate_put_bits(destination, s, i32(items[i] >> 5), 7)
			}
		}
		deflate_put_sequences(destination, s, input, sequences)
	case .Fixed:
		when SMALL_INPUT_OPTIMIZATION {
			deflate_emit_fixed(destination, s, is_last, input, sequences)
		}
	}
	s.frequencies = {}
	s.sequence_count = 0
}

@(private)
deflate_add_sequence :: #force_inline proc(s: ^$S, count: ^i32, distance: i32, length: i32) #no_bounds_check {
	assert(count^ + 2 < DEFLATE_SEQUENCE_SIZE)
	s.sequences[count^] = {distance = distance, length = length}
	count^ += 1
}

@(private)
deflate_add_sequence_field :: proc(s: ^$S, distance: i32, length: i32) #no_bounds_check {
	assert(s.sequence_count + 2 < DEFLATE_SEQUENCE_SIZE)
	s.sequences[s.sequence_count].distance = distance
	s.sequences[s.sequence_count].length = length
	s.sequence_count += 1
}

@(private)
deflate_register_match :: proc(s: ^$S, distance: i32, length: i32) #no_bounds_check {
	match_codes: Deflate_Match_Codes
	deflate_match_codes(&match_codes, distance, length, S == Deflate64)

	assert(match_codes.length_code < DEFLATE_LITERAL_SYMBOLS)
	assert(match_codes.distance_code < DEFLATE_DISTANCE_SYMBOLS)

	s.frequencies.literal[match_codes.length_code] += 1
	s.frequencies.distance[match_codes.distance_code] += 1
}

@(private)
deflate_block_cost :: proc(frequencies: ^Deflate_Frequency, block_length: i32, $D64: bool) -> i32 #no_bounds_check {
	block_frequencies := frequencies^
	block_frequencies.literal[DEFLATE_END_OF_BLOCK] += 1

	codes:               Deflate_Codes
	symbol_count:        Deflate_Symbol_Count
	precode_codes:       [DEFLATE_PRECODE_SYMBOLS]u32
	precode_lengths:     [DEFLATE_PRECODE_SYMBOLS]u8
	precode_frequencies: [DEFLATE_PRECODE_SYMBOLS]u32
	items:               [DEFLATE_LITERAL_SYMBOLS + DEFLATE_DISTANCE_SYMBOLS]u32

	deflate_huffman(codes.lengths.literal[:], codes.words.literal[:], block_frequencies.literal[:], DEFLATE_LITERAL_MAX_CODE_LENGTH)
	deflate_huffman(codes.lengths.distance[:], codes.words.distance[:], block_frequencies.distance[:], DEFLATE_DISTANCE_MAX_CODE_LENGTH)
	deflate_precode(&symbol_count, precode_frequencies[:], items[:], codes.lengths.literal[:], codes.lengths.distance[:])
	deflate_huffman(precode_lengths[:], precode_codes[:], precode_frequencies[:], DEFLATE_PRECODE_MAX_CODE_LENGTH)
	precode_count := deflate_precode_count(precode_lengths[:])

	dynamic_cost, stored_cost, fixed_cost := deflate_block_costs(&block_frequencies, &codes.lengths, block_length, precode_count, precode_frequencies[:], precode_lengths[:], D64)
	return 3 + min(dynamic_cost, stored_cost, fixed_cost)
}

@(private)
deflate_count_sequence :: proc(frequencies: ^Deflate_Frequency, input: []u8, sequence: Deflate_Sequence, $D64: bool) #no_bounds_check {
	if sequence.distance >= 0 {
		for c in input[sequence.distance:][:sequence.length] {
			frequencies.literal[c] += 1
		}
	} else {
		match_codes: Deflate_Match_Codes
		deflate_match_codes(&match_codes, -sequence.distance, sequence.length, D64)
		frequencies.literal[match_codes.length_code] += 1
		frequencies.distance[match_codes.distance_code] += 1
	}
}

@(private)
deflate_frequency_range :: proc(range: ^Deflate_Frequency, from, to: ^Deflate_Frequency) #no_bounds_check {
	for c in 0..<DEFLATE_LITERAL_SYMBOLS {
		range.literal[c] = to.literal[c] - from.literal[c]
	}
	for c in 0..<DEFLATE_DISTANCE_SYMBOLS {
		range.distance[c] = to.distance[c] - from.distance[c]
	}
}

@(private)
deflate_flush_split :: proc(destination: ^[]u8, s: ^$S, is_last: bool, input: []u8, block_begin: i32, block_end: i32) #no_bounds_check {
	sequences    := s.sequences[:s.sequence_count]
	block_length := block_end - block_begin

	boundaries: [DEFLATE_SPLIT_SEGMENTS + 1]i32
	positions:  [DEFLATE_SPLIT_SEGMENTS + 1]i32
	prefix:     [DEFLATE_SPLIT_SEGMENTS + 1]Deflate_Frequency
	segments := 0

	positions[0] = block_begin
	position := block_begin
	for sequence, index in sequences {
		target := block_begin + i32(i64(block_length) * i64(segments + 1) / DEFLATE_SPLIT_SEGMENTS)
		if position >= target && segments + 1 < DEFLATE_SPLIT_SEGMENTS {
			segments += 1
			boundaries[segments] = i32(index)
			positions[segments]  = position
			prefix[segments + 1] = prefix[segments]
		}
		deflate_count_sequence(&prefix[segments + 1], input, sequence, S == Deflate64)
		position += sequence.length
	}
	segments += 1
	boundaries[segments] = i32(len(sequences))
	positions[segments]  = block_end

	best:     [DEFLATE_SPLIT_SEGMENTS + 1]i64
	previous: [DEFLATE_SPLIT_SEGMENTS + 1]int
	range:    Deflate_Frequency
	for j in 1..=segments {
		best[j] = max(i64)
		for i in 0..<j {
			deflate_frequency_range(&range, &prefix[i], &prefix[j])
			cost := best[i] + i64(deflate_block_cost(&range, positions[j] - positions[i], S == Deflate64))
			if cost < best[j] {
				best[j]     = cost
				previous[j] = i
			}
		}
	}

	cuts: [DEFLATE_SPLIT_SEGMENTS + 1]int
	cut_count := 0
	for j := segments; j > 0; j = previous[j] {
		cuts[cut_count] = j
		cut_count += 1
	}
	from := 0
	for c := cut_count - 1; c >= 0; c -= 1 {
		to := cuts[c]
		deflate_frequency_range(&s.frequencies, &prefix[from], &prefix[to])
		deflate_flush(destination, s, is_last && c == 0, input, positions[from], positions[to], sequences[boundaries[from]:boundaries[to]])
		from = to
	}
}

@(private)
deflate_find_match :: #force_inline proc(m: ^Deflate_Match, s: ^$S, chain_length: i32, max_match: i32, input: []u8, p: i32, hash_base: i32) #no_bounds_check {
	WINDOW_MASK    :: DEFLATE64_WINDOW_MASK when S == Deflate64 else DEFLATE_WINDOW_MASK
	DISTANCE_LIMIT :: DEFLATE64_DISTANCE_LIMIT when S == Deflate64 else DEFLATE_WINDOW_SIZE
	HASH_BITS      :: DEFLATE64_HASH_BITS when S == Deflate64 else DEFLATE_HASH_BITS
	chain_length := chain_length
	e := i32(len(input))
	i := deflate_unwrap_position(hash_base, s.hash_head[deflate_hash32(input[p:], HASH_BITS)])
	limit: i32 = DEFLATE_NO_POSITION if (p - DISTANCE_LIMIT) < DEFLATE_NO_POSITION else (p - DISTANCE_LIMIT)
	scan_start := deflate_load_u32(input[p:])
	scan_end: u64
	if m.length >= 8 {
		scan_end = deflate_load_u64(input[p + m.length - 7:])
	}

	assert(p < e)
	assert(p + max_match <= e)
	for i > limit {
		assert(i + m.length < e)
		assert(p + m.length < e)
		assert(i + DEFLATE_MATCH_MIN < e)
		assert(p + DEFLATE_MATCH_MIN < e)

		candidate: bool
		if m.length >= 8 {
			candidate = deflate_load_u64(input[i + m.length - 7:]) == scan_end
		} else {
			candidate = input[i + m.length] == input[p + m.length]
		}
		if candidate && deflate_load_u32(input[i:]) == scan_start {
			n: i32 = DEFLATE_MATCH_MIN
			for n + 8 <= max_match {
				x := deflate_load_u64(input[i + n:]) ~ deflate_load_u64(input[p + n:])
				if x != 0 {
					n += deflate_first_difference(x)
					break
				}
				n += 8
			}
			for n < max_match && input[i + n] == input[p + n] {
				assert(i + n < e)
				assert(p + n < e)
				n += 1
			}
			if n > m.length {
				m.length = n
				m.distance = p - i
				if n == max_match {
					break
				}
				if n >= 8 {
					scan_end = deflate_load_u64(input[p + n - 7:])
				}
			}
		}
		chain_length -= 1
		if chain_length == 0 { break }
		i = deflate_unwrap_position(hash_base, s.hash_chain[i & WINDOW_MASK])
	}
}

@(private)
deflate_unwrap_position :: #force_inline proc "contextless" (hash_base: i32, stored: $T) -> i32 {
	return hash_base + i32(stored) - 1
}

@(private)
deflate_find_match3 :: proc(m: ^Deflate_Match, s: ^$S, max_match: i32, input: []u8, p: i32, hash_base: i32) #no_bounds_check {
	i := deflate_unwrap_position(hash_base, s.hash3_head[deflate_hash24(input[p:])])
	if i <= DEFLATE_NO_POSITION || p - i > DEFLATE_MATCH3_DISTANCE {
		return
	}
	n: i32 = 0
	for n < max_match && input[i + n] == input[p + n] {
		n += 1
	}
	if n < DEFLATE_MATCH3_MIN || n <= m.length {
		return
	}
	if n == DEFLATE_MATCH3_MIN {
		code_cost :: proc(length: u8) -> i32 {
			return i32(length) if length != 0 else 12
		}
		match_codes: Deflate_Match_Codes
		deflate_match_codes(&match_codes, p - i, n, S == Deflate64)
		match_cost := code_cost(s.codes.lengths.literal[match_codes.length_code]) + code_cost(s.codes.lengths.distance[match_codes.distance_code]) + match_codes.distance_extra
		literal_cost := code_cost(s.codes.lengths.literal[input[p]]) + code_cost(s.codes.lengths.literal[input[p + 1]]) + code_cost(s.codes.lengths.literal[input[p + 2]])
		if match_cost + DEFLATE_MATCH3_MARGIN >= literal_cost {
			return
		}
	}
	m.length   = n
	m.distance = p - i
}

@(private)
deflate_compress :: proc(s: ^$S, output: []u8, q: ^[]u8, input: []u8, requested_level: Deflate_Level, options: compress.Options, strategy: Strategy) -> (err: Error) #no_bounds_check {
	WINDOW_SIZE :: DEFLATE64_WINDOW_SIZE when S == Deflate64 else DEFLATE_WINDOW_SIZE
	WINDOW_MASK :: DEFLATE64_WINDOW_MASK when S == Deflate64 else DEFLATE_WINDOW_MASK
	level    := clamp(requested_level, Deflate_Level.Stored, Deflate_Level.Best)
	total    := len(input)
	base     := 0
	bound    := compress_raw_bound(DEFLATE_BLOCK_MAX)
	interval := compress.progress_interval(options)
	mark     := max(int)
	if options.progress != nil {
		mark = interval
	}
	scratch: []u8
	defer delete(scratch)

	deflate_begin(s, level, strategy)
	for {
		if s.position >= DEFLATE_SLIDE_SIZE {
			delta := (s.position - WINDOW_SIZE) &~ WINDOW_MASK
			base        += int(delta)
			s.position  -= delta
			s.hash_base -= delta
		}
		window  := input[base:][:min(total - base, DEFLATE_SLIDE_SIZE + DEFLATE_BLOCK_MAX + DEFLATE_LOOKAHEAD)]
		final   := base + len(window) == total
		is_last := false
		if len(q^) >= bound {
			is_last = deflate_block(s, q, window, final, level, strategy)
		} else {
			if scratch == nil {
				scratch = non_zero_make([]u8, bound) or_return
			}
			t := scratch
			is_last = deflate_block(s, &t, window, final, level, strategy)
			n := len(scratch) - len(t)
			if n > len(q^) {
				return General_Error.Output_Too_Short
			}
			copy(q^, scratch[:n])
			q^ = q[n:]
		}
		if is_last {
			break
		}
		position := base + int(s.position)
		if position >= mark {
			compress.report_progress(options, i64(position), i64(len(output) - len(q^)), i64(total), -1) or_return
			mark = position + interval if interval < max(int) - position else max(int)
		}
	}
	if s.bit_count != 0 && len(q^) == 0 {
		return General_Error.Output_Too_Short
	}
	deflate_align(q, s)
	return nil
}

@(private)
deflate_begin :: proc(s: ^$S, level: Deflate_Level, strategy: Strategy) #no_bounds_check {
	s.position       = 0
	s.hash_base      = 0
	s.last_distance  = 0
	s.sequence_count = 0
	s.frequencies    = {}
	if level == .Stored || strategy == .Huffman_Only || strategy == .RLE {
		return
	}
	s.hash_head = {}
	if level == .Level_10 && strategy != .Filtered {
		s.hash3_head = {}
		s.codes.lengths.literal = DEFLATE_FIXED_LITERAL_LENGTH
		for &length in s.codes.lengths.distance {
			length = 5
		}
	}
}

@(private)
deflate_align :: proc(destination: ^[]u8, s: ^$S) #no_bounds_check {
	if s.bit_count != 0 {
		deflate_put_bits(destination, s, 0x00, 8 - s.bit_count)
	}
	assert(s.bit_count == 0)
}

@(private)
deflate_block :: proc(s: ^$S, destination: ^[]u8, window: []u8, final: bool, level: Deflate_Level, strategy: Strategy) -> (is_last: bool) #no_bounds_check {
	if level == .Stored {
		return deflate_block_stored(s, destination, window, final)
	}
	switch strategy {
	case .Huffman_Only:
		return deflate_block_huffman_only(s, destination, window, final)
	case .RLE:
		return deflate_block_rle(s, destination, window, final, level)
	case .Default, .Filtered, .Fixed:
		#partial switch level {
		case .Level_1:  return deflate_block_quick(s, destination, window, final, strategy)
		case .Level_10: return deflate_block_level(s, destination, window, final, level, strategy, true)
		}
		return deflate_block_level(s, destination, window, final, level, strategy, false)
	}
	return false
}

@(private)
deflate_block_huffman_only :: proc(s: ^$S, destination: ^[]u8, window: []u8, final: bool) -> (is_last: bool) #no_bounds_check {
	input_length := i32(len(window))
	block_begin  := s.position
	block_end    := min(block_begin + DEFLATE_BLOCK_MAX, input_length)
	is_last       = final && block_end == input_length
	block_length := block_end - block_begin
	for c in window[block_begin:block_end] {
		s.frequencies.literal[c] += 1
	}
	sequence_count: i32
	if block_length > 0 {
		deflate_add_sequence(s, &sequence_count, block_begin, block_length)
	}
	s.sequence_count = sequence_count
	deflate_flush(destination, s, is_last, window, block_begin, block_end, s.sequences[:sequence_count])
	s.position = block_end
	return
}

@(private)
deflate_block_rle :: proc(s: ^$S, destination: ^[]u8, window: []u8, final: bool, level: Deflate_Level) -> (is_last: bool) #no_bounds_check {
	D64       :: S == Deflate64
	MATCH_MAX :: DEFLATE64_MATCH_MAX when D64 else DEFLATE_MATCH_MAX
	input_length := i32(len(window))
	i            := s.position
	block_begin  := i
	block_end    := min(i + DEFLATE_BLOCK_MAX, input_length)
	is_last       = final && block_end == input_length
	literal_run, sequence_count: i32

	for i < block_end {
		left      := block_end - i
		max_match := min(left, MATCH_MAX)
		if i > 0 && max_match >= DEFLATE_MATCH3_MIN {
			prev := window[i - 1]
			if window[i] == prev && window[i + 1] == prev && window[i + 2] == prev {
				n: i32 = DEFLATE_MATCH3_MIN
				pattern := u64(prev) * 0x0101_0101_0101_0101
				for n + 8 <= max_match {
					x := deflate_load_u64(window[i + n:]) ~ pattern
					if x != 0 {
						n += deflate_first_difference(x)
						break
					}
					n += 8
				}
				for n < max_match && window[i + n] == prev {
					n += 1
				}
				if literal_run != 0 {
					deflate_add_sequence(s, &sequence_count, i - literal_run, literal_run)
					literal_run = 0
				}
				deflate_add_sequence(s, &sequence_count, -1, n)
				deflate_register_match(s, 1, n)
				i += n
				continue
			}
		}
		s.frequencies.literal[window[i]] += 1
		literal_run += 1
		i += 1
	}

	if literal_run != 0 {
		deflate_add_sequence(s, &sequence_count, i - literal_run, literal_run)
	}
	s.sequence_count = sequence_count
	if level == .Level_10 {
		deflate_flush_split(destination, s, is_last, window, block_begin, block_end)
	} else {
		deflate_flush(destination, s, is_last, window, block_begin, block_end, s.sequences[:sequence_count])
	}
	s.position = i
	return
}

@(private)
deflate_block_stored :: proc(s: ^$S, destination: ^[]u8, window: []u8, final: bool) -> (is_last: bool) #no_bounds_check {
	input_length := i32(len(window))
	block_begin  := s.position
	block_end    := min(block_begin + DEFLATE_BLOCK_MAX, input_length)
	is_last       = final && block_end == input_length
	deflate_store(destination, s, is_last, window, block_begin, block_end)
	s.position = block_end
	return
}

@(private)
deflate_block_quick :: proc(s: ^$S, destination: ^[]u8, window: []u8, final: bool, strategy: Strategy) -> (is_last: bool) #no_bounds_check {
	D64            :: S == Deflate64
	DISTANCE_LIMIT :: DEFLATE64_DISTANCE_LIMIT when D64 else DEFLATE_WINDOW_SIZE
	HASH_BITS      :: DEFLATE64_HASH_BITS when D64 else DEFLATE_HASH_BITS
	HASH_SLIDE     :: DEFLATE64_HASH_SLIDE when D64 else DEFLATE_HASH_SLIDE
	HASH_SLIDE_AT  :: DEFLATE64_HASH_SLIDE_AT when D64 else DEFLATE_HASH_SLIDE_AT
	MATCH_MAX      :: DEFLATE64_MATCH_MAX when D64 else DEFLATE_MATCH_MAX
	Position       :: u32 when D64 else u16
	match_min: i32  = DEFLATE_FILTERED_MATCH_MIN if strategy == .Filtered else DEFLATE_MATCH_MIN
	input_length  := i32(len(window))
	i             := s.position
	hash_base     := s.hash_base
	last_distance := s.last_distance
	literal_run: i32
	block_begin := i
	block_end   := min(i + DEFLATE_BLOCK_MAX, input_length)
	is_last      = final && block_end == input_length
	for i < block_end {
		if intrinsics.expect(i - hash_base >= HASH_SLIDE_AT, false) {
			deflate_slide(s, false)
			hash_base += HASH_SLIDE
		}
		left := block_end - i
		if left > DEFLATE_MATCH_MIN {
			h         := deflate_hash32(window[i:], HASH_BITS)
			candidate := deflate_unwrap_position(hash_base, s.hash_head[h])
			s.hash_head[h] = Position(i - hash_base + 1)
			if last_distance != 0 {
				if deflate_load_u32(window[i - last_distance:]) == deflate_load_u32(window[i:]) {
					candidate = i - last_distance
				}
				last_distance = 0
			}
			if candidate >= 0 && i - candidate < DISTANCE_LIMIT && deflate_load_u32(window[candidate:]) == deflate_load_u32(window[i:]) {
				max_match: i32 = MATCH_MAX if left > MATCH_MAX else left
				n: i32 = DEFLATE_MATCH_MIN
				for n + 8 <= max_match {
					x := deflate_load_u64(window[candidate + n:]) ~ deflate_load_u64(window[i + n:])
					if x != 0 {
						n += deflate_first_difference(x)
						break
					}
					n += 8
				}
				for n < max_match && window[candidate + n] == window[i + n] {
					n += 1
				}
				if n >= match_min {
					if literal_run != 0 {
						deflate_add_sequence_field(s, i - literal_run, literal_run)
						literal_run = 0
					}
					deflate_add_sequence_field(s, candidate - i, n)
					deflate_register_match(s, i - candidate, n)
					last_distance = i - candidate
					when D64 {
						for k := i + DEFLATE64_LONG_MATCH; k + DEFLATE_MATCH_MIN < i + n; k += DEFLATE64_LONG_MATCH {
							s.hash_head[deflate_hash32(window[k:], HASH_BITS)] = Position(k - hash_base + 1)
						}
					}
					i += n
					continue
				}
			}
		}
		s.frequencies.literal[window[i]] += 1
		literal_run += 1
		i += 1
		last_distance = 0
	}
	if literal_run != 0 {
		deflate_add_sequence_field(s, i - literal_run, literal_run)
	}
	deflate_flush(destination, s, is_last, window, block_begin, block_end, s.sequences[:s.sequence_count], strategy)
	s.position      = i
	s.hash_base     = hash_base
	s.last_distance = last_distance
	return
}

@(private)
deflate_block_level :: proc(s: ^$S, destination: ^[]u8, window: []u8, final: bool, level: Deflate_Level, strategy: Strategy, $BEST: bool) -> (is_last: bool) #no_bounds_check {
	D64           :: S == Deflate64
	WINDOW_MASK   :: DEFLATE64_WINDOW_MASK when D64 else DEFLATE_WINDOW_MASK
	HASH_BITS     :: DEFLATE64_HASH_BITS when D64 else DEFLATE_HASH_BITS
	HASH_SLIDE    :: DEFLATE64_HASH_SLIDE when D64 else DEFLATE_HASH_SLIDE
	HASH_SLIDE_AT :: DEFLATE64_HASH_SLIDE_AT when D64 else DEFLATE_HASH_SLIDE_AT
	MATCH_MAX     :: DEFLATE64_MATCH_MAX when D64 else DEFLATE_MATCH_MAX
	Position      :: u32 when D64 else u16
	input_length := i32(len(window))
	max_chain: i32 = (1 << u32(level)) if level < .Level_9 else (1 << 12) if level == .Level_9 else (1 << 13)
	match_min: i32 = DEFLATE_FILTERED_MATCH_MIN if strategy == .Filtered else (DEFLATE_MATCH3_MIN if BEST else DEFLATE_MATCH_MIN)
	use_match3    := BEST && strategy != .Filtered
	i             := s.position
	hash_base     := s.hash_base
	last_distance := s.last_distance
	literal_run, sequence_count: i32
	block_begin := i
	block_end   := (i + DEFLATE_BLOCK_MAX) if (i + DEFLATE_BLOCK_MAX) < input_length else input_length
	is_last      = final && block_end == input_length
	next: Deflate_Match
	have_next := false
	for i < block_end {
		if i - hash_base >= HASH_SLIDE_AT {
			deflate_slide(s, BEST)
			hash_base += HASH_SLIDE
		}
		m: Deflate_Match
		left := block_end - i
		max_match: i32 = MATCH_MAX if left > MATCH_MAX else left
		nice_match: i32 = i32(DEFLATE_LEVEL_NICE[level]) if i32(DEFLATE_LEVEL_NICE[level]) < max_match else max_match
		when D64 {
			if level == .Best {
				nice_match = max_match
			}
		}
		run, step, advance: i32 = 1, 1, 0
		if have_next {
			m = next
			have_next = false
		} else if max_match > DEFLATE_MATCH_MIN {
			deflate_find_match(&m, s, max_chain, max_match, window, i, hash_base)
			if last_distance != 0 && m.length < max_match {
				candidate := i - last_distance
				n: i32
				for n + 8 <= max_match {
					x := deflate_load_u64(window[candidate + n:]) ~ deflate_load_u64(window[i + n:])
					if x != 0 {
						n += deflate_first_difference(x)
						break
					}
					n += 8
				}
				if n + 8 > max_match {
					for n < max_match && window[candidate + n] == window[i + n] {
						n += 1
					}
				}
				if n > m.length && n >= match_min {
					m.length   = n
					m.distance = last_distance
				}
			}
			if use_match3 && m.length < DEFLATE_MATCH_MIN {
				deflate_find_match3(&m, s, max_match, window, i, hash_base)
			}
		}
		next_max: i32 = MATCH_MAX if left - 1 > MATCH_MAX else left - 1
		if level >= DEFLATE_LEVEL_LAZY && m.length >= match_min && m.length + 1 < nice_match && next_max > DEFLATE_MATCH_MIN {
			lazy_chain := max_chain
			if level >= .Level_9 && m.length >= DEFLATE_GOOD_MATCH {
				lazy_chain >>= 2
			}
			next = {}
			deflate_find_match(&next, s, lazy_chain, next_max, window, i + 1, hash_base)
			if next.length > m.length {
				have_next = true
				m.length = 0
			}
		}
		if m.length >= match_min {
			if literal_run != 0 {
				deflate_add_sequence(s, &sequence_count, i - literal_run, literal_run)
				literal_run = 0
			}
			deflate_add_sequence(s, &sequence_count, -m.distance, m.length)
			deflate_register_match(s, m.distance, m.length)
			if level < .Level_3 {
				last_distance = m.distance
				if m.length >= nice_match {
					step = m.length
					when D64 {
						for k := i + DEFLATE64_LONG_MATCH; k + DEFLATE_MATCH_MIN < i + m.length; k += DEFLATE64_LONG_MATCH {
							h := deflate_hash32(window[k:], HASH_BITS)
							s.hash_chain[k & WINDOW_MASK] = s.hash_head[h]
							s.hash_head[h] = Position(k - hash_base + 1)
						}
					}
				} else {
					run = m.length
				}
			} else {
				run = m.length
			}
		} else {
			s.frequencies.literal[window[i]] += 1
			literal_run += 1
			last_distance = 0
		}
		advance = run * step
		if use_match3 && input_length - (i + advance) > DEFLATE_MATCH_MIN {
			for run > 0 {
				run -= 1
				h := deflate_hash32(window[i:], HASH_BITS)
				s.hash_chain[i & WINDOW_MASK] = s.hash_head[h]
				s.hash_head[h] = Position(i - hash_base + 1)
				s.hash3_head[deflate_hash24(window[i:])] = Position(i - hash_base + 1)
				i += step
				assert(i <= block_end)
			}
		} else if input_length - (i + advance) > DEFLATE_MATCH_MIN {
			for run > 0 { // while (run-- > 0)
				run -= 1
				h := deflate_hash32(window[i:], HASH_BITS)
				s.hash_chain[i & WINDOW_MASK] = s.hash_head[h]
				s.hash_head[h] = Position(i - hash_base + 1)
				i += step
				assert(i <= block_end)
			}
		} else {
			i += advance
			assert(i <= block_end)
		}
	}
	if literal_run != 0 {
		deflate_add_sequence(s, &sequence_count, i - literal_run, literal_run)
	}
	s.sequence_count = sequence_count
	if BEST && strategy != .Fixed {
		deflate_flush_split(destination, s, is_last, window, block_begin, block_end)
	} else {
		deflate_flush(destination, s, is_last, window, block_begin, block_end, s.sequences[:sequence_count], strategy)
	}
	s.position      = i
	s.hash_base     = hash_base
	s.last_distance = last_distance
	return
}

@(private)
deflate_slide :: proc(s: ^$S, $BEST: bool) #no_bounds_check {
	HASH_SLIDE :: DEFLATE64_HASH_SLIDE when S == Deflate64 else DEFLATE_HASH_SLIDE
	for &position in s.hash_head {
		position = position - HASH_SLIDE if position > HASH_SLIDE else 0
	}
	for &position in s.hash_chain {
		position = position - HASH_SLIDE if position > HASH_SLIDE else 0
	}
	when BEST {
		for &position in s.hash3_head {
			position = position - HASH_SLIDE if position > HASH_SLIDE else 0
		}
	}
}

@(private)
deflate_check_arguments :: proc(s: ^$S, output: []u8, bound: int, options: compress.Options, strategy: Strategy) -> (limited: []u8, err: Error) #no_bounds_check {
	if bound < 0 || s == nil || strategy > .Fixed || options.max_output_size < 0 || options.max_memory < 0 || options.progress_interval < 0 {
		return nil, General_Error.Incompatible_Options
	}
	limited = output
	if options.max_output_size > 0 && options.max_output_size < len(output) {
		limited = output[:options.max_output_size]
	}
	if len(limited) < bound && compress_raw_bound(DEFLATE_BLOCK_MAX) > compress.memory_limit(options) {
		return nil, General_Error.Memory_Limit_Exceeded
	}
	return limited, nil
}

@(private)
deflate_finish_slice :: proc(output, q, input: []u8, options: compress.Options) -> (written: int, err: Error) {
	compress.report_progress(options, i64(len(input)), i64(len(output) - len(q)), i64(len(input)), -1) or_return
	return len(output) - len(q), nil
}

@(private)
deflate_to_dynamic :: proc(output: ^[dynamic]u8, input: []u8, level: Deflate_Level, options: compress.Options, strategy: Strategy, bound: int, compressor: proc(s: ^$S, output, input: []u8, level: Deflate_Level, options: compress.Options, strategy: Strategy) -> (written: int, err: Error)) -> (err: Error) #no_bounds_check {
	if output == nil || bound < 0 || strategy > .Fixed || options.max_output_size < 0 || options.max_memory < 0 || options.progress_interval < 0 {
		return General_Error.Incompatible_Options
	}
	size   := min(bound, compress.output_limit(options))
	memory := size_of(S) + (compress_raw_bound(DEFLATE_BLOCK_MAX) if size < bound else 0)
	if memory > compress.memory_limit(options) {
		return General_Error.Memory_Limit_Exceeded
	}
	s := new(S) or_return
	defer free(s)

	non_zero_resize(output, size) or_return

	written: int
	written, err = compressor(s, output[:], input, level, options, strategy)
	non_zero_resize(output, written if err == nil else 0)
	return
}

@(private)
deflate_zlib_header :: proc "contextless" (level: Deflate_Level) -> (header: [2]u8) {
	flevel: u16
	switch {
	case level < .Level_2:  flevel = 0
	case level < .Level_6:  flevel = 1
	case level == .Level_6: flevel = 2
	case:                   flevel = 3
	}
	cmf_flg := u16(0x7800) | flevel << 6
	cmf_flg += 31 - cmf_flg % 31
	return {u8(cmf_flg >> 8), u8(cmf_flg)}
}

@(private)
deflate_gzip_header :: proc(level: Deflate_Level) -> (header: Gzip_Header) {
	header = Gzip_Header{
		magic              = .GZIP,
		compression_method = .DEFLATE,
		os                 = .Unknown,
	}
	#partial switch clamp(level, Deflate_Level.Stored, Deflate_Level.Best) {
	case .Fastest:            header.xfl = .Fastest_Compression
	case .Level_9, .Level_10: header.xfl = .Maximum_Compression
	}
	return
}

@(private)
deflate_writer_start :: proc(dw: ^Writer, w: io.Writer) {
	dw.w        = w
	dw.filled   = 0
	dw.out_len  = 0
	dw.total    = 0
	dw.flushed  = 0
	dw.finished = false
	switch dw.format {
	case .Raw, .Raw64:
		dw.digest = 0
	case .Zlib:
		header    := deflate_zlib_header(dw.level)
		dw.out[0]  = header[0]
		dw.out[1]  = header[1]
		dw.out_len = 2
		dw.digest  = 1
	case .Gzip:
		intrinsics.unaligned_store((^Gzip_Header)(raw_data(dw.out)), deflate_gzip_header(dw.level))
		dw.out_len = size_of(Gzip_Header)
		dw.digest  = 0
	}
	if dw.format == .Raw64 {
		deflate_writer_reset_state(dw.state64, dw.level, dw.strategy)
	} else {
		deflate_writer_reset_state(dw.state, dw.level, dw.strategy)
	}
}

@(private)
deflate_writer_reset_state :: proc(s: ^$S, level: Deflate_Level, strategy: Strategy) {
	s.bit_buffer = 0
	s.bit_count  = 0
	deflate_begin(s, level, strategy)
}

@(private)
deflate_writer_digest :: proc(dw: ^Writer, data: []u8) {
	#partial switch dw.format {
	case .Zlib: dw.digest = hash.adler32(data, dw.digest)
	case .Gzip: dw.digest = hash.crc32(data, dw.digest)
	}
}

@(private)
deflate_writer_slide :: proc(dw: ^Writer, s: ^$S) {
	WINDOW_SIZE :: DEFLATE64_WINDOW_SIZE when S == Deflate64 else DEFLATE_WINDOW_SIZE
	WINDOW_MASK :: DEFLATE64_WINDOW_MASK when S == Deflate64 else DEFLATE_WINDOW_MASK
	delta := (s.position - WINDOW_SIZE) &~ WINDOW_MASK
	copy(dw.window, dw.window[delta:dw.filled])
	dw.filled   -= int(delta)
	s.position  -= delta
	s.hash_base -= delta
}

@(private)
deflate_writer_blocks :: proc(dw: ^Writer, s: ^$S) -> (err: Error) {
	for dw.filled - int(s.position) >= DEFLATE_BLOCK_MAX + DEFLATE_LOOKAHEAD {
		q := dw.out[dw.out_len:]
		deflate_block(s, &q, dw.window[:dw.filled], false, dw.level, dw.strategy)
		dw.out_len = len(dw.out) - len(q)
		deflate_writer_output(dw) or_return
		deflate_writer_progress(dw, s) or_return
	}
	return nil
}

@(private)
deflate_writer_sync :: proc(dw: ^Writer, s: ^$S) -> (err: Error) {
	for int(s.position) < dw.filled {
		q := dw.out[dw.out_len:]
		deflate_block(s, &q, dw.window[:dw.filled], false, dw.level, dw.strategy)
		dw.out_len = len(dw.out) - len(q)
		deflate_writer_output(dw) or_return
		deflate_writer_progress(dw, s) or_return
	}
	q := dw.out[dw.out_len:]
	deflate_store(&q, s, false, dw.window, 0, 0)
	dw.out_len = len(dw.out) - len(q)
	deflate_writer_output(dw) or_return
	return deflate_writer_progress(dw, s)
}

@(private)
deflate_writer_end :: proc(dw: ^Writer, s: ^$S) -> (err: Error) {
	for {
		q := dw.out[dw.out_len:]
		is_last := deflate_block(s, &q, dw.window[:dw.filled], true, dw.level, dw.strategy)
		dw.out_len = len(dw.out) - len(q)
		if is_last {
			break
		}
		deflate_writer_output(dw) or_return
		deflate_writer_progress(dw, s) or_return
	}
	q := dw.out[dw.out_len:]
	deflate_align(&q, s)
	#partial switch dw.format {
	case .Zlib:
		intrinsics.unaligned_store((^u32be)(raw_data(q)), u32be(dw.digest))
		q = q[4:]
	case .Gzip:
		trailer := Gzip_Trailer{
			crc32 = u32le(dw.digest),
			size  = u32le(u32(dw.total)),
		}
		intrinsics.unaligned_store((^Gzip_Trailer)(raw_data(q)), trailer)
		q = q[size_of(Gzip_Trailer):]
	}
	dw.out_len = len(dw.out) - len(q)
	deflate_writer_output(dw) or_return
	return deflate_writer_progress(dw, s)
}

@(private)
deflate_writer_output :: proc(dw: ^Writer) -> (err: Error) {
	if dw.out_len > 0 {
		_, write_err := io.write_full(dw.w, dw.out[:dw.out_len])
		if write_err != nil {
			return write_err
		}
		dw.flushed += i64(dw.out_len)
		dw.out_len  = 0
	}
	return nil
}

@(private)
deflate_writer_progress :: proc(dw: ^Writer, s: ^$S) -> (err: Error) {
	return compress.report_progress(dw.options, dw.total - i64(dw.filled - int(s.position)), dw.flushed, -1, -1)
}

@(private)
deflate_writer_stream_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	dw := (^Writer)(stream_data)
	#partial switch mode {
	case .Write:
		written, write_err := writer_write(dw, p)
		n = i64(written)
		if write_err != nil {
			io_err, is_io := write_err.(io.Error)
			err = io_err if is_io else .Unknown
		}
		return
	case .Flush:
		if flush_err := writer_flush(dw); flush_err != nil {
			io_err, is_io := flush_err.(io.Error)
			err = io_err if is_io else .Unknown
		}
		return
	case .Close:
		if finish_err := writer_finish(dw); finish_err != nil {
			io_err, is_io := finish_err.(io.Error)
			err = io_err if is_io else .Unknown
		}
		return
	case .Destroy:
		writer_destroy(dw)
		return 0, nil
	case .Query:
		return io.query_utility({.Write, .Flush, .Close, .Destroy, .Query})
	}
	return 0, .Unsupported
}
