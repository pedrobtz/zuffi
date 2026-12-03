# C types: names, the per-library type table, and the layout engine
# (design §4.2, §4.4, §6).
#
# A type is written as C text in a small canonical grammar, the form Stage
# 4's parser produces:
#
#   [const] base [const] {'*' [const]} {'[' n ']'}
#
# where `base` is a scalar name ("int", "unsigned long", "double", ...),
# "void", "struct tag", "union tag", or a typedef name declared in the
# library. Arrays appear in struct members and in ffi_new().
#
# Each library handle has its own table (attr(lib, "types")), so two
# libraries can each define `struct config`: `structs` holds struct and
# union layouts by name ("struct pt"), `typedefs` the parsed form each
# typedef name stands for.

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
  env$typedefs <- new.env(parent = emptyenv())
  env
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
parse_type <- function(x) {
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
}

format_type <- function(p) {
  out <- p$base
  if (p$const) out <- paste("const", out)
  if (p$ptr > 0) out <- paste(out, strrep("*", p$ptr))
  if (length(p$dims)) out <- paste0(out, paste0("[", p$dims, "]", collapse = ""))
  out
}

# The parsed form with typedefs replaced by what they name, so that equal
# types have equal text. A typedef is stored already resolved, so one
# lookup suffices.
canonical_parts <- function(lib, x) {
  p <- if (is.list(x)) x else parse_type(x)
  b <- p$base
  if (b == "void" || b %in% scalar_bases() || grepl("^(struct|union) ", b)) {
    return(p)
  }
  t <- get0(b, envir = lib_types(lib)$typedefs, inherits = FALSE)
  if (is.null(t)) {
    zuffi_abort(sprintf("Unknown C type `%s`.", b), "declare")
  }
  if (length(t$dims) && p$ptr > 0) {
    zuffi_abort(sprintf("`%s` is a pointer to an array, which zuffi does not lay out.", format_type(p)), "declare")
  }
  list(
    base = t$base,
    const = t$const || (p$const && t$ptr == 0),
    ptr = t$ptr + p$ptr,
    dims = c(p$dims, t$dims)
  )
}

canonical_text <- function(lib, x) format_type(canonical_parts(lib, x))

