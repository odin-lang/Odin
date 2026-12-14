enum ErrorValueKind : u32 {
	ErrorValue_Error,
	ErrorValue_Warning,
};

struct ErrorValue {
	ErrorValueKind kind;
	TokenPos       pos;
	TokenPos       end;
	Array<u8>      msg;
	bool           seen_newline;
};

struct ErrorCollector {
	// TokenPos prev; // no point collecting because of the mulithreaded nature
	std::atomic<i64>  count;
	std::atomic<i64>  warning_count;
	std::atomic<bool> in_block;

	RecursiveMutex    mutex;
	BlockingMutex     path_mutex;

	Array<ErrorValue> error_values;
	ErrorValue        curr_error_value;
	std::atomic<bool> curr_error_value_set;

	// see `release_held_errors`
	std::atomic<i64>  held_count;
	std::atomic<i64>  held_warning_count;
	Array<ErrorValue> held_error_values;
};

gb_global ErrorCollector global_error_collector;

// Optional annotations for the next errored source line, `show_error_on_line` snapshots and clears them.
//
//   primary label, inline:                    primary label, vertical:      secondary span (always vertical):
//     append(&x, true)                          append(x, {1,2,3})             append(&x, true)
//                ^~~^ expected '…', found '…'          ^                              ^^  ^~~^ expected '…', found '…'
//                                                      |                              |
//                                                      expected '^…', pass '&x'       '[dynamic][3]int', elements are '[3]int'
struct ErrorCaret {
	char     label[512];     // primary label text
	bool     label_vertical; // render primary label as | + text below, not inline
	bool     sec_present;    // a secondary span (to the left) is set
	TokenPos sec_pos;
	TokenPos sec_end;
	char     sec_label[512];
};

struct ErrorRecordInstantiation {
	ErrorRecordInstantiation *prev;
	struct Ast *              site;
	struct Type *             named_type;
	i64                       errors_before; // see `error_thread_count`
};

// The polymorphic instantiations the code being checked is within, see `error_out_instantiations`
struct ErrorInstantiations {
	struct ProcInfo *         proc;    // whose body is being checked
	ErrorRecordInstantiation *records; // being instantiated within it
};

// Per-thread, so nothing leaks between concurrently-checked files
struct ErrorContext {
	bool hold; // see `release_held_errors`

	i32 mute_depth;
	i64 mute_count;
	i64 error_count;

	ErrorInstantiations instantiations;
	ErrorCaret          caret;
};

gb_global gb_thread_local ErrorContext global_error_context;

gb_internal void error_out_instantiations(void); // defined in checker.cpp

gb_internal void begin_error_mute(void) {
	global_error_context.mute_depth += 1;
}
gb_internal void end_error_mute(void) {
	GB_ASSERT(global_error_context.mute_depth > 0);
	global_error_context.mute_depth -= 1;
}
gb_internal i64 error_mute_count(void) {
	return global_error_context.mute_count;
}
gb_internal i64 error_thread_count(void) {
	return global_error_context.error_count + global_error_context.mute_count;
}
gb_internal void error_count_again(void) {
	if (global_error_context.mute_depth > 0) {
		global_error_context.mute_count += 1;
	} else {
		global_error_context.error_count += 1;
	}
}
gb_internal bool is_error_muted(void) {
	return global_error_context.mute_depth > 0;
}

gb_internal void set_caret_label(char const *text) {
	ErrorCaret *caret = &global_error_context.caret;
	caret->label_vertical = false;
	if (text == nullptr) {
		caret->label[0] = 0;
	} else {
		gb_snprintf(caret->label, gb_size_of(caret->label), "%s", text);
	}
}
gb_internal void set_caret_label_vertical(char const *text) {
	set_caret_label(text);
	global_error_context.caret.label_vertical = true;
}
gb_internal void set_caret_secondary(TokenPos pos, TokenPos end, char const *text) {
	ErrorCaret *caret = &global_error_context.caret;
	caret->sec_present = text != nullptr;
	caret->sec_pos = pos;
	caret->sec_end = end;
	gb_snprintf(caret->sec_label, gb_size_of(caret->sec_label), "%s", text ? text : "");
}


gb_internal void push_error_value(TokenPos const &pos, ErrorValueKind kind = ErrorValue_Error) {
	GB_ASSERT_MSG(global_error_collector.curr_error_value_set.load() == false, "Possible race condition in error handling system, please report this with an issue");
	ErrorValue ev = {kind, pos};
	ev.msg.allocator = heap_allocator();

	global_error_collector.curr_error_value = ev;
	global_error_collector.curr_error_value_set.store(true);
}

gb_internal void pop_error_value(void) {
	mutex_lock(&global_error_collector.mutex);
	if (global_error_collector.curr_error_value_set.load()) {
		ErrorInstantiations const &insts = global_error_context.instantiations;
		if ((insts.proc != nullptr || insts.records != nullptr) && global_error_collector.curr_error_value.kind == ErrorValue_Error) {
			error_out_instantiations();
		}
		array_add(global_error_context.hold ? &global_error_collector.held_error_values : &global_error_collector.error_values, global_error_collector.curr_error_value);

		global_error_collector.curr_error_value = {};
		global_error_collector.curr_error_value_set.store(false);
	}
	mutex_unlock(&global_error_collector.mutex);
}


gb_internal void try_pop_error_value(void) {
	if (!global_error_collector.in_block.load()) {
		pop_error_value();
	}
}

gb_internal ErrorValue *get_error_value(void) {
	GB_ASSERT_MSG(global_error_collector.curr_error_value_set.load() == true, "Possible race condition in error handling system, please report this with an issue");
	return &global_error_collector.curr_error_value;
}



