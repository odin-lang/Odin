package test_core_cert_store

import "core:crypto/cert_store"
import "core:crypto/x509"
import "core:encoding/pem"
import "core:testing"
import "core:time"

ROOT_DER  := #load("../x509/testdata/chain_ec_root.der")
INTER_DER := #load("../x509/testdata/chain_ec_inter.der")
LEAF_DER  := #load("../x509/testdata/chain_ec_leaf.der")
LEAF_HOST :: "leaf.example.com"

CHAIN_NOW    :: i64(1798761600)
CHAIN_BEFORE :: i64(1577836800)
CHAIN_AFTER  :: i64(2208988800)

APPLE_MAX_LEAF_LIFETIME :: 398 * 24 * time.Hour

Chain :: struct {
	inter: x509.Certificate,
	leaf:  x509.Certificate,
}

Verify_Case :: struct {
	name:          string,
	leaf:          ^x509.Certificate,
	intermediates: []^x509.Certificate,
	host:          string,
	now:           i64,
	caller:        x509.Error,
	system:        x509.Error,
}

@(test)
test_append_der :: proc(t: ^testing.T) {
	store: cert_store.Store
	cert_store.init(&store)
	defer cert_store.destroy(&store)

	testing.expect_value(t, cert_store.append_der(&store, ROOT_DER), nil)
	testing.expect_value(t, cert_store.append_der(&store, ROOT_DER), nil)
	testing.expect_value(t, cert_store.append_der(&store, INTER_DER), nil)
	testing.expect_value(t, len(store.roots), 2)

	err := cert_store.append_der(&store, ROOT_DER[:len(ROOT_DER) - 1])
	parse_err, is_x509 := err.(x509.Error)
	testing.expectf(t, is_x509 && parse_err != nil, "truncated DER: got %v", err)
	testing.expect_value(t, len(store.roots), 2)
}

@(test)
test_append_pem :: proc(t: ^testing.T) {
	root_pem, root_err := pem.encode(pem.LABEL_CERTIFICATE, ROOT_DER)
	testing.expect_value(t, root_err, nil)
	defer delete(root_pem)
	key_pem, key_err := pem.encode(pem.LABEL_PRIVATE_KEY, INTER_DER)
	testing.expect_value(t, key_err, nil)
	defer delete(key_pem)
	inter_pem, inter_err := pem.encode(pem.LABEL_CERTIFICATE, INTER_DER)
	testing.expect_value(t, inter_err, nil)
	defer delete(inter_pem)

	bundle := make([dynamic]byte)
	defer delete(bundle)
	append(&bundle, "# a comment between blocks\n")
	append(&bundle, ..root_pem)
	append(&bundle, ..key_pem)
	append(&bundle, "text dump\n")
	append(&bundle, ..inter_pem)
	append(&bundle, ..root_pem)

	store: cert_store.Store
	cert_store.init(&store)
	defer cert_store.destroy(&store)
	testing.expect_value(t, cert_store.append_pem(&store, bundle[:]), nil)
	testing.expect_value(t, len(store.roots), 2)
	testing.expect_value(t, cert_store.append_pem(&store, nil), nil)
	testing.expect_value(t, len(store.roots), 2)
}

@(test)
test_verify :: proc(t: ^testing.T) {
	chain := parse_chain(t)
	defer destroy_chain(&chain)

	store: cert_store.Store
	cert_store.init(&store)
	defer cert_store.destroy(&store)
	testing.expect_value(t, cert_store.append_der(&store, ROOT_DER), nil)
	empty: cert_store.Store
	cert_store.init(&empty)
	defer cert_store.destroy(&empty)

	system_untrusted := x509.Error.Unknown_Authority
	when ODIN_OS == .Darwin {
		if time.diff(chain.leaf.not_before, chain.leaf.not_after) > APPLE_MAX_LEAF_LIFETIME {
			system_untrusted = .Rejected
		}
	}

	inters := []^x509.Certificate{&chain.inter}
	cases := []Verify_Case{
		{"valid",                &chain.leaf,  inters, LEAF_HOST,           CHAIN_NOW,    nil,                system_untrusted},
		{"no host name",         &chain.leaf,  inters, "",                  CHAIN_NOW,    nil,                system_untrusted},
		{"wrong host",           &chain.leaf,  inters, "wrong.example.com", CHAIN_NOW,    .Hostname_Mismatch, .Hostname_Mismatch},
		{"not yet valid",        &chain.leaf,  inters, LEAF_HOST,           CHAIN_BEFORE, .Not_Yet_Valid,     .Not_Yet_Valid},
		{"expired",              &chain.leaf,  inters, LEAF_HOST,           CHAIN_AFTER,  .Expired,           .Expired},
		{"missing intermediate", &chain.leaf,  nil,    LEAF_HOST,           CHAIN_NOW,    .Unknown_Authority, system_untrusted},
		{"intermediate as leaf", &chain.inter, nil,    LEAF_HOST,           CHAIN_NOW,    .No_SAN,            .No_SAN},
	}
	for c in cases {
		now := time.unix(c.now, 0)
		caller := cert_store.verify(&store, c.leaf, c.intermediates, c.host, now)
		testing.expectf(t, caller == c.caller, "%s, caller store: got %v, want %v", c.name, caller, c.caller)
		system := cert_store.verify(nil, c.leaf, c.intermediates, c.host, now)
		testing.expectf(t, system == c.system, "%s, system store: got %v, want %v", c.name, system, c.system)
		other := cert_store.verify(&empty, c.leaf, c.intermediates, c.host, now)
		want := c.caller if c.caller != nil else .Unknown_Authority
		testing.expectf(t, other == want, "%s, empty store: got %v, want %v", c.name, other, want)
	}
}

parse_chain :: proc(t: ^testing.T) -> (chain: Chain) {
	err: x509.Error
	chain.inter, err = x509.parse(INTER_DER)
	testing.expect_value(t, err, nil)
	chain.leaf, err = x509.parse(LEAF_DER)
	testing.expect_value(t, err, nil)
	return
}

destroy_chain :: proc(chain: ^Chain) {
	x509.destroy(&chain.inter)
	x509.destroy(&chain.leaf)
}
