/*
	Gather and print platform and version info to help with reporting Odin bugs.
*/

#if defined(GB_SYSTEM_LINUX)
	#include <sys/utsname.h>
	#include <sys/sysinfo.h>
#endif

#if defined(GB_SYSTEM_OSX)
	#include <sys/sysctl.h>
#endif

#if defined(GB_SYSTEM_OPENBSD) || defined(GB_SYSTEM_NETBSD)
	#include <sys/sysctl.h>
	#include <sys/utsname.h>
#endif

#if defined(GB_SYSTEM_FREEBSD)
	#include <sys/sysctl.h>
#endif

/*
	NOTE(Jeroen): This prints the Windows product edition only, to be called from `print_platform_details`.
*/
#if defined(GB_SYSTEM_WINDOWS)
gb_internal void report_windows_product_type(DWORD ProductType) {
	struct Windows_Product_Type { DWORD id; char const *name; };
	Windows_Product_Type const product_types[] = {
		{0x00000001, "Ultimate"},
		{0x00000002, "Home Basic"},
		{0x00000003, "Home Premium"},
		{0x00000004, "Enterprise"},
		{0x00000005, "Home Basic N"},
		{0x00000006, "Business"},
		{0x00000007, "Server Standard"},
		{0x00000008, "Server Datacenter"},
		{0x00000009, "Small Business Server"},
		{0x0000000A, "Server Enterprise"},
		{0x0000000B, "Starter"},
		{0x0000000C, "Server Datacenter (core installation)"},
		{0x0000000D, "Server Standard (core installation)"},
		{0x0000000E, "Server Enterprise (core installation)"},
		{0x0000000F, "Server Enterprise for Itanium-based Systems"},
		{0x00000010, "Business N"},
		{0x00000011, "Web Server"},
		{0x00000012, "HPC Edition"},
		{0x00000013, "Home Server"},
		{0x00000014, "Storage Server Express"},
		{0x00000015, "Storage Server Standard"},
		{0x00000016, "Storage Server Workgroup"},
		{0x00000017, "Storage Server Enterprise"},
		{0x00000018, "Server for Essential Server Solutions"},
		{0x00000019, "Small Business Server Premium"},
		{0x0000001A, "Home Premium N"},
		{0x0000001B, "Enterprise N"},
		{0x0000001C, "Ultimate N"},
		{0x0000001D, "Web Server (core installation)"},
		{0x0000001E, "Essential Business Server Management Server"},
		{0x0000001F, "Essential Business Server Security Server"},
		{0x00000020, "Essential Business Server Messaging Server"},
		{0x00000021, "Server Foundation"},
		{0x00000022, "Home Server 2011"},
		{0x00000023, "Server for Essential Server Solutions without Hyper-V"},
		{0x00000024, "Server Standard without Hyper-V"},
		{0x00000025, "Server Datacenter without Hyper-V"},
		{0x00000026, "Server Enterprise without Hyper-V"},
		{0x00000027, "Server Datacenter without Hyper-V (core installation)"},
		{0x00000028, "Server Standard without Hyper-V (core installation)"},
		{0x00000029, "Server Enterprise without Hyper-V (core installation)"},
		{0x0000002A, "Hyper-V Server"},
		{0x0000002B, "Storage Server Express (core installation)"},
		{0x0000002C, "Storage Server Standard (core installation)"},
		{0x0000002D, "Storage Server Workgroup (core installation)"},
		{0x0000002E, "Storage Server Enterprise (core installation)"},
		{0x0000002F, "Starter N"},
		{0x00000030, "Pro"},
		{0x00000031, "Pro N"},
		{0x00000032, "Small Business Server 2011 Essentials"},
		{0x00000033, "Server for SB Solutions"},
		{0x00000034, "Server Solutions Premium"},
		{0x00000035, "Server Solutions Premium (core installation)"},
		{0x00000036, "Server for SB Solutions EM"},
		{0x00000037, "Server for SB Solutions EM"},
		{0x00000038, "MultiPoint Server"},
		{0x00000039, "MultiPoint Server (core installation)"},
		{0x0000003A, "Professional Embedded"},
		{0x0000003B, "Essential Server Solution Management"},
		{0x0000003C, "Essential Server Solution Additional"},
		{0x0000003D, "Essential Server Solution Management SVC"},
		{0x0000003E, "Essential Server Solution Additional SVC"},
		{0x0000003F, "Small Business Server Premium (core installation)"},
		{0x00000040, "Server Hyper Core V"},
		{0x00000041, "Embedded"},
		{0x00000042, "Starter E"},
		{0x00000043, "Home Basic E"},
		{0x00000044, "Home Premium E"},
		{0x00000045, "Pro E"},
		{0x00000046, "Enterprise E"},
		{0x00000047, "Ultimate E"},
		{0x00000048, "Enterprise Evaluation"},
		{0x0000004C, "MultiPoint Server Standard"},
		{0x0000004D, "MultiPoint Server Premium"},
		{0x0000004F, "Server Standard Evaluation"},
		{0x00000050, "Server Datacenter Evaluation"},
		{0x00000054, "Enterprise N Evaluation"},
		{0x00000055, "Embedded Automotive"},
		{0x00000056, "Embedded Industry A"},
		{0x00000057, "Thin PC"},
		{0x00000058, "Embedded A"},
		{0x00000059, "Embedded Industry"},
		{0x0000005A, "Embedded E"},
		{0x0000005B, "Embedded Industry E"},
		{0x0000005C, "Embedded Industry A E"},
		{0x0000005F, "Storage Server Workgroup Evaluation"},
		{0x00000060, "Storage Server Standard Evaluation"},
		{0x00000061, "RT"},
		{0x00000062, "Home N"},
		{0x00000063, "Home China"},
		{0x00000064, "Home Single Language"},
		{0x00000065, "Home"},
		{0x00000067, "Pro with Media Center"},
		{0x00000068, "Mobile"},
		{0x00000069, "Embedded Industry Evaluation"},
		{0x0000006A, "Embedded Industry E Evaluation"},
		{0x0000006B, "Embedded Evaluation"},
		{0x0000006C, "Embedded E Evaluation"},
		{0x0000006D, "Nano Server"},
		{0x0000006E, "Cloud Storage Server"},
		{0x0000006F, "Home Connected"},
		{0x00000070, "Pro Student"},
		{0x00000071, "Home Connected N"},
		{0x00000072, "Pro Student N"},
		{0x00000073, "Home Connected Single Language"},
		{0x00000074, "Home Connected China"},
		{0x00000075, "Connected Car"},
		{0x00000076, "Embedded Handheld"},
		{0x00000077, "Team"},
		{0x00000078, "Server ARM64"},
		{0x00000079, "Education"},
		{0x0000007A, "Education N"},
		{0x0000007B, "IoT Core"},
		{0x0000007C, "Cloud Host Infrastructure Server"},
		{0x0000007D, "Enterprise LTSC"},
		{0x0000007E, "Enterprise LTSC N"},
		{0x0000007F, "Pro S"},
		{0x00000080, "Pro S N"},
		{0x00000081, "Enterprise LTSC Evaluation"},
		{0x00000082, "Enterprise LTSC N Evaluation"},
		{0x00000083, "IoT Core Commercial"},
		{0x00000085, "Mobile Enterprise"},
		{0x00000087, "Holographic"},
		{0x00000088, "Holographic for Business"},
		{0x0000008A, "Pro Single Language"},
		{0x0000008B, "Pro China"},
		{0x0000008C, "Enterprise Subscription"},
		{0x0000008D, "Enterprise Subscription N"},
		{0x0000008F, "Server Datacenter (Nano Server installation)"},
		{0x00000090, "Server Standard (Nano Server installation)"},
		{0x00000091, "Server Datacenter, Semi-Annual Channel (core installation)"},
		{0x00000092, "Server Standard, Semi-Annual Channel (core installation)"},
		{0x00000093, "Server Datacenter (Server Core installation)"},
		{0x00000094, "Server Standard (Server Core installation)"},
		{0x00000095, "Utility VM"},
		{0x0000009F, "Server Datacenter Evaluation (core installation)"},
		{0x000000A0, "Server Standard Evaluation (core installation)"},
		{0x000000A1, "Pro for Workstations"},
		{0x000000A2, "Pro for Workstations N"},
		{0x000000A4, "Pro Education"},
		{0x000000A5, "Pro Education N"},
		{0x000000A8, "Azure Server Core"},
		{0x000000A9, "Azure Nano Server"},
		{0x000000AB, "Enterprise G"},
		{0x000000AC, "Enterprise G N"},
		{0x000000AF, "Enterprise multi-session"},
		{0x000000B2, "S"},
		{0x000000B3, "S N"},
		{0x000000B4, "Hub OS"},
		{0x000000B6, "OneCore Update OS"},
		{0x000000B7, "Cloud E"},
		{0x000000B9, "IoT OS"},
		{0x000000BA, "Cloud E N"},
		{0x000000BB, "IoT Edge OS"},
		{0x000000BC, "IoT Enterprise"},
		{0x000000BD, "Lite"},
		{0x000000BF, "IoT Enterprise LTSC"},
		{0x000000C0, "Xbox System OS"},
		{0x000000C2, "Xbox Game OS"},
		{0x000000C3, "Xbox ERA OS"},
		{0x000000C4, "Xbox Durango Host OS"},
		{0x000000C5, "Xbox Scarlett Host OS"},
		{0x000000C6, "Xbox Keystone"},
		{0x000000C7, "Azure Server Cloud Host"},
		{0x000000C8, "Azure Server Cloud MOS"},
		{0x000000CA, "SE N"},
		{0x000000CB, "SE"},
		{0x000000CC, "Validation"},
		{0x000000CD, "IoT Enterprise Subscription LTSC"},
		{0x000000CE, "IoT Enterprise Subscription"},
		{0x000000CF, "IoT Enterprise LTSC Evaluation"},
		{0x000000D0, "Azure Server Agent Bridge"},
		{0x000000D1, "Azure Server Nano Host"},
		{0x000000D2, "WNC"},
		{0x00000196, "Azure Stack HCI"},
		{0x00000197, "Server Datacenter: Azure Edition"},
		{0x00000198, "Server Datacenter: Azure Edition (core installation)"},
		{0x00000199, "Server Datacenter: Azure Edition (Server Core installation)"},
		{0xABCDABCD, "Unlicensed"},
	};

	for (auto const &product_type : product_types) {
		if (product_type.id == ProductType) {
			gb_printf("%s", product_type.name);
			return;
		}
	}
	gb_printf("Unknown Edition (0x%x)", cast(unsigned)ProductType);
}
#endif

