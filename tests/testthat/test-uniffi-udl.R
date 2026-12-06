# A UniFFI crate whose interface is a UDL file (#29): tools/uniffi-udl-fixture,
# with the bindings uniffi-bindgen-r writes for it checked in as
# bindings/zuffi_uniffi_udl.R. The oracle is the crate's Rust source: each
# result below follows from the arguments by what src/lib.rs does with
# them, and describe() reports floats as the hexadecimal of their bits.
# Built by tools/ci/platform.sh, which requires it.

test_that("a UDL crate's functions take and give scalars, strings, options and sequences", {
  u <- udl_crate()
  expect_identical(u$add(-7L, 3L), -4L)
  expect_identical(u$add(2147483646L, 1L), 2147483647L)
  expect_identical(u$greet("Ada", NULL), "Hello, Ada!")
  expect_identical(u$greet("Ada", "Dr"), "Hello, Dr Ada!")
  expect_identical(u$greet("Jos\u00e9", "Sr"), "Hello, Sr Jos\u00e9!")
  expect_identical(u$sum(c(1, 2, 3)), 6)
  expect_identical(u$sum(numeric()), 0)
  expect_identical(u$sum(c(2^53 - 2, 1)), 2^53 - 1)
  m <- u$counts(c("b", "a", "b", "\u00e9"))
  expect_identical(m[order(names(m), method = "radix")], setNames(list(1L, 2L, 1L), c("a", "b", "\u00e9")))
})

test_that("a UDL dictionary and enums cross both ways", {
  u <- udl_crate()
  expect_identical(
    u$midpoint(list(x = 0, y = 0, label = "a"), list(x = 2, y = -4, label = NULL)),
    list(x = 1, y = -2, label = "a")
  )
  expect_identical(
    u$midpoint(list(x = 1, y = 1, label = "p"), list(x = 1, y = 1, label = "q"))$label,
    "p-q"
  )
  expect_identical(u$midpoint(list(x = 0, y = 0, label = NULL), list(x = 0, y = 0, label = NULL))$label, NULL)
  expect_identical(u$make_shape("Circle", 2), list(variant = "Circle", radius = 2))
  expect_identical(u$make_shape("Square", 0.5), list(variant = "Square", side = 0.5))
  expect_identical(u$make_shape("Square", 0), list(variant = "Empty"))
  expect_identical(u$describe(list(variant = "Square", side = 1.5)), "square 3ff8000000000000")
  expect_identical(u$describe(list(variant = "Circle", radius = -0)), "circle 8000000000000000")
  expect_identical(u$describe(list(variant = "Empty")), "empty")
  expect_error(u$make_shape("Triangle", 1), class = "zuffi_type_error")
  expect_error(u$describe(list(variant = "Hexagon")), class = "zuffi_type_error")
})

test_that("a UDL error becomes a classed condition naming its variant", {
  u <- udl_crate()
  expect_identical(u$checked_div(7, 2), 3)
  e <- expect_error(u$checked_div(1, 0), class = "zuffi_uniffi_udl_UdlError")
  expect_s3_class(e, c("zuffi_uniffi_udl_UdlError", "uniffi_error", "zuffi_error", "error", "condition"), exact = TRUE)
  expect_identical(e$variant, "DivideByZero")
  e <- expect_error(u$checked_div(4294967295, 1), class = "zuffi_uniffi_udl_UdlError")
  expect_identical(e$variant, "Overflow")
  expect_identical(u$checked_div(4294967294, 1), 4294967294)
})

test_that("a UDL interface's constructors and methods work on one object", {
  u <- udl_crate()
  t <- u$Tally_new("t\u00e9")
  expect_identical(t$total(), 0)
  expect_null(t$add(5))
  # a method that returns () returns invisibly, as an R function called
  # for its side effect does (#51)
  expect_false(withVisible(t$add(0))$visible)
  t$add(-2)
  expect_identical(t$total(), 3)
  expect_identical(t$name(), "t\u00e9")
  s <- u$Tally_starting_at("s", 2^40)
  s$add(1)
  expect_identical(s$total(), 2^40 + 1)
  ffi_free(s)
  expect_error(s$total(), class = "zuffi_freed_error")
})

test_that("the checked-in UDL bindings are what uniffi-bindgen-r generates for the crate", {
  bindgen <- Sys.getenv("ZUFFI_UNIFFI_BINDGEN")
  if (!nzchar(bindgen)) {
    if (identical(Sys.getenv("ZUFFI_REQUIRE_UNIFFI_FIXTURE"), "1")) {
      stop("ZUFFI_UNIFFI_BINDGEN is not set, and this leg installs uniffi-bindgen-r")
    }
    skip("ZUFFI_UNIFFI_BINDGEN is not set: tools/ci/platform.sh installs uniffi-bindgen-r")
  }
  path <- normalizePath(fixture_crate_path("ZUFFI_UNIFFI_UDL"), winslash = "/")
  out <- withr::local_tempdir()
  # the generator finds a crate's UDL file through `cargo metadata`, so it
  # runs in the crate's directory (the library is in its target/release)
  status <- withr::with_dir(
    dirname(dirname(dirname(path))),
    system2(bindgen, c("--out-dir", shQuote(out), shQuote(path)), stdout = TRUE, stderr = TRUE)
  )
  expect_null(attr(status, "status"), info = paste(status, collapse = "\n"))
  generated <- file.path(out, "zuffi_uniffi_udl.R")
  expect_true(file.exists(generated))
  expect_identical(
    readLines(generated),
    readLines(testthat::test_path("bindings", "zuffi_uniffi_udl.R"))
  )
})
