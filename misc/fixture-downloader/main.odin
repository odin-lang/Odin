package fixture_downloader

import "core:archive/zip"
import "core:bytes"
import "core:crypto/hmac"
import "core:crypto/tls"
import "core:encoding/hex"
import "core:flags"
import "core:fmt"
import "core:io"
import "core:net"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strings"

main :: proc() {
	options: Options
	if err := flags.parse(&options, os.args[1:]); err != nil {
		usage(err)
	}

	set: Fixture_Set
	for s in SETS {
		if s.name == options.set {
			set = s
		}
	}
	if set.name == "" {
		fmt.eprint(USAGE)
		fmt.eprintfln("Unknown fixture set %q", options.set)
		os.exit(1)
	}

	root, root_ok := odin_root()
	if !root_ok {
		fmt.eprintln("❌ Could not find the Odin root: set ODIN_ROOT, or put odin on the PATH")
		os.exit(1)
	}

	suites, suites_ok := read_suites(join(root, set.directory))
	if !suites_ok {
		os.exit(2)
	}
	os.exit(report(suites) if options.update else sync(set, suites, options.debug))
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
	os.exit(1)
}

odin_root :: proc() -> (root: string, ok: bool) {
	if root, ok = os.lookup_env_alloc("ODIN_ROOT", context.allocator); ok && root != "" {
		return
	}
	state, stdout, _, err := os.process_exec({command = {"odin", "root"}}, context.allocator)
	root = strings.trim_space(string(stdout))
	return root, err == nil && state.success && root != ""
}

read_suites :: proc(assets: string) -> (suites: []Suite, ok: bool) {
	infos, err := os.read_all_directory_by_path(assets, context.allocator)
	if err != nil {
		fmt.printfln("❌ Could not read %s: %v", assets, err)
		return
	}
	names: [dynamic]string
	for info in infos {
		if info.type == .Regular && strings.has_suffix(info.name, ".manifest") {
			append(&names, strings.trim_suffix(info.name, ".manifest"))
		}
	}
	slice.sort(names[:])

	list: [dynamic]Suite
	label_width := 0
	for name in names {
		suite := Suite{name = name, manifest = join(assets, fmt.tprintf("%s.manifest", name)), path = join(assets, name)}
		read_manifest(&suite) or_return
		append(&list, suite)
		label_width = max(label_width, len(name) + 1)
	}
	for &suite in list {
		suite.label = fmt.aprintf("%-*s", label_width, fmt.tprintf("%s:", suite.name))
	}
	return list[:], true
}

read_manifest :: proc(suite: ^Suite) -> bool {
	data, err := os.read_entire_file_from_path(suite.manifest, context.allocator)
	if err != nil {
		fmt.printfln("❌ Could not read %s: %v", suite.manifest, err)
		return false
	}
	text := string(data)
	number := 0
	for line in strings.split_lines_iterator(&text) {
		number += 1
		fields := line
		size_text, any := strings.fields_iterator(&fields)
		if !any || size_text[0] == '#' {
			continue
		}
		digest, _ := strings.fields_iterator(&fields)
		name, _ := strings.fields_iterator(&fields)
		_, extra := strings.fields_iterator(&fields)
		size, size_ok := parse_digits(size_text, 10)
		if !size_ok || len(digest) != 2 * DIGEST_SIZE || name == "" || extra {
			fmt.printfln(`❌ %s:%d: expected "<size> <hmac> <path>"`, suite.manifest, number)
			return false
		}
		if !valid_path(name) {
			fmt.printfln("❌ %s:%d: invalid path %s", suite.manifest, number, name)
			return false
		}
		entry := Entry{name, size, strings.to_lower(digest)}
		if name == fmt.tprintf("%s.zip", suite.name) {
			suite.archive, suite.has_archive = entry, true
		} else {
			append(&suite.files, entry)
		}
	}
	return true
}

valid_path :: proc(name: string) -> bool {
	if name[0] == '/' {
		return false
	}
	for c in transmute([]byte)name {
		if c <= ' ' || c == 0x7f || strings.index_byte(`\:%?#`, c) >= 0 {
			return false
		}
	}
	parts := name
	for part in strings.split_iterator(&parts, "/") {
		if part == ".." {
			return false
		}
	}
	return true
}

sync :: proc(set: Fixture_Set, suites: []Suite, debug: bool) -> int {
	count_width := 1
	for suite in suites {
		count_width = max(count_width, len(fmt.tprint(len(suite.files) + int(suite.has_archive))))
	}
	for suite in suites {
		if code := sync_suite(set, suite, debug, count_width); code != 0 {
			fmt.println("\nIf you changed these assets on purpose, run with -update to list the manifest lines to use.")
			return code
		}
	}
	return 0
}

