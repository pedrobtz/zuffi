# The declaration entry under ffi_cdef() (R/cdef.R): an R function that
# calls the C function `name`, at `symbol` in the library. Types are the
# parser's canonical text (R/types.R):
#
#   ret       the result type ("void" for none)
#   args      the argument types, a character vector; its names, where they
#             are syntactic and unique, become the R function's argument
#             names, and a1, a2, ... otherwise
#   variadic  TRUE when the declaration ends in `...`; each argument there
#             is given with ffi_arg(value, type)
#   errno     TRUE to clear errno before each call and save it after
#             (ffi_errno(); on Windows GetLastError() too, ffi_last_error())
#   annotate  what C's types cannot say (design §4.3): a list naming
#             arguments, each ffi_in(), ffi_out() or ffi_inout(), and
#             `.return = ffi_owned("free_fn")`
#
# A function zuffi cannot call (a type it does not pass by value, a symbol
# the library lacks, no libffi target) is still declared; calling it raises
# the error that says why (D12).
#
# `target`, a zuffi_ptr, makes a declaration of the function at that address
# instead of a library symbol (ffi_cast() to a function-pointer type); `lib`
# may then be NULL, for a callback that belongs to no library.
#
# Under regex_oom_guard() (#49): requireNamespace("zuint") can load zuint,
# and loadNamespace() reads version numbers with regular expressions.
ffi_declare <- function(lib, name, ret, args = character(), variadic = FALSE,
                        errno = FALSE, annotate = list(), symbol = name, target = NULL) {
  regex_oom_guard({
    handle <- if (is.null(lib) && !is.null(target)) NULL else lib_handle(lib)
    if (!is_string(name) || !nzchar(name)) {
      zuffi_abort("`name` must be one non-empty string.", "declare")
    }
    if (!is_string(ret)) {
      zuffi_abort("`ret` must be one C type name.", "declare")
    }
    if (!is.character(args) || anyNA(args)) {
      zuffi_abort("`args` must be a character vector of C type names.", "declare")
    }
    if (!isTRUE(variadic) && !isFALSE(variadic)) {
      zuffi_abort("`variadic` must be TRUE or FALSE.", "declare")
    }
    if (!isTRUE(errno) && !isFALSE(errno)) {
      zuffi_abort("`errno` must be TRUE or FALSE.", "declare")
    }
    if (!is.list(annotate) || (length(annotate) && (is.null(names(annotate)) ||
      !all(nzchar(names(annotate))) || anyDuplicated(names(annotate))))) {
      zuffi_abort(sprintf("`annotate` for `%s` must be a list named by argument, and `.return`.", name), "declare")
    }
    argnames <- argument_names(names(args), length(args))
    bad <- setdiff(names(annotate), c(argnames, ".return"))
    if (length(bad)) {
      zuffi_abort(sprintf("`annotate` for `%s` names `%s`, which is not an argument.", name, bad[[1]]), "declare")
    }
    for (a in annotate) {
      if (!inherits(a, "zuffi_annotation")) {
        zuffi_abort("Each annotation must come from ffi_in(), ffi_out(), ffi_inout() or ffi_owned().", "declare")
      }
    }
    types <- c(unname(args), ret)
    infos <- lapply(types, function(t) type_info(lib, t))
    n <- length(args)
    specs <- vector("list", n + 1L)
    for (i in seq_len(n + 1L)) {
      an <- if (i <= n) annotate[[argnames[[i]]]] else annotate[[".return"]]
      specs[[i]] <- spec_of(lib, infos[[i]], an, if (i <= n) argnames[[i]] else ".return", i > n)
    }
    typenames <- vapply(infos, function(x) x$text, "")
    owner <- annotate[[".return"]]$free
    zuint64 <- identical(attr(lib, "int64"), "zuint")
    decl <- .Call(
      zuffi_declare, handle, symbol, specs, typenames, argnames, variadic, errno,
      zuint64, lib, owner, target
    )
    if (is.null(decl[[4]])) {
      decl[4] <- list(zuint_reason(lib, infos, specs, argnames, ret, zuint64))
    }

    plan <- call_plan(lib, argnames, infos[seq_len(n)], annotate)
    given <- argnames[plan$given]
    fixed <- lapply(given, as.name)
    # The body reaches what it calls by names that start with a dot, which
    # no argument has (argument_names()), so that no C parameter shadows
    # them (#78): `body_aliases` below.
    values <- as.call(c(as.name(".zuffi_list"), fixed))
    var <- if (variadic) quote(.zuffi_list(...))
    body <- if (plan$simple) {
      if (variadic) {
        call(".Call", as.name(".zuffi_call_var"), as.name(".zuffi_decl"), values, var)
      } else {
        call(".Call", as.name(".zuffi_call"), as.name(".zuffi_decl"), values)
      }
    } else {
      as.call(c(as.name(".zuffi_invoke"), as.name(".zuffi_decl"), as.name(".zuffi_plan"), values, var))
    }
    enum <- infos[[n + 1L]]$enum
    if (!is.null(enum)) {
      body <- if (plan$has_out) {
        call(".zuffi_enum_result", body, as.name(".zuffi_enum"))
      } else {
        call(".zuffi_new_enum", body, as.name(".zuffi_enum"))
      }
    }
    if (infos[[n + 1L]]$kind == "void" && !plan$has_out) {
      body <- call(".zuffi_invisible", body)
    }
    formals <- rep(list(quote(expr = )), length(given))
    names(formals) <- given
    if (variadic) {
      formals <- c(formals, alist(... = ))
    }
    # The declaration lives in the function's environment, a child of the
    # namespace, so the function prints as the call it makes.
    env <- new.env(parent = environment(ffi_declare), size = 3L)
    env$.zuffi_decl <- decl
    if (!plan$simple) env$.zuffi_plan <- plan
    if (!is.null(enum)) env$.zuffi_enum <- enum
    as.function(c(formals, body), envir = env)
  })
}

