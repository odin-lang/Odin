package sysinfo

import     "base:intrinsics"
import     "base:runtime"
import     "core:strings"
import     "core:unicode/utf16"
import sys "core:sys/windows"

@(private)
_os_version :: proc (allocator: runtime.Allocator, loc := #caller_location) -> (res: OS_Version, ok: bool) {
	/*
	NOTE(Jeroen):
		`GetVersionEx`  will return 6.2 for Windows 10 unless the program is manifested for Windows 10.
		`RtlGetVersion` will return the true version.

		Rather than include the WinDDK, we ask the kernel directly.
		`HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion` is for the minor build version (Update Build Release)
	*/
	res.platform = .Windows

	osvi: sys.OSVERSIONINFOEXW
	osvi.dwOSVersionInfoSize = size_of(osvi)
	if status := sys.RtlGetVersion(&osvi); status != 0 {
		return res, false
	}

	product_type: sys.Windows_Product_Type
	sys.GetProductInfo(
		osvi.dwMajorVersion,         osvi.dwMinorVersion,
		u32(osvi.wServicePackMajor), u32(osvi.wServicePackMinor),
		&product_type,
	)

	res.os.major     = int(osvi.dwMajorVersion)
	res.os.minor     = int(osvi.dwMinorVersion)
	res.kernel.major = int(osvi.dwMajorVersion)
	res.kernel.minor = int(osvi.dwBuildNumber)

	b := strings.builder_make_none(allocator = allocator, loc = loc)

	strings.write_string(&b, "Windows ")

	switch osvi.dwMajorVersion {
	case 10:
		switch osvi.wProductType {
		case 1: // VER_NT_WORKSTATION:
			if osvi.dwBuildNumber < 22000 {
				strings.write_string(&b, "10 ")
			} else {
				strings.write_string(&b, "11 ")
			}
			format_windows_product_type(&b, product_type)

		case: // Server or Domain Controller
			switch osvi.dwBuildNumber {
			case 14393:
				strings.write_string(&b, "2016 Server")
			case 17763:
				strings.write_string(&b, "2019 Server")
			case 20348:
				strings.write_string(&b, "2022 Server")
			case 26100:
				strings.write_string(&b, "2025 Server")
			case:
				strings.write_string(&b, "Unknown Server")
			}
		}

	case 6:
		switch osvi.dwMinorVersion {
		case 0:
			switch osvi.wProductType {
			case 1: // VER_NT_WORKSTATION
				strings.write_string(&b, "Vista ")
				format_windows_product_type(&b, product_type)
			case:
				strings.write_string(&b, "Server 2008")
			}

		case 1:
			switch osvi.wProductType {
			case 1: // VER_NT_WORKSTATION:
				strings.write_string(&b, "7 ")
				format_windows_product_type(&b, product_type)
			case:
				strings.write_string(&b, "Server 2008 R2")
			}

		case 2:
			switch osvi.wProductType {
			case 1: // VER_NT_WORKSTATION:
				strings.write_string(&b, "8 ")
				format_windows_product_type(&b, product_type)
			case:
				strings.write_string(&b, "Server 2012")
			}

		case 3:
			switch osvi.wProductType {
			case 1: // VER_NT_WORKSTATION:
				strings.write_string(&b, "8.1 ")
				format_windows_product_type(&b, product_type)
			case:
				strings.write_string(&b, "Server 2012 R2")
			}
		}

	case 5:
		switch osvi.dwMinorVersion {
		case 0:
			strings.write_string(&b, "2000")
		case 1:
			strings.write_string(&b, "XP")
		case 2:
			strings.write_string(&b, "Server 2003")
		}
	}

	// Grab DisplayVersion
	release_start, release_end := format_display_version(&b)

	// Grab build number and UBR
	res.kernel.patch = format_build_number(&b, int(osvi.dwBuildNumber))

	// Finish the string
	res.full = strings.to_string(b)
	res.release = res.full[release_start:release_end]

	format_windows_product_type :: proc (b: ^strings.Builder, prod_type: sys.Windows_Product_Type) {
		name: string
		#partial switch prod_type {
		case .ULTIMATE:                                  name = "Ultimate"
		case .HOME_BASIC:                                name = "Home Basic"
		case .HOME_PREMIUM:                              name = "Home Premium"
		case .ENTERPRISE:                                name = "Enterprise"
		case .HOME_BASIC_N:                              name = "Home Basic N"
		case .BUSINESS:                                  name = "Business"
		case .STANDARD_SERVER:                           name = "Server Standard"
		case .DATACENTER_SERVER:                         name = "Server Datacenter"
		case .SMALLBUSINESS_SERVER:                      name = "Small Business Server"
		case .ENTERPRISE_SERVER:                         name = "Server Enterprise"
		case .STARTER:                                   name = "Starter"
		case .DATACENTER_SERVER_CORE:                    name = "Server Datacenter (core installation)"
		case .STANDARD_SERVER_CORE:                      name = "Server Standard (core installation)"
		case .ENTERPRISE_SERVER_CORE:                    name = "Server Enterprise (core installation)"
		case .ENTERPRISE_SERVER_IA64:                    name = "Server Enterprise for Itanium-based Systems"
		case .BUSINESS_N:                                name = "Business N"
		case .WEB_SERVER:                                name = "Web Server"
		case .CLUSTER_SERVER:                            name = "HPC Edition"
		case .HOME_SERVER:                               name = "Home Server"
		case .STORAGE_EXPRESS_SERVER:                    name = "Storage Server Express"
		case .STORAGE_STANDARD_SERVER:                   name = "Storage Server Standard"
		case .STORAGE_WORKGROUP_SERVER:                  name = "Storage Server Workgroup"
		case .STORAGE_ENTERPRISE_SERVER:                 name = "Storage Server Enterprise"
		case .SERVER_FOR_SMALLBUSINESS:                  name = "Server for Essential Server Solutions"
		case .SMALLBUSINESS_SERVER_PREMIUM:              name = "Small Business Server Premium"
		case .HOME_PREMIUM_N:                            name = "Home Premium N"
		case .ENTERPRISE_N:                              name = "Enterprise N"
		case .ULTIMATE_N:                                name = "Ultimate N"
		case .WEB_SERVER_CORE:                           name = "Web Server (core installation)"
		case .MEDIUMBUSINESS_SERVER_MANAGEMENT:          name = "Essential Business Server Management Server"
		case .MEDIUMBUSINESS_SERVER_SECURITY:            name = "Essential Business Server Security Server"
		case .MEDIUMBUSINESS_SERVER_MESSAGING:           name = "Essential Business Server Messaging Server"
		case .SERVER_FOUNDATION:                         name = "Server Foundation"
		case .HOME_PREMIUM_SERVER:                       name = "Home Server 2011"
		case .SERVER_FOR_SMALLBUSINESS_V:                name = "Server for Essential Server Solutions without Hyper-V"
		case .STANDARD_SERVER_V:                         name = "Server Standard without Hyper-V"
		case .DATACENTER_SERVER_V:                       name = "Server Datacenter without Hyper-V"
		case .ENTERPRISE_SERVER_V:                       name = "Server Enterprise without Hyper-V"
		case .DATACENTER_SERVER_CORE_V:                  name = "Server Datacenter without Hyper-V (core installation)"
		case .STANDARD_SERVER_CORE_V:                    name = "Server Standard without Hyper-V (core installation)"
		case .ENTERPRISE_SERVER_CORE_V:                  name = "Server Enterprise without Hyper-V (core installation)"
		case .HYPERV:                                    name = "Hyper-V Server"
		case .STORAGE_EXPRESS_SERVER_CORE:               name = "Storage Server Express (core installation)"
		case .STORAGE_STANDARD_SERVER_CORE:              name = "Storage Server Standard (core installation)"
		case .STORAGE_WORKGROUP_SERVER_CORE:             name = "Storage Server Workgroup (core installation)"
		case .STORAGE_ENTERPRISE_SERVER_CORE:            name = "Storage Server Enterprise (core installation)"
		case .STARTER_N:                                 name = "Starter N"
		case .PROFESSIONAL:                              name = "Pro"
		case .PROFESSIONAL_N:                            name = "Pro N"
		case .SB_SOLUTION_SERVER:                        name = "Small Business Server 2011 Essentials"
		case .SERVER_FOR_SB_SOLUTIONS:                   name = "Server for SB Solutions"
		case .STANDARD_SERVER_SOLUTIONS:                 name = "Server Solutions Premium"
		case .STANDARD_SERVER_SOLUTIONS_CORE:            name = "Server Solutions Premium (core installation)"
		case .SB_SOLUTION_SERVER_EM:                     name = "Server for SB Solutions EM"
		case .SERVER_FOR_SB_SOLUTIONS_EM:                name = "Server for SB Solutions EM"
		case .SOLUTION_EMBEDDEDSERVER:                   name = "MultiPoint Server"
		case .SOLUTION_EMBEDDEDSERVER_CORE:              name = "MultiPoint Server (core installation)"
		case .PROFESSIONAL_EMBEDDED:                     name = "Professional Embedded"
		case .ESSENTIALBUSINESS_SERVER_MGMT:             name = "Essential Server Solution Management"
		case .ESSENTIALBUSINESS_SERVER_ADDL:             name = "Essential Server Solution Additional"
		case .ESSENTIALBUSINESS_SERVER_MGMTSVC:          name = "Essential Server Solution Management SVC"
		case .ESSENTIALBUSINESS_SERVER_ADDLSVC:          name = "Essential Server Solution Additional SVC"
		case .SMALLBUSINESS_SERVER_PREMIUM_CORE:         name = "Small Business Server Premium (core installation)"
		case .CLUSTER_SERVER_V:                          name = "Server Hyper Core V"
		case .EMBEDDED:                                  name = "Embedded"
		case .STARTER_E:                                 name = "Starter E"
		case .HOME_BASIC_E:                              name = "Home Basic E"
		case .HOME_PREMIUM_E:                            name = "Home Premium E"
		case .PROFESSIONAL_E:                            name = "Pro E"
		case .ENTERPRISE_E:                              name = "Enterprise E"
		case .ULTIMATE_E:                                name = "Ultimate E"
		case .ENTERPRISE_EVALUATION:                     name = "Enterprise Evaluation"
		case .MULTIPOINT_STANDARD_SERVER:                name = "MultiPoint Server Standard"
		case .MULTIPOINT_PREMIUM_SERVER:                 name = "MultiPoint Server Premium"
		case .STANDARD_EVALUATION_SERVER:                name = "Server Standard Evaluation"
		case .DATACENTER_EVALUATION_SERVER:              name = "Server Datacenter Evaluation"
		case .ENTERPRISE_N_EVALUATION:                   name = "Enterprise N Evaluation"
		case .EMBEDDED_AUTOMOTIVE:                       name = "Embedded Automotive"
		case .EMBEDDED_INDUSTRY_A:                       name = "Embedded Industry A"
		case .THINPC:                                    name = "Thin PC"
		case .EMBEDDED_A:                                name = "Embedded A"
		case .EMBEDDED_INDUSTRY:                         name = "Embedded Industry"
		case .EMBEDDED_E:                                name = "Embedded E"
		case .EMBEDDED_INDUSTRY_E:                       name = "Embedded Industry E"
		case .EMBEDDED_INDUSTRY_A_E:                     name = "Embedded Industry A E"
		case .STORAGE_WORKGROUP_EVALUATION_SERVER:       name = "Storage Server Workgroup Evaluation"
		case .STORAGE_STANDARD_EVALUATION_SERVER:        name = "Storage Server Standard Evaluation"
		case .CORE_ARM:                                  name = "RT"
		case .CORE_N:                                    name = "Home N"
		case .CORE_COUNTRYSPECIFIC:                      name = "Home China"
		case .CORE_SINGLELANGUAGE:                       name = "Home Single Language"
		case .CORE:                                      name = "Home"
		case .PROFESSIONAL_WMC:                          name = "Pro with Media Center"
		case .MOBILE_CORE:                               name = "Mobile"
		case .EMBEDDED_INDUSTRY_EVAL:                    name = "Embedded Industry Evaluation"
		case .EMBEDDED_INDUSTRY_E_EVAL:                  name = "Embedded Industry E Evaluation"
		case .EMBEDDED_EVAL:                             name = "Embedded Evaluation"
		case .EMBEDDED_E_EVAL:                           name = "Embedded E Evaluation"
		case .NANO_SERVER:                               name = "Nano Server"
		case .CLOUD_STORAGE_SERVER:                      name = "Cloud Storage Server"
		case .CORE_CONNECTED:                            name = "Home Connected"
		case .PROFESSIONAL_STUDENT:                      name = "Pro Student"
		case .CORE_CONNECTED_N:                          name = "Home Connected N"
		case .PROFESSIONAL_STUDENT_N:                    name = "Pro Student N"
		case .CORE_CONNECTED_SINGLELANGUAGE:             name = "Home Connected Single Language"
		case .CORE_CONNECTED_COUNTRYSPECIFIC:            name = "Home Connected China"
		case .CONNECTED_CAR:                             name = "Connected Car"
		case .INDUSTRY_HANDHELD:                         name = "Embedded Handheld"
		case .PPI_PRO:                                   name = "Team"
		case .ARM64_SERVER:                              name = "Server ARM64"
		case .EDUCATION:                                 name = "Education"
		case .EDUCATION_N:                               name = "Education N"
		case .IOTUAP:                                    name = "IoT Core"
		case .CLOUD_HOST_INFRASTRUCTURE_SERVER:          name = "Cloud Host Infrastructure Server"
		case .ENTERPRISE_S:                              name = "Enterprise LTSC"
		case .ENTERPRISE_S_N:                            name = "Enterprise LTSC N"
		case .PROFESSIONAL_S:                            name = "Pro S"
		case .PROFESSIONAL_S_N:                          name = "Pro S N"
		case .ENTERPRISE_S_EVALUATION:                   name = "Enterprise LTSC Evaluation"
		case .ENTERPRISE_S_N_EVALUATION:                 name = "Enterprise LTSC N Evaluation"
		case .IOTUAPCOMMERCIAL:                          name = "IoT Core Commercial"
		case .MOBILE_ENTERPRISE:                         name = "Mobile Enterprise"
		case .HOLOGRAPHIC:                               name = "Holographic"
		case .HOLOGRAPHIC_BUSINESS:                      name = "Holographic for Business"
		case .PRO_SINGLE_LANGUAGE:                       name = "Pro Single Language"
		case .PRO_CHINA:                                 name = "Pro China"
		case .ENTERPRISE_SUBSCRIPTION:                   name = "Enterprise Subscription"
		case .ENTERPRISE_SUBSCRIPTION_N:                 name = "Enterprise Subscription N"
		case .DATACENTER_NANO_SERVER:                    name = "Server Datacenter (Nano Server installation)"
		case .STANDARD_NANO_SERVER:                      name = "Server Standard (Nano Server installation)"
		case .DATACENTER_A_SERVER_CORE:                  name = "Server Datacenter, Semi-Annual Channel (core installation)"
		case .STANDARD_A_SERVER_CORE:                    name = "Server Standard, Semi-Annual Channel (core installation)"
		case .DATACENTER_WS_SERVER_CORE:                 name = "Server Datacenter (Server Core installation)"
		case .STANDARD_WS_SERVER_CORE:                   name = "Server Standard (Server Core installation)"
		case .UTILITY_VM:                                name = "Utility VM"
		case .DATACENTER_EVALUATION_SERVER_CORE:         name = "Server Datacenter Evaluation (core installation)"
		case .STANDARD_EVALUATION_SERVER_CORE:           name = "Server Standard Evaluation (core installation)"
		case .PRO_WORKSTATION:                           name = "Pro for Workstations"
		case .PRO_WORKSTATION_N:                         name = "Pro for Workstations N"
		case .PRO_FOR_EDUCATION:                         name = "Pro Education"
		case .PRO_FOR_EDUCATION_N:                       name = "Pro Education N"
		case .AZURE_SERVER_CORE:                         name = "Azure Server Core"
		case .AZURE_NANO_SERVER:                         name = "Azure Nano Server"
		case .ENTERPRISEG:                               name = "Enterprise G"
		case .ENTERPRISEGN:                              name = "Enterprise G N"
		case .SERVERRDSH:                                name = "Enterprise multi-session"
		case .CLOUD:                                     name = "S"
		case .CLOUDN:                                    name = "S N"
		case .HUBOS:                                     name = "Hub OS"
		case .ONECOREUPDATEOS:                           name = "OneCore Update OS"
		case .CLOUDE:                                    name = "Cloud E"
		case .IOTOS:                                     name = "IoT OS"
		case .CLOUDEN:                                   name = "Cloud E N"
		case .IOTEDGEOS:                                 name = "IoT Edge OS"
		case .IOTENTERPRISE:                             name = "IoT Enterprise"
		case .LITE:                                      name = "Lite"
		case .IOTENTERPRISE_S:                           name = "IoT Enterprise LTSC"
		case .XBOX_SYSTEMOS:                             name = "Xbox System OS"
		case .XBOX_GAMEOS:                               name = "Xbox Game OS"
		case .XBOX_ERAOS:                                name = "Xbox ERA OS"
		case .XBOX_DURANGOHOSTOS:                        name = "Xbox Durango Host OS"
		case .XBOX_SCARLETTHOSTOS:                       name = "Xbox Scarlett Host OS"
		case .XBOX_KEYSTONE:                             name = "Xbox Keystone"
		case .AZURE_SERVER_CLOUDHOST:                    name = "Azure Server Cloud Host"
		case .AZURE_SERVER_CLOUDMOS:                     name = "Azure Server Cloud MOS"
		case .CLOUDEDITIONN:                             name = "SE N"
		case .CLOUDEDITION:                              name = "SE"
		case .VALIDATION:                                name = "Validation"
		case .IOTENTERPRISESK:                           name = "IoT Enterprise Subscription LTSC"
		case .IOTENTERPRISEK:                            name = "IoT Enterprise Subscription"
		case .IOTENTERPRISESEVAL:                        name = "IoT Enterprise LTSC Evaluation"
		case .AZURE_SERVER_AGENTBRIDGE:                  name = "Azure Server Agent Bridge"
		case .AZURE_SERVER_NANOHOST:                     name = "Azure Server Nano Host"
		case .WNC:                                       name = "WNC"
		case .AZURESTACKHCI_SERVER_CORE:                 name = "Azure Stack HCI"
		case .DATACENTER_SERVER_AZURE_EDITION:           name = "Server Datacenter: Azure Edition"
		case .DATACENTER_SERVER_CORE_AZURE_EDITION:      name = "Server Datacenter: Azure Edition (core installation)"
		case .DATACENTER_WS_SERVER_CORE_AZURE_EDITION:   name = "Server Datacenter: Azure Edition (Server Core installation)"
		case .UNLICENSED:                                name = "Unlicensed"
		case:
			strings.write_string(b, "Unknown Edition (0x")
			strings.write_u64(b, u64(prod_type), 16)
			strings.write_byte(b, ')')
			return
		}
		strings.write_string(b, name)
	}

	// Grab Windows DisplayVersion (like 20H02)
	format_display_version :: proc (b: ^strings.Builder) -> (start, end: int) {
		scratch: [512]u8

		if dv, ok := read_reg_string(
			sys.HKEY_LOCAL_MACHINE,
			"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion",
			"DisplayVersion",
			scratch[:],
		); ok {
			strings.write_string(b, " (version: ")
			start = strings.builder_len(b^)
			strings.write_string(b, dv)
			end = strings.builder_len(b^)
			strings.write_rune(b, ')')
		}
		return
	}

	// Grab build number and UBR
	format_build_number :: proc (b: ^strings.Builder, major_build: int) -> (ubr: int) {
		if res, ok := read_reg_i32(
			sys.HKEY_LOCAL_MACHINE,
			"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion",
			"UBR",
		); ok {
			ubr = int(res)
			strings.write_string(b, ", build: ")
			strings.write_int(b, major_build)
			strings.write_rune(b, '.')
			strings.write_int(b, ubr)
		}
		return
	}

	return res, true
}

