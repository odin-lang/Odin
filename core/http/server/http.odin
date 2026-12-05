#+vet explicit-allocators
package http_server

import "base:intrinsics"
import "base:runtime"

import "core:encoding/hex"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

Version :: struct {
	major: u8,
	minor: u8,
}

// Parses an HTTP version string according to RFC 9112, section 2.3 ("HTTP/" DIGIT "." DIGIT).
@(require_results)
version_parse :: proc(s: string) -> (version: Version, ok: bool) {
	(len(s) == 8) or_return
	(s[:5] == "HTTP/") or_return
	(s[5] >= '0' && s[5] <= '9') or_return
	(s[6] == '.') or_return
	(s[7] >= '0' && s[7] <= '9') or_return
	return Version{major = s[5] - '0', minor = s[7] - '0'}, true
}

Method :: enum u8 {
	Get,
	Post,
	Delete,
	Patch,
	Put,
	Head,
	Connect,
	Options,
	Trace,
}

@(private="file")
_method_strings := [?]string{"GET", "POST", "DELETE", "PATCH", "PUT", "HEAD", "CONNECT", "OPTIONS", "TRACE"}

@(require_results)
method_string :: proc(m: Method) -> string #no_bounds_check {
	if m < .Get || m > .Trace { return "" }
	return _method_strings[m]
}

@(require_results)
method_parse :: proc(m: string) -> (method: Method, ok: bool) #no_bounds_check {
	for r in Method {
		if _method_strings[r] == m {
			return r, true
		}
	}

	return nil, false
}

Request_Line_Error :: enum {
	None,
	Invalid_Method,
	Method_Not_Implemented,
	Not_Enough_Fields,
	Invalid_Target,
	Invalid_Version_Format,
}

Request_Line :: struct {
	method:  Method,
	target:  string,
	version: Version,
}

// A request-line begins with a method token, followed by a single space
// (SP), the request-target, another single space (SP), the protocol
// version, and ends with CRLF.
@(require_results)
request_line_parse :: proc(s: string) -> (line: Request_Line, err: Request_Line_Error) {
	s := s

	next_space := strings.index_byte(s, ' ')
	if next_space == -1 { return line, .Not_Enough_Fields }

	method_str := s[:next_space]
	if !headers_valid_key(method_str) { return line, .Invalid_Method }
	ok: bool
	line.method, ok = method_parse(method_str)
	if !ok { return line, .Method_Not_Implemented }
	s = s[next_space+1:]

	next_space = strings.index_byte(s, ' ')
	if next_space == -1 { return line, .Not_Enough_Fields }

	line.target = s[:next_space]
	if len(line.target) == 0 { return line, .Invalid_Target }
	for b in transmute([]byte)line.target {
		if b <= 0x20 || b >= 0x7f || b == '#' { return line, .Invalid_Target }
	}
	s = s[len(line.target)+1:]

	line.version, ok = version_parse(s)
	if !ok { return line, .Invalid_Version_Format }

	return
}

