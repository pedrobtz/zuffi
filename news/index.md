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

- Pointers are `zuffi_ptr` objects carrying their C type, their size
  when known and who frees them.
  [`ffi_new()`](https://pedrobtz.github.io/zuffi/reference/ffi_new.md)
  allocates C memory R owns; `p$x` and `p[i]` read and write members and
  elements within the known size;
  [`ffi_cast()`](https://pedrobtz.github.io/zuffi/reference/zuffi_ptr.md),
  [`ffi_string()`](https://pedrobtz.github.io/zuffi/reference/zuffi_ptr.md),
  [`ffi_own()`](https://pedrobtz.github.io/zuffi/reference/zuffi_ptr.md)
  and
  [`ffi_free()`](https://pedrobtz.github.io/zuffi/reference/zuffi_ptr.md)
  work on any pointer. A freed pointer is cleared, a forked child frees
  nothing, and
  [`ffi_close()`](https://pedrobtz.github.io/zuffi/reference/ffi_dlopen.md)
  refuses while an owned pointer still needs the library.

- Structs, unions, fixed arrays and nested structs are laid out as the C
  compiler lays them out, `packed`, `aligned` and `#pragma pack`
  included;
  [`ffi_sizeof()`](https://pedrobtz.github.io/zuffi/reference/ffi_sizeof.md)
  and
  [`ffi_offsetof()`](https://pedrobtz.github.io/zuffi/reference/ffi_sizeof.md)
  report the layout. Structs cross by value as arguments and results;
  unions and packed structs do not.

- R vectors pass as C buffers: a `const` pointer reads the vector in
  place, and
  [`ffi_in()`](https://pedrobtz.github.io/zuffi/reference/ffi_in.md),
  [`ffi_out()`](https://pedrobtz.github.io/zuffi/reference/ffi_in.md),
  [`ffi_inout()`](https://pedrobtz.github.io/zuffi/reference/ffi_in.md)
  and
  [`ffi_owned()`](https://pedrobtz.github.io/zuffi/reference/ffi_in.md)
  give other pointers a direction or an owner. Integer buffers are
  always checked for `NA`.

- [`zuffi_info()`](https://pedrobtz.github.io/zuffi/reference/zuffi_info.md)
  reports the package and libffi versions and libffi’s target.

- Initial CRAN submission.
