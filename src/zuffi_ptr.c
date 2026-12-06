/* zuffi_ptr: pointers with a type tag, a known size and an ownership mark
   (design §4.4, D11).

   A zuffi_ptr is an external pointer tagged `zuffi_ptr`, of class
   "zuffi_ptr", whose protected value is a list (enum ptr_slot in zuffi.h).
   Every copy of the R object is the same external pointer, so freeing it
   through one copy clears it for all.

   - borrowed: zuffi never frees it.
   - owned: a C finaliser calls the free function the user named with
     ffi_own(), once, in the process that owned it; ffi_free() calls it
     now. The free function's declaration keeps its library reachable, and
     the library's handle counts the owned pointers alive, so ffi_close()
     can refuse while any is (D11).
   - r_owned: memory in a raw vector that R's collector frees; ffi_new()
     and struct results.

   Derived pointers (ffi_cast(), struct members, elements) are borrowed and
   keep the pointer they came from reachable; when it is freed, using them
   is an error too. Finalisers do not run at exit (§4.4). */
#include "zuffi.h"

#include <math.h>
#include <stdint.h>
#include <string.h>

#if defined(_WIN32)
#include <windows.h>
#else
#include <unistd.h>
#endif

SEXP zuffi_ptr_tag = NULL;

/* Owned pointers and UniFFI objects whose finaliser has not run: while any
   is alive, zuffi's shared object stays loaded (R/zzz.R; §4.7, zumir's
   D31). */
static int live_finalisers = 0;

int zuffi_getpid(void) {
#if defined(_WIN32)
  return (int)GetCurrentProcessId();
#else
  return (int)getpid();
#endif
}

static SEXP ptr_class(void) {
  static SEXP cls = NULL;
  if (!cls) {
    cls = Rf_mkString("zuffi_ptr");
    R_PreserveObject(cls);
  }
  return cls;
}

int zuffi_is_ptr(SEXP x) {
  return TYPEOF(x) == EXTPTRSXP && R_ExternalPtrTag(x) == zuffi_ptr_tag &&
         TYPEOF(R_ExternalPtrProtected(x)) == VECSXP &&
         XLENGTH(R_ExternalPtrProtected(x)) == PS_N;
}

static SEXP slots(SEXP x) { return R_ExternalPtrProtected(x); }
static int *state(SEXP x) { return INTEGER(VECTOR_ELT(slots(x), PS_STATE)); }

static SEXP checked(SEXP x) {
  if (!zuffi_is_ptr(x))
    zuffi_abort("type", "not a zuffi_ptr");
  return x;
}

SEXP zuffi_make_ptr(void *addr, const char *tag, SEXP lib, double size, SEXP base) {
  SEXP s = PROTECT(Rf_allocVector(VECSXP, PS_N));
  SET_VECTOR_ELT(s, PS_TAG, Rf_mkString(tag));
  SET_VECTOR_ELT(s, PS_LIB, lib);
  SET_VECTOR_ELT(s, PS_SIZE, Rf_ScalarReal(size));
  SEXP st = Rf_allocVector(INTSXP, 2);
  SET_VECTOR_ELT(s, PS_STATE, st);
  INTEGER(st)[0] = OWN_BORROWED;
  INTEGER(st)[1] = zuffi_getpid();
  SET_VECTOR_ELT(s, PS_BASE, base);
  SEXP xp = PROTECT(R_MakeExternalPtr(addr, zuffi_ptr_tag, s));
  Rf_setAttrib(xp, R_ClassSymbol, ptr_class());
  UNPROTECT(2);
  return xp;
}

SEXP zuffi_make_r_owned(SEXP raw, void *addr, const char *tag, SEXP lib, double size) {
  PROTECT(raw);
  SEXP xp = PROTECT(zuffi_make_ptr(addr, tag, lib, size, R_NilValue));
  SET_VECTOR_ELT(slots(xp), PS_MEM, raw);
  state(xp)[0] = OWN_R;
  UNPROTECT(2);
  return xp;
}

