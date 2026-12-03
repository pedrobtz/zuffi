# The UniFFI runtime's R half (design §7.2, D9, D10). Bindings for a crate,
# written by hand until Stage 6 generates them, are R code evaluated in an
# environment whose enclosure is zuffi's namespace. They declare the
# crate's scaffolding functions with ffi_cdef() and describe its types and
# functions with the calls below; every byte is read and written by the C
# runtime (src/zuffi_uniffi.c).
#
#   crate <- uniffi_crate(lib, "zuffi_uniffi_fixture", contract = 33L,
#                         checksums = c(func_echo_i8 = 42090L, ...))
#   uniffi_record(crate, "Point", c(x = "f64", y = "f64"))
#   uniffi_object(crate, "Counter", clone = "...", free = "...")
#   echo_i8 <- uniffi_fn(crate, "uniffi_<ns>_fn_func_echo_i8", c(x = "i8"), "i8")
#   uniffi_method(crate, "Counter", "get", "uniffi_<ns>_fn_method_counter_get",
#                 ret = "i64")
#
# Type text: i8, u8, i16, u16, i32, u32, i64, u64, f32, f64, bool, string,
# bytes (owned, Vec<u8>), borrowed_bytes (&[u8], an argument only),
# option<T>, sequence<T>, map<string, T>, and the name of a record, enum,
# error, object or custom type the crate described.

# The kinds of type description, numbered as enum ukind in the C runtime.
uniffi_kinds <- c(
  i8 = 1L, u8 = 2L, i16 = 3L, u16 = 4L, i32 = 5L, u32 = 6L, i64 = 7L,
  u64 = 8L, f32 = 9L, f64 = 10L, bool = 11L, string = 12L, bytes = 13L,
  borrowed_bytes = 14L, option = 15L, sequence = 16L, map = 17L,
  record = 18L, enum = 19L, object = 20L
)

# The C type a scaffolding function declares for each kind, directly.
uniffi_ctypes <- c(
  i8 = "int8_t", u8 = "uint8_t", i16 = "int16_t", u16 = "uint16_t",
  i32 = "int32_t", u32 = "uint32_t", i64 = "int64_t", u64 = "uint64_t",
  f32 = "float", f64 = "double", bool = "int8_t", object = "uint64_t",
  borrowed_bytes = "ForeignBytes"
)

# The scaffolding's own types, as UniFFI 0.33's generated C header has them.
uniffi_core_types <- "
typedef struct RustBuffer { uint64_t capacity; uint64_t len; uint8_t *data; } RustBuffer;
typedef struct ForeignBytes { int32_t len; const uint8_t *data; } ForeignBytes;
typedef struct RustCallStatus { int8_t code; RustBuffer error_buf; } RustCallStatus;
"

# The contract versions the runtime reads: UniFFI's minor version, 33 for
# 0.33 (D9; the maintainer's decision of 2026-12-03, design §14 Q3).
uniffi_contracts <- function() .Call(zuffi_uniffi_contracts)

