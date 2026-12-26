// =============================================================================
// GENERATED FILE - DO NOT EDIT
// =============================================================================
//
// glibc symbol versions for -minimum-glibc-version, read from the *.abilist files
// of glibc's release tags glibc-2.17 to glibc-2.44, by src/gen/glibc_abi.cpp:
//   glibc_abi <path to a glibc git clone>
//

#define GLIBC_ABI_NEWEST_VERSION 24400 // glibc-2.44

enum GlibcLib : u16 {
	GlibcLib_c        = 1<<0, // libc
	GlibcLib_m        = 1<<1, // libm
	GlibcLib_ld       = 1<<2, // ld
	GlibcLib_pthread  = 1<<3, // libpthread
	GlibcLib_dl       = 1<<4, // libdl
	GlibcLib_rt       = 1<<5, // librt
	GlibcLib_util     = 1<<6, // libutil
	GlibcLib_anl      = 1<<7, // libanl
	GlibcLib_crypt    = 1<<8, // libcrypt
};

gb_global GlibcAbiMarker const glibc_abi_markers[4] = {
	{"GLIBC_ABI_DT_RELR", 23600},
	{"GLIBC_ABI_DT_X86_64_PLT", 24300},
	{"GLIBC_ABI_GNU2_TLS", 24300},
	{"GLIBC_ABI_GNU_TLS", 24300},
};

// In the order of the bits in `GlibcAbiRow.arches`
gb_global GlibcAbiArch const glibc_abi_arches[5] = {
	{TargetArch_i386, 20000},
	{TargetArch_amd64, 20205},
	{TargetArch_arm32, 20400},
	{TargetArch_arm64, 21700},
	{TargetArch_riscv64, 22700},
};

