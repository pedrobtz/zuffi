# uniffi_load() (design §5, §7.2, §7.4): a library and the bindings
# uniffi-bindgen-r wrote for it. The mock scaffolding (namespace `zmock`,
# with hand-written bindings in the generated form) runs on every leg; the
# fixture crate and the generator where tools/ci/platform.sh builds them.

test_that("the bindings beside the library are found, evaluated and returned", {
  skip_if_no_target()
  lib <- mock_crate_dir(zmock_bindings('marker <- "beside"'))
  m <- uniffi_load(lib)
  expect_true(is.environment(m))
  expect_identical(m$marker, "beside")
  expect_identical(m$scalar_i32(-7L), -7L)
  expect_identical(m$scalar_i32(.Machine$integer.max), .Machine$integer.max)
  # the module holds what the bindings define, and the hidden handle and crate
  expect_identical(ls(m), c("marker", "scalar_i32"))
  expect_s3_class(m$.lib, "zuffi_lib")
  expect_s3_class(m$.crate, "zuffi_uniffi_crate")
  expect_identical(normalizePath(attr(m$.lib, "path")), normalizePath(lib))
  # evaluated where zuffi's runtime is visible, and locked
  expect_identical(parent.env(m), asNamespace("zuffi"))
  expect_true(environmentIsLocked(m))
  expect_error(assign("scalar_i32", 1, envir = m))
})

test_that("`$` and `[[` on a module refuse a name it does not bind (#107)", {
  skip_if_no_target()
  m <- uniffi_load(mock_crate_dir(zmock_bindings('marker <- "beside"')))
  expect_identical(m$marker, "beside")
  expect_identical(m[["scalar_i32"]](-7L), -7L)
  expect_s3_class(m$.lib, "zuffi_lib")
  expect_error(m$scalar_i31, class = "zuffi_symbol_error")
  expect_error(m[["scalar_i31"]], class = "zuffi_symbol_error")
  expect_snapshot(m$scalar_i31, error = TRUE)
  expect_null(get0("scalar_i31", envir = m, inherits = FALSE))
})

test_that("the module prints its crate, library, contract and what it holds (#51)", {
  skip_if_no_target()
  lib <- mock_crate_dir(zmock_bindings(zmock_more_bindings()))
  m <- uniffi_load(lib)
  expect_s3_class(m, "uniffi_module")
  path <- attr(m$.lib, "path")
  out <- capture.output(res <- withVisible(print(m)))
  # print() returns the module, invisibly
  expect_identical(res, list(value = m, visible = FALSE))
  # Oracle: what the bindings describe, function by function
  expect_identical(out[[1]], paste0("<uniffi_module zmock> ", path))
  expect_true("  scalar_i32(x)" %in% out)
  expect_true("  take(x)" %in% out)
  expect_true("  pair(p, c)" %in% out)
  expect_true("    constructors: Thing_new(slot)" %in% out)
  expect_true("    methods: slot()" %in% out)
  expect_false(any(grepl("^  Thing_new", out)))
  # a custom type with the type it crosses as
  expect_true("1 custom type: Celsius (f64)" %in% out)
  expect_snapshot(print(m), transform = function(x) {
    gsub(path, "<path>", x, fixed = TRUE)
  })
  ffi_close(m$.lib)
  expect_identical(
    capture.output(print(m))[[1]],
    paste0("<uniffi_module zmock> ", path, " (closed)")
  )
})

test_that("a function that returns () returns NULL invisibly (#51)", {
  skip_if_no_target()
  m <- uniffi_load(mock_crate_dir(zmock_bindings(zmock_more_bindings())))
  res <- withVisible(m$take(list(x = 1, y = 2)))
  expect_identical(res, list(value = NULL, visible = FALSE))
  # a function with a result stays visible
  expect_true(withVisible(m$scalar_i32(1L))$visible)
})

test_that("bindings are found beside a library whose path has spaces and non-ASCII", {
  skip_if_no_target()
  skip_if_not(l10n_info()[["UTF-8"]] || .Platform$OS.type == "windows", "a locale that can name the file")
  dir <- file.path(withr::local_tempdir(), "d\u00e9j\u00e0 vu.x")
  dir.create(dir)
  lib <- fixture_copy(dir, "zmock")
  writeLines(zmock_bindings('marker <- "accents"'), file.path(dir, "zmock.R"))
  m <- uniffi_load(lib)
  expect_identical(m$marker, "accents")
  expect_identical(m$scalar_i32(1L), 1L)
})

