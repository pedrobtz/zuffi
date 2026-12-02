/* Declarations and the call path for scalars (design §4.1, §6, D5).

   A declaration is a list:
     [0] a raw vector holding struct decl, which holds the prepared cif
     [1] the library handle (keeps it reachable, D11)
     [2] the function's name
     [3] NULL, or why the function cannot be called (D12)
     [4] for a variadic function, an environment caching one prepared cif
         per tuple of variadic types (§4.1)
     [5] the argument names, for messages
   Raw vectors, not malloc'd memory, so there is no finaliser to outlive the
   shared object; R never moves an object, so pointers into the raw vector
   stay valid for its life. A copy made by serialisation has a stale handle
   (NULL), which the call checks first, and a stale self pointer.

   A call converts every argument before anything native runs, into memory
   R_alloc gives (freed by R even when a conversion raises an error), and
   raises a classed error for any value it cannot convert exactly. */
#include "zuffi.h"

#include <R_ext/Riconv.h>
#include <Rversion.h>

#include <errno.h>
#include <float.h>
#include <limits.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#if defined(_WIN32)
#include <windows.h>
#endif

#if ZUFFI_HAVE_LIBFFI
#include <ffi.h>
#endif

void *zuffi_symbol(void *handle, const char *name);

#define T(name, kind, type, sgn, va) {name, kind, (int)sizeof(type), sgn, va}
#define S(type) ((type)-1 < (type)0)
const zuffi_type zuffi_types[] = {
    {"void", ZK_VOID, 0, 0, 0},
    T("bool", ZK_BOOL, bool, 0, 0),
    T("char", ZK_INT, char, S(char), 0),
    T("signed char", ZK_INT, signed char, 1, 0),
    T("unsigned char", ZK_INT, unsigned char, 0, 0),
    T("short", ZK_INT, short, 1, 0),
    T("unsigned short", ZK_INT, unsigned short, 0, 0),
    T("int", ZK_INT, int, 1, 1),
    T("unsigned int", ZK_WIDE, unsigned int, 0, 1),
    T("long", ZK_WIDE, long, 1, 1),
    T("unsigned long", ZK_WIDE, unsigned long, 0, 1),
    T("long long", ZK_WIDE, long long, 1, 1),
    T("unsigned long long", ZK_WIDE, unsigned long long, 0, 1),
    T("int8_t", ZK_INT, int8_t, 1, 0),
    T("int16_t", ZK_INT, int16_t, 1, 0),
    T("int32_t", ZK_INT, int32_t, 1, 1),
    T("int64_t", ZK_WIDE, int64_t, 1, 1),
    T("uint8_t", ZK_INT, uint8_t, 0, 0),
    T("uint16_t", ZK_INT, uint16_t, 0, 0),
    T("uint32_t", ZK_WIDE, uint32_t, 0, 1),
    T("uint64_t", ZK_WIDE, uint64_t, 0, 1),
    T("size_t", ZK_WIDE, size_t, 0, 1),
    T("ptrdiff_t", ZK_WIDE, ptrdiff_t, 1, 1),
    T("intptr_t", ZK_WIDE, intptr_t, 1, 1),
    T("uintptr_t", ZK_WIDE, uintptr_t, 0, 1),
    {"__int128", ZK_INT128, 16, 1, 1},
    {"unsigned __int128", ZK_INT128, 16, 0, 1},
    T("float", ZK_FLOAT, float, 1, 0),
    T("double", ZK_DOUBLE, double, 1, 1),
    T("long double", ZK_LDOUBLE, long double, 1, 0),
    T("const char *", ZK_STRING, const char *, 0, 1),
};
#undef T
#undef S
const int zuffi_ntypes = (int)(sizeof zuffi_types / sizeof zuffi_types[0]);

int zuffi_type_code(const char *name) {
  for (int i = 0; i < zuffi_ntypes; i++)
    if (strcmp(zuffi_types[i].name, name) == 0)
      return i;
  return -1;
}

/* The type table for R: name, kind, size, signedness, variadic use. */
SEXP zuffi_type_table(void) {
  const char *names[] = {"name", "kind", "size", "signed", "varargs", ""};
  static const char *kinds[] = {"void",   "int",  "wide",   "int128", "float",
                                "double", "bool", "string", "long double"};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  SEXP nm = PROTECT(Rf_allocVector(STRSXP, zuffi_ntypes));
  SEXP kd = PROTECT(Rf_allocVector(STRSXP, zuffi_ntypes));
  SEXP sz = PROTECT(Rf_allocVector(INTSXP, zuffi_ntypes));
  SEXP sg = PROTECT(Rf_allocVector(LGLSXP, zuffi_ntypes));
  SEXP va = PROTECT(Rf_allocVector(LGLSXP, zuffi_ntypes));
  for (int i = 0; i < zuffi_ntypes; i++) {
    SET_STRING_ELT(nm, i, Rf_mkChar(zuffi_types[i].name));
    SET_STRING_ELT(kd, i, Rf_mkChar(kinds[zuffi_types[i].kind]));
    INTEGER(sz)[i] = zuffi_types[i].size;
    LOGICAL(sg)[i] = zuffi_types[i].is_signed;
    LOGICAL(va)[i] = zuffi_types[i].varargs;
  }
  SET_VECTOR_ELT(out, 0, nm);
  SET_VECTOR_ELT(out, 1, kd);
  SET_VECTOR_ELT(out, 2, sz);
  SET_VECTOR_ELT(out, 3, sg);
  SET_VECTOR_ELT(out, 4, va);
  UNPROTECT(6);
  return out;
}

