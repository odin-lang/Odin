#+private
package testing

/*
	(c) Copyright 2024 Feoramund <rune@swevencraft.org>.
	Made available under Odin's license.

	List of contributors:
		Ginger Bill: Initial implementation.
		Feoramund:   Total rewrite.
*/

import            "base:intrinsics"
import            "base:runtime"
import            "core:bytes"
import            "core:container/queue"
@(require) import "core:encoding/base64"
@(require) import "core:encoding/json"
import            "core:fmt"
import            "core:io"
@(require) import "core:log"
import            "core:math/rand"
import            "core:mem"
import            "core:os"
import            "core:slice"
@(require) import "core:strings"
import            "core:sync/chan"
import            "core:terminal"
import            "core:terminal/ansi"
import            "core:thread"
import            "core:time"
import            "core:path/slashpath"

// Specify how many threads to use when running tests.
TEST_THREADS          : int    : #config(ODIN_TEST_THREADS,              0)
// Track the memory used by each test.
TRACKING_MEMORY       : bool   : #config(ODIN_TEST_TRACK_MEMORY,         true)
// Always report how much memory is used, even when there are no leaks or bad frees.
ALWAYS_REPORT_MEMORY  : bool   : #config(ODIN_TEST_ALWAYS_REPORT_MEMORY, false)
// Treat memory leaks and bad frees as errors.
FAIL_ON_BAD_MEMORY    : bool   : #config(ODIN_TEST_FAIL_ON_BAD_MEMORY,   false)
// Specify how much memory each thread allocator starts with.
PER_THREAD_MEMORY     : int    : #config(ODIN_TEST_THREAD_MEMORY, mem.ROLLBACK_STACK_DEFAULT_BLOCK_SIZE)
// Select a specific set of tests to run by name.
// Each test is separated by a comma and may optionally include the package name.
// This may be useful when running tests on multiple packages with `-all-packages`.
// The format is: `package.test_name,test_name_only,...`
TEST_NAMES            : string : #config(ODIN_TEST_NAMES,                "")
// Show the fancy animated progress report.
// This requires terminal color support, as well as STDOUT to not be redirected to a file.
FANCY_OUTPUT          : bool   : #config(ODIN_TEST_FANCY,                true)
// Copy failed tests to the clipboard when done.
USE_CLIPBOARD         : bool   : #config(ODIN_TEST_CLIPBOARD,            false)
// How many test results to show at a time per package.
PROGRESS_WIDTH        : int    : #config(ODIN_TEST_PROGRESS_WIDTH,       24)
// This is the random seed that will be sent to each test.
// If it is unspecified, it will be set to the system cycle counter at startup.
SHARED_RANDOM_SEED    : u64    : #config(ODIN_TEST_RANDOM_SEED,          0)
// Set the lowest log level for this test run.
LOG_LEVEL_DEFAULT     : string : "debug" when ODIN_DEBUG else "info"
LOG_LEVEL             : string : #config(ODIN_TEST_LOG_LEVEL,            LOG_LEVEL_DEFAULT)
// Report a message at the info level when a test has changed its state.
LOG_STATE_CHANGES     : bool   : #config(ODIN_TEST_LOG_STATE_CHANGES,    false)
// Show only the most necessary logging information.
USING_SHORT_LOGS      : bool   : #config(ODIN_TEST_SHORT_LOGS,           false)
// Output a report of the tests to the given path.
JSON_REPORT           : string : #config(ODIN_TEST_JSON_REPORT,          "")
// Print the full file path for failed test cases on a new line
// in a way that's friendly to regex capture for an editor's "go to error".
GO_TO_ERROR           : bool   : #config(ODIN_TEST_GO_TO_ERROR,          false)

get_log_level :: #force_inline proc() -> runtime.Logger_Level {
	when LOG_LEVEL == "debug"   { return .Debug   } else
	when LOG_LEVEL == "info"    { return .Info    } else
	when LOG_LEVEL == "warning" { return .Warning } else
	when LOG_LEVEL == "error"   { return .Error   } else
	when LOG_LEVEL == "fatal"   { return .Fatal   } else {
		#panic("Unknown `ODIN_TEST_LOG_LEVEL`: \"" + LOG_LEVEL + "\", possible levels are: \"debug\", \"info\", \"warning\", \"error\", or \"fatal\".")
	}
}

@(private) global_log_colors_disabled: bool
@(private) global_ansi_disabled: bool

JSON :: struct #all_or_none {
	total:    int,
	success:  int,
	duration: i64, // format: nanoseconds
	packages: map[string][dynamic]JSON_Test,
}

JSON_Test :: struct #all_or_none {
	success:     bool,
	name:        string,
	start_time:  Maybe(i64), // format: Unix timestamp, nanoseconds
	end_time:    Maybe(i64), // format: Unix timestamp, nanoseconds
	runtime:     Maybe(i64), // format: nanoseconds
	fail_reason: Maybe(string),
}

end_t :: proc(t: ^T) {
	for i := len(t.cleanups)-1; i >= 0; i -= 1 {
		#no_bounds_check c := t.cleanups[i]
		context = c.ctx
		c.procedure(c.user_data)
	}

	delete(t.cleanups)
	t.cleanups = {}
}

when TRACKING_MEMORY && FAIL_ON_BAD_MEMORY {
	Task_Data :: struct {
		it: Internal_Test,
		t: T,
		allocator_index: int,
		stopped: bool,
		tracking_allocator: ^mem.Tracking_Allocator,
	}
} else {
	Task_Data :: struct {
		it: Internal_Test,
		t: T,
		allocator_index: int,
		stopped: bool,
	}
}

Task_Allocator :: struct {
	stack:   mem.Rollback_Stack,
	tracker: mem.Tracking_Allocator,
}

new_task_allocator :: proc() -> ^Task_Allocator {
	ta, alloc_error := new(Task_Allocator)
	fmt.assertf(alloc_error == nil, "Error allocating memory for a task allocator: %v", alloc_error)
	alloc_error = mem.rollback_stack_init(&ta.stack, PER_THREAD_MEMORY)
	fmt.assertf(alloc_error == nil, "Error allocating memory for a task allocator: %v", alloc_error)
	when TRACKING_MEMORY {
		mem.tracking_allocator_init(&ta.tracker, mem.rollback_stack_allocator(&ta.stack))
		ta.tracker.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
	}
	return ta
}

destroy_task_allocator :: proc(ta: ^Task_Allocator) {
	when TRACKING_MEMORY {
		mem.tracking_allocator_destroy(&ta.tracker)
	}
	mem.rollback_stack_destroy(&ta.stack)
	free(ta)
}

