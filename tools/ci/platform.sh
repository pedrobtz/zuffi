#!/bin/sh
# tools/ci/platform.sh <os>: zuffi's per-OS checks, run once on each runner of
# platforms.yaml (os is macos, windows or ubuntu), with R_ACTIONS_PROFILE set
# to quick or full. Every check is a step here, in order; set -e names the
# one that failed. Run from the package root; it also runs locally.
#
# No checks yet (Stage 1). Stage 2 adds libffi's own call programs
# (tools/ci/libffi-tests.sh) and the symbol checks; Stage 5 the UniFFI
# fixture crate; Stage 7 libffi's closure programs (roadmap).
set -eu
os=${1:?usage: tools/ci/platform.sh <macos|windows|ubuntu>}

echo "::group::Toolchain"
echo "os: $os, profile: ${R_ACTIONS_PROFILE:-quick}, machine: $(uname -m)"
if command -v Rscript >/dev/null 2>&1; then
  Rscript -e 'cat(R.version.string, R.version$arch, "\n")'
fi
echo "::endgroup::"

echo "platform.sh: $os done, no checks yet"
