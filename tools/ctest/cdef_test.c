/* The declaration parser's C test (src/zuffi_cdef.c), with no R: what
   r-actions' mutation job runs (.github/workflows/mutation.yaml), and
   tools/ci/platform.sh on Linux and macOS. It exits non-zero on the first
   difference, so a mutant that changes an answer is killed.

   Oracles:
   - layout: the fixture's types (src/fixture/zuffi_fixture_types.h and
     zuffi_abi_types.h) parsed, and each type's size and alignment, each
     member's offset and each enumerator's value compared with what this
     compiler computed from the same text (fx_layout[] and fx_offsets[] in
     src/fixture/zuffi_fixture.c, the tables test-cdef-layout.R uses);
   - round trip: every input of the fuzz corpus (tools/fuzz/corpus) through
     the fuzz harness's own checks (tools/fuzz/harness.c): printed
     declarations parse back to the same table, and a failed parse leaves
     the table as it was;
   - known answers: limits at their edges, and errors at their place.

   Built by tools/ctest/Makefile, run from anywhere: the sources are found
   under ZUFFI_ROOT, which the Makefile sets. */
#include "zuffi_cdef.h"
#include "zuffi_fixture.h"

#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef ZUFFI_ROOT
#define ZUFFI_ROOT "."
#endif

int LLVMFuzzerTestOneInput(const unsigned char *data, size_t size);

static int failures = 0;

static void fail(const char *what, const char *a, const char *b) {
  failures++;
  fprintf(stderr, "cdef_test: %s%s%s%s%s\n", what, a ? ": " : "", a ? a : "", b ? " / " : "",
          b ? b : "");
}

static char *slurp(const char *rel, size_t *len) {
  char path[4096];
  snprintf(path, sizeof path, "%s/%s", ZUFFI_ROOT, rel);
  FILE *f = fopen(path, "rb");
  if (!f) {
    fail("cannot read", path, NULL);
    return NULL;
  }
  size_t cap = 1 << 16, n = 0;
  char *buf = malloc(cap);
  size_t k;
  while (buf && (k = fread(buf + n, 1, cap - n, f)) > 0) {
    n += k;
    if (n == cap) {
      char *more = realloc(buf, cap *= 2);
      if (!more) {
        free(buf);
        buf = NULL;
      }
      buf = more;
    }
  }
  fclose(f);
  if (buf)
    buf[n < cap ? n : cap - 1] = '\0';
  *len = n;
  return buf;
}

/* One expression's value, through an enumerator the parser computes. */
static int eval(zc_table *t, const char *expr, double *out) {
  char text[512];
  zc_error err;
  snprintf(text, sizeof text, "enum { zuffi_ctest_q = %s };", expr);
  zc_table *u = zc_clone(t);
  if (!u)
    return 1;
  int bad = zc_parse(u, text, strlen(text), &err);
  if (!bad) {
    zc_export *x = zc_export_changes(u);
    bad = !x || x->n != 1 || x->e[0].kind != ZC_X_ENUM || x->e[0].nvals != 1;
    if (!bad)
      *out = x->e[0].val_values[0];
    zc_export_free(x);
  } else {
    fail("cannot evaluate", expr, err.msg);
  }
  zc_free(u);
  return bad;
}

/* The canonical text of a type name (a typedef resolves to its struct). */
static char *canonical(zc_table *t, const char *name) {
  char *out = NULL;
  int64_t align = 0;
  zc_error err;
  if (zc_typename(t, name, strlen(name), &out, &align, &err))
    return NULL;
  return out;
}

