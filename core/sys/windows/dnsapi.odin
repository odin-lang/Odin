#+build windows
package sys_windows

foreign import "system:Dnsapi.lib"

@(default_calling_convention="system")
foreign Dnsapi {
	DnsQuery_UTF8     :: proc(name: cstring, type: u16, options: DNS_QUERY_OPTIONS, extra: PVOID, results: ^^DNS_RECORD, reserved: PVOID) -> DNS_STATUS ---
	DnsQueryEx        :: proc(pQueryRequest: ^DNS_QUERY_REQUEST, pQueryResults: ^DNS_QUERY_RESULT, pCancelHandle: ^DNS_QUERY_CANCEL) -> DNS_STATUS ---
	DnsCancelQuery    :: proc(pCancelHandle: ^DNS_QUERY_CANCEL) -> DNS_STATUS ---
	DnsRecordListFree :: proc(list: ^DNS_RECORD, options: DWORD) ---
}
