#!/usr/bin/env bash

# Boot the built engine on the WOLF RPG Editor sample game headlessly and
# confirm it reaches the start map and runs frames there until the timeout.
# The CRuby checks (testbed_check.rb, interpreter_check.rb) cannot see a
# divergence of the mruby or mrbbc build.
#
# Usage: ./scripts/wolf/boot_check.bash [server_num] [game_dir]
#   server_num  xvfb-run --server-num to use (default 126)
#   game_dir    defaults to scripts/download/wolfrpg-sample.bash's

set -eu -o pipefail

cd "$(dirname "$0")/../.."

SERVER_NUM="${1:-126}"
GAME="${2:-${WOLF_BED:-data/wolfrpg-sample-3.724/WOLF_RPG_Editor3}}"
ENGINE="${ENGINE:-./build/rpg_maker_clone}"
TIMEOUT_MS="${WOLF_TIMEOUT_MS:-10000}"

if [ ! -x "${ENGINE}" ] ; then
    echo "error: ${ENGINE} not built" >&2
    exit 1
fi
if [ ! -f "${GAME}/Data/BasicData/Game.dat" ] ; then
    echo "error: ${GAME}: no Data/BasicData/Game.dat (run scripts/download/wolfrpg-sample.bash)" >&2
    exit 1
fi

log="$(mktemp)"
trap 'rm -f "${log}"' EXIT
status=0
xvfb-run --server-num="${SERVER_NUM}" timeout 180 "${ENGINE}" \
    --game_dir "${GAME}" --test_play --timeout_ms="${TIMEOUT_MS}" \
    >"${log}" 2>&1 || status=$?
if [ "${status}" -ne 0 ] ; then
    tail -n 40 "${log}" >&2
    echo "FAILED: ${GAME}: the engine exited with ${status}" >&2
    exit 1
fi
if ! grep -q '\[Wolf-MAP\]' "${log}" ; then
    tail -n 40 "${log}" >&2
    echo "FAILED: ${GAME}: never reached the start map ([Wolf-MAP] missing)" >&2
    exit 1
fi
grep -m 20 '\[Wolf' "${log}" || true
echo "ok: ${GAME}"
