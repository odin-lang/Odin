// stb_sprintf - v2.00 - public domain snprintf() implementation
// by Jeff Roberts   https://github.com/nothings/stb_sprintf
//
// allowed types:  sc v uidBboXx p AaGgEeFf n
// lengths      :  hh h l ll j z t L w8 w16 w32 w64 I64 I32 I
//
// Contributors:
//    Fabian "ryg" Giesen (reformatting)
//    github:aganm (attribute format)
// Contributors (bugfixes): github:d26435, github:trex78,
//    Jari Komppa (SI suffixes), Rohit Nirmal, Marcin Wojdyr,
//    Leonard Ritter, Stefano Zanotti, Adam Allison, Arvid
//    Gerstmann, Markus Kolb.
//
// VERSION HISTORY:
//    2.00  (2026-12)  Jeff Roberts
//       New %e, %f and %g conversion using Russ Cox's unrounded scaling
//       stuff - rounds to nearest, ties to even, up to 18 significant digits.
//       Speed improvements throughout, with SSE2 and NEON scanning.
//       Wide text (%ls, %lc, %w16s, %w32s), written as UTF-8.
//       String slices passed by value (%v, %lv, %w16v, %w32v).
//       Accepts every C99 conversion, flag and length, plus %b and the
//       w8, w16, w32 and w64 lengths from C23.
//       Added stbsp_printf, size_t buffer counts and STB_SPRINTF_NOWIDE.
//       Removed STB_SPRINTF_MSVC_MODE.
//       Many bug fixes, with regression tests.
//    1.x   (2016 to 2021)
//       Cleanup and reformatting by Fabian "ryg" Giesen (2017).
//       SI and JEDEC suffixes by Jari Komppa.
//       Format checking attribute by github:aganm.
//       Bug fixes from the contributors listed above.
//    Initial version  (2015/10/20)  Jeff Roberts / RAD Game Tools
//
// LICENSE:
//
//   See end of file for license information.

#ifndef STB_SPRINTF_H_INCLUDE
#define STB_SPRINTF_H_INCLUDE

/*
Single file sprintf replacement.

Written by Jeff Roberts.

This is a full sprintf replacement that supports everything that
the C runtime sprintfs support, including float/double, 64-bit integers,
hex floats, field parameters (%*.*d stuff), length reads backs, etc.

Why would you need this if sprintf already exists?  Well, first off,
it's *much* faster (see below). It's also much smaller than the CRT
versions code-space-wise. We've also added some simple improvements
that are super handy (commas in thousands, callbacks at buffer full,
for example). Finally, the format strings for MSVC and GCC differ
for 64-bit integers (among other small things), so this lets you use
the same format strings in cross platform code.

It uses the standard single file trick of being both the header file
and the source itself. If you just include it normally, you just get
the header file function definitions. To get the code, you include
it from a C or C++ file and define STB_SPRINTF_IMPLEMENTATION first.

The formatter uses stdarg macros and fixed-size copies. Some targets
need compiler runtime helpers for 64-bit integer arithmetic.

Approximate sizes added to a minimal C program (MSVC x64, /O2 /MT):

                                            Code    Code + data
  stbsp_sprintf only                    10.0 KiB       12.2 KiB
  stbsp_sprintf w/ no float or wide      5.1 KiB        5.8 KiB
  Static CRT sprintf only               25.3 KiB       29.7 KiB

API:
====
int stbsp_sprintf( char * buf, char const * fmt, ... )
int stbsp_snprintf( char * buf, size_t count, char const * fmt, ... )
  count includes the terminator. A zero count only measures the formatted
  length and permits a null destination. A nonzero count terminates the output.
  Literal widths and precisions larger than INT_MAX are treated as INT_MAX.

int stbsp_vsprintf( char * buf, char const * fmt, va_list va )
int stbsp_vsnprintf( char * buf, size_t count, char const * fmt, va_list va )
  The va_list forms use the same capacity and return conventions. The return
  value excludes the terminator and counts even the characters that did not fit.

int stbsp_printf( char const * fmt, ... )
  To enable this optional function, define STB_SPRINTF_STDIO_IMPLEMENTATION
  alongside STB_SPRINTF_IMPLEMENTATION, or in a separate file with the same
  STB_SPRINTF_MIN. It writes to stdout using one STB_SPRINTF_MIN-byte stack
  buffer (512 bytes by default) and returns the character count or -1 on
  error. The normal buffering of stdout applies.

int stbsp_vsprintfcb( STBSP_SPRINTFCB * callback, void * user, char * buf, char const * fmt, va_list va )
    typedef char * STBSP_SPRINTFCB( char const * buf, void * user, int len );
  Supply a buffer of at least STB_SPRINTF_MIN bytes. Your callback receives
  1 to STB_SPRINTF_MIN bytes at a time, without a terminator. Return the next
  buffer to use or 0 to stop converting.

void stbsp_set_separators( char comma, char period )
  Set the comma and period characters to use.

FLOATS/DOUBLES:
===============
For %e, %f and %g, decimal conversion rounds to nearest, with ties to
an even last digit. It computes up to 18 significant digits. Additional
places are filled with zeros, not the full decimal expansion. Use %.17g
to round-trip a finite IEEE double through a correctly rounded parser.
The default %g precision is six significant digits.

The L length is accepted, but its argument is read as a double. Cast a
long double argument to double where long double is a wider type.

For %a and %A, omit the precision to print only the hexadecimal fraction
digits needed for an exact result. An explicit precision keeps trailing
zeros and rounds ties to even.

If you don't need floating-point formatting, define STB_SPRINTF_NOFLOAT
before including the implementation. This saves about 5 KiB of code
and data in the MSVC build above.

STRING SLICES:
==============
%v takes a stb_sprintf_stringslice by value and writes exactly count
bytes starting at ptr, including any zero bytes. A function that returns
a slice can be used directly as an argument:

    stbsp_sprintf( buf, "(%d) voila: %v", num, slicefunc( str, 2, 8 ) );

A precision limits the bytes written and a width pads them, as with %s.

%lv, %w16v and %w32v take a stb_sprintf_wideslice, stb_sprintf_utf16slice
or stb_sprintf_utf32slice. Their count is the number of elements, not
bytes. The text is written as UTF-8, as described under WIDE TEXT.

WIDE TEXT:
==========
%ls takes a wchar_t const * and %lc takes a wint_t. The text is written
as UTF-8. It is read as UTF-16 where wchar_t is 16 bits wide and as
UTF-32 elsewhere. To name the encoding specifically, use %w16s and %w16c
for char16_t, or %w32s and %w32c for char32_t text.

The width and precision count bytes of UTF-8, and a precision never
splits a character. An unpaired surrogate or a value above U+10FFFF is
written as U+FFFD. The locale is not used.

If you don't need wide text, define STB_SPRINTF_NOWIDE before including
the implementation. This saves about 1.3 KiB of code and data in the
MSVC build above. The wide conversions are then read as %s, %c and %v.

64-BIT INTS:
============
This library also supports 64-bit integers and you can use MSVC style or
GCC style indicators (%I64d or %lld). It also supports the C99 lengths
for intmax_t, size_t and ptrdiff_t (%jd, %zu and %td), and the C23
lengths w8, w16, w32 and w64 for an integer of that many bits (%w64d).

POINTERS:
=========
%p writes a pointer as %#x would, such as 0x1a2b3c4d. A null pointer is
written as (nullptr), and a null string for %s as (null).

EXTRAS:
=======
Like some GCCs, for integers and floats, you can use a ' (single quote)
specifier and commas will be inserted on the thousands: "%'d" on 12345
would print 12,345.

Compilers that check printf formats may warn about extensions such as '
and $. Define STB_SPRINTF_NO_FORMAT_CHECK before the first include to
omit the printf attribute on stbsp_sprintf, stbsp_snprintf and stbsp_printf.

For decimal integers and %f, use "$" to scale by powers of 1000, or
"$$" to scale by powers of 1024. "$$$" uses 1024 with JEDEC suffixes.
Integers below the first unit print without a fraction. Scaled integers
use one decimal place by default: "%$d" prints 1000 as "1.0 k".
For 2536000, "%$.2d" prints "2.54 M", "%$$.2d" prints "2.42 Mi" and
"%$$$.2d" prints "2.42 M". Add "_" to omit the space: "%_$d" prints "2.5M".

In addition to octal and hexadecimal conversions, you can print
integers in binary: "%b" for 256 would print 100000000.

PERFORMANCE vs MSVC 2026 (Windows, /O2 /MT):
============================================
x64: AMD Threadripper PRO 7985WX. ARM64: Snapdragon X Plus X1P-64-100.
Speedup is the best static UCRT time divided by the best stb_sprintf
time over ten passes. The printers take turns going first on one
pinned core, using the same 4096-call batches of sampled inputs.

  sprintf format     Input                                  x64   ARM64
  "%d"               0 to 99                               2.9x    3.2x
  "%d"               32-bit signed                         3.4x    3.9x
  "%24d"             32-bit signed                         4.3x    3.8x
  "%I64d"            64-bit, in signed 32-bit range        3.4x    3.9x
  "%I64d"            64-bit, outside signed 32-bit range   3.3x    4.2x
  "%x"               32-bit unsigned                       4.1x    5.6x
  "%08x"             32-bit unsigned                       4.4x    5.9x
  "%016llx"          64-bit unsigned                       6.5x    8.8x
  "%02u:%02u:%02u"   time of day                           3.0x    3.8x

  "%f"               floats, 1e-10 to 1e+10                7.6x    4.5x
  "%e"               floats, 1e-10 to 1e+10                7.2x    5.1x
  "%g"               floats, 1e-10 to 1e+10                7.4x    4.5x
  "%.9g"             floats, 1e-10 to 1e+10                7.1x    4.7x
  "%.17g"            random normalized doubles            18.4x   17.1x
  "%f"               doubles near 1e-300                  19.0x   19.6x
  "%f"               doubles near 1e+300 *                64.1x   58.4x
  "%e"               doubles near 1e-300                  11.9x    9.1x
  "%e"               doubles near 1e+300                  10.3x    8.0x
  "%.320f"           doubles near 1e-300 *                60.3x   52.4x
  "%a"               random normalized doubles *           4.5x    2.9x
  "%.13a"            random normalized doubles             4.6x    3.3x

  (no conversions)   12-byte format string                 7.8x   12.3x
  "%s"               12-byte argument                      3.2x    3.7x
  (no conversions)   512-byte format string               70.0x   96.6x
  "%s"               512-byte argument                     1.3x    1.6x
  "%s%s%s"           three 64-byte strings                 2.6x    2.1x
  64 bytes + "%d"    32-bit signed                        14.8x   15.9x
  "%s: %d (0x%08x)"  "code", signed and unsigned int       3.8x    3.6x

  snprintf format    Arguments                              x64   ARM64
  "%u:%s"            64-byte string, 16-byte buffer        2.2x    2.3x
  "v=%u:%.3f"        length only (NULL, 0)                 4.7x    3.8x

* Both outputs round-trip for these samples, but the text can differ.
  For %f, stb_sprintf pads with zeros after 18 significant digits
  while the UCRT computes more digits. For %a, stb_sprintf omits
  trailing fractional zeros.
*/

