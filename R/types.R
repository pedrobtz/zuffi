# C types: names, the per-library type table, and the types the parser
# lays out (design §4.2, §4.4, §6).
#
# Inside zuffi a type is written as C text in a small canonical grammar,
# the form the parser (src/zuffi_cdef.c) gives every type it reads:
#
#   [const] base {'*'} {'[' n ']'}
#
# where `base` is a scalar name ("int", "unsigned long", "double", ...),
# "void", "struct tag", "union tag", "enum tag", or the typedef name of an
# anonymous struct, union or enum ("pt"). Typedefs are resolved, and a
# pointer to a function or an array is "void *" (a function pointer's
# signature is read separately, by fn_type() in R/callback.R). Text a user gives
# (ffi_new(), ffi_sizeof(), ffi_cast(), ffi_arg()) goes through the
# parser first, by user_type().
#
# A typedef with `__attribute__((aligned(n)))` names the same type with
# another alignment (C's _Alignof; its size is unchanged). The text is the
# type's, so a pointer from either spelling points to the same type, and
# user_type() gives the typedef's alignment as the text's "align"
# attribute, which type_info() honours (#33).
#
# Each library handle has its own table (attr(lib, "types")), so two
# libraries can each define `struct config`: `structs` holds the layouts
# of structs and unions, and the enums, by that name; `cdef` the parser's
# own table; `cache` user text already read; `functions` what ffi_cdef()
# declared, for ffi_functions().

# Other spellings of the scalar types, mapped to the names of the C type
# table (src/zuffi_call.c).
type_aliases <- c(
  "_Bool" = "bool",
  "signed short" = "short",
  "short int" = "short",
  "signed short int" = "short",
  "unsigned short int" = "unsigned short",
  "signed" = "int",
  "signed int" = "int",
  "unsigned" = "unsigned int",
  "long int" = "long",
  "signed long" = "long",
  "signed long int" = "long",
  "unsigned long int" = "unsigned long",
  "long long int" = "long long",
  "signed long long" = "long long",
  "signed long long int" = "long long",
  "unsigned long long int" = "unsigned long long",
  "__int128_t" = "__int128",
  "signed __int128" = "__int128",
  "__uint128_t" = "unsigned __int128"
)

# The C type table, as the native code has it.
c_types <- local({
  table <- NULL
  function() {
    if (is.null(table)) {
      table <<- as.data.frame(.Call(zuffi_type_table), stringsAsFactors = FALSE)
    }
    table
  }
})

type_code <- function(name) match(name, c_types()$name) - 1L

# Names of the table that are scalar bases (not the pointer rows).
scalar_bases <- function() {
  t <- c_types()
  t$name[!t$name %in% c("const char *", "void *", "void")]
}

new_type_table <- function() {
  env <- new.env(parent = emptyenv())
  env$structs <- new.env(parent = emptyenv())
  env$cache <- new.env(parent = emptyenv())
  env$functions <- new.env(parent = emptyenv())
  env$cdef <- NULL
  env$seq <- 0
  env
}

# The table type text is read against: the handle's, or with no handle
# (a callback that belongs to no library) the global one.
types_of <- function(lib) {
  if (is.null(lib)) global_types() else lib_types(lib)
}

lib_types <- function(lib) {
  t <- attr(lib, "types")
  if (!is.environment(t)) {
    zuffi_abort("`lib` must be a library handle from ffi_dlopen().", "type")
  }
  t
}

# Text to its parts: list(base, const, ptr, dims). `const` qualifies the
# base; qualifiers of the pointers themselves change nothing zuffi does.
# The parts depend on the text alone, so each text read is kept for the
# session (#37: ffi_include() reads the same few types hundreds of
# times); text that does not read is not kept, and raises each time.
parse_type <- function(x) {
  if (is_string(x) && nzchar(x)) {
    hit <- parsed_types[[x]]
    if (!is.null(hit)) {
      return(hit)
    }
  }
  p <- parse_type_text(x)
  if (length(parsed_types) >= 4096L) {
    rm(list = ls(parsed_types, all.names = TRUE), envir = parsed_types)
  }
  assign(x, p, envir = parsed_types)
  p
}

parsed_types <- new.env(parent = emptyenv())

