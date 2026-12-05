# Headers (ffi_include(), design §4.3). The fixture headers are in
# tests/testthat/headers/ (zstd, sqlite, libuv: upstream releases, unchanged,
# with their licences; PROVENANCE says which), and the oracle is this leg's C
# compiler, `R CMD config CC`, compiling a program that includes the same
# header and prints what it made of it.

header_path <- function(...) {
  normalizePath(test_path("headers", ...), winslash = "/", mustWork = TRUE)
}

# Skip where there is no C compiler to preprocess with; but on CI, where
# the package was just compiled, a compiler not found is a failure.
skip_if_no_cc <- function() {
  if (identical(Sys.getenv("CI"), "true")) {
    expect_true("cc" %in% names(zuffi_info()$preprocessors), label = "a C compiler on CI")
  }
  skip_if_not("cc" %in% names(zuffi_info()$preprocessors), "no C compiler")
}

# The fixture headers to read in full: under gctorture, valgrind and the
# sanitizers (heavy()), the small one only.
fixture_headers <- function() {
  all <- list(
    zstd = list(header = "zstd.h", include = header_path("zstd")),
    sqlite = list(header = "sqlite3.h", include = header_path("sqlite")),
    libuv = list(header = "uv.h", include = header_path("libuv"))
  )
  heavy(all, all["zstd"])
}

# The headers whose constants are checked against the compiler: zuffi's
# own, and zstd's and sqlite's (with the system headers they include),
# except under heavy(), where each skipped macro's compile costs most.
constant_headers <- function() {
  own <- list(constants = list(header = "constants.h", include = header_path()))
  c(own, heavy(fixture_headers()[c("zstd", "sqlite")], list()))
}

# A handle to declare a header into when its library is not loaded: the
# fixture. Functions the fixture does not export are listed, not callable.
include_lib <- function(env = parent.frame()) fixture_lib(env = env)

# Compile `lines` (a C program) with this leg's compiler, with `include`
# directories, run it and return what it printed. The arguments go in a
# response file, as ffi_include() passes them.
cc_run <- function(lines, include = character(), run = TRUE) {
  cc <- cc_command()
  dir <- tempfile("zuffi-cc")
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE))
  src <- file.path(dir, "prog.c")
  exe <- file.path(dir, if (.Platform$OS.type == "windows") "prog.exe" else "prog")
  writeLines(lines, src)
  rsp <- file.path(dir, "args.rsp")
  fwd <- function(x) normalizePath(x, winslash = "/", mustWork = FALSE)
  args <- c(cc$args, if (length(include)) paste0("-I", fwd(include)), if (run) c("-o", fwd(exe)) else "-fsyntax-only", fwd(src))
  writeLines(rsp_quote(args), rsp)
  log <- suppressWarnings(system2(cc$program, paste0("@", shQuote(rsp)), stdout = TRUE, stderr = TRUE))
  status <- attr(log, "status") %||% 0L
  if (!run) {
    return(status == 0L)
  }
  if (status != 0L) {
    stop("the oracle program did not compile:\n", paste(utils::head(log, 30), collapse = "\n"))
  }
  out <- suppressWarnings(system2(exe, stdout = TRUE, stderr = TRUE))
  if (!is.null(attr(out, "status"))) stop("the oracle program failed: ", paste(out, collapse = "\n"))
  out
}

# The struct and union names a handle has a layout for, as C spells them,
# and the names of their members (anonymous members flattened in).
laid_out <- function(lib) {
  structs <- lib_types(lib)$structs
  out <- list()
  for (nm in ls(structs)) {
    info <- structs[[nm]]
    # a struct or union with no C name (a member's type) is checked
    # through the type that holds it
    if (!info$kind %in% c("struct", "union") || !is.null(info$incomplete) || grepl("<anon", nm)) next
    out[[nm]] <- names(info$fields)[nzchar(names(info$fields))]
  }
  out
}

# What the compiler makes of those names, after `prelude` (the defines and
# the #include): a data frame of type, member ("" for the type itself),
# size or offset, and alignment.
compiler_layouts <- function(types, prelude, include) {
  esc <- function(x) gsub("\"", "\\\\\"", x)
  body <- character()
  for (nm in names(types)) {
    body <- c(body, sprintf(
      "  printf(\"%%s\\t\\t%%.0f\\t%%.0f\\n\", \"%s\", (double)sizeof(%s), (double)_Alignof(%s));",
      esc(nm), nm, nm
    ))
    for (m in types[[nm]]) {
      body <- c(body, sprintf(
        "  printf(\"%%s\\t%%s\\t%%.0f\\t0\\n\", \"%s\", \"%s\", (double)offsetof(%s, %s));",
        esc(nm), m, nm, m
      ))
    }
  }
  # a member a later macro renames (windows.h: `#define SetPort SetPortA`,
  # after a struct with a member SetPort) is named as declared
  members <- setdiff(unique(unlist(types, use.names = FALSE)), c("offsetof", "printf"))
  undef <- sprintf("#ifdef %s\n#undef %s\n#endif", members, members)
  out <- cc_run(c(prelude, "#include <stdio.h>", "#include <stddef.h>", undef, "int main(void) {", body, "  return 0;", "}"), include)
  parts <- strsplit(out, "\t", fixed = TRUE)
  data.frame(
    type = vapply(parts, `[`, "", 1L),
    member = vapply(parts, `[`, "", 2L),
    value = as.numeric(vapply(parts, `[`, "", 3L)),
    align = as.numeric(vapply(parts, `[`, "", 4L)),
    stringsAsFactors = FALSE
  )
}