#ifdef STB_SPRINTF_STATIC
#define STBSP__PUBLICDEC static
#define STBSP__PUBLICDEF static
#elif defined(__cplusplus)
#define STBSP__PUBLICDEC extern "C"
#define STBSP__PUBLICDEF extern "C"
#else
#define STBSP__PUBLICDEC extern
#define STBSP__PUBLICDEF
#endif

// The destination must not overlap the format or input strings.
#if !defined(__cplusplus) && defined(__STDC_VERSION__) && __STDC_VERSION__ >= 199901L
#define STBSP__RESTRICT restrict
#else
#define STBSP__RESTRICT
#endif

#if !defined(STB_SPRINTF_NO_FORMAT_CHECK) && defined(__has_attribute)
 #if __has_attribute(format)
   #define STBSP__ATTRIBUTE_FORMAT(fmt,va) __attribute__((format(printf,fmt,va)))
 #endif
#endif

#ifndef STBSP__ATTRIBUTE_FORMAT
#define STBSP__ATTRIBUTE_FORMAT(fmt,va)
#endif

#ifdef _MSC_VER
#define STBSP__NOTUSED(v)  (void)(v)
#else
#define STBSP__NOTUSED(v)  (void)sizeof(v)
#endif

#include <stdarg.h> // for va_arg(), va_list()
#include <stddef.h> // size_t, ptrdiff_t

#ifndef STB_SPRINTF_MIN
#define STB_SPRINTF_MIN 512 // how many characters per callback
#endif
typedef char *STBSP_SPRINTFCB(const char *buf, void *user, int len);

// The argument of %v: 'count' bytes of text starting at 'ptr'. No terminator is needed.
typedef struct
{
   char const *ptr;
   size_t count;
} stb_sprintf_stringslice;

// In C, char16_t and char32_t are these unsigned types.
#if defined(__cplusplus) && (__cplusplus >= 201103L || (defined(_MSC_VER) && _MSC_VER >= 1900))
#define STBSP__CHAR16 char16_t
#define STBSP__CHAR32 char32_t
#else
#define STBSP__CHAR16 unsigned short
#define STBSP__CHAR32 unsigned int
#endif

// The arguments of %lv, %w16v and %w32v: 'count' elements of wchar_t, UTF-16 or
// UTF-32 text starting at 'ptr'. No terminator is needed.
typedef struct
{
   wchar_t const *ptr;
   size_t count;
} stb_sprintf_wideslice;

typedef struct
{
   STBSP__CHAR16 const *ptr;
   size_t count;
} stb_sprintf_utf16slice;

typedef struct
{
   STBSP__CHAR32 const *ptr;
   size_t count;
} stb_sprintf_utf32slice;

#ifndef STB_SPRINTF_DECORATE
#define STB_SPRINTF_DECORATE(name) stbsp_##name // define this before including if you want to change the names
#endif

STBSP__PUBLICDEC int STB_SPRINTF_DECORATE(vsprintf)(char * STBSP__RESTRICT buf, char const * STBSP__RESTRICT fmt, va_list va);
STBSP__PUBLICDEC int STB_SPRINTF_DECORATE(vsnprintf)(char * STBSP__RESTRICT buf, size_t count, char const * STBSP__RESTRICT fmt, va_list va);
STBSP__PUBLICDEC int STB_SPRINTF_DECORATE(sprintf)(char * STBSP__RESTRICT buf, char const * STBSP__RESTRICT fmt, ...) STBSP__ATTRIBUTE_FORMAT(2,3);
STBSP__PUBLICDEC int STB_SPRINTF_DECORATE(snprintf)(char * STBSP__RESTRICT buf, size_t count, char const * STBSP__RESTRICT fmt, ...) STBSP__ATTRIBUTE_FORMAT(3,4);
#if !defined(STB_SPRINTF_STATIC) || defined(STB_SPRINTF_STDIO_IMPLEMENTATION)
STBSP__PUBLICDEC int STB_SPRINTF_DECORATE(printf)(char const * STBSP__RESTRICT fmt, ...) STBSP__ATTRIBUTE_FORMAT(1, 2);
#endif

STBSP__PUBLICDEC int STB_SPRINTF_DECORATE(vsprintfcb)(STBSP_SPRINTFCB *callback, void *user, char * STBSP__RESTRICT buf, char const * STBSP__RESTRICT fmt, va_list va);
STBSP__PUBLICDEC void STB_SPRINTF_DECORATE(set_separators)(char comma, char period);

#endif // STB_SPRINTF_H_INCLUDE

#ifdef STB_SPRINTF_IMPLEMENTATION

#include <limits.h> // INT_MAX

#define stbsp__uint32 unsigned int
#define stbsp__int32 signed int

#ifdef _MSC_VER
#define stbsp__uint64 unsigned __int64
#define stbsp__int64 signed __int64
#else
#define stbsp__uint64 unsigned long long
#define stbsp__int64 signed long long
#endif

#if (defined(__STDC_VERSION__) && __STDC_VERSION__ >= 199901L) || (defined(__cplusplus) && __cplusplus >= 201103L) || (defined(_MSC_VER) && _MSC_VER >= 1600)
#include <stdint.h>
#endif

#ifndef stbsp__uintptr
#if defined(UINTPTR_MAX)
#define stbsp__uintptr uintptr_t
#elif defined(__UINTPTR_TYPE__)
#define stbsp__uintptr __UINTPTR_TYPE__
#else
#define stbsp__uintptr size_t
#endif
#endif

#if defined(_WIN64) || defined(__LP64__) || (defined(UINTPTR_MAX) && UINTPTR_MAX > 0xffffffffU)
#define STBSP__WORD_BYTES 8
#else
#define STBSP__WORD_BYTES 4
#endif

#ifndef STB_SPRINTF_NOFLOAT
// Leave room before the digits for separators and a decimal point.
// The converter writes digits backwards from here.
#define STBSP__DIGIT_SPACE 32
// Nonnegative precision counts decimal places; negative precision requests -precision significant digits.
static stbsp__int32 stbsp__real_to_str(char const **OutStart, stbsp__uint32 *OutLen, char *Out, int *OutDecimalPos, double value, int precision);
static stbsp__int32 stbsp__real_to_parts(stbsp__uint64 *OutFraction, int *OutExponent, double value);
#define STBSP__SPECIAL 0x7000
#endif

static char stbsp__period = '.';
static char stbsp__comma = ',';

STBSP__PUBLICDEF void STB_SPRINTF_DECORATE(set_separators)(char pcomma, char pperiod)
{
   stbsp__period = pperiod;
   stbsp__comma = pcomma;
}

enum
{
   STBSP__LEFTJUST = 1,
   STBSP__LEADINGPLUS = 2,
   STBSP__LEADINGSPACE = 4,
   STBSP__LEADING_0X = 8,
   STBSP__LEADINGZERO = 16,
   STBSP__INTMAX = 32,
   STBSP__TRIPLET_COMMA = 64,
   STBSP__NEGATIVE = 128,
   STBSP__HALFWIDTH = 256,
   STBSP__METRIC_SUFFIX = 512,
   STBSP__METRIC_1024 = (STBSP__METRIC_SUFFIX << 1),
   STBSP__METRIC_JEDEC = (STBSP__METRIC_1024 << 1),
   STBSP__METRIC_NOSPACE = 4096
};

#if defined(_MSC_VER)
#define STBSP__INLINE __forceinline
#define STBSP__NOINLINE __declspec(noinline)
#elif defined(__GNUC__) || defined(__clang__)
#define STBSP__INLINE __inline__ __attribute__((__always_inline__))
#define STBSP__NOINLINE __attribute__((__noinline__))
#else
#define STBSP__INLINE
#define STBSP__NOINLINE
#endif

// Both char and short arrive through the default argument promotions as int.
// The lengths hh and w8 name a char.
static int stbsp__narrow_int(int value, char const *length, int bSigned)
{
   if (length[1] == 'h' || length[1] == '8')
   {
      return bSigned ? (signed char)value : (unsigned char)value;
   }
   return bSigned ? (short)value : (unsigned short)value;
}

static char const *stbsp__parse_number(char const *src, int *OutValue)
{
   int value = 0;
   while ((unsigned)(*src - '0') < 10)
   {
      int const digit = *src - '0';
      if (value > INT_MAX / 10 || (value == INT_MAX / 10 && digit > INT_MAX % 10))
      {
         value = INT_MAX;
      }
      else
      {
         value = value * 10 + digit;
      }
      ++src;
   }
   *OutValue = value;
   return src;
}

static void stbsp__lead_sign(stbsp__uint32 fl, char *Out)
{
   if (fl & (STBSP__NEGATIVE | STBSP__LEADINGPLUS | STBSP__LEADINGSPACE))
   {
      Out[0] = 1;
      Out[1] = (fl & STBSP__NEGATIVE) ? '-' : (fl & STBSP__LEADINGPLUS) ? '+' : ' ';
   }
}

#if defined(_MSC_VER) && !defined(__SIZEOF_INT128__) && (defined(_M_X64) || defined(_M_ARM64) || defined(_M_ARM64EC))
#include <intrin.h>
#endif

// An aligned load can read past the terminator. ASan and HWASan track the end of
// each string object, and MSan tracks the uninitialized bytes that follow it.
#if (defined(__SANITIZE_ADDRESS__) && __SANITIZE_ADDRESS__) || defined(__SANITIZE_HWADDRESS__)
#define STBSP__BYTE_SCAN
#elif defined(__has_feature)
#if __has_feature(address_sanitizer) || __has_feature(hwaddress_sanitizer) || __has_feature(memory_sanitizer)
#define STBSP__BYTE_SCAN
#endif
#endif

// A fixed-size copy can use a word transfer without promising alignment.
#if defined(__clang__) || defined(__GNUC__)
#define stbsp__copy_fixed __builtin_memcpy
#elif defined(_MSC_VER)
#include <string.h>
#pragma intrinsic(memcpy)
#define stbsp__copy_fixed memcpy
#else
static void stbsp__copy_fixed(void *Out, void const *src, size_t count)
{
   size_t i;
   for (i = 0; i < count; ++i)
   {
      ((char *)Out)[i] = ((char const *)src)[i];
   }
}
#endif

static void stbsp__write_digit_pair(char *Out, stbsp__uint32 pair)
{
   static char const digits[] =
      "00010203040506070809101112131415161718192021222324"
      "25262728293031323334353637383940414243444546474849"
      "50515253545556575859606162636465666768697071727374"
      "75767778798081828384858687888990919293949596979899";
#if defined(stbsp__copy_fixed) && !defined(STB_SPRINTF_NOUNALIGNED)
   stbsp__copy_fixed(Out, digits + pair * 2, 2);
#else
   Out[0] = digits[pair * 2];
   Out[1] = digits[pair * 2 + 1];
#endif
}

#ifndef STBSP__BYTE_SCAN
static int stbsp__is_scan_aligned(char const *src, char const *dest, stbsp__uint32 width)
{
   stbsp__uintptr address = (stbsp__uintptr)src;
#ifdef STB_SPRINTF_NOUNALIGNED
   address |= (stbsp__uintptr)dest;
#else
   STBSP__NOTUSED(dest);
#endif
   return (address & (width - 1)) == 0;
}
#endif