gb_internal void report_cpu_info() {
	gb_printf("\tCPU:     ");

	#if defined(GB_CPU_X86)

	/*
		Get extended leaf info
	*/
	int cpu[4];

	odin_cpuid(0x80000000, &cpu[0]);
	int number_of_extended_ids = cpu[0];

	int brand[0x12] = {};

	/*
		Read CPU brand if supported.
	*/
	if (number_of_extended_ids >= 0x80000004) {
		odin_cpuid(0x80000002, &brand[0]);
		odin_cpuid(0x80000003, &brand[4]);
		odin_cpuid(0x80000004, &brand[8]);

		/*
			Some CPUs like `      Intel(R) Xeon(R) CPU E5-1650 v2 @ 3.50GHz` may include leading spaces. Trim them.
		*/
		char * brand_name = (char *)&brand[0];
		for (; brand_name[0] == ' '; brand_name++) {}

		gb_printf("%s\n", brand_name);
	} else {
		gb_printf("Unable to retrieve.\n");
	}

	#elif defined(GB_CPU_ARM)
		bool generic = true;

		#if defined(GB_SYSTEM_OSX)
			char cpu_name[128] = {};	
			size_t cpu_name_size = 128;
			if (sysctlbyname("machdep.cpu.brand_string", &cpu_name, &cpu_name_size, nullptr, 0) == 0) {
				generic = false;
				gb_printf("%s\n", (char *)&cpu_name[0]);
			}
		#endif

		if (generic) {
			/*
				TODO(Jeroen): On *nix, perhaps query `/proc/cpuinfo`.
			*/
			#if defined(GB_ARCH_64_BIT)
				gb_printf("ARM64\n");
			#else
				gb_printf("ARM\n");
			#endif
		}
	#elif defined(GB_CPU_RISCV)
		#if defined(GB_ARCH_64_BIT)
			gb_printf("RISCV64\n");
		#else
			gb_printf("RISCV32\n");
		#endif
	#else
		gb_printf("Unknown\n");
	#endif
}

