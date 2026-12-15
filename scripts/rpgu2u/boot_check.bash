#!/usr/bin/env bash

# Boot the built engine on an RPG Maker U2U project and confirm it opens the
# start map headlessly: RPGU2U#initialize logs [U2U-MAP] once the map scene is
# built (every ground cell, autotile quarter and roof patch drawn), and a
# [U2U] line means a map or sheet failed to load.
#
# The default bed, scripts/rpgu2u/fixtures/boot, is a small synthetic project
# (an A1 autotile border, B sheet ground, a grid roof and a UV roof).
#
# Usage: ./scripts/rpgu2u/boot_check.bash [server_num] [project_dir]
#   server_num  xvfb-run --server-num to use (default 125; see build.yml)

set -eu -o pipefail

cd "$(dirname "$0")/../.."

SERVER_NUM="${1:-125}"
PROJECT="${2:-scripts/rpgu2u/fixtures/boot}"
ENGINE="${ENGINE:-./build/rpg_maker_clone}"
TIMEOUT_MS="${RPGU2U_TIMEOUT_MS:-3000}"

if [ ! -f "${PROJECT}/game.rmu2uproject" ] ; then
    echo "error: ${PROJECT}: no game.rmu2uproject" >&2
    exit 1
fi
if [ ! -x "${ENGINE}" ] ; then
    echo "error: ${ENGINE} not built" >&2
    exit 1
fi

log="$(mktemp)"
trap 'rm -f "${log}"' EXIT
status=0
xvfb-run --server-num="${SERVER_NUM}" timeout 120 "${ENGINE}" \
    --game_dir "${PROJECT}" --test_play --timeout_ms="${TIMEOUT_MS}" \
    >"${log}" 2>&1 || status=$?
# ALSA has no device under CI and floods stderr; keep the rest.
grep -v 'ALSA lib\|snd_\|Unknown PCM' "${log}" | tail -40 || true

if [ "${status}" -ne 0 ] ; then
    echo "FAILED: ${PROJECT}: the engine exited with ${status}" >&2
    exit 1
fi
if grep -q '^\[U2U\]' "${log}" ; then
    echo "FAILED: ${PROJECT}: the map or a sheet failed to load" >&2
    exit 1
fi
if ! grep -q '\[U2U-MAP\]' "${log}" ; then
    echo "FAILED: ${PROJECT}: never opened the start map ([U2U-MAP] missing)" >&2
    exit 1
fi
echo "ok: ${PROJECT}"
