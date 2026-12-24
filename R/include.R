# Headers (design §4.3): a preprocessor turns a header into declarations,
# which the ffi_cdef() parser reads, and a second run of it expands every
# object-like macro the header and its includes define, which the parser
# evaluates as constants where it can. The preprocessor is the system C
# compiler, `R CMD config CC` with `-E`; the c2mir route through zumir waits
# for a zumir release that offers it (roadmap, After 0.1.0).
#
# The readers of the preprocessor's output below use regular expressions
# throughout, and run only under ffi_include(), which runs under
# regex_oom_guard() (#49); cc_found(), which zuffi_info() also reaches, has
# its own.

#' Declare a C library from its header
#'
#' `ffi_include()` runs a C preprocessor over a header and gives the result
#' to the [ffi_cdef()] parser, so that the functions, types and constants
#' the header declares are bound into the handle. Includes, `#if` and
#' macros are expanded as the preprocessor expands them, with `defines`
#' set first.
#'
#' The preprocessor is the C compiler R builds packages with (`R CMD config
#' CC`), run with `-E`, so `ffi_include()` needs a C toolchain: on Windows,
#' Rtools. `preprocessor = "auto"` would also use the `c2mir` preprocessor
#' of the `zumir` package, which needs no toolchain, once a release of it
#' offers one; none does yet, and without a compiler the error says so.
#' A header that includes only the compiler's own headers (`<stddef.h>`,
#' `<stdint.h>`, `<limits.h>`, `<stdarg.h>`, ...) needs nothing else; one
#' that includes the C library's headers (`<stdio.h>`, `<pthread.h>`) needs
#' them installed, and the error names the first header that is not.
#'
#' Constants: each object-like macro that the header, or a file it
#' includes, defines is expanded and bound into the handle where the
#' parser can evaluate the expansion as an integer, floating or string
#' constant, as [ffi_cdef()] binds a `#define`. The rest (macros that
#' expand to a type, a function call or nothing) are skipped, and
#' [ffi_constants()] lists them with the reason.
#'
#' The preprocessor's output is cached for the session, by header, include
#' directories, `defines`, preprocessor and the environment variables that
#' add to its search path (`CPATH`, `C_INCLUDE_PATH`, `SDKROOT`), and used
#' again while no file it read, and no directory it searched or read from,
#' has changed.
#'
#' What a header cannot say, `annotate` adds: which pointer arguments are
#' buffers and of what length, and which results the caller owns (see
#' [ffi_in()]).
#'
#' @param header The header: a path to a file, or a name such as
#'   `"zstd.h"` that the preprocessor finds in `include` or its own
#'   directories.
#' @param lib A handle from [ffi_dlopen()], or what [ffi_dlopen()] takes
#'   to open one. A library opened here is closed again, and given back to
#'   the system, if the header then fails to preprocess, parse or bind.
#' @param include Directories searched for headers, before the
#'   preprocessor's own.
#' @param defines Macros defined before the header is read: a named
#'   character vector, `c(NAME = "value")`; `""` defines one as empty.
#' @param annotate As for [ffi_cdef()]: a list named by function, each a
#'   list naming its arguments, with [ffi_in()], [ffi_out()] or
#'   [ffi_inout()], and `.return` with [ffi_owned()].
#' @param preprocessor `"auto"` or `"cc"`, the system C compiler.
#' @return The handle, invisibly.
#' @seealso [zuffi_info()] lists the preprocessors found.
#' @export
#' @examplesIf !is.na(zuffi::zuffi_info()$target)
#' if ("cc" %in% names(zuffi_info()$preprocessors)) {
#'   h <- tempfile(fileext = ".h")
#'   writeLines(c(
#'     "#include <stddef.h>",
#'     "#define ANSWER (6 * 7)",
#'     "typedef struct { size_t len; double x; } item;",
#'     "double cos(double);"
#'   ), h)
#'   lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
#'   ffi_include(h, lib)
#'   lib$cos(0)
#'   lib$ANSWER
#'   ffi_sizeof(lib, "item")
#'   ffi_close(lib)
#' }
ffi_include <- function(header, lib, include = character(), defines = character(),
                        annotate = list(), preprocessor = c("auto", "cc")) {
  regex_oom_guard({
    if (!is_string(header) || !nzchar(header)) {
      zuffi_abort("`header` must be one non-empty string: a header file or name.", "type")
    }
    if (!is.character(include) || anyNA(include)) {
      zuffi_abort("`include` must be a character vector of directories, with no NA.", "type")
    }
    missing_dir <- include[!dir.exists(include)]
    if (length(missing_dir)) {
      zuffi_abort(sprintf("The include directory `%s` does not exist.", missing_dir[[1]]), "preprocess")
    }
    check_defines(defines)
    check_annotate(annotate)
    if (!is.character(preprocessor) || anyNA(preprocessor) || !length(preprocessor) ||
      !all(preprocessor %in% c("auto", "cc"))) {
      zuffi_abort("`preprocessor` must be \"auto\" or \"cc\".", "type")
    }
    preprocessor <- preprocessor[[1]]
    opened <- NULL
    if (!inherits(lib, "zuffi_lib")) {
      if (!is_string(lib) || !nzchar(lib)) {
        zuffi_abort("`lib` must be a handle from ffi_dlopen(), or a library name or path for it to open.", "type")
      }
      lib <- opened <- ffi_dlopen(lib)
      # a library this call opened and could not declare is closed with
      # its reference given back, as a failed uniffi_load() does (#58); a
      # failure binds nothing (the journal is undone), so nothing holds it
      on.exit(
        if (!is.null(opened)) {
          try(lib_close(opened, unload = TRUE), silent = TRUE)
        },
        add = TRUE
      )
    }
    lib_handle(lib)

    pp <- preprocess(header, include, defines, preprocessor)
    res <- .Call(zuffi_cdef_parse, cdef_table(lib), pp$decls)
    if (!is.null(res$error)) {
      include_abort(res, pp$decls, header)
    }
    # a macro with the name of a function the handle declares stays the
    # function (a C library may define one to itself, as glibc does)
    funs <- c(
      declared_functions(lib),
      vapply(res$changes, function(e) if (e$kind == "function") e$name else "", "")
    )
    keep <- !pp$constants$name %in% funs
    # sprintf(), not paste0(), so that no constants is no lines (paste0()
    # would make one `#define` with no name)
    text <- paste(sprintf("#define %s %s", pp$constants$name[keep], pp$constants$value[keep]), collapse = "\n")
    con <- .Call(zuffi_cdef_constants, res$table, enc2utf8(text))
    cdef_bind(lib, c(res$changes, con$changes), con$table, FALSE, annotate)
    refused <- pp$refused[!pp$refused %in% funs]
    record_skipped(lib, rbind(skipped_frame(res$skipped), skipped_frame(con$skipped), data.frame(
      name = refused, reason = rep("the preprocessor refused its expansion", length(refused)),
      stringsAsFactors = FALSE
    )))
    # what `lib$NAME` says of a `defines` name it does not bind (#107)
    types <- lib_types(lib)
    types$defines <- union(types$defines, names(defines))
    opened <- NULL
    invisible(lib)
  })
}

