#' R functions as C function pointers
#'
#' `ffi_callback()` makes a C function pointer that calls `fun`, for a C
#' function that takes one: a comparator for `qsort()`, a handler a library
#' keeps and calls later. It is made with libffi's closure API (design
#' §4.5).
#'
#' `type` is the pointer's C type, as a header writes it:
#' `"int (*)(const void *, const void *)"`, or the name of a typedef of
#' one that `lib` declares. Arguments reach `fun` as R values by the rules
#' of design §6: numbers and strings as R vectors, pointers as borrowed
#' [zuffi_ptr][ffi_new()] objects (`NULL` for a null pointer), structs by
#' value as a copy, enums as `zuffi_enum` integers. What `fun` returns is
#' converted back exactly, or the conversion fails as a call's argument
#' would: a struct result may also be a named list, an enum result an
#' enumerator's name, and a string or pointer result stays valid until the
#' callback is next called.
#'
#' **Lifetime.** Passing a callback to a call keeps it alive for that call.
#' A library that keeps the pointer and calls it later needs it for longer:
#' with `lib`, the callback lives as long as that library stays loaded,
#' whatever happens to the R object. [ffi_close()] keeps the library loaded
#' (see [ffi_dlopen()]), so the callback lives until R exits; only a close
#' with `unload = TRUE` that leaves the library unloaded releases it.
#' To free a callback made with `lib` sooner, keep its R object, and call
#' `ffi_free(cb)` once the library has dropped the pointer (with its own
#' unregister call, say). One whose R object is dropped lives until R
#' exits, and keeps `fun` and its environment alive with it.
#' Without `lib`, the R object must be kept, and a callback collected while
#' C still holds its pointer crashes the process. [ffi_free()] frees one at
#' once, with `lib` or without. `lib` is also where the type names in
#' `type` are read.
#'
#' **Errors and other jumps.** An error, an interrupt or a restart in
#' `fun` must not jump across the library's frames, which would corrupt the
#' process. So the callback returns `default` to the library instead, and
#' every later callback of the same call returns `default` without running
#' R; once the library has returned, the error (or the interrupt, or the
#' restart) carries on as it would have. The library itself keeps running
#' until it returns: `qsort()` finishes its sort with a comparator that
#' answers `default`. A library with a way to stop early needs `default`
#' set to the value that asks for it. A callback that fails outside any
#' call zuffi made, as when a library runs it from a finaliser, turns its
#' error into a warning of class `zuffi_callback_warning` and returns
#' `default`.
#'
#' **Threads.** A callback runs R only on R's main thread. Called from
#' another thread, it returns `default` there without touching R, and the
#' next call zuffi makes from R raises a `zuffi_thread_error` that names it
#' (design D6).
#'
#' Where the system refuses the executable memory a callback needs,
#' `ffi_callback()` raises a `zuffi_closure_error` and calls into C still
#' work; [zuffi_info()]'s `closures` says whether callbacks can be made.
#'
#' @param fun An R function, called with one argument per C parameter.
#' @param type The C type of the function pointer, as text.
#' @param lib `NULL`, or a handle from [ffi_dlopen()] whose library keeps
#'   the callback alive while it is loaded, and which declares the types
#'   `type` names.
#' @param default The value the callback returns when it cannot run `fun`
#'   or `fun` fails; `NULL` for the zero of the result type (a null
#'   pointer, an all-zero struct). Checked as a result is. A `void`
#'   callback takes `NULL` only.
#' @return A callback: a `zuffi_ptr` of class `zuffi_callback`, which a
#'   call takes for a function-pointer argument. [ffi_cast()] to its type
#'   makes an R function that calls it through C.
#' @export
#' @examplesIf !is.na(zuffi::zuffi_info()$target)
#' lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
#' ffi_cdef(lib, "void qsort(void *base, size_t n, size_t size,
#'                           int (*cmp)(const void *, const void *));")
#' cmp <- ffi_callback(function(a, b) {
#'   x <- ffi_cast(a, "double *")[1]
#'   y <- ffi_cast(b, "double *")[1]
#'   as.integer(sign(x - y))
#' }, "int (*)(const void *, const void *)")
#' x <- ffi_new(lib, "double[4]", c(3, 1, 4, 2))
#' lib$qsort(x, 4, 8, cmp)
#' x[]
#' ffi_close(lib)
ffi_callback <- function(fun, type, lib = NULL, default = NULL) {
  # requireNamespace("zuint") below can load zuint, and loadNamespace()
  # reads version numbers with regular expressions (#49)
  regex_oom_guard({
    name <- callback_name(substitute(fun))
    if (!is.function(fun)) {
      zuffi_abort("`fun` must be an R function.", "type")
    }
    if (!is.null(lib)) {
      handle <- lib_handle(lib)
      if (!.Call(zuffi_lib_is_open, handle)) {
        zuffi_abort("The library is closed.", "closed")
      }
    }
    if (!is_string(type) || !nzchar(type)) {
      zuffi_abort("`type` must be one C type, such as \"int (*)(const void *, const void *)\".", "declare")
    }
    sig <- fn_type(lib, type)
    if (!is.null(sig$error)) {
      zuffi_abort(sprintf("Cannot read the callback type `%s`: %s.", type, sig$error), "declare")
    }
    if (isTRUE(sig$variadic)) {
      zuffi_abort(sprintf("Callback `%s`: `%s` is variadic, and a callback cannot be.", name, sig$text), "unsupported")
    }
    if (!is.null(sig$reason)) {
      zuffi_abort(sprintf("Callback `%s` cannot have type `%s`: %s.", name, sig$text, sig$reason), "unsupported")
    }
    n <- length(sig$args)
    infos <- lapply(c(sig$args, sig$ret), function(t) type_info(lib, t))
    specs <- lapply(seq_along(infos), function(i) {
      spec_of(lib, infos[[i]], NULL, sprintf("a%d", i), i > n)
    })
    zuint64 <- !is.null(lib) && identical(attr(lib, "int64"), "zuint")
    kinds <- vapply(infos, function(x) {
      if (x$kind == "scalar") c_types()$kind[[x$code + 1L]] else x$kind
    }, "")
    if ((any(kinds == "int128") || (zuint64 && any(kinds[seq_len(n)] == "wide"))) &&
      !requireNamespace("zuint", quietly = TRUE)) {
      zuffi_abort(sprintf("Callback `%s`: its arguments arrive as zuint types, and the zuint package is not installed.", name), "unsupported")
    }
    default <- callback_default(default, infos[[n + 1L]], lib)
    cb <- .Call(
      zuffi_callback_new, callback_adapter(fun, infos, lib), specs,
      vapply(infos, function(x) x$text, ""), default, zuint64, lib, name, sig$text
    )
    if (!is.null(lib)) {
      .Call(zuffi_callback_tie, cb, TRUE)
      types <- lib_types(lib)
      types$callbacks <- c(types$callbacks, list(cb))
    }
    cb
  })
}

