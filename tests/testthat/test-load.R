test_that("the package loads, registers its routines and unloads its DLL", {
  lib <- installed_lib()
  skip_if(is.null(lib), "zuffi is not installed: run under R CMD check")

  res <- run_child(
    lib,
    c(
      sprintf("library(zuffi, lib.loc = %s)", deparse(lib)),
      "dll <- getLoadedDLLs()[['zuffi']]",
      "cat('loaded:', !is.null(dll), '\\n')",
      "cat('dynamic:', unclass(dll)[['dynamicLookup']], '\\n')",
      "unloadNamespace('zuffi')",
      "cat('namespace:', 'zuffi' %in% loadedNamespaces(), '\\n')",
      "cat('dll:', 'zuffi' %in% names(getLoadedDLLs()), '\\n')"
    )
  )

  expect_identical(res$status, 0L, info = paste(res$output, collapse = "\n"))
  expect_true("loaded: TRUE " %in% res$output)
  expect_true("dynamic: FALSE " %in% res$output)
  expect_true("namespace: FALSE " %in% res$output)
  expect_true("dll: FALSE " %in% res$output)
})

test_that("under R CMD check the load test runs rather than skips", {
  # installed_lib() decides the skip above; a wrong answer would turn a
  # broken load into a skip on every leg.
  skip_if_not(testthat::is_checking(), "not under R CMD check")
  lib <- installed_lib()
  expect_false(is.null(lib))
  expect_true(dir.exists(file.path(lib, "zuffi", "libs")))
})
