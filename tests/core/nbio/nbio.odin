package tests_nbio

import "core:container/pool"
import "core:log"
import "core:nbio"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

ev :: testing.expect_value
e  :: testing.expect

@(deferred_in=event_loop_guard_exit)
event_loop_guard :: proc(t: ^testing.T) -> bool {
	err := nbio.acquire_thread_event_loop()
	if err == nbio.General_Error.Unsupported || !nbio.FULLY_SUPPORTED {
		log.warn("nbio unsupported, skipping")
		return false
	}

	ev(t, err, nil)
	return true
}

event_loop_guard_exit :: proc(t: ^testing.T) {
	ev(t, nbio.run(), nil) // Could have some things to clean up from a `defer` in the test.
	nbio.release_thread_event_loop()
}

// Tests that all poly variants are correctly passing through arguments, and that
// all procs eventually get their callback called.
//
// This is important because the poly procs are only checked when they are called,
// So this will also catch any typos in their implementations.
@(test)
all_poly_work :: proc(tt: ^testing.T) {
	if event_loop_guard(tt) {
		testing.set_fail_timeout(tt, time.Minute)

		@static t: ^testing.T
		t = tt

		@static n: int
		n = 0
		NUM_TESTS :: 39

		UDP_SOCKET :: max(nbio.UDP_Socket)
		TCP_SOCKET :: max(nbio.TCP_Socket)

		tmp, terr := os.create_temp_file("", "tests_nbio_poly*", {.Non_Blocking})
		ev(t, terr, nil)
		defer {
			tmp_name := strings.clone(os.name(tmp), context.temp_allocator)
			os.close(tmp)
			if tmp_name != "" {
				os.remove(tmp_name)
			}
		}

		HANDLE, aerr := nbio.associate_handle(os.fd(tmp))
		ev(t, aerr, nil)

		_buf: [1]byte
		buf := _buf[:]

		one :: proc(op: ^nbio.Operation, one: int) {
			n += 1
			ev(t, one, 1)
		}

		two :: proc(op: ^nbio.Operation, one: int, two: int) {
			n += 1
			ev(t, one, 1)
			ev(t, two, 2)
		}

		three :: proc(op: ^nbio.Operation, one: int, two: int, three: int) {
			n += 1
			ev(t, one, 1)
			ev(t, two, 2)
			ev(t, three, 3)
		}

		nbio.accept_poly(TCP_SOCKET, 1, one)
		nbio.accept_poly2(TCP_SOCKET, 1, 2, two)
		nbio.accept_poly3(TCP_SOCKET, 1, 2, 3, three)

		nbio.close_poly(max(nbio.Handle), 1, one)
		nbio.close_poly2(max(nbio.Handle), 1, 2, two)
		nbio.close_poly3(max(nbio.Handle), 1, 2, 3, three)

		nbio.dial_poly({nbio.IP4_Address{127, 0, 0, 1}, 0}, 1, one)
		nbio.dial_poly2({nbio.IP4_Address{127, 0, 0, 1}, 0}, 1, 2, two)
		nbio.dial_poly3({nbio.IP4_Address{127, 0, 0, 1}, 0}, 1, 2, 3, three)

		nbio.recv_poly(TCP_SOCKET, {buf}, 1, one)
		nbio.recv_poly2(TCP_SOCKET, {buf}, 1, 2, two)
		nbio.recv_poly3(TCP_SOCKET, {buf}, 1, 2, 3, three)

		nbio.send_poly(TCP_SOCKET, {buf}, 1, one)
		nbio.send_poly2(TCP_SOCKET, {buf}, 1, 2, two)
		nbio.send_poly3(TCP_SOCKET, {buf}, 1, 2, 3, three)

		nbio.sendfile_poly(TCP_SOCKET, HANDLE, 1, one)
		nbio.sendfile_poly2(TCP_SOCKET, HANDLE, 1, 2, two)
		nbio.sendfile_poly3(TCP_SOCKET, HANDLE, 1, 2, 3, three)

		nbio.read_poly(HANDLE, 0, buf, 1, one)
		nbio.read_poly2(HANDLE, 0, buf, 1, 2, two)
		nbio.read_poly3(HANDLE, 0, buf, 1, 2, 3, three)

		nbio.write_poly(HANDLE, 0, buf, 1, one)
		nbio.write_poly2(HANDLE, 0, buf, 1, 2, two)
		nbio.write_poly3(HANDLE, 0, buf, 1, 2, 3, three)

		nbio.next_tick_poly(1, one)
		nbio.next_tick_poly2(1, 2, two)
		nbio.next_tick_poly3(1, 2, 3, three)

		nbio.timeout_poly(1, 1, one)
		nbio.timeout_poly2(1, 1, 2, two)
		nbio.timeout_poly3(1, 1, 2, 3, three)

		nbio.poll_poly(TCP_SOCKET, {.Receive}, 1, one)
		nbio.poll_poly2(TCP_SOCKET, {.Receive}, 1, 2, two)
		nbio.poll_poly3(TCP_SOCKET, {.Receive}, 1, 2, 3, three)

		nbio.open_poly("", 1, one)
		nbio.open_poly2("", 1, 2, two)
		nbio.open_poly3("", 1, 2, 3, three)

		nbio.stat_poly(HANDLE, 1, one)
		nbio.stat_poly2(HANDLE, 1, 2, two)
		nbio.stat_poly3(HANDLE, 1, 2, 3, three)

		ev(t, n, 0) // Test that no callbacks are ran before the loop is ticked.
		ev(t, nbio.run(), nil)
		ev(t, n, NUM_TESTS) // Test that all callbacks have ran.
	}
}

