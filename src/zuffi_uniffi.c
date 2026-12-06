/* The UniFFI runtime (design §7.1, §7.2, D9, D10): lowers R values into
   UniFFI 0.33's wire format, calls a scaffolding function through its
   ffi_cdef() declaration, reads the RustCallStatus, and lifts the result.
   Bindings (R code) hold declarations, type descriptions and thin
   wrappers; every byte is read and written here.

   The wire format (uniffi_core 0.33.0, ffi_converter_impls.rs): integers
   and floats big-endian in their own width; bool one byte, 0 or 1; a
   string or byte string an i32 length and the bytes; Option an i8 tag, 0
   or 1, and the value; a sequence or map an i32 count and the elements
   (a map's as key then value); a record its fields in order; an enum an
   i32 variant index from 1 and that variant's fields (a flat error's
   message as a string); an object its u64 handle. At the top level, a
   string is a RustBuffer holding its bytes alone, and every other
   compound type a RustBuffer holding its serialised form. Borrowed bytes
   (&[u8]) cross as ForeignBytes pointing into the raw vector.

   A call runs in three phases, so that no memory the library owns is held
   while R can jump:
     1. Every argument is checked and serialised into memory R owns
        (R_alloc). Anything that can raise an R error happens here.
     2. Object handles are cloned (the contract: Rust consumes the handle
        it is given) and patched in, RustBuffers allocated by the library
        and filled, and the function called. Nothing here touches R; a
        failure frees what was made before the error is raised.
     3. The result and any error buffer are lifted under R_UnwindProtect():
        if R jumps (an error converting, or memory), the cleanup frees the
        buffers and every object handle not yet owned by an R object. */
#include "zuffi.h"

#include <Rversion.h>

#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef struct {
  uint64_t capacity;
  uint64_t len;
  uint8_t *data;
} RustBuffer;

typedef struct {
  int32_t len;
  const uint8_t *data;
} ForeignBytes;

typedef struct {
  int8_t code;
  RustBuffer error_buf;
} RustCallStatus;

/* The contract version this runtime reads (D9; decided 2026-12-03). */
#define ZUFFI_UNIFFI_CONTRACT 33

/* Kinds of type description, as R/uniffi.R numbers them. */
enum ukind {
  UK_I8 = 1, UK_U8, UK_I16, UK_U16, UK_I32, UK_U32, UK_I64, UK_U64, UK_F32, UK_F64,
  UK_BOOL, UK_STRING, UK_BYTES, UK_BORROWED, UK_OPTION, UK_SEQ, UK_MAP, UK_RECORD,
  UK_ENUM, UK_OBJECT, UK_N
};

/* Node slots: every node is a list whose first element is its kind. */
enum { N_KIND = 0 };
enum { N_INNER = 1 };                         /* option, sequence */
enum { N_KEY = 1, N_VALUE = 2 };              /* map */
enum { N_NAME = 1, N_FIELDS = 2, N_TYPES = 3 }; /* record */
enum { N_VARIANTS = 2, N_VFIELDS = 3, N_VTYPES = 4, N_FLAVOUR = 5 }; /* enum */
enum { N_CLASS = 2, N_CLONE = 3, N_FREE = 4, N_METHODS = 5, N_RT = 6 }; /* object */
enum { FLAT_ENUM = 0, DATA_ENUM = 1, FLAT_ERROR = 2 };

/* The crate's runtime context: list(alloc, free, namespace, zuint64). */
enum { RT_ALLOC = 0, RT_FREE, RT_NS, RT_ZUINT, RT_N };

/* A function's plan, made by uniffi_fn() in R. */
enum { P_DECL = 0, P_ARGS, P_RET, P_ERR, P_RT, P_NAME, P_ARGNAMES, P_SELF, P_N };

/* An object's external pointer: its protected value is a list. */
enum { O_HANDLE = 0, O_NODE, O_STATE, O_N };
static SEXP uniffi_tag = NULL;

void zuffi_uniffi_init(void) { uniffi_tag = Rf_install("zuffi_uniffi_object"); }

static int nkind(SEXP n) { return INTEGER(VECTOR_ELT(n, N_KIND))[0]; }
static SEXP nslot(SEXP n, int i) { return VECTOR_ELT(n, i); }
static const char *nname(SEXP n) { return CHAR(STRING_ELT(nslot(n, N_NAME), 0)); }

static int is_scalar(int k) { return k >= UK_I8 && k <= UK_F64; }

static int scalar_size(int k) {
  static const int sz[] = {0, 1, 1, 2, 2, 4, 4, 8, 8, 4, 8};
  return sz[k];
}

static const char *kind_name(int k) {
  static const char *nm[] = {"", "i8", "u8", "i16", "u16", "i32", "u32", "i64", "u64",
                             "f32", "f64", "bool", "string", "bytes", "borrowed bytes",
                             "option", "sequence", "map", "record", "enum", "object"};
  return k > 0 && k < UK_N ? nm[k] : "?";
}

/* zuffi's type code for a scalar kind, bool and string (§6 conversions). */
static int ctype_code(int k) {
  static int codes[UK_N];
  static int ready = 0;
  if (!ready) {
    static const char *names[] = {"", "int8_t", "uint8_t", "int16_t", "uint16_t",
                                  "int32_t", "uint32_t", "int64_t", "uint64_t",
                                  "float", "double", "bool", "const char *"};
    for (int i = 1; i <= UK_STRING; i++)
      codes[i] = zuffi_type_code(names[i]);
    ready = 1;
  }
  return codes[k];
}

/* ---------------------------------------------------------------------- */
/* Big-endian bytes                                                        */

static void put_be(unsigned char *p, uint64_t v, int n) {
  for (int i = n - 1; i >= 0; i--) {
    p[i] = (unsigned char)(v & 0xFF);
    v >>= 8;
  }
}

static uint64_t get_be(const unsigned char *p, int n) {
  uint64_t v = 0;
  for (int i = 0; i < n; i++)
    v = (v << 8) | p[i];
  return v;
}

/* A scalar's bits from host memory of its size, and back. */
static uint64_t host_bits(const void *src, int n) {
  switch (n) {
  case 1: { uint8_t v; memcpy(&v, src, 1); return v; }
  case 2: { uint16_t v; memcpy(&v, src, 2); return v; }
  case 4: { uint32_t v; memcpy(&v, src, 4); return v; }
  default: { uint64_t v; memcpy(&v, src, 8); return v; }
  }
}

static void bits_host(uint64_t b, void *dst, int n) {
  switch (n) {
  case 1: { uint8_t v = (uint8_t)b; memcpy(dst, &v, 1); break; }
  case 2: { uint16_t v = (uint16_t)b; memcpy(dst, &v, 2); break; }
  case 4: { uint32_t v = (uint32_t)b; memcpy(dst, &v, 4); break; }
  default: memcpy(dst, &b, 8); break;
  }
}

/* ---------------------------------------------------------------------- */
/* Calls into the library, with no R                                       */

/* rustbuffer_free(); the status is ignored, as there is nothing to do. */
static void rb_free(SEXP rt, RustBuffer rb) {
  SEXP d = VECTOR_ELT(rt, RT_FREE);
  if (!rb.data || !zuffi_decl_ok(d))
    return;
  RustCallStatus st;
  memset(&st, 0, sizeof st);
  RustCallStatus *stp = &st;
  void *av[2] = {&rb, &stp};
  zuffi_decl_invoke(d, NULL, av);
}