gb_internal bool any_errors(void) {
	return global_error_collector.count.load() != 0;
}
gb_internal bool any_warnings(void) {
	return global_error_collector.warning_count.load() != 0;
}


gb_internal void init_global_error_collector(void) {
	array_init(&global_error_collector.error_values, heap_allocator());
	array_init(&global_error_collector.held_error_values, heap_allocator());
	array_init(&global_file_path_strings, heap_allocator(), 1, 4096);
	array_init(&global_files,             heap_allocator(), 1, 4096);
}

gb_internal isize MAX_ERROR_COLLECTOR_COUNT(void);


// temporary
// defined in build_settings.cpp
gb_internal char *token_pos_to_string(TokenPos const &pos);

gb_internal bool set_file_path_string(i32 index, String const &path) {
	bool ok = false;
	GB_ASSERT(index >= 0);
	// mutex_lock(&global_error_collector.path_mutex);
	mutex_lock(&global_files_mutex);

	if (index >= global_file_path_strings.count) {
		array_resize(&global_file_path_strings, index+1);
	}
	String prev = global_file_path_strings[index];
	if (prev.len == 0) {
		global_file_path_strings[index] = path;
		ok = true;
	}

	mutex_unlock(&global_files_mutex);
	// mutex_unlock(&global_error_collector.path_mutex);
	return ok;
}

gb_internal bool thread_safe_set_ast_file_from_id(i32 index, AstFile *file) {
	bool ok = false;
	GB_ASSERT(index >= 0);
	// mutex_lock(&global_error_collector.path_mutex);
	mutex_lock(&global_files_mutex);

	if (index >= global_files.count) {
		array_resize(&global_files, index+1);
	}
	AstFile *prev = global_files[index];
	if (prev == nullptr) {
		global_files[index] = file;
		ok = true;
	}
	mutex_unlock(&global_files_mutex);
	// mutex_unlock(&global_error_collector.path_mutex);
	return ok;
}

gb_internal String get_file_path_string(i32 index) {
	GB_ASSERT(index >= 0);
	// mutex_lock(&global_error_collector.path_mutex);
	mutex_lock(&global_files_mutex);

	String path = {};
	if (index < global_file_path_strings.count) {
		path = global_file_path_strings[index];
	}

	mutex_unlock(&global_files_mutex);
	// mutex_unlock(&global_error_collector.path_mutex);
	return path;
}

gb_internal AstFile *thread_safe_get_ast_file_from_id(i32 index) {
	GB_ASSERT(index >= 0);
	// mutex_lock(&global_error_collector.path_mutex);
	mutex_lock(&global_files_mutex);

	AstFile *file = nullptr;
	if (index < global_files.count) {
		file = global_files[index];
	}

	mutex_unlock(&global_files_mutex);
	// mutex_unlock(&global_error_collector.path_mutex);
	return file;
}


// use AFTER PARSER
gb_internal AstFile *thread_unsafe_get_ast_file_from_id(i32 index) {
	GB_ASSERT(index >= 0);
	AstFile *file = nullptr;
	if (index < global_files.count) {
		file = global_files[index];
	}
	return file;
}



// NOTE: defined in build_settings.cpp
gb_internal bool global_warnings_as_errors(void);
gb_internal bool global_ignore_warnings(void);
gb_internal bool show_error_line(void);
gb_internal bool terse_errors(void);
gb_internal bool json_errors(void);
gb_internal bool has_ansi_terminal_colours(void);
gb_internal gbString get_file_line_as_string(TokenPos const &pos, i32 *offset);
TokenPos token_pos_end(Token const &token);

#if defined(__GNUC__) || defined(__clang__)
	#define ODIN_FMT_LIKE(fmt_idx, va_idx) __attribute__((format(printf, fmt_idx, va_idx)))
#else
	#define ODIN_FMT_LIKE(fmt_idx, va_idx)
#endif

gb_internal void warning(Token const &token, char const *fmt, ...) ODIN_FMT_LIKE(2, 3);
gb_internal void error(Token const &token, char const *fmt, ...) ODIN_FMT_LIKE(2, 3);
gb_internal void error(TokenPos pos, char const *fmt, ...) ODIN_FMT_LIKE(2, 3);
gb_internal void error_line(char const *fmt, ...) ODIN_FMT_LIKE(1, 2);
gb_internal void syntax_error(Token const &token, char const *fmt, ...) ODIN_FMT_LIKE(2, 3);
gb_internal void syntax_error(TokenPos pos, char const *fmt, ...) ODIN_FMT_LIKE(2, 3);
gb_internal void syntax_warning(Token const &token, char const *fmt, ...) ODIN_FMT_LIKE(2, 3);
gb_internal void compiler_error(char const *fmt, ...) ODIN_FMT_LIKE(1, 2);
gb_internal void print_all_errors(void);


#define ERROR_OUT_PROC(name) void name(char const *fmt, va_list va)
typedef ERROR_OUT_PROC(ErrorOutProc);

