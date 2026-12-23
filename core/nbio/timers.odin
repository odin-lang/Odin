#+private
package nbio

import "base:runtime"
import "core:time"

// Intrusive 4-ary min-heap for user-space timers shared across all backends.
//
// `expires` is stored inline in `Timer_Entry` so
// comparisons during sift_up/sift_down never dereference the `Operation` structs.
// Each `Operation` carries a 1-based `_timer_index: u32` (`0` = unarmed, `i + 1` = slot `i`).

Timer_Entry :: struct {
	expires: i64, // nsec
	op:      ^Operation,
}

// The rest waits for the next tick, so what the callbacks queue goes out before all of them have run.
MAX_TIMERS_PER_TICK :: 64

Timers :: struct {
	entries: [dynamic]Timer_Entry,
}

timers_init :: proc(t: ^Timers, allocator: runtime.Allocator) {
	t.entries.allocator = allocator
}

timers_destroy :: proc(t: ^Timers) {
	delete(t.entries)
}

// Arms `op` to expire at `expires`. No-op if `expires` is zero or `op` is already armed
// (multi-chunk `all = true` operations keep their original deadline across continuations).
timers_add :: #force_inline proc(l: ^Event_Loop, op: ^Operation, expires: time.Time) {
	if expires == {} || op._timer_index != 0 {
		return
	}
	_timers_add(l, op, expires)
}

@(private="file")
_timers_add :: proc(l: ^Event_Loop, op: ^Operation, expires: time.Time) {
	idx := len(l.timers.entries)
	_, err := append(&l.timers.entries, Timer_Entry{})
	ensure(err == nil, "timer heap allocation failure")

	timers_sift_up(&l.timers, idx, Timer_Entry{
		expires = expires._nsec,
		op      = op,
	})
}

// Disarms `op` (no-op if unarmed). Returns true if `op` was armed.
timers_remove :: #force_inline proc(l: ^Event_Loop, op: ^Operation) -> bool {
	if op._timer_index == 0 {
		return false
	}
	return _timers_remove(l, op)
}

@(private="file")
_timers_remove :: proc(l: ^Event_Loop, op: ^Operation) -> bool {
	idx := int(op._timer_index) - 1
	assert(idx >= 0 && idx < len(l.timers.entries) && l.timers.entries[idx].op == op)
	op._timer_index = 0

	last := len(l.timers.entries) - 1
	moved := l.timers.entries[last]
	pop(&l.timers.entries)

	if idx < last {
		if idx > 0 && moved.expires < l.timers.entries[(idx - 1) >> 2].expires {
			timers_sift_up(&l.timers, idx, moved)
		} else {
			timers_sift_down(&l.timers, idx, moved)
		}
	}

	return true
}

// Clamps `user_timeout` (`< 0` means infinite) against the earliest armed timer relative to `l.now`.
@(require_results)
timers_next_timeout :: proc(l: ^Event_Loop, user_timeout: time.Duration) -> time.Duration {
	if len(l.timers.entries) == 0 {
		return user_timeout
	}

	next := max(time.Duration(0), time.Duration(l.timers.entries[0].expires - l.now._nsec))
	if user_timeout < 0 || next < user_timeout {
		return next
	}

	return user_timeout
}

// Pops the earliest timer that has expired (`expires <= l.now`).
// Safe to call in a loop whose callbacks mutate `l.timers`.
@(require_results)
timers_pop_expired :: proc(l: ^Event_Loop) -> (^Operation, bool) {
	if len(l.timers.entries) == 0 || l.timers.entries[0].expires > l.now._nsec {
		return nil, false
	}

	op := l.timers.entries[0].op
	_timers_remove(l, op)
	return op, true
}

// Arms a `.Timeout` operation if its duration is positive; returns `true` if pending, `false` if immediately done.
@(require_results)
timers_arm_timeout_op :: #force_inline proc(op: ^Operation) -> bool {
	assert(op.type == .Timeout)
	if op.timeout.duration <= 0 {
		return false
	}
	timers_add(op.l, op, time.time_add(now(), op.timeout.duration))
	return true
}

// Sets the `.Timeout` error/result field on `op` according to its `Operation_Type`.
timers_set_op_timeout :: proc(op: ^Operation) {
	#partial switch op.type {
	case .Accept:    op.accept.err = .Timeout
	case .Dial:      op.dial.err = Dial_Error.Timeout
	case .Read:      op.read.err = .Timeout
	case .Write:     op.write.err = .Timeout
	case .Recv:
		switch _ in op.recv.socket {
		case TCP_Socket: op.recv.err = TCP_Recv_Error.Timeout
		case UDP_Socket: op.recv.err = UDP_Recv_Error.Timeout
		}
	case .Send:
		switch _ in op.send.socket {
		case TCP_Socket: op.send.err = TCP_Send_Error.Timeout
		case UDP_Socket: op.send.err = UDP_Send_Error.Timeout
		}
	case .Send_File: op.sendfile.err = TCP_Send_Error.Timeout
	case .Poll:      op.poll.result = .Timeout
	}
}

// Rounds a positive duration up to whole milliseconds without overflowing `i64`.
@(require_results)
timers_duration_ceil_ms :: #force_inline proc(dur: time.Duration) -> i64 {
	assert(dur > 0)
	return (i64(dur) - 1) / i64(time.Millisecond) + 1
}

@(private="file")
timers_sift_up :: proc(t: ^Timers, idx: int, moved: Timer_Entry) {
	entries := t.entries[:]
	i := idx
	for i > 0 {
		parent := (i - 1) >> 2
		if moved.expires >= entries[parent].expires {
			break
		}

		p := entries[parent]
		entries[i] = p
		p.op._timer_index = u32(i + 1)
		i = parent
	}

	entries[i] = moved
	moved.op._timer_index = u32(i + 1)
}

@(private="file")
timers_sift_down :: proc(t: ^Timers, idx: int, moved: Timer_Entry) {
	entries := t.entries[:]
	n := len(entries)
	i := idx
	for {
		first := (i << 2) + 1
		if first >= n {
			break
		}

		best := first
		best_exp := entries[first].expires
		end := min(first + 4, n)
		for c := first + 1; c < end; c += 1 {
			if entries[c].expires < best_exp {
				best = c
				best_exp = entries[c].expires
			}
		}

		if moved.expires <= best_exp {
			break
		}

		b := entries[best]
		entries[i] = b
		b.op._timer_index = u32(i + 1)
		i = best
	}

	entries[i] = moved
	moved.op._timer_index = u32(i + 1)
}
