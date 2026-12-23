# ffi_cdef() (design §4.2): the fixture declared from the text its compiler
# built it from, the round trip of design §8, and how declarations bind.

test_that("the whole fixture is declared from its own header text", {
  skip_if_no_target()
  lib <- typed_fixture()
  ffi_cdef(lib, fixture_header("zuffi_fixture_cdef.h"))
  fns <- ffi_functions(lib)
  # Oracle: the fixture's header, which this compiler checked against the
  # definitions (src/zuffi_test.c includes it after the fixture source)
  declared <- regmatches(
    fixture_header("zuffi_fixture_cdef.h"),
    gregexpr("[A-Za-z_][A-Za-z0-9_]*(?=\\()", fixture_header("zuffi_fixture_cdef.h"), perl = TRUE)
  )[[1]]
  expect_setequal(fns$name, grep("^fx_", declared, value = TRUE))
  expect_gt(nrow(fns), 70)
  # every one is callable but those design §6 does not pass by value, and
  # those the platform or zuint rules out
  expected <- c("fx_union_d", "fx_packed_i", "fx_misc_bool")
  if (.Platform$OS.type != "windows") expected <- c(expected, "fx_set_last_error")
  maybe <- c("fx_int128_xor", "fx_uint128_xor")
  not <- setdiff(fns$name[!fns$callable], maybe)
  expect_setequal(not, expected)
  expect_true(all(!is.na(fns$reason[!fns$callable])))
  expect_identical(lib$fx_pt_sum(list(x = 2L, y = 40L)), 2040L)
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
  expect_identical(lib$fx_format("%ld|%s", ffi_arg(7, "long"), ffi_arg("x", "const char *")), "7|x")
})

test_that("declarations printed from the table read back to the same table", {
  # Oracle: the round trip of design §8. The verbose print holds every
  # layout, value and reason, so equal prints are equal tables.
  lib <- typed_fixture()
  ffi_cdef(lib, fixture_header("zuffi_fixture_cdef.h"))
  text <- cdef_print(lib)
  again <- fixture_lib()
  ffi_cdef(again, text)
  expect_identical(cdef_print(again, verbose = TRUE), cdef_print(lib, verbose = TRUE))
  # and printing is a fixed point
  expect_identical(cdef_print(again), text)
  # every corpus file of the fuzz target, which seeds it
  corpus <- test_path("..", "..", "tools", "fuzz", "corpus")
  skip_if_not(dir.exists(corpus), "the fuzz corpus is not in the installed package")
  for (f in list.files(corpus, pattern = "\\.h$", full.names = TRUE)) {
    one <- fixture_lib()
    ok <- tryCatch(
      {
        ffi_cdef(one, readLines(f, warn = FALSE))
        TRUE
      },
      zuffi_declare_error = function(e) FALSE
    )
    if (!ok) next
    two <- fixture_lib()
    ffi_cdef(two, cdef_print(one))
    expect_identical(cdef_print(two, verbose = TRUE), cdef_print(one, verbose = TRUE), info = basename(f))
  }
})

test_that("a header read twice declares the same things", {
  lib <- typed_fixture()
  before <- cdef_print(lib, verbose = TRUE)
  declare_fixture_types(lib)
  expect_identical(cdef_print(lib, verbose = TRUE), before)
  # a type declared again differently is an error
  expect_error(ffi_cdef(lib, "struct fx_pt { int x; };"), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "typedef long fx_pt;"), class = "zuffi_declare_error")
  expect_identical(cdef_print(lib, verbose = TRUE), before)
})

test_that("a function or constant declared again replaces the earlier one", {
  skip_if_no_target()
  lib <- fixture_lib()
  ffi_cdef(lib, "int fx_sum3(int a, int b, int c);\n#define K 1")
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
  ffi_cdef(lib, "double fx_twice(double x); int fx_sum3(int x, int y, int z);\n#define K 2")
  expect_identical(names(formals(lib$fx_sum3)), c("x", "y", "z"))
  expect_identical(lib$K, 2L)
  expect_identical(ffi_functions(lib)$name, c("fx_twice", "fx_sum3"))
})