/* errno and GetLastError() as the last call that asked for them left them
   (§4.6). */
static int saved_errno = 0;
#if defined(_WIN32)
static double saved_last_error = 0;
#endif

SEXP zuffi_errno(void) { return Rf_ScalarInteger(saved_errno); }

SEXP zuffi_last_error(void) {
#if defined(_WIN32)
  return Rf_ScalarReal(saved_last_error);
#else
  return Rf_ScalarReal(NA_REAL);
#endif
}

/* ---------------------------------------------------------------------- */
/* Values                                                                  */

/* One argument or result, large enough for every scalar type. */
typedef union {
  int8_t i8;
  int16_t i16;
  int32_t i32;
  int64_t i64;
  uint8_t u8;
  uint16_t u16;
  uint32_t u32;
  uint64_t u64;
  float f;
  double d;
  bool b;
  const char *s;
  void *p;
  uint64_t w[2]; /* 128-bit values, low word first */
#if ZUFFI_HAVE_LIBFFI
  ffi_arg ret;
  ffi_sarg sret;
#endif
  long double ld; /* alignment only */
} zvalue;

/* Where a value goes or comes from, for messages. */
typedef struct {
  const char *fun;
  int index;        /* 1-based; 0 for the result */
  const char *arg;  /* the argument's name, or NULL */
} zwhere;

static const char *where_text(const zwhere *w, char *buf, size_t n) {
  if (w->index == 0)
    snprintf(buf, n, "the result of `%s()`", w->fun);
  else if (w->arg && w->arg[0])
    snprintf(buf, n, "argument %d (`%s`) of `%s()`", w->index, w->arg, w->fun);
  else
    snprintf(buf, n, "argument %d of `%s()`", w->index, w->fun);
  return buf;
}

#define WHERE(w) where_text(w, wbuf, sizeof wbuf)

/* The range of an integer type, as signed or unsigned 64-bit bounds. */
static void int_range(const zuffi_type *t, int64_t *smin, int64_t *smax,
                      uint64_t *umax) {
  int bits = 8 * t->size;
  if (t->is_signed) {
    *smax = bits >= 64 ? INT64_MAX : (int64_t)((UINT64_C(1) << (bits - 1)) - 1);
    *smin = -*smax - 1;
    *umax = (uint64_t)*smax;
  } else {
    *umax = bits >= 64 ? UINT64_MAX : (UINT64_C(1) << bits) - 1;
    *smin = 0;
    *smax = *umax > (uint64_t)INT64_MAX ? INT64_MAX : (int64_t)*umax;
  }
}

static void store_int(zvalue *v, const zuffi_type *t, int neg, uint64_t mag) {
  /* mag is the magnitude; the range was checked. Two's complement. */
  uint64_t bits = neg ? (uint64_t)0 - mag : mag;
  switch (t->size) {
  case 1: if (t->is_signed) v->i8 = (int8_t)(int64_t)bits; else v->u8 = (uint8_t)bits; break;
  case 2: if (t->is_signed) v->i16 = (int16_t)(int64_t)bits; else v->u16 = (uint16_t)bits; break;
  case 4: if (t->is_signed) v->i32 = (int32_t)(int64_t)bits; else v->u32 = (uint32_t)bits; break;
  default: v->u64 = bits; break;
  }
}

static int is_zuint(SEXP x, const char **type) {
  static const char *classes[] = {"zu_int64", "zu_uint64", "zu_int128", "zu_uint128"};
  if (!Rf_isObject(x))
    return 0;
  for (int i = 0; i < 4; i++)
    if (Rf_inherits(x, classes[i])) {
      *type = classes[i] + 3;
      return 1;
    }
  return 0;
}

/* A zuint scalar as sign and 128-bit magnitude, through the representation
   zuint documents (?zuint::zu_storage): 64-bit types are doubles holding
   the integer's bits, 128-bit ones complex numbers whose real part is the
   low word and imaginary part the high word. NA is one bit pattern. */
static void zuint_value(SEXP x, const char *zt, const zwhere *w, int *neg,
                        uint64_t *hi, uint64_t *lo) {
  char wbuf[256];
  int wide = zt[strlen(zt) - 3] == '1'; /* int128, uint128 */
  int is_signed = zt[0] == 'i';
  if ((wide && TYPEOF(x) != CPLXSXP) || (!wide && TYPEOF(x) != REALSXP))
    zuffi_abort("type", "%s: a zuint %s whose payload is not the documented one",
                WHERE(w), zt);
  uint64_t h = 0, l = 0;
  if (wide) {
    Rcomplex c = COMPLEX(x)[0];
    memcpy(&l, &c.r, 8);
    memcpy(&h, &c.i, 8);
  } else {
    double d = REAL(x)[0];
    memcpy(&l, &d, 8);
    h = (is_signed && (l >> 63)) ? UINT64_MAX : 0;
  }
  int na;
  if (wide)
    na = is_signed ? (h == (UINT64_C(1) << 63) && l == 0) : (h == UINT64_MAX && l == UINT64_MAX);
  else
    na = is_signed ? (l == (UINT64_C(1) << 63)) : (l == UINT64_MAX);
  if (na)
    zuffi_abort("type", "%s is NA, which C cannot represent", WHERE(w));
  *neg = is_signed && (h >> 63);
  if (*neg) { /* magnitude of a negative two's complement value */
    l = ~l + 1;
    h = ~h + (l == 0);
  }
  *hi = h;
  *lo = l;
}

