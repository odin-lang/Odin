package thread

/*
	thread.Pool
	Copyright 2022 eisbehr
	Made available under Odin's license.
*/

import "base:intrinsics"
import "core:sync"
import "core:mem"
import "core:container/queue"

Task_Proc :: #type proc(task: Task)

Task :: struct {
	procedure:  Task_Proc,
	data:       rawptr,
	user_index: int,
	allocator:  mem.Allocator,
}

Thread_Init_Proc :: #type proc(thread: ^Thread, user_data: rawptr)
Thread_Fini_Proc :: #type proc(thread: ^Thread, user_data: rawptr)

// Do not access the pool's members directly while the pool threads are running,
// since they use different kinds of locking and mutual exclusion devices.
// Careless access can and will lead to nasty bugs. Once initialized, the
// pool's memory address is not allowed to change until it is destroyed.
Pool :: struct {
	allocator:     mem.Allocator,
	mutex:         sync.Mutex,
	sem_available: sync.Sema,

	// the following values are atomic
	num_waiting:       int,
	num_in_processing: int,
	num_outstanding:   int, // num_waiting + num_in_processing
	num_done:          int,
	// end of atomics

	// called once per thread at startup
	thread_init_proc: Thread_Init_Proc,
	thread_init_data: rawptr,
	// called once per thread at shutdown
	thread_fini_proc: Thread_Fini_Proc,
	thread_fini_data: rawptr,

	is_running: bool,

	threads: []^Thread,


	tasks:      queue.Queue(Task),
	tasks_done: [dynamic]Task,
}

Pool_Thread_Data :: struct {
	pool:      ^Pool,
	task:      Task,
	abandoned: bool,
}

@(private="file")
pool_thread_runner :: proc(t: ^Thread) {
	data := cast(^Pool_Thread_Data)t.data
	pool := data.pool

	if pool.thread_init_proc != nil {
		pool.thread_init_proc(t, pool.thread_init_data)
	}

	for intrinsics.atomic_load(&pool.is_running) {
		sync.wait(&pool.sem_available)

		if task, ok := pool_pop_waiting(pool); ok {
			data.task = task
			{
				context.allocator = task.allocator
				task.procedure(task)
			}
			sync.guard(&pool.mutex)
			if data.abandoned {
				return
			}
			pool_task_done(pool, task)
			data.task = {}
		}
	}

	if pool.thread_fini_proc != nil {
		pool.thread_fini_proc(t, pool.thread_fini_data)
	}

	sync.post(&pool.sem_available, 1)
}

@(private="file")
pool_create_thread :: proc(pool: ^Pool, user_index: int) -> ^Thread {
	data, err := new(Pool_Thread_Data, pool.allocator)
	if err != nil {
		return nil
	}
	data.pool = pool

	t := create(pool_thread_runner)
	if t == nil {
		free(data, pool.allocator)
		return nil
	}
	t.user_index = user_index
	t.data = data
	return t
}

// Once initialized, the pool's memory address is not allowed to change until
// it is destroyed.
//
// The thread pool requires an allocator which it either owns, or which is thread safe.
//
// Returns false if an allocation failed or a thread could not be created. In
// that case everything is cleaned up again, and the pool is left zeroed.
pool_init :: proc(
	pool: ^Pool,
	allocator: mem.Allocator,
	thread_count: int,
	init_proc: Thread_Init_Proc = nil,
	init_data: rawptr = nil,
	fini_proc: Thread_Init_Proc = nil,
	fini_data: rawptr = nil,
) -> (ok: bool) {
	context.allocator = allocator
	pool.allocator = allocator
	defer if !ok {
		pool_destroy(pool)
	}

	err: mem.Allocator_Error
	if err = queue.init(&pool.tasks); err != nil {
		return false
	}
	if pool.tasks_done, err = make([dynamic]Task); err != nil {
		return false
	}
	if pool.threads, err = make([]^Thread, max(thread_count, 1)); err != nil {
		return false
	}

	for &t, i in pool.threads {
		t = pool_create_thread(pool, i)
		if t == nil {
			return false
		}
	}

	// Set these last: destroying a thread that was never started runs it once,
	// and after a failure that must not call the user's procedures.
	pool.thread_init_proc = init_proc
	pool.thread_fini_proc = fini_proc
	pool.thread_init_data = init_data
	pool.thread_fini_data = fini_data

	pool.is_running = true
	return true
}

