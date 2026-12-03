#' What this build of zuffi has
#'
#' @return A list: `version`, zuffi's version; `libffi`, the vendored
#'   libffi's version; `target`, the libffi target it was built for. Both
#'   are `NA` where libffi has no target, and every call then raises a
#'   `zuffi_target_error` (design §4.8). Later versions add fields.
#' @export
#' @examples
#' zuffi_info()
zuffi_info <- function() {
  native <- .Call(zuffi_native_info)
  list(
    version = unname(getNamespaceVersion("zuffi")),
    libffi = native$libffi,
    target = native$target
  )
}