test_that("constants bind as R holds them exactly", {
  lib <- fixture_lib()
  ffi_cdef(lib, c(
    "#define I 2147483647",
    "#define BIG 2147483648",
    "#define NEG (-2147483647 - 1)",
    "#define EXACT 9007199254740992",
    "#define INEXACT 9007199254740993",
    "#define EVEN 9007199254740994",
    "#define LMIN (-9223372036854775807LL - 1)",
    "#define TOP 0x8000000000000000ULL",
    "#define TOPLESS 0xfffffffffffffffeULL",
    "enum { E64 = -9223372036854775807LL - 1, E63 = 1LL << 62, ENX = (1LL << 62) + 1 };",
    "#define D 0x1.8p1",
    "#define S \"caf\\xc3\\xa9\"",
    "#define BAD \"\\xff\"",
    "#define NUL \"a\\0b\"",
    "#define C 'A'",
    "enum { E1 = -1, E2 = 1u << 31 };",
    "#define T1 (1 ? 2 : 3)",
    "#define T2 (0 ? 1u : -1)",
    "#define T3 (2 > 1 ? 1.5 : 2)"
  ))
  # C's usual arithmetic conversions: -1 becomes unsigned int
  expect_identical(lib$T1, 2L)
  expect_identical(lib$T2, 4294967295)
  expect_identical(lib$T3, 1.5)
  expect_identical(lib$I, 2147483647L)
  expect_identical(lib$BIG, 2147483648)
  # INT_MIN is NA_integer_ in R, so it is a double
  expect_identical(lib$NEG, -2147483648)
  expect_identical(lib$EXACT, 2^53)
  expect_error(lib$INEXACT, class = "zuffi_range_error")
  # exact means the double holds it, as for a call's 64-bit result, not
  # |x| <= 2^53 (found by test-include-constants.R: LLONG_MIN was refused)
  expect_identical(lib$EVEN, 2^53 + 2)
  expect_identical(lib$LMIN, -2^63)
  expect_identical(lib$TOP, 2^63)
  expect_error(lib$TOPLESS, class = "zuffi_range_error")
  expect_identical(lib$E64, -2^63)
  expect_identical(lib$E63, 2^62)
  expect_error(lib$ENX, class = "zuffi_range_error")
  expect_identical(lib$D, 3)
  expect_identical(lib$S, "caf\u00e9")
  expect_identical(Encoding(lib$S), "UTF-8")
  expect_error(lib$BAD, class = "zuffi_encoding_error")
  expect_error(lib$NUL, class = "zuffi_encoding_error")
  expect_identical(lib$C, 65L)
  expect_identical(lib$E1, -1L)
  expect_identical(lib$E2, 2^31)
  # the constants are in expressions too
  ffi_cdef(lib, "struct k { char a[I - 2147483640]; };")
  expect_identical(ffi_sizeof(lib, "struct k"), 7)
})

test_that("a function declared with () takes no arguments, as (void)", {
  skip_if_no_target()
  lib <- fixture_lib()
  ffi_cdef(lib, "int fx_call_count();")
  expect_identical(formals(lib$fx_call_count), NULL)
  expect_type(lib$fx_call_count(), "integer")
})

test_that("an __asm__ label binds the declaration to that symbol", {
  skip_if_no_target()
  lib <- fixture_lib()
  # the label is the symbol as the object file has it: Apple's tools put
  # an underscore before C names
  label <- if (os_name() == "macos") "_fx_sum3" else "fx_sum3"
  ffi_cdef(lib, sprintf("int my_sum(int a, int b, int c) __asm__(\"%s\");", label))
  expect_identical(lib$my_sum(1L, 2L, 3L), 6L)
  expect_false(exists("fx_sum3", envir = lib, inherits = FALSE))
})

