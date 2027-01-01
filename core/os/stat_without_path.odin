#+private
#+build !darwin
#+build !netbsd
#+build !freebsd
#+build !openbsd
#+build !linux
package os

// `_stat` without `fullpath` or `name`. Darwin, the BSDs and Linux get it with
// a single call that never builds the path; elsewhere it is `_stat` with the
// path dropped.
_stat_without_path :: proc(name: string) -> (fi: File_Info, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	info := _stat(name, temp_allocator) or_return
	info.fullpath, info.name = "", ""
	return info, nil
}