# Why a declaration cannot be called here because a value it returns
# would be a zuint one and zuint is not installed, or NULL: the result, and
# out and inout buffers, which C has written by the time they convert
# (#74). Pointer reads and members raise it as they read
# (zuint_from_storage()).
zuint_reason <- function(lib, infos, specs, argnames, ret, zuint64) {
  needs <- function(code) {
    kind <- c_types()$kind[[code + 1L]]
    kind == "int128" || (zuint64 && kind == "wide")
  }
  n <- length(argnames)
  what <- NULL
  if (infos[[n + 1L]]$kind == "scalar" && needs(infos[[n + 1L]]$code)) {
    what <- sprintf("its result, C `%s`,", ret)
  }
  for (i in seq_len(n)) {
    sp <- specs[[i]]
    if (is.null(what) && sp[[1]] == 2L && sp[[4]] %in% 3:4 && sp[[2]] >= 0L && needs(sp[[2]])) {
      what <- sprintf("its buffer `%s`, of C `%s`,", argnames[[i]], sp[[3]])
    }
  }
  if (is.null(what) || zuint_available()) {
    return(NULL)
  }
  sprintf("%s arrives as a zuint type, and the zuint package is not installed", what)
}

# What the bodies of generated functions (here and in R/uniffi.R) call,
# under names that start with a dot, which no argument can have, so that a
# C parameter named `zuffi_call` or `list` shadows nothing (#78). .onLoad()
# (R/zzz.R) binds each in the namespace, once the native routines exist,
# so a function saved with its library still serialises only a reference
# to the namespace.
body_aliases <- c(
  .zuffi_list = "list", .zuffi_invisible = "invisible", .zuffi_call = "zuffi_call",
  .zuffi_call_var = "zuffi_call_var", .zuffi_invoke = "zuffi_invoke",
  .zuffi_new_enum = "new_enum", .zuffi_enum_result = "enum_result",
  .zuffi_uniffi_call = "zuffi_uniffi_call"
)

# A result with out-buffers is list(value, ...): the enum is its value.
enum_result <- function(x, enum) {
  x[[1]] <- new_enum(x[[1]], enum)
  x
}

argument_names <- function(given, n) {
  default <- sprintf("a%d", seq_len(n))
  if (is.null(given) || !n) {
    return(default)
  }
  ok <- !is.na(given) & nzchar(given) & make.names(given) == given &
    given != "..." & !startsWith(given, ".")
  out <- ifelse(ok, given, default)
  if (anyDuplicated(out)) default else out
}

