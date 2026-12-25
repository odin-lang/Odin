package net

/*
	Package net implements cross-platform Berkeley Sockets, DNS resolution and associated procedures.
	For other protocols and their features, see subdirectories of this package.
*/

/*
	Copyright 2022 Tetralux             <tetraluxonpc@gmail.com>
	Copyright 2022 Colin Davidson       <colrdavidson@gmail.com>
	Copyright 2022 Jeroen van Rijn      <nom@duclavier.com>.
	Copyright 2024 Feoramund            <rune@swevencraft.org>.
	Copyright 2025 Christiano Haesbaert <haesbaert@haesbaert.org>.
	Made available under Odin's license.

	List of contributors:
		Tetralux:        Initial implementation
		Colin Davidson:  Linux platform code, OSX platform code, Odin-native DNS resolver
		Jeroen van Rijn: Cross platform unification, code style, documentation
		Feoramund:       FreeBSD platform code
		Haesbaert:       Security fixes
*/

@(require)
import "base:runtime"
import "core:bufio"
import "core:io"
import "core:mem"
import "core:strings"
import "core:time"

@(require)
import "core:sync"

dns_config_initialized: sync.Once
when ODIN_OS == .Windows {
	dns_configuration := DNS_Configuration{
		resolv_conf = "",
		hosts_file  = "%WINDIR%\\system32\\drivers\\etc\\hosts",
	}
} else when ODIN_OS == .Linux || ODIN_OS == .Darwin || ODIN_OS == .FreeBSD || ODIN_OS == .OpenBSD || ODIN_OS == .NetBSD {
	dns_configuration := DNS_Configuration{
		resolv_conf = "/etc/resolv.conf",
		hosts_file  = "/etc/hosts",
	}
} else {
	dns_configuration := DNS_Configuration{}
}

init_dns_configuration :: proc() {
	when ODIN_OS == .Windows || ODIN_OS == .Linux {
		_init_dns_configuration()
	}
}

/*
	Resolves a hostname to exactly one IP4 and IP6 endpoint.
	It's then up to you which one you use.
	Note that which address you use to open a socket, determines the type of the socket you get.

	Returns `ok=false` if the host name could not be resolved to any endpoints.

	Returned endpoints have the same port as provided in the string, or 0 if absent.
	If you want to use a specific port, just modify the field after the call to this procedure.

	If the hostname part of the endpoint is actually a string representation of an IP address, DNS resolution will be skipped.
	This allows you to pass both strings like "example.com:9000" and "1.2.3.4:9000" to this function end reliably get
	back an endpoint in both cases.
*/
resolve :: proc(hostname_and_maybe_port: string) -> (ep4, ep6: Endpoint, err: Network_Error) {
	target := parse_hostname_or_endpoint(hostname_and_maybe_port) or_return
	switch t in target {
	case Endpoint:
		// NOTE(tetra): The hostname was actually an IP address; nothing to resolve, so just return it.
		switch _ in t.address {
		case IP4_Address: ep4 = t
		case IP6_Address: ep6 = t
		case:             unreachable()
		}
		return

	case Host:
		err4, err6: Network_Error = ---, ---
		ep4, err4 = resolve_ip4(t.hostname)
		ep6, err6 = resolve_ip6(t.hostname)
		ep4.port  = t.port if err4 == nil else 0
		ep6.port  = t.port if err6 == nil else 0
		if err4 != nil && err6 != nil {
			err = err4
		}
		return
	}
	unreachable()
}

resolve_ip4 :: proc(hostname_and_maybe_port: string) -> (ep4: Endpoint, err: Network_Error) {
	target := parse_hostname_or_endpoint(hostname_and_maybe_port) or_return
	switch t in target {
	case Endpoint:
		// NOTE(tetra): The hostname was actually an IP address; nothing to resolve, so just return it.
		switch _ in t.address {
		case IP4_Address:
			return t, nil
		case IP6_Address:
			err = .Unable_To_Resolve
			return
		}
	case Host:
		recs: []DNS_Record

		if ODIN_OS != .Windows && strings.has_suffix(t.hostname, ".local") {
			recs, _ = get_dns_records_from_nameservers(t.hostname, .IP4, {IP4_mDNS_Broadcast}, nil, context.temp_allocator)
		} else {
			recs, _ = get_dns_records_from_os(t.hostname, .IP4, context.temp_allocator)
		}

		if len(recs) == 0 {
			err = .Unable_To_Resolve
			return
		}
		ep4 = {
			address = recs[0].(DNS_Record_IP4).address,
			port = t.port,
		}
		return
	}
	unreachable()
}

