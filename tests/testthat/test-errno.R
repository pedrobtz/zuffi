# errno capture (design §4.1). The fixture's fx_set_errno(v) sets errno to
# v in the library's frame; the oracle is that value.

test_that("errno is saved right after a declared call, and cleared before it", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_set_errno", "int", c(v = "int"), errno = TRUE)
  fx_declare(lib, "fx_sum3", "int", c("int", "int", "int"), errno = TRUE)
  expect_identical(lib$fx_set_errno(34L), -1L)
  expect_identical(ffi_errno(), 34L)
  # R work between the call and the read leaves the saved value alone
  file.exists(file.path(tempdir(), "no-such-file", "x"))
  sqrt(2)
  expect_identical(ffi_errno(), 34L)
  # a call that does not touch errno saves the 0 it was cleared to, even
  # when the thread's errno was set just before it
  set_raw <- fx_declare(lib, "fx_set_errno", "int", c(v = "int"))
  fx_declare(lib, "fx_set_errno", "int", c(v = "int"), errno = TRUE)
  set_raw(33L)
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
  expect_identical(ffi_errno(), 0L)
  lib$fx_set_errno(7L)
  expect_identical(ffi_errno(), 7L)
})

test_that("a function declared without errno leaves the saved value alone", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_set_errno", "int", c(v = "int"), errno = TRUE)
  lib$fx_set_errno(12L)
  # the same C function, declared again without errno
  fx_declare(lib, "fx_set_errno", "int", c(v = "int"))
  lib$fx_set_errno(99L)
  expect_identical(ffi_errno(), 12L)
})

test_that("a refused call saves nothing", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_set_errno", "int", c(v = "int"), errno = TRUE)
  lib$fx_set_errno(5L)
  expect_refused(lib, lib$fx_set_errno(1.5), "type")
  expect_identical(ffi_errno(), 5L)
})

test_that("GetLastError() is saved on Windows, and NA elsewhere", {
  if (.Platform$OS.type != "windows") {
    expect_identical(ffi_last_error(), NA_real_)
    return(invisible())
  }
  lib <- fixture_lib()
  fx_declare(lib, "fx_set_last_error", "int", c(v = "unsigned int"), errno = TRUE)
  fx_declare(lib, "fx_sum3", "int", c("int", "int", "int"), errno = TRUE)
  lib$fx_set_last_error(4294967295)
  expect_identical(ffi_last_error(), 4294967295)
  lib$fx_set_last_error(87)
  expect_identical(ffi_last_error(), 87)
  lib$fx_sum3(1L, 2L, 3L)
  expect_identical(ffi_last_error(), 0)
})
