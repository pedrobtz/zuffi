# The R suite as CI runs it, against the installed package: run from the
# package root after `R CMD INSTALL .`, as `Rscript tools/ci-run-tests.R`.
# A file, not `Rscript -e`, because a multi-line `-e` dies on Windows before
# it runs anything.
#
# The tests run in the package's namespace, as under R CMD check, so internal
# functions are visible to them.
#
# Shuffled (the definition of done's `devtools::test(shuffle = TRUE)`, on every
# run): the tests in each file run in a random order, so one that leans on
# another's leftovers fails here. The seed is printed; ZUFFI_TEST_SEED replays
# an order.
#
# NOT_CRAN is set to "true" unless it is set already, so the skip_on_cran()
# tests (ffi_include(), the constants, the symbols) run as on CI (#80).
# tools/ci/platform.sh runs this on every platform leg, with R_LIBS naming
# the library it installed into; the counts at the end are its record.
if (!nzchar(Sys.getenv("NOT_CRAN"))) Sys.setenv(NOT_CRAN = "true")
library(testthat)
library(zuffi)
cat("zuffi", format(packageVersion("zuffi")), "from", dirname(find.package("zuffi")),
  "; NOT_CRAN =", Sys.getenv("NOT_CRAN"), "\n")
seed <- suppressWarnings(as.integer(Sys.getenv("ZUFFI_TEST_SEED")))
if (is.na(seed)) {
  seed <- as.integer(Sys.time()) %% 100000L
}
cat("test order seed:", seed, "(ZUFFI_TEST_SEED to replay)\n")
set.seed(seed)
res <- test_dir(
  "tests/testthat",
  package = "zuffi",
  load_package = "installed",
  reporter = "summary",
  stop_on_failure = TRUE,
  shuffle = TRUE
)
df <- as.data.frame(res)
cat(sprintf(
  "tests: %d, expectations: %d, skipped: %d, failed: %d, errors: %d (seed %d)\n",
  nrow(df), sum(df$nb), sum(df$skipped), sum(df$failed), sum(df$error), seed
))
