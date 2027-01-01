#+build linux, darwin, netbsd, openbsd, freebsd
package posix

import "core:c"

when ODIN_OS == .Darwin {
	foreign import lib "system:System"
} else {
	foreign import lib "system:c"
}

// ioctl.h - I/O control operations

foreign lib {
	/*
	Perform the I/O control operation specified by `request` on `fd`.
	One argument may follow; its presence and type depend on `request`.

	Returns: depends on `request`, usually -1 indicates error (setting `errno`).

	[[ More; https://pubs.opengroup.org/onlinepubs/009695399/functions/ioctl.html ]]
	*/
	@(link_name="ioctl")
	ioctl :: proc(fd: FD, request: c.ulong, #c_vararg argp: ..rawptr) -> c.int ---
}

/* Window/terminal size structure */
winsize :: struct {
	row, col, xpixel, ypixel: u16,
}

when ODIN_OS == .Linux {
	/*
	Get number of bytes in read queue of descriptor.
	Out parameter type is `^c.int`.
	*/
	FIONREAD :: 0x541B

	/*
	Set the window size associated with the terminal.
	Out paremeter type is `^winsize`.
	*/
	TIOCGWINSZ :: 0x5413
} else {
	// filio.h - Generic file-descriptor ioctl's

	/*
	Get number of bytes in read queue of descriptor.
	Out parameter type is `^c.int`.
	*/
	FIONREAD :: 0x4004667f /* _IOR('f', 127, int) */

	// ttycom.h - TTY ioctl's

	/*
	Set the window size associated with the terminal.
	Out paremeter type is `^winsize`.
	*/
	TIOCGWINSZ :: 0x40087468 /* _IOR('t', 104, struct winsize) */
}
