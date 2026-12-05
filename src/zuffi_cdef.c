/* The declaration parser (design §4.2): see zuffi_cdef.h. No R here.

   The text is lexed whole into tokens, then parsed by recursive descent
   into a type table whose entries refer to each other by index, so that a
   table is copied with one memcpy per array: zc_parse() works on a copy
   and keeps it only when the whole text parsed. Errors inside the parser
   leave through longjmp() to zc_parse(), which frees the copy; no R frame
   is ever between the two.

   Types are nodes (znode). Structs, unions and enums are records that
   nodes refer to; members, parameters and enumerators are linked lists,
   because a body may define another body before it ends. */
#include "zuffi_cdef.h"

#include <inttypes.h>
#include <limits.h>
#include <setjmp.h>
#include <stdarg.h>
#include <float.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define NOSTR UINT32_MAX
/* 2^128 - 2^103: doubles from here round to an infinite float */
#define FLT_LIMIT 0x1.ffffffp+127

/* ---------------------------------------------------------------------- */
/* Scalars: the names of zuffi's C type table (src/zuffi_call.c), as this
   compiler lays them out. */

enum {
  S_BOOL, S_CHAR, S_SCHAR, S_UCHAR, S_SHORT, S_USHORT, S_INT, S_UINT, S_LONG,
  S_ULONG, S_LLONG, S_ULLONG, S_INT8, S_INT16, S_INT32, S_INT64, S_UINT8,
  S_UINT16, S_UINT32, S_UINT64, S_SIZE, S_PTRDIFF, S_INTPTR, S_UINTPTR,
  S_INT128, S_UINT128, S_FLOAT, S_DOUBLE, S_LDOUBLE, S_N
};

typedef struct {
  const char *name;
  int size, align, is_signed, is_int;
} zscalar;

#define SC(n, t, sg) {n, (int)sizeof(t), (int)_Alignof(t), sg, 1}
#define SG(t) ((t)-1 < (t)0)
static const zscalar scalars[S_N] = {
    SC("bool", bool, 0),
    SC("char", char, SG(char)),
    SC("signed char", signed char, 1),
    SC("unsigned char", unsigned char, 0),
    SC("short", short, 1),
    SC("unsigned short", unsigned short, 0),
    SC("int", int, 1),
    SC("unsigned int", unsigned int, 0),
    SC("long", long, 1),
    SC("unsigned long", unsigned long, 0),
    SC("long long", long long, 1),
    SC("unsigned long long", unsigned long long, 0),
    SC("int8_t", int8_t, 1),
    SC("int16_t", int16_t, 1),
    SC("int32_t", int32_t, 1),
    SC("int64_t", int64_t, 1),
    SC("uint8_t", uint8_t, 0),
    SC("uint16_t", uint16_t, 0),
    SC("uint32_t", uint32_t, 0),
    SC("uint64_t", uint64_t, 0),
    SC("size_t", size_t, 0),
    SC("ptrdiff_t", ptrdiff_t, 1),
    SC("intptr_t", intptr_t, 1),
    SC("uintptr_t", uintptr_t, 0),
    {"__int128", 16, 16, 1, 1},
    {"unsigned __int128", 16, 16, 0, 1},
    {"float", (int)sizeof(float), (int)_Alignof(float), 1, 0},
    {"double", (int)sizeof(double), (int)_Alignof(double), 1, 0},
    {"long double", (int)sizeof(long double), (int)_Alignof(long double), 1, 0},
};
#undef SC
#undef SG

/* Names that are types without a declaration: the fixed-width and
   pointer-sized integers, as zuffi's type table has them. */
static const struct {
  const char *name;
  int scalar;
} builtin_names[] = {
    {"int8_t", S_INT8},       {"int16_t", S_INT16},     {"int32_t", S_INT32},
    {"int64_t", S_INT64},     {"uint8_t", S_UINT8},     {"uint16_t", S_UINT16},
    {"uint32_t", S_UINT32},   {"uint64_t", S_UINT64},   {"size_t", S_SIZE},
    {"ptrdiff_t", S_PTRDIFF}, {"intptr_t", S_INTPTR},   {"uintptr_t", S_UINTPTR},
    {"__int128_t", S_INT128}, {"__uint128_t", S_UINT128}};
#define NBUILTIN ((int)(sizeof builtin_names / sizeof builtin_names[0]))

/* Windows' gcc (MinGW, Rtools) has -fms-extensions on by default, and
   Windows headers rely on it: in a struct, a declaration of a defined
   struct or union with no declarator (`struct tag { ... };`, `struct
   tag;`, a typedef name) is an unnamed member, as an untagged one is in
   C11. zuffi follows the compiler it was built with. */
#if defined(_WIN32)
#define MS_EXTENSIONS 1
#else
#define MS_EXTENSIONS 0
#endif

/* What a bare `__attribute__((aligned))` gives: 16 bytes on x86-64 and
   aarch64, the targets zuffi supports, in gcc (ATTRIBUTE_ALIGNED_VALUE)
   and clang (DefaultAlignForAttributeAligned) alike. Not the building
   compiler's __BIGGEST_ALIGNMENT__, which -mavx (or a distribution's
   default -march) raises to 32 without changing what `aligned` means. */
#define BIGGEST_ALIGN 16

/* ---------------------------------------------------------------------- */
/* The table */

enum { T_VOID, T_SCALAR, T_PTR, T_ARRAY, T_FUNC, T_AGG, T_ENUM, T_TYPEDEF, T_BAD };
enum { Q_CONST = 1, Q_VOLATILE = 2, Q_RESTRICT = 4 };
enum { BAD_NAMED, BAD_COMPLEX, BAD_ATOMIC, BAD_SUFFIX, BAD_BLOCK };

typedef struct {
  int kind;
  int ref;   /* pointee, element, result, scalar, record or typedef */
  int quals;
  int depth; /* how deep the type nests, bounded by ZC_MAX_DEPTH */
  int64_t n; /* array length, -1 for [] */
  uint32_t a; /* FUNC: first parameter; BAD: reason */
  uint32_t b; /* FUNC: parameter count; BAD: spelling */
  int c;      /* FUNC: variadic; BAD: its kind */
} znode;

typedef struct {
  uint32_t name;
  int type;
  int next;
} zparam;

typedef struct {
  int is_union;
  uint32_t tag, rname, reason;
  int defined, dead, first, last, count;
  int packed, pack, aligned;
  int64_t size, align;
  int seq, dirty, depth, has_flex;
} zagg;

typedef struct {
  uint32_t name;
  int type, bits, aligned, next;
  int64_t offset;
} zmember;

typedef struct {
  uint32_t tag, rname;
  int defined, dead, first, last, count, packed, scalar, seq, dirty;
  int fixed; /* the underlying type was given: `enum e : uint8_t` */
} zenum;

typedef struct {
  uint32_t name;
  int64_t value;
  int owner, next;
} zenumerator;

typedef struct {
  uint32_t name;
  int type, aligned;
} ztypedef;

typedef struct {
  uint32_t name, label;
  int type, has_body, dirty, dead;
} zfunc;

enum { C_INT, C_FLOAT, C_STRING };
typedef struct {
  uint32_t name, str;
  int kind, is_unsigned, bits, dirty, dead;
  uint64_t u;
  double d;
  size_t slen;
} zconst;

enum { O_AGG, O_ENUM, O_TYPEDEF, O_FUNC, O_CONST };
typedef struct {
  int kind, idx, pack, dead;
} zorder;

#define ARR(T) \
  struct { \
    T *v; \
    int n, cap; \
  }

struct zc_table {
  char *pool;
  size_t plen, pcap;
  ARR(znode) nodes;
  ARR(zparam) params;
  ARR(zagg) aggs;
  ARR(zmember) members;
  ARR(zenum) enums;
  ARR(zenumerator) enumerators;
  ARR(ztypedef) typedefs;
  ARR(zfunc) funcs;
  ARR(zconst) consts;
  ARR(zorder) order;
  int seq;
};

#define STR(t, id) ((t)->pool + (id))

zc_table *zc_new(void) { return calloc(1, sizeof(zc_table)); }

#define FREE_ARR(a) free((a).v)
void zc_free(zc_table *t) {
  if (!t)
    return;
  free(t->pool);
  FREE_ARR(t->nodes);
  FREE_ARR(t->params);
  FREE_ARR(t->aggs);
  FREE_ARR(t->members);
  FREE_ARR(t->enums);
  FREE_ARR(t->enumerators);
  FREE_ARR(t->typedefs);
  FREE_ARR(t->funcs);
  FREE_ARR(t->consts);
  FREE_ARR(t->order);
  free(t);
}

static int copy_block(void **dst, const void *src, size_t bytes) {
  *dst = NULL;
  if (!bytes)
    return 1;
  *dst = malloc(bytes);
  if (!*dst)
    return 0;
  memcpy(*dst, src, bytes);
  return 1;
}

#define CLONE_ARR(f) \
  (c->f.cap = s->f.n, \
   copy_block((void **)&c->f.v, s->f.v, (size_t)s->f.n * sizeof *s->f.v))

zc_table *zc_clone(const zc_table *s) {
  zc_table *c = calloc(1, sizeof(zc_table));
  if (!c)
    return NULL;
  *c = *s;
  c->pool = NULL;
  c->pcap = s->plen;
  c->nodes.v = NULL;
  c->params.v = NULL;
  c->aggs.v = NULL;
  c->members.v = NULL;
  c->enums.v = NULL;
  c->enumerators.v = NULL;
  c->typedefs.v = NULL;
  c->funcs.v = NULL;
  c->consts.v = NULL;
  c->order.v = NULL;
  int ok = copy_block((void **)&c->pool, s->pool, s->plen) && CLONE_ARR(nodes) &&
           CLONE_ARR(params) && CLONE_ARR(aggs) && CLONE_ARR(members) && CLONE_ARR(enums) &&
           CLONE_ARR(enumerators) && CLONE_ARR(typedefs) && CLONE_ARR(funcs) &&
           CLONE_ARR(consts) && CLONE_ARR(order);
  if (!ok) {
    zc_free(c);
    return NULL;
  }
  return c;
}

/* ---------------------------------------------------------------------- */
/* Growing buffers and building strings */

static int grow(void **v, int *cap, int need, size_t elsize) {
  if (need <= *cap)
    return 1;
  if (need > INT_MAX / 2)
    return 0;
  int c = *cap ? *cap : 16;
  while (c < need)
    c *= 2;
  void *nv = realloc(*v, (size_t)c * elsize);
  if (!nv)
    return 0;
  *v = nv;
  *cap = c;
  return 1;
}

typedef struct {
  char *s;
  size_t n, cap;
  int oom;
} sbuf;

static void sb_add(sbuf *b, const char *s, size_t len) {
  if (b->oom)
    return;
  if (b->n + len + 1 > b->cap) {
    size_t c = b->cap ? b->cap : 64;
    while (c < b->n + len + 1) {
      if (c > SIZE_MAX / 2) {
        b->oom = 1;
        return;
      }
      c *= 2;
    }
    char *ns = realloc(b->s, c);
    if (!ns) {
      b->oom = 1;
      return;
    }
    b->s = ns;
    b->cap = c;
  }
  memcpy(b->s + b->n, s, len);
  b->n += len;
  b->s[b->n] = '\0';
}

static void sb_puts(sbuf *b, const char *s) { sb_add(b, s, strlen(s)); }

static void sb_printf(sbuf *b, const char *fmt, ...) {
  char tmp[256];
  va_list ap;
  va_start(ap, fmt);
  int k = vsnprintf(tmp, sizeof tmp, fmt, ap);
  va_end(ap);
  if (k < 0) {
    b->oom = 1;
    return;
  }
  if ((size_t)k < sizeof tmp) {
    sb_add(b, tmp, (size_t)k);
    return;
  }
  char *big = malloc((size_t)k + 1);
  if (!big) {
    b->oom = 1;
    return;
  }
  va_start(ap, fmt);
  vsnprintf(big, (size_t)k + 1, fmt, ap);
  va_end(ap);
  sb_add(b, big, (size_t)k);
  free(big);
}

static const char *sb_str(const sbuf *b) { return b->s ? b->s : ""; }

/* ---------------------------------------------------------------------- */
/* Tokens */

enum { K_EOF, K_IDENT, K_NUM, K_CHAR, K_STR, K_PUNCT, K_DEFINE, K_PRAGMA, K_EOD };
enum {
  P_ELLIPSIS = 256, P_SHL, P_SHR, P_LE, P_GE, P_EQ, P_NE, P_ANDAND, P_OROR, P_ARROW,
  P_INC, P_DEC, P_HASHHASH, P_ASSIGNOP
};

typedef struct {
  int kind, punct, line, col;
  size_t pos, len;
} ztok;

typedef struct {
  zc_table *t;
  const char *src;
  size_t len;
  ztok *tok;
  int ntok, cap, i;
  jmp_buf jb;
  zc_error *err;
  int depth;
  int pack, packstack[64], npack;
  int no_define; /* in a type name or sizeof: no bodies */
  int noeval;    /* in an operand C does not evaluate */
  int in_assert; /* in a static assertion's condition */
  int unknown;   /* that condition needs a layout zuffi does not make */
  struct zsfx *sfx; /* declarator suffixes being collected */
  int nsfx, csfx;
  sbuf lit; /* a string literal being read: freed on every exit, errors too */
  int ldouble; /* the expression has a `long double` operand (#44) */
  sbuf *skips; /* `NAME\treason` lines of the #defines skipped, or NULL */
} zp;

/* Why a constant with a `long double` operand is not bound (#44). */
#define LDOUBLE_REASON "`long double` is not supported in v0.1.0"

typedef struct zsfx {
  int is_func;
  int64_t n;
  int first, count, variadic, line, col;
} zsfx;

#if defined(__GNUC__)
static void failv(zp *p, int line, int col, const char *fmt, va_list ap)
    __attribute__((noreturn));
#endif
static void failv(zp *p, int line, int col, const char *fmt, va_list ap) {
  p->err->line = line;
  p->err->column = col;
  vsnprintf(p->err->msg, sizeof p->err->msg, fmt, ap);
  longjmp(p->jb, 1);
}

#if defined(__GNUC__)
#define NORETURN __attribute__((noreturn, format(printf, 2, 3)))
#define NORETURN4 __attribute__((noreturn, format(printf, 4, 5)))
#else
#define NORETURN
#define NORETURN4
#endif

static void fail(zp *p, const char *fmt, ...) NORETURN;
static void fail_at(zp *p, int line, int col, const char *fmt, ...) NORETURN4;

/* An error at the current token. */
static void fail(zp *p, const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  if (!p->ntok) {
    failv(p, 0, 0, fmt, ap);
  } else {
    const ztok *k = &p->tok[p->i < p->ntok ? p->i : p->ntok - 1];
    failv(p, k->line, k->col, fmt, ap);
  }
  va_end(ap);
}

static void fail_at(zp *p, int line, int col, const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  failv(p, line, col, fmt, ap);
  va_end(ap);
}

static void oom(zp *p) { fail_at(p, 0, 0, "out of memory"); }

#define PUSH(p, arr, val) \
  do { \
    if (!grow((void **)&(arr).v, &(arr).cap, (arr).n + 1, sizeof *(arr).v)) \
      oom(p); \
    (arr).v[(arr).n++] = (val); \
  } while (0)

static uint32_t intern(zp *p, const char *s, size_t len) {
  zc_table *t = p->t;
  if (t->plen + len + 1 > t->pcap) {
    size_t c = t->pcap ? t->pcap : 256;
    while (c < t->plen + len + 1)
      c *= 2;
    if (c > UINT32_MAX - 1)
      fail_at(p, 0, 0, "the declarations hold too much text");
    char *np = realloc(t->pool, c);
    if (!np)
      oom(p);
    t->pool = np;
    t->pcap = c;
  }
  uint32_t id = (uint32_t)t->plen;
  if (len)
    memcpy(t->pool + id, s, len);
  t->pool[id + len] = '\0';
  t->plen += len + 1;
  return id;
}

static uint32_t intern_tok(zp *p, const ztok *k) { return intern(p, p->src + k->pos, k->len); }

static void add_tok(zp *p, int kind, int punct, int line, int col, size_t pos, size_t len) {
  if (!grow((void **)&p->tok, &p->cap, p->ntok + 1, sizeof *p->tok))
    oom(p);
  p->tok[p->ntok++] = (ztok){kind, punct, line, col, pos, len};
}

static int is_ident_start(int c) {
  return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '$';
}
static int is_ident_char(int c) { return is_ident_start(c) || (c >= '0' && c <= '9'); }
static int is_digit(int c) { return c >= '0' && c <= '9'; }

typedef struct {
  zp *p;
  size_t i;
  int line, col;
} zlex;

static int lx_peek(zlex *l, size_t k) {
  return l->i + k < l->p->len ? (unsigned char)l->p->src[l->i + k] : -1;
}

static void lx_adv(zlex *l) {
  if (l->p->src[l->i] == '\n') {
    l->line++;
    l->col = 1;
  } else {
    l->col++;
  }
  l->i++;
}

/* Skip blanks and comments; returns 1 when a newline was crossed outside
   a comment. Line continuations are blanks. */
static int lx_skip(zlex *l, int stop_at_newline) {
  int nl = 0;
  for (;;) {
    int c = lx_peek(l, 0);
    if (c == ' ' || c == '\t' || c == '\r' || c == '\f' || c == '\v') {
      lx_adv(l);
    } else if (c == '\\' && (lx_peek(l, 1) == '\n' ||
                             (lx_peek(l, 1) == '\r' && lx_peek(l, 2) == '\n'))) {
      lx_adv(l);
      if (lx_peek(l, 0) == '\r')
        lx_adv(l);
      lx_adv(l);
    } else if (c == '\n') {
      if (stop_at_newline)
        return 1;
      nl = 1;
      lx_adv(l);
    } else if (c == '/' && lx_peek(l, 1) == '*') {
      int line = l->line, col = l->col;
      lx_adv(l);
      lx_adv(l);
      for (;;) {
        if (lx_peek(l, 0) < 0)
          fail_at(l->p, line, col, "a comment is not closed");
        if (lx_peek(l, 0) == '*' && lx_peek(l, 1) == '/') {
          lx_adv(l);
          lx_adv(l);
          break;
        }
        lx_adv(l);
      }
    } else if (c == '/' && lx_peek(l, 1) == '/') {
      while (lx_peek(l, 0) >= 0 && lx_peek(l, 0) != '\n')
        lx_adv(l);
    } else {
      return nl;
    }
  }
}

static const struct {
  const char *s;
  int code;
} puncts3[] = {{"...", P_ELLIPSIS}, {"<<=", P_ASSIGNOP}, {">>=", P_ASSIGNOP}},
  puncts2[] = {{"<<", P_SHL},      {">>", P_SHR},      {"<=", P_LE},       {">=", P_GE},
               {"==", P_EQ},       {"!=", P_NE},       {"&&", P_ANDAND},   {"||", P_OROR},
               {"->", P_ARROW},    {"++", P_INC},      {"--", P_DEC},      {"##", P_HASHHASH},
               {"+=", P_ASSIGNOP}, {"-=", P_ASSIGNOP}, {"*=", P_ASSIGNOP}, {"/=", P_ASSIGNOP},
               {"%=", P_ASSIGNOP}, {"&=", P_ASSIGNOP}, {"|=", P_ASSIGNOP}, {"^=", P_ASSIGNOP}};

/* One token at l->i (not a blank). */
static void lx_token(zlex *l) {
  zp *p = l->p;
  int c = lx_peek(l, 0);
  int line = l->line, col = l->col;
  size_t start = l->i;
  if (is_ident_start(c)) {
    while (is_ident_char(lx_peek(l, 0)))
      lx_adv(l);
    /* u8"..." and L'x' and the like: one literal token with its prefix */
    int q = lx_peek(l, 0);
    size_t n = l->i - start;
    const char *s = p->src + start;
    if ((q == '"' || q == '\'') &&
        ((n == 1 && (s[0] == 'L' || s[0] == 'u' || s[0] == 'U')) ||
         (n == 2 && s[0] == 'u' && s[1] == '8'))) {
      c = q;
    } else {
      add_tok(p, K_IDENT, 0, line, col, start, l->i - start);
      return;
    }
  }
  if (is_digit(c) || (c == '.' && is_digit(lx_peek(l, 1)))) {
    for (;;) {
      int d = lx_peek(l, 0);
      if ((d == '+' || d == '-') && l->i > start) {
        int e = (unsigned char)p->src[l->i - 1];
        if (e == 'e' || e == 'E' || e == 'p' || e == 'P') {
          lx_adv(l);
          continue;
        }
      }
      if (is_ident_char(d) || d == '.')
        lx_adv(l);
      else
        break;
    }
    add_tok(p, K_NUM, 0, line, col, start, l->i - start);
    return;
  }
  if (c == '"' || c == '\'') {
    int q = c;
    lx_adv(l);
    for (;;) {
      int d = lx_peek(l, 0);
      if (d < 0 || d == '\n')
        fail_at(p, line, col, "a %s literal is not closed", q == '"' ? "string" : "character");
      if (d == '\\') {
        lx_adv(l);
        if (lx_peek(l, 0) < 0)
          fail_at(p, line, col, "a %s literal is not closed", q == '"' ? "string" : "character");
        lx_adv(l);
        continue;
      }
      lx_adv(l);
      if (d == q)
        break;
    }
    add_tok(p, q == '"' ? K_STR : K_CHAR, 0, line, col, start, l->i - start);
    return;
  }
  for (size_t k = 0; k < sizeof puncts3 / sizeof puncts3[0]; k++)
    if (lx_peek(l, 0) == puncts3[k].s[0] && lx_peek(l, 1) == puncts3[k].s[1] &&
        lx_peek(l, 2) == puncts3[k].s[2]) {
      lx_adv(l);
      lx_adv(l);
      lx_adv(l);
      add_tok(p, K_PUNCT, puncts3[k].code, line, col, start, 3);
      return;
    }
  for (size_t k = 0; k < sizeof puncts2 / sizeof puncts2[0]; k++)
    if (lx_peek(l, 0) == puncts2[k].s[0] && lx_peek(l, 1) == puncts2[k].s[1]) {
      lx_adv(l);
      lx_adv(l);
      add_tok(p, K_PUNCT, puncts2[k].code, line, col, start, 2);
      return;
    }
  if (c >= 0 && strchr("{}[]();,:?~!+-*/%<>=&|^.#", c) && c != 0) {
    lx_adv(l);
    add_tok(p, K_PUNCT, c, line, col, start, 1);
    return;
  }
  if (c == 0)
    fail_at(p, line, col, "the text holds a NUL byte");
  if (c >= 0x80)
    fail_at(p, line, col, "unexpected byte 0x%02X: C declarations are ASCII outside literals",
            (unsigned)c);
  fail_at(p, line, col, "unexpected character `%c`", c);
}

