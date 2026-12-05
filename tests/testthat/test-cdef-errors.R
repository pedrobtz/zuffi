# Malformed declarations: a zuffi_declare_error that says where, and a
# handle left exactly as it was when the error is part way through.

test_that("an error gives its line and column", {
  lib <- fixture_lib()
  err <- tryCatch(ffi_cdef(lib, "int a;\n  int b c;\n"), zuffi_declare_error = identity)
  expect_identical(c(err$line, err$column), c(2L, 9L))
  err <- tryCatch(ffi_cdef(lib, c("int ok(void);", "struct s { int x }", "int z;")), zuffi_declare_error = identity)
  expect_identical(c(err$line, err$column), c(2L, 18L))
  # a tab is one column, as C's compilers count
  err <- tryCatch(ffi_cdef(lib, "\tint 3x;"), zuffi_declare_error = identity)
  expect_identical(c(err$line, err$column), c(1L, 6L))
  expect_snapshot(error = TRUE, {
    ffi_cdef(lib, "int f(int x;")
    ffi_cdef(lib, "#include <stdio.h>")
    ffi_cdef(lib, "#define F(x) (x)")
    ffi_cdef(lib, "#if 1\nint x;\n#endif")
    ffi_cdef(lib, "enum e { A = 1 / 0 };")
    ffi_cdef(lib, "struct s { int x; int x; };")
    ffi_cdef(lib, "int a[-1];")
    ffi_cdef(lib, "unknown_t f(void);")
  })
})

test_that("a keyword is never the name a declarator declares", {
  # A fuzz finding: `typedef void (static(void));` was read as a typedef
  # named `static`, which the printer wrote back as text that does not
  # parse. Every storage class and function specifier is refused there.
  lib <- fixture_lib()
  for (w in c("typedef", "extern", "static", "inline", "register", "auto", "_Noreturn", "_Thread_local")) {
    expect_error(ffi_cdef(lib, sprintf("typedef void (%s(void));", w)), class = "zuffi_declare_error", info = w)
    expect_error(ffi_cdef(lib, sprintf("int (%s);", w)), class = "zuffi_declare_error", info = w)
  }
  # the same words as storage classes are still read
  expect_no_error(ffi_cdef(lib, "static int f(void); extern int (g)(int);"))
})

