/* The declaration parser's R side (design §4.2): a type table per library
   handle, held in an external pointer, and what a parse changed, as R
   lists for R/cdef.R to bind. The parser itself (zuffi_cdef.c) has no R
   in it.

   Memory the parser allocates is always owned by an external pointer
   before anything here can raise an R error, so an error frees it through
   the finaliser instead of leaking it. */
#include "zuffi.h"
#include "zuffi_cdef.h"

#include <string.h>

static SEXP cdef_tag(void) { return Rf_install("zuffi_cdef"); }

static void table_finalizer(SEXP xp) {
  zc_table *t = R_ExternalPtrAddr(xp);
  if (t) {
    zc_free(t);
    R_ClearExternalPtr(xp);
  }
}

static void export_finalizer(SEXP xp) {
  zc_export *x = R_ExternalPtrAddr(xp);
  if (x) {
    zc_export_free(x);
    R_ClearExternalPtr(xp);
  }
}

static void free_finalizer(SEXP xp) {
  void *p = R_ExternalPtrAddr(xp);
  if (p) {
    free(p);
    R_ClearExternalPtr(xp);
  }
}

/* An external pointer that frees what it is given, made before the thing
   it will hold. */
static SEXP owner(R_CFinalizer_t fin) {
  SEXP xp = PROTECT(R_MakeExternalPtr(NULL, cdef_tag(), R_NilValue));
  R_RegisterCFinalizerEx(xp, fin, FALSE);
  UNPROTECT(1);
  return xp;
}

static zc_table *table_of(SEXP xp) {
  if (TYPEOF(xp) != EXTPTRSXP || R_ExternalPtrTag(xp) != cdef_tag())
    zuffi_abort("type", "not a zuffi type table");
  zc_table *t = R_ExternalPtrAddr(xp);
  if (!t)
    zuffi_abort("closed", "the library's type table is gone: a handle restored from a saved "
                          "session must be opened again with ffi_dlopen()");
  return t;
}

SEXP zuffi_cdef_new(void) {
  SEXP xp = PROTECT(owner(table_finalizer));
  zc_table *t = zc_new();
  if (!t)
    zuffi_abort("declare", "out of memory");
  R_SetExternalPtrAddr(xp, t);
  UNPROTECT(1);
  return xp;
}

static void text_of(SEXP text, const char **s, size_t *n) {
  if (TYPEOF(text) != STRSXP || XLENGTH(text) != 1 || STRING_ELT(text, 0) == NA_STRING)
    zuffi_abort("type", "the declarations must be one string");
  *s = CHAR(STRING_ELT(text, 0));
  *n = (size_t)LENGTH(STRING_ELT(text, 0));
}

static SEXP parse_error(const zc_error *err) {
  const char *names[] = {"error", "line", "column", ""};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  SET_VECTOR_ELT(out, 0, Rf_mkString(err->msg));
  SET_VECTOR_ELT(out, 1, Rf_ScalarInteger(err->line));
  SET_VECTOR_ELT(out, 2, Rf_ScalarInteger(err->column));
  UNPROTECT(1);
  return out;
}

static SEXP str_or_null(const char *s) { return s ? Rf_mkString(s) : R_NilValue; }

/* A named character vector of field or parameter types. */
static SEXP fields_of(const zc_xentry *e) {
  SEXP types = PROTECT(Rf_allocVector(STRSXP, e->nfields));
  SEXP names = PROTECT(Rf_allocVector(STRSXP, e->nfields));
  for (int i = 0; i < e->nfields; i++) {
    SET_STRING_ELT(types, i, Rf_mkChar(e->fields[i].type));
    SET_STRING_ELT(names, i, Rf_mkChar(e->fields[i].name));
  }
  Rf_setAttrib(types, R_NamesSymbol, names);
  UNPROTECT(2);
  return types;
}

