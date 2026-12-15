package test_core_thread

import "base:intrinsics"
import "base:runtime"
import "core:testing"
import "core:thread"

@(test)
poly_data_test :: proc(_t: ^testing.T) {
	MAX :: size_of(rawptr) * thread.MAX_USER_ARGUMENTS

	@static poly_data_test_t: ^testing.T
	poly_data_test_t = _t

	b: [MAX]byte = 8
	t1 := thread.create_and_start_with_poly_data(b, proc(b: [MAX]byte) {
		b_expect: [MAX]byte = 8
		testing.expect(poly_data_test_t, b == b_expect, "thread poly data not correct")
	})
	defer free(t1)

	b1: [3]uintptr = 1
	b2: [MAX / 2]byte = 3
	t2 := thread.create_and_start_with_poly_data2(b1, b2, proc(b: [3]uintptr, b2: [MAX / 2]byte) {
		b_expect: [3]uintptr = 1
		b2_expect: [MAX / 2]byte = 3
		testing.expect(poly_data_test_t, b == b_expect,   "thread poly data not correct")
		testing.expect(poly_data_test_t, b2 == b2_expect, "thread poly data not correct")
	})
	defer free(t2)

	t3 := thread.create_and_start_with_poly_data3(b1, b2, uintptr(333), proc(b: [3]uintptr, b2: [MAX / 2]byte, b3: uintptr) {
		b_expect: [3]uintptr = 1
		b2_expect: [MAX / 2]byte = 3

		testing.expect(poly_data_test_t, b == b_expect,   "thread poly data not correct")
		testing.expect(poly_data_test_t, b2 == b2_expect, "thread poly data not correct")
		testing.expect(poly_data_test_t, b3 == 333,       "thread poly data not correct")
	})
	defer free(t3)

	t4 := thread.create_and_start_with_poly_data4(uintptr(111), b1, uintptr(333), u8(5), proc(n: uintptr, b: [3]uintptr, n2: uintptr, n4: u8) {
		b_expect: [3]uintptr = 1

		testing.expect(poly_data_test_t, n == 111,        "thread poly data not correct")
		testing.expect(poly_data_test_t, b == b_expect,   "thread poly data not correct")
		testing.expect(poly_data_test_t, n2 == 333,       "thread poly data not correct")
		testing.expect(poly_data_test_t, n4 == 5,         "thread poly data not correct")
	})
	defer free(t4)

	thread.join_multiple(t1, t2, t3, t4)
}

@(test)
name_test :: proc(_t: ^testing.T) {
	@static name_test_t: ^testing.T
	@static main_wait := true
	@static child_wait := true
	name_test_t = _t

	t := thread.create_and_start(name = "test_name", fn = proc() {
		intrinsics.atomic_store(&main_wait, false)

		for intrinsics.atomic_load(&child_wait) {}

		n, err  := thread.get_name()
		defer if err != nil {
			delete(n)
		}
		testing.expect(name_test_t, err == nil, "thread name allocation failed")
		testing.expectf(name_test_t, n == "test_name","thread name on self did not match : got %v", n)

	})
	defer free(t)

	for intrinsics.atomic_load(&main_wait) {}

	n, err := thread.get_name(t)
	defer if err != nil {
		delete(n)
	}
	testing.expect(name_test_t, err == nil, "thread name allocation failed")
	testing.expectf(name_test_t, n == "test_name","thread name on main did not match : got %v", n)

	intrinsics.atomic_store(&child_wait, false)

	thread.join(t)
}

@(test)
join_and_destroy_unstarted_test :: proc(_t: ^testing.T) {
	ran1: bool
	t1 := thread.create(proc(t: ^thread.Thread) {
		intrinsics.atomic_store((^bool)(t.data), true)
	})
	if !testing.expect(_t, t1 != nil, "thread creation failed") {
		return
	}
	t1.data = &ran1

	thread.join(t1)
	testing.expect(_t, intrinsics.atomic_load(&ran1), "join did not start and run unstarted thread")
	testing.expect(_t, thread.is_done(t1), "joined thread not marked done")
	thread.join(t1)
	thread.destroy(t1)

	ran2: bool
	t2 := thread.create(proc(t: ^thread.Thread) {
		intrinsics.atomic_store((^bool)(t.data), true)
	})
	if !testing.expect(_t, t2 != nil, "thread creation failed") {
		return
	}
	t2.data = &ran2

	thread.destroy(t2)
	testing.expect(_t, intrinsics.atomic_load(&ran2), "destroy did not start and run unstarted thread")

	thread.destroy(nil)
}

@(test)
join_multiple_unstarted_and_rejoin_test :: proc(_t: ^testing.T) {
	count: int
	worker :: proc(t: ^thread.Thread) {
		intrinsics.atomic_add((^int)(t.data), 1)
	}

	t1 := thread.create(worker)
	t2 := thread.create(worker)
	t3 := thread.create(worker)
	if !testing.expect(_t, t1 != nil && t2 != nil && t3 != nil, "thread creation failed") {
		thread.destroy(t1)
		thread.destroy(t2)
		thread.destroy(t3)
		return
	}
	t1.data = &count
	t2.data = &count
	t3.data = &count

	thread.start(t1)
	thread.join_multiple(t1, t2, t3)
	testing.expect_value(_t, intrinsics.atomic_load(&count), 3)

	thread.join_multiple(t1, t2, t3)
	thread.join_multiple(t1, t1)
	thread.join_multiple()

	thread.destroy(t1)
	thread.destroy(t2)
	thread.destroy(t3)
}

@(test)
join_self_test :: proc(_t: ^testing.T) {
	ran: bool
	t := thread.create(proc(t: ^thread.Thread) {
		thread.join(t)
		intrinsics.atomic_store((^bool)(t.data), true)
	})
	if !testing.expect(_t, t != nil, "thread creation failed") {
		return
	}
	t.data = &ran

	thread.start(t)
	thread.join(t)
	thread.destroy(t)
	testing.expect(_t, intrinsics.atomic_load(&ran), "self-join thread did not finish")
}

@(test)
set_name_refusing_allocator_test :: proc(_t: ^testing.T) {
	ran_short: bool
	t1 := thread.create(proc(t: ^thread.Thread) {
		intrinsics.atomic_store((^bool)(t.data), true)
	}, name = "named")
	if !testing.expect(_t, t1 != nil, "thread creation failed") {
		return
	}
	t1.data = &ran_short
	t1.init_context = runtime.Context{allocator = runtime.nil_allocator()}
	thread.start(t1)
	thread.join(t1)
	thread.destroy(t1)
	testing.expect(_t, intrinsics.atomic_load(&ran_short), "short-named thread with nil allocator did not finish")

	long_name_bytes: [300]u8
	for &b in long_name_bytes {
		b = 'a'
	}
	ran_long: bool
	t2 := thread.create(proc(t: ^thread.Thread) {
		intrinsics.atomic_store((^bool)(t.data), true)
	}, name = string(long_name_bytes[:]))
	if !testing.expect(_t, t2 != nil, "thread creation failed") {
		return
	}
	t2.data = &ran_long
	t2.init_context = runtime.Context{allocator = runtime.nil_allocator()}
	thread.start(t2)
	thread.join(t2)
	thread.destroy(t2)
	testing.expect(_t, intrinsics.atomic_load(&ran_long), "long-named thread with nil allocator did not finish")
}

@(test)
pool_destroy_unstarted_test :: proc(_t: ^testing.T) {
	pool: thread.Pool
	thread.pool_init(&pool, context.allocator, 2)
	thread.pool_join(&pool)
	thread.pool_destroy(&pool)
}
