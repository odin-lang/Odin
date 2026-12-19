#+build linux, freebsd, netbsd, openbsd
#+private
package cert_store

import "base:runtime"
import "core:crypto/x509"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"

_verify_system :: proc(
	leaf:          ^x509.Certificate,
	intermediates: []^x509.Certificate,
	host_name:     string,
	now:           time.Time,
	allocator:     runtime.Allocator,
) -> x509.Error {
	sync.once_do(&system_once, load_system_roots)
	return verify_x509(system_store.roots[:], leaf, intermediates, host_name, now, allocator)
}

@(private="file")
system_store: Store

@(private="file")
system_once: sync.Once

@(private="file")
load_system_roots :: proc() {
	allocator := runtime.heap_allocator()
	init(&system_store, allocator)

	if file := os.get_env("SSL_CERT_FILE", allocator); file != "" {
		append_file(file, allocator)
		delete(file, allocator)
	} else {
		for path in SYSTEM_ROOT_FILES {
			if append_file(path, allocator) {
				break
			}
		}
	}

	if dirs := os.get_env("SSL_CERT_DIR", allocator); dirs != "" {
		rest := dirs
		for dir in strings.split_iterator(&rest, ":") {
			append_dir(dir, allocator)
		}
		delete(dirs, allocator)
	} else {
		for dir in SYSTEM_ROOT_DIRS {
			append_dir(dir, allocator)
		}
	}
}

@(private="file")
append_file :: proc(path: string, allocator: runtime.Allocator) -> (read: bool) {
	data, err := os.read_entire_file(path, allocator)
	if err != nil {
		return false
	}
	_ = append_pem(&system_store, data)
	delete(data, allocator)
	return true
}

@(private="file")
append_dir :: proc(dir: string, allocator: runtime.Allocator) {
	entries, err := os.read_all_directory_by_path(dir, allocator)
	if err != nil {
		return
	}
	for entry in entries {
		if entry.type != .Directory {
			append_file(entry.fullpath, allocator)
		}
	}
	os.file_info_slice_delete(entries, allocator)
}
