# Exactness (design §6, D5, §8): every integer type at its limits, by every
# route R values take into it, both sides of 2^53, NA, and both int64
# settings. Each lossy input raises a classed zuffi_error and the library
# is never called; each lossy result raises one and returns nothing.

test_that("each integer type takes its limits and refuses one past them", {
  skip_if_no_target()
  lib <- fixture_lib()
  for (k in seq_len(nrow(types <- fixture_int_types()))) {
    t <- types[k, ]
    kind <- type_kind(t$type)
    name <- paste0("fx_", t$id, "_xor")
    fx_declare(lib, name, t$type, c(t$type, t$type))
    f <- get(name, envir = lib)
    lim <- int_limits(t$size, t$signed)
    lo <- as.numeric(lim$min)
    hi <- as.numeric(lim$max)
    zero <- if (kind == "int") 0L else 0
    info <- t$type
    if (kind == "int") {
      # R integers: INT_MIN is NA, so the int32 minimum cannot be given.
      if (lo >= -.Machine$integer.max) {
        expect_identical(f(as.integer(lo), 0L), as.integer(lo), info = info)
        expect_refused(lib, f(as.integer(lo - 1), 0L), "range")
      }
      expect_identical(f(as.integer(lo + 1), 0L), as.integer(lo + 1), info = info)
      expect_identical(f(as.integer(hi), 0L), as.integer(hi), info = info)
      if (hi < .Machine$integer.max) {
        expect_refused(lib, f(as.integer(hi + 1), 0L), "range")
      }
      expect_identical(f(as.integer(hi - 1), 0L), as.integer(hi - 1), info = info)
      # no other route in (§6: "integer in range")
      expect_refused(lib, f(1, 0L), "type")
      expect_refused(lib, f(TRUE, 0L), "type")
    } else if (t$size == 4) {
      # 32-bit wide types (unsigned int, uint32_t, long on Windows): every
      # limit is an exact double.
      for (x in c(lo, lo + 1, hi - 1, hi)) {
        expect_identical(f(x, 0), x, info = paste(info, x))
      }
      expect_refused(lib, f(lo - 1, 0), "range")
      expect_refused(lib, f(hi + 1, 0), "range")
      if (hi <= .Machine$integer.max) expect_identical(f(as.integer(hi), 0L), hi)
    } else {
      # 64-bit: the nearest doubles inside and outside the range.
      if (t$signed) {
        expect_identical(f(-2^63, 0), -2^63, info = info)
        expect_refused(lib, f(-2^63 - 2048, 0), "range")
        expect_identical(dec(f(2^63 - 1024, 0)), dec(2^63 - 1024), info = info)
        expect_refused(lib, f(2^63, 0), "range")
      } else {
        expect_identical(f(0, 0), 0, info = info)
        expect_refused(lib, f(-1, 0), "range")
        expect_refused(lib, f(-1L, 0), "range")
        expect_identical(dec(f(2^64 - 2048, 0)), dec(2^64 - 2048), info = info)
        expect_refused(lib, f(2^64, 0), "range")
      }
    }
    # NA, NaN, infinities, fractions, zero-length and longer vectors, and
    # values whose class says they are not numbers.
    expect_refused(lib, f(NA_integer_, zero), "type")
    expect_refused(lib, f(zero, NA_integer_), "type")
    expect_refused(lib, f(integer(), zero), "type")
    expect_refused(lib, f(c(zero, zero), zero), "type")
    expect_refused(lib, f(factor("a"), zero), "type")
    expect_refused(lib, f("1", zero), "type")
    if (kind == "wide") {
      expect_refused(lib, f(NA_real_, 0), "type")
      expect_refused(lib, f(NaN, 0), "type")
      expect_refused(lib, f(Inf, 0), "range")
      expect_refused(lib, f(-Inf, 0), "range")
      expect_refused(lib, f(0.5, 0), "range")
      expect_refused(lib, f(as.Date("2026-12-02"), 0), "type")
    }
  }
})

