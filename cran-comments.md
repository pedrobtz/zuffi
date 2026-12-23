## Submission

This is a first submission.

## R CMD check results

0 errors | 0 warnings | 1 note

* This is a new release.

## Test environments

The pre-submission check is the r-actions `--as-cran` R CMD check in
GitHub Actions (pedrobtz/r-actions), in place of win-builder, the macOS
builder and R-hub:

* macOS (arm64), R release
* Windows, R release and R-devel
* Ubuntu, R release and R oldrel-1
* R-devel containers: `clang23`, `ubuntu-clang`, `ubuntu-gcc16`
* `nosuggests` (Fedora, GCC 16, CRAN's fedora-gcc flags) and `nold`
* ASan and UBSan (GCC and clang), valgrind, rchk, LTO, `rcnst`,
  `rlibro`, threadcheck

## Suggested packages

`zuint` is not on CRAN. It is optional (the `int64 = "zuint"` setting
and `__int128` values), every use is guarded with `requireNamespace()`,
and its repository is named in `Additional_repositories`.

## Vendored code

`src/vendor/libffi` is libffi (MIT), trimmed to its x86-64 and aarch64
sources. Its copyright holders are in `Authors@R` and `inst/COPYRIGHTS`.

## Native code and system calls

The package installs a small test-fixture shared library
(`zuffi_fixture`, no R API) beside its own, which the tests and examples
call. Examples and tests open only that fixture and the C runtime
(`libm`, `ucrtbase`). `ffi_include()` runs a C preprocessor through
`system2()` only when the user calls it and one is found
(`zuffi_info()$preprocessors`); its files go under `tempdir()` and are
removed.

## Method references

There are no published method references for this package.
