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
  ZK_LDOUBLE, /* long double: not by value in v0.1.0 */
  ZK_POINTER  /* void *: any data pointer, in struct layouts and libffi */
};

typedef struct {
  const char *name; /* canonical C spelling */
  int kind;
  int size;      /* sizeof, as this compiler lays it out */
  int align;     /* _Alignof, likewise */
  int is_signed;
  int varargs;   /* may be passed through `...` unpromoted */
} zuffi_type;

extern const zuffi_type zuffi_types[];
extern const int zuffi_ntypes;
int zuffi_type_code(const char *name);

/* The library handle's external pointer tag. Its protected value is an
   integer vector of length 1: how many owned pointers whose free function
   is in this library are alive (D11). */
extern SEXP zuffi_lib_tag;
void *zuffi_lib_handle(SEXP xp); /* NULL once closed */
int *zuffi_lib_owned(SEXP xp);

/* Where a value goes or comes from, for messages: argument `index` (from
   1; 0 for the result) of `fun`, or, with fun NULL, the text in `arg`. */
typedef struct {
  const char *fun;
  int index;
  const char *arg;
} zwhere;

/* Conversions of one element of an R vector to C memory, and of C memory
   to an R vector, exactly or with a classed error (design §6). Memory
   holds each value in exactly its type's size. `as_raw` reads 1-byte
   types as a raw vector. */
void zuffi_elem_to_c(SEXP x, R_xlen_t i, int code, void *dst, const zwhere *w);
SEXP zuffi_mem_to_r(const void *src, int code, R_xlen_t n, int zuint64, int as_raw,
                    const zwhere *w);
int zuffi_valid_utf8(const unsigned char *s);

/* zuffi_ptr (design §4.4): an external pointer tagged zuffi_ptr whose
   protected value is a list (ptr_slot), so that every copy of the R object
   shares one state. */
extern SEXP zuffi_ptr_tag;
enum ptr_slot {
  PS_TAG,   /* the pointee's canonical C type, one string ("void" for any) */
  PS_LIB,   /* the library handle (environment) whose types it uses */
  PS_SIZE,  /* bytes known to be there, a double; NA when unknown */
  PS_STATE, /* integer(2): ownership (ptr_own) and the creating process */
  PS_FREE,  /* for an owned pointer, the free function's declaration */
  PS_MEM,   /* for an r_owned pointer, the raw vector holding the memory */
  PS_BASE,  /* the pointer this one was derived from, or NULL */
  PS_N
};
enum ptr_own { OWN_BORROWED, OWN_OWNED, OWN_R, OWN_FREED };

SEXP zuffi_make_ptr(void *addr, const char *tag, SEXP lib, double size, SEXP base);
SEXP zuffi_make_r_owned(SEXP raw, void *addr, const char *tag, SEXP lib, double size);
int zuffi_is_ptr(SEXP x);
void *zuffi_ptr_get(SEXP x, const zwhere *w); /* errors when freed */
const char *zuffi_ptr_tagname(SEXP x);
double zuffi_ptr_bytes(SEXP x);
void zuffi_ptr_own_with(SEXP ptr, SEXP freedecl);
/* An aligned block of `size` bytes inside a new raw vector, zeroed. */
SEXP zuffi_alloc_raw(size_t size, size_t align, void **addr);
/* Objects with a finaliser alive, which keep zuffi's shared object loaded
   (R/zzz.R): owned pointers and UniFFI objects. */
void zuffi_live_add(int delta);

/* Declarations (zuffi_call.c). */
enum zuffi_akind { AK_VOID, AK_SCALAR, AK_PTR, AK_STRUCT }; /* one position */
void zuffi_call_free(SEXP decl, void *addr); /* no allocation, no error */
int zuffi_decl_ok(SEXP decl);                /* likewise */
void zuffi_decl_invoke(SEXP decl, void *rvalue, void **avalues); /* likewise */
void zuffi_decl_require(SEXP decl);          /* raises why it cannot be called */
const char *zuffi_free_fn_problem(SEXP decl);
SEXP zuffi_free_fn_tag(SEXP decl);
SEXP zuffi_decl_lib(SEXP decl);
int zuffi_getpid(void);

#endif