Status :: enum {
	Continue                        = 100,
	Switching_Protocols             = 101,
	Processing                      = 102,
	Early_Hints                     = 103,

	OK                              = 200,
	Created                         = 201,
	Accepted                        = 202,
	Non_Authoritative_Information   = 203,
	No_Content                      = 204,
	Reset_Content                   = 205,
	Partial_Content                 = 206,
	Multi_Status                    = 207,
	Already_Reported                = 208,
	IM_Used                         = 226,

	Multiple_Choices                = 300,
	Moved_Permanently               = 301,
	Found                           = 302,
	See_Other                       = 303,
	Not_Modified                    = 304,
	Use_Proxy                       = 305, // Deprecated.
	Unused                          = 306, // Deprecated.
	Temporary_Redirect              = 307,
	Permanent_Redirect              = 308,

	Bad_Request                     = 400,
	Unauthorized                    = 401,
	Payment_Required                = 402,
	Forbidden                       = 403,
	Not_Found                       = 404,
	Method_Not_Allowed              = 405,
	Not_Acceptable                  = 406,
	Proxy_Authentication_Required   = 407,
	Request_Timeout                 = 408,
	Conflict                        = 409,
	Gone                            = 410,
	Length_Required                 = 411,
	Precondition_Failed             = 412,
	Payload_Too_Large               = 413,
	URI_Too_Long                    = 414,
	Unsupported_Media_Type          = 415,
	Range_Not_Satisfiable           = 416,
	Expectation_Failed              = 417,
	Im_A_Teapot                     = 418,
	Misdirected_Request             = 421,
	Unprocessable_Content           = 422,
	Locked                          = 423,
	Failed_Dependency               = 424,
	Too_Early                       = 425,
	Upgrade_Required                = 426,
	Precondition_Required           = 428,
	Too_Many_Requests               = 429,
	Request_Header_Fields_Too_Large = 431,
	Unavailable_For_Legal_Reasons   = 451,

	Internal_Server_Error           = 500,
	Not_Implemented                 = 501,
	Bad_Gateway                     = 502,
	Service_Unavailable             = 503,
	Gateway_Timeout                 = 504,
	HTTP_Version_Not_Supported      = 505,
	Variant_Also_Negotiates         = 506,
	Insufficient_Storage            = 507,
	Loop_Detected                   = 508,
	Not_Extended                    = 510,
	Network_Authentication_Required = 511,
}

@(private)
_status_strings: #sparse [Status]string = {
    .Continue                        = "100 Continue",
    .Switching_Protocols             = "101 Switching Protocols",
    .Processing                      = "102 Processing",
    .Early_Hints                     = "103 Early Hints",

    .OK                              = "200 OK",
    .Created                         = "201 Created",
    .Accepted                        = "202 Accepted",
    .Non_Authoritative_Information   = "203 Non-Authoritative Information",
    .No_Content                      = "204 No Content",
    .Reset_Content                   = "205 Reset Content",
    .Partial_Content                 = "206 Partial Content",
    .Multi_Status                    = "207 Multi-Status",
    .Already_Reported                = "208 Already Reported",
    .IM_Used                         = "226 IM Used",

    .Multiple_Choices                = "300 Multiple Choices",
    .Moved_Permanently               = "301 Moved Permanently",
    .Found                           = "302 Found",
    .See_Other                       = "303 See Other",
    .Not_Modified                    = "304 Not Modified",
    .Use_Proxy                       = "305 Use Proxy",
    .Unused                          = "306 (Unused)",
    .Temporary_Redirect              = "307 Temporary Redirect",
    .Permanent_Redirect              = "308 Permanent Redirect",

    .Bad_Request                     = "400 Bad Request",
    .Unauthorized                    = "401 Unauthorized",
    .Payment_Required                = "402 Payment Required",
    .Forbidden                       = "403 Forbidden",
    .Not_Found                       = "404 Not Found",
    .Method_Not_Allowed              = "405 Method Not Allowed",
    .Not_Acceptable                  = "406 Not Acceptable",
    .Proxy_Authentication_Required   = "407 Proxy Authentication Required",
    .Request_Timeout                 = "408 Request Timeout",
    .Conflict                        = "409 Conflict",
    .Gone                            = "410 Gone",
    .Length_Required                 = "411 Length Required",
    .Precondition_Failed             = "412 Precondition Failed",
    .Payload_Too_Large               = "413 Payload Too Large",
    .URI_Too_Long                    = "414 URI Too Long",
    .Unsupported_Media_Type          = "415 Unsupported Media Type",
    .Range_Not_Satisfiable           = "416 Range Not Satisfiable",
    .Expectation_Failed              = "417 Expectation Failed",
    .Im_A_Teapot                     = "418 I'm a teapot",
    .Misdirected_Request             = "421 Misdirected Request",
    .Unprocessable_Content           = "422 Unprocessable Content",
    .Locked                          = "423 Locked",
    .Failed_Dependency               = "424 Failed Dependency",
    .Too_Early                       = "425 Too Early",
    .Upgrade_Required                = "426 Upgrade Required",
    .Precondition_Required           = "428 Precondition Required",
    .Too_Many_Requests               = "429 Too Many Requests",
    .Request_Header_Fields_Too_Large = "431 Request Header Fields Too Large",
    .Unavailable_For_Legal_Reasons   = "451 Unavailable For Legal Reasons",

    .Internal_Server_Error           = "500 Internal Server Error",
    .Not_Implemented                 = "501 Not Implemented",
    .Bad_Gateway                     = "502 Bad Gateway",
    .Service_Unavailable             = "503 Service Unavailable",
    .Gateway_Timeout                 = "504 Gateway Timeout",
    .HTTP_Version_Not_Supported      = "505 HTTP Version Not Supported",
    .Variant_Also_Negotiates         = "506 Variant Also Negotiates",
    .Insufficient_Storage            = "507 Insufficient Storage",
    .Loop_Detected                   = "508 Loop Detected",
    .Not_Extended                    = "510 Not Extended",
    .Network_Authentication_Required = "511 Network Authentication Required",
}