resolve_ip6 :: proc(hostname_and_maybe_port: string) -> (ep6: Endpoint, err: Network_Error) {
	target := parse_hostname_or_endpoint(hostname_and_maybe_port) or_return
	switch t in target {
	case Endpoint:
		// NOTE(tetra): The hostname was actually an IP address; nothing to resolve, so just return it.
		switch _ in t.address {
		case IP4_Address:
			err = .Unable_To_Resolve
			return
		case IP6_Address:
			return t, nil
		}
	case Host:
		recs: []DNS_Record

		if ODIN_OS != .Windows && strings.has_suffix(t.hostname, ".local") {
			recs, _ = get_dns_records_from_nameservers(t.hostname, .IP6, {IP6_mDNS_Broadcast}, nil, context.temp_allocator)
		} else {
			recs, _ = get_dns_records_from_os(t.hostname, .IP6, context.temp_allocator)
		}

		if len(recs) == 0 {
			err = .Unable_To_Resolve
			return
		}
		ep6 = {
			address = recs[0].(DNS_Record_IP6).address,
			port = t.port,
		}
		return
	}
	unreachable()
}

/*
	Performs a recursive DNS query for records of a particular type for the hostname using the OS.

	NOTE: This procedure instructs the DNS resolver to recursively perform CNAME requests on our behalf,
	meaning that DNS queries for a hostname will resolve through CNAME records until an
	IP address is reached.

	IMPORTANT: This procedure allocates memory for each record returned; deleting just the returned slice is not enough!
	See `destroy_records`.
*/
get_dns_records_from_os :: proc(hostname: string, type: DNS_Record_Type, allocator := context.allocator) -> (records: []DNS_Record, err: DNS_Error) {
	init_dns_configuration()
	return _get_dns_records_os(hostname, type, allocator)
}

/*
	A generic DNS client usable on any platform.
	Performs a recursive DNS query for records of a particular type for the hostname.

	NOTE: This procedure instructs the DNS resolver to recursively perform CNAME requests on our behalf,
	meaning that DNS queries for a hostname will resolve through CNAME records until an
	IP address is reached.

	IMPORTANT: This procedure allocates memory for each record returned; deleting just the returned slice is not enough!
	See `destroy_records`.
*/
get_dns_records_from_nameservers :: proc(hostname: string, type: DNS_Record_Type, name_servers: []Endpoint, host_overrides: []DNS_Record, allocator := context.allocator) -> (records: []DNS_Record, err: DNS_Error) {
	init_dns_configuration()
	context.allocator = allocator

	id: u16be
	rand_ok := runtime.random_generator_read_ptr(context.random_generator, &id, size_of(id))
	assert(rand_ok, "uninitialized gen/context.random_generator")

	dns_packet_buf: [DNS_PACKET_MIN_LEN]byte = ---
	dns_packet := make_dns_packet(dns_packet_buf[:], id, hostname, type) or_return

	dns_response_buf: [4096]u8 = ---
	dns_response: []u8
	for name_server in name_servers {
		conn, sock_err := make_unbound_udp_socket(family_from_endpoint(name_server))
		if sock_err != nil {
			return nil, .Connection_Error
		}
		defer close(conn)

		_ = send(conn, dns_packet[:], name_server) or_continue

		deadline := time.tick_add(time.tick_now(), time.Second * 1)
		for {
			timeout := time.tick_diff(time.tick_now(), deadline)
			if timeout < time.Millisecond {
				break
			}
			if set_option(conn, .Receive_Timeout, timeout) != nil {
				return nil, .Connection_Error
			}

			recv_sz, src := recv_udp(conn, dns_response_buf[:]) or_break
			if recv_sz < size_of(id) {
				continue
			}
			if src != name_server && !(is_multicast(name_server.address) && src.port == name_server.port) {
				continue
			}

			dns_response = dns_response_buf[:recv_sz]
			xid := transmute(u16be)[2]u8{dns_response[0], dns_response[1]}
			if xid != id {
				continue
			}

			rsp, _, _ok := parse_response(dns_response, type)
			if !_ok {
				return nil, .Server_Error
			}

			if len(rsp) == 0 {
				break
			}

			return rsp[:], nil
		}
	}

	return
}

