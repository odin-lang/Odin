#+vet explicit-allocators
#+build !js
package dns

import "base:intrinsics"
import "base:runtime"

import "core:nbio"
import "core:net"
import "core:time"

DEFAULT_DIAL_TIMEOUT  :: 10 * time.Second
DEFAULT_ATTEMPT_DELAY :: 250 * time.Millisecond

Dial_Error :: intrinsics.type_merge(
	Error,
	union #shared_nil {
		nbio.Create_Socket_Error,
		nbio.Dial_Error,
	},
)

Dial_Options :: struct {
	// Address family preference for DNS lookup or filtering `addrs`. Default `.Any` (IPv6 + IPv4).
	pref:          Address_Preference,
	// Overall timeout covering DNS resolution and all TCP connect attempts.
	// 0 defaults to `DEFAULT_DIAL_TIMEOUT`; < 0 (e.g. `nbio.NO_TIMEOUT`) disables timeout.
	timeout:       time.Duration,
	// RFC 8305 §5 Connection Attempt Delay between staggered connect attempts.
	// 0 defaults to `DEFAULT_ATTEMPT_DELAY` (250ms); < 0 disables staggering (sequential attempts).
	attempt_delay: time.Duration,
}

Dial_Callback :: #type proc(d: ^Dial, sock: nbio.TCP_Socket, endpoint: net.Endpoint, err: Dial_Error)

/*
Asynchronous RFC 8305 Happy Eyeballs TCP dial handle.

A `Dial` is single-threaded: `start` (`dial_start` / `dial_addrs_start`), `cancel`, `wait`,
and `destroy` must all be called on the same thread (its originating `nbio` event loop).

On success, `socket` is a non-blocking, `nbio`-associated `nbio.TCP_Socket` owned by the caller;
close it with `nbio.close(sock)`. `dial_destroy` only cancels in-flight operations and does not
close an already-connected `socket`.
*/
Dial :: struct {
	hostname:  string,
	port:      int,
	opts:      Dial_Options,
	socket:    nbio.TCP_Socket,
	endpoint:  net.Endpoint,
	err:       Dial_Error,
	user_data: rawptr,
	cb:        Dial_Callback,

	_query:      Query,
	_ops:        [MAX_ADDRS]^nbio.Operation,
	_stagger_op: ^nbio.Operation, // RFC 8305 stagger timer, or next_tick op for deferred sync cb.
	_timeout_op: ^nbio.Operation, // Overall deadline covering DNS + connect attempts.
	_next_idx:   int,
	_done:       bool,
}

/*
Blocking one-shot RFC 8305 Happy Eyeballs TCP dial.

Overloaded to accept either `(c: ^Client, hostname: string, port: int, opts := Dial_Options{})`
or pre-resolved `(addrs: []net.Address, port: int, opts := Dial_Options{})`.

Returns a non-blocking, `nbio`-associated `nbio.TCP_Socket` owned by the caller (close with
`nbio.close(sock)`).
*/
dial :: proc {
	dial_host,
	dial_addrs,
}

@(require_results)
dial_host :: proc(
	c:        ^Client,
	hostname: string,
	port:     int,
	opts     := Dial_Options{},
) -> (sock: nbio.TCP_Socket, endpoint: net.Endpoint, err: Dial_Error) {
	assert(c != nil)

	d: Dial
	dial_start(c, &d, hostname, port, opts)
	defer dial_destroy(&d)

	dial_wait_one(&d)
	return d.socket, d.endpoint, d.err
}

@(require_results)
dial_addrs :: proc(
	addrs: []net.Address,
	port:  int,
	opts  := Dial_Options{},
) -> (sock: nbio.TCP_Socket, endpoint: net.Endpoint, err: Dial_Error) {
	d: Dial
	dial_addrs_start(&d, addrs, port, opts)
	defer dial_destroy(&d)

	dial_wait_one(&d)
	return d.socket, d.endpoint, d.err
}

