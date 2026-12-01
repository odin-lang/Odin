#+vet explicit-allocators
package http_server

import "base:intrinsics"
import "base:runtime"

import "core:encoding/endian"
import "core:mem"
import "core:strings"

_INITIAL_CAP :: 16
@(private="file")
LOAD_FACTOR :: .7

_Header_Spot :: struct {
	key:   string,
	value: string,
	hash:  u64,
}

/*
Case-insensitive HTTP header table keyed by SipHash-2-4.

Supports duplicate entries for the same key via `headers_add` (for headers like `Set-Cookie`).
Request headers and response headers after sending has started are marked read-only and assert
if mutated.
*/
Headers :: struct {
	allocator: runtime.Allocator,
	spots:     []_Header_Spot,
	len:       int,
	threshold: int,
}

_headers_make :: proc(allocator := context.allocator) -> Headers {
	return {
		allocator = allocator,
	}
}

@(require_results)
headers_len :: proc(m: Headers) -> int {
	return m.len
}

headers_destroy :: proc(m: Headers) {
	delete(m.spots, m.allocator)
}

/*
Iterates all `(key, value)` entries in `m` in unspecified order, including duplicate keys.

Initialize `state` to `0`: `for i := 0; k, v in headers_iter(&h, &i) { ... }`.
*/
@(require_results)
headers_iter :: proc(m: ^Headers, state: ^int) -> (string, string, bool) {
	if state^ >= len(m.spots) {
		return {}, {}, false
	}

	for spot, i in m.spots[state^:] {
		if spot.hash != 0 {
			state^ += i + 1
			return spot.key, spot.value, true
		}
	}

	return {}, {}, false
}

/*
Sets `key` to `value` (overwriting any existing entry for `key`, case-insensitively).
The `Common_Header` overload uses precomputed hashes and canonical wire names.
*/
headers_set :: proc {
	headers_set_string,
	headers_set_common,
}

headers_set_string :: proc(m: ^Headers, key, value: string, loc := #caller_location) -> mem.Allocator_Error {
	return _headers_set_with_hash(m, key, value, _headers_hash_key(key), loc)
}

headers_set_common :: proc(m: ^Headers, key: Common_Header, value: string, loc := #caller_location) -> mem.Allocator_Error {
	return _headers_set_with_hash(m, common_header_string(key), value, _common_header_hash(key), loc)
}

@(private="file")
_headers_set_with_hash :: proc(m: ^Headers, key, value: string, hashed: u64, loc := #caller_location) -> mem.Allocator_Error #no_bounds_check {
	key_ptr, val_ptr, just_inserted := _headers_entry_with_hash(m, key, hashed, loc) or_return
	key_ptr^ = key
	val_ptr^ = value
	if !just_inserted {
		mask := u64(len(m.spots) - 1)
		spot := container_of(key_ptr, _Header_Spot, "key")
		idx  := u64((uintptr(spot) - uintptr(raw_data(m.spots))) / size_of(_Header_Spot))
		_headers_delete_from(m, (idx + 1) & mask, key, hashed)
	}
	return nil
}

/*
Appends a new `(key, value)` entry without overwriting existing entries for `key`
(use for multi-value headers such as `Set-Cookie`).
*/
headers_add :: proc {
	headers_add_string,
	headers_add_common,
}

headers_add_string :: proc(m: ^Headers, key, value: string, loc := #caller_location) -> mem.Allocator_Error {
	_headers_assert_writable(m^, loc)

	return _headers_add_with_hash(m, _Header_Spot{
		key   = key,
		value = value,
		hash  = _headers_hash_key(key),
	})
}

headers_add_common :: proc(m: ^Headers, key: Common_Header, value: string, loc := #caller_location) -> mem.Allocator_Error {
	_headers_assert_writable(m^, loc)

	return _headers_add_with_hash(m, _Header_Spot{
		key   = common_header_string(key),
		value = value,
		hash  = _common_header_hash(key),
	})
}

/*
Returns the first instance of this header key.

If you expect multiple of the same headers, use the `headers_get_all_iterator` procedures.
*/
headers_get :: proc {
	headers_get_string,
	headers_get_common,
}