static int word_is(zp *p, size_t pos, size_t len, const char *w) {
  return strlen(w) == len && memcmp(p->src + pos, w, len) == 0;
}

/* A directive: `#` first on its line. */
static void lx_directive(zlex *l, int hline, int hcol) {
  zp *p = l->p;
  lx_skip(l, 1);
  int c = lx_peek(l, 0);
  if (c < 0 || c == '\n')
    return; /* the null directive */
  if (is_digit(c)) {
    /* a line marker, `# 12 "file"`: skipped */
    while (lx_peek(l, 0) >= 0 && lx_peek(l, 0) != '\n')
      lx_adv(l);
    return;
  }
  if (!is_ident_start(c))
    fail_at(p, hline, hcol, "a directive must start with a name");
  size_t ws = l->i;
  while (is_ident_char(lx_peek(l, 0)))
    lx_adv(l);
  size_t wl = l->i - ws;
  if (word_is(p, ws, wl, "line")) {
    while (lx_peek(l, 0) >= 0 && lx_peek(l, 0) != '\n')
      lx_adv(l);
    return;
  }
  int kind;
  if (word_is(p, ws, wl, "define")) {
    kind = K_DEFINE;
  } else if (word_is(p, ws, wl, "pragma")) {
    kind = K_PRAGMA;
  } else {
    char w[32];
    snprintf(w, sizeof w, "%.*s", (int)(wl < 24 ? wl : 24), p->src + ws);
    fail_at(p, hline, hcol,
            "`#%s` is a preprocessor directive, and ffi_cdef() does not preprocess: give it "
            "preprocessed text, or use ffi_include()",
            w);
  }
  add_tok(p, kind, 0, hline, hcol, ws, wl);
  if (kind == K_DEFINE) {
    lx_skip(l, 1);
    if (!is_ident_start(lx_peek(l, 0)))
      fail_at(p, l->line, l->col, "`#define` needs a name");
    lx_token(l);
    if (lx_peek(l, 0) == '(')
      fail_at(p, l->line, l->col,
              "`#define %.*s(...)` is a macro with parameters, which ffi_cdef() does not read",
              (int)p->tok[p->ntok - 1].len, p->src + p->tok[p->ntok - 1].pos);
  }
  for (;;) {
    if (lx_skip(l, 1) || lx_peek(l, 0) < 0)
      break;
    lx_token(l);
  }
  add_tok(p, K_EOD, 0, l->line, l->col, l->i, 0);
}

static void lex(zp *p) {
  zlex l = {p, 0, 1, 1};
  int bol = 1;
  for (;;) {
    if (lx_skip(&l, 0))
      bol = 1;
    if (lx_peek(&l, 0) < 0)
      break;
    if (bol && lx_peek(&l, 0) == '#') {
      int line = l.line, col = l.col;
      lx_adv(&l);
      lx_directive(&l, line, col);
      continue;
    }
    bol = 0;
    lx_token(&l);
  }
  add_tok(p, K_EOF, 0, l.line, l.col, l.i, 0);
}

/* ---------------------------------------------------------------------- */
/* Token helpers */

static ztok *cur(zp *p) { return &p->tok[p->i]; }
static ztok *peek_tok(zp *p, int k) {
  int j = p->i + k;
  return &p->tok[j < p->ntok ? j : p->ntok - 1];
}
static int is_punct(const ztok *k, int c) { return k->kind == K_PUNCT && k->punct == c; }
static int at(zp *p, int c) { return is_punct(cur(p), c); }
static int accept(zp *p, int c) {
  if (at(p, c)) {
    p->i++;
    return 1;
  }
  return 0;
}
static int tok_is(zp *p, const ztok *k, const char *w) {
  return k->kind == K_IDENT && word_is(p, k->pos, k->len, w);
}
static int at_word(zp *p, const char *w) { return tok_is(p, cur(p), w); }
static int accept_word(zp *p, const char *w) {
  if (at_word(p, w)) {
    p->i++;
    return 1;
  }
  return 0;
}

static void describe(zp *p, const ztok *k, char *buf, size_t n) {
  if (k->kind == K_EOF)
    snprintf(buf, n, "the end of the text");
  else if (k->kind == K_EOD)
    snprintf(buf, n, "the end of the directive");
  else
    snprintf(buf, n, "`%.*s`", (int)(k->len < 40 ? k->len : 40), p->src + k->pos);
}

static void expect(zp *p, int c, const char *what) {
  if (!accept(p, c)) {
    char d[64];
    describe(p, cur(p), d, sizeof d);
    fail(p, "expected %s, found %s", what, d);
  }
}

static void enter(zp *p) {
  if (++p->depth > ZC_MAX_DEPTH)
    fail(p, "the declarations nest more than %d levels deep", ZC_MAX_DEPTH);
}
static void leave(zp *p) { p->depth--; }

/* ---------------------------------------------------------------------- */
/* Lookups */

static int find_typedef_n(const zc_table *t, const char *s, size_t len) {
  for (int i = t->typedefs.n - 1; i >= 0; i--) {
    const char *n = STR(t, t->typedefs.v[i].name);
    if (strlen(n) == len && memcmp(n, s, len) == 0)
      return i;
  }
  return -1;
}

static int find_builtin_n(const char *s, size_t len) {
  for (int i = 0; i < NBUILTIN; i++)
    if (strlen(builtin_names[i].name) == len && memcmp(builtin_names[i].name, s, len) == 0)
      return builtin_names[i].scalar;
  return -1;
}

static int find_agg_n(const zc_table *t, const char *s, size_t len) {
  for (int i = 0; i < t->aggs.n; i++) {
    const zagg *a = &t->aggs.v[i];
    if (!a->dead && a->tag != NOSTR) {
      const char *n = STR(t, a->tag);
      if (strlen(n) == len && memcmp(n, s, len) == 0)
        return i;
    }
  }
  return -1;
}

static int find_enum_n(const zc_table *t, const char *s, size_t len) {
  for (int i = 0; i < t->enums.n; i++) {
    const zenum *e = &t->enums.v[i];
    if (!e->dead && e->tag != NOSTR) {
      const char *n = STR(t, e->tag);
      if (strlen(n) == len && memcmp(n, s, len) == 0)
        return i;
    }
  }
  return -1;
}

static int find_func_n(const zc_table *t, const char *s, size_t len) {
  for (int i = 0; i < t->funcs.n; i++) {
    const zfunc *f = &t->funcs.v[i];
    const char *n = STR(t, f->name);
    if (!f->dead && strlen(n) == len && memcmp(n, s, len) == 0)
      return i;
  }
  return -1;
}

static int find_const_n(const zc_table *t, const char *s, size_t len) {
  for (int i = 0; i < t->consts.n; i++) {
    const zconst *c = &t->consts.v[i];
    const char *n = STR(t, c->name);
    if (!c->dead && strlen(n) == len && memcmp(n, s, len) == 0)
      return i;
  }
  return -1;
}

static int find_enumerator_n(const zc_table *t, const char *s, size_t len) {
  for (int i = t->enumerators.n - 1; i >= 0; i--) {
    const zenumerator *e = &t->enumerators.v[i];
    if (t->enums.v[e->owner].dead)
      continue;
    const char *n = STR(t, e->name);
    if (strlen(n) == len && memcmp(n, s, len) == 0)
      return i;
  }
  return -1;
}

static int is_type_name(zp *p, const ztok *k) {
  if (k->kind != K_IDENT)
    return 0;
  return find_typedef_n(p->t, p->src + k->pos, k->len) >= 0 ||
         find_builtin_n(p->src + k->pos, k->len) >= 0;
}

/* ---------------------------------------------------------------------- */
/* Nodes */

static int new_node(zp *p, znode n) {
  if (n.depth > ZC_MAX_DEPTH)
    fail(p, "a type nests more than %d levels deep", ZC_MAX_DEPTH);
  PUSH(p, p->t->nodes, n);
  return p->t->nodes.n - 1;
}

static int node_depth(const zc_table *t, int ty) { return t->nodes.v[ty].depth; }

static int mk_simple(zp *p, int kind, int ref, int quals) {
  return new_node(p, (znode){kind, ref, quals, 1, 0, 0, 0, 0});
}

static int mk_ptr(zp *p, int to, int quals) {
  return new_node(p, (znode){T_PTR, to, quals, node_depth(p->t, to) + 1, 0, 0, 0, 0});
}

static int mk_bad(zp *p, int kind, int inner, const char *reason, uint32_t spelling, int quals) {
  int d = inner >= 0 ? node_depth(p->t, inner) + 1 : 1;
  uint32_t r = intern(p, reason, strlen(reason));
  return new_node(p, (znode){T_BAD, inner, quals, d, 0, r, spelling, kind});
}

/* A copy of a node with more qualifiers. */
static int with_quals(zp *p, int ty, int quals) {
  if (!quals)
    return ty;
  znode n = p->t->nodes.v[ty];
  if ((n.quals | quals) == n.quals)
    return ty;
  n.quals |= quals;
  return new_node(p, n);
}

/* Follow typedefs: the node they name, with the qualifiers gathered on the
   way. */
static int resolve(const zc_table *t, int ty, int *quals) {
  int q = 0;
  for (int guard = 0; guard <= ZC_MAX_DEPTH + 1; guard++) {
    const znode *n = &t->nodes.v[ty];
    q |= n->quals;
    if (n->kind != T_TYPEDEF)
      break;
    ty = t->typedefs.v[n->ref].type;
  }
  if (quals)
    *quals = q | t->nodes.v[ty].quals;
  return ty;
}

/* ---------------------------------------------------------------------- */
/* Sizes and why a type cannot be used by value */

static int64_t type_align(const zc_table *t, int ty);

static int64_t typedef_align(const zc_table *t, int ty) {
  /* the first aligned typedef on the way down, if any */
  for (int guard = 0; guard <= ZC_MAX_DEPTH + 1; guard++) {
    const znode *n = &t->nodes.v[ty];
    if (n->kind != T_TYPEDEF)
      return 0;
    const ztypedef *d = &t->typedefs.v[n->ref];
    if (d->aligned)
      return d->aligned;
    ty = d->type;
  }
  return 0;
}

/* The alignment a typedef's `aligned` gives a type, or an array's
   element, which canonical type text does not carry (#33); 0 when no
   typedef gives one. */
static int64_t own_align(const zc_table *t, int ty) {
  for (int guard = 0; guard <= ZC_MAX_DEPTH + 1; guard++) {
    int64_t al = typedef_align(t, ty);
    if (al)
      return al;
    int r = resolve(t, ty, NULL);
    if (t->nodes.v[r].kind != T_ARRAY)
      return 0;
    ty = t->nodes.v[r].ref;
  }
  return 0;
}

/* Why a value of the type has no size, or NULL; `buf` holds the text. */
static const char *value_problem(const zc_table *t, int ty, char *buf, size_t n) {
  int r = resolve(t, ty, NULL);
  const znode *k = &t->nodes.v[r];
  switch (k->kind) {
  case T_VOID:
    return "`void` has no size";
  case T_FUNC:
    return "a function type has no size";
  case T_BAD:
    snprintf(buf, n, "%s", STR(t, k->a));
    return buf;
  case T_AGG: {
    const zagg *a = &t->aggs.v[k->ref];
    if (a->reason != NOSTR) {
      snprintf(buf, n, "%s", STR(t, a->reason));
      return buf;
    }
    return NULL;
  }
  case T_ENUM: {
    const zenum *e = &t->enums.v[k->ref];
    if (!e->defined) {
      snprintf(buf, n, "`enum %s` is declared without its enumerators",
               e->tag != NOSTR ? STR(t, e->tag) : "");
      return buf;
    }
    return NULL;
  }
  case T_ARRAY:
    if (k->n < 0)
      return "an array of unknown length has no size";
    return value_problem(t, k->ref, buf, n);
  default:
    return NULL;
  }
}

static int64_t type_size(const zc_table *t, int ty) {
  int r = resolve(t, ty, NULL);
  const znode *k = &t->nodes.v[r];
  switch (k->kind) {
  case T_SCALAR:
    return scalars[k->ref].size;
  case T_PTR:
    return (int64_t)sizeof(void *);
  case T_AGG:
    return t->aggs.v[k->ref].size;
  case T_ENUM:
    return scalars[t->enums.v[k->ref].scalar].size;
  case T_ARRAY:
    return k->n < 0 ? 0 : k->n * type_size(t, k->ref);
  default:
    return 0;
  }
}

static int64_t type_align(const zc_table *t, int ty) {
  int64_t al = typedef_align(t, ty);
  if (al)
    return al;
  int r = resolve(t, ty, NULL);
  const znode *k = &t->nodes.v[r];
  switch (k->kind) {
  case T_SCALAR:
    return scalars[k->ref].align;
  case T_PTR:
    return (int64_t)_Alignof(void *);
  case T_AGG:
    return t->aggs.v[k->ref].align;
  case T_ENUM:
    return scalars[t->enums.v[k->ref].scalar].align;
  case T_ARRAY:
    return type_align(t, k->ref);
  default:
    return 1;
  }
}

/* ---------------------------------------------------------------------- */
/* Constant expressions */

/* A floating value is a `float` (bits 32) or a `double` (bits 64), held
   as a double either way. */
typedef struct {
  int is_float, is_unsigned, bits;
  uint64_t u; /* the value's bits, sign-extended to 64 when signed */
  double d;
} zval;

static zval ival(int64_t v) { return (zval){0, 0, 32, (uint64_t)v, 0}; }

static int64_t sval(zval v) {
  uint64_t u = v.u;
  if (u <= (uint64_t)INT64_MAX)
    return (int64_t)u;
  return -(int64_t)(~u) - 1;
}

static double as_double(zval v) {
  if (v.is_float)
    return v.d;
  return v.is_unsigned ? (double)v.u : (double)sval(v);
}

/* An integer converts to float directly, rounded once (C11 6.3.1.4). */
static float as_float(zval v) {
  if (v.is_float)
    return (float)v.d;
  return v.is_unsigned ? (float)v.u : (float)sval(v);
}

/* The usual arithmetic conversions with a floating operand (C11 6.3.1.8):
   float when neither operand is a double, which the supported targets
   evaluate in float (FLT_EVAL_METHOD 0). */
static int single_of(zval a, zval b) {
  return (!a.is_float || a.bits == 32) && (!b.is_float || b.bits == 32);
}

static int long_bits(void) { return (int)(sizeof(long) * 8); }

/* The value as an integer of `bits` bits: unsigned wraps; signed must fit. */
static zval fit(zp *p, zval v, int bits, int is_unsigned, const char *what) {
  v.bits = bits;
  v.is_unsigned = is_unsigned;
  if (bits == 32) {
    if (is_unsigned) {
      v.u &= 0xFFFFFFFFu;
    } else {
      int64_t s = sval(v);
      if (s < INT32_MIN || s > INT32_MAX) {
        if (!p->noeval)
          fail(p, "%s overflows `int`", what);
        v.u = 0;
      }
    }
  }
  return v;
}

/* Usual arithmetic conversions of two integers: (bits, unsigned). */
static void common(zval a, zval b, int *bits, int *uns) {
  if (a.bits == b.bits) {
    *bits = a.bits;
    *uns = a.is_unsigned || b.is_unsigned;
  } else if (a.bits > b.bits) {
    *bits = a.bits;
    *uns = a.is_unsigned;
  } else {
    *bits = b.bits;
    *uns = b.is_unsigned;
  }
}

static zval binop(zp *p, int op, zval a, zval b) {
  if ((a.is_float || b.is_float) && single_of(a, b)) {
    float x = as_float(a), y = as_float(b), f;
    zval r = {1, 0, 32, 0, 0};
    switch (op) {
    case '+': f = x + y; break;
    case '-': f = x - y; break;
    case '*': f = x * y; break;
    case '/': f = x / y; break;
    case '<': return ival(x < y);
    case '>': return ival(x > y);
    case P_LE: return ival(x <= y);
    case P_GE: return ival(x >= y);
    case P_EQ: return ival(x == y);
    case P_NE: return ival(x != y);
    default:
      if (!p->noeval)
        fail(p, "this operator needs integers, not floating values");
      return ival(0);
    }
    r.d = (double)f;
    return r;
  }
  if (a.is_float || b.is_float) {
    double x = as_double(a), y = as_double(b);
    zval r = {1, 0, 64, 0, 0};
    switch (op) {
    case '+': r.d = x + y; return r;
    case '-': r.d = x - y; return r;
    case '*': r.d = x * y; return r;
    case '/': r.d = x / y; return r;
    case '<': return ival(x < y);
    case '>': return ival(x > y);
    case P_LE: return ival(x <= y);
    case P_GE: return ival(x >= y);
    case P_EQ: return ival(x == y);
    case P_NE: return ival(x != y);
    default:
      if (!p->noeval)
        fail(p, "this operator needs integers, not floating values");
      return ival(0);
    }
  }
  int bits, uns;
  if (op == P_SHL || op == P_SHR) {
    bits = a.bits;
    uns = a.is_unsigned;
  } else {
    common(a, b, &bits, &uns);
  }
  zval r = {0, uns, bits, 0, 0};
  if (uns) {
    uint64_t mask = bits == 32 ? 0xFFFFFFFFu : UINT64_MAX;
    uint64_t x = a.u & mask, y = b.u & mask;
    if (!b.is_unsigned && (op == P_SHL || op == P_SHR) && sval(b) < 0) {
      if (!p->noeval)
        fail(p, "a shift by a negative count");
      return r;
    }
    switch (op) {
    case '+': r.u = x + y; break;
    case '-': r.u = x - y; break;
    case '*': r.u = x * y; break;
    case '/':
    case '%':
      if (y == 0) {
        if (!p->noeval)
          fail(p, "division by zero");
        return r;
      }
      r.u = op == '/' ? x / y : x % y;
      break;
    case '&': r.u = x & y; break;
    case '|': r.u = x | y; break;
    case '^': r.u = x ^ y; break;
    case P_SHL:
    case P_SHR:
      if (b.u >= (uint64_t)bits) {
        if (!p->noeval)
          fail(p, "a shift by %" PRIu64 " bits of a %d-bit value", b.u, bits);
        return r;
      }
      r.u = op == P_SHL ? x << b.u : x >> b.u;
      break;
    case '<': return ival(x < y);
    case '>': return ival(x > y);
    case P_LE: return ival(x <= y);
    case P_GE: return ival(x >= y);
    case P_EQ: return ival(x == y);
    case P_NE: return ival(x != y);
    }
    r.u &= mask;
    return r;
  }
  int64_t x = sval(a), y = sval(b);
  int64_t mx = bits == 32 ? INT32_MAX : INT64_MAX, mn = bits == 32 ? INT32_MIN : INT64_MIN;
  int64_t v = 0;
  int over = 0;
  switch (op) {
  case '+':
    over = (y > 0 && x > mx - y) || (y < 0 && x < mn - y);
    if (!over)
      v = x + y;
    break;
  case '-':
    over = (y < 0 && x > mx + y) || (y > 0 && x < mn + y);
    if (!over)
      v = x - y;
    break;
  case '*':
    if (x != 0 && y != 0) {
      if (x > 0)
        over = y > 0 ? x > mx / y : y < mn / x;
      else
        over = y > 0 ? x < mn / y : x < mx / y;
    }
    if (!over)
      v = x * y;
    break;
  case '/':
  case '%':
    if (y == 0) {
      if (!p->noeval)
        fail(p, "division by zero");
      return r;
    }
    if (x == mn && y == -1) {
      over = 1;
      break;
    }
    v = op == '/' ? x / y : x % y;
    break;
  case '&': v = x & y; break;
  case '|': v = x | y; break;
  case '^': v = x ^ y; break;
  case P_SHL:
  case P_SHR: {
    int64_t n = b.is_unsigned ? (b.u > 1000 ? 1000 : (int64_t)b.u) : sval(b);
    if (n < 0 || n >= bits) {
      if (!p->noeval)
        fail(p, "a shift by %" PRId64 " bits of a %d-bit value", n, bits);
      return r;
    }
    if (op == P_SHR) {
      v = x >= 0 ? x >> n : -((-(x + 1)) >> n) - 1;
    } else {
      if (x < 0) {
        if (!p->noeval)
          fail(p, "a left shift of a negative value");
        return r;
      }
      over = x > (mx >> n);
      if (!over)
        v = (int64_t)((uint64_t)x << n);
    }
    break;
  }
  case '<': return ival(x < y);
  case '>': return ival(x > y);
  case P_LE: return ival(x <= y);
  case P_GE: return ival(x >= y);
  case P_EQ: return ival(x == y);
  case P_NE: return ival(x != y);
  }
  if (over) {
    if (!p->noeval)
      fail(p, "the expression overflows a %d-bit signed integer", bits);
    return r;
  }
  r.u = (uint64_t)v;
  return r;
}

static int truthy(zval v) { return v.is_float ? v.d != 0 : v.u != 0; }

