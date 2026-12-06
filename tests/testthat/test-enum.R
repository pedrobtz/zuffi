# Enums (design §6): an enum result is an integer of class zuffi_enum,
# printed by name; an argument is an integer or one of the names.

test_that("enum results are exact integers, printed by name", {
  skip_if_no_target()
  lib <- typed_fixture()
  ffi_cdef(lib, "enum fx_color fx_color_next(enum fx_color c);")
  x <- lib$fx_color_next(lib$FX_RED)
  # Oracle: the fixture's own switch (src/fixture/zuffi_fixture.c)
  expect_s3_class(x, "zuffi_enum")
  expect_identical(unclass_enum(x), 4L)
  expect_identical(format(x), "FX_GREEN")
  expect_identical(format(lib$fx_color_next("FX_GREEN")), "FX_BLUE")
  expect_identical(format(lib$fx_color_next(x)), "FX_BLUE")
  expect_output(print(x), "<zuffi_enum enum fx_color>")
  expect_refused(lib, lib$fx_color_next("FX_PURPLE"), "type")
  expect_refused(lib, lib$fx_color_next(NA_integer_), "type")
})

test_that("an enum argument takes a name with a class, and refuses a factor (#51)", {
  skip_if_no_target()
  lib <- typed_fixture()
  ffi_cdef(lib, "enum fx_color fx_color_next(enum fx_color c);")
  # Oracle: the fixture's own switch, as for the plain name
  expect_identical(
    format(lib$fx_color_next(structure("FX_GREEN", class = "glue"))),
    "FX_BLUE"
  )
  # a factor's values are codes, not the names it prints
  expect_refused(lib, lib$fx_color_next(factor("FX_GREEN")), "type")
  expect_snapshot(lib$fx_color_next(factor("FX_GREEN")), error = TRUE)
})

test_that("flag values print every name that makes them up", {
  skip_if_no_target()
  lib <- typed_fixture()
  ffi_cdef(lib, "enum fx_flags fx_flags_or(enum fx_flags a, enum fx_flags b);")
  expect_identical(format(lib$fx_flags_or("FX_F_A", "FX_F_C")), "FX_F_A | FX_F_C")
  # a value an enumerator has prints as that enumerator
  expect_identical(format(lib$fx_flags_or("FX_F_A", "FX_F_B")), "FX_F_AB")
  expect_identical(unclass_enum(lib$fx_flags_or(1L, 6L)), 7L)
  expect_identical(format(lib$fx_flags_or(1L, 6L)), "FX_F_A | FX_F_B | FX_F_C")
  # a value no name makes up prints as the number
  expect_identical(format(lib$fx_flags_or(8L, 0L)), "8")
})

test_that("enumerators that share a value all print", {
  lib <- fixture_lib()
  ffi_cdef(lib, "enum shared { S_A = 1, S_FIRST = 1, S_B = 2 };")
  p <- ffi_new(lib, "enum shared", "S_FIRST")
  expect_identical(format(p[1]), "S_A = S_FIRST")
  expect_identical(format(new_enum(c(2L, 1L, 5L), type_info(lib, "enum shared")$enum)), c("S_B", "S_A = S_FIRST", "5"))
})

test_that("an enum's underlying type is the compiler's", {
  skip_if_no_target()
  lib <- typed_fixture()
  ffi_cdef(lib, "enum fx_small fx_small_twice(enum fx_small s);")
  # Oracle: sizeof from the layout table (test-cdef-layout.R) and the call:
  # fx_small is packed into 2 bytes, so 300 * 2 fits and 40000 does not
  expect_identical(unclass_enum(lib$fx_small_twice("FX_S_B")), 600L)
  expect_refused(lib, lib$fx_small_twice(70000L), "range")
  expect_identical(lib$FX_NEG, -1L)
  expect_identical(type_info(lib, "enum fx_neg")$text, "enum fx_neg")
})

test_that("enum members of structs read as zuffi_enum and take names", {
  lib <- typed_fixture()
  p <- ffi_new(lib, "struct fx_with_enum", s = "FX_S_B", col = "FX_BLUE")
  expect_identical(format(p$col), "FX_BLUE")
  expect_identical(unclass_enum(p$s), 300L)
  p$col <- "FX_RED"
  expect_identical(format(p$col), "FX_RED")
  expect_error(p$col <- "nope", class = "zuffi_type_error")
  expect_identical(format(p$col), "FX_RED")
  arr <- ffi_new(lib, "enum fx_color[3]", c("FX_RED", "FX_BLUE", "FX_GREEN"))
  expect_identical(format(arr[]), c("FX_RED", "FX_BLUE", "FX_GREEN"))
  expect_identical(format(arr[c(3, 1)]), c("FX_GREEN", "FX_RED"))
})
