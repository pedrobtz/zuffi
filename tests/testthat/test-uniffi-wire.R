# UniFFI's wire format through the mock scaffolding (design §8, "UniFFI
# runtime, on CRAN"). The oracle is the format table of uniffi_core 0.33.0
# (ffi_converter_impls.rs): every expected byte string below was written by
# hand from it. Lowering is read back from what the mock received; lifting
# is the value of bytes the mock returned. The mock counts the buffers it
# hands out, so every test also shows each one freed.

test_that("every scalar lowers into a buffer big-endian, in its own width", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  live <- lib$zmock_live_buffers()
  expect_identical(lowered(crate, "i8", -1L), h("ff"))
  expect_identical(lowered(crate, "i8", -128L), h("80"))
  expect_identical(lowered(crate, "u8", 255L), h("ff"))
  expect_identical(lowered(crate, "i16", -2L), h("fffe"))
  expect_identical(lowered(crate, "u16", 65535L), h("ffff"))
  expect_identical(lowered(crate, "i32", -2147483647L), h("80000001"))
  expect_identical(lowered(crate, "i32", 1L), h("00000001"))
  expect_identical(lowered(crate, "u32", 4294967295), h("ffffffff"))
  expect_identical(lowered(crate, "i64", -2^53), h("ffe0000000000000"))
  expect_identical(lowered(crate, "i64", 2^53), h("0020000000000000"))
  expect_identical(lowered(crate, "u64", 2^53), h("0020000000000000"))
  expect_identical(lowered(crate, "u64", 0L), h("0000000000000000"))
  expect_identical(lowered(crate, "f32", 1.5), h("3fc00000"))
  # 0.1 rounds to the nearest float (design §6), 0x3dcccccd
  expect_identical(lowered(crate, "f32", 0.1), h("3dcccccd"))
  expect_identical(lowered(crate, "f64", 1.5), h("3ff8000000000000"))
  expect_identical(lowered(crate, "f64", -0), h("8000000000000000"))
  expect_identical(lowered(crate, "bool", TRUE), h("01"))
  expect_identical(lowered(crate, "bool", FALSE), h("00"))
  expect_identical(lib$zmock_live_buffers(), live)
})

test_that("every scalar lifts from a buffer big-endian, exactly", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  live <- lib$zmock_live_buffers()
  expect_identical(lifted(crate, "i8", h("ff")), -1L)
  expect_identical(lifted(crate, "u8", h("ff")), 255L)
  expect_identical(lifted(crate, "i16", h("8000")), -32768L)
  expect_identical(lifted(crate, "u16", h("ffff")), 65535L)
  expect_identical(lifted(crate, "i32", h("7fffffff")), 2147483647L)
  expect_identical(lifted(crate, "u32", h("ffffffff")), 4294967295)
  expect_identical(lifted(crate, "i64", h("ffe0000000000000")), -2^53)
  expect_identical(lifted(crate, "u64", h("0020000000000000")), 2^53)
  expect_identical(lifted(crate, "f32", h("3fc00000")), 1.5)
  expect_identical(lifted(crate, "f64", h("bff8000000000000")), -1.5)
  expect_identical(lifted(crate, "bool", h("01")), TRUE)
  expect_identical(lifted(crate, "bool", h("00")), FALSE)
  expect_identical(lib$zmock_live_buffers(), live)
})

test_that("a value R cannot hold exactly is refused as it lifts, and the buffer is freed", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  live <- lib$zmock_live_buffers()
  # INT32_MIN is NA_integer_ in R
  expect_error(lifted(crate, "i32", h("80000000")), class = "zuffi_range_error")
  # 2^53 + 1 is no double
  expect_error(lifted(crate, "i64", h("0020000000000001")), class = "zuffi_range_error")
  expect_error(lifted(crate, "u64", h("ffffffffffffffff")), class = "zuffi_range_error")
  expect_identical(lib$zmock_live_buffers(), live)
})

