#!/usr/bin/env bash
# tools/uniffi-bindgen.sh: uniffi-bindgen-r at the commit zuffi pins, for the
# fixture crate's bindings (tests/testthat/bindings/zuffi_uniffi_fixture.R).
#
#   tools/uniffi-bindgen.sh install DIR   cargo install it into DIR (DIR/bin);
#                                         prints the binary's path
#   tools/uniffi-bindgen.sh regenerate    build the fixture crate and write
#                                         its bindings again
#
# Rust and cargo build the crate and its bindings, never load them: R needs
# neither (design §7.4). Moving the pin is a deliberate step: regenerate, and
# read the diff of the bindings.
set -euo pipefail

repo=https://github.com/pedrobtz/uniffi-bindgen-r
rev=c44a5d173dbfa246d78e09c055c08562e8df7040

cmd=${1:?usage: tools/uniffi-bindgen.sh install DIR | regenerate}

install() {
  local root=$1
  cargo install --quiet --locked --git "$repo" --rev "$rev" --root "$root" uniffi-bindgen-r >&2
  local bin="$root/bin/uniffi-bindgen-r"
  [ -f "$bin.exe" ] && bin="$bin.exe"
  echo "$bin"
}

case "$cmd" in
  install)
    install "${2:?usage: tools/uniffi-bindgen.sh install DIR}"
    ;;
  regenerate)
    crate_dir=tools/uniffi-fixture
    case "$(uname -s)" in
      Darwin) dylib=libzuffi_uniffi_fixture.dylib ;;
      MINGW* | MSYS* | CYGWIN*) dylib=zuffi_uniffi_fixture.dll ;;
      *) dylib=libzuffi_uniffi_fixture.so ;;
    esac
    cargo build --locked --release --manifest-path "$crate_dir/Cargo.toml"
    bin=$(install "$crate_dir/target/bindgen-$rev")
    "$bin" --out-dir tests/testthat/bindings "$crate_dir/target/release/$dylib"
    ;;
  *)
    echo "usage: tools/uniffi-bindgen.sh install DIR | regenerate" >&2
    exit 2
    ;;
esac
