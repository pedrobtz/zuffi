# C declarations as text (design §4.2): the parser in src/zuffi_cdef.c
# reads them into the handle's type table, and this file binds what they
# declare: functions and constants into the handle, structs, unions and
# enums into attr(lib, "types").

#' Declare C functions, types and constants
#'
#' `ffi_cdef()` reads C declarations, as a header writes them, and binds
#' each function into the handle, so that `lib$cos(0)` calls the C
#' function `cos`. It reads functions, `struct`, `union`, `enum` and
#' `typedef` declarations with declarators of any depth, and `#define`
#' constants. It lays out structs as this platform's C compiler does,
#' honouring `__attribute__((packed))`, `aligned(n)` and `#pragma pack`, and
#' evaluates the integer constant expressions of array bounds and
#' enumerators, `sizeof` and casts included.
#'
#' It does not preprocess: `#include`, `#if` and macros with arguments are
#' errors ([ffi_include()] runs a preprocessor first). Other compiler
#' extensions are read and ignored: attributes, `__declspec`, calling
#' conventions, `__extension__`, `inline` and the qualifiers. An
#' `__asm__("name")` label binds the declaration to that symbol.
#'
#' What zuffi cannot lay out or call does not stop the declarations around
#' it (D12): a bit-field, `_Complex`, `_Atomic`, a vector type, a function
#' with a body, or `long double` by value makes that type or function
#' incomplete. A pointer to it still works; its size, its members or a
#' call raise a `zuffi_unsupported_error` that says why, and
#' [ffi_functions()] lists the reason.
#'
#' Each enumerator and `#define` constant is bound into the handle too:
#' an integer when R's integers hold it, a double when a double holds it
#' exactly, a string for a string constant. One that R cannot hold
#' exactly raises an error when it is read; [ffi_constants()] lists
#' them. A function or constant
#' declared again replaces the earlier one; a type declared again must be
#' the same type. A function declared with `()` takes no arguments, as
#' `(void)`, and a pointer to a function or to an array is a `void *`.
#'
#' The declarations are read whole or not at all: an error, which gives
#' the line and column, leaves the handle as it was.
#'
#' @param lib A handle from [ffi_dlopen()].
#' @param text C declarations: one string, or lines that are joined.
#' @param errno `TRUE` to save `errno` (and on Windows `GetLastError()`)
#'   after each call of the functions declared here, for [ffi_errno()].
#' @param annotate What C's types cannot say (design §4.3): a list named
#'   by function, each a list naming its arguments, with [ffi_in()],
#'   [ffi_out()] or [ffi_inout()], and `.return` with [ffi_owned()].
#' @return `lib`, invisibly.
#' @export
#' @examplesIf !is.na(zuffi::zuffi_info()$target)
#' lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
#' ffi_cdef(lib, "
#'   double cos(double x);
#'   typedef struct { double re, im; } cplx;
#'   #define TWO_PI 6.283185307179586
#' ")
#' lib$cos(lib$TWO_PI)
#' ffi_sizeof(lib, "cplx")
#' ffi_functions(lib)
#' ffi_close(lib)
ffi_cdef <- function(lib, text, errno = FALSE, annotate = list()) {
  lib_handle(lib)
  if (!is.character(text) || !length(text) || anyNA(text)) {
    zuffi_abort("`text` must be C declarations, as a character vector with no NA.", "type")
  }
  if (!isTRUE(errno) && !isFALSE(errno)) {
    zuffi_abort("`errno` must be TRUE or FALSE.", "type")
  }
  check_annotate(annotate)
  # each line made UTF-8 first: paste() of text in two encodings
  # translates it to the session's, which C cannot hold (#75)
  text <- paste(enc2utf8(text), collapse = "\n")
  res <- .Call(zuffi_cdef_parse, cdef_table(lib), text)
  if (!is.null(res$error)) {
    cdef_abort(res)
  }
  cdef_bind(lib, res$changes, res$table, errno, annotate)
  # a #define with a `long double` operand is listed, not bound (#44)
  record_skipped(lib, skipped_frame(res$skipped))
  invisible(lib)
}

# Check `annotate` (a list named by function, each a list named by argument).
check_annotate <- function(annotate) {
  if (!is.list(annotate) || (length(annotate) && (is.null(names(annotate)) ||
    !all(nzchar(names(annotate))) || anyDuplicated(names(annotate)) ||
    !all(vapply(annotate, is.list, NA))))) {
    zuffi_abort("`annotate` must be a list named by function, each a list named by argument.", "declare")
  }
}

