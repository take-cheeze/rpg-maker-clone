#!/usr/bin/env bash

# Boot the built engine on synthetic Dante98 and Dante98 II games headlessly:
# start a new game with a real key press and check the map and the hero are
# drawn. Needs xdotool.
#
# Usage: ./scripts/dante98/boot_check.bash [server_num]

set -eu -o pipefail

cd "$(dirname "$0")/../.."

SERVER_NUM="${1:-127}"
ENGINE="$(realpath "${ENGINE:-./build/rpg_maker_clone}")"
command -v xdotool >/dev/null || { echo "error: xdotool not installed" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# The keys go in over a few seconds so a slow boot still sees one; more presses
# only examine an empty map.
cat >"${work}/play.bash" <<'PLAY'
"$1" --game_dir "$2" --test_play --timeout_ms=9000 --dante98_screenshot="$3" &
engine=$!
for _ in 1 2 3 4 5 6; do
    sleep 1
    xdotool keydown z; sleep 0.2; xdotool keyup z
done
wait "${engine}"
PLAY

for kind in d1 d2 ; do
    ruby scripts/gen/dante98-sample.rb "${kind}" "${work}/${kind}"
    if ! SDL_VIDEODRIVER=x11 SDL_AUDIODRIVER=dummy xvfb-run --server-num="${SERVER_NUM}" \
        timeout 60 bash "${work}/play.bash" "${ENGINE}" "${work}/${kind}" "${work}/${kind}.png" \
        >"${work}/log" 2>&1 ; then
        tail -n 40 "${work}/log" >&2
        echo "FAILED: ${kind}: the engine did not exit cleanly" >&2
        exit 1
    fi
    if ! ruby scripts/dante98/frame_check.rb "${work}/${kind}.png" ; then
        tail -n 40 "${work}/log" >&2
        echo "FAILED: ${kind}: never reached the map" >&2
        exit 1
    fi
    echo "ok: ${kind}"
done
