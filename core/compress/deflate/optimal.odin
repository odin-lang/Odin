package compress_deflate

import "base:intrinsics"
import "core:compress"
import "core:hash"
import "core:math"
import "core:slice"

compress_raw_optimal :: proc(output: ^[dynamic]u8, input: []u8, optimal_options := Optimal_Options{}, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator
	return optimal_compress_framed(output, input, .Raw, optimal_options, options)
}

compress_zlib_optimal :: proc(output: ^[dynamic]u8, input: []u8, optimal_options := Optimal_Options{}, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator
	return optimal_compress_framed(output, input, .Zlib, optimal_options, options)
}

compress_gzip_optimal :: proc(output: ^[dynamic]u8, input: []u8, optimal_options := Optimal_Options{}, options: compress.Options = {}, allocator := context.allocator) -> (err: Error) {
	context.allocator = allocator
	return optimal_compress_framed(output, input, .Gzip, optimal_options, options)
}

@(private="file")
OPTIMAL_MASTER_BLOCK_SIZE :: 2 * 1024 * 1024
@(private="file")
OPTIMAL_HASH3_BITS :: 15
@(private="file")
OPTIMAL_HASH3_SIZE :: 1 << OPTIMAL_HASH3_BITS
@(private="file")
OPTIMAL_HASH4_BITS :: 16
@(private="file")
OPTIMAL_HASH4_SIZE :: 1 << OPTIMAL_HASH4_BITS
@(private="file")
OPTIMAL_MAX_CHAIN3 :: 64
@(private="file")
OPTIMAL_MAX_CHAIN4 :: 2048
@(private="file")
OPTIMAL_COST_SHIFT :: 8
@(private="file")
OPTIMAL_COST_ONE :: u32(1) << OPTIMAL_COST_SHIFT
@(private="file")
OPTIMAL_SPLIT_MIN_BYTES :: 1024
@(private="file")
OPTIMAL_SPLIT_BUCKETS :: 512
@(private="file")
OPTIMAL_MAX_SPLITS_CAP :: 64

@(private="file")
Optimal_Writer :: struct {
	bit_buffer: u64,
	bit_count:  i32,
	codes:      Deflate_Codes,
}

@(private="file")
Optimal_Cost_Model :: struct {
	literal:  [256]u32,
	length:   [DEFLATE_MATCH_MAX + 1]u32,
	distance: [30]u32,
}

@(private="file")
Optimal_Cache :: struct {
	offsets: []u32,
	matches: [dynamic]u32,
}

@(private="file")
Optimal_Parse :: struct {
	sequences:   [dynamic]Deflate_Sequence,
	frequencies: Deflate_Frequency,
	cost:        i64,
	block_start: int,
	block_end:   int,
}

@(private="file")
Optimal_DP_Scratch :: struct {
	costs:     []u32,
	best_len:  []u16,
	best_dist: []u16,
	reversed:  [dynamic]Deflate_Sequence,
}

@(private="file")
Optimal_Progress :: struct {
	options:      compress.Options,
	input_len:    int,
	bytes_out:    int,
	master_start: int,
	master_end:   int,
}