parse_type_text <- function(x) {
  regex_oom_guard({
    if (!is_string(x) || !nzchar(trimws(x))) {
      zuffi_abort("A C type must be one non-empty string.", "declare")
    }
    y <- gsub("[[:space:]]+", " ", trimws(x))
    dims <- numeric()
    while (grepl("\\[ ?[0-9]+ ?\\]$", y)) {
      dims <- c(as.numeric(sub("^.*\\[ ?([0-9]+) ?\\]$", "\\1", y)), dims)
      y <- trimws(sub("\\[ ?[0-9]+ ?\\]$", "", y))
    }
    if (grepl("[][()]", y)) {
      zuffi_abort(sprintf("Cannot read the C type `%s`.", x), "declare")
    }
    star <- regexpr("*", y, fixed = TRUE)
    ptr <- 0L
    if (star > 0) {
      rest <- substring(y, star)
      ptr <- nchar(gsub("[^*]", "", rest))
      quals <- strsplit(trimws(gsub("*", " ", rest, fixed = TRUE)), " ")[[1]]
      if (!all(quals %in% c("", "const", "volatile", "restrict", "__restrict"))) {
        zuffi_abort(sprintf("Cannot read the C type `%s`.", x), "declare")
      }
      y <- trimws(substring(y, 1, star - 1))
    }
    words <- strsplit(y, " ", fixed = TRUE)[[1]]
    quals <- c("const", "volatile", "restrict", "__restrict")
    is_const <- "const" %in% words
    words <- words[!words %in% quals]
    base <- paste(words, collapse = " ")
    if (!nzchar(base)) {
      zuffi_abort(sprintf("Cannot read the C type `%s`.", x), "declare")
    }
    if (base %in% names(type_aliases)) base <- type_aliases[[base]]
    if (any(dims < 1)) {
      zuffi_abort(sprintf("The array in `%s` has no elements.", x), "declare")
    }
    list(base = base, const = is_const, ptr = ptr, dims = dims)
  })
}

format_type <- function(p) {
  out <- p$base
  if (p$const) out <- paste("const", out)
  if (p$ptr > 0) out <- paste(out, strrep("*", p$ptr))
  if (length(p$dims)) out <- paste0(out, paste0("[", p$dims, "]", collapse = ""))
  out
}

# Canonical text (or its parts) checked against the table: a base that is
# not a scalar must be a struct, union or enum the table holds, or one
# named by its tag (which is then incomplete, D12). Here and in
# type_info(), which run outside regex_oom_guard(), fixed matching rather
# than regular expressions (#49).
canonical_parts <- function(lib, x) {
  p <- if (is.list(x)) x else parse_type(x)
  b <- p$base
  if (b == "void" || b %in% scalar_bases() ||
    startsWith(b, "struct ") || startsWith(b, "union ") || startsWith(b, "enum ") ||
    exists(b, envir = types_of(lib)$structs, inherits = FALSE)) {
    return(p)
  }
  zuffi_abort(sprintf("Unknown C type `%s`.", b), "declare")
}

# What zuffi knows about a type: list(text, kind, size, align, ...), kind
# one of "void", "scalar", "pointer", "struct", "union", "array". A
# pointer's `to` is its pointee's text without the outer const, the tag a
# zuffi_ptr to it carries. `incomplete` gives why zuffi cannot lay a type
# out (D12): it can still be pointed to. Text with an "align" attribute
# (user_type(), an aligned typedef) has that alignment.
type_info <- function(lib, x) {
  own <- if (is.character(x)) attr(x, "align", exact = TRUE)
  if (!is.null(own)) {
    info <- type_info(lib, as.vector(x))
    info$align <- own
    return(info)
  }
  p <- canonical_parts(lib, x)
  if (length(p$dims)) {
    q <- p
    q$dims <- numeric()
    elem <- type_info(lib, q)
    n <- prod(p$dims)
    return(list(
      text = format_type(p), kind = "array", elem = elem, n = n, dims = p$dims,
      size = elem$size * n, align = elem$align, incomplete = elem$incomplete
    ))
  }
  table <- c_types()
  if (p$ptr == 1L && p$base == "char" && p$const) {
    i <- match("const char *", table$name)
    return(list(text = "const char *", kind = "scalar", code = i - 1L,
      size = table$size[[i]], align = table$align[[i]], to = "char"))
  }
  if (p$ptr > 0L) {
    to <- format_type(list(base = p$base, const = p$const && p$ptr > 1L, ptr = p$ptr - 1L, dims = numeric()))
    i <- match("void *", table$name)
    return(list(text = format_type(p), kind = "pointer", to = to, pconst = p$const && p$ptr == 1L,
      size = table$size[[i]], align = table$align[[i]], code = i - 1L))
  }
  if (p$base == "void") {
    return(list(text = "void", kind = "void", size = NA_real_, align = 1,
      incomplete = "`void` has no size"))
  }
  if (p$base %in% table$name) {
    i <- match(p$base, table$name)
    return(list(text = p$base, kind = "scalar", code = i - 1L,
      size = table$size[[i]], align = table$align[[i]]))
  }
  # struct, union or enum
  s <- get0(p$base, envir = types_of(lib)$structs, inherits = FALSE)
  if (is.null(s)) {
    space <- regexpr(" ", p$base, fixed = TRUE)
    kind <- if (space > 0L) substr(p$base, 1L, space - 1L) else p$base
    if (kind == "enum") kind <- "scalar"
    return(list(text = p$base, kind = kind, size = NA_real_, align = NA_real_,
      incomplete = sprintf("`%s` is not declared", p$base)))
  }
  s
}

