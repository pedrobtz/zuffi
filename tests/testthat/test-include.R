# Headers (design §4.3, roadmap Stage 8): ffi_include() preprocesses with
# the system compiler and reads the result with the ffi_cdef() parser. The
# oracle for layouts is the same compiler, compiling a program that includes
# the same header (helper-include.R). The c2mir route waits for a zumir
# release that offers it (roadmap, After 0.1.0), so its half of these tests
# (c2mir's type table against cc's, the packed check) is not here yet.

test_that("the three headers lay out as the compiler lays them out", {
  skip_on_cran()
  skip_if_no_cc()
  for (h in fixture_headers()) {
    lib <- include_lib()
    ffi_include(h$header, lib, include = h$include)
    n <- expect_layouts_match(lib, h$header, h$include)
    expect_gt(n, 5)
  }
})

test_that("a header's functions, types and constants are bound", {
  skip_if_no_target()
  skip_on_cran()
  skip_if_no_cc()
  lib <- include_lib()
  ffi_include("zstd.h", lib, include = header_path("zstd"))
  fns <- ffi_functions(lib)
  # Oracle: zstd.h itself, read line by line for its ZSTDLIB_API functions
  # outside the ZSTD_STATIC_LINKING_ONLY section
  src <- readLines(header_path("zstd", "zstd.h"))
  static <- grep("^#define ZSTD_H_ZSTD_STATIC_LINKING_ONLY", src)
  api <- regmatches(src[seq_len(static)], regexpr("(?<=ZSTDLIB_API )[^(]*\\b(ZSTD_[A-Za-z0-9_]+)(?=\\()", src[seq_len(static)], perl = TRUE))
  api <- unique(sub("^.*\\b(ZSTD_[A-Za-z0-9_]+)$", "\\1", api))
  expect_gt(length(api), 50)
  expect_setequal(intersect(fns$name, api), api)
  # the fixture library exports none of them: listed, not callable (D12)
  expect_false(any(fns$callable[fns$name %in% api]))
  expect_match(fns$reason[fns$name == "ZSTD_compress"], "no symbol")
  expect_identical(ffi_sizeof(lib, "ZSTD_inBuffer"), 3 * as.double(.Machine$sizeof.pointer))
  expect_identical(lib$ZSTD_CLEVEL_DEFAULT, 3L)
  # constants that are expressions of other macros, expanded by the probe
  m <- regmatches(src, regexec("^#define ZSTD_VERSION_(MAJOR|MINOR|RELEASE) +([0-9]+)", src))
  ver <- as.integer(vapply(m[lengths(m) > 0], `[`, "", 3L))
  expect_length(ver, 3L)
  expect_identical(lib$ZSTD_VERSION_NUMBER, ver[[1]] * 10000L + ver[[2]] * 100L + ver[[3]])
  # enums, with their enumerators as constants
  expect_identical(lib$ZSTD_e_end, 2L)
  expect_identical(ffi_sizeof(lib, "ZSTD_EndDirective"), 4)
})

test_that("defines reach the preprocessor before the header", {
  skip_on_cran()
  skip_if_no_cc()
  lib <- include_lib()
  ffi_include("zstd.h", lib, include = header_path("zstd"), defines = c(ZSTD_STATIC_LINKING_ONLY = ""))
  # Oracle: zstd.h declares these only under ZSTD_STATIC_LINKING_ONLY
  expect_true(all(c("ZSTD_Sequence", "ZSTD_compressionParameters") %in% ls(lib_types(lib)$structs)))
  expect_true("ZSTD_estimateCCtxSize" %in% ffi_functions(lib)$name)
  without <- include_lib()
  ffi_include("zstd.h", without, include = header_path("zstd"))
  expect_false("ZSTD_estimateCCtxSize" %in% ffi_functions(without)$name)
  expect_false("ZSTD_compressionParameters" %in% ls(lib_types(without)$structs))
  # a value with spaces, quotes and a backslash arrives as given
  h <- withr::local_tempfile(fileext = ".h")
  writeLines(c("static const char zd_s[] = ZD_TEXT;", "#define ZD_COPY ZD_TEXT", "#define ZD_N (ZD_NUM + 1)"), h)
  odd <- "a \"quoted\" \\ value"
  ffi_include(h, lib, defines = c(ZD_TEXT = deparse(odd), ZD_NUM = "41"))
  expect_identical(lib$ZD_COPY, odd)
  expect_identical(lib$ZD_N, 42L)
})