@(require_results)
headers_get_string :: proc(m: Headers, key: string) -> (value: string, ok: bool) #optional_ok {
	spot := #force_inline _headers_spot(m, key)
	if spot == nil { return }
	return spot.value, true
}

@(require_results)
headers_get_common :: proc(m: Headers, key: Common_Header) -> (value: string, ok: bool) #optional_ok {
	if m.len == 0 { return }
	return #force_inline _headers_get_with_hash(m, common_header_string(key), _common_header_hash(key))
}

Headers_Get_All_Iterator :: struct {
	h:    ^Headers,
	key:  string,
	hash: u64,
	mask: u64,
	idx:  u64,
}

/*
Creates an iterator yielding every value stored under `key` (case-insensitively), in insertion
order within the probe chain, for multi-value headers such as `Set-Cookie`.
*/
headers_get_all_iterator :: proc {
	headers_get_all_iterator_string,
	headers_get_all_iterator_common,
}

@(require_results)
headers_get_all_iterator_string :: proc(h: ^Headers, key: string) -> Headers_Get_All_Iterator {
	if h.len == 0 {
		return {h = h, key = key}
	}
	return _headers_get_all_iterator_with_hash(h, key, _headers_hash_key(key))
}

@(require_results)
headers_get_all_iterator_common :: proc(h: ^Headers, key: Common_Header) -> Headers_Get_All_Iterator {
	name := common_header_string(key)
	if h.len == 0 {
		return {h = h, key = name}
	}
	return _headers_get_all_iterator_with_hash(h, name, _common_header_hash(key))
}

@(private="file")
_headers_get_all_iterator_with_hash :: proc(h: ^Headers, key: string, hash: u64) -> Headers_Get_All_Iterator {
	if h.len == 0 {
		return {h = h, key = key}
	}
	mask := u64(len(h.spots) - 1)
	return {
		h    = h,
		key  = key,
		hash = hash,
		mask = mask,
		idx  = hash & mask,
	}
}

/* Advances `iter`, returning the next `(value, ok)` entry matching the iterator's key. */
@(require_results)
headers_get_all_iter :: proc(iter: ^Headers_Get_All_Iterator) -> (value: string, ok: bool) #no_bounds_check {
	if iter.h.len == 0 { return }

	for {
		entry := &iter.h.spots[iter.idx]
		if entry.hash == 0 { return }

		iter.idx = (iter.idx + 1) & iter.mask

		if iter.hash == entry.hash && _headers_eq(iter.key, entry.key) {
			return entry.value, true
		}
	}
}

headers_has :: proc {
	headers_has_string,
	headers_has_common,
}

@(require_results)
headers_has_string :: proc(m: Headers, key: string) -> bool {
	_, has := #force_inline headers_get_string(m, key)
	return has
}

@(require_results)
headers_has_common :: proc(m: Headers, key: Common_Header) -> bool {
	_, has := #force_inline headers_get_common(m, key)
	return has
}

/*
Returns true if any header entry for `key` contains `token` as a comma-separated
HTTP list element (ASCII case-insensitive, ignoring optional surrounding whitespace).
*/
headers_has_token :: proc {
	headers_has_token_string,
	headers_has_token_common,
}

@(require_results)
headers_has_token_string :: proc(h: ^Headers, key, token: string) -> bool {
	if len(token) == 0 || h.len == 0 {
		return false
	}
	return _headers_has_token_with_hash(h, key, _headers_hash_key(key), token)
}

@(require_results)
headers_has_token_common :: proc(h: ^Headers, key: Common_Header, token: string) -> bool {
	if len(token) == 0 || h.len == 0 {
		return false
	}
	return _headers_has_token_with_hash(h, common_header_string(key), _common_header_hash(key), token)
}

@(private="file")
_headers_has_token_with_hash :: proc(h: ^Headers, key: string, hash: u64, token: string) -> bool {
	if len(token) == 0 || h.len == 0 {
		return false
	}
	iter := _headers_get_all_iterator_with_hash(h, key, hash)
	for value in headers_get_all_iter(&iter) {
		v := value
		for part in strings.split_iterator(&v, ",") {
			p := part
			for len(p) > 0 && (p[0] == ' ' || p[0] == '\t') {
				p = p[1:]
			}
			for len(p) > 0 && (p[len(p)-1] == ' ' || p[len(p)-1] == '\t') {
				p = p[:len(p)-1]
			}
			if _headers_eq(p, token) {
				return true
			}
		}
	}
	return false
}

