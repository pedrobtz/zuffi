/* The tests' oracle (design §8): the fixture's functions compiled into
   zuffi's own object, hidden, and called directly as this leg's compiler
   calls them. Values reach them as text or raw bytes, parsed here with the
   C library, never through zuffi's conversions; results go back the same
   way. The tests compare these results with the same functions called
   through libffi in zuffi_fixture.so. Test-only: nothing in R/ calls them. */
#include "zuffi.h"

#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if !defined(_WIN32)
#include <dlfcn.h>
#endif

#include "fixture/zuffi_fixture.c"

/* The plain declarations ffi_cdef() reads (helper-fixture.R) redeclare
   every fixture function: this compiler refuses any that is not the same
   function. */
#if defined(__SIZEOF_INT128__)
#include "fixture/zuffi_fixture_cdef.h"
#endif

static const char *text_of(SEXP x, int i) {
  if (TYPEOF(x) != STRSXP || XLENGTH(x) <= i || STRING_ELT(x, i) == NA_STRING)
    Rf_error("expected a string");
  return CHAR(STRING_ELT(x, i));
}

static long long parse_signed(const char *s) {
  char *end;
  errno = 0;
  long long v = strtoll(s, &end, 10);
  if (errno || *end || end == s)
    Rf_error("not a signed 64-bit integer: %s", s);
  return v;
}

static unsigned long long parse_unsigned(const char *s) {
  char *end;
  errno = 0;
  if (s[0] == '-')
    Rf_error("not an unsigned integer: %s", s);
  unsigned long long v = strtoull(s, &end, 10);
  if (errno || *end || end == s)
    Rf_error("not an unsigned 64-bit integer: %s", s);
  return v;
}

/* fx_<id>_xor(a, b) for the integer type `id`, a and b as decimal text,
   the result as decimal text. The test only passes values in range. */
