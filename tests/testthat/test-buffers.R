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

test_that("ffi_out() of structs or pointers returns every element, as the fixture wrote them (#69)", {
  skip_if_no_target()
  # Oracle: the fixture's own record of what it wrote (fx_pt_written(),
  # fx_ptr_written()), element by element, and the count it wrote.
  lib <- declare_fixture_types(fixture_lib())
  fx_declare(lib, "fx_pt_written", "int", c(i = "int", member = "int"))
  fx_declare(lib, "fx_ptr_written", "uintptr_t", c(i = "int"))
  fx_declare(lib, "fx_written", "int")
  fx_declare(lib, "fx_pt_fill", "int", c(out = "fx_pt *", n = "int"),
    annotate = list(out = ffi_out(len = "n")))
  r <- lib$fx_pt_fill(n = 3L)
  expect_identical(r$value, 3L)
  expect_identical(lib$fx_written(), 3L)
  expect_s3_class(r$out, "zuffi_ptr")
  expect_identical(.Call(zuffi_ptr_info, r$out)$type, "struct fx_pt")
  expect_identical(.Call(zuffi_ptr_info, r$out)$own, "r_owned")
  pts <- r$out[]
  expect_length(pts, 3L)
  for (i in 1:3) {
    expect_identical(pts[[i]]$x, lib$fx_pt_written(i - 1L, 0L))
    expect_identical(pts[[i]]$y, lib$fx_pt_written(i - 1L, 1L))
  }
  expect_identical(lib$fx_pt_fill(n = 0L)$out[], list())
  # a constant length, and a pointer pointee: borrowed pointers, each the
  # address the fixture wrote, to the int it points to
  fx_declare(lib, "fx_ptr_fill", "int", c(out = "int **", n = "int"),
    annotate = list(out = ffi_out(len = 4)))
  r <- lib$fx_ptr_fill(n = 4L)
  expect_identical(lib$fx_written(), 4L)
  ps <- r$out[]
  expect_length(ps, 4L)
  for (i in 1:4) {
    expect_identical(.Call(zuffi_ptr_addr_num, ps[[i]]), lib$fx_ptr_written(i - 1L))
    expect_identical(.Call(zuffi_ptr_info, ps[[i]])$own, "borrowed")
  }
  expect_identical(vapply(ps, function(p) p[1], 1L), c(22L, 33L, 44L, 11L))
  # void ** too: pointers as the fixture wrote them
  fx_declare(lib, "fx_ptr_fill", "int", c(out = "void **", n = "int"),
    annotate = list(out = ffi_out(len = "n")))
  r <- lib$fx_ptr_fill(n = 2L)
  ps <- r$out[]
  expect_identical(.Call(zuffi_ptr_addr_num, ps[[2]]), lib$fx_ptr_written(1L))
  # a buffer of an over-aligned struct is aligned as the type is: the
  # addresses the fixture received
  fx_declare(lib, "fx_addr", "uintptr_t", c(p = "fx_big_al *"),
    annotate = list(p = ffi_out(len = 2)))
  for (k in 1:16) {
    r <- lib$fx_addr()
    expect_identical(r$value %% 32, 0)
    expect_identical(r$value, .Call(zuffi_ptr_addr_num, r$p))
    expect_identical(.Call(zuffi_ptr_info, r$p)$size, 64)
  }
  # an out buffer of a type zuffi cannot size is refused when called
  ffi_cdef(lib, "struct fx_undeclared; int fx_pt_fill(struct fx_undeclared *out, int n);",
    annotate = list(fx_pt_fill = list(out = ffi_out(len = "n"))))
  expect_refused(lib, lib$fx_pt_fill(n = 1L), "unsupported")
})