test_that("packed, aligned and #pragma pack headers lay out as the compiler's", {
  skip_on_cran()
  skip_if_no_cc()
  for (f in c("pragma.h", "packed.h", "aligned.h")) {
    lib <- include_lib()
    ffi_include(f, lib, include = header_path("packed"))
    n <- expect_layouts_match(lib, f, header_path("packed"))
    expect_gt(n, 6)
  }
  # the attributes took effect: these are not their natural layouts
  lib <- include_lib()
  for (f in c("pragma.h", "packed.h", "aligned.h")) ffi_include(f, lib, include = header_path("packed"))
  expect_identical(ffi_sizeof(lib, "struct zp_pragma1"), 13)
  expect_identical(ffi_offsetof(lib, "struct zp_packed", "d"), 5)
  expect_identical(ffi_sizeof(lib, "zp_packed_t"), 9)
  expect_identical(ffi_sizeof(lib, "struct zp_aligned"), 32)
  expect_identical(ffi_offsetof(lib, "struct zp_aligned_member", "i"), 16)
  expect_identical(ffi_sizeof(lib, "zp_unwind_t"), 13 * as.double(.Machine$sizeof.pointer))
  expect_gt(ffi_sizeof(lib, "struct zp_natural"), ffi_sizeof(lib, "struct zp_pragma1"))
})

test_that("enums with a fixed underlying type lay out as the compiler's", {
  skip_on_cran()
  skip_if_no_cc()
  # gcc reads `enum e : type` from version 13, clang always
  skip_if_not(cc_run("#include \"fixed_enum.h\"", header_path(), run = FALSE), "the compiler has no fixed-type enums")
  lib <- include_lib()
  ffi_include("fixed_enum.h", lib, include = header_path())
  expect_gt(expect_layouts_match(lib, "fixed_enum.h", header_path()), 5)
  expect_identical(ffi_sizeof(lib, "ze_small"), 1)
})

test_that("ZSTD_compress with annotations round-trips through ZSTD_decompress", {
  skip_on_cran()
  skip_if_no_cc()
  lib <- zstd_lib()
  ffi_include("zstd.h", lib,
    include = header_path("zstd"),
    annotate = list(
      ZSTD_compress = list(dst = ffi_out(len = "dstCapacity"), src = ffi_in(len = "srcSize")),
      ZSTD_decompress = list(dst = ffi_out(len = "dstCapacity"), src = ffi_in(len = "compressedSize")),
      ZSTD_getFrameContentSize = list(src = ffi_in(len = "srcSize"))
    )
  )
  withr::local_seed(8)
  src <- as.raw(c(sample(0:255, 3000, replace = TRUE), rep(7L, 5000)))
  cap <- lib$ZSTD_compressBound(length(src))
  r <- lib$ZSTD_compress(src = src, dstCapacity = cap, compressionLevel = 3L)
  expect_identical(lib$ZSTD_isError(r$value), 0)
  expect_identical(length(r$dst), as.integer(cap))
  frame <- r$dst[seq_len(r$value)]
  # Oracle: the zstd frame format (RFC 8878): the magic number, and the
  # content size the frame header records
  expect_identical(frame[1:4], as.raw(c(0x28, 0xb5, 0x2f, 0xfd)))
  expect_identical(lib$ZSTD_getFrameContentSize(src = frame), as.double(length(src)))
  # Oracle: the round trip through the library's own decompressor
  d <- lib$ZSTD_decompress(src = frame, dstCapacity = length(src))
  expect_identical(d$value, as.double(length(src)))
  expect_identical(d$dst, src)
  # and a second implementation where R has one (memDecompress(), R >= 4.5)
  if (!inherits(try(memCompress(as.raw(1), "zstd"), silent = TRUE), "try-error")) {
    expect_identical(memDecompress(frame, "zstd"), src)
    other <- memCompress(src, "zstd")
    expect_identical(lib$ZSTD_decompress(src = other, dstCapacity = length(src))$dst, src)
  }
  # an error code is a size_t near 2^64, which a double does not hold
  # exactly: an error, not a rounded number (D5)
  expect_error(lib$ZSTD_compress(src = src, dstCapacity = 4, compressionLevel = 3L), class = "zuffi_range_error")
})

