# zuffi: Call C and Rust Libraries from R Without Glue Code

Calls functions in shared libraries that were never built for 'R', with
no wrapper code and no compiler on the user's machine. Functions are
declared from their C declarations, or read from a header, and called
through 'libffi'. 'Rust' crates annotated for 'UniFFI' load with
bindings generated when the crate is built. Every conversion between an
'R' value and a C value is exact or raises an error.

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

- libffi contributors (libffi, in src/vendor/libffi; see
  inst/COPYRIGHTS) \[copyright holder\]
