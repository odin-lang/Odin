package compress_lzma

import "base:intrinsics"
import "core:compress"
import "core:hash"
import "core:io"

// Decompresses an lzip file from a byte slice or a `compress.Context`
decompress_lzip :: proc{decompress_lzip_from_bytes, decompress_lzip_from_context}
// Compresses a byte slice to a single-member lzip file, into a slice or a dynamic array
compress_lzip   :: proc{compress_lzip_to_slice, compress_lzip_to_dynamic}

/*
Decompresses an lzip file from a byte slice into a dynamic array

*Allocates Using Provided Allocator*

Inputs:
- output: Replaced by the decompressed data
- input: The compressed data
- expected_output_size: The exact output size, or -1 if unknown (default: -1)
- options: Caps the output size and working memory, and reports progress (default: {})
- allocator: For the decoder's state, and for `output` if it has no allocator yet
  (default: context.allocator)

Returns:
- err: As `decompress_lzip_from_context`
*/
decompress_lzip_from_bytes :: proc(output: ^[dynamic]u8, input: []u8, expected_output_size := -1, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	input := input
	ctx   := compress.init_context_from_slice(&input, output=output)
	return decompress_lzip_from_context(&ctx, expected_output_size, options, allocator)
}

/*
Decompresses an lzip file from a `compress.Context` into its `output` array

The members' data is joined. Data after the last member is ignored, unless it looks like a
damaged or truncated member header.

*Allocates Using Provided Allocator*

Inputs:
- z: The context; its `output` is replaced by the decompressed data
- expected_output_size: The exact output size, or -1 if unknown (default: -1)
- options: Caps the output size and working memory, and reports progress (default: {})
- allocator: For the decoder's state, and for `z.output` if it has no allocator yet
  (default: context.allocator)

Returns:
- err: `.Incompatible_Options` if `z.output` is nil or an option negative, `.Stream_Too_Short`,
  `.Size_Mismatch` if the decoded size isn't the expected one, `.Output_Too_Short` past the
  output limit, `.Memory_Limit_Exceeded`, an `LZIP_Error` for a bad header, marker or trailer,
  an `LZMA_Error` for corrupt data, `.Canceled`, an allocation error, or `nil`
*/
decompress_lzip_from_context :: proc(z: ^compress.Context, expected_output_size := -1, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator
	if z.output == nil {
		return General_Error.Incompatible_Options
	}
	check_options(options) or_return
	expected := compress.declared_size(expected_output_size)
	if expected > compress.output_limit(options) {
		return General_Error.Output_Too_Short
	}
	if probs_memory(LZIP_LC_LP) > compress.memory_limit(options) {
		return General_Error.Memory_Limit_Exceeded
	}
	total_in := progress_total_in(z, options)

	d: Decoder
	decoder_init(&d, LZIP_PROPERTIES, LZIP_LC_LP) or_return
	defer delete(d.probs)

	o := output_begin(z, expected, compress.output_limit(options))
	defer output_end(z, &o)
	p: Output_Progress
	o.progress = progress_begin(&p, options, total_in, 0, expected, 0)

	target := expected if expected >= 0 else o.end
	m: Lzip_Member
	for more := true; more; {
		lzip_member_begin(&d, z, &m, o.written) or_return
		packed := -1
		eos    := decode_segment(&d, z, &o, target, &packed) or_return
		m.crc32 = hash.crc32(o.buf^[m.data_start:o.written])
		more    = lzip_member_end(&d, z, &o, &m, eos, expected) or_return
	}
	return progress_finish(&d, &o)
}

/*
Decompresses an lzip file from a `compress.Context` to an `io.Writer`

The members' data is joined, and trailing data is handled as by `decompress_lzip_from_context`.
Memory use is as for `decompress_to_writer`, with the largest member's dictionary.

*Allocates Using Provided Allocator*

Inputs:
- w: Where the decompressed data goes; it's never closed
- z: The input
- expected_output_size: The exact output size, or -1 if unknown (default: -1)
- options: Caps the output size and working memory, sets the chunk size, and reports progress
  (default: {})
- allocator: For the decoder's state, freed before returning (default: context.allocator)

Returns:
- err: An `LZIP_Error` for a bad header, marker or trailer, otherwise as `decompress_to_writer`
*/
decompress_lzip_to_writer :: proc(w: io.Writer, z: ^compress.Context, expected_output_size := -1, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	r: Reader
	defer reader_destroy(&r)
	stream_init(&r, z, .Lzip, {}, expected_output_size, options, allocator) or_return
	return stream_to_writer(&r, w)
}