@(test)
two_ops_at_the_same_time :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		server, err := nbio.create_udp_socket(.IP4)
		ev(t, err, nil)
		defer nbio.close(server)

		berr := nbio.bind(server, {nbio.IP4_Loopback, 0})
		ev(t, berr, nil)
		ep, eperr := nbio.bound_endpoint(server)
		ev(t, eperr, nil)

		// Server.
		{
			nbio.poll_poly(server, {.Receive}, t, on_poll)

			on_poll :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.poll.result, nbio.Poll_Result.Ready)
				ev(t, op.poll.ready, nbio.Poll_Events{.Receive})
			}

			buf: [128]byte
			nbio.recv_poly(server, {buf[:]}, t, on_recv)

			on_recv :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.recv.err, nil)
			}
		}

		// Client.
		{
			sock, cerr := nbio.create_udp_socket(.IP4)
			ev(t, cerr, nil)

			// Make sure the server would block.
			nbio.timeout_poly3(time.Millisecond*10, t, sock, ep.port, on_timeout)

			on_timeout :: proc(op: ^nbio.Operation, t: ^testing.T, sock: nbio.UDP_Socket, port: int) {
				nbio.send_poly(sock, {transmute([]byte)string("Hiya")}, t, on_send, {nbio.IP4_Loopback, port})
			}

			on_send :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.send.err, nil)
				ev(t, op.send.sent, 4)

				// Do another send after a bit, some backends don't trigger both ops when one was enough to
				// use up the socket.
				nbio.timeout_poly3(time.Millisecond*10, t, op.send.socket.(nbio.UDP_Socket), op.send.endpoint.port, on_timeout2)
			}

			on_timeout2 :: proc(op: ^nbio.Operation, t: ^testing.T, sock: nbio.UDP_Socket, port: int) {
				nbio.send_poly(sock, {transmute([]byte)string("Hiya")}, t, on_send2, {nbio.IP4_Loopback, port})
			}

			on_send2 :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.send.err, nil)
				ev(t, op.send.sent, 4)

				nbio.close(op.send.socket.(nbio.UDP_Socket))
			}
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
timeout :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		start := time.now()

		nbio.timeout_poly2(time.Millisecond*20, t, start, on_timeout)

		on_timeout :: proc(op: ^nbio.Operation, t: ^testing.T, start: time.Time) {
			since := time.since(start)
			log.infof("timeout ran after: %v", since)
			testing.expect(t, since >= time.Millisecond*19) // A ms grace, for some reason it is sometimes ran after 19.8ms.
			if since < 20 {
				log.warnf("timeout ran after: %v", since)
			}
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
wake_up :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, time.Minute)
	if event_loop_guard(t) {
		for _ in 0..<2 {
			sock, _ := open_next_available_local_port(t)

			// Add an accept, with nobody dialling this should block the event loop forever.
			accept := nbio.accept(sock, proc(op: ^nbio.Operation) {
				log.error("shouldn't be called")
			})

			// Make sure the accept is in progress.
			ev(t, nbio.tick(timeout=0), nil)

			hit: bool
			thr := thread.create_and_start_with_poly_data2(nbio.current_thread_event_loop(), &hit, proc(l: ^nbio.Event_Loop, hit: ^bool) {
				sync.atomic_store(hit, true)
				nbio.wake_up(l)
			}, context)
			defer thread.destroy(thr)

			// A tick can return without progress; loop until the wake is observed.
			// A lost wake would block here forever and trip the fail timeout.
			for !sync.atomic_load(&hit) {
				ev(t, nbio.tick(), nil)
			}
			e(t, sync.atomic_load(&hit))
			thread.join(thr)

			nbio.remove(accept)
			nbio.close(sock)

			ev(t, nbio.run(), nil)
			ev(t, nbio.tick(timeout=0), nil)
		}
	}

	// Destroying an event loop while an unread wake_up is pending must not UAF the wake op.
	if event_loop_guard(t) {
		ev(t, nbio.tick(timeout=0), nil)
		nbio.wake_up(nbio.current_thread_event_loop())
	}
}