check_defines <- function(defines) {
  if (is.null(defines) || (is.character(defines) && !length(defines))) {
    return(invisible())
  }
  nm <- names(defines)
  if (!is.character(defines) || anyNA(defines) || is.null(nm) || anyNA(nm) ||
    !all(grepl("^[A-Za-z_][A-Za-z0-9_]*$", nm)) || anyDuplicated(nm)) {
    zuffi_abort("`defines` must be a character vector named by macro, as c(NAME = \"value\"), with no NA.", "type")
  }
  if (any(grepl("[\r\n]", defines))) {
    zuffi_abort("A value in `defines` must be one line.", "type")
  }
  invisible()
}

# The constants the parser skipped: a data frame of name and reason.
skipped_frame <- function(raw) {
  s <- rawToChar(raw)
  Encoding(s) <- "UTF-8"
  if (!validUTF8(s)) s <- iconv(s, "UTF-8", "UTF-8", sub = "?")
  lines <- strsplit(s, "\n", fixed = TRUE)[[1]]
  lines <- lines[nzchar(lines)]
  parts <- regmatches(lines, regexpr("\t", lines, fixed = TRUE), invert = TRUE)
  data.frame(
    name = vapply(parts, `[`, "", 1L),
    reason = vapply(parts, function(x) if (length(x) > 1) x[[2]] else "", ""),
    stringsAsFactors = FALSE
  )
}