static void check_scalar(SEXP x, const zwhere *w) {
  char wbuf[256];
  if (XLENGTH(x) != 1)
    zuffi_abort("type", "%s must have length 1, not %lld", WHERE(w),
                (long long)XLENGTH(x));
}

static const char *r_type(SEXP x) {
  if (Rf_isObject(x)) {
    SEXP cls = Rf_getAttrib(x, R_ClassSymbol);
    if (TYPEOF(cls) == STRSXP && XLENGTH(cls) > 0)
      return CHAR(STRING_ELT(cls, 0));
  }
  return Rf_type2char(TYPEOF(x));
}

/* A UTF-8 check: overlong forms, surrogates and values past U+10FFFF are
   invalid, as in R's validUTF8(). */
static int valid_utf8(const unsigned char *s) {
  while (*s) {
    unsigned c = *s;
    int n;
    unsigned min;
    if (c < 0x80) { s++; continue; }
    else if ((c & 0xE0) == 0xC0) { n = 1; min = 0x80; c &= 0x1F; }
    else if ((c & 0xF0) == 0xE0) { n = 2; min = 0x800; c &= 0x0F; }
    else if ((c & 0xF8) == 0xF0) { n = 3; min = 0x10000; c &= 0x07; }
    else return 0;
    s++;
    for (int i = 0; i < n; i++, s++) {
      if ((*s & 0xC0) != 0x80) return 0;
      c = (c << 6) | (*s & 0x3F);
    }
    if (c < min || c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF)) return 0;
  }
  return 1;
}

/* A string's text as UTF-8, exactly: UTF-8 and ASCII as they are, Latin-1
   translated, native text through iconv from the session's encoding, which
   fails rather than substituting (R's own translation writes "<xx>" for a
   byte it cannot convert). Bytes-encoded strings have no text. */
static const char *utf8_of(SEXP c, const zwhere *w) {
  char wbuf[256];
  cetype_t ce = Rf_getCharCE(c);
  const char *s = CHAR(c);
  if (ce == CE_BYTES)
    zuffi_abort("encoding", "%s is marked \"bytes\"; give it as UTF-8 text", WHERE(w));
  if (ce == CE_UTF8)
    return s;
  if (ce == CE_LATIN1)
    return Rf_translateCharUTF8(c);
  int ascii = 1;
  for (const unsigned char *p = (const unsigned char *)s; *p; p++)
    if (*p >= 0x80) {
      ascii = 0;
      break;
    }
  if (ascii)
    return s;
  void *cd = Riconv_open("UTF-8", "");
  if (cd == (void *)-1)
    zuffi_abort("encoding", "%s: cannot convert the session's encoding to UTF-8", WHERE(w));
  size_t inleft = strlen(s), outleft = 4 * inleft + 1;
  char *out = R_alloc(outleft, 1), *op = out;
  const char *ip = s;
  size_t r = Riconv(cd, &ip, &inleft, &op, &outleft);
  Riconv_close(cd);
  if (r == (size_t)-1 || inleft != 0)
    zuffi_abort("encoding", "%s is not valid text in the session's encoding", WHERE(w));
  *op = 0;
  return out;
}

