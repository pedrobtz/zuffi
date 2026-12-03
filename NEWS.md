# zuffi 0.0.0.9000

* `ffi_dlopen()` opens a shared library by path or by stem, with each
  platform's naming and never the working directory; `ffi_dlsym()` looks
  up a symbol and `ffi_close()` unloads the library.
* Calls to scalar C functions through a vendored libffi 3.8.2: every
  integer type, `float`, `double`, `bool` and `const char *`, converted
  exactly or with a classed `zuffi_error`. 64-bit and 128-bit integers can
  arrive as zuint values (`ffi_dlopen(int64 = "zuint")`).
* Variadic functions take typed arguments made with `ffi_arg()`.
* `ffi_errno()` and `ffi_last_error()` return `errno` and Windows'
  `GetLastError()` as the latest declared call left them.
* `zuffi_info()` reports the package and libffi versions and libffi's
  target.

* Initial CRAN submission.