/* Integer literals: value and type, by C's rules for each base. */
static zval parse_int_literal(zp *p, const ztok *k) {
  const char *s = p->src + k->pos;
  size_t n = k->len, i = 0;
  int base = 10;
  if (n > 1 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) {
    base = 16;
    i = 2;
  } else if (n > 1 && s[0] == '0' && (s[1] == 'b' || s[1] == 'B')) {
    base = 2;
    i = 2;
  } else if (s[0] == '0') {
    base = 8;
  }
  uint64_t v = 0;
  size_t digits = 0;
  int over = 0;
  for (; i < n; i++) {
    int c = (unsigned char)s[i], d;
    if (c == '\'')
      continue;
    if (c >= '0' && c <= '9')
      d = c - '0';
    else if (base == 16 && c >= 'a' && c <= 'f')
      d = c - 'a' + 10;
    else if (base == 16 && c >= 'A' && c <= 'F')
      d = c - 'A' + 10;
    else
      break;
    if (d >= base)
      fail(p, "`%.*s` is not a valid number", (int)n, s);
    if (v > (UINT64_MAX - (uint64_t)d) / (uint64_t)base)
      over = 1;
    v = v * (uint64_t)base + (uint64_t)d;
    digits++;
  }
  if ((base == 16 || base == 2) && digits == 0)
    fail(p, "`%.*s` is not a valid number", (int)n, s);
  if (over)
    fail(p, "`%.*s` does not fit in 64 bits", (int)n, s);
  int u = 0, l = 0;
  for (; i < n; i++) {
    int c = s[i];
    if ((c == 'u' || c == 'U') && !u)
      u = 1;
    else if ((c == 'l' || c == 'L') && l < 2 && (l == 0 || s[i - 1] == c))
      l++;
    else
      fail(p, "`%.*s` is not a valid number", (int)n, s);
  }
  int lb = long_bits();
  /* candidate types in order: (bits, unsigned) */
  struct {
    int bits, uns;
  } cand[6];
  int nc = 0;
#define ADD(b_, u_) (cand[nc].bits = (b_), cand[nc].uns = (u_), nc++)
  if (l == 0) {
    if (!u)
      ADD(32, 0);
    if (u || base != 10)
      ADD(32, 1);
  }
  if (l <= 1) {
    if (!u)
      ADD(lb, 0);
    if (u || base != 10)
      ADD(lb, 1);
  }
  if (!u)
    ADD(64, 0);
  if (u || base != 10)
    ADD(64, 1);
#undef ADD
  for (int c = 0; c < nc; c++) {
    uint64_t max = cand[c].bits == 32 ? (cand[c].uns ? 0xFFFFFFFFu : INT32_MAX)
                                      : (cand[c].uns ? UINT64_MAX : (uint64_t)INT64_MAX);
    if (v <= max)
      return (zval){0, cand[c].uns, cand[c].bits, v, 0};
  }
  fail(p, "`%.*s` is too large for any signed type", (int)n, s);
}

/* A hexadecimal floating constant, exactly when it has at most 53
   significant bits; zc_print() writes doubles this way. */
static int parse_hex_float(const char *s, size_t n, double *out) {
  size_t i = 2;
  uint64_t m = 0;
  int exp2 = 0, any = 0, dot = 0, over = 0;
  for (; i < n; i++) {
    int c = (unsigned char)s[i], d;
    if (c == '.' && !dot) {
      dot = 1;
      continue;
    }
    if (c >= '0' && c <= '9')
      d = c - '0';
    else if (c >= 'a' && c <= 'f')
      d = c - 'a' + 10;
    else if (c >= 'A' && c <= 'F')
      d = c - 'A' + 10;
    else
      break;
    any = 1;
    if (m >> 56) {
      over = 1;
      if (!dot)
        exp2 += 4;
      continue;
    }
    m = m * 16 + (uint64_t)d;
    if (dot)
      exp2 -= 4;
  }
  if (!any || over || i >= n || (s[i] != 'p' && s[i] != 'P'))
    return 0;
  i++;
  int sign = 1;
  if (i < n && (s[i] == '+' || s[i] == '-')) {
    sign = s[i] == '-' ? -1 : 1;
    i++;
  }
  long e = 0;
  int ed = 0;
  for (; i < n && s[i] >= '0' && s[i] <= '9'; i++) {
    if (e < 100000)
      e = e * 10 + (s[i] - '0');
    ed = 1;
  }
  if (!ed)
    return 0;
  for (; i < n; i++)
    if (s[i] != 'f' && s[i] != 'F' && s[i] != 'l' && s[i] != 'L')
      return 0;
  if (m >> 53)
    return 0;
  long total = (long)exp2 + sign * e;
  double v = (double)m;
  if (m == 0) {
    *out = 0;
    return 1;
  }
  for (long k = 0; k < total; k++)
    v *= 2.0;
  for (long k = 0; k > total && v != 0; k--)
    v *= 0.5;
  *out = v;
  return 1;
}

static zval parse_number(zp *p, const ztok *k) {
  const char *s = p->src + k->pos;
  size_t n = k->len;
  int is_hex = n > 1 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X');
  int is_float = 0;
  for (size_t i = 0; i < n; i++) {
    char c = s[i];
    if (c == '.' || (!is_hex && (c == 'e' || c == 'E')) || (is_hex && (c == 'p' || c == 'P')))
      is_float = 1;
  }
  if (!is_float)
    return parse_int_literal(p, k);
  int is_l = s[n - 1] == 'l' || s[n - 1] == 'L';
  if (is_l)
    p->ldouble = 1; /* its value is never bound (#44) */
  double d = 0;
  int is_f = 0;
  if (is_hex) {
    if (!parse_hex_float(s, n, &d) && !is_l)
      fail(p, "`%.*s` is not a hexadecimal floating constant zuffi reads exactly", (int)n, s);
  } else {
    char buf[128];
    if (n >= sizeof buf)
      fail(p, "`%.*s...` is too long a number", 20, s);
    memcpy(buf, s, n);
    buf[n] = '\0';
    size_t m = n;
    while (m > 0 && (buf[m - 1] == 'f' || buf[m - 1] == 'F' || buf[m - 1] == 'l' ||
                     buf[m - 1] == 'L')) {
      if (buf[m - 1] == 'f' || buf[m - 1] == 'F')
        is_f = 1;
      buf[--m] = '\0';
    }
    char *end;
    d = strtod(buf, &end);
    if (*end != '\0' || m == 0)
      fail(p, "`%.*s` is not a valid number", (int)n, s);
    if (!is_l && (d != d || d > DBL_MAX || d < -DBL_MAX))
      fail(p, "`%.*s` is out of range for `double`", (int)n, s);
  }
  if (is_hex) {
    size_t m = n;
    while (m > 0 && (s[m - 1] == 'f' || s[m - 1] == 'F'))
      is_f = 1, m--;
  }
  if (is_f) {
    if (d >= FLT_LIMIT || d <= -FLT_LIMIT)
      fail(p, "`%.*s` is out of range for `float`", (int)n, s);
    d = (double)(float)d;
  }
  return (zval){1, 0, is_f ? 32 : 64, 0, d};
}

/* Decode one escape or character of a literal at s[*i]. */
static int lit_char(zp *p, const char *s, size_t n, size_t *i) {
  int c = (unsigned char)s[*i];
  if (c != '\\') {
    (*i)++;
    return c;
  }
  (*i)++;
  if (*i >= n)
    fail(p, "a literal ends in `\\`");
  c = (unsigned char)s[(*i)++];
  switch (c) {
  case 'n': return '\n';
  case 't': return '\t';
  case 'r': return '\r';
  case 'a': return '\a';
  case 'b': return '\b';
  case 'f': return '\f';
  case 'v': return '\v';
  case 'e': return 27;
  case '\\': case '\'': case '"': case '?': return c;
  case 'x': {
    int v = 0, k = 0;
    while (*i < n) {
      int d = (unsigned char)s[*i];
      int x = d >= '0' && d <= '9' ? d - '0' : d >= 'a' && d <= 'f' ? d - 'a' + 10
                                             : d >= 'A' && d <= 'F' ? d - 'A' + 10 : -1;
      if (x < 0)
        break;
      v = v * 16 + x;
      if (v > 255)
        fail(p, "a `\\x` escape past 255");
      (*i)++;
      k++;
    }
    if (!k)
      fail(p, "a `\\x` escape with no digits");
    return v;
  }
  default:
    if (c >= '0' && c <= '7') {
      int v = c - '0', k = 1;
      while (k < 3 && *i < n && s[*i] >= '0' && s[*i] <= '7') {
        v = v * 8 + (s[(*i)++] - '0');
        k++;
      }
      if (v > 255)
        fail(p, "an octal escape past 255");
      return v;
    }
    fail(p, "unknown escape `\\%c`", c);
  }
}

static zval parse_char_literal(zp *p, const ztok *k) {
  const char *s = p->src + k->pos;
  if (s[0] != '\'')
    fail(p, "wide and Unicode character constants are not supported");
  size_t i = 1, n = k->len - 1;
  if (i >= n)
    fail(p, "an empty character constant");
  int c = lit_char(p, s, n, &i);
  if (i != n)
    fail(p, "a character constant holds one character");
  /* char's signedness decides the int it becomes */
  if (scalars[S_CHAR].is_signed && c > 127)
    c -= 256;
  return ival(c);
}

static int is_type_start(zp *p, const ztok *k);
static int type_name(zp *p);
static zval cond_expr(zp *p);

/* The value cast to type ty. */
static zval cast_to(zp *p, int ty, zval v) {
  int r = resolve(p->t, ty, NULL);
  const znode *k = &p->t->nodes.v[r];
  int s;
  if (k->kind == T_ENUM)
    s = p->t->enums.v[k->ref].scalar;
  else if (k->kind == T_SCALAR)
    s = k->ref;
  else if (k->kind == T_VOID)
    return ival(0);
  else
    fail(p, "a constant expression can only cast to a number type");
  const zscalar *sc = &scalars[s];
  if (!sc->is_int) {
    if (s == S_LDOUBLE)
      p->ldouble = 1;
    if (s != S_FLOAT)
      return (zval){1, 0, 64, 0, as_double(v)};
    /* C11 6.3.1.5: a finite value past float's range (one that rounds
       beyond FLT_MAX) is undefined; an infinity is a float's too */
    if (v.is_float &&
        ((v.d >= FLT_LIMIT && v.d <= DBL_MAX) || (v.d <= -FLT_LIMIT && v.d >= -DBL_MAX)))
      fail(p, "the value is out of range for `float`");
    return (zval){1, 0, 32, 0, (double)as_float(v)};
  }
  if (sc->size > 8)
    fail(p, "a constant expression cannot hold a 128-bit integer");
  if (s == S_BOOL)
    return ival(truthy(v));
  int bits = sc->size * 8;
  uint64_t u;
  if (v.is_float) {
    /* C11 6.3.1.4: the value truncated toward zero, which must fit the
       type (else undefined); doubles from 2^52 up are whole already */
    double d = v.d;
    double w = d > -4503599627370496.0 && d < 4503599627370496.0 ? (double)(int64_t)d : d;
    double hi = sc->is_signed ? (double)(UINT64_C(1) << (bits - 1))
                : bits == 64  ? 18446744073709551616.0
                              : (double)(UINT64_C(1) << bits);
    double lo = sc->is_signed ? -hi : 0.0;
    if (!(w >= lo && w < hi))
      fail(p, "the value does not fit `%s`", sc->name);
    u = w < 0 ? (uint64_t)(int64_t)w : (uint64_t)w;
  } else {
    u = v.u;
  }
  if (bits < 64) {
    uint64_t mask = (UINT64_C(1) << bits) - 1;
    u &= mask;
    if (sc->is_signed && (u >> (bits - 1)))
      u |= ~mask;
  }
  if (bits <= 32) {
    /* promoted to int (or unsigned int for a 32-bit unsigned type) */
    int uns = bits == 32 && !sc->is_signed;
    return (zval){0, uns, 32, uns ? (u & 0xFFFFFFFFu) : u, 0};
  }
  return (zval){0, !sc->is_signed, 64, u, 0};
}

static zval unary_expr(zp *p);

static zval sizeof_like(zp *p, int is_align) {
  int paren = accept(p, '(');
  if (!paren || !is_type_start(p, cur(p)))
    fail(p, "zuffi reads `%s` of a type in parentheses only", is_align ? "_Alignof" : "sizeof");
  int saved = p->no_define;
  p->no_define = 1;
  int ty = type_name(p);
  p->no_define = saved;
  expect(p, ')', "`)`");
  char buf[256];
  const char *why = value_problem(p->t, ty, buf, sizeof buf);
  if (why && p->in_assert) {
    /* the assertion is the compiler's check, which zuffi cannot make */
    p->unknown = 1;
    return (zval){0, 1, (int)(sizeof(size_t) * 8), 1, 0};
  }
  if (why)
    fail(p, "%s: %s", is_align ? "_Alignof" : "sizeof", why);
  int64_t v = is_align ? type_align(p->t, ty) : type_size(p->t, ty);
  return (zval){0, 1, (int)(sizeof(size_t) * 8), (uint64_t)v, 0};
}

static zval primary(zp *p) {
  ztok *k = cur(p);
  if (k->kind == K_NUM) {
    p->i++;
    return parse_number(p, k);
  }
  if (k->kind == K_CHAR) {
    p->i++;
    return parse_char_literal(p, k);
  }
  if (k->kind == K_IDENT) {
    if (accept_word(p, "__extension__"))
      return unary_expr(p);
    int e = find_enumerator_n(p->t, p->src + k->pos, k->len);
    if (e >= 0) {
      p->i++;
      int64_t v = p->t->enumerators.v[e].value;
      zval r = {0, 0, (v >= INT32_MIN && v <= INT32_MAX) ? 32 : 64, (uint64_t)v, 0};
      return r;
    }
    int c = find_const_n(p->t, p->src + k->pos, k->len);
    if (c >= 0 && p->t->consts.v[c].kind != C_STRING) {
      p->i++;
      const zconst *x = &p->t->consts.v[c];
      if (x->kind == C_FLOAT)
        return (zval){1, 0, x->bits == 32 ? 32 : 64, 0, x->d};
      return (zval){0, x->is_unsigned, x->bits, x->u, 0};
    }
    fail(p, "`%.*s` is not a constant zuffi knows", (int)k->len, p->src + k->pos);
  }
  if (accept(p, '(')) {
    /* one level per parenthesis: unary_expr() counts it */
    zval v = cond_expr(p);
    expect(p, ')', "`)`");
    return v;
  }
  char d[64];
  describe(p, k, d, sizeof d);
  fail(p, "expected a constant, found %s", d);
}

static zval unary_expr(zp *p) {
  enter(p);
  zval v;
  if (accept(p, '+')) {
    v = unary_expr(p);
    if (!v.is_float && v.bits < 32)
      v.bits = 32;
  } else if (accept(p, '-')) {
    v = unary_expr(p);
    if (v.is_float)
      v.d = -v.d;
    else
      v = binop(p, '-', (zval){0, v.is_unsigned, v.bits, 0, 0}, v);
  } else if (accept(p, '~')) {
    v = unary_expr(p);
    if (v.is_float)
      fail(p, "`~` needs an integer");
    v.u = ~v.u;
    if (v.bits == 32 && v.is_unsigned)
      v.u &= 0xFFFFFFFFu;
  } else if (accept(p, '!')) {
    v = ival(!truthy(unary_expr(p)));
  } else if (accept_word(p, "sizeof")) {
    v = sizeof_like(p, 0);
  } else if (accept_word(p, "_Alignof") || accept_word(p, "__alignof__") ||
             accept_word(p, "__alignof") || accept_word(p, "alignof")) {
    v = sizeof_like(p, 1);
  } else if (at(p, '(') && is_type_start(p, peek_tok(p, 1))) {
    p->i++;
    int saved = p->no_define;
    p->no_define = 1;
    int ty = type_name(p);
    p->no_define = saved;
    expect(p, ')', "`)`");
    v = cast_to(p, ty, unary_expr(p));
  } else {
    v = primary(p);
  }
  leave(p);
  return v;
}

static int binop_prec(const ztok *k) {
  if (k->kind != K_PUNCT)
    return -1;
  switch (k->punct) {
  case '*': case '/': case '%': return 10;
  case '+': case '-': return 9;
  case P_SHL: case P_SHR: return 8;
  case '<': case '>': case P_LE: case P_GE: return 7;
  case P_EQ: case P_NE: return 6;
  case '&': return 5;
  case '^': return 4;
  case '|': return 3;
  case P_ANDAND: return 2;
  case P_OROR: return 1;
  default: return -1;
  }
}

static zval binary_expr(zp *p, int minprec) {
  zval lhs = unary_expr(p);
  for (;;) {
    ztok *k = cur(p);
    int prec = binop_prec(k);
    if (prec < minprec)
      return lhs;
    int op = k->punct;
    p->i++;
    if (op == P_ANDAND || op == P_OROR) {
      int skip = op == P_ANDAND ? !truthy(lhs) : truthy(lhs);
      p->noeval += skip;
      zval rhs = binary_expr(p, prec + 1);
      p->noeval -= skip;
      lhs = ival(op == P_ANDAND ? (truthy(lhs) && truthy(rhs)) : (truthy(lhs) || truthy(rhs)));
    } else {
      zval rhs = binary_expr(p, prec + 1);
      lhs = binop(p, op, lhs, rhs);
    }
  }
}

static zval cond_expr(zp *p) {
  zval c = binary_expr(p, 1);
  if (!accept(p, '?'))
    return c;
  int t = truthy(c);
  p->noeval += !t;
  zval a = cond_expr(p);
  p->noeval -= !t;
  expect(p, ':', "`:`");
  p->noeval += t;
  zval b = cond_expr(p);
  p->noeval -= t;
  if (a.is_float || b.is_float) {
    if (single_of(a, b))
      return (zval){1, 0, 32, 0, (double)(t ? as_float(a) : as_float(b))};
    zval r = {1, 0, 64, 0, t ? as_double(a) : as_double(b)};
    return r;
  }
  int bits, uns;
  common(a, b, &bits, &uns);
  zval r = t ? a : b;
  return fit(p, r, bits, uns, "the expression");
}

static int64_t int_expr(zp *p, const char *what) {
  int line = cur(p)->line, col = cur(p)->col;
  int saved = p->ldouble;
  p->ldouble = 0;
  zval v = cond_expr(p);
  if (p->ldouble)
    fail_at(p, line, col, "%s: " LDOUBLE_REASON, what);
  p->ldouble = saved;
  if (v.is_float)
    fail_at(p, line, col, "%s must be an integer constant", what);
  if (v.is_unsigned && v.u > (uint64_t)INT64_MAX)
    fail_at(p, line, col, "%s is too large", what);
  return sval(v);
}

/* ---------------------------------------------------------------------- */
/* Attributes */

typedef struct {
  int packed;
  int64_t aligned; /* 0 when not given */
  int64_t vector;  /* vector_size(n), 0 when not given */
  uint32_t mode;   /* mode(x) spelling, NOSTR when not given */
  uint32_t label;  /* __asm__("name"), NOSTR when not given */
} zattrs;

static void attrs_init(zattrs *a) {
  memset(a, 0, sizeof *a);
  a->mode = NOSTR;
  a->label = NOSTR;
}

static int64_t pow2_arg(zp *p, const char *what) {
  int line = cur(p)->line, col = cur(p)->col;
  int64_t v = int_expr(p, what);
  if (v < 1 || v > ZC_MAX_ALIGN || (v & (v - 1)) != 0)
    fail_at(p, line, col, "%s must be a power of two from 1 to %d, not %" PRId64, what,
            ZC_MAX_ALIGN, v);
  return v;
}

static void skip_balanced(zp *p) {
  /* at '(' : skip to after the matching ')' */
  int line = cur(p)->line, col = cur(p)->col;
  int level = 0;
  do {
    ztok *k = cur(p);
    if (k->kind == K_EOF || k->kind == K_EOD)
      fail_at(p, line, col, "a parenthesis is not closed");
    if (is_punct(k, '('))
      level++;
    else if (is_punct(k, ')'))
      level--;
    p->i++;
  } while (level > 0);
}

static int attr_name_is(zp *p, const ztok *k, const char *w) {
  /* `packed` and `__packed__` alike */
  if (k->kind != K_IDENT)
    return 0;
  const char *s = p->src + k->pos;
  size_t n = k->len;
  if (n > 4 && s[0] == '_' && s[1] == '_' && s[n - 1] == '_' && s[n - 2] == '_') {
    s += 2;
    n -= 4;
  }
  return strlen(w) == n && memcmp(s, w, n) == 0;
}

static void parse_gnu_attribute(zp *p, zattrs *a) {
  expect(p, '(', "`(` after `__attribute__`");
  expect(p, '(', "`((` after `__attribute__`");
  while (!at(p, ')')) {
    if (accept(p, ','))
      continue;
    ztok *k = cur(p);
    if (k->kind != K_IDENT)
      fail(p, "expected an attribute name");
    p->i++;
    if (attr_name_is(p, k, "packed")) {
      a->packed = 1;
      if (at(p, '('))
        skip_balanced(p);
    } else if (attr_name_is(p, k, "aligned")) {
      if (accept(p, '(')) {
        int64_t v = pow2_arg(p, "an alignment");
        if (v > a->aligned)
          a->aligned = v;
        expect(p, ')', "`)`");
      } else if (a->aligned < BIGGEST_ALIGN) {
        a->aligned = BIGGEST_ALIGN;
      }
    } else if (attr_name_is(p, k, "vector_size")) {
      expect(p, '(', "`(`");
      a->vector = pow2_arg(p, "a vector size");
      expect(p, ')', "`)`");
    } else if (attr_name_is(p, k, "mode")) {
      expect(p, '(', "`(`");
      ztok *m = cur(p);
      if (m->kind != K_IDENT)
        fail(p, "expected a mode name");
      p->i++;
      char buf[64];
      snprintf(buf, sizeof buf, "mode(%.*s)", (int)(m->len < 40 ? m->len : 40),
               p->src + m->pos);
      a->mode = intern(p, buf, strlen(buf));
      expect(p, ')', "`)`");
    } else if (at(p, '(')) {
      skip_balanced(p);
    }
  }
  expect(p, ')', "`))`");
  expect(p, ')', "`))`");
}