SEXP zuffi_alloc_raw(size_t size, size_t align, void **addr) {
  if (align < 1)
    align = 1;
  SEXP raw = PROTECT(Rf_allocVector(RAWSXP, (R_xlen_t)(size + align)));
  memset(RAW(raw), 0, size + align);
  uintptr_t a = ((uintptr_t)RAW(raw) + align - 1) / align * align;
  *addr = (void *)a;
  UNPROTECT(1);
  return raw;
}

const char *zuffi_ptr_tagname(SEXP x) {
  return CHAR(STRING_ELT(VECTOR_ELT(slots(x), PS_TAG), 0));
}

double zuffi_ptr_bytes(SEXP x) { return REAL(VECTOR_ELT(slots(x), PS_SIZE))[0]; }

/* The address, or an error when the pointer or one it derives from was
   freed through zuffi (§4.4). */
void *zuffi_ptr_get(SEXP x, const zwhere *w) {
  for (SEXP p = x; p != R_NilValue; p = VECTOR_ELT(slots(p), PS_BASE)) {
    if (state(p)[0] != OWN_FREED)
      continue;
    char buf[256];
    const char *what = buf;
    if (!w)
      what = "the pointer";
    else if (!w->fun)
      what = w->arg;
    else if (w->arg && w->arg[0])
      snprintf(buf, sizeof buf, "argument %d (`%s`) of `%s()`", w->index, w->arg, w->fun);
    else
      snprintf(buf, sizeof buf, "argument %d of `%s()`", w->index, w->fun);
    zuffi_abort("freed", "%s was freed%s", what,
                p == x ? "" : " (the pointer it was derived from was)");
  }
  /* C's null pointers arrive as NULL, never as a zuffi_ptr: a null address
     here is a pointer restored from a saved session. */
  void *addr = R_ExternalPtrAddr(x);
  if (!addr)
    zuffi_abort("closed", "the pointer was saved in another session and points nowhere now");
  return addr;
}

/* ---------------------------------------------------------------------- */
/* Ownership                                                               */

static void finalise(SEXP xp) {
  if (!zuffi_is_ptr(xp))
    return;
  int *st = state(xp);
  if (st[0] != OWN_OWNED)
    return;
  /* a forked child releases nothing: its parent owns the resource */
  if (st[1] != zuffi_getpid())
    return;
  SEXP fd = VECTOR_ELT(slots(xp), PS_FREE);
  void *addr = R_ExternalPtrAddr(xp);
  st[0] = OWN_FREED;
  R_ClearExternalPtr(xp);
  int *owned = zuffi_lib_owned(zuffi_decl_lib(fd));
  if (owned && *owned > 0)
    (*owned)--;
  live_finalisers--;
  zuffi_call_free(fd, addr);
}

void zuffi_ptr_own_with(SEXP ptr, SEXP freedecl) {
  int *owned = zuffi_lib_owned(zuffi_decl_lib(freedecl));
  SET_VECTOR_ELT(slots(ptr), PS_FREE, freedecl);
  state(ptr)[0] = OWN_OWNED;
  state(ptr)[1] = zuffi_getpid();
  if (owned)
    (*owned)++;
  live_finalisers++;
  R_RegisterCFinalizerEx(ptr, finalise, FALSE); /* not at exit (§4.4) */
}

/* ffi_own(): mark a borrowed pointer owned by `freedecl`, a declared
   library function of one pointer argument. */