/*
Starts an asynchronous RFC 8305 Happy Eyeballs TCP dial for `hostname:port` using `c` on the
current thread's `nbio` event loop with the caller-provided `d: ^Dial`.

`d` must remain valid until it completes, is canceled, or is destroyed with `destroy(d)`.
`c` must outlive `d` while DNS resolution is in flight. `hostname` is consumed synchronously
during `dial_start` and does not need to outlive the call unless the caller reads `d.hostname`.

If `d` fails synchronously (e.g. invalid port/hostname or cached negative hit) and `cb != nil`,
`cb` is deferred to the next event-loop tick so `dial_start` never re-enters user code.
*/
dial_start :: proc(
	c:         ^Client,
	d:         ^Dial,
	hostname:  string,
	port:      int,
	opts      := Dial_Options{},
	cb:        Dial_Callback = nil,
	user_data: rawptr = nil,
) {
	assert(c != nil)
	assert(d != nil)

	d^ = Dial{
		hostname  = hostname,
		port      = port,
		opts      = opts,
		user_data = user_data,
	}
	defer _dial_install_callback(d, cb)

	if perr := _dial_validate_port(port); perr != nil {
		_dial_finish(d, 0, {}, perr)
		return
	}

	// Start DNS resolution without a callback so IP literals, cache hits, and hosts-file hits
	// complete synchronously without an extra event-loop tick.
	query_start(c, &d._query, hostname, opts.pref)
	if d._query._done {
		if d._query.err != nil {
			_dial_finish(d, 0, {}, _dial_from_dns_error(d._query.err))
			return
		}
		_dial_begin_connect(d)
		return
	}

	d._query.user_data = d
	d._query.cb        = _dial_on_dns_done
	_dial_arm_timeout(d)
}

/*
Starts an asynchronous RFC 8305 Happy Eyeballs TCP dial over an ordered slice of pre-resolved
`addrs` (up to `MAX_ADDRS`, preserving caller order after applying `opts.pref`), with no
`Client` or DNS resolution required.

`addrs` is copied inline into `d` during the call and does not need to outlive `dial_addrs_start`.
*/
dial_addrs_start :: proc(
	d:         ^Dial,
	addrs:     []net.Address,
	port:      int,
	opts      := Dial_Options{},
	cb:        Dial_Callback = nil,
	user_data: rawptr = nil,
) {
	assert(d != nil)

	d^ = Dial{
		port      = port,
		opts      = opts,
		user_data = user_data,
	}
	d._query._done = true
	defer _dial_install_callback(d, cb)

	if perr := _dial_validate_port(port); perr != nil {
		_dial_finish(d, 0, {}, perr)
		return
	}

	d._query.addrs = _filter_addresses(addrs, opts.pref)
	if len(d._query.addrs) == 0 {
		_dial_finish(d, 0, {}, Lookup_Error.No_Addresses)
		return
	}

	_dial_begin_connect(d)
}

_dial_has_active_op :: proc(d: ^Dial) -> bool {
	for op in d._ops[:d._next_idx] {
		if op != nil {
			return true
		}
	}
	return false
}

_dial_in_flight :: #force_inline proc(d: ^Dial) -> bool {
	return d._stagger_op != nil || d._timeout_op != nil || _query_in_flight(&d._query) || _dial_has_active_op(d)
}

/*
Cancels an in-flight `Dial`. Safe to call multiple times or after completion.
Must be called on the same thread as `dial_start` / `dial_addrs_start`.
*/
dial_cancel :: proc(d: ^Dial) {
	if d == nil || d._done || !_dial_in_flight(d) {
		return
	}

	_dial_cancel_ops(d)
	if !d._query._done {
		d._query.cb = nil
		query_cancel(&d._query)
	}

	_dial_finish(d, 0, {}, Lookup_Error.Canceled)
}

/*
Blocks the current thread's `nbio` event loop until the given `Dial` finishes.
Must be called on the same thread as `dial_start` / `dial_addrs_start`.
*/
dial_wait_one :: proc(d: ^Dial) {
	assert(d != nil && (d._done || _dial_in_flight(d)), "dns.wait called on nil or unstarted dns.Dial")
	_wait_one(d)
}

dial_wait_all :: proc(ds: ..^Dial) {
	for d in ds {
		assert(d != nil && (d._done || _dial_in_flight(d)), "dns.wait called on nil or unstarted dns.Dial")
	}
	_wait_all(ds)
}

