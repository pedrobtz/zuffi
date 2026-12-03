# Get started with zuffi

``` r

library(zuffi)
```

Calling a C library from R usually means writing and compiling a wrapper
for every function. zuffi skips that: you declare a function’s C
signature as text and call it. This page uses the C maths library, which
every system has.

``` r

lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
lib
#> <zuffi_lib> /usr/lib/x86_64-linux-gnu/libm.so.6
#> int64: double
#> 0 functions
```

## Declare, then call

Declarations are C text, the same text you would read in a header, so
you can paste them. Each declared function becomes an R function in the
library handle.

``` r

ffi_cdef(lib, "double cos(double);")
lib$cos(0) # 1
ffi_functions(lib)
```

## Exact or an error

A value that C cannot hold exactly is refused before the call, never
rounded or wrapped. `NA` is an error wherever the C type has no `NA`,
and 64-bit results come back as doubles only when they are exact.

``` r

ffi_cdef(lib, "int abs(int); long labs(long);")
lib$abs(-3L)
lib$abs(NA_integer_) # error: int has no NA
lib$labs(1.5)        # error: not a whole number
```

## Structs and memory

zuffi computes struct layouts for the host ABI, and memory it allocates
is freed by R’s garbage collector.

``` r

ffi_cdef(lib, "typedef struct { int x, y; } pt;")
p <- ffi_new(lib, "pt", x = 1L, y = 2L)
p$x # 1L
ffi_sizeof(lib, "pt")
ffi_offsetof(lib, "pt", "y")
```

## Rust crates through UniFFI

A Rust crate annotated for UniFFI loads with the R bindings that
`uniffi-bindgen-r` generated beside it when the crate was built, so R
compiles nothing. Its objects, records and errors arrive as R values.

``` r

re <- uniffi_load("libregex_ffi.so") # with regex_ffi.R beside it
m <- re$Regex$new("[0-9]+")
m$find_all("a1b22c333") # c("1", "22", "333")
```

## Where next

Every function is listed in the
[reference](https://pedrobtz.github.io/zuffi/reference/index.html).
