#+private
package nbio

import "base:intrinsics"

import "core:mem"
import "core:net"
import "core:strings"
import "core:sys/linux"
import "core:time"

_FULLY_SUPPORTED :: true

#assert(
	_BACKEND_CONFIG == "auto" || _BACKEND_CONFIG == "io_uring" || _BACKEND_CONFIG == "epoll",
	"unsupported ODIN_NBIO_BACKEND for Linux (expected \"auto\", \"io_uring\", or \"epoll\")",
)

_Event_Loop :: struct {
	wake_fd: linux.Fd,
	backend: Backend,
	using _: struct #raw_union {
		uring: Uring_Event_Loop,
		epoll: Epoll_Event_Loop,
	},
}

_Handle :: linux.Fd

_CWD :: linux.AT_FDCWD

MAX_RW :: mem.Gigabyte

_Operation :: struct #raw_union {
	uring: Uring_Operation,
	epoll: Epoll_Operation,
}

_Accept :: struct {
	sockaddr:     linux.Sock_Addr_Any,
	sockaddr_len: i32,
}

_Close :: struct {}

_Dial :: struct {
	sockaddr:   linux.Sock_Addr_Any,
	has_socket: bool,
}

_Read :: struct {
	non_seekable: bool,
}

_Write :: struct {
	non_seekable: bool,
}

Sock_Addr_Ip :: struct #raw_union {
	using _: struct {
		family: linux.Address_Family,
		port:   u16be,
	},
	using ipv4: linux.Sock_Addr_In,
	using ipv6: linux.Sock_Addr_In6,
}

_Send :: struct {
	endpoint: Sock_Addr_Ip,
	msghdr:   linux.Msg_Hdr,
	bufs:     Bufs(3),
}

_Recv :: struct {
	addr_out: Sock_Addr_Ip,
	msghdr:   linux.Msg_Hdr,
	bufs:     Bufs(1),
}

#assert(size_of(Send) <= size_of(Stat))
#assert(size_of(Recv) <= size_of(Stat))
#assert(size_of(Operation) <= 384) // Just so we see when we make it bigger.
#assert(size_of(Specifics) <= 288) // Just so we see when we make it bigger.
when size_of(int) == 8 {
	#assert(size_of(_Operation) <= 24)
	#assert(size_of(Epoll_Operation) <= 24)
	#assert(size_of(Uring_Operation) <= 16)
	when MAX_USER_ARGUMENTS == 4 {
		#assert(size_of(Operation) == 384)
	}
}

_Timeout :: struct {}

_Poll :: struct {}

_Send_File :: struct {
	len:    int,
	pipe:   Handle,

	splice: ^Operation,
	child:  ^Operation,
}

_Splice :: struct {
	off:       int,
	len:       int,
	file:      Handle,
	pipe:      Handle,

	written:   int,

	sendfile:  ^Operation,
	in_flight: bool,
}

_Open :: struct {
	cpath: cstring,
}

_Stat :: struct {
	buf: linux.Statx,
}

@(private="file")
_io_uring_unavailable: bool

_backend :: proc(l: ^Event_Loop) -> Backend {
	when _BACKEND_CONFIG == "io_uring" {
		return .IO_Uring
	} else when _BACKEND_CONFIG == "epoll" {
		return .EPoll
	} else {
		return l.backend
	}
}

_init :: proc(l: ^Event_Loop, alloc: mem.Allocator) -> General_Error {
	when _BACKEND_CONFIG == "io_uring" {
		l.backend = .IO_Uring
		return uring_init(l, alloc)
	} else when _BACKEND_CONFIG == "epoll" {
		l.backend = .EPoll
		return epoll_init(l, alloc)
	} else {
		when ODIN_PLATFORM_SUBTARGET == .Android {
			l.backend = .EPoll
			return epoll_init(l, alloc)
		} else {
			if !intrinsics.atomic_load_explicit(&_io_uring_unavailable, .Acquire) {
				uerr := uring_init(l, alloc)
				if uerr == nil {
					l.backend = .IO_Uring
					return nil
				}
				#partial switch linux.Errno(uerr) {
				case .ENOSYS, .EPERM, .EACCES, .EINVAL:
					if !intrinsics.atomic_exchange_explicit(&_io_uring_unavailable, true, .Acq_Rel) {
						warn("io_uring unavailable, falling back to epoll")
					}
				case:
					return uerr
				}
			}
			l.backend = .EPoll
			return epoll_init(l, alloc)
		}
	}
}