gb_internal ERROR_OUT_PROC(default_error_out_va) {
	if (global_error_context.mute_depth > 0) {
		// NOTE(bill): the error this would continue was muted, so there is no current error value
		return;
	}
	char buf[4096] = {};
	char *text = buf;
	isize cap = gb_size_of(buf);
	isize len = 0;
	for (;;) {
		va_list args;
		va_copy(args, va);
		len = gb_snprintf_va(text, cap, fmt, args);
		va_end(args);
		if (len >= 0) {
			break;
		}
		// it did not fit, and `gb_snprintf_va` does not say how much space it needs
		if (text != buf) {
			gb_free(heap_allocator(), text);
		}
		cap *= 2;
		text = gb_alloc_array(heap_allocator(), char, cap);
	}
	isize n = len-1;

	if (n > 0) {
		ErrorValue *ev = get_error_value();
		if (terse_errors()) {
			for (isize i = 0; i < n && !ev->seen_newline; i++) {
				u8 c = cast(u8)text[i];
				if (c == '\n') {
					ev->seen_newline = true;
				}
				array_add(&ev->msg, c);
			}
		} else {
			array_add_elems(&ev->msg, (u8 *)text, n);
		}
	}

	if (text != buf) {
		gb_free(heap_allocator(), text);
	}
}

gb_global ErrorOutProc *error_out_va = default_error_out_va;

gb_internal void begin_error_block(void) {
	mutex_lock(&global_error_collector.mutex);
	global_error_collector.in_block.store(true);
}

gb_internal void end_error_block(void) {
	pop_error_value();
	global_error_collector.in_block.store(false);
	mutex_unlock(&global_error_collector.mutex);
}

#define ERROR_BLOCK() begin_error_block(); defer (end_error_block())



gb_internal void error_out(char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	error_out_va(fmt, va);
	va_end(va);
}

enum TerminalStyle {
	TerminalStyle_Normal,
	TerminalStyle_Bold,
	TerminalStyle_Underline,
};

enum TerminalColour {
	TerminalColour_White,
	TerminalColour_Red,
	TerminalColour_Yellow,
	TerminalColour_Green,
	TerminalColour_Cyan,
	TerminalColour_Blue,
	TerminalColour_Purple,
	TerminalColour_Black,
	TerminalColour_Grey,
};

gb_internal void terminal_set_colours(TerminalStyle style, TerminalColour foreground) {
	if (has_ansi_terminal_colours()) {
		char const *ss = "0";
		switch (style) {
		case TerminalStyle_Normal:    ss = "0"; break;
		case TerminalStyle_Bold:      ss = "1"; break;
		case TerminalStyle_Underline: ss = "4"; break;
		}
		switch (foreground) {
		case TerminalColour_White:  error_out("\x1b[%s;37m", ss); break;
		case TerminalColour_Red:    error_out("\x1b[%s;31m", ss); break;
		case TerminalColour_Yellow: error_out("\x1b[%s;33m", ss); break;
		case TerminalColour_Green:  error_out("\x1b[%s;32m", ss); break;
		case TerminalColour_Cyan:   error_out("\x1b[%s;36m", ss); break;
		case TerminalColour_Blue:   error_out("\x1b[%s;34m", ss); break;
		case TerminalColour_Purple: error_out("\x1b[%s;35m", ss); break;
		case TerminalColour_Black:  error_out("\x1b[%s;30m", ss); break;
		case TerminalColour_Grey:   error_out("\x1b[%s;90m", ss); break;
		}
	}
}
gb_internal void terminal_reset_colours(void) {
	if (has_ansi_terminal_colours()) {
		error_out("\x1b[0m");
	}
}


