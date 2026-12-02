#!/usr/bin/env bash
# tools/ci/platform.sh <os>: zuffi's per-OS checks, run once on each runner of
# platforms.yaml (os is macos, windows or ubuntu), with R_ACTIONS_PROFILE set
# to quick or full. Every check is a step here, in order; set -e names the
# one that failed. Run from the package root; it also runs locally.
#
# Stage 2: install, the shared object's symbols, the test suite on the
# installed package (the only place it runs on Linux aarch64), libffi's own
# call programs, and on Linux a build without libffi. Stage 5 adds the
# UniFFI fixture crate; Stage 7 libffi's closure programs (roadmap).
set -euo pipefail
os=${1:?usage: tools/ci/platform.sh <macos|windows|ubuntu>}
profile=${R_ACTIONS_PROFILE:-quick}

R=${R_HOME:+$R_HOME/bin/}R
command -v R >/dev/null 2>&1 && R=R
Rscript=${R_HOME:+$R_HOME/bin/}Rscript
command -v Rscript >/dev/null 2>&1 && Rscript=Rscript
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# A path R accepts on every OS (MSYS paths are not native on Windows).
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else echo "$1"; fi; }
lib=$(native "$tmp/lib")
mkdir -p "$tmp/lib"

echo "::group::Toolchain"
echo "os: $os, profile: $profile, machine: $(uname -m)"
"$Rscript" -e 'cat(R.version.string, R.version$arch, "\n")'
cc=$("$R" CMD config CC)
echo "CC = $cc"
$cc --version | head -1
echo "::endgroup::"

echo "::group::Install"
"$R" CMD INSTALL --preclean --no-multiarch -l "$lib" .
echo "::endgroup::"

echo "::group::Symbols"
# Only R_init_zuffi is exported, and nothing CRAN's compiled-code check
# refuses is linked (design §4.8, §11; native-code rule). libffi's own
# entry points are inside and hidden.
ext=so
[ "$os" = windows ] && ext=dll
so="$lib/zuffi/libs/zuffi.$ext"
[ -f "$so" ] || so=$(ls "$lib"/zuffi/libs/*/zuffi.$ext | head -1)
if [ "$os" = windows ]; then
  exported=$(objdump -p "$so" | sed -n '/\[Ordinal\/Name Pointer\] Table/,/^$/p' |
    grep '\[' | grep -v 'Ordinal/Name' | awk '{print $NF}' | tr '\n' ' ')
  imported=$(objdump -p "$so" | sed -n 's/^\t*[0-9a-f]* *[0-9]* *\([A-Za-z_][A-Za-z0-9_]*\)$/\1/p')
elif [ "$os" = macos ]; then
  exported=$(nm -gU "$so" | awk '{print $NF}' | sed 's/^_//' | tr '\n' ' ')
  imported=$(nm -u "$so" | awk '{print $NF}' | sed 's/^_//')
else
  exported=$(nm -D --defined-only "$so" | awk '{print $NF}' | tr '\n' ' ')
  imported=$(nm -u "$so" | awk '{print $NF}' | sed 's/@.*//')
fi
echo "exported: $exported"
if [ "$(echo $exported)" != R_init_zuffi ]; then
  echo "zuffi.$ext exports more than R_init_zuffi: $exported" >&2
  exit 1
fi
banned=$(echo "$imported" | grep -xE '_?(abort|exit|_exit|printf|puts|putchar|vprintf|fprintf|vfprintf|fputs|sprintf|vsprintf|stdout|stderr|__stdoutp|__stderrp|__acrt_iob_func|rand|srand|random|srandom|__assert_rtn|__assert_fail|_assert)' | sort -u | tr '\n' ' ' || true)
if [ -n "$banned" ]; then
  echo "zuffi.$ext links symbols CRAN refuses: $banned" >&2
  exit 1
fi
echo "no refused symbols linked"
echo "::endgroup::"

echo "::group::Tests on the installed package"
NOT_CRAN=true "$Rscript" -e ".libPaths(c('$lib', .libPaths())); testthat::test_dir('tests/testthat', package = 'zuffi', load_package = 'installed', stop_on_failure = TRUE)"
echo "::endgroup::"

tools/ci/libffi-tests.sh

if [ "$os" = ubuntu ]; then
  echo "::group::Without libffi (ZUFFI_NO_LIBFFI=1)"
  # The build on a CPU libffi has no target for: installs, loads, declares,
  # and refuses every call with a zuffi_target_error.
  nolib=$(native "$tmp/nolib")
  mkdir -p "$tmp/nolib"
  ZUFFI_NO_LIBFFI=1 "$R" CMD INSTALL --preclean --no-multiarch -l "$nolib" .
  ZUFFI_EXPECT_NO_LIBFFI=1 "$Rscript" -e ".libPaths(c('$nolib', .libPaths())); testthat::test_dir('tests/testthat', filter = 'no-target', package = 'zuffi', load_package = 'installed', stop_on_failure = TRUE)"
  echo "::endgroup::"
fi

echo "platform.sh: $os done"