sync_suite :: proc(set: Fixture_Set, suite: Suite, debug: bool, count_width: int) -> int {
	needed: [dynamic]Entry
	defer delete(needed)
	cost := 0
	for entry in suite.files {
		if state, _, _ := local_state(suite.path, entry); state != .Ok {
			append(&needed, entry)
			cost += entry.size + REQUEST_OVERHEAD
		}
	}

	files := "file " if len(suite.files) == 1 else "files"
	if len(needed) == 0 {
		fmt.printfln("%s all %*d %s present and verified.", suite.label, count_width, len(suite.files), files)
		return 0
	}
	use_archive := suite.has_archive && suite.archive.size + REQUEST_OVERHEAD < cost
	what := suite.archive.name if use_archive else "it individually" if len(needed) == 1 else "them individually"
	fmt.printfln("%s %*d of %*d %s missing or changed, downloading %s.", suite.label, count_width, len(needed), count_width, len(suite.files), files, what)
	if use_archive {
		return fetch_archive(set, suite, needed[:], debug)
	}
	for entry in needed {
		data, ok := fetch(set, suite, entry)
		defer delete(data)
		if !ok || !save(suite, entry, data, debug) {
			return 1
		}
	}
	return 0
}

fetch_archive :: proc(set: Fixture_Set, suite: Suite, needed: []Entry, debug: bool) -> int {
	data, ok := fetch(set, suite, suite.archive)
	defer delete(data)
	if !ok {
		return 1
	}

	r: zip.Reader
	if err := zip.open_from_bytes(&r, data); err != nil {
		fmt.printfln("❌ Could not open %s: %v", suite.archive.name, err)
		return 1
	}
	defer zip.close_reader(&r)

	member: [dynamic]byte
	defer delete(member)
	for entry in needed {
		fi, handle, found, _ := zip.find(&r, entry.name)
		if !found || fi.type == .Directory {
			fmt.printfln("❌ %s is not in %s", entry.name, suite.archive.name)
			return 3
		}
		if err := zip.extract_to_dynamic(&r, handle, &member); err != nil {
			fmt.printfln("❌ Could not extract %s from %s: %v", entry.name, suite.archive.name, err)
			return 4
		}
		if !verify(entry, member[:]) {
			return 4
		}
		if !save(suite, entry, member[:], debug) {
			return 1
		}
	}
	return 0
}

fetch :: proc(set: Fixture_Set, suite: Suite, entry: Entry) -> ([]byte, bool) {
	path := fmt.tprintf("/%s/%s/%s/%s", set.repo, set.commit, suite.name, entry.name)
	body, status, err := https_get(path)
	switch {
	case err != nil:
		fmt.printfln("❌ Could not download https://%s%s: %v", HOST, path, err)
	case status != 200:
		fmt.printfln("❌ Could not download https://%s%s: HTTP status %d", HOST, path, status)
	case verify(entry, body):
		return body, true
	}
	delete(body)
	return nil, false
}

verify :: proc(entry: Entry, data: []byte) -> bool {
	if len(data) != entry.size {
		fmt.printfln("❌ Expected %d bytes, got %d for %s", entry.size, len(data), entry.name)
		return false
	}
	if actual := digest_bytes(data); actual != entry.digest {
		fmt.printfln("❌ Expected %s, got %s for %s", entry.digest, actual, entry.name)
		return false
	}
	return true
}

save :: proc(suite: Suite, entry: Entry, data: []byte, debug: bool) -> bool {
	path := join(suite.path, entry.name)
	part := fmt.tprintf("%s.part", path)
	err := os.make_directory_all(os.dir(path))
	if err == nil || err == .Exist {
		err = os.write_entire_file_from_bytes(part, data)
	}
	if err == nil {
		err = os.rename(part, path)
	}
	if err != nil {
		fmt.printfln("❌ Could not write %s: %v", path, err)
		return false
	}
	if debug {
		fmt.printfln("✅ %s *%s", entry.digest, entry.name)
	}
	return true
}

report :: proc(suites: []Suite) -> int {
	fmt.println("Comparing local assets against the manifests, nothing will be downloaded or written.\n")
	for suite in suites {
		report_suite(suite)
	}
	return 0
}

report_suite :: proc(suite: Suite) {
	changed, added: [dynamic]Entry
	missing: [dynamic]string
	defer delete(changed)
	defer delete(added)
	defer delete(missing)
	for entry in suite.files {
		switch state, size, digest := local_state(suite.path, entry); state {
		case .Ok:
		case .Changed:
			append(&changed, Entry{entry.name, size, digest})
		case .Missing:
			append(&missing, entry.name)
		}
	}

	if os.is_dir(suite.path) {
		skip := make(map[string]bool)
		defer delete(skip)
		skip[suite.archive.name] = suite.has_archive
		for entry in suite.files {
			skip[entry.name] = true
		}
		state, stdout, _, err := os.process_exec({working_dir = suite.path, command = {"git", "ls-files", "-z", "."}}, context.allocator)
		if err == nil && state.success {
			tracked := string(stdout)
			for name in strings.split_iterator(&tracked, "\x00") {
				skip[name] = true
			}
		}
		find_untracked(suite.path, "", skip, &added)
	}

	if len(changed) == 0 && len(missing) == 0 && len(added) == 0 {
		fmt.printfln("%s matches %s", suite.label, suite.manifest)
		return
	}

	width := len(SIZE_HEADER)
	for list in ([][]Entry{suite.files[:], {suite.archive}, changed[:], added[:]}) {
		for entry in list {
			width = max(width, len(fmt.tprint(entry.size)))
		}
	}
	fmt.printfln("%s differs from %s", suite.label, suite.manifest)
	if len(changed) > 0 {
		fmt.println("  Changed:")
		for entry in changed {
			fmt.printfln("%-*d %s %s", width, entry.size, entry.digest, entry.name)
		}
	}
	if len(added) > 0 {
		fmt.println("  Not in manifest:")
		for entry in added {
			fmt.printfln("%-*d %s %s", width, entry.size, entry.digest, entry.name)
		}
	}
	if len(missing) > 0 && len(missing) == len(suite.files) {
		fmt.printfln("  None of the %d %s on disk. Run without -update to download %s.", len(missing), "file is" if len(missing) == 1 else "files are", "it" if len(missing) == 1 else "them")
	} else if len(missing) > 0 {
		fmt.println("  Missing on disk:")
		for name in missing {
			fmt.println(name)
		}
	}
	if suite.has_archive && (len(changed) > 0 || len(added) > 0) {
		fmt.printfln("  Rebuild %s and update its line as well.", suite.archive.name)
	}
	fmt.println()
}