# The native side's description of one argument or the result (see
# zarg_of() in src/zuffi_call.c): list(kind, code, tag, dir, elsize, size,
# layout, reason).
spec_of <- function(lib, info, annotation, name, is_result) {
  dirs <- c(none = 0L, const = 1L, `in` = 2L, inout = 3L, out = 4L)
  kind <- switch(info$kind, void = 0L, scalar = 1L, pointer = 2L, struct = 3L, union = 3L, array = 2L)
  code <- -1L
  tag <- NULL
  dir <- 0L
  elsize <- 1L
  size <- 0
  layout <- NULL
  reason <- NULL
  if (info$kind == "array") {
    if (is_result) {
      zuffi_abort("A C function cannot return an array.", "declare")
    }
    # an array parameter is a pointer to its first element, as in C
    info <- list(kind = "pointer", to = info$elem$text, pconst = FALSE, text = paste(info$elem$text, "*"))
  }
  if (!is.null(annotation)) {
    if (annotation$dir == "owned") {
      if (!is_result) {
        zuffi_abort(sprintf("ffi_owned() describes a result, and `%s` is an argument; give it as `.return`.", name), "declare")
      }
      if (info$kind != "pointer") {
        zuffi_abort("ffi_owned() needs a pointer result.", "declare")
      }
    } else {
      if (is_result) {
        zuffi_abort("Only ffi_owned() describes a result.", "declare")
      }
      if (info$kind != "pointer") {
        zuffi_abort(sprintf("`%s` is not a pointer, so it has no direction.", name), "declare")
      }
      if (isTRUE(info$pconst) && annotation$dir %in% c("out", "inout")) {
        zuffi_abort(sprintf("`%s` points to const data, which C does not write.", name), "declare")
      }
    }
  }
  if (info$kind == "scalar") {
    code <- info$code
  } else if (info$kind == "pointer") {
    tag <- info$to
    pointee <- pointee_info(lib, info)
    if (!is.null(pointee)) {
      if (pointee$kind == "scalar") code <- pointee$code
      if (!is.na(pointee$size %||% NA)) elsize <- as.integer(pointee$size)
      # an out buffer is `len` elements, which a type of no known size
      # does not give (#69, D12: refused when called)
      if (!is.null(annotation) && annotation$dir == "out" && is.na(pointee$size %||% NA)) {
        reason <- sprintf("`%s` is an out buffer of C `%s`, whose size zuffi does not know", name, pointee$text)
      }
    }
    dir <- if (!is.null(annotation) && annotation$dir != "owned") {
      dirs[[annotation$dir]]
    } else if (isTRUE(info$pconst)) {
      dirs[["const"]]
    } else {
      dirs[["none"]]
    }
    if (dir == dirs[["in"]] && isTRUE(info$pconst)) dir <- dirs[["const"]]
  } else if (info$kind %in% c("struct", "union")) {
    tag <- info$text
    reason <- by_value_problem(info)
    if (is.null(reason)) {
      size <- info$size
      layout <- ffi_layout(info)
    }
  }
  list(kind, code, tag, dir, elsize, size, layout, reason)
}

# What a pointer points to, or NULL for `void *`.
pointee_info <- function(lib, info) {
  if (info$to == "void") {
    return(NULL)
  }
  type_info(lib, info$to)
}

# How the R function's arguments become the C function's: which arguments
# the caller gives, which are filled from a buffer's length (ffi_in(len),
# ffi_inout(len)), which buffers are allocated from a length
# (ffi_out(len)), and which by-value structs may come as named lists.
call_plan <- function(lib, argnames, infos, annotate) {
  n <- length(argnames)
  given <- rep(TRUE, n)
  fill <- integer()
  fill_from <- integer()
  fill_elem <- list()
  out <- integer()
  out_len <- list()
  structs <- integer()
  enums <- integer()
  has_out <- FALSE
  for (i in seq_len(n)) {
    a <- annotate[[argnames[[i]]]]
    if (infos[[i]]$kind %in% c("struct", "union")) structs <- c(structs, i)
    if (!is.null(infos[[i]]$enum)) enums <- c(enums, i)
    if (is.null(a) || a$dir == "owned") next
    has_out <- has_out || a$dir %in% c("out", "inout")
    # the result is list(value, <out names>): one named `value` would be
    # reachable only by position (#79)
    if (a$dir %in% c("out", "inout") && argnames[[i]] == "value") {
      zuffi_abort(sprintf(
        "`%s` is an %s buffer named `value`, which is the name of the call's result; pass a zuffi_ptr with no direction instead.",
        argnames[[i]], a$dir
      ), "declare")
    }
    if (a$dir == "out") {
      given[[i]] <- FALSE
      out <- c(out, i)
      if (is.character(a$len)) {
        j <- match(a$len, argnames)
        if (is.na(j) || j == i) {
          zuffi_abort(sprintf("The length of `%s` names `%s`, which is not another argument.", argnames[[i]], a$len), "declare")
        }
      }
      out_len[[length(out_len) + 1L]] <- a$len
    } else if (!is.null(a$len)) {
      j <- match(a$len, argnames)
      if (is.na(j) || j == i) {
        zuffi_abort(sprintf("The length of `%s` names `%s`, which is not another argument.", argnames[[i]], a$len), "declare")
      }
      if (infos[[j]]$kind != "scalar" || !c_types()$kind[[infos[[j]]$code + 1L]] %in% c("int", "wide")) {
        zuffi_abort(sprintf("`%s` holds a length, so it must be an integer type.", a$len), "declare")
      }
      if (j %in% fill) {
        zuffi_abort(sprintf("`%s` is the length of two buffers.", a$len), "declare")
      }
      given[[j]] <- FALSE
      fill <- c(fill, j)
      fill_from <- c(fill_from, i)
      fill_elem[[length(fill_elem) + 1L]] <- buffer_element(lib, infos[[i]])
    }
  }
  for (k in seq_along(out)) {
    l <- out_len[[k]]
    if (is.character(l) && !given[[match(l, argnames)]]) {
      zuffi_abort(sprintf("The length of `%s` comes from `%s`, which the caller does not give.", argnames[[out[[k]]]], l), "declare")
    }
  }
  list(
    simple = !length(fill) && !length(out) && !length(structs) && !length(enums),
    has_out = has_out, n = n, names = argnames, given = which(given),
    fill = fill, fill_from = fill_from, fill_elem = fill_elem, out = out, out_len = out_len,
    structs = structs, struct_types = lapply(infos[structs], function(x) x$text),
    enums = enums, enum_types = lapply(infos[enums], function(x) x$enum),
    lib = lib
  )
}

