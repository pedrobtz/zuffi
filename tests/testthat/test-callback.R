# ffi_callback() (design §4.5): R functions as C function pointers. The
# oracles are base R's order(), the fixture's own arithmetic on what the
# callback returned compared with the leg's compiler (fx_<id>_xor through
# zuffi_test.c), and the fixture's counters.

test_that("libffi's C and assembly agree on CET, so trampolines line up (#68)", {
  # Under CFLAGS += -fcf-protection (CRAN's fedora-gcc flags) only the C
  # side saw __CET__, and every callback jumped into the trampolines' data.
  cet <- .Call(zuffi_test_cet)
  skip_if(is.null(cet), "no x86-64 System V assembly on this platform")
  expect_identical(cet[[2]], cet[[1]])
})

test_that("qsort with an R comparator sorts as order() does", {
  withr::local_seed(20261203)
  lib <- callback_lib()
  cmp <- ffi_callback(double_cmp, "int (*)(const void *, const void *)")
  n <- heavy(400L, 16L)
  # ties, negatives, zero and both infinities
  x <- c(sample(c(-3, -0.5, 0, 0.5, 3), n / 2, replace = TRUE), stats::rnorm(n / 2), -Inf, Inf)
  before <- cb_frames(lib)
  expect_identical(cb_sort(lib, x, cmp), x[order(x)])
  expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
  # descending, through a second comparator
  desc <- ffi_callback(function(a, b) double_cmp(b, a), "int (*)(const void *, const void *)")
  expect_identical(cb_sort(lib, x, desc), x[order(x, decreasing = TRUE)])
})

test_that("qsort sorts records by a key, as order() does", {
  withr::local_seed(20261204)
  lib <- callback_lib(types = TRUE)
  n <- heavy(60L, 6L)
  keys <- sample(-50:50, n, replace = TRUE)
  pts <- ffi_new(lib, sprintf("fx_pt[%d]", n))
  for (i in seq_len(n)) pts[i] <- list(x = keys[[i]], y = i)
  by_x <- ffi_callback(function(a, b) {
    p <- ffi_cast(a, "fx_pt *")
    q <- ffi_cast(b, "fx_pt *")
    # ties broken by y, the original position, so the order is total
    k <- (p$x > q$x) - (p$x < q$x)
    if (k != 0L) k else (p$y > q$y) - (p$y < q$y)
  }, "int (*)(const void *, const void *)", lib = lib) # its pointers read lib's types
  lib$fx_qsort(pts, n, ffi_sizeof(lib, "fx_pt"), by_x)
  got <- vapply(seq_len(n), function(i) pts[i]$y, 0L)
  expect_identical(got, order(keys))
})

test_that("every integer type crosses into and out of a callback exactly", {
  # Oracle: the callback sees the values given to the call, and the fixture
  # returns what the callback returned xor a, which must equal fx_<id>_xor()
  # called directly by the leg's compiler.
  withr::local_seed(20261205)
  lib <- callback_lib()
  for (k in seq_len(nrow(types <- fixture_int_types()))) {
    t <- types[k, ]
    kind <- type_kind(t$type)
    f <- get(paste0("fx_cb_", t$id), envir = lib)
    seen <- NULL
    cb <- ffi_callback(function(a, b) {
      seen <<- list(a, b)
      b
    }, sprintf("%s (*)(%s, %s)", t$type, t$type, t$type))
    v <- xor_values(int_limits(t$size, t$signed), t$size, t$signed, kind, n = heavy(8, 0))
    # under the memory checks, the limits and zero only (v starts with the
    # lowest value and ends, without the sample, with the highest)
    v <- heavy(v, unique(c(v[[1]], "0", v[[length(v)]])))
    # one comparison per type, of every case as text, so that the memory
    # checks spend their time in the calls rather than in testthat
    want <- got <- character()
    for (a in v) {
      b <- sample(v, 1)
      w <- oracle_xor(t$id, a, b)
      if (kind == "int" && w == "-2147483648") next # NA in R
      if (kind == "wide" && abs(as.numeric(w)) >= 2^53) next # not exact as a double
      r <- f(cb, as_r(a, kind), as_r(b, kind))
      want <- c(want, paste(a, b, w, if (kind == "int") "integer" else "double"))
      got <- c(got, paste(dec(seen[[1]]), dec(seen[[2]]), dec(r), typeof(seen[[1]])))
    }
    expect_identical(got, want, info = t$type)
  }
})