gb_internal isize show_error_on_line(TokenPos const &pos, TokenPos end) {
	get_error_value()->end = end;

	// Consume the caret annotations now, so they are cleared even on an early return and can never leak
	// onto a later error's line.
	ErrorCaret caret = global_error_context.caret;
	global_error_context.caret = {};

	if (!show_error_line()) {
		return -1;
	}

	i32 error_start_index_bytes = 0;
	gbString the_line = get_file_line_as_string(pos, &error_start_index_bytes);
	defer (gb_string_free(the_line));

	if (the_line == nullptr || gb_string_length(the_line) == 0) {
		terminal_set_colours(TerminalStyle_Normal, TerminalColour_Grey);
		error_out("\t( empty line )\n");
		terminal_reset_colours();

		if (the_line == nullptr) {
			return -1;
		} else {
			return cast(isize)error_start_index_bytes;
		}
	}

	// These two will be used like an Odin slice later.
	char const *line_text = the_line;
	i32 line_length_bytes = cast(i32)gb_string_length(the_line);
	i32 const full_line_length_bytes = line_length_bytes;

	i32 line_length_runes = 0;
	i32 line_length_graphemes = 0;
	i32 line_width = 0;

	i32 error_start_index_graphemes = -1;
	i32 error_start_width = 0;
	i32 error_start_index_runes = 0;

	ucg_grapheme_iterator it = ucg_grapheme_iterator_make((const uint8_t*)line_text, line_length_bytes);
	ucg_grapheme g = {};
	while (ucg_next_grapheme(&it, &g) > 0) {
		if (error_start_index_graphemes < 0 && g.byte_index == error_start_index_bytes) {
			error_start_index_graphemes = line_length_graphemes;
			error_start_width = line_width;
			error_start_index_runes = g.rune_index;
		}
		line_width += g.width;
		line_length_graphemes += 1;
	}
	line_length_runes = it.state.rune_count;

	// The units below are counted in visual, monospace cells.
	enum {
		MAX_LINE_LENGTH  = 80,
		MAX_TAB_WIDTH    = 8,
		ELLIPSIS_PADDING = 8, // `...  ...`
		MIN_LEFT_VIEW    = 8,

		// A rough estimate of how many characters we'll insert, at most:
		MAX_INSERTED_WIDTH     = MAX_TAB_WIDTH + ELLIPSIS_PADDING,

		MAX_LINE_LENGTH_PADDED = MAX_LINE_LENGTH - MAX_INSERTED_WIDTH,
	};

	if (error_start_index_graphemes < 0) {
		error_start_index_graphemes = 0;
		error_start_width = 0;
		error_start_index_runes = 0;
	}

	if (error_start_index_graphemes == 0 && error_start_index_bytes != 0 && line_length_graphemes != 0) {
		// The error index in graphemes was not found, but we did find a valid Unicode string.
		//
		// This is an edge case where the error is sitting on a newline or the
		// end of the line, as that is the only location we could not have checked.
		error_start_index_graphemes = line_length_graphemes;
		error_start_width = line_width;
		error_start_index_runes = line_length_runes;
	}

	error_out("\t");

	bool show_right_ellipsis = false;

	i32 squiggle_padding = 0;
	i32 window_open_bytes = 0;
	i32 window_close_bytes = 0;
	i32 window_open_width = 0;
	if (line_width > MAX_LINE_LENGTH_PADDED) {
		// Now that we know the line is over the length limit, we have to
		// compose a visual window in which to display the error.
		i32 window_open_graphemes = 0;
		bool window_closed = false;

		i32 index = 0;
		i32 width_before = 0;
		it = ucg_grapheme_iterator_make((const uint8_t*)the_line, full_line_length_bytes);
		while (ucg_next_grapheme(&it, &g) > 0) {
			if (index >= 1 && index < error_start_index_graphemes && error_start_width - width_before >= MIN_LEFT_VIEW) {
				window_open_graphemes = index;
				window_open_width = width_before;
				window_open_bytes = g.byte_index;
			}
			if (!window_closed && index >= error_start_index_graphemes && width_before + g.width - error_start_width >= MAX_LINE_LENGTH_PADDED - MIN_LEFT_VIEW) {
				window_closed = true;
				window_close_bytes = g.byte_index;
			}
			width_before += g.width;
			index += 1;
		}
		if (window_close_bytes == 0) {
			// The window ends at the end of the line.
			window_close_bytes = line_length_bytes;
		}

		if (!window_closed) {
			// Hit the end of the string early on the right side; expand backwards.
			i32 expand_limit = window_open_graphemes;
			index = 0;
			width_before = 0;
			it = ucg_grapheme_iterator_make((const uint8_t*)the_line, full_line_length_bytes);
			while (index < expand_limit && ucg_next_grapheme(&it, &g) > 0) {
				if (index >= 1 && line_width - width_before >= MAX_LINE_LENGTH_PADDED) {
					window_open_graphemes = index;
					window_open_width = width_before;
					window_open_bytes = g.byte_index;
				}
				width_before += g.width;
				index += 1;
			}
		}

		GB_ASSERT_MSG(window_close_bytes >= window_open_bytes, "Error line truncation window has wrong byte indices. (open, close: %i, %i)", window_open_bytes, window_close_bytes);

		if (window_close_bytes != line_length_bytes) {
			show_right_ellipsis = true;
		}

		// Close the window, going left.
		line_length_bytes = window_close_bytes;

		// Adjust the slice of text. In Odin, this would be:
		// `line_text = line_text[window_left_bytes:]`
		line_text += window_open_bytes;
		line_length_bytes -= window_open_bytes;
		GB_ASSERT_MSG(line_length_bytes >= 0, "Bounds-checking error: line_length_bytes");

		if (window_open_bytes > 0) {
			error_out("... ");
			squiggle_padding += 4;
		}
	} else {
		// No truncation needed.
		window_open_bytes = 0;
		window_close_bytes = line_length_bytes;
	}

	// the width of the graphemes between the window's start and the error
	squiggle_padding += error_start_width - window_open_width;

	// Start printing code.

	terminal_set_colours(TerminalStyle_Normal, TerminalColour_White);
	error_out("%.*s", line_length_bytes, line_text);

	i32 squiggle_length = 0;
	bool trailing_squiggle = false;

	if (end.file_id == pos.file_id) {
		// The error has an endpoint.

		if (end.line > pos.line) {
			// Error goes to next line.
			// Always show the ellipsis in this case
			show_right_ellipsis = true;

			squiggle_length = line_width - error_start_width;
			trailing_squiggle = error_start_index_graphemes < line_length_graphemes;

		} else if (end.line == pos.line && end.column > pos.column) {
			// Error terminates before line end.
			i32 error_end_index_runes = error_start_index_runes + end.column - pos.column;

			i32 index = 0;
			it = ucg_grapheme_iterator_make((const uint8_t*)the_line, full_line_length_bytes);
			while (ucg_next_grapheme(&it, &g) > 0) {
				index += 1;
				if (index <= error_start_index_graphemes) {
					continue;
				}
				if (g.rune_index >= error_end_index_runes) {
					break;
				} else if (g.byte_index >= window_close_bytes) {
					trailing_squiggle = true;
					break;
				}
				squiggle_length += g.width;
			}
		}
	}
	if (squiggle_length == 0) {
		// The error is at one spot; no range known, or it is empty.
		squiggle_length = 1;
	}

	if (show_right_ellipsis) {
		error_out(" ...");
	}

	// Secondary span (drawn to the left of the primary on the same line): compute its padding/width the
	// same way as the primary's, and only draw it if it sits fully to the left within the window.
	i32 sec_pad = 0;
	i32 sec_len = 0;
	bool draw_sec = caret.sec_present && caret.sec_pos.line == pos.line && caret.sec_end.line == pos.line;
	if (draw_sec) {
		i32 sec_start_rune = error_start_index_runes + (caret.sec_pos.column - pos.column);
		i32 sec_end_rune   = error_start_index_runes + (caret.sec_end.column - pos.column);
		if (window_open_bytes > 0) {
			sec_pad += 4;
		}
		it = ucg_grapheme_iterator_make((const uint8_t*)the_line, full_line_length_bytes);
		while (ucg_next_grapheme(&it, &g) > 0) {
			if (g.byte_index < window_open_bytes) {
				continue;
			}
			if (g.rune_index >= sec_start_rune) {
				break;
			}
			sec_pad += g.width;
		}
		it = ucg_grapheme_iterator_make((const uint8_t*)the_line, full_line_length_bytes);
		while (ucg_next_grapheme(&it, &g) > 0) {
			if (g.rune_index < sec_start_rune) {
				continue;
			}
			if (g.rune_index >= sec_end_rune) {
				break;
			}
			sec_len += g.width;
		}
		if (sec_len < 1) {
			sec_len = 1;
		}
		if (sec_start_rune >= error_start_index_runes || sec_pad + sec_len > squiggle_padding) {
			draw_sec = false; // overlaps or is not to the left; skip rather than misalign
		}
	}

	error_out("\n\t");

	i32 printed = 0;
	terminal_set_colours(TerminalStyle_Bold, TerminalColour_Green);
	if (draw_sec) {
		for (i32 i = sec_pad - printed; i > 0; i -= 1) {
			error_out(" ");
		}
		printed = sec_pad;
		error_out("^");
		for (i32 k = sec_len - 2; k > 0; k -= 1) {
			error_out("~");
		}
		if (sec_len >= 2) {
			error_out("^");
		}
		printed += sec_len;
	}

	for (i32 i = squiggle_padding - printed; i > 0; i -= 1) {
		error_out(" ");
	}

	if (squiggle_length > 0) {
		error_out("^");
		squiggle_length -= 1;
	}
	for (/**/; squiggle_length > 1; squiggle_length -= 1) {
		error_out("~");
	}
	if (squiggle_length > 0) {
		if (trailing_squiggle) {
			error_out("~ ...");
		} else {
			error_out("^");
		}
	}

	if (caret.label[0] != 0 && !caret.label_vertical) {
		terminal_set_colours(TerminalStyle_Normal, TerminalColour_Grey);
		error_out(" %s", caret.label);
	}

	// NOTE(Feoramund): Specifically print a newline, then reset colours,
	// instead of the other way around. Otherwise the printing mechanism
	// will collapse the newline for reasons currently beyond my ken.
	error_out("\n");
	terminal_reset_colours();

	// A vertical label hangs under its span: `|` then the text, aligned to the span's column. The
	// secondary span takes priority (its label explains the primary); otherwise a vertical primary label.
	i32 vpad = -1;
	char const *vtext = nullptr;
	if (draw_sec && caret.sec_label[0] != 0) {
		vpad = sec_pad;
		vtext = caret.sec_label;
	} else if (caret.label_vertical && caret.label[0] != 0) {
		vpad = squiggle_padding;
		vtext = caret.label;
	}
	if (vpad >= 0 && vtext != nullptr && vtext[0] != 0) {
		error_out("\t");
		for (i32 i = vpad; i > 0; i -= 1) {
			error_out(" ");
		}
		terminal_set_colours(TerminalStyle_Bold, TerminalColour_Green);
		error_out("|\n");
		terminal_reset_colours();

		error_out("\t");
		for (i32 i = vpad; i > 0; i -= 1) {
			error_out(" ");
		}
		terminal_set_colours(TerminalStyle_Normal, TerminalColour_Grey);
		error_out("%s\n", vtext);
		terminal_reset_colours();
	}

	return squiggle_padding;
}