// Tests that if multiple accepts are queued, and a dial comes in which completes one of them,
// the rest are queued again properly.
@(test)
still_pending :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)
		defer nbio.close(sock)

		N :: 3

		State :: struct {
			accepted: int,
		}
		state: State

		on_accept :: proc(op: ^nbio.Operation, t: ^testing.T, state: ^State) {
			ev(t, op.accept.err, nil)
			state.accepted += 1
			nbio.close(op.accept.client)
		}

		on_dial :: proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.dial.err, nil)
			nbio.close(op.dial.socket)
		}

		for _ in 0..<N {
			nbio.accept_poly2(sock, t, &state, on_accept)
		}

		nbio.dial_poly(ep, t, on_dial)

		for state.accepted < 1 {
			ev(t, nbio.tick(), nil)
		}

		for _ in 0..<N-1 {
			nbio.dial_poly(ep, t, on_dial)
		}

		ev(t, nbio.run(), nil)
		ev(t, state.accepted, N)
 	}
 }

@(test)
exec_urgent :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, time.Minute)
	if event_loop_guard(t) {
		// 1. Same-thread exec_urgent enqueues onto l.queue (does not execute synchronously) and runs on tick.
		{
			@static ran: bool
			ran = false

			op := nbio.prep_next_tick(proc(_: ^nbio.Operation) {
				ran = true
			})
			e(t, nbio.exec_urgent(op))
			e(t, !ran)
			ev(t, nbio.tick(timeout=0), nil)
			e(t, ran)
		}

		// 2. Cross-thread exec_urgent wakes a blocked event loop and executes the pre-prepared op.
		{
			sock, _ := open_next_available_local_port(t)

			accept := nbio.accept(sock, proc(_: ^nbio.Operation) {
				log.error("shouldn't be called")
			})
			ev(t, nbio.tick(timeout=0), nil)

			@static ran: bool
			ran = false

			op := nbio.prep_next_tick(proc(_: ^nbio.Operation) {
				ran = true
			})

			thr := thread.create_and_start_with_poly_data(op, proc(op: ^nbio.Operation) {
				time.sleep(20 * time.Millisecond)
				nbio.exec_urgent(op)
			}, context)
			defer thread.destroy(thr)

			for !ran {
				ev(t, nbio.tick(), nil)
			}
			e(t, ran)

			nbio.remove(accept)
			nbio.close(sock)
			ev(t, nbio.run(), nil)
		}
	}
}

