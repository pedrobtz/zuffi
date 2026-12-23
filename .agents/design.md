# RFC 0083: `zuffi`, C and Rust libraries from R without glue code

Adopted from [RFC 0083](https://github.com/pedrobtz/packages/blob/a86a56f9292044aff61bbba45b85a02b6a129507/rfcs/not-started/0083-zuffi-c-and-rust-libraries-without-glue.md)
on 2026-12-02. This file is the single source of truth for the design; the
RFC is now a pointer here.

- **Status:** Proposed. Each decision in §12 is the maintainer's until
  the package repository records it, except D1, which the maintainer
  settled on 2026-12-01. A design review the same day revised D2, D3,
  D5 and D6, extended D7 and D8, added D9 to D14, moved the Rust path
  ahead of the header path in the roadmap, and listed in §4.9 what it
  could not verify. D2, which picks the header front end, is still the
  decision most worth a second look: it asks `zumir` for a function
  that package does not have. The spike (roadmap Stage 0) is a
  go/no-go.
- **Date:** 2026-12-01.
- **Packages:** `zuffi`, which does not exist yet. There is no
  `pedrobtz/zuffi` repository. On 2026-12-01 PyPI and crates.io had no
  `zuffi`, and crates.io had no `uniffi-bindgen-r`. crandb could not be
  reached from either session that worked on this RFC, so the name must
  still be checked against CRAN before the repository is created.
  `Imports:` none. `Suggests: testthat (>= 3.2.0), zuint, zumir`; the
  roadmap's readiness stage says what CRAN asks of a suggested package. Vendors libffi (MIT). A
  companion Rust crate, `uniffi-bindgen-r`, in its own repository (§7),
  under MPL-2.0 as UniFFI and its Go and C# generators are, so that
  their templates can be adapted. MIT for the package's own code.
- **Source:** written from a design conversation on 2026-12-01 and
  these checks the same day. R prior art: rdyncall 0.10.2 on CRAN
  (published 2026-07-18; dyncall based, signature strings such as
  `"d)d"`, struct and union access, callbacks, and DynPort binding
  files generated ahead of time from headers); RSimpleFFI 1.2.0.90000
  on r-universe, not on CRAN (GPL-3; libffi and S7; experimental header
  parsing that preprocesses with TinyCC through `Rtinycc` and parses
  with tree-sitter's C grammar; libffi vendored on Unix, taken from
  Rtools on Windows); Rtinycc 0.1.17.9000 on GitHub (GPL-3 or later;
  embeds TinyCC and compiles `.Call` wrappers in memory, after cffi's
  API mode and Bun's FFI); omegahat `Rffi` (libffi, GitHub only).
  libffi at `master`: `README.md`, `configure.ac`, `src/closures.c`,
  `include/ffi.h.in`, the x86 and aarch64 `ffitarget.h`, and the
  manual; the latest release is 3.8.2 (2026-11-25). MIR at `master`:
  `c2mir/c2mir.h`, `c2mir/c2mir.c`, `c2mir/mirc.h` and the per-target
  headers. `zumir`'s own `.agents/design.md`, `NEWS.md` and `NAMESPACE`.
  UniFFI at `main`: the README, the changelog, `docs/uniffi-versioning.md`
  and the internals chapters on lifting and lowering, Rust calls and
  object references; the latest release is 0.33.0 (2026-11-20), contract
  version 33 (Kotlin, Swift, Python and Ruby built in; third-party
  bindings for JavaScript, Kotlin Multiplatform, Go, C#, Dart, Java,
  Node and Haskell; none for R). `uniffi-bindgen-go` 0.7.1, built on
  UniFFI 0.31.0, and `uniffi-bindgen-cs` 0.12.0, built on 0.32.0, both
  MPL-2.0. rustdoc's JSON output (`--output-format json`, still
  unstable, tracking issue rust-lang/rust#76578). Nothing has been
  built.

## 1. What zuffi is

`zuffi` lets R call functions in a shared library that was never built
for R, with no C wrapper and no compiler on the user's machine. It has
three layers, each built on the one below:

1. **Calls by declaration.** Open a library, declare a function's C
   signature as text, and call it. libffi makes the call. This is
   Python's `cffi` in ABI mode, and LuaJIT's `ffi.cdef`, for R.
2. **Calls by header.** Point at a header and get every function, struct,
   enum and constant it declares, typed, without writing the
   declarations by hand. This is what Zig's `@cImport` does at compile
   time, done at run time.
3. **Rust crates through UniFFI.** A crate annotated for UniFFI, built as
   a `cdylib`, is loaded with the R bindings that `uniffi-bindgen-r`
   generated when the crate was built. Its objects, records, enums,
   `Result`s and strings arrive as R values. R never compiles anything.

```r
sq <- ffi_dlopen("sqlite3")
ffi_cdef(sq, "const char *sqlite3_libversion(void);")
sq$sqlite3_libversion()                     # "3.47.2"

z <- ffi_include("zstd.h", lib = "zstd")    # every declaration in the header
z$ZSTD_versionNumber()
z$ZSTD_compressBound(1e6)

re <- uniffi_load("libregex_ffi.so")        # with regex_ffi.R beside it
m <- re$Regex$new("[0-9]+")
m$find_all("a1b22c333")                     # c("1", "22", "333")
```

The one-line statement that governs every decision below:

> **Declare it, then call it; and say exactly what was lost on the
> way.**

The second half matters because FFI is where R silently loses
information. An `int64_t` above 2^53 rounds, an `NA` turns into
`INT_MIN`, a `char *` that is not UTF-8 gets mangled. `zuffi` converts
exactly or raises an error, like `zuarrow` (RFC 0041).

### 1.1 What zuffi is not

- **Not a sandbox.** A wrong declaration, a freed pointer or a callback
  with the wrong signature crashes R, as it would from `.Call()`.
  `zuffi` checks what it can know (types, lengths, `NA`, encodings,
  pointers it freed itself), and says in its documentation that the
  rest is the user's responsibility.
- **Not checked against the library.** A compiled library carries no
  types, so nothing compares a declaration with the code it describes.
  This is the known weakness of cffi's ABI mode. §13 has the route that
  closes it.
- **Not a compiler.** Calling a `static inline` function or expanding a
  function-like macro needs code to be generated. That is `zumir`'s job
  (RFC 0073), and §13 says how the two would meet.
- **Not a way to load arbitrary Rust crates.** Rust has no stable ABI.
  Only crates that export a C ABI (layer 1 or 2) or carry UniFFI
  annotations (layer 3) are in scope. §13 covers the general case.
- **Not a package-building tool in v0.1.0.** Generating a standalone R
  package from a header, as RSimpleFFI does, is later work (§13).

### 1.2 Where it sits among R packages

- **`.C()` and `.Call()`** in base R need a compiled wrapper for every
  function.
- **`inline`, `Rcpp::cppFunction()`, `cpp11`, `rextendr::rust_source()`**
  compile wrappers at run time and need the system toolchain.
- **`extendr` and `savvy`** compile Rust into an R package. They are the
  tools for writing a package in Rust, and need cargo at install time.
  Neither loads a crate that is already built.
- **`rdyncall`** (CRAN 0.10.2) calls with signature strings over
  dyncall, and has struct and union access, callbacks, and DynPort
  files that describe a library's bindings. The DynPort files are made
  ahead of time from headers; nothing reads a header at run time, and
  its `"ii)i"` signatures are terse rather than C.
- **`RSimpleFFI`** (r-universe, GPL-3) is the closest prior art: libffi,
  S7 types, structs, unions, callbacks, and an experimental header
  generator that already needs no system toolchain, because TinyCC
  preprocesses. It links the libffi that Rtools ships on Windows,
  returns 64-bit integers as doubles that lose precision above 2^53,
  converts with C's wrap-around rules, and describes its header output
  as needing review.
- **`Rtinycc`** (GitHub, GPL-3 or later) takes the other road: it
  embeds TinyCC and compiles a `.Call` wrapper per function in memory,
  so the compiler computes layouts and makes the call. No libffi, no
  system toolchain, and TinyCC's LGPL.
- **`Rffi`** (omegahat) began the libffi route in 2010 and is on GitHub
  only.

What `zuffi` adds, in the order of how new it is:

1. **A Rust path with nothing compiled on the R side.** UniFFI ships
   four language backends and its README lists third-party ones for
   eight more. None is R, and crates.io has no `uniffi-bindgen-r`.
2. **Exact-or-error conversion.** Every package above converts as C
   does. None refuses a lossy value.
3. **One permissive licence and one libffi.** MIT throughout, and the
   same vendored libffi version on every platform, Windows included.
4. **A header path that fails loudly.** Reading headers without a
   toolchain is not new; RSimpleFFI does it. What differs is that a
   construct `zuffi` cannot lay out is marked as such and refused at
   the point of use (D12), not guessed.

### 1.3 What other FFIs taught this design

| Source | Lesson | Where it lands |
| --- | --- | --- |
| Python `cffi` | declarations as C text; ABI mode trusts them, API mode has a compiler check them | D4; §1.1; §13 |
| Python `ctypes` | `errno` kept in a private copy; library names resolved through sonames; libraries never unloaded by the collector | §4.6, §4.7, D11 |
| LuaJIT FFI | type strings parsed once and cached; finalisers attached to pointers; strings read with an explicit length; callbacks documented as slow and scarce | §4.2, §4.4, §4.5 |
| Julia `ccall` | conversion and taking a pointer are separate steps, and every temporary stays rooted for the whole call | §4.1 |
| cpp11 | `R_UnwindProtect()` and `R_ContinueUnwind()` carry an R jump over frames that must not be jumped | §4.5, D13 |
| Bun FFI, `Rtinycc` | an embedded compiler can emit one stub per signature | §13 |
| `zumir` | MIR prototypes do not keep parameter kinds or `const`, so it reads signatures from preprocessed text | D2 |

## 2. Scope

In v0.1.0:

- **Vendored libffi**, 3.8.2 or later, on every r-actions leg, Windows
  included (D3).
- **Libraries**: `ffi_dlopen()` with platform-aware name lookup (§4.7),
  `ffi_dlsym()`, and explicit `ffi_close()`.
- **Types**: the C scalar types, pointers, fixed-size arrays, structs
  (with `packed` and `aligned`), unions, enums, function pointers and
  `typedef`s, with layout computed for the host ABI and checkable with
  `ffi_sizeof()` and `ffi_offsetof()`.
- **Structs by value**, as arguments and results, for structs made of
  scalars, pointers, fixed arrays and nested structs of that kind. The
  Rust path depends on this (§7.1).
- **Declarations**: `ffi_cdef()` parses C declarations (§4.2).
- **Headers**: `ffi_include()` preprocesses and parses a header (§4.3),
  with whichever preprocessor the machine has (D2).
- **Memory**: `ffi_new()`, `ffi_cast()`, `ffi_free()`, typed buffers
  that wrap R vectors without copying where the layout allows, and
  ownership marks that decide who frees what (§4.4).
- **Callbacks**: R functions as C function pointers, called on R's main
  thread (§4.5).
- **Variadic calls** with every variadic argument typed at the call
  (§4.1).
- **`errno`** and, on Windows, `GetLastError()`, captured on request
  (§4.6).
- **UniFFI**: the R runtime half of the UniFFI contract (§7) and the
  first release of `uniffi-bindgen-r`.

Out of v0.1.0 (§13 and §6): bit-fields; unions and packed structs
passed by value; `long double`, `_Complex` and vector types passed by
value; `static inline` functions and function-like macros; callbacks
from other threads; UniFFI callback interfaces, foreign traits and
async functions; generating packages from headers; a Python package;
and loading crates without UniFFI.

The review cut `long double` by value, bit-fields and guessed variadic
types from the first draft's scope, and added by-value structs, which
the first draft deferred although layer 3 cannot work without them.

## 3. Position in the `zu*` family

| | zuffi |
| --- | --- |
| Role | tool, and runtime for generated bindings |
| R prefix | `ffi_`, plus `uniffi_load()` |
| Info function | `zuffi_info()` |
| Root condition class | `zuffi_error` |
| Public C prefix | `zuffi_` |
| From C | not in v0.1.0 |
| Hides symbols | yes; libffi's symbols are hidden |
| Vendored code | libffi (MIT) |
| Language | en-GB |

**Family links.**

- **`zumir`** (RFC 0073): its repository exists and its spike passed on
  2026-11-13. Its vendored `c2mir` has the C11 preprocessor that
  `ffi_include()` wants (D2), but `zumir` builds it with file includes
  switched off and exports no preprocessing function, so this RFC asks
  for one (§4.3). Later, `zumir` could compile a stub per signature
  (§13).
- **`zuint`** (RFC 0009): `int64_t`, `uint64_t` and `__int128` values
  are accepted as its types, and returned as its types from a library
  opened with `int64 = "zuint"`. Otherwise 64-bit results are doubles
  when exact and an error when not (D5).
- **`zuutf`** (RFC 0024): string conversion follows its rules: `char *`
  is taken as UTF-8 and validated, and anything else is declared
  (`ffi_string(x, encoding = "latin1")`) or kept as raw bytes.
- **`zuarrow`** (RFC 0041): the exact-or-error rule comes from there,
  and its columns are the natural bulk lane into C and Rust (§13).

## 4. Architecture

### 4.1 The call path

A library handle is an environment. `ffi_cdef()` and `ffi_include()`
bind one R closure per function into it, so `lib$f` is a variable
lookup with no `$` method in the way. Each closure holds an external
pointer to a prepared `ffi_cif` and a conversion plan: one entry per
argument and one for the return value, each naming an R type, a C type
and a converter. A call:

*Amended 2026-12-23 (#107): `zuffi_lib` and `uniffi_module` have `$`
and `[[` methods after all. Each returns the binding through
`.subset2()`, so an active binding (a constant) still raises its own
error, and raises a `zuffi_symbol_error` where an environment would give
`NULL`: a misspelt name was `NULL`, and calling it "attempt to apply
non-function". The message gives the reason ffi_constants() records for
a macro ffi_include() skipped, says that a `defines` name is an input,
or says the handle binds no such name. `exists()` and `get0()` still ask
without an error. The method costs a dispatch per lookup, so the
documentation advises taking `f <- lib$f` out of a hot loop. Binding
`defines` names is left for 0.1.x.*

*Decided 2026-12-23 (#78): the closure's formals are the C parameter
names, so its body reaches what it calls (`.Call`'s routine, `list`,
`invisible`, the enum and buffer helpers) through namespace aliases
whose names start with a dot (`.zuffi_call`, `.zuffi_list`, ...). No
argument has such a name: a C name with a leading dot is already
replaced by `a1`, `a2`, ..., and UniFFI bindings that give one are a
`zuffi_declare_error`. Renaming the internals, rather than refusing
parameter names, keeps every C header's names usable.*

1. checks each argument's R type, length, range and `NA` status against
   the plan, in C, before anything native runs. Everything that can
   fail or allocate happens here, including materialising an ALTREP
   vector;
2. converts into a stack-allocated argument block. An R vector given
   for a `const T *` of matching element type is passed by address, not
   copied. Every converted value stays protected until the call
   returns. A pointer into an R vector is good for the call only, and
   the documentation says a library must not keep one;
3. calls `ffi_call()`, or libffi's reusable call plan where the spike
   shows it is faster;
4. if a callback left an R jump pending (§4.5), frees the call's
   temporaries and continues the jump;
5. converts the return value and any `out` arguments back to R.

Preparing the `cif` happens once per declaration, not per call.

**Variadic functions** are the exception. libffi requires
`ffi_prep_cif_var()` for them, and on Apple arm64 variadic arguments
are passed differently from named ones, so a fixed `cif` gives garbage
there. Each variadic argument is typed at the call,
`lib$printf("%ld\n", ffi_arg(3, "long"))`, and the `cif` is cached per
tuple of types. An untyped variadic argument is an error: guessing
`int` for an R integer is wrong wherever the callee reads a `long`.

**Structs by value.** A struct of scalars, pointers, fixed arrays and
nested structs of that kind is described to libffi member by member
and passed or returned by value. libffi has no way to say "union",
"packed" or "bit-field", so those aggregates are refused by value in
v0.1.0 and work through pointers.

**Vectors as buffers.** An R vector is a value. Giving one for a
non-`const` `T *` is an error unless the parameter has a direction
(`ffi_out()`, `ffi_inout()`, §4.3): writing into it in place would
change every binding that shares it, and copying in without copying
out would lose the result silently. Double vectors pass unscanned,
because `NA_real_` is a NaN and C receives a NaN. Integer and logical
vectors are scanned for `NA` first, which is linear in the length (§9,
Q6).

### 4.2 Declarations: `ffi_cdef()`

`ffi_cdef()` accepts C declarations without bodies: functions,
`struct`, `union`, `enum`, `typedef`, declarators of any depth, and
`#define NAME constant` for integer, floating and string constants. It
evaluates integer constant expressions, including `sizeof` and casts,
in array bounds and enumerators. It does not preprocess. A hand-written
parser in C reads declarations into `zuffi`'s type table, which is per
library handle so that two libraries can each define `struct config`.
Parsed types are cached, so `ffi_cast(p, "int *")` parses once.

What the parser does with compiler extensions:

- **Honoured:** `__attribute__((packed))`, `aligned(n)` and
  `#pragma pack`, which change layout; and `__asm__("name")` labels,
  which change the symbol a declaration binds to, as glibc's headers
  do.
- **Parsed and ignored:** every other attribute, `__declspec`,
  calling-convention keywords (the supported targets have one
  convention each), `__extension__`, `_Noreturn`, `inline` and the
  qualifiers.
- **Skipped:** a function body. The function is recorded as declared
  but not callable.

**Unsupported is not fatal (D12).** A type or function that uses
something `zuffi` cannot lay out or call (a bit-field, `_Complex`,
`_Atomic`, a vector type, `long double` by value) is recorded as
incomplete, with the reason. A pointer to it works. `ffi_sizeof()`,
field access, or a call raises a `zuffi_error` that gives the reason,
and `ffi_functions()` lists it. One such type somewhere in a header
does not make the header unusable.

This parser is the always-available path. It needs no other package,
and the generated UniFFI bindings declare their scaffolding functions
through it (§7).

Decided 2026-12-03 (Stage 4, #6), all (C):

- **Arguments.** `ffi_cdef(lib, text, errno = FALSE, annotate = list())`
  returns `lib` invisibly. `text` may be several strings, joined by
  newlines. `annotate` is named by function and then, as for one
  declaration, by argument and `.return` (§4.3's `annotate`, which
  §5's listing of `ffi_cdef()` leaves out).
- **All or nothing.** The parser reads into a copy of the handle's
  table, and the bindings are made with a journal, so an error, in
  the text or while binding (an annotation that does not fit), leaves
  the handle exactly as it was. Errors are `zuffi_declare_error` with
  "Line L, column C" and `line` and `column` fields; columns count
  bytes from 1, a tab as one.
- **Declared again.** A function or `#define` declared again replaces
  the earlier one, as a header's later declaration would. A struct,
  union, enum or typedef declared again must be the same type, as a
  header read twice declares it; otherwise it is an error. An
  enumerator may be repeated with the same value.
- **`()` is `(void)`.** A function declared with an empty parameter
  list takes no arguments, as in C23, rather than any arguments.
- **Constants.** Each enumerator and `#define` constant is bound into
  the handle: an integer when R's integers hold it, a double when a
  double holds it exactly (so `INT_MIN`, `NA_integer_` in R, is a
  double), a string for a string constant. One R cannot hold exactly
  (an integer past 2^53, a string that is not UTF-8 or holds a NUL) is
  an active binding that raises a `range` or `encoding` error when
  read. Enumerator values beyond the range of `long long` are a
  declaration error.
  *Decided 2026-12-05 (#44): a `#define` with a `long double` operand
  (a literal with an `L` suffix, or a cast to `long double`, whose
  result C11 6.3.1.8 makes `long double` or computes from one) is not
  bound on any platform. `ffi_constants()` lists it as skipped
  (`kind` `NA`) with the reason "`long double` is not supported in
  v0.1.0", from `ffi_cdef()` as from `ffi_include()`. It is never
  rounded, refused only when inexact, or computed in `long double`.
  Reason: D5 keeps float rounding and `NA_real_` as its only
  exceptions, and a header gives the same constants on every platform,
  arm64 macOS (where `long double` is `double`) included. An array
  length, enumerator or other integer constant with such an operand is
  a declaration error with the same reason. Matches `long double` out
  of v0.1.0 by value (§4.1, §6).*
- **Pointers to functions and arrays** are `void *` until Stage 7 makes
  callables of them; a function type itself has no size. *Stage 7
  (§4.5): they stay `void *`; `ffi_cast()` to a pointer-to-function
  type makes a callable.*
- **Anonymous members** are flattened into their struct, so their
  members are reached by name (`p$d` for `struct { union { int i;
  double d; }; }`); a struct that holds an anonymous union is not
  passed by value. A flexible array member or a zero-length array
  adds no size and is not a field.
- **A typedef's own `aligned`** changes the layout of the structs that
  hold it, as the compiler's does, but not `ffi_new()` of the typedef
  alone, which allocates at the underlying type's alignment.
  *Decided 2026-12-04 (#33): reversed at the maintainer's request (M).
  The typedef's alignment is the type's, C's `_Alignof`, raised or (as
  GCC allows on a typedef) lowered, and `ffi_new()` allocates at it;
  its size is unchanged. The type keeps its name: a pointer from
  `ffi_new()` of the typedef points to the type it names, so the two
  spellings stay one pointee. An array whose element size is not a
  multiple of the element's alignment, which only such a typedef
  makes, is a declaration error, as gcc and clang refuse it (C).*
- **Enums.** An enum is its underlying scalar, chosen by the compiler's
  rule (int, unsigned int, or a 64-bit type; the smallest type for
  `packed`). Results and members read as an integer (a double where
  the value does not fit one) of class `zuffi_enum`; arguments and
  members take an integer or an enumerator's name. A value prints as
  every enumerator with that value (`A = B`), else as the single-bit
  enumerators that make it up (`A | C`), else as the number.
- **Names.** User type text (`ffi_new()`, `ffi_sizeof()`,
  `ffi_offsetof()`, `ffi_cast()`, `ffi_arg()`) is read by the same
  parser against the handle's declarations and cached per handle;
  only text that parsed is cached. An `__asm__` label is the symbol
  as the object file names it, so on macOS its leading underscore is
  dropped before the lookup.
- **`ffi_functions(lib)`** is a data frame of `name`, `signature`,
  `callable` and `reason`, in the order declared. A function with more
  than 255 arguments is declared and not callable, with the reason
  (D12), rather than an error.
  *Decided 2026-12-23 (#76): `callable` is what a call would do now. A
  function a later constant replaced is not listed (as `ffi_constants()`
  leaves out a constant a later function replaced); one whose
  `ffi_owned()` free function is not declared, or cannot free, and every
  function of a closed handle is listed not callable, with the reason,
  rather than refused at declaration, because the free function may be
  declared later.*
- **Limits.** A type, declarator or expression nests at most 256
  levels, the outermost counting as one; an object is at most 2^53 - 1
  bytes, so every size and offset is exact in a double; an alignment,
  packing or vector size is a power of two at most 2^28.
- **The parser** is C11 with no R (`src/zuffi_cdef.c`), so the fuzz
  target links it alone; its table holds indices, not pointers, so a
  copy is one `memcpy` per array.

### 4.3 Headers: `ffi_include()`

Real headers need a preprocessor. They `#include` other headers, guard
on platform macros, and hide declarations behind `#ifdef`s.
`ffi_include()` works in two steps, and only the first needs anything
outside `zuffi`:

1. **Preprocess** the header into one translation unit of declarations.
2. **Parse** that text with the `ffi_cdef()` parser (§4.2).

Candidates for step 1:

| Preprocessor | Needs | Notes |
| --- | --- | --- |
| `zumir`'s `c2mir` in preprocess-only mode | `zumir`, with a new function | no toolchain; MIT; drops `#pragma`; defines neither `__GNUC__` nor `__MACH__`; not on Windows (below) |
| the system compiler, `cc -E` | a toolchain, found as `R CMD config CC` | exact for that compiler; the oracle in §8 |
| none | nothing | the user gives `ffi_cdef()` text preprocessed elsewhere |
| TinyCC, as `Rtinycc` | another package | the RSimpleFFI route; TinyCC is LGPL, `Rtinycc` GPL |

This RFC takes `c2mir` first and the system compiler second on Linux
and macOS, and the system compiler only on Windows (D2, D15).
`preprocessor = "auto"` uses `zumir` when it is installed and offers
the function, then the system compiler, and otherwise raises an error
that names both. On Windows it goes straight to the system compiler,
which is Rtools' gcc; without Rtools the error says so.

*Decided 2026-12-04 (Stage 8, C): `c2mir` waits. The only `zumir`
release, 0.1.0 (CRAN has none), exports `cfunction()`, `mir_compile()`,
`mir_function()`, `zumir_tier()` and `zumir_info()`, and no
preprocessing function, so v0.1.0's `"auto"` is the system compiler,
and its error without one names both preprocessors (roadmap, After
0.1.0). `preprocessor` takes `"auto"` and `"cc"`; `"c2mir"` arrives with
the route. `lib` takes a handle or what `ffi_dlopen()` takes. The
compiler runs with its arguments in a response file (`@file`, which gcc
and clang read alike), and `defines` are written as `#define` lines at
the top of the unit it preprocesses, so that no shell quotes a value. A
failure is a `zuffi_preprocess_error`: a header it could not find is
named; any other failure gives the compiler's first error. A
declaration the parser refuses is placed in its file and line through
the line markers.*

*Decided 2026-12-23 (#75): the preprocessor's output is read as UTF-8
bytes, not in the session's encoding, and output that is not valid
UTF-8 is a `zuffi_encoding_error`, so a header gives the same constants
in every locale, and a Latin-1 one fails instead of being half read.*

**Why not `c2mir` on Windows.** The spike (2026-12-02, question 4) ran
upstream `c2mir` over `sqlite3.h`, `zstd.h` and `uv.h` on every leg.
Under MinGW, any header that reaches `<windows.h>` fails: `vadefs.h`
stops at `#error` unless `__GNUC__` is defined; with it,
`intrin-impl.h`'s `#if __INTRINSIC_PROLOG(...)` expands to `defined`,
which gcc accepts and `c2mir` rejects; and `winnt.h` then includes gcc's
private `x86intrin.h`. `sqlite3.h` and `zstd.h`, which include no
hosted header, pass there too, but a route that works only for such
headers is not worth a second code path.

**Why `c2mir` only preprocesses.** The first draft had `ffi_include()`
walk `c2mir`'s parsed declarations. `c2mir.h` exports one entry point,
`c2mir_compile()`, and no declaration API. The MIR module it produces
has lost field names, `typedef`s, enums and `const`; `zumir` found the
same and reads `cfunction()` signatures from preprocessed text (its
D30). `c2mir.c` parses `__attribute__` and has no handling for
`packed` or `aligned`, so its own layout of a packed struct is the
unpacked one. Preprocess-only is a public option (`prepro_only_p`). So
one parser and one layout engine, `zuffi`'s, serve three
interchangeable preprocessors.

**What this asks of `zumir`.** One exported R function that takes a
header path, include directories and macro definitions and returns
preprocessed text. No `LinkingTo`, and no C interface between the two
packages. `zumir` 0.1.0 cannot provide it as built: it compiles
`c2mir` with `C2MIR_NO_FILE_INCLUDES`, so that `cfunction()` reads no
file (its D5). The new function needs file includes behind a run-time
switch or an include-resolver callback, `#pragma pack` lines kept in
the output, and `__MACH__` defined on Apple, as Apple's compilers do:
without it `uv/darwin.h` skips `<mach/mach.h>` and `uv_sem_t` comes out
as the wrong type (spike, question 4). That change belongs in
`zumir`'s design document.

**System headers.** `cfunction()` reads no system header by design.
`ffi_include()` cannot promise that. `c2mir` carries nine freestanding
headers (`stddef.h`, `stdint.h`, `stdarg.h`, `stdbool.h`, `limits.h`,
`float.h`, `iso646.h`, `stdalign.h`, `stdnoreturn.h`). Everything else
comes from the machine:

- A header that includes only those and its own siblings, as `zstd.h`
  and `sqlite3.h` do, works with nothing installed.
- A header that includes hosted headers, as `uv.h` does (`<stdio.h>`,
  and on Unix `<sys/types.h>`, `<netinet/in.h>` and `<pthread.h>`,
  whose types it embeds by value), works only where those are
  installed, which in practice means a toolchain or an SDK.
  `ffi_include()` raises an error naming the first header it could not
  find.
- The header itself must be on the machine. A run-time package such as
  `libzstd1` ships none; it comes from the `-dev` package or the
  library's source.

**Macros that change the answer.** `c2mir` defines `__mirc__` and not
`__GNUC__`. A header that guards `__attribute__((packed))` or
`aligned` behind `__GNUC__` then drops it, glibc defines
`__attribute__` away for compilers it does not know, and `c2mir`
discards `#pragma pack`. A packed or over-aligned struct would come out
with the wrong layout, with no sign of it. So `ffi_include()` defines
`__GNUC__` (with `__GNUC_MINOR__` and `__GNUC_PATCHLEVEL__`) when it
runs `c2mir` (Q7, answered 2026-12-02: on Linux x86-64 it keeps the
`aligned(8)` of glibc's `tcp_ao_*` structs, which are otherwise lost,
and it broke nothing in the spike). It does not bring back
`#pragma pack`, so `ffi_include()` under `c2mir` also compares the raw
files named in the preprocessor's line markers with its output, and
raises an error if `packed`, `aligned` or `pragma pack` appears in the
first and not in the second. The error names the file and suggests
`preprocessor = "cc"`. The check is blunt: on macOS `uv.h` it fired
three times, twice rightly (`fcntl.h`, `in.h`: five `#pragma pack(4)`
structs, all caught) and once for an inactive `#pragma pack` in
`dirent.h`; on Linux it never fired.

**Constants.** After preprocessing, macros are gone. `ffi_include()`
collects the names of object-like macros from the `#define` lines of
the header and the files it includes, appends one probe line per name
to the translation unit, and keeps each expansion the parser can
evaluate as an integer, floating or string constant. The rest are
listed as skipped.

*Decided 2026-12-04 (Stage 8, C): the first run is `cc -E -dD`. Its
`#define` and `#undef` lines give the object-like macros still defined
at the end of the unit, from files other than the compiler's built-ins
and the unit itself (so `defines` are not probed); they are blanked
from the declarations, so that line markers still count. A probe line
is `zuffi_probe_("NAME") NAME`, and each expansion is read on its own
(`zc_parse_constants()`, in a copy of the table, undoing what a failed
line added), so one macro that is not a constant cannot fail the rest.
A macro that expands to its own name is not probed: glibc defines
enumerators so, and a macro `#undef`'d or never defined expands to
itself too. A macro with the name of a function the header declares
stays the function. The skipped names and the parser's reasons are
kept on the handle, for `ffi_constants()`. gcc prints `#pragma pack(push, NAME)` with NAME
unexpanded, so an object-like macro whose value is a number is put in
its place. The probe run takes `-P`: without it gcc breaks a line with
a marker where a token comes from a system header's macro (gcc PR
60723), and `INT_MAX` or MinGW's `__MINGW64_VERSION_STR` lost their
values on the Linux and Windows legs; a line that does not start a probe
still continues the one before. A macro whose expansion the
preprocessor itself refuses (MinGW's `uv.h` pastes `/` and `/` into a
comment) fails the whole run, so its probe line, named in the error
(clang) or in the note that follows it (gcc names the macro's
definition first), is dropped and the rest probed again, up to four runs; it is skipped with
the reason "the preprocessor refused its expansion".*

*Decided 2026-12-04 (C): "the files it includes" are the files the
unit enters, directly or through each other, as the line markers show.
A file the compiler includes before the unit, from `<command-line>`
(glibc's gcc includes `<stdc-predef.h>` in every unit, as `-include`
does), is not one of them, so the same header gives the same constants
on Linux as on macOS.*

*Decided 2026-12-04 (M): "listed" means `ffi_constants(lib)`, exported,
the counterpart of `ffi_functions(lib)`: a data frame with one row per
constant the handle knows, the enumerators and `#define` constants
`ffi_cdef()` and `ffi_include()` bound and the macros `ffi_include()`
probed and skipped, with columns `name`, `kind` and `reason`.*

*Decided 2026-12-04 (C), the shape:*

- *`kind` is the constant's C kind, in the parser's words with R's
  spelling: `"integer"` (an integer constant or an enumerator, which R
  holds as an integer or, past R's integers, a double: `INT_MIN` is
  `"integer"`), `"double"` (a floating constant) or `"string"`; `NA`
  for a skipped macro. So `kind` is `NA` exactly when the name is not
  bound.*
- *`reason` is `NA` exactly when `lib$NAME` gives the value: for a
  constant bound as an active binding that raises (§4.2: an integer a
  double does not hold, a string that is not UTF-8 or holds a NUL) it
  is that error's message, as `ffi_functions()` gives a reason for a
  function it declared and cannot call; for a skipped macro, the
  parser's reason, or "the preprocessor refused its expansion".*
- *No `value` column: the value is `lib$NAME`, as the function is for
  `ffi_functions()`, and a column would be a list, of mixed types.*
- *Order is the order bound, on the handle's one counter with
  `ffi_functions()`: within one parse the enumerators come before the
  `#define`s, as the parser reports its changes; a name bound again
  moves to the end. A second `ffi_include()` adds to the list: a name
  skipped again takes the later reason and place, a skipped name that
  is later bound becomes a constant, and a name already bound is not
  marked skipped by a later header (the handle still reads it). A name
  declared as a function after it was a constant is not listed. The
  record goes through `ffi_cdef()`'s journal, so an error leaves it as
  it was.*

Header processing is cached per header path, modification time, macro
set and preprocessor, in memory, because parsing a large header such
as `sqlite3.h` should happen once per session.

*Decided 2026-12-04 (Stage 8, C): the cache holds the preprocessor's
output (the declarations and the expanded constants), keyed by header,
resolved path, include directories, `defines` and compiler command, and
is used while the size and modification time of every file the line
markers name are unchanged, not only the header's. The parse itself is
not cached: a type table belongs to one handle, and the C parser reads
`uv.h`'s preprocessed 34,000 lines in about 70 ms on an x86-64 Mac;
binding its 1,400 functions in R takes most of the 2 seconds a second
`ffi_include()` of it costs (Stage 9's benchmarks measure it).*

*Decided 2026-12-23 (#77): the key also holds `CPATH`,
`C_INCLUDE_PATH` and `SDKROOT`, and the stamps cover every directory
searched (`include`, those variables' directories) or read from, so a
header created earlier on the search path, which shadows the one read
before, is seen. Stamping directories, not skipping the cache, keeps a
second `ffi_include()` of an unchanged header cheap.*

*Decided 2026-12-04 (Stage 8, C), what real headers asked of the
parser (§4.2): an Apple block pointer (`int (^cb)(int)`, in macOS's
`<dirent.h>`, which `uv.h` reaches) is read as a pointer that makes
what holds it incomplete, as D12 says, instead of failing the header;
an enum with a fixed underlying type (`enum e : uint32_t`, C23, in
macOS's `<mach/port.h>` through `__options_decl`) is read, takes that
type's size, and refuses an enumerator outside its range. And an
integer constant is exact (D5) when a double holds it, as for a call's
64-bit result, not when it is within 2^53: `LLONG_MIN` from
`<limits.h>` was refused, which the compiler's own values in
`test-include-constants.R` showed. `typeof` (and `__typeof__`,
`typeof_unqual`) of a type is that type; of an expression, which the
parser does not type, it is incomplete with that reason (gcc 15's and
clang 23's `<stddef.h>` define `nullptr_t` as `typeof(nullptr)`). A
static assertion whose condition needs the size or alignment of a type
zuffi does not lay out (a struct with bit-fields, in macOS SDK 26.6's
`<mach/message.h>`) is the compiler's check to make and is not checked;
every other is, and a false one is an error. aarch64's builtin vector
types (`__Float32x4_t`, `__SVBool_t`; glibc's `<bits/math-vector.h>`)
and `_Float16 _Complex` (gcc's `<avx512fp16intrin.h>`) are read as
unsupported types. A bare `__attribute__((aligned))` is 16 bytes, what
gcc and clang give it on x86-64 and aarch64, not the building
compiler's `__BIGGEST_ALIGNMENT__` (32 under Ubuntu's gcc 15, 8 on
Apple arm64), which the layout oracle showed. Where zuffi is built
for Windows, it follows that compiler's default `-fms-extensions`: in a
struct, a defined struct or union named with no declarator (a tagged
definition, `struct tag;`, a typedef name) is an unnamed member, as
`<objidl.h>`'s `_userSTGMEDIUM` needs; elsewhere it declares nothing,
as in C11.*

*Decided 2026-12-06 (#58, C): `lib` may be a name or path, which
`ffi_include()` opens with `ffi_dlopen()`. If the include then fails
(preprocessing, parsing or binding), it closes that handle and gives
its loader reference back, as a failed `uniffi_load()` does (D16):
the caller never got the handle, so nothing else could close it, and
the failure bound nothing that could need it. A handle the caller
passed stays the caller's, open.*

What a header cannot say, `ffi_include()` cannot know. Ownership,
array lengths, nullability and out-parameters are not in C's types. An
optional annotations list fills them in:

```r
z <- ffi_include("zstd.h", lib = "zstd", annotate = list(
  ZSTD_compress = list(dst = ffi_out(len = "dstCapacity"),
                       src = ffi_in(len = "srcSize")),
  ZSTD_createCCtx = list(.return = ffi_owned("ZSTD_freeCCtx"))
))
r <- z$ZSTD_compress(src = raw_vec, dstCapacity = 1e6,
                     compressionLevel = 3L)
r$value                    # the size_t result
r$dst                      # a raw vector of dstCapacity bytes
```

`srcSize` is filled from `length(src)`, and `dst` is allocated by the
wrapper. A function with `out` arguments returns a list of its result
and those arguments.

### 4.4 Memory and ownership

Pointers returned from C become `zuffi_ptr` objects: an external pointer
tagged with its C type, its size when known, and an ownership mark.

- **`borrowed`** (the default): `zuffi` never frees it.
- **`owned(free_fn)`**: the finaliser calls `free_fn`, which is a
  declared library function such as `sqlite3_free`.
- **`r_owned`**: memory allocated by `ffi_new()`, held in an R raw
  vector, freed by R's garbage collector. `ffi_new()` aligns the block
  itself and does not rely on how R aligns vector data.

Annotations or an explicit `ffi_own(p, lib$sqlite3_free)` set the mark.
`ffi_free(p)` runs the owner's free function now, for memory that
should not wait for a collection R has no reason to start.

What `zuffi` can check, it does:

- **Type tags.** A `zuffi_ptr` to `struct a` given where `struct b *`
  is declared is an error. `void *` accepts any pointer, and
  `ffi_cast()` is the explicit way round.
- **Freed pointers.** A pointer freed through `zuffi`, by `ffi_free()`
  or its finaliser, is cleared, and using it is an R error.
- **Bounds.** Reads and writes through an `r_owned` pointer, or one
  whose size an annotation gave, are checked against that size.
- **The library outlives its pointers.** An owned pointer and a
  callable keep their library handle reachable, so a free function is
  never called in an unloaded library (D11).
- **Forks.** An owned pointer records the process that created it. Its
  finaliser does nothing in a forked child, such as one started by
  `parallel::mclapply()`, so a resource is released once.
- **Exit.** Finalisers do not run at R's exit; the process is ending.

A pointer the library itself freed, or one read past a size `zuffi`
was never told, is not detectable, and the documentation says so.

Decided 2026-12-03 (Stage 3, #5), all (C):

- **Accessors.** `p$x` reads and `p$x <- v` writes a member; `p[i]`
  and `p[i] <- v` read and write elements from 1, and `p[]` all of a
  known size. A nested struct reads as a borrowed `zuffi_ptr` into
  the same memory, which keeps the outer block alive. A list written
  to a struct member is checked whole before any byte is written.
- **Tags are strict.** Only `void *` accepts any pointer; `const`,
  `struct x` and its typedef are one tag. `const char *` also takes a
  `zuffi_ptr` to `char` or `void`.
- **Error kinds.** `busy` (`ffi_close()` under an owned pointer, or
  from a callback while a call into the library is on the stack: the
  handle counts them, *decided 2026-12-23, #72*, since an unloading
  close there unmapped the code the call returned into),
  `freed` (a pointer freed through zuffi, or derived from one) and
  `bounds` (outside a known size) join §4.6's kinds. A `zuffi_ptr`
  restored from a saved session has a null address and raises
  `closed`.
- **`ffi_close()` collects first.** It runs `gc()` once before it
  refuses, so a pointer nothing refers to is freed by its finaliser
  instead of blocking the close.
- **Buffers.** Integer and logical buffers are always scanned for `NA`
  (Q6). A `const` buffer whose R storage has the C layout (double,
  32-bit int from integer or logical, bytes from raw) is passed by
  address; any other is converted into a copy. A pointer with no
  direction refuses a vector. `ffi_out()` needs `len`, a number or the
  name of another argument; a call with `out` or `inout` arguments
  returns `list(value, <name> = ...)`, and byte buffers come back raw.
  *Decided 2026-12-23 (#69): an out buffer of structs, unions or
  pointers comes back as an `r_owned` `zuffi_ptr` to its `len`
  elements, aligned to the element size's lowest set bit, since such
  elements have no R vector form and `len` raw bytes would be one
  element's start; an out buffer of a type of unknown size is refused
  when called (D12).* *Decided 2026-12-23 (#70): a length filled from
  a `zuffi_ptr` given for an `ffi_in(len)` or `ffi_inout(len)` buffer
  is its known size in elements of the declared type (bytes for
  `void *`); one of unknown size is a `bounds` error and one to
  another type a `type` error, before the call, since `length()` of a
  pointer is 1.* *Decided 2026-12-23 (#79): an `out` or `inout`
  argument named `value` is a `declare` error, since the result's
  `value` would hide it; a `zuffi_ptr` passed with no direction does
  the same job.*
- **`ffi_string()`** takes `encoding = "UTF-8"` (validated),
  `"latin1"` (converted to UTF-8) or `"raw"` (the bytes). A NUL inside
  the bytes asked for is an error except as raw; the NUL scan stops at
  a known size.
- **Struct layout** is zuffi's own (§4.2's rules for `packed`,
  `aligned` and `#pragma pack`) and is compared with libffi's before a
  struct goes by value; where they differ, as for a struct
  `aligned(16)`, the struct is refused by value with the reason, and
  stays usable through pointers.
- **Until Stage 4's parser,** types are declared through the unexported
  `ffi_declare_type()` and `ffi_declare_typedef()`, and annotations
  through `ffi_declare(annotate = )`. Member-level `aligned`, flexible
  array members, bit-fields and function-pointer members wait for the
  parser and Stage 7.

### 4.5 Callbacks

`ffi_callback(fun, "int (*)(const void *, const void *)")` returns a
function pointer made with libffi's closure API, through
`ffi_closure_alloc()`. If the system refuses every way of making one,
`ffi_callback()` raises a `zuffi_error` and calls still work (§4.9).

**Lifetime.** Passing a callback to a call keeps it alive for that
call. A library that stores the pointer needs it for longer, and
`zuffi` cannot see that. `ffi_callback(..., lib = lib)` ties the
callback's life to the library, and is the form to use for a stored
callback: it lives while the library stays loaded, which after
`ffi_close()` is until R exits unless the close unloaded it (D17).
To free one sooner, the user keeps its R object and calls `ffi_free()`
once the library has dropped the pointer; the handle then lets go of
it too, so its function and environment are not kept with the handle.
Without it the R object must be kept; a collected callback that C
still calls is a crash.

**Threads.** A callback may only run on R's main thread, whose
identifier is recorded when the package loads. Called from another
thread, a callback does not touch R: it writes its `default` value,
the zero of its return type unless `ffi_callback(default = )` says
otherwise, sets an atomic flag, and the next `zuffi` call from R
raises a `zuffi_thread_error` naming the callback (D6).

**R errors and other jumps.** An error, an interrupt or a restart
inside a callback must not `longjmp` across the library's frames. The
closure runs the R function under `R_UnwindProtect()`. When R starts a
jump, the cleanup handler returns control to the closure, which keeps
the continuation token, writes the `default` value and returns to the
library normally. Later callbacks in the same foreign call do not run
R and return `default` at once, so the first failure wins. When the
foreign call returns, `zuffi` calls `R_ContinueUnwind()` and the
original condition proceeds, traceback and all (D13). cpp11 handles
C++ frames the same way. Nested foreign calls each have their own
pending slot.

A callback that fails outside any `zuffi` call, because the library
runs it from an event loop or a finaliser, has nowhere to continue to.
Its error becomes a warning and it returns `default`.

The library keeps running after a failed callback until it returns on
its own; `qsort` finishes sorting with a comparator that answers zero.
A library with a way to stop early needs `default` set to the value
that asks for it.

Decided 2026-12-03 (Stage 7, #9), all (C):

- **Signature.** `ffi_callback(fun, type, lib = NULL, default = NULL)`.
  `type` is a pointer-to-function type as a header writes it, or a
  typedef of one that `lib` declares; parameter names are allowed and
  dropped. The callback is tagged with the canonical signature
  (`"int (*)(const void *, const void *)"`), built from the canonical
  type names. Variadic callbacks are refused (`unsupported`), as are
  `long double`, 128-bit integers without zuint, and structs libffi
  cannot pass by value, with the reason.
- **What `fun` sees and returns.** Arguments convert by §6 as a call's
  results do: pointers arrive borrowed and carry `lib`, so `ffi_cast()`
  reads `lib`'s types through them; a struct by value arrives as an
  `r_owned` copy; an enum as a `zuffi_enum`. The result converts as a
  call's argument does, exactly or with the error of that conversion;
  a struct result may be a named list or a `zuffi_ptr`, an enum result
  a name. A string or pointer result is kept until the callback is next
  called, so the C side may read it after the callback returns.
- **`default`.** `NULL` means the zero of the result type (a null
  pointer, an all-zero struct); a `void` callback takes `NULL` only.
  It is converted when the callback is made, as a result is, so an
  out-of-range or wrongly typed `default` is an error then, not when a
  callback fails.
- **The object.** A callback is a `zuffi_ptr` of class
  `zuffi_callback`, whose address is the closure's code. `ffi_free()`
  frees it at once (a `busy` error while it runs); `ffi_own()` refuses
  it; a callback restored from a saved session is `closed`. Its
  finaliser frees the closure, and it counts among the live objects
  that keep `zuffi.so` loaded.
- **`lib`.** `lib` also supplies the type names in `type`. A callback
  made with `lib` is preserved until `ffi_close()` closes that library,
  whatever happens to its R object; one made without is freed when
  collected. `ffi_close()` releases the library's callbacks instead of
  refusing while they are alive: this departs from D11's "refuses while
  any is alive", as callables already do (Stage 2).
  *Amended 2026-12-06 (#57, D17): since #54 a close keeps the library
  loaded by default, and its code may call a callback whose address it
  kept, so `ffi_close()` releases them only once the library has left
  the process: `unload = TRUE`, and the loader no longer has the
  library loaded after `dlclose()` (another handle, or the loader
  itself, may keep it). Otherwise they stay preserved until R exits
  or `ffi_free()`.*
- **Function-pointer types** stay `void *` in the type grammar, for
  arguments, members and results; a callback's signature is not
  checked against the parameter it is passed to. `ffi_cast(ptr, "int
  (*)(int)")` with a pointer-to-function type returns a callable: an R
  function that calls the address with that signature and keeps the
  pointer (and with it a callback) alive. This is §6's
  "`zuffi_ptr`, callable" row, which Stage 4 left to this stage.
- **Jumps.** Each foreign call (`ffi_cdef()` functions, variadic calls
  and callables) is a frame with one held jump. The continuation token
  for each nesting depth is made before the frame is entered, so the
  closure handler allocates nothing before R_UnwindProtect() protects
  it; were there no token, R is not run, the callback returns
  `default` and the call raises a `callback` error when it returns. A
  pointer result that a failed call declared `ffi_owned()` is owned
  before the jump continues, so its finaliser frees it.
- **Outside any call.** A callback run when no `zuffi` foreign call is
  on the stack (from a free function an owned pointer's finaliser or
  `ffi_free()` calls, from a UniFFI call, which is not a frame) runs R
  under `R_tryCatchError()`: an error becomes a warning of class
  `zuffi_callback_warning` and the callback returns `default`; any
  other jump (a restart, an interrupt) has no handler outside and is
  dropped. A finaliser's warning is printed at top level, as R prints
  every finaliser's.
  *Amended 2026-12-23 (#71): this holds whatever frame is current. A
  free function and every UniFFI call or helper run with no frame
  current, so a finaliser run by the collector inside another
  callback's R code, or an `ffi_free()` there, cannot hold its jump in
  the outer call's frame, whose target would be gone by the time that
  call returns. A callback there that finds no continuation token still
  makes the outer call raise its `callback` error.*
- **Threads.** The main thread is recorded in `R_init_zuffi()`. A
  callback on another thread writes `default` and stores a report with
  an atomic compare-and-swap; only the first report is kept until it is
  raised. Every `zuffi` call (`ffi_cdef()` functions, variadic calls,
  callables and UniFFI calls) checks the report first and raises it as
  a `zuffi_thread_error`, so the next call raises it, whichever it is,
  and does not run.
- **Errors.** New kinds: `closure` (the system refused executable
  memory; also fault-injected by the tests), `thread`, and `callback`
  (a callback could not run R). `zuffi_info()$closures` reports whether
  a closure can be made now.
- **Fork.** A forked child has the parent's closures; it may call them
  and frees its own copies when it collects them, which does not touch
  the parent's.

### 4.6 Errors and interrupts

- Declaration and header errors carry the line and column of the
  declaration text or header.
- `errno` is cleared before, and saved immediately after, each call
  whose declaration asks for it (`ffi_cdef(..., errno = TRUE)`).
  `ffi_errno()` returns the saved value. On Windows the same switch
  saves `GetLastError()`, read with `ffi_last_error()`. A DLL linked
  to a C runtime other than the one R uses has its own `errno`, which
  `zuffi` cannot read.
- Foreign calls are not interruptible. A long call blocks Ctrl-C until
  it returns, as in `.Call()`. An interrupt that arrives while a
  callback runs R code is a jump like any other (§4.5).
- A Rust panic in a UniFFI crate is caught by the scaffolding and
  becomes an R error of kind `panic` (§7.3), unless the crate was built with
  `panic = "abort"`, which ends the R session. `zuffi` cannot detect
  that setting.

### 4.7 Finding and loading libraries

A name with a path separator or an extension is opened as given.
Anything else is a stem, and `ffi_dlopen("zstd")` looks for the
platform's names:

- **Linux:** `libzstd.so`, then the versioned sonames in the loader's
  directories, taking the highest unless `version =` pins one. The
  unversioned name exists only where the `-dev` package is installed,
  and glibc's `libc.so` is a linker script that `dlopen()` refuses, as
  `libm.so` often is, so the versioned lookup is the common case, not
  the fallback.
- **macOS:** `libzstd.dylib` (`libzstd.<version>.dylib` with
  `version =`), as a full path in each of the directories of `path =`,
  `DYLD_LIBRARY_PATH`, `DYLD_FALLBACK_LIBRARY_PATH`, then
  `/usr/local/lib` and `/usr/lib`. System libraries live in the dyld
  shared cache and open by those paths though no file exists.
- **Windows:** `zstd.dll`, then `libzstd.dll` (`zstd-<version>.dll`
  and `libzstd-<version>.dll` with `version =`), in the directories
  given in `path =`, then the system directories
  (`LOAD_LIBRARY_SEARCH_DEFAULT_DIRS`).

The working directory is never searched. The handle records the path
that was opened and prints it, so a stem never hides which file
answered.

Decided 2026-12-02 (Stage 2, #4): `version =` names files on macOS and
Windows too, so one call pins a version on every platform; and zuffi
resolves dyld's directories itself and hands `dlopen()` full paths,
because a leaf name lets dyld fall back to the working directory.
R itself sets `DYLD_FALLBACK_LIBRARY_PATH`, so dyld's default
directories are appended rather than left to its fallback.

*Amended 2026-12-23 (#105): the lookup goes directory by directory on
every platform, `path =` strictly first, then the system's directories.
Within one directory Linux tries `lib<stem>.so` and then that
directory's highest versioned soname; Windows tries `<stem>.dll` and then
`lib<stem>.dll`. Versions are no longer ranked across directories, so a
library given in `path =` is never passed over for a system file with a
higher version. Soname versions compare as digit strings (leading zeros
dropped, the longer component larger), with no integer range. An
extension is recognised in any case on macOS and Windows, whose file
systems ignore case, and an empty `path =` entry is a type error.*

`ffi_close()` is explicit and refuses while an owned pointer of that
library is alive; a callback made with `lib =` it neither counts nor
releases while the library stays loaded (§4.5, D17). The collector
never unloads a
library (D11): one with running threads, thread-local destructors or
exit handlers crashes the process when unloaded, and no handle can
know that. `zuffi`'s own shared object is unloaded only when none of
its external pointers is alive, the rule `zumir` adopted after
crashes at collection and at exit (its D31).

Amended 2026-12-06 (#54, D16): `ffi_close()` does not unload either,
by default. `ffi_dlopen()` and `uniffi_load()` take `unload = FALSE`;
the handle records it and `print()` shows it. `ffi_close()` keeps the
busy rule and always clears the handle, so that every function
declared on it raises `closed`, but it calls `dlclose()` or
`FreeLibrary()` only for a handle opened with `unload = TRUE`.
Otherwise zuffi keeps its loader reference until the process ends: no
`RTLD_NODELETE` and no Windows pinning, so the mechanism is the same
everywhere. Opening a kept library again returns the same mapping, and
everything zuffi checks at a load (a UniFFI library's contract and
checksums) is checked again. A failed `uniffi_load()` always gives its
reference back, whatever `unload` says, after dropping what its
bindings made, so that an object they made does not hold the library.

A library that is still loaded is what the loader returns for its
path, whatever the file holds now, so a rebuilt library would run the
old code. `ffi_dlopen()` asks the loader, without loading, whether the
path is loaded already (`RTLD_NOLOAD`; `GetModuleHandleExW()` on
Windows) and records, when it first maps a file, what identifies the
file: device, inode, modification time and size (on Windows the
volume, the file ID, the last-write time and the size). Reopening a
loaded path whose file no longer matches is a `zuffi_load_error`
telling the user to restart R. The record is kept by the loader's path
for the library, in R, and dropped when an unloading close leaves the
library unmapped. It lives in zuffi's namespace: a library that was
loaded before zuffi first saw it, including before zuffi's namespace
was reloaded, is recorded as zuffi finds it.

### 4.8 Vendoring libffi

- **Version.** 3.8.2 or later. Releases 3.8.1 and 3.8.2, both from
  November 2026, fixed by-value aggregate passing on x86-64 and aarch64
  under more than a dozen security advisories, so nothing older is
  acceptable, including whatever Rtools carries. *Pinned 2026-12-23 at
  3.8.3 (#85): its advisories on the vendored targets (closure
  allocators, struct layout checks, stale stack in struct results,
  x86-64 __int128 closure arguments) are ones a first release should
  not ship.*
- **What is vendored.** `src/` for x86-64 and aarch64 only, the common
  files, and the generated headers. Not the test suite, the
  documentation or the other ports.
- **Build.** Per-target `ffi.h` and `fficonfig.h` are generated ahead
  of time by `tools/vendor.sh` and checked in, and `Makevars` has
  explicit rules for the C and assembly files. libffi's `configure` is
  not run at install time, so there is no `configure` script, as in
  `zumir`. The per-target macros matter: `FFI_EXEC_TRAMPOLINE_TABLE`
  on Apple arm64 and `FFI_EXEC_STATIC_TRAMP` on Linux decide how
  closures get executable code (§4.9).
- **No abort.** libffi's x86-64 and aarch64 sources call `abort()` on
  paths they consider unreachable, and R CMD check reports the symbol.
  The vendored objects are compiled with `abort` mapped to a `zuffi`
  function that raises an R error. dlmalloc's `malloc_stats()`, which
  prints to `stderr`, is compiled out (`NO_MALLOC_STATS` in the
  `src/ffi/closures.c` wrapper, 2026-12-02): nothing calls it, but gcc
  at `-O0`, as `pkgload` builds for the gctorture job, keeps the unused
  static function and links `fprintf` and `stderr`.
- **Hidden symbols.** `$(C_VISIBILITY)` on every object, so the copy
  cannot bind to, or be bound by, a system libffi that Python or
  another package brings into the process.
- **What the spike added** (2026-12-02, questions 1 and 2), all
  needed for a clean `R CMD check --as-cran` on every leg:
  - two local patches: `dlmalloc.c` without null-pointer arithmetic in
    `TOP_FOOT_SIZE` (clang `-pedantic`), and a `char *` cast in
    `tramp.c` (`-Wpointer-arith`);
  - `abort` remapped in the assembly as well as in C: `unix64.S` and
    `win64.S` call it from their jump tables, so the `#define` sits
    outside `fficonfig.h`'s `LIBFFI_ASM` guard;
  - `java_raw_api.c` not vendored (deprecated, warns, unused);
  - assembly compiled with the preprocessor flags and PIC only, never
    `CFLAGS`, whose `-pedantic` rejects libffi's macros; an explicit
    rule per `.S` file, since R has no suffix rule for it; and
    `all: $(SHLIB)` first, or make builds only the first rule's object;
  - per-target wrapper files that compile each target's sources only on
    that target, so one `OBJECTS` list serves every platform; the
    assembly wrappers under a subdirectory of `src/`, because R CMD
    check warns about `.S` files at its top level;
  - a `.def` file on Windows, where R otherwise exports every symbol of
    the DLL (67 in the spike).
- **Layout** (Stage 2, 2026-12-02): the vendored files in
  `src/vendor/libffi`, the generated headers in
  `src/vendor/libffi-config` (`zuffi_target.h` picks the target from
  compiler macros, or none), one wrapper per vendored source in
  `src/ffi/`, and `src/vendor/PROVENANCE`. The test fixture is a second
  shared object that `src/install.libs.R` installs in `fixture/`, not
  `libs/`, where R CMD check would ask it to register routines.
- **Elsewhere.** On a CPU outside the two, the package installs, and
  every call raises a `zuffi_error` saying there is no target.
- **Upkeep.** A security release of libffi means a `zuffi` release.
  `tools/vendor.sh` records the version, the file list and the patches.

### 4.9 Limits, risks and what was not verified

**Closures and executable memory.** libffi makes callback trampolines
three ways on the tested targets. On Apple arm64 it remaps a page of
prebuilt trampolines with `vm_remap()`, which needs neither writable
executable memory nor `MAP_JIT`. On Linux x86-64 and aarch64 it uses
static trampolines. On macOS x86-64 it asks for memory that is both
writable and executable and, if refused, maps a temporary file twice,
once writable and once executable. A hardened configuration can refuse
the last, and possibly the others. Calls into C need none of this;
only `ffi_callback()` does.

**Windows.** libffi's README lists x86-64 Windows with MinGW GCC as a
supported target, which is what Rtools is. It lists Windows on ARM for
MSVC only, and `zumir` leaves that platform out. `long double` is 80
bits under MinGW and 64 under MSVC, one reason it stays out of scope.

**`c2mir` on real headers.** `c2mir` searches `/usr/include`, the
multiarch directory and the macOS command-line tools SDK, and handles
glibc's `__attribute__`. The spike found that it preprocesses the glibc
and macOS headers `uv.h` pulls in, with the library's type table equal
to `cc -E`'s on Linux and one difference on macOS (`__MACH__`, §4.3),
and that it cannot preprocess MinGW-w64's `<windows.h>` (§4.3). `zumir`'s own
test corpus fails on aarch64 for `signed char` conversions and, on
macOS arm64, for structs passed through varargs; neither touches
preprocessing.

**UniFFI moves.** Each minor release may break the contract, by
UniFFI's own versioning policy. Between 0.30 and 0.33 objects became
`u64` handles, borrowed bytes became `ForeignBytes`, and the generator
entry point that the Go and C# generators use was removed. The wire
format is documented as internal.

**Not verified in this review:**

- that the name is free on CRAN;
- that closures can be allocated on a Linux host that enforces
  SELinux (the spike verified R.app, RStudio, macOS without `allow-jit`
  and `/tmp` mounted noexec);
- that CRAN's own machines have cargo; the spike found it on every
  GitHub-hosted runner and on none of the r-devel containers, so the
  tests that need it skip without it;
- that UniFFI's embedded metadata describes UDL-defined interfaces
  completely (§13);
- that `zuint` and `zumir` will be on CRAN when `zuffi` is submitted;
- the first draft's statements about `Rffi` and about rustdoc's JSON
  output, which are kept as written;
- every figure in §9, which are targets, not measurements.
- x86-64 macOS: no CI leg builds it (the macOS runner is arm64), so
  libffi's `ffi64.c` and `unix64.S` under Apple's toolchain and its
  closure path above are unverified there (#83, 2026-12-23; an Intel
  leg is the maintainer's call, `.agents/assurance.md`).

*Decided 2026-12-23 (#83): zuffi depends on R 4.5.0 or later, the
oldest R a CI leg builds (oldrel-1), so no code path compiles only for
an R no leg runs; the R < 4.5 fallbacks for `R_getVarEx()` and
`R_ClosureEnv()` were deleted.*

## 5. Public R API (complete v0.1.0 surface)

```r
# Libraries
lib <- ffi_dlopen("m")                  # a stem; "ucrtbase" on Windows
lib <- ffi_dlopen("/opt/x/libx.so.2", int64 = "double", unload = FALSE)
ffi_dlsym(lib, "cos")                   # a zuffi_ptr to the symbol
ffi_close(lib)

# Declarations and headers
ffi_cdef(lib, "double cos(double); typedef struct { int x, y; } pt;",
         errno = FALSE)
ffi_include("zstd.h", lib = "zstd", include = "/opt/zstd/include",
            defines = c(ZSTD_STATIC_LINKING_ONLY = ""),
            annotate = list(), preprocessor = "auto")
lib$cos(0)                              # 1
ffi_functions(lib)                      # name, signature, callable, reason
ffi_constants(lib)                      # name, kind, reason
ffi_in(len = ); ffi_out(len = ); ffi_inout(len = ); ffi_owned("free_fn")
ffi_arg(3, "long")                      # a typed variadic argument

# Types and memory
p <- ffi_new(lib, "pt", x = 1L, y = 2L)
p$x                                     # 1L
ffi_sizeof(lib, "pt"); ffi_offsetof(lib, "pt", "y")
ffi_cast(p, "int *")
ffi_string(ptr, n = NULL, encoding = "UTF-8")  # NUL-terminated, or n bytes
ffi_own(ptr, lib$free)
ffi_free(ptr)                           # run the owner's free function now
ffi_errno(); ffi_last_error()

# Callbacks
cmp <- ffi_callback(function(a, b) ...,
                    "int (*)(const void *, const void *)",
                    lib = NULL, default = 0L)

# Rust through UniFFI
m <- uniffi_load("path/to/libcrate.so", bindings = "path/to/crate.R",
                 int64 = "double", unload = FALSE)

zuffi_info()                            # libffi version, target, closures,
                                        # preprocessors found, UniFFI contract
```

`bindings` defaults to the file beside the library that
`uniffi-bindgen-r` names after the crate.

## 6. Types

| C | R in | R out |
| --- | --- | --- |
| `int8_t` … `int32_t`, `int`, `short`, `char` (as integer) | integer in range, no `NA` | integer |
| `uint8_t`, `uint16_t` | integer in range | integer |
| `uint32_t`, `int64_t`, `uint64_t`, `long`, `size_t` | integer or double that is a whole number in range; `zuint` types | double if exact, else error; a `zuint` type from a handle opened with `int64 = "zuint"` (D5) |
| `__int128`, `unsigned __int128` | `zuint` only | `zuint` only; by value refused on Windows, where libffi has no 128-bit support for its `X86_WIN64` target (spike, question 7) |
| `float` | double, rounded to nearest; error if a finite value overflows | double |
| `double` | double; `NA_real_` crosses as the NaN it is | double |
| `long double` | not by value in v0.1.0 | not by value in v0.1.0 |
| `bool` | logical, no `NA` | logical |
| `const char *` | one string, UTF-8 validated, no `NA`, whatever the vector's class; `NULL` for a null pointer | a string, UTF-8 validated; `NULL` for a null pointer |
| `char *` | `zuffi_ptr`, or a buffer with a direction | `zuffi_ptr`; `ffi_string()` copies it, and nobody has said who frees it |
| `T *` with known element type | matching vector (no copy if `const`; a direction if not) or `zuffi_ptr` | `zuffi_ptr` |
| `void *` | `zuffi_ptr`, raw vector, or `NULL` | `zuffi_ptr` or `NULL` |
| `struct` by value | `zuffi_ptr` to one, or a named list | an `r_owned` `zuffi_ptr` holding the copy |
| `union` by value | not in v0.1.0 | not in v0.1.0 |
| `enum` | integer or one of the enum's names | integer of class `zuffi_enum`, printed by name |
| function pointer | `zuffi_callback` or `zuffi_ptr` | `zuffi_ptr`, callable |

`NA` is an error wherever the C type cannot represent it. No
option turns that check off (D5).

Notes on the table:

- **`long` and `unsigned long`** follow the 64-bit row on every
  platform, although they are 32 bits on Windows, so that a script
  returns the same R type everywhere.
- **`float`** is the one conversion that rounds by design. A C caller
  that passes `0.1` to a `float` parameter rounds too, and refusing
  every double that is not a float would make the type unusable.
- **`enum`** results are not strings, because two enumerators may
  share a value and flag enums return values that match no single
  name. The integer is exact, and the class prints the name or names.
  The underlying type follows the host compiler's rule.
- **`char`** is signed or unsigned as the host ABI says: unsigned on
  Linux aarch64, signed on the other tested targets.
- **zuint values without zuint** are an `unsupported` error wherever
  one would be made: a declaration whose result or out or inout buffer
  would be one is refused when called, before C runs, and a pointer
  read, a member or a UniFFI lift raises it as it reads. *Decided
  2026-12-23 (#74), since only results and callbacks were checked and
  the other sites raised a bare `packageNotFoundError`.*
- **Classes.** A character vector crosses as its strings whatever its
  class or attributes (`htmltools::HTML()`, `glue::glue()`), for
  `const char *` and for UniFFI's `string`, and an enum takes a name
  that has a class. A number or logical with a class (a date, a
  `difftime`, a factor) is refused, since the class gives the numbers a
  meaning the library would not see; a factor's error says to use
  `as.character()`, because its values are codes, not the text it
  prints. *Decided 2026-12-06 by the maintainer (M), #51, D18.*

## 7. Rust through UniFFI

### 7.1 Why UniFFI

UniFFI is Mozilla's multi-language bindings generator for Rust. A crate
describes its API with proc-macros or a UDL file, and UniFFI generates
two halves:

- **Rust scaffolding** that exports C-ABI functions. Scalars cross as
  themselves and booleans as `int8_t`. Every other value crosses
  serialised in a `RustBuffer`, a struct of two `u64` fields and a
  pointer that is passed and returned by value. Objects cross as `u64`
  handles; before 0.30 they were pointers. Errors and panics are
  reported through a `RustCallStatus` out-parameter: a one-byte code
  followed by a `RustBuffer`.
- **Foreign bindings**, one generator per language, which call those
  functions through the language's own FFI.

The foreign half needs only a C FFI that passes structs by value,
which is what `zuffi`'s layer 1 is. So an R backend for UniFFI is a
code generator whose output runs on `zuffi`, with no compiled code per
crate on the R side.

Memory never changes hands across allocators. R asks the library to
allocate and free every `RustBuffer`, so a crate built with a
different C runtime from R's is safe to load.

Two other Rust routes need nothing from this section. A crate that
exports a C API with a header, written by hand or produced by
`cbindgen` or by Diplomat's C backend, loads through layer 2. A
Diplomat backend for R, as an alternative to UniFFI, is set aside
(D7, §13.1).

### 7.2 `uniffi-bindgen-r`

A Rust crate and command, in its own repository
`pedrobtz/uniffi-bindgen-r`, built as the third-party Go and C#
generators are: a binary that depends on `uniffi_bindgen`,
`uniffi_meta` and `uniffi_udl` at one pinned UniFFI version and
renders templates. It reads a built library's embedded metadata.
UniFFI's own command has detected a library argument by itself since
0.31, and 0.33 can also read a crate's sources without building it.

Two things differ from those models as they stood on 2026-12-01. They
are built on UniFFI 0.31 and 0.32 and implement the `BindingGenerator`
trait, which 0.33.0 removed in favour of `BindgenLoader`; this crate
starts on 0.33 and the new entry point (D9). And UniFFI's
documentation now recommends its bindings IR pipeline to authors of
new generators while calling it unstable. The generator is built on
that pipeline (Q3, decided 2026-12-03 by the maintainer; below).

It writes one R source file per crate:

- `ffi_cdef()` declarations for every scaffolding function;
- a description, as data, of each record, enum, object and error;
- thin R functions, constructors and methods that pass those
  descriptions to `zuffi`'s runtime;
- the contract version and the per-function checksums the bindings
  expect.

The runtime in `zuffi`, written in C, does the rest: it lowers
arguments into `RustBuffer`s, makes the call, reads the call status
and lifts the result (D10). The wire format is big-endian with 32-bit
signed lengths, and UniFFI documents it as internal and free to change
between versions. One reader in C, checked against one contract
version, is easier to keep exact than byte handling repeated in every
generated file.

*Decided 2026-12-03 by the maintainer (M), answering Q3's first half:
the generator is built on UniFFI's bindings IR pipeline, pinned to
`uniffi_bindgen = "=0.33.0"` (and the matching UniFFI crates), with a
committed `Cargo.lock` that builds on rustc 1.88. Because zuffi reads
only contract version 33, any UniFFI upgrade is a deliberate step that
changes the runtime anyway, so the pipeline's instability costs little.
In return, the pipeline hands over FFI symbol names, checksums and type
lowering already resolved. Three controls go with it: snapshot tests of
the generated R over zuffi's fixture crate in the generator's
repository, on Linux, macOS and Windows; a thin generated file that
calls only the runtime's unexported constructors, with no byte handling
(D10); and, before the hand-written Stage 5 bindings were replaced, a
zuffi test comparing the generated bindings with them. Read
2026-12-03 in the 0.33.0 sources: the general IR
(`uniffi_bindgen::pipeline::general`, run on the output of
`BindgenLoader::load_pipeline_initial_root()`) carries everything the
bindings need: each namespace's FFI definitions with C signatures,
checksums with their symbols, callables with their scaffolding
function, argument, result and error types, objects' clone and free
functions, and enum shapes (flat errors included). Nothing fell back to
`ComponentInterface`.*

*Decided 2026-12-03 (Stage 6, #8), all (C):*

- *The command.* `uniffi-bindgen-r [--out-dir DIR] [--crate NAME]
  LIBRARY` reads a built library's metadata only, and writes one file
  per crate, `<crate>.R`, by default beside the library. It tries
  `cargo metadata` so that UDL crates in the current workspace find
  their UDL file, and goes on without it outside a workspace.
- *What a file holds.* `ffi_cdef()` declarations of the scaffolding
  functions it binds, written from the IR's FFI definitions; one
  `uniffi_crate()` call with the contract version and every checksum
  the library carries; one description per record, enum, error, custom
  type and object; then `uniffi_fn()` per function and constructor and
  `uniffi_method()` per method. The crate context is `.crate` and the
  library `.lib`, hidden from `ls()`. No path, date or platform detail,
  so every leg generates the same bytes.
- *Names.* A constructor is `<Object>_<constructor>` (`Counter_new`).
  A name R cannot write bare (`next`, `_x`) is quoted with backticks.
  The runtime's `namespace` is the crate name, UniFFI's symbol prefix
  (`uniffi_<crate>_fn_...`), so condition and object classes are
  `<crate>_<Name>`; a UDL namespace that differs from its crate name
  does not change them.
- *Left out.* What §7.3 excludes (async functions and methods, callback
  interfaces and trait objects, timestamps and durations, sets, boxed
  and external types, maps whose keys are not strings, `&mut [u8]`),
  methods and constructors of records and enums, objects' trait methods
  (`Debug`, `Display`, `Eq`, `Hash`, `Ord`), errors that are objects,
  types that contain themselves, and an enum variant with a field named
  `variant`. Each is left out with a comment in the file and a line on
  stderr; a function that uses one is left out with it. Default values of
  arguments are dropped: the argument is required.
- *`uniffi_load(path, bindings = NULL, int64 = c("double", "zuint"),
  unload = FALSE)`.*
  `path` is anything `ffi_dlopen()` opens, and `int64` and `unload`
  are passed to it, since the choices belong to the handle (D5, D16).
  With `bindings = NULL`, the file is the crate's name beside the file
  the loader opened: the file name without its extension and version,
  and, except for a `.dll`, without the `lib` cargo puts before it. A
  missing file is a `zuffi_load_error` naming the path expected. The bindings are
  evaluated with `sys.source()` in a new environment whose enclosure is
  zuffi's namespace, which is returned locked. If they fail, the library
  is closed and unloaded whatever `unload` says (D16), and the error
  raised as it was.
- *Where zuffi gets the generator.* `tools/uniffi-bindgen.sh` pins one
  commit of `pedrobtz/uniffi-bindgen-r`; `tools/ci/platform.sh` installs
  it there with `cargo install --locked --git ... --rev`. The fixture's
  bindings are checked in (`tests/testthat/bindings/`), and
  `test-uniffi-load.R` generates them again on every platform leg and
  compares the lines. `tools/uniffi-bindgen.sh regenerate` writes them
  again after the pin moves.

How values arrive in R:

- records become named lists;
- flat enums become strings, and enums with data become lists with a
  `variant` field;
- objects become environments holding the `u64` handle, stored whole
  and never as a double, with a finaliser that calls the crate's free
  function. Each method call clones the handle first, as the contract
  requires;
- errors become conditions with class `c("<crate>_<Error>",
  "uniffi_error", "zuffi_error")`;
- `Option<T>` becomes `NULL` or `T`, and 64-bit integers follow D5.

At load the runtime compares the library's contract version and each
checksum function's result with what the bindings expect, so a library
and bindings from different builds fail loudly instead of corrupting
memory.

### 7.3 What v0.1.0 of the Rust path supports

Functions, objects with constructors and methods, records, flat and
data-carrying enums, errors, `Option`, `Vec`, `HashMap` with string
keys, strings, owned bytes, borrowed bytes (`&[u8]`, passed as
`ForeignBytes` straight from a raw vector with no copy), the numeric
scalars, and custom types, which cross as their underlying type.

Not in v0.1.0:

- callback interfaces and foreign traits. They need vtables of R
  callbacks, and Rust may call them from any thread, which §4.5 can
  only refuse;
- async functions, whose completion callbacks arrive on other threads;
- `&mut [u8]`, which writes into the caller's buffer, and an R vector
  is a value;
- timestamps and durations, which carry nanoseconds that `POSIXct`
  cannot hold exactly, until the mapping is decided (Q8);
- external types shared between crates, and maps with other key types.

Decided 2026-12-03 (Stage 5, #7), all (C) except the contract version,
which is the maintainer's (D9):

- **The runtime's R interface is unexported.** Bindings are R code
  evaluated in an environment whose enclosure is `zuffi`'s namespace,
  and call `uniffi_crate(lib, namespace, contract, checksums)`,
  `uniffi_record()`, `uniffi_enum()`, `uniffi_error(flat =)`,
  `uniffi_custom()`, `uniffi_object(clone =, free =)`, `uniffi_fn()`
  and `uniffi_method()` (`R/uniffi.R`). Stage 6's generator writes
  these calls (§7.2); Stage 5's hand-written test bindings were replaced
  by generated ones.
- **Type text.** `i8` to `u64`, `f32`, `f64`, `bool`, `string`,
  `bytes`, `borrowed_bytes` (an argument only), `option<T>`,
  `sequence<T>`, `map<string, T>`, and the name of a type the crate
  described. A type that contains itself is refused when it is
  described: recursive records and enums need boxing that v0.1.0 does
  not read.
  *Decided 2026-12-23 (#73): an option directly inside an option
  (`option<option<T>>`, also through a custom type) is a `declare`
  error where it is used, since `None` and `Some(None)` would both be
  `NULL` in R; an option inside a sequence, map or record inside an
  option is not nested directly and crosses.*
- **Values.** A sequence of scalars, `bool` or strings is an atomic
  vector; any other sequence is a list. `NULL` is accepted as an empty
  sequence or map. A map is a named list whose names are unique and
  not `NA`. A record is a named list with exactly its fields, in any
  order, and lifts in declaration order. A flat enum is a string. A
  data enum lifts as `list(variant = , <fields>)`, a variant without
  fields included, and lowers from that list or, for a variant
  without fields, from its name. A custom type is its underlying
  type. Strings lower as UTF-8 whatever their declared encoding, and
  a string that is not valid UTF-8 or holds a NUL is an `encoding`
  error both ways.
  *Amended 2026-12-06 (#51, D18): a string lowers whatever the class of
  its character vector, and a factor is refused (§6). A map lifts in
  the order of its bytes, which is the order the crate's Rust code
  iterated it, for a `HashMap` no particular order; zuffi does not
  sort it, and `?uniffi_load` says to sort by name where order
  matters. A function or method that returns `()` returns `NULL`
  invisibly. An argument's error names its UniFFI type (`string`,
  `i32`), not the C type it crosses as. `uniffi_load()`'s environment
  has class `uniffi_module` and prints the crate, its library (or that
  it is closed), the contract version, `int64`, the functions with
  their arguments, the objects with their constructors and methods,
  and the records, enums and errors, and the custom types with the
  type each crosses as (#51).*
- **Lowering.** Every argument is converted and checked in R memory
  before anything reaches the library; then each object handle is
  cloned and each buffer is made with the crate's
  `rustbuffer_alloc` and filled, with no R between that and the call.
  A failed clone or allocation releases the clones and buffers already
  made. `rustbuffer_from_bytes` is not used: it takes an `int32_t`
  length that the allocation call does not need.
- **Lifting** runs under `R_UnwindProtect()`, so an R error while
  building the result (an `encoding` error, a value R cannot hold,
  memory) still frees the returned buffer and every handle in it not
  yet owned by an R object.
- **Objects** are environments of class `c("<namespace>_<Name>",
  "uniffi_object")` whose methods are reached with `$`. `ffi_free()`
  frees one at once; a method on a freed object raises `freed`, and
  one restored from a saved session raises `closed`. A live object
  counts as owned memory of its library (D11), so `ffi_close()` is
  `busy` while one lives. The finaliser frees the handle once, only in
  the process that received it, and not at exit (§4.4).
- **Errors.** A crate error is a condition of class
  `c("<namespace>_<Error>", "uniffi_error", "zuffi_error", "error",
  "condition")` with fields `variant` and `value` (the error as a
  value, a flat error as `list(variant, message)`), and the message
  `` `f()` failed with Error.Variant: <detail>``. New kinds join §4.6's:
  `contract` (contract version, checksum or scaffolding signature
  mismatch at load), `wire` (bytes that do not decode as their type,
  trailing bytes, an unknown status code, and status 3, cancelled,
  which only async calls return) and `panic` (a Rust panic, with its
  message).
- **Limits.** A length or count on the wire is an `int32_t`: lowering
  refuses a string, byte vector, borrowed bytes, sequence or map past
  2^31 - 1 bytes or elements with a `range` error; lifting refuses a
  negative length as `wire`. A whole buffer has no limit but memory.

### 7.4 Where the crate comes from

`zuffi` loads a library that already exists. Building the crate is the
user's job (`cargo build --release`), or a package author's who ships
the `cdylib`. Whoever builds it also runs `uniffi-bindgen-r`, installed
with `cargo install`, and keeps the generated `.R` file beside the
library.

The crate, the generator and the runtime must agree on one UniFFI
minor version, because UniFFI's contract version is its minor version
and each bump may break the contract. The load-time check enforces
this (D9).

CRAN does not accept pre-built binaries, so a CRAN package built on
this route would still compile its crate from source; the gain there
is that it writes no R glue by hand. The direct gain is for users,
servers and research code that load a crate at run time.

## 8. Testing

The family's assurance standard asks for oracles, not coverage. Each
item names what its result is compared with.

- **Fixture library.** C sources under `src/`, built at install time
  into a second shared object, so the tests need no compiler when they
  run and CRAN runs them too. If CRAN's checks object to a second
  object, the fixture moves into the package's own shared object
  behind `zuffi_test_` names.
- **Calls.** Every row of §6, through fixture functions that also
  exist as `.Call` entry points. Oracle: the `.Call` result.
- **ABI.** Generated signatures with more arguments than there are
  registers, mixing integers, doubles and by-value structs of every
  size class, in the manner of Rust's `abi-cafe`. Each callee folds
  its arguments into a checksum. Oracle: the same checksum computed by
  the leg's compiler calling the function directly.
- **Layout.** `ffi_sizeof()` and `ffi_offsetof()` for every fixture
  struct, with padding, nesting, `packed`, `aligned` and arrays.
  Oracle: a table the leg's compiler emitted at build time.
- **libffi's own tests.** Its suite is driven by DejaGnu, which the
  legs do not have. A CI script compiles and runs the `libffi.call`
  and `libffi.closures` programs against the vendored objects, outside
  R CMD check. They are not shipped in the package.
- **Parser.** A fuzz target over `ffi_cdef()` input, built without R,
  under ASan and UBSan. Round trip: declarations printed from the type
  table parse back to the same table.
- **Headers.** `ffi_include()` on the zstd, sqlite3 and libuv headers.
  Oracles: the type table from `c2mir` preprocessing must equal the
  one from `cc -E` on the same leg, and sizes and offsets of every
  struct must equal the compiler's. Not on CRAN.
- **Exactness.** Every integer type at its limits, both sides of 2^53,
  `NA`, non-UTF-8 strings, and both `int64` settings. Each lossy input
  must raise a classed error and never return a value.
- **Callbacks.** `qsort` with an R comparator; an error, an interrupt
  and a restart inside a callback, each arriving at its handler with
  the library's frames returned from normally; a callback called from a
  second thread, checking the thread error and that R survives; a
  callback tied to a library, still callable after its R object is
  dropped and collected.
- **Ownership.** 10⁵ calls that allocate, own and drop, with flat
  memory; use after `ffi_free()` is an error; a forked child frees
  nothing; `ffi_close()` refuses under a live pointer.
- **GC.** The call path and the finalisers under `gctorture`, on the
  family's schedule, and dispatched before any change to `PROTECT`,
  finaliser or handle code.
- **UniFFI runtime, on CRAN.** A mock scaffolding in the C fixture
  that allocates, fills and frees `RustBuffer`s and sets call
  statuses. Oracle: byte strings written by hand from UniFFI's format
  table.
- **UniFFI, in CI.** A fixture crate covering §7.3, built with cargo,
  with bindings generated and run on every leg, and UniFFI's own
  `fixtures/` crates where they fit §7.3. A library and bindings with
  different checksums must refuse to load. Skipped on CRAN, where the
  crate cannot be shipped built.

## 9. Performance targets

Measured by `tools/run-benchmarks`, recorded in
[benchmarks.md](benchmarks.md). First measured 2026-12-04 (Stage 9):
one row missed, `ffi_include("sqlite3.h")` (#37), fixed in Stage 10;
every row met on 2026-12-05.

*Decided 2026-12-04 (#38): the `.Call` row compares like with like.
`lib$f` is an R function around a `.Call`, as a hand-written binding
is, so the reference is `function(x) .Call(sym, x)`, not a bare
`.Call`.*

| Workload | Target |
| --- | --- |
| scalar call `double f(double)`, as `f <- lib$f; f(x)`, per call | under 1 µs |
| the same against `function(x) .Call(sym, x)` to compiled C | within 3× |
| `const double *` of 10⁶ elements | no copy; overhead as a scalar call |
| `const int *` of 10⁶ elements | no copy; the `NA` scan recorded |
| `ffi_include("sqlite3.h")`, first time | under 500 ms |
| a UniFFI method call with a string argument | under 5 µs |

The UniFFI row is three foreign calls: clone the handle, build the
`RustBuffer`, call the method. R's own dispatch, not libffi, is most
of the scalar row, which is why §13's first item is the one that buys
speed.

## 10. Roadmap

The stages, the spike's seven questions and its decision table
(formerly §10.1), and the release order (formerly §10.2) moved to
[roadmap.md](roadmap.md) on 2026-12-02. "The spike" below means its
Stage 0.

## 11. Acceptance criteria for v0.1.0

- Every row of §6 and every function in §5 has a passing test whose
  expected value comes from a source other than `zuffi`.
- §8 passes on every r-actions leg, and libffi's call and closure
  programs pass against the vendored objects.
- No integer or string conversion loses information without an error.
- No R jump crosses a foreign frame: the callback tests show the
  library returning normally before the condition is handled.
- The thread test leaves R alive.
- The UniFFI fixture crate passes, including the checksum test with a
  mismatched library, and the mock-scaffolding tests pass on CRAN's
  platforms.
- The shared object exports nothing but its registration entry (and
  the `zuffi_test_` names, if the fixture had to move into it), and
  contains no `abort`, `exit` or standard-stream symbol.
- R CMD check is clean on every leg, the fuzz corpus is clean under
  the sanitizers, and every §9 row is recorded.

## 12. Decisions

Marked **(M)** when the maintainer decided it and **(C)** when this RFC
decides it and the maintainer may overturn it.

- **D1 (M), 2026-12-01.** The name is `zuffi`, `zu` and FFI. The R
  prefix is `ffi_`. `RSimpleFFI` also exports `ffi_` names, so the two
  should not be attached together (Q1). Confirmed 2026-12-02.
- **D2 (C), revised in review.** `ffi_include()` preprocesses and then
  parses with `zuffi`'s own declaration parser. The preprocessor is
  `zumir`'s `c2mir` when `zumir` is installed and offers one, and the
  system compiler otherwise. `c2mir` is MIT, already in the family and
  needs no toolchain; TinyCC is LGPL and would add a second C front
  end; tree-sitter does not expand macros, which breaks most real
  headers. The first draft walked `c2mir`'s declarations instead; §4.3
  says why that cannot work. The costs: `zuffi` owns a full C
  declaration parser, and `zumir` must add a function that its "no
  file is read" build does not allow today. Revised 2026-12-02 after
  the spike: Windows uses the system compiler only (D15).
- **D3 (C), revised in review.** libffi 3.8.2 or later is vendored on
  every platform, Windows included, so that every leg runs the same
  version and its tests. It is built from checked-in configuration
  headers with no `configure` script. Taking it from Rtools is the
  fallback if the spike's first question fails, and only at that
  version or later.
- **D4 (C).** Declarations are C text, not signature codes (`"d)d"`) or
  constructor calls. Users read C headers, and C text is what they can
  paste.
- **D5 (C), revised in review.** Conversions are exact or raise an
  error, with no option to turn the check off. Two things are stated,
  not checked, because C does them to every caller: a double given to
  `float` rounds, and `NA_real_` reaches C as a NaN. 64-bit results
  are doubles when exact. A handle opened with `int64 = "zuint"`
  returns `zuint` types instead. The choice belongs to the handle and
  not to whether `zuint` happens to be installed, so that one script
  returns the same types on every machine.
- **D6 (C), revised in review.** Callbacks run only on R's main thread.
  A call from another thread returns the callback's `default` value
  and is reported on the next R-side call. This rules out UniFFI
  callback interfaces in v0.1.0 (§7.3).
- **D7 (C).** UniFFI rather than Diplomat for the Rust path. UniFFI has
  more users, more backends to learn from, and reads its metadata from
  the built crate. A crate with a C header needs neither (§7.1).
- **D8 (C).** `uniffi-bindgen-r` lives in its own repository, because it
  is a Rust crate released to crates.io on its own cycle. Its licence
  is MPL-2.0, so that code and templates from UniFFI and the Go and C#
  generators can be adapted.
- **D9 (C).** Each `uniffi-bindgen-r` release targets one UniFFI minor
  version, starting with 0.33, and carries it in its version as the Go
  and C# generators do (`0.1.0+v0.33.0`). `zuffi`'s runtime lists the
  contract versions it reads and refuses any other at load.
  *Decided 2026-12-03 by the maintainer (M), answering Q3's second
  half: the runtime reads exactly one contract version, 33 (UniFFI
  0.33). A library, or bindings, reporting any other version is
  refused at load with a classed `zuffi_contract_error` that names both
  versions. More versions may be added later.*
- **D10 (C).** The UniFFI wire format is read and written by `zuffi`'s
  C runtime, driven by type descriptions. Generated R files hold
  declarations, descriptions and thin wrappers, and no byte handling.
- **D11 (C).** The garbage collector never unloads a library. Owned
  pointers, callables and callbacks keep their handle reachable, and
  `ffi_close()` is explicit and refuses while any is alive.
  *As built, it refuses for owned pointers only: callables (Stage 2)
  and callbacks (Stage 7, §4.5) are not counted. Amended 2026-12-06
  (#57, D17): a callback made with `lib =` lives as long as the
  library stays loaded, past the close.*
- **D12 (C).** A construct `zuffi` cannot lay out or call makes the
  types and functions that use it incomplete, with a reason, and does
  not fail the declaration or the header. The error comes at the use.
- **D13 (C).** An R jump inside a callback is held with
  `R_UnwindProtect()` and continued with `R_ContinueUnwind()` after
  the foreign call returns. The first failure wins, and later
  callbacks in that call return `default` without running R.
- **D14 (C).** The Rust path is built before callbacks and headers.
  v0.1.0 carries all three layers, with `ffi_include()` using whichever
  preprocessors exist at release; no stage waits for another package.
- **D15 (M), 2026-12-02.** The spike's decision. Its seven answers are
  in [`RESULTS.md`](https://github.com/pedrobtz/zuffispike/blob/main/RESULTS.md)
  in `pedrobtz/zuffispike`, each with a CI run per leg. `zuffi` is
  built as designed, with these changes:
  - libffi is vendored and built with no `configure` (questions 1, 2),
    with the build findings of §4.8;
  - callbacks ship on every platform (question 3);
  - `ffi_include()` uses `c2mir` on Linux and macOS, with `__GNUC__`
    defined and the packed check widened to `aligned`, and the system
    compiler only on Windows, so a header that reaches `<windows.h>`
    needs Rtools there (question 4, §4.3, Q7);
  - the Rust path stays: UniFFI 0.33 was called by hand through libffi
    on every leg with cargo, Windows included (question 5);
  - plain `ffi_call()` meets §9's first two rows on every leg; libffi's
    call plans only help on SysV x86-64 and may be used everywhere
    (question 6);
  - `__int128` by value is refused on Windows (question 7, §6).
- **D16 (M), 2026-12-06.** `ffi_close()` unloads a library only when it
  was opened with `unload = TRUE`; `unload = FALSE` is the default of
  both `ffi_dlopen()` and `uniffi_load()` (#54, §4.7). The busy rule
  stays and the handle and its functions are always closed. zuffi keeps
  its loader reference rather than using `RTLD_NODELETE` or pinning: on
  macOS 27.2 an `RTLD_NODELETE` image dropped from dyld's list after
  `dlclose()` was mapped a second time on reopen, and promoting with
  `RTLD_NOLOAD | RTLD_NODELETE` did not prevent the thread crash. A
  failed `uniffi_load()` always gives its reference back, as CPython
  does on a failed import. Reopening a still-loaded path whose file
  changed since it was first mapped is a `zuffi_load_error` that says
  to restart R, since the loader would run the old code. Why: a C
  library with a running thread, unloaded from R, crashed the session
  later inside `Sys.sleep()`. macOS never unloads an image with
  thread-local variables (zuffi's own UniFFI fixture among them),
  musl's `dlclose()` unloads nothing and glibc defers while thread-local
  destructors are pending, so a `TRUE` default unloads mostly where C
  thread pools crash. CPython (ctypes and extension modules), Julia and
  R itself do not unload by default. The cost: with `FALSE`, a rebuilt
  library cannot be loaded again in the same session, and a Windows DLL
  stays locked; `unload = TRUE` keeps that loop.
- **D17 (M), 2026-12-06.** `ffi_close()` releases the callbacks made
  with `lib =` only when the library has really left the process:
  `unload = TRUE`, and the loader reports it no longer loaded after
  `dlclose()` (#57, §4.5). Otherwise they stay preserved until R exits
  or `ffi_free()` frees one. Why, on an expert's recommendation: since
  D16 a close keeps the library's code loaded, and a library that kept
  a callback's address (a registered handler, a thread pool's
  completion function) calls it after the close; released, that is a
  call into freed closure memory. A probe showed it: a stored
  callback, its R object dropped, a default `ffi_close()` and `gc()`,
  then the library calling it, crashed or reached another callback,
  and the same with `unload = TRUE` while a second handle kept the
  library loaded. Refusing the close while such a callback lives was
  set aside: a close with `unload = FALSE` frees nothing a callback
  uses, and the refusal would block closing any handle with a
  registered handler. The cost: one closure per callback, held until
  R exits.
- **D18 (M), 2026-12-06.** Strings and the UniFFI module's surface
  (#51, §6, §7.3), on an expert's recommendation. (1) A character
  vector crosses as its strings whatever its class, on the C and the
  UniFFI paths, as Rcpp, cpp11, reticulate and `.C()` pass them: a
  class adds nothing the library could read, and refusing it made the
  usual sources of HTML and text (`htmltools::HTML()`, `glue::glue()`,
  `shiny::markdown()`) need `unclass()`. Numbers and logicals with a
  class stay refused, and a factor's message suggests
  `as.character()`. (2) Errors on the UniFFI path name the UniFFI
  type, which is what the user's crate declares, through a `uniffi`
  member of the C runtime's `zwhere`, and no longer offer "a zuffi_ptr
  or NULL", which a UniFFI string does not take. (3) `uniffi_load()`'s
  environment has a class and a print method, for discovery: it
  printed as a bare `<environment>`. (4) A function or method that
  returns `()` returns invisibly, as an R function called for its side
  effect does and as a `void` C function already did. (5) A map keeps
  Rust's iteration order and the documentation says so: sorting would
  cost every call and claim an order the crate does not have.

## 13. Later versions, in the order they are expected

Each item says why it is worth doing and what it costs.

- **Vectorised calls**: `ffi_vectorise(lib$f)` calls a scalar C
  function over R vectors in a C loop, with one prepared call and an
  interrupt check between elements, where no foreign frame is live.
  Why: per call, R's dispatch costs more than libffi, so this is the
  largest speed gain available, and a pricing or special function
  applied to a column is the common case. Cost: recycling and `NA`
  rules; small.
- **Compiled callbacks**: a hot callback, such as a comparator or an
  ODE right-hand side, can be a native function from `zumir`'s
  `cfunction()` in place of an R closure. Why: it runs without R's
  interpreter, so at C speed and on any thread, free of the
  main-thread rule (D6). A function-pointer parameter already takes
  any `zuffi_ptr` (§6), so the cost is documentation, `ffi_callback()`
  accepting a `zumir` function and checking its signature against the
  declaration, and a test; small.
- **A bindings snapshot, then a package from a header**:
  `ffi_dump(lib)` writes the resolved declarations as flat
  `ffi_cdef()` text, which loads with no header, preprocessor or
  `zumir`. `ffi_package("zstd.h")` builds on it and writes an R
  package with `NeedsCompilation: no`. Why: users of such a package
  need neither headers nor a toolchain. Cost: the text is specific to
  a platform, so one snapshot per target; and the library found at run
  time may differ from the header used, so the package must check the
  library's version and that every declared symbol resolves. A struct
  whose layout changed between versions stays undetectable.
- **Binary distribution**, the equivalent of Julia's JLL packages
  built by BinaryBuilder: this design says nothing about where the
  shared library comes from. Two routes, neither open on CRAN, which
  allows a package neither to ship nor to download binaries: (a) load
  libraries from PyPI wheels, which already ship native binaries per
  platform at scale, which `uv` fetches fast, which pass through
  Nexus-style proxies, and which fit
  [`zur`](https://github.com/pedrobtz/py-zur) (RFC 0080); or (b)
  binary-only packages of library plus declarations, built per
  platform on r-universe. Why: a user who has neither a toolchain nor
  the library gets both from one install. Cost: licence tracking for
  every library shipped; glibc and macOS minimum versions (manylinux
  tags, deployment targets); declarations kept matched to each library
  version, as the snapshot above must be; and trust in third-party
  wheels.
- **Arrow columns**: parameters of type `struct ArrowArray *`,
  `ArrowSchema *` and `ArrowArrayStream *` accept and return the
  nanoarrow-compatible handles that `zuarrow` uses. Why: the Arrow C
  data interface is the zero-copy bulk lane that C and Rust libraries
  already speak, and it keeps exactness for the integer types R lacks.
  Cost: `zuarrow` in `Suggests`, and the interface's release-callback
  ownership rules; no new ABI work, since these are plain structs.
- **Callbacks from other threads**: queue the call to R's main thread
  and block the caller, for UniFFI callback interfaces and foreign
  traits and for C libraries with worker threads. Cost: R has no
  public way to wake its main loop, and a caller blocked on a main
  thread that is itself inside the same foreign call deadlocks.
- **Interruptible calls**: run a declared call on a worker thread
  while the main thread polls for interrupts, and on Ctrl-C call the
  library's own cancel function, such as `sqlite3_interrupt`. Why:
  long calls are the main complaint against `.Call()`. Cost: only for
  libraries with a thread-safe cancel, and callbacks then arrive off
  the main thread, so it follows the item above.
- **UniFFI without a generator step**: read the metadata that UniFFI
  embeds in the library's exported symbols and build the bindings at
  load, so `uniffi_load()` needs no `.R` file and the user no Rust
  tool. Why: it is the whole of "without glue" for Rust. Cost: readers
  for ELF, Mach-O and PE export tables, a decoder for a metadata
  format UniFFI treats as internal, and one decoder per UniFFI
  version.
- **Compiled stubs with `zumir`** (cffi's API mode, with no
  toolchain): generate a C wrapper that includes the real header and
  compile it with `c2mir`. Why: the compiler then checks the
  declaration, computes the layout, and can call `static inline`
  functions and expand function-like macros, none of which libffi can
  do; a compiled loop would also speed up vectorised calls. Call speed
  alone is no longer the reason, since libffi 3.7 has reusable call
  plans. Cost: `c2mir` ignores `packed`, fails `zumir`'s tests for
  structs passed through varargs on macOS arm64, and exists only on
  MIR's targets.
- **ALTREP views**: `ffi_view(ptr, n)` exposes a foreign array of
  `int32_t`, `double` or bytes as an R vector with no copy. Why:
  reading a large result without duplicating it. Cost: the memory must
  outlive the vector, so only for owned pointers; R code can write
  through it; `INT_MIN` reads as `NA`, which breaks the governing
  rule unless documented per view; and it must be copied when
  serialised.
- **UniFFI async**: map Rust futures onto `later` or a promise package.
  It needs callbacks from other threads first.
- **Any crate, from rustdoc JSON**: read a crate's public API with
  `cargo rustdoc --output-format json`, generate `extern "C"` shims for
  its FFI-safe subset (concrete types named by the user for generics,
  boxed values as owned pointers, borrows copied), build a `cdylib` with
  cargo and load it through layer 1. It waits until rustdoc's JSON
  format is stable, which it is not as of 2026-12-01.
- **A Python package**: no, Python already has `cffi`.

### 13.1 Considered and set aside

- **Signatures from debug information** (DWARF, BTF, PDB). Shipped
  libraries are stripped, BTF covers the kernel, and each format needs
  its own reader. The compiler's own `sizeof` and `offsetof` are a
  simpler oracle for the tests.
- **Signatures from symbol tables alone.** C symbols carry no types.
  C++ mangled names carry parameter types but no return type or
  layout.
- **WebAssembly components** (WIT, wasmtime). Typed, sandboxed and
  portable, which libffi is not. But a library must be rebuilt for
  WebAssembly and run by a component runtime, which is a large
  dependency. It is a different package, next to `nanowasm`, and the
  value mapping of §7.2 is the part that would carry over.
- **A Diplomat backend for R.** A second generator for fewer crates.
  Diplomat's C header output already loads through layer 2.
- **Objective-C.** Its runtime describes itself and can be called
  through libffi, but it is macOS only and has a small R audience.
- **COM.** Calls through a vtable already work, since a struct field
  that is a function pointer is callable. `IDispatch` and type
  libraries are another package.
- **GObject Introspection.** Its `.gir` files carry what §4.3's
  annotations supply by hand: ownership transfer, array lengths and
  nullability. Only for the GLib family; it could seed `annotate`
  lists one day.
- **libclang as the header front end.** The most faithful parser, and
  far too large to vendor. Where a leg has clang, its record-layout
  dump is a further oracle.
- **dyncall in place of libffi.** `rdyncall` covers it, and libffi has
  more ports and an active security process.
- **Guard pages, canaries and process isolation.** Past the checks of
  §4.4, memory safety is the sanitizers' job, and isolation is a
  different tool.
- **`ffi_callbacks(lib)`**, listing the callbacks a handle keeps alive
  (#57, D17). Only the user knows when the library has let go of a
  pointer, so an accessor invites freeing a callback that is still
  registered, which is the crash D17 records. The way out is to keep
  the callback's R object and `ffi_free()` it once the library has
  dropped the pointer, as `?ffi_callback` says. None of ctypes, cffi,
  LuaJIT or Julia lists live callbacks, and adding the accessor later
  is backwards-compatible.

## 14. Open questions

- **Q1.** Is the `ffi_` prefix worth the clash with `RSimpleFFI`, or
  should the prefix be `zf_`? This RFC keeps `ffi_` because it reads as
  what it does. *Answered 2026-12-02 by the maintainer: `ffi_` (D1).*
- **Q2.** Should `ffi_include()` cache parsed headers on disk between
  sessions, keyed by the header's hash? This RFC caches in memory only;
  §13's snapshot may make the question moot.
- **Q3.** Should `uniffi-bindgen-r` be written on UniFFI's bindings IR
  pipeline, which is recommended for new generators and unstable, or
  on `ComponentInterface`, which the Go and C# generators use? And can
  the runtime read more than one contract version at once? The
  generator's first release decides the first after reading the 0.33
  sources. *The second answered 2026-12-03 by the maintainer: one
  version, 33, for now; any other is refused at load naming both, and
  more may be added later (D9). The first answered the same day by the
  maintainer: the bindings IR pipeline, pinned to `uniffi_bindgen =
  "=0.33.0"` with a `Cargo.lock` that builds on rustc 1.88, under the
  risk controls of §7.2; the 0.33 sources showed that its general IR
  holds all the bindings need, so `ComponentInterface` was not used.*
- **Q4.** Should `zuffi` export a C API, so other family packages can
  reuse its type table and conversions? Nothing needs it yet.
- **Q5.** Is v0.1.0 a CRAN submission? The board's `CRAN intent`
  decides; this RFC assumes `Planned`, with the spike's second and third
  questions as the gate. *Gate passed 2026-12-02: both questions
  answered yes on every leg (D15).*
- **Q6.** Is a linear `NA` scan of every integer vector passed as a
  buffer the right price for D5, or should a parameter be allowed to
  declare that `INT_MIN` is data? *Answered 2026-12-02 by the
  maintainer: v0.1.0 always scans, and `NA` is an error. A per-parameter
  declaration waits until Stage 9's benchmarks show the scan's cost.*
- **Q7.** Should `ffi_include()` define `__GNUC__` when it runs
  `c2mir`, so that headers keep their `packed` attributes, at the risk
  of GNU extensions `c2mir` cannot preprocess? *Answered 2026-12-02:
  yes (§4.3, D15).*
- **Q8.** How should UniFFI timestamps and durations arrive: as a list
  of seconds and nanoseconds, which is exact, or as `POSIXct` and
  `difftime` with an error when nanoseconds would be lost?
- **Q9.** Should there be a handle for symbols already loaded in the
  process? `dlopen(NULL)` gives one on Unix; Windows has no equivalent,
  and it would expose R's own entry points.
