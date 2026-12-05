#!/usr/bin/env bash
# tools/ci/check-no-libffi.sh [DIR]: R CMD build and R CMD check of the
# package built without libffi (ZUFFI_NO_LIBFFI=1), as on a CPU libffi has
# no target for: r-universe's Windows on ARM and WebAssembly (design §4.8).
# Examples, the vignette and the whole suite run; those that call foreign
# code skip or are not evaluated, and test-no-target.R, under
# ZUFFI_EXPECT_NO_LIBFFI=1, checks that every call is refused. Fails on an
# ERROR or a WARNING. Run from the package root, from tools/ci/platform.sh
# (Ubuntu) or locally; DIR (default a temporary directory) receives the
# tarball and the check directory.
set -euo pipefail
R=${R_HOME:+$R_HOME/bin/}R
command -v R >/dev/null 2>&1 && R=R
dir=${1:-$(mktemp -d)}
mkdir -p "$dir"
pkg=$PWD

# The vignette is R Markdown, which needs pandoc.
if ! command -v pandoc >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
  sudo apt-get install -y --no-install-recommends pandoc
fi

# Both reach every process R CMD check starts: the install (Makevars reads
# ZUFFI_NO_LIBFFI), the examples, the vignette and the tests.
export ZUFFI_NO_LIBFFI=1 ZUFFI_EXPECT_NO_LIBFFI=1
export _R_CHECK_FORCE_SUGGESTS_=false _R_CHECK_CRAN_INCOMING_=false
(cd "$dir" && "$R" CMD build "$pkg")
tarball=$(ls -t "$dir"/zuffi_*.tar.gz | head -1)
status=0
(cd "$dir" && "$R" CMD check --no-manual "$tarball") || status=$?
log="$dir/zuffi.Rcheck/00check.log"
[ -f "$log" ] || { echo "no check log at $log" >&2; exit 1; }
# The build really was without libffi: the installed package says so.
if ! grep -q 'ZUFFI_NO_LIBFFI' "$dir/zuffi.Rcheck/00install.out"; then
  echo "the check's install did not see ZUFFI_NO_LIBFFI" >&2
  exit 1
fi
if [ "$status" -ne 0 ] || grep -qE '^Status:.*(ERROR|WARNING)' "$log"; then
  for f in "$dir"/zuffi.Rcheck/tests/testthat.Rout.fail "$dir"/zuffi.Rcheck/zuffi-Ex.Rout; do
    [ -f "$f" ] && tail -n 80 "$f"
  done
  echo "R CMD check without libffi: $(grep '^Status:' "$log" || echo "exit $status")" >&2
  exit 1
fi
grep '^Status:' "$log"
