#+vet explicit-allocators
package http_server

import "base:runtime"
import "base:intrinsics"

import "core:fmt"
import "core:io"
import "core:slice"
import "core:strings"

// Routes HTTP requests by method and URL path.
//
// Register routes with `route_get`, `route_post`, ..., `route_all` before starting the server,
// wrap `&r` with `router(&r)`, and free with `router_destroy(r)`. Both `r` and registered pattern
// strings must outlive the handler.
//
// **Patterns**:
// - Static segments match literally and are case-sensitive (e.g. `"/users/profile"`).
// - `:name` captures a single path segment (e.g. `"/users/:id"`), read via `route_params`,
//   `route_param`, or `route_param_int`.
// - `"*"` or a trailing `"/*"` matches any remaining path under that prefix (e.g. `"/static/*"`).
//   The matched remainder, starting with `'/'`, is returned by `route_suffix(ctx)`.
// - Query strings (`?a=1`) are ignored during matching; paths are split on `'/'` before
//   per-segment percent-decoding (so `%2F` stays within a single segment rather than acting as a
//   separator). Invalid escapes, `"."` / `".."` segments, backslashes, and control characters in
//   the decoded path respond with `404 Not Found`. This is only a basic layer of defense — do not
//   trust route parameters or paths as safe filesystem paths (use `respond_dir` to serve files).
//
// **Precedence & Conflicts**:
// - Method order: exact method -> `HEAD` falls back to `GET` (keeping method `.Head` so no body is
//   sent) -> `route_all` -> `405 Method Not Allowed` (with `Allow` header if another method matches) -> `404 Not Found`.
// - Pattern order: static > `:param` > wildcard.
// - Trailing slashes are equivalent on exact routes (`"/users"` and `"/users/"`), unless a prefix
//   wildcard is also registered (`"/static"` matches `"/static"`, `"/static/"` matches `"/static/*"`
//   with suffix `"/"`). Explicit `"/"` takes precedence over `"/*"` and `"*"`.
// - Ambiguous or duplicate routes panic at registration time.
//
// **Sub-Routers**:
// Mount another `router(&sub)` on a wildcard prefix (e.g. `route_all(&r, "/api/*", router(&api))`).
// The sub-router matches against the matched suffix while `route_target(ctx)` retains the full
// decoded path and `route_params(ctx)` accumulates outer and inner parameters.
//
// Example:
// 	api: http.Router
// 	defer http.router_destroy(api)
// 	http.route_get(&api, "/users/:id", proc(ctx: ^http.Ctx) {
// 		id, ok := http.route_param_int(ctx, "id")
// 		if !ok { ctx.res.status = .Bad_Request; http.respond(ctx); return }
// 		_ = id
// 		http.respond_plain(ctx, "user")
// 	})
//
// 	r: http.Router
// 	defer http.router_destroy(r)
// 	http.route_get(&r, "/", proc(ctx: ^http.Ctx) { http.respond_plain(ctx, "home") })
// 	http.route_get(&r, "/static/*", proc(ctx: ^http.Ctx) {
// 		http.respond_dir(ctx, "public", http.route_suffix(ctx))
// 	})
// 	http.route_all(&r, "/api/*", http.router(&api))
Router :: struct {
	allocator: runtime.Allocator,
	routes:    [Method]_Route_Trie,
	all:       _Route_Trie,
}

/* A registered route pairing its `handlers` chain with its pattern. */
Route :: struct {
	handlers: []Handler,
	pattern:  string,
}

/* A captured `:name` path parameter (`name` omits the leading `':'`). */
Route_Param :: struct {
	name:  string,
	value: string,
}

/* Creates a `Router` using `allocator` for all route trie allocations. Zero-initialized `Router` values default to `context.allocator` on first registration. */
@(require_results)
router_make :: proc(allocator := context.allocator) -> Router {
	return Router{
		allocator = allocator,
	}
}

