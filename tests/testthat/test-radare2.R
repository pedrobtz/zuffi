# A real library that was never built for R: radare2's libr_core, driven
# through four declarations (vignettes/articles/radare2.Rmd). Runs only
# where radare2 is installed; CI does not install it.

test_that("radare2 opens a binary and answers commands as strings", {
  lib <- r2_lib()
  core <- lib$r_core_new()
  expect_s3_class(core, "zuffi_ptr")
  expect_identical(r2_cmd(lib, core, "?e hello"), "hello\n")

  r2_cmd(lib, core, "e log.level=1")
  bin <- file.path(R.home("bin"), "exec", "R")
  skip_if(!file.exists(bin), "no R binary at R_HOME/bin/exec/R")
  r2_cmd(lib, core, paste0("o \"", bin, "\""))
  info <- r2_cmd(lib, core, "ij")
  expect_match(info, "\"bits\":(32|64)")
  expect_match(info, normalizePath(bin), fixed = TRUE)
})

test_that("each result is freed with free(), and the core with r_core_free()", {
  lib <- r2_lib()
  core <- lib$r_core_new()
  out <- lib$r_core_cmd_str(core, "?e x")
  expect_output(print(out), "(owned)", fixed = TRUE)
  ffi_free(out)
  expect_error(ffi_string(out), class = "zuffi_freed_error")
  # many results, freed one by one, and the core freed by its finaliser
  for (i in seq_len(500)) r2_cmd(lib, core, "?V")
  rm(core)
  invisible(gc())
  expect_identical(r2_cmd(lib, lib$r_core_new(), "?e ok"), "ok\n")
})

test_that("a binary opened with `o` is read-only", {
  lib <- r2_lib()
  core <- lib$r_core_new()
  r2_cmd(lib, core, "e log.level=0")
  bin <- file.path(R.home("bin"), "exec", "R")
  skip_if(!file.exists(bin), "no R binary at R_HOME/bin/exec/R")
  r2_cmd(lib, core, paste0("o \"", bin, "\""))
  before <- r2_cmd(lib, core, "p8 4 @ 0")
  expect_match(r2_cmd(lib, core, "oj"), "\"writable\":false", fixed = TRUE)
  r2_cmd(lib, core, "wx 00000000 @ 0")
  expect_identical(r2_cmd(lib, core, "p8 4 @ 0"), before)
})
