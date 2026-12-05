# Opening libraries by name and path (design §4.7), looking up symbols,
# and closing.

test_that("Linux: lib<stem>.so first, then the highest versioned soname", {
  fs <- fake_fs(c(
    "/opt/a/libzstd.so.1", "/usr/lib/libzstd.so", "/usr/lib/libzstd.so.1.5.2",
    "/usr/lib/libzstd.so.1", "/lib/libzstd.so.2", "/lib/libzstd.so.10",
    "/lib/libzstdx.so.9", "/lib/libzst.so.9"
  ))
  plan <- lookup_plan("zstd", NULL, "/opt/a", "linux",
    dirs = c("/usr/lib", "/lib"), exists = fs$exists, list = fs$list)
  expect_identical(plan$candidate, c(
    "/usr/lib/libzstd.so", "/lib/libzstd.so.10", "/lib/libzstd.so.2",
    "/usr/lib/libzstd.so.1.5.2", "/opt/a/libzstd.so.1", "/usr/lib/libzstd.so.1"
  ))
  expect_true(all(plan$as_path))
  # a pinned version is that file only, in search order
  plan <- lookup_plan("zstd", "1", "/opt/a", "linux",
    dirs = c("/usr/lib", "/lib"), exists = fs$exists, list = fs$list)
  expect_identical(plan$candidate, c("/opt/a/libzstd.so.1", "/usr/lib/libzstd.so.1"))
  # a name with an extension is a file name, searched for as given
  plan <- lookup_plan("libzstd.so.2", NULL, NULL, "linux",
    dirs = c("/usr/lib", "/lib"), exists = fs$exists, list = fs$list)
  expect_identical(plan$candidate, "/lib/libzstd.so.2")
  # nothing found: an empty plan, never a bare name the loader would search
  plan <- lookup_plan("nope", NULL, NULL, "linux",
    dirs = c("/usr/lib", "/lib"), exists = fs$exists, list = fs$list)
  expect_identical(nrow(plan), 0L)
  # a stem's regular-expression characters are literal
  fs <- fake_fs(c("/lib/libstdc++.so.6", "/lib/libstdcc.so.7", "/lib/libz.b.so.1", "/lib/libzxb.so.2"))
  plan <- lookup_plan("stdc++", NULL, NULL, "linux", dirs = "/lib", exists = fs$exists, list = fs$list)
  expect_identical(plan$candidate, "/lib/libstdc++.so.6")
  plan <- lookup_plan("z.b", NULL, NULL, "linux", dirs = "/lib", exists = fs$exists, list = fs$list)
  expect_identical(plan$candidate, "/lib/libz.b.so.1")
})

test_that("macOS: lib<stem>.dylib and lib<stem>.<version>.dylib in every directory", {
  plan <- lookup_plan("zstd", NULL, "/opt/a", "macos", dirs = c("/usr/local/lib", "/usr/lib"))
  expect_identical(plan$candidate, c(
    "/opt/a/libzstd.dylib", "/usr/local/lib/libzstd.dylib", "/usr/lib/libzstd.dylib"
  ))
  plan <- lookup_plan("zstd", "1", NULL, "macos", dirs = "/usr/lib")
  expect_identical(plan$candidate, "/usr/lib/libzstd.1.dylib")
})

test_that("Windows: <stem>.dll, then lib<stem>.dll, in `path` and then the system's", {
  fs <- fake_fs(c("C:/x/zstd.dll", "C:/x/libzstd.dll", "C:/y/libzstd.dll"))
  plan <- lookup_plan("zstd", NULL, c("C:/x", "C:/y"), "windows",
    dirs = character(), exists = fs$exists, list = fs$list)
  expect_identical(plan$candidate, c(
    "C:/x/zstd.dll", "zstd.dll", "C:/x/libzstd.dll", "C:/y/libzstd.dll", "libzstd.dll"
  ))
  expect_identical(plan$as_path, c(TRUE, FALSE, TRUE, TRUE, FALSE))
  plan <- lookup_plan("zstd", "1", NULL, "windows",
    dirs = character(), exists = fs$exists, list = fs$list)
  expect_identical(plan$candidate, c("zstd-1.dll", "libzstd-1.dll"))
  expect_false(any(plan$as_path))
})

test_that("a name with a path separator is opened as that path", {
  plan <- lookup_plan("/opt/a/libq.so", NULL, NULL, "linux", dirs = "/usr/lib")
  expect_identical(plan$candidate, "/opt/a/libq.so")
  plan <- lookup_plan("C:\\a\\libq.dll", NULL, NULL, "windows", dirs = character())
  expect_identical(plan$candidate, "C:/a/libq.dll")
  # a relative one is made absolute against the working directory
  dir <- withr::local_tempdir()
  file.create(file.path(dir, "libq.so"))
  withr::local_dir(dir)
  plan <- lookup_plan(file.path(".", "libq.so"), NULL, NULL, os_name(), dirs = character())
  expect_identical(plan$candidate, normalizePath(file.path(dir, "libq.so"), winslash = "/"))
})

test_that("the loader's directories are absolute: the working directory is never one", {
  withr::local_envvar(
    LD_LIBRARY_PATH = ".:/opt/ld::lib", DYLD_LIBRARY_PATH = "rel:/opt/dy",
    DYLD_FALLBACK_LIBRARY_PATH = ""
  )
  for (os in c("linux", "macos")) {
    d <- loader_dirs(os)
    expect_true(all(startsWith(d, "/")), info = os)
  }
  expect_identical(loader_dirs("macos"), c("/opt/dy", "/usr/local/lib", "/usr/lib"))
  expect_identical(loader_dirs("linux")[[1]], "/opt/ld")
})