test_that("a value C cannot hold is refused before the library is called", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  take <- function(type, value) lowered(crate, type, value)
  lib$zmock_set_next(raw(), 0L, 0L)
  freed <- lib$zmock_freed_buffers()
  expect_error(take("u8", 256L), class = "zuffi_range_error")
  expect_error(take("i8", -129L), class = "zuffi_range_error")
  expect_error(take("u32", -1), class = "zuffi_range_error")
  expect_error(take("u64", 2^64), class = "zuffi_range_error")
  expect_error(take("i64", 0.5), class = "zuffi_range_error")
  expect_error(take("f32", 1e39), class = "zuffi_range_error")
  # NA is INT32_MIN in R, refused for every integer type (roadmap, spike Q5)
  for (t in c("i8", "u8", "i16", "u16", "i32", "u32", "i64", "u64")) {
    expect_error(take(t, NA_integer_), class = "zuffi_type_error")
  }
  expect_error(take("u64", NA_real_), class = "zuffi_type_error")
  expect_error(take("bool", NA), class = "zuffi_type_error")
  expect_error(take("string", NA_character_), class = "zuffi_type_error")
  expect_error(take("i32", 1.5), class = "zuffi_type_error")
  expect_error(take("i32", 1:2), class = "zuffi_type_error")
  expect_error(take("i32", integer()), class = "zuffi_type_error")
  expect_error(take("bool", 1L), class = "zuffi_type_error")
  expect_error(take("string", 1), class = "zuffi_type_error")
  expect_error(take("bytes", "a"), class = "zuffi_type_error")
  # nothing was allocated, sent or freed
  expect_identical(lib$zmock_freed_buffers(), freed)
})

test_that("64-bit integers cross as zuint types where the handle asks for them", {
  skip_if_no_target()
  skip_if_not_installed("zuint")
  lib <- ffi_dlopen(fixture_path(), int64 = "zuint")
  withr::defer(close_quietly(lib))
  ffi_cdef(lib, "void zmock_set_next(const uint8_t *data, int32_t len, int8_t code);
                 int32_t zmock_seen_kept(void); void zmock_seen(uint8_t *out);",
    annotate = list(zmock_seen = list(out = ffi_out(len = 1048576)))
  )
  crate <- mock_crate(lib)
  # 2^64 - 1 is zuint's NA, so the largest is 2^64 - 2
  big <- zuint::uint64("18446744073709551614")
  expect_identical(lifted(crate, "u64", h("fffffffffffffffe")), big)
  expect_identical(lowered(crate, "u64", big), h("fffffffffffffffe"))
  expect_error(lifted(crate, "u64", h("ffffffffffffffff")), class = "zuffi_range_error")
  neg <- zuint::int64("-9223372036854775807")
  expect_identical(lowered(crate, "i64", neg), h("8000000000000001"))
  expect_identical(lifted(crate, "i64", h("8000000000000001")), neg)
  expect_identical(lifted(crate, "sequence<u64>", h("00000001 fffffffffffffffe")), big)
})

test_that("a 64-bit value lifted as zuint without zuint is a classed error, its buffer freed (#74)", {
  skip_if_no_target()
  skip_if_not_installed("zuint")
  # Oracle: the condition's class, with zuint made unavailable after the
  # handle was opened, and the mock's count of buffers still alive.
  lib <- ffi_dlopen(fixture_path(), int64 = "zuint")
  withr::defer(close_quietly(lib))
  ffi_cdef(lib, "void zmock_set_next(const uint8_t *data, int32_t len, int8_t code);
                 int32_t zmock_live_buffers(void);")
  crate <- mock_crate(lib)
  local_mocked_bindings(zuint_available = function() FALSE)
  live <- lib$zmock_live_buffers()
  expect_error(lifted(crate, "u64", h("0000000000000001")), class = "zuffi_unsupported_error")
  expect_error(lifted(crate, "sequence<i64>", h("00000001 0000000000000001")), class = "zuffi_unsupported_error")
  expect_identical(lib$zmock_live_buffers(), live)
})

test_that("strings: a length and UTF-8 bytes inside a buffer, the bytes alone at the top", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  live <- lib$zmock_live_buffers()
  s <- "h\u00e9llo \U0001F980"
  expect_identical(lowered(crate, "string", s), h("68 c3a9 6c6c6f 20 f09fa680"))
  expect_identical(lowered(crate, "option<string>", s), h("01 0000000b 68 c3a9 6c6c6f 20 f09fa680"))
  expect_identical(lowered(crate, "string", ""), raw())
  expect_identical(lifted(crate, "string", h("68 c3a9 6c6c6f 20 f09fa680")), s)
  expect_identical(Encoding(lifted(crate, "string", h("c3a9"))), "UTF-8")
  expect_identical(lifted(crate, "string", raw()), "")
  expect_identical(lifted(crate, "option<string>", h("01 00000002 c3a9")), "\u00e9")
  # Latin-1 text is converted to UTF-8 first
  expect_identical(lowered(crate, "string", iconv("\u00e9", "UTF-8", "latin1")), h("c3a9"))
  expect_identical(lib$zmock_live_buffers(), live)
})