# Open a crate's runtime context: checks the library's contract version
# and every checksum against the bindings' before anything else is called
# (design §7.2, D9). `checksums` is named by what follows
# `uniffi_<namespace>_checksum_`: func_<f>, method_<object>_<m>,
# constructor_<object>_<c>.
uniffi_crate <- function(lib, namespace, contract, checksums = integer()) {
  lib_handle(lib)
  if (!is_string(namespace) || !grepl("^[A-Za-z_][A-Za-z0-9_]*$", namespace)) {
    zuffi_abort("`namespace` must be a UniFFI namespace, such as \"my_crate\".", "type")
  }
  readable <- uniffi_contracts()
  if (!is.numeric(contract) || length(contract) != 1L || is.na(contract)) {
    zuffi_abort("`contract` must be one contract version.", "type")
  }
  if (!contract %in% readable) {
    zuffi_abort(sprintf(
      "These bindings are for UniFFI contract version %s, and zuffi reads version %s (UniFFI 0.%s).",
      format(contract), paste(readable, collapse = ", "), paste(readable, collapse = ", 0.")
    ), "contract")
  }
  if (!is.numeric(checksums) || anyNA(checksums) || (length(checksums) &&
    (is.null(names(checksums)) || !all(grepl("^(func|method|constructor)_[A-Za-z0-9_]+$", names(checksums)))))) {
    zuffi_abort("`checksums` must be numbers named func_<f>, method_<object>_<m> or constructor_<object>_<c>.", "type")
  }

  # the scaffolding's own structs; declared again differently, ffi_cdef()
  # refuses them, so their layout is checked once, here
  ffi_cdef(lib, uniffi_core_types)
  for (t in c("RustBuffer", "RustCallStatus", "ForeignBytes")) {
    size <- ffi_sizeof(lib, t)
    if (size != c(RustBuffer = 24, RustCallStatus = 32, ForeignBytes = 16)[[t]]) {
      zuffi_abort(sprintf("`%s` is declared with another layout than UniFFI's.", t), "declare")
    }
  }
  version <- paste0("ffi_", namespace, "_uniffi_contract_version")
  ffi_cdef(lib, sprintf(
    "uint32_t %s(void);
     RustBuffer ffi_%s_rustbuffer_alloc(uint64_t size, RustCallStatus *out_status);
     void ffi_%s_rustbuffer_free(RustBuffer buf, RustCallStatus *out_status);",
    version, namespace, namespace
  ))
  got <- tryCatch(lib[[version]](), zuffi_symbol_error = function(e) NULL)
  if (is.null(got)) {
    zuffi_abort(sprintf(
      "The library has no `%s`: it is not a UniFFI library with namespace `%s`.",
      version, namespace
    ), "contract")
  }
  if (!got %in% readable) {
    zuffi_abort(sprintf(
      "The library reports UniFFI contract version %s, and zuffi reads version %s (UniFFI 0.%s): build the crate with that UniFFI version.",
      format(got), paste(readable, collapse = ", "), paste(readable, collapse = ", 0.")
    ), "contract")
  }
  if (got != contract) {
    zuffi_abort(sprintf(
      "The library reports UniFFI contract version %s, and these bindings are for version %s.",
      format(got), format(contract)
    ), "contract")
  }

  if (length(checksums)) {
    syms <- paste0("uniffi_", namespace, "_checksum_", names(checksums))
    ffi_cdef(lib, paste0("uint16_t ", syms, "(void);", collapse = "\n"))
    bad <- character()
    for (i in seq_along(syms)) {
      have <- tryCatch(lib[[syms[[i]]]](), zuffi_symbol_error = function(e) NULL)
      if (is.null(have)) {
        bad <- c(bad, sprintf("`%s` has no checksum function in the library", names(checksums)[[i]]))
      } else if (have != checksums[[i]]) {
        bad <- c(bad, sprintf(
          "`%s` has checksum %d in the library and %s in the bindings",
          names(checksums)[[i]], as.integer(have), format(checksums[[i]])
        ))
      }
    }
    if (length(bad)) {
      more <- if (length(bad) > 5L) sprintf("\n* and %d more", length(bad) - 5L)
      zuffi_abort(paste0(
        "The library and these bindings come from different builds of the crate:\n",
        paste0("* ", utils_head(bad, 5L), collapse = "\n"), more %||% ""
      ), "contract")
    }
  }

  crate <- new.env(parent = emptyenv())
  crate$lib <- lib
  crate$namespace <- namespace
  crate$types <- new.env(parent = emptyenv())
  crate$nodes <- new.env(parent = emptyenv())
  crate$rt <- list(
    decl_of(lib[[paste0("ffi_", namespace, "_rustbuffer_alloc")]]),
    decl_of(lib[[paste0("ffi_", namespace, "_rustbuffer_free")]]),
    namespace,
    identical(attr(lib, "int64"), "zuint")
  )
  class(crate) <- "zuffi_uniffi_crate"
  crate
}

decl_of <- function(f) {
  d <- if (is.function(f) && !is.primitive(f)) {
    get0(".zuffi_decl", envir = environment(f), inherits = FALSE)
  }
  if (is.null(d)) {
    zuffi_abort("Not a function declared with ffi_cdef().", "declare")
  }
  d
}

check_crate <- function(crate) {
  if (!inherits(crate, "zuffi_uniffi_crate")) {
    zuffi_abort("`crate` must come from uniffi_crate().", "type")
  }
}

new_type <- function(crate, name, value) {
  check_crate(crate)
  if (!is_string(name) || !grepl("^[A-Za-z_][A-Za-z0-9_]*$", name)) {
    zuffi_abort("A UniFFI type name must be an identifier.", "declare")
  }
  if (name %in% c(names(uniffi_kinds), "option", "sequence", "map")) {
    zuffi_abort(sprintf("`%s` is a built-in UniFFI type.", name), "declare")
  }
  if (exists(name, envir = crate$types, inherits = FALSE)) {
    zuffi_abort(sprintf("The UniFFI type `%s` is described twice.", name), "declare")
  }
  assign(name, value, envir = crate$types)
  invisible(crate)
}

