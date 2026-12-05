# Every scalar row of design §6, both directions. Each fixture function is
# called twice: through libffi in the fixture library, and directly by the
# leg's compiler in zuffi's own object (src/zuffi_test.c), with values
# given as text. The two must agree.

test_that("zuffi's type table matches the leg's compiler", {
  # Oracle: sizeof and signedness from the build-time layout table. A
  # wrong mapping (long as 64 bits on Windows, char's signedness on Linux
  # aarch64) shows here before any call.
  layout <- as.data.frame(.Call(zuffi_test_layout), stringsAsFactors = FALSE)
  types <- c_types()
  # the table's rows for scalars and pointers; test-layout.R has the structs
  layout <- layout[!grepl("^(fx_|FX_|struct |union |enum )", layout$name), ]
  i <- match(layout$name, types$name)
  expect_false(anyNA(i))
  expect_identical(types$size[i], layout$size, info = paste(layout$name, collapse = " "))
  expect_identical(types$align[i], layout$align, info = paste(layout$name, collapse = " "))
  ints <- !layout$name %in% c("float", "double", "long double", "const char *", "void *")
  expect_identical(types$signed[i][ints], layout$signed[ints])
})

test_that("every integer type crosses both ways as the compiler passes it", {
  skip_if_no_target()
  withr::local_seed(20261202)
  lib <- fixture_lib()
  for (k in seq_len(nrow(types <- fixture_int_types()))) {
    t <- types[k, ]
    kind <- type_kind(t$type)
    fx_declare(lib, paste0("fx_", t$id, "_xor"), t$type, c(a = t$type, b = t$type))
    f <- get(paste0("fx_", t$id, "_xor"), envir = lib)
    v <- xor_values(int_limits(t$size, t$signed), t$size, t$signed, kind)
    for (a in v) {
      b <- if (kind == "wide") "0" else sample(v, 1)
      want <- oracle_xor(t$id, a, b)
      if (kind == "int" && want == "-2147483648") {
        # INT_MIN is NA in R: refused (test-exact.R)
        expect_error(f(as_r(a, kind), as_r(b, kind)), class = "zuffi_range_error")
        next
      }
      got <- f(as_r(a, kind), as_r(b, kind))
      expect_identical(typeof(got), if (kind == "int") "integer" else "double")
      expect_identical(dec(got), want, info = paste(t$type, a, b))
    }
  }
})

test_that("64-bit and long types cross whole as zuint values", {
  skip_if_no_target()
  skip_if_not_installed("zuint")
  withr::local_seed(20261203)
  lib <- fixture_lib(int64 = "zuint")
  for (k in seq_len(nrow(types <- fixture_int_types()))) {
    t <- types[k, ]
    if (type_kind(t$type) != "wide") next
    fx_declare(lib, paste0("fx_", t$id, "_xor"), t$type, c(t$type, t$type))
    f <- get(paste0("fx_", t$id, "_xor"), envir = lib)
    lim <- int_limits(t$size, t$signed)
    mk <- if (t$signed) zuint::int64 else zuint::uint64
    # zuint's NA is INT64_MIN and UINT64_MAX, so the extremes are taken one
    # inside; test-exact.R covers the extremes themselves.
    lo <- if (t$signed && t$size == 8) "-9223372036854775807" else lim$min
    hi <- if (!t$signed && t$size == 8) "18446744073709551614" else lim$max
    vals <- c(lo, hi, "0", "1", "4294967295", "9007199254740993")
    vals <- vals[vapply(vals, function(x) {
      as.numeric(x) >= as.numeric(lo) && as.numeric(x) <= as.numeric(hi)
    }, logical(1))]
    for (a in vals) {
      for (b in c("0", hi)) {
        want <- oracle_xor(t$id, a, b)
        # a result equal to zuint's NA is test-exact.R's
        if (want %in% c("-9223372036854775808", "18446744073709551615")) next
        got <- f(mk(a), mk(b))
        expect_true(inherits(got, if (t$signed) "zu_int64" else "zu_uint64"))
        expect_identical(as.character(got), want, info = paste(t$type, a, b))
      }
    }
  }
})

