#!/usr/bin/env bash

# Boot the built engine on the committed Ren'Py sample bed and confirm it
# reaches the first dialogue line headlessly.
#
# Why this exists: the Ren'Py runtime shell (mruby-renpy/mrblib/runtime.rb)
# only runs inside the built engine, and the parser checks
# (scripts/renpy/testbed_check.rb, mruby-renpy/test/renpy_test.rb) load the
# parser source under *CRuby*. That cannot see mruby/CRuby divergence in the
# runtime shell, so this boots the real binary on data/renpy-sample with
# --renpy_start (skips the title menu into `start`) and asserts the start
# scene and the first dialogue line are both logged.
#
# Usage: ./scripts/renpy/boot_check.bash [server_num]
#   server_num  xvfb-run --server-num to use (default 116; see the reserved
#               numbers note in CMakeLists.txt: exe_open=99, render_probe=98,
#               audio_probe=97, error_dump=96, MV smokes=100..104,
#               rpgxp boot=112..115, rpg2k boot=109, MZ=111, alloc=122, so 116
#               is free).

set -u
SERVER_NUM="${1:-116}"
BED="${2:-data/renpy-sample}"
BIN="${BIN:-./build/rpg_maker_clone}"

if [ ! -d "$BED/game" ]; then
  echo "boot_check: no bed at $BED; skipping"
  exit 0
fi
if [ ! -x "$BIN" ]; then
  echo "boot_check: no built binary at $BIN; build first"
  exit 1
fi

OUT="$(xvfb-run --server-num="$SERVER_NUM" \
  "--server-args=-screen 0 640x480x24" \
  "$BIN" --test_play --renpy_start --timeout_ms=6000 \
  --game_dir "$BED" 2>&1)"
echo "$OUT" | grep -E 'RENPY-SCENE|RENPY-DIALOGUE|RENPY-CHOICE|RENPY-SCRIPT' || true

echo "$OUT" | grep -q '\[RENPY-SCENE\] start' || { echo "boot_check: no start scene; full output:"; echo "$OUT"; exit 1; }
echo "$OUT" | grep -q '\[RENPY-DIALOGUE\]' || { echo "boot_check: no dialogue line; full output:"; echo "$OUT"; exit 1; }
echo "boot_check: ok"