@(require_results)
status_string :: proc(s: Status) -> string {
	if s >= min(Status) && s <= max(Status) {
		return _status_strings[s]
	}

	return ""
}

@(require_results)
status_is_informational :: proc(s: Status) -> bool {
	return s >= Status(100) && s < Status(200)
}

@(require_results)
status_is_success :: proc(s: Status) -> bool {
	return s >= Status(200) && s < Status(300)
}

@(require_results)
status_is_redirect :: proc(s: Status) -> bool {
	return s >= Status(300) && s < Status(400)
}

@(require_results)
status_is_client_error :: proc(s: Status) -> bool {
	return s >= Status(400) && s < Status(500)
}

@(require_results)
status_is_server_error :: proc(s: Status) -> bool {
	return s >= Status(500) && s < Status(600)
}

DATE_LENGTH :: len("Fri, 05 Feb 2023 09:01:10 GMT")

@(private, rodata)
MONTHS := [13]string {
	" ", // Jan is 1, so 0 should never be accessed.
	" Jan ",
	" Feb ",
	" Mar ",
	" Apr ",
	" May ",
	" Jun ",
	" Jul ",
	" Aug ",
	" Sep ",
	" Oct ",
	" Nov ",
	" Dec ",
}

@(private, rodata)
_HTTP_DAYS := [7]string{"Sun, ", "Mon, ", "Tue, ", "Wed, ", "Thu, ", "Fri, ", "Sat, "}

// Formats a time in the HTTP header format (no timezone conversion is done, GMT expected):
// `<day-name>, <day> <month> <year> <hour>:<minute>:<second> GMT`
date_write :: proc(buf: []byte, t: time.Time) {
	assert(len(buf) >= DATE_LENGTH)

	write_padded_int :: proc(buf: []byte, i: int) {
		@(static, rodata)
		PADDED_NUMS := [10]string{"00", "01", "02", "03", "04", "05", "06", "07", "08", "09"}

		if i < 10 {
			copy(buf, PADDED_NUMS[i])
			return
		}

		assert(i < 100)
		strconv.write_int(buf, i64(i), 10)
	}

	year, month, day := time.date(t)
	hour, minute, second := time.clock_from_time(t)
	wday := time.weekday(t)

	y := clamp(year, 0, 9999)
	n := 0
	n += copy(buf[n:], _HTTP_DAYS[wday])              // 'Fri, '
	write_padded_int(buf[n:], day); n += 2            // 'Fri, 05'
	n += copy(buf[n:], MONTHS[month])                 // 'Fri, 05 Feb '
	buf[n]   = u8('0' + (y / 1000) % 10)
	buf[n+1] = u8('0' + (y / 100)  % 10)
	buf[n+2] = u8('0' + (y / 10)   % 10)
	buf[n+3] = u8('0' + y % 10)
	n += 4                                            // 'Fri, 05 Feb 2023'
	buf[n] = ' '; n += 1                              // 'Fri, 05 Feb 2023 '
	write_padded_int(buf[n:], hour); n += 2           // 'Fri, 05 Feb 2023 09'
	buf[n] = ':'; n += 1                              // 'Fri, 05 Feb 2023 09:'
	write_padded_int(buf[n:], minute); n += 2         // 'Fri, 05 Feb 2023 09:01'
	buf[n] = ':'; n += 1                              // 'Fri, 05 Feb 2023 09:01:'
	write_padded_int(buf[n:], second); n += 2         // 'Fri, 05 Feb 2023 09:01:10'
	n += copy(buf[n:], " GMT")                        // 'Fri, 05 Feb 2023 09:01:10 GMT'
}

