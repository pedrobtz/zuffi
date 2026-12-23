/* Callbacks: R functions as C function pointers (design §4.5, D6, D11,
   D13), through libffi's closure API.

   A callback is a zuffi_ptr (an external pointer tagged zuffi_ptr) whose
   address is the closure's code, whose tag is its signature, and whose
   ownership state is OWN_CALLBACK. Its PS_FREE slot holds a list (K_*): a
   raw vector with the zcb below (the cif, the argument descriptions and
   the default result, in memory R never moves), the R function, the tags
   and struct layouts of its positions, the default value and the last
   result. The closure is freed by the finaliser, or by ffi_free(); one
   made with `lib =` is preserved until ffi_free() frees it, or until an
   ffi_close() with `unload = TRUE` leaves the library unloaded (D17):
   otherwise the library's code stays loaded and may call it, so it
   lives until R exits.

   Three rules hold whenever the library calls one:

   - Off R's main thread it touches no R at all: it writes its default
     result, records its name for the next call from R to report
     (zuffi_thread_check()), and returns (D6).
   - On the main thread, its R code runs under R_UnwindProtect(). A jump
     (an error, an interrupt, a restart, a `return` to an outer function)
     stops at that point: the cleanup longjmps back into the handler, whose
     frame is below the library's, and the handler writes the default and
     returns to the library normally. The jump is held in the foreign
     call's frame (zuffi_frame), later callbacks of that call return the
     default without running R, and the call continues the jump with
     R_ContinueUnwind() once the library has returned (D13). No R jump ever
     crosses a frame of libffi or of the library.
   - Outside any foreign call zuffi made (from a finaliser, say) there is
     nothing to continue the jump into: an error becomes a warning, any
     other jump is dropped, and the default is returned. */
#include "zuffi.h"

#include <setjmp.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

#if defined(_WIN32)
#include <windows.h>
#else
#include <pthread.h>
#endif

#if ZUFFI_HAVE_LIBFFI
#include <ffi.h>
#endif

/* Set by a test (zuffi_test_closure_fail()): the next closures cannot be
   allocated, as on a system that refuses executable memory. */
int zuffi_closure_fail_flag = 0;

/* ---------------------------------------------------------------------- */
/* Threads (D6)                                                            */

#if defined(_WIN32)
static DWORD main_thread;
static int on_main_thread(void) { return GetCurrentThreadId() == main_thread; }
#else
static pthread_t main_thread;
static int on_main_thread(void) { return pthread_equal(pthread_self(), main_thread); }
#endif

void zuffi_callback_init(void) {
#if defined(_WIN32)
  main_thread = GetCurrentThreadId();
#else
  main_thread = pthread_self();
#endif
}

/* The first callback called from another thread since the last report:
   0 none, 1 being written, 2 ready. Written by any thread, read on the
   main one. */
static atomic_int report_state = 0;
static char report_text[400];

typedef struct zcb zcb;
static void report_thread(const zcb *c);

void zuffi_thread_check(void) {
  if (atomic_load(&report_state) != 2)
    return;
  char text[sizeof report_text];
  memcpy(text, report_text, sizeof text);
  atomic_store(&report_state, 0);
  zuffi_abort("thread", "%s was called from a thread other than R's main thread, where it "
              "cannot run R code; it returned its default value there", text);
}

/* ---------------------------------------------------------------------- */
/* Frames and held jumps (D13)                                             */

static zuffi_frame *current = NULL;
/* Outside a frame entered from inside one (zuffi_outside_enter()): that
   frame, which a callback with no continuation token reports to, so the
   call around it still raises once it returns. */
static zuffi_frame *reports = NULL;
/* How many callbacks are running R code, nested; each uses the
   continuation token at its depth in `pool`, made ahead of time, so that
   a callback never allocates before its R code is protected. */
static int hdepth = 0;
static SEXP pool = NULL;

static void reserve(int need) {
  int have = pool ? LENGTH(pool) : 0;
  int filled = 1;
  for (int i = 0; i < have && i < need; i++)
    if (VECTOR_ELT(pool, i) == R_NilValue)
      filled = 0;
  if (need <= have && filled)
    return;
  int len = have > 4 ? have : 4;
  while (len < need)
    len *= 2;
  SEXP np = PROTECT(Rf_allocVector(VECSXP, len));
  for (int i = 0; i < len; i++) {
    SEXP t = i < have ? VECTOR_ELT(pool, i) : R_NilValue;
    if (t == R_NilValue)
      t = R_MakeUnwindCont();
    SET_VECTOR_ELT(np, i, t);
  }
  R_PreserveObject(np);
  if (pool)
    R_ReleaseObject(pool);
  pool = np;
  UNPROTECT(1);
}