/* R to C, exactly or with an error (§6). */
static void to_c(SEXP x, const zuffi_type *t, zvalue *v, const zwhere *w) {
  char wbuf[256];
  const char *zt = NULL;
  int64_t smin, smax;
  uint64_t umax;
  switch (t->kind) {
  case ZK_INT: {
    if (TYPEOF(x) != INTSXP || Rf_isObject(x))
      zuffi_abort("type", "%s must be an integer for C `%s`, not %s", WHERE(w),
                  t->name, r_type(x));
    check_scalar(x, w);
    int i = INTEGER(x)[0];
    if (i == NA_INTEGER)
      zuffi_abort("type", "%s is NA, which C `%s` cannot represent", WHERE(w), t->name);
    int_range(t, &smin, &smax, &umax);
    if ((int64_t)i < smin || (int64_t)i > smax)
      zuffi_abort("range", "%s is %d, outside the range of C `%s`", WHERE(w), i, t->name);
    store_int(v, t, i < 0, i < 0 ? (uint64_t)(-(int64_t)i) : (uint64_t)i);
    return;
  }
  case ZK_WIDE:
  case ZK_INT128: {
    int neg = 0;
    uint64_t hi = 0, lo = 0;
    if (is_zuint(x, &zt)) {
      check_scalar(x, w);
      zuint_value(x, zt, w, &neg, &hi, &lo);
    } else if (t->kind == ZK_INT128) {
      zuffi_abort("type", "%s must be a zuint integer for C `%s`, not %s", WHERE(w),
                  t->name, r_type(x));
    } else if (TYPEOF(x) == INTSXP && !Rf_isObject(x)) {
      check_scalar(x, w);
      int i = INTEGER(x)[0];
      if (i == NA_INTEGER)
        zuffi_abort("type", "%s is NA, which C `%s` cannot represent", WHERE(w), t->name);
      neg = i < 0;
      lo = neg ? (uint64_t)(-(int64_t)i) : (uint64_t)i;
    } else if (TYPEOF(x) == REALSXP && !Rf_isObject(x)) {
      check_scalar(x, w);
      double d = REAL(x)[0];
      if (ISNAN(d))
        zuffi_abort("type", "%s is NA or NaN, which C `%s` cannot represent", WHERE(w),
                    t->name);
      if (!isfinite(d) || d != trunc(d) || fabs(d) >= 18446744073709551616.0)
        zuffi_abort("range", "%s is %.17g, not a whole number in the range of C `%s`",
                    WHERE(w), d, t->name);
      neg = d < 0;
      lo = (uint64_t)fabs(d);
    } else {
      zuffi_abort("type", "%s must be an integer, a whole double or a zuint integer "
                  "for C `%s`, not %s", WHERE(w), t->name, r_type(x));
    }
    if (t->kind == ZK_INT128) {
      /* signed: magnitude up to 2^127 - 1, or 2^127 when negative */
      uint64_t top = UINT64_C(1) << 63;
      int ok = t->is_signed ? (hi < top || (neg && hi == top && lo == 0)) : !neg;
      if (!ok)
        zuffi_abort("range", "%s is outside the range of C `%s`", WHERE(w), t->name);
      if (neg) { /* back to two's complement */
        lo = ~lo + 1;
        hi = ~hi + (lo == 0);
      }
      v->w[0] = lo;
      v->w[1] = hi;
      return;
    }
    int_range(t, &smin, &smax, &umax);
    int ok = hi == 0 && (neg ? (lo == 0 || (t->is_signed && lo <= (uint64_t)smax + 1))
                             : lo <= umax);
    if (!ok)
      zuffi_abort("range", "%s is outside the range of C `%s`", WHERE(w), t->name);
    store_int(v, t, neg && lo != 0, lo);
    return;
  }
  case ZK_FLOAT:
  case ZK_DOUBLE: {
    if (TYPEOF(x) != REALSXP || Rf_isObject(x))
      zuffi_abort("type", "%s must be a double for C `%s`, not %s", WHERE(w), t->name,
                  r_type(x));
    check_scalar(x, w);
    double d = REAL(x)[0];
    if (t->kind == ZK_DOUBLE) {
      v->d = d;
      return;
    }
    /* The one conversion that rounds, by design (§6, D5). A finite value
       that rounds to infinity is an error. */
    float f = (float)d;
    if (isfinite(d) && !isfinite(f))
      zuffi_abort("range", "%s is %.17g, too large for C `float`", WHERE(w), d);
    v->f = f;
    return;
  }
  case ZK_BOOL: {
    if (TYPEOF(x) != LGLSXP || Rf_isObject(x))
      zuffi_abort("type", "%s must be a logical for C `bool`, not %s", WHERE(w),
                  r_type(x));
    check_scalar(x, w);
    int b = LOGICAL(x)[0];
    if (b == NA_LOGICAL)
      zuffi_abort("type", "%s is NA, which C `bool` cannot represent", WHERE(w));
    v->b = b != 0;
    return;
  }
  case ZK_STRING: {
    if (TYPEOF(x) != STRSXP || Rf_isObject(x))
      zuffi_abort("type", "%s must be a string for C `const char *`, not %s", WHERE(w),
                  r_type(x));
    check_scalar(x, w);
    SEXP c = STRING_ELT(x, 0);
    if (c == NA_STRING)
      zuffi_abort("type", "%s is NA, which C `const char *` cannot represent", WHERE(w));
    const char *s = utf8_of(c, w);
    if (!valid_utf8((const unsigned char *)s))
      zuffi_abort("encoding", "%s is not valid UTF-8", WHERE(w));
    v->s = s;
    return;
  }
  default:
    zuffi_abort("unsupported", "%s: C `%s` is not supported", WHERE(w), t->name);
  }
}

/* zuint::zu_from_storage(payload, type), for a result. */
static SEXP make_zuint(SEXP payload, const char *type) {
  PROTECT(payload);
  SEXP ns = PROTECT(R_FindNamespace(Rf_mkString("zuint")));
  SEXP fun = PROTECT(Rf_findFun(Rf_install("zu_from_storage"), ns));
  SEXP ty = PROTECT(Rf_mkString(type));
  SEXP call = PROTECT(Rf_lang3(fun, payload, ty));
  SEXP out = Rf_eval(call, R_GlobalEnv);
  UNPROTECT(5);
  return out;
}

/* C to R, exactly or with an error (§6). The result has been returned to
   R's frame: the library's frames are gone, so an error here is safe. */