test_that("a character vector with a class lowers as its strings; a factor is refused (#51)", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  s <- "<b>h\u00e9</b>"
  html <- structure(s, class = c("html", "character"))
  glued <- structure(c("a", "bc"), class = c("glue", "character"))
  # Oracle: the bytes the mock received, written by hand, and the same as
  # for the string with no class
  expect_identical(
    lowered(crate, "string", html),
    c(charToRaw("<b>h"), h("c3a9"), charToRaw("</b>"))
  )
  expect_identical(lowered(crate, "string", html), lowered(crate, "string", s))
  expect_identical(
    lowered(crate, "option<string>", html),
    lowered(crate, "option<string>", s)
  )
  expect_identical(
    lowered(crate, "sequence<string>", glued),
    h("00000002 00000001 61 00000002 6263")
  )
  expect_identical(
    lowered(crate, "map<string, string>", list(k = glued[1])),
    h("00000001 00000001 6b 00000001 61")
  )
  expect_identical(
    lowered(crate, "Color", structure("Blue", class = "glue")),
    h("00000003")
  )
  # a factor's values are codes; classed numbers and logicals stay refused
  freed <- lib$zmock_freed_buffers()
  expect_error(lowered(crate, "string", factor(s)), class = "zuffi_type_error")
  expect_error(
    lowered(crate, "sequence<string>", factor(glued)),
    class = "zuffi_type_error"
  )
  expect_error(
    lowered(crate, "Color", factor("Blue")),
    class = "zuffi_type_error"
  )
  expect_error(
    lowered(crate, "i32", structure(1L, class = "flag")),
    class = "zuffi_type_error"
  )
  expect_error(
    lowered(crate, "f64", as.difftime(1, units = "secs")),
    class = "zuffi_type_error"
  )
  expect_error(
    lowered(crate, "bool", structure(TRUE, class = "flag")),
    class = "zuffi_type_error"
  )
  expect_identical(lib$zmock_freed_buffers(), freed)
})

test_that("a UniFFI value's errors name its UniFFI type, not a C one (#51)", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  take <- function(type, value) lowered(crate, type, value)
  expect_snapshot(error = TRUE, {
    take("string", NA_character_)
    take("string", 1)
    take("string", factor("a"))
    take("sequence<string>", c("a", NA))
    take("Color", factor("Red"))
    take("i32", 1.5)
    take("u8", 256L)
    take("u64", -1)
    take("f64", 1L)
    take("bool", NA)
    lifted(crate, "sequence<u64>", h("00000001 ffffffffffffffff"))
  })
})

test_that("a string R cannot hold, or bytes that are not UTF-8, are refused as they lift", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  live <- lib$zmock_live_buffers()
  expect_error(lifted(crate, "string", h("61 00 62")), class = "zuffi_encoding_error")
  expect_error(lifted(crate, "string", h("c3")), class = "zuffi_encoding_error")
  expect_error(lifted(crate, "option<string>", h("01 00000001 ff")), class = "zuffi_encoding_error")
  # an overlong encoding of "/" and a surrogate, as validUTF8() refuses them
  expect_false(validUTF8(rawToChar(h("c0af"))))
  expect_error(lifted(crate, "string", h("c0af")), class = "zuffi_encoding_error")
  expect_error(lifted(crate, "string", h("eda080")), class = "zuffi_encoding_error")
  expect_error(lowered(crate, "string", `Encoding<-`("\xff", "bytes")), class = "zuffi_encoding_error")
  expect_identical(lib$zmock_live_buffers(), live)
})

test_that("bytes: an i32 length and the bytes, at the top and inside", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  expect_identical(lowered(crate, "bytes", as.raw(1:3)), h("00000003 010203"))
  expect_identical(lowered(crate, "bytes", raw()), h("00000000"))
  expect_identical(lowered(crate, "sequence<bytes>", list(as.raw(255), raw())), h("00000002 00000001 ff 00000000"))
  expect_identical(lifted(crate, "bytes", h("00000003 010203")), as.raw(1:3))
  expect_identical(lifted(crate, "bytes", h("00000000")), raw())
})

test_that("borrowed bytes cross as ForeignBytes pointing into the raw vector", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  borrow <- uniffi_fn(crate, "uniffi_zmock_fn_func_borrow", c(b = "borrowed_bytes"), "u64", name = "borrow")
  freed <- lib$zmock_freed_buffers()
  x <- as.raw(c(0, 1, 255, 0))
  expect_identical(borrow(x), 4)
  expect_identical(mock_seen(lib), x)
  expect_identical(borrow(raw()), 0)
  expect_identical(mock_seen(lib), raw())
  # no RustBuffer was made for it
  expect_identical(lib$zmock_freed_buffers(), freed)
  expect_error(borrow("a"), class = "zuffi_type_error")
  expect_error(uniffi_fn(crate, "uniffi_zmock_fn_func_take", c(x = "option<borrowed_bytes>")), class = "zuffi_declare_error")
})

