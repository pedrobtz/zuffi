/* The test fixture (design §8): plain C with no R, built at install time
   into its own shared object, zuffi_fixture.so (.dll on Windows), which the
   tests open with ffi_dlopen() and call through libffi. The same source is
   compiled into zuffi's own shared object as well (src/zuffi_test.c), where
   .Call entry points call each function directly, as the leg's compiler
   calls it: that direct call is the oracle the libffi call is compared
   with. In zuffi's object the functions are hidden; only the fixture's own
   object exports them. */
#ifndef ZUFFI_FIXTURE_H
#define ZUFFI_FIXTURE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(ZUFFI_FIXTURE_LIB) && defined(_WIN32)
#define FX_API __declspec(dllexport)
#elif defined(ZUFFI_FIXTURE_LIB)
#define FX_API __attribute__((visibility("default")))
#else
#define FX_API
#endif

/* Every integer type of design §6, by an identifier: the fixture's
   fx_<id>_xor(a, b) returns a ^ b in that type. */
#define FX_INTEGER_TYPES(X)                                                    \
  X(int8_t, int8_t)                                                            \
  X(int16_t, int16_t)                                                          \
  X(int32_t, int32_t)                                                          \
  X(int64_t, int64_t)                                                          \
  X(uint8_t, uint8_t)                                                          \
  X(uint16_t, uint16_t)                                                        \
  X(uint32_t, uint32_t)                                                        \
  X(uint64_t, uint64_t)                                                        \
  X(char, char)                                                                \
  X(schar, signed char)                                                        \
  X(uchar, unsigned char)                                                      \
  X(short, short)                                                              \
  X(ushort, unsigned short)                                                    \
  X(int, int)                                                                  \
  X(uint, unsigned int)                                                        \
  X(long, long)                                                                \
  X(ulong, unsigned long)                                                      \
  X(llong, long long)                                                          \
  X(ullong, unsigned long long)                                                \
  X(size_t, size_t)                                                            \
  X(ptrdiff_t, ptrdiff_t)                                                      \
  X(intptr_t, intptr_t)                                                        \
  X(uintptr_t, uintptr_t)

#define FX_DECLARE_XOR(id, type) FX_API type fx_##id##_xor(type a, type b);
FX_INTEGER_TYPES(FX_DECLARE_XOR)
#undef FX_DECLARE_XOR

#if defined(__SIZEOF_INT128__)
__extension__ typedef __int128 fx_int128;
__extension__ typedef unsigned __int128 fx_uint128;
FX_API fx_int128 fx_int128_xor(fx_int128 a, fx_int128 b);
FX_API fx_uint128 fx_uint128_xor(fx_uint128 a, fx_uint128 b);
#endif

FX_API int fx_call_count(void);
FX_API float fx_float_mix(float a, float b);
FX_API double fx_double_mix(double a, double b);
FX_API bool fx_bool_xor(bool a, bool b);
FX_API bool fx_bool_not(bool a);
FX_API double fx_twice(double x);
FX_API void fx_remember(int x);
FX_API int fx_remembered(void);
FX_API int fx_sum3(int a, int b, int c);
FX_API const char *fx_string(int which);
FX_API uint32_t fx_hash(const char *s);
FX_API const char *fx_format(const char *fmt, ...);
FX_API int fx_set_errno(int value);
#if defined(_WIN32)
FX_API int fx_set_last_error(unsigned int value);
#endif

/* The build-time layout table (design §8): sizeof and alignment of each
   type as this leg's compiler lays it out. Stage 3 adds the fixture's
   structs, with their member offsets. */
typedef struct {
  const char *name;
  size_t size;
  size_t align;
  int is_signed;
} fx_layout_row;
extern const fx_layout_row fx_layout[];
extern const int fx_layout_n;

#endif
