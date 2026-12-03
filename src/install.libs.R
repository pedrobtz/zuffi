# Installs zuffi's shared object in libs/, and the test fixture (design §8)
# in fixture/: R CMD check reads every object under libs/ as an R package
# library and asks it to register routines, which a library with no R in
# it has no reason to do. R runs this from src/ with R_PACKAGE_DIR, R_ARCH
# and SHLIB_EXT set.
dest <- file.path(R_PACKAGE_DIR, paste0("libs", R_ARCH))
dir.create(dest, recursive = TRUE, showWarnings = FALSE)
file.copy(paste0("zuffi", SHLIB_EXT), dest, overwrite = TRUE)
if (file.exists("symbols.rds")) {
  file.copy("symbols.rds", dest, overwrite = TRUE)
}
fixture <- file.path(R_PACKAGE_DIR, paste0("fixture", R_ARCH))
dir.create(fixture, recursive = TRUE, showWarnings = FALSE)
file.copy(paste0("zuffi_fixture", SHLIB_EXT), fixture, overwrite = TRUE)