@(private="file")
optimal_compress_framed :: proc(output: ^[dynamic]u8, input: []u8, format: Format, optimal_options: Optimal_Options, options: compress.Options) -> (err: Error) {
	if output == nil || optimal_options.iterations < 0 || optimal_options.max_block_splits < 0 || options.max_output_size < 0 || options.max_memory < 0 || options.progress_interval < 0 {
		return General_Error.Incompatible_Options
	}

	bound: int
	switch format {
	case .Raw:  bound = compress_raw_bound(len(input))
	case .Zlib: bound = compress_zlib_bound(len(input))
	case .Gzip: bound = compress_gzip_bound(len(input))
	case .Raw64:
		return General_Error.Incompatible_Options
	}
	if bound < 0 {
		return General_Error.Incompatible_Options
	}

	iterations := optimal_options.iterations if optimal_options.iterations > 0 else OPTIMAL_DEFAULT_ITERATIONS
	max_splits := optimal_options.max_block_splits if optimal_options.max_block_splits > 0 else OPTIMAL_DEFAULT_MAX_SPLITS
	if max_splits > OPTIMAL_MAX_SPLITS_CAP {
		max_splits = OPTIMAL_MAX_SPLITS_CAP
	}

	output_limit := min(bound, compress.output_limit(options))
	header_size  := ZLIB_HEADER_SIZE if format == .Zlib else (size_of(Gzip_Header) if format == .Gzip else 0)
	trailer_size := size_of(u32be) if format == .Zlib else (size_of(Gzip_Trailer) if format == .Gzip else 0)
	if output_limit < header_size + trailer_size {
		clear(output)
		return General_Error.Output_Too_Short
	}

	chunk_limit  := min(len(input), OPTIMAL_MASTER_BLOCK_SIZE)
	memory_limit := compress.memory_limit(options)
	hash_bytes   := (OPTIMAL_HASH3_SIZE + OPTIMAL_HASH4_SIZE + 2 * DEFLATE_WINDOW_SIZE) * size_of(i32)
	if chunk_limit > 0 {
		min_workspace := hash_bytes + chunk_limit * 16
		if min_workspace > memory_limit {
			adjusted := (memory_limit - hash_bytes) / 16
			if adjusted < DEFLATE_WINDOW_SIZE {
				clear(output)
				return General_Error.Memory_Limit_Exceeded
			}
			chunk_limit = min(chunk_limit, adjusted)
		}
	}

	out_buf := make([dynamic]u8, 0, min(output_limit, max(len(input) + header_size + trailer_size + 64, 256))) or_return
	defer delete(out_buf)

	writer: Optimal_Writer
	switch format {
	case .Raw:
	case .Zlib:
		header := deflate_zlib_header(.Best)
		append(&out_buf, header[0], header[1]) or_return
	case .Gzip:
		header := deflate_gzip_header(.Best)
		raw    := transmute([size_of(Gzip_Header)]u8)header
		append(&out_buf, ..raw[:]) or_return
	case .Raw64:
	}

	if len(input) == 0 {
		block_buf: [16]u8
		q := block_buf[:]
		deflate_store(&q, &writer, true, input, 0, 0)
		deflate_align(&q, &writer)
		written := len(block_buf) - len(q)
		if len(out_buf) + written + trailer_size > output_limit {
			clear(output)
			return General_Error.Output_Too_Short
		}
		append(&out_buf, ..block_buf[:written]) or_return
	} else {
		hash3_head := make([]i32, OPTIMAL_HASH3_SIZE) or_return
		defer delete(hash3_head)
		hash3_prev := make([]i32, DEFLATE_WINDOW_SIZE) or_return
		defer delete(hash3_prev)
		hash4_head := make([]i32, OPTIMAL_HASH4_SIZE) or_return
		defer delete(hash4_head)
		hash4_prev := make([]i32, DEFLATE_WINDOW_SIZE) or_return
		defer delete(hash4_prev)

		cache: Optimal_Cache
		defer delete(cache.offsets)
		defer delete(cache.matches)

		dp_scratch: Optimal_DP_Scratch
		defer delete(dp_scratch.costs)
		defer delete(dp_scratch.best_len)
		defer delete(dp_scratch.best_dist)
		defer delete(dp_scratch.reversed)

		block_scratch: []u8
		defer delete(block_scratch)

		progress := Optimal_Progress{options = options, input_len = len(input)}
		pos := 0
		for pos < len(input) {
			master_end := min(pos + chunk_limit, len(input))
			is_final_master := master_end == len(input)
			progress.bytes_out    = len(out_buf)
			progress.master_start = pos
			progress.master_end   = master_end

			optimal_build_match_cache(&cache, input, pos, master_end, hash3_head, hash3_prev, hash4_head, hash4_prev, &progress) or_return

			split_bounds: [OPTIMAL_MAX_SPLITS_CAP + 2]int
			block_count := optimal_split_master_block(split_bounds[:], &cache, &dp_scratch, input, pos, master_end, max_splits) or_return
			optimal_report_progress(&progress, master_end, refining = false) or_return

			parses := make([]Optimal_Parse, block_count) or_return
			defer {
				for &p in parses {
					delete(p.sequences)
				}
				delete(parses)
			}

			for b in 0 ..< block_count {
				b_start := split_bounds[b]
				b_end   := split_bounds[b + 1]
				optimal_refine_block(&parses[b], &cache, &dp_scratch, input, pos, b_start, b_end, iterations, &progress) or_return
				optimal_report_progress(&progress, b_end, refining = true) or_return
			}

			merged_count := optimal_merge_adjacent_blocks(parses[:block_count]) or_return

			for b in 0 ..< merged_count {
				p       := &parses[b]
				is_last := is_final_master && (b + 1 == merged_count)
				needed  := compress_raw_bound(p.block_end - p.block_start) + 16
				if len(block_scratch) < needed {
					delete(block_scratch)
					block_scratch = non_zero_make([]u8, needed) or_return
				}
				q := block_scratch
				optimal_emit_block(&q, &writer, is_last, input, p)
				if is_last {
					deflate_align(&q, &writer)
				}
				written := len(block_scratch) - len(q)
				if len(out_buf) + written + trailer_size > output_limit {
					clear(output)
					return General_Error.Output_Too_Short
				}
				append(&out_buf, ..block_scratch[:written]) or_return
			}

			pos = master_end
			compress.report_progress(options, i64(pos), i64(len(out_buf)), i64(len(input)), -1) or_return
		}
	}

	switch format {
	case .Raw:
	case .Zlib:
		checksum := u32be(hash.adler32(input))
		raw      := transmute([4]u8)checksum
		append(&out_buf, ..raw[:]) or_return
	case .Gzip:
		trailer := Gzip_Trailer{
			crc32 = u32le(hash.crc32(input)),
			size  = u32le(u32(len(input))),
		}
		raw := transmute([size_of(Gzip_Trailer)]u8)trailer
		append(&out_buf, ..raw[:]) or_return
	case .Raw64:
	}

	if len(out_buf) > output_limit {
		clear(output)
		return General_Error.Output_Too_Short
	}

	clear(output)
	append(output, ..out_buf[:]) or_return
	return nil
}

@(private="file")
optimal_hash24 :: #force_inline proc "contextless" (b: []u8) -> u32 #no_bounds_check {
	n := u32(b[0]) | (u32(b[1]) << 8) | (u32(b[2]) << 16)
	return (n * 0x9E377989) >> (32 - OPTIMAL_HASH3_BITS)
}

@(private="file")
optimal_hash32 :: #force_inline proc "contextless" (b: []u8) -> u32 #no_bounds_check {
	n := intrinsics.unaligned_load((^u32)(raw_data(b)))
	return (n * 0x9E377989) >> (32 - OPTIMAL_HASH4_BITS)
}

@(private="file")
optimal_hash_run :: #force_inline proc "contextless" (b: u8, run_len: int) -> u32 #no_bounds_check {
	n := u32(b) | (u32(run_len) << 8) | 0x8000_0000
	return (n * 0x9E377989) >> (32 - OPTIMAL_HASH4_BITS)
}

