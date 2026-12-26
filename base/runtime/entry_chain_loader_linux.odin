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

	// What the executable's own dynamic section gives. The sizes are in bytes
	Chain_Loader_Dynamic :: struct {
		strtab:   [^]u8,
		strsz:    int,
		symtab:   [^]Chain_Loader_Sym,
		hash:     [^]u32,
		gnu_hash: [^]u32,
		versym:   [^]u16,
		verneed:  ^Chain_Loader_Verneed,
		rela:     [^]Chain_Loader_Rela,
		relasz:   uintptr,
		jmprel:   [^]Chain_Loader_Rela,
		pltrelsz: uintptr,
		relr:     [^]uintptr,
		relrsz:   uintptr,
		runpath:  uintptr, // an offset into `strtab`, or ~0
		needed:   int,     // how many libraries it needs
	}

	Chain_Loader :: struct {
		base:       uintptr,             // where the kernel mapped the executable
		page_size:  uintptr,
		dynv:       []Chain_Loader_Dyn,  // and its own dynamic section, which the loader never sees
		exe:        Chain_Loader_Dynamic,
		phdrs:      [^]Chain_Loader_Phdr,
		phnum:      int,
		traps:      [^]u8,
		traps_used: int,
		interp:     [256]u8,             // the loader /bin/sh names
		unloaded:   [512]u8,             // why libraries the executable was linked against did not load, a line each
		unloaded_n: int,
	}

	chain_loader: Chain_Loader

	// From `_start`: the stack the kernel set up, where it mapped the executable, its dynamic section, and
	// `_odin_chain_loader_entry`. Returns the loader's entry, which `_start` enters with the same stack
	@(link_name="_odin_chain_loader_start", linkage="strong", require)
	_odin_chain_loader_start :: proc "c" (sp: [^]uintptr, base: uintptr, dynv: [^]Chain_Loader_Dyn, entry: uintptr) -> uintptr #no_bounds_check {
		chain_loader.base = base
		chain_loader_read_dynamic(dynv)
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
		for &d in chain_loader.dynv {
			if d.tag == DT_NEEDED {
				name := cstring(&exe.strtab[d.val])
				if !chain_loader_starts(name, "ld-") && dlopen(name, RTLD_NOW|RTLD_GLOBAL) == nil && dlerror != nil {
					chain_loader_unloaded(dlerror())
				}
			}
		}

		// Until this is done, `memcpy` and `memset` are unresolved like everything else, so no aggregates are zeroed
		// or copied here, which the compiler does through them
		resolve :: proc "contextless" (relocs: [^]Chain_Loader_Rela, size: uintptr) #no_bounds_check {
			exe := &chain_loader.exe
			for &rel in relocs[:size/size_of(Chain_Loader_Rela)] {
				kind := u32(rel.info)
				sym  := &exe.symtab[rel.info >> 32]
				name := cstring(&exe.strtab[sym.name])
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
		for &p in chain_loader.phdrs[:chain_loader.phnum] {
			if p.type == PT_GNU_RELRO {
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
		if exe.versym == nil || chain_loader_got[STUB_DLVSYM] == nil {
			return nil
		}
		index := exe.versym[sym_index] & 0x7fff // the top bit only marks a definition hidden
		if index <= 1 {
			return nil // unversioned
		}
		for need := exe.verneed; need != nil; need = chain_loader_next(need) {
			aux := chain_loader_at(Chain_Loader_Vernaux, need, need.aux)
			for _ in 0..<need.cnt {
				if aux.other == index {
					return cstring(&exe.strtab[aux.name])
				}
				aux = chain_loader_at(Chain_Loader_Vernaux, aux, aux.next)
			}
		}
		return nil
	}

	chain_loader_at :: #force_inline proc "contextless" ($T: typeid, p: rawptr, offset: u32) -> ^T {
		return (^T)(rawptr(uintptr(p) + uintptr(offset)))
	}

	// The next library the executable needs versions of, or nil
	chain_loader_next :: proc "contextless" (need: ^Chain_Loader_Verneed) -> ^Chain_Loader_Verneed {
		return chain_loader_at(Chain_Loader_Verneed, need, need.next) if need.next != 0 else nil
	}

	chain_loader_fini :: proc "c" (_: rawptr) {
		for p := uintptr(&__fini_array_end); p > uintptr(&__fini_array_start); {
			p -= size_of(Chain_Loader_Fini_Proc)
			(^Chain_Loader_Fini_Proc)(rawptr(p))^()
		}
	}

	chain_loader_read_dynamic :: proc "contextless" (dynv: [^]Chain_Loader_Dyn) #no_bounds_check {
		exe := &chain_loader.exe
		exe.runpath = ~uintptr(0)
		n := 0
		for ; dynv[n].tag != DT_NULL; n += 1 {
			val := dynv[n].val
			at  := rawptr(chain_loader.base + val)
			switch dynv[n].tag {
			case DT_STRTAB:            exe.strtab   = ([^]u8)(at)
			case DT_STRSZ:             exe.strsz    = int(val)
			case DT_SYMTAB:            exe.symtab   = ([^]Chain_Loader_Sym)(at)
			case DT_HASH:              exe.hash     = ([^]u32)(at)
			case DT_GNU_HASH:          exe.gnu_hash = ([^]u32)(at)
			case DT_VERSYM:            exe.versym   = ([^]u16)(at)
			case DT_VERNEED:           exe.verneed  = (^Chain_Loader_Verneed)(at)
			case DT_RELA:              exe.rela     = ([^]Chain_Loader_Rela)(at)
			case DT_RELASZ:            exe.relasz   = val
			case DT_JMPREL:            exe.jmprel   = ([^]Chain_Loader_Rela)(at)
			case DT_PLTRELSZ:          exe.pltrelsz = val
			case DT_RELR:              exe.relr     = ([^]uintptr)(at)
			case DT_RELRSZ:            exe.relrsz   = val
			case DT_RUNPATH, DT_RPATH: exe.runpath  = val
			case DT_NEEDED:            exe.needed  += 1
			}
		}
		chain_loader.dynv = dynv[:n]
	}

	// The RELATIVE relocations and DT_RELR, as the loader would for a program it maps
	chain_loader_relocate_self :: proc "contextless" () #no_bounds_check {
		base := chain_loader.base
		exe  := &chain_loader.exe
		for &r in exe.rela[:exe.relasz/size_of(Chain_Loader_Rela)] {
			if u32(r.info) == R_RELATIVE {
				(^uintptr)(rawptr(base + r.offset))^ = base + uintptr(r.addend)
			}
		}

		// An address, then bitmaps of the 63 words after it
		at: uintptr
		for entry in exe.relr[:exe.relrsz/size_of(uintptr)] {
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
		for &p in phdrs[:ehdr.phnum] {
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
		for &p in phdrs[:ehdr.phnum] {
			if p.type == PT_LOAD {
				lo = min(lo, p.vaddr)
				hi = max(hi, p.vaddr + p.memsz)
			}
		}

		lo = chain_loader_trunc(lo)
		hi = chain_loader_round(hi)

		// The whole span first, so that the segments keep their distances
		base = mmap(path, 0, hi - lo, 0, MAP_PRIVATE|MAP_ANONYMOUS, ~uintptr(0), 0) - lo

		for &p in phdrs[:ehdr.phnum] {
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

		nexe := chain_loader_symbol_count()

		// musl's `lgamma` writes `__signgam`, which glibc has only since 2.23: a copy of an older `signgam` gets that name too
		signgam := chain_loader_find(nexe, "signgam") if chain_loader_find(nexe, "__signgam") == 0 else 0

		nsyms := nexe + STUB_SYMBOLS + int(signgam != 0)
		strsz := exe.strsz + len(STUB_STRINGS)

		// The executable's symbols bound the rest: each copy relocation, and each version need the stub keeps, has a
		// definition of its own. Each library the stub needs, other than its own two, is one the executable needs. PT_PHDR,
		// PT_INTERP, and PT_DYNAMIC are the stub's own
		at := uintptr(0)
		take :: proc "contextless" (at: ^uintptr, size: int) -> uintptr {
			p := at^
			at^ = (p + uintptr(size) + 7) &~ 7
			return p
		}
		phdrs_at := take(&at, (chain_loader.phnum + 3)*size_of(Chain_Loader_Phdr))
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

		chain_loader_copy(strs, exe.strtab, exe.strsz)
		chain_loader_copy(strs[exe.strsz:], transmute([^]u8)cstring(STUB_STRINGS), len(STUB_STRINGS))
		chain_loader_copy(([^]u8)(syms), ([^]u8)(exe.symtab), nexe*size_of(Chain_Loader_Sym))
		if exe.versym != nil {
			chain_loader_copy(([^]u8)(vers), ([^]u8)(exe.versym), nexe*size_of(u16))
		}

		// Where each of `STUB_STRINGS` starts
		str := exe.strsz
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
			chain_loader_copy(([^]u8)(&syms[alias]), ([^]u8)(&syms[signgam]), size_of(Chain_Loader_Sym))
			syms[alias].name = u32(next(strs, &str))
			vers[alias]      = vers[signgam]
		}
		nrelas      := STUB_SYMBOLS
		unversioned := false
		for &r in exe.rela[:exe.relasz/size_of(Chain_Loader_Rela)] {
			if u32(r.info) == R_COPY {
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
		for need := exe.verneed; need != nil; need = chain_loader_next(need) {
			o   := (^Chain_Loader_Verneed)(rawptr(out))
			aux := chain_loader_at(Chain_Loader_Vernaux, need, need.aux)
			last: ^Chain_Loader_Vernaux
			for _ in 0..<need.cnt {
				if defines(syms, vers, nexe, aux.other) {
					last = (^Chain_Loader_Vernaux)(rawptr(out + size_of(Chain_Loader_Verneed) + uintptr(o.cnt)*size_of(Chain_Loader_Vernaux)))
					chain_loader_copy(([^]u8)(last), ([^]u8)(aux), size_of(Chain_Loader_Vernaux))
					last.next = size_of(Chain_Loader_Vernaux)
					o.cnt += 1
				}
				aux = chain_loader_at(Chain_Loader_Vernaux, aux, aux.next)
			}
			if last != nil {
				last.next = 0
				o.version = 1
				o.file    = need.file
				o.aux     = size_of(Chain_Loader_Verneed)
				if prev != nil {
					prev.next = u32(uintptr(o) - uintptr(prev))
				}
				prev = o
				out += size_of(Chain_Loader_Verneed) + uintptr(o.cnt)*size_of(Chain_Loader_Vernaux)
				nneeds += 1
				add(dyn, &d, DT_NEEDED, uintptr(need.file))
			}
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
			for need := chain_loader.exe.verneed; need != nil; need = chain_loader_next(need) {
				if chain_loader_is(cstring(&strs[need.file]), name) {
					aux := chain_loader_at(Chain_Loader_Vernaux, need, need.aux)
					return chain_loader_starts(cstring(&strs[aux.name]), "GLIBC_")
				}
			}
			return false
		}
		if unversioned {
			for &e in chain_loader.dynv {
				if e.tag == DT_NEEDED && !skip(dyn, d, strs, e.val) {
					add(dyn, &d, DT_NEEDED, e.val)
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
		for &p in chain_loader.phdrs[:chain_loader.phnum] {
			switch p.type {
			case PT_LOAD, PT_TLS, PT_GNU_EH_FRAME, PT_GNU_STACK, PT_GNU_RELRO:
				chain_loader_copy(([^]u8)(&phdrs[n]), ([^]u8)(&p), size_of(Chain_Loader_Phdr))
				n += 1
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
	chain_loader_symbol_count :: proc "contextless" () -> int #no_bounds_check {
		if hash := chain_loader.exe.hash; hash != nil {
			return int(hash[1])
		}
		h := chain_loader.exe.gnu_hash
		nbuckets, symoffset, bloom_size := h[0], h[1], h[2]
		buckets := h[4 + bloom_size*(size_of(uintptr)/size_of(u32)):]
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
		exe := &chain_loader.exe
		for i in 1..<nexe {
			if exe.symtab[i].shndx != 0 && chain_loader_is(cstring(&exe.strtab[exe.symtab[i].name]), name) {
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
	chain_loader_die :: proc "contextless" (msg: string, name: cstring, version: cstring = nil, end := "\n") -> ! #no_bounds_check {
		chain_loader_write("odin: ")
		chain_loader_write(msg)
		if name != nil {
			chain_loader_write(string(([^]u8)(rawptr(name))[:chain_loader_cstring_len(name)]))
		}
		if version != nil {
			chain_loader_write("@")
			chain_loader_write(string(([^]u8)(rawptr(version))[:chain_loader_cstring_len(version)]))
		}
		chain_loader_write(end)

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
	chain_loader_fallback :: proc "contextless" (name: cstring) -> rawptr #no_bounds_check {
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
		if !chain_loader_starts(name, "__") {
			return nil
		}
		index, _ := chain_loader_match(CHAIN_LOADER_CHECKED_NAMES, cstring(&([^]u8)(rawptr(name))[2]), "_chk")
		if index < 0 {
			return nil
		}
		// The numbers are which argument has how much the function writes, and which has the size of the buffer. A function that differs only in its locking, or in the width of its offset on a 32-bit system, is the same function
		f := Chain_Loader_Checked(index)
		switch f {
		case .confstr:                  return chain_loader_checked(.confstr, 2, 3)
		case .fgets, .fgets_unlocked:   return chain_loader_checked(.fgets, 2, 1)
		case .fgetws, .fgetws_unlocked: return chain_loader_checked(.fgetws, 2, 1)
		case .getcwd:                   return chain_loader_checked(.getcwd, 1, 2)
		case .getdomainname:            return chain_loader_checked(.getdomainname, 1, 2)
		case .getgroups:                return chain_loader_checked(.getgroups, 0, 2)
		case .gethostname:              return chain_loader_checked(.gethostname, 1, 2)
		case .getlogin_r:               return chain_loader_checked(.getlogin_r, 1, 2)
		case .inet_ntop:                return chain_loader_checked(.inet_ntop, 3, 4)
		case .mbsnrtowcs:               return chain_loader_checked(.mbsnrtowcs, 3, 5)
		case .mbsrtowcs:                return chain_loader_checked(.mbsrtowcs, 2, 4)
		case .mbstowcs:                 return chain_loader_checked(.mbstowcs, 2, 3)
		case .memcpy:                   return chain_loader_checked(.memcpy, 2, 3)
		case .memmove:                  return chain_loader_checked(.memmove, 2, 3)
		case .mempcpy:                  return chain_loader_checked(.mempcpy, 2, 3)
		case .memset:                   return chain_loader_checked(.memset, 2, 3)
		case .poll:                     return chain_loader_checked(.poll, 1, 3)
		case .ppoll:                    return chain_loader_checked(.ppoll, 1, 4)
		case .pread, .pread64:          return chain_loader_checked(.pread, 2, 4)
		case .ptsname_r:                return chain_loader_checked(.ptsname_r, 2, 3)
		case .read:                     return chain_loader_checked(.read, 2, 3)
		case .readlink:                 return chain_loader_checked(.readlink, 2, 3)
		case .readlinkat:               return chain_loader_checked(.readlinkat, 3, 4)
		case .recv:                     return chain_loader_checked(.recv, 2, 3)
		case .stpncpy:                  return chain_loader_checked(.stpncpy, 2, 3)
		case .strncpy:                  return chain_loader_checked(.strncpy, 2, 3)
		case .ttyname_r:                return chain_loader_checked(.ttyname_r, 2, 3)
		case .wcpncpy:                  return chain_loader_checked(.wcpncpy, 2, 3)
		case .wcsncpy:                  return chain_loader_checked(.wcsncpy, 2, 3)
		case .wcsnrtombs:               return chain_loader_checked(.wcsnrtombs, 3, 5)
		case .wcsrtombs:                return chain_loader_checked(.wcsrtombs, 2, 4)
		case .wcstombs:                 return chain_loader_checked(.wcstombs, 2, 3)
		case .wmemcpy:                  return chain_loader_checked(.wmemcpy, 2, 3)
		case .wmemmove:                 return chain_loader_checked(.wmemmove, 2, 3)
		case .wmemset:                  return chain_loader_checked(.wmemset, 2, 3)

		case .stpcpy:                   return chain_loader_checked_string(.stpcpy, u8, false, false)
		case .strcat:                   return chain_loader_checked_string(.strcat, u8, true, false)
		case .strcpy:                   return chain_loader_checked_string(.strcpy, u8, false, false)
		case .strncat:                  return chain_loader_checked_string(.strncat, u8, true, true)
		case .wcpcpy:                   return chain_loader_checked_string(.wcpcpy, u32, false, false)
		case .wcscat:                   return chain_loader_checked_string(.wcscat, u32, true, false)
		case .wcscpy:                   return chain_loader_checked_string(.wcscpy, u32, false, false)
		case .wcsncat:                  return chain_loader_checked_string(.wcsncat, u32, true, true)
		case .strlcat:                  return chain_loader_checked_strlcpy(.strlcat, u8, true)
		case .strlcpy:                  return chain_loader_checked_strlcpy(.strlcpy, u8, false)
		case .wcslcat:                  return chain_loader_checked_strlcpy(.wcslcat, u32, true)
		case .wcslcpy:                  return chain_loader_checked_strlcpy(.wcslcpy, u32, false)

		case .printf,   .vprintf:       return chain_loader_checked_printf(.vprintf, f == .printf)
		case .wprintf,  .vwprintf:      return chain_loader_checked_printf(.vwprintf, f == .wprintf)
		case .asprintf, .vasprintf:     return chain_loader_checked_fprintf(.vasprintf, f == .asprintf)
		case .dprintf,  .vdprintf:      return chain_loader_checked_fprintf(.vdprintf, f == .dprintf)
		case .fprintf,  .vfprintf:      return chain_loader_checked_fprintf(.vfprintf, f == .fprintf)
		case .fwprintf, .vfwprintf:     return chain_loader_checked_fprintf(.vfwprintf, f == .fwprintf)
		case .syslog,   .vsyslog:       return chain_loader_checked_fprintf(.vsyslog, f == .syslog)
		case .snprintf, .vsnprintf:     return chain_loader_checked_snprintf(.vsnprintf, f == .snprintf)
		case .swprintf, .vswprintf:     return chain_loader_checked_snprintf(.vswprintf, f == .swprintf)

		case .explicit_bzero:           return rawptr(__explicit_bzero_chk)
		case .fdelt:                    return rawptr(__fdelt_chk)
		case .fread, .fread_unlocked:   return rawptr(__fread_chk)
		case .gets:                     return rawptr(__gets_chk)
		case .getwd:                    return rawptr(__getwd_chk)
		case .inet_pton:                return rawptr(__inet_pton_chk)
		case .longjmp:                  return rawptr(__longjmp_chk)
		case .memset_explicit:          return rawptr(__memset_explicit_chk)
		case .realpath:                 return rawptr(__realpath_chk)
		case .recvfrom:                 return rawptr(__recvfrom_chk)
		case .sprintf:                  return rawptr(__sprintf_chk)
		case .vsprintf:                 return rawptr(__vsprintf_chk)
		case .wcrtomb:                  return rawptr(__wcrtomb_chk)
		case .wctomb:                   return rawptr(__wctomb_chk)
		case .wmempcpy:                 return rawptr(__wmempcpy_chk)

		case .getchar, .__errno_location, .__ctype_get_mb_cur_max: // not checked functions, but what they call
		}
		return nil
	}

	// glibc's checked functions, each without its `__` and `_chk`, and their names in the same order. Not `__obstack_printf_chk` and `__obstack_vprintf_chk`: musl has no obstacks. Not `__ppoll64_chk` either: only 32-bit systems have it
	Chain_Loader_Checked :: enum {
		asprintf, confstr, dprintf, explicit_bzero, fdelt, fgets, fgets_unlocked, fgetws, fgetws_unlocked, fprintf, fread,
		fread_unlocked, fwprintf, getcwd, getdomainname, getgroups, gethostname, getlogin_r, gets, getwd, inet_ntop, inet_pton,
		longjmp, mbsnrtowcs, mbsrtowcs, mbstowcs, memcpy, memmove, mempcpy, memset, memset_explicit, poll, ppoll, pread64,
		pread, printf, ptsname_r, read, readlink, readlinkat, realpath, recv, recvfrom, snprintf, sprintf, stpcpy, stpncpy,
		strcat, strcpy, strlcat, strlcpy, strncat, strncpy, swprintf, syslog, ttyname_r, vasprintf, vdprintf, vfprintf,
		vfwprintf, vprintf, vsnprintf, vsprintf, vswprintf, vsyslog, vwprintf, wcpcpy, wcpncpy, wcrtomb, wcscat, wcscpy,
		wcslcat, wcslcpy, wcsncat, wcsncpy, wcsnrtombs, wcsrtombs, wcstombs, wctomb, wmemcpy, wmemmove, wmempcpy, wmemset,
		wprintf, getchar, __errno_location, __ctype_get_mb_cur_max,
	}
	CHAIN_LOADER_CHECKED_NAMES ::
		"asprintf\x00confstr\x00dprintf\x00explicit_bzero\x00fdelt\x00fgets\x00fgets_unlocked\x00fgetws\x00fgetws_unlocked\x00" +
		"fprintf\x00fread\x00fread_unlocked\x00fwprintf\x00getcwd\x00getdomainname\x00getgroups\x00gethostname\x00getlogin_r\x00" +
		"gets\x00getwd\x00inet_ntop\x00inet_pton\x00longjmp\x00mbsnrtowcs\x00mbsrtowcs\x00mbstowcs\x00memcpy\x00memmove\x00" +
		"mempcpy\x00memset\x00memset_explicit\x00poll\x00ppoll\x00pread64\x00pread\x00printf\x00ptsname_r\x00read\x00readlink\x00" +
		"readlinkat\x00realpath\x00recv\x00recvfrom\x00snprintf\x00sprintf\x00stpcpy\x00stpncpy\x00strcat\x00strcpy\x00strlcat\x00" +
		"strlcpy\x00strncat\x00strncpy\x00swprintf\x00syslog\x00ttyname_r\x00vasprintf\x00vdprintf\x00vfprintf\x00vfwprintf\x00" +
		"vprintf\x00vsnprintf\x00vsprintf\x00vswprintf\x00vsyslog\x00vwprintf\x00wcpcpy\x00wcpncpy\x00wcrtomb\x00wcscat\x00" +
		"wcscpy\x00wcslcat\x00wcslcpy\x00wcsncat\x00wcsncpy\x00wcsnrtombs\x00wcsrtombs\x00wcstombs\x00wctomb\x00wmemcpy\x00" +
		"wmemmove\x00wmempcpy\x00wmemset\x00wprintf\x00getchar\x00__errno_location\x00__ctype_get_mb_cur_max\x00"

	CHAIN_LOADER_LFS64 ::
		"__fxstat\x00__fxstatat\x00__lxstat\x00__xstat\x00aio_cancel\x00aio_error\x00aio_fsync\x00aio_read\x00aio_return\x00" +
		"aio_suspend\x00aio_write\x00alphasort\x00creat\x00fallocate\x00fcntl\x00fgetpos\x00fopen\x00freopen\x00fseeko\x00" +
		"fsetpos\x00fstat\x00fstatat\x00fstatfs\x00fstatvfs\x00ftello\x00ftruncate\x00ftw\x00getdents\x00getrlimit\x00" +
		"glob\x00globfree\x00lio_listio\x00lseek\x00lstat\x00mkostemp\x00mkostemps\x00mkstemp\x00mkstemps\x00mmap\x00nftw\x00" +
		"open\x00openat\x00posix_fadvise\x00posix_fallocate\x00pread\x00preadv\x00prlimit\x00pwrite\x00pwritev\x00readdir\x00" +
		"scandir\x00sendfile\x00setrlimit\x00stat\x00statfs\x00statvfs\x00tmpfile\x00truncate\x00versionsort\x00"

	// The C library's own `f`, once checked. It is looked up the first time a checked function calls it: no executable references the functions only the checked ones call
	chain_loader_libc :: proc "contextless" (f: Chain_Loader_Checked, need: uint = 0, size: uint = 0) -> rawptr {
		@(static) found: [Chain_Loader_Checked]rawptr
		chain_loader_check(f, need, size)
		p := intrinsics.atomic_load_explicit(&found[f], .Relaxed)
		if p == nil {
			name := chain_loader_checked_name(f)
			p = rawptr(chain_loader_lookup(name, nil))
			if p == nil {
				chain_loader_missing(name, nil)
			}
			intrinsics.atomic_store_explicit(&found[f], p, .Relaxed)
		}
		return p
	}

	// Each checked function is given the size of what it writes to, `max(uint)` when the compiler does not know it, in
	// the units it writes: `wchar_t`, 4 bytes, for the wide ones. Their `flag` asks for checks of the format string,
	// which are left out
	chain_loader_check :: proc "contextless" (f: Chain_Loader_Checked, need, size: uint) {
		if need > size {
			chain_loader_die("buffer overflow detected by __", chain_loader_checked_name(f), end = "_chk\n")
		}
	}

	chain_loader_checked_name :: proc "contextless" (f: Chain_Loader_Checked) -> cstring #no_bounds_check {
		s := transmute([^]u8)cstring(CHAIN_LOADER_CHECKED_NAMES)
		for _ in 0..<int(f) {
			s = s[chain_loader_cstring_len(cstring(s))+1:]
		}
		return cstring(s)
	}

	// A function that writes at most as much as its argument `N` says. Its argument `LEN` is the size of the buffer, which the C library's own does not take. It ignores the arguments past its own
	chain_loader_checked :: proc "contextless" ($F: Chain_Loader_Checked, $N, $LEN: int) -> rawptr {
		// The type of the count, and what each of what it counts is of the buffer's size: `gid_t` and `struct pollfd`
		T    :: i32 when F == .fgets || F == .fgetws || F == .getgroups else u32 when F == .inet_ntop else uint
		UNIT :: 4 when F == .getgroups else 8 when F == .poll || F == .ppoll else 1
		checked :: proc "c" (a0, a1, a2, a3, a4, a5: uintptr) -> uintptr #no_bounds_check {
			a := [6]uintptr{a0, a1, a2, a3, a4, a5}
			need := uint(T(a[N])) when T != i32 else uint(max(i32(a[N]), 0))
			f := cast(proc "c" (a0, a1, a2, a3, a4: uintptr) -> uintptr)chain_loader_libc(F, need, uint(a[LEN])/UNIT)
			return f(a[0], a[1 if LEN > 1 else 2], a[2 if LEN > 2 else 3], a[3 if LEN > 3 else 4], a[4 if LEN > 4 else 5])
		}
		return rawptr(checked)
	}

	// The length of the string `s`, at most `max`
	chain_loader_strnlen :: proc "contextless" (s: [^]$C, max := max(uint)) -> (n: uint) #no_bounds_check {
		for n < max && s[n] != 0 {
			n += 1
		}
		return
	}

	// A function that writes the string `src` to `dst`: after the string there if `CAT`, and only its first `n` characters if `COUNT`, with `n` before the size
	chain_loader_checked_string :: proc "contextless" ($F: Chain_Loader_Checked, $C: typeid, $CAT, $COUNT: bool) -> rawptr {
		return rawptr(proc "c" (dst, src: [^]C, a2, a3: uint) -> rawptr {
			n    := a2 if COUNT else max(uint)
			need := chain_loader_strnlen(src, n) + 1
			if CAT {
				need += chain_loader_strnlen(dst)
			}
			return (cast(proc "c" (dst, src: [^]C, n: uint) -> rawptr)chain_loader_libc(F, need, a3 if COUNT else a2))(dst, src, n)
		})
	}

	// `strlcat` if `CAT`, else `strlcpy`: the length of the string it tried to make. Only glibc 2.38 and later has these, and musl has no wide ones
	chain_loader_checked_strlcpy :: proc "contextless" ($F: Chain_Loader_Checked, $C: typeid, $CAT: bool) -> rawptr {
		return rawptr(proc "c" (dst, src: [^]C, n, dst_len: uint) -> uint {
			chain_loader_check(F, n, dst_len)
			at := chain_loader_strnlen(dst, n) if CAT else 0
			l  := chain_loader_strnlen(src)
			if at < n {
				m := min(l, n - at - 1)
				intrinsics.mem_copy(&dst[at], src, int(m*size_of(C)))
				dst[at+m] = 0
			}
			return at + l
		})
	}

	// These three are written out because not every C library has the plain ones

	__wmempcpy_chk :: proc "c" (dst: [^]u32, src: rawptr, n, dst_len: uint) -> [^]u32 {
		chain_loader_check(.wmempcpy, n, dst_len)
		intrinsics.mem_copy(dst, src, int(n*size_of(u32)))
		return dst[n:]
	}

	__memset_explicit_chk :: proc "c" (dst: [^]u8, c: i32, n, dst_len: uint) -> [^]u8 #no_bounds_check {
		chain_loader_check(.memset_explicit, n, dst_len)
		for i in 0..<n {
			intrinsics.volatile_store(&dst[i], u8(c))
		}
		return dst
	}

	__explicit_bzero_chk :: proc "c" (dst: rawptr, n, dst_len: uint) {
		chain_loader_check(.explicit_bzero, n, dst_len)
		intrinsics.mem_zero_volatile(dst, int(n))
	}

	__fread_chk :: proc "c" (ptr: rawptr, ptr_len, size, n: uint, stream: rawptr) -> uint {
		bytes, overflow := intrinsics.overflow_mul(size, n)
		chain_loader_check(.fread, uint(overflow), 0)
		fread := cast(proc "c" (ptr: rawptr, size, n: uint, stream: rawptr) -> uint)chain_loader_libc(.fread, bytes, ptr_len)
		return fread(ptr, size, n, stream)
	}

	// A line from stdin, without its newline
	__gets_chk :: proc "c" (s: [^]u8, size: uint) -> [^]u8 #no_bounds_check {
		getchar := cast(proc "c" () -> i32)chain_loader_libc(.getchar)
		n: uint
		for c := getchar(); c != '\n'; c = getchar() {
			if c < 0 { // the end of the file, or an error
				if n == 0 {
					return nil
				}
				break
			}
			chain_loader_check(.gets, n + 2, size)
			s[n] = u8(c)
			n += 1
		}
		chain_loader_check(.gets, n + 1, size)
		s[n] = 0
		return s
	}

	__recvfrom_chk :: proc "c" (fd: i32, buf: rawptr, n, buf_len: uint, flags: i32, addr, addr_len: rawptr) -> int {
		recvfrom := cast(proc "c" (fd: i32, buf: rawptr, n: uint, flags: i32, addr, addr_len: rawptr) -> int)chain_loader_libc(.recvfrom, n, buf_len)
		return recvfrom(fd, buf, n, flags, addr, addr_len)
	}

	// `getwd` fills a buffer it takes to have room for any path: here, one that does not fit is the overflow
	__getwd_chk :: proc "c" (buf: rawptr, buf_len: uint) -> rawptr {
		getcwd := cast(proc "c" (buf: rawptr, n: uint) -> rawptr)chain_loader_libc(.getcwd)
		errno  := cast(proc "c" () -> ^i32)chain_loader_libc(.__errno_location)
		path   := getcwd(buf, buf_len)
		chain_loader_check(.getwd, uint(path == nil && errno()^ == 34 /*ERANGE*/), 0)
		return path
	}

	__realpath_chk :: proc "c" (path: cstring, resolved: rawptr, resolved_len: uint) -> rawptr {
		realpath := cast(proc "c" (path: cstring, resolved: rawptr) -> rawptr)chain_loader_libc(.realpath, 4096 /*PATH_MAX*/, resolved_len)
		return realpath(path, resolved)
	}

	// The index of the word of an `fd_set` that holds `fd`, which `FD_SET` and its kin check is below `FD_SETSIZE`
	__fdelt_chk :: proc "c" (fd: int) -> int {
		chain_loader_check(.fdelt, uint(fd), 1023)
		return fd / (8*size_of(int))
	}

	// An address of `AF_INET` is 4 bytes and one of `AF_INET6` 16; `inet_pton` writes nothing for another family
	__inet_pton_chk :: proc "c" (af: i32, src: cstring, dst: rawptr, dst_len: uint) -> i32 {
		need: uint = 4 if af == 2 else 16 if af == 10 else 0
		inet_pton := cast(proc "c" (af: i32, src: cstring, dst: rawptr) -> i32)chain_loader_libc(.inet_pton, need, dst_len)
		return inet_pton(af, src, dst)
	}

	// The longest character the locale has, `MB_CUR_MAX`, must fit in these two's `s`
	chain_loader_mb_cur_max :: proc "contextless" () -> uint {
		return (cast(proc "c" () -> uint)chain_loader_libc(.__ctype_get_mb_cur_max))()
	}

	__wcrtomb_chk :: proc "c" (s: rawptr, c: u32, state: rawptr, s_len: uint) -> uint {
		wcrtomb := cast(proc "c" (s: rawptr, c: u32, state: rawptr) -> uint)chain_loader_libc(.wcrtomb, chain_loader_mb_cur_max(), s_len)
		return wcrtomb(s, c, state)
	}

	__wctomb_chk :: proc "c" (s: rawptr, c: u32, s_len: uint) -> i32 {
		wctomb := cast(proc "c" (s: rawptr, c: u32) -> i32)chain_loader_libc(.wctomb, chain_loader_mb_cur_max(), s_len)
		return wctomb(s, c)
	}

	__longjmp_chk :: proc "c" (env: rawptr, value: i32) -> ! {
		(cast(proc "c" (env: rawptr, value: i32) -> !)chain_loader_libc(.longjmp))(env, value)
	}

	// C passes a `va_list` by value: on amd64 an array, passed by its address, and on arm64 a struct of more than 16
	// bytes, passed by the address of a copy. The functions here take its address on both
	Chain_Loader_Va_List :: ^intrinsics.c_va_list when ODIN_ARCH == .amd64 else intrinsics.c_va_list

	// A checked function that takes the arguments as a `va_list`, `V`, or the variadic one it is for
	chain_loader_checked_printf :: proc "contextless" ($V: Chain_Loader_Checked, variadic: bool) -> rawptr {
		vprint :: proc "c" (flag: i32, format: rawptr, ap: ^intrinsics.c_va_list) -> i32 {
			return (cast(proc "c" (format: rawptr, ap: Chain_Loader_Va_List) -> i32)chain_loader_libc(V))(format, ap when ODIN_ARCH == .amd64 else ap^)
		}
		print :: proc "c" (flag: i32, format: rawptr, #c_vararg args: ..any) -> i32 {
			ap: intrinsics.c_va_list
			intrinsics.c_va_start(&ap, args)
			defer intrinsics.c_va_end(&ap)
			return vprint(flag, format, &ap)
		}
		return rawptr(print) if variadic else rawptr(vprint)
	}

	// The same for one that also takes what to print to, or for `syslog`, a priority
	chain_loader_checked_fprintf :: proc "contextless" ($V: Chain_Loader_Checked, variadic: bool) -> rawptr {
		vprint :: proc "c" (to: uintptr, flag: i32, format: rawptr, ap: ^intrinsics.c_va_list) -> i32 {
			return (cast(proc "c" (to: uintptr, format: rawptr, ap: Chain_Loader_Va_List) -> i32)chain_loader_libc(V))(to, format, ap when ODIN_ARCH == .amd64 else ap^)
		}
		print :: proc "c" (to: uintptr, flag: i32, format: rawptr, #c_vararg args: ..any) -> i32 {
			ap: intrinsics.c_va_list
			intrinsics.c_va_start(&ap, args)
			defer intrinsics.c_va_end(&ap)
			return vprint(to, flag, format, &ap)
		}
		return rawptr(print) if variadic else rawptr(vprint)
	}

	// The same for one that prints at most `n` characters to a string
	chain_loader_checked_snprintf :: proc "contextless" ($V: Chain_Loader_Checked, variadic: bool) -> rawptr {
		vprint :: proc "c" (s: rawptr, n: uint, flag: i32, s_len: uint, format: rawptr, ap: ^intrinsics.c_va_list) -> i32 {
			return (cast(proc "c" (s: rawptr, n: uint, format: rawptr, ap: Chain_Loader_Va_List) -> i32)chain_loader_libc(V, n, s_len))(s, n, format, ap when ODIN_ARCH == .amd64 else ap^)
		}
		print :: proc "c" (s: rawptr, n: uint, flag: i32, s_len: uint, format: rawptr, #c_vararg args: ..any) -> i32 {
			ap: intrinsics.c_va_list
			intrinsics.c_va_start(&ap, args)
			defer intrinsics.c_va_end(&ap)
			return vprint(s, n, flag, s_len, format, &ap)
		}
		return rawptr(print) if variadic else rawptr(vprint)
	}

	__sprintf_chk :: proc "c" (s: rawptr, flag: i32, s_len: uint, format: rawptr, #c_vararg args: ..any) -> i32 {
		ap: intrinsics.c_va_list
		intrinsics.c_va_start(&ap, args)
		defer intrinsics.c_va_end(&ap)
		return __vsprintf_chk(s, flag, s_len, format, &ap)
	}

	// `vsprintf` writes as much as it is given, so the overflow is found once `vsnprintf` has cut it short. Before its 2024 edition, POSIX had that fail for a size above `max(i32)`, and an unknown one is above it
	__vsprintf_chk :: proc "c" (s: rawptr, flag: i32, s_len: uint, format: rawptr, ap: ^intrinsics.c_va_list) -> i32 {
		vsnprintf := cast(proc "c" (s: rawptr, n: uint, format: rawptr, ap: Chain_Loader_Va_List) -> i32)chain_loader_libc(.vsnprintf)
		n := vsnprintf(s, min(s_len, uint(max(i32))), format, ap when ODIN_ARCH == .amd64 else ap^)
		chain_loader_check(.vsprintf, uint(int(max(n, -1)) + 1), s_len)
		return n
	}
}