test_that("results R cannot hold exactly are refused, under int64 = \"double\"", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_int_xor", "int", c("int", "int"))
  fx_declare(lib, "fx_int64_t_xor", "int64_t", c("int64_t", "int64_t"))
  fx_declare(lib, "fx_uint64_t_xor", "uint64_t", c("uint64_t", "uint64_t"))
  # INT_MIN is NA_integer_ in R.
  expect_identical(lib$fx_int_xor(-2147483647L, 0L), -2147483647L)
  expect_error(lib$fx_int_xor(-2147483647L, 1L), class = "zuffi_range_error")
  # Both sides of 2^53: exact doubles arrive, inexact ones are refused.
  expect_identical(lib$fx_int64_t_xor(2^53, 0), 2^53)
  expect_error(lib$fx_int64_t_xor(2^53, 1), class = "zuffi_range_error")
  expect_identical(lib$fx_int64_t_xor(2^53 + 2, 0), 2^53 + 2)
  expect_identical(lib$fx_int64_t_xor(-2^53, 0), -2^53)
  expect_identical(lib$fx_int64_t_xor(-2^53, 1), -2^53 + 1)
  expect_error(lib$fx_int64_t_xor(-2^53 - 2, 1), class = "zuffi_range_error")
  expect_identical(lib$fx_uint64_t_xor(2^53, 0), 2^53)
  expect_error(lib$fx_uint64_t_xor(2^53, 1), class = "zuffi_range_error")
  expect_identical(lib$fx_uint64_t_xor(2^53 + 2, 0), 2^53 + 2)
  # Large exact powers of two are exact doubles, and arrive.
  expect_identical(lib$fx_uint64_t_xor(2^63, 0), 2^63)
  expect_identical(lib$fx_int64_t_xor(2^62, 0), 2^62)
})

test_that("int64 = \"zuint\" returns whole values, and refuses only zuint's NA", {
  skip_if_no_target()
  skip_if_not_installed("zuint")
  lib <- fixture_lib(int64 = "zuint")
  fx_declare(lib, "fx_int64_t_xor", "int64_t", c("int64_t", "int64_t"))
  fx_declare(lib, "fx_uint64_t_xor", "uint64_t", c("uint64_t", "uint64_t"))
  fx_declare(lib, "fx_uint32_t_xor", "uint32_t", c("uint32_t", "uint32_t"))
  fx_declare(lib, "fx_int_xor", "int", c("int", "int"))
  # 2^53 + 1, refused as a double above, arrives whole.
  got <- lib$fx_int64_t_xor(2^53, 1)
  expect_s3_class(got, "zu_int64")
  expect_identical(as.character(got), "9007199254740993")
  expect_identical(as.character(lib$fx_uint64_t_xor(2^53, 1)), "9007199254740993")
  expect_s3_class(lib$fx_uint32_t_xor(1, 0), "zu_uint64")
  # Types that are not 64-bit rows keep their R type.
  expect_identical(lib$fx_int_xor(1L, 2L), 3L)
  # Limits through zuint values, one past them through wider zuint types.
  i64 <- zuint::int64
  u64 <- zuint::uint64
  expect_identical(as.character(lib$fx_int64_t_xor(i64("9223372036854775807"), i64("0"))), "9223372036854775807")
  expect_identical(as.character(lib$fx_int64_t_xor(i64("-9223372036854775807"), i64("0"))), "-9223372036854775807")
  expect_refused(lib, lib$fx_int64_t_xor(u64("9223372036854775808"), 0), "range")
  expect_refused(lib, lib$fx_int64_t_xor(zuint::int128("-9223372036854775809"), 0), "range")
  expect_identical(as.character(lib$fx_uint64_t_xor(u64("18446744073709551614"), 0)), "18446744073709551614")
  expect_refused(lib, lib$fx_uint64_t_xor(zuint::uint128("18446744073709551616"), 0), "range")
  expect_refused(lib, lib$fx_uint64_t_xor(i64("-1"), 0), "range")
  # INT64_MIN and UINT64_MAX are C values zuint cannot hold (its NA), in
  # and out.
  min64 <- zuint::int128("-9223372036854775808")
  expect_error(lib$fx_int64_t_xor(min64, 0), class = "zuffi_range_error")
  expect_error(lib$fx_int64_t_xor(i64("-9223372036854775807"), 1), class = "zuffi_range_error")
  umax <- zuint::uint128("18446744073709551615")
  expect_error(lib$fx_uint64_t_xor(umax, 0), class = "zuffi_range_error")
  expect_refused(lib, lib$fx_int64_t_xor(zuint::NA_int64_, 0), "type")
  expect_refused(lib, lib$fx_uint64_t_xor(zuint::NA_uint64_, 0), "type")
  # A zuint vector of length 2 is not a scalar.
  expect_refused(lib, lib$fx_int64_t_xor(i64(c("1", "2")), 0), "type")
})

