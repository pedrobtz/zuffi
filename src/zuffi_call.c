/* Declarations and the call path (design §4.1, §6, D5): scalars,
   pointers, buffers with a direction, and structs by value.

   A declaration is a list (DECL_*):
     [0] a raw vector holding struct decl, which holds the prepared cif and
         one zarg per argument and for the result
     [1] the library handle (keeps it reachable, D11)
     [2] the function's name
     [3] NULL, or why the function cannot be called (D12)
     [4] for a variadic function, an environment caching one prepared cif
         per tuple of variadic types (§4.1)
     [5] the argument names, for messages and for the list of out values
     [6] per argument and then the result, the pointee or struct type a
         zuffi_ptr must carry (a string), or NULL
     [7] per argument and then the result, a raw vector holding the
         ffi_type of a struct passed by value, or NULL
     [8] the library's environment, for the pointers results become
     [9] the name of the library function that frees the result
         (ffi_owned()), or NULL
     [10] per argument and then the result, the C type's name
     [11] for a function pointer made callable with ffi_cast(), the
          zuffi_ptr it came from (keeps it reachable, and is checked at each
          call); NULL for a library symbol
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

#define T(name, kind, type, sgn, va) {name, kind, (int)sizeof(type), (int)_Alignof(type), sgn, va}
#define S(type) ((type)-1 < (type)0)
const zuffi_type zuffi_types[] = {
    {"void", ZK_VOID, 0, 1, 0, 0},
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
    {"__int128", ZK_INT128, 16, 16, 1, 1},
    {"unsigned __int128", ZK_INT128, 16, 16, 0, 1},
    T("float", ZK_FLOAT, float, 1, 0),
    T("double", ZK_DOUBLE, double, 1, 1),
    T("long double", ZK_LDOUBLE, long double, 1, 0),
    T("const char *", ZK_STRING, const char *, 0, 1),
    T("void *", ZK_POINTER, void *, 0, 0),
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

/* The type table for R: name, kind, size, alignment, signedness,
   variadic use. */
SEXP zuffi_type_table(void) {
  const char *names[] = {"name", "kind", "size", "align", "signed", "varargs", ""};
  static const char *kinds[] = {"void",   "int",  "wide",   "int128",      "float",
                                "double", "bool", "string", "long double", "pointer"};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  SEXP nm = PROTECT(Rf_allocVector(STRSXP, zuffi_ntypes));
  SEXP kd = PROTECT(Rf_allocVector(STRSXP, zuffi_ntypes));
  SEXP sz = PROTECT(Rf_allocVector(INTSXP, zuffi_ntypes));
  SEXP al = PROTECT(Rf_allocVector(INTSXP, zuffi_ntypes));
  SEXP sg = PROTECT(Rf_allocVector(LGLSXP, zuffi_ntypes));
  SEXP va = PROTECT(Rf_allocVector(LGLSXP, zuffi_ntypes));
  for (int i = 0; i < zuffi_ntypes; i++) {
    SET_STRING_ELT(nm, i, Rf_mkChar(zuffi_types[i].name));
    SET_STRING_ELT(kd, i, Rf_mkChar(kinds[zuffi_types[i].kind]));
    INTEGER(sz)[i] = zuffi_types[i].size;
    INTEGER(al)[i] = zuffi_types[i].align;
    LOGICAL(sg)[i] = zuffi_types[i].is_signed;
    LOGICAL(va)[i] = zuffi_types[i].varargs;
  }
  SET_VECTOR_ELT(out, 0, nm);
  SET_VECTOR_ELT(out, 1, kd);
  SET_VECTOR_ELT(out, 2, sz);
  SET_VECTOR_ELT(out, 3, al);
  SET_VECTOR_ELT(out, 4, sg);
  SET_VECTOR_ELT(out, 5, va);
  UNPROTECT(7);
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

static const char *where_text(const zwhere *w, char *buf, size_t n) {
  if (!w->fun)
    snprintf(buf, n, "%s", w->arg ? w->arg : "the value");
  else if (w->index == 0)
    snprintf(buf, n, "the result of `%s()`", w->fun);
  else if (w->arg && w->arg[0])
    snprintf(buf, n, "argument %d (`%s`) of `%s()`", w->index, w->arg, w->fun);
  else
    snprintf(buf, n, "argument %d of `%s()`", w->index, w->fun);
  return buf;
}

#define WHERE(w) where_text(w, wbuf, sizeof wbuf)

/* The type a message names: the UniFFI type of a value lowered for or
   lifted from a UniFFI call (zwhere's `uniffi`), else the C type `cname`
   (#51). */
static const char *type_text(const zwhere *w, const char *cname, char *buf, size_t n) {
  if (w->uniffi)
    snprintf(buf, n, "UniFFI `%s`", w->uniffi);
  else
    snprintf(buf, n, "C `%s`", cname);
  return buf;
}

#define TYPE(w, cname) type_text(w, cname, tbuf, sizeof tbuf)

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
static void zuint_value(SEXP x, R_xlen_t i, const char *zt, const zuffi_type *t,
                        const zwhere *w, int *neg, uint64_t *hi, uint64_t *lo) {
  char wbuf[256], tbuf[128];
  int wide = zt[strlen(zt) - 3] == '1'; /* int128, uint128 */
  int is_signed = zt[0] == 'i';
  if ((wide && TYPEOF(x) != CPLXSXP) || (!wide && TYPEOF(x) != REALSXP))
    zuffi_abort("type", "%s: a zuint %s whose payload is not the documented one",
                WHERE(w), zt);
  uint64_t h = 0, l = 0;
  if (wide) {
    Rcomplex c = COMPLEX(x)[i];
    memcpy(&l, &c.r, 8);
    memcpy(&h, &c.i, 8);
  } else {
    double d = REAL(x)[i];
    memcpy(&l, &d, 8);
    h = (is_signed && (l >> 63)) ? UINT64_MAX : 0;
  }
  int na;
  if (wide)
    na = is_signed ? (h == (UINT64_C(1) << 63) && l == 0) : (h == UINT64_MAX && l == UINT64_MAX);
  else
    na = is_signed ? (l == (UINT64_C(1) << 63)) : (l == UINT64_MAX);
  if (na)
    zuffi_abort("type", "%s is NA, which %s cannot represent", WHERE(w), TYPE(w, t->name));
  *neg = is_signed && (h >> 63);
  if (*neg) { /* magnitude of a negative two's complement value */
    l = ~l + 1;
    h = ~h + (l == 0);
  }
  *hi = h;
  *lo = l;
}

#if ZUFFI_HAVE_LIBFFI
static void check_scalar(SEXP x, const zwhere *w) {
  char wbuf[256];
  if (XLENGTH(x) != 1)
    zuffi_abort("type", "%s must have length 1, not %lld", WHERE(w),
                (long long)XLENGTH(x));
}
#endif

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
int zuffi_valid_utf8(const unsigned char *s) {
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

/* Element i of x to C, exactly or with an error (§6). The caller checked
   that i is in range. */
static void to_c_at(SEXP x, R_xlen_t i, const zuffi_type *t, zvalue *v, const zwhere *w) {
  char wbuf[256], tbuf[128];
  const char *zt = NULL;
  int64_t smin, smax;
  uint64_t umax;
  switch (t->kind) {
  case ZK_INT: {
    if (TYPEOF(x) != INTSXP || Rf_isObject(x))
      zuffi_abort("type", "%s must be an integer for %s, not %s", WHERE(w),
                  TYPE(w, t->name), r_type(x));
    int iv = INTEGER(x)[i];
    if (iv == NA_INTEGER)
      zuffi_abort("type", "%s is NA, which %s cannot represent", WHERE(w), TYPE(w, t->name));
    int_range(t, &smin, &smax, &umax);
    if ((int64_t)iv < smin || (int64_t)iv > smax)
      zuffi_abort("range", "%s is %d, outside the range of %s", WHERE(w), iv,
                  TYPE(w, t->name));
    store_int(v, t, iv < 0, iv < 0 ? (uint64_t)(-(int64_t)iv) : (uint64_t)iv);
    return;
  }
  case ZK_WIDE:
  case ZK_INT128: {
    int neg = 0;
    uint64_t hi = 0, lo = 0;
    if (is_zuint(x, &zt)) {
        zuint_value(x, i, zt, t, w, &neg, &hi, &lo);
    } else if (t->kind == ZK_INT128) {
      zuffi_abort("type", "%s must be a zuint integer for %s, not %s", WHERE(w),
                  TYPE(w, t->name), r_type(x));
    } else if (TYPEOF(x) == INTSXP && !Rf_isObject(x)) {
        int iv = INTEGER(x)[i];
      if (iv == NA_INTEGER)
        zuffi_abort("type", "%s is NA, which %s cannot represent", WHERE(w), TYPE(w, t->name));
      neg = iv < 0;
      lo = neg ? (uint64_t)(-(int64_t)iv) : (uint64_t)iv;
    } else if (TYPEOF(x) == REALSXP && !Rf_isObject(x)) {
        double d = REAL(x)[i];
      if (ISNAN(d))
        zuffi_abort("type", "%s is NA or NaN, which %s cannot represent", WHERE(w),
                    TYPE(w, t->name));
      if (!isfinite(d) || d != trunc(d) || fabs(d) >= 18446744073709551616.0)
        zuffi_abort("range", "%s is %.17g, not a whole number in the range of %s",
                    WHERE(w), d, TYPE(w, t->name));
      neg = d < 0;
      lo = (uint64_t)fabs(d);
    } else {
      zuffi_abort("type", "%s must be an integer, a whole double or a zuint integer "
                  "for %s, not %s", WHERE(w), TYPE(w, t->name), r_type(x));
    }
    if (t->kind == ZK_INT128) {
      /* signed: magnitude up to 2^127 - 1, or 2^127 when negative */
      uint64_t top = UINT64_C(1) << 63;
      int ok = t->is_signed ? (hi < top || (neg && hi == top && lo == 0)) : !neg;
      if (!ok)
        zuffi_abort("range", "%s is outside the range of %s", WHERE(w), TYPE(w, t->name));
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
      zuffi_abort("range", "%s is outside the range of %s", WHERE(w), TYPE(w, t->name));
    store_int(v, t, neg && lo != 0, lo);
    return;
  }
  case ZK_FLOAT:
  case ZK_DOUBLE: {
    if (TYPEOF(x) != REALSXP || Rf_isObject(x))
      zuffi_abort("type", "%s must be a double for %s, not %s", WHERE(w), TYPE(w, t->name),
                  r_type(x));
    double d = REAL(x)[i];
    if (t->kind == ZK_DOUBLE) {
      v->d = d;
      return;
    }
    /* The one conversion that rounds, by design (§6, D5). A finite value
       that rounds to infinity is an error. */
    float f = (float)d;
    if (isfinite(d) && !isfinite(f))
      zuffi_abort("range", "%s is %.17g, too large for %s", WHERE(w), d, TYPE(w, t->name));
    v->f = f;
    return;
  }
  case ZK_BOOL: {
    if (TYPEOF(x) != LGLSXP || Rf_isObject(x))
      zuffi_abort("type", "%s must be a logical for %s, not %s", WHERE(w),
                  TYPE(w, t->name), r_type(x));
    int b = LOGICAL(x)[i];
    if (b == NA_LOGICAL)
      zuffi_abort("type", "%s is NA, which %s cannot represent", WHERE(w), TYPE(w, t->name));
    v->b = b != 0;
    return;
  }
  case ZK_STRING: {
    /* A character vector crosses as its strings whatever its class or
       attributes (htmltools::HTML(), glue::glue()), as in Rcpp, cpp11,
       reticulate and .C(): a class adds nothing C or Rust could read. A
       factor is integer codes, and its message says how to get its text
       (#51, D18). */
    if (TYPEOF(x) != STRSXP)
      zuffi_abort("type", "%s must be a string%s for %s, not %s%s", WHERE(w),
                  w->uniffi ? "" : ", a zuffi_ptr or NULL", TYPE(w, t->name), r_type(x),
                  Rf_inherits(x, "factor") ? "; convert it with as.character()" : "");
    SEXP c = STRING_ELT(x, i);
    if (c == NA_STRING)
      zuffi_abort("type", "%s is NA, which %s cannot represent", WHERE(w), TYPE(w, t->name));
    const char *s = utf8_of(c, w);
    if (!zuffi_valid_utf8((const unsigned char *)s))
      zuffi_abort("encoding", "%s is not valid UTF-8", WHERE(w));
    v->s = s;
    return;
  }
  default:
    zuffi_abort("unsupported", "%s: %s is not supported", WHERE(w), TYPE(w, t->name));
  }
}

#if ZUFFI_HAVE_LIBFFI
/* A scalar argument: one element, or for `const char *` also NULL (a null
   pointer) or a zuffi_ptr to char. */
static void to_c(SEXP x, const zuffi_type *t, zvalue *v, const zwhere *w) {
  char wbuf[256];
  if (t->kind == ZK_STRING) {
    if (x == R_NilValue) {
      v->s = NULL;
      return;
    }
    if (zuffi_is_ptr(x)) {
      const char *tag = zuffi_ptr_tagname(x);
      if (strcmp(tag, "char") != 0 && strcmp(tag, "void") != 0)
        zuffi_abort("type", "%s is a pointer to `%s`, not to `char`", WHERE(w), tag);
      v->s = (const char *)zuffi_ptr_get(x, w);
      return;
    }
  }
  if (!Rf_isVectorAtomic(x) && TYPEOF(x) != STRSXP)
    to_c_at(x, 0, t, v, w); /* raises the type error */
  check_scalar(x, w);
  to_c_at(x, 0, t, v, w);
}
#endif

/* zuint::zu_from_storage(payload, type), through zuint_from_storage() in
   R/conditions.R, which raises a classed error where zuint is not
   installed (#74). */
static SEXP make_zuint(SEXP payload, const char *type) {
  PROTECT(payload);
  SEXP ns = PROTECT(R_FindNamespace(Rf_mkString("zuffi")));
  SEXP fun = PROTECT(Rf_findFun(Rf_install("zuint_from_storage"), ns));
  SEXP ty = PROTECT(Rf_mkString(type));
  SEXP call = PROTECT(Rf_lang3(fun, payload, ty));
  SEXP out = Rf_eval(call, R_GlobalEnv);
  UNPROTECT(5);
  return out;
}

#if ZUFFI_HAVE_LIBFFI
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
    if (!zuffi_valid_utf8((const unsigned char *)s))
      zuffi_abort("encoding", "%s is not valid UTF-8; declare it as `char *` and "
                  "read it with ffi_string()", WHERE(w));
    return Rf_ScalarString(Rf_mkCharCE(s, CE_UTF8));
  }
  default:
    zuffi_abort("unsupported", "%s: C `%s` is not supported", WHERE(w), t->name);
  }
}
#endif