@(private="file")
optimal_report_progress :: proc(progress: ^Optimal_Progress, position: int, refining: bool) -> (err: Error) {
	if progress.options.progress == nil {
		return nil
	}
	length := progress.master_end - progress.master_start
	done   := (position - progress.master_start + (length if refining else 0)) / 2
	return compress.report_progress(progress.options, i64(progress.master_start + done), i64(progress.bytes_out), i64(progress.input_len), -1)
}

@(private="file")
optimal_build_match_cache :: proc(cache: ^Optimal_Cache, input: []u8, master_start, master_end: int, hash3_head, hash3_prev, hash4_head, hash4_prev: []i32, progress: ^Optimal_Progress) -> (err: Error) #no_bounds_check {
	block_len := master_end - master_start
	if len(cache.offsets) < block_len + 1 {
		delete(cache.offsets)
		cache.offsets = make([]u32, block_len + 1) or_return
	}
	clear(&cache.matches)
	if cap(cache.matches) < block_len * 3 {
		reserve(&cache.matches, block_len * 3) or_return
	}

	slice.fill(hash3_head, -1)
	slice.fill(hash3_prev, -1)
	slice.fill(hash4_head, -1)
	slice.fill(hash4_prev, -1)

	history_start := max(0, master_start - DEFLATE_WINDOW_SIZE)
	window_len    := master_end - history_start
	same          := non_zero_make([]u16, window_len) or_return
	defer delete(same)
	if window_len > 0 {
		same[window_len - 1] = 1
		for idx := window_len - 2; idx >= 0; idx -= 1 {
			if input[history_start + idx] == input[history_start + idx + 1] {
				v := same[idx + 1] + 1
				same[idx] = v if v <= DEFLATE_MATCH_MAX else DEFLATE_MATCH_MAX
			} else {
				same[idx] = 1
			}
		}
	}

	seed_end3 := min(master_start, master_end - 2)
	seed_end4 := min(master_start, master_end - 3)
	for p := history_start; p < seed_end3; p += 1 {
		run_len := int(same[p - history_start])
		if run_len >= DEFLATE_MATCH_MAX && p > history_start && input[p] == input[p - 1] {
			continue
		}
		h3 := optimal_hash24(input[p:])
		hash3_prev[p & DEFLATE_WINDOW_MASK] = hash3_head[h3]
		hash3_head[h3] = i32(p)
		if p < seed_end4 {
			h4 := optimal_hash_run(input[p], run_len) if run_len >= DEFLATE_MATCH_MIN else optimal_hash32(input[p:])
			hash4_prev[p & DEFLATE_WINDOW_MASK] = hash4_head[h4]
			hash4_head[h4] = i32(p)
		}
	}

	interval    := compress.progress_interval(progress.options)
	next_report := master_start + interval
	for p := master_start; p < master_end; p += 1 {
		if p >= next_report {
			optimal_report_progress(progress, p, refining = false) or_return
			next_report += interval
		}
		rel := p - master_start
		cache.offsets[rel] = u32(len(cache.matches))

		remaining := master_end - p
		if remaining < DEFLATE_MATCH3_MIN {
			continue
		}
		max_match := min(remaining, DEFLATE_MATCH_MAX)
		run_len   := min(int(same[p - history_start]), max_match)

		best_len := DEFLATE_MATCH3_MIN - 1
		if p > history_start && input[p] == input[p - 1] && run_len >= DEFLATE_MATCH3_MIN {
			best_len = run_len
			append(&cache.matches, u32(run_len) | (u32(1) << 16)) or_return
			if best_len == max_match {
				continue
			}
		}

		h3    := optimal_hash24(input[p:])
		cand3 := hash3_head[h3]
		hash3_prev[p & DEFLATE_WINDOW_MASK] = cand3
		hash3_head[h3] = i32(p)

		cand4: i32 = -1
		if remaining >= DEFLATE_MATCH_MIN {
			h4    := optimal_hash_run(input[p], run_len) if run_len >= DEFLATE_MATCH_MIN else optimal_hash32(input[p:])
			cand4  = hash4_head[h4]
			hash4_prev[p & DEFLATE_WINDOW_MASK] = cand4
			hash4_head[h4] = i32(p)
		}

		limit := max(history_start, p - DEFLATE_WINDOW_SIZE)
		b0    := input[p]
		b1    := input[p + 1]
		b2    := input[p + 2]

		if best_len < DEFLATE_MATCH3_MIN {
			steps := OPTIMAL_MAX_CHAIN3
			for cand3 >= i32(limit) && steps > 0 {
				steps -= 1
				c_pos := int(cand3)
				if input[c_pos] == b0 && input[c_pos + 1] == b1 && input[c_pos + 2] == b2 {
					n := 3
					for n < max_match && input[c_pos + n] == input[p + n] {
						n += 1
					}
					best_len = n
					dist     := p - c_pos
					append(&cache.matches, u32(n) | (u32(dist) << 16)) or_return
					break
				}
				next_cand := hash3_prev[c_pos & DEFLATE_WINDOW_MASK]
				if next_cand >= cand3 {
					break
				}
				cand3 = next_cand
			}
		}

		if remaining >= DEFLATE_MATCH_MIN && best_len < max_match {
			min_cand_dist := 0
			if best_len >= DEFLATE_MATCH3_MIN {
				min_cand_dist = int(cache.matches[len(cache.matches) - 1] >> 16)
			}
			scan_start := deflate_load_u32(input[p:])
			scan_end: u64
			if best_len >= 8 {
				scan_end = deflate_load_u64(input[p + best_len - 7:])
			}
			steps := OPTIMAL_MAX_CHAIN4
			for cand4 >= i32(limit) && steps > 0 {
				steps -= 1
				c_pos := int(cand4)
				if p - c_pos > min_cand_dist {
					end_ok := true
					if best_len >= 8 {
						end_ok = deflate_load_u64(input[c_pos + best_len - 7:]) == scan_end
					} else if best_len >= 4 {
						end_ok = input[c_pos + best_len] == input[p + best_len]
					}
					if end_ok && deflate_load_u32(input[c_pos:]) == scan_start {
						n := 4
						for n + 8 <= max_match {
							x := deflate_load_u64(input[c_pos + n:]) ~ deflate_load_u64(input[p + n:])
							if x != 0 {
								n += int(deflate_first_difference(x))
								break
							}
							n += 8
						}
						for n < max_match && input[c_pos + n] == input[p + n] {
							n += 1
						}
						if n > best_len {
							best_len = n
							dist     := p - c_pos
							append(&cache.matches, u32(n) | (u32(dist) << 16)) or_return
							if best_len == max_match {
								break
							}
							if best_len >= 8 {
								scan_end = deflate_load_u64(input[p + best_len - 7:])
							}
						}
					}
				}
				next_cand := hash4_prev[c_pos & DEFLATE_WINDOW_MASK]
				if next_cand >= cand4 {
					break
				}
				cand4 = next_cand
			}
		}
	}
	cache.offsets[block_len] = u32(len(cache.matches))
	return nil
}

