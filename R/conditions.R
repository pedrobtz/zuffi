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
#   load         a library that cannot be found or opened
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