test_that("128-bit integers take zuint values only, at their limits", {
  skip_if_no_target()
  skip_on_os("windows") # refused there: test-scalars.R
  skip_if_not_installed("zuint")
  lib <- fixture_lib()
  fx_declare(lib, "fx_int128_xor", "__int128", c("__int128", "__int128"))
  fx_declare(lib, "fx_uint128_xor", "unsigned __int128", c("unsigned __int128", "unsigned __int128"))
  i128 <- zuint::int128
  u128 <- zuint::uint128
  max_s <- "170141183460469231731687303715884105727"
  expect_identical(as.character(lib$fx_int128_xor(i128(max_s), i128("0"))), max_s)
  expect_identical(as.character(lib$fx_int128_xor(i128(paste0("-", max_s)), i128("0"))), paste0("-", max_s))
  expect_refused(lib, lib$fx_int128_xor(u128("170141183460469231731687303715884105728"), i128("0")), "range")
  max_u <- "340282366920938463463374607431768211454"
  expect_identical(as.character(lib$fx_uint128_xor(u128(max_u), u128("0"))), max_u)
  expect_refused(lib, lib$fx_uint128_xor(i128("-1"), u128("0")), "range")
  # INT128_MIN and UINT128_MAX are zuint's NA: refused as results.
  expect_error(lib$fx_int128_xor(i128(paste0("-", max_s)), i128("1")), class = "zuffi_range_error")
  expect_error(lib$fx_uint128_xor(u128(max_u), u128("1")), class = "zuffi_range_error")
  # No other route in.
  expect_refused(lib, lib$fx_int128_xor(1, i128("0")), "type")
  expect_refused(lib, lib$fx_int128_xor(1L, i128("0")), "type")
  expect_refused(lib, lib$fx_int128_xor(zuint::NA_int128_, i128("0")), "type")
})

test_that("float rounds, and a finite value that overflows it is refused", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_float_mix", "float", c("float", "float"))
  # FLT_MAX by arithmetic, exact in a double: parsing its decimal form goes
  # through R's own strtod, which is off by an ulp where long double is no
  # wider than double (arm64 macOS, valgrind).
  flt_max <- (2 - 2^-23) * 2^127
  expect_identical(lib$fx_float_mix(flt_max / 2, 0), flt_max)
  expect_identical(lib$fx_float_mix(0.1, 0), as.double(.Call(zuffi_test_mix, TRUE, 0.1, 0)))
  expect_identical(lib$fx_float_mix(Inf, 0), Inf)
  expect_true(is.nan(lib$fx_float_mix(NaN, 0)))
  # The straddle: doubles below 2^128 - 2^103 round to FLT_MAX, and from
  # it on to infinity (round to nearest, ties to even).
  edge <- 2^128 - 2^103
  below <- edge - 2^(127 - 52)
  expect_identical(lib$fx_float_mix(0, flt_max), flt_max)
  expect_identical(lib$fx_float_mix(0, below), flt_max)
  expect_identical(lib$fx_float_mix(0, -below), -flt_max)
  expect_refused(lib, lib$fx_float_mix(0, edge), "range")
  expect_refused(lib, lib$fx_float_mix(0, -edge), "range")
  expect_refused(lib, lib$fx_float_mix(1e39, 0), "range")
  expect_refused(lib, lib$fx_float_mix(-1e39, 0), "range")
  expect_refused(lib, lib$fx_float_mix(1L, 0), "type")
})

test_that("bool, double and string arguments refuse NA and the wrong type", {
  lib <- fixture_lib()
  fx_declare(lib, "fx_bool_xor", "bool", c("bool", "bool"))
  fx_declare(lib, "fx_double_mix", "double", c("double", "double"))
  fx_declare(lib, "fx_hash", "uint32_t", c(s = "const char *"))
  expect_refused(lib, lib$fx_bool_xor(NA, TRUE), "type")
  expect_refused(lib, lib$fx_bool_xor(1L, TRUE), "type")
  expect_refused(lib, lib$fx_bool_xor(logical(), TRUE), "type")
  expect_refused(lib, lib$fx_double_mix(1L, 0), "type")
  expect_refused(lib, lib$fx_double_mix(c(1, 2), 0), "type")
  expect_refused(lib, lib$fx_double_mix(as.POSIXct(0, tz = "UTC"), 0), "type")
  expect_refused(lib, lib$fx_hash(NA_character_), "type")
  expect_refused(lib, lib$fx_hash(c("a", "b")), "type")
  expect_refused(lib, lib$fx_hash(character()), "type")
  expect_refused(lib, lib$fx_hash(factor("a")), "type")
  bytes <- "a\xffb"
  Encoding(bytes) <- "bytes"
  expect_refused(lib, lib$fx_hash(bytes), "encoding")
  bad <- "a\xffb"
  Encoding(bad) <- "UTF-8"
  expect_refused(lib, lib$fx_hash(bad), "encoding")
})

