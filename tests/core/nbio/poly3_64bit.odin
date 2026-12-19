#+build amd64, arm64, riscv64
package tests_nbio

import "core:nbio"
import "core:net"
import "core:os"
import "core:testing"
import "core:time"
import "core:log"

@(test)
immediate_remove_of_sendfile :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)

		// Server
		{
			nbio.accept_poly(sock, t, on_accept)

			on_accept :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.accept.err, nil)
				e(t, op.accept.client != 0)

				log.debugf("connection from: %v", op.accept.client_endpoint)
				nbio.open_poly3(#file, t, op.accept.socket, op.accept.client, on_open)
			}

			on_open :: proc(op: ^nbio.Operation, t: ^testing.T, server, client: net.TCP_Socket) {
				ev(t, op.open.err, nil)
				e(t, op.open.handle != 0)

				sendfile_op := nbio.sendfile_poly2(client, op.open.handle, t, server, on_sendfile)

				// oh no changed my mind.
				nbio.remove(sendfile_op)

				nbio.close(op.open.handle)
				nbio.close(client)
				nbio.close(server)
			}

			on_sendfile :: proc(op: ^nbio.Operation, t: ^testing.T, server: net.TCP_Socket) {
				log.error("on_sendfile shouldn't be called")
			}
		}

		// Client
		{
			nbio.dial_poly(ep, t, on_dial)

			on_dial :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.dial.err, nil)

				buf := make([]byte, 128, context.temp_allocator)
				nbio.recv_poly(op.dial.socket, {buf}, t, on_recv)
			}

			on_recv :: proc(op: ^nbio.Operation, t: ^testing.T) {
				// The server cancelled a sendfile that had already put bytes on the wire and
				// then closed, which ends the connection with a reset rather than gracefully
				// often enough that both have to be accepted here.
				if op.recv.err != nil {
					ev(t, op.recv.err, net.TCP_Recv_Error.Connection_Closed)
				}

				nbio.close(op.recv.socket.(net.TCP_Socket))
			}
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
immediate_remove_of_sendfile_without_stat :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		sock, ep := open_next_available_local_port(t)

		// Server
		{
			nbio.accept_poly(sock, t, on_accept)

			on_accept :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.accept.err, nil)
				e(t, op.accept.client != 0)

				log.debugf("connection from: %v", op.accept.client_endpoint)
				nbio.open_poly3(#file, t, op.accept.socket, op.accept.client, on_open)
			}

			on_open :: proc(op: ^nbio.Operation, t: ^testing.T, server, client: net.TCP_Socket) {
				ev(t, op.open.err, nil)
				e(t, op.open.handle != 0)

				nbio.stat_poly3(op.open.handle, t, server, client, on_stat)
			}

			on_stat :: proc(op: ^nbio.Operation, t: ^testing.T, server, client: net.TCP_Socket) {
				ev(t, op.stat.err, nil)

				sendfile_op := nbio.sendfile_poly2(client, op.stat.handle, t, server, on_sendfile, nbytes=int(op.stat.size))

				// oh no changed my mind.
				nbio.remove(sendfile_op)

				nbio.timeout_poly3(time.Millisecond * 10, op.stat.handle, client, server, proc(op: ^nbio.Operation, p1: nbio.Handle, p2, p3: net.TCP_Socket){
					nbio.close(p1)
					nbio.close(p2)
					nbio.close(p3)
				})
			}

			on_sendfile :: proc(op: ^nbio.Operation, t: ^testing.T, server: net.TCP_Socket) {
				log.error("on_sendfile shouldn't be called")
			}
		}

		// Client
		{
			nbio.dial_poly(ep, t, on_dial)

			on_dial :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.dial.err, nil)

				buf := make([]byte, 128, context.temp_allocator)
				nbio.recv_poly(op.dial.socket, {buf}, t, on_recv)
			}

			on_recv :: proc(op: ^nbio.Operation, t: ^testing.T) {
				// The server cancelled a sendfile that had already put bytes on the wire and
				// then closed, which ends the connection with a reset rather than gracefully
				// often enough that both have to be accepted here.
				if op.recv.err != nil {
					ev(t, op.recv.err, net.TCP_Recv_Error.Connection_Closed)
				}

				nbio.close(op.recv.socket.(net.TCP_Socket))
			}
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
sendfile :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		CONTENT :: #load(#file)

		sock, ep := open_next_available_local_port(t)

		// Server
		{
			nbio.accept_poly(sock, t, on_accept)

			on_accept :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.accept.err, nil)
				e(t, op.accept.client != 0)

				log.debugf("connection from: %v", op.accept.client_endpoint)
				nbio.open_poly3(#file, t, op.accept.socket, op.accept.client, on_open)
			}

			on_open :: proc(op: ^nbio.Operation, t: ^testing.T, server, client: net.TCP_Socket) {
				ev(t, op.open.err, nil)

				nbio.sendfile_poly2(client, op.open.handle, t, server, on_sendfile)
			}

			on_sendfile :: proc(op: ^nbio.Operation, t: ^testing.T, server: net.TCP_Socket) {
				ev(t, op.sendfile.err, nil)
				ev(t, op.sendfile.sent, len(CONTENT))

				nbio.close(op.sendfile.file)
				nbio.close(op.sendfile.socket)
				nbio.close(server)
			}
		}

		// Client
		{
			nbio.dial_poly(ep, t, on_dial)

			on_dial :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.dial.err, nil)

				buf := make([]byte, len(CONTENT), context.temp_allocator)
				nbio.recv_poly(op.dial.socket, {buf}, t, on_recv, all=true)
			}

			on_recv :: proc(op: ^nbio.Operation, t: ^testing.T) {
				ev(t, op.recv.err, nil)
				ev(t, op.recv.received, len(CONTENT))
				ev(t, string(op.recv.bufs[0]), string(CONTENT))

				nbio.close(op.recv.socket.(net.TCP_Socket))
			}
		}

		ev(t, nbio.run(), nil)
	}
}