static SEXP to_r(const zvalue *v, const zuffi_type *t, int zuint64, const zwhere *w) {
  char wbuf[256];
  switch (t->kind) {
  case ZK_VOID:
    return R_NilValue;
  case ZK_INT: {
#if ZUFFI_HAVE_LIBFFI
    /* libffi widens results narrower than a register to ffi_arg (signed
       to ffi_sarg); its low bytes are not the value on a big-endian
       target, so narrow from the full width. */
    int64_t i = t->is_signed ? (int64_t)v->sret : (int64_t)(uint64_t)v->ret;
    if (t->size < 8 && t->is_signed) {
      int bits = 8 * t->size;
      uint64_t mask = (UINT64_C(1) << bits) - 1, u = (uint64_t)i & mask;
      i = (u >> (bits - 1)) ? (int64_t)(u | ~mask) : (int64_t)u;
    } else if (!t->is_signed) {
      i = (int64_t)((uint64_t)i & ((UINT64_C(1) << (8 * t->size)) - 1));
    }
    if (i == NA_INTEGER)
      zuffi_abort("range", "%s is %lld, which is NA in R", WHERE(w), (long long)i);
    return Rf_ScalarInteger((int)i);
#else
    return R_NilValue;
#endif
  }
  case ZK_WIDE: {
    int neg = 0;
    uint64_t u;
#if ZUFFI_HAVE_LIBFFI
    if (t->size < 8)
      u = t->is_signed ? (uint64_t)(int64_t)(int32_t)(uint32_t)v->sret
                       : (uint64_t)(uint32_t)v->ret;
    else
      u = v->u64;
#else
    u = v->u64;
#endif
    neg = t->is_signed && (int64_t)u < 0;
    if (zuint64) {
      if (neg ? u == (UINT64_C(1) << 63) : (!t->is_signed && u == UINT64_MAX))
        zuffi_abort("range", "%s is %s, which has no zuint form (it is zuint's NA)",
                    WHERE(w), neg ? "-9223372036854775808" : "18446744073709551615");
      SEXP p = PROTECT(Rf_allocVector(REALSXP, 1));
      memcpy(REAL(p), &u, 8);
      SEXP out = make_zuint(p, t->is_signed ? "int64" : "uint64");
      UNPROTECT(1);
      return out;
    }
    double d;
    int exact;
    if (neg) {
      int64_t s = (int64_t)u;
      d = (double)s;
      exact = d >= -9223372036854775808.0 && d < 9223372036854775808.0 && (int64_t)d == s;
      if (!exact)
        zuffi_abort("range", "%s is %lld, which a double cannot hold exactly; "
                    "open the library with int64 = \"zuint\"", WHERE(w), (long long)s);
    } else {
      d = (double)u;
      exact = d < 18446744073709551616.0 && (uint64_t)d == u;
      if (!exact)
        zuffi_abort("range", "%s is %llu, which a double cannot hold exactly; "
                    "open the library with int64 = \"zuint\"", WHERE(w),
                    (unsigned long long)u);
    }
    return Rf_ScalarReal(d);
  }
  case ZK_INT128: {
    uint64_t lo = v->w[0], hi = v->w[1];
    if (t->is_signed ? (hi == (UINT64_C(1) << 63) && lo == 0)
                     : (hi == UINT64_MAX && lo == UINT64_MAX))
      zuffi_abort("range", "%s has no zuint form (it is zuint's NA)", WHERE(w));
    SEXP p = PROTECT(Rf_allocVector(CPLXSXP, 1));
    memcpy(&COMPLEX(p)[0].r, &lo, 8);
    memcpy(&COMPLEX(p)[0].i, &hi, 8);
    SEXP out = make_zuint(p, t->is_signed ? "int128" : "uint128");
    UNPROTECT(1);
    return out;
  }
  case ZK_FLOAT:
    return Rf_ScalarReal((double)v->f);
  case ZK_DOUBLE:
    return Rf_ScalarReal(v->d);
  case ZK_BOOL:
#if ZUFFI_HAVE_LIBFFI
    return Rf_ScalarLogical((v->ret & 0xFF) != 0);
#else
    return R_NilValue;
#endif
  case ZK_STRING: {
    const char *s = v->s;
    if (!s)
      return R_NilValue;
    if (!valid_utf8((const unsigned char *)s))
      zuffi_abort("encoding", "%s is not valid UTF-8; declare it as `char *` and "
                  "read it with ffi_string()", WHERE(w));
    return Rf_ScalarString(Rf_mkCharCE(s, CE_UTF8));
  }
  default:
    zuffi_abort("unsupported", "%s: C `%s` is not supported", WHERE(w), t->name);
  }
}

/* ---------------------------------------------------------------------- */
/* Declarations                                                            */

#define ZUFFI_DECL_MAGIC 0x7a666669u /* "zffi" */

typedef struct {
  unsigned magic;
  void *self;       /* this struct's address when made */
  void (*fn)(void); /* NULL when the symbol is missing */
  int ret;          /* type code */
  int nfixed;       /* named arguments */
  int ntotal;       /* named and variadic */
  int variadic;     /* the declaration ends in `...` */
  int capture_errno;
  int zuint64;      /* the library was opened with int64 = "zuint" */
#if ZUFFI_HAVE_LIBFFI
  ffi_cif cif;
  ffi_type **atypes;
#endif
  int *args;        /* type codes, ntotal of them */
} decl;

