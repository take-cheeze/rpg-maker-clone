#!/usr/bin/env bash

# Play an NScripter game through on the built engine, headlessly:
# --nscr_auto_test answers every click and picks the first choice, and the
# runtime logs what it shows. The default bed, scripts/nscr/fixtures/boot
# (scripts/nscr/gen_fixture.rb writes it), is a Shift_JIS script with a loose
# background and an arc.nsa holding an SPB and an LZSS picture.
#
# Usage: ./scripts/nscr/boot_check.bash [server_num] [game_dir]
#   server_num  xvfb-run --server-num to use (default 127; see build.yml)

set -eu -o pipefail

cd "$(dirname "$0")/../.."

SERVER_NUM="${1:-127}"
GAME="${2:-${NSCR_BED:-scripts/nscr/fixtures/boot}}"
ENGINE="${ENGINE:-./build/rpg_maker_clone}"
TIMEOUT_MS="${NSCR_TIMEOUT_MS:-20000}"

if [ ! -x "${ENGINE}" ] ; then
    echo "error: ${ENGINE} not built" >&2
    exit 1
fi

log="$(mktemp)"
# the run's own saves go with it
trap 'rm -f "${log}" "${GAME}"/nscr_*.sav' EXIT
rm -f "${GAME}"/nscr_*.sav
status=0
xvfb-run --server-num="${SERVER_NUM}" timeout 120 "${ENGINE}" \
    --game_dir "${GAME}" --test_play --nscr_auto_test --timeout_ms="${TIMEOUT_MS}" \
    >"${log}" 2>&1 || status=$?
grep 'NSCR' "${log}" || true

fail() {
    echo "FAILED: ${GAME}: $1" >&2
    exit 1
}

[ "${status}" -eq 0 ] || fail "the engine exited with ${status}"
# a `[NSCR] ` line is a command or an asset the runtime could not handle
if grep -q '^\[NSCR\] ' "${log}" ; then
    fail "the runtime reported an unsupported command or a failed load"
fi
grep -q '^\[NSCR-END\]' "${log}" || fail "the script never reached its end ([NSCR-END] missing)"

if [ "${GAME}" = scripts/nscr/fixtures/boot ] ; then
    expect() {
        grep -qF -- "$1" "${log}" || fail "missing: $1"
    }
    expect '[NSCR-ARCHIVE] arc.nsa: 2 entries'
    expect '[NSCR-SCRIPT] lines=32 labels=6 screen=320x240'
    expect '[NSCR-BG] bg.bmp 32x24'
    expect '[NSCR-LD] c :a;image\stand.bmp 8x16 at 156,224'
    expect '[NSCR-TEXT] 太郎さん、ようこそ。'
    expect '[NSCR-PICK] 0 はい'
    expect '[NSCR-LD] l :l;image\key.bmp 8x8 at 76,232'
    expect '[NSCR-TEXT] 「はい」を選びました。カウントは５です。'
    # the script saves, then loads that save once
    [ -s "${GAME}/nscr_save1.sav" ] || fail "savegame wrote no nscr_save1.sav"
    [ -s "${GAME}/nscr_global.sav" ] || fail "the global variables were not written"
    [ "$(grep -c '^\[NSCR-BG\] bg.bmp' "${log}")" -eq 2 ] || fail "loadgame did not redraw the background"
fi
echo "ok: ${GAME}"
