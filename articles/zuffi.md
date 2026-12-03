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
lib$cos(0)
#> [1] 1
ffi_functions(lib)
#>   name          signature callable reason
#> 1  cos double cos(double)     TRUE   <NA>
```

## Exact or an error

A value that C cannot hold exactly is refused before the call, never
rounded or wrapped. `NA` is an error wherever the C type has no `NA`,
and 64-bit results come back as doubles only when they are exact.

``` r

ffi_cdef(lib, "int abs(int); long labs(long);")
lib$abs(-3L)
#> [1] 3
lib$abs(NA_integer_) # int has no NA
#> Error:
#> ! argument 1 (`a1`) of `abs()` is NA, which C `int` cannot represent
lib$labs(1.5)        # not a whole number
#> Error:
#> ! argument 1 (`a1`) of `labs()` is 1.5, not a whole number in the range of C `long`
```

## Structs and memory

zuffi computes struct layouts for the host ABI, and memory it allocates
is freed by R’s garbage collector.

``` r

ffi_cdef(lib, "typedef struct { int x, y; } pt;")
p <- ffi_new(lib, "pt", x = 1L, y = 2L)
p$x
#> [1] 1
ffi_sizeof(lib, "pt")
#> [1] 8
ffi_offsetof(lib, "pt", "y")
#> [1] 4
```

## Rust crates through UniFFI

A Rust crate annotated for UniFFI loads with the R bindings that
[uniffi-bindgen-r](https://github.com/pedrobtz/uniffi-bindgen-r) writes
beside the library once the crate is built, so R compiles nothing:

``` sh
cargo build --release
uniffi-bindgen-r target/release/libregex_ffi.so  # writes regex_ffi.R
```

Its functions, objects, records and errors arrive as R values. This
chunk needs that crate, so it is not run here:

``` r

re <- uniffi_load("target/release/libregex_ffi.so")
m <- re$Regex_new("[0-9]+")
m$find_all("a1b22c333") # c("1", "22", "333")
```

## Where next

Every function is listed in the
[reference](https://pedrobtz.github.io/zuffi/reference/index.html).