/*
Parses an HTTP GMT date string of length `DATE_LENGTH` (IMF-fixdate `Fri, 05 Feb 2023 09:01:10 GMT`
or deprecated `-Mon-` separator form).
*/
@(require_results)
date_parse :: proc(value: string) -> (t: time.Time, ok: bool) #no_bounds_check {
	if len(value) != DATE_LENGTH { return }

	day_ok := false
	for d in _HTTP_DAYS {
		if value[:5] == d {
			day_ok = true
			break
		}
	}
	if !day_ok { return }

	// Remove 'Fri, '
	s := value[5:]

	// Parse '05'
	day := parse_int(s[:2]) or_return
	s = s[2:]

	// Parse ' Feb ' or '-Feb-' (latter is a deprecated format but should still be parsed).
	if !((s[0] == ' ' && s[4] == ' ') || (s[0] == '-' && s[4] == '-')) {
		return
	}
	month_index := -1
	month_str := s[1:4]
	s = s[5:]
	for month, i in MONTHS[1:] {
		if month_str == month[1:4] {
			month_index = i
			break
		}
	}
	month_index += 1
	if month_index <= 0 { return }

	year := parse_int(s[:4]) or_return
	if s[4] != ' ' { return }
	s = s[5:]

	hour := parse_int(s[:2]) or_return
	if s[2] != ':' { return }
	s = s[3:]

	minute := parse_int(s[:2]) or_return
	if s[2] != ':' { return }
	s = s[3:]

	seconds := parse_int(s[:2]) or_return
	s = s[2:]

	// Should have only ' GMT' left now.
	if s != " GMT" { return }

	t = time.datetime_to_time(int(year), int(month_index), int(day), int(hour), int(minute), int(seconds)) or_return
	ok = true
	return
}

_connection_of_context :: proc(ctx: ^Ctx) -> ^Connection {
	return container_of(ctx, Connection, "ctx")
}

Cookie_Same_Site :: enum u8 {
	Unspecified,
	None,
	Strict,
	Lax,
}

/*
Cookie configuration passed to `set_cookie` for emitting a `Set-Cookie` header.

`expires_gmt` must already be in GMT/UTC (omitted when zero). `max_age_secs` uses `Maybe(int)`
so `0` emits `Max-Age=0` (expiring/deleting the cookie) while `nil` omits it. `same_site == .None`
requires `secure = true` in modern browsers.
*/
Cookie :: struct {
	domain:       string,
	path:         string,
	expires_gmt:  time.Time,
	name:         string,
	value:        string,
	max_age_secs: Maybe(int),
	same_site:    Cookie_Same_Site,
	http_only:    bool,
	partitioned:  bool,
	secure:       bool,
}

@(private="file")
_cookie_parse_pair :: proc(raw_pair: string) -> (key, value: string, ok: bool) {
	pair := strings.trim(raw_pair, " \t")
	eq   := strings.index_byte(pair, '=')
	if eq <= 0 {
		return
	}
	key = strings.trim_right(pair[:eq], " \t")
	if len(key) == 0 {
		return
	}
	value = strings.trim_left(pair[eq+1:], " \t")
	return key, value, true
}

/*
Retrieves the cookie with the given `key` out of the request's `Cookie` header(s).

If the same key appears multiple times, the last one is returned.
*/
@(require_results)
get_cookie :: proc(ctx: ^Ctx, key: string) -> (value: string, ok: bool) #optional_ok {
	iter := headers_get_all_iterator(&ctx.req.headers, .Cookie)
	for header in headers_get_all_iter(&iter) {
		h := header
		for k, v in cookies_iter(&h) {
			if key == k {
				value = v
				ok    = true
				break
			}
		}
	}
	return
}