gb_internal void error_out_empty(void) {
	error_out("");
}
gb_internal void error_out_pos(TokenPos pos) {
	terminal_set_colours(TerminalStyle_Bold, TerminalColour_White);
	error_out("%s ", token_pos_to_string(pos));
	terminal_reset_colours();
}

gb_internal void error_out_coloured(char const *str, TerminalStyle style, TerminalColour foreground) {
	terminal_set_colours(style, foreground);
	error_out(str);
	terminal_reset_colours();
}



gb_internal void error_va(TokenPos const &pos, TokenPos end, char const *fmt, va_list va) {
	if (global_error_context.mute_depth > 0) {
		global_error_context.mute_count += 1;
		return;
	}
	global_error_context.error_count += 1;
	(global_error_context.hold ? global_error_collector.held_count : global_error_collector.count).fetch_add(1);
	mutex_lock(&global_error_collector.mutex);
	if (global_error_collector.count > MAX_ERROR_COLLECTOR_COUNT()) {
		print_all_errors();
		gb_exit(1);
	}

	push_error_value(pos, ErrorValue_Error);
	if (pos.line == 0) {
		error_out_empty();
		error_out_coloured("Error: ", TerminalStyle_Normal, TerminalColour_Red);
		error_out_va(fmt, va);
		error_out("\n");
	} else {
		// global_error_collector.prev = pos;
		if (json_errors()) {
			error_out_empty();
		} else {
			error_out_pos(pos);
			error_out_coloured("Error: ", TerminalStyle_Normal, TerminalColour_Red);
		}
		error_out_va(fmt, va);
		error_out("\n");
		show_error_on_line(pos, end);
	}
	try_pop_error_value();
	mutex_unlock(&global_error_collector.mutex);
}