@(private)
_ram_stats :: proc "contextless" () -> (total_ram, free_ram, total_swap, free_swap: i64, ok: bool) {
	state: sys.MEMORYSTATUSEX

	state.dwLength = size_of(state)
	if ok := sys.GlobalMemoryStatusEx(&state); !ok {
		return
	}

	total_ram  = i64(state.ullTotalPhys)
	free_ram   = i64(state.ullAvailPhys)
	total_swap = i64(state.ullTotalPageFile)
	free_swap  = i64(state.ullAvailPageFile)
	ok         = true

	return
}

_iterate_gpus :: proc(it: ^GPU_Iterator, minimum_vram := i64(256 * 1024 * 1024)) -> (gpu: GPU, index: int, ok: bool) {
	GPU_ROOT_KEY :: `SYSTEM\ControlSet001\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}`

	defer it.index += 1

	gpu_key: sys.HKEY
	if status := sys.RegOpenKeyExW(
		sys.HKEY_LOCAL_MACHINE,
		GPU_ROOT_KEY,
		0,
		sys.KEY_ENUMERATE_SUB_KEYS,
		&gpu_key,
	); status != i32(sys.ERROR_SUCCESS) {
		return {}, it.index, false
	}
	defer sys.RegCloseKey(gpu_key)

	buf_wstring: [100]u16
	buf_len := u32(len(buf_wstring))
	buf_key:     [4 * len(buf_wstring)]u8
	buf_leaf:    [100]u8
	leaf:        string

	gpu_loop: {
		defer it._index += 1

		if status := sys.RegEnumKeyW(
			gpu_key,
			auto_cast it._index,
			&buf_wstring[0],
			buf_len,
		); status != i32(sys.ERROR_SUCCESS) {
			return {}, it.index, false
		}

		utf16.decode_to_utf8(buf_leaf[:], buf_wstring[:])
		leaf = string(cstring(&buf_leaf[0]))

		// Skip leaves that are not of the form 000x
		if is_integer(leaf) {
			break gpu_loop
		}
	}

	n := copy(buf_key[:], GPU_ROOT_KEY)
	buf_key[n] = '\\'
	copy(buf_key[n+1:], leaf)

	key_len := len(GPU_ROOT_KEY) + len(leaf) + 1

	utf16.encode_string(buf_wstring[:], string(buf_key[:key_len]))
	key := cstring16(&buf_wstring[0])

	// Determine if this is a real GPU, or perhaps a screen mirroring or RDP driver
	// Real devices tend to have more than 256 MiB of VRAM
	gpu.vram, _ = read_reg_i64   (sys.HKEY_LOCAL_MACHINE, key, "HardwareInformation.qwMemorySize")
	if gpu.vram < minimum_vram {
		return
	}

	// Real devices tend to have a matching PCI device
	matching,   _ := read_reg_string(sys.HKEY_LOCAL_MACHINE, key, "MatchingDeviceId", it._buffer[:100])
	if !strings.has_prefix(matching, "PCI\\VEN") {
		return
	}

	gpu.vendor, _ = read_reg_string(sys.HKEY_LOCAL_MACHINE, key, "ProviderName",  it._buffer[  0:][:100])
	gpu.model,  _ = read_reg_string(sys.HKEY_LOCAL_MACHINE, key, "DriverDesc",    it._buffer[100:][:100])
	gpu.driver, _ = read_reg_string(sys.HKEY_LOCAL_MACHINE, key, "DriverVersion", it._buffer[200:][:100])

	return gpu, it.index, true
}

