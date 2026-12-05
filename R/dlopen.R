#' Open, look into and close a shared library
#'
#' `ffi_dlopen()` opens a shared library and returns its handle, an
#' environment into which declarations bind one R function per C function,
#' so that `lib$f(x)` calls `f`. `ffi_dlsym()` returns the address of a
#' symbol. `ffi_close()` unloads the library.
#'
#' A `name` with a path separator, or with a library extension (`.so`,
#' `.so.6`, `.dylib`, `.dll`), is opened as given. Anything else is a stem,
#' and `ffi_dlopen("zstd")` looks for the platform's names:
#'
#' * **Linux:** `libzstd.so`, then the versioned `libzstd.so.<n>` files,
#'   taking the highest version unless `version` pins one. The unversioned
#'   name usually exists only where a `-dev` package is installed, and some
#'   (`libc.so`, often `libm.so`) are linker scripts the loader refuses, so
#'   the versioned name is the common case. The directories are those of
#'   `path`, then `LD_LIBRARY_PATH`, then the loader's (`/etc/ld.so.conf`
#'   and the system directories).
#' * **macOS:** `libzstd.dylib` (`libzstd.<version>.dylib` with `version`),
#'   in the directories of `path`, then `DYLD_LIBRARY_PATH`, then
#'   `DYLD_FALLBACK_LIBRARY_PATH`, then `/usr/local/lib` and `/usr/lib`.
#'   System libraries live in the dyld shared cache and open by these paths
#'   though no file exists.
#' * **Windows:** `zstd.dll`, then `libzstd.dll` (`zstd-<version>.dll` and
#'   `libzstd-<version>.dll` with `version`), in the directories of `path`
#'   and then the system directories.
#'
#' The working directory is never searched. The handle records the path of
#' the file that was opened and prints it.
#'
#' The garbage collector never unloads a library, because one with running
#' threads or exit handlers can crash the process when unloaded; only
#' `ffi_close()` does. After it, every function of the handle raises a
#' `zuffi_closed_error`. `ffi_close()` refuses, with a `zuffi_busy_error`,
#' while a pointer whose free function is in the library is still owned
#' (see [ffi_own()]): it collects garbage once first, so a pointer nothing
#' refers to any more is freed rather than counted (design D11).
#'
#' @param name The library: a stem such as `"m"`, a file name, or a path.
#' @param version For a stem, the version to open (`"6"` for `libm.so.6`),
#'   or `NULL` for the highest found.
#' @param path Directories to search before the system's, or `NULL`.
#' @param int64 How 64-bit integer results arrive: `"double"`, as doubles
#'   when exact and a `zuffi_range_error` when not; or `"zuint"`, as the
#'   zuint package's `int64` and `uint64` types (design D5). The choice
#'   belongs to the handle, so a script returns the same types on every
#'   machine.
#' @param lib A handle from `ffi_dlopen()`.
#' @param symbol The symbol's name.
#' @return `ffi_dlopen()`: the handle, of class `zuffi_lib`.
#'   `ffi_dlsym()`: a borrowed `void *` [zuffi_ptr] to the symbol, which
#'   keeps the library reachable. `ffi_close()`: `lib`, invisibly.
#' @export
#' @examples
#' lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
#' lib
#' ffi_dlsym(lib, "cos")
#' ffi_close(lib)
ffi_dlopen <- function(name, version = NULL, path = NULL,
                       int64 = c("double", "zuint")) {
  regex_oom_guard({
    if (!is_string(name) || !nzchar(name)) {
      zuffi_abort("`name` must be one non-empty string.", "type")
    }
    if (!is.null(version)) {
      if (is.numeric(version) && length(version) == 1 && !is.na(version) &&
        version >= 0 && version == trunc(version) && version < 1e9) {
        version <- sprintf("%d", as.integer(version))
      }
      if (!is_string(version) || !grepl("^[0-9]+([.][0-9]+)*$", version)) {
        zuffi_abort("`version` must be a version such as \"6\" or \"1.2\".", "type")
      }
    }
    if (!is.null(path) && (!is.character(path) || anyNA(path))) {
      zuffi_abort("`path` must be a character vector of directories.", "type")
    }
    if (identical(int64, c("double", "zuint"))) {
      int64 <- "double"
    }
    if (!is_string(int64) || !int64 %in% c("double", "zuint")) {
      zuffi_abort("`int64` must be \"double\" or \"zuint\".", "type")
    }
    if (int64 == "zuint" && !requireNamespace("zuint", quietly = TRUE)) {
      zuffi_abort("`int64 = \"zuint\"` needs the zuint package.", "type")
    }

    plan <- lookup_plan(name, version, path, os_name())
    errors <- character()
    for (i in seq_len(nrow(plan))) {
      res <- .Call(zuffi_dlopen, plan$candidate[[i]], plan$as_path[[i]])
      if (!is.null(res$handle)) {
        lib <- new.env(parent = emptyenv())
        attr(lib, "handle") <- res$handle
        attr(lib, "path") <- res$path
        attr(lib, "int64") <- int64
        attr(lib, "types") <- new_type_table()
        class(lib) <- "zuffi_lib"
        return(lib)
      }
      errors <- c(errors, sprintf("%s: %s", plan$candidate[[i]], res$error))
    }
    tried <- if (length(errors)) {
      paste0("\n", paste0("* ", utils_head(errors, 10), collapse = "\n"))
    } else {
      " (no candidate file exists)"
    }
    zuffi_abort(sprintf("Cannot open library `%s`.%s", name, tried), "load")
  })
}

