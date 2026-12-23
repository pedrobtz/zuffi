# zuffi_ptr and memory (design §4.4, §6): ffi_new(), members and elements,
# structs by value and by pointer, ffi_cast() and type tags. The oracle is
# the fixture reading or writing the same memory in C.

test_that("ffi_new() lays out a struct the way C reads it", {
  skip_if_no_target()
  lib <- typed_fixture()
  fx_declare(lib, "fx_pt_sum_ptr", "int", c(p = "const fx_pt *"))
  p <- ffi_new(lib, "fx_pt", x = 12L, y = 34L)
  expect_s3_class(p, "zuffi_ptr")
  expect_identical(ptr_info(p)$own, "r_owned")
  expect_identical(ptr_info(p)$size, ffi_sizeof(lib, "fx_pt"))
  expect_identical(p$x, 12L)
  expect_identical(p$y, 34L)
  expect_identical(lib$fx_pt_sum_ptr(p), as.integer(.Call(zuffi_test_structs, "pt", c(12, 34))))
  p$y <- -5L
  expect_identical(lib$fx_pt_sum_ptr(p), 12L * 1000L - 5L)
  # members left out are zero
  expect_identical(ffi_new(lib, "fx_pt", y = 1L)$x, 0L)
  # memory is aligned for the type, whatever R does with vector data
  a <- ffi_new(lib, "fx_aligned")
  expect_identical(.Call(zuffi_ptr_addr_num, a) %% 16, 0)
})

test_that("C writes through a pointer and R reads what it wrote", {
  skip_if_no_target()
  lib <- typed_fixture()
  fx_declare(lib, "fx_pt_move", "void", c(p = "fx_pt *", dx = "int", dy = "int"))
  p <- ffi_new(lib, "fx_pt", x = 1L, y = 2L)
  lib$fx_pt_move(p, 10L, 20L)
  expect_identical(c(p$x, p$y), c(11L, 22L))
})

test_that("members convert exactly, and a refused write changes nothing", {
  lib <- typed_fixture()
  p <- ffi_new(lib, "fx_padded", c = 1L, d = 2.5, s = 3L)
  expect_error(p$s <- 40000L, class = "zuffi_range_error")
  expect_error(p$s <- NA_integer_, class = "zuffi_type_error")
  expect_error(p$s <- 1.0, class = "zuffi_type_error")
  expect_error(p$s <- 1:2, class = "zuffi_type_error")
  expect_error(p$z <- 1L, class = "zuffi_type_error")
  expect_error(p$z, class = "zuffi_type_error")
  expect_identical(c(p$c, p$s), c(1L, 3L))
  expect_identical(p$d, 2.5)
  # a list that fails on its second member writes neither
  q <- ffi_new(lib, "fx_pt", x = 1L, y = 2L)
  expect_error(`$<-`(ffi_new(lib, "fx_nested"), "p", list(c = 1L, s = 99999L)), class = "zuffi_range_error")
  n <- ffi_new(lib, "fx_nested", p = list(c = 5L, s = 6L))
  expect_error(n$p <- list(c = 7L, s = 99999L), class = "zuffi_range_error")
  expect_identical(n$p$c, 5L)
  expect_error(ffi_new(lib, "fx_pt", 1L, 2L), class = "zuffi_type_error")
  expect_error(ffi_new(lib, "fx_pt", z = 1L), class = "zuffi_type_error")
  expect_error(ffi_new(lib, "int", 1L, 2L), class = "zuffi_type_error")
  expect_error(ffi_new(lib, "fx_obj"), class = "zuffi_unsupported_error")
  expect_error(ffi_new(lib, "void"), class = "zuffi_unsupported_error")
})

test_that("nested structs, arrays and unions read and write in place", {
  skip_if_no_target()
  lib <- typed_fixture()
  fx_declare(lib, "fx_pt_array_sum", "int", c(a = "const fx_pt_array *"))
  n <- ffi_new(lib, "fx_nested", c = 1L, p = list(d = 0.5, s = 7L), a = c(4L, 5L, 6L))
  expect_identical(n$a, c(4L, 5L, 6L))
  expect_identical(n$p$d, 0.5)
  inner <- n$p
  expect_identical(ptr_info(inner)$type, "struct fx_padded")
  expect_identical(ptr_info(inner)$own, "borrowed")
  inner$s <- 8L
  expect_identical(n$p$s, 8L)
  n$a <- c(9L, 8L)
  expect_identical(n$a, c(9L, 8L, 6L))
  expect_error(n$a <- 1:4, class = "zuffi_range_error")
  # an array of structs
  pa <- ffi_new(lib, "fx_pt_array", n = 1000)
  pts <- pa$pts
  expect_identical(ptr_info(pts)$size, 3 * ffi_sizeof(lib, "fx_pt"))
  for (i in 1:3) {
    e <- pts[i]
    e$x <- i
    e$y <- 10L * i
  }
  expect_identical(lib$fx_pt_array_sum(pa), sum((1:3) * 10L + (1:3) * 10L) + 1000L)
  expect_error(pts[4], class = "zuffi_bounds_error")
  # a union holds one member at a time
  u <- ffi_new(lib, "fx_union", d = 1)
  expect_identical(u$d, 1)
  expect_error(ffi_new(lib, "fx_union", c = 1L, d = 2), class = "zuffi_type_error")
  # a struct member set from a pointer to one copies it
  w <- ffi_new(lib, "fx_with_union", u = u)
  expect_identical(w$u$d, 1)
})

