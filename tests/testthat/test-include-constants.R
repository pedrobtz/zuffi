# Constants from headers (design §4.3): ffi_include() expands each
# object-like macro the header and its includes define and binds those the
# parser evaluates. Oracle: the compiler, printing each bound constant as C
# typed it, and refusing as a constant initializer each one zuffi skipped.

test_that("every constant bound from a header is the value the compiler prints", {
  skip_on_cran()
  skip_if_no_cc()
  heads <- constant_headers()
  for (h in heads) {
    lib <- include_lib()
    ffi_include(h$header, lib, include = h$include)
    pp <- preprocess(h$header, normalizePath(h$include, winslash = "/"), character(), "auto")
    cons <- ffi_constants(lib)
    skipped <- cons$name[is.na(cons$kind)]
    bound <- setdiff(pp$constants$name, c(skipped, ffi_functions(lib)$name))
    expect_gt(length(bound), 5)
    cc <- compiler_constants(bound, include_prelude(h$header), h$include)
    expect_setequal(cc$name, bound)
    for (k in seq_len(nrow(cc))) {
      expect_constant(lib, cc$name[[k]], cc$kind[[k]], cc$value[[k]], h$header, cc$exact[[k]])
    }
  }
})

test_that("no constant the compiler can evaluate is skipped", {
  skip_on_cran()
  skip_if_no_cc()
  # one compile per skipped macro: the compiler's question, not the
  # garbage collector's, so not under gctorture, valgrind or the sanitizers
  skip_if(heavy(FALSE, TRUE), "one compiler run per skipped macro, under instrumentation")
  heads <- constant_headers()
  for (h in heads) {
    lib <- include_lib()
    ffi_include(h$header, lib, include = h$include)
    cons <- ffi_constants(lib)
    skipped <- cons[is.na(cons$kind), ]
    expect_true(all(nzchar(skipped$reason)))
    # a long double one is skipped by decision (#44), and is long double
    # to the compiler too
    ld <- skipped$reason == "`long double` is not supported in v0.1.0"
    for (n in skipped$name[ld]) {
      expect_true(cc_run(c(include_prelude(h$header), sprintf("_Static_assert(_Generic((%s), long double: 1, default: 0), \"long double\");", n)), h$include, run = FALSE), info = n)
    }
    skipped <- skipped[!ld, ]
    # Oracle: the compiler, which accepts a macro as the initializer of a
    # static double only if it is an arithmetic constant expression
    accepted <- vapply(skipped$name, function(n) {
      cc_run(c(include_prelude(h$header), sprintf("static const double zuffi_k = (%s);", n)), h$include, run = FALSE)
    }, NA)
    expect_identical(skipped$name[accepted], character(), info = h$header)
  }
})

test_that("the probe's choices on the fixture header are the expected ones", {
  skip_on_cran()
  skip_if_no_cc()
  lib <- include_lib()
  ffi_include("constants.h", lib, include = header_path())
  cons <- ffi_constants(lib)
  sk <- cons[is.na(cons$kind), ]
  # not constants: a type, nothing, a call, a division by zero, a pointer
  expect_true(all(c("ZC_TYPE", "ZC_EMPTY", "ZC_CALL", "ZC_DIV0", "ZC_PTR") %in% sk$name))
  # #undef'd, never defined, or defined to itself: not probed at all
  expect_false(any(c("ZC_UNDEFD", "ZC_INACTIVE", "ZC_SELF", "ZC_TWICE") %in% c(sk$name, ls(lib))))
  # through a function-like macro, and from an included file
  expect_identical(lib$ZC_VIA_FN, 42L)
  expect_identical(lib$ZC_INNER_REF, 42L)
  expect_identical(lib$ZC_DEFINED_HERE_ONLY, -1L)
  # exactness (D5): readable only where R holds the value exactly
  expect_error(lib$ZC_BIG, class = "zuffi_range_error")
  expect_error(lib$ZC_NUL, class = "zuffi_encoding_error")
  expect_identical(lib$ZC_UTF8, "caf\u00e9")
  # a function's name is not taken by a macro of the same name
  expect_true(is.function(lib$zc_fn))
  # an expansion the preprocessor refuses (a paste that makes no token) is
  # skipped with its reason, and the macros after it are still probed
  expect_identical(sk$reason[sk$name == "ZC_PASTE_BAD"], "the preprocessor refused its expansion")
  expect_identical(lib$ZC_AFTER_PASTE, 5L)
})

test_that("an expansion the preprocessor breaks across lines is read whole", {
  # gcc marks where a token from a system header's macro starts (PR 60723)
  # by breaking the line with a marker; zuffi asks for -P, and still joins
  # what continues a probe line. Oracle: the expansion as written.
  cc <- list(name = "cc", command = "cc", program = "cc", args = character())
  local_mocked_bindings(run_cc = function(cc, unit, include, flags, header, fail = FALSE) {
    list(lines = c(
      "int zc_decl;",
      "zuffi_probe_(\"ZJ_INT\")",
      "# 120 \"/usr/include/limits.h\" 3 4",
      " 2147483647",
      "# 20 \"unit.c\"",
      "zuffi_probe_(\"ZJ_STR\") \"11\"",
      "# 5 \"/mingw/include/_mingw_mac.h\" 3",
      " \".\" \"0\"",
      "",
      "zuffi_probe_(\"ZJ_LAST\") (1 +",
      " 2)"
    ), unit = "unit.c")
  })
  got <- probe_macros(cc, "#include <x.h>", c("ZJ_INT", "ZJ_STR", "ZJ_LAST"), character(), "x.h")
  expect_identical(got$name, c("ZJ_INT", "ZJ_STR", "ZJ_LAST"))
  expect_identical(got$value, c("2147483647", "\"11\" \".\" \"0\"", "(1 + 2)"))
  expect_identical(got$refused, character())
})

test_that("the probe lines a refused expansion is at are read from either compiler", {
  # Oracle: the diagnostics as gcc 15 and clang 17 print them for
  # constants.h's ZC_PASTE_BAD (gcc names the header's line in the error,
  # and the unit's in a note), with a warning's lines not taken
  gcc <- c(
    "C:/Temp/zuffi-include1/unit.c:1:10: warning: something harmless",
    "C:/Temp/zuffi-include1/unit.c:7:1: note: in expansion of macro 'NOT_THIS'",
    "In file included from C:/Temp/zuffi-include1/unit.c:1:",
    "/h/constants.h:48:30: error: pasting \"/\" and \"/\" does not give a valid preprocessing token",
    "   48 | #define ZC_PASTE_BAD ZC_GLUE(/, /)",
    "/h/constants.h:47:24: note: in definition of macro 'ZC_GLUE'",
    "C:/Temp/zuffi-include1/unit.c:250:1: note: in expansion of macro 'ZC_PASTE_BAD'",
    "C:\\Temp\\zuffi-include1\\unit.c:260:31: error: pasting \"/\" and \"/\" does not give a valid preprocessing token"
  )
  expect_identical(error_lines(gcc, "unit.c"), c(250L, 260L))
  clang <- c(
    "/var/T/zuffi-include2/unit.c:248:30: error: pasting formed '//', an invalid preprocessing token",
    "  248 | zuffi_probe_(\"ZC_PASTE_BAD\") ZC_PASTE_BAD",
    "/h/constants.h:48:22: note: expanded from macro 'ZC_PASTE_BAD'",
    "1 error generated."
  )
  expect_identical(error_lines(clang, "unit.c"), 248L)
})
