# Who frees what (design §4.4, D11): owned, r_owned and borrowed pointers,
# out-of-order use, ffi_close() under a live pointer, the collector's
# order, unwinding, forks and exit. The oracle is the fixture's own
# allocation counter: fx_live() blocks handed out and not freed, fx_freed()
# frees, each counted in C.

test_that("an owned pointer is freed once, by ffi_free(), and is then unusable", {
  skip_if_no_target()
  lib <- owning_lib()
  live <- lib$fx_live()
  freed <- lib$fx_freed()
  p <- lib$fx_alloc(16)
  expect_identical(lib$fx_live(), live + 1L)
  expect_identical(ffi_own(p, lib$fx_free), p)
  expect_identical(ptr_info(p)$own, "owned")
  expect_output(print(p), "(owned)", fixed = TRUE)
  ffi_free(p)
  expect_identical(lib$fx_live(), live)
  expect_identical(lib$fx_freed(), freed + 1L)
  expect_identical(ptr_info(p)$own, "freed")
  expect_output(print(p), "freed")
  # use after free, double free: R errors, and C is not called
  expect_refused(lib, lib$fx_free(p), "freed")
  expect_error(ffi_free(p), class = "zuffi_freed_error")
  expect_error(ffi_cast(p, "int *"), class = "zuffi_freed_error")
  expect_error(ffi_string(p), class = "zuffi_freed_error")
  expect_identical(lib$fx_freed(), freed + 1L)
  # a copy of the R object is the same pointer
  q <- lib$fx_alloc(4)
  ffi_own(q, lib$fx_free)
  q2 <- q
  ffi_free(q2)
  expect_error(ffi_free(q), class = "zuffi_freed_error")
  expect_identical(lib$fx_live(), live)
})

test_that("pointers derived from a freed one are unusable too", {
  skip_if_no_target()
  lib <- owning_lib()
  n <- ffi_new(lib, "fx_nested", p = list(s = 3L))
  inner <- n$p
  view <- ffi_cast(n, "char *")
  ffi_free(n)
  expect_error(inner$s, class = "zuffi_freed_error")
  expect_error(view[1], class = "zuffi_freed_error")
  expect_identical(ptr_info(inner)$own, "freed")
  expect_error(n$c, class = "zuffi_freed_error")
  expect_error(ffi_free(n), class = "zuffi_freed_error")
  # an owned parent
  o <- ffi_own(ffi_cast(lib$fx_alloc(8), "int *"), lib$fx_free)
  v <- ffi_cast(o, "char *")
  ffi_free(o)
  expect_error(v[1], class = "zuffi_freed_error")
})

test_that("only owned and r_owned pointers are freed, by the right function", {
  skip_if_no_target()
  lib <- owning_lib()
  p <- lib$fx_alloc(8)
  expect_error(ffi_free(p), class = "zuffi_type_error")
  o <- lib$fx_obj_new(3L)
  i <- ffi_cast(o, "int *")
  # the free function's argument type is checked like any other
  expect_error(ffi_own(i, lib$fx_obj_free), class = "zuffi_type_error")
  fx_declare(lib, "fx_two_args", "int", c(a = "void *", b = "void *"))
  expect_error(ffi_own(o, lib$fx_two_args), class = "zuffi_type_error")
  fx_declare(lib, "fx_live", "int")
  expect_error(ffi_own(o, lib$fx_live), class = "zuffi_type_error")
  expect_error(ffi_own(o, sum), class = "zuffi_type_error")
  expect_error(ffi_own(o, function(p) NULL), class = "zuffi_type_error")
  expect_error(ffi_own(o, "fx_obj_free"), class = "zuffi_type_error")
  expect_error(ffi_own(1L, lib$fx_obj_free), class = "zuffi_type_error")
  ffi_own(o, lib$fx_obj_free)
  expect_error(ffi_own(o, lib$fx_obj_free), class = "zuffi_type_error")
  expect_error(ffi_own(ffi_new(lib, "int"), lib$fx_free), class = "zuffi_type_error")
  ffi_free(o)
  lib$fx_free(p)
  # a free function in a closed library
  other <- fixture_lib()
  fx_declare(other, "fx_free", "void", c(p = "void *"))
  f <- other$fx_free
  ffi_close(other)
  p <- lib$fx_alloc(1)
  expect_error(ffi_own(p, f), class = "zuffi_type_error")
  lib$fx_free(p)
})

test_that("reads and writes stop at the known size: limit - 1, limit, limit + 1", {
  lib <- owning_lib()
  p <- ffi_new(lib, "uint8_t[16]", 1:16)
  expect_identical(p[15], 15L)
  expect_identical(p[16], 16L)
  expect_error(p[17], class = "zuffi_bounds_error")
  expect_error(p[17] <- 1L, class = "zuffi_bounds_error")
  expect_error(p[16:17], class = "zuffi_bounds_error")
  w <- ffi_cast(p, "int32_t *")
  expect_error(w[4], NA)
  expect_error(w[5], class = "zuffi_bounds_error")
  s <- ffi_cast(ffi_new(lib, "int"), "fx_pt *")
  expect_identical(s$x, 0L)
  expect_error(s$y, class = "zuffi_bounds_error")
  expect_error(s$y <- 1L, class = "zuffi_bounds_error")
  b <- ffi_cast(p, "char *")
  expect_length(ffi_string(b, n = 15, encoding = "raw"), 15L)
  expect_length(ffi_string(b, n = 16, encoding = "raw"), 16L)
  expect_error(ffi_string(b, n = 17), class = "zuffi_bounds_error")
})

