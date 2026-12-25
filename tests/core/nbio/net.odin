package tests_nbio

import "base:runtime"
import "core:mem"
import "core:nbio"
import "core:net"
import "core:os"
import "core:testing"
import "core:time"
import "core:log"

open_next_available_local_port :: proc(t: ^testing.T, addr: net.Address = net.IP4_Loopback, loc := #caller_location) -> (sock: net.TCP_Socket, ep: net.Endpoint) {
	err: net.Network_Error
	sock, err = nbio.listen_tcp({addr, 0})
	if err != nil {
		log.errorf("listen_tcp: %v", err, location=loc)
		return
	}

	ep, err = net.bound_endpoint(sock)
	if err != nil {
		log.errorf("bound_endpoint: %v", err, location=loc)
	}

	return
}

@(test)
client_and_server_send_recv :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		server, ep := open_next_available_local_port(t)

		CONTENT :: [20]byte{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20}

		State :: struct {
			server:        net.TCP_Socket,
			server_client: net.TCP_Socket,
			client:        net.TCP_Socket,
			recv_buf:      [20]byte,
			send_buf:      [20]byte,
		}

		state := State{
			server   = server,
			send_buf = CONTENT,
		}

		close_ok :: proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.close.err, nil)
		}

		// Server
		{
			nbio.accept_poly2(server, t, &state, on_accept)

			on_accept :: proc(op: ^nbio.Operation, t: ^testing.T, state: ^State) {
				ev(t, op.accept.err, nil)

				state.server_client = op.accept.client

				log.debugf("accepted connection from: %v", op.accept.client_endpoint)

				nbio.recv_poly2(state.server_client, {state.recv_buf[:]}, t, state, on_recv)
			}

			on_recv :: proc(op: ^nbio.Operation, t: ^testing.T, state: ^State) {
				ev(t, op.recv.err, nil)
				ev(t, op.recv.received, 20)
				ev(t, state.recv_buf, CONTENT)

				nbio.close_poly(state.server_client, t, close_ok)
				nbio.close_poly(state.server, t, close_ok)
			}

			ev(t, nbio.tick(0), nil)
		}

		// Client
		{
			nbio.dial_poly2(ep, t, &state, on_dial)

			on_dial :: proc(op: ^nbio.Operation, t: ^testing.T, state: ^State) {
				ev(t, op.dial.err, nil)

				state.client = op.dial.socket

				nbio.send_poly2(state.client, {state.send_buf[:]}, t, state, on_send)
			}

			on_send :: proc(op: ^nbio.Operation, t: ^testing.T, state: ^State) {
				ev(t, op.send.err, nil)
				ev(t, op.send.sent, 20)

				nbio.close_poly(state.client, t, close_ok)
			}
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
close_and_remove_accept :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		server, _ := open_next_available_local_port(t)

		accept := nbio.accept_poly(server, t, proc(_: ^nbio.Operation, t: ^testing.T) {
			testing.fail_now(t)
		})

		ev(t, nbio.tick(0), nil)

		nbio.close_poly(server, t, proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.close.err, nil)
		})

		nbio.remove(accept)
		ev(t, nbio.run(), nil)
	}
}

// Tests that when a client calls `close` on it's socket, `recv` returns with `0, nil` (connection closed).
@(test)
close_errors_recv :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		server, ep := open_next_available_local_port(t)

		// Server
		{
			nbio.accept_poly(server, t, on_accept)

			on_accept :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.accept.err, nil)

				bytes := make([]byte, 128, context.temp_allocator)
				nbio.recv_poly(op.accept.client, {bytes}, t, on_recv)
			}

			on_recv :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.recv.received, 0)
				ev(t, op.recv.err, nil)
			}

			ev(t, nbio.tick(0), nil)
		}

		// Client
		{
			nbio.dial_poly(ep, t, on_dial)

			on_dial :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.dial.err, nil)
				nbio.close_poly(op.dial.socket, t, on_close)
			}

			on_close :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.close.err, nil)
			}
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
ipv6 :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		server, ep := open_next_available_local_port(t, net.IP6_Loopback)

		nbio.accept_poly(server, t, on_accept)
		on_accept :: proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.accept.err, nil)
			addr, is_ipv6 := op.accept.client_endpoint.address.(net.IP6_Address)
			e(t, is_ipv6)
			ev(t, addr, net.IP6_Loopback)
			e(t, op.accept.client_endpoint.port != 0)
			nbio.close(op.accept.client)
			nbio.close(op.accept.socket)
		}

		nbio.dial_poly(ep, t, on_dial)
		on_dial :: proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.dial.err, nil)
			nbio.close(op.dial.socket)
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
accept_timeout :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, _ := open_next_available_local_port(t)

		hit: bool
		nbio.accept_poly2(sock, t, &hit, on_accept, timeout=time.Millisecond)

		on_accept :: proc(op: ^nbio.Operation, t: ^testing.T, hit: ^bool) {
			hit^ = true
			ev(t, op.accept.err, net.Accept_Error.Timeout)
			nbio.close(op.accept.socket)
		}

		ev(t, nbio.run(), nil)

		e(t, hit)
	}
}

@(test)
poll_timeout :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, err := nbio.create_udp_socket(.IP4)
		ev(t, err, nil)
		berr := nbio.bind(sock, {nbio.IP4_Loopback, 0})
		ev(t, berr, nil)

		nbio.poll_poly(sock, {.Receive}, t, on_poll, time.Millisecond)
		on_poll :: proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.poll.result, nbio.Poll_Result.Timeout)
		}

		ev(t, nbio.run(), nil)
	}
}

