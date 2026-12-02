/* zuffi's internal declarations. Nothing here is a public C API (design §3:
   none in v0.1.0). */
#ifndef ZUFFI_H
#define ZUFFI_H

#define R_NO_REMAP
#include <R.h>
#include <Rinternals.h>

#include "zuffi_target.h"

/* Raise a classed R error: c("zuffi_<cls>_error", "zuffi_error", "error",
   "condition"), through zuffi:::zuffi_abort_c(). Never returns. Callers
   must hold no memory that only C owns, and no foreign frame may be on the
   stack (D13). */
void zuffi_abort(const char *cls, const char *fmt, ...)
#if defined(__GNUC__)
    __attribute__((noreturn, format(printf, 2, 3)))
#endif
    ;

/* Kinds of C type, one per row group of design §6. */
enum zuffi_kind {
  ZK_VOID,    /* results only */
  ZK_INT,     /* signed up to 32 bits, unsigned up to 16: R integer */
  ZK_WIDE,    /* unsigned int, 64-bit and long: integer, double or zuint */
  ZK_INT128,  /* __int128 and unsigned __int128: zuint only */
  ZK_FLOAT,   /* float: a double, rounded */
  ZK_DOUBLE,  /* double */
  ZK_BOOL,    /* bool: logical, no NA */
  ZK_STRING,  /* const char *: one UTF-8 string */
  ZK_LDOUBLE  /* long double: not by value in v0.1.0 */
};

typedef struct {
  const char *name; /* canonical C spelling */
  int kind;
  int size;      /* sizeof, as this compiler lays it out */
  int is_signed;
  int varargs;   /* may be passed through `...` unpromoted */
} zuffi_type;

extern const zuffi_type zuffi_types[];
extern const int zuffi_ntypes;
int zuffi_type_code(const char *name);

/* The library handle's external pointer tag. */
extern SEXP zuffi_lib_tag;
void *zuffi_lib_handle(SEXP xp); /* NULL once closed */

#endif