SEXP zuffi_ptr_own(SEXP x, SEXP freedecl) {
  checked(x);
  zwhere w = {NULL, 0, "the pointer", NULL};
  zuffi_ptr_get(x, &w);
  switch (state(x)[0]) {
  case OWN_OWNED:
    zuffi_abort("type", "the pointer is already owned; ffi_free() it or let it be collected");
  case OWN_R:
    zuffi_abort("type", "the pointer is memory R owns (from ffi_new() or a struct result)");
  case OWN_CALLBACK:
    zuffi_abort("type", "the pointer is a callback, which zuffi frees itself");
  default:
    break;
  }
  const char *why = zuffi_free_fn_problem(freedecl);
  if (why)
    zuffi_abort("type", "`free_fn` cannot free it: %s", why);
  SEXP want = zuffi_free_fn_tag(freedecl);
  const char *w_ = want == R_NilValue ? "void" : CHAR(STRING_ELT(want, 0));
  if (strcmp(w_, "void") != 0 && strcmp(w_, zuffi_ptr_tagname(x)) != 0)
    zuffi_abort("type", "`free_fn` takes a pointer to `%s`, and this one points to `%s`", w_,
                zuffi_ptr_tagname(x));
  zuffi_ptr_own_with(x, freedecl);
  return x;
}

/* ffi_free(): run the owner's free function now, or release R's memory;
   either way the pointer is cleared, and using it is an error. */
SEXP zuffi_ptr_free(SEXP x) {
  checked(x);
  zwhere w = {NULL, 0, "the pointer", NULL};
  zuffi_ptr_get(x, &w);
  int *st = state(x);
  switch (st[0]) {
  case OWN_BORROWED:
    zuffi_abort("type", "the pointer is borrowed: zuffi did not allocate it and frees only "
                "what it owns; mark it with ffi_own() first");
  case OWN_R:
    st[0] = OWN_FREED;
    SET_VECTOR_ELT(slots(x), PS_MEM, R_NilValue);
    R_ClearExternalPtr(x);
    return R_NilValue;
  case OWN_OWNED: {
    SEXP fd = VECTOR_ELT(slots(x), PS_FREE);
    void *addr = R_ExternalPtrAddr(x);
    st[0] = OWN_FREED;
    R_ClearExternalPtr(x);
    int *owned = zuffi_lib_owned(zuffi_decl_lib(fd));
    if (owned && *owned > 0)
      (*owned)--;
    live_finalisers--;
    zuffi_call_free(fd, addr);
    return R_NilValue;
  }
  case OWN_CALLBACK:
    zuffi_callback_free(x);
    return R_NilValue;
  default:
    return R_NilValue;
  }
}

SEXP zuffi_live_finalisers(void) { return Rf_ScalarInteger(live_finalisers); }

void zuffi_live_add(int delta) { live_finalisers += delta; }

/* ---------------------------------------------------------------------- */
/* Making and reading pointers                                             */

static const char *string1(SEXP x, const char *what) {
  if (TYPEOF(x) != STRSXP || XLENGTH(x) != 1 || STRING_ELT(x, 0) == NA_STRING)
    zuffi_abort("type", "%s must be one string", what);
  return CHAR(STRING_ELT(x, 0));
}

static double number1(SEXP x, const char *what) {
  double d = Rf_asReal(x);
  if (XLENGTH(x) != 1 || (!ISNAN(d) && (d < 0 || d != trunc(d))))
    zuffi_abort("type", "%s must be one whole number", what);
  return d;
}

/* ffi_new(): `size` zeroed bytes aligned to `align`, owned by R. */
SEXP zuffi_ptr_new(SEXP lib, SEXP tag, SEXP size_, SEXP align_) {
  double size = number1(size_, "the size");
  double align = number1(align_, "the alignment");
  if (ISNAN(size) || size < 1 || size > 4503599627370496.0)
    zuffi_abort("range", "cannot allocate %.17g bytes", size);
  if (ISNAN(align) || align < 1 || align > 4096)
    zuffi_abort("range", "bad alignment %.17g", align);
  void *addr;
  SEXP raw = PROTECT(zuffi_alloc_raw((size_t)size, (size_t)align, &addr));
  SEXP out = zuffi_make_r_owned(raw, addr, string1(tag, "the type"), lib, size);
  UNPROTECT(1);
  return out;
}

/* Bounds: `n` bytes at `offset` must lie inside a pointer of known size;
   one of unknown size is the user's responsibility (§4.4). */
