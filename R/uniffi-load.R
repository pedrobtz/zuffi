#' Load a Rust crate built with UniFFI
#'
#' `uniffi_load()` opens a library built from a Rust crate that uses
#' [UniFFI](https://mozilla.github.io/uniffi-rs/) 0.33, and evaluates the R
#' bindings that
#' [uniffi-bindgen-r](https://github.com/pedrobtz/uniffi-bindgen-r) wrote for
#' it. It returns the crate's functions: `m$f(x)` calls the crate's `f()`, and
#' `m$Thing_new()` its object `Thing`'s constructor `new`, whose result has
#' its methods (`obj$method()`).
#'
#' Build the crate as a `cdylib` (`cargo build --release`), then run
#' `uniffi-bindgen-r` on the library, which writes the bindings beside it,
#' named after the crate. That is where `uniffi_load()` looks by default: for
#' `target/release/libmy_crate.so`, `target/release/my_crate.R`
#' (`my_crate.dll` and `my_crate.R` on Windows). Rust and cargo are needed to
#' build the crate and the bindings, never to load them.
#'
#' Before anything else is called, the library's UniFFI contract version and
#' every function's checksum are compared with the ones the bindings were
#' generated for. A library and bindings from different builds of the crate
#' refuse to load with a `zuffi_contract_error` naming the functions that
#' differ, rather than corrupting memory. zuffi reads contract version 33
#' (UniFFI 0.33) only.
#'
#' How values cross, which Rust types are supported, and the classed
#' conditions a Rust error becomes, are in the design, §7.2 and §7.3.
#' Briefly: records are named lists, flat enums strings, enums with data
#' lists with a `variant` field, `Option<T>` `NULL` or the value, objects
#' environments whose Rust side is freed by the garbage collector or at once
#' by [ffi_free()], and an `Err` a condition of class
#' `c("<crate>_<Error>", "uniffi_error", "zuffi_error")`. A function that
#' returns `()` returns `NULL` invisibly. An `Option<Option<T>>` is refused
#' with a `zuffi_declare_error`, as `None` and `Some(None)` would both be
#' `NULL`.
#'
#' A string argument takes a character vector whatever its class, such as
#' the result of `htmltools::HTML()` or `glue::glue()`, and passes its
#' strings. A factor is refused: its values are integer codes, so give
#' `as.character()` of it.
#'
#' A `HashMap` arrives as a named list in the order Rust's code iterated
#' it, which for a `HashMap` is no particular order and may change from one
#' call to the next. zuffi does not sort it: sort it by name where order
#' matters, as in `x[order(names(x))]`.
#'
#' The bindings are R code, evaluated as [source()] would: load only files
#' you trust, as you would only load libraries you trust.
#'
#' By default the library stays loaded until R exits, even after
#' [ffi_close()]: a crate that runs an async runtime such as tokio, or any
#' other thread pool, keeps threads in the library's code that would crash
#' the process were it unloaded, and many crates keep one in a global. On
#' macOS a crate's library is never unloaded anyway, since Rust's standard
#' library uses thread-local variables. `unload = TRUE` lets [ffi_close()]
#' unload it, to rebuild the crate and load it again in one R session on
#' Linux or Windows, for a crate that leaves no thread behind. A library
#' that is still loaded and whose file has changed since (a rebuild)
#' refuses to load with a `zuffi_load_error`: restart R. A load that fails
#' (bindings that do not match, or that raise an error) always gives back
#' what it loaded, whatever `unload` says. See the Unloading section of
#' [ffi_dlopen()].
#'
#' @param path The library: a path, or any name [ffi_dlopen()] accepts.
#' @param bindings The bindings' file, or `NULL` for the file beside the
#'   library that `uniffi-bindgen-r` names after the crate.
#' @param int64 How 64-bit integers arrive, as in [ffi_dlopen()]: as doubles
#'   when exact, or as zuint's types.
#' @param unload Whether [ffi_close()] of the library's handle unloads it:
#'   `FALSE`, the default, keeps it loaded until R exits; `TRUE` lets the
#'   system unload it. Passed to [ffi_dlopen()].
#' @return An environment of class `uniffi_module`, locked, holding the
#'   crate's functions and constructors. It prints the crate's name, its
#'   library, the contract version, how 64-bit integers arrive, and the
#'   functions, objects and types the bindings describe, a custom type
#'   with the type it crosses as. The library's handle is in it as `.lib`;
#'   [ffi_close()] refuses it while one of the crate's objects lives.
#' @export
#' @examples
#' \dontrun{
#' # cargo build --release && uniffi-bindgen-r target/release/libmy_crate.so
#' m <- uniffi_load("target/release/libmy_crate.so")
#' m$add(1L, 2L)
#' }
uniffi_load <- function(path, bindings = NULL, int64 = c("double", "zuint"),
                        unload = FALSE) {
  regex_oom_guard({
    if (!is_string(path) || !nzchar(path)) {
      zuffi_abort("`path` must be one library path.", "type")
    }
    if (!is.null(bindings) && (!is_string(bindings) || !nzchar(bindings))) {
      zuffi_abort("`bindings` must be one file path, or NULL for the file beside the library.", "type")
    }
    if (identical(int64, c("double", "zuint"))) {
      int64 <- "double"
    }
    if (!is_string(int64) || !int64 %in% c("double", "zuint")) {
      zuffi_abort("`int64` must be \"double\" or \"zuint\".", "type")
    }
    if (!isTRUE(unload) && !isFALSE(unload)) {
      zuffi_abort("`unload` must be TRUE or FALSE.", "type")
    }

    lib <- ffi_dlopen(path, int64 = int64, unload = unload)
    loaded <- FALSE
    m <- NULL
    # nothing the bindings made can outlive a failed load, and the library
    # is given back whatever `unload` says (#30, #54)
    on.exit(if (!loaded) release_failed_load(lib, m), add = TRUE)

    if (is.null(bindings)) {
      bindings <- uniffi_bindings_beside(attr(lib, "path"))
      if (!file.exists(bindings) || dir.exists(bindings)) {
        zuffi_abort(sprintf(
          "No bindings beside the library: expected `%s`. Write them with `uniffi-bindgen-r %s`, or give `bindings`.",
          bindings, attr(lib, "path")
        ), "load")
      }
    } else if (!file.exists(bindings) || dir.exists(bindings)) {
      zuffi_abort(sprintf("The bindings file `%s` does not exist.", bindings), "load")
    }

    m <- new.env(parent = asNamespace("zuffi"))
    m$.lib <- lib
    sys.source(bindings, envir = m, keep.source = FALSE, toplevel.env = asNamespace("zuffi"))
    lockEnvironment(m, bindings = TRUE)
    class(m) <- "uniffi_module"
    loaded <- TRUE
    m
  })
}