@(test)
backend_introspection :: proc(t: ^testing.T) {
	ev(t, nbio.backend(), nbio.Backend.None)
	if event_loop_guard(t) {
		b := nbio.backend()
		e(t, b != .None)
		ev(t, nbio.backend(nbio.current_thread_event_loop()), b)

		when ODIN_OS == .Linux {
			BACKEND_CFG :: #config(ODIN_NBIO_BACKEND, "auto")
			when BACKEND_CFG == "epoll" {
				ev(t, b, nbio.Backend.EPoll)
			} else when BACKEND_CFG == "io_uring" {
				ev(t, b, nbio.Backend.IO_Uring)
			} else {
				e(t, b == .IO_Uring || b == .EPoll)
			}
		} else when ODIN_OS == .Windows {
			ev(t, b, nbio.Backend.IOCP)
		} else when ODIN_OS == .Darwin || ODIN_OS == .FreeBSD || ODIN_OS == .OpenBSD || ODIN_OS == .NetBSD {
			ev(t, b, nbio.Backend.KQueue)
		}
	}
	ev(t, nbio.backend(), nbio.Backend.None)
}

@(test)
refcount_and_reacquire :: proc(t: ^testing.T) {
	if !nbio.FULLY_SUPPORTED { return }
	ev(t, nbio.backend(), nbio.Backend.None)

	err1 := nbio.acquire_thread_event_loop()
	if err1 == .Unsupported { return }
	ev(t, err1, nil)
	first_backend := nbio.backend()
	e(t, first_backend != .None)

	ev(t, nbio.acquire_thread_event_loop(), nil)
	nbio.release_thread_event_loop()
	ev(t, nbio.backend(), first_backend)

	ran := false
	nbio.next_tick_poly(&ran, proc(_: ^nbio.Operation, ran: ^bool) {
		ran^ = true
	})
	ev(t, nbio.run(), nil)
	e(t, ran)

	nbio.release_thread_event_loop()
	ev(t, nbio.backend(), nbio.Backend.None)

	// Re-acquire fresh loop on the same thread.
	ev(t, nbio.acquire_thread_event_loop(), nil)
	defer nbio.release_thread_event_loop()
	ev(t, nbio.backend(), first_backend)

	ran = false
	nbio.next_tick_poly(&ran, proc(_: ^nbio.Operation, ran: ^bool) {
		ran^ = true
	})
	ev(t, nbio.run(), nil)
	e(t, ran)
}

@(test)
detach_and_reattach :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		l := nbio.current_thread_event_loop()
		called := false
		op := nbio.next_tick_poly(&called, proc(_: ^nbio.Operation, called: ^bool) {
			called^ = true
		})
		nbio.detach(op)
		ev(t, nbio.num_waiting(), 1)

		// Loop ticks once for the detached op; once completed, it no longer keeps the loop waiting,
		// but remains checked out of the pool until reattached manually.
		ev(t, nbio.tick(), nil)
		e(t, called)
		ev(t, nbio.num_waiting(), 0)
		ev(t, pool.num_outstanding(&l.operation_pool), 1)
		ev(t, nbio.tick(), nil)

		nbio.reattach(op)
		ev(t, nbio.num_waiting(), 0)
		ev(t, pool.num_outstanding(&l.operation_pool), 0)
	}
}

@(test)
cross_thread_exec :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		State :: struct {
			loop:          ^nbio.Event_Loop,
			next_tick_ran: bool,
			timeout_ran:   bool,
		}
		state := State{loop = nbio.current_thread_event_loop()}

		// Keep loop busy with an accept until worker ops finish.
		sock, _ := open_next_available_local_port(t)
		accept := nbio.accept(sock, proc(_: ^nbio.Operation) {})
		ev(t, nbio.tick(0), nil)

		thr := thread.create_and_start_with_poly_data(&state, proc(state: ^State) {
			time.sleep(10 * time.Millisecond)
			nbio.next_tick_poly(state, proc(_: ^nbio.Operation, s: ^State) {
				s.next_tick_ran = true
			}, l = state.loop)
			nbio.timeout_poly(10 * time.Millisecond, state, proc(_: ^nbio.Operation, s: ^State) {
				s.timeout_ran = true
			}, l = state.loop)
		}, context)
		defer thread.destroy(thr)

		for !state.next_tick_ran || !state.timeout_ran {
			ev(t, nbio.tick(), nil)
		}
		e(t, state.next_tick_ran)
		e(t, state.timeout_ran)

		nbio.remove(accept)
		nbio.close(sock)
		ev(t, nbio.run(), nil)
	}
}

