#+build linux, darwin, freebsd, openbsd, netbsd
package tests_nbio

import "core:nbio"
import "core:sys/posix"
import "core:testing"
import "core:time"

@(test)
pipe_read_write_and_timeout :: proc(t: ^testing.T) {
	if event_loop_guard(t) {
		testing.set_fail_timeout(t, time.Minute)

		fds: [2]posix.FD
		ev(t, posix.pipe(&fds), posix.result.OK)

		r, rerr := nbio.associate_handle(uintptr(fds[0]))
		ev(t, rerr, nil)
		w, werr := nbio.associate_handle(uintptr(fds[1]))
		ev(t, werr, nil)
		defer {
			nbio.close(r)
			nbio.close(w)
		}

		// 1. Read with all=true across two separate timed writes on a non-seekable pipe.
		State :: struct {
			buf:       [10]byte,
			part1:     [5]byte,
			part2:     [5]byte,
			read_ok:   bool,
			timed_out: bool,
		}
		state := State{
			part1 = {'h', 'e', 'l', 'l', 'o'},
			part2 = {'w', 'o', 'r', 'l', 'd'},
		}

		nbio.read_poly2(r, 0, state.buf[:], t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.read.err, nil)
			ev(t, op.read.read, 10)
			ev(t, string(s.buf[:]), "helloworld")
			s.read_ok = true
		}, all = true)

		nbio.write_poly3(w, 0, state.part1[:], t, w, &state, proc(op: ^nbio.Operation, t: ^testing.T, w: nbio.Handle, s: ^State) {
			ev(t, op.write.err, nil)
			ev(t, op.write.written, 5)
			nbio.timeout_poly3(10 * time.Millisecond, t, w, s, proc(_: ^nbio.Operation, t: ^testing.T, w: nbio.Handle, s: ^State) {
				nbio.write_poly(w, 0, s.part2[:], t, proc(op: ^nbio.Operation, t: ^testing.T) {
					ev(t, op.write.err, nil)
					ev(t, op.write.written, 5)
				}, all = true)
			})
		}, all = true)

		ev(t, nbio.run(), nil)
		e(t, state.read_ok)

		// 2. Read timeout on empty pipe.
		nbio.read_poly2(r, 0, state.buf[:], t, &state, proc(op: ^nbio.Operation, t: ^testing.T, s: ^State) {
			ev(t, op.read.err, nbio.FS_Error.Timeout)
			s.timed_out = true
		}, timeout = 15 * time.Millisecond)

		ev(t, nbio.run(), nil)
		e(t, state.timed_out)
	}
}
