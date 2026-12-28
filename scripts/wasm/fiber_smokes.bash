#!/usr/bin/env bash
# The browser smokes of the games that switch fibers (Dante98, WOLF RPG, Ren'Py, RPG XP), on the page in wasm-build and
# the zips in smoke-zips. With --no-jspi the browser has no JSPI, so the page loads its Asyncify build (wasm-build/asyncify).
# Every smoke runs; the exit status is 1 when any failed.
#
#   scripts/wasm/fiber_smokes.bash [--no-jspi]
set -u
cd "$(dirname "$0")/../.."
z=smoke-zips
smoke() { node --experimental-websocket scripts/wasm/browser_smoke.mjs --page wasm-build "$@"; }
status=0
for g in d1 d2; do
  smoke "$@" --zip $z/dante98-$g.zip --seconds 25 --keys 5:Enter,8:Enter,12:Enter,18:Enter --expect '\[DANTE98\] Dante98' || status=1
done
smoke "$@" --zip $z/data_wolfrpg-sample-3.724.zip --seconds 60 --expect '\[Wolf-MSG\]' || status=1
smoke "$@" --zip $z/data_renpy-sample.zip --seconds 40 --keys 6:Enter,10:Enter,15:Enter,20:Enter,25:Enter \
  --expect '\[RENPY-DIALOGUE\]' || status=1
smoke "$@" --zip $z/PrayforYou.zip --seconds 120 --keys 15:Enter,25:Enter,35:Enter,45:Enter,60:Enter,75:Enter,90:Enter \
  --expect '\[RPGXP-HOST-SCENE\] Scene_Map' || status=1
exit $status