/*
Allocates a map with the given allocator and puts all cookie pairs from the request's `Cookie` header(s) into it.

If the same key appears multiple times, the last one is returned.
*/
@(require_results)
cookies :: proc(ctx: ^Ctx, allocator := context.temp_allocator) -> (res: map[string]string) {
	res.allocator = allocator

	iter := headers_get_all_iterator(&ctx.req.headers, .Cookie)
	for header in headers_get_all_iter(&iter) {
		h := header
		for pair in strings.split_iterator(&h, ";") {
			if k, v, ok := _cookie_parse_pair(pair); ok {
				res[k] = v
			}
		}
	}

	return
}

/*
Iterates the cookies (from a `Cookie` header) from right to left.
*/
@(require_results)
cookies_iter :: proc(cookies: ^string) -> (key: string, value: string, ok: bool) {
	for len(cookies) > 0 {
		pair: string
		if semi := strings.last_index_byte(cookies^, ';'); semi < 0 {
			pair     = cookies^
			cookies^ = ""
		} else {
			pair     = cookies[semi+1:]
			cookies^ = cookies[:semi]
		}

		if k, v, valid := _cookie_parse_pair(pair); valid {
			return k, v, true
		}
	}

	return
}

Query_Entry :: struct {
	key, value: string,
	has_value:  bool, // True when '=' was present in the pair (distinguishes `?flag` from `?flag=`).
}

/*
Iterates `(key, value)` pairs in a raw query string (excluding any leading `'?'`), skipping empty
`&` segments. Keys and values are returned raw (not percent-decoded).
*/
@(require_results)
query_iter :: proc(query: ^string) -> (entry: Query_Entry, ok: bool) {
	for len(query) > 0 {
		pair: string
		if amp := strings.index_byte(query^, '&'); amp < 0 {
			pair   = query^
			query^ = ""
		} else {
			pair   = query[:amp]
			query^ = query[amp+1:]
		}
		if len(pair) == 0 { continue }

		if eq := strings.index_byte(pair, '='); eq < 0 {
			entry.key       = pair
			entry.value     = ""
			entry.has_value = false
		} else {
			entry.key       = pair[:eq]
			entry.value     = pair[eq+1:]
			entry.has_value = true
		}
		return entry, true
	}
	return
}

/* Returns the raw query string (everything after the first `'?'`) of `url`, or `""` if none. */
@(require_results)
query_of_url :: proc(url: string) -> string {
	idx := strings.index_byte(url, '?')
	if idx < 0 {
		return ""
	}

	return url[idx+1:]
}

/* Returns the raw query string (everything after the first `'?'`) of the request target, or `""` if none. */
@(require_results)
query :: proc(ctx: ^Ctx) -> string {
	return query_of_url(ctx.req.line.target)
}

@(require_results)
_query_find :: proc(ctx: ^Ctx, key: string) -> (entry: Query_Entry, ok: bool) {
	q := query(ctx)
	for e in #force_inline query_iter(&q) {
		if _percent_equal(e.key, key, plus_as_space = true) {
			return e, true
		}
	}
	return
}

@(private, require_results)
_percent_equal :: proc(encoded, plain: string, plus_as_space: bool) -> bool {
	if len(encoded) < len(plain) {
		return false
	}
	has_encoded := (strings.index_any(encoded, "%+") >= 0) if plus_as_space else (strings.index_byte(encoded, '%') >= 0)
	if !has_encoded {
		return encoded == plain
	}

	j := 0
	for i := 0; i < len(encoded); {
		if j >= len(plain) { return false }
		b: byte
		switch encoded[i] {
		case '+':
			b = ' ' if plus_as_space else '+'
			i += 1
		case '%':
			if i+2 >= len(encoded) { return false }
			val := hex.decode_sequence(encoded[i+1:i+3]) or_return
			b = val
			i += 3
		case:
			b = encoded[i]
			i += 1
		}
		if b != plain[j] { return false }
		j += 1
	}
	return j == len(plain)
}

