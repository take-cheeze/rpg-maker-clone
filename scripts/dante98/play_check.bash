#!/usr/bin/env bash

# Play the synthetic Dante98 and Dante98 II games through with --dante98_keys:
# buy a herb and a sword, stay at the inn, win the battle, sail the ship, fly
# the airship, use the herb, save and load. The save says whether each happened.
#
# Usage: ./scripts/dante98/play_check.bash [server_num]

set -eu -o pipefail

cd "$(dirname "$0")/../.."

SERVER_NUM="${1:-127}"
ENGINE="$(realpath "${ENGINE:-./build/rpg_maker_clone}")"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

new_game="60 z 60 z 100"
buy="r*24 30 z 60 z 60 z 60 z 60 d 30 z 60 z 60 x 60 x 60"
inn="z 60 z 540"
# More confirms than the battle takes: its event is gone once it is won.
battle="$(printf 'z 100 %.0s' {1..30})"
to_ship="d*90 60"
herb="x 60 z 60 z 60 z 60 z 60"
save="u 60 z 60 z 60 z 100"

declare -A keys=(
    # confirm boards what blocks the way
    [d1]="${to_ship} z 100 r*140 60 z 100 r*100 60 z 100 u*10 l*20 60 z 100
          ${herb} x 60 x 60 ${save} d 60 z 60 z 200"
    # walking onto the ship boards it, confirm on the airship takes off
    [d2]="${to_ship} r*140 60 z 100 r*400 60 z 100 l*20 60 z 100
          ${herb} x 60 ${save} z 60 d 60 z 60 z 200"
)

for kind in d1 d2 ; do
    ruby scripts/gen/dante98-sample.rb "${kind}" "${work}/${kind}"
    if ! SDL_VIDEODRIVER=x11 SDL_AUDIODRIVER=dummy xvfb-run --server-num="${SERVER_NUM}" \
        timeout 120 "${ENGINE}" --game_dir "${work}/${kind}" --test_play \
        --dante98_keys="${new_game} ${buy} ${inn} ${battle} ${keys[${kind}]}" \
        --dante98_screenshot="${work}/${kind}.png" >"${work}/log" 2>&1 ; then
        tail -n 40 "${work}/log" >&2
        echo "FAILED: ${kind}: the engine did not exit cleanly" >&2
        exit 1
    fi
    if ! ruby scripts/dante98/save_check.rb "${kind}" "${work}/${kind}" ; then
        tail -n 40 "${work}/log" >&2
        echo "FAILED: ${kind}: did not play through" >&2
        exit 1
    fi
    # Loading goes back to the map; anything else leaves the menu open.
    if ! ruby scripts/dante98/frame_check.rb "${work}/${kind}.png" ; then
        echo "FAILED: ${kind}: the save did not load" >&2
        exit 1
    fi
    echo "ok: ${kind}"
done
