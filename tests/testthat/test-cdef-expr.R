# Constant expressions with floating operands, and casts of floating values
# (design §4.2, #42). Oracle: this leg's compiler, printing the same
# #define (compiler_constants(): an integer's value, a floating value's
# bits), and refusing as a constant initializer what C does not evaluate.
# Where C leaves a cast undefined (C11 6.3.1.4, 6.3.1.5) and the compiler
# still gives a value, zuffi refuses it, as every conversion it cannot make
# exactly (D5).

test_that("arithmetic and comparison with a double operand are the compiler's, bit for bit", {
  skip_if_no_cc()
  expect_defines_match(c(
    ZE_MUL = "(1.5 * 2)", ZE_ADD = "(0.1 + 0.2)", ZE_SUB = "(1 - 0.75)", ZE_DIV = "(1.0 / 3)",
    ZE_NEG = "(-3 * 0.5)", ZE_NZERO = "(-0.0)", ZE_INF = "(1e308 * 10)",
    # integer operands converted to double: signed, unsigned, 64-bit
    ZE_U64 = "(18446744073709551615u + 0.5)", ZE_UWRAP = "((2u - 3) * 1.0)",
    ZE_I64 = "(-9223372036854775807LL - 1 + 0.0)",
    # comparisons give int
    ZE_GT = "(0.1 + 0.2 > 0.3)", ZE_LT = "(3 < 2.5)", ZE_LE = "(2.5 <= 2.5)",
    ZE_GE = "(2.5 >= 3)", ZE_EQ = "(0.5 == 0.5)", ZE_NE = "(0.5 != 0.5)",
    ZE_AND = "(0.5 && 2)", ZE_NOT = "(!0.0)", ZE_COND = "(1.5 ? 2 : 3)",
    ZE_CONDF = "(0 ? 1 : 0.25)"
  ))
})

test_that("arithmetic on float operands is float arithmetic, as the compiler's", {
  # C11 6.3.1.8: float with float or with an integer is float, which the
  # supported targets evaluate in float (FLT_EVAL_METHOD 0); with a double
  # it is double
  skip_if_no_cc()
  expect_defines_match(c(
    ZF_ADD = "(0.1f + 0.2f)", ZF_SUB = "(0.3f - 0.1f)", ZF_MUL = "(0.1f * 3)", ZF_DIV = "(1.0f / 3)",
    ZF_CAST = "((float)1 / 3)", ZF_NEG = "(-0.1f * 3)", ZF_DBL = "(0.1f * 3.0)",
    ZF_BIG = "(16777217 + 0.0f)", ZF_LIT = "(16777217.0f)",
    ZF_EQ = "(16777217 == 16777216.0f)", ZF_EQD = "(0.1f == 0.1)", ZF_LT = "(16777216.0f < 16777217)",
    ZF_COND = "(1 ? 16777217 : 0.5f)", ZF_CONDD = "(1 ? 0.1f : 0.5)",
    ZF_INF = "(3e38f * 10)"
  ))
  # a float constant keeps its type in a later expression
  cc <- expect_defines_match(c(ZG_TENTH = "0.1f", ZG_SUM = "(ZG_TENTH + 0.2f)", ZG_WIDE = "(ZG_TENTH + 0.2)"))
  # and in the declarations printed from the table (the round trip of
  # design §8): read back, it still adds as a float
  lib <- fixture_lib()
  ffi_cdef(lib, "#define ZG_TENTH 0.1f")
  again <- fixture_lib()
  ffi_cdef(again, cdef_print(lib))
  ffi_cdef(again, "#define ZG_SUM (ZG_TENTH + 0.2f)")
  expect_constant(again, "ZG_SUM", "f", cc$value[cc$name == "ZG_SUM"], "printed")
})

test_that("casts of a floating value are the compiler's where C defines them", {
  skip_if_no_cc()
  expect_defines_match(c(
    ZC_F38 = "((float)1e38)", ZC_FMAX = "((float)0x1.fffffefffffffp127)",
    ZC_FMIN = "((float)-0x1.fffffefffffffp127)", ZC_FD = "((double)(float)16777217)",
    ZC_FINF = "((float)(1.0 / 0.0))", ZC_FNINF = "((float)(-1.0 / 0.0))",
    ZC_I = "((int)-2.5)", ZC_I2 = "((int)2.9)", ZC_IMAX = "((int)2147483647.9)",
    ZC_IMIN = "((int)-2147483648.9)", ZC_S = "((short)-32768.9)", ZC_UC = "((unsigned char)255.9)",
    ZC_U0 = "((unsigned)-0.5)", ZC_B = "((_Bool)0.5)", ZC_B0 = "((_Bool)0.0)",
    ZC_ULL = "((unsigned long long)1.8e19)", ZC_ULLMAX = "((unsigned long long)18446744073709549568.0)",
    ZC_LL = "((long long)9223372036854774784.0)", ZC_LLMIN = "((long long)-9223372036854775808.0)"
  ))
})