/*
Sets up a `Reader` that decompresses an lzip file from a `compress.Context`

It reads the first member's header now. Members and memory use are as for
`decompress_lzip_to_writer`.

*Allocates Using Provided Allocator*

Inputs:
- r: The reader; it's cleared first
- z: The input; it must stay valid while the reader is used
- expected_output_size: The exact output size, or -1 if unknown (default: -1)
- options: Caps the output size and working memory, sets the chunk size, and reports progress
  (default: {})
- allocator: (default: context.allocator)

Returns:
- err: As `decompress_lzip_to_writer`, without the `io.Writer`'s; on error `r` is destroyed
*/
reader_init_lzip :: proc(r: ^Reader, z: ^compress.Context, expected_output_size := -1, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	err   = stream_init(r, z, .Lzip, {}, expected_output_size, options, allocator)
	r.err = err
	return
}

// Returns the most bytes a single-member lzip file can take for an input size, or -1 if it's out
// of range
compress_lzip_bound :: proc(length: int) -> int {
	bound := compress_raw_bound(length)
	if bound < 0 || bound > max(int) - LZIP_HEADER_SIZE - LZIP_TRAILER_SIZE {
		return -1
	}
	return bound + LZIP_HEADER_SIZE + LZIP_TRAILER_SIZE
}

/*
Compresses a byte slice to a single-member lzip file into a slice

An `output` of at least `compress_lzip_bound(len(input))` bytes always fits.

*Allocates Using Provided Allocator*

Inputs:
- output: The buffer to compress into; `options.max_output_size` can shorten it
- input: The data to compress
- level: (default: .Default)
- options: Caps the output size and working memory, and reports progress (default: {})
- allocator: For the encoder's state, freed before returning (default: context.allocator)

Returns:
- written: The compressed size
- err: As `compress_to_slice`
*/
compress_lzip_to_slice :: proc(output, input: []u8, level := Level.Default, options: compress.Options = {}, allocator := context.allocator) -> (written: int, err: Error) {
	codec := lzip_codec_options(options) or_return
	props: Properties
	written, props = encode_to_slice(output[:max(len(output) - LZIP_TRAILER_SIZE, 0)], input, lzip_options(level), LZIP_HEADER_SIZE, false, codec, allocator) or_return
	lzip_write_header(output, props.dict_size)
	trailer := lzip_trailer(hash.crc32(input), i64(len(input)), i64(written + LZIP_TRAILER_SIZE))
	copy(output[written:], trailer[:])
	return written + LZIP_TRAILER_SIZE, nil
}

/*
Compresses a byte slice to a single-member lzip file into a dynamic array

*Allocates Using Provided Allocator*

Inputs:
- output: Replaced by the compressed data; emptied on error
- input: The data to compress
- level: (default: .Default)
- options: Caps the output size and working memory, and reports progress (default: {})
- allocator: For the encoder's state, and for `output` if it has no allocator yet
  (default: context.allocator)

Returns:
- err: As `compress_to_dynamic`
*/
compress_lzip_to_dynamic :: proc(output: ^[dynamic]u8, input: []u8, level := Level.Default, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	if output == nil {
		return General_Error.Incompatible_Options
	}
	codec := lzip_codec_options(options) or_return
	props: Properties
	props, err = encode_to_dynamic(output, input, lzip_options(level), LZIP_HEADER_SIZE, false, codec, allocator)
	written := len(output)
	if err == nil {
		err = non_zero_resize(output, written + LZIP_TRAILER_SIZE)
	}
	if err != nil {
		non_zero_resize(output, 0)
		return
	}
	lzip_write_header(output[:], props.dict_size)
	trailer := lzip_trailer(hash.crc32(input), i64(len(input)), i64(len(output)))
	copy(output[written:], trailer[:])
	return nil
}

/*
Sets up a `Writer` that compresses to a single-member lzip file on an `io.Writer`

The dictionary shrinks as for `writer_init`; `writer_finish` writes the trailer.

*Allocates Using Provided Allocator*

Inputs:
- lw: The writer; it's cleared first
- w: Where the compressed stream goes; it's never closed
- level: (default: .Default)
- input_size: The exact bytes that will be written, or -1 if unknown (default: -1)
- options: Caps the working memory and reports progress (default: {})
- allocator: (default: context.allocator)

Returns:
- err: As `writer_init`
*/
writer_init_lzip :: proc(lw: ^Writer, w: io.Writer, level := Level.Default, input_size: i64 = -1, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	_, err = writer_create(lw, w, .Lzip, level_options(level), input_size, options, allocator)
	return
}

@(private)
lzip_options :: proc(level: Level) -> (options: Options) {
	options = level_options(level)
	options.end_marker = true
	return
}

@(private)
lzip_codec_options :: proc "contextless" (options: compress.Options) -> (codec: compress.Options, err: Error) {
	codec = options
	if codec.max_output_size >= 0 {
		limit := compress.output_limit(options)
		if limit <= LZIP_TRAILER_SIZE {
			return {}, General_Error.Output_Too_Short
		}
		codec.max_output_size = limit - LZIP_TRAILER_SIZE
	}
	return
}