find_untracked :: proc(root, relative: string, skip: map[string]bool, added: ^[dynamic]Entry) {
	infos, err := os.read_all_directory_by_path(join(root, relative), context.allocator)
	if err != nil {
		return
	}
	defer os.file_info_slice_delete(infos, context.allocator)
	files, dirs: [dynamic]string
	defer delete(files)
	defer delete(dirs)
	for info in infos {
		append(&dirs if info.type == .Directory else &files, info.name)
	}
	slice.sort(files[:])
	slice.sort(dirs[:])
	for name in files {
		path := slashpath.join({relative, name}, context.temp_allocator)
		if skip[path] || name == ".gitignore" || strings.has_suffix(name, ".part") {
			continue
		}
		data, read_err := os.read_entire_file_from_path(join(root, path), context.allocator)
		if read_err == nil {
			append(added, Entry{path, len(data), digest_bytes(data)})
			delete(data)
		}
	}
	for name in dirs {
		find_untracked(root, slashpath.join({relative, name}, context.temp_allocator), skip, added)
	}
}

local_state :: proc(base: string, entry: Entry) -> (state: Local_State, size: int, digest: string) {
	data, err := os.read_entire_file_from_path(join(base, entry.name), context.allocator)
	if err != nil {
		return .Missing, 0, ""
	}
	defer delete(data)
	size, digest = len(data), digest_bytes(data)
	return .Ok if size == entry.size && digest == entry.digest else .Changed, size, digest
}

digest_bytes :: proc(data: []byte) -> string {
	tag: [DIGEST_SIZE]byte
	hmac.sum(HMAC_ALGORITHM, tag[:], data, transmute([]byte)string(HMAC_KEY))
	return string(hex.encode(tag[:], context.temp_allocator))
}

join :: proc(elems: ..string) -> string {
	path, _ := os.join_path(elems, context.temp_allocator)
	return path
}

https_get :: proc(path: string) -> (body: []byte, status: int, err: Download_Error) {
	tcp := net.dial_tcp_from_hostname_with_port_override(HOST, 443) or_return
	_ = net.set_option(tcp, .Receive_Timeout, RECEIVE_TIMEOUT)

	sock: tls.Socket
	if handshake_err := tls.client_handshake(&sock, tcp, HOST, nil, []tls.Alpn_Protocols{.Http_1_1}); handshake_err != nil {
		net.close(tcp)
		return nil, 0, handshake_err
	}
	defer tls.close(&sock)

	request := fmt.tprintf("GET %s HTTP/1.1\r\nHost: %s\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n", path, HOST)
	if _, send_err := tls.send(&sock, transmute([]byte)request); send_err != nil {
		return nil, 0, send_err
	}

	raw: [dynamic]byte
	buf: [16 * 1024]byte
	head: Head
	head_ok: bool
	for {
		n, recv_err := tls.recv(&sock, buf[:])
		append(&raw, ..buf[:n])
		head, head_ok = parse_head(raw[:])
		if head_ok && head.content_length >= 0 && len(raw) >= head.size + head.content_length {
			break
		}
		if recv_err != nil {
			if !head_ok || head.content_length >= 0 {
				err = recv_err
			}
			break
		}
	}

	rest := raw[head.size:]
	switch {
	case err != nil:
	case !head_ok:
		err = tls.Error(io.Error.Unexpected_EOF)
	case head.content_length >= 0:
		body = rest[:head.content_length]
	case head.chunked:
		ok: bool
		if body, ok = dechunk(rest); !ok {
			err = tls.Error(io.Error.Unexpected_EOF)
		}
	case:
		body = rest
	}
	if err != nil {
		delete(raw)
		return nil, 0, err
	}
	n := copy(raw[:], body)
	return raw[:n], head.status, nil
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

// Not `strconv.parse_int`: it also takes a sign and `_` separators, which no manifest size or HTTP
// number may contain. This is the parser fuzzed with the `core:crypto/cert_store` online tests.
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
