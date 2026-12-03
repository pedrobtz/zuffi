#!/usr/bin/env bash
# tools/ci/libffi-tests.sh [--archive FILE] [--opt "-O0 -O2"]: libffi's own
# call and closure programs (testsuite/libffi.call and libffi.closures, the
# C ones; the C++ ones are not run), built against the vendored tree as
# zuffi compiles it and run on this machine (design §8). Each program checks
# its own results and exits non-zero on a wrong one; those that also print
# have their dg-output patterns matched as DejaGnu would (dg-output.R). A
# program whose `dg-do run { target ... }` excludes this machine is skipped,
# and `dg-options` for a target this machine matches are applied, as DejaGnu
# does.
#
# The objects are the package's own translation units (src/ffi/), compiled
# with R's C compiler and the package's preprocessor flags, so what passes
# here is the code R CMD INSTALL builds. zuffi_libffi_abort(), which the
# package maps libffi's abort() to, is a stub here that aborts.
#
# Run from the package root. Without --archive it downloads the pinned
# release (tools/vendor.sh's VERSION and SHA256). R_ACTIONS_PROFILE=full
# runs -O0 and -O2, as libffi's own suite does; quick runs -O2.
set -euo pipefail

here=$(pwd)
archive=""
opts=""
while [ $# -gt 0 ]; do
  case "$1" in
    --archive) archive=$2; shift 2 ;;
    --opt) opts=$2; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
if [ -z "$opts" ]; then
  if [ "${R_ACTIONS_PROFILE:-quick}" = full ]; then opts="-O0 -O2"; else opts="-O2"; fi
fi

R=${R_HOME:+$R_HOME/bin/}R
command -v R >/dev/null 2>&1 && R=R
Rscript=${R_HOME:+$R_HOME/bin/}Rscript
command -v Rscript >/dev/null 2>&1 && Rscript=Rscript
CC=$("$R" CMD config CC)
CPICFLAGS=$("$R" CMD config CPICFLAGS 2>/dev/null || true)

version=$(sed -n 's/^VERSION=//p' tools/vendor.sh)
sha=$(sed -n 's/^SHA256=//p' tools/vendor.sh)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ -z "$archive" ]; then
  archive="$tmp/libffi-$version.tar.gz"
  curl -fsSL --retry 3 --retry-delay 2 -o "$archive" \
    "https://github.com/libffi/libffi/releases/download/v$version/libffi-$version.tar.gz"
fi
actual=$( (command -v sha256sum >/dev/null 2>&1 && sha256sum "$archive" || shasum -a 256 "$archive") | awk '{print $1}')
if [ "$actual" != "$sha" ]; then
  echo "libffi archive SHA-256 mismatch: expected $sha, got $actual" >&2
  exit 1
fi
mkdir "$tmp/up"
tar -xzf "$archive" -C "$tmp/up"
suites="$tmp/up/libffi-$version/testsuite/libffi.call $tmp/up/libffi-$version/testsuite/libffi.closures"

exe=""
libs="-lm"
arch=$(uname -m)
case "$arch" in arm64) arch=aarch64 ;; amd64) arch=x86_64 ;; esac
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) exe=.exe; triple="$arch-w64-mingw32" ;;
  Darwin) triple="$arch-apple-darwin" ;;
  Linux) triple="$arch-pc-linux-gnu"; libs="-lm -ldl" ;;
  *) triple="$arch-unknown-$(uname -s | tr '[:upper:]' '[:lower:]')" ;;
esac

# Whether this machine's triple matches a DejaGnu target list: glob
# patterns separated by blanks or `or` (in a subshell without globbing,
# so a pattern is never matched against file names).
target_matches() (
  set -f
  for pat in $1; do
    [ "$pat" = or ] && continue
    # shellcheck disable=SC2254
    case "$triple" in $pat) exit 0 ;; esac
  done
  exit 1
)

# The `{ target ... }` list of a dg directive in file $2, or nothing.
dg_target() {
  sed -n "s/.*{ *$1 .*{ *target \([^}]*\)}.*/\1/p" "$2" | head -1
}
cppflags="-I$here/src/vendor/libffi-config -I$here/src/vendor/libffi/include"

echo "::group::libffi $version call and closure programs on $triple: $CC, $opts"
cat > "$tmp/abort_stub.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
void zuffi_libffi_abort(void) {
  fputs("libffi reached zuffi_libffi_abort()\n", stderr);
  abort();
}
EOF

total=0
skipped=0
failed=""
for opt in $opts; do
  obj="$tmp/obj$opt"
  mkdir -p "$obj"
  objects=""
  for src in src/ffi/*.c src/ffi/*.S "$tmp/abort_stub.c"; do
    o="$obj/$(basename "$src").o"
    $CC $cppflags $CPICFLAGS $opt -c "$src" -o "$o"
    objects="$objects $o"
  done
  for t in $(for d in $suites; do ls "$d"/*.c; done); do
    suite=$(dirname "$t")
    name=$(basename "$t" .c)
    bin="$obj/$name$exe"
    only=$(dg_target dg-do "$t")
    if [ -n "$only" ] && ! target_matches "$only"; then
      skipped=$((skipped + 1))
      continue
    fi
    extra=""
    if grep -q "dg-options" "$t"; then
      ot=$(dg_target dg-options "$t")
      if [ -n "$ot" ] && target_matches "$ot"; then
        extra=$(sed -n 's/.*dg-options *"\([^"]*\)".*/\1/p' "$t" | head -1)
      fi
    fi
    total=$((total + 1))
    # shellcheck disable=SC2086
    if ! $CC $cppflags -I"$suite" $opt -W -Wall -Wno-unused-parameter $extra -o "$bin" "$t" $objects $libs \
      >"$obj/$name.build" 2>&1; then
      echo "FAIL build $opt $name"
      sed 's/^/    /' "$obj/$name.build" | head -20
      failed="$failed $name($opt,build)"
      continue
    fi
    if ! "$bin" >"$obj/$name.out" 2>&1; then
      echo "FAIL run $opt $name (exit $?)"
      sed 's/^/    /' "$obj/$name.out" | tail -10
      failed="$failed $name($opt,run)"
      continue
    fi
    if ! "$Rscript" "$here/tools/ci/dg-output.R" "$t" "$obj/$name.out"; then
      echo "FAIL output $opt $name"
      failed="$failed $name($opt,output)"
      continue
    fi
  done
done
echo "::endgroup::"

if [ -n "$failed" ]; then
  echo "libffi programs: $(echo $failed | wc -w | tr -d ' ') of $total failed:$failed" >&2
  exit 1
fi
echo "libffi programs: all $total passed ($opts; $skipped not for $triple)"
