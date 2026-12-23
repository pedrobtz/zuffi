# radare2's libr_core through four declarations: test-radare2.R and
# vignettes/articles/radare2.Rmd. Skips where radare2 is not installed,
# and fails instead where ZUFFI_REQUIRE_RADARE2=1, as tools/ci/platform.sh
# sets on the Linux x86-64 leg, which installs it (#81). `which` finds
# `r2` (a test gives one that finds nothing).

r2_lib <- function(which = Sys.which) {
  skip_if_no_target()
  missing <- function(why) {
    if (identical(Sys.getenv("ZUFFI_REQUIRE_RADARE2"), "1")) {
      stop(structure(
        class = c("zuffi_test_requirement", "error", "condition"),
        list(message = paste0("radare2 is required here (ZUFFI_REQUIRE_RADARE2=1): ", why), call = NULL)
      ))
    }
    skip(why)
  }
  r2 <- which("r2")
  if (!nzchar(r2)) missing("radare2 is not installed")
  libdir <- suppressWarnings(system2(r2, c("-H", "R2_LIBDIR"), stdout = TRUE, stderr = FALSE))
  if (!length(libdir) || !dir.exists(libdir[[1]])) missing("radare2 reports no library directory")
  lib <- ffi_dlopen("r_core", path = libdir[[1]])
  ffi_cdef(lib, "
    typedef struct r_core_t RCore;
    RCore *r_core_new(void);
    void   r_core_free(RCore *core);
    char  *r_core_cmd_str(RCore *core, const char *cmd);
    void   free(void *p);
  ", annotate = list(
    r_core_new     = list(.return = ffi_owned("r_core_free")),
    r_core_cmd_str = list(.return = ffi_owned("free"))
  ))
  lib
}

r2_cmd <- function(lib, core, cmd) {
  out <- lib$r_core_cmd_str(core, cmd)
  if (is.null(out)) {
    return(NULL)
  }
  on.exit(ffi_free(out))
  ffi_string(out)
}