@(synchronizes=.Acquire)
pool_destroy :: proc(pool: ^Pool) {
	for t in pool.threads {
		if t == nil {
			// Only when `pool_init` failed part of the way.
			break
		}
		data := cast(^Pool_Thread_Data)t.data
		destroy(t)
		free(data, pool.allocator)
	}

	queue.destroy(&pool.tasks)
	delete(pool.tasks_done)
	delete(pool.threads, pool.allocator)
	pool^ = {}
}

@(synchronizes=.Release)
pool_start :: proc(pool: ^Pool) {
	for t in pool.threads {
		start(t)
	}
}

// Finish tasks that have already started processing, then shut down all pool
// threads. Might leave over waiting tasks, any memory allocated for the
// user data of those tasks will not be freed.
@(synchronizes=.Acquire)
pool_join :: proc(pool: ^Pool) {
	intrinsics.atomic_store(&pool.is_running, false)
	sync.post(&pool.sem_available, len(pool.threads))

	yield()

	unstarted_count: int
	for t in pool.threads {
		flags := intrinsics.atomic_load(&t.flags)
		if .Started not_in flags {
			unstarted_count += 1
		}
	}

	// most likely the user forgot to call `pool_start`
	// exit here, so we don't hang forever
	if len(pool.threads) == unstarted_count {
		return
	}

	started_count: int
	for started_count < len(pool.threads) {
		started_count = 0
		for t in pool.threads {
			flags := intrinsics.atomic_load(&t.flags)
			if .Started in flags {
				started_count += 1
				if .Joined not_in flags {
					join(t)
				}
			}
		}
	}
}

// Add a task to the thread pool.
//
// Tasks can be added from any thread, not just the thread that created
// the thread pool. You can even add tasks from inside other tasks.
//
// Each task also needs an allocator which it either owns, or which is thread
// safe.
//
// Completed tasks remain in the pool until removed with `pool_pop_done`.
// When reusing the pool, call it once for every task added.
@(synchronizes=.Release)
pool_add_task :: proc(pool: ^Pool, allocator: mem.Allocator, procedure: Task_Proc, data: rawptr, user_index: int = 0) {
	sync.guard(&pool.mutex)

	queue.push_back(&pool.tasks, Task{
		procedure  = procedure,
		data       = data,
		user_index = user_index,
		allocator  = allocator,
	})
	intrinsics.atomic_add(&pool.num_waiting, 1)
	intrinsics.atomic_add(&pool.num_outstanding, 1)
	sync.post(&pool.sem_available, 1)
}

// Forcibly stop a running task by its user index.
//
// This will terminate the underlying thread. Ideally, you should use some
// means of communication to stop a task, as thread termination may leave
// resources unclaimed.
//
// The thread will be restarted to accept new tasks. If no new thread can be
// created for that, the task is left running, and it can be stopped later.
//
// Returns true if the task was found and terminated.
pool_stop_task :: proc(pool: ^Pool, user_index: int, exit_code: int = 1) -> bool {
	sync.guard(&pool.mutex)

	for t, i in pool.threads {
		data := cast(^Pool_Thread_Data)t.data
		if data.task.user_index == user_index && data.task.procedure != nil {
			return pool_abandon_thread(pool, i, exit_code)
		}
	}

	return false
}

// Forcibly stop all running tasks.
//
// The same notes from `pool_stop_task` apply here.
//
// Returns true if no task was left running.
pool_stop_all_tasks :: proc(pool: ^Pool, exit_code: int = 1) -> (all_stopped: bool) {
	sync.guard(&pool.mutex)

	all_stopped = true

	for t, i in pool.threads {
		data := cast(^Pool_Thread_Data)t.data
		if data.task.procedure != nil {
			if !pool_abandon_thread(pool, i, exit_code) {
				all_stopped = false
			}
		}
	}
	return
}

@(private="file")
pool_abandon_thread :: proc(pool: ^Pool, index: int, exit_code: int) -> bool {
	t := pool.threads[index]
	data := cast(^Pool_Thread_Data)t.data

	// Create this first, so that the pool never loses a thread.
	replacement := pool_create_thread(pool, t.user_index)
	if replacement == nil {
		return false
	}

	terminate(t, exit_code)
	pool_task_done(pool, data.task)

	// Leaked on purpose: the cancelled thread may still be running (the BSDs
	// and Darwin only cancel at a cancellation point), so its `Thread` can't
	// be freed here, and joining it would block the pool.
	data.abandoned = true

	pool.threads[index] = replacement
	start(replacement)
	return true
}

