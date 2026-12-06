# radare2's libr_core through four declarations: test-radare2.R and
# vignettes/articles/radare2.Rmd. Skips where radare2 is not installed.

r2_lib <- function() {
  skip_if_no_target()
  r2 <- Sys.which("r2")
  skip_if(!nzchar(r2), "radare2 is not installed")
  libdir <- suppressWarnings(system2(r2, c("-H", "R2_LIBDIR"), stdout = TRUE, stderr = FALSE))
  skip_if(!length(libdir) || !dir.exists(libdir[[1]]), "radare2 reports no library directory")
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