static decl *decl_of(SEXP d) {
  if (TYPEOF(d) != VECSXP || XLENGTH(d) != 6 || TYPEOF(VECTOR_ELT(d, 0)) != RAWSXP ||
      (size_t)XLENGTH(VECTOR_ELT(d, 0)) < sizeof(decl))
    zuffi_abort("type", "not a zuffi declaration");
  decl *p = (decl *)(void *)RAW(VECTOR_ELT(d, 0));
  if (p->magic != ZUFFI_DECL_MAGIC || p->self != (void *)p)
    zuffi_abort("closed", "this function was declared in another session; declare it again");
  return p;
}

#if ZUFFI_HAVE_LIBFFI
static ffi_type *ffi_type_of(const zuffi_type *t) {
  switch (t->kind) {
  case ZK_VOID: return &ffi_type_void;
  case ZK_BOOL: return &ffi_type_uint8;
  case ZK_INT:
  case ZK_WIDE:
    switch (t->size) {
    case 1: return t->is_signed ? &ffi_type_sint8 : &ffi_type_uint8;
    case 2: return t->is_signed ? &ffi_type_sint16 : &ffi_type_uint16;
    case 4: return t->is_signed ? &ffi_type_sint32 : &ffi_type_uint32;
    default: return t->is_signed ? &ffi_type_sint64 : &ffi_type_uint64;
    }
  case ZK_INT128:
#if defined(FFI_TARGET_HAS_INT128)
    return t->is_signed ? &ffi_type_sint128 : &ffi_type_uint128;
#else
    return NULL;
#endif
  case ZK_FLOAT: return &ffi_type_float;
  case ZK_DOUBLE: return &ffi_type_double;
  case ZK_STRING: return &ffi_type_pointer;
  default: return NULL;
  }
}
#endif

/* Why a type cannot cross by value here, or NULL if it can (D12). */
static const char *unsupported(int code, int is_result) {
  const zuffi_type *t = &zuffi_types[code];
  if (t->kind == ZK_LDOUBLE)
    return "C `long double` is not passed by value in this version";
  if (t->kind == ZK_VOID && !is_result)
    return "`void` is not an argument type";
  if (t->kind == ZK_INT128) {
#if ZUFFI_HAVE_LIBFFI && !defined(FFI_TARGET_HAS_INT128)
    return "libffi passes no 128-bit integer by value on this platform";
#endif
  }
  return NULL;
}

/* A raw vector holding a decl for `ntotal` arguments, its pointers set. */
static SEXP new_decl(int ntotal) {
  size_t head = sizeof(decl);
  size_t types = 0;
#if ZUFFI_HAVE_LIBFFI
  types = (size_t)ntotal * sizeof(ffi_type *);
#endif
  size_t codes = (size_t)ntotal * sizeof(int);
  SEXP raw = PROTECT(Rf_allocVector(RAWSXP, (R_xlen_t)(head + types + codes)));
  memset(RAW(raw), 0, (size_t)XLENGTH(raw));
  decl *p = (decl *)(void *)RAW(raw);
  p->magic = ZUFFI_DECL_MAGIC;
  p->self = p;
#if ZUFFI_HAVE_LIBFFI
  p->atypes = (ffi_type **)(void *)(RAW(raw) + head);
#endif
  p->args = (int *)(void *)(RAW(raw) + head + types);
  UNPROTECT(1);
  return raw;
}

static int code_of(SEXP names, R_xlen_t i) {
  const char *nm = CHAR(STRING_ELT(names, i));
  int code = zuffi_type_code(nm);
  if (code < 0)
    zuffi_abort("declare", "unknown C type `%s`", nm);
  return code;
}

/* The unexported declaration entry (roadmap Stage 2): a function's name,
   its result and argument types by canonical name (the form Stage 4's
   parser produces), whether it ends in `...`, and whether errno is saved.
   The declaration succeeds even when the function cannot be called, and
   records why (D12). */
