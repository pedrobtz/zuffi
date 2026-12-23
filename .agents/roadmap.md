# zuffi: roadmap

Status: draft 2026-12-02. Implements [design.md](design.md).
Target: v0.1.0, the first CRAN release.
Tracking: [v0.1.0 (#1)](https://github.com/pedrobtz/zuffi/issues/1), with one
sub-issue per stage; [CRAN-submission (#16)](https://github.com/pedrobtz/zuffi/issues/16).

Moved here from the design's §10 on 2026-12-02, with the portfolio's
identity, assurance and closing stages around it. The design's Stage 0
(the spike) keeps its number; its Stages 1 to 8 are Stages 2 to 9 here,
in the same order (D14), and its Stage 8 lost the release, which the
closing stages carry. The name was checked the same day: CRAN has no
`zuffi`, current or archived.

## Stages

| Stage | Title | CI | Issue | Pull request | Done |
| --- | --- | --- | --- | --- | --- |
| 0 | [Spike](#stage-0--spike) | n/a | [#2](https://github.com/pedrobtz/zuffi/issues/2) | [#20](https://github.com/pedrobtz/zuffi/pull/20) | 2026-12-02 |
| 1 | [Package identity](#stage-1--package-identity) | quick | [#3](https://github.com/pedrobtz/zuffi/issues/3) | [#21](https://github.com/pedrobtz/zuffi/pull/21) | 2026-12-02 |
| 2 | [Vendored libffi and scalar calls](#stage-2--vendored-libffi-and-scalar-calls) | full | [#4](https://github.com/pedrobtz/zuffi/issues/4) | [#22](https://github.com/pedrobtz/zuffi/pull/22) | 2026-12-02 |
| 3 | [Pointers, structs and ownership](#stage-3--pointers-structs-and-ownership) | full | [#5](https://github.com/pedrobtz/zuffi/issues/5) | [#23](https://github.com/pedrobtz/zuffi/pull/23) | 2026-12-03 |
| 4 | [Declaration parser](#stage-4--declaration-parser) | full | [#6](https://github.com/pedrobtz/zuffi/issues/6) | [#25](https://github.com/pedrobtz/zuffi/pull/25) | 2026-12-03 |
| 5 | [UniFFI runtime](#stage-5--uniffi-runtime) | full | [#7](https://github.com/pedrobtz/zuffi/issues/7) | [#26](https://github.com/pedrobtz/zuffi/pull/26) | 2026-12-03 |
| 6 | [uniffi-bindgen-r and uniffi_load()](#stage-6--uniffi-bindgen-r-and-uniffi_load) | quick | [#8](https://github.com/pedrobtz/zuffi/issues/8) | [#27](https://github.com/pedrobtz/zuffi/pull/27) | 2026-12-03 |
| 7 | [Callbacks](#stage-7--callbacks) | full | [#9](https://github.com/pedrobtz/zuffi/issues/9) | [#31](https://github.com/pedrobtz/zuffi/pull/31) | 2026-12-03 |
| 8 | [Headers with ffi_include()](#stage-8--headers-with-ffi_include) | quick | [#10](https://github.com/pedrobtz/zuffi/issues/10) | [#32](https://github.com/pedrobtz/zuffi/pull/32) | 2026-12-04 |
| 9 | [Benchmarks, README and vignette](#stage-9--benchmarks-readme-and-vignette) | quick | [#11](https://github.com/pedrobtz/zuffi/issues/11) | [#40](https://github.com/pedrobtz/zuffi/pull/40) | 2026-12-04 |
| 10 | [Assurance](#stage-10--assurance) | quick | [#12](https://github.com/pedrobtz/zuffi/issues/12) | [#43](https://github.com/pedrobtz/zuffi/pull/43) | 2026-12-04 |
| 11 | [Full CI](#stage-11--full-ci) | full | [#13](https://github.com/pedrobtz/zuffi/issues/13) | [#67](https://github.com/pedrobtz/zuffi/pull/67) | 2026-12-23 |
| 12 | [v0.1.0 readiness](#stage-12--v010-readiness) | full | [#14](https://github.com/pedrobtz/zuffi/issues/14) | [#112](https://github.com/pedrobtz/zuffi/pull/112) | 2026-12-23 |
| 13 | [Review](#stage-13--review) | full | [#15](https://github.com/pedrobtz/zuffi/issues/15) | [#113](https://github.com/pedrobtz/zuffi/pull/113) | 2026-12-23 |

Oracles, chosen here for every boundary:

- **Calls through libffi**: the same fixture function called through a
  `.Call` entry point; and, for the ABI, a checksum each callee folds
  its arguments into, compared with the checksum from the leg's
  compiler calling the function directly (design §8).
- **Struct layout**: a `sizeof`/`offsetof` table the leg's compiler
  emits at build time.
- **libffi itself**: its `libffi.call` and `libffi.closures` programs,
  compiled against the vendored objects by a CI script outside R CMD
  check.
- **C declaration text**: a round trip (declarations printed from the
  type table parse back to the same table), and the compiler's layout
  table for every fixture declaration.
- **Headers**: the type table from `cc -E` output against the one from
  `c2mir` output on the same leg, where both exist, and the compiler's
  sizes and offsets for every struct.
- **UniFFI wire format**: byte strings written by hand from UniFFI's
  format table, through a mock scaffolding in the C fixture; and a
  UniFFI 0.33 fixture crate built with cargo, whose Rust side checks
  what it received.
- **Strings**: `validUTF8()` and `iconv()` on the same bytes.
- **Callbacks**: `qsort`'s result against `order()`; the library's
  frames returned from normally before the condition reaches its
  handler, recorded by the fixture.
- **Ownership**: the fixture's own allocation counter, and RSS flat
  across 10⁵ calls.

## Stage 0 — Spike

**Issue.** [#2](https://github.com/pedrobtz/zuffi/issues/2), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** n/a: built and run outside this repository, in a throwaway
package `pedrobtz/zuffispike` on the r-actions legs.

**Goal.** Decide whether `zuffi` is built as designed, by answering the
seven questions below on every leg.

**Outcome (2026-12-02).** All seven answered in
[`RESULTS.md`](https://github.com/pedrobtz/zuffispike/blob/main/RESULTS.md),
each with CI runs per leg. Rows "all seven pass" and "7 fails on a leg"
(Windows) apply in full, and row 4 in part: `c2mir` fails only on
Windows, for headers that reach `<windows.h>`. Recorded as design D15;
Stages 2, 5 and 8 carry the findings.

**Work.**

1. **libffi from `Makevars`.** Does libffi 3.8.2, assembly files
   included, build from checked-in configuration headers and explicit
   rules, with Rtools' gcc on x86-64 Windows, clang on both macOS
   targets, and the r-devel gcc and clang containers? And on Windows
   on ARM, if r-actions has that leg?
2. **CRAN's checks.** Does that package pass `R CMD check --as-cran`
   with no note, once `abort` is remapped and symbols are hidden?
3. **Closures.** Does `ffi_closure_alloc()` succeed in R on every leg,
   and in the settings design §4.9 lists as unverified? Which mechanism
   does each target's build select?
4. **A preprocessor.** With upstream `c2mir` built with file includes
   on, since `zumir`'s copy has them off: does preprocess-only mode get
   through `sqlite3.h`, `zstd.h` and `uv.h` on each leg, and does a
   prototype declaration parser produce the same type table from its
   output as from `cc -E`? How often does the packed-struct check of
   design §4.3 fire? Measure Q7 both ways.
5. **UniFFI from R.** Call one function of a UniFFI 0.33 fixture crate
   by hand through libffi, passing and freeing a `RustBuffer` by value
   and reading a `RustCallStatus`, on Linux, macOS and Windows. Does
   every leg have cargo?
6. **Call overhead.** Measure design §9's first two rows, with
   `ffi_call()` and with libffi's call plans.
7. **`__int128`.** Does a by-value `__int128` round-trip on each leg?

<!-- markdownlint-disable MD013 -->
| Outcome | Decision |
| --- | --- |
| all seven pass | build `zuffi` as designed |
| 1 fails on Windows only | link the libffi in Rtools there, as RSimpleFFI does, if it is 3.8.2 or later; otherwise patch |
| 1 fails elsewhere | run libffi's `configure` at install time, and accept a `configure` script |
| 2 fails | stop, or publish outside CRAN; decide with the board's `CRAN intent` |
| 3 fails on a leg | ship without callbacks on that platform, and say so in `zuffi_info()` |
| 4 fails for `c2mir` | `ffi_include()` ships with the system preprocessor only; `zumir` is not asked for anything |
| 5 fails | ship layers 1 and 2; the Rust path becomes its own RFC, and Stages 5 and 6 leave this roadmap |
| 7 fails on a leg | `__int128` by value is refused there |
<!-- markdownlint-enable MD013 -->

**Tests.**

- Each question: the spike's CI run on every leg, linked from its
  `RESULTS.md`.

**Exit criteria.**

- `RESULTS.md` in the spike repository answers all seven questions,
  each with a CI run link per leg.
- The decision taken from the table is recorded in design §12, the
  design sections it changes are updated, and this roadmap is revised
  if a row other than the first applies.
- Q5 has an answer (the board's `CRAN intent`), from questions 2 and 3.

**Design.** [§4.8](design.md#48-vendoring-libffi),
[§4.9](design.md#49-limits-risks-and-what-was-not-verified),
[§9](design.md#9-performance-targets), [§10](design.md#10-roadmap).

## Stage 1 — Package identity

**Issue.** [#3](https://github.com/pedrobtz/zuffi/issues/3), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `quick`.

**Goal.** The repository is a real, checked package with the
portfolio's CI and assurance wiring, and no libffi yet.

**Work.**

- `DESCRIPTION`: Title, Description, `Authors@R` (`aut`, `cre`, `cph`),
  `Language: en-GB`, MIT licence, `Version: 0.0.0.9000`; libffi's
  copyright holders as `cph` arrive with Stage 2.
- `.Rbuildignore` with the entries the shared `r-package.md` rules list
  (pkg-init has added them).
- `R-CMD-check.yaml` calling r-actions `r-cmd-check.yml@v1` with
  `profile: auto` and the Windows R-devel runner row, and a free weekly
  `schedule:` slot.
- `native-checks.yaml` calling sanitizers, valgrind, rchk, analyzers,
  lto and cran-special; `gctorture.yaml` as its own caller. If a check's
  guard fails on the scaffold's registration-only C, as `sanitizers` did
  in zumir, it moves to Stage 2 and this roadmap records the deviation.
- `platforms.yaml` calling `platforms.yml@v1` with `tools/ci/platform.sh`,
  which runs nothing yet.
- `.agents/assurance.md` from `templates/assurance.md`, with the kinds
  `compiled`, `untrusted-input` (declaration text, headers, and bytes a
  library returns), `spec` (the C ABI through libffi, C declarations,
  UniFFI's wire format), `lifecycle` (library handles, `zuffi_ptr`,
  callbacks, UniFFI objects) and `emits` (`RustBuffer`s the crate
  reads). Each boundary, object and limit row starts as
  `gap #<issue of the stage that fills it>`. The `assurance.yml` caller
  with `ungated-jobs: fail`.
- The test runner: `tools/ci-run-tests.R`, shuffled with its seed
  printed, with coverage.
- `CLAUDE.md` (written by pkg-init) brought up to date with the
  workflows.

**Tests.**

- The package loads and unloads cleanly: `library()` then
  `unloadNamespace()` in a fresh session, in `tests/testthat/test-load.R`,
  replacing the scaffold's placeholder test.

**Exit criteria.**

- R CMD check passes on the quick profile, with 0 warnings and 0 notes
  apart from "New submission".
- A quick-profile pull request run finishes in under five minutes.
- `assurance.yml` passes on the new file.
- `test-load.R` exists and was seen to fail with the package's load
  broken.

**Deviation (2026-12-02).** `sanitizers` moved to Stage 2, as in
zumir: its UBSan job checks with `nm` that the installed object
references `__ubsan` symbols, and `R_init_zuffi()` alone gives the
compiler nothing to instrument (clang with `-fsanitize=undefined`,
checked locally: no `__ubsan` symbol). `native-checks.yaml` calls the
other five; `.agents/assurance.md` has `sanitizers` as `gap #4`.

**Design.** [§3](design.md#3-position-in-the-zu-family).

## Stage 2 — Vendored libffi and scalar calls

**Issue.** [#4](https://github.com/pedrobtz/zuffi/issues/4), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `full — first compiled code and a vendored library: sanitizers,
valgrind, rchk and every platform leg must see libffi before anything is
built on it; plus a dispatched step-20 gctorture run.`

**Goal.** libffi is vendored as the spike decided, and R calls scalar C
functions in a library it opened, exactly or with an error.

**Work.**

- libffi 3.8.2 or later under `src/vendor/libffi`, through
  `tools/vendor.sh`, which records the version, file list and patches;
  `Makevars` and `Makevars.win` with explicit rules; `abort` remapped;
  `$(C_VISIBILITY)` on every object; the CPU-without-a-target error.
  Start from the spike's `tools/vendor.sh`, `tools/patches/`, generated
  `fficonfig.h`, target wrappers and `Makevars`, with the build findings
  of design §4.8: the two patches, `abort` remapped in C and assembly,
  no `java_raw_api.c`, assembly with preprocessor flags only and no `.S`
  file at the top of `src/`, `all: $(SHLIB)` first, and a Windows
  `.def` exporting only the registration entry.
- The fixture library: C sources under `src/` built into a second
  shared object at install time, each function also a `.Call` entry
  point; and the build-time layout table (used from Stage 3).
- `tools/ci/libffi-tests.sh`: libffi's `libffi.call` programs against
  the vendored objects, run on Linux and as a step of
  `tools/ci/platform.sh` on macOS and Windows.
- `ffi_dlopen()` with the name lookup of design §4.7, `ffi_dlsym()`,
  `ffi_close()`, and the handle's `int64 =` setting.
- An unexported declaration entry that takes the parsed form of a
  signature (return and argument type names). Stage 4's parser
  produces the same form.
- The call path of design §4.1 for scalars, variadic calls with
  `ffi_arg()`, `errno` and `GetLastError()` capture with `ffi_errno()`
  and `ffi_last_error()`.
- `zuffi_info()` with the libffi version and target; later stages add
  their fields.
- `sanitizers` (UBSan and ASan) added to `native-checks.yaml`, moved
  here from Stage 1 (see its deviation), and its assurance row `done`.
- `.agents/assurance.md`: the "Calls through libffi" boundary and the
  integer-range limits filled.

**Tests.**

- Every scalar row of design §6, both directions: the `.Call` entry
  point on the same input, in `tests/testthat/test-scalars.R`.
- Exactness: every integer type at its limits, both sides of 2^53,
  `NA`, and both `int64` settings, each lossy input raising a classed
  `zuffi_error` and returning nothing, in `test-exact.R`.
- Variadic calls: `snprintf` in the fixture with typed `long`,
  `double` and `const char *` arguments against `sprintf()` in R; an
  untyped variadic argument refused, in `test-variadic.R`.
- `errno`: a fixture function that sets it, read back with
  `ffi_errno()`, in `test-errno.R`.
- Name lookup: stems resolved per platform, and the path the handle
  prints is the file opened, in `test-dlopen.R`.
- libffi's call programs: their own expected output, in
  `tools/ci/libffi-tests.sh`.
- Hidden symbols: `nm` on the built object shows only the
  registration entry and no `abort`, `exit` or standard-stream symbol;
  on Windows `objdump -p` shows one export, in
  `tests/testthat/test-symbols.R` (skipped on CRAN).

**Exit criteria.**

- Every `**Tests.**` line exists, compares against its oracle, and was
  seen to fail.
- A full-profile run green on the pull request, and a dispatched
  step-20 gctorture run green on its last commit.
- libffi's call programs pass on every leg.

**Deviation (2026-12-02).** The fixture library installs to `fixture/` instead of `libs/`: R CMD check reads every object in `libs/` as an R package library and gives a NOTE that `zuffi_fixture` registers no routines, which a library with no R in it has no reason to do (`src/install.libs.R`).

**CI (2026-12-02).** The full set ran green on the pull request before the merge; only the step-20 gctorture run was owed, and it was dispatched on `main` on 2026-12-03 ([run 47037800331](https://github.com/pedrobtz/zuffi/actions/runs/47037800331)).

**Design.** [§4.1](design.md#41-the-call-path),
[§4.6](design.md#46-errors-and-interrupts),
[§4.7](design.md#47-finding-and-loading-libraries),
[§4.8](design.md#48-vendoring-libffi), [§6](design.md#6-types), D3, D5.

## Stage 3 — Pointers, structs and ownership

**Issue.** [#5](https://github.com/pedrobtz/zuffi/issues/5), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `full — external pointers with finalisers, and structs passed by
value, whose ABI differs per platform leg; valgrind, ASan and a
dispatched step-20 gctorture run before anything builds on them.`

**Goal.** Pointers, buffers and structs cross in both directions, and
who frees what is decided and checked.

**Work.**

- `zuffi_ptr` with type tag, size and ownership mark; `ffi_new()`,
  `ffi_cast()`, `ffi_string()`, `ffi_own()`, `ffi_free()`.
- The layout engine: structs (with `packed` and `aligned`), unions,
  fixed arrays, nested structs; `ffi_sizeof()` and `ffi_offsetof()`.
- Structs by value as arguments and results; unions and packed structs
  refused by value.
- Vectors as buffers: `const T *` by address; `ffi_in()`, `ffi_out()`,
  `ffi_inout()` and `ffi_owned()` on the unexported declaration entry.
- The guards of design §4.4: type tags, cleared freed pointers, bounds,
  library reachability (D11) and `ffi_close()` refusing, fork, exit.
- The ABI checksum generator in `tools/`, its generated fixture
  functions checked in.
- `.agents/assurance.md`: the "Struct layout" boundary, the
  `zuffi_ptr` and library-handle objects, and the pointer-bounds limit.

**Tests.**

- ABI: generated signatures past the register count, mixing integers,
  doubles and by-value structs of every size class; the callee's
  checksum against the compiler's direct call, in `test-abi.R`.
- Layout: `ffi_sizeof()` and `ffi_offsetof()` for every fixture struct
  against the build-time table, in `test-layout.R`.
- Buffers: `const double *` and `const int *` passed with no copy (the
  fixture reports the address it saw), `NA` in an integer buffer
  refused, an `ffi_out()` buffer filled by the fixture, in
  `test-buffers.R`.
- `zuffi_ptr` sequences: use after `ffi_free()`, a wrong type tag,
  reads past a known size, `ffi_close()` under a live pointer, each an
  R error, in `test-ownership.R`.
- Ownership: 10⁵ allocate, own and drop calls against the fixture's
  allocation counter and flat RSS; a forked child frees nothing, in
  `test-ownership.R`.
- Strings: `ffi_string()` on UTF-8, Latin-1 and invalid bytes against
  `validUTF8()` and `iconv()`, in `test-strings.R`.

**Exit criteria.**

- Every `**Tests.**` line exists, compares against its oracle, and was
  seen to fail.
- A full-profile run green on the pull request, and a dispatched
  step-20 gctorture run green on its last commit.

**Deviation (2026-12-03).** "Flat RSS" is checked two ways: R's heap,
in cells after `gc()`, may not grow by 5,000 cells between two rounds
of 10⁵ (a leak of one cell in twenty pointers would show), and RSS by
no more than 32 MB, because R's allocator grows its heap in steps and
returns memory to the system when it chooses. The fixture's counter is
the exact oracle for the blocks themselves. Under gctorture, valgrind
and the sanitizers the round is 10³.

**Deviation (2026-12-03).** The tests of wrong tags live in
`test-pointers.R`, and those of known sizes in `test-ownership.R` and
`test-strings.R`; struct members as well as elements are bounds-checked.
Types are declared through the unexported `ffi_declare_type()` until
Stage 4's parser (design §4.4, decisions of 2026-12-03).

**Design.** [§4.1](design.md#41-the-call-path),
[§4.4](design.md#44-memory-and-ownership), [§6](design.md#6-types), D11.

## Stage 4 — Declaration parser

**Issue.** [#6](https://github.com/pedrobtz/zuffi/issues/6), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `full — a parser of untrusted text in C: ASan, valgrind and the
fuzz harness must be clean before the UniFFI bindings and ffi_include()
feed it.`

**Goal.** Every fixture function and type is declared from C text with
`ffi_cdef()`, and the unexported entry of Stage 2 is reached only
through the parser.

**Work.**

- `ffi_cdef()`: functions, `struct`, `union`, `enum`, `typedef`,
  declarators of any depth, `#define` constants, integer constant
  expressions with `sizeof` and casts; the extensions design §4.2
  honours, ignores and skips; a per-handle type table and a parsed-type
  cache.
- Incomplete types and functions with a reason (D12);
  `ffi_functions()`.
- `zuffi_enum` results, printed by name.
- Errors with line and column.
- The parser built without R headers, so a fuzz target and C tests can
  link it alone; `fuzz.yaml` calling r-actions `fuzz.yml` with a
  `reach-floor`.
- `.agents/assurance.md`: the "C declaration text" boundary, and the
  `fuzz` and `fuzz-reach` checks.

**Tests.**

- The whole fixture declared by text: every Stage 2 and 3 test passes
  through `ffi_cdef()` instead of the unexported entry.
- Round trip: declarations printed from the type table parse back to
  the same table, over the fixture and the fuzz corpus, in
  `test-cdef.R` and the fuzz harness.
- Layout of parsed declarations, `packed`, `aligned`, `#pragma pack`
  included: the build-time compiler table, in `test-cdef-layout.R`.
- Incomplete constructs (bit-field, `_Complex`, `_Atomic`, `long double`
  by value): the declaration succeeds, the use raises a `zuffi_error`
  naming the reason, and `ffi_functions()` lists it, in
  `test-incomplete.R`.
- Enums: shared values and flag values print every matching name, in
  `test-enum.R`.
- Malformed input: an error with the right line and column, and the
  handle's type table unchanged after a mid-text failure, in
  `test-cdef-errors.R`.

**Exit criteria.**

- Every `**Tests.**` line exists, compares against its oracle, and was
  seen to fail.
- The fuzz target clean under ASan and UBSan on its corpus, at or above
  its `reach-floor`.
- A full-profile run green on the pull request.

**Deviation (2026-12-03).** The unexported `ffi_declare_type()` and
`ffi_declare_typedef()` of Stage 3 are gone: layouts come from the
parser, and typedefs resolve in it. The fixture's types and
declarations moved into plain C headers that the compiler builds the
fixture from and the tests give `ffi_cdef()`, so the two read the same
text; Stage 3's structs gained tags for that. The limits (nesting 256,
objects 2^53 - 1 bytes, alignment 2^28) are straddled in
`test-cdef-layout.R`, and the restored-session case of the type table
in `test-cdef-errors.R`. libFuzzer is not in Apple's clang, so the
harness was run locally as a standalone driver (`-DZUFFI_FUZZ_MAIN`)
under ASan and UBSan, over the seed corpus and about 1.2 million
mutations of it; the coverage-guided run is CI's. The decisions are in
design §4.2, "Decided 2026-12-03".

**Design.** [§4.2](design.md#42-declarations-ffi_cdef),
[§6](design.md#6-types), D4, D12.

## Stage 5 — UniFFI runtime

**Issue.** [#7](https://github.com/pedrobtz/zuffi/issues/7), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `full — a C decoder of bytes a library returns, and object
handles with finalisers; and the fixture crate needs cargo on every
platform leg, which design §4.9 lists as unverified.`

**Goal.** A UniFFI 0.33 crate is callable from R through bindings
written by hand, with every value of design §7.3 crossing exactly.

**Work.**

- The runtime in C (D10): lowering into and lifting out of
  `RustBuffer`s, driven by type descriptions; `RustCallStatus`;
  `ForeignBytes` from a raw vector; object handles as `u64`, cloned per
  call, freed by a finaliser that keeps the library reachable; error
  conditions with class `c("<crate>_<Error>", "uniffi_error",
  "zuffi_error")`.
- The contract versions the runtime reads, and the checksum comparison
  at load (D9).
- The mock scaffolding in the C fixture.
- A fixture crate covering design §7.3 under `tools/uniffi-fixture/`,
  built with cargo by a Linux job and by steps of
  `tools/ci/platform.sh`; its bindings written by hand.
- `zuffi_info()` gains the UniFFI contract version.
- From the spike (question 5): the fixture crate and its `Cargo.lock`
  pinned to versions that build on rustc 1.88; UniFFI 0.33's contract
  version is 33; an MSVC-built crate loads into Rtools' R; a lowered
  buffer is copied into R and freed before anything can jump; `NA` is
  refused for every integer argument, since `NA_integer_` is
  `INT32_MIN`; Rust's panic hook prints to stderr before UniFFI catches
  the panic, so the condition must carry the message.
- `.agents/assurance.md`: the "UniFFI wire format" boundary (read and
  emitted), the UniFFI object, and the 32-bit length limit.

**Tests.**

- Wire format, on CRAN: every type of design §7.3 lowered and lifted
  through the mock scaffolding, against byte strings written by hand
  from UniFFI's format table, in `test-uniffi-wire.R`.
- Length limit: buffers of `2^31 - 2`, `2^31 - 1` and `2^31` bytes, the
  last refused, against the mock (skipped where memory is short), in
  `test-uniffi-wire.R`.
- Fixture crate, in CI: every function and method, with the crate's
  Rust side asserting what it received, in `test-uniffi-fixture.R`
  (skipped on CRAN).
- Errors and panics: a Rust `Err` arrives as its classed condition, a
  panic as an R error, in `test-uniffi-fixture.R`.
- Object sequences: method after free, clone count after 10⁵ calls
  (the crate's own counter), a forked child freeing nothing, in
  `test-uniffi-objects.R`.
- Checksums: a library and bindings from different builds refuse to
  load, in `test-uniffi-fixture.R`.

**Exit criteria.**

- Every `**Tests.**` line exists, compares against its oracle, and was
  seen to fail.
- The fixture crate builds and passes on every leg.
- A full-profile run green on the pull request, and a dispatched
  step-100 gctorture run green on its last commit.

**Deviation (2026-12-03).** The 2^31 straddle is run on byte vectors,
owned and borrowed, and only on the Linux legs of `platforms.yaml`
(`ZUFFI_TEST_BIG_MEMORY=1`), where 16 GB holds the three copies it
needs; strings share the check but cannot be straddled, since an R
string holds at most 2^31 - 1 bytes, and sequences and maps of 2^31
elements would need tens of gigabytes. Every length goes through one
check in `src/zuffi_uniffi.c`, and a claimed length past what remains
is refused as `wire` by mock tests at 2^31 - 1. The fixture crate is
built by `tools/ci/platform.sh` on every leg, its two Linux legs
included, so no separate Linux job was added. The crate's object tests
(strong count after 10^5 calls, live objects back to their count) are
in `test-uniffi-fixture.R`, the mock's (clones, frees, fork, unwind,
restored session) in `test-uniffi-objects.R`. That finalisers do not
run at exit has no observable oracle, and is not tested. The decisions
are in design §7.3, "Decided 2026-12-03"; the contract version is the
maintainer's (D9).

**Design.** [§7.1](design.md#71-why-uniffi),
[§7.3](design.md#73-what-v010-of-the-rust-path-supports),
[§4.6](design.md#46-errors-and-interrupts), D9, D10.

## Stage 6 — uniffi-bindgen-r and uniffi_load()

**Issue.** [#8](https://github.com/pedrobtz/zuffi/issues/8), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `quick`. The generator is Rust in its own repository; this
repository adds R code over Stage 5's runtime.

**Goal.** Bindings are generated, not written, and `uniffi_load()` loads
a crate with them.

**Work.**

- `pedrobtz/uniffi-bindgen-r` (MPL-2.0), on UniFFI 0.33 and
  `BindgenLoader`, writing the one R file per crate of design §7.2;
  its own pull request and CI. Q3 decided first and recorded in the
  design.
- `uniffi_load()`, with `bindings` defaulting to the file beside the
  library.
- The hand-written fixture bindings replaced by generated ones.

**Tests.**

- Generated bindings: every Stage 5 fixture test passes unchanged
  against them, in `test-uniffi-fixture.R`.
- Mismatched builds: bindings from one build and a library from
  another refuse to load, naming the function whose checksum differs,
  in `test-uniffi-load.R`.
- `bindings` default: found beside the library; a missing file is an
  error naming the path expected, in `test-uniffi-load.R`.

**Exit criteria.**

- Every `**Tests.**` line exists, compares against its oracle, and was
  seen to fail.
- The generator's repository has green CI on the commit this
  repository's CI uses.
- R CMD check passes on the quick profile.

**Deviation (2026-12-03).** The test comparing the generated bindings
with the hand-written ones (`test-uniffi-generated.R`: every function's
declaration, type descriptions and checksums) was run, and seen to
fail on a changed type, checksum and field order, in the commit that
added the generated file beside the hand-written one; it went with the
hand-written file in the next commit, since nothing was left to compare.
The mismatched-build test moved from `test-uniffi-fixture.R` to
`test-uniffi-load.R`, through `uniffi_load()`. `uniffi_load()` takes
`int64` as `ffi_dlopen()` does, which design §5 did not list; the fixture
tests load with `int64 = "zuint"`. The generator is pinned by commit in
`tools/uniffi-bindgen.sh` and installed by `tools/ci/platform.sh`, so its
repository's CI on that commit is the evidence for the second exit
criterion. The tier stays `quick`: no C, `PROTECT`, finaliser or handle
changed. `mock_handle()` moved from `test-uniffi-objects.R` to
`helper-uniffi.R`, because `tools/ci-run-tests.R` shuffles a file's
top-level expressions and the definition then ran after tests that use
it. The decisions are in design §7.2, "Decided 2026-12-03"; Q3's answer
is the maintainer's.

**Design.** [§7.2](design.md#72-uniffi-bindgen-r),
[§7.4](design.md#74-where-the-crate-comes-from), D8, D9.

## Stage 7 — Callbacks

**Issue.** [#9](https://github.com/pedrobtz/zuffi/issues/9), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `full — libffi closures use a different mechanism on each
platform leg, R jumps are held across foreign frames, and a callback
from another thread must not touch R: the platform legs, ASan, valgrind
and threadcheck.`

**Goal.** R functions are C function pointers, and no R jump crosses a
foreign frame.

**Work.**

- `ffi_callback()` through `ffi_closure_alloc()`, with `lib =` and
  `default =`; refusal with a `zuffi_error` where closures cannot be
  made, reported by `zuffi_info()`.
- The unwind protocol of D13 with a pending slot per foreign call.
- The thread rule of D6 and `zuffi_thread_error`; a callback failing
  outside any call becomes a warning.
- `tools/ci/libffi-tests.sh` gains libffi's `libffi.closures` programs.
- `.agents/assurance.md`: the callback object, with its unwind guard.

**Tests.**

- `qsort` with an R comparator, against `order()`, in
  `test-callback.R`.
- Jumps: an error, an interrupt and a restart inside a callback, each
  reaching its handler after the fixture records its frames returning
  normally; later callbacks in the call return `default`, in
  `test-callback-unwind.R`.
- Threads: a callback called from a second fixture thread returns
  `default`, the next call raises `zuffi_thread_error`, and R survives,
  in `test-callback-thread.R`.
- Lifetime: a callback tied to a library still callable after its R
  object is dropped and collected, in `test-callback.R`.
- libffi's closure programs: their expected output, in
  `tools/ci/libffi-tests.sh`.

**Exit criteria.**

- Every `**Tests.**` line exists, compares against its oracle, and was
  seen to fail.
- A full-profile run green on the pull request, threadcheck included,
  and a dispatched step-100 gctorture run green on its last commit.

**Deviation (2026-12-03).** `ffi_close()` releases the callbacks made
with its `lib` instead of refusing while they are alive, as D11 reads
and as callables already did; a callback outside its library's life is
the caller's to avoid, as a pointer into it is. `ffi_cast()` to a
pointer-to-function type returns a callable (design §6's "`zuffi_ptr`,
callable" row, left to this stage by Stage 4); without it a callback
could only be tested through the fixture. Function-pointer types stay
`void *` in the type grammar, so a callback's signature is not checked
against the parameter it is passed to. The thread report is raised by
the next call of any kind, the reading of a fixture counter included,
so the thread test reads the counters after raising it. A callback
failing in a finaliser warns at top level, where R prints every
finaliser's warnings out of reach of handlers: the warning is tested
through `ffi_free()`, and the finaliser path with a callback that
succeeds. The real-SIGINT test runs on Unix only, in a child R. In
`libffi.closures`, `closure_mmap_failure.c` runs only on x86-64 Linux,
the only target its `dg-do` names. The pull request's fuzz run found a
Stage 4 parser defect, fixed here with a seed in `tools/fuzz/corpus` and
a test in `test-cdef-errors.R`: a storage-class keyword in a
parenthesised declarator (`typedef void (static(void));`) was read as
the name declared, and printed back as text that does not parse. The
callback decisions are in design §4.5, "Decided 2026-12-03".

**Design.** [§4.5](design.md#45-callbacks), D6, D13.

## Stage 8 — Headers with ffi_include()

**Issue.** [#10](https://github.com/pedrobtz/zuffi/issues/10), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `quick`. It adds a preprocessing step in front of Stage 4's
fuzzed parser; header differences between platforms are fixed here if
`Full CI` finds them, and nothing later builds on them.

**Goal.** A header is all it takes to call a library.

**Work.**

- `ffi_include()` with `preprocessor = "auto"` and `"cc"` (`R CMD
  config CC`), `include`, `defines` and `annotate`; the constants
  probe; the in-memory cache. On Windows `"auto"` is the system
  compiler only, and without Rtools the error says so (D15).
- The `c2mir` route through `zumir` on Linux and macOS, with
  `__GNUC__` defined and the packed-struct check of design §4.3
  (`packed`, `aligned`, `pragma pack`), only if a released `zumir` has
  the function design §4.3 asks for; otherwise it waits (see After
  0.1.0) and `"auto"` names both preprocessors in its error.
- `zstd.h`, `sqlite3.h` and `uv.h` as test fixtures under
  `tests/testthat/headers/`, with their licences.
- `zuffi_info()` gains the preprocessors found.
- `.agents/assurance.md`: the "Headers" boundary.

**Tests.**

- The three headers: struct sizes and offsets against the compiler's,
  and, where `zumir` offers it, the `c2mir` type table against the
  `cc -E` one, in `test-include.R` (skipped on CRAN). The spike's
  `R/q4.R` comparison is the starting point.
- The packed check: a header with `#pragma pack`, one with `packed`
  and one with `aligned` behind `__GNUC__`, each raising the error
  under `c2mir` and laid out right under `cc`, in `test-include.R`.
- Annotations: `ZSTD_compress` with `ffi_out()`/`ffi_in()` round-trips
  through `ZSTD_decompress` where libzstd is installed, in
  `test-include.R`.
- Constants: every evaluable object-like macro of the fixture header
  against the value `cc` prints for it, in `test-include-constants.R`.
- Missing pieces: no preprocessor, and a missing hosted header, each an
  error naming what is missing, in `test-include.R`.

**Exit criteria.**

- Every `**Tests.**` line exists, compares against its oracle, and was
  seen to fail.
- R CMD check passes on the quick profile.

**Outcome (2026-12-04).** `ffi_include()` runs on the system compiler
only: no `zumir` release offers the preprocessing function design §4.3
asks for (0.1.0 is the only one), so the `c2mir` route waits under
After 0.1.0, as this stage's Work allowed, and `"auto"`'s error names
both preprocessors. Deviations from **Tests**, recorded the same day:

- The two `c2mir` halves wait with the route: the `c2mir` type table
  against the `cc -E` one, and the packed check raising its error
  under `c2mir`. The packed, aligned and `#pragma pack` headers are in
  `tests/testthat/headers/packed/` and are laid out right under `cc`
  (`test-include.R`); they are the inputs the check's test will use.
- The libzstd round trip runs where libzstd is installed, and must run
  on the Linux legs of `platforms.yaml` (`ZUFFI_REQUIRE_LIBZSTD=1` in
  `tools/ci/platform.sh`), where `libzstd.so.1` is always present.

The headers asked three things of Stage 4's parser, fixed here (design
§4.3): Apple block pointers, enums with a fixed underlying type, and
64-bit constants that a double holds exactly.

**Design.** [§4.3](design.md#43-headers-ffi_include), D2.

## Stage 9 — Benchmarks, README and vignette

**Issue.** [#11](https://github.com/pedrobtz/zuffi/issues/11), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `quick`.

**Goal.** The targets of design §9 are measured, and a reader can start
from the README and the Get started vignette.

**Work.**

- `tools/run-benchmarks`, with the results in `.agents/benchmarks.md`.
- README.
- `vignettes/zuffi.Rmd` evaluated (the `pkg-docs` skill), except the
  UniFFI chunk, which needs a built crate; `uniffi-bindgen-r` published
  to crates.io before the vignette names it.

**Tests.**

- Benchmarks: each design §9 row recorded with the machine and leg,
  against its target, in `.agents/benchmarks.md`.
- The vignette's evaluated output: knitted by R CMD check.

**Exit criteria.**

- Every design §9 row recorded; a missed target has an issue or a
  design change.
- R CMD check passes on the quick profile, the vignette included.

**Done 2026-12-04.** Every §9 row is in
[benchmarks.md](benchmarks.md), measured on one local machine (CI does
not run the benchmarks). One target missed:
`ffi_include("sqlite3.h")` the first time
([#37](https://github.com/pedrobtz/zuffi/issues/37)), fixed in Stage
10. The `.Call` row was met once the maintainer settled what it
compares with: an R function around `.Call`, not a bare `.Call`
([#38](https://github.com/pedrobtz/zuffi/issues/38), design §9). The fixture crate
gained `Counter::add_len()`, a method with a string argument, for the
UniFFI row. Deviation, recorded the same day: `uniffi-bindgen-r` is not
on crates.io, and is not published in this stage (the maintainer's
call). The vignette links its repository and shows its command line on
a built library, but gives no install command; it says the generator
is not on crates.io yet. The UniFFI chunk is not evaluated.

**Design.** [§9](design.md#9-performance-targets),
[§5](design.md#5-public-r-api-complete-v010-surface).

## Stage 10 — Assurance

**Issue.** [#12](https://github.com/pedrobtz/zuffi/issues/12), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `quick`.

**Goal.** The package meets the shared `assurance.md` rules for its
five kinds. No new features.

**Work.**

- `alloc-failure.yaml` calling r-actions `alloc-failure.yml`, and
  `mutation` on a schedule over the C tests.
- Every row of `.agents/assurance.md` filled.
- The mutation survivors and the fuzz-reach and native-coverage gap
  lists read; the ones that are missing oracles filed as issues.
- Added 2026-12-04, the maintainer's decision: the tests of
  [#29](https://github.com/pedrobtz/zuffi/issues/29) (a UDL-defined
  crate) and [#30](https://github.com/pedrobtz/zuffi/issues/30) (a
  failed `uniffi_load()` closes the library), and `ffi_include()`
  under design §9's 500 ms
  ([#37](https://github.com/pedrobtz/zuffi/issues/37)), the one
  target Stage 9 missed.

**Tests.**

- Each filed gap names the oracle it lacks; the tests that close gaps
  in this stage name theirs, in the files the rows point to.

**Exit criteria.**

- `assurance.yml` green.
- Every remaining `gap #<issue>` closed, or moved under "After 0.1.0"
  with a reason.

**Done 2026-12-04.** `alloc-failure.yaml` and `mutation.yaml` wired,
both weekly and by dispatch; Mull runs over the parser alone, against
`tools/ctest/cdef_test`, a new C test of the parser with no R (the rest
of the C calls R and has no test outside it). The two `gap #12` rows are
facts. #29 (a UDL-defined crate, `tools/uniffi-udl-fixture`), #30 (a
failed `uniffi_load()` closes its library, seen by the system loader)
and #37 (`ffi_include("sqlite3.h")` 385 ms the first time, from 655:
each type text is read once a session) are done. The native-coverage
gap list of main (118a6f8) was read: what lacks an oracle is filed as
[#41](https://github.com/pedrobtz/zuffi/issues/41) (call paths) and
[#42](https://github.com/pedrobtz/zuffi/issues/42) (parser constant
expressions), each a `gap` row. Fuzz reach on the scheduled run of
2026-12-04: 91.6% of the parser's lines, 84.8% of its branches, 165 of
166 functions (the floor is 85% of lines). `oom()`, which no test
enters (native coverage), is what alloc-failure's target pattern needs
reached. Deviation, recorded the same day: the first mutation and
alloc-failure runs, and so the survivors, can only be read once the
workflows are on `main` (a dispatch needs the file on the default
branch); Stage 11 dispatches them and reads them. #41 and #42 land
before 0.1.0, in their own pull request after this stage (the
maintainer's decision, 2026-12-04); the exit criterion's second line is
carried into Stage 11, whose exit criteria now include them.

**Design.** [§8](design.md#8-testing).

## Stage 11 — Full CI

**Issue.** [#13](https://github.com/pedrobtz/zuffi/issues/13), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `full`.

**Goal.** The default branch's code passes the whole r-actions set. No
new features.

**Work.**

- Run the full profile (`full-ci` label) and fix what it finds:
  valgrind, ASan, every platform leg, `nosuggests` (`zuint`, `zumir`),
  `nold`, cran-special.
- Dispatch gctorture at step 100 on the branch and fix what it finds,
  with any open `gctorture` issue the scheduled run filed.
- Dispatch `mutation.yaml` and `alloc-failure.yaml` on `main` and read
  them: a survivor or failure that shows a missing oracle is a test here
  or an issue (Stage 10's deviation).
- Added 2026-12-04: [#41](https://github.com/pedrobtz/zuffi/issues/41)
  and [#42](https://github.com/pedrobtz/zuffi/issues/42), Stage 10's
  gaps, closed before this stage merges, by
  [#45](https://github.com/pedrobtz/zuffi/pull/45) (with #44).

**Tests.**

- Each fix: a test that failed before it, in the file of the stage
  whose code it fixes.

**Exit criteria.**

- A full-profile run green on the pull request, a dispatched one green
  on the merge commit, and a dispatched step-100 gctorture run green on
  the pull request's last commit.

**Done 2026-12-23.** The `nosuggests` and `nold` jobs were off in the
caller (r-actions' default), so no full run had checked either; they run
now in the full profile. The rest of the full set was green on `main`'s
head (`c0734d1`) from the scheduled runs of 2026-12-13, and gctorture
step 100 from 2026-12-07. `alloc-failure` handled all 3000 injected
failures, 669 of them reaching the parser's "out of memory". `mutation`:
860 of 1629 parser mutants survive `tools/ctest/cdef_test`, which is
filed as [#66](https://github.com/pedrobtz/zuffi/issues/66). Mutation is
reported and never gated, so #66 is not a gate for 0.1.0.
The first `nosuggests` run found two defects, fixed here:
`tests/testthat.R` loaded testthat unguarded, and every callback
segfaulted on that leg, because `-fcf-protection` in `CFLAGS` reached
libffi's C but not its assembly, which then disagreed on the trampolines'
size ([#68](https://github.com/pedrobtz/zuffi/issues/68)).

**Design.** [§11](design.md#11-acceptance-criteria-for-v010).

## Stage 12 — v0.1.0 readiness

**Issue.** [#14](https://github.com/pedrobtz/zuffi/issues/14), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `full`.

**Goal.** The package is version 0.1.0 and everything CRAN reads is in
place.

**Work.**

- `Version: 0.1.0` and the matching `NEWS.md` heading.
- `cran-comments.md` listing the r-actions CI legs as test
  environments.
- Suggested packages: CRAN requires each to be on CRAN or its
  repository named in `Additional_repositories`. If `zuint` or `zumir`
  is not on CRAN, it is named there or dropped from `Suggests` for this
  release.
- `urlchecker::url_check()` and `spelling::spell_check_package()` clean.

**Tests.**

- No new behaviour; the checks above are the oracle.

**Exit criteria.**

- A full-profile r-actions run green on the merge commit.
- `urlchecker` and `spelling` clean.

**Done 2026-12-23.** `Version: 0.1.0` and its `NEWS.md` heading;
`cran-comments.md` lists the r-actions legs; zuint, not on CRAN, is
named in `Additional_repositories` (pedrobtz.r-universe.dev);
`inst/WORDLIST` holds the 61 names `spelling` flagged, none a typo;
`urlchecker` clean. Deviation, recorded the same day: 0.1.0 goes to
r-universe first (`r-universe-plan.md` in pedrobtz/packages; CRAN
optional since 2026-12-18), so the CRAN-only parts wait for a
submission: no submission, tag, GitHub release or `.9000` bump, and
`Remotes:` stays. Stage 11's merge commit (`f218b09`) has the same tree
as the pull request head its full run and step-100 gctorture run passed
on, so no separate dispatch was made there; the full set is dispatched
on `main` after the Review stage's merge.

**Design.** [§11](design.md#11-acceptance-criteria-for-v010).

## Stage 13 — Review

**Issue.** [#15](https://github.com/pedrobtz/zuffi/issues/15), sub-issue of
[v0.1.0](https://github.com/pedrobtz/zuffi/issues/1).

**CI.** `full`.

**Goal.** The release candidate is reviewed twice and fixed. No new
features.

**Work.**

1. **Critical review**: the `pkg-critical-review` skill (code, tests
   and style). Its blocking and required findings become sub-issues of
   this stage's issue, fixed together in one pull request that closes
   each of them.
2. **CRAN review**: the `pkg-cran-review` skill, run after those fixes,
   every FAIL and WARN resolved.

**Tests.**

- Each fix: a test that failed before it, named in its finding's issue.

**Exit criteria.**

- Every blocking and required review issue closed.
- The `pkg-cran-review` table clean.
- `NEWS.md` reflecting any user-visible fix.
- A full-profile run green on the default branch, whose head becomes
  the release commit.

**Done 2026-12-23.** The critical review of `c0734d1` (code, behaviour
with one R-layer hunter, tests with the framework audit, style) filed
two blocking and fifteen required findings as sub-issues of #15
([#69](https://github.com/pedrobtz/zuffi/issues/69) to
[#85](https://github.com/pedrobtz/zuffi/issues/85)), fixed together in
[#113](https://github.com/pedrobtz/zuffi/pull/113), libffi 3.8.3 (#85)
among them; suggestions and questions are #86 to #111, after 0.1.0. The
CRAN review then asked for libffi's copyright holders by name, `'Rust'`
quoted in the title, `SystemRequirements` for the optional preprocessor,
a reason on the `uniffi_load()` example, the r-universe install in the
README and a native-code note in `cran-comments.md`, all in #113.
`Remotes:` is the one CRAN item left, deferred to a submission
(Stage 12's deviation). The review ran on `c0734d1` before Stage 12
merged; Stage 12 changed no code. The behaviour pass ran one hunter, on
the R layer: the code pass reproduced the lifecycle findings (#71, #72)
by running them, so the lifecycle and ownership hunters were not run.

**Design.** [§11](design.md#11-acceptance-criteria-for-v010).

## After 0.1.0

- [§13](design.md#13-later-versions-in-the-order-they-are-expected):
  every item, in the design's order; none is needed for the first
  release.
- [§4.3](design.md#43-headers-ffi_include): the `c2mir` route of
  `ffi_include()`, if no released `zumir` offers a preprocessing
  function by Stage 8. None did (2026-12-04): it waits for a `zumir`
  release with that function, and brings the `c2mir`-against-`cc` type
  table test and the packed check's test with it.
- [§7.3](design.md#73-what-v010-of-the-rust-path-supports): UniFFI
  timestamps and durations, until Q8 is decided.

## Blocking open questions

None. Q3, which blocked Stage 6, was answered by the maintainer on
2026-12-03: the bindings IR pipeline, and one contract version, 33
(design §7.2, D9).