task_allocator_interface :: proc(ta: ^Task_Allocator) -> mem.Allocator {
	when TRACKING_MEMORY {
		return mem.tracking_allocator(&ta.tracker)
	} else {
		return mem.rollback_stack_allocator(&ta.stack)
	}
}

Task_Timeout :: struct #all_or_none {
	test_index: int,
	at_time: time.Time,
	location: runtime.Source_Code_Location,
	duration: time.Duration,
}

TIMEOUT_MESSAGE :: "Test timed out after %v total runtime (timeout setpoint: %v)."

RESULT_LINE :: "ODIN_TEST_RESULT pass=%i fail=%i"

Inline_Pool :: struct {
	task:          thread.Task,
	waiting:       bool,
	done:          bool,
	done_count:    int,
	failure_count: int,
	test_count:    int,
}

inline_pool_running: ^Inline_Pool

pool_add_task  :: proc{thread.pool_add_task,  inline_pool_add_task}
pool_is_empty  :: proc{thread.pool_is_empty,  inline_pool_is_empty}
pool_pop_done  :: proc{thread.pool_pop_done,  inline_pool_pop_done}
pool_stop_task :: proc{thread.pool_stop_task, inline_pool_stop_task}
pool_shutdown  :: proc{thread.pool_shutdown,  inline_pool_shutdown}
pool_join      :: proc{thread.pool_join,      inline_pool_join}

inline_pool_add_task :: proc(pool: ^Inline_Pool, allocator: mem.Allocator, procedure: thread.Task_Proc, data: rawptr, user_index: int = 0) {
	pool.task = {
		procedure  = procedure,
		data       = data,
		user_index = user_index,
		allocator  = allocator,
	}
	pool.waiting = true
}

inline_pool_is_empty :: proc(pool: ^Inline_Pool) -> bool {
	return !pool.waiting && !pool.done
}

inline_pool_run :: proc(pool: ^Inline_Pool, done_count, failure_count, test_count: int) {
	if !pool.waiting {
		return
	}
	pool.waiting       = false
	pool.done_count    = done_count
	pool.failure_count = failure_count
	pool.test_count    = test_count

	inline_pool_running = pool
	{
		context.allocator = pool.task.allocator
		pool.task.procedure(pool.task)
	}
	inline_pool_running = nil

	pool.done = true
}

inline_pool_pop_done :: proc(pool: ^Inline_Pool) -> (task: thread.Task, got_task: bool) {
	if !pool.done {
		return
	}
	pool.done = false
	return pool.task, true
}

inline_pool_stop_task :: proc(pool: ^Inline_Pool, user_index: int, exit_code: int = 1) -> bool {
	return false
}

inline_pool_shutdown :: proc(pool: ^Inline_Pool, exit_code: int = 1) {
	pool.waiting = false
	pool.done    = false
}

inline_pool_join :: proc(pool: ^Inline_Pool) {
}

send_event :: proc(t: ^T, event: Channel_Event) {
	when INLINE {
		_, err := queue.push_back(&t._events, event)
		assert(err == nil, "Error queueing a test event.")
	} else {
		chan.send(t.channel, event)
	}
}

recv_event :: proc(task_channel: ^Task_Channel, t: ^T) -> (event: Channel_Event, ok: bool) {
	when INLINE {
		return queue.pop_front_safe(&t._events)
	} else {
		return chan.try_recv(task_channel.channel)
	}
}

report_inline_trap :: proc() {
	pool := inline_pool_running
	if pool == nil {
		return
	}
	data := cast(^Task_Data)pool.task.data

	if !global_ansi_disabled {
		fmt.wprint(os.to_stream(os.stdout), ansi.show_cursor())
	}

	stderr := os.to_stream(os.stderr)
	for event in queue.pop_front_safe(&data.t._events) {
		if message, ok := event.(Event_Log_Message); ok {
			fmt.wprintln(stderr, message.formatted_text)
		}
	}

	fmt.wprintfln(stderr, "\nTest #%i %s.%s trapped, which ends the test run. %i of %i tests had finished, %i of them failed.",
		pool.task.user_index, data.it.pkg, data.it.name,
		pool.done_count, pool.test_count, pool.failure_count)

	when ODIN_OS == .UEFI {
		passed := pool.done_count - pool.failure_count
		fmt.wprintfln(stderr, RESULT_LINE, passed, pool.test_count - passed)
		runtime.exit(1)
	}
}

run_test_task :: proc(task: thread.Task) {
	data := cast(^Task_Data)(task.data)

	setup_task_signal_handler(task.user_index)

	started_at := time.now()

	send_event(&data.t, Event_New_Test {
		test_index = task.user_index,
		started_at = started_at,
	})

	send_event(&data.t, Event_State_Change {
		new_state = .Running,
	})

	context.assertion_failure_proc = test_assertion_failure_proc

	logger_options := Default_Test_Logger_Opts
	if global_log_colors_disabled {
		logger_options -= {.Terminal_Color}
	}

	context.logger = {
		procedure = test_logger_proc,
		data = &data.t,
		lowest_level = get_log_level(),
		options = logger_options,
	}

	random_generator_state: rand.Xoshiro256_Random_State
	context.random_generator = {
		procedure = rand.xoshiro256_random_generator_proc,
		data = &random_generator_state,
	}
	rand.reset(data.t.seed)

	free_all(context.temp_allocator)

	data.it.p(&data.t)

	when INLINE {
		if timeout := data.t._timeout; timeout.at_time != {} && time.since(timeout.at_time) >= 0 {
			log.errorf(TIMEOUT_MESSAGE, time.since(started_at), timeout.duration, location = timeout.location)
		}
	}

	if local_test_expected_failures.signal != 0 ||
	   local_test_expected_failures.message_count + local_test_expected_failures.location_count > 0 {
		log.errorf("`%s.%s` returned without the assertion or signal it expected.", data.it.pkg, data.it.name)
	}

	end_t(&data.t)

	when TRACKING_MEMORY && FAIL_ON_BAD_MEMORY {
		// NOTE(Feoramund): The simplest way to handle treating memory failures
		// as errors is to allow the test task runner to access the tracking
		// allocator itself.
		//
		// This way, it's still able to send up a log message, which will be
		// used in the end summary, and it can set the test state to `Failed`
		// under the usual conditions.
		//
		// No outside intervention needed.
		memory_leaks := len(data.tracking_allocator.allocation_map)
		bad_frees    := len(data.tracking_allocator.bad_free_array)

		memory_is_in_bad_state := memory_leaks + bad_frees > 0

		data.t.error_count += memory_leaks + bad_frees

		if memory_is_in_bad_state {
			log.errorf("Memory failure in `%s.%s` with %i leak%s and %i bad free%s.",
				data.it.pkg, data.it.name,
				memory_leaks, "" if memory_leaks == 1 else "s",
				bad_frees, "" if bad_frees == 1 else "s")
		}
	}

	new_state : Test_State = .Failed if failed(&data.t) else .Successful

	send_event(&data.t, Event_State_Change {
		new_state   = new_state,
		finished_at = time.now(),
	})
}