@(test)
multiple_event_loops :: proc(t: ^testing.T) {
	if !nbio.FULLY_SUPPORTED { return }
	testing.set_fail_timeout(t, time.Minute)

	Worker_Result :: struct {
		skipped:    bool,
		ok:         bool,
		accept_ok:  bool,
		dial_ok:    bool,
		timeout_ok: bool,
	}

	N :: 4
	results: [N]Worker_Result
	threads: [N]^thread.Thread
	for i in 0 ..< N {
		threads[i] = thread.create_and_start_with_poly_data(&results[i], proc(res: ^Worker_Result) {
			if aerr := nbio.acquire_thread_event_loop(); aerr != nil {
				res.skipped = (aerr == .Unsupported)
				return
			}
			defer nbio.release_thread_event_loop()

			sock, lerr := nbio.listen_tcp({net.IP4_Loopback, 0})
			if lerr != nil { return }
			defer {
				nbio.close(sock)
				_ = nbio.run()
			}

			ep, berr := nbio.bound_endpoint(sock)
			if berr != nil { return }

			nbio.accept_poly(sock, res, proc(op: ^nbio.Operation, r: ^Worker_Result) {
				r.accept_ok = (op.accept.err == nil)
				if op.accept.client != 0 {
					nbio.close(op.accept.client)
				}
			})
			nbio.dial_poly(ep, res, proc(op: ^nbio.Operation, r: ^Worker_Result) {
				r.dial_ok = (op.dial.err == nil)
				if op.dial.socket != 0 {
					nbio.close(op.dial.socket)
				}
			})
			nbio.timeout_poly(5 * time.Millisecond, res, proc(_: ^nbio.Operation, r: ^Worker_Result) {
				r.timeout_ok = true
			})

			res.ok = (nbio.run() == nil)
		}, context)
	}
	for i in 0 ..< N {
		thread.destroy(threads[i])
		if !results[i].skipped {
			e(t, results[i].ok)
			e(t, results[i].accept_ok)
			e(t, results[i].dial_ok)
			e(t, results[i].timeout_ok)
		}
	}
}

@(test)
multiple_ordered_timeouts_and_remove :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		Order :: struct {
			order: [2]int,
			count: int,
			bad:   bool,
		}
		o: Order

		nbio.timeout_poly(5 * time.Millisecond, &o, proc(_: ^nbio.Operation, o: ^Order) {
			o.order[o.count] = 1
			o.count += 1
		})
		mid := nbio.timeout_poly(15 * time.Millisecond, &o, proc(_: ^nbio.Operation, o: ^Order) {
			o.bad = true
		})
		nbio.timeout_poly(30 * time.Millisecond, &o, proc(_: ^nbio.Operation, o: ^Order) {
			o.order[o.count] = 3
			o.count += 1
		})

		nbio.remove(mid)
		ev(t, nbio.run(), nil)

		e(t, !o.bad)
		ev(t, o.count, 2)
		ev(t, o.order[0], 1)
		ev(t, o.order[1], 3)
	}
}

@(test)
tick_timeout_and_run_until :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		accept_called := false
		sock, _ := open_next_available_local_port(t)
		accept := nbio.accept_poly(sock, &accept_called, proc(_: ^nbio.Operation, called: ^bool) {
			called^ = true
		})
		ev(t, nbio.tick(0), nil)

		// Bounded tick timeout must return promptly without hanging even with a pending accept.
		// (`tick(timeout)` is an upper bound; shared-IOCP OOB routing or signals may return earlier.)
		start := time.now()
		ev(t, nbio.tick(20 * time.Millisecond), nil)
		e(t, time.since(start) < 5 * time.Second)
		e(t, !accept_called)

		// run_until should stop as soon as `done` becomes true.
		done := false
		nbio.timeout_poly(10 * time.Millisecond, &done, proc(_: ^nbio.Operation, done: ^bool) {
			done^ = true
		})
		ev(t, nbio.run_until(&done), nil)
		e(t, done)

		nbio.remove(accept)
		nbio.close(sock)
		ev(t, nbio.run(), nil)
	}
}