test_that("a character vector with a class or attributes crosses as its strings (#51)", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_hash", "uint32_t", c(s = "const char *"))
  s <- "<b>h\u00e9</b>"
  # Oracle: the fixture's hash of the bytes it received, for the same
  # string with no class, and computed directly
  plain <- lib$fx_hash(s)
  expect_identical(
    format(plain, scientific = FALSE),
    .Call(zuffi_test_hash, charToRaw(enc2utf8(s)))
  )
  # htmltools::HTML(), glue::glue() and a named string, as they store it
  expect_identical(
    lib$fx_hash(structure(s, class = c("html", "character"))),
    plain
  )
  expect_identical(
    lib$fx_hash(structure(s, class = c("glue", "character"))),
    plain
  )
  expect_identical(lib$fx_hash(c(a = s)), plain)
  # and through `...`: Oracle, the C library's vsnprintf() in the fixture
  fx_declare(
    lib,
    "fx_format",
    "const char *",
    c(fmt = "const char *"),
    variadic = TRUE
  )
  glued <- structure("%s|%s", class = c("glue", "character"))
  expect_identical(
    lib$fx_format(
      glued,
      ffi_arg(structure("a", class = "glue"), "const char *"),
      ffi_arg("b", "const char *")
    ),
    "a|b"
  )
  # a factor's values are its codes, not its text; classed numbers and
  # logicals stay refused
  expect_refused(lib, lib$fx_hash(factor(s)), "type")
  fx_declare(lib, "fx_bool_xor", "bool", c("bool", "bool"))
  expect_refused(
    lib,
    lib$fx_bool_xor(structure(TRUE, class = "flag"), TRUE),
    "type"
  )
  fx_declare(lib, "fx_sum3", "int", c(a = "int", b = "int", c = "int"))
  expect_refused(lib, lib$fx_sum3(factor("a"), 1L, 1L), "type")
  expect_snapshot(lib$fx_hash(factor(s)), error = TRUE)
})

test_that("a string in the session's encoding reaches C as R's iconv() makes it UTF-8", {
  skip_if_no_target()
  # #41. A string marked neither UTF-8 nor Latin-1 is the session's own
  # text, converted with Riconv from it. Oracle: R's iconv() from the
  # session's encoding, its bytes hashed by the fixture's own function
  # called directly; where iconv() refuses the bytes, zuffi refuses them
  # too and the fixture is not called. In a UTF-8 session (the suite's
  # usual one) the first converts and the second does not; under LC_ALL=C
  # neither does.
  lib <- fixture_lib()
  fx_declare(lib, "fx_hash", "uint32_t", c(s = "const char *"))
  for (b in list(as.raw(c(0x63, 0x61, 0x66, 0xc3, 0xa9)), as.raw(c(0x61, 0xe9, 0x62)))) {
    s <- rawToChar(b)
    expect_identical(Encoding(s), "unknown")
    u <- iconv(s, from = "", to = "UTF-8", toRaw = TRUE)[[1]]
    if (is.null(u)) {
      expect_refused(lib, lib$fx_hash(s), "encoding")
    } else {
      expect_identical(format(lib$fx_hash(s), scientific = FALSE), .Call(zuffi_test_hash, u))
    }
  }
})

test_that("in a Latin-1 session a native string is converted, and one that does not convert is refused", {
  skip_if_no_target()
  # #41, in child R processes whose locale is not UTF-8. Oracle as above:
  # iconv() from the session's encoding, hashed by the fixture. Latin-1
  # converts every byte (63 61 66 e9 is "caf" and e-acute); EUC-JP has bytes that
  # start a character and none that ends it ("a\xa4"), which iconv()
  # refuses. Skipped where the locale is not installed, except where
  # ZUFFI_REQUIRE_LATIN1=1 (tools/ci/platform.sh on Linux).
  skip_on_cran()
  lib <- installed_lib()
  skip_if(is.null(lib), "no installed copy of zuffi")
  latin1 <- hash_in_locale(lib, c("en_US.ISO8859-1", "en_US.ISO-8859-1", "en_US.iso88591", "en_US", "C.ISO-8859-1"),
    "ISO-8859-1", list(as.raw(c(0x63, 0x61, 0x66, 0xe9)), as.raw(0xff)))
  if (is.null(latin1)) {
    if (identical(Sys.getenv("ZUFFI_REQUIRE_LATIN1"), "1")) stop("a Latin-1 locale is required here (ZUFFI_REQUIRE_LATIN1=1)")
    skip("no Latin-1 locale")
  }
  expect_identical(latin1$want[[1]], .Call(zuffi_test_hash, charToRaw("caf\u00e9")))
  expect_identical(latin1$got, latin1$want)
  expect_identical(latin1$called, c(TRUE, TRUE))
  # a locale whose encoding has bytes iconv() refuses, where there is one
  euc <- hash_in_locale(lib, c("ja_JP.eucJP", "ja_JP.EUC-JP", "ja_JP.eucjp"), "EUC-JP", list(as.raw(c(0x61, 0xa4))))
  if (!is.null(euc)) {
    expect_identical(euc$want, "")
    expect_identical(euc$got, "zuffi_encoding_error")
    expect_false(euc$called)
  }
})