test_that("pointer and string members", {
  lib <- typed_fixture()
  m <- ffi_new(lib, "fx_misc", b = TRUE)
  expect_identical(m$b, TRUE)
  expect_null(m$p)
  expect_null(m$s)
  buf <- ffi_new(lib, "char[4]", c(65L, 66L, 0L))
  m$p <- buf
  expect_identical(.Call(zuffi_ptr_addr_num, m$p), .Call(zuffi_ptr_addr_num, buf))
  expect_identical(ffi_string(m$p), "AB")
  m$s <- buf
  expect_identical(m$s, "AB")
  m$s <- NULL
  expect_null(m$s)
  expect_error(m$s <- "text", class = "zuffi_type_error")
  expect_error(m$p <- ffi_new(lib, "int"), class = "zuffi_type_error")
  expect_error(m$ld, class = "zuffi_unsupported_error")
  expect_error(m$ld <- 1, class = "zuffi_unsupported_error")
})

test_that("structs cross by value both ways", {
  skip_if_no_target()
  lib <- typed_fixture()
  fx_declare(lib, "fx_pt_sum", "int", c(p = "fx_pt"))
  fx_declare(lib, "fx_pt_make", "fx_pt", c(x = "int", y = "int"))
  fx_declare(lib, "fx_padded_sum", "double", c(p = "struct fx_padded"))
  expect_identical(lib$fx_pt_sum(list(x = 3L, y = 4L)), as.integer(.Call(zuffi_test_structs, "pt", c(3, 4))))
  expect_identical(lib$fx_padded_sum(list(c = 2L, d = 0.25, s = -3L)), .Call(zuffi_test_structs, "padded", c(2, 0.25, -3)))
  r <- lib$fx_pt_make(-7L, 9L)
  expect_identical(c(r$x, r$y), c(-7L, 9L))
  expect_identical(ptr_info(r)$own, "r_owned")
  expect_identical(lib$fx_pt_sum(r), -7L * 1000L + 9L)
  # the argument is copied: C's changes to its copy never reach R
  p <- ffi_new(lib, "fx_pt", x = 1L, y = 1L)
  lib$fx_pt_sum(p)
  expect_identical(p$x, 1L)
})

test_that("a declared pointer type is checked against the pointer given", {
  lib <- typed_fixture()
  fx_declare(lib, "fx_pt_sum_ptr", "int", c(p = "const fx_pt *"))
  fx_declare(lib, "fx_addr", "uintptr_t", c(p = "const void *"))
  i <- ffi_new(lib, "int")
  expect_refused(lib, lib$fx_pt_sum_ptr(i), "type")
  expect_refused(lib, lib$fx_pt_sum_ptr(ffi_dlsym(lib, "fx_pt_sum")), "type")
  # void * takes any pointer, and ffi_cast() is the explicit way round
  expect_identical(lib$fx_addr(i), .Call(zuffi_ptr_addr_num, i))
  big <- ffi_new(lib, "fx_pt", x = 1L, y = 2L)
  v <- ffi_cast(big, "void *")
  expect_refused(lib, lib$fx_pt_sum_ptr(v), "type")
  expect_identical(lib$fx_pt_sum_ptr(ffi_cast(v, "fx_pt *")), 1002L)
  # struct and typedef names, and const, are one type
  expect_identical(lib$fx_pt_sum_ptr(ffi_cast(v, "struct fx_pt *")), 1002L)
  # NULL is the null pointer
  expect_identical(lib$fx_addr(NULL), 0)
})

test_that("ffi_cast() keeps the address and the known size", {
  lib <- typed_fixture()
  p <- ffi_new(lib, "int[4]", 1:4)
  q <- ffi_cast(p, "unsigned char *")
  expect_identical(.Call(zuffi_ptr_addr_num, q), .Call(zuffi_ptr_addr_num, p))
  expect_identical(ptr_info(q)$size, ptr_info(p)$size)
  expect_identical(ptr_info(q)$type, "unsigned char")
  expect_identical(ptr_info(q)$own, "borrowed")
  expect_identical(ptr_info(ffi_cast(p, "const char *"))$type, "char")
  expect_identical(ptr_info(ffi_cast(p, "char **"))$type, "char *")
  expect_error(ffi_cast(p, "int"), class = "zuffi_type_error")
  expect_error(ffi_cast(p, "fx_pt"), class = "zuffi_type_error")
  expect_error(ffi_cast(1L, "int *"), class = "zuffi_type_error")
  expect_error(ffi_cast(p, "nope *"), class = "zuffi_declare_error")
})

