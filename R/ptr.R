# zuffi_ptr: pointers, the memory behind them, and who frees it (design
# §4.4). The object itself is native (src/zuffi_ptr.c); this file reads
# and writes through it by the layouts of R/types.R.

#' Allocate C memory
#'
#' `ffi_new()` allocates zeroed memory for one value of a C type, fills in
#' what `...` gives, and returns a pointer to it. The memory is held by R,
#' aligned for the type, and freed by R's garbage collector once nothing
#' refers to the pointer, or at once by [ffi_free()] (design §4.4).
#'
#' For a struct or union, `...` gives members by name, as in a C
#' initialiser, and the rest stay zero; a member may be a nested struct,
#' given as a named list or as a pointer to one, or an array, given as a
#' vector. For a scalar, `...` is one value; for an array type such as
#' `"double[8]"`, one vector of at most that many elements. Each value is
#' converted exactly or raises an error, by the rules of design §6.
#'
#' Members of the struct a pointer points to are read with `p$x` and
#' written with `p$x <- value`; elements of a buffer with `p[i]` and
#' `p[i] <- value`, counting from 1. Reads and writes are checked against
#' the size zuffi knows the memory has.
#'
#' @param lib A handle from [ffi_dlopen()], whose struct, union, enum and
#'   typedef names, declared with [ffi_cdef()], `type` may use.
#' @param type A C type, as text: `"int"`, `"struct pt"`, `"double[8]"`.
#' @param ... The value, or the members by name.
#' @return A `zuffi_ptr` to the new memory, `r_owned`, of known size.
#' @export
#' @examples
#' lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
#' x <- ffi_new(lib, "double[3]", c(1, 2, 3))
#' x[2]
#' x[2] <- 20
#' x[]
#' ffi_close(lib)
ffi_new <- function(lib, type, ...) {
  lib_handle(lib)
  info <- type_info(lib, user_type(lib, type))
  complete_or_abort(info)
  tag <- if (info$kind == "array") info$elem$text else info$text
  p <- .Call(zuffi_ptr_new, lib, tag, info$size, info$align)
  values <- list(...)
  if (info$kind %in% c("struct", "union")) {
    if (length(values) && (is.null(names(values)) || !all(nzchar(names(values))))) {
      zuffi_abort(sprintf("Members of `%s` are given by name.", info$text), "type")
    }
    store(p, 0, info, values, info$text)
  } else if (length(values) > 1L || (length(values) && !is.null(names(values)))) {
    zuffi_abort(sprintf("A `%s` takes one unnamed value.", info$text), "type")
  } else if (length(values)) {
    store(p, 0, info, values[[1]], info$text)
  }
  p
}

# A struct value from a named list, for a by-value argument.
new_value <- function(lib, type, value, what) {
  info <- type_info(lib, type)
  complete_or_abort(info)
  p <- .Call(zuffi_ptr_new, lib, info$text, info$size, info$align)
  store(p, 0, info, value, sprintf("argument `%s`", what))
  p
}

ptr_info <- function(x) {
  if (!inherits(x, "zuffi_ptr") || typeof(x) != "externalptr") {
    zuffi_abort("Expected a zuffi_ptr.", "type")
  }
  .Call(zuffi_ptr_info, x)
}

