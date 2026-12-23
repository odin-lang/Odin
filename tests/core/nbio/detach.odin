package tests_nbio

import "core:container/pool"
import "core:nbio"
import "core:testing"
import "core:time"

@(test)
detached_only_tick :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Second)

		on_open :: proc(op: ^nbio.Operation, ret: ^^nbio.Operation) {
			ret^ = op
			nbio.detach(op)
		}

		l := nbio.current_thread_event_loop()
		ret: ^nbio.Operation
		nbio.open_poly(#file, &ret, on_open)

		for ret == nil {
			ev(t, nbio.tick(), nil)
		}

		ev(t, nbio.num_waiting(), 0)
		ev(t, pool.num_outstanding(&l.operation_pool), 1)
		ev(t, nbio.tick(), nil)
		ev(t, nbio.run(), nil)

		if ret.open.err == nil {
			nbio.close(ret.open.handle)
		}
		nbio.reattach(ret)
		ev(t, nbio.run(), nil)
		ev(t, pool.num_outstanding(&l.operation_pool), 0)
	}
}

@(test)
detached_removed_op :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Second)

		l := nbio.current_thread_event_loop()
		called := false
		op := nbio.timeout_poly(time.Minute, &called, proc(_: ^nbio.Operation, called: ^bool) {
			called^ = true
		})
		nbio.detach(op)
		ev(t, nbio.num_waiting(), 1)

		nbio.remove(op)
		ev(t, nbio.num_waiting(), 0)
		ev(t, pool.num_outstanding(&l.operation_pool), 1)
		ev(t, nbio.tick(), nil)
		e(t, !called)

		nbio.reattach(op)
		ev(t, pool.num_outstanding(&l.operation_pool), 0)
	}
}

@(test)
detached_multi_buf_send_recv :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Second)

		l := nbio.current_thread_event_loop()

		rx, rx_err := nbio.create_udp_socket(.IP4)
		ev(t, rx_err, nil)
		defer nbio.close(rx)
		ev(t, nbio.bind(rx, {address = nbio.IP4_Loopback, port = 0}), nil)
		rx_ep, ep_err := nbio.bound_endpoint(rx)
		ev(t, ep_err, nil)

		tx, tx_err := nbio.create_udp_socket(.IP4)
		ev(t, tx_err, nil)
		defer nbio.close(tx)

		detach_cb :: proc(op: ^nbio.Operation, dst: ^^nbio.Operation) {
			nbio.detach(op)
			dst^ = op
		}

		// Use 4 slices (>1 for recv, >3 for send) so both heap-allocate their internal bufs backing.
		payload := "abcdefghijklmnop"
		recv_buf: [16]byte
		send_op, recv_op: ^nbio.Operation

		nbio.recv_poly(rx, {recv_buf[0:4], recv_buf[4:8], recv_buf[8:12], recv_buf[12:16]}, &recv_op, detach_cb)
		nbio.send_poly(tx, {
			transmute([]byte)payload[0:4],
			transmute([]byte)payload[4:8],
			transmute([]byte)payload[8:12],
			transmute([]byte)payload[12:16],
		}, &send_op, detach_cb, endpoint = rx_ep)

		for send_op == nil || recv_op == nil {
			ev(t, nbio.tick(), nil)
		}

		ev(t, nbio.num_waiting(), 0)
		ev(t, pool.num_outstanding(&l.operation_pool), 2)
		ev(t, nbio.tick(), nil)

		ev(t, send_op.send.err, nil)
		ev(t, send_op.send.sent, len(payload))
		ev(t, recv_op.recv.err, nil)
		ev(t, recv_op.recv.received, len(payload))
		ev(t, len(send_op.send.bufs), 4)
		ev(t, len(recv_op.recv.bufs), 4)
		for i in 0 ..< 4 {
			chunk := payload[i*4 : (i+1)*4]
			ev(t, string(send_op.send.bufs[i]), chunk)
			ev(t, string(recv_op.recv.bufs[i]), chunk)
		}

		nbio.reattach(send_op)
		nbio.reattach(recv_op)
		ev(t, pool.num_outstanding(&l.operation_pool), 0)
	}
}
