# Variadic calls (design §4.1). The fixture's fx_format() hands its
# arguments to the C library's vsnprintf(); the oracle is R's sprintf(),
# which hands the same values to the C library's snprintf(). A variadic
# argument passed in the wrong register or stack slot (Apple arm64 passes
# them all on the stack) prints as a different value.

test_that("typed variadic arguments reach C as the C library reads them", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_format", "const char *", c(fmt = "const char *"), variadic = TRUE)
  expect_identical(lib$fx_format("plain"), "plain")
  expect_identical(
    lib$fx_format("%d|%s|%.17g", ffi_arg(-7L, "int"), ffi_arg("hé", "const char *"), ffi_arg(0.1, "double")),
    sprintf("%d|%s|%.17g", -7L, "hé", 0.1)
  )
  # long is 32 bits on Windows: its value fits both widths.
  expect_identical(
    lib$fx_format("%ld|%lld|%u|%zu", ffi_arg(-2147483647, "long"), ffi_arg(2^53, "long long"),
      ffi_arg(4294967295, "unsigned int"), ffi_arg(123, "size_t")),
    "-2147483647|9007199254740992|4294967295|123"
  )
})

test_that("more variadic arguments than registers still arrive in order", {
  skip_if_no_target()
  # Sixteen doubles and sixteen ints overflow every ABI's argument
  # registers, so the later ones travel on the stack.
  lib <- fixture_lib()
  fx_declare(lib, "fx_format", "const char *", c(fmt = "const char *"), variadic = TRUE)
  withr::local_seed(20261206)
  d <- stats::rnorm(16) * 10^stats::runif(16, -20, 20)
  i <- sample(-1e6:1e6, 16)
  fmt <- paste(rep("%.17g:%d", 16), collapse = " ")
  args <- unlist(lapply(seq_len(16), function(k) {
    list(ffi_arg(d[[k]], "double"), ffi_arg(i[[k]], "int"))
  }), recursive = FALSE)
  got <- do.call(lib$fx_format, c(list(fmt), args))
  want <- do.call(sprintf, c(list(fmt), as.list(rbind(as.list(d), as.list(i)))))
  expect_identical(got, want)
})

test_that("each call's types make their own interface, cached by type", {
  skip_if_no_target()
  lib <- fixture_lib()
  fx_declare(lib, "fx_format", "const char *", c(fmt = "const char *"), variadic = TRUE)
  for (k in 1:3) {
    expect_identical(lib$fx_format("%d", ffi_arg(k, "int")), sprintf("%d", k))
    expect_identical(lib$fx_format("%.1f", ffi_arg(k + 0.5, "double")), sprintf("%.1f", k + 0.5))
    expect_identical(
      lib$fx_format("%s %d", ffi_arg("x", "const char *"), ffi_arg(k, "int")),
      sprintf("%s %d", "x", k)
    )
  }
})

test_that("an untyped variadic argument is refused before the call", {
  lib <- fixture_lib()
  fx_declare(lib, "fx_format", "const char *", c(fmt = "const char *"), variadic = TRUE)
  expect_refused(lib, lib$fx_format("%d", 1L), "variadic")
  expect_refused(lib, lib$fx_format("%d %d", ffi_arg(1L, "int"), 2L), "variadic")
  expect_refused(lib, lib$fx_format("%d", list(1L, 0L)), "variadic")
  # the variadic argument's value is checked by its type's rules
  expect_refused(lib, lib$fx_format("%d", ffi_arg(1.5, "int")), "type")
  expect_refused(lib, lib$fx_format("%d", ffi_arg(NA_integer_, "int")), "type")
  expect_refused(lib, lib$fx_format("%ld", ffi_arg(2.5, "long long")), "range")
})

test_that("ffi_arg() refuses types C promotes, and names the promoted one", {
  for (type in c("float", "char", "signed char", "unsigned char", "short",
    "unsigned short", "bool", "int8_t", "uint8_t", "int16_t", "uint16_t")) {
    expect_error(ffi_arg(1, type), class = "zuffi_variadic_error")
  }
  expect_error(ffi_arg(1, "no_such_type"), class = "zuffi_declare_error")
  # a struct is a C type, and not one a variadic call takes here
  expect_error(ffi_arg(1, "struct pt"), class = "zuffi_variadic_error")
  expect_error(ffi_arg(1, "void *"), class = "zuffi_variadic_error")
  expect_error(ffi_arg(1, c("int", "int")), class = "zuffi_variadic_error")
  expect_s3_class(ffi_arg(1L, "int"), "zuffi_arg")
  expect_output(print(ffi_arg(1L, "unsigned int")), "<zuffi_arg unsigned int>")
})

test_that("variadic and fixed calls do not cross", {
  lib <- fixture_lib()
  fx_declare(lib, "fx_sum3", "int", c("int", "int", "int"))
  fx_declare(lib, "fx_format", "const char *", c(fmt = "const char *"), variadic = TRUE)
  expect_error(lib$fx_sum3(1L, 2L, 3L, 4L), "unused argument")
  expect_refused(lib, .Call(zuffi_call_var, environment(lib$fx_sum3)$.zuffi_decl, list(1L, 2L, 3L), list()), "variadic")
  expect_refused(lib, .Call(zuffi_call, environment(lib$fx_format)$.zuffi_decl, list("x")), "variadic")
  expect_identical(lib$fx_sum3(1L, 2L, 3L), 6L)
})