void zuffi_frame_enter(zuffi_frame *f) {
  reserve(hdepth + 2);
  f->prev = current;
  f->failed = 0;
  f->slot = -1;
  f->cont = R_NilValue;
  current = f;
}

int zuffi_frame_leave(zuffi_frame *f) {
  current = f->prev;
  if (f->failed == 1) {
    /* The held token leaves the pool: protected here until the jump
       continues, and its slot refilled. A callback that runs meanwhile
       (a finaliser's) finds no token there and does not run R. */
    PROTECT(f->cont);
    SET_VECTOR_ELT(pool, f->slot, R_NilValue);
    SET_VECTOR_ELT(pool, f->slot, R_MakeUnwindCont());
  }
  return f->failed;
}

void zuffi_frame_continue(zuffi_frame *f) {
  R_ContinueUnwind(f->cont);
}

void zuffi_outside_enter(zuffi_outside *o) {
  o->current = current;
  o->reports = reports;
  if (current)
    reports = current;
  current = NULL;
}

void zuffi_outside_leave(const zuffi_outside *o) {
  current = o->current;
  reports = o->reports;
}

/* ---------------------------------------------------------------------- */
/* The callback object                                                     */

enum { K_RAW, K_FUN, K_TAGS, K_FFITYPES, K_DEFAULT, K_LAST, K_N };

struct zcb {
#if ZUFFI_HAVE_LIBFFI
  ffi_cif cif;
  ffi_closure *closure;
  ffi_type *rtype;
  ffi_type **atypes;
#endif
  void *code;
  zarg *args;
  zarg ret;
  unsigned char *dflt; /* the default result, as the closure writes it */
  size_t retbytes;
  int nargs, zuint64, running, tied, live;
  SEXP obj; /* the callback; protected while it runs */
  char name[160];
  char sig[200];
};

static void report_thread(const zcb *c) {
  int expected = 0;
  if (atomic_compare_exchange_strong(&report_state, &expected, 1)) {
    snprintf(report_text, sizeof report_text, "callback `%s` (%s)", c->name, c->sig);
    atomic_store(&report_state, 2);
  }
}

static SEXP slots(SEXP x) { return R_ExternalPtrProtected(x); }
static int *state(SEXP x) { return INTEGER(VECTOR_ELT(slots(x), PS_STATE)); }
static SEXP keep_of(SEXP x) { return VECTOR_ELT(slots(x), PS_FREE); }

int zuffi_is_callback(SEXP x) {
  return zuffi_is_ptr(x) && TYPEOF(keep_of(x)) == VECSXP && XLENGTH(keep_of(x)) == K_N &&
         TYPEOF(VECTOR_ELT(keep_of(x), K_RAW)) == RAWSXP;
}

static zcb *cb_of(SEXP x) {
  if (!zuffi_is_callback(x))
    return NULL;
  zcb *c = (zcb *)(void *)RAW(VECTOR_ELT(keep_of(x), K_RAW));
  return c->obj == x ? c : NULL; /* NULL for one restored from a saved session */
}

/* Free the closure and clear the pointer: no allocation, no error. */
static void release(zcb *c, SEXP x) {
#if ZUFFI_HAVE_LIBFFI
  if (c->closure) {
    ffi_closure_free(c->closure);
    c->closure = NULL;
  }
#endif
  if (c->live) {
    zuffi_live_add(-1);
    c->live = 0;
  }
  state(x)[0] = OWN_FREED;
  R_ClearExternalPtr(x);
}

static void cb_finalise(SEXP x) {
  zcb *c = cb_of(x);
  if (c)
    release(c, x);
}

/* ffi_free() of a callback: now, unless it is running. */
void zuffi_callback_free(SEXP x) {
  zcb *c = cb_of(x);
  if (!c)
    zuffi_abort("closed", "the callback was saved in another session and points nowhere now");
  if (c->running)
    zuffi_abort("busy", "callback `%s` is running and cannot be freed until it returns",
                c->name);
  if (c->tied) {
    c->tied = 0;
    R_ReleaseObject(x);
  }
  release(c, x);
}

/* lib = : preserved until ffi_close() unties it (tie = FALSE), which it
   does only once the library has left the process (#57). */
SEXP zuffi_callback_tie(SEXP x, SEXP tie) {
  zcb *c = cb_of(x);
  if (!c)
    zuffi_abort("type", "not a callback of this session");
  int want = Rf_asLogical(tie) == TRUE;
  if (want && !c->tied && c->live) {
    R_PreserveObject(x);
    c->tied = 1;
  } else if (!want && c->tied) {
    c->tied = 0;
    R_ReleaseObject(x);
  }
  return R_NilValue;
}

