# The unexported declaration entry (roadmap Stage 2): binds into `lib` an R
# function that calls the C function `name`. Types are C type names, the
# form Stage 4's parser produces for each declaration:
#
#   name      the function's name, one string
#   ret       its result type, one type name ("void" for none)
#   args      its argument types, a character vector; its names, where they
#             are syntactic and unique, become the R function's argument
#             names, and a1, a2, ... otherwise
#   variadic  TRUE when the declaration ends in `...`; each argument there
#             is given with ffi_arg(value, type)
#   errno     TRUE to clear errno before each call and save it after
#             (ffi_errno(); on Windows GetLastError() too, ffi_last_error())
#
# A function zuffi cannot call (a type it does not pass by value, a symbol
# the library lacks, no libffi target) is still declared; calling it raises
# the error that says why (D12).
ffi_declare <- function(lib, name, ret, args = character(), variadic = FALSE,
                        errno = FALSE) {
  handle <- lib_handle(lib)
  if (!is_string(name) || !nzchar(name)) {
    zuffi_abort("`name` must be one non-empty string.", "declare")
  }
  if (!is_string(ret)) {
    zuffi_abort("`ret` must be one C type name.", "declare")
  }
  if (!is.character(args)) {
    zuffi_abort("`args` must be a character vector of C type names.", "declare")
  }
  if (!isTRUE(variadic) && !isFALSE(variadic)) {
    zuffi_abort("`variadic` must be TRUE or FALSE.", "declare")
  }
  if (!isTRUE(errno) && !isFALSE(errno)) {
    zuffi_abort("`errno` must be TRUE or FALSE.", "declare")
  }
  ret <- canonical_type(ret, "result type")
  types <- canonical_type(unname(args), "argument type")
  argnames <- argument_names(names(args), length(args))
  zuint64 <- identical(attr(lib, "int64"), "zuint")
  decl <- .Call(
    zuffi_declare, handle, name, ret, types, argnames, variadic, errno,
    zuint64
  )
  table <- c_types()
  kind <- table$kind[match(ret, table$name)]
  needs_zuint <- kind == "int128" || (zuint64 && kind == "wide")
  if (is.null(decl[[4]]) && needs_zuint &&
    !requireNamespace("zuint", quietly = TRUE)) {
    decl[[4]] <- sprintf("its result, C `%s`, arrives as a zuint type, and the zuint package is not installed", ret)
  }

  fixed <- lapply(argnames, as.name)
  values <- as.call(c(as.name("list"), fixed))
  body <- if (variadic) {
    call(".Call", as.name("zuffi_call_var"), as.name(".zuffi_decl"), values, quote(list(...)))
  } else {
    call(".Call", as.name("zuffi_call"), as.name(".zuffi_decl"), values)
  }
  if (ret == "void") {
    body <- call("invisible", body)
  }
  formals <- rep(list(quote(expr = )), length(argnames))
  names(formals) <- argnames
  if (variadic) {
    formals <- c(formals, alist(... = ))
  }
  # The declaration lives in the function's environment, a child of the
  # namespace, so the function prints as the call it makes.
  env <- new.env(parent = environment(ffi_declare), size = 1L)
  env$.zuffi_decl <- decl
  f <- as.function(c(formals, body), envir = env)
  assign(name, f, envir = lib)
  invisible(f)
}

argument_names <- function(given, n) {
  default <- sprintf("a%d", seq_len(n))
  if (is.null(given)) {
    return(default)
  }
  ok <- !is.na(given) & nzchar(given) & make.names(given) == given &
    given != "..."
  out <- ifelse(ok, given, default)
  if (anyDuplicated(out)) default else out
}

#' A typed argument for a variadic function
#'
#' C does not say what type an argument given through `...` has, and libffi
#' must know it: on Apple arm64 such arguments are even passed differently
#' from named ones. So each one is typed at the call, `lib$printf("%ld\n",
#' ffi_arg(3, "long"))`, and an argument given without `ffi_arg()` is an
#' error rather than a guess (design §4.1).
#'
#' C promotes `float` to `double`, and `bool`, `char`, `short` and the
#' 8- and 16-bit integer types to `int`, in a variadic call, so those types
#' are refused here: give the promoted type.
#'
#' @param value The value, converted at the call by the rules of `type`
#'   (design §6).
#' @param type A C type name, such as `"long"`, `"double"` or
#'   `"const char *"`.
#' @return An object of class `zuffi_arg`.
#' @export
#' @examples
#' ffi_arg(3, "long")
#' ffi_arg("text", "const char *")
ffi_arg <- function(value, type) {
  if (!is_string(type)) {
    zuffi_abort("`type` must be one C type name.", "variadic")
  }
  canon <- canonical_type(type)
  table <- c_types()
  i <- match(canon, table$name)
  if (!table$varargs[[i]]) {
    promoted <- switch(table$kind[[i]],
      float = "double",
      int = ,
      bool = "int",
      NA_character_
    )
    msg <- if (is.na(promoted)) {
      sprintf("C `%s` cannot be passed as a variadic argument.", canon)
    } else {
      sprintf("C promotes `%s` to `%s` in a variadic call; give `%s`.", canon, promoted, promoted)
    }
    zuffi_abort(msg, "variadic")
  }
  structure(list(value, i - 1L), class = "zuffi_arg")
}

#' @export
print.zuffi_arg <- function(x, ...) {
  cat("<zuffi_arg ", c_types()$name[[x[[2]] + 1L]], ">\n", sep = "")
  print(x[[1]])
  invisible(x)
}