test_that("an owned pointer collected is freed by its finaliser", {
  skip_if_no_target()
  lib <- owning_lib()
  live <- lib$fx_live()
  freed <- lib$fx_freed()
  local(ffi_own(lib$fx_alloc(32), lib$fx_free))
  gc()
  expect_identical(lib$fx_live(), live)
  expect_identical(lib$fx_freed(), freed + 1L)
})

test_that("ffi_owned() results are owned before anything can fail", {
  skip_if_no_target()
  lib <- owning_lib()
  fx_declare(lib, "fx_obj_new", "fx_obj *", c(v = "int"),
    annotate = list(.return = ffi_owned("fx_obj_free")))
  live <- lib$fx_live()
  o <- lib$fx_obj_new(5L)
  expect_identical(ptr_info(o)$own, "owned")
  expect_identical(lib$fx_obj_value(o), 5L)
  rm(o)
  gc()
  expect_identical(lib$fx_live(), live)
  # the free function must be declared before the call allocates anything
  fx_declare(lib, "fx_obj_new", "fx_obj *", c(v = "int"),
    annotate = list(.return = ffi_owned("fx_not_declared")))
  expect_refused(lib, lib$fx_obj_new(1L), "declare")
  expect_identical(lib$fx_live(), live)
  fx_declare(lib, "fx_obj_new", "fx_obj *", c(v = "int"),
    annotate = list(.return = ffi_owned("fx_live")))
  expect_refused(lib, lib$fx_obj_new(1L), "declare")
})

test_that("an error after the call leaves the owned result to its finaliser", {
  skip_if_no_target()
  # fx_obj_new_fill() allocates, and writes INT_MIN into the out buffer,
  # which R cannot hold: the call raises an error after the object exists.
  lib <- owning_lib()
  fx_declare(lib, "fx_obj_new_fill", "fx_obj *", c(v = "int", out = "int *", n = "int"),
    annotate = list(out = ffi_out(len = "n"), .return = ffi_owned("fx_obj_free")))
  live <- lib$fx_live()
  expect_error(lib$fx_obj_new_fill(1L, 3L), class = "zuffi_range_error")
  gc()
  expect_identical(lib$fx_live(), live)
})

test_that("ffi_close() refuses while an owned pointer needs the library (D11)", {
  skip_if_no_target()
  lib <- owning_lib()
  p <- ffi_own(lib$fx_alloc(8), lib$fx_free)
  expect_error(ffi_close(lib), class = "zuffi_busy_error")
  expect_identical(.Call(zuffi_lib_is_open, attr(lib, "handle")), TRUE)
  expect_identical(lib$fx_live() >= 1L, TRUE)
  ffi_free(p)
  expect_error(ffi_close(lib), NA)
  expect_error(lib$fx_live(), class = "zuffi_closed_error")
})

test_that("ffi_close() frees owned pointers nothing refers to, then closes", {
  skip_if_no_target()
  lib <- owning_lib()
  probe <- owning_lib()
  freed <- probe$fx_freed()
  local(ffi_own(lib$fx_alloc(8), lib$fx_free))
  expect_error(ffi_close(lib), NA)
  expect_identical(probe$fx_freed(), freed + 1L)
  # borrowed and r_owned pointers never hold a library open
  lib2 <- owning_lib()
  b <- lib2$fx_alloc(4)
  r <- ffi_new(lib2, "int")
  expect_error(ffi_close(lib2), NA)
  probe$fx_free(b)
})

test_that("the library outlives its handle while a pointer needs it", {
  skip_if_no_target()
  # the collector's order: the handle goes first, the pointer after, and
  # the free function still runs in a loaded library
  probe <- owning_lib()
  freed <- probe$fx_freed()
  make <- function() {
    lib <- ffi_dlopen(fixture_path())
    fx_declare(lib, "fx_alloc", "void *", c(n = "size_t"))
    fx_declare(lib, "fx_free", "void", c(p = "void *"))
    ffi_own(lib$fx_alloc(8), lib$fx_free)
  }
  p <- make()
  gc()
  expect_identical(ptr_info(p)$own, "owned")
  rm(p)
  gc()
  expect_identical(probe$fx_freed(), freed + 1L)
})

