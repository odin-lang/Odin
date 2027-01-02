package test_core_thread

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

// Hands out `allowed` allocations, then fails the next `denied` ones.
// `thread.create` returns nil when it can't allocate, the same as when the
// operating system refuses to create a thread.
Limited_Allocator :: struct {
	backing: mem.Allocator,
	mutex:   sync.Mutex,
	allowed: int,
	denied:  int,
}

limited_allocator :: proc(l: ^Limited_Allocator) -> mem.Allocator {
	return {limited_allocator_proc, l}
}

limited_allocator_proc :: proc(
	allocator_data: rawptr, mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	l := (^Limited_Allocator)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		sync.guard(&l.mutex)
		if l.allowed > 0 {
			l.allowed -= 1
		} else if l.denied > 0 {
			l.denied -= 1
			return nil, .Out_Of_Memory
		}
	}
	return l.backing.procedure(l.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private="file")
Callback_Counts :: struct {
	init, fini: int,
}

@(private="file")
count_init :: proc(_: ^thread.Thread, data: rawptr) {
	intrinsics.atomic_add(&(^Callback_Counts)(data).init, 1)
}

@(private="file")
count_fini :: proc(_: ^thread.Thread, data: rawptr) {
	intrinsics.atomic_add(&(^Callback_Counts)(data).fini, 1)
}

@(private="file")
Blocking_Tasks :: struct {
	running: int,
	release: bool,
}

@(private="file")
blocking_task :: proc(task: thread.Task) {
	b := (^Blocking_Tasks)(task.data)
	intrinsics.atomic_add(&b.running, 1)
	for !intrinsics.atomic_load(&b.release) {
		time.sleep(time.Millisecond)
	}
}

@(private="file")
counting_task :: proc(task: thread.Task) {
	intrinsics.atomic_add((^int)(task.data), 1)
}

@(private="file")
wait_for_value :: proc(value: ^int, expected: int) -> bool {
	for _ in 0..<10_000 {
		if intrinsics.atomic_load(value) == expected {
			return true
		}
		time.sleep(time.Millisecond)
	}
	return false
}

// Let each allocation that `pool_init` makes fail on its own: for the queue, for
// the list of threads, and for the first, middle and last thread.
@(test)
pool_init_failure_test :: proc(_t: ^testing.T) {
	THREADS         :: 3
	MAX_ALLOCATIONS :: 64

	failures := 0
	for allowed in 0..<MAX_ALLOCATIONS {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array

		limited := Limited_Allocator{backing = mem.tracking_allocator(&track), allowed = allowed, denied = 1}
		counts: Callback_Counts
		pool: thread.Pool
		ok := thread.pool_init(&pool, limited_allocator(&limited), THREADS, count_init, &counts, count_fini, &counts)

		if !ok {
			failures += 1
			testing.expect_value(_t, counts, Callback_Counts{})
			testing.expect(_t, pool.threads == nil && pool.allocator.procedure == nil && !pool.is_running, "failed pool is not zeroed")
			testing.expect_value(_t, len(track.allocation_map), 0)

			// The same pool can be used once there is memory again.
			ok = thread.pool_init(&pool, limited_allocator(&limited), THREADS, count_init, &counts, count_fini, &counts)
			testing.expect(_t, ok, "pool_init failed with enough memory")
		}

		thread.pool_start(&pool)
		thread.pool_finish(&pool)
		thread.pool_destroy(&pool)
		testing.expect_value(_t, counts, Callback_Counts{THREADS, THREADS})
		testing.expect_value(_t, len(track.allocation_map), 0)
		testing.expect_value(_t, len(track.bad_free_array), 0)

		if failures == allowed {
			// Nothing failed this time, so every allocation has had its turn.
			testing.expectf(_t, failures >= 1 + 2*THREADS, "only %v allocations were tested", failures)
			return
		}
	}
	testing.fail_now(_t, "pool_init never succeeded")
}

// Code that does not check the result of `pool_init` must not crash.
@(test)
pool_use_after_init_failure_test :: proc(_t: ^testing.T) {
	limited := Limited_Allocator{backing = context.allocator, denied = max(int)}
	pool: thread.Pool
	testing.expect(_t, !thread.pool_init(&pool, limited_allocator(&limited), 2), "pool_init succeeded without memory")

	count: int
	thread.pool_start(&pool)
	thread.pool_add_task(&pool, context.allocator, counting_task, &count, 1)
	testing.expect(_t, !thread.pool_stop_task(&pool, 1), "stopped a task that was not running")
	testing.expect(_t, thread.pool_stop_all_tasks(&pool), "a task was left running")
	thread.pool_finish(&pool)
	testing.expect_value(_t, count, 1)
	_, got_task := thread.pool_pop_done(&pool)
	testing.expect(_t, got_task, "the task is not done")
	testing.expect(_t, thread.pool_is_empty(&pool), "the pool is not empty")
	thread.pool_shutdown(&pool)
	thread.pool_destroy(&pool)
	thread.pool_destroy(&pool)
}

