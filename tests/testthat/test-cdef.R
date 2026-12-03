# ffi_cdef() (design §4.2): the fixture declared from the text its compiler
# built it from, the round trip of design §8, and how declarations bind.

test_that("the whole fixture is declared from its own header text", {
  lib <- typed_fixture()
  ffi_cdef(lib, fixture_header("zuffi_fixture_cdef.h"))
  fns <- ffi_functions(lib)
  # Oracle: the fixture's header, which this compiler checked against the
  # definitions (src/zuffi_test.c includes it after the fixture source)
  declared <- regmatches(
    fixture_header("zuffi_fixture_cdef.h"),
    gregexpr("[A-Za-z_][A-Za-z0-9_]*(?=\\()", fixture_header("zuffi_fixture_cdef.h"), perl = TRUE)
  )[[1]]
  expect_setequal(fns$name, grep("^fx_", declared, value = TRUE))
  expect_gt(nrow(fns), 70)
  # every one is callable but those design §6 does not pass by value, and
  # those the platform or zuint rules out
  expected <- c("fx_union_d", "fx_packed_i", "fx_misc_bool")
  if (.Platform$OS.type != "windows") expected <- c(expected, "fx_set_last_error")
  maybe <- c("fx_int128_xor", "fx_uint128_xor")
  not <- setdiff(fns$name[!fns$callable], maybe)
  expect_setequal(not, expected)
  expect_true(all(!is.na(fns$reason[!fns$callable])))
  expect_identical(lib$fx_pt_sum(list(x = 2L, y = 40L)), 2040L)
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
  expect_identical(lib$fx_format("%ld|%s", ffi_arg(7, "long"), ffi_arg("x", "const char *")), "7|x")
})

test_that("declarations printed from the table read back to the same table", {
  # Oracle: the round trip of design §8. The verbose print holds every
  # layout, value and reason, so equal prints are equal tables.
  lib <- typed_fixture()
  ffi_cdef(lib, fixture_header("zuffi_fixture_cdef.h"))
  text <- cdef_print(lib)
  again <- fixture_lib()
  ffi_cdef(again, text)
  expect_identical(cdef_print(again, verbose = TRUE), cdef_print(lib, verbose = TRUE))
  # and printing is a fixed point
  expect_identical(cdef_print(again), text)
  # every corpus file of the fuzz target, which seeds it
  corpus <- test_path("..", "..", "tools", "fuzz", "corpus")
  skip_if_not(dir.exists(corpus), "the fuzz corpus is not in the installed package")
  for (f in list.files(corpus, pattern = "\\.h$", full.names = TRUE)) {
    one <- fixture_lib()
    ok <- tryCatch(
      {
        ffi_cdef(one, readLines(f, warn = FALSE))
        TRUE
      },
      zuffi_declare_error = function(e) FALSE
    )
    if (!ok) next
    two <- fixture_lib()
    ffi_cdef(two, cdef_print(one))
    expect_identical(cdef_print(two, verbose = TRUE), cdef_print(one, verbose = TRUE), info = basename(f))
  }
})

test_that("a header read twice declares the same things", {
  lib <- typed_fixture()
  before <- cdef_print(lib, verbose = TRUE)
  declare_fixture_types(lib)
  expect_identical(cdef_print(lib, verbose = TRUE), before)
  # a type declared again differently is an error
  expect_error(ffi_cdef(lib, "struct fx_pt { int x; };"), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "typedef long fx_pt;"), class = "zuffi_declare_error")
  expect_identical(cdef_print(lib, verbose = TRUE), before)
})

test_that("a function or constant declared again replaces the earlier one", {
  lib <- fixture_lib()
  ffi_cdef(lib, "int fx_sum3(int a, int b, int c);\n#define K 1")
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
  ffi_cdef(lib, "double fx_twice(double x); int fx_sum3(int x, int y, int z);\n#define K 2")
  expect_identical(names(formals(lib$fx_sum3)), c("x", "y", "z"))
  expect_identical(lib$K, 2L)
  expect_identical(ffi_functions(lib)$name, c("fx_twice", "fx_sum3"))
})

