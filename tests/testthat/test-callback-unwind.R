# Jumps out of a callback (design D13): an error, an interrupt, a restart
# or any other R jump in a callback must not cross the fixture's frames.
# The oracle is the fixture's own record: each function that takes a
# callback counts itself entered on entry and returned just before it
# returns, so a jump across it leaves `returned` behind `entered`; and it
# logs the value each callback returned to it.

test_that("an error in a callback reaches its handler after the call returns", {
  lib <- callback_lib()
  ran <- integer()
  cb <- ffi_callback(function(i) {
    ran <<- c(ran, i)
    if (i == 2L) stop("boom ", i)
    i * 10L
  }, "int (*)(int)", default = -1L)
  before <- cb_frames(lib)
  err <- tryCatch(lib$fx_cb_run(cb, 5L), error = function(e) e)
  expect_identical(conditionMessage(err), "boom 2")
  expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
  # the failing callback and every later one returned default, without
  # running R
  expect_identical(cb_log(lib), c(10L, -1L, -1L, -1L, -1L))
  expect_identical(ran, 1:2)
  # the next call runs every callback again
  ran <- integer()
  expect_identical(lib$fx_cb_run(ffi_callback(function(i) i, "int (*)(int)"), 3L), 6L)
  expect_identical(lib$fx_cb_run(cb, 1L), 10L)
  expect_identical(ran, 1L)
})

test_that("the error keeps its class and its call", {
  lib <- callback_lib()
  cb <- ffi_callback(function(i) {
    rlang_like <- structure(
      class = c("my_error", "error", "condition"),
      list(message = "mine", call = quote(f(i)), data = 42)
    )
    stop(rlang_like)
  }, "int (*)(int)")
  err <- tryCatch(lib$fx_cb_run(cb, 2L), my_error = function(e) e)
  expect_s3_class(err, "my_error")
  expect_identical(err$data, 42)
  expect_identical(err$call, quote(f(i)))
})

test_that("an interrupt in a callback reaches its handler after the call returns", {
  lib <- callback_lib()
  cb <- ffi_callback(function(i) {
    if (i == 3L) signalCondition(structure(class = c("interrupt", "condition"), list()))
    i
  }, "int (*)(int)", default = 99L)
  before <- cb_frames(lib)
  got <- tryCatch(lib$fx_cb_run(cb, 4L), interrupt = function(e) "interrupted")
  expect_identical(got, "interrupted")
  expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
  expect_identical(cb_log(lib), c(1L, 2L, 99L, 99L))
})

test_that("a real interrupt in a callback leaves R and the library sound", {
  skip_if_no_target()
  skip_on_os("windows") # no SIGINT to send to oneself
  rlib <- installed_lib()
  skip_if(is.null(rlib), "zuffi is not installed: run under R CMD check")
  res <- run_child(rlib, c(
    "library(zuffi)",
    sprintf("lib <- ffi_dlopen(%s)", deparse(fixture_path())),
    "ffi_cdef(lib, 'int fx_cb_run(int (*f)(int), int n); int fx_cb_frames(int which); int fx_cb_logged(int i);')",
    "cb <- ffi_callback(function(i) {",
    "  if (i == 2L) { tools::pskill(Sys.getpid(), tools::SIGINT); Sys.sleep(5) }",
    "  i",
    "}, 'int (*)(int)', default = -7L)",
    "got <- withCallingHandlers(",
    "  tryCatch(lib$fx_cb_run(cb, 4L), interrupt = function(e) 'interrupted'),",
    "  interrupt = function(e) cat('seen\\n'))",
    "cat('got', got, '\\n')",
    "cat('frames', lib$fx_cb_frames(0L), lib$fx_cb_frames(1L), '\\n')",
    "cat('log', vapply(0:3, lib$fx_cb_logged, 0L), '\\n')",
    "cat('after', lib$fx_cb_run(ffi_callback(function(i) i, 'int (*)(int)'), 3L), '\\n')"
  ))
  out <- paste(res$output, collapse = "\n")
  expect_identical(res$status, 0L, info = out)
  expect_true("got interrupted " %in% res$output, info = out)
  expect_true("frames 1 1 " %in% res$output, info = out)
  expect_true("log 1 -7 -7 -7 " %in% res$output, info = out)
  expect_true("after 6 " %in% res$output, info = out)
})