static void *span(SEXP x, double offset, double n, const char *what) {
  zwhere w = {NULL, 0, what, NULL};
  void *addr = zuffi_ptr_get(x, &w);
  double size = zuffi_ptr_bytes(x);
  if (offset < 0 || (!ISNAN(size) && offset + n > size))
    zuffi_abort("bounds", "%s: bytes %.0f to %.0f are outside the %.0f the pointer points to",
                what, offset + 1, offset + n, size);
  return (unsigned char *)addr + (size_t)offset;
}

/* A borrowed pointer `offset` bytes into x, to `tag`, of `size` bytes
   (NA: the rest of x, or unknown). */
SEXP zuffi_ptr_derive(SEXP x, SEXP offset_, SEXP tag, SEXP size_) {
  checked(x);
  double offset = number1(offset_, "the offset");
  double size = Rf_asReal(size_);
  double have = zuffi_ptr_bytes(x);
  unsigned char *a = (unsigned char *)span(x, offset, ISNAN(size) ? 0 : size, "the member");
  if (ISNAN(size) && !ISNAN(have))
    size = have - offset;
  return zuffi_make_ptr(a, string1(tag, "the type"), VECTOR_ELT(slots(x), PS_LIB), size, x);
}

/* ffi_cast(): the same address as another type, keeping the known size. */
SEXP zuffi_ptr_cast(SEXP x, SEXP tag) {
  checked(x);
  zwhere w = {NULL, 0, "the pointer", NULL};
  void *addr = zuffi_ptr_get(x, &w);
  return zuffi_make_ptr(addr, string1(tag, "the type"), VECTOR_ELT(slots(x), PS_LIB),
                        zuffi_ptr_bytes(x), x);
}

static int lib_zuint(SEXP lib) {
  SEXP a = Rf_getAttrib(lib, Rf_install("int64"));
  return TYPEOF(a) == STRSXP && XLENGTH(a) == 1 && strcmp(CHAR(STRING_ELT(a, 0)), "zuint") == 0;
}

/* n values of type `code` at `offset`, as an R vector. */
SEXP zuffi_ptr_read(SEXP x, SEXP offset_, SEXP code_, SEXP n_, SEXP what_) {
  checked(x);
  const char *what = string1(what_, "what");
  int code = Rf_asInteger(code_);
  if (code < 0 || code >= zuffi_ntypes)
    zuffi_abort("type", "bad type code");
  double offset = number1(offset_, "the offset"), n = number1(n_, "the count");
  const zuffi_type *t = &zuffi_types[code];
  void *a = span(x, offset, n * t->size, what);
  zwhere w = {NULL, 0, what, NULL};
  return zuffi_mem_to_r(a, code, (R_xlen_t)n, lib_zuint(VECTOR_ELT(slots(x), PS_LIB)), 0, &w);
}

/* Write each element of `value` as type `code` from `offset` on. */
SEXP zuffi_ptr_write(SEXP x, SEXP offset_, SEXP code_, SEXP value, SEXP what_) {
  checked(x);
  const char *what = string1(what_, "what");
  int code = Rf_asInteger(code_);
  if (code < 0 || code >= zuffi_ntypes)
    zuffi_abort("type", "bad type code");
  const zuffi_type *t = &zuffi_types[code];
  if (t->kind == ZK_STRING)
    zuffi_abort("type", "%s is a `const char *`: R strings do not outlive the call, so give a "
                "zuffi_ptr to char memory instead", what);
  if (t->kind == ZK_LDOUBLE || t->kind == ZK_POINTER || t->kind == ZK_VOID)
    zuffi_abort("unsupported", "%s: C `%s` cannot be written from R here", what, t->name);
  if (!Rf_isVectorAtomic(value) && !Rf_isObject(value))
    zuffi_abort("type", "%s must be a vector, not %s", what, Rf_type2char(TYPEOF(value)));
  double offset = number1(offset_, "the offset");
  R_xlen_t n = XLENGTH(value);
  unsigned char *a = (unsigned char *)span(x, offset, (double)n * t->size, what);
  /* convert every element before writing any, so a refusal writes nothing */
  unsigned char *tmp = (unsigned char *)R_alloc((size_t)(n ? n : 1), (size_t)t->size);
  for (R_xlen_t i = 0; i < n; i++) {
    char buf[300];
    if (n == 1)
      snprintf(buf, sizeof buf, "%s", what);
    else
      snprintf(buf, sizeof buf, "element %lld of %s", (long long)i + 1, what);
    zwhere w = {NULL, 0, buf, NULL};
    zuffi_elem_to_c(value, i, code, tmp + (size_t)i * (size_t)t->size, &w);
  }
  if (n)
    memcpy(a, tmp, (size_t)n * (size_t)t->size);
  return R_NilValue;
}