/*
	Report the amount of installed RAM.
*/
gb_internal void report_ram_info() {
	gb_printf("\tRAM:     ");

	#if defined(GB_SYSTEM_WINDOWS)
		MEMORYSTATUSEX statex;
		statex.dwLength = sizeof(statex);
		GlobalMemoryStatusEx (&statex);

		gb_printf("%lld MiB\n", statex.ullTotalPhys / gb_megabytes(1));

	#elif defined(GB_SYSTEM_LINUX)
		/*
			Retrieve RAM info using `sysinfo()`, 
		*/
		struct sysinfo info;
		int result = sysinfo(&info);

		if (result == 0x0) {
			gb_printf("%lu MiB\n", (unsigned long)(info.totalram * info.mem_unit / gb_megabytes(1)));
		} else {
			gb_printf("Unknown.\n");
		}
	#elif defined(GB_SYSTEM_OSX)
		uint64_t ram_amount;
		size_t   val_size = sizeof(ram_amount);

		int mibs[] = { CTL_HW, HW_MEMSIZE };
		if (sysctl(mibs, 2, &ram_amount, &val_size, NULL, 0) != -1) {
			gb_printf("%lld MiB\n", ram_amount / gb_megabytes(1));
		}
	#elif defined(GB_SYSTEM_NETBSD)
		uint64_t ram_amount;
		size_t   val_size = sizeof(ram_amount);

		int mibs[] = { CTL_HW, HW_PHYSMEM64 };
		if (sysctl(mibs, 2, &ram_amount, &val_size, NULL, 0) != -1) {
			gb_printf("%lu MiB\n", ram_amount / gb_megabytes(1));
		}
	#elif defined(GB_SYSTEM_OPENBSD)
		uint64_t ram_amount;
		size_t   val_size = sizeof(ram_amount);

		int mibs[] = { CTL_HW, HW_PHYSMEM64 };
		if (sysctl(mibs, 2, &ram_amount, &val_size, NULL, 0) != -1) {
			gb_printf("%lld MiB\n", ram_amount / gb_megabytes(1));
		}
	#elif defined(GB_SYSTEM_FREEBSD)
		uint64_t ram_amount;
		size_t   val_size = sizeof(ram_amount);

		int mibs[] = { CTL_HW, HW_PHYSMEM };
		if (sysctl(mibs, 2, &ram_amount, &val_size, NULL, 0) != -1) {
			gb_printf("%lu MiB\n", ram_amount / gb_megabytes(1));
		}
	#else
		gb_printf("Unknown.\n");
	#endif
}

