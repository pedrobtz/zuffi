#!/usr/bin/env bash
# tools/ci/platform.sh <os>: zuffi's per-OS checks, run once on each runner of
# platforms.yaml (os is macos, windows or ubuntu), with R_ACTIONS_PROFILE set
# to quick or full. Every check is a step here, in order; set -e names the
# one that failed. Run from the package root; it also runs locally.
#
# Stage 2: install, the shared object's symbols, the test suite on the
# installed package (the only place it runs on Linux aarch64), libffi's own
# call programs, and on Linux a build without libffi. Stage 5 adds the
# UniFFI fixture crate (tools/uniffi-fixture), built with cargo before the
# tests, which then require it; Stage 6 uniffi-bindgen-r, installed at the
# commit tools/uniffi-bindgen.sh pins; Stage 7 libffi's closure programs
# (roadmap); Stage 8 requires libzstd on Linux for ffi_include()'s round
# trip; Stage 10 the UDL fixture crate (tools/uniffi-udl-fixture, #29).
# #80 runs the suite through tools/ci-run-tests.R, shuffled; #81 requires
# radare2 on the Linux x86-64 leg.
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

echo "::group::UniFFI fixture crate"
# A real UniFFI 0.33 library for test-uniffi-fixture.R, built twice: with
# `altered` (another signature for echo_i32, so another checksum) and as it
# is. The tests fail, not skip, without it.
if ! command -v cargo >/dev/null 2>&1; then
  [ -x "$HOME/.cargo/bin/cargo" ] || curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal
  export PATH="$HOME/.cargo/bin:$PATH"
fi
cargo --version
crate_dir=tools/uniffi-fixture
case "$os" in
  windows) dylib=zuffi_uniffi_fixture.dll ;;
  macos) dylib=libzuffi_uniffi_fixture.dylib ;;
  *) dylib=libzuffi_uniffi_fixture.so ;;
esac
mkdir -p "$tmp/uniffi-altered"
cargo build --locked --release --manifest-path "$crate_dir/Cargo.toml" --features altered
cp "$crate_dir/target/release/$dylib" "$tmp/uniffi-altered/$dylib"
cargo build --locked --release --manifest-path "$crate_dir/Cargo.toml"
export ZUFFI_UNIFFI_FIXTURE=$(native "$PWD/$crate_dir/target/release/$dylib")
export ZUFFI_UNIFFI_FIXTURE_ALTERED=$(native "$tmp/uniffi-altered/$dylib")
# The UDL fixture crate (#29): its interface is a .udl file, not
# proc-macros (test-uniffi-udl.R).
udl_dir=tools/uniffi-udl-fixture
udl_dylib=$(echo "$dylib" | sed 's/zuffi_uniffi_fixture/zuffi_uniffi_udl/')
cargo build --locked --release --manifest-path "$udl_dir/Cargo.toml"
export ZUFFI_UNIFFI_UDL=$(native "$PWD/$udl_dir/target/release/$udl_dylib")
export ZUFFI_REQUIRE_UNIFFI_FIXTURE=1
# uniffi-bindgen-r at the pinned commit, so that test-uniffi-load.R can
# generate the fixture's bindings again and compare them with the file
# checked in.
bindgen=$(tools/uniffi-bindgen.sh install "$tmp/bindgen")
"$bindgen" --version
export ZUFFI_UNIFFI_BINDGEN=$(native "$bindgen")
# The 2^31 - 1 straddle of a RustBuffer needs about 6 GB: the Linux runners
# have 16.
[ "$os" = ubuntu ] && export ZUFFI_TEST_BIG_MEMORY=1
# libzstd for test-include.R's round trip through ZSTD_compress (Stage 8):
# every Ubuntu runner has libzstd.so.1 (apt needs it), so there the test
# fails rather than skips without it.
[ "$os" = ubuntu ] && export ZUFFI_REQUIRE_LIBZSTD=1
# A Latin-1 locale for test-exact.R's strings in a session that is not
# UTF-8 (#41): glibc's en_US is ISO-8859-1, generated here, and then
# required.
if [ "$os" = ubuntu ]; then
  sudo locale-gen en_US >/dev/null
  export ZUFFI_REQUIRE_LATIN1=1
fi
# radare2 for test-radare2.R, a real library never built for R, on one
# leg (#81): there its tests fail rather than skip without it.
if [ "$os" = ubuntu ] && [ "$(uname -m)" = x86_64 ]; then
  sudo apt-get install -y --no-install-recommends radare2 >/dev/null
  r2 -v | head -1
  export ZUFFI_REQUIRE_RADARE2=1
fi
echo "::endgroup::"

echo "::group::Tests on the installed package"
# The suite as tools/ci-run-tests.R runs it (#80): shuffled within each
# file, with the seed printed (ZUFFI_TEST_SEED replays it), NOT_CRAN set,
# and the counts at the end.
R_LIBS="$lib" NOT_CRAN=true "$Rscript" tools/ci-run-tests.R
echo "::endgroup::"

tools/ci/libffi-tests.sh

if [ "$os" != windows ]; then
  echo "::group::The parser's C test (tools/ctest)"
  # The fixture's layouts against this compiler's, the fuzz corpus through
  # the harness's round trip, and the limits at their edges, with no R:
  # the program mutation.yaml runs under Mull.
  make -C tools/ctest check CC="$cc"
  make -C tools/ctest clean
  echo "::endgroup::"
fi

if [ "$os" = ubuntu ]; then
  echo "::group::Without libffi (ZUFFI_NO_LIBFFI=1)"
  # The build on a CPU libffi has no target for (r-universe's Windows on
  # ARM and WebAssembly): installs, loads, declares, and refuses every call
  # with a zuffi_target_error. R CMD check of that build, examples,
  # vignette and the whole suite, must pass: tests and examples that call
  # foreign code skip, the rest run, and test-no-target.R checks the
  # refusals. The environment reaches the install check does.
  nocheck="$tmp/nocheck"
  mkdir -p "$nocheck"
  tools/ci/check-no-libffi.sh "$nocheck"
  echo "::endgroup::"
fi

echo "platform.sh: $os done"