/* Copy a status's message (a panic's string) into buf and free it. */
static void status_message(SEXP rt, RustCallStatus *st, char *buf, size_t n) {
  RustBuffer e = st->error_buf;
  size_t len = e.data ? (size_t)(e.len < n - 1 ? e.len : n - 1) : 0;
  if (len)
    memcpy(buf, e.data, len);
  buf[len] = 0;
  for (size_t i = 0; i < len; i++)
    if (buf[i] == 0)
      buf[i] = '?';
  if (!zuffi_valid_utf8((const unsigned char *)buf))
    snprintf(buf, n, "(a message that is not UTF-8)");
  rb_free(rt, e);
  st->error_buf.data = NULL;
}

/* Release one object handle through the object's free function. */
static void free_handle(SEXP onode, uint64_t h) {
  SEXP d = nslot(onode, N_FREE);
  if (!zuffi_decl_ok(d))
    return;
  RustCallStatus st;
  memset(&st, 0, sizeof st);
  RustCallStatus *stp = &st;
  void *av[2] = {&h, &stp};
  zuffi_decl_invoke(d, NULL, av);
  if (st.code != 0)
    rb_free(nslot(onode, N_RT), st.error_buf);
}

/* ---------------------------------------------------------------------- */
/* Objects                                                                 */

static SEXP sym_handle(void) {
  static SEXP s = NULL;
  if (!s)
    s = Rf_install(".zuffi_handle");
  return s;
}

static SEXP sym_methods(void) {
  static SEXP s = NULL;
  if (!s)
    s = Rf_install(".zuffi_methods");
  return s;
}

static void obj_release(SEXP xp, int finalising) {
  SEXP st = R_ExternalPtrProtected(xp);
  if (TYPEOF(st) != VECSXP || XLENGTH(st) != O_N)
    return;
  int *s = INTEGER(VECTOR_ELT(st, O_STATE));
  if (s[0] != 1)
    return;
  /* a forked child releases nothing: its parent owns the object */
  if (finalising && s[1] != zuffi_getpid())
    return;
  uint64_t h;
  memcpy(&h, RAW(VECTOR_ELT(st, O_HANDLE)), 8);
  SEXP node = VECTOR_ELT(st, O_NODE);
  s[0] = 0;
  R_ClearExternalPtr(xp);
  SEXP fd = nslot(node, N_FREE);
  int *owned = zuffi_lib_owned(zuffi_decl_lib(fd));
  if (owned && *owned > 0)
    (*owned)--;
  zuffi_live_add(-1);
  free_handle(node, h);
}

static void obj_finalise(SEXP xp) { obj_release(xp, 1); }

/* The R object for a handle the library gave: an environment of the
   object's class holding an external pointer, whose finaliser frees the
   handle once, in the process that received it, and not at exit (§4.4).
   The moment the finaliser owns the handle, *unowned is cleared and
   *count incremented (either may be NULL), so that a jump after it does
   not free the handle a second time. */
static SEXP wrap_object(SEXP node, uint64_t h, int *unowned, int *count) {
  SEXP st = PROTECT(Rf_allocVector(VECSXP, O_N));
  SEXP raw = Rf_allocVector(RAWSXP, 8);
  SET_VECTOR_ELT(st, O_HANDLE, raw);
  memcpy(RAW(raw), &h, 8);
  SET_VECTOR_ELT(st, O_NODE, node);
  SEXP state = Rf_allocVector(INTSXP, 2);
  SET_VECTOR_ELT(st, O_STATE, state);
  INTEGER(state)[0] = 0;
  INTEGER(state)[1] = zuffi_getpid();
  /* the address is only a mark that the object was made in this session;
     a restored copy has NULL */
  SEXP xp = PROTECT(R_MakeExternalPtr(RAW(raw), uniffi_tag, st));
  R_RegisterCFinalizerEx(xp, obj_finalise, FALSE);
  /* from here the finaliser owns the handle: no allocation in between */
  INTEGER(state)[0] = 1;
  int *libowned = zuffi_lib_owned(zuffi_decl_lib(nslot(node, N_FREE)));
  if (libowned)
    (*libowned)++;
  zuffi_live_add(1);
  if (unowned)
    *unowned = 0;
  if (count)
    (*count)++;
  SEXP env = PROTECT(R_NewEnv(R_EmptyEnv, FALSE, 2));
  Rf_defineVar(sym_handle(), xp, env);
  Rf_defineVar(sym_methods(), nslot(node, N_METHODS), env);
  Rf_setAttrib(env, R_ClassSymbol, nslot(node, N_CLASS));
  UNPROTECT(3);
  return env;
}

static SEXP obj_xptr(SEXP x) {
  if (TYPEOF(x) != ENVSXP || !Rf_inherits(x, "uniffi_object"))
    return NULL;
#if R_VERSION >= R_Version(4, 5, 0)
  SEXP xp = R_getVarEx(sym_handle(), x, FALSE, R_UnboundValue);
#else
  SEXP xp = Rf_findVarInFrame(x, sym_handle());
#endif
  if (TYPEOF(xp) != EXTPTRSXP || R_ExternalPtrTag(xp) != uniffi_tag ||
      TYPEOF(R_ExternalPtrProtected(xp)) != VECSXP ||
      XLENGTH(R_ExternalPtrProtected(xp)) != O_N)
    return NULL;
  return xp;
}

/* The handle of a live object of the node's type, or an error. */
static uint64_t obj_handle(SEXP x, SEXP want, const char *where) {
  SEXP xp = obj_xptr(x);
  const char *wname = nname(want);
  if (!xp)
    zuffi_abort("type", "%s must be a `%s` object", where, wname);
  SEXP st = R_ExternalPtrProtected(xp);
  SEXP have = VECTOR_ELT(st, O_NODE);
  if (strcmp(CHAR(STRING_ELT(nslot(have, N_CLASS), 0)),
             CHAR(STRING_ELT(nslot(want, N_CLASS), 0))) != 0)
    zuffi_abort("type", "%s must be a `%s` object, not a `%s`", where, wname, nname(have));
  if (INTEGER(VECTOR_ELT(st, O_STATE))[0] != 1)
    zuffi_abort("freed", "%s, a `%s`, was freed", where, wname);
  if (!R_ExternalPtrAddr(xp))
    zuffi_abort("closed", "%s, a `%s`, was saved in another session and refers to nothing "
                "now", where, wname);
  SEXP hl = zuffi_decl_lib(nslot(have, N_FREE)), wl = zuffi_decl_lib(nslot(want, N_FREE));
  if (R_ExternalPtrAddr(hl) != R_ExternalPtrAddr(wl))
    zuffi_abort("type", "%s is a `%s` from another library", where, wname);
  uint64_t h;
  memcpy(&h, RAW(VECTOR_ELT(st, O_HANDLE)), 8);
  return h;
}

/* ffi_free() of a UniFFI object. */
SEXP zuffi_uniffi_free(SEXP x) {
  SEXP xp = obj_xptr(x);
  if (!xp)
    zuffi_abort("type", "not a UniFFI object");
  SEXP st = R_ExternalPtrProtected(xp);
  if (INTEGER(VECTOR_ELT(st, O_STATE))[0] != 1)
    zuffi_abort("freed", "the object was already freed");
  if (!R_ExternalPtrAddr(xp))
    zuffi_abort("closed", "the object was saved in another session and refers to nothing now");
  obj_release(xp, 0);
  return R_NilValue;
}

