# The layout engine (design §4.2, §8): ffi_sizeof() and ffi_offsetof() for
# every fixture struct against the table the leg's compiler emitted at
# build time (src/fixture/zuffi_fixture.c), with padding, nesting, arrays,
# unions, packed, #pragma pack and aligned.

test_that("every fixture struct has the compiler's size and alignment", {
  lib <- typed_fixture()
  layout <- compiler_layout()
  structs <- layout[grepl("^fx_", layout$name), ]
  expect_gt(nrow(structs), 30)
  for (k in seq_len(nrow(structs))) {
    s <- structs[k, ]
    expect_identical(ffi_sizeof(lib, s$name), as.double(s$size), info = s$name)
    expect_identical(as.double(type_info(lib, s$name)$align), as.double(s$align), info = s$name)
  }
})

test_that("every member offset is the compiler's, nested and indexed ones too", {
  lib <- typed_fixture()
  offs <- compiler_offsets()
  expect_gt(nrow(offs), 60)
  for (k in seq_len(nrow(offs))) {
    o <- offs[k, ]
    expect_identical(ffi_offsetof(lib, o$type, o$member), as.double(o$offset),
      info = paste(o$type, o$member))
  }
})

test_that("scalar and array sizes come from the type table", {
  lib <- fixture_lib()
  layout <- compiler_layout()
  for (t in c("char", "short", "int", "long", "long long", "double", "float",
    "long double", "bool", "size_t", "void *", "const char *")) {
    expect_identical(ffi_sizeof(lib, t), as.double(layout$size[layout$name == t]), info = t)
  }
  expect_identical(ffi_sizeof(lib, "int[10]"), 10 * ffi_sizeof(lib, "int"))
  expect_identical(ffi_sizeof(lib, "double[2][3]"), 6 * ffi_sizeof(lib, "double"))
  expect_identical(ffi_sizeof(lib, "struct nowhere *"), ffi_sizeof(lib, "void *"))
  expect_identical(ffi_sizeof(lib, "unsigned long int"), ffi_sizeof(lib, "unsigned long"))
})

test_that("types zuffi cannot lay out say why, and pointers to them work (D12)", {
  lib <- typed_fixture()
  expect_error(ffi_sizeof(lib, "fx_obj"), class = "zuffi_unsupported_error")
  expect_error(ffi_sizeof(lib, "struct never_declared"), "not declared", class = "zuffi_unsupported_error")
  expect_error(ffi_sizeof(lib, "void"), class = "zuffi_unsupported_error")
  expect_identical(ffi_sizeof(lib, "fx_obj *"), ffi_sizeof(lib, "void *"))
  # a reason a parser gives (a bit-field), and a struct with such a member
  ffi_declare_type(lib, "struct flags", incomplete = "member `f` is a bit-field")
  expect_error(ffi_sizeof(lib, "struct flags"), "bit-field", class = "zuffi_unsupported_error")
  ffi_declare_type(lib, "struct holder", c(a = "int", f = "struct flags"))
  expect_error(ffi_sizeof(lib, "struct holder"), "bit-field", class = "zuffi_unsupported_error")
  ffi_declare_type(lib, "struct by_ptr", c(a = "int", f = "struct flags *"))
  expect_identical(ffi_sizeof(lib, "struct by_ptr"), 2 * ffi_sizeof(lib, "void *"))
})

test_that("type names that are not types are refused", {
  lib <- typed_fixture()
  expect_error(ffi_sizeof(lib, "no_such_type"), class = "zuffi_declare_error")
  expect_error(ffi_sizeof(lib, "int (*)(int)"), class = "zuffi_declare_error")
  expect_error(ffi_sizeof(lib, "int[0]"), class = "zuffi_declare_error")
  expect_error(ffi_sizeof(lib, NA_character_), class = "zuffi_declare_error")
  expect_error(ffi_sizeof(lib, c("int", "int")), class = "zuffi_declare_error")
  expect_error(ffi_sizeof(lib, ""), class = "zuffi_declare_error")
  expect_error(ffi_sizeof(list(), "int"), class = "zuffi_type_error")
  expect_error(ffi_offsetof(lib, "fx_pt", "z"), class = "zuffi_type_error")
  expect_error(ffi_offsetof(lib, "fx_pt", "x[0]"), class = "zuffi_type_error")
  expect_error(ffi_offsetof(lib, "fx_nested", "a[3]"), class = "zuffi_bounds_error")
  expect_identical(ffi_offsetof(lib, "fx_nested", "a[2]"), ffi_offsetof(lib, "fx_nested", "a") + 8)
  expect_error(ffi_offsetof(lib, "fx_pt", NA_character_), class = "zuffi_type_error")
  expect_error(ffi_offsetof(lib, "int", "x"), class = "zuffi_type_error")
})

test_that("ffi_declare_type() checks what it is given", {
  lib <- fixture_lib()
  expect_error(ffi_declare_type(lib, "pt", c(x = "int")), class = "zuffi_declare_error")
  expect_error(ffi_declare_type(lib, "struct a", c("int")), class = "zuffi_declare_error")
  expect_error(ffi_declare_type(lib, "struct a", c(x = "int", x = "int")), class = "zuffi_declare_error")
  expect_error(ffi_declare_type(lib, "struct a", character()), class = "zuffi_declare_error")
  expect_error(ffi_declare_type(lib, "struct a", c(x = "int"), pack = 3), class = "zuffi_declare_error")
  expect_error(ffi_declare_type(lib, "struct a", c(x = "int"), aligned = 0), class = "zuffi_declare_error")
  expect_error(ffi_declare_type(lib, "struct a", c(x = "int"), packed = NA), class = "zuffi_declare_error")
  expect_error(ffi_declare_type(lib, "struct a", c(x = "nope")), class = "zuffi_declare_error")
  expect_error(ffi_declare_typedef(lib, "int", "long"), class = "zuffi_declare_error")
  expect_error(ffi_declare_typedef(lib, "a b", "long"), class = "zuffi_declare_error")
  # a typedef chain, and the qualifiers that change nothing
  ffi_declare_typedef(lib, "myint", "int")
  ffi_declare_typedef(lib, "myint2", "const myint")
  expect_identical(canonical_text(lib, "myint2 *"), "const int *")
  expect_identical(canonical_text(lib, "int const * const"), "const int *")
  # a typedef names a type that exists, so none can refer to itself
  expect_error(ffi_declare_typedef(lib, "loop", "loop"), class = "zuffi_declare_error")
  ffi_declare_typedef(lib, "vec3", "int[3]")
  expect_identical(ffi_sizeof(lib, "vec3[2]"), 6 * ffi_sizeof(lib, "int"))
  expect_error(ffi_sizeof(lib, "vec3 *"), class = "zuffi_declare_error")
})

test_that("each library has its own type table", {
  a <- fixture_lib()
  b <- fixture_lib()
  ffi_declare_type(a, "struct config", c(x = "int"))
  ffi_declare_type(b, "struct config", c(x = "double", y = "double"))
  expect_identical(ffi_sizeof(a, "struct config"), ffi_sizeof(a, "int"))
  expect_identical(ffi_sizeof(b, "struct config"), 2 * ffi_sizeof(b, "double"))
})