test_that("errno and annotations reach the functions they name", {
  skip_if_no_target()
  lib <- fixture_lib()
  ffi_cdef(lib, "int fx_set_errno(int value);", errno = TRUE)
  lib$fx_set_errno(7L)
  expect_identical(ffi_errno(), 7L)
  ffi_cdef(lib, "void fx_fill_int(int *out, int n);",
    annotate = list(fx_fill_int = list(out = ffi_out(len = "n")))
  )
  expect_identical(lib$fx_fill_int(3L)$out, c(0L, -6L, -10L))
  expect_error(
    ffi_cdef(lib, "int fx_live(void);", annotate = list(fx_nope = list())),
    class = "zuffi_declare_error"
  )
  expect_error(ffi_cdef(lib, "int fx_live(void);", annotate = list(list())), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "int fx_live(void);", annotate = list(fx_live = ffi_in())), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "int x;", errno = NA), class = "zuffi_type_error")
  expect_error(ffi_cdef(lib, NA_character_), class = "zuffi_type_error")
  expect_error(ffi_cdef(lib, character()), class = "zuffi_type_error")
  expect_error(ffi_cdef(list(), "int x;"), class = "zuffi_type_error")
})

test_that("user type text goes through the parser and is cached", {
  lib <- typed_fixture()
  expect_identical(user_type(lib, "fx_pt"), "struct fx_pt")
  expect_identical(user_type(lib, "const fx_pt *"), "const struct fx_pt *")
  expect_identical(user_type(lib, "fx_rgb[2]"), "fx_rgb[2]")
  expect_identical(user_type(lib, "short[2][3]"), "short[2][3]")
  expect_identical(user_type(lib, "int (*)(int)"), "void *")
  expect_identical(user_type(lib, "unsigned"), "unsigned int")
  expect_true(exists("fx_pt", envir = lib_types(lib)$cache))
  # a name unknown now may be declared later, so failures are not cached
  expect_error(ffi_sizeof(lib, "later_t"), class = "zuffi_declare_error")
  ffi_cdef(lib, "typedef short later_t;")
  expect_identical(ffi_sizeof(lib, "later_t"), 2)
  # a type name declares nothing
  expect_error(ffi_sizeof(lib, "struct { int x; }"), class = "zuffi_declare_error")
  expect_error(ffi_sizeof(lib, "int x"), class = "zuffi_declare_error")
})

test_that("a handle prints the functions it declares", {
  lib <- fixture_lib()
  ffi_cdef(lib, "int fx_live(void);\n#define K 3")
  out <- capture.output(print(lib))
  # after the path, int64 and unload lines
  expect_match(out[[4]], "^1 function: fx_live$")
})

test_that("an Apple block pointer makes what holds it incomplete", {
  # macOS headers declare blocks (`^`): read, not called (D12), so that
  # a header holding them can still be read (uv.h, through <dirent.h>)
  lib <- fixture_lib()
  ffi_cdef(lib, c(
    "int zb_scan(const char *dir, int (^select)(const char *));",
    "typedef void (^zb_handler)(int code);",
    "struct zb_holder { int tag; void (^cb)(void); };",
    "struct zb_ptr { int tag; zb_handler *where; };",
    "int zb_plain(int);"
  ))
  fns <- ffi_functions(lib)
  expect_false(fns$callable[fns$name == "zb_scan"])
  expect_match(fns$reason[fns$name == "zb_scan"], "blocks")
  expect_error(lib$zb_scan("x", NULL), "blocks", class = "zuffi_unsupported_error")
  expect_error(ffi_sizeof(lib, "struct zb_holder"), "blocks", class = "zuffi_unsupported_error")
  # a pointer to one is a pointer
  expect_identical(ffi_sizeof(lib, "struct zb_ptr"), 2 * as.double(.Machine$sizeof.pointer))
  # Oracle: the round trip of design §8
  again <- fixture_lib()
  ffi_cdef(again, cdef_print(lib))
  expect_identical(cdef_print(again, verbose = TRUE), cdef_print(lib, verbose = TRUE))
  expect_match(cdef_print(lib), "(^select)", fixed = TRUE)
  # a block must point to a function
  expect_error(ffi_cdef(lib, "int (^zb_bad);"), "function", class = "zuffi_declare_error")
})

