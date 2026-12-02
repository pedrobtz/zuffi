# C type names as declarations spell them, mapped to the canonical names of
# the C type table (src/zuffi_call.c). The unexported declaration entry
# takes canonical names; Stage 4's parser produces them.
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
  "__uint128_t" = "unsigned __int128",
  "char const *" = "const char *"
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

# Canonical name of each type in `x`, or an error naming the unknown one.
canonical_type <- function(x, what = "type") {
  if (!is.character(x) || anyNA(x)) {
    zuffi_abort(sprintf("Each %s must be a C type name.", what), "declare")
  }
  y <- gsub("[[:space:]]+", " ", trimws(x))
  y <- gsub(" ?\\* ?", " *", y)
  hit <- y %in% names(type_aliases)
  y[hit] <- type_aliases[y[hit]]
  known <- y %in% c_types()$name
  if (!all(known)) {
    zuffi_abort(sprintf("Unknown C type `%s`.", x[!known][[1]]), "declare")
  }
  y
}