/*
Looks up or inserts `key` in `m`, returning pointers to the slot's `key` and `value` fields
along with `just_inserted`.

The returned pointers remain valid until a subsequent insertion grows `m`.
*/
headers_entry :: proc {
	headers_entry_string,
	headers_entry_common,
}

@(require_results)
headers_entry_string :: proc(m: ^Headers, key: string, loc := #caller_location) -> (key_ptr, val_ptr: ^string, just_inserted: bool, err: mem.Allocator_Error) #no_bounds_check {
	return _headers_entry_with_hash(m, key, _headers_hash_key(key), loc)
}

@(require_results)
headers_entry_common :: proc(m: ^Headers, key: Common_Header, loc := #caller_location) -> (key_ptr, val_ptr: ^string, just_inserted: bool, err: mem.Allocator_Error) #no_bounds_check {
	return _headers_entry_with_hash(m, common_header_string(key), _common_header_hash(key), loc)
}

@(private="file")
_headers_entry_with_hash :: proc(m: ^Headers, key: string, hashed: u64, loc := #caller_location) -> (key_ptr, val_ptr: ^string, just_inserted: bool, err: mem.Allocator_Error) #no_bounds_check {
	_headers_assert_writable(m^, loc)
	if m.len >= m.threshold {
		_headers_grow(m) or_return
	}

	mask := u64(len(m.spots) - 1)
	idx  := hashed & mask
	for {
		candidate := &m.spots[idx]

		if candidate.hash == 0 || (candidate.hash == hashed && _headers_eq(candidate.key, key)) {
			if candidate.hash == 0 {
				m.len += 1
				just_inserted  = true
				candidate.key  = key
				candidate.hash = hashed
			}

			key_ptr = &candidate.key
			val_ptr = &candidate.value
			return
		}

		idx = (idx + 1) & mask
	}
}

/*
Removes all entries matching `key` (case-insensitively) from `m` and returns the first deleted
`(key, value)` pair, or `"", ""` if no matching entry was present.
*/
headers_delete :: proc {
	headers_delete_string,
	headers_delete_common,
}

headers_delete_string :: proc(m: ^Headers, key: string, loc := #caller_location) -> (deleted_key, deleted_value: string) {
	_headers_assert_writable(m^, loc)
	if m.len == 0 { return }
	return #force_inline _headers_delete_with_hash(m, key, _headers_hash_key(key))
}

headers_delete_common :: proc(m: ^Headers, key: Common_Header, loc := #caller_location) -> (deleted_key, deleted_value: string) {
	_headers_assert_writable(m^, loc)
	if m.len == 0 { return }
	return #force_inline _headers_delete_with_hash(m, common_header_string(key), _common_header_hash(key))
}

/* Returns `true` if `key` is non-empty and consists solely of RFC 9110 `tchar` token characters. */
@(require_results)
headers_valid_key :: proc(key: string) -> bool {
	for b in transmute([]byte)key {
		(#force_inline strings.ascii_set_contains(TOKEN_SET, b)) or_return
	}
	return len(key) > 0
}

/*
Iterates the header value, replacing ASCII control characters (`< 0x20` except `'\t'`, and `0x7f`)
with spaces.

For example: `"hell\rope\r\n!"` -> `"hell", " ", "ope", " ", "!"`
*/
@(require_results)
header_value_iterator :: proc(value: ^string) -> (part: string, ok: bool) {
	if len(value) == 0 {
		return
	}

	for i in 0 ..< len(value) {
		b := value[i]
		if (b < 0x20 && b != '\t') || b == 0x7f {
			if i == 0 {
				part   = " "
				value^ = value[1:]
			} else {
				part   = value[:i]
				value^ = value[i:]
			}
			return part, true
		}
	}

	part   = value^
	value^ = ""
	return part, true
}

@(private)
_headers_assert_writable :: #force_inline proc(h: Headers, loc := #caller_location) {
	assert(!_HEADERS_ARE_READONLY(h), "these headers are readonly, did you try to modify a header on the request or on a response after sending started?", loc)
}