test_that("a cast of a floating value C leaves undefined is refused", {
  lib <- fixture_lib()
  # C11 6.3.1.4: the value truncated toward zero must fit the integer type
  ints <- c(
    "((int)2147483648.0)", "((int)-2147483649.0)", "((short)32768.0)", "((short)-32769.0)",
    "((unsigned char)256.0)", "((signed char)-129.0)", "((unsigned)-1.0)",
    "((unsigned long long)-1.0)", "((long long)9223372036854775808.0)",
    "((long long)-9223372036854777856.0)", "((unsigned long long)18446744073709551616.0)",
    "((int)(0.0 / 0.0))", "((long long)(1.0 / 0.0))"
  )
  for (x in ints) {
    expect_error(ffi_cdef(lib, paste("#define ZR", x)), "does not fit", class = "zuffi_declare_error", info = x)
  }
  # C11 6.3.1.5: a value past float's range. The compiler gives infinity
  # (IEC 60559's overflow), which is not the value
  floats <- c(ZR_OVER = "((float)0x1.ffffffp127)", ZR_UNDER = "((float)-0x1.ffffffp127)", ZR_E39 = "((float)1e39)")
  for (x in floats) {
    expect_error(ffi_cdef(lib, paste("#define ZR", x)), "out of range for `float`", class = "zuffi_declare_error", info = x)
  }
  skip_if_no_cc()
  cc <- compiler_constants(names(floats), sprintf("#define %s %s", names(floats), floats), character())
  expect_identical(cc$value, c("7ff0000000000000", "fff0000000000000", "7ff0000000000000"))
  # nothing was bound
  expect_identical(ffi_constants(lib)$name, character())
})

test_that("a constant with a long double operand is listed as skipped, never bound", {
  # #44 (design §4.2). Oracle: C11 6.3.1.8, a long double operand makes
  # the result long double, which the compiler's _Generic confirms; zuffi
  # binds none of them on any platform, arm64 macOS (where long double is
  # double) included. The double and float beside them stay bound.
  ld <- c(
    ZL_SUM = "(0.1L + 0.2L)", ZL_LIT = "1.0L", ZL_CAST = "((long double)1)",
    ZL_MIX = "(1.0 + 1.0L)", ZL_MAX = "1.18973149535723176502e+4932L", ZL_HEX = "0x1p-3L"
  )
  ok <- c(ZL_D = "1.0", ZL_F = "1.0f")
  lib <- fixture_lib()
  ffi_cdef(lib, sprintf("#define %s %s", c(names(ld), names(ok)), c(ld, ok)))
  cons <- ffi_constants(lib)
  expect_setequal(cons$name, c(names(ld), names(ok)))
  sk <- cons[match(names(ld), cons$name), ]
  expect_true(all(is.na(sk$kind)))
  expect_identical(sk$reason, rep("`long double` is not supported in v0.1.0", length(ld)))
  for (n in names(ld)) expect_false(exists(n, envir = lib, inherits = FALSE), info = n)
  expect_identical(lib$ZL_D, 1)
  expect_identical(lib$ZL_F, 1)
  # a later constant that names a skipped one is not a constant either
  expect_error(ffi_cdef(lib, "#define ZL_REF (ZL_LIT + 1)"), class = "zuffi_declare_error")
  # an integer constant expression with one is an error, with the reason
  expect_error(ffi_cdef(lib, "enum { ZL_E = (int)2.0L };"), "long double", class = "zuffi_declare_error")
  expect_error(ffi_cdef(lib, "struct zl_s { char c[(int)2.0L]; };"), "long double", class = "zuffi_declare_error")
  # the table round-trips: no skipped constant in it
  again <- fixture_lib()
  ffi_cdef(again, cdef_print(lib))
  expect_identical(cdef_print(again, verbose = TRUE), cdef_print(lib, verbose = TRUE))
  # and through ffi_include(), the same
  skip_if_no_cc()
  h <- local_header(sprintf("#define %s %s", c(names(ld), names(ok)), c(ld, ok)), name = "zl.h")
  inc <- include_lib()
  ffi_include(h$header, inc, include = h$include)
  icons <- ffi_constants(inc)
  expect_identical(icons$reason[match(names(ld), icons$name)], rep("`long double` is not supported in v0.1.0", length(ld)))
  expect_identical(inc$ZL_D, 1)
  # the compiler's type for each: long double, and double and float for the controls
  types <- cc_run(c(
    sprintf("#define %s %s", c(names(ld), names(ok)), c(ld, ok)), "#include <stdio.h>",
    "#define T(x) _Generic((x), long double: \"ld\", double: \"d\", float: \"f\", default: \"?\")",
    "int main(void) {", sprintf("  puts(T(%s));", c(names(ld), names(ok))), "  return 0;", "}"
  ))
  expect_identical(types, c(rep("ld", length(ld)), "d", "f"))
})

test_that("an operator that needs integers is refused on a floating operand, as the compiler refuses it", {
  lib <- fixture_lib()
  ops <- c("(1.5 % 2)", "(7 % 2.0)", "(1.5 << 2)", "(2 >> 0.5)", "(1.5 & 2)", "(1.5 | 2)", "(1.5 ^ 2)", "(~1.5)", "(0.5f & 1)")
  for (x in ops) {
    expect_error(ffi_cdef(lib, paste("#define ZR", x)), class = "zuffi_declare_error", info = x)
  }
  expect_identical(ffi_constants(lib)$name, character())
  skip_if_no_cc()
  for (x in ops) {
    expect_false(cc_run(sprintf("static const double zuffi_k = %s;", x), run = FALSE), info = x)
  }
})