DNS_PACKET_MIN_LEN :: (size_of(u16be) * 6) + NAME_MAX + (size_of(u16be) * 2)

make_dns_packet :: proc(buf: []byte, id: u16be, hostname: string, type: DNS_Record_Type) -> (packet: []byte, err: DNS_Error) {
	assert(len(buf) >= DNS_PACKET_MIN_LEN)

	hdr := DNS_Header{
		id = id,
		is_response = false,
		opcode = 0,
		is_authoritative = false,
		is_truncated = false,
		is_recursion_desired = true,
		is_recursion_available = false,
		response_code = DNS_Response_Code.No_Error,
	}

	_, bits := pack_dns_header(hdr)
	dns_hdr := [6]u16be{}
	dns_hdr[0] = id
	dns_hdr[1] = bits
	dns_hdr[2] = 1

	dns_query := [2]u16be{ u16be(type), 1 }

	b := strings.builder_from_slice(buf[:])

	strings.write_bytes(&b, mem.slice_data_cast([]u8, dns_hdr[:]))
	ok := encode_hostname(&b, hostname)
	if !ok {
		return nil, .Invalid_Hostname_Error
	}
	strings.write_bytes(&b, mem.slice_data_cast([]u8, dns_query[:]))

	return buf[:strings.builder_len(b)], nil
}

// `records` slice is also destroyed.
destroy_dns_records :: proc(records: []DNS_Record, allocator := context.allocator) {
	for rec in records {
		destroy_dns_record(rec, allocator)
	}

	delete(records, allocator)
}

/*
	TODO(cloin): Does the DNS Resolver need to recursively hop through CNAMEs to get the IP
	or is that what recursion desired does? Do we need to handle recursion unavailable?
	How do we deal with is_authoritative / is_truncated?
*/

NAME_MAX  :: 255
LABEL_MAX :: 63

pack_dns_header :: proc(hdr: DNS_Header) -> (id: u16be, bits: u16be) {
	id = hdr.id
	bits = hdr.opcode << 1 | u16be(hdr.response_code)
	if hdr.is_response {
		bits |= 1 << 15
	}
	if hdr.is_authoritative {
		bits |= 1 << 10
	}
	if hdr.is_truncated {
		bits |= 1 << 9
	}
	if hdr.is_recursion_desired {
		bits |= 1 << 8
	}
	if hdr.is_recursion_available {
		bits |= 1 << 7
	}

	return id, bits
}

unpack_dns_header :: proc(id: u16be, bits: u16be) -> (hdr: DNS_Header) {
	hdr.id = id
	hdr.is_response            = (bits & (1 << 15)) != 0
	hdr.opcode                 = (bits >> 11) & 0xF
	hdr.is_authoritative       = (bits & (1 << 10)) != 0
	hdr.is_truncated           = (bits & (1 <<  9)) != 0
	hdr.is_recursion_desired   = (bits & (1 <<  8)) != 0
	hdr.is_recursion_available = (bits & (1 <<  7)) != 0
	hdr.response_code          = DNS_Response_Code(bits & 0xF)

	return hdr
}