test_that("`bindings` names another file, which wins over the one beside", {
  skip_if_no_target()
  lib <- mock_crate_dir(zmock_bindings('marker <- "beside"'))
  other <- withr::local_tempfile(fileext = ".R")
  writeLines(zmock_bindings('marker <- "given"'), other)
  m <- uniffi_load(lib, bindings = other)
  expect_identical(m$marker, "given")
  expect_identical(m$scalar_i32(3L), 3L)
})

test_that("a missing bindings file is a load error naming the path expected", {
  lib <- mock_crate_dir()
  h <- ffi_dlopen(lib)
  want <- file.path(dirname(attr(h, "path")), "zmock.R")
  ffi_close(h)
  e <- expect_error(uniffi_load(lib), class = "zuffi_load_error")
  expect_match(conditionMessage(e), want, fixed = TRUE)
  expect_match(conditionMessage(e), "uniffi-bindgen-r", fixed = TRUE)
  gone <- file.path(withr::local_tempdir(), "nope.R")
  e <- expect_error(uniffi_load(lib, bindings = gone), class = "zuffi_load_error")
  expect_match(conditionMessage(e), gone, fixed = TRUE)
  # a directory is not a bindings file
  e <- expect_error(uniffi_load(lib, bindings = dirname(gone)), class = "zuffi_load_error")
})

test_that("bindings that fail to load raise their error, and leave no module", {
  skip_if_no_target()
  lib <- mock_crate_dir(zmock_bindings())
  bad <- withr::local_tempfile(fileext = ".R")
  writeLines(sub("func_take = 4242L", "func_take = 4243L", zmock_bindings()), bad)
  e <- expect_error(uniffi_load(lib, bindings = bad), class = "zuffi_contract_error")
  expect_match(conditionMessage(e), "`func_take` has checksum 4242 in the library and 4243", fixed = TRUE)
  writeLines("stop('broken bindings')", bad)
  expect_error(uniffi_load(lib, bindings = bad), "broken bindings")
  writeLines("x <- (", bad)
  expect_error(uniffi_load(lib, bindings = bad))
})

test_that("a failed uniffi_load() gives back the library it opened, whatever `unload` says (#30, #54)", {
  skip_if_no_target()
  skip_if_loader_never_unloads()
  # Oracle: the system loader's own view of the copy, which nothing else
  # in the process opened (lib_mapped(), a no-load open in C).
  lib <- mock_crate_dir(zmock_bindings())
  expect_false(lib_mapped(lib))
  # the control: the oracle sees a load, and a close that unloads
  m <- uniffi_load(lib, unload = TRUE)
  expect_true(lib_mapped(lib))
  ffi_close(m$.lib)
  expect_false(lib_mapped(lib))

  bad <- withr::local_tempfile(fileext = ".R")
  for (unload in c(FALSE, TRUE)) {
    writeLines(sub("func_take = 4242L", "func_take = 4243L", zmock_bindings()), bad)
    expect_error(uniffi_load(lib, bindings = bad, unload = unload), class = "zuffi_contract_error")
    expect_false(lib_mapped(lib))
    writeLines("stop('broken bindings')", bad)
    expect_error(uniffi_load(lib, bindings = bad, unload = unload), "broken bindings")
    expect_false(lib_mapped(lib))
    expect_error(
      uniffi_load(lib, bindings = file.path(dirname(bad), "nope.R"), unload = unload),
      class = "zuffi_load_error"
    )
    expect_false(lib_mapped(lib))
    # bindings that made an object before failing: the object goes with
    # the module, so it does not hold the library
    writeLines(zmock_bindings(
      "ffi_cdef(.lib, '
        uint64_t uniffi_zmock_fn_constructor_thing_new(int32_t slot, RustCallStatus *out_status);
        uint64_t uniffi_zmock_fn_clone_thing(uint64_t handle, RustCallStatus *out_status);
        void uniffi_zmock_fn_free_thing(uint64_t handle, RustCallStatus *out_status);
      ')",
      "uniffi_object(.crate, 'Thing', clone = 'uniffi_zmock_fn_clone_thing', free = 'uniffi_zmock_fn_free_thing')",
      "made <- uniffi_fn(.crate, 'uniffi_zmock_fn_constructor_thing_new', c(slot = 'i32'), 'Thing', name = 'Thing_new')(3L)",
      "stop('after making an object')"
    ), bad)
    expect_error(uniffi_load(lib, bindings = bad, unload = unload), "after making an object")
    expect_false(lib_mapped(lib))
  }
})

