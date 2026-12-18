#!/usr/bin/env bash
# Builds the M5Stack Core (ESP32, 16 MB) game firmware: scripts/cardputer/build.bash with app/m5core and the ESP32's
# toolchain. -mfix-esp32-psram-cache-issue is what IDF compiles its own code with when PSRAM is on, for early chips.
#
# Usage: scripts/m5core/build.bash [BUILD_DIR, default ./build-m5core]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
XTENSA_CHIP=esp32 CARDPUTER_APP=m5core CARDPUTER_ENV=m5core CARDPUTER_BOARD_DEF=-DM5CORE=1 \
  MRBBC_EXTRA_FLAGS="-mfix-esp32-psram-cache-issue -mfix-esp32-psram-cache-strategy=memw ${MRBBC_EXTRA_FLAGS:-}" \
  exec "$root/scripts/cardputer/build.bash" "${1:-$root/build-m5core}"