test_that("no preprocessor is an error that names what is missing", {
  local_mocked_bindings(cc_command = function() NULL)
  lib <- include_lib()
  h <- withr::local_tempfile(fileext = ".h")
  writeLines("int f(void);", h)
  err <- expect_error(ffi_include(h, lib), class = "zuffi_preprocess_error")
  if (.Platform$OS.type == "windows") {
    expect_match(conditionMessage(err), "Rtools")
  } else {
    # Oracle: design §4.3, "auto" names both preprocessors
    expect_match(conditionMessage(err), "zumir")
    expect_match(conditionMessage(err), "c2mir")
    expect_match(conditionMessage(err), "C compiler")
  }
  err <- expect_error(ffi_include(h, lib, preprocessor = "cc"), class = "zuffi_preprocess_error")
  expect_match(conditionMessage(err), if (.Platform$OS.type == "windows") "Rtools" else "C compiler")
  expect_identical(zuffi_info()$preprocessors, character())
  expect_identical(nrow(ffi_functions(lib)), 0L)
})

test_that("ffi_include() that fails to preprocess gives back the library it opened (#58)", {
  skip_if_loader_never_unloads()
  local_mocked_bindings(cc_command = function() NULL)
  dir <- withr::local_tempdir()
  path <- fixture_copy(dir, paste0("zipp", Sys.getpid()))
  h <- withr::local_tempfile(fileext = ".h")
  writeLines("int fx_sum3(int a, int b, int c);", h)
  expect_false(lib_mapped(path))
  expect_error(ffi_include(h, path), class = "zuffi_preprocess_error")
  # Oracle: the system loader's view
  expect_false(lib_mapped(path))
})

test_that("ffi_include() that fails to parse or declare gives back the library it opened (#58)", {
  skip_if_loader_never_unloads()
  skip_if_no_cc()
  dir <- withr::local_tempdir()
  path <- fixture_copy(dir, paste0("zipd", Sys.getpid()))
  h <- withr::local_tempfile(fileext = ".h")
  # the parser refuses the header
  writeLines("int fx_sum3(int a, int b, int c) oops;", h)
  expect_error(ffi_include(h, path), class = "zuffi_declare_error")
  # Oracle: the system loader's view
  expect_false(lib_mapped(path))
  # binding refuses an annotation for a function the header lacks
  writeLines("int fx_sum3(int a, int b, int c);", h)
  wrong <- list(fx_nope = list(p = ffi_in(len = "n")))
  expect_error(
    ffi_include(h, path, annotate = wrong),
    class = "zuffi_declare_error"
  )
  expect_false(lib_mapped(path))
  # a handle the caller gave stays the caller's, open, whatever fails
  lib <- ffi_dlopen(path, unload = TRUE)
  expect_error(
    ffi_include(h, lib, annotate = wrong),
    class = "zuffi_declare_error"
  )
  expect_true(.Call(zuffi_lib_is_open, attr(lib, "handle")))
  expect_true(lib_mapped(path))
  ffi_close(lib)
  expect_false(lib_mapped(path))
})

