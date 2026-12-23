package tests_nbio

import "core:container/pool"
import "core:nbio"
import "core:testing"
import "core:time"
import "core:log"

// Removals are pretty complex.

// Open should free the temporary memory allocated for the path when removed.
// Can't really test that though, so should be checked manually that the internal callback is called but not the external.
@(test)
remove_open :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		open := nbio.open(#file, on_open)
		nbio.remove(open)

		on_open :: proc(op: ^nbio.Operation) {
			log.error("on_open shouldn't be called")
		}

		ev(t, nbio.run(), nil)
	}
}

// Dial should close the socket when removed.
// Can't really test that though, so should be checked manually that the internal callback is called but not the external.
@(test)
remove_dial :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)
		defer nbio.close(sock)

		dial := nbio.dial(ep, on_dial)
		nbio.remove(dial)

		on_dial :: proc(op: ^nbio.Operation) {
			log.error("on_dial shouldn't be called")
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
remove_next_tick :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		nt := nbio.next_tick_poly(t, proc(op: ^nbio.Operation, t: ^testing.T) {
			log.error("shouldn't be called")
		})
		nbio.remove(nt)

		ev(t, nbio.run(), nil)
	}
}

@(test)
remove_timeout :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		hit: bool
		timeout := nbio.timeout_poly(time.Second, &hit, proc(_: ^nbio.Operation, hit: ^bool) {
			hit^ = true
		})

		nbio.remove(timeout)

		ev(t, nbio.run(), nil)

		e(t, !hit)
	}
}

@(test)
remove_multiple_poll :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		// Two sockets rather than two polls on one socket: only one poll per socket is
		// delivered on Windows, and what this tests is removal, not that.
		removed_sock, removed_ep := open_next_available_local_port(t)
		defer nbio.close(removed_sock)

		kept_sock, kept_ep := open_next_available_local_port(t)
		defer nbio.close(kept_sock)

		hit: bool

		first := nbio.poll(removed_sock, {.Receive}, on_poll)
		nbio.poll_poly2(kept_sock, {.Receive}, t, &hit, on_poll2)

		on_poll :: proc(op: ^nbio.Operation) {
			log.error("shouldn't be called")
		}

		on_poll2 :: proc(op: ^nbio.Operation, t: ^testing.T, hit: ^bool) {
			ev(t, op.poll.result, nbio.Poll_Result.Ready)
			ev(t, op.poll.ready, nbio.Poll_Events{.Receive})
			hit^ = true
		}

		ev(t, nbio.tick(0), nil)

		nbio.remove(first)

		ev(t, nbio.tick(0), nil)

		// Make both readable, the removed poll must still not fire.
		nbio.dial_poly(removed_ep, t, on_dial)
		nbio.dial_poly(kept_ep, t, on_dial)

		on_dial :: proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.dial.err, nil)
		}

		ev(t, nbio.run(), nil)
		e(t, hit)
	}
}

@(test)
remove_unexecuted_prepared :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		fired := false
		cb :: proc(op: ^nbio.Operation) {
			(^bool)(op.user_data[0])^ = true
		}

		op_nt := nbio.prep_next_tick(cb)
		op_nt.user_data[0] = &fired

		op_to := nbio.prep_timeout(time.Second, cb)
		op_to.user_data[0] = &fired

		op_open := nbio.prep_open(#file, cb)
		op_open.user_data[0] = &fired

		sock, serr := nbio.create_udp_socket(.IP4)
		ev(t, serr, nil)
		defer nbio.close(sock)

		buf: [16]byte
		op_recv := nbio.prep_recv(sock, {buf[:]}, cb)
		op_recv.user_data[0] = &fired
		op_send := nbio.prep_send(sock, {buf[:]}, cb)
		op_send.user_data[0] = &fired

		l := nbio.current_thread_event_loop()
		ev(t, nbio.num_waiting(), 0)
		ev(t, pool.num_outstanding(&l.operation_pool), 5)

		nbio.remove(op_nt)
		nbio.remove(op_to)
		nbio.remove(op_open)
		nbio.remove(op_recv)
		nbio.remove(op_send)

		ev(t, nbio.num_waiting(), 0)
		ev(t, pool.num_outstanding(&l.operation_pool), 0)
		ev(t, nbio.run(), nil)
		e(t, !fired)
	}
}

