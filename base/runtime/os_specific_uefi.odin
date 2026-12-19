#+build uefi
package runtime

UEFI_ENABLE_AVX :: #config(UEFI_ENABLE_AVX, true)
UEFI_STACK_SIZE :: #config(UEFI_STACK_SIZE, 1 << 20)

uefi_image_handle: rawptr
uefi_system_table: rawptr

UEFI_Console_Stream :: enum {
	Stdout,
	Stderr,
}

uefi_console_write :: proc "contextless" (data: []byte, stream: UEFI_Console_Stream) -> (n: int, ok: bool) {
	out := uefi_std_err if stream == .Stderr else uefi_con_out
	if out == nil {
		return 0, false
	}

	buf: [256]u16
	i, j := 0, 0
	for i < len(data) {
		r, w := string_decode_rune(string(data[i:]))
		i += w
		if r == '\n' {
			buf[j] = '\r'
			j += 1
		}
		buf[j] = u16(r) if r < 0x10000 else 0xfffd
		j += 1
		if j >= len(buf) - 2 || i == len(data) {
			buf[j] = 0
			if out->output_string(&buf[0]) != 0 {
				return n, false
			}
			n, j = i, 0
		}
	}
	return len(data), true
}

@(private)
_HAS_RAND_BYTES :: true

@(private)
UEFI_Status :: uint

@(private)
UEFI_GUID :: struct {
	data1: u32,
	data2: u16,
	data3: u16,
	data4: [8]u8,
}

@(private)
UEFI_Table_Header :: struct {
	signature:   u64,
	revision:    u32,
	header_size: u32,
	crc32:       u32,
	reserved:    u32,
}

@(private)
UEFI_Simple_Text_Output :: struct {
	reset:         rawptr,
	output_string: proc "system" (this: ^UEFI_Simple_Text_Output, s: [^]u16) -> UEFI_Status,
}

@(private)
UEFI_Boot_Services :: struct {
	hdr:                          UEFI_Table_Header,
	raise_tpl:                    rawptr,
	restore_tpl:                  rawptr,
	allocate_pages:               proc "system" (kind, memory_type: u32, pages: uint, memory: ^u64) -> UEFI_Status,
	free_pages:                   proc "system" (memory: u64, pages: uint) -> UEFI_Status,
	get_memory_map:               rawptr,
	allocate_pool:                proc "system" (pool_type: u32, size: uint, buffer: ^rawptr) -> UEFI_Status,
	free_pool:                    proc "system" (buffer: rawptr) -> UEFI_Status,
	create_event:                 rawptr,
	set_timer:                    rawptr,
	wait_for_event:               rawptr,
	signal_event:                 rawptr,
	close_event:                  rawptr,
	check_event:                  rawptr,
	install_protocol_interface:   rawptr,
	reinstall_protocol_interface: rawptr,
	uninstall_protocol_interface: rawptr,
	handle_protocol:              proc "system" (handle: rawptr, protocol: ^UEFI_GUID, interface: ^rawptr) -> UEFI_Status,
	reserved:                     rawptr,
	register_protocol_notify:     rawptr,
	locate_handle:                rawptr,
	locate_device_path:           rawptr,
	install_configuration_table:  rawptr,
	load_image:                   rawptr,
	start_image:                  rawptr,
	exit:                         proc "system" (image: rawptr, status: UEFI_Status, data_size: uint, data: [^]u16) -> UEFI_Status,
	unload_image:                 rawptr,
	exit_boot_services:           rawptr,
	get_next_monotonic_count:     rawptr,
	stall:                        rawptr,
	set_watchdog_timer:           proc "system" (timeout: uint, code: u64, data_size: uint, data: [^]u16) -> UEFI_Status,
	connect_controller:           rawptr,
	disconnect_controller:        rawptr,
	open_protocol:                rawptr,
	close_protocol:               rawptr,
	open_protocol_information:    rawptr,
	protocols_per_handle:         rawptr,
	locate_handle_buffer:         rawptr,
	locate_protocol:              proc "system" (protocol: ^UEFI_GUID, registration: rawptr, interface: ^rawptr) -> UEFI_Status,
}

