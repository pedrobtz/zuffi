# Assurance

How this package meets the shared `assurance.md` rules. CI checks this
file (r-actions `assurance.yml`), so keep the headings and table
columns as they are.

- **Statuses:** a cell is a fact, `gap #<issue>` or `n/a: <reason>`.
- **Kinds:** delete the ones that do not apply.
- **Tables:** delete a table only when no kind requires it. Delete the
  example rows.

Written 2026-12-02 in Stage 1 (#3), before any code beyond the
registration entry existed; Stage 2 (#4) turned its rows into facts. Every row comes from
[design.md](design.md) and [roadmap.md](roadmap.md), not from code, so
almost every cell is a gap. A gap names the stage issue whose pull
request writes the test; each stage turns its rows into facts.

## Kinds

`compiled` `untrusted-input` `spec` `lifecycle` `emits`

<!-- Evidence: compiled, src/ and vendored libffi (design §4.8);
untrusted-input, C declaration text and headers from users (§4.2, §4.3)
and the bytes a library returns, RustBuffers included (§7); spec, the C
ABI through libffi, C declarations and UniFFI's wire format (§4.1, §4.2,
§7); lifecycle, library handles, zuffi_ptr, callbacks and UniFFI objects
(§4.4, §4.5, §7); emits, the RustBuffers the crate reads (§7). -->

## Required checks

`Where` names the workflow file under `.github/workflows/` that runs the
check. Add `(own)` when that workflow is the package's own rather than a
call to r-actions.

| Check         | Status  | Where              |
| ------------- | ------- | ------------------ |
| sanitizers    | done    | native-checks.yaml |
| valgrind      | done    | native-checks.yaml |
| rchk          | done    | native-checks.yaml |
| gctorture     | done    | gctorture.yaml     |
| analyzers     | done    | native-checks.yaml |
| alloc-failure | gap #12 |                    |
| mutation      | gap #12 |                    |
| fuzz          | gap #6  |                    |
| fuzz-reach    | gap #6  |                    |

Stage 1 (#3) wired `native-checks.yaml` and `gctorture.yaml` on
2026-12-02 without `sanitizers`: its UBSan job checks with `nm` that the
installed object references `__ubsan` symbols, and the registration
entry alone gave the compiler nothing to instrument. Stage 2 (#4) added
it with the call path and libffi. The analyzers skip `src/vendor` and
the `src/ffi` wrappers that include it. Stage 4 (#6) wires
`fuzz`, with the declaration parser; Stage 10 (#12) wires
`alloc-failure` and `mutation`.

## Boundaries

One row per boundary the package crosses. An oracle knows the answer:

- a conformance suite or test vectors;
- a reference implementation;
- a round trip;
- equivalent inputs compared;
- the bytes the other side received.

"No crash" is not an oracle.

<!-- markdownlint-disable MD013 -->
| Boundary | Oracle | Carried by |
| --- | --- | --- |
| Calls through libffi, scalars | the same fixture function called through a `.Call` entry point on the same input, both directions, every scalar row of design §6; the type table against the compiler's `sizeof` and signedness | `test-scalars.R`, `test-exact.R` |
| Calls through libffi, variadic | the C library's `vsnprintf()` in the fixture against its `snprintf()` reached through R's `sprintf()`, on the same values; past the register count | `test-variadic.R` |
| errno | the value the fixture set in its own frame, cleared before the call | `test-errno.R` |
| Library lookup (`ffi_dlopen()`) | each platform's candidate list on a scripted file system; the C math library's `cos()` against base R's | `test-dlopen.R` |
| Calls through libffi, the ABI | each generated callee folds its arguments into a checksum, compared with the checksum from the leg's compiler calling it directly; past the register count, by-value structs of every size class | gap #5 |
| Vendored libffi | libffi's own `libffi.call` programs against the vendored objects, their exit status and `dg-output` patterns, on every leg; the vendored tree against the pinned release plus exactly the listed patches | `tools/ci/libffi-tests.sh` (`platforms.yaml`), `tools/verify-vendor` (`vendor.yaml`) |
| Vendored libffi, closures | libffi's own `libffi.closures` programs, their expected output, on every leg | gap #9 |
| Compiled code against CRAN's rules | the shared object exports `R_init_zuffi` alone, and links no `abort`, `exit` or standard-stream symbol (`nm`; `objdump -p` on Windows) | `test-symbols.R`, `tools/ci/platform.sh` |
| Struct layout | `ffi_sizeof()` and `ffi_offsetof()` against a table the leg's compiler emitted at build time | gap #5 |
| Strings from C | `ffi_string()` on UTF-8, Latin-1 and invalid bytes against `validUTF8()` and `iconv()` | gap #5 |
| C declaration text | round trip: declarations printed from the type table parse back to the same table; parsed layouts against the compiler's table | gap #6 |
| Headers | the `c2mir` type table against the `cc -E` one on the same leg; every struct's size and offsets against the compiler's | gap #10 |
| UniFFI wire format, read | values lifted from byte strings written by hand from UniFFI's format table, through the mock scaffolding | gap #7 |
| UniFFI wire format, emitted | lowered values against hand-written byte strings; the fixture crate's Rust side asserting what it received | gap #7 |
| UniFFI bindings against the library | bindings and a library from different builds refuse to load, naming the function whose checksum differs | gap #8 |
| Callbacks | `qsort` with an R comparator against `order()`; the fixture records its frames returning before a condition reaches its handler | gap #9 |
<!-- markdownlint-enable MD013 -->

## Objects

One row per object that outlives the call that made it. "Sequences" is
the test of its out-of-order use (abort then read, use after end, use
after free). The guard columns name the test, or say why the guard
cannot apply.

<!-- markdownlint-disable MD013 -->
| Object | Sequences | Fork | Unwind | Owner |
| --- | --- | --- | --- | --- |
| Library handle (`ffi_dlopen()`) | `test-dlopen.R` (close, then call, look up, declare and close again) | gap #5 | gap #5 | gap #5 |
| `zuffi_ptr` | gap #5 | gap #5 | gap #5 | gap #5 |
| Callback (`ffi_callback()`) | gap #9 | gap #9 | gap #9 | gap #9 |
| UniFFI object handle | gap #7 | gap #7 | gap #7 | gap #7 |
<!-- markdownlint-enable MD013 -->

## Limits

One row per limit the package enforces. "Straddled by" is the test of
`limit - 1`, `limit` and `limit + 1` on every path that reaches it.

| Limit | Unit | Straddled by |
| --- | --- | --- |
| Each C integer type's range | the C type's values, as R integers, doubles and zuint values | `test-exact.R` |
| 64-bit results returned as doubles | integer magnitude, either side of 2^53 | `test-exact.R` |
| `float` arguments | magnitude, either side of 2^128 - 2^103, where rounding reaches infinity | `test-exact.R` |
| Arguments in one call | count, 255, fixed and variadic together | `test-exact.R` |
| Reads through a pointer of known size | bytes | gap #5 |
| `RustBuffer` length | bytes, 2^31 - 1 | gap #7 |