Options :: struct {
	// Equivalent to the TEST_NAMES compile-time definition, but used dynamically at runtime.
	test_names: string,
}

parse_cli_options :: proc(argv: []string, opts: ^Options, stdout, stderr: io.Writer) {
	test_names: strings.Builder

	for arg in argv {
		if strings.starts_with(arg, "-tests:") {
			_, _, tests := strings.partition(arg, ":")
			if len(tests) < 1 {
				fmt.wprintln(stderr, "No test names specified for '-tests:'")
				os.exit(-1)
			}

			if strings.builder_len(test_names) > 0 {
				strings.write_byte(&test_names, ',')
			}
			strings.write_string(&test_names, tests)
		} else if arg == "-help" {
			exe_name := "test"
			if path, err := os.get_executable_path(context.temp_allocator); err == nil {
				exe_name = slashpath.base(path)
			}

			fmt.wprintfln(stdout, "Usage: %v [OPTIONS]", exe_name)
			fmt.wprintfln(stdout, "OPTIONS:")
			fmt.wprintln(stdout, "        -help:")
			fmt.wprintln(stdout, "            Display this help text and exit.")
			fmt.wprintln(stdout)
			fmt.wprintln(stdout, "        -tests:<test_name[,...]>")
			fmt.wprintln(stdout, "            Specify a specific set of tests to run by name.\n" +
			                      "            Each test is separated by a comma and may optionally include the package name.\n" +
			                      "            This may be useful when running tests on multiple packages with `-all-packages`.\n" +
			                      "            The format is: `package.test_name,test_name_only,...`")
			fmt.wprintln(stdout)
			os.exit(0)
		} else {
			fmt.wprintfln(stderr, "Unknown argument encountered '%v'", arg)
			os.exit(-1)
		}
	}

	opts.test_names = strings.to_string(test_names)
}

/*
Formats the message that will be printed (summary + logging) when a test has timed out.
*/
format_test_timeout_message :: proc(
	timeout: Task_Timeout,
	test: Internal_Test,
	internal_tests: []Internal_Test,
	test_states: []Test_State,
	test_start_times: []time.Time,
	now: time.Time,
	allocator: runtime.Allocator,
) -> (
	short_message: string,
	full_message: string,
) {
	total_runtime := time.diff(test_start_times[timeout.test_index], now)
	short_message = fmt.aprintf(TIMEOUT_MESSAGE, total_runtime, timeout.duration, allocator = allocator)

	full_message_sb := strings.builder_make(allocator)

	strings.write_string(&full_message_sb, short_message)

	// Append other tests that have been running at this time.
	// A timeout can hint at the CPU being overburdened with too many threads, or too much parallel I/O.
	other_tests_started := false
	for other_test, index in internal_tests {
		if index == timeout.test_index || test_states[index] != .Running {
			continue
		}

		if !other_tests_started {
			fmt.sbprintf(&full_message_sb, "\n  Other tests running at this time:")
			other_tests_started = true
		}

		runtime := time.diff(test_start_times[index], now)
		fmt.sbprintf(&full_message_sb, "\n  - %s.%s - (has been running for %v)", other_test.pkg, other_test.name, runtime)
	}

	full_message = strings.to_string(full_message_sb)
	return
}

write_log_messages :: proc(w: io.Writer, log_messages: ^[dynamic]Log_Message) {
	// Because each thread has its own messenger channel, log messages
	// arrive in chunks that are in-order, but when they're merged with the
	// logs from other threads, they become out-of-order.
	slice.cold_sort_by(log_messages^[:], proc(a, b: Log_Message) -> bool {
		return time.diff(a.time, b.time) > 0
	})

	for message in log_messages^ {
		fmt.wprintln(w, message.text)
		delete(message.text, message.allocator)
	}

	clear(log_messages)
}

