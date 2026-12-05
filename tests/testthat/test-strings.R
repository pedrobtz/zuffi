# Strings from C (design §6): ffi_string() reads bytes through a pointer,
# up to the NUL or `n` bytes, and makes one R string. The oracles are the
# fixture's known bytes, R's own validUTF8() and iconv(), and the bytes
# read back as raw.

test_that("strings from C arrive with their bytes unchanged", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_bytes", "char *", c(which = "int"))
  fx_declare(lib, "fx_hash", "uint32_t", c(s = "const char *"))
  s <- ffi_string(lib$fx_bytes(1L))
  expect_identical(Encoding(s), "UTF-8")
  expect_identical(charToRaw(s), as.raw(c(
    0x68, 0xc3, 0xa9, 0x6c, 0x6c, 0x6f, 0x20, 0xe2, 0x82, 0xac, 0x20,
    0xf0, 0x9d, 0x84, 0x9e
  )))
  # the fixture hashes the same bytes it handed out
  expect_identical(lib$fx_hash(s), lib$fx_hash(lib$fx_bytes(1L)))
  expect_identical(ffi_string(lib$fx_bytes(0L)), "zuffi")
  expect_identical(ffi_string(lib$fx_bytes(2L)), "")
  expect_identical(ffi_string(lib$fx_bytes(0L), encoding = "raw"), charToRaw("zuffi"))
  # the first n bytes, NUL or not
  expect_identical(ffi_string(lib$fx_bytes(0L), 3), "zuf")
  expect_identical(ffi_string(lib$fx_bytes(0L), 0), "")
  expect_identical(ffi_string(lib$fx_bytes(0L), 6, "raw"), c(charToRaw("zuffi"), as.raw(0)))
})

test_that("bytes that are not UTF-8 are refused unless an encoding says what they are", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_bytes", "char *", c(which = "int"))
  expect_error(ffi_string(lib$fx_bytes(3L)), class = "zuffi_encoding_error")
  expect_error(ffi_string(lib$fx_bytes(4L)), class = "zuffi_encoding_error")
  l1 <- ffi_string(lib$fx_bytes(3L), encoding = "latin1")
  expect_identical(l1, iconv(rawToChar(as.raw(c(0xff, 0xfe, 0x61, 0x62, 0x63))), "latin1", "UTF-8"))
  expect_identical(Encoding(l1), "UTF-8")
  expect_identical(ffi_string(lib$fx_bytes(3L), encoding = "raw"), as.raw(c(0xff, 0xfe, 0x61, 0x62, 0x63)))
  # cutting a character in two is not UTF-8 either
  expect_error(ffi_string(lib$fx_bytes(1L), 2), class = "zuffi_encoding_error")
})

test_that("ffi_string() agrees with validUTF8() and iconv() on random bytes", {
  withr::local_seed(20261203)
  lib <- typed_fixture()
  # bytes weighted towards UTF-8 lead and continuation bytes, so that
  # valid and nearly valid sequences both turn up often
  pool <- c(0x41:0x5a, 0x80:0xbf, 0xc0:0xc3, 0xc2:0xdf, 0xe0:0xef, 0xed, 0xf0:0xf7, 0xf8:0xff)
  n_valid <- 0L
  for (i in seq_len(heavy(2000L, 200L))) {
    len <- sample(1:8, 1)
    b <- as.integer(sample(pool, len, replace = TRUE))
    p <- ffi_new(lib, sprintf("uint8_t[%d]", len + 1L), c(b, 0L))
    raw <- as.raw(b)
    expect_identical(ffi_string(p, encoding = "raw"), raw)
    expect_identical(ffi_string(p, len, "raw"), raw)
    if (validUTF8(rawToChar(raw))) {
      n_valid <- n_valid + 1L
      expect_identical(charToRaw(ffi_string(p)), raw)
    } else {
      expect_error(ffi_string(p), class = "zuffi_encoding_error")
    }
    expect_identical(
      ffi_string(p, encoding = "latin1"),
      iconv(rawToChar(raw), "latin1", "UTF-8")
    )
  }
  # both branches were taken
  expect_gt(n_valid, 0L)
  expect_lt(n_valid, heavy(2000L, 200L))
})