#' @export
print.uniffi_module <- function(x, ...) {
  lib <- get0(".lib", envir = x, inherits = FALSE)
  is_lib <- inherits(lib, "zuffi_lib")
  open <- is_lib && .Call(zuffi_lib_is_open, lib_handle(lib))
  crate <- module_crate(x)
  types <- if (!is.null(crate)) crate$types else emptyenv()
  cat(
    "<uniffi_module",
    if (!is.null(crate)) paste0(" ", crate$namespace),
    "> ",
    if (is_lib) attr(lib, "path") else "(no library)",
    if (is_lib && !open) " (closed)",
    "\n",
    sep = ""
  )
  if (!is.null(crate$contract)) {
    cat("contract: ", crate$contract, "\n", sep = "")
  }
  if (is_lib) {
    cat("int64: ", attr(lib, "int64"), "\n", sep = "")
  }

  # functions, and constructors, which belong to their object
  funs <- character()
  ctors <- list()
  for (name in sort(ls(x), method = "radix")) {
    f <- get(name, envir = x, inherits = FALSE)
    if (!is.function(f)) {
      next
    }
    env <- environment(f)
    object <- if (is.environment(env)) {
      get0(".zuffi_object", envir = env, inherits = FALSE)
    }
    if (is_string(object)) {
      ctors[[object]] <- c(ctors[[object]], signature_text(name, f))
    } else {
      funs <- c(funs, signature_text(name, f))
    }
  }
  cat(
    length(funs),
    " function",
    if (length(funs) != 1L) "s",
    if (length(funs)) ":",
    "\n",
    sep = ""
  )
  for (f in funs) {
    cat("  ", f, "\n", sep = "")
  }

  kinds <- vapply(ls(types), function(t) uniffi_type_kind(types[[t]]), "")
  names(kinds) <- ls(types)
  objects <- sort(
    unique(c(names(kinds)[kinds == "object"], names(ctors))),
    method = "radix"
  )
  if (length(objects)) {
    cat(
      length(objects),
      " object",
      if (length(objects) != 1L) "s",
      ":\n",
      sep = ""
    )
  }
  for (o in objects) {
    cat("  ", o, "\n", sep = "")
    if (length(ctors[[o]])) {
      cat(
        "    constructors: ",
        paste(ctors[[o]], collapse = ", "),
        "\n",
        sep = ""
      )
    }
    methods <- types[[o]]$methods
    if (is.environment(methods) && length(ls(methods))) {
      ms <- vapply(
        sort(ls(methods), method = "radix"),
        function(m) signature_text(m, methods[[m]]),
        ""
      )
      cat("    methods: ", paste(ms, collapse = ", "), "\n", sep = "")
    }
  }
  for (k in c("record", "enum", "error")) {
    these <- sort(names(kinds)[kinds == k], method = "radix")
    if (length(these)) {
      cat(
        length(these),
        " ",
        k,
        if (length(these) != 1L) "s",
        ": ",
        paste(these, collapse = ", "),
        "\n",
        sep = ""
      )
    }
  }
  # custom types, each with the type it crosses as
  customs <- sort(names(kinds)[kinds == "custom"], method = "radix")
  if (length(customs)) {
    under <- vapply(customs, function(t) types[[t]]$type, "")
    cat(
      length(customs),
      " custom type",
      if (length(customs) != 1L) "s",
      ": ",
      paste0(customs, " (", under, ")", collapse = ", "),
      "\n",
      sep = ""
    )
  }
  invisible(x)
}