# Write `value` as type `info` at `offset` bytes into p.
store <- function(p, offset, info, value, what) {
  switch(info$kind,
    scalar = {
      if (info$text == "const char *") {
        .Call(zuffi_ptr_write_ptr, p, offset, "char", text_pointer(value, what), what)
      } else {
        if (length(value) != 1L) {
          zuffi_abort(sprintf("%s must have length 1, not %d.", what, length(value)), "type")
        }
        if (!is.null(info$enum)) value <- enum_value(value, info$enum, what)
        .Call(zuffi_ptr_write, p, offset, info$code, value, what)
      }
    },
    pointer = .Call(zuffi_ptr_write_ptr, p, offset, info$to, value, what),
    struct = ,
    union = {
      if (inherits(value, "zuffi_ptr")) {
        have <- ptr_info(value)$type
        if (!identical(have, info$text)) {
          zuffi_abort(sprintf("%s takes a `%s`, and this pointer is to `%s`.", what, info$text, have), "type")
        }
        .Call(zuffi_ptr_copy, p, offset, value, info$size, what)
      } else if (is.list(value)) {
        if (length(value) && (is.null(names(value)) || !all(nzchar(names(value))) || anyDuplicated(names(value)))) {
          zuffi_abort(sprintf("%s: members of `%s` are given by distinct names.", what, info$text), "type")
        }
        if (info$kind == "union" && length(value) > 1L) {
          zuffi_abort(sprintf("%s: a union holds one member at a time.", what), "type")
        }
        unknown <- setdiff(names(value), names(info$fields))
        if (length(unknown)) {
          zuffi_abort(sprintf("C `%s` has no member `%s`.", info$text, unknown[[1]]), "type")
        }
        # every member converted into a scratch copy first, so a refusal
        # leaves the memory as it was
        scratch <- .Call(zuffi_ptr_new, lib_of(p), info$text, info$size, info$align)
        .Call(zuffi_ptr_copy, scratch, 0, derive(p, offset, info), info$size, what)
        for (m in names(value)) {
          f <- info$fields[[m]]
          store(scratch, f$offset, f$type, value[[m]], paste0(what, "$", m))
        }
        .Call(zuffi_ptr_copy, p, offset, scratch, info$size, what)
      } else {
        zuffi_abort(sprintf("%s takes a named list or a zuffi_ptr to `%s`.", what, info$text), "type")
      }
    },
    array = {
      e <- info$elem
      if (length(value) > info$n) {
        zuffi_abort(sprintf("%s holds %s elements, and %d were given.", what, info$n, length(value)), "range")
      }
      if (e$kind == "scalar" && e$text != "const char *") {
        if (!is.null(e$enum)) value <- enum_value(value, e$enum, what)
        if (length(value)) .Call(zuffi_ptr_write, p, offset, e$code, value, what)
      } else {
        if (!is.list(value)) {
          zuffi_abort(sprintf("%s takes a list of elements.", what), "type")
        }
        for (k in seq_along(value)) {
          store(p, offset + (k - 1) * e$size, e, value[[k]], sprintf("%s[%d]", what, k))
        }
      }
    },
    zuffi_abort(sprintf("%s: C `%s` cannot be written.", what, info$text), "unsupported")
  )
  invisible(p)
}

text_pointer <- function(value, what) {
  if (is.character(value)) {
    zuffi_abort(sprintf("%s is a `const char *`: an R string does not outlive the call, so give a zuffi_ptr to char memory.", what), "type")
  }
  value
}

lib_of <- function(p) .Call(zuffi_ptr_info, p)$lib

# A borrowed pointer to the value of type `info` at `offset`.
derive <- function(p, offset, info) {
  .Call(zuffi_ptr_derive, p, offset, info$text, info$size)
}

# The value of type `info` at `offset`: an R value for scalars and arrays
# of scalars, a pointer for pointers (NULL for a null one), and a borrowed
# pointer into the memory for structs, unions and other arrays.
fetch <- function(p, offset, info, what) {
  switch(info$kind,
    scalar = as_enum(.Call(zuffi_ptr_read, p, offset, info$code, 1, what), info),
    pointer = .Call(zuffi_ptr_read_ptr, p, offset, info$to, what),
    struct = ,
    union = derive(p, offset, info),
    array = {
      e <- info$elem
      if (e$kind == "scalar" && e$text != "const char *") {
        as_enum(.Call(zuffi_ptr_read, p, offset, e$code, info$n, what), e)
      } else {
        .Call(zuffi_ptr_derive, p, offset, e$text, info$size)
      }
    },
    zuffi_abort(sprintf("%s: C `%s` cannot be read.", what, info$text), "unsupported")
  )
}