parse_resolv_conf :: proc(resolv_str: string, allocator := context.allocator) -> (name_servers: []Endpoint) {
	resolv_str := resolv_str
	id_str := "nameserver"
	id_len := len(id_str)

	_name_servers := make([dynamic]Endpoint, 0, allocator)
	for raw_line in strings.split_lines_iterator(&resolv_str) {
		line := strings.trim_left_space(raw_line)
		if len(line) == 0 || line[0] == '#' || line[0] == ';' {
			continue
		}

		if len(line) <= id_len || strings.compare(line[:id_len], id_str) != 0 || (line[id_len] != ' ' && line[id_len] != '\t') {
			continue
		}

		server_ip_str := strings.trim_left_space(line[id_len:])
		if end := strings.index_any(server_ip_str, " \t#;"); end >= 0 {
			server_ip_str = server_ip_str[:end]
		}
		if len(server_ip_str) == 0 {
			continue
		}

		ep, ep_ok := parse_endpoint(server_ip_str)
		if !ep_ok {
			continue
		}
		if ep.port == 0 {
			ep.port = 53
		}
		append(&_name_servers, ep)
	}

	return _name_servers[:]
}

parse_hosts :: proc(stream: io.Stream, allocator := context.allocator) -> (hosts: []DNS_Host_Entry, ok: bool) {
	s := bufio.scanner_init(&{}, stream, allocator)
	defer bufio.scanner_destroy(s)

	resize(&s.buf, 256)

	_hosts: [dynamic]DNS_Host_Entry
	_hosts.allocator = allocator
	defer if !ok {
		for host in _hosts {
			delete(host.name, allocator)
		}
		delete(_hosts)
	}

	for bufio.scanner_scan(s) {
		line := bufio.scanner_text(s)

		line, _, _ = strings.partition(line, "#")
		(len(line) > 0) or_continue

		ip_str := strings.fields_iterator(&line) or_continue

		addr := parse_address(ip_str)
		(addr != nil) or_continue

		for hostname in strings.fields_iterator(&line) {
			(len(hostname) > 0) or_continue

			clone, alloc_err := strings.clone(hostname, allocator)
			if alloc_err != nil { return }

			_, alloc_err = append(&_hosts, DNS_Host_Entry{clone, addr})
			if alloc_err != nil { return }
		}
	}

	if bufio.scanner_error(s) != nil { return }

	hosts = _hosts[:]
	ok    = true
	return
}

// www.google.com -> 3www6google3com0
encode_hostname :: proc(b: ^strings.Builder, hostname: string) -> (ok: bool) {
	_hostname := strings.trim_suffix(hostname, ".")
	// RFC 1035 §2.3.4: wire name max is 255 octets = 253 presentation chars + leading length + trailing 0.
	if len(_hostname) == 0 || len(_hostname) > NAME_MAX - 2 || _hostname[len(_hostname)-1] == '.' {
		return
	}
	for section in strings.split_iterator(&_hostname, ".") {
		if len(section) == 0 || len(section) > LABEL_MAX {
			return
		}

		strings.write_byte(b, u8(len(section)))
		strings.write_string(b, section)
	}
	strings.write_byte(b, 0)

	return true
}

skip_hostname :: proc(packet: []u8, start_idx: int) -> (encode_size: int, ok: bool) {
	if start_idx < 0 || start_idx >= len(packet) {
		return
	}

	out_size := 0
	cur_idx := start_idx
	iteration_max := 0
	for cur_idx < len(packet) {
		b := packet[cur_idx]
		if b == 0 {
			out_size += 1
			return out_size, true
		}

		if iteration_max > 255 {
			return
		}

		// A compression pointer has the top two bits set (0xC0..0xFF) and terminates the name.
		if b & 0xC0 == 0xC0 {
			if cur_idx + 2 > len(packet) {
				return
			}
			out_size += 2
			return out_size, true
		}

		if b > LABEL_MAX {
			return
		}

		label_size := int(b) + 1
		idx2 := cur_idx + label_size
		if idx2 > len(packet) {
			return
		}

		out_size += label_size
		cur_idx = idx2
		iteration_max += 1
	}

	// Reached end of packet without a root label (0) or compression pointer.
	return
}