// Keep short loops compact.
#if defined(_MSC_VER) && !defined(__clang__) && _MSC_VER >= 1900
#define STBSP__NO_UNROLL_LOOP_START __pragma(loop(no_vector))
#elif defined(__clang__) && (__clang_major__ >= 4 || (__clang_major__ == 3 && __clang_minor__ >= 5))
#define STBSP__NO_UNROLL_LOOP_START _Pragma("clang loop unroll(disable)") _Pragma("clang loop vectorize(disable)")
#elif defined(__GNUC__) && __GNUC__ >= 14
#define STBSP__NO_UNROLL_LOOP_START _Pragma("GCC unroll 0") _Pragma("GCC novector")
#else
#define STBSP__NO_UNROLL_LOOP_START
#endif

#if defined(stbsp__copy_fixed) && !defined(STB_SPRINTF_NOUNALIGNED)
static STBSP__NOINLINE char *stbsp__copy_long(char *Out, char const *src, stbsp__uint32 count)
{
   char *const end = Out + count;
   char const *const last = src + count - 16;
   STBSP__NO_UNROLL_LOOP_START
   do
   {
      stbsp__copy_fixed(Out, src, 16);
      Out += 16;
      src += 16;
   } while (src < last);
   stbsp__copy_fixed(end - 16, last, 16);
   return end;
}
#endif

static STBSP__INLINE char *stbsp__copy_bytes(char *Out, char const *src, stbsp__uint32 count)
{
#if defined(stbsp__copy_fixed) && !defined(STB_SPRINTF_NOUNALIGNED)
   // The first and last stores may overlap but never extend past the field.
   if (count > 16)
   {
      return stbsp__copy_long(Out, src, count);
   }
   if (count >= 8)
   {
      stbsp__copy_fixed(Out, src, 8);
      stbsp__copy_fixed(Out + count - 8, src + count - 8, 8);
   }
   else if (count >= 4)
   {
      stbsp__copy_fixed(Out, src, 4);
      stbsp__copy_fixed(Out + count - 4, src + count - 4, 4);
   }
   else if (count)
   {
      Out[0] = src[0];
      if (count >= 2)
      {
         stbsp__copy_fixed(Out + count - 2, src + count - 2, 2);
      }
   }
   return Out + count;
#else
   while (count)
   {
      *Out++ = *src++;
      --count;
   }
   return Out;
#endif
}

// Count down to avoid a memcpy call for short prefixes, suffixes and fill tails.
static STBSP__INLINE void stbsp__copy_tail(char *Out, char const *src, stbsp__uint32 count)
{
   STBSP__NO_UNROLL_LOOP_START
   while (count)
   {
      --count;
      Out[count] = src[count];
   }
}

// Share the fill loop and keep its pattern variable so Clang doesn't call memset.
static STBSP__NOINLINE char *stbsp__fill_pattern(char *Out, stbsp__uint32 pattern, stbsp__uint32 count)
{
   char *const end = Out + count;
   stbsp__uint32 const tail = count & (STBSP__WORD_BYTES - 1);
   stbsp__uint32 words = count / STBSP__WORD_BYTES;
   stbsp__uint64 const word = ((stbsp__uint64)pattern << 32) | pattern;
   while (words)
   {
      stbsp__copy_fixed(Out, &word, STBSP__WORD_BYTES);
      Out += STBSP__WORD_BYTES;
      --words;
   }
   if (tail >= 4)
   {
      stbsp__copy_fixed(Out, &pattern, sizeof(pattern));
      Out += 4;
   }
   stbsp__copy_tail(Out, (char const *)&pattern, tail & 3);
   return end;
}

// The comma position is zero-based within a four-byte cycle, or -1 for a solid fill.
static char *stbsp__fill_chars(char *Out, char value, stbsp__uint32 count, int comma_at)
{
   stbsp__uint32 pattern = (unsigned char)value * 0x01010101u;
#ifdef STB_SPRINTF_NOUNALIGNED
   while (count && ((stbsp__uintptr)Out & (STBSP__WORD_BYTES - 1)))
   {
      *Out = comma_at == 0 ? stbsp__comma : value;
      ++Out;
      if (comma_at >= 0)
      {
         comma_at = (comma_at + 3) & 3;
      }
      --count;
   }
#endif
   if (comma_at >= 0)
   {
      ((char *)&pattern)[comma_at] = stbsp__comma;
   }
   return stbsp__fill_pattern(Out, pattern, count);
}

// Each full group takes two digit pairs, including any zeros between groups.
static STBSP__INLINE char *stbsp__write_decimal(char *OutEnd, stbsp__uint64 value)
{
   stbsp__uint32 n;
   while (value >= 10000)
   {
      n = (stbsp__uint32)(value % 10000);
      value /= 10000;
      OutEnd -= 4;
      stbsp__write_digit_pair(OutEnd, n / 100);
      stbsp__write_digit_pair(OutEnd + 2, n % 100);
   }
   n = (stbsp__uint32)value;
   if (n >= 100)
   {
      OutEnd -= 2;
      stbsp__write_digit_pair(OutEnd, n % 100);
      n /= 100;
   }
   OutEnd -= 2;
   stbsp__write_digit_pair(OutEnd, n);
   return OutEnd + (n < 10);
}

// The integer part includes any implied zeros following the stored digits.
static char *stbsp__group_digits(char *Out, char const *src, stbsp__uint32 count, stbsp__uint32 integer_digits, unsigned width)
{
   stbsp__uint32 left = (integer_digits - 1) % width + 1;
   STBSP__NO_UNROLL_LOOP_START
   while (1)
   {
      *Out = *src;
      ++Out;
      ++src;
      --count;
      if (!count)
      {
         break;
      }
      --left;
      if (!left)
      {
         *Out = stbsp__comma;
         ++Out;
         left = width;
      }
   }
   return Out;
}

#ifndef STB_SPRINTF_NOFLOAT
static unsigned stbsp__metric_divisor(unsigned fl)
{
   return (fl & STBSP__METRIC_1024) ? 1024u : 1000u;
}

// 'places' is the number of decimal places to be printed. A negative count keeps the magnitude.
static STBSP__NOINLINE double stbsp__write_metric(char *OutSuffix, double value, unsigned fl, int places)
{
   double const divisor = stbsp__metric_divisor(fl);
   double limit = 0.5;
   unsigned scale = 0;
   unsigned count = (fl & STBSP__METRIC_NOSPACE) ? 0 : 1;
   int i;
   // Half a unit in the last printed place. Past 16 places it is smaller than
   // the spacing of the doubles just below the divisor.
   for (i = 0; i < places && i < 16; ++i)
   {
      limit /= 10.0;
   }
   // A value that would round up to the divisor moves to the next unit: 999.96 prints as 1.0 k.
   limit = divisor - limit;
   while (places >= 0 && scale < 4 && (value >= limit || value <= -limit))
   {
      value /= divisor;
      ++scale;
   }
   OutSuffix[1] = ' ';
   if (scale)
   {
      char const *const units = (fl & STBSP__METRIC_1024) ? "_KMGT" : "_kMGT";
      ++count;
      OutSuffix[count] = units[scale];
      if ((fl & STBSP__METRIC_1024) && !(fl & STBSP__METRIC_JEDEC))
      {
         ++count;
         OutSuffix[count] = 'i';
      }
   }
   OutSuffix[0] = (char)count;
   return value;
}

static void stbsp__write_exponent(char *Out, char marker, int exponent, unsigned minimum)
{
   unsigned const value = (unsigned)(exponent < 0 ? -exponent : exponent);
   unsigned size = value >= 1000 ? 4 : value >= 100 ? 3 : value >= 10 ? 2 : 1;
   if (size < minimum)
   {
      size = minimum;
   }
   // Right-align two pairs. The length, marker and sign cover any surplus digits.
   stbsp__write_digit_pair(Out + size - 1, value / 100);
   stbsp__write_digit_pair(Out + size + 1, value % 100);
   Out[0] = (char)(size + 2);
   Out[1] = marker;
   Out[2] = exponent < 0 ? '-' : '+';
}
#endif

#ifndef STBSP__BYTE_SCAN
#if STBSP__WORD_BYTES == 8 && defined(stbsp__copy_fixed) && !defined(_M_ARM64EC) && \
   (defined(__SSE2__) || (defined(_M_X64) && !defined(__clang__)))
#include <emmintrin.h>
typedef __m128i StbspBlock;
typedef unsigned StbspMask;
#define STBSP__STOP_BITS 1
#elif (defined(_M_ARM64) && !defined(__clang__)) || \
      (defined(__aarch64__) && defined(__ARM_NEON) && !defined(__AARCH64EB__))
#if defined(_MSC_VER) && !defined(__clang__)
#include <arm64_neon.h>
#else
#include <arm_neon.h>
#endif
typedef uint8x16_t StbspBlock;
typedef stbsp__uint64 StbspMask;
#define STBSP__STOP_BITS 4
#else
typedef stbsp__uint64 StbspBlock;
typedef stbsp__uint64 StbspMask;
#endif
#endif

#if defined(STBSP__STOP_BITS) || !defined(STB_SPRINTF_NOFLOAT)
// Scan up to 16 lanes from the low end. At least one lane must be nonzero.
static STBSP__INLINE unsigned stbsp__first_nonzero_lane(stbsp__uint64 mask, unsigned lane_bits)
{
#if defined(__clang__) || defined(__GNUC__)
   return (unsigned)__builtin_ctzll(mask) / lane_bits;
#elif defined(_MSC_VER) && (defined(_M_X64) || defined(_M_ARM64))
   unsigned long bit;
   _BitScanForward64(&bit, mask);
   return (bit / lane_bits) & 15;
#else
   unsigned const lane_mask = (1u << lane_bits) - 1;
   unsigned index = 0;
   while (!(mask & lane_mask))
   {
      mask >>= lane_bits;
      ++index;
   }
   return index;
#endif
}
#endif

#ifndef STBSP__BYTE_SCAN
static STBSP__INLINE StbspMask stbsp__stops(StbspBlock bytes, int bLiteral)
{
#if !defined(STBSP__STOP_BITS)
   StbspMask matches = bytes - 0x0101010101010101ULL;
   if (bLiteral)
   {
      matches |= (bytes ^ 0x2525252525252525ULL) - 0x0101010101010101ULL;
   }
   return matches & ~bytes & 0x8080808080808080ULL;
#elif STBSP__STOP_BITS == 1
   __m128i matches = _mm_cmpeq_epi8(bytes, _mm_setzero_si128());
   if (bLiteral)
   {
      matches = _mm_or_si128(matches, _mm_cmpeq_epi8(bytes, _mm_set1_epi8('%')));
   }
   return (unsigned)_mm_movemask_epi8(matches);
#else
   uint8x16_t matches = vceqq_u8(bytes, vdupq_n_u8(0));
   if (bLiteral)
   {
      matches = vorrq_u8(matches, vceqq_u8(bytes, vdupq_n_u8('%')));
   }
   // Narrow adjacent byte flags to a pair of nibbles in input order.
   return vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(matches), 4)), 0);
#endif
}

// Ignore the lanes above a four- or eight-byte prefix.
static STBSP__INLINE StbspMask stbsp__short_stops(stbsp__uint64 word, unsigned width, int bLiteral)
{
#ifndef STBSP__STOP_BITS
   STBSP__NOTUSED(width);
   return (stbsp__uint32)stbsp__stops(word, bLiteral);
#else
#if STBSP__STOP_BITS == 1
   StbspBlock const bytes = _mm_cvtsi64_si128((stbsp__int64)word);
#else
   StbspBlock const bytes = vreinterpretq_u8_u64(vdupq_n_u64(word));
#endif
   StbspMask const mask = (StbspMask)((1ULL << (width * STBSP__STOP_BITS)) - 1);
   return stbsp__stops(bytes, bLiteral) & mask;
#endif
}