#' @rdname ffi_dlopen
#' @export
ffi_dlsym <- function(lib, symbol) {
  .Call(zuffi_dlsym, lib_handle(lib), symbol, lib)
}

#' @rdname ffi_dlopen
#' @export
ffi_close <- function(lib) {
  handle <- lib_handle(lib)
  if (.Call(zuffi_lib_is_open, handle) && .Call(zuffi_lib_live, handle) > 0L) {
    # a pointer nothing refers to is freed by its finaliser, not counted
    gc(verbose = FALSE)
    live <- .Call(zuffi_lib_live, handle)
    if (live > 0L) {
      zuffi_abort(sprintf(
        "Cannot close `%s`: %d owned pointer%s still need%s its free function; ffi_free() %s first.",
        basename(attr(lib, "path")), live, if (live == 1L) "" else "s",
        if (live == 1L) "s" else "", if (live == 1L) "it" else "them"
      ), "busy")
    }
  }
  .Call(zuffi_dlclose, handle)
  # callbacks made with lib = live until now (design §4.5); the library
  # that could call them is closed
  types <- lib_types(lib)
  for (cb in types$callbacks) .Call(zuffi_callback_tie, cb, FALSE)
  types$callbacks <- NULL
  invisible(lib)
}

#' @export
print.zuffi_lib <- function(x, ...) {
  open <- .Call(zuffi_lib_is_open, lib_handle(x))
  funs <- sort(ls(lib_types(x)$functions))
  cat("<zuffi_lib> ", attr(x, "path"), if (!open) " (closed)", "\n", sep = "")
  cat("int64: ", attr(x, "int64"), "\n", sep = "")
  cat(length(funs), " function", if (length(funs) != 1) "s", if (length(funs)) ": ",
    paste(funs, collapse = ", "), "\n",
    sep = ""
  )
  invisible(x)
}

lib_handle <- function(lib) {
  if (!inherits(lib, "zuffi_lib") || !is.environment(lib)) {
    zuffi_abort("`lib` must be a library handle from ffi_dlopen().", "type")
  }
  attr(lib, "handle")
}

is_string <- function(x) {
  is.character(x) && length(x) == 1 && !is.na(x)
}

utils_head <- function(x, n) {
  if (length(x) > n) c(x[seq_len(n)], sprintf("... and %d more", length(x) - n)) else x
}

os_name <- function() {
  if (.Platform$OS.type == "windows") {
    "windows"
  } else if (Sys.info()[["sysname"]] == "Darwin") {
    "macos"
  } else {
    "linux"
  }
}

# A path made absolute against the working directory, unless it already is
# absolute on `os`. Only the host's paths go through normalizePath(): on
# Windows it would give "/usr/lib" a drive letter, and lookup_plan() is
# tested for every platform on every platform.
absolute_path <- function(p, os) {
  abs <- if (os == "windows") {
    grepl("^([A-Za-z]:[/\\\\]|[/\\\\]{2})", p)
  } else {
    startsWith(p, "/")
  }
  if (os == "windows") p <- gsub("\\\\", "/", p)
  p[!abs] <- normalizePath(p[!abs], winslash = "/", mustWork = FALSE)
  p
}