SEXP zuffi_test_xor(SEXP id_, SEXP a_, SEXP b_) {
  const char *id = text_of(id_, 0), *as = text_of(a_, 0), *bs = text_of(b_, 0);
  char out[64];
#define FX_CASE(id_name, type)                                                 \
  if (strcmp(id, #id_name) == 0) {                                             \
    type a, b, r;                                                              \
    if ((type)-1 < (type)0) {                                                  \
      a = (type)parse_signed(as);                                              \
      b = (type)parse_signed(bs);                                              \
      r = fx_##id_name##_xor(a, b);                                            \
      snprintf(out, sizeof out, "%lld", (long long)r);                         \
    } else {                                                                   \
      a = (type)parse_unsigned(as);                                            \
      b = (type)parse_unsigned(bs);                                            \
      r = fx_##id_name##_xor(a, b);                                            \
      snprintf(out, sizeof out, "%llu", (unsigned long long)r);                \
    }                                                                          \
    return Rf_mkString(out);                                                   \
  }
  FX_INTEGER_TYPES(FX_CASE)
#undef FX_CASE
  Rf_error("unknown fixture type %s", id);
  return R_NilValue;
}

#if defined(__SIZEOF_INT128__)
/* 128-bit values as their two 64-bit words in hexadecimal, high first. */
static fx_uint128 parse128(const char *s) {
  unsigned long long hi, lo;
  if (sscanf(s, "%16llx%16llx", &hi, &lo) != 2 || strlen(s) != 32)
    Rf_error("not 32 hexadecimal digits: %s", s);
  return ((fx_uint128)hi << 64) | lo;
}
#endif

SEXP zuffi_test_xor128(SEXP is_signed_, SEXP a_, SEXP b_) {
#if defined(__SIZEOF_INT128__)
  fx_uint128 a = parse128(text_of(a_, 0)), b = parse128(text_of(b_, 0)), r;
  if (Rf_asLogical(is_signed_))
    r = (fx_uint128)fx_int128_xor((fx_int128)a, (fx_int128)b);
  else
    r = fx_uint128_xor(a, b);
  char out[40];
  snprintf(out, sizeof out, "%016llx%016llx", (unsigned long long)(r >> 64),
           (unsigned long long)(r & UINT64_MAX));
  return Rf_mkString(out);
#else
  (void)is_signed_; (void)a_; (void)b_;
  Rf_error("no __int128 in this compiler");
  return R_NilValue;
#endif
}

/* fx_float_mix() and fx_double_mix() on R doubles, which C receives
   unchanged; the result as an R double, which holds it exactly. */
SEXP zuffi_test_mix(SEXP is_float_, SEXP a_, SEXP b_) {
  double a = Rf_asReal(a_), b = Rf_asReal(b_);
  if (Rf_asLogical(is_float_))
    return Rf_ScalarReal((double)fx_float_mix((float)a, (float)b));
  return Rf_ScalarReal(fx_double_mix(a, b));
}

SEXP zuffi_test_bool_xor(SEXP a_, SEXP b_) {
  const char *a = text_of(a_, 0), *b = text_of(b_, 0);
  return Rf_mkString(fx_bool_xor(a[0] == 'T', b[0] == 'T') ? "TRUE" : "FALSE");
}

SEXP zuffi_test_bool_not(SEXP a_) {
  return Rf_mkString(fx_bool_not(text_of(a_, 0)[0] == 'T') ? "TRUE" : "FALSE");
}

/* fx_hash() over the bytes of a raw vector, NUL-terminated here. */
SEXP zuffi_test_hash(SEXP bytes) {
  if (TYPEOF(bytes) != RAWSXP)
    Rf_error("expected a raw vector");
  size_t n = (size_t)XLENGTH(bytes);
  char *s = R_alloc(n + 1, 1);
  memcpy(s, RAW(bytes), n);
  s[n] = 0;
  char out[16];
  snprintf(out, sizeof out, "%" PRIu32, fx_hash(s));
  return Rf_mkString(out);
}

/* fx_string(which) as its bytes, or NULL. */
SEXP zuffi_test_string(SEXP which) {
  const char *s = fx_string(Rf_asInteger(which));
  if (!s)
    return R_NilValue;
  size_t n = strlen(s);
  SEXP out = PROTECT(Rf_allocVector(RAWSXP, (R_xlen_t)n));
  memcpy(RAW(out), s, n);
  UNPROTECT(1);
  return out;
}

/* The __CET__ libffi's C and its x86-64 assembly were built with: they
   size the static trampolines from it on both sides, so they must agree
   (#68). NULL where src/ffi/unix64.S records nothing (not x86-64 ELF). */
#if ZUFFI_HAVE_LIBFFI && defined(__x86_64__) && defined(__ELF__)
extern const int zuffi_asm_cet;
#endif

SEXP zuffi_test_cet(void) {
#if ZUFFI_HAVE_LIBFFI && defined(__x86_64__) && defined(__ELF__)
  SEXP out = PROTECT(Rf_allocVector(INTSXP, 2));
#ifdef __CET__
  INTEGER(out)[0] = __CET__;
#else
  INTEGER(out)[0] = 0;
#endif
  INTEGER(out)[1] = zuffi_asm_cet;
  UNPROTECT(1);
  return out;
#else
  return R_NilValue;
#endif
}

/* The build-time layout table: name, size, alignment, signedness. */
SEXP zuffi_test_layout(void) {
  const char *names[] = {"name", "size", "align", "signed", ""};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  SEXP nm = PROTECT(Rf_allocVector(STRSXP, fx_layout_n));
  SEXP sz = PROTECT(Rf_allocVector(INTSXP, fx_layout_n));
  SEXP al = PROTECT(Rf_allocVector(INTSXP, fx_layout_n));
  SEXP sg = PROTECT(Rf_allocVector(LGLSXP, fx_layout_n));
  for (int i = 0; i < fx_layout_n; i++) {
    SET_STRING_ELT(nm, i, Rf_mkChar(fx_layout[i].name));
    INTEGER(sz)[i] = (int)fx_layout[i].size;
    INTEGER(al)[i] = (int)fx_layout[i].align;
    LOGICAL(sg)[i] = fx_layout[i].is_signed;
  }
  SET_VECTOR_ELT(out, 0, nm);
  SET_VECTOR_ELT(out, 1, sz);
  SET_VECTOR_ELT(out, 2, al);
  SET_VECTOR_ELT(out, 3, sg);
  UNPROTECT(5);
  return out;
}

/* Member offsets as the compiler computed them: type, member, offset. */
SEXP zuffi_test_offsets(void) {
  const char *names[] = {"type", "member", "offset", ""};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  SEXP ty = PROTECT(Rf_allocVector(STRSXP, fx_offsets_n));
  SEXP mb = PROTECT(Rf_allocVector(STRSXP, fx_offsets_n));
  SEXP of = PROTECT(Rf_allocVector(INTSXP, fx_offsets_n));
  for (int i = 0; i < fx_offsets_n; i++) {
    SET_STRING_ELT(ty, i, Rf_mkChar(fx_offsets[i].type));
    SET_STRING_ELT(mb, i, Rf_mkChar(fx_offsets[i].member));
    INTEGER(of)[i] = (int)fx_offsets[i].offset;
  }
  SET_VECTOR_ELT(out, 0, ty);
  SET_VECTOR_ELT(out, 1, mb);
  SET_VECTOR_ELT(out, 2, of);
  UNPROTECT(4);
  return out;
}

/* The address of an R vector's data, as a double (exact below 2^53), for
   comparison with the address the fixture saw. */
SEXP zuffi_test_addr(SEXP x) {
  const void *p = NULL;
  switch (TYPEOF(x)) {
  case REALSXP: p = REAL_RO(x); break;
  case INTSXP: p = INTEGER_RO(x); break;
  case LGLSXP: p = LOGICAL_RO(x); break;
  case RAWSXP: p = RAW_RO(x); break;
  default: Rf_error("not a vector R passes by address");
  }
  return Rf_ScalarReal((double)(uintptr_t)p);
}

/* What fx_fill_int(), fx_fill_double() and fx_fill_bytes() write, called
   directly: integers as doubles, bytes as a raw vector. */
SEXP zuffi_test_fill(SEXP kind_, SEXP n_) {
  int n = Rf_asInteger(n_);
  const char *kind = text_of(kind_, 0);
  if (n < 0 || n > 1000000)
    Rf_error("bad length");
  if (strcmp(kind, "int") == 0) {
    int *b = (int *)R_alloc((size_t)(n ? n : 1), sizeof(int));
    fx_fill_int(b, n);
    SEXP out = PROTECT(Rf_allocVector(REALSXP, n));
    for (int i = 0; i < n; i++)
      REAL(out)[i] = (double)b[i];
    UNPROTECT(1);
    return out;
  }
  if (strcmp(kind, "double") == 0) {
    SEXP out = PROTECT(Rf_allocVector(REALSXP, n));
    double *b = (double *)R_alloc((size_t)(n ? n : 1), sizeof(double));
    fx_fill_double(b, n);
    for (int i = 0; i < n; i++)
      REAL(out)[i] = b[i];
    UNPROTECT(1);
    return out;
  }
#if defined(__SIZEOF_INT128__)
  /* fx_fill_int128() and fx_fill_uint128() with no NA: the bytes they
     write, 16 per element */
  if (strcmp(kind, "int128") == 0 || strcmp(kind, "uint128") == 0) {
    SEXP out = PROTECT(Rf_allocVector(RAWSXP, (R_xlen_t)n * 16));
    fx_uint128 *b = (fx_uint128 *)R_alloc((size_t)(n ? n : 1), sizeof(fx_uint128));
    if (kind[0] == 'i')
      fx_fill_int128((fx_int128 *)b, n, 0);
    else
      fx_fill_uint128(b, n, 0);
    if (n)
      memcpy(RAW(out), b, (size_t)n * 16);
    UNPROTECT(1);
    return out;
  }
#endif
  SEXP out = PROTECT(Rf_allocVector(RAWSXP, n));
  unsigned char *b = (unsigned char *)R_alloc((size_t)(n ? n : 1), 1);
  fx_fill_bytes(b, (size_t)n);
  if (n)
    memcpy(RAW(out), b, (size_t)n);
  UNPROTECT(1);
  return out;
}

/* fx_pt_sum() and fx_padded_sum() on values given as doubles. */
SEXP zuffi_test_structs(SEXP which_, SEXP v_) {
  const char *which = text_of(which_, 0);
  double *v = REAL(v_);
  if (strcmp(which, "pt") == 0) {
    fx_pt p = {(int)v[0], (int)v[1]};
    return Rf_ScalarReal((double)fx_pt_sum(p));
  }
  fx_padded p;
  memset(&p, 0, sizeof p);
  p.c = (char)v[0];
  p.d = v[1];
  p.s = (short)v[2];
  return Rf_ScalarReal(fx_padded_sum(p));
}

#include "fixture/zuffi_abi_oracle.c"

/* Fault injection for test-callback.R: closures cannot be allocated while
   the flag is set, as on a system that refuses executable memory. */
extern int zuffi_closure_fail_flag;
SEXP zuffi_test_closure_fail(SEXP flag) {
  int old = zuffi_closure_fail_flag;
  zuffi_closure_fail_flag = Rf_asLogical(flag) == TRUE;
  return Rf_ScalarLogical(old);
}

/* Whether the system loader has the library at `path` (UTF-8) loaded,
   asked without loading it: the OS's view of a close (test-uniffi-load.R). */
SEXP zuffi_test_mapped(SEXP path) {
  const char *p = Rf_translateCharUTF8(STRING_ELT(path, 0));
#if defined(_WIN32)
  int n = MultiByteToWideChar(CP_UTF8, 0, p, -1, NULL, 0);
  if (n <= 0)
    Rf_error("not a UTF-8 path");
  wchar_t *w = (wchar_t *)R_alloc((size_t)n, sizeof(wchar_t));
  MultiByteToWideChar(CP_UTF8, 0, p, -1, w, n);
  for (wchar_t *c = w; *c; c++)
    if (*c == L'/')
      *c = L'\\';
  HMODULE h = NULL;
  return Rf_ScalarLogical(GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, w, &h) != 0);
#else
  void *h = dlopen(p, RTLD_LAZY | RTLD_NOLOAD);
  if (h)
    dlclose(h);
  return Rf_ScalarLogical(h != NULL);
#endif
}
