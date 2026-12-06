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
#' `c("<crate>_<Error>", "uniffi_error", "zuffi_error")`.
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
#' @return An environment, locked, holding the crate's functions and
#'   constructors. The library's handle is in it as `.lib`; [ffi_close()]
#'   refuses it while one of the crate's objects lives.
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
    loaded <- TRUE
    m
  })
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
