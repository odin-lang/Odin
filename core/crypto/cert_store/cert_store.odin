package cert_store

import "base:runtime"
import "core:crypto/x509"
import "core:encoding/pem"
import "core:slice"
import "core:time"

// init prepares an empty store that allocates with `allocator`.
init :: proc(store: ^Store, allocator := context.allocator) {
	store.roots = make([dynamic]^x509.Certificate, allocator)
	store.seen = make(map[string]struct{}, allocator)
}

// destroy frees every certificate in the store and resets it.
destroy :: proc(store: ^Store) {
	allocator := store.roots.allocator
	for cert in store.roots {
		x509.destroy(cert, allocator)
		free(cert, allocator)
	}
	for der in store.seen {
		delete(der, allocator)
	}
	delete(store.roots)
	delete(store.seen)
	store^ = {}
}

// append_der adds a DER-encoded certificate as a trusted root.  The
// bytes are copied.  A certificate already in the store is ignored, and
// on error the store is unchanged.
@(require_results)
append_der :: proc(store: ^Store, der: []byte) -> (err: Error) {
	if string(der) in store.seen {
		return
	}
	allocator := store.roots.allocator
	reserve(&store.roots, len(store.roots) + 1) or_return

	owned := slice.clone(der, allocator) or_return
	defer if err != nil {
		delete(owned, allocator)
	}
	cert := new(x509.Certificate, allocator) or_return
	defer if err != nil {
		free(cert, allocator)
	}
	parse_err: x509.Error
	cert^, parse_err = x509.parse(owned, allocator)
	if parse_err == .Allocation_Failed {
		return runtime.Allocator_Error.Out_Of_Memory
	}
	if parse_err != nil {
		return parse_err
	}

	if _, insert_err := map_insert(&store.seen, string(owned), struct{}{}); insert_err != nil {
		x509.destroy(cert, allocator)
		return insert_err
	}
	append(&store.roots, cert)
	return
}

// append_pem adds every CERTIFICATE block in `data` as a trusted root,
// in order, skipping other blocks and the text between them.  It stops
// at the first block that fails to decode or parse; the roots added
// before it stay in the store.
@(require_results)
append_pem :: proc(store: ^Store, data: []byte) -> Error {
	rest := data
	for {
		blk, next, pem_err := pem.decode(rest, store.roots.allocator)
		switch e in pem_err {
		case runtime.Allocator_Error:
			return e
		case pem.Decode_Error:
			return e
		}
		rest = next
		if blk == nil {
			return nil
		}
		err: Error
		if blk.label == pem.LABEL_CERTIFICATE {
			err = append_der(store, pem.block_bytes(blk))
		}
		pem.block_delete(blk)
		if err != nil {
			return err
		}
	}
}

// verify checks that `leaf`, with the peer's `intermediates`, chains to
// a trusted root and is valid for TLS server authentication at `now`.
// A non-empty `host_name` must match the leaf.
//
// A nil `store` uses the operating system's roots and policy; otherwise
// only the store's roots are trusted.  `allocator` is used for
// temporaries only.
@(require_results)
verify :: proc(
	store:         ^Store,
	leaf:          ^x509.Certificate,
	intermediates: []^x509.Certificate,
	host_name:     string,
	now:           time.Time,
	allocator:     runtime.Allocator = context.allocator,
) -> x509.Error {
	if store == nil {
		check_leaf(leaf, host_name, now) or_return
		return _verify_system(leaf, intermediates, host_name, now, allocator)
	}
	return verify_x509(store.roots[:], leaf, intermediates, host_name, now, allocator)
}