/* list(alive, type) for print() and the tests. */
SEXP zuffi_uniffi_object_info(SEXP x) {
  SEXP xp = obj_xptr(x);
  if (!xp)
    zuffi_abort("type", "not a UniFFI object");
  SEXP st = R_ExternalPtrProtected(xp);
  const char *names[] = {"alive", "type", "handle", ""};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  int alive = INTEGER(VECTOR_ELT(st, O_STATE))[0] == 1 && R_ExternalPtrAddr(xp);
  SET_VECTOR_ELT(out, 0, Rf_ScalarLogical(alive));
  SET_VECTOR_ELT(out, 1, nslot(VECTOR_ELT(st, O_NODE), N_NAME));
  /* the handle's bytes, little-endian, for tests that it is held whole */
  SEXP raw = Rf_allocVector(RAWSXP, 8);
  SET_VECTOR_ELT(out, 2, raw);
  uint64_t h;
  memcpy(&h, RAW(VECTOR_ELT(st, O_HANDLE)), 8);
  for (int i = 0; i < 8; i++)
    RAW(raw)[i] = (Rbyte)((h >> (8 * i)) & 0xFF);
  UNPROTECT(1);
  return out;
}

/* ---------------------------------------------------------------------- */
/* Phase 1: lowering into memory R owns                                    */

typedef struct {
  unsigned char *buf;
  size_t len, cap;
} wbuf;

/* An object handle to clone in phase 2 and where to put the clone. */
typedef struct {
  SEXP node;
  uint64_t src, got;
  int arg;    /* argument index; -1 for self */
  size_t off; /* offset in that argument's buffer; SIZE_MAX when direct */
  int cloned;
} pend;

typedef struct {
  char path[512];
  size_t plen;
  wbuf *w;
  pend *pends;
  int npend, cappend;
  int arg;
} lctx;

static void w_need(wbuf *w, size_t n) {
  if (n > SIZE_MAX - w->len)
    zuffi_abort("range", "a value too large to serialise");
  if (w->len + n <= w->cap)
    return;
  /* double, but never past what is needed by more than the doubling */
  size_t nc = w->cap ? (w->cap > SIZE_MAX / 2 ? SIZE_MAX : w->cap * 2) : 256;
  if (nc < w->len + n)
    nc = w->len + n;
  unsigned char *nb = (unsigned char *)R_alloc(nc, 1);
  if (w->len)
    memcpy(nb, w->buf, w->len);
  w->buf = nb;
  w->cap = nc;
}

static void w_be(wbuf *w, uint64_t v, int n) {
  w_need(w, (size_t)n);
  put_be(w->buf + w->len, v, n);
  w->len += (size_t)n;
}

static void w_bytes(wbuf *w, const void *p, size_t n) {
  w_need(w, n);
  if (n)
    memcpy(w->buf + w->len, p, n);
  w->len += n;
}

static size_t path_push(lctx *c, const char *fmt, ...) {
  size_t old = c->plen;
  if (c->plen < sizeof c->path - 1) {
    va_list ap;
    va_start(ap, fmt);
    int k = vsnprintf(c->path + c->plen, sizeof c->path - c->plen, fmt, ap);
    va_end(ap);
    if (k > 0)
      c->plen += (size_t)k < sizeof c->path - c->plen ? (size_t)k : sizeof c->path - 1 - c->plen;
  }
  return old;
}

static void path_pop(lctx *c, size_t old) {
  c->plen = old;
  c->path[old] = 0;
}

static void check_count(lctx *c, R_xlen_t n, const char *what) {
  if (n > INT32_MAX)
    zuffi_abort("range", "%s has %.0f %s; UniFFI's format holds at most 2^31 - 1", c->path,
                (double)n, what);
}

/* Element i of an atomic vector, converted exactly (§6), into host memory.
   Its errors name the UniFFI type, not the C one it crosses as (#51). */
static void scalar_at(lctx *c, int k, SEXP x, R_xlen_t i, void *dst) {
  zwhere w = {NULL, 0, c->path, kind_name(k)};
  zuffi_elem_to_c(x, i, ctype_code(k), dst, &w);
}

static void put_scalar(lctx *c, int k, SEXP x, R_xlen_t i) {
  unsigned char tmp[16];
  scalar_at(c, k, x, i, tmp);
  w_be(c->w, host_bits(tmp, scalar_size(k)), scalar_size(k));
}

static void put_bool(lctx *c, SEXP x, R_xlen_t i) {
  bool b;
  scalar_at(c, UK_BOOL, x, i, &b);
  w_be(c->w, b ? 1 : 0, 1);
}

static void put_string(lctx *c, SEXP x, R_xlen_t i, int top) {
  const char *s;
  scalar_at(c, UK_STRING, x, i, (void *)&s);
  size_t n = strlen(s);
  if (!top) {
    check_count(c, (R_xlen_t)n, "bytes");
    w_be(c->w, (uint64_t)n, 4);
  }
  w_bytes(c->w, s, n);
}

static void need_scalar(lctx *c, SEXP x, int k) {
  if (!Rf_isVectorAtomic(x) || XLENGTH(x) != 1)
    zuffi_abort("type", "%s must be one value for UniFFI `%s`, not %s of length %lld", c->path,
                kind_name(k), Rf_type2char(TYPEOF(x)), (long long)Rf_xlength(x));
}

static void add_pend(lctx *c, SEXP node, uint64_t h, int arg, size_t off) {
  if (c->npend == c->cappend) {
    int nc = c->cappend ? 2 * c->cappend : 8;
    pend *np = (pend *)R_alloc((size_t)nc, sizeof(pend));
    if (c->npend)
      memcpy(np, c->pends, (size_t)c->npend * sizeof(pend));
    c->pends = np;
    c->cappend = nc;
  }
  pend *p = &c->pends[c->npend++];
  p->node = node;
  p->src = h;
  p->got = 0;
  p->arg = arg;
  p->off = off;
  p->cloned = 0;
}

/* Element `name` of a named list, by exact name; R_NilValue and -1 when
   absent. More than one is an error. */
static R_xlen_t named_index(lctx *c, SEXP x, SEXP names, const char *name) {
  R_xlen_t hit = -1;
  for (R_xlen_t j = 0; j < XLENGTH(x); j++) {
    SEXP nm = STRING_ELT(names, j);
    if (nm != NA_STRING && strcmp(Rf_translateCharUTF8(nm), name) == 0) {
      if (hit >= 0)
        zuffi_abort("type", "%s names `%s` more than once", c->path, name);
      hit = j;
    }
  }
  return hit;
}

static void lower(lctx *c, SEXP node, SEXP x);

/* The fields of a record or of an enum variant, from a named list whose
   names other than `skip` must all be fields. */