#ifdef STBSP__STOP_BITS
#define STBSP__SCAN_INLINE STBSP__INLINE
#else
// Allow an out-of-line scalar scan when the masks would cause register spills.
#define STBSP__SCAN_INLINE
#endif

// Aligned loads may include bytes after NUL but cannot straddle a page.
// Start on a four-byte boundary. Literal scans copy up to '%' or NUL; %s scans
// only count bytes. Leave a partial callback word to the byte loop in vsprintfcb.
static STBSP__SCAN_INLINE char const *stbsp__scan_words(char *Out, char const *src, stbsp__uint32 available, int bLiteral)
{
   StbspMask hits;
   for (;;)
   {
      stbsp__uint32 word;
#if STBSP__WORD_BYTES == 8
      unsigned const width = sizeof(StbspBlock);
      if (stbsp__is_scan_aligned(src, Out, width))
      {
         while (available >= width)
         {
            StbspBlock bytes;
            stbsp__copy_fixed(&bytes, src, sizeof(bytes));
            hits = stbsp__stops(bytes, bLiteral);
            if (hits)
            {
               goto found;
            }
            if (bLiteral)
            {
               stbsp__copy_fixed(Out, &bytes, sizeof(bytes));
               Out += width;
            }
            src += width;
            available -= width;
         }
      }
#endif
      if (available < 4)
      {
         break;
      }
#ifdef STBSP__STOP_BITS
      // An aligned pair gets a short literal to the vector boundary in one copy.
      if (bLiteral && stbsp__is_scan_aligned(src, Out, 8) && available >= 8)
      {
         stbsp__uint64 pair;
         stbsp__copy_fixed(&pair, src, sizeof(pair));
         hits = stbsp__short_stops(pair, 8, 1);
         if (hits)
         {
            goto found;
         }
         stbsp__copy_fixed(Out, &pair, sizeof(pair));
         Out += 8;
         src += 8;
         available -= 8;
         if (!*src)
         {
            break;
         }
         continue;
      }
#endif
      stbsp__copy_fixed(&word, src, sizeof(word));
      hits = stbsp__short_stops(word, 4, bLiteral);
      if (hits)
      {
         goto found;
      }
      if (bLiteral)
      {
         stbsp__copy_fixed(Out, &word, sizeof(word));
         Out += 4;
      }
      src += 4;
      available -= 4;
      if (bLiteral && !*src)
      {
         break;
      }
   }
   if (!bLiteral)
   {
      while (available && *src)
      {
         --available;
         ++src;
      }
   }
   return src;

found:
#ifdef STBSP__STOP_BITS
   {
      unsigned const count = stbsp__first_nonzero_lane(hits, STBSP__STOP_BITS);
      if (bLiteral)
      {
         stbsp__copy_bytes(Out, src, count);
      }
      return src + count;
   }
#else
   while (available && *src && (!bLiteral || *src != '%'))
   {
      if (bLiteral)
      {
         *Out = *src;
         ++Out;
      }
      --available;
      ++src;
   }
   return src;
#endif
}

#if defined(STBSP__STOP_BITS) && !defined(STB_SPRINTF_NOUNALIGNED)
#define STBSP__HEX_BLOCK
// Write all 16 digits, most significant first. Return the first nonzero digit
// or the last digit for zero. A hex fraction uses the whole block, including leading zeros.
static STBSP__NOINLINE char *stbsp__hex_block(char *Out, stbsp__uint64 value, char const *digits)
{
#if defined(_MSC_VER) && !defined(__clang__)
   unsigned long bit;
#endif
#if STBSP__STOP_BITS == 1
#if defined(_MSC_VER) && !defined(__clang__)
   __m128i const bytes = _mm_cvtsi64_si128((stbsp__int64)_byteswap_uint64(value));
#else
   __m128i const bytes = _mm_cvtsi64_si128((stbsp__int64)__builtin_bswap64(value));
#endif
   __m128i const pairs = _mm_unpacklo_epi8(_mm_srli_epi16(bytes, 4), bytes);
   __m128i const nibble = _mm_and_si128(pairs, _mm_set1_epi8(15));
   __m128i const alpha = _mm_cmpgt_epi8(nibble, _mm_set1_epi8(9));
   __m128i const gap = _mm_set1_epi8((char)(digits[10] - '0' - 10));
   __m128i const bias = _mm_add_epi8(_mm_set1_epi8('0'), _mm_and_si128(alpha, gap));
   __m128i const result = _mm_add_epi8(nibble, bias);
#else
   uint8x8_t const bytes = vrev64_u8(vcreate_u8(value));
   uint8x8x2_t const pairs = vzip_u8(vshr_n_u8(bytes, 4), bytes);
   uint8x16_t const nibble = vandq_u8(vcombine_u8(pairs.val[0], pairs.val[1]), vdupq_n_u8(15));
   uint8x16_t const result = vqtbl1q_u8(vld1q_u8((unsigned char const *)digits), nibble);
#endif
   stbsp__copy_fixed(Out, &result, 16);
#if defined(_MSC_VER) && !defined(__clang__)
   _BitScanReverse64(&bit, value | 1);
   return Out + 15 - (bit >> 2);
#else
   return Out + (__builtin_clzll(value | 1) >> 2);
#endif
}
#endif

#undef STBSP__SCAN_INLINE
#undef STBSP__STOP_BITS
#endif

static stbsp__uint32 stbsp__strlen_limited(char const *s, stbsp__uint32 limit)
{
   char const *sn = s;
   while (limit && *sn)
   {
#ifndef STBSP__BYTE_SCAN
      if (((stbsp__uintptr)sn & 3) == 0)
      {
         sn = stbsp__scan_words(0, sn, limit, 0);
         break;
      }
#endif
      ++sn;
      --limit;
   }
   return (stbsp__uint32)(sn - s);
}

typedef struct
{
   STBSP_SPRINTFCB *callback;
   void *user;
   size_t total;
   char *start;
} StbspOutput;

static STBSP__NOINLINE char *stbsp__flush(StbspOutput *Out, char *end)
{
   int const len = (int)(end - Out->start);
   Out->total += len;
   Out->start = Out->callback(Out->start, Out->user, len);
   return Out->start;
}

// A nonempty run starts with 'left' zeros before the first separator.
// Preserve this position across buffers, including a separator at a chunk boundary.
static STBSP__NOINLINE char *stbsp__write_groups(StbspOutput *Output, char *Out, unsigned count, unsigned width, unsigned left, int bLast)
{
   do
   {
      unsigned const room = Output->callback ? (unsigned)(STB_SPRINTF_MIN - (int)(Out - Output->start)) : count;
      unsigned const amount = count < room ? count : room;
      unsigned n = amount;
      count -= n;
      if (width == 3 && n >= 4)
      {
         if (left == 4)
         {
            *Out = '0';
            ++Out;
            --left;
            --n;
         }
         Out = stbsp__fill_chars(Out, '0', n, (int)left);
         left = (left - n) & 3;
      }
      else
      {
         while (n)
         {
            *Out = left ? '0' : stbsp__comma;
            ++Out;
            left = left ? left - 1 : width;
            --n;
         }
      }
      if (Output->callback && room - amount <= (unsigned)bLast)
      {
         Out = stbsp__flush(Output, Out);
         if (!Out)
         {
            break;
         }
      }
   } while (count);
   return Out;
}

// Share the copy code for split fields and bounded output.
static STBSP__NOINLINE char *stbsp__copy_chunk(char *Out, char const *text, unsigned count)
{
   return stbsp__copy_bytes(Out, text, count);
}

// The last span may flush with one byte free. Interior spans of a number
// use every byte so the callback sees the field as one continuous string.
static STBSP__NOINLINE char *stbsp__write_chunks(StbspOutput *Output, char *Out, char const *text, stbsp__uint32 count, char pad, int bLast)
{
   while (count)
   {
      stbsp__uint32 const room = STB_SPRINTF_MIN - (int)(Out - Output->start);
      stbsp__uint32 const n = count < room ? count : room;
      if (text)
      {
         Out = stbsp__copy_chunk(Out, text, n);
         text += n;
      }
      else
      {
         Out = stbsp__fill_chars(Out, pad, n, -1);
      }
      count -= n;
      if (room - n <= (unsigned)bLast)
      {
         Out = stbsp__flush(Output, Out);
         if (!Out)
         {
            break;
         }
      }
   }
   return Out;
}

static STBSP__INLINE char *stbsp__write_padding(StbspOutput *Output, char *Out, char pad, int count, int bLast)
{
   if (count <= 0)
   {
      return Out;
   }
   if (Output->callback)
   {
      return stbsp__write_chunks(Output, Out, 0, count, pad, bLast);
   }
   return stbsp__fill_chars(Out, pad, count, -1);
}

static STBSP__INLINE char *stbsp__write_affix(StbspOutput *Output, char *Out, char const *affix)
{
   unsigned const count = (unsigned)affix[0];
   if (!count)
   {
      return Out;
   }
   if (Output->callback)
   {
      return stbsp__write_chunks(Output, Out, affix + 1, count, 0, 1);
   }
   stbsp__copy_tail(Out, affix + 1, count);
   return Out + count;
}

static char *stbsp__write_span(StbspOutput *Output, char *Out, char const *src, unsigned count, int bLast)
{
   if (Output->callback)
   {
      unsigned const room = STB_SPRINTF_MIN - (int)(Out - Output->start);
      if (count >= room || room - count <= (unsigned)bLast)
      {
         return stbsp__write_chunks(Output, Out, src, count, 0, bLast);
      }
   }
   return stbsp__copy_chunk(Out, src, count);
}

#ifndef STB_SPRINTF_NOWIDE
// Write a code point as 1 to 4 bytes of UTF-8 and return the count.
// A surrogate or a value above U+10FFFF becomes U+FFFD.
static STBSP__NOINLINE stbsp__uint32 stbsp__encode_utf8(char *Out, stbsp__uint32 c)
{
   stbsp__uint32 count, i;
   if (c < 0x80)
   {
      Out[0] = (char)c;
      return 1;
   }
   if (c > 0x10ffff || (c & 0xfffff800) == 0xd800)
   {
      c = 0xfffd;
   }
   count = c < 0x800 ? 2 : (c < 0x10000 ? 3 : 4);
   // Each trailing byte holds six bits. The first byte has a high bit set for each byte.
   STBSP__NO_UNROLL_LOOP_START
   for (i = count - 1; i; --i)
   {
      Out[i] = (char)(0x80 | (c & 63));
      c >>= 6;
   }
   Out[0] = (char)((0xf00 >> count) | c);
   return count;
}

