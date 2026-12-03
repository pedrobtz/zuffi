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
