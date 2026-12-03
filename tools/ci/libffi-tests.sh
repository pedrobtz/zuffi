#!/usr/bin/env bash
# tools/ci/libffi-tests.sh [--archive FILE] [--opt "-O0 -O2"]: libffi's own
# call programs (testsuite/libffi.call), built against the vendored tree as
# zuffi compiles it and run on this machine (design §8). Each program checks
# its own results and exits non-zero on a wrong one; nine also print, and
# their dg-output patterns are matched as DejaGnu would (dg-output.R).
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
suite="$tmp/up/libffi-$version/testsuite/libffi.call"

exe=""
case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) exe=.exe ;; esac
cppflags="-I$here/src/vendor/libffi-config -I$here/src/vendor/libffi/include"

echo "::group::libffi $version call programs: $CC, $opts"
cat > "$tmp/abort_stub.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
void zuffi_libffi_abort(void) {
  fputs("libffi reached zuffi_libffi_abort()\n", stderr);
  abort();
}
EOF

total=0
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
  for t in "$suite"/*.c; do
    name=$(basename "$t" .c)
    bin="$obj/$name$exe"
    total=$((total + 1))
    if ! $CC $cppflags -I"$suite" $opt -W -Wall -Wno-unused-parameter -o "$bin" "$t" $objects -lm \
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
  echo "libffi call programs: $(echo $failed | wc -w | tr -d ' ') of $total failed:$failed" >&2
  exit 1
fi
echo "libffi call programs: all $total passed ($opts)"