# The parser's error in a preprocessed header, placed in the file and line
# the preprocessor's line markers give.
include_abort <- function(res, decls, header) {
  where <- ""
  if (res$line > 0L) {
    lines <- strsplit(decls, "\n", fixed = TRUE)[[1]]
    m <- markers(lines[seq_len(min(res$line, length(lines)))])
    k <- max(which(!is.na(m$file)), 0L)
    if (k > 0L) {
      where <- sprintf("%s, line %d, column %d: ", m$file[[k]], m$line[[k]] + (res$line - k - 1L), res$column)
    }
  }
  if (!nzchar(where)) {
    where <- if (res$line > 0L) sprintf("Line %d, column %d of the preprocessed header: ", res$line, res$column) else ""
  }
  stop(structure(
    class = c("zuffi_declare_error", "zuffi_error", "error", "condition"),
    list(
      message = sprintf("In `%s`: %s%s.", header, where, res$error), call = NULL,
      line = res$line, column = res$column
    )
  ))
}

# Line markers, `# 12 "file" 1 3`: for each line, the file and line it
# names, or NA.
markers <- function(lines) {
  rx <- "^#[[:space:]]*(line[[:space:]]+)?([0-9]+)[[:space:]]+\"((\\\\.|[^\"\\\\])*)\"(.*)$"
  is_m <- grepl(rx, lines, perl = TRUE)
  file <- rep(NA_character_, length(lines))
  line <- rep(NA_integer_, length(lines))
  enter <- rep(FALSE, length(lines))
  file[is_m] <- unescape_c(sub(rx, "\\3", lines[is_m], perl = TRUE))
  line[is_m] <- as.integer(sub(rx, "\\2", lines[is_m], perl = TRUE))
  # flag 1: the marker enters a file (gcc and clang alike)
  enter[is_m] <- grepl("^[[:space:]]+1([[:space:]]|$)", sub(rx, "\\5", lines[is_m], perl = TRUE))
  list(file = file, line = line, enter = enter)
}

# A file name as a line marker writes it: `\\` and `\"` escaped.
unescape_c <- function(x) {
  gsub("\\\\(.)", "\\1", x, perl = TRUE)
}

# ---------------------------------------------------------------------------
# Preprocessing

# The preprocessor's output for a header: list(decls, constants, files),
# `decls` the declarations as one string, `constants` a data frame of the
# object-like macros' names and expansions, `files` the files read. Cached
# while none of the files changes.
preprocess <- function(header, include, defines, preprocessor) {
  cc <- find_preprocessor(preprocessor)
  path <- if (file.exists(header) && !dir.exists(header)) normalize(header) else NA_character_
  include <- normalize(include)
  # the compiler's own search path from the environment is part of the key
  # (#77)
  env <- Sys.getenv(cc_env_vars)
  key <- paste(c(cc, header, path, include, "\001", names(defines), "\001", defines, "\001", env),
    collapse = "\002"
  )
  hit <- include_cache$get(key)
  if (!is.null(hit) && identical(file_stamps(hit$watched), hit$stamps)) {
    return(hit)
  }
  unit <- c(
    sprintf("#define %s %s", names(defines), enc2utf8(unname(defines))),
    if (is.na(path)) sprintf("#include <%s>", header) else sprintf("#include \"%s\"", path)
  )
  first <- run_cc(cc, unit, include, c("-E", "-dD"), header)
  scan <- scan_output(first$lines, first$unit)
  probed <- probe_macros(cc, unit, scan$names, include, header)
  name <- probed$name
  value <- probed$value
  # a macro that expands to its own name is one the header did not define
  # in the end, or defines to an enumerator of the same name
  keep <- value != name & name %in% scan$names
  out <- list(
    decls = enc2utf8(paste(scan$decls, collapse = "\n")),
    constants = data.frame(name = name[keep], value = value[keep], stringsAsFactors = FALSE),
    refused = probed$refused,
    files = scan$files
  )
  # every file read, and every directory searched or read from: a header
  # created in one changes its time, and may shadow one read before (#77)
  paths <- env[nzchar(env) & names(env) != "SDKROOT"]
  env_dirs <- as.character(unlist(strsplit(paths, .Platform$path.sep, fixed = TRUE)))
  dirs <- unique(c(include, normalize(env_dirs[nzchar(env_dirs)]), dirname(out$files)))
  out$watched <- c(out$files, dirs)
  out$stamps <- file_stamps(out$watched)
  include_cache$set(key, out)
  out
}