gb_internal void report_os_info() {
	gb_printf("\tOS:      ");

	#if defined(GB_SYSTEM_WINDOWS)
	/*
		NOTE(Jeroen): 
			`GetVersionEx`  will return 6.2 for Windows 10 unless the program is manifested for Windows 10.
			`RtlGetVersion` will return the true version.

			Rather than include the WinDDK, we ask the kernel directly.

			`HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion` is for the minor build version (Update Build Release)

	*/
	OSVERSIONINFOEXW osvi;
	ZeroMemory(&osvi, sizeof(OSVERSIONINFOEXW));
	osvi.dwOSVersionInfoSize = sizeof(OSVERSIONINFOEXW);

	typedef NTSTATUS (WINAPI* RtlGetVersionPtr)(OSVERSIONINFOW*);
	typedef BOOL (WINAPI* GetProductInfoPtr)(DWORD dwOSMajorVersion, DWORD dwOSMinorVersion, DWORD dwSpMajorVersion, DWORD dwSpMinorVersion, PDWORD pdwReturnedProductType);

	// https://docs.microsoft.com/en-us/windows-hardware/drivers/ddi/wdm/nf-wdm-rtlgetversion
	RtlGetVersionPtr  RtlGetVersion  =  (RtlGetVersionPtr)GetProcAddress(GetModuleHandle(TEXT("ntdll.dll")), "RtlGetVersion");
	// https://docs.microsoft.com/en-us/windows/win32/api/sysinfoapi/nf-sysinfoapi-getproductinfo
	GetProductInfoPtr GetProductInfo = (GetProductInfoPtr)GetProcAddress(GetModuleHandle(TEXT("kernel32.dll")), "GetProductInfo");

	NTSTATUS status  = {};
	DWORD ProductType = {};
	if (RtlGetVersion != nullptr) {
		status = RtlGetVersion((OSVERSIONINFOW*)&osvi);
	}

	if (RtlGetVersion == nullptr || status != 0x0) {
		gb_printf("Windows (Unknown Version)");
	} else {
		if (GetProductInfo != nullptr) {
			GetProductInfo(osvi.dwMajorVersion, osvi.dwMinorVersion, osvi.wServicePackMajor, osvi.wServicePackMinor, &ProductType);
		}

		if (false) {
			gb_printf("dwMajorVersion:    %u\n", cast(unsigned)osvi.dwMajorVersion);
			gb_printf("dwMinorVersion:    %u\n", cast(unsigned)osvi.dwMinorVersion);
			gb_printf("dwBuildNumber:     %u\n", cast(unsigned)osvi.dwBuildNumber);
			gb_printf("dwPlatformId:      %u\n", cast(unsigned)osvi.dwPlatformId);
			gb_printf("wServicePackMajor: %u\n", cast(unsigned)osvi.wServicePackMajor);
			gb_printf("wServicePackMinor: %u\n", cast(unsigned)osvi.wServicePackMinor);
			gb_printf("wSuiteMask:        %u\n", cast(unsigned)osvi.wSuiteMask);
			gb_printf("wProductType:      %u\n", cast(unsigned)osvi.wProductType);
		}

		gb_printf("Windows ");

		switch (osvi.dwMajorVersion) {
		case 10:
			/*
				Windows 10 (Pro), Windows 2016 Server, Windows 2019 Server, Windows 2022 Server
			*/
			switch (osvi.wProductType) {
			case VER_NT_WORKSTATION: // Workstation
				if (osvi.dwBuildNumber < 22000) {
					gb_printf("10 ");
				} else {
					gb_printf("11 ");
				}
				
				report_windows_product_type(ProductType);

				break;
			default: // Server or Domain Controller
				switch(osvi.dwBuildNumber) {
				case 14393:
					gb_printf("2016 Server");
					break;
				case 17763:
					gb_printf("2019 Server");
					break;
				case 20348:
					gb_printf("2022 Server");
					break;
				case 26100:
					gb_printf("2025 Server");
					break;
				default:
					gb_printf("Unknown Server");
					break;
				}
			}
			break;
		case 6:
			switch (osvi.dwMinorVersion) {
				case 0:
					switch (osvi.wProductType) {
						case VER_NT_WORKSTATION:
							gb_printf("Vista ");
							report_windows_product_type(ProductType);
							break;
						default:
							gb_printf("Server 2008");
							break;
					}
					break;

				case 1:
					switch (osvi.wProductType) {
						case VER_NT_WORKSTATION:
							gb_printf("7 ");
							report_windows_product_type(ProductType);
							break;
						default:
							gb_printf("Server 2008 R2");
							break;
					}
					break;
				case 2:
					switch (osvi.wProductType) {
						case VER_NT_WORKSTATION:
							gb_printf("8 ");
							report_windows_product_type(ProductType);
							break;
						default:
							gb_printf("Server 2012");
							break;
					}
					break;
				case 3:
					switch (osvi.wProductType) {
						case VER_NT_WORKSTATION:
							gb_printf("8.1 ");
							report_windows_product_type(ProductType);
							break;
						default:
							gb_printf("Server 2012 R2");
							break;
					}
					break;
			}
			break;
		case 5:
			switch (osvi.dwMinorVersion) {
				case 0:
					gb_printf("2000");
					break;
				case 1:
					gb_printf("XP");
					break;
				case 2:
					gb_printf("Server 2003");
					break;
			}
			break;
		default:
			break;
		}

		/*
			Grab Windows DisplayVersion (like 20H02)
		*/
		LPDWORD ValueType = {};
		DWORD   UBR;
		char    DisplayVersion[256];
		DWORD   ValueSize = 256;

		status = RegGetValue(
			HKEY_LOCAL_MACHINE,
			TEXT("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion"),
			TEXT("DisplayVersion"),
			RRF_RT_REG_SZ,
			ValueType,
			DisplayVersion,
			&ValueSize
		);

		if (status == 0x0) {
			gb_printf(" (version: %s)", DisplayVersion);
		}

		/*
			Now print build number.
		*/
		gb_printf(", build %u", cast(unsigned)osvi.dwBuildNumber);

		ValueSize = sizeof(UBR);
		status = RegGetValue(
			HKEY_LOCAL_MACHINE,
			TEXT("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion"),
			TEXT("UBR"),
			RRF_RT_REG_DWORD,
			ValueType,
			&UBR,
			&ValueSize
		);

		if (status == 0x0) {
			gb_printf(".%u", cast(unsigned)UBR);
		}
		gb_printf("\n");
	}
	#elif defined(GB_SYSTEM_LINUX)
		/*
			Try to parse `/etc/os-release` for `PRETTY_NAME="Ubuntu 20.04.3 LTS`
		*/
		gbAllocator a = heap_allocator();

		gbFileContents release = gb_file_read_contents(a, 1, "/etc/os-release");
		defer (gb_file_free_contents(&release));

		b32 found = 0;
		if (release.size) {
			char *start        = (char *)release.data;
			char *end          = (char *)release.data + release.size;
			const char *needle = "PRETTY_NAME=\"";
			isize needle_len   = gb_strlen((needle));
		
			char *c = start;
			for (; c < end; c++) {
				if (gb_strncmp(c, needle, needle_len) == 0) {
					found = 1;
					start = c + needle_len;
					break;
				}
			}

			if (found) {
				for (c = start; c < end; c++) {
					if (*c == '"') {
						// Found the closing quote. Replace it with \0
						*c = 0;
						gb_printf("%s", (char *)start);
						break;
					} else if (*c == '\n') {
						found = 0;
					}
				}
			}
		}

		if (!found) {
			gb_printf("Unknown Linux Distro");
		}

		/*
			Print kernel info using `uname()` syscall, https://linux.die.net/man/2/uname
		*/
		char buffer[1024];
		uname((struct utsname *)&buffer[0]);

		struct utsname *info;
		info = (struct utsname *)&buffer[0];

		gb_printf(", %s %s\n", info->sysname, info->release);

	#elif defined(GB_SYSTEM_OSX)
		gbString sw_vers = gb_string_make(heap_allocator(), "");
		if (!system_exec_command_line_app_output("sw_vers -productVersion", &sw_vers)) {
			gb_printf("macOS Unknown\n");
			return;
		}

		uint32_t major, minor, patch = 0;

		if (sscanf(cast(const char *)sw_vers, "%u.%u.%u", &major, &minor, &patch) < 1) {
			gb_printf("macOS Unknown\n");
			return;
		}

		switch (major) {
		case 27: gb_printf("macOS Golden Gate"); break;
		case 26: gb_printf("macOS Tahoe"); break;
		case 15: gb_printf("macOS Sequoia"); break;
		case 14: gb_printf("macOS Sonoma"); break;
		case 13: gb_printf("macOS Ventura"); break;
		case 12: gb_printf("macOS Monterey"); break;
		case 11: gb_printf("macOS Big Sur"); break;
		case 10:
			{
				switch (minor) {
				case 15: gb_printf("macOS Catalina"); break;
				case 14: gb_printf("macOS Mojave"); break;
				case 13: gb_printf("macOS High Sierra"); break;
				case 12: gb_printf("macOS Sierra"); break;
				case 11: gb_printf("OS X El Capitan"); break;
				case 10: gb_printf("OS X Yosemite"); break;
				default: gb_printf("macOS Unknown");
				};
				break;
			}
		default:
			gb_printf("macOS Unknown");
		};

		gb_printf(" %d.%d.%d (build ", major, minor, patch);

		b32 build_found  = 1;
		b32 darwin_found = 1;

		#define MACOS_VERSION_BUFFER_SIZE 100
		char build_buffer[MACOS_VERSION_BUFFER_SIZE];
		char darwin_buffer[MACOS_VERSION_BUFFER_SIZE];
		size_t build_buffer_size  = MACOS_VERSION_BUFFER_SIZE - 1;
		size_t darwin_buffer_size = MACOS_VERSION_BUFFER_SIZE - 1;
		#undef MACOS_VERSION_BUFFER_SIZE

		int build_mibs[] = { CTL_KERN, KERN_OSVERSION };
		if (sysctl(build_mibs, 2, build_buffer, &build_buffer_size, NULL, 0) == -1) {
			build_found = 0;
		}

		int darwin_mibs[] = { CTL_KERN, KERN_OSRELEASE };
		if (sysctl(darwin_mibs, 2, darwin_buffer, &darwin_buffer_size, NULL, 0) == -1) {
			darwin_found = 0;
		} else {
			if (sscanf(darwin_buffer, "%u.%u.%u", &major, &minor, &patch) != 3) {
				darwin_found = 0;
			}
		}

		if (build_found) {
			gb_printf("%s, kernel ", build_buffer);
		} else {
			gb_printf("Unknown, kernel ");
		}

		if (darwin_found) {
			gb_printf("%s)\n", darwin_buffer);
		} else {
			gb_printf("Unknown)\n");
		}

	#elif defined(GB_SYSTEM_OPENBSD) || defined(GB_SYSTEM_NETBSD)
		struct utsname un;
		
		if (uname(&un) != -1) {
			gb_printf("%s %s %s %s\n", un.sysname, un.release, un.version, un.machine);
		} else {
			#if defined(GB_SYSTEM_NETBSD)
				gb_printf("NetBSD: Unknown\n");
			#else
				gb_printf("OpenBSD: Unknown\n");    
			#endif
		}
	#elif defined(GB_SYSTEM_FREEBSD)
		#define freebsd_version_buffer 129
		char buffer[freebsd_version_buffer];
		size_t buffer_size = freebsd_version_buffer - 1;
		#undef freebsd_version_buffer

		int mibs[] = { CTL_KERN, KERN_VERSION };
		if (sysctl(mibs, 2, buffer, &buffer_size, NULL, 0) == -1) {
			gb_printf("FreeBSD: Unknown\n");
		} else {
			// KERN_VERSION can end in a \n, replace it with a \0
			for (int i = 0; i < buffer_size; i += 1) {
				if (buffer[i] == '\n') buffer[i] = 0;
			}
			gb_printf("%s", &buffer[0]);

			// Retrieve kernel revision using `sysctl`, e.g. 199506
			mibs[1] = KERN_OSREV;
			uint64_t revision;
			size_t revision_size = sizeof(revision);

			if (sysctl(mibs, 2, &revision, &revision_size, NULL, 0) == -1) {
				gb_printf("\n");
			} else {
				gb_printf(", revision %ld\n", revision);
			}
		}
	#else
		gb_printf("Unknown");
	#endif
}