_HEADERS_ARE_READONLY :: proc(h: Headers) -> bool {
	return h.threshold < 0
}

_headers_set_readonly :: proc(h: ^Headers) {
	if h.threshold > 0 {
		h.threshold = -h.threshold
	} else if h.threshold == 0 {
		h.threshold = -1
	}
}

_headers_set_writable :: proc(h: ^Headers) {
	if h.threshold == -1 && len(h.spots) == 0 {
		h.threshold = 0
	} else if h.threshold < 0 {
		h.threshold = -h.threshold
	}
}

@(private="file")
_headers_add_with_hash :: proc(m: ^Headers, entry: _Header_Spot) -> mem.Allocator_Error #no_bounds_check {
	if m.len >= m.threshold {
		_headers_grow(m) or_return
	}

	mask := u64(len(m.spots) - 1)
	idx  := entry.hash & mask
	for {
		candidate := &m.spots[idx]

		if candidate.hash == 0 {
			m.len += 1
			candidate^ = entry 
			return nil
		}

		idx = (idx + 1) & mask
	}
}

@(private="file")
_headers_get_with_hash :: proc(m: Headers, key: string, hashed: u64) -> (value: string, ok: bool) #optional_ok {
	spot := _headers_spot_with_hash(m, key, hashed)
	if spot == nil { return }
	return spot.value, true
}

@(private="file")
_headers_delete_with_hash :: proc(m: ^Headers, key: string, hashed: u64) -> (deleted_key, deleted_value: string) #no_bounds_check {
	if m.len == 0 { return }
	mask := u64(len(m.spots) - 1)
	return _headers_delete_from(m, hashed & mask, key, hashed)
}

@(private="file")
_headers_delete_from :: proc(m: ^Headers, start_idx: u64, key: string, hashed: u64) -> (deleted_key, deleted_value: string) #no_bounds_check {
	mask  := u64(len(m.spots) - 1)
	idx   := start_idx
	found := false

	for {
		entry := &m.spots[idx]
		if entry.hash == 0 { return }

		if entry.hash == hashed && _headers_eq(key, entry.key) {
			if !found {
				deleted_key   = entry.key
				deleted_value = entry.value
				found         = true
			}

			m.len -= 1

			// Backward-shift subsequent entries in the probe cluster.
			i := idx
			j := i
			for {
				j = (j + 1) & mask
				next := m.spots[j]
				if next.hash == 0 {
					m.spots[i] = {}
					break
				}

				k := next.hash & mask
				if ((j - k) & mask) >= ((j - i) & mask) {
					m.spots[i] = next
					i = j
				}
			}

			// Re-check `idx` since backward-shift may have moved another matching entry into `idx`.
			continue
		}

		idx = (idx + 1) & mask
	}
}

@(private="file")
_headers_spot :: proc(m: Headers, key: string) -> ^_Header_Spot {
	if m.len == 0 { return nil }
	hashed := _headers_hash_key(key)
	return #force_inline _headers_spot_with_hash(m, key, hashed)
}

@(private="file")
_headers_spot_with_hash :: proc(m: Headers, key: string, hashed: u64) -> ^_Header_Spot #no_bounds_check {
	if m.len == 0 { return nil }

	mask := u64(len(m.spots) - 1)
	idx  := hashed & mask

	for {
		entry := &m.spots[idx]
		if entry.hash == 0 { return nil }

		if entry.hash == hashed && _headers_eq(key, entry.key) {
			return entry
		}

		idx = (idx + 1) & mask
	}
}

@(private="file")
_headers_grow :: proc(m: ^Headers) -> mem.Allocator_Error {
	nm: Headers
	nm.allocator = m.allocator.procedure == nil ? context.allocator : m.allocator

	nm.spots = make([]_Header_Spot, max(len(m.spots)*2, _INITIAL_CAP), nm.allocator) or_return
	nm.threshold = int(f32(len(nm.spots)) * f32(LOAD_FACTOR))

	for spot in m.spots {
		if spot.hash != 0 {
			_headers_add_with_hash(&nm, spot)
		}
	}

	delete(m.spots, m.allocator)

	m^ = nm
	return nil
}

