# an error gives its line and column

    Code
      ffi_cdef(lib, "int f(int x;")
    Condition
      Error:
      ! Line 1, column 12: expected `,` or `)` in a parameter list, found `;`.
    Code
      ffi_cdef(lib, "#include <stdio.h>")
    Condition
      Error:
      ! Line 1, column 1: `#include` is a preprocessor directive, and ffi_cdef() does not preprocess: give it preprocessed text, or use ffi_include().
    Code
      ffi_cdef(lib, "#define F(x) (x)")
    Condition
      Error:
      ! Line 1, column 10: `#define F(...)` is a macro with parameters, which ffi_cdef() does not read.
    Code
      ffi_cdef(lib, "#if 1\nint x;\n#endif")
    Condition
      Error:
      ! Line 1, column 1: `#if` is a preprocessor directive, and ffi_cdef() does not preprocess: give it preprocessed text, or use ffi_include().
    Code
      ffi_cdef(lib, "enum e { A = 1 / 0 };")
    Condition
      Error:
      ! Line 1, column 20: division by zero.
    Code
      ffi_cdef(lib, "struct s { int x; int x; };")
    Condition
      Error:
      ! Line 1, column 10: member `x` is declared twice.
    Code
      ffi_cdef(lib, "int a[-1];")
    Condition
      Error:
      ! Line 1, column 7: an array length must not be negative.
    Code
      ffi_cdef(lib, "unknown_t f(void);")
    Condition
      Error:
      ! Line 1, column 1: expected a type, found `unknown_t`.