SEXP zuffi_callback_info(SEXP x) {
  const char *names[] = {"name", "signature", "running", "tied", "live", ""};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  zcb *c = cb_of(x);
  if (c) {
    SET_VECTOR_ELT(out, 0, Rf_ScalarString(Rf_mkCharCE(c->name, CE_UTF8)));
    SET_VECTOR_ELT(out, 1, Rf_ScalarString(Rf_mkCharCE(c->sig, CE_UTF8)));
    SET_VECTOR_ELT(out, 2, Rf_ScalarInteger(c->running));
    SET_VECTOR_ELT(out, 3, Rf_ScalarLogical(c->tied));
    SET_VECTOR_ELT(out, 4, Rf_ScalarLogical(c->live));
  }
  UNPROTECT(1);
  return out;
}

/* ---------------------------------------------------------------------- */
/* Running one                                                             */

#if ZUFFI_HAVE_LIBFFI
typedef struct {
  zcb *c;
  void *ret;
  void **args;
  int failed_outside;
  jmp_buf jb;
} zrun;

/* The arguments to R, the R function, its result back to C: everything
   that can allocate or raise, under R_UnwindProtect(). The result reaches
   the library's slot only once it has converted whole. */
static SEXP run_body(void *d) {
  zrun *r = (zrun *)d;
  zcb *c = r->c;
  SEXP keep = keep_of(c->obj);
  SEXP tags = VECTOR_ELT(keep, K_TAGS);
  SEXP lib = VECTOR_ELT(slots(c->obj), PS_LIB);
  SEXP call = PROTECT(Rf_allocVector(LANGSXP, (R_xlen_t)c->nargs + 1));
  SETCAR(call, VECTOR_ELT(keep, K_FUN));
  SEXP a = CDR(call);
  char what[400];
  for (int i = 0; i < c->nargs; i++, a = CDR(a)) {
    snprintf(what, sizeof what, "argument %d of callback `%s`", i + 1, c->name);
    zwhere w = {NULL, 0, what, NULL};
    SETCAR(a, zuffi_value_to_r(r->args[i], &c->args[i], VECTOR_ELT(tags, i), lib, c->zuint64,
                               &w));
  }
  SEXP v = PROTECT(Rf_eval(call, R_GlobalEnv));
  snprintf(what, sizeof what, "the result of callback `%s`", c->name);
  zwhere w = {NULL, 0, what, NULL};
  unsigned char *tmp = (unsigned char *)R_alloc(c->retbytes ? c->retbytes : 1, 1);
  zuffi_value_to_ret(v, &c->ret, VECTOR_ELT(tags, c->nargs), tmp, &w);
  /* a string or pointer result must outlive the call: kept until the next */
  SET_VECTOR_ELT(keep, K_LAST, v);
  memcpy(r->ret, tmp, c->retbytes);
  UNPROTECT(2);
  return R_NilValue;
}

static SEXP warn_outside(SEXP cond, void *d) {
  zrun *r = (zrun *)d;
  r->failed_outside = 1;
  SEXP ns = PROTECT(R_FindNamespace(Rf_mkString("zuffi")));
  SEXP fun = PROTECT(Rf_findFun(Rf_install("callback_warn"), ns));
  SEXP name = PROTECT(Rf_ScalarString(Rf_mkCharCE(r->c->name, CE_UTF8)));
  SEXP call = PROTECT(Rf_lang3(fun, cond, name));
  Rf_eval(call, ns);
  UNPROTECT(4);
  return R_NilValue;
}

/* Outside any foreign call: an error becomes a warning (§4.5). */
static SEXP run_outside(void *d) {
  return R_tryCatchError(run_body, d, warn_outside, d);
}

static void run_clean(void *d, Rboolean jump) {
  if (jump)
    longjmp(((zrun *)d)->jb, 1);
}

static void run_r(zcb *c, void *ret, void **args, zuffi_frame *f, SEXP cont) {
  zrun r;
  r.c = c;
  r.ret = ret;
  r.args = args;
  r.failed_outside = 0;
  const void *vmax = vmaxget();
  int depth = hdepth;
  PROTECT(c->obj);
  hdepth = depth + 1;
  c->running++;
  if (setjmp(r.jb)) {
    /* R started a jump; it stopped at R_UnwindProtect(), whose frame was
       above this one, and the library's frames are below. */
    hdepth = depth;
    c->running--;
    vmaxset(vmax);
    memcpy(ret, c->dflt, c->retbytes);
    if (f) {
      f->failed = 1;
      f->slot = depth;
      f->cont = cont;
    }
    UNPROTECT(1);
    return;
  }
  R_UnwindProtect(f ? run_body : run_outside, &r, run_clean, &r, cont);
  hdepth = depth;
  c->running--;
  vmaxset(vmax);
  if (r.failed_outside)
    memcpy(ret, c->dflt, c->retbytes);
  UNPROTECT(1);
}

