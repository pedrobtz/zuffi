# What the bodies of generated functions call, under the dotted names
# R/declare.R's `body_aliases` gives them (#78).
.onLoad <- function(libname, pkgname) {
  ns <- topenv()
  for (nm in names(body_aliases)) {
    assign(nm, get(body_aliases[[nm]], envir = ns), envir = ns)
  }
}

# Unloading the namespace unloads the shared object too, so a reinstall in
# the same session loads the new one: unless an owned pointer is still
# alive, whose finaliser is code in the shared object. Then the object
# stays loaded, and the finaliser can still run (design §4.7, D11; zumir's
# D31). Libraries are never unloaded here: only ffi_close() of a handle
# opened with `unload = TRUE` does that (D16).
.onUnload <- function(libpath) {
  if (.Call(zuffi_live_finalisers) == 0L) {
    library.dynam.unload("zuffi", libpath)
  }
}
