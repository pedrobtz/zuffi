# ffi_constants() (design §4.3): one row per constant a handle knows, the
# enumerators and #define constants ffi_cdef() and ffi_include() bound and
# the macros ffi_include() probed and skipped, with each one's kind and,
# where reading it fails or it was skipped, the reason.

test_that("an empty handle has no constants, in the shape of a full one", {
  lib <- fixture_lib()
  got <- ffi_constants(lib)
  expect_identical(got, data.frame(
    name = character(), kind = character(), reason = character(),
    stringsAsFactors = FALSE
  ))
  # declarations without constants add none
  ffi_cdef(lib, "int fx_sum3(int a, int b, int c); struct s { int x; };")
  expect_identical(ffi_constants(lib), got)
})

test_that("only a handle is accepted", {
  lib <- fixture_lib()
  expect_error(ffi_constants(list()), class = "zuffi_type_error")
  expect_error(ffi_constants("m"), class = "zuffi_type_error")
  expect_error(ffi_constants(new.env()), class = "zuffi_type_error")
  expect_error(ffi_constants(attr(lib, "types")), class = "zuffi_type_error")
})

test_that("ffi_cdef()'s enumerators and #defines are listed as bound", {
  lib <- fixture_lib()
  ffi_cdef(lib, c(
    "#define I 7",
    "enum e { A, B = 5, C };",
    "#define NEG (-2147483647 - 1)",
    "#define D 0.5",
    "#define S \"caf\\xc3\\xa9\"",
    "#define BIG 9007199254740993",
    "#define NUL \"a\\0b\"",
    "int fx_sum3(int a, int b, int c);"
  ))
  got <- ffi_constants(lib)
  # within one set of declarations, the enumerators come first, as the
  # parser reports them, then the #defines in the order written
  expect_identical(got$name, c("A", "B", "C", "I", "NEG", "D", "S", "BIG", "NUL"))
  # kind is the constant's own: an integer constant that R holds as a
  # double (NEG is INT_MIN, NA_integer_ in R) is still an integer
  expect_identical(got$kind, c(rep("integer", 5), "double", "string", "integer", "string"))
  # Oracle: the bindings on the handle. reason is NA where the binding
  # reads, and is the error reading it raises where it does not
  for (k in seq_len(nrow(got))) {
    read <- tryCatch(get(got$name[[k]], envir = lib), zuffi_error = identity)
    if (inherits(read, "zuffi_error")) {
      expect_identical(got$reason[[k]], conditionMessage(read), info = got$name[[k]])
    } else {
      expect_identical(got$reason[[k]], NA_character_, info = got$name[[k]])
    }
  }
  expect_identical(is.na(got$reason), !got$name %in% c("BIG", "NUL"))
  expect_identical(lib$NEG, -2147483648)
  expect_identical(lib$S, "caf\u00e9")
})

test_that("a constant declared again replaces the earlier one, at the end", {
  lib <- fixture_lib()
  ffi_cdef(lib, "#define K 1\n#define L 2\n#define M \"m\"")
  ffi_cdef(lib, "#define K 0.25")
  got <- ffi_constants(lib)
  expect_identical(got$name, c("L", "M", "K"))
  expect_identical(got$kind, c("integer", "string", "double"))
  expect_identical(lib$K, 0.25)
  # a name declared later as a function is the function, not a constant
  ffi_cdef(lib, "int L(void);")
  expect_identical(ffi_constants(lib)$name, c("M", "K"))
})

test_that("every constant a header bound is the compiler's, of the compiler's kind", {
  skip_on_cran()
  skip_if_no_cc()
  for (h in constant_headers()) {
    lib <- include_lib()
    ffi_include(h$header, lib, include = h$include)
    got <- ffi_constants(lib)
    expect_false(anyDuplicated(got$name) > 0, info = h$header)
    bound <- got[!is.na(got$kind), ]
    skipped <- got[is.na(got$kind), ]
    # every macro probed is listed once, bound or skipped, but those that
    # stay a function
    pp <- preprocess(h$header, normalizePath(h$include, winslash = "/"), character(), "auto")
    expect_setequal(
      intersect(got$name, c(pp$constants$name, pp$refused)),
      setdiff(c(pp$constants$name, pp$refused), ffi_functions(lib)$name)
    )
    expect_gt(nrow(bound), 5)
    # Oracle: the compiler, which prints each bound name as a constant (so
    # enumerators too) with its C kind and value
    cc <- compiler_constants(bound$name, include_prelude(h$header), h$include)
    expect_identical(cc$name, bound$name)
    expect_identical(bound$kind, constant_kind(cc$kind), info = h$header)
    readable <- mapply(constant_readable, cc$kind, cc$value, cc$exact, USE.NAMES = FALSE)
    expect_identical(is.na(bound$reason), readable, info = h$header)
    for (k in seq_len(nrow(cc))) {
      expect_constant(lib, cc$name[[k]], cc$kind[[k]], cc$value[[k]], h$header, cc$exact[[k]])
    }
    expect_true(all(nzchar(skipped$reason)), info = h$header)
  }
})

