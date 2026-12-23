# zuffi: Call C and 'Rust' Libraries from 'R' Without Glue Code

Calls functions in shared libraries that were never built for 'R', with
no wrapper code and no compiler needed to declare and call them.
Functions are declared from their C declarations, or read from a header,
and called through 'libffi'. 'Rust' crates annotated for 'UniFFI' load
with bindings generated when the crate is built. Every conversion
between an 'R' value and a C value is exact or raises an error.

## See also

Useful links:

- <https://pedrobtz.github.io/zuffi/>

- <https://github.com/pedrobtz/zuffi>

- Report bugs at <https://github.com/pedrobtz/zuffi/issues>

## Author

**Maintainer**: Pedro Baltazar <pedrobtz@gmail.com> \[copyright holder\]

Authors:

- Pedro Baltazar <pedrobtz@gmail.com> \[copyright holder\]

Other contributors:

- Anthony Green (libffi, in src/vendor/libffi) \[copyright holder\]

- Red Hat, Inc. (libffi, in src/vendor/libffi) \[copyright holder\]

- Free Software Foundation, Inc. (libffi, in src/vendor/libffi)
  \[copyright holder\]

- Microsoft, Inc. (libffi, in src/vendor/libffi) \[copyright holder\]

- Oracle and/or its affiliates (libffi, in src/vendor/libffi)
  \[copyright holder\]

- Madhavan T. Venkataraman (libffi, in src/vendor/libffi) \[copyright
  holder\]

- Plausible Labs Cooperative, Inc. (libffi, in src/vendor/libffi)
  \[copyright holder\]

- The Written Word, Inc. (libffi, in src/vendor/libffi) \[copyright
  holder\]

- Bo Thorsen (libffi, in src/vendor/libffi) \[copyright holder\]

- ARM Ltd. (libffi, in src/vendor/libffi) \[copyright holder\]

- Doug Lea (dlmalloc, in src/vendor/libffi/src/dlmalloc.c (public
  domain)) \[contributor\]

- libffi contributors (libffi, in src/vendor/libffi; see
  inst/COPYRIGHTS) \[copyright holder\]

- Meta Platforms, Inc. and affiliates (zstd's headers, a test fixture in
  tests/testthat/headers) \[copyright holder\]

- libuv project contributors (libuv's headers, a test fixture in
  tests/testthat/headers) \[copyright holder\]

- Joyent, Inc. and other Node contributors (libuv's headers, a test
  fixture in tests/testthat/headers) \[copyright holder\]

- Niels Provos (libuv's uv/tree.h, a test fixture in
  tests/testthat/headers) \[copyright holder\]