test_that("uniffi_load() keeps its library loaded after ffi_close(), and checks it again on reload (#54)", {
  skip_if_no_target()
  lib <- mock_crate_dir(zmock_bindings())
  m <- uniffi_load(lib)
  expect_false(attr(m$.lib, "unload"))
  expect_output(print(m$.lib), "unload: FALSE", fixed = TRUE)
  ffi_close(m$.lib)
  expect_error(m$scalar_i32(1L), class = "zuffi_closed_error")
  # Oracle: the system loader's view
  expect_true(lib_mapped(lib))
  # the unchanged library loads again, and works
  again <- uniffi_load(lib)
  expect_identical(again$scalar_i32(4L), 4L)
  # its contract and checksums are checked again: other bindings refuse it
  bad <- withr::local_tempfile(fileext = ".R")
  writeLines(sub("func_take = 4242L", "func_take = 4243L", zmock_bindings()), bad)
  expect_error(uniffi_load(lib, bindings = bad), class = "zuffi_contract_error")
  # `unload` reaches the handle
  m <- uniffi_load(lib, unload = TRUE)
  expect_true(attr(m$.lib, "unload"))
  ffi_close(m$.lib)
})

test_that("uniffi_load() refuses a kept library whose file was replaced (#54)", {
  skip_if_no_target()
  lib <- mock_crate_dir(zmock_bindings())
  ffi_close(uniffi_load(lib)$.lib)
  expect_true(file.rename(lib, paste0(lib, ".old")))
  expect_true(file.copy(fixture_path(), lib))
  expect_error(uniffi_load(lib), class = "zuffi_load_error")
})

test_that("uniffi_load() refuses arguments of the wrong type before opening anything", {
  for (path in list(1, NA_character_, c("a", "b"), character(), "", NULL)) {
    expect_error(uniffi_load(path), class = "zuffi_type_error")
  }
  for (b in list(1, NA_character_, c("a", "b"), "", TRUE)) {
    expect_error(uniffi_load("/no/such/lib.so", bindings = b), class = "zuffi_type_error")
  }
  expect_error(uniffi_load("/no/such/lib.so", int64 = "integer"), class = "zuffi_type_error")
  for (unload in list(NA, "yes", c(TRUE, FALSE), logical(), 1, NULL)) {
    expect_error(uniffi_load("/no/such/lib.so", unload = unload), class = "zuffi_type_error")
  }
  # a library that is not there is ffi_dlopen()'s load error
  expect_error(uniffi_load(file.path(withr::local_tempdir(), "libnone.so")), class = "zuffi_load_error")
})

test_that("the default file is the crate's name, from the library's file name", {
  beside <- function(p) uniffi_bindings_beside(p)
  expect_identical(beside("/x/libfoo.so"), "/x/foo.R")
  expect_identical(beside("/x/libfoo.so.1"), "/x/foo.R")
  expect_identical(beside("/x/libfoo.so.1.2"), "/x/foo.R")
  expect_identical(beside("/x/libfoo.dylib"), "/x/foo.R")
  expect_identical(beside("/x/liblibrary.dylib"), "/x/library.R")
  # Windows: a cdylib has no `lib` prefix, so none is taken off
  expect_identical(beside("C:/x/foo.dll"), "C:/x/foo.R")
  expect_identical(beside("C:/x/library.dll"), "C:/x/library.R")
  expect_identical(beside("C:/x/libfoo.dll"), "C:/x/libfoo.R")
  expect_identical(beside("/x/my_crate.so"), "/x/my_crate.R")
  expect_identical(beside("/x/y.z/libfoo.so"), "/x/y.z/foo.R")
})

# The fixture crate (tools/uniffi-fixture) and its generated bindings.