test_that("an enum with a fixed underlying type has that type's size and range", {
  lib <- fixture_lib()
  ffi_cdef(lib, c(
    "typedef enum : unsigned char { ZF_A, ZF_B = 200 } zf_small;",
    "enum zf_wide : long long { ZF_W = -1, ZF_X = 4294967296LL };",
    "typedef unsigned short zf_u16;",
    "enum zf_t16 : zf_u16 { ZF_T = 65535 };",
    "enum zf_later : int;",
    "struct zf_uses { zf_small s; enum zf_wide w; enum zf_t16 t; };"
  ))
  # Oracle: C23 6.7.2.2, the enum is its underlying type
  expect_identical(ffi_sizeof(lib, "zf_small"), 1)
  expect_identical(ffi_sizeof(lib, "enum zf_wide"), 8)
  expect_identical(ffi_sizeof(lib, "enum zf_t16"), 2)
  expect_identical(ffi_offsetof(lib, "struct zf_uses", "w"), 8)
  expect_identical(ffi_offsetof(lib, "struct zf_uses", "t"), 16)
  expect_identical(lib$ZF_B, 200L)
  expect_identical(lib$ZF_X, 4294967296)
  again <- fixture_lib()
  ffi_cdef(again, cdef_print(lib))
  expect_identical(cdef_print(again, verbose = TRUE), cdef_print(lib, verbose = TRUE))
  # an enumerator outside the type, at the limits of a byte
  expect_silent(ffi_cdef(lib, "enum zf_s8 : signed char { ZF_LO = -128, ZF_HI = 127 };"))
  expect_error(ffi_cdef(lib, "enum zf_s8b : signed char { ZF_OVER = 128 };"), "fit", class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "enum zf_s8c : signed char { ZF_UNDER = -129 };"), "fit", class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "enum zf_u8 : unsigned char { ZF_NEG = -1 };"), "fit", class = "zuffi_declare_error")
  expect_silent(ffi_cdef(lib, "enum zf_u8b : unsigned char { ZF_255 = 255 };"))
  expect_error(ffi_cdef(lib, "enum zf_u8c : unsigned char { ZF_256 = 256 };"), "fit", class = "zuffi_declare_error")
  # and the type must be an integer type
  expect_error(ffi_cdef(lib, "enum zf_d : double { ZF_D };"), "integer type", class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "enum zf_p : int * { ZF_P };"), "integer type", class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "enum zf_b : _Bool { ZF_BOOL };"), "integer type", class = "zuffi_declare_error")
})

test_that("typeof of a type is that type, and of an expression incomplete", {
  skip_if_no_target()
  # gcc 15's <stddef.h> has `typedef __typeof__(nullptr) nullptr_t;`,
  # which every header that includes it reaches (found on the Linux legs)
  lib <- fixture_lib()
  ffi_cdef(lib, c(
    "typedef __typeof__(nullptr) zt_nullptr;",
    "typedef typeof(int *) zt_intp;",
    "typedef __typeof(struct zt_s { char c; double d; }) zt_s_t;",
    "struct zt_holds { int a; zt_nullptr n; };",
    "int zt_takes(zt_intp p, typeof_unqual(long) x);",
    "zt_nullptr zt_gives(void);"
  ))
  # Oracle: C23 6.7.2.5, typeof of a type names that type
  expect_identical(ffi_sizeof(lib, "zt_intp"), as.double(.Machine$sizeof.pointer))
  expect_identical(ffi_offsetof(lib, "zt_s_t", "d"), 8)
  fns <- ffi_functions(lib)
  expect_true(fns$callable[fns$name == "zt_takes"] || grepl("no symbol", fns$reason[fns$name == "zt_takes"]))
  expect_match(fns$reason[fns$name == "zt_gives"], "typeof")
  expect_error(ffi_sizeof(lib, "struct zt_holds"), "typeof", class = "zuffi_unsupported_error")
  again <- fixture_lib()
  ffi_cdef(again, cdef_print(lib))
  expect_identical(cdef_print(again, verbose = TRUE), cdef_print(lib, verbose = TRUE))
  expect_error(ffi_cdef(lib, "typedef typeof zt_bad;"), "typeof", class = "zuffi_declare_error")
})