test_that("128-bit out buffers come back as zuint, and zuint's NA is refused by element", {
  skip_if_no_target()
  # #41. Oracle: the bytes the fixture writes, called directly
  # (zuffi_test_fill), read by zuint itself (zu_from_storage(): the low
  # word in the real part, the high in the imaginary), and the first
  # elements' values as C's limits give them in decimal.
  skip_if_not_installed("zuint")
  lib <- fixture_lib()
  fx_declare(lib, "fx_fill_int128", "void", c(out = "__int128 *", n = "int", na_at = "int"),
    annotate = list(out = ffi_out(len = "n")))
  fx_declare(lib, "fx_fill_uint128", "void", c(out = "unsigned __int128 *", n = "int", na_at = "int"),
    annotate = list(out = ffi_out(len = "n")))
  from_bytes <- function(b, type) {
    m <- matrix(b, nrow = 16)
    word <- function(rows) apply(m[rows, , drop = FALSE], 2, function(x) readBin(x, "double", size = 8, endian = "little"))
    zuint::zu_from_storage(complex(real = word(1:8), imaginary = word(9:16)), type)
  }
  n <- 9L
  s <- lib$fx_fill_int128(n, 0L)$out
  expect_s3_class(s, "zu_int128")
  expect_identical(s, from_bytes(.Call(zuffi_test_fill, "int128", n), "int128"))
  expect_identical(as.character(s[1:5]), c(
    "170141183460469231731687303715884105727", "-170141183460469231731687303715884105727",
    "-1", "18446744073709551616", "-18446744073709551616"
  ))
  u <- lib$fx_fill_uint128(n, 0L)$out
  expect_s3_class(u, "zu_uint128")
  expect_identical(u, from_bytes(.Call(zuffi_test_fill, "uint128", n), "uint128"))
  expect_identical(as.character(u[1:4]), c(
    "340282366920938463463374607431768211454", "170141183460469231731687303715884105728",
    "18446744073709551615", "18446744073709551616"
  ))
  expect_length(lib$fx_fill_int128(0L, 0L)$out, 0L)
  # the type's minimum (signed) or maximum (unsigned) is zuint's NA: no
  # zuint value holds it, so it is refused, naming the element
  for (at in c(1L, 2L, n)) {
    expect_error(lib$fx_fill_int128(n, at), sprintf("element %d has no zuint form", at), class = "zuffi_range_error")
    expect_error(lib$fx_fill_uint128(n, at), sprintf("element %d has no zuint form", at), class = "zuffi_range_error")
  }
})

test_that("a 128-bit out buffer without zuint is refused before the call (#74)", {
  # Oracle: the fixture's call counter (expect_refused()) and the
  # condition's class, with zuint made unavailable at declaration.
  lib <- fixture_lib()
  local_mocked_bindings(zuint_available = function() FALSE)
  for (t in c("__int128 *", "unsigned __int128 *")) {
    fx_declare(lib, "fx_fill_int128", "void", c(out = t, n = "int", na_at = "int"),
      annotate = list(out = ffi_out(len = "n")))
    expect_refused(lib, lib$fx_fill_int128(2L, 0L), "unsupported")
  }
  # and a 64-bit one from a handle opened with int64 = "zuint"
  skip_if_not_installed("zuint")
  local_mocked_bindings(zuint_available = function() TRUE)
  zlib <- fixture_lib(int64 = "zuint")
  local_mocked_bindings(zuint_available = function() FALSE)
  fx_declare(zlib, "fx_fill_bytes", "size_t", c(out = "uint64_t *", n = "size_t"),
    annotate = list(out = ffi_out(len = "n")))
  expect_refused(zlib, zlib$fx_fill_bytes(8), "unsupported")
})

test_that("ffi_inout() given NULL passes a null pointer and gives NULL back", {
  skip_if_no_target()
  # #41. Oracle: the address the fixture received (fx_addr()).
  lib <- fixture_lib()
  fx_declare(lib, "fx_addr", "uintptr_t", c(p = "double *"), annotate = list(p = ffi_inout()))
  r <- lib$fx_addr(NULL)
  expect_identical(names(r), c("value", "p"))
  expect_identical(r$value, 0)
  expect_null(r$p)
  # with a length taken from it: none, and still NULL
  fx_declare(lib, "fx_scale", "void", c(x = "double *", n = "size_t", k = "double"),
    annotate = list(x = ffi_inout(len = "n")))
  r <- lib$fx_scale(NULL, k = 2)
  expect_identical(names(r), c("value", "x"))
  expect_null(r$x)
})