static SEXP entry_of(const zc_xentry *e) {
  switch (e->kind) {
  case ZC_X_AGG: {
    const char *names[] = {"kind", "name", "reason", "size", "align", "packed",
                           "fields", "offsets", "byvalue", ""};
    SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
    SET_VECTOR_ELT(out, 0, Rf_mkString(e->is_union ? "union" : "struct"));
    SET_VECTOR_ELT(out, 1, Rf_mkString(e->name));
    SET_VECTOR_ELT(out, 2, str_or_null(e->reason));
    SET_VECTOR_ELT(out, 3, Rf_ScalarReal(e->size));
    SET_VECTOR_ELT(out, 4, Rf_ScalarReal(e->align));
    SET_VECTOR_ELT(out, 5, Rf_ScalarLogical(e->packed));
    SET_VECTOR_ELT(out, 6, fields_of(e));
    SEXP offs = Rf_allocVector(REALSXP, e->nfields);
    SET_VECTOR_ELT(out, 7, offs);
    for (int i = 0; i < e->nfields; i++)
      REAL(offs)[i] = e->fields[i].offset;
    SET_VECTOR_ELT(out, 8, str_or_null(e->byvalue));
    UNPROTECT(1);
    return out;
  }
  case ZC_X_ENUM: {
    const char *names[] = {"kind", "name", "reason", "base", "names", "values", ""};
    SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
    SET_VECTOR_ELT(out, 0, Rf_mkString("enum"));
    SET_VECTOR_ELT(out, 1, Rf_mkString(e->name));
    SET_VECTOR_ELT(out, 2, str_or_null(e->reason));
    SET_VECTOR_ELT(out, 3, Rf_mkString(e->base));
    SEXP nm = Rf_allocVector(STRSXP, e->nvals);
    SET_VECTOR_ELT(out, 4, nm);
    SEXP vals = Rf_allocVector(REALSXP, e->nvals);
    SET_VECTOR_ELT(out, 5, vals);
    for (int i = 0; i < e->nvals; i++) {
      SET_STRING_ELT(nm, i, Rf_mkChar(e->val_names[i]));
      REAL(vals)[i] = e->val_values[i];
    }
    UNPROTECT(1);
    return out;
  }
  case ZC_X_FUNC: {
    const char *names[] = {"kind", "name", "reason", "symbol", "ret",
                           "args", "variadic", "signature", ""};
    SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
    SET_VECTOR_ELT(out, 0, Rf_mkString("function"));
    SET_VECTOR_ELT(out, 1, Rf_mkString(e->name));
    SET_VECTOR_ELT(out, 2, str_or_null(e->reason));
    SET_VECTOR_ELT(out, 3, Rf_mkString(e->symbol));
    SET_VECTOR_ELT(out, 4, Rf_mkString(e->ret));
    SET_VECTOR_ELT(out, 5, fields_of(e));
    SET_VECTOR_ELT(out, 6, Rf_ScalarLogical(e->variadic));
    SET_VECTOR_ELT(out, 7, Rf_mkString(e->signature));
    UNPROTECT(1);
    return out;
  }
  default: {
    const char *names[] = {"kind", "name", "ctype", "value", "exact", ""};
    SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
    SET_VECTOR_ELT(out, 0, Rf_mkString("constant"));
    SET_VECTOR_ELT(out, 1, Rf_mkString(e->name));
    if (e->ctype == ZC_C_STRING) {
      SET_VECTOR_ELT(out, 2, Rf_mkString("string"));
      SEXP raw = Rf_allocVector(RAWSXP, (R_xlen_t)e->strlen);
      SET_VECTOR_ELT(out, 3, raw);
      if (e->strlen)
        memcpy(RAW(raw), e->str, e->strlen);
      SET_VECTOR_ELT(out, 4, Rf_ScalarLogical(TRUE));
    } else {
      SET_VECTOR_ELT(out, 2, Rf_mkString(e->ctype == ZC_C_FLOAT ? "double" : "int"));
      SET_VECTOR_ELT(out, 3, Rf_ScalarReal(e->num));
      SET_VECTOR_ELT(out, 4, Rf_ScalarLogical(e->exact));
    }
    UNPROTECT(1);
    return out;
  }
  }
}