/* ---------------------------------------------------------------------- */
/* Memory                                                                  */

/* Element i of x into `dst`, which holds exactly the type's size. Every
   member of zvalue starts at its first byte, so the copy is right on
   either byte order. */
void zuffi_elem_to_c(SEXP x, R_xlen_t i, int code, void *dst, const zwhere *w) {
  const zuffi_type *t = &zuffi_types[code];
  zvalue v;
  memset(&v, 0, sizeof v);
  to_c_at(x, i, t, &v, w);
  memcpy(dst, &v, (size_t)t->size);
}

/* n values of type `code` read from memory, as an R vector (§6). */
SEXP zuffi_mem_to_r(const void *src, int code, R_xlen_t n, int zuint64, int as_raw,
                    const zwhere *w) {
  char wbuf[256], tbuf[128];
  const zuffi_type *t = &zuffi_types[code];
  const unsigned char *b = (const unsigned char *)src;
  size_t sz = (size_t)t->size;
  if (as_raw && sz == 1) {
    SEXP out = PROTECT(Rf_allocVector(RAWSXP, n));
    if (n)
      memcpy(RAW(out), b, (size_t)n);
    UNPROTECT(1);
    return out;
  }
  switch (t->kind) {
  case ZK_INT: {
    SEXP out = PROTECT(Rf_allocVector(INTSXP, n));
    int *o = INTEGER(out);
    for (R_xlen_t i = 0; i < n; i++) {
      const unsigned char *e = b + (size_t)i * sz;
      int64_t x;
      switch (sz) {
      case 1: x = t->is_signed ? (int64_t)*(const int8_t *)e : (int64_t)*(const uint8_t *)e; break;
      case 2: { int16_t a; uint16_t u; memcpy(&a, e, 2); memcpy(&u, e, 2);
                x = t->is_signed ? (int64_t)a : (int64_t)u; break; }
      default: { int32_t a; memcpy(&a, e, 4); x = (int64_t)a; break; }
      }
      if (x == NA_INTEGER)
        zuffi_abort("range", "%s: element %lld is %lld, which is NA in R", WHERE(w),
                    (long long)i + 1, (long long)x);
      o[i] = (int)x;
    }
    UNPROTECT(1);
    return out;
  }
  case ZK_WIDE: {
    SEXP out = PROTECT(Rf_allocVector(REALSXP, n));
    double *o = REAL(out);
    for (R_xlen_t i = 0; i < n; i++) {
      const unsigned char *e = b + (size_t)i * sz;
      uint64_t u;
      if (sz == 4) {
        uint32_t a;
        memcpy(&a, e, 4);
        u = t->is_signed ? (uint64_t)(int64_t)(int32_t)a : (uint64_t)a;
      } else {
        memcpy(&u, e, 8);
      }
      int neg = t->is_signed && (int64_t)u < 0;
      if (zuint64) {
        if (neg ? u == (UINT64_C(1) << 63) : (!t->is_signed && u == UINT64_MAX))
          zuffi_abort("range", "%s: element %lld has no zuint form (it is zuint's NA)",
                      WHERE(w), (long long)i + 1);
        memcpy(&o[i], &u, 8);
        continue;
      }
      double d = neg ? (double)(int64_t)u : (double)u;
      int exact = neg ? (d >= -9223372036854775808.0 && (int64_t)d == (int64_t)u)
                      : (d < 18446744073709551616.0 && (uint64_t)d == u);
      if (!exact)
        zuffi_abort("range", "%s: element %lld, a %s, is a value a double cannot hold "
                    "exactly; open the library with int64 = \"zuint\"", WHERE(w),
                    (long long)i + 1, TYPE(w, t->name));
      o[i] = d;
    }
    if (zuint64) {
      SEXP z = make_zuint(out, t->is_signed ? "int64" : "uint64");
      UNPROTECT(1);
      return z;
    }
    UNPROTECT(1);
    return out;
  }
  case ZK_INT128: {
    SEXP out = PROTECT(Rf_allocVector(CPLXSXP, n));
    for (R_xlen_t i = 0; i < n; i++) {
      uint64_t lo, hi;
      memcpy(&lo, b + (size_t)i * 16, 8);
      memcpy(&hi, b + (size_t)i * 16 + 8, 8);
      if (t->is_signed ? (hi == (UINT64_C(1) << 63) && lo == 0)
                       : (hi == UINT64_MAX && lo == UINT64_MAX))
        zuffi_abort("range", "%s: element %lld has no zuint form (it is zuint's NA)",
                    WHERE(w), (long long)i + 1);
      memcpy(&COMPLEX(out)[i].r, &lo, 8);
      memcpy(&COMPLEX(out)[i].i, &hi, 8);
    }
    SEXP z = make_zuint(out, t->is_signed ? "int128" : "uint128");
    UNPROTECT(1);
    return z;
  }
  case ZK_FLOAT:
  case ZK_DOUBLE: {
    SEXP out = PROTECT(Rf_allocVector(REALSXP, n));
    for (R_xlen_t i = 0; i < n; i++) {
      if (t->kind == ZK_FLOAT) {
        float f;
        memcpy(&f, b + (size_t)i * sz, sizeof f);
        REAL(out)[i] = (double)f;
      } else {
        memcpy(&REAL(out)[i], b + (size_t)i * sz, sizeof(double));
      }
    }
    UNPROTECT(1);
    return out;
  }
  case ZK_BOOL: {
    SEXP out = PROTECT(Rf_allocVector(LGLSXP, n));
    for (R_xlen_t i = 0; i < n; i++)
      LOGICAL(out)[i] = b[(size_t)i * sz] != 0;
    UNPROTECT(1);
    return out;
  }
  case ZK_STRING: {
    if (n != 1)
      zuffi_abort("type", "%s: strings are read one at a time", WHERE(w));
    const char *str;
    memcpy(&str, b, sizeof str);
    if (!str)
      return R_NilValue;
    if (!zuffi_valid_utf8((const unsigned char *)str))
      zuffi_abort("encoding", "%s is not valid UTF-8; read it with ffi_string()", WHERE(w));
    return Rf_ScalarString(Rf_mkCharCE(str, CE_UTF8));
  }
  default:
    zuffi_abort("unsupported", "%s: %s cannot be read into R in this version", WHERE(w),
                TYPE(w, t->name));
  }
}