test_that("UTF-8's edge cases: overlong forms, surrogates and the last code point", {
  lib <- typed_fixture()
  cases <- list(
    c(0xc0, 0x80), c(0xc1, 0xbf), c(0xe0, 0x80, 0x80), c(0xe0, 0x9f, 0xbf),
    c(0xe0, 0xa0, 0x80), c(0xed, 0x9f, 0xbf), c(0xed, 0xa0, 0x80),
    c(0xed, 0xbf, 0xbf), c(0xee, 0x80, 0x80), c(0xef, 0xbf, 0xbf),
    c(0xf0, 0x8f, 0xbf, 0xbf), c(0xf0, 0x90, 0x80, 0x80),
    c(0xf4, 0x8f, 0xbf, 0xbf), c(0xf4, 0x90, 0x80, 0x80),
    c(0xf5, 0x80, 0x80, 0x80), c(0xc2), c(0xe2, 0x82), c(0x80), c(0xc2, 0x41)
  )
  for (b in cases) {
    p <- ffi_new(lib, sprintf("uint8_t[%d]", length(b) + 1L), c(as.integer(b), 0L))
    s <- rawToChar(as.raw(b))
    if (validUTF8(s)) {
      expect_identical(charToRaw(ffi_string(p)), as.raw(b))
    } else {
      expect_error(ffi_string(p), class = "zuffi_encoding_error")
    }
  }
})

test_that("a NUL inside the bytes asked for cannot become an R string", {
  lib <- typed_fixture()
  p <- ffi_new(lib, "uint8_t[4]", c(104L, 105L, 0L, 33L))
  expect_identical(ffi_string(p), "hi")
  expect_error(ffi_string(p, 4), class = "zuffi_encoding_error")
  expect_error(ffi_string(p, 4, "latin1"), class = "zuffi_encoding_error")
  expect_identical(ffi_string(p, 4, "raw"), as.raw(c(104, 105, 0, 33)))
})

test_that("the read stays within the memory the pointer is known to point to", {
  lib <- typed_fixture()
  p <- ffi_new(lib, "uint8_t[3]", c(97L, 98L, 99L))
  # no NUL in the three bytes: the scan stops at the end, not past it
  expect_error(ffi_string(p), class = "zuffi_bounds_error")
  expect_identical(ffi_string(p, 3), "abc")
  expect_error(ffi_string(p, 4), class = "zuffi_bounds_error")
  # a NUL in the last byte is found
  q <- ffi_new(lib, "uint8_t[3]", c(97L, 98L, 0L))
  expect_identical(ffi_string(q), "ab")
  # the known size goes with a cast
  expect_identical(ffi_string(ffi_cast(p, "char *"), 3), "abc")
  expect_error(ffi_string(ffi_cast(p, "char *"), 4), class = "zuffi_bounds_error")
})

test_that("ffi_string() checks its arguments and the pointer's state", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_bytes", "char *", c(which = "int"))
  fx_declare(lib, "fx_alloc", "char *", c(n = "size_t"))
  fx_declare(lib, "fx_free", "void", c(p = "void *"))
  s <- lib$fx_bytes(0L)
  for (bad in list(-1, 1.5, NA, NA_real_, "3", c(1, 2))) {
    expect_error(ffi_string(s, bad), class = "zuffi_type_error")
  }
  expect_error(ffi_string(s, Inf), class = "zuffi_range_error")
  for (bad in list("UTF-16", NA_character_, c("raw", "raw"), 1L, "")) {
    expect_error(ffi_string(s, encoding = bad), class = "zuffi_type_error")
  }
  expect_error(ffi_string("zuffi"), class = "zuffi_type_error")
  expect_error(ffi_string(NULL), class = "zuffi_type_error")
  # encoding names are not case sensitive
  expect_identical(ffi_string(s, encoding = "utf8"), "zuffi")
  expect_identical(ffi_string(s, encoding = "Latin1"), "zuffi")
  # a freed pointer is not read
  m <- ffi_own(lib$fx_alloc(8), lib$fx_free)
  ffi_free(m)
  expect_error(ffi_string(m), class = "zuffi_freed_error")
})