/* Wraps `router` in a `Handler`. `router` must outlive the returned `Handler`. */
@(require_results)
router :: proc(router: ^Router) -> Handler {
	return handler(router, proc(user_data: rawptr, ctx: ^Ctx) {
		router := (^Router)(user_data)
		rline := ctx.req.line

		tx_alloc := transaction_allocator(ctx)
		match := context_get(ctx, _Route_Match)
		target: string
		if match == nil {
			add_err: runtime.Allocator_Error
			match, add_err = context_add(ctx, _Route_Match{})
			if add_err != nil {
				_invalid_request(_connection_of_context(ctx), .Internal_Server_Error)
				return
			}
			match.vars.allocator = tx_alloc

			without_query, _, _ := strings.partition(rline.target, "?")
			decoded, target_ok := _validate_and_decode_path(without_query, tx_alloc)
			if !target_ok {
				ctx.res.status = .Not_Found
				respond(ctx)
				return
			}
			match.target = decoded
			target       = without_query
		} else if match.suffix != "" {
			target = match.suffix
			match.suffix = ""
		} else {
			target, _, _ = strings.partition(rline.target, "?")
		}

		route := _route_trie_match(&router.routes[rline.method], target, &match.vars, &match.suffix, tx_alloc)
		if route == nil && rline.method == .Head {
			route = _route_trie_match(&router.routes[.Get], target, &match.vars, &match.suffix, tx_alloc)
		}
		if route == nil {
			route = _route_trie_match(&router.all, target, &match.vars, &match.suffix, tx_alloc)
			if route == nil {
				match.route = nil
				allow, has_allowed, allow_err := _router_allow_header(router, target, rline.method, tx_alloc)
				if allow_err != nil {
					_connection_abort(_connection_of_context(ctx))
					return
				}
				if has_allowed {
					ctx.res.status = .Method_Not_Allowed
					if hdr_err := set_header(ctx, .Allow, allow); hdr_err != nil {
						_connection_abort(_connection_of_context(ctx))
						return
					}
					respond(ctx)
					return
				}
				handler_404(ctx)
				return
			}
		}

		match.route = route
		handle(route.handlers, ctx)
	})
}

/* Frees memory allocated by `r`. */
router_destroy :: proc(r: Router) {
	for trie in r.routes {
		_route_trie_destroy(trie, r.allocator)
	}
	_route_trie_destroy(r.all, r.allocator)
}

/* Writes a human-readable overview of registered routes to `w`. */
write_routes :: proc(w: io.Writer, r: Router) {
	for routes, method in r.routes {
		fmt.wprintln(w, method_string(method))
		for st in routes.segments {
			_route_trie_write(w, st)
		}
	}
	fmt.wprintln(w, "ALL")
	for st in r.all.segments {
		_route_trie_write(w, st)
	}
}

/*
Returns all captured `:param` values in path order, or `nil` outside a `Router`.
*/
@(require_results)
route_params :: proc(ctx: ^Ctx) -> (params: []Route_Param) {
	match := context_get(ctx, _Route_Match)
	if match == nil { return nil }
	return match.vars[:]
}

/*
Returns the full percent-decoded request path without the query string.
*/
@(require_results)
route_target :: proc(ctx: ^Ctx) -> string {
	match := context_get(ctx, _Route_Match)
	if match == nil {
		return _decode_request_target(ctx) or_else ""
	}

	return match.target
}

@(private)
_route_raw_suffix :: proc(ctx: ^Ctx) -> (string, bool) {
	match := context_get(ctx, _Route_Match)
	if match == nil || match.suffix == "" { return "", false }
	return match.suffix, true
}

/*
Returns the percent-decoded path remainder matched by a prefix wildcard (including its leading `'/'`,
e.g. `"/a/b"` or `"/"`), or `""` for non-wildcard routes or outside a `Router`.
*/
@(require_results)
route_suffix :: proc(ctx: ^Ctx) -> string {
	raw, ok := _route_raw_suffix(ctx)
	if !ok { return "" }
	return _percent_decode(raw, plus_as_space = false, allocator = transaction_allocator(ctx)) or_else ""
}

