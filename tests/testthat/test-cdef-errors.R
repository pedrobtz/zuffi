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