test_that("elements read and write from 1, within the known size", {
  skip_if_no_target()
  lib <- typed_fixture()
  p <- ffi_new(lib, "double[5]", c(1, 2, 3))
  expect_identical(p[], c(1, 2, 3, 0, 0))
  expect_identical(p[2], 2)
  expect_identical(p[c(5, 1)], c(0, 1))
  p[4:5] <- c(40, 50)
  p[c(1, 3)] <- c(10, 30)
  expect_identical(p[], c(10, 2, 30, 40, 50))
  for (bad in list(0, -1, NA_real_, 1.5, Inf, "1")) {
    expect_error(p[bad], class = "zuffi_type_error")
  }
  expect_error(p[1:2] <- 1, class = "zuffi_type_error")
  expect_error(ffi_cast(p, "void *")[1], class = "zuffi_type_error")
  # a pointer from C has no known size: give the indices
  lib2 <- fixture_lib()
  fx_declare(lib2, "fx_alloc", "int *", c(n = "size_t"))
  fx_declare(lib2, "fx_free", "void", c(p = "void *"))
  c_mem <- lib2$fx_alloc(16)
  expect_true(is.na(ptr_info(c_mem)$size))
  expect_error(c_mem[], class = "zuffi_bounds_error")
  c_mem[1:4] <- 1:4
  expect_identical(c_mem[1:4], 1:4)
  lib2$fx_free(c_mem)
})

test_that("pointer results become typed borrowed pointers, NULL when null", {
  skip_if_no_target()
  lib <- typed_fixture()
  fx_declare(lib, "fx_obj_new", "fx_obj *", c(v = "int"))
  fx_declare(lib, "fx_obj_value", "int", c(o = "const fx_obj *"))
  fx_declare(lib, "fx_obj_free", "void", c(o = "fx_obj *"))
  fx_declare(lib, "fx_bytes", "char *", c(which = "int"))
  o <- lib$fx_obj_new(41L)
  expect_identical(ptr_info(o)$type, "struct fx_obj")
  expect_identical(ptr_info(o)$own, "borrowed")
  expect_identical(lib$fx_obj_value(o), 41L)
  expect_output(print(o), "^<zuffi_ptr struct fx_obj \\* (0x)?[0-9a-fA-F]+>$")
  lib$fx_obj_free(o)
  expect_null(lib$fx_bytes(99L))
  expect_error(o$value, class = "zuffi_unsupported_error")
})

test_that("const char * takes a char pointer or NULL as well as a string", {
  skip_if_no_target()
  lib <- typed_fixture()
  fx_declare(lib, "fx_addr", "uintptr_t", c(p = "const char *"))
  expect_identical(lib$fx_addr(NULL), 0)
  b <- ffi_new(lib, "char[2]")
  expect_identical(lib$fx_addr(b), .Call(zuffi_ptr_addr_num, b))
  expect_refused(lib, lib$fx_addr(ffi_new(lib, "int")), "type")
})

test_that("a 128-bit element or member read without zuint is a classed error (#74)", {
  # Oracle: the condition's class, with zuint made unavailable
  # (zuint_available(), the check every zuint value goes through).
  lib <- fixture_lib()
  ffi_cdef(lib, "struct fx_wide { __int128 v; long long n; };")
  p <- ffi_new(lib, "__int128[2]")
  s <- ffi_new(lib, "struct fx_wide")
  local_mocked_bindings(zuint_available = function() FALSE)
  expect_error(p[1], class = "zuffi_unsupported_error")
  expect_error(p[], class = "zuffi_unsupported_error")
  expect_error(s$v, class = "zuffi_unsupported_error")
  # the member beside it still reads
  expect_identical(s$n, 0)
  u <- ffi_new(lib, "unsigned __int128")
  expect_error(u[1], class = "zuffi_unsupported_error")
})

test_that("ffi_new() aligns memory up to 4096 bytes and refuses more (#84)", {
  # Oracle: the address, divisible by the type's alignment every time, and
  # the condition's class past the limit.
  lib <- fixture_lib()
  ffi_cdef(lib, c(
    "struct __attribute__((aligned(2048))) fx_al2048 { char c; };",
    "struct __attribute__((aligned(4096))) fx_al4096 { char c; };",
    "struct __attribute__((aligned(8192))) fx_al8192 { char c; };"
  ))
  for (a in c(2048, 4096)) {
    type <- sprintf("struct fx_al%d", a)
    expect_identical(ffi_sizeof(lib, type), a)
    addrs <- vapply(1:16, function(k) .Call(zuffi_ptr_addr_num, ffi_new(lib, type)), 0)
    expect_identical(addrs %% a, rep(0, 16), info = type)
  }
  expect_error(ffi_new(lib, "struct fx_al8192"), class = "zuffi_range_error")
  # a pointer to one is still declared and passed
  expect_identical(ffi_sizeof(lib, "struct fx_al8192 *"), ffi_sizeof(lib, "void *"))
})