/* Returns the value of the first parameter named `name`, or `""` if not found. */
route_param :: proc {
	route_param_from_params,
	route_param_from_ctx,
}

@(require_results)
route_param_from_params :: proc(params: []Route_Param, name: string) -> string {
	for param in params {
		if param.name == name { return param.value }
	}

	return ""
}

@(require_results)
route_param_from_ctx :: proc(ctx: ^Ctx, name: string) -> string {
	return route_param_from_params(route_params(ctx), name)
}

/*
Returns parameter `name` parsed as a non-negative base-10 integer,
or `(0, false)` if missing, invalid, or overflowing `int`.
*/
route_param_int :: proc {
	route_param_int_from_params,
	route_param_int_from_ctx,
}

@(require_results)
route_param_int_from_params :: proc(params: []Route_Param, name: string) -> (value: int, ok: bool) {
	return parse_int(route_param(params, name))
}

@(require_results)
route_param_int_from_ctx :: proc(ctx: ^Ctx, name: string) -> (value: int, ok: bool) {
	return route_param_int_from_params(route_params(ctx), name)
}

/* Registers a `GET` route for `pattern`. */
route_get :: proc(r: ^Router, pattern: string, handlers: ..Handler, loc := #caller_location) {
	_router_add(r, &r.routes[.Get], pattern, handlers, loc)
}

/* Registers a `POST` route for `pattern`. */
route_post :: proc(r: ^Router, pattern: string, handlers: ..Handler, loc := #caller_location) {
	_router_add(r, &r.routes[.Post], pattern, handlers, loc)
}

/* Registers a `DELETE` route for `pattern`. */
route_delete :: proc(r: ^Router, pattern: string, handlers: ..Handler, loc := #caller_location) {
	_router_add(r, &r.routes[.Delete], pattern, handlers, loc)
}

/* Registers a `PATCH` route for `pattern`. */
route_patch :: proc(r: ^Router, pattern: string, handlers: ..Handler, loc := #caller_location) {
	_router_add(r, &r.routes[.Patch], pattern, handlers, loc)
}

/* Registers a `PUT` route for `pattern`. */
route_put :: proc(r: ^Router, pattern: string, handlers: ..Handler, loc := #caller_location) {
	_router_add(r, &r.routes[.Put], pattern, handlers, loc)
}

/* Registers a `HEAD` route for `pattern`, overriding the `HEAD` -> `GET` fallback. */
route_head :: proc(r: ^Router, pattern: string, handlers: ..Handler, loc := #caller_location) {
	_router_add(r, &r.routes[.Head], pattern, handlers, loc)
}

/* Registers a `CONNECT` route for `pattern`. */
route_connect :: proc(r: ^Router, pattern: string, handlers: ..Handler, loc := #caller_location) {
	_router_add(r, &r.routes[.Connect], pattern, handlers, loc)
}

/* Registers an `OPTIONS` route for `pattern`. */
route_options :: proc(r: ^Router, pattern: string, handlers: ..Handler, loc := #caller_location) {
	_router_add(r, &r.routes[.Options], pattern, handlers, loc)
}

/* Registers a `TRACE` route for `pattern`. */
route_trace :: proc(r: ^Router, pattern: string, handlers: ..Handler, loc := #caller_location) {
	_router_add(r, &r.routes[.Trace], pattern, handlers, loc)
}

/*
Registers a fallback route matching any HTTP method after method-specific routes.
Useful for catch-alls and mounting sub-routers.
*/
route_all :: proc(r: ^Router, pattern: string, handlers: ..Handler, loc := #caller_location) {
	_router_add(r, &r.all, pattern, handlers, loc)
}

@(private="file")
_Route_Match :: struct {
	target: string,
	route:  ^Route,
	vars:   [dynamic]Route_Param,
	suffix: string,
}

_Route_Trie :: struct {
	segments: [dynamic]_Route_Trie,
	segment:  string,
	route:    Route,
}

