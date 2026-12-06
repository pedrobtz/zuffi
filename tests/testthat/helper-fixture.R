# The fixture library (src/fixture/), built at install time and installed
# in fixture/ beside libs/ (src/install.libs.R); under devtools::load_all()
# it is in src/. A missing fixture is a broken build, so it fails, never
# skips.
fixture_path <- function() {
  f <- paste0("zuffi_fixture", .Platform$dynlib.ext)
  pkg <- find.package("zuffi")
  arch <- .Platform$r_arch
  candidates <- c(
    file.path(pkg, if (nzchar(arch)) file.path("fixture", arch) else "fixture", f),
    file.path(pkg, "src", f)
  )
  hit <- candidates[file.exists(candidates)]
  if (!length(hit)) {
    stop("the fixture library is missing; looked for:\n", paste(candidates, collapse = "\n"))
  }
  normalizePath(hit[[1]], winslash = "/")
}

# Where libffi has no target (Windows on ARM, WebAssembly, a build with
# ZUFFI_NO_LIBFFI=1), every call into foreign code raises a
# zuffi_target_error (design §4.8), which test-no-target.R checks. A test
# that needs a call to succeed skips there; the rest (the parser, layouts,
# memory, opening libraries) still run. The helpers that call the fixture
# skip on their own (callback_lib(), fixture_calls() and so
# expect_refused(), mock_lib(), load_bindings(), zstd_lib()); other tests
# that call one skip themselves.
skip_if_no_target <- function() {
  testthat::skip_if(is.na(zuffi_info()$target), "libffi has no target here: calls are refused")
}

# A fresh handle on the fixture, closed when the calling test ends.
fixture_lib <- function(int64 = "double", env = parent.frame()) {
  lib <- ffi_dlopen(fixture_path(), int64 = int64)
  withr::defer(if (.Call(zuffi_lib_is_open, attr(lib, "handle"))) ffi_close(lib), envir = env)
  lib
}

# Declare one fixture function through ffi_cdef(), from its types as
# text: c(x = "int", out = "double *", a = "int[3]").
fx_declare <- function(lib, name, ret, args = character(), variadic = FALSE,
                       errno = FALSE, annotate = list()) {
  ffi_cdef(lib, fx_decl_text(name, ret, args, variadic),
    errno = errno,
    annotate = if (length(annotate)) stats::setNames(list(annotate), name) else list()
  )
  invisible(lib[[name]])
}

fx_decl_text <- function(name, ret, args = character(), variadic = FALSE) {
  n <- length(args)
  nm <- names(args) %||% rep("", n)
  nm[is.na(nm) | !nzchar(nm)] <- sprintf("a%d", seq_len(n))[is.na(nm) | !nzchar(nm)]
  params <- vapply(seq_len(n), function(i) {
    t <- unname(args[[i]])
    if (grepl("[", t, fixed = TRUE)) {
      sub("^([^[]*?) *(\\[.*)$", paste0("\\1 ", nm[[i]], "\\2"), t, perl = TRUE)
    } else {
      paste(t, nm[[i]])
    }
  }, "")
  if (variadic) params <- c(params, "...")
  if (!length(params)) params <- "void"
  sprintf("%s %s(%s);", ret, name, paste(params, collapse = ", "))
}

# A plain C header of the fixture's (src/fixture/), installed beside the
# fixture library; under devtools::load_all() it is in src/fixture/.
fixture_header <- function(name) {
  candidates <- c(
    file.path(dirname(fixture_path()), name),
    file.path(find.package("zuffi"), "src", "fixture", name)
  )
  hit <- candidates[file.exists(candidates)]
  if (!length(hit)) {
    stop("the fixture header ", name, " is missing; looked for:\n", paste(candidates, collapse = "\n"))
  }
  paste(readLines(hit[[1]], warn = FALSE), collapse = "\n")
}

# How many fixture functions have run, as the fixture counts them: a call
# refused before it reached the library leaves this unchanged.
fixture_calls <- function(lib) {
  skip_if_no_target()
  if (!exists("fx_call_count", envir = lib, inherits = FALSE)) {
    fx_declare(lib, "fx_call_count", "int")
  }
  lib$fx_call_count()
}

# Expect a zuffi error of `kind` and that the library was not called.
expect_refused <- function(lib, expr, kind) {
  before <- fixture_calls(lib)
  expect_error(expr, class = paste0("zuffi_", kind, "_error"))
  expect_identical(fixture_calls(lib), before)
}

