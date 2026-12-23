#' Open, look into and close a shared library
#'
#' `ffi_dlopen()` opens a shared library and returns its handle, an
#' environment into which declarations bind one R function per C function,
#' so that `lib$f(x)` calls `f`. `ffi_dlsym()` returns the address of a
#' symbol. `ffi_close()` closes the handle, and unloads the library only if
#' it was opened with `unload = TRUE`.
#'
#' A `name` with a path separator, or with a library extension (`.so`,
#' `.so.6`, `.dylib`, `.dll`, in any case on macOS and Windows), is opened
#' as given. Anything else is a stem, and `ffi_dlopen("zstd")` looks for the
#' platform's names one directory at a time, the directories of `path`
#' first, so a library found there wins over any system one:
#'
#' * **Linux:** in each directory, `libzstd.so`, then that directory's
#'   versioned `libzstd.so.<n>` files, highest version first, unless
#'   `version` pins one. The unversioned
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
#'   `libzstd-<version>.dll` with `version`), in each directory of `path`
#'   and then in the system directories.
#'
#' The working directory is never searched. The handle records the path of
#' the file that was opened and prints it.
#'
#' `lib$name` and `lib[[name]]` raise a `zuffi_symbol_error` for a name the
#' handle does not bind, saying why where zuffi knows: a macro
#' [ffi_include()] skipped, with the reason [ffi_constants()] lists, or a
#' name given in its `defines`, which is an input and not bound. `exists()`
#' and `get0()` ask without an error. `$` is a method, so a loop that calls
#' one function many times is faster with the function taken out first:
#' `f <- lib$f`, then `f(x)` in the loop.
#'
#' After `ffi_close()`, every function of the handle raises a
#' `zuffi_closed_error`. `ffi_close()` refuses, with a `zuffi_busy_error`,
#' while a pointer whose free function is in the library is still owned
#' (see [ffi_own()]): it collects garbage once first, so a pointer nothing
#' refers to any more is freed rather than counted (design D11). It also
#' refuses from a callback's R code while a call into the library has not
#' returned, as closing would unload the code that call returns into.
#'
#' @section Unloading:
#' By default (`unload = FALSE`) a library stays loaded until R exits:
#' `ffi_close()` closes the handle but keeps zuffi's reference to the
#' library, and the garbage collector never unloads one either. A library
#' that starts threads, registers thread-local destructors or installs exit
#' handlers crashes the process if its code is unloaded while any of them
#' can still run, and no handle can know whether it does: a C thread pool,
#' or a Rust crate on an async runtime such as tokio, keeps worker threads
#' after the call that started them returns. Many systems rarely unload
#' anyway: macOS never unloads a library with thread-local variables, glibc
#' waits while thread-local destructors are pending, and musl never unloads
#' any. Opening the same file again gives the library already loaded.
#'
#' `unload = TRUE` makes `ffi_close()` give the reference back, so that the
#' system may unload the library. Use it to rebuild a C library and load it
#' again in one R session, on Linux or Windows (where a DLL that stays
#' loaded cannot be overwritten), and only for a library that leaves no
#' thread or handler behind.
#'
#' Callbacks made with `lib` (see [ffi_callback()]) live as long as the
#' library stays loaded, since it may have kept their addresses: a close
#' releases them only when it leaves the library unloaded, which needs
#' `unload = TRUE` and no other reference to the library.
#'
#' A library that is still loaded is what the system loader returns for
#' its path, whatever the file holds now. So when the file has changed
#' since it was loaded (a rebuild), `ffi_dlopen()` refuses it with a
#' `zuffi_load_error` rather than run the old code: restart R to load the
#' new file.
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
#' @param unload Whether `ffi_close()` unloads the library: `FALSE`, the
#'   default, keeps it loaded until R exits; `TRUE` lets the system unload
#'   it (see Unloading). The handle records it and prints it.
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
                       int64 = c("double", "zuint"), unload = FALSE) {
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
    if (!is.null(path) && (!is.character(path) || anyNA(path) || !all(nzchar(path)))) {
      zuffi_abort("`path` must be a character vector of directories, none empty.", "type")
    }
    if (identical(int64, c("double", "zuint"))) {
      int64 <- "double"
    }
    if (!is_string(int64) || !int64 %in% c("double", "zuint")) {
      zuffi_abort("`int64` must be \"double\" or \"zuint\".", "type")
    }
    if (int64 == "zuint" && !zuint_available()) {
      zuffi_abort("`int64 = \"zuint\"` needs the zuint package.", "type")
    }
    if (!isTRUE(unload) && !isFALSE(unload)) {
      zuffi_abort("`unload` must be TRUE or FALSE.", "type")
    }

    plan <- lookup_plan(name, version, path, os_name())
    errors <- character()
    for (i in seq_len(nrow(plan))) {
      res <- .Call(zuffi_dlopen, plan$candidate[[i]], plan$as_path[[i]])
      if (!is.null(res$handle)) {
        check_loaded_file(res, plan$candidate[[i]])
        lib <- new.env(parent = emptyenv())
        attr(lib, "handle") <- res$handle
        attr(lib, "path") <- res$path
        attr(lib, "int64") <- int64
        attr(lib, "unload") <- isTRUE(unload)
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
  lib_close(lib, isTRUE(attr(lib, "unload")))
}

# ffi_close() with `unload` given rather than read from the handle:
# uniffi_load() gives back the reference of a library it failed to load,
# whatever the handle says (#54).
lib_close <- function(lib, unload) {
  handle <- lib_handle(lib)
  # a callback's R code inside a call into the library: closing would
  # unload the code that call returns into (#72)
  if (.Call(zuffi_lib_is_open, handle) && .Call(zuffi_lib_active, handle) > 0L) {
    zuffi_abort(sprintf(
      "Cannot close `%s` from a callback it called: a call into it has not returned.",
      basename(attr(lib, "path"))
    ), "busy")
  }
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
  .Call(zuffi_dlclose, handle, unload)
  if (unload) forget_loaded_file(attr(lib, "path"))
  # Callbacks made with lib = live as long as the library's code can call
  # them (design §4.5, D17, #57): released only once the library has left
  # the process. A library kept loaded, by this handle's reference or by
  # another, may have kept their addresses and call them after this close.
  if (unload && !library_loaded(attr(lib, "path"))) {
    types <- lib_types(lib)
    for (cb in types$callbacks) {
      .Call(zuffi_callback_tie, cb, FALSE)
    }
    types$callbacks <- NULL
  }
  invisible(lib)
}

#' @export
`$.zuffi_lib` <- function(x, name) {
  lib_binding(x, name)
}

#' @export
`[[.zuffi_lib` <- function(x, i, ...) {
  lib_binding(x, i)
}

# What `lib$name` gives: the binding, read with .subset2() so that an active
# binding (a constant) raises its own error, or a zuffi_symbol_error saying
# why there is none, where an environment would give NULL (design §4.1, #107).
lib_binding <- function(x, name) {
  value <- .subset2(x, name)
  if (!is.null(value) || !is_string(name) || exists(name, envir = x, inherits = FALSE)) {
    return(value)
  }
  types <- attr(x, "types")
  skipped <- if (is.environment(types) && is.environment(types$constants)) {
    get0(name, envir = types$constants, inherits = FALSE)
  }
  why <- if (!is.null(skipped) && is.na(skipped$kind)) {
    sprintf(", a macro ffi_include() skipped: %s", skipped$reason)
  } else if (is.environment(types) && name %in% types$defines) {
    ": it is a macro given in `defines`, an input to the header, which zuffi does not bind"
  } else {
    ""
  }
  zuffi_abort(sprintf("The handle binds no `%s`%s.", name, why), "symbol")
}

# Whether the system loader still has the library at `path` (a handle's
# loaded path) loaded. A path that cannot be asked about counts as loaded.
library_loaded <- function(path) {
  !is_string(path) || !nzchar(path) || .Call(zuffi_lib_loaded, path)
}

#' @export
print.zuffi_lib <- function(x, ...) {
  open <- .Call(zuffi_lib_is_open, lib_handle(x))
  funs <- sort(declared_functions(x))
  cat("<zuffi_lib> ", attr(x, "path"), if (!open) " (closed)", "\n", sep = "")
  cat("int64: ", attr(x, "int64"), "\n", sep = "")
  cat("unload: ", isTRUE(attr(x, "unload")), "\n", sep = "")
  cat(length(funs), " function", if (length(funs) != 1) "s", if (length(funs)) ": ",
    paste(funs, collapse = ", "), "\n",
    sep = ""
  )
  invisible(x)
}

# What identified the file of each library zuffi loaded, by the path the
# loader gives the library: when zuffi first mapped it, or first found it
# mapped by someone else (#54). Kept while the library stays loaded.
loaded_files <- new.env(parent = emptyenv())

# A library the loader had loaded already is the one it returns, whatever
# the file at its path holds now. If that file is not the one first mapped
# (a rebuild), the handle would run the old code: refused, after giving
# back the reference the open took. Otherwise the first identity is kept.
check_loaded_file <- function(res, candidate) {
  key <- res$path
  if (is.na(key) || !nzchar(key)) {
    return(invisible())
  }
  first <- get0(key, envir = loaded_files, inherits = FALSE)
  if (isTRUE(res$loaded) && !is.null(first) && !identical(first, res$file)) {
    .Call(zuffi_dlclose, res$handle, TRUE)
    zuffi_abort(sprintf(
      "`%s` has changed since this R session loaded it, and the system loader would give back the library it loaded then. Restart R to load the new file.",
      candidate
    ), "load")
  }
  if (!isTRUE(res$loaded) || is.null(first)) {
    assign(key, res$file, envir = loaded_files)
  }
  invisible()
}

# After an unloading close: once nothing keeps the library loaded, its next
# open maps the file afresh, and records it then.
forget_loaded_file <- function(path) {
  if (is_string(path) && nzchar(path) && exists(path, envir = loaded_files, inherits = FALSE) &&
    !library_loaded(path)) {
    rm(list = path, envir = loaded_files)
  }
  invisible()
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
    # Windows and macOS file systems ignore case by default (#105)
    has_ext <- grepl("[.](so([.][0-9]+)*|dylib|dll)$", name, ignore.case = os != "linux")
    if (os == "windows") {
      names <- if (has_ext) {
        name
      } else if (is.null(version)) {
        paste0(c("", "lib"), name, ".dll")
      } else {
        paste0(c("", "lib"), name, "-", version, ".dll")
      }
      # each directory of `path` in turn, both spellings in each; the
      # system's directories last (#105)
      # as.character(): with no `path`, unlist() gives NULL, which
      # file.exists() refuses
      files <- as.character(unlist(lapply(path, function(d) file.path(d, names))))
      return(rbind(out(files[exists(files)], TRUE), out(names, FALSE)))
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
    pattern <- paste0("^lib", gsub("([][.+*?^$(){}|\\\\])", "\\\\\\1", name, perl = TRUE),
      "[.]so[.]([0-9]+([.][0-9]+)*)$")
    # each directory in turn, `path` strictly first: the file, then (for a
    # stem with no version) that directory's sonames, highest first (#105)
    found <- unlist(lapply(search, function(d) {
      f <- file.path(d, file)
      f <- f[exists(f)]
      if (!has_ext && is.null(version)) {
        so <- grep(pattern, list(d), value = TRUE)
        so <- so[order(version_key(sub(pattern, "\\1", so)), decreasing = TRUE, method = "radix")]
        f <- c(f, if (length(so)) file.path(d, so))
      }
      f
    }))
    out(as.character(found), TRUE)
  })
}

# Sort keys that order version strings ("1.10.2") exactly, as digit strings
# rather than numbers, so that no component is too large (#105): a
# component's leading zeros go, a longer one is larger, and equal lengths
# compare digit by digit. A version that is a prefix of another is lower.
version_key <- function(v) {
  parts <- lapply(strsplit(v, ".", fixed = TRUE), function(p) sub("^0+(?=.)", "", p, perl = TRUE))
  width <- max(1L, nchar(unlist(parts)))
  vapply(parts, function(p) {
    # "1" marks a component that exists, so that "1.0" sorts above "1"
    paste0("1", strrep("0", width - nchar(p)), p, collapse = "")
  }, "")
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