as_enum <- function(x, info) {
  if (is.null(info$enum)) x else new_enum(x, info$enum)
}

pointee <- function(x) {
  i <- ptr_info(x)
  list(info = type_info(i$lib, i$type), size = i$size)
}

#' @export
`$.zuffi_ptr` <- function(x, name) {
  t <- pointee(x)$info
  if (!t$kind %in% c("struct", "union")) {
    zuffi_abort(sprintf("The pointer is to `%s`, which has no members.", t$text), "type")
  }
  complete_or_abort(t)
  f <- t$fields[[name]]
  if (is.null(f)) {
    zuffi_abort(sprintf("C `%s` has no member `%s`.", t$text, name), "type")
  }
  fetch(x, f$offset, f$type, paste0("member `", name, "`"))
}

#' @export
`$<-.zuffi_ptr` <- function(x, name, value) {
  t <- pointee(x)$info
  if (!t$kind %in% c("struct", "union")) {
    zuffi_abort(sprintf("The pointer is to `%s`, which has no members.", t$text), "type")
  }
  complete_or_abort(t)
  f <- t$fields[[name]]
  if (is.null(f)) {
    zuffi_abort(sprintf("C `%s` has no member `%s`.", t$text, name), "type")
  }
  store(x, f$offset, f$type, value, paste0("member `", name, "`"))
  x
}

element_type <- function(x) {
  t <- pointee(x)
  if (t$info$kind == "void") {
    zuffi_abort("The pointer is `void *`: give it a type with ffi_cast() first.", "type")
  }
  complete_or_abort(t$info)
  t
}

element_index <- function(i, t) {
  if (!is.numeric(i) || !length(i) || anyNA(i) || any(i < 1) || any(i != trunc(i)) ||
    any(!is.finite(i))) {
    zuffi_abort("Elements are counted from 1, by whole numbers.", "type")
  }
  i
}

#' @export
`[.zuffi_ptr` <- function(x, i) {
  t <- element_type(x)
  e <- t$info
  if (missing(i)) {
    if (is.na(t$size)) {
      zuffi_abort("zuffi does not know how many elements the pointer has: give the indices.", "bounds")
    }
    i <- seq_len(t$size %/% e$size)
    if (!length(i)) {
      return(fetch_elems(x, e, integer()))
    }
  }
  fetch_elems(x, e, element_index(i, t))
}

fetch_elems <- function(x, e, i) {
  scalar <- e$kind == "scalar" && e$text != "const char *"
  if (!length(i)) {
    if (!scalar) {
      return(list())
    }
    return(as_enum(.Call(zuffi_ptr_read, x, 0, e$code, 0, "the elements"), e))
  }
  if (scalar && length(i) > 1L && all(diff(i) == 1)) {
    return(as_enum(.Call(zuffi_ptr_read, x, (i[[1]] - 1) * e$size, e$code, length(i), "the elements"), e))
  }
  out <- lapply(i, function(k) fetch(x, (k - 1) * e$size, e, sprintf("element %s", format(k, scientific = FALSE))))
  if (length(out) == 1L) {
    out[[1]]
  } else if (scalar && !is.null(e$enum)) {
    as_enum(do.call(c, lapply(out, unclass_enum)), e)
  } else if (scalar) {
    do.call(c, out)
  } else {
    out
  }
}