decode_hostname :: proc(packet: []u8, start_idx: int, allocator := context.allocator) -> (hostname: string, encode_size: int, ok: bool) {
	output := [NAME_MAX]u8{}
	b := strings.builder_from_slice(output[:])

	// If you're on level 0, update out_bytes, everything through a pointer
	// doesn't count towards this hostname's packet length

	// Evaluate tokens to generate the hostname
	out_size := 0
	level := 0
	print_size := 0
	cur_idx := start_idx
	iteration_max := 0
	labels_added := 0
	for cur_idx < len(packet) {
		if packet[cur_idx] == 0 {

			if (level == 0) {
				out_size += 1
			}

			break
		}

		if iteration_max > 255 {
			return
		}

		switch {

		// A pointer is when the two higher bits are set.
		case packet[cur_idx] & 0xC0 == 0xC0:
			if len(packet[cur_idx:]) < 2 {
				return
			}
			pkt := packet[cur_idx:cur_idx+2]
			val := (^u16be)(raw_data(pkt))^
			offset := int(val & 0x3FFF)
			// RFC 9267 a ptr should only point backwards, enough to avoid infinity.
			// "The offset at which this octet is located must be smaller than the offset
			// at which the compression pointer is located". Still keep iteration_max to
			// avoid tiny jumps.
			if offset > len(packet) || offset >= cur_idx {
				return
			}

			cur_idx = offset

			if (level == 0) {
				out_size += 2
				level += 1
			}

		// Validate label len
		case packet[cur_idx] > LABEL_MAX:
			return

		// This is a label, insert it into the hostname
		case:
			label_size := int(packet[cur_idx])
			idx2 := cur_idx + label_size + 1
			if idx2 < cur_idx + 1 || idx2 > len(packet) {
				return
			}

			if print_size + label_size + 1 > NAME_MAX {
				return
			}

			if labels_added > 0 {
				strings.write_byte(&b, '.')
			}
			strings.write_bytes(&b, packet[cur_idx+1:idx2])
			print_size += label_size + 1
			labels_added += 1

			cur_idx = idx2

			if (level == 0) {
				out_size += label_size + 1
			}
		}

		iteration_max += 1
	}

	if start_idx + out_size > len(packet) {
		return
	}

	return strings.clone(strings.to_string(b), allocator), out_size, true
}

// Uses RFC 952 & RFC 1123 (accepts an optional single trailing root dot).
validate_hostname :: proc(hostname: string) -> (ok: bool) {
	_hostname := strings.trim_suffix(hostname, ".")
	// RFC 1035 §2.3.4: wire name max is 255 octets (253 presentation chars without trailing dot).
	if len(_hostname) > NAME_MAX - 2 || len(_hostname) == 0 || _hostname[len(_hostname)-1] == '.' {
		return
	}

	if _hostname[0] == '-' {
		return
	}

	for label in strings.split_iterator(&_hostname, ".") {
		if len(label) > LABEL_MAX || len(label) == 0 {
			return
		}

		for ch in label {
			switch ch {
			case:
				return
			case 'a'..='z', 'A'..='Z', '0'..='9', '-', '_':
				continue
			}
		}
	}

	return true
}