static void lower_fields(lctx *c, SEXP x, SEXP fnames, SEXP ftypes, const char *what,
                         const char *skip) {
  if (TYPEOF(x) != VECSXP)
    zuffi_abort("type", "%s must be a named list for %s, not %s", c->path, what,
                Rf_type2char(TYPEOF(x)));
  SEXP names = Rf_getAttrib(x, R_NamesSymbol);
  if (XLENGTH(x) > 0 && names == R_NilValue)
    zuffi_abort("type", "%s must be a named list for %s", c->path, what);
  R_xlen_t used = 0;
  for (R_xlen_t f = 0; f < XLENGTH(fnames); f++) {
    const char *fname = CHAR(STRING_ELT(fnames, f));
    R_xlen_t j = XLENGTH(x) ? named_index(c, x, names, fname) : -1;
    if (j < 0)
      zuffi_abort("type", "%s has no `%s`, a field of %s", c->path, fname, what);
    used++;
    size_t old = path_push(c, ", field `%s`", fname);
    lower(c, VECTOR_ELT(ftypes, f), VECTOR_ELT(x, j));
    path_pop(c, old);
  }
  if (skip && XLENGTH(x))
    used += named_index(c, x, names, skip) >= 0;
  if (used != XLENGTH(x)) {
    for (R_xlen_t j = 0; j < XLENGTH(x); j++) {
      SEXP nm = STRING_ELT(names, j);
      const char *s = nm == NA_STRING ? "NA" : Rf_translateCharUTF8(nm);
      int known = skip && strcmp(s, skip) == 0;
      for (R_xlen_t f = 0; f < XLENGTH(fnames) && !known; f++)
        known = strcmp(s, CHAR(STRING_ELT(fnames, f))) == 0;
      if (!known)
        zuffi_abort("type", "%s names `%s`, which is not a field of %s", c->path, s, what);
    }
  }
}

/* The variant an enum value names: a string, or for an enum with data a
   list whose `variant` element is one. */
static int variant_of(lctx *c, SEXP node, SEXP x, SEXP *fields) {
  SEXP variants = nslot(node, N_VARIANTS);
  int flavour = INTEGER(nslot(node, N_FLAVOUR))[0];
  SEXP v = x;
  *fields = R_NilValue;
  if (TYPEOF(x) == VECSXP && flavour != FLAT_ENUM) {
    SEXP names = Rf_getAttrib(x, R_NamesSymbol);
    R_xlen_t j = names == R_NilValue ? -1 : named_index(c, x, names, "variant");
    if (j < 0)
      zuffi_abort("type", "%s must name its variant of `%s` in `variant`", c->path,
                  nname(node));
    v = VECTOR_ELT(x, j);
    *fields = x;
  }
  /* a string whatever its class (#51); a factor's values are codes */
  if (TYPEOF(v) != STRSXP || XLENGTH(v) != 1 || STRING_ELT(v, 0) == NA_STRING)
    zuffi_abort("type", "%s must be a variant of `%s`, a string%s%s", c->path, nname(node),
                flavour == FLAT_ENUM ? "" : " or a list with `variant`",
                Rf_inherits(v, "factor") ? ", not a factor; convert it with as.character()"
                                         : "");
  const char *s = Rf_translateCharUTF8(STRING_ELT(v, 0));
  for (R_xlen_t i = 0; i < XLENGTH(variants); i++)
    if (strcmp(s, CHAR(STRING_ELT(variants, i))) == 0)
      return (int)i;
  zuffi_abort("type", "%s is `%s`, which is not a variant of `%s`", c->path, s, nname(node));
}

static void lower(lctx *c, SEXP node, SEXP x) {
  int k = nkind(node);
  if (is_scalar(k)) {
    need_scalar(c, x, k);
    put_scalar(c, k, x, 0);
    return;
  }
  switch (k) {
  case UK_BOOL:
    need_scalar(c, x, k);
    put_bool(c, x, 0);
    return;
  case UK_STRING:
    need_scalar(c, x, k);
    put_string(c, x, 0, 0);
    return;
  case UK_BYTES:
    if (TYPEOF(x) != RAWSXP)
      zuffi_abort("type", "%s must be a raw vector for UniFFI `bytes`, not %s", c->path,
                  Rf_type2char(TYPEOF(x)));
    check_count(c, XLENGTH(x), "bytes");
    w_be(c->w, (uint64_t)XLENGTH(x), 4);
    w_bytes(c->w, RAW(x), (size_t)XLENGTH(x));
    return;
  case UK_OPTION:
    if (x == R_NilValue) {
      w_be(c->w, 0, 1);
    } else {
      w_be(c->w, 1, 1);
      lower(c, nslot(node, N_INNER), x);
    }
    return;
  case UK_SEQ: {
    SEXP inner = nslot(node, N_INNER);
    int ik = nkind(inner);
    R_xlen_t n = Rf_xlength(x);
    int atomic = is_scalar(ik) || ik == UK_BOOL || ik == UK_STRING;
    if (x != R_NilValue && (atomic ? !Rf_isVectorAtomic(x) : TYPEOF(x) != VECSXP))
      zuffi_abort("type", "%s must be %s for a UniFFI sequence of `%s`, not %s", c->path,
                  atomic ? "an atomic vector" : "a list", kind_name(ik),
                  Rf_type2char(TYPEOF(x)));
    check_count(c, n, "elements");
    w_be(c->w, (uint64_t)n, 4);
    for (R_xlen_t i = 0; i < n; i++) {
      size_t old = path_push(c, ", element %lld", (long long)i + 1);
      if (is_scalar(ik))
        put_scalar(c, ik, x, i);
      else if (ik == UK_BOOL)
        put_bool(c, x, i);
      else if (ik == UK_STRING)
        put_string(c, x, i, 0);
      else
        lower(c, inner, VECTOR_ELT(x, i));
      path_pop(c, old);
    }
    return;
  }
  case UK_MAP: {
    if (x != R_NilValue && TYPEOF(x) != VECSXP)
      zuffi_abort("type", "%s must be a named list for a UniFFI map, not %s", c->path,
                  Rf_type2char(TYPEOF(x)));
    R_xlen_t n = Rf_xlength(x);
    SEXP names = Rf_getAttrib(x, R_NamesSymbol);
    if (n > 0 && names == R_NilValue)
      zuffi_abort("type", "%s must be a named list for a UniFFI map", c->path);
    for (R_xlen_t i = 0; i < n; i++)
      if (STRING_ELT(names, i) == NA_STRING)
        zuffi_abort("type", "%s has an NA name, which is not a map key", c->path);
    if (n > 1) {
      R_xlen_t dup = Rf_any_duplicated(names, FALSE);
      if (dup > 0)
        zuffi_abort("type", "%s names `%s` more than once, and map keys are unique", c->path,
                    Rf_translateCharUTF8(STRING_ELT(names, dup - 1)));
    }
    check_count(c, n, "entries");
    w_be(c->w, (uint64_t)n, 4);
    for (R_xlen_t i = 0; i < n; i++) {
      size_t old = path_push(c, ", key %lld", (long long)i + 1);
      put_string(c, names, i, 0);
      path_pop(c, old);
      old = path_push(c, ", element `%s`", Rf_translateCharUTF8(STRING_ELT(names, i)));
      lower(c, nslot(node, N_VALUE), VECTOR_ELT(x, i));
      path_pop(c, old);
    }
    return;
  }
  case UK_RECORD: {
    char what[300];
    snprintf(what, sizeof what, "record `%s`", nname(node));
    lower_fields(c, x, nslot(node, N_FIELDS), nslot(node, N_TYPES), what, NULL);
    return;
  }
  case UK_ENUM: {
    SEXP fields;
    int v = variant_of(c, node, x, &fields);
    int flavour = INTEGER(nslot(node, N_FLAVOUR))[0];
    w_be(c->w, (uint64_t)v + 1, 4);
    if (flavour == FLAT_ENUM)
      return;
    if (flavour == FLAT_ERROR)
      return; /* a flat error crosses as its index alone */
    SEXP fnames = VECTOR_ELT(nslot(node, N_VFIELDS), v);
    SEXP ftypes = VECTOR_ELT(nslot(node, N_VTYPES), v);
    char what[300];
    snprintf(what, sizeof what, "`%s.%s`", nname(node),
             CHAR(STRING_ELT(nslot(node, N_VARIANTS), v)));
    if (fields == R_NilValue) {
      if (XLENGTH(fnames) > 0)
        zuffi_abort("type", "%s: %s has fields; give a list with `variant` and them", c->path,
                    what);
      return;
    }
    lower_fields(c, fields, fnames, ftypes, what, "variant");
    return;
  }
  case UK_OBJECT: {
    uint64_t h = obj_handle(x, node, c->path);
    add_pend(c, node, h, c->arg, c->w->len);
    w_be(c->w, 0, 8); /* the clone goes here in phase 2 */
    return;
  }
  default:
    zuffi_abort("unsupported", "%s: UniFFI `%s` is only an argument", c->path, kind_name(k));
  }
}