_route_trie_destroy :: proc(t: _Route_Trie, allocator: runtime.Allocator) {
	for st in t.segments {
		_route_trie_destroy(st, allocator)
	}
	delete(t.route.handlers, allocator)
	delete(t.segments)
}

// Rejects overlapping prefix wildcards and equal-specificity (same depth & param count) collisions
// whose match result would otherwise depend on registration order.
_route_trie_check_conflicts :: proc(t: _Route_Trie, pattern: string, param_count := 0, is_root := true) -> Maybe(Route) {
	param_count, pattern := param_count, pattern
	if is_root && pattern == "*" {
		pattern = "/*"
	}

	is_prefix := pattern == "*" || strings.has_suffix(pattern, "/*")

	curr := t
	segments: for {
		segment, ok := _next_pattern_segment(&pattern)
		if !ok {
			if is_prefix {
				if len(curr.segments) > 0 {
					// "*" is always maintained as the last child segment.
					last := curr.segments[len(curr.segments)-1]
					if last.segment == "*" {
						return last.route
					}
				}
			} else {
				if len(curr.route.handlers) > 0 && pattern_param_count(curr.route.pattern) == param_count {
					return curr.route
				}
			}
			return nil
		}

		is_param := _is_param(segment)
		if is_param {
			param_count += 1
		}

		for &st in curr.segments {
			if is_param || _is_param(st.segment) {
				if conflict := _route_trie_check_conflicts(st, pattern, param_count, is_root = false); conflict != nil { return conflict }
			}
		}

		for &st in curr.segments {
			if st.segment == segment {
				if conflict := _route_trie_check_conflicts(st, pattern, param_count, is_root = false); conflict != nil { return conflict }
				curr = st
				continue segments
			}
		}

		return nil
	}

	pattern_param_count :: proc(pattern: string) -> (param_count: int) {
		pattern := pattern
		for segment in _next_pattern_segment(&pattern) {
			if _is_param(segment) {
				param_count += 1
			}
		}
		return
	}
}

@(private="file")
_router_add :: proc(r: ^Router, t: ^_Route_Trie, pattern: string, handlers: []Handler, loc := #caller_location) {
	_validate_handlers(handlers, "route requires at least one handler", loc)

	if r.allocator.procedure == nil {
		r.allocator = context.allocator
	}
	if t.segments.allocator.procedure == nil {
		t.segments.allocator = r.allocator
	}
	_route_trie_add(t, pattern, handlers, r.allocator, loc)
}

// Inserts `route` into the trie while maintaining per-level child ordering:
// static segments first, `:param` segments next, and `*` last.
// Patterns beginning with `'/'` produce a leading `""` segment node mirroring path splitting.
_route_trie_add :: proc(t: ^_Route_Trie, pattern: string, handlers: []Handler, allocator: runtime.Allocator, loc := #caller_location) {
	assert(pattern != "", loc=loc)
	assert(pattern == "*" || pattern[0] == '/', "route pattern must start with '/' or be \"*\"", loc=loc)

	orig_pattern := pattern
	pattern := "/*" if pattern == "*" else pattern

	{
		check := pattern
		first := true
		for segment in _next_pattern_segment(&check) {
			switch {
			case segment == "*":
				fmt.panicf("wildcard '*' is only allowed at the end of a pattern: %q", orig_pattern, loc=loc)
			case segment == "" && !first:
				fmt.panicf("empty path segment in route pattern: %q", orig_pattern, loc=loc)
			case segment == ":":
				fmt.panicf("empty parameter name in route pattern: %q", orig_pattern, loc=loc)
			case _is_param(segment):
				rest := check
				for other in _next_pattern_segment(&rest) {
					if other == segment {
						fmt.panicf("duplicate parameter name %q in route pattern: %q", segment[1:], orig_pattern, loc=loc)
					}
				}
			}
			first = false
		}
	}

	if conflict, has_conflict := _route_trie_check_conflicts(t^, pattern).?; has_conflict {
		fmt.panicf("route determinism conflict: %q and %q can both match the same path", orig_pattern, conflict.pattern, loc=loc)
	}

	is_prefix := strings.has_suffix(pattern, "/*")

	curr := t
	segments: for {
		segment, ok := _next_pattern_segment(&pattern)
		if !ok {
			cloned, alloc_err := slice.clone(handlers, allocator)
			assert(alloc_err == nil, "failed to allocate route handlers", loc)
			route := Route{
				handlers = cloned,
				pattern  = orig_pattern,
			}
			if is_prefix {
				prefix_segment := make_trie("*", allocator)
				prefix_segment.route = route
				append(&curr.segments, prefix_segment)
			} else {
				assert(len(curr.route.handlers) == 0, loc=loc)
				curr.route = route
			}
			return
		}

		is_param := _is_param(segment)
		insertion_point := -1
		for &st, i in curr.segments {
			if st.segment == segment {
				curr = &st
				continue segments
			}
			if insertion_point < 0 && (st.segment == "*" || (!is_param && _is_param(st.segment))) {
				insertion_point = i
			}
		}
		if insertion_point < 0 {
			insertion_point = len(curr.segments)
		}

		inject_at(&curr.segments, insertion_point, make_trie(segment, allocator))
		curr = &curr.segments[insertion_point]
	}

	make_trie :: proc(segment: string, allocator: runtime.Allocator) -> _Route_Trie {
		t: _Route_Trie
		t.segment = segment
		t.segments.allocator = allocator
		return t
	}
}