/*
Returns the `application/x-www-form-urlencoded`-decoded value (`+` -> `' '`, `%XX` -> byte)
for the first query parameter on `ctx` whose decoded key matches `key`. Rejects malformed
percent-escapes.

Returns a slice aliasing the request target without allocating when the matched value needs no decoding.
*/
@(require_results)
query_get :: proc(ctx: ^Ctx, key: string, allocator := context.temp_allocator) -> (val: string, ok: bool) #optional_ok {
	entry := _query_find(ctx, key) or_return
	return url_encoded_decode(entry.value, allocator)
}

/*
Parses the decoded value of the first query parameter on `ctx` whose decoded key matches `key` as a boolean.

Returns `(false, false, false)` if absent, `(result, true, true)` if present and valid, or
`(false, false, true)` if present with an unrecognized or malformed value (including an explicit
empty value such as `?flag=`).

A bare key without `=` (e.g. `?debug`) returns `(true, true, true)`. Otherwise accepts
`"1"`, `"t"`, `"true"`, `"yes"`, `"on"` as `true` and `"0"`, `"f"`, `"false"`, `"no"`, `"off"`
as `false` (ASCII case-insensitive).
*/
@(require_results)
query_get_bool :: proc(ctx: ^Ctx, key: string) -> (result: bool, ok: bool, set: bool) {
	entry := _query_find(ctx, key) or_return
	set = true
	if !entry.has_value {
		return true, true, true
	}

	buf: [5]byte
	val, val_ok := _percent_decode_into(entry.value, buf[:], plus_as_space = true)
	if !val_ok || len(val) == 0 {
		return false, false, true
	}
	for i in 0 ..< len(val) {
		b := buf[i]
		buf[i] = b | (u8(b >= 'A' && b <= 'Z') << 5)
	}

	switch string(buf[:len(val)]) {
	case "1", "t", "true", "yes", "on":
		return true, true, true
	case "0", "f", "false", "no", "off":
		return false, true, true
	}
	return false, false, true
}

/*
Parses the decoded value of the first query parameter on `ctx` whose decoded key matches `key`
as an integer (`base == 0` auto-detects `0x`/`0o`/`0b`).
Returns `(0, false, false)` if absent, or `(result, ok, true)` when present.
*/
@(require_results)
query_get_int :: proc(ctx: ^Ctx, key: string, base := 0) -> (result: int, ok: bool, set: bool) {
	entry := _query_find(ctx, key) or_return
	set = true
	buf: [128]byte
	str, str_ok := _url_encoded_decode_buf(entry.value, buf[:])
	if !str_ok { return }
	result, ok = strconv.parse_int(str, base)
	return
}

/*
Parses the decoded value of the first query parameter on `ctx` whose decoded key matches `key`
as an unsigned integer (`base == 0` auto-detects `0x`/`0o`/`0b`).
Returns `(0, false, false)` if absent, or `(result, ok, true)` when present.
*/
@(require_results)
query_get_uint :: proc(ctx: ^Ctx, key: string, base := 0) -> (result: uint, ok: bool, set: bool) {
	entry := _query_find(ctx, key) or_return
	set = true
	buf: [128]byte
	str, str_ok := _url_encoded_decode_buf(entry.value, buf[:])
	if !str_ok { return }
	result, ok = strconv.parse_uint(str, base)
	return
}

/*
Decodes an `application/x-www-form-urlencoded` key or value (`+` -> `' '`, `%XX` -> byte).
Rejects malformed percent-escapes.

Returns `s` directly without allocating when no decoding is needed.
*/
@(require_results)
url_encoded_decode :: proc(s: string, allocator := context.temp_allocator) -> (decoded: string, ok: bool) {
	return _percent_decode(s, plus_as_space = true, allocator = allocator)
}

@(private="file")
_url_encoded_decode_buf :: proc(s: string, buf: []byte) -> (string, bool) {
	if strings.index_any(s, "%+") < 0 {
		return s, true
	}
	return _percent_decode_into(s, buf, plus_as_space = true)
}