static uint32_t parse_asm_label(zp *p) {
  expect(p, '(', "`(` after `__asm__`");
  sbuf *b = &p->lit;
  b->n = 0;
  b->oom = 0;
  int any = 0;
  while (cur(p)->kind == K_STR) {
    ztok *k = cur(p);
    const char *s = p->src + k->pos;
    if (s[0] != '"') {
      fail(p, "an asm label must be a plain string");
    }
    size_t i = 1, n = k->len - 1;
    while (i < n) {
      char ch = (char)lit_char(p, s, n, &i);
      sb_add(b, &ch, 1);
    }
    p->i++;
    any = 1;
  }
  if (!any || b->oom) {
    if (!any)
      fail(p, "an asm label must be a string");
    oom(p);
  }
  uint32_t id = intern(p, sb_str(b), b->n);
  expect(p, ')', "`)`");
  return id;
}

static int is_ignored_word(zp *p, const ztok *k) {
  static const char *words[] = {
      "__cdecl",   "__stdcall",       "__fastcall",       "__thiscall", "__vectorcall",
      "_cdecl",    "_stdcall",        "_fastcall",        "__ptr32",    "__ptr64",
      "_Nonnull",  "_Nullable",       "_Nullable_result", "_Null_unspecified",
      "__w64",     "__unaligned",     "__sptr",           "__uptr",     "__nonnull",
      "__nullable", "__kindof"};
  for (size_t i = 0; i < sizeof words / sizeof words[0]; i++)
    if (tok_is(p, k, words[i]))
      return 1;
  return 0;
}

/* Attributes and keywords that may sit anywhere among specifiers or in a
   declarator; returns 1 if one was read. */
static int parse_attribute_like(zp *p, zattrs *a) {
  ztok *k = cur(p);
  if (k->kind != K_IDENT)
    return 0;
  if (tok_is(p, k, "__attribute__") || tok_is(p, k, "__attribute")) {
    p->i++;
    parse_gnu_attribute(p, a);
    return 1;
  }
  if (tok_is(p, k, "__declspec")) {
    p->i++;
    if (!at(p, '('))
      fail(p, "expected `(` after `__declspec`");
    skip_balanced(p);
    return 1;
  }
  if (tok_is(p, k, "__asm__") || tok_is(p, k, "__asm") || tok_is(p, k, "asm")) {
    p->i++;
    while (accept_word(p, "volatile") || accept_word(p, "__volatile__"))
      ;
    a->label = parse_asm_label(p);
    return 1;
  }
  if (tok_is(p, k, "_Alignas") || tok_is(p, k, "alignas")) {
    p->i++;
    expect(p, '(', "`(`");
    int64_t v;
    if (is_type_start(p, cur(p))) {
      int saved = p->no_define;
      p->no_define = 1;
      int ty = type_name(p);
      p->no_define = saved;
      char buf[256];
      const char *why = value_problem(p->t, ty, buf, sizeof buf);
      if (why)
        fail(p, "_Alignas: %s", why);
      v = type_align(p->t, ty);
    } else {
      v = pow2_arg(p, "an alignment");
    }
    expect(p, ')', "`)`");
    if (v > a->aligned)
      a->aligned = v;
    return 1;
  }
  if (is_ignored_word(p, k) || tok_is(p, k, "__extension__")) {
    p->i++;
    return 1;
  }
  return 0;
}

/* ---------------------------------------------------------------------- */
/* Declaration specifiers */

enum { CTX_TOP, CTX_MEMBER, CTX_PARAM, CTX_TYPENAME };

typedef struct {
  int base;        /* node */
  int is_typedef;  /* the `typedef` storage class */
  int defines_anon; /* the specifiers defined an anonymous struct or union */
  zattrs attrs;
} zspec;

static int parse_struct(zp *p, int is_union, zattrs *outer);
static int parse_enum(zp *p, zattrs *outer);

static const char *const type_words[] = {
    "void",     "char",      "short",     "int",       "long",       "float",
    "double",   "signed",    "unsigned",  "_Bool",     "bool",       "__int128",
    "_Complex", "__complex__", "struct",  "union",     "enum",       "__signed__",
    "__signed", "const",     "volatile",  "restrict",  "__restrict", "__restrict__",
    "__const",  "__const__", "__volatile__", "__volatile", "_Atomic", "__builtin_va_list",
    "__float128", "_Float128", "_Float16", "__fp16",   "__bf16",     "_Float32",
    "_Float64", "_Float32x", "_Float64x", "_Decimal32", "_Decimal64", "_Decimal128",
    "__int128_t", "__uint128_t", "__attribute__", "__attribute", "__extension__",
    "_Alignas", "alignas",  "__declspec", "_Imaginary", "typeof",    "__typeof__",
    "__typeof", "typeof_unqual", "__typeof_unqual__"};

/* gcc's and clang's builtin aarch64 vector types, which glibc's
   <bits/math-vector.h> names: AdvSIMD `__Float32x4_t` (also __Int, __Uint,
   __Poly, __Bfloat, __Mfloat, an element width, `x`, a count) and SVE
   `__SVFloat32_t`, `__SVBool_t`. Reserved names: zuffi reads them as types
   it does not support (D12). */
static int az_digit(char c) { return c >= '0' && c <= '9'; }

static int is_vector_builtin(zp *p, const ztok *k) {
  if (k->kind != K_IDENT || k->len < 6)
    return 0;
  const char *s = p->src + k->pos;
  size_t n = (size_t)k->len;
  if (s[0] != '_' || s[1] != '_' || s[n - 2] != '_' || s[n - 1] != 't')
    return 0;
  if (n > 6 && s[2] == 'S' && s[3] == 'V') {
    for (size_t i = 4; i < n - 2; i++)
      if (!(az_digit(s[i]) || (s[i] >= 'a' && s[i] <= 'z') || (s[i] >= 'A' && s[i] <= 'Z')))
        return 0;
    return s[4] >= 'A' && s[4] <= 'Z';
  }
  static const char *const kinds[] = {"Int", "Uint", "Float", "Poly", "Bfloat", "Mfloat"};
  for (size_t j = 0; j < sizeof kinds / sizeof kinds[0]; j++) {
    size_t kl = strlen(kinds[j]), i = 2 + kl;
    if (n <= i || strncmp(s + 2, kinds[j], kl) != 0)
      continue;
    size_t d = 0;
    while (i < n - 2 && az_digit(s[i]))
      i++, d++;
    if (!d || i >= n - 2 || s[i] != 'x')
      return 0;
    i++;
    d = 0;
    while (i < n - 2 && az_digit(s[i]))
      i++, d++;
    return d && i == n - 2;
  }
  return 0;
}

/* A keyword that begins or qualifies a type: never a declarator's name. */
static int is_type_keyword(zp *p, const ztok *k) {
  if (k->kind != K_IDENT)
    return 0;
  if (is_vector_builtin(p, k))
    return 1;
  for (size_t i = 0; i < sizeof type_words / sizeof type_words[0]; i++)
    if (tok_is(p, k, type_words[i]))
      return 1;
  return is_ignored_word(p, k);
}

/* `typedef` and the storage classes and function specifiers: keywords,
   so never a declarator's name either (`typedef void (static(void));`). */
static const char *const storage_words[] = {
    "typedef",  "extern",        "static",   "inline",       "__inline",
    "__inline__", "_Noreturn",   "__noreturn__", "register", "auto",
    "_Thread_local", "__thread", "thread_local", "constexpr"};

static int is_storage_word(zp *p, const ztok *k) {
  if (k->kind != K_IDENT)
    return 0;
  for (size_t i = 0; i < sizeof storage_words / sizeof storage_words[0]; i++)
    if (tok_is(p, k, storage_words[i]))
      return 1;
  return 0;
}

static int is_type_start(zp *p, const ztok *k) {
  return is_type_keyword(p, k) || is_type_name(p, k);
}

static int is_qual(zp *p, const ztok *k, int *q) {
  if (tok_is(p, k, "const") || tok_is(p, k, "__const") || tok_is(p, k, "__const__")) {
    *q = Q_CONST;
    return 1;
  }
  if (tok_is(p, k, "volatile") || tok_is(p, k, "__volatile__") || tok_is(p, k, "__volatile")) {
    *q = Q_VOLATILE;
    return 1;
  }
  if (tok_is(p, k, "restrict") || tok_is(p, k, "__restrict") || tok_is(p, k, "__restrict__")) {
    *q = Q_RESTRICT;
    return 1;
  }
  return 0;
}

static void parse_specifiers(zp *p, zspec *s, int ctx) {
  memset(s, 0, sizeof *s);
  attrs_init(&s->attrs);
  int n_void = 0, n_char = 0, n_short = 0, n_int = 0, n_long = 0, n_float = 0, n_double = 0;
  int n_signed = 0, n_unsigned = 0, n_bool = 0, n_int128 = 0, n_complex = 0, atomic = 0;
  int other = -1; /* a typedef, struct, union, enum or named node */
  int quals = 0;
  int start_line = cur(p)->line, start_col = cur(p)->col;
  for (;;) {
    ztok *k = cur(p);
    int q;
    if (k->kind != K_IDENT)
      break;
    if (parse_attribute_like(p, &s->attrs))
      continue;
    if (is_qual(p, k, &q)) {
      quals |= q;
      p->i++;
      continue;
    }
    if (tok_is(p, k, "typedef")) {
      if (ctx != CTX_TOP)
        fail(p, "`typedef` is not allowed here");
      s->is_typedef = 1;
      p->i++;
      continue;
    }
    if (tok_is(p, k, "extern") || tok_is(p, k, "static") || tok_is(p, k, "inline") ||
        tok_is(p, k, "__inline") || tok_is(p, k, "__inline__") || tok_is(p, k, "_Noreturn") ||
        tok_is(p, k, "__noreturn__") || tok_is(p, k, "register") || tok_is(p, k, "auto") ||
        tok_is(p, k, "_Thread_local") || tok_is(p, k, "__thread") ||
        tok_is(p, k, "thread_local") || tok_is(p, k, "constexpr")) {
      if (ctx == CTX_TYPENAME || ctx == CTX_MEMBER)
        fail(p, "a storage class is not allowed here");
      p->i++;
      continue;
    }
    if (tok_is(p, k, "_Atomic")) {
      p->i++;
      if (at(p, '(')) {
        if (other >= 0)
          fail(p, "two types in one declaration");
        p->i++;
        int saved = p->no_define;
        p->no_define = 1;
        int inner = type_name(p);
        p->no_define = saved;
        expect(p, ')', "`)`");
        other = mk_bad(p, BAD_ATOMIC, inner, "`_Atomic` types are not supported", NOSTR, 0);
      } else {
        atomic = 1;
      }
      continue;
    }
    int handled = 1;
    if (tok_is(p, k, "void")) n_void++;
    else if (tok_is(p, k, "char")) n_char++;
    else if (tok_is(p, k, "short")) n_short++;
    else if (tok_is(p, k, "int")) n_int++;
    else if (tok_is(p, k, "long")) n_long++;
    else if (tok_is(p, k, "float") || tok_is(p, k, "_Float32")) n_float++;
    else if (tok_is(p, k, "double") || tok_is(p, k, "_Float64")) n_double++;
    else if (tok_is(p, k, "signed") || tok_is(p, k, "__signed__") || tok_is(p, k, "__signed")) n_signed++;
    else if (tok_is(p, k, "unsigned")) n_unsigned++;
    else if (tok_is(p, k, "_Bool") || tok_is(p, k, "bool")) n_bool++;
    else if (tok_is(p, k, "__int128")) n_int128++;
    else if (tok_is(p, k, "_Complex") || tok_is(p, k, "__complex__")) n_complex++;
    else handled = 0;
    if (handled) {
      p->i++;
      continue;
    }
    if (tok_is(p, k, "_Imaginary"))
      fail(p, "`_Imaginary` types are not supported");
    if (tok_is(p, k, "typeof") || tok_is(p, k, "__typeof__") || tok_is(p, k, "__typeof") ||
        tok_is(p, k, "typeof_unqual") || tok_is(p, k, "__typeof_unqual__")) {
      /* `typeof(type)` is the type; `typeof(expression)`, which zuffi
         cannot type, makes what uses it incomplete (D12), as gcc 15's
         <stddef.h> does with `typedef __typeof__(nullptr) nullptr_t;` */
      if (other >= 0)
        fail(p, "two types in one declaration");
      size_t from = k->pos;
      p->i++;
      if (!at(p, '('))
        fail(p, "expected `(` after `typeof`");
      int open = p->i;
      p->i++;
      if (is_type_start(p, cur(p))) {
        other = type_name(p);
        expect(p, ')', "`)` after the type in `typeof`");
      } else {
        p->i = open;
        skip_balanced(p);
        const ztok *last = &p->tok[p->i - 1];
        size_t to = last->pos + last->len;
        other = mk_bad(p, BAD_NAMED, -1, "`typeof` of an expression is not supported",
                       intern(p, p->src + from, to - from), 0);
      }
      continue;
    }
    if (tok_is(p, k, "struct") || tok_is(p, k, "union")) {
      if (other >= 0)
        fail(p, "two types in one declaration");
      int is_union = tok_is(p, k, "union");
      p->i++;
      int before = p->t->aggs.n;
      other = parse_struct(p, is_union, &s->attrs);
      if (p->t->aggs.n > before && p->t->aggs.v[p->t->nodes.v[other].ref].tag == NOSTR)
        s->defines_anon = 1;
      continue;
    }
    if (tok_is(p, k, "enum")) {
      if (other >= 0)
        fail(p, "two types in one declaration");
      p->i++;
      other = parse_enum(p, &s->attrs);
      continue;
    }
    static const char *named[] = {"__builtin_va_list", "__float128", "_Float128", "_Float16",
                                  "__fp16", "__bf16", "_Float32x", "_Float64x", "_Decimal32",
                                  "_Decimal64", "_Decimal128"};
    int nm = -1;
    for (size_t j = 0; j < sizeof named / sizeof named[0]; j++)
      if (tok_is(p, k, named[j]))
        nm = (int)j;
    if (nm >= 0) {
      if (other >= 0)
        fail(p, "two types in one declaration");
      char why[96];
      snprintf(why, sizeof why, "`%s` is not supported", named[nm]);
      other = mk_bad(p, BAD_NAMED, -1, why, intern(p, named[nm], strlen(named[nm])), 0);
      p->i++;
      continue;
    }
    if (is_vector_builtin(p, k)) {
      if (other >= 0)
        fail(p, "two types in one declaration");
      char why[128];
      snprintf(why, sizeof why, "`%.*s` (a vector type) is not supported",
               (int)(k->len < 60 ? k->len : 60), p->src + k->pos);
      other = mk_bad(p, BAD_NAMED, -1, why, intern(p, p->src + k->pos, (size_t)k->len), 0);
      p->i++;
      continue;
    }
    /* a typedef name, only where no other type has been given */
    int any = n_void + n_char + n_short + n_int + n_long + n_float + n_double + n_signed +
              n_unsigned + n_bool + n_int128 + n_complex;
    if (other < 0 && !any) {
      int td = find_typedef_n(p->t, p->src + k->pos, k->len);
      if (td >= 0) {
        other = mk_simple(p, T_TYPEDEF, td, 0);
        p->t->nodes.v[other].depth = node_depth(p->t, p->t->typedefs.v[td].type) + 1;
        if (p->t->nodes.v[other].depth > ZC_MAX_DEPTH)
          fail(p, "a type nests more than %d levels deep", ZC_MAX_DEPTH);
        p->i++;
        continue;
      }
      int b = find_builtin_n(p->src + k->pos, k->len);
      if (b >= 0) {
        other = mk_simple(p, T_SCALAR, b, 0);
        p->i++;
        continue;
      }
    }
    break;
  }
  int any = n_void + n_char + n_short + n_int + n_long + n_float + n_double + n_signed +
            n_unsigned + n_bool + n_int128;
  int base;
  const znode *on = other >= 0 ? &p->t->nodes.v[other] : NULL;
  if (on && !any && n_complex == 1 && on->kind == T_BAD && on->c == BAD_NAMED &&
      on->ref < 0 && on->b != NOSTR) {
    /* `_Float16 _Complex` (gcc's <avx512fp16intrin.h>): still unsupported */
    char sp[160], why[200];
    snprintf(sp, sizeof sp, "%.120s _Complex", STR(p->t, on->b));
    snprintf(why, sizeof why, "`%s` is not supported", sp);
    base = mk_bad(p, BAD_NAMED, -1, why, intern(p, sp, strlen(sp)), 0);
  } else if (other >= 0) {
    if (any || n_complex)
      fail_at(p, start_line, start_col, "two types in one declaration");
    base = other;
  } else {
    int sc = -1;
    if (n_signed && n_unsigned)
      fail_at(p, start_line, start_col, "`signed` and `unsigned` together");
    if (n_signed > 1 || n_unsigned > 1 || n_void > 1 || n_char > 1 || n_short > 1 ||
        n_int > 1 || n_long > 2 || n_float > 1 || n_double > 1 || n_bool > 1 || n_int128 > 1)
      fail_at(p, start_line, start_col, "a type keyword is repeated");
    int sign = n_signed + n_unsigned;
    if (n_void) {
      if (any > 1 || n_complex)
        fail_at(p, start_line, start_col, "`void` with another type keyword");
      base = mk_simple(p, T_VOID, 0, 0);
      goto done;
    }
    if (n_bool) {
      if (any > 1)
        fail_at(p, start_line, start_col, "`_Bool` with another type keyword");
      sc = S_BOOL;
    } else if (n_char) {
      if (n_short || n_long || n_int || n_float || n_double || n_int128)
        fail_at(p, start_line, start_col, "`char` with another type keyword");
      sc = n_signed ? S_SCHAR : n_unsigned ? S_UCHAR : S_CHAR;
    } else if (n_int128) {
      if (n_short || n_long || n_int || n_float || n_double)
        fail_at(p, start_line, start_col, "`__int128` with another type keyword");
      sc = n_unsigned ? S_UINT128 : S_INT128;
    } else if (n_float) {
      if (any > 1)
        fail_at(p, start_line, start_col, "`float` with another type keyword");
      sc = S_FLOAT;
    } else if (n_double) {
      if (sign || n_short || n_int || n_long > 1)
        fail_at(p, start_line, start_col, "`double` with another type keyword");
      sc = n_long ? S_LDOUBLE : S_DOUBLE;
    } else if (n_short) {
      if (n_long)
        fail_at(p, start_line, start_col, "`short` and `long` together");
      sc = n_unsigned ? S_USHORT : S_SHORT;
    } else if (n_long == 2) {
      sc = n_unsigned ? S_ULLONG : S_LLONG;
    } else if (n_long == 1) {
      sc = n_unsigned ? S_ULONG : S_LONG;
    } else if (n_int || sign) {
      sc = n_unsigned ? S_UINT : S_INT;
    } else if (n_complex) {
      sc = S_DOUBLE; /* `_Complex` alone is `_Complex double` */
    } else {
      char d[64];
      describe(p, cur(p), d, sizeof d);
      fail(p, "expected a type, found %s", d);
    }
    if (n_complex) {
      if (sc != S_FLOAT && sc != S_DOUBLE && sc != S_LDOUBLE)
        fail_at(p, start_line, start_col, "`_Complex` needs a floating type");
      base = mk_bad(p, BAD_COMPLEX, mk_simple(p, T_SCALAR, sc, 0),
                    "`_Complex` types are not supported", NOSTR, 0);
    } else {
      base = mk_simple(p, T_SCALAR, sc, 0);
    }
  }
done:
  base = with_quals(p, base, quals & ~Q_RESTRICT);
  if (atomic)
    base = mk_bad(p, BAD_ATOMIC, base, "`_Atomic` types are not supported", NOSTR, 0);
  s->base = base;
}

/* ---------------------------------------------------------------------- */
/* Declarators */

static int params_suffix(zp *p, int *first, int *count, int *variadic);

static int apply_suffixes(zp *p, int base) {
  /* collected on the parser's scratch stack, then applied from the last:
     `a[2][3]` is 2 arrays of 3 */
  int first = p->nsfx;
  for (;;) {
    zsfx s = {0, 0, -1, 0, 0, cur(p)->line, cur(p)->col};
    if (accept(p, '[')) {
      int q;
      while (accept_word(p, "static") ||
             (cur(p)->kind == K_IDENT && is_qual(p, cur(p), &q) && (p->i++, 1)))
        ;
      if (accept(p, ']')) {
        s.n = -1;
      } else {
        int line = cur(p)->line, col = cur(p)->col;
        int64_t n = int_expr(p, "an array length");
        if (n < 0)
          fail_at(p, line, col, "an array length must not be negative");
        s.n = n;
        expect(p, ']', "`]`");
      }
    } else if (at(p, '(')) {
      p->i++;
      s.is_func = 1;
      params_suffix(p, &s.first, &s.count, &s.variadic);
    } else {
      break;
    }
    if (p->nsfx - first >= ZC_MAX_DEPTH)
      fail(p, "a declarator nests more than %d levels deep", ZC_MAX_DEPTH);
    if (!grow((void **)&p->sfx, &p->csfx, p->nsfx + 1, sizeof *p->sfx))
      oom(p);
    p->sfx[p->nsfx++] = s;
  }
  for (int k = p->nsfx - 1; k >= first; k--) {
    zsfx s = p->sfx[k];
    int r = resolve(p->t, base, NULL);
    int bk = p->t->nodes.v[r].kind;
    if (s.is_func) {
      if (bk == T_ARRAY)
        fail_at(p, s.line, s.col, "a function cannot return an array");
      if (bk == T_FUNC)
        fail_at(p, s.line, s.col, "a function cannot return a function");
      base = new_node(p, (znode){T_FUNC, base, 0, node_depth(p->t, base) + 1, 0,
                                 (uint32_t)s.first, (uint32_t)s.count, s.variadic});
    } else {
      if (bk == T_FUNC)
        fail_at(p, s.line, s.col, "an array of functions");
      if (bk == T_VOID)
        fail_at(p, s.line, s.col, "an array of `void`");
      char buf[256];
      if (!value_problem(p->t, base, buf, sizeof buf)) {
        int64_t es = type_size(p->t, base);
        /* gcc and clang refuse an element its own alignment does not fit
           end to end, which only a typedef's `aligned` makes (#33) */
        int64_t ea = type_align(p->t, base);
        if (ea > 1 && es % ea != 0)
          fail_at(p, s.line, s.col,
                  "the size of an array element (%" PRId64
                  " bytes) is not a multiple of its alignment (%" PRId64 " bytes)",
                  es, ea);
        if (s.n > 0 && (double)s.n * (double)es > ZC_MAX_SIZE)
          fail_at(p, s.line, s.col, "an array larger than 2^53 - 1 bytes");
      }
      base = new_node(p, (znode){T_ARRAY, base, 0, node_depth(p->t, base) + 1, s.n, 0, 0, 0});
    }
  }
  p->nsfx = first;
  return base;
}