/*
Destroys `d`, silently canceling any in-flight DNS or TCP connect operations without invoking `d.cb`.
Does NOT close `d.socket` if dialing already succeeded (caller owns the returned socket and closes
it with `nbio.close`).
*/
dial_destroy :: proc(d: ^Dial) {
	if d == nil {
		return
	}
	if !d._done {
		d.cb = nil
		dial_cancel(d)
	}
	query_destroy(&d._query)
}

// --- Internal state machine ---

_dial_validate_port :: #force_inline proc(port: int) -> Dial_Error {
	if port == 0 {
		return nbio.Dial_Error.Port_Required
	}
	if port < 0 || port > 65535 {
		return nbio.Dial_Error.Invalid_Argument
	}
	return nil
}

_dial_from_dns_error :: proc(err: Error) -> Dial_Error {
	if err == nil {
		return nil
	}
	switch e in err {
	case Lookup_Error:            return e
	case runtime.Allocator_Error: return e
	case nbio.General_Error:      return e
	}
	unreachable()
}

_dial_from_network_error :: proc(err: nbio.Network_Error) -> Dial_Error {
	if err == nil {
		return nil
	}
	#partial switch e in err {
	case nbio.Create_Socket_Error:
		return e
	case nbio.Dial_Error:
		return e
	case nbio.Bind_Error:
		// Windows `ConnectEx` binds to ephemeral port 0 before connecting.
		#partial switch e {
		case .Address_In_Use:         return nbio.Dial_Error.Address_In_Use
		case .Insufficient_Resources: return nbio.Dial_Error.Insufficient_Resources
		case .Network_Unreachable:    return nbio.Dial_Error.Network_Unreachable
		case .Invalid_Argument:       return nbio.Dial_Error.Invalid_Argument
		case:                         return nbio.Dial_Error.Unknown
		}
	case:
		return nbio.Dial_Error.Unknown
	}
}

// Prefer peer responses (`Refused`/`Reset`) over local routing/socket errors from another family.
_dial_record_attempt_err :: proc(d: ^Dial, err: Dial_Error) {
	if prev, ok := d.err.(nbio.Dial_Error); ok && (prev == .Refused || prev == .Reset) {
		#partial switch cur in err {
		case nbio.Create_Socket_Error:
			return
		case nbio.Dial_Error:
			if cur == .Network_Unreachable || cur == .Host_Unreachable {
				return
			}
		}
	}
	d.err = err
}

_dial_arm_timeout :: proc(d: ^Dial) {
	if d._timeout_op != nil || d.opts.timeout < 0 {
		return
	}
	timeout := d.opts.timeout if d.opts.timeout > 0 else DEFAULT_DIAL_TIMEOUT
	d._timeout_op = nbio.timeout_poly(timeout, d, _dial_on_timeout)
}

_dial_begin_connect :: proc(d: ^Dial) {
	if len(d._query.addrs) == 0 {
		_dial_cancel_ops(d)
		_dial_finish(d, 0, {}, Lookup_Error.No_Addresses)
		return
	}
	if lerr := nbio.ensure_thread_event_loop(); lerr != nil {
		_dial_finish(d, 0, {}, lerr)
		return
	}
	_dial_arm_timeout(d)
	_dial_launch_next(d)
}

_dial_launch_next :: proc(d: ^Dial) {
	idx := d._next_idx
	if idx >= len(d._query.addrs) {
		return
	}
	d._next_idx += 1

	ep := net.Endpoint{
		address = d._query.addrs[idx],
		port    = d.port,
	}
	_debugf("[dns] dial attempt %d/%d -> %v", idx + 1, len(d._query.addrs), ep)
	d._ops[idx] = nbio.dial_poly(ep, d, _dial_on_connect)

	if d._next_idx < len(d._query.addrs) {
		if d.opts.attempt_delay >= 0 {
			delay := d.opts.attempt_delay if d.opts.attempt_delay > 0 else DEFAULT_ATTEMPT_DELAY
			if d._stagger_op != nil {
				nbio.remove(d._stagger_op)
			}
			d._stagger_op = nbio.timeout_poly(delay, d, _dial_on_stagger)
		}
	} else if d._stagger_op != nil {
		nbio.remove(d._stagger_op)
		d._stagger_op = nil
	}
}