test_that("ld.so.conf is read with its include lines", {
  dir <- withr::local_tempdir()
  writeLines(c("# comment", "/opt/one", "include conf.d/*.conf", "relative"), file.path(dir, "ld.so.conf"))
  dir.create(file.path(dir, "conf.d"))
  writeLines("/opt/two  # trailing", file.path(dir, "conf.d", "a.conf"))
  withr::local_dir(dir)
  expect_identical(ld_so_conf(file.path(dir, "ld.so.conf")), c("/opt/one", "/opt/two"))
})

test_that("a stem opens from `path`, and never from the working directory", {
  skip_if_no_target()
  dir <- withr::local_tempdir()
  stem <- paste0("zfx", Sys.getpid())
  where <- fixture_copy(dir, stem)
  withr::local_dir(dir)
  expect_error(ffi_dlopen(stem), class = "zuffi_load_error")
  lib <- ffi_dlopen(stem, path = dir)
  withr::defer(ffi_close(lib))
  expect_identical(normalizePath(attr(lib, "path"), winslash = "/"), where)
  expect_output(print(lib), attr(lib, "path"), fixed = TRUE)
  fx_declare(lib, "fx_sum3", "int", c("int", "int", "int"))
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
})

test_that("a pinned version opens that file", {
  skip_on_os("windows") # versioned DLL names are tested in the plan above
  dir <- withr::local_tempdir()
  stem <- paste0("zfv", Sys.getpid())
  where <- fixture_copy(dir, stem, "3")
  lib <- ffi_dlopen(stem, version = 3, path = dir)
  withr::defer(ffi_close(lib))
  expect_identical(normalizePath(attr(lib, "path"), winslash = "/"), where)
  expect_error(ffi_dlopen(stem, version = "4", path = dir), class = "zuffi_load_error")
})

test_that("the system C math library computes what R's own cos() does", {
  skip_if_no_target()
  # Oracle: base R's cos(), which calls the same C library function, except
  # on Windows (see below).
  lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
  withr::defer(ffi_close(lib))
  expect_true(nzchar(attr(lib, "path")))
  fx_declare(lib, "cos", "double", c(x = "double"))
  x <- c(0, 1, -1, pi, 0.5, -1e-300)
  # Not on Windows, where R's cos() is mingw-w64's and ucrt's differs in
  # the last digits for large arguments.
  if (.Platform$OS.type != "windows") x <- c(x, 1e10)
  for (v in x) expect_identical(lib$cos(v), cos(v), info = sprintf("%.17g", v))
})

test_that("ffi_dlsym() finds symbols, and refuses missing ones", {
  lib <- fixture_lib()
  p <- ffi_dlsym(lib, "fx_sum3")
  expect_s3_class(p, "zuffi_ptr")
  expect_output(print(p), "^<zuffi_ptr void \\* (0x)?[0-9a-fA-F]+>$")
  expect_identical(ptr_info(p)$type, "void")
  expect_identical(ptr_info(p)$own, "borrowed")
  expect_error(ffi_dlsym(lib, "fx_no_such_symbol"), class = "zuffi_symbol_error")
  expect_error(ffi_dlsym(lib, NA_character_), class = "zuffi_type_error")
  expect_error(ffi_dlsym(list(), "fx_sum3"), class = "zuffi_type_error")
})

test_that("after ffi_close(), every use of the handle is a closed error", {
  skip_if_no_target()
  lib <- ffi_dlopen(fixture_path())
  fx_declare(lib, "fx_sum3", "int", c("int", "int", "int"))
  expect_identical(lib$fx_sum3(1L, 1L, 1L), 3L)
  f <- lib$fx_sum3
  expect_invisible(ffi_close(lib))
  expect_error(lib$fx_sum3(1L, 1L, 1L), class = "zuffi_closed_error")
  expect_error(f(1L, 1L, 1L), class = "zuffi_closed_error")
  expect_error(ffi_dlsym(lib, "fx_sum3"), class = "zuffi_closed_error")
  expect_error(fx_declare(lib, "fx_sum3", "int", c("int", "int", "int")), class = "zuffi_closed_error")
  expect_error(ffi_close(lib), class = "zuffi_closed_error")
  expect_output(print(lib), "(closed)", fixed = TRUE)
  # a second handle on the same file is independent of the closed one
  lib2 <- ffi_dlopen(fixture_path())
  withr::defer(ffi_close(lib2))
  fx_declare(lib2, "fx_sum3", "int", c("int", "int", "int"))
  expect_identical(lib2$fx_sum3(1L, 2L, 3L), 6L)
})

test_that("ffi_dlopen() checks its arguments", {
  expect_error(ffi_dlopen(""), class = "zuffi_type_error")
  expect_error(ffi_dlopen(c("a", "b")), class = "zuffi_type_error")
  expect_error(ffi_dlopen(NA_character_), class = "zuffi_type_error")
  expect_error(ffi_dlopen("m", version = "x"), class = "zuffi_type_error")
  expect_error(ffi_dlopen("m", version = -1), class = "zuffi_type_error")
  expect_error(ffi_dlopen("m", path = NA_character_), class = "zuffi_type_error")
  expect_error(ffi_dlopen("m", int64 = "integer"), class = "zuffi_type_error")
  expect_error(ffi_dlopen(file.path(tempdir(), "no-such-library.so")), class = "zuffi_load_error")
})