/* ---------------------------------------------------------------------- */
/* Phase 3: lifting                                                         */

typedef struct {
  const unsigned char *p;
  size_t len, pos;
  int zuint64;
  int *wrapped; /* objects whose handle an R object owns */
  char path[256];
} rctx;

static void wire_fail(rctx *r, const char *fmt, ...) {
  char msg[512];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(msg, sizeof msg, fmt, ap);
  va_end(ap);
  zuffi_abort("wire", "%s: %s at byte %lld of %lld; the library and these bindings do not "
              "agree on UniFFI's format", r->path, msg, (long long)r->pos,
              (long long)r->len);
}

static const unsigned char *r_take(rctx *r, size_t n, const char *what) {
  if (n > r->len - r->pos)
    wire_fail(r, "%s needs %llu bytes and %llu remain", what, (unsigned long long)n,
              (unsigned long long)(r->len - r->pos));
  const unsigned char *p = r->p + r->pos;
  r->pos += n;
  return p;
}

static int32_t r_len(rctx *r, const char *what) {
  int32_t n = (int32_t)(uint32_t)get_be(r_take(r, 4, what), 4);
  if (n < 0)
    wire_fail(r, "%s has length %d", what, (int)n);
  return n;
}

/* The fewest bytes a value of this type takes on the wire. */
static size_t min_size(SEXP node) {
  int k = nkind(node);
  if (is_scalar(k))
    return (size_t)scalar_size(k);
  switch (k) {
  case UK_BOOL:
  case UK_OPTION: return 1;
  case UK_STRING:
  case UK_BYTES:
  case UK_SEQ:
  case UK_MAP:
  case UK_ENUM: return 4;
  case UK_OBJECT: return 8;
  case UK_RECORD: {
    size_t n = 0;
    SEXP t = nslot(node, N_TYPES);
    for (R_xlen_t i = 0; i < XLENGTH(t); i++)
      n += min_size(VECTOR_ELT(t, i));
    return n;
  }
  default: return 0;
  }
}

static SEXP lift_string_bytes(rctx *r, const unsigned char *p, size_t n) {
  for (size_t i = 0; i < n; i++)
    if (p[i] == 0)
      zuffi_abort("encoding", "%s holds a NUL byte, which an R string cannot", r->path);
  if (n > INT32_MAX)
    zuffi_abort("range", "%s has %.0f bytes, more than an R string holds", r->path, (double)n);
  /* validated as text with a terminator, without copying twice */
  char *tmp = R_alloc(n + 1, 1);
  if (n)
    memcpy(tmp, p, n);
  tmp[n] = 0;
  if (!zuffi_valid_utf8((const unsigned char *)tmp))
    zuffi_abort("encoding", "%s is not valid UTF-8", r->path);
  return Rf_mkCharLenCE(tmp, (int)n, CE_UTF8);
}

static SEXP lift(rctx *r, SEXP node);

/* n scalars of kind k from the wire, as one R vector (§6 conversions). */
static SEXP lift_scalars(rctx *r, int k, R_xlen_t n) {
  int sz = scalar_size(k);
  if ((size_t)n > (r->len - r->pos) / (size_t)sz)
    wire_fail(r, "%lld values of `%s` need more bytes than remain", (long long)n,
              kind_name(k));
  const unsigned char *src = r_take(r, (size_t)n * (size_t)sz, kind_name(k));
  unsigned char *host = (unsigned char *)R_alloc(n ? (size_t)n : 1, (size_t)sz);
  for (R_xlen_t i = 0; i < n; i++)
    bits_host(get_be(src + (size_t)i * (size_t)sz, sz), host + (size_t)i * (size_t)sz, sz);
  zwhere w = {NULL, 0, r->path, kind_name(k)};
  return zuffi_mem_to_r(host, ctype_code(k), n, r->zuint64, 0, &w);
}

static SEXP lift_fields(rctx *r, SEXP fnames, SEXP ftypes, const char *first,
                        SEXP first_value) {
  R_xlen_t nf = XLENGTH(fnames), off = first ? 1 : 0;
  SEXP out = PROTECT(Rf_allocVector(VECSXP, nf + off));
  SEXP names = PROTECT(Rf_allocVector(STRSXP, nf + off));
  if (first) {
    SET_STRING_ELT(names, 0, Rf_mkChar(first));
    SET_VECTOR_ELT(out, 0, first_value);
  }
  for (R_xlen_t f = 0; f < nf; f++) {
    SET_STRING_ELT(names, f + off, STRING_ELT(fnames, f));
    SET_VECTOR_ELT(out, f + off, lift(r, VECTOR_ELT(ftypes, f)));
  }
  Rf_setAttrib(out, R_NamesSymbol, names);
  UNPROTECT(2);
  return out;
}