/*
This test walks through the scenario where a user wants to `poll` in order to check if some other package (in this case `core:net`),
would be able to do an operation without blocking.

It also tests whether a poll can be issued when it is already in a ready state.
And it tests big send/recv buffers being handled properly.
*/
@(test)
poll :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		Ctx :: struct {
			can_recv: bool,
			recv_buf: []byte,
			send_buf: []byte,
		}

		ctx: Ctx

		mem_err: runtime.Allocator_Error

		// Allocate send and receive buffers once before starting the actual test.
		// We have observed sporadic memory allocation failures here, which obscure the CI tests.
		// NOTE: Don't make the chunk too large; we need the system to be able to send
		//       at least one chunk.
		// INFO: In the CI VMs, on Windows, this seems to fail after 2 iterations regardless of size,
		//       and on all other systems, it fails after queuing something between
		//       a few KiB to a few (single-digit) MiB. So it seems we really don't need to
		//       send a lot of data to clog the socket send buffer.
		ctx.recv_buf, mem_err = make([]byte, 64 * mem.Megabyte)
		defer delete(ctx.recv_buf)
		if !ev(t, mem_err, nil) {
			return
		}
		log.infof("Send buffer saturation test: %M recv buffer allocated.", len(ctx.recv_buf))

		ctx.send_buf, mem_err = make([]byte, 64 * mem.Megabyte)
		defer delete(ctx.send_buf)
		if !ev(t, mem_err, nil) {
			return
		}
		log.infof("Send buffer saturation test: %M send buffer allocated.", len(ctx.send_buf))

		sock, ep := open_next_available_local_port(t)

		// Server
		{
			nbio.accept_poly2(sock, t, &ctx, on_accept)

			on_accept :: proc(op: ^nbio.Operation, t: ^testing.T, ctx: ^Ctx) {
				ev(t, op.accept.err, nil)

				check_recv :: proc(op: ^nbio.Operation, t: ^testing.T, ctx: ^Ctx, client: net.TCP_Socket) {
					// Not ready to unblock the client yet, requeue for after 10ms.
					if !ctx.can_recv {
						nbio.timeout_poly3(time.Millisecond * 10, t, ctx, client, check_recv)
						return
					}

					if op.type == .Recv && op.recv.received == 0 && op.recv.err == nil {
						// Connection was closed by client, close server.
						nbio.close(client)
						return
					}

					if op.type == .Recv {
						log.infof("Send buffer saturation test: Server received %M this time", op.recv.received)
					}

					// Receive some data to unblock the client, which should complete the poll it does, allowing it to send data again.
					nbio.recv_poly3(client, {ctx.recv_buf}, t, ctx, client, check_recv)
				}
				nbio.timeout_poly3(time.Millisecond * 10, t, ctx, op.accept.client, check_recv)
			}

			ev(t, nbio.tick(0), nil)
		}

		// Client
		{
			nbio.dial_poly2(ep, t, &ctx, on_dial)

			on_dial :: proc(op: ^nbio.Operation, t: ^testing.T, ctx: ^Ctx) {
				ev(t, op.dial.err, nil)

				// Do a poll even though we know it's ready, so we can test that all implementations can handle that.
				nbio.poll_poly2(op.dial.socket, {.Send}, t, ctx, on_poll1)
			}

			on_poll1 :: proc(op: ^nbio.Operation, t: ^testing.T, ctx: ^Ctx) {
				ev(t, op.poll.result, nil)
				ev(t, op.poll.ready, nbio.Poll_Events{.Send})

				// Fill the socket until sending actually blocks. How much that takes depends
				// on the machine's socket buffers, so keep sending rather than assuming a
				// fixed amount does it. Nothing is reading yet, so this terminates.

				// Use `core:net` as example external code that doesn't care about the event loop.
				net.set_blocking(op.poll.socket, false)

				n: int
				send_err: net.Network_Error
				// Send up to 64 GiB total.
				for i in 0..<1024 {
					sent: int
					sent, send_err = net.send(op.poll.socket, ctx.send_buf)
					n += sent
					if send_err != nil {
						log.infof("Send buffer saturation test: net.send failed on iteration %v (%M) with error %v", i, n, send_err)
						break
					} else {
						log.infof("Send buffer saturation test: net.send succeeded on iteration %v (%M)", i, n)
					}
				}
				if send_err == nil {
					log.warnf("We were expecting the TCP socket send buffer to be full at some point, but the system just ate it. The maximum amount of data sent by this test may need to be increased.")
				}
				ev(t, send_err, net.TCP_Send_Error.Would_Block)

				log.infof("blocking after %M", n)

				// Tell the server it can start issuing recv calls, so it unblocks us.
				ctx.can_recv = true

				// Now poll again, when the server reads enough data it should complete, telling us we can send without blocking again.
				nbio.poll_poly(op.poll.socket, {.Send}, t, on_poll2)
			}

			on_poll2 :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.poll.result, nil)
				ev(t, op.poll.ready, nbio.Poll_Events{.Send})

				buf: [128]byte
				bytes_written, send_err := net.send(op.poll.socket, buf[:])
				ev(t, bytes_written, 128)
				ev(t, send_err, nil)

				nbio.close(op.poll.socket.(net.TCP_Socket))
			}
		}

		ev(t, nbio.run(), nil)
		nbio.close(sock)
		ev(t, nbio.run(), nil)
	}
}

@(test)
poll_empty_events :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, err := nbio.create_udp_socket(.IP4)
		ev(t, err, nil)
		defer {
			nbio.close(sock)
			ev(t, nbio.run(), nil)
		}

		called := false
		nbio.poll_poly2(sock, {}, t, &called, proc(op: ^nbio.Operation, t: ^testing.T, called: ^bool) {
			called^ = true
			ev(t, op.poll.result, nbio.Poll_Result.Invalid_Argument)
			ev(t, op.poll.ready, nbio.Poll_Events{})
		})

		ev(t, nbio.run(), nil)
		e(t, called)
	}
}

@(private="file")
connect_tcp_pair :: proc(t: ^testing.T) -> (a, b: net.TCP_Socket) {
	listener, ep := open_next_available_local_port(t)

	nbio.accept_poly2(listener, t, &a, proc(op: ^nbio.Operation, t: ^testing.T, dst: ^net.TCP_Socket) {
		ev(t, op.accept.err, nil)
		dst^ = op.accept.client
	})
	nbio.dial_poly2(ep, t, &b, proc(op: ^nbio.Operation, t: ^testing.T, dst: ^net.TCP_Socket) {
		ev(t, op.dial.err, nil)
		dst^ = op.dial.socket
	})
	ev(t, nbio.run(), nil)
	nbio.close(listener)
	ev(t, nbio.run(), nil)
	return
}

// Fill `sock`'s send buffer AND the peer's loopback receive buffer until `sock` stays blocked.
@(private="file")
fill_tcp_send_buffer :: proc(t: ^testing.T, sock: net.TCP_Socket, chunk: []byte) -> (filled: int) {
	for _ in 0 ..< 5 {
		wrote_any := false
		for _ in 0 ..< 1024 {
			n, serr := net.send_tcp(sock, chunk)
			if serr == .Would_Block {
				break
			}
			ev(t, serr, nil)
			filled += n
			wrote_any = true
		}
		if !wrote_any {
			break
		}
		time.sleep(2 * time.Millisecond)
	}
	return
}

@(test)
poll_receive_and_send :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		a, b := connect_tcp_pair(t)

		chunk := make([]byte, 64 * 1024)
		defer delete(chunk)
		filled := fill_tcp_send_buffer(t, a, chunk)
		e(t, filled > 0)

		// 1) Arm `{.Receive, .Send}`, then send 1 byte from `b` so ONLY `.Receive` fires.
		State :: struct {
			done:   bool,
			result: nbio.Poll_Result,
			ready:  nbio.Poll_Events,
		}
		s1: State
		nbio.poll_poly(a, {.Receive, .Send}, &s1, proc(op: ^nbio.Operation, s: ^State) {
			s.done   = true
			s.result = op.poll.result
			s.ready  = op.poll.ready
		}, 5 * time.Second)
		ev(t, nbio.tick(0), nil)

		msg := [1]byte{'x'}
		_, serr := net.send_tcp(b, msg[:])
		ev(t, serr, nil)
		for !s1.done {
			ev(t, nbio.tick(), nil)
		}
		ev(t, s1.result, nbio.Poll_Result.Ready)
		e(t, .Receive in s1.ready)
		e(t, .Send not_in s1.ready)

		// Drain the 1 byte on `a` so `a` is no longer readable.
		tmp: [1]byte
		rn, rerr := net.recv_tcp(a, tmp[:])
		ev(t, rerr, nil)
		ev(t, rn, 1)

		// 2) Arm `{.Receive, .Send}`, then drain `b` so ONLY `.Send` fires.
		s2: State
		nbio.poll_poly(a, {.Receive, .Send}, &s2, proc(op: ^nbio.Operation, s: ^State) {
			s.done   = true
			s.result = op.poll.result
			s.ready  = op.poll.ready
		}, 5 * time.Second)
		ev(t, nbio.tick(0), nil)

		drained := 0
		for drained < filled {
			n, derr := net.recv_tcp(b, chunk)
			if derr == .Would_Block {
				time.sleep(time.Millisecond)
				continue
			}
			ev(t, derr, nil)
			drained += n
		}
		for !s2.done {
			ev(t, nbio.tick(), nil)
		}
		ev(t, s2.result, nbio.Poll_Result.Ready)
		e(t, .Send in s2.ready)
		e(t, .Receive not_in s2.ready)

		// 3) Make BOTH readable and writable before polling `{.Receive, .Send}`.
		// Wait on `{.Receive}` first so the loopback byte is guaranteed to have arrived
		// before testing the combined poll (avoiding a fixed sleep race).
		_, serr2 := net.send_tcp(b, msg[:])
		ev(t, serr2, nil)
		arrived := false
		nbio.poll_poly(a, {.Receive}, &arrived, proc(_: ^nbio.Operation, arrived: ^bool) {
			arrived^ = true
		}, 5 * time.Second)
		for !arrived {
			ev(t, nbio.tick(), nil)
		}

		s3: State
		nbio.poll_poly(a, {.Receive, .Send}, &s3, proc(op: ^nbio.Operation, s: ^State) {
			s.done   = true
			s.result = op.poll.result
			s.ready  = op.poll.ready
		}, 5 * time.Second)
		for !s3.done {
			ev(t, nbio.tick(), nil)
		}
		ev(t, s3.result, nbio.Poll_Result.Ready)
		ev(t, s3.ready, nbio.Poll_Events{.Receive, .Send})

		nbio.close(a)
		nbio.close(b)
		ev(t, nbio.run(), nil)
	}
}

