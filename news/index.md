# Changelog

## zuffi 0.0.0.9000

- [`ffi_dlopen()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md)
  opens a shared library by path or by stem, with each platform’s naming
  and never the working directory;
  [`ffi_dlsym()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md)
  looks up a symbol and
  [`ffi_close()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md)
  unloads the library.

- Calls to scalar C functions through a vendored libffi 3.8.2: every
  integer type, `float`, `double`, `bool` and `const char *`, converted
  exactly or with a classed `zuffi_error`. 64-bit and 128-bit integers
  can arrive as zuint values (`ffi_dlopen(int64 = "zuint")`).

- Variadic functions take typed arguments made with
  [`ffi_arg()`](https://pedrobtz.github.io/zuffi/reference/ffi_arg.md).

- [`ffi_errno()`](https://pedrobtz.github.io/zuffi/reference/ffi_errno.md)
  and
  [`ffi_last_error()`](https://pedrobtz.github.io/zuffi/reference/ffi_errno.md)
  return `errno` and Windows’ `GetLastError()` as the latest declared
  call left them.

- [`zuffi_info()`](https://pedrobtz.github.io/zuffi/reference/zuffi_info.md)
  reports the package and libffi versions and libffi’s target.

- Initial CRAN submission.