@(private)
UEFI_Runtime_Services :: struct {
	hdr:                           UEFI_Table_Header,
	get_time:                      rawptr,
	set_time:                      rawptr,
	get_wakeup_time:               rawptr,
	set_wakeup_time:               rawptr,
	set_virtual_address_map:       rawptr,
	convert_pointer:               rawptr,
	get_variable:                  rawptr,
	get_next_variable_name:        rawptr,
	set_variable:                  rawptr,
	get_next_high_monotonic_count: rawptr,
	reset_system:                  proc "system" (kind: u32, status: UEFI_Status, data_size: uint, data: rawptr) -> !,
}

@(private)
UEFI_System_Table :: struct {
	hdr:                   UEFI_Table_Header,
	firmware_vendor:       [^]u16,
	firmware_revision:     u32,
	console_in_handle:     rawptr,
	con_in:                rawptr,
	console_out_handle:    rawptr,
	con_out:               ^UEFI_Simple_Text_Output,
	standard_error_handle: rawptr,
	std_err:               ^UEFI_Simple_Text_Output,
	runtime_services:      ^UEFI_Runtime_Services,
	boot_services:         ^UEFI_Boot_Services,
}

@(private)
UEFI_RNG_Protocol :: struct {
	get_info: rawptr,
	get_rng:  proc "system" (this: ^UEFI_RNG_Protocol, algorithm: ^UEFI_GUID, length: uint, value: [^]u8) -> UEFI_Status,
}

@(private)
UEFI_Loaded_Image :: struct {
	revision:          u32,
	parent_handle:     rawptr,
	system_table:      rawptr,
	device_handle:     rawptr,
	file_path:         rawptr,
	reserved:          rawptr,
	load_options_size: u32,
	load_options:      [^]u16,
}

@(private)
UEFI_Shell_Parameters :: struct {
	argv: [^]cstring16,
	argc: uint,
}

@(private)
UEFI_RNG_PROTOCOL_GUID :: UEFI_GUID{0x3152bca5, 0xeade, 0x433d, {0x86, 0x2e, 0xc0, 0x1c, 0xdc, 0x29, 0x1f, 0x44}}

@(private)
UEFI_LOADED_IMAGE_PROTOCOL_GUID :: UEFI_GUID{0x5b1b31a1, 0x9562, 0x11d2, {0x8e, 0x3f, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b}}

@(private)
UEFI_SHELL_PARAMETERS_PROTOCOL_GUID :: UEFI_GUID{0x752f3136, 0x4e16, 0x4fdc, {0xa2, 0x2a, 0xe5, 0xf4, 0x68, 0x12, 0xf4, 0xca}}

@(private)
UEFI_LOADER_DATA :: 2

@(private) uefi_boot_services:    ^UEFI_Boot_Services
@(private) uefi_runtime_services: ^UEFI_Runtime_Services
@(private) uefi_con_out:          ^UEFI_Simple_Text_Output
@(private) uefi_std_err:          ^UEFI_Simple_Text_Output

@(private)
_uefi_call_on_own_stack :: proc "contextless" (body: proc "contextless" ()) {
	PAGE_SIZE :: 4096
	pages := uint(UEFI_STACK_SIZE + PAGE_SIZE - 1) / PAGE_SIZE
	base: u64
	when ODIN_ARCH == .amd64 {
		if pages > 0 && uefi_boot_services.allocate_pages(0, UEFI_LOADER_DATA, pages, &base) == 0 {
			uefi_call_on_stack(uintptr(base) + uintptr(pages*PAGE_SIZE), body)
			uefi_boot_services.free_pages(base, pages)
			return
		}
	}
	body()
}

@(private)
_uefi_setup :: proc "contextless" (image, system_table: rawptr) {
	st := (^UEFI_System_Table)(system_table)
	uefi_image_handle     = image
	uefi_system_table     = system_table
	uefi_boot_services    = st.boot_services
	uefi_runtime_services = st.runtime_services
	uefi_con_out          = st.con_out
	uefi_std_err          = st.std_err if st.std_err != nil else st.con_out

	uefi_boot_services.set_watchdog_timer(0, 0, 0, nil)
	when ODIN_ARCH == .amd64 && UEFI_ENABLE_AVX {
		uefi_enable_avx()
	}
	uefi_setup_args()
}