@(test)
poll_receive_and_send_remove :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		a, b := connect_tcp_pair(t)

		// Fill `a`'s send buffer AND `b`'s loopback receive buffer so neither Receive nor Send
		// is ready yet, allowing `tick(0)` to register both in the kernel before `remove(op)`.
		chunk := make([]byte, 64 * 1024)
		defer delete(chunk)
		_ = fill_tcp_send_buffer(t, a, chunk)

		called := false
		op := nbio.poll_poly(a, {.Receive, .Send}, &called, proc(_: ^nbio.Operation, called: ^bool) {
			called^ = true
		})
		ev(t, nbio.tick(0), nil)
		e(t, !called)
		nbio.remove(op)

		msg := [1]byte{'x'}
		_, serr := net.send_tcp(b, msg[:])
		ev(t, serr, nil)

		ev(t, nbio.run(), nil)
		e(t, !called)

		nbio.close(a)
		nbio.close(b)
		ev(t, nbio.run(), nil)
	}
}

@(test)
poll_receive_and_send_timeout :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		a, b := connect_tcp_pair(t)

		chunk := make([]byte, 64 * 1024)
		defer delete(chunk)
		_ = fill_tcp_send_buffer(t, a, chunk)

		State :: struct {
			calls:  int,
			result: nbio.Poll_Result,
			ready:  nbio.Poll_Events,
		}
		s: State
		nbio.poll_poly(a, {.Receive, .Send}, &s, proc(op: ^nbio.Operation, s: ^State) {
			s.calls += 1
			s.result = op.poll.result
			s.ready  = op.poll.ready
		}, 20 * time.Millisecond)
		ev(t, nbio.run(), nil)

		ev(t, s.calls, 1)
		ev(t, s.result, nbio.Poll_Result.Timeout)
		ev(t, s.ready, nbio.Poll_Events{})

		nbio.close(a)
		nbio.close(b)
		ev(t, nbio.run(), nil)
	}
}

@(test)
poll_receive_and_send_invalid_fd :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		State :: struct {
			calls:  int,
			result: nbio.Poll_Result,
			ready:  nbio.Poll_Events,
		}
		s: State
		bad := net.TCP_Socket(-1)
		nbio.poll_poly(bad, {.Receive, .Send}, &s, proc(op: ^nbio.Operation, s: ^State) {
			s.calls += 1
			s.result = op.poll.result
			s.ready  = op.poll.ready
		})
		ev(t, nbio.run(), nil)

		ev(t, s.calls, 1)
		ev(t, s.result, nbio.Poll_Result.Invalid_Argument)
		ev(t, s.ready, nbio.Poll_Events{})
	}
}

when ODIN_OS != .Windows {
	// Windows AFD only delivers one poll per socket.
	@(test)
	poll_receive_and_send_stacked :: proc(t: ^testing.T) {
		if event_loop_guard(t) {
			testing.set_fail_timeout(t, time.Minute)

			a, b := connect_tcp_pair(t)

			chunk := make([]byte, 64 * 1024)
			defer delete(chunk)
			filled := fill_tcp_send_buffer(t, a, chunk)
			e(t, filled > 0)

			// Stack a dual-event poll ahead of a `{.Send}` poll on the same socket.
			// Firing `.Receive` must unlink the dual poll from `.Write` while keeping
			// the sibling `{.Send}` poll armed and promoted to head.
			State :: struct {
				done:   bool,
				result: nbio.Poll_Result,
				ready:  nbio.Poll_Events,
			}
			dual, send_only: State
			nbio.poll_poly(a, {.Receive, .Send}, &dual, proc(op: ^nbio.Operation, s: ^State) {
				s.done   = true
				s.result = op.poll.result
				s.ready  = op.poll.ready
			}, 5 * time.Second)
			nbio.poll_poly(a, {.Send}, &send_only, proc(op: ^nbio.Operation, s: ^State) {
				s.done   = true
				s.result = op.poll.result
				s.ready  = op.poll.ready
			}, 5 * time.Second)
			ev(t, nbio.tick(0), nil)

			msg := [1]byte{'x'}
			_, serr := net.send_tcp(b, msg[:])
			ev(t, serr, nil)
			for !dual.done {
				ev(t, nbio.tick(), nil)
			}
			ev(t, dual.result, nbio.Poll_Result.Ready)
			ev(t, dual.ready, nbio.Poll_Events{.Receive})
			e(t, !send_only.done)

			drained := 0
			for drained < filled {
				n, derr := net.recv_tcp(b, chunk)
				if derr == .Would_Block {
					time.sleep(time.Millisecond)
					continue
				}
				ev(t, derr, nil)
				drained += n
			}
			for !send_only.done {
				ev(t, nbio.tick(), nil)
			}
			ev(t, send_only.result, nbio.Poll_Result.Ready)
			ev(t, send_only.ready, nbio.Poll_Events{.Send})

			nbio.close(a)
			nbio.close(b)
			ev(t, nbio.run(), nil)
		}
	}
}

@(test)
vectored :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)

		to_send := [?][]byte{
			{'H', 'e', 'l', 'l'},
			{'o', 'p', 'e'},
			{'!'},
		}

		to_recv := [?][]byte{
			{0, 0, 0, 0},
			{0, 0, 0},
			{0},
		}

		// Server
		{
			nbio.accept_poly2(sock, t, &to_send, on_accept)

			on_accept :: proc(op: ^nbio.Operation, t: ^testing.T, to_send: ^[3][]byte) {
				ev(t, op.accept.err, nil)
				e(t, op.accept.client != 0)
				to_send_copy := to_send^[:]
				nbio.send_poly3(op.accept.client, to_send_copy, t, op.accept.socket, to_send, on_send)
			}

			on_send :: proc(op: ^nbio.Operation, t: ^testing.T, server: net.TCP_Socket, to_send: ^[3][]byte) {
				ev(t, op.send.err, nil)
				ev(t, op.send.sent, 8)

				expected := to_send^
				for buf, i in expected {
					ev(t, string(op.send.bufs[i]), string(buf))
				}

				nbio.close(op.send.socket.(net.TCP_Socket))
				nbio.close(server)
			}
		}

		// Client
		{
			nbio.dial_poly3(ep, t, &to_recv, &to_send, on_dial)

			on_dial :: proc(op: ^nbio.Operation, t: ^testing.T, to_recv: ^[3][]byte, expected: ^[3][]byte) {
				ev(t, op.dial.err, nil)

				to_recv_copy := to_recv^[:]
				nbio.recv_poly2(op.dial.socket, to_recv_copy, t, expected, on_recv, all=true)
			}

			on_recv :: proc(op: ^nbio.Operation, t: ^testing.T, expected: ^[3][]byte) {
				ev(t, op.recv.err, nil)
				ev(t, op.recv.received, 8)

				expected := expected^[:]
				for buf, i in expected {
					ev(t, string(op.recv.bufs[i]), string(buf))
				}

				nbio.close(op.recv.socket.(net.TCP_Socket))
			}
		}

		ev(t, nbio.run(), nil)
	}
}