test_that("floats, doubles, bools, strings, pointers, structs and enums cross both ways", {
  lib <- callback_lib(types = TRUE)
  # double: what the callback returns, times 2, plus b, in C
  dcb <- ffi_callback(function(a, b) a - b, "double (*)(double, double)")
  for (p in list(c(1.5, -0.25), c(2^60, 2^-30), c(-Inf, 1), c(0, -0))) {
    expect_identical(lib$fx_cb_double(dcb, p[[1]], p[[2]]), (p[[1]] - p[[2]]) * 2 + p[[2]])
  }
  expect_true(is.nan(lib$fx_cb_double(dcb, NaN, 1)))
  # float: values a float holds exactly
  fcb <- ffi_callback(function(a, b) a + b, "float (*)(float, float)")
  expect_identical(lib$fx_cb_float(fcb, 0.5, -1.25), (0.5 + -1.25) * 2 + -1.25)
  # bool: C gets the callback's result and compares it with a
  bcb <- ffi_callback(function(a, b) a && b, "bool (*)(bool, bool)")
  for (a in c(TRUE, FALSE)) for (b in c(TRUE, FALSE)) {
    expect_identical(lib$fx_cb_bool(bcb, a, b), xor(a && b, a))
  }
  # const char *: C hashes the string it received; the oracle hashes the
  # same bytes, compiled directly
  got <- NULL
  scb <- ffi_callback(function(s) {
    got <<- s
    if (is.null(s)) NULL else paste0(s, "!")
  }, "const char *(*)(const char *)")
  s <- "h\u00e9llo \u20ac"
  expect_identical(
    format(lib$fx_cb_string(scb, s), scientific = FALSE),
    .Call(zuffi_test_hash, charToRaw(enc2utf8(paste0(s, "!"))))
  )
  expect_identical(got, s)
  expect_identical(Encoding(got), "UTF-8")
  expect_identical(lib$fx_cb_string(scb, NULL), 0)
  expect_null(got)
  # a string result with a class reaches C as its string (#51)
  gcb <- ffi_callback(
    function(s) structure(paste0(s, "!"), class = c("glue", "character")),
    "const char *(*)(const char *)"
  )
  expect_identical(
    format(lib$fx_cb_string(gcb, s), scientific = FALSE),
    .Call(zuffi_test_hash, charToRaw(enc2utf8(paste0(s, "!"))))
  )
  # a string in another encoding reaches C as UTF-8
  latin <- iconv("h\u00e9llo", "UTF-8", "latin1")
  expect_identical(Encoding(latin), "latin1")
  lcb <- ffi_callback(function(s) latin, "const char *(*)(const char *)")
  expect_identical(
    format(lib$fx_cb_string(lcb, "x"), scientific = FALSE),
    .Call(zuffi_test_hash, charToRaw("h\u00e9llo"))
  )
  # void *: the same address both ways
  p <- ffi_new(lib, "int[4]")
  pcb <- ffi_callback(function(q) {
    got <<- q
    q
  }, "void *(*)(void *)")
  r <- lib$fx_cb_ptr(pcb, p)
  expect_identical(.Call(zuffi_ptr_addr_num, got), .Call(zuffi_ptr_addr_num, p))
  expect_identical(.Call(zuffi_ptr_addr_num, r), .Call(zuffi_ptr_addr_num, p))
  expect_identical(ptr_info(got)$own, "borrowed")
  expect_null(lib$fx_cb_ptr(pcb, NULL))
  # a struct by value: a copy in, a named list out; C adds 1000 to x
  stcb <- ffi_callback(function(q, k) {
    got <<- list(q$x, q$y, k, ptr_info(q)$own)
    list(x = q$x + k, y = q$y * k)
  }, "fx_pt (*)(fx_pt, int)", lib = lib)
  r <- lib$fx_cb_pt(stcb, list(x = 1L, y = 2L), 5L)
  expect_identical(got, list(1L, 2L, 5L, "r_owned"))
  expect_identical(c(r$x, r$y), c(1006L, 10L))
  # ... or a zuffi_ptr to one
  stcb2 <- ffi_callback(function(q, k) q, "fx_pt (*)(fx_pt, int)", lib = lib)
  r <- lib$fx_cb_pt(stcb2, list(x = 3L, y = 4L), 0L)
  expect_identical(c(r$x, r$y), c(1003L, 4L))
  # enums: a zuffi_enum in, a name or a number out
  ecb <- ffi_callback(function(c) {
    got <<- c
    if (c == 0L) "FX_BLUE" else 4L
  }, "enum fx_color (*)(enum fx_color)", lib = lib)
  r <- lib$fx_cb_color(ecb, "FX_RED")
  expect_s3_class(got, "zuffi_enum")
  expect_identical(format(got), "FX_RED")
  expect_identical(as.integer(unclass(r)), 5L)
  expect_identical(as.integer(unclass(lib$fx_cb_color(ecb, 5L))), 4L)
})