test_that("an enum's fixed type defines nothing, and a forward one keeps it", {
  # found by the fuzz target: `enum e : enum e : long long { ... }`
  lib <- fixture_lib()
  expect_error(ffi_cdef(lib, "enum zw : enum zw : long long { ZW_A };"), class = "zuffi_declare_error")
  expect_identical(cdef_print(lib), "")
  ffi_cdef(lib, "enum zw_later : unsigned char;")
  expect_match(cdef_print(lib), "enum zw_later : unsigned char;", fixed = TRUE)
})

test_that("static assertions are checked where zuffi has the layout", {
  # Oracle: C11 6.7.10, a false assertion is an error; one whose sizeof
  # zuffi cannot make (a bit-field's struct, D12) is the compiler's to
  # check, as macOS SDK 26.6's <mach/message.h> asks of uv.h
  lib <- fixture_lib()
  ffi_cdef(lib, c(
    "struct zsa { int a; double b; };",
    "_Static_assert(sizeof(struct zsa) == 16, \"layout\");",
    "struct zsa_in { char c; static_assert(sizeof(int) == 4, \"int\"); int i; };",
    "struct zsa_bits { unsigned a : 24; unsigned b : 8; };",
    "_Static_assert(sizeof(struct zsa_bits) == 4, \"bits\");",
    "_Static_assert(sizeof(struct zsa_bits) == 99, \"not zuffi's to check\");",
    "struct zsa_in2 { static_assert(_Alignof(struct zsa_bits) == 99, \"x\"); int i; };"
  ))
  expect_identical(ffi_sizeof(lib, "struct zsa_in"), 8)
  expect_error(ffi_cdef(lib, "_Static_assert(sizeof(struct zsa) == 15, \"no\");"), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "struct zsa_f { static_assert(sizeof(struct zsa) == 15, \"no\"); int i; };"), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "_Static_assert(0, \"zero\");"), class = "zuffi_declare_error")
  # outside an assertion, the size is still needed and refused
  expect_error(ffi_cdef(lib, "typedef char zsa_arr[sizeof(struct zsa_bits)];"), "bit-field", class = "zuffi_declare_error")
  # and the state after an unchecked assertion does not leak into the next
  expect_error(ffi_cdef(lib, c("_Static_assert(sizeof(struct zsa_bits) == 1, \"\");", "_Static_assert(1 == 2, \"\");")), class = "zuffi_declare_error")
})

test_that("aarch64's builtin vector types are read as unsupported types", {
  # glibc's <bits/math-vector.h> on aarch64 names them (found on the
  # ubuntu-24.04-arm leg): AdvSIMD __Float32x4_t, SVE __SVFloat32_t
  lib <- fixture_lib()
  ffi_cdef(lib, c(
    "typedef __Float32x4_t zv_f32x4;",
    "typedef __SVBool_t zv_svbool;",
    "typedef __Uint8x16_t zv_u8;",
    "zv_f32x4 zv_fn(zv_f32x4 x);",
    "struct zv_holds { int a; __Float64x2_t v; };"
  ))
  fns <- ffi_functions(lib)
  expect_match(fns$reason[fns$name == "zv_fn"], "__Float32x4_t", fixed = TRUE)
  expect_error(ffi_sizeof(lib, "struct zv_holds"), "vector type", class = "zuffi_unsupported_error")
  ffi_cdef(lib, "int zv_sv(zv_svbool *b, zv_svbool v);")
  fns <- ffi_functions(lib)
  expect_match(fns$reason[fns$name == "zv_sv"], "__SVBool_t", fixed = TRUE)
  # names that only look alike are ordinary identifiers
  ffi_cdef(lib, c("typedef int __Float32_t;", "typedef int __Int8x_t;", "typedef int __SV_t;"))
  expect_identical(ffi_sizeof(lib, "__Float32_t"), 4)
  expect_identical(ffi_sizeof(lib, "__Int8x_t"), 4)
  again <- fixture_lib()
  ffi_cdef(again, cdef_print(lib))
  expect_identical(cdef_print(again, verbose = TRUE), cdef_print(lib, verbose = TRUE))
})

