# Type text read in R (R/types.R): parse_type() keeps each text it read
# for the session (#37). The oracle is the uncached reader,
# parse_type_text(), on the same text.

test_that("a kept type text reads as the uncached reader reads it, every time", {
  texts <- c(
    compiler_layout()$name,
    "int", " unsigned   long  int ", "const char *", "char * const *", "double[4]",
    "struct fx_pt [2][3]", "const struct sqlite3 * *", "signed", "_Bool", "void"
  )
  withr::local_seed(37)
  spaced <- vapply(texts, function(t) {
    gsub(" ", strrep(" ", sample(1:3, 1)), paste0(strrep(" ", sample(0:2, 1)), t))
  }, "")
  for (x in c(texts, spaced)) {
    want <- parse_type_text(x)
    expect_identical(parse_type(x), want, info = x)
    expect_identical(parse_type(x), want, info = x)
  }
})

test_that("text that does not read raises every time and is not kept", {
  for (x in c("int (", "int[0]", "foo * bar", "   ")) {
    expect_error(parse_type(x), class = "zuffi_declare_error")
    expect_false(exists(x, envir = parsed_types, inherits = FALSE))
    expect_error(parse_type(x), class = "zuffi_declare_error")
  }
  expect_error(parse_type(""), class = "zuffi_declare_error")
  expect_error(parse_type(NA_character_), class = "zuffi_declare_error")
  expect_error(parse_type(c("int", "int")), class = "zuffi_declare_error")
})

test_that("the kept texts are dropped when 4096 are kept, and reading goes on", {
  rm(list = ls(parsed_types, all.names = TRUE), envir = parsed_types)
  fill <- function(n) for (k in seq_len(n)) parse_type(sprintf("int[%d]", k))
  fill(4095)
  expect_identical(length(parsed_types), 4095L)
  parse_type("int[4096]")
  expect_identical(length(parsed_types), 4096L)
  parse_type("int[4097]")
  expect_identical(length(parsed_types), 1L)
  expect_identical(parse_type("int[4097]"), parse_type_text("int[4097]"))
  expect_identical(parse_type("int[1]"), parse_type_text("int[1]"))
})