test_that("a restart invoked in a callback is taken after the call returns", {
  lib <- callback_lib()
  cb <- ffi_callback(function(i) {
    if (i == 2L) invokeRestart("skip", i)
    i
  }, "int (*)(int)", default = 0L)
  before <- cb_frames(lib)
  got <- withRestarts(lib$fx_cb_run(cb, 3L), skip = function(i) paste("skipped at", i))
  expect_identical(got, "skipped at 2")
  expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
  expect_identical(cb_log(lib), c(1L, 0L, 0L))
  # a muffled warning is a restart too, and returns to the callback, which
  # carries on: no jump leaves it
  quiet <- ffi_callback(function(i) {
    warning("w")
    i
  }, "int (*)(int)")
  got <- withCallingHandlers(lib$fx_cb_run(quiet, 3L), warning = function(w) invokeRestart("muffleWarning"))
  expect_identical(got, 6L)
})

test_that("a continuation and a return from an enclosing function are jumps too", {
  lib <- callback_lib()
  before <- cb_frames(lib)
  got <- callCC(function(k) {
    lib$fx_cb_run(ffi_callback(function(i) if (i == 2L) k("escaped") else i, "int (*)(int)"), 3L)
  })
  expect_identical(got, "escaped")
  expect_identical(cb_log(lib), c(1L, 0L, 0L))
  # return() evaluated in the function that made the call
  f <- function() {
    env <- environment()
    lib$fx_cb_run(ffi_callback(function(i) {
      if (i == 1L) do.call(return, list("returned"), envir = env)
      i
    }, "int (*)(int)"), 3L)
    "not reached"
  }
  expect_identical(f(), "returned")
  expect_identical(cb_frames(lib) - before, c(entered = 2L, returned = 2L))
})

test_that("a warning made an error by options(warn = 2) is an error like any other", {
  lib <- callback_lib()
  withr::local_options(warn = 2)
  cb <- ffi_callback(function(i) {
    if (i == 2L) warning("careful")
    i
  }, "int (*)(int)", default = -3L)
  before <- cb_frames(lib)
  expect_error(lib$fx_cb_run(cb, 3L), "careful")
  expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
  expect_identical(cb_log(lib), c(1L, -3L, -3L))
})

test_that("nested calls: each failure surfaces after its own call returns", {
  lib <- callback_lib()
  inner <- ffi_callback(function(i) if (i == 2L) stop("inner") else i, "int (*)(int)", default = -2L)
  # caught inside the outer callback: the outer call goes on
  outer <- ffi_callback(function(i) {
    tryCatch(lib$fx_cb_run(inner, 3L), error = function(e) 100L) + i
  }, "int (*)(int)", default = -1L)
  before <- cb_frames(lib)
  expect_identical(lib$fx_cb_run(outer, 2L), (100L + 1L) + (100L + 2L))
  expect_identical(cb_frames(lib) - before, c(entered = 3L, returned = 3L))
  # not caught: the inner error ends the outer callback, whose call returns
  # default for the rest and then raises it
  outer2 <- ffi_callback(function(i) lib$fx_cb_run(inner, 3L) + i, "int (*)(int)", default = -1L)
  before <- cb_frames(lib)
  expect_error(lib$fx_cb_run(outer2, 3L), "inner")
  expect_identical(cb_frames(lib) - before, c(entered = 2L, returned = 2L))
  # the log is the fixture's, shared by both levels: the inner call logged
  # 1 and its default twice, then the outer call its default three times,
  # without running R again (no second inner call)
  expect_identical(cb_log(lib), c(1L, -2L, -2L, -1L, -1L, -1L))
})

test_that("a pointer the failed call returned is owned and freed", {
  lib <- callback_lib()
  ffi_cdef(lib, "void *fx_cb_alloc(int (*f)(int), size_t n);",
    annotate = list(fx_cb_alloc = list(.return = ffi_owned("fx_free")))
  )
  live <- lib$fx_live()
  cb <- ffi_callback(function(i) stop("late"), "int (*)(int)")
  expect_error(lib$fx_cb_alloc(cb, 16), "late")
  gc()
  expect_identical(lib$fx_live(), live)
  # and without the annotation, it is the library's, as any result
  ok <- lib$fx_cb_alloc(ffi_callback(function(i) i, "int (*)(int)"), 16)
  expect_identical(lib$fx_live(), live + 1L)
  rm(ok)
  gc()
  expect_identical(lib$fx_live(), live)
})