/* What the last parse of c changed, as a list of entries. */
static SEXP changes_of(const zc_table *c) {
  SEXP exp = PROTECT(owner(export_finalizer));
  zc_export *x = zc_export_changes(c);
  if (!x)
    zuffi_abort("declare", "out of memory");
  R_SetExternalPtrAddr(exp, x);
  SEXP changes = PROTECT(Rf_allocVector(VECSXP, x->n));
  for (int i = 0; i < x->n; i++)
    SET_VECTOR_ELT(changes, i, entry_of(&x->e[i]));
  zc_export_free(x);
  R_ClearExternalPtr(exp);
  UNPROTECT(2);
  return changes;
}

/* Parse `text` into a copy of the table: list(table, changes, skipped),
   `skipped` the raw bytes of lines `NAME\treason` for the #defines read
   and not bound; or list(error, line, column). The handle keeps its table
   until R/cdef.R has bound everything the copy adds. */
SEXP zuffi_cdef_parse(SEXP xp, SEXP text) {
  zc_table *old = table_of(xp);
  const char *s;
  size_t n;
  text_of(text, &s, &n);
  SEXP nxp = PROTECT(owner(table_finalizer));
  zc_table *c = zc_clone(old);
  if (!c)
    zuffi_abort("declare", "out of memory");
  R_SetExternalPtrAddr(nxp, c);
  zc_error err;
  char *skipped = NULL;
  if (zc_parse_skips(c, s, n, &err, &skipped)) {
    UNPROTECT(1);
    return parse_error(&err);
  }
  SEXP hold = PROTECT(owner(free_finalizer));
  R_SetExternalPtrAddr(hold, skipped);
  size_t ns = strlen(skipped);
  SEXP sk = PROTECT(Rf_allocVector(RAWSXP, (R_xlen_t)ns));
  if (ns)
    memcpy(RAW(sk), skipped, ns);
  free(skipped);
  R_ClearExternalPtr(hold);
  SEXP changes = PROTECT(changes_of(c));
  const char *names[] = {"table", "changes", "skipped", ""};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  SET_VECTOR_ELT(out, 0, nxp);
  SET_VECTOR_ELT(out, 1, changes);
  SET_VECTOR_ELT(out, 2, sk);
  UNPROTECT(5);
  return out;
}

/* ffi_include()'s constants (zc_parse_constants()) into a copy of the
   table: list(table, changes, skipped), `skipped` the raw bytes of lines
   `NAME\treason`. Only running out of memory is an error. */
SEXP zuffi_cdef_constants(SEXP xp, SEXP text) {
  zc_table *old = table_of(xp);
  const char *s;
  size_t n;
  text_of(text, &s, &n);
  SEXP nxp = PROTECT(owner(table_finalizer));
  zc_table *c = zc_clone(old);
  if (!c)
    zuffi_abort("declare", "out of memory");
  R_SetExternalPtrAddr(nxp, c);
  SEXP hold = PROTECT(owner(free_finalizer));
  char *skipped = NULL;
  zc_error err;
  if (zc_parse_constants(c, s, n, &err, &skipped))
    zuffi_abort("declare", "%s", err.msg);
  R_SetExternalPtrAddr(hold, skipped);
  size_t ns = strlen(skipped);
  SEXP sk = PROTECT(Rf_allocVector(RAWSXP, (R_xlen_t)ns));
  if (ns)
    memcpy(RAW(sk), skipped, ns);
  free(skipped);
  R_ClearExternalPtr(hold);
  SEXP changes = PROTECT(changes_of(c));
  const char *names[] = {"table", "changes", "skipped", ""};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  SET_VECTOR_ELT(out, 0, nxp);
  SET_VECTOR_ELT(out, 1, changes);
  SET_VECTOR_ELT(out, 2, sk);
  UNPROTECT(5);
  return out;
}