static SEXP lift(rctx *r, SEXP node) {
  int k = nkind(node);
  if (is_scalar(k))
    return lift_scalars(r, k, 1);
  switch (k) {
  case UK_BOOL: {
    unsigned b = *r_take(r, 1, "a bool");
    if (b > 1)
      wire_fail(r, "a bool is %u, not 0 or 1", b);
    return Rf_ScalarLogical((int)b);
  }
  case UK_STRING: {
    int32_t n = r_len(r, "a string");
    const unsigned char *p = r_take(r, (size_t)n, "a string");
    return Rf_ScalarString(lift_string_bytes(r, p, (size_t)n));
  }
  case UK_BYTES: {
    int32_t n = r_len(r, "bytes");
    const unsigned char *p = r_take(r, (size_t)n, "bytes");
    SEXP out = Rf_allocVector(RAWSXP, n);
    if (n)
      memcpy(RAW(out), p, (size_t)n);
    return out;
  }
  case UK_OPTION: {
    unsigned tag = *r_take(r, 1, "an option");
    if (tag > 1)
      wire_fail(r, "an option's tag is %u, not 0 or 1", tag);
    return tag ? lift(r, nslot(node, N_INNER)) : R_NilValue;
  }
  case UK_SEQ: {
    SEXP inner = nslot(node, N_INNER);
    int ik = nkind(inner);
    int32_t n = r_len(r, "a sequence");
    if (is_scalar(ik))
      return lift_scalars(r, ik, n);
    size_t ms = min_size(inner);
    if (ms && (size_t)n > (r->len - r->pos) / ms)
      wire_fail(r, "a sequence of %d needs more bytes than remain", (int)n);
    if (ik == UK_BOOL || ik == UK_STRING) {
      SEXP out = PROTECT(Rf_allocVector(ik == UK_BOOL ? LGLSXP : STRSXP, n));
      for (int32_t i = 0; i < n; i++) {
        SEXP v = lift(r, inner);
        if (ik == UK_BOOL)
          LOGICAL(out)[i] = LOGICAL(v)[0];
        else
          SET_STRING_ELT(out, i, STRING_ELT(v, 0));
      }
      UNPROTECT(1);
      return out;
    }
    SEXP out = PROTECT(Rf_allocVector(VECSXP, n));
    for (int32_t i = 0; i < n; i++)
      SET_VECTOR_ELT(out, i, lift(r, inner));
    UNPROTECT(1);
    return out;
  }
  case UK_MAP: {
    int32_t n = r_len(r, "a map");
    size_t ms = 4 + min_size(nslot(node, N_VALUE));
    if ((size_t)n > (r->len - r->pos) / ms)
      wire_fail(r, "a map of %d needs more bytes than remain", (int)n);
    SEXP out = PROTECT(Rf_allocVector(VECSXP, n));
    SEXP names = PROTECT(Rf_allocVector(STRSXP, n));
    for (int32_t i = 0; i < n; i++) {
      int32_t kn = r_len(r, "a map key");
      const unsigned char *kp = r_take(r, (size_t)kn, "a map key");
      SET_STRING_ELT(names, i, lift_string_bytes(r, kp, (size_t)kn));
      SET_VECTOR_ELT(out, i, lift(r, nslot(node, N_VALUE)));
    }
    Rf_setAttrib(out, R_NamesSymbol, names);
    UNPROTECT(2);
    return out;
  }
  case UK_RECORD:
    return lift_fields(r, nslot(node, N_FIELDS), nslot(node, N_TYPES), NULL, R_NilValue);
  case UK_ENUM: {
    SEXP variants = nslot(node, N_VARIANTS);
    int flavour = INTEGER(nslot(node, N_FLAVOUR))[0];
    int32_t v = (int32_t)(uint32_t)get_be(r_take(r, 4, "an enum"), 4);
    if (v < 1 || v > XLENGTH(variants))
      wire_fail(r, "`%s` has no variant %d", nname(node), (int)v);
    SEXP name = PROTECT(Rf_ScalarString(STRING_ELT(variants, v - 1)));
    SEXP out;
    if (flavour == FLAT_ENUM) {
      out = name;
    } else if (flavour == FLAT_ERROR) {
      SEXP fn = PROTECT(Rf_mkString("message"));
      SEXP ft = PROTECT(Rf_allocVector(VECSXP, 1));
      SEXP sn = PROTECT(Rf_allocVector(VECSXP, 1));
      SET_VECTOR_ELT(sn, 0, Rf_ScalarInteger(UK_STRING));
      SET_VECTOR_ELT(ft, 0, sn);
      out = lift_fields(r, fn, ft, "variant", name);
      UNPROTECT(3);
    } else {
      out = lift_fields(r, VECTOR_ELT(nslot(node, N_VFIELDS), v - 1),
                        VECTOR_ELT(nslot(node, N_VTYPES), v - 1), "variant", name);
    }
    UNPROTECT(1);
    return out;
  }
  case UK_OBJECT: {
    uint64_t h = get_be(r_take(r, 8, "an object handle"), 8);
    return wrap_object(node, h, NULL, r->wrapped);
  }
  default:
    wire_fail(r, "UniFFI `%s` is not a result", kind_name(k));
  }
  return R_NilValue;
}

/* Walk a buffer as lift() would and free every object handle from the
   `skip`th on, stopping where the bytes stop making sense. No R. */
static int scan_free(const unsigned char *p, size_t len, size_t *pos, SEXP node, int *count,
                     int skip) {
  int k = nkind(node);
#define TAKE(n)                                                                \
  do {                                                                         \
    if ((size_t)(n) > len - *pos)                                              \
      return 0;                                                                \
    *pos += (size_t)(n);                                                       \
  } while (0)
  if (is_scalar(k)) {
    TAKE(scalar_size(k));
    return 1;
  }
  switch (k) {
  case UK_BOOL:
    TAKE(1);
    return 1;
  case UK_STRING:
  case UK_BYTES: {
    TAKE(4);
    int32_t n = (int32_t)(uint32_t)get_be(p + *pos - 4, 4);
    if (n < 0)
      return 0;
    TAKE(n);
    return 1;
  }
  case UK_OPTION:
    TAKE(1);
    if (p[*pos - 1] == 0)
      return 1;
    if (p[*pos - 1] != 1)
      return 0;
    return scan_free(p, len, pos, nslot(node, N_INNER), count, skip);
  case UK_SEQ:
  case UK_MAP: {
    TAKE(4);
    int32_t n = (int32_t)(uint32_t)get_be(p + *pos - 4, 4);
    if (n < 0)
      return 0;
    for (int32_t i = 0; i < n; i++) {
      if (k == UK_MAP) {
        TAKE(4);
        int32_t kn = (int32_t)(uint32_t)get_be(p + *pos - 4, 4);
        if (kn < 0)
          return 0;
        TAKE(kn);
      }
      if (!scan_free(p, len, pos, nslot(node, k == UK_MAP ? N_VALUE : N_INNER), count, skip))
        return 0;
    }
    return 1;
  }
  case UK_RECORD: {
    SEXP t = nslot(node, N_TYPES);
    for (R_xlen_t i = 0; i < XLENGTH(t); i++)
      if (!scan_free(p, len, pos, VECTOR_ELT(t, i), count, skip))
        return 0;
    return 1;
  }
  case UK_ENUM: {
    TAKE(4);
    int32_t v = (int32_t)(uint32_t)get_be(p + *pos - 4, 4);
    SEXP variants = nslot(node, N_VARIANTS);
    if (v < 1 || v > XLENGTH(variants))
      return 0;
    int flavour = INTEGER(nslot(node, N_FLAVOUR))[0];
    if (flavour == FLAT_ENUM)
      return 1;
    if (flavour == FLAT_ERROR) {
      TAKE(4);
      int32_t n = (int32_t)(uint32_t)get_be(p + *pos - 4, 4);
      if (n < 0)
        return 0;
      TAKE(n);
      return 1;
    }
    SEXP t = VECTOR_ELT(nslot(node, N_VTYPES), v - 1);
    for (R_xlen_t i = 0; i < XLENGTH(t); i++)
      if (!scan_free(p, len, pos, VECTOR_ELT(t, i), count, skip))
        return 0;
    return 1;
  }
  case UK_OBJECT: {
    TAKE(8);
    uint64_t h = get_be(p + *pos - 8, 8);
    if (*count >= skip)
      free_handle(node, h);
    (*count)++;
    return 1;
  }
  default:
    return 0;
  }
#undef TAKE
}

/* ---------------------------------------------------------------------- */
/* The call                                                                */

/* One argument's storage, large enough for every direct type. */
typedef union {
  int8_t i8;
  uint8_t u8;
  int16_t i16;
  uint16_t u16;
  int32_t i32;
  uint32_t u32;
  int64_t i64;
  uint64_t u64;
  float f;
  double d;
  RustBuffer rb;
  ForeignBytes fb;
} uval;

/* The result's storage: libffi widens integer results to ffi_arg. */
typedef union {
  RustBuffer rb;
  uint64_t u64;
  int64_t i64;
  double d;
  float f;
  unsigned char bytes[32];
} uret;

/* Kinds that cross at the top level as a RustBuffer. */
static int is_buffer(int k) {
  return k == UK_STRING || k == UK_BYTES || (k >= UK_OPTION && k <= UK_ENUM);
}