_headers_hash_key :: proc(header: string) -> (res: u64) #no_bounds_check {
	k0 := endian.unchecked_get_u64le(HEADERS_HASH_SECRET[:])
	k1 := endian.unchecked_get_u64le(HEADERS_HASH_SECRET[8:])
	return _headers_hash_key_raw(header, k0, k1)
}

@(private="file")
_headers_hash_key_raw :: proc "contextless" (header: string, k0, k1: u64) -> (res: u64) #no_bounds_check {
	// siphash modified to ascii lowercase and never return 0.

	CROUNDS :: 2
	DROUNDS :: 4

	ROTL :: #force_inline proc "contextless" (x, b: u64) -> u64 {
		return (x << b) | (x >> (64 - b))
	}

	U8TO64_LE :: endian.unchecked_get_u64le

	v0 := u64(0x736f6d6570736575)
	v1 := u64(0x646f72616e646f6d)
	v2 := u64(0x6c7967656e657261)
	v3 := u64(0x7465646279746573)

	v3 ~= k1
	v2 ~= k0
	v1 ~= k1
	v0 ~= k0

	ni   := transmute([]byte)header
	left := len(ni) & 7
	b    := u64(len(ni)) << 56
	for ; len(ni) >= size_of(u64); ni = ni[size_of(u64):] {
		m := ASCII_LOWER_U64(U8TO64_LE(ni))
		v3 ~= m

		for _ in 0..<CROUNDS {
			v0 += v1
			v1 = ROTL(v1, 13)
			v1 ~= v0
			v0 = ROTL(v0, 32)
			v2 += v3
			v3 = ROTL(v3, 16)
			v3 ~= v2
			v0 += v3
			v3 = ROTL(v3, 21)
			v3 ~= v0
			v2 += v1
			v1 = ROTL(v1, 17)
			v1 ~= v2
			v2 = ROTL(v2, 32)
		}

		v0 ~= m
	}

	switch left {
	case 7:
		b |= u64(ASCII_LOWER_U8(ni[6])) << 48
		fallthrough
	case 6:
		b |= u64(ASCII_LOWER_U8(ni[5])) << 40
		fallthrough
	case 5:
		b |= u64(ASCII_LOWER_U8(ni[4])) << 32
		fallthrough
	case 4:
		b |= u64(ASCII_LOWER_U8(ni[3])) << 24
		fallthrough
	case 3:
		b |= u64(ASCII_LOWER_U8(ni[2])) << 16
		fallthrough
	case 2:
		b |= u64(ASCII_LOWER_U8(ni[1])) << 8
		fallthrough
	case 1:
		b |= u64(ASCII_LOWER_U8(ni[0]))
	}

	v3 ~= b

	for _ in 0..<CROUNDS {
		v0 += v1
		v1 = ROTL(v1, 13)
		v1 ~= v0
		v0 = ROTL(v0, 32)
		v2 += v3
		v3 = ROTL(v3, 16)
		v3 ~= v2
		v0 += v3
		v3 = ROTL(v3, 21)
		v3 ~= v0
		v2 += v1
		v1 = ROTL(v1, 17)
		v1 ~= v2
		v2 = ROTL(v2, 32)
	}

	v0 ~= b
	v2 ~= 0xff

	for _ in 0..<DROUNDS {
		v0 += v1
		v1 = ROTL(v1, 13)
		v1 ~= v0
		v0 = ROTL(v0, 32)
		v2 += v3
		v3 = ROTL(v3, 16)
		v3 ~= v2
		v0 += v3
		v3 = ROTL(v3, 21)
		v3 ~= v0
		v2 += v1
		v1 = ROTL(v1, 17)
		v1 ~= v2
		v2 = ROTL(v2, 32)
	}

	b = v0 ~ v1 ~ v2 ~ v3
	return max(1, b)
}

@(private)
_headers_eq :: proc(a, b: string) -> bool #no_bounds_check {
	(len(a) == len(b)) or_return

	i: int
	for ; i + size_of(u64) <= len(a); i += size_of(u64) {
		ac := ASCII_LOWER_U64(intrinsics.unaligned_load((^u64)(raw_data(a[i:]))))
		bc := ASCII_LOWER_U64(intrinsics.unaligned_load((^u64)(raw_data(b[i:]))))
		(ac == bc) or_return
	}

	for j in i ..< len(a) {
		ac := ASCII_LOWER_U8(a[j])
		bc := ASCII_LOWER_U8(b[j])
		(ac == bc) or_return
	}

	return true
}

