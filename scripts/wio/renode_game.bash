#!/usr/bin/env bash
# Plays a game on the wio_renode_game firmware under Renode and checks it got
# where it was sent: packs GAME_DIR (scripts/wio/game_rom.rb), boots the ELF on
# the chosen board with the image at the QSPI window, runs until the firmware
# says it is done, then prints its log (stderr plus one "P <phase>" heap line
# per phase) and fails unless the run finished and every --expect pattern is
# in the log.
#
# Usage:
#   scripts/wio/renode_game.bash ELF GAME_DIR [options]
#     --board real|big|FILE.repl  real: the board's 512 KB of flash and 192 KB of RAM (default);
#                        big: 16 MB (the wio_renode_game_big ELF); or a
#                        board description of your own
#     --config 'k=v;..'  the run (see app/wio/src/wio_renode_game_main.cxx)
#     --expect REGEX     a line the log must have (repeatable)
#     --seconds N        virtual-time budget (default 120); the run stops early once the firmware is done
#     --step N           virtual seconds between the run's checks (default 5; the --stop-on and WALL lines' grain)
#     --stop-on REGEX    also stop once the firmware's log matches REGEX (the run then does not finish: the
#                        "did not finish" check is skipped, only the --expect lines count)
#     --font FILE        gothic.bin for kanji (the wio libmruby build's)
#     --log FILE         keep the log there
#     --trace FILE       also write Renode's PC trace of half a virtual second
#                        to FILE (scripts/wio/qspi_xip_hot.rb reads it), from
#     --trace-at N       virtual second N (default 25: map frames by then)
#     --heapwalk DIR     HEAPWALK: a wio_renode_game_heapwalk[_big] ELF saves its
#                        heap snapshots to DIR (scripts/wio/heapwalk_report.rb
#                        reads them)
#     --sd pack|nopack   the game on an SD card image, in its /rpg2k, instead
#                        of in the image (which then carries the config and the
#                        font only); with `pack`, with its wio_bitmaps.bin
#                        (scripts/wio/sd_bitmaps.rb) for the QSPI image cache
#     --card FILE        with --sd: the card image is FILE, made there when it does not exist, and the run writes
#                        to it (the game's saves), so the next run with it sees them
#     --fast-flash       the QSPI flash erases and programs in no virtual time (the game_rom.repl QSPI entry with zero erase and program times): a cold
#                        boot's image cache copy and each map's first load stop costing seconds; for memory, not timing
#     --qspi-out FILE    save the 4 MB QSPI flash when the run is over
#     --qspi-in FILE     start from a saved flash (the same ELF; the --config may differ):
#                        a reboot, with the image cache as the last run left it
#     --rom-graph FILE   ROM_GRAPH: a rom_graph=1 run's class graph C goes to FILE
#     --framehash FILE   FRAMEHASH: the run's "FH <frame> <hash>" lines go to FILE
#                        (scripts/compare/framehash.rb compares two)
# RENODE_BIN is the Renode binary (see app/wio/renode/README.md); RENODE_GAME_RAW
# names a file to keep Renode's own output in (per-step PC and log length); RENODE_GAME_EXTRA is Monitor lines that run
# before the run (a hook: scripts/wio/stack_floor.rb).
set -euo pipefail

