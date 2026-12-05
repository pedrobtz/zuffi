# R vectors as C buffers (design §4.1, §6, Q6): `const T *` by address with
# no copy, the NA scan of integer buffers, converted copies, and buffers
# with a direction. The fixture reports the address it received and what
# it read; the oracles are the vector's own address (src/zuffi_test.c),
# and the fixture's functions called directly.

test_that("const double *, const int * and bytes arrive at the vector's own data", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_addr", "uintptr_t", c(p = "const double *"))
  x <- c(1.5, -2, 1e300, NA, NaN)
  expect_identical(lib$fx_addr(x), .Call(zuffi_test_addr, x))
  fx_declare(lib, "fx_addr", "uintptr_t", c(p = "const int *"))
  i <- c(1L, -7L, .Machine$integer.max)
  expect_identical(lib$fx_addr(i), .Call(zuffi_test_addr, i))
  l <- c(TRUE, FALSE)
  expect_identical(lib$fx_addr(l), .Call(zuffi_test_addr, l))
  fx_declare(lib, "fx_addr", "uintptr_t", c(p = "const uint8_t *"))
  r <- as.raw(c(0, 255, 7))
  expect_identical(lib$fx_addr(r), .Call(zuffi_test_addr, r))
  fx_declare(lib, "fx_addr", "uintptr_t", c(p = "const void *"))
  expect_identical(lib$fx_addr(r), .Call(zuffi_test_addr, r))
})

test_that("C reads the buffer's values", {
  skip_if_no_target()
  withr::local_seed(20261206)
  lib <- fixture_lib()
  fx_declare(lib, "fx_sum_double", "double", c(x = "const double *", n = "size_t"))
  fx_declare(lib, "fx_sum_int", "double", c(x = "const int *", n = "size_t"))
  fx_declare(lib, "fx_sum_bytes", "size_t", c(x = "const uint8_t *", n = "size_t"),
    annotate = list(x = ffi_in(len = "n")))
  x <- stats::runif(100)
  expect_identical(lib$fx_sum_double(x, 100), Reduce(`+`, x, accumulate = FALSE))
  i <- sample(-1000:1000, 50)
  expect_identical(lib$fx_sum_int(i, 50), as.double(sum(i)))
  # ALTREP sequences are materialised first
  expect_identical(lib$fx_sum_int(1:10, 10), 55)
  b <- as.raw(c(1, 2, 3))
  expect_identical(lib$fx_sum_bytes(b), (1 * 31 + 2) * 31 + 3)
  expect_identical(lib$fx_sum_bytes(raw()), 0)
})

test_that("NA in an integer or logical buffer is refused, at any position (Q6)", {
  lib <- fixture_lib()
  fx_declare(lib, "fx_sum_int", "double", c(x = "const int *", n = "size_t"))
  for (pos in c(1, 50, 100)) {
    x <- seq_len(100)
    x[pos] <- NA
    expect_refused(lib, lib$fx_sum_int(x, 100), "type")
  }
  expect_refused(lib, lib$fx_sum_int(c(TRUE, NA), 2), "type")
  # doubles pass unscanned: NA_real_ is a NaN, and C receives it
  fx_declare(lib, "fx_sum_double", "double", c(x = "const double *", n = "size_t"))
  expect_true(is.na(lib$fx_sum_double(c(1, NA), 2)))
})

test_that("vectors whose layout differs are converted into a copy, exactly", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_sum_int64", "int64_t", c(x = "const int64_t *", n = "size_t"),
    annotate = list(x = ffi_in(len = "n")))
  expect_identical(lib$fx_sum_int64(c(1, 2^40, -5)), 1 + 2^40 - 5)
  expect_identical(lib$fx_sum_int64(c(1L, 2L)), 3)
  expect_refused(lib, lib$fx_sum_int64(c(1, 0.5)), "range")
  expect_refused(lib, lib$fx_sum_int64(c(1, NA)), "type")
  expect_refused(lib, lib$fx_sum_int64(c(1, 2^63)), "range")
  # no silent conversion between R types
  fx_declare(lib, "fx_sum_double", "double", c(x = "const double *", n = "size_t"))
  expect_refused(lib, lib$fx_sum_double(1:3, 3), "type")
  expect_refused(lib, lib$fx_sum_double("1", 1), "type")
  expect_refused(lib, lib$fx_sum_double(list(1), 1), "type")
  fx_declare(lib, "fx_sum_bytes", "size_t", c(x = "const uint8_t *", n = "size_t"))
  expect_identical(lib$fx_sum_bytes(c(1L, 2L), 2), 33)
  expect_refused(lib, lib$fx_sum_bytes(256L, 1), "range")
})

test_that("ffi_out() buffers come back filled, as the fixture fills them", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_fill_int", "void", c(out = "int *", n = "int"),
    annotate = list(out = ffi_out(len = "n")))
  fx_declare(lib, "fx_fill_double", "void", c(out = "double *", n = "int"),
    annotate = list(out = ffi_out(len = "n")))
  fx_declare(lib, "fx_fill_bytes", "size_t", c(out = "void *", n = "size_t"),
    annotate = list(out = ffi_out(len = "n")))
  expect_identical(names(formals(lib$fx_fill_int)), "n")
  r <- lib$fx_fill_int(n = 6L)
  expect_identical(names(r), c("value", "out"))
  expect_null(r$value)
  expect_identical(as.double(r$out), .Call(zuffi_test_fill, "int", 6L))
  expect_identical(lib$fx_fill_double(4L)$out, .Call(zuffi_test_fill, "double", 4L))
  b <- lib$fx_fill_bytes(300)
  expect_identical(b$value, 300)
  expect_identical(b$out, .Call(zuffi_test_fill, "bytes", 300L))
  expect_identical(lib$fx_fill_int(0L)$out, integer())
  # a constant length
  fx_declare(lib, "fx_fill_int", "void", c(out = "int *", n = "int"),
    annotate = list(out = ffi_out(len = 3)))
  expect_identical(lib$fx_fill_int(n = 3L)$out, as.integer(.Call(zuffi_test_fill, "int", 3L)))
})