parse_record :: proc(packet: []u8, cur_off: ^int, filter: DNS_Record_Type = nil, allocator := context.allocator) -> (record: DNS_Record, ok: bool) {
	context.allocator = allocator
	if cur_off^ < 0 || cur_off^ > len(packet) {
		return
	}
	record_buf := packet[cur_off^:]

	srv_record_name, hn_sz := decode_hostname(packet, cur_off^, context.temp_allocator) or_return
	// TODO(tetra): Not sure what we should call this.
	// Is it really only used in SRVs?
	// Maybe some refactoring is required?

	ahdr_sz := size_of(DNS_Record_Header)
	if len(record_buf) - hn_sz < ahdr_sz {
		return
	}

	record_hdr_bytes := record_buf[hn_sz:hn_sz+ahdr_sz]
	record_hdr := cast(^DNS_Record_Header)raw_data(record_hdr_bytes)

	data_sz := record_hdr.length
	data_off := cur_off^ + int(hn_sz) + int(ahdr_sz)
	if int(data_sz) > len(packet) - data_off {
		return
	}
	data := packet[data_off:data_off+int(data_sz)]
	cur_off^ += int(hn_sz) + int(ahdr_sz) + int(data_sz)

	if u16be(filter) != record_hdr.type {
		return nil, true
	}

	_record: DNS_Record
	#partial switch DNS_Record_Type(record_hdr.type) {
		case .IP4:
			if len(data) != 4 {
				return
			}

			addr := (^IP4_Address)(raw_data(data))^

			_record = DNS_Record_IP4{
				base = DNS_Record_Base{
					record_name = strings.clone(srv_record_name),
					ttl_seconds = u32(record_hdr.ttl),
				},
				address = addr,
			}

		case .IP6:
			if len(data) != 16 {
				return
			}

			addr := (^IP6_Address)(raw_data(data))^

			_record = DNS_Record_IP6{
				base = DNS_Record_Base{
					record_name = strings.clone(srv_record_name),
					ttl_seconds = u32(record_hdr.ttl),
				},
				address = addr,
			}

		case .CNAME:
			hostname, _ := decode_hostname(packet, data_off) or_return

			_record = DNS_Record_CNAME{
				base = DNS_Record_Base{
					record_name = strings.clone(srv_record_name),
					ttl_seconds = u32(record_hdr.ttl),
				},
				host_name = hostname,
			}

		case .TXT:
			_record = DNS_Record_TXT{
				base = DNS_Record_Base{
					record_name = strings.clone(srv_record_name),
					ttl_seconds = u32(record_hdr.ttl),
				},
				value = strings.clone(string(data)),
			}

		case .NS:
			name, _ := decode_hostname(packet, data_off) or_return

			_record = DNS_Record_NS{
				base = DNS_Record_Base{
					record_name = strings.clone(srv_record_name),
					ttl_seconds = u32(record_hdr.ttl),
				},
				host_name = name,
			}

		case .SRV:
			if len(data) <= 6 {
				return
			}

			_data := mem.slice_data_cast([]u16be, data)

			priority, weight, port := _data[0], _data[1], _data[2]
			target, _ := decode_hostname(packet, data_off + (size_of(u16be) * 3)) or_return

			// NOTE(tetra): Srv record name should be of the form '_servicename._protocol.hostname'
			// The record name is the name of the record.
			// Not to be confused with the _target_ of the record, which is--in combination with the port--what we're looking up
			// by making this request in the first place.

			record_name := strings.clone(srv_record_name)
			parts := strings.split_n(record_name, ".", 3, context.temp_allocator)
			if len(parts) != 3 {
				delete(record_name)
				delete(target)
				return
			}
			service_name, protocol_name := parts[0], parts[1]

			_record = DNS_Record_SRV{
				base = DNS_Record_Base{
					record_name = record_name,
					ttl_seconds = u32(record_hdr.ttl),
				},
				target        = target,
				service_name  = service_name,
				protocol_name = protocol_name,
				priority      = int(priority),
				weight        = int(weight),
				port          = int(port),
			}

		case .MX:
			if len(data) <= 2 {
				return
			}

			preference: u16be = mem.slice_data_cast([]u16be, data)[0]
			hostname, _ := decode_hostname(packet, data_off + size_of(u16be)) or_return

			_record = DNS_Record_MX{
				base = DNS_Record_Base{
					record_name = strings.clone(srv_record_name),
					ttl_seconds = u32(record_hdr.ttl),
				},
				host_name  = hostname,
				preference = int(preference),
			}

		case:
			return

	}

	return _record, true
}

/*
	DNS Query Response Format:
	- DNS_Header (packed)
	- Query Count
	- Answer Count
	- Authority Count
	- Additional Count
	- Query[]
		- Hostname -- encoded
		- Type
		- Class
	- Answer[]
		- DNS Record Data
	- Authority[]
		- DNS Record Data
	- Additional[]
		- DNS Record Data

	DNS Record Data:
	- DNS_Record_Header
	- Data[]
*/

_DNS_Response_Iterator :: struct {
	packet:           []u8,
	header:           DNS_Header,
	off:              int,
	answer_remaining: int,
}

_DNS_Raw_Record :: struct {
	name_off: int,
	header:   DNS_Record_Header,
	data_off: int,
	data:     []u8,
}

