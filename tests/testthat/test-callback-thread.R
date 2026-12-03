# Callbacks touch R only on the main thread (design D6). The fixture's
# fx_cb_thread() calls its callback on a second thread, waits for it, and
# returns what the callback gave that thread.

test_that("a callback called from another thread returns default and the next call says so", {
  lib <- callback_lib()
  ran <- 0L
  doubler <- function(x) {
    ran <<- ran + 1L
    x * 2L
  }
  cb <- ffi_callback(doubler, "int (*)(int)", default = -42L)
  before <- cb_frames(lib)
  calls <- fixture_calls(lib)
  # the second thread got default, without running R
  expect_identical(lib$fx_cb_thread(cb, 5L), -42L)
  expect_identical(ran, 0L)
  # the next call raises the report, naming the callback, and runs nothing
  err <- tryCatch(lib$fx_cb_run(cb, 1L), error = identity)
  expect_s3_class(err, "zuffi_thread_error")
  expect_match(conditionMessage(err), "doubler", fixed = TRUE)
  expect_identical(fixture_calls(lib), calls + 1L)
  # the fixture's thread returned normally
  expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
  # once raised, calls work again; and on the main thread the callback runs
  expect_identical(lib$fx_cb_run(cb, 2L), 2L + 4L)
  expect_identical(ran, 2L)
})

test_that("the report is raised by the first call of any kind, once", {
  lib <- callback_lib()
  cb <- ffi_callback(function(x) x, "int (*)(int)")
  # zero, the default default
  expect_identical(lib$fx_cb_thread(cb, 9L), 0L)
  twice <- ffi_cast(ffi_dlsym(lib, "fx_twice"), "double (*)(double)")
  expect_error(twice(1), class = "zuffi_thread_error")
  expect_identical(twice(1), 2)
  # a call that would make a second report is itself the next call: it
  # raises the first and does not run
  first <- function(x) x
  calls <- fixture_calls(lib)
  expect_identical(lib$fx_cb_thread(ffi_callback(first, "int (*)(int)", default = 1L), 1L), 1L)
  expect_error(lib$fx_cb_thread(ffi_callback(function(x) x, "int (*)(int)", default = 2L), 1L), "first", class = "zuffi_thread_error")
  expect_identical(fixture_calls(lib), calls + 1L)
  expect_identical(lib$fx_twice(1), 2)
  # a variadic call checks too
  expect_identical(lib$fx_cb_thread(cb, 1L), 0L)
  expect_error(lib$fx_format("%d", ffi_arg(1L, "int")), class = "zuffi_thread_error")
  expect_identical(lib$fx_format("%d", ffi_arg(1L, "int")), "1")
})
