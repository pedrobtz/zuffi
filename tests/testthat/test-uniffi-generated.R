# The bindings uniffi-bindgen-r generated for the fixture crate
# (bindings/generated/) against the ones written by hand for Stage 5
# (bindings/), whose declarations and checksums came from UniFFI's own
# Swift header: the same functions, with the same declarations, type
# descriptions and checksums, before the generated ones replace them.

# A plan or description with what belongs to one load (environments, the
# libffi call interface) replaced by what it stands for (the C signature).
normalise <- function(x) {
  if (is.environment(x)) {
    "<environment>"
  } else if (is.list(x) && length(x) && is.raw(x[[1]])) {
    list("<declaration>", x[[11]])
  } else if (is.list(x)) {
    lapply(x, normalise)
  } else {
    x
  }
}

plans <- function(env) {
  fns <- Filter(function(n) {
    f <- get(n, envir = env)
    is.function(f) && exists(".zuffi_plan", envir = environment(f), inherits = FALSE)
  }, ls(env, all.names = TRUE))
  lapply(setNames(nm = sort(fns)), function(n) {
    f <- get(n, envir = env)
    list(formals = names(formals(f)), plan = normalise(get(".zuffi_plan", envir = environment(f))))
  })
}

types <- function(crate) {
  t <- mget(sort(ls(crate$types)), envir = crate$types)
  methods <- lapply(Filter(function(d) d$kind == "object", t), function(d) plans(d$methods))
  list(types = normalise(t), methods = methods)
}

load_capturing <- function(file) {
  seen <- NULL
  real <- uniffi_crate
  local_mocked_bindings(uniffi_crate = function(lib, namespace, contract, checksums = integer()) {
    seen <<- list(namespace = namespace, contract = contract, checksums = checksums[order(names(checksums))])
    real(lib, namespace, contract, checksums)
  })
  m <- uniffi_load(fixture_crate_path(), bindings = testthat::test_path("bindings", file))
  list(m = m, crate = seen)
}

test_that("the generated bindings describe what the hand-written ones do", {
  hand <- load_capturing("zuffi_uniffi_fixture.R")
  gen <- load_capturing(file.path("generated", "zuffi_uniffi_fixture.R"))
  expect_identical(gen$crate, hand$crate)
  expect_identical(plans(gen$m), plans(hand$m))
  expect_identical(types(gen$m$.crate), types(hand$m$crate))
  expect_length(plans(gen$m), 60L)
})