@(test)
now_advances_and_remove_nil :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		t0 := nbio.now()
		t1: time.Time
		nbio.timeout_poly(15 * time.Millisecond, &t1, proc(_: ^nbio.Operation, t1: ^time.Time) {
			t1^ = nbio.now()
		})
		ev(t, nbio.run(), nil)
		e(t, time.diff(t0, t1) >= 10 * time.Millisecond)

		// Removing nil must be a safe no-op.
		nbio.remove(nil)
	}
}

@(test)
timer_heap_stress_and_cancel :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		N :: 512
		State :: struct {
			fired:        [N]int,
			total_fired:  int,
			bad_fired:    bool,
			spawned_done: bool,
			victim:       ^nbio.Operation,
		}
		state: State

		// Immediate remove of both a 0ms (completed-queue) and a long (>0ms, heap) timeout.
		zero_op := nbio.timeout_poly(0, &state, proc(_: ^nbio.Operation, s: ^State) {
			s.bad_fired = true
		})
		long_op := nbio.timeout_poly(10 * time.Second, &state, proc(_: ^nbio.Operation, s: ^State) {
			s.bad_fired = true
		})
		nbio.remove(zero_op)
		nbio.remove(long_op)

		// Sibling removed from inside an earlier timer's callback + newly spawned timer during drain.
		state.victim = nbio.timeout_poly(20 * time.Millisecond, &state, proc(_: ^nbio.Operation, s: ^State) {
			s.bad_fired = true
		})
		nbio.timeout_poly(2 * time.Millisecond, &state, proc(_: ^nbio.Operation, s: ^State) {
			nbio.remove(s.victim)
			nbio.timeout_poly(5 * time.Millisecond, s, proc(_: ^nbio.Operation, s: ^State) {
				s.spawned_done = true
			})
		})

		// Insert 512 timers with deterministic shuffled deadlines (including duplicates) across 1..32ms.
		ops: [N]^nbio.Operation
		cancelled: [N]bool
		for i in 0 ..< N {
			ms := ((i * 73 + 19) % 32) + 1
			ops[i] = nbio.timeout_poly2(time.Duration(ms) * time.Millisecond, &state, i, proc(_: ^nbio.Operation, s: ^State, idx: int) {
				s.fired[idx] += 1
				s.total_fired += 1
			})
		}

		// Cancel half of them in shuffled order (exercising root, interior, and tail swaps + sift_up/sift_down).
		expected := N
		for step in 0 ..< N / 2 {
			idx := (step * 137 + 11) % N
			if !cancelled[idx] {
				cancelled[idx] = true
				nbio.remove(ops[idx])
				expected -= 1
			}
		}

		ev(t, nbio.run(), nil)
		e(t, !state.bad_fired)
		e(t, state.spawned_done)
		ev(t, state.total_fired, expected)
		for i in 0 ..< N {
			ev(t, state.fired[i], 0 if cancelled[i] else 1)
		}
	}
}

@(test)
cross_thread_timeout_and_next_tick_isolation :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		// 1. A synchronous op (timeout(0)) submitted inside an expired top-of-tick timeout callback
		// must wait until the next tick rather than running in the same tick.
		Iso_State :: struct {
			first_ran:  bool,
			second_ran: bool,
		}
		iso: Iso_State
		nbio.timeout_poly(time.Millisecond, &iso, proc(_: ^nbio.Operation, s: ^Iso_State) {
			s.first_ran = true
			nbio.timeout_poly(0, s, proc(_: ^nbio.Operation, s: ^Iso_State) {
				s.second_ran = true
			})
		})
		time.sleep(10 * time.Millisecond)
		ev(t, nbio.tick(0), nil)
		e(t, iso.first_ran)
		e(t, !iso.second_ran)
		ev(t, nbio.run(), nil)
		e(t, iso.second_ran)

		// 2. A cross-thread timeout queued to an idle loop whose cached `l.now` is stale must
		// arm relative to the refreshed clock, not fire immediately.
		Cross_Ctx :: struct {
			loop:     ^nbio.Event_Loop,
			fired_at: time.Time,
			fired:    bool,
		}
		ctx := Cross_Ctx{loop = nbio.current_thread_event_loop()}
		ev(t, nbio.tick(0), nil)
		time.sleep(50 * time.Millisecond)

		thr := thread.create_and_start_with_poly_data(&ctx, proc(c: ^Cross_Ctx) {
			nbio.timeout_poly(40 * time.Millisecond, c, proc(_: ^nbio.Operation, c: ^Cross_Ctx) {
				c.fired_at = time.now()
				c.fired = true
			}, l = c.loop)
		})
		thread.join(thr)
		thread.destroy(thr)

		start := time.now()
		ev(t, nbio.run(), nil)
		e(t, ctx.fired)
		e(t, time.diff(start, ctx.fired_at) >= 20 * time.Millisecond)
	}
}