test_that("Option: a 0 or 1 tag, then the value", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  expect_identical(lowered(crate, "option<i32>", NULL), h("00"))
  expect_identical(lowered(crate, "option<i32>", 7L), h("01 00000007"))
  expect_identical(lifted(crate, "option<i32>", h("00")), NULL)
  expect_identical(lifted(crate, "option<i32>", h("01 00000007")), 7L)
})

test_that("an option directly inside an option is refused when described (#73)", {
  # None and Some(None) would both be NULL in R, and Some(None) could not
  # be lowered: the type is refused, wherever it appears.
  lib <- mock_lib()
  crate <- mock_crate(lib)
  for (type in c("option<option<i32>>", "sequence<option<option<string>>>", "map<string, option<option<u8>>>")) {
    expect_error(lowered(crate, type, NULL), class = "zuffi_declare_error", info = type)
    expect_error(lifted(crate, type, h("00")), class = "zuffi_declare_error", info = type)
  }
  # through a custom type, too: it crosses as its underlying type
  uniffi_custom(crate, "MaybeInt", "option<i32>")
  expect_error(lifted(crate, "option<MaybeInt>", h("01 00")), class = "zuffi_declare_error")
  # an option of a sequence of options is not directly nested
  expect_identical(lifted(crate, "option<sequence<option<i32>>>", h("01 00000001 00")), list(NULL))
})

test_that("sequences: an i32 count, then the elements", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  expect_identical(lowered(crate, "sequence<i32>", c(1L, -1L)), h("00000002 00000001 ffffffff"))
  expect_identical(lowered(crate, "sequence<i32>", integer()), h("00000000"))
  expect_identical(lowered(crate, "sequence<i32>", NULL), h("00000000"))
  expect_identical(lowered(crate, "sequence<string>", c("a", "bc")), h("00000002 00000001 61 00000002 6263"))
  expect_identical(lowered(crate, "sequence<bool>", c(TRUE, FALSE)), h("00000002 01 00"))
  expect_identical(lowered(crate, "sequence<f64>", c(1, -2)), h("00000002 3ff0000000000000 c000000000000000"))
  expect_identical(lowered(crate, "sequence<option<i32>>", list(NULL, 2L)), h("00000002 00 01 00000002"))
  expect_identical(lowered(crate, "sequence<sequence<u8>>", list(1:2, integer())), h("00000002 00000002 01 02 00000000"))
  expect_identical(lifted(crate, "sequence<i32>", h("00000002 00000001 ffffffff")), c(1L, -1L))
  expect_identical(lifted(crate, "sequence<i32>", h("00000000")), integer())
  expect_identical(lifted(crate, "sequence<u64>", h("00000002 0000000000000001 0020000000000000")), c(1, 2^53))
  expect_identical(lifted(crate, "sequence<string>", h("00000002 00000001 61 00000002 6263")), c("a", "bc"))
  expect_identical(lifted(crate, "sequence<string>", h("00000000")), character())
  expect_identical(lifted(crate, "sequence<bool>", h("00000002 01 00")), c(TRUE, FALSE))
  expect_identical(lifted(crate, "sequence<option<i32>>", h("00000002 00 01 00000002")), list(NULL, 2L))
  expect_identical(lifted(crate, "sequence<f32>", h("00000001 3fc00000")), 1.5)
  # a sequence of scalars is an atomic vector, of anything else a list
  expect_error(lowered(crate, "sequence<i32>", list(1L)), class = "zuffi_type_error")
  expect_error(lowered(crate, "sequence<option<i32>>", 1:2), class = "zuffi_type_error")
  expect_error(lowered(crate, "sequence<i32>", c(1L, NA)), class = "zuffi_type_error")
})