@(private="file")
is_uring :: #force_inline proc(l: ^Event_Loop) -> bool {
	when _BACKEND_CONFIG == "io_uring" {
		return true
	} else when _BACKEND_CONFIG == "epoll" {
		return false
	} else {
		return intrinsics.expect(l.backend == .IO_Uring, true)
	}
}

_destroy :: proc(l: ^Event_Loop) {
	if is_uring(l) {
		uring_destroy(l)
	} else {
		epoll_destroy(l)
	}
}

__tick :: proc(l: ^Event_Loop, timeout: time.Duration) -> General_Error {
	return uring_tick(l, timeout) if is_uring(l) else epoll_tick(l, timeout)
}

_exec :: proc(op: ^Operation) {
	if is_uring(op.l) {
		uring_exec(op)
	} else {
		epoll_exec(op)
	}
}

_cancel :: proc(target: ^Operation, was_submitted: bool) {
	if is_uring(target.l) {
		uring_cancel(target, was_submitted)
	} else {
		epoll_cancel(target, was_submitted)
	}
}

_open_sync :: proc(l: ^Event_Loop, path: string, dir: Handle, mode: File_Flags, perm: Permissions) -> (handle: Handle, err: FS_Error) {
	if path == "" {
		err = .Invalid_Argument
		return
	}

	cpath, cerr := strings.clone_to_cstring(path, l.allocator)
	if cerr != nil {
		err = .Allocation_Failed
		return
	}
	defer delete(cpath, l.allocator)

	sys_flags := open_flags_from_mode(mode)

	errno: linux.Errno
	handle, errno = linux.openat(dir, cpath, sys_flags, transmute(linux.Mode)perm)
	if errno != nil {
		err = _fs_error(errno)
	}

	return
}

_create_socket :: proc(
	l: ^Event_Loop,
	family: Address_Family,
	protocol: Socket_Protocol,
) -> (
	socket: Any_Socket,
	err: Create_Socket_Error,
) {
	socket = net.create_socket(family, protocol) or_return
	if berr := net.set_blocking(socket, false); berr != nil {
		net.close(socket)
		return nil, .Invalid_Argument
	}
	if l != nil && !is_uring(l) {
		epoll_forget_fd(l, linux.Fd(net.any_socket_to_socket(socket)))
	}
	return
}

_listen :: proc(socket: TCP_Socket, backlog := 1000) -> Listen_Error {
	err := linux.listen(linux.Fd(socket), i32(backlog))
	if err != nil {
		return net._listen_error(err)
	}
	return nil
}

_associate_handle :: proc(handle: uintptr, l: ^Event_Loop) -> (Handle, Association_Error) {
	fd := linux.Fd(handle)
	flags, err := linux.fcntl_getfl(fd, .GETFL)
	if err != nil {
		#partial switch err {
		case .EBADF: return -1, .Invalid_Handle
		case:        return -1, Association_Error(err)
		}
	}

	if .NONBLOCK not_in flags {
		if serr := linux.fcntl_setfl(fd, .SETFL, flags + {.NONBLOCK}); serr != nil {
			#partial switch serr {
			case .EBADF: return -1, .Invalid_Handle
			case:        return -1, Association_Error(serr)
			}
		}
	}

	return Handle(fd), nil
}

_associate_socket :: proc(socket: Any_Socket, l: ^Event_Loop) -> Association_Error {
	if err := net.set_blocking(socket, false); err != nil {
		switch err {
		case .None:                unreachable()
		case .Network_Unreachable: return .Network_Unreachable
		case .Invalid_Argument:    return .Invalid_Handle
		case .Unknown:             fallthrough
		case:                      return Association_Error(net.last_platform_error())
		}
	}
	if l != nil && !is_uring(l) {
		epoll_forget_fd(l, linux.Fd(net.any_socket_to_socket(socket)))
	}
	return nil
}