gb_internal void warning_va(TokenPos const &pos, TokenPos end, char const *fmt, va_list va) {
	if (global_error_context.mute_depth > 0) {
		return;
	}
	if (global_warnings_as_errors()) {
		error_va(pos, end, fmt, va);
		return;
	}
	if (global_ignore_warnings()) {
		return;
	}

	if (global_error_context.hold) {
		global_error_collector.held_warning_count.fetch_add(1);
	} else {
		global_error_collector.warning_count.fetch_add(1);
	}

	mutex_lock(&global_error_collector.mutex);

	push_error_value(pos, ErrorValue_Warning);

	if (pos.line == 0) {
		error_out_empty();
		error_out_coloured("Warning: ", TerminalStyle_Normal, TerminalColour_Yellow);
		error_out_va(fmt, va);
		error_out("\n");
	} else {
		// global_error_collector.prev = pos;
		if (json_errors()) {
			error_out_empty();
		} else {
			error_out_pos(pos);
			error_out_coloured("Warning: ", TerminalStyle_Normal, TerminalColour_Yellow);
		}
		error_out_va(fmt, va);
		error_out("\n");
		show_error_on_line(pos, end);
	}
	try_pop_error_value();
	mutex_unlock(&global_error_collector.mutex);
}


gb_internal void error_line_va(char const *fmt, va_list va) {
	if (global_error_context.mute_depth > 0) {
		return;
	}
	error_out_va(fmt, va);
}

gb_internal void error_no_newline_va(TokenPos const &pos, char const *fmt, va_list va) {
	if (global_error_context.mute_depth > 0) {
		global_error_context.mute_count += 1;
		return;
	}
	global_error_context.error_count += 1;
	(global_error_context.hold ? global_error_collector.held_count : global_error_collector.count).fetch_add(1);
	mutex_lock(&global_error_collector.mutex);
	if (global_error_collector.count.load() > MAX_ERROR_COLLECTOR_COUNT()) {
		print_all_errors();
		gb_exit(1);
	}

	push_error_value(pos, ErrorValue_Error);

	if (pos.line == 0) {
		error_out_empty();
		error_out_coloured("Error: ", TerminalStyle_Normal, TerminalColour_Red);
		error_out_va(fmt, va);
	} else {
		// global_error_collector.prev = pos;
		if (json_errors()) {
			error_out_empty();
		} else {
			error_out_pos(pos);
		}
		if (has_ansi_terminal_colours()) {
			error_out_coloured("Error: ", TerminalStyle_Normal, TerminalColour_Red);
		}
		error_out_va(fmt, va);
	}

	try_pop_error_value();
	mutex_unlock(&global_error_collector.mutex);
}


gb_internal void syntax_error_va(TokenPos const &pos, TokenPos end, char const *fmt, va_list va) {
	if (global_error_context.mute_depth > 0) {
		global_error_context.mute_count += 1;
		return;
	}
	global_error_context.error_count += 1;
	global_error_collector.count.fetch_add(1);
	mutex_lock(&global_error_collector.mutex);
	if (global_error_collector.count > MAX_ERROR_COLLECTOR_COUNT()) {
		print_all_errors();
		gb_exit(1);
	}

	push_error_value(pos, ErrorValue_Error);

	if (pos.line == 0) {
		error_out_empty();
		error_out_coloured("Syntax Error: ", TerminalStyle_Normal, TerminalColour_Red);
		error_out_va(fmt, va);
		error_out("\n");
	} else {
		// global_error_collector.prev = pos;
		if (json_errors()) {
			error_out_empty();
		} else {
			error_out_pos(pos);
		}
		error_out_coloured("Syntax Error: ", TerminalStyle_Normal, TerminalColour_Red);
		error_out_va(fmt, va);
		error_out("\n");
		show_error_on_line(pos, end);
	}

	try_pop_error_value();
	mutex_unlock(&global_error_collector.mutex);
}

gb_internal void syntax_error_with_verbose_va(TokenPos const &pos, TokenPos end, char const *fmt, va_list va) {
	if (global_error_context.mute_depth > 0) {
		global_error_context.mute_count += 1;
		return;
	}
	global_error_context.error_count += 1;
	global_error_collector.count.fetch_add(1);
	mutex_lock(&global_error_collector.mutex);
	if (global_error_collector.count > MAX_ERROR_COLLECTOR_COUNT()) {
		print_all_errors();
		gb_exit(1);
	}

	push_error_value(pos, ErrorValue_Error);

	if (pos.line == 0) {
		error_out_empty();
		error_out_coloured("Syntax Error: ", TerminalStyle_Normal, TerminalColour_Red);
		error_out_va(fmt, va);
		error_out("\n");
	} else {
		// global_error_collector.prev = pos;
		if (json_errors()) {
			error_out_empty();
		} else {
			error_out_pos(pos);
		}
		if (has_ansi_terminal_colours()) {
			error_out_coloured("Syntax Error: ", TerminalStyle_Normal, TerminalColour_Red);
		}
		error_out_va(fmt, va);
		error_out("\n");
		show_error_on_line(pos, end);
	}

	try_pop_error_value();
	mutex_unlock(&global_error_collector.mutex);
}


gb_internal void syntax_warning_va(TokenPos const &pos, TokenPos end, char const *fmt, va_list va) {
	if (global_warnings_as_errors()) {
		syntax_error_va(pos, end, fmt, va);
		return;
	}
	if (global_ignore_warnings()) {
		return;
	}
	mutex_lock(&global_error_collector.mutex);
	global_error_collector.warning_count++;


	push_error_value(pos, ErrorValue_Warning);

	if (pos.line == 0) {
		error_out_empty();
		error_out_coloured("Syntax Warning: ", TerminalStyle_Normal, TerminalColour_Yellow);
		error_out_va(fmt, va);
		error_out("\n");
	} else {
		// global_error_collector.prev = pos;
		if (json_errors()) {
			error_out_empty();
		} else {
			error_out_pos(pos);
		}
		error_out_coloured("Syntax Warning: ", TerminalStyle_Normal, TerminalColour_Yellow);
		error_out_va(fmt, va);
		error_out("\n");
		// show_error_on_line(pos, end);
	}

	try_pop_error_value();
	mutex_unlock(&global_error_collector.mutex);
}