/*
Well-known HTTP header names with precomputed hash keys.
Passing a `Common_Header` to `get_header`, `set_header`, `headers_get`, `headers_set`, `headers_add`,
`headers_has`, `headers_has_token`, `headers_entry`, `headers_delete`, or `headers_get_all_iterator`
avoids runtime key hashing.
*/
Common_Header :: enum u8 {
	// Core / internal:
	Host,
	Content_Length,
	Transfer_Encoding,
	Connection,
	Date,
	Content_Type,
	Cookie,
	Set_Cookie,
	Expect,
	Trailer,
	Range,
	Content_Range,
	Accept_Ranges,
	If_Range,
	ETag,
	Last_Modified,
	Location,
	Upgrade,

	// Content negotiation & representation:
	Accept,
	Accept_Encoding,
	Accept_Language,
	Content_Encoding,
	Content_Disposition,
	Content_Language,

	// Caching & conditionals:
	Cache_Control,
	Age,
	Expires,
	Vary,
	If_Match,
	If_None_Match,
	If_Modified_Since,
	If_Unmodified_Since,

	// Auth, metadata, CORS & security:
	Authorization,
	WWW_Authenticate,
	Origin,
	Referer,
	User_Agent,
	Server,
	Allow,
	Retry_After,
	Access_Control_Allow_Origin,
	Access_Control_Allow_Methods,
	Access_Control_Allow_Headers,
	Access_Control_Allow_Credentials,
	Access_Control_Expose_Headers,
	Access_Control_Max_Age,
	Access_Control_Request_Method,
	Access_Control_Request_Headers,
	Content_Security_Policy,
	Strict_Transport_Security,
	X_Content_Type_Options,
	X_Frame_Options,
	Referrer_Policy,
	Proxy_Authenticate,
	Proxy_Authorization,
	Warning,

	// Proxying & WebSockets:
	Forwarded,
	X_Forwarded_For,
	X_Forwarded_Proto,
	X_Forwarded_Host,
	Sec_WebSocket_Key,
	Sec_WebSocket_Accept,
	Sec_WebSocket_Version,
	Sec_WebSocket_Protocol,
}

@(private="file", rodata)
_common_header_names := [Common_Header]string{
	.Host                             = "Host",
	.Content_Length                   = "Content-Length",
	.Transfer_Encoding                = "Transfer-Encoding",
	.Connection                       = "Connection",
	.Date                             = "Date",
	.Content_Type                     = "Content-Type",
	.Cookie                           = "Cookie",
	.Set_Cookie                       = "Set-Cookie",
	.Expect                           = "Expect",
	.Trailer                          = "Trailer",
	.Range                            = "Range",
	.Content_Range                    = "Content-Range",
	.Accept_Ranges                    = "Accept-Ranges",
	.If_Range                         = "If-Range",
	.ETag                             = "ETag",
	.Last_Modified                    = "Last-Modified",
	.Location                         = "Location",
	.Upgrade                          = "Upgrade",

	.Accept                           = "Accept",
	.Accept_Encoding                  = "Accept-Encoding",
	.Accept_Language                  = "Accept-Language",
	.Content_Encoding                 = "Content-Encoding",
	.Content_Disposition              = "Content-Disposition",
	.Content_Language                 = "Content-Language",

	.Cache_Control                    = "Cache-Control",
	.Age                              = "Age",
	.Expires                          = "Expires",
	.Vary                             = "Vary",
	.If_Match                         = "If-Match",
	.If_None_Match                    = "If-None-Match",
	.If_Modified_Since                = "If-Modified-Since",
	.If_Unmodified_Since              = "If-Unmodified-Since",

	.Authorization                    = "Authorization",
	.WWW_Authenticate                 = "WWW-Authenticate",
	.Origin                           = "Origin",
	.Referer                          = "Referer",
	.User_Agent                       = "User-Agent",
	.Server                           = "Server",
	.Allow                            = "Allow",
	.Retry_After                      = "Retry-After",
	.Access_Control_Allow_Origin      = "Access-Control-Allow-Origin",
	.Access_Control_Allow_Methods     = "Access-Control-Allow-Methods",
	.Access_Control_Allow_Headers     = "Access-Control-Allow-Headers",
	.Access_Control_Allow_Credentials = "Access-Control-Allow-Credentials",
	.Access_Control_Expose_Headers    = "Access-Control-Expose-Headers",
	.Access_Control_Max_Age           = "Access-Control-Max-Age",
	.Access_Control_Request_Method    = "Access-Control-Request-Method",
	.Access_Control_Request_Headers   = "Access-Control-Request-Headers",
	.Content_Security_Policy          = "Content-Security-Policy",
	.Strict_Transport_Security        = "Strict-Transport-Security",
	.X_Content_Type_Options           = "X-Content-Type-Options",
	.X_Frame_Options                  = "X-Frame-Options",
	.Referrer_Policy                  = "Referrer-Policy",
	.Proxy_Authenticate               = "Proxy-Authenticate",
	.Proxy_Authorization              = "Proxy-Authorization",
	.Warning                          = "Warning",

	.Forwarded                        = "Forwarded",
	.X_Forwarded_For                  = "X-Forwarded-For",
	.X_Forwarded_Proto                = "X-Forwarded-Proto",
	.X_Forwarded_Host                 = "X-Forwarded-Host",
	.Sec_WebSocket_Key                = "Sec-WebSocket-Key",
	.Sec_WebSocket_Accept             = "Sec-WebSocket-Accept",
	.Sec_WebSocket_Version            = "Sec-WebSocket-Version",
	.Sec_WebSocket_Protocol           = "Sec-WebSocket-Protocol",
}