type_list <- function(x, what) {
  if (is.null(x)) x <- character()
  if (is.list(x)) x <- unlist(x)
  if (!is.character(x) || anyNA(x) || (length(x) && (is.null(names(x)) ||
    !all(nzchar(names(x))) || anyDuplicated(names(x))))) {
    zuffi_abort(sprintf("%s must be a character vector of types, named by field.", what), "declare")
  }
  x
}

# A record: `fields` names each field's type, in the declaration's order.
uniffi_record <- function(crate, name, fields) {
  new_type(crate, name, list(kind = "record", fields = type_list(fields, "`fields`")))
}

# An enum: `variants` is a character vector for a flat enum, or a list
# named by variant of each variant's fields (character(), or NULL, for
# none) for an enum with data.
uniffi_enum <- function(crate, name, variants) {
  new_type(crate, name, enum_desc(variants, "enum"))
}

# An error: as an enum; `flat = TRUE` for a #[uniffi(flat_error)] enum,
# whose variants carry their message only, and `variants` is then a
# character vector.
uniffi_error <- function(crate, name, variants, flat = FALSE) {
  if (isTRUE(flat)) {
    if (!is.character(variants) || anyNA(variants) || anyDuplicated(variants) || !length(variants)) {
      zuffi_abort("A flat error's `variants` must be a character vector of names.", "declare")
    }
    return(new_type(crate, name, list(kind = "enum", flavour = 2L, variants = variants, fields = list())))
  }
  new_type(crate, name, enum_desc(variants, "error"))
}

enum_desc <- function(variants, what) {
  if (is.character(variants)) {
    if (anyNA(variants) || anyDuplicated(variants) || !length(variants)) {
      zuffi_abort(sprintf("An %s's `variants` must be distinct names.", what), "declare")
    }
    return(list(kind = "enum", flavour = 0L, variants = variants, fields = list()))
  }
  if (!is.list(variants) || !length(variants) || is.null(names(variants)) ||
    !all(nzchar(names(variants))) || anyDuplicated(names(variants))) {
    zuffi_abort(sprintf("An %s's `variants` must be a list named by variant.", what), "declare")
  }
  fields <- lapply(names(variants), function(v) type_list(variants[[v]], sprintf("Variant `%s`", v)))
  if (any(c("variant") %in% unlist(lapply(fields, names)))) {
    zuffi_abort("A variant's field may not be called `variant`, which names the variant.", "declare")
  }
  list(kind = "enum", flavour = 1L, variants = names(variants), fields = fields)
}

# A custom type crosses as its underlying type (design 7.3).
uniffi_custom <- function(crate, name, type) {
  if (!is_string(type)) {
    zuffi_abort("A custom type's `type` must be one type.", "declare")
  }
  new_type(crate, name, list(kind = "custom", type = type))
}

# An object: the scaffolding functions that clone and free its handle.
uniffi_object <- function(crate, name, clone, free) {
  check_crate(crate)
  methods <- new.env(parent = emptyenv())
  new_type(crate, name, list(
    kind = "object", clone = clone, free = free, methods = methods
  ))
}

# The description of `text`, as the C runtime reads it: a list whose first
# element is the kind (see the node slots in src/zuffi_uniffi.c).
type_node <- function(crate, text, active = character()) {
  text <- gsub("\\s+", "", text)
  hit <- crate$nodes[[text]]
  if (!is.null(hit)) {
    return(hit)
  }
  node <- if (text %in% names(uniffi_kinds) && !text %in% c("option", "sequence", "map", "record", "enum", "object")) {
    list(uniffi_kinds[[text]])
  } else if (grepl("^(option|sequence)<.+>$", text)) {
    outer <- sub("<.*$", "", text)
    inner <- sub("^[a-z]+<(.*)>$", "\\1", text)
    if (inner == "borrowed_bytes") {
      zuffi_abort("Borrowed bytes are an argument only, not inside another type.", "declare")
    }
    list(uniffi_kinds[[outer]], type_node(crate, inner, active))
  } else if (grepl("^map<.+>$", text)) {
    args <- split_type_args(sub("^map<(.*)>$", "\\1", text))
    if (length(args) != 2L || args[[1]] != "string") {
      zuffi_abort(sprintf("`%s`: a map's keys must be strings (design 7.3).", text), "declare")
    }
    list(uniffi_kinds[["map"]], type_node(crate, "string", active), type_node(crate, args[[2]], active))
  } else {
    named_node(crate, text, active)
  }
  if (!(text %in% active)) assign(text, node, envir = crate$nodes)
  node
}