// arches, version, size, libs, moved, moved_libs, names
gb_global GlibcAbiRow const glibc_abi_rows[] = {
	{0x01, 20000, 0, 0x000, 23400, 0x001, "dn_expand res_mkquery res_query res_querydomain res_search"},
	{0x01, 20000, 0, 0x001, 0, 0x000, "__deregister_frame __deregister_frame_info __divdi3 __finite __finitef __finitel "
		"__frame_state_for __moddi3 __register_frame __register_frame_info __register_frame_info_table __register_frame_table "
		"__strtoq_internal __strtouq_internal __udivdi3 __umoddi3 atexit res_init vm86"},
	{0x01, 20000, 128, 0x001, 0, 0x000, "_sys_siglist sys_sigabbrev sys_siglist"},
	{0x01, 20000, 4, 0x001, 0, 0x000, "___brk_addr __ctype32_b __ctype_b __ctype_tolower __ctype_toupper _obstack"},
	{0x01, 20000, 492, 0x001, 0, 0x000, "_sys_errlist sys_errlist"},
	{0x01, 20000, 80, 0x001, 0, 0x000, "_IO_stderr_ _IO_stdin_ _IO_stdout_"},
	{0x01, 20100, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x01, 20100, 0, 0x000, 23400, 0x010, "__libdl_version_placeholder"},
	{0x01, 20100, 0, 0x001, 0, 0x000, "_IO_do_write _IO_fclose _IO_fdopen _IO_file_attach _IO_file_close_it _IO_file_fopen "
		"_IO_file_init _IO_file_overflow _IO_file_seekoff _IO_file_setbuf _IO_file_sync _IO_file_underflow _IO_file_write "
		"_IO_file_xsputn _IO_fopen _IO_popen _IO_proc_close _IO_proc_open __pread64 __pwrite64 chown fclose fdopen fopen "
		"lseek64 open64 pclose popen pread pread64 pwrite pwrite64 tmpfile"},
	{0x01, 20100, 0, 0x002, 0, 0x000, "__finite __finitef __finitel"},
	{0x01, 20100, 0, 0x003, 0, 0x000, "scalbln scalblnf scalblnl"},
	{0x01, 20100, 0, 0x008, 23400, 0x001, "pthread_create sem_destroy sem_getvalue sem_init sem_post sem_trywait sem_wait"},
	{0x01, 20100, 0, 0x009, 23100, 0x001, "pthread_attr_init"},
	{0x01, 20100, 0, 0x010, 23400, 0x001, "dlopen"},
	{0x01, 20100, 152, 0x001, 0, 0x000, "_IO_2_1_stderr_ _IO_2_1_stdin_ _IO_2_1_stdout_"},
	{0x01, 20100, 256, 0x001, 0, 0x000, "_sys_siglist sys_sigabbrev sys_siglist"},
	{0x01, 20100, 4, 0x001, 0, 0x000, "_sys_nerr sys_nerr"},
	{0x01, 20100, 500, 0x001, 0, 0x000, "_sys_errlist sys_errlist"},
	{0x01, 20101, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x01, 20101, 0, 0x001, 0, 0x000, "__memcpy_by2 __memcpy_by4 __memcpy_c __memcpy_g __mempcpy_by2 __mempcpy_by4 "
		"__mempcpy_byn __memset_cc __memset_ccn_by2 __memset_ccn_by4 __memset_cg __memset_gcn_by2 __memset_gcn_by4 "
		"__memset_gg __stpcpy_g __strcat_c __strcat_g __strchr_c __strchr_g __strchrnul_c __strchrnul_g __strcmp_gg "
		"__strcpy_g __strcspn_cg __strcspn_g __strlen_g __strncat_g __strncmp_g __strncpy_by2 __strncpy_by4 __strncpy_byn "
		"__strncpy_gg __strpbrk_cg __strpbrk_g __strrchr_c __strrchr_g __strspn_cg __strspn_g __strstr_cg __strstr_g"},
	{0x01, 20102, 0, 0x000, 23000, 0x008, "__libpthread_version_placeholder"},
	{0x01, 20102, 0, 0x001, 0, 0x000, "getaliasbyname_r getaliasent_r getgrent_r getgrgid_r getgrnam_r gethostbyaddr_r "
		"gethostbyname2_r gethostbyname_r gethostent_r getnetbyaddr_r getnetbyname_r getnetent_r getprotobyname_r "
		"getprotobynumber_r getprotoent_r getpwent_r getpwnam_r getpwuid_r getrpcbyname_r getrpcbynumber_r getrpcent_r "
		"getservbyname_r getservbyport_r getservent_r getspent_r getspnam_r"},
	{0x01, 20200, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x01, 20200, 0, 0x000, 23400, 0x020, "__librt_version_placeholder"},
	{0x01, 20200, 0, 0x001, 0, 0x000, "_IO_fgetpos _IO_fgetpos64 _IO_fsetpos _IO_fsetpos64 __fxstat64 __lxstat64 __xstat64 "
		"alphasort64 fgetpos fgetpos64 fopencookie fsetpos fsetpos64 getrlimit getrlimit64 glob64 localeconv msgctl readdir64 "
		"readdir64_r scandir64 semctl setrlimit shmctl versionsort64"},
	{0x01, 20200, 0, 0x002, 0, 0x000, "__expl __expm1l feclearexcept fegetenv fegetexceptflag feraiseexcept fesetenv "
		"fesetexceptflag feupdateenv"},
	{0x01, 20200, 0, 0x008, 23400, 0x001, "__pread64 __pwrite64 lseek64 open64 pread pread64 pwrite pwrite64"},
	{0x01, 20200, 4, 0x001, 0, 0x000, "__ctype32_tolower __ctype32_toupper"},
	{0x01, 20203, 0, 0x000, 23200, 0x008, "__libpthread_version_placeholder"},
	{0x01, 20203, 0, 0x001, 0, 0x000, "fnmatch"},
	{0x01, 20300, 0, 0x004, 0, 0x000, "___tls_get_addr"},
	{0x01, 20300, 504, 0x001, 0, 0x000, "_sys_errlist sys_errlist"},
	{0x01, 20303, 0, 0x001, 0, 0x000, "posix_fadvise64 posix_fallocate64"},
	{0x01, 20304, 0, 0x001, 0, 0x000, "vm86"},
	{0x01, 24300, 0, 0x002, 0, 0x000, "fmod fmodf"},
	{0x02, 20205, 0, 0x001, 0, 0x000, "__arch_prctl arch_prctl"},
	{0x02, 20205, 1000, 0x001, 0, 0x000, "_sys_errlist sys_errlist"},
	{0x02, 20205, 512, 0x001, 0, 0x000, "_sys_siglist sys_sigabbrev sys_siglist"},
	{0x02, 20205, 8, 0x001, 0, 0x000, "__ctype32_b __ctype32_tolower __ctype32_toupper __ctype_b __ctype_tolower "
		"__ctype_toupper _obstack"},
	{0x02, 20300, 1008, 0x001, 0, 0x000, "_sys_errlist sys_errlist"},
	{0x02, 20303, 0, 0x000, 23400, 0x020, "__librt_version_placeholder"},
	{0x02, 20303, 0, 0x001, 0, 0x000, "strtoll_l strtoull_l"},
	{0x02, 20303, 0, 0x020, 23400, 0x001, "timer_create timer_delete timer_getoverrun timer_gettime timer_settime"},
	{0x02, 20400, 1056, 0x001, 0, 0x000, "_sys_errlist sys_errlist"},
	{0x02, 21000, 0, 0x001, 0, 0x000, "fallocate64"},
	{0x02, 21400, 0, 0x001, 0, 0x000, "memcpy"},
	{0x03, 20000, 0, 0x008, 23400, 0x001, "pthread_atfork"},
	{0x03, 20000, 2, 0x001, 0, 0x000, "__fpu_control"},
	{0x03, 20000, 4, 0x001, 0, 0x000, "re_max_failures"},
	{0x03, 20100, 0, 0x001, 0, 0x000, "modify_ldt"},
	{0x03, 20206, 0, 0x000, 23100, 0x008, "__libpthread_version_placeholder"},
	{0x03, 20300, 0, 0x001, 0, 0x000, "realpath"},
	{0x03, 20300, 4, 0x001, 0, 0x000, "_sys_nerr sys_nerr"},
	{0x03, 20302, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x03, 20302, 0, 0x009, 23200, 0x001, "pthread_cond_destroy pthread_cond_init"},
	{0x03, 20302, 0, 0x009, 23400, 0x001, "pthread_cond_broadcast pthread_cond_signal pthread_cond_timedwait "
		"pthread_cond_wait"},
	{0x03, 20303, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x03, 20303, 0, 0x000, 23400, 0x010, "__libdl_version_placeholder"},
	{0x03, 20303, 0, 0x001, 0, 0x000, "nftw nftw64"},
	{0x03, 20304, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x03, 20304, 0, 0x000, 23400, 0x010, "__libdl_version_placeholder"},
	{0x03, 20304, 0, 0x000, 23400, 0x020, "__librt_version_placeholder"},
	{0x03, 20304, 0, 0x001, 0, 0x000, "regexec sched_getaffinity sched_setaffinity"},
	{0x03, 20304, 0, 0x008, 23200, 0x001, "pthread_attr_setaffinity_np pthread_getaffinity_np"},
	{0x03, 20304, 0, 0x008, 23400, 0x001, "pthread_attr_getaffinity_np pthread_setaffinity_np"},
	{0x03, 20400, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x03, 20400, 0, 0x000, 23400, 0x020, "__librt_version_placeholder"},
	{0x03, 20400, 0, 0x020, 23400, 0x001, "lio_listio lio_listio64"},
	{0x03, 20400, 4, 0x001, 0, 0x000, "_sys_nerr sys_nerr"},
	{0x03, 21300, 0, 0x001, 0, 0x000, "__fentry__"},
	{0x03, 22500, 0, 0x002, 0, 0x000, "__iscanonicall"},
	{0x03, 22600, 0, 0x001, 0, 0x000, "__strtof128_internal __wcstof128_internal"},
	{0x03, 22600, 0, 0x002, 0, 0x000, "__acosf128_finite __acoshf128_finite __asinf128_finite __atan2f128_finite "
		"__atanhf128_finite __coshf128_finite __exp10f128_finite __exp2f128_finite __expf128_finite __finitef128 "
		"__fmodf128_finite __fpclassifyf128 __gammaf128_r_finite __hypotf128_finite __iseqsigf128 __isinff128 "
		"__issignalingf128 __j0f128_finite __j1f128_finite __jnf128_finite __lgammaf128_r_finite __log10f128_finite "
		"__log2f128_finite __logf128_finite __powf128_finite __remainderf128_finite __signbitf128 __sinhf128_finite "
		"__sqrtf128_finite __y0f128_finite __y1f128_finite __ynf128_finite"},
	{0x03, 22600, 0, 0x002, 23400, 0x001, "__isnanf128"},
	{0x03, 23300, 0, 0x001, 0, 0x000, "__x86_get_cpuid_feature_leaf"},
	{0x03, 23400, 0, 0x001, 0, 0x000, "__isnanf128"},
	{0x04, 20400, 0, 0x001, 0, 0x000, "__aeabi_MB_CUR_MAX __aeabi_assert __aeabi_atexit __aeabi_errno_addr "
		"__aeabi_localeconv __aeabi_memclr __aeabi_memclr4 __aeabi_memclr8 __aeabi_memcpy __aeabi_memcpy4 __aeabi_memcpy8 "
		"__aeabi_memmove __aeabi_memmove4 __aeabi_memmove8 __aeabi_memset __aeabi_memset4 __aeabi_memset8 "
		"__gnu_Unwind_Find_exidx inb inl inw outb outl outw profil_counter"},
	{0x04, 20400, 160, 0x001, 0, 0x000, "_IO_2_1_stderr_ _IO_2_1_stdin_ _IO_2_1_stdout_"},
	{0x04, 20400, 4, 0x004, 0, 0x000, "__stack_chk_guard"},
	{0x04, 20800, 0, 0x001, 0, 0x000, "__gnu_mcount_nc"},
	{0x05, 20000, 12, 0x001, 0, 0x000, "_null_auth svcauthdes_stats"},
	{0x05, 20000, 16, 0x001, 0, 0x000, "rpc_createerr"},
	{0x05, 20000, 20, 0x001, 0, 0x000, "h_errlist"},
	{0x05, 20000, 20, 0x004, 0, 0x000, "_r_debug"},
	{0x05, 20000, 4, 0x001, 0, 0x000, "_IO_list_all __after_morecore_hook __curbrk __environ __free_hook __malloc_hook "
		"__malloc_initialize_hook __memalign_hook __morecore __progname __progname_full __rcmd_errstr __realloc_hook "
		"__timezone _environ _nl_domain_bindings environ error_print_progname loc1 loc2 locs mallwatch "
		"obstack_alloc_failed_handler optarg program_invocation_name program_invocation_short_name re_syntax_options stderr "
		"stdin stdout timezone"},
	{0x05, 20000, 512, 0x001, 0, 0x000, "_res"},
	{0x05, 20000, 8, 0x001, 0, 0x000, "__tzname tzname"},
	{0x05, 20000, 84, 0x001, 0, 0x000, "_IO_file_jumps"},
	{0x05, 20100, 4, 0x001, 0, 0x000, "__key_decryptsession_pk_LOCAL __key_encryptsession_pk_LOCAL __key_gendes_LOCAL "
		"argp_program_bug_address argp_program_version argp_program_version_hook"},
	{0x05, 20100, 4, 0x004, 0, 0x000, "__libc_stack_end"},
	{0x05, 20200, 4, 0x001, 0, 0x000, "svc_pollfd"},
	{0x05, 20200, 48, 0x001, 0, 0x000, "_res_hconf"},
	{0x05, 20200, 84, 0x001, 0, 0x000, "_IO_wfile_jumps"},
	{0x05, 20303, 260, 0x001, 0, 0x000, "_sys_siglist sys_sigabbrev sys_siglist"},
	{0x05, 20400, 528, 0x001, 0, 0x000, "_sys_errlist sys_errlist"},
	{0x05, 21200, 540, 0x001, 0, 0x000, "_sys_errlist sys_errlist"},
	{0x05, 22800, 0, 0x001, 0, 0x000, "fcntl"},
	{0x05, 23400, 0, 0x001, 0, 0x000, "___adjtimex64 __adjtime64 __aio_suspend_time64 __clock_adjtime64 __clock_getres64 "
		"__clock_gettime64 __clock_nanosleep_time64 __clock_settime64 __cnd_timedwait64 __ctime64 __ctime64_r __difftime64 "
		"__fcntl_time64 __fstat64_time64 __fstatat64_time64 __fts64_children_time64 __fts64_close_time64 __fts64_open_time64 "
		"__fts64_read_time64 __fts64_set_time64 __ftw64_time64 __futimens64 __futimes64 __futimesat64 __gai_suspend_time64 "
		"__getitimer64 __getrusage64 __getsockopt64 __gettimeofday64 __glob64_time64 __globfree64_time64 __gmtime64 "
		"__gmtime64_r __ioctl_time64 __localtime64 __localtime64_r __lstat64_time64 __lutimes64 __mktime64 "
		"__mq_timedreceive_time64 __mq_timedsend_time64 __msgctl64 __mtx_timedlock64 __nanosleep64 __nftw64_time64 "
		"__ntp_gettime64 __ntp_gettimex64 __ppoll64 __prctl_time64 __pselect64 __pthread_clockjoin_np64 "
		"__pthread_cond_clockwait64 __pthread_cond_timedwait64 __pthread_mutex_clocklock64 __pthread_mutex_timedlock64 "
		"__pthread_rwlock_clockrdlock64 __pthread_rwlock_clockwrlock64 __pthread_rwlock_timedrdlock64 "
		"__pthread_rwlock_timedwrlock64 __pthread_timedjoin_np64 __recvmmsg64 __recvmsg64 __sched_rr_get_interval64 "
		"__select64 __sem_clockwait64 __sem_timedwait64 __semctl64 __semtimedop64 __sendmmsg64 __sendmsg64 __setitimer64 "
		"__setsockopt64 __settimeofday64 __shmctl64 __sigtimedwait64 __stat64_time64 __thrd_sleep64 __time64 __timegm64 "
		"__timer_gettime64 __timer_settime64 __timerfd_gettime64 __timerfd_settime64 __timespec_get64 __timespec_getres64 "
		"__utime64 __utimensat64 __utimes64 __wait3_time64 __wait4_time64"},
	{0x05, 23500, 0, 0x001, 0, 0x000, "__epoll_pwait2_time64"},
	{0x05, 23500, 4, 0x004, 0, 0x000, "__rseq_offset"},
	{0x05, 23700, 0, 0x001, 0, 0x000, "__ppoll64_chk"},
	{0x07, 20000, 0, 0x001, 0, 0x000, "__secure_getenv ioperm iopl mcount"},
	{0x07, 20200, 0, 0x001, 0, 0x000, "__sysctl posix_spawn posix_spawnp"},
	{0x07, 20200, 0, 0x020, 23100, 0x001, "clock_getcpuclockid clock_getres clock_gettime clock_nanosleep clock_settime"},
	{0x07, 20700, 0, 0x000, 23400, 0x020, "__librt_version_placeholder"},
	{0x07, 21100, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x07, 21200, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x07, 21200, 4, 0x001, 0, 0x000, "_sys_nerr sys_nerr"},
	{0x08, 21700, 0, 0x008, 23400, 0x001, "__send"},
	{0x08, 21800, 0, 0x001, 0, 0x000, "_mcount"},
	{0x08, 22700, 0, 0x001, 0, 0x000, "strfromf128 strtof128 strtof128_l wcstof128 wcstof128_l"},
	{0x08, 22700, 0, 0x002, 0, 0x000, "acosf128 acoshf128 asinf128 asinhf128 atan2f128 atanf128 atanhf128 cabsf128 "
		"cacosf128 cacoshf128 canonicalizef128 cargf128 casinf128 casinhf128 catanf128 catanhf128 cbrtf128 ccosf128 ccoshf128 "
		"ceilf128 cexpf128 cimagf128 clog10f128 clogf128 conjf128 copysignf128 cosf128 coshf128 cpowf128 cprojf128 crealf128 "
		"csinf128 csinhf128 csqrtf128 ctanf128 ctanhf128 erfcf128 erff128 exp10f128 exp2f128 expf128 expm1f128 fabsf128 "
		"fdimf128 floorf128 fmaf128 fmaxf128 fmaxmagf128 fminf128 fminmagf128 fmodf128 frexpf128 fromfpf128 fromfpxf128 "
		"getpayloadf128 hypotf128 ilogbf128 j0f128 j1f128 jnf128 ldexpf128 lgammaf128 lgammaf128_r llogbf128 llrintf128 "
		"llroundf128 log10f128 log1pf128 log2f128 logbf128 logf128 lrintf128 lroundf128 modff128 nanf128 nearbyintf128 "
		"nextafterf128 nextdownf128 nextupf128 powf128 remainderf128 remquof128 rintf128 roundevenf128 roundf128 scalblnf128 "
		"scalbnf128 setpayloadf128 setpayloadsigf128 sincosf128 sinf128 sinhf128 sqrtf128 tanf128 tanhf128 tgammaf128 "
		"totalorderf128 totalordermagf128 truncf128 ufromfpf128 ufromfpxf128 y0f128 y1f128 ynf128"},
	{0x0a, 20205, 8, 0x001, 0, 0x000, "__malloc_initialize_hook loc1 loc2 locs"},
	{0x0e, 23800, 0, 0x002, 0, 0x000, "fmod fmodf"},
	{0x0e, 23900, 0, 0x002, 0, 0x000, "exp10"},
	{0x0f, 20000, 0, 0x001, 0, 0x000, "__nss_group_lookup __nss_hosts_lookup __nss_passwd_lookup __sigaddset __sigdelset "
		"__sigismember advance bdflush cfree create_module get_kernel_syms query_module sigvec step uselib"},
	{0x0f, 20000, 0, 0x002, 0, 0x000, "matherr"},
	{0x0f, 20000, 0, 0x005, 22500, 0x001, "__libc_memalign"},
	{0x0f, 20000, 0, 0x009, 23000, 0x001, "vfork"},
	{0x0f, 20000, 0, 0x009, 23100, 0x001, "pthread_self"},
	{0x0f, 20000, 0, 0x009, 23400, 0x001, "__fork fork longjmp siglongjmp system"},
	{0x0f, 20000, 4, 0x002, 0, 0x000, "_LIB_VERSION"},
	{0x0f, 20100, 0, 0x002, 0, 0x000, "pow10 pow10f pow10l"},
	{0x0f, 20101, 0, 0x001, 0, 0x000, "__mempcpy_small __stpcpy_small __strcpy_small __strcspn_c1 __strcspn_c2 "
		"__strcspn_c3 __strpbrk_c2 __strpbrk_c3 __strsep_1c __strsep_2c __strsep_3c __strspn_c1 __strspn_c2 __strspn_c3 "
		"__strtok_r_1c"},
	{0x0f, 20102, 0, 0x009, 23000, 0x001, "__vfork"},
	{0x0f, 21800, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x0f, 22200, 0, 0x001, 0, 0x000, "fmemopen"},
	{0x0f, 22300, 0, 0x002, 0, 0x000, "lgamma lgammaf lgammal"},
	{0x0f, 22400, 0, 0x001, 0, 0x000, "quick_exit"},
	{0x0f, 22700, 0, 0x001, 0, 0x000, "glob glob64"},
	{0x0f, 22700, 0, 0x002, 0, 0x000, "exp2f expf log2f logf powf"},
	{0x0f, 22900, 0, 0x002, 0, 0x000, "exp exp2 log log2 pow"},
	{0x0f, 23200, 0, 0x002, 0, 0x000, "exp10f"},
	{0x0f, 23500, 0, 0x002, 0, 0x000, "hypot hypotf"},
	{0x0f, 24300, 0, 0x002, 0, 0x000, "acosf acoshf asinf atan2f atanhf coshf j0f j1f jnf lgammaf lgammaf_r log10f "
		"remainder remainderf sinhf sqrtf tgammaf y0f y1f ynf"},
	{0x0f, 24400, 0, 0x002, 0, 0x000, "cosh sinh"},
	{0x10, 22700, 0, 0x001, 0, 0x000, "__fork __libc_memalign __riscv_flush_icache __vfork fork longjmp pthread_self "
		"siglongjmp system vfork"},
	{0x10, 24000, 0, 0x001, 0, 0x000, "__riscv_hwprobe"},
	{0x13, 22600, 0, 0x001, 0, 0x000, "strfromf128 strtof128 strtof128_l wcstof128 wcstof128_l"},
	{0x13, 22600, 0, 0x002, 0, 0x000, "acosf128 acoshf128 asinf128 asinhf128 atan2f128 atanf128 atanhf128 cabsf128 "
		"cacosf128 cacoshf128 canonicalizef128 cargf128 casinf128 casinhf128 catanf128 catanhf128 cbrtf128 ccosf128 ccoshf128 "
		"ceilf128 cexpf128 cimagf128 clog10f128 clogf128 conjf128 copysignf128 cosf128 coshf128 cpowf128 cprojf128 crealf128 "
		"csinf128 csinhf128 csqrtf128 ctanf128 ctanhf128 erfcf128 erff128 exp10f128 exp2f128 expf128 expm1f128 fabsf128 "
		"fdimf128 floorf128 fmaf128 fmaxf128 fmaxmagf128 fminf128 fminmagf128 fmodf128 frexpf128 fromfpf128 fromfpxf128 "
		"getpayloadf128 hypotf128 ilogbf128 j0f128 j1f128 jnf128 ldexpf128 lgammaf128 lgammaf128_r llogbf128 llrintf128 "
		"llroundf128 log10f128 log1pf128 log2f128 logbf128 logf128 lrintf128 lroundf128 modff128 nanf128 nearbyintf128 "
		"nextafterf128 nextdownf128 nextupf128 powf128 remainderf128 remquof128 rintf128 roundevenf128 roundf128 scalblnf128 "
		"scalbnf128 setpayloadf128 setpayloadsigf128 sincosf128 sinf128 sinhf128 sqrtf128 tanf128 tanhf128 tgammaf128 "
		"totalorderf128 totalordermagf128 truncf128 ufromfpf128 ufromfpxf128 y0f128 y1f128 ynf128"},
	{0x17, 20000, 0, 0x001, 0, 0x000, "_mcount"},
	{0x17, 20000, 0, 0x009, 23400, 0x001, "__send"},
	{0x18, 21700, 8, 0x001, 0, 0x000, "___brk_addr"},
	{0x18, 21700, 8, 0x004, 0, 0x000, "__stack_chk_guard"},
	{0x1a, 20205, 16, 0x001, 0, 0x000, "__tzname tzname"},
	{0x1a, 20205, 168, 0x001, 0, 0x000, "_IO_file_jumps _IO_wfile_jumps"},
	{0x1a, 20205, 224, 0x001, 0, 0x000, "_IO_2_1_stderr_ _IO_2_1_stdin_ _IO_2_1_stdout_"},
	{0x1a, 20205, 24, 0x001, 0, 0x000, "_null_auth svcauthdes_stats"},
	{0x1a, 20205, 32, 0x001, 0, 0x000, "rpc_createerr"},
	{0x1a, 20205, 40, 0x001, 0, 0x000, "h_errlist"},
	{0x1a, 20205, 40, 0x004, 0, 0x000, "_r_debug"},
	{0x1a, 20205, 568, 0x001, 0, 0x000, "_res"},
	{0x1a, 20205, 72, 0x001, 0, 0x000, "_res_hconf"},
	{0x1a, 20205, 8, 0x001, 0, 0x000, "_IO_list_all __after_morecore_hook __curbrk __environ __free_hook "
		"__key_decryptsession_pk_LOCAL __key_encryptsession_pk_LOCAL __key_gendes_LOCAL __malloc_hook __memalign_hook "
		"__morecore __progname __progname_full __rcmd_errstr __realloc_hook __timezone _environ _nl_domain_bindings "
		"argp_program_bug_address argp_program_version argp_program_version_hook environ error_print_progname mallwatch "
		"obstack_alloc_failed_handler optarg program_invocation_name program_invocation_short_name re_syntax_options stderr "
		"stdin stdout svc_pollfd timezone"},
	{0x1a, 20205, 8, 0x004, 0, 0x000, "__libc_stack_end"},
	{0x1a, 20303, 520, 0x001, 0, 0x000, "_sys_siglist sys_sigabbrev sys_siglist"},
	{0x1a, 21200, 1080, 0x001, 0, 0x000, "_sys_errlist sys_errlist"},
	{0x1a, 23500, 8, 0x004, 0, 0x000, "__rseq_offset"},
	{0x1b, 20100, 0, 0x002, 0, 0x000, "__fpclassifyl"},
	{0x1b, 20100, 0, 0x003, 0, 0x000, "__signbitl"},
	{0x1b, 21500, 0, 0x002, 0, 0x000, "__acoshl_finite __acosl_finite __asinl_finite __atan2l_finite __atanhl_finite "
		"__coshl_finite __exp10l_finite __exp2l_finite __expl_finite __fmodl_finite __gammal_r_finite __hypotl_finite "
		"__j0l_finite __j1l_finite __jnl_finite __lgammal_r_finite __log10l_finite __log2l_finite __logl_finite __powl_finite "
		"__remainderl_finite __scalbl_finite __sinhl_finite __sqrtl_finite __y0l_finite __y1l_finite __ynl_finite"},
	{0x1b, 21800, 0, 0x002, 0, 0x000, "__issignalingl"},
	{0x1b, 22500, 0, 0x002, 0, 0x000, "__iseqsigl"},
	{0x1b, 22700, 0, 0x001, 0, 0x000, "strfromf64x strtof64x strtof64x_l wcstof64x wcstof64x_l"},
	{0x1b, 22700, 0, 0x002, 0, 0x000, "acosf64x acoshf64x asinf64x asinhf64x atan2f64x atanf64x atanhf64x cabsf64x "
		"cacosf64x cacoshf64x canonicalizef64x cargf64x casinf64x casinhf64x catanf64x catanhf64x cbrtf64x ccosf64x ccoshf64x "
		"ceilf64x cexpf64x cimagf64x clog10f64x clogf64x conjf64x copysignf64x cosf64x coshf64x cpowf64x cprojf64x crealf64x "
		"csinf64x csinhf64x csqrtf64x ctanf64x ctanhf64x erfcf64x erff64x exp10f64x exp2f64x expf64x expm1f64x fabsf64x "
		"fdimf64x floorf64x fmaf64x fmaxf64x fmaxmagf64x fminf64x fminmagf64x fmodf64x frexpf64x fromfpf64x fromfpxf64x "
		"getpayloadf64x hypotf64x ilogbf64x j0f64x j1f64x jnf64x ldexpf64x lgammaf64x lgammaf64x_r llogbf64x llrintf64x "
		"llroundf64x log10f64x log1pf64x log2f64x logbf64x logf64x lrintf64x lroundf64x modff64x nanf64x nearbyintf64x "
		"nextafterf64x nextdownf64x nextupf64x powf64x remainderf64x remquof64x rintf64x roundevenf64x roundf64x scalblnf64x "
		"scalbnf64x setpayloadf64x setpayloadsigf64x sincosf64x sinf64x sinhf64x sqrtf64x tanf64x tanhf64x tgammaf64x "
		"totalorderf64x totalordermagf64x truncf64x ufromfpf64x ufromfpxf64x y0f64x y1f64x ynf64x"},
	{0x1b, 22800, 0, 0x002, 0, 0x000, "f32addf128 f32addf64x f32divf128 f32divf64x f32mulf128 f32mulf64x f32subf128 "
		"f32subf64x f32xaddf128 f32xaddf64x f32xdivf128 f32xdivf64x f32xmulf128 f32xmulf64x f32xsubf128 f32xsubf64x "
		"f64addf128 f64addf64x f64divf128 f64divf64x f64mulf128 f64mulf64x f64subf128 f64subf64x f64xaddf128 f64xdivf128 "
		"f64xmulf128 f64xsubf128"},
	{0x1b, 23100, 0, 0x002, 0, 0x000, "totalorderf128 totalorderf64x totalordermagf128 totalordermagf64x"},
	{0x1b, 23500, 0, 0x002, 0, 0x000, "f32fmaf128 f32fmaf64x f32sqrtf128 f32sqrtf64x f32xfmaf128 f32xfmaf64x f32xsqrtf128 "
		"f32xsqrtf64x f64fmaf128 f64fmaf64x f64sqrtf128 f64sqrtf64x f64xfmaf128 f64xsqrtf128 fmaximum_mag_numf128 "
		"fmaximum_mag_numf64x fmaximum_magf128 fmaximum_magf64x fmaximum_numf128 fmaximum_numf64x fmaximumf128 fmaximumf64x "
		"fminimum_mag_numf128 fminimum_mag_numf64x fminimum_magf128 fminimum_magf64x fminimum_numf128 fminimum_numf64x "
		"fminimumf128 fminimumf64x"},
	{0x1b, 24000, 0, 0x002, 0, 0x000, "exp10m1f128 exp10m1f64x exp2m1f128 exp2m1f64x log10p1f128 log10p1f64x log2p1f128 "
		"log2p1f64x logp1f128 logp1f64x"},
	{0x1b, 24100, 0, 0x002, 0, 0x000, "acospif128 acospif64x asinpif128 asinpif64x atan2pif128 atan2pif64x atanpif128 "
		"atanpif64x cospif128 cospif64x sinpif128 sinpif64x tanpif128 tanpif64x"},
	{0x1b, 24200, 0, 0x002, 0, 0x000, "compoundnf128 compoundnf64x pownf128 pownf64x powrf128 powrf64x rootnf128 rootnf64x "
		"rsqrtf128 rsqrtf64x"},
	{0x1b, 24300, 0, 0x002, 0, 0x000, "fromfpf128 fromfpf64x fromfpxf128 fromfpxf64x ufromfpf128 ufromfpf64x ufromfpxf128 "
		"ufromfpxf64x"},
	{0x1c, 20400, 4, 0x001, 0, 0x000, "__fpu_control"},
	{0x1d, 20300, 0, 0x001, 0, 0x000, "strtoll_l strtoull_l"},
	{0x1d, 21100, 0, 0x001, 0, 0x000, "fallocate64"},
	{0x1e, 20205, 0, 0x002, 0, 0x000, "scalbln scalblnf scalblnl"},
	{0x1e, 20205, 0, 0x003, 0, 0x000, "__finite __finitef __finitel"},
	{0x1e, 20205, 0, 0x009, 23400, 0x001, "__pread64 __pwrite64 lseek64 open64 pread pread64 pwrite pwrite64"},
	{0x1f, 20000, 0, 0x000, 23400, 0x001, "__dn_comp __dn_skipname __res_dnok __res_hnok __res_mailok __res_ownok "
		"__res_send"},
	{0x1f, 20000, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x1f, 20000, 0, 0x000, 23400, 0x010, "__libdl_version_placeholder"},
	{0x1f, 20000, 0, 0x000, 23400, 0x040, "__libutil_version_placeholder"},
	{0x1f, 20000, 0, 0x001, 0, 0x000, "_IO_adjust_column _IO_default_doallocate _IO_default_finish _IO_default_pbackfail "
		"_IO_default_uflow _IO_default_xsgetn _IO_default_xsputn _IO_do_write _IO_doallocbuf _IO_fclose _IO_fdopen _IO_feof "
		"_IO_ferror _IO_fflush _IO_fgetpos _IO_fgets _IO_file_attach _IO_file_close _IO_file_close_it _IO_file_doallocate "
		"_IO_file_fopen _IO_file_init _IO_file_open _IO_file_overflow _IO_file_read _IO_file_seek _IO_file_seekoff "
		"_IO_file_setbuf _IO_file_stat _IO_file_sync _IO_file_underflow _IO_file_write _IO_file_xsputn _IO_flush_all "
		"_IO_flush_all_linebuffered _IO_fopen _IO_fprintf _IO_fputs _IO_fread _IO_free_backup_area _IO_fsetpos _IO_ftell "
		"_IO_fwrite _IO_getc _IO_getline _IO_gets _IO_init _IO_init_marker _IO_link_in _IO_marker_delta _IO_marker_difference "
		"_IO_padn _IO_peekc_locked _IO_popen _IO_printf _IO_proc_close _IO_proc_open _IO_putc _IO_puts _IO_remove_marker "
		"_IO_seekmark _IO_seekoff _IO_seekpos _IO_setb _IO_setbuffer _IO_setvbuf _IO_sgetn _IO_sprintf _IO_sputbackc "
		"_IO_sscanf _IO_str_init_readonly _IO_str_init_static _IO_str_overflow _IO_str_pbackfail _IO_str_seekoff "
		"_IO_str_underflow _IO_sungetc _IO_switch_to_get_mode _IO_un_link _IO_ungetc _IO_unsave_markers _IO_vfprintf "
		"_IO_vfscanf _IO_vsprintf __adjtimex __argz_count __argz_next __argz_stringify __assert_fail __assert_perror_fail "
		"__bsd_getpgrp __bzero __clone __cmsg_nxthdr __ctype_get_mb_cur_max __dcgettext __default_morecore __dgettext __dup2 "
		"__ffs __fxstat __getdelim __getpagesize __getpgid __getpid __gettimeofday __gmtime_r __isinf __isinff __isinfl "
		"__isnan __isnanf __isnanl __iswctype __ivaliduser __libc_calloc __libc_free __libc_init_first __libc_mallinfo "
		"__libc_malloc __libc_mallopt __libc_pvalloc __libc_realloc __libc_start_main __libc_valloc __lxstat __mbrlen "
		"__mbrtowc __mempcpy __monstartup __nss_configure_lookup __nss_database_lookup __nss_next __overflow __pipe "
		"__printf_fp __profile_frequency __res_randomid __sbrk __sched_get_priority_max __sched_get_priority_min "
		"__sched_getparam __sched_getscheduler __sched_setscheduler __sched_yield __select __setpgid __sigpause __sigsetjmp "
		"__stpcpy __stpncpy __strcasecmp __strdup __strerror_r __strtod_internal __strtof_internal __strtok_r "
		"__strtol_internal __strtold_internal __strtoll_internal __strtoul_internal __strtoull_internal __sysv_signal __uflow "
		"__underflow __vfscanf __vsnprintf __vsscanf __waitpid __wcstod_internal __wcstof_internal __wcstol_internal "
		"__wcstold_internal __wcstoll_internal __wcstoul_internal __wcstoull_internal __xmknod __xpg_basename __xstat _exit "
		"_longjmp _mcleanup _obstack_allocated_p _obstack_begin _obstack_begin_1 _obstack_free _obstack_memory_used "
		"_obstack_newchunk _rpc_dtablesize _seterr_reply _setjmp _tolower _toupper a64l abort abs access acct addmntent "
		"adjtime adjtimex alarm alphasort argz_add argz_add_sep argz_append argz_count argz_create argz_create_sep "
		"argz_delete argz_extract argz_insert argz_next argz_replace argz_stringify asctime asctime_r asprintf atof atoi atol "
		"atoll authnone_create authunix_create authunix_create_default basename bcmp bcopy bind bindresvport bindtextdomain "
		"brk bsd_signal bsearch btowc bzero callrpc canonicalize_file_name catclose catgets catopen cfgetispeed cfgetospeed "
		"cfmakeraw cfsetispeed cfsetospeed cfsetspeed chdir chflags chmod chown chroot clearenv clearerr clearerr_unlocked "
		"clnt_broadcast clnt_create clnt_pcreateerror clnt_perrno clnt_perror clnt_spcreateerror clnt_sperrno clnt_sperror "
		"clntraw_create clnttcp_create clntudp_bufcreate clntudp_create clock clone closedir closelog confstr creat ctermid "
		"ctime ctime_r cuserid daemon dcgettext delete_module dgettext difftime dirfd dirname div dprintf drand48 drand48_r "
		"dup dup2 dysize ecvt ecvt_r endaliasent endfsent endgrent endhostent endmntent endnetent endnetgrent endprotoent "
		"endpwent endrpcent endservent endspent endttyent endusershell endutent envz_add envz_entry envz_get envz_merge "
		"envz_remove envz_strip erand48 erand48_r err error error_at_line errx ether_aton ether_aton_r ether_hostton "
		"ether_line ether_ntoa ether_ntoa_r ether_ntohost euidaccess execl execle execlp execv execve execvp exit fchdir "
		"fchflags fchmod fchown fclose fcloseall fcvt fcvt_r fdatasync fdopen feof feof_unlocked ferror ferror_unlocked "
		"fexecve fflush fflush_unlocked ffs fgetc fgetgrent fgetgrent_r fgetpos fgetpwent fgetpwent_r fgets fgetspent "
		"fgetspent_r fileno fileno_unlocked flock fnmatch fopen fopencookie fpathconf fprintf fputc fputc_unlocked fputs "
		"fread freeaddrinfo freopen fscanf fseek fsetpos fstatfs ftell ftime ftok ftruncate fts_children fts_close fts_open "
		"fts_read fts_set ftw fwrite gcvt get_avphys_pages get_current_dir_name get_myaddress get_nprocs get_nprocs_conf "
		"get_phys_pages getaddrinfo getaliasbyname getaliasbyname_r getaliasent getaliasent_r getc getc_unlocked getchar "
		"getchar_unlocked getcwd getdelim getdirentries getdomainname getdtablesize getegid getenv geteuid getfsent getfsfile "
		"getfsspec getgid getgrent getgrent_r getgrgid getgrgid_r getgrnam getgrnam_r getgroups gethostbyaddr gethostbyaddr_r "
		"gethostbyname gethostbyname2 gethostbyname2_r gethostbyname_r gethostent gethostent_r gethostid gethostname "
		"getitimer getline getlogin getlogin_r getmntent getmntent_r getnetbyaddr getnetbyaddr_r getnetbyname getnetbyname_r "
		"getnetent getnetent_r getnetgrent getnetgrent_r getopt getopt_long getopt_long_only getpagesize getpass getpeername "
		"getpgid getpgrp getpid getppid getpriority getprotobyname getprotobyname_r getprotobynumber getprotobynumber_r "
		"getprotoent getprotoent_r getpublickey getpw getpwent getpwent_r getpwnam getpwnam_r getpwuid getpwuid_r getresgid "
		"getresuid getrlimit getrpcbyname getrpcbyname_r getrpcbynumber getrpcbynumber_r getrpcent getrpcent_r getrpcport "
		"getrusage gets getsecretkey getservbyname getservbyname_r getservbyport getservbyport_r getservent getservent_r "
		"getsid getsockname getsockopt getspent getspent_r getspnam getspnam_r getsubopt gettext gettimeofday getttyent "
		"getttynam getuid getusershell getutent getutent_r getutid getutid_r getutline getutline_r getw getwd glob "
		"glob_pattern_p globfree gmtime gmtime_r group_member gsignal gtty hasmntopt hcreate hcreate_r hdestroy hdestroy_r "
		"herror hsearch hsearch_r hstrerror htonl htons index inet_addr inet_aton inet_lnaof inet_makeaddr inet_netof "
		"inet_network inet_nsap_addr inet_nsap_ntoa inet_ntoa inet_ntop inet_pton init_module initgroups initstate "
		"initstate_r innetgr insque ioctl iruserok isalnum isalpha isascii isatty isblank iscntrl isdigit isfdtype isgraph "
		"isinf isinff isinfl islower isnan isnanf isnanl isprint ispunct isspace isupper iswalnum iswalpha iswcntrl iswctype "
		"iswdigit iswgraph iswlower iswprint iswpunct iswspace iswupper iswxdigit isxdigit jrand48 jrand48_r kill killpg "
		"klogctl l64a labs lchown lckpwdf lcong48 lcong48_r ldiv lfind link listen llabs lldiv llseek localeconv localtime "
		"localtime_r lockf lrand48 lrand48_r lsearch madvise mallinfo malloc_stats malloc_trim malloc_usable_size mallopt "
		"mblen mbrlen mbrtowc mbsinit mbsnrtowcs mbsrtowcs mbstowcs mbtowc mcheck memalign memccpy memchr memcmp memcpy "
		"memfrob memmem memmove memset mkdir mkfifo mkstemp mktemp mktime mlock mlockall mmap monstartup mount mprobe "
		"mprotect mrand48 mrand48_r mremap msgctl msgget msgrcv msgsnd mtrace munlock munlockall munmap muntrace nfsservctl "
		"nice nl_langinfo nrand48 nrand48_r ntohl ntohs obstack_free obstack_printf obstack_vprintf on_exit open_memstream "
		"opendir openlog parse_printf_format pathconf pclose perror personality pipe pmap_getmaps pmap_getport pmap_rmtcall "
		"pmap_set pmap_unset poll popen prctl printf profil pselect psignal ptrace putc putc_unlocked putchar "
		"putchar_unlocked putenv putpwent puts putspent pututline putw pvalloc qecvt qecvt_r qfcvt qfcvt_r qgcvt qsort "
		"quotactl rand rand_r random random_r rcmd re_comp re_compile_fastmap re_compile_pattern re_exec re_match re_match_2 "
		"re_search re_search_2 re_set_registers re_set_syntax readdir readdir_r readlink readv realpath reboot regcomp "
		"regerror regexec regfree register_printf_function registerrpc remove remque rename revoke rewind rewinddir rexec "
		"rindex rmdir rpmatch rresvport ruserok ruserpass sbrk scandir scanf sched_get_priority_max sched_get_priority_min "
		"sched_getparam sched_getscheduler sched_rr_get_interval sched_setparam sched_setscheduler sched_yield seed48 "
		"seed48_r seekdir select semctl semget semop setaliasent setbuf setbuffer setcontext setdomainname setegid setenv "
		"seteuid setfsent setfsgid setfsuid setgid setgrent setgroups sethostent sethostid sethostname setitimer setjmp "
		"setlinebuf setlocale setlogin setlogmask setmntent setnetent setnetgrent setpgid setpgrp setpriority setprotoent "
		"setpwent setregid setresgid setresuid setreuid setrlimit setrpcent setservent setsid setsockopt setspent setstate "
		"setstate_r settimeofday setttyent setuid setusershell setutent setvbuf sgetspent sgetspent_r shmat shmctl shmdt "
		"shmget shutdown sigaddset sigaltstack sigandset sigblock sigdelset sigemptyset sigfillset siggetmask siginterrupt "
		"sigisemptyset sigismember signal sigorset sigpause sigpending sigprocmask sigreturn sigsetmask sigstack sigsuspend "
		"sleep snprintf socket socketpair sprintf srand srand48 srand48_r srandom srandom_r sscanf ssignal sstk statfs stime "
		"stpcpy stpncpy strcasecmp strcat strchr strcmp strcoll strcpy strcspn strdup strerror strerror_r strfmon strfry "
		"strftime strlen strncasecmp strncat strncmp strncpy strndup strnlen strpbrk strptime strrchr strsep strsignal strspn "
		"strstr strtod strtof strtok strtok_r strtol strtold strtoll strtoq strtoul strtoull strtouq strxfrm stty svc_exit "
		"svc_getreq svc_getreqset svc_register svc_run svc_sendreply svc_unregister svcerr_auth svcerr_decode svcerr_noproc "
		"svcerr_noprog svcerr_progvers svcerr_systemerr svcerr_weakauth svcfd_create svcraw_create svctcp_create "
		"svcudp_bufcreate svcudp_create svcudp_enablecache swab swapoff swapon symlink sync syscall sysconf sysctl sysinfo "
		"syslog tcflow tcflush tcgetattr tcgetpgrp tcsendbreak tcsetattr tcsetpgrp tdelete telldir tempnam textdomain tfind "
		"time timegm timelocal times tmpfile tmpnam tmpnam_r toascii tolower toupper towctrans towlower towupper tr_break "
		"truncate tsearch ttyname ttyname_r ttyslot twalk tzset ualarm ulckpwdf ulimit umask umount uname ungetc unlink "
		"unsetenv updwtmp usleep ustat utime utimes utmpname valloc vasprintf vdprintf verr verrx vfprintf vfscanf vhangup "
		"vlimit vprintf vscanf vsnprintf vsprintf vsscanf vsyslog vtimes vwarn vwarnx wait3 wait4 warn warnx wcpcpy wcpncpy "
		"wcrtomb wcscat wcschr wcscmp wcscoll wcscpy wcscspn wcsdup wcslen wcsncat wcsncmp wcsncpy wcsnrtombs wcspbrk wcsrchr "
		"wcsrtombs wcsspn wcsstr wcstod wcstof wcstok wcstol wcstold wcstombs wcstoq wcstoul wcstouq wcswidth wcsxfrm wctob "
		"wctomb wctrans wctype wcwidth wmemchr wmemcmp wmemcpy wmemmove wmemset writev xdr_accepted_reply xdr_array "
		"xdr_authunix_parms xdr_bool xdr_bytes xdr_callhdr xdr_callmsg xdr_char xdr_cryptkeyarg xdr_cryptkeyarg2 "
		"xdr_cryptkeyres xdr_des_block xdr_double xdr_enum xdr_float xdr_free xdr_int xdr_key_netstarg xdr_key_netstres "
		"xdr_keybuf xdr_keystatus xdr_long xdr_netobj xdr_opaque xdr_opaque_auth xdr_pmap xdr_pmaplist xdr_pointer "
		"xdr_reference xdr_rejected_reply xdr_replymsg xdr_rmtcall_args xdr_rmtcallres xdr_short xdr_string xdr_u_char "
		"xdr_u_int xdr_u_long xdr_u_short xdr_union xdr_vector xdr_void xdr_wrapstring xdrmem_create xdrrec_create "
		"xdrrec_endofrecord xdrrec_eof xdrrec_skiprecord xdrstdio_create xencrypt xprt_register xprt_unregister"},
	{0x1f, 20000, 0, 0x002, 0, 0x000, "acos acosf acosh acoshf acoshl acosl asin asinf asinh asinhf asinhl asinl atan "
		"atan2 atan2f atan2l atanf atanh atanhf atanhl atanl cbrt cbrtf cbrtl ceil ceilf ceill cos cosf cosh coshf coshl cosl "
		"drem dremf dreml erf erfc erfcf erfcl erff erfl exp expf expl expm1 expm1f expm1l fabs fabsf fabsl floor floorf "
		"floorl fmod fmodf fmodl gamma gammaf gammal hypot hypotf hypotl ilogb ilogbf ilogbl j0 j0f j0l j1 j1f j1l jn jnf jnl "
		"lgamma lgamma_r lgammaf lgammaf_r lgammal lgammal_r log log10 log10f log10l log1p log1pf log1pl logb logbf logbl "
		"logf logl nextafter nextafterf nextafterl pow powf powl remainder remainderf remainderl rint rintf rintl scalb "
		"scalbf scalbl significand significandf significandl sin sinf sinh sinhf sinhl sinl sqrt sqrtf sqrtl tan tanf tanh "
		"tanhf tanhl tanl y0 y0f y0l y1 y1f y1l yn ynf ynl"},
	{0x1f, 20000, 0, 0x003, 0, 0x000, "copysign copysignf copysignl finite finitef finitel frexp frexpf frexpl ldexp "
		"ldexpf ldexpl modf modff modfl scalbn scalbnf scalbnl"},
	{0x1f, 20000, 0, 0x005, 23200, 0x001, "calloc free malloc realloc"},
	{0x1f, 20000, 0, 0x008, 23200, 0x001, "pthread_sigmask"},
	{0x1f, 20000, 0, 0x008, 23400, 0x001, "__pthread_getspecific __pthread_key_create __pthread_mutex_destroy "
		"__pthread_mutex_init __pthread_mutex_lock __pthread_mutex_trylock __pthread_mutex_unlock __pthread_mutexattr_destroy "
		"__pthread_mutexattr_init __pthread_mutexattr_settype __pthread_once __pthread_setspecific _pthread_cleanup_pop "
		"_pthread_cleanup_pop_restore _pthread_cleanup_push _pthread_cleanup_push_defer pthread_cancel pthread_create "
		"pthread_detach pthread_getspecific pthread_join pthread_key_create pthread_key_delete pthread_kill "
		"pthread_kill_other_threads_np pthread_mutex_trylock pthread_mutexattr_destroy pthread_mutexattr_getkind_np "
		"pthread_mutexattr_init pthread_mutexattr_setkind_np pthread_once pthread_setspecific pthread_testcancel sem_destroy "
		"sem_getvalue sem_init sem_post sem_trywait sem_wait"},
	{0x1f, 20000, 0, 0x009, 23100, 0x001, "__wait nanosleep pthread_attr_destroy pthread_attr_getdetachstate "
		"pthread_attr_getinheritsched pthread_attr_getschedparam pthread_attr_init pthread_attr_setdetachstate "
		"pthread_attr_setinheritsched pthread_attr_setschedparam pthread_equal wait waitpid"},
	{0x1f, 20000, 0, 0x009, 23200, 0x001, "pthread_attr_getschedpolicy pthread_attr_getscope pthread_attr_setschedpolicy "
		"pthread_attr_setscope pthread_cond_destroy pthread_cond_init pthread_condattr_destroy pthread_condattr_init "
		"pthread_getschedparam pthread_setschedparam"},
	{0x1f, 20000, 0, 0x009, 23400, 0x001, "_IO_flockfile _IO_ftrylockfile _IO_funlockfile __close __connect "
		"__errno_location __fcntl __h_errno_location __lseek __open __read __sigaction __write accept close connect fcntl "
		"flockfile fsync ftrylockfile funlockfile lseek msync open pause pthread_cond_broadcast pthread_cond_signal "
		"pthread_cond_timedwait pthread_cond_wait pthread_exit pthread_mutex_destroy pthread_mutex_init pthread_mutex_lock "
		"pthread_mutex_unlock pthread_setcancelstate pthread_setcanceltype raise read recv recvfrom recvmsg send sendmsg "
		"sendto sigaction sigwait tcdrain write"},
	{0x1f, 20000, 0, 0x010, 23400, 0x001, "dladdr dlclose dlerror dlopen dlsym"},
	{0x1f, 20000, 0, 0x040, 23400, 0x001, "forkpty login login_tty logout logwtmp openpty"},
	{0x1f, 20000, 0, 0x100, 0, 0x000, "crypt crypt_r encrypt encrypt_r fcrypt setkey setkey_r"},
	{0x1f, 20000, 128, 0x001, 0, 0x000, "svc_fdset"},
	{0x1f, 20000, 18, 0x001, 0, 0x000, "_nl_default_dirname"},
	{0x1f, 20000, 4, 0x001, 0, 0x000, "__check_rhosts_file __daylight _nl_msg_cat_cntr _sys_nerr daylight "
		"error_message_count error_one_per_line h_nerr obstack_exit_failure opterr optind optopt rexecoptions sys_nerr"},
	{0x1f, 20000, 4, 0x002, 0, 0x000, "signgam"},
	{0x1f, 20000, 5, 0x001, 0, 0x000, "_libc_intl_domainname"},
	{0x1f, 20100, 0, 0x000, 23400, 0x020, "__librt_version_placeholder"},
	{0x1f, 20100, 0, 0x001, 0, 0x000, "_IO_fgetpos64 _IO_file_finish _IO_fsetpos64 _IO_getline_info __asprintf __backtrace "
		"__backtrace_symbols __backtrace_symbols_fd __duplocale __freelocale __fxstat64 __isalnum_l __isalpha_l __isascii_l "
		"__isblank_l __iscntrl_l __isdigit_l __isgraph_l __islower_l __isprint_l __ispunct_l __isspace_l __isupper_l "
		"__iswalnum_l __iswalpha_l __iswblank_l __iswcntrl_l __iswctype_l __iswdigit_l __iswgraph_l __iswlower_l __iswprint_l "
		"__iswpunct_l __iswspace_l __iswupper_l __iswxdigit_l __isxdigit_l __libc_freeres __libc_sa_len __lxstat64 "
		"__newlocale __poll __rawmemchr __strcasecmp_l __strcasestr __strcoll_l __strfmon_l __strncasecmp_l __strtod_l "
		"__strtof_l __strtol_l __strtold_l __strtoll_l __strtoul_l __strtoull_l __strxfrm_l __toascii_l __tolower_l "
		"__toupper_l __towctrans __towctrans_l __towlower_l __towupper_l __wcscasecmp_l __wcscoll_l __wcsncasecmp_l "
		"__wcstod_l __wcstof_l __wcstol_l __wcstold_l __wcstoll_l __wcstoul_l __wcstoull_l __wcsxfrm_l __wctype_l __xstat64 "
		"_authenticate _dl_mcount_wrapper _dl_mcount_wrapper_check addseverity alphasort64 argp_error argp_failure argp_help "
		"argp_parse argp_state_help argp_usage authdes_create authdes_getucred authdes_pk_create backtrace backtrace_symbols "
		"backtrace_symbols_fd capget capset cbc_crypt clntunix_create creat64 des_setparity ecb_crypt endutxent fattach "
		"fdetach ffsl ffsll fgetc_unlocked fgetpos64 fgets_unlocked fmtmsg fopen64 fputs_unlocked fread_unlocked freopen64 "
		"fseeko fseeko64 fsetpos64 fstatfs64 fstatvfs fstatvfs64 ftello ftello64 ftruncate64 ftw64 fwrite_unlocked "
		"gai_strerror getcontext getdate getdate_r getmsg getnameinfo getnetname getpmsg getpt getrlimit64 getutxent getutxid "
		"getutxline glob64 globfree64 gnu_get_libc_release gnu_get_libc_version grantpt host2netname iconv iconv_close "
		"iconv_open if_freenameindex if_indextoname if_nameindex if_nametoindex isastream iswblank key_decryptsession "
		"key_decryptsession_pk key_encryptsession key_encryptsession_pk key_gendes key_get_conv key_secretkey_is_set "
		"key_setnet key_setsecret lockf64 makecontext mempcpy mmap64 netname2host netname2user nftw nftw64 ntp_adjtime "
		"ntp_gettime passwd2des printf_size printf_size_info ptsname ptsname_r putgrent putmsg putpmsg pututxline rawmemchr "
		"readdir64 readdir64_r rtime scandir64 sendfile setrlimit64 setutxent sighold sigignore sigqueue sigrelse sigset "
		"sigtimedwait sigwaitinfo statfs64 statvfs statvfs64 strcasestr strtoimax strtoumax strverscmp svcunix_create "
		"svcunixfd_create swapcontext sysv_signal tcgetsid tdestroy tmpfile64 truncate64 umount2 unlockpt updwtmpx "
		"user2netname utmpxname versionsort versionsort64 waitid wcscasecmp wcsncasecmp wcsnlen wcstoimax wcstoll wcstoull "
		"wcstoumax wcswcs wordexp wordfree xdecrypt xdr_authdes_cred xdr_authdes_verf xdr_getcredres xdr_int16_t xdr_int32_t "
		"xdr_int8_t xdr_netnamestr xdr_sizeof xdr_uint16_t xdr_uint32_t xdr_uint8_t xdr_unixcred"},
	{0x1f, 20100, 0, 0x002, 0, 0x000, "__clog10 __clog10f __clog10l __fpclassify __fpclassifyf cabs cabsf cabsl cacos "
		"cacosf cacosh cacoshf cacoshl cacosl carg cargf cargl casin casinf casinh casinhf casinhl casinl catan catanf catanh "
		"catanhf catanhl catanl ccos ccosf ccosh ccoshf ccoshl ccosl cexp cexpf cexpl cimag cimagf cimagl clog clog10 clog10f "
		"clog10l clogf clogl conj conjf conjl cpow cpowf cpowl cproj cprojf cprojl creal crealf creall csin csinf csinh "
		"csinhf csinhl csinl csqrt csqrtf csqrtl ctan ctanf ctanh ctanhf ctanhl ctanl exp10 exp10f exp10l exp2 exp2f exp2l "
		"fdim fdimf fdiml feclearexcept fegetenv fegetexceptflag fegetround feholdexcept feraiseexcept fesetenv "
		"fesetexceptflag fesetround fetestexcept feupdateenv fma fmaf fmal fmax fmaxf fmaxl fmin fminf fminl llrint llrintf "
		"llrintl llround llroundf llroundl log2 log2f log2l lrint lrintf lrintl lround lroundf lroundl nan nanf nanl "
		"nearbyint nearbyintf nearbyintl nexttoward nexttowardf nexttowardl remquo remquof remquol round roundf roundl sincos "
		"sincosf sincosl tgamma tgammaf tgammal trunc truncf truncl"},
	{0x1f, 20100, 0, 0x003, 0, 0x000, "__signbit __signbitf"},
	{0x1f, 20100, 0, 0x004, 0, 0x000, "_dl_mcount"},
	{0x1f, 20100, 0, 0x008, 23400, 0x001, "pthread_attr_getguardsize pthread_attr_getstackaddr pthread_attr_getstacksize "
		"pthread_attr_setguardsize pthread_attr_setstackaddr pthread_attr_setstacksize pthread_getconcurrency "
		"pthread_mutexattr_gettype pthread_mutexattr_settype pthread_rwlock_destroy pthread_rwlock_init pthread_rwlock_rdlock "
		"pthread_rwlock_tryrdlock pthread_rwlock_trywrlock pthread_rwlock_unlock pthread_rwlock_wrlock "
		"pthread_rwlockattr_destroy pthread_rwlockattr_getkind_np pthread_rwlockattr_getpshared pthread_rwlockattr_init "
		"pthread_rwlockattr_setkind_np pthread_rwlockattr_setpshared pthread_setconcurrency"},
	{0x1f, 20100, 0, 0x009, 23400, 0x001, "__libc_allocate_rtsig __libc_current_sigrtmax __libc_current_sigrtmin"},
	{0x1f, 20100, 0, 0x010, 23400, 0x001, "dlvsym"},
	{0x1f, 20100, 0, 0x020, 23400, 0x001, "aio_cancel aio_cancel64 aio_error aio_error64 aio_fsync aio_fsync64 aio_init "
		"aio_read aio_read64 aio_return aio_return64 aio_suspend aio_suspend64 aio_write aio_write64 lio_listio lio_listio64"},
	{0x1f, 20100, 16, 0x001, 0, 0x000, "in6addr_any in6addr_loopback"},
	{0x1f, 20100, 4, 0x001, 0, 0x000, "argp_err_exit_status getdate_err"},
	{0x1f, 20101, 0, 0x001, 0, 0x000, "_Exit __strsep_g __strverscmp getutmp getutmpx imaxabs imaxdiv strchrnul xdr_hyper "
		"xdr_int64_t xdr_longlong_t xdr_u_hyper xdr_u_longlong_t xdr_uint64_t"},
	{0x1f, 20101, 0, 0x008, 23400, 0x001, "sem_close sem_open sem_unlink"},
	{0x1f, 20103, 0, 0x001, 0, 0x000, "__cxa_atexit __cxa_finalize __sigsuspend"},
	{0x1f, 20200, 0, 0x000, 23400, 0x001, "__dn_expand __res_mkquery __res_nmkquery __res_nquery __res_nquerydomain "
		"__res_nsearch __res_nsend __res_query __res_querydomain __res_search"},
	{0x1f, 20200, 0, 0x001, 0, 0x000, "_IO_adjust_wcolumn _IO_free_wbackup_area _IO_init_wmarker _IO_iter_begin "
		"_IO_iter_end _IO_iter_file _IO_iter_next _IO_least_wmarker _IO_list_lock _IO_list_resetlock _IO_list_unlock "
		"_IO_seekwmark _IO_sputbackwc _IO_sungetwc _IO_switch_to_main_wget_area _IO_switch_to_wbackup_area "
		"_IO_switch_to_wget_mode _IO_unsave_wmarkers _IO_wdefault_doallocate _IO_wdefault_finish _IO_wdefault_pbackfail "
		"_IO_wdefault_uflow _IO_wdefault_xsgetn _IO_wdefault_xsputn _IO_wdo_write _IO_wdoallocbuf _IO_wfile_overflow "
		"_IO_wfile_seekoff _IO_wfile_sync _IO_wfile_underflow _IO_wfile_xsputn _IO_wmarker_delta _IO_wsetb __assert "
		"__cyg_profile_func_enter __cyg_profile_func_exit __endmntent __fbufsize __flbf __fpending __fpurge __freadable "
		"__freading __fsetlocking __fwritable __fwriting __getmntent_r __nl_langinfo_l __res_init __res_nclose __res_ninit "
		"__setmntent __statfs __strndup __sysconf __wctrans_l __woverflow __wuflow __wunderflow __xpg_sigpause _flushlbf "
		"bind_textdomain_codeset dcngettext dngettext fgetwc fgetwc_unlocked fgetws fgetws_unlocked fmemopen fputwc "
		"fputwc_unlocked fputws fputws_unlocked fwide fwprintf fwscanf getdirentries64 getloadavg getwc getwc_unlocked "
		"getwchar getwchar_unlocked iruserok_af mcheck_check_all mcheck_pedantic memrchr mincore mkdtemp mkstemp64 moncontrol "
		"ngettext posix_fadvise posix_fadvise64 posix_fallocate posix_fallocate64 posix_madvise posix_memalign "
		"posix_spawn_file_actions_addclose posix_spawn_file_actions_adddup2 posix_spawn_file_actions_addopen "
		"posix_spawn_file_actions_destroy posix_spawn_file_actions_init posix_spawnattr_destroy posix_spawnattr_getflags "
		"posix_spawnattr_getpgroup posix_spawnattr_getschedparam posix_spawnattr_getschedpolicy posix_spawnattr_getsigdefault "
		"posix_spawnattr_getsigmask posix_spawnattr_init posix_spawnattr_setflags posix_spawnattr_setpgroup "
		"posix_spawnattr_setschedparam posix_spawnattr_setschedpolicy posix_spawnattr_setsigdefault "
		"posix_spawnattr_setsigmask putwc putwc_unlocked putwchar putwchar_unlocked rcmd_af rexec_af rresvport_af ruserok_af "
		"svc_getreq_common svc_getreq_poll swprintf swscanf ungetwc vfwprintf vfwscanf vswprintf vswscanf vwprintf vwscanf "
		"wcschrnul wcsftime wmempcpy wprintf wscanf"},
	{0x1f, 20200, 0, 0x002, 0, 0x000, "fedisableexcept feenableexcept fegetexcept"},
	{0x1f, 20200, 0, 0x008, 23400, 0x001, "__pthread_rwlock_destroy __pthread_rwlock_init __pthread_rwlock_rdlock "
		"__pthread_rwlock_tryrdlock __pthread_rwlock_trywrlock __pthread_rwlock_unlock __pthread_rwlock_wrlock "
		"pthread_attr_getstack pthread_attr_setstack pthread_barrier_destroy pthread_barrier_init pthread_barrier_wait "
		"pthread_barrierattr_destroy pthread_barrierattr_init pthread_barrierattr_setpshared pthread_condattr_getpshared "
		"pthread_condattr_setpshared pthread_getcpuclockid pthread_mutex_timedlock pthread_mutexattr_getpshared "
		"pthread_mutexattr_setpshared pthread_rwlock_timedrdlock pthread_rwlock_timedwrlock pthread_spin_destroy "
		"pthread_spin_init pthread_spin_lock pthread_spin_trylock pthread_spin_unlock pthread_yield sem_timedwait"},
	{0x1f, 20200, 0, 0x009, 23400, 0x001, "__open64 __res_state"},
	{0x1f, 20200, 0, 0x020, 23400, 0x001, "shm_open shm_unlink timer_create timer_delete timer_getoverrun timer_gettime "
		"timer_settime"},
	{0x1f, 20200, 4, 0x001, 0, 0x000, "svc_max_pollfd"},
	{0x1f, 20201, 0, 0x001, 0, 0x000, "pivot_root posix_openpt"},
	{0x1f, 20202, 0, 0x001, 0, 0x000, "__nss_hostname_digits_dots"},
	{0x1f, 20203, 0, 0x000, 23400, 0x080, "__libanl_version_placeholder"},
	{0x1f, 20203, 0, 0x001, 0, 0x000, "__rpc_thread_createerr __rpc_thread_svc_fdset __rpc_thread_svc_max_pollfd "
		"__rpc_thread_svc_pollfd sprofil"},
	{0x1f, 20203, 0, 0x008, 23200, 0x001, "pthread_getattr_np"},
	{0x1f, 20203, 0, 0x080, 23400, 0x001, "gai_cancel gai_error gai_suspend getaddrinfo_a"},
	{0x1f, 20204, 0, 0x001, 0, 0x000, "dl_iterate_phdr getgrouplist sockatmark"},
	{0x1f, 20206, 0, 0x009, 23100, 0x001, "__nanosleep"},
	{0x1f, 20300, 0, 0x001, 0, 0x000, "__ctype_b_loc __ctype_tolower_loc __ctype_toupper_loc __isctype __strftime_l "
		"__uselocale __wcsftime_l duplocale fgetxattr flistxattr freeifaddrs freelocale fremovexattr fsetxattr futimes "
		"getifaddrs getxattr isalnum_l isalpha_l isblank_l iscntrl_l isctype isdigit_l isgraph_l islower_l isprint_l "
		"ispunct_l isspace_l isupper_l iswalnum_l iswalpha_l iswblank_l iswcntrl_l iswctype_l iswdigit_l iswgraph_l "
		"iswlower_l iswprint_l iswpunct_l iswspace_l iswupper_l iswxdigit_l isxdigit_l lgetxattr listxattr llistxattr "
		"lremovexattr lsetxattr lutimes newlocale nl_langinfo_l readahead removexattr sendfile64 setxattr strcasecmp_l "
		"strcoll_l strfmon_l strftime_l strncasecmp_l strtod_l strtof_l strtol_l strtold_l strtoul_l strxfrm_l tolower_l "
		"toupper_l towctrans_l towlower_l towupper_l uselocale wcscasecmp_l wcscoll_l wcsftime_l wcsncasecmp_l wcstod_l "
		"wcstof_l wcstol_l wcstold_l wcstoll_l wcstoul_l wcstoull_l wcsxfrm_l wctrans_l wctype_l"},
	{0x1f, 20300, 0, 0x004, 0, 0x000, "__tls_get_addr"},
	{0x1f, 20302, 0, 0x001, 0, 0x000, "__register_atfork epoll_create epoll_ctl epoll_wait lchmod strptime_l"},
	{0x1f, 20303, 0, 0x001, 0, 0x000, "gnu_dev_major gnu_dev_makedev gnu_dev_minor inet6_option_alloc inet6_option_append "
		"inet6_option_find inet6_option_init inet6_option_next inet6_option_space remap_file_pages sched_getaffinity "
		"sched_setaffinity semtimedop"},
	{0x1f, 20303, 0, 0x008, 23200, 0x001, "pthread_attr_setaffinity_np pthread_getaffinity_np"},
	{0x1f, 20303, 0, 0x008, 23400, 0x001, "__pthread_cleanup_routine __pthread_register_cancel "
		"__pthread_register_cancel_defer __pthread_unregister_cancel __pthread_unregister_cancel_restore "
		"__pthread_unwind_next pthread_attr_getaffinity_np pthread_barrierattr_getpshared pthread_condattr_getclock "
		"pthread_condattr_setclock pthread_setaffinity_np pthread_timedjoin_np pthread_tryjoin_np"},
	{0x1f, 20303, 0, 0x010, 23400, 0x001, "dladdr1 dlinfo"},
	{0x1f, 20304, 0, 0x001, 0, 0x000, "__chk_fail __fprintf_chk __gets_chk __memcpy_chk __memmove_chk __mempcpy_chk "
		"__memset_chk __printf_chk __snprintf_chk __sprintf_chk __stpcpy_chk __strcat_chk __strcpy_chk __strncat_chk "
		"__strncpy_chk __vfprintf_chk __vprintf_chk __vsnprintf_chk __vsprintf_chk __xpg_strerror_r getipv4sourcefilter "
		"getsourcefilter setipv4sourcefilter setsourcefilter xdr_quad_t xdr_u_quad_t"},
	{0x1f, 20304, 0, 0x008, 23400, 0x001, "pthread_setschedprio"},
	{0x1f, 20304, 0, 0x010, 23400, 0x001, "dlmopen"},
	{0x1f, 20304, 0, 0x020, 23400, 0x001, "mq_close mq_getattr mq_notify mq_open mq_receive mq_send mq_setattr "
		"mq_timedreceive mq_timedsend mq_unlink"},
	{0x1f, 20400, 0, 0x001, 0, 0x000, "__confstr_chk __fgets_chk __fgets_unlocked_chk __fgetws_chk __fgetws_unlocked_chk "
		"__fwprintf_chk __fxstatat __fxstatat64 __getcwd_chk __getdomainname_chk __getgroups_chk __gethostname_chk "
		"__getlogin_r_chk __getwd_chk __mbsnrtowcs_chk __mbsrtowcs_chk __mbstowcs_chk __pread64_chk __pread_chk "
		"__ptsname_r_chk __read_chk __readlink_chk __realpath_chk __recv_chk __recvfrom_chk __stack_chk_fail __stpncpy_chk "
		"__swprintf_chk __syslog_chk __ttyname_r_chk __vfwprintf_chk __vswprintf_chk __vsyslog_chk __vwprintf_chk "
		"__wcpcpy_chk __wcpncpy_chk __wcrtomb_chk __wcscat_chk __wcscpy_chk __wcsncat_chk __wcsncpy_chk __wcsnrtombs_chk "
		"__wcsrtombs_chk __wcstombs_chk __wctomb_chk __wmemcpy_chk __wmemmove_chk __wmempcpy_chk __wmemset_chk __wprintf_chk "
		"__xmknodat eaccess faccessat fchmodat fchownat fdopendir futimesat inotify_add_watch inotify_init inotify_rm_watch "
		"linkat mkdirat mkfifoat open_wmemstream openat openat64 ppoll readlinkat renameat symlinkat unlinkat unshare"},
	{0x1f, 20400, 0, 0x008, 23400, 0x001, "pthread_mutex_consistent_np pthread_mutex_getprioceiling "
		"pthread_mutex_setprioceiling pthread_mutexattr_getprioceiling pthread_mutexattr_getprotocol "
		"pthread_mutexattr_getrobust_np pthread_mutexattr_setprioceiling pthread_mutexattr_setprotocol "
		"pthread_mutexattr_setrobust_np"},
	{0x1f, 20500, 0, 0x001, 0, 0x000, "__readlinkat_chk inet6_opt_append inet6_opt_find inet6_opt_finish inet6_opt_get_val "
		"inet6_opt_init inet6_opt_next inet6_opt_set_val inet6_rth_add inet6_rth_getaddr inet6_rth_init inet6_rth_reverse "
		"inet6_rth_segments inet6_rth_space splice tee vmsplice"},
	{0x1f, 20600, 0, 0x001, 0, 0x000, "__sched_cpucount epoll_pwait futimens sched_getcpu strerror_l sync_file_range "
		"utimensat"},
	{0x1f, 20700, 0, 0x001, 0, 0x000, "__fread_chk __fread_unlocked_chk __isoc99_fscanf __isoc99_fwscanf __isoc99_scanf "
		"__isoc99_sscanf __isoc99_swscanf __isoc99_vfscanf __isoc99_vfwscanf __isoc99_vscanf __isoc99_vsscanf "
		"__isoc99_vswscanf __isoc99_vwscanf __isoc99_wscanf __open64_2 __open_2 __openat64_2 __openat_2 __sched_cpualloc "
		"__sched_cpufree eventfd eventfd_read eventfd_write mkostemp mkostemp64 signalfd"},
	{0x1f, 20700, 0, 0x020, 23400, 0x001, "__mq_open_2"},
	{0x1f, 20800, 0, 0x001, 0, 0x000, "__asprintf_chk __dprintf_chk __obstack_printf_chk __obstack_vprintf_chk "
		"__vasprintf_chk __vdprintf_chk qsort_r timerfd_create timerfd_gettime timerfd_settime"},
	{0x1f, 20900, 0, 0x000, 23400, 0x001, "ns_name_compress ns_name_ntop ns_name_pack ns_name_pton ns_name_skip "
		"ns_name_uncompress ns_name_unpack"},
	{0x1f, 20900, 0, 0x001, 0, 0x000, "dup3 epoll_create1 inotify_init1 pipe2"},
	{0x1f, 21000, 0, 0x001, 0, 0x000, "__cxa_at_quick_exit __posix_getopt accept4 endsgent fallocate fgetsgent fgetsgent_r "
		"getsgent getsgent_r getsgnam getsgnam_r malloc_info preadv preadv64 psiginfo putsgent pwritev pwritev64 quick_exit "
		"register_printf_modifier register_printf_specifier register_printf_type setsgent sgetsgent sgetsgent_r"},
	{0x1f, 21100, 0, 0x001, 0, 0x000, "__longjmp_chk execvpe mkostemps mkostemps64 mkstemps mkstemps64"},
	{0x1f, 21100, 0, 0x008, 23400, 0x001, "pthread_sigqueue"},
	{0x1f, 21200, 0, 0x001, 0, 0x000, "ntp_gettimex recvmmsg"},
	{0x1f, 21200, 0, 0x008, 23400, 0x001, "pthread_getname_np pthread_mutex_consistent pthread_mutexattr_getrobust "
		"pthread_mutexattr_setrobust pthread_setname_np"},
	{0x1f, 21300, 0, 0x001, 0, 0x000, "fanotify_init fanotify_mark prlimit prlimit64"},
	{0x1f, 21400, 0, 0x001, 0, 0x000, "clock_adjtime name_to_handle_at open_by_handle_at sendmmsg setns syncfs"},
	{0x1f, 21500, 0, 0x001, 0, 0x000, "__fdelt_chk __fdelt_warn posix_spawn posix_spawnp process_vm_readv "
		"process_vm_writev scandirat scandirat64"},
	{0x1f, 21500, 0, 0x002, 0, 0x000, "__acos_finite __acosf_finite __acosh_finite __acoshf_finite __asin_finite "
		"__asinf_finite __atan2_finite __atan2f_finite __atanh_finite __atanhf_finite __cosh_finite __coshf_finite "
		"__exp10_finite __exp10f_finite __exp2_finite __exp2f_finite __exp_finite __expf_finite __fmod_finite __fmodf_finite "
		"__gamma_r_finite __gammaf_r_finite __hypot_finite __hypotf_finite __j0_finite __j0f_finite __j1_finite __j1f_finite "
		"__jn_finite __jnf_finite __lgamma_r_finite __lgammaf_r_finite __log10_finite __log10f_finite __log2_finite "
		"__log2f_finite __log_finite __logf_finite __pow_finite __powf_finite __remainder_finite __remainderf_finite "
		"__scalb_finite __scalbf_finite __sinh_finite __sinhf_finite __sqrt_finite __sqrtf_finite __y0_finite __y0f_finite "
		"__y1_finite __y1f_finite __yn_finite __ynf_finite"},
	{0x1f, 21600, 0, 0x001, 0, 0x000, "__getauxval __poll_chk __ppoll_chk aligned_alloc c16rtomb c32rtomb getauxval "
		"mbrtoc16 mbrtoc32 timespec_get"},
	{0x1f, 21700, 0, 0x001, 0, 0x000, "clock_getcpuclockid clock_getres clock_gettime clock_nanosleep clock_settime "
		"secure_getenv"},
	{0x1f, 21800, 0, 0x001, 0, 0x000, "__cxa_thread_atexit_impl"},
	{0x1f, 21800, 0, 0x002, 0, 0x000, "__issignaling __issignalingf"},
	{0x1f, 21800, 0, 0x008, 23400, 0x001, "pthread_getattr_default_np pthread_setattr_default_np"},
	{0x1f, 22300, 0, 0x001, 0, 0x000, "fts64_children fts64_close fts64_open fts64_read fts64_set"},
	{0x1f, 22300, 4, 0x002, 0, 0x000, "__signgam"},
	{0x1f, 22400, 0, 0x002, 0, 0x000, "nextdown nextdownf nextdownl nextup nextupf nextupl"},
	{0x1f, 22500, 0, 0x001, 0, 0x000, "__explicit_bzero_chk explicit_bzero getentropy getrandom strfromd strfromf strfroml"},
	{0x1f, 22500, 0, 0x002, 0, 0x000, "__iseqsig __iseqsigf canonicalize canonicalizef canonicalizel fegetmode fesetexcept "
		"fesetmode fetestexceptflag fmaxmag fmaxmagf fmaxmagl fminmag fminmagf fminmagl fromfp fromfpf fromfpl fromfpx "
		"fromfpxf fromfpxl getpayload getpayloadf getpayloadl llogb llogbf llogbl roundeven roundevenf roundevenl setpayload "
		"setpayloadf setpayloadl setpayloadsig setpayloadsigf setpayloadsigl totalorder totalorderf totalorderl totalordermag "
		"totalordermagf totalordermagl ufromfp ufromfpf ufromfpl ufromfpx ufromfpxf ufromfpxl"},
	{0x1f, 22600, 0, 0x001, 0, 0x000, "preadv2 preadv64v2 pwritev2 pwritev64v2 reallocarray"},
	{0x1f, 22700, 0, 0x001, 0, 0x000, "copy_file_range memfd_create mlock2 pkey_alloc pkey_free pkey_get pkey_mprotect "
		"pkey_set strfromf32 strfromf32x strfromf64 strtof32 strtof32_l strtof32x strtof32x_l strtof64 strtof64_l wcstof32 "
		"wcstof32_l wcstof32x wcstof32x_l wcstof64 wcstof64_l"},
	{0x1f, 22700, 0, 0x002, 0, 0x000, "acosf32 acosf32x acosf64 acoshf32 acoshf32x acoshf64 asinf32 asinf32x asinf64 "
		"asinhf32 asinhf32x asinhf64 atan2f32 atan2f32x atan2f64 atanf32 atanf32x atanf64 atanhf32 atanhf32x atanhf64 cabsf32 "
		"cabsf32x cabsf64 cacosf32 cacosf32x cacosf64 cacoshf32 cacoshf32x cacoshf64 canonicalizef32 canonicalizef32x "
		"canonicalizef64 cargf32 cargf32x cargf64 casinf32 casinf32x casinf64 casinhf32 casinhf32x casinhf64 catanf32 "
		"catanf32x catanf64 catanhf32 catanhf32x catanhf64 cbrtf32 cbrtf32x cbrtf64 ccosf32 ccosf32x ccosf64 ccoshf32 "
		"ccoshf32x ccoshf64 ceilf32 ceilf32x ceilf64 cexpf32 cexpf32x cexpf64 cimagf32 cimagf32x cimagf64 clog10f32 "
		"clog10f32x clog10f64 clogf32 clogf32x clogf64 conjf32 conjf32x conjf64 copysignf32 copysignf32x copysignf64 cosf32 "
		"cosf32x cosf64 coshf32 coshf32x coshf64 cpowf32 cpowf32x cpowf64 cprojf32 cprojf32x cprojf64 crealf32 crealf32x "
		"crealf64 csinf32 csinf32x csinf64 csinhf32 csinhf32x csinhf64 csqrtf32 csqrtf32x csqrtf64 ctanf32 ctanf32x ctanf64 "
		"ctanhf32 ctanhf32x ctanhf64 erfcf32 erfcf32x erfcf64 erff32 erff32x erff64 exp10f32 exp10f32x exp10f64 exp2f32 "
		"exp2f32x exp2f64 expf32 expf32x expf64 expm1f32 expm1f32x expm1f64 fabsf32 fabsf32x fabsf64 fdimf32 fdimf32x fdimf64 "
		"floorf32 floorf32x floorf64 fmaf32 fmaf32x fmaf64 fmaxf32 fmaxf32x fmaxf64 fmaxmagf32 fmaxmagf32x fmaxmagf64 fminf32 "
		"fminf32x fminf64 fminmagf32 fminmagf32x fminmagf64 fmodf32 fmodf32x fmodf64 frexpf32 frexpf32x frexpf64 fromfpf32 "
		"fromfpf32x fromfpf64 fromfpxf32 fromfpxf32x fromfpxf64 getpayloadf32 getpayloadf32x getpayloadf64 hypotf32 hypotf32x "
		"hypotf64 ilogbf32 ilogbf32x ilogbf64 j0f32 j0f32x j0f64 j1f32 j1f32x j1f64 jnf32 jnf32x jnf64 ldexpf32 ldexpf32x "
		"ldexpf64 lgammaf32 lgammaf32_r lgammaf32x lgammaf32x_r lgammaf64 lgammaf64_r llogbf32 llogbf32x llogbf64 llrintf32 "
		"llrintf32x llrintf64 llroundf32 llroundf32x llroundf64 log10f32 log10f32x log10f64 log1pf32 log1pf32x log1pf64 "
		"log2f32 log2f32x log2f64 logbf32 logbf32x logbf64 logf32 logf32x logf64 lrintf32 lrintf32x lrintf64 lroundf32 "
		"lroundf32x lroundf64 modff32 modff32x modff64 nanf32 nanf32x nanf64 nearbyintf32 nearbyintf32x nearbyintf64 "
		"nextafterf32 nextafterf32x nextafterf64 nextdownf32 nextdownf32x nextdownf64 nextupf32 nextupf32x nextupf64 powf32 "
		"powf32x powf64 remainderf32 remainderf32x remainderf64 remquof32 remquof32x remquof64 rintf32 rintf32x rintf64 "
		"roundevenf32 roundevenf32x roundevenf64 roundf32 roundf32x roundf64 scalblnf32 scalblnf32x scalblnf64 scalbnf32 "
		"scalbnf32x scalbnf64 setpayloadf32 setpayloadf32x setpayloadf64 setpayloadsigf32 setpayloadsigf32x setpayloadsigf64 "
		"sincosf32 sincosf32x sincosf64 sinf32 sinf32x sinf64 sinhf32 sinhf32x sinhf64 sqrtf32 sqrtf32x sqrtf64 tanf32 "
		"tanf32x tanf64 tanhf32 tanhf32x tanhf64 tgammaf32 tgammaf32x tgammaf64 totalorderf32 totalorderf32x totalorderf64 "
		"totalordermagf32 totalordermagf32x totalordermagf64 truncf32 truncf32x truncf64 ufromfpf32 ufromfpf32x ufromfpf64 "
		"ufromfpxf32 ufromfpxf32x ufromfpxf64 y0f32 y0f32x y0f64 y1f32 y1f32x y1f64 ynf32 ynf32x ynf64"},
	{0x1f, 22800, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x1f, 22800, 0, 0x001, 0, 0x000, "fcntl64 renameat2 statx thrd_current thrd_equal thrd_sleep thrd_yield"},
	{0x1f, 22800, 0, 0x002, 0, 0x000, "daddl ddivl dmull dsubl f32addf32x f32addf64 f32divf32x f32divf64 f32mulf32x "
		"f32mulf64 f32subf32x f32subf64 f32xaddf64 f32xdivf64 f32xmulf64 f32xsubf64 fadd faddl fdiv fdivl fmul fmull fsub "
		"fsubl"},
	{0x1f, 22800, 0, 0x008, 23400, 0x001, "call_once cnd_broadcast cnd_destroy cnd_init cnd_signal cnd_timedwait cnd_wait "
		"mtx_destroy mtx_init mtx_lock mtx_timedlock mtx_trylock mtx_unlock thrd_create thrd_detach thrd_exit thrd_join "
		"tss_create tss_delete tss_get tss_set"},
	{0x1f, 22900, 0, 0x001, 0, 0x000, "getcpu posix_spawn_file_actions_addchdir_np posix_spawn_file_actions_addfchdir_np"},
	{0x1f, 23000, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x1f, 23000, 0, 0x001, 0, 0x000, "getdents64 gettid tgkill twalk_r"},
	{0x1f, 23000, 0, 0x008, 23400, 0x001, "pthread_cond_clockwait pthread_mutex_clocklock pthread_rwlock_clockrdlock "
		"pthread_rwlock_clockwrlock sem_clockwait"},
	{0x1f, 23100, 0, 0x000, 23400, 0x008, "__libpthread_version_placeholder"},
	{0x1f, 23100, 0, 0x002, 0, 0x000, "totalorder totalorderf totalorderf32 totalorderf32x totalorderf64 totalorderl "
		"totalordermag totalordermagf totalordermagf32 totalordermagf32x totalordermagf64 totalordermagl"},
	{0x1f, 23100, 0, 0x008, 23400, 0x001, "pthread_clockjoin_np"},
	{0x1f, 23200, 0, 0x001, 0, 0x000, "pthread_attr_getsigmask_np pthread_attr_setaffinity_np pthread_attr_setsigmask_np "
		"pthread_getaffinity_np pthread_getattr_np pthread_sigmask sigabbrev_np sigdescr_np strerrordesc_np strerrorname_np"},
	{0x1f, 23200, 1, 0x001, 0, 0x000, "__libc_single_threaded"},
	{0x1f, 23300, 0, 0x001, 0, 0x000, "fstat fstat64 fstatat fstatat64 lstat lstat64 mallinfo2 mknod mknodat stat stat64"},
	{0x1f, 23400, 0, 0x000, 23500, 0x004, "__rtld_version_placeholder"},
	{0x1f, 23400, 0, 0x001, 0, 0x000, "_Fork __libc_start_main __mq_open_2 __pthread_cleanup_routine __pthread_key_create "
		"__pthread_register_cancel __pthread_register_cancel_defer __pthread_unregister_cancel "
		"__pthread_unregister_cancel_restore __pthread_unwind_next _pthread_cleanup_pop _pthread_cleanup_push aio_cancel "
		"aio_cancel64 aio_error aio_error64 aio_fsync aio_fsync64 aio_init aio_read aio_read64 aio_return aio_return64 "
		"aio_suspend aio_suspend64 aio_write aio_write64 call_once close_range closefrom cnd_broadcast cnd_destroy cnd_init "
		"cnd_signal cnd_timedwait cnd_wait dladdr dladdr1 dlclose dlerror dlinfo dlmopen dlopen dlsym dlvsym dn_comp "
		"dn_expand dn_skipname execveat forkpty gai_cancel gai_error gai_suspend getaddrinfo_a lio_listio lio_listio64 login "
		"login_tty logout logwtmp mq_close mq_getattr mq_notify mq_open mq_receive mq_send mq_setattr mq_timedreceive "
		"mq_timedsend mq_unlink mtx_destroy mtx_init mtx_lock mtx_timedlock mtx_trylock mtx_unlock ns_name_compress "
		"ns_name_ntop ns_name_pack ns_name_pton ns_name_skip ns_name_uncompress ns_name_unpack openpty "
		"posix_spawn_file_actions_addclosefrom_np pthread_attr_getaffinity_np pthread_attr_getguardsize pthread_attr_getstack "
		"pthread_attr_getstackaddr pthread_attr_getstacksize pthread_attr_setguardsize pthread_attr_setstack "
		"pthread_attr_setstackaddr pthread_attr_setstacksize pthread_barrier_destroy pthread_barrier_init "
		"pthread_barrier_wait pthread_barrierattr_destroy pthread_barrierattr_getpshared pthread_barrierattr_init "
		"pthread_barrierattr_setpshared pthread_cancel pthread_clockjoin_np pthread_cond_clockwait pthread_condattr_getclock "
		"pthread_condattr_getpshared pthread_condattr_setclock pthread_condattr_setpshared pthread_create pthread_detach "
		"pthread_getattr_default_np pthread_getconcurrency pthread_getcpuclockid pthread_getname_np pthread_getspecific "
		"pthread_join pthread_key_create pthread_key_delete pthread_kill pthread_mutex_clocklock pthread_mutex_consistent "
		"pthread_mutex_getprioceiling pthread_mutex_setprioceiling pthread_mutex_timedlock pthread_mutex_trylock "
		"pthread_mutexattr_destroy pthread_mutexattr_getprioceiling pthread_mutexattr_getprotocol "
		"pthread_mutexattr_getpshared pthread_mutexattr_getrobust pthread_mutexattr_gettype pthread_mutexattr_init "
		"pthread_mutexattr_setprioceiling pthread_mutexattr_setprotocol pthread_mutexattr_setpshared "
		"pthread_mutexattr_setrobust pthread_mutexattr_settype pthread_once pthread_rwlock_clockrdlock "
		"pthread_rwlock_clockwrlock pthread_rwlock_destroy pthread_rwlock_init pthread_rwlock_rdlock "
		"pthread_rwlock_timedrdlock pthread_rwlock_timedwrlock pthread_rwlock_tryrdlock pthread_rwlock_trywrlock "
		"pthread_rwlock_unlock pthread_rwlock_wrlock pthread_rwlockattr_destroy pthread_rwlockattr_getkind_np "
		"pthread_rwlockattr_getpshared pthread_rwlockattr_init pthread_rwlockattr_setkind_np pthread_rwlockattr_setpshared "
		"pthread_setaffinity_np pthread_setattr_default_np pthread_setconcurrency pthread_setname_np pthread_setschedprio "
		"pthread_setspecific pthread_sigqueue pthread_spin_destroy pthread_spin_init pthread_spin_lock pthread_spin_trylock "
		"pthread_spin_unlock pthread_testcancel pthread_timedjoin_np pthread_tryjoin_np res_dnok res_hnok res_mailok "
		"res_mkquery res_nmkquery res_nquery res_nquerydomain res_nsearch res_nsend res_ownok res_query res_querydomain "
		"res_search res_send sem_clockwait sem_close sem_destroy sem_getvalue sem_init sem_open sem_post sem_timedwait "
		"sem_trywait sem_unlink sem_wait shm_open shm_unlink thrd_create thrd_detach thrd_exit thrd_join timer_create "
		"timer_delete timer_getoverrun timer_gettime timer_settime timespec_getres tss_create tss_delete tss_get tss_set"},
	{0x1f, 23500, 0, 0x001, 0, 0x000, "__memcmpeq _dl_find_object epoll_pwait2 posix_spawn_file_actions_addtcsetpgrp_np"},
	{0x1f, 23500, 0, 0x002, 0, 0x000, "dfmal dsqrtl f32fmaf32x f32fmaf64 f32sqrtf32x f32sqrtf64 f32xfmaf64 f32xsqrtf64 "
		"ffma ffmal fmaximum fmaximum_mag fmaximum_mag_num fmaximum_mag_numf fmaximum_mag_numf32 fmaximum_mag_numf32x "
		"fmaximum_mag_numf64 fmaximum_mag_numl fmaximum_magf fmaximum_magf32 fmaximum_magf32x fmaximum_magf64 fmaximum_magl "
		"fmaximum_num fmaximum_numf fmaximum_numf32 fmaximum_numf32x fmaximum_numf64 fmaximum_numl fmaximumf fmaximumf32 "
		"fmaximumf32x fmaximumf64 fmaximuml fminimum fminimum_mag fminimum_mag_num fminimum_mag_numf fminimum_mag_numf32 "
		"fminimum_mag_numf32x fminimum_mag_numf64 fminimum_mag_numl fminimum_magf fminimum_magf32 fminimum_magf32x "
		"fminimum_magf64 fminimum_magl fminimum_num fminimum_numf fminimum_numf32 fminimum_numf32x fminimum_numf64 "
		"fminimum_numl fminimumf fminimumf32 fminimumf32x fminimumf64 fminimuml fsqrt fsqrtl"},
	{0x1f, 23500, 4, 0x004, 0, 0x000, "__rseq_flags __rseq_size"},
	{0x1f, 23600, 0, 0x001, 0, 0x000, "arc4random arc4random_buf arc4random_uniform c8rtomb fsconfig fsmount fsopen fspick "
		"mbrtoc8 mount_setattr move_mount open_tree pidfd_getfd pidfd_open pidfd_send_signal process_madvise process_mrelease"},
	{0x1f, 23800, 0, 0x001, 0, 0x000, "__isoc23_fscanf __isoc23_fwscanf __isoc23_scanf __isoc23_sscanf __isoc23_strtoimax "
		"__isoc23_strtol __isoc23_strtol_l __isoc23_strtoll __isoc23_strtoll_l __isoc23_strtoul __isoc23_strtoul_l "
		"__isoc23_strtoull __isoc23_strtoull_l __isoc23_strtoumax __isoc23_swscanf __isoc23_vfscanf __isoc23_vfwscanf "
		"__isoc23_vscanf __isoc23_vsscanf __isoc23_vswscanf __isoc23_vwscanf __isoc23_wcstoimax __isoc23_wcstol "
		"__isoc23_wcstol_l __isoc23_wcstoll __isoc23_wcstoll_l __isoc23_wcstoul __isoc23_wcstoul_l __isoc23_wcstoull "
		"__isoc23_wcstoull_l __isoc23_wcstoumax __isoc23_wscanf __strlcat_chk __strlcpy_chk __wcslcat_chk __wcslcpy_chk "
		"strlcat strlcpy wcslcat wcslcpy"},
	{0x1f, 23900, 0, 0x001, 0, 0x000, "pidfd_getpid pidfd_spawn pidfd_spawnp posix_spawnattr_getcgroup_np "
		"posix_spawnattr_setcgroup_np stdc_bit_ceil_uc stdc_bit_ceil_ui stdc_bit_ceil_ul stdc_bit_ceil_ull stdc_bit_ceil_us "
		"stdc_bit_floor_uc stdc_bit_floor_ui stdc_bit_floor_ul stdc_bit_floor_ull stdc_bit_floor_us stdc_bit_width_uc "
		"stdc_bit_width_ui stdc_bit_width_ul stdc_bit_width_ull stdc_bit_width_us stdc_count_ones_uc stdc_count_ones_ui "
		"stdc_count_ones_ul stdc_count_ones_ull stdc_count_ones_us stdc_count_zeros_uc stdc_count_zeros_ui "
		"stdc_count_zeros_ul stdc_count_zeros_ull stdc_count_zeros_us stdc_first_leading_one_uc stdc_first_leading_one_ui "
		"stdc_first_leading_one_ul stdc_first_leading_one_ull stdc_first_leading_one_us stdc_first_leading_zero_uc "
		"stdc_first_leading_zero_ui stdc_first_leading_zero_ul stdc_first_leading_zero_ull stdc_first_leading_zero_us "
		"stdc_first_trailing_one_uc stdc_first_trailing_one_ui stdc_first_trailing_one_ul stdc_first_trailing_one_ull "
		"stdc_first_trailing_one_us stdc_first_trailing_zero_uc stdc_first_trailing_zero_ui stdc_first_trailing_zero_ul "
		"stdc_first_trailing_zero_ull stdc_first_trailing_zero_us stdc_has_single_bit_uc stdc_has_single_bit_ui "
		"stdc_has_single_bit_ul stdc_has_single_bit_ull stdc_has_single_bit_us stdc_leading_ones_uc stdc_leading_ones_ui "
		"stdc_leading_ones_ul stdc_leading_ones_ull stdc_leading_ones_us stdc_leading_zeros_uc stdc_leading_zeros_ui "
		"stdc_leading_zeros_ul stdc_leading_zeros_ull stdc_leading_zeros_us stdc_trailing_ones_uc stdc_trailing_ones_ui "
		"stdc_trailing_ones_ul stdc_trailing_ones_ull stdc_trailing_ones_us stdc_trailing_zeros_uc stdc_trailing_zeros_ui "
		"stdc_trailing_zeros_ul stdc_trailing_zeros_ull stdc_trailing_zeros_us"},
	{0x1f, 24000, 0, 0x002, 0, 0x000, "exp10m1 exp10m1f exp10m1f32 exp10m1f32x exp10m1f64 exp10m1l exp2m1 exp2m1f "
		"exp2m1f32 exp2m1f32x exp2m1f64 exp2m1l log10p1 log10p1f log10p1f32 log10p1f32x log10p1f64 log10p1l log2p1 log2p1f "
		"log2p1f32 log2p1f32x log2p1f64 log2p1l logp1 logp1f logp1f32 logp1f32x logp1f64 logp1l"},
	{0x1f, 24100, 0, 0x001, 0, 0x000, "sched_getattr sched_setattr"},
	{0x1f, 24100, 0, 0x002, 0, 0x000, "acospi acospif acospif32 acospif32x acospif64 acospil asinpi asinpif asinpif32 "
		"asinpif32x asinpif64 asinpil atan2pi atan2pif atan2pif32 atan2pif32x atan2pif64 atan2pil atanpi atanpif atanpif32 "
		"atanpif32x atanpif64 atanpil cospi cospif cospif32 cospif32x cospif64 cospil sinpi sinpif sinpif32 sinpif32x "
		"sinpif64 sinpil tanpi tanpif tanpif32 tanpif32x tanpif64 tanpil"},
	{0x1f, 24200, 0, 0x001, 0, 0x000, "__inet_ntop_chk __inet_pton_chk cfgetibaud cfgetispeed cfgetobaud cfgetospeed "
		"cfsetbaud cfsetibaud cfsetispeed cfsetobaud cfsetospeed cfsetspeed pthread_gettid_np uabs uimaxabs ulabs ullabs"},
	{0x1f, 24200, 0, 0x002, 0, 0x000, "compoundn compoundnf compoundnf32 compoundnf32x compoundnf64 compoundnl pown pownf "
		"pownf32 pownf32x pownf64 pownl powr powrf powrf32 powrf32x powrf64 powrl rootn rootnf rootnf32 rootnf32x rootnf64 "
		"rootnl rsqrt rsqrtf rsqrtf32 rsqrtf32x rsqrtf64 rsqrtl"},
	{0x1f, 24300, 0, 0x001, 0, 0x000, "__memset_explicit_chk free_aligned_sized free_sized memalignment memset_explicit "
		"mseal openat2 umaxabs"},
	{0x1f, 24300, 0, 0x002, 0, 0x000, "fromfp fromfpf fromfpf32 fromfpf32x fromfpf64 fromfpl fromfpx fromfpxf fromfpxf32 "
		"fromfpxf32x fromfpxf64 fromfpxl ufromfp ufromfpf ufromfpf32 ufromfpf32x ufromfpf64 ufromfpl ufromfpx ufromfpxf "
		"ufromfpxf32 ufromfpxf32x ufromfpxf64 ufromfpxl"},
};