#' @export
`[<-.zuffi_ptr` <- function(x, i, value) {
  t <- element_type(x)
  e <- t$info
  if (missing(i)) {
    if (is.na(t$size)) {
      zuffi_abort("zuffi does not know how many elements the pointer has: give the indices.", "bounds")
    }
    i <- seq_len(t$size %/% e$size)
  }
  i <- element_index(i, t)
  scalar <- e$kind == "scalar" && e$text != "const char *"
  if (scalar) {
    if (!is.null(e$enum)) value <- enum_value(value, e$enum, "the elements")
    if (length(value) != length(i)) {
      zuffi_abort(sprintf("%d elements given for %d indices.", length(value), length(i)), "type")
    }
    if (length(i) > 1L && all(diff(i) == 1)) {
      .Call(zuffi_ptr_write, x, (i[[1]] - 1) * e$size, e$code, value, "the elements")
    } else {
      for (k in seq_along(i)) {
        store(x, (i[[k]] - 1) * e$size, e, value[k], sprintf("element %s", format(i[[k]], scientific = FALSE)))
      }
    }
  } else {
    if (length(i) != 1L) {
      zuffi_abort("Elements that are not scalars are written one at a time.", "type")
    }
    store(x, (i - 1) * e$size, e, value, sprintf("element %s", format(i, scientific = FALSE)))
  }
  x
}

#' Pointers: casts, strings, ownership and freeing
#'
#' A `zuffi_ptr` is a C pointer with the type it points to, the number of
#' bytes behind it when zuffi knows it, and who frees it (design §4.4):
#'
#' * **borrowed**, the default for pointers C returns: zuffi never frees
#'   it;
#' * **owned**, after `ffi_own(ptr, free_fn)` or a declaration's
#'   [ffi_owned()]: `free_fn` frees it once, when the pointer is collected
#'   or at `ffi_free()`;
#' * **r_owned**, memory from [ffi_new()] and structs that C functions
#'   return by value: R's collector frees it.
#'
#' `ffi_cast()` views the same address as another pointer type: C
#' declarations check the type a pointer points to, and `void *` accepts
#' any. `ffi_string()` copies the bytes at a pointer into an R string.
#' `ffi_own()` marks a borrowed pointer as owned, and `ffi_free()` frees a
#' pointer now, for memory that should not wait for a collection.
#' `ffi_free()` also releases a UniFFI object's handle now; using the object
#' afterwards is a `zuffi_freed_error`. It frees a callback from
#' [ffi_callback()] now too, which C must not call again.
#'
#' `ffi_cast()` to a function-pointer type, such as `"double (*)(double)"`,
#' gives an R function that calls the function at that address: a function
#' pointer a library returned, one from [ffi_dlsym()], or a callback. It
#' keeps `ptr`, and refuses to call once `ptr` is freed.
#'
#' A pointer freed through zuffi, by `ffi_free()` or its finaliser, is
#' cleared, and so is every pointer cast or derived from it: using one is a
#' `zuffi_freed_error`. A finaliser does nothing in a forked child, such as
#' one `parallel::mclapply()` starts, so a resource is released once; and
#' finalisers do not run when R exits. An owned pointer keeps its free
#' function's library loaded, and [ffi_close()] refuses while one is alive.
#'
#' What zuffi cannot see, it cannot check: memory the library freed
#' itself, a pointer the library keeps after the call, or reads past a size
#' zuffi was never told. Those crash R as they would crash C.
#'
#' @param ptr A `zuffi_ptr`; for `ffi_free()`, also a UniFFI object.
#' @param type The pointer type to view it as, such as `"int *"`,
#'   `"struct pt *"` or `"void *"`.
#' @param n The number of bytes to read, or `NULL` to read up to the first
#'   NUL byte (no further than the pointer's known size).
#' @param encoding How the bytes are text: `"UTF-8"`, validated; `"latin1"`,
#'   converted to UTF-8; or `"raw"`, returned as a raw vector.
#' @param free_fn A function of a library handle, declared with one pointer
#'   argument, that frees what `ptr` points to.
#' @return `ffi_cast()`: a borrowed `zuffi_ptr`, or for a function-pointer
#'   type an R function. `ffi_string()`: a string,
#'   or a raw vector. `ffi_own()`: `ptr`, invisibly. `ffi_free()`: `NULL`,
#'   invisibly.
#' @name zuffi_ptr
#' @examples
#' lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
#' p <- ffi_new(lib, "unsigned char[6]", c(104L, 101L, 108L, 108L, 111L))
#' ffi_string(ffi_cast(p, "char *"))
#' ffi_free(p)
#' ffi_close(lib)
NULL

