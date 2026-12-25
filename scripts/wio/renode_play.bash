#!/usr/bin/env bash
# Plays the real Wio game firmware (env:wio, app/wio/src/wio_game_main.cxx) under Renode with a game on a microSD card
# image, pressing its buttons: each --step waits for a text in the serial log, then taps keys. Prints the serial log
# and fails unless every step ran, every --expect regex matched and the firmware did not stop on its error screen
# (with --stops, unless it stopped on that one).
#
# Usage:
#   scripts/wio/renode_play.bash ELF CARD [options]
#     CARD               the card image; with --game it is made first (scripts/wio/renode_card.bash) when it does not
#                        exist. The run writes to it (a save), so a second run sees what the first one saved.
#     --game DIR         the game for a new card (its /rpg2k)
#     --nopack           a new card without wio_bitmaps.bin
#     --step 'TEXT>KEYS' wait for TEXT in the serial log, past the previous step's, then tap KEYS one after another:
#                        up down left right press (the 5-way switch) and a b c (the top buttons WIO_KEY_A/B/C);
#                        none a tap of no key, to wait (repeatable, in order)
#     --expect REGEX     a line the serial log must have (repeatable)
#     --stops TITLE      the run must end on the stop screen titled TITLE; the last step's keys may still be held then
#     --seconds N        virtual-time budget (default 120)
#     --qspi-in FILE     start from a saved 4 MB QSPI flash (a reboot with the image and file caches kept)
#     --qspi-out FILE    save the QSPI flash when the run is over
#     --log FILE         keep the serial log there
#     --png FILE         save the LCD's last picture (the ILI9341 model's) there
# RENODE_PLAY_RAW names a file to keep Renode's own output in.
# RENODE_BIN is the Renode binary (app/wio/renode/README.md), built by scripts/wio/renode_build.bash (the SD card
# model's ACMD42 patch).
set -euo pipefail

usage() {
  sed -n '2,/^set /p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' >&2
  exit 64
}
[[ $# -ge 2 ]] || usage
abs() { echo "$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; }
elf=$(abs "$1")
card=$(abs "$2")
shift 2
game='' pack=pack seconds=120 qspi_in='' qspi_out='' log='' png='' stops=''
steps=() expects=()
while [[ $# -gt 0 ]]; do
  case $1 in
    --game) game=$2 ;;
    --nopack) pack=nopack; shift; continue ;;
    --step) steps+=("$2") ;;
    --expect) expects+=("$2") ;;
    --stops) stops=$2 ;;
    --seconds) seconds=$2 ;;
    --qspi-in) qspi_in=$(abs "$2") ;;
    --qspi-out) qspi_out=$(abs "$2") ;;
    --log) log=$2 ;;
    --png) png=$(abs "$2") ;;
    *) usage ;;
  esac
  shift 2
done

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# PRESYM_NAMES: a firmware without symbol names prints a class path as S__N::S__M (scripts/wio/presym_names.rb). With
# WIO_PRESYM, its build's presym list (BUILD_DIR/wio/presym), the texts waited for are spelled that way too.
if [[ -n ${WIO_PRESYM:-} ]]; then
  mapfile -t steps < <(ruby "$repo_root/scripts/wio/presym_names.rb" --encode "$WIO_PRESYM" "${steps[@]}")
  mapfile -t expects < <(ruby "$repo_root/scripts/wio/presym_names.rb" --encode "$WIO_PRESYM" "${expects[@]}")
fi
renode="${RENODE_BIN:-renode}"
nm="${ARM_NM:-$HOME/.platformio/packages/toolchain-gccarmnoneeabi/bin/arm-none-eabi-nm}"
if [[ ! -f $card ]]; then
  [[ -n $game ]] || { echo "renode_play: no $card, and no --game to make it from" >&2; exit 64; }
  "$repo_root/scripts/wio/renode_card.bash" "$game" "$card" "$pack" >/dev/null
fi

# The run ends with its last step, so wait for the stop screen the last keys lead to.
[[ -n $stops ]] && steps+=("[Wio] STOPPED>none")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
addr() { printf '0x%x' $((0x$("$nm" -C "$elf" | awk -v s="$1" '{n=$3; for (i = 4; i <= NF; i++) n = n " " $i} n == s {print $1; exit}') & ~1)); }
printf 'sdcard: SD.SDCard @ sercom6_spi\n    imageFile: "%s"\n    capacity: %d\n    persistent: true\n    spiMode: true\n' \
  "$card" "$(stat -c %s "$card")" > "$work/sdcard.repl"
