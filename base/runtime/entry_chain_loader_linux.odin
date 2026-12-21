#+private file
#+no-instrumentation
package runtime

import "base:intrinsics"

// With -chain-loader the executable has no PT_INTERP. The kernel enters the compiler's own `_start` with nothing
// loaded or relocated. The executable maps the system's dynamic loader (glibc's or musl's) and enters it as the
// kernel would. The loader loads libc and enters the program which binds its shared library references itself: with
// `dlvsym` on glibc, at the versions it was linked against, and with `dlsym` on musl, which has no versions. This lets
// the same executable run on both glibc and musl. With -minimum-glibc-version, the versions are the floor's, which
// every newer glibc has too.
//
//   * The loader is the one /bin/sh's PT_INTERP names, on glibc and musl systems alike, else glibc's or musl's at
//     its usual path. It is mapped from disk as the kernel would map it.
//
//   * The loader is given a stub program, built in memory. Its program headers describe the executable's own
//     segments, TLS, unwind tables, and RELRO segment. The loader sees the executable as the main program with the
//     stub's dynamic section: libc, libdl, and unversioned references to `__libc_start_main`, `dlopen`, `dlsym`, and
//     `dlvsym`, which is weak: musl has none. It also has the executable's dynamic symbols: libraries see its
//     definitions as the main program's, and the loader applies its copy relocations, which move data such as
//     `stdout` into the executable.
//
//   * AT_ENTRY is `_odin_chain_loader_entry`, which starts libc through the stub's `__libc_start_main`. The program
//     goes on with the stack it gave the loader.
//
// amd64 and arm64. Before the loader runs, this file can make system calls only. Until `_odin_chain_loader_link`
// has resolved the executable's references, even `memcpy`, `memset`, and `strlen` are out of reach: copies go through
// volatile loads and stores, which LLVM never turns into calls to them. Until `chain_loader_relocate_self` has run,
// the GOT holds link-time addresses, so `_start` passes in the addresses `_odin_chain_loader_start` needs: GNU ld
// keeps arm64's GOT loads, and LLVM hoists them to the top of a procedure.