@(test)
vectored_heap_fallback :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)

		to_send := [5][]byte{
			{'a', 'b'},
			{'c', 'd', 'e'},
			{'f'},
			{'g', 'h', 'i', 'j'},
			{'k', 'l', 'm'},
		}

		to_recv := [5][]byte{
			{0, 0},
			{0, 0, 0},
			{0},
			{0, 0, 0, 0},
			{0, 0, 0},
		}

		// Server
		{
			nbio.accept_poly2(sock, t, &to_send, on_accept)

			on_accept :: proc(op: ^nbio.Operation, t: ^testing.T, to_send: ^[5][]byte) {
				ev(t, op.accept.err, nil)
				e(t, op.accept.client != 0)
				nbio.send_poly3(op.accept.client, to_send^[:], t, op.accept.socket, to_send, on_send)
			}

			on_send :: proc(op: ^nbio.Operation, t: ^testing.T, server: net.TCP_Socket, to_send: ^[5][]byte) {
				ev(t, op.send.err, nil)
				ev(t, op.send.sent, 13)
				ev(t, len(op.send.bufs), 5)

				for buf, i in to_send^ {
					ev(t, string(op.send.bufs[i]), string(buf))
				}

				nbio.close(op.send.socket.(net.TCP_Socket))
				nbio.close(server)
			}
		}

		// Client
		{
			nbio.dial_poly3(ep, t, &to_recv, &to_send, on_dial)

			on_dial :: proc(op: ^nbio.Operation, t: ^testing.T, to_recv: ^[5][]byte, expected: ^[5][]byte) {
				ev(t, op.dial.err, nil)
				nbio.recv_poly2(op.dial.socket, to_recv^[:], t, expected, on_recv, all=true)
			}

			on_recv :: proc(op: ^nbio.Operation, t: ^testing.T, expected: ^[5][]byte) {
				ev(t, op.recv.err, nil)
				ev(t, op.recv.received, 13)
				ev(t, len(op.recv.bufs), 5)

				for buf, i in expected^ {
					ev(t, string(op.recv.bufs[i]), string(buf))
				}

				nbio.close(op.recv.socket.(net.TCP_Socket))
			}
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
concurrent_recv_and_send_same_socket :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)

		State :: struct {
			server_sock: net.TCP_Socket,
			a_send:      [16]byte,
			a_recv:      [16]byte,
			b_send:      [16]byte,
			b_recv:      [16]byte,
			done_count:  int,
		}
		state := State{
			server_sock = sock,
			a_send      = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16},
			b_send      = {16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1},
		}

		nbio.accept_poly2(sock, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.accept.err, nil)
			nbio.recv_poly2(op.accept.client, {s.a_recv[:]}, t, s, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
				ev(t, op.recv.err, nil)
				ev(t, op.recv.received, len(s.b_send))
				ev(t, s.a_recv, s.b_send)
				s.done_count += 1
				if s.done_count == 2 {
					nbio.close(op.recv.socket.(net.TCP_Socket))
					nbio.close(s.server_sock)
				}
			}, all = true)
			nbio.send_poly2(op.accept.client, {s.a_send[:]}, t, s, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
				ev(t, op.send.err, nil)
				ev(t, op.send.sent, len(s.a_send))
				s.done_count += 1
				if s.done_count == 2 {
					nbio.close(op.send.socket.(net.TCP_Socket))
					nbio.close(s.server_sock)
				}
			}, all = true)
		})

		client_done := 0
		nbio.dial_poly3(ep, t, &state, &client_done, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State, cd: ^int) {
			ev(t, op.dial.err, nil)
			nbio.recv_poly3(op.dial.socket, {s.b_recv[:]}, t, s, cd, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State, cd: ^int) {
				ev(t, op.recv.err, nil)
				ev(t, op.recv.received, len(s.a_send))
				ev(t, s.b_recv, s.a_send)
				cd^ += 1
				if cd^ == 2 {
					nbio.close(op.recv.socket.(net.TCP_Socket))
				}
			}, all = true)
			nbio.send_poly3(op.dial.socket, {s.b_send[:]}, t, s, cd, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State, cd: ^int) {
				ev(t, op.send.err, nil)
				ev(t, op.send.sent, len(s.b_send))
				cd^ += 1
				if cd^ == 2 {
					nbio.close(op.send.socket.(net.TCP_Socket))
				}
			}, all = true)
		})

		ev(t, nbio.run(), nil)
		ev(t, state.done_count, 2)
		ev(t, client_done, 2)
	}
}

@(test)
remove_bundled_ops_same_fd :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		// Test removing head (0), middle (1), and tail (2) of 3 accepts on the same socket.
		for remove_idx in 0 ..< 3 {
			sock, ep := open_next_available_local_port(t)

			State :: struct {
				accepted: int,
				bad:      bool,
			}
			state: State

			ops: [3]^nbio.Operation
			for i in 0 ..< 3 {
				if i == remove_idx {
					ops[i] = nbio.accept_poly(sock, &state, proc(op: ^nbio.Operation, s: ^State) {
						s.bad = true
						if op.accept.client != 0 {
							nbio.close(op.accept.client)
						}
					})
				} else {
					ops[i] = nbio.accept_poly2(sock, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
						ev(t, op.accept.err, nil)
						s.accepted += 1
						nbio.close(op.accept.client)
					})
				}
			}

			ev(t, nbio.tick(0), nil)
			nbio.remove(ops[remove_idx])
			ev(t, nbio.tick(0), nil)

			for _ in 0 ..< 2 {
				nbio.dial_poly(ep, t, proc(op: ^nbio.Operation, t: ^testing.T) {
					ev(t, op.dial.err, nil)
					nbio.close(op.dial.socket)
				})
			}

			ev(t, nbio.run(), nil)
			nbio.close(sock)
			ev(t, nbio.run(), nil)

			e(t, !state.bad)
			ev(t, state.accepted, 2)
		}
	}
}

@(test)
remove_sibling_from_callback_same_fd :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)

		State :: struct {
			ops:      [2]^nbio.Operation,
			accepted: int,
		}
		state: State

		// Both callbacks remove the other pending accept, so FIFO (Linux/BSD) and LIFO (Windows IOCP) work alike.
		on_accept :: proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.accept.err, nil)
			s.accepted += 1
			other := s.ops[1] if op == s.ops[0] else s.ops[0]
			nbio.remove(other)
			nbio.close(op.accept.client)
		}

		state.ops[0] = nbio.accept_poly2(sock, t, &state, on_accept)
		state.ops[1] = nbio.accept_poly2(sock, t, &state, on_accept)

		ev(t, nbio.tick(0), nil)

		nbio.dial_poly(ep, t, proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.dial.err, nil)
			nbio.close(op.dial.socket)
		})

		ev(t, nbio.run(), nil)
		nbio.close(sock)
		ev(t, nbio.run(), nil)

		ev(t, state.accepted, 1)
	}
}

