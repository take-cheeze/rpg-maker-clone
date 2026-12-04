#!/usr/bin/env bash
# Plays the real Wio game firmware (env:wio, app/wio/src/wio_game_main.cxx) under Renode with a game on a microSD card
# image, pressing its buttons: each --step waits for a text in the serial log, then taps keys. Prints the serial log
# and fails unless every step ran, every --expect regex matched and the firmware did not stop on its error screen.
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
game='' pack=pack seconds=120 qspi_in='' qspi_out='' log='' png=''
steps=() expects=()
while [[ $# -gt 0 ]]; do
  case $1 in
    --game) game=$2 ;;
    --nopack) pack=nopack; shift; continue ;;
    --step) steps+=("$2") ;;
    --expect) expects+=("$2") ;;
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

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
addr() { printf '0x%x' $((0x$("$nm" -C "$elf" | awk -v s="$1" '{n=$3; for (i = 4; i <= NF; i++) n = n " " $i} n == s {print $1; exit}') & ~1)); }
printf 'sdcard: SD.SDCard @ sercom6_spi\n    imageFile: "%s"\n    capacity: %d\n    persistent: true\n    spiMode: true\n' \
  "$card" "$(stat -c %s "$card")" > "$work/sdcard.repl"
printf '%s\n' "${steps[@]}" > "$work/steps"
: > "$work/serial.log"
# STEP: run between two slices of virtual time. The state is the step, the key within it (-1: waiting for its text),
# the log offset the next text is looked for from, and the ticks left before the next key event.
cat > "$work/step.py" <<PY
import System
F = System.IO.File
W = '$work'
m = monitor.Machine
pins = {'up': ('portd', 20), 'left': ('portd', 12), 'right': ('portd', 9), 'down': ('portd', 8),
        'press': ('portd', 10), 'a': ('portc', 26), 'b': ('portc', 27), 'c': ('portc', 28)}
def gpio(key, level):
    if key == 'none':
        return
    port, pin = pins[key]
    m['sysbus.' + port].OnGPIO(pin, level)
st = [int(x) for x in (F.ReadAllText(W + '/state') if F.Exists(W + '/state') else '0 -1 0 0').split()]
step, key, off, wait = st
steps = [l for l in F.ReadAllText(W + '/steps').split('\n') if l]
text = F.ReadAllText(W + '/serial.log')
done = step >= len(steps) or '[Wio] STOPPED' in text
if done:
    if not F.Exists(W + '/done'):
        F.WriteAllText(W + '/done', 'step %d of %d\n' % (step, len(steps)))
        m['sysbus.cpu0'].IsHalted = True
else:
    want, keys = steps[step].split('>', 1)
    keys = keys.split()
    if wait > 0:
        wait -= 1
    elif key < 0:
        at = text.find(want, off)
        if at >= 0:
            off = at + len(want)
            key = 0
    elif key < 2 * len(keys):
        gpio(keys[key // 2], key % 2 == 1)
        wait = 2 if key % 2 == 0 else 3
        key += 1
    if key >= 0 and key >= 2 * len(keys) and wait == 0:
        step, key = step + 1, -1
    F.WriteAllText(W + '/state', '%d %d %d %d' % (step, key, off, wait))
PY
# NO_DMAC: the platform has no DMA controller, and SPIClass's buffer transfer (the LCD's pushColors) waits for one. The
# hook does the transfer instead -- the bytes to the ILI9341 model -- and returns to the caller.
cat > "$work/dma.py" <<PY
r = [int(cpu.GetRegisterUnsafe(i).RawValue) for i in range(4)]
if r[1] and r[3]:
    lcd = machine['sysbus.sercom7_spi.lcd']
    for b in machine.SystemBus.ReadBytes(r[1], r[3]):
        lcd.Transmit(b)
from Antmicro.Renode.Peripherals.CPU import RegisterValue
cpu.PC = RegisterValue.Create(cpu.GetRegisterUnsafe(14).RawValue & 0xFFFFFFFE, 32)
PY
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
  for s in HardFault_Handler Dummy_Handler; do
    echo "cpu0 AddHook $(addr $s) \"print('=== FAULT $s LR=0x%x' % cpu.GetRegisterUnsafe(14).RawValue); cpu.RemoveHooksAt(cpu.PC)\""
  done
  # SERIAL_LOG: what the firmware sends the USB serial port (wio_serial_log.cxx's wio_log_write).
  echo "cpu0 AddHook $log_write \"import System; r = [int(cpu.GetRegisterUnsafe(i).RawValue) for i in range(2)]; f = System.IO.File.Open('$work/serial.log', System.IO.FileMode.Append); f.Write(machine.SystemBus.ReadBytes(r[0], r[1]), 0, r[1]); f.Close()\""
  echo "cpu0 AddHook $spi_transfer \"execfile('$work/dma.py')\""
  echo 'logLevel 3'
  for ((t = 0; t < seconds * 10; t++)); do
    echo 'emulation RunFor "00:00:00.1"'
    echo "python \"execfile('$work/step.py')\""
  done
  [[ -n "$png" ]] && echo "sercom7_spi.lcd SaveFramebufferPng \"$png\""
  [[ -n "$qspi_out" ]] &&
    echo "python \"import System; System.IO.File.WriteAllBytes('$qspi_out', monitor.Machine.SystemBus.ReadBytes(0x04000000, 0x400000))\""
} > "$work/run.resc"

includes=()
built_in=$(dirname "$(command -v "$renode")")/src/Infrastructure/src/Emulator/Peripherals/Peripherals
for p in SPI/SAMD51_SERCOM_SPI.cs Video/ILI9341_SPI.cs SPI/SAMD51_QSPI.cs; do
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
if grep -aq '\[Wio\] STOPPED' "$work/serial.log"; then echo "renode_play: the firmware stopped" >&2; ok=0; fi
if [[ ! -f $work/done ]] || ! grep -q "step ${#steps[@]} of" "$work/done"; then
  echo "renode_play: steps left over ($(cat "$work/done" 2>/dev/null || echo "budget spent"))" >&2
  ok=0
fi
for e in "${expects[@]}"; do
  grep -aEq "$e" "$work/serial.log" || { echo "renode_play: no line matches /$e/" >&2; ok=0; }
done
[[ $ok == 1 ]]