# Why a type cannot be laid out, or NULL.
type_incomplete <- function(info) info$incomplete

# Why a struct cannot be passed by value, or NULL (design §4.1, §6).
by_value_problem <- function(info) {
  if (!is.null(info$incomplete)) {
    return(sprintf("C `%s` is incomplete: %s", info$text, info$incomplete))
  }
  info$byvalue
}

# ---------------------------------------------------------------------------
# Types the parser laid out (R/cdef.R imports them)

# A struct or union from the parser's export (src/zuffi_cdef_r.c): its
# layout is the parser's, which is this compiler's (test-cdef-layout.R);
# here each member gets what zuffi knows of its type. `reason` makes it
# incomplete (D12): pointers to it work, and its size, members and value
# raise the reason.
import_aggregate <- function(lib, e) {
  info <- list(text = e$name, kind = e$kind, size = NA_real_, align = NA_real_)
  if (!is.null(e$reason)) {
    info$incomplete <- e$reason
    return(info)
  }
  fields <- unname(e$fields)
  members <- lapply(fields, function(f) type_info(lib, f))
  out <- vector("list", length(fields))
  names(out) <- names(e$fields)
  byvalue <- NULL
  for (k in seq_along(fields)) {
    t <- members[[k]]
    m <- names(e$fields)[[k]]
    if (!is.null(t$incomplete) || t$kind == "void") {
      info$incomplete <- sprintf("member `%s` is incomplete: %s", m, t$incomplete %||% "void")
      return(info)
    }
    out[[k]] <- list(type = t, offset = e$offsets[[k]])
    if (is.null(byvalue)) byvalue <- member_by_value_problem(t, m)
  }
  if (e$kind == "union") {
    byvalue <- sprintf("C `%s` is a union, which is not passed by value in this version", e$name)
  } else if (isTRUE(e$packed)) {
    byvalue <- sprintf("C `%s` is packed, which is not passed by value in this version", e$name)
  } else if (!is.null(e$byvalue)) {
    byvalue <- sprintf("C `%s` cannot be passed by value: %s", e$name, e$byvalue)
  } else if (!is.null(byvalue)) {
    byvalue <- sprintf("C `%s` cannot be passed by value: %s", e$name, byvalue)
  }
  info$size <- e$size
  info$align <- e$align
  info$fields <- out
  info$byvalue <- byvalue
  info$packed <- isTRUE(e$packed)
  info
}

# An enum: a scalar of its underlying type (design §6), with its
# enumerators, which results of the type print by (zuffi_enum).
import_enum <- function(e) {
  i <- match(e$base, c_types()$name)
  info <- list(
    text = e$name, kind = "scalar", code = i - 1L, size = c_types()$size[[i]],
    align = c_types()$align[[i]], enum = list(name = e$name, names = e$names, values = e$values)
  )
  if (!is.null(e$reason)) info$incomplete <- e$reason
  info
}

member_by_value_problem <- function(t, m) {
  switch(t$kind,
    struct = ,
    union = if (!is.null(t$byvalue)) sprintf("member `%s`: %s", m, t$byvalue),
    array = member_by_value_problem(t$elem, m),
    scalar = {
      k <- c_types()$kind[[t$code + 1L]]
      if (k == "long double") {
        sprintf("member `%s` is a `long double`", m)
      } else if (k == "int128" && .Platform$OS.type == "windows") {
        sprintf("member `%s` is a 128-bit integer, which libffi does not pass here", m)
      }
    },
    NULL
  )
}