SEXP zuffi_declare(SEXP lib, SEXP name_, SEXP ret_, SEXP args_, SEXP argnames,
                   SEXP variadic_, SEXP errno_, SEXP zuint_) {
  void *handle = zuffi_lib_handle(lib);
  if (!handle)
    zuffi_abort("closed", "the library is closed");
  if (TYPEOF(name_) != STRSXP || XLENGTH(name_) != 1 || TYPEOF(ret_) != STRSXP ||
      XLENGTH(ret_) != 1 || TYPEOF(args_) != STRSXP || TYPEOF(argnames) != STRSXP ||
      XLENGTH(argnames) != XLENGTH(args_))
    zuffi_abort("type", "malformed declaration");
  if (XLENGTH(args_) > 255)
    zuffi_abort("declare", "a function may have at most 255 arguments");
  int nfixed = (int)XLENGTH(args_);
  int ret = code_of(ret_, 0);
  SEXP raw = PROTECT(new_decl(nfixed));
  decl *p = (decl *)(void *)RAW(raw);
  p->ret = ret;
  p->nfixed = p->ntotal = nfixed;
  p->variadic = Rf_asLogical(variadic_) == TRUE;
  p->capture_errno = Rf_asLogical(errno_) == TRUE;
  p->zuint64 = Rf_asLogical(zuint_) == TRUE;
  for (int i = 0; i < nfixed; i++)
    p->args[i] = code_of(args_, i);

  const char *name = Rf_translateCharUTF8(STRING_ELT(name_, 0));
  const char *reason = NULL;
  char buf[512];
  if (!ZUFFI_HAVE_LIBFFI) {
    reason = "zuffi was built without libffi: it has no target for this platform";
  } else if ((reason = unsupported(ret, 1)) != NULL) {
  } else {
    for (int i = 0; i < nfixed && !reason; i++)
      reason = unsupported(p->args[i], 0);
  }
  if (!reason && p->variadic && nfixed == 0)
    reason = "a variadic function needs at least one named argument";
  p->fn = (void (*)(void))zuffi_symbol(handle, name);
  if (!reason && !p->fn) {
    snprintf(buf, sizeof buf, "the library has no symbol `%s`", name);
    reason = buf;
  }
#if ZUFFI_HAVE_LIBFFI
  if (!reason && !p->variadic) {
    for (int i = 0; i < nfixed; i++)
      p->atypes[i] = ffi_type_of(&zuffi_types[p->args[i]]);
    ffi_status st = ffi_prep_cif(&p->cif, FFI_DEFAULT_ABI, (unsigned)nfixed,
                                 ffi_type_of(&zuffi_types[ret]), p->atypes);
    if (st != FFI_OK) {
      snprintf(buf, sizeof buf, "libffi cannot prepare this signature (status %d)", (int)st);
      reason = buf;
    }
  }
#endif

  SEXP out = PROTECT(Rf_allocVector(VECSXP, 6));
  SET_VECTOR_ELT(out, 0, raw);
  SET_VECTOR_ELT(out, 1, lib);
  SET_VECTOR_ELT(out, 2, name_);
  if (reason)
    SET_VECTOR_ELT(out, 3, Rf_ScalarString(Rf_mkCharCE(reason, CE_UTF8)));
  if (p->variadic) {
    SEXP cache = PROTECT(R_NewEnv(R_EmptyEnv, FALSE, 0));
    SET_VECTOR_ELT(out, 4, cache);
    UNPROTECT(1);
  }
  SET_VECTOR_ELT(out, 5, argnames);
  UNPROTECT(2);
  return out;
}

SEXP zuffi_decl_reason(SEXP d) {
  decl_of(d);
  return VECTOR_ELT(d, 3);
}

/* ---------------------------------------------------------------------- */
/* Calls                                                                   */

static void check_callable(SEXP d, decl *p, const char *fun) {
  SEXP reason = VECTOR_ELT(d, 3);
  if (reason != R_NilValue) {
    const char *r = CHAR(STRING_ELT(reason, 0));
    const char *cls = !ZUFFI_HAVE_LIBFFI ? "target"
                      : strncmp(r, "the library has no symbol", 25) == 0 ? "symbol"
                                                                          : "unsupported";
    zuffi_abort(cls, "`%s()` cannot be called: %s", fun, r);
  }
  if (!zuffi_lib_handle(VECTOR_ELT(d, 1)))
    zuffi_abort("closed", "`%s()` cannot be called: its library is closed", fun);
  (void)p;
}

#if ZUFFI_HAVE_LIBFFI
/* Every argument converted, then the call, then the result (§4.1). */
static SEXP do_call(SEXP d, decl *p, ffi_cif *cif, const int *codes, SEXP fixed,
                    SEXP var, const char *fun) {
  int n = p->nfixed + (var == R_NilValue ? 0 : (int)XLENGTH(var));
  SEXP argnames = VECTOR_ELT(d, 5);
  /* R_alloc() aligns to 8 bytes; a zvalue holds an __int128 and needs 16
     on x86-64 (UBSan, misaligned member access). */
  const uintptr_t align = (uintptr_t)_Alignof(zvalue);
  char *raw = R_alloc((size_t)(n > 0 ? n : 1) * sizeof(zvalue) + (size_t)align - 1, 1);
  zvalue *vals = (zvalue *)(void *)(((uintptr_t)raw + align - 1) & ~(align - 1));
  void **av = (void **)R_alloc((size_t)(n > 0 ? n : 1), sizeof(void *));
  for (int i = 0; i < n; i++) {
    zwhere w = {fun, i + 1, NULL};
    SEXP x;
    if (i < p->nfixed) {
      w.arg = CHAR(STRING_ELT(argnames, i));
      x = VECTOR_ELT(fixed, i);
    } else {
      x = VECTOR_ELT(VECTOR_ELT(var, i - p->nfixed), 0);
    }
    to_c(x, &zuffi_types[codes[i]], &vals[i], &w);
    av[i] = &vals[i];
  }
  zvalue rv;
  memset(&rv, 0, sizeof rv);
  if (p->capture_errno) {
#if defined(_WIN32)
    SetLastError(0);
#endif
    errno = 0;
  }
  ffi_call(cif, p->fn, &rv, av);
  if (p->capture_errno) {
    saved_errno = errno;
#if defined(_WIN32)
    saved_last_error = (double)GetLastError();
#endif
  }
  zwhere w = {fun, 0, NULL};
  return to_r(&rv, &zuffi_types[p->ret], p->zuint64, &w);
}
#endif

