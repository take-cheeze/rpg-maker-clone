#!/usr/bin/env bash

# Play the Dante98 and Dante98 II tours of scripts/gen/dante98-tour.rb through:
# every event command, kind of item and spell, battles, each menu, and the ways
# out of a game. The tours' events check themselves; the save says how it went.
#
# Usage: ./scripts/dante98/tour_check.bash [server_num]

set -eu -o pipefail

cd "$(dirname "$0")/../.."

SERVER_NUM="${1:-129}"
ENGINE="$(realpath "${ENGINE:-./build/rpg_maker_clone}")"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

play() {
    local kind="$1" server_num="$2" log="${work}/$1.log"
    ruby scripts/gen/dante98-tour.rb "${kind}" "${work}/${kind}"
    if ! SDL_VIDEODRIVER=x11 SDL_AUDIODRIVER=dummy xvfb-run --server-num="${server_num}" \
        timeout 400 "${ENGINE}" --game_dir "${work}/${kind}" --test_play \
        --dante98_keys="$(ruby scripts/dante98/tour_keys.rb "${kind}")" \
        --dante98_screenshot="${work}/${kind}.png" >"${log}" 2>&1 ; then
        tail -n 40 "${log}" >&2
        echo "FAILED: ${kind}: the engine did not exit cleanly" >&2
        return 1
    fi
    if ! ruby scripts/dante98/tour_check.rb "${kind}" "${work}/${kind}" ; then
        tail -n 40 "${log}" >&2
        echo "FAILED: ${kind}: did not play through" >&2
        return 1
    fi
    if grep -E 'missing MML|MML error' "${log}" >&2 ; then
        echo "FAILED: ${kind}: a song did not play" >&2
        return 1
    fi
    # The keys end by loading the save from the title, back on the map.
    if ! ruby scripts/dante98/frame_check.rb "${work}/${kind}.png" ; then
        echo "FAILED: ${kind}: did not get to the end" >&2
        return 1
    fi
    echo "ok: ${kind}"
}

play d1 "${SERVER_NUM}" &
d1=$!
play d2 "$((SERVER_NUM + 1))"
wait "${d1}"
