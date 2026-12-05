# Layout of parsed declarations (design §4.2, §8): every struct, union and
# enum the fixture declares, and the constants its enum computes with
# sizeof, _Alignof and casts, against what this leg's compiler made of the
# same text (the layout tables in src/fixture/zuffi_fixture.c).

test_that("each parsed type has the compiler's size and alignment", {
  lib <- typed_fixture()
  layout <- compiler_layout()
  rows <- layout[grepl("^(fx_|struct |union |enum )", layout$name), ]
  # packed, aligned on members and types, #pragma pack, _Alignas, a typedef
  # with its own alignment, a flexible array, anonymous members, enums of
  # each underlying size, a function pointer and a 2-D array
  expect_true(all(c(
    "struct fx_member_aligned", "struct fx_packed_aligned", "struct fx_pack_capped",
    "struct fx_pack4", "struct fx_alignas", "struct fx_with_aligned_int", "struct fx_flex",
    "struct fx_anon", "enum fx_small", "enum fx_neg", "struct fx_fnptr", "struct fx_arr2d",
    "fx_rgb", "struct fx_rgb_line"
  ) %in% rows$name))
  for (k in seq_len(nrow(rows))) {
    s <- rows[k, ]
    expect_identical(ffi_sizeof(lib, s$name), as.double(s$size), info = s$name)
    expect_identical(as.double(type_info(lib, user_type(lib, s$name))$align), as.double(s$align), info = s$name)
  }
})

test_that("each member offset is the compiler's, through anonymous members too", {
  lib <- typed_fixture()
  offs <- compiler_offsets()
  offs <- offs[grepl("^(struct |union )|^fx_rgb$", offs$type), ]
  expect_gt(nrow(offs), 20)
  for (k in seq_len(nrow(offs))) {
    o <- offs[k, ]
    expect_identical(ffi_offsetof(lib, o$type, o$member), as.double(o$offset), info = paste(o$type, o$member))
  }
})

test_that("constant expressions with sizeof, _Alignof and casts are the compiler's", {
  lib <- typed_fixture()
  layout <- compiler_layout()
  consts <- layout[grepl("^FX_(SZ|AL)_", layout$name), ]
  expect_identical(nrow(consts), 5L)
  for (k in seq_len(nrow(consts))) {
    expect_identical(as.double(get(consts$name[[k]], envir = lib)), as.double(consts$size[[k]]), info = consts$name[[k]])
  }
})

test_that("members of anonymous structs and unions are reached by name", {
  skip_if_no_target()
  lib <- typed_fixture()
  ffi_cdef(lib, "int fx_anon_sum(const struct fx_anon *a);")
  p <- ffi_new(lib, "struct fx_anon", tag = 1L, i = 2L, pair = list(a = 3L, b = 4L), s1 = 5L, s2 = 6L)
  # Oracle: the fixture reads the members as C names them
  expect_identical(lib$fx_anon_sum(p), 1L + 2L + 30L + 400L + 5000L + 60000L)
  expect_identical(p$pair$b, 4L)
  p$d <- 0.5
  expect_identical(p$d, 0.5)
  # members of a union share their place, so this struct does not cross by value
  expect_match(type_info(lib, "struct fx_anon")$byvalue, "anonymous|union")
})

test_that("a flexible array member adds no size and is not a field", {
  skip_if_no_target()
  lib <- typed_fixture()
  ffi_cdef(lib, "double fx_flex_sum(const struct fx_flex *f);")
  expect_null(type_info(lib, "struct fx_flex")$fields$data)
  # the memory a caller allocates for one, with three elements after it
  n <- ffi_sizeof(lib, "struct fx_flex")
  buf <- ffi_new(lib, sprintf("unsigned char[%d]", n + 3 * 8))
  f <- ffi_cast(buf, "struct fx_flex *")
  f$n <- 3L
  # the elements start at the struct's size, which is a multiple of 8 here
  expect_identical(n %% 8, 0)
  d <- ffi_cast(buf, "double *")
  d[n / 8 + 1:3] <- c(1.5, 2.5, 4)
  # Oracle: the fixture sums f->data[0..n-1] as C lays it out
  expect_identical(lib$fx_flex_sum(f), 8)
})

test_that("a function pointer member is a pointer, and a 2-D array indexes both ways", {
  lib <- typed_fixture()
  expect_identical(type_info(lib, "struct fx_fnptr")$fields$cb$type$text, "void *")
  p <- ffi_new(lib, "struct fx_arr2d", m = 1:6)
  expect_identical(p$m, 1:6)
  expect_identical(ffi_offsetof(lib, "struct fx_arr2d", "m[1][2]"), 10)
  expect_error(ffi_offsetof(lib, "struct fx_arr2d", "m[2][0]"), class = "zuffi_bounds_error")
  expect_error(ffi_offsetof(lib, "struct fx_arr2d", "m[0][3]"), class = "zuffi_bounds_error")
})

test_that("nesting is limited to 256 levels, at 256 and past it", {
  # Limit (assurance.md): a type, a declarator, or an expression nests at
  # most 256 levels, the outermost counting as one.
  lib <- fixture_lib()
  stars <- function(n) sprintf("typedef int %sp%d;", strrep("*", n), n)
  parens <- function(n) sprintf("int %sx%d%s;", strrep("(", n), n, strrep(")", n))
  expr <- function(n) sprintf("#define K%d %s1%s", n, strrep("(", n), strrep(")", n))
  for (make in list(stars, parens, expr)) {
    expect_error(ffi_cdef(lib, make(254)), NA)
    expect_error(ffi_cdef(lib, make(255)), NA)
    expect_error(ffi_cdef(lib, make(256)), class = "zuffi_declare_error")
  }
  # the other framings stop at the limit too, with an error
  body <- function(n) sprintf("struct s%d { %s int x; %s };", n, strrep("struct { ", n), strrep("} m; ", n))
  expect_error(ffi_cdef(lib, body(253)), NA)
  expect_error(ffi_cdef(lib, body(300)), class = "zuffi_declare_error")
  fnptr <- function(n) sprintf("void f%d(%sint%s);", n, strrep("void (*)(", n), strrep(")", n))
  expect_error(ffi_cdef(lib, fnptr(100)), NA)
  expect_error(ffi_cdef(lib, fnptr(300)), class = "zuffi_declare_error")
})