@(test)
cross_thread_concurrent_ops :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		THREADS :: 4
		PER_THREAD :: 200
		TOTAL :: THREADS * PER_THREAD

		State :: struct {
			loop:        ^nbio.Event_Loop,
			remote_seen: int,
			local_seen:  int,
			done:        bool,
		}
		state := State{loop = nbio.current_thread_event_loop()}

		// Keep local operation_pool actively churning while worker threads submit remote ops.
		churn :: proc(op: ^nbio.Operation, s: ^State) {
			s.local_seen += 1
			if !s.done {
				nbio.next_tick_poly(s, churn)
			}
		}
		nbio.next_tick_poly(&state, churn)

		threads: [THREADS]^thread.Thread
		for i in 0 ..< THREADS {
			threads[i] = thread.create_and_start_with_poly_data(&state, proc(s: ^State) {
				for _ in 0 ..< PER_THREAD {
					nbio.next_tick_poly(s, proc(_: ^nbio.Operation, s: ^State) {
						s.remote_seen += 1
						if s.remote_seen == TOTAL {
							s.done = true
						}
					}, l = s.loop)
				}
			})
		}

		ev(t, nbio.run_until(&state.done), nil)
		for th in threads {
			thread.join(th)
			thread.destroy(th)
		}
		ev(t, nbio.run(), nil)
		ev(t, state.remote_seen, TOTAL)
		e(t, state.local_seen > 0)
		ev(t, nbio.num_waiting(), 0)
	}
}

@(test)
work_acquire_keeps_loop_alive :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		// 1. `work_acquire` keeps `nbio.run()` parked with zero nbio ops until another
		//    thread posts a `next_tick` callback that calls `work_release`.
		State :: struct {
			loop: ^nbio.Event_Loop,
			ran:  bool,
		}
		st := State{loop = nbio.current_thread_event_loop()}
		nbio.work_acquire()
		ev(t, nbio.num_waiting(), 1)

		th1 := thread.create_and_start_with_poly_data(&st, proc(s: ^State) {
			time.sleep(30 * time.Millisecond)
			nbio.next_tick_poly(s, proc(_: ^nbio.Operation, s: ^State) {
				s.ran = true
				nbio.work_release()
			}, l = s.loop)
		})

		ev(t, nbio.run(), nil)
		thread.join(th1)
		thread.destroy(th1)
		e(t, st.ran)
		ev(t, nbio.num_waiting(), 0)

		// 2. Cross-thread `work_release(other_loop, trigger_wake_up = false)` still wakes a
		//    blocked `nbio.run()` once the external work count reaches zero.
		nbio.work_acquire()
		start := time.tick_now()
		th2 := thread.create_and_start_with_poly_data(st.loop, proc(l: ^nbio.Event_Loop) {
			time.sleep(30 * time.Millisecond)
			nbio.work_release(l, trigger_wake_up = false)
		})

		ev(t, nbio.run(), nil)
		elapsed := time.tick_since(start)
		thread.join(th2)
		thread.destroy(th2)
		e(t, elapsed >= 20 * time.Millisecond)
		ev(t, nbio.num_waiting(), 0)

		// 3. Cross-thread `work_release(other_loop)` wakes a blocked `nbio.tick()` even while
		//    other external work is still acquired (`num_waiting() > 0`).
		nbio.work_acquire()
		nbio.work_acquire()
		ev(t, nbio.num_waiting(), 2)
		th3 := thread.create_and_start_with_poly_data(st.loop, proc(l: ^nbio.Event_Loop) {
			time.sleep(30 * time.Millisecond)
			nbio.work_release(l)
		})

		ev(t, nbio.tick(), nil)
		thread.join(th3)
		thread.destroy(th3)
		ev(t, nbio.num_waiting(), 1)
		nbio.work_release()
		ev(t, nbio.num_waiting(), 0)
	}
}

