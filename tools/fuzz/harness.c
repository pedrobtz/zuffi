/* The fuzz target for the declaration parser (src/zuffi_cdef.c), built
   without R by r-actions' fuzz.yml (.github/workflows/fuzz.yaml), under
   ASan and UBSan. The oracle is more than "no crash":

   - text that parses prints as declarations that parse back to the same
     table (the verbose print, with every layout, value and reason, is
     equal): the round trip of design §8;
   - text that fails leaves the table exactly as it was, and says where;
   - text that parses parses again into the same table, as a header read
     twice does;
   - a type name ("//T\n" first) never changes the table;
   - constants ("//C\n" first, ffi_include()'s probe lines) never fail
     but for memory, each line that is not read is listed as skipped with
     a reason, and the table they make still round-trips;
   - a function-pointer type ("//F\n" first, a callback's signature)
     never changes the table, and when it can be called, the canonical
     signature it is tagged with reads back to the same result,
     parameters and variadic flag (one that cannot be called is tagged
     with `void` for what zuffi cannot pass, so it does not).

   Built with -DZUFFI_FUZZ_MAIN it is also a standalone driver that runs
   each file given (a replay), or with `-mutate N`, N naive mutations of
   them, for a machine without libFuzzer. */
#include "zuffi_cdef.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char prelude[] =
    "struct node { int v; struct node *next; };\n"
    "typedef struct node node;\n"
    "typedef struct { double x, y; } pt;\n"
    "typedef pt apt __attribute__((aligned(32)));\n"
    "enum color { RED, GREEN = 4, BLUE };\n"
    "#define N 4\n"
    "typedef int vec[N];\n"
    "int add(int a, int b);\n";

#if defined(ZUFFI_FUZZ_MAIN)
static const uint8_t *current;
static size_t current_size;
#endif

static void die(const char *what, const char *a, const char *b) {
#if defined(ZUFFI_FUZZ_MAIN) /* libFuzzer saves the input itself */
  FILE *f = fopen("crash-input", "wb");
  if (f) {
    fwrite(current, 1, current_size, f);
    fclose(f);
  }
#endif
  fprintf(stderr, "zuffi_cdef oracle: %s\n", what);
  if (a)
    fprintf(stderr, "--- first\n%s\n", a);
  if (b)
    fprintf(stderr, "--- second\n%s\n", b);
  abort();
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
  if (size > 65536)
    return 0;
#if defined(ZUFFI_FUZZ_MAIN)
  current = data;
  current_size = size;
#endif
  zc_error err;
  zc_table *t = zc_new();
  if (!t)
    return 0;
  if (zc_parse(t, prelude, sizeof prelude - 1, &err))
    die(err.msg, prelude, NULL);
  char *before = zc_print(t, 1);
  if (!before) {
    zc_free(t);
    return 0;
  }
  if (size >= 4 && memcmp(data, "//T\n", 4) == 0) {
    char *out = NULL;
    int64_t align = -1;
    if (zc_typename(t, (const char *)data + 4, size - 4, &out, &align, &err) == 0) {
      if (!out || !out[0])
        die("a type name gave no text", NULL, NULL);
      if (align < 0 || (align & (align - 1)) != 0)
        die("a type name gave an alignment that is not 0 or a power of two", NULL, NULL);
      free(out);
    } else if (!err.msg[0]) {
      die("a failed type name gave no message", NULL, NULL);
    }
    char *after = zc_print(t, 1);
    if (after && strcmp(before, after) != 0)
      die("a type name changed the table", before, after);
    free(after);
  } else if (size >= 4 && memcmp(data, "//F\n", 4) == 0) {
    zc_fn f, g;
    if (zc_fntype(t, (const char *)data + 4, size - 4, &f, &err) == 0) {
      if (!f.ret || !f.text || (f.nargs && !f.args))
        die("a function type gave no text", NULL, NULL);
      if (!f.reason) {
        if (zc_fntype(t, f.text, strlen(f.text), &g, &err))
          die("a function type written back does not read", err.msg, f.text);
        int same = strcmp(f.ret, g.ret) == 0 && f.nargs == g.nargs &&
                   f.variadic == g.variadic && !g.reason;
        for (int k = 0; same && k < f.nargs; k++)
          same = strcmp(f.args[k], g.args[k]) == 0;
        if (!same)
          die("a function type written back reads differently", f.text, g.text);
        zc_fn_free(&g);
      }
      zc_fn_free(&f);
    } else if (!err.msg[0]) {
      die("a failed function type gave no message", NULL, NULL);
    }
    char *after = zc_print(t, 1);
    if (after && strcmp(before, after) != 0)
      die("a function type changed the table", before, after);
    free(after);
  } else if (size >= 4 && memcmp(data, "//C\n", 4) == 0) {
    char *skipped = NULL;
    if (zc_parse_constants(t, (const char *)data + 4, size - 4, &err, &skipped)) {
      if (strcmp(err.msg, "out of memory") != 0)
        die("constants failed other than for memory", err.msg, NULL);
    } else {
      for (const char *q = skipped; *q;) {
        const char *nl = strchr(q, '\n');
        const char *tab = strchr(q, '\t');
        if (!nl || !tab || tab > nl || tab + 1 == nl)
          die("a skipped constant without its reason", skipped, NULL);
        q = nl + 1;
      }
      free(skipped);
      char *text = zc_print(t, 0), *verbose = zc_print(t, 1);
      zc_table *u = text && verbose ? zc_new() : NULL;
      if (u) {
        if (zc_parse(u, text, strlen(text), &err))
          die("printed constants do not parse", err.msg, text);
        char *again = zc_print(u, 1);
        if (again && strcmp(verbose, again) != 0)
          die("the round trip changed the constants", verbose, again);
        free(again);
        zc_free(u);
      }
      free(text);
      free(verbose);
    }
  } else if (zc_parse(t, (const char *)data, size, &err)) {
    if (!err.msg[0])
      die("an error gave no message", NULL, NULL);
    if (err.line < 0 || err.column < 0 || (err.line == 0) != (err.column == 0))
      die("an error gave an impossible place", err.msg, NULL);
    char *after = zc_print(t, 1);
    if (after && strcmp(before, after) != 0)
      die("a failed parse changed the table", before, after);
    free(after);
  } else {
    zc_export_free(zc_export_changes(t));
    char *text = zc_print(t, 0), *verbose = zc_print(t, 1);
    if (text && verbose) {
      zc_table *u = zc_new();
      if (u) {
        if (zc_parse(u, text, strlen(text), &err)) {
          char where[600];
          snprintf(where, sizeof where, "%d:%d %s", err.line, err.column, err.msg);
          die("printed declarations do not parse", where, text);
        }
        char *again = zc_print(u, 1);
        if (again && strcmp(verbose, again) != 0)
          die("the round trip changed the table", verbose, again);
        free(again);
        zc_free(u);
      }
      if (zc_parse(t, (const char *)data, size, &err)) {
        char where[600];
        snprintf(where, sizeof where, "%d:%d %s", err.line, err.column, err.msg);
        die("declarations that parsed do not parse a second time", where, text);
      }
    }
    free(text);
    free(verbose);
  }
  free(before);
  zc_free(t);
  return 0;
}