test_that("the macros a header defines that are not constants are listed with why", {
  skip_on_cran()
  skip_if_no_cc()
  lib <- include_lib()
  ffi_include("constants.h", lib, include = header_path())
  got <- ffi_constants(lib)
  sk <- got[is.na(got$kind), ]
  why <- function(n) sk$reason[sk$name == n]
  # the enumerators of the header's own enum are constants
  expect_identical(got$kind[match(c("ZC_E1", "ZC_E2"), got$name)], c("integer", "integer"))
  # an expansion that is a name the parser cannot evaluate names it: a
  # type, a call, a function-like macro's bare name, a macro that refers
  # to itself inside an expression
  expect_match(why("ZC_TYPE"), "`unsigned`", fixed = TRUE)
  expect_match(why("ZC_CALL"), "`zc_fn`", fixed = TRUE)
  expect_match(why("ZC_FNLIKE"), "`ZC_TWICE`", fixed = TRUE)
  expect_match(why("ZC_LOOP"), "`ZC_LOOP`", fixed = TRUE)
  # an expression the parser refuses, and an expansion with nothing in it
  expect_match(why("ZC_DIV0"), "zero", fixed = TRUE)
  expect_match(why("ZC_PTR"), "cast", fixed = TRUE)
  expect_match(why("ZC_EMPTY"), "no value", fixed = TRUE)
  # one the preprocessor itself refuses
  expect_identical(why("ZC_PASTE_BAD"), "the preprocessor refused its expansion")
  # a macro defined to its own name (glibc's enumerators) is not probed,
  # nor one #undef'd; a macro with a function's name stays the function
  expect_false(any(c("ZC_SELF", "ZC_UNDEFD", "ZC_INACTIVE", "ZC_TWICE", "zc_fn") %in% got$name))
  # Oracle: the compiler refuses each skipped macro as a constant
  # initializer
  for (n in c("ZC_TYPE", "ZC_CALL", "ZC_FNLIKE", "ZC_LOOP", "ZC_DIV0", "ZC_PTR", "ZC_EMPTY")) {
    expect_false(cc_run(c(include_prelude("constants.h"), sprintf("static const double zuffi_k = (%s);", n)),
      header_path(),
      run = FALSE
    ), info = n)
  }
  # and none of them is bound on the handle
  expect_false(any(sk$name %in% ls(lib)))
})

test_that("a second header adds to what the first listed, and a later binding wins", {
  skip_on_cran()
  skip_if_no_cc()
  one <- local_header(c(
    "#define ZA_ONE 1",
    "#define ZA_LATER (za_not_yet)",
    "#define ZA_STAYS \"s\"",
    "#define ZA_TYPE int"
  ), "one.h")
  two <- local_header(c(
    "#define ZA_LATER 2.5",
    "#define ZA_STAYS za_now_not",
    "#define ZA_TYPE long",
    "#define ZA_NEW 3"
  ), "two.h")
  lib <- fixture_lib()
  ffi_include(one$header, lib, include = one$include)
  first <- ffi_constants(lib)
  expect_identical(first$name, c("ZA_ONE", "ZA_STAYS", "ZA_LATER", "ZA_TYPE"))
  expect_identical(first$kind, c("integer", "string", NA, NA))
  expect_match(first$reason[[3]], "`za_not_yet`", fixed = TRUE)
  ffi_include(two$header, lib, include = two$include)
  got <- ffi_constants(lib)
  # ZA_LATER is now bound; ZA_STAYS keeps its binding, which the handle
  # still reads; ZA_TYPE is skipped again, with the second header's reason
  expect_identical(got$name, c("ZA_ONE", "ZA_STAYS", "ZA_LATER", "ZA_NEW", "ZA_TYPE"))
  expect_identical(got$kind, c("integer", "string", "double", "integer", NA))
  expect_identical(lib$ZA_LATER, 2.5)
  expect_identical(lib$ZA_STAYS, "s")
  expect_match(got$reason[[5]], "`long`", fixed = TRUE)
  # ffi_cdef() binding a skipped name makes it a constant too
  ffi_cdef(lib, "#define ZA_TYPE 4")
  expect_identical(ffi_constants(lib)$kind[ffi_constants(lib)$name == "ZA_TYPE"], "integer")
})

test_that("a file the compiler includes before the unit is not the header's", {
  skip_on_cran()
  skip_if_no_cc()
  # glibc's gcc includes <stdc-predef.h> before every unit, from
  # `<command-line>`, as `-include` does on every compiler: the oracle is
  # the compiler's own output, of a header that includes another
  h <- local_header(c("#include \"zp_sub.h\"", "#define ZP_OWN 3"), "zp.h")
  writeLines("#define ZP_SUB 2", file.path(h$include, "zp_sub.h"))
  pre <- file.path(h$include, "zp_pre.h")
  writeLines("#define ZP_PRE 1", pre)
  cc <- cc_command()
  unit <- sprintf("#include \"%s\"", file.path(h$include, h$header))
  run <- run_cc(cc, unit, h$include, c("-E", "-dD", "-include", pre), h$header)
  expect_true(any(grepl("ZP_PRE", run$lines, fixed = TRUE)))
  got <- scan_output(run$lines, run$unit)
  expect_setequal(got$names, c("ZP_SUB", "ZP_OWN"))
})

test_that("ffi_include() lists only the header's macros, none of <stdc-predef.h>'s", {
  skip_on_cran()
  skip_if_no_cc()
  h <- local_header("#define ZP_ONLY 1", "only.h")
  lib <- fixture_lib()
  ffi_include(h$header, lib, include = h$include)
  # Oracle: the header's own text. On glibc this held only once the file
  # gcc includes implicitly was left out (__STDC_IEC_559__, _STDC_PREDEF_H)
  expect_identical(ffi_constants(lib)$name, "ZP_ONLY")
})
