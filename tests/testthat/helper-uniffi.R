# UniFFI (design §7, §8). Two counterparts:
#
# * the mock scaffolding in the fixture library (src/fixture/
#   zuffi_uniffi_mock.c), namespace `zmock`, which keeps the bytes it is
#   given and returns the bytes it is told to: on every leg and on CRAN;
# * the fixture crate (tools/uniffi-fixture), built by cargo outside
#   R CMD check. tools/ci/platform.sh builds it and sets
#   ZUFFI_UNIFFI_FIXTURE (and ZUFFI_UNIFFI_FIXTURE_ALTERED, a build whose
#   checksums differ), with ZUFFI_REQUIRE_UNIFFI_FIXTURE=1 so that a
#   missing build fails there instead of skipping. Its bindings
#   (bindings/zuffi_uniffi_fixture.R) are uniffi-bindgen-r's, at the commit
#   tools/uniffi-bindgen.sh pins; platform.sh installs that generator and
#   sets ZUFFI_UNIFFI_BINDGEN, and test-uniffi-load.R generates them again.

# Bytes from hex text written by hand, spaces ignored: h("0000 0001 61").
h <- function(...) {
  s <- gsub("[^0-9A-Fa-f]", "", paste(c(...), collapse = ""))
  if (nchar(s) %% 2L) stop("odd number of hex digits")
  if (!nzchar(s)) return(raw())
  as.raw(strtoi(substring(s, seq(1L, nchar(s), 2L), seq(2L, nchar(s), 2L)), 16L))
}

# Close a handle unless it is closed, or busy with objects a test still
# holds, which are collected with the test's frame.
close_quietly <- function(lib) {
  if (.Call(zuffi_lib_is_open, attr(lib, "handle"))) {
    tryCatch(ffi_close(lib), zuffi_busy_error = function(e) NULL)
  }
}

