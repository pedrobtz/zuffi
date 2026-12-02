# The shared object exports nothing but its registration entry, and links
# none of the C library functions CRAN's compiled-code check refuses (design
# §4.8, §11; native-code rule). libffi's own symbols are hidden, so a
# process that also loads the system's libffi keeps the two apart.

test_that("only R_init_zuffi is exported", {
  skip_on_cran()
  skip_if(coverage_instrumented(zuffi_object()), "built with a coverage runtime")
  expect_identical(exported_symbols(zuffi_object()), "R_init_zuffi")
})

test_that("no linked call to abort, exit, the console streams or the system RNG", {
  skip_on_cran()
  skip_on_os("windows") # objdump lists imports by DLL; CI's nm step covers it
  skip_if(coverage_instrumented(zuffi_object()), "built with a coverage runtime")
  banned <- c(
    "abort", "exit", "_exit", "printf", "puts", "putchar", "fputs", "fprintf",
    "vprintf", "vfprintf", "sprintf", "vsprintf", "stdout", "stderr",
    "__stdoutp", "__stderrp", "rand", "srand", "random", "srandom", "assert",
    "__assert_fail", "__assert_rtn"
  )
  found <- intersect(undefined_symbols(zuffi_object()), banned)
  expect_identical(found, character())
})

test_that("libffi's entry points are inside, and hidden", {
  skip_on_cran()
  skip_on_os("windows")
  skip_if(is.na(zuffi_info()$libffi), "built without libffi")
  all <- tool_lines("nm", shQuote(zuffi_object()))
  if (!any(grepl(" [tT] ", all))) skip("the object is stripped")
  # Inside: the entry points are never left for the loader to resolve, from
  # a system libffi or anywhere else.
  expect_false(any(c("ffi_call", "ffi_prep_cif") %in% undefined_symbols(zuffi_object())))
  # Hidden: no libffi symbol is global, and the entry points that survive
  # are local. Link-time optimisation may inline one into its callers, so
  # the count is not fixed.
  expect_false(any(grepl("^[0-9a-fA-F]* *[A-TV-Z] _?ffi_", all)))
  expect_gte(sum(grepl("^[0-9a-fA-F]* *t _?ffi_(call|prep_cif)$", all)), 1L)
  expect_false(any(grepl("^ffi_", exported_symbols(zuffi_object()))))
})