/* What phase 3 must release if R jumps out of it. */
typedef struct {
  SEXP plan, rt, retnode, errnode;
  const char *fun;
  RustCallStatus st;
  uret rv;
  int ret_live;       /* rv.rb is the library's */
  int ret_handle;     /* rv.u64 is an object handle no R object owns */
  int err_live;       /* st.error_buf is the library's */
  int wrapped_ret, wrapped_err;
  int code;           /* the call status, for the caller */
  char message[512];  /* a panic's message */
} fstate;

static void release(void *data, Rboolean jump) {
  fstate *s = (fstate *)data;
  if (!jump)
    return;
  if (s->ret_handle) {
    free_handle(s->retnode, s->rv.u64);
    s->ret_handle = 0;
  }
  if (s->ret_live) {
    size_t pos = 0;
    int count = 0;
    if (s->retnode != R_NilValue && nkind(s->retnode) != UK_STRING)
      scan_free(s->rv.rb.data, (size_t)s->rv.rb.len, &pos, s->retnode, &count, s->wrapped_ret);
    rb_free(s->rt, s->rv.rb);
    s->ret_live = 0;
  }
  if (s->err_live) {
    size_t pos = 0;
    int count = 0;
    if (s->code == 1 && s->errnode != R_NilValue)
      scan_free(s->st.error_buf.data, (size_t)s->st.error_buf.len, &pos, s->errnode, &count,
                s->wrapped_err);
    rb_free(s->rt, s->st.error_buf);
    s->err_live = 0;
  }
}

static void check_buffer(rctx *r, RustBuffer rb) {
  if (rb.len > rb.capacity || (rb.len > 0 && !rb.data))
    zuffi_abort("wire", "%s: the library returned a RustBuffer of length %.0f, capacity %.0f "
                "and %s data", r->path, (double)rb.len, (double)rb.capacity,
                rb.data ? "some" : "no");
}

/* A whole buffer as a value of `node`, every byte used. */
static SEXP lift_top(rctx *r, SEXP node, RustBuffer rb) {
  check_buffer(r, rb);
  r->p = rb.data;
  r->len = (size_t)rb.len;
  r->pos = 0;
  if (nkind(node) == UK_STRING)
    return Rf_ScalarString(lift_string_bytes(r, rb.data, (size_t)rb.len));
  SEXP out = PROTECT(lift(r, node));
  if (r->pos != r->len)
    wire_fail(r, "%llu bytes are left over", (unsigned long long)(r->len - r->pos));
  UNPROTECT(1);
  return out;
}

static SEXP finish(void *data) {
  fstate *s = (fstate *)data;
  SEXP out = R_NilValue;
  int zuint64 = Rf_asLogical(VECTOR_ELT(s->rt, RT_ZUINT)) == TRUE;
  rctx r;
  memset(&r, 0, sizeof r);
  r.zuint64 = zuint64;
  if (s->code == 0) {
    snprintf(r.path, sizeof r.path, "the result of `%s()`", s->fun);
    r.wrapped = &s->wrapped_ret;
    if (s->retnode != R_NilValue) {
      int k = nkind(s->retnode);
      if (is_buffer(k)) {
        out = PROTECT(lift_top(&r, s->retnode, s->rv.rb));
        s->ret_live = 0;
        rb_free(s->rt, s->rv.rb);
        UNPROTECT(1);
      } else if (k == UK_OBJECT) {
        out = wrap_object(s->retnode, s->rv.u64, &s->ret_handle, NULL);
      } else if (k == UK_BOOL) {
        int8_t b = (int8_t)s->rv.i64;
        if (b != 0 && b != 1)
          zuffi_abort("wire", "%s: a bool is %d, not 0 or 1", r.path, (int)b);
        out = Rf_ScalarLogical(b);
      } else {
        unsigned char host[8];
        int sz = scalar_size(k);
        if (k == UK_F32)
          memcpy(host, &s->rv.f, 4);
        else
          bits_host(s->rv.u64, host, sz); /* ffi_arg holds narrower results */
        zwhere w = {NULL, 0, r.path, kind_name(k)};
        out = zuffi_mem_to_r(host, ctype_code(k), 1, zuint64, 0, &w);
      }
    }
    if (s->err_live) { /* a buffer with a success status: nothing to read */
      s->err_live = 0;
      rb_free(s->rt, s->st.error_buf);
    }
    return out;
  }
  /* an error: the result is the type's default, freed if it is a buffer */
  if (s->ret_live) {
    s->ret_live = 0;
    rb_free(s->rt, s->rv.rb);
  }
  s->ret_handle = 0;
  if (s->code == 1 && s->errnode != R_NilValue && s->err_live) {
    snprintf(r.path, sizeof r.path, "the error of `%s()`", s->fun);
    r.wrapped = &s->wrapped_err;
    out = PROTECT(lift_top(&r, s->errnode, s->st.error_buf));
    s->err_live = 0;
    rb_free(s->rt, s->st.error_buf);
    UNPROTECT(1);
    return out;
  }
  if (s->code == 2 && s->err_live) {
    s->err_live = 0;
    status_message(s->rt, &s->st, s->message, sizeof s->message);
    return R_NilValue;
  }
  if (s->err_live) {
    s->err_live = 0;
    rb_free(s->rt, s->st.error_buf);
  }
  return R_NilValue;
}

/* Raise the condition for a Rust error: uniffi_signal() in R/uniffi.R. */
static void signal_error(SEXP rt, SEXP errnode, SEXP value, const char *fun) {
  SEXP ns = PROTECT(R_FindNamespace(Rf_mkString("zuffi")));
  SEXP f = PROTECT(Rf_findFun(Rf_install("uniffi_signal"), ns));
  SEXP call = PROTECT(Rf_lang5(f, VECTOR_ELT(rt, RT_NS), nslot(errnode, N_NAME), value,
                               Rf_mkString(fun)));
  Rf_eval(call, ns);
  UNPROTECT(3);
}

static void plan_fail(void) { zuffi_abort("type", "not a UniFFI function plan"); }