# The probe: one line per macro name, `zuffi_probe_("NAME") NAME`, which
# the preprocessor expands. `-P` keeps each expansion on its line (gcc
# otherwise breaks a line with a marker where a token comes from a system
# header's macro), and a line that does not start a probe still continues
# the one before. A macro whose expansion the preprocessor refuses (a `##`
# that pastes no token, as MinGW's headers have) is dropped and the rest
# probed again: its name is returned in `refused`.
probe_macros <- function(cc, unit, names, include, header) {
  refused <- character()
  for (attempt in 1:4) {
    first <- length(unit) + 1L
    probe <- c(unit, sprintf("zuffi_probe_(\"%s\") %s", names, names))
    run <- run_cc(cc, probe, include, c("-E", "-P"), header, fail = attempt < 4)
    if (is.null(run$status)) break
    # the probe lines the preprocessor named in its errors: where the error
    # is (clang), or where the macro it is in was expanded (gcc's notes)
    at <- error_lines(run$msg, "unit.c")
    at <- unique(at[at >= first & at <= length(probe)]) - first + 1L
    if (!length(at)) {
      preprocess_abort(run$msg, header, run$status)
    }
    refused <- c(refused, names[at])
    names <- names[-at]
  }
  lines <- run$lines[!grepl("^#", run$lines)]
  starts <- startsWith(lines, "zuffi_probe_(")
  group <- cumsum(starts)
  lines <- lines[group > 0]
  joined <- vapply(split(trimws(lines), group[group > 0]), paste, "", collapse = " ", USE.NAMES = FALSE)
  rx <- "^zuffi_probe_\\(\"([A-Za-z_][A-Za-z0-9_]*)\"\\)[[:space:]]*(.*?)[[:space:]]*$"
  hits <- grep(rx, joined, perl = TRUE, value = TRUE)
  list(
    name = sub(rx, "\\1", hits, perl = TRUE),
    value = sub(rx, "\\2", hits, perl = TRUE),
    refused = refused
  )
}

# The lines of `file` that the diagnostics `msg` name in an error, or in
# the notes that follow one, as gcc names a macro's expansion: "x.h:48:30:
# error: ...", then "unit.c:250:1: note: in expansion of macro 'X'".
error_lines <- function(msg, file) {
  diag <- "^(.*?):([0-9]+):([0-9]+:)? *(fatal error|error|warning|note):.*$"
  kind <- ifelse(grepl(diag, msg, perl = TRUE), sub(diag, "\\4", msg, perl = TRUE), "")
  in_error <- FALSE
  out <- integer()
  for (k in seq_along(msg)) {
    if (kind[[k]] %in% c("error", "fatal error")) in_error <- TRUE
    if (kind[[k]] == "warning") in_error <- FALSE
    if (in_error && nzchar(kind[[k]])) {
      path <- sub(diag, "\\1", msg[[k]], perl = TRUE)
      if (basename(gsub("\\\\", "/", path)) == file) {
        out <- c(out, as.integer(sub(diag, "\\2", msg[[k]], perl = TRUE)))
      }
    }
  }
  out
}

include_cache <- local({
  env <- new.env(parent = emptyenv())
  list(
    get = function(key) get0(key, envir = env, inherits = FALSE),
    set = function(key, value) assign(key, value, envir = env),
    clear = function() rm(list = ls(env, all.names = TRUE), envir = env)
  )
})

# The environment variables that change where the compiler looks for
# headers (gcc and clang alike; SDKROOT for Apple's clang).
cc_env_vars <- c("CPATH", "C_INCLUDE_PATH", "SDKROOT")

file_stamps <- function(files) {
  info <- file.info(files, extra_cols = FALSE)
  paste(info$size, as.numeric(info$mtime))
}

normalize <- function(x) {
  normalizePath(x, winslash = "/", mustWork = FALSE)
}