test_that("float and double cross both ways as the compiler passes them", {
  skip_if_no_target()
  withr::local_seed(20261204)
  lib <- fixture_lib()
  fx_declare(lib, "fx_double_mix", "double", c(a = "double", b = "double"))
  fx_declare(lib, "fx_float_mix", "float", c(a = "float", b = "float"))
  special <- c(0, -0, 1, -1, 0.1, 1e-300, 1e300, .Machine$double.xmax,
    .Machine$double.xmin, Inf, -Inf, NaN, 3.4028234663852886e38, 1.401298464324817e-45)
  vals <- c(special, stats::rnorm(20) * 10^stats::runif(20, -30, 30))
  for (a in vals) {
    b <- sample(vals, 1)
    expect_identical(lib$fx_double_mix(a, b), .Call(zuffi_test_mix, FALSE, a, b),
      info = sprintf("%a %a", a, b))
    in_float <- function(x) !is.finite(x) || abs(x) <= 3.4028234663852886e38
    if (in_float(a) && in_float(b)) {
      expect_identical(lib$fx_float_mix(a, b), .Call(zuffi_test_mix, TRUE, a, b),
        info = sprintf("%a %a", a, b))
    }
  }
  # NA_real_ reaches C as the NaN it is (D5): the compiler's call agrees.
  expect_identical(lib$fx_double_mix(NA_real_, 1), .Call(zuffi_test_mix, FALSE, NA_real_, 1))
})

test_that("bool crosses both ways as logical", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_bool_xor", "bool", c(a = "bool", b = "bool"))
  for (a in c(TRUE, FALSE)) {
    for (b in c(TRUE, FALSE)) {
      got <- lib$fx_bool_xor(a, b)
      expect_identical(got, as.logical(.Call(zuffi_test_bool_xor, as.character(a), as.character(b))))
    }
  }
  # one argument, so that a flip of every argument shows
  fx_declare(lib, "fx_bool_not", "bool", c(a = "bool"))
  for (a in c(TRUE, FALSE)) {
    expect_identical(lib$fx_bool_not(a), as.logical(.Call(zuffi_test_bool_not, as.character(a))))
  }
})

test_that("const char * arguments reach C as their UTF-8 bytes", {
  skip_if_no_target()
  # Oracle: the fixture's hash of the bytes the compiler's direct call
  # sees, given the UTF-8 bytes of the string as a raw vector.
  lib <- fixture_lib()
  fx_declare(lib, "fx_hash", "uint32_t", c(s = "const char *"))
  utf8 <- "h\u00e9llo \u20ac \U0001d11e"
  latin1 <- iconv("caf\u00e9", "UTF-8", "latin1")
  expect_identical(Encoding(latin1), "latin1")
  for (s in list("", "zuffi", utf8, latin1, enc2native("plain"))) {
    bytes <- charToRaw(enc2utf8(s))
    expect_identical(dec(lib$fx_hash(s)), .Call(zuffi_test_hash, bytes), info = s)
  }
})

test_that("const char * results arrive as UTF-8 strings, or NULL", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_string", "const char *", c(which = "int"))
  for (i in 0:2) {
    bytes <- .Call(zuffi_test_string, i)
    want <- rawToChar(bytes)
    Encoding(want) <- "UTF-8"
    got <- lib$fx_string(i)
    expect_identical(got, want)
    expect_identical(charToRaw(got), bytes)
    if (!all(bytes < 0x80)) expect_identical(Encoding(got), "UTF-8")
  }
  # NULL pointers, from an index past the table and from its NULL entry
  expect_null(.Call(zuffi_test_string, 5L))
  expect_null(lib$fx_string(5L))
  expect_null(lib$fx_string(99L))
})