/* The pointer stored at `offset`, as a borrowed zuffi_ptr to `tag`, or
   NULL. */
SEXP zuffi_ptr_read_ptr(SEXP x, SEXP offset_, SEXP tag, SEXP what_) {
  checked(x);
  const char *what = string1(what_, "what");
  double offset = number1(offset_, "the offset");
  void *a = span(x, offset, sizeof(void *), what);
  void *p;
  memcpy(&p, a, sizeof p);
  if (!p)
    return R_NilValue;
  return zuffi_make_ptr(p, string1(tag, "the type"), VECTOR_ELT(slots(x), PS_LIB), NA_REAL,
                        R_NilValue);
}

/* Store a pointer (a zuffi_ptr to `tag`, or NULL) at `offset`. */
SEXP zuffi_ptr_write_ptr(SEXP x, SEXP offset_, SEXP tag, SEXP value, SEXP what_) {
  checked(x);
  const char *what = string1(what_, "what");
  const char *want = string1(tag, "the type");
  double offset = number1(offset_, "the offset");
  void *p = NULL;
  if (value != R_NilValue) {
    if (!zuffi_is_ptr(value))
      zuffi_abort("type", "%s must be a zuffi_ptr or NULL", what);
    if (strcmp(want, "void") != 0 && strcmp(want, zuffi_ptr_tagname(value)) != 0)
      zuffi_abort("type", "%s takes a pointer to `%s`, not to `%s`", what, want,
                  zuffi_ptr_tagname(value));
    zwhere w = {NULL, 0, what, NULL};
    p = zuffi_ptr_get(value, &w);
  }
  void *a = span(x, offset, sizeof(void *), what);
  memcpy(a, &p, sizeof p);
  return R_NilValue;
}

/* Copy `n` bytes from src to x at `offset` (a struct member or value). */
SEXP zuffi_ptr_copy(SEXP x, SEXP offset_, SEXP src, SEXP n_, SEXP what_) {
  checked(x);
  checked(src);
  const char *what = string1(what_, "what");
  double offset = number1(offset_, "the offset"), n = number1(n_, "the size");
  void *from = span(src, 0, n, what);
  void *to = span(x, offset, n, what);
  memmove(to, from, (size_t)n);
  return R_NilValue;
}

/* What R needs to know about a pointer: address text, tag, size,
   ownership, library. */
SEXP zuffi_ptr_info(SEXP x) {
  checked(x);
  const char *names[] = {"address", "type", "size", "own", "lib", ""};
  static const char *owns[] = {"borrowed", "owned", "r_owned", "freed", "callback"};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  char buf[32];
  int own = state(x)[0];
  /* a pointer derived from a freed one is freed too */
  for (SEXP p = VECTOR_ELT(slots(x), PS_BASE); p != R_NilValue && own != OWN_FREED;
       p = VECTOR_ELT(slots(p), PS_BASE))
    if (state(p)[0] == OWN_FREED)
      own = OWN_FREED;
  snprintf(buf, sizeof buf, "%p", R_ExternalPtrAddr(x));
  SET_VECTOR_ELT(out, 0, Rf_mkString(own == OWN_FREED ? "freed" : buf));
  SET_VECTOR_ELT(out, 1, VECTOR_ELT(slots(x), PS_TAG));
  SET_VECTOR_ELT(out, 2, VECTOR_ELT(slots(x), PS_SIZE));
  SET_VECTOR_ELT(out, 3, Rf_mkString(owns[own]));
  SET_VECTOR_ELT(out, 4, VECTOR_ELT(slots(x), PS_LIB));
  UNPROTECT(1);
  return out;
}