# What zuffi knows about a type: list(text, kind, size, align, ...), kind
# one of "void", "scalar", "pointer", "struct", "union", "array". A
# pointer's `to` is its pointee's text without the outer const, the tag a
# zuffi_ptr to it carries. `incomplete` gives why zuffi cannot lay a type
# out (D12): it can still be pointed to.
type_info <- function(lib, x) {
  p <- canonical_parts(lib, x)
  if (length(p$dims)) {
    q <- p
    q$dims <- numeric()
    elem <- type_info(lib, q)
    n <- prod(p$dims)
    return(list(
      text = format_type(p), kind = "array", elem = elem, n = n,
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
  # struct or union
  s <- get0(p$base, envir = lib_types(lib)$structs, inherits = FALSE)
  if (is.null(s)) {
    kind <- sub(" .*", "", p$base)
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
# Declaring types (the parser's target, like ffi_declare() for functions)

# Declare `struct tag` or `union tag` in lib's type table, with members
# `fields`, a named character vector of C type texts in declaration order;
# `fields = NULL` declares it without a body (an opaque type, which can
# only be pointed to). `packed` is __attribute__((packed)), `pack` a
# #pragma pack(n) in force, `aligned` __attribute__((aligned(n))) on the
# type. `incomplete` gives the reason a parser could not lay it out (a
# bit-field, say): pointers to it work, and its size, members and value
# raise that reason (D12). Returns the layout, invisibly.
ffi_declare_type <- function(lib, name, fields = NULL, packed = FALSE, pack = NULL,
                             aligned = NULL, incomplete = NULL) {
  types <- lib_types(lib)
  if (!is_string(name) || !grepl("^(struct|union) [^ *]+$", name)) {
    zuffi_abort("`name` must be \"struct <tag>\" or \"union <tag>\".", "declare")
  }
  kind <- sub(" .*", "", name)
  info <- list(text = name, kind = kind, size = NA_real_, align = NA_real_)
  if (!is.null(incomplete)) {
    if (!is_string(incomplete)) zuffi_abort("`incomplete` must be one string.", "declare")
    info$incomplete <- incomplete
  } else if (is.null(fields)) {
    info$incomplete <- sprintf("`%s` is declared without its members", name)
  }
  if (!is.null(info$incomplete)) {
    assign(name, info, envir = types$structs)
    return(invisible(info))
  }
  if (!is.character(fields) || !length(fields) || is.null(names(fields)) ||
    anyNA(names(fields)) || !all(nzchar(names(fields))) || anyDuplicated(names(fields))) {
    zuffi_abort("`fields` must be a character vector of C types named by distinct members.", "declare")
  }
  if (!isTRUE(packed) && !isFALSE(packed)) zuffi_abort("`packed` must be TRUE or FALSE.", "declare")
  check_pow2 <- function(v, what) {
    if (!is.null(v) && (!is.numeric(v) || length(v) != 1 || is.na(v) || v < 1 || v > 4096 ||
      v != trunc(v) || bitwAnd(as.integer(v), as.integer(v) - 1L) != 0L)) {
      zuffi_abort(sprintf("`%s` must be a power of two from 1 to 4096.", what), "declare")
    }
  }
  check_pow2(pack, "pack")
  check_pow2(aligned, "aligned")
  limit <- if (packed) 1 else if (!is.null(pack)) pack else Inf

  members <- lapply(unname(fields), function(f) type_info(lib, f))
  names(members) <- names(fields)
  offset <- 0
  align <- 1
  size <- 0
  byvalue <- NULL
  out <- list()
  for (m in names(members)) {
    t <- members[[m]]
    if (!is.null(t$incomplete) || t$kind == "void") {
      info$incomplete <- sprintf("member `%s` is incomplete: %s", m, t$incomplete %||% "void")
      assign(name, info, envir = types$structs)
      return(invisible(info))
    }
    a <- min(t$align, limit)
    off <- if (kind == "union") 0 else ceiling(offset / a) * a
    out[[m]] <- list(type = t, offset = off)
    offset <- off + t$size
    size <- max(size, offset)
    align <- max(align, a)
    if (is.null(byvalue)) byvalue <- member_by_value_problem(t, m)
  }
  if (!is.null(aligned)) align <- max(align, aligned)
  size <- ceiling(size / align) * align
  if (kind == "union") {
    byvalue <- sprintf("C `%s` is a union, which is not passed by value in this version", name)
  } else if (packed || !is.null(pack)) {
    byvalue <- sprintf("C `%s` is packed, which is not passed by value in this version", name)
  } else if (!is.null(byvalue)) {
    byvalue <- sprintf("C `%s` cannot be passed by value: %s", name, byvalue)
  }
  info$size <- size
  info$align <- align
  info$fields <- out
  info$byvalue <- byvalue
  info$packed <- packed || !is.null(pack)
  assign(name, info, envir = types$structs)
  invisible(info)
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

# Declare a typedef: `name` stands for the type `type`.
ffi_declare_typedef <- function(lib, name, type) {
  types <- lib_types(lib)
  if (!is_string(name) || !grepl("^[A-Za-z_][A-Za-z0-9_]*$", name) ||
    name %in% c(scalar_bases(), "void", "const", "struct", "union")) {
    zuffi_abort("`name` must be an identifier that is not a C type keyword.", "declare")
  }
  p <- canonical_parts(lib, type)
  assign(name, p, envir = types$typedefs)
  invisible(p)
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
  info <- type_info(lib, type)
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
  info <- type_info(lib, type)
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
      if (k >= t$n) {
        zuffi_abort(sprintf("Index %s is past the %s elements of `%s`.", k, t$n, t$text), "bounds")
      }
      off <- off + k * t$elem$size
      t <- t$elem
    } else {
      if (!t$kind %in% c("struct", "union") || is.null(t$fields[[p]])) {
        zuffi_abort(sprintf("C `%s` has no member `%s`.", t$text, p), "type")
      }
      off <- off + t$fields[[p]]$offset
      t <- t$fields[[p]]$type
    }
  }
  list(type = t, offset = off)
}

`%||%` <- function(a, b) if (is.null(a)) b else a