@(private="file")
_router_allow_header :: proc(r: ^Router, target: string, skip_method: Method, allocator: runtime.Allocator) -> (allow: string, has_allowed: bool, err: runtime.Allocator_Error) {
	allowed: bit_set[Method]
	for m in Method {
		if m == skip_method || len(r.routes[m].segments) == 0 {
			continue
		}
		if _route_trie_match(&r.routes[m], target, nil, nil, allocator) != nil {
			allowed += {m}
		}
	}
	if .Get in allowed {
		allowed += {.Head}
	}
	if allowed == {} {
		return "", false, nil
	}

	@(static, rodata)
	ALLOW_ORDER := [?]Method{.Get, .Head, .Post, .Put, .Patch, .Delete, .Options, .Connect, .Trace}
	if card(allowed) == 1 {
		for m in ALLOW_ORDER {
			if m in allowed {
				return method_string(m), true, nil
			}
		}
	}

	buf: [64]byte
	n := 0
	for m in ALLOW_ORDER {
		if m not_in allowed {
			continue
		}
		if n > 0 {
			n += copy(buf[n:], ", ")
		}
		n += copy(buf[n:], method_string(m))
	}
	allow, err = strings.clone(string(buf[:n]), allocator)
	return allow, err == nil, err
}

@(private="file")
_route_trie_match :: proc(t: ^_Route_Trie, path: string, vars: ^[dynamic]Route_Param, suffix: ^string, allocator: runtime.Allocator) -> ^Route {
	if len(path) == 0 || path[0] != '/' {
		return nil
	}
	vars_start := len(vars) if vars != nil else 0
	return _trie_match(t, path, vars, vars_start, suffix, allocator)

	_trie_match :: proc(t: ^_Route_Trie, path: string, vars: ^[dynamic]Route_Param, vars_start: int, suffix: ^string, allocator: runtime.Allocator) -> ^Route {
		orig_path := path
		path := path
		raw_segment, ok := _next_path_segment(&path)
		if !ok {
			// On "/", an explicit "/" route (registered on the leading `""` node) takes priority over "/*".
			if t.segment == "" && len(t.route.handlers) > 0 {
				return &t.route
			}
			// `orig_path` is always a subslice immediately following the `'/'` consumed into this node
			// (the root call always consumes the leading `'/'` first), so indexing `[-1]` inspects that
			// preceding slash safely. Route trailing-slash prefix roots (e.g. "/static/" on "/static/*",
			// or "/" on "/*") to `*`.
			if raw_data(orig_path)[-1] == '/' {
				for &ts in t.segments {
					if ts.segment == "*" {
						assert(len(ts.route.handlers) > 0)
						if suffix != nil {
							suffix^ = "/"
						}
						return &ts.route
					}
				}
			}
			return len(t.route.handlers) > 0 ? &t.route : nil
		}

		if len(t.segments) == 0 {
			return nil
		}

		has_pct := strings.index_byte(raw_segment, '%') >= 0

		// NOTE: could binary search but I don't think it's worth it for the amount of paths you usually have.

		for &ts in t.segments {
			switch {
			case ts.segment == "*":
				assert(len(ts.route.handlers) > 0)
				if suffix != nil {
					// Step back 1 byte to include the `'/'` consumed entering this parent node.
					suffix^ = string(raw_data(orig_path)[-1:][:len(orig_path)+1])
				}
				return &ts.route

			case _is_param(ts.segment):
				if match := _trie_match(&ts, path, vars, vars_start, suffix, allocator); match != nil {
					// Inject at `vars_start` as recursion unwinds so params stay in outer-to-inner
					// path order without mutating `vars` on failed branches or shifting parent sub-router params.
					if vars != nil {
						val, dec_ok := _percent_decode(raw_segment, plus_as_space = false, allocator = allocator)
						if !dec_ok {
							resize(vars, vars_start)
							return nil
						}
						inject_at(vars, vars_start, Route_Param{
							name  = ts.segment[1:],
							value = val,
						})
					}
					return match
				}

			case has_pct ? _percent_equal(raw_segment, ts.segment, plus_as_space = false) : ts.segment == raw_segment:
				if match := _trie_match(&ts, path, vars, vars_start, suffix, allocator); match != nil {
					return match
				}
			}
		}

		return nil
	}
}