@(test)
sendfile_offset_nbytes_progress_and_errors :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		FILE_SIZE :: 2 * 1024 * 1024
		OFFSET    :: 4096
		NBYTES    :: 1024 * 1024 + 12345

		data, derr := make([]byte, FILE_SIZE)
		ev(t, derr, nil)
		defer delete(data)
		for i in 0 ..< FILE_SIZE {
			data[i] = byte((i * 17 + 3) & 0xff)
		}

		FILENAME :: "test_sendfile_large"
		fh, oerr := nbio.open_sync(FILENAME, mode = {.Read, .Write, .Create, .Trunc})
		ev(t, oerr, nil)
		nbio.write_poly(fh, 0, data, t, proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.write.err, nil)
			ev(t, op.write.written, FILE_SIZE)
		}, all = true)
		ev(t, nbio.run(), nil)
		defer {
			nbio.close(fh)
			_ = nbio.run()
			os.remove(FILENAME)
		}

		sock, ep := open_next_available_local_port(t)
		recv_buf, rerr := make([]byte, NBYTES)
		ev(t, rerr, nil)
		defer delete(recv_buf)

		State :: struct {
			fh:        nbio.Handle,
			server:    net.TCP_Socket,
			recv_buf:  []byte,
			expected:  []byte,
			callbacks: int,
			send_done: bool,
			recv_done: bool,
		}
		state := State{
			fh       = fh,
			server   = sock,
			recv_buf = recv_buf,
			expected = data[OFFSET : OFFSET + NBYTES],
		}

		// 1. Large sendfile with non-zero offset, partial nbytes, and progress_updates.
		nbio.accept_poly2(sock, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.accept.err, nil)
			nbio.sendfile_poly2(op.accept.client, s.fh, t, s, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
				ev(t, op.sendfile.err, nil)
				s.callbacks += 1
				if op.sendfile.sent == op.sendfile.nbytes {
					ev(t, op.sendfile.sent, NBYTES)
					s.send_done = true
					nbio.close(op.sendfile.socket)
				}
			}, offset = OFFSET, nbytes = NBYTES, progress_updates = true)
		})

		nbio.dial_poly2(ep, t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.dial.err, nil)
			nbio.recv_poly2(op.dial.socket, {s.recv_buf}, t, s, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
				ev(t, op.recv.err, nil)
				ev(t, op.recv.received, NBYTES)
				ev(t, string(s.recv_buf), string(s.expected))
				s.recv_done = true
				nbio.close(op.recv.socket.(net.TCP_Socket))
			}, all = true)
		})

		ev(t, nbio.run(), nil)
		e(t, state.send_done)
		e(t, state.recv_done)
		e(t, state.callbacks >= 1)

		// 2. Sendfile with offset >= file size -> Invalid_Argument.
		bad_offset_ok := false
		nbio.accept_poly3(sock, t, fh, &bad_offset_ok, proc(op: ^nbio.Operation, t: ^testing.T, fh: nbio.Handle, ok: ^bool) {
			ev(t, op.accept.err, nil)
			nbio.sendfile_poly2(op.accept.client, fh, t, ok, proc(op: ^nbio.Operation, t: ^testing.T, ok: ^bool) {
				ev(t, op.sendfile.err, nbio.Send_File_Error(nbio.FS_Error.Invalid_Argument))
				ok^ = true
				nbio.close(op.sendfile.socket)
			}, offset = FILE_SIZE, progress_updates = true)
		})
		nbio.dial_poly(ep, t, proc(op: ^nbio.Operation, t: ^testing.T) {
			ev(t, op.dial.err, nil)
			nbio.close(op.dial.socket)
		})
		ev(t, nbio.run(), nil)
		e(t, bad_offset_ok)

		// 3. Sendfile timeout on saturated socket.
		sf_timed_out := false
		sf_server_client: net.TCP_Socket
		nbio.accept_poly2(sock, t, &sf_server_client, proc(op: ^nbio.Operation, t: ^testing.T, sc: ^net.TCP_Socket) {
			ev(t, op.accept.err, nil)
			sc^ = op.accept.client
		})
		nbio.dial_poly3(ep, t, fh, &sf_timed_out, proc(op: ^nbio.Operation, t: ^testing.T, fh: nbio.Handle, timed_out: ^bool) {
			ev(t, op.dial.err, nil)
			net.set_blocking(op.dial.socket, false)
			fill, _ := make([]byte, 1024 * 1024)
			defer delete(fill)
			for _ in 0 ..< 1024 {
				_, serr := net.send(op.dial.socket, fill)
				if serr == .Would_Block {
					break
				}
			}
			nbio.sendfile_poly2(op.dial.socket, fh, t, timed_out, proc(op: ^nbio.Operation, t: ^testing.T, timed_out: ^bool) {
				ev(t, op.sendfile.err, nbio.Send_File_Error(net.TCP_Send_Error.Timeout))
				timed_out^ = true
				nbio.close(op.sendfile.socket)
			}, timeout = 15 * time.Millisecond)
		})
		ev(t, nbio.run(), nil)
		if sf_server_client != 0 {
			nbio.close(sf_server_client)
		}
		e(t, sf_timed_out)

		// 4. Remove sendfile from inside its progress_updates callback.
		// Saturate the socket first so sendfile cannot complete in a single chunk.
		Remove_State :: struct {
			callbacks: int,
			removed:   bool,
			drain_buf: [65536]byte,
		}
		rm_state: Remove_State
		rm_server_client: net.TCP_Socket
		rm_client: net.TCP_Socket
		nbio.accept_poly2(sock, t, &rm_server_client, proc(op: ^nbio.Operation, t: ^testing.T, sc: ^net.TCP_Socket) {
			ev(t, op.accept.err, nil)
			sc^ = op.accept.client
		})
		nbio.dial_poly2(ep, t, &rm_client, proc(op: ^nbio.Operation, t: ^testing.T, cs: ^net.TCP_Socket) {
			ev(t, op.dial.err, nil)
			cs^ = op.dial.socket
		})
		ev(t, nbio.run(), nil)

		net.set_blocking(rm_client, false)
		for _ in 0 ..< 1024 {
			_, serr := net.send(rm_client, data[:])
			if serr == .Would_Block {
				break
			}
		}

		nbio.sendfile_poly2(rm_client, fh, t, &rm_state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^Remove_State) {
			ev(t, op.sendfile.err, nil)
			s.callbacks += 1
			sock := op.sendfile.socket
			if op.sendfile.sent < op.sendfile.nbytes {
				s.removed = true
				nbio.remove(op)
			}
			nbio.close(sock)
		}, progress_updates = true)

		drain_recv :: proc(op: ^nbio.Operation, s: ^Remove_State) {
			if op.recv.err != nil || op.recv.received == 0 || s.removed {
				return
			}
			nbio.recv_poly(op.recv.socket, {s.drain_buf[:]}, s, drain_recv)
		}
		nbio.recv_poly(rm_server_client, {rm_state.drain_buf[:]}, &rm_state, drain_recv)

		ev(t, nbio.run(), nil)
		nbio.close(rm_server_client)
		nbio.close(sock)
		ev(t, nbio.run(), nil)

		ev(t, rm_state.callbacks, 1)
		// Windows TransmitFile transfers files <= MAX_RW in a single overlapped completion without partial callbacks.
		if nbio.backend() != .IOCP {
			e(t, rm_state.removed)
		}
	}
}