# The callbacks a handle keeps (`lib =`), less those freed: a freed one
# left in the list would keep its function, and all that function
# captured, as long as the handle lives (#57).
forget_freed_callbacks <- function(lib) {
  types <- lib_types(lib)
  live <- vapply(
    types$callbacks,
    function(cb) .Call(zuffi_ptr_info, cb)$own != "freed",
    NA
  )
  types$callbacks <- types$callbacks[live]
  invisible(lib)
}

# A pointer-to-function type read against the handle's declarations:
# list(ret, args, variadic, reason, text), or list(error, line, column).
fn_type <- function(lib, text) {
  .Call(zuffi_cdef_fntype, cdef_table(lib), enc2utf8(text))
}

callback_name <- function(expr) {
  text <- if (is.name(expr)) as.character(expr) else deparse(expr, width.cutoff = 60L)[[1]]
  if (nchar(text) > 60L) paste0(substr(text, 1L, 57L), "...") else text
}

# What the native side cannot do with a callback's values on its own:
# enum arguments made zuffi_enum, an enum result given by name, a struct
# result given as a named list, a string result made UTF-8 so that C reads
# the R string's own bytes.
callback_adapter <- function(fun, infos, lib) {
  n <- length(infos) - 1L
  ret <- infos[[n + 1L]]
  enums <- which(vapply(infos[seq_len(n)], function(x) !is.null(x$enum), NA))
  string_ret <- ret$kind == "scalar" && identical(ret$text, "const char *")
  struct_ret <- ret$kind %in% c("struct", "union")
  if (!length(enums) && is.null(ret$enum) && !string_ret && !struct_ret) {
    return(fun)
  }
  force(fun)
  function(...) {
    args <- list(...)
    for (i in enums) args[i] <- list(new_enum(args[[i]], infos[[i]]$enum))
    v <- do.call(fun, args)
    if (!is.null(ret$enum)) {
      v <- enum_value(v, ret$enum, "the callback's result")
    } else if (string_ret && is.character(v)) {
      v <- utf8_text(v, "the callback's result")
    } else if (struct_ret && is.list(v) && !inherits(v, "zuffi_ptr")) {
      v <- new_value(lib, ret$text, v, "the callback's result")
    }
    v
  }
}