# The libffi description of a struct for the native side: list(elements,
# size, align, offsets), arrays expanded into repeated elements.
ffi_layout <- function(info) {
  elems <- list()
  offs <- integer()
  add <- function(t, off) {
    if (t$kind == "array") {
      for (k in seq_len(t$n) - 1) add(t$elem, off + k * t$elem$size)
    } else {
      elems[[length(elems) + 1L]] <<- if (t$kind %in% c("struct", "union")) ffi_layout(t) else t$code
      offs[[length(offs) + 1L]] <<- as.integer(off)
    }
  }
  for (f in info$fields) add(f$type, f$offset)
  list(elems, info$size, as.integer(info$align), offs)
}

# ---------------------------------------------------------------------------
# Sizes and offsets

#' Sizes and member offsets of C types
#'
#' `ffi_sizeof()` and `ffi_offsetof()` give what C's `sizeof` and
#' `offsetof` give, from zuffi's layout of the type for this platform's
#' ABI: padding, nesting, arrays, unions, and the `packed`, `aligned` and
#' `#pragma pack` attributes of a struct (design §4.2).
#'
#' Types are C text, such as `"int"`, `"struct pt"`, `"char *"` or
#' `"double[4]"`, and struct, union and typedef names are those declared
#' in the library handle. A type zuffi cannot lay out (a struct declared
#' without its members, or with a member it cannot lay out) raises a
#' `zuffi_unsupported_error` that says why.
#'
#' @param lib A handle from [ffi_dlopen()].
#' @param type A C type, as text.
#' @param member A member of a struct or union, as text; `"a.b"` and
#'   `"a[2]"` reach into nested members and arrays.
#' @return A double: the size or offset in bytes.
#' @export
#' @examples
#' lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
#' ffi_sizeof(lib, "double")
#' ffi_sizeof(lib, "int[10]")
#' ffi_close(lib)
ffi_sizeof <- function(lib, type) {
  lib_handle(lib)
  info <- type_info(lib, user_type(lib, type))
  complete_or_abort(info)
  as.double(info$size)
}

#' @rdname ffi_sizeof
#' @export
ffi_offsetof <- function(lib, type, member) {
  lib_handle(lib)
  if (!is_string(member) || !nzchar(member)) {
    zuffi_abort("`member` must be one non-empty string.", "type")
  }
  info <- type_info(lib, user_type(lib, type))
  complete_or_abort(info)
  as.double(member_path(info, member)$offset)
}

complete_or_abort <- function(info) {
  if (info$kind == "void") {
    zuffi_abort("`void` has no size.", "unsupported")
  }
  if (!is.null(info$incomplete)) {
    zuffi_abort(sprintf("C `%s` has no layout: %s.", info$text, info$incomplete), "unsupported")
  }
}

# The type and offset of a member path ("p.d", "a[2]", "pts[1].y").
member_path <- function(info, member) {
  regex_oom_guard({
    parts <- regmatches(member, gregexpr("[A-Za-z_][A-Za-z0-9_]*|\\[[0-9]+\\]", member))[[1]]
    if (!length(parts) || paste(parts, collapse = "") != gsub("[.[:space:]]", "", member)) {
      zuffi_abort(sprintf("Cannot read the member `%s`.", member), "type")
    }
    t <- info
    off <- 0
    for (p in parts) {
      if (startsWith(p, "[")) {
        k <- as.numeric(substr(p, 2, nchar(p) - 1))
        if (t$kind != "array") {
          zuffi_abort(sprintf("`%s` is not an array in `%s`.", member, info$text), "type")
        }
        # one index per dimension: `m[1][2]` of a `short[2][3]`
        d <- t$dims %||% t$n
        if (k >= d[[1]]) {
          zuffi_abort(sprintf("Index %s is past the %s elements of `%s`.", k, d[[1]], t$text), "bounds")
        }
        stride <- t$size / d[[1]]
        off <- off + k * stride
        t <- if (length(d) > 1L) {
          rest <- d[-1]
          list(
            text = paste0(t$elem$text, paste0("[", rest, "]", collapse = "")), kind = "array",
            elem = t$elem, n = prod(rest), dims = rest, size = stride, align = t$align
          )
        } else {
          t$elem
        }
      } else {
        if (!t$kind %in% c("struct", "union") || is.null(t$fields[[p]])) {
          zuffi_abort(sprintf("C `%s` has no member `%s`.", t$text, p), "type")
        }
        off <- off + t$fields[[p]]$offset
        t <- t$fields[[p]]$type
      }
    }
    list(type = t, offset = off)
  })
}

`%||%` <- function(a, b) if (is.null(a)) b else a