@(private="file")
optimal_distance_code :: #force_inline proc "contextless" (distance: int) -> int #no_bounds_check {
	d := u32(distance)
	if d <= 4 {
		return int(d - 1)
	}
	extra := 30 - intrinsics.count_leading_zeros(d - 1)
	return int(((extra + 1) << 1) + (((d - 1) >> extra) & 1))
}

@(private="file")
optimal_init_fixed_model :: proc(model: ^Optimal_Cost_Model) #no_bounds_check {
	for s in 0 ..< 256 {
		model.literal[s] = u32(DEFLATE_FIXED_LITERAL_LENGTH[s]) << OPTIMAL_COST_SHIFT
	}
	for l in DEFLATE_MATCH3_MIN ..= DEFLATE_MATCH_MAX {
		slot := int(DEFLATE_LENGTH_SLOT[l])
		bits := u32(DEFLATE_FIXED_LITERAL_LENGTH[257 + slot]) + u32(DEFLATE_LENGTH_EXTRA_BITS[slot])
		model.length[l] = bits << OPTIMAL_COST_SHIFT
	}
	for d in 0 ..< 30 {
		bits := u32(5) + u32(DEFLATE_DISTANCE_EXTRA_BITS[d])
		model.distance[d] = bits << OPTIMAL_COST_SHIFT
	}
}

@(private="file")
optimal_init_entropy_model :: proc(model: ^Optimal_Cost_Model, frequencies: ^Deflate_Frequency) #no_bounds_check {
	lit_total: u64 = 1
	for s in 0 ..< 286 {
		lit_total += u64(frequencies.literal[s])
	}
	dist_total: u64 = 0
	for d in 0 ..< 30 {
		dist_total += u64(frequencies.distance[d])
	}

	lit_log_total  := math.log2(f64(lit_total))
	dist_log_total := math.log2(f64(max(dist_total, 1)))
	lit_missing    := u32(min(f64(15), lit_log_total) * f64(OPTIMAL_COST_ONE))
	dist_missing   := u32(min(f64(15), dist_log_total) * f64(OPTIMAL_COST_ONE))

	for s in 0 ..< 256 {
		f := frequencies.literal[s]
		if f > 0 {
			bits := clamp(lit_log_total - math.log2(f64(f)), 1.0, 15.0)
			model.literal[s] = u32(bits * f64(OPTIMAL_COST_ONE))
		} else {
			model.literal[s] = lit_missing
		}
	}
	for l in DEFLATE_MATCH3_MIN ..= DEFLATE_MATCH_MAX {
		slot  := int(DEFLATE_LENGTH_SLOT[l])
		f     := frequencies.literal[257 + slot]
		extra := u32(DEFLATE_LENGTH_EXTRA_BITS[slot]) << OPTIMAL_COST_SHIFT
		if f > 0 {
			bits := clamp(lit_log_total - math.log2(f64(f)), 1.0, 15.0)
			model.length[l] = u32(bits * f64(OPTIMAL_COST_ONE)) + extra
		} else {
			model.length[l] = lit_missing + extra
		}
	}
	for d in 0 ..< 30 {
		f     := frequencies.distance[d]
		extra := u32(DEFLATE_DISTANCE_EXTRA_BITS[d]) << OPTIMAL_COST_SHIFT
		if f > 0 {
			bits := clamp(dist_log_total - math.log2(f64(f)), 1.0, 15.0)
			model.distance[d] = u32(bits * f64(OPTIMAL_COST_ONE)) + extra
		} else {
			model.distance[d] = dist_missing + extra
		}
	}
}