/* ---------------------------------------------------------------------- */
/* Declarations                                                            */

#define ZUFFI_DECL_MAGIC 0x7a666669u /* "zffi" */
#define DECL_LEN 12
enum { DECL_RAW, DECL_HANDLE, DECL_NAME, DECL_REASON, DECL_CACHE, DECL_ARGNAMES,
       DECL_TAGS, DECL_FFITYPES, DECL_LIB, DECL_OWNER, DECL_TYPENAMES, DECL_TARGET };


typedef struct {
  unsigned magic;
  void *self;       /* this struct's address when made */
  void (*fn)(void); /* NULL when the symbol is missing */
  zarg ret;
  int nfixed;       /* named arguments */
  int ntotal;       /* named and variadic */
  int variadic;     /* the declaration ends in `...` */
  int capture_errno;
  int zuint64;      /* the library was opened with int64 = "zuint" */
  int has_out;      /* an argument is ffi_out() or ffi_inout() */
#if ZUFFI_HAVE_LIBFFI
  ffi_cif cif;
  ffi_type *rtype;
  ffi_type **atypes;
#endif
  zarg *args;       /* ntotal of them */
} decl;

static decl *decl_raw(SEXP d) {
  if (TYPEOF(d) != VECSXP || XLENGTH(d) != DECL_LEN ||
      TYPEOF(VECTOR_ELT(d, DECL_RAW)) != RAWSXP ||
      (size_t)XLENGTH(VECTOR_ELT(d, DECL_RAW)) < sizeof(decl))
    return NULL;
  decl *p = (decl *)(void *)RAW(VECTOR_ELT(d, DECL_RAW));
  if (p->magic != ZUFFI_DECL_MAGIC || p->self != (void *)p)
    return NULL;
  return p;
}

static decl *decl_of(SEXP d) {
  if (TYPEOF(d) != VECSXP || XLENGTH(d) != DECL_LEN ||
      TYPEOF(VECTOR_ELT(d, DECL_RAW)) != RAWSXP ||
      (size_t)XLENGTH(VECTOR_ELT(d, DECL_RAW)) < sizeof(decl))
    zuffi_abort("type", "not a zuffi declaration");
  decl *p = decl_raw(d);
  if (!p)
    zuffi_abort("closed", "this function was declared in another session; declare it again");
  return p;
}

SEXP zuffi_decl_lib(SEXP d) { return VECTOR_ELT(d, DECL_HANDLE); }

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
  case ZK_STRING:
  case ZK_POINTER: return &ffi_type_pointer;
  default: return NULL;
  }
}
#endif

/* Why a scalar type cannot cross by value here, or NULL if it can (D12). */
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
  size_t codes = (size_t)ntotal * sizeof(zarg);
  SEXP raw = PROTECT(Rf_allocVector(RAWSXP, (R_xlen_t)(head + types + codes)));
  memset(RAW(raw), 0, (size_t)XLENGTH(raw));
  decl *p = (decl *)(void *)RAW(raw);
  p->magic = ZUFFI_DECL_MAGIC;
  p->self = p;
#if ZUFFI_HAVE_LIBFFI
  p->atypes = (ffi_type **)(void *)(RAW(raw) + head);
#endif
  p->args = (zarg *)(void *)(RAW(raw) + head + types);
  UNPROTECT(1);
  return raw;
}

/* A position's spec from R: list(kind, code, tag, dir, elsize, size,
   layout, reason), see spec_of() in R/declare.R. */
enum { SP_KIND, SP_CODE, SP_TAG, SP_DIR, SP_ELSIZE, SP_SIZE, SP_LAYOUT, SP_REASON, SP_N };

static zarg zarg_of(SEXP spec) {
  if (TYPEOF(spec) != VECSXP || XLENGTH(spec) != SP_N)
    zuffi_abort("type", "malformed declaration");
  zarg a;
  a.kind = Rf_asInteger(VECTOR_ELT(spec, SP_KIND));
  a.code = Rf_asInteger(VECTOR_ELT(spec, SP_CODE));
  a.dir = Rf_asInteger(VECTOR_ELT(spec, SP_DIR));
  a.elsize = Rf_asInteger(VECTOR_ELT(spec, SP_ELSIZE));
  a.size = Rf_asReal(VECTOR_ELT(spec, SP_SIZE));
  if (a.kind < AK_VOID || a.kind > AK_STRUCT || a.dir < D_NONE || a.dir > D_OUT ||
      (a.kind == AK_SCALAR && (a.code < 0 || a.code >= zuffi_ntypes)) ||
      (a.kind == AK_PTR && (a.code < -1 || a.code >= zuffi_ntypes || a.elsize < 1)))
    zuffi_abort("type", "malformed declaration");
  return a;
}

