/* zuffi_info()'s native half, the classed-error helper, and the function
   libffi's abort() is mapped to (design §4.8). */
#include "zuffi.h"

#include <stdarg.h>
#include <stdio.h>

#if ZUFFI_HAVE_LIBFFI
#include <ffi.h>
#endif

void zuffi_abort(const char *cls, const char *fmt, ...) {
  char msg[1024];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(msg, sizeof msg, fmt, ap);
  va_end(ap);
  SEXP ns = PROTECT(R_FindNamespace(Rf_mkString("zuffi")));
  SEXP fun = PROTECT(Rf_findFun(Rf_install("zuffi_abort_c"), ns));
  SEXP m = PROTECT(Rf_ScalarString(Rf_mkCharCE(msg, CE_UTF8)));
  SEXP c = PROTECT(Rf_mkString(cls));
  SEXP call = PROTECT(Rf_lang3(fun, m, c));
  Rf_eval(call, ns);
  UNPROTECT(5);
  Rf_error("%s", msg); /* not reached: zuffi_abort_c() always signals */
}

/* libffi calls abort() on paths it treats as unreachable; fficonfig.h maps
   those calls here, in C and in assembly. R CMD check then finds no abort
   symbol, and reaching one is an R error rather than the end of the
   process. */
void zuffi_libffi_abort(void) {
  Rf_error("libffi reached a path it treats as unreachable");
}

SEXP zuffi_native_info(void) {
  const char *names[] = {"libffi", "target", ""};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
#if ZUFFI_HAVE_LIBFFI
  SET_VECTOR_ELT(out, 0, Rf_mkString(ffi_get_version()));
  SET_VECTOR_ELT(out, 1, Rf_mkString(ZUFFI_LIBFFI_TARGET));
#else
  SET_VECTOR_ELT(out, 0, Rf_ScalarString(NA_STRING));
  SET_VECTOR_ELT(out, 1, Rf_ScalarString(NA_STRING));
#endif
  UNPROTECT(1);
  return out;
}

SEXP zuffi_has_target(void) { return Rf_ScalarLogical(ZUFFI_HAVE_LIBFFI); }