@(test)
ensure_thread_event_loop_and_fresh_now :: proc(t: ^testing.T) {
	if !nbio.FULLY_SUPPORTED { return }

	// 1. Hands-off `ensure` acquires once (refs = 1); repeated calls don't bump refs,
	//    and a single `release` tears it down cleanly.
	ev(t, nbio.backend(), nbio.Backend.None)
	err := nbio.ensure_thread_event_loop()
	if err == .Unsupported { return }
	ev(t, err, nil)
	e(t, nbio.backend() != .None)

	ev(t, nbio.ensure_thread_event_loop(), nil)
	ev(t, nbio.ensure_thread_event_loop(), nil)
	nbio.release_thread_event_loop()
	ev(t, nbio.backend(), nbio.Backend.None)

	// 2. Explicit `acquire`/`release` keeps full control: `ensure` is a no-op when refs > 0.
	ev(t, nbio.acquire_thread_event_loop(), nil)
	ev(t, nbio.ensure_thread_event_loop(), nil)

	// 3. `nbio.now()` and newly armed timers stay fresh after sleeping outside a tick.
	t0 := nbio.now()
	time.sleep(25 * time.Millisecond)
	t1 := nbio.now()
	e(t, time.diff(t0, t1) >= 20 * time.Millisecond)

	fired_at: time.Time
	arm_start := time.tick_now()
	nbio.timeout_poly(25 * time.Millisecond, &fired_at, proc(_: ^nbio.Operation, out: ^time.Time) {
		out^ = nbio.now()
	})
	ev(t, nbio.run(), nil)
	e(t, time.tick_since(arm_start) >= 20 * time.Millisecond)
	e(t, time.diff(t1, fired_at) >= 15 * time.Millisecond)

	nbio.release_thread_event_loop()
	ev(t, nbio.backend(), nbio.Backend.None)
}

@(test)
close_without_event_loop :: proc(t: ^testing.T) {
	if !nbio.FULLY_SUPPORTED { return }
	testing.set_fail_timeout(t, 10 * time.Second)
	ev(t, nbio.backend(), nbio.Backend.None)

	// Plain `nbio.close` with no active event loop executes synchronously.
	s1, err1 := net.create_socket(.IP4, .TCP)
	ev(t, err1, nil)
	if err1 == nil {
		called := false
		// Use a file-level or non-capturing closure via close_poly.
		op := nbio.close_poly(s1.(net.TCP_Socket), &called, proc(op: ^nbio.Operation, c: ^bool) {
			c^ = true
		})
		ev(t, op, nil)
		e(t, called)
	}

	s2, err2 := net.create_socket(.IP4, .TCP)
	ev(t, err2, nil)
	if err2 == nil {
		op := nbio.close(s2.(net.TCP_Socket))
		ev(t, op, nil)
	}

	// Cross-thread close of a socket created on an event loop followed by socket reuse on that loop.
	if event_loop_guard(t) {
		listener, ep := open_next_available_local_port(t)
		defer nbio.close(listener)

		sock, serr := nbio.create_tcp_socket(.IP4)
		ev(t, serr, nil)
		thr := thread.create_and_start_with_poly_data(sock, proc(s: nbio.TCP_Socket) {
			ev_op := nbio.close(s)
			assert(ev_op == nil)
		}, context)
		thread.join(thr)
		thread.destroy(thr)

		// Subsequent accept + dial on the original loop should succeed without stale epoll state.
		accepted, dialed := false, false
		nbio.accept_poly(listener, &accepted, proc(op: ^nbio.Operation, ok: ^bool) {
			ok^ = (op.accept.err == nil)
			if op.accept.client != 0 {
				nbio.close(op.accept.client)
			}
		})
		nbio.dial_poly(ep, &dialed, proc(op: ^nbio.Operation, ok: ^bool) {
			ok^ = (op.dial.err == nil)
			if op.dial.socket != 0 {
				nbio.close(op.dial.socket)
			}
		})
		ev(t, nbio.run(), nil)
		e(t, accepted)
		e(t, dialed)
	}
}