test_that("a callback failing outside any call warns and returns default", {
  lib <- callback_lib()
  ffi_cdef(lib, "void fx_free_calling(void *p);")
  bad <- ffi_callback(function(x) stop("from a free function"), "int (*)(int)", lib = lib, default = -5L)
  lib$fx_cb_store(bad)
  p <- ffi_own(lib$fx_alloc(8), lib$fx_free_calling)
  live <- lib$fx_live()
  expect_warning(ffi_free(p), class = "zuffi_callback_warning")
  expect_identical(lib$fx_cb_last_value(), -5L)
  expect_identical(lib$fx_live(), live - 1L)
  # a restart outside any call is dropped: nowhere to take it
  jumper <- ffi_callback(function(x) invokeRestart("away"), "int (*)(int)", lib = lib, default = -6L)
  lib$fx_cb_store(jumper)
  p <- ffi_own(lib$fx_alloc(8), lib$fx_free_calling)
  got <- withRestarts({
    expect_no_warning(ffi_free(p))
    "stayed"
  }, away = function() "went")
  expect_identical(got, "stayed")
  expect_identical(lib$fx_cb_last_value(), -6L)
  # one that works returns its value
  lib$fx_cb_store(ffi_callback(function(x) x * 3L, "int (*)(int)", lib = lib))
  ffi_free(ffi_own(lib$fx_alloc(8), lib$fx_free_calling))
  expect_identical(lib$fx_cb_last_value(), 21L)
  # and from a finaliser (where R prints any warning at top level, out of
  # reach of handlers)
  lib$fx_cb_store(ffi_callback(function(x) x * 5L, "int (*)(int)", lib = lib))
  local(ffi_own(lib$fx_alloc(8), lib$fx_free_calling))
  gc()
  expect_identical(lib$fx_cb_last_value(), 35L)
  expect_identical(lib$fx_live(), live - 1L)
  lib$fx_cb_store(NULL)
})

test_that("a free function's failing callback, run inside another callback, warns and leaves the call alone (#71)", {
  # A free function called while a foreign call's frame is current (by
  # ffi_free() or a finaliser in a callback's R code) has no frame of its
  # own: the callback it reaches runs outside any call. Oracles: the
  # fixture's frame counters and its log of what each call of the outer
  # callback returned, the value fx_free_calling() received, its block
  # counter, and the classes of the conditions.
  lib <- callback_lib()
  ffi_cdef(lib, "void fx_free_calling(void *p);")
  withr::defer(lib$fx_cb_store(NULL))
  bad <- ffi_callback(function(x) stop("from a free function"), "int (*)(int)", lib = lib, default = -5L)
  lib$fx_cb_store(bad)
  live <- lib$fx_live()
  ps <- lapply(1:3, function(i) ffi_own(lib$fx_alloc(8), lib$fx_free_calling))
  warned <- character()
  outer <- ffi_callback(function(i) {
    withCallingHandlers(ffi_free(ps[[i]]), zuffi_callback_warning = function(w) {
      warned <<- c(warned, class(w)[[1]])
      invokeRestart("muffleWarning")
    })
    i * 10L
  }, "int (*)(int)")
  before <- cb_frames(lib)
  expect_identical(lib$fx_cb_run(outer, 3L), 60L)
  expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
  expect_identical(cb_log(lib), c(10L, 20L, 30L))
  expect_identical(warned, rep("zuffi_callback_warning", 3))
  expect_identical(lib$fx_cb_last_value(), -5L)
  expect_identical(lib$fx_live(), live)
  # the outer callback's own error is the one the call raises
  p <- ffi_own(lib$fx_alloc(8), lib$fx_free_calling)
  failing <- ffi_callback(function(i) {
    suppressWarnings(ffi_free(p))
    stop(structure(class = c("zuffi_test_outer", "error", "condition"), list(message = "outer", call = NULL)))
  }, "int (*)(int)", default = -1L)
  expect_error(lib$fx_cb_run(failing, 2L), class = "zuffi_test_outer")
  expect_identical(cb_log(lib), c(-1L, -1L))
  # from a finaliser the collector runs inside the outer callback
  lib$fx_cb_store(ffi_callback(function(x) x * 5L, "int (*)(int)", lib = lib))
  local(ffi_own(lib$fx_alloc(8), lib$fx_free_calling))
  collecting <- ffi_callback(function(i) {
    gc()
    i
  }, "int (*)(int)")
  expect_identical(lib$fx_cb_run(collecting, 2L), 3L)
  expect_identical(lib$fx_cb_last_value(), 35L)
  expect_identical(lib$fx_live(), live)
})

