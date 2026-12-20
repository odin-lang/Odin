#+vet explicit-allocators
#+build darwin, linux, freebsd, openbsd, netbsd
#+build !linux:android
package dns

import "base:runtime"

import "core:net"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

_OS_Config :: struct {
	loaded:       bool,
	resolv_mtime: time.Time,
	nameservers:  []net.Endpoint,
}

_Resolve_State :: _Wire_Resolve

_resolve_cancel :: proc(inf: ^_In_Flight) {
	if inf.pending > 0 {
		_wire_resolve_cancel(inf)
	}
}

_os_config_destroy :: proc(cfg: ^_OS_Config, alloc: runtime.Allocator) {
	if len(cfg.nameservers) > 0 {
		delete(cfg.nameservers, alloc)
	}
	cfg^ = {}
}

// Loads or refreshes `/etc/resolv.conf` without holding `c._mutex` across filesystem I/O.
// Returns a newly allocated nameserver snapshot owned by `alloc`.
_resolv_snapshot_nameservers :: proc(
	c:     ^Client,
	alloc: runtime.Allocator,
) -> (ns: []net.Endpoint, err: Error) {
	path := net.dns_configuration.resolv_conf
	if len(path) == 0 {
		return nil, Lookup_Error.Invalid_Config
	}

	// Stat outside the lock so filesystem syscalls never stall concurrent cache hits.
	mtime, serr := os.modification_time_by_path(path)
	if serr != nil {
		return nil, Lookup_Error.Invalid_Config
	}

	need_reload := false
	c_alloc: runtime.Allocator
	sync.mutex_lock(&c._mutex)
	c_alloc = c.allocator
	if c._os_config.loaded && c._os_config.resolv_mtime == mtime {
		ns, err = slice.clone(c._os_config.nameservers, alloc)
	} else {
		need_reload = true
	}
	sync.mutex_unlock(&c._mutex)

	if !need_reload {
		return ns, err
	}

	// Read and parse completely outside the lock.
	data, rerr := os.read_entire_file(path, c_alloc)
	if rerr != nil {
		return nil, Lookup_Error.Invalid_Config
	}
	parsed := net.parse_resolv_conf(string(data), c_alloc)
	delete(data, c_alloc)

	old: []net.Endpoint
	sync.mutex_lock(&c._mutex)
	old = c._os_config.nameservers
	c._os_config.nameservers  = parsed
	c._os_config.resolv_mtime = mtime
	c._os_config.loaded       = true
	ns, err = slice.clone(c._os_config.nameservers, alloc)
	sync.mutex_unlock(&c._mutex)

	delete(old, c_alloc)
	return ns, err
}

_resolve_start :: proc(inf: ^_In_Flight) {
	c := inf.client
	timeout := _effective_timeout(c)

	// 1. Custom nameservers bypass mDNS and `/etc/resolv.conf`.
	if len(c.opts.nameservers) > 0 {
		_wire_resolve_start(inf, c.opts.nameservers, timeout)
		return
	}

	// 2. `.local` hostnames resolve via non-blocking mDNS.
	if strings.has_suffix(inf.key.hostname, ".local") {
		if inf.key.pref == .IP6 {
			mdns_ns := [?]net.Endpoint{net.IP6_mDNS_Broadcast, net.IP4_mDNS_Broadcast}
			_wire_resolve_start(inf, mdns_ns[:], timeout)
		} else {
			mdns_ns := [?]net.Endpoint{net.IP4_mDNS_Broadcast, net.IP6_mDNS_Broadcast}
			_wire_resolve_start(inf, mdns_ns[:], timeout)
		}
		return
	}

	// 3. Refresh mtime-cached `/etc/resolv.conf` without holding `c._mutex` across I/O.
	ns_slice, nerr := _resolv_snapshot_nameservers(c, inf.allocator)
	if nerr != nil {
		_on_resolve_done(inf, nerr)
		return
	}

	_wire_resolve_start(inf, ns_slice, timeout, take_ownership = true)
}