runner :: proc(internal_tests: []Internal_Test) -> bool {
	BATCH_BUFFER_SIZE     :: 32 * mem.Kilobyte
	POOL_BLOCK_SIZE       :: 16 * mem.Kilobyte
	CLIPBOARD_BUFFER_SIZE :: 16 * mem.Kilobyte

	BUFFERED_EVENTS_PER_CHANNEL :: 16
	RESERVED_LOG_MESSAGES       :: 64
	RESERVED_TEST_FAILURES      :: 64

	ERROR_STRING_UNKNOWN        : string : "Test failed for unknown reasons."
	OSC_WINDOW_TITLE            : string : ansi.OSC + ansi.WINDOW_TITLE + ";Odin test runner (%i/%i)" + ansi.ST

	safe_delete_string :: proc(s: string, allocator := context.allocator) {
		// Guard against bad frees on static strings.
		switch raw_data(s) {
		case raw_data(ERROR_STRING_UNKNOWN):
			return
		case:
			delete(s, allocator)
		}
	}

	when ODIN_OS == .Windows {
		set_utf8_codepage()
		defer restore_old_codepage()
	}

	// `-vet` needs parameters to be shadowed by themselves first as an
	// explicit declaration, to allow the next line to work.
	// NOTE(@harold): Moved out of scope below as it's no longer under a `when` block, but under `if`.
	internal_tests := internal_tests

	stdout := os.to_stream(os.stdout)
	stderr := os.to_stream(os.stderr)

	// The animations are only ever shown through STDOUT;
	// STDERR is used exclusively for logging regardless of error level.
	global_log_colors_disabled = terminal.is_dumb || !terminal.color_enabled || !terminal.is_terminal(os.stderr)
	global_ansi_disabled       = terminal.is_dumb || !terminal.is_terminal(os.stdout)
	should_show_animations := FANCY_OUTPUT && terminal.color_enabled && !global_ansi_disabled

	// -- Parse CLI options
	opts: Options
	parse_cli_options(os.args[1:], &opts, stdout, stderr)

	test_names: string = TEST_NAMES
	if len(opts.test_names) > 0 {
		test_names = opts.test_names
	}

	// -- Prepare test data.

	alloc_error: mem.Allocator_Error

	select_internal_tests: [dynamic]Internal_Test
	defer delete(select_internal_tests)

	if test_names != "" {
		index_list := test_names
		for selector in strings.split_iterator(&index_list, ",") {
			// Temp allocator is fine since we just need to identify which test it's referring to.
			split_selector := strings.split(selector, ".", context.temp_allocator)

			found := false
			switch len(split_selector) {
			case 1:
				// Only the test name?
				#no_bounds_check name := split_selector[0]
				find_test_by_name: for it in internal_tests {
					if it.name == name {
						found = true
						_, alloc_error = append(&select_internal_tests, it)
						fmt.assertf(alloc_error == nil, "Error appending to select internal tests: %v", alloc_error)
						break find_test_by_name
					}
				}
			case 2:
				#no_bounds_check pkg  := split_selector[0]
				#no_bounds_check name := split_selector[1]
				find_test_by_pkg_and_name: for it in internal_tests {
					if it.pkg == pkg && it.name == name {
						found = true
						_, alloc_error = append(&select_internal_tests, it)
						fmt.assertf(alloc_error == nil, "Error appending to select internal tests: %v", alloc_error)
						break find_test_by_pkg_and_name
					}
				}
			}
			if !found {
				fmt.wprintfln(stderr, "No test found for the name: %q", selector)
			}
		}

		// Intentional shadow with user-specified tests.
		internal_tests = select_internal_tests[:]
	}

	total_failure_count := 0
	total_success_count := 0
	total_done_count    := 0
	total_test_count    := len(internal_tests)


	// This is strictly for updating the window title when the progress
	// report is disabled. We're otherwise able to depend on the call to
	// `needs_to_redraw`.
	last_done_count := -1


	if total_test_count == 0 {
		// Exit early.
		fmt.wprintln(stdout, "No tests to run.")
		when ODIN_OS == .UEFI {
			fmt.wprintfln(stderr, RESULT_LINE, 0, 0)
		}
		return true
	}

	for it in internal_tests {
		// NOTE(Feoramund): The old test runner skipped over tests with nil
		// procedures, but I couldn't find any case where they occurred.
		// This assert stands to prevent any oversight on my part.
		fmt.assertf(it.p != nil, "Test %s.%s has <nil> procedure.", it.pkg, it.name)
	}

	slice.cold_sort_by(internal_tests, proc(a, b: Internal_Test) -> bool {
		if a.pkg == b.pkg {
			return a.name < b.name
		} else {
			return a.pkg < b.pkg
		}
	})

	// -- Set thread count.

	when INLINE {
		thread_count := 1
	} else when TEST_THREADS == 0 {
		thread_count := os.get_processor_core_count()
	} else {
		thread_count := max(1, TEST_THREADS)
	}

	thread_count = min(thread_count, total_test_count)

	// -- Allocate.

	// NOTE(Feoramund): This is the allocator that will be used by threads to
	// persist log messages past their lifetimes. It has its own variable name
	// in the event it needs to be changed from `context.allocator` without
	// digging through the source to divine everywhere it is used for that.
	shared_log_allocator := context.allocator

	when INLINE {
		pool: Inline_Pool
	} else {
		pool_stack: mem.Rollback_Stack
		alloc_error = mem.rollback_stack_init(&pool_stack, POOL_BLOCK_SIZE)
		fmt.assertf(alloc_error == nil, "Error allocating memory for thread pool: %v", alloc_error)
		defer mem.rollback_stack_destroy(&pool_stack)

		pool: thread.Pool
		pool_ok := thread.pool_init(&pool, mem.rollback_stack_allocator(&pool_stack), thread_count)
		fmt.assertf(pool_ok, "Error creating a thread pool with %i thread%s.", thread_count, "" if thread_count == 1 else "s")
		defer thread.pool_destroy(&pool)
	}

	task_channels: []Task_Channel = ---
	task_channels, alloc_error = make([]Task_Channel, thread_count)
	fmt.assertf(alloc_error == nil, "Error allocating memory for update channels: %v", alloc_error)
	defer delete(task_channels)

	when !INLINE {
		for &task_channel, index in task_channels {
			task_channel.channel, alloc_error = chan.create_buffered(Update_Channel, BUFFERED_EVENTS_PER_CHANNEL, context.allocator)
			fmt.assertf(alloc_error == nil, "Error allocating memory for update channel #%i: %v", index, alloc_error)
		}
		defer for &task_channel in task_channels {
			chan.destroy(&task_channel.channel)
		}
	}

	// This buffer is used to batch writes to STDOUT or STDERR, to help reduce
	// screen flickering.
	batch_buffer: bytes.Buffer
	bytes.buffer_init_allocator(&batch_buffer, 0, BATCH_BUFFER_SIZE)
	batch_writer := io.to_writer(bytes.buffer_to_stream(&batch_buffer))
	defer bytes.buffer_destroy(&batch_buffer)

	report: Report = ---
	report, alloc_error = make_report(internal_tests)
	fmt.assertf(alloc_error == nil, "Error allocating memory for test report: %v", alloc_error)
	defer destroy_report(&report)


	// We cannot make use of the ANSI save/restore cursor codes, because they
	// work by absolute screen coordinates. This will cause unnecessary
	// scrollback if we print at the bottom of someone's terminal.
	// Instead, redraws go up `report_lines`, the height of the last frame,
	// except when a test was just stopped by a signal and failed; see
	// `bypass_progress_overwrite`.
	report_lines := 0
	cursor_buf: [ansi.CURSOR_SEQUENCE_BUF_MAX]byte

	thread_count_status_string: string = ---
	{
		PADDING :: PROGRESS_COLUMN_SPACING + PROGRESS_WIDTH

		unpadded := fmt.tprintf("%i thread%s", thread_count, "" if thread_count == 1 else "s")
		thread_count_status_string = fmt.aprintf("%- *[1]s", unpadded, report.pkg_column_len + PADDING)
		assert(len(thread_count_status_string) > 0, "Error allocating thread count status string.")
	}
	defer delete(thread_count_status_string)


	task_data_slots: []Task_Data = ---
	task_data_slots, alloc_error = make([]Task_Data, thread_count)
	fmt.assertf(alloc_error == nil, "Error allocating memory for task data slots: %v", alloc_error)
	defer delete(task_data_slots)

	when INLINE {
		for &data, index in task_data_slots {
			alloc_error = queue.init(&data.t._events, BUFFERED_EVENTS_PER_CHANNEL, shared_log_allocator)
			fmt.assertf(alloc_error == nil, "Error allocating memory for event queue #%i: %v", index, alloc_error)
		}
		defer for &data in task_data_slots {
			queue.destroy(&data.t._events)
		}
	}

	// Tests rotate through these allocators as they finish.
	task_allocators: []^Task_Allocator = ---
	task_allocators, alloc_error = make([]^Task_Allocator, thread_count)
	fmt.assertf(alloc_error == nil, "Error allocating memory for task allocators: %v", alloc_error)
	defer delete(task_allocators)

	#no_bounds_check for i in 0 ..< thread_count {
		task_allocators[i] = new_task_allocator()
	}

	defer for ta in task_allocators {
		destroy_task_allocator(ta)
	}

	task_timeouts: [dynamic]Task_Timeout = ---
	task_timeouts, alloc_error = make([dynamic]Task_Timeout, 0, thread_count)
	fmt.assertf(alloc_error == nil, "Error allocating memory for task timeouts: %v", alloc_error)
	defer delete(task_timeouts)

	// Used to record the total runtimes of tests.
	test_start_times: []time.Time = ---
	test_start_times, alloc_error = make([]time.Time, total_test_count)
	fmt.assertf(alloc_error == nil, "Error allocating memory for test start times: %v", alloc_error)
	defer delete(test_start_times)

	// Used to record the total runtimes of tests.
	test_end_times: []time.Time = ---
	test_end_times, alloc_error = make([]time.Time, total_test_count)
	fmt.assertf(alloc_error == nil, "Error allocating memory for test end times: %v", alloc_error)
	defer delete(test_end_times)

	// NOTE: All strings that go in this map are expected to be allocated with shared_log_allocator.
	failed_test_reason_map: map[int]string = ---
	failed_test_reason_map, alloc_error = make(map[int]string, RESERVED_TEST_FAILURES)
	fmt.assertf(alloc_error == nil, "Error allocating memory for failed test reasons: %v", alloc_error)
	defer {
		for _, fail_reason in failed_test_reason_map {
			safe_delete_string(fail_reason, shared_log_allocator)
		}
		delete(failed_test_reason_map)
	}

	log_messages: [dynamic]Log_Message = ---
	log_messages, alloc_error = make([dynamic]Log_Message, 0, RESERVED_LOG_MESSAGES)
	fmt.assertf(alloc_error == nil, "Error allocating memory for log message queue: %v", alloc_error)
	defer delete(log_messages)

	sorted_failed_test_reasons: [dynamic]int = ---
	sorted_failed_test_reasons, alloc_error = make([dynamic]int, 0, RESERVED_TEST_FAILURES)
	fmt.assertf(alloc_error == nil, "Error allocating memory for sorted failed test reasons: %v", alloc_error)
	defer delete(sorted_failed_test_reasons)

	when USE_CLIPBOARD {
		clipboard_buffer: bytes.Buffer
		bytes.buffer_init_allocator(&clipboard_buffer, 0, CLIPBOARD_BUFFER_SIZE)
		defer bytes.buffer_destroy(&clipboard_buffer)
	}

	when SHARED_RANDOM_SEED == 0 {
		shared_random_seed := cast(u64)intrinsics.read_cycle_counter()
	} else {
		shared_random_seed := SHARED_RANDOM_SEED
	}

	// -- Setup initial tasks.

	logger_options := Default_Test_Logger_Opts - {.Short_File_Path, .Line, .Procedure}
	if global_log_colors_disabled {
		logger_options -= {.Terminal_Color}
	}

	context.logger = {
		procedure = runner_logger_proc,
		data = &log_messages,
		lowest_level = get_log_level(),
		options = logger_options,
	}

	run_index: int

	setup_tasks: for &data, task_index in task_data_slots {
		setup_next_test: for run_index < total_test_count {
			#no_bounds_check it := internal_tests[run_index]
			defer run_index += 1

			data.it = it
			data.t.seed = shared_random_seed
			#no_bounds_check data.t.channel = chan.as_send(task_channels[task_index].channel)
			data.t._log_allocator = shared_log_allocator
			data.allocator_index = task_index

			#no_bounds_check ta := task_allocators[task_index]
			when TRACKING_MEMORY && FAIL_ON_BAD_MEMORY {
				data.tracking_allocator = &ta.tracker
			}

			pool_add_task(&pool, task_allocator_interface(ta), run_test_task, &data, run_index)

			continue setup_tasks
		}
	}

	// -- Run tests.

	setup_signal_handler()

	if !global_ansi_disabled {
		fmt.wprint(stdout, ansi.hide_cursor())
	}

	signals_were_raised := false
	runner_interrupted := false

	if should_show_animations {
		report_lines = 1 + redraw_report(stdout, report, true)
		draw_status_bar(stdout, thread_count_status_string, total_done_count, total_test_count)
	}

	when INLINE {
		log.info("Starting test runner inline, one test at a time on the main thread.")
	} else when TEST_THREADS == 0 {
		log.infof("Starting test runner with %i thread%s. Set with -define:ODIN_TEST_THREADS=n.",
			thread_count,
			"" if thread_count == 1 else "s")
	} else {
		log.infof("Starting test runner with %i thread%s.",
			thread_count,
			"" if thread_count == 1 else "s")
	}

	when SHARED_RANDOM_SEED == 0 {
		log.infof("The random seed sent to every test is: %v. Set with -define:ODIN_TEST_RANDOM_SEED=n.", shared_random_seed)
	} else {
		log.infof("The random seed sent to every test is: %v.", shared_random_seed)
	}

	when TRACKING_MEMORY {
		when ALWAYS_REPORT_MEMORY {
			log.info("Memory tracking is enabled. Tests will log their memory usage when complete.")
		} else {
			log.info("Memory tracking is enabled. Tests will log their memory usage if there's an issue.")
		}
		log.info("< Final Mem/ Total Mem> <  Peak Mem> (#Free/Alloc) :: [package.test_name]")
	} else {
		when ALWAYS_REPORT_MEMORY {
			log.warn("ODIN_TEST_ALWAYS_REPORT_MEMORY is true, but ODIN_TEST_TRACK_MEMORY is false.")
		}
		when FAIL_ON_BAD_MEMORY {
			log.warn("ODIN_TEST_FAIL_ON_BAD_MEMORY is true, but ODIN_TEST_TRACK_MEMORY is false.")
		}
	}

	start_time := time.now()

	when !INLINE {
		thread.pool_start(&pool)
	}
	main_loop: for !pool_is_empty(&pool) {
		when INLINE {
			inline_pool_run(&pool, total_done_count, total_failure_count, total_test_count)
		} else {
			events_pending := thread.pool_num_done(&pool) > 0

			if !events_pending {
				poll_tasks: for &task_channel in task_channels {
					if chan.len(task_channel.channel) > 0 {
						events_pending = true
						break poll_tasks
					}
				}
			}

			if !events_pending {
				// Keep the main thread from pegging a core at 100% usage.
				time.sleep(1 * time.Microsecond)
			}
		}

		cycle_pool: for task in pool_pop_done(&pool) {
			data := cast(^Task_Data)(task.data)

			when TRACKING_MEMORY {
				#no_bounds_check tracker := &task_allocators[data.allocator_index].tracker

				memory_is_in_bad_state := len(tracker.allocation_map) + len(tracker.bad_free_array) > 0

				when ALWAYS_REPORT_MEMORY {
					should_report := true
				} else {
					should_report := memory_is_in_bad_state
				}

				if should_report {
					write_memory_report(batch_writer, tracker, data.it.pkg, data.it.name)

					when FAIL_ON_BAD_MEMORY {
						log.log(.Error if memory_is_in_bad_state else .Info, bytes.buffer_to_string(&batch_buffer))
					} else {
						log.log(.Warning if memory_is_in_bad_state else .Info, bytes.buffer_to_string(&batch_buffer))
					}
					bytes.buffer_reset(&batch_buffer)
				}

				if !data.stopped {
					mem.tracking_allocator_reset(tracker)
				}
			}

			if data.stopped {
				data.stopped = false
				// Leaked on purpose: a stopped test may have left threads
				// running that still use this memory, so its slot gets a fresh
				// allocator instead of reusing this one.
				#no_bounds_check task_allocators[data.allocator_index] = new_task_allocator()
			} else {
				free_all(task.allocator)
			}

			#no_bounds_check ta := task_allocators[data.allocator_index]
			when TRACKING_MEMORY && FAIL_ON_BAD_MEMORY {
				data.tracking_allocator = &ta.tracker
			}

			if run_index < total_test_count {
				#no_bounds_check it := internal_tests[run_index]
				defer run_index += 1

				data.it = it
				data.t.seed = shared_random_seed
				data.t.error_count = 0
				data.t._fail_now_called = false
				data.t._timeout = {}

				pool_add_task(&pool, task_allocator_interface(ta), run_test_task, data, run_index)
			}
		}

		handle_events: for &task_channel, task_index in task_channels {
			#no_bounds_check task_t := &task_data_slots[task_index].t
			for ev in recv_event(&task_channel, task_t) {
				switch event in ev {
				case Event_New_Test:
					task_channel.test_index = event.test_index
					test_start_times[event.test_index] = event.started_at

				case Event_State_Change:
					#no_bounds_check report.all_test_states[task_channel.test_index] = event.new_state
					#partial switch event.new_state {
					case .Successful, .Failed:
						#no_bounds_check test_end_times[task_channel.test_index] = event.finished_at
					}

					#no_bounds_check it := internal_tests[task_channel.test_index]
					#no_bounds_check pkg := report.packages_by_name[it.pkg]

					#partial switch event.new_state {
					case .Failed:
						if task_channel.test_index not_in failed_test_reason_map {
							failed_test_reason_map[task_channel.test_index] = ERROR_STRING_UNKNOWN
						}
						total_failure_count += 1
						total_done_count += 1
					case .Successful:
						total_success_count += 1
						total_done_count += 1
					}

					when LOG_STATE_CHANGES {
						log.infof("Test #%i %s.%s changed state to %v.", task_channel.test_index, it.pkg, it.name, event.new_state)
					}

					pkg.last_change_state = event.new_state
					pkg.last_change_name = it.name
					pkg.frame_ready = false

				case Event_Set_Fail_Timeout:
					// See if the source test already has a timeout set.
					existing_timeout_index := -1
					for i := len(task_timeouts) - 1; i >= 0; i -= 1 {
						#no_bounds_check timeout := &task_timeouts[i]
						if timeout.test_index == task_channel.test_index {
							existing_timeout_index = i
							break
						}
					}

					disable_timeout := event.duration == time.MAX_DURATION

					if disable_timeout {
						if existing_timeout_index >= 0 {
							unordered_remove(&task_timeouts, existing_timeout_index)
						} // else: nothing to be disabled
					} else if existing_timeout_index >= 0 {
						#no_bounds_check timeout := &task_timeouts[existing_timeout_index]
						timeout.at_time = event.at_time
						timeout.location = event.location
						timeout.duration = event.duration
					} else {
						_, alloc_error = append(&task_timeouts, Task_Timeout {
							test_index = task_channel.test_index,
							at_time = event.at_time,
							location = event.location,
							duration = event.duration,
						})
						fmt.assertf(alloc_error == nil, "Error appending to task timeouts: %v", alloc_error)
					}

				case Event_Log_Message:
					_, alloc_error = append(&log_messages, Log_Message {
						level = event.level,
						text = event.formatted_text,
						time = event.time,
						allocator = shared_log_allocator,
					})
					fmt.assertf(alloc_error == nil, "Error appending to log messages: %v", alloc_error)

					if event.level >= .Error && task_channel.test_index not_in failed_test_reason_map {
						// Save the message for the final summary.
						failed_test_reason_map[task_channel.test_index] = event.text
					} else {
						delete(event.text, shared_log_allocator)
					}
				}
			}
		}

		if should_stop_runner() {
			fmt.wprintln(stderr, "\nCaught interrupt signal. Stopping all tests.")
			runner_interrupted = true
			pool_shutdown(&pool)
			break main_loop
		}


		// Because the bounds checking procs send directly to STDERR with
		// no way to redirect or handle them, we need to at least try to
		// let the user see those messages when using the animated progress
		// report. This flag may be set by the block of code below if a
		// signal is raised.
		//
		// It'll be purely by luck if the output is interleaved properly,
		// given the nature of non-thread-safe printing.
		//
		// At worst, if Odin did not print any error for this signal, we'll
		// just re-display the progress report. The fatal log error message
		// should be enough to clue the user in that something dire has
		// occurred.
		bypass_progress_overwrite := false


		if test_index, reason, ok := should_stop_test(); ok && report.all_test_states[test_index] <= .Running {
			#no_bounds_check it := internal_tests[test_index]
			#no_bounds_check pkg := report.packages_by_name[it.pkg]
			pkg.frame_ready = false

			found := pool_stop_task(&pool, test_index)
			fmt.assertf(found, "A signal (%v) was raised to stop test #%i %s.%s, but it was unable to be found or stopped.",
				reason, test_index, it.pkg, it.name)

			// The order this is handled in is a little particular.
			task_data: ^Task_Data
			find_task_data_for_stop_signal: for &data in task_data_slots {
				if data.it.pkg == it.pkg && data.it.name == it.name {
					task_data = &data
					break find_task_data_for_stop_signal
				}
			}

			fmt.assertf(task_data != nil, "A signal (%v) was raised to stop test #%i %s.%s, but its task data is missing.",
				reason, test_index, it.pkg, it.name)

			task_data.stopped = true

			passed := reason == .Successful_Stop && !failed(&task_data.t)
			#no_bounds_check report.all_test_states[test_index] = .Successful if passed else .Failed
			#no_bounds_check test_end_times[test_index] = time.now()

			if !passed && !task_data.t._fail_now_called {
				if test_index not_in failed_test_reason_map {
					// We only write a new error message here if there wasn't one
					// already, because the message we can provide based only on
					// the signal won't be very useful, whereas asserts and panics
					// will provide a user-written error message.
					failed_test_reason_map[test_index] = fmt.aprintf("Signal caught: %v", reason, allocator = shared_log_allocator)
					log.fatalf("Caught signal to stop test #%i %s.%s for: %v.", test_index, it.pkg, it.name, reason)
				}

				if should_show_animations {
					bypass_progress_overwrite = true
					signals_were_raised = true
				}
			}

			end_t(&task_data.t)

			if passed {
				total_success_count += 1
			} else {
				total_failure_count += 1
			}
			total_done_count += 1
		}

		check_timeouts: for i := len(task_timeouts) - 1; i >= 0; i -= 1 {
			#no_bounds_check timeout := &task_timeouts[i]

			if time.since(timeout.at_time) < 0 {
				continue check_timeouts
			}

			#no_bounds_check if report.all_test_states[timeout.test_index] > .Running {
				unordered_remove(&task_timeouts, i)
				continue check_timeouts
			}

			// The test has just finished, or its thread can't be replaced right
			// now. Keep the timeout, so that the latter is tried again.
			if !pool_stop_task(&pool, timeout.test_index) {
				continue check_timeouts
			}

			defer unordered_remove(&task_timeouts, i)

			now := time.now()

			#no_bounds_check report.all_test_states[timeout.test_index] = .Failed
			#no_bounds_check test_end_times[timeout.test_index] = now

			#no_bounds_check it  := internal_tests[timeout.test_index]
			#no_bounds_check pkg := report.packages_by_name[it.pkg]

			pkg.frame_ready = false

			timeout_message_short, timeout_message_full := format_test_timeout_message(
				timeout^,
				it,
				internal_tests,
				report.all_test_states,
				test_start_times,
				now,
				shared_log_allocator,
			)
			defer delete(timeout_message_full, shared_log_allocator)
			assert(len(timeout_message_short) > 0, "Error formatting test timeout message (short).")
			assert(len(timeout_message_full) > 0, "Error formatting test timeout message (full).")

			if timeout.test_index not_in failed_test_reason_map {
				failed_test_reason_map[timeout.test_index] = timeout_message_short
			} else {
				delete(timeout_message_short, shared_log_allocator)
			}

			total_failure_count += 1
			total_done_count    += 1

			_, alloc_error = append(&log_messages, Log_Message {
				level = .Error,
				text = format_log_text(.Error, timeout_message_full, Default_Test_Logger_Opts, timeout.location, now),
				time = now,
				allocator = shared_log_allocator,
			})
			fmt.assertf(alloc_error == nil, "Error appending to log messages: %v", alloc_error)

			find_task_data_for_timeout: for &data in task_data_slots {
				if data.it.pkg == it.pkg && data.it.name == it.name {
					data.stopped = true
					end_t(&data.t)
					break find_task_data_for_timeout
				}
			}
		}

		// -- Redraw.

		if should_show_animations {
			// Log messages are held until the end of the run, so only a changed
			// report needs a redraw.
			if !needs_to_redraw(report) {
				continue main_loop
			}

			if !bypass_progress_overwrite {
				// Go up N lines and draw over the old report in the same write as
				// the new one, so the terminal never shows it cleared: each line
				// clears to its end, and the display is cleared below the status bar.
				// Combine this with the window title, since both can be printed together.
				fmt.wprintf(batch_writer, "%s" + OSC_WINDOW_TITLE,
					ansi.move_cursor_previous_line(cursor_buf[:], report_lines),
					total_done_count,
					total_test_count)
			}

			report_lines = 1 + redraw_report(batch_writer, report, true)
			draw_status_bar(batch_writer, thread_count_status_string, total_done_count, total_test_count)
			fmt.wprint(batch_writer, ansi.clear_display_to_end())
			fmt.wprint(stdout, bytes.buffer_to_string(&batch_buffer))
			bytes.buffer_reset(&batch_buffer)
		} else {
			if total_done_count != last_done_count {
				if !(global_ansi_disabled || !FANCY_OUTPUT) {
					fmt.wprintf(stdout, OSC_WINDOW_TITLE, total_done_count, total_test_count)
				}
				last_done_count = total_done_count
			}

			if len(log_messages) == 0 {
				continue main_loop
			}

			write_log_messages(batch_writer, &log_messages)
			fmt.wprint(stderr, bytes.buffer_to_string(&batch_buffer))
			bytes.buffer_reset(&batch_buffer)
		}
	}

	// -- All tests are complete, or the runner has been interrupted.

	// NOTE(Feoramund): If you've arrived here after receiving signal 11 or
	// SIGSEGV on the main runner thread, while using a UNIX-like platform,
	// there is the possibility that you may have encountered a rare edge case
	// involving the joining of threads.
	//
	// At the time of writing, the thread library is undergoing a rewrite that
	// should solve this problem; it is not an issue with the test runner itself.
	pool_join(&pool)

	finished_in := time.since(start_time)

	if should_show_animations && !runner_interrupted && report_lines - 1 != len(report.packages) {
		fmt.wprint(batch_writer, ansi.move_cursor_previous_line(cursor_buf[:], report_lines))
		redraw_report(batch_writer, report, false)
		draw_status_bar(batch_writer, thread_count_status_string, total_done_count, total_test_count)
		fmt.wprint(batch_writer, ansi.clear_display_to_end())
		fmt.wprint(stdout, bytes.buffer_to_string(&batch_buffer))
		bytes.buffer_reset(&batch_buffer)
	}

	if !should_show_animations || !terminal.is_terminal(os.stderr) {
		// One line to space out the results, since we don't have the status
		// bar in plain mode.
		fmt.wprintln(batch_writer)
	}

	if should_show_animations && len(log_messages) > 0 {
		if runner_interrupted {
			fmt.wprintln(batch_writer)
		}
		write_log_messages(batch_writer, &log_messages)
		fmt.wprintln(batch_writer)
	}

	fmt.wprintf(batch_writer,
		"Finished %i test%s in %v.",
		total_done_count,
		"" if total_done_count == 1 else "s",
		finished_in)

	if total_done_count != total_test_count {
		not_run_count := total_test_count - total_done_count
		count := fmt.tprintf("%i", not_run_count)
		if !global_log_colors_disabled {
			count = ansi.color(count, ansi.FG_BRIGHT_BLACK)
		}
		fmt.wprintf(batch_writer,
			" %s %s left undone.",
			count,
			"test was" if not_run_count == 1 else "tests were")
	}

	if total_success_count == total_test_count {
		successful := "successful."
		if !global_log_colors_disabled {
			successful = ansi.color(successful, ansi.FG_GREEN)
		}
		fmt.wprintfln(batch_writer,
			" %s %s",
			"The test was" if total_test_count == 1 else "All tests were",
			successful)
	} else if total_failure_count > 0 {
		if total_failure_count == total_test_count {
			failed := "failed."
			if !global_log_colors_disabled {
				failed = ansi.color(failed, ansi.FG_RED)
			}
			fmt.wprintfln(batch_writer,
				" %s %s",
				"The test" if total_test_count == 1 else "All tests",
				failed)
		} else {
			count := fmt.tprintf("%i", total_failure_count)
			if !global_log_colors_disabled {
				count = ansi.color(count, ansi.FG_RED)
			}
			fmt.wprintfln(batch_writer,
				" %s test%s failed.",
				count,
				"" if total_failure_count == 1 else "s")
		}

		for test_index in failed_test_reason_map {
			_, alloc_error = append(&sorted_failed_test_reasons, test_index)
			fmt.assertf(alloc_error == nil, "Error appending to sorted failed test reasons: %v", alloc_error)
		}

		slice.cold_sort(sorted_failed_test_reasons[:])

		for test_index in sorted_failed_test_reasons {
			#no_bounds_check fail_reason := failed_test_reason_map[test_index]
			#no_bounds_check it := internal_tests[test_index]
			pkg_and_name := fmt.tprintf("%s.%s", it.pkg, it.name)
			fmt.wprintfln(batch_writer, " - %- *[1]s\t%s",
				pkg_and_name,
				report.pkg_column_len + report.test_column_len,
				fail_reason)
		}

		if total_success_count > 0 {
			when USE_CLIPBOARD {
				clipboard_writer := io.to_writer(bytes.buffer_to_stream(&clipboard_buffer))
				fmt.wprint(clipboard_writer, "-define:ODIN_TEST_NAMES=")
				for test_index in sorted_failed_test_reasons {
					#no_bounds_check it := internal_tests[test_index]
					fmt.wprintf(clipboard_writer, "%s.%s,", it.pkg, it.name)
				}

				encoded_names := base64.encode(bytes.buffer_to_bytes(&clipboard_buffer), allocator = context.temp_allocator)

				fmt.wprintf(batch_writer,
					ansi.OSC + ansi.CLIPBOARD + ";c;%s" + ansi.ST +
					"\nThe name%s of the failed test%s been copied to your clipboard.",
					encoded_names,
					"" if total_failure_count == 1 else "s",
					" has" if total_failure_count == 1 else "s have")
			} else {
				fmt.wprintf(batch_writer, "\nTo run only the failed test%s, use:\n\t-define:ODIN_TEST_NAMES=",
					"" if total_failure_count == 1 else "s")
				for test_index in sorted_failed_test_reasons {
					#no_bounds_check it := internal_tests[test_index]
					fmt.wprintf(batch_writer, "%s.%s,", it.pkg, it.name)
				}
				fmt.wprint(batch_writer, "\n\nIf your terminal supports OSC 52, you may use -define:ODIN_TEST_CLIPBOARD to have this copied directly to your clipboard.")
			}

			fmt.wprintln(batch_writer)
		}
	}

	if !global_ansi_disabled {
		fmt.wprint(stdout, ansi.show_cursor())
	}

	if should_show_animations {
		if signals_were_raised {
			fmt.wprintln(batch_writer, `
Signals were raised during this test run. To partly mitigate this, redirect STDERR to a file or use the -define:ODIN_TEST_FANCY=false option.`)
		}
	}

	fmt.wprintln(stderr, bytes.buffer_to_string(&batch_buffer))

	when ODIN_OS == .UEFI {
		fmt.wprintfln(stderr, RESULT_LINE, total_success_count, total_test_count - total_success_count)
	}

	when JSON_REPORT != "" {
		json_report: JSON

		json_fd, err := os.open(JSON_REPORT, {.Write, .Create, .Trunc}, {.Read_User, .Write_User, .Read_Group, .Read_Other})
		fmt.assertf(err == nil, "unable to open file %q for writing of JSON report, error: %v", JSON_REPORT, err)
		defer os.close(json_fd)

		for test, i in report.all_tests {
			#no_bounds_check state := report.all_test_states[i]
			test_start_time := test_start_times[i]
			test_end_time := test_end_times[i]
			test_runtime_seconds: Maybe(i64)
			if test_start_time != {} && test_end_time != {} {
				test_runtime_seconds = time.duration_nanoseconds(time.diff(test_start_time, test_end_time))
			}
			fail_reason, fail_reason_ok := failed_test_reason_map[i]

			if test.pkg not_in json_report.packages {
				json_report.packages[test.pkg] = {}
			}

			tests := &json_report.packages[test.pkg]

			append(tests, JSON_Test {
				name         = test.name,
				success      = state == .Successful,
				start_time   = test_start_time == {} ? nil : time.time_to_unix_nano(test_start_time),
				end_time     = test_end_time == {} ? nil : time.time_to_unix_nano(test_end_time),
				runtime      = test_runtime_seconds,
				fail_reason  = fail_reason_ok ? fail_reason : nil,
			})
		}

		json_report.total     = len(internal_tests)
		json_report.success   = total_success_count
		json_report.duration  = time.duration_nanoseconds(finished_in)

		json_err := json.marshal_to_writer(os.to_stream(json_fd), json_report, { pretty = true })
		fmt.assertf(json_err == nil, "Error writing JSON report: %v", json_err)
	}

	return total_success_count == total_test_count
}