@(private)
read_reg_string :: proc "contextless" (hkey: sys.HKEY, subkey, val: cstring16, res_buf: []u8) -> (res: string, ok: bool) {
	if len(subkey) == 0 || len(val) == 0 {
		return
	}

	buf_utf16: [1024]u16

	result_size := sys.DWORD(size_of(buf_utf16))
	status := sys.RegGetValueW(
		hkey,
		subkey,
		val,
		sys.RRF_RT_REG_SZ,
		nil,
		raw_data(buf_utf16[:]),
		&result_size,
	)
	if status != 0 {
		// Couldn't retrieve string
		return
	}

	utf16.decode_to_utf8(res_buf[:], buf_utf16[:result_size / size_of(u16)])
	res = string(cstring(&res_buf[0]))
	return res, true
}

@(private)
read_reg_i32 :: proc "contextless" (hkey: sys.HKEY, subkey, val: cstring16) -> (res: i32, ok: bool) {
	if len(subkey) == 0 || len(val) == 0 {
		return
	}

	result_size := sys.DWORD(size_of(i32))
	status := sys.RegGetValueW(
		hkey,
		subkey,
		val,
		sys.RRF_RT_REG_DWORD,
		nil,
		&res,
		&result_size,
	)
	return res, status == 0
}

@(private)
read_reg_i64 :: proc "contextless" (hkey: sys.HKEY, subkey, val: cstring16) -> (res: i64, ok: bool) {
	if len(subkey) == 0 || len(val) == 0 {
		return
	}

	result_size := sys.DWORD(size_of(i64))
	status := sys.RegGetValueW(
		hkey,
		subkey,
		val,
		sys.RRF_RT_REG_QWORD,
		nil,
		&res,
		&result_size,
	)
	return res, status == 0
}

@(private)
is_integer :: proc "contextless" (s: string) -> (ok: bool) {
	if s == "" {
		return
	}

	ok = true

	for r in s {
		switch r {
		case '0'..='9': continue
		case: return false
		}
	}
	return
}