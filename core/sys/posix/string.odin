#+build linux, darwin, netbsd, openbsd, freebsd
package posix

import "core:c"

when ODIN_OS == .Darwin {
	foreign import lib "system:System"
} else {
	foreign import lib "system:c"
}

// string.h - string operations

// NOTE: most of the symbols in this header are not useful in Odin and have been left out.

foreign lib {
	/*
	Map the error number to a locale-dependent error message string and put it in the buffer.

	Returns: ERANGE if the buffer is not big enough

	[[ More; https://pubs.opengroup.org/onlinepubs/9699919799/functions/strerror_r.html ]]
	*/
	@(link_name=LSTRERROR_R)
	strerror_r :: proc(errnum: Errno, strerrbuf: [^]byte, buflen: c.size_t) -> Errno ---

	/*
	Map the signal number to an implementation-defined string.

	Returns: a string that may be invalidated by subsequent calls

	[[ More; https://pubs.opengroup.org/onlinepubs/9699919799/functions/strsignal.html ]]
	*/
	strsignal :: proc(sig: Signal) -> cstring ---
}

// glibc's `strerror_r` is the GNU one: it returns the message, and may not write it to the buffer. glibc and musl
// both export the XSI one as `__xpg_strerror_r`. Bionic's `strerror_r` is already the XSI one.
when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
	@(private) LSTRERROR_R :: "__xpg_strerror_r"
} else {
	@(private) LSTRERROR_R :: "strerror_r"
}