@(private)
lzip_write_header :: proc "contextless" (output: []u8, dict_size: u32) {
	exponent := u32(32 - intrinsics.count_leading_zeros(dict_size - 1))
	base     := u32(1) << exponent
	fraction := (base - dict_size) / (base / 16)
	copy(output, LZIP_MAGIC[:])
	output[4] = LZIP_VERSION
	output[5] = u8(exponent | fraction << 5)
}

@(private)
lzip_trailer :: proc "contextless" (crc: u32, data_size, member_size: i64) -> (trailer: [LZIP_TRAILER_SIZE]u8) {
	t := Lzip_Trailer{crc32 = u32le(crc), data_size = u64le(data_size), member_size = u64le(member_size)}
	return transmute([LZIP_TRAILER_SIZE]u8)t
}

@(private)
lzip_member_begin :: proc(d: ^Decoder, z: ^compress.Context, m: ^Lzip_Member, data_start: int) -> (err: Error) {
	header: [LZIP_HEADER_SIZE]u8
	if read_err := compress.read_slice(z, header[:]); read_err != nil {
		return input_error(read_err)
	}
	if string(header[:4]) != string(LZIP_MAGIC[:]) {
		return LZIP_Error.Invalid_Magic
	}
	if header[4] != LZIP_VERSION {
		return LZIP_Error.Unsupported_Version
	}
	dict_size := u32(1) << (header[5] & 0x1F)
	if dict_size > DICT_SIZE_MIN {
		dict_size -= dict_size / 16 * u32(header[5] >> 5)
	}
	if dict_size < DICT_SIZE_MIN || dict_size > LZIP_DICT_SIZE_MAX {
		return LZIP_Error.Invalid_Dictionary_Size
	}
	m.crc32      = 0
	m.data_start = data_start
	m.start_in   = d.consumed
	d.consumed  += LZIP_HEADER_SIZE
	d.dict_size  = dict_size
	d.processed  = 0
	d.check_dict = 0
	decoder_reset_state(d)
	return rc_init(d, z)
}

@(private)
lzip_member_end :: proc(d: ^Decoder, z: ^compress.Context, o: ^Output, m: ^Lzip_Member, eos: bool, size: int) -> (more: bool, err: Error) {
	if err = lzma_finish(d, z, o, -1, eos, ignore_code = true); err != nil {
		if size >= 0 && err == General_Error.Output_Too_Short {
			err = General_Error.Size_Mismatch
		}
		return
	}
	if d.marker != 0 {
		return false, LZIP_Error.Invalid_Marker
	}
	trailer, trailer_err := compress.read_data(z, Lzip_Trailer)
	if trailer_err != nil {
		return false, input_error(trailer_err)
	}
	d.consumed += LZIP_TRAILER_SIZE
	data_size  := o.base + o.written - m.data_start
	switch {
	case u32(trailer.crc32) != m.crc32:
		return false, LZIP_Error.Data_CRC_Invalid
	case u64(trailer.data_size) != u64(data_size):
		return false, LZIP_Error.Data_Size_Invalid
	case i64(trailer.member_size) != d.consumed - m.start_in:
		return false, LZIP_Error.Member_Size_Invalid
	}
	m.count += 1
	m.empty ||= data_size == 0
	more = lzip_next(z) or_return
	switch {
	case m.empty && (more || m.count > 1):
		return false, LZIP_Error.Empty_Member
	case !more && size >= 0 && o.base + o.written != size:
		return false, General_Error.Size_Mismatch
	}
	return
}

@(private)
lzip_next :: proc(z: ^compress.Context) -> (more: bool, err: Error) {
	if refill_err := compress.refill_window(z, LZIP_HEADER_SIZE + 1); refill_err != nil && !input_ended(refill_err) {
		return false, refill_err
	}
	head    := z.window[:min(len(z.window), len(LZIP_MAGIC))]
	matches := 0
	for b, i in head {
		if b == LZIP_MAGIC[i] {
			matches += 1
		}
	}
	switch {
	case len(head) == 0:
		return false, nil
	case matches == len(LZIP_MAGIC):
		return true, nil
	case matches == len(head):
		return false, General_Error.Stream_Too_Short
	case len(z.window) > LZIP_HEADER_SIZE && matches > 1:
		return false, LZIP_Error.Invalid_Magic
	}
	return false, nil
}

@(private)
lzip_stream_next :: proc(r: ^Reader, eos: bool) -> (err: Error) {
	o := &r.out
	if !(lzip_member_end(&r.decoder, r.z, o, &r.lzip, eos, r.size) or_return) {
		r.done = true
		return nil
	}
	lzip_member_begin(&r.decoder, r.z, &r.lzip, o.base + o.written) or_return
	if int(r.decoder.dict_size) > r.keep {
		return window_plan(r, r.decoder.dict_size)
	}
	return nil
}
