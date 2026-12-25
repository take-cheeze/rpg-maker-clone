#!/usr/bin/env bash
# QSPI_XIP: the Renode traces scripts/wio/qspi_xip_hot.rb chooses app/wio/qspi_xip_hot.txt from. Seeds a QSPI image
# for ELF (a wio_renode_game firmware), then traces each scene below into OUT_DIR/NAME.txt, six at a time.
#
# Usage: scripts/wio/qspi_xip_traces.bash ELF GAME_DIR OUT_DIR
#        ruby scripts/wio/qspi_xip_hot.rb --world WORLD.ir --sym-map sym_map.txt --mrbbc-out app/wio/mrbbc_hot.txt \
#          --map ELF.map --cold app/wio/qspi_xip_cold.txt ELF BUDGET OUT_DIR/*.txt > app/wio/qspi_xip_hot.txt
# ELF is a wio_renode_game firmware linked against a WIO_QSPI_HOT=0 libmruby (scripts/wio/build.bash), so no hot
# function hides its misses. Needs what renode_game.bash needs (RENODE_BIN, ARM_NM). A run stops at its trace point, so "did not finish" is
# expected; a scene whose trace file is missing finished before it.
set -u
elf=$1 game=$2 out=$3
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mkdir -p "$out"
"$root/scripts/wio/renode_game.bash" "$elf" "$game" --sd pack --config 'frames=1;new_game=0' --qspi-out "$out/seed.bin" \
  > "$out/seed.log" 2>&1 || { echo "qspi_xip_traces: the seed run failed (see $out/seed.log)" >&2; exit 1; }

# NAME CONFIG TRACE_SECOND: the new game, maps, the menu and its item list, a battle shown and one fought, an event
# battle, a map while it is still being entered, and the first seconds of a map and of a fight (the game's files being
# found and loaded, the code a steady frame never runs).
scenes=(
  "newgame frames=20000;new_game=1 30"
  "m371 preview_map=371;frames=20000;new_game=1 30"
  "m371early preview_map=371;frames=20000;new_game=1 15"
  "m372 preview_map=372;frames=20000;new_game=1 30"
  "m526 preview_map=526;frames=20000;new_game=1 30"
  "m545 preview_map=545;frames=20000;new_game=1 30"
  "menu preview_map=1;frames=20000;new_game=1;keys=100:B 30"
  "items preview_map=1;frames=20000;new_game=1;keys=100:B,160:C 30"
  "battle preview_map=371;battle_troop=1;battle_play=0;frames=20000;new_game=1 30"
  "fight preview_map=371;battle_troop=1;battle_play=1;frames=20000;new_game=1 30"
  "evbattle3 preview_map=3;frames=20000;new_game=1 25"
  "m371load preview_map=371;frames=20000;new_game=1 5"
  "fightload5 preview_map=371;battle_troop=1;battle_play=1;frames=20000;new_game=1 5"
  "fightload10 preview_map=371;battle_troop=1;battle_play=1;frames=20000;new_game=1 10"
)
run() { # NAME CONFIG TRACE_SECOND
  "$root/scripts/wio/renode_game.bash" "$elf" "$game" --sd pack --config "$2" --qspi-in "$out/seed.bin" --seconds 45 \
    --trace "$out/$1.txt" --trace-at "$3" > "$out/$1.log" 2>&1
  [[ -s $out/$1.txt ]] && echo "$1: $(wc -l < "$out/$1.txt") PCs" || echo "$1: no trace (see $out/$1.log)"
}
for i in "${!scenes[@]}"; do
  # shellcheck disable=SC2086 # NAME CONFIG SECOND split on purpose
  run ${scenes[$i]} &
  (( (i + 1) % 6 == 0 )) && wait
done
wait
