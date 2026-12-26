#+build !darwin
#+build !freebsd
#+build !openbsd
#+build !netbsd
#+build !linux
#+build !windows
#+private
package nbio

import "core:container/queue"
import "core:mem"
import "core:time"

_FULLY_SUPPORTED :: false

#assert(
	_BACKEND_CONFIG == "auto",
	"unsupported ODIN_NBIO_BACKEND for this platform (expected \"auto\")",
)

_backend :: proc(l: ^Event_Loop) -> Backend {
	return .Fallback
}

_Event_Loop :: struct {
	completed: queue.Queue(^Operation),
}

_Handle :: uintptr

_CWD :: ~Handle(99)

MAX_RW :: mem.Gigabyte

_Operation :: struct {}

_Accept :: struct {}

_Close :: struct {}

_Dial :: struct {}

_Recv :: struct {
	bufs: Bufs(1),
}

_Send :: struct {
	bufs: Bufs(1),
}

_Read :: struct {}

_Write :: struct {}

_Timeout :: struct {}

_Poll :: struct {}

_Send_File :: struct {}

_Open :: struct {}

_Stat :: struct {}

_Splice :: struct {}

_init :: proc(l: ^Event_Loop, allocator: mem.Allocator) -> (rerr: General_Error) {
	l.completed.data.allocator = allocator
	return nil
}

_destroy :: proc(l: ^Event_Loop) {
	queue.destroy(&l.completed)
}

__tick :: proc(l: ^Event_Loop, timeout: time.Duration) -> General_Error {
	n := queue.len(l.completed)
	for _ in 0 ..< n {
		_finish_op(queue.pop_front(&l.completed))
	}

	for op in timers_pop_expired(l) {
		_finish_op(op)
	}

	return nil
}

_create_socket :: proc(l: ^Event_Loop, family: Address_Family, protocol: Socket_Protocol) -> (socket: Any_Socket, err: Create_Socket_Error) {
	return nil, .Network_Unreachable
}

_listen :: proc(socket: TCP_Socket, backlog := 1000) -> Listen_Error {
	return .Network_Unreachable
}

_exec :: proc(op: ^Operation) {
	switch op.type {
	case .Timeout:
		if timers_arm_timeout_op(op) {
			return
		}
	case .Accept:
		op.accept.err = .Network_Unreachable
	case .Close:
		op.close.err = .Unsupported
	case .Dial:
		op.dial.err = Dial_Error.Network_Unreachable
	case .Recv:
		switch _ in op.recv.socket {
		case TCP_Socket: op.recv.err = TCP_Recv_Error.Network_Unreachable
		case UDP_Socket: op.recv.err = UDP_Recv_Error.Network_Unreachable
		case:            op.recv.err = TCP_Recv_Error.Network_Unreachable
		}
	case .Send:
		switch _ in op.send.socket {
		case TCP_Socket: op.send.err = TCP_Send_Error.Network_Unreachable
		case UDP_Socket: op.send.err = UDP_Send_Error.Network_Unreachable
		case:            op.send.err = TCP_Send_Error.Network_Unreachable
		}
	case .Send_File:
		op.sendfile.err = .Network_Unreachable
	case .Read:
		op.read.err = .Unsupported
	case .Write:
		op.write.err = .Unsupported
	case .Poll:
		op.poll.result = .Error
	case .Open:
		op.open.err = FS_Error.Unsupported
	case .Stat:
		op.stat.err = .Unsupported
	case .None, ._Splice:
		fallthrough
	case:
		unreachable()
	}

	push_completed(op.l, op)
}

push_completed :: proc(l: ^Event_Loop, op: ^Operation) {
	_, err := queue.push_back(&l.completed, op)
	if err != nil {
		panic("nbio: allocation failure")
	}
}

_cancel :: proc(target: ^Operation, was_submitted: bool) {
	if !was_submitted {
		push_completed(target.l, target)
		return
	}
	was_armed := timers_remove(target.l, target)
	if target.type == .Timeout && was_armed {
		if target.cb == nil {
			recycle(target)
		} else {
			push_completed(target.l, target)
		}
	}
}

_close_no_loop :: proc(op: ^Operation) {
	op.close.err = .Unsupported
}

_open_sync :: proc(l: ^Event_Loop, path: string, dir: Handle, mode: File_Flags, perm: Permissions) -> (handle: Handle, err: FS_Error) {
	return 0, FS_Error.Unsupported
}

_associate_handle :: proc(handle: uintptr, l: ^Event_Loop) -> (Handle, Association_Error) {
	return Handle(handle), nil
}

_associate_socket :: proc(socket: Any_Socket, l: ^Event_Loop) -> Association_Error {
	return nil
}

_disassociate_socket :: proc(socket: Any_Socket, l: ^Event_Loop) {
}

@(private="package")
_wake_up :: proc "contextless" (l: ^Event_Loop) {
}

_yield :: proc() {
}
