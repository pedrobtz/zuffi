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

#include "fixture/zuffi_fixture.c"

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
