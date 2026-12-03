# Rscript tools/ci/dg-output.R <test.c> <output>: match a libffi test
# program's output against its `{ dg-output "..." }` patterns, as DejaGnu's
# dg-test does: the strings are concatenated in order, Tcl's backslash
# substitution is applied, and the result is a regular expression that must
# match somewhere in the output. A program with no dg-output passes.
args <- commandArgs(trailingOnly = TRUE)
src <- readLines(args[[1]], warn = FALSE)
m <- regmatches(src, regexpr('\\{ *dg-output +"(([^"\\\\]|\\\\.)*)"', src, perl = TRUE))
if (!length(m)) {
  quit(status = 0)
}
pattern <- paste(sub('^\\{ *dg-output +"(.*)"$', "\\1", m, perl = TRUE), collapse = "")
# Tcl's backslash substitution inside double quotes: \n, \t and \r are
# control characters, and a backslash before any other character is dropped
# (so "\\(" reaches the regular expression as "\(").
tcl <- function(s) {
  out <- character()
  chars <- strsplit(s, "")[[1]]
  i <- 1
  while (i <= length(chars)) {
    ch <- chars[[i]]
    if (ch == "\\" && i < length(chars)) {
      nx <- chars[[i + 1]]
      rep <- switch(nx, n = "\n", t = "\t", r = "\r", nx)
      out <- c(out, rep)
      i <- i + 2
    } else {
      out <- c(out, ch)
      i <- i + 1
    }
  }
  paste(out, collapse = "")
}
re <- tcl(pattern)
output <- paste(readLines(args[[2]], warn = FALSE), collapse = "\n")
output <- gsub("\r", "", output, fixed = TRUE)
if (!grepl(re, output, perl = TRUE)) {
  cat("dg-output pattern did not match.\npattern: ", re, "\noutput:\n", output, "\n", sep = "")
  quit(status = 1)
}