/* The address as a double, exact below 2^53 (tests, and ffi_cast()'s
   checks). */
SEXP zuffi_ptr_addr_num(SEXP x) {
  checked(x);
  return Rf_ScalarReal((double)(uintptr_t)R_ExternalPtrAddr(x));
}

/* ffi_string(): bytes up to the first NUL (scanned no further than a known
   size), or exactly n bytes; as a raw vector, for R to decode. */
SEXP zuffi_ptr_bytes_at(SEXP x, SEXP n_) {
  checked(x);
  zwhere w = {NULL, 0, "the pointer", NULL};
  const unsigned char *a = (const unsigned char *)zuffi_ptr_get(x, &w);
  double size = zuffi_ptr_bytes(x);
  size_t len;
  if (n_ == R_NilValue) {
    size_t limit = ISNAN(size) ? SIZE_MAX : (size_t)size;
    len = 0;
    while (len < limit && a[len])
      len++;
    if (len == limit && !ISNAN(size))
      zuffi_abort("bounds", "no NUL byte in the %.0f bytes the pointer points to; give `n`",
                  size);
  } else {
    double n = number1(n_, "`n`");
    if (ISNAN(n))
      zuffi_abort("type", "`n` must be one whole number");
    if (!ISNAN(size) && n > size)
      zuffi_abort("bounds", "%.0f bytes asked for, and the pointer points to %.0f", n, size);
    if (n > 4503599627370496.0)
      zuffi_abort("range", "`n` is too large");
    len = (size_t)n;
  }
  SEXP out = PROTECT(Rf_allocVector(RAWSXP, (R_xlen_t)len));
  if (len)
    memcpy(RAW(out), a, len);
  UNPROTECT(1);
  return out;
}

/* Bytes to one string: UTF-8 validated, or Latin-1 converted to UTF-8.
   No NUL may be inside. */
SEXP zuffi_bytes_string(SEXP raw, SEXP latin1_) {
  if (TYPEOF(raw) != RAWSXP)
    zuffi_abort("type", "expected bytes");
  int latin1 = Rf_asLogical(latin1_) == TRUE;
  R_xlen_t n = XLENGTH(raw);
  const unsigned char *b = RAW(raw);
  for (R_xlen_t i = 0; i < n; i++)
    if (b[i] == 0)
      zuffi_abort("encoding", "byte %lld is NUL, which an R string cannot hold; use "
                  "encoding = \"raw\"", (long long)i + 1);
  char *s;
  if (latin1) {
    s = R_alloc((size_t)n * 2 + 1, 1);
    size_t k = 0;
    for (R_xlen_t i = 0; i < n; i++) {
      if (b[i] < 0x80) {
        s[k++] = (char)b[i];
      } else {
        s[k++] = (char)(0xC0 | (b[i] >> 6));
        s[k++] = (char)(0x80 | (b[i] & 0x3F));
      }
    }
    s[k] = 0;
  } else {
    s = R_alloc((size_t)n + 1, 1);
    if (n)
      memcpy(s, b, (size_t)n);
    s[n] = 0;
    if (!zuffi_valid_utf8((const unsigned char *)s))
      zuffi_abort("encoding", "the bytes are not valid UTF-8; give the encoding, or "
                  "encoding = \"raw\"");
  }
  return Rf_ScalarString(Rf_mkCharCE(s, CE_UTF8));
}