static void cb_handler(ffi_cif *cif, void *ret, void **args, void *ud) {
  (void)cif;
  zcb *c = (zcb *)ud;
  if (!on_main_thread()) {
    report_thread(c);
    memcpy(ret, c->dflt, c->retbytes);
    return;
  }
  zuffi_frame *f = current;
  if (f && f->failed) { /* the first failure wins (D13) */
    memcpy(ret, c->dflt, c->retbytes);
    return;
  }
  SEXP cont = pool && hdepth < LENGTH(pool) ? VECTOR_ELT(pool, hdepth) : R_NilValue;
  if (cont == R_NilValue) {
    /* nowhere to hold a jump: R does not run, and the call around says so
       when it returns (outside a frame, the one it was entered from) */
    memcpy(ret, c->dflt, c->retbytes);
    zuffi_frame *r = f ? f : reports;
    if (r && !r->failed)
      r->failed = 2;
    return;
  }
  run_r(c, ret, args, f, cont);
}
#endif

/* ---------------------------------------------------------------------- */
/* Making one                                                              */

static SEXP callback_class(void) {
  static SEXP cls = NULL;
  if (!cls) {
    cls = Rf_allocVector(STRSXP, 2);
    R_PreserveObject(cls);
    SET_STRING_ELT(cls, 0, Rf_mkChar("zuffi_callback"));
    SET_STRING_ELT(cls, 1, Rf_mkChar("zuffi_ptr"));
  }
  return cls;
}

static void copy_text(char *dst, size_t n, SEXP x) {
  const char *s = TYPEOF(x) == STRSXP && XLENGTH(x) == 1 && STRING_ELT(x, 0) != NA_STRING
                      ? Rf_translateCharUTF8(STRING_ELT(x, 0))
                      : "";
  snprintf(dst, n, "%s", s);
}

/* ffi_callback()'s native half: `specs` and `typenames` as for
   zuffi_declare(), one per argument and then the result; `default_` the
   default result or NULL for zero; `lib` the handle whose types the
   pointers it receives use, or NULL. */