test_that("an error part way leaves the handle as it was", {
  skip_if_no_target()
  lib <- typed_fixture()
  ffi_cdef(lib, "int fx_sum3(int a, int b, int c);\n#define K 1")
  f <- lib$fx_sum3
  before <- cdef_print(lib, verbose = TRUE)
  bound <- sort(ls(lib, all.names = TRUE))
  fns <- ffi_functions(lib)
  cons <- ffi_constants(lib)
  sizes <- ffi_sizeof(lib, "fx_pt")
  # the parser's error, after declarations it had read
  expect_error(ffi_cdef(lib, "
    struct later { int x; };
    typedef struct later later_t;
    int fx_sum3(double a);
    #define K 2
    enum more { M1 = 7 };
    int broken(;
  "), class = "zuffi_declare_error")
  # an error after the parse, while binding (an annotation that does not fit)
  expect_error(ffi_cdef(lib, "
    struct later { int x; };
    int fx_sum3(double a);
    #define K 2
    enum more { M1 = 7 };
    void fx_fill_int(int *out, int n);
  ", annotate = list(fx_fill_int = list(n = ffi_out(1)))), class = "zuffi_declare_error")
  expect_identical(cdef_print(lib, verbose = TRUE), before)
  expect_identical(sort(ls(lib, all.names = TRUE)), bound)
  expect_identical(ffi_functions(lib), fns)
  expect_identical(ffi_constants(lib), cons)
  expect_identical(lib$fx_sum3, f)
  expect_identical(lib$K, 1L)
  expect_false(exists("M1", envir = lib, inherits = FALSE))
  expect_false(exists("struct later", envir = lib_types(lib)$structs, inherits = FALSE))
  expect_error(ffi_sizeof(lib, "later_t"), class = "zuffi_declare_error")
  expect_identical(ffi_sizeof(lib, "fx_pt"), sizes)
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
})

test_that("an enum or unsupported type declared again is accepted or refused as the compiler does", {
  # #42. Each pair is a declaration, and the same name declared again in
  # a second ffi_cdef(). Oracle: the compiler, given both in one unit;
  # after a refusal the table is as it was (the verbose print, which holds
  # every layout, value and reason).
  pairs <- list(
    # an enum through its tag: the same type
    c("enum zr1 { ZR1A }; typedef enum zr1 zr1_t;", "typedef enum zr1 zr1_t;"),
    # another tagged enum
    c("enum zr2 { ZR2A }; enum zr3 { ZR3A }; typedef enum zr2 zr2_t;", "typedef enum zr3 zr2_t;"),
    # anonymous enums with other enumerators, or other values
    c("typedef enum { ZR4A, ZR4B } zr4_t;", "typedef enum { ZR4A, ZR4C } zr4_t;"),
    c("typedef enum { ZR5A = 1 } zr5_t;", "typedef enum { ZR5A = 2 } zr5_t;"),
    # unsupported types (D12), each compared by what makes it unsupported
    c("typedef int zr6 __attribute__((vector_size(16)));", "typedef int zr6 __attribute__((vector_size(16)));"),
    c("typedef int zr7 __attribute__((vector_size(16)));", "typedef int zr7 __attribute__((vector_size(32)));"),
    c("typedef int zr8 __attribute__((mode(DI)));", "typedef int zr8 __attribute__((mode(DI)));"),
    c("typedef int zr9 __attribute__((mode(DI)));", "typedef int zr9 __attribute__((mode(SI)));"),
    c("typedef __builtin_va_list zr10;", "typedef __builtin_va_list zr10;"),
    c("typedef __builtin_va_list zr15;", "typedef _Float16 zr15;"),
    c("typedef _Complex double zr11;", "typedef _Complex double zr11;"),
    c("typedef _Complex double zr12;", "typedef _Complex float zr12;"),
    c("typedef _Atomic double zr13;", "typedef _Complex double zr13;"),
    c("typedef _Atomic int zr14;", "typedef _Atomic int zr14;")
  )
  skip_if_no_cc()
  for (p in pairs) {
    lib <- fixture_lib()
    ffi_cdef(lib, p[[1]])
    before <- cdef_print(lib, verbose = TRUE)
    c_accepts <- cc_run(p, run = FALSE)
    if (c_accepts) {
      expect_error(ffi_cdef(lib, p[[2]]), NA, info = p[[2]])
    } else {
      expect_error(ffi_cdef(lib, p[[2]]), "already", class = "zuffi_declare_error", info = p[[2]])
    }
    expect_identical(cdef_print(lib, verbose = TRUE), before, info = p[[2]])
  }
  # A refused one binds none of its enumerators
  lib <- fixture_lib()
  ffi_cdef(lib, pairs[[3]][[1]])
  expect_error(ffi_cdef(lib, pairs[[3]][[2]]), class = "zuffi_declare_error")
  expect_false(exists("ZR4C", envir = lib, inherits = FALSE))
  expect_identical(lib$ZR4B, 1L)
})

test_that("an anonymous enum declared again with the same enumerators is the same type", {
  # #42. One unit of C refuses this (each enumerator is defined twice);
  # zuffi takes it, as a header read twice declares it (design §4.2, "an
  # enumerator may be repeated with the same value"), and the two are
  # the same type, as C11 6.2.7 makes them compatible across units. The
  # table does not change.
  lib <- fixture_lib()
  text <- "typedef enum { ZS_A, ZS_B = 5 } zs_t;"
  ffi_cdef(lib, text)
  before <- cdef_print(lib, verbose = TRUE)
  ffi_cdef(lib, text)
  expect_identical(cdef_print(lib, verbose = TRUE), before)
  expect_identical(lib$ZS_B, 5L)
  # within one text too
  again <- fixture_lib()
  ffi_cdef(again, c(text, text))
  expect_identical(cdef_print(again, verbose = TRUE), before)
  # and with no typedef: a list of constants, kept once
  bare <- "enum { ZS_C, ZS_D = 9 };"
  ffi_cdef(again, bare)
  before <- cdef_print(again, verbose = TRUE)
  ffi_cdef(again, bare)
  expect_identical(cdef_print(again, verbose = TRUE), before)
  expect_identical(lib$ZS_B, 5L)
  expect_identical(again$ZS_D, 9L)
})

test_that("bytes that are not C text are refused", {
  lib <- fixture_lib()
  expect_error(ffi_cdef(lib, "int x; @"), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "int \u00e9;"), class = "zuffi_declare_error")
  # in a string constant, any UTF-8 is text
  ffi_cdef(lib, "#define S \"\u00e9\"")
  expect_identical(lib$S, "\u00e9")
  expect_error(ffi_cdef(lib, "#define S2 \"unterminated"), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "/* unterminated"), class = "zuffi_declare_error")
})

test_that("a type table restored from a saved session says so", {
  lib <- typed_fixture()
  restored <- unserialize(serialize(lib, NULL))
  # the parser's table is native memory, which a saved session cannot hold
  expect_error(ffi_cdef(restored, "int fx_live(void);"), class = "zuffi_closed_error")
  expect_error(ffi_sizeof(restored, "struct fx_never_seen"), class = "zuffi_closed_error")
  # the live handle is untouched
  expect_identical(ffi_sizeof(lib, "fx_pt"), 8)
})