test_that("the fixture crate loads with its generated bindings beside it", {
  skip_if_no_target()
  path <- fixture_crate_path()
  dir <- withr::local_tempdir()
  file.copy(path, dir)
  file.copy(testthat::test_path("bindings", "zuffi_uniffi_fixture.R"), dir)
  m <- uniffi_load(file.path(dir, basename(path)))
  expect_identical(m$echo_i8(-128L), -128L)
  expect_identical(m$Counter_new(3)$get(), 3)
  expect_identical(m$scalars_text(1L, 2L, 3L, 4L, 5L, 6, 7, 8, 0, 0, TRUE),
    "1 2 3 4 5 6 7 8 00000000 0000000000000000 true")
})

test_that("the fixture crate's module prints every function, object and type its bindings describe (#51)", {
  m <- fixture_crate()
  out <- capture.output(print(m))
  # Oracle: the generated bindings' own text, read line by line
  want <- bindings_outline(testthat::test_path(
    "bindings",
    "zuffi_uniffi_fixture.R"
  ))
  expect_identical(out[[2]], "contract: 33")
  expect_identical(out[[3]], "int64: double")
  first <- which(startsWith(out, "  "))[[1]]
  listed <- out[first - 1L + seq_along(want$functions)]
  expect_identical(
    out[[first - 1L]],
    sprintf("%d functions:", length(want$functions))
  )
  expect_setequal(listed, paste0("  ", want$functions))
  for (o in names(want$objects)) {
    at <- match(paste0("  ", o), out)
    expect_false(is.na(at), info = o)
    expect_setequal(
      strsplit(
        sub("^    constructors: ", "", out[[at + 1L]]),
        ", ",
        fixed = TRUE
      )[[1]],
      want$objects[[o]]$constructors
    )
    expect_setequal(
      strsplit(sub("^    methods: ", "", out[[at + 2L]]), ", ", fixed = TRUE)[[
        1
      ]],
      want$objects[[o]]$methods
    )
  }
  for (k in c("record", "enum", "error")) {
    line <- out[startsWith(out, sprintf("%d %s", length(want[[k]]), k))]
    expect_length(line, 1L)
    expect_setequal(
      strsplit(sub("^[^:]*: ", "", line), ", ", fixed = TRUE)[[1]],
      want[[k]]
    )
  }
  # custom types, each with the type it crosses as
  expect_gt(length(want$custom), 0L)
  line <- out[startsWith(out, sprintf("%d custom type", length(want$custom)))]
  expect_length(line, 1L)
  expect_setequal(
    strsplit(sub("^[^:]*: ", "", line), ", ", fixed = TRUE)[[1]],
    want$custom
  )
})

test_that("bindings from one build refuse a library from another, naming the function", {
  skip_if_no_target()
  path <- fixture_crate_path("ZUFFI_UNIFFI_FIXTURE_ALTERED")
  bindings <- testthat::test_path("bindings", "zuffi_uniffi_fixture.R")
  e <- expect_error(uniffi_load(path, bindings = bindings), class = "zuffi_contract_error")
  expect_match(conditionMessage(e), "`func_echo_i32` has checksum", fixed = TRUE)
  expect_no_match(conditionMessage(e), "func_echo_i16", fixed = TRUE)
})

test_that("the checked-in bindings are what uniffi-bindgen-r generates for the crate", {
  bindgen <- Sys.getenv("ZUFFI_UNIFFI_BINDGEN")
  if (!nzchar(bindgen)) {
    if (identical(Sys.getenv("ZUFFI_REQUIRE_UNIFFI_FIXTURE"), "1")) {
      stop("ZUFFI_UNIFFI_BINDGEN is not set, and this leg installs uniffi-bindgen-r")
    }
    skip("ZUFFI_UNIFFI_BINDGEN is not set: tools/ci/platform.sh installs uniffi-bindgen-r")
  }
  path <- fixture_crate_path()
  out <- withr::local_tempdir()
  status <- system2(bindgen, c("--out-dir", shQuote(out), shQuote(path)), stdout = TRUE, stderr = TRUE)
  expect_null(attr(status, "status"))
  generated <- file.path(out, "zuffi_uniffi_fixture.R")
  expect_true(file.exists(generated))
  # line by line: git may check the file out with CRLF on Windows
  expect_identical(
    readLines(generated),
    readLines(testthat::test_path("bindings", "zuffi_uniffi_fixture.R"))
  )
})
