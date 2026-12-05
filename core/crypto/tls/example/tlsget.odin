// A very minimal https client to test the TLS package.
// IMPORTANT: Not to be conflated with the upcoming `core:net/*` package with full support,
// or to be considered as our idea of production-quality method to do https in any way.
// When present, this example will update to use that instead.
package tlsget

import "core:crypto/cert_store"
import "core:crypto/tls"
import "core:flags"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"

Options :: struct {
	host:  string `args:"pos=0,required"`,
	roots: string `args:"pos=1"`,
}

USAGE :: `usage:
  tlsget <host>              connects to <host>:443, trusting the operating system's roots,
                             and prints the response's status line for /
  tlsget <host> <roots.pem>  the same, trusting only the roots in <roots.pem>
  tlsget -help               shows the usage
`

main :: proc() {
	options: Options
	if err := flags.parse(&options, os.args[1:]); err != nil {
		usage(err)
	}

	store: ^cert_store.Store
	custom: cert_store.Store
	cert_store.init(&custom)
	defer cert_store.destroy(&custom)
	if options.roots != "" {
		pem, read_err := os.read_entire_file(options.roots, context.allocator)
		if read_err != nil {
			fmt.eprintfln("%s: %v", options.roots, read_err)
			os.exit(1)
		}
		err := cert_store.append_pem(&custom, pem)
		delete(pem)
		if err != nil {
			fmt.eprintfln("%s: %v", options.roots, err)
			os.exit(1)
		}
		store = &custom
	}

	tcp, dial_err := net.dial_tcp_from_hostname_with_port_override(options.host, 443)
	if dial_err != nil {
		fmt.eprintfln("%s: %v", options.host, dial_err)
		os.exit(1)
	}
	socket: tls.Socket
	if err := tls.client_handshake(&socket, tcp, options.host, store); err != nil {
		net.close(tcp)
		fmt.eprintfln("%s: %v", options.host, err)
		os.exit(1)
	}
	defer tls.close(&socket)
	fmt.printfln("%s: verified, %v", options.host, socket.cipher_suite)

	request := fmt.tprintf("GET / HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n", options.host)
	if _, err := tls.send(&socket, transmute([]byte)request); err != nil {
		fmt.eprintfln("%s: %v", options.host, err)
		os.exit(1)
	}
	buf: [4096]byte
	n, err := tls.recv(&socket, buf[:])
	if n == 0 {
		fmt.eprintfln("%s: %v", options.host, err)
		os.exit(1)
	}
	status, _, _ := strings.partition(string(buf[:n]), "\r\n")
	fmt.println(status)
}

usage :: proc(err: flags.Error) -> ! {
	if _, help := err.(flags.Help_Request); help {
		fmt.print(USAGE)
		os.exit(0)
	}
	fmt.eprint(USAGE)
	if len(os.args) > 1 {
		flags.print_errors(Options, err, os.args[0])
	}
	os.exit(2)
}