#' @rdname zuffi_ptr
#' @export
ffi_cast <- function(ptr, type) {
  i <- ptr_info(ptr)
  canon <- user_type(i$lib, type)
  if (canon == "void *") {
    # a pointer to a function reads as `void *`: its signature makes it
    # callable
    fn <- fn_type(i$lib, type)
    if (is.null(fn$error)) {
      return(callable(ptr, i$lib, fn))
    }
  }
  t <- type_info(i$lib, canon)
  if (t$kind == "scalar" && t$text == "const char *") {
    t <- list(kind = "pointer", to = "char")
  }
  if (t$kind != "pointer") {
    zuffi_abort(sprintf("ffi_cast() makes pointers, and `%s` is not a pointer type.", type), "type")
  }
  .Call(zuffi_ptr_cast, ptr, t$to)
}

#' @rdname zuffi_ptr
#' @export
ffi_string <- function(ptr, n = NULL, encoding = "UTF-8") {
  ptr_info(ptr)
  if (!is_string(encoding) || !toupper(encoding) %in% c("UTF-8", "UTF8", "LATIN1", "RAW")) {
    zuffi_abort("`encoding` must be \"UTF-8\", \"latin1\" or \"raw\".", "type")
  }
  if (!is.null(n) && (!is.numeric(n) || length(n) != 1 || is.na(n) || n < 0 || n != trunc(n))) {
    zuffi_abort("`n` must be NULL or one whole number of bytes.", "type")
  }
  bytes <- .Call(zuffi_ptr_bytes_at, ptr, n)
  enc <- toupper(encoding)
  if (enc == "RAW") {
    return(bytes)
  }
  .Call(zuffi_bytes_string, bytes, enc == "LATIN1")
}

#' @rdname zuffi_ptr
#' @export
ffi_own <- function(ptr, free_fn) {
  ptr_info(ptr)
  decl <- if (is.function(free_fn) && !is.primitive(free_fn)) {
    get0(".zuffi_decl", envir = environment(free_fn), inherits = FALSE)
  }
  if (is.null(decl)) {
    zuffi_abort("`free_fn` must be a function declared in a library handle, such as lib$free.", "type")
  }
  .Call(zuffi_ptr_own, ptr, decl)
  invisible(ptr)
}

#' @rdname zuffi_ptr
#' @export
ffi_free <- function(ptr) {
  if (inherits(ptr, "uniffi_object")) {
    .Call(zuffi_uniffi_free, ptr)
    return(invisible(NULL))
  }
  info <- ptr_info(ptr)
  .Call(zuffi_ptr_free, ptr)
  if (identical(info$own, "callback") && inherits(info$lib, "zuffi_lib")) {
    forget_freed_callbacks(info$lib)
  }
  invisible(NULL)
}

#' @export
format.zuffi_ptr <- function(x, ...) {
  i <- .Call(zuffi_ptr_info, x)
  type <- if (endsWith(i$type, "*")) paste0(i$type, "*") else paste(i$type, "*")
  size <- if (!is.na(i$size)) sprintf(" [%s bytes]", format(i$size, scientific = FALSE))
  own <- if (i$own %in% c("owned", "r_owned")) paste0(" (", i$own, ")")
  sprintf("<zuffi_ptr %s %s%s%s>", type, i$address, if (i$own == "freed") "" else size %||% "", own %||% "")
}

#' @export
print.zuffi_ptr <- function(x, ...) {
  cat(format(x), "\n", sep = "")
  invisible(x)
}
