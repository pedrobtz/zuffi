# R 4.6's regular expressions running out of memory while matching (#49,
# test-regex-oom.R): the warnings TRE and PCRE give, with which R goes on
# with a wrong value.

regex_oom_warnings <- c(
  tre = "Out-of-memory error in regexp matching for element 1",
  pcre = "PCRE error\n\t'no more memory'\n\tfor element 1"
)

# Mocks zuffi's function `name` to give `engine`'s warning before doing what
# it does, so that the warning comes from inside the function that calls it.
local_regex_oom <- function(name, engine = "tre", env = parent.frame()) {
  real <- get(name, envir = asNamespace("zuffi"), inherits = FALSE)
  msg <- regex_oom_warnings[[engine]]
  mock <- function(...) {
    warning(msg, call. = FALSE)
    real(...)
  }
  do.call(local_mocked_bindings, c(stats::setNames(list(mock), name), list(.env = env)))
}
