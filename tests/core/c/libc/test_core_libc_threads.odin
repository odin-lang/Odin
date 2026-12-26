#+build linux
package test_core_libc

import "base:intrinsics"
import "core:c/libc"
import "core:testing"
import "core:time"

// From core:time, which reads the clock without libc: on 32-bit, libc's `timespec_get` needs glibc 2.34
@(private="file")
deadline :: proc "contextless" (ms: i64) -> libc.timespec {
	ns := time.to_unix_nanoseconds(time.now()) + ms*1_000_000
	return {tv_sec = libc.time_t(ns / 1_000_000_000), tv_nsec = libc.long(ns % 1_000_000_000)}
}

@(test)
test_thrd_join :: proc(t: ^testing.T) {
	returns :: proc "c" (arg: rawptr) -> libc.int {
		return (^libc.int)(arg)^
	}
	exits :: proc "c" (arg: rawptr) -> libc.int {
		libc.thrd_exit((^libc.int)(arg)^)
	}
	for start in ([?]libc.thrd_start_t{returns, exits}) {
		for value in ([?]libc.int{0, 42, -7}) {
			value := value
			thr: libc.thrd_t
			if !testing.expect_value(t, libc.thrd_create(&thr, start, &value), libc.thrd_success) {
				return
			}
			res: libc.int = 99
			testing.expect_value(t, libc.thrd_join(thr, &res), libc.thrd_success)
			testing.expect_value(t, res, value)
		}
	}
}

@(test)
test_thrd_current :: proc(t: ^testing.T) {
	current :: proc "c" (arg: rawptr) -> libc.int {
		(^libc.thrd_t)(arg)^ = libc.thrd_current()
		return 0
	}
	thr, inside: libc.thrd_t
	if !testing.expect_value(t, libc.thrd_create(&thr, current, &inside), libc.thrd_success) {
		return
	}
	libc.thrd_join(thr, nil)
	testing.expect(t, libc.thrd_equal(thr, inside) != 0)
	testing.expect(t, libc.thrd_equal(thr, libc.thrd_current()) == 0)
}

@(test)
test_thrd_detach :: proc(t: ^testing.T) {
	done :: proc "c" (arg: rawptr) -> libc.int {
		intrinsics.atomic_store((^bool)(arg), true)
		return 0
	}
	finished: bool
	thr: libc.thrd_t
	if !testing.expect_value(t, libc.thrd_create(&thr, done, &finished), libc.thrd_success) {
		return
	}
	testing.expect_value(t, libc.thrd_detach(thr), libc.thrd_success)
	for !intrinsics.atomic_load(&finished) {
		libc.thrd_yield()
	}
}

@(test)
test_thrd_sleep :: proc(t: ^testing.T) {
	ts := libc.timespec{tv_nsec = 1_000_000}
	testing.expect_value(t, libc.thrd_sleep(&ts, nil), 0)
}

@(test)
test_mtx :: proc(t: ^testing.T) {
	Shared :: struct {
		mtx:   libc.mtx_t,
		count: int,
	}
	add :: proc "c" (arg: rawptr) -> libc.int {
		s := (^Shared)(arg)
		for _ in 0..<1000 {
			libc.mtx_lock(&s.mtx)
			s.count += 1
			libc.mtx_unlock(&s.mtx)
		}
		return 0
	}
	s: Shared
	testing.expect_value(t, libc.mtx_init(&s.mtx, libc.mtx_plain), libc.thrd_success)
	defer libc.mtx_destroy(&s.mtx)

	thrs: [4]libc.thrd_t
	for &thr in thrs {
		if !testing.expect_value(t, libc.thrd_create(&thr, add, &s), libc.thrd_success) {
			return
		}
	}
	for thr in thrs {
		libc.thrd_join(thr, nil)
	}
	testing.expect_value(t, s.count, 4000)

	testing.expect_value(t, libc.mtx_lock(&s.mtx), libc.thrd_success)
	testing.expect_value(t, libc.mtx_trylock(&s.mtx), libc.thrd_busy)
	testing.expect_value(t, libc.mtx_unlock(&s.mtx), libc.thrd_success)
}

@(test)
test_mtx_recursive :: proc(t: ^testing.T) {
	mtx: libc.mtx_t
	testing.expect_value(t, libc.mtx_init(&mtx, libc.mtx_plain | libc.mtx_recursive), libc.thrd_success)
	defer libc.mtx_destroy(&mtx)

	testing.expect_value(t, libc.mtx_lock(&mtx), libc.thrd_success)
	testing.expect_value(t, libc.mtx_trylock(&mtx), libc.thrd_success)
	testing.expect_value(t, libc.mtx_unlock(&mtx), libc.thrd_success)
	testing.expect_value(t, libc.mtx_unlock(&mtx), libc.thrd_success)
}

