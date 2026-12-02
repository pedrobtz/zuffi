# The shared object exports nothing but its registration entry, and links
# none of the C library functions CRAN's compiled-code check refuses (design
# §4.8, §11; native-code rule). libffi's own symbols are hidden, so a
# process that also loads the system's libffi keeps the two apart.

test_that("only R_init_zuffi is exported", {
  skip_on_cran()
  expect_identical(exported_symbols(zuffi_object()), "R_init_zuffi")
})

test_that("no linked call to abort, exit, the console streams or the system RNG", {
  skip_on_cran()
  skip_on_os("windows") # objdump lists imports by DLL; CI's nm step covers it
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
  local <- grepl("^[0-9a-fA-F]* *t _?ffi_(call|prep_cif)$", all)
  if (!any(grepl(" [tT] ", all))) skip("the object is stripped")
  expect_identical(sum(local), 2L)
  expect_false(any(grepl("^ffi_", exported_symbols(zuffi_object()))))
})