@(private="file")
optimal_init_huffman_model :: proc(model: ^Optimal_Cost_Model, frequencies: ^Deflate_Frequency) #no_bounds_check {
	block_frequencies := frequencies^
	block_frequencies.literal[DEFLATE_END_OF_BLOCK] += 1
	codes: Deflate_Codes
	deflate_huffman(codes.lengths.literal[:], codes.words.literal[:], block_frequencies.literal[:], DEFLATE_LITERAL_MAX_CODE_LENGTH)
	deflate_huffman(codes.lengths.distance[:], codes.words.distance[:], block_frequencies.distance[:], DEFLATE_DISTANCE_MAX_CODE_LENGTH)

	max_lit: u32 = 1
	for s in 0 ..< 286 {
		if u32(codes.lengths.literal[s]) > max_lit {
			max_lit = u32(codes.lengths.literal[s])
		}
	}
	max_dist: u32 = 1
	for d in 0 ..< 30 {
		if u32(codes.lengths.distance[d]) > max_dist {
			max_dist = u32(codes.lengths.distance[d])
		}
	}
	lit_missing  := min(max_lit + 1, 15) << OPTIMAL_COST_SHIFT
	dist_missing := min(max_dist + 1, 15) << OPTIMAL_COST_SHIFT

	for s in 0 ..< 256 {
		l := u32(codes.lengths.literal[s])
		model.literal[s] = (l << OPTIMAL_COST_SHIFT) if l > 0 else lit_missing
	}
	for l in DEFLATE_MATCH3_MIN ..= DEFLATE_MATCH_MAX {
		slot  := int(DEFLATE_LENGTH_SLOT[l])
		cl    := u32(codes.lengths.literal[257 + slot])
		extra := u32(DEFLATE_LENGTH_EXTRA_BITS[slot]) << OPTIMAL_COST_SHIFT
		model.length[l] = ((cl << OPTIMAL_COST_SHIFT) if cl > 0 else lit_missing) + extra
	}
	for d in 0 ..< 30 {
		cl    := u32(codes.lengths.distance[d])
		extra := u32(DEFLATE_DISTANCE_EXTRA_BITS[d]) << OPTIMAL_COST_SHIFT
		model.distance[d] = ((cl << OPTIMAL_COST_SHIFT) if cl > 0 else dist_missing) + extra
	}
}

@(private="file")
optimal_dp_parse :: proc(parse: ^Optimal_Parse, cache: ^Optimal_Cache, scratch: ^Optimal_DP_Scratch, input: []u8, master_start, block_start, block_end: int, model: ^Optimal_Cost_Model) -> (err: Error) #no_bounds_check {
	n := block_end - block_start
	if len(scratch.costs) < n + 1 {
		delete(scratch.costs)
		delete(scratch.best_len)
		delete(scratch.best_dist)
		scratch.costs     = non_zero_make([]u32, n + 1) or_return
		scratch.best_len  = non_zero_make([]u16, n + 1) or_return
		scratch.best_dist = non_zero_make([]u16, n + 1) or_return
	}

	costs     := scratch.costs[:n + 1]
	best_len  := scratch.best_len[:n + 1]
	best_dist := scratch.best_dist[:n + 1]
	slice.fill(costs, max(u32))
	costs[0]     = 0
	best_len[0]  = 0
	best_dist[0] = 0

	cache_base := block_start - master_start
	matches    := cache.matches[:]

	for i in 0 ..< n {
		base_cost := costs[i]
		lit_cost  := base_cost + model.literal[input[block_start + i]]
		if lit_cost < costs[i + 1] {
			costs[i + 1]     = lit_cost
			best_len[i + 1]  = 1
			best_dist[i + 1] = 0
		}

		max_len := min(n - i, DEFLATE_MATCH_MAX)
		if max_len < DEFLATE_MATCH3_MIN {
			continue
		}

		m_start := cache.offsets[cache_base + i]
		m_end   := cache.offsets[cache_base + i + 1]
		prev_l  := DEFLATE_MATCH3_MIN - 1
		for m_idx := m_start; m_idx < m_end; m_idx += 1 {
			packed := matches[m_idx]
			m_len  := min(int(packed & 0xFFFF), max_len)
			if m_len <= prev_l {
				continue
			}
			m_dist := int(packed >> 16)
			d_cost := base_cost + model.distance[optimal_distance_code(m_dist)]
			for l := prev_l + 1; l <= m_len; l += 1 {
				cand_cost := d_cost + model.length[l]
				if cand_cost < costs[i + l] {
					costs[i + l]     = cand_cost
					best_len[i + l]  = u16(l)
					best_dist[i + l] = u16(m_dist)
				}
			}
			prev_l = m_len
			if prev_l == max_len {
				break
			}
		}
	}

	clear(&scratch.reversed)
	pos := n
	for pos > 0 {
		l := int(best_len[pos])
		d := int(best_dist[pos])
		if d == 0 {
			run_end := pos
			for pos > 0 && best_dist[pos] == 0 {
				pos -= 1
			}
			append(&scratch.reversed, Deflate_Sequence{distance = i32(block_start + pos), length = i32(run_end - pos)}) or_return
		} else {
			pos -= l
			append(&scratch.reversed, Deflate_Sequence{distance = -i32(d), length = i32(l)}) or_return
		}
	}

	clear(&parse.sequences)
	parse.frequencies = {}
	parse.block_start = block_start
	parse.block_end   = block_end

	for i := len(scratch.reversed) - 1; i >= 0; i -= 1 {
		seq := scratch.reversed[i]
		append(&parse.sequences, seq) or_return
		deflate_count_sequence(&parse.frequencies, input, seq, false)
	}
	parse.cost = optimal_block_cost(&parse.frequencies, n)
	return nil
}

@(private="file")
optimal_block_cost :: proc(frequencies: ^Deflate_Frequency, block_length: int) -> i64 #no_bounds_check {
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

	dynamic_cost, stored_cost, _ := deflate_block_costs(&block_frequencies, &codes.lengths, i32(block_length), precode_count, precode_frequencies[:], precode_lengths[:], false)
	fixed_cost := deflate_fixed_cost(&block_frequencies, false)
	return 3 + i64(min(dynamic_cost, stored_cost, fixed_cost))
}

