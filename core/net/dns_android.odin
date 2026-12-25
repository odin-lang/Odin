#+build linux:android
package net

import "core:c"
import "core:strings"
import "core:sys/android"

/*
	Asks netd, Android's resolver, for the `type` records of `hostname`.

	netd answers for the app's default network, with the device's private DNS and VPN settings. Its answer is
	a DNS response, parsed as the answers of name servers are.
*/
@(private)
get_dns_records_from_netd :: proc(hostname: string, type: DNS_Record_Type, allocator := context.allocator) -> (records: []DNS_Record, err: DNS_Error) {
	context.allocator = allocator

	CLASS_IN :: 1

	name := strings.clone_to_cstring(hostname, context.temp_allocator)
	fd := android.android_res_nquery(android.NETWORK_UNSPECIFIED, name, CLASS_IN, c.int(type), {})
	if fd < 0 {
		return nil, .Connection_Error
	}

	// `android_res_nresult` waits for the answer, and closes `fd`.
	response := make([]u8, 65536)
	defer delete(response)
	rcode: c.int
	size := android.android_res_nresult(fd, &rcode, raw_data(response), len(response))
	if size < 0 {
		return nil, .Connection_Error
	}

	rsp, _, ok := parse_response(response[:size], type)
	if !ok {
		return nil, .Server_Error
	}
	if len(rsp) != 0 {
		records = rsp[:]
	}
	return
}