usage() {
  sed -n '2,/^set /p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' >&2
  exit 64
}
[[ $# -ge 2 ]] || usage
elf="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
game="$2"
shift 2
board=real config='frames=600' seconds=120 step=5 stop_on='' font='' log='' trace='' trace_at=25 heapwalk='' sd='' card='' qspi_out='' qspi_in='' rom_graph='' framehash='' fast_flash=''
expects=()
while [[ $# -gt 0 ]]; do
  case $1 in
    --board) board=$2 ;;
    --config) config=$2 ;;
    --expect) expects+=("$2") ;;
    --seconds) seconds=$2 ;;
    --step) step=$2 ;;
    --fast-flash) fast_flash=1; shift; continue ;;
    --stop-on) stop_on=$2 ;;
    --font) font=$2 ;;
    --log) log=$2 ;;
    --trace) trace=$2 ;;
    --trace-at) trace_at=$2 ;;
    --heapwalk) heapwalk=$(mkdir -p "$2" && cd "$2" && pwd) ;;
    --sd) [[ $2 == pack || $2 == nopack ]] || usage; sd=$2 ;;
    --card) card=$(cd "$(dirname "$2")" && pwd)/$(basename "$2") ;;
    --qspi-out) qspi_out=$(cd "$(dirname "$2")" && pwd)/$(basename "$2") ;;
    --qspi-in) qspi_in=$(cd "$(dirname "$2")" && pwd)/$(basename "$2") ;;
    --rom-graph) rom_graph=$(cd "$(dirname "$2")" && pwd)/$(basename "$2") ;;
    --framehash) framehash=$(cd "$(dirname "$2")" && pwd)/$(basename "$2") ;;
    *) usage ;;
  esac
  shift 2
done

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# PRESYM_NAMES: see renode_play.bash; WIO_PRESYM spells the expected class paths as a firmware without names prints them.
if [[ -n ${WIO_PRESYM:-} ]]; then
  mapfile -t expects < <(ruby "$repo_root/scripts/wio/presym_names.rb" --encode "$WIO_PRESYM" "${expects[@]}")
fi
[[ -n "$framehash" ]] && config="$config;framehash=1"
renode="${RENODE_BIN:-renode}"
nm="${ARM_NM:-$HOME/.platformio/packages/toolchain-gccarmnoneeabi/bin/arm-none-eabi-nm}"
case $board in
  real) repl=$repo_root/app/wio/renode/wio_terminal.repl ;;
  big) repl=$repo_root/app/wio/renode/wio_terminal_oversized_flash_and_16m_ram.repl ;;
  *.repl) repl=$(cd "$(dirname "$board")" && pwd)/$(basename "$board") ;;
  *) usage ;;
esac

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
adds=()
[[ -n "$font" ]] && adds=(--add "$font:/gothic.bin")
addr() { printf '0x%x' $((0x$("$nm" -C "$elf" | awk -v s="$1" '{n=$3; for (i = 4; i <= NF; i++) n = n " " $i} n == s {print $1; exit}') & ~1)); }
# A QSPI_XIP firmware (app/wio/qspi_xip.ld) runs code from the window's start, and the game image follows it.
rom_base=0x04000000
"$nm" "$elf" | awk '$3 == "__wio_game_rom_base" {f = 1} END {exit !f}' && rom_base=$(addr __wio_game_rom_base)
# game_rom.repl's 32 MB, so the image holds the palette images decoded.
rom_end=0x06000000
rom_game=$game
if [[ -n "$sd" ]]; then
  mkdir -p "$work/nogame"
  # SAVE_FILE: --card keeps the image, and what the game writes to it, for the next run.
  img=${card:-$work/sdcard.img}
  [[ -n $card && -f $card ]] || "$repo_root/scripts/wio/renode_card.bash" "$game" "$img" "$sd" >/dev/null
  printf 'sdcard: SD.SDCard @ sercom6_spi\n    imageFile: "%s"\n    capacity: %d\n    persistent: %s\n    spiMode: true\n' \
    "$img" "$(stat -c %s "$img")" "$([[ -n $card ]] && echo true || echo false)" > "$work/sdcard.repl"
  rom_game=$work/nogame
fi
ruby "$repo_root/scripts/wio/game_rom.rb" "$work/game.rom" "$rom_game" --config "$config" "${adds[@]}" \
  --limit $((rom_end - rom_base)) >&2