# The unit ffi_include() preprocesses, as lines.
include_prelude <- function(header, defines = character()) {
  c(sprintf("#define %s %s", names(defines), unname(defines)), sprintf("#include <%s>", header))
}

# Each layout the handle has against the compiler's: sizes, alignments
# and offsets, compared whole (the rows that differ are named). Returns
# how many rows were compared.
expect_layouts_match <- function(lib, header, include, defines = character()) {
  types <- laid_out(lib)
  cc <- compiler_layouts(types, include_prelude(header, defines), include)
  whole <- !nzchar(cc$member)
  got <- cc
  got$value[whole] <- vapply(cc$type[whole], function(t) ffi_sizeof(lib, t), 0)
  # the alignment as C defines it: the offset of a T after a char, which
  # counts an `aligned` typedef's own alignment (glibc's
  # __pthread_unwind_buf_t), not only its struct's
  probes <- sprintf("zuffi_al_%d", seq_len(sum(whole)))
  ffi_cdef(lib, sprintf("struct %s { char c; %s x; };", probes, cc$type[whole]))
  got$align[whole] <- vapply(probes, function(s) ffi_offsetof(lib, paste("struct", s), "x"), 0)
  got$value[!whole] <- vapply(which(!whole), function(k) ffi_offsetof(lib, cc$type[[k]], cc$member[[k]]), 0)
  bad <- got$value != cc$value | got$align != cc$align
  expect_identical(
    paste(cc$type, cc$member, got$value, got$align)[bad], paste(cc$type, cc$member, cc$value, cc$align)[bad],
    info = header
  )
  nrow(cc)
}

# libzstd, opened, or a skip where it is not installed (a failure where
# ZUFFI_REQUIRE_LIBZSTD=1, as tools/ci/platform.sh sets on Linux).
zstd_lib <- function(env = parent.frame()) {
  skip_if_no_target()
  cands <- c("zstd", "/opt/homebrew/lib/libzstd.dylib", "/usr/local/lib/libzstd.dylib")
  for (c in cands) {
    lib <- tryCatch(ffi_dlopen(c), zuffi_load_error = function(e) NULL)
    if (!is.null(lib)) {
      withr::defer(if (.Call(zuffi_lib_is_open, attr(lib, "handle"))) ffi_close(lib), envir = env)
      return(lib)
    }
  }
  if (identical(Sys.getenv("ZUFFI_REQUIRE_LIBZSTD"), "1")) {
    stop("libzstd is required here (ZUFFI_REQUIRE_LIBZSTD=1) and was not found")
  }
  skip("libzstd is not installed")
}

# What the compiler makes of each constant `names` names, after `prelude`:
# a data frame of name, kind ("i" signed, "u" unsigned, "f" floating, as
# the bits of the double it converts to, "s" a string, as hex bytes),
# value as text, and for an integer whether a double holds it exactly (C
# decides: R's reading of a 19-digit decimal is not exact everywhere).
compiler_constants <- function(names, prelude, include) {
  fns <- c(
    "static void zp_i(const char *n, long long v, size_t s) {",
    "  double d = (double)v; int exact = d >= -0x1p63 && d < 0x1p63 && (long long)d == v; (void)s;",
    "  printf(\"%s\\ti\\t%lld\\t%d\\n\", n, v, exact);",
    "}",
    "static void zp_u(const char *n, unsigned long long v, size_t s) {",
    "  double d = (double)v; int exact = d < 0x1p64 && (unsigned long long)d == v; (void)s;",
    "  printf(\"%s\\tu\\t%llu\\t%d\\n\", n, v, exact);",
    "}",
    "static void zp_f(const char *n, long double v, size_t s) {",
    "  double d = (double)v; unsigned char b[8]; (void)s; memcpy(b, &d, 8);",
    "  printf(\"%s\\tf\\t\", n);",
    "  for (int k = 7; k >= 0; k--) printf(\"%02x\", b[k]);",
    "  printf(\"\\n\");",
    "}",
    "static void zp_s(const char *n, const char *v, size_t s) {",
    "  printf(\"%s\\ts\\t\", n);",
    "  for (size_t k = 0; k + 1 < s; k++) printf(\"%02x\", (unsigned char)v[k]);",
    "  printf(\"\\n\");",
    "}",
    "#define ZP(n, x) _Generic((x), float: zp_f, double: zp_f, long double: zp_f, \\",
    "  char *: zp_s, const char *: zp_s, unsigned char: zp_u, unsigned short: zp_u, \\",
    "  unsigned int: zp_u, unsigned long: zp_u, unsigned long long: zp_u, \\",
    "  default: zp_i)(n, (x), sizeof(x))"
  )
  body <- sprintf("  ZP(\"%s\", %s);", names, names)
  out <- cc_run(c(prelude, "#include <stdio.h>", "#include <string.h>", fns, "int main(void) {", body, "  return 0;", "}"), include)
  parts <- strsplit(out, "\t", fixed = TRUE)
  data.frame(
    name = vapply(parts, `[`, "", 1L),
    kind = vapply(parts, `[`, "", 2L),
    value = vapply(parts, function(p) if (length(p) > 2) p[[3]] else "", ""),
    exact = vapply(parts, function(p) length(p) > 3 && p[[4]] == "1", NA),
    stringsAsFactors = FALSE
  )
}