#if defined(ZUFFI_FUZZ_MAIN)
static unsigned long long rng = 88172645463325252ULL;
static unsigned next_rand(void) {
  rng ^= rng << 13;
  rng ^= rng >> 7;
  rng ^= rng << 17;
  return (unsigned)(rng >> 11);
}

static const char *tokens[] = {
    "struct ", "union ", "enum ", "typedef ", "int ", "char ", "long ", "unsigned ", "const ",
    "*", "(", ")", "[", "]", "{", "}", ";", ",", "...", "__attribute__((packed))",
    "__attribute__((aligned(8)))", "#pragma pack(push, 2)\n", "#pragma pack(pop)\n",
    "#define X 3\n", "sizeof(int)", ":", "=", "1", "0x7fffffff", "-", "<<", "_Complex ",
    "_Atomic ", "void ", "double ", "x", "f", "__asm__(\"s\")", "\"str\"", "'a'", "?", "<",
    "^", ": unsigned char ", "#define Y (X + 1)\n"};

int main(int argc, char **argv) {
  long mutate = 0;
  int first = 1;
  const char *seed = getenv("ZUFFI_FUZZ_SEED");
  if (seed && atoll(seed))
    rng = (unsigned long long)atoll(seed);
  if (argc > 2 && strcmp(argv[1], "-mutate") == 0) {
    mutate = atol(argv[2]);
    first = 3;
  }
  for (int i = first; i < argc; i++) {
    FILE *f = fopen(argv[i], "rb");
    if (!f)
      continue;
    static char buf[65536];
    size_t n = fread(buf, 1, sizeof buf, f);
    fclose(f);
    LLVMFuzzerTestOneInput((const uint8_t *)buf, n);
    for (long k = 0; k < mutate; k++) {
      static char m[65536];
      size_t len = n;
      memcpy(m, buf, n);
      int edits = 1 + (int)(next_rand() % 4);
      for (int e = 0; e < edits; e++) {
        unsigned op = next_rand() % 4;
        size_t at = len ? next_rand() % len : 0;
        if (op == 0 && len) { /* delete a run */
          size_t run = 1 + next_rand() % 8;
          if (at + run > len)
            run = len - at;
          memmove(m + at, m + at + run, len - at - run);
          len -= run;
        } else if (op == 1) { /* insert a token */
          const char *tk = tokens[next_rand() % (sizeof tokens / sizeof tokens[0])];
          size_t tl = strlen(tk);
          if (len + tl < sizeof m) {
            memmove(m + at + tl, m + at, len - at);
            memcpy(m + at, tk, tl);
            len += tl;
          }
        } else if (op == 2 && len) { /* flip a byte */
          m[at] = (char)(next_rand() % 128);
        } else if (len) { /* duplicate a run */
          size_t run = 1 + next_rand() % 32;
          if (at + run > len)
            run = len - at;
          if (len + run < sizeof m) {
            memmove(m + at + run, m + at, len - at);
            len += run;
          }
        }
      }
      LLVMFuzzerTestOneInput((const uint8_t *)m, len);
    }
  }
  return 0;
}
#endif