// Convert whole characters to UTF-8 until 'room' bytes are used or the text ends.
// The text ends at 'end' and keeps any zeros, or with a null 'end' it ends at
// its terminator. 'unit' is the size of a code unit: 4 for UTF-32, 2 for UTF-16
// or 1 for plain bytes. Out needs space for three bytes more than 'room'.
// Returns the bytes written and leaves *Src at the first character not converted.
static STBSP__NOINLINE stbsp__uint32 stbsp__convert_wide(char *Out, char const **Src, char const *end, unsigned unit, stbsp__uint32 room)
{
   char const *src = *Src;
   stbsp__uint32 total = 0;
   while (total < room && src != end)
   {
      char const *next = src + unit;
      stbsp__uint32 c, count;
      if (unit == 4)
      {
         stbsp__copy_fixed(&c, src, 4);
      }
      else if (unit == 2)
      {
         unsigned short first, second;
         stbsp__copy_fixed(&first, src, 2);
         c = first;
         if ((c & 0xfc00) == 0xd800 && next != end)
         {
            // The terminator, at least, follows a leading surrogate in a string.
            stbsp__copy_fixed(&second, next, 2);
            if ((second & 0xfc00) == 0xdc00)
            {
               c = 0x10000 + ((c - 0xd800) << 10) + (second - 0xdc00u);
               next += 2;
            }
         }
      }
      else
      {
         c = (unsigned char)src[0];
      }
      if (!c && !end)
      {
         break;
      }
      count = stbsp__encode_utf8(Out + total, c);
      if (count > room - total)
      {
         break;
      }
      total += count;
      src = next;
   }
   *Src = src;
   return total;
}

// Convert wide text to UTF-8 and pad it to the field width. The bits of 'fl' from
// STBSP__WIDE_UNIT up hold the size of a code unit: 2 for UTF-16 or 4 for UTF-32.
// The precision limits the bytes of UTF-8 and never splits a character. A zero
// unit size selects a single character, with its code point in place of the
// precision. It is written even when it is zero. With STBSP__WIDE_SLICE, 'text'
// is the address of a wide slice.
#define STBSP__WIDE_UNIT 0x10000
#define STBSP__WIDE_SLICE 0x8000
static STBSP__NOINLINE char *stbsp__write_wide(StbspOutput *Output, char *Out, char const *text, stbsp__uint32 fl, int fw, int pr)
{
   char utf8[64];
   stbsp__uint32 const most = sizeof(utf8) - 3;
   unsigned unit = fl / STBSP__WIDE_UNIT;
   char const *end = 0;
   stbsp__uint32 total = 0;
   stbsp__uint32 count;
   if (!unit)
   {
      total = stbsp__encode_utf8(utf8, (stbsp__uint32)pr);
   }
   else
   {
      stbsp__uint32 const limit = pr < 0 ? ~0u : (stbsp__uint32)pr;
      char const *src;
      if (fl & STBSP__WIDE_SLICE)
      {
         stb_sprintf_wideslice const *const slice = (stb_sprintf_wideslice const *)(void const *)text;
         // A null pointer has no elements to step over.
         text = (char const *)slice->ptr;
         end = slice->count ? text + slice->count * unit : text;
      }
      else if (!text)
      {
         text = "(null)";
         unit = 1;
      }
      src = text;
      do
      {
         count = stbsp__convert_wide(utf8, &src, end, unit, limit - total < most ? limit - total : most);
         total += count;
      } while (count);
   }

   fw = (stbsp__uint32)fw > total ? fw - (int)total : 0;
   if (!(fl & STBSP__LEFTJUST))
   {
      Out = stbsp__write_padding(Output, Out, (fl & STBSP__LEADINGZERO) ? '0' : ' ', fw, 1);
      fw = 0;
   }
   // Convert a string again in batches. The same characters add up to the same total.
   while (Out && total)
   {
      count = total;
      if (unit)
      {
         count = stbsp__convert_wide(utf8, &text, end, unit, total < most ? total : most);
         if (!count)
         {
            break;
         }
      }
      Out = stbsp__write_span(Output, Out, utf8, count, count == total);
      total -= count;
   }
   if (Out)
   {
      Out = stbsp__write_padding(Output, Out, ' ', fw, 1);
   }
   return Out;
}
#endif