# A constant as zuffi bound it against the compiler's value: an integer or
# double where R holds it exactly, and otherwise a classed error (D5).
expect_constant <- function(lib, name, kind, value, header, exact = NA) {
  info <- paste(header, name)
  got <- tryCatch(get(name, envir = lib), zuffi_error = function(e) e)
  if (kind %in% c("i", "u")) {
    if (!exact) {
      return(expect_true(
        inherits(got, "zuffi_range_error"),
        info = paste(info, kind, value, "zuffi gave:", paste(format(got), collapse = " "))
      ))
    }
    expect_true(is.numeric(got) && length(got) == 1, info = info)
    # printing a double is exact, reading a long decimal is not
    expect_identical(sprintf("%.0f", as.numeric(got)), value, info = info)
    if (nchar(value) <= 11 && abs(as.numeric(value)) <= .Machine$integer.max) expect_type(got, "integer")
  } else if (kind == "f") {
    expect_type(got, "double")
    bits <- paste(rev(as.character(writeBin(got, raw(), size = 8, endian = "little"))), collapse = "")
    expect_identical(bits, value, info = info)
  } else {
    bytes <- if (nzchar(value)) as.raw(strtoi(substring(value, seq(1, nchar(value), 2), seq(2, nchar(value), 2)), 16L)) else raw()
    s <- rawToChar(bytes[bytes != as.raw(0)])
    if (any(bytes == as.raw(0)) || !validUTF8(s)) {
      return(expect_true(inherits(got, "zuffi_encoding_error"), info = paste(info, value)))
    }
    expect_type(got, "character")
    expect_identical(charToRaw(got), bytes, info = info)
  }
}

# `defs` (a named character vector of expressions) as #defines given to
# ffi_cdef() on a fresh handle, each constant against the value this leg's
# compiler prints for the same #define (compiler_constants()). Returns the
# compiler's table.
expect_defines_match <- function(defs, env = parent.frame()) {
  lib <- fixture_lib(env = env)
  lines <- sprintf("#define %s %s", names(defs), unname(defs))
  ffi_cdef(lib, lines)
  cc <- compiler_constants(names(defs), lines, character())
  expect_identical(cc$name, names(defs))
  cons <- ffi_constants(lib)
  expect_identical(cons$kind[match(cc$name, cons$name)], constant_kind(cc$kind))
  for (k in seq_len(nrow(cc))) {
    expect_constant(lib, cc$name[[k]], cc$kind[[k]], cc$value[[k]], defs[[k]], cc$exact[[k]])
  }
  invisible(cc)
}

# A header written for one test, in its own directory: list(header,
# include), as ffi_include() takes them.
local_header <- function(lines, name = "local.h", env = parent.frame()) {
  dir <- withr::local_tempdir("zuffi-header", .local_envir = env)
  writeLines(lines, file.path(dir, name))
  list(header = name, include = normalizePath(dir, winslash = "/"))
}

# The kind ffi_constants() gives for the compiler's kind of a constant
# (compiler_constants(): "i" and "u" integers, "f" floating, "s" a string).
constant_kind <- function(cc_kind) {
  unname(c(i = "integer", u = "integer", f = "double", s = "string")[cc_kind])
}

# Whether R holds the compiler's value exactly (D5): an integer a double
# holds, a string with no NUL that is UTF-8.
constant_readable <- function(cc_kind, value, exact) {
  if (cc_kind %in% c("i", "u")) {
    return(exact)
  }
  if (cc_kind != "s") {
    return(TRUE)
  }
  bytes <- if (nzchar(value)) as.raw(strtoi(substring(value, seq(1, nchar(value), 2), seq(2, nchar(value), 2)), 16L)) else raw()
  !any(bytes == as.raw(0)) && validUTF8(rawToChar(bytes))
}