printf '%s\n' "${steps[@]}" > "$work/steps"
: > "$work/serial.log"
spi_transfer=$(addr 'SPIClass::transfer(void const*, void*, unsigned int, bool)')
log_write=$(addr 'wio_log_write(char const*, unsigned int)')
{
  echo 'mach create "wio"'
  echo "machine LoadPlatformDescription @$repo_root/app/wio/renode/wio_terminal.repl"
  echo "machine LoadPlatformDescription @$repo_root/app/wio/renode/game_rom.repl"
  echo "machine LoadPlatformDescription @$work/sdcard.repl"
  echo "sysbus LoadELF @$elf"
  [[ -n "$qspi_in" ]] && echo "sysbus LoadBinary @$qspi_in 0x04000000"
  # The buttons and the 5-way switch are active low: release them all.
  for p in 26 27 28; do echo "portc OnGPIO $p true"; done
  for p in 20 12 9 8 10; do echo "portd OnGPIO $p true"; done
  # The hooks and the play driver are C# (app/wio/renode/peripherals/Miscellaneous/WioHarness.cs).
  for s in HardFault_Handler Dummy_Handler; do
    echo "machine WioFaultHook $(addr $s) \"$s\""
  done
  # SERIAL_LOG: what the firmware sends the USB serial port (wio_serial_log.cxx's wio_log_write).
  echo "machine WioSerialLogHook $log_write \"$work/serial.log\""
  # NO_DMAC: the platform has no DMA controller, and SPIClass's buffer transfer (the LCD's pushColors) waits for one.
  # The hook sends the buffer to the ILI9341 model and returns to the caller.
  echo "machine WioSpiTransferHook $spi_transfer \"sysbus.sercom7_spi.lcd\""
  # STEP: between two slices of virtual time, each --step waits for its text in the serial log, then taps its keys.
  echo "machine WioPlayStart \"$work/steps\" \"$work/done\""
  echo 'logLevel 3'
  for ((t = 0; t < seconds * 10; t++)); do
    echo 'emulation RunFor "00:00:00.1"'
    echo 'machine WioPlayStep'
  done
  [[ -n "$png" ]] && echo "sercom7_spi.lcd SaveFramebufferPng \"$png\""
  [[ -n "$qspi_out" ]] &&
    echo "machine WioDump \"$qspi_out\" 0x04000000 0x400000"
} > "$work/run.resc"

includes=()
built_in=$(dirname "$(command -v "$renode")")/src/Infrastructure/src/Emulator/Peripherals/Peripherals
for p in SPI/SAMD51_SERCOM_SPI.cs Video/ILI9341_SPI.cs SPI/SAMD51_QSPI.cs Miscellaneous/WioHarness.cs Miscellaneous/WioPollStub.cs; do
  [[ -f "$built_in/$p" ]] || includes+=(-e "include @$repo_root/app/wio/renode/peripherals/$p")
done
# An open stdin with no input (see renode_game.bash).
mkfifo "$work/stdin"
sleep 100000 > "$work/stdin" &
holder=$!
"$renode" --disable-gui --console --plain "${includes[@]}" \
  -e "include @$work/run.resc" -e "quit" < "$work/stdin" > "$work/renode.out" 2>&1 || true
kill "$holder" 2>/dev/null || true

grep -a '=== ' "$work/renode.out" || true
cat "$work/serial.log"
[[ -n "$log" ]] && cp "$work/serial.log" "$log"
[[ -n "${RENODE_PLAY_RAW:-}" ]] && cp "$work/renode.out" "$RENODE_PLAY_RAW"
ok=1
if [[ -n $stops ]]; then
  grep -aqF "[Wio] STOPPED: $stops: " "$work/serial.log" || { echo "renode_play: no stop screen \"$stops\"" >&2; ok=0; }
elif grep -aq '\[Wio\] STOPPED' "$work/serial.log"; then
  echo "renode_play: the firmware stopped" >&2
  ok=0
fi
if [[ -z $stops ]] && { [[ ! -f $work/done ]] || ! grep -q "step ${#steps[@]} of" "$work/done"; }; then
  echo "renode_play: steps left over ($(cat "$work/done" 2>/dev/null || echo "budget spent"))" >&2
  ok=0
fi
for e in "${expects[@]}"; do
  grep -aEq "$e" "$work/serial.log" || { echo "renode_play: no line matches /$e/" >&2; ok=0; }
done
[[ $ok == 1 ]]
