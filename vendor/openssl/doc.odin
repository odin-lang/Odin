// Package `openssl` provides minimal dynamic-library bindings to the system's OpenSSL
// (`libssl` and `libcrypto`, OpenSSL 3.x / 4.x) together with a `core:nbio/tls` provider
// implementation (`nbio_tls_provider`).
//
// This package links exclusively against dynamic system libraries so security updates
// are supplied by the host OS rather than vendored binaries:
//   - Linux / BSD / macOS: `libssl` and `libcrypto` (installed via system package manager or Homebrew)
//   - Windows: `libssl.lib` and `libcrypto.lib` (import libraries for `libssl-{3,4}-*.dll` / `libcrypto-{3,4}-*.dll`)
package openssl