#if ZUFFI_HAVE_LIBFFI
/* Struct layouts for libffi: a node is list(elements, size, align,
   offsets), each element an integer type code or a nested node; arrays
   arrive expanded into repeated elements. One raw vector holds every
   ffi_type of the tree and its element arrays. */
static size_t layout_bytes(SEXP node) {
  SEXP el = VECTOR_ELT(node, 0);
  size_t n = sizeof(ffi_type) + ((size_t)XLENGTH(el) + 1) * sizeof(ffi_type *);
  for (R_xlen_t i = 0; i < XLENGTH(el); i++)
    if (TYPEOF(VECTOR_ELT(el, i)) == VECSXP)
      n += layout_bytes(VECTOR_ELT(el, i));
  return n;
}

static ffi_type *layout_build(SEXP node, unsigned char **cur) {
  SEXP el = VECTOR_ELT(node, 0);
  R_xlen_t n = XLENGTH(el);
  ffi_type *t = (ffi_type *)(void *)*cur;
  *cur += sizeof(ffi_type);
  ffi_type **elems = (ffi_type **)(void *)*cur;
  *cur += ((size_t)n + 1) * sizeof(ffi_type *);
  t->size = 0;
  t->alignment = 0;
  t->type = FFI_TYPE_STRUCT;
  t->elements = elems;
  for (R_xlen_t i = 0; i < n; i++) {
    SEXP e = VECTOR_ELT(el, i);
    if (TYPEOF(e) == VECSXP) {
      elems[i] = layout_build(e, cur);
    } else {
      int code = Rf_asInteger(e);
      elems[i] = (code >= 0 && code < zuffi_ntypes) ? ffi_type_of(&zuffi_types[code]) : NULL;
      if (!elems[i])
        elems[i] = &ffi_type_void; /* refused by the R side's reason first */
    }
  }
  elems[n] = NULL;
  return t;
}

/* NULL when libffi lays the tree out as zuffi does; otherwise why not. */
static const char *layout_check(SEXP node, ffi_type *t, char *buf, size_t nbuf) {
  SEXP el = VECTOR_ELT(node, 0), offs = VECTOR_ELT(node, 3);
  R_xlen_t n = XLENGTH(el);
  size_t *got = (size_t *)R_alloc((size_t)(n > 0 ? n : 1), sizeof(size_t));
  if (ffi_get_struct_offsets(FFI_DEFAULT_ABI, t, got) != FFI_OK) {
    snprintf(buf, nbuf, "libffi cannot describe its layout");
    return buf;
  }
  double size = Rf_asReal(VECTOR_ELT(node, 1));
  int align = Rf_asInteger(VECTOR_ELT(node, 2));
  if ((double)t->size != size || (int)t->alignment != align) {
    snprintf(buf, nbuf, "libffi lays it out in %d bytes aligned to %d, not %.0f aligned to %d",
             (int)t->size, (int)t->alignment, size, align);
    return buf;
  }
  for (R_xlen_t i = 0; i < n; i++) {
    if ((int)got[i] != INTEGER(offs)[i]) {
      snprintf(buf, nbuf, "libffi puts member %d at offset %d, not %d", (int)i + 1,
               (int)got[i], INTEGER(offs)[i]);
      return buf;
    }
    SEXP e = VECTOR_ELT(el, i);
    if (TYPEOF(e) == VECSXP) {
      const char *r = layout_check(e, t->elements[i], buf, nbuf);
      if (r)
        return r;
    }
  }
  return NULL;
}
#endif

/* ---------------------------------------------------------------------- */
/* Callback positions and values (zuffi_callback.c)                        */

const char *zuffi_position(SEXP spec, int is_result, zarg *a, void **ffitype, SEXP keep,
                           int keepi, char *buf, size_t n) {
  *a = zarg_of(spec);
  *ffitype = NULL;
  SEXP r = VECTOR_ELT(spec, SP_REASON);
  if (r != R_NilValue) {
    snprintf(buf, n, "%s", Rf_translateCharUTF8(STRING_ELT(r, 0)));
    return buf;
  }
#if ZUFFI_HAVE_LIBFFI
  switch (a->kind) {
  case AK_VOID:
    if (!is_result)
      return "`void` is not an argument type";
    *ffitype = &ffi_type_void;
    return NULL;
  case AK_SCALAR: {
    const char *u = unsupported(a->code, is_result);
    if (u)
      return u;
    *ffitype = ffi_type_of(&zuffi_types[a->code]);
    if (!*ffitype) {
      snprintf(buf, n, "C `%s` cannot cross here", zuffi_types[a->code].name);
      return buf;
    }
    return NULL;
  }
  case AK_PTR:
    *ffitype = &ffi_type_pointer;
    return NULL;
  default: {
    SEXP node = VECTOR_ELT(spec, SP_LAYOUT);
    SEXP tr = Rf_allocVector(RAWSXP, (R_xlen_t)layout_bytes(node));
    SET_VECTOR_ELT(keep, keepi, tr);
    unsigned char *cur = RAW(tr);
    ffi_type *ft = layout_build(node, &cur);
    char why[400];
    const char *bad = layout_check(node, ft, why, sizeof why);
    if (bad) {
      snprintf(buf, n, "it cannot be passed by value: %s", bad);
      return buf;
    }
    *ffitype = ft;
    return NULL;
  }
  }
#else
  (void)is_result;
  (void)keep;
  (void)keepi;
  snprintf(buf, n, "zuffi was built without libffi: it has no target for this platform");
  return buf;
#endif
}

size_t zuffi_ret_bytes(const zarg *a) {
  size_t reg = 8;
#if ZUFFI_HAVE_LIBFFI
  reg = sizeof(ffi_arg);
#endif
  switch (a->kind) {
  case AK_VOID:
    return 0;
  case AK_STRUCT:
    return (size_t)a->size;
  case AK_PTR:
    return sizeof(void *) > reg ? sizeof(void *) : reg;
  default: {
    size_t sz = (size_t)zuffi_types[a->code].size;
    return sz > reg ? sz : reg;
  }
  }
}

SEXP zuffi_value_to_r(const void *src, const zarg *a, SEXP tag, SEXP lib, int zuint64,
                      const zwhere *w) {
  const char *t = tag == R_NilValue ? "void" : CHAR(STRING_ELT(tag, 0));
  switch (a->kind) {
  case AK_SCALAR:
    return zuffi_mem_to_r(src, a->code, 1, zuint64, 0, w);
  case AK_PTR: {
    void *p;
    memcpy(&p, src, sizeof p);
    if (!p)
      return R_NilValue;
    return zuffi_make_ptr(p, t, lib, NA_REAL, R_NilValue);
  }
  case AK_STRUCT: {
    void *addr;
    SEXP raw = PROTECT(zuffi_alloc_raw((size_t)a->size, 16, &addr));
    memcpy(addr, src, (size_t)a->size);
    SEXP out = zuffi_make_r_owned(raw, addr, t, lib, a->size);
    UNPROTECT(1);
    return out;
  }
  default:
    return R_NilValue;
  }
}

#if ZUFFI_HAVE_LIBFFI
static void check_tag(SEXP x, SEXP want_, const zwhere *w);
static void to_c(SEXP x, const zuffi_type *t, zvalue *v, const zwhere *w);

/* A scalar in a closure's result slot: libffi reads integers narrower than
   a register as a whole ffi_arg, sign- or zero-extended. */
static void write_ret(const zuffi_type *t, const zvalue *v, void *dst) {
  if ((t->kind == ZK_INT || t->kind == ZK_WIDE || t->kind == ZK_BOOL) &&
      (size_t)t->size < sizeof(ffi_arg)) {
    if (t->kind == ZK_BOOL) {
      ffi_arg r = v->b ? 1 : 0;
      memcpy(dst, &r, sizeof r);
    } else if (t->is_signed) {
      ffi_sarg r = t->size == 1 ? v->i8 : t->size == 2 ? v->i16 : v->i32;
      memcpy(dst, &r, sizeof r);
    } else {
      ffi_arg r = t->size == 1 ? v->u8 : t->size == 2 ? v->u16 : v->u32;
      memcpy(dst, &r, sizeof r);
    }
    return;
  }
  memcpy(dst, v, (size_t)t->size);
}
#endif