@(test)
cancel_udp_recv :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, serr := nbio.create_udp_socket(.IP4)
		ev(t, serr, nil)
		ev(t, nbio.bind(sock, {address = nbio.IP4_Loopback, port = 0}), nil)
		defer nbio.close(sock)

		State :: struct {
			buf:      []byte,
			called:   int,
			canceled: bool,
			err:      nbio.Recv_Error,
		}

		st := State{buf = make([]byte, 512)}
		op := nbio.recv_poly(sock, {st.buf}, &st, proc(op: ^nbio.Operation, st: ^State) {
			st.called += 1
			st.canceled = op.canceled
			st.err = op.recv.err
			delete(st.buf)
			st.buf = nil
		})

		// Drive one tick so the recv is armed in the kernel.
		ev(t, nbio.tick(0), nil)
		ev(t, st.called, 0)

		nbio.cancel(op)
		// Second cancel on the same in-progress op is a no-op.
		nbio.cancel(op)
		// Callback must not have run re-entrantly inside cancel().
		ev(t, st.called, 0)

		ev(t, nbio.run(), nil)
		ev(t, st.called, 1)
		e(t, st.canceled)
		ev(t, st.err, nbio.Recv_Error(nbio.UDP_Recv_Error.Interrupted))
		ev(t, nbio.num_waiting(), 0)
	}
}

@(test)
cancel_timeout :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		State :: struct {
			called:   int,
			canceled: bool,
		}
		st: State

		start := time.tick_now()
		op := nbio.timeout_poly(5 * time.Second, &st, proc(op: ^nbio.Operation, st: ^State) {
			st.called += 1
			st.canceled = op.canceled
		})

		nbio.cancel(op)
		ev(t, st.called, 0)

		ev(t, nbio.run(), nil)
		ev(t, st.called, 1)
		e(t, st.canceled)
		e(t, time.tick_since(start) < 2 * time.Second)
		ev(t, nbio.num_waiting(), 0)
	}
}

@(test)
cancel_unexecuted_prepared :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, serr := nbio.create_udp_socket(.IP4)
		ev(t, serr, nil)
		defer nbio.close(sock)

		State :: struct {
			count:    int,
			canceled: int,
			recv_err: nbio.Recv_Error,
			poll_res: nbio.Poll_Result,
			open_err: nbio.FS_Error,
		}
		st: State

		cb :: proc(op: ^nbio.Operation) {
			st := (^State)(op.user_data[0])
			st.count += 1
			if op.canceled {
				st.canceled += 1
			}
			#partial switch op.type {
			case .Recv: st.recv_err = op.recv.err
			case .Poll: st.poll_res = op.poll.result
			case .Open: st.open_err = op.open.err
			}
		}

		buf1: [16]byte
		buf2: [16]byte
		op_nt := nbio.prep_next_tick(cb)
		op_nt.user_data[0] = &st
		op_to := nbio.prep_timeout(time.Second, cb)
		op_to.user_data[0] = &st
		op_rv := nbio.prep_recv(sock, {buf1[:], buf2[:]}, cb)
		op_rv.user_data[0] = &st
		op_pl := nbio.prep_poll(sock, {.Receive}, cb)
		op_pl.user_data[0] = &st
		op_op := nbio.prep_open(#file, cb)
		op_op.user_data[0] = &st

		l := nbio.current_thread_event_loop()
		ev(t, nbio.num_waiting(), 0)
		ev(t, pool.num_outstanding(&l.operation_pool), 5)

		nbio.cancel(op_nt)
		nbio.cancel(op_to)
		nbio.cancel(op_rv)
		nbio.cancel(op_pl)
		nbio.cancel(op_op)
		ev(t, st.count, 0)
		ev(t, nbio.num_waiting(), 5)

		ev(t, nbio.run(), nil)
		ev(t, st.count, 5)
		ev(t, st.canceled, 5)
		ev(t, st.recv_err, nbio.Recv_Error(nbio.UDP_Recv_Error.Interrupted))
		ev(t, st.poll_res, nbio.Poll_Result.Canceled)
		ev(t, st.open_err, nbio.FS_Error.Canceled)
		ev(t, nbio.num_waiting(), 0)
		ev(t, pool.num_outstanding(&l.operation_pool), 0)
	}
}

@(test)
cancel_dial :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)
		defer nbio.close(sock)

		State :: struct {
			called:   int,
			canceled: bool,
			sock:     nbio.TCP_Socket,
			err:      nbio.Network_Error,
		}
		st: State

		dial := nbio.dial_poly(ep, &st, proc(op: ^nbio.Operation, st: ^State) {
			st.called += 1
			st.canceled = op.canceled
			st.sock = op.dial.socket
			st.err = op.dial.err
		})
		nbio.cancel(dial)

		ev(t, nbio.run(), nil)
		ev(t, st.called, 1)
		e(t, st.canceled)
		ev(t, st.sock, nbio.TCP_Socket(0))
		ev(t, st.err, nbio.Network_Error(nbio.Dial_Error.Interrupted))
		ev(t, nbio.num_waiting(), 0)
	}
}