test_that("allocate, own and drop 10^5 times: every block freed, memory flat", {
  skip_if_no_target()
  lib <- owning_lib()
  n <- heavy(1e5, 1e3)
  live <- lib$fx_live()
  freed <- lib$fx_freed()
  alloc <- lib$fx_alloc
  free_fn <- lib$fx_free
  # R's heap, in cells: the first collection runs the finalisers, the
  # second frees what they leave
  heap <- function() {
    gc()
    sum(gc()[, 1])
  }
  for (i in seq_len(n)) ffi_own(alloc(64), free_fn)
  heap()
  h0 <- heap()
  # Two measured rounds: a leak grows the process in each, while R's heap
  # first filling to the threshold earlier tests left (covr's garbage
  # reaches it here) touches new pages once, in one round at most.
  r0 <- rss_bytes()
  for (i in seq_len(n)) ffi_own(alloc(64), free_fn)
  r1 <- rss_bytes()
  for (i in seq_len(n)) ffi_own(alloc(64), free_fn)
  h1 <- heap()
  r2 <- rss_bytes()
  expect_identical(lib$fx_live(), live)
  expect_identical(lib$fx_freed(), freed + as.integer(3 * n))
  # nothing of the 10^5 pointers stays in R's heap: a leak of one cell in
  # twenty pointers would show
  expect_lt(abs(h1 - h0), 5000)
  if (!is.na(r0) && n >= 1e5) {
    # A leak of 320 bytes a pointer would cross this bound in both rounds.
    expect_lt(min(r1 - r0, r2 - r1), 32 * 1024^2)
  }
  # and through ffi_owned() results
  fx_declare(lib, "fx_obj_new", "fx_obj *", c(v = "int"),
    annotate = list(.return = ffi_owned("fx_obj_free")))
  make <- lib$fx_obj_new
  for (i in seq_len(n / 10)) make(i)
  gc()
  expect_identical(lib$fx_live(), live)
})

test_that("a forked child frees nothing; the parent frees once", {
  skip_if_no_target()
  skip_on_os("windows") # no fork
  skip_if_not_installed("parallel")
  lib <- owning_lib()
  p <- ffi_own(lib$fx_alloc(8), lib$fx_free)
  freed <- lib$fx_freed()
  job <- parallel::mcparallel({
    rm(p)
    gc()
    c(lib$fx_freed(), lib$fx_live())
  })
  child <- parallel::mccollect(job)[[1]]
  expect_identical(child[[1]], freed)
  ffi_free(p)
  expect_identical(lib$fx_freed(), freed + 1L)
})

test_that("finalisers do not run at exit", {
  skip_if_no_target()
  lib <- installed_lib()
  skip_if(is.null(lib), "zuffi is not installed: run under R CMD check")
  marker <- withr::local_tempfile()
  script <- function(collect) {
    c(
      "library(zuffi)",
      sprintf("lib <- ffi_dlopen(%s)", deparse(fixture_path())),
      "ffi_cdef(lib, 'void *fx_alloc(size_t n); void fx_free_marked(void *p); void fx_mark_path(const char *path);')",
      sprintf("lib$fx_mark_path(%s)", deparse(marker)),
      "p <- ffi_own(lib$fx_alloc(8), lib$fx_free_marked)",
      if (collect) c("rm(p)", "invisible(gc())"),
      "cat('done\\n')"
    )
  }
  res <- run_child(lib, script(collect = FALSE))
  expect_identical(res$status, 0L, info = paste(res$output, collapse = "\n"))
  expect_true("done" %in% res$output)
  expect_false(file.exists(marker))
  # the control: collected before exit, the finaliser runs
  res <- run_child(lib, script(collect = TRUE))
  expect_identical(res$status, 0L, info = paste(res$output, collapse = "\n"))
  expect_true(file.exists(marker))
})

test_that("zuffi's shared object stays loaded while an owned pointer is alive", {
  skip_if_no_target()
  lib <- installed_lib()
  skip_if(is.null(lib), "zuffi is not installed: run under R CMD check")
  res <- run_child(lib, c(
    "library(zuffi)",
    sprintf("lib <- ffi_dlopen(%s)", deparse(fixture_path())),
    "ffi_cdef(lib, 'void *fx_alloc(size_t n); void fx_free(void *p); int fx_freed(void);')",
    "before <- lib$fx_freed()",
    "p <- ffi_own(lib$fx_alloc(8), lib$fx_free)",
    "unloadNamespace('zuffi')",
    "cat('dll:', 'zuffi' %in% names(getLoadedDLLs()), '\\n')",
    "rm(p)",
    "invisible(gc())",
    "cat('collected\\n')"
  ))
  expect_identical(res$status, 0L, info = paste(res$output, collapse = "\n"))
  expect_true("dll: TRUE " %in% res$output)
  expect_true("collected" %in% res$output)
})

test_that("a pointer restored from a saved session points nowhere, and says so", {
  lib <- owning_lib()
  p <- ffi_new(lib, "int", 3L)
  f <- withr::local_tempfile(fileext = ".rds")
  saveRDS(p, f)
  q <- readRDS(f)
  expect_error(q[1], class = "zuffi_closed_error")
  expect_error(ffi_free(q), class = "zuffi_closed_error")
  fx_declare(lib, "fx_addr", "uintptr_t", c(p = "const void *"))
  expect_refused(lib, lib$fx_addr(q), "closed")
})