/* After `(` in a declarator: does a nested declarator follow, rather than
   a parameter list? name_ok is 0 for an abstract declarator (a type name),
   1 where the name is optional (a parameter), 2 where it is required. */
static int nested_follows(zp *p, int name_ok) {
  ztok *k = cur(p);
  if (is_punct(k, '*') || is_punct(k, '(') || is_punct(k, '^') || is_punct(k, '['))
    return !is_punct(k, '[');
  if (k->kind != K_IDENT)
    return 0;
  if (is_ignored_word(p, k) || tok_is(p, k, "__attribute__") || tok_is(p, k, "__attribute") ||
      tok_is(p, k, "__declspec"))
    return 1;
  /* where a name is required (name_ok 2: a declaration or a member, never
     abstract), a typedef name here is the name being declared again */
  if (name_ok == 2)
    return !is_type_keyword(p, k);
  if (is_type_start(p, k))
    return 0;
  return name_ok;
}

static int declarator(zp *p, int base, uint32_t *name, int *name_line, int *name_col,
                      zattrs *a, int name_ok) {
  enter(p);
  for (;;) {
    if (parse_attribute_like(p, a))
      continue;
    /* an Apple block pointer, `int (^cb)(int)`: read as a pointer that
       makes what holds it incomplete (D12), as macOS headers declare them */
    int block = accept(p, '^');
    if (!block && !accept(p, '*'))
      break;
    int quals = 0, atomic = 0;
    for (;;) {
      int q;
      if (cur(p)->kind == K_IDENT && is_qual(p, cur(p), &q)) {
        quals |= q;
        p->i++;
      } else if (accept_word(p, "_Atomic")) {
        atomic = 1;
      } else if (!parse_attribute_like(p, a)) {
        break;
      }
    }
    if (block) {
      if (p->t->nodes.v[resolve(p->t, base, NULL)].kind != T_FUNC)
        fail(p, "a block (`^`) must point to a function");
      base = mk_bad(p, BAD_BLOCK, base, "blocks (`^`) are not supported", NOSTR, quals);
    } else {
      base = mk_ptr(p, base, quals);
    }
    if (atomic)
      base = mk_bad(p, BAD_ATOMIC, base, "`_Atomic` types are not supported", NOSTR, 0);
  }
  int ty;
  if (at(p, '(')) {
    p->i++;
    if (nested_follows(p, name_ok)) {
      int inner = p->i;
      p->i--;
      skip_balanced(p);
      int base2 = apply_suffixes(p, base);
      int end = p->i;
      p->i = inner;
      ty = declarator(p, base2, name, name_line, name_col, a, name_ok);
      expect(p, ')', "`)`");
      p->i = end;
      while (parse_attribute_like(p, a))
        ;
      leave(p);
      return ty;
    }
    p->i--; /* a parameter list, for apply_suffixes() */
  }
  ztok *k = cur(p);
  /* A typedef name here names the declaration, as in a typedef repeated:
     the specifiers already hold the type (C11 6.7.2p2). */
  if (k->kind == K_IDENT && !is_type_keyword(p, k) && !is_storage_word(p, k) && name_ok &&
      *name == NOSTR) {
    *name = intern_tok(p, k);
    if (name_line) {
      *name_line = k->line;
      *name_col = k->col;
    }
    p->i++;
  }
  while (parse_attribute_like(p, a))
    ;
  ty = apply_suffixes(p, base);
  /* and after the suffixes: `int a[4] __attribute__((aligned(8)))` */
  while (parse_attribute_like(p, a))
    ;
  leave(p);
  return ty;
}

/* A parameter's type as C adjusts it: arrays and functions become
   pointers. */
static int adjust_param(zp *p, int ty) {
  int r = resolve(p->t, ty, NULL);
  const znode *k = &p->t->nodes.v[r];
  if (k->kind == T_ARRAY)
    return mk_ptr(p, k->ref, 0);
  if (k->kind == T_FUNC)
    return mk_ptr(p, ty, 0);
  return ty;
}

static int params_suffix(zp *p, int *first, int *count, int *variadic) {
  *first = -1;
  *count = 0;
  *variadic = 0;
  if (accept(p, ')'))
    return 0;
  if (at_word(p, "void") && is_punct(peek_tok(p, 1), ')')) {
    p->i += 2;
    return 0;
  }
  int last = -1;
  enter(p);
  for (;;) {
    if (accept(p, P_ELLIPSIS)) {
      *variadic = 1;
      expect(p, ')', "`)` after `...`");
      break;
    }
    int line = cur(p)->line, col = cur(p)->col;
    zspec s;
    parse_specifiers(p, &s, CTX_PARAM);
    uint32_t name = NOSTR;
    int ty = declarator(p, s.base, &name, NULL, NULL, &s.attrs, 1);
    int r = resolve(p->t, ty, NULL);
    if (p->t->nodes.v[r].kind == T_VOID)
      fail_at(p, line, col, "`void` must be the only parameter");
    if (s.attrs.vector || s.attrs.mode != NOSTR) {
      uint32_t sp = s.attrs.mode;
      if (sp == NOSTR) {
        char buf[64];
        snprintf(buf, sizeof buf, "vector_size(%" PRId64 ")", s.attrs.vector);
        sp = intern(p, buf, strlen(buf));
      }
      ty = mk_bad(p, BAD_SUFFIX, ty,
                  s.attrs.vector ? "vector types are not supported"
                                 : "a type with attribute `mode` is not supported",
                  sp, 0);
    }
    ty = adjust_param(p, ty);
    PUSH(p, p->t->params, ((zparam){name, ty, -1}));
    int idx = p->t->params.n - 1;
    if (last >= 0)
      p->t->params.v[last].next = idx;
    else
      *first = idx;
    last = idx;
    (*count)++;
    if (accept(p, ','))
      continue;
    expect(p, ')', "`,` or `)` in a parameter list");
    break;
  }
  leave(p);
  return 0;
}

/* `_Static_assert(cond, "text");`, the keyword read. A condition that
   needs the size of a type zuffi does not lay out (a bit-field's struct,
   D12) is the compiler's to check, not zuffi's: it is read, not checked. */
static void static_assert_decl(zp *p) {
  expect(p, '(', "`(`");
  int line = cur(p)->line, col = cur(p)->col;
  int saved = p->in_assert, unknown = p->unknown;
  p->in_assert = 1;
  p->unknown = 0;
  int64_t v = int_expr(p, "a static assertion");
  int skip = p->unknown;
  p->in_assert = saved;
  p->unknown = unknown;
  if (accept(p, ','))
    while (cur(p)->kind == K_STR)
      p->i++;
  expect(p, ')', "`)`");
  expect(p, ';', "`;`");
  if (!v && !skip)
    fail_at(p, line, col, "a static assertion failed");
}

/* A type name: specifiers and an abstract declarator. */
static int type_name(zp *p) {
  zspec s;
  parse_specifiers(p, &s, CTX_TYPENAME);
  uint32_t name = NOSTR;
  int ty = declarator(p, s.base, &name, NULL, NULL, &s.attrs, 0);
  if (name != NOSTR)
    fail(p, "a type name has no declared name");
  return ty;
}

/* ---------------------------------------------------------------------- */
/* Structs, unions and enums */

static void print_decl(const zc_table *t, sbuf *b, int ty, const char *inner, int verbose,
                       int indent);
static void print_agg_body(const zc_table *t, sbuf *b, int ai, int verbose, int indent);
static void print_enum_body(const zc_table *t, sbuf *b, int ei, int verbose, int indent);

static int64_t round_up(int64_t v, int64_t a) { return (v + a - 1) / a * a; }

/* The layout of struct or union ai, as this compiler lays it out (design
   §4.2): natural alignment, raised by a member's `aligned`, lowered to 1
   by `packed` (unless the member is `aligned`), capped by `#pragma pack`;
   the struct's own `aligned` raises its alignment. */
static void layout(zp *p, int ai) {
  zc_table *t = p->t;
  char buf[512], why[700];
  int64_t off = 0, size = 0, align = 1;
  int flex = 0;
  for (int m = t->aggs.v[ai].first; m >= 0; m = t->members.v[m].next) {
    zmember *mb = &t->members.v[m];
    const char *mname = mb->name != NOSTR ? STR(t, mb->name) : "";
    if (mb->bits >= 0) {
      snprintf(why, sizeof why, "member `%s` is a bit-field, which zuffi does not lay out",
               mb->name != NOSTR ? mname : "(unnamed)");
      t->aggs.v[ai].reason = intern(p, why, strlen(why));
      return;
    }
    int r = resolve(t, mb->type, NULL);
    const znode *k = &t->nodes.v[r];
    int is_flex = k->kind == T_ARRAY && (k->n < 0 || k->n == 0);
    if (k->kind == T_ARRAY && k->n < 0 && (mb->next >= 0 || t->aggs.v[ai].is_union)) {
      snprintf(why, sizeof why, "member `%s` is an array of unknown length before the end",
               mname);
      t->aggs.v[ai].reason = intern(p, why, strlen(why));
      return;
    }
    const char *bad = k->kind == T_ARRAY && k->n < 0 ? value_problem(t, k->ref, buf, sizeof buf)
                                                     : value_problem(t, mb->type, buf, sizeof buf);
    if (bad) {
      snprintf(why, sizeof why, "member `%s` is incomplete: %s", mname, bad);
      t->aggs.v[ai].reason = intern(p, why, strlen(why));
      return;
    }
    int64_t a = type_align(t, mb->type);
    if (mb->aligned > a)
      a = mb->aligned;
    if (t->aggs.v[ai].packed)
      a = mb->aligned ? mb->aligned : 1;
    if (t->aggs.v[ai].pack && a > t->aggs.v[ai].pack)
      a = t->aggs.v[ai].pack;
    int64_t sz = is_flex ? 0 : type_size(t, mb->type);
    int64_t o = t->aggs.v[ai].is_union ? 0 : round_up(off, a);
    mb = &t->members.v[m];
    mb->offset = o;
    if (is_flex)
      flex = 1;
    if ((double)o + (double)sz > ZC_MAX_SIZE)
      fail(p, "`%s` would be larger than 2^53 - 1 bytes", STR(t, t->aggs.v[ai].rname));
    off = o + sz;
    if (off > size)
      size = off;
    if (a > align)
      align = a;
  }
  if (t->aggs.v[ai].aligned > align)
    align = t->aggs.v[ai].aligned;
  size = round_up(size, align);
  if ((double)size > ZC_MAX_SIZE)
    fail(p, "`%s` would be larger than 2^53 - 1 bytes", STR(t, t->aggs.v[ai].rname));
  zagg *ag = &t->aggs.v[ai];
  ag->size = size;
  ag->align = align;
  ag->has_flex = flex;
  ag->reason = NOSTR;
}

static int agg_node(zp *p, int ai) {
  int d = p->t->aggs.v[ai].depth;
  return new_node(p, (znode){T_AGG, ai, 0, d > 0 ? d : 1, 0, 0, 0, 0});
}

static uint32_t kind_name(zp *p, int is_union, uint32_t tag) {
  char buf[300];
  if (tag == NOSTR)
    snprintf(buf, sizeof buf, "%s", is_union ? "union" : "struct");
  else
    snprintf(buf, sizeof buf, "%s %s", is_union ? "union" : "struct", STR(p->t, tag));
  return intern(p, buf, strlen(buf));
}

static void check_member_names(zp *p, int ai, int line, int col);

static void parse_struct_body(zp *p, int ai) {
  zc_table *t = p->t;
  enter(p);
  int last = -1;
  while (!accept(p, '}')) {
    if (cur(p)->kind == K_EOF)
      fail(p, "a struct or union body is not closed");
    if (accept(p, ';'))
      continue;
    if (accept_word(p, "_Static_assert") || accept_word(p, "static_assert")) {
      static_assert_decl(p);
      continue;
    }
    zspec s;
    parse_specifiers(p, &s, CTX_MEMBER);
    if (at(p, ';')) {
      int r = resolve(t, s.base, NULL);
      if (t->nodes.v[r].kind == T_AGG &&
          (s.defines_anon || (MS_EXTENSIONS && t->aggs.v[t->nodes.v[r].ref].defined))) {
        PUSH(p, t->members, ((zmember){NOSTR, s.base, -1, (int)s.attrs.aligned, -1, 0}));
        int idx = t->members.n - 1;
        if (last >= 0)
          t->members.v[last].next = idx;
        else
          t->aggs.v[ai].first = idx;
        last = idx;
        t->aggs.v[ai].count++;
      }
      p->i++;
      continue;
    }
    for (;;) {
      uint32_t name = NOSTR;
      zattrs a = s.attrs;
      int ty = s.base, bits = -1;
      int line = cur(p)->line, col = cur(p)->col;
      if (!at(p, ':'))
        ty = declarator(p, s.base, &name, &line, &col, &a, 2);
      if (accept(p, ':')) {
        int64_t w = int_expr(p, "a bit-field width");
        if (w < 0 || w > 128)
          fail_at(p, line, col, "a bit-field width must be from 0 to 128");
        bits = (int)w;
        while (parse_attribute_like(p, &a))
          ;
      }
      if (name == NOSTR && bits < 0)
        fail_at(p, line, col, "a member needs a name");
      int r = resolve(t, ty, NULL);
      int k = t->nodes.v[r].kind;
      if (k == T_FUNC)
        fail_at(p, line, col, "a member cannot be a function; did you mean a pointer to one?");
      if (k == T_VOID)
        fail_at(p, line, col, "a member cannot be `void`");
      if (a.vector || a.mode != NOSTR) {
        uint32_t sp = a.mode;
        if (sp == NOSTR) {
          char buf[64];
          snprintf(buf, sizeof buf, "vector_size(%" PRId64 ")", a.vector);
          sp = intern(p, buf, strlen(buf));
        }
        ty = mk_bad(p, BAD_SUFFIX, ty,
                    a.vector ? "vector types are not supported"
                             : "a type with attribute `mode` is not supported",
                    sp, 0);
      }
      if (a.aligned > INT_MAX)
        fail_at(p, line, col, "an alignment is too large");
      PUSH(p, t->members, ((zmember){name, ty, bits, (int)a.aligned, -1, 0}));
      int idx = t->members.n - 1;
      if (last >= 0)
        t->members.v[last].next = idx;
      else
        t->aggs.v[ai].first = idx;
      last = idx;
      t->aggs.v[ai].count++;
      if (accept(p, ','))
        continue;
      expect(p, ';', "`;` after a member");
      break;
    }
  }
  leave(p);
}

static void collect_names(const zc_table *t, int ai, const char **names, int *n, int cap) {
  for (int m = t->aggs.v[ai].first; m >= 0; m = t->members.v[m].next) {
    const zmember *mb = &t->members.v[m];
    if (mb->name != NOSTR) {
      if (*n < cap)
        names[*n] = STR(t, mb->name);
      (*n)++;
    } else if (mb->bits < 0) {
      int r = resolve(t, mb->type, NULL);
      if (t->nodes.v[r].kind == T_AGG)
        collect_names(t, t->nodes.v[r].ref, names, n, cap);
    }
  }
}

static int cmp_str(const void *a, const void *b) {
  return strcmp(*(const char *const *)a, *(const char *const *)b);
}

static void check_member_names(zp *p, int ai, int line, int col) {
  int n = 0;
  collect_names(p->t, ai, NULL, &n, 0);
  if (n < 2)
    return;
  const char **names = malloc(sizeof *names * (size_t)n);
  if (!names)
    oom(p);
  int k = 0;
  collect_names(p->t, ai, names, &k, n);
  qsort(names, (size_t)n, sizeof *names, cmp_str);
  for (int i = 1; i < n; i++)
    if (strcmp(names[i], names[i - 1]) == 0) {
      char nm[128];
      snprintf(nm, sizeof nm, "%s", names[i]);
      free(names);
      fail_at(p, line, col, "member `%s` is declared twice", nm);
    }
  free(names);
}

static char *agg_text(const zc_table *t, int ai) {
  sbuf b = {0};
  print_agg_body(t, &b, ai, 1, 0);
  return b.oom ? NULL : b.s ? b.s : calloc(1, 1);
}

static int parse_struct(zp *p, int is_union, zattrs *outer) {
  zc_table *t = p->t;
  zattrs a;
  attrs_init(&a);
  while (parse_attribute_like(p, &a))
    ;
  uint32_t tag = NOSTR;
  int tline = cur(p)->line, tcol = cur(p)->col;
  if (cur(p)->kind == K_IDENT) {
    tag = intern_tok(p, cur(p));
    p->i++;
  }
  int existing = tag != NOSTR ? find_agg_n(t, STR(t, tag), strlen(STR(t, tag))) : -1;
  if (tag != NOSTR && find_enum_n(t, STR(t, tag), strlen(STR(t, tag))) >= 0)
    fail_at(p, tline, tcol, "`%s` is already the tag of an enum", STR(t, tag));
  if (existing >= 0 && t->aggs.v[existing].is_union != is_union)
    fail_at(p, tline, tcol, "`%s` is already the tag of a %s", STR(t, tag),
            t->aggs.v[existing].is_union ? "union" : "struct");
  if (!at(p, '{')) {
    if (tag == NOSTR)
      fail(p, "expected a tag or `{` after `%s`", is_union ? "union" : "struct");
    if (existing >= 0)
      return agg_node(p, existing);
    zagg ag = {is_union, tag, kind_name(p, is_union, tag), NOSTR, 0, 0, -1, -1, 0, 0, 0, 0,
               0, 0, ++t->seq, 1, 1, 0};
    PUSH(p, t->aggs, ag);
    char why[400];
    snprintf(why, sizeof why, "`%s` is declared without its members",
             STR(t, t->aggs.v[t->aggs.n - 1].rname));
    uint32_t r = intern(p, why, strlen(why));
    t->aggs.v[t->aggs.n - 1].reason = r;
    return agg_node(p, t->aggs.n - 1);
  }
  if (p->no_define)
    fail(p, "a type name cannot define a struct or union");
  int bline = cur(p)->line, bcol = cur(p)->col;
  p->i++;
  /* a new record for an anonymous or new tag; the forward-declared record
     itself when the tag has no body yet; and a twin, compared at the end,
     when it has one */
  int twin = existing >= 0 && t->aggs.v[existing].defined;
  int ai;
  if (existing >= 0 && !twin) {
    ai = existing;
  } else {
    zagg ag = {is_union, tag, tag != NOSTR ? kind_name(p, is_union, tag) : NOSTR, NOSTR, 0, 0,
               -1, -1, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0};
    PUSH(p, t->aggs, ag);
    ai = t->aggs.n - 1;
    if (tag == NOSTR) {
      char name[64];
      snprintf(name, sizeof name, "%s <anon%d>", is_union ? "union" : "struct", ai);
      uint32_t r = intern(p, name, strlen(name));
      t->aggs.v[ai].rname = r;
    }
  }
  {
    char why[400];
    snprintf(why, sizeof why, "`%s` is not complete inside its own body",
             STR(t, t->aggs.v[ai].rname));
    uint32_t r = intern(p, why, strlen(why));
    zagg *g = &t->aggs.v[ai];
    g->reason = r;
    g->defined = 1;
    g->first = g->last = -1;
    g->count = 0;
    g->pack = p->pack;
    g->dirty = 1;
  }
  if (twin)
    t->aggs.v[existing].dead = 1; /* hidden while its twin is parsed */
  parse_struct_body(p, ai);
  if (twin)
    t->aggs.v[existing].dead = 0;
  while (parse_attribute_like(p, &a))
    ;
  (void)outer;
  t->aggs.v[ai].packed = a.packed;
  if (a.aligned > INT_MAX)
    fail(p, "an alignment is too large");
  t->aggs.v[ai].aligned = (int)a.aligned;
  check_member_names(p, ai, bline, bcol);
  if (tag == NOSTR) {
    /* an anonymous body nests as deep as its deepest member */
    int d = 1;
    for (int m = t->aggs.v[ai].first; m >= 0; m = t->members.v[m].next) {
      int md = node_depth(t, t->members.v[m].type) + 1;
      if (md > d)
        d = md;
    }
    if (d > ZC_MAX_DEPTH)
      fail(p, "a type nests more than %d levels deep", ZC_MAX_DEPTH);
    t->aggs.v[ai].depth = d;
  }
  layout(p, ai);
  t->aggs.v[ai].seq = ++t->seq;
  if (twin) {
    char *x = agg_text(t, existing), *y = agg_text(t, ai);
    if (!x || !y) {
      free(x);
      free(y);
      oom(p);
    }
    int same = strcmp(x, y) == 0;
    free(x);
    free(y);
    if (!same)
      fail_at(p, tline, tcol, "`%s` is already defined, with other members",
              STR(t, t->aggs.v[existing].rname));
    t->aggs.v[ai].dead = 1;
    return agg_node(p, existing);
  }
  if (tag != NOSTR)
    PUSH(p, t->order, ((zorder){O_AGG, ai, p->pack, 0}));
  return agg_node(p, ai);
}