/* A type name as zuffi's canonical text, with an "align" attribute when
   a typedef gives it an alignment of its own, or list(error, line,
   column). */
SEXP zuffi_cdef_typename(SEXP xp, SEXP text) {
  zc_table *t = table_of(xp);
  const char *s;
  size_t n;
  text_of(text, &s, &n);
  char *out = NULL;
  int64_t align = 0;
  zc_error err;
  SEXP hold = PROTECT(owner(free_finalizer));
  if (zc_typename(t, s, n, &out, &align, &err)) {
    UNPROTECT(1);
    return parse_error(&err);
  }
  R_SetExternalPtrAddr(hold, out);
  SEXP res = PROTECT(Rf_allocVector(STRSXP, 1));
  SET_STRING_ELT(res, 0, Rf_mkCharCE(out, CE_UTF8));
  free(out);
  R_ClearExternalPtr(hold);
  /* an aligned typedef's own alignment, which the text does not carry */
  if (align) {
    SEXP al = PROTECT(Rf_ScalarReal((double)align));
    Rf_setAttrib(res, Rf_install("align"), al);
    UNPROTECT(1);
  }
  UNPROTECT(2);
  return res;
}

static void fn_finalizer(SEXP xp) {
  zc_fn *f = R_ExternalPtrAddr(xp);
  if (f) {
    zc_fn_free(f);
    free(f);
    R_ClearExternalPtr(xp);
  }
}

static SEXP mk_utf8(const char *s) { return Rf_ScalarString(Rf_mkCharCE(s, CE_UTF8)); }

/* A pointer-to-function type (zc_fntype()) as list(ret, args, variadic,
   reason, text), or list(error, line, column). */
SEXP zuffi_cdef_fntype(SEXP xp, SEXP text) {
  zc_table *t = table_of(xp);
  const char *s;
  size_t n;
  text_of(text, &s, &n);
  SEXP hold = PROTECT(owner(fn_finalizer));
  zc_fn *f = calloc(1, sizeof *f);
  if (!f)
    zuffi_abort("declare", "out of memory");
  R_SetExternalPtrAddr(hold, f);
  zc_error err;
  if (zc_fntype(t, s, n, f, &err)) {
    UNPROTECT(1);
    return parse_error(&err);
  }
  const char *names[] = {"ret", "args", "variadic", "reason", "text", ""};
  SEXP out = PROTECT(Rf_mkNamed(VECSXP, names));
  SET_VECTOR_ELT(out, 0, mk_utf8(f->ret));
  SEXP args = Rf_allocVector(STRSXP, f->nargs);
  SET_VECTOR_ELT(out, 1, args);
  for (int i = 0; i < f->nargs; i++)
    SET_STRING_ELT(args, i, Rf_mkCharCE(f->args[i], CE_UTF8));
  SET_VECTOR_ELT(out, 2, Rf_ScalarLogical(f->variadic));
  if (f->reason)
    SET_VECTOR_ELT(out, 3, mk_utf8(f->reason));
  SET_VECTOR_ELT(out, 4, mk_utf8(f->text));
  UNPROTECT(2);
  return out;
}

/* The table printed as declarations (zc_print()). */
SEXP zuffi_cdef_print(SEXP xp, SEXP verbose) {
  zc_table *t = table_of(xp);
  SEXP hold = PROTECT(owner(free_finalizer));
  char *s = zc_print(t, Rf_asLogical(verbose) == TRUE);
  if (!s)
    zuffi_abort("declare", "out of memory");
  R_SetExternalPtrAddr(hold, s);
  SEXP res = PROTECT(Rf_allocVector(STRSXP, 1));
  SET_STRING_ELT(res, 0, Rf_mkCharCE(s, CE_UTF8));
  free(s);
  R_ClearExternalPtr(hold);
  UNPROTECT(2);
  return res;
}