/*
Low-level, non-allocating DNS response parser initializer.

Validates the 12-byte header (requiring `is_response == true`) and skips the question section.
Inspect `it.header` (`id`, `is_truncated`, `response_code`), then call `_dns_response_iter_next`
to iterate Answer-section records without allocating.
*/
_dns_response_iter_init :: proc(packet: []u8, allow_zero_questions := false) -> (it: _DNS_Response_Iterator, ok: bool) {
	HEADER_SIZE_BYTES :: 12
	if len(packet) < HEADER_SIZE_BYTES {
		return
	}

	id := transmute(u16be)[2]u8{packet[0], packet[1]}
	bits := transmute(u16be)[2]u8{packet[2], packet[3]}
	hdr := unpack_dns_header(id, bits)
	if !hdr.is_response {
		return
	}

	qdcount := int(transmute(u16be)[2]u8{packet[4], packet[5]})
	ancount := int(transmute(u16be)[2]u8{packet[6], packet[7]})
	if qdcount > 1 || (!allow_zero_questions && qdcount != 1) {
		return
	}

	off := HEADER_SIZE_BYTES
	for _ in 0 ..< qdcount {
		dq_sz :: 4
		hn_sz := skip_hostname(packet, off) or_return
		if off + hn_sz + dq_sz > len(packet) {
			return
		}
		off += hn_sz + dq_sz
	}

	return _DNS_Response_Iterator{
		packet           = packet,
		header           = hdr,
		off              = off,
		answer_remaining = ancount,
	}, true
}

/*
Advances `it` to the next Answer-section record without allocating.

Returns `(rec, true, true)` for each record, `({}, false, true)` once all answer records have
been consumed, or `({}, false, false)` if the packet is malformed or truncated.
*/
_dns_response_iter_next :: proc(it: ^_DNS_Response_Iterator) -> (rec: _DNS_Raw_Record, more: bool, ok: bool) {
	if it.answer_remaining <= 0 {
		return {}, false, true
	}
	it.answer_remaining -= 1

	name_off := it.off
	hn_sz, hok := skip_hostname(it.packet, it.off)
	if !hok || it.off + hn_sz + size_of(DNS_Record_Header) > len(it.packet) {
		return {}, false, false
	}
	it.off += hn_sz

	rhdr: DNS_Record_Header
	mem.copy(&rhdr, &it.packet[it.off], size_of(rhdr))
	it.off += size_of(rhdr)

	data_len := int(rhdr.length)
	if it.off + data_len > len(it.packet) {
		return {}, false, false
	}
	data_off := it.off
	data := it.packet[data_off : data_off + data_len]
	it.off += data_len

	return _DNS_Raw_Record{
		name_off = name_off,
		header   = rhdr,
		data_off = data_off,
		data     = data,
	}, true, true
}

parse_response :: proc(response: []u8, filter: DNS_Record_Type = nil, allocator := context.allocator) -> (records: []DNS_Record, xid: u16be, ok: bool) {
	context.allocator = allocator

	it := _dns_response_iter_init(response, allow_zero_questions = true) or_return
	xid = it.header.id

	#partial switch it.header.response_code {
	case .No_Error:
	case .Name_Error:
		return nil, xid, true
	case:
		return nil, xid, false
	}

	_records := make([dynamic]DNS_Record, 0, allocator)

	for {
		raw_rec, more, rok := _dns_response_iter_next(&it)
		if !rok {
			destroy_dns_records(_records[:], allocator)
			return nil, 0, false
		}
		if !more {
			break
		}

		// Class IN (1), masking off the mDNS cache-flush top bit (0x8000).
		if (u16(raw_rec.header.class) & 0x7FFF) != 1 {
			continue
		}
		if u16be(filter) != raw_rec.header.type {
			continue
		}

		cur_off := raw_rec.name_off
		rec, rec_ok := parse_record(response, &cur_off, filter, allocator)
		if !rec_ok {
			destroy_dns_records(_records[:], allocator)
			return nil, 0, false
		}
		if rec != nil {
			append(&_records, rec)
		}
	}

	return _records[:], xid, true
}