STBSP__PUBLICDEF int STB_SPRINTF_DECORATE(vsprintfcb)(STBSP_SPRINTFCB *callback, void *user, char * STBSP__RESTRICT buf, char const * STBSP__RESTRICT fmt, va_list va)
{
   // Index by the format byte minus space. '$' advances a level on each occurrence.
   static unsigned char const flags[] =
   {
      STBSP__LEADINGSPACE, 0, 0, STBSP__LEADING_0X, // space through #
      0, 0, 0, STBSP__TRIPLET_COMMA,               // $ through '
      0, 0, 0, STBSP__LEADINGPLUS,                 // ( through +
      0, STBSP__LEFTJUST, 0, 0                     // , through /
   };
   static char const hex[] = "0123456789abcdefxp";
   static char const hexu[] = "0123456789ABCDEFXP";
   char *bf = buf;
   char const *f = fmt;
   StbspOutput output = { callback, user, 0, buf };

   for (;;)
   {
      stbsp__int32 fw, pr, tz;
      char lead[8];
      char tail[8];
      stbsp__uint32 fl;
      char const *length;
      char const *h;
      stbsp__uint32 zero_run = 0;
      stbsp__uint32 zero_at = 0;
      int bGroupedZeros = 0;

      #define stbsp__emit(part) \
         do                     \
         {                      \
            bf = (part);        \
            if (!bf)            \
            {                   \
               goto done;       \
            }                   \
         } while (0)

      for (;;)
      {
         if (f[0] == 0)
         {
            goto endfmt;
         }
#ifndef STBSP__BYTE_SCAN
         if (f[0] != '%' && f[1] != '%' && stbsp__is_scan_aligned(f, bf, 4))
         {
            int const available = callback ? STB_SPRINTF_MIN - (int)(bf - output.start) : INT_MAX;
            char const *const next = stbsp__scan_words(bf, f, available, 1);
            bf += next - f;
            f = next;
            if (f[0] == 0)
            {
               goto endfmt;
            }
         }
#endif
         if (f[0] == '%')
         {
            break;
         }
         if (callback && bf != output.start && (int)(bf - output.start) >= STB_SPRINTF_MIN - 1)
         {
            stbsp__emit(stbsp__flush(&output, bf));
         }
         *bf = f[0];
         ++bf;
         ++f;
      }
      ++f;

      fw = 0;
      pr = -1;
      fl = 0;
      tz = 0;

      if (f[0] >= 'a')
      {
         goto read_length;
      }
      // Only '_' is a flag above '0'. Stop before the first width digit.
      do
      {
         unsigned const index = (unsigned)(f[0] - ' ');
         if (f[0] == '0')
         {
            fl |= STBSP__LEADINGZERO;
         }
         else if (f[0] == '_')
         {
            fl |= STBSP__METRIC_NOSPACE;
         }
         else if (index < sizeof(flags) && flags[index])
         {
            fl |= flags[index];
         }
         else if (f[0] == '$')
         {
            // Each '$' enables the next bit: SI, binary, then JEDEC.
            stbsp__uint32 const levels = fl & (STBSP__METRIC_SUFFIX | STBSP__METRIC_1024);
            fl |= STBSP__METRIC_SUFFIX | (levels << 1);
         }
         else
         {
            break;
         }
         ++f;
      } while (f[0] <= '0' || f[0] == '_');

      if (f[0] == '*')
      {
         fw = va_arg(va, int);
         if (fw < 0)
         {
            // The magnitude of INT_MIN exceeds the largest field width.
            fl |= STBSP__LEFTJUST;
            fw = fw == INT_MIN ? INT_MAX : -fw;
         }
         ++f;
      }
      else
      {
         f = stbsp__parse_number(f, &fw);
      }
      // get the precision
      if (f[0] == '.') {
         ++f;
         if (f[0] == '*') {
            pr = va_arg(va, int);
            pr = (pr < 0) ? -1 : pr;
            ++f;
         } else {
            f = stbsp__parse_number(f, &pr);
         }
      }

   read_length:
      // %n needs the exact pointer type even when several lengths have the same width.
      length = f;
      switch (f[0])
      {
      case 'h':
         fl |= STBSP__HALFWIDTH;
         f += 1 + (f[1] == 'h');
         break;
      case 'l':
         fl |= ((sizeof(long) == 8) ? STBSP__INTMAX : 0);
         ++f;
         if (f[0] == 'l')
         {
            fl |= STBSP__INTMAX;
            ++f;
         }
#ifndef STB_SPRINTF_NOWIDE
         else if (f[0] == 's' || f[0] == 'c' || f[0] == 'v')
         {
            goto wide_text;
         }
#endif
         break;
      case 'w':
         // "w8", "w16", "w32" and "w64" give the width of an integer in bits.
         if (f[1] == '8')
         {
            fl |= STBSP__HALFWIDTH;
            f += 2;
         }
         else if (f[1] == '6' && f[2] == '4')
         {
            fl |= STBSP__INTMAX;
            f += 3;
         }
         else if ((f[1] == '1' && f[2] == '6') || (f[1] == '3' && f[2] == '2'))
         {
            fl |= (f[1] == '1') ? STBSP__HALFWIDTH : 0;
            f += 3;
#ifndef STB_SPRINTF_NOWIDE
            // Before s, c or v, they name the encoding of wide text.
            if (f[0] == 's' || f[0] == 'c' || f[0] == 'v')
            {
               goto wide_text;
            }
#endif
         }
         break;
#ifndef STB_SPRINTF_NOWIDE
      wide_text:
         // %ls and %lc also arrive here. Wide text is written by its own function.
         if (f[0] == 'c')
         {
            // The code point of a single character takes the place of the precision.
            bf = stbsp__write_wide(&output, bf, 0, fl, fw, va_arg(va, int));
         }
         else
         {
            fl |= (length[0] == 'l' ? (stbsp__uint32)sizeof(wchar_t) : (length[1] == '1' ? 2u : 4u)) * STBSP__WIDE_UNIT;
            if (f[0] == 'v')
            {
               // The three wide slice types differ only in the type that 'ptr' points to.
               stb_sprintf_wideslice const slice = va_arg(va, stb_sprintf_wideslice);
               bf = stbsp__write_wide(&output, bf, (char const *)&slice, fl | STBSP__WIDE_SLICE, fw, pr);
            }
            else
            {
               bf = stbsp__write_wide(&output, bf, (char const *)va_arg(va, void *), fl, fw, pr);
            }
         }
         if (!bf)
         {
            goto done;
         }
         ++f;
         continue;
#endif
      case 'j':
         fl |= STBSP__INTMAX;
         ++f;
         break;
      case 'L':
         // A long double argument is read as a double.
         ++f;
         break;
      case 'z':
      case 't':
      {
         size_t const width = f[0] == 'z' ? sizeof(size_t) : sizeof(ptrdiff_t);
         fl |= (width == 8) ? STBSP__INTMAX : 0;
         ++f;
         break;
      }
      case 'I':
         if ((f[1] == '6') && (f[2] == '4')) {
            fl |= STBSP__INTMAX;
            f += 3;
         } else if ((f[1] == '3') && (f[2] == '2')) {
            f += 3;
         } else {
            fl |= ((sizeof(void *) == 8) ? STBSP__INTMAX : 0);
            ++f;
         }
         break;
      default:
         break;
      }

      // handle each replacement
      lead[0] = 0;
      tail[0] = 0;
      // Bit 5 is set in the lower-case conversions.
      h = (f[0] & 32) ? hex : hexu;
      switch (f[0]) {
         #define STBSP__NUMSZ 72 // 64 binary digits and seven separators
         char num[STBSP__NUMSZ];
         char *s;
         stbsp__uint32 l, n, cs;
         unsigned bits_per_digit, digits_per_group;
         stbsp__uint64 n64;
#ifndef STB_SPRINTF_NOFLOAT
         double fv;
         stbsp__int32 dp;
         char const *sn;
#endif

      case 'c':
         num[0] = (char)va_arg(va, int);
         if (fw <= 1 && !callback)
         {
            *bf = num[0];
            ++bf;
            break;
         }
         s = num;
         l = 1;
         goto text;

      case 'v':
      {
         // A slice gives its own length, so there is no scan and zero bytes are kept.
         stb_sprintf_stringslice const slice = va_arg(va, stb_sprintf_stringslice);
         s = (char *)slice.ptr;
         l = (stbsp__uint32)slice.count;
         if (l != slice.count)
         {
            l = ~0u;
         }
         if (pr >= 0 && l > (stbsp__uint32)pr)
         {
            l = (stbsp__uint32)pr;
         }
         goto text;
      }

      case 's':
         // get the string
         s = va_arg(va, char *);
         if (s == 0)
            s = (char *)"(null)";
         // get the length, limited to desired precision
         // always limit to ~0u chars since our counts are 32b
         l = stbsp__strlen_limited(s, (pr >= 0) ? (stbsp__uint32)pr : ~0u);
      text:
         // Text has no digit groups to separate.
         fl &= ~STBSP__TRIPLET_COMMA;
         pr = 0;
         cs = 0;
         goto scopy;

      case 'n':
      {
         size_t const count = output.total + (size_t)(bf - output.start);
         if (fl & STBSP__HALFWIDTH)
         {
            if (length[1] == 'h' || length[1] == '8')
            {
               *va_arg(va, signed char *) = (signed char)count;
            }
            else
            {
               *va_arg(va, short *) = (short)count;
            }
         }
         else if (length[0] == 'l' && length[1] == 'n')
         {
            *va_arg(va, long *) = (long)count;
         }
#ifdef INTMAX_MAX
         else if (length[0] == 'j')
         {
            *va_arg(va, intmax_t *) = count;
         }
#endif
         else if (length[0] == 't' || length[0] == 'z' || (length[0] == 'I' && length[1] == 'n'))
         {
            // ptrdiff_t is the signed counterpart of size_t on the supported ABIs.
            *va_arg(va, ptrdiff_t *) = (ptrdiff_t)count;
         }
         else if (fl & STBSP__INTMAX)
         {
            *va_arg(va, stbsp__int64 *) = count;
         }
         else
         {
            *va_arg(va, int *) = (int)count;
         }
         break;
      }

      case 'A':
      case 'a':
#ifndef STB_SPRINTF_NOFLOAT
         fv = va_arg(va, double);
         if (stbsp__real_to_parts(&n64, &dp, fv))
         {
            fl |= STBSP__NEGATIVE;
         }
         if (dp == 2047 - 1023)
         {
            goto doafloat;
         }

         s = num;
         stbsp__lead_sign(fl, lead);
         if (dp == -1023)
         {
            dp = n64 ? -1022 : 0;
         }
         else
         {
            n64 |= 1ULL << 52;
         }

         if (pr < 0)
         {
            // Count trailing zero nibbles in the fraction. Bit 52 stops the scan even for zero.
            pr = 13 - (int)stbsp__first_nonzero_lane(n64 | (1ULL << 52), 4);
         }
         else if (pr < 13)
         {
            // On a tie, round up only if the last retained hex digit is odd.
            stbsp__uint64 const unit = 1ULL << (52 - 4 * pr);
            stbsp__uint64 const half = unit >> 1;
            n64 += half - 1 + ((n64 & unit) != 0);
         }
         n64 <<= 8;

         lead[1 + lead[0]] = '0';
         lead[2 + lead[0]] = h[16];
         lead[0] += 2;
         *s++ = h[(n64 >> 60) & 15];
         n64 <<= 4;
         if (pr || (fl & STBSP__LEADING_0X))
         {
            *s++ = stbsp__period;
         }

         n = pr < 13 ? (unsigned)pr : 13;
         tz = pr - n;
         pr = 0;
         l = (stbsp__uint32)(s - num) + n;
#ifdef STBSP__HEX_BLOCK
         stbsp__hex_block(s, n64, h);
#else
         while (n)
         {
            *s = h[n64 >> 60];
            ++s;
            n64 <<= 4;
            --n;
         }
#endif
         stbsp__write_exponent(tail, h[17], dp, 1);
         s = num;
         cs = 1 + (3 << 24);
         goto scopy;
#endif
      case 'G':
      case 'g':
      case 'E':
      case 'e':
      case 'F':
      case 'f':
#ifdef STB_SPRINTF_NOFLOAT
         (void)va_arg(va, double);
         s = (char *)"No float";
         l = 8;
         goto text;
#else
         fv = va_arg(va, double);
      doafloat:
         {
            int const bGeneral = f[0] == 'g' || f[0] == 'G';
            int bScientific = f[0] == 'e' || f[0] == 'E';
            int precision;
            stbsp__uint32 bPoint;
            if (pr < 0)
            {
               pr = 6;
            }
            else if (bGeneral && !pr)
            {
               pr = 1;
            }
            if ((fl & STBSP__METRIC_SUFFIX) && !bScientific)
            {
               // %g keeps the original magnitude. An exponent takes the place of the suffix.
               fv = stbsp__write_metric(tail, fv, fl, bGeneral ? -1 : pr);
            }
            // %g counts significant digits, %e excludes its first digit, %f counts places.
            precision = bGeneral ? -pr : (bScientific ? -1 - pr : pr);
            if (stbsp__real_to_str(&sn, &l, num, &dp, fv, precision))
            {
               fl |= STBSP__NEGATIVE;
            }
            stbsp__lead_sign(fl, lead);
            if (dp == STBSP__SPECIAL)
            {
               tail[0] = 0;
               fl &= ~STBSP__LEADINGZERO;
               s = (char *)sn + ((f[0] & 32) ? 0 : l);
               cs = 0;
               pr = 0;
               goto scopy;
            }
            if (bGeneral)
            {
               // Select the notation from the rounded exponent and the requested precision.
               bScientific = dp <= -4 || dp > pr;
               if (!(fl & STBSP__LEADING_0X))
               {
                  while (l > 1 && sn[l - 1] == '0')
                  {
                     --l;
                  }
                  pr = (int)l;
               }
               if (bScientific)
               {
                  --pr;
               }
               else if (dp > 0)
               {
                  pr = pr > dp ? pr - dp : 0;
               }
            }
            if (bScientific)
            {
               if (l - 1 > (stbsp__uint32)pr)
               {
                  l = pr + 1;
               }
               tz = pr - (l - 1);
               s = (char *)sn;
               if (pr || (fl & STBSP__LEADING_0X))
               {
                  --s;
                  s[0] = s[1];
                  s[1] = stbsp__period;
                  ++l;
               }
               pr = 0;
               stbsp__write_exponent(tail, h[14], dp - 1, 2);
               cs = 1 + (3 << 24);
               goto scopy;
            }

            // Keep the fractional digits in place and make room on their left.
            bPoint = pr || (fl & STBSP__LEADING_0X);
            if (dp > 0)
            {
               n = l < (stbsp__uint32)dp ? l : (stbsp__uint32)dp;
               zero_at = n;
               zero_run = dp - n;
               if (fl & STBSP__TRIPLET_COMMA)
               {
                  bGroupedZeros = 1;
                  zero_at += (dp - 1) / 3 - zero_run / 3;
                  zero_run += zero_run / 3;
               }
               l -= n;
               s = (char *)sn - (zero_at - n) - (l && bPoint);
               if (zero_at != n)
               {
                  stbsp__group_digits(s, sn, n, (stbsp__uint32)dp, 3);
               }
               else if (s != sn)
               {
                  stbsp__uint32 j;
                  STBSP__NO_UNROLL_LOOP_START
                  for (j = 0; j < n; ++j)
                  {
                     s[j] = sn[j];
                  }
               }
            }
            else
            {
               s = (char *)sn - 1 - bPoint;
               s[0] = '0';
               zero_at = 1;
            }
            cs = zero_at + zero_run + (3 << 24);
            if (bPoint)
            {
               s[zero_at] = stbsp__period;
            }
            n = zero_at + bPoint;
            if (dp < 0)
            {
               // Leading fractional zeros consume places in %f, but are not significant in %g.
               zero_at = n;
               zero_run = (stbsp__uint32)-dp;
               if (!bGeneral)
               {
                  pr -= (stbsp__int32)zero_run;
               }
            }
            if (l > (stbsp__uint32)pr)
            {
               l = pr;
            }
            tz = pr - (stbsp__int32)l;
            pr = 0;
            l += n + zero_run;
         }
         goto scopy;
#endif

      case 'B':
      case 'b':
         bits_per_digit = 1;
         digits_per_group = 8;
         goto radixnum;
      case 'o':
         bits_per_digit = 3;
         digits_per_group = 3;
         goto radixnum;
      case 'p':
         // A pointer is written as %#x writes it.
         fl |= STBSP__LEADING_0X;
         // fall through
      case 'X':
      case 'x':
         bits_per_digit = 4;
         digits_per_group = 4;
      radixnum:
         if (f[0] == 'p')
         {
            n64 = (stbsp__uintptr)va_arg(va, void *);
            if (!n64)
            {
               // A null pointer is written as text, which a precision can shorten.
               s = (char *)"(nullptr)";
               l = (pr >= 0 && pr < 9) ? (stbsp__uint32)pr : 9;
               goto text;
            }
         }
         else if (fl & STBSP__INTMAX)
         {
            n64 = va_arg(va, stbsp__uint64);
         }
         else if (fl & STBSP__HALFWIDTH)
         {
            n64 = (stbsp__uint32)stbsp__narrow_int(va_arg(va, int), length, 0);
         }
         else
         {
            n64 = va_arg(va, stbsp__uint32);
         }

         if (fl & STBSP__LEADING_0X)
         {
            if (n64)
            {
               lead[0] = bits_per_digit == 3 ? 1 : 2;
               lead[1] = '0';
               lead[2] = bits_per_digit == 1 ? h[11] : h[16];
               // The leading zero of an octal number counts toward its precision.
               if (bits_per_digit == 3 && pr > 0)
               {
                  --pr;
               }
            }
            else if (bits_per_digit == 3 && !pr)
            {
               pr = 1;
            }
         }
         s = num + STBSP__NUMSZ;
#ifdef STBSP__HEX_BLOCK
         if (bits_per_digit == 4)
         {
            s = stbsp__hex_block(s - 16, n64, h);
         }
         else
#endif
         {
            stbsp__uint64 value = n64;
            stbsp__uint32 const mask = (1u << bits_per_digit) - 1;
            do
            {
               --s;
               *s = h[value & mask];
               value >>= bits_per_digit;
            } while (value);
         }
         goto integer_digits;

      case 'u':
         fl &= ~(STBSP__LEADINGPLUS | STBSP__LEADINGSPACE);
         // fall through
      case 'i':
      case 'd':
         if (f[0] == 'u' && !(fl & STBSP__HALFWIDTH))
         {
            n64 = (fl & STBSP__INTMAX) ? va_arg(va, stbsp__uint64) : va_arg(va, stbsp__uint32);
         }
         else
         {
            stbsp__int64 value;
            if (fl & STBSP__INTMAX)
            {
               value = va_arg(va, stbsp__int64);
            }
            else
            {
               int const arg = va_arg(va, int);
               value = (fl & STBSP__HALFWIDTH) ? stbsp__narrow_int(arg, length, f[0] != 'u') : arg;
            }
            // Unsigned subtraction also handles the most negative signed value.
            n64 = (stbsp__uint64)value;
            if (value < 0)
            {
               n64 = 0ULL - n64;
               fl |= STBSP__NEGATIVE;
            }
         }

#ifndef STB_SPRINTF_NOFLOAT
         if (fl & STBSP__METRIC_SUFFIX)
         {
            if (n64 < stbsp__metric_divisor(fl))
            {
               pr = 0;
            }
            else if (pr < 0)
            {
               pr = 1;
            }
            // A metric integer uses the float formatter but has no alternate form.
            fl &= ~STBSP__LEADING_0X;
            fv = (double)n64;
            goto doafloat;
         }
#endif

         stbsp__lead_sign(fl, lead);
         s = stbsp__write_decimal(num + STBSP__NUMSZ, n64);
         digits_per_group = 3;
      integer_digits:
         l = (stbsp__uint32)((num + STBSP__NUMSZ) - s);
         if ((fl & STBSP__TRIPLET_COMMA) && l > digits_per_group)
         {
            // Binary needs up to 64 digits and seven separators. Write the groups
            // from the front so each digit is read before its slot is reused.
            l = (stbsp__uint32)(stbsp__group_digits(num, s, l, l, digits_per_group) - num);
            s = num;
         }
         if (pr < 0)
         {
            pr = 0;
         }
         else
         {
            fl &= ~STBSP__LEADINGZERO;
            if (!pr && !n64)
            {
               l = 0;
            }
         }
         cs = l + (digits_per_group << 24);

      scopy:
         if ((fw | pr | lead[0]) == 0)
         {
            goto copy_value;
         }
         // Precision covers digits only. The complete field can exceed INT_MAX.
         pr = (stbsp__uint32)pr > l ? pr - (stbsp__int32)l : 0;
         n = l + pr + lead[0] + tail[0] + tz;
         fw = (stbsp__uint32)fw > n ? fw - (stbsp__int32)n : 0;

         if (!(fl & STBSP__LEFTJUST))
         {
            if (fl & STBSP__LEADINGZERO)
            {
               pr = fw > pr ? fw : pr;
               fw = 0;
            }
            else
            {
               stbsp__emit(stbsp__write_padding(&output, bf, ' ', fw, 1));
               fw = 0;
            }
         }

         stbsp__emit(stbsp__write_affix(&output, bf, lead));

         if (pr > 0 && (fl & STBSP__TRIPLET_COMMA))
         {
            // The leftmost position is always a digit, even when a separator is due.
            unsigned const width = cs >> 24;
            unsigned const left = 1 + (pr - 1 + (cs & 0xffffff)) % (width + 1);
            stbsp__emit(stbsp__write_groups(&output, bf, pr, width, left, 1));
         }
         else
         {
            stbsp__emit(stbsp__write_padding(&output, bf, '0', pr, 1));
         }

      copy_value:
         // A contiguous field with nothing following it needs only one copy.
         if (!callback && !(fw | zero_run | tz | tail[0]))
         {
            bf = stbsp__copy_bytes(bf, s, l);
            break;
         }
         if (zero_run)
         {
            stbsp__emit(stbsp__write_span(&output, bf, s, zero_at, 0));
            s += zero_at;
            l -= zero_at + zero_run;
            if (bGroupedZeros)
            {
               stbsp__emit(stbsp__write_groups(&output, bf, zero_run, 3, zero_run & 3, l == 0));
            }
            else
            {
               stbsp__emit(stbsp__write_padding(&output, bf, '0', zero_run, l == 0));
            }
         }
         stbsp__emit(stbsp__write_span(&output, bf, s, l, 1));
         stbsp__emit(stbsp__write_padding(&output, bf, '0', tz, 1));
         stbsp__emit(stbsp__write_affix(&output, bf, tail));
         stbsp__emit(stbsp__write_padding(&output, bf, ' ', fw, 1));
         break;

      case 0:
         goto endfmt;
      default: // Unrecognized conversions, including %%.
         fw = 0;
         num[0] = f[0];
         s = num;
         l = 1;
         goto text;
      }
      ++f;
   }
endfmt:
   if (!callback)
   {
      *bf = 0;
      output.total = (size_t)(bf - buf);
   }
   else if (bf != output.start)
   {
      stbsp__flush(&output, bf);
   }
done:
   return output.total > INT_MAX ? -1 : (int)output.total;
}