@(private="file")
optimal_refine_block :: proc(best: ^Optimal_Parse, cache: ^Optimal_Cache, scratch: ^Optimal_DP_Scratch, input: []u8, master_start, block_start, block_end, iterations: int, progress: ^Optimal_Progress) -> (err: Error) {
	model: Optimal_Cost_Model
	optimal_init_fixed_model(&model)

	trial: Optimal_Parse
	defer delete(trial.sequences)

	optimal_dp_parse(best, cache, scratch, input, master_start, block_start, block_end, &model) or_return
	if iterations <= 1 {
		return nil
	}

	prev_frequencies := best.frequencies
	blended          := best.frequencies
	discrete_start   := max(2, (iterations + 1) / 2)

	for iter in 1 ..< iterations {
		optimal_report_progress(progress, block_start + (block_end - block_start) * iter / iterations, refining = true) or_return
		if iter == discrete_start {
			blended = best.frequencies
			prev_frequencies = {}
		}
		if iter >= discrete_start {
			optimal_init_huffman_model(&model, &blended)
		} else {
			optimal_init_entropy_model(&model, &blended)
		}
		optimal_dp_parse(&trial, cache, scratch, input, master_start, block_start, block_end, &model) or_return

		if trial.cost < best.cost {
			best.cost        = trial.cost
			best.frequencies = trial.frequencies
			clear(&best.sequences)
			append(&best.sequences, ..trial.sequences[:]) or_return
		}

		if trial.frequencies == prev_frequencies {
			if iter < discrete_start {
				iter_next := discrete_start - 1
				if iter < iter_next {
					blended = best.frequencies
					prev_frequencies = {}
					optimal_init_huffman_model(&model, &blended)
					optimal_dp_parse(&trial, cache, scratch, input, master_start, block_start, block_end, &model) or_return
					if trial.cost < best.cost {
						best.cost        = trial.cost
						best.frequencies = trial.frequencies
						clear(&best.sequences)
						append(&best.sequences, ..trial.sequences[:]) or_return
					}
					break
				}
			}
			break
		}
		prev_frequencies = trial.frequencies

		if iter % 3 == 0 {
			for s in 0 ..< DEFLATE_LITERAL_SYMBOLS {
				blended.literal[s] = (blended.literal[s] + trial.frequencies.literal[s] + 1) >> 1
			}
			for d in 0 ..< DEFLATE_DISTANCE_SYMBOLS {
				blended.distance[d] = (blended.distance[d] + trial.frequencies.distance[d] + 1) >> 1
			}
		} else {
			blended = trial.frequencies
		}
	}
	return nil
}

@(private="file")
optimal_split_master_block :: proc(bounds: []int, cache: ^Optimal_Cache, scratch: ^Optimal_DP_Scratch, input: []u8, master_start, master_end, max_splits: int) -> (block_count: int, err: Error) {
	bounds[0] = master_start
	bounds[1] = master_end
	block_count = 1
	master_len := master_end - master_start
	if max_splits <= 0 || master_len < OPTIMAL_SPLIT_MIN_BYTES * 2 {
		return block_count, nil
	}

	model: Optimal_Cost_Model
	optimal_init_fixed_model(&model)
	initial: Optimal_Parse
	defer delete(initial.sequences)
	optimal_dp_parse(&initial, cache, scratch, input, master_start, master_start, master_end, &model) or_return

	bucket_count := min(OPTIMAL_SPLIT_BUCKETS, master_len / (OPTIMAL_SPLIT_MIN_BYTES / 2))
	if bucket_count < 2 {
		return block_count, nil
	}

	prefix := make([]Deflate_Frequency, bucket_count + 1) or_return
	defer delete(prefix)
	positions := make([]int, bucket_count + 1) or_return
	defer delete(positions)

	bucket    := 0
	pos       := master_start
	positions[0] = master_start
	target    := master_start + master_len / bucket_count

	for seq in initial.sequences {
		if seq.distance >= 0 {
			lit_pos := int(seq.distance)
			lit_end := lit_pos + int(seq.length)
			for lit_pos < lit_end {
				if pos >= target && bucket + 1 < bucket_count {
					bucket += 1
					positions[bucket] = pos
					prefix[bucket + 1] = prefix[bucket]
					target = master_start + (master_len * (bucket + 1)) / bucket_count
				}
				step_end := lit_end
				if bucket + 1 < bucket_count && target > pos {
					step_end = min(lit_end, lit_pos + (target - pos))
				}
				for b in input[lit_pos:step_end] {
					prefix[bucket + 1].literal[b] += 1
				}
				adv := step_end - lit_pos
				lit_pos += adv
				pos     += adv
			}
		} else {
			if pos >= target && bucket + 1 < bucket_count {
				bucket += 1
				positions[bucket] = pos
				prefix[bucket + 1] = prefix[bucket]
				target = master_start + (master_len * (bucket + 1)) / bucket_count
			}
			deflate_count_sequence(&prefix[bucket + 1], input, seq, false)
			pos += int(seq.length)
		}
	}
	actual_buckets := bucket + 1
	positions[actual_buckets] = master_end
	if actual_buckets < 2 {
		return block_count, nil
	}

	Split_Range :: struct {
		lo: int,
		hi: int,
	}
	ranges: [OPTIMAL_MAX_SPLITS_CAP + 1]Split_Range
	ranges[0] = {0, actual_buckets}
	range_count := 1

	for range_count <= max_splits {
		best_gain: i64 = 0
		best_range    := -1
		best_mid      := -1

		for r in 0 ..< range_count {
			lo := ranges[r].lo
			hi := ranges[r].hi
			if hi - lo < 2 || positions[hi] - positions[lo] < OPTIMAL_SPLIT_MIN_BYTES * 2 {
				continue
			}
			mid, gain := optimal_find_best_split(prefix[:actual_buckets + 1], positions[:actual_buckets + 1], lo, hi)
			if gain > best_gain {
				best_gain  = gain
				best_range = r
				best_mid   = mid
			}
		}

		if best_range < 0 {
			break
		}

		for r := range_count; r > best_range + 1; r -= 1 {
			ranges[r] = ranges[r - 1]
		}
		old_hi := ranges[best_range].hi
		ranges[best_range].hi  = best_mid
		ranges[best_range + 1] = {best_mid, old_hi}
		range_count           += 1
	}

	block_count = range_count
	for r in 0 ..< range_count {
		bounds[r] = positions[ranges[r].lo]
	}
	bounds[range_count] = master_end

	if block_count > 1 {
		optimal_refine_split_boundaries(bounds[:block_count + 1], initial.sequences[:], input, master_start)
	}
	return block_count, nil
}