test_that("a missing header is an error that names it", {
  skip_if_no_cc()
  lib <- include_lib()
  h <- withr::local_tempfile(fileext = ".h")
  writeLines(c("#include <stddef.h>", "#include <zuffi_no_such_header.h>", "int f(void);"), h)
  err <- expect_error(ffi_include(h, lib), class = "zuffi_preprocess_error")
  expect_match(conditionMessage(err), "the header `zuffi_no_such_header.h` was not found", fixed = TRUE)
  # the header itself, by name, not found in `include`
  err <- expect_error(ffi_include("zuffi_absent.h", lib, include = header_path("zstd")), class = "zuffi_preprocess_error")
  expect_match(conditionMessage(err), "the header `zuffi_absent.h` was not found", fixed = TRUE)
  # an #error is the preprocessor's own message
  writeLines("#error zuffi stop here", h)
  expect_error(ffi_include(h, lib), "zuffi stop here", class = "zuffi_preprocess_error")
  expect_identical(nrow(ffi_functions(lib)), 0L)
})

test_that("a declaration the parser refuses is placed in its file and line", {
  skip_if_no_cc()
  lib <- include_lib()
  dir <- withr::local_tempdir()
  writeLines(c("/* one */", "/* two */", "int ok(void);", "int bad(int x) oops;"), file.path(dir, "inner.h"))
  writeLines(c("#include <stddef.h>", "#include \"inner.h\"", "int after(void);"), file.path(dir, "outer.h"))
  err <- expect_error(ffi_include(file.path(dir, "outer.h"), lib), class = "zuffi_declare_error")
  expect_match(conditionMessage(err), "inner.h, line 4, column", fixed = TRUE)
  # nothing was bound
  expect_false(exists("ok", envir = lib, inherits = FALSE))
  expect_identical(nrow(ffi_functions(lib)), 0L)
})

test_that("a header in a directory with spaces and non-ASCII in its name is read", {
  skip_if_no_cc()
  base <- withr::local_tempdir()
  name <- "with space"
  # non-ASCII where the locale can name the file; gcc on Windows opens
  # paths in the ANSI code page, so there the name stays ASCII
  if (.Platform$OS.type != "windows" && l10n_info()[["UTF-8"]]) name <- paste(name, "caf\u00e9")
  dir <- file.path(base, name)
  dir.create(dir)
  inc <- file.path(dir, "inc dir")
  dir.create(inc)
  writeLines(c("#define ZS_IN 7", "struct zs { char c; double d; };"), file.path(inc, "zs inner.h"))
  writeLines(c("#include \"zs inner.h\"", "#define ZS_TOP (ZS_IN * 6)"), file.path(dir, "top header.h"))
  lib <- include_lib()
  ffi_include(file.path(dir, "top header.h"), lib, include = inc)
  expect_identical(lib$ZS_TOP, 42L)
  expect_identical(ffi_offsetof(lib, "struct zs", "d"), 8)
  # and by name, found in `include`
  other <- include_lib()
  ffi_include("zs inner.h", other, include = inc)
  expect_identical(other$ZS_IN, 7L)
})

test_that("the preprocessor's output is cached until a file it read changes", {
  skip_if_no_cc()
  runs <- 0L
  real <- run_cc
  local_mocked_bindings(run_cc = function(...) {
    runs <<- runs + 1L
    real(...)
  })
  include_cache$clear()
  dir <- withr::local_tempdir()
  inner <- file.path(dir, "inner.h")
  writeLines("#define ZK_V 1", inner)
  writeLines(c("#include \"inner.h\"", "int zk(void);"), file.path(dir, "top.h"))
  top <- file.path(dir, "top.h")
  a <- include_lib()
  ffi_include(top, a)
  expect_identical(runs, 2L) # the declarations, then the probe
  b <- include_lib()
  ffi_include(top, b)
  expect_identical(runs, 2L)
  expect_identical(b$ZK_V, 1L)
  # other defines are another entry
  ffi_include(top, b, defines = c(ZK_X = "1"))
  expect_identical(runs, 4L)
  # an included file that changes (size and time) is read again
  writeLines("#define ZK_V 22", inner)
  Sys.setFileTime(inner, Sys.time() + 5)
  c <- include_lib()
  ffi_include(top, c)
  expect_identical(runs, 6L)
  expect_identical(c$ZK_V, 22L)
})