# What the first run printed: the declarations (every `#define` and
# `#undef` line blanked, so that line markers still count right), the
# object-like macros defined at the end by the header and the files it
# includes, and those files.
scan_output <- function(lines, unit) {
  m <- markers(lines)
  file <- m$file
  idx <- cumsum(!is.na(file))
  file <- c(NA_character_, file[!is.na(file)])[idx + 1L]
  files <- unique(file[!is.na(file) & !grepl("^<.*>$", file)])
  files <- files[normalize(files) != unit]
  own <- !is.na(file) & file %in% included_by(m, unit)
  def_rx <- "^#[[:space:]]*define[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)(\\(?)(.*)$"
  undef_rx <- "^#[[:space:]]*undef[[:space:]]+([A-Za-z_][A-Za-z0-9_]*).*$"
  is_def <- grepl(def_rx, lines, perl = TRUE)
  is_undef <- grepl(undef_rx, lines, perl = TRUE)
  # the last word on each name: defined (object-like, in the header's
  # files) or not
  ev <- which(is_def | is_undef)
  ev_name <- ifelse(is_def[ev], sub(def_rx, "\\1", lines[ev], perl = TRUE), sub(undef_rx, "\\1", lines[ev], perl = TRUE))
  ev_ok <- is_def[ev] & sub(def_rx, "\\2", lines[ev], perl = TRUE) == "" & own[ev]
  last <- !duplicated(ev_name, fromLast = TRUE)
  names <- ev_name[last & ev_ok]

  decls <- lines
  # `#pragma pack(push, NAME)`: gcc prints the pragma unexpanded, so its
  # object-like macros are replaced with the value they had there
  pk <- grep("^#[[:space:]]*pragma[[:space:]]+pack[[:space:]]*\\(.*[A-Za-z_]", decls)
  for (i in pk) {
    decls[[i]] <- expand_pack(decls[[i]], lines[ev[ev < i]], def_rx)
  }
  decls[is_def | is_undef] <- ""
  list(decls = decls, names = names, files = files[file.exists(files)])
}

# The files the unit includes, directly or through each other. A file
# the compiler includes before the unit, from `<command-line>` (glibc's
# gcc includes <stdc-predef.h> in every unit, and `-include` does the
# same), is not one of them: its macros are not the header's.
included_by <- function(m, unit) {
  at <- which(!is.na(m$file))
  seen <- unique(m$file[at])
  is_unit <- normalize(seen) == unit
  own <- is_unit
  names(own) <- seen
  current <- NA_character_
  for (i in at) {
    f <- m$file[[i]]
    # `<built-in>` and `<command-line>` are the compiler's, never the
    # unit's, though clang enters `<built-in>` from the unit's first line
    if (m$enter[[i]] && !is.na(current) && own[[current]] && !grepl("^<.*>$", f)) {
      own[[f]] <- TRUE
    }
    current <- f
  }
  seen[own & !is_unit]
}

expand_pack <- function(line, defs, def_rx) {
  words <- regmatches(line, gregexpr("[A-Za-z_][A-Za-z0-9_]*", line))[[1]]
  words <- setdiff(words, c("pragma", "pack", "push", "pop", "show"))
  for (w in words) {
    d <- defs[startsWith(defs, "#") & grepl(sprintf("^#[[:space:]]*define[[:space:]]+%s[[:space:]]", w), defs)]
    if (length(d)) {
      v <- trimws(sub(def_rx, "\\3", d[[length(d)]], perl = TRUE))
      if (grepl("^[0-9]+$", v)) {
        line <- gsub(sprintf("\\b%s\\b", w), v, line, perl = TRUE)
      }
    }
  }
  line
}

# Run the preprocessor on `unit` (lines of C), with the arguments in a
# response file so that no shell quotes them: list(lines, unit), `unit`
# the file it read, normalised.
run_cc <- function(cc, unit, include, flags, header, fail = FALSE) {
  dir <- tempfile("zuffi-include")
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE))
  src <- normalize(file.path(dir, "unit.c"))
  out <- file.path(dir, "out.i")
  err <- file.path(dir, "err.txt")
  rsp <- file.path(dir, "args.rsp")
  writeLines(unit, src, useBytes = TRUE)
  args <- c(cc$args, flags, if (length(include)) paste0("-I", include), src)
  writeLines(rsp_quote(args), rsp, useBytes = TRUE)
  status <- suppressWarnings(system2(cc$program, paste0("@", shQuote(normalize(rsp))), stdout = out, stderr = err))
  # the output is the header's bytes, which C reads as UTF-8: read in the
  # session's encoding, they would be translated on the way (#75)
  lines <- if (file.exists(out)) readLines(out, warn = FALSE, encoding = "UTF-8") else character()
  bad <- which(!validUTF8(lines))
  if (length(bad)) {
    zuffi_abort(sprintf(
      "The preprocessed `%s` is not valid UTF-8 at line %d: zuffi reads headers as UTF-8.",
      header, bad[[1]]
    ), "encoding")
  }
  if (!identical(as.integer(status), 0L)) {
    msg <- if (file.exists(err)) readLines(err, warn = FALSE) else character()
    if (fail) {
      return(list(lines = lines, unit = src, status = status, msg = msg))
    }
    preprocess_abort(msg, header, status)
  }
  list(lines = lines, unit = src)
}