SEXP zuffi_callback_new(SEXP fun, SEXP specs, SEXP typenames, SEXP default_, SEXP zuint_,
                        SEXP lib, SEXP name_, SEXP sig_) {
#if !ZUFFI_HAVE_LIBFFI
  (void)fun; (void)specs; (void)typenames; (void)default_; (void)zuint_; (void)lib;
  (void)name_; (void)sig_;
  zuffi_abort("target", "zuffi was built without libffi: it has no target for this "
              "platform, and cannot make callbacks");
#else
  if (!Rf_isFunction(fun) || TYPEOF(specs) != VECSXP || XLENGTH(specs) < 1 ||
      TYPEOF(typenames) != STRSXP || XLENGTH(typenames) != XLENGTH(specs) ||
      (lib != R_NilValue && TYPEOF(lib) != ENVSXP))
    zuffi_abort("type", "malformed callback");
  int n = (int)XLENGTH(specs) - 1;
  char name[160];
  char sig[200];
  copy_text(name, sizeof name, name_);
  copy_text(sig, sizeof sig, sig_);

  SEXP keep = PROTECT(Rf_allocVector(VECSXP, K_N));
  SEXP tags = Rf_allocVector(VECSXP, n + 1);
  SET_VECTOR_ELT(keep, K_TAGS, tags);
  SEXP ftypes = Rf_allocVector(VECSXP, n + 1);
  SET_VECTOR_ELT(keep, K_FFITYPES, ftypes);
  SET_VECTOR_ELT(keep, K_FUN, fun);
  zarg *za = (zarg *)R_alloc((size_t)n + 1, sizeof(zarg));
  ffi_type **ft = (ffi_type **)R_alloc((size_t)n + 1, sizeof(ffi_type *));
  for (int i = 0; i <= n; i++) {
    SEXP spec = VECTOR_ELT(specs, i);
    if (TYPEOF(spec) != VECSXP || XLENGTH(spec) < 3)
      zuffi_abort("type", "malformed callback");
    SET_VECTOR_ELT(tags, i, VECTOR_ELT(spec, 2)); /* SP_TAG */
    char buf[512];
    void *t = NULL;
    const char *why = zuffi_position(spec, i == n, &za[i], &t, ftypes, i, buf, sizeof buf);
    if (why) {
      if (i == n)
        zuffi_abort("unsupported", "callback `%s` cannot return C `%s`: %s", name,
                    CHAR(STRING_ELT(typenames, i)), why);
      zuffi_abort("unsupported", "callback `%s` cannot take C `%s` (argument %d): %s", name,
                  CHAR(STRING_ELT(typenames, i)), i + 1, why);
    }
    ft[i] = (ffi_type *)t;
  }
  size_t retbytes = zuffi_ret_bytes(&za[n]);
  size_t head = sizeof(zcb);
  size_t total = head + (size_t)n * sizeof(ffi_type *) + (size_t)n * sizeof(zarg) + 16 +
                 retbytes;
  SEXP raw = Rf_allocVector(RAWSXP, (R_xlen_t)total);
  SET_VECTOR_ELT(keep, K_RAW, raw);
  memset(RAW(raw), 0, total);
  zcb *c = (zcb *)(void *)RAW(raw);
  c->atypes = (ffi_type **)(void *)(RAW(raw) + head);
  c->args = (zarg *)(void *)(RAW(raw) + head + (size_t)n * sizeof(ffi_type *));
  uintptr_t d = (uintptr_t)(RAW(raw) + head + (size_t)n * (sizeof(ffi_type *) + sizeof(zarg)));
  c->dflt = (unsigned char *)((d + 15) & ~(uintptr_t)15);
  for (int i = 0; i < n; i++) {
    c->args[i] = za[i];
    c->atypes[i] = ft[i];
  }
  c->ret = za[n];
  c->rtype = ft[n];
  c->nargs = n;
  c->retbytes = retbytes;
  c->zuint64 = Rf_asLogical(zuint_) == TRUE;
  memcpy(c->name, name, sizeof c->name);
  memcpy(c->sig, sig, sizeof c->sig);
  ffi_status st = ffi_prep_cif(&c->cif, FFI_DEFAULT_ABI, (unsigned)n, c->rtype, c->atypes);
  if (st != FFI_OK)
    zuffi_abort("unsupported", "callback `%s`: libffi cannot prepare this signature (status %d)",
                name, (int)st);
  /* the default, checked as a result is */
  if (default_ != R_NilValue || za[n].kind == AK_VOID) {
    zwhere w = {NULL, 0, "`default`", NULL};
    zuffi_value_to_ret(default_, &c->ret, VECTOR_ELT(tags, n), c->dflt, &w);
  }
  SET_VECTOR_ELT(keep, K_DEFAULT, default_);

  SEXP x = PROTECT(zuffi_make_ptr(NULL, sig, lib, NA_REAL, R_NilValue));
  SEXP s = slots(x);
  SET_VECTOR_ELT(s, PS_FREE, keep);
  state(x)[0] = OWN_CALLBACK;
  Rf_setAttrib(x, R_ClassSymbol, callback_class());
  c->obj = x;
  /* the finaliser first, so that nothing below leaks the closure */
  R_RegisterCFinalizerEx(x, cb_finalise, FALSE);
  void *code = NULL;
  ffi_closure *cl = zuffi_closure_fail_flag
                        ? NULL
                        : (ffi_closure *)ffi_closure_alloc(sizeof(ffi_closure), &code);
  if (!cl)
    zuffi_abort("closure", "this system refused the executable memory a callback needs "
                "(libffi's ffi_closure_alloc() failed); calls into C still work");
  c->closure = cl;
  c->live = 1;
  zuffi_live_add(1);
  if (ffi_prep_closure_loc(cl, &c->cif, cb_handler, c, code) != FFI_OK) {
    release(c, x);
    zuffi_abort("closure", "libffi could not prepare the callback's closure");
  }
  c->code = code;
  R_SetExternalPtrAddr(x, code);
  UNPROTECT(2);
  return x;
#endif
}

/* Whether a closure can be made here now (zuffi_info()). */
SEXP zuffi_closures_ok(void) {
#if ZUFFI_HAVE_LIBFFI
  if (zuffi_closure_fail_flag)
    return Rf_ScalarLogical(0);
  void *code = NULL;
  ffi_closure *cl = (ffi_closure *)ffi_closure_alloc(sizeof(ffi_closure), &code);
  if (!cl)
    return Rf_ScalarLogical(0);
  ffi_closure_free(cl);
  return Rf_ScalarLogical(1);
#else
  return Rf_ScalarLogical(0);
#endif
}