static const char *fun_name(SEXP d) {
  return Rf_translateCharUTF8(STRING_ELT(VECTOR_ELT(d, 2), 0));
}

SEXP zuffi_call(SEXP d, SEXP args) {
  decl *p = decl_of(d);
  const char *fun = fun_name(d);
  check_callable(d, p, fun);
  if (p->variadic)
    zuffi_abort("variadic", "`%s()` is variadic", fun);
  if (TYPEOF(args) != VECSXP || XLENGTH(args) != p->nfixed)
    zuffi_abort("type", "`%s()` takes %d arguments", fun, p->nfixed);
#if ZUFFI_HAVE_LIBFFI
  return do_call(d, p, &p->cif, p->args, args, R_NilValue, fun);
#else
  return R_NilValue;
#endif
}

/* A variadic call: `var` is a list of ffi_arg() values, list(value, type
   code). The cif for this tuple of types is prepared once and cached. */
SEXP zuffi_call_var(SEXP d, SEXP fixed, SEXP var) {
  decl *p = decl_of(d);
  const char *fun = fun_name(d);
  check_callable(d, p, fun);
  if (!p->variadic)
    zuffi_abort("variadic", "`%s()` is not variadic", fun);
  if (TYPEOF(fixed) != VECSXP || XLENGTH(fixed) != p->nfixed || TYPEOF(var) != VECSXP)
    zuffi_abort("type", "`%s()` takes %d arguments before `...`", fun, p->nfixed);
  int nvar = (int)XLENGTH(var);
  if (p->nfixed + nvar > 255)
    zuffi_abort("variadic", "`%s()`: at most 255 arguments", fun);
  /* The key: the variadic type codes. */
  char key[1024];
  size_t k = (size_t)snprintf(key, sizeof key, "v");
  for (int i = 0; i < nvar; i++) {
    SEXP a = VECTOR_ELT(var, i);
    if (!Rf_inherits(a, "zuffi_arg") || TYPEOF(a) != VECSXP || XLENGTH(a) != 2 ||
        TYPEOF(VECTOR_ELT(a, 1)) != INTSXP || XLENGTH(VECTOR_ELT(a, 1)) != 1)
      zuffi_abort("variadic",
                  "`%s()`: variadic argument %d has no C type; give it as "
                  "ffi_arg(value, type)", fun, i + 1);
    int code = INTEGER(VECTOR_ELT(a, 1))[0];
    if (code < 0 || code >= zuffi_ntypes || !zuffi_types[code].varargs)
      zuffi_abort("variadic", "`%s()`: variadic argument %d has a type C promotes", fun,
                  i + 1);
    k += (size_t)snprintf(key + k, sizeof key - k, ".%d", code);
  }
#if ZUFFI_HAVE_LIBFFI
  SEXP cache = VECTOR_ELT(d, 4);
  SEXP sym = Rf_install(key);
#if R_VERSION >= R_Version(4, 5, 0)
  SEXP raw = R_getVarEx(sym, cache, FALSE, R_UnboundValue);
#else
  SEXP raw = Rf_findVarInFrame(cache, sym);
#endif
  if (raw == R_UnboundValue) {
    int ntotal = p->nfixed + nvar;
    raw = PROTECT(new_decl(ntotal));
    decl *q = (decl *)(void *)RAW(raw);
    *q = *p;
    q->self = q;
    q->atypes = (ffi_type **)(void *)(RAW(raw) + sizeof(decl));
    q->args = (int *)(void *)(RAW(raw) + sizeof(decl) + (size_t)ntotal * sizeof(ffi_type *));
    q->ntotal = ntotal;
    for (int i = 0; i < ntotal; i++) {
      q->args[i] = i < p->nfixed ? p->args[i] : INTEGER(VECTOR_ELT(VECTOR_ELT(var, i - p->nfixed), 1))[0];
      q->atypes[i] = ffi_type_of(&zuffi_types[q->args[i]]);
      if (!q->atypes[i])
        zuffi_abort("unsupported", "`%s()`: C `%s` cannot be passed here", fun,
                    zuffi_types[q->args[i]].name);
    }
    ffi_status st = ffi_prep_cif_var(&q->cif, FFI_DEFAULT_ABI, (unsigned)p->nfixed,
                                     (unsigned)ntotal, ffi_type_of(&zuffi_types[p->ret]),
                                     q->atypes);
    if (st != FFI_OK)
      zuffi_abort("variadic", "`%s()`: libffi cannot prepare this call (status %d)", fun,
                  (int)st);
    Rf_defineVar(sym, raw, cache);
    UNPROTECT(1);
  }
  PROTECT(raw);
  decl *q = (decl *)(void *)RAW(raw);
  SEXP out = do_call(d, q, &q->cif, q->args, fixed, var, fun);
  UNPROTECT(1);
  return out;
#else
  return R_NilValue;
#endif
}