test_that("maps with string keys: an i32 count, then each key and value", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  expect_identical(lowered(crate, "map<string, i32>", list(a = 1L)), h("00000001 00000001 61 00000001"))
  expect_identical(
    lowered(crate, "map<string, i32>", list(b = 2L, a = 1L)),
    h("00000002 00000001 62 00000002 00000001 61 00000001")
  )
  expect_identical(lowered(crate, "map<string, i32>", list()), h("00000000"))
  expect_identical(lowered(crate, "map<string, i32>", NULL), h("00000000"))
  expect_identical(
    lifted(crate, "map<string, i32>", h("00000002 00000001 62 00000002 00000002 c3a9 00000001")),
    setNames(list(2L, 1L), c("b", "\u00e9"))
  )
  expect_identical(lifted(crate, "map<string, i32>", h("00000000")), setNames(list(), character()))
  expect_error(lowered(crate, "map<string, i32>", list(a = 1L, a = 2L)), class = "zuffi_type_error")
  expect_error(lowered(crate, "map<string, i32>", list(1L)), class = "zuffi_type_error")
  expect_error(lowered(crate, "map<string, i32>", c(a = 1L)), class = "zuffi_type_error")
  expect_error(uniffi_fn(crate, "uniffi_zmock_fn_func_take", c(x = "map<i32, i32>")), class = "zuffi_declare_error")
})

test_that("records: the fields in their declared order, whatever the list's order", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  pt <- h("3ff0000000000000 c000000000000000")
  expect_identical(lowered(crate, "Point", list(x = 1, y = -2)), pt)
  expect_identical(lowered(crate, "Point", list(y = -2, x = 1)), pt)
  expect_identical(lifted(crate, "Point", pt), list(x = 1, y = -2))
  expect_identical(
    lowered(crate, "sequence<Point>", list(list(x = 1, y = -2))),
    c(h("00000001"), pt)
  )
  expect_error(lowered(crate, "Point", list(x = 1)), class = "zuffi_type_error")
  expect_error(lowered(crate, "Point", list(x = 1, y = 2, z = 3)), class = "zuffi_type_error")
  expect_error(lowered(crate, "Point", list(x = 1, x = 1, y = 2)), class = "zuffi_type_error")
  expect_error(lowered(crate, "Point", c(x = 1, y = 2)), class = "zuffi_type_error")
  expect_error(lowered(crate, "Point", list(x = 1L, y = 2)), class = "zuffi_type_error")
})

test_that("enums: an i32 variant index from 1, then the variant's fields", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  expect_identical(lowered(crate, "Color", "Red"), h("00000001"))
  expect_identical(lowered(crate, "Color", "Blue"), h("00000003"))
  expect_identical(lifted(crate, "Color", h("00000002")), "Green")
  expect_identical(
    lowered(crate, "Shape", list(variant = "Rect", h = 3, w = 2)),
    h("00000002 4000000000000000 4008000000000000")
  )
  expect_identical(lowered(crate, "Shape", "Empty"), h("00000003"))
  expect_identical(lowered(crate, "Shape", list(variant = "Empty")), h("00000003"))
  expect_identical(
    lifted(crate, "Shape", h("00000001 3fe0000000000000")),
    list(variant = "Circle", radius = 0.5)
  )
  expect_identical(lifted(crate, "Shape", h("00000003")), list(variant = "Empty"))
  expect_error(lowered(crate, "Color", "Purple"), class = "zuffi_type_error")
  expect_error(lowered(crate, "Shape", "Rect"), class = "zuffi_type_error")
  expect_error(lowered(crate, "Shape", list(w = 1)), class = "zuffi_type_error")
  expect_error(lowered(crate, "Color", list(variant = "Red")), class = "zuffi_type_error")
  # a flat error crosses as its index alone; it lifts with its message
  expect_identical(lowered(crate, "ParseError", "Invalid"), h("00000002"))
  expect_identical(
    lifted(crate, "ParseError", h("00000002 00000002 6869")),
    list(variant = "Invalid", message = "hi")
  )
})

test_that("a custom type crosses as its underlying type", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  expect_identical(lowered(crate, "Celsius", 1.5), h("3ff8000000000000"))
  expect_identical(lifted(crate, "option<Celsius>", h("01 3ff8000000000000")), 1.5)
})

test_that("two buffer arguments are lowered and sent in order", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  f <- uniffi_fn(crate, "uniffi_zmock_fn_func_take2", c(x = "sequence<i32>", y = "string"), "bytes", name = "take2")
  lib$zmock_set_next(h("00000000"), 4L, 0L)
  live <- lib$zmock_live_buffers()
  expect_identical(f(5L, "ab"), raw())
  expect_identical(mock_seen(lib), h("00000001 00000005 6162"))
  expect_identical(lib$zmock_live_buffers(), live)
})