@(test)
test_mtx_timedlock :: proc(t: ^testing.T) {
	lock :: proc "c" (arg: rawptr) -> libc.int {
		mtx := (^libc.mtx_t)(arg)
		ts  := deadline(10)
		res := libc.mtx_timedlock(mtx, &ts)
		if res == libc.thrd_success {
			libc.mtx_unlock(mtx)
		}
		return res
	}
	mtx: libc.mtx_t
	testing.expect_value(t, libc.mtx_init(&mtx, libc.mtx_timed), libc.thrd_success)
	defer libc.mtx_destroy(&mtx)

	for held in ([?]bool{true, false}) {
		if held {
			libc.mtx_lock(&mtx)
		}
		thr: libc.thrd_t
		if !testing.expect_value(t, libc.thrd_create(&thr, lock, &mtx), libc.thrd_success) {
			return
		}
		res: libc.int
		libc.thrd_join(thr, &res)
		testing.expect_value(t, res, libc.thrd_timedout if held else libc.thrd_success)
		if held {
			libc.mtx_unlock(&mtx)
		}
	}
}

@(test)
test_cnd :: proc(t: ^testing.T) {
	Shared :: struct {
		mtx:   libc.mtx_t,
		cnd:   libc.cnd_t,
		ready: bool,
		woken: int,
	}
	wait :: proc "c" (arg: rawptr) -> libc.int {
		s := (^Shared)(arg)
		libc.mtx_lock(&s.mtx)
		for !s.ready {
			libc.cnd_wait(&s.cnd, &s.mtx)
		}
		s.woken += 1
		libc.mtx_unlock(&s.mtx)
		return 0
	}
	s: Shared
	testing.expect_value(t, libc.mtx_init(&s.mtx, libc.mtx_plain), libc.thrd_success)
	defer libc.mtx_destroy(&s.mtx)
	testing.expect_value(t, libc.cnd_init(&s.cnd), libc.thrd_success)
	defer libc.cnd_destroy(&s.cnd)

	// Nothing signals, so the wait times out; a wait can also wake for nothing
	libc.mtx_lock(&s.mtx)
	ts  := deadline(10)
	res := libc.cnd_timedwait(&s.cnd, &s.mtx, &ts)
	for res == libc.thrd_success {
		res = libc.cnd_timedwait(&s.cnd, &s.mtx, &ts)
	}
	testing.expect_value(t, res, libc.thrd_timedout)
	libc.mtx_unlock(&s.mtx)

	// One waiter for a signal, three for a broadcast
	for broadcast in ([?]bool{false, true}) {
		s.ready = false
		s.woken = 0
		thrs: [3]libc.thrd_t
		n := 3 if broadcast else 1
		for &thr in thrs[:n] {
			if !testing.expect_value(t, libc.thrd_create(&thr, wait, &s), libc.thrd_success) {
				return
			}
		}
		libc.mtx_lock(&s.mtx)
		s.ready = true
		libc.mtx_unlock(&s.mtx)
		testing.expect_value(t, libc.cnd_broadcast(&s.cnd) if broadcast else libc.cnd_signal(&s.cnd), libc.thrd_success)
		for thr in thrs[:n] {
			libc.thrd_join(thr, nil)
		}
		testing.expect_value(t, s.woken, n)
	}
}

@(test)
test_tss :: proc(t: ^testing.T) {
	Shared :: struct {
		key:   libc.tss_t,
		freed: int,
	}
	set :: proc "c" (arg: rawptr) -> libc.int {
		s := (^Shared)(arg)
		if libc.tss_set(s.key, &s.freed) != libc.thrd_success {
			return 0
		}
		return 1 if libc.tss_get(s.key) == rawptr(&s.freed) else 0
	}
	// The thread's value is the counter
	free_value :: proc "c" (value: rawptr) {
		(^int)(value)^ += 1
	}
	s: Shared
	testing.expect_value(t, libc.tss_create(&s.key, free_value), libc.thrd_success)
	defer libc.tss_delete(s.key)

	thr: libc.thrd_t
	if !testing.expect_value(t, libc.thrd_create(&thr, set, &s), libc.thrd_success) {
		return
	}
	res: libc.int
	libc.thrd_join(thr, &res)
	testing.expect_value(t, res, 1)
	testing.expect_value(t, s.freed, 1)
	testing.expect(t, libc.tss_get(s.key) == nil)
}

@(private="file") once:       libc.once_flag
@(private="file") once_calls: int

@(test)
test_call_once :: proc(t: ^testing.T) {
	call :: proc "c" (_: rawptr) -> libc.int {
		libc.call_once(&once, proc "c" () { once_calls += 1 })
		return 0
	}
	thrs: [4]libc.thrd_t
	for &thr in thrs {
		if !testing.expect_value(t, libc.thrd_create(&thr, call, nil), libc.thrd_success) {
			return
		}
	}
	for thr in thrs {
		libc.thrd_join(thr, nil)
	}
	testing.expect_value(t, once_calls, 1)
}