result=$(addr '(anonymous namespace)::g_result')
{
  echo 'mach create "wio"'
  echo "machine LoadPlatformDescription @$repl"
  if [[ -n "$fast_flash" ]]; then
    # The QSPI entry is game_rom.repl's last: its constructor's times follow it.
    { cat "$repo_root/app/wio/renode/game_rom.repl"; printf '    sectorEraseMicros: 0\n    pageProgramMicros: 0\n'; } > "$work/game_rom.repl"
    echo "machine LoadPlatformDescription @$work/game_rom.repl"
  else
    echo "machine LoadPlatformDescription @$repo_root/app/wio/renode/game_rom.repl"
  fi
  [[ -n "$heapwalk" ]] && echo "machine LoadPlatformDescription @$repo_root/app/wio/renode/heapwalk.repl"
  [[ -n "$rom_graph" ]] && echo "machine LoadPlatformDescription @$repo_root/app/wio/renode/rom_graph.repl"
  [[ -n "$framehash" ]] && echo "machine LoadPlatformDescription @$repo_root/app/wio/renode/framehash.repl"
  [[ -n "$sd" ]] && echo "machine LoadPlatformDescription @$work/sdcard.repl"
  echo "sysbus LoadELF @$elf"
  # The saved flash first, so this run's image (its --config) replaces the one the saving run had.
  [[ -n "$qspi_in" ]] && echo "sysbus LoadBinary @$qspi_in 0x04000000"
  echo "sysbus LoadBinary @$work/game.rom $rom_base"
  # The buttons and the 5-way switch are active low: release them all.
  for p in 26 27 28; do echo "portc OnGPIO $p true"; done
  for p in 20 12 9 8 10; do echo "portd OnGPIO $p true"; done
  # The hooks are C# (app/wio/renode/peripherals/Miscellaneous/WioHarness.cs).
  for s in HardFault_Handler Dummy_Handler; do
    echo "machine WioFaultHook $(addr $s) \"$s\""
  done
  # heapwalk_flush(slot, out_len, heap, heap_len): the output window and the heap, as snapshot `slot`.
  if [[ -n "$heapwalk" ]]; then
    echo "machine WioHeapwalkHook $(addr heapwalk_flush) \"$heapwalk\" 0x0A000000"
  fi
  # rom_graph_flush(len): the graph's C, [0x0C000000, +len).
  if [[ -n "$rom_graph" ]]; then
    echo "machine WioDumpHook $(addr rom_graph_flush) \"$rom_graph\" 0x0C000000"
  fi
  echo "machine WioPrintOnceHook $(addr mrb_raise_nomemory) \"=== NOMEMORY\""
  echo 'logLevel 3'
  [[ -n "${RENODE_GAME_EXTRA:-}" ]] && printf '%s\n' "$RENODE_GAME_EXTRA"
  echo "include @$work/run.py"
  [[ -n "$qspi_out" ]] &&
    echo "machine WioDump \"$qspi_out\" 0x04000000 0x400000"
  # The FH log: u32 bytes written at 0x0E040000, the text 16 bytes on.
  [[ -n "$framehash" ]] &&
    echo "machine WioDump \"$framehash\" 0x0E040010 0 0x0E040000"
  echo 'echo "QSPI_ERASES"'
  echo 'qspi EraseCount'
  echo 'echo "DIAG_BEGIN"'
  echo 'sysbus ReadBytes 0x06000000 0x10000'
  echo 'echo "DIAG_END"'
} > "$work/run.resc"
# The budget in steps, left as soon as the firmware leaves kRunning (0 before setup()): it halts then, and the rest of
# the budget would cost wall time for nothing.
cat > "$work/run.py" << EOF
import re, time
import System
stop_on = re.compile(r'''$stop_on''') if r'''$stop_on''' else None
bus = monitor.Machine.SystemBus
def log_text():
    n = bus.ReadDoubleWord(0x06000000)
    if n == 0 or n > 0xFFF0:
        return ''
    return System.Text.Encoding.UTF8.GetString(bus.ReadBytes(0x06000010, n))