test_that("a complex type of an unsupported floating type is unsupported", {
  # gcc 14's <avx512fp16intrin.h> (MinGW's uv.h reaches it):
  # `_mm512_set1_pch (_Float16 _Complex __A)`
  lib <- fixture_lib()
  ffi_cdef(lib, c(
    "int zc16_a(_Float16 _Complex x);",
    "int zc16_b(_Complex _Float16 x);",
    "struct zc16_s { int a; const _Float16 _Complex z; };"
  ))
  fns <- ffi_functions(lib)
  expect_match(fns$reason[fns$name == "zc16_a"], "_Float16 _Complex", fixed = TRUE)
  expect_match(fns$reason[fns$name == "zc16_b"], "_Float16 _Complex", fixed = TRUE)
  expect_error(ffi_sizeof(lib, "struct zc16_s"), "_Float16 _Complex", class = "zuffi_unsupported_error")
  expect_error(ffi_cdef(lib, "int zc16_c(_Float16 int x);"), class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "int zc16_d(_Float16 _Complex _Complex x);"), class = "zuffi_declare_error")
  again <- fixture_lib()
  ffi_cdef(again, cdef_print(lib))
  expect_identical(cdef_print(again, verbose = TRUE), cdef_print(lib, verbose = TRUE))
})

test_that("a tagged struct with no member name is a member only where the compiler says so", {
  # Oracle: the gcc manual, "Unnamed Structure and Union Fields": with
  # -fms-extensions, on by default for Windows targets (Rtools), a tagged
  # definition, a reference to a defined struct or a typedef name with no
  # declarator is an unnamed member; in C11 it declares nothing (found by
  # the layout oracle on objidl.h's _userSTGMEDIUM, through uv.h)
  lib <- fixture_lib()
  ffi_cdef(lib, c(
    "typedef struct { int x; } zms_t;",
    "struct zms_a { struct zms_in { int tymed; void *p; }; void *after; };",
    "struct zms_b { zms_t; int b; };"
  ))
  ms <- .Platform$OS.type == "windows"
  ptr <- as.double(.Machine$sizeof.pointer)
  expect_identical(ffi_offsetof(lib, "struct zms_a", "after"), if (ms) 2 * ptr else 0)
  expect_identical(ffi_sizeof(lib, "struct zms_b"), if (ms) 8 else 4)
  if (ms) expect_identical(ffi_offsetof(lib, "struct zms_a", "tymed"), 0)
})

test_that("declaration text in another encoding is read as UTF-8 in every locale (#75)", {
  rlib <- installed_lib()
  skip_if(is.null(rlib), "zuffi is not installed: run under R CMD check")
  line <- iconv("#define GREETING \"caf\u00e9\"", "UTF-8", "latin1")
  res <- run_child(rlib, c(
    "suppressPackageStartupMessages(library(zuffi))",
    "invisible(Sys.setlocale('LC_ALL', 'C'))",
    sprintf("line <- rawToChar(%s)", deparse1(charToRaw(line))),
    "Encoding(line) <- 'latin1'",
    sprintf("lib <- ffi_dlopen(%s)", deparse1(fixture_path())),
    "ffi_cdef(lib, c('#define ONE 1', line))",
    "cat('bytes:', as.character(charToRaw(lib$GREETING)), '\\n')"
  ))
  expect_identical(res$status, 0L, info = paste(res$output, collapse = "\n"))
  expect_true("bytes: 63 61 66 c3 a9 " %in% res$output, info = paste(res$output, collapse = "\n"))
})