void zuffi_value_to_ret(SEXP x, const zarg *a, SEXP tag, void *dst, const zwhere *w) {
#if ZUFFI_HAVE_LIBFFI
  char wbuf[256];
  switch (a->kind) {
  case AK_VOID:
    if (x != R_NilValue)
      zuffi_abort("type", "%s is `void`: give NULL, not %s", WHERE(w), r_type(x));
    return;
  case AK_SCALAR: {
    const zuffi_type *t = &zuffi_types[a->code];
    zvalue v;
    memset(&v, 0, sizeof v);
    to_c(x, t, &v, w);
    write_ret(t, &v, dst);
    return;
  }
  case AK_PTR: {
    void *p = NULL;
    if (x != R_NilValue) {
      if (!zuffi_is_ptr(x))
        zuffi_abort("type", "%s must be a zuffi_ptr or NULL, not %s", WHERE(w), r_type(x));
      check_tag(x, tag, w);
      p = zuffi_ptr_get(x, w);
    }
    memcpy(dst, &p, sizeof p);
    return;
  }
  default: {
    const char *want = CHAR(STRING_ELT(tag, 0));
    if (!zuffi_is_ptr(x))
      zuffi_abort("type", "%s must be a zuffi_ptr to `%s` or a named list, not %s", WHERE(w),
                  want, r_type(x));
    if (strcmp(zuffi_ptr_tagname(x), want) != 0)
      zuffi_abort("type", "%s is a pointer to `%s`, not to `%s`", WHERE(w),
                  zuffi_ptr_tagname(x), want);
    double have = zuffi_ptr_bytes(x);
    if (!ISNAN(have) && have < a->size)
      zuffi_abort("bounds", "%s points to %.0f bytes, and `%s` needs %.0f", WHERE(w), have,
                  want, a->size);
    memcpy(dst, zuffi_ptr_get(x, w), (size_t)a->size);
    return;
  }
  }
#else
  (void)x;
  (void)a;
  (void)tag;
  (void)dst;
  (void)w;
#endif
}

/* The unexported declaration entry (roadmap Stages 2 and 3): a function's
   name; one spec per argument and then the result (spec_of() in
   R/declare.R, the form Stage 4's parser produces through ffi_declare());
   the C type names, for messages; whether it ends in `...`; whether errno
   is saved; and the library function that frees its result, if any. The
   declaration succeeds even when the function cannot be called, and
   records why (D12). */
SEXP zuffi_declare(SEXP lib, SEXP name_, SEXP specs, SEXP typenames, SEXP argnames,
                   SEXP variadic_, SEXP errno_, SEXP zuint_, SEXP libenv, SEXP owner,
                   SEXP target) {
  /* A function pointer (ffi_cast()) needs no library: its address is the
     pointer's, and a callback's pointer may belong to none. */
  int has_target = target != R_NilValue;
  if (has_target && !zuffi_is_ptr(target))
    zuffi_abort("type", "malformed declaration");
  void *handle = lib == R_NilValue && has_target ? NULL : zuffi_lib_handle(lib);
  if (!handle && !has_target)
    zuffi_abort("closed", "the library is closed");
  if (TYPEOF(name_) != STRSXP || XLENGTH(name_) != 1 || TYPEOF(specs) != VECSXP ||
      XLENGTH(specs) < 1 || TYPEOF(typenames) != STRSXP ||
      XLENGTH(typenames) != XLENGTH(specs) || TYPEOF(argnames) != STRSXP ||
      XLENGTH(argnames) != XLENGTH(specs) - 1 ||
      (TYPEOF(libenv) != ENVSXP && !(has_target && libenv == R_NilValue)) ||
      (owner != R_NilValue && (TYPEOF(owner) != STRSXP || XLENGTH(owner) != 1)))
    zuffi_abort("type", "malformed declaration");
  if (XLENGTH(specs) - 1 > 255)
    zuffi_abort("declare", "a function may have at most 255 arguments");
  int nfixed = (int)XLENGTH(specs) - 1;
  SEXP raw = PROTECT(new_decl(nfixed));
  decl *p = (decl *)(void *)RAW(raw);
  p->ret = zarg_of(VECTOR_ELT(specs, nfixed));
  p->nfixed = p->ntotal = nfixed;
  p->variadic = Rf_asLogical(variadic_) == TRUE;
  p->capture_errno = Rf_asLogical(errno_) == TRUE;
  p->zuint64 = Rf_asLogical(zuint_) == TRUE;
  for (int i = 0; i < nfixed; i++) {
    p->args[i] = zarg_of(VECTOR_ELT(specs, i));
    if (p->args[i].kind == AK_PTR && (p->args[i].dir == D_INOUT || p->args[i].dir == D_OUT))
      p->has_out = 1;
  }
  SEXP tags = PROTECT(Rf_allocVector(VECSXP, nfixed + 1));
  SEXP ftypes = PROTECT(Rf_allocVector(VECSXP, nfixed + 1));
  for (int i = 0; i <= nfixed; i++)
    SET_VECTOR_ELT(tags, i, VECTOR_ELT(VECTOR_ELT(specs, i), SP_TAG));

  const char *name = Rf_translateCharUTF8(STRING_ELT(name_, 0));
  const char *reason = NULL;
  char buf[512];
  if (!ZUFFI_HAVE_LIBFFI)
    reason = "zuffi was built without libffi: it has no target for this platform";
  /* the R side's reasons (D12), then the scalar ones */
  for (int i = 0; i <= nfixed && !reason; i++) {
    int k = i == nfixed ? nfixed : i;
    SEXP r = VECTOR_ELT(VECTOR_ELT(specs, k), SP_REASON);
    if (r != R_NilValue) {
      snprintf(buf, sizeof buf, "%s", Rf_translateCharUTF8(STRING_ELT(r, 0)));
      reason = buf;
    }
  }
  if (!reason && p->ret.kind == AK_SCALAR)
    reason = unsupported(p->ret.code, 1);
  if (!reason && p->ret.kind == AK_VOID)
    ; /* fine */
  for (int i = 0; i < nfixed && !reason; i++) {
    if (p->args[i].kind == AK_VOID)
      reason = "`void` is not an argument type";
    else if (p->args[i].kind == AK_SCALAR)
      reason = unsupported(p->args[i].code, 0);
  }
  if (!reason && p->variadic && nfixed == 0)
    reason = "a variadic function needs at least one named argument";
  if (has_target) {
    zwhere tw = {NULL, 0, "the function pointer", NULL};
    p->fn = (void (*)(void))zuffi_ptr_get(target, &tw);
  } else {
    p->fn = (void (*)(void))zuffi_symbol(handle, name);
  }
  if (!reason && !p->fn) {
    snprintf(buf, sizeof buf, "the library has no symbol `%s`", name);
    reason = buf;
  }
#if ZUFFI_HAVE_LIBFFI
  if (!reason) {
    for (int i = 0; i <= nfixed && !reason; i++) {
      zarg *a = i == nfixed ? &p->ret : &p->args[i];
      ffi_type *ft = NULL;
      if (a->kind == AK_STRUCT) {
        SEXP node = VECTOR_ELT(VECTOR_ELT(specs, i), SP_LAYOUT);
        SEXP tr = PROTECT(Rf_allocVector(RAWSXP, (R_xlen_t)layout_bytes(node)));
        SET_VECTOR_ELT(ftypes, i, tr);
        UNPROTECT(1);
        unsigned char *cur = RAW(tr);
        ft = layout_build(node, &cur);
        const char *why = layout_check(node, ft, buf, sizeof buf);
        if (why) {
          char tmp[512];
          snprintf(tmp, sizeof tmp, "C `%s` cannot be passed by value: %s",
                   CHAR(STRING_ELT(typenames, i)), why);
          snprintf(buf, sizeof buf, "%s", tmp);
          reason = buf;
        }
      } else if (a->kind == AK_PTR) {
        ft = &ffi_type_pointer;
      } else if (a->kind == AK_VOID) {
        ft = &ffi_type_void;
      } else {
        ft = ffi_type_of(&zuffi_types[a->code]);
      }
      if (i == nfixed)
        p->rtype = ft;
      else
        p->atypes[i] = ft;
    }
  }
  if (!reason && !p->variadic) {
    ffi_status st = ffi_prep_cif(&p->cif, FFI_DEFAULT_ABI, (unsigned)nfixed, p->rtype,
                                 p->atypes);
    if (st != FFI_OK) {
      snprintf(buf, sizeof buf, "libffi cannot prepare this signature (status %d)", (int)st);
      reason = buf;
    }
  }
#endif

  SEXP out = PROTECT(Rf_allocVector(VECSXP, DECL_LEN));
  SET_VECTOR_ELT(out, DECL_RAW, raw);
  SET_VECTOR_ELT(out, DECL_HANDLE, lib);
  SET_VECTOR_ELT(out, DECL_NAME, name_);
  if (reason)
    SET_VECTOR_ELT(out, DECL_REASON, Rf_ScalarString(Rf_mkCharCE(reason, CE_UTF8)));
  if (p->variadic) {
    SEXP cache = PROTECT(R_NewEnv(R_EmptyEnv, FALSE, 0));
    SET_VECTOR_ELT(out, DECL_CACHE, cache);
    UNPROTECT(1);
  }
  SET_VECTOR_ELT(out, DECL_ARGNAMES, argnames);
  SET_VECTOR_ELT(out, DECL_TAGS, tags);
  SET_VECTOR_ELT(out, DECL_FFITYPES, ftypes);
  SET_VECTOR_ELT(out, DECL_LIB, libenv);
  SET_VECTOR_ELT(out, DECL_OWNER, owner);
  SET_VECTOR_ELT(out, DECL_TYPENAMES, typenames);
  SET_VECTOR_ELT(out, DECL_TARGET, target);
  UNPROTECT(4);
  return out;
}

