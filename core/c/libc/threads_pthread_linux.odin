package libc

// 7.26 Threads, over pthreads, for a glibc floor below 2.28, or below 2.34 on 32-bit

when C11_THREADS_OVER_PTHREADS {
	foreign import pthread {
		"system:c",
		"system:pthread",
	}

	@(private="file") EINTR     :: 4
	@(private="file") EAGAIN    :: 11
	@(private="file") ENOMEM    :: 12
	@(private="file") EBUSY     :: 16
	@(private="file") ETIMEDOUT :: 110

	@(private="file") PTHREAD_MUTEX_RECURSIVE :: 1

	// NOTE(bill): glibc's is 8 bytes on arm64, and `pthread_mutexattr_init` clears all of it
	@(private="file") pthread_mutexattr_t :: struct { _: [2]u32 }

	// The `struct timespec` of glibc's plain functions: two `long`s, where libc's `timespec` has a 64-bit `tv_sec` on 32-bit systems too
	@(private="file") c_timespec :: struct { tv_sec, tv_nsec: long }

	// A time past what a 32-bit `long` holds, as a deadline far off, is the furthest it holds
	@(private="file")
	to_c_timespec :: proc "contextless" (ts: ^timespec) -> c_timespec {
		return {long(clamp(ts.tv_sec, time_t(min(long)), time_t(max(long)))), ts.tv_nsec}
	}

	// The pthreads functions with the C11 signatures
	@(default_calling_convention="c")
	foreign pthread {
		@(link_name="pthread_self")        thrd_current :: proc() -> thrd_t ---
		@(link_name="pthread_equal")       thrd_equal   :: proc(lhs, rhs: thrd_t) -> int ---
		@(link_name="pthread_getspecific") tss_get      :: proc(key: tss_t) -> rawptr ---
	}

	@(default_calling_convention="c", private="file")
	foreign pthread {
		pthread_once              :: proc(flag: ^once_flag, func: proc "c" ()) -> int ---

		pthread_cond_broadcast    :: proc(cond: ^cnd_t) -> int ---
		pthread_cond_destroy      :: proc(cond: ^cnd_t) -> int ---
		pthread_cond_init         :: proc(cond: ^cnd_t, attr: rawptr) -> int ---
		pthread_cond_signal       :: proc(cond: ^cnd_t) -> int ---
		pthread_cond_timedwait    :: proc(cond: ^cnd_t, mtx: ^mtx_t, ts: ^c_timespec) -> int ---
		pthread_cond_wait         :: proc(cond: ^cnd_t, mtx: ^mtx_t) -> int ---

		pthread_mutexattr_destroy :: proc(attr: ^pthread_mutexattr_t) -> int ---
		pthread_mutexattr_init    :: proc(attr: ^pthread_mutexattr_t) -> int ---
		pthread_mutexattr_settype :: proc(attr: ^pthread_mutexattr_t, type: int) -> int ---
		pthread_mutex_destroy     :: proc(mtx: ^mtx_t) -> int ---
		pthread_mutex_init        :: proc(mtx: ^mtx_t, attr: ^pthread_mutexattr_t) -> int ---
		pthread_mutex_lock        :: proc(mtx: ^mtx_t) -> int ---
		pthread_mutex_timedlock   :: proc(mtx: ^mtx_t, ts: ^c_timespec) -> int ---
		pthread_mutex_trylock     :: proc(mtx: ^mtx_t) -> int ---
		pthread_mutex_unlock      :: proc(mtx: ^mtx_t) -> int ---

		pthread_create            :: proc(thr: ^thrd_t, attr: rawptr, func: proc "c" (rawptr) -> rawptr, arg: rawptr) -> int ---
		pthread_detach            :: proc(thr: thrd_t) -> int ---
		pthread_exit              :: proc(res: rawptr) -> ! ---
		pthread_join              :: proc(thr: thrd_t, res: ^rawptr) -> int ---
		nanosleep                 :: proc(duration, remaining: ^c_timespec) -> int ---
		sched_yield               :: proc() -> int ---

		pthread_key_create        :: proc(key: ^tss_t, dtor: tss_dtor_t) -> int ---
		pthread_key_delete        :: proc(key: tss_t) -> int ---
		pthread_setspecific       :: proc(key: tss_t, val: rawptr) -> int ---
	}

	// What C11 returns for a pthreads error
	@(private="file")
	thrd_result :: proc "contextless" (err: int) -> int {
		switch err {
		case 0:         return thrd_success
		case EBUSY:     return thrd_busy
		case ENOMEM:    return thrd_nomem
		case ETIMEDOUT: return thrd_timedout
		}
		return thrd_error
	}

	// 7.26.2 Initialization functions
	@(synchronizes=.Acquire)
	call_once :: proc "c" (flag: ^once_flag, func: proc "c" ()) {
		pthread_once(flag, func)
	}

	// 7.26.3 Condition variable functions
	cnd_broadcast :: proc "c" (cond: ^cnd_t) -> int                              { return thrd_result(pthread_cond_broadcast(cond)) }
	cnd_destroy   :: proc "c" (cond: ^cnd_t)                                     { pthread_cond_destroy(cond) }
	cnd_init      :: proc "c" (cond: ^cnd_t) -> int                              { return thrd_result(pthread_cond_init(cond, nil)) }
	cnd_signal    :: proc "c" (cond: ^cnd_t) -> int                              { return thrd_result(pthread_cond_signal(cond)) }
	cnd_wait      :: proc "c" (cond: ^cnd_t, mtx: ^mtx_t) -> int                 { return thrd_result(pthread_cond_wait(cond, mtx)) }

	cnd_timedwait :: proc "c" (cond: ^cnd_t, mtx: ^mtx_t, ts: ^timespec) -> int {
		c_ts := to_c_timespec(ts)
		return thrd_result(pthread_cond_timedwait(cond, mtx, &c_ts))
	}

	// 7.26.4 Mutex functions
	mtx_destroy :: proc "c" (mtx: ^mtx_t) {
		pthread_mutex_destroy(mtx)
	}

	// Any mutex takes a timed lock
	mtx_init :: proc "c" (mtx: ^mtx_t, type: int) -> int {
		if type & mtx_recursive == 0 {
			return thrd_result(pthread_mutex_init(mtx, nil))
		}
		attr: pthread_mutexattr_t
		pthread_mutexattr_init(&attr)
		pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE)
		err := pthread_mutex_init(mtx, &attr)
		pthread_mutexattr_destroy(&attr)
		return thrd_result(err)
	}

	@(synchronizes=.Acquire)
	mtx_lock      :: proc "c" (mtx: ^mtx_t) -> int                { return thrd_result(pthread_mutex_lock(mtx)) }
	@(synchronizes=.Acquire)
	mtx_timedlock :: proc "c" (mtx: ^mtx_t, ts: ^timespec) -> int {
		c_ts := to_c_timespec(ts)
		return thrd_result(pthread_mutex_timedlock(mtx, &c_ts))
	}
	@(synchronizes=.Acquire)
	mtx_trylock   :: proc "c" (mtx: ^mtx_t) -> int                { return thrd_result(pthread_mutex_trylock(mtx)) }
	@(synchronizes=.Release)
	mtx_unlock    :: proc "c" (mtx: ^mtx_t) -> int                { return thrd_result(pthread_mutex_unlock(mtx)) }

	// 7.26.5 Thread functions
	@(private="file")
	Thrd_Start :: struct {
		func: thrd_start_t,
		arg:  rawptr,
	}

	// A pthreads thread returns a pointer, a C11 one an int
	@(private="file")
	thrd_start :: proc "c" (p: rawptr) -> rawptr {
		start := (^Thrd_Start)(p)^
		free(p)
		return rawptr(uintptr(start.func(start.arg)))
	}

	@(synchronizes=.Release)
	thrd_create :: proc "c" (thr: ^thrd_t, func: thrd_start_t, arg: rawptr) -> int {
		start := (^Thrd_Start)(malloc(size_of(Thrd_Start)))
		if start == nil {
			return thrd_nomem
		}
		start^ = {func, arg}
		err := pthread_create(thr, nil, thrd_start, start)
		if err != 0 {
			free(start)
		}
		return thrd_nomem if err == EAGAIN else thrd_result(err)
	}

	thrd_detach :: proc "c" (thr: thrd_t) -> int {
		return thrd_result(pthread_detach(thr))
	}

	thrd_exit :: proc "c" (res: int) -> ! {
		pthread_exit(rawptr(uintptr(res)))
	}

	@(synchronizes=.Acquire)
	thrd_join :: proc "c" (thr: thrd_t, res: ^int) -> int {
		p: rawptr
		if err := pthread_join(thr, &p); err != 0 {
			return thrd_result(err)
		}
		if res != nil {
			res^ = int(uintptr(p))
		}
		return thrd_success
	}

	thrd_sleep :: proc "c" (duration, remaining: ^timespec) -> int {
		c_duration, c_remaining := to_c_timespec(duration), c_timespec{}
		if nanosleep(&c_duration, &c_remaining) == 0 {
			return 0
		}
		if remaining != nil {
			remaining^ = {tv_sec = time_t(c_remaining.tv_sec), tv_nsec = c_remaining.tv_nsec}
		}
		return -1 if errno()^ == EINTR else -2
	}

	thrd_yield :: proc "c" () {
		sched_yield()
	}

	// 7.26.6 Thread-specific storage functions
	tss_create :: proc "c" (key: ^tss_t, dtor: tss_dtor_t) -> int { return thrd_result(pthread_key_create(key, dtor)) }
	tss_delete :: proc "c" (key: tss_t)                            { pthread_key_delete(key) }
	tss_set    :: proc "c" (key: tss_t, val: rawptr) -> int        { return thrd_result(pthread_setspecific(key, val)) }
}
