#+private
#+build windows, linux, darwin, freebsd, netbsd, openbsd
package os

import "base:runtime"
import "core:strings"

/*
	Handle-anchored path resolution beneath an OS directory, shared by the backends that walk
	paths themselves (WASI delegates confinement to `path_open`). Each backend provides:

	- `_Confine_Handle`: an open directory or file
	- `_confine_close(h)`
	- `_confine_verify_dir(dir) -> (_Confine_Handle, Error)`: `dir`'s handle, or `.Invalid_Dir`
	- `_confine_step(dir_h, comp, allocator) -> (h, kind, target, err)`: opens `comp` in `dir_h`
	  without following links; a link reports `.Link` and its relative `target`
	- `_confine_final_link(dir_h, comp, allocator) -> (target, is_link, err)`: the relative target
	  if `comp` is a link

	A path or link target that leaves the root, absolute or through `..`, is `.Permission_Denied`.
*/

_Confine_Parent :: struct {
	h:    _Confine_Handle,
	owns: bool,   // `false` when `h` is the root itself, which the caller doesn't own
	leaf: string, // `""` when the path resolves to `h` itself
	rel:  string, // `h`'s path below the root, `/`-separated; only real directories, no links, `.` or `..`
}

_confine_release :: proc(p: _Confine_Parent) {
	if p.owns {
		_confine_close(p.h)
	}
}

_confine_resolve :: proc(dir: ^File, path: string, follow_final: bool, allocator: runtime.Allocator) -> (p: _Confine_Parent, err: Error) {
	root := _confine_verify_dir(dir) or_return
	_confine_validate_input(path) or_return

	temp_allocator := TEMP_ALLOCATOR_GUARD({allocator})
	stack := make([dynamic]_Confine_Handle, 0, 16, temp_allocator) or_return
	append(&stack, root) or_return
	defer for h in stack[1:] {
		_confine_close(h)
	}
	names := make([dynamic]string, 0, 16, temp_allocator) or_return // names[i] opened stack[i + 1]

	todo := clone_string(path, temp_allocator) or_return
	links := 0
	for {
		comp, has_more, ok := _confine_next_component(&todo)
		if !ok {
			break
		}
		if comp == "." {
			continue
		}
		if comp == ".." {
			if len(stack) <= 1 {
				return {}, .Permission_Denied
			}
			_confine_close(pop(&stack))
			pop(&names)
			continue
		}
		top := stack[len(stack) - 1]

		target, rest: string
		if has_more {
			h, kind, t := _confine_step(top, comp, temp_allocator) or_return
			switch kind {
			case .Dir:
				if _, aerr := append(&stack, h); aerr != nil {
					_confine_close(h)
					return {}, aerr
				}
				append(&names, comp) or_return
				continue
			case .File:
				_confine_close(h)
				return {}, .Invalid_Dir
			case .Link:
				target, rest = t, todo
			}
		} else {
			is_link := false
			if follow_final {
				target, is_link = _confine_final_link(top, comp, temp_allocator) or_return
			}
			if !is_link {
				p.leaf = clone_string(comp, allocator) or_return
				break
			}
		}

		links += 1
		if links > _CONFINE_MAX_LINKS {
			return {}, .Invalid_Path
		}
		todo = _confine_join_symlink(target, rest, temp_allocator) or_return
	}

	p.rel = strings.join(names[:], "/", allocator) or_return
	if len(stack) == 1 {
		p.h = root
	} else {
		p.h, p.owns = pop(&stack), true
	}
	return p, nil
}