test_that("ffi_include() refuses arguments it cannot use", {
  lib <- include_lib()
  h <- withr::local_tempfile(fileext = ".h")
  writeLines("int f(void);", h)
  expect_error(ffi_include(NA_character_, lib), class = "zuffi_type_error")
  expect_error(ffi_include(c(h, h), lib), class = "zuffi_type_error")
  expect_error(ffi_include("", lib), class = "zuffi_type_error")
  expect_error(ffi_include(1, lib), class = "zuffi_type_error")
  expect_error(ffi_include(h, lib, include = NA_character_), class = "zuffi_type_error")
  expect_error(ffi_include(h, lib, include = 1), class = "zuffi_type_error")
  expect_error(ffi_include(h, lib, include = file.path(tempdir(), "zuffi-no-such-dir")), class = "zuffi_preprocess_error")
  expect_error(ffi_include(h, lib, defines = "1"), class = "zuffi_type_error")
  expect_error(ffi_include(h, lib, defines = c(A = NA_character_)), class = "zuffi_type_error")
  expect_error(ffi_include(h, lib, defines = c(`1A` = "1")), class = "zuffi_type_error")
  expect_error(ffi_include(h, lib, defines = c(A = "1", A = "2")), class = "zuffi_type_error")
  expect_error(ffi_include(h, lib, defines = c(A = 1)), class = "zuffi_type_error")
  expect_error(ffi_include(h, lib, defines = c(A = "1\n#define B 2")), class = "zuffi_type_error")
  expect_error(ffi_include(h, lib, annotate = list(1)), class = "zuffi_declare_error")
  expect_error(ffi_include(h, lib, preprocessor = "c2mir"), class = "zuffi_type_error")
  expect_error(ffi_include(h, lib, preprocessor = NA_character_), class = "zuffi_type_error")
  expect_error(ffi_include(h, "zuffi_no_such_library_x"), class = "zuffi_load_error")
  expect_error(ffi_include(h, list()), class = "zuffi_type_error")
  expect_error(ffi_include(h, NA_character_), class = "zuffi_type_error")
  expect_identical(nrow(ffi_functions(lib)), 0L)
})

test_that("an annotation for a function the header does not declare is refused", {
  skip_if_no_cc()
  lib <- include_lib()
  h <- withr::local_tempfile(fileext = ".h")
  writeLines(c("#define ZA 1", "int za(const char *p, int n);"), h)
  expect_error(
    ffi_include(h, lib, annotate = list(zb = list(p = ffi_in(len = "n")))),
    "`zb`",
    class = "zuffi_declare_error"
  )
  # and the handle is as it was: neither the function nor the constant
  expect_false(exists("za", envir = lib, inherits = FALSE))
  expect_false(exists("ZA", envir = lib, inherits = FALSE))
})

test_that("zuffi_info() lists the compiler as a preprocessor", {
  skip_if_no_cc()
  pp <- zuffi_info()$preprocessors
  expect_named(pp, "cc")
  # Oracle: R's own record of its compiler
  expect_identical(unname(pp), trimws(paste(system2(file.path(R.home("bin"), "R"), c("CMD", "config", "CC"), stdout = TRUE), collapse = " ")))
})

test_that("a header's string constants are its UTF-8 bytes in every locale (#75)", {
  skip_if_no_cc()
  rlib <- installed_lib()
  skip_if(is.null(rlib), "zuffi is not installed: run under R CMD check")
  dir <- withr::local_tempdir()
  h <- file.path(dir, "greet.h")
  # the header's bytes, written as bytes: "caf\u00e9" in UTF-8
  writeBin(c(charToRaw("#define GREETING \"caf"), as.raw(c(0xc3, 0xa9)), charToRaw("\"\n")), h)
  res <- run_child(rlib, c(
    "suppressPackageStartupMessages(library(zuffi))",
    "invisible(Sys.setlocale('LC_ALL', 'C'))",
    sprintf("lib <- ffi_dlopen(%s)", deparse1(fixture_path())),
    sprintf("ffi_include(%s, lib)", deparse1(h)),
    "cat('bytes:', as.character(charToRaw(lib$GREETING)), '\\n')",
    "cat('encoding:', Encoding(lib$GREETING), '\\n')"
  ))
  expect_identical(res$status, 0L, info = paste(res$output, collapse = "\n"))
  expect_true("bytes: 63 61 66 c3 a9 " %in% res$output, info = paste(res$output, collapse = "\n"))
  expect_true("encoding: UTF-8 " %in% res$output)
})

