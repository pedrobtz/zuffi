# Where libffi has no target (another CPU, or a build with
# ZUFFI_NO_LIBFFI=1), the package still installs and loads; declarations
# succeed and every call raises a zuffi_target_error (design §4.8, D12).
# CI's Linux leg runs R CMD check of a ZUFFI_NO_LIBFFI=1 build with
# ZUFFI_EXPECT_NO_LIBFFI=1 (tools/ci/check-no-libffi.sh): this file checks
# the refusals, and the tests that need a call skip (skip_if_no_target()).

test_that("the libffi target is the one this machine should have", {
  info <- zuffi_info()
  expect_identical(info$target, expected_target())
  expect_identical(is.na(info$libffi), is.na(expected_target()))
  if (!is.na(info$libffi)) expect_identical(info$libffi, "3.8.2")
})

test_that("without a target, declarations work and calls are refused", {
  skip_if_not(is.na(zuffi_info()$target), "libffi has a target here")
  lib <- fixture_lib()
  expect_error(fx_declare(lib, "fx_sum3", "int", c("int", "int", "int")), NA)
  fx_declare(lib, "fx_format", "const char *", c(fmt = "const char *"), variadic = TRUE)
  expect_error(lib$fx_sum3(1L, 2L, 3L), class = "zuffi_target_error")
  expect_error(lib$fx_format("%d", ffi_arg(1L, "int")), class = "zuffi_target_error")
  # the package itself still runs C: the direct-call oracle answers
  expect_identical(.Call(zuffi_test_xor, "int", "1", "2"), "3")
  p <- ffi_dlsym(lib, "fx_sum3")
  expect_s3_class(p, "zuffi_ptr")
})

test_that("without a target, layout, memory and ownership still work", {
  skip_if_not(is.na(zuffi_info()$target), "libffi has a target here")
  lib <- typed_fixture()
  cl <- compiler_layout()
  expect_identical(ffi_sizeof(lib, "fx_padded"), as.double(cl$size[cl$name == "fx_padded"]))
  p <- ffi_new(lib, "fx_pt", x = 1L, y = 2L)
  expect_identical(c(p$x, p$y), c(1L, 2L))
  expect_identical(ffi_string(ffi_new(lib, "uint8_t[3]", c(104L, 105L, 0L))), "hi")
  # declarations by value and by pointer succeed; their calls are refused
  fx_declare(lib, "fx_pt_sum", "int", c(p = "fx_pt"))
  fx_declare(lib, "fx_pt_sum_ptr", "int", c(p = "const fx_pt *"))
  expect_error(lib$fx_pt_sum(p), class = "zuffi_target_error")
  expect_error(lib$fx_pt_sum_ptr(p), class = "zuffi_target_error")
})

test_that("without a target, callbacks cannot be made and say why", {
  skip_if_not(is.na(zuffi_info()$target), "libffi has a target here")
  expect_false(zuffi_info()$closures)
  expect_error(ffi_callback(function(x) x, "int (*)(int)"), class = "zuffi_target_error")
  # the type is still read: a malformed one is the error it always is
  expect_error(ffi_callback(function(x) x, "int"), class = "zuffi_declare_error")
})