# A buffer argument's element, for the length filled from it: its tag (as
# a zuffi_ptr to it carries) and size, "void" and 1 for `void *`.
buffer_element <- function(lib, info) {
  if (info$kind == "array") {
    return(list(tag = info$elem$text, size = info$elem$size))
  }
  pointee <- pointee_info(lib, info)
  if (is.null(pointee)) {
    return(list(tag = "void", size = 1))
  }
  list(tag = info$to, size = pointee$size)
}

# The element count of a buffer given for an ffi_in(len) or ffi_inout(len)
# argument: a vector's length, or a zuffi_ptr's known size in elements of
# the declared type (#70).
buffer_length <- function(x, elem, name) {
  if (is.null(x)) {
    return(0L)
  }
  if (!inherits(x, "zuffi_ptr")) {
    return(length(x))
  }
  p <- ptr_info(x)
  if (elem$tag != "void" && p$type != elem$tag) {
    zuffi_abort(sprintf("Argument `%s` is a pointer to `%s`, not to `%s`; convert it with ffi_cast().", name, p$type, elem$tag), "type")
  }
  if (is.na(p$size)) {
    zuffi_abort(sprintf("zuffi does not know how many elements argument `%s` points to, so it cannot pass its length.", name), "bounds")
  }
  if (is.na(elem$size %||% NA)) {
    zuffi_abort(sprintf("Argument `%s` points to C `%s`, whose size zuffi does not know, so it cannot pass its length.", name, elem$tag), "bounds")
  }
  p$size %/% elem$size
}

# The call of a declaration whose arguments need work in R first: lengths
# filled, out lengths given, named lists made into structs.
zuffi_invoke <- function(decl, plan, values, var = NULL) {
  full <- vector("list", plan$n)
  full[plan$given] <- values
  for (k in seq_along(plan$fill)) {
    i <- plan$fill_from[[k]]
    full[plan$fill[[k]]] <- list(buffer_length(full[[i]], plan$fill_elem[[k]], plan$names[[i]]))
  }
  for (k in seq_along(plan$out)) {
    l <- plan$out_len[[k]]
    full[plan$out[[k]]] <- list(if (is.character(l)) full[[match(l, plan$names)]] else l)
  }
  for (k in seq_along(plan$structs)) {
    i <- plan$structs[[k]]
    v <- full[[i]]
    if (is.list(v) && !inherits(v, "zuffi_ptr")) {
      full[i] <- list(new_value(plan$lib, plan$struct_types[[k]], v, plan$names[[i]]))
    }
  }
  for (k in seq_along(plan$enums)) {
    i <- plan$enums[[k]]
    full[i] <- list(enum_value(full[[i]], plan$enum_types[[k]], sprintf("argument `%s`", plan$names[[i]])))
  }
  if (is.null(var)) {
    .Call(zuffi_call, decl, full)
  } else {
    .Call(zuffi_call_var, decl, full, var)
  }
}

