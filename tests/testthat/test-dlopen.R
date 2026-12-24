# Opening libraries by name and path (design §4.7), looking up symbols,
# and closing.

test_that("Linux: each directory in turn, lib<stem>.so then its highest soname (#105)", {
  fs <- fake_fs(c(
    "/opt/a/libzstd.so.1", "/usr/lib/libzstd.so", "/usr/lib/libzstd.so.1.5.2",
    "/usr/lib/libzstd.so.1", "/lib/libzstd.so.2", "/lib/libzstd.so.10",
    "/lib/libzstdx.so.9", "/lib/libzst.so.9"
  ))
  plan <- lookup_plan("zstd", NULL, "/opt/a", "linux",
    dirs = c("/usr/lib", "/lib"), exists = fs$exists, list = fs$list)
  # `path` strictly first: its soname comes before any system file
  expect_identical(plan$candidate, c(
    "/opt/a/libzstd.so.1",
    "/usr/lib/libzstd.so", "/usr/lib/libzstd.so.1.5.2", "/usr/lib/libzstd.so.1",
    "/lib/libzstd.so.10", "/lib/libzstd.so.2"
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

test_that("Windows: each `path` directory in turn, <stem>.dll then lib<stem>.dll, the system's last (#105)", {
  fs <- fake_fs(c("C:/x/zstd.dll", "C:/x/libzstd.dll", "C:/y/libzstd.dll"))
  plan <- lookup_plan("zstd", NULL, c("C:/x", "C:/y"), "windows",
    dirs = character(), exists = fs$exists, list = fs$list)
  expect_identical(plan$candidate, c(
    "C:/x/zstd.dll", "C:/x/libzstd.dll", "C:/y/libzstd.dll", "zstd.dll", "libzstd.dll"
  ))
  expect_identical(plan$as_path, c(TRUE, TRUE, TRUE, FALSE, FALSE))
  # the library in `path` wins over a system DLL of the other spelling
  fs <- fake_fs("C:/y/libzstd.dll")
  plan <- lookup_plan("zstd", NULL, "C:/y", "windows",
    dirs = character(), exists = fs$exists, list = fs$list)
  expect_identical(plan$candidate, c("C:/y/libzstd.dll", "zstd.dll", "libzstd.dll"))
  # no `path`: the system's names only, with file.exists() as the file system
  plan <- lookup_plan("zstd", NULL, NULL, "windows", dirs = character(), exists = file.exists)
  expect_identical(plan$candidate, c("zstd.dll", "libzstd.dll"))
  plan <- lookup_plan("zstd", "1", NULL, "windows",
    dirs = character(), exists = fs$exists, list = fs$list)
  expect_identical(plan$candidate, c("zstd-1.dll", "libzstd-1.dll"))
  expect_false(any(plan$as_path))
})

test_that("an extension is recognised in any case where the file system ignores case (#105)", {
  fs <- fake_fs(character())
  plan <- lookup_plan("FOO.DLL", NULL, NULL, "windows",
    dirs = character(), exists = fs$exists, list = fs$list)
  expect_identical(plan$candidate, "FOO.DLL")
  plan <- lookup_plan("libfoo.DYLIB", NULL, NULL, "macos", dirs = "/usr/lib")
  expect_identical(plan$candidate, "/usr/lib/libfoo.DYLIB")
  # Linux file names are case-sensitive: FOO.SO is a stem
  plan <- lookup_plan("FOO.SO", NULL, NULL, "linux", dirs = character(), exists = fs$exists, list = fs$list)
  expect_identical(nrow(plan), 0L)
})

test_that("soname versions compare exactly, as digit strings, without warnings (#105)", {
  fs <- fake_fs(c(
    "/lib/libzstd.so.3", "/lib/libzstd.so.99999999999", "/lib/libzstd.so.010",
    "/lib/libzstd.so.9", "/lib/libzstd.so.3.0", "/lib/libzstd.so.99999999998.7"
  ))
  expect_no_warning(
    plan <- lookup_plan("zstd", NULL, NULL, "linux", dirs = "/lib", exists = fs$exists, list = fs$list)
  )
  expect_identical(plan$candidate, c(
    "/lib/libzstd.so.99999999999", "/lib/libzstd.so.99999999998.7", "/lib/libzstd.so.010",
    "/lib/libzstd.so.9", "/lib/libzstd.so.3.0", "/lib/libzstd.so.3"
  ))
})

test_that("an empty `path` is refused (#105)", {
  expect_error(ffi_dlopen("m", path = ""), class = "zuffi_type_error")
  expect_error(ffi_dlopen("m", path = c("/usr/lib", "")), class = "zuffi_type_error")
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

test_that("a handle records whether ffi_close() unloads its library, and prints it (#54)", {
  lib <- fixture_lib()
  expect_false(attr(lib, "unload"))
  expect_output(print(lib), "unload: FALSE", fixed = TRUE)
  lib2 <- ffi_dlopen(fixture_path(), unload = TRUE)
  expect_true(attr(lib2, "unload"))
  expect_output(print(lib2), "unload: TRUE", fixed = TRUE)
  ffi_close(lib2)
  # a closed handle still says how it was opened
  expect_output(print(lib2), "unload: TRUE", fixed = TRUE)
})

test_that("after ffi_close() the library stays loaded, and the handle is closed (#54)", {
  skip_if_no_target()
  dir <- withr::local_tempdir()
  path <- fixture_copy(dir, paste0("zkp", Sys.getpid()))
  lib <- ffi_dlopen(path)
  fx_declare(lib, "fx_sum3", "int", c("int", "int", "int"))
  f <- lib$fx_sum3
  before <- ptr_info(ffi_dlsym(lib, "fx_sum3"))$address
  ffi_close(lib)
  expect_error(lib$fx_sum3(1L, 1L, 1L), class = "zuffi_closed_error")
  expect_error(f(1L, 1L, 1L), class = "zuffi_closed_error")
  expect_error(ffi_dlsym(lib, "fx_sum3"), class = "zuffi_closed_error")
  expect_error(ffi_close(lib), class = "zuffi_closed_error")
  # Oracle: the system loader's own view (lib_mapped(), a no-load open in
  # C, not zuffi's code)
  expect_true(lib_mapped(path))
  # reopened unchanged, it is the same mapping, and works
  again <- ffi_dlopen(path)
  withr::defer(ffi_close(again))
  expect_identical(ptr_info(ffi_dlsym(again, "fx_sum3"))$address, before)
  fx_declare(again, "fx_sum3", "int", c("int", "int", "int"))
  expect_identical(again$fx_sum3(1L, 2L, 3L), 6L)
})

test_that("with unload = TRUE, ffi_close() unloads the library (#54)", {
  skip_if_loader_never_unloads()
  dir <- withr::local_tempdir()
  path <- fixture_copy(dir, paste0("zul", Sys.getpid()))
  expect_false(lib_mapped(path))
  lib <- ffi_dlopen(path, unload = TRUE)
  expect_true(lib_mapped(path))
  ffi_close(lib)
  # Oracle: the system loader's view
  expect_false(lib_mapped(path))
  expect_error(ffi_close(lib), class = "zuffi_closed_error")
  # what it is for: a rebuilt file at the same path loads in the same session
  expect_true(file.rename(path, paste0(path, ".old")))
  expect_true(file.copy(fixture_path(), path))
  lib <- ffi_dlopen(path, unload = TRUE)
  ffi_close(lib)
  expect_false(lib_mapped(path))
  # a reference kept by another handle outlives an unloading close: zuffi
  # gives back its own reference only
  kept <- ffi_dlopen(path)
  ffi_close(kept)
  lib <- ffi_dlopen(path, unload = TRUE)
  ffi_close(lib)
  expect_true(lib_mapped(path))
})

test_that("ffi_close() is refused while a call into the library is on the stack (#72)", {
  skip_if_no_target()
  skip_if_loader_never_unloads()
  # A callback that closes the library it was called from would unload the
  # code it returns into. Oracles: the condition's class, as the callback
  # caught it, and the system loader's view of the library.
  dir <- withr::local_tempdir()
  path <- fixture_copy(dir, paste0("zub", Sys.getpid()))
  lib <- ffi_dlopen(path, unload = TRUE)
  withr::defer(if (.Call(zuffi_lib_is_open, attr(lib, "handle"))) ffi_close(lib))
  ffi_cdef(lib, "int fx_cb_run(int (*f)(int), int n); void *fx_alloc(size_t n);
                 void fx_free_calling(void *p); void fx_cb_store(int (*f)(int));")
  got <- character()
  try_close <- function() {
    got <<- c(got, tryCatch({
      ffi_close(lib)
      "closed"
    }, error = function(e) class(e)[[1]]))
  }
  closer <- ffi_callback(function(i) {
    try_close()
    i
  }, "int (*)(int)")
  expect_identical(lib$fx_cb_run(closer, 2L), 3L)
  expect_identical(got, rep("zuffi_busy_error", 2))
  expect_true(.Call(zuffi_lib_is_open, attr(lib, "handle")))
  # from a callback a free function calls, too
  lib$fx_cb_store(ffi_callback(function(x) {
    try_close()
    x
  }, "int (*)(int)", lib = lib))
  ffi_free(ffi_own(lib$fx_alloc(8), lib$fx_free_calling))
  expect_identical(got, rep("zuffi_busy_error", 3))
  lib$fx_cb_store(NULL)
  expect_true(lib_mapped(path))
  # once the calls have returned, the close unloads
  ffi_close(lib)
  expect_false(lib_mapped(path))
})

test_that("a handle whose native handle is gone is refused by type (#84)", {
  # an environment of class zuffi_lib without (or with a wrong) native
  # handle, as from a handle whose attributes were replaced
  fake <- structure(new.env(), class = "zuffi_lib")
  expect_error(ffi_close(fake), class = "zuffi_type_error")
  expect_error(ffi_dlsym(fake, "fx_sum3"), class = "zuffi_type_error")
  attr(fake, "handle") <- new.env()
  expect_error(ffi_close(fake), class = "zuffi_type_error")
})

test_that("a library whose thread runs on survives ffi_close() (#54)", {
  skip_if_no_target()
  # The fixture's fx_spin_start() starts a thread that runs on in the
  # library's code, as a thread pool's or an async runtime's workers do.
  # Were the library unloaded under it, the process would crash.
  dir <- withr::local_tempdir()
  path <- fixture_copy(dir, paste0("zth", Sys.getpid()))
  lib <- spin_lib(path)
  expect_identical(lib$fx_spin_start(), 0L)
  withr::defer(expect_identical(spin_stop(path), 0L))
  ffi_close(lib)
  expect_error(lib$fx_spin_ticks(), class = "zuffi_closed_error")
  Sys.sleep(0.2)
  # Oracle: the thread's own count, still rising, read through a new handle
  again <- spin_lib(path)
  withr::defer(ffi_close(again))
  expect_identical(again$fx_spin_alive(), 1L)
  ticks <- again$fx_spin_ticks()
  Sys.sleep(0.2)
  expect_gt(again$fx_spin_ticks(), ticks)
})

test_that("reopening a kept library whose file was replaced is a load error (#54)", {
  # the loader would give back the library it loaded first, running the
  # old code; zuffi says to restart R instead
  dir <- withr::local_tempdir()
  path <- fixture_copy(dir, paste0("zrp", Sys.getpid()))
  ffi_close(ffi_dlopen(path))
  # a rebuilt library: a new file at the same path, the loaded one moved
  # aside first (Windows refuses to overwrite a DLL in use)
  expect_true(file.rename(path, paste0(path, ".old")))
  expect_true(file.copy(fixture_path(), path))
  expect_true(lib_mapped(path))
  expect_error(ffi_dlopen(path), class = "zuffi_load_error")
  expect_error(ffi_dlopen(path, unload = TRUE), class = "zuffi_load_error")
  # the file that was loaded, by its new name, is still that library
  old <- ffi_dlopen(paste0(path, ".old"))
  ffi_close(old)
})

test_that("reopening a kept library whose file was modified in place is a load error (#54)", {
  skip_on_os("windows") # a DLL in use cannot be modified there
  dir <- withr::local_tempdir()
  path <- fixture_copy(dir, paste0("zmd", Sys.getpid()))
  ffi_close(ffi_dlopen(path))
  # same file, a new modification time: what an in-place rebuild leaves
  expect_true(Sys.setFileTime(path, Sys.time() - 3600))
  expect_error(ffi_dlopen(path), class = "zuffi_load_error")
})

test_that("ffi_dlopen() checks its arguments", {
  expect_error(ffi_dlopen(""), class = "zuffi_type_error")
  expect_error(ffi_dlopen(c("a", "b")), class = "zuffi_type_error")
  expect_error(ffi_dlopen(NA_character_), class = "zuffi_type_error")
  expect_error(ffi_dlopen("m", version = "x"), class = "zuffi_type_error")
  expect_error(ffi_dlopen("m", version = -1), class = "zuffi_type_error")
  expect_error(ffi_dlopen("m", path = NA_character_), class = "zuffi_type_error")
  expect_error(ffi_dlopen("m", int64 = "integer"), class = "zuffi_type_error")
  for (unload in list(NA, "yes", c(TRUE, FALSE), logical(), 1, NULL)) {
    expect_error(ffi_dlopen("m", unload = unload), class = "zuffi_type_error")
  }
  expect_error(ffi_dlopen(file.path(tempdir(), "no-such-library.so")), class = "zuffi_load_error")
})

test_that("`$` and `[[` on a handle refuse a name it does not bind (#107)", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_sum3", "int", c("int", "int", "int"))
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
  expect_identical(lib[["fx_sum3"]](1L, 2L, 3L), 6L)
  # a misspelt name was NULL, and calling it "attempt to apply non-function"
  expect_error(lib$fx_sum, class = "zuffi_symbol_error")
  expect_error(lib[["fx_sum"]], class = "zuffi_symbol_error")
  expect_snapshot(lib$fx_sum, error = TRUE)
  # exists() and get0() still ask without an error
  expect_false(exists("fx_sum", envir = lib, inherits = FALSE))
  expect_null(get0("fx_sum", envir = lib, inherits = FALSE))
  # a constant that cannot be read raises its own error, not this one
  ffi_cdef(lib, "#define BIG 9007199254740993")
  expect_error(lib$BIG, class = "zuffi_range_error")
  expect_error(lib[["BIG"]], class = "zuffi_range_error")
})

test_that("`$` on a handle says why a macro is not bound (#107)", {
  skip_on_cran()
  skip_if_no_cc()
  lib <- include_lib()
  dir <- withr::local_tempdir()
  header <- file.path(dir, "zq.h")
  writeLines(c("#define ZQ_TYPE unsigned int", "#define ZQ_N ZQ_IN", "int fx_sum3(int a, int b, int c);"), header)
  ffi_include(header, lib, defines = c(ZQ_IN = "4"))
  expect_identical(lib$ZQ_N, 4L)
  # a skipped macro: the reason ffi_constants() records
  sk <- ffi_constants(lib)
  err <- tryCatch(lib$ZQ_TYPE, zuffi_symbol_error = identity)
  expect_s3_class(err, "zuffi_symbol_error")
  expect_true(grepl(sk$reason[sk$name == "ZQ_TYPE"], conditionMessage(err), fixed = TRUE))
  # a name given in `defines` is an input, not bound
  expect_error(lib$ZQ_IN, class = "zuffi_symbol_error")
  expect_snapshot(lib$ZQ_IN, error = TRUE)
})