split_type_args <- function(x) {
  chars <- strsplit(x, "")[[1]]
  depth <- cumsum(ifelse(chars == "<", 1L, ifelse(chars == ">", -1L, 0L)))
  cuts <- which(chars == "," & depth == 0L)
  starts <- c(1L, cuts + 1L)
  ends <- c(cuts - 1L, length(chars))
  substring(x, starts, ends)
}

named_node <- function(crate, name, active) {
  if (!grepl("^[A-Za-z_][A-Za-z0-9_]*$", name)) {
    zuffi_abort(sprintf("`%s` is not a UniFFI type.", name), "declare")
  }
  desc <- get0(name, envir = crate$types, inherits = FALSE)
  if (is.null(desc)) {
    zuffi_abort(sprintf("`%s` is not a type these bindings describe.", name), "declare")
  }
  if (name %in% active) {
    zuffi_abort(sprintf("`%s` contains itself, and recursive types are not supported.", name), "declare")
  }
  active <- c(active, name)
  ns <- crate$namespace
  switch(desc$kind,
    custom = type_node(crate, desc$type, active),
    record = list(
      uniffi_kinds[["record"]], name, names(desc$fields),
      lapply(unname(desc$fields), function(t) type_node(crate, t, active))
    ),
    enum = list(
      uniffi_kinds[["enum"]], name, desc$variants,
      lapply(desc$fields, function(f) names(f) %||% character()),
      lapply(desc$fields, function(f) lapply(unname(f), function(t) type_node(crate, t, active))),
      desc$flavour
    ),
    object = {
      lib <- crate$lib
      list(
        uniffi_kinds[["object"]], name, c(paste0(ns, "_", name), "uniffi_object"),
        decl_of(lib[[desc$clone]]), decl_of(lib[[desc$free]]), desc$methods, crate$rt
      )
    }
  )
}

# The kind name of a node, for the signature check.
node_kind <- function(node) names(uniffi_kinds)[match(node[[1]], uniffi_kinds)]

# Does the declaration's C signature carry these descriptions? A wrong
# declaration would pass bytes where the library reads a number.
check_signature <- function(crate, decl, symbol, argnodes, retnode, self) {
  sig <- .Call(zuffi_decl_signature, decl)
  if (is.null(sig)) {
    zuffi_abort(sprintf("`%s` is variadic, and no UniFFI function is.", symbol), "declare")
  }
  typenames <- decl[[11]]
  n <- length(argnodes) + self + 1L
  if (length(typenames) != n + 1L) {
    zuffi_abort(sprintf(
      "`%s` is declared with %d arguments, and its description needs %d (with the RustCallStatus *).",
      symbol, length(typenames) - 1L, n
    ), "declare")
  }
  want <- c(
    if (self) "uint64_t",
    vapply(argnodes, want_ctype, ""),
    "RustCallStatus *",
    if (is.null(retnode)) "void" else want_ctype(retnode)
  )
  have <- gsub("^struct ", "", typenames)
  wrong <- which(want != have)
  if (length(wrong)) {
    i <- wrong[[1]]
    what <- if (i == n + 1L) "its result" else sprintf("argument %d", i)
    zuffi_abort(sprintf(
      "`%s` declares %s as C `%s`, and its UniFFI description needs `%s`.",
      symbol, what, typenames[[i]], want[[i]]
    ), "declare")
  }
  invisible(TRUE)
}

want_ctype <- function(node) {
  k <- node_kind(node)
  if (k %in% names(uniffi_ctypes)) uniffi_ctypes[[k]] else "RustBuffer"
}