#' Annotations: what a C declaration cannot say
#'
#' C's types do not say which pointer arguments a function reads, which it
#' writes, how long a buffer is, or who frees a pointer it returns. These
#' annotations say it, for the declarations they are given to (design
#' §4.3).
#'
#' * `ffi_in(len)`: an R vector the function reads. For a non-`const`
#'   pointer it is copied, so the function may write into the copy and the
#'   vector stays as it was; a `const` pointer is passed with no copy.
#' * `ffi_out(len)`: a buffer the function fills. zuffi allocates `len`
#'   elements, the function writes them, and the call returns them.
#' * `ffi_inout(len)`: an R vector copied into a buffer that the function
#'   reads and writes; the call returns the buffer.
#' * `ffi_owned(free_fn)`: the result is a pointer that `free_fn`, a
#'   function of the same library, frees: zuffi frees it when the pointer
#'   is collected, or at [ffi_free()].
#'
#' For `ffi_in()` and `ffi_inout()`, `len` names the argument that holds
#' the buffer's length: the caller no longer gives it, and zuffi passes the
#' vector's length or, for a `zuffi_ptr`, the number of elements its known
#' size holds (a pointer of unknown size, or to another type, is an
#' error). For `ffi_out()`, `len` is the number of elements, or
#' the name of the argument the caller gives it in. Lengths count
#' elements; bytes for `void *`.
#'
#' A function with `ffi_out()` or `ffi_inout()` arguments returns a list:
#' `value`, its result, and one element per such argument, so such an
#' argument may not be named `value`. Buffers of
#' `void`, `char`, `unsigned char` and `uint8_t` come back as raw vectors,
#' buffers of structs, unions or pointers as a `zuffi_ptr` to their `len`
#' elements, in memory R owns (read them with `p[i]`), and the others as
#' their type's R vector (design §6).
#'
#' @param len For `ffi_in()` and `ffi_inout()`, the name of the length
#'   argument, or `NULL`. For `ffi_out()`, a number of elements, or the
#'   name of the argument that gives it.
#' @param free_fn The name of the library function that frees the result.
#' @return An annotation, of class `zuffi_annotation`.
#' @export
#' @examples
#' ffi_out(len = "n")
#' ffi_owned("free")
ffi_in <- function(len = NULL) {
  new_annotation("in", len_name(len, "ffi_in"))
}

#' @rdname ffi_in
#' @export
ffi_out <- function(len) {
  if (missing(len)) {
    zuffi_abort("ffi_out() needs `len`: a number of elements, or the argument that gives it.", "declare")
  }
  if (is.numeric(len)) {
    if (length(len) != 1 || is.na(len) || len < 0 || len != trunc(len) || !is.finite(len)) {
      zuffi_abort("`len` must be one whole number of elements, or an argument name.", "declare")
    }
  } else {
    len <- len_name(len, "ffi_out")
  }
  new_annotation("out", len)
}

#' @rdname ffi_in
#' @export
ffi_inout <- function(len = NULL) {
  new_annotation("inout", len_name(len, "ffi_inout"))
}

#' @rdname ffi_in
#' @export
ffi_owned <- function(free_fn) {
  if (!is_string(free_fn) || !nzchar(free_fn)) {
    zuffi_abort("`free_fn` must be the name of a function of the library.", "declare")
  }
  structure(list(dir = "owned", len = NULL, free = free_fn), class = "zuffi_annotation")
}

len_name <- function(len, fun) {
  if (is.null(len)) {
    return(NULL)
  }
  if (!is_string(len) || !nzchar(len)) {
    zuffi_abort(sprintf("%s(): `len` must name an argument.", fun), "declare")
  }
  len
}

new_annotation <- function(dir, len) {
  structure(list(dir = dir, len = len, free = NULL), class = "zuffi_annotation")
}

#' @export
print.zuffi_annotation <- function(x, ...) {
  what <- switch(x$dir,
    owned = sprintf("ffi_owned(%s)", deparse(x$free)),
    sprintf("ffi_%s(%s)", x$dir, if (is.null(x$len)) "" else paste("len =", deparse(x$len)))
  )
  cat("<zuffi_annotation> ", what, "\n", sep = "")
  invisible(x)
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
  canon <- user_type(NULL, type)
  table <- c_types()
  i <- match(canon, table$name)

  if (is.na(i) || canon %in% c("void", "void *")) {
    zuffi_abort(sprintf("C `%s` cannot be passed as a variadic argument.", canon), "variadic")
  }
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
