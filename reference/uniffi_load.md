# Load a Rust crate built with UniFFI

`uniffi_load()` opens a library built from a Rust crate that uses
[UniFFI](https://mozilla.github.io/uniffi-rs/) 0.33, and evaluates the R
bindings that
[uniffi-bindgen-r](https://github.com/pedrobtz/uniffi-bindgen-r) wrote
for it. It returns the crate's functions: `m$f(x)` calls the crate's
`f()`, and `m$Thing_new()` its object `Thing`'s constructor `new`, whose
result has its methods (`obj$method()`).

## Usage

``` r
uniffi_load(
  path,
  bindings = NULL,
  int64 = c("double", "zuint"),
  unload = FALSE
)
```

## Arguments

- path:

  The library: a path, or any name
  [`ffi_dlopen()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md)
  accepts.

- bindings:

  The bindings' file, or `NULL` for the file beside the library that
  `uniffi-bindgen-r` names after the crate.

- int64:

  How 64-bit integers arrive, as in
  [`ffi_dlopen()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md):
  as doubles when exact, or as zuint's types.

- unload:

  Whether
  [`ffi_close()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md)
  of the library's handle unloads it: `FALSE`, the default, keeps it
  loaded until R exits; `TRUE` lets the system unload it. Passed to
  [`ffi_dlopen()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md).

## Value

An environment of class `uniffi_module`, locked, holding the crate's
functions and constructors. It prints the crate's name, its library, the
contract version, how 64-bit integers arrive, and the functions, objects
and types the bindings describe, a custom type with the type it crosses
as. The library's handle is in it as `.lib`;
[`ffi_close()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md)
refuses it while one of the crate's objects lives. `m$name` and
`m[[name]]` raise a `zuffi_symbol_error` for a name the module does not
bind, where [`exists()`](https://rdrr.io/r/base/exists.html) and
[`get0()`](https://rdrr.io/r/base/exists.html) ask without one.

## Details

Build the crate as a `cdylib` (`cargo build --release`), then run
`uniffi-bindgen-r` on the library, which writes the bindings beside it,
named after the crate. That is where `uniffi_load()` looks by default:
for `target/release/libmy_crate.so`, `target/release/my_crate.R`
(`my_crate.dll` and `my_crate.R` on Windows). Rust and cargo are needed
to build the crate and the bindings, never to load them.

Before anything else is called, the library's UniFFI contract version
and every function's checksum are compared with the ones the bindings
were generated for. A library and bindings from different builds of the
crate refuse to load with a `zuffi_contract_error` naming the functions
that differ, rather than corrupting memory. zuffi reads contract version
33 (UniFFI 0.33) only.

How values cross, which Rust types are supported, and the classed
conditions a Rust error becomes, are in the design, §7.2 and §7.3.
Briefly: records are named lists, flat enums strings, enums with data
lists with a `variant` field, `Option<T>` `NULL` or the value, objects
environments whose Rust side is freed by the garbage collector or at
once by
[`ffi_free()`](https://pedrobtz.github.io/zuffi/reference/zuffi_ptr.md),
and an `Err` a condition of class
`c("<crate>_<Error>", "uniffi_error", "zuffi_error")`. A function that
returns `()` returns `NULL` invisibly. An `Option<Option<T>>` is refused
with a `zuffi_declare_error`, as `None` and `Some(None)` would both be
`NULL`.

A string argument takes a character vector whatever its class, such as
the result of
[`htmltools::HTML()`](https://rstudio.github.io/htmltools/reference/HTML.html)
or [`glue::glue()`](https://glue.tidyverse.org/reference/glue.html), and
passes its strings. A factor is refused: its values are integer codes,
so give [`as.character()`](https://rdrr.io/r/base/character.html) of it.

A `HashMap` arrives as a named list in the order Rust's code iterated
it, which for a `HashMap` is no particular order and may change from one
call to the next. zuffi does not sort it: sort it by name where order
matters, as in `x[order(names(x))]`.

The bindings are R code, evaluated as
[`source()`](https://rdrr.io/r/base/source.html) would: load only files
you trust, as you would only load libraries you trust.

By default the library stays loaded until R exits, even after
[`ffi_close()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md):
a crate that runs an async runtime such as tokio, or any other thread
pool, keeps threads in the library's code that would crash the process
were it unloaded, and many crates keep one in a global. On macOS a
crate's library is never unloaded anyway, since Rust's standard library
uses thread-local variables. `unload = TRUE` lets
[`ffi_close()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md)
unload it, to rebuild the crate and load it again in one R session on
Linux or Windows, for a crate that leaves no thread behind. A library
that is still loaded and whose file has changed since (a rebuild)
refuses to load with a `zuffi_load_error`: restart R. A load that fails
(bindings that do not match, or that raise an error) always gives back
what it loaded, whatever `unload` says. See the Unloading section of
[`ffi_dlopen()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md).

## Examples

``` r
if (FALSE) { # \dontrun{
# Needs a UniFFI crate built with cargo and its bindings generated by
# uniffi-bindgen-r, so it cannot run here.
m <- uniffi_load("target/release/libmy_crate.so")
m$add(1L, 2L)
} # }
```
