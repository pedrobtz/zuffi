#' What this build of zuffi has
#'
#' @return A list: `version`, zuffi's version; `libffi`, the vendored
#'   libffi's version; `target`, the libffi target it was built for. Both
#'   are `NA` where libffi has no target, and every call then raises a
#'   `zuffi_target_error` (design §4.8); `uniffi`, the UniFFI contract
#'   versions the runtime reads (33, UniFFI 0.33; design D9); `closures`,
#'   whether this process can make callbacks now ([ffi_callback()]), which
#'   needs executable memory the system may refuse (design §4.9);
#'   `preprocessors`, the preprocessors [ffi_include()] can use here, a
#'   named character vector (`cc`: the C compiler's command), empty when
#'   there is none. Later versions add fields.
#' @export
#' @examples
#' zuffi_info()
zuffi_info <- function() {
  native <- .Call(zuffi_native_info)
  list(
    version = unname(getNamespaceVersion("zuffi")),
    libffi = native$libffi,
    target = native$target,
    uniffi = uniffi_contracts(),
    closures = .Call(zuffi_closures_ok),
    preprocessors = preprocessors_found()
  )
}