test_that("scalar arguments and results cross directly, in their C types", {
  lib <- mock_lib()
  crate <- mock_crate(lib, scalars = TRUE)
  cases <- list(
    i8 = list(-2L, h("fe")), u8 = list(200L, h("c8")), i16 = list(-2L, h("fffe")),
    u16 = list(65535L, h("ffff")), i32 = list(-2L, h("fffffffe")),
    u32 = list(4294967295, h("ffffffff")), i64 = list(-2^53, h("ffe0000000000000")),
    u64 = list(2^53, h("0020000000000000")), f32 = list(1.5, h("3fc00000")),
    f64 = list(-1.5, h("bff8000000000000"))
  )
  for (t in names(cases)) {
    f <- uniffi_fn(crate, paste0("uniffi_zmock_fn_func_scalar_", t), c(x = t), t, name = t)
    expect_identical(f(cases[[t]][[1]]), cases[[t]][[1]])
    expect_identical(mock_seen(lib), host_order(cases[[t]][[2]]))
    g <- uniffi_fn(crate, paste0("uniffi_zmock_fn_func_give_", t), ret = t, name = t)
    lib$zmock_set_next(host_order(cases[[t]][[2]]), length(cases[[t]][[2]]), 0L)
    expect_identical(g(), cases[[t]][[1]])
  }
  give <- uniffi_fn(crate, "uniffi_zmock_fn_func_give_i32", ret = "i32", name = "give_i32")
  lib$zmock_set_next(host_order(h("80000000")), 4L, 0L)
  expect_error(give(), class = "zuffi_range_error")
  # bool crosses as int8_t: 0 or 1, anything else malformed
  gb <- uniffi_fn(crate, "uniffi_zmock_fn_func_give_i8", ret = "bool", name = "give_bool")
  lib$zmock_set_next(h("01"), 1L, 0L)
  expect_true(gb())
  lib$zmock_set_next(h("02"), 1L, 0L)
  expect_error(gb(), class = "zuffi_wire_error")
  tb <- uniffi_fn(crate, "uniffi_zmock_fn_func_scalar_i8", c(x = "bool"), "bool", name = "bool")
  expect_false(tb(FALSE))
  expect_identical(mock_seen(lib), h("00"))
  expect_true(tb(TRUE))
  expect_identical(mock_seen(lib), h("01"))
})

test_that("malformed bytes from the library are refused, and the buffer is freed", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  live <- lib$zmock_live_buffers()
  bad <- list(
    list("i32", h("000000")),                  # ends early
    list("i32", h("00000001 00")),             # a byte left over
    list("bool", h("02")),                     # neither 0 nor 1
    list("option<i32>", h("02 00000001")),     # a tag neither 0 nor 1
    list("Color", h("00000004")),              # no fourth variant
    list("Color", h("00000000")),              # variants count from 1
    list("string", NULL),                      # (top level: any bytes are a string)
    list("bytes", h("ffffffff")),              # a negative length
    list("bytes", h("7fffffff 00")),           # 2^31 - 1 claimed, one there
    list("sequence<i32>", h("00000002 00000001")),
    list("sequence<Point>", h("7fffffff")),
    list("map<string, i32>", h("00000001 00000001 61")),
    list("Shape", h("00000001 3fe0"))
  )
  for (b in bad) {
    if (is.null(b[[2]])) next
    expect_error(lifted(crate, b[[1]], b[[2]]), class = "zuffi_wire_error")
  }
  expect_identical(lib$zmock_live_buffers(), live)
})

test_that("a call that fails frees its error buffer: a Rust error, a panic, an unknown status", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  live <- lib$zmock_live_buffers()
  f <- uniffi_fn(crate, "uniffi_zmock_fn_func_give", ret = "string", error = "MathError", name = "give")
  lib$zmock_set_next(h("00000002 00000007 fffffffe"), 12L, 1L)
  e <- tryCatch(f(), error = identity)
  expect_s3_class(e, c("zmock_MathError", "uniffi_error", "zuffi_error"), exact = FALSE)
  expect_identical(class(e)[1:3], c("zmock_MathError", "uniffi_error", "zuffi_error"))
  expect_identical(e$variant, "Overflow")
  expect_identical(e$value, list(variant = "Overflow", a = 7L, b = -2L))
  expect_match(conditionMessage(e), "MathError.Overflow (a = 7, b = -2)", fixed = TRUE)

  lib$zmock_set_next(h("00000001"), 4L, 1L)
  e <- tryCatch(f(), error = identity)
  expect_identical(e$value, list(variant = "DivideByZero"))

  p <- uniffi_fn(crate, "uniffi_zmock_fn_func_give", ret = "string", error = "ParseError", name = "parse")
  lib$zmock_set_next(h("00000001 00000005 656d707479"), 13L, 1L)
  e <- tryCatch(p(), error = identity)
  expect_s3_class(e, "zmock_ParseError")
  expect_identical(e$value, list(variant = "Empty", message = "empty"))
  expect_match(conditionMessage(e), "ParseError.Empty: empty", fixed = TRUE)

  # a panic: status 2 and its message, carried by the condition
  msg <- charToRaw("it broke")
  lib$zmock_set_next(msg, length(msg), 2L)
  expect_error(f(), "it broke", class = "zuffi_panic_error")
  # status 3 is for async calls only
  lib$zmock_set_next(raw(), 0L, 3L)
  expect_error(f(), class = "zuffi_wire_error")
  # an error from a function that declares none
  g <- uniffi_fn(crate, "uniffi_zmock_fn_func_give", ret = "string", name = "give")
  lib$zmock_set_next(h("00000001"), 4L, 1L)
  expect_error(g(), class = "zuffi_wire_error")
  # an error buffer that does not parse
  lib$zmock_set_next(h("00000009"), 4L, 1L)
  expect_error(f(), class = "zuffi_wire_error")
  expect_identical(lib$zmock_live_buffers(), live)
})

