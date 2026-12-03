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

# A fresh handle on the fixture, closed when the calling test ends.
fixture_lib <- function(int64 = "double", env = parent.frame()) {
  lib <- ffi_dlopen(fixture_path(), int64 = int64)
  withr::defer(if (.Call(zuffi_lib_is_open, attr(lib, "handle"))) ffi_close(lib), envir = env)
  lib
}

fx_declare <- function(lib, name, ret, args = character(), ...) {
  ffi_declare(lib, name, ret, args, ...)
}

# How many fixture functions have run, as the fixture counts them: a call
# refused before it reached the library leaves this unchanged.
fixture_calls <- function(lib) {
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

# The fixture's structs (src/fixture/zuffi_fixture.h and the generated
# zuffi_abi.h), declared to zuffi as the C declares them: what Stage 4's
# parser will produce from the header. Each struct also gets its typedef.
declare_fixture_types <- function(lib) {
  def <- function(name, fields, ..., kind = "struct") {
    ffi_declare_type(lib, paste(kind, name), fields, ...)
    ffi_declare_typedef(lib, name, paste(kind, name))
  }
  def("fx_pt", c(x = "int", y = "int"))
  def("fx_padded", c(c = "char", d = "double", s = "short"))
  def("fx_nested", c(c = "char", p = "fx_padded", a = "int[3]"))
  def("fx_packed", c(c = "char", i = "int", d = "double"), packed = TRUE)
  def("fx_pack2", c(c = "char", i = "int", d = "double"), pack = 2)
  def("fx_aligned", c(x = "int"), aligned = 16)
  def("fx_has_aligned", c(c = "char", a = "fx_aligned", d = "char"))
  def("fx_union", c(c = "char", d = "double", a = "int[3]"), kind = "union")
  def("fx_with_union", c(s = "short", u = "fx_union", tail = "char"))
  def("fx_misc", c(b = "bool", ld = "long double", p = "char *", s = "const char *"))
  def("fx_bytes7", c(bytes = "uint8_t[7]"))
  def("fx_pt_array", c(pts = "fx_pt[3]", n = "long long"))
  def("fx_obj", NULL)
  for (name in names(abi_structs)) def(name, abi_structs[[name]])
  invisible(lib)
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
# and valgrind, whose jobs check memory (r-actions sets R_ACTIONS_WORKFLOW).
heavy <- function(full, light) {
  if (Sys.getenv("R_ACTIONS_WORKFLOW") %in% c("gctorture", "valgrind", "sanitizers")) light else full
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