@(test)
recv_timeout_and_early_disarm :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)

		State :: struct {
			server:    net.TCP_Socket,
			timed_out: bool,
			early_ok:  bool,
			buf:       [16]byte,
		}
		state := State{server = sock}

		nbio.accept_poly2(sock, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.accept.err, nil)
			nbio.recv_poly2(op.accept.client, {s.buf[:]}, t, s, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
				ev(t, op.recv.err, nbio.Recv_Error(net.TCP_Recv_Error.Timeout))
				s.timed_out = true
				nbio.close(op.recv.socket.(net.TCP_Socket))
			}, timeout = 15 * time.Millisecond)
		})

		nbio.dial_poly(ep, t, proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.dial.err, nil)
			nbio.timeout_poly(40 * time.Millisecond, op.dial.socket, proc(_: ^nbio.Operation, sock: net.TCP_Socket) {
				nbio.close(sock)
			})
		})

		ev(t, nbio.run(), nil)
		e(t, state.timed_out)

		// Recv with long timeout where peer sends immediately -> disarms timeout cleanly.
		nbio.accept_poly2(sock, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.accept.err, nil)
			nbio.recv_poly2(op.accept.client, {s.buf[:]}, t, s, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
				ev(t, op.recv.err, nil)
				ev(t, op.recv.received, 4)
				ev(t, string(s.buf[:4]), "ping")
				s.early_ok = true
				nbio.close(op.recv.socket.(net.TCP_Socket))
				nbio.close(s.server)
			}, timeout = 2 * time.Second)
		})

		msg := [4]byte{'p', 'i', 'n', 'g'}
		nbio.dial_poly2(ep, t, &msg, proc(op: ^nbio.Operation, t: ^testing.T, msg: ^[4]byte) {
			ev(t, op.dial.err, nil)
			nbio.send_poly(op.dial.socket, {msg[:]}, t, proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.send.err, nil)
				nbio.close(op.send.socket.(net.TCP_Socket))
			})
		})

		ev(t, nbio.run(), nil)
		e(t, state.early_ok)
	}
}

@(test)
send_timeout_and_remove_inflight :: proc(t: ^testing.T) {
	when ODIN_OS == .Windows {
		// Windows AFD dynamically buffers overlapped WSASend on loopback even after
		// SO_SNDBUF/SO_RCVBUF are shrunk and synchronous send() returns WSAEWOULDBLOCK,
		// so send backpressure timeouts cannot be forced reliably on loopback.
		return
	}
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		chunk, merr := make([]byte, 1 * mem.Megabyte)
		ev(t, merr, nil)
		defer delete(chunk)

		sock, ep := open_next_available_local_port(t)
		// Set Receive_Buffer_Size before accept so the initial TCP receive window stays small.
		_ = net.set_option(sock, .Receive_Buffer_Size, 32 * 1024)

		server_client: net.TCP_Socket
		client_sock: net.TCP_Socket
		nbio.accept_poly2(sock, t, &server_client, proc(op: ^nbio.Operation, t: ^testing.T, sc: ^net.TCP_Socket) {
			ev(t, op.accept.err, nil)
			sc^ = op.accept.client
		})
		nbio.dial_poly2(ep, t, &client_sock, proc(op: ^nbio.Operation, t: ^testing.T, cs: ^net.TCP_Socket) {
			ev(t, op.dial.err, nil)
			cs^ = op.dial.socket
		})
		ev(t, nbio.run(), nil)
		e(t, server_client != 0)
		e(t, client_sock != 0)

		// Explicitly shrink both socket buffers so the 1 MiB send cannot drain into OS buffers
		// before the 15 ms timeout.
		_ = net.set_option(client_sock, .Send_Buffer_Size, 32 * 1024)
		_ = net.set_option(server_client, .Receive_Buffer_Size, 32 * 1024)
		net.set_blocking(client_sock, false)
		// Saturate both client send buffer and server recv buffer (loopback drains asynchronously).
		fill := chunk[:32 * 1024]
		for _ in 0 ..< 16 {
			for _ in 0 ..< 1024 {
				_, serr := net.send(client_sock, fill)
				if serr == .Would_Block {
					break
				}
			}
			time.sleep(2 * time.Millisecond)
			if _, serr := net.send(client_sock, fill); serr == .Would_Block {
				break
			}
		}

		canceled_called := false
		canceled_send := nbio.send_poly(client_sock, {chunk}, &canceled_called, proc(op: ^nbio.Operation, called: ^bool) {
			if op.canceled {
				called^ = true
			}
		}, all = true)
		ev(t, nbio.tick(0), nil)
		nbio.cancel(canceled_send)

		timed_out := false
		nbio.send_poly2(client_sock, {chunk}, t, &timed_out, proc(op: ^nbio.Operation, t: ^testing.T, timed_out: ^bool) {
			ev(t, op.send.err, nbio.Send_Error(net.TCP_Send_Error.Timeout))
			timed_out^ = true
		}, all = true, timeout = 15 * time.Millisecond)

		ev(t, nbio.run(), nil)
		nbio.close(client_sock)
		nbio.close(server_client)
		nbio.close(sock)
		ev(t, nbio.run(), nil)

		e(t, canceled_called)
		e(t, timed_out)
	}
}

@(test)
large_tcp_send_recv_all_and_partial :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		SIZE :: 4 * mem.Megabyte
		send_buf, serr := make([]byte, SIZE)
		ev(t, serr, nil)
		defer delete(send_buf)
		recv_buf, rerr := make([]byte, SIZE)
		ev(t, rerr, nil)
		defer delete(recv_buf)

		for i in 0 ..< SIZE {
			send_buf[i] = byte(i * 31 + 7)
		}

		sock, ep := open_next_available_local_port(t)

		State :: struct {
			server:   net.TCP_Socket,
			send_buf: []byte,
			recv_buf: []byte,
			sent_ok:  bool,
			recv_ok:  bool,
		}
		state := State{server = sock, send_buf = send_buf, recv_buf = recv_buf}

		nbio.accept_poly2(sock, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.accept.err, nil)
			nbio.recv_poly2(op.accept.client, {s.recv_buf}, t, s, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
				ev(t, op.recv.err, nil)
				ev(t, op.recv.received, SIZE)
				e(t, mem.compare(s.recv_buf, s.send_buf) == 0)
				s.recv_ok = true
				nbio.close(op.recv.socket.(net.TCP_Socket))
			}, all = true)
		})

		nbio.dial_poly2(ep, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.dial.err, nil)
			nbio.send_poly2(op.dial.socket, {s.send_buf}, t, s, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
				ev(t, op.send.err, nil)
				ev(t, op.send.sent, SIZE)
				s.sent_ok = true
				nbio.close(op.send.socket.(net.TCP_Socket))
			}, all = true)
		})

		ev(t, nbio.run(), nil)
		e(t, state.sent_ok)
		e(t, state.recv_ok)

		// Verify recv(all=false) completes with partial data instead of waiting for full buffer.
		partial_ok := false
		nbio.accept_poly3(sock, t, &state, &partial_ok, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State, pok: ^bool) {
			ev(t, op.accept.err, nil)
			nbio.recv_poly3(op.accept.client, {s.recv_buf[:65536]}, t, s, pok, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State, pok: ^bool) {
				ev(t, op.recv.err, nil)
				ev(t, op.recv.received, 5)
				ev(t, string(s.recv_buf[:5]), "hello")
				pok^ = true
				nbio.close(op.recv.socket.(net.TCP_Socket))
				nbio.close(s.server)
			}, all = false)
		})

		small := [5]byte{'h', 'e', 'l', 'l', 'o'}
		nbio.dial_poly2(ep, t, &small, proc(op: ^nbio.Operation, t: ^testing.T, small: ^[5]byte) {
			ev(t, op.dial.err, nil)
			nbio.send_poly(op.dial.socket, {small[:]}, t, proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.send.err, nil)
				ev(t, op.send.sent, 5)
				nbio.close(op.send.socket.(net.TCP_Socket))
			})
		})

		ev(t, nbio.run(), nil)
		e(t, partial_ok)
	}
}