callback_default <- function(default, info, lib) {
  if (is.null(default)) {
    return(NULL)
  }
  if (!is.null(info$enum)) {
    return(enum_value(default, info$enum, "`default`"))
  }
  if (info$kind %in% c("struct", "union") && is.list(default) && !inherits(default, "zuffi_ptr")) {
    return(new_value(lib, info$text, default, "default"))
  }
  if (is.character(default)) utf8_text(default, "`default`") else default
}

# A string's text as UTF-8, checked as an argument's is (utf8_of() in
# src/zuffi_call.c): bytes are refused, and native text that is not valid
# in the session's encoding is an error, where enc2utf8() would write
# "<ff>" for the byte it cannot translate (#75). The result is a UTF-8
# string, which C reads in place.
utf8_text <- function(x, what) {
  if (any(Encoding(x) == "bytes")) {
    zuffi_abort(sprintf("%s is marked \"bytes\"; give it as UTF-8 text.", what), "encoding")
  }
  out <- enc2utf8(x)
  native <- which(!is.na(x) & Encoding(x) == "unknown" & !is_ascii(x))
  out[native] <- iconv(x[native], "", "UTF-8")
  if (anyNA(out[native]) || !all(validUTF8(out))) {
    zuffi_abort(sprintf("%s is not valid text in the session's encoding.", what), "encoding")
  }
  out
}

# Whether each string is ASCII, by its bytes (no regular expression: this
# runs on the call path).
is_ascii <- function(x) {
  vapply(x, function(s) is.na(s) || all(charToRaw(s) < as.raw(0x80)), NA, USE.NAMES = FALSE)
}

# Called from C (src/zuffi_callback.c) for a callback that failed outside
# any foreign call.
callback_warn <- function(cond, name) {
  warning(structure(
    class = c("zuffi_callback_warning", "warning", "condition"),
    list(
      message = sprintf(
        "Callback `%s` failed outside any zuffi call and returned its default: %s",
        name, conditionMessage(cond)
      ),
      call = NULL, parent = cond
    )
  ))
}

# A callable for a function pointer (ffi_cast() to a function-pointer
# type): a declaration whose address is the pointer's, which it keeps.
callable <- function(ptr, lib, fn) {
  if (isTRUE(fn$variadic)) {
    zuffi_abort(sprintf("`%s` is variadic: declare the function by name with ffi_cdef() instead.", fn$text), "unsupported")
  }
  if (!is.null(fn$reason)) {
    zuffi_abort(sprintf("`%s` cannot be called: %s.", fn$text, fn$reason), "unsupported")
  }
  f <- ffi_declare(lib, "(*ptr)", fn$ret, fn$args, target = ptr)
  reason <- function_reason(f)
  if (!is.na(reason)) {
    zuffi_abort(sprintf("`%s` cannot be called: %s.", fn$text, reason), "unsupported")
  }
  f
}

#' @export
format.zuffi_callback <- function(x, ...) {
  i <- .Call(zuffi_ptr_info, x)
  cb <- .Call(zuffi_callback_info, x)
  sprintf(
    "<zuffi_callback %s %s%s>", i$type, i$address,
    if (isTRUE(cb$tied)) " (kept by its library)" else ""
  )
}

#' @export
print.zuffi_callback <- function(x, ...) {
  cat(format(x), "\n", sep = "")
  invisible(x)
}
