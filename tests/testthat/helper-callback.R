# The fixture with its types and the functions the callback tests call,
# declared from the plain header its compiler checked
# (src/fixture/zuffi_fixture_cdef.h). Only those lines, and the types
# only when asked: reading them all in every test is most of these files'
# time under gctorture.
# `types = TRUE` declares the fixture's types as well, and the functions
# that use them (fx_pt, enum fx_color).
callback_lib <- function(types = FALSE, env = parent.frame()) {
  skip_if_no_target()
  lib <- if (types) typed_fixture(env = env) else fixture_lib(env = env)
  h <- strsplit(fixture_header("zuffi_fixture_cdef.h"), "\n", fixed = TRUE)[[1]]
  want <- "[ *](fx_cb_[a-z0-9_]+|fx_qsort|fx_alloc|fx_free|fx_free_calling|fx_live|fx_twice|fx_call_count|fx_format)\\("
  h <- grep(want, h, value = TRUE)
  if (!types) h <- grep("fx_pt|fx_color", h, value = TRUE, invert = TRUE)
  ffi_cdef(lib, h)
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

# Callbacks that answer -1, kept alive in a list: made after one was freed,
# one of them takes its closure, so a library calling the freed pointer
# reaches -1 rather than what it stored (#57).
closure_churn <- function(n = 10L) {
  lapply(seq_len(n), function(i) ffi_callback(function(x) -1L, "int (*)(int)"))
}

# Fault injection: closures cannot be allocated until the calling test ends.
local_closure_failure <- function(env = parent.frame()) {
  old <- .Call(zuffi_test_closure_fail, TRUE)
  withr::defer(.Call(zuffi_test_closure_fail, old), envir = env)
}