test_that("a value the callback cannot convert is an error after the call", {
  lib <- callback_lib()
  ran <- 0L
  big <- ffi_callback(function(x) {
    ran <<- ran + 1L
    x
  }, "int64_t (*)(int64_t)")
  before <- cb_frames(lib)
  # 2^53 + 1 reaches R as no double can hold it: a range error, raised once
  # the fixture has returned
  expect_error(lib$fx_cb_big(big), class = "zuffi_range_error")
  expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
  expect_identical(ran, 0L)
  # results R cannot give C: the wrong type, out of range, NA
  for (bad in list("a", 2147483648, NA_integer_, 1:2, NULL)) {
    cb <- ffi_callback(function(i) bad, "int (*)(int)", default = -9L)
    before <- cb_frames(lib)
    expect_error(lib$fx_cb_run(cb, 3L), class = "zuffi_error")
    expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
    expect_identical(cb_log(lib), c(-9L, -9L, -9L))
  }
  # the result's range: 255 crosses, 256 and -1 do not
  for (v in c(255L, 256L, -1L)) {
    ucb <- ffi_callback(function(a, b) v, "unsigned char (*)(unsigned char, unsigned char)")
    if (v == 255L) {
      expect_identical(lib$fx_cb_uchar(ucb, 0L, 0L), 255L)
    } else {
      expect_error(lib$fx_cb_uchar(ucb, 0L, 0L), class = "zuffi_range_error")
    }
  }
})

test_that("default is the value a failed callback returns, checked as a result is", {
  lib <- callback_lib(types = TRUE)
  cb <- ffi_callback(function(i) if (i > 1L) stop("no") else i, "int (*)(int)", default = 7L)
  expect_error(lib$fx_cb_run(cb, 3L), "no")
  expect_identical(cb_log(lib), c(1L, 7L, 7L))
  # the zero of the type when not given
  cb0 <- ffi_callback(function(i) stop("no"), "int (*)(int)")
  expect_error(lib$fx_cb_run(cb0, 2L), "no")
  expect_identical(cb_log(lib), c(0L, 0L))
  # limits of the result type: limit, limit + 1, and below the lowest
  expect_s3_class(ffi_callback(identity, "unsigned char (*)(int)", default = 255L), "zuffi_callback")
  expect_error(ffi_callback(identity, "unsigned char (*)(int)", default = 256L), class = "zuffi_range_error")
  expect_error(ffi_callback(identity, "unsigned char (*)(int)", default = -1L), class = "zuffi_range_error")
  expect_error(ffi_callback(identity, "int (*)(int)", default = NA_integer_), class = "zuffi_type_error")
  expect_error(ffi_callback(identity, "int (*)(int)", default = "a"), class = "zuffi_type_error")
  expect_error(ffi_callback(identity, "int (*)(int)", default = 1:2), class = "zuffi_type_error")
  expect_error(ffi_callback(identity, "void (*)(int)", default = 0L), class = "zuffi_type_error")
  expect_error(ffi_callback(identity, "void *(*)(int)", default = 1L), class = "zuffi_type_error")
  expect_error(ffi_callback(identity, "double (*)(int)", default = 1L), class = "zuffi_type_error")
  expect_s3_class(ffi_callback(identity, "enum fx_color (*)(int)", lib = lib, default = "FX_BLUE"), "zuffi_callback")
  expect_error(ffi_callback(identity, "enum fx_color (*)(int)", lib = lib, default = "FX_PINK"), class = "zuffi_type_error")
})