// cleanup
#undef STBSP__INLINE
#undef STBSP__NOINLINE
#undef STBSP__HEX_BLOCK
#undef STBSP__NUMSZ
#undef STBSP__WIDE_UNIT
#undef STBSP__WIDE_SLICE
#undef STBSP__NO_UNROLL_LOOP_START
#undef stbsp__emit

// ============================================================================
//   wrapper functions

STBSP__PUBLICDEF int STB_SPRINTF_DECORATE(sprintf)(char * STBSP__RESTRICT buf, char const * STBSP__RESTRICT fmt, ...)
{
   int result;
   va_list va;
   va_start(va, fmt);
   result = STB_SPRINTF_DECORATE(vsprintf)(buf, fmt, va);
   va_end(va);
   return result;
}

typedef struct stbsp__context
{
   char *buf;
   size_t remaining;
   char tmp[STB_SPRINTF_MIN];
} stbsp__context;

static char *stbsp__clamp_buffer(stbsp__context *c)
{
   // A chunk can borrow the NUL slot, but a count-only call has no storage.
   size_t const required = STB_SPRINTF_MIN > 1 ? STB_SPRINTF_MIN - 1 : 1;
   return c->remaining >= required ? c->buf : c->tmp;
}

static char *stbsp__clamp_callback(const char *buf, void *user, int len)
{
   stbsp__context *c = (stbsp__context *)user;
   size_t const copied = (size_t)len < c->remaining ? (size_t)len : c->remaining;
   if (copied)
   {
      char *const dest = c->buf;
      if (buf != dest)
      {
         stbsp__copy_chunk(dest, buf, (stbsp__uint32)copied);
      }
      c->buf = dest + copied;
      c->remaining -= copied;
   }
   return stbsp__clamp_buffer(c);
}

STBSP__PUBLICDEF int STB_SPRINTF_DECORATE(vsnprintf)(char * STBSP__RESTRICT buf, size_t count, char const * STBSP__RESTRICT fmt, va_list va)
{
   stbsp__context c;
   int result;

   c.buf = buf;
   c.remaining = count ? count - 1 : 0;
   result = STB_SPRINTF_DECORATE(vsprintfcb)(stbsp__clamp_callback, &c, stbsp__clamp_buffer(&c), fmt, va);
   if (count)
   {
      *c.buf = 0;
   }
   return result;
}

STBSP__PUBLICDEF int STB_SPRINTF_DECORATE(snprintf)(char * STBSP__RESTRICT buf, size_t count, char const * STBSP__RESTRICT fmt, ...)
{
   int result;
   va_list va;
   va_start(va, fmt);

   result = STB_SPRINTF_DECORATE(vsnprintf)(buf, count, fmt, va);
   va_end(va);

   return result;
}

STBSP__PUBLICDEF int STB_SPRINTF_DECORATE(vsprintf)(char * STBSP__RESTRICT buf, char const * STBSP__RESTRICT fmt, va_list va)
{
   return STB_SPRINTF_DECORATE(vsprintfcb)(0, 0, buf, fmt, va);
}

// =======================================================================
//   low level float utility functions

#ifndef STB_SPRINTF_NOFLOAT

static stbsp__int32 stbsp__real_to_parts(stbsp__uint64 *OutFraction, int *OutExponent, double value)
{
   stbsp__uint64 bits;
   stbsp__copy_fixed(&bits, &value, sizeof(bits));
   *OutFraction = bits & ((1ULL << 52) - 1);
   *OutExponent = (int)((bits >> 52) & 2047) - 1023;
   return (int)(bits >> 63);
}

// Unrounded scaling: https://research.swtch.com/fp (Russ Cox).
static stbsp__uint64 const stbsp__powten[] =
{
   1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000,
   10000000000ULL, 100000000000ULL, 1000000000000ULL, 10000000000000ULL,
   100000000000000ULL, 1000000000000000ULL, 10000000000000000ULL,
   100000000000000000ULL, 1000000000000000000ULL, 10000000000000000000ULL
};

// Normalize 10^p to [2^127, 2^128). Each row stores the high and low words
// of the nearest integer at p = 19*k, plus corrections for offsets r = 0..18.
// Bit 63 records rounding down. At bit 3*r, two bits correct the high word
// independently of the low product; the third corrects the low word after
// adding the rounding bit. The reconstructed multiplier rounds up.
static stbsp__uint64 const stbsp__powers[][3] =
{
   { 0x818995ce7aa0e1b2ULL, 0x7343efebd1940994ULL, 0x016c36896d361208ULL }, // 10^-323
   { 0x8c71dcd9ba0b4925ULL, 0x9ff0c08b7f1d0b15ULL, 0x0049249229b69948ULL }, // 10^-304
   { 0x9845418c345644d6ULL, 0x830a13896b78aaaaULL, 0x010d265201840248ULL }, // 10^-285
   { 0xa5178fff668ae0b6ULL, 0x626e974dbe39a873ULL, 0x012cb65b2d92cb20ULL }, // 10^-266
   { 0xb2fe3f0b8599ef07ULL, 0x861fa7e6dcb4aa15ULL, 0x8001001001000208ULL }, // 10^-247
   { 0xc21094364dfb5636ULL, 0x985915fc12f542e5ULL, 0x0125b00b0db65b08ULL }, // 10^-228
   { 0xd267caa862a12d66ULL, 0xd072df63c324fd7cULL, 0x016db2cb4cb6db68ULL }, // 10^-209
   { 0xe41f3d6a7377eecaULL, 0x20caba5f1d9e4a94ULL, 0x0124824924904920ULL }, // 10^-190
   { 0xf7549530e188c128ULL, 0xd12bee59e68ef47dULL, 0x012d92db6d96d120ULL }, // 10^-171
   { 0x8613fd0145877585ULL, 0xbd06742ce95f5f37ULL, 0x006d241a5104db68ULL }, // 10^-152
   { 0x915e2486ef32cd60ULL, 0x0ace1474dc1d122fULL, 0x0024b24924924920ULL }, // 10^-133
   { 0x9d9ba7832936edc0ULL, 0xd54b944b84aa4c0eULL, 0x016cb6db6a269b68ULL }, // 10^-114
   { 0xaae103b5fcd2a881ULL, 0xd652bdc29f26a11aULL, 0x0111944b6d249248ULL }, // 10^-95
   { 0xb94470938fa89bceULL, 0xf808e40e8d5b3e6aULL, 0x0165b6db6d36eb68ULL }, // 10^-76
   { 0xc8de047564d20a8bULL, 0xf245825a5a445275ULL, 0x806d24d86ca65248ULL }, // 10^-57
   { 0xd9c7dced53c72255ULL, 0x96e7bd358c904a21ULL, 0x810120804c140000ULL }, // 10^-38
   { 0xec1e4a7db69561a5ULL, 0x2b31e9e3d06c32e5ULL, 0x8000040000041040ULL }, // 10^-19
   { 0x8000000000000000ULL, 0x0000000000000000ULL, 0x0000000000000000ULL }, // 10^0
   { 0x8ac7230489e80000ULL, 0x0000000000000000ULL, 0x0000000000000000ULL }, // 10^19
   { 0x96769950b50d88f4ULL, 0x1314448000000000ULL, 0x0100000000000000ULL }, // 10^38
   { 0xa321f2d7226895c7ULL, 0xaff72d52192b6a0dULL, 0x800914924d24d288ULL }, // 10^57
   { 0xb0de65388cc8ada8ULL, 0x3b25a55f43294bccULL, 0x012586c924804100ULL }, // 10^76
   { 0xbfc2ef456ae276e8ULL, 0x9e3fedd8c321a67fULL, 0x016d94496db68220ULL }, // 10^95
   { 0xcfe87f7cef46ff16ULL, 0xe612641865679a64ULL, 0x016932d96d269a28ULL }, // 10^114
   { 0xe16a1dc9d8545e94ULL, 0xf4296dd6fef3d67bULL, 0x0005b01b49a6d268ULL }, // 10^133
   { 0xf46518c2ef5b8cd1ULL, 0x7eb258665fc25d69ULL, 0x804830d345000000ULL }, // 10^152
   { 0x847c9b5d7c2e09b7ULL, 0x69956135febada11ULL, 0x8069a65369b4db48ULL }, // 10^171
   { 0x8fa475791a569d10ULL, 0xf96e017d694487bdULL, 0x01b6dacb61375b68ULL }, // 10^190
   { 0x9bbcc7a142b17ccbULL, 0x88a66076400bb692ULL, 0x014912936d309848ULL }, // 10^209
   { 0xa8d9d1535ce3b396ULL, 0x7f1839a741a14d0dULL, 0x8048b2ca05021808ULL }, // 10^228
   { 0xb7118682dbb66a77ULL, 0x3fbc8c33221dc2a2ULL, 0x010112c92492c968ULL }, // 10^247
   { 0xc67bb4597ce2ce48ULL, 0xb143c6053edcd0d5ULL, 0x8061208a48041000ULL }, // 10^266
   { 0xd732290fbacaf133ULL, 0xa97c177947ad4095ULL, 0x800d925a48844248ULL }, // 10^285
   { 0xe950df20247c83fdULL, 0x47c6b82ef32a2069ULL, 0x816494002c108000ULL }, // 10^304
   { 0xfcf62c1dee382c42ULL, 0x46729e03dd9ed7b5ULL, 0x800000c800100800ULL }, // 10^323
};