test_that("ffi_functions() and print() list only what is callable as callable (#76)", {
  skip_if_no_target()
  printed <- function(lib) grep("function", utils::capture.output(print(lib)), value = TRUE)
  lib <- fixture_lib()
  ffi_cdef(lib, "int fx_sum3(int a, int b, int c); double fx_twice(double x);")
  expect_identical(ffi_functions(lib)$callable, c(TRUE, TRUE))
  # a constant that replaces a function: the function is gone from both
  ffi_cdef(lib, "#define fx_sum3 3")
  expect_identical(lib$fx_sum3, 3L)
  expect_identical(ffi_functions(lib)$name, "fx_twice")
  expect_identical(printed(lib), "1 function: fx_twice")
  expect_identical(ffi_constants(lib)$name, "fx_sum3")
  # declared again, it is the function once more
  ffi_cdef(lib, "int fx_sum3(int a, int b, int c);")
  expect_identical(ffi_functions(lib)$name, c("fx_twice", "fx_sum3"))
  expect_identical(ffi_constants(lib)$name, character())

  # an owned result whose free function is not declared is not callable
  own <- fixture_lib()
  ffi_cdef(own, "void *fx_alloc(size_t n);", annotate = list(fx_alloc = list(.return = ffi_owned("fx_free"))))
  fns <- ffi_functions(own)
  expect_false(fns$callable[fns$name == "fx_alloc"])
  expect_false(is.na(fns$reason[fns$name == "fx_alloc"]))
  expect_error(own$fx_alloc(8), class = "zuffi_declare_error")
  # nor is one whose free function cannot be called
  ffi_cdef(own, "void fx_free(void *p, int x);")
  fns <- ffi_functions(own)
  expect_false(fns$callable[fns$name == "fx_alloc"])
  expect_error(own$fx_alloc(8), class = "zuffi_declare_error")
  # declared, it is callable
  ffi_cdef(own, "void fx_free(void *p);")
  fns <- ffi_functions(own)
  expect_identical(fns$callable, c(TRUE, TRUE))
  p <- own$fx_alloc(8)
  ffi_free(p)

  # after ffi_close(), nothing is callable, and each says why
  ffi_close(lib)
  fns <- ffi_functions(lib)
  expect_identical(fns$callable, c(FALSE, FALSE))
  expect_false(anyNA(fns$reason))
  expect_error(lib$fx_twice(1), class = "zuffi_closed_error")
})

test_that("a parameter named as a symbol the function body uses does not shadow it (#78)", {
  skip_if_no_target()
  # every name the generated bodies reach, as the C parameter's name
  reserved <- c(
    "zuffi_call", "zuffi_call_var", "zuffi_invoke", "list", "invisible",
    "new_enum", "enum_result"
  )
  for (nm in reserved) {
    lib <- typed_fixture()
    ffi_cdef(lib, sprintf("int fx_sum3(int %s, int b, int c);", nm))
    expect_identical(names(formals(lib$fx_sum3))[[1]], nm)
    expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
    # a function given for it is refused as any other wrong type
    expect_error(lib$fx_sum3(function(...) 1L, 2L, 3L), class = "zuffi_type_error")
    expect_identical(ffi_functions(lib)$callable, TRUE)
    # variadic, an enum result, an out-buffer, a void result
    ffi_cdef(lib, sprintf("const char *fx_format(const char *%s, ...);", nm))
    expect_identical(lib$fx_format("%d", ffi_arg(7L, "int")), "7")
    ffi_cdef(lib, sprintf("enum fx_color fx_color_next(enum fx_color %s);", nm))
    expect_identical(format(lib$fx_color_next("FX_GREEN")), "FX_BLUE")
    ffi_cdef(lib, sprintf("void fx_fill_int(int *out, int %s);", nm),
      annotate = list(fx_fill_int = setNames(list(ffi_out(len = nm)), "out"))
    )
    expect_identical(as.double(lib$fx_fill_int(3L)$out), .Call(zuffi_test_fill, "int", 3L))
    ffi_cdef(lib, sprintf("void fx_free(void *%s);", nm))
    expect_invisible(lib$fx_free(NULL))
  }
})