gb_internal void warning(Token const &token, char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	warning_va(token.pos, token_pos_end(token), fmt, va);
	va_end(va);
}

gb_internal void error(Token const &token, char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	error_va(token.pos, token_pos_end(token), fmt, va);
	va_end(va);
}

gb_internal void error(TokenPos pos, char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	Token token = {};
	token.pos = pos;
	error_va(pos, {}, fmt, va);
	va_end(va);
}

gb_internal void error_line(char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	error_line_va(fmt, va);
	va_end(va);
}


gb_internal void syntax_error(Token const &token, char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	syntax_error_va(token.pos, token_pos_end(token), fmt, va);
	va_end(va);
}

gb_internal void syntax_error(TokenPos pos, char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	syntax_error_va(pos, {}, fmt, va);
	va_end(va);
}

gb_internal void syntax_warning(Token const &token, char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	syntax_warning_va(token.pos, {}, fmt, va);
	va_end(va);
}

gb_internal void syntax_error_with_verbose(TokenPos pos, TokenPos end, char const *fmt, ...) {
	va_list va;
	va_start(va, fmt);
	syntax_error_with_verbose_va(pos, end, fmt, va);
	va_end(va);
}



gb_internal void compiler_error(char const *fmt, ...) {
	if (any_errors() || any_warnings()) {
		print_all_errors();
	}

	va_list va;

	va_start(va, fmt);
	gb_printf_err("Internal Compiler Error: %s\n",
	              gb_bprintf_va(fmt, va));
	va_end(va);
	GB_DEBUG_TRAP();
	gb_exit(1);
}


// Reports the held errors and warnings as if they had not been held, once parsing reports no errors, as otherwise they are
// never reported
gb_internal void release_held_errors(void) {
	isize kept_error_count = 0;
	for (ErrorValue const &ev : global_error_collector.held_error_values) {
		// NOTE: as many as are printed when exiting at the error after the maximum
		if (ev.kind == ErrorValue_Error && kept_error_count++ >= MAX_ERROR_COLLECTOR_COUNT()) {
			continue;
		}
		array_add(&global_error_collector.error_values, ev);
	}
	array_clear(&global_error_collector.held_error_values);

	global_error_collector.count.fetch_add(global_error_collector.held_count.exchange(0));
	global_error_collector.warning_count.fetch_add(global_error_collector.held_warning_count.exchange(0));
	if (global_error_collector.count > MAX_ERROR_COLLECTOR_COUNT()) {
		print_all_errors();
		gb_exit(1);
	}
}

gb_internal void exit_with_errors(void) {
	// Parser and checker workers can still be appending to error_values. print_all_errors
	// sorts that array in place. Hold the collector's recursive mutex while printing
	// so another thread cannot reallocate it underneath the sort.
	mutex_lock(&global_error_collector.mutex);
	if (any_errors() || any_warnings()) {
		print_all_errors();
	}
	mutex_unlock(&global_error_collector.mutex);
	gb_exit(1);
}


gb_global String error_article_table[][2] = {
	{str_lit("a "),  str_lit("bit_set literal")},
	{str_lit("a "),  str_lit("constant declaration")},
	{str_lit("a "),  str_lit("dynamic array literal")},
	{str_lit("a "),  str_lit("map index")},
	{str_lit("a "),  str_lit("map literal")},
	{str_lit("a "),  str_lit("matrix literal")},
	{str_lit("a "),  str_lit("polymorphic type argument")},
	{str_lit("a "),  str_lit("procedure argument")},
	{str_lit("a "),  str_lit("simd vector literal")},
	{str_lit("a "),  str_lit("slice literal")},
	{str_lit("a "),  str_lit("structure literal")},
	{str_lit("a "),  str_lit("variable declaration")},
	{str_lit("an "), str_lit("'any' literal")},
	{str_lit("an "), str_lit("array literal")},
	{str_lit("an "), str_lit("enumerated array literal")},

};

// Returns definite or indefinite article matching `context_name`, or "" if not found.
gb_internal String error_article(String context_name) {
	for (int i = 0; i < gb_count_of(error_article_table); i += 1) {
		if (context_name == error_article_table[i][1]) {
			return error_article_table[i][0];
		}
	}
	return str_lit("");
}

gb_internal bool errors_already_printed = false;

gb_internal gbString json_escape_char(gbString res, u8 c) {
	switch (c) {
	case '\n': res = gb_string_append_length(res, "\\n",  2); break;
	case '"':  res = gb_string_append_length(res, "\\\"", 2); break;
	case '\\': res = gb_string_append_length(res, "\\\\", 2); break;
	case '\b': res = gb_string_append_length(res, "\\b",  2); break;
	case '\f': res = gb_string_append_length(res, "\\f",  2); break;
	case '\r': res = gb_string_append_length(res, "\\r",  2); break;
	case '\t': res = gb_string_append_length(res, "\\t",  2); break;
	default:
		if (c <= '\x1f') {
			res = gb_string_append_fmt(res, "\\u%04x", c);
		} else {
			res = gb_string_append_length(res, &c, 1);
		}
		break;
	}
	return res;
}