_close_no_loop :: proc(op: ^Operation) {
	assert(op.type == .Close)
	fd, ok := closable_to_fd(op.close.subject)
	if !ok {
		op.close.err = .Invalid_Argument
		return
	}
	if err := linux.close(fd); err != nil {
		op.close.err = _fs_error(err)
	}
}

_disassociate_socket :: proc(socket: Any_Socket, l: ^Event_Loop) {
	if !is_uring(l) {
		epoll_forget_fd(l, linux.Fd(net.any_socket_to_socket(socket)))
	}
}

_wake_up :: proc "contextless" (l: ^Event_Loop) {
	one: u64 = 1
	// Called from another thread or a signal handler, so write directly to the eventfd.
	for {
		n, err := linux.write(l.wake_fd, ([^]byte)(&one)[:size_of(one)])
		if err == .EINTR {
			continue
		}
		if err == .EAGAIN {
			// Counter saturated; loop is already woken.
			break
		}
		assert_contextless(err == nil)
		assert_contextless(n == 8)
		break
	}
}

_yield :: proc() {
	linux.sched_yield()
}

open_flags_from_mode :: proc(mode: File_Flags) -> linux.Open_Flags {
	sys_flags := linux.Open_Flags{.NOCTTY, .CLOEXEC, .NONBLOCK}

	if .Write in mode {
		if .Read in mode {
			sys_flags += {.RDWR}
		} else {
			sys_flags += {.WRONLY}
		}
	}

	if .Append in mode { sys_flags += {.APPEND} }
	if .Create in mode { sys_flags += {.CREAT} }
	if .Excl   in mode { sys_flags += {.EXCL} }
	if .Sync   in mode { sys_flags += {.DSYNC} }
	if .Trunc  in mode { sys_flags += {.TRUNC} }

	return sys_flags
}

@(require_results)
sockaddr_to_endpoint :: proc(addr: ^$T) -> (ep: Endpoint)
where
	T == Sock_Addr_Ip || T == linux.Sock_Addr_Any
{
	#partial switch addr.family {
	case .INET:
		return Endpoint {
			address = IP4_Address(addr.sin_addr),
			port    = int(addr.sin_port),
		}
	case .INET6:
		return Endpoint {
			address = IP6_Address(transmute([8]u16be)addr.sin6_addr),
			port    = int(addr.sin6_port),
		}
	case:
		return {}
	}
}

@(require_results)
endpoint_to_sockaddr :: proc($T: typeid, ep: Endpoint) -> (sockaddr: T)
where
	T == Sock_Addr_Ip || T == linux.Sock_Addr_Any
{
	switch a in ep.address {
	case IP4_Address:
		sockaddr.sin_family = .INET
		sockaddr.sin_port   = u16be(ep.port)
		sockaddr.sin_addr   = cast([4]u8)a
		return
	case IP6_Address:
		sockaddr.sin6_family = .INET6
		sockaddr.sin6_port   = u16be(ep.port)
		sockaddr.sin6_addr   = transmute([16]u8)a
		return
	}

	unreachable()
}

@(require_results)
ns_to_time_spec :: proc(nsec: i64) -> linux.Time_Spec {
	NANOSECONDS_PER_SECOND :: 1e9
	return {
		time_sec  = uint(nsec / NANOSECONDS_PER_SECOND),
		time_nsec = uint(nsec % NANOSECONDS_PER_SECOND),
	}
}

@(require_results)
file_type_from_mode :: proc(mode: linux.Mode) -> File_Type {
	switch mode & linux.S_IFMT {
	case linux.S_IFBLK, linux.S_IFCHR:   return .Device
	case linux.S_IFDIR:                  return .Directory
	case linux.S_IFIFO, linux.S_IFSOCK:  return .Pipe_Or_Socket
	case linux.S_IFLNK:                  return .Symlink
	case linux.S_IFREG:                  return .Regular
	}
	return .Undetermined
}

@(require_results)
closable_to_fd :: proc(subject: Closable) -> (linux.Fd, bool) {
	switch closable in subject {
	case Handle:     return linux.Fd(closable), true
	case TCP_Socket: return linux.Fd(closable), true
	case UDP_Socket: return linux.Fd(closable), true
	}
	return -1, false
}