# The crate context the bindings made (uniffi_crate()), or NULL.
module_crate <- function(m) {
  for (name in ls(m, all.names = TRUE)) {
    v <- get(name, envir = m, inherits = FALSE)
    if (inherits(v, "zuffi_uniffi_crate")) {
      return(v)
    }
  }
  NULL
}

# What a type the bindings described is, as print() lists it.
uniffi_type_kind <- function(desc) {
  if (identical(desc$kind, "enum") && isTRUE(desc$error)) {
    "error"
  } else {
    desc$kind %||% ""
  }
}

signature_text <- function(name, f) {
  paste0(name, "(", paste(names(formals(f)), collapse = ", "), ")")
}

# A library uniffi_load() could not load: what its bindings made is
# dropped, so that an object they made is garbage when lib_close() collects
# before counting, and the library is closed with its reference given back.
# try(): an error here would hide the load's own.
release_failed_load <- function(lib, m) {
  if (is.environment(m) && !environmentIsLocked(m)) {
    rm(list = ls(m, all.names = TRUE), envir = m)
  }
  try(lib_close(lib, unload = TRUE), silent = TRUE)
}

# The file uniffi-bindgen-r writes beside a library: the crate's name, which
# is the library's file name without its extension (and version), and on
# Unix without the `lib` cargo puts before a cdylib's name. Its regular
# expressions run under uniffi_load()'s regex_oom_guard() (#49).
uniffi_bindings_beside <- function(path) {
  file <- basename(path)
  windows <- grepl("[.]dll$", file, ignore.case = TRUE)
  stem <- sub("[.](so|dylib|dll)([.][0-9]+)*$", "", file, ignore.case = TRUE)
  if (!windows) {
    stem <- sub("^lib", "", stem)
  }
  file.path(dirname(path), paste0(stem, ".R"))
}