static void check_layout(void) {
  size_t n1, n2;
  char *a = slurp("src/fixture/zuffi_fixture_types.h", &n1);
  char *b = slurp("src/fixture/zuffi_abi_types.h", &n2);
  if (!a || !b) {
    free(a);
    free(b);
    return;
  }
  size_t n = n1 + 1 + n2;
  char *text = malloc(n + 1);
  memcpy(text, a, n1);
  text[n1] = '\n';
  memcpy(text + n1 + 1, b, n2);
  text[n] = '\0';
  free(a);
  free(b);

  zc_table *t = zc_new();
  zc_error err;
  if (zc_parse(t, text, n, &err)) {
    char where[600];
    snprintf(where, sizeof where, "%d:%d %s", err.line, err.column, err.msg);
    fail("the fixture's types do not parse", where, NULL);
    free(text);
    zc_free(t);
    return;
  }
  free(text);
  zc_export *x = zc_export_changes(t);
  if (!x) {
    fail("out of memory", NULL, NULL);
    zc_free(t);
    return;
  }

  int types = 0, consts = 0, offsets = 0;
  for (int i = 0; i < fx_layout_n; i++) {
    const fx_layout_row *r = &fx_layout[i];
    char expr[300];
    double got;
    if (r->align == 0) {
      /* a constant the compiler evaluated: an enumerator of the header */
      int found = 0;
      for (int k = 0; k < x->n && !found; k++)
        for (int j = 0; x->e[k].kind == ZC_X_ENUM && j < x->e[k].nvals; j++)
          if (strcmp(x->e[k].val_names[j], r->name) == 0) {
            found = 1;
            if (x->e[k].val_values[j] != (double)r->size)
              fail("an enumerator's value differs from the compiler's", r->name, NULL);
          }
      if (!found)
        fail("an enumerator is missing", r->name, NULL);
      consts++;
      continue;
    }
    snprintf(expr, sizeof expr, "sizeof(%s)", r->name);
    if (!eval(t, expr, &got) && got != (double)r->size) {
      char v[100];
      snprintf(v, sizeof v, "%.0f, the compiler %zu", got, r->size);
      fail("a size differs from the compiler's", r->name, v);
    }
    snprintf(expr, sizeof expr, "_Alignof(%s)", r->name);
    if (!eval(t, expr, &got) && got != (double)r->align) {
      char v[100];
      snprintf(v, sizeof v, "%.0f, the compiler %zu", got, r->align);
      fail("an alignment differs from the compiler's", r->name, v);
    }
    types++;
  }

  for (int i = 0; i < fx_offsets_n; i++) {
    const fx_offset_row *r = &fx_offsets[i];
    if (strpbrk(r->member, ".[")) /* paths are R's (ffi_offsetof()) */
      continue;
    char *name = canonical(t, r->type);
    if (!name) {
      fail("a type name does not read", r->type, NULL);
      continue;
    }
    int found = 0;
    for (int k = 0; k < x->n && !found; k++) {
      const zc_xentry *e = &x->e[k];
      if (e->kind != ZC_X_AGG || strcmp(e->name, name) != 0)
        continue;
      for (int j = 0; j < e->nfields; j++)
        if (strcmp(e->fields[j].name, r->member) == 0) {
          found = 1;
          if (e->fields[j].offset != (double)r->offset) {
            char v[100];
            snprintf(v, sizeof v, "%.0f, the compiler %zu", e->fields[j].offset, r->offset);
            fail("an offset differs from the compiler's", r->type, v);
          }
        }
    }
    if (!found)
      fail("a member is missing", r->type, r->member);
    free(name);
    offsets++;
  }
  zc_export_free(x);
  zc_free(t);
  printf("layout: %d types, %d constants, %d offsets\n", types, consts, offsets);
  if (types < 40 || consts < 5 || offsets < 50)
    fail("fewer layout rows than the fixture has", NULL, NULL);
}

/* Every corpus input through the harness, which aborts on a difference. */
static void check_corpus(void) {
  char dir[4096];
  snprintf(dir, sizeof dir, "%s/tools/fuzz/corpus", ZUFFI_ROOT);
  DIR *d = opendir(dir);
  if (!d) {
    fail("cannot open", dir, NULL);
    return;
  }
  int n = 0;
  struct dirent *e;
  while ((e = readdir(d)) != NULL) {
    if (e->d_name[0] == '.')
      continue;
    char rel[4096];
    size_t len;
    snprintf(rel, sizeof rel, "tools/fuzz/corpus/%s", e->d_name);
    char *buf = slurp(rel, &len);
    if (!buf)
      continue;
    LLVMFuzzerTestOneInput((const unsigned char *)buf, len);
    free(buf);
    n++;
  }
  closedir(d);
  printf("corpus: %d inputs\n", n);
  if (n < 20)
    fail("fewer corpus inputs than tools/fuzz/corpus has", NULL, NULL);
}