static int enum_scalar(int64_t lo, int64_t hi, int packed) {
  if (packed) {
    if (lo >= 0) {
      if (hi <= UINT8_MAX)
        return S_UCHAR;
      if (hi <= UINT16_MAX)
        return S_USHORT;
    } else {
      if (lo >= INT8_MIN && hi <= INT8_MAX)
        return S_SCHAR;
      if (lo >= INT16_MIN && hi <= INT16_MAX)
        return S_SHORT;
    }
  }
  if (lo >= INT32_MIN && hi <= INT32_MAX)
    return lo < 0 ? S_INT : S_UINT;
  if (lo >= 0 && hi <= (int64_t)UINT32_MAX)
    return S_UINT;
  return lo < 0 ? S_LLONG : S_ULLONG;
}

static char *enum_text(const zc_table *t, int ei) {
  sbuf b = {0};
  print_enum_body(t, &b, ei, 1, 0);
  return b.oom ? NULL : b.s ? b.s : calloc(1, 1);
}

static int enum_node(zp *p, int ei) {
  return new_node(p, (znode){T_ENUM, ei, 0, 1, 0, 0, 0, 0});
}

static int parse_enum(zp *p, zattrs *outer) {
  (void)outer;
  zc_table *t = p->t;
  zattrs a;
  attrs_init(&a);
  while (parse_attribute_like(p, &a))
    ;
  uint32_t tag = NOSTR;
  int tline = cur(p)->line, tcol = cur(p)->col;
  if (cur(p)->kind == K_IDENT) {
    tag = intern_tok(p, cur(p));
    p->i++;
  }
  if (tag != NOSTR && find_agg_n(t, STR(t, tag), strlen(STR(t, tag))) >= 0)
    fail_at(p, tline, tcol, "`%s` is already the tag of a struct or union", STR(t, tag));
  int existing = tag != NOSTR ? find_enum_n(t, STR(t, tag), strlen(STR(t, tag))) : -1;
  /* a fixed underlying type (C23, and Apple's headers before it) */
  int fixed = -1;
  if (accept(p, ':')) {
    int fline = cur(p)->line, fcol = cur(p)->col;
    int saved = p->no_define;
    p->no_define = 1; /* `enum e : enum f { ... }` defines nothing */
    int r = resolve(t, type_name(p), NULL);
    p->no_define = saved;
    const znode *k = &t->nodes.v[r];
    if (k->kind == T_ENUM && t->enums.v[k->ref].defined)
      fixed = t->enums.v[k->ref].scalar;
    else if (k->kind == T_SCALAR && scalars[k->ref].is_int && k->ref != S_INT128 &&
             k->ref != S_UINT128 && k->ref != S_BOOL)
      fixed = k->ref;
    else
      fail_at(p, fline, fcol, "an enum's underlying type must be an integer type");
  }
  if (!at(p, '{')) {
    if (tag == NOSTR)
      fail(p, "expected a tag or `{` after `enum`");
    if (existing >= 0)
      return enum_node(p, existing);
    char buf[300];
    snprintf(buf, sizeof buf, "enum %s", STR(t, tag));
    uint32_t rn = intern(p, buf, strlen(buf));
    PUSH(p, t->enums, ((zenum){tag, rn, 0, 0, -1, -1, 0, 0, fixed >= 0 ? fixed : S_UINT,
                               ++t->seq, 1, fixed >= 0}));
    return enum_node(p, t->enums.n - 1);
  }
  if (p->no_define)
    fail(p, "a type name cannot define an enum");
  p->i++;
  int twin = existing >= 0 && t->enums.v[existing].defined;
  int ei;
  if (existing >= 0 && !twin) {
    ei = existing;
  } else {
    uint32_t rn = NOSTR;
    if (tag != NOSTR) {
      char buf[300];
      snprintf(buf, sizeof buf, "enum %s", STR(t, tag));
      rn = intern(p, buf, strlen(buf));
    }
    PUSH(p, t->enums, ((zenum){tag, rn, 0, 0, -1, -1, 0, 0, S_UINT, 0, 1}));
    ei = t->enums.n - 1;
    if (tag == NOSTR) {
      char name[64];
      snprintf(name, sizeof name, "enum <anon%d>", ei);
      uint32_t r = intern(p, name, strlen(name));
      t->enums.v[ei].rname = r;
    }
  }
  t->enums.v[ei].defined = 1;
  t->enums.v[ei].first = t->enums.v[ei].last = -1;
  t->enums.v[ei].count = 0;
  t->enums.v[ei].dirty = 1;
  if (twin)
    t->enums.v[existing].dead = 1;
  int64_t next = 0, lo = 0, hi = 0;
  int any = 0, last = -1, overflowed = 0;
  enter(p);
  while (!accept(p, '}')) {
    ztok *k = cur(p);
    if (k->kind != K_IDENT)
      fail(p, "expected an enumerator name");
    p->i++;
    zattrs ea;
    attrs_init(&ea);
    while (parse_attribute_like(p, &ea))
      ;
    int64_t v = next;
    if (accept(p, '=')) {
      v = int_expr(p, "an enumerator's value");
    } else if (overflowed) {
      fail_at(p, k->line, k->col, "`%.*s` would overflow 64 bits", (int)k->len,
              p->src + k->pos);
    }
    /* the same name with another value is an error; with the same value,
       as when a header is read twice, it is the same constant */
    int other = find_enumerator_n(t, p->src + k->pos, k->len);
    if (other >= 0 && t->enumerators.v[other].owner == ei)
      fail_at(p, k->line, k->col, "`%.*s` is declared twice", (int)k->len, p->src + k->pos);
    if (other >= 0 && t->enumerators.v[other].value != v)
      fail_at(p, k->line, k->col, "`%.*s` is already an enumerator, with value %" PRId64,
              (int)k->len, p->src + k->pos, t->enumerators.v[other].value);
    if (find_typedef_n(t, p->src + k->pos, k->len) >= 0 ||
        find_func_n(t, p->src + k->pos, k->len) >= 0 ||
        find_builtin_n(p->src + k->pos, k->len) >= 0)
      fail_at(p, k->line, k->col, "`%.*s` is already declared as something else", (int)k->len,
              p->src + k->pos);
    PUSH(p, t->enumerators, ((zenumerator){intern_tok(p, k), v, ei, -1}));
    int idx = t->enumerators.n - 1;
    if (last >= 0)
      t->enumerators.v[last].next = idx;
    else
      t->enums.v[ei].first = idx;
    last = idx;
    t->enums.v[ei].count++;
    if (!any || v < lo)
      lo = v;
    if (!any || v > hi)
      hi = v;
    any = 1;
    overflowed = v == INT64_MAX;
    next = overflowed ? v : v + 1;
    if (!accept(p, ',')) {
      expect(p, '}', "`,` or `}` in an enum");
      break;
    }
  }
  leave(p);
  if (!any)
    fail(p, "an enum needs at least one enumerator");
  while (parse_attribute_like(p, &a))
    ;
  if (twin)
    t->enums.v[existing].dead = 0;
  t->enums.v[ei].packed = a.packed;
  t->enums.v[ei].fixed = fixed >= 0;
  if (fixed >= 0) {
    const zscalar *f = &scalars[fixed];
    int bits = f->size * 8;
    int64_t fmin = f->is_signed ? (bits >= 64 ? INT64_MIN : -((int64_t)1 << (bits - 1))) : 0;
    int64_t fmax = bits >= 64 ? INT64_MAX
                   : f->is_signed ? ((int64_t)1 << (bits - 1)) - 1
                                  : (int64_t)((UINT64_C(1) << bits) - 1);
    if (lo < fmin || hi > fmax)
      fail_at(p, tline, tcol, "an enumerator does not fit the enum's type, `%s`", f->name);
    t->enums.v[ei].scalar = fixed;
  } else {
    t->enums.v[ei].scalar = enum_scalar(lo, hi, a.packed);
  }
  t->enums.v[ei].seq = ++t->seq;
  if (twin) {
    char *x = enum_text(t, existing), *y = enum_text(t, ei);
    if (!x || !y) {
      free(x);
      free(y);
      oom(p);
    }
    int same = strcmp(x, y) == 0;
    free(x);
    free(y);
    if (!same)
      fail_at(p, tline, tcol, "`enum %s` is already defined, with other enumerators",
              STR(t, tag));
    t->enums.v[ei].dead = 1;
    return enum_node(p, existing);
  }
  if (tag != NOSTR)
    PUSH(p, t->order, ((zorder){O_ENUM, ei, p->pack, 0}));
  return enum_node(p, ei);
}

/* ---------------------------------------------------------------------- */
/* Top level */

/* Are two types the same type? Typedefs are followed; anonymous structs,
   unions and enums are the same when their bodies are. */
static int same_type(const zc_table *t, int a, int b) {
  int qa, qb;
  a = resolve(t, a, &qa);
  b = resolve(t, b, &qb);
  if (a == b)
    return 1;
  const znode *x = &t->nodes.v[a], *y = &t->nodes.v[b];
  if (x->kind != y->kind || (qa & (Q_CONST | Q_VOLATILE)) != (qb & (Q_CONST | Q_VOLATILE)))
    return 0;
  switch (x->kind) {
  case T_VOID:
    return 1;
  case T_SCALAR:
    return x->ref == y->ref;
  case T_PTR:
    return same_type(t, x->ref, y->ref);
  case T_ARRAY:
    return x->n == y->n && same_type(t, x->ref, y->ref);
  case T_FUNC: {
    if (x->b != y->b || x->c != y->c || !same_type(t, x->ref, y->ref))
      return 0;
    int i = (int)x->a, j = (int)y->a;
    for (uint32_t k = 0; k < x->b; k++, i = t->params.v[i].next, j = t->params.v[j].next)
      if (!same_type(t, t->params.v[i].type, t->params.v[j].type))
        return 0;
    return 1;
  }
  case T_AGG: {
    if (x->ref == y->ref)
      return 1;
    const zagg *ga = &t->aggs.v[x->ref], *gb = &t->aggs.v[y->ref];
    if (ga->tag != NOSTR || gb->tag != NOSTR)
      return 0;
    char *sa = agg_text(t, x->ref), *sb = agg_text(t, y->ref);
    int same = sa && sb && strcmp(sa, sb) == 0;
    free(sa);
    free(sb);
    return same;
  }
  case T_ENUM: {
    if (x->ref == y->ref)
      return 1;
    const zenum *ea = &t->enums.v[x->ref], *eb = &t->enums.v[y->ref];
    if (ea->tag != NOSTR || eb->tag != NOSTR)
      return 0;
    char *sa = enum_text(t, x->ref), *sb = enum_text(t, y->ref);
    int same = sa && sb && strcmp(sa, sb) == 0;
    free(sa);
    free(sb);
    return same;
  }
  case T_BAD:
    if (x->c != y->c)
      return 0;
    if (x->c == BAD_NAMED)
      return strcmp(STR(t, x->b), STR(t, y->b)) == 0;
    if (x->c == BAD_SUFFIX && strcmp(STR(t, x->b), STR(t, y->b)) != 0)
      return 0;
    return same_type(t, x->ref, y->ref);
  default:
    return 0;
  }
}

/* Returns whether the name is now a typedef of the type: 0 for a name zuffi
   knows (size_t), which stays its own. */
static int add_typedef(zp *p, uint32_t name, int line, int col, int ty, int aligned) {
  zc_table *t = p->t;
  const char *nm = STR(t, name);
  size_t len = strlen(nm);
  int b = find_builtin_n(nm, len);
  if (b >= 0) {
    /* a header's own typedef of a name zuffi knows, such as size_t: kept
       when it is the same type here */
    int r = resolve(t, ty, NULL);
    const znode *k = &t->nodes.v[r];
    int s = k->kind == T_SCALAR ? k->ref : k->kind == T_ENUM ? t->enums.v[k->ref].scalar : -1;
    if (s < 0 || !scalars[s].is_int || scalars[s].size != scalars[b].size ||
        scalars[s].is_signed != scalars[b].is_signed || aligned)
      fail_at(p, line, col, "`%s` is a type zuffi knows, and this is not the same type", nm);
    return 0;
  }
  if (find_func_n(t, nm, len) >= 0 || find_enumerator_n(t, nm, len) >= 0)
    fail_at(p, line, col, "`%s` is already declared as something else", nm);
  int old = find_typedef_n(t, nm, len);
  if (old >= 0) {
    int same = same_type(t, t->typedefs.v[old].type, ty) && t->typedefs.v[old].aligned == aligned;
    if (!same)
      fail_at(p, line, col, "`%s` is already a typedef for another type", nm);
    return 1;
  }
  PUSH(p, t->typedefs, ((ztypedef){name, ty, aligned}));
  PUSH(p, t->order, ((zorder){O_TYPEDEF, t->typedefs.n - 1, p->pack, 0}));
  return 1;
}

static void add_func(zp *p, uint32_t name, int line, int col, int ty, uint32_t label,
                     int has_body) {
  zc_table *t = p->t;
  const char *nm = STR(t, name);
  size_t len = strlen(nm);
  if (find_typedef_n(t, nm, len) >= 0 || find_builtin_n(nm, len) >= 0 ||
      find_enumerator_n(t, nm, len) >= 0)
    fail_at(p, line, col, "`%s` is already declared as something else", nm);
  /* a later declaration replaces an earlier one */
  int old = find_func_n(t, nm, len);
  if (old >= 0) {
    t->funcs.v[old].dead = 1;
    for (int o = 0; o < t->order.n; o++)
      if (t->order.v[o].kind == O_FUNC && t->order.v[o].idx == old)
        t->order.v[o].dead = 1;
  }
  PUSH(p, t->funcs, ((zfunc){name, label, ty, has_body, 1, 0}));
  PUSH(p, t->order, ((zorder){O_FUNC, t->funcs.n - 1, p->pack, 0}));
}

static void skip_initializer(zp *p) {
  int level = 0;
  for (;;) {
    ztok *k = cur(p);
    if (k->kind == K_EOF || k->kind == K_EOD)
      fail(p, "an initializer is not finished");
    if (level == 0 && (is_punct(k, ',') || is_punct(k, ';')))
      return;
    if (is_punct(k, '(') || is_punct(k, '{') || is_punct(k, '['))
      level++;
    if (is_punct(k, ')') || is_punct(k, '}') || is_punct(k, ']')) {
      if (level == 0)
        fail(p, "unbalanced brackets in an initializer");
      level--;
    }
    p->i++;
  }
}

static void skip_body(zp *p) {
  int line = cur(p)->line, col = cur(p)->col;
  int level = 0;
  do {
    ztok *k = cur(p);
    if (k->kind == K_EOF)
      fail_at(p, line, col, "a function body is not closed");
    if (is_punct(k, '{'))
      level++;
    else if (is_punct(k, '}'))
      level--;
    p->i++;
  } while (level > 0);
}

static int wrap_suffix_attrs(zp *p, int ty, const zattrs *a) {
  if (!a->vector && a->mode == NOSTR)
    return ty;
  uint32_t sp = a->mode;
  if (sp == NOSTR) {
    char buf[64];
    snprintf(buf, sizeof buf, "vector_size(%" PRId64 ")", a->vector);
    sp = intern(p, buf, strlen(buf));
  }
  return mk_bad(p, BAD_SUFFIX, ty,
                a->vector ? "vector types are not supported"
                          : "a type with attribute `mode` is not supported",
                sp, 0);
}

/* An anonymous enum that only a variable, or nothing, refers to is still
   a list of constants: it keeps a place of its own in the table. */
static void keep_anon_enum(zp *p, int base, int new_enums) {
  zc_table *t = p->t;
  const znode *k = &t->nodes.v[base];
  if (k->kind != T_ENUM || k->ref < new_enums || t->enums.v[k->ref].tag != NOSTR)
    return;
  int ei = k->ref;
  /* the same list kept already is this one declared again, as a header
     read twice declares it */
  char *y = enum_text(t, ei);
  if (!y)
    oom(p);
  for (int o = 0; o < t->order.n; o++) {
    const zorder *z = &t->order.v[o];
    if (z->dead || z->kind != O_ENUM || t->enums.v[z->idx].tag != NOSTR)
      continue;
    char *x = enum_text(t, z->idx);
    if (!x) {
      free(y);
      oom(p);
    }
    int same = strcmp(x, y) == 0;
    free(x);
    if (same) {
      free(y);
      return;
    }
  }
  free(y);
  PUSH(p, t->order, ((zorder){O_ENUM, ei, 0, 0}));
}

static void declaration(zp *p) {
  zspec s;
  int new_enums = p->t->enums.n;
  parse_specifiers(p, &s, CTX_TOP);
  int used = 0;
  if (accept(p, ';')) {
    keep_anon_enum(p, s.base, new_enums);
    return;
  }
  for (;;) {
    uint32_t name = NOSTR;
    zattrs a = s.attrs;
    int line = cur(p)->line, col = cur(p)->col;
    int ty = declarator(p, s.base, &name, &line, &col, &a, 2);
    while (parse_attribute_like(p, &a))
      ;
    if (name == NOSTR)
      fail_at(p, line, col, "a declaration needs a name");
    ty = wrap_suffix_attrs(p, ty, &a);
    int r = resolve(p->t, ty, NULL);
    int is_func = p->t->nodes.v[r].kind == T_FUNC;
    if (s.is_typedef) {
      if (a.aligned > INT_MAX)
        fail_at(p, line, col, "an alignment is too large");
      /* a typedef declared again, the same type, uses its anonymous enum
         as the first one did: nothing new to keep */
      used |= add_typedef(p, name, line, col, ty, (int)a.aligned);
    } else if (is_func) {
      used = 1;
      if (at(p, '{')) {
        skip_body(p);
        add_func(p, name, line, col, r, a.label, 1);
        return;
      }
      add_func(p, name, line, col, r, a.label, 0);
    } else if (accept(p, '=')) {
      skip_initializer(p);
    }
    if (accept(p, ','))
      continue;
    expect(p, ';', "`;` after a declaration");
    if (!used)
      keep_anon_enum(p, s.base, new_enums);
    return;
  }
}

static void string_constant(zp *p, uint32_t name, int line, int col) {
  sbuf *b = &p->lit;
  b->n = 0;
  b->oom = 0;
  int parens = 0;
  while (accept(p, '('))
    parens++;
  while (cur(p)->kind == K_STR) {
    ztok *k = cur(p);
    const char *s = p->src + k->pos;
    if (s[0] != '"' && !(s[0] == 'u' && s[1] == '8')) {
      fail(p, "wide and Unicode string constants are not supported");
    }
    size_t i = s[0] == '"' ? 1 : 3, n = k->len - 1;
    while (i < n) {
      char ch = (char)lit_char(p, s, n, &i);
      sb_add(b, &ch, 1);
    }
    p->i++;
  }
  for (int k = 0; k < parens; k++)
    if (!accept(p, ')')) {
      fail(p, "expected `)`");
    }
  if (b->oom) {
    oom(p);
  }
  size_t n = b->n;
  uint32_t id = intern(p, sb_str(b), n);
  zconst c = {name, id, C_STRING, 0, 0, 1, 0, 0, 0, n};
  (void)line;
  (void)col;
  PUSH(p, p->t->consts, c);
}

static int starts_string(zp *p) {
  int j = p->i;
  while (is_punct(&p->tok[j], '('))
    j++;
  return p->tok[j].kind == K_STR;
}

static void define_directive(zp *p) {
  p->i++; /* K_DEFINE */
  ztok *nk = cur(p);
  uint32_t name = intern_tok(p, nk);
  int line = nk->line, col = nk->col;
  p->i++;
  if (cur(p)->kind == K_EOD)
    fail_at(p, line, col,
            "`#define %s` has no value: ffi_cdef() reads #define only for a constant",
            STR(p->t, name));
  /* a later #define replaces an earlier one */
  int old = find_const_n(p->t, STR(p->t, name), strlen(STR(p->t, name)));
  if (starts_string(p)) {
    string_constant(p, name, line, col);
  } else {
    p->ldouble = 0;
    zval v = cond_expr(p);
    if (p->ldouble) {
      /* C11 6.3.1.8 makes it long double, or computes it from one: not
         bound on any platform, and listed as skipped (#44) */
      if (cur(p)->kind != K_EOD) {
        char d[64];
        describe(p, cur(p), d, sizeof d);
        fail(p, "`#define %s` is not a constant: unexpected %s", STR(p->t, name), d);
      }
      p->i++;
      if (p->skips)
        sb_printf(p->skips, "%s\t%s\n", STR(p->t, name), LDOUBLE_REASON);
      return;
    }
    zconst c = {name, NOSTR, v.is_float ? C_FLOAT : C_INT, v.is_unsigned, v.bits, 1, 0,
                v.u, v.d, 0};
    PUSH(p, p->t->consts, c);
  }
  if (cur(p)->kind != K_EOD) {
    char d[64];
    describe(p, cur(p), d, sizeof d);
    fail(p, "`#define %s` is not a constant: unexpected %s", STR(p->t, name), d);
  }
  p->i++;
  if (old >= 0) {
    p->t->consts.v[old].dead = 1;
    for (int o = 0; o < p->t->order.n; o++)
      if (p->t->order.v[o].kind == O_CONST && p->t->order.v[o].idx == old)
        p->t->order.v[o].dead = 1;
  }
  PUSH(p, p->t->order, ((zorder){O_CONST, p->t->consts.n - 1, 0, 0}));
}

