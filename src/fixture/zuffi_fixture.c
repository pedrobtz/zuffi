/* The test fixture; see zuffi_fixture.h. No R, no stdio and no exit: R CMD
   check reads this object's symbols as it reads zuffi's. */
#include "zuffi_fixture.h"

#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#if defined(_WIN32)
#include <windows.h>
#endif

/* Counts calls to every function but itself, so a test can see that a
   refused call never reached the library. */
static int fx_calls = 0;
FX_API int fx_call_count(void) { return fx_calls; }

#define FX_DEFINE_XOR(id, type)                                                \
  FX_API type fx_##id##_xor(type a, type b) {                                  \
    fx_calls++;                                                                \
    return (type)(a ^ b);                                                      \
  }
FX_INTEGER_TYPES(FX_DEFINE_XOR)
#undef FX_DEFINE_XOR

#if defined(__SIZEOF_INT128__)
FX_API fx_int128 fx_int128_xor(fx_int128 a, fx_int128 b) {
  fx_calls++;
  return a ^ b;
}
FX_API fx_uint128 fx_uint128_xor(fx_uint128 a, fx_uint128 b) {
  fx_calls++;
  return a ^ b;
}
#endif

FX_API float fx_float_mix(float a, float b) {
  fx_calls++;
  return a * 2.0f + b;
}

FX_API double fx_double_mix(double a, double b) {
  fx_calls++;
  return a * 2.0 + b;
}

FX_API bool fx_bool_xor(bool a, bool b) {
  fx_calls++;
  return a != b;
}

FX_API bool fx_bool_not(bool a) {
  fx_calls++;
  return !a;
}

FX_API double fx_twice(double x) {
  fx_calls++;
  return 2.0 * x;
}

static int fx_last = 0;
FX_API void fx_remember(int x) {
  fx_calls++;
  fx_last = x;
}
FX_API int fx_remembered(void) { return fx_last; }

FX_API int fx_sum3(int a, int b, int c) {
  fx_calls++;
  return a + b + c;
}

/* Strings with known bytes: ASCII, UTF-8 with 2-, 3- and 4-byte
   characters, the empty string, bytes that are not UTF-8, and NULL. */
static const char *const fx_strings[] = {
    "zuffi", "h\xc3\xa9llo \xe2\x82\xac \xf0\x9d\x84\x9e", "", "\xff\xfe" "abc",
    "\xc3\x28", NULL};

FX_API const char *fx_string(int which) {
  fx_calls++;
  if (which < 0 || which >= (int)(sizeof fx_strings / sizeof fx_strings[0]))
    return NULL;
  return fx_strings[which];
}

/* FNV-1a over the bytes before the terminating NUL. */
FX_API uint32_t fx_hash(const char *s) {
  fx_calls++;
  uint32_t h = 2166136261u;
  for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
    h ^= *p;
    h *= 16777619u;
  }
  return h;
}

/* snprintf's formatting of the variadic arguments, into a static buffer. */
FX_API const char *fx_format(const char *fmt, ...) {
  static char buf[512];
  va_list ap;
  fx_calls++;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof buf, fmt, ap);
  va_end(ap);
  return buf;
}

FX_API int fx_set_errno(int value) {
  fx_calls++;
  errno = value;
  return -1;
}

#if defined(_WIN32)
FX_API int fx_set_last_error(unsigned int value) {
  fx_calls++;
  SetLastError((DWORD)value);
  return 0;
}
#endif

#define FX_ALIGN(type) _Alignof(type)
#define FX_SIGNED(type) ((type)-1 < (type)0)
#define FX_ROW(id, type) {#type, sizeof(type), FX_ALIGN(type), FX_SIGNED(type)},
const fx_layout_row fx_layout[] = {
    FX_INTEGER_TYPES(FX_ROW)
    {"float", sizeof(float), FX_ALIGN(float), 1},
    {"double", sizeof(double), FX_ALIGN(double), 1},
    {"long double", sizeof(long double), FX_ALIGN(long double), 1},
    {"bool", sizeof(bool), FX_ALIGN(bool), 0},
    {"const char *", sizeof(const char *), FX_ALIGN(const char *), 0},
};
#undef FX_ROW
const int fx_layout_n = (int)(sizeof fx_layout / sizeof fx_layout[0]);
