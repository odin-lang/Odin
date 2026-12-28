package test_core_net

import "core:mem"
import "core:net"
import "core:testing"

@(private)
SRV_RESPONSE :: [?]u8{
	0, 0, 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0,
	4, '_', 's', 'i', 'p', 4, '_', 't', 'c', 'p', 7, 'e', 'x', 'a', 'm', 'p', 'l', 'e', 0, 0, 0x21, 0, 1,
	0xC0, 0x0C, 0, 0x21, 0, 1, 0, 0, 0, 60, 0, 12,
	0, 10, 0, 5, 0x13, 0xC4, 4, 'h', 'o', 's', 't', 0,
}

@(private)
SRV_RESPONSE_TWO_LABELS :: [?]u8{
	0, 0, 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 0,
	4, '_', 's', 'i', 'p', 7, 'e', 'x', 'a', 'm', 'p', 'l', 'e', 0, 0, 0x21, 0, 1,
	0xC0, 0x0C, 0, 0x21, 0, 1, 0, 0, 0, 60, 0, 12,
	0, 10, 0, 5, 0x13, 0xC4, 4, 'h', 'o', 's', 't', 0,
}

@(private)
A_THEN_TRUNCATED_RESPONSE :: [?]u8{
	0, 0, 0x81, 0x80, 0, 1, 0, 2, 0, 0, 0, 0,
	0, 0, 1, 0, 1,
	0, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 127, 0, 0, 2,
	0, 0, 1,
}

@test
test_dns_srv_names_outlive_temp_allocator :: proc(t: ^testing.T) {
	packet := SRV_RESPONSE
	records, _, ok := net.parse_response(packet[:], .SRV)
	defer net.destroy_dns_records(records)
	if !testing.expect(t, ok) || !testing.expect_value(t, len(records), 1) {
		return
	}

	free_all(context.temp_allocator)
	scribble := make([]u8, 4096, context.temp_allocator)
	for &b in scribble {
		b = 'x'
	}

	srv := records[0].(net.DNS_Record_SRV)
	testing.expect_value(t, srv.record_name,   "_sip._tcp.example")
	testing.expect_value(t, srv.service_name,  "_sip")
	testing.expect_value(t, srv.protocol_name, "_tcp")
	testing.expect_value(t, srv.target,        "host")
	testing.expect_value(t, srv.priority,      10)
	testing.expect_value(t, srv.weight,        5)
	testing.expect_value(t, srv.port,          5060)
}

@test
test_dns_parse_failure_frees_records :: proc(t: ^testing.T) {
	a_then_truncated := A_THEN_TRUNCATED_RESPONSE
	srv_two_labels   := SRV_RESPONSE_TWO_LABELS

	cases := [?]struct {
		packet: []u8,
		filter: net.DNS_Record_Type,
	}{
		{a_then_truncated[:], .IP4},
		{srv_two_labels[:],   .SRV},
	}

	for c in cases {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)

		records, _, ok := net.parse_response(c.packet, c.filter, mem.tracking_allocator(&track))
		testing.expect(t, !ok)
		testing.expect_value(t, len(records), 0)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
}

@test
test_dns_response_iter_and_parse_response_fixes :: proc(t: ^testing.T) {
	// 1. Answer + Additional glue A record: only Answer record is returned, and low-level iterator
	//    does zero allocations.
	pkt_with_glue := [?]u8{
		0x12, 0x34, 0x81, 0x80, 0, 1, 0, 1, 0, 0, 0, 1, // qd=1, an=1, ns=0, ar=1
		4, 't', 'e', 's', 't', 0, 0, 1, 0, 1,           // question: test. A IN
		0xC0, 0x0C, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 203, 0, 113, 1, // answer: 203.0.113.1
		0xC0, 0x0C, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 198, 51, 100, 9, // additional glue (must be ignored)
	}

	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		context.allocator = mem.tracking_allocator(&track)

		it, ok := net._dns_response_iter_init(pkt_with_glue[:])
		testing.expect(t, ok)
		testing.expect_value(t, it.header.id, u16be(0x1234))

		rec, more, rok := net._dns_response_iter_next(&it)
		testing.expect(t, rok && more)
		testing.expect_value(t, len(rec.data), 4)
		testing.expect_value(t, rec.data[0], u8(203))

		_, more2, rok2 := net._dns_response_iter_next(&it)
		testing.expect(t, rok2 && !more2)
		testing.expect_value(t, len(track.allocation_map), 0)
	}

	{
		records, xid, ok := net.parse_response(pkt_with_glue[:], .IP4)
		defer net.destroy_dns_records(records)
		testing.expect(t, ok)
		testing.expect_value(t, xid, u16be(0x1234))
		testing.expect_value(t, len(records), 1)
		if len(records) == 1 {
			testing.expect_value(t, records[0].(net.DNS_Record_IP4).address, net.IP4_Address{203, 0, 113, 1})
		}
	}

	// 2. SERVFAIL returns ok=false; NXDOMAIN returns ok=true with 0 records.
	pkt_servfail := [?]u8{
		0x12, 0x35, 0x81, 0x82, 0, 1, 0, 0, 0, 0, 0, 0,
		4, 't', 'e', 's', 't', 0, 0, 1, 0, 1,
	}
	_, _, sf_ok := net.parse_response(pkt_servfail[:], .IP4)
	testing.expect(t, !sf_ok)

	pkt_nxdomain := [?]u8{
		0x12, 0x36, 0x81, 0x83, 0, 1, 0, 0, 0, 0, 0, 0,
		4, 't', 'e', 's', 't', 0, 0, 1, 0, 1,
	}
	nx_recs, nx_xid, nx_ok := net.parse_response(pkt_nxdomain[:], .IP4)
	defer net.destroy_dns_records(nx_recs)
	testing.expect(t, nx_ok)
	testing.expect_value(t, nx_xid, u16be(0x1236))
	testing.expect_value(t, len(nx_recs), 0)

	// 3. mDNS response with qdcount == 0 and cache-flush class 0x8001 is accepted.
	pkt_mdns := [?]u8{
		0x00, 0x00, 0x84, 0x00, 0, 0, 0, 1, 0, 0, 0, 0,
		4, 'h', 'o', 's', 't', 5, 'l', 'o', 'c', 'a', 'l', 0,
		0, 1, 0x80, 0x01, 0, 0, 0, 120, 0, 4, 192, 168, 1, 10,
	}
	mdns_recs, _, mdns_ok := net.parse_response(pkt_mdns[:], .IP4)
	defer net.destroy_dns_records(mdns_recs)
	testing.expect(t, mdns_ok)
	testing.expect_value(t, len(mdns_recs), 1)
	if len(mdns_recs) == 1 {
		testing.expect_value(t, mdns_recs[0].(net.DNS_Record_IP4).address, net.IP4_Address{192, 168, 1, 10})
	}

	// 4. Trailing-dot FQDN validation.
	testing.expect(t, net.validate_hostname("example.com."))
	testing.expect(t, !net.validate_hostname("."))
	testing.expect(t, !net.validate_hostname("example.com.."))
}