@(test)
udp_source_vectored_and_ipv6 :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		addrs := [2]net.Address{net.IP4_Loopback, net.IP6_Loopback}
		for addr in addrs {
			family := net.family_from_endpoint({addr, 0})
			server, serr := nbio.create_udp_socket(family)
			ev(t, serr, nil)
			ev(t, nbio.bind(server, {addr, 0}), nil)
			server_ep, seperr := nbio.bound_endpoint(server)
			ev(t, seperr, nil)

			client, cerr := nbio.create_udp_socket(family)
			ev(t, cerr, nil)
			ev(t, nbio.bind(client, {addr, 0}), nil)
			client_ep, ceperr := nbio.bound_endpoint(client)
			ev(t, ceperr, nil)

			p1 := [3]byte{'a', 'b', 'c'}
			p2 := [3]byte{'d', 'e', 'f'}
			r1: [3]byte
			r2: [3]byte

			State :: struct {
				expected_source: net.Endpoint,
				r1:              ^[3]byte,
				r2:              ^[3]byte,
				done:            bool,
			}
			state := State{expected_source = client_ep, r1 = &r1, r2 = &r2}

			nbio.recv_poly2(server, {r1[:], r2[:]}, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
				ev(t, op.recv.err, nil)
				ev(t, op.recv.received, 6)
				ev(t, op.recv.source, s.expected_source)
				ev(t, string(s.r1[:]), "abc")
				ev(t, string(s.r2[:]), "def")
				s.done = true
				nbio.close(op.recv.socket.(net.UDP_Socket))
			})

			nbio.send_poly(client, {p1[:], p2[:]}, t, proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.send.err, nil)
				ev(t, op.send.sent, 6)
				nbio.close(op.send.socket.(net.UDP_Socket))
			}, endpoint = server_ep)

			ev(t, nbio.run(), nil)
			e(t, state.done)
		}
	}
}

@(test)
dial_errors_and_send_closed_peer :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		// 1. Port 0 -> Port_Required.
		port_err_ok := false
		nbio.dial_poly2({net.IP4_Loopback, 0}, t, &port_err_ok, proc(op: ^nbio.Operation, t: ^testing.T, ok: ^bool) {
			ev(t, op.dial.err, net.Network_Error(net.Dial_Error.Port_Required))
			ok^ = true
		})
		ev(t, nbio.run(), nil)
		e(t, port_err_ok)

		// 2. Dial a bound-but-not-listening port -> Refused (keeping socket open prevents port reuse/self-connect).
		bound_sock, cerr := nbio.create_tcp_socket(.IP4)
		ev(t, cerr, nil)
		ev(t, nbio.bind(bound_sock, {net.IP4_Loopback, 0}), nil)
		ep, eperr := nbio.bound_endpoint(bound_sock)
		ev(t, eperr, nil)

		refused_ok := false
		nbio.dial_poly2(ep, t, &refused_ok, proc(op: ^nbio.Operation, t: ^testing.T, ok: ^bool) {
			e(t, op.dial.err != nil)
			ok^ = true
		})
		ev(t, nbio.run(), nil)
		nbio.close(bound_sock)
		ev(t, nbio.run(), nil)
		e(t, refused_ok)

		// 3. Send to closed peer must return an error rather than crashing with SIGPIPE.
		sock, ep2 := open_next_available_local_port(t)
		nbio.accept_poly(sock, t, proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.accept.err, nil)
			nbio.close(op.accept.client)
			nbio.close(op.accept.socket)
		})

		got_err := false
		payload: [1024]byte
		nbio.dial_poly3(ep2, t, &payload, &got_err, proc(op: ^nbio.Operation, t: ^testing.T, payload: ^[1024]byte, got_err: ^bool) {
			ev(t, op.dial.err, nil)
			try_send :: proc(op: ^nbio.Operation, payload: ^[1024]byte, got_err: ^bool) {
				sock := op.send.socket.(net.TCP_Socket)
				if op.send.err != nil {
					got_err^ = true
					nbio.close(sock)
					return
				}
				nbio.send_poly2(sock, {payload[:]}, payload, got_err, try_send)
			}
			nbio.timeout_poly3(10 * time.Millisecond, op.dial.socket, payload, got_err, proc(_: ^nbio.Operation, sock: net.TCP_Socket, payload: ^[1024]byte, got_err: ^bool) {
				nbio.send_poly2(sock, {payload[:]}, payload, got_err, try_send)
			})
		})

		ev(t, nbio.run(), nil)
		e(t, got_err)
	}
}

@(test)
dial_retry_fd_reuse :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		// Bound-but-not-listening port causes async dial refusal (SO_ERROR -> close).
		refused_sock, rerr := nbio.create_tcp_socket(.IP4)
		ev(t, rerr, nil)
		ev(t, nbio.bind(refused_sock, {net.IP4_Loopback, 0}), nil)
		refused_ep, reperr := nbio.bound_endpoint(refused_sock)
		ev(t, reperr, nil)

		ok_sock, ok_ep := open_next_available_local_port(t)

		State :: struct {
			ok_ep:      net.Endpoint,
			accepted:   bool,
			retry_done: bool,
		}
		state := State{ok_ep = ok_ep}

		nbio.accept_poly2(ok_sock, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.accept.err, nil)
			s.accepted = true
			nbio.close(op.accept.client)
		})

		// Immediately retry dial inside the failure callback so the kernel reuses the closed fd.
		nbio.dial_poly2(refused_ep, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			e(t, op.dial.err != nil)
			nbio.dial_poly2(s.ok_ep, t, s, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
				ev(t, op.dial.err, nil)
				s.retry_done = true
				nbio.close(op.dial.socket)
			})
		})

		ev(t, nbio.run(), nil)
		nbio.close(refused_sock)
		nbio.close(ok_sock)
		ev(t, nbio.run(), nil)

		e(t, state.accepted)
		e(t, state.retry_done)
	}
}

@(test)
poll_invalid_fd_remove_sibling :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		State :: struct {
			second:      ^nbio.Operation,
			first_done:  bool,
			second_bad:  bool,
		}
		state: State

		bad := net.TCP_Socket(-1)
		nbio.poll_poly2(bad, {.Receive}, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			e(t, op.poll.result != .Ready)
			s.first_done = true
			nbio.remove(s.second)
		})
		state.second = nbio.poll_poly(bad, {.Receive}, &state, proc(_: ^nbio.Operation, s: ^State) {
			s.second_bad = true
		})

		ev(t, nbio.run(), nil)
		e(t, state.first_done)
		e(t, !state.second_bad)
	}
}