static void pragma_directive(zp *p) {
  p->i++; /* K_PRAGMA */
  if (!accept_word(p, "pack")) {
    while (cur(p)->kind != K_EOD)
      p->i++;
    p->i++;
    return;
  }
  expect(p, '(', "`(` after `#pragma pack`");
  if (accept(p, ')')) {
    p->pack = 0;
  } else if (accept_word(p, "push")) {
    if (p->npack >= 64)
      fail(p, "`#pragma pack(push)` more than 64 deep");
    p->packstack[p->npack++] = p->pack;
    if (accept(p, ','))
      p->pack = (int)pow2_arg(p, "a packing");
    expect(p, ')', "`)`");
  } else if (accept_word(p, "pop")) {
    if (p->npack > 0)
      p->pack = p->packstack[--p->npack];
    else
      p->pack = 0;
    if (accept(p, ','))
      p->pack = (int)pow2_arg(p, "a packing");
    expect(p, ')', "`)`");
  } else if (accept_word(p, "show")) {
    expect(p, ')', "`)`");
  } else {
    p->pack = (int)pow2_arg(p, "a packing");
    expect(p, ')', "`)`");
  }
  if (cur(p)->kind != K_EOD)
    fail(p, "unexpected text after `#pragma pack(...)`");
  p->i++;
}


static void translation_unit(zp *p) {
  while (cur(p)->kind != K_EOF) {
    ztok *k = cur(p);
    if (k->kind == K_DEFINE)
      define_directive(p);
    else if (k->kind == K_PRAGMA)
      pragma_directive(p);
    else if (k->kind == K_EOD)
      fail(p, "unexpected end of a directive");
    else if (accept(p, ';'))
      ;
    else if (accept_word(p, "_Static_assert") || accept_word(p, "static_assert"))
      static_assert_decl(p);
    else
      declaration(p);
  }
}

/* Anonymous types named by a typedef take its name, so a pointer to one
   reads `pt *`, not `struct <anon3> *`. */
static void name_anonymous(zp *p) {
  zc_table *t = p->t;
  for (int i = 0; i < t->typedefs.n; i++) {
    const znode *k = &t->nodes.v[t->typedefs.v[i].type];
    if (k->quals)
      continue;
    if (k->kind == T_AGG) {
      zagg *a = &t->aggs.v[k->ref];
      if (a->tag == NOSTR && a->dirty && !a->dead &&
          strstr(STR(t, a->rname), "<anon") != NULL)
        a->rname = t->typedefs.v[i].name;
    } else if (k->kind == T_ENUM) {
      zenum *e = &t->enums.v[k->ref];
      if (e->tag == NOSTR && e->dirty && !e->dead && strstr(STR(t, e->rname), "<anon") != NULL)
        e->rname = t->typedefs.v[i].name;
    }
  }
}

static void clear_dirty(zc_table *t) {
  for (int i = 0; i < t->aggs.n; i++)
    t->aggs.v[i].dirty = 0;
  for (int i = 0; i < t->enums.n; i++)
    t->enums.v[i].dirty = 0;
  for (int i = 0; i < t->funcs.n; i++)
    t->funcs.v[i].dirty = 0;
  for (int i = 0; i < t->consts.n; i++)
    t->consts.v[i].dirty = 0;
}

static void swap_tables(zc_table *a, zc_table *b) {
  zc_table tmp = *a;
  *a = *b;
  *b = tmp;
}

int zc_parse(zc_table *t, const char *text, size_t len, zc_error *err) {
  return zc_parse_skips(t, text, len, err, NULL);
}

int zc_parse_skips(zc_table *t, const char *text, size_t len, zc_error *err, char **skipped) {
  memset(err, 0, sizeof *err);
  if (skipped)
    *skipped = NULL;
  zc_table *c = zc_clone(t);
  if (!c) {
    snprintf(err->msg, sizeof err->msg, "out of memory");
    return 1;
  }
  clear_dirty(c);
  zp *p = calloc(1, sizeof(zp));
  if (!p) {
    zc_free(c);
    snprintf(err->msg, sizeof err->msg, "out of memory");
    return 1;
  }
  sbuf sk = {0};
  p->t = c;
  p->src = text;
  p->len = len;
  p->err = err;
  p->skips = &sk;
  if (setjmp(p->jb)) {
    free(p->tok);
    free(p->sfx);
    free(p->lit.s);
    free(p);
    free(sk.s);
    zc_free(c);
    return 1;
  }
  lex(p);
  translation_unit(p);
  name_anonymous(p);
  free(p->tok);
  free(p->sfx);
  free(p->lit.s);
  free(p);
  char *out = sk.oom ? NULL : sk.s ? sk.s : calloc(1, 1);
  if (!out) {
    free(sk.s);
    zc_free(c);
    snprintf(err->msg, sizeof err->msg, "out of memory");
    return 1;
  }
  if (skipped)
    *skipped = out;
  else
    free(out);
  swap_tables(t, c);
  zc_free(c);
  return 0;
}

/* ---------------------------------------------------------------------- */
/* Constants probed from a header (design §4.3, ffi_include()) */

/* How long each array of a table is, to undo what a failed line added:
   tables only grow while a line is read, and nothing but a successful
   `#define` changes an entry already there. */
typedef struct {
  size_t plen;
  int seq, nodes, params, aggs, members, enums, enumerators, typedefs, funcs, consts, order;
} zmark;

static void table_mark(const zc_table *t, zmark *m) {
  m->plen = t->plen;
  m->seq = t->seq;
  m->nodes = t->nodes.n;
  m->params = t->params.n;
  m->aggs = t->aggs.n;
  m->members = t->members.n;
  m->enums = t->enums.n;
  m->enumerators = t->enumerators.n;
  m->typedefs = t->typedefs.n;
  m->funcs = t->funcs.n;
  m->consts = t->consts.n;
  m->order = t->order.n;
}

static void table_rollback(zc_table *t, const zmark *m) {
  t->plen = m->plen;
  t->seq = m->seq;
  t->nodes.n = m->nodes;
  t->params.n = m->params;
  t->aggs.n = m->aggs;
  t->members.n = m->members;
  t->enums.n = m->enums;
  t->enumerators.n = m->enumerators;
  t->typedefs.n = m->typedefs;
  t->funcs.n = m->funcs;
  t->consts.n = m->consts;
  t->order.n = m->order;
}

/* One line, `#define NAME expansion`, read on its own: 0 when it was
   read, 1 when it was not (err says why), 2 when out of memory. */
static int probe_line(zp *p, const char *line, size_t n) {
  zmark m;
  table_mark(p->t, &m);
  p->src = line;
  p->len = n;
  p->ntok = 0;
  p->i = 0;
  p->depth = 0;
  p->noeval = 0;
  p->in_assert = 0;
  p->unknown = 0;
  p->no_define = 0;
  p->nsfx = 0;
  memset(p->err, 0, sizeof *p->err);
  if (setjmp(p->jb)) {
    table_rollback(p->t, &m);
    if (p->err->line == 0 && strcmp(p->err->msg, "out of memory") == 0)
      return 2;
    return 1;
  }
  lex(p);
  if (cur(p)->kind == K_EOF)
    return 0;
  if (cur(p)->kind != K_DEFINE)
    fail(p, "expected `#define`");
  define_directive(p);
  if (cur(p)->kind != K_EOF)
    fail(p, "one `#define` per line");
  return 0;
}

int zc_parse_constants(zc_table *t, const char *text, size_t len, zc_error *err,
                       char **skipped) {
  memset(err, 0, sizeof *err);
  *skipped = NULL;
  zc_table *c = zc_clone(t);
  zp *p = c ? calloc(1, sizeof(zp)) : NULL;
  sbuf *sk = p ? calloc(1, sizeof(sbuf)) : NULL;
  zc_error *e = sk ? calloc(1, sizeof(zc_error)) : NULL;
  if (!e) {
    free(sk);
    free(p);
    zc_free(c);
    snprintf(err->msg, sizeof err->msg, "out of memory");
    return 1;
  }
  clear_dirty(c);
  p->t = c;
  p->err = e;
  p->skips = sk;
  int status = 0;
  for (size_t at = 0; at < len && status != 2;) {
    size_t end = at;
    while (end < len && text[end] != '\n')
      end++;
    status = probe_line(p, text + at, end - at);
    if (status == 1) {
      /* the name: the word after `#define` */
      size_t i = at, wl = 0;
      while (i < end && text[i] != '#')
        i++;
      i++;
      while (i < end && (text[i] == ' ' || text[i] == '\t'))
        i++;
      i += 6; /* define */
      while (i < end && (text[i] == ' ' || text[i] == '\t'))
        i++;
      while (i + wl < end && is_ident_char((unsigned char)text[i + wl]))
        wl++;
      sb_printf(sk, "%.*s\t%s\n", (int)(i < end ? wl : 0), i < end ? text + i : "", e->msg);
    }
    at = end + 1;
  }
  free(p->tok);
  free(p->sfx);
  free(p->lit.s);
  free(p);
  free(e);
  if (status == 2 || sk->oom) {
    free(sk->s);
    free(sk);
    zc_free(c);
    snprintf(err->msg, sizeof err->msg, "out of memory");
    return 1;
  }
  *skipped = sk->s ? sk->s : calloc(1, 1);
  free(sk);
  if (!*skipped) {
    zc_free(c);
    snprintf(err->msg, sizeof err->msg, "out of memory");
    return 1;
  }
  swap_tables(t, c);
  zc_free(c);
  return 0;
}

/* ---------------------------------------------------------------------- */
/* Canonical type text for the R side (R/types.R's grammar) */

static void rtext(const zc_table *t, int ty, sbuf *b) {
  int q;
  int r = resolve(t, ty, &q);
  const znode *k = &t->nodes.v[r];
  if (k->kind == T_ARRAY) {
    /* the element type, then every dimension, outermost first: an array
       of 2 arrays of 3 shorts is "short[2][3]" */
    sbuf dims = {0};
    while (k->kind == T_ARRAY) {
      sb_printf(&dims, "[%" PRId64 "]", k->n < 0 ? (int64_t)0 : k->n);
      r = resolve(t, k->ref, &q);
      k = &t->nodes.v[r];
    }
    rtext(t, r, b);
    sb_puts(b, sb_str(&dims));
    if (dims.oom)
      b->oom = 1;
    free(dims.s);
    return;
  }
  int stars = 0;
  while (k->kind == T_PTR) {
    stars++;
    r = resolve(t, k->ref, &q);
    k = &t->nodes.v[r];
  }
  const char *base;
  if (k->kind == T_SCALAR)
    base = scalars[k->ref].name;
  else if (k->kind == T_AGG)
    base = STR(t, t->aggs.v[k->ref].rname);
  else if (k->kind == T_ENUM)
    base = STR(t, t->enums.v[k->ref].rname);
  else
    base = "void";
  int opaque = k->kind == T_FUNC || k->kind == T_ARRAY || k->kind == T_BAD;
  if (opaque && stars == 0) {
    sb_puts(b, "void");
    return;
  }
  if ((q & Q_CONST) && !opaque)
    sb_puts(b, "const ");
  sb_puts(b, base);
  if (stars) {
    sb_puts(b, " ");
    for (int i = 0; i < stars; i++)
      sb_puts(b, "*");
  }
}

int zc_typename(const zc_table *t, const char *text, size_t len, char **out, int64_t *align,
                zc_error *err) {
  memset(err, 0, sizeof *err);
  *out = NULL;
  *align = 0;
  zc_table *c = zc_clone(t);
  zp *p = c ? calloc(1, sizeof(zp)) : NULL;
  if (!p) {
    zc_free(c);
    snprintf(err->msg, sizeof err->msg, "out of memory");
    return 1;
  }
  p->t = c;
  p->src = text;
  p->len = len;
  p->err = err;
  p->no_define = 1;
  if (setjmp(p->jb)) {
    free(p->tok);
    free(p->sfx);
    free(p->lit.s);
    free(p);
    zc_free(c);
    return 1;
  }
  lex(p);
  if (cur(p)->kind == K_EOF)
    fail(p, "a type name is empty");
  int ty = type_name(p);
  if (cur(p)->kind != K_EOF) {
    char d[64];
    describe(p, cur(p), d, sizeof d);
    fail(p, "unexpected %s after a type name", d);
  }
  sbuf b = {0};
  rtext(c, ty, &b);
  *align = own_align(c, ty);
  free(p->tok);
  free(p->sfx);
  free(p->lit.s);
  free(p);
  zc_free(c);
  if (b.oom) {
    free(b.s);
    snprintf(err->msg, sizeof err->msg, "out of memory");
    return 1;
  }
  *out = b.s ? b.s : calloc(1, 1);
  return *out == NULL;
}

static const char *fn_node_reason(const zc_table *t, int fty, char *buf, size_t n);
static void print_decl(const zc_table *t, sbuf *b, int ty, const char *inner, int verbose,
                       int indent);

void zc_fn_free(zc_fn *f) {
  if (!f)
    return;
  free(f->ret);
  for (int i = 0; f->args && i < f->nargs; i++)
    free(f->args[i]);
  free(f->args);
  free(f->reason);
  free(f->text);
  memset(f, 0, sizeof *f);
}

static char *sb_take(sbuf *b, int *oom) {
  if (b->oom) {
    free(b->s);
    *oom = 1;
    return NULL;
  }
  char *s = b->s ? b->s : calloc(1, 1);
  if (!s)
    *oom = 1;
  return s;
}

int zc_fntype(const zc_table *t, const char *text, size_t len, zc_fn *out, zc_error *err) {
  memset(err, 0, sizeof *err);
  memset(out, 0, sizeof *out);
  zc_table *c = zc_clone(t);
  zp *p = c ? calloc(1, sizeof(zp)) : NULL;
  if (!p) {
    zc_free(c);
    snprintf(err->msg, sizeof err->msg, "out of memory");
    return 1;
  }
  p->t = c;
  p->src = text;
  p->len = len;
  p->err = err;
  p->no_define = 1;
  if (setjmp(p->jb)) {
    free(p->tok);
    free(p->sfx);
    free(p->lit.s);
    free(p);
    zc_free(c);
    return 1;
  }
  lex(p);
  if (cur(p)->kind == K_EOF)
    fail(p, "a type name is empty");
  int ty = type_name(p);
  if (cur(p)->kind != K_EOF) {
    char d[64];
    describe(p, cur(p), d, sizeof d);
    fail(p, "unexpected %s after a type name", d);
  }
  /* a pointer to a function, or a function type, through typedefs */
  int r = resolve(c, ty, NULL);
  int fty = -1;
  if (c->nodes.v[r].kind == T_FUNC) {
    fty = r;
  } else if (c->nodes.v[r].kind == T_PTR) {
    int to = resolve(c, c->nodes.v[r].ref, NULL);
    if (c->nodes.v[to].kind == T_FUNC)
      fty = to;
  }
  if (fty < 0)
    fail(p, "it is not a pointer to a function");
  const znode *k = &c->nodes.v[fty];
  int oom = 0;
  char why[512];
  const char *bad = fn_node_reason(c, fty, why, sizeof why);
  if (bad) {
    size_t nb = strlen(bad) + 1;
    out->reason = malloc(nb);
    if (out->reason)
      memcpy(out->reason, bad, nb);
    else
      oom = 1;
  }
  out->variadic = k->c;
  out->nargs = (int)k->b;
  out->args = calloc((size_t)(k->b ? k->b : 1), sizeof(char *));
  if (!out->args)
    oom = 1;
  sbuf b = {0};
  rtext(c, k->ref, &b);
  out->ret = sb_take(&b, &oom);
  int i = 0;
  for (int pi = (int)k->a; !oom && pi >= 0 && i < (int)k->b; pi = c->params.v[pi].next, i++) {
    sbuf a = {0};
    rtext(c, c->params.v[pi].type, &a);
    out->args[i] = sb_take(&a, &oom);
  }
  /* The signature in the canonical names, without parameter names: the
     text a callback and its pointer are tagged with. */
  sbuf s = {0};
  if (!oom) {
    size_t rl = strlen(out->ret);
    sb_puts(&s, out->ret);
    sb_puts(&s, rl && out->ret[rl - 1] == '*' ? "(*)(" : " (*)(");
    for (i = 0; i < out->nargs; i++) {
      if (i)
        sb_puts(&s, ", ");
      sb_puts(&s, out->args[i]);
    }
    if (out->variadic)
      sb_puts(&s, out->nargs ? ", ..." : "...");
    else if (!out->nargs)
      sb_puts(&s, "void");
    sb_puts(&s, ")");
    if (s.oom)
      oom = 1;
  }
  if (!oom)
    out->text = sb_take(&s, &oom);
  else
    free(s.s);
  free(p->tok);
  free(p->sfx);
  free(p->lit.s);
  free(p);
  zc_free(c);
  if (oom) {
    zc_fn_free(out);
    snprintf(err->msg, sizeof err->msg, "out of memory");
    return 1;
  }
  return 0;
}

/* ---------------------------------------------------------------------- */
/* Printing C */

static void put_indent(sbuf *b, int indent) {
  for (int i = 0; i < indent; i++)
    sb_puts(b, "  ");
}

static void put_quals(sbuf *b, int q) {
  if (q & Q_CONST)
    sb_puts(b, "const ");
  if (q & Q_VOLATILE)
    sb_puts(b, "volatile ");
}

static void print_base(const zc_table *t, sbuf *b, int ty, int verbose, int indent) {
  const znode *k = &t->nodes.v[ty];
  put_quals(b, k->quals);
  switch (k->kind) {
  case T_VOID:
    sb_puts(b, "void");
    break;
  case T_SCALAR:
    sb_puts(b, scalars[k->ref].name);
    break;
  case T_TYPEDEF:
    sb_puts(b, STR(t, t->typedefs.v[k->ref].name));
    break;
  case T_AGG: {
    const zagg *a = &t->aggs.v[k->ref];
    if (a->tag != NOSTR) {
      sb_printf(b, "%s %s", a->is_union ? "union" : "struct", STR(t, a->tag));
    } else {
      print_agg_body(t, b, k->ref, verbose, indent);
    }
    break;
  }
  case T_ENUM: {
    const zenum *e = &t->enums.v[k->ref];
    if (e->tag != NOSTR)
      sb_printf(b, "enum %s", STR(t, e->tag));
    else
      print_enum_body(t, b, k->ref, verbose, indent);
    break;
  }
  case T_BAD:
    if (k->c == BAD_NAMED) {
      sb_puts(b, STR(t, k->b));
    } else if (k->c == BAD_COMPLEX) {
      sb_puts(b, "_Complex ");
      print_decl(t, b, k->ref, "", verbose, indent);
    } else if (k->c == BAD_ATOMIC) {
      /* the qualifier form where it reads back the same, since a type
         name in `_Atomic(...)` cannot define a struct */
      int ik = t->nodes.v[k->ref].kind;
      if (ik == T_PTR || ik == T_ARRAY || ik == T_FUNC || ik == T_BAD) {
        sb_puts(b, "_Atomic(");
        print_decl(t, b, k->ref, "", verbose, indent);
        sb_puts(b, ")");
      } else {
        sb_puts(b, "_Atomic ");
        print_base(t, b, k->ref, verbose, indent);
      }
    }
    break;
  default:
    break;
  }
}

/* A pointer, or a block (`^`), to a declaration of `inner`. */
static void print_ptr_decl(const zc_table *t, sbuf *b, const znode *k, const char *inner,
                           int verbose, int indent) {
  sbuf s = {0};
  const znode *to = &t->nodes.v[k->ref];
  int paren = to->kind == T_ARRAY || to->kind == T_FUNC || k->kind == T_BAD;
  if (paren)
    sb_puts(&s, "(");
  sb_puts(&s, k->kind == T_BAD ? "^" : "*");
  if (k->quals & Q_CONST)
    sb_puts(&s, " const");
  if (k->quals & Q_VOLATILE)
    sb_puts(&s, " volatile");
  if (k->quals & Q_RESTRICT)
    sb_puts(&s, " restrict");
  if ((k->quals & (Q_CONST | Q_VOLATILE | Q_RESTRICT)) && inner[0])
    sb_puts(&s, " ");
  sb_puts(&s, inner);
  if (paren)
    sb_puts(&s, ")");
  if (s.oom)
    b->oom = 1;
  print_decl(t, b, k->ref, sb_str(&s), verbose, indent);
  free(s.s);
}

/* A declaration of `inner` (a name or an abstract declarator) of type ty,
   written inside out as C wants it. */
static void print_decl(const zc_table *t, sbuf *b, int ty, const char *inner, int verbose,
                       int indent) {
  const znode *k = &t->nodes.v[ty];
  switch (k->kind) {
  case T_BAD:
    if (k->c == BAD_SUFFIX) {
      print_decl(t, b, k->ref, inner, verbose, indent);
      sb_printf(b, " __attribute__((%s))", STR(t, k->b));
      return;
    }
    if (k->c != BAD_BLOCK)
      break;
    print_ptr_decl(t, b, k, inner, verbose, indent); /* a block, with `^` */
    return;
  case T_PTR:
    print_ptr_decl(t, b, k, inner, verbose, indent);
    return;
  case T_ARRAY: {
    sbuf s = {0};
    sb_puts(&s, inner);
    if (k->n < 0)
      sb_puts(&s, "[]");
    else
      sb_printf(&s, "[%" PRId64 "]", k->n);
    if (s.oom)
      b->oom = 1;
    print_decl(t, b, k->ref, sb_str(&s), verbose, indent);
    free(s.s);
    return;
  }
  case T_FUNC: {
    sbuf s = {0};
    sb_puts(&s, inner);
    sb_puts(&s, "(");
    int i = 0;
    for (int pi = (int)k->a; pi >= 0 && i < (int)k->b; pi = t->params.v[pi].next, i++) {
      if (i)
        sb_puts(&s, ", ");
      const zparam *pm = &t->params.v[pi];
      print_decl(t, &s, pm->type, pm->name != NOSTR ? STR(t, pm->name) : "", verbose, indent);
    }
    if (k->c)
      sb_puts(&s, i ? ", ..." : "...");
    else if (!i)
      sb_puts(&s, "void");
    sb_puts(&s, ")");
    if (s.oom)
      b->oom = 1;
    print_decl(t, b, k->ref, sb_str(&s), verbose, indent);
    free(s.s);
    return;
  }
  default:
    break;
  }
  print_base(t, b, ty, verbose, indent);
  if (inner[0]) {
    sb_puts(b, " ");
    sb_puts(b, inner);
  }
}