# The fixture's integer types: the identifier in fx_<id>_xor, the C type,
# and sizeof and signedness from the build-time layout table (the leg's
# compiler, not zuffi's own table).
fixture_int_types <- function() {
  layout <- as.data.frame(.Call(zuffi_test_layout), stringsAsFactors = FALSE)
  ids <- c(
    int8_t = "int8_t", int16_t = "int16_t", int32_t = "int32_t",
    int64_t = "int64_t", uint8_t = "uint8_t", uint16_t = "uint16_t",
    uint32_t = "uint32_t", uint64_t = "uint64_t", char = "char",
    schar = "signed char", uchar = "unsigned char", short = "short",
    ushort = "unsigned short", int = "int", uint = "unsigned int",
    long = "long", ulong = "unsigned long", llong = "long long",
    ullong = "unsigned long long", size_t = "size_t", ptrdiff_t = "ptrdiff_t",
    intptr_t = "intptr_t", uintptr_t = "uintptr_t"
  )
  row <- match(ids, layout$name)
  data.frame(
    id = names(ids), type = unname(ids), size = layout$size[row],
    signed = layout$signed[row], stringsAsFactors = FALSE
  )
}

# Design §6's rows: "int" types take R integers; "wide" types (unsigned
# int, 64-bit and long) take integers, whole doubles and zuint values.
type_kind <- function(type) {
  t <- c_types()
  t$kind[match(type, t$name)]
}

# A type's limits as exact decimal text.
int_limits <- function(size, signed) {
  bits <- 8 * size
  pow2 <- function(n) {
    # 2^n as decimal text, exact for any n up to 128
    digits <- 1L
    for (i in seq_len(n)) {
      carry <- 0L
      for (j in seq_along(digits)) {
        v <- digits[j] * 2L + carry
        digits[j] <- v %% 10L
        carry <- v %/% 10L
      }
      if (carry) digits <- c(digits, carry)
    }
    paste(rev(digits), collapse = "")
  }
  minus1 <- function(s) {
    d <- rev(as.integer(strsplit(s, "")[[1]]))
    i <- 1L
    while (d[i] == 0L) {
      d[i] <- 9L
      i <- i + 1L
    }
    d[i] <- d[i] - 1L
    out <- paste(rev(d), collapse = "")
    sub("^0+(?=.)", "", out, perl = TRUE)
  }
  if (signed) {
    list(min = paste0("-", pow2(bits - 1)), max = minus1(pow2(bits - 1)))
  } else {
    list(min = "0", max = minus1(pow2(bits)))
  }
}

# The oracle: fx_<id>_xor called directly by the leg's compiler, on values
# given as decimal text (src/zuffi_test.c).
oracle_xor <- function(id, a, b) {
  .Call(zuffi_test_xor, id, a, b)
}

# An integer as decimal text, for doubles and integers held exactly.
dec <- function(x) {
  if (is.integer(x)) sprintf("%d", x) else sprintf("%.0f", x)
}

xor_values <- function(lim, size, signed, kind, n = 12) {
  # Limits and their neighbours, zero and one, and a seeded sample, as
  # decimal text, all inside the type's range.
  lo <- as.numeric(lim$min)
  hi <- as.numeric(lim$max)
  r_lo <- if (kind == "int") max(lo, -.Machine$integer.max) else max(lo, -2^53)
  r_hi <- if (kind == "int") min(hi, .Machine$integer.max) else min(hi, 2^53)
  sample <- floor(stats::runif(n, r_lo, r_hi))
  unique(c(dec(c(r_lo, r_lo + 1, 0, 1, r_hi - 1, r_hi)), dec(sample)))
}

as_r <- function(text, kind) {
  if (kind == "int") as.integer(text) else as.numeric(text)
}

fake_fs <- function(files) {
  # A file system holding `files` only, for lookup_plan()
  list(
    exists = function(f) f %in% files,
    list = function(d) basename(files[dirname(files) == d])
  )
}