test_that("ffi_inout() converts a vector of another R type into the C buffer and back", {
  skip_if_no_target()
  # #41. A vector whose R type is not the C element's is converted element
  # by element into a buffer zuffi allocates; C writes it, and it comes
  # back converted. Oracle: what the fixture writes, called directly
  # (zuffi_test_fill), and the vector given left alone.
  lib <- fixture_lib()
  # the fixture's ints read as the unsigned type of their size (C11
  # 6.2.6.2: the same bits, modulo 2^32)
  fx_declare(lib, "fx_fill_int", "void", c(out = "uint32_t *", n = "int"),
    annotate = list(out = ffi_inout(len = "n")))
  x <- c(1L, 2L, 3L, 4L, 5L, 6L, 7L, 8L, 9L)
  r <- lib$fx_fill_int(x)
  expect_identical(r$out, .Call(zuffi_test_fill, "int", 9L) %% 2^32)
  expect_identical(x, 1:9)
  # bytes from integers
  fx_declare(lib, "fx_fill_bytes", "size_t", c(out = "uint8_t *", n = "size_t"),
    annotate = list(out = ffi_inout(len = "n")))
  r <- lib$fx_fill_bytes(rep(0L, 300))
  expect_identical(r$value, 300)
  expect_identical(r$out, .Call(zuffi_test_fill, "bytes", 300L))
  # each element still converts exactly or is refused, before the call
  expect_refused(lib, lib$fx_fill_int(c(1L, -1L)), "range")
  expect_refused(lib, lib$fx_fill_bytes(c(1L, 256L)), "range")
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

test_that("a length filled from a zuffi_ptr counts its elements, as for a vector (#70)", {
  skip_if_no_target()
  # Oracle: the length the fixture received (fx_last_n()), for a vector
  # and for a pointer to the same elements.
  lib <- fixture_lib()
  fx_declare(lib, "fx_last_n", "double")
  fx_declare(lib, "fx_sum_int", "double", c(x = "const int *", n = "size_t"),
    annotate = list(x = ffi_in(len = "n")))
  fx_declare(lib, "fx_scale", "void", c(x = "double *", n = "size_t", k = "double"),
    annotate = list(x = ffi_inout(len = "n")))
  fx_declare(lib, "fx_fill_bytes", "size_t", c(out = "void *", n = "size_t"),
    annotate = list(out = ffi_inout(len = "n")))
  expect_identical(lib$fx_sum_int(1:4), 10)
  expect_identical(lib$fx_last_n(), 4)
  p <- ffi_new(lib, "int[4]", 1:4)
  expect_identical(lib$fx_sum_int(p), 10)
  expect_identical(lib$fx_last_n(), 4)
  # inout: every element written, as for the vector
  expect_identical(lib$fx_scale(c(1, 2, 3), k = 2)$x, c(2, 4, 6))
  expect_identical(lib$fx_last_n(), 3)
  d <- ffi_new(lib, "double[3]", c(1, 2, 3))
  expect_identical(lib$fx_scale(d, k = 2)$x, d)
  expect_identical(lib$fx_last_n(), 3)
  expect_identical(d[], c(2, 4, 6))
  # void * counts bytes
  expect_identical(lib$fx_fill_bytes(p)$value, 16)
  expect_identical(lib$fx_last_n(), 16)
  # a pointer of unknown size, or to another element type, is refused
  # before the call
  fx_declare(lib, "fx_alloc", "void *", c(n = "size_t"))
  fx_declare(lib, "fx_free", "void", c(p = "void *"))
  q <- lib$fx_alloc(16)
  withr::defer(lib$fx_free(q))
  expect_refused(lib, lib$fx_sum_int(ffi_cast(q, "int *")), "bounds")
  expect_refused(lib, lib$fx_sum_int(ffi_new(lib, "short[8]")), "type")
  expect_refused(lib, lib$fx_scale(ffi_new(lib, "float[3]"), k = 1), "type")
})

test_that("an out or inout argument named `value` is refused, as the result's name (#79)", {
  lib <- fixture_lib()
  for (a in list(ffi_out(len = "n"), ffi_inout(len = "n"))) {
    expect_error(
      ffi_cdef(lib, "void fx_fill_int(int *value, int n);", annotate = list(fx_fill_int = list(value = a))),
      class = "zuffi_declare_error"
    )
    expect_false(exists("fx_fill_int", envir = lib, inherits = FALSE))
  }
  # with no direction it is declared, and a pointer passes in its place
  skip_if_no_target()
  ffi_cdef(lib, "void fx_fill_int(int *value, int n);")
  p <- ffi_new(lib, "int[3]")
  expect_null(lib$fx_fill_int(p, 3L))
  expect_identical(as.double(p[]), .Call(zuffi_test_fill, "int", 3L))
})

test_that("a vector given for a pointer to a type with no R vector form is refused (#84)", {
  # Oracle: the fixture's call counter (expect_refused()) and the class.
  lib <- declare_fixture_types(fixture_lib())
  fx_declare(lib, "fx_pt_sum_ptr", "int", c(p = "const fx_pt *"))
  expect_refused(lib, lib$fx_pt_sum_ptr(1:2), "type")
  expect_refused(lib, lib$fx_pt_sum_ptr(as.raw(1:8)), "type")
  # a one-byte struct takes its bytes as a raw vector, and nothing else
  ffi_cdef(lib, "struct fx_one { uint8_t b; };")
  fx_declare(lib, "fx_sum_bytes", "size_t", c(x = "const struct fx_one *", n = "size_t"))
  expect_refused(lib, lib$fx_sum_bytes(1:3, 3), "type")
  expect_identical(lib$fx_sum_bytes(as.raw(c(1, 2, 3)), 3), (1 * 31 + 2) * 31 + 3)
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
