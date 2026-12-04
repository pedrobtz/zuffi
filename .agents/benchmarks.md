# Benchmarks

Design [§9](design.md#9-performance-targets)'s targets, measured by
`tools/run-benchmarks` against the installed package. Run it from the
package root after `R CMD INSTALL .`, with `ZUFFI_UNIFFI_FIXTURE` set
for the UniFFI row (CLAUDE.md, Commands), and add its output here as a
new dated section; older sections stay, so a change in speed shows.

How it measures: each timing is the median of 15 runs of an R `for`
loop over the call, per call, the loop included; `ffi_include()` is the
median of 7 fresh R processes. A small C library compiled with
`R CMD SHLIB` holds both the functions zuffi calls and the `.Call`
entry points that call the same functions. "No copy" is checked by
comparing the address C receives through zuffi with the vector's own
address as `.Call` sees it. A vector row counts as "overhead as a
scalar call" when the 10⁶-element call takes under twice the same call
on one element.

## 2026-12-04, Stage 9 (#11)

Machine: Intel(R) Core(TM) i5-8500B CPU @ 3.00GHz, macOS Sequoia 15.7.9
(x86_64-apple-darwin20); R 4.6.2. zuffi 0.0.0.9000, libffi 3.8.2
(X86_64). Leg: local, not a CI runner (CI does not run the benchmarks).

| Workload | Target | Measured | Met | Note |
| --- | --- | --- | --- | --- |
| scalar call `double f(double)`, as `f <- lib$f; f(x)`, per call | under 1 µs | 0.95 µs | yes | empty loop 0.005 µs per iteration; a second run gave 0.895 µs |
| the same against `.Call` to compiled C | within 3× | 5.4× (bare `.Call` 0.175 µs) | no: [#38](https://github.com/pedrobtz/zuffi/issues/38) | against an R wrapper `function(x) .Call(sym, x)`, 0.36 µs: 2.6× |
| `const double *` of 10⁶ elements | no copy; overhead as a scalar call | 1.55 µs; no copy | yes | the same call on one element: 1.15 µs; `.Call`: 0.25 µs |
| `const int *` of 10⁶ elements | no copy; the `NA` scan recorded | 490 µs; no copy | yes | one element: 1.15 µs; the `NA` scan costs 489 µs per call, 0.49 ns per element |
| `ffi_include("sqlite3.h")`, first time | under 500 ms | 642 ms | no: [#37](https://github.com/pedrobtz/zuffi/issues/37) | fresh R process, 300 functions declared; with the compiler already known 525 ms; a second call in the session (preprocessor output cached) 374 ms |
| a UniFFI method call with a string argument | under 5 µs | 4.14 µs | yes | `Counter$add_len("abc")` of the fixture crate (UniFFI 0.33, release build); `Counter$get()`, no argument: 2.86 µs |

Two targets are missed, each with an issue. #38 also asks which
comparison the `.Call` row means: `lib$f` is an R closure, so the
like-for-like comparison is with a closure around `.Call` (met), not a
bare `.Call` (missed). That is the maintainer's decision; the target is
not edited here.