test_that("a non-ASCII define reaches the preprocessor as UTF-8 in every locale (#75)", {
  skip_if_no_cc()
  rlib <- installed_lib()
  skip_if(is.null(rlib), "zuffi is not installed: run under R CMD check")
  dir <- withr::local_tempdir()
  h <- file.path(dir, "said.h")
  writeLines("#define SAID WORD", h)
  word <- iconv("\"caf\u00e9\"", "UTF-8", "latin1")
  res <- run_child(rlib, c(
    "suppressPackageStartupMessages(library(zuffi))",
    "invisible(Sys.setlocale('LC_ALL', 'C'))",
    sprintf("word <- rawToChar(%s)", deparse1(charToRaw(word))),
    "Encoding(word) <- 'latin1'",
    sprintf("lib <- ffi_dlopen(%s)", deparse1(fixture_path())),
    sprintf("ffi_include(%s, lib, defines = c(WORD = word))", deparse1(h)),
    "cat('bytes:', as.character(charToRaw(lib$SAID)), '\\n')"
  ))
  expect_identical(res$status, 0L, info = paste(res$output, collapse = "\n"))
  expect_true("bytes: 63 61 66 c3 a9 " %in% res$output, info = paste(res$output, collapse = "\n"))
})

test_that("a header that is not UTF-8 is an encoding error in every locale (#75)", {
  skip_if_no_cc()
  dir <- withr::local_tempdir()
  h <- file.path(dir, "latin.h")
  # "caf\u00e9" in Latin-1: a byte that starts no UTF-8 sequence
  writeBin(c(charToRaw("#define G \"caf"), as.raw(0xe9), charToRaw("\"\nint f(void);\n")), h)
  for (locale in c(Sys.getlocale("LC_CTYPE"), "C")) {
    withr::local_locale(c(LC_CTYPE = locale))
    lib <- include_lib()
    expect_error(ffi_include(h, lib), class = "zuffi_encoding_error")
    expect_false("f" %in% ffi_functions(lib)$name)
  }
})

test_that("the cache sees a header that newly shadows one, and CPATH (#77)", {
  skip_if_no_cc()
  include_cache$clear()
  withr::local_envvar(CPATH = NA, C_INCLUDE_PATH = NA)
  d1 <- withr::local_tempdir()
  d2 <- withr::local_tempdir()
  writeLines("#define WHO 2", file.path(d2, "who.h"))
  a <- include_lib()
  ffi_include("who.h", a, include = c(d1, d2))
  expect_identical(a$WHO, 2L)
  # a header earlier on `include` now shadows it
  writeLines("#define WHO 1", file.path(d1, "who.h"))
  Sys.setFileTime(d1, Sys.time() + 5)
  b <- include_lib()
  ffi_include("who.h", b, include = c(d1, d2))
  expect_identical(b$WHO, 1L)

  # the compiler's search path from the environment
  d3 <- withr::local_tempdir()
  d4 <- withr::local_tempdir()
  writeLines("#define WHERE 3", file.path(d3, "where.h"))
  writeLines("#define WHERE 4", file.path(d4, "where.h"))
  for (var in c("CPATH", "C_INCLUDE_PATH")) {
    include_cache$clear()
    withr::local_envvar(setNames(d3, var))
    c3 <- include_lib()
    ffi_include("where.h", c3)
    expect_identical(c3$WHERE, 3L)
    withr::local_envvar(setNames(d4, var))
    c4 <- include_lib()
    ffi_include("where.h", c4)
    expect_identical(c4$WHERE, 4L)
    withr::local_envvar(setNames(NA, var))
  }
})