test_that("objects are limited to 2^53 - 1 bytes, at the limit and past it", {
  lib <- fixture_lib()
  ffi_cdef(lib, "struct big1 { char a[9007199254740991]; };")
  expect_identical(ffi_sizeof(lib, "struct big1"), 2^53 - 1)
  expect_error(ffi_cdef(lib, "struct big2 { char a[9007199254740992]; };"), class = "zuffi_declare_error")
  # two members that together pass it
  ffi_cdef(lib, "struct big3 { char a[4503599627370496]; char b[4503599627370495]; };")
  expect_identical(ffi_sizeof(lib, "struct big3"), 2^53 - 1)
  expect_error(ffi_cdef(lib, "struct big4 { char a[4503599627370496]; char b[4503599627370496]; };"), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "struct big5 { int a[2251799813685248]; };"), class = "zuffi_declare_error")
})

test_that("alignment and packing are limited to 2^28, at the limit and past it", {
  lib <- fixture_lib()
  ffi_cdef(lib, "struct al1 { int x; } __attribute__((aligned(268435456)));")
  expect_identical(ffi_sizeof(lib, "struct al1"), 2^28)
  expect_error(ffi_cdef(lib, "struct al2 { int x; } __attribute__((aligned(536870912)));"), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "struct al3 { int x; } __attribute__((aligned(3)));"), class = "zuffi_declare_error")
  ffi_cdef(lib, "#pragma pack(268435456)\nstruct pk1 { char c; int x; };\n#pragma pack()")
  expect_identical(ffi_offsetof(lib, "struct pk1", "x"), 4)
  expect_error(ffi_cdef(lib, "#pragma pack(536870912)\nstruct pk2 { int x; };"), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "typedef float v __attribute__((vector_size(536870912)));"), class = "zuffi_declare_error")
})

test_that("a typedef's own alignment is C's _Alignof, and ffi_new() honours it (#33)", {
  lib <- typed_fixture()
  layout <- compiler_layout()
  types <- c("fx_aligned_int", "fx_named_al", "fx_bare_al", "fx_low_al", "fx_big_al", "fx_big_al_arr")
  for (t in types) {
    row <- layout[layout$name == t, ]
    expect_identical(nrow(row), 1L, info = t)
    # Oracle: the compiler's _Alignof and sizeof (src/fixture/zuffi_fixture.c)
    expect_identical(as.double(type_info(lib, user_type(lib, t))$align), as.double(row$align), info = t)
    expect_identical(ffi_sizeof(lib, t), as.double(row$size), info = t)
    # the memory ffi_new() gives is aligned as C aligns the type, every time
    addrs <- vapply(1:16, function(k) .Call(zuffi_ptr_addr_num, ffi_new(lib, t)), 0)
    expect_identical(addrs %% row$align, rep(0, 16), info = t)
  }
  # the alignment is not part of the type's name: a pointer from either
  # spelling points to the same type
  expect_identical(ptr_info(ffi_new(lib, "fx_named_al"))$type, "struct fx_named_s")
  expect_identical(ptr_info(ffi_new(lib, "struct fx_named_s"))$type, "struct fx_named_s")
  p <- ffi_new(lib, "fx_named_al", d = 2.5)
  expect_identical(ffi_cast(p, "struct fx_named_s *")$d, 2.5)
  # the issue's two typedefs, declared at run time
  ffi_cdef(lib, c(
    "typedef struct named_s { double d; } named_t __attribute__((aligned(32)));",
    "typedef struct { void *p[13]; } ub_t __attribute__((__aligned__));"
  ))
  expect_identical(type_info(lib, user_type(lib, "named_t"))$align, 32)
  expect_identical(type_info(lib, user_type(lib, "ub_t"))$align,
    type_info(lib, user_type(lib, "fx_bare_al"))$align)
})

test_that("an array of a type whose size is not a multiple of its alignment is refused, as C refuses it", {
  lib <- fixture_lib()
  decls <- c(
    "typedef struct { double d; } al32_t __attribute__((aligned(32))); al32_t a1[2];",
    "typedef struct { void *p[13]; } ub2_t __attribute__((aligned(16))); typedef ub2_t ub2_arr[2];",
    "typedef int i16_t __attribute__((aligned(16))); struct ia { char c; i16_t x[2]; };",
    "typedef int i16b_t __attribute__((aligned(16))); void f_ia(i16b_t x[]);"
  )
  for (d in decls) {
    expect_error(ffi_cdef(lib, d), class = "zuffi_declare_error", info = d)
  }
  expect_error(ffi_new(typed_fixture(), "fx_named_al[2]"), class = "zuffi_declare_error")
  # the arrays C allows are laid out (fx_big_al_arr above)
  expect_identical(ffi_sizeof(typed_fixture(), "fx_big_al[2]"), 64)
  # Oracle: this leg's compiler refuses each of them too
  skip_if_no_cc()
  for (d in decls) {
    expect_false(cc_run(d, run = FALSE), info = d)
  }
  expect_true(cc_run(sub("a1[2]", "a1", decls[[1]], fixed = TRUE), run = FALSE))
})