SEXP zuffi_decl_reason(SEXP d) {
  decl_of(d);
  return VECTOR_ELT(d, DECL_REASON);
}

/* NULL when the declaration can free a pointer: one pointer argument,
   not variadic, callable, a scalar, pointer or void result. */
const char *zuffi_free_fn_problem(SEXP d) {
  decl *p = decl_raw(d);
  if (!p)
    return "it is not a function declared in this session";
  if (VECTOR_ELT(d, DECL_REASON) != R_NilValue)
    return "it cannot be called";
  if (p->variadic || p->nfixed != 1 || p->args[0].kind != AK_PTR)
    return "a free function takes exactly one pointer argument";
  if (p->ret.kind == AK_STRUCT)
    return "a free function cannot return a struct by value";
  if (!zuffi_lib_handle(VECTOR_ELT(d, DECL_HANDLE)))
    return "its library is closed";
  return NULL;
}

/* The pointee type a free function's argument names ("void" for any). */
SEXP zuffi_free_fn_tag(SEXP d) {
  return VECTOR_ELT(VECTOR_ELT(d, DECL_TAGS), 0);
}

/* Call a free function on `addr`, from a finaliser or ffi_free(): no R
   allocation and no error. ffi_own() checked the declaration. A callback
   it reaches runs outside any call, whatever frame is current (#71). */
void zuffi_call_free(SEXP d, void *addr) {
#if ZUFFI_HAVE_LIBFFI
  decl *p = decl_raw(d);
  if (!p || !p->fn || !zuffi_lib_handle(VECTOR_ELT(d, DECL_HANDLE)))
    return;
  zvalue rv;
  void *a = addr;
  void *av[1] = {&a};
  zuffi_outside o;
  int *calls = zuffi_lib_calls(VECTOR_ELT(d, DECL_HANDLE));
  if (calls)
    (*calls)++;
  zuffi_outside_enter(&o);
  ffi_call(&p->cif, p->fn, &rv, av);
  zuffi_outside_leave(&o);
  if (calls)
    (*calls)--;
#else
  (void)d;
  (void)addr;
#endif
}

/* For the UniFFI runtime (zuffi_uniffi.c), which converts its own values
   and calls through a declaration's prepared cif. */

/* 1 when the declaration can be called now: made in this session, with no
   reason against it, its symbol found and its library open. No allocation
   and no error: finalisers call it. */
int zuffi_decl_ok(SEXP d) {
  decl *p = decl_raw(d);
  return p && p->fn && !p->variadic && VECTOR_ELT(d, DECL_REASON) == R_NilValue &&
         zuffi_lib_handle(VECTOR_ELT(d, DECL_HANDLE)) != NULL;
}

/* The call itself, with argument pointers of the declared types. The caller
   checked zuffi_decl_ok() and the signature. No allocation and no error.
   It is not a frame: a callback it reaches runs outside any call (#71). */
void zuffi_decl_invoke(SEXP d, void *rvalue, void **avalues) {
#if ZUFFI_HAVE_LIBFFI
  decl *p = decl_raw(d);
  zuffi_outside o;
  int *calls = zuffi_lib_calls(VECTOR_ELT(d, DECL_HANDLE));
  if (calls)
    (*calls)++;
  zuffi_outside_enter(&o);
  ffi_call(&p->cif, p->fn, rvalue, avalues);
  zuffi_outside_leave(&o);
  if (calls)
    (*calls)--;
#else
  (void)d;
  (void)rvalue;
  (void)avalues;
#endif
}

/* The positions of a declaration, for the UniFFI runtime's signature
   check (R/uniffi.R): list(kind, code, size), one element per argument and
   then the result, kinds as AK_*; NULL for a variadic function. */
SEXP zuffi_decl_signature(SEXP d) {
  decl *p = decl_of(d);
  if (p->variadic)
    return R_NilValue;
  int n = p->nfixed + 1;
  const char *names[] = {"kind", "code", "size", ""};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  SEXP kind = Rf_allocVector(INTSXP, n);
  SET_VECTOR_ELT(out, 0, kind);
  SEXP code = Rf_allocVector(INTSXP, n);
  SET_VECTOR_ELT(out, 1, code);
  SEXP size = Rf_allocVector(REALSXP, n);
  SET_VECTOR_ELT(out, 2, size);
  for (int i = 0; i < n; i++) {
    const zarg *a = i < p->nfixed ? &p->args[i] : &p->ret;
    INTEGER(kind)[i] = a->kind;
    INTEGER(code)[i] = a->code;
    REAL(size)[i] = a->size;
  }
  UNPROTECT(1);
  return out;
}

/* ---------------------------------------------------------------------- */
/* Calls                                                                   */

static void check_callable(SEXP d, decl *p, const char *fun) {
  SEXP reason = VECTOR_ELT(d, DECL_REASON);
  if (reason != R_NilValue) {
    const char *r = CHAR(STRING_ELT(reason, 0));
    const char *cls = !ZUFFI_HAVE_LIBFFI ? "target"
                      : strncmp(r, "the library has no symbol", 25) == 0 ? "symbol"
                                                                          : "unsupported";
    zuffi_abort(cls, "`%s()` cannot be called: %s", fun, r);
  }
  SEXP target = VECTOR_ELT(d, DECL_TARGET);
  if (target != R_NilValue) {
    /* the pointer it came from: freed, or restored from a saved session */
    zwhere w = {NULL, 0, "the function pointer", NULL};
    p->fn = (void (*)(void))zuffi_ptr_get(target, &w);
    if (VECTOR_ELT(d, DECL_HANDLE) == R_NilValue)
      return;
  }
  if (!zuffi_lib_handle(VECTOR_ELT(d, DECL_HANDLE)))
    zuffi_abort("closed", "`%s()` cannot be called: its library is closed", fun);
}

static const char *fun_name(SEXP d);

void zuffi_decl_require(SEXP d) {
  decl *p = decl_of(d);
  check_callable(d, p, fun_name(d));
}

#if ZUFFI_HAVE_LIBFFI
/* A zuffi_ptr given where a pointer to `want` is declared: `void` takes any
   pointer; otherwise the tags must be equal (§4.4). */
static void check_tag(SEXP x, SEXP want_, const zwhere *w) {
  char wbuf[256];
  const char *want = want_ == R_NilValue ? "void" : CHAR(STRING_ELT(want_, 0));
  const char *have = zuffi_ptr_tagname(x);
  if (strcmp(want, "void") != 0 && strcmp(want, have) != 0)
    zuffi_abort("type", "%s is a pointer to `%s`, not to `%s`; convert it with ffi_cast()",
                WHERE(w), have, want);
}

/* The element count an ffi_out() length gives. */
static R_xlen_t out_length(SEXP x, const zwhere *w) {
  char wbuf[256];
  double n;
  if (TYPEOF(x) == INTSXP && XLENGTH(x) == 1 && INTEGER(x)[0] != NA_INTEGER)
    n = INTEGER(x)[0];
  else if (TYPEOF(x) == REALSXP && XLENGTH(x) == 1 && !ISNAN(REAL(x)[0]))
    n = REAL(x)[0];
  else
    zuffi_abort("type", "%s: the length of an out buffer must be one whole number", WHERE(w));
  if (n < 0 || n != trunc(n) || n > 4503599627370496.0)
    zuffi_abort("range", "%s: %.17g is not a length for an out buffer", WHERE(w), n);
  return (R_xlen_t)n;
}

/* Does an R vector have the C element type's layout, so C can read it in
   place? double, int (and logical, which R stores as int), and bytes. */
static int same_layout(SEXP x, const zarg *a) {
  if (a->code < 0)
    return TYPEOF(x) == RAWSXP && a->elsize == 1; /* void * */
  const zuffi_type *t = &zuffi_types[a->code];
  switch (TYPEOF(x)) {
  case REALSXP: return t->kind == ZK_DOUBLE && !Rf_isObject(x);
  case INTSXP:
  case LGLSXP: return t->kind == ZK_INT && t->size == 4 && t->is_signed && !Rf_isObject(x);
  case RAWSXP: return t->kind == ZK_INT && t->size == 1 && !(t->is_signed && strcmp(t->name, "char") != 0);
  default: return 0;
  }
}