for t in range(0, $seconds, $step):
    if "$trace" and t == $trace_at:
        monitor.Parse('cpu0 CreateExecutionTracing "trace" @$trace PC')
        monitor.Parse('emulation RunFor "00:00:00.5"')
        monitor.Parse('cpu0 DisableExecutionTracing')
    monitor.Parse('emulation RunFor "00:00:%02d"' % $step)
    monitor.Parse('echo "WALL %.2f"' % time.time())
    monitor.Parse('echo "INSTR"')
    monitor.Parse('cpu0 ExecutedInstructions')
    monitor.Parse('echo "RESULT"')
    monitor.Parse('sysbus ReadDoubleWord $result')
    monitor.Parse('echo "LOGLEN"')
    monitor.Parse('sysbus ReadDoubleWord 0x06000000')
    monitor.Parse('cpu0 PC')
    if bus.ReadDoubleWord($result) not in (0, 0x6A6E0001):
        break
    if stop_on and stop_on.search(log_text()):
        monitor.Parse('echo "STOPON"')
        break
EOF

# This repo's peripherals, but for those a scripts/wio/renode_build.bash binary has built in: Renode stops at an
# include of one it already has.
includes=()
built_in=$(dirname "$(command -v "$renode")")/src/Infrastructure/src/Emulator/Peripherals/Peripherals
for p in SPI/SAMD51_SERCOM_SPI.cs Video/ILI9341_SPI.cs SPI/SAMD51_QSPI.cs Miscellaneous/WioHarness.cs Miscellaneous/WioPollStub.cs; do
  [[ -f "$built_in/$p" ]] || includes+=(-e "include @$repo_root/app/wio/renode/peripherals/$p")
done
# An open stdin with no input: a closed one (/dev/null) trips Renode's ConsoleIOSource SemaphoreFullException on long
# runs, which aborts it before the end-of-run dumps.
mkfifo "$work/stdin"
sleep 100000 > "$work/stdin" 2>/dev/null &
holder=$!
# The holder stays out of a caller's pipe (2>/dev/null) and of the machine if this script is killed.
trap 's=$?; kill "$holder" 2>/dev/null || true; rm -rf "$work"; exit $s' EXIT
"$renode" --disable-gui --console --plain "${includes[@]}" \
  -e "include @$work/run.resc" -e "quit" < "$work/stdin" > "$work/renode.out" 2>&1 || true
kill "$holder" 2>/dev/null || true

ruby -e '
  out = File.binread(ARGV[0])
  results = out.scan(/RESULT\s+(0x\h+)/).flatten
  bytes = out[/DIAG_BEGIN(.*)DIAG_END/m, 1].to_s.scan(/0x(\h\h)/).flatten.map { |h| h.to_i(16) }
  n = bytes[0, 4].pack("C*").unpack1("V").to_i
  text = bytes[16, n].to_a.pack("C*").force_encoding("UTF-8").scrub
  out.each_line { |l| puts l.strip if l.include?("=== ") }
  qspi = out.scan(/QSPI_ERASES\s+(0x\h+|\d+)/).flatten.last
  puts "QSPI erases #{Integer(qspi)}" if qspi
  puts text
  puts "RESULT #{results.last}"
' "$work/renode.out" > "$work/log.txt"
cat "$work/log.txt"
[[ -n "${RENODE_GAME_RAW:-}" ]] && cp "$work/renode.out" "$RENODE_GAME_RAW"
[[ -n "$log" ]] && cp "$work/log.txt" "$log"

ok=1
[[ -n $stop_on ]] || grep -qi 'RESULT 0x6a6e00d0' "$work/log.txt" || { echo "renode_game: the run did not finish" >&2; ok=0; }
for e in "${expects[@]}"; do
  grep -Eq "$e" "$work/log.txt" || { echo "renode_game: no line matches /$e/" >&2; ok=0; }
done
[[ $ok == 1 ]]
