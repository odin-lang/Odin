#+test
package tls

import "core:crypto/hash"

// Give tests/core/crypto access to the plaintext record without exposing Buffer.
test_write_empty_certificate :: proc(
	storage:     []byte,
	server_hash: ^hash.Context,
	client_hash: ^hash.Context,
) -> (record: []byte, err: Error) {
	buf: Buffer
	buffer_init(&buf, storage)
	buffer_write_empty_certificate(&buf, nil, server_hash, client_hash) or_return
	return buffer_bytes(&buf), nil
}
