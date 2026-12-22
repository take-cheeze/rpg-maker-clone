#!/usr/bin/env bash
# Builds the ESP32-C5-Touch-LCD-2.8 game firmware (app/c5): scripts/cardputer/build.bash with the ESP32-C5's RISC-V
# toolchain. See app/c5/README.md.
#
# Usage: scripts/c5/build.bash [BUILD_DIR, default ./build-c5]
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export XTENSA_CHIP=esp32c5 CARDPUTER_APP=c5 CARDPUTER_ENV=c5 CARDPUTER_BOARD_DEF=-DC5_TOUCH_LCD28=1
build_dir="${1:-$root/build-c5}"
"$root/scripts/cardputer/build.bash" "$build_dir"

soundfont="${SOUNDFONT:-/usr/share/sounds/sf2/TimGM6mb.sf2}"
if [[ -f "$soundfont" ]]; then
  python3 "$root/scripts/m5core/sound_bank.py" "$soundfont" "$build_dir/sound_bank.bin"
else
  echo "c5: no SoundFont at $soundfont; without a sound bank the music is a buzzer" >&2
fi
