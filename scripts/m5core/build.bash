#!/usr/bin/env bash
# Builds the M5Stack Core (ESP32, 16 MB) game firmware: scripts/cardputer/build.bash with app/m5core and the ESP32's
# toolchain. -mfix-esp32-psram-cache-issue is what IDF compiles its own code with when PSRAM is on, for early chips.
#
# Usage: scripts/m5core/build.bash [BUILD_DIR, default ./build-m5core]
# SOUNDFONT, a General MIDI .sf2, also writes BUILD_DIR/sound_bank.bin for the music.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export XTENSA_CHIP=esp32 CARDPUTER_APP=m5core CARDPUTER_ENV=m5core CARDPUTER_BOARD_DEF=-DM5CORE=1
export MRBBC_EXTRA_FLAGS="-mfix-esp32-psram-cache-issue -mfix-esp32-psram-cache-strategy=memw ${MRBBC_EXTRA_FLAGS:-}"
build_dir="${1:-$root/build-m5core}"
for step in ${CARDPUTER_STEPS:-lib app}; do
  if [[ $step == app ]]; then
    "$root/scripts/m5core/iram.bash" "$build_dir/wio/lib/libmruby.a"
    # The link does not notice that the library changed.
    rm -f -- "$build_dir/pio/m5core/firmware.elf"
  fi
  CARDPUTER_STEPS="$step" "$root/scripts/cardputer/build.bash" "$build_dir"
done

soundfont="${SOUNDFONT:-/usr/share/sounds/sf2/TimGM6mb.sf2}"
if [[ -f "$soundfont" ]]; then
  python3 "$root/scripts/m5core/sound_bank.py" "$soundfont" "$build_dir/sound_bank.bin"
else
  echo "m5core: no SoundFont at $soundfont; without a sound bank the music is a buzzer" >&2
fi
