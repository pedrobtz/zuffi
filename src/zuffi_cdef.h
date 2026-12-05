/* The declaration parser (design §4.2, roadmap Stage 4): C declarations
   without bodies into a type table. Plain C99 with no R in it, so that the
   fuzz target (tools/fuzz/harness.c) and C tests link it alone; the R
   glue is src/zuffi_cdef_r.c.

   A table holds what one library handle has declared: structs, unions,
   enums, typedefs, functions and #define constants, with their layouts as
   this compiler lays them out. zc_parse() is all or nothing: on an error
   the table is as it was. Nothing here calls exit, abort or prints. */
#ifndef ZUFFI_CDEF_H
#define ZUFFI_CDEF_H

#include <stddef.h>
#include <stdint.h>

typedef struct zc_table zc_table;

/* An error at a line and column of the text (both from 1), or 0 and 0
   when it is not tied to a place, such as running out of memory. */
typedef struct {
  int line;
  int column;
  char msg[512];
} zc_error;

/* Limits (assurance.md): nesting of declarators, expressions and bodies;
   the largest object; the largest alignment, packing and vector size. */
#define ZC_MAX_DEPTH 256
#define ZC_MAX_SIZE 9007199254740991.0 /* 2^53 - 1 bytes */
#define ZC_MAX_ALIGN 268435456         /* 2^28 */

zc_table *zc_new(void);
void zc_free(zc_table *t);
zc_table *zc_clone(const zc_table *t); /* NULL when out of memory */

/* Parse `len` bytes of declarations into t. Returns 0, or non-zero with
   `err` filled and t unchanged. A NUL byte in the text is an error. */
int zc_parse(zc_table *t, const char *text, size_t len, zc_error *err);

/* zc_parse(), and `*skipped` (when not NULL; a malloc'd string the caller
   frees, set only on success) gets a line `NAME\treason\n` for each
   `#define` read and not bound: one with a `long double` operand (#44).
   zc_parse() drops those lines. */
int zc_parse_skips(zc_table *t, const char *text, size_t len, zc_error *err, char **skipped);

/* Constants probed from a header (ffi_include(), design §4.3): `text` is
   lines of `#define NAME expansion`, each read on its own into t, with
   the declarations already there in scope. A line that does not read as
   an integer, floating or string constant is skipped, and `*skipped` (a
   malloc'd string the caller frees) gets a line `NAME\treason\n` for
   it. Returns 0, or non-zero with `err` filled and t unchanged, which
   happens only when memory runs out. */
int zc_parse_constants(zc_table *t, const char *text, size_t len, zc_error *err,
                       char **skipped);

/* A type name such as "const struct pt *", read against t without
   changing it, as zuffi's canonical type text (R/types.R) in a malloc'd
   string, and in `align` the alignment a typedef's `aligned` gives the
   type (or an array's element), which the text does not carry, or 0.
   Returns 0, or non-zero with `err` filled. */
int zc_typename(const zc_table *t, const char *text, size_t len, char **out, int64_t *align,
                zc_error *err);

/* A pointer-to-function type, such as "int (*)(const void *, const void *)"
   or a typedef of one, read against t without changing it: its result and
   parameter types as canonical text, whether it is variadic, why it cannot
   be called (NULL when it can, D12), and the type written back as C. Every
   string is malloc'd; zc_fn_free() frees them. Returns 0, or non-zero with
   `err` filled (and nothing to free), including for a type that is not a
   pointer to a function. */
typedef struct {
  char *ret;
  int nargs;
  char **args;
  int variadic;
  char *reason;
  char *text;
} zc_fn;
int zc_fntype(const zc_table *t, const char *text, size_t len, zc_fn *out, zc_error *err);
void zc_fn_free(zc_fn *f);

/* The table as C declarations that zc_parse() reads back to the same
   table: the round trip of design §8. `verbose` adds each layout, value
   and reason as a comment, which is what two tables are compared by.
   A malloc'd string, or NULL when out of memory. */
char *zc_print(const zc_table *t, int verbose);

/* What the last zc_parse() added or changed, for the R side: structs and
   unions with their layouts, enums, functions and constants, in an order
   where each type comes after the types it holds by value. */
enum { ZC_X_AGG, ZC_X_ENUM, ZC_X_FUNC, ZC_X_CONST };
enum { ZC_C_INT, ZC_C_FLOAT, ZC_C_STRING };

typedef struct {
  const char *name; /* "" for none */
  const char *type; /* canonical type text */
  double offset;
} zc_xfield;

typedef struct {
  int kind;
  const char *name;   /* R name: "struct x", "union x", "enum x", a typedef
                         name for an anonymous type, or the function's or
                         constant's name */
  const char *reason; /* why it cannot be laid out or called, or NULL */
  /* ZC_X_AGG */
  int is_union, packed;
  double size, align;
  int nfields;
  zc_xfield *fields;   /* anonymous members flattened in */
  const char *byvalue; /* why not by value, when the R side cannot see it */
  /* ZC_X_ENUM */
  const char *base; /* the underlying scalar's name */
  int nvals;
  const char **val_names;
  double *val_values;
  /* ZC_X_FUNC: fields are the parameters; `type` of each is canonical */
  const char *symbol, *ret, *signature;
  int variadic;
  /* ZC_X_CONST */
  int ctype;
  int exact; /* an integer that a double holds exactly */
  double num;
  const char *str;
  size_t strlen;
} zc_xentry;

typedef struct {
  int n;
  zc_xentry *e;
  void *arena;
} zc_export;

zc_export *zc_export_changes(const zc_table *t); /* NULL when out of memory */
void zc_export_free(zc_export *x);

#endif