test_that("out lengths are whole, non-negative and given", {
  lib <- fixture_lib()
  fx_declare(lib, "fx_fill_bytes", "size_t", c(out = "void *", n = "size_t"),
    annotate = list(out = ffi_out(len = "n")))
  expect_refused(lib, lib$fx_fill_bytes(-1), "range")
  expect_refused(lib, lib$fx_fill_bytes(1.5), "range")
  expect_refused(lib, lib$fx_fill_bytes(NA), "type")
  expect_refused(lib, lib$fx_fill_bytes(c(1, 2)), "type")
  expect_refused(lib, lib$fx_fill_bytes(Inf), "range")
})

test_that("ffi_inout() returns the buffer and leaves the vector alone", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_scale", "void", c(x = "double *", n = "size_t", k = "double"),
    annotate = list(x = ffi_inout(len = "n")))
  x <- c(1, 2, 3)
  r <- lib$fx_scale(x = x, k = 2)
  expect_identical(r$x, c(2, 4, 6))
  expect_identical(x, c(1, 2, 3))
  expect_identical(lib$fx_scale(numeric(), 2)$x, numeric())
  # a pointer given instead is written in place, and comes back as itself
  p <- ffi_new(lib, "double[2]", c(5, 6))
  fx_declare(lib, "fx_scale", "void", c(x = "double *", n = "size_t", k = "double"),
    annotate = list(x = ffi_inout()))
  r <- lib$fx_scale(p, 2, 10)
  expect_identical(r$x, p)
  expect_identical(p[], c(50, 60))
})

test_that("ffi_in() on a non-const pointer passes a copy C may scribble on", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_scale", "void", c(x = "double *", n = "size_t", k = "double"),
    annotate = list(x = ffi_in(len = "n")))
  x <- c(1, 2)
  expect_null(lib$fx_scale(x, 3))
  expect_identical(x, c(1, 2))
  fx_declare(lib, "fx_addr", "uintptr_t", c(p = "double *"), annotate = list(p = ffi_in()))
  expect_false(identical(lib$fx_addr(x), .Call(zuffi_test_addr, x)))
})

test_that("a non-const pointer with no direction refuses R vectors", {
  lib <- fixture_lib()
  fx_declare(lib, "fx_scale", "void", c(x = "double *", n = "size_t", k = "double"))
  x <- c(1, 2)
  expect_refused(lib, lib$fx_scale(x, 2, 3), "type")
  expect_identical(x, c(1, 2))
  p <- ffi_new(lib, "double[2]", x)
  lib$fx_scale(p, 2, 3)
  expect_identical(p[], c(3, 6))
})

test_that("annotations are checked when the function is declared", {
  lib <- fixture_lib()
  sig <- c(out = "int *", n = "int")
  expect_error(fx_declare(lib, "fx_fill_int", "void", sig, annotate = list(n = ffi_out(len = 1))), class = "zuffi_declare_error")
  expect_error(fx_declare(lib, "fx_fill_int", "void", sig, annotate = list(out = ffi_out(len = "m"))), class = "zuffi_declare_error")
  expect_error(fx_declare(lib, "fx_fill_int", "void", sig, annotate = list(out = ffi_out(len = "out"))), class = "zuffi_declare_error")
  expect_error(fx_declare(lib, "fx_fill_int", "void", sig, annotate = list(zz = ffi_in())), class = "zuffi_declare_error")
  expect_error(fx_declare(lib, "fx_fill_int", "void", sig, annotate = list(out = ffi_owned("free"))), class = "zuffi_declare_error")
  expect_error(fx_declare(lib, "fx_fill_int", "void", sig, annotate = list(.return = ffi_owned("free"))), class = "zuffi_declare_error")
  expect_error(fx_declare(lib, "fx_fill_int", "void", sig, annotate = list(out = "out")), class = "zuffi_declare_error")
  expect_error(fx_declare(lib, "fx_fill_int", "void", sig, annotate = list(ffi_in())), class = "zuffi_declare_error")
  expect_error(fx_declare(lib, "fx_sum_double", "double", c(x = "const double *", n = "double"),
    annotate = list(x = ffi_in(len = "n"))), class = "zuffi_declare_error")
  expect_error(fx_declare(lib, "fx_sum_double", "double", c(x = "const double *", n = "size_t"),
    annotate = list(x = ffi_out(len = "n"))), class = "zuffi_declare_error")
  expect_error(ffi_out(), class = "zuffi_declare_error")
  expect_error(ffi_out(-1), class = "zuffi_declare_error")
  expect_error(ffi_out(NA), class = "zuffi_declare_error")
  expect_error(ffi_in(len = 3), class = "zuffi_declare_error")
  expect_error(ffi_owned(""), class = "zuffi_declare_error")
  expect_output(print(ffi_out(len = "n")), "ffi_out(len = \"n\")", fixed = TRUE)
  expect_output(print(ffi_owned("f")), "ffi_owned(\"f\")", fixed = TRUE)
})