# Bind what a parse changed (functions, constants, structs, unions and
# enums) and then make `table` the handle's. The bindings go through a
# journal, so that an error part way (an annotation that does not fit,
# say) leaves the handle as it was.
cdef_bind <- function(lib, changes, table, errno, annotate) {
  types <- lib_types(lib)
  funs <- vapply(changes, function(e) if (e$kind == "function") e$name else "", "")
  bad <- setdiff(names(annotate), funs)
  if (length(bad)) {
    zuffi_abort(sprintf("`annotate` names `%s`, which these declarations do not declare as a function.", bad[[1]]), "declare")
  }
  journal <- new_journal()
  done <- FALSE
  on.exit(if (!done) journal$undo())
  for (e in changes) {
    switch(e$kind,
      struct = ,
      union = journal$set(types$structs, e$name, import_aggregate(lib, e)),
      enum = journal$set(types$structs, e$name, import_enum(e)),
      `function` = bind_function(lib, journal, e, errno, annotate[[e$name]] %||% list()),
      constant = bind_constant(lib, journal, e)
    )
  }
  types$cdef <- table
  done <- TRUE
  invisible(lib)
}

# The parser's error, with where it is.
cdef_abort <- function(res) {
  msg <- sprintf("Line %d, column %d: %s.", res$line, res$column, res$error)
  if (res$line == 0L) msg <- paste0(res$error, ".")
  stop(structure(
    class = c("zuffi_declare_error", "zuffi_error", "error", "condition"),
    list(message = msg, call = NULL, line = res$line, column = res$column)
  ))
}

# The handle's parser table, made on first use. A handle restored from a
# saved session has a dead table, which the native side reports.
cdef_table <- function(lib) {
  types <- if (is.null(lib)) global_types() else lib_types(lib)
  if (is.null(types$cdef)) {
    types$cdef <- .Call(zuffi_cdef_new)
  }
  types$cdef
}

# The table that type text without a handle (ffi_arg()) is read against.
global_types <- local({
  types <- NULL
  function() {
    if (is.null(types)) types <<- new_type_table()
    types
  }
})

# User type text as canonical text, read by the parser against the
# handle's declarations (lib = NULL: none) and cached, so
# ffi_cast(p, "int *") parses once. Only what parsed is cached: a name
# that is unknown now may be declared later, and a declared name keeps
# its meaning. A typedef's own alignment comes as the "align" attribute
# (R/types.R).
user_type <- function(lib, text) {
  regex_oom_guard({
    if (!is_string(text) || !nzchar(trimws(text))) {
      zuffi_abort("A C type must be one non-empty string.", "declare")
    }
    types <- if (is.null(lib)) global_types() else lib_types(lib)
    hit <- get0(text, envir = types$cache, inherits = FALSE)
    if (!is.null(hit)) {
      return(hit)
    }
    out <- .Call(zuffi_cdef_typename, cdef_table(lib), enc2utf8(text))
    if (is.list(out)) {
      zuffi_abort(sprintf("Cannot read the C type `%s`: %s.", text, out$error), "declare")
    }
    assign(text, out, envir = types$cache)
    out
  })
}

# Undo for what ffi_cdef() binds: the first old value of each name.
new_journal <- function() {
  log <- list()
  set <- function(env, name, value, active = FALSE) {
    log[[length(log) + 1L]] <<- list(
      env = env, name = name,
      had = exists(name, envir = env, inherits = FALSE),
      active = exists(name, envir = env, inherits = FALSE) && bindingIsActive(name, env),
      old = if (exists(name, envir = env, inherits = FALSE)) {
        if (bindingIsActive(name, env)) activeBindingFunction(name, env) else get(name, envir = env)
      }
    )
    bind(env, name, value, active)
  }
  undo <- function() {
    for (k in rev(seq_along(log))) {
      x <- log[[k]]
      if (x$had) {
        bind(x$env, x$name, x$old, x$active)
      } else if (exists(x$name, envir = x$env, inherits = FALSE)) {
        rm(list = x$name, envir = x$env)
      }
    }
  }
  list(set = set, undo = undo)
}

bind <- function(env, name, value, active = FALSE) {
  if (exists(name, envir = env, inherits = FALSE)) {
    rm(list = name, envir = env)
  }
  if (active) {
    makeActiveBinding(name, value, env)
  } else {
    assign(name, value, envir = env)
  }
}

# A function the parser read: declared through ffi_declare() when zuffi
# can call it, and otherwise a function that raises why not (D12).
bind_function <- function(lib, journal, e, errno, annotate) {
  types <- lib_types(lib)
  f <- if (is.null(e$reason)) {
    symbol <- e$symbol
    # an asm label names the symbol as the object file has it; Apple's
    # dynamic loader adds the leading underscore itself
    if (!identical(symbol, e$name) && os_name() == "macos" && startsWith(symbol, "_")) {
      symbol <- substring(symbol, 2L)
    }
    ffi_declare(lib, e$name, e$ret, e$args, e$variadic, errno, annotate, symbol = symbol)
  } else {
    unsupported_function(e$name, e$reason)
  }
  types$seq <- types$seq + 1
  journal$set(lib, e$name, f)
  journal$set(types$functions, e$name, list(signature = e$signature, seq = types$seq))
}