# An argument as a response file reads it: double-quoted, with `\` and `"`
# escaped (gcc and clang alike).
rsp_quote <- function(x) {
  paste0("\"", gsub("([\\\\\"])", "\\\\\\1", x), "\"")
}

# The preprocessor failed: name the header it could not find, if that was
# why, or its first error.
preprocess_abort <- function(msg, header, status) {
  rx <- c(
    "^.*fatal error: '([^']+)' file not found.*$", # clang
    "^.*fatal error: ([^:]+): No such file or directory.*$" # gcc
  )
  for (r in rx) {
    hit <- grep(r, msg, value = TRUE, perl = TRUE)
    if (length(hit)) {
      missing <- sub(r, "\\1", hit[[1]], perl = TRUE)
      zuffi_abort(sprintf(
        "Cannot read `%s`: the header `%s` was not found. Give the directory that holds it in `include`, or install it (a library's headers come with its development package).",
        header, missing
      ), "preprocess")
    }
  }
  first <- grep("error", msg, value = TRUE)
  first <- if (length(first)) first[[1]] else if (length(msg)) msg[[1]] else sprintf("exit status %s", status)
  zuffi_abort(sprintf("The preprocessor failed on `%s`: %s", header, trimws(first)), "preprocess")
}

# The preprocessor to run: list(name, program, args), or an error naming
# what is missing.
find_preprocessor <- function(preprocessor) {
  cc <- cc_command()
  if (!is.null(cc)) {
    return(cc)
  }
  windows <- .Platform$OS.type == "windows"
  msg <- if (windows) {
    "ffi_include() needs a C preprocessor, which on Windows is Rtools' gcc, and found no C compiler (`R CMD config CC`). Install Rtools, or preprocess the header elsewhere and give the declarations to ffi_cdef()."
  } else if (preprocessor == "cc") {
    "ffi_include(preprocessor = \"cc\") needs the C compiler `R CMD config CC` names, and found none. Install a C toolchain, or preprocess the header elsewhere and give the declarations to ffi_cdef()."
  } else {
    "ffi_include() needs a C preprocessor and found none: no release of zumir offers its c2mir preprocessor yet, and no C compiler was found (`R CMD config CC`). Install a C toolchain, or preprocess the header elsewhere and give the declarations to ffi_cdef()."
  }
  zuffi_abort(msg, "preprocess")
}

# The C compiler R builds packages with, as list(name, program, args), or
# NULL when there is none. `R CMD config CC` is asked once a session.
cc_command <- local({
  found <- NULL
  function() {
    if (is.null(found)) {
      r <- file.path(R.home("bin"), "R")
      out <- tryCatch(
        suppressWarnings(system2(r, c("CMD", "config", "CC"), stdout = TRUE, stderr = FALSE)),
        error = function(e) character()
      )
      found <<- cc_found(out)
    }
    if (length(found)) found else NULL
  }
})

# The compiler `R CMD config CC` printed (`out`), as list(name, command,
# program, args), or list() when `which` finds no such program.
cc_found <- function(out, which = Sys.which) {
  regex_oom_guard({
    cmd <- trimws(paste(out, collapse = " "))
    words <- strsplit(cmd, "[[:space:]]+")[[1]]
    program <- if (length(words) && nzchar(words[[1]])) which(words[[1]]) else ""
    if (nzchar(program)) {
      list(name = "cc", command = cmd, program = unname(program), args = words[-1])
    } else {
      list()
    }
  })
}

# The preprocessors ffi_include() can use here, for zuffi_info().
preprocessors_found <- function() {
  cc <- cc_command()
  if (is.null(cc)) character() else c(cc = cc$command)
}