# A handle on the fixture library at `path` with its spinning thread
# declared (fx_spin_*: a thread that runs on after the call that started
# it, as a thread pool's or an async runtime's workers do; #54).
spin_lib <- function(path) {
  lib <- ffi_dlopen(path)
  ffi_cdef(lib, "
    int fx_spin_start(void);
    void fx_spin_stop(void);
    int fx_spin_ticks(void);
    int fx_spin_alive(void);
  ")
  lib
}

# Stop the spinning thread of the fixture library at `path` and wait, up to
# five seconds, for it to leave the library's code; whether it is alive.
spin_stop <- function(path) {
  lib <- spin_lib(path)
  lib$fx_spin_stop()
  for (i in seq_len(500)) {
    if (lib$fx_spin_alive() == 0L) break
    Sys.sleep(0.01)
  }
  alive <- lib$fx_spin_alive()
  ffi_close(lib)
  alive
}

# The fixture, copied under a library name of the platform's.
fixture_copy <- function(dir, stem, version = NULL) {
  os <- os_name()
  file <- switch(os,
    windows = paste0(stem, if (!is.null(version)) paste0("-", version), ".dll"),
    macos = paste0("lib", stem, if (!is.null(version)) paste0(".", version), ".dylib"),
    paste0("lib", stem, ".so", if (!is.null(version)) paste0(".", version))
  )
  stopifnot(file.copy(fixture_path(), file.path(dir, file)))
  normalizePath(file.path(dir, file), winslash = "/")
}

expected_target <- function() {
  if (nzchar(Sys.getenv("ZUFFI_EXPECT_NO_LIBFFI"))) {
    return(NA_character_)
  }
  arch <- R.version$arch
  if (arch %in% c("x86_64", "amd64")) {
    if (.Platform$OS.type == "windows") "X86_WIN64" else "X86_64"
  } else if (arch %in% c("aarch64", "arm64")) {
    if (Sys.info()[["sysname"]] == "Darwin") "AARCH64 (Apple)" else "AARCH64"
  } else {
    NA_character_
  }
}

# The fixture's types, declared from the very text this compiler built the
# fixture from (src/fixture/zuffi_fixture_types.h and the generated
# zuffi_abi_types.h).
declare_fixture_types <- function(lib) {
  ffi_cdef(lib, c(fixture_header("zuffi_fixture_types.h"), fixture_header("zuffi_abi_types.h")))
}

# The fixture with its types declared.
typed_fixture <- function(env = parent.frame()) {
  declare_fixture_types(fixture_lib(env = env))
}

# The build-time layout tables (the leg's compiler).
compiler_layout <- function() {
  as.data.frame(.Call(zuffi_test_layout), stringsAsFactors = FALSE)
}

compiler_offsets <- function() {
  as.data.frame(.Call(zuffi_test_offsets), stringsAsFactors = FALSE)
}

# A struct's members, read through zuffi, flattened in declaration order:
# the form the ABI oracle returns them in.
flat_fields <- function(p) {
  info <- ptr_info(p)
  t <- type_info(info$lib, info$type)
  out <- numeric()
  for (m in names(t$fields)) {
    v <- `$.zuffi_ptr`(p, m)
    out <- c(out, if (inherits(v, "zuffi_ptr")) flat_fields(v) else as.numeric(v))
  }
  out
}

# Tests that check limits rather than memory run smaller under gctorture
# and valgrind, whose jobs check memory (r-actions sets R_ACTIONS_WORKFLOW),
# and under R_CHECK_CONSTANTS (cran-special's rcnst), which checks every
# constant pool compiled so far at each closure call.
heavy <- function(full, light) {
  instrumented <- Sys.getenv("R_ACTIONS_WORKFLOW") %in% c("gctorture", "valgrind", "sanitizers") ||
    nzchar(Sys.getenv("R_CHECK_CONSTANTS"))
  if (instrumented) light else full
}

# This process's resident set size in bytes, or NA where it cannot be read.
rss_bytes <- function() {
  status <- "/proc/self/status"
  if (file.exists(status)) {
    line <- grep("^VmRSS:", readLines(status), value = TRUE)
    return(as.numeric(sub("^VmRSS:[[:space:]]*([0-9]+).*$", "\\1", line)) * 1024)
  }
  if (Sys.info()[["sysname"]] == "Darwin") {
    out <- suppressWarnings(system2("ps", c("-o", "rss=", "-p", Sys.getpid()), stdout = TRUE))
    return(as.numeric(trimws(out[[1]])) * 1024)
  }
  NA_real_
}

# The fixture with its allocation counters and opaque object declared,
# for the ownership tests.
owning_lib <- function(env = parent.frame()) {
  lib <- declare_fixture_types(fixture_lib(env = env))
  fx_declare(lib, "fx_alloc", "void *", c(n = "size_t"))
  fx_declare(lib, "fx_free", "void", c(p = "void *"))
  fx_declare(lib, "fx_live", "int")
  fx_declare(lib, "fx_freed", "int")
  fx_declare(lib, "fx_obj_new", "fx_obj *", c(v = "int"))
  fx_declare(lib, "fx_obj_value", "int", c(o = "const fx_obj *"))
  fx_declare(lib, "fx_obj_free", "void", c(o = "fx_obj *"))
  lib
}