gb_internal void print_all_errors(void) {
	if (errors_already_printed) {
		if (global_error_collector.warning_count.load() == global_error_collector.error_values.count) {
			for (ErrorValue &ev : global_error_collector.error_values) {
				array_free(&ev.msg);
			}
			array_clear(&global_error_collector.error_values);
			errors_already_printed = false;
		}
		return;
	}

	GB_ASSERT(any_errors() || any_warnings());

	// stable, so that of the errors at the same position, the first reported is kept, see the merging below
	natural_merge_sort(global_error_collector.error_values.data, global_error_collector.error_values.count, [](ErrorValue const &x, ErrorValue const &y) -> int {
		return token_pos_cmp(x.pos, y.pos);
	});


	{ // NOTE(bill): merge neighbouring errors
		isize default_lines_to_skip = 1;
		if (show_error_line()) {
			// NOTE(bill): this will always be 2 extra lines
			default_lines_to_skip += 2;
		}

		ErrorValue *prev_ev = nullptr;
		for (isize i = 0; i < global_error_collector.error_values.count; /**/) {
			ErrorValue &ev = global_error_collector.error_values[i];

			if (prev_ev && prev_ev->pos == ev.pos) {
				String_Iterator it = {{ev.msg.data, ev.msg.count}, 0};

				for (isize lines_to_skip = default_lines_to_skip; lines_to_skip > 0; lines_to_skip -= 1) {
					String line = string_split_iterator(&it, '\n');
					if (line.len == 0) {
						break;
					}
				}

				// Merge additional text (suggestions for example) into the previous error.
				String current = {prev_ev->msg.data, prev_ev->msg.count};
				String addition = {it.str.text+it.pos, it.str.len-it.pos};
				if (addition.len > 0 && !string_contains_string(current, addition)) {
					array_add_elems(&prev_ev->msg, addition.text, addition.len);
				}

				array_free(&ev.msg);
				array_ordered_remove(&global_error_collector.error_values, i);
			} else {
				prev_ev = &ev;
				i += 1;
			}
		}
	}

	gbString res = gb_string_make(heap_allocator(), "");
	defer (gb_string_free(res));

	if (json_errors()) {
		res = gb_string_append_fmt(res, "{\n");
		res = gb_string_append_fmt(res, "\t\"error_count\": %td,\n", global_error_collector.error_values.count);
		res = gb_string_append_fmt(res, "\t\"errors\": [\n");

		for_array(i, global_error_collector.error_values) {
			ErrorValue ev = global_error_collector.error_values[i];

			res = gb_string_append_fmt(res, "\t\t{\n");

			res = gb_string_append_fmt(res, "\t\t\t\"type\": \"");
			if (ev.kind == ErrorValue_Warning) {
				res = gb_string_append_fmt(res, "warning");
			} else {
				res = gb_string_append_fmt(res, "error");
			}
			res = gb_string_append_fmt(res, "\",\n");

			if (ev.pos.file_id) {
				res = gb_string_append_fmt(res, "\t\t\t\"pos\": {\n");
				res = gb_string_append_fmt(res, "\t\t\t\t\"file\": \"");
				String file = get_file_path_string(ev.pos.file_id);
				for (isize k = 0; k < file.len; k++) {
					res = json_escape_char(res, file.text[k]);
				}
				res = gb_string_append_fmt(res, "\",\n");
				res = gb_string_append_fmt(res, "\t\t\t\t\"offset\": %d,\n", ev.pos.offset);
				res = gb_string_append_fmt(res, "\t\t\t\t\"line\": %d,\n", ev.pos.line);
				res = gb_string_append_fmt(res, "\t\t\t\t\"column\": %d,\n", ev.pos.column);
				i32 end_column = gb_max(ev.end.column, ev.pos.column);
				res = gb_string_append_fmt(res, "\t\t\t\t\"end_column\": %d\n", end_column);
				res = gb_string_append_fmt(res, "\t\t\t},\n");
			} else {
				res = gb_string_append_fmt(res, "\t\t\t\"pos\": null,\n");
			}

			res = gb_string_append_fmt(res, "\t\t\t\"msgs\": [\n");

			auto lines = split_lines_from_array(ev.msg, heap_allocator());
			defer (array_free(&lines));

			if (lines.count > 0) {
				res = gb_string_append_fmt(res, "\t\t\t\t\"");

				for (isize j = 0; j < lines.count; j++) {
					String line = lines[j];
					for (isize k = 0; k < line.len; k++) {
						u8 c = line.text[k];
						res = json_escape_char(res, c);
					}
					if (j+1 < lines.count) {
						res = gb_string_append_fmt(res, "\",\n");
						res = gb_string_append_fmt(res, "\t\t\t\t\"");
					}
				}
				res = gb_string_append_fmt(res, "\"\n");
			}
			res = gb_string_append_fmt(res, "\t\t\t]\n");
			res = gb_string_append_fmt(res, "\t\t}");
			if (i+1 != global_error_collector.error_values.count) {
				res = gb_string_append_fmt(res, ",");
			}
			res = gb_string_append_fmt(res, "\n");
		}

		res = gb_string_append_fmt(res, "\t]\n");
		res = gb_string_append_fmt(res, "}\n");
	} else {
		for_array(i, global_error_collector.error_values) {
			ErrorValue ev = global_error_collector.error_values[i];

			String_Iterator it = {{ev.msg.data, ev.msg.count}, 0};

			for (isize line_idx = 0; /**/; line_idx++) {
				String line = string_split_iterator(&it, '\n');
				if (line.len == 0) {
					break;
				}
				line = string_trim_trailing_whitespace(line);
				res = gb_string_append_length(res, line.text, line.len);
				res = gb_string_append_length(res, " \n", 2);
				if (line_idx == 0 && terse_errors()) {
					break;
				}
			}
		}
	}
	gbFile *f = gb_file_get_standard(gbFileStandard_Error);
	gb_file_write(f, res, gb_string_length(res));

	errors_already_printed = true;
}
