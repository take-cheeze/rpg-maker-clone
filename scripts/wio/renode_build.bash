#!/usr/bin/env bash
# Builds a Renode binary with this repo's two new peripherals
# (app/wio/renode/peripherals/) for the Wio Terminal platform's P3
# SPI.SAMD51_SERCOM_SPI (a real SERCOM-in-SPI-mode
# controller -- nothing upstream models SERCOM in any mode) and
# Video.ILI9341_SPI (an SPI-command-stream -> framebuffer model -- nothing
# upstream models any SPI TFT). Also applies app/wio/renode/patches/
# (a small upstream fix, see below). Renode's own release binaries are
# precompiled and cannot pick up new C# peripherals, so this clones Renode's
# source, drops the two files in plus the patch, and builds with
# build.sh --no-gui.
#
# Needs: git, cmake, gcc/g++ (for tlib's native CPU cores) and the .NET 8
# SDK (not just the runtime the portable release bundles) -- none of them
# repo dependencies, same as Renode itself.
#
# Usage:
#   scripts/wio/renode_build.bash [output-dir, default /tmp/wio-renode-build]
# Then: RENODE_BIN=<output-dir>/renode-src/renode scripts/wio/renode_boot.bash ...
set -euo pipefail

OUT_DIR="${1:-/tmp/wio-renode-build}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RENODE_REF="${RENODE_REF:-ab721d88e135a1bcb8ed2ecc5a38f51cbe61fdd2}"

mkdir -p "$OUT_DIR"
SRC_DIR="$OUT_DIR/renode-src"

if [[ ! -d "$SRC_DIR" ]]; then
  # No --recurse-submodules/--shallow-submodules here: that would shallow-pin
  # every submodule to whatever commit *renode's current default branch tip*
  # references, not to $RENODE_REF's (older) submodule pins. The checkout
  # below then needs different, older submodule commits, and deepening an
  # already-shallow submodule clone to an unrelated historical commit hits
  # "remote error: upload-pack: not our ref" on some of Renode's submodule
  # hosts (seen in CI: src/Emulator/Cores/tlib, its nested softfloat-3, and
  # src/Infrastructure). Initializing submodules only after the checkout
  # (below) makes each one a first-time, non-shallow clone straight to the
  # commit $RENODE_REF actually needs, which always has it.
  git clone https://github.com/renode/renode.git "$SRC_DIR"
fi

git -C "$SRC_DIR" checkout "$RENODE_REF"
git -C "$SRC_DIR" submodule update --init --recursive --force

infra_dir="$SRC_DIR/src/Infrastructure"
peripherals_dir="$infra_dir/src/Emulator/Peripherals/Peripherals"
cp "$REPO_ROOT/app/wio/renode/peripherals/SPI/SAMD51_SERCOM_SPI.cs" "$peripherals_dir/SPI/"
cp "$REPO_ROOT/app/wio/renode/peripherals/Video/ILI9341_SPI.cs" "$peripherals_dir/Video/"
cp "$REPO_ROOT/app/wio/renode/peripherals/SPI/SAMD51_QSPI.cs" "$peripherals_dir/SPI/"
# The run scripts' CPU hooks and play driver, and the clock-tree poll stubs (in C#, not Python: see the files).
cp "$REPO_ROOT/app/wio/renode/peripherals/Miscellaneous/WioHarness.cs" "$peripherals_dir/Miscellaneous/"
cp "$REPO_ROOT/app/wio/renode/peripherals/Miscellaneous/WioPollStub.cs" "$peripherals_dir/Miscellaneous/"

# See app/wio/renode/patches/sdcard-acmd42.patch's own header comment for
# why this is needed: upstream SD.SDCard, checked directly and used as-is
# everywhere else, is missing one optional SD command this repo's firmware
# happens to send unconditionally and treats a missing-command response to
# as fatal. --force since submodule update --force above always leaves this
# a clean checkout of $RENODE_REF, so a stale already-applied patch is not a
# concern this script needs to handle.
git -C "$infra_dir" apply "$REPO_ROOT/app/wio/renode/patches/sdcard-acmd42.patch"

# build.sh's own CORES list (native tlib CPU cores) covers every architecture
# Renode supports -- 17 of them. CPU.CortexM (the only core class this
# platform ever uses; see wio_terminal.repl) reports its own
# Architecture as "arm-m" (src/Infrastructure/.../Cores/CortexM.cs), so
# arm-m.le is the only one this repo needs. Trimming the list here (rather
# than only in CI) cuts a from-scratch build from ~17 native-core
# compilations to 1 everywhere this script runs, not just in CI.
sed -i 's/^CORES=(.*)$/CORES=(arm-m.le)/' "$SRC_DIR/build.sh"

cd "$SRC_DIR"
./build.sh --no-gui

echo "Built: $SRC_DIR/renode"
echo "Run:   RENODE_BIN=$SRC_DIR/renode scripts/wio/renode_boot.bash <firmware.elf>"
