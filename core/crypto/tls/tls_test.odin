#+test
package tls

import "core:bytes"
import "core:crypto/hash"
import "core:testing"

@(test)
test_empty_client_certificate :: proc(t: ^testing.T) {
	storage: [64]byte
	buf: Buffer
	buffer_init(&buf, storage[:])

	transcript, client_hash: hash.Context
	hash.init(&transcript, .SHA256)
	defer hash.reset(&transcript)
	hash.update(&transcript, []byte{0xab})

	err := buffer_write_empty_certificate(&buf, nil, &transcript, &client_hash)
	if !testing.expect(t, err == nil) {
		return
	}
	defer hash.reset(&client_hash)

	// RFC 8446 sections 4.4.1 and 4.4.2. The transcript includes the
	// handshake header, but excludes both record framing and content type.
	expected := []byte{0x17, 0x03, 0x03, 0, 25, 0x0b, 0, 0, 4, 0, 0, 0, 0, 0x16}
	testing.expect(t, bytes.equal(buffer_bytes(&buf), expected))

	want, got: [32]byte
	_ = hash.hash_bytes_to_buffer(.SHA256, []byte{0xab, 0x0b, 0, 0, 4, 0, 0, 0, 0}, want[:])
	hash.final(&client_hash, got[:])
	testing.expect_value(t, got, want)

	// Application traffic secrets must still use the server Finished transcript.
	_ = hash.hash_bytes_to_buffer(.SHA256, []byte{0xab}, want[:])
	hash.final(&transcript, got[:])
	testing.expect_value(t, got, want)
}