/* A variable in one frame, or R_UnboundValue. */
static SEXP var_in(SEXP env, SEXP sym) {
#if R_VERSION >= R_Version(4, 5, 0)
  return R_getVarEx(sym, env, FALSE, R_UnboundValue);
#else
  return Rf_findVarInFrame(env, sym);
#endif
}

static SEXP closure_env(SEXP f) {
#if R_VERSION >= R_Version(4, 5, 0)
  return R_ClosureEnv(f);
#else
  return CLOENV(f);
#endif
}

/* Every argument converted, then the call, then the result (§4.1). */
typedef struct {
  int index;
  void *buf;
  R_xlen_t n;
  SEXP given; /* a zuffi_ptr given for an inout buffer, returned as is */
  int as_ptr; /* an out buffer of structs or pointers, in keep[index] */
} zout;

/* An out buffer whose elements have no R vector form (structs, unions,
   pointers): it comes back as an r_owned zuffi_ptr to its `len` elements
   (#69), so it is R memory from the start. */
static int out_as_ptr(const zarg *a, SEXP tag) {
  return a->code < 0 && tag != R_NilValue && strcmp(CHAR(STRING_ELT(tag, 0)), "void") != 0;
}

static const char *rtag_of(SEXP tags, int i) {
  SEXP t = VECTOR_ELT(tags, i);
  return t == R_NilValue ? "void" : CHAR(STRING_ELT(t, 0));
}

