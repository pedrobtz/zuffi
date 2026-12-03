# The fixture with its types and every function declared from the plain
# header its compiler checked (src/fixture/zuffi_fixture_cdef.h), for the
# callback tests.
callback_lib <- function(env = parent.frame()) {
  lib <- typed_fixture(env = env)
  ffi_cdef(lib, fixture_header("zuffi_fixture_cdef.h"))
  lib
}

# x sorted by the fixture's qsort() with comparator `cmp`, in a C array.
cb_sort <- function(lib, x, cmp) {
  a <- ffi_new(lib, sprintf("double[%d]", length(x)), x)
  lib$fx_qsort(a, length(x), 8, cmp)
  a[]
}

# The fixture's frame counters: functions that take a callback count
# themselves entered on entry, and returned just before they return. A jump
# across a fixture frame leaves `returned` behind `entered`.
cb_frames <- function(lib) {
  c(entered = lib$fx_cb_frames(0L), returned = lib$fx_cb_frames(1L))
}

# What fx_cb_run() logged: the value each call of its callback returned to
# the fixture, as the fixture received it.
cb_log <- function(lib) {
  n <- lib$fx_cb_frames(2L)
  vapply(seq_len(n) - 1L, lib$fx_cb_logged, 0L)
}

# A comparator of two doubles behind `const void *`, as qsort() calls it.
double_cmp <- function(a, b) {
  x <- ffi_cast(a, "double *")[1]
  y <- ffi_cast(b, "double *")[1]
  (x > y) - (x < y)
}

# How many callbacks and other objects with a finaliser are alive, once
# what earlier tests left behind has been collected.
live_finalisers <- function() {
  gc()
  .Call(zuffi_live_finalisers)
}

# Fault injection: closures cannot be allocated until the calling test ends.
local_closure_failure <- function(env = parent.frame()) {
  old <- .Call(zuffi_test_closure_fail, TRUE)
  withr::defer(.Call(zuffi_test_closure_fail, old), envir = env)
}
