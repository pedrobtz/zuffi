# What zuffi cannot lay out or call (D12): the declaration succeeds, a
# pointer to it works, and its size, members or a call raise a
# zuffi_unsupported_error that names the reason, which ffi_functions()
# lists too.

test_that("each construct zuffi cannot lay out is declared, and refused at the use", {
  skip_if_no_target()
  lib <- fixture_lib()
  cases <- list(
    `bit-field` = "struct inc_bits { int a : 3; };",
    `_Complex` = "struct inc_complex { _Complex double z; };",
    `_Atomic` = "struct inc_atomic { _Atomic int n; };",
    vector = "struct inc_vector { float v __attribute__((vector_size(16))); };",
    `__float128` = "struct inc_f128 { __float128 q; };"
  )
  for (why in names(cases)) {
    name <- sub("^struct ([a-z_0-9]+).*$", "struct \\1", cases[[why]])
    expect_error(ffi_cdef(lib, cases[[why]]), NA)
    expect_error(ffi_sizeof(lib, name), why, fixed = TRUE, class = "zuffi_unsupported_error")
    expect_error(ffi_new(lib, name), why, fixed = TRUE, class = "zuffi_unsupported_error")
    # a pointer to it works
    expect_identical(ffi_sizeof(lib, paste(name, "*")), ffi_sizeof(lib, "void *"))
  }
  # one such member does not hide the others' declarations
  ffi_cdef(lib, "struct inc_bits; int fx_sum3(int a, int b, int c); struct ok { int x; };")
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
  expect_identical(ffi_sizeof(lib, "struct ok"), 4)
})

test_that("each function zuffi cannot call is declared, listed, and refused at the call", {
  skip_if_no_target()
  lib <- fixture_lib()
  ffi_cdef(lib, "
    double fx_twice(double x);
    long double fx_ld(long double x);
    _Complex double fx_cplx(void);
    int fx_atomic(_Atomic int a);
    struct inc_bits { int a : 3; };
    int fx_bits(struct inc_bits b);
    int fx_pt_sum_ptr(const struct inc_bits *b);
    int fx_body(int x) { return x + 1; }
    union fx_union_v { int i; float f; };
    int fx_union_by_value(union fx_union_v u);
    struct opaque;
    struct opaque fx_opaque(void);
  ")
  fns <- ffi_functions(lib)
  reason <- stats::setNames(fns$reason, fns$name)
  expect_identical(fns$callable, c(TRUE, FALSE, FALSE, FALSE, FALSE, TRUE, FALSE, FALSE, FALSE))
  expect_true(is.na(reason[["fx_twice"]]))
  expect_match(reason[["fx_ld"]], "long double", fixed = TRUE)
  expect_match(reason[["fx_cplx"]], "_Complex", fixed = TRUE)
  expect_match(reason[["fx_atomic"]], "_Atomic", fixed = TRUE)
  expect_match(reason[["fx_bits"]], "bit-field", fixed = TRUE)
  expect_match(reason[["fx_body"]], "body", fixed = TRUE)
  expect_match(reason[["fx_union_by_value"]], "union", fixed = TRUE)
  expect_match(reason[["fx_opaque"]], "struct opaque", fixed = TRUE)
  expect_identical(fns$signature[fns$name == "fx_pt_sum_ptr"], "int fx_pt_sum_ptr(const struct inc_bits *b)")
  for (f in fns$name[!fns$callable]) {
    args <- setdiff(names(formals(lib[[f]])), "...")
    expect_refused(lib, do.call(lib[[f]], rep(list(0L), length(args))), "unsupported")
  }
  # a pointer to an incomplete struct passes
  expect_true(is.na(reason[["fx_pt_sum_ptr"]]))
})

test_that("a parameter with vector_size or mode is declared, and refused at the call", {
  # #42. The attribute on the parameter's specifiers makes it a type zuffi
  # cannot pass (D12): the function is listed with the reason, and the
  # call is refused without calling the library. Oracle for the
  # declarations: the compiler reads each as C.
  lib <- fixture_lib()
  decls <- c(
    "int fx_sum3(int a __attribute__((vector_size(16))), int b, int c);",
    "int fx_sum3(int a, int b __attribute__((mode(DI))), int c);"
  )
  reasons <- c("argument `a`: vector types are not supported", "argument `b`: a type with attribute `mode` is not supported")
  for (k in seq_along(decls)) {
    ffi_cdef(lib, decls[[k]])
    fns <- ffi_functions(lib)
    expect_false(fns$callable[fns$name == "fx_sum3"])
    expect_match(fns$reason[fns$name == "fx_sum3"], reasons[[k]], fixed = TRUE)
    expect_refused(lib, lib$fx_sum3(1L, 2L, 3L), "unsupported")
  }
  # the same function without the attribute is callable again
  ffi_cdef(lib, "int fx_sum3(int a, int b, int c);")
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
  skip_if_no_cc()
  for (d in decls) expect_true(cc_run(d, run = FALSE), info = d)
})

test_that("a function too large to call is declared, and refused at the call", {
  lib <- fixture_lib()
  # libffi takes 255 arguments at most (test-exact.R)
  ffi_cdef(lib, sprintf("int fx_sum3(%s);", paste0("int a", 1:256, collapse = ", ")))
  expect_match(ffi_functions(lib)$reason, "255", fixed = TRUE)
  expect_refused(lib, do.call(lib$fx_sum3, as.list(1:256)), "unsupported")
})