/* Returns the canonical wire header name for `h` (e.g. `.Content_Type` -> `"Content-Type"`). */
@(require_results)
common_header_string :: proc(h: Common_Header) -> string #no_bounds_check {
	assert(h >= min(Common_Header) && h <= max(Common_Header))
	return _common_header_names[h]
}

@(private="file")
_common_header_hashes: [Common_Header]u64

@(private="file")
_common_header_hash :: #force_inline proc(h: Common_Header) -> u64 #no_bounds_check {
	assert(h >= min(Common_Header) && h <= max(Common_Header))
	return _common_header_hashes[h]
}

@(private="file")
HEADERS_HASH_SECRET: [16]byte

@(init, private="file")
_headers_init_hash_secret :: proc "contextless" () {
	runtime.rand_bytes(HEADERS_HASH_SECRET[:])
	k0 := endian.unchecked_get_u64le(HEADERS_HASH_SECRET[:])
	k1 := endian.unchecked_get_u64le(HEADERS_HASH_SECRET[8:])
	for name, h in _common_header_names {
		_common_header_hashes[h] = _headers_hash_key_raw(name, k0, k1)
	}
}

@(private="file")
ASCII_LOWER_U64 :: #force_inline proc "contextless" (x: u64) -> u64 {
	high := x & 0x8080808080808080
	low  := x & ~high
	mask := ((low + 0x3f3f3f3f3f3f3f3f) ~ (low + 0x2525252525252525)) & ~high & 0x8080808080808080
	return x | (mask >> 2)
}

@(private="file")
ASCII_LOWER_U8 :: #force_inline proc "contextless" (x: u8) -> u8 {
	return x | (u8(x >= 'A' && x <= 'Z') << 5)
}

@(private="file")
TOKEN_SET :: strings.Ascii_Set{
	0,
	(1 << ('!' - 32)) |
	(1 << ('#' - 32)) |
	(1 << ('$' - 32)) |
	(1 << ('%' - 32)) |
	(1 << ('&' - 32)) |
	(1 << ('\'' - 32)) |
	(1 << ('*' - 32)) |
	(1 << ('+' - 32)) |
	(1 << ('-' - 32)) |
	(1 << ('.' - 32)) |
	(0x3ff << ('0' - 32)), // '0'..'9'
	(0x3ff_ffff << ('A' - 64)) | // 'A'..'Z'
	(1 << ('^' - 64)) |
	(1 << ('_' - 64)),
	(1 << ('`' - 96)) |
	(0x3ff_ffff << ('a' - 96)) | // 'a'..'z'
	(1 << ('|' - 96)) |
	(1 << ('~' - 96)),
	0, 0, 0, 0,
}