@(test)
callback_submitted_op_waits_for_next_tick :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)

		server_client: net.TCP_Socket
		client_sock: net.TCP_Socket
		nbio.accept_poly2(sock, t, &server_client, proc(op: ^nbio.Operation, t: ^testing.T, sc: ^net.TCP_Socket) {
			ev(t, op.accept.err, nil)
			sc^ = op.accept.client
		})
		nbio.dial_poly2(ep, t, &client_sock, proc(op: ^nbio.Operation, t: ^testing.T, cs: ^net.TCP_Socket) {
			ev(t, op.dial.err, nil)
			cs^ = op.dial.socket
		})
		ev(t, nbio.run(), nil)

		State :: struct {
			buf:           [4]byte,
			recv_done:     bool,
			new_poll_done: bool,
			poll_result:   nbio.Poll_Result,
		}
		state: State

		// Watch both read (blocked) and write (ready) on server_client, then make read ready.
		nbio.recv_poly2(server_client, {state.buf[:]}, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.recv.err, nil)
			ev(t, op.recv.received, 4)
			s.recv_done = true
			nbio.poll_poly(op.recv.socket, {.Send}, s, proc(op: ^nbio.Operation, s: ^State) {
				s.poll_result = op.poll.result
				s.new_poll_done = true
			})
		})
		// Ensure recv is registered with the kernel before sending data.
		ev(t, nbio.tick(0), nil)

		first_write_poll_done := false
		nbio.poll_poly(server_client, {.Send}, &first_write_poll_done, proc(_: ^nbio.Operation, done: ^bool) {
			done^ = true
		})

		msg := [4]byte{'p', 'i', 'n', 'g'}
		sent, serr := net.send(client_sock, msg[:])
		ev(t, serr, nil)
		ev(t, sent, 4)

		for !state.recv_done {
			ev(t, nbio.tick(), nil)
		}
		// On non-IOCP backends, a poll submitted inside recv's callback must wait for a later tick.
		// (Windows IOCP can route recv via shared-IOCP completed_oob before GetQueuedCompletionStatusEx in the same tick.)
		if nbio.backend() != .IOCP {
			e(t, !state.new_poll_done)
		}

		ev(t, nbio.run(), nil)
		e(t, first_write_poll_done)
		e(t, state.new_poll_done)
		ev(t, state.poll_result, nbio.Poll_Result.Ready)

		nbio.close(client_sock)
		nbio.close(server_client)
		nbio.close(sock)
		ev(t, nbio.run(), nil)
	}
}

@(test)
udp_zero_byte_send_recv :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		server, serr := nbio.create_udp_socket(.IP4)
		ev(t, serr, nil)
		ev(t, nbio.bind(server, {net.IP4_Loopback, 0}), nil)
		server_ep, seperr := nbio.bound_endpoint(server)
		ev(t, seperr, nil)

		client, cerr := nbio.create_udp_socket(.IP4)
		ev(t, cerr, nil)

		recv_buf: [1]byte
		recv_done := false
		nbio.recv_poly2(server, {recv_buf[:]}, t, &recv_done, proc(op: ^nbio.Operation, t: ^testing.T, done: ^bool) {
			ev(t, op.recv.err, nil)
			ev(t, op.recv.received, 0)
			done^ = true
			nbio.close(op.recv.socket.(net.UDP_Socket))
		}, timeout = 2 * time.Second)

		send_done := false
		nbio.send_poly2(client, {{}}, t, &send_done, proc(op: ^nbio.Operation, t: ^testing.T, done: ^bool) {
			ev(t, op.send.err, nil)
			ev(t, op.send.sent, 0)
			done^ = true
			nbio.close(op.send.socket.(net.UDP_Socket))
		}, endpoint = server_ep)

		ev(t, nbio.run(), nil)
		e(t, send_done)
		e(t, recv_done)
	}
}

@(test)
queued_send_all_preserves_order :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		if nbio.backend() != .EPoll {
			return
		}

		CHUNK :: 1 * mem.Megabyte
		prefill_chunk, merr0 := make([]byte, CHUNK)
		ev(t, merr0, nil)
		defer delete(prefill_chunk)
		mem.set(raw_data(prefill_chunk), 0xAA, len(prefill_chunk))

		buf1, merr1 := make([]byte, 2 * mem.Megabyte)
		ev(t, merr1, nil)
		defer delete(buf1)
		mem.set(raw_data(buf1), 0x11, len(buf1))

		buf2, merr2 := make([]byte, 2 * mem.Megabyte)
		ev(t, merr2, nil)
		defer delete(buf2)
		mem.set(raw_data(buf2), 0x22, len(buf2))

		sock, ep := open_next_available_local_port(t)

		server_client: net.TCP_Socket
		client_sock: net.TCP_Socket
		nbio.accept_poly2(sock, t, &server_client, proc(op: ^nbio.Operation, t: ^testing.T, sc: ^net.TCP_Socket) {
			ev(t, op.accept.err, nil)
			sc^ = op.accept.client
		})
		nbio.dial_poly2(ep, t, &client_sock, proc(op: ^nbio.Operation, t: ^testing.T, cs: ^net.TCP_Socket) {
			ev(t, op.dial.err, nil)
			cs^ = op.dial.socket
		})
		ev(t, nbio.run(), nil)

		net.set_blocking(client_sock, false)
		prefill_total := 0
		for _ in 0 ..< 1024 {
			sent, serr := net.send(client_sock, prefill_chunk)
			prefill_total += sent
			if serr == .Would_Block {
				break
			}
			ev(t, serr, nil)
		}

		State :: struct {
			prefill_total: int,
			part1_len:     int,
			part2_len:     int,
			received:      int,
			order_ok:      bool,
			sends_done:    int,
			recv_done:     bool,
			recv_chunk:    [65536]byte,
		}
		state := State{
			prefill_total = prefill_total,
			part1_len     = len(buf1),
			part2_len     = len(buf2),
			order_ok      = true,
		}

		nbio.send_poly2(client_sock, {buf1}, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.send.err, nil)
			ev(t, op.send.sent, s.part1_len)
			s.sends_done += 1
		}, all = true)
		nbio.send_poly2(client_sock, {buf2}, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.send.err, nil)
			ev(t, op.send.sent, s.part2_len)
			s.sends_done += 1
		}, all = true)

		on_recv :: proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.recv.err, nil)
			if op.recv.received == 0 {
				s.recv_done = true
				return
			}
			for i in 0 ..< op.recv.received {
				pos := s.received + i
				expected: byte
				if pos < s.prefill_total {
					expected = 0xAA
				} else if pos < s.prefill_total + s.part1_len {
					expected = 0x11
				} else {
					expected = 0x22
				}
				if s.recv_chunk[i] != expected {
					s.order_ok = false
					break
				}
			}
			s.received += op.recv.received
			if s.received >= s.prefill_total + s.part1_len + s.part2_len {
				s.recv_done = true
				return
			}
			nbio.recv_poly2(op.recv.socket, {s.recv_chunk[:]}, t, s, on_recv)
		}
		nbio.recv_poly2(server_client, {state.recv_chunk[:]}, t, &state, on_recv)

		ev(t, nbio.run(), nil)
		ev(t, state.sends_done, 2)
		e(t, state.recv_done)
		ev(t, state.received, state.prefill_total + state.part1_len + state.part2_len)
		e(t, state.order_ok)

		nbio.close(client_sock)
		nbio.close(server_client)
		nbio.close(sock)
		ev(t, nbio.run(), nil)
	}
}

@(test)
close_with_pending_op_and_fd_reuse :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		if nbio.backend() != .EPoll {
			return
		}

		sock1, _ := open_next_available_local_port(t)
		old_accept_errored := false
		nbio.accept_poly2(sock1, t, &old_accept_errored, proc(op: ^nbio.Operation, t: ^testing.T, errored: ^bool) {
			e(t, op.accept.err != nil)
			errored^ = true
		})
		ev(t, nbio.tick(0), nil)

		// Close without removing the pending accept; epoll must fail it and forget the fd.
		nbio.close_poly(sock1, t, proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.close.err, nil)
		})
		ev(t, nbio.run(), nil)
		e(t, old_accept_errored)

		// Re-open a fresh listener (typically reusing the same fd) and verify accept + dial work.
		sock2, ep2 := open_next_available_local_port(t)
		accepted := false
		dialed := false
		nbio.accept_poly2(sock2, t, &accepted, proc(op: ^nbio.Operation, t: ^testing.T, accepted: ^bool) {
			ev(t, op.accept.err, nil)
			accepted^ = true
			nbio.close(op.accept.client)
			nbio.close(op.accept.socket)
		})
		nbio.dial_poly2(ep2, t, &dialed, proc(op: ^nbio.Operation, t: ^testing.T, dialed: ^bool) {
			ev(t, op.dial.err, nil)
			dialed^ = true
			nbio.close(op.dial.socket)
		})
		ev(t, nbio.run(), nil)
		e(t, accepted)
		e(t, dialed)
	}
}