unsupported_function <- function(name, reason) {
  env <- new.env(parent = environment(ffi_cdef), size = 2L)
  env$.zuffi_reason <- sprintf("`%s` cannot be called: %s", name, reason)
  body <- call("zuffi_abort", as.name(".zuffi_reason"), "unsupported")
  as.function(c(alist(... = ), body), envir = env)
}

# An enumerator or #define constant, as R holds it exactly, or an active
# binding that raises why it cannot; recorded for ffi_constants() with its
# C kind and, for one that cannot be read, the reason.
bind_constant <- function(lib, journal, e) {
  types <- lib_types(lib)
  kind <- switch(e$ctype, string = "string", double = "double", "integer")
  set <- function(value, reason = NA_character_) {
    types$seq <- types$seq + 1
    journal$set(lib, e$name, value, !is.na(reason))
    journal$set(constants_env(types), e$name, list(kind = kind, reason = reason, seq = types$seq))
  }
  fail <- function(msg, class) {
    set(function(value) {
      if (!missing(value)) zuffi_abort(sprintf("`%s` is a C constant.", e$name), "type")
      zuffi_abort(msg, class)
    }, msg)
  }
  if (e$ctype == "string") {
    bytes <- e$value
    if (any(bytes == as.raw(0))) {
      return(fail(sprintf("The string constant `%s` holds a NUL byte, which an R string cannot.", e$name), "encoding"))
    }
    s <- rawToChar(bytes)
    if (!validUTF8(s)) {
      return(fail(sprintf("The string constant `%s` is not valid UTF-8.", e$name), "encoding"))
    }
    Encoding(s) <- "UTF-8"
    return(set(s))
  }
  v <- e$value
  if (e$ctype == "int") {
    if (!isTRUE(e$exact)) {
      return(fail(sprintf("The constant `%s` is an integer that a double does not hold exactly.", e$name), "range"))
    }
    if (abs(v) <= .Machine$integer.max) v <- as.integer(v)
  }
  set(v)
}

#' The functions a handle declares
#'
#' Lists what [ffi_cdef()] declared in a library handle, with whether
#' zuffi can call each one and, if not, why (D12): a type it cannot pass,
#' a symbol the library does not export, a body it skipped, an owned
#' result whose free function is not declared, a closed handle. A function
#' that a later constant of the same name replaced is not listed.
#' [ffi_constants()] lists the constants.
#'
#' @param lib A handle from [ffi_dlopen()].
#' @return A data frame with one row per function, in the order declared:
#'   `name`, `signature` (the declaration as C), `callable` (logical) and
#'   `reason` (`NA` when callable).
#' @export
#' @examples
#' lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
#' ffi_cdef(lib, "double cos(double); int with_body(int x) { return x; }")
#' ffi_functions(lib)
#' ffi_close(lib)
ffi_functions <- function(lib) {
  lib_handle(lib)
  fns <- lib_types(lib)$functions
  names <- declared_functions(lib)
  open <- .Call(zuffi_lib_is_open, lib_handle(lib))
  reason <- vapply(names, function(n) {
    if (!open) {
      return("the library is closed")
    }
    function_reason(get0(n, envir = lib, inherits = FALSE), lib)
  }, "")
  data.frame(
    name = names,
    signature = vapply(names, function(n) fns[[n]]$signature, "", USE.NAMES = FALSE),
    callable = is.na(reason),
    reason = unname(reason),
    stringsAsFactors = FALSE,
    row.names = NULL
  )
}

# The functions a handle declares, in the order declared: not one a later
# constant of the same name replaced, as ffi_constants() leaves out a
# constant a later function replaced (#76).
declared_functions <- function(lib) {
  types <- lib_types(lib)
  fns <- types$functions
  names <- ls(fns, sorted = FALSE)
  seq <- vapply(names, function(n) fns[[n]]$seq, 0)
  consts <- constants_env(types)
  later_const <- vapply(names, function(n) {
    k <- get0(n, envir = consts, inherits = FALSE)
    !is.null(k) && k$seq > fns[[n]]$seq
  }, NA)
  names[!later_const][order(seq[!later_const])]
}

# Why `f` cannot be called, or NA. With `lib`, an owned result's free
# function is checked too, as the call checks it (#76).
function_reason <- function(f, lib = NULL) {
  env <- if (is.function(f) && !is.primitive(f)) environment(f)
  if (is.null(env)) {
    return(NA_character_)
  }
  r <- get0(".zuffi_reason", envir = env, inherits = FALSE)
  if (!is.null(r)) {
    return(r)
  }
  decl <- get0(".zuffi_decl", envir = env, inherits = FALSE)
  if (is.null(decl)) {
    return(NA_character_)
  }
  if (!is.null(decl[[4]])) {
    return(decl[[4]])
  }
  owner <- decl[[10]]
  if (!is.null(owner) && !is.null(lib)) {
    why <- free_fn_problem(get0(owner, envir = lib, inherits = FALSE))
    if (!is.na(why)) {
      return(sprintf("its result is freed by `%s()`, which %s", owner, why))
    }
  }
  NA_character_
}

