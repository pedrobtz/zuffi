# The workload of alloc-failure.yaml (r-actions alloc-failure.yml): run once
# per allocation of the sweep, with that allocation failed. It goes through
# zuffi's native allocations (the declaration parser's tables, a call's
# buffers, ffi_new(), a callback's closure) and checks every result, so
# that a failure swallowed into a wrong answer exits non-zero without the
# expected message.
#
#   Rscript tools/alloc-exercise.R baseline   everything before the workload
#   Rscript tools/alloc-exercise.R            the workload
#
# Both start the same way, so the baseline's count of allocations is the
# floor the sweep starts from.
#
# On R 4.6 and older a regular expression that runs out of memory while
# matching only warns, and gives a wrong result; zuffi raises that warning
# as an error wherever it reads text (#49). One that reaches the workload
# is a place zuffi missed, so the run ends there, with a message
# expect-pattern does not match. A handler's error is signalled past every
# handler set up after it, so no tryCatch() inside the workload (as
# requireNamespace() has) can catch it and let the run exit 0.
globalCallingHandlers(warning = function(w) {
  msg <- conditionMessage(w)
  if (startsWith(msg, "Out-of-memory error in regexp") || startsWith(msg, "PCRE error")) {
    stop("UNGUARDED regex warning reached the workload: ", msg, call. = FALSE)
  }
})
suppressPackageStartupMessages(library(zuffi))
dir <- system.file("fixture", package = "zuffi")
so <- list.files(dir, pattern = "^zuffi_fixture[.](so|dylib|dll)$", full.names = TRUE)[[1]]
header <- function(name) paste(readLines(file.path(dir, name)), collapse = "\n")
types <- c(header("zuffi_fixture_types.h"), header("zuffi_abi_types.h"))
decls <- header("zuffi_fixture_cdef.h")
if (identical(commandArgs(trailingOnly = TRUE), "baseline")) {
  quit(save = "no")
}

lib <- ffi_dlopen(so)
ffi_cdef(lib, types)
ffi_cdef(lib, decls)
stopifnot(
  identical(lib$fx_sum3(1L, 2L, 3L), 6L),
  identical(ffi_sizeof(lib, "fx_padded"), as.double(lib$FX_SZ_PADDED)),
  identical(ffi_sizeof(lib, "fx_nested") * 2 + 1, as.double(lib$FX_SZ_NESTED))
)
p <- ffi_new(lib, "fx_pt", x = 3L, y = 4L)
stopifnot(identical(lib$fx_pt_sum_ptr(p), 3004L))
lib$fx_pt_move(p, 1L, -1L)
stopifnot(identical(p$x, 4L), identical(p$y, 3L))
stopifnot(identical(lib$fx_pt_sum(lib$fx_pt_make(5L, 6L)), 5006L))
cb <- ffi_callback(function(i) i * 2L, "int (*)(int)")
stopifnot(identical(lib$fx_cb_run(cb, 4L), 20L))
ffi_free(cb)
ffi_free(p)
ffi_close(lib)
cat("alloc-exercise: done\n")