test_that("ffi_callback() refuses what it cannot make, with the reason", {
  lib <- callback_lib(types = TRUE)
  expect_error(ffi_callback(1, "int (*)(int)"), class = "zuffi_type_error")
  expect_error(ffi_callback(identity, "int"), "not a pointer to a function", class = "zuffi_declare_error")
  expect_error(ffi_callback(identity, "int (*)(int"), class = "zuffi_declare_error")
  expect_error(ffi_callback(identity, NA_character_), class = "zuffi_declare_error")
  expect_error(ffi_callback(identity, c("int (*)(int)", "int (*)(int)")), class = "zuffi_declare_error")
  expect_error(ffi_callback(identity, "int (*)(int, ...)"), "variadic", class = "zuffi_unsupported_error")
  expect_error(ffi_callback(identity, "long double (*)(int)"), class = "zuffi_unsupported_error")
  expect_error(ffi_callback(identity, "int (*)(long double)"), class = "zuffi_unsupported_error")
  expect_error(ffi_callback(identity, "int (*)(struct nope)"), class = "zuffi_unsupported_error")
  expect_error(ffi_callback(identity, "int (*)(fx_pt)"), class = "zuffi_declare_error") # no lib: no fx_pt
  expect_error(ffi_callback(identity, "int (*)(fx_packed)", lib = lib), class = "zuffi_unsupported_error")
  expect_error(ffi_callback(identity, "int (*)(int)", lib = list()), class = "zuffi_type_error")
  closed <- ffi_dlopen(fixture_path())
  ffi_close(closed)
  expect_error(ffi_callback(identity, "int (*)(int)", lib = closed), class = "zuffi_closed_error")
})

test_that("a function type, a typedef and named parameters are read as C reads them", {
  lib <- callback_lib()
  ffi_cdef(lib, "typedef int (*fx_cb_fn)(int); typedef int fx_cb_ft(int);")
  for (type in c("fx_cb_fn", "fx_cb_ft *", "int (*)(int x)", "int(*)(int)", "int (*const)(int)")) {
    cb <- ffi_callback(function(x) x + 1L, type, lib = lib)
    expect_identical(ptr_info(cb)$type, "int (*)(int)", info = type)
    expect_identical(lib$fx_cb_run(cb, 3L), 2L + 3L + 4L, info = type)
  }
  expect_identical(ptr_info(ffi_callback(function() NULL, "void (*)(void)"))$type, "void (*)(void)")
  expect_identical(ptr_info(ffi_callback(function() NULL, "void (*)()"))$type, "void (*)(void)")
})

test_that("a callback kept by its library outlives ffi_close(), and the kept R object frees it after (#57)", {
  lib <- callback_lib()
  live <- live_finalisers()
  cb <- ffi_callback(function(x) x * 2L, "int (*)(int)", lib = lib)
  lib$fx_cb_store(cb)
  # Oracle: the fixture's own call through the pointer it kept.
  expect_identical(lib$fx_cb_stored(21L), 42L)
  # ffi_close() keeps the library loaded (D16), and the pointer it kept
  # with it: the callback stays
  ffi_close(lib)
  gc()
  expect_identical(live_finalisers(), live + 1L)
  expect_identical(ptr_info(cb)$own, "callback")
  # Oracle: the library calls the pointer it kept, from a new handle, after
  # new closures were made where a freed one would be reused
  others <- closure_churn()
  again <- callback_lib()
  expect_identical(again$fx_cb_stored(21L), 42L)
  # the documented way out: the library lets go of the pointer, then
  # ffi_free() of the callback kept in R
  again$fx_cb_store(NULL)
  ffi_free(cb)
  rm(others)
  expect_identical(live_finalisers(), live)
})

