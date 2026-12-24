# Open, look into and close a shared library

`ffi_dlopen()` opens a shared library and returns its handle, an
environment into which declarations bind one R function per C function,
so that `lib$f(x)` calls `f`. `ffi_dlsym()` returns the address of a
symbol. `ffi_close()` closes the handle, and unloads the library only if
it was opened with `unload = TRUE`.

## Usage

``` r
ffi_dlopen(
  name,
  version = NULL,
  path = NULL,
  int64 = c("double", "zuint"),
  unload = FALSE
)

ffi_dlsym(lib, symbol)

ffi_close(lib)
```

## Arguments

- name:

  The library: a stem such as `"m"`, a file name, or a path.

- version:

  For a stem, the version to open (`"6"` for `libm.so.6`), or `NULL` for
  the highest found.

- path:

  Directories to search before the system's, or `NULL`.

- int64:

  How 64-bit integer results arrive: `"double"`, as doubles when exact
  and a `zuffi_range_error` when not; or `"zuint"`, as the zuint
  package's `int64` and `uint64` types (design D5). The choice belongs
  to the handle, so a script returns the same types on every machine.

- unload:

  Whether `ffi_close()` unloads the library: `FALSE`, the default, keeps
  it loaded until R exits; `TRUE` lets the system unload it (see
  Unloading). The handle records it and prints it.

- lib:

  A handle from `ffi_dlopen()`.

- symbol:

  The symbol's name.

## Value

`ffi_dlopen()`: the handle, of class `zuffi_lib`. `ffi_dlsym()`: a
borrowed `void *`
[zuffi_ptr](https://pedrobtz.github.io/zuffi/reference/zuffi_ptr.md) to
the symbol, which keeps the library reachable. `ffi_close()`: `lib`,
invisibly.

## Details

A `name` with a path separator, or with a library extension (`.so`,
`.so.6`, `.dylib`, `.dll`, in any case on macOS and Windows), is opened
as given. Anything else is a stem, and `ffi_dlopen("zstd")` looks for
the platform's names one directory at a time, the directories of `path`
first, so a library found there wins over any system one:

- **Linux:** in each directory, `libzstd.so`, then that directory's
  versioned `libzstd.so.<n>` files, highest version first, unless
  `version` pins one. The unversioned name usually exists only where a
  `-dev` package is installed, and some (`libc.so`, often `libm.so`) are
  linker scripts the loader refuses, so the versioned name is the common
  case. The directories are those of `path`, then `LD_LIBRARY_PATH`,
  then the loader's (`/etc/ld.so.conf` and the system directories).

- **macOS:** `libzstd.dylib` (`libzstd.<version>.dylib` with `version`),
  in the directories of `path`, then `DYLD_LIBRARY_PATH`, then
  `DYLD_FALLBACK_LIBRARY_PATH`, then `/usr/local/lib` and `/usr/lib`.
  System libraries live in the dyld shared cache and open by these paths
  though no file exists.

- **Windows:** `zstd.dll`, then `libzstd.dll` (`zstd-<version>.dll` and
  `libzstd-<version>.dll` with `version`), in each directory of `path`
  and then in the system directories.

The working directory is never searched. The handle records the path of
the file that was opened and prints it.

`lib$name` and `lib[[name]]` raise a `zuffi_symbol_error` for a name the
handle does not bind, saying why where zuffi knows: a macro
[`ffi_include()`](https://pedrobtz.github.io/zuffi/reference/ffi_include.md)
skipped, with the reason
[`ffi_constants()`](https://pedrobtz.github.io/zuffi/reference/ffi_constants.md)
lists, or a name given in its `defines`, which is an input and not
bound. [`exists()`](https://rdrr.io/r/base/exists.html) and
[`get0()`](https://rdrr.io/r/base/exists.html) ask without an error. `$`
is a method, so a loop that calls one function many times is faster with
the function taken out first: `f <- lib$f`, then `f(x)` in the loop.

After `ffi_close()`, every function of the handle raises a
`zuffi_closed_error`. `ffi_close()` refuses, with a `zuffi_busy_error`,
while a pointer whose free function is in the library is still owned
(see
[`ffi_own()`](https://pedrobtz.github.io/zuffi/reference/zuffi_ptr.md)):
it collects garbage once first, so a pointer nothing refers to any more
is freed rather than counted (design D11). It also refuses from a
callback's R code while a call into the library has not returned, as
closing would unload the code that call returns into.

## Unloading

By default (`unload = FALSE`) a library stays loaded until R exits:
`ffi_close()` closes the handle but keeps zuffi's reference to the
library, and the garbage collector never unloads one either. A library
that starts threads, registers thread-local destructors or installs exit
handlers crashes the process if its code is unloaded while any of them
can still run, and no handle can know whether it does: a C thread pool,
or a Rust crate on an async runtime such as tokio, keeps worker threads
after the call that started them returns. Many systems rarely unload
anyway: macOS never unloads a library with thread-local variables, glibc
waits while thread-local destructors are pending, and musl never unloads
any. Opening the same file again gives the library already loaded.

`unload = TRUE` makes `ffi_close()` give the reference back, so that the
system may unload the library. Use it to rebuild a C library and load it
again in one R session, on Linux or Windows (where a DLL that stays
loaded cannot be overwritten), and only for a library that leaves no
thread or handler behind.

Callbacks made with `lib` (see
[`ffi_callback()`](https://pedrobtz.github.io/zuffi/reference/ffi_callback.md))
live as long as the library stays loaded, since it may have kept their
addresses: a close releases them only when it leaves the library
unloaded, which needs `unload = TRUE` and no other reference to the
library.

A library that is still loaded is what the system loader returns for its
path, whatever the file holds now. So when the file has changed since it
was loaded (a rebuild), `ffi_dlopen()` refuses it with a
`zuffi_load_error` rather than run the old code: restart R to load the
new file.

## Examples

``` r
lib <- ffi_dlopen(if (.Platform$OS.type == "windows") "ucrtbase" else "m")
lib
#> <zuffi_lib> /usr/lib/x86_64-linux-gnu/libm.so.6
#> int64: double
#> unload: FALSE
#> 0 functions
ffi_dlsym(lib, "cos")
#> <zuffi_ptr void * 0x7f595c18c3a0>
ffi_close(lib)
```