test_that("argument buffers already made are freed when a later one cannot be", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  f <- uniffi_fn(crate, "uniffi_zmock_fn_func_take2", c(x = "sequence<i32>", y = "sequence<i32>"), "bytes", name = "take2")
  live <- lib$zmock_live_buffers()
  freed <- lib$zmock_freed_buffers()
  lib$zmock_fail_alloc(2L)
  expect_error(f(1L, 2L), "refuses this allocation", class = "zuffi_panic_error")
  expect_identical(lib$zmock_live_buffers(), live)
  # the first argument's buffer and the panic's message
  expect_identical(lib$zmock_freed_buffers(), freed + 2L)
})

test_that("the contract version is checked at load: 33 only", {
  lib <- mock_lib()
  for (v in c(32, 34)) {
    lib$zmock_set_contract(v)
    e <- expect_error(mock_crate(lib), class = "zuffi_contract_error")
    expect_match(conditionMessage(e), sprintf("version %d", v), fixed = TRUE)
    expect_match(conditionMessage(e), "version 33", fixed = TRUE)
  }
  lib$zmock_set_contract(33)
  expect_s3_class(mock_crate(lib), "zuffi_uniffi_crate")
  # bindings for another contract are refused before the library is asked
  e <- expect_error(mock_crate(lib, contract = 34L), class = "zuffi_contract_error")
  expect_match(conditionMessage(e), "version 34.*version 33")
  expect_identical(zuffi_info()$uniffi, 33L)
  expect_identical(uniffi_contracts(), 33L)
  # a library with no contract version is not a UniFFI library
  expect_error(uniffi_crate(lib, "nosuch", contract = 33L), class = "zuffi_contract_error")
})

test_that("checksums are compared at load, naming each function that differs", {
  lib <- mock_lib()
  expect_s3_class(mock_crate(lib), "zuffi_uniffi_crate")
  lib$zmock_set_checksum(4243L)
  e <- expect_error(mock_crate(lib), class = "zuffi_contract_error")
  expect_match(conditionMessage(e), "`func_take` has checksum 4243 in the library and 4242 in the bindings", fixed = TRUE)
  expect_no_match(conditionMessage(e), "func_give")
  lib$zmock_set_checksum(4242L)
  e <- expect_error(mock_crate(lib, checksums = c(func_take = 4242L, func_nosuch = 1L)), class = "zuffi_contract_error")
  expect_match(conditionMessage(e), "`func_nosuch` has no checksum function", fixed = TRUE)
})

test_that("a declaration that does not match its description is refused", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  expect_error(uniffi_fn(crate, "uniffi_zmock_fn_func_take", c(x = "i32"), "string"), class = "zuffi_declare_error")
  expect_error(uniffi_fn(crate, "uniffi_zmock_fn_func_take", c(x = "string"), "i32"), class = "zuffi_declare_error")
  expect_error(uniffi_fn(crate, "uniffi_zmock_fn_func_take", c(x = "string")), class = "zuffi_declare_error")
  expect_error(uniffi_fn(crate, "uniffi_zmock_fn_func_take"), class = "zuffi_declare_error")
  expect_error(uniffi_fn(crate, "uniffi_zmock_fn_func_scalar_i8", c(x = "u8"), "u8"), class = "zuffi_declare_error")
  expect_error(uniffi_fn(crate, "not_declared"), class = "zuffi_declare_error")
  expect_error(uniffi_fn(crate, "uniffi_zmock_fn_func_take", c(x = "Nope")), class = "zuffi_declare_error")
  expect_error(uniffi_record(crate, "Point", c(x = "f64")), class = "zuffi_declare_error")
  expect_error(uniffi_record(crate, "string", c(x = "f64")), class = "zuffi_declare_error")
  uniffi_record(crate, "Loop", c(next_one = "option<Loop>"))
  expect_error(uniffi_fn(crate, "uniffi_zmock_fn_func_take", c(x = "Loop"), "bytes"), class = "zuffi_declare_error")
  expect_error(uniffi_fn(crate, "uniffi_zmock_fn_func_give", ret = "string", error = "Point"), class = "zuffi_declare_error")
})