# Why `f` cannot free a pointer (zuffi_free_fn_problem() in
# src/zuffi_call.c), or NA: one pointer argument, not variadic, callable,
# no struct result.
free_fn_problem <- function(f) {
  decl <- if (is.function(f) && !is.primitive(f)) get0(".zuffi_decl", envir = environment(f), inherits = FALSE)
  if (is.null(decl)) {
    return("is not declared")
  }
  if (!is.na(function_reason(f))) {
    return("cannot be called")
  }
  sig <- .Call(zuffi_decl_signature, decl)
  # kinds as zuffi_akind in src/zuffi.h: 0 void, 1 scalar, 2 pointer, 3 struct
  if (is.null(sig) || length(sig$kind) != 2L || sig$kind[[1]] != 2L) {
    return("does not take exactly one pointer argument")
  }
  if (sig$kind[[2]] == 3L) {
    return("returns a struct by value")
  }
  NA_character_
}

# The declarations of a handle printed back as C (zc_print()): the round
# trip of design §8. `verbose` adds layouts, values and reasons.
cdef_print <- function(lib, verbose = FALSE) {
  .Call(zuffi_cdef_print, cdef_table(lib), verbose)
}

# ---------------------------------------------------------------------------
# Enums (design §6): an integer of class zuffi_enum, printed by name.

new_enum <- function(x, enum) {
  if (is.null(x)) {
    return(x)
  }
  # an enum of unsigned underlying type comes back as a double (design §6's
  # `unsigned int` row): an integer where every value fits one
  if (is.double(x) && !anyNA(x) && all(abs(x) <= .Machine$integer.max)) {
    x <- as.integer(x)
  }
  structure(x, class = "zuffi_enum", enum = enum)
}

# An enum argument or member: an integer, or one of the enum's names (a
# character vector whatever its class). A factor is neither: its values are
# codes, not the names it prints (#51).
enum_value <- function(value, enum, what) {
  if (inherits(value, "zuffi_enum")) {
    return(unclass_enum(value))
  }
  if (is.factor(value)) {
    zuffi_abort(
      sprintf(
        "%s is a factor, whose values are codes, not names: convert it with as.character().",
        what
      ),
      "type"
    )
  }
  if (is.character(value)) {
    i <- match(value, enum$names)
    if (anyNA(value) || anyNA(i)) {
      bad <- value[is.na(i)][[1]]
      zuffi_abort(sprintf("%s: `%s` is not an enumerator of `%s`.", what, bad, enum$name), "type")
    }
    v <- enum$values[i]
    return(if (all(abs(v) <= .Machine$integer.max)) as.integer(v) else v)
  }
  value
}

unclass_enum <- function(x) {
  attr(x, "enum") <- NULL
  unclass(x)
}

#' @export
format.zuffi_enum <- function(x, ...) {
  enum <- attr(x, "enum")
  v <- as.numeric(unclass_enum(x))
  flags <- enum$values[enum$values > 0 & enum$values <= 2^52 & log2(enum$values) == floor(log2(enum$values))]
  names(flags) <- enum$names[match(flags, enum$values)]
  vapply(v, function(val) {
    if (is.na(val)) {
      return("NA")
    }
    exact <- enum$names[enum$values == val]
    if (length(exact)) {
      return(paste(exact, collapse = " = "))
    }
    # a flag value: the single-bit enumerators that make it up
    if (val > 0 && val <= 2^52 && length(flags)) {
      bits <- flags[bitwAnd_dbl(val, flags) == flags]
      bits <- bits[!duplicated(bits)]
      if (length(bits) && sum(bits) == val) {
        return(paste(names(bits), collapse = " | "))
      }
    }
    format(val, scientific = FALSE)
  }, "")
}

# bitwAnd() for whole doubles up to 2^52, one bit value at a time.
bitwAnd_dbl <- function(x, bits) {
  vapply(bits, function(b) if (floor(x / b) %% 2 == 1) b else 0, 0)
}

#' @export
print.zuffi_enum <- function(x, ...) {
  cat("<zuffi_enum ", attr(x, "enum")$name, ">\n", sep = "")
  print(noquote(format(x)))
  invisible(x)
}

#' @export
as.character.zuffi_enum <- function(x, ...) format(x)

#' @export
`[.zuffi_enum` <- function(x, i) {
  new_enum(unclass_enum(x)[i], attr(x, "enum"))
}