@(test)
remove_sendfile_while_blocked :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		FILENAME :: "test_nbio_remove_sendfile_blocked"
		chunk, merr := make([]byte, 1 * mem.Megabyte)
		ev(t, merr, nil)
		defer delete(chunk)

		fh, oerr := nbio.open_sync(FILENAME, mode = {.Read, .Write, .Create, .Trunc})
		ev(t, oerr, nil)
		defer os.remove(FILENAME)

		nbio.write_poly(fh, 0, chunk, t, proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.write.err, nil)
			ev(t, op.write.written, len(op.write.buf))
		}, all = true)
		ev(t, nbio.run(), nil)

		sock, ep := open_next_available_local_port(t)
		server_client: net.TCP_Socket
		client_sock: net.TCP_Socket
		nbio.accept_poly2(sock, t, &server_client, proc(op: ^nbio.Operation, t: ^testing.T, sc: ^net.TCP_Socket) {
			ev(t, op.accept.err, nil)
			sc^ = op.accept.client
		})
		nbio.dial_poly2(ep, t, &client_sock, proc(op: ^nbio.Operation, t: ^testing.T, cs: ^net.TCP_Socket) {
			ev(t, op.dial.err, nil)
			cs^ = op.dial.socket
		})
		ev(t, nbio.run(), nil)

		net.set_blocking(client_sock, false)
		for _ in 0 ..< 16 {
			for _ in 0 ..< 1024 {
				_, serr := net.send(client_sock, chunk)
				if serr == .Would_Block {
					break
				}
			}
			time.sleep(2 * time.Millisecond)
			if _, serr := net.send(client_sock, chunk); serr == .Would_Block {
				break
			}
		}

		bad := false
		sf := nbio.sendfile_poly(client_sock, fh, &bad, proc(_: ^nbio.Operation, bad: ^bool) {
			bad^ = true
		})
		ev(t, nbio.tick(0), nil)
		nbio.remove(sf)

		nbio.close(client_sock)
		nbio.close(server_client)
		nbio.close(sock)
		nbio.close(fh)
		ev(t, nbio.run(), nil)
		e(t, !bad)
	}
}

@(test)
long_timeout_and_partial_recv_all_timeout :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)

		// 1. A >1s timeout (5s) on a pending op must wait cleanly (tests timespec sec+nsec >= 1s)
		// and disarm cleanly when cancelled/completed early.
		server_client: net.TCP_Socket
		client_sock: net.TCP_Socket
		nbio.accept_poly2(sock, t, &server_client, proc(op: ^nbio.Operation, t: ^testing.T, sc: ^net.TCP_Socket) {
			ev(t, op.accept.err, nil)
			sc^ = op.accept.client
		}, timeout = 5 * time.Second)
		nbio.dial_poly2(ep, t, &client_sock, proc(op: ^nbio.Operation, t: ^testing.T, cs: ^net.TCP_Socket) {
			ev(t, op.dial.err, nil)
			cs^ = op.dial.socket
		}, timeout = 5 * time.Second)
		ev(t, nbio.run(), nil)

		// Keep a 5s timer armed while ticking on a short wait, then cancel it.
		long_fired := false
		long_canceled := false
		long_recv_buf: [16]byte
		long_recv := nbio.recv_poly2(server_client, {long_recv_buf[:]}, &long_fired, &long_canceled, proc(op: ^nbio.Operation, fired: ^bool, canceled: ^bool) {
			if op.canceled {
				canceled^ = true
			} else {
				fired^ = true
			}
		}, timeout = 5 * time.Second)
		ev(t, nbio.tick(10 * time.Millisecond), nil)
		e(t, !long_fired)
		e(t, !long_canceled)
		nbio.cancel(long_recv)
		ev(t, nbio.run(), nil)
		e(t, !long_fired)
		e(t, long_canceled)

		// 2. Multi-chunk recv(all = true) receives partial bytes (5 of 64), then times out with original deadline.
		Partial_State :: struct {
			buf:       [64]byte,
			received:  int,
			timed_out: bool,
		}
		pstate: Partial_State
		nbio.recv_poly2(server_client, {pstate.buf[:]}, t, &pstate, proc(op: ^nbio.Operation, t: ^testing.T, s: ^Partial_State) {
			ev(t, op.recv.err, nbio.Recv_Error(net.TCP_Recv_Error.Timeout))
			s.received = op.recv.received
			s.timed_out = true
		}, all = true, timeout = 25 * time.Millisecond)

		part := [5]byte{'h', 'e', 'l', 'l', 'o'}
		nbio.send_poly(client_sock, {part[:]}, t, proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.send.err, nil)
			ev(t, op.send.sent, 5)
		})

		ev(t, nbio.run(), nil)
		e(t, pstate.timed_out)
		ev(t, pstate.received, 5)
		ev(t, string(pstate.buf[:5]), "hello")

		nbio.close(client_sock)
		nbio.close(server_client)
		nbio.close(sock)
		ev(t, nbio.run(), nil)
	}
}

@(test)
single_tick_io_timeout_and_remove_all_bundled :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)

		// 1. Flush two bundled accepts on the same fd to the kernel, then remove both in the
		// same tick before any readiness event; a subsequent accept+dial must still work cleanly.
		bad_accept := false
		a1 := nbio.accept_poly(sock, &bad_accept, proc(_: ^nbio.Operation, bad: ^bool) {
			bad^ = true
		})
		a2 := nbio.accept_poly(sock, &bad_accept, proc(_: ^nbio.Operation, bad: ^bool) {
			bad^ = true
		})
		ev(t, nbio.tick(0), nil)
		nbio.remove(a1)
		nbio.remove(a2)
		ev(t, nbio.run(), nil)
		e(t, !bad_accept)

		server_client: net.TCP_Socket
		client_sock: net.TCP_Socket
		nbio.accept_poly2(sock, t, &server_client, proc(op: ^nbio.Operation, t: ^testing.T, sc: ^net.TCP_Socket) {
			ev(t, op.accept.err, nil)
			sc^ = op.accept.client
		})
		nbio.dial_poly2(ep, t, &client_sock, proc(op: ^nbio.Operation, t: ^testing.T, cs: ^net.TCP_Socket) {
			ev(t, op.dial.err, nil)
			cs^ = op.dial.socket
		})
		ev(t, nbio.run(), nil)
		e(t, !bad_accept)
		e(t, server_client != 0)
		e(t, client_sock != 0)

		// 2. A single blocking tick longer than an I/O op's timeout should deliver the timeout
		// callback in that tick on Linux/POSIX (IOCP CancelIoEx delivers asynchronously).
		buf: [16]byte
		timed_out := false
		nbio.recv_poly2(server_client, {buf[:]}, t, &timed_out, proc(op: ^nbio.Operation, t: ^testing.T, flag: ^bool) {
			ev(t, op.recv.err, nbio.Recv_Error(net.TCP_Recv_Error.Timeout))
			flag^ = true
		}, timeout = 15 * time.Millisecond)

		ev(t, nbio.tick(200 * time.Millisecond), nil)
		if nbio.backend() != .IOCP {
			e(t, timed_out)
		}
		ev(t, nbio.run(), nil)
		e(t, timed_out)

		nbio.close(client_sock)
		nbio.close(server_client)
		nbio.close(sock)
		ev(t, nbio.run(), nil)
	}
}