SEXP zuffi_uniffi_call(SEXP plan, SEXP args, SEXP self) {
  zuffi_thread_check();
  if (TYPEOF(plan) != VECSXP || XLENGTH(plan) != P_N)
    plan_fail();
  SEXP decl = VECTOR_ELT(plan, P_DECL), argnodes = VECTOR_ELT(plan, P_ARGS);
  SEXP rt = VECTOR_ELT(plan, P_RT), selfnode = VECTOR_ELT(plan, P_SELF);
  SEXP argnames = VECTOR_ELT(plan, P_ARGNAMES);
  if (TYPEOF(argnodes) != VECSXP || TYPEOF(rt) != VECSXP || XLENGTH(rt) != RT_N ||
      TYPEOF(argnames) != STRSXP || XLENGTH(argnames) != XLENGTH(argnodes))
    plan_fail();
  const char *fun = CHAR(STRING_ELT(VECTOR_ELT(plan, P_NAME), 0));
  zuffi_decl_require(decl);
  zuffi_decl_require(VECTOR_ELT(rt, RT_ALLOC));
  zuffi_decl_require(VECTOR_ELT(rt, RT_FREE));
  int n = (int)XLENGTH(argnodes);
  if (TYPEOF(args) != VECSXP || XLENGTH(args) != n)
    zuffi_abort("type", "`%s()` takes %d arguments", fun, n);
  int has_self = selfnode != R_NilValue;

  /* Phase 1 */
  lctx c;
  memset(&c, 0, sizeof c);
  uval *vals = (uval *)R_alloc((size_t)n + 1, sizeof(uval));
  wbuf *bufs = (wbuf *)R_alloc((size_t)n + 1, sizeof(wbuf));
  memset(vals, 0, ((size_t)n + 1) * sizeof(uval));
  memset(bufs, 0, ((size_t)n + 1) * sizeof(wbuf));
  uint64_t self_h = 0;
  if (has_self) {
    snprintf(c.path, sizeof c.path, "the object of `%s()`", fun);
    c.plen = strlen(c.path);
    self_h = obj_handle(self, selfnode, c.path);
    c.arg = -1;
    add_pend(&c, selfnode, self_h, -1, SIZE_MAX);
  }
  for (int i = 0; i < n; i++) {
    SEXP node = VECTOR_ELT(argnodes, i), x = VECTOR_ELT(args, i);
    int k = nkind(node);
    snprintf(c.path, sizeof c.path, "argument %d (`%s`) of `%s()`", i + 1,
             CHAR(STRING_ELT(argnames, i)), fun);
    c.plen = strlen(c.path);
    c.arg = i;
    c.w = &bufs[i];
    if (is_scalar(k)) {
      need_scalar(&c, x, k);
      scalar_at(&c, k, x, 0, &vals[i]);
    } else if (k == UK_BOOL) {
      bool b;
      need_scalar(&c, x, k);
      scalar_at(&c, k, x, 0, &b);
      vals[i].i8 = b ? 1 : 0;
    } else if (k == UK_OBJECT) {
      add_pend(&c, node, obj_handle(x, node, c.path), i, SIZE_MAX);
    } else if (k == UK_BORROWED) {
      if (TYPEOF(x) != RAWSXP)
        zuffi_abort("type", "%s must be a raw vector for UniFFI borrowed bytes, not %s",
                    c.path, Rf_type2char(TYPEOF(x)));
      check_count(&c, XLENGTH(x), "bytes");
      vals[i].fb.len = (int32_t)XLENGTH(x);
      vals[i].fb.data = XLENGTH(x) ? RAW(x) : NULL;
    } else if (k == UK_STRING) {
      need_scalar(&c, x, k);
      put_string(&c, x, 0, 1);
    } else {
      lower(&c, node, x);
    }
  }
  fstate *s = (fstate *)R_alloc(1, sizeof(fstate));
  memset(s, 0, sizeof *s);
  s->plan = plan;
  s->rt = rt;
  s->retnode = VECTOR_ELT(plan, P_RET);
  s->errnode = VECTOR_ELT(plan, P_ERR);
  s->fun = fun;
  SEXP cont = PROTECT(R_MakeUnwindCont());

  /* Phase 2: no R from here to the call */
  char why[600] = "";
  const char *kind = NULL;
  int nrb = 0;
  for (int i = 0; i < c.npend && !kind; i++) {
    pend *p = &c.pends[i];
    SEXP cd = nslot(p->node, N_CLONE);
    if (!zuffi_decl_ok(cd)) {
      kind = "symbol";
      snprintf(why, sizeof why, "`%s` objects cannot be cloned", nname(p->node));
      break;
    }
    RustCallStatus st;
    memset(&st, 0, sizeof st);
    RustCallStatus *stp = &st;
    uret rv;
    void *av[2] = {&p->src, &stp};
    zuffi_decl_invoke(cd, &rv, av);
    if (st.code != 0) {
      char m[400];
      status_message(rt, &st, m, sizeof m);
      kind = "panic";
      snprintf(why, sizeof why, "cloning a `%s` for `%s()` failed: %s", nname(p->node), fun, m);
      break;
    }
    p->got = rv.u64;
    p->cloned = 1;
    if (p->off == SIZE_MAX) {
      if (p->arg >= 0)
        vals[p->arg].u64 = p->got;
      else
        self_h = p->got;
    } else {
      put_be(bufs[p->arg].buf + p->off, p->got, 8);
    }
  }
  for (int i = 0; i < n && !kind; i++) {
    int k = nkind(VECTOR_ELT(argnodes, i));
    if (!is_buffer(k))
      continue;
    RustCallStatus st;
    memset(&st, 0, sizeof st);
    RustCallStatus *stp = &st;
    uint64_t size = (uint64_t)bufs[i].len;
    void *av[2] = {&size, &stp};
    uret rv;
    memset(&rv, 0, sizeof rv);
    zuffi_decl_invoke(VECTOR_ELT(rt, RT_ALLOC), &rv, av);
    if (st.code != 0 || rv.rb.len < size || (size && !rv.rb.data)) {
      char m[400] = "the buffer it returned is too small";
      if (st.code != 0)
        status_message(rt, &st, m, sizeof m);
      else
        rb_free(rt, rv.rb);
      kind = "panic";
      snprintf(why, sizeof why, "allocating %.0f bytes for argument %d of `%s()` failed: %s",
               (double)size, i + 1, fun, m);
      break;
    }
    if (size)
      memcpy(rv.rb.data, bufs[i].buf, (size_t)size);
    rv.rb.len = size;
    vals[i].rb = rv.rb;
    nrb = i + 1;
  }
  if (kind) {
    for (int i = 0; i < nrb; i++)
      if (is_buffer(nkind(VECTOR_ELT(argnodes, i))))
        rb_free(rt, vals[i].rb);
    for (int i = 0; i < c.npend; i++)
      if (c.pends[i].cloned)
        free_handle(c.pends[i].node, c.pends[i].got);
    zuffi_abort(kind, "%s", why);
  }

  int nav = (has_self ? 1 : 0) + n + 1;
  void **av = (void **)R_alloc((size_t)nav, sizeof(void *));
  int a = 0;
  if (has_self)
    av[a++] = &self_h;
  for (int i = 0; i < n; i++)
    av[a++] = &vals[i];
  RustCallStatus *stp = &s->st;
  av[a++] = &stp;
  memset(&s->rv, 0, sizeof s->rv);
  zuffi_decl_invoke(decl, &s->rv, av);

  /* Phase 3 */
  s->code = s->st.code;
  if (s->retnode != R_NilValue) {
    int k = nkind(s->retnode);
    if (is_buffer(k))
      s->ret_live = s->rv.rb.data != NULL || s->code == 0;
    else if (k == UK_OBJECT)
      s->ret_handle = s->code == 0;
  }
  s->err_live = s->st.error_buf.data != NULL;
  SEXP out = PROTECT(R_UnwindProtect(finish, s, release, s, cont));
  if (s->code == 0) {
    UNPROTECT(2);
    return out;
  }
  if (s->code == 1 && s->errnode != R_NilValue)
    signal_error(rt, s->errnode, out, fun);
  if (s->code == 1)
    zuffi_abort("wire", "`%s()` reported an error, and these bindings declare none for it",
                fun);
  if (s->code == 2)
    zuffi_abort("panic", "`%s()` panicked in Rust: %s", fun,
                s->message[0] ? s->message : "(no message)");
  zuffi_abort("wire", "`%s()` returned call status %d, which UniFFI 0.33 does not define for "
              "a function that is not async", fun, (int)s->code);
  return R_NilValue;
}

/* The contract versions this runtime reads, for zuffi_info() and
   uniffi_crate(). */
SEXP zuffi_uniffi_contracts(void) {
  return Rf_ScalarInteger(ZUFFI_UNIFFI_CONTRACT);
}
