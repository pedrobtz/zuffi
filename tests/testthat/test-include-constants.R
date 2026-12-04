# Constants from headers (design §4.3): ffi_include() expands each
# object-like macro the header and its includes define and binds those the
# parser evaluates. Oracle: the compiler, printing each bound constant as C
# typed it, and refusing as a constant initializer each one zuffi skipped.

test_that("every constant bound from a header is the value the compiler prints", {
  skip_on_cran()
  skip_if_no_cc()
  heads <- c(list(constants = list(header = "constants.h", include = header_path())), fixture_headers()[intersect(names(fixture_headers()), c("zstd", "sqlite"))])
  for (h in heads) {
    lib <- include_lib()
    ffi_include(h$header, lib, include = h$include)
    pp <- preprocess(h$header, normalizePath(h$include, winslash = "/"), character(), "auto")
    skipped <- lib_types(lib)$skipped$name
    bound <- setdiff(pp$constants$name, c(skipped, ffi_functions(lib)$name))
    expect_gt(length(bound), 5)
    cc <- compiler_constants(bound, include_prelude(h$header), h$include)
    expect_setequal(cc$name, bound)
    for (k in seq_len(nrow(cc))) {
      expect_constant(lib, cc$name[[k]], cc$kind[[k]], cc$value[[k]], h$header)
    }
  }
})

test_that("no constant the compiler can evaluate is skipped", {
  skip_on_cran()
  skip_if_no_cc()
  heads <- c(list(constants = list(header = "constants.h", include = header_path())), fixture_headers()[intersect(names(fixture_headers()), c("zstd", "sqlite"))])
  for (h in heads) {
    lib <- include_lib()
    ffi_include(h$header, lib, include = h$include)
    skipped <- lib_types(lib)$skipped
    expect_true(all(nzchar(skipped$reason)))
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
  sk <- lib_types(lib)$skipped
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
})