@(private)
uefi_handle_protocol :: proc "contextless" (guid: UEFI_GUID, $T: typeid) -> ^T {
	guid := guid
	interface: rawptr
	if uefi_boot_services.handle_protocol(uefi_image_handle, &guid, &interface) != 0 {
		return nil
	}
	return (^T)(interface)
}

@(private="file")
uefi_args_block: [^]byte

@(private="file")
uefi_setup_args :: proc "contextless" () {
	if shell := uefi_handle_protocol(UEFI_SHELL_PARAMETERS_PROTOCOL_GUID, UEFI_Shell_Parameters); shell != nil && shell.argc > 0 {
		args__ = shell.argv[:shell.argc]
		return
	}

	@(static) empty_arg: u16
	@(static) no_args: [1]cstring16
	no_args[0] = cstring16(&empty_arg)
	args__ = no_args[:]

	image := uefi_handle_protocol(UEFI_LOADED_IMAGE_PROTOCOL_GUID, UEFI_Loaded_Image)
	if image == nil || image.load_options == nil {
		return
	}
	options := image.load_options[:image.load_options_size/size_of(u16)]
	argc, text_len := uefi_split_command_line(options, nil, nil)
	if argc == 0 {
		return
	}

	header_len := argc*size_of(cstring16)
	block := ([^]byte)(heap_alloc(header_len + text_len*size_of(u16), zero_memory=false))
	if block == nil {
		return
	}
	argv := ([^]cstring16)(block)
	uefi_split_command_line(options, argv, ([^]u16)(&block[header_len]))
	uefi_args_block = block
	args__ = argv[:argc]
}

@(fini, private="file")
uefi_delete_args :: proc "contextless" () {
	if uefi_args_block != nil {
		heap_free(uefi_args_block)
	}
}

@(private="file")
uefi_split_command_line :: proc "contextless" (line: []u16, argv: [^]cstring16, text: [^]u16) -> (argc, text_len: int) {
	put :: #force_inline proc "contextless" (text: [^]u16, text_len: ^int, c: u16) {
		if text != nil {
			text[text_len^] = c
		}
		text_len^ += 1
	}

	i := 0
	for {
		for i < len(line) && (line[i] == ' ' || line[i] == '\t') {
			i += 1
		}
		if i == len(line) || line[i] == 0 {
			return
		}
		if argv != nil {
			argv[argc] = cstring16(text[text_len:])
		}
		argc += 1

		for in_quotes := false; i < len(line) && line[i] != 0; i += 1 {
			c := line[i]
			if !in_quotes && (c == ' ' || c == '\t') {
				break
			}
			if c == '"' {
				in_quotes = !in_quotes
				continue
			}
			if c == '^' && i+1 < len(line) && line[i+1] != 0 {
				i += 1
				c = line[i]
			}
			put(text, &text_len, c)
		}
		put(text, &text_len, 0)
	}
}

@(private)
_stderr_write :: proc "contextless" (data: []byte) -> (int, _OS_Errno) {
	n, ok := uefi_console_write(data, .Stderr)
	return n, 0 if ok else -1
}

@(private)
_rand_bytes :: proc "contextless" (dst: []byte) {
	@(static) rng: ^UEFI_RNG_Protocol
	if rng == nil {
		guid := UEFI_RNG_PROTOCOL_GUID
		if uefi_boot_services.locate_protocol(&guid, nil, (^rawptr)(&rng)) != 0 || rng == nil {
			panic_contextless("base/runtime: no EFI_RNG_PROTOCOL")
		}
	}
	if len(dst) > 0 && rng->get_rng(nil, uint(len(dst)), raw_data(dst)) != 0 {
		panic_contextless("base/runtime: EFI_RNG_PROTOCOL.GetRNG failed")
	}
}

@(private)
_exit :: proc "contextless" (code: int) -> ! {
	uefi_boot_services.exit(uefi_image_handle, UEFI_Status(code), 0, nil)
	uefi_runtime_services.reset_system(2, UEFI_Status(code), 0, nil)
}