gb_internal void report_backend_info() {
	gb_printf("\tBackend: LLVM %s\n", LLVM_VERSION_STRING);
}

// NOTE(Jeroen): `odin report` prints some system information for easier bug reporting.
gb_internal void print_bug_report_help() {
	gb_printf("Where to find more information and get into contact when you encounter a bug:\n\n");
	gb_printf("\tWebsite: https://odin-lang.org\n");
	gb_printf("\tGitHub:  https://github.com/odin-lang/Odin/issues\n");
	/*
		Uncomment and update URL once we have a Discord vanity URL. For now people can get here from the site.
		gb_printf("\tDiscord: https://discord.com/invite/sVBPHEv\n");
	*/
	gb_printf("\n\n");

	gb_printf("Useful information to add to a bug report:\n\n");

	gb_printf("\tOdin:    %.*s", LIT(ODIN_VERSION));

	#ifdef NIGHTLY
	gb_printf("-nightly");
	#endif

	String version = {};

	#ifdef GIT_SHA
	version.text = cast(u8 *)GIT_SHA;
	version.len  = gb_strlen(GIT_SHA);
	if (version != "") {
		gb_printf(":%.*s", LIT(version));
	}
	#endif

	gb_printf("\n");

	/*
		Print OS information.
	*/
	report_os_info();

	/*
		Now print CPU info.
	*/
	report_cpu_info();

	/*
		And RAM info.
	*/
	report_ram_info();

	report_backend_info();
}