_dial_on_dns_done :: proc(q: ^Query, _: []net.Address, err: Error) {
	d := (^Dial)(q.user_data)
	if d._done {
		return
	}
	if err != nil {
		_dial_cancel_ops(d)
		_dial_finish(d, 0, {}, _dial_from_dns_error(err))
		return
	}
	_dial_begin_connect(d)
}

_dial_on_connect :: proc(op: ^nbio.Operation, d: ^Dial) {
	if d._done {
		if op.dial.err == nil && op.dial.socket != 0 {
			nbio.close(op.dial.socket)
		}
		return
	}

	for &slot in d._ops[:d._next_idx] {
		if slot == op {
			slot = nil
			break
		}
	}

	if op.dial.err == nil {
		_debugf("[dns] dial connected %v", op.dial.endpoint)
		_dial_cancel_ops(d)
		_dial_finish(d, op.dial.socket, op.dial.endpoint, nil)
		return
	}

	err := _dial_from_network_error(op.dial.err)
	_debugf("[dns] dial attempt %v failed: %v", op.dial.endpoint, err)
	_dial_record_attempt_err(d, err)

	// RFC 8305 §5: on attempt failure, immediately launch the next untried candidate
	// instead of waiting out the remaining Connection Attempt Delay.
	if d._next_idx < len(d._query.addrs) {
		_dial_launch_next(d)
		return
	}

	// Keep waiting while other attempts are still in flight.
	if _dial_has_active_op(d) {
		return
	}

	_dial_cancel_ops(d)
	_dial_finish(d, 0, {}, d.err)
}

_dial_on_stagger :: proc(_: ^nbio.Operation, d: ^Dial) {
	d._stagger_op = nil
	if d._done {
		return
	}
	if d._next_idx < len(d._query.addrs) {
		_dial_launch_next(d)
	}
}

_dial_on_timeout :: proc(_: ^nbio.Operation, d: ^Dial) {
	d._timeout_op = nil
	if d._done {
		return
	}

	_dial_cancel_ops(d)
	if d._next_idx == 0 {
		err: Dial_Error = Lookup_Error.Timeout
		if d._query._done && d._query.err != nil {
			err = _dial_from_dns_error(d._query.err)
		} else {
			d._query.cb = nil
			query_cancel(&d._query)
		}
		_dial_finish(d, 0, {}, err)
		return
	}

	_dial_finish(d, 0, {}, nbio.Dial_Error.Timeout)
}

_dial_cancel_ops :: proc(d: ^Dial) {
	if d._timeout_op != nil {
		nbio.remove(d._timeout_op)
		d._timeout_op = nil
	}
	if d._stagger_op != nil {
		nbio.remove(d._stagger_op)
		d._stagger_op = nil
	}
	for &op in d._ops[:d._next_idx] {
		if op != nil {
			nbio.remove(op)
			op = nil
		}
	}
}

_dial_finish :: proc(d: ^Dial, sock: nbio.TCP_Socket, ep: net.Endpoint, err: Dial_Error) {
	if d._done {
		return
	}
	d.socket   = sock
	d.endpoint = ep
	d.err      = err
	d._done    = true
	if d.cb != nil {
		d.cb(d, d.socket, d.endpoint, d.err)
	}
}

_dial_install_callback :: proc(d: ^Dial, cb: Dial_Callback) {
	d.cb = cb
	if !d._done || cb == nil {
		return
	}
	if lerr := nbio.ensure_thread_event_loop(); lerr != nil {
		d.socket   = 0
		d.endpoint = {}
		d.err      = lerr
		cb(d, 0, {}, lerr)
		return
	}
	d._done       = false
	d._stagger_op = nbio.next_tick_poly(d, _dial_deliver_sync_cb)
}

_dial_deliver_sync_cb :: proc(_: ^nbio.Operation, d: ^Dial) {
	d._stagger_op = nil
	if d._done {
		return
	}
	d._done = true
	if d.cb != nil {
		d.cb(d, d.socket, d.endpoint, d.err)
	}
}