make_plan <- function(crate, symbol, args, ret, error, name, self = NULL) {
  check_crate(crate)
  if (!is_string(symbol)) {
    zuffi_abort("`symbol` must be one scaffolding function's name.", "declare")
  }
  if (!exists(symbol, envir = crate$lib, inherits = FALSE)) {
    zuffi_abort(sprintf("`%s` is not declared: give its C declaration to ffi_cdef() first.", symbol), "declare")
  }
  decl <- decl_of(crate$lib[[symbol]])
  args <- type_list(args, "`args`")
  argnodes <- lapply(unname(args), function(t) type_node(crate, t))
  retnode <- if (!is.null(ret)) type_node(crate, ret)
  if (!is.null(retnode) && node_kind(retnode) == "borrowed_bytes") {
    zuffi_abort("Borrowed bytes are an argument only.", "declare")
  }
  errnode <- if (!is.null(error)) {
    e <- type_node(crate, error)
    if (node_kind(e) != "enum") {
      zuffi_abort(sprintf("`%s` is not an error type.", error), "declare")
    }
    e
  }
  selfnode <- if (!is.null(self)) type_node(crate, self)
  check_signature(crate, decl, symbol, argnodes, retnode, !is.null(self))
  list(decl, argnodes, retnode, errnode, crate$rt, name, names(args) %||% character(), selfnode)
}

# A function of the crate: an R function with one argument per entry of
# `args`, calling `symbol` through the runtime.
uniffi_fn <- function(crate, symbol, args = character(), ret = NULL, error = NULL,
                      name = sub(".*_fn_(func|constructor)_", "", symbol)) {
  plan <- make_plan(crate, symbol, args, ret, error, name)
  wrapper(plan, names(type_list(args, "`args`")), self = FALSE)
}

# A method of an object: bound into its type, so that `obj$name(...)`
# calls it with `obj` as the object.
uniffi_method <- function(crate, object, name, symbol, args = character(), ret = NULL,
                          error = NULL) {
  desc <- get0(object, envir = crate$types, inherits = FALSE)
  if (is.null(desc) || desc$kind != "object") {
    zuffi_abort(sprintf("`%s` is not an object these bindings describe.", object), "declare")
  }
  plan <- make_plan(crate, symbol, args, ret, error, paste0(object, "$", name), self = object)
  assign(name, wrapper(plan, names(type_list(args, "`args`")), self = TRUE), envir = desc$methods)
  invisible(crate)
}

wrapper <- function(plan, argnames, self) {
  formals <- rep(list(quote(expr = )), length(argnames))
  names(formals) <- argnames
  values <- as.call(c(as.name("list"), lapply(argnames, as.name)))
  body <- call(".Call", as.name("zuffi_uniffi_call"), as.name(".zuffi_plan"), values,
               if (self) as.name(".self"))
  env <- new.env(parent = environment(uniffi_fn), size = 2L)
  env$.zuffi_plan <- plan
  as.function(c(formals, body), envir = env)
}

#' @export
`$.uniffi_object` <- function(x, name) {
  methods <- get(".zuffi_methods", envir = x, inherits = FALSE)
  m <- get0(name, envir = methods, inherits = FALSE)
  if (is.null(m)) {
    type <- .Call(zuffi_uniffi_object_info, x)$type
    zuffi_abort(sprintf("A `%s` has no method `%s`.", type, name), "type")
  }
  env <- new.env(parent = environment(m), size = 1L)
  env$.self <- x
  environment(m) <- env
  m
}

#' @export
format.uniffi_object <- function(x, ...) {
  i <- .Call(zuffi_uniffi_object_info, x)
  sprintf("<%s%s>", class(x)[[1]], if (i$alive) "" else " (freed)")
}

#' @export
print.uniffi_object <- function(x, ...) {
  cat(format(x), "\n", sep = "")
  invisible(x)
}

# A Rust error as an R condition (design §7.2), raised by the C runtime:
# class c("<namespace>_<Error>", "uniffi_error", "zuffi_error"), with the
# variant's name in `variant` and the whole error, as a value, in `value`.
uniffi_signal <- function(namespace, error, value, fun) {
  variant <- if (is.character(value)) value else value$variant
  fields <- if (is.list(value)) value[setdiff(names(value), "variant")] else list()
  detail <- if (!is.null(fields$message) && length(fields) == 1L && is_string(fields$message)) {
    paste0(": ", fields$message)
  } else if (length(fields)) {
    shown <- vapply(names(fields), function(f) {
      v <- fields[[f]]
      paste(f, "=", if (is.atomic(v) && length(v) == 1L) format(v) else "<...>")
    }, "")
    sprintf(" (%s)", paste(shown, collapse = ", "))
  } else {
    ""
  }
  stop(structure(
    class = c(paste0(namespace, "_", error), "uniffi_error", "zuffi_error", "error", "condition"),
    list(
      message = sprintf("`%s()` failed with %s.%s%s", fun, error, variant, detail),
      call = NULL, variant = variant, value = value
    )
  ))
}