@(private="file")
_route_trie_write :: proc(w: io.Writer, t: _Route_Trie, indent := 0) {
	for _ in 0..<indent { fmt.wprint(w, "\t") }
	pre := "/" if t.segment == "" else ""
	if len(t.route.handlers) > 0 {
		fmt.wprintfln(w, "%s%s -> %d handler(s)", pre, t.segment, len(t.route.handlers))
	} else {
		fmt.wprintfln(w, "%s%s", pre, t.segment)
	}
	for ts in t.segments {
		_route_trie_write(w, ts, indent+1)
	}
}

@(private="file")
_decode_request_target :: proc(ctx: ^Ctx) -> (target: string, ok: bool) {
	without_query, _, _ := strings.partition(ctx.req.line.target, "?")
	return _percent_decode(without_query, plus_as_space = false, allocator = transaction_allocator(ctx))
}

@(private="file")
_validate_and_decode_path :: proc(raw_path: string, allocator: runtime.Allocator) -> (decoded: string, ok: bool) {
	if len(raw_path) == 0 || raw_path[0] != '/' {
		return "", false
	}
	decoded, ok = _percent_decode(raw_path, plus_as_space = false, allocator = allocator)
	if !ok {
		return "", false
	}
	start := 0
	for i := 0; i <= len(decoded); i += 1 {
		if i == len(decoded) || decoded[i] == '/' {
			if seg := decoded[start:i]; seg == "." || seg == ".." {
				return "", false
			}
			start = i + 1
		} else if b := decoded[i]; b < 0x20 || b == 0x7f || b == '\\' {
			return "", false
		}
	}
	return decoded, true
}

@(private="file")
_next_pattern_segment :: proc(s: ^string) -> (res: string, ok: bool) {
	if s^ == "*" {
		return "*", false
	}
	return _next_path_segment(s)
}

@(private="file")
_next_path_segment :: proc(s: ^string) -> (res: string, ok: bool) {
	m := strings.index_byte(s^, '/')
	if m < 0 {
		res = s[:]
		ok  = len(res) > 0
		s^  = s[len(s):]
	} else {
		ok  = true
		res = s[:m]
		s^  = s[m+1:]
	}
	return
}

@(private="file")
_is_param :: proc(segment: string) -> bool {
	return len(segment) > 0 && segment[0] == ':'
}
