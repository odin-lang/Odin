/*
Trusted root certificates for verifying TLS servers.

A handshake trusts either the operating system or a caller's Store,
never both:

- nil: the operating system decides.  Windows uses CryptoAPI and macOS
  the Security framework, both with their own policy, which may be
  stricter than RFC 5280 and may fetch missing intermediates.  Linux,
  the BSDs and Android load the system roots once, on first use;
  SSL_CERT_FILE and SSL_CERT_DIR override where they are read from.
  Other targets trust nothing.
- A Store: only its roots are trusted, for example a development CA.
  To trust a development CA as well as the public roots, load both into
  one Store.

A Store is not synchronized: fill it before sharing it between threads.

Example:
	store: cert_store.Store
	cert_store.init(&store)
	defer cert_store.destroy(&store)
	if err := cert_store.append_pem(&store, DEV_CA_PEM); err != nil {
		return err
	}
	err := tls.client_handshake(&socket, tcp, "dev.example.test", &store)
*/
package cert_store