test_that("__int128 crosses both ways as zuint, or is refused on Windows", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_int128_xor", "__int128", c("__int128", "__int128"))
  fx_declare(lib, "fx_uint128_xor", "unsigned __int128", c("unsigned __int128", "unsigned __int128"))
  if (.Platform$OS.type == "windows") {
    # libffi has no 128-bit type for X86_WIN64 (spike question 7; §6).
    expect_error(lib$fx_int128_xor(1, 2), class = "zuffi_unsupported_error")
    return(invisible())
  }
  skip_if_not_installed("zuint")
  # 128-bit values built from their words, so the oracle needs no zuint
  # arithmetic: hex text of (high, low), little-endian doubles.
  word <- function(hex) readBin(rev(as.raw(strtoi(substring(hex, seq(1, 15, 2), seq(2, 16, 2)), 16L))), "double")
  hexw <- function(d) paste(rev(as.character(writeBin(d, raw()))), collapse = "")
  mk <- function(hex, type) {
    zuint::zu_from_storage(complex(real = word(substr(hex, 17, 32)), imaginary = word(substr(hex, 1, 16))), type)
  }
  unhex <- function(z) {
    p <- zuint::zu_storage(z)
    paste0(hexw(Im(p)), hexw(Re(p)))
  }
  withr::local_seed(20261205)
  rand <- replicate(6, paste(sprintf("%02x", sample(0:255, 16, TRUE)), collapse = ""))
  vals <- c(
    "00000000000000000000000000000000", "00000000000000000000000000000001",
    "7fffffffffffffffffffffffffffffff", "80000000000000000000000000000001",
    "ffffffffffffffffffffffffffffffff", "0000000000000001ffffffffffffffff",
    # negative values whose low word is zero: the carry between the words
    "ffffffffffffffff0000000000000000", "fedcba98765432100000000000000000",
    rand
  )
  for (a in vals) {
    b <- sample(vals, 1)
    # Values whose result is zuint's NA are left to test-exact.R.
    want_s <- .Call(zuffi_test_xor128, TRUE, a, b)
    if (want_s != "80000000000000000000000000000000" &&
      a != "80000000000000000000000000000000" && b != "80000000000000000000000000000000") {
      expect_identical(unhex(lib$fx_int128_xor(mk(a, "int128"), mk(b, "int128"))), want_s, info = paste(a, b))
    }
    want_u <- .Call(zuffi_test_xor128, FALSE, a, b)
    if (want_u != strrep("f", 32) && a != strrep("f", 32) && b != strrep("f", 32)) {
      expect_identical(unhex(lib$fx_uint128_xor(mk(a, "uint128"), mk(b, "uint128"))), want_u, info = paste(a, b))
    }
  }
})

test_that("void results are invisible NULL and the call happens", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_remember", "void", c(x = "int"))
  fx_declare(lib, "fx_remembered", "int")
  expect_invisible(lib$fx_remember(1234L))
  expect_null(lib$fx_remember(1234L))
  expect_identical(lib$fx_remembered(), 1234L)
})

test_that("functions zuffi cannot call are declared and refused at the call (D12)", {
  lib <- fixture_lib()
  fx_declare(lib, "fx_twice", "long double", c(x = "double"))
  expect_refused(lib, lib$fx_twice(1), "unsupported")
  fx_declare(lib, "fx_no_such_function", "int")
  expect_refused(lib, lib$fx_no_such_function(), "symbol")
  expect_error(fx_declare(lib, "fx_twice", "double", c("pt")), class = "zuffi_declare_error")
  # a struct never declared has no layout: declared, and refused at the call
  fx_declare(lib, "fx_twice", "double", c("struct pt"))
  expect_refused(lib, lib$fx_twice(list()), "unsupported")
  # a `void` parameter with a name is not C; the declaration before stands
  expect_error(fx_declare(lib, "fx_twice", "double", "void"), class = "zuffi_declare_error")
  expect_refused(lib, lib$fx_twice(list()), "unsupported")
})

test_that("the call path gives the same results in a hostile session", {
  skip_if_no_target()
  # Conversions happen in C, so no R formatting option can reach them.
  lib <- fixture_lib()
  fx_declare(lib, "fx_int64_t_xor", "int64_t", c("int64_t", "int64_t"))
  fx_declare(lib, "fx_double_mix", "double", c("double", "double"))
  plain <- list(lib$fx_int64_t_xor(123456789012345, 0), lib$fx_double_mix(0.1, 1234567.891))
  fx_declare(lib, "fx_hash", "uint32_t", c(s = "const char *"))
  s <- "h\u00e9llo \u20ac"
  plain <- c(plain, lib$fx_hash(s))
  withr::local_options(OutDec = ",", scipen = -5, digits = 3)
  withr::local_locale(c(LC_CTYPE = "C"))
  hostile <- list(
    lib$fx_int64_t_xor(123456789012345, 0), lib$fx_double_mix(0.1, 1234567.891),
    lib$fx_hash(s)
  )
  expect_identical(hostile, plain)
})