# A handle on the fixture library with the mock's controls declared, its
# state reset. The mock's state is the process's, shared by every handle:
# tests compare counts before and after. One handle serves the session,
# since declaring is slow under gctorture; `fresh = TRUE` gives a test its
# own, closed when it ends, for tests that close it or count what it owns.
mock_lib <- local({
  shared <- NULL
  function(env = parent.frame(), fresh = FALSE) {
    skip_if_no_target()
    if (fresh || is.null(shared) || !.Call(zuffi_lib_is_open, attr(shared, "handle"))) {
      lib <- ffi_dlopen(fixture_path())
      ffi_cdef(lib, "
        void zmock_set_next(const uint8_t *data, int32_t len, int8_t code);
        double zmock_seen_total(void);
        int32_t zmock_seen_kept(void);
        void zmock_seen(uint8_t *out);
        int32_t zmock_live_buffers(void);
        int32_t zmock_freed_buffers(void);
        void zmock_set_contract(uint32_t v);
        void zmock_set_checksum(uint16_t v);
        void zmock_fail_alloc(int32_t n);
        void zmock_fail_clone(int32_t n);
        int32_t zmock_refs(int32_t slot);
        int32_t zmock_clones(void);
        int32_t zmock_frees(void);
        void zmock_make(int32_t slot);
      ", annotate = list(zmock_seen = list(out = ffi_out(len = 1048576))))
      if (fresh) {
        withr::defer(close_quietly(lib), envir = env)
      } else {
        shared <<- lib
      }
    } else {
      lib <- shared
    }
    lib$zmock_set_next(raw(), 0L, 0L)
    lib$zmock_set_contract(33)
    lib$zmock_set_checksum(4242L)
    lib$zmock_fail_alloc(0L)
    lib$zmock_fail_clone(0L)
    lib
  }
})

# The mock's scaffolding functions, declared as UniFFI's header declares
# them, and its crate context. `scalars` also declares the functions that
# take and return scalars directly: few tests call them, and declaring is
# slow under gctorture.
mock_crate <- function(lib, checksums = c(func_take = 4242L, func_give = 1111L),
                       contract = 33L, scalars = FALSE) {
  ffi_cdef(lib, uniffi_core_types)
  ffi_cdef(lib, "
    RustBuffer uniffi_zmock_fn_func_take(RustBuffer x, RustCallStatus *out_status);
    RustBuffer uniffi_zmock_fn_func_take2(RustBuffer x, RustBuffer y, RustCallStatus *out_status);
    RustBuffer uniffi_zmock_fn_func_give(RustCallStatus *out_status);
    void uniffi_zmock_fn_func_take_void(RustBuffer x, RustCallStatus *out_status);
    uint64_t uniffi_zmock_fn_func_borrow(ForeignBytes b, RustCallStatus *out_status);
    uint64_t uniffi_zmock_fn_constructor_thing_new(int32_t slot, RustCallStatus *out_status);
    uint64_t uniffi_zmock_fn_clone_thing(uint64_t handle, RustCallStatus *out_status);
    void uniffi_zmock_fn_free_thing(uint64_t handle, RustCallStatus *out_status);
    int32_t uniffi_zmock_fn_method_thing_slot(uint64_t ptr, RustCallStatus *out_status);
  ")
  if (scalars) {
    ffi_cdef(lib, "
    int8_t uniffi_zmock_fn_func_scalar_i8(int8_t x, RustCallStatus *out_status);
    uint8_t uniffi_zmock_fn_func_scalar_u8(uint8_t x, RustCallStatus *out_status);
    int16_t uniffi_zmock_fn_func_scalar_i16(int16_t x, RustCallStatus *out_status);
    uint16_t uniffi_zmock_fn_func_scalar_u16(uint16_t x, RustCallStatus *out_status);
    int32_t uniffi_zmock_fn_func_scalar_i32(int32_t x, RustCallStatus *out_status);
    uint32_t uniffi_zmock_fn_func_scalar_u32(uint32_t x, RustCallStatus *out_status);
    int64_t uniffi_zmock_fn_func_scalar_i64(int64_t x, RustCallStatus *out_status);
    uint64_t uniffi_zmock_fn_func_scalar_u64(uint64_t x, RustCallStatus *out_status);
    float uniffi_zmock_fn_func_scalar_f32(float x, RustCallStatus *out_status);
    double uniffi_zmock_fn_func_scalar_f64(double x, RustCallStatus *out_status);
    int8_t uniffi_zmock_fn_func_give_i8(RustCallStatus *out_status);
    uint8_t uniffi_zmock_fn_func_give_u8(RustCallStatus *out_status);
    int16_t uniffi_zmock_fn_func_give_i16(RustCallStatus *out_status);
    uint16_t uniffi_zmock_fn_func_give_u16(RustCallStatus *out_status);
    int32_t uniffi_zmock_fn_func_give_i32(RustCallStatus *out_status);
    uint32_t uniffi_zmock_fn_func_give_u32(RustCallStatus *out_status);
    int64_t uniffi_zmock_fn_func_give_i64(RustCallStatus *out_status);
    uint64_t uniffi_zmock_fn_func_give_u64(RustCallStatus *out_status);
    float uniffi_zmock_fn_func_give_f32(RustCallStatus *out_status);
    double uniffi_zmock_fn_func_give_f64(RustCallStatus *out_status);
  ")
  }
  crate <- uniffi_crate(lib, "zmock", contract = contract, checksums = checksums)
  uniffi_object(crate, "Thing", clone = "uniffi_zmock_fn_clone_thing", free = "uniffi_zmock_fn_free_thing")
  uniffi_method(crate, "Thing", "slot", "uniffi_zmock_fn_method_thing_slot", ret = "i32")
  uniffi_record(crate, "Point", c(x = "f64", y = "f64"))
  uniffi_enum(crate, "Color", c("Red", "Green", "Blue"))
  uniffi_enum(crate, "Shape", list(Circle = c(radius = "f64"), Rect = c(w = "f64", h = "f64"), Empty = NULL))
  uniffi_error(crate, "MathError", list(DivideByZero = NULL, Overflow = c(a = "i32", b = "i32")))
  uniffi_error(crate, "ParseError", c("Empty", "Invalid"), flat = TRUE)
  uniffi_custom(crate, "Celsius", "f64")
  uniffi_record(crate, "Holder", c(name = "string", thing = "Thing"))
  crate
}

# The bytes the mock's last function was given.
mock_seen <- function(lib) {
  out <- lib$zmock_seen()$out
  out[seq_len(lib$zmock_seen_kept())]
}

# A type that crosses directly at the top level (a scalar, bool, object)
# goes into a buffer as the one field of a record, whose bytes are exactly
# the field's: the name of that record, or NULL for a buffer type.
in_buffer <- function(crate, type) {
  k <- node_kind(type_node(crate, type))
  if (!k %in% c(names(uniffi_kinds)[1:11], "object")) {
    return(NULL)
  }
  w <- paste0("W_", gsub("[^A-Za-z0-9]", "_", type))
  if (!exists(w, envir = crate$types, inherits = FALSE)) uniffi_record(crate, w, c(v = type))
  w
}

# take_void(x = type) or give() -> type, made once per crate and type: a
# new R function is compiled at its first call, which gctorture makes
# slow.
mock_fn <- function(crate, which, type) {
  key <- paste0(".mock_", which, ":", type)
  f <- get0(key, envir = crate, inherits = FALSE)
  if (is.null(f)) {
    f <- if (which == "give") {
      uniffi_fn(crate, "uniffi_zmock_fn_func_give", ret = type, name = "give")
    } else {
      uniffi_fn(crate, "uniffi_zmock_fn_func_take_void", c(x = type), name = "take")
    }
    assign(key, f, envir = crate)
  }
  f
}

# The bytes `value` lowers to as `type` inside a buffer, as the mock
# received them.
lowered <- function(crate, type, value) {
  w <- in_buffer(crate, type)
  if (!is.null(w)) {
    type <- w
    value <- list(v = value)
  }
  mock_fn(crate, "take_void", type)(value)
  mock_seen(crate$lib)
}

# The value `bytes` lift to as `type` inside a buffer, returned by the mock.
lifted <- function(crate, type, bytes, code = 0L) {
  w <- in_buffer(crate, type)
  crate$lib$zmock_set_next(bytes, length(bytes), code)
  g <- mock_fn(crate, "give", w %||% type)
  if (is.null(w)) g() else g()$v
}

# Slot s's handle, as the mock makes it (F0 0D ... 0s s0): above 2^53.
# Here, not in test-uniffi-objects.R: tools/ci-run-tests.R shuffles a test
# file's top-level expressions, definitions included.
mock_handle <- function(slot) h(sprintf("f00d0000000000%02x", slot * 16L))

# The mock, copied under the platform's name for a crate `zmock`, into a
# directory of its own, with `bindings` (a file's lines) beside it.
mock_crate_dir <- function(bindings = NULL, env = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = env)
  lib <- fixture_copy(dir, "zmock")
  if (!is.null(bindings)) writeLines(bindings, file.path(dir, "zmock.R"))
  lib
}

# Whether the system loader has the library at `path` loaded, asked
# without loading it (dlopen(RTLD_NOLOAD), GetModuleHandleExW()).
lib_mapped <- function(path) {
  .Call(zuffi_test_mapped, normalizePath(path, winslash = "/"))
}

# A skip where the system loader never unmaps a library, so that no test
# can see an unload: musl's dlclose() does nothing (#54).
skip_if_loader_never_unloads <- function() {
  testthat::skip_if(grepl("musl", R.version$platform, fixed = TRUE), "musl's dlclose() never unmaps a library")
}

# Lines for zmock_bindings() that describe more of the mock, in the form
# uniffi-bindgen-r writes: an object with a constructor and a method, a
# record, an enum, an error and a function that returns () (#51).
zmock_more_bindings <- function() {
  c(
    'ffi_cdef(.lib, "',
    "  uint64_t uniffi_zmock_fn_constructor_thing_new(int32_t slot, RustCallStatus *out_status);",
    "  uint64_t uniffi_zmock_fn_clone_thing(uint64_t handle, RustCallStatus *out_status);",
    "  void uniffi_zmock_fn_free_thing(uint64_t handle, RustCallStatus *out_status);",
    "  int32_t uniffi_zmock_fn_method_thing_slot(uint64_t ptr, RustCallStatus *out_status);",
    "  void uniffi_zmock_fn_func_take_void(RustBuffer x, RustCallStatus *out_status);",
    "  RustBuffer uniffi_zmock_fn_func_take2(RustBuffer x, RustBuffer y, RustCallStatus *out_status);",
    '")',
    'uniffi_object(.crate, "Thing", clone = "uniffi_zmock_fn_clone_thing", free = "uniffi_zmock_fn_free_thing")',
    'uniffi_record(.crate, "Point", c(x = "f64", y = "f64"))',
    'uniffi_enum(.crate, "Color", c("Red", "Green", "Blue"))',
    'uniffi_enum(.crate, "Shape", list(Circle = c(radius = "f64"), Empty = NULL))',
    'uniffi_error(.crate, "MathError", list(DivideByZero = NULL, Overflow = c(a = "i32", b = "i32")))',
    'uniffi_error(.crate, "ParseError", c("Empty", "Invalid"), flat = TRUE)',
    'uniffi_custom(.crate, "Celsius", "f64")',
    'take <- uniffi_fn(.crate, "uniffi_zmock_fn_func_take_void", args = c(x = "Point"), name = "take")',
    'pair <- uniffi_fn(.crate, "uniffi_zmock_fn_func_take2", args = c(p = "Point", c = "Color"), ret = "string", name = "pair")',
    'Thing_new <- uniffi_fn(.crate, "uniffi_zmock_fn_constructor_thing_new", args = c(slot = "i32"), ret = "Thing", name = "Thing_new")',
    'uniffi_method(.crate, "Thing", "slot", "uniffi_zmock_fn_method_thing_slot", ret = "i32")'
  )
}

# What a bindings file describes, read from its calls by R's parser (not
# by evaluating them), as an oracle for the module's print(): each function
# as `name(args)`, constructors apart by object, each object's methods, and
# the records, enums and errors, and the custom types as `Name (type)`
# (#51).
bindings_outline <- function(file) {
  out <- list(
    functions = character(),
    objects = list(),
    record = character(),
    enum = character(),
    error = character(),
    custom = character()
  )
  sig <- function(name, call) {
    args <- if (is.null(call$args)) {
      character()
    } else {
      names(eval(call$args, baseenv()))
    }
    sprintf("%s(%s)", name, paste(args, collapse = ", "))
  }
  for (e in as.list(parse(file, keep.source = FALSE))) {
    name <- NULL
    if (is.call(e) && identical(e[[1]], as.name("<-"))) {
      name <- as.character(e[[2]])
      e <- e[[3]]
    }
    if (!is.call(e) || !is.name(e[[1]])) {
      next
    }
    call <- match.call(
      get(as.character(e[[1]]), envir = asNamespace("zuffi")),
      e
    )
    switch(
      as.character(e[[1]]),
      uniffi_fn = {
        if (grepl("_fn_constructor_", call$symbol, fixed = TRUE)) {
          out$objects[[call$ret]]$constructors <- c(
            out$objects[[call$ret]]$constructors,
            sig(name, call)
          )
        } else {
          out$functions <- c(out$functions, sig(name, call))
        }
      },
      uniffi_method = {
        out$objects[[call$object]]$methods <- c(
          out$objects[[call$object]]$methods,
          sig(call$name, call)
        )
      },
      uniffi_record = out$record <- c(out$record, call$name),
      uniffi_enum = out$enum <- c(out$enum, call$name),
      uniffi_error = out$error <- c(out$error, call$name),
      uniffi_custom = out$custom <- c(
        out$custom,
        sprintf("%s (%s)", call$name, call$type)
      )
    )
  }
  out
}

# The mock's hand-written bindings (bindings/zmock.R), with lines added.
zmock_bindings <- function(...) {
  c(readLines(testthat::test_path("bindings", "zmock.R")), ...)
}

# A scalar's bytes in host order, from its big-endian bytes written by hand.
host_order <- function(bytes) {
  if (.Platform$endian == "little") rev(bytes) else bytes
}

# The fixture crate's library, or a skip; a failure where the build is
# required (tools/ci/platform.sh).
fixture_crate_path <- function(var = "ZUFFI_UNIFFI_FIXTURE") {
  path <- Sys.getenv(var)
  if (!nzchar(path)) {
    if (identical(Sys.getenv("ZUFFI_REQUIRE_UNIFFI_FIXTURE"), "1")) {
      stop(var, " is not set, and this leg builds the UniFFI fixture crate")
    }
    testthat::skip(paste(var, "is not set: the UniFFI fixture crate is built by tools/ci/platform.sh"))
  }
  if (!file.exists(path)) stop("the UniFFI fixture crate is missing at ", path)
  path
}

# The UDL fixture crate (tools/uniffi-udl-fixture, #29) with its generated
# bindings, loaded once per session.
udl_crate <- local({
  cache <- NULL
  function() {
    if (is.null(cache)) {
      cache <<- load_bindings(fixture_crate_path("ZUFFI_UNIFFI_UDL"), "zuffi_uniffi_udl.R")
    }
    cache
  }
})

# Bindings from tests/testthat/bindings/, loaded with uniffi_load().
load_bindings <- function(path, file = "zuffi_uniffi_fixture.R", int64 = "double") {
  # uniffi_load() calls the crate's scaffolding to check it
  skip_if_no_target()
  uniffi_load(path, bindings = testthat::test_path("bindings", file), int64 = int64)
}

# The fixture crate's bindings, loaded once per session (the library stays
# loaded anyway: D11).
fixture_crate <- local({
  cache <- list()
  function(int64 = "double") {
    if (is.null(cache[[int64]])) {
      cache[[int64]] <<- load_bindings(fixture_crate_path(), int64 = int64)
    }
    cache[[int64]]
  }
})
