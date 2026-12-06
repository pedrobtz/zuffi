# The fixture crate (tools/uniffi-fixture), a real UniFFI 0.33 library,
# through the bindings uniffi-bindgen-r generated for it
# (tests/testthat/bindings/, loaded with uniffi_load()). The oracle is
# the Rust side: functions that return, as text, what Rust received
# (floats as the hex of their bits), and Rust's own counts of live objects
# and references. Built by tools/ci/platform.sh; skipped elsewhere.

test_that("every scalar reaches Rust exactly, and comes back unchanged", {
  b <- fixture_crate()
  expect_identical(
    b$scalars_text(-128L, 255L, -32768L, 65535L, -2147483647L, 4294967295, -2^53, 2^64 - 2^11, 2^-3, -0, TRUE),
    "-128 255 -32768 65535 -2147483647 4294967295 -9007199254740992 18446744073709549568 3e000000 8000000000000000 true"
  )
  expect_identical(
    b$scalars_text(127L, 0L, 32767L, 0L, 2147483647L, 0, 2^53, 0, -Inf, NaN, FALSE),
    "127 0 32767 0 2147483647 0 9007199254740992 0 ff800000 7ff8000000000000 false"
  )
  expect_identical(b$echo_i8(-128L), -128L)
  expect_identical(b$echo_u32(4294967295), 4294967295)
  expect_identical(b$echo_i64(-2^63), -2^63)
  expect_identical(b$echo_u64(2^64 - 2^11), 2^64 - 2^11)
  expect_identical(b$echo_f64(-0), -0)
  expect_identical(1 / b$echo_f64(-0), -Inf)
  expect_identical(b$echo_f32(2^-149), 2^-149)
  expect_identical(b$echo_bool(TRUE), TRUE)
  expect_error(b$echo_u8(256L), class = "zuffi_range_error")
  expect_error(b$echo_i64(2^63), class = "zuffi_range_error")
  expect_error(b$echo_u64(-1), class = "zuffi_range_error")
  expect_error(b$echo_i32(NA_integer_), class = "zuffi_type_error")
})

test_that("scalars inside a record reach Rust exactly, both ways", {
  b <- fixture_crate()
  s <- list(a = -1L, b = 200L, c = -2L, d = 60000L, e = 7L, f = 3e9, g = -2^53, h = 2^53, i = 1.5, j = -0, k = TRUE)
  expect_identical(
    b$scalars_record_text(s),
    "-1 200 -2 60000 7 3000000000 -9007199254740992 9007199254740992 3fc00000 8000000000000000 true"
  )
  expect_identical(b$echo_scalars(s), s)
  hi <- b$make_scalars(TRUE)
  expect_identical(hi[c("a", "e", "f", "g", "h", "k")], list(a = 127L, e = 2147483647L, f = 4294967295, g = 2^53, h = 2^53, k = TRUE))
  expect_identical(hi$j, .Machine$double.xmax)
  expect_identical(hi$i, (2 - 2^-23) * 2^127)
  # i32::MIN is R's NA: refused, not returned as NA
  expect_error(b$make_scalars(FALSE), class = "zuffi_range_error")
})

test_that("64-bit values cross as zuint types for a handle that asks", {
  skip_if_not_installed("zuint")
  b <- fixture_crate("zuint")
  big <- zuint::uint64("18446744073709551614")
  expect_identical(b$echo_u64(big), big)
  expect_identical(b$scalars_text(0L, 0L, 0L, 0L, 0L, 0, zuint::int64("-9223372036854775807"), big, 0, 0, FALSE),
    "0 0 0 0 0 0 -9223372036854775807 18446744073709551614 00000000 0000000000000000 false")
  expect_identical(b$echo_vec_u64(c(big, zuint::uint64("1"))), c(big, zuint::uint64("1")))
})

test_that("strings and bytes reach Rust as UTF-8 bytes, and come back", {
  withr::local_locale(LC_CTYPE = "C")
  b <- fixture_crate()
  s <- "h\u00e9llo \U0001f980"
  expect_identical(b$string_bytes(s), h("68 c3a9 6c6c6f 20 f09fa680"))
  expect_identical(b$echo_string(s), s)
  expect_identical(Encoding(b$echo_string(s)), "UTF-8")
  expect_identical(b$string_bytes(iconv("caf\u00e9", "UTF-8", "latin1")), h("636166 c3a9"))
  expect_identical(b$make_string(), "h\u00e9llo, w\u00f6rld \U0001f980")
  expect_identical(b$echo_string(""), "")
  expect_error(b$nul_string(), class = "zuffi_encoding_error")
  expect_error(b$echo_string(NA_character_), class = "zuffi_type_error")
  expect_identical(b$bytes_hex(h("00 ff 10")), "00ff10")
  expect_identical(b$borrowed_hex(h("01 02 fe")), "0102fe")
  expect_identical(b$borrowed_hex(raw()), "")
  expect_identical(b$echo_bytes(h("00 ff")), h("00 ff"))
})

