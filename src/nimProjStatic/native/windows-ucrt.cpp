// Functions of ucrt that a MinGW toolchain adds itself or declares another way. GCC 11.1, which
// comes with Nim, takes the first two from msvcrt.dll: a second C runtime in the program, whose
// `swprintf` has no count argument.

// The options that Zig's __local_stdio_scanf_options and __local_stdio_printf_options hold.
// GCC 11.1 has neither function.
#define _CRT_INTERNAL_LOCAL_SCANF_OPTIONS _CRT_INTERNAL_SCANF_LEGACY_WIDE_SPECIFIERS
#define _CRT_INTERNAL_LOCAL_PRINTF_OPTIONS \
  (_CRT_INTERNAL_PRINTF_LEGACY_WIDE_SPECIFIERS | _CRT_INTERNAL_PRINTF_STANDARD_ROUNDING)
// Zig searches libc/include/any-windows-any, so ../../mingw is its copy of mingw-w64.
#include <../../mingw/stdio/ucrt_sscanf.c>
#include <../../mingw/stdio/ucrt_swprintf.c>

// GCC 11.1 links ucrt's own two, which return a 64-bit `long double`; libc++ is compiled for
// one of 80 bits, returned through a pointer. These have the range and precision of a `double`.
#include <stdlib.h>
long double strtold(const char* __restrict__ text, char** __restrict__ end) {
  return strtod(text, end);
}
long double wcstold(const wchar_t* __restrict__ text, wchar_t** __restrict__ end) {
  return wcstod(text, end);
}