test_that("a UniFFI helper's failing callback, run inside another callback, warns and leaves the call alone (#71)", {
  # rustbuffer_free() of the mock calls its hook (zmock_set_free_hook()):
  # the callback runs outside any call. Oracles: the fixture's frame
  # counters and log, the value the mock's hook received, and the mock's
  # buffer counter.
  lib <- mock_lib()
  crate <- mock_crate(lib)
  ffi_cdef(lib, "void zmock_set_free_hook(int (*f)(int)); int32_t zmock_free_hook_last(void);
                 int fx_cb_run(int (*f)(int), int n); int fx_cb_frames(int which); int fx_cb_logged(int i);")
  withr::defer(lib$zmock_set_free_hook(NULL))
  hook <- ffi_callback(function(x) stop("from rustbuffer_free"), "int (*)(int)", lib = lib, default = -7L)
  lib$zmock_set_free_hook(hook)
  live <- lib$zmock_live_buffers()
  warned <- 0L
  outer <- ffi_callback(function(i) {
    v <- withCallingHandlers(lifted(crate, "string", h("6869")), zuffi_callback_warning = function(w) {
      warned <<- warned + 1L
      invokeRestart("muffleWarning")
    })
    i + nchar(v)
  }, "int (*)(int)")
  before <- cb_frames(lib)
  expect_identical(lib$fx_cb_run(outer, 2L), 7L)
  expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
  expect_identical(cb_log(lib), c(3L, 4L))
  expect_identical(warned, 2L)
  expect_identical(lib$zmock_free_hook_last(), -7L)
  expect_identical(lib$zmock_live_buffers(), live)
})

test_that("a callback with nowhere to hold a jump returns default, and the call raises after it returns", {
  # #41. A callback holds a continuation token for its depth, reserved by
  # the foreign call around it; callbacks nested through free functions
  # (ffi_free(), which reserves none) run out of tokens, and the one past
  # the last does not run R. It returns its default, and the call around
  # it raises once it has returned. Oracles: the fixture's frame counters
  # (no jump crossed fx_cb_run()), and the value the fixture's
  # fx_free_calling() received from the callback that could not run.
  lib <- callback_lib()
  ffi_cdef(lib, "void fx_free_calling(void *p);")
  live <- lib$fx_live()
  cap <- 256L
  ps <- lapply(seq_len(cap + 1L), function(i) ffi_own(lib$fx_alloc(8), lib$fx_free_calling))
  levels <- 0L
  seen <- integer()
  nested <- ffi_callback(function(x) {
    levels <<- levels + 1L
    k <- levels
    if (k <= cap) {
      ffi_free(ps[[k + 1L]])
      # what the callback this one's free function called gave it
      seen[[k]] <<- lib$fx_cb_last_value()
    }
    x + k
  }, "int (*)(int)", lib = lib, default = -9L)
  lib$fx_cb_store(nested)
  starter <- ffi_callback(function(i) {
    ffi_free(ps[[1L]])
    i
  }, "int (*)(int)")
  before <- cb_frames(lib)
  expect_error(lib$fx_cb_run(starter, 1L), "could not run R code here", class = "zuffi_callback_error")
  expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
  # nesting stopped where the tokens did, short of the cap, and the
  # deepest callback that ran R got the default from the one that did not
  expect_lt(levels, cap)
  expect_identical(seen[[levels]], -9L)
  expect_identical(seen[-levels], 7L + seq_len(levels - 1L) + 1L)
  lib$fx_cb_store(NULL)
  # the next call runs its callbacks
  expect_identical(lib$fx_cb_run(ffi_callback(function(i) i * 2L, "int (*)(int)"), 3L), 12L)
  rm(ps)
  gc()
  expect_identical(lib$fx_live(), live)
})

test_that("many failing calls in a row leave nothing behind", {
  lib <- callback_lib()
  cb <- ffi_callback(function(i) stop("again"), "int (*)(int)")
  before <- cb_frames(lib)
  n <- heavy(200L, 10L)
  for (k in seq_len(n)) expect_error(lib$fx_cb_run(cb, 2L), "again")
  expect_identical(cb_frames(lib) - before, c(entered = n, returned = n))
  # deep nesting, each level failing through the one above
  depth <- heavy(20L, 5L)
  nest <- NULL
  nest <- ffi_callback(function(i) {
    level <<- level + 1L
    if (level >= depth) stop("bottom")
    lib$fx_cb_run(nest, 1L)
  }, "int (*)(int)")
  level <- 0L
  before <- cb_frames(lib)
  expect_error(lib$fx_cb_run(nest, 1L), "bottom")
  expect_identical(cb_frames(lib) - before, c(entered = depth, returned = depth))
})
