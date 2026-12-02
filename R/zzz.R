# Unloading the namespace unloads the shared object too, so a reinstall in
# the same session loads the new one. From Stage 3 this must first check
# that no owned pointer, callable or callback still needs the DLL (D11).
.onUnload <- function(libpath) {
  library.dynam.unload("zuffi", libpath)
}
