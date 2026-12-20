package runtime

_OS_Errno :: distinct int

HAS_RAND_BYTES :: _HAS_RAND_BYTES

stderr_write :: proc "contextless" (data: []byte) -> (int, _OS_Errno) {
	return _stderr_write(data)
}

rand_bytes :: proc "contextless" (dst: []byte) {
	when HAS_RAND_BYTES {
		_rand_bytes(dst)
	} else {
		panic_contextless("base/runtime: no runtime entropy source")
	}
}

/*
Exits the process with `code`: the same as a return from `main`.

The `@(fini)` procedures run first (at most once). Deferred statements still on the stack do not.
*/
exit :: proc "contextless" (code: int) -> ! {
	when !ODIN_BEDROCK {
		_cleanup_runtime_contextless()
	}
	when ODIN_CODEPAGE_MAGIC {
		SetConsoleOutputCP(old_console_codepage)
	}
	_exit(code)
}