static SEXP do_call(SEXP d, decl *p, ffi_cif *cif, const zarg *args, SEXP fixed, SEXP var,
                    const char *fun) {
  char wbuf[256];
  int n = p->nfixed + (var == R_NilValue ? 0 : (int)XLENGTH(var));
  SEXP argnames = VECTOR_ELT(d, DECL_ARGNAMES);
  SEXP tags = VECTOR_ELT(d, DECL_TAGS);
  /* R_alloc() aligns to 8 bytes; a zvalue holds an __int128 and needs 16
     on x86-64 (UBSan, misaligned member access). */
  const uintptr_t align = (uintptr_t)_Alignof(zvalue);
  char *raw = R_alloc((size_t)(n > 0 ? n : 1) * sizeof(zvalue) + (size_t)align - 1, 1);
  zvalue *vals = (zvalue *)(void *)(((uintptr_t)raw + align - 1) & ~(align - 1));
  void **av = (void **)R_alloc((size_t)(n > 0 ? n : 1), sizeof(void *));
  zout *outs = (zout *)R_alloc((size_t)(n > 0 ? n : 1), sizeof(zout));
  int nout = 0;
  /* the raw vectors of out buffers returned as pointers */
  SEXP keep = PROTECT(Rf_allocVector(VECSXP, n > 0 ? n : 1));

  /* The free function of an owned result, found and checked before the
     call, so that nothing is left unowned by a failure after it. */
  SEXP freedecl = R_NilValue;
  if (VECTOR_ELT(d, DECL_OWNER) != R_NilValue) {
    SEXP fname = VECTOR_ELT(d, DECL_OWNER);
    const char *fn = CHAR(STRING_ELT(fname, 0));
    SEXP f = var_in(VECTOR_ELT(d, DECL_LIB), Rf_installChar(STRING_ELT(fname, 0)));
    SEXP fd = R_NilValue;
    if (TYPEOF(f) == CLOSXP)
      fd = var_in(closure_env(f), Rf_install(".zuffi_decl"));
    if (fd == R_UnboundValue || fd == R_NilValue)
      zuffi_abort("declare", "`%s()` returns memory freed by `%s()`, which is not declared",
                  fun, fn);
    const char *why = zuffi_free_fn_problem(fd);
    if (why)
      zuffi_abort("declare", "`%s()` cannot free the result of `%s()`: %s", fn, fun, why);
    freedecl = fd;
  }
  PROTECT(freedecl);

  for (int i = 0; i < n; i++) {
    zwhere w = {fun, i + 1, NULL, NULL};
    SEXP x;
    if (i < p->nfixed) {
      w.arg = CHAR(STRING_ELT(argnames, i));
      x = VECTOR_ELT(fixed, i);
    } else {
      x = VECTOR_ELT(VECTOR_ELT(var, i - p->nfixed), 0);
    }
    const zarg *a = &args[i];
    av[i] = &vals[i];
    if (a->kind == AK_SCALAR) {
      to_c(x, &zuffi_types[a->code], &vals[i], &w);
      continue;
    }
    if (a->kind == AK_STRUCT) {
      SEXP want = VECTOR_ELT(tags, i);
      if (!zuffi_is_ptr(x))
        zuffi_abort("type", "%s must be a zuffi_ptr to `%s` or a named list, not %s", WHERE(&w),
                    CHAR(STRING_ELT(want, 0)), r_type(x));
      if (strcmp(zuffi_ptr_tagname(x), CHAR(STRING_ELT(want, 0))) != 0)
        zuffi_abort("type", "%s is a pointer to `%s`, not to `%s`", WHERE(&w),
                    zuffi_ptr_tagname(x), CHAR(STRING_ELT(want, 0)));
      double have = zuffi_ptr_bytes(x);
      if (!ISNAN(have) && have < a->size)
        zuffi_abort("bounds", "%s points to %.0f bytes, and `%s` needs %.0f", WHERE(&w), have,
                    CHAR(STRING_ELT(want, 0)), a->size);
      av[i] = zuffi_ptr_get(x, &w); /* libffi copies the struct from here */
      continue;
    }
    /* AK_PTR */
    if (a->dir == D_OUT) {
      R_xlen_t len = out_length(x, &w);
      size_t bytes = (size_t)len * (size_t)a->elsize;
      int as_ptr = out_as_ptr(a, VECTOR_ELT(tags, i));
      void *buf;
      if (as_ptr) {
        /* aligned to the lowest set bit of the element size, which a
           multiple of the type's alignment is at least aligned to */
        size_t al = (size_t)a->elsize & (~(size_t)a->elsize + 1);
        SET_VECTOR_ELT(keep, i, zuffi_alloc_raw(bytes, al, &buf));
      } else {
        buf = R_alloc(bytes ? bytes : 1, 1);
        memset(buf, 0, bytes ? bytes : 1);
      }
      vals[i].p = buf;
      outs[nout].index = i;
      outs[nout].buf = buf;
      outs[nout].n = len;
      outs[nout].given = R_NilValue;
      outs[nout].as_ptr = as_ptr;
      nout++;
      continue;
    }
    if (x == R_NilValue) {
      vals[i].p = NULL;
      if (a->dir == D_INOUT) {
        outs[nout].index = i;
        outs[nout].buf = NULL;
        outs[nout].n = 0;
        outs[nout].given = R_NilValue;
        outs[nout].as_ptr = 0;
        nout++;
      }
      continue;
    }
    if (zuffi_is_ptr(x)) {
      check_tag(x, VECTOR_ELT(tags, i), &w);
      vals[i].p = zuffi_ptr_get(x, &w);
      if (a->dir == D_INOUT) {
        outs[nout].index = i;
        outs[nout].buf = NULL;
        outs[nout].n = 0;
        outs[nout].given = x;
        outs[nout].as_ptr = 0;
        nout++;
      }
      continue;
    }
    if (a->dir == D_NONE)
      zuffi_abort("type", "%s is a non-const pointer, which C may write through: give a "
                  "zuffi_ptr, or declare a direction with ffi_in(), ffi_out() or ffi_inout()",
                  WHERE(&w));
    if (!Rf_isVectorAtomic(x) || TYPEOF(x) == CPLXSXP)
      zuffi_abort("type", "%s must be a vector, a zuffi_ptr or NULL, not %s", WHERE(&w),
                  r_type(x));
    if (a->code < 0 && !(a->elsize == 1 && TYPEOF(x) == RAWSXP))
      zuffi_abort("type", "%s points to a type with no R vector form: give a zuffi_ptr%s",
                  WHERE(&w), a->elsize == 1 ? " or a raw vector" : "");
    R_xlen_t len = XLENGTH(x);
    if (same_layout(x, a)) {
      if (TYPEOF(x) == INTSXP || TYPEOF(x) == LGLSXP) {
        /* NA is INT_MIN in C: always scanned (Q6). */
        const int *xi = TYPEOF(x) == INTSXP ? INTEGER(x) : LOGICAL(x);
        for (R_xlen_t k = 0; k < len; k++)
          if (xi[k] == NA_INTEGER)
            zuffi_abort("type", "%s: element %lld is NA, which C `%s` cannot represent",
                        WHERE(&w), (long long)k + 1, zuffi_types[a->code].name);
      }
      void *data = TYPEOF(x) == REALSXP ? (void *)REAL(x)
                   : TYPEOF(x) == INTSXP ? (void *)INTEGER(x)
                   : TYPEOF(x) == LGLSXP ? (void *)LOGICAL(x)
                                         : (void *)RAW(x);
      if (a->dir == D_CONST) {
        vals[i].p = len ? data : NULL;
        if (!len)
          vals[i].p = data; /* a valid address, never read */
        continue;
      }
      size_t bytes = (size_t)len * (size_t)a->elsize;
      void *buf = R_alloc(bytes ? bytes : 1, 1);
      if (bytes)
        memcpy(buf, data, bytes);
      vals[i].p = buf;
      if (a->dir == D_INOUT) {
        outs[nout].index = i;
        outs[nout].buf = buf;
        outs[nout].n = len;
        outs[nout].given = R_NilValue;
        outs[nout].as_ptr = 0;
        nout++;
      }
      continue;
    }
    if (a->code < 0)
      zuffi_abort("type", "%s must be a raw vector, a zuffi_ptr or NULL", WHERE(&w));
    /* A converted copy, element by element, exactly or with an error. */
    size_t bytes = (size_t)len * (size_t)a->elsize;
    unsigned char *buf = (unsigned char *)R_alloc(bytes ? bytes : 1, 1);
    for (R_xlen_t k = 0; k < len; k++) {
      char what[300];
      snprintf(what, sizeof what, "element %lld of %s", (long long)k + 1, WHERE(&w));
      zwhere we = {NULL, 0, what, NULL};
      zuffi_elem_to_c(x, k, a->code, buf + (size_t)k * (size_t)a->elsize, &we);
    }
    vals[i].p = buf;
    if (a->dir == D_INOUT) {
      outs[nout].index = i;
      outs[nout].buf = buf;
      outs[nout].n = len;
      outs[nout].given = R_NilValue;
      outs[nout].as_ptr = 0;
      nout++;
    }
  }

  zvalue rv;
  memset(&rv, 0, sizeof rv);
  void *rvalue = &rv;
  SEXP rraw = R_NilValue;
  if (p->ret.kind == AK_STRUCT) {
    /* libffi may store whole registers: room for 16 bytes more */
    rraw = zuffi_alloc_raw((size_t)p->ret.size + 16, 16, &rvalue);
  }
  PROTECT(rraw);
  /* A frame for callbacks that run during the call (§4.5, D13): one that
     R jumps out of returns its default to the library, and the jump is
     continued here, once the library's frames have returned. */
  zuffi_frame frame;
  zuffi_frame_enter(&frame);
  /* ffi_close() is refused while the library's code is on the stack */
  int *calls = zuffi_lib_calls(VECTOR_ELT(d, DECL_HANDLE));
  if (calls)
    (*calls)++;
  if (p->capture_errno) {
#if defined(_WIN32)
    SetLastError(0);
#endif
    errno = 0;
  }
  ffi_call(cif, p->fn, rvalue, av);
  if (p->capture_errno) {
    saved_errno = errno;
#if defined(_WIN32)
    saved_last_error = (double)GetLastError();
#endif
  }
  if (calls)
    (*calls)--;
  int failed = zuffi_frame_leave(&frame);
  if (failed) {
    /* An owned result still gets its owner, so its finaliser frees it; the
       call's other temporaries are R's and go with the jump. */
    if (p->ret.kind == AK_PTR && freedecl != R_NilValue && rv.p) {
      SEXP res = PROTECT(zuffi_make_ptr(rv.p, rtag_of(tags, p->nfixed), VECTOR_ELT(d, DECL_LIB),
                                        NA_REAL, R_NilValue));
      zuffi_ptr_own_with(res, freedecl);
      UNPROTECT(1);
    }
    if (failed == 1)
      zuffi_frame_continue(&frame);
    zuffi_abort("callback", "`%s()`: a callback could not run R code here, and returned its "
                "default", fun);
  }

  /* The result first, owned before anything else can fail (§4.4). */
  zwhere w = {fun, 0, NULL, NULL};
  SEXP res;
  SEXP lib = VECTOR_ELT(d, DECL_LIB);
  SEXP rtag = VECTOR_ELT(tags, p->nfixed);
  switch (p->ret.kind) {
  case AK_PTR:
    if (!rv.p) {
      res = R_NilValue;
    } else {
      res = zuffi_make_ptr(rv.p, rtag == R_NilValue ? "void" : CHAR(STRING_ELT(rtag, 0)), lib,
                           NA_REAL, R_NilValue);
      if (freedecl != R_NilValue) {
        PROTECT(res);
        zuffi_ptr_own_with(res, freedecl);
        UNPROTECT(1);
      }
    }
    break;
  case AK_STRUCT:
    res = zuffi_make_r_owned(rraw, rvalue, CHAR(STRING_ELT(rtag, 0)), lib, p->ret.size);
    break;
  case AK_VOID:
    res = R_NilValue;
    break;
  default:
    res = to_r(&rv, &zuffi_types[p->ret.code], p->zuint64, &w);
  }
  if (!p->has_out) {
    UNPROTECT(3);
    return res;
  }
  PROTECT(res);
  SEXP out = PROTECT(Rf_allocVector(VECSXP, nout + 1));
  SEXP nms = PROTECT(Rf_allocVector(STRSXP, nout + 1));
  SET_VECTOR_ELT(out, 0, res);
  SET_STRING_ELT(nms, 0, Rf_mkChar("value"));
  for (int k = 0; k < nout; k++) {
    int i = outs[k].index;
    const zarg *a = &args[i];
    zwhere wo = {fun, i + 1, CHAR(STRING_ELT(argnames, i)), NULL};
    SET_STRING_ELT(nms, k + 1, STRING_ELT(argnames, i));
    if (outs[k].given != R_NilValue) {
      SET_VECTOR_ELT(out, k + 1, outs[k].given);
      continue;
    }
    if (!outs[k].buf) {
      continue; /* NULL given: NULL back */
    }
    if (outs[k].as_ptr) {
      SET_VECTOR_ELT(out, k + 1,
                     zuffi_make_r_owned(VECTOR_ELT(keep, i), outs[k].buf, rtag_of(tags, i), lib,
                                        (double)outs[k].n * (double)a->elsize));
      continue;
    }
    int as_raw = a->code < 0 || (zuffi_types[a->code].size == 1 &&
                                 zuffi_types[a->code].kind == ZK_INT &&
                                 (!zuffi_types[a->code].is_signed ||
                                  strcmp(zuffi_types[a->code].name, "char") == 0));
    int code = a->code < 0 ? zuffi_type_code("unsigned char") : a->code;
    char what[300];
    snprintf(what, sizeof what, "%s", where_text(&wo, wbuf, sizeof wbuf));
    zwhere we = {NULL, 0, what, NULL};
    SET_VECTOR_ELT(out, k + 1,
                   zuffi_mem_to_r(outs[k].buf, code, outs[k].n, p->zuint64, as_raw, &we));
  }
  Rf_setAttrib(out, R_NamesSymbol, nms);
  UNPROTECT(6);
  return out;
}
#endif

static const char *fun_name(SEXP d) {
  return Rf_translateCharUTF8(STRING_ELT(VECTOR_ELT(d, DECL_NAME), 0));
}

SEXP zuffi_call(SEXP d, SEXP args) {
  zuffi_thread_check();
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
  zuffi_thread_check();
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
  SEXP cache = VECTOR_ELT(d, DECL_CACHE);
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
    q->args = (zarg *)(void *)(RAW(raw) + sizeof(decl) + (size_t)ntotal * sizeof(ffi_type *));
    q->ntotal = ntotal;
    for (int i = 0; i < ntotal; i++) {
      if (i < p->nfixed) {
        q->args[i] = p->args[i];
        q->atypes[i] = p->atypes[i];
        continue;
      }
      zarg a = {AK_SCALAR, INTEGER(VECTOR_ELT(VECTOR_ELT(var, i - p->nfixed), 1))[0], D_NONE,
                0, 0};
      q->args[i] = a;
      q->atypes[i] = ffi_type_of(&zuffi_types[a.code]);
      if (!q->atypes[i])
        zuffi_abort("unsupported", "`%s()`: C `%s` cannot be passed here", fun,
                    zuffi_types[a.code].name);
    }
    ffi_status st = ffi_prep_cif_var(&q->cif, FFI_DEFAULT_ABI, (unsigned)p->nfixed,
                                     (unsigned)ntotal, p->rtype, q->atypes);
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