test_that("an argument count other than the function's is refused", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  f <- uniffi_fn(crate, "uniffi_zmock_fn_func_take", c(x = "sequence<i32>"), "bytes", name = "take")
  expect_error(.Call(zuffi_uniffi_call, environment(f)$.zuffi_plan, list(), NULL), class = "zuffi_type_error")
  expect_error(.Call(zuffi_uniffi_call, list(), list(), NULL), class = "zuffi_type_error")
})

test_that("a closed library refuses UniFFI calls", {
  lib <- mock_lib(fresh = TRUE)
  crate <- mock_crate(lib)
  f <- uniffi_fn(crate, "uniffi_zmock_fn_func_take", c(x = "sequence<i32>"), "bytes", name = "take")
  ffi_close(lib)
  expect_error(f(1L), class = "zuffi_closed_error")
})

test_that("lengths straddle UniFFI's 2^31 - 1 limit (memory permitting)", {
  skip_on_cran()
  skip_if_not(identical(Sys.getenv("ZUFFI_TEST_BIG_MEMORY"), "1"), "ZUFFI_TEST_BIG_MEMORY is not 1 (tools/ci/platform.sh sets it on Linux)")
  lib <- mock_lib()
  crate <- mock_crate(lib)
  borrow <- uniffi_fn(crate, "uniffi_zmock_fn_func_borrow", c(b = "borrowed_bytes"), "u64", name = "borrow")
  take <- uniffi_fn(crate, "uniffi_zmock_fn_func_take_void", c(x = "bytes"), name = "take")
  limit <- 2^31 - 1
  for (n in c(limit - 1, limit)) {
    x <- raw(n)
    x[n] <- as.raw(7)
    # borrowed: no copy, the length as given
    expect_identical(borrow(x), n)
    expect_identical(lib$zmock_seen_total(), n)
    # owned: an i32 length, then the bytes
    take(x)
    expect_identical(lib$zmock_seen_total(), n + 4)
    expect_identical(mock_seen(lib)[1:4], writeBin(as.integer(n), raw(), size = 4, endian = "big"))
    expect_identical(mock_seen(lib)[16], as.raw(7))
    rm(x)
    gc()
  }
  x <- raw(limit + 1)
  expect_error(borrow(x), class = "zuffi_range_error")
  expect_error(take(x), class = "zuffi_range_error")
  rm(x)
  gc()
})

test_that("an argument named as a symbol the function body uses does not shadow it (#78)", {
  lib <- mock_lib()
  crate <- mock_crate(lib)
  for (nm in c("zuffi_uniffi_call", "list", "invisible")) {
    f <- uniffi_fn(crate, "uniffi_zmock_fn_func_take2", setNames(c("sequence<i32>", "string"), c(nm, "y")), "bytes",
      name = "take2"
    )
    lib$zmock_set_next(h("00000000"), 4L, 0L)
    expect_identical(f(5L, "ab"), raw())
    expect_identical(mock_seen(lib), h("00000001 00000005 6162"))
    # as the same function with its argument named x sends it
    g0 <- uniffi_fn(crate, "uniffi_zmock_fn_func_take_void", c(x = "string"), name = "take_void")
    g0("ab")
    want <- mock_seen(lib)
    g <- uniffi_fn(crate, "uniffi_zmock_fn_func_take_void", setNames("string", nm), name = "take_void")
    expect_invisible(g("ab"))
    expect_identical(mock_seen(lib), want)
  }
  # names that start with a dot are zuffi's own
  for (nm in c(".zuffi_plan", ".self", ".zuffi_list")) {
    expect_error(
      uniffi_fn(crate, "uniffi_zmock_fn_func_take_void", setNames("string", nm), name = "take_void"),
      class = "zuffi_declare_error"
    )
  }
})
