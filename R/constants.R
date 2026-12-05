# The constants a handle knows (design §4.3): each enumerator and #define
# constant ffi_cdef() or ffi_include() bound, and each macro ffi_include()
# probed and skipped. One entry per name in the handle's `constants`
# environment, list(kind, reason, seq): `kind` NA for a skipped macro,
# `reason` NA for a binding that reads, `seq` the handle's declaration
# counter, which ffi_functions() orders by too.

# The handle's constants, made on first use (a handle made before there
# were any has none).
constants_env <- function(types) {
  if (is.null(types$constants)) {
    types$constants <- new.env(parent = emptyenv())
  }
  types$constants
}

# Record what ffi_include() skipped: a data frame of name and reason. A
# name already bound keeps its binding, which the handle still reads; a
# name skipped again takes the later reason and place.
record_skipped <- function(lib, skipped) {
  types <- lib_types(lib)
  env <- constants_env(types)
  for (k in seq_len(nrow(skipped))) {
    old <- get0(skipped$name[[k]], envir = env, inherits = FALSE)
    if (!is.null(old) && !is.na(old$kind)) next
    types$seq <- types$seq + 1
    assign(skipped$name[[k]], list(kind = NA_character_, reason = skipped$reason[[k]], seq = types$seq), envir = env)
  }
  invisible()
}

#' The constants a handle knows
#'
#' Lists the constants of a library handle: each enumerator and `#define`
#' constant that [ffi_cdef()] or [ffi_include()] bound into it, and each
#' macro that [ffi_include()] expanded and could not bind as a constant,
#' with why. A `#define` with a `long double` operand is never bound, on
#' any platform, and is listed as skipped by either function. It is the
#' counterpart of [ffi_functions()]; a bound constant's value is
#' `lib$NAME`.
#'
#' @param lib A handle from [ffi_dlopen()].
#' @return A data frame with one row per constant, in the order bound
#'   (within one set of declarations, enumerators before `#define`s; a
#'   constant bound again moves to the end, as a function declared again
#'   does in [ffi_functions()]): `name`; `kind`, the constant's C
#'   kind, `"integer"` (an integer constant or an enumerator, which R
#'   holds as an integer or, past R's integers, as a double), `"double"`
#'   (a floating constant) or `"string"`, and `NA` for a macro that was
#'   skipped; and `reason`, `NA` when `lib$NAME` gives the value, and
#'   otherwise why not: the error reading it raises (a value R cannot hold
#'   exactly), or why the macro was skipped. A macro that names a function
#'   the handle declares is the function, and not listed.
#' @export
#' @examples
#' lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
#' ffi_cdef(lib, "
#'   enum mode { READ = 1, WRITE = 2 };
#'   #define TWO_PI 6.283185307179586
#'   #define NAME \"zuffi\"
#'   #define HUGE_ID 9007199254740993
#' ")
#' ffi_constants(lib)
#' ffi_close(lib)
ffi_constants <- function(lib) {
  lib_handle(lib)
  types <- lib_types(lib)
  env <- constants_env(types)
  names <- ls(env, sorted = FALSE)
  entries <- mget(names, envir = env)
  seq <- vapply(entries, function(e) e$seq, 0)
  # a name declared as a function after it was a constant is the function
  fns <- types$functions
  later_fn <- vapply(names, function(n) {
    f <- get0(n, envir = fns, inherits = FALSE)
    !is.null(f) && f$seq > entries[[n]]$seq
  }, NA)
  keep <- names[!later_fn][order(seq[!later_fn])]
  data.frame(
    name = keep,
    kind = vapply(entries[keep], function(e) e$kind, "", USE.NAMES = FALSE),
    reason = vapply(entries[keep], function(e) e$reason, "", USE.NAMES = FALSE),
    stringsAsFactors = FALSE,
    row.names = NULL
  )
}
