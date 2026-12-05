# On R 4.6 and older a regular expression that runs out of memory while
# matching only warns, and R goes on with a wrong value (#49).
# regex_oom_guard() raises that warning as a zuffi_memory_error around each
# function that reads text. Each entry point is checked with the warning
# given from inside it (helper-oom.R), as a failed allocation gives it.

test_that("regex_oom_guard() raises TRE's and PCRE's out-of-memory warnings", {
  for (msg in regex_oom_warnings) {
    expect_error(regex_oom_guard(warning(msg, call. = FALSE)), class = "zuffi_memory_error")
    wrong <- function() {
      warning(msg)
      "a wrong value"
    }
    expect_error(regex_oom_guard(wrong()), class = "zuffi_memory_error")
  }
})

test_that("the error says the memory ran out, as alloc-failure.yaml expects", {
  expect_snapshot(error = TRUE, {
    regex_oom_guard(warning(regex_oom_warnings[["tre"]], call. = FALSE))
  })
})

test_that("regex_oom_guard() passes other warnings and returns the value", {
  expect_identical(regex_oom_guard(1:3), 1:3)
  other <- structure(
    class = c("zuffi_test_warning", "warning", "condition"),
    list(message = "another warning", call = NULL)
  )
  expect_warning(out <- regex_oom_guard({
    warning(other)
    "value"
  }), class = "zuffi_test_warning")
  expect_identical(out, "value")
  # TRE out of memory while compiling a pattern: R raises an error itself
  expect_warning(regex_oom_guard(warning("TRE pattern compilation error 'Out of memory'")))
})

test_that("parse_type_text() raises it", {
  local_regex_oom("is_string")
  expect_error(parse_type_text("int[3]"), class = "zuffi_memory_error")
})

test_that("parse_type() keeps no text whose reading ran out of memory", {
  x <- "unsigned long[49]"
  if (exists(x, envir = parsed_types, inherits = FALSE)) rm(list = x, envir = parsed_types)
  local_regex_oom("is_string")
  # parse_type() calls is_string() once before parse_type_text() does; that
  # warning is the mock's own, outside any regular expression
  expect_error(suppressWarnings(parse_type(x)), class = "zuffi_memory_error")
  expect_false(exists(x, envir = parsed_types, inherits = FALSE))
})

test_that("member_path() raises it", {
  info <- type_info(NULL, "int[3]")
  local_regex_oom("%||%", "pcre")
  expect_error(member_path(info, "[1]"), class = "zuffi_memory_error")
})

test_that("user_type() raises it", {
  local_regex_oom("is_string", "pcre")
  expect_error(user_type(NULL, "int"), class = "zuffi_memory_error")
})

test_that("ffi_declare() raises it (requireNamespace() reads versions with one)", {
  local_regex_oom("lib_handle")
  expect_error(ffi_declare(NULL, "f", "int"), class = "zuffi_memory_error")
})

test_that("ffi_callback() raises it (requireNamespace() reads versions with one)", {
  local_regex_oom("callback_name", "pcre")
  expect_error(ffi_callback(function(x) x, "int (*)(int)"), class = "zuffi_memory_error")
})

test_that("ffi_dlopen() raises it", {
  local_regex_oom("is_string")
  expect_error(ffi_dlopen("zuffi-no-such-library"), class = "zuffi_memory_error")
})

test_that("lookup_plan() raises it", {
  fs <- fake_fs("/lib/libzstd.so.1")
  list_oom <- function(d) {
    warning(regex_oom_warnings[["tre"]], call. = FALSE)
    fs$list(d)
  }
  expect_error(
    lookup_plan("zstd", NULL, NULL, "linux", dirs = "/lib", exists = fs$exists, list = list_oom),
    class = "zuffi_memory_error"
  )
})

test_that("ld_so_conf() raises it", {
  dir <- withr::local_tempdir()
  writeLines(c("/opt/one", "include conf.d/*.conf"), file.path(dir, "ld.so.conf"))
  dir.create(file.path(dir, "conf.d"))
  writeLines("/opt/two", file.path(dir, "conf.d", "a.conf"))
  withr::local_dir(dir)
  read <- ld_so_conf
  # the include line's file is read by a mock that warns first
  local_regex_oom("ld_so_conf", "pcre")
  expect_error(read(file.path(dir, "ld.so.conf")), class = "zuffi_memory_error")
})

test_that("ffi_include() raises it", {
  local_regex_oom("is_string")
  expect_error(ffi_include("zuffi-no-such-header.h", NULL), class = "zuffi_memory_error")
})

test_that("cc_found() raises it", {
  which_oom <- function(x) {
    warning(regex_oom_warnings[["pcre"]], call. = FALSE)
    c(cc = "/usr/bin/cc")
  }
  expect_error(cc_found("cc -O2", which = which_oom), class = "zuffi_memory_error")
})

test_that("uniffi_crate() raises it", {
  local_regex_oom("lib_handle")
  expect_error(uniffi_crate(NULL, "zmock", 33L), class = "zuffi_memory_error")
})

test_that("the UniFFI type descriptions raise it (new_type())", {
  local_regex_oom("check_crate", "pcre")
  expect_error(uniffi_record(NULL, "Point", c(x = "f64")), class = "zuffi_memory_error")
})

test_that("uniffi_fn() raises it (make_plan(), as for uniffi_method())", {
  local_regex_oom("check_crate")
  expect_error(uniffi_fn(NULL, "uniffi_zmock_fn_func_f"), class = "zuffi_memory_error")
})

test_that("uniffi_load() raises it", {
  # past ffi_dlopen(), which has a guard of its own, to the bindings' path
  local_mocked_bindings(ffi_dlopen = function(...) structure(new.env(), path = "/x/libzmock.so"))
  local_regex_oom("uniffi_bindings_beside", "pcre")
  expect_error(uniffi_load("libzmock.so"), class = "zuffi_memory_error")
})