test_that("constants bind as R holds them exactly", {
  lib <- fixture_lib()
  ffi_cdef(lib, c(
    "#define I 2147483647",
    "#define BIG 2147483648",
    "#define NEG (-2147483647 - 1)",
    "#define EXACT 9007199254740992",
    "#define INEXACT 9007199254740993",
    "#define D 0x1.8p1",
    "#define S \"caf\\xc3\\xa9\"",
    "#define BAD \"\\xff\"",
    "#define NUL \"a\\0b\"",
    "#define C 'A'",
    "enum { E1 = -1, E2 = 1u << 31 };",
    "#define T1 (1 ? 2 : 3)",
    "#define T2 (0 ? 1u : -1)",
    "#define T3 (2 > 1 ? 1.5 : 2)"
  ))
  # C's usual arithmetic conversions: -1 becomes unsigned int
  expect_identical(lib$T1, 2L)
  expect_identical(lib$T2, 4294967295)
  expect_identical(lib$T3, 1.5)
  expect_identical(lib$I, 2147483647L)
  expect_identical(lib$BIG, 2147483648)
  # INT_MIN is NA_integer_ in R, so it is a double
  expect_identical(lib$NEG, -2147483648)
  expect_identical(lib$EXACT, 2^53)
  expect_error(lib$INEXACT, class = "zuffi_range_error")
  expect_identical(lib$D, 3)
  expect_identical(lib$S, "caf\u00e9")
  expect_identical(Encoding(lib$S), "UTF-8")
  expect_error(lib$BAD, class = "zuffi_encoding_error")
  expect_error(lib$NUL, class = "zuffi_encoding_error")
  expect_identical(lib$C, 65L)
  expect_identical(lib$E1, -1L)
  expect_identical(lib$E2, 2^31)
  # the constants are in expressions too
  ffi_cdef(lib, "struct k { char a[I - 2147483640]; };")
  expect_identical(ffi_sizeof(lib, "struct k"), 7)
})

test_that("a function declared with () takes no arguments, as (void)", {
  lib <- fixture_lib()
  ffi_cdef(lib, "int fx_call_count();")
  expect_identical(formals(lib$fx_call_count), NULL)
  expect_type(lib$fx_call_count(), "integer")
})

test_that("an __asm__ label binds the declaration to that symbol", {
  lib <- fixture_lib()
  # the label is the symbol as the object file has it: Apple's tools put
  # an underscore before C names
  label <- if (os_name() == "macos") "_fx_sum3" else "fx_sum3"
  ffi_cdef(lib, sprintf("int my_sum(int a, int b, int c) __asm__(\"%s\");", label))
  expect_identical(lib$my_sum(1L, 2L, 3L), 6L)
  expect_false(exists("fx_sum3", envir = lib, inherits = FALSE))
})

test_that("errno and annotations reach the functions they name", {
  lib <- fixture_lib()
  ffi_cdef(lib, "int fx_set_errno(int value);", errno = TRUE)
  lib$fx_set_errno(7L)
  expect_identical(ffi_errno(), 7L)
  ffi_cdef(lib, "void fx_fill_int(int *out, int n);",
    annotate = list(fx_fill_int = list(out = ffi_out(len = "n")))
  )
  expect_identical(lib$fx_fill_int(3L)$out, c(0L, -6L, -10L))
  expect_error(
    ffi_cdef(lib, "int fx_live(void);", annotate = list(fx_nope = list())),
    class = "zuffi_declare_error"
  )
  expect_error(ffi_cdef(lib, "int fx_live(void);", annotate = list(list())), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "int fx_live(void);", annotate = list(fx_live = ffi_in())), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "int x;", errno = NA), class = "zuffi_type_error")
  expect_error(ffi_cdef(lib, NA_character_), class = "zuffi_type_error")
  expect_error(ffi_cdef(lib, character()), class = "zuffi_type_error")
  expect_error(ffi_cdef(list(), "int x;"), class = "zuffi_type_error")
})

test_that("user type text goes through the parser and is cached", {
  lib <- typed_fixture()
  expect_identical(user_type(lib, "fx_pt"), "struct fx_pt")
  expect_identical(user_type(lib, "const fx_pt *"), "const struct fx_pt *")
  expect_identical(user_type(lib, "fx_rgb[2]"), "fx_rgb[2]")
  expect_identical(user_type(lib, "short[2][3]"), "short[2][3]")
  expect_identical(user_type(lib, "int (*)(int)"), "void *")
  expect_identical(user_type(lib, "unsigned"), "unsigned int")
  expect_true(exists("fx_pt", envir = lib_types(lib)$cache))
  # a name unknown now may be declared later, so failures are not cached
  expect_error(ffi_sizeof(lib, "later_t"), class = "zuffi_declare_error")
  ffi_cdef(lib, "typedef short later_t;")
  expect_identical(ffi_sizeof(lib, "later_t"), 2)
  # a type name declares nothing
  expect_error(ffi_sizeof(lib, "struct { int x; }"), class = "zuffi_declare_error")
  expect_error(ffi_sizeof(lib, "int x"), class = "zuffi_declare_error")
})

test_that("a handle prints the functions it declares", {
  lib <- fixture_lib()
  ffi_cdef(lib, "int fx_live(void);\n#define K 3")
  out <- capture.output(print(lib))
  expect_match(out[[3]], "^1 function: fx_live$")
})