# The candidates ffi_dlopen() tries, in order (design §4.7): a data frame of
# `candidate` and `as_path` (TRUE for a file path, FALSE for a name Windows'
# loader searches its system directories for). Separate from the opening so
# that each platform's rules can be tested on any platform; `dirs` gives
# the loader's directories, `exists` and `list` the file system.
lookup_plan <- function(name, version, path, os,
                        dirs = loader_dirs(os),
                        exists = file.exists,
                        list = function(d) list.files(d)) {
  regex_oom_guard({
    path <- if (length(path)) absolute_path(path, os)
    out <- function(candidate, as_path) {
      data.frame(candidate = candidate, as_path = rep(as_path, length(candidate)),
        stringsAsFactors = FALSE)
    }
    if (grepl("/", name, fixed = TRUE) || grepl("\\", name, fixed = TRUE)) {
      return(out(absolute_path(name, os), TRUE))
    }
    has_ext <- grepl("[.](so([.][0-9]+)*|dylib|dll)$", name)
    if (os == "windows") {
      names <- if (has_ext) {
        name
      } else if (is.null(version)) {
        paste0(c("", "lib"), name, ".dll")
      } else {
        paste0(c("", "lib"), name, "-", version, ".dll")
      }
      rows <- lapply(names, function(n) {
        files <- file.path(path, n)
        rbind(out(files[exists(files)], TRUE), out(n, FALSE))
      })
      return(do.call(rbind, rows))
    }
    search <- unique(c(path, dirs))
    if (os == "macos") {
      file <- if (has_ext) {
        name
      } else if (is.null(version)) {
        paste0("lib", name, ".dylib")
      } else {
        paste0("lib", name, ".", version, ".dylib")
      }
      # No existence check: system libraries are in the shared cache.
      return(out(file.path(search, file), TRUE))
    }
    # Linux and other Unix systems
    file <- if (has_ext) {
      name
    } else if (is.null(version)) {
      paste0("lib", name, ".so")
    } else {
      paste0("lib", name, ".so.", version)
    }
    plan <- out(Filter(exists, file.path(search, file)), TRUE)
    if (!has_ext && is.null(version)) {
      pattern <- paste0("^lib", gsub("([][.+*?^$(){}|\\\\])", "\\\\\\1", name, perl = TRUE),
        "[.]so[.]([0-9]+([.][0-9]+)*)$")
      found <- unlist(lapply(search, function(d) {
        f <- grep(pattern, list(d), value = TRUE)
        if (length(f)) file.path(d, f)
      }))
      if (length(found)) {
        v <- numeric_version(sub(pattern, "\\1", basename(found)))
        # highest version first; between equal versions, the earlier directory
        found <- found[order(-xtfrm(v), seq_along(found))]
        plan <- rbind(plan, out(found, TRUE))
      }
    }
    plan
  })
}

# The directories the system loader searches, absolute ones only: the
# working directory is never searched (design §4.7).
loader_dirs <- function(os) {
  split <- function(var) {
    x <- strsplit(Sys.getenv(var), ":", fixed = TRUE)[[1]]
    x[nzchar(x) & substr(x, 1, 1) == "/"]
  }
  if (os == "windows") {
    return(character())
  }
  if (os == "macos") {
    # R sets DYLD_FALLBACK_LIBRARY_PATH to its own directories, so dyld's
    # defaults come after it rather than only in its absence.
    return(unique(c(
      split("DYLD_LIBRARY_PATH"), split("DYLD_FALLBACK_LIBRARY_PATH"),
      "/usr/local/lib", "/usr/lib"
    )))
  }
  conf <- ld_so_conf("/etc/ld.so.conf")
  multiarch <- paste0(c("/lib/", "/usr/lib/"), R.version$arch, "-linux-gnu")
  defaults <- c(multiarch, "/lib64", "/usr/lib64", "/lib", "/usr/lib")
  unique(c(split("LD_LIBRARY_PATH"), conf, defaults))
}

# The directories /etc/ld.so.conf lists, following its `include` lines.
ld_so_conf <- function(file, depth = 0) {
  regex_oom_guard({
    if (depth > 4 || !file.exists(file)) {
      return(character())
    }
    lines <- trimws(sub("#.*", "", readLines(file, warn = FALSE)))
    lines <- lines[nzchar(lines)]
    out <- character()
    for (l in lines) {
      if (grepl("^include[[:space:]]", l)) {
        for (f in Sys.glob(trimws(sub("^include", "", l)))) {
          out <- c(out, ld_so_conf(f, depth + 1))
        }
      } else if (substr(l, 1, 1) == "/") {
        out <- c(out, l)
      }
    }
    out
  })
}