@(private="file")
_percent_decode_into :: proc(s: string, buf: []byte, plus_as_space: bool) -> (decoded: string, ok: bool) {
	n := 0
	for i := 0; i < len(s); {
		if n >= len(buf) { return }
		switch s[i] {
		case '+':
			buf[n] = ' ' if plus_as_space else '+'
			n += 1
			i += 1
		case '%':
			if i+2 >= len(s) { return }
			buf[n] = hex.decode_sequence(s[i+1:i+3]) or_return
			n += 1
			i += 3
		case:
			buf[n] = s[i]
			n += 1
			i += 1
		}
	}
	return string(buf[:n]), true
}

@(private)
_percent_decode :: proc(s: string, plus_as_space: bool, allocator := context.temp_allocator) -> (decoded: string, ok: bool) {
	has_encoded := (strings.index_any(s, "%+") >= 0) if plus_as_space else (strings.index_byte(s, '%') >= 0)
	if !has_encoded {
		return s, true
	}

	buf, err := make([]byte, len(s), allocator)
	if err != nil { return }
	decoded, ok = _percent_decode_into(s, buf, plus_as_space)
	if !ok {
		delete(buf, allocator)
	}
	return
}

/*
Parses an `application/x-www-form-urlencoded` body into a map of decoded key/value pairs
(last value wins on duplicate keys; use `query_iter` + `url_encoded_decode` to preserve duplicates).

Intended for arena/temp allocators (such as `transaction_allocator` or `context.temp_allocator`),
since undecoded keys and values alias `plain` while decoded ones are allocated with `allocator`.
*/
@(require_results)
body_url_encoded :: proc(plain: string, allocator := context.temp_allocator) -> (res: map[string]string, ok: bool) {
	res.allocator = allocator
	if len(plain) == 0 {
		return res, true
	}

	plain_start := uintptr(raw_data(plain))
	plain_end   := plain_start + uintptr(len(plain))
	free_if_alloc :: #force_inline proc(s: string, plain_start, plain_end: uintptr, allocator: runtime.Allocator) {
		if len(s) == 0 { return }
		if p := uintptr(raw_data(s)); p < plain_start || p >= plain_end {
			delete(s, allocator)
		}
	}

	defer if !ok {
		for k, v in res {
			free_if_alloc(k, plain_start, plain_end, allocator)
			free_if_alloc(v, plain_start, plain_end, allocator)
		}
		delete(res)
	}

	s := plain
	for entry in query_iter(&s) {
		k := url_encoded_decode(entry.key, allocator) or_return
		v, vok := url_encoded_decode(entry.value, allocator)
		if !vok {
			free_if_alloc(k, plain_start, plain_end, allocator)
			return
		}
		if _, alloc_err := map_insert(&res, k, v); alloc_err != nil {
			free_if_alloc(k, plain_start, plain_end, allocator)
			free_if_alloc(v, plain_start, plain_end, allocator)
			return
		}
	}

	return res, true
}

@(private, require_results)
parse_int :: proc(str: string) -> (val: int, ok: bool) {
	if len(str) == 0 { return }

	overflow: bool
	for b in transmute([]byte)str {
		switch b {
		case '0'..='9':
			val, overflow = intrinsics.overflow_mul(val, 10)
			if overflow { return }
			val, overflow = intrinsics.overflow_add(val, int(b-'0'))
			if overflow { return }
		case:
			return
		}
	}

	ok = true
	return
}

@(private, require_results)
parse_hex_int :: proc(str: string) -> (val: int, ok: bool) {
	if len(str) == 0 { return }

	overflow: bool
	for b in transmute([]byte)str {
		digit: int
		switch b {
		case '0'..='9':
			digit = int(b-'0')
		case 'a'..='f':
			digit = int(b-'a'+10)
		case 'A'..='F':
			digit = int(b-'A'+10)
		case:
			return
		}

		val, overflow = intrinsics.overflow_mul(val, 16)
		if overflow { return }
		val, overflow = intrinsics.overflow_add(val, digit)
		if overflow { return }
	}

	ok = true
	return
}

