# Every error zuffi raises has class c("zuffi_<kind>_error", "zuffi_error",
# "error", "condition") (design §3). The kinds so far:
#
#   type         a value of the wrong R type, length, or NA
#   range        a value outside the C type's range, or a result R cannot
#                hold exactly (D5)
#   encoding     a string that is not valid UTF-8
#   declare      a malformed declaration, such as an unknown type name
#   unsupported  a function that uses a type zuffi cannot pass here (D12)
#   symbol       a function the library does not export
#   variadic     a variadic argument with no type, or one C promotes
#   load         a library that cannot be found or opened, or one still
#                loaded whose file has changed since (D16)
#   closed       a library that ffi_close() closed
#   busy         ffi_close() while owned pointers need the library (D11)
#   freed        a pointer freed through zuffi, or one derived from it
#   bounds       a read or write past the size a pointer is known to have
#   target       zuffi was built without libffi (design §4.8)
#   contract     a UniFFI library whose contract version or checksums are
#                not the bindings' (D9)
#   wire         bytes from a UniFFI library that do not follow its format
#   panic        a Rust panic, or a scaffolding helper that failed
#   closure      a callback the system refused executable memory for
#   thread       a callback called from a thread other than R's main one,
#                reported by the next call (D6)
#   callback     a callback that could not run R code where it was called
#   preprocess   ffi_include() found no preprocessor, or the preprocessor
#                failed (a header it could not find, an #error)
#   memory       one of R's regular expressions ran out of memory while
#                reading text (regex_oom_guard())
#
# A Rust error a UniFFI function returns has class c("<namespace>_<Error>",
# "uniffi_error", "zuffi_error", "error", "condition") (uniffi_signal()).
zuffi_abort <- function(message, kind, call = NULL) {
  stop(structure(
    class = c(paste0("zuffi_", kind, "_error"), "zuffi_error", "error", "condition"),
    list(message = message, call = call)
  ))
}

# Called from C (src/zuffi_info.c).
zuffi_abort_c <- function(message, kind) {
  zuffi_abort(message, kind)
}

# `expr`, with R's warning that a regular expression ran out of memory
# while matching raised as a zuffi_memory_error (#49). R 4.6 and older only
# warn there ("Out-of-memory error in regexp matching for element N" from
# TRE, "PCRE error ..." from PCRE, so trimws() too) and go on with a wrong
# value: grepl() FALSE, sub() its input, gsub() half substituted. R 4.7
# raises an error instead (R's PR#19355), and this can go once zuffi
# requires it.
#
# It is installed around whole functions that read text, so it also covers
# the regular expressions base R runs inside them (numeric_version(),
# trimws()), and the error leaves before the function caches anything.
# Never on the call path. startsWith(), not a regular expression, so that
# the handler cannot fail the same way. Any other warning passes.
regex_oom_guard <- function(expr) {
  withCallingHandlers(expr, warning = function(w) {
    msg <- conditionMessage(w)
    if (startsWith(msg, "Out-of-memory error in regexp") || startsWith(msg, "PCRE error")) {
      zuffi_abort(paste0("Out of memory in R regular expression matching: ", msg), "memory")
    }
  })
}

# Whether zuint can be used: loaded already, or loadable. requireNamespace()
# reads version numbers with regular expressions (#49), hence the guard.
zuint_available <- function() {
  isNamespaceLoaded("zuint") || regex_oom_guard(requireNamespace("zuint", quietly = TRUE))
}

# zuint::zu_from_storage(), for every value C makes a zuint of
# (make_zuint() in src/zuffi_call.c: results, pointer reads, struct
# members, out buffers, UniFFI lifts): a zuffi_unsupported_error where
# zuint is not installed, not a packageNotFoundError (#74).
zuint_from_storage <- function(payload, type) {
  if (!zuint_available()) {
    zuffi_abort(sprintf("A C value arrives as a zuint `%s`, and the zuint package is not installed.", type), "unsupported")
  }
  getExportedValue("zuint", "zu_from_storage")(payload, type)
}
