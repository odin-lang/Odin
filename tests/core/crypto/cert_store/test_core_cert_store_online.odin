#+build !js
#+build !wasi
package test_core_cert_store

import "core:bytes"
import "core:crypto/cert_store"
import "core:crypto/tls"
import "core:fmt"
import "core:io"
import "core:log"
import "core:net"
import "core:strings"
import "core:testing"
import "core:time"

NETWORK_WAIT :: 60 * time.Second when ODIN_PLATFORM_SUBTARGET == .Android else 0
TEST_TIMEOUT :: 3 * time.Minute

Site :: struct {
	host:   string,
	path:   string,
	expect: string,
}

SITES :: []Site{
	{"odin-lang.org", "/", "<title>Odin Programming Language</title>"},
	{"raw.githubusercontent.com", "/odin-lang/test-assets/master/README.md", ""},
}

Response :: struct {
	status: int,
	body:   []byte,
	raw:    [dynamic]byte,
}

Head :: struct {
	size:           int,
	status:         int,
	content_length: int,
	chunked:        bool,
}

@(test)
test_online_system_store :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, TEST_TIMEOUT)
	for site in SITES {
		resp, connected, err := https_get(site.host, site.path, nil)
		defer delete(resp.raw)
		if !connected {
			continue
		}
		url := fmt.tprintf("https://%s%s", site.host, site.path)
		testing.expectf(t, err == nil, "%s: %v", url, err)
		testing.expectf(t, resp.status == 200, "%s: status %d, response starts %q", url, resp.status, string(resp.raw[:min(len(resp.raw), 64)]))
		testing.expectf(t, len(resp.body) > 0, "%s: empty body", url)
		testing.expectf(t, strings.contains(string(resp.body), site.expect), "%s: body lacks %q", url, site.expect)
	}
}

@(test)
test_online_empty_store :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, TEST_TIMEOUT)
	store: cert_store.Store
	cert_store.init(&store)
	defer cert_store.destroy(&store)

	resp, connected, err := https_get(SITES[0].host, SITES[0].path, &store)
	defer delete(resp.raw)
	if connected {
		testing.expectf(t, err == tls.Protocol_Error.Unknown_Ca, "%s: got %v, want Unknown_Ca", SITES[0].host, err)
	}
}

https_get :: proc(host, path: string, store: ^cert_store.Store) -> (resp: Response, connected: bool, err: tls.Error) {
	tcp, dial_err := dial(host)
	if dial_err != nil {
		log.infof("%s: can't connect (%v), skipping", host, dial_err)
		return
	}
	connected = true
	_ = net.set_option(tcp, .Receive_Timeout, 30 * time.Second)

	sock: tls.Socket
	if err = tls.client_handshake(&sock, tcp, host, store, []tls.Alpn_Protocols{.Http_1_1}); err != nil {
		net.close(tcp)
		return
	}
	defer tls.close(&sock)

	request := fmt.tprintf("GET %s HTTP/1.1\r\nHost: %s\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n", path, host)
	_ = tls.send(&sock, transmute([]byte)request) or_return

	buf: [16 * 1024]byte
	head: Head
	head_ok: bool
	for {
		n, recv_err := tls.recv(&sock, buf[:])
		append(&resp.raw, ..buf[:n])
		head, head_ok = parse_head(resp.raw[:])
		if head_ok && head.content_length >= 0 && len(resp.raw) >= head.size + head.content_length {
			break
		}
		if recv_err != nil {
			if !head_ok || head.content_length >= 0 {
				err = recv_err
			}
			break
		}
	}
	if !head_ok {
		return
	}

	rest := resp.raw[head.size:]
	switch {
	case head.content_length >= 0:
		resp.body = rest[:min(head.content_length, len(rest))]
	case head.chunked:
		ok: bool
		resp.body, ok = dechunk(rest)
		if !ok {
			err = io.Error.Unexpected_EOF
			return
		}
	case:
		resp.body = rest
	}
	resp.status = head.status
	return
}

dial :: proc(host: string) -> (tcp: net.TCP_Socket, err: net.Network_Error) {
	start := time.tick_now()
	for {
		tcp, err = net.dial_tcp_from_hostname_with_port_override(host, 443)
		if err == nil || time.tick_since(start) >= NETWORK_WAIT {
			return
		}
		time.sleep(time.Second)
	}
}

parse_head :: proc(raw: []byte) -> (head: Head, ok: bool) {
	end := bytes.index(raw, transmute([]byte)string("\r\n\r\n"))
	if end < 0 {
		return
	}
	head.size = end + 4
	head.content_length = -1

	lines := string(raw[:end])
	status_line := strings.split_lines_iterator(&lines) or_return
	version, _, rest := strings.partition(status_line, " ")
	code, _, _ := strings.partition(rest, " ")
	if version != "HTTP/1.1" && version != "HTTP/1.0" || len(code) != 3 {
		return
	}
	head.status = parse_digits(code, 10) or_return

	for line in strings.split_lines_iterator(&lines) {
		name, sep, value := strings.partition(line, ":")
		if sep == "" {
			return
		}
		value = strings.trim_space(value)
		switch {
		case strings.equal_fold(name, "Content-Length"):
			head.content_length = parse_digits(value, 10) or_return
		case strings.equal_fold(name, "Transfer-Encoding"):
			head.chunked = strings.equal_fold(value, "chunked")
		}
	}
	if head.chunked {
		head.content_length = -1
	}
	return head, true
}

parse_digits :: proc(text: string, base: int) -> (n: int, ok: bool) {
	if text == "" {
		return
	}
	for c in transmute([]byte)text {
		digit: int
		switch c {
		case '0' ..= '9':
			digit = int(c - '0')
		case 'a' ..= 'f':
			digit = int(c - 'a') + 10
		case 'A' ..= 'F':
			digit = int(c - 'A') + 10
		case:
			return
		}
		if digit >= base || n > (max(int) - digit) / base {
			return
		}
		n = n * base + digit
	}
	return n, true
}

dechunk :: proc(data: []byte) -> (body: []byte, ok: bool) {
	in_pos, out_pos := 0, 0
	for {
		line_end := bytes.index(data[in_pos:], transmute([]byte)string("\r\n"))
		if line_end < 0 {
			return
		}
		size_text, _, _ := strings.partition(string(data[in_pos:][:line_end]), ";")
		size, size_ok := parse_digits(strings.trim_right(size_text, " \t"), 16)
		in_pos += line_end + 2
		switch {
		case !size_ok || size > len(data) - in_pos - 2:
			return
		case size == 0:
			return data[:out_pos], true
		case string(data[in_pos + size:][:2]) != "\r\n":
			return
		}
		copy(data[out_pos:], data[in_pos:][:size])
		out_pos += size
		in_pos += size + 2
	}
}