/* Answers known without the compiler: the limits of zuffi_cdef.h at their
   edges (as test-cdef-layout.R straddles them in R), and errors on their
   line. */
static void expect_parse(const char *text, int ok, int line, const char *what) {
  zc_table *t = zc_new();
  zc_error err;
  int bad = zc_parse(t, text, strlen(text), &err);
  if (ok && bad)
    fail("refused", what, err.msg);
  else if (!ok && !bad)
    fail("accepted", what, NULL);
  else if (!ok && line && err.line != line) {
    char v[700];
    snprintf(v, sizeof v, "on line %d, expected %d (%s)", err.line, line, err.msg);
    fail("an error's place", what, v);
  }
  zc_free(t);
}

/* `n` levels of a type, a declarator or an expression. */
static void nest(char *out, int kind, int n) {
  char *p = out;
  const char *head[] = {"typedef int ", "int ", "#define K "};
  p += sprintf(p, "%s", head[kind]);
  for (int i = 0; i < n; i++)
    *p++ = kind == 0 ? '*' : '(';
  p += sprintf(p, "%s", kind == 0 ? "p" : kind == 1 ? "x" : "1");
  for (int i = 0; kind && i < n; i++)
    *p++ = ')';
  sprintf(p, "%s", kind == 2 ? "\n" : ";");
}

static void check_known(void) {
  /* nesting: at most 256 levels, the outermost counting as one */
  const char *kinds[] = {"a pointer type", "a declarator", "an expression"};
  for (int k = 0; k < 3; k++) {
    char text[1024];
    nest(text, k, ZC_MAX_DEPTH - 2);
    expect_parse(text, 1, 0, kinds[k]);
    nest(text, k, ZC_MAX_DEPTH - 1);
    expect_parse(text, 1, 0, kinds[k]);
    nest(text, k, ZC_MAX_DEPTH);
    expect_parse(text, 0, 1, kinds[k]);
  }
  /* object size: 2^53 - 1 bytes, one array and members together */
  expect_parse("struct big1 { char a[9007199254740991]; };", 1, 0, "2^53 - 1 bytes");
  expect_parse("struct big2 { char a[9007199254740992]; };", 0, 1, "2^53 bytes");
  expect_parse("struct big3 { char a[4503599627370496]; char b[4503599627370495]; };", 1, 0,
               "2^53 - 1 bytes in two members");
  expect_parse("struct big4 { char a[4503599627370496]; char b[4503599627370496]; };", 0, 1,
               "2^53 bytes in two members");
  expect_parse("struct big5 { int a[2251799813685248]; };", 0, 1, "2^53 bytes of int");
  /* alignment, packing and vector size: a power of two up to 2^28 */
  expect_parse("struct al1 { int x; } __attribute__((aligned(268435456)));", 1, 0,
               "aligned(2^28)");
  expect_parse("struct al2 { int x; } __attribute__((aligned(536870912)));", 0, 1,
               "aligned(2^29)");
  expect_parse("struct al3 { int x; } __attribute__((aligned(3)));", 0, 1, "aligned(3)");
  expect_parse("#pragma pack(268435456)\nstruct pk1 { char c; int x; };\n#pragma pack()", 1, 0,
               "pack(2^28)");
  expect_parse("#pragma pack(536870912)\nstruct pk2 { int x; };", 0, 1, "pack(2^29)");
  expect_parse("typedef float v __attribute__((vector_size(536870912)));", 0, 1,
               "vector_size(2^29)");
  /* errors on their line */
  expect_parse("int f(int);\nint g(int", 0, 2, "an unclosed parameter list");
  expect_parse("struct s { int x; };\n\nstruct s { long x; };", 0, 3, "a struct defined twice");
}

int main(void) {
  check_layout();
  check_corpus();
  check_known();
  if (failures) {
    fprintf(stderr, "cdef_test: %d failures\n", failures);
    return 1;
  }
  printf("cdef_test: ok\n");
  return 0;
}