test_that("an unloading close keeps the callbacks while another handle keeps the library loaded (#57)", {
  skip_if_no_target()
  dir <- withr::local_tempdir()
  path <- fixture_copy(dir, paste0("zcbk", Sys.getpid()))
  keep <- ffi_dlopen(path)
  withr::defer(ffi_close(keep))
  ffi_cdef(keep, "void fx_cb_store(int (*f)(int)); int fx_cb_stored(int x);")
  lib <- ffi_dlopen(path, unload = TRUE)
  ffi_cdef(lib, "void fx_cb_store(int (*f)(int));")
  live <- live_finalisers()
  local(lib$fx_cb_store(ffi_callback(
    function(x) x * 2L,
    "int (*)(int)",
    lib = lib
  )))
  ffi_close(lib)
  # Oracle: the system loader's view; the other handle keeps it loaded
  expect_true(lib_mapped(path))
  gc()
  expect_identical(live_finalisers(), live + 1L)
  # Oracle: the library calls the pointer it kept, through the other handle
  others <- closure_churn()
  expect_identical(keep$fx_cb_stored(21L), 42L)
  keep$fx_cb_store(NULL)
  ffi_free(lib_types(lib)$callbacks[[1]])
  rm(others)
  expect_identical(live_finalisers(), live)
})

test_that("an unloading close that unloads the library releases its callbacks (#57)", {
  skip_if_no_target()
  skip_if_loader_never_unloads()
  dir <- withr::local_tempdir()
  path <- fixture_copy(dir, paste0("zcbu", Sys.getpid()))
  lib <- ffi_dlopen(path, unload = TRUE)
  ffi_cdef(lib, "void fx_cb_store(int (*f)(int)); int fx_cb_stored(int x);")
  live <- live_finalisers()
  local(lib$fx_cb_store(ffi_callback(
    function(x) x * 2L,
    "int (*)(int)",
    lib = lib
  )))
  gc()
  expect_identical(live_finalisers(), live + 1L)
  expect_identical(lib$fx_cb_stored(21L), 42L)
  ffi_close(lib)
  # Oracle: the system loader's view; nothing is left to call it
  expect_false(lib_mapped(path))
  gc()
  expect_identical(live_finalisers(), live)
})

test_that("a callback nobody keeps is freed when collected", {
  lib <- callback_lib()
  live <- live_finalisers()
  local({
    cb <- ffi_callback(function(x) x, "int (*)(int)")
    expect_identical(live_finalisers(), live + 1L)
    expect_identical(lib$fx_cb_run(cb, 2L), 3L)
  })
  gc()
  expect_identical(live_finalisers(), live)
})

test_that("ffi_free() frees a callback now, and it is then unusable", {
  lib <- callback_lib()
  live <- live_finalisers()
  cb <- ffi_callback(function(x) x, "int (*)(int)", lib = lib)
  g <- ffi_cast(cb, "int (*)(int)")
  expect_identical(g(5L), 5L)
  ffi_free(cb)
  expect_identical(live_finalisers(), live)
  expect_identical(ptr_info(cb)$own, "freed")
  expect_refused(lib, lib$fx_cb_run(cb, 1L), "freed")
  expect_error(g(5L), class = "zuffi_freed_error")
  expect_error(ffi_free(cb), class = "zuffi_freed_error")
  expect_error(ffi_cast(cb, "void *"), class = "zuffi_freed_error")
  # and closing the library after it is no problem
  expect_no_error(ffi_close(lib))
})