Mime_Type :: enum {
	Plain,

	Css,
	Csv,
	Gif,
	Html,
	Ico,
	Jpeg,
	Js,
	Json,
	Png,
	Svg,
	Url_Encoded,
	Xml,
	Zip,
	Wasm,
	Md,
	Webp,
	Avif,
	Woff2,
	Woff,
	Ttf,
	Pdf,
	Mp4,
	Webm,
	Mp3,
	Ogg,
	Wav,
	Webmanifest,
}

/*
Returns the `Mime_Type` for `s`, accepting a full file path (`"dir/app.js"`), a dotted extension
(`.js`), or a bare extension (`"js"`), ASCII case-insensitively.
*/
@(require_results)
mime_from_extension :: proc(s: string) -> (Mime_Type, bool) #optional_ok {
	_, ext := os.split_filename(s)
	if ext == "" {
		ext = strings.trim_prefix(s, ".")
	}
	lower_buf: [16]byte
	if len(ext) > len(lower_buf) {
		return nil, false
	}
	for i in 0 ..< len(ext) {
		b := ext[i]
		lower_buf[i] = b | (u8(b >= 'A' && b <= 'Z') << 5)
	}
	switch string(lower_buf[:len(ext)]) {
	case "txt":         return .Plain,       true
	case "html", "htm": return .Html,        true
	case "js", "mjs":   return .Js,          true
	case "css":         return .Css,         true
	case "csv":         return .Csv,         true
	case "xml":         return .Xml,         true
	case "zip":         return .Zip,         true
	case "json":        return .Json,        true
	case "ico":         return .Ico,         true
	case "gif":         return .Gif,         true
	case "jpeg", "jpg": return .Jpeg,        true
	case "png":         return .Png,         true
	case "svg":         return .Svg,         true
	case "wasm":        return .Wasm,        true
	case "md":          return .Md,          true
	case "webp":        return .Webp,        true
	case "avif":        return .Avif,        true
	case "woff2":       return .Woff2,       true
	case "woff":        return .Woff,        true
	case "ttf":         return .Ttf,         true
	case "pdf":         return .Pdf,         true
	case "mp4":         return .Mp4,         true
	case "webm":        return .Webm,        true
	case "mp3":         return .Mp3,         true
	case "ogg":         return .Ogg,         true
	case "wav":         return .Wav,         true
	case "webmanifest": return .Webmanifest, true
	case:               return nil,          false
	}
}

@(private="file", rodata)
_mime_to_content_type := [Mime_Type]string{
	.Plain       = "text/plain; charset=utf-8",

	.Css         = "text/css; charset=utf-8",
	.Csv         = "text/csv; charset=utf-8",
	.Gif         = "image/gif",
	.Html        = "text/html; charset=utf-8",
	.Ico         = "image/vnd.microsoft.icon",
	.Jpeg        = "image/jpeg",
	.Js          = "text/javascript; charset=utf-8",
	.Json        = "application/json",
	.Png         = "image/png",
	.Svg         = "image/svg+xml",
	.Url_Encoded = "application/x-www-form-urlencoded",
	.Xml         = "text/xml; charset=utf-8",
	.Zip         = "application/zip",
	.Wasm        = "application/wasm",
	.Md          = "text/markdown; charset=utf-8",
	.Webp        = "image/webp",
	.Avif        = "image/avif",
	.Woff2       = "font/woff2",
	.Woff        = "font/woff",
	.Ttf         = "font/ttf",
	.Pdf         = "application/pdf",
	.Mp4         = "video/mp4",
	.Webm        = "video/webm",
	.Mp3         = "audio/mpeg",
	.Ogg         = "audio/ogg",
	.Wav         = "audio/wav",
	.Webmanifest = "application/manifest+json",
}

@(require_results)
mime_to_content_type :: proc(m: Mime_Type) -> string #no_bounds_check {
	assert(m >= min(Mime_Type) && m <= max(Mime_Type))
	return _mime_to_content_type[m]
}

