# Child R processes for tests that must not run in the session running the
# suite: loading and unloading the package, and (from Stage 3) anything that
# could end the process. The child loads the installed package, the one
# R CMD check built; under devtools::load_all() there is no installed copy,
# and installed_lib() returns NULL so the caller can skip.
installed_lib <- function() {
  path <- find.package("zuffi")
  if (!file.exists(file.path(path, "Meta", "package.rds"))) {
    return(NULL)
  }
  dirname(path)
}

# `code` runs in a fresh Rscript with `lib` first on the library path. The
# path is set inside the script, not through system2(env =): on Windows
# that prepends `R_LIBS=...` to the command line, which only commands such
# as R and make accept, and Rscript does not.
# `timeout` (seconds, 0 for none) ends a child that hangs, with status 124,
# so a regression fails instead of stalling the suite.
run_child <- function(lib, code, timeout = 60) {
  script <- tempfile(fileext = ".R")
  on.exit(unlink(script))
  writeLines(
    c(sprintf(".libPaths(c(%s, .libPaths()))", deparse(lib)), code),
    script
  )
  rscript <- file.path(R.home("bin"), "Rscript")
  out <- suppressWarnings(system2(
    rscript,
    c("--vanilla", shQuote(script)),
    stdout = TRUE,
    stderr = TRUE,
    timeout = timeout
  ))
  status <- attr(out, "status")
  list(status = if (is.null(status)) 0L else status, output = out)
}

# fx_hash() of each element of `strings` (raw vectors), made a string of the
# session's encoding (rawToChar(), "unknown") in a child R whose locale is
# the first of `locales` that setlocale() takes with `codeset`
# (l10n_info()$codeset, case and punctuation aside). A data frame of the
# locale, the hash the fixture gave or the class of zuffi's error, the
# fixture's hash of the UTF-8 bytes R's own iconv() makes of the string
# ("" where iconv() refuses it), and whether the fixture was called; NULL
# where no locale is there.
hash_in_locale <- function(lib, locales, codeset, strings) {
  code <- c(
    "suppressPackageStartupMessages(library(zuffi))",
    sprintf("locs <- %s", deparse1(locales)),
    sprintf("want_set <- %s", deparse1(codeset)),
    "norm <- function(x) tolower(gsub('[^A-Za-z0-9]', '', x))",
    "ok <- FALSE",
    # Windows' l10n_info() has a code page and no codeset: no locale here
    # is taken as the one asked for, and the test skips
    "codeset <- function() { cs <- l10n_info()$codeset; if (is.null(cs)) '' else cs }",
    "for (l in locs) {",
    "  if (nzchar(suppressWarnings(Sys.setlocale('LC_ALL', l))) && norm(codeset()) == norm(want_set)) { ok <- TRUE; break }",
    "}",
    "if (!ok) { cat('NOLOCALE\\n'); quit(save = 'no') }",
    sprintf("fx <- ffi_dlopen(%s)", deparse1(fixture_path())),
    "ffi_cdef(fx, 'uint32_t fx_hash(const char *s); int fx_call_count(void);')",
    sprintf("strings <- %s", deparse1(strings)),
    "for (b in strings) {",
    "  s <- rawToChar(b)",
    "  before <- fx$fx_call_count()",
    "  got <- tryCatch(format(fx$fx_hash(s), scientific = FALSE), zuffi_error = function(e) class(e)[[1]])",
    "  called <- fx$fx_call_count() != before",
    "  u <- iconv(s, from = '', to = 'UTF-8', toRaw = TRUE)[[1]]",
    "  want <- if (is.null(u)) '' else .Call(zuffi:::zuffi_test_hash, u)",
    "  cat(paste(l, got, want, called, sep = '\\t'), '\\n', sep = '')",
    "}"
  )
  res <- run_child(lib, code)
  if (res$status != 0L) stop("the child failed:\n", paste(res$output, collapse = "\n"))
  if (any(res$output == "NOLOCALE")) {
    return(NULL)
  }
  parts <- strsplit(grep("\t", res$output, value = TRUE, fixed = TRUE), "\t", fixed = TRUE)
  data.frame(
    locale = vapply(parts, `[`, "", 1L),
    got = vapply(parts, `[`, "", 2L),
    want = vapply(parts, `[`, "", 3L),
    called = vapply(parts, `[`, "", 4L) == "TRUE",
    stringsAsFactors = FALSE
  )
}