static stbsp__uint64 stbsp__mul128(stbsp__uint64 a, stbsp__uint64 b, stbsp__uint64 *OutHigh)
{
#if defined(__SIZEOF_INT128__)
   __uint128_t const product = (__uint128_t)a * b;
   *OutHigh = (stbsp__uint64)(product >> 64);
   return (stbsp__uint64)product;
#elif defined(_MSC_VER) && (defined(_M_ARM64) || defined(_M_ARM64EC))
   *OutHigh = __umulh(a, b);
   return a * b;
#elif defined(_MSC_VER) && defined(_M_X64)
   return _umul128(a, b, OutHigh);
#else
   stbsp__uint64 const ll = (stbsp__uint64)(stbsp__uint32)a * (stbsp__uint32)b;
   stbsp__uint64 const lh = (stbsp__uint32)a * (b >> 32);
   stbsp__uint64 const hl = (a >> 32) * (stbsp__uint32)b;
   stbsp__uint64 const hh = (a >> 32) * (b >> 32);
   stbsp__uint64 const middle = (ll >> 32) + (stbsp__uint32)lh + (stbsp__uint32)hl;
   *OutHigh = hh + (lh >> 32) + (hl >> 32) + (middle >> 32);
   return (middle << 32) | (stbsp__uint32)ll;
#endif
}

// Both fixed-point logarithms give exact floors over the binary64 exponent range.
static int stbsp__floor_q20(int value)
{
   return (int)(((stbsp__uint32)value ^ 0x80000000u) >> 20) - 2048;
}

static int stbsp__log2_pow10(int power)
{
   return stbsp__floor_q20(3483294 * power);
}

// With 10^power = N * 2^(binade+1), 1/2 <= N < 1, project x*N onto a
// 64-bit grid. Preserve which side of each half-step it lies on, including ties.
static stbsp__uint64 stbsp__scale_decimal(stbsp__uint64 x, int power, int binade, stbsp__uint64 half)
{
   stbsp__uint64 high, middle;
   if ((unsigned)power <= 19)
   {
      stbsp__uint64 const exact = stbsp__powten[power] << (63 - binade);
      middle = stbsp__mul128(x, exact, &high);
      return high | (middle != 0);
   }
   else
   {
      // Powers -307..341 fit in 35 blocks. Doubling 10^r keeps shift in [1,61].
      unsigned short const index = (unsigned short)(power + 323);
      stbsp__uint64 const *block = stbsp__powers[index / 19];
      int const r = index % 19;
      int const shift = 1 + binade - stbsp__log2_pow10(power - r);
      stbsp__uint64 const scale = stbsp__powten[r] << 1;
      stbsp__uint64 const correction = block[2] >> (3 * r);
      stbsp__uint64 top;
      stbsp__uint64 const rem = stbsp__mul128(block[0], scale, &top);
      stbsp__uint64 const factor = ((top << (64 - shift)) | (rem >> shift)) + (correction & 3);
      stbsp__uint64 const mask = half - 1;
      middle = stbsp__mul128(x, factor, &high);

      // The low word can advance high by at most one. Only a half-step or
      // the position immediately below it needs the rest of the product.
      if ((high & mask) == 0 || (high & mask) == mask)
      {
         stbsp__uint64 bottom, add;
         stbsp__uint64 const tail = stbsp__mul128(block[1], scale, &bottom);
         stbsp__uint64 const lower = (bottom << (64 - shift)) | (tail >> shift);
         stbsp__uint64 const adjustment = (block[2] >> 63) + ((correction >> 2) & 1);
         stbsp__uint64 const low = (rem << (64 - shift)) + lower + adjustment;
         stbsp__mul128(x, low, &add);
         middle += add;
         high += (middle < add);
         // At an exact tie the multiplier's rounding error fits below middle.
         high |= (middle != 0);
      }
      return high;
   }
}

static stbsp__int32 stbsp__real_to_str(char const **OutStart, stbsp__uint32 *OutLen, char *Out, int *OutDecimalPos, double value, int precision)
{
   stbsp__uint64 x, half, scaled, whole, distance;
   int exponent, power, binade, shift;
   int const bNegative = stbsp__real_to_parts(&x, &exponent, value);
   int const digits = precision < 0 && precision > -18 ? -precision : 18;
   char *const end = Out + STBSP__DIGIT_SPACE;
   if (exponent == 1024)
   {
      *OutStart = x ? "nanNAN" : "infINF";
      *OutDecimalPos = STBSP__SPECIAL;
      *OutLen = 3;
      return bNegative;
   }

   // Normalize the magnitude to x * 2^(exponent-63), including subnormals.
   x <<= 11;
   if (exponent == -1023)
   {
      if (!x)
      {
         goto zero;
      }
      exponent = -1022;
      while (!(x >> 63))
      {
         x <<= 1;
         --exponent;
      }
   }
   else
   {
      x |= 1ULL << 63;
   }

   // The leading binary bit gives a lower bound on the decimal decade.
   // For %f, stop at the requested place even if that leaves no whole digits.
   power = digits - 1 - stbsp__floor_q20(315653 * exponent);
   if (precision >= 0 && precision < power)
   {
      power = precision;
   }
   binade = stbsp__log2_pow10(power);
   shift = 61 - exponent - binade;
   if (shift > 63)
   {
      goto zero;
   }

   // One unit of value * 10^power spans two half-steps. Shift in two
   // stages because the unit itself can be 2^64 for small fixed values.
   half = 1ULL << shift;
   scaled = stbsp__scale_decimal(x, power, binade, half);
   whole = (scaled >> shift) >> 1;
   if (whole >= stbsp__powten[digits])
   {
      // Crossing a decade requires rounding the original position to tens.
      // Rounding twice would turn 14.75 into 20 at one significant digit.
      whole /= 10;
      half *= 10;
      --power;
   }
   distance = scaled - 2 * (whole * half);
   if (distance > half || (distance == half && (whole & 1)))
   {
      ++whole;
   }
   if (!whole)
   {
      goto zero;
   }

   *OutStart = stbsp__write_decimal(end, whole);
   *OutLen = (stbsp__uint32)(end - *OutStart);
   *OutDecimalPos = (int)*OutLen - power;
   return bNegative;

zero:
   end[-1] = '0';
   *OutStart = end - 1;
   *OutLen = 1;
   *OutDecimalPos = 1;
   return bNegative;
}

#undef STBSP__SPECIAL
#undef STBSP__DIGIT_SPACE

#endif // STB_SPRINTF_NOFLOAT

// clean up
#undef STBSP__WORD_BYTES
#undef stbsp__copy_fixed
#undef stbsp__uint32
#undef stbsp__int32
#undef stbsp__uint64
#undef stbsp__int64
#undef STBSP__BYTE_SCAN

#endif // STB_SPRINTF_IMPLEMENTATION

#ifdef STB_SPRINTF_STDIO_IMPLEMENTATION
#include <stdio.h>

static char *stbsp__write_stdout(char const *buf, void *user, int len)
{
   size_t const count = (size_t)len;
   if (fwrite(buf, 1, count, stdout) != count)
   {
      // vsprintfcb counts the chunk even when its callback stops early.
      *(int *)user = 1;
      return 0;
   }
   return (char *)buf;
}

STBSP__PUBLICDEF int STB_SPRINTF_DECORATE(printf)(char const * STBSP__RESTRICT fmt, ...)
{
   char buf[STB_SPRINTF_MIN];
   int bFailed = 0;
   int result;
   va_list va;
   va_start(va, fmt);
   result = STB_SPRINTF_DECORATE(vsprintfcb)(stbsp__write_stdout, &bFailed, buf, fmt, va);
   va_end(va);
   return bFailed ? -1 : result;
}
#endif // STB_SPRINTF_STDIO_IMPLEMENTATION

/*
------------------------------------------------------------------------------
This software is available under 2 licenses -- choose whichever you prefer.
------------------------------------------------------------------------------
ALTERNATIVE A - MIT License
Copyright (c) 2017 Sean Barrett
Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so, subject to the following conditions:
The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.
THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
------------------------------------------------------------------------------
ALTERNATIVE B - Public Domain (www.unlicense.org)
This is free and unencumbered software released into the public domain.
Anyone is free to copy, modify, publish, use, compile, sell, or distribute this
software, either in source code form or as a compiled binary, for any purpose,
commercial or non-commercial, and by any means.
In jurisdictions that recognize copyright laws, the author or authors of this
software dedicate any and all copyright interest in the software to the public
domain. We make this dedication for the benefit of the public at large and to
the detriment of our heirs and successors. We intend this dedication to be an
overt act of relinquishment in perpetuity of all present and future rights to
this software under copyright law.
THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN
ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
------------------------------------------------------------------------------
*/