test_that("a character vector with a class reaches Rust as its strings (#51)", {
  b <- fixture_crate()
  s <- "<b>h\u00e9</b>"
  # Oracle: the bytes Rust received, and Rust's own text of the sequence
  expect_identical(
    b$string_bytes(structure(s, class = c("html", "character"))),
    b$string_bytes(s)
  )
  expect_identical(
    b$string_bytes(structure(s, class = c("html", "character"))),
    c(charToRaw("<b>h"), h("c3a9"), charToRaw("</b>"))
  )
  expect_identical(
    b$echo_string(structure(s, class = c("glue", "character"))),
    s
  )
  glued <- structure(c("a", s), class = c("glue", "character"))
  expect_identical(b$vec_text(glued), b$vec_text(c("a", s)))
  expect_identical(b$opt_text(structure("x", class = "glue")), "Some(\"x\")")
  # a factor is codes, not text
  expect_error(b$echo_string(factor(s)), class = "zuffi_type_error")
  expect_error(b$vec_text(factor(c("a", s))), class = "zuffi_type_error")
})

test_that("options, sequences and maps match what Rust received", {
  b <- fixture_crate()
  expect_identical(b$opt_text(NULL), "None")
  expect_identical(b$opt_text("x"), "Some(\"x\")")
  expect_identical(b$echo_opt_i32(NULL), NULL)
  expect_identical(b$echo_opt_i32(-3L), -3L)
  expect_identical(b$vec_text(c("a", "", "\u00e9")), "[\"a\", \"\", \"\u00e9\"]")
  expect_identical(b$vec_text(character()), "[]")
  expect_identical(b$vec_text(NULL), "[]")
  expect_identical(b$sum_i32(c(2147483647L, 2147483647L)), 4294967294)
  expect_identical(b$echo_vec_i32(integer()), integer())
  expect_identical(b$echo_vec_f64(c(-0, 2^-1074)), c(-0, 2^-1074))
  expect_identical(b$echo_vec_bool(c(TRUE, FALSE)), c(TRUE, FALSE))
  expect_identical(b$echo_vec_string(c("a", "b")), c("a", "b"))
  expect_identical(b$nested_text(list(1:3, integer(), -1L)), "[[1, 2, 3], [], [-1]]")
  expect_identical(b$echo_nested(list(1:3, integer())), list(1:3, integer()))
  expect_identical(b$vec_opt_text(list(1L, NULL, 3L)), "[Some(1), None, Some(3)]")
  expect_identical(b$echo_vec_opt(list(1L, NULL)), list(1L, NULL))
  expect_identical(b$map_text(setNames(list(2L, 1L, 3L), c("b", "a", "\u00e9"))), "{\"a\": 1, \"b\": 2, \"\u00e9\": 3}")
  expect_identical(b$map_text(NULL), "{}")
  m <- b$make_map()
  expect_identical(m[order(names(m), method = "radix")], setNames(list(1L, 3L, 2L), c("one", "thr\u00e9e", "two")))
  pts <- list(p = list(x = 1, y = -2))
  expect_identical(b$echo_map_points(pts), pts)
  expect_error(b$map_text(list(a = 1L, a = 2L)), class = "zuffi_type_error")
  expect_error(b$map_text(list(1L)), class = "zuffi_type_error")
})

test_that("records, enums and custom types match what Rust received", {
  b <- fixture_crate()
  p <- list(name = "Ad\u00e1", age = 36L, email = NULL, tags = c("a", "b"), home = list(x = 1.5, y = -2))
  expect_identical(b$make_person(), p)
  expect_identical(
    b$person_text(p),
    "Person { name: \"Ad\u00e1\", age: 36, email: None, tags: [\"a\", \"b\"], home: Point { x: 1.5, y: -2.0 } }"
  )
  # fields in any order, the same record
  expect_identical(b$person_text(rev(p)), b$person_text(p))
  expect_identical(b$echo_person(rev(p)), p)
  expect_error(b$person_text(p[-1]), class = "zuffi_type_error")
  expect_error(b$person_text(c(p, extra = 1)), class = "zuffi_type_error")
  expect_identical(b$color_text("Blue"), "Blue")
  expect_identical(b$echo_color("Green"), "Green")
  expect_error(b$color_text("Purple"), class = "zuffi_type_error")
  expect_identical(b$shape_text(list(variant = "Rect", w = 2, h = 3)), "Rect { w: 2.0, h: 3.0 }")
  expect_identical(b$shape_text("Empty"), "Empty")
  expect_identical(
    b$make_shapes(),
    list(list(variant = "Circle", radius = 0.5), list(variant = "Rect", w = 2, h = 3), list(variant = "Empty"))
  )
  expect_identical(b$echo_shape(list(variant = "Circle", radius = 0.25)), list(variant = "Circle", radius = 0.25))
  expect_error(b$shape_text("Rect"), class = "zuffi_type_error")
  expect_identical(b$warmer(10, 1.5), 11.5)
})