when ODIN_CHAIN_LOADER {
	// The stub's GOT, which the loader fills: `_odin_chain_loader_entry` calls `__libc_start_main` through it
	@(link_name="_odin_chain_loader_got", linkage="strong", require)
	chain_loader_got: [STUB_SYMBOLS]rawptr

	foreign {
		// See `chain_loader_start_asm`
		@(link_name="_odin_chain_loader_sync_code")
		_odin_chain_loader_sync_code :: proc "c" (start, end: uintptr) ---

		__dso_handle:          u8
		__preinit_array_start: Chain_Loader_Init_Proc
		__preinit_array_end:   Chain_Loader_Init_Proc
		__init_array_start:    Chain_Loader_Init_Proc
		__init_array_end:      Chain_Loader_Init_Proc
		__fini_array_start:    Chain_Loader_Fini_Proc
		__fini_array_end:      Chain_Loader_Fini_Proc
	}

	Chain_Loader_Init_Proc :: #type proc "c" (argc: i32, argv: [^]cstring, envp: [^]cstring)
	Chain_Loader_Fini_Proc :: #type proc "c" ()

	Chain_Loader_Ehdr :: struct {
		ident:     [16]u8,
		type:      u16,
		machine:   u16,
		version:   u32,
		entry:     uintptr,
		phoff:     uintptr,
		shoff:     uintptr,
		flags:     u32,
		ehsize:    u16,
		phentsize: u16,
		phnum:     u16,
		shentsize: u16,
		shnum:     u16,
		shstrndx:  u16,
	}

	Chain_Loader_Phdr :: struct {
		type:   u32,
		flags:  u32,
		offset: uintptr,
		vaddr:  uintptr,
		paddr:  uintptr,
		filesz: uintptr,
		memsz:  uintptr,
		align:  uintptr,
	}

	Chain_Loader_Dyn :: struct {
		tag: uintptr,
		val: uintptr,
	}

	Chain_Loader_Sym :: struct {
		name:  u32,
		info:  u8,
		other: u8,
		shndx: u16,
		value: uintptr,
		size:  uintptr,
	}

	Chain_Loader_Rela :: struct {
		offset: uintptr,
		info:   u64,
		addend: int,
	}

	// A library the executable needs versions of, then each of them
	Chain_Loader_Verneed :: struct {
		version: u16,
		cnt:     u16,
		file:    u32,
		aux:     u32,
		next:    u32,
	}

	Chain_Loader_Vernaux :: struct {
		hash:  u32,
		flags: u16,
		other: u16,
		name:  u32,
		next:  u32,
	}

	// One per function the system's libraries do not have: `chain_loader_trap_code`, which passes the two words after
	// it, the function's name and version, to `chain_loader_missing`, which the third word holds
	TRAP_SIZE  :: len(chain_loader_trap_code) + 3*size_of(uintptr)
	TRAPS_SIZE :: 64*1024

	when ODIN_ARCH == .amd64 {
		SYS_write      :: 1
		SYS_close      :: 3
		SYS_mmap       :: 9
		SYS_mprotect   :: 10
		SYS_pread64    :: 17
		SYS_exit_group :: 231
		SYS_openat     :: 257
		SYS_faccessat  :: 269

		EM_MACHINE   :: 62 // EM_X86_64
		GLIBC_LOADER :: "/lib64/ld-linux-x86-64.so.2"
		MUSL_LOADER  :: "/lib/ld-musl-x86_64.so.1"

		R_ABS64     :: 1
		R_COPY      :: 5
		R_GLOB_DAT  :: 6
		R_JUMP_SLOT :: 7
		R_RELATIVE  :: 8

		// The x86-64 psABI binds GLOB_DAT and JUMP_SLOT to the symbol alone, and GNU ld's `-z mark-plt` puts each PLT entry's offset in their addends
		GOT_ADDEND :: false

		// movq name(%rip), %rdi; movq version(%rip), %rsi; jmp *missing(%rip); int3, to align the words
		@(rodata)
		chain_loader_trap_code := [?]u8{
			0x48, 0x8b, 0x3d, 0x11, 0x00, 0x00, 0x00,
			0x48, 0x8b, 0x35, 0x12, 0x00, 0x00, 0x00,
			0xff, 0x25, 0x14, 0x00, 0x00, 0x00,
			0xcc, 0xcc, 0xcc, 0xcc,
		}
	} else when ODIN_ARCH == .arm64 {
		SYS_write      :: 64
		SYS_close      :: 57
		SYS_mmap       :: 222
		SYS_mprotect   :: 226
		SYS_pread64    :: 67
		SYS_exit_group :: 94
		SYS_openat     :: 56
		SYS_faccessat  :: 48

		EM_MACHINE   :: 183 // EM_AARCH64
		GLIBC_LOADER :: "/lib/ld-linux-aarch64.so.1"
		MUSL_LOADER  :: "/lib/ld-musl-aarch64.so.1"

		R_ABS64     :: 257
		R_COPY      :: 1024
		R_GLOB_DAT  :: 1025
		R_JUMP_SLOT :: 1026
		R_RELATIVE  :: 1027

		GOT_ADDEND :: true // AArch64 binds GLOB_DAT and JUMP_SLOT to the symbol plus the addend

		// ldr x0, name; ldr x1, version; ldr x16, missing; br x16
		@(rodata)
		chain_loader_trap_code := [?]u8{
			0x80, 0x00, 0x00, 0x58,
			0xa1, 0x00, 0x00, 0x58,
			0xd0, 0x00, 0x00, 0x58,
			0x00, 0x02, 0x1f, 0xd6,
		}
	}

	AT_FDCWD      :: ~uintptr(99) // -100
	O_CLOEXEC     :: 0x80000
	X_OK          :: 1
	PROT_READ     :: 1
	PROT_WRITE    :: 2
	PROT_EXEC     :: 4
	MAP_PRIVATE   :: 0x02
	MAP_FIXED     :: 0x10
	MAP_ANONYMOUS :: 0x20

	AT_NULL   :: 0
	AT_PHDR   :: 3
	AT_PHENT  :: 4
	AT_PHNUM  :: 5
	AT_PAGESZ :: 6
	AT_BASE   :: 7
	AT_ENTRY  :: 9

	ET_DYN    :: 3

	PT_LOAD         :: 1
	PT_DYNAMIC      :: 2
	PT_INTERP       :: 3
	PT_PHDR         :: 6
	PT_TLS          :: 7
	PT_GNU_EH_FRAME :: 0x6474e550
	PT_GNU_STACK    :: 0x6474e551
	PT_GNU_RELRO    :: 0x6474e552
	PF_X            :: 1
	PF_W            :: 2
	PF_R            :: 4

	DT_NULL       :: 0
	DT_NEEDED     :: 1
	DT_PLTRELSZ   :: 2
	DT_HASH       :: 4
	DT_STRTAB     :: 5
	DT_SYMTAB     :: 6
	DT_RELA       :: 7
	DT_RELASZ     :: 8
	DT_RELAENT    :: 9
	DT_STRSZ      :: 10
	DT_SYMENT     :: 11
	DT_RPATH      :: 15
	DT_DEBUG      :: 21
	DT_JMPREL     :: 23
	DT_RUNPATH    :: 29
	DT_RELRSZ     :: 35
	DT_RELR       :: 36
	DT_GNU_HASH   :: 0x6ffffef5
	DT_VERSYM     :: 0x6ffffff0
	DT_VERNEED    :: 0x6ffffffe
	DT_VERNEEDNUM :: 0x6fffffff

	STB_GLOBAL :: 1
	STB_WEAK   :: 2
	STT_FUNC   :: 2

	RTLD_NOW    :: 0x002
	RTLD_GLOBAL :: 0x100

	// The strings the stub adds after the executable's: the libraries it needs, what it references in the order of its
	// GOT, and `__signgam`
	STUB_STRINGS :: "libc.so.6\x00libdl.so.2\x00__libc_start_main\x00dlopen\x00dlsym\x00dlvsym\x00__signgam\x00"
	STUB_SYMBOLS :: 4
	STUB_DLOPEN  :: 1
	STUB_DLSYM   :: 2
	STUB_DLVSYM  :: 3

	// What the executable's own dynamic section gives, as addresses and sizes
	Chain_Loader_Dynamic :: struct {
		strtab:   uintptr,
		strsz:    uintptr,
		symtab:   uintptr,
		hash:     uintptr,
		gnu_hash: uintptr,
		versym:   uintptr,
		verneed:  uintptr,
		rela:     uintptr,
		relasz:   uintptr,
		jmprel:   uintptr,
		pltrelsz: uintptr,
		relr:     uintptr,
		relrsz:   uintptr,
		runpath:  uintptr, // an offset into `strtab`, or ~0
		needed:   int,     // how many libraries it needs
	}

	Chain_Loader :: struct {
		base:       uintptr,                 // where the kernel mapped the executable
		page_size:  uintptr,
		dynv:       [^]Chain_Loader_Dyn,     // and its own dynamic section, which the loader never sees
		exe:        Chain_Loader_Dynamic,
		phdrs:      [^]Chain_Loader_Phdr,
		phnum:      int,
		traps:      [^]u8,
		traps_used: int,
		interp:     [256]u8,                 // the loader /bin/sh names
		unloaded:   [512]u8,                 // why libraries the executable was linked against did not load, a line each
		unloaded_n: int,
	}

	chain_loader: Chain_Loader

	// From `_start`: the stack the kernel set up, where it mapped the executable, its dynamic section, and
	// `_odin_chain_loader_entry`. Returns the loader's entry, which `_start` enters with the same stack
	@(link_name="_odin_chain_loader_start", linkage="strong", require)
	_odin_chain_loader_start :: proc "c" (sp: [^]uintptr, base: uintptr, dynv: [^]Chain_Loader_Dyn, entry: uintptr) -> uintptr #no_bounds_check {
		chain_loader.base = base
		chain_loader.dynv = dynv
		chain_loader_read_dynamic()
		chain_loader_relocate_self()

		// argc, argv..., 0, envp..., 0, auxv...
		argc := int(sp[0])
		envp := sp[argc+2:]
		envc := 0
		for envp[envc] != 0 {
			envc += 1
		}
		auxv := envp[envc+1:]
		for i := 0; auxv[i] != AT_NULL; i += 2 {
			switch auxv[i] {
			case AT_PHDR:   chain_loader.phdrs     = ([^]Chain_Loader_Phdr)(rawptr(auxv[i+1]))
			case AT_PHNUM:  chain_loader.phnum     = int(auxv[i+1])
			case AT_PAGESZ: chain_loader.page_size = auxv[i+1]
			}
		}

		loader := chain_loader_find_loader()
		if loader == nil {
			chain_loader_die("no dynamic loader: /bin/sh names none, and neither " + GLIBC_LOADER + " nor " + MUSL_LOADER + " exists", nil)
		}
		loader_base, loader_entry := chain_loader_map(loader)
		phdrs, phnum := chain_loader_make_stub(loader)

		// The rest of the vector stays as the kernel left it: AT_EXECFN still names the executable
		for i := 0; auxv[i] != AT_NULL; i += 2 {
			switch auxv[i] {
			case AT_PHDR:   auxv[i+1] = uintptr(rawptr(phdrs))
			case AT_PHNUM:  auxv[i+1] = uintptr(phnum)
			case AT_PHENT:  auxv[i+1] = size_of(Chain_Loader_Phdr)
			case AT_BASE:   auxv[i+1] = loader_base
			case AT_ENTRY:  auxv[i+1] = entry
			}
		}
		return loader_entry
	}

	// From `_odin_chain_loader_main`, which `__libc_start_main` calls in place of `main`: libc is running
	@(link_name="_odin_chain_loader_link", linkage="strong", require)
	_odin_chain_loader_link :: proc "c" (argc: i32, argv: [^]cstring, envp: [^]cstring) #no_bounds_check {
		dlopen := cast(proc "c" (name: cstring, flags: i32) -> rawptr)chain_loader_got[STUB_DLOPEN]
		base   := chain_loader.base
		exe    := &chain_loader.exe

		// The libraries the executable was linked against, but not by the loader's name, which differs between
		// glibc and musl. One that fails to load is left out: musl has libcrypt's `crypt`, but no libcrypt.so.1.
		// Why is kept for the message of a reference it leaves unbound
		dlerror := transmute(proc "c" () -> cstring)chain_loader_lookup("dlerror", nil)
		for i := 0; chain_loader.dynv[i].tag != DT_NULL; i += 1 {
			if chain_loader.dynv[i].tag == DT_NEEDED {
				name := ([^]u8)(rawptr(exe.strtab + chain_loader.dynv[i].val))
				if !(name[0] == 'l' &&
				     name[1] == 'd' &&
				     name[2] == '-') && dlopen(cstring(name), RTLD_NOW|RTLD_GLOBAL) == nil && dlerror != nil {
					chain_loader_unloaded(dlerror())
				}
			}
		}

		// Until this is done, `memcpy` and `memset` are unresolved like everything else, so no aggregates are zeroed
		// or copied here, which the compiler does through them
		resolve :: proc "contextless" (relocs, size: uintptr) #no_bounds_check {
			exe  := &chain_loader.exe
			syms := ([^]Chain_Loader_Sym)(rawptr(exe.symtab))
			for off := uintptr(0); off < size; off += size_of(Chain_Loader_Rela) {
				rel  := (^Chain_Loader_Rela)(rawptr(relocs + off))
				kind := u32(rel.info)
				sym  := &syms[rel.info >> 32]
				name := cstring(rawptr(exe.strtab + uintptr(sym.name)))
				switch kind {
				case R_RELATIVE, R_COPY:
					continue // `_odin_chain_loader_start` and the loader applied them
				case R_GLOB_DAT, R_JUMP_SLOT, R_ABS64:
				case:
					chain_loader_die("unsupported relocation for ", name)
				}

				version := chain_loader_version(rel.info >> 32)
				addr    := chain_loader_lookup(name, version) if sym.shndx == 0 else chain_loader.base + sym.value
				if addr == 0 {
					addr = uintptr(chain_loader_fallback(name))
				}
				if addr == 0 && sym.info >> 4 != STB_WEAK {
					if kind != R_JUMP_SLOT && sym.info & 0xf != STT_FUNC {
						chain_loader_missing(name, version)
					}
					addr = chain_loader_trap(name, version)
				}
				addend := uintptr(rel.addend) if GOT_ADDEND || kind == R_ABS64 else 0
				(^uintptr)(rawptr(chain_loader.base + rel.offset))^ = addr + addend
			}
		}

		// The loader has already protected the RELRO segment, which holds the GOT, as it would a program it relocated
		relro_start: uintptr
		relro_end:   uintptr
		for i in 0..<chain_loader.phnum {
			if p := &chain_loader.phdrs[i]; p.type == PT_GNU_RELRO {
				relro_start = chain_loader_trunc(base + p.vaddr)
				relro_end   = chain_loader_trunc(base + p.vaddr + p.memsz)
			}
		}
		if relro_end > relro_start {
			intrinsics.syscall(SYS_mprotect, relro_start, relro_end - relro_start, PROT_READ|PROT_WRITE)
		}

		resolve(exe.rela,   exe.relasz)
		resolve(exe.jmprel, exe.pltrelsz)

		if relro_end > relro_start {
			intrinsics.syscall(SYS_mprotect, relro_start, relro_end - relro_start, PROT_READ)
		}

		if traps := uintptr(rawptr(chain_loader.traps)); traps != 0 {
			when ODIN_ARCH == .arm64 {
				_odin_chain_loader_sync_code(traps, traps + uintptr(chain_loader.traps_used*TRAP_SIZE))
			}
			intrinsics.syscall(SYS_mprotect, traps, TRAPS_SIZE, PROT_READ|PROT_EXEC)
		}

		// The loader runs the constructors and destructors of the stub, which has none, so the executable runs its own
		if cxa_atexit := transmute(proc "c" (f: proc "c" (rawptr), arg: rawptr, dso: rawptr) -> i32)chain_loader_lookup("__cxa_atexit", nil); cxa_atexit != nil {
			cxa_atexit(chain_loader_fini, nil, &__dso_handle)
		}

		for p := uintptr(&__preinit_array_start); p < uintptr(&__preinit_array_end); p += size_of(Chain_Loader_Init_Proc) {
			(^Chain_Loader_Init_Proc)(rawptr(p))^(argc, argv, envp)
		}

		for p := uintptr(&__init_array_start); p < uintptr(&__init_array_end); p += size_of(Chain_Loader_Init_Proc) {
			(^Chain_Loader_Init_Proc)(rawptr(p))^(argc, argv, envp)
		}
	}

	// glibc's loader binds a reference only to the version it was linked against. `dlsym` gives the newest instead,
	// which is the wrong one for a function whose ABI has changed since, such as `realpath`
	chain_loader_lookup :: proc "contextless" (name, version: cstring) -> uintptr {
		if version != nil {
			dlvsym := cast(proc "c" (handle: rawptr, name, version: cstring) -> rawptr)chain_loader_got[STUB_DLVSYM]
			return uintptr(dlvsym(nil, name, version))
		}
		dlsym := cast(proc "c" (handle: rawptr, name: cstring) -> rawptr)chain_loader_got[STUB_DLSYM]
		return uintptr(dlsym(nil, name))
	}

	// The version a symbol was linked against, from the executable's version needs, or nil: musl has no versions, and
	// no `dlvsym` to bind one with
	chain_loader_version :: proc "contextless" (sym_index: u64) -> cstring #no_bounds_check {
		exe := &chain_loader.exe
		if exe.versym == 0 || chain_loader_got[STUB_DLVSYM] == nil {
			return nil
		}
		index := ([^]u16)(rawptr(exe.versym))[sym_index] & 0x7fff // the top bit only marks a definition hidden
		if index <= 1 {
			return nil // unversioned
		}
		for need := exe.verneed; need != 0; {
			n   := (^Chain_Loader_Verneed)(rawptr(need))
			aux := need + uintptr(n.aux)
			for _ in 0..<n.cnt {
				a := (^Chain_Loader_Vernaux)(rawptr(aux))
				if a.other == index {
					return cstring(rawptr(exe.strtab + uintptr(a.name)))
				}
				aux += uintptr(a.next)
			}
			need = need + uintptr(n.next) if n.next != 0 else 0
		}
		return nil
	}

	chain_loader_fini :: proc "c" (_: rawptr) {
		for p := uintptr(&__fini_array_end); p > uintptr(&__fini_array_start); {
			p -= size_of(Chain_Loader_Fini_Proc)
			(^Chain_Loader_Fini_Proc)(rawptr(p))^()
		}
	}

	chain_loader_read_dynamic :: proc "contextless" () #no_bounds_check {
		base := chain_loader.base
		exe  := &chain_loader.exe
		exe.runpath = ~uintptr(0)
		for i := 0; chain_loader.dynv[i].tag != DT_NULL; i += 1 {
			val := chain_loader.dynv[i].val
			switch chain_loader.dynv[i].tag {
			case DT_STRTAB:            exe.strtab   = base + val
			case DT_STRSZ:             exe.strsz    = val
			case DT_SYMTAB:            exe.symtab   = base + val
			case DT_HASH:              exe.hash     = base + val
			case DT_GNU_HASH:          exe.gnu_hash = base + val
			case DT_VERSYM:            exe.versym   = base + val
			case DT_VERNEED:           exe.verneed  = base + val
			case DT_RELA:              exe.rela     = base + val
			case DT_RELASZ:            exe.relasz   = val
			case DT_JMPREL:            exe.jmprel   = base + val
			case DT_PLTRELSZ:          exe.pltrelsz = val
			case DT_RELR:              exe.relr     = base + val
			case DT_RELRSZ:            exe.relrsz   = val
			case DT_RUNPATH, DT_RPATH: exe.runpath  = val
			case DT_NEEDED:            exe.needed  += 1
			}
		}
	}

	// The RELATIVE relocations and DT_RELR, as the loader would for a program it maps
	chain_loader_relocate_self :: proc "contextless" () #no_bounds_check {
		base := chain_loader.base
		exe  := &chain_loader.exe
		for off := uintptr(0); off < exe.relasz; off += size_of(Chain_Loader_Rela) {
			r := (^Chain_Loader_Rela)(rawptr(exe.rela + off))
			if u32(r.info) == R_RELATIVE {
				(^uintptr)(rawptr(base + r.offset))^ = base + uintptr(r.addend)
			}
		}

		// An address, then bitmaps of the 63 words after it
		at: uintptr
		for off := uintptr(0); off < exe.relrsz; off += size_of(uintptr) {
			entry := (^uintptr)(rawptr(exe.relr + off))^
			if entry & 1 == 0 {
				at = base + entry
				(^uintptr)(rawptr(at))^ += base
				at += size_of(uintptr)
			} else {
				bits := entry >> 1
				for i := uintptr(0); bits != 0; i += 1 {
					if bits & 1 != 0 {
						(^uintptr)(rawptr(at + i*size_of(uintptr)))^ += base
					}
					bits >>= 1
				}
				at += 63*size_of(uintptr)
			}
		}
	}

	// The loader that /bin/sh names, then glibc's, then musl's
	chain_loader_find_loader :: proc "contextless" () -> cstring {
		interp := cstring(&chain_loader.interp[0])
		if chain_loader_read_interp("/bin/sh", &chain_loader.interp) && chain_loader_is_executable(interp) {
			return interp
		}
		if chain_loader_is_executable(GLIBC_LOADER) {
			return GLIBC_LOADER
		}
		if chain_loader_is_executable(MUSL_LOADER) {
			return MUSL_LOADER
		}
		return nil
	}

	chain_loader_is_executable :: proc "contextless" (path: cstring) -> bool {
		return intrinsics.syscall(SYS_faccessat, AT_FDCWD, uintptr(rawptr(path)), X_OK, 0) == 0
	}

	chain_loader_failed :: #force_inline proc "contextless" (r: uintptr) -> bool {
		return r > ~uintptr(4095) // -4095 to -1
	}

	// Opens an ELF file of this architecture and reads its headers
	chain_loader_open :: proc "contextless" (path: cstring, ehdr: ^Chain_Loader_Ehdr, phdrs: ^[32]Chain_Loader_Phdr) -> (fd: uintptr, ok: bool) {
		fd = intrinsics.syscall(SYS_openat, AT_FDCWD, uintptr(rawptr(path)), O_CLOEXEC)
		if chain_loader_failed(fd) {
			return
		}
		ok = intrinsics.syscall(SYS_pread64, fd, uintptr(ehdr), size_of(Chain_Loader_Ehdr), 0) == size_of(Chain_Loader_Ehdr) &&
		     ehdr.ident[0] == 0x7f && ehdr.ident[1] == 'E' && ehdr.ident[2] == 'L' && ehdr.ident[3] == 'F' &&
		     ehdr.ident[4] == 2 && ehdr.machine == EM_MACHINE &&
		     ehdr.phentsize == size_of(Chain_Loader_Phdr) && int(ehdr.phnum) <= len(phdrs^)
		if ok {
			phsize := uintptr(ehdr.phnum) * size_of(Chain_Loader_Phdr)
			ok = intrinsics.syscall(SYS_pread64, fd, uintptr(phdrs), phsize, ehdr.phoff) == phsize
		}
		if !ok {
			intrinsics.syscall(SYS_close, fd)
		}
		return
	}

	// The PT_INTERP of an executable such as /bin/sh
	chain_loader_read_interp :: proc "contextless" (path: cstring, buf: ^[256]u8) -> bool #no_bounds_check {
		ehdr:  Chain_Loader_Ehdr = ---
		phdrs: [32]Chain_Loader_Phdr = ---
		fd := chain_loader_open(path, &ehdr, &phdrs) or_return
		defer intrinsics.syscall(SYS_close, fd)
		for i in 0..<int(ehdr.phnum) {
			p := &phdrs[i]
			if p.type == PT_INTERP && p.filesz > 1 && p.filesz <= uintptr(len(buf^)) {
				if intrinsics.syscall(SYS_pread64, fd, uintptr(buf), p.filesz, p.offset) == p.filesz {
					buf[p.filesz-1] = 0
					return true
				}
			}
		}
		return false
	}

	// Maps the loader as the kernel would: the file's segments, and anonymous memory past their end
	chain_loader_map :: proc "contextless" (path: cstring) -> (base, entry: uintptr) #no_bounds_check {
		ehdr:  Chain_Loader_Ehdr     = ---
		phdrs: [32]Chain_Loader_Phdr = ---

		fd, ok := chain_loader_open(path, &ehdr, &phdrs)
		if !ok || ehdr.type != ET_DYN {
			chain_loader_die("cannot map the dynamic loader ", path)
		}
		mmap :: proc "contextless" (path: cstring, addr, size, prot, flags, fd, offset: uintptr) -> uintptr {
			m := intrinsics.syscall(SYS_mmap, addr, size, prot, flags, fd, offset)
			if chain_loader_failed(m) {
				chain_loader_die("cannot map the dynamic loader ", path)
			}
			return m
		}

		lo, hi := ~uintptr(0), uintptr(0)
		for i in 0..<int(ehdr.phnum) {
			p := &phdrs[i]
			if p.type == PT_LOAD {
				lo = min(lo, p.vaddr)
				hi = max(hi, p.vaddr + p.memsz)
			}
		}

		lo = chain_loader_trunc(lo)
		hi = chain_loader_round(hi)

		// The whole span first, so that the segments keep their distances
		base = mmap(path, 0, hi - lo, 0, MAP_PRIVATE|MAP_ANONYMOUS, ~uintptr(0), 0) - lo

		for i in 0..<int(ehdr.phnum) {
			p := &phdrs[i]
			if p.type != PT_LOAD {
				continue
			}
			prot: uintptr
			if p.flags & PF_R != 0 { prot |= PROT_READ }
			if p.flags & PF_W != 0 { prot |= PROT_WRITE }
			if p.flags & PF_X != 0 { prot |= PROT_EXEC }

			start    := chain_loader_trunc(base + p.vaddr)
			file_end := base + p.vaddr + p.filesz
			mem_end  := base + p.vaddr + p.memsz
			anon     := start
			if p.filesz != 0 {
				anon = chain_loader_round(file_end)
				mmap(path, start, anon - start, prot, MAP_PRIVATE|MAP_FIXED, fd, chain_loader_trunc(p.offset))
				// The rest of the file's last page is zeroed, as the kernel does: .bss starts there, and glibc's loader takes what follows its `_end` for its first allocations, as memory that is already zero
				if mem_end > file_end && prot & PROT_WRITE != 0 {
					for q := file_end; q < anon; q += 1 {
						intrinsics.volatile_store((^u8)(rawptr(q)), 0)
					}
				}
			}
			if chain_loader_round(mem_end) > anon {
				mmap(path, anon, chain_loader_round(mem_end) - anon, prot, MAP_PRIVATE|MAP_FIXED|MAP_ANONYMOUS, ~uintptr(0), 0)
			}
		}
		intrinsics.syscall(SYS_close, fd)
		return base, base + ehdr.entry
	}

	// The program headers and dynamic section the loader sees, see the top of this file. They are addressed from
	// where the executable was mapped, as the loader computes the program's base from PT_PHDR.
	//
	// The executable's strings, symbols, and versions keep their offsets and indices in the stub, then come the stub's
	// own. Only its definitions are in the stub's hash table, which is where libraries look for the main program's
	// symbols, including the data a copy relocation moves and the other names of that data, such as `environ`'s.
	chain_loader_make_stub :: proc "contextless" (loader: cstring) -> (phdrs: [^]Chain_Loader_Phdr, phnum: int) #no_bounds_check {
		exe := &chain_loader.exe

		nexe := chain_loader_symbol_count(exe.hash, exe.gnu_hash)

		// musl's `lgamma` writes `__signgam`, which glibc has only since 2.23: a copy of an older `signgam` gets that name too
		signgam := chain_loader_find(nexe, "signgam") if chain_loader_find(nexe, "__signgam") == 0 else 0

		nsyms := nexe + STUB_SYMBOLS + int(signgam != 0)
		strsz := int(exe.strsz) + len(STUB_STRINGS)

		// The executable's symbols bound the rest: each copy relocation, and each version need the stub keeps, has a
		// definition of its own. Each library the stub needs, other than its own two, is one the executable needs
		at := uintptr(0)
		take :: proc "contextless" (at: ^uintptr, size: int) -> uintptr {
			p := at^
			at^ = (p + uintptr(size) + 7) &~ 7
			return p
		}
		phdrs_at := take(&at, 16*size_of(Chain_Loader_Phdr))
		dyn_at   := take(&at, (16 + exe.needed)*size_of(Chain_Loader_Dyn))
		syms_at  := take(&at, nsyms*size_of(Chain_Loader_Sym))
		relas_at := take(&at, nsyms*size_of(Chain_Loader_Rela))
		vers_at  := take(&at, nsyms*size_of(u16))
		needs_at := take(&at, nexe*(size_of(Chain_Loader_Verneed) + size_of(Chain_Loader_Vernaux)))
		hash_at  := take(&at, (2 + nexe + nsyms)*size_of(u32))
		strs_at  := take(&at, strsz)

		// Only what is not zero is written
		m := chain_loader_alloc(at)
		phdrs   = ([^]Chain_Loader_Phdr)(rawptr(m + phdrs_at))
		dyn    := ([^]Chain_Loader_Dyn)(rawptr(m + dyn_at))
		syms   := ([^]Chain_Loader_Sym)(rawptr(m + syms_at))
		relas  := ([^]Chain_Loader_Rela)(rawptr(m + relas_at))
		vers   := ([^]u16)(rawptr(m + vers_at))
		needs  := m + needs_at
		hashes := ([^]u32)(rawptr(m + hash_at))
		strs   := ([^]u8)(rawptr(m + strs_at))

		rel :: proc "contextless" (p: rawptr) -> uintptr {
			return uintptr(p) - chain_loader.base
		}

		chain_loader_copy(strs, ([^]u8)(rawptr(exe.strtab)), int(exe.strsz))
		chain_loader_copy(strs[exe.strsz:], transmute([^]u8)cstring(STUB_STRINGS), len(STUB_STRINGS))
		chain_loader_copy(([^]u8)(syms), ([^]u8)(rawptr(exe.symtab)), nexe*size_of(Chain_Loader_Sym))
		if exe.versym != 0 {
			chain_loader_copy(([^]u8)(vers), ([^]u8)(rawptr(exe.versym)), nexe*size_of(u16))
		}

		// Where each of `STUB_STRINGS` starts
		str := int(exe.strsz)
		next :: proc "contextless" (strs: [^]u8, str: ^int) -> int {
			s := str^
			str^ = s + chain_loader_cstring_len(cstring(&strs[s])) + 1
			return s
		}
		libc  := next(strs, &str)
		libdl := next(strs, &str)
		for i in 0..<STUB_SYMBOLS {
			binding := STB_WEAK if i == STUB_DLVSYM else STB_GLOBAL // musl has no `dlvsym`
			syms[nexe+i].name = u32(next(strs, &str))
			syms[nexe+i].info = u8(binding<<4 | STT_FUNC)
			vers[nexe+i]      = 1 // unversioned
			relas[i].offset   = rel(&chain_loader_got[i])
			relas[i].info     = u64(nexe+i)<<32 | R_GLOB_DAT
		}
		if signgam != 0 {
			alias := nsyms-1
			chain_loader_copy(([^]u8)(rawptr(&syms[alias])), ([^]u8)(rawptr(&syms[signgam])), size_of(Chain_Loader_Sym))
			syms[alias].name = u32(next(strs, &str))
			vers[alias]      = vers[signgam]
		}
		nrelas      := STUB_SYMBOLS
		unversioned := false
		for off := uintptr(0); off < exe.relasz; off += size_of(Chain_Loader_Rela) {
			if r := (^Chain_Loader_Rela)(rawptr(exe.rela + off)); u32(r.info) == R_COPY {
				relas[nrelas].offset = r.offset
				relas[nrelas].info   = r.info
				nrelas += 1
				unversioned ||= vers[r.info >> 32] & 0x7fff <= 1
			}
		}

		// A SysV hash table: a bucket per symbol of the executable, and a chain entry per symbol of the stub
		hashes[0] = u32(nexe)
		hashes[1] = u32(nsyms)
		buckets := hashes[2:]
		chains  := hashes[2+nexe:]
		for i in 1..<nsyms {
			if syms[i].shndx != 0 {
				h := chain_loader_elf_hash(strs[int(syms[i].name):]) % u32(nexe)
				chains[i]  = buckets[h]
				buckets[h] = u32(i)
			}
		}

		d := 0
		add :: proc "contextless" (dyn: [^]Chain_Loader_Dyn, d: ^int, tag, val: uintptr) #no_bounds_check {
			dyn[d^].tag = tag
			dyn[d^].val = val
			d^ += 1
		}
		add(dyn, &d, DT_NEEDED, uintptr(libc))
		add(dyn, &d, DT_NEEDED, uintptr(libdl))

		// The versions the definitions have, as a copy relocation's does, and the libraries they are from, which the
		// loader checks them against and must load first. A library named twice is loaded once
		defines :: proc "contextless" (syms: [^]Chain_Loader_Sym, vers: [^]u16, nexe: int, index: u16) -> bool #no_bounds_check {
			for i in 1..<nexe {
				if syms[i].shndx != 0 && vers[i] & 0x7fff == index {
					return true
				}
			}
			return false
		}
		prev: ^Chain_Loader_Verneed
		out    := needs
		nneeds := 0
		for need := exe.verneed; need != 0; {
			n   := (^Chain_Loader_Verneed)(rawptr(need))
			o   := (^Chain_Loader_Verneed)(rawptr(out))
			aux := need + uintptr(n.aux)
			last: ^Chain_Loader_Vernaux
			for _ in 0..<n.cnt {
				a := (^Chain_Loader_Vernaux)(rawptr(aux))
				if defines(syms, vers, nexe, a.other) {
					last = (^Chain_Loader_Vernaux)(rawptr(out + size_of(Chain_Loader_Verneed) + uintptr(o.cnt)*size_of(Chain_Loader_Vernaux)))
					chain_loader_copy(([^]u8)(rawptr(last)), ([^]u8)(rawptr(a)), size_of(Chain_Loader_Vernaux))
					last.next = size_of(Chain_Loader_Vernaux)
					o.cnt += 1
				}
				aux += uintptr(a.next)
			}
			if last != nil {
				last.next = 0
				o.version = 1
				o.file    = n.file
				o.aux     = size_of(Chain_Loader_Verneed)
				if prev != nil {
					prev.next = u32(uintptr(o) - uintptr(prev))
				}
				prev = o
				out += size_of(Chain_Loader_Verneed) + uintptr(o.cnt)*size_of(Chain_Loader_Vernaux)
				nneeds += 1
				add(dyn, &d, DT_NEEDED, uintptr(n.file))
			}
			need = need + uintptr(n.next) if n.next != 0 else 0
		}

		// A copy relocation without a version is of data a library defines without one. The loader must load it first
		// too: any library the executable needs but glibc's, whose versions are GLIBC_ ones. glibc versions all of its
		// symbols. One the stub needs already is skipped, which keeps the count within what the executable needs
		skip :: proc "contextless" (dyn: [^]Chain_Loader_Dyn, d: int, strs: [^]u8, file: uintptr) -> bool #no_bounds_check {
			name := cstring(&strs[file])
			for i in 0..<d {
				if dyn[i].tag == DT_NEEDED && chain_loader_is(cstring(&strs[dyn[i].val]), name) {
					return true
				}
			}
			for need := chain_loader.exe.verneed; need != 0; {
				n := (^Chain_Loader_Verneed)(rawptr(need))
				if chain_loader_is(cstring(&strs[n.file]), name) {
					a := (^Chain_Loader_Vernaux)(rawptr(need + uintptr(n.aux)))
					return chain_loader_starts(cstring(&strs[a.name]), "GLIBC_")
				}
				need = need + uintptr(n.next) if n.next != 0 else 0
			}
			return false
		}
		if unversioned {
			for i := 0; chain_loader.dynv[i].tag != DT_NULL; i += 1 {
				if chain_loader.dynv[i].tag == DT_NEEDED && !skip(dyn, d, strs, chain_loader.dynv[i].val) {
					add(dyn, &d, DT_NEEDED, chain_loader.dynv[i].val)
				}
			}
		}

		// The executable's RUNPATH, for `dlopen`, which searches the paths of the program it is called from
		if exe.runpath != ~uintptr(0) {
			add(dyn, &d, DT_RUNPATH, exe.runpath)
		}
		add(dyn, &d, DT_HASH,    rel(hashes))
		add(dyn, &d, DT_STRTAB,  rel(strs))
		add(dyn, &d, DT_STRSZ,   uintptr(strsz))
		add(dyn, &d, DT_SYMTAB,  rel(syms))
		add(dyn, &d, DT_SYMENT,  size_of(Chain_Loader_Sym))
		add(dyn, &d, DT_RELA,    rel(relas))
		add(dyn, &d, DT_RELASZ,  uintptr(nrelas)*size_of(Chain_Loader_Rela))
		add(dyn, &d, DT_RELAENT, size_of(Chain_Loader_Rela))
		if nneeds > 0 {
			add(dyn, &d, DT_VERSYM,     rel(vers))
			add(dyn, &d, DT_VERNEED,    rel(rawptr(needs)))
			add(dyn, &d, DT_VERNEEDNUM, uintptr(nneeds))
		}
		add(dyn, &d, DT_DEBUG, 0)
		d += 1 // DT_NULL

		segment :: proc "contextless" (p: ^Chain_Loader_Phdr, type, flags: u32, at: rawptr, size, align: uintptr) {
			p.type   = type
			p.flags  = flags
			p.vaddr  = rel(at)
			p.filesz = size
			p.memsz  = size
			p.align  = align
		}

		// The executable's own segments, TLS, unwinding tables, and RELRO segment, after PT_PHDR and PT_INTERP. The
		// loader protects the RELRO segment as for any program, and musl gives malloc no memory from its pages
		n := 2
		for i in 0..<chain_loader.phnum {
			p := &chain_loader.phdrs[i]
			if n < 15 {
				switch p.type {
				case PT_LOAD, PT_TLS, PT_GNU_EH_FRAME, PT_GNU_STACK, PT_GNU_RELRO:
					chain_loader_copy(([^]u8)(rawptr(&phdrs[n])), ([^]u8)(rawptr(p)), size_of(Chain_Loader_Phdr))
					n += 1
				}
			}
		}
		segment(&phdrs[n], PT_DYNAMIC, PF_R|PF_W, dyn, uintptr(d)*size_of(Chain_Loader_Dyn), size_of(uintptr))
		n += 1
		segment(&phdrs[0], PT_PHDR, PF_R, phdrs, uintptr(n)*size_of(Chain_Loader_Phdr), size_of(uintptr))
		segment(&phdrs[1], PT_INTERP, PF_R, rawptr(loader), uintptr(chain_loader_cstring_len(loader) + 1), 1)
		return phdrs, n
	}

	// The number of the executable's dynamic symbols, which only its hash tables give. A GNU hash table chains the
	// symbols from `symoffset` on, the last of each chain marked by its lowest bit
	chain_loader_symbol_count :: proc "contextless" (hash, gnu_hash: uintptr) -> int #no_bounds_check {
		if hash != 0 {
			return int(([^]u32)(rawptr(hash))[1])
		}
		h := ([^]u32)(rawptr(gnu_hash))
		nbuckets, symoffset, bloom_size := h[0], h[1], h[2]
		buckets := ([^]u32)(rawptr(gnu_hash + 16 + uintptr(bloom_size)*size_of(uintptr)))
		chains  := buckets[nbuckets:]
		last := u32(0)
		for i in 0..<nbuckets {
			last = max(last, buckets[i])
		}
		if last < symoffset {
			return int(symoffset)
		}
		for chains[last - symoffset] & 1 == 0 {
			last += 1
		}
		return int(last) + 1
	}

	// The System V ABI's hash of a symbol's name, for DT_HASH
	chain_loader_elf_hash :: proc "contextless" (name: [^]u8) -> u32 #no_bounds_check {
		h: u32
		for i := 0; name[i] != 0; i += 1 {
			h = h<<4 + u32(name[i])
			g := h & 0xf000_0000
			h ~= g >> 24
			h &~= g
		}
		return h
	}

	chain_loader_copy :: proc "contextless" (dst, src: [^]u8, n: int) #no_bounds_check {
		for i in 0..<n {
			intrinsics.volatile_store(&dst[i], intrinsics.volatile_load(&src[i]))
		}
	}

	// Volatile, or LLVM makes it a call to `strlen`
	chain_loader_cstring_len :: proc "contextless" (s: cstring) -> int #no_bounds_check {
		p := ([^]u8)(rawptr(s))
		n := 0
		for intrinsics.volatile_load(&p[n]) != 0 {
			n += 1
		}
		return n
	}

	// Whether `name` starts with `prefix`. Volatile, or LLVM may make it a call to `strncmp`
	chain_loader_starts :: proc "contextless" (name: cstring, prefix: string) -> bool #no_bounds_check {
		p := ([^]u8)(rawptr(name))
		for c, i in transmute([]u8)prefix {
			if intrinsics.volatile_load(&p[i]) != c {
				return false
			}
		}
		return true
	}

	// Whether `name` is `s` and then `suffix`. Volatile, or LLVM may make it a call to `strcmp`
	chain_loader_is :: proc "contextless" (name, s: cstring, suffix := "") -> bool #no_bounds_check {
		p := ([^]u8)(rawptr(name))
		q := ([^]u8)(rawptr(s))
		i := 0
		for ; q[i] != 0; i += 1 {
			if intrinsics.volatile_load(&p[i]) != q[i] {
				return false
			}
		}
		for c, j in transmute([]u8)suffix {
			if intrinsics.volatile_load(&p[i+j]) != c {
				return false
			}
		}
		return intrinsics.volatile_load(&p[i+len(suffix)]) == 0
	}

	// The index of the executable's definition of `name`, or 0
	chain_loader_find :: proc "contextless" (nexe: int, name: cstring) -> int #no_bounds_check {
		exe  := &chain_loader.exe
		syms := ([^]Chain_Loader_Sym)(rawptr(exe.symtab))
		for i in 1..<nexe {
			if syms[i].shndx != 0 && chain_loader_is(cstring(rawptr(exe.strtab + uintptr(syms[i].name))), name) {
				return i
			}
		}
		return 0
	}

	// The index in `list`, strings each ended by a NUL, of the one that `name` is with `suffix` after it, or -1
	chain_loader_match :: proc "contextless" (list, name: cstring, suffix := "") -> (index: int, entry: cstring) #no_bounds_check {
		s := ([^]u8)(rawptr(list))
		for index = 0; s[0] != 0; index += 1 {
			if chain_loader_is(name, cstring(s), suffix) {
				return index, cstring(s)
			}
			s = s[chain_loader_cstring_len(cstring(s))+1:]
		}
		return -1, nil
	}

	// Anonymous memory, which is zeroed
	chain_loader_alloc :: proc "contextless" (size: uintptr) -> uintptr {
		m := intrinsics.syscall(SYS_mmap, 0, size, PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANONYMOUS, ~uintptr(0), 0)
		if chain_loader_failed(m) {
			chain_loader_die("out of memory", nil)
		}
		return m
	}

	// A function the system's libraries do not have is only an error once it is called
	chain_loader_trap :: proc "contextless" (name, version: cstring) -> uintptr #no_bounds_check {
		if chain_loader.traps == nil {
			chain_loader.traps = ([^]u8)(rawptr(chain_loader_alloc(TRAPS_SIZE)))
		}

		if (chain_loader.traps_used+1)*TRAP_SIZE > TRAPS_SIZE {
			chain_loader_die("too many functions missing from this system's libraries, such as ", name, version)
		}

		trap := chain_loader.traps[chain_loader.traps_used*TRAP_SIZE:]
		chain_loader.traps_used += 1

		chain_loader_copy(trap, &chain_loader_trap_code[0], len(chain_loader_trap_code))
		words := ([^]uintptr)(rawptr(&trap[len(chain_loader_trap_code)]))
		words[0] = uintptr(rawptr(name))
		words[1] = uintptr(rawptr(version))
		words[2] = uintptr(rawptr(chain_loader_missing))
		return uintptr(rawptr(trap))
	}

	chain_loader_missing :: proc "c" (name, version: cstring) -> ! {
		chain_loader_write(string(chain_loader.unloaded[:chain_loader.unloaded_n]))
		chain_loader_die("this system's libraries have no ", name, version)
	}

	// Keeps `why`, from `dlerror`, as a line of `chain_loader.unloaded`, or nothing when it does not fit
	chain_loader_unloaded :: proc "contextless" (why: cstring) #no_bounds_check {
		PREFIX :: "odin: "
		n   := chain_loader_cstring_len(why)
		buf := chain_loader.unloaded[chain_loader.unloaded_n:]
		if len(PREFIX) + n + 1 > len(buf) {
			return
		}
		chain_loader_copy(&buf[0], raw_data(string(PREFIX)), len(PREFIX))
		chain_loader_copy(&buf[len(PREFIX)], ([^]u8)(rawptr(why)), n)
		buf[len(PREFIX) + n] = '\n'
		chain_loader.unloaded_n += len(PREFIX) + n + 1
	}

	// `msg`, then `name`, or `name@version`
	chain_loader_die :: proc "contextless" (msg: string, name: cstring, version: cstring = nil) -> ! #no_bounds_check {
		chain_loader_write("odin: ")
		chain_loader_write(msg)
		if name != nil {
			chain_loader_write(string(([^]u8)(rawptr(name))[:chain_loader_cstring_len(name)]))
		}
		if version != nil {
			chain_loader_write("@")
			chain_loader_write(string(([^]u8)(rawptr(version))[:chain_loader_cstring_len(version)]))
		}
		chain_loader_write("\n")

		for {
			intrinsics.syscall(SYS_exit_group, 127)
		}
	}

	chain_loader_write :: proc "contextless" (s: string) {
		intrinsics.syscall(SYS_write, 2, uintptr(raw_data(s)), uintptr(len(s)))
	}

	// The kernel's page size, which is 4, 16, or 64 KiB on arm64
	chain_loader_trunc :: #force_inline proc "contextless" (x: uintptr) -> uintptr {
		return x &~ (chain_loader.page_size-1)
	}

	chain_loader_round :: #force_inline proc "contextless" (x: uintptr) -> uintptr {
		return chain_loader_trunc(x + chain_loader.page_size-1)
	}

	// The address of a function that C archives built against glibc call and musl lacks, or nil. On a 64-bit system,
	// a large-file name is the same function as the name without the 64. The checked functions of `_FORTIFY_SOURCE`
	// are written here
	chain_loader_fallback :: proc "contextless" (name: cstring) -> rawptr {
		if _, stem := chain_loader_match(CHAIN_LOADER_LFS64, name, "64"); stem != nil {
			return rawptr(chain_loader_lookup(stem, nil))
		}
		// The `pthread_atfork` of glibc's `libc_nonshared.a` passes its handlers and the caller's `__dso_handle` to `__register_atfork`. musl's `pthread_atfork` takes the handlers, and a C function ignores a fourth argument it does not take
		if chain_loader_is(name, "__register_atfork") {
			return rawptr(chain_loader_lookup("pthread_atfork", nil))
		}
		// glibc 2.38's C23 forms of the strto and scanf functions read a `0b` prefix, and bind to the forms without it. The scanf ones bind to the `__isoc99_` ones: glibc's plain ones read `%as` as GNU's allocation. musl has no `_l` forms. There, one taking a locale binds to the form without: musl's ignore the locale, and a C function ignores a fourth argument it does not take
		if n := chain_loader_cstring_len(name); n < 32 && chain_loader_starts(name, "__isoc23_") {
			c99: [32]u8 = ---
			chain_loader_copy(&c99[0], ([^]u8)(rawptr(name)), n+1)
			c99[6], c99[7] = '9', '9'
			if chain_loader_is(cstring(&c99[n-5]), "scanf") {
				return rawptr(chain_loader_lookup(cstring(&c99[0]), nil))
			}
			stem := cstring(&c99[9])
			if f := chain_loader_lookup(stem, nil); f != 0 || !chain_loader_is(cstring(&c99[n-2]), "_l") {
				return rawptr(f)
			}
			c99[n-2] = 0
			return rawptr(chain_loader_lookup(stem, nil))
		}
		// One that differs only in its locking, or in the width of its offset on a 32-bit system, is the same function
		index, _ := chain_loader_match(CHAIN_LOADER_CHECKED, name)
		switch index {
		case 0:  return rawptr(__asprintf_chk)
		case 1:  return rawptr(__confstr_chk)
		case 2:  return rawptr(__dprintf_chk)
		case 3:  return rawptr(__explicit_bzero_chk)
		case 4:  return rawptr(__fdelt_chk)
		case 5:  return rawptr(__fgets_chk)
		case 6:  return rawptr(__fgets_chk)
		case 7:  return rawptr(__fgetws_chk)
		case 8:  return rawptr(__fgetws_chk)
		case 9:  return rawptr(__fprintf_chk)
		case 10: return rawptr(__fread_chk)
		case 11: return rawptr(__fread_chk)
		case 12: return rawptr(__fwprintf_chk)
		case 13: return rawptr(__getcwd_chk)
		case 14: return rawptr(__getdomainname_chk)
		case 15: return rawptr(__getgroups_chk)
		case 16: return rawptr(__gethostname_chk)
		case 17: return rawptr(__getlogin_r_chk)
		case 18: return rawptr(__gets_chk)
		case 19: return rawptr(__getwd_chk)
		case 20: return rawptr(__inet_ntop_chk)
		case 21: return rawptr(__inet_pton_chk)
		case 22: return rawptr(__longjmp_chk)
		case 23: return rawptr(__mbsnrtowcs_chk)
		case 24: return rawptr(__mbsrtowcs_chk)
		case 25: return rawptr(__mbstowcs_chk)
		case 26: return rawptr(__memcpy_chk)
		case 27: return rawptr(__memmove_chk)
		case 28: return rawptr(__mempcpy_chk)
		case 29: return rawptr(__memset_chk)
		case 30: return rawptr(__memset_explicit_chk)
		case 31: return rawptr(__poll_chk)
		case 32: return rawptr(__ppoll_chk)
		case 33: return rawptr(__pread_chk)
		case 34: return rawptr(__pread_chk)
		case 35: return rawptr(__printf_chk)
		case 36: return rawptr(__ptsname_r_chk)
		case 37: return rawptr(__read_chk)
		case 38: return rawptr(__readlink_chk)
		case 39: return rawptr(__readlinkat_chk)
		case 40: return rawptr(__realpath_chk)
		case 41: return rawptr(__recv_chk)
		case 42: return rawptr(__recvfrom_chk)
		case 43: return rawptr(__snprintf_chk)
		case 44: return rawptr(__sprintf_chk)
		case 45: return rawptr(__stpcpy_chk)
		case 46: return rawptr(__stpncpy_chk)
		case 47: return rawptr(__strcat_chk)
		case 48: return rawptr(__strcpy_chk)
		case 49: return rawptr(__strlcat_chk)
		case 50: return rawptr(__strlcpy_chk)
		case 51: return rawptr(__strncat_chk)
		case 52: return rawptr(__strncpy_chk)
		case 53: return rawptr(__swprintf_chk)
		case 54: return rawptr(__syslog_chk)
		case 55: return rawptr(__ttyname_r_chk)
		case 56: return rawptr(__vasprintf_chk)
		case 57: return rawptr(__vdprintf_chk)
		case 58: return rawptr(__vfprintf_chk)
		case 59: return rawptr(__vfwprintf_chk)
		case 60: return rawptr(__vprintf_chk)
		case 61: return rawptr(__vsnprintf_chk)
		case 62: return rawptr(__vsprintf_chk)
		case 63: return rawptr(__vswprintf_chk)
		case 64: return rawptr(__vsyslog_chk)
		case 65: return rawptr(__vwprintf_chk)
		case 66: return rawptr(__wcpcpy_chk)
		case 67: return rawptr(__wcpncpy_chk)
		case 68: return rawptr(__wcrtomb_chk)
		case 69: return rawptr(__wcscat_chk)
		case 70: return rawptr(__wcscpy_chk)
		case 71: return rawptr(__wcslcat_chk)
		case 72: return rawptr(__wcslcpy_chk)
		case 73: return rawptr(__wcsncat_chk)
		case 74: return rawptr(__wcsncpy_chk)
		case 75: return rawptr(__wcsnrtombs_chk)
		case 76: return rawptr(__wcsrtombs_chk)
		case 77: return rawptr(__wcstombs_chk)
		case 78: return rawptr(__wctomb_chk)
		case 79: return rawptr(__wmemcpy_chk)
		case 80: return rawptr(__wmemmove_chk)
		case 81: return rawptr(__wmempcpy_chk)
		case 82: return rawptr(__wmemset_chk)
		case 83: return rawptr(__wprintf_chk)
		}
		return nil
	}

	// glibc's checked functions, in the order of `chain_loader_fallback`'s cases. Not `__obstack_printf_chk` and `__obstack_vprintf_chk`: musl has no obstacks. Not `__ppoll64_chk` either: only 32-bit systems have it
	CHAIN_LOADER_CHECKED ::
		"__asprintf_chk\x00__confstr_chk\x00__dprintf_chk\x00__explicit_bzero_chk\x00__fdelt_chk\x00__fgets_chk\x00" +
		"__fgets_unlocked_chk\x00__fgetws_chk\x00__fgetws_unlocked_chk\x00__fprintf_chk\x00__fread_chk\x00" +
		"__fread_unlocked_chk\x00__fwprintf_chk\x00__getcwd_chk\x00__getdomainname_chk\x00__getgroups_chk\x00" +
		"__gethostname_chk\x00__getlogin_r_chk\x00__gets_chk\x00__getwd_chk\x00__inet_ntop_chk\x00__inet_pton_chk\x00" +
		"__longjmp_chk\x00__mbsnrtowcs_chk\x00__mbsrtowcs_chk\x00__mbstowcs_chk\x00__memcpy_chk\x00__memmove_chk\x00" +
		"__mempcpy_chk\x00__memset_chk\x00__memset_explicit_chk\x00__poll_chk\x00__ppoll_chk\x00__pread64_chk\x00" +
		"__pread_chk\x00__printf_chk\x00__ptsname_r_chk\x00__read_chk\x00__readlink_chk\x00__readlinkat_chk\x00" +
		"__realpath_chk\x00__recv_chk\x00__recvfrom_chk\x00__snprintf_chk\x00__sprintf_chk\x00__stpcpy_chk\x00" +
		"__stpncpy_chk\x00__strcat_chk\x00__strcpy_chk\x00__strlcat_chk\x00__strlcpy_chk\x00__strncat_chk\x00" +
		"__strncpy_chk\x00__swprintf_chk\x00__syslog_chk\x00__ttyname_r_chk\x00__vasprintf_chk\x00__vdprintf_chk\x00" +
		"__vfprintf_chk\x00__vfwprintf_chk\x00__vprintf_chk\x00__vsnprintf_chk\x00__vsprintf_chk\x00__vswprintf_chk\x00" +
		"__vsyslog_chk\x00__vwprintf_chk\x00__wcpcpy_chk\x00__wcpncpy_chk\x00__wcrtomb_chk\x00__wcscat_chk\x00" +
		"__wcscpy_chk\x00__wcslcat_chk\x00__wcslcpy_chk\x00__wcsncat_chk\x00__wcsncpy_chk\x00__wcsnrtombs_chk\x00" +
		"__wcsrtombs_chk\x00__wcstombs_chk\x00__wctomb_chk\x00__wmemcpy_chk\x00__wmemmove_chk\x00__wmempcpy_chk\x00" +
		"__wmemset_chk\x00__wprintf_chk\x00"

	CHAIN_LOADER_LFS64 ::
		"__fxstat\x00__fxstatat\x00__lxstat\x00__xstat\x00aio_cancel\x00aio_error\x00aio_fsync\x00aio_read\x00aio_return\x00" +
		"aio_suspend\x00aio_write\x00alphasort\x00creat\x00fallocate\x00fcntl\x00fgetpos\x00fopen\x00freopen\x00fseeko\x00" +
		"fsetpos\x00fstat\x00fstatat\x00fstatfs\x00fstatvfs\x00ftello\x00ftruncate\x00ftw\x00getdents\x00getrlimit\x00" +
		"glob\x00globfree\x00lio_listio\x00lseek\x00lstat\x00mkostemp\x00mkostemps\x00mkstemp\x00mkstemps\x00mmap\x00nftw\x00" +
		"open\x00openat\x00posix_fadvise\x00posix_fallocate\x00pread\x00preadv\x00prlimit\x00pwrite\x00pwritev\x00readdir\x00" +
		"scandir\x00sendfile\x00setrlimit\x00stat\x00statfs\x00statvfs\x00tmpfile\x00truncate\x00versionsort\x00"

	// The C library's function `name`, looked up the first time a checked function calls it and kept in `slot`: no executable references the functions only the checked ones call
	chain_loader_libc :: proc "contextless" (slot: ^rawptr, name: cstring) -> rawptr {
		f := intrinsics.atomic_load_explicit(slot, .Relaxed)
		if f == nil {
			f = rawptr(chain_loader_lookup(name, nil))
			if f == nil {
				chain_loader_missing(name, nil)
			}
			intrinsics.atomic_store_explicit(slot, f, .Relaxed)
		}
		return f
	}

	// C passes a `va_list` by value: on amd64 an array, passed by its address, and on arm64 a struct of more than 16
	// bytes, passed by the address of a copy. The functions here take its address on both
	Chain_Loader_Va_List :: ^intrinsics.c_va_list when ODIN_ARCH == .amd64 else intrinsics.c_va_list

	chain_loader_va :: #force_inline proc "contextless" (ap: ^intrinsics.c_va_list) -> Chain_Loader_Va_List {
		when ODIN_ARCH == .amd64 {
			return ap
		} else {
			return ap^
		}
	}

	// Each checked function is given the size of what it writes to, `max(uint)` when the compiler does not know it, in
	// the units it writes: `wchar_t`, 4 bytes, for the wide ones. Their `flag` asks for checks of the format string,
	// which are left out
	chain_loader_check :: proc "contextless" (ok: bool, name: cstring) {
		if !ok {
			chain_loader_die("buffer overflow detected by ", name)
		}
	}

	// The length of the string `s` of `size`-byte characters, at most `max`
	chain_loader_strnlen :: proc "contextless" (s: rawptr, size: uint, max := max(uint)) -> (n: uint) #no_bounds_check {
		for n < max && (size == 1 && ([^]u8)(s)[n] != 0 || size == 4 && ([^]u32)(s)[n] != 0) {
			n += 1
		}
		return
	}

	// Copies `n` elements of `size` bytes to `dst`, which has room for `dst_len` of them, and returns the end of the copy
	chain_loader_move :: proc "contextless" (dst, src: rawptr, n, dst_len, size: uint, name: cstring) -> rawptr {
		chain_loader_check(n <= dst_len, name)
		intrinsics.mem_copy(dst, src, int(n*size))
		return rawptr(uintptr(dst) + uintptr(n*size))
	}

	// Writes `n` characters of `src` and a NUL at character `at` of `dst`, which has room for `dst_len` characters of `size` bytes, and returns where the NUL went
	chain_loader_append :: proc "contextless" (dst, src: rawptr, at, n, dst_len, size: uint, name: cstring) -> rawptr {
		chain_loader_check(at + n < dst_len, name)
		end := chain_loader_move(rawptr(uintptr(dst) + uintptr(at*size)), src, n, n, size, name)
		intrinsics.mem_zero(end, int(size))
		return end
	}

	// Copies at most `n` characters of `src` to `dst`, which has room for `dst_len` of them, and fills the rest of the `n` with NULs, as `strncpy` does. Returns the end of the string copied
	chain_loader_pad :: proc "contextless" (dst, src: rawptr, n, dst_len, size: uint, name: cstring) -> rawptr {
		chain_loader_check(n <= dst_len, name)
		m   := chain_loader_strnlen(src, size, n)
		end := chain_loader_move(dst, src, m, m, size, name)
		intrinsics.mem_zero(end, int((n - m)*size))
		return end
	}

	// `strlcat`, or `strlcpy` when not `cat`, for a `dst` with room for `dst_len` characters: the length of the string it tried to make
	chain_loader_lcat :: proc "contextless" (dst, src: rawptr, n, dst_len, size: uint, cat: bool, name: cstring) -> uint {
		chain_loader_check(n <= dst_len, name)
		at := chain_loader_strnlen(dst, size, n) if cat else 0
		l  := chain_loader_strnlen(src, size)
		if at < n {
			chain_loader_append(dst, src, at, min(l, n - at - 1), n, size, name)
		}
		return at + l
	}

	chain_loader_mb_cur_max :: proc "contextless" () -> uint {
		@(static) f: rawptr
		return (cast(proc "c" () -> uint)chain_loader_libc(&f, "__ctype_get_mb_cur_max"))()
	}

	__memcpy_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		chain_loader_move(dst, src, n, dst_len, 1, "__memcpy_chk")
		return dst
	}

	__memmove_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		chain_loader_move(dst, src, n, dst_len, 1, "__memmove_chk")
		return dst
	}

	__mempcpy_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		return chain_loader_move(dst, src, n, dst_len, 1, "__mempcpy_chk")
	}

	__wmemcpy_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		chain_loader_move(dst, src, n, dst_len, 4, "__wmemcpy_chk")
		return dst
	}

	__wmemmove_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		chain_loader_move(dst, src, n, dst_len, 4, "__wmemmove_chk")
		return dst
	}

	__wmempcpy_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		return chain_loader_move(dst, src, n, dst_len, 4, "__wmempcpy_chk")
	}

	__memset_chk :: proc "c" (dst: rawptr, c: i32, n, dst_len: uint) -> rawptr {
		chain_loader_check(n <= dst_len, "__memset_chk")
		return memset(dst, c, int(n))
	}

	__wmemset_chk :: proc "c" (dst: [^]u32, c: u32, n, dst_len: uint) -> [^]u32 #no_bounds_check {
		chain_loader_check(n <= dst_len, "__wmemset_chk")
		for i in 0..<n {
			dst[i] = c
		}
		return dst
	}

	__memset_explicit_chk :: proc "c" (dst: [^]u8, c: i32, n, dst_len: uint) -> [^]u8 #no_bounds_check {
		chain_loader_check(n <= dst_len, "__memset_explicit_chk")
		for i in 0..<n {
			intrinsics.volatile_store(&dst[i], u8(c))
		}
		return dst
	}

	__explicit_bzero_chk :: proc "c" (dst: rawptr, n, dst_len: uint) {
		chain_loader_check(n <= dst_len, "__explicit_bzero_chk")
		intrinsics.mem_zero_volatile(dst, int(n))
	}

	__strcpy_chk :: proc "c" (dst, src: rawptr, dst_len: uint) -> rawptr {
		chain_loader_append(dst, src, 0, chain_loader_strnlen(src, 1), dst_len, 1, "__strcpy_chk")
		return dst
	}

	__stpcpy_chk :: proc "c" (dst, src: rawptr, dst_len: uint) -> rawptr {
		return chain_loader_append(dst, src, 0, chain_loader_strnlen(src, 1), dst_len, 1, "__stpcpy_chk")
	}

	__wcscpy_chk :: proc "c" (dst, src: rawptr, dst_len: uint) -> rawptr {
		chain_loader_append(dst, src, 0, chain_loader_strnlen(src, 4), dst_len, 4, "__wcscpy_chk")
		return dst
	}

	__wcpcpy_chk :: proc "c" (dst, src: rawptr, dst_len: uint) -> rawptr {
		return chain_loader_append(dst, src, 0, chain_loader_strnlen(src, 4), dst_len, 4, "__wcpcpy_chk")
	}

	__strcat_chk :: proc "c" (dst, src: rawptr, dst_len: uint) -> rawptr {
		chain_loader_append(dst, src, chain_loader_strnlen(dst, 1), chain_loader_strnlen(src, 1), dst_len, 1, "__strcat_chk")
		return dst
	}

	__strncat_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		chain_loader_append(dst, src, chain_loader_strnlen(dst, 1), chain_loader_strnlen(src, 1, n), dst_len, 1, "__strncat_chk")
		return dst
	}

	__wcscat_chk :: proc "c" (dst, src: rawptr, dst_len: uint) -> rawptr {
		chain_loader_append(dst, src, chain_loader_strnlen(dst, 4), chain_loader_strnlen(src, 4), dst_len, 4, "__wcscat_chk")
		return dst
	}

	__wcsncat_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		chain_loader_append(dst, src, chain_loader_strnlen(dst, 4), chain_loader_strnlen(src, 4, n), dst_len, 4, "__wcsncat_chk")
		return dst
	}

	__strncpy_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		chain_loader_pad(dst, src, n, dst_len, 1, "__strncpy_chk")
		return dst
	}

	__stpncpy_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		return chain_loader_pad(dst, src, n, dst_len, 1, "__stpncpy_chk")
	}

	__wcsncpy_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		chain_loader_pad(dst, src, n, dst_len, 4, "__wcsncpy_chk")
		return dst
	}

	__wcpncpy_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> rawptr {
		return chain_loader_pad(dst, src, n, dst_len, 4, "__wcpncpy_chk")
	}

	__strlcpy_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> uint {
		return chain_loader_lcat(dst, src, n, dst_len, 1, false, "__strlcpy_chk")
	}

	__strlcat_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> uint {
		return chain_loader_lcat(dst, src, n, dst_len, 1, true, "__strlcat_chk")
	}

	__wcslcpy_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> uint {
		return chain_loader_lcat(dst, src, n, dst_len, 4, false, "__wcslcpy_chk")
	}

	__wcslcat_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> uint {
		return chain_loader_lcat(dst, src, n, dst_len, 4, true, "__wcslcat_chk")
	}

	__fgets_chk :: proc "c" (s: rawptr, size: uint, n: i32, stream: rawptr) -> rawptr {
		chain_loader_check(n <= 0 || uint(n) <= size, "__fgets_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, i32, rawptr) -> rawptr)chain_loader_libc(&f, "fgets"))(s, n, stream)
	}

	__fgetws_chk :: proc "c" (s: rawptr, size: uint, n: i32, stream: rawptr) -> rawptr {
		chain_loader_check(n <= 0 || uint(n) <= size, "__fgetws_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, i32, rawptr) -> rawptr)chain_loader_libc(&f, "fgetws"))(s, n, stream)
	}

	__fread_chk :: proc "c" (ptr: rawptr, ptr_len, size, n: uint, stream: rawptr) -> uint {
		bytes, overflow := intrinsics.overflow_mul(size, n)
		chain_loader_check(!overflow && bytes <= ptr_len, "__fread_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, uint, uint, rawptr) -> uint)chain_loader_libc(&f, "fread"))(ptr, size, n, stream)
	}

	// A line from stdin, without its newline
	__gets_chk :: proc "c" (s: [^]u8, size: uint) -> [^]u8 #no_bounds_check {
		@(static) f: rawptr
		getchar := cast(proc "c" () -> i32)chain_loader_libc(&f, "getchar")
		n: uint
		for c := getchar(); c != '\n'; c = getchar() {
			if c < 0 { // the end of the file, or an error
				if n == 0 {
					return nil
				}
				break
			}
			chain_loader_check(n + 1 < size, "__gets_chk")
			s[n] = u8(c)
			n += 1
		}
		chain_loader_check(n < size, "__gets_chk")
		s[n] = 0
		return s
	}

	__read_chk :: proc "c" (fd: i32, buf: rawptr, n, buf_len: uint) -> int {
		chain_loader_check(n <= buf_len, "__read_chk")
		@(static) f: rawptr
		return (cast(proc "c" (i32, rawptr, uint) -> int)chain_loader_libc(&f, "read"))(fd, buf, n)
	}

	__pread_chk :: proc "c" (fd: i32, buf: rawptr, n: uint, offset: i64, buf_len: uint) -> int {
		chain_loader_check(n <= buf_len, "__pread_chk")
		@(static) f: rawptr
		return (cast(proc "c" (i32, rawptr, uint, i64) -> int)chain_loader_libc(&f, "pread"))(fd, buf, n, offset)
	}

	__recv_chk :: proc "c" (fd: i32, buf: rawptr, n, buf_len: uint, flags: i32) -> int {
		chain_loader_check(n <= buf_len, "__recv_chk")
		@(static) f: rawptr
		return (cast(proc "c" (i32, rawptr, uint, i32) -> int)chain_loader_libc(&f, "recv"))(fd, buf, n, flags)
	}

	__recvfrom_chk :: proc "c" (fd: i32, buf: rawptr, n, buf_len: uint, flags: i32, addr, addr_len: rawptr) -> int {
		chain_loader_check(n <= buf_len, "__recvfrom_chk")
		@(static) f: rawptr
		return (cast(proc "c" (i32, rawptr, uint, i32, rawptr, rawptr) -> int)chain_loader_libc(&f, "recvfrom"))(fd, buf, n, flags, addr, addr_len)
	}

	__readlink_chk :: proc "c" (path: cstring, buf: rawptr, n, buf_len: uint) -> int {
		chain_loader_check(n <= buf_len, "__readlink_chk")
		@(static) f: rawptr
		return (cast(proc "c" (cstring, rawptr, uint) -> int)chain_loader_libc(&f, "readlink"))(path, buf, n)
	}

	__readlinkat_chk :: proc "c" (fd: i32, path: cstring, buf: rawptr, n, buf_len: uint) -> int {
		chain_loader_check(n <= buf_len, "__readlinkat_chk")
		@(static) f: rawptr
		return (cast(proc "c" (i32, cstring, rawptr, uint) -> int)chain_loader_libc(&f, "readlinkat"))(fd, path, buf, n)
	}

	__getcwd_chk :: proc "c" (buf: rawptr, n, buf_len: uint) -> rawptr {
		chain_loader_check(n <= buf_len, "__getcwd_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, uint) -> rawptr)chain_loader_libc(&f, "getcwd"))(buf, n)
	}

	// `getwd` fills a buffer it takes to have room for any path: here, one that does not fit is the overflow
	__getwd_chk :: proc "c" (buf: rawptr, buf_len: uint) -> rawptr {
		path := __getcwd_chk(buf, buf_len, buf_len)
		@(static) f: rawptr
		chain_loader_check(path != nil || (cast(proc "c" () -> ^i32)chain_loader_libc(&f, "__errno_location"))()^ != 34 /*ERANGE*/, "__getwd_chk")
		return path
	}

	__realpath_chk :: proc "c" (path: cstring, resolved: rawptr, resolved_len: uint) -> rawptr {
		chain_loader_check(resolved_len >= 4096 /*PATH_MAX*/, "__realpath_chk")
		@(static) f: rawptr
		return (cast(proc "c" (cstring, rawptr) -> rawptr)chain_loader_libc(&f, "realpath"))(path, resolved)
	}

	__confstr_chk :: proc "c" (name: i32, buf: rawptr, n, buf_len: uint) -> uint {
		chain_loader_check(n <= buf_len, "__confstr_chk")
		@(static) f: rawptr
		return (cast(proc "c" (i32, rawptr, uint) -> uint)chain_loader_libc(&f, "confstr"))(name, buf, n)
	}

	// The `n` of these is what the caller says the buffer holds, and `buf_len` what it does
	__getdomainname_chk :: proc "c" (buf: rawptr, n, buf_len: uint) -> i32 {
		chain_loader_check(n <= buf_len, "__getdomainname_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, uint) -> i32)chain_loader_libc(&f, "getdomainname"))(buf, n)
	}

	__gethostname_chk :: proc "c" (buf: rawptr, n, buf_len: uint) -> i32 {
		chain_loader_check(n <= buf_len, "__gethostname_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, uint) -> i32)chain_loader_libc(&f, "gethostname"))(buf, n)
	}

	__getlogin_r_chk :: proc "c" (buf: rawptr, n, buf_len: uint) -> i32 {
		chain_loader_check(n <= buf_len, "__getlogin_r_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, uint) -> i32)chain_loader_libc(&f, "getlogin_r"))(buf, n)
	}

	__ttyname_r_chk :: proc "c" (fd: i32, buf: rawptr, n, buf_len: uint) -> i32 {
		chain_loader_check(n <= buf_len, "__ttyname_r_chk")
		@(static) f: rawptr
		return (cast(proc "c" (i32, rawptr, uint) -> i32)chain_loader_libc(&f, "ttyname_r"))(fd, buf, n)
	}

	__ptsname_r_chk :: proc "c" (fd: i32, buf: rawptr, n, buf_len: uint) -> i32 {
		chain_loader_check(n <= buf_len, "__ptsname_r_chk")
		@(static) f: rawptr
		return (cast(proc "c" (i32, rawptr, uint) -> i32)chain_loader_libc(&f, "ptsname_r"))(fd, buf, n)
	}

	__getgroups_chk :: proc "c" (n: i32, list: rawptr, list_len: uint) -> i32 {
		chain_loader_check(n <= 0 || uint(n) <= list_len / size_of(u32), "__getgroups_chk") // a `gid_t` is 4 bytes
		@(static) f: rawptr
		return (cast(proc "c" (i32, rawptr) -> i32)chain_loader_libc(&f, "getgroups"))(n, list)
	}

	__poll_chk :: proc "c" (fds: rawptr, n: uint, timeout: i32, fds_len: uint) -> i32 {
		chain_loader_check(n <= fds_len / 8, "__poll_chk") // a `struct pollfd` is 8 bytes
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, uint, i32) -> i32)chain_loader_libc(&f, "poll"))(fds, n, timeout)
	}

	__ppoll_chk :: proc "c" (fds: rawptr, n: uint, timeout, sigmask: rawptr, fds_len: uint) -> i32 {
		chain_loader_check(n <= fds_len / 8, "__ppoll_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, uint, rawptr, rawptr) -> i32)chain_loader_libc(&f, "ppoll"))(fds, n, timeout, sigmask)
	}

	// The index of the word of an `fd_set` that holds `fd`, which `FD_SET` and its kin check is below `FD_SETSIZE`
	__fdelt_chk :: proc "c" (fd: int) -> int {
		chain_loader_check(0 <= fd && fd < 1024, "__fdelt_chk")
		return fd / (8*size_of(int))
	}

	__inet_ntop_chk :: proc "c" (af: i32, src, dst: rawptr, n: u32, dst_len: uint) -> cstring {
		chain_loader_check(uint(n) <= dst_len, "__inet_ntop_chk")
		@(static) f: rawptr
		return (cast(proc "c" (i32, rawptr, rawptr, u32) -> cstring)chain_loader_libc(&f, "inet_ntop"))(af, src, dst, n)
	}

	// An address of `AF_INET` is 4 bytes and one of `AF_INET6` 16; `inet_pton` writes nothing for another family
	__inet_pton_chk :: proc "c" (af: i32, src: cstring, dst: rawptr, dst_len: uint) -> i32 {
		need: uint = 4 if af == 2 else 16 if af == 10 else 0
		chain_loader_check(need <= dst_len, "__inet_pton_chk")
		@(static) f: rawptr
		return (cast(proc "c" (i32, cstring, rawptr) -> i32)chain_loader_libc(&f, "inet_pton"))(af, src, dst)
	}

	__mbstowcs_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> uint {
		chain_loader_check(n <= dst_len, "__mbstowcs_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, rawptr, uint) -> uint)chain_loader_libc(&f, "mbstowcs"))(dst, src, n)
	}

	__wcstombs_chk :: proc "c" (dst, src: rawptr, n, dst_len: uint) -> uint {
		chain_loader_check(n <= dst_len, "__wcstombs_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, rawptr, uint) -> uint)chain_loader_libc(&f, "wcstombs"))(dst, src, n)
	}

	__mbsrtowcs_chk :: proc "c" (dst, src: rawptr, n: uint, state: rawptr, dst_len: uint) -> uint {
		chain_loader_check(n <= dst_len, "__mbsrtowcs_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, rawptr, uint, rawptr) -> uint)chain_loader_libc(&f, "mbsrtowcs"))(dst, src, n, state)
	}

	__wcsrtombs_chk :: proc "c" (dst, src: rawptr, n: uint, state: rawptr, dst_len: uint) -> uint {
		chain_loader_check(n <= dst_len, "__wcsrtombs_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, rawptr, uint, rawptr) -> uint)chain_loader_libc(&f, "wcsrtombs"))(dst, src, n, state)
	}

	__mbsnrtowcs_chk :: proc "c" (dst, src: rawptr, src_n, n: uint, state: rawptr, dst_len: uint) -> uint {
		chain_loader_check(n <= dst_len, "__mbsnrtowcs_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, rawptr, uint, uint, rawptr) -> uint)chain_loader_libc(&f, "mbsnrtowcs"))(dst, src, src_n, n, state)
	}

	__wcsnrtombs_chk :: proc "c" (dst, src: rawptr, src_n, n: uint, state: rawptr, dst_len: uint) -> uint {
		chain_loader_check(n <= dst_len, "__wcsnrtombs_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, rawptr, uint, uint, rawptr) -> uint)chain_loader_libc(&f, "wcsnrtombs"))(dst, src, src_n, n, state)
	}

	// The longest character the locale has, `MB_CUR_MAX`, must fit
	__wcrtomb_chk :: proc "c" (s: rawptr, c: u32, state: rawptr, s_len: uint) -> uint {
		chain_loader_check(chain_loader_mb_cur_max() <= s_len, "__wcrtomb_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, u32, rawptr) -> uint)chain_loader_libc(&f, "wcrtomb"))(s, c, state)
	}

	__wctomb_chk :: proc "c" (s: rawptr, c: u32, s_len: uint) -> i32 {
		chain_loader_check(chain_loader_mb_cur_max() <= s_len, "__wctomb_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, u32) -> i32)chain_loader_libc(&f, "wctomb"))(s, c)
	}

	__longjmp_chk :: proc "c" (env: rawptr, value: i32) -> ! {
		@(static) f: rawptr
		(cast(proc "c" (rawptr, i32) -> !)chain_loader_libc(&f, "longjmp"))(env, value)
	}

	__printf_chk :: proc "c" (flag: i32, format: cstring, #c_vararg args: ..any) -> i32 {
		ap: intrinsics.c_va_list
		intrinsics.c_va_start(&ap, args)
		defer intrinsics.c_va_end(&ap)
		return __vprintf_chk(flag, format, &ap)
	}

	__vprintf_chk :: proc "c" (flag: i32, format: cstring, ap: ^intrinsics.c_va_list) -> i32 {
		@(static) f: rawptr
		return (cast(proc "c" (cstring, Chain_Loader_Va_List) -> i32)chain_loader_libc(&f, "vprintf"))(format, chain_loader_va(ap))
	}

	__wprintf_chk :: proc "c" (flag: i32, format: rawptr, #c_vararg args: ..any) -> i32 {
		ap: intrinsics.c_va_list
		intrinsics.c_va_start(&ap, args)
		defer intrinsics.c_va_end(&ap)
		return __vwprintf_chk(flag, format, &ap)
	}

	__vwprintf_chk :: proc "c" (flag: i32, format: rawptr, ap: ^intrinsics.c_va_list) -> i32 {
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, Chain_Loader_Va_List) -> i32)chain_loader_libc(&f, "vwprintf"))(format, chain_loader_va(ap))
	}

	__fprintf_chk :: proc "c" (stream: rawptr, flag: i32, format: cstring, #c_vararg args: ..any) -> i32 {
		ap: intrinsics.c_va_list
		intrinsics.c_va_start(&ap, args)
		defer intrinsics.c_va_end(&ap)
		return __vfprintf_chk(stream, flag, format, &ap)
	}

	__vfprintf_chk :: proc "c" (stream: rawptr, flag: i32, format: cstring, ap: ^intrinsics.c_va_list) -> i32 {
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, cstring, Chain_Loader_Va_List) -> i32)chain_loader_libc(&f, "vfprintf"))(stream, format, chain_loader_va(ap))
	}

	__fwprintf_chk :: proc "c" (stream: rawptr, flag: i32, format: rawptr, #c_vararg args: ..any) -> i32 {
		ap: intrinsics.c_va_list
		intrinsics.c_va_start(&ap, args)
		defer intrinsics.c_va_end(&ap)
		return __vfwprintf_chk(stream, flag, format, &ap)
	}

	__vfwprintf_chk :: proc "c" (stream: rawptr, flag: i32, format: rawptr, ap: ^intrinsics.c_va_list) -> i32 {
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, rawptr, Chain_Loader_Va_List) -> i32)chain_loader_libc(&f, "vfwprintf"))(stream, format, chain_loader_va(ap))
	}

	__dprintf_chk :: proc "c" (fd, flag: i32, format: cstring, #c_vararg args: ..any) -> i32 {
		ap: intrinsics.c_va_list
		intrinsics.c_va_start(&ap, args)
		defer intrinsics.c_va_end(&ap)
		return __vdprintf_chk(fd, flag, format, &ap)
	}

	__vdprintf_chk :: proc "c" (fd, flag: i32, format: cstring, ap: ^intrinsics.c_va_list) -> i32 {
		@(static) f: rawptr
		return (cast(proc "c" (i32, cstring, Chain_Loader_Va_List) -> i32)chain_loader_libc(&f, "vdprintf"))(fd, format, chain_loader_va(ap))
	}

	__asprintf_chk :: proc "c" (s: ^cstring, flag: i32, format: cstring, #c_vararg args: ..any) -> i32 {
		ap: intrinsics.c_va_list
		intrinsics.c_va_start(&ap, args)
		defer intrinsics.c_va_end(&ap)
		return __vasprintf_chk(s, flag, format, &ap)
	}

	__vasprintf_chk :: proc "c" (s: ^cstring, flag: i32, format: cstring, ap: ^intrinsics.c_va_list) -> i32 {
		@(static) f: rawptr
		return (cast(proc "c" (^cstring, cstring, Chain_Loader_Va_List) -> i32)chain_loader_libc(&f, "vasprintf"))(s, format, chain_loader_va(ap))
	}

	__sprintf_chk :: proc "c" (s: rawptr, flag: i32, s_len: uint, format: cstring, #c_vararg args: ..any) -> i32 {
		ap: intrinsics.c_va_list
		intrinsics.c_va_start(&ap, args)
		defer intrinsics.c_va_end(&ap)
		return __vsprintf_chk(s, flag, s_len, format, &ap)
	}

	// `vsprintf` writes as much as it is given, so the overflow is found once `vsnprintf` has cut it short
	__vsprintf_chk :: proc "c" (s: rawptr, flag: i32, s_len: uint, format: cstring, ap: ^intrinsics.c_va_list) -> i32 {
		n := __vsnprintf_chk(s, s_len, flag, s_len, format, ap)
		chain_loader_check(n < 0 || uint(n) < s_len, "__vsprintf_chk")
		return n
	}

	__snprintf_chk :: proc "c" (s: rawptr, max_len: uint, flag: i32, s_len: uint, format: cstring, #c_vararg args: ..any) -> i32 {
		ap: intrinsics.c_va_list
		intrinsics.c_va_start(&ap, args)
		defer intrinsics.c_va_end(&ap)
		return __vsnprintf_chk(s, max_len, flag, s_len, format, &ap)
	}

	__vsnprintf_chk :: proc "c" (s: rawptr, max_len: uint, flag: i32, s_len: uint, format: cstring, ap: ^intrinsics.c_va_list) -> i32 {
		chain_loader_check(max_len <= s_len, "__vsnprintf_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, uint, cstring, Chain_Loader_Va_List) -> i32)chain_loader_libc(&f, "vsnprintf"))(s, max_len, format, chain_loader_va(ap))
	}

	__swprintf_chk :: proc "c" (s: rawptr, max_len: uint, flag: i32, s_len: uint, format: rawptr, #c_vararg args: ..any) -> i32 {
		ap: intrinsics.c_va_list
		intrinsics.c_va_start(&ap, args)
		defer intrinsics.c_va_end(&ap)
		return __vswprintf_chk(s, max_len, flag, s_len, format, &ap)
	}

	__vswprintf_chk :: proc "c" (s: rawptr, max_len: uint, flag: i32, s_len: uint, format: rawptr, ap: ^intrinsics.c_va_list) -> i32 {
		chain_loader_check(max_len <= s_len, "__vswprintf_chk")
		@(static) f: rawptr
		return (cast(proc "c" (rawptr, uint, rawptr, Chain_Loader_Va_List) -> i32)chain_loader_libc(&f, "vswprintf"))(s, max_len, format, chain_loader_va(ap))
	}

	__syslog_chk :: proc "c" (priority, flag: i32, format: cstring, #c_vararg args: ..any) {
		ap: intrinsics.c_va_list
		intrinsics.c_va_start(&ap, args)
		defer intrinsics.c_va_end(&ap)
		__vsyslog_chk(priority, flag, format, &ap)
	}

	__vsyslog_chk :: proc "c" (priority, flag: i32, format: cstring, ap: ^intrinsics.c_va_list) {
		@(static) f: rawptr
		(cast(proc "c" (i32, cstring, Chain_Loader_Va_List))chain_loader_libc(&f, "vsyslog"))(priority, format, chain_loader_va(ap))
	}
}