@(private="file")
optimal_refine_split_boundaries :: proc(bounds: []int, sequences: []Deflate_Sequence, input: []u8, master_start: int) {
	FINE_BUCKETS :: 32
	block_count := len(bounds) - 1
	for b in 1 ..< block_count {
		left_start := bounds[b - 1]
		mid_pos    := bounds[b]
		right_end  := bounds[b + 1]
		win_lo     := max(left_start + OPTIMAL_SPLIT_MIN_BYTES, mid_pos - 4096)
		win_hi     := min(right_end - OPTIMAL_SPLIT_MIN_BYTES, mid_pos + 4096)
		win_len    := win_hi - win_lo
		if win_len < 256 {
			continue
		}

		left_base:  Deflate_Frequency
		right_tail: Deflate_Frequency
		sub_freq:   [FINE_BUCKETS + 1]Deflate_Frequency
		sub_pos:    [FINE_BUCKETS + 1]int

		sub_bucket := 0
		sub_pos[0]  = win_lo
		target     := win_lo + win_len / FINE_BUCKETS
		pos        := master_start

		for seq in sequences {
			seq_len := int(seq.length)
			seq_end := pos + seq_len
			if seq_end <= left_start {
				pos = seq_end
				continue
			}
			if pos >= right_end {
				break
			}
			if seq.distance >= 0 {
				lit_pos := int(seq.distance)
				lit_end := lit_pos + seq_len
				if pos < left_start {
					skip := left_start - pos
					lit_pos += skip
					pos      = left_start
				}
				if seq_end > right_end {
					lit_end -= seq_end - right_end
				}
				for lit_pos < lit_end {
					if pos < win_lo {
						step := min(lit_end - lit_pos, win_lo - pos)
						for c in input[lit_pos:lit_pos + step] {
							left_base.literal[c] += 1
						}
						lit_pos += step
						pos     += step
					} else if pos >= win_hi {
						step := lit_end - lit_pos
						for c in input[lit_pos:lit_pos + step] {
							right_tail.literal[c] += 1
						}
						lit_pos += step
						pos     += step
					} else {
						if pos >= target && sub_bucket + 1 < FINE_BUCKETS {
							sub_bucket += 1
							sub_pos[sub_bucket] = pos
							sub_freq[sub_bucket + 1] = sub_freq[sub_bucket]
							target = win_lo + (win_len * (sub_bucket + 1)) / FINE_BUCKETS
						}
						step_end := min(lit_end, lit_pos + (win_hi - pos))
						if sub_bucket + 1 < FINE_BUCKETS && target > pos {
							step_end = min(step_end, lit_pos + (target - pos))
						}
						for c in input[lit_pos:step_end] {
							sub_freq[sub_bucket + 1].literal[c] += 1
						}
						adv := step_end - lit_pos
						lit_pos += adv
						pos     += adv
					}
				}
			} else {
				if pos < win_lo {
					deflate_count_sequence(&left_base, input, seq, false)
				} else if pos >= win_hi {
					deflate_count_sequence(&right_tail, input, seq, false)
				} else {
					if pos >= target && sub_bucket + 1 < FINE_BUCKETS {
						sub_bucket += 1
						sub_pos[sub_bucket] = pos
						sub_freq[sub_bucket + 1] = sub_freq[sub_bucket]
						target = win_lo + (win_len * (sub_bucket + 1)) / FINE_BUCKETS
					}
					deflate_count_sequence(&sub_freq[sub_bucket + 1], input, seq, false)
				}
				pos = seq_end
			}
		}

		actual_sub := sub_bucket + 1
		sub_pos[actual_sub] = win_hi
		if actual_sub < 2 {
			continue
		}

		best_cost := max(i64)
		best_pos  := mid_pos
		left_f, right_f: Deflate_Frequency
		for s in 0 ..= actual_sub {
			cand_pos := sub_pos[s]
			for k in 0 ..< DEFLATE_LITERAL_SYMBOLS {
				left_f.literal[k]  = left_base.literal[k] + sub_freq[s].literal[k]
				right_f.literal[k] = right_tail.literal[k] + (sub_freq[actual_sub].literal[k] - sub_freq[s].literal[k])
			}
			for k in 0 ..< DEFLATE_DISTANCE_SYMBOLS {
				left_f.distance[k]  = left_base.distance[k] + sub_freq[s].distance[k]
				right_f.distance[k] = right_tail.distance[k] + (sub_freq[actual_sub].distance[k] - sub_freq[s].distance[k])
			}
			cost := optimal_block_cost(&left_f, cand_pos - left_start) + optimal_block_cost(&right_f, right_end - cand_pos)
			if cost < best_cost {
				best_cost = cost
				best_pos  = cand_pos
			}
		}
		bounds[b] = best_pos
	}
}