test_that("results that are not valid UTF-8 are refused", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_string", "const char *", c(which = "int"))
  expect_error(lib$fx_string(3L), class = "zuffi_encoding_error")
  expect_error(lib$fx_string(4L), class = "zuffi_encoding_error")
  # and the oracle agrees the bytes are not UTF-8
  expect_false(validUTF8(rawToChar(.Call(zuffi_test_string, 3L))))
  expect_false(validUTF8(rawToChar(.Call(zuffi_test_string, 4L))))
})

test_that("arguments are checked before the call, all of them", {
  skip_if_no_target()
  # A bad last argument stops the call though the first ones convert.
  lib <- fixture_lib()
  fx_declare(lib, "fx_sum3", "int", c(a = "int", b = "int", c = "int"))
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
  expect_refused(lib, lib$fx_sum3(1L, 2L, NA_integer_), "type")
  # the error names the argument by position and name
  expect_snapshot(lib$fx_sum3(1L, 2L, 3), error = TRUE)
})

test_that("a call takes at most 255 arguments, fixed and variadic together", {
  # libffi's ffi_cif counts arguments in an unsigned int, but its
  # assembly paths are tested to 255 at most; zuffi refuses beyond.
  lib <- fixture_lib()
  expect_error(fx_declare(lib, "fx_sum3", "int", rep("int", 255)), NA)
  # beyond, the declaration stands and the call says why it cannot be made
  # (D12)
  fx_declare(lib, "fx_sum3", "int", rep("int", 256))
  expect_refused(lib, do.call(lib$fx_sum3, as.list(seq_len(256))), "unsupported")
  expect_false(ffi_functions(lib)$callable[ffi_functions(lib)$name == "fx_sum3"])
  fx_declare(lib, "fx_format", "const char *", c(fmt = "const char *"), variadic = TRUE)
  ints <- function(n) lapply(seq_len(n), function(i) ffi_arg(i, "int"))
  # printf ignores arguments its format does not use (C11 7.21.6.1)
  expect_identical(do.call(lib$fx_format, c(list("%d"), ints(253))), "1")
  expect_identical(do.call(lib$fx_format, c(list("%d"), ints(254))), "1")
  expect_refused(lib, do.call(lib$fx_format, c(list("%d"), ints(255))), "variadic")
})

test_that("a 255-argument call reaches C whole, and 256 is refused (#82)", {
  skip_if_no_target()
  lib <- fixture_lib()
  # the oracle: the same function called directly, with 1 to 255
  fx_declare(lib, "fx_abi_255", "uint32_t", rep("int32_t", 255))
  expect_identical(do.call(lib$fx_abi_255, as.list(1:255)), .Call(zuffi_test_abi_255))
  callable <- function(name) ffi_functions(lib)$callable[ffi_functions(lib)$name == name]
  # the limit straddled: declarations of 254, 255 and 256 fixed arguments
  for (n in c(254, 255, 256)) {
    ffi_cdef(lib, sprintf("uint32_t fx_abi_255(%s);", paste(rep("int32_t", n), collapse = ", ")))
    expect_identical(callable("fx_abi_255"), n <= 255, info = n)
  }
  # fixed and variadic together: 254 + 1 is a call, 255 + 1 is refused.
  # The format has no conversion, so fx_format reads only `fmt`, the same
  # register on every ABI whether the rest are fixed or variadic.
  for (n in c(254, 255)) {
    ffi_cdef(lib, sprintf(
      "const char *fx_format(const char *fmt, %s, ...);",
      paste(rep("int", n - 1), collapse = ", ")
    ))
    args <- c(list("plain"), as.list(seq_len(n - 1)), list(ffi_arg(1L, "int")))
    if (n == 254) {
      expect_identical(do.call(lib$fx_format, args), "plain")
    } else {
      expect_refused(lib, do.call(lib$fx_format, args), "variadic")
    }
  }
})