test_that("ffi_free() of a lib = callback lets its function go while the handle lives (#57)", {
  lib <- callback_lib()
  seen <- new.env()
  local({
    env <- new.env()
    reg.finalizer(env, function(e) assign("collected", TRUE, envir = seen))
    fun <- local(function(x) x, envir = env)
    cb <- ffi_callback(fun, "int (*)(int)", lib = lib)
    expect_identical(lib$fx_cb_run(cb, 3L), 1L + 2L + 3L)
    ffi_free(cb)
  })
  gc()
  gc()
  # Oracle: R's own finaliser on the environment `fun` captured, run once
  # nothing reaches it; `lib` is still referenced here
  expect_true(isTRUE(seen$collected))
  expect_true(is.environment(lib_types(lib)))
})

test_that("a callback cannot be freed while it runs, or owned", {
  lib <- callback_lib()
  self <- NULL
  self <- ffi_callback(function(x) {
    ffi_free(self)
    x
  }, "int (*)(int)")
  before <- cb_frames(lib)
  expect_error(lib$fx_cb_run(self, 1L), class = "zuffi_busy_error")
  expect_identical(cb_frames(lib) - before, c(entered = 1L, returned = 1L))
  expect_identical(lib$fx_cb_run(ffi_callback(function(x) x, "int (*)(int)"), 1L), 1L)
  owning <- owning_lib()
  expect_error(ffi_own(self, owning$fx_free), class = "zuffi_type_error")
  ffi_free(self)
})

test_that("a callback restored from a saved session points nowhere, and says so", {
  lib <- callback_lib()
  cb <- ffi_callback(function(x) x, "int (*)(int)")
  back <- unserialize(serialize(cb, NULL))
  expect_refused(lib, lib$fx_cb_run(back, 1L), "closed")
  expect_error(ffi_free(back), class = "zuffi_closed_error")
  expect_identical(lib$fx_cb_run(cb, 1L), 1L)
})

test_that("ffi_cast() to a function-pointer type gives a function that calls it", {
  lib <- callback_lib(types = TRUE)
  # a library symbol: the same function as its declaration
  twice <- ffi_cast(ffi_dlsym(lib, "fx_twice"), "double (*)(double)")
  expect_identical(twice(1.25), lib$fx_twice(1.25))
  expect_identical(twice(1.25), 2.5)
  expect_error(twice("a"), class = "zuffi_type_error")
  # a callback through C and back: the R function's own answer
  fn <- function(a, b) a * 100L + b
  g <- ffi_cast(ffi_callback(fn, "int (*)(int, int)"), "int (*)(int, int)")
  expect_identical(g(3L, 4L), fn(3L, 4L))
  # an error in it carries on once the call has returned
  h <- ffi_cast(ffi_callback(function(x) stop("inside"), "int (*)(int)"), "int (*)(int)")
  expect_error(h(1L), "inside")
  # a function-pointer member of a struct, written and called back
  # (the callback kept in R: the struct's copy of its address does not
  # keep it, and a collected one called through the struct crashes)
  s <- ffi_new(lib, "struct fx_fnptr")
  cb <- ffi_callback(function(x, ctx) x + 1L, "int (*)(int, void *)")
  s$cb <- cb
  k <- ffi_cast(s$cb, "int (*)(int, void *)")
  expect_identical(k(41L, NULL), 42L)
  # what cannot be called
  expect_error(ffi_cast(ffi_dlsym(lib, "fx_twice"), "int (*)(int, ...)"), class = "zuffi_unsupported_error")
  expect_error(ffi_cast(ffi_dlsym(lib, "fx_twice"), "long double (*)(int)"), class = "zuffi_unsupported_error")
  # any other pointer type is still a cast
  expect_s3_class(ffi_cast(ffi_dlsym(lib, "fx_twice"), "void *"), "zuffi_ptr")
})