@(private="file")
pool_task_done :: proc(pool: ^Pool, task: Task) {
	append(&pool.tasks_done, task)
	intrinsics.atomic_add(&pool.num_done, 1)
	intrinsics.atomic_sub(&pool.num_outstanding, 1)
	intrinsics.atomic_sub(&pool.num_in_processing, 1)
}

// Force the pool to stop all of its threads and put it into a state where
// it will no longer run any more tasks.
//
// The pool must still be destroyed after this.
pool_shutdown :: proc(pool: ^Pool, exit_code: int = 1) {
	intrinsics.atomic_store(&pool.is_running, false)
	sync.guard(&pool.mutex)

	for t in pool.threads {
		terminate(t, exit_code)

		data := cast(^Pool_Thread_Data)t.data
		if data.task.procedure != nil {
			append(&pool.tasks_done, data.task)
			intrinsics.atomic_add(&pool.num_done, 1)
			intrinsics.atomic_sub(&pool.num_outstanding, 1)
			intrinsics.atomic_sub(&pool.num_in_processing, 1)
		}
	}
}

// Number of tasks waiting to be processed. Only informational, mostly for
// debugging. Don't rely on this value being consistent with other num_*
// values.
pool_num_waiting :: #force_inline proc(pool: ^Pool) -> int {
	return intrinsics.atomic_load(&pool.num_waiting)
}

// Number of tasks currently being processed. Only informational, mostly for
// debugging. Don't rely on this value being consistent with other num_*
// values.
pool_num_in_processing :: #force_inline proc(pool: ^Pool) -> int {
	return intrinsics.atomic_load(&pool.num_in_processing)
}

// Outstanding tasks are all tasks that are not done, that is, tasks that are
// waiting, as well as tasks that are currently being processed. Only
// informational, mostly for debugging. Don't rely on this value being
// consistent with other num_* values.
pool_num_outstanding :: #force_inline proc(pool: ^Pool) -> int {
	return intrinsics.atomic_load(&pool.num_outstanding)
}

// Number of tasks which are done processing. Only informational, mostly for
// debugging. Don't rely on this value being consistent with other num_*
// values.
pool_num_done :: #force_inline proc(pool: ^Pool) -> int {
	return intrinsics.atomic_load(&pool.num_done)
}

// If tasks are only being added from one thread, and this procedure is being
// called from that same thread, it will reliably tell if the thread pool is
// empty or not. Empty in this case means there are no tasks waiting, being
// processed, or _done_.
pool_is_empty :: #force_inline proc(pool: ^Pool) -> bool {
	return pool_num_outstanding(pool) == 0 && pool_num_done(pool) == 0
}

// Mostly for internal use.
@(synchronizes=.Acquire)
pool_pop_waiting :: proc(pool: ^Pool) -> (task: Task, got_task: bool) {
	sync.guard(&pool.mutex)

	if queue.len(pool.tasks) != 0 {
		intrinsics.atomic_sub(&pool.num_waiting, 1)
		intrinsics.atomic_add(&pool.num_in_processing, 1)
		task = queue.pop_front(&pool.tasks)
		got_task = true
	}

	return
}

// Remove and return the next completed task, if one is available.
//
// The caller is responsible for processing the result and releasing any
// resources associated with the task.
@(synchronizes=.Acquire)
pool_pop_done :: proc(pool: ^Pool) -> (task: Task, got_task: bool) {
	sync.guard(&pool.mutex)

	if len(pool.tasks_done) != 0 {
		task = pop_front(&pool.tasks_done)
		got_task = true
		intrinsics.atomic_sub(&pool.num_done, 1)
	}

	return
}

// Mostly for internal use.
@(synchronizes=.Release)
pool_do_work :: proc(pool: ^Pool, task: Task) {
	{
		context.allocator = task.allocator
		task.procedure(task)
	}

	sync.guard(&pool.mutex)
	pool_task_done(pool, task)
}

// Process the rest of the tasks, also use this thread for processing, then join
// all the pool threads.
//
// Completed tasks are not removed. Retrieve each one with `pool_pop_done`.
// The pool cannot be restarted after this procedure returns.
@(synchronizes=.Acquire)
pool_finish :: proc(pool: ^Pool) {
	for task in pool_pop_waiting(pool) {
		pool_do_work(pool, task)
	}
	pool_join(pool)
}