@(private="file")
optimal_find_best_split :: proc(prefix: []Deflate_Frequency, positions: []int, lo, hi: int) -> (best_mid: int, best_gain: i64) {
	whole: Deflate_Frequency
	deflate_frequency_range(&whole, &prefix[lo], &prefix[hi])
	whole_cost := optimal_block_cost(&whole, positions[hi] - positions[lo])

	left_freq, right_freq: Deflate_Frequency
	best_cost := whole_cost
	best_mid   = -1

	for mid in lo + 1 ..< hi {
		left_len  := positions[mid] - positions[lo]
		right_len := positions[hi] - positions[mid]
		if left_len < OPTIMAL_SPLIT_MIN_BYTES || right_len < OPTIMAL_SPLIT_MIN_BYTES {
			continue
		}
		deflate_frequency_range(&left_freq, &prefix[lo], &prefix[mid])
		deflate_frequency_range(&right_freq, &prefix[mid], &prefix[hi])
		cost := optimal_block_cost(&left_freq, left_len) + optimal_block_cost(&right_freq, right_len)
		if cost < best_cost {
			best_cost = cost
			best_mid  = mid
		}
	}

	if best_mid >= 0 {
		best_gain = whole_cost - best_cost
	}
	return best_mid, best_gain
}

@(private="file")
optimal_merge_adjacent_blocks :: proc(parses: []Optimal_Parse) -> (count: int, err: Error) {
	if len(parses) <= 1 {
		return len(parses), nil
	}
	count = len(parses)
	i    := 0
	for i + 1 < count {
		combined: Deflate_Frequency
		for s in 0 ..< DEFLATE_LITERAL_SYMBOLS {
			combined.literal[s] = parses[i].frequencies.literal[s] + parses[i + 1].frequencies.literal[s]
		}
		for d in 0 ..< DEFLATE_DISTANCE_SYMBOLS {
			combined.distance[d] = parses[i].frequencies.distance[d] + parses[i + 1].frequencies.distance[d]
		}
		merged_len  := parses[i + 1].block_end - parses[i].block_start
		merged_cost := optimal_block_cost(&combined, merged_len)
		if merged_cost <= parses[i].cost + parses[i + 1].cost {
			append(&parses[i].sequences, ..parses[i + 1].sequences[:]) or_return
			parses[i].frequencies = combined
			parses[i].block_end   = parses[i + 1].block_end
			parses[i].cost        = merged_cost
			delete(parses[i + 1].sequences)
			for j := i + 1; j + 1 < count; j += 1 {
				parses[j] = parses[j + 1]
			}
			parses[count - 1] = {}
			count -= 1
		} else {
			i += 1
		}
	}
	return count, nil
}

@(private="file")
optimal_emit_block :: proc(destination: ^[]u8, writer: ^Optimal_Writer, is_last: bool, input: []u8, parse: ^Optimal_Parse) #no_bounds_check {
	block_length := i32(parse.block_end - parse.block_start)
	frequencies  := parse.frequencies
	frequencies.literal[DEFLATE_END_OF_BLOCK] += 1

	symbol_count:        Deflate_Symbol_Count
	precode_codes:       [DEFLATE_PRECODE_SYMBOLS]u32
	precode_lengths:     [DEFLATE_PRECODE_SYMBOLS]u8
	precode_frequencies: [DEFLATE_PRECODE_SYMBOLS]u32
	items:               [DEFLATE_LITERAL_SYMBOLS + DEFLATE_DISTANCE_SYMBOLS]u32

	deflate_huffman(writer.codes.lengths.literal[:], writer.codes.words.literal[:], frequencies.literal[:], DEFLATE_LITERAL_MAX_CODE_LENGTH)
	deflate_huffman(writer.codes.lengths.distance[:], writer.codes.words.distance[:], frequencies.distance[:], DEFLATE_DISTANCE_MAX_CODE_LENGTH)
	deflate_precode(&symbol_count, precode_frequencies[:], items[:], writer.codes.lengths.literal[:], writer.codes.lengths.distance[:])
	deflate_huffman(precode_lengths[:], precode_codes[:], precode_frequencies[:], DEFLATE_PRECODE_MAX_CODE_LENGTH)
	precode_count := deflate_precode_count(precode_lengths[:])

	dynamic_cost, stored_cost, _ := deflate_block_costs(&frequencies, &writer.codes.lengths, block_length, precode_count, precode_frequencies[:], precode_lengths[:], false)
	fixed_cost := deflate_fixed_cost(&frequencies, false)

	if stored_cost <= dynamic_cost && stored_cost <= fixed_cost {
		deflate_store(destination, writer, is_last, input, i32(parse.block_start), i32(parse.block_end))
		return
	}
	if fixed_cost <= dynamic_cost {
		deflate_emit_fixed(destination, writer, is_last, input, parse.sequences[:])
		return
	}

	deflate_put_bits(destination, writer, 1 if is_last else 0, 1)
	deflate_put_bits(destination, writer, 0x02, 2)
	deflate_put_bits(destination, writer, symbol_count.literals - 257, 5)
	deflate_put_bits(destination, writer, symbol_count.distances - 1, 5)
	deflate_put_bits(destination, writer, precode_count - 4, 4)
	for i in 0 ..< precode_count {
		deflate_put_bits(destination, writer, i32(precode_lengths[DEFLATE_PRECODE_ORDER[i]]), 3)
	}
	for i in 0 ..< symbol_count.items {
		symbol := items[i] & 0x1F
		deflate_put_bits(destination, writer, i32(precode_codes[symbol]), i32(precode_lengths[symbol]))
		if symbol < 16 {
			continue
		}
		if symbol == 16 {
			deflate_put_bits(destination, writer, i32(items[i] >> 5), 2)
		} else if symbol == 17 {
			deflate_put_bits(destination, writer, i32(items[i] >> 5), 3)
		} else {
			deflate_put_bits(destination, writer, i32(items[i] >> 5), 7)
		}
	}
	deflate_put_sequences(destination, writer, input, parse.sequences[:])
}