test_that("a forked child calls callbacks and frees its own copy", {
  skip_on_os("windows") # no fork
  skip_if_not_installed("parallel")
  lib <- callback_lib()
  cmp <- ffi_callback(double_cmp, "int (*)(const void *, const void *)")
  x <- c(3, -1, 2, 0)
  job <- parallel::mcparallel({
    s <- cb_sort(lib, x, cmp)
    rm(cmp)
    gc()
    s
  })
  expect_identical(parallel::mccollect(job)[[1]], sort(x))
  expect_identical(cb_sort(lib, x, cmp), sort(x))
})

test_that("where closures cannot be made, ffi_callback() refuses and calls still work", {
  lib <- callback_lib()
  expect_true(zuffi_info()$closures)
  live <- live_finalisers()
  local_closure_failure()
  expect_false(zuffi_info()$closures)
  expect_error(ffi_callback(function(x) x, "int (*)(int)"), class = "zuffi_closure_error")
  gc()
  expect_identical(live_finalisers(), live)
  expect_identical(lib$fx_twice(2), 4)
})

test_that("a callback prints as its type", {
  lib <- callback_lib()
  cb <- ffi_callback(function(a, b) 0L, "int (*)(const void *, const void *)")
  expect_match(format(cb), "^<zuffi_callback int \\(\\*\\)\\(const void \\*, const void \\*\\) (0x)?[0-9a-fA-F]+>$")
  expect_output(print(cb), "zuffi_callback")
  kept <- ffi_callback(function(a, b) 0L, "int (*)(const void *, const void *)", lib = lib)
  expect_match(format(kept), "kept by its library")
  expect_identical(.Call(zuffi_callback_info, cb)$name, "function(a, b) 0L")
  named <- function(x) x
  expect_identical(.Call(zuffi_callback_info, ffi_callback(named, "int (*)(int)"))$name, "named")
})

test_that("a callback's string result and default are checked as an argument is (#75)", {
  lib <- callback_lib()
  ffi_cdef(lib, "uint32_t fx_hash(const char *s);")
  invalid <- rawToChar(as.raw(c(0x63, 0xff)))
  marked <- invalid
  Encoding(marked) <- "UTF-8"
  bytes <- "caf\u00e9"
  Encoding(bytes) <- "bytes"
  # in the session's locale and in C, where R's own translation of the
  # invalid bytes would be valid ASCII ("c<ff>")
  for (locale in c(Sys.getlocale("LC_CTYPE"), "C")) {
    withr::local_locale(c(LC_CTYPE = locale))
    # R's iconv() is the oracle for the unmarked bytes: invalid where the
    # session's encoding is ASCII or UTF-8, text where it is a single-byte
    # code page, as a Windows locale can be
    native <- iconv(invalid, "", "UTF-8")
    returns <- function(x) ffi_callback(function(s) x, "const char *(*)(const char *)")
    for (i in 1:3) {
      bad <- list(invalid, marked, bytes)[[i]]
      if (i == 1 && !is.na(native)) {
        # each path reads the bytes as that text, exactly
        expect_identical(lib$fx_hash(bad), lib$fx_hash(native))
        expect_identical(
          lib$fx_cb_string(returns(bad), "x"),
          lib$fx_cb_string(returns(native), "x")
        )
        expect_s3_class(
          ffi_callback(function(s) s, "const char *(*)(const char *)", default = bad),
          "zuffi_callback"
        )
        next
      }
      # the argument path refuses each
      expect_error(lib$fx_hash(bad), class = "zuffi_encoding_error")
      # so does the result path, after the call
      expect_error(lib$fx_cb_string(returns(bad), "x"), class = "zuffi_encoding_error")
      # and the default, when the callback is made
      expect_error(
        ffi_callback(function(s) s, "const char *(*)(const char *)", default = bad),
        class = "zuffi_encoding_error"
      )
    }
  }
  # text in another encoding is a valid default
  latin <- iconv("h\u00e9llo", "UTF-8", "latin1")
  expect_s3_class(
    ffi_callback(function(s) s, "const char *(*)(const char *)", default = latin),
    "zuffi_callback"
  )
})