test_that("Rust errors become classed conditions carrying the error's value", {
  b <- fixture_crate()
  expect_identical(b$checked_div(7L, 2L), 3L)
  e <- expect_error(b$checked_div(1L, 0L), class = "zuffi_uniffi_fixture_MathError")
  expect_s3_class(e, c("zuffi_uniffi_fixture_MathError", "uniffi_error", "zuffi_error", "error", "condition"), exact = TRUE)
  expect_identical(e$variant, "DivideByZero")
  e <- expect_error(b$checked_div(100000L, -1L), class = "uniffi_error")
  expect_identical(e$variant, "Overflow")
  expect_identical(e$value, list(variant = "Overflow", a = 100000L, b = -1L))
  # 2^15 - 1 and 2^15: the overflow is Rust's, at its threshold
  expect_identical(b$checked_div(32767L, 1L), 32767L)
  expect_error(b$checked_div(32768L, 1L), class = "zuffi_uniffi_fixture_MathError")
  e <- expect_error(b$parse_u8("zz"), class = "zuffi_uniffi_fixture_ParseError")
  expect_identical(e$value, list(variant = "Invalid", message = "not a number: zz"))
  e <- expect_error(b$parse_u8(""), class = "zuffi_uniffi_fixture_ParseError")
  expect_identical(e$value, list(variant = "Empty", message = "nothing to parse"))
  expect_identical(b$parse_u8("255"), 255L)
  e <- expect_error(b$panics("boom \u00e9"), class = "zuffi_panic_error")
  expect_match(conditionMessage(e), "boom \u00e9", fixed = TRUE)
  # the library is unharmed
  expect_identical(b$echo_i8(1L), 1L)
})

test_that("Counter objects: Rust sees one reference from R, whatever was called", {
  b <- fixture_crate()
  gc()
  live <- b$live_counters()
  c1 <- b$Counter_new(5)
  expect_s3_class(c1, c("zuffi_uniffi_fixture_Counter", "uniffi_object"), exact = TRUE)
  expect_identical(c1$increment(2), 7)
  expect_identical(c1$get(), 7)
  # a method with a string argument: Rust adds the UTF-8 byte count
  # (the benchmark's UniFFI row, design section 9)
  expect_identical(c1$add_len("a\u00e9"), 10)
  expect_identical(c1$add_len(""), 10)
  expect_error(c1$add_len(NA_character_), class = "zuffi_error")
  expect_identical(c1$get(), 10)
  c1$increment(-3)
  # R's reference and the clone the call consumed
  expect_identical(c1$strong_count(), 2)
  for (i in seq_len(heavy(1e5, 1e3))) c1$get()
  expect_identical(c1$strong_count(), 2)
  c2 <- c1$split()
  expect_identical(b$live_counters(), live + 2)
  expect_identical(c1$add_from(c2), 14)
  expect_identical(b$counter_sum(list(c1, c2)), 21)
  expect_identical(c1$strong_count(), 2)
  expect_identical(c2$strong_count(), 2)
  cs <- b$make_counters(3)
  expect_identical(vapply(cs, function(x) x$get(), 0), c(0, 1, 2))
  hd <- b$make_holder("h", 9)
  expect_identical(hd$name, "h")
  expect_identical(hd$counter$get(), 9)
  expect_identical(b$holder_value(hd), 9)
  expect_identical(b$maybe_counter(TRUE)$get(), 7)
  expect_null(b$maybe_counter(FALSE))
  expect_identical(b$Counter_parse("12")$get(), 12)
  expect_error(b$Counter_parse("x"), class = "zuffi_uniffi_fixture_MathError")
  ffi_free(c1)
  expect_error(c1$get(), class = "zuffi_freed_error")
  expect_identical(c2$get(), 7)
  rm(c1, c2, cs, hd)
  gc()
  expect_identical(b$live_counters(), live)
})