// Android can't terminate threads.
when ODIN_PLATFORM_SUBTARGET != .Android {
	// A stopped thread is leaked on purpose, so these tests keep the pool out
	// of the memory tracking of the test runner. It may also go on for a moment
	// after the test is over, so whatever it uses is static.

	@(test)
	pool_stop_task_failure_test :: proc(_t: ^testing.T) {
		THREADS :: 2

		pool_memory := Limited_Allocator{backing = runtime.heap_allocator()}
		@static pool: thread.Pool
		if !testing.expect(_t, thread.pool_init(&pool, limited_allocator(&pool_memory), THREADS), "pool_init failed") {
			return
		}
		defer thread.pool_destroy(&pool)
		thread.pool_start(&pool)

		@static blocking: Blocking_Tasks
		for i in 0..<THREADS {
			thread.pool_add_task(&pool, context.allocator, blocking_task, &blocking, i)
		}
		testing.expect(_t, wait_for_value(&blocking.running, THREADS), "the tasks did not start")

		// No memory for the data of the new thread.
		threads := [THREADS]^thread.Thread{pool.threads[0], pool.threads[1]}
		pool_memory.denied = 1
		testing.expect(_t, !thread.pool_stop_task(&pool, 0), "stopped a task without a new thread")
		testing.expect_value(_t, pool_memory.denied, 0)

		// No new thread.
		no_memory := Limited_Allocator{backing = runtime.heap_allocator(), denied = 1}
		{
			context.allocator = limited_allocator(&no_memory)
			testing.expect(_t, !thread.pool_stop_task(&pool, 0), "stopped a task without a new thread")
		}

		// Nothing has changed.
		testing.expect(_t, pool.threads[0] == threads[0] && pool.threads[1] == threads[1], "a thread was replaced")
		testing.expect_value(_t, thread.pool_num_in_processing(&pool), THREADS)
		testing.expect_value(_t, thread.pool_num_done(&pool), 0)

		// It can still be stopped later, and only once.
		context.allocator = runtime.heap_allocator()
		testing.expect(_t, thread.pool_stop_task(&pool, 0), "the task was not stopped")
		testing.expect(_t, !thread.pool_stop_task(&pool, 0), "the task was stopped twice")
		testing.expect(_t, !thread.pool_stop_task(&pool, THREADS), "stopped a task that does not exist")
		testing.expect_value(_t, thread.pool_num_in_processing(&pool), THREADS - 1)
		testing.expect_value(_t, thread.pool_num_done(&pool), 1)

		// The new thread does the work, as the other one is still busy.
		@static count: int
		for _ in 0..<10 {
			thread.pool_add_task(&pool, context.allocator, counting_task, &count)
		}
		testing.expect(_t, wait_for_value(&count, 10), "the new thread does not work")

		intrinsics.atomic_store(&blocking.release, true)
		thread.pool_finish(&pool)
		testing.expect_value(_t, thread.pool_num_done(&pool), THREADS + 10)
		testing.expect_value(_t, thread.pool_num_outstanding(&pool), 0)
	}

	@(test)
	pool_stop_all_tasks_failure_test :: proc(_t: ^testing.T) {
		THREADS :: 3

		@static pool: thread.Pool
		if !testing.expect(_t, thread.pool_init(&pool, runtime.heap_allocator(), THREADS), "pool_init failed") {
			return
		}
		defer thread.pool_destroy(&pool)
		thread.pool_start(&pool)

		@static blocking: Blocking_Tasks
		for i in 0..<THREADS {
			thread.pool_add_task(&pool, context.allocator, blocking_task, &blocking, i)
		}
		testing.expect(_t, wait_for_value(&blocking.running, THREADS), "the tasks did not start")

		// Enough for one new thread out of three.
		one_thread := Limited_Allocator{backing = runtime.heap_allocator(), allowed = 1, denied = max(int)}
		{
			context.allocator = limited_allocator(&one_thread)
			testing.expect(_t, !thread.pool_stop_all_tasks(&pool), "stopped all tasks without new threads")
		}
		testing.expect_value(_t, thread.pool_num_in_processing(&pool), THREADS - 1)
		testing.expect_value(_t, thread.pool_num_done(&pool), 1)

		context.allocator = runtime.heap_allocator()
		testing.expect(_t, thread.pool_stop_all_tasks(&pool), "a task was left running")
		testing.expect_value(_t, thread.pool_num_in_processing(&pool), 0)
		testing.expect_value(_t, thread.pool_num_done(&pool), THREADS)

		// All of the new threads work.
		@static again: Blocking_Tasks
		for i in 0..<THREADS {
			thread.pool_add_task(&pool, context.allocator, blocking_task, &again, i)
		}
		testing.expect(_t, wait_for_value(&again.running, THREADS), "the new threads do not work")
		intrinsics.atomic_store(&blocking.release, true)
		intrinsics.atomic_store(&again.release, true)
		thread.pool_finish(&pool)
		testing.expect_value(_t, thread.pool_num_done(&pool), 2*THREADS)
	}
}