static void print_agg_body(const zc_table *t, sbuf *b, int ai, int verbose, int indent) {
  const zagg *a = &t->aggs.v[ai];
  sb_puts(b, a->is_union ? "union" : "struct");
  if (a->packed && a->aligned)
    sb_printf(b, " __attribute__((packed, aligned(%d)))", a->aligned);
  else if (a->packed)
    sb_puts(b, " __attribute__((packed))");
  else if (a->aligned)
    sb_printf(b, " __attribute__((aligned(%d)))", a->aligned);
  if (a->tag != NOSTR)
    sb_printf(b, " %s", STR(t, a->tag));
  if (!a->defined)
    return;
  sb_puts(b, " {\n");
  for (int m = a->first; m >= 0; m = t->members.v[m].next) {
    const zmember *mb = &t->members.v[m];
    put_indent(b, indent + 1);
    print_decl(t, b, mb->type, mb->name != NOSTR ? STR(t, mb->name) : "", verbose, indent + 1);
    if (mb->bits >= 0)
      sb_printf(b, " : %d", mb->bits);
    if (mb->aligned)
      sb_printf(b, " __attribute__((aligned(%d)))", mb->aligned);
    sb_puts(b, ";");
    if (verbose && a->reason == NOSTR)
      sb_printf(b, " /* offset %" PRId64 " */", mb->offset);
    sb_puts(b, "\n");
  }
  put_indent(b, indent);
  sb_puts(b, "}");
  if (verbose) {
    if (a->reason != NOSTR)
      sb_printf(b, " /* incomplete: %s */", STR(t, a->reason));
    else
      sb_printf(b, " /* size %" PRId64 ", align %" PRId64 " */", a->size, a->align);
  }
}

static void print_enum_body(const zc_table *t, sbuf *b, int ei, int verbose, int indent) {
  const zenum *e = &t->enums.v[ei];
  sb_puts(b, "enum");
  if (e->packed)
    sb_puts(b, " __attribute__((packed))");
  if (e->tag != NOSTR)
    sb_printf(b, " %s", STR(t, e->tag));
  if (e->fixed)
    sb_printf(b, " : %s", scalars[e->scalar].name);
  if (!e->defined)
    return;
  sb_puts(b, " {\n");
  for (int i = e->first; i >= 0; i = t->enumerators.v[i].next) {
    const zenumerator *x = &t->enumerators.v[i];
    put_indent(b, indent + 1);
    if (x->value == INT64_MIN)
      sb_printf(b, "%s = (-9223372036854775807LL - 1)", STR(t, x->name));
    else
      sb_printf(b, "%s = %" PRId64 "%s", STR(t, x->name), x->value,
                (x->value > INT32_MAX || x->value < INT32_MIN) ? "LL" : "");
    sb_puts(b, x->next >= 0 ? ",\n" : "\n");
  }
  put_indent(b, indent);
  sb_puts(b, "}");
  if (verbose)
    sb_printf(b, " /* %s */", scalars[e->scalar].name);
}

static void print_double(sbuf *b, double d) {
  uint64_t bits;
  memcpy(&bits, &d, sizeof bits);
  int neg = (int)(bits >> 63);
  int e = (int)((bits >> 52) & 0x7FF);
  uint64_t m = bits & ((UINT64_C(1) << 52) - 1);
  if (e == 0x7FF) {
    if (m)
      sb_puts(b, "(0.0/0.0)");
    else
      sb_puts(b, neg ? "(-1.0/0.0)" : "(1.0/0.0)");
    return;
  }
  if (e == 0 && m == 0) {
    sb_puts(b, neg ? "(-0.0)" : "0.0");
    return;
  }
  /* (1 + m/2^52) * 2^(e-1023), or m/2^52 * 2^-1022 when subnormal, as an
     integer mantissa times a power of two */
  uint64_t mant = e ? (m | (UINT64_C(1) << 52)) : m;
  int exp2 = (e ? e : 1) - 1023 - 52;
  sb_printf(b, "%s0x%" PRIX64 "p%d", neg ? "-" : "", mant, exp2);
}

static void print_string(sbuf *b, const char *s, size_t n) {
  sb_puts(b, "\"");
  for (size_t i = 0; i < n; i++) {
    unsigned char c = (unsigned char)s[i];
    if (c >= 32 && c < 127 && c != '"' && c != '\\' && c != '?')
      sb_add(b, (const char *)&c, 1);
    else
      sb_printf(b, "\\%03o", (unsigned)c);
  }
  sb_puts(b, "\"");
}

static void print_const(const zc_table *t, sbuf *b, const zconst *c) {
  sb_printf(b, "#define %s ", STR(t, c->name));
  if (c->kind == C_STRING) {
    print_string(b, STR(t, c->str), c->slen);
  } else if (c->kind == C_FLOAT) {
    /* a float constant reads back as a float */
    if (c->bits == 32)
      sb_puts(b, "((float)");
    print_double(b, c->d);
    if (c->bits == 32)
      sb_puts(b, ")");
  } else if (c->is_unsigned) {
    sb_printf(b, "%" PRIu64 "%s", c->u, c->bits == 64 ? "ULL" : "U");
  } else {
    int64_t v = sval((zval){0, 0, c->bits, c->u, 0});
    if (c->bits == 64 && v == INT64_MIN)
      sb_puts(b, "(-9223372036854775807LL - 1)");
    else if (c->bits == 32 && v == INT32_MIN)
      sb_puts(b, "(-2147483647 - 1)");
    else
      sb_printf(b, "%" PRId64 "%s", v, c->bits == 64 ? "LL" : "");
  }
  sb_puts(b, "\n");
}

static const char *func_reason(const zc_table *t, const zfunc *f, char *buf, size_t n);

static void print_func(const zc_table *t, sbuf *b, const zfunc *f, int verbose) {
  print_decl(t, b, f->type, STR(t, f->name), verbose, 0);
  if (f->label != NOSTR) {
    sb_puts(b, " __asm__(");
    const char *s = STR(t, f->label);
    print_string(b, s, strlen(s));
    sb_puts(b, ")");
  }
  sb_puts(b, f->has_body ? " {}" : ";");
  if (verbose) {
    char buf[512];
    const char *why = func_reason(t, f, buf, sizeof buf);
    if (why)
      sb_printf(b, " /* not callable: %s */", why);
  }
  sb_puts(b, "\n");
}

char *zc_print(const zc_table *t, int verbose) {
  sbuf b = {0};
  sb_puts(&b, "");
  for (int i = 0; i < t->aggs.n; i++) {
    const zagg *a = &t->aggs.v[i];
    if (!a->dead && a->tag != NOSTR)
      sb_printf(&b, "%s %s;\n", a->is_union ? "union" : "struct", STR(t, a->tag));
  }
  for (int i = 0; i < t->enums.n; i++) {
    const zenum *e = &t->enums.v[i];
    if (!e->dead && e->tag != NOSTR && !e->defined) {
      sb_printf(&b, "enum %s", STR(t, e->tag));
      if (e->fixed)
        sb_printf(&b, " : %s", scalars[e->scalar].name);
      sb_puts(&b, ";\n");
    }
  }
  for (int o = 0; o < t->order.n; o++) {
    const zorder *z = &t->order.v[o];
    if (z->dead)
      continue;
    if (z->pack)
      sb_printf(&b, "#pragma pack(push, %d)\n", z->pack);
    switch (z->kind) {
    case O_AGG:
      print_agg_body(t, &b, z->idx, verbose, 0);
      sb_puts(&b, ";\n");
      break;
    case O_ENUM:
      print_enum_body(t, &b, z->idx, verbose, 0);
      sb_puts(&b, ";\n");
      break;
    case O_TYPEDEF: {
      const ztypedef *d = &t->typedefs.v[z->idx];
      sb_puts(&b, "typedef ");
      print_decl(t, &b, d->type, STR(t, d->name), verbose, 0);
      if (d->aligned)
        sb_printf(&b, " __attribute__((aligned(%d)))", d->aligned);
      sb_puts(&b, ";\n");
      break;
    }
    case O_FUNC:
      print_func(t, &b, &t->funcs.v[z->idx], verbose);
      break;
    case O_CONST:
      print_const(t, &b, &t->consts.v[z->idx]);
      break;
    }
    if (z->pack)
      sb_puts(&b, "#pragma pack(pop)\n");
  }
  if (b.oom) {
    free(b.s);
    return NULL;
  }
  return b.s;
}

/* ---------------------------------------------------------------------- */
/* Why a function cannot be called (D12) */

/* Why a function type (a T_FUNC node) cannot be called or called back. */
static const char *fn_node_reason(const zc_table *t, int fty, char *buf, size_t n) {
  const znode *k = &t->nodes.v[fty];
  char why[400];
  if ((int)k->b > 255) {
    snprintf(buf, n, "a function may have at most 255 arguments, and this has %d", (int)k->b);
    return buf;
  }
  int i = 0;
  for (int pi = (int)k->a; pi >= 0 && i < (int)k->b; pi = t->params.v[pi].next, i++) {
    const zparam *pm = &t->params.v[pi];
    const char *bad = value_problem(t, pm->type, why, sizeof why);
    if (bad) {
      if (pm->name != NOSTR)
        snprintf(buf, n, "argument `%s`: %s", STR(t, pm->name), bad);
      else
        snprintf(buf, n, "argument %d: %s", i + 1, bad);
      return buf;
    }
  }
  int r = resolve(t, k->ref, NULL);
  if (t->nodes.v[r].kind != T_VOID) {
    const char *bad = value_problem(t, k->ref, why, sizeof why);
    if (bad) {
      snprintf(buf, n, "its result: %s", bad);
      return buf;
    }
  }
  return NULL;
}

static const char *func_reason(const zc_table *t, const zfunc *f, char *buf, size_t n) {
  if (f->has_body) {
    snprintf(buf, n, "its body was skipped: ffi_cdef() calls only what the library exports, "
                     "and does not compile function bodies");
    return buf;
  }
  return fn_node_reason(t, f->type, buf, n);
}

/* ---------------------------------------------------------------------- */
/* Export */

typedef struct {
  char **blocks;
  int n, cap;
  int oom;
} zarena;

static void *ar_alloc(zarena *a, size_t n) {
  if (a->oom)
    return NULL;
  if (!grow((void **)&a->blocks, &a->cap, a->n + 1, sizeof *a->blocks)) {
    a->oom = 1;
    return NULL;
  }
  char *m = calloc(1, n ? n : 1);
  if (!m) {
    a->oom = 1;
    return NULL;
  }
  a->blocks[a->n++] = m;
  return m;
}

static const char *ar_str(zarena *a, const char *s, size_t n) {
  char *m = ar_alloc(a, n + 1);
  if (m)
    memcpy(m, s, n);
  return m ? m : "";
}

static const char *ar_sb(zarena *a, sbuf *b) {
  const char *s = b->oom ? (a->oom = 1, "") : ar_str(a, sb_str(b), b->n);
  free(b->s);
  b->s = NULL;
  b->n = b->cap = 0;
  return s;
}

static const char *ar_rtext(zarena *a, const zc_table *t, int ty) {
  sbuf b = {0};
  rtext(t, ty, &b);
  return ar_sb(a, &b);
}

static int count_fields(const zc_table *t, int ai) {
  int n = 0;
  for (int m = t->aggs.v[ai].first; m >= 0; m = t->members.v[m].next) {
    const zmember *mb = &t->members.v[m];
    int r = resolve(t, mb->type, NULL);
    const znode *k = &t->nodes.v[r];
    if (mb->name == NOSTR && k->kind == T_AGG)
      n += count_fields(t, k->ref);
    else if (!(k->kind == T_ARRAY && k->n <= 0))
      n++;
  }
  return n;
}

static void fill_fields(zarena *a, const zc_table *t, int ai, double base, zc_xfield *f,
                        int *i, int *anon_union) {
  for (int m = t->aggs.v[ai].first; m >= 0; m = t->members.v[m].next) {
    const zmember *mb = &t->members.v[m];
    int r = resolve(t, mb->type, NULL);
    const znode *k = &t->nodes.v[r];
    if (mb->name == NOSTR && k->kind == T_AGG) {
      if (t->aggs.v[k->ref].is_union)
        *anon_union = 1;
      fill_fields(a, t, k->ref, base + (double)mb->offset, f, i, anon_union);
    } else if (!(k->kind == T_ARRAY && k->n <= 0)) {
      f[*i].name = ar_str(a, STR(t, mb->name), strlen(STR(t, mb->name)));
      f[*i].type = ar_rtext(a, t, mb->type);
      f[*i].offset = base + (double)mb->offset;
      (*i)++;
    }
  }
}

typedef struct {
  int seq, kind, idx;
} zseq;

static int cmp_seq(const void *x, const void *y) {
  const zseq *a = x, *b = y;
  return (a->seq > b->seq) - (a->seq < b->seq);
}

/* Does a double hold the integer exactly (D5)? Exactly when its bits,
   without the trailing zeros, fit the 53 of a double's significand, as the
   call path decides for a 64-bit result (src/zuffi_call.c). */
static int u64_exact(uint64_t u) {
  while (u && !(u & 1))
    u >>= 1;
  return u <= (UINT64_C(1) << 53);
}

static int i64_exact(int64_t v) {
  return u64_exact(v < 0 ? (uint64_t)(-(v + 1)) + 1 : (uint64_t)v);
}

zc_export *zc_export_changes(const zc_table *t) {
  zc_export *x = calloc(1, sizeof *x);
  zarena *a = calloc(1, sizeof *a);
  if (!x || !a) {
    free(x);
    free(a);
    return NULL;
  }
  x->arena = a;
  int nty = 0, nconst = 0, nfunc = 0;
  for (int i = 0; i < t->aggs.n; i++)
    nty += t->aggs.v[i].dirty && !t->aggs.v[i].dead;
  for (int i = 0; i < t->enums.n; i++)
    if (t->enums.v[i].dirty && !t->enums.v[i].dead) {
      nty++;
      nconst += t->enums.v[i].count;
    }
  for (int o = 0; o < t->order.n; o++) {
    const zorder *z = &t->order.v[o];
    if (z->dead)
      continue;
    if (z->kind == O_FUNC && t->funcs.v[z->idx].dirty)
      nfunc++;
    if (z->kind == O_CONST && t->consts.v[z->idx].dirty)
      nconst++;
  }
  int total = nty + nfunc + nconst;
  x->e = ar_alloc(a, sizeof(zc_xentry) * (size_t)(total ? total : 1));
  zseq *order = ar_alloc(a, sizeof(zseq) * (size_t)(nty ? nty : 1));
  if (a->oom) {
    zc_export_free(x);
    return NULL;
  }
  int k = 0;
  for (int i = 0; i < t->aggs.n; i++)
    if (t->aggs.v[i].dirty && !t->aggs.v[i].dead)
      order[k++] = (zseq){t->aggs.v[i].seq, 0, i};
  for (int i = 0; i < t->enums.n; i++)
    if (t->enums.v[i].dirty && !t->enums.v[i].dead)
      order[k++] = (zseq){t->enums.v[i].seq, 1, i};
  qsort(order, (size_t)k, sizeof *order, cmp_seq);
  int n = 0;
  for (int j = 0; j < k; j++) {
    zc_xentry *e = &x->e[n++];
    if (order[j].kind == 0) {
      const zagg *g = &t->aggs.v[order[j].idx];
      e->kind = ZC_X_AGG;
      e->name = ar_str(a, STR(t, g->rname), strlen(STR(t, g->rname)));
      e->is_union = g->is_union;
      e->packed = g->packed || g->pack;
      if (g->reason != NOSTR) {
        e->reason = ar_str(a, STR(t, g->reason), strlen(STR(t, g->reason)));
        continue;
      }
      e->size = (double)g->size;
      e->align = (double)g->align;
      e->nfields = count_fields(t, order[j].idx);
      e->fields = ar_alloc(a, sizeof(zc_xfield) * (size_t)(e->nfields ? e->nfields : 1));
      if (!e->fields)
        break;
      int fi = 0, anon_union = 0;
      fill_fields(a, t, order[j].idx, 0, e->fields, &fi, &anon_union);
      char buf[400];
      if (anon_union && !g->is_union) {
        snprintf(buf, sizeof buf,
                 "C `%s` holds an anonymous union, which is not passed by value in this version",
                 STR(t, g->rname));
        e->byvalue = ar_str(a, buf, strlen(buf));
      } else if (e->nfields == 0) {
        snprintf(buf, sizeof buf, "C `%s` has no members to pass", STR(t, g->rname));
        e->byvalue = ar_str(a, buf, strlen(buf));
      }
    } else {
      const zenum *en = &t->enums.v[order[j].idx];
      e->kind = ZC_X_ENUM;
      e->name = ar_str(a, STR(t, en->rname), strlen(STR(t, en->rname)));
      e->base = scalars[en->scalar].name;
      if (!en->defined) {
        char buf[300];
        snprintf(buf, sizeof buf, "`%s` is declared without its enumerators", e->name);
        e->reason = ar_str(a, buf, strlen(buf));
        continue;
      }
      e->nvals = en->count;
      e->val_names = ar_alloc(a, sizeof(char *) * (size_t)(en->count ? en->count : 1));
      e->val_values = ar_alloc(a, sizeof(double) * (size_t)(en->count ? en->count : 1));
      if (!e->val_names || !e->val_values)
        break;
      int vi = 0;
      for (int q = en->first; q >= 0; q = t->enumerators.v[q].next, vi++) {
        const zenumerator *z = &t->enumerators.v[q];
        e->val_names[vi] = ar_str(a, STR(t, z->name), strlen(STR(t, z->name)));
        e->val_values[vi] = (double)z->value;
      }
    }
  }
  /* functions, then constants (enumerators, then #defines in order) */
  for (int o = 0; o < t->order.n; o++) {
    const zorder *z = &t->order.v[o];
    if (z->dead || z->kind != O_FUNC || !t->funcs.v[z->idx].dirty)
      continue;
    const zfunc *f = &t->funcs.v[z->idx];
    zc_xentry *e = &x->e[n++];
    const znode *fk = &t->nodes.v[f->type];
    e->kind = ZC_X_FUNC;
    e->name = ar_str(a, STR(t, f->name), strlen(STR(t, f->name)));
    const char *sym = f->label != NOSTR ? STR(t, f->label) : STR(t, f->name);
    e->symbol = ar_str(a, sym, strlen(sym));
    char buf[512];
    const char *why = func_reason(t, f, buf, sizeof buf);
    if (why)
      e->reason = ar_str(a, why, strlen(why));
    sbuf sb = {0};
    print_decl(t, &sb, f->type, STR(t, f->name), 0, 0);
    e->signature = ar_sb(a, &sb);
    e->ret = ar_rtext(a, t, fk->ref);
    e->variadic = fk->c;
    e->nfields = (int)fk->b;
    e->fields = ar_alloc(a, sizeof(zc_xfield) * (size_t)(fk->b ? fk->b : 1));
    if (!e->fields)
      break;
    int i = 0;
    for (int pi = (int)fk->a; pi >= 0 && i < (int)fk->b; pi = t->params.v[pi].next, i++) {
      const zparam *pm = &t->params.v[pi];
      e->fields[i].name =
          pm->name != NOSTR ? ar_str(a, STR(t, pm->name), strlen(STR(t, pm->name))) : "";
      e->fields[i].type = ar_rtext(a, t, pm->type);
    }
  }
  for (int i = 0; i < t->enums.n; i++) {
    const zenum *en = &t->enums.v[i];
    if (!en->dirty || en->dead || !en->defined)
      continue;
    for (int q = en->first; q >= 0; q = t->enumerators.v[q].next) {
      const zenumerator *z = &t->enumerators.v[q];
      zc_xentry *e = &x->e[n++];
      e->kind = ZC_X_CONST;
      e->name = ar_str(a, STR(t, z->name), strlen(STR(t, z->name)));
      e->ctype = ZC_C_INT;
      e->num = (double)z->value;
      e->exact = i64_exact(z->value);
    }
  }
  for (int o = 0; o < t->order.n; o++) {
    const zorder *z = &t->order.v[o];
    if (z->dead || z->kind != O_CONST || !t->consts.v[z->idx].dirty)
      continue;
    const zconst *c = &t->consts.v[z->idx];
    zc_xentry *e = &x->e[n++];
    e->kind = ZC_X_CONST;
    e->name = ar_str(a, STR(t, c->name), strlen(STR(t, c->name)));
    if (c->kind == C_STRING) {
      e->ctype = ZC_C_STRING;
      e->str = ar_str(a, STR(t, c->str), c->slen);
      e->strlen = c->slen;
    } else if (c->kind == C_FLOAT) {
      e->ctype = ZC_C_FLOAT;
      e->num = c->d;
      e->exact = 1;
    } else {
      e->ctype = ZC_C_INT;
      if (c->is_unsigned) {
        e->num = (double)c->u;
        e->exact = u64_exact(c->u);
      } else {
        int64_t v = sval((zval){0, 0, c->bits, c->u, 0});
        e->num = (double)v;
        e->exact = i64_exact(v);
      }
    }
  }
  x->n = n;
  if (a->oom) {
    zc_export_free(x);
    return NULL;
  }
  return x;
}

void zc_export_free(zc_export *x) {
  if (!x)
    return;
  zarena *a = x->arena;
  if (a) {
    for (int i = 0; i < a->n; i++)
      free(a->blocks[i]);
    free(a->blocks);
    free(a);
  }
  free(x);
}
