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

/* Structs for the layout table (design §8): padding, nesting, arrays,
   packed, #pragma pack, aligned and unions. test-layout.R declares the same
   types to zuffi and compares its layout with the compiler's. */
typedef struct { int x, y; } fx_pt;
typedef struct { char c; double d; short s; } fx_padded;
typedef struct { char c; fx_padded p; int a[3]; } fx_nested;
typedef struct __attribute__((packed)) { char c; int i; double d; } fx_packed;
#pragma pack(push, 2)
typedef struct { char c; int i; double d; } fx_pack2;
#pragma pack(pop)
typedef struct __attribute__((aligned(16))) { int x; } fx_aligned;
typedef struct { char c; fx_aligned a; char d; } fx_has_aligned;
typedef union { char c; double d; int a[3]; } fx_union;
typedef struct { short s; fx_union u; char tail; } fx_with_union;
typedef struct { bool b; long double ld; char *p; const char *s; } fx_misc;
typedef struct { uint8_t bytes[7]; } fx_bytes7;
typedef struct { fx_pt pts[3]; long long n; } fx_pt_array;

#include "zuffi_abi.h"

/* Pointers, buffers and structs (test-buffers.R, test-pointers.R). */
FX_API uintptr_t fx_addr(const void *p);
FX_API double fx_sum_double(const double *x, size_t n);
FX_API double fx_sum_int(const int *x, size_t n);
FX_API int64_t fx_sum_int64(const int64_t *x, size_t n);
FX_API size_t fx_sum_bytes(const uint8_t *x, size_t n);
FX_API void fx_fill_int(int *out, int n);
FX_API void fx_fill_double(double *out, int n);
FX_API size_t fx_fill_bytes(void *out, size_t n);
FX_API void fx_scale(double *x, size_t n, double k);
FX_API int fx_pt_sum(fx_pt p);
FX_API fx_pt fx_pt_make(int x, int y);
FX_API int fx_pt_sum_ptr(const fx_pt *p);
FX_API void fx_pt_move(fx_pt *p, int dx, int dy);
FX_API double fx_padded_sum(fx_padded p);
FX_API double fx_union_d(fx_union u);
FX_API int fx_packed_i(fx_packed p);
FX_API int fx_misc_bool(fx_misc m);
FX_API int fx_pt_array_sum(const fx_pt_array *a);
FX_API char *fx_bytes(int which);

/* Ownership (test-ownership.R): the allocation counter is the oracle. */
FX_API void *fx_alloc(size_t n);
FX_API void fx_free(void *p);
FX_API int fx_live(void);
FX_API int fx_freed(void);
typedef struct fx_obj fx_obj; /* opaque */
FX_API fx_obj *fx_obj_new(int v);
FX_API int fx_obj_value(const fx_obj *o);
FX_API void fx_obj_free(fx_obj *o);
FX_API fx_obj *fx_obj_new_fill(int v, int *out, int n);
FX_API int fx_two_args(void *a, void *b);
FX_API void fx_mark_path(const char *path);
FX_API void fx_free_marked(void *p);

/* The build-time layout table (design §8): sizeof and alignment of each
   type and struct as this leg's compiler lays it out, and the offset of
   each struct member. */
typedef struct {
  const char *name;
  size_t size;
  size_t align;
  int is_signed;
} fx_layout_row;
extern const fx_layout_row fx_layout[];
extern const int fx_layout_n;

typedef struct {
  const char *type;
  const char *member;
  size_t offset;
} fx_offset_row;
extern const fx_offset_row fx_offsets[];
extern const int fx_offsets_n;

#endif